"""
All Connect Zero-Trust Session 0 Biometric Unlock Service.

Runs as NT AUTHORITY\\SYSTEM (started via AllConnectUnlockSvcHost.exe at cold boot).
- Zero UI / shell / file-sharing surface.
- Listens strictly on LAN port 8769 (RFC1918 private subnets + loopback only).
- Verifies hardware-backed AndroidKeyStore ECDSA P-256 signatures against enrolled
  SPKI public keys with single-use 15s nonces and 3-attempt / 60s lockout.
- Unprotects DPAPI CRYPTPROTECT_LOCAL_MACHINE credentials only at verified unlock
  and delivers them once over SYSTEM-only Named Pipe \\\\.\\pipe\\AllConnectUnlockPipe.
"""

from __future__ import annotations

import asyncio
import base64
import ctypes
from ctypes import wintypes
import ipaddress
import json
import os
from pathlib import Path
import secrets
import socket
import struct
import sys
import time
from typing import Any, Callable, Optional, Tuple

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec


UNLOCK_VAULT_DIR = Path(r"C:\ProgramData\AllConnect\unlock")
UNLOCK_PORT = 8769
PIPE_NAME = r"\\.\pipe\AllConnectUnlockPipe"
PIPE_MAGIC = 0x4143554C  # 'ACUL'
PIPE_VERSION = 1
DPAPI_ENTROPY = b"AllConnectUnlockVaultSalt-v1-2026"
CRYPTPROTECT_LOCAL_MACHINE = 0x4

MAX_FAILED_ATTEMPTS = 3
LOCKOUT_SECONDS = 60.0
NONCE_TTL_SECONDS = 15.0

_LAN_NETWORKS = (
    ipaddress.ip_network("10.0.0.0/8"),
    ipaddress.ip_network("172.16.0.0/12"),
    ipaddress.ip_network("192.168.0.0/16"),
)


def is_allowed_lan_ip(ip_str: str) -> bool:
    """Strictly allows ONLY RFC1918 private LAN IPv4 or loopback."""
    try:
        addr = ipaddress.ip_address(ip_str.split("%", 1)[0].strip())
        if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
            addr = addr.ipv4_mapped
        if addr.is_loopback:
            return True
        if isinstance(addr, ipaddress.IPv4Address):
            return any(addr in net for net in _LAN_NETWORKS)
        return False
    except Exception:
        return False


def _secure_zero_bytearray(buf: bytearray) -> None:
    if not buf:
        return
    try:
        raw = (ctypes.c_char * len(buf)).from_buffer(buf)
        ctypes.memset(raw, 0, len(buf))
    except Exception:
        for i in range(len(buf)):
            buf[i] = 0


# ============================================================
# Windows DPAPI (CRYPTPROTECT_LOCAL_MACHINE) Helpers
# ============================================================
class _DATA_BLOB(ctypes.Structure):
    _fields_ = [
        ("cbData", wintypes.DWORD),
        ("pbData", ctypes.POINTER(ctypes.c_ubyte)),
    ]


def dpapi_protect_machine(plain_bytes: bytes) -> bytes:
    crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.LocalFree.argtypes = [ctypes.c_void_p]

    in_buf = (ctypes.c_ubyte * len(plain_bytes)).from_buffer_copy(plain_bytes)
    ent_buf = (ctypes.c_ubyte * len(DPAPI_ENTROPY)).from_buffer_copy(DPAPI_ENTROPY)
    in_blob = _DATA_BLOB(len(plain_bytes), in_buf)
    ent_blob = _DATA_BLOB(len(DPAPI_ENTROPY), ent_buf)
    out_blob = _DATA_BLOB()

    ok = crypt32.CryptProtectData(
        ctypes.byref(in_blob),
        "AllConnectUnlockVault",
        ctypes.byref(ent_blob),
        None,
        None,
        CRYPTPROTECT_LOCAL_MACHINE,
        ctypes.byref(out_blob),
    )
    if not ok:
        raise OSError(f"CryptProtectData failed: {ctypes.get_last_error()}")
    try:
        return ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        k32.LocalFree(out_blob.pbData)


def dpapi_unprotect_machine(cipher_bytes: bytes) -> bytes:
    crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.LocalFree.argtypes = [ctypes.c_void_p]

    in_buf = (ctypes.c_ubyte * len(cipher_bytes)).from_buffer_copy(cipher_bytes)
    ent_buf = (ctypes.c_ubyte * len(DPAPI_ENTROPY)).from_buffer_copy(DPAPI_ENTROPY)
    in_blob = _DATA_BLOB(len(cipher_bytes), in_buf)
    ent_blob = _DATA_BLOB(len(DPAPI_ENTROPY), ent_buf)
    out_blob = _DATA_BLOB()

    ok = crypt32.CryptUnprotectData(
        ctypes.byref(in_blob),
        None,
        ctypes.byref(ent_blob),
        None,
        None,
        CRYPTPROTECT_LOCAL_MACHINE,
        ctypes.byref(out_blob),
    )
    if not ok:
        raise OSError(f"CryptUnprotectData failed: {ctypes.get_last_error()}")
    try:
        return ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        ctypes.memset(out_blob.pbData, 0, out_blob.cbData)
        k32.LocalFree(out_blob.pbData)


# ============================================================
# SYSTEM-only Named Pipe Credential Delivery
# ============================================================
class _SECURITY_ATTRIBUTES(ctypes.Structure):
    _fields_ = [
        ("nLength", wintypes.DWORD),
        ("lpSecurityDescriptor", ctypes.c_void_p),
        ("bInheritHandle", wintypes.BOOL),
    ]


class _OVERLAPPED(ctypes.Structure):
    _fields_ = [
        ("Internal", ctypes.c_void_p),
        ("InternalHigh", ctypes.c_void_p),
        ("Offset", wintypes.DWORD),
        ("OffsetHigh", wintypes.DWORD),
        ("hEvent", wintypes.HANDLE),
    ]


def _log_unlock(msg: str) -> None:
    try:
        log_file = UNLOCK_VAULT_DIR / "unlock_service.log"
        ts = time.strftime("%Y-%m-%d %H:%M:%S")
        with log_file.open("a", encoding="utf-8") as fh:
            fh.write(f"[{ts}] {msg}\n")
    except Exception:
        pass


def push_credential_to_logonui_pipe(
    domain: str,
    username: str,
    password: str,
    timeout_sec: float = 4.0,
) -> bool:
    r"""
    Creates \\.\pipe\AllConnectUnlockPipe restricted ONLY to NT AUTHORITY\SYSTEM
    using non-blocking OVERLAPPED I/O with clean timeout and writes one packet to LogonUI.
    """
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    adv = ctypes.WinDLL("advapi32", use_last_error=True)

    k32.CreateNamedPipeW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.POINTER(_SECURITY_ATTRIBUTES),
    ]
    k32.CreateNamedPipeW.restype = wintypes.HANDLE
    k32.ConnectNamedPipe.argtypes = [wintypes.HANDLE, ctypes.c_void_p]
    k32.ConnectNamedPipe.restype = wintypes.BOOL
    k32.WriteFile.argtypes = [
        wintypes.HANDLE,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
        ctypes.c_void_p,
    ]
    k32.WriteFile.restype = wintypes.BOOL
    k32.CreateEventW.argtypes = [ctypes.c_void_p, wintypes.BOOL, wintypes.BOOL, wintypes.LPCWSTR]
    k32.CreateEventW.restype = wintypes.HANDLE
    k32.ResetEvent.argtypes = [wintypes.HANDLE]
    k32.ResetEvent.restype = wintypes.BOOL
    k32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    k32.WaitForSingleObject.restype = wintypes.DWORD
    k32.GetOverlappedResult.argtypes = [
        wintypes.HANDLE,
        ctypes.c_void_p,
        ctypes.POINTER(wintypes.DWORD),
        wintypes.BOOL,
    ]
    k32.GetOverlappedResult.restype = wintypes.BOOL
    k32.CancelIoEx.argtypes = [wintypes.HANDLE, ctypes.c_void_p]
    k32.CancelIoEx.restype = wintypes.BOOL
    k32.FlushFileBuffers.argtypes = [wintypes.HANDLE]
    k32.DisconnectNamedPipe.argtypes = [wintypes.HANDLE]
    k32.CloseHandle.argtypes = [wintypes.HANDLE]
    k32.LocalFree.argtypes = [ctypes.c_void_p]

    adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(wintypes.ULONG),
    ]
    adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.restype = wintypes.BOOL

    p_sd = ctypes.c_void_p(0)
    ok_sd = adv.ConvertStringSecurityDescriptorToSecurityDescriptorW(
        "D:(A;;GA;;;SY)",
        1,
        ctypes.byref(p_sd),
        None,
    )
    sa = _SECURITY_ATTRIBUTES()
    sa.nLength = ctypes.sizeof(_SECURITY_ATTRIBUTES)
    sa.lpSecurityDescriptor = p_sd.value if ok_sd else None
    sa.bInheritHandle = False

    PIPE_ACCESS_OUTBOUND = 0x00000002
    FILE_FLAG_FIRST_PIPE_INSTANCE = 0x00080000
    FILE_FLAG_OVERLAPPED = 0x40000000
    PIPE_TYPE_BYTE = 0x00000000
    PIPE_WAIT = 0x00000000
    PIPE_REJECT_REMOTE_CLIENTS = 0x00000008
    INVALID_HANDLE_VALUE = wintypes.HANDLE(-1).value
    ERROR_PIPE_CONNECTED = 535
    ERROR_IO_PENDING = 997
    WAIT_OBJECT_0 = 0

    dom_clean = domain.strip()
    if dom_clean in ("", "."):
        dom_clean = socket.gethostname()

    dom_u16 = dom_clean.encode("utf-16-le")
    usr_u16 = username.encode("utf-16-le")
    pwd_u16 = password.encode("utf-16-le")
    header = struct.pack(
        "<IHHHH",
        PIPE_MAGIC,
        PIPE_VERSION,
        len(dom_u16) // 2,
        len(usr_u16) // 2,
        len(pwd_u16) // 2,
    )
    packet = bytearray(header + dom_u16 + usr_u16 + pwd_u16)

    h_pipe = INVALID_HANDLE_VALUE
    h_evt = None
    try:
        h_evt = k32.CreateEventW(None, True, False, None)
        if not h_evt:
            return False

        deadline = time.monotonic() + timeout_sec
        while time.monotonic() < deadline:
            h_pipe = k32.CreateNamedPipeW(
                PIPE_NAME,
                PIPE_ACCESS_OUTBOUND | FILE_FLAG_FIRST_PIPE_INSTANCE | FILE_FLAG_OVERLAPPED,
                PIPE_TYPE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                1,
                8192,
                0,
                1000,
                ctypes.byref(sa) if ok_sd else None,
            )
            if h_pipe and h_pipe != INVALID_HANDLE_VALUE:
                break
            time.sleep(0.15)
        else:
            _log_unlock("CreateNamedPipeW failed / busy")
            return False

        ov = _OVERLAPPED()
        ov.hEvent = h_evt
        connected = bool(k32.ConnectNamedPipe(h_pipe, ctypes.byref(ov)))
        if not connected:
            err = ctypes.get_last_error()
            if err == ERROR_PIPE_CONNECTED:
                connected = True
            elif err == ERROR_IO_PENDING:
                rem_ms = max(500, int((deadline - time.monotonic()) * 1000))
                wres = k32.WaitForSingleObject(h_evt, rem_ms)
                if wres == WAIT_OBJECT_0:
                    dummy = wintypes.DWORD(0)
                    connected = bool(k32.GetOverlappedResult(h_pipe, ctypes.byref(ov), ctypes.byref(dummy), False))
                else:
                    k32.CancelIoEx(h_pipe, ctypes.byref(ov))
                    _log_unlock("Pipe wait timed out (PC likely not on Lock/Login screen)")
                    return False
            else:
                _log_unlock(f"ConnectNamedPipe failed err={err}")
                return False

        if not connected:
            return False

        k32.ResetEvent(h_evt)
        ov_w = _OVERLAPPED()
        ov_w.hEvent = h_evt
        written = wintypes.DWORD(0)
        raw_buf = (ctypes.c_char * len(packet)).from_buffer(packet)
        ok_w = bool(k32.WriteFile(h_pipe, raw_buf, len(packet), ctypes.byref(written), ctypes.byref(ov_w)))
        if not ok_w:
            err = ctypes.get_last_error()
            if err == ERROR_IO_PENDING:
                if k32.WaitForSingleObject(h_evt, 3000) == WAIT_OBJECT_0:
                    ok_w = bool(k32.GetOverlappedResult(h_pipe, ctypes.byref(ov_w), ctypes.byref(written), False))
                else:
                    k32.CancelIoEx(h_pipe, ctypes.byref(ov_w))
                    return False
        k32.FlushFileBuffers(h_pipe)
        k32.DisconnectNamedPipe(h_pipe)
        _log_unlock(f"Pipe delivery ok={ok_w} bytes={written.value}/{len(packet)}")
        return bool(ok_w and written.value == len(packet))
    finally:
        _secure_zero_bytearray(packet)
        if p_sd.value:
            k32.LocalFree(p_sd)
        if h_pipe and h_pipe != INVALID_HANDLE_VALUE:
            k32.CloseHandle(h_pipe)
        if h_evt:
            k32.CloseHandle(h_evt)


# ============================================================
# Unlock Store & Challenge-Response Engine
# ============================================================
class UnlockVaultStore:
    def __init__(self, vault_dir: Path = UNLOCK_VAULT_DIR):
        self.vault_dir = Path(vault_dir)
        self.devices_file = self.vault_dir / "unlock_devices.json"
        self.vault_file = self.vault_dir / "unlock_vault.bin"
        self.config_file = self.vault_dir / "unlock_config.json"

    def is_unlock_enabled(self) -> bool:
        try:
            if not self.config_file.exists():
                return False
            data = json.loads(self.config_file.read_text(encoding="utf-8"))
            return bool(data.get("remote_pc_unlock", False))
        except Exception:
            return False

    def get_pc_id(self) -> str:
        try:
            if self.config_file.exists():
                data = json.loads(self.config_file.read_text(encoding="utf-8"))
                pid = str(data.get("pc_id", "")).strip()
                if pid:
                    return pid
        except Exception as exc:
            _log_unlock(f"Client handler error: {exc!r}")
        return socket.gethostname()

    def get_device_pubkey(self, device_id: str) -> Optional[ec.EllipticCurvePublicKey]:
        try:
            if not self.devices_file.exists():
                return None
            data = json.loads(self.devices_file.read_text(encoding="utf-8"))
            entry = (data.get("devices") or {}).get(device_id)
            if not isinstance(entry, dict):
                return None
            spki_b64 = str(entry.get("public_key_spki_b64", "")).strip()
            if not spki_b64:
                return None
            der = base64.b64decode(spki_b64)
            key = serialization.load_der_public_key(der)
            if isinstance(key, ec.EllipticCurvePublicKey):
                return key
            return None
        except Exception:
            return None

    def load_credentials(self) -> Tuple[str, str, str]:
        if not self.vault_file.exists():
            raise FileNotFoundError("Windows unlock credentials not enrolled")
        cipher = self.vault_file.read_bytes()
        raw = bytearray(dpapi_unprotect_machine(cipher))
        try:
            info = json.loads(bytes(raw).decode("utf-8"))
            return (
                str(info.get("domain", "")),
                str(info.get("username", "")),
                str(info.get("password", "")),
            )
        finally:
            _secure_zero_bytearray(raw)


class UnlockChallengeProtocol:
    """Testable Zero-Trust ECDSA P-256 Challenge-Response verifier & rate limiter."""

    def __init__(
        self,
        store: UnlockVaultStore,
        on_unlock_verified: Optional[Callable[[str, str, str], bool]] = None,
        clock_fn: Callable[[], float] = time.time,
    ):
        self.store = store
        self.on_unlock_verified = on_unlock_verified or push_credential_to_logonui_pipe
        self.clock_fn = clock_fn
        # Track failed attempts & lockouts keyed by IP / device_id
        self._failures: dict[str, int] = {}
        self._lockouts: dict[str, float] = {}

    def _is_locked_out(self, key: str) -> Tuple[bool, int]:
        until = self._lockouts.get(key, 0.0)
        now = self.clock_fn()
        if until > now:
            return True, int(max(1, round(until - now)))
        if key in self._lockouts:
            self._lockouts.pop(key, None)
            self._failures.pop(key, None)
        return False, 0

    def _record_failure(self, key: str) -> None:
        cnt = self._failures.get(key, 0) + 1
        self._failures[key] = cnt
        if cnt >= MAX_FAILED_ATTEMPTS:
            self._lockouts[key] = self.clock_fn() + LOCKOUT_SECONDS

    def _clear_failures(self, key: str) -> None:
        self._failures.pop(key, None)
        self._lockouts.pop(key, None)

    def handle_hello(self, peer_ip: str, device_id: str) -> Tuple[dict, Optional[dict]]:
        dev = str(device_id or "").strip()
        if not dev:
            return {"type": "unlock_result", "ok": False, "error": "Missing device_id"}, None

        for k in (dev, peer_ip):
            locked, rem = self._is_locked_out(k)
            if locked:
                return {
                    "type": "unlock_result",
                    "ok": False,
                    "error": f"Locked out due to failed attempts. Retry in {rem}s.",
                    "retry_after": rem,
                }, None

        if not self.store.is_unlock_enabled():
            return {
                "type": "unlock_result",
                "ok": False,
                "error": "Remote PC Unlock is disabled in Settings",
            }, None

        if self.store.get_device_pubkey(dev) is None:
            self._record_failure(peer_ip)
            return {
                "type": "unlock_result",
                "ok": False,
                "error": "Phone not enrolled for Boot/Lock Unlock",
            }, None

        nonce_bytes = secrets.token_bytes(32)
        ts = int(self.clock_fn())
        pc_id = self.store.get_pc_id()
        session_challenge = {
            "nonce_bytes": nonce_bytes,
            "device_id": dev,
            "pc_id": pc_id,
            "ts": ts,
            "used": False,
            "expires_at": self.clock_fn() + NONCE_TTL_SECONDS,
        }
        reply = {
            "type": "challenge",
            "nonce_b64": base64.b64encode(nonce_bytes).decode("ascii"),
            "pc_id": pc_id,
            "ts": ts,
        }
        return reply, session_challenge

    def handle_proof(
        self,
        peer_ip: str,
        session_challenge: Optional[dict],
        signature_b64: str,
    ) -> dict:
        if session_challenge is None or session_challenge.get("used"):
            self._record_failure(peer_ip)
            return {"type": "unlock_result", "ok": False, "error": "Invalid or replayed challenge"}

        # Single-use nonce: mark consumed immediately before checking signature
        session_challenge["used"] = True
        dev = session_challenge["device_id"]

        for k in (dev, peer_ip):
            locked, rem = self._is_locked_out(k)
            if locked:
                return {
                    "type": "unlock_result",
                    "ok": False,
                    "error": f"Locked out. Retry in {rem}s.",
                    "retry_after": rem,
                }

        now = self.clock_fn()
        ts = int(session_challenge["ts"])
        if now > float(session_challenge["expires_at"]) or abs(now - ts) > NONCE_TTL_SECONDS:
            self._record_failure(dev)
            self._record_failure(peer_ip)
            return {"type": "unlock_result", "ok": False, "error": "Challenge expired"}

        pub_key = self.store.get_device_pubkey(dev)
        if pub_key is None:
            self._record_failure(dev)
            return {"type": "unlock_result", "ok": False, "error": "Unknown device"}

        try:
            sig_bytes = base64.b64decode(str(signature_b64 or ""), validate=True)
        except Exception:
            self._record_failure(dev)
            self._record_failure(peer_ip)
            return {"type": "unlock_result", "ok": False, "error": "Malformed signature"}

        signed_payload = (
            session_challenge["nonce_bytes"]
            + session_challenge["pc_id"].encode("utf-8")
            + dev.encode("utf-8")
            + str(ts).encode("utf-8")
        )
        try:
            pub_key.verify(sig_bytes, signed_payload, ec.ECDSA(hashes.SHA256()))
        except InvalidSignature:
            self._record_failure(dev)
            self._record_failure(peer_ip)
            return {"type": "unlock_result", "ok": False, "error": "Biometric signature invalid"}
        except Exception:
            self._record_failure(dev)
            self._record_failure(peer_ip)
            return {"type": "unlock_result", "ok": False, "error": "Signature verification error"}

        # Proof valid -> clear rate limits & dispatch credential to Credential Provider
        self._clear_failures(dev)
        self._clear_failures(peer_ip)

        try:
            dom, usr, pwd = self.store.load_credentials()
        except Exception:
            return {
                "type": "unlock_result",
                "ok": False,
                "error": "Windows unlock vault not configured (run setup_unlock_admin.py)",
            }

        ok_pipe = False
        try:
            ok_pipe = bool(self.on_unlock_verified(dom, usr, pwd))
        finally:
            del pwd
        if not ok_pipe:
            return {
                "type": "unlock_result",
                "ok": False,
                "error": "PC is not on Lock/Login screen or Credential Provider is not active",
            }
        return {"type": "unlock_result", "ok": True}


class UnlockTcpServer:
    def __init__(
        self,
        port: int = UNLOCK_PORT,
        store: Optional[UnlockVaultStore] = None,
        on_unlock_verified: Optional[Callable[[str, str, str], bool]] = None,
    ):
        self.port = port
        self.store = store or UnlockVaultStore()
        self.protocol = UnlockChallengeProtocol(
            self.store,
            on_unlock_verified=on_unlock_verified,
        )
        self._server: Optional[asyncio.AbstractServer] = None

    async def start(self) -> None:
        self._server = await asyncio.start_server(
            self._handle_client,
            host="0.0.0.0",
            port=self.port,
        )
        _log_unlock(f"Listening on 0.0.0.0:{self.port} (PID={os.getpid()})")

    async def stop(self) -> None:
        if self._server is not None:
            self._server.close()
            try:
                await self._server.wait_closed()
            except Exception:
                pass
            self._server = None

    async def _handle_client(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        peer = writer.get_extra_info("peername")
        peer_ip = str(peer[0]) if peer else ""
        if not is_allowed_lan_ip(peer_ip):
            writer.close()
            return

        session_challenge: Optional[dict] = None
        try:
            for _ in range(4):
                line = await asyncio.wait_for(reader.readline(), timeout=15.0)
                if not line:
                    break
                if len(line) > 8192:
                    break
                msg = json.loads(line.decode("utf-8"))
                mtype = str(msg.get("type", "")).strip()

                if mtype == "unlock_hello":
                    resp, session_challenge = self.protocol.handle_hello(
                        peer_ip, str(msg.get("device_id", ""))
                    )
                    writer.write((json.dumps(resp) + "\n").encode("utf-8"))
                    await writer.drain()
                    if not session_challenge:
                        break
                elif mtype == "unlock_proof":
                    resp = await asyncio.to_thread(
                        self.protocol.handle_proof,
                        peer_ip,
                        session_challenge,
                        str(msg.get("signature_b64", "")),
                    )
                    _log_unlock(f"Proof from {peer_ip}: ok={resp.get('ok')} err={resp.get('error', '')}")
                    writer.write((json.dumps(resp) + "\n").encode("utf-8"))
                    await writer.drain()
                    break
                else:
                    writer.write(
                        (json.dumps({"type": "unlock_result", "ok": False, "error": "Invalid message"}) + "\n").encode("utf-8")
                    )
                    await writer.drain()
                    break
        except Exception as exc:
            _log_unlock(f"Client handler error ({peer_ip}): {exc!r}")
        finally:
            try:
                writer.close()
            except Exception:
                pass


async def _run_service_forever() -> None:
    srv = UnlockTcpServer()
    await srv.start()
    try:
        await asyncio.Future()
    finally:
        await srv.stop()


def main() -> int:
    if "--service" in sys.argv:
        try:
            asyncio.run(_run_service_forever())
        except KeyboardInterrupt:
            pass
        return 0
    print("Run via AllConnectUnlockService or pass --service.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
