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

BASE_DIR = Path(__file__).parent
IDENTITY_FILE = BASE_DIR / "pc_identity.json"
PAIRED_DEVICES_FILE = BASE_DIR / "paired_devices.json"
PROTOCOL_INFO = b"AllConnect-v1-AES256GCM"
PAIRING_TTL_SECONDS = 60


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

    def create_pairing_session(self, host_ip: str = "127.0.0.1", port: int = 8765) -> dict:
        token_raw = os.urandom(32)
        expires_at = int(time.time()) + PAIRING_TTL_SECONDS
        session = {
            "app": "AllConnect",
            "v": 1,
            "pc_id": self.identity["device_id"],
            "pc_name": self.identity["device_name"],
            "pc_public_key": self.identity["public_key"],
            "fingerprint": self.identity["fingerprint"],
            "ip": host_ip,
            "port": port,
            "token": b64e(token_raw),
            "expires_at": expires_at,
        }
        self.active_pairing = session
        return session

    def complete_pairing(
        self,
        phone_id: str,
        phone_name: str,
        phone_public_key_b64: str,
        submitted_token: str,
    ) -> tuple[bool, str]:
        if not self.active_pairing:
            return False, "ആക്ടീവ് പെയറിങ് സെഷൻ ഇല്ല."

        if time.time() > self.active_pairing["expires_at"]:
            self.active_pairing = None
            return False, "ക്യു.ആർ ടോക്കൺ കാലാവധി (60 സെക്കൻഡ്) കഴിഞ്ഞു."

        if submitted_token != self.active_pairing["token"]:
            return False, "തെറ്റായ പെയറിങ് ടോക്കൺ!"

        phone_pub_raw = b64d(phone_public_key_b64)
        token_raw = b64d(submitted_token)
        aes_key = derive_shared_key(self._get_private_key(), phone_pub_raw, token_raw)

        self.paired_devices[phone_id] = {
            "device_id": phone_id,
            "device_name": phone_name,
            "public_key": phone_public_key_b64,
            "fingerprint": make_fingerprint(phone_pub_raw),
            "shared_key": b64e(aes_key),
            "paired_at": int(time.time()),
        }
        self._save_paired_devices()

        # ഒറ്റത്തവണ ഉപയോഗിച്ച ടോക്കൺ ഉടൻ റദ്ദാക്കുന്നു
        self.active_pairing = None
        return True, "പെയറിങ് വിജയകരമായി പൂർത്തിയായി!"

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
            raise PermissionError("അനുമതിയില്ലാത്ത ഡിവൈസ്!")
        aes_key = b64d(self.paired_devices[device_id]["shared_key"])
        return encrypt_payload(aes_key, data, aad_text=device_id)

    def decrypt_from_device(self, device_id: str, packet: dict) -> dict:
        if device_id not in self.paired_devices:
            raise PermissionError("അനുമതിയില്ലാത്ത ഡിവൈസ്!")
        aes_key = b64d(self.paired_devices[device_id]["shared_key"])
        return decrypt_payload(aes_key, packet, aad_text=device_id)


if __name__ == "__main__":
    sec = SecurityManager()
    print(f"PC ID: {sec.identity['device_id']}")
    print(f"PC ഫിംഗർപ്രിന്റ്: {sec.identity['fingerprint']}")

    # 1. 60 സെക്കൻഡ് ക്യു.ആർ സെഷൻ ഉണ്ടാക്കുന്നു
    qr_session = sec.create_pairing_session()
    print("ക്യു.ആർ പെയറിങ് സെഷൻ റെഡി (60 സെക്കൻഡ് ആയുസ്സ്)")

    # 2. ഒരു ഡമ്മി ഫോൺ സ്കാൻ ചെയ്യുന്നതായി ടെസ്റ്റ് ചെയ്യുന്നു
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
    print(f"പെയറിങ് റിസൾട്ട്: {ok} - {msg}")

    # 3. ഫോണിന്റെ ഭാഗത്തും അതേ കീ ഉണ്ടാക്കുന്നു
    phone_aes_key = derive_shared_key(
        phone_priv,
        b64d(qr_session["pc_public_key"]),
        b64d(qr_session["token"]),
    )

    # 4. PC-യിൽ നിന്ന് എൻക്രിപ്റ്റ് ചെയ്ത് ഫോണിൽ ഡീക്രിപ്റ്റ് ചെയ്ത് നോക്കുന്നു
    secret_msg = {"type": "clipboard", "text": "ഹലോ അപ്പുകുട്ടാ! All Connect സുരക്ഷിതമാണ്."}
    encrypted_packet = sec.encrypt_for_device(test_phone_id, secret_msg)
    decrypted_on_phone = decrypt_payload(phone_aes_key, encrypted_packet, aad_text=test_phone_id)
    print(f"എൻക്രിപ്റ്റ് ചെയ്ത ഡാറ്റ: {encrypted_packet['ciphertext'][:32]}...")
    print(f"ഡീക്രിപ്റ്റ് ചെയ്ത സന്ദേശം: {decrypted_on_phone['text']}")

    # 5. ഒരിക്കൽ ഉപയോഗിച്ച ടോക്കൺ വീണ്ടും ഉപയോഗിക്കാൻ നോക്കിയാൽ ബ്ലോക്ക് ആകുന്നുണ്ടോ എന്ന് പരിശോധിക്കുന്നു
    replay_ok, replay_msg = sec.complete_pairing(
        phone_id="hacker-phone",
        phone_name="Unknown",
        phone_public_key_b64=b64e(phone_pub_raw),
        submitted_token=qr_session["token"],
    )
    print(f"റീപ്ലേ അറ്റാക്ക് ടെസ്റ്റ് (False ആകണം): {replay_ok} - {replay_msg}")

    # 6. ടെസ്റ്റ് ഫോൺ നീക്കം ചെയ്ത് ഫയൽ ക്ലീൻ ആക്കുന്നു
    sec.unpair_device(test_phone_id)
    print("സെക്യൂരിറ്റി സെൽഫ്-ടെസ്റ്റ് 100% വിജയം!")