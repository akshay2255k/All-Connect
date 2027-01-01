import base64
import hashlib
import hmac
import json
import os
import secrets
import socket
import time
import uuid
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import (
    X25519PrivateKey,
    X25519PublicKey,
)
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from app_paths import get_data_dir, get_programdata_dir

BASE_DIR = get_data_dir()
IDENTITY_FILE = BASE_DIR / "pc_identity.json"
PAIRED_DEVICES_FILE = BASE_DIR / "paired_devices.json"
PROTOCOL_INFO = b"AllConnect-v1-AES256GCM"
PAIRING_TTL_SECONDS = 60
PAIRING_GRACE_TTL_SECONDS = 120
HMAC_SKEW_SECONDS = 180
TOKEN_DEFAULT_TTL_SECONDS = 900

_FORBIDDEN_FILENAMES = {
    "pc_identity.json",
    "paired_devices.json",
    "transfer_keys.json",
    "vlc_cinema_config.json",
    "global_tunnel_config.json",
    "server.log",
    "all_connect_settings.json",
    "favorite_apps.json",
    "unlock_vault.bin",
    "unlock_devices.json",
    "unlock_hmac_devices.json",
    "unlock_config.json",
    "unlock_enrollment_staging.json",
}


def effective_client_ip(peer_ip: str, headers: dict[str, str] | None = None) -> str:
    """Resolves real client IP behind Cloudflare Tunnel; never returns 127.0.0.1 for rate-limiting."""
    ip = str(peer_ip or "").strip()
    if ip not in ("127.0.0.1", "::1", "::ffff:127.0.0.1"):
        return ip
    hdrs = headers or {}
    cf_ip = str(hdrs.get("cf-connecting-ip", "")).strip()
    if cf_ip:
        return cf_ip
    if str(hdrs.get("cf-ray", "")).strip():
        xff = str(hdrs.get("x-forwarded-for", "")).strip()
        if xff:
            first = xff.split(",", 1)[0].strip()
            if first:
                return first
    return ""


def b64e(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def b64d(text: str) -> bytes:
    return base64.b64decode(text.encode("ascii"))


def make_fingerprint(public_key_bytes: bytes) -> str:
    digest = hashlib.sha256(public_key_bytes).hexdigest().upper()
    return ":".join(digest[i:i + 4] for i in range(0, 16, 4))


def derive_shared_key(
    my_private_key: X25519PrivateKey,
    peer_public_key_bytes: bytes,
    pairing_token_bytes: bytes,
) -> bytes:
    peer_pub = X25519PublicKey.from_public_bytes(peer_public_key_bytes)
    shared_secret = my_private_key.exchange(peer_pub)
    hkdf = HKDF(
        algorithm=hashes.SHA256(),
        length=32,
        salt=pairing_token_bytes,
        info=PROTOCOL_INFO,
    )
    return hkdf.derive(shared_secret)


def encrypt_payload(aes_key: bytes, data: dict, aad_text: str = "AllConnect-v1") -> dict:
    nonce = os.urandom(12)
    plaintext = json.dumps(data, ensure_ascii=False).encode("utf-8")
    ciphertext = AESGCM(aes_key).encrypt(nonce, plaintext, aad_text.encode("utf-8"))
    return {
        "v": 1,
        "nonce": b64e(nonce),
        "ciphertext": b64e(ciphertext),
    }


def decrypt_payload(aes_key: bytes, packet: dict, aad_text: str = "AllConnect-v1") -> dict:
    nonce = b64d(packet["nonce"])
    ciphertext = b64d(packet["ciphertext"])
    plaintext = AESGCM(aes_key).decrypt(nonce, ciphertext, aad_text.encode("utf-8"))
    return json.loads(plaintext.decode("utf-8"))


def compute_hmac_sig_b64(
    shared_key: bytes,
    method: str,
    path: str,
    device_id: str,
    ts: int | str,
    nonce: str,
) -> str:
    canonical = f"{method.upper()}\n{path}\n{device_id}\n{ts}\n{nonce}".encode("utf-8")
    digest = hmac.new(shared_key, canonical, hashlib.sha256).digest()
    return base64.b64encode(digest).decode("ascii")


def verify_hmac_signature(
    shared_key: bytes,
    method: str,
    path: str,
    device_id: str,
    ts_raw: str | int,
    nonce: str,
    sig_raw: str,
    seen_nonces: dict[tuple[str, str], float] | None = None,
    skew_seconds: int = HMAC_SKEW_SECONDS,
) -> tuple[bool, str]:
    dev = str(device_id or "").strip()
    nc = str(nonce or "").strip()
    sig = str(sig_raw or "").strip()
    if not dev or not nc or len(nc) < 8 or not sig:
        return False, "Missing HMAC authentication headers"
    try:
        ts_val = int(str(ts_raw).strip())
    except (ValueError, TypeError):
        return False, "Invalid timestamp"

    now = time.time()
    if abs(now - ts_val) > skew_seconds:
        return False, "Timestamp outside acceptable window"

    if seen_nonces is not None:
        cutoff = now - (skew_seconds + 30)
        stale = [k for k, t in seen_nonces.items() if t < cutoff]
        for k in stale:
            seen_nonces.pop(k, None)
        if (dev, nc) in seen_nonces:
            return False, "Replayed nonce rejected"

    canonical = f"{method.upper()}\n{path}\n{dev}\n{ts_val}\n{nc}".encode("utf-8")
    expected_bytes = hmac.new(shared_key, canonical, hashlib.sha256).digest()
    expected_b64 = base64.b64encode(expected_bytes).decode("ascii")
    expected_hex = expected_bytes.hex()

    matched = hmac.compare_digest(sig, expected_b64) or hmac.compare_digest(
        sig.lower(), expected_hex
    )
    if not matched:
        return False, "Invalid HMAC signature"

    if seen_nonces is not None:
        if len(seen_nonces) >= 10000:
            overflow = len(seen_nonces) - 9000
            for old_k in list(seen_nonces.keys())[:overflow]:
                seen_nonces.pop(old_k, None)
        seen_nonces[(dev, nc)] = now
    return True, "OK"


class AuthRateLimiter:
    """Progressive in-memory brute-force cooldown with 0ms overhead for valid requests."""

    def __init__(
        self,
        max_failures: int = 5,
        window_sec: float = 120.0,
        max_cooldown_sec: float = 120.0,
    ) -> None:
        self.max_failures = max_failures
        self.window_sec = window_sec
        self.max_cooldown_sec = max_cooldown_sec
        self._failures: dict[str, list[float]] = {}
        self._blocked_until: dict[str, float] = {}

    def is_blocked(self, key: str) -> tuple[bool, int]:
        if not key:
            return False, 0
        now = time.monotonic()
        until = self._blocked_until.get(key, 0.0)
        if until > now:
            return True, int(max(1, round(until - now)))
        if key in self._blocked_until:
            self._blocked_until.pop(key, None)
        return False, 0

    def record_failure(self, key: str) -> int:
        if not key:
            return 0
        now = time.monotonic()
        cutoff = now - self.window_sec
        bucket = [t for t in self._failures.get(key, []) if t >= cutoff]
        bucket.append(now)
        if key not in self._failures and len(self._failures) >= 2000:
            for old_k in list(self._failures.keys())[:250]:
                self._failures.pop(old_k, None)
                self._blocked_until.pop(old_k, None)
        self._failures[key] = bucket
        if len(bucket) >= self.max_failures:
            exponent = min(6, len(bucket) - self.max_failures)
            cooldown = min(self.max_cooldown_sec, 5.0 * (2**exponent))
            self._blocked_until[key] = now + cooldown
            return int(cooldown)
        return 0

    def clear(self, key: str) -> None:
        if not key:
            return
        self._failures.pop(key, None)
        self._blocked_until.pop(key, None)


def is_safe_pc_path(raw_path: str) -> tuple[bool, Path | None, str]:
    """Canonicalizes PC path and blocks traversal, null bytes, ADS, and protected OS/vault locations."""
    if not raw_path or "\x00" in raw_path:
        return False, None, "Invalid path"
    # Reject NTFS Alternate Data Streams and colons after drive-letter index 1
    if ":" in raw_path[2:]:
        return False, None, "Alternate Data Streams / invalid colon denied"
    norm_raw = raw_path.replace("\\", "/")
    parts = norm_raw.split("/")
    if any(part == ".." for part in parts):
        return False, None, "Path traversal denied"
    # Reject trailing dots or spaces on Windows path segments
    for part in parts:
        if part and part != "." and part != part.rstrip(". "):
            return False, None, "Invalid trailing dot or space in path"
    try:
        expanded = Path(raw_path).expanduser()
        if not expanded.is_absolute():
            return False, None, "Absolute path required"
        resolved = expanded.resolve(strict=False)
    except Exception:
        return False, None, "Unresolvable path"

    norm_str = str(resolved).lower().replace("/", "\\")
    if resolved.name.lower() in _FORBIDDEN_FILENAMES:
        return False, None, "Access to protected config/vault file denied"

    progdata = get_programdata_dir()
    unlock_dir = str(progdata / "unlock").lower().replace("/", "\\")
    apo_dir = str(progdata / "audio_apo").lower().replace("/", "\\")
    data_dir = str(get_data_dir()).lower().replace("/", "\\")
    local_packs_dir = str(get_data_dir() / "additional_packs").lower().replace("/", "\\")
    localappdata_packs_dir = str(
        Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local")))
        / "AllConnect" / "additional_packs"
    ).lower().replace("/", "\\")
    appdata_startup = str(
        Path(os.environ.get("APPDATA", str(Path.home() / "AppData" / "Roaming")))
        / "Microsoft" / "Windows" / "Start Menu" / "Programs" / "Startup"
    ).lower().replace("/", "\\")
    progdata_startup = str(
        Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData"))
        / "Microsoft" / "Windows" / "Start Menu" / "Programs" / "Startup"
    ).lower().replace("/", "\\")
    win_dir = os.environ.get("WINDIR", r"C:\Windows").lower().replace("/", "\\")
    forbidden_prefixes = [
        data_dir,
        unlock_dir,
        apo_dir,
        local_packs_dir,
        localappdata_packs_dir,
        appdata_startup,
        progdata_startup,
        f"{win_dir}\\system32",
        f"{win_dir}\\syswow64",
        f"{win_dir}\\ntds",
        f"{win_dir}\\repair",
    ]
    for pref in forbidden_prefixes:
        if pref and (norm_str == pref or norm_str.startswith(pref + "\\")):
            return False, None, "Access to protected system directory denied"

    return True, resolved, "OK"


class SecurityManager:
    def __init__(
        self,
        identity_path: Path = IDENTITY_FILE,
        paired_path: Path = PAIRED_DEVICES_FILE,
    ):
        self.identity_path = identity_path
        self.paired_path = paired_path
        self.active_pairing: dict | None = None
        self._active_pairing_tokens: dict[str, float] = {}
        self._seen_nonces: dict[tuple[str, str], float] = {}
        self.rate_limiter = AuthRateLimiter()
        self.http_rate_limiter = AuthRateLimiter()
        self.identity = self._load_or_create_identity()
        self.paired_devices = self._load_paired_devices()

    def _atomic_write_json(self, path: Path, payload: dict) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(f"{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=4)
        os.replace(tmp, path)

    def _load_or_create_identity(self) -> dict:
        if self.identity_path.exists():
            try:
                with open(self.identity_path, "r", encoding="utf-8") as f:
                    data = json.load(f)
                if isinstance(data, dict) and data.get("private_key") and data.get("public_key"):
                    changed = False
                    if not str(data.get("device_id", "")).strip():
                        data["device_id"] = f"pc-{uuid.uuid4().hex[:12]}"
                        changed = True
                    if not str(data.get("media_hmac_secret", "")).strip():
                        data["media_hmac_secret"] = b64e(os.urandom(32))
                        changed = True
                    if changed:
                        self._atomic_write_json(self.identity_path, data)
                    return data
            except Exception:
                pass

        private_key = X25519PrivateKey.generate()
        private_raw = private_key.private_bytes(
            encoding=serialization.Encoding.Raw,
            format=serialization.PrivateFormat.Raw,
            encryption_algorithm=serialization.NoEncryption(),
        )
        public_raw = private_key.public_key().public_bytes(
            encoding=serialization.Encoding.Raw,
            format=serialization.PublicFormat.Raw,
        )
        identity = {
            "device_id": f"pc-{uuid.uuid4().hex[:12]}",
            "device_name": socket.gethostname(),
            "private_key": b64e(private_raw),
            "public_key": b64e(public_raw),
            "fingerprint": make_fingerprint(public_raw),
            "media_hmac_secret": b64e(os.urandom(32)),
        }
        self._atomic_write_json(self.identity_path, identity)
        return identity

    def get_pc_id(self) -> str:
        return str(self.identity.get("device_id", ""))

    def _get_media_hmac_secret(self) -> bytes:
        sec_b64 = str(self.identity.get("media_hmac_secret", "")).strip()
        if sec_b64:
            try:
                raw = b64d(sec_b64)
                if len(raw) >= 16:
                    return raw
            except Exception:
                pass
        return b64d(self.identity["private_key"])

    def _get_private_key(self) -> X25519PrivateKey:
        return X25519PrivateKey.from_private_bytes(b64d(self.identity["private_key"]))

    def _load_paired_devices(self) -> dict:
        if not self.paired_path.exists():
            return {}
        try:
            with open(self.paired_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            return data if isinstance(data, dict) else {}
        except Exception:
            return {}

    def _save_paired_devices(self) -> None:
        self._atomic_write_json(self.paired_path, self.paired_devices)

    def _prune_pairing_tokens(self, now_ts: float | None = None) -> None:
        now_val = now_ts if now_ts is not None else time.time()
        expired = [
            tok
            for tok, created in self._active_pairing_tokens.items()
            if (now_val - created) > PAIRING_GRACE_TTL_SECONDS
        ]
        for tok in expired:
            self._active_pairing_tokens.pop(tok, None)

    def create_pairing_session(self, host_ip: str = "127.0.0.1", port: int = 8765) -> dict:
        now_ts = time.time()
        self._prune_pairing_tokens(now_ts)
        token_raw = os.urandom(32)
        token_b64 = b64e(token_raw)
        expires_at = int(now_ts) + PAIRING_TTL_SECONDS
        session = {
            "app": "AllConnect",
            "v": 1,
            "pc_id": self.identity["device_id"],
            "pc_name": self.identity["device_name"],
            "pc_public_key": self.identity["public_key"],
            "fingerprint": self.identity["fingerprint"],
            "ip": host_ip,
            "port": port,
            "token": token_b64,
            "expires_at": expires_at,
        }
        self._active_pairing_tokens[token_b64] = now_ts
        self.active_pairing = session
        return session

    def complete_pairing(
        self,
        phone_id: str,
        phone_name: str,
        phone_public_key_b64: str,
        submitted_token: str,
    ) -> tuple[bool, str]:
        now_ts = time.time()
        self._prune_pairing_tokens(now_ts)

        if not self._active_pairing_tokens and not self.active_pairing:
            return False, "No active pairing session. Refresh QR on PC."

        created_ts = self._active_pairing_tokens.get(submitted_token)
        if created_ts is None:
            # Fallback check against active_pairing in case created directly in tests
            if (
                self.active_pairing
                and submitted_token == self.active_pairing.get("token")
                and now_ts <= float(self.active_pairing.get("expires_at", 0)) + 60.0
            ):
                created_ts = now_ts
            else:
                return False, "QR pairing token expired or invalid. Refresh QR on PC."

        if (now_ts - created_ts) > PAIRING_GRACE_TTL_SECONDS:
            self._active_pairing_tokens.pop(submitted_token, None)
            return False, "QR pairing token expired. Refresh QR on PC."

        try:
            phone_pub_raw = b64d(phone_public_key_b64)
            token_raw = b64d(submitted_token)
        except Exception:
            return False, "Invalid base64 encoding in pairing request."
        if len(phone_pub_raw) != 32:
            return False, "Invalid X25519 public key length (expected 32 bytes)."
        aes_key = derive_shared_key(self._get_private_key(), phone_pub_raw, token_raw)

        self.paired_devices[phone_id] = {
            "device_id": phone_id,
            "device_name": phone_name,
            "public_key": phone_public_key_b64,
            "fingerprint": make_fingerprint(phone_pub_raw),
            "shared_key": b64e(aes_key),
            "paired_at": int(now_ts),
        }
        self._save_paired_devices()

        # Consume used token cleanly
        self._active_pairing_tokens.pop(submitted_token, None)
        if self.active_pairing and self.active_pairing.get("token") == submitted_token:
            self.active_pairing = None
        return True, "Paired successfully!"

    def is_trusted_device(self, device_id: str) -> bool:
        return device_id in self.paired_devices

    def get_hmac_key(self, device_id: str) -> bytes | None:
        entry = self.paired_devices.get(device_id)
        if not isinstance(entry, dict):
            return None
        b64_key = str(entry.get("shared_key", "")).strip()
        if not b64_key:
            return None
        try:
            raw = b64d(b64_key)
            return raw if len(raw) == 32 else None
        except Exception:
            return None

    def export_hmac_devices(self) -> dict[str, dict[str, str]]:
        out: dict[str, dict[str, str]] = {}
        for dev_id, info in self.paired_devices.items():
            if not isinstance(info, dict):
                continue
            sk = str(info.get("shared_key", "")).strip()
            if sk:
                out[str(dev_id)] = {
                    "shared_key": sk,
                    "device_name": str(info.get("device_name", "Android Phone")),
                }
        return out

    def verify_http_hmac(
        self,
        method: str,
        path: str,
        headers: dict[str, str],
        peer_ip: str = "",
    ) -> tuple[bool, str, str]:
        dev_id = str(headers.get("x-ac-device", "")).strip()
        ts_raw = str(headers.get("x-ac-ts", "")).strip()
        nonce = str(headers.get("x-ac-nonce", "")).strip()
        sig = str(headers.get("x-ac-sig", "")).strip()

        rate_keys = (peer_ip, dev_id) if peer_ip else (dev_id or "unknown_local",)
        for rk in rate_keys:
            blocked, rem = self.http_rate_limiter.is_blocked(rk)
            if blocked:
                return False, dev_id, f"Rate limited. Retry in {rem}s"

        key = self.get_hmac_key(dev_id)
        if key is None:
            self.http_rate_limiter.record_failure(peer_ip or dev_id or "unknown_local")
            return False, dev_id, "Unknown or untrusted device"

        ok, msg = verify_hmac_signature(
            shared_key=key,
            method=method,
            path=path,
            device_id=dev_id,
            ts_raw=ts_raw,
            nonce=nonce,
            sig_raw=sig,
            seen_nonces=self._seen_nonces,
        )
        if not ok:
            self.http_rate_limiter.record_failure(peer_ip or dev_id or "unknown_local")
            return False, dev_id, msg

        self.http_rate_limiter.clear(peer_ip)
        self.http_rate_limiter.clear(dev_id)
        self.http_rate_limiter.clear("unknown_local")
        return True, dev_id, "OK"

    def mint_scoped_token(
        self,
        device_id: str,
        scope: str,
        target: str = "",
        ttl_seconds: int = TOKEN_DEFAULT_TTL_SECONDS,
    ) -> str:
        if not self.is_trusted_device(device_id):
            raise PermissionError("Device not paired")
        payload = {
            "device_id": device_id,
            "scope": str(scope or "").strip(),
            "target": str(target or ""),
            "exp": int(time.time()) + max(30, int(ttl_seconds)),
            "jti": base64.urlsafe_b64encode(os.urandom(8)).decode("ascii").rstrip("="),
        }
        body_b64 = base64.urlsafe_b64encode(
            json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
        ).decode("ascii").rstrip("=")
        sig = base64.urlsafe_b64encode(
            hmac.new(self._get_media_hmac_secret(), body_b64.encode("ascii"), hashlib.sha256).digest()
        ).decode("ascii").rstrip("=")
        return f"{body_b64}.{sig}"

    def verify_scoped_token(
        self,
        token: str,
        required_scope: str,
        target: str = "",
    ) -> tuple[bool, str, str]:
        raw = str(token or "").strip()
        if "." not in raw:
            return False, "", "Malformed token"
        body_b64, sig_b64 = raw.split(".", 1)
        expected_sig = base64.urlsafe_b64encode(
            hmac.new(self._get_media_hmac_secret(), body_b64.encode("ascii"), hashlib.sha256).digest()
        ).decode("ascii").rstrip("=")
        if not hmac.compare_digest(sig_b64, expected_sig):
            return False, "", "Invalid token signature"
        try:
            padded = body_b64 + "=" * (-len(body_b64) % 4)
            payload = json.loads(base64.urlsafe_b64decode(padded.encode("ascii")).decode("utf-8"))
        except Exception:
            return False, "", "Corrupt token payload"
        if time.time() > float(payload.get("exp", 0)):
            return False, "", "Token expired"
        if str(payload.get("scope", "")) != required_scope:
            return False, "", "Invalid token scope"
        if target and str(payload.get("target", "")) != target:
            return False, "", "Token target mismatch"
        dev_id = str(payload.get("device_id", ""))
        if not self.is_trusted_device(dev_id):
            return False, "", "Device untrusted"
        return True, dev_id, "OK"

    def unpair_device(self, device_id: str) -> bool:
        if device_id in self.paired_devices:
            del self.paired_devices[device_id]
            self._save_paired_devices()
            return True
        return False

    def encrypt_for_device(self, device_id: str, data: dict) -> dict:
        if device_id not in self.paired_devices:
            raise PermissionError("Device not paired!")
        aes_key = b64d(self.paired_devices[device_id]["shared_key"])
        return encrypt_payload(aes_key, data, aad_text=device_id)

    def decrypt_from_device(self, device_id: str, packet: dict) -> dict:
        if device_id not in self.paired_devices:
            raise PermissionError("Device not paired!")
        aes_key = b64d(self.paired_devices[device_id]["shared_key"])
        return decrypt_payload(aes_key, packet, aad_text=device_id)


if __name__ == "__main__":
    sec = SecurityManager()
    print(f"PC ID: {sec.identity['device_id']}")
    print(f"PC : {sec.identity['fingerprint']}")

    # 1. 60 . 
    qr_session = sec.create_pairing_session()
    print(". (60 )")

    # 2. 
    phone_priv = X25519PrivateKey.generate()
    phone_pub_raw = phone_priv.public_key().public_bytes(
        encoding=serialization.Encoding.Raw,
        format=serialization.PublicFormat.Raw,
    )
    test_phone_id = "phone-test-001"

    ok, msg = sec.complete_pairing(
        phone_id=test_phone_id,
        phone_name="Appu Android Test",
        phone_public_key_b64=b64e(phone_pub_raw),
        submitted_token=qr_session["token"],
    )
    print(f" : {ok} - {msg}")

    # 3. 
    phone_aes_key = derive_shared_key(
        phone_priv,
        b64d(qr_session["pc_public_key"]),
        b64d(qr_session["token"]),
    )

    # 4. PC- 
    secret_msg = {"type": "clipboard", "text": " ! All Connect ."}
    encrypted_packet = sec.encrypt_for_device(test_phone_id, secret_msg)
    decrypted_on_phone = decrypt_payload(phone_aes_key, encrypted_packet, aad_text=test_phone_id)
    print(f" : {encrypted_packet['ciphertext'][:32]}...")
    print(f" : {decrypted_on_phone['text']}")

    # 5. 
    replay_ok, replay_msg = sec.complete_pairing(
        phone_id="hacker-phone",
        phone_name="Unknown",
        phone_public_key_b64=b64e(phone_pub_raw),
        submitted_token=qr_session["token"],
    )
    print(f" (False ): {replay_ok} - {replay_msg}")

    # 6. 
    sec.unpair_device(test_phone_id)
    print(" - 100% !")
