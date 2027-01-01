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
import re
import secrets
import socket
import struct
import subprocess
import sys
import threading
import time
from typing import Any, Callable, Optional, Tuple

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from firebase_sync import publish_boot_status
from global_tunnel import DEFAULT_FIREBASE_DB_URL, find_cloudflared_executable, is_valid_trycloudflare_host
from security import effective_client_ip, verify_hmac_signature


UNLOCK_VAULT_DIR = Path(r"C:\ProgramData\AllConnect\unlock")
PROGRAMDATA_DIR = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData")) / "AllConnect"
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
        self.hmac_devices_file = self.vault_dir / "unlock_hmac_devices.json"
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

    def get_config_dict(self) -> dict:
        try:
            if self.config_file.exists():
                data = json.loads(self.config_file.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    return data
        except Exception:
            pass
        return {}

    def get_pc_id(self) -> str:
        data = self.get_config_dict()
        pid = str(data.get("pc_id", "")).strip()
        return pid or socket.gethostname()

    def has_vault(self) -> bool:
        try:
            return self.vault_file.exists()
        except Exception:
            return False

    def list_hmac_device_ids(self) -> list[str]:
        try:
            if not self.hmac_devices_file.exists():
                return []
            data = json.loads(self.hmac_devices_file.read_text(encoding="utf-8"))
            devs = data.get("devices") if isinstance(data, dict) else None
            if isinstance(devs, dict):
                return sorted(str(k) for k in devs.keys() if str(k).strip())
        except Exception:
            pass
        return []

    def list_enrolled_device_ids(self) -> list[str]:
        try:
            if not self.devices_file.exists():
                return []
            data = json.loads(self.devices_file.read_text(encoding="utf-8"))
            devs = data.get("devices") if isinstance(data, dict) else None
            if isinstance(devs, dict):
                return sorted(str(k) for k in devs.keys() if str(k).strip())
        except Exception:
            pass
        return []

    def get_device_hmac_key(self, device_id: str) -> Optional[bytes]:
        try:
            if not self.hmac_devices_file.exists():
                return None
            data = json.loads(self.hmac_devices_file.read_text(encoding="utf-8"))
            entry = (data.get("devices") or {}).get(device_id)
            if not isinstance(entry, dict):
                return None
            sk_b64 = str(entry.get("shared_key", "")).strip()
            if not sk_b64:
                return None
            raw = base64.b64decode(sk_b64)
            return raw if len(raw) == 32 else None
        except Exception:
            return None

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

    def write_public_meta(self) -> None:
        """Writes non-secret unlock status outside ACL-locked vault dir for UI/server."""
        try:
            cfg = self.get_config_dict()
            payload = {
                "credentials_saved": self.has_vault(),
                "remote_pc_unlock": bool(cfg.get("remote_pc_unlock", False)),
                "pc_id": self.get_pc_id(),
                "firebase_db_url_set": bool(str(cfg.get("firebase_db_url", "")).strip()),
                "synced_device_ids": self.list_hmac_device_ids(),
                "enrolled_device_ids": self.list_enrolled_device_ids(),
            }
            meta_file = self.vault_dir.parent / "unlock_meta.json"
            meta_file.parent.mkdir(parents=True, exist_ok=True)
            tmp_file = meta_file.with_suffix(".tmp")
            tmp_file.write_text(json.dumps(payload, indent=2), encoding="utf-8")
            os.replace(tmp_file, meta_file)
        except Exception:
            pass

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
        self._lock = threading.Lock()
        self._failures: dict[str, int] = {}
        self._lockouts: dict[str, float] = {}
        self._seen_nonces: dict[tuple[str, str], float] = {}
        self._pending_http_challenges: dict[str, dict] = {}

    def _is_locked_out(self, key: str) -> Tuple[bool, int]:
        k = str(key or "").strip()
        if not k:
            return False, 0
        with self._lock:
            until = self._lockouts.get(k, 0.0)
            now = self.clock_fn()
            if until > now:
                return True, int(max(1, round(until - now)))
            if k in self._lockouts:
                self._lockouts.pop(k, None)
                self._failures.pop(k, None)
            return False, 0

    def _record_failure(self, key: str) -> None:
        k = str(key or "").strip()
        if not k:
            return
        with self._lock:
            cnt = self._failures.get(k, 0) + 1
            self._failures[k] = cnt
            if cnt >= MAX_FAILED_ATTEMPTS:
                self._lockouts[k] = self.clock_fn() + LOCKOUT_SECONDS

    def _clear_failures(self, key: str) -> None:
        k = str(key or "").strip()
        if not k:
            return
        with self._lock:
            self._failures.pop(k, None)
            self._lockouts.pop(k, None)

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
        with self._lock:
            if session_challenge is None or session_challenge.get("used"):
                already_invalid = True
            else:
                already_invalid = False
                # Single-use nonce: mark consumed immediately before checking signature
                session_challenge["used"] = True
        if already_invalid or session_challenge is None:
            self._record_failure(peer_ip)
            return {"type": "unlock_result", "ok": False, "error": "Invalid or replayed challenge"}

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

    def handle_http_unlock(
        self,
        peer_ip: str,
        method: str,
        path: str,
        headers: dict[str, str],
        body_json: dict,
    ) -> tuple[int, dict]:
        dev_id = str(headers.get("x-ac-device", "") or body_json.get("device_id", "")).strip()
        for k in (dev_id, peer_ip):
            if not k:
                continue
            locked, rem = self._is_locked_out(k)
            if locked:
                return 429, {
                    "ok": False,
                    "error": f"Locked out. Retry in {rem}s.",
                    "retry_after": rem,
                }

        if not self.store.is_unlock_enabled():
            return 403, {"ok": False, "error": "Remote PC Unlock is disabled in Settings"}

        hmac_key = self.store.get_device_hmac_key(dev_id)
        if hmac_key is None:
            self._record_failure(peer_ip)
            return 401, {"ok": False, "error": "Unauthorized or unsynced unlock device"}

        with self._lock:
            ok_sig, sig_err = verify_hmac_signature(
                shared_key=hmac_key,
                method=method,
                path=path,
                device_id=dev_id,
                ts_raw=headers.get("x-ac-ts", ""),
                nonce=headers.get("x-ac-nonce", ""),
                sig_raw=headers.get("x-ac-sig", ""),
                seen_nonces=self._seen_nonces,
            )
        if not ok_sig:
            if peer_ip:
                self._record_failure(peer_ip)
            elif dev_id:
                self._record_failure(dev_id)
            return 401, {"ok": False, "error": sig_err}

        mode = str(body_json.get("mode", "")).strip().lower()
        if mode not in ("ecdsa_hello", "ecdsa_proof", "hmac_unlock"):
            return 400, {"ok": False, "error": "Missing or invalid unlock mode"}

        if mode == "ecdsa_hello":
            reply, ch = self.handle_hello(peer_ip, dev_id)
            if ch is None:
                err_msg = str(reply.get("error", "Rejected"))
                err_low = err_msg.lower()
                code = 429 if ("locked" in err_low or "too many" in err_low or "wait" in err_low) else 403
                return code, {"ok": False, "error": err_msg}
            ch_id = secrets.token_urlsafe(16)
            now_v = self.clock_fn()
            with self._lock:
                self._pending_http_challenges[ch_id] = ch
                # Prune stale pending challenges
                expired = [
                    k
                    for k, v in self._pending_http_challenges.items()
                    if now_v > float(v.get("expires_at", 0))
                ]
                for k in expired:
                    self._pending_http_challenges.pop(k, None)
            return 200, {"ok": True, "challenge_id": ch_id, **reply}

        if mode == "ecdsa_proof":
            ch_id = str(body_json.get("challenge_id", "")).strip()
            with self._lock:
                ch = self._pending_http_challenges.pop(ch_id, None)
            res = self.handle_proof(peer_ip, ch, str(body_json.get("signature_b64", "")))
            if res.get("ok"):
                return 200, res
            err_low = str(res.get("error", "")).lower()
            status_code = 409 if "lock/login screen" in err_low else 401
            return status_code, res

        # Default authenticated HMAC unlock (device biometric verified on phone prior to signing)
        self._clear_failures(dev_id)
        self._clear_failures(peer_ip)
        try:
            dom, usr, pwd = self.store.load_credentials()
        except Exception:
            return 503, {"ok": False, "error": "Windows unlock vault not configured"}

        ok_pipe = False
        try:
            ok_pipe = bool(self.on_unlock_verified(dom, usr, pwd))
        finally:
            del pwd
        if not ok_pipe:
            return 409, {
                "ok": False,
                "error": "PC is not on Lock/Login screen or Credential Provider is not active",
            }
        return 200, {"ok": True, "pc_locked": False}


def _ensure_audio_apo_acl(apo_dir: Path) -> None:
    """Locks C:\\ProgramData\\AllConnect\\audio_apo to SYSTEM+Admins full, Users read/execute only."""
    if sys.platform != "win32":
        return
    try:
        apo_dir.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            [
                "icacls",
                str(apo_dir),
                "/inheritance:r",
                "/grant:r",
                "NT AUTHORITY\\SYSTEM:(OI)(CI)F",
                "/grant:r",
                "BUILTIN\\Administrators:(OI)(CI)F",
                "/grant:r",
                "BUILTIN\\Users:(OI)(CI)RX",
                "/T",
                "/C",
                "/Q",
            ],
            capture_output=True,
            timeout=15,
            check=False,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except Exception:
        pass


def _verify_authenticode_valid(dll_path: Path) -> bool:
    """Checks that a DLL carries a valid Windows Authenticode signature before SYSTEM copies it."""
    if sys.platform != "win32":
        return False
    try:
        escaped = str(dll_path).replace("'", "''")
        proc = subprocess.run(
            [
                "powershell.exe",
                "-NoProfile",
                "-Command",
                f"(Get-AuthenticodeSignature -LiteralPath '{escaped}').Status",
            ],
            capture_output=True,
            text=True,
            timeout=12,
            check=False,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        return (proc.stdout or "").strip().lower() == "valid"
    except Exception:
        return False


def _verify_loopback_peer_is_trusted_engine(peer_port: int, server_port: int = 8769) -> bool:
    """Authenticates a loopback TCP caller via GetExtendedTcpTable + QueryFullProcessImageNameW."""
    if sys.platform != "win32" or peer_port <= 0:
        return False
    try:
        import socket as _sock

        iphlpapi = ctypes.WinDLL("iphlpapi", use_last_error=True)
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)

        AF_INET = 2
        TCP_TABLE_OWNER_PID_ALL = 5
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000

        class _MIB_TCPROW_OWNER_PID(ctypes.Structure):
            _fields_ = [
                ("dwState", wintypes.DWORD),
                ("dwLocalAddr", wintypes.DWORD),
                ("dwLocalPort", wintypes.DWORD),
                ("dwRemoteAddr", wintypes.DWORD),
                ("dwRemotePort", wintypes.DWORD),
                ("dwOwningPid", wintypes.DWORD),
            ]

        size = wintypes.DWORD(0)
        iphlpapi.GetExtendedTcpTable(None, ctypes.byref(size), False, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0)
        if size.value == 0:
            return False
        buf = ctypes.create_string_buffer(size.value)
        rc = iphlpapi.GetExtendedTcpTable(buf, ctypes.byref(size), False, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0)
        if rc != 0:
            return False

        num_entries = ctypes.cast(buf, ctypes.POINTER(wintypes.DWORD)).contents.value
        row_size = ctypes.sizeof(_MIB_TCPROW_OWNER_PID)
        offset = ctypes.sizeof(wintypes.DWORD)
        caller_pid = 0
        for i in range(num_entries):
            row = _MIB_TCPROW_OWNER_PID.from_buffer(buf, offset + i * row_size)
            local_port = _sock.ntohs(row.dwLocalPort & 0xFFFF)
            remote_port = _sock.ntohs(row.dwRemotePort & 0xFFFF)
            if local_port == peer_port and remote_port == server_port:
                caller_pid = int(row.dwOwningPid)
                break
        if caller_pid <= 0:
            return False

        k32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        k32.OpenProcess.restype = wintypes.HANDLE
        k32.QueryFullProcessImageNameW.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD)]
        k32.QueryFullProcessImageNameW.restype = wintypes.BOOL
        k32.CloseHandle.argtypes = [wintypes.HANDLE]
        k32.CloseHandle.restype = wintypes.BOOL

        h_proc = k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, caller_pid)
        if not h_proc:
            return False
        try:
            exe_buf = ctypes.create_unicode_buffer(1024)
            exe_len = wintypes.DWORD(len(exe_buf))
            if not k32.QueryFullProcessImageNameW(h_proc, 0, exe_buf, ctypes.byref(exe_len)):
                return False
            exe_path = exe_buf.value.lower().replace("/", "\\")
        finally:
            k32.CloseHandle(h_proc)

        exe_name = os.path.basename(exe_path)
        if exe_name == "allconnectengine.exe":
            return True
        if exe_name in ("python.exe", "pythonw.exe") and (
            "\\all-connect\\" in exe_path or "\\allconnect\\" in exe_path or "\\program files" in exe_path
        ):
            return True
        return False
    except Exception:
        return False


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
        if self.store.vault_dir == UNLOCK_VAULT_DIR:
            self.store.write_public_meta()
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

    @staticmethod
    async def _send_http_json(writer: asyncio.StreamWriter, status: int, data: dict) -> None:
        reason = {
            200: "OK",
            400: "Bad Request",
            401: "Unauthorized",
            403: "Forbidden",
            404: "Not Found",
            409: "Conflict",
            429: "Too Many Requests",
            503: "Service Unavailable",
        }.get(status, "OK")
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        hdr = (
            f"HTTP/1.1 {status} {reason}\r\n"
            f"Content-Type: application/json; charset=utf-8\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Cache-Control: no-store\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("ascii")
        writer.write(hdr + body)
        await writer.drain()

    async def _handle_http_request(
        self,
        first_line: bytes,
        peer_ip: str,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        try:
            parts = first_line.decode("iso-8859-1", errors="replace").strip().split(" ")
            method = parts[0].upper() if parts else "GET"
            raw_target = parts[1] if len(parts) > 1 else "/"
            clean_path = raw_target.split("?", 1)[0]

            headers: dict[str, str] = {}
            for _ in range(64):
                hline = await asyncio.wait_for(reader.readline(), timeout=5.0)
                if hline in (b"\r\n", b"\n", b""):
                    break
                hstr = hline.decode("iso-8859-1", errors="replace").strip()
                if ":" in hstr:
                    k, v = hstr.split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            te = headers.get("transfer-encoding", "").lower()
            if "chunked" in te:
                buf = bytearray()
                while True:
                    sz_line = await asyncio.wait_for(reader.readline(), timeout=5.0)
                    if not sz_line:
                        break
                    sz_str = sz_line.decode("ascii", errors="ignore").split(";", 1)[0].strip()
                    if not sz_str:
                        continue
                    try:
                        chunk_sz = int(sz_str, 16)
                    except ValueError:
                        await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid chunked body"})
                        return
                    if chunk_sz < 0:
                        await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid chunked body"})
                        return
                    if chunk_sz == 0:
                        while True:
                            tr = await asyncio.wait_for(reader.readline(), timeout=5.0)
                            if tr in (b"\r\n", b"\n", b""):
                                break
                        break
                    if len(buf) + chunk_sz > 65536:
                        await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid body size"})
                        return
                    buf.extend(await asyncio.wait_for(reader.readexactly(chunk_sz), timeout=8.0))
                    await asyncio.wait_for(reader.readline(), timeout=5.0)
                body_bytes = bytes(buf)
            else:
                cl_raw = headers.get("content-length", "").strip()
                try:
                    clen = int(cl_raw) if cl_raw else 0
                except ValueError:
                    await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid Content-Length"})
                    return
                if clen < 0 or clen > 65536:
                    await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid Content-Length"})
                    return
                body_bytes = await asyncio.wait_for(reader.readexactly(clen), timeout=8.0) if clen > 0 else b""

            if method == "GET" and clean_path == "/health":
                is_strict_local = (
                    peer_ip in ("127.0.0.1", "::1", "::ffff:127.0.0.1")
                    and "cf-connecting-ip" not in headers
                    and "x-forwarded-for" not in headers
                )
                health_payload = {
                    "ok": True,
                    "mode": "boot_unlock",
                    "pc_id": self.store.get_pc_id(),
                    "enabled": self.store.is_unlock_enabled(),
                }
                if is_strict_local:
                    health_payload.update(
                        {
                            "vault_ready": self.store.has_vault(),
                            "hmac_device_ids": self.store.list_hmac_device_ids(),
                            "enrolled_device_ids": self.store.list_enrolled_device_ids(),
                        }
                    )
                await self._send_http_json(writer, 200, health_payload)
                return

            if method == "POST" and clean_path == "/internal/audio-toggle":
                is_strict_local = (
                    peer_ip in ("127.0.0.1", "::1", "::ffff:127.0.0.1")
                    and "cf-connecting-ip" not in headers
                    and "x-forwarded-for" not in headers
                )
                if not is_strict_local:
                    await self._send_http_json(writer, 403, {"ok": False, "error": "Forbidden"})
                    return
                try:
                    body_json = json.loads(body_bytes.decode("utf-8")) if body_bytes else {}
                except Exception:
                    body_json = {}
                act = str((body_json or {}).get("action", "")).strip().lower()
                if act not in ("enable", "disable", "upgrade", "uninstall"):
                    await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid action"})
                    return
                apo_dir = PROGRAMDATA_DIR / "audio_apo"
                apo_dir.mkdir(parents=True, exist_ok=True)
                await asyncio.to_thread(_ensure_audio_apo_acl, apo_dir)
                if act == "upgrade":
                    # Never copy an unverified user-writable DLL under NT AUTHORITY\SYSTEM.
                    # Only accept a valid Authenticode-signed DLL matching a SYSTEM-trusted signer;
                    # otherwise instruct caller to fall back to elevated UAC trigger_apo_setup().
                    import shutil
                    raw_dll = str((body_json or {}).get("dll_source", "")).strip()
                    if not raw_dll:
                        await self._send_http_json(
                            writer,
                            403,
                            {"ok": False, "error": "uac_required", "message": "System DLL upgrade requires UAC elevation."},
                        )
                        return
                    try:
                        dll_src = Path(raw_dll)
                        if dll_src.is_symlink():
                            await self._send_http_json(writer, 403, {"ok": False, "error": "Symlink DLL source rejected"})
                            return
                        resolved_dll = dll_src.resolve(strict=True)
                        with open(resolved_dll, "rb") as fh:
                            if fh.read(2) != b"MZ":
                                await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid PE header"})
                                return
                        sig_ok = await asyncio.to_thread(_verify_authenticode_valid, resolved_dll)
                        if not sig_ok:
                            await self._send_http_json(
                                writer,
                                403,
                                {
                                    "ok": False,
                                    "error": "uac_required",
                                    "message": "DLL is not Authenticode-signed; use UAC elevation (trigger_apo_setup).",
                                },
                            )
                            return
                        dst_dll = apo_dir / "AllConnectAudioAPO.dll"
                        if dst_dll.exists():
                            try:
                                dst_dll.rename(apo_dir / f"AllConnectAudioAPO.dll.old.{int(time.time())}")
                            except OSError:
                                try:
                                    subprocess.run(
                                        ["net", "stop", "audiosrv"],
                                        capture_output=True,
                                        timeout=10,
                                        creationflags=subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0,
                                    )
                                except Exception:
                                    pass
                                if dst_dll.exists():
                                    try:
                                        dst_dll.rename(apo_dir / f"AllConnectAudioAPO.dll.old.{int(time.time())}")
                                    except OSError:
                                        pass
                        shutil.copy2(resolved_dll, dst_dll)
                    except Exception as exc:
                        await self._send_http_json(writer, 400, {"ok": False, "error": f"DLL staging failed: {exc}"})
                        return
                script_name = "register_audio_apo.ps1" if act in ("enable", "upgrade") else "unregister_audio_apo.ps1"
                script = apo_dir / script_name
                if not script.is_file():
                    await self._send_http_json(writer, 404, {"ok": False, "error": "Audio engine script not staged"})
                    return
                backup = apo_dir / "oem_audio_original_backup.json"
                log_file = apo_dir / "apo_setup.log"
                args = [
                    "powershell.exe",
                    "-NoProfile",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-File",
                    str(script),
                ]
                if act in ("enable", "upgrade"):
                    args += ["-DllSource", str(apo_dir / "AllConnectAudioAPO.dll")]
                args += [
                    "-BackupPath",
                    str(backup),
                    "-LogFile",
                    str(log_file),
                    "-Silent",
                ]
                if act == "disable":
                    args.append("-DetachOnly")
                try:
                    kw: dict = {"capture_output": True, "text": True, "timeout": 35}
                    if sys.platform == "win32":
                        kw["creationflags"] = subprocess.CREATE_NO_WINDOW
                    proc = await asyncio.to_thread(subprocess.run, args, **kw)
                    ok_toggle = proc.returncode == 0
                    await self._send_http_json(
                        writer,
                        200 if ok_toggle else 500,
                        {
                            "ok": ok_toggle,
                            "action": act,
                            "rc": proc.returncode,
                            "error": (proc.stderr or proc.stdout or "").strip()[:300] if not ok_toggle else "",
                        },
                    )
                except Exception as exc:
                    await self._send_http_json(writer, 500, {"ok": False, "error": str(exc)})
                return

            if method == "POST" and clean_path == "/internal/unpair-cleanup":
                is_strict_local = (
                    peer_ip in ("127.0.0.1", "::1", "::ffff:127.0.0.1")
                    and "cf-connecting-ip" not in headers
                    and "x-forwarded-for" not in headers
                )
                if not is_strict_local:
                    await self._send_http_json(writer, 403, {"ok": False, "error": "Forbidden"})
                    return
                peername = writer.get_extra_info("peername")
                peer_port = int(peername[1]) if isinstance(peername, (tuple, list)) and len(peername) >= 2 else 0
                if sys.platform == "win32" and peer_port > 0:
                    trusted_caller = await asyncio.to_thread(
                        _verify_loopback_peer_is_trusted_engine, peer_port, self.port
                    )
                    if not trusted_caller:
                        await self._send_http_json(
                            writer,
                            403,
                            {"ok": False, "error": "Untrusted loopback caller"},
                        )
                        return
                removed: list[str] = []
                for fname in ("unlock_devices.json", "unlock_hmac_devices.json"):
                    fpath = self.store.vault_dir / fname
                    try:
                        if fpath.exists():
                            fpath.unlink()
                            removed.append(fname)
                    except Exception:
                        pass
                self.store.write_public_meta()
                await self._send_http_json(writer, 200, {"ok": True, "removed": removed})
                return

            if method == "POST" and clean_path == "/unlock":
                try:
                    body_json = json.loads(body_bytes.decode("utf-8")) if body_bytes else {}
                    if not isinstance(body_json, dict):
                        body_json = {}
                except Exception:
                    await self._send_http_json(writer, 400, {"ok": False, "error": "Invalid JSON"})
                    return
                status, resp = await asyncio.to_thread(
                    self.protocol.handle_http_unlock,
                    effective_client_ip(peer_ip, headers),
                    method,
                    clean_path,
                    headers,
                    body_json,
                )
                _log_unlock(f"HTTP /unlock from {peer_ip}: status={status} ok={resp.get('ok')}")
                await self._send_http_json(writer, status, resp)
                return

            await self._send_http_json(writer, 404, {"ok": False, "error": "Not Found"})
        except Exception as exc:
            _log_unlock(f"HTTP handler error ({peer_ip}): {exc!r}")

    async def _handle_client(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        peer = writer.get_extra_info("peername")
        peer_ip = str(peer[0]) if peer else ""
        session_challenge: Optional[dict] = None
        try:
            first_line = await asyncio.wait_for(reader.readline(), timeout=15.0)
            if not first_line or len(first_line) > 8192:
                return

            if not is_allowed_lan_ip(peer_ip):
                return

            if first_line.startswith((b"GET ", b"POST ", b"HEAD ", b"PUT ")):
                await self._handle_http_request(first_line, peer_ip, reader, writer)
                return

            line: bytes | None = first_line
            for _ in range(4):
                if line is None:
                    line = await asyncio.wait_for(reader.readline(), timeout=15.0)
                if not line or len(line) > 8192:
                    break
                msg = json.loads(line.decode("utf-8"))
                line = None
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


_TRY_CF_RE = re.compile(r"https://([a-zA-Z0-9-]+\.trycloudflare\.com)")


def _is_main_gateway_alive(port: int = 8765) -> bool:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(0.6)
    try:
        sock.connect(("127.0.0.1", port))
        return True
    except OSError:
        return False
    finally:
        sock.close()


class _BootTunnelSupervisor:
    """Runs temporary cloudflared tunnel on port 8769 ONLY before user login (8765 down)."""

    def __init__(self, store: UnlockVaultStore) -> None:
        self.store = store
        self._proc: Optional[subprocess.Popen[str]] = None
        self._stopping = False
        self._boot_url = ""
        self._boot_published = False

    def _kill_proc(self) -> None:
        p = self._proc
        self._proc = None
        if p is not None and p.poll() is None:
            try:
                p.terminate()
                p.wait(timeout=2.5)
            except Exception:
                try:
                    p.kill()
                except Exception:
                    pass

    @staticmethod
    def _gather_local_ips() -> list[str]:
        try:
            from discovery import get_all_local_ips

            ips = get_all_local_ips()
            if ips:
                return ips
        except Exception:
            pass
        ips_fallback: list[str] = []
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.connect(("8.8.8.8", 80))
                ip = str(s.getsockname()[0]).strip()
                if ip and not ip.startswith("127.") and not ip.startswith("169.254."):
                    ips_fallback.append(ip)
        except Exception:
            pass
        return ips_fallback

    def _publish_boot(self, boot_url: str, boot_mode: bool) -> bool:
        cfg = self.store.get_config_dict()
        fb_url = str(cfg.get("firebase_db_url", "")).strip() or DEFAULT_FIREBASE_DB_URL
        pc_id = str(cfg.get("pc_id", "")).strip() or socket.gethostname()
        if not fb_url or not pc_id:
            if not boot_mode:
                self._boot_published = False
            return False
        local_ips = self._gather_local_ips()
        try:
            ok = bool(
                publish_boot_status(
                    db_url=fb_url,
                    pc_id=pc_id,
                    pc_name=socket.gethostname(),
                    boot_unlock_url=boot_url,
                    boot_mode=boot_mode,
                    local_ips=local_ips,
                )
            )
            self._boot_published = bool(ok and boot_mode)
            if not ok:
                _log_unlock(
                    f"Firebase boot publish failed (boot_mode={boot_mode}); will retry if still booting."
                )
            return ok
        except Exception as exc:
            _log_unlock(f"Firebase boot publish error: {exc!r}")
            if not boot_mode:
                self._boot_published = False
            return False

    async def run(self) -> None:
        await asyncio.sleep(5.0)
        while not self._stopping:
            try:
                gateway_alive = await asyncio.to_thread(_is_main_gateway_alive, 8765)
                if gateway_alive:
                    if self._proc is not None or self._boot_url or self._boot_published:
                        _log_unlock("Main gateway 8765 active — stopping temporary boot tunnel.")
                        await asyncio.to_thread(self._kill_proc)
                        self._boot_url = ""
                        self._boot_published = False
                        await asyncio.to_thread(self._publish_boot, "", False)
                    await asyncio.sleep(5.0)
                    continue

                if not self.store.is_unlock_enabled():
                    await asyncio.sleep(8.0)
                    continue

                if self._proc is None or self._proc.poll() is not None:
                    self._boot_url = ""
                    self._boot_published = False
                    cfg = self.store.get_config_dict()
                    cf_exe = str(cfg.get("cloudflared_exe", "")).strip()
                    if not cf_exe or not Path(cf_exe).is_file():
                        cf_exe = find_cloudflared_executable(UNLOCK_VAULT_DIR) or ""
                    if cf_exe and Path(cf_exe).is_file():
                        kw: dict[str, Any] = {
                            "stdout": subprocess.PIPE,
                            "stderr": subprocess.STDOUT,
                            "text": True,
                            "encoding": "utf-8",
                            "errors": "replace",
                            "bufsize": 1,
                        }
                        if sys.platform == "win32":
                            kw["creationflags"] = subprocess.CREATE_NO_WINDOW
                        self._proc = subprocess.Popen(
                            [
                                cf_exe,
                                "tunnel",
                                "--url",
                                f"http://127.0.0.1:{UNLOCK_PORT}",
                                "--no-autoupdate",
                            ],
                            **kw,
                        )
                        _log_unlock("Pre-login boot tunnel started -> 127.0.0.1:8769")
                        self._boot_started_at = time.monotonic()
                        asyncio.create_task(self._read_boot_url(self._proc))
                elif not self._boot_url and (time.monotonic() - getattr(self, "_boot_started_at", 0.0)) > 25.0:
                    _log_unlock("Boot tunnel startup watchdog expired (25s); restarting boot tunnel.")
                    await asyncio.to_thread(self._kill_proc)
                elif self._boot_url and not self._boot_published:
                    await asyncio.to_thread(self._publish_boot, self._boot_url, True)
                await asyncio.sleep(5.0)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                _log_unlock(f"Boot tunnel error: {exc!r}")
                await asyncio.sleep(5.0)

    async def _read_boot_url(self, proc: subprocess.Popen[str]) -> None:
        if proc.stdout is None:
            return
        announced = False
        while not self._stopping and self._proc is proc:
            line = await asyncio.to_thread(proc.stdout.readline)
            if not line:
                break
            if announced:
                continue
            m = _TRY_CF_RE.search(line)
            if m and is_valid_trycloudflare_host(m.group(1)):
                announced = True
                self._boot_url = f"https://{m.group(1)}"
                _log_unlock(f"Pre-login boot tunnel ready: {self._boot_url}")
                await asyncio.to_thread(self._publish_boot, self._boot_url, True)

    async def stop(self) -> None:
        self._stopping = True
        await asyncio.to_thread(self._kill_proc)
        if self._boot_url or self._boot_published:
            self._boot_url = ""
            self._boot_published = False
            await asyncio.to_thread(self._publish_boot, "", False)


async def _run_service_forever() -> None:
    srv = UnlockTcpServer()
    await srv.start()
    boot_sup = _BootTunnelSupervisor(srv.store)
    boot_task = asyncio.create_task(boot_sup.run())
    try:
        await asyncio.Future()
    finally:
        boot_task.cancel()
        try:
            await boot_task
        except asyncio.CancelledError:
            pass
        await boot_sup.stop()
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
