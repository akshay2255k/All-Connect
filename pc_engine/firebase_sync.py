import asyncio
import json
import re
import time
import urllib.error
import urllib.request
from collections.abc import Callable

_FB_KEY_RE = re.compile(r"[.$#\[\]/]")


def safe_firebase_key(raw: str) -> str:
    return _FB_KEY_RE.sub("_", raw.strip())


def normalize_firebase_db_url(raw: str) -> str:
    clean = raw.strip().rstrip("/")
    if not clean:
        return ""
    if not clean.startswith("https://") and not clean.startswith("http://"):
        clean = "https://" + clean
    return clean


def _put_json_sync(url: str, payload: dict) -> bool:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        method="PUT",
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=8.0) as resp:
            return 200 <= resp.status < 300
    except Exception:
        return False


class FirebaseSyncManager:
    """പുതിയ Global Tunnel ലിങ്കും Local IP-യും AES-256 എൻക്രിപ്റ്റ് ചെയ്ത് Firebase-ൽ സേവ് ചെയ്യുന്നു."""

    def __init__(self, db_url: str = "") -> None:
        self.db_url = normalize_firebase_db_url(db_url)

    def set_db_url(self, db_url: str) -> None:
        self.db_url = normalize_firebase_db_url(db_url)

    @property
    def is_configured(self) -> bool:
        return bool(self.db_url)

    async def publish_for_devices(
        self,
        pc_id: str,
        device_ids: list[str],
        encrypt_fn: Callable[[str, dict], dict],
        local_ip: str,
        local_port: int,
        global_ws_url: str,
    ) -> int:
        if not self.db_url or not pc_id or not device_ids:
            return 0

        safe_pc = safe_firebase_key(pc_id)
        now = int(time.time())
        published = 0

        for dev_id in device_ids:
            if not dev_id:
                continue
            try:
                plain_payload = {
                    "local_ip": local_ip,
                    "port": local_port,
                    "global_ws_url": global_ws_url,
                    "ts": now,
                }
                packet = encrypt_fn(dev_id, plain_payload)
                safe_dev = safe_firebase_key(dev_id)
                url = f"{self.db_url}/allconnect_sync/{safe_pc}/{safe_dev}.json"
                ok = await asyncio.to_thread(
                    _put_json_sync,
                    url,
                    {"packet": packet, "updated_at": now},
                )
                if ok:
                    published += 1
            except Exception:
                continue

        if published > 0:
            print(
                f"[FIREBASE SYNC] Encrypted endpoints synced for {published} device(s)."
            )
        return published