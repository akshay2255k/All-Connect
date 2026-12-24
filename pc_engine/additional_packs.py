"""Additional downloadable feature packs registry & disk manager for All Connect."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import shutil
import threading
import time
from typing import Any
import urllib.request
import zipfile

from app_paths import get_data_dir

PACKS_ROOT = get_data_dir() / "additional_packs"
STATE_FILE = PACKS_ROOT / "registry_state.json"
_PACK_LOCK = threading.Lock()

PACK_CATALOG: list[dict[str, Any]] = [
    {
        "id": "volume_booster",
        "name": "Volume Booster",
        "version": "4.1.0",
        "icon": "volume_up",
        "catalog_size_bytes": 113519,
        "archive_name": "volume_booster_pack.zip",
        "sha256": "f21c41a6908c71b4d131375ce159b86687ae698fd719ca8d609b6390c0aa761b",
        "download_url": (
            "https://raw.githubusercontent.com/akshay2255k/All-Connect/"
            "main/packs/volume_booster/v4.1.0/volume_booster_pack.zip"
        ),
        "description": (
            "Built-in native Windows Audio Engine (zero third-party apps) + Android AI Clarity Ultra! "
            "Boost laptop audio up to 900% and phone audio up to 500% with intelligent scene-adaptive loudness, "
            "virtual bass exciter, 4-band compression, vocal clarity, brickwall anti-clipping, and instant OEM restoration."
        ),
        "where_to_access_pc": "Open the Media Controller from the bottom bar → Self Volume Boost",
        "where_to_access_mobile": "Open Media & Volume → scroll to Self Boost at the bottom",
    },
]


def _format_bytes(num_bytes: int) -> str:
    if num_bytes < 1024:
        return f"{num_bytes} B"
    if num_bytes < 1024 * 1024:
        return f"{num_bytes / 1024:.1f} KB"
    return f"{num_bytes / (1024 * 1024):.1f} MB"


def _load_state() -> dict[str, dict[str, Any]]:
    try:
        if STATE_FILE.is_file():
            raw = json.loads(STATE_FILE.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                return raw
    except Exception:
        pass
    return {}


def _save_state(state: dict[str, dict[str, Any]]) -> None:
    PACKS_ROOT.mkdir(parents=True, exist_ok=True)
    STATE_FILE.write_text(json.dumps(state, indent=2), encoding="utf-8")


def _dir_size_bytes(path: Path) -> int:
    if not path.exists():
        return 0
    total = 0
    for child in path.rglob("*"):
        if child.is_file():
            try:
                total += child.stat().st_size
            except OSError:
                pass
    return total


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().lower()


def _fetch_pack_archive_bytes(item: dict[str, Any]) -> tuple[bytes, str]:
    """Stream-download pack archive over HTTPS from the GitHub Cloud store and verify SHA-256."""
    url = str(item.get("download_url", "")).strip()
    if not url:
        raise ValueError(f"Cloud download URL not configured for {item['id']}.")

    expected_sha = str(item.get("sha256", "")).strip().lower()
    req = urllib.request.Request(url, headers={"User-Agent": "AllConnect-Packs/1.0"})
    try:
        chunks: list[bytes] = []
        with urllib.request.urlopen(req, timeout=20) as resp:
            while True:
                chunk = resp.read(32768)
                if not chunk:
                    break
                chunks.append(chunk)
        raw = b"".join(chunks)
    except Exception as exc:
        raise ConnectionError(
            f"Could not download {item['name']} from cloud. Check your internet connection and retry ({exc})."
        ) from exc

    if not raw:
        raise ValueError(f"Downloaded pack archive for {item['name']} is empty.")
    if expected_sha and _sha256_bytes(raw) != expected_sha:
        raise ValueError("Downloaded pack archive SHA-256 verification failed.")
    return raw, "cloud"


def is_pack_installed(pack_id: str) -> bool:
    pack_dir = PACKS_ROOT / pack_id
    state = _load_state()
    entry = state.get(pack_id)
    return bool(entry and entry.get("active", True) and pack_dir.is_dir())


def list_packs() -> list[dict[str, Any]]:
    state = _load_state()
    result: list[dict[str, Any]] = []
    for item in PACK_CATALOG:
        pid = item["id"]
        pack_dir = PACKS_ROOT / pid
        entry = state.get(pid)
        manifest_ok = (pack_dir / "pack_manifest.json").is_file()
        installed_ver = str((entry or {}).get("version", "0.0.0"))
        # Auto-upgrade guard: old v1.0.0 Equalizer APO pack without native AllConnectAudioAPO.dll
        engine_ok = (pid != "volume_booster") or (pack_dir / "AllConnectAudioAPO.dll").is_file()
        version_ok = installed_ver == str(item["version"])
        downloaded = bool(entry and pack_dir.is_dir() and manifest_ok and engine_ok and version_ok)
        installed_size = _dir_size_bytes(pack_dir) if downloaded else 0
        display_size = installed_size if downloaded and installed_size > 0 else int(item["catalog_size_bytes"])
        result.append(
            {
                **item,
                "downloaded": downloaded,
                "installed": downloaded,
                "active": bool(downloaded and entry.get("active", True)) if entry else False,
                "installed_at": int(entry.get("installed_at", 0)) if (downloaded and entry) else 0,
                "installed_size_bytes": installed_size,
                "size_bytes": display_size,
                "size_label": _format_bytes(display_size),
            }
        )
    return result


def install_pack(pack_id: str) -> tuple[bool, str, dict[str, Any]]:
    with _PACK_LOCK:
        catalog_item = next((p for p in PACK_CATALOG if p["id"] == pack_id), None)
        if catalog_item is None:
            return False, f"Unknown feature pack: {pack_id}", {"packs": list_packs()}

        try:
            archive_bytes, source = _fetch_pack_archive_bytes(catalog_item)
        except Exception as exc:
            return False, f"Failed to fetch {catalog_item['name']}: {exc}", {"packs": list_packs()}

        PACKS_ROOT.mkdir(parents=True, exist_ok=True)
        tmp_zip = PACKS_ROOT / f".{pack_id}.tmp.zip"
        pack_dir = PACKS_ROOT / pack_id
        prev_booster_state = None
        if pack_id == "volume_booster":
            st_file = pack_dir / "booster_state.json"
            if st_file.is_file():
                try:
                    prev_booster_state = json.loads(st_file.read_text(encoding="utf-8"))
                except Exception:
                    prev_booster_state = None
        try:
            tmp_zip.write_bytes(archive_bytes)
            if pack_dir.exists():
                shutil.rmtree(pack_dir)
            pack_dir.mkdir(parents=True, exist_ok=True)
            with zipfile.ZipFile(tmp_zip, "r") as zf:
                root_resolved = pack_dir.resolve()
                for info in zf.infolist():
                    target = (pack_dir / info.filename).resolve()
                    if not target.is_relative_to(root_resolved):
                        raise ValueError(f"Unsafe zip entry: {info.filename}")
                zf.extractall(pack_dir)
        except Exception as exc:
            if pack_dir.exists():
                shutil.rmtree(pack_dir, ignore_errors=True)
            return False, f"Failed to extract {catalog_item['name']}: {exc}", {"packs": list_packs()}
        finally:
            tmp_zip.unlink(missing_ok=True)

        installed_at = int(time.time())
        state = _load_state()
        state[pack_id] = {
            "active": True,
            "version": catalog_item["version"],
            "installed_at": installed_at,
            "source": source,
        }
        _save_state(state)

        if pack_id == "volume_booster":
            try:
                import volume_booster

                if isinstance(prev_booster_state, dict):
                    volume_booster.set_boost(
                        int(prev_booster_state.get("boost_percent", 100)),
                        ai_clarity=bool(prev_booster_state.get("ai_clarity", True)),
                        enabled=bool(prev_booster_state.get("enabled", True)),
                    )
                else:
                    volume_booster.set_boost(100, ai_clarity=True)
                volume_booster.sync_installed_engine()
            except Exception:
                pass

        installed_bytes = _dir_size_bytes(pack_dir)
        return (
            True,
            f"{catalog_item['name']} downloaded & verified successfully!",
            {
                "pack_id": pack_id,
                "source": source,
                "installed_size_bytes": installed_bytes,
                "size_label": _format_bytes(installed_bytes),
                "packs": list_packs(),
            },
        )


def uninstall_pack(pack_id: str) -> tuple[bool, str, dict[str, Any]]:
    with _PACK_LOCK:
        catalog_item = next((p for p in PACK_CATALOG if p["id"] == pack_id), None)
        if catalog_item is None:
            return False, f"Unknown feature pack: {pack_id}", {"packs": list_packs()}

        if pack_id == "volume_booster":
            try:
                import volume_booster

                ok_clean, clean_msg = volume_booster.reset_and_cleanup()
                if not ok_clean:
                    return False, clean_msg, {"packs": list_packs()}
            except Exception as exc:
                return False, f"Uninstall aborted: {exc}", {"packs": list_packs()}

        pack_dir = PACKS_ROOT / pack_id
        freed_bytes = _dir_size_bytes(pack_dir)
        if pack_dir.exists():
            try:
                shutil.rmtree(pack_dir, ignore_errors=False)
            except PermissionError as exc:
                return False, f"Could not remove pack files ({exc}).", {"packs": list_packs()}

        remaining = _dir_size_bytes(pack_dir)
        state = _load_state()
        state.pop(pack_id, None)
        _save_state(state)

        return (
            remaining == 0 and not pack_dir.exists(),
            f"{catalog_item['name']} uninstalled ({_format_bytes(freed_bytes)} freed).",
            {
                "pack_id": pack_id,
                "freed_bytes": freed_bytes,
                "freed_label": _format_bytes(freed_bytes),
                "remaining_bytes": remaining,
                "packs": list_packs(),
            },
        )
