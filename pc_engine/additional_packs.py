"""Additional downloadable feature packs registry & live remote catalog manager for All Connect."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re
import shutil
import threading
import time
from typing import Any
import urllib.parse
import urllib.request
import zipfile

from app_paths import get_data_dir

REMOTE_CATALOG_URL = (
    "https://raw.githubusercontent.com/akshay2255k/All-Connect/main/packs/catalog.json"
)
PACKS_ROOT = get_data_dir() / "additional_packs"
STATE_FILE = PACKS_ROOT / "registry_state.json"
CATALOG_CACHE_FILE = PACKS_ROOT / "catalog_cache.json"
_PACK_LOCK = threading.Lock()
_CATALOG_LOCK = threading.Lock()
_PACK_ID_RE = re.compile(r"^[a-z0-9_]{2,48}$")
_SHA256_RE = re.compile(r"^[a-f0-9]{64}$")

_plugin_loader_ref: Any | None = None

# Built-in offline fallback catalog — keeps ONLY volume_booster v4.1.0 (exact v1.2.9 SHA-256).
_EMBEDDED_FALLBACK_CATALOG: list[dict[str, Any]] = [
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
            "Built-in native Windows Audio Engine (zero third-party apps) + Android AI Clarity & Bass! "
            "Boost laptop audio up to 900% and phone audio up to 900% with intelligent scene-adaptive loudness, "
            "virtual bass exciter, multiband compression, vocal clarity, brickwall anti-clipping, and instant OEM restoration."
        ),
        "where_to_access_pc": "Click Self Boost on the bottom quick controls bar",
        "where_to_access_mobile": "Open Quick Controls on Home → tap Self Boost",
        "platforms": ["windows", "android"],
        "pc_mounts": [
            {
                "id": "volume_booster_bottom_bar",
                "pack_id": "volume_booster",
                "slot": "bottom_bar",
                "order": 50,
                "type": "native_widget",
                "native_widget": "self_volume_boost_button",
                "label": "Self Boost",
                "icon": "graphic_eq",
                "accent": "#00D2B8",
                "animation": "glow",
            }
        ],
        "mobile_mounts": [
            {
                "id": "volume_booster_quick_controls",
                "pack_id": "volume_booster",
                "slot": "quick_controls",
                "order": 50,
                "type": "native_widget",
                "native_widget": "self_boost_tile",
                "label": "Self Boost",
                "subtitle": "Phone audio boost & AI clarity",
                "icon": "graphic_eq",
                "accent": "#00D2B8",
                "animation": "glow",
            }
        ],
    },
]

_active_catalog: list[dict[str, Any]] = [dict(x) for x in _EMBEDDED_FALLBACK_CATALOG]
_catalog_source: str = "fallback"
_catalog_fetched_at: float = 0.0
_CATALOG_TTL_SEC = 300.0


def bind_plugin_loader(loader: Any | None) -> None:
    """Connects the live server PluginLoader so install/uninstall hot-loads plugins."""
    global _plugin_loader_ref
    _plugin_loader_ref = loader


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


def load_state_map() -> dict[str, dict[str, Any]]:
    """Public read-only snapshot of installed pack registry state."""
    return _load_state()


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


def _is_safe_https_url(url: str) -> bool:
    try:
        parsed = urllib.parse.urlsplit(url)
        return parsed.scheme.lower() == "https" and bool(parsed.netloc)
    except Exception:
        return False


def _validate_catalog_entry(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    pid = str(raw.get("id", "")).strip().lower()
    if not _PACK_ID_RE.match(pid):
        return None
    name = str(raw.get("name", "")).strip()
    version = str(raw.get("version", "")).strip()
    dl_url = str(raw.get("download_url", "")).strip()
    if not name or not version or not _is_safe_https_url(dl_url):
        return None
    sha = str(raw.get("sha256", "")).strip().lower()
    if sha and not _SHA256_RE.match(sha):
        return None
    platforms_raw = raw.get("platforms")
    if isinstance(platforms_raw, list) and platforms_raw:
        platforms = [str(p).strip().lower() for p in platforms_raw if str(p).strip()]
        if "windows" not in platforms and "pc" not in platforms and "all" not in platforms:
            return None
    else:
        platforms = ["windows", "android"]

    pc_mounts = raw.get("pc_mounts") if isinstance(raw.get("pc_mounts"), list) else []
    mobile_mounts = raw.get("mobile_mounts") if isinstance(raw.get("mobile_mounts"), list) else []
    size_bytes = int(raw.get("catalog_size_bytes") or raw.get("size_bytes") or 0)

    return {
        "id": pid,
        "name": name,
        "version": version,
        "icon": str(raw.get("icon", "extension")).strip() or "extension",
        "catalog_size_bytes": max(0, size_bytes),
        "archive_name": str(raw.get("archive_name", f"{pid}_pack.zip")).strip(),
        "sha256": sha,
        "download_url": dl_url,
        "description": str(raw.get("description", "")).strip(),
        "where_to_access_pc": str(raw.get("where_to_access_pc", "")).strip(),
        "where_to_access_mobile": str(raw.get("where_to_access_mobile", "")).strip(),
        "platforms": platforms,
        "pc_mounts": [dict(m) for m in pc_mounts if isinstance(m, dict)],
        "mobile_mounts": [dict(m) for m in mobile_mounts if isinstance(m, dict)],
        "has_plugin": bool(raw.get("has_plugin", False)),
    }


def _parse_catalog_payload(payload: Any) -> list[dict[str, Any]]:
    raw_list: Any = payload.get("packs") if isinstance(payload, dict) else payload
    if not isinstance(raw_list, list):
        return []
    parsed: list[dict[str, Any]] = []
    seen: set[str] = set()
    for item in raw_list:
        clean = _validate_catalog_entry(item)
        if clean is not None and clean["id"] not in seen:
            parsed.append(clean)
            seen.add(clean["id"])
    return parsed


def _load_cached_catalog() -> list[dict[str, Any]]:
    try:
        if CATALOG_CACHE_FILE.is_file():
            raw = json.loads(CATALOG_CACHE_FILE.read_text(encoding="utf-8"))
            parsed = _parse_catalog_payload(raw)
            if parsed:
                return parsed
    except Exception:
        pass
    return []


def _save_cached_catalog(raw_payload: Any) -> None:
    try:
        PACKS_ROOT.mkdir(parents=True, exist_ok=True)
        CATALOG_CACHE_FILE.write_text(
            json.dumps(raw_payload, indent=2, ensure_ascii=False),
            encoding="utf-8",
        )
    except Exception:
        pass


def refresh_catalog(
    *,
    force: bool = False,
    timeout: float = 8.0,
    catalog_url: str = REMOTE_CATALOG_URL,
) -> tuple[list[dict[str, Any]], str]:
    """Fetches live packs/catalog.json from GitHub with safe local cache & offline fallback."""
    global _active_catalog, _catalog_source, _catalog_fetched_at
    with _CATALOG_LOCK:
        now = time.monotonic()
        if not force and _catalog_fetched_at > 0 and (now - _catalog_fetched_at) < _CATALOG_TTL_SEC:
            return [dict(x) for x in _active_catalog], _catalog_source

        if _is_safe_https_url(catalog_url):
            try:
                req = urllib.request.Request(
                    catalog_url,
                    headers={
                        "User-Agent": "AllConnect-Packs/2.0",
                        "Cache-Control": "no-cache",
                    },
                )
                with urllib.request.urlopen(req, timeout=timeout) as resp:
                    body = resp.read().decode("utf-8")
                raw_json = json.loads(body)
                parsed = _parse_catalog_payload(raw_json)
                if parsed:
                    _active_catalog = parsed
                    _catalog_source = "remote"
                    _catalog_fetched_at = now
                    _save_cached_catalog(raw_json)
                    return [dict(x) for x in _active_catalog], _catalog_source
            except Exception:
                pass

        cached = _load_cached_catalog()
        if cached:
            _active_catalog = cached
            _catalog_source = "cache"
            _catalog_fetched_at = now
            return [dict(x) for x in _active_catalog], _catalog_source

        _active_catalog = [dict(x) for x in _EMBEDDED_FALLBACK_CATALOG]
        _catalog_source = "fallback"
        _catalog_fetched_at = now
        return [dict(x) for x in _active_catalog], _catalog_source


def get_catalog() -> list[dict[str, Any]]:
    """Returns current catalog (fetches live remote catalog lazily if never loaded)."""
    if _catalog_fetched_at <= 0:
        refresh_catalog(force=False, timeout=5.0)
    with _CATALOG_LOCK:
        return [dict(x) for x in _active_catalog]


def _fetch_pack_archive_bytes(item: dict[str, Any]) -> tuple[bytes, str]:
    """Stream-download pack archive over HTTPS from the GitHub Cloud store and verify SHA-256."""
    url = str(item.get("download_url", "")).strip()
    if not url or not _is_safe_https_url(url):
        raise ValueError(f"Secure HTTPS download URL not configured for {item['id']}.")

    expected_sha = str(item.get("sha256", "")).strip().lower()
    req = urllib.request.Request(url, headers={"User-Agent": "AllConnect-Packs/2.0"})
    try:
        chunks: list[bytes] = []
        with urllib.request.urlopen(req, timeout=25) as resp:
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


def _is_entry_installed(item: dict[str, Any], entry: dict[str, Any] | None, pack_dir: Path) -> bool:
    if not entry or not pack_dir.is_dir():
        return False
    pid = str(item.get("id", ""))
    if pid == "volume_booster":
        return (pack_dir / "AllConnectAudioAPO.dll").is_file() and (
            pack_dir / "pack_manifest.json"
        ).is_file()
    return (
        (pack_dir / "pack_manifest.json").is_file()
        or (pack_dir / "manifest.json").is_file()
        or (pack_dir / "plugin.py").is_file()
        or (pack_dir / "ui_schema.json").is_file()
        or any(pack_dir.iterdir())
    )


def is_pack_installed(pack_id: str) -> bool:
    pack_dir = PACKS_ROOT / pack_id
    state = _load_state()
    entry = state.get(pack_id)
    if not entry or not entry.get("active", True) or not pack_dir.is_dir():
        return False
    if pack_id == "volume_booster":
        return (pack_dir / "AllConnectAudioAPO.dll").is_file() and (
            pack_dir / "pack_manifest.json"
        ).is_file()
    return True


def _collect_mounts_for_pack(item: dict[str, Any], pack_dir: Path, installed: bool) -> list[dict[str, Any]]:
    if not installed:
        return []
    mounts: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    pid = str(item.get("id", ""))

    # 1. Dynamic ui_schema.json shipped inside the verified pack takes priority.
    schema_path = pack_dir / "ui_schema.json"
    if schema_path.is_file():
        try:
            raw = json.loads(schema_path.read_text(encoding="utf-8"))
            schema_list = (
                raw.get("pc_mounts") or raw.get("mounts") or []
                if isinstance(raw, dict)
                else (raw if isinstance(raw, list) else [])
            )
            for idx, m in enumerate(schema_list):
                if isinstance(m, dict) and m.get("slot"):
                    clean = dict(m)
                    clean["pack_id"] = pid
                    clean.setdefault("id", f"{pid}_{clean['slot']}_{idx}")
                    mid = str(clean["id"])
                    if mid not in seen_ids:
                        mounts.append(clean)
                        seen_ids.add(mid)
        except Exception:
            pass

    # 2. Live plugin-declared mounts if PluginLoader is attached.
    if _plugin_loader_ref is not None:
        try:
            for m in _plugin_loader_ref.get_ui_mounts(pid):
                mid = str(m.get("id", ""))
                if mid and mid not in seen_ids:
                    mounts.append(m)
                    seen_ids.add(mid)
        except Exception:
            pass

    # 3. Catalog pc_mounts metadata (e.g. volume_booster's bottom_bar Self Boost mount).
    for idx, m in enumerate(item.get("pc_mounts") or []):
        if isinstance(m, dict) and m.get("slot"):
            clean = dict(m)
            clean["pack_id"] = pid
            clean.setdefault("id", f"{pid}_{clean['slot']}_{idx}")
            mid = str(clean["id"])
            if mid not in seen_ids:
                mounts.append(clean)
                seen_ids.add(mid)

    mounts.sort(key=lambda x: int(x.get("order", 100)))
    return mounts


def get_dynamic_mounts() -> list[dict[str, Any]]:
    """Returns all active PC dynamic UI mounts across currently installed packs."""
    state = _load_state()
    catalog = get_catalog()
    mounts: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    catalog_ids: set[str] = set()

    for item in catalog:
        pid = item["id"]
        catalog_ids.add(pid)
        pack_dir = PACKS_ROOT / pid
        installed = _is_entry_installed(item, state.get(pid), pack_dir)
        for m in _collect_mounts_for_pack(item, pack_dir, installed):
            mid = str(m.get("id", ""))
            if mid and mid not in seen_ids:
                mounts.append(m)
                seen_ids.add(mid)

    # Also include any loaded plugin mounted locally (e.g., runtime-verified test/sideload plugin).
    if _plugin_loader_ref is not None:
        try:
            for m in _plugin_loader_ref.get_ui_mounts():
                mid = str(m.get("id", ""))
                pid = str(m.get("pack_id", ""))
                if mid and mid not in seen_ids and pid not in catalog_ids:
                    mounts.append(m)
                    seen_ids.add(mid)
        except Exception:
            pass

    mounts.sort(key=lambda x: int(x.get("order", 100)))
    return mounts


def list_packs(*, refresh: bool = False) -> list[dict[str, Any]]:
    catalog, _ = refresh_catalog(force=refresh, timeout=6.0 if refresh else 5.0)
    state = _load_state()
    result: list[dict[str, Any]] = []
    for item in catalog:
        pid = item["id"]
        pack_dir = PACKS_ROOT / pid
        entry = state.get(pid)
        installed_ver = str((entry or {}).get("version", "0.0.0"))
        is_installed = _is_entry_installed(item, entry, pack_dir)
        update_available = is_installed and (installed_ver != str(item["version"]))
        downloaded = is_installed
        installed_size = _dir_size_bytes(pack_dir) if downloaded else 0
        display_size = (
            installed_size
            if downloaded and installed_size > 0
            else int(item["catalog_size_bytes"])
        )
        mounts = _collect_mounts_for_pack(item, pack_dir, downloaded)
        result.append(
            {
                **item,
                "downloaded": downloaded,
                "installed": downloaded,
                "update_available": update_available,
                "installed_version": installed_ver if is_installed else "",
                "active": bool(downloaded and entry.get("active", True)) if entry else False,
                "installed_at": int(entry.get("installed_at", 0)) if (downloaded and entry) else 0,
                "installed_size_bytes": installed_size,
                "size_bytes": display_size,
                "size_label": _format_bytes(display_size),
                "catalog_source": _catalog_source,
                "active_mounts": mounts,
            }
        )
    return result


def install_pack_from_archive(
    pack_id: str,
    archive_bytes: bytes,
    *,
    version: str = "1.0.0",
    name: str = "",
    expected_sha256: str = "",
    source: str = "cloud",
) -> tuple[bool, str, dict[str, Any]]:
    """Extracts a SHA-256-verified ZIP pack safely and hot-loads plugin.py + ui_schema.json."""
    if not _PACK_ID_RE.match(pack_id):
        return False, f"Invalid pack_id: {pack_id}", {}
    if not archive_bytes:
        return False, "Pack archive is empty.", {}
    if expected_sha256 and _sha256_bytes(archive_bytes) != expected_sha256.strip().lower():
        return False, "Downloaded pack archive SHA-256 verification failed.", {}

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
        if _plugin_loader_ref is not None:
            try:
                _plugin_loader_ref.unload_plugin(pack_id)
            except Exception:
                pass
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
        return False, f"Failed to extract {name or pack_id}: {exc}", {"packs": list_packs()}
    finally:
        tmp_zip.unlink(missing_ok=True)

    installed_at = int(time.time())
    state = _load_state()
    state[pack_id] = {
        "active": True,
        "version": version,
        "installed_at": installed_at,
        "source": source,
        "sha256_verified": bool(expected_sha256),
        "sha256": _sha256_bytes(archive_bytes),
    }
    _save_state(state)

    plugin_msg = ""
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
    elif _plugin_loader_ref is not None:
        try:
            ok_p, msg_p = _plugin_loader_ref.load_plugin(
                pack_id,
                pack_dir=pack_dir,
                verified=bool(expected_sha256) or source == "cloud",
            )
            plugin_msg = msg_p if ok_p else f" (Plugin warning: {msg_p})"
        except Exception as exc:
            plugin_msg = f" (Plugin load error: {exc})"

    installed_bytes = _dir_size_bytes(pack_dir)
    return (
        True,
        f"{name or pack_id} downloaded & verified successfully!{plugin_msg}",
        {
            "pack_id": pack_id,
            "source": source,
            "installed_size_bytes": installed_bytes,
            "size_label": _format_bytes(installed_bytes),
            "packs": list_packs(),
            "mounts": get_dynamic_mounts(),
        },
    )


def install_pack(pack_id: str) -> tuple[bool, str, dict[str, Any]]:
    with _PACK_LOCK:
        catalog = get_catalog()
        catalog_item = next((p for p in catalog if p["id"] == pack_id), None)
        if catalog_item is None:
            catalog, _ = refresh_catalog(force=True, timeout=6.0)
            catalog_item = next((p for p in catalog if p["id"] == pack_id), None)
        if catalog_item is None:
            return False, f"Unknown feature pack: {pack_id}", {"packs": list_packs()}

        try:
            archive_bytes, source = _fetch_pack_archive_bytes(catalog_item)
        except Exception as exc:
            return (
                False,
                f"Failed to fetch {catalog_item['name']}: {exc}",
                {"packs": list_packs()},
            )

        return install_pack_from_archive(
            pack_id=pack_id,
            archive_bytes=archive_bytes,
            version=str(catalog_item["version"]),
            name=str(catalog_item["name"]),
            expected_sha256=str(catalog_item.get("sha256", "")),
            source=source,
        )


def uninstall_pack(pack_id: str, *, allow_unlisted: bool = False) -> tuple[bool, str, dict[str, Any]]:
    with _PACK_LOCK:
        catalog = get_catalog()
        catalog_item = next((p for p in catalog if p["id"] == pack_id), None)
        state = _load_state()
        if catalog_item is None and not (allow_unlisted and pack_id in state):
            return False, f"Unknown feature pack: {pack_id}", {"packs": list_packs()}

        display_name = str(catalog_item["name"]) if catalog_item else pack_id

        if pack_id == "volume_booster":
            try:
                import volume_booster

                ok_clean, clean_msg = volume_booster.reset_and_cleanup()
                if not ok_clean:
                    return False, clean_msg, {"packs": list_packs()}
            except Exception as exc:
                return False, f"Uninstall aborted: {exc}", {"packs": list_packs()}
        elif _plugin_loader_ref is not None:
            try:
                _plugin_loader_ref.unload_plugin(pack_id)
            except Exception:
                pass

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
            f"{display_name} uninstalled ({_format_bytes(freed_bytes)} freed).",
            {
                "pack_id": pack_id,
                "freed_bytes": freed_bytes,
                "freed_label": _format_bytes(freed_bytes),
                "remaining_bytes": remaining,
                "packs": list_packs(),
                "mounts": get_dynamic_mounts(),
            },
        )
