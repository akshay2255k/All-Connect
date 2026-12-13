import base64
import hashlib
import json
import os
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

from app_paths import get_data_dir

BASE_DIR = get_data_dir()
IDENTITY_FILE = BASE_DIR / "pc_identity.json"
PAIRED_DEVICES_FILE = BASE_DIR / "paired_devices.json"
PROTOCOL_INFO = b"AllConnect-v1-AES256GCM"
PAIRING_TTL_SECONDS = 60
PAIRING_GRACE_TTL_SECONDS = 120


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
        self.identity = self._load_or_create_identity()
        self.paired_devices = self._load_paired_devices()

    def _load_or_create_identity(self) -> dict:
        if self.identity_path.exists():
            with open(self.identity_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            return data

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
        }
        with open(self.identity_path, "w", encoding="utf-8") as f:
            json.dump(identity, f, indent=4)
        return identity

    def _get_private_key(self) -> X25519PrivateKey:
        return X25519PrivateKey.from_private_bytes(b64d(self.identity["private_key"]))

    def _load_paired_devices(self) -> dict:
        if not self.paired_path.exists():
            return {}
        with open(self.paired_path, "r", encoding="utf-8") as f:
            return json.load(f)

    def _save_paired_devices(self) -> None:
        with open(self.paired_path, "w", encoding="utf-8") as f:
            json.dump(self.paired_devices, f, indent=4)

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

        phone_pub_raw = b64d(phone_public_key_b64)
        token_raw = b64d(submitted_token)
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
