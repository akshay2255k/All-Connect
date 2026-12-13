import asyncio
import base64
from collections import deque
import ctypes
import hashlib
import io
import json
import os
import queue
import re
import secrets
import sys
import tempfile
import time
import urllib.parse
import webbrowser
from dataclasses import asdict
from pathlib import Path

import qrcode
import websockets
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

from app_paths import get_data_dir, get_engine_dir, get_programdata_dir, is_frozen
from bt_audio import BluetoothAudioBridge, CallAudioBridge, get_pc_bluetooth_info
from config import SettingsManager
from controls import (
    click_mouse,
    click_mouse_abs,
    get_clipboard_image_b64,
    get_clipboard_text,
    get_idle_seconds,
    is_fullscreen_app_active,
    is_windows_workstation_locked,
    move_mouse,
    move_mouse_abs,
    press_key,
    press_shortcut,
    run_macro_action,
    run_power_command,
    scroll_mouse,
    scroll_mouse_at,
    send_media_command,
    set_clipboard_image_b64,
    set_clipboard_text,
    set_mouse_button,
    set_mouse_button_abs,
    type_text,
)
from discovery import DEFAULT_WS_PORT, DiscoveryService, get_local_ip
from file_transfer import (
    DEFAULT_TRANSFER_PORT,
    FileTransferServer,
    TransferKeyStore,
)
from firebase_sync import FirebaseSyncManager
from global_tunnel import GlobalTunnelManager
from laser_overlay import LaserOverlayManager
from notification_popup import NotificationPopupManager, extract_otp_code
from pc_screen import capture_screen_jpeg
from security import (
    SecurityManager,
    b64d,
    b64e,
    decrypt_payload,
    derive_shared_key,
    encrypt_payload,
)
from send_to_phone import _pick_files_dialog
from system_info import get_laptop_battery_info, get_wallpaper_b64
from universal_input import UniversalInputManager
from usb_bridge import USB_TUNNEL_PORT, UsbBridgeManager
from vcam_manager import VCamManager
from vlc_cinema import VlcCinemaManager

BASE_DIR = get_data_dir()
QR_IMAGE_PATH = BASE_DIR / "pairing_qr.png"
LOG_FILE_PATH = BASE_DIR / "server.log"
MAX_CLIPBOARD_CHARS = 200_000
DEFAULT_IPC_PORT = 8767


def _setup_silent_logging() -> None:
    """Redirect stdout/stderr to server.log when running headless via pythonw.exe."""
    if sys.stdout is None or sys.stderr is None:
        try:
            log_fh = open(LOG_FILE_PATH, "w", encoding="utf-8", buffering=1)
            sys.stdout = log_fh
            sys.stderr = log_fh
        except OSError:
            pass
    else:
        try:
            if hasattr(sys.stdout, "reconfigure"):
                sys.stdout.reconfigure(line_buffering=True)
            if hasattr(sys.stderr, "reconfigure"):
                sys.stderr.reconfigure(line_buffering=True)
        except Exception:
            pass


_URL_RE = re.compile(r"(https?://[^\s<>\"']+)", re.IGNORECASE)


def _extract_and_prepare_url(raw_text: str, position_sec: int = 0) -> str | None:
    """ URL YouTube ."""
    text = (raw_text or "").strip()
    if not text:
        return None
    match = _URL_RE.search(text)
    if match:
        candidate = match.group(1).rstrip(".,);]>\"'")
    elif "." in text and " " not in text and not text.startswith("/"):
        candidate = f"https://{text}"
    else:
        return None

    try:
        parsed = urllib.parse.urlsplit(candidate)
    except ValueError:
        return None
    if parsed.scheme.lower() not in ("http", "https") or not parsed.netloc:
        return None

    if position_sec > 0:
        host = parsed.netloc.lower()
        if "youtube.com" in host or "youtu.be" in host:
            params = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            if "t" not in params and "start" not in params:
                sep = "&" if parsed.query else ""
                new_query = f"{parsed.query}{sep}t={int(position_sec)}"
                parsed = parsed._replace(query=new_query)

    return urllib.parse.urlunsplit(parsed)


class AllConnectServer:
    def __init__(
        self,
        host: str = "0.0.0.0",
        port: int = DEFAULT_WS_PORT,
        transfer_port: int = DEFAULT_TRANSFER_PORT,
        ipc_port: int = DEFAULT_IPC_PORT,
        enable_discovery: bool = True,
        enable_global_tunnel: bool = True,
    ):
        self.host = host
        self.port = port
        self.transfer_port = transfer_port
        self.ipc_port = ipc_port
        self.enable_discovery = enable_discovery
        self.enable_global_tunnel = enable_global_tunnel
        self.settings = SettingsManager()
        self.security = SecurityManager()
        self.discovery = DiscoveryService(self.security, port=self.port)
        self.transfer_keys = TransferKeyStore(BASE_DIR / "transfer_keys.json")
        self.transfer_server = FileTransferServer(
            key_store=self.transfer_keys,
            is_enabled_fn=lambda: self._is_feature_enabled("file_sharing"),
            host=self.host,
            port=self.transfer_port,
        )
        self.notifications = NotificationPopupManager(ipc_port=self.ipc_port)
        self.bt_audio = BluetoothAudioBridge()
        self.call_audio = CallAudioBridge()
        self.usb_bridge = UsbBridgeManager(
            target_port=self.transfer_port,
            usb_port=USB_TUNNEL_PORT,
        )
        self.global_tunnel = GlobalTunnelManager(
            local_port=self.port,
            base_dir=BASE_DIR,
        )
        self.global_tunnel.load_config()
        self.firebase_sync = FirebaseSyncManager(self.global_tunnel.firebase_db_url)
        self.connected_clients: dict[str, websockets.ServerConnection] = {}
        self.client_modes: dict[str, str] = {}
        self.last_seen: dict[str, int] = {}
        self.last_qr_path: Path = QR_IMAGE_PATH
        self._last_clipboard_text: str = ""
        self._last_clipboard_img_hash: str = ""
        self._last_published_ip: str = ""
        self._last_published_global: str = ""
        self._clipboard_task: asyncio.Task | None = None
        self._network_sync_task: asyncio.Task | None = None
        self._universal_input_task: asyncio.Task | None = None
        self._vcam_task: asyncio.Task | None = None
        self._vlc_cinema_task: asyncio.Task | None = None
        self._bt_reconnect_task: asyncio.Task | None = None
        self._proximity_lock_task: asyncio.Task | None = None
        self._prox_samples: deque[bool] = deque(maxlen=6)
        self._prox_far_since: float | None = None
        self._prox_cooldown_until: float = 0.0
        self._prox_strict_ble_only: bool = False
        self._pc_bt_mac, self._pc_bt_name = get_pc_bluetooth_info()
        self._last_qr_session: dict | None = None
        self._last_qr_png_b64: str = ""
        self._last_qr_expires_at: float = 0.0
        self._ipc_server: asyncio.AbstractServer | None = None
        self._pending_phone_requests: dict[str, asyncio.Future] = {}
        self._phone_high_battery_alerted: bool = False
        self._phone_low_battery_alerted: bool = False
        self._laser_logged_active: bool = False
        self._vcam_phone_streaming: bool = False
        self._vcam_busy: bool = False
        self._vcam_rejected_until_close: bool = False
        self._vcam_last_seq: int = -1
        self._vcam_last_start_ts: float = 0.0
        self._vcam_first_frame_logged: bool = False
        self._last_vlc_cinema_sig: tuple | None = None
        self._last_vlc_sync_ts: float = 0.0
        self.laser_overlay = LaserOverlayManager()
        self.vcam = VCamManager()
        self.vlc_cinema = VlcCinemaManager()
        self.universal_input = UniversalInputManager(
            is_allowed_fn=lambda: bool(self.connected_clients)
            and self._is_feature_enabled("universal_input")
        )

        self.screen_viewers: set[websockets.ServerConnection] = set()
        self.screen_cast_active: bool = False
        self.screen_width: int = 0
        self.screen_height: int = 0
        self._pc_screen_tasks: dict[str, asyncio.Task] = {}
        self._pc_screen_states: dict[str, dict] = {}

        self.phone_state: dict = {
            "phone_name": "Android Phone",
            "battery_percent": 0,
            "is_charging": False,
            "wifi_connected": False,
            "bluetooth_connected": False,
            "bt_call_audio_ready": False,
            "bt_pc_in_range": False,
            "phone_bt_mac": "",
            "phone_bt_name": "",
            "network_bars": 0,
            "network_type": "",
            "dnd_enabled": False,
            "is_muted": False,
            "is_ringing": False,
            "audio_on_pc": False,
            "screen_cast_active": False,
            "vcam_active": False,
            "wallpaper_b64": "",
        }
        self._bt_state_path = BASE_DIR / "bt_paired_state.json"
        self._bt_onboarding_verified: bool = False
        self._load_bt_paired_state()
        self.phone_contacts: list[dict] = []
        self.phone_call_log: list[dict] = []
        self.active_call: dict = self._default_active_call()

    def _load_bt_paired_state(self) -> None:
        if not self.security.paired_devices:
            self._bt_onboarding_verified = False
            return
        try:
            if self._bt_state_path.is_file():
                data = json.loads(self._bt_state_path.read_text(encoding="utf-8"))
                mac = str(data.get("paired_phone_bt_mac", "") or "").strip().upper()
                name = str(data.get("paired_phone_bt_name", "") or "").strip()
                self._bt_onboarding_verified = bool(data.get("bt_onboarding_verified", False))
                if mac or name:
                    self.phone_state["phone_bt_mac"] = mac
                    self.phone_state["phone_bt_name"] = name
                    self.bt_audio.set_paired_phone_bt(mac=mac, name=name)
        except Exception:
            pass

    def _save_bt_paired_state(self) -> None:
        try:
            payload = {
                "paired_phone_bt_mac": str(self.phone_state.get("phone_bt_mac", "") or ""),
                "paired_phone_bt_name": str(self.phone_state.get("phone_bt_name", "") or ""),
                "bt_onboarding_verified": bool(self._bt_onboarding_verified),
            }
            self._bt_state_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        except Exception:
            pass

    async def _bt_auto_reconnect_loop(self) -> None:
        while True:
            try:
                await asyncio.sleep(20.0)
                if not self.security.paired_devices:
                    continue
                if self.active_call.get("state") in ("ringing", "active"):
                    continue
                if self.bt_audio.is_active:
                    continue
                if self.phone_state.get("bt_call_audio_ready"):
                    continue
                await self.bt_audio.try_reconnect_profile()
            except asyncio.CancelledError:
                break
            except Exception:
                pass

    def _default_active_call(self) -> dict:
        return {
            "state": "idle",
            "name": "",
            "number": "",
            "audio_on_pc": False,
            "muted": False,
            "output_device": "",
            "input_device": "",
            "started_ts": 0,
            "ignored": False,
        }

    def _resolve_caller_name(self, name: str, number: str) -> str:
        clean_name = (name or "").strip()
        clean_num = (number or "").strip()
        if clean_name and clean_name not in (clean_num, "Incoming Call", "Active Call"):
            return clean_name
        digits = "".join(ch for ch in clean_num if ch.isdigit())
        if len(digits) >= 7:
            tail = digits[-10:]
            for c in self.phone_contacts:
                c_digits = "".join(ch for ch in str(c.get("number", "")) if ch.isdigit())
                if c_digits and (c_digits.endswith(tail) or tail.endswith(c_digits[-10:])):
                    c_name = str(c.get("name", "")).strip()
                    if c_name:
                        return c_name
        return clean_name or clean_num or "Incoming Call"

    def _get_unlock_status_summary(self) -> dict:
        vault_dir = Path(r"C:\ProgramData\AllConnect\unlock")
        try:
            vault_ready = (vault_dir / "unlock_vault.bin").exists()
        except OSError:
            vault_ready = False
        try:
            staged = (BASE_DIR / "unlock_enrollment_staging.json").exists()
        except OSError:
            staged = False
        return {
            "enabled": self._is_feature_enabled("remote_pc_unlock"),
            "vault_ready": vault_ready,
            "staged": staged,
        }

    def _run_elevated_setup(self, args_str: str) -> bool:
        try:
            if is_frozen():
                exe = str(Path(sys.executable).resolve())
                params = f"--mode unlock-setup {args_str}".strip()
                workdir = str(get_engine_dir())
            else:
                exe = sys.executable
                setup_script = str((Path(__file__).resolve().parent / "setup_unlock_admin.py"))
                params = f'"{setup_script}" {args_str}'
                workdir = str(get_engine_dir())
            rc = ctypes.windll.shell32.ShellExecuteW(
                None, "runas", exe, params, workdir, 1
            )
            return int(rc) > 32
        except Exception:
            return False

    def _sync_unlock_config_to_programdata(self, enabled: bool) -> None:
        flag = "true" if enabled else "false"
        try:
            is_admin = bool(ctypes.windll.shell32.IsUserAnAdmin())
        except Exception:
            is_admin = False
        if is_admin:
            try:
                from setup_unlock_admin import save_config
                save_config(enabled)
                return
            except Exception:
                pass
        self._run_elevated_setup(f"--set-enabled {flag}")

    def _enroll_unlock_device_sync(
        self, device_id: str, phone_name: str, spki_b64: str
    ) -> tuple[bool, str, bool]:
        if not spki_b64:
            return False, "Missing phone biometric public key", False
        try:
            der = base64.b64decode(spki_b64, validate=True)
            pub = serialization.load_der_public_key(der)
            if not isinstance(pub, ec.EllipticCurvePublicKey):
                return False, "Key is not ECDSA P-256", False
        except Exception:
            return False, "Invalid ECDSA SPKI public key", False

        # Explicit desktop confirmation before authorizing biometric PC unlock
        if sys.platform == "win32":
            msg = (
                f"Allow '{phone_name}' ({device_id}) to unlock this Windows PC at "
                f"Lock Screen and Cold Boot using Phone Fingerprint?"
            )
            res = ctypes.windll.user32.MessageBoxW(
                None,
                msg,
                "All Connect — Biometric Unlock Enrollment",
                0x00000004 | 0x00000020 | 0x00040000,  # MB_YESNO | MB_ICONQUESTION | MB_TOPMOST
            )
            if res != 6:  # IDYES
                return False, "Enrollment declined on PC", False

        staging_path = BASE_DIR / "unlock_enrollment_staging.json"
        staging_path.write_text(
            json.dumps(
                {
                    "device_id": device_id,
                    "device_name": phone_name,
                    "public_key_spki_b64": spki_b64,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

        vault_ready = False
        try:
            vault_ready = (get_programdata_dir() / "unlock" / "unlock_vault.bin").exists()
        except OSError:
            pass

        try:
            is_admin = bool(ctypes.windll.shell32.IsUserAnAdmin())
        except Exception:
            is_admin = False

        if is_admin:
            from setup_unlock_admin import apply_device_enrollment, save_config
            apply_device_enrollment(device_id, phone_name, spki_b64)
            if self._is_feature_enabled("remote_pc_unlock"):
                save_config(True)
            return True, "Phone biometric key enrolled in Windows Unlock Vault!", vault_ready

        launched = self._run_elevated_setup(f'--apply-enroll "{staging_path}"')
        if launched:
            return (
                True,
                "Approve UAC prompt on PC to commit key (then run setup_unlock_admin.py if vault not yet created).",
                vault_ready,
            )
        return (
            True,
            "Key staged on PC! Run setup_unlock_admin.py as Administrator once to finalize.",
            vault_ready,
        )

    def _get_all_paired_device_ids(self) -> list[str]:
        ids: set[str] = set(self.connected_clients.keys())
        ids.update(self.transfer_keys._keys.keys())

        for attr in (
            "trusted_devices",
            "_trusted_devices",
            "paired_devices",
            "_paired_devices",
            "devices",
        ):
            val = getattr(self.security, attr, None)
            if isinstance(val, dict):
                ids.update(str(k) for k in val.keys())

        for fname in ("trusted_devices.json", "paired_devices.json", "devices.json"):
            fpath = BASE_DIR / fname
            if fpath.is_file():
                try:
                    data = json.loads(fpath.read_text(encoding="utf-8"))
                    if isinstance(data, dict):
                        ids.update(str(k) for k in data.keys())
                except Exception:
                    pass

        return [d for d in ids if d and self.security.is_trusted_device(d)]

    def _has_paired_devices(self) -> bool:
        return len(self._get_all_paired_device_ids()) > 0

    def _is_feature_enabled(self, feature_key: str) -> bool:
        return bool(getattr(self.settings.toggles, feature_key, False))

    def _current_connection_mode(self) -> str:
        if not self.connected_clients:
            return "offline"
        modes = [self.client_modes.get(d, "local") for d in self.connected_clients]
        return "local" if "local" in modes else "global"

    def _is_global_connection(self, websocket: websockets.ServerConnection) -> bool:
        req = getattr(websocket, "request", None)
        headers = getattr(req, "headers", None) if req is not None else None
        if headers is None:
            return False
        try:
            for k in headers.keys():
                if str(k).lower() in ("cf-connecting-ip", "cf-ray"):
                    return True
        except Exception:
            pass
        return False

    def generate_pairing_qr(self, host_ip: str | None = None) -> dict:
        ip_to_use = host_ip or get_local_ip()
        session = self.security.create_pairing_session(host_ip=ip_to_use, port=self.port)
        session["local_ip"] = ip_to_use
        global_url = getattr(getattr(self, "global_tunnel", None), "wss_url", "")
        if global_url:
            session["global_ws_url"] = global_url
            session["global_url"] = global_url
        fb_url = getattr(getattr(self, "firebase_sync", None), "db_url", "")
        if fb_url:
            session["firebase_db_url"] = fb_url
        if getattr(self, "_pc_bt_mac", ""):
            session["pc_bt_mac"] = self._pc_bt_mac
        if getattr(self, "_pc_bt_name", ""):
            session["pc_bt_name"] = self._pc_bt_name
        expires_at = int(time.time() + 60)
        session["expires_at"] = expires_at
        payload_json = json.dumps(session, ensure_ascii=False)
        qr_img = qrcode.make(payload_json)

        buf = io.BytesIO()
        qr_img.save(buf, format="PNG")
        png_bytes = buf.getvalue()
        self._last_qr_session = session
        self._last_qr_png_b64 = base64.b64encode(png_bytes).decode("ascii")
        self._last_qr_expires_at = float(expires_at)

        try:
            QR_IMAGE_PATH.write_bytes(png_bytes)
            self.last_qr_path = QR_IMAGE_PATH
        except OSError:
            fallback = Path(tempfile.gettempdir()) / "all_connect_pairing_qr.png"
            fallback.write_bytes(png_bytes)
            self.last_qr_path = fallback

        return session

    @staticmethod
    def _detect_windows_account() -> tuple[str, str, str]:
        """Returns (full_display, domain, username) for the current Windows user."""
        dom = os.environ.get("USERDOMAIN", ".") or "."
        user = os.environ.get("USERNAME", "")
        full = f"{dom}\\{user}" if user else ""
        try:
            import subprocess

            kw: dict = {"capture_output": True, "text": True, "timeout": 4}
            if sys.platform == "win32":
                kw["creationflags"] = subprocess.CREATE_NO_WINDOW
            res = subprocess.run(["whoami"], **kw)
            out = (res.stdout or "").strip()
            if out and "\\" in out:
                d_part, u_part = out.split("\\", 1)
                return out, d_part.strip(), u_part.strip()
            if out:
                return out, dom, out
        except Exception:
            pass
        return full, dom, user

    async def _send_encrypted(
        self,
        websocket: websockets.ServerConnection,
        device_id: str,
        payload: dict,
    ) -> None:
        packet = self.security.encrypt_for_device(device_id, payload)
        await websocket.send(json.dumps({"type": "encrypted", "packet": packet}))

    async def _forward_to_phone(self, payload: dict) -> bool:
        sent = False
        for dev_id, ws in list(self.connected_clients.items()):
            try:
                await self._send_encrypted(ws, dev_id, payload)
                sent = True
            except Exception:
                pass
        return sent

    async def _request_from_phone(self, payload: dict, timeout: float = 12.0) -> dict:
        if not self.connected_clients:
            return {"ok": False, "message": "Phone is offline"}
        req_id = secrets.token_hex(6)
        loop = asyncio.get_running_loop()
        fut: asyncio.Future = loop.create_future()
        self._pending_phone_requests[req_id] = fut
        try:
            body = dict(payload)
            body["req_id"] = req_id
            sent = await self._forward_to_phone(body)
            if not sent:
                return {"ok": False, "message": "Failed to reach phone"}
            res = await asyncio.wait_for(fut, timeout=timeout)
            return res if isinstance(res, dict) else {"ok": False, "message": "Invalid phone response"}
        except asyncio.TimeoutError:
            return {"ok": False, "message": "Phone did not respond in time"}
        except Exception as exc:
            return {"ok": False, "message": str(exc)}
        finally:
            self._pending_phone_requests.pop(req_id, None)

    def _list_pc_roots(self) -> list[dict]:
        home = Path.home()
        roots: list[dict] = []
        for label, sub in (
            ("Desktop", home / "Desktop"),
            ("Documents", home / "Documents"),
            ("Downloads", home / "Downloads"),
            ("Pictures", home / "Pictures"),
            ("Videos", home / "Videos"),
            ("Home", home),
        ):
            if sub.is_dir():
                roots.append({"name": label, "path": str(sub)})

        if sys.platform == "win32":
            for letter in "CDEFGHIJKLMNOPQRSTUVWXYZ":
                drive = Path(f"{letter}:\\")
                if drive.exists():
                    roots.append({"name": f"Drive ({letter}:)", "path": str(drive)})
        else:
            roots.append({"name": "Root", "path": "/"})
        return roots

    def _list_pc_directory(self, raw_path: str) -> dict:
        target = Path(raw_path).expanduser() if raw_path.strip() else Path.home()
        if not target.exists() or not target.is_dir():
            return {"ok": False, "message": f"Folder not found: {target}"}

        dirs: list[dict] = []
        files: list[dict] = []
        img_exts = {".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".heic"}
        try:
            with os.scandir(target) as it:
                for entry in it:
                    try:
                        name = entry.name
                        if name.startswith("~$") or name in ("System Volume Information", "$RECYCLE.BIN"):
                            continue
                        is_dir = entry.is_dir(follow_symlinks=False)
                        st = entry.stat(follow_symlinks=False)
                        item = {
                            "name": name,
                            "path": entry.path,
                            "is_dir": is_dir,
                            "is_image": (not is_dir) and (Path(name).suffix.lower() in img_exts),
                            "size": 0 if is_dir else int(st.st_size),
                            "modified_ts": int(st.st_mtime),
                        }
                        if is_dir:
                            dirs.append(item)
                        else:
                            files.append(item)
                    except OSError:
                        continue
        except PermissionError:
            return {"ok": False, "message": f"Permission denied: {target}"}
        except OSError as exc:
            return {"ok": False, "message": str(exc)}

        dirs.sort(key=lambda x: x["name"].lower())
        files.sort(key=lambda x: x["name"].lower())
        combined = (dirs + files)[:400]
        parent = str(target.parent) if target.parent != target else ""
        return {
            "ok": True,
            "current_path": str(target),
            "parent_path": parent,
            "entries": combined,
        }

    def _make_pc_thumb_b64(self, raw_path: str, max_px: int = 220) -> str:
        from PIL import Image, ImageOps

        target = Path(raw_path)
        if not target.is_file():
            return ""
        with Image.open(target) as im:
            im = ImageOps.exif_transpose(im)
            if im.mode not in ("RGB", "L"):
                im = im.convert("RGB")
            im.thumbnail((max_px, max_px))
            buf = io.BytesIO()
            im.save(buf, format="JPEG", quality=76)
            return base64.b64encode(buf.getvalue()).decode("ascii")

    def _load_favorite_apps(self) -> list[str]:
        fpath = BASE_DIR / "favorite_apps.json"
        if not fpath.is_file():
            return []
        try:
            data = json.loads(fpath.read_text(encoding="utf-8"))
            if isinstance(data, list):
                return [str(x).strip() for x in data if str(x).strip()]
        except Exception:
            pass
        return []

    def _save_favorite_apps(self, packages: list[str]) -> list[str]:
        cleaned: list[str] = []
        seen: set[str] = set()
        for p in packages:
            s = str(p).strip()
            if s and s not in seen:
                seen.add(s)
                cleaned.append(s)
        fpath = BASE_DIR / "favorite_apps.json"
        try:
            fpath.write_text(json.dumps(cleaned, indent=2), encoding="utf-8")
        except Exception:
            pass
        return cleaned

    def _check_phone_battery_alerts(self) -> None:
        if not self._is_feature_enabled("battery_alerts"):
            return
        pct = int(self.phone_state.get("battery_percent", 0) or 0)
        charging = bool(self.phone_state.get("is_charging", False))
        phone_name = str(self.phone_state.get("phone_name", "Phone")) or "Phone"
        if pct <= 0:
            return

        if charging:
            self._phone_low_battery_alerted = False
            if pct >= 90:
                if not self._phone_high_battery_alerted:
                    self._phone_high_battery_alerted = True
                    self.notifications.show_notification(
                        app_name="Battery Alert",
                        title=f"{phone_name} Charged ({pct}%)",
                        text="Phone battery is nearly full — you can unplug the charger.",
                        can_reply=False,
                    )
            elif pct < 85:
                self._phone_high_battery_alerted = False
        else:
            self._phone_high_battery_alerted = False
            if pct <= 15:
                if not self._phone_low_battery_alerted:
                    self._phone_low_battery_alerted = True
                    self.notifications.show_notification(
                        app_name="Battery Alert",
                        title=f"{phone_name} Battery Low ({pct}%)",
                        text="Phone battery is running low — plug in a charger soon.",
                        can_reply=False,
                    )
            elif pct > 20:
                self._phone_low_battery_alerted = False

    def _cancel_proximity_lock(self, *, reset_samples: bool = False) -> None:
        task = self._proximity_lock_task
        self._proximity_lock_task = None
        if task is not None and not task.done():
            task.cancel()
        if reset_samples:
            self._prox_samples.clear()
            self._prox_far_since = None
        self.notifications.dismiss_proximity_lock_warning()

    async def _should_abort_proximity_lock(self) -> str | None:
        """Smart safety guards: never lock when user is active, local/USB is healthy, or fullscreen/VLC Cinema plays."""
        if not self._is_feature_enabled("proximity_auto_lock"):
            return "Proximity Auto-Lock disabled"
        if time.monotonic() < self._prox_cooldown_until:
            return "User cancelled lock cooldown active"

        # 1. Active keyboard/mouse input within last 20s
        idle_sec = await asyncio.to_thread(get_idle_seconds)
        if idle_sec < 20.0:
            return f"User active ({idle_sec:.1f}s ago)"

        # 2. Active USB Turbo or fresh Local Wi-Fi heartbeat (< 80ms) unless strict BLE-only mode
        if not self._prox_strict_ble_only:
            has_usb = bool(getattr(self.usb_bridge, "is_connected", False))
            has_fresh_local = any(
                self.client_modes.get(dev_id) == "local"
                and (time.time() - self.last_seen.get(dev_id, 0)) < 12.0
                for dev_id in list(self.connected_clients.keys())
            )
            if has_usb or has_fresh_local:
                return "Local Wi-Fi / USB heartbeat healthy"

        # 3. VLC Cinema or Fullscreen video/presentation
        if self.vlc_cinema.is_playing_active() if hasattr(self.vlc_cinema, "is_playing_active") else False:
            return "VLC Cinema active"
        if getattr(self.vlc_cinema, "_phone_attached", False) or getattr(self.vlc_cinema, "_state", "") == "playing":
            return "VLC Cinema playing"
        if await asyncio.to_thread(is_fullscreen_app_active):
            return "Fullscreen app/video active"

        return None

    def _schedule_proximity_lock(self, reason: str, delay_sec: float = 5.0) -> None:
        if not self._is_feature_enabled("proximity_auto_lock"):
            return
        if time.monotonic() < self._prox_cooldown_until:
            return
        if self._proximity_lock_task is not None and not self._proximity_lock_task.done():
            return

        async def _lock_worker() -> None:
            try:
                guard_reason = await self._should_abort_proximity_lock()
                if guard_reason:
                    return

                # 5-second cancelable PyQt6 warning before locking
                warn_secs = max(1, int(round(delay_sec)))
                self.notifications.show_proximity_lock_warning(
                    seconds=warn_secs,
                    reason=reason,
                )
                steps = max(1, int(round(delay_sec / 0.25)))
                for _ in range(steps):
                    await asyncio.sleep(0.25)
                    guard_reason = await self._should_abort_proximity_lock()
                    if guard_reason:
                        self.notifications.dismiss_proximity_lock_warning()
                        return

                self.notifications.dismiss_proximity_lock_warning()
                guard_reason = await self._should_abort_proximity_lock()
                if guard_reason:
                    return
                ok, msg = await asyncio.to_thread(run_power_command, "lock")
                print(f"[PROXIMITY LOCK] {reason} -> {'Locked' if ok else msg}")
            except asyncio.CancelledError:
                self.notifications.dismiss_proximity_lock_warning()
                raise
            except Exception as exc:
                self.notifications.dismiss_proximity_lock_warning()
                print(f"[PROXIMITY LOCK ERROR] {exc}")
            finally:
                if self._proximity_lock_task is asyncio.current_task():
                    self._proximity_lock_task = None

        self._proximity_lock_task = asyncio.create_task(_lock_worker())

    async def _universal_input_loop(self) -> None:
        while True:
            await asyncio.sleep(0.012)
            pending: list[dict] = []
            while len(pending) < 40:
                try:
                    pending.append(self.universal_input.events.get_nowait())
                except queue.Empty:
                    break
            if not pending:
                continue

            agg_dx = 0
            agg_dy = 0

            async def _flush_move() -> None:
                nonlocal agg_dx, agg_dy
                if agg_dx != 0 or agg_dy != 0:
                    await self._forward_to_phone(
                        {
                            "action": "phone_universal_input",
                            "cmd": "universal_move",
                            "dx": agg_dx,
                            "dy": agg_dy,
                        }
                    )
                    agg_dx = 0
                    agg_dy = 0

            for ev in pending:
                cmd = ev.get("cmd")
                if cmd == "shortcut_doc_scan":
                    await _flush_move()
                    if self.connected_clients:
                        pc_name = self.security.identity.get("device_name", "Windows PC")
                        await self._forward_to_phone(
                            {
                                "action": "start_doc_scan",
                                "mode": "scan_image",
                                "pc_name": pc_name,
                                "reason": "Quick Scan / Snap (Ctrl+Alt+C)",
                            }
                        )
                        self.notifications.show_notification(
                            app_name="Quick Scan (Ctrl+Alt+C)",
                            title="Camera Approval Sent to Phone",
                            text="Tap Allow on your phone notification to open camera (or Reject to block)",
                            can_reply=False,
                        )
                elif cmd == "mode_changed":
                    await _flush_move()
                    active = bool(ev.get("active", False))
                    self.notifications.show_notification(
                        app_name="Universal Control",
                        title="Controlling Phone" if active else "Controlling PC",
                        text="PC keyboard & mouse routed to phone (Ctrl+Alt+Esc to exit)"
                        if active
                        else "PC keyboard & mouse returned to Windows",
                        can_reply=False,
                    )
                elif cmd == "universal_move":
                    agg_dx += int(ev.get("dx", 0))
                    agg_dy += int(ev.get("dy", 0))
                else:
                    await _flush_move()
                    payload = dict(ev)
                    payload["action"] = "phone_universal_input"
                    await self._forward_to_phone(payload)

            await _flush_move()

    async def _broadcast_screen_data(self, data: bytes | str) -> None:
        if not self.screen_viewers:
            return
        dead: list[websockets.ServerConnection] = []
        for viewer in list(self.screen_viewers):
            try:
                await viewer.send(data)
            except Exception:
                dead.append(viewer)
        for viewer in dead:
            self.screen_viewers.discard(viewer)

    async def _handle_screen_viewer(
        self, websocket: websockets.ServerConnection
    ) -> None:
        remote = getattr(websocket, "remote_address", None)
        remote_ip = str(remote[0]) if isinstance(remote, tuple) and remote else ""
        if remote_ip not in ("127.0.0.1", "::1", "localhost"):
            await websocket.close(code=1008, reason="Localhost only")
            return

        self.screen_viewers.add(websocket)
        try:
            await websocket.send(
                json.dumps(
                    {
                        "type": "screen_state",
                        "active": self.screen_cast_active,
                        "w": self.screen_width,
                        "h": self.screen_height,
                    }
                )
            )
            async for raw in websocket:
                if not isinstance(raw, str):
                    continue
                try:
                    msg = json.loads(raw)
                except json.JSONDecodeError:
                    continue
                if not isinstance(msg, dict):
                    continue

                cmd = str(msg.get("cmd", "")).strip()
                if cmd == "start":
                    if not self._is_feature_enabled("remote_phone_on_pc"):
                        await websocket.send(
                            json.dumps(
                                {
                                    "type": "screen_state",
                                    "active": False,
                                    "w": self.screen_width,
                                    "h": self.screen_height,
                                    "message": "Phone Screen on PC is OFF in Settings",
                                }
                            )
                        )
                        continue
                    await self._forward_to_phone(
                        {"action": "phone_control", "command": "start_screen_cast"}
                    )
                elif cmd == "stop":
                    await self._forward_to_phone(
                        {"action": "phone_control", "command": "stop_screen_cast"}
                    )
                elif cmd in ("tap", "swipe", "nav", "text"):
                    forward = {"action": "phone_screen_input", "cmd": cmd}
                    for k in ("x", "y", "x1", "y1", "x2", "y2", "ms", "key", "text"):
                        if k in msg:
                            forward[k] = msg[k]
                    await self._forward_to_phone(forward)
        except websockets.exceptions.ConnectionClosed:
            pass
        finally:
            self.screen_viewers.discard(websocket)

    async def _stop_pc_screen_stream(
        self,
        device_id: str,
        notify: bool = False,
        reason: str = "",
    ) -> None:
        task = self._pc_screen_tasks.pop(device_id, None)
        self._pc_screen_states.pop(device_id, None)
        if task is not None and not task.done():
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
            except Exception:
                pass

        if notify:
            ws = self.connected_clients.get(device_id)
            if ws is not None:
                try:
                    await self._send_encrypted(
                        ws,
                        device_id,
                        {
                            "action": "pc_screen_status",
                            "active": False,
                            "message": reason,
                        },
                    )
                except Exception:
                    pass

    async def _start_pc_screen_stream(
        self,
        websocket: websockets.ServerConnection,
        device_id: str,
        max_width: int = 1280,
        quality: int = 60,
    ) -> None:
        await self._stop_pc_screen_stream(device_id, notify=False)
        state = {
            "max_width": max(480, min(1920, int(max_width))),
            "quality": max(25, min(90, int(quality))),
            "sent_seq": 0,
            "acked_seq": 0,
        }
        self._pc_screen_states[device_id] = state
        task = asyncio.create_task(
            self._pc_screen_stream_loop(websocket, device_id)
        )
        self._pc_screen_tasks[device_id] = task

    async def _pc_screen_stream_loop(
        self,
        websocket: websockets.ServerConnection,
        device_id: str,
    ) -> None:
        last_digest = b""
        last_sent_at = 0.0
        sent_initial_status = False

        try:
            while (
                self.connected_clients.get(device_id) is websocket
                and self._is_feature_enabled("remote_pc_on_phone")
            ):
                state = self._pc_screen_states.get(device_id)
                if state is None:
                    break

                inflight = state["sent_seq"] - state["acked_seq"]
                if inflight >= 3:
                    waited = 0.0
                    while (
                        waited < 1.2
                        and (state["sent_seq"] - state["acked_seq"]) >= 3
                        and self.connected_clients.get(device_id) is websocket
                    ):
                        await asyncio.sleep(0.05)
                        waited += 0.05

                t0 = time.monotonic()
                is_global = self.client_modes.get(device_id, "local") == "global"
                target_w = min(state["max_width"], 960) if is_global else state["max_width"]
                target_q = min(state["quality"], 52) if is_global else state["quality"]

                jpg_b64, w, h, raw_bytes = await asyncio.to_thread(
                    capture_screen_jpeg,
                    max_width=target_w,
                    quality=target_q,
                )

                if not sent_initial_status:
                    sent_initial_status = True
                    await self._send_encrypted(
                        websocket,
                        device_id,
                        {
                            "action": "pc_screen_status",
                            "active": True,
                            "w": w,
                            "h": h,
                            "message": "PC screen live",
                        },
                    )

                digest = hashlib.blake2b(raw_bytes, digest_size=16).digest()
                now = time.monotonic()
                if digest != last_digest or (now - last_sent_at) >= 1.8:
                    last_digest = digest
                    last_sent_at = now
                    state["sent_seq"] += 1
                    await self._send_encrypted(
                        websocket,
                        device_id,
                        {
                            "action": "pc_screen_frame",
                            "jpg_b64": jpg_b64,
                            "w": w,
                            "h": h,
                            "seq": state["sent_seq"],
                        },
                    )

                min_interval = 0.14 if is_global else 0.08
                elapsed = time.monotonic() - t0
                if elapsed < min_interval:
                    await asyncio.sleep(min_interval - elapsed)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            print(f"[PC SCREEN STREAM ERROR] {exc}")
        finally:
            if self._pc_screen_tasks.get(device_id) is asyncio.current_task():
                self._pc_screen_tasks.pop(device_id, None)
                self._pc_screen_states.pop(device_id, None)

    async def _publish_firebase_endpoints(self, force: bool = False) -> None:
        if not self.firebase_sync.is_configured:
            return
        local_ip = await asyncio.to_thread(get_local_ip)
        global_url = self.global_tunnel.wss_url
        if (
            not force
            and local_ip == self._last_published_ip
            and global_url == self._last_published_global
        ):
            return

        device_ids = self._get_all_paired_device_ids()
        if not device_ids:
            return

        pc_id = str(self.security.identity.get("device_id", ""))
        count = await self.firebase_sync.publish_for_devices(
            pc_id=pc_id,
            device_ids=device_ids,
            encrypt_fn=self.security.encrypt_for_device,
            local_ip=local_ip,
            local_port=self.port,
            global_ws_url=global_url,
        )
        if count > 0:
            self._last_published_ip = local_ip
            self._last_published_global = global_url

    async def _network_sync_loop(self) -> None:
        while True:
            await asyncio.sleep(30.0)
            try:
                await self._publish_firebase_endpoints(force=False)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass

    async def _vcam_watcher_loop(self) -> None:
        """Polls Global\\AllConnectVCamMem stream_active and auto-toggles phone camera."""
        while True:
            await asyncio.sleep(0.05)
            try:
                changed, stream_active = self.vcam.poll_state()
                if changed and stream_active:
                    self._vcam_rejected_until_close = False
                    if self.vcam.last_error == "Rejected on Phone":
                        self.vcam.last_error = ""
                elif not stream_active:
                    self._vcam_rejected_until_close = False
                    if self.vcam.last_error == "Rejected on Phone":
                        self.vcam.last_error = ""

                phone_connected = bool(self.connected_clients)
                feature_on = self._is_feature_enabled("phone_camera")
                self.vcam.set_phone_online(phone_connected and feature_on)

                desired = bool(
                    stream_active
                    and phone_connected
                    and feature_on
                    and not self._vcam_rejected_until_close
                )
                st = self.vcam.status()
                now = time.monotonic()
                pc_name = self.security.identity.get("device_name", "Windows PC")

                if desired != self._vcam_phone_streaming:
                    self._vcam_phone_streaming = desired
                    self.phone_state["vcam_active"] = desired and bool(st.get("frame_seq", 0) != self._vcam_last_seq)
                    if desired and phone_connected:
                        self._vcam_first_frame_logged = False
                        self._vcam_last_seq = int(st.get("frame_seq", 0))
                        self._vcam_last_start_ts = now
                        print(f"[VCAM] -> Sending approval request to phone (lens={st['lens']}, shm={st['shm_name']})")
                        await self._forward_to_phone(
                            {
                                "action": "vcam_control",
                                "cmd": "start",
                                "lens": st["lens"],
                                "torch": st["torch"],
                                "rotation": st["rotation"],
                                "pc_name": pc_name,
                                "reason": "Windows Virtual Camera (Camera / Meet / Zoom)",
                            }
                        )
                    elif not desired and phone_connected and not self._vcam_rejected_until_close:
                        print("[VCAM] -> Sending stop to phone")
                        await self._forward_to_phone(
                            {"action": "vcam_control", "cmd": "stop"}
                        )
                elif desired and phone_connected:
                    cur_seq = int(st.get("frame_seq", 0))
                    if cur_seq != self._vcam_last_seq:
                        self._vcam_last_seq = cur_seq
                        self._vcam_last_start_ts = now
                    elif (now - self._vcam_last_start_ts) >= 6.0:
                        self._vcam_last_start_ts = now
                        print(f"[VCAM] -> Re-syncing approval request to phone (seq={cur_seq})")
                        await self._forward_to_phone(
                            {
                                "action": "vcam_control",
                                "cmd": "start",
                                "lens": st["lens"],
                                "torch": st["torch"],
                                "rotation": st["rotation"],
                                "pc_name": pc_name,
                                "reason": "Windows Virtual Camera (Camera / Meet / Zoom)",
                            }
                        )
            except asyncio.CancelledError:
                raise
            except Exception:
                pass

    async def _push_vlc_cinema_to_local_phones(self, payload: dict) -> None:
        for dev_id, ws in list(self.connected_clients.items()):
            if self.client_modes.get(dev_id) != "local":
                continue
            try:
                await self._send_encrypted(ws, dev_id, payload)
            except Exception:
                pass

    async def _vlc_cinema_watcher_loop(self) -> None:
        """Polls VLC HTTP API when a Local Wi-Fi phone is connected and pushes updates."""
        last_needs_restart_logged = False
        while True:
            await asyncio.sleep(0.5)
            try:
                has_local = any(m == "local" for m in self.client_modes.values())
                enabled = self._is_feature_enabled("vlc_cinema_mode")
                pc_locked = await asyncio.to_thread(is_windows_workstation_locked)
                if not has_local or not enabled:
                    await asyncio.to_thread(self.vlc_cinema.detach_phone)
                    if self._last_vlc_cinema_sig is not None and self._last_vlc_cinema_sig[0]:
                        self._last_vlc_cinema_sig = (False, "stopped", "", (), 0, False, pc_locked)
                        await self._push_vlc_cinema_to_local_phones(
                            {
                                "action": "vlc_cinema_state",
                                "active": False,
                                "state": "stopped",
                                "pc_locked": pc_locked,
                            }
                        )
                    continue

                await asyncio.to_thread(self.vlc_cinema.poll_vlc_sync)
                if self.vlc_cinema.needs_vlc_restart and not last_needs_restart_logged:
                    last_needs_restart_logged = True
                    print("[VLC CINEMA] vlcrc updated — restart VLC once to enable HTTP 4K streaming.")
                elif not self.vlc_cinema.needs_vlc_restart:
                    last_needs_restart_logged = False

                payload = self.vlc_cinema.build_state_payload(local_ip=get_local_ip())
                payload["pc_locked"] = pc_locked
                sig = (
                    bool(payload.get("active", False)),
                    str(payload.get("state", "stopped")),
                    str(payload.get("stream_url", "")),
                    tuple(s.get("url", "") for s in payload.get("subtitles", [])),
                    int(float(payload.get("duration_sec", 0) or 0)),
                    bool(payload.get("needs_vlc_restart", False)),
                    pc_locked,
                )
                now = time.monotonic()
                periodic_sync = bool(payload.get("active")) and (now - self._last_vlc_sync_ts) >= 3.0
                if sig != self._last_vlc_cinema_sig or periodic_sync:
                    if sig != self._last_vlc_cinema_sig and payload.get("active"):
                        print(f"[VLC CINEMA] Ready: {payload.get('title')} ({payload.get('state')})")
                    self._last_vlc_cinema_sig = sig
                    self._last_vlc_sync_ts = now
                    await self._push_vlc_cinema_to_local_phones(payload)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass

    async def _on_global_url_ready(self, wss_url: str) -> None:
        await self._publish_firebase_endpoints(force=True)
        for dev_id, ws in list(self.connected_clients.items()):
            try:
                await self._send_encrypted(
                    ws,
                    dev_id,
                    {
                        "action": "global_url_update",
                        "global_ws_url": wss_url,
                        "firebase_db_url": self.firebase_sync.db_url,
                    },
                )
            except Exception:
                pass

    async def _handle_ipc_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        try:
            raw = await asyncio.wait_for(reader.readline(), timeout=5.0)
            if not raw:
                return
            req = json.loads(raw.decode("utf-8"))
            action = req.get("action")

            if action == "get_notifications":
                resp = {
                    "ok": True,
                    "notifications": self.notifications.get_history(),
                }
            elif action == "clear_notifications":
                self.notifications.clear_history()
                resp = {"ok": True}
            elif action == "reply_notification":
                notif_key = str(req.get("notif_key", "")).strip()
                reply_text = str(req.get("reply_text", "")).strip()
                if not notif_key or not reply_text:
                    resp = {"ok": False, "message": "Empty reply message"}
                elif not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    sent = await self._forward_to_phone(
                        {
                            "action": "notification_reply",
                            "notif_key": notif_key,
                            "reply_text": reply_text,
                        }
                    )
                    if sent:
                        print(f"[NOTIF REPLY] Sent reply ({len(reply_text)} chars)")
                    resp = {
                        "ok": sent,
                        "message": "Reply sent!" if sent else "Failed to reach phone",
                    }
            elif action == "get_calls_data":
                resp = {
                    "ok": True,
                    "contacts": self.phone_contacts,
                    "call_log": self.phone_call_log,
                    "bt_call_audio_ready": bool(
                        self.phone_state.get("bt_call_audio_ready", False)
                    ),
                }
            elif action == "refresh_calls_data":
                if not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    sent = await self._forward_to_phone(
                        {"action": "phone_control", "command": "sync_calls_data"}
                    )
                    resp = {
                        "ok": sent,
                        "message": "Syncing contacts & call history..."
                        if sent
                        else "Could not reach phone",
                    }
            elif action == "get_status":
                state_copy = dict(self.phone_state)
                state_copy["audio_on_pc"] = (
                    self.bt_audio.is_active
                    or bool(self.phone_state.get("call_audio_on_pc", False))
                )
                state_copy["screen_cast_active"] = self.screen_cast_active
                state_copy["universal_input_active"] = self.universal_input.is_active
                state_copy["vcam_active"] = bool(self.phone_state.get("vcam_active", False))
                call_copy = dict(self.active_call)
                if call_copy.get("state") == "active" and call_copy.get("audio_on_pc"):
                    if self.call_audio.output_device:
                        call_copy["output_device"] = self.call_audio.output_device
                    if self.call_audio.input_device:
                        call_copy["input_device"] = self.call_audio.input_device
                bt_conn = bool(
                    self.phone_state.get("bt_call_audio_ready")
                    or self.phone_state.get("bt_pc_in_range")
                )
                resp = {
                    "ok": True,
                    "pc_name": self.security.identity.get("device_name", "PC"),
                    "has_paired_devices": bool(self.security.paired_devices),
                    "connected_devices": list(self.connected_clients.keys()),
                    "connection_mode": self._current_connection_mode(),
                    "local_ip": get_local_ip(),
                    "local_port": self.port,
                    "global_ws_url": self.global_tunnel.wss_url,
                    "firebase_configured": self.firebase_sync.is_configured,
                    "save_dir": str(self.transfer_server.save_dir),
                    "toggles": asdict(self.settings.toggles),
                    "phone_state": state_copy,
                    "active_call": call_copy,
                    "vcam_status": self.vcam.status(),
                    "vlc_cinema": self.vlc_cinema.status_summary(),
                    "unlock_status": self._get_unlock_status_summary(),
                    "bt_connected": bt_conn,
                    "pc_bt_mac": self._pc_bt_mac,
                    "pc_bt_name": self._pc_bt_name,
                    "phone_bt_mac": str(self.phone_state.get("phone_bt_mac", "") or ""),
                    "phone_bt_name": str(self.phone_state.get("phone_bt_name", "") or ""),
                    "bt_onboarding_verified": bool(self._bt_onboarding_verified),
                }
            elif action == "cancel_proximity_lock":
                self._prox_cooldown_until = time.monotonic() + 30.0
                self._cancel_proximity_lock(reset_samples=True)
                resp = {"ok": True, "message": "Proximity lock cancelled for 30s"}
            elif action == "call_action":
                cmd = str(req.get("command", "")).strip().lower()
                if cmd == "ignore":
                    self.active_call["ignored"] = True
                    self.notifications.dismiss_incoming_call()
                    resp = {"ok": True, "message": "Call popup dismissed on laptop"}
                elif not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                elif cmd == "answer_on_pc":
                    self.notifications.dismiss_incoming_call()
                    self.active_call["ignored"] = False
                    self.active_call["audio_on_pc"] = True
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "answer_on_pc"}
                    )
                    phone_name = str(self.phone_state.get("phone_name", ""))
                    ok_bridge, msg_bridge = await asyncio.to_thread(
                        self.call_audio.start, phone_name
                    )
                    self.active_call["output_device"] = (
                        self.call_audio.output_device or "Laptop Speakers"
                    )
                    self.active_call["input_device"] = (
                        self.call_audio.input_device or "Laptop Mic"
                    )
                    self.phone_state["call_audio_on_pc"] = True
                    resp = {
                        "ok": sent or ok_bridge,
                        "message": msg_bridge if ok_bridge else "Answering call on laptop...",
                        "active_call": dict(self.active_call),
                    }
                elif cmd in ("decline", "end_call"):
                    self.notifications.dismiss_incoming_call()
                    await asyncio.to_thread(self.call_audio.stop)
                    self.active_call = self._default_active_call()
                    self.phone_state["call_audio_on_pc"] = False
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": cmd}
                    )
                    resp = {
                        "ok": sent,
                        "message": "Call declined" if cmd == "decline" else "Call ended",
                    }
                elif cmd == "transfer_to_phone":
                    await asyncio.to_thread(self.call_audio.stop)
                    self.active_call["audio_on_pc"] = False
                    self.active_call["output_device"] = "Phone Earpiece"
                    self.active_call["input_device"] = "Phone Mic"
                    self.phone_state["call_audio_on_pc"] = False
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "transfer_to_phone"}
                    )
                    resp = {
                        "ok": sent,
                        "message": "Call audio transferred to Phone",
                        "active_call": dict(self.active_call),
                    }
                elif cmd == "switch_to_pc":
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "switch_to_pc"}
                    )
                    phone_name = str(self.phone_state.get("phone_name", ""))
                    ok_bridge, msg_bridge = await asyncio.to_thread(
                        self.call_audio.start, phone_name
                    )
                    self.active_call["audio_on_pc"] = True
                    self.active_call["output_device"] = (
                        self.call_audio.output_device or "Laptop Speakers"
                    )
                    self.active_call["input_device"] = (
                        self.call_audio.input_device or "Laptop Mic"
                    )
                    self.phone_state["call_audio_on_pc"] = True
                    resp = {
                        "ok": sent or ok_bridge,
                        "message": msg_bridge,
                        "active_call": dict(self.active_call),
                    }
                elif cmd == "toggle_mute":
                    next_muted = not bool(self.active_call.get("muted", False))
                    self.active_call["muted"] = next_muted
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "set_mute", "muted": next_muted}
                    )
                    resp = {
                        "ok": sent,
                        "muted": next_muted,
                        "message": "Mic muted" if next_muted else "Mic unmuted",
                    }
                else:
                    resp = {"ok": False, "message": f"Unknown call action: {cmd}"}
            elif action == "phone_control":
                cmd = str(req.get("command", "")).strip()
                if cmd == "transfer_audio":
                    to_pc = bool(req.get("to_pc", False))
                    ok_media, msg_media = await self.bt_audio.set_audio_to_pc(
                        to_pc,
                        preferred_name=str(self.phone_state.get("phone_name", "")),
                    )
                    self.phone_state["call_audio_on_pc"] = to_pc
                    self.phone_state["audio_on_pc"] = self.bt_audio.is_active or to_pc
                    sent_phone = await self._forward_to_phone(
                        {
                            "action": "phone_control",
                            "command": "transfer_audio",
                            "to_pc": to_pc,
                        }
                    )
                    hfp_ready = bool(self.phone_state.get("bt_call_audio_ready", False))
                    if to_pc:
                        if hfp_ready:
                            final_msg = "Call audio, mic & media routed to This PC"
                        elif ok_media:
                            final_msg = (
                                "Media routed to PC. For voice call mic, enable 'Phone calls' in Phone Bluetooth settings."
                            )
                        else:
                            final_msg = msg_media
                    else:
                        final_msg = "Audio & call mic returned to Phone"
                    resp = {
                        "ok": ok_media or sent_phone,
                        "message": final_msg,
                        "audio_on_pc": to_pc and (ok_media or hfp_ready),
                    }
                elif cmd == "ring_phone" and bool(req.get("ring", False)) and not self._is_feature_enabled("find_my_phone"):
                    resp = {
                        "ok": False,
                        "message": "Find My Phone is OFF in Settings",
                    }
                elif not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    if cmd == "set_dnd":
                        self.phone_state["dnd_enabled"] = bool(req.get("enabled", False))
                    elif cmd == "set_mute":
                        self.phone_state["is_muted"] = bool(req.get("muted", False))
                    elif cmd == "ring_phone":
                        self.phone_state["is_ringing"] = bool(req.get("ring", False))

                    forward_payload = {"action": "phone_control", "command": cmd}
                    for k in ("enabled", "muted", "ring", "number"):
                        if k in req:
                            forward_payload[k] = req[k]

                    sent = await self._forward_to_phone(forward_payload)
                    resp = {
                        "ok": sent,
                        "message": f"Sent '{cmd}' to phone"
                        if sent
                        else "Failed to reach phone",
                    }
            elif action == "set_toggle":
                feature = str(req.get("feature", ""))
                enabled = bool(req.get("enabled", False))
                ok = self.settings.set_feature(feature, enabled)
                toggles_dict = asdict(self.settings.toggles)
                if ok:
                    if feature == "clipboard_sync" and enabled:
                        cb_ok, current_text = await asyncio.to_thread(get_clipboard_text)
                        if cb_ok and current_text:
                            self._last_clipboard_text = current_text
                    if feature == "remote_pc_on_phone" and not enabled:
                        for active_id in list(self._pc_screen_tasks.keys()):
                            await self._stop_pc_screen_stream(
                                active_id, notify=True, reason="PC Screen on Phone turned OFF"
                            )
                    if feature == "remote_phone_on_pc" and not enabled and self.screen_cast_active:
                        await self._forward_to_phone(
                            {"action": "phone_control", "command": "stop_screen_cast"}
                        )
                    if feature == "find_my_phone" and not enabled and self.phone_state.get("is_ringing"):
                        self.phone_state["is_ringing"] = False
                        await self._forward_to_phone(
                            {"action": "phone_control", "command": "ring_phone", "ring": False}
                        )
                    if feature == "phone_camera" and not enabled:
                        self._vcam_phone_streaming = False
                        self.phone_state["vcam_active"] = False
                        self.vcam.set_phone_online(False)
                        await self._forward_to_phone({"action": "vcam_control", "cmd": "stop"})
                    if feature == "vlc_cinema_mode" and not enabled:
                        await asyncio.to_thread(self.vlc_cinema.detach_phone)
                        self._last_vlc_cinema_sig = (False, "stopped", "", (), 0, False)
                        await self._push_vlc_cinema_to_local_phones(
                            {"action": "vlc_cinema_state", "active": False, "state": "stopped"}
                        )
                    if feature == "remote_pc_unlock":
                        await asyncio.to_thread(self._sync_unlock_config_to_programdata, enabled)
                    await self._forward_to_phone(
                        {"action": "settings_state", "ok": True, "toggles": toggles_dict}
                    )
                resp = {"ok": ok, "toggles": toggles_dict}
            elif action == "generate_qr":
                session = await asyncio.to_thread(self.generate_pairing_qr)
                resp = {
                    "ok": True,
                    "qr_path": str(self.last_qr_path),
                    "fingerprint": session.get("fingerprint", ""),
                    "local_ip": session.get("ip", ""),
                    "port": session.get("port", self.port),
                }
            elif action == "unpair_phone":
                try:
                    # 1. Best-effort notify connected phones before closing sockets
                    await self._forward_to_phone({"action": "unpaired"})
                    await asyncio.sleep(0.08)
                except Exception:
                    pass
                for dev_id, ws in list(self.connected_clients.items()):
                    try:
                        await ws.close(code=4000, reason="Unpaired by PC")
                    except Exception:
                        pass
                self.connected_clients.clear()
                self.client_modes.clear()
                self.last_seen.clear()
                self.security.paired_devices.clear()
                self.security._active_pairing_tokens.clear()
                self.security.active_pairing = None
                self.security._save_paired_devices()
                self._last_qr_session = None
                self._last_qr_png_b64 = ""
                self._last_qr_expires_at = 0.0
                self.phone_state["phone_name"] = "Android Phone"
                self.phone_state["bluetooth_connected"] = False
                self.phone_state["bt_call_audio_ready"] = False
                self.phone_state["bt_pc_in_range"] = False
                self.phone_state["phone_bt_mac"] = ""
                self.phone_state["phone_bt_name"] = ""
                self._bt_onboarding_verified = False
                self.active_call = {
                    "state": "idle",
                    "name": "",
                    "number": "",
                    "audio_on_pc": False,
                    "muted": False,
                    "output_device": "",
                    "input_device": "",
                    "started_ts": 0,
                    "ignored": False,
                }
                try:
                    self.bt_audio.set_paired_phone_bt(mac="", name="")
                    self.bt_audio.stop_call_audio_bridge()
                except Exception:
                    pass
                for p in (
                    BASE_DIR / "unlock_enrollment_staging.json",
                    Path(r"C:\ProgramData\AllConnect\unlock\unlock_devices.json"),
                    self._bt_state_path,
                ):
                    try:
                        if p.is_file():
                            p.unlink()
                    except Exception:
                        pass
                print("[UNPAIR] Phone unpaired and pairing data cleared.")
                resp = {"ok": True, "message": "Phone unpaired and pairing data cleared."}
            elif action == "trigger_bt_connect":
                sent = await self._forward_to_phone(
                    {
                        "action": "trigger_bt_connect",
                        "pc_bt_mac": self._pc_bt_mac,
                        "pc_bt_name": self._pc_bt_name,
                    }
                )
                asyncio.create_task(self.bt_audio.try_reconnect_profile())
                resp = {
                    "ok": sent,
                    "message": "Bluetooth connect triggered" if sent else "Phone offline",
                }
            elif action == "mark_bt_onboarding_verified":
                self._bt_onboarding_verified = True
                self._save_bt_paired_state()
                resp = {"ok": True}
            elif action == "get_pairing_qr_session":
                try:
                    now_ts = time.time()
                    force_refresh = bool(req.get("force_refresh", False))
                    if (
                        force_refresh
                        or self._last_qr_session is None
                        or not self._last_qr_png_b64
                        or now_ts >= self._last_qr_expires_at
                    ):
                        await asyncio.to_thread(self.generate_pairing_qr)
                    sess = self._last_qr_session or {}
                    remaining_sec = max(1, int(self._last_qr_expires_at - time.time()))
                    resp = {
                        "ok": True,
                        "qr_payload": json.dumps(sess, ensure_ascii=False),
                        "qr_png_b64": self._last_qr_png_b64,
                        "expires_at": int(self._last_qr_expires_at),
                        "remaining_seconds": remaining_sec,
                        "ttl_seconds": 60,
                        "local_ip": sess.get("ip", get_local_ip()),
                        "port": sess.get("port", self.port),
                        "global_url": sess.get("global_ws_url", ""),
                    }
                except Exception as exc:
                    resp = {
                        "ok": False,
                        "error": f"QR generation failed: {exc}",
                    }
            elif action == "get_system_setup_status":
                import system_setup

                st = await asyncio.to_thread(system_setup.get_system_setup_status)
                resp = st
            elif action == "run_system_setup":
                if sys.platform != "win32":
                    resp = {"ok": False, "message": "Windows only"}
                else:
                    if is_frozen():
                        exe = str(Path(sys.executable).resolve())
                        params = "--mode system-setup --apply-all"
                        workdir = str(get_engine_dir())
                    else:
                        exe = str(sys.executable)
                        setup_script = get_engine_dir() / "system_setup.py"
                        params = f'"{setup_script}" --apply-all'
                        workdir = str(get_engine_dir())
                    rc = ctypes.windll.shell32.ShellExecuteW(
                        None,
                        "runas",
                        exe,
                        params,
                        workdir,
                        0,
                    )
                    ok_uac = int(rc) > 32
                    resp = {
                        "ok": ok_uac,
                        "message": "Elevated System Setup launched. Approve the UAC prompt to finish."
                        if ok_uac
                        else "UAC elevation was cancelled or failed.",
                    }
            elif action == "get_unlock_setup_status":
                import system_setup

                st = await asyncio.to_thread(system_setup.get_system_setup_status)
                full_acc, dom, uname = self._detect_windows_account()
                phone_enrolled = bool(self.phone_state.get("unlock_enrolled", False))
                devices_file = get_programdata_dir() / "unlock" / "unlock_devices.json"
                try:
                    if devices_file.is_file():
                        d_json = json.loads(devices_file.read_text(encoding="utf-8"))
                        if isinstance(d_json.get("devices"), dict) and d_json["devices"]:
                            phone_enrolled = True
                except Exception:
                    pass
                if not phone_enrolled and (BASE_DIR / "unlock_enrollment_staging.json").is_file():
                    phone_enrolled = True
                resp = {
                    "ok": True,
                    "detected_username": full_acc,
                    "detected_domain": dom,
                    "detected_short_user": uname,
                    "credentials_saved": bool(st.get("unlock_credentials_saved", False)),
                    "unlock_service_running": bool(st.get("unlock_service", False)),
                    "credential_provider_ready": bool(st.get("credential_provider", False)),
                    "windows_hello_ready": bool(st.get("windows_hello_ready", True)),
                    "phone_enrolled": phone_enrolled,
                }
            elif action == "save_unlock_credentials":
                import setup_unlock_admin
                from unlock_service import UNLOCK_VAULT_DIR, dpapi_protect_machine

                raw_user = str(req.get("username", "")).strip()
                password = str(req.get("password", ""))
                _, def_dom, def_user = self._detect_windows_account()
                if not raw_user:
                    dom, uname = def_dom, def_user
                elif "\\" in raw_user:
                    dom, uname = [p.strip() for p in raw_user.split("\\", 1)]
                else:
                    dom, uname = ".", raw_user

                if not uname or not password:
                    resp = {"ok": False, "message": "Username and Windows password are required."}
                else:
                    valid = await asyncio.to_thread(
                        setup_unlock_admin.verify_windows_credentials,
                        dom,
                        uname,
                        password,
                    )
                    if not valid and dom != ".":
                        valid = await asyncio.to_thread(
                            setup_unlock_admin.verify_windows_credentials,
                            ".",
                            uname,
                            password,
                        )
                        if valid:
                            dom = "."
                    if not valid:
                        resp = {
                            "ok": False,
                            "message": "Windows password verification failed. Enter your Windows login password (not 4-digit PIN).",
                        }
                    else:
                        if setup_unlock_admin.is_admin():
                            await asyncio.to_thread(
                                setup_unlock_admin.save_credentials_to_vault,
                                dom,
                                uname,
                                password,
                            )
                            await asyncio.to_thread(setup_unlock_admin.save_config, True)
                            self.settings.set_feature("remote_pc_unlock", True)
                            resp = {
                                "ok": True,
                                "message": "Credentials encrypted with Windows DPAPI — Ready for Fingerprint Unlock.",
                            }
                        else:
                            payload_bytes = json.dumps(
                                {"domain": dom, "username": uname, "password": password},
                                ensure_ascii=False,
                            ).encode("utf-8")
                            dpapi_blob = await asyncio.to_thread(dpapi_protect_machine, payload_bytes)
                            tmp_blob = BASE_DIR / f"unlock_blob_{secrets.token_hex(6)}.bin"
                            tmp_blob.write_bytes(dpapi_blob)
                            ok_uac = await asyncio.to_thread(
                                self._run_elevated_setup,
                                f'--install-vault-blob "{tmp_blob}"',
                            )
                            if ok_uac:
                                self.settings.set_feature("remote_pc_unlock", True)
                                resp = {
                                    "ok": True,
                                    "message": "Credentials encrypted with Windows DPAPI — Approve UAC prompt to complete.",
                                }
                            else:
                                try:
                                    tmp_blob.unlink(missing_ok=True)
                                except Exception:
                                    pass
                                resp = {
                                    "ok": False,
                                    "message": "Administrator approval (UAC) is required to save to protected SYSTEM vault.",
                                }
            elif action == "clear_unlock_credentials":
                import setup_unlock_admin
                from unlock_service import UNLOCK_VAULT_DIR

                vault_file = UNLOCK_VAULT_DIR / "unlock_vault.bin"
                if setup_unlock_admin.is_admin():
                    if vault_file.exists():
                        vault_file.unlink()
                    resp = {"ok": True, "message": "Saved unlock credentials cleared."}
                else:
                    ok_uac = await asyncio.to_thread(self._run_elevated_setup, "--clear-vault")
                    resp = {
                        "ok": ok_uac,
                        "message": "Credential vault clear requested (approve UAC)."
                        if ok_uac
                        else "Could not launch elevated vault cleanup.",
                    }
            elif action == "trigger_phone_biometric_enroll":
                if not self.connected_clients:
                    resp = {"ok": False, "message": "Connect your phone first"}
                else:
                    sent = await self._forward_to_phone({"action": "request_biometric_enroll"})
                    resp = {
                        "ok": sent,
                        "message": "Enrollment prompt sent to your phone."
                        if sent
                        else "Could not reach phone.",
                    }
            elif action == "send_files":
                if not self._is_feature_enabled("file_sharing"):
                    resp = {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings.",
                    }
                elif not self.connected_clients:
                    resp = {
                        "ok": False,
                        "message": "No phone connected. Make sure All Connect is Online on your phone.",
                    }
                else:
                    paths = req.get("paths", [])
                    target_dir = str(req.get("target_dir", "")).strip()
                    if not isinstance(paths, list) or not paths:
                        resp = {"ok": False, "message": "No files selected."}
                    else:
                        try:
                            batch = self.transfer_server.register_outgoing_batch(
                                [str(p) for p in paths],
                                target_dir=target_dir,
                            )
                            sent = await self._forward_to_phone(
                                {
                                    "action": "incoming_file_batch",
                                    "batch_id": batch.batch_id,
                                    "total_files": len(batch.files),
                                    "total_bytes": batch.total_bytes,
                                    "target_dir": batch.target_dir,
                                }
                            )
                            if sent:
                                count = len(batch.files)
                                label = "1 file" if count == 1 else f"{count} files"
                                resp = {
                                    "ok": True,
                                    "message": f"Sending {label} to phone...",
                                }
                            else:
                                resp = {
                                    "ok": False,
                                    "message": "Failed to notify connected phone.",
                                }
                        except Exception as exc:
                            resp = {"ok": False, "message": str(exc)}
            elif action == "phone_fs_list":
                resp = await self._request_from_phone(
                    {
                        "action": "phone_fs_request",
                        "op": "list",
                        "path": str(req.get("path", "")),
                    },
                    timeout=10.0,
                )
            elif action == "phone_fs_thumb":
                resp = await self._request_from_phone(
                    {
                        "action": "phone_fs_request",
                        "op": "thumb",
                        "path": str(req.get("path", "")),
                    },
                    timeout=8.0,
                )
            elif action == "phone_fs_delete":
                paths = req.get("paths", [])
                resp = await self._request_from_phone(
                    {
                        "action": "phone_fs_request",
                        "op": "delete",
                        "paths": [str(p) for p in paths] if isinstance(paths, list) else [],
                    },
                    timeout=10.0,
                )
            elif action == "phone_fs_pull":
                paths = req.get("paths", [])
                resp = await self._request_from_phone(
                    {
                        "action": "phone_fs_request",
                        "op": "pull",
                        "paths": [str(p) for p in paths] if isinstance(paths, list) else [],
                    },
                    timeout=10.0,
                )
            elif action == "phone_fs_push":
                if not self._is_feature_enabled("file_sharing"):
                    resp = {"ok": False, "message": "File Sharing is OFF in Settings."}
                elif not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    target_dir = str(req.get("target_dir", "")).strip()
                    paths = req.get("paths", [])
                    if req.get("pick_files") is True:
                        paths = await asyncio.to_thread(_pick_files_dialog)
                    if not isinstance(paths, list) or not paths:
                        resp = {"ok": False, "message": "No files selected"}
                    else:
                        try:
                            batch = self.transfer_server.register_outgoing_batch(
                                [str(p) for p in paths],
                                target_dir=target_dir,
                            )
                            sent = await self._forward_to_phone(
                                {
                                    "action": "incoming_file_batch",
                                    "batch_id": batch.batch_id,
                                    "total_files": len(batch.files),
                                    "total_bytes": batch.total_bytes,
                                    "target_dir": batch.target_dir,
                                }
                            )
                            count = len(batch.files)
                            label = "1 file" if count == 1 else f"{count} files"
                            resp = {
                                "ok": sent,
                                "message": f"Uploading {label} to phone..."
                                if sent
                                else "Failed to notify phone",
                            }
                        except Exception as exc:
                            resp = {"ok": False, "message": str(exc)}
            elif action == "get_sms_threads":
                if not self._is_feature_enabled("sms_sync"):
                    resp = {"ok": False, "message": "SMS Sync is OFF in Settings"}
                else:
                    resp = await self._request_from_phone(
                        {
                            "action": "sms_request",
                            "op": "threads",
                            "query": str(req.get("query", "")),
                        },
                        timeout=12.0,
                    )
            elif action == "get_sms_messages":
                if not self._is_feature_enabled("sms_sync"):
                    resp = {"ok": False, "message": "SMS Sync is OFF in Settings"}
                else:
                    resp = await self._request_from_phone(
                        {
                            "action": "sms_request",
                            "op": "messages",
                            "thread_id": str(req.get("thread_id", "")),
                            "address": str(req.get("address", "")),
                        },
                        timeout=12.0,
                    )
            elif action == "send_sms":
                if not self._is_feature_enabled("sms_sync"):
                    resp = {"ok": False, "message": "SMS Sync is OFF in Settings"}
                else:
                    resp = await self._request_from_phone(
                        {
                            "action": "sms_request",
                            "op": "send",
                            "address": str(req.get("address", "")),
                            "body": str(req.get("body", "")),
                            "thread_id": str(req.get("thread_id", "")),
                        },
                        timeout=12.0,
                    )
            elif action == "get_phone_apps":
                resp = await self._request_from_phone(
                    {
                        "action": "apps_request",
                        "op": "list",
                        "refresh": bool(req.get("refresh", False)),
                    },
                    timeout=18.0,
                )
            elif action == "launch_phone_app":
                pkg = str(req.get("package", "")).strip()
                auto_mirror = bool(req.get("auto_mirror", False))
                if not pkg:
                    resp = {"ok": False, "message": "Missing package name"}
                else:
                    resp = await self._request_from_phone(
                        {"action": "apps_request", "op": "launch", "package": pkg},
                        timeout=10.0,
                    )
                    if resp.get("ok") and auto_mirror:
                        await self._forward_to_phone(
                            {"action": "phone_control", "command": "start_screen_cast"}
                        )
            elif action == "get_universal_input_state":
                resp = {
                    "ok": True,
                    "active": self.universal_input.is_active,
                    "enabled": self._is_feature_enabled("universal_input"),
                }
            elif action == "set_universal_input":
                enable = bool(req.get("active", False))
                if enable and not self._is_feature_enabled("universal_input"):
                    resp = {"ok": False, "message": "Universal Control is OFF in Settings"}
                elif enable and not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    new_state = self.universal_input.set_active(enable)
                    resp = {"ok": True, "active": new_state}
            elif action == "trigger_doc_scan":
                mode = str(req.get("mode", "scan_image")).strip() or "scan_image"
                if not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    pc_name = self.security.identity.get("device_name", "Windows PC")
                    sent = await self._forward_to_phone(
                        {
                            "action": "start_doc_scan",
                            "mode": mode,
                            "pc_name": pc_name,
                            "reason": "Quick Scan / Snap (Ctrl+Alt+C)",
                        }
                    )
                    resp = {
                        "ok": sent,
                        "message": "Tap Allow on your phone notification to open camera"
                        if sent
                        else "Failed to reach phone",
                    }
            elif action == "get_favorite_apps":
                resp = {"ok": True, "favorites": self._load_favorite_apps()}
            elif action == "set_favorite_apps":
                pkgs = req.get("favorites", [])
                saved = self._save_favorite_apps(pkgs if isinstance(pkgs, list) else [])
                resp = {"ok": True, "favorites": saved}
            elif action == "get_vcam_status":
                resp = {
                    "ok": True,
                    **self.vcam.status(),
                    "enabled": self._is_feature_enabled("phone_camera"),
                }
            elif action == "set_vcam_control":
                if not self._is_feature_enabled("phone_camera"):
                    resp = {"ok": False, "message": "Phone Camera is OFF in Settings"}
                else:
                    st = self.vcam.configure(
                        lens=req.get("lens"),
                        torch=req.get("torch") if "torch" in req else None,
                        rotation=req.get("rotation") if "rotation" in req else None,
                    )
                    cmd = str(req.get("cmd", "")).strip()
                    if cmd == "start":
                        self._vcam_rejected_until_close = False
                        self.vcam.last_error = ""
                    sent = True
                    if self.connected_clients and (cmd or self._vcam_phone_streaming):
                        sent = await self._forward_to_phone(
                            {
                                "action": "vcam_control",
                                "cmd": cmd or "update",
                                "lens": st["lens"],
                                "torch": st["torch"],
                                "rotation": st["rotation"],
                                "pc_name": self.security.identity.get("device_name", "Windows PC"),
                                "reason": "Windows Virtual Camera",
                            }
                        )
                    resp = {"ok": sent, **st}
            elif action == "stop_vcam":
                self._vcam_phone_streaming = False
                self.phone_state["vcam_active"] = False
                self.vcam.set_phone_online(False)
                if self.connected_clients:
                    await self._forward_to_phone({"action": "vcam_control", "cmd": "stop"})
                resp = {"ok": True, **self.vcam.status()}
            else:
                resp = {"ok": False, "message": "Invalid IPC action"}

            writer.write((json.dumps(resp, ensure_ascii=False) + "\n").encode("utf-8"))
            await writer.drain()
        except Exception:
            pass
        finally:
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass

    async def _clipboard_watcher_loop(self) -> None:
        ok, initial_text = await asyncio.to_thread(get_clipboard_text)
        if ok and initial_text:
            self._last_clipboard_text = initial_text
        img_ok, init_hash, _ = await asyncio.to_thread(get_clipboard_image_b64)
        if img_ok and init_hash:
            self._last_clipboard_img_hash = init_hash

        while True:
            await asyncio.sleep(0.6)
            if not self.connected_clients or not self._is_feature_enabled("clipboard_sync"):
                continue

            ok, current_text = await asyncio.to_thread(get_clipboard_text)
            if ok and current_text and current_text != self._last_clipboard_text:
                if len(current_text) <= MAX_CLIPBOARD_CHARS:
                    self._last_clipboard_text = current_text
                    print(f"[CLIPBOARD AUTO] PC -> Phone ({len(current_text)} chars)")
                    await self._forward_to_phone(
                        {
                            "action": "clipboard_sync_update",
                            "text": current_text,
                        }
                    )
                continue

            img_ok, img_hash, img_b64 = await asyncio.to_thread(get_clipboard_image_b64)
            if img_ok and img_hash and img_b64 and img_hash != self._last_clipboard_img_hash:
                self._last_clipboard_img_hash = img_hash
                print(f"[CLIPBOARD IMAGE AUTO] PC -> Phone ({len(img_b64) // 1024} KB)")
                await self._forward_to_phone(
                    {
                        "action": "clipboard_image_update",
                        "image_b64": img_b64,
                        "digest": img_hash,
                    }
                )

    async def _handle_encrypted_action(
        self,
        websocket: websockets.ServerConnection,
        device_id: str,
        payload: dict,
        conn_mode: str,
    ) -> None:
        action = payload.get("action")
        self.last_seen[device_id] = int(time.time())

        if action == "heartbeat":
            pc_locked = await asyncio.to_thread(is_windows_workstation_locked)
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "heartbeat_ack",
                    "status": "online",
                    "mode": conn_mode,
                    "pc_id": self.security.identity["device_id"],
                    "pc_name": self.security.identity["device_name"],
                    "laptop_battery": get_laptop_battery_info(),
                    "pc_locked": pc_locked,
                    "global_ws_url": self.global_tunnel.wss_url,
                    "firebase_db_url": self.firebase_sync.db_url,
                    "server_time": int(time.time()),
                },
            )
            return

        # --- Live Phone Screen Cast Frames & Status ---
        if action == "screen_frame":
            jpg_b64 = payload.get("jpg_b64")
            w = int(payload.get("w", 0) or 0)
            h = int(payload.get("h", 0) or 0)
            if isinstance(jpg_b64, str) and jpg_b64:
                was_active = self.screen_cast_active
                dims_changed = (w > 0 and h > 0) and (
                    w != self.screen_width or h != self.screen_height
                )
                self.screen_cast_active = True
                if w > 0 and h > 0:
                    self.screen_width = w
                    self.screen_height = h
                self.phone_state["screen_cast_active"] = True

                if not was_active or dims_changed:
                    await self._broadcast_screen_data(
                        json.dumps(
                            {
                                "type": "screen_state",
                                "active": True,
                                "w": self.screen_width,
                                "h": self.screen_height,
                            }
                        )
                    )
                if self.screen_viewers:
                    try:
                        jpg_bytes = base64.b64decode(jpg_b64)
                        await self._broadcast_screen_data(jpg_bytes)
                    except Exception:
                        pass
            return

        if action == "screen_cast_status":
            active = bool(payload.get("active", False))
            w = int(payload.get("w", self.screen_width) or 0)
            h = int(payload.get("h", self.screen_height) or 0)
            msg = str(payload.get("message", "")).strip()
            self.screen_cast_active = active
            if w > 0 and h > 0:
                self.screen_width = w
                self.screen_height = h
            self.phone_state["screen_cast_active"] = active
            await self._broadcast_screen_data(
                json.dumps(
                    {
                        "type": "screen_state",
                        "active": active,
                        "w": self.screen_width,
                        "h": self.screen_height,
                        "message": msg,
                    }
                )
            )
            return

        if action == "bt_state_update":
            connected = bool(payload.get("connected", False))
            self.phone_state["bluetooth_connected"] = connected
            self.phone_state["bt_call_audio_ready"] = connected
            self.phone_state["bt_pc_in_range"] = connected
            p_mac = str(payload.get("phone_bt_mac") or "").strip().upper()
            p_name = str(payload.get("phone_bt_name") or "").strip()
            if p_mac:
                self.phone_state["phone_bt_mac"] = p_mac
            if p_name:
                self.phone_state["phone_bt_name"] = p_name
            if p_mac or p_name:
                self.bt_audio.set_paired_phone_bt(mac=p_mac, name=p_name)
                self._save_bt_paired_state()
            return

        # --- Live Phone Telemetry, Wallpaper, Contacts & Call Log ---
        if action == "phone_telemetry":
            for key in (
                "phone_name",
                "battery_percent",
                "is_charging",
                "wifi_connected",
                "bluetooth_connected",
                "bt_call_audio_ready",
                "bt_pc_in_range",
                "call_audio_on_pc",
                "phone_bt_mac",
                "phone_bt_name",
                "network_bars",
                "network_type",
                "dnd_enabled",
                "is_muted",
                "is_ringing",
            ):
                if key in payload and payload[key] is not None:
                    self.phone_state[key] = payload[key]
            if payload.get("phone_bt_mac") or payload.get("phone_bt_name"):
                self.bt_audio.set_paired_phone_bt(
                    mac=str(payload.get("phone_bt_mac") or ""),
                    name=str(payload.get("phone_bt_name") or ""),
                )
                self._save_bt_paired_state()
            self._check_phone_battery_alerts()
            if (
                self._is_feature_enabled("proximity_auto_lock")
                and conn_mode == "local"
                and "bt_pc_in_range" in payload
                and payload["bt_pc_in_range"] is not None
            ):
                in_range = bool(payload["bt_pc_in_range"])
                self._prox_samples.append(in_range)
                in_count = sum(1 for s in self._prox_samples if s)
                far_count = len(self._prox_samples) - in_count
                if in_count >= 2 or in_range and len(self._prox_samples) < 5:
                    self._prox_far_since = None
                    self._cancel_proximity_lock()
                elif len(self._prox_samples) >= 5 and far_count >= 5:
                    now_m = time.monotonic()
                    if self._prox_far_since is None:
                        self._prox_far_since = now_m
                    elif (now_m - self._prox_far_since) >= 12.0:
                        self._schedule_proximity_lock("Bluetooth proximity out of range")
            return

        if action == "phone_wallpaper":
            wp_b64 = payload.get("image_b64")
            if isinstance(wp_b64, str) and wp_b64:
                self.phone_state["wallpaper_b64"] = wp_b64
                print(f"[PHONE WALLPAPER] Synced ({len(wp_b64) // 1024} KB)")
            return

        if action == "phone_contacts":
            items = payload.get("items")
            if isinstance(items, list):
                cleaned: list[dict] = []
                for it in items[:500]:
                    if isinstance(it, dict):
                        cleaned.append(
                            {
                                "name": str(it.get("name", "")).strip(),
                                "number": str(it.get("number", "")).strip(),
                            }
                        )
                self.phone_contacts = cleaned
                print(f"[CONTACTS] Synced {len(cleaned)} contacts from phone")
            return

        if action == "phone_call_log":
            items = payload.get("items")
            if isinstance(items, list):
                cleaned_logs: list[dict] = []
                for it in items[:80]:
                    if isinstance(it, dict):
                        cleaned_logs.append(
                            {
                                "name": str(it.get("name", "")).strip(),
                                "number": str(it.get("number", "")).strip(),
                                "type": str(it.get("type", "other")).strip(),
                                "ts": int(it.get("ts", 0) or 0),
                                "duration": int(it.get("duration", 0) or 0),
                            }
                        )
                self.phone_call_log = cleaned_logs
                print(f"[CALL LOG] Synced {len(cleaned_logs)} recent calls from phone")
            return

        if action == "call_state_update":
            state = str(payload.get("state", "idle")).strip().lower()
            raw_number = str(payload.get("number", "")).strip()
            raw_name = str(payload.get("name", "")).strip()
            audio_on_pc = bool(payload.get("audio_on_pc", False))
            muted = bool(payload.get("muted", False))
            ts = int(payload.get("ts", 0) or time.time())

            resolved_name = self._resolve_caller_name(raw_name, raw_number)

            if state == "ringing":
                prev_state = self.active_call.get("state")
                same_ring = (
                    prev_state == "ringing"
                    and self.active_call.get("number", "") == raw_number
                )
                ignored = bool(self.active_call.get("ignored", False)) if same_ring else False
                self.active_call = {
                    "state": "ringing",
                    "name": resolved_name,
                    "number": raw_number,
                    "audio_on_pc": False,
                    "muted": False,
                    "output_device": "",
                    "input_device": "",
                    "started_ts": 0,
                    "ignored": ignored,
                }
                self.phone_state["call_audio_on_pc"] = False
                if not ignored:
                    self.notifications.show_incoming_call(
                        name=resolved_name,
                        number=raw_number,
                        ts=ts,
                    )
            elif state == "active":
                self.notifications.dismiss_incoming_call()
                prev_state = self.active_call.get("state")
                started_ts = (
                    int(self.active_call.get("started_ts") or 0)
                    if prev_state == "active"
                    else ts
                )
                if started_ts <= 0:
                    started_ts = int(time.time())
                use_name = resolved_name
                if use_name in ("Incoming Call", "Active Call", "") and self.active_call.get("name"):
                    use_name = str(self.active_call["name"])
                use_number = raw_number or str(self.active_call.get("number", ""))

                self.phone_state["call_audio_on_pc"] = audio_on_pc
                if audio_on_pc:
                    phone_name = str(self.phone_state.get("phone_name", ""))
                    if not self.call_audio.is_active:
                        await asyncio.to_thread(self.call_audio.start, phone_name)
                    out_dev = self.call_audio.output_device or "Laptop Speakers"
                    in_dev = self.call_audio.input_device or "Laptop Mic"
                else:
                    # STRICT ON-DEMAND: Stay on Phone earpiece & stop bridge if running
                    if self.call_audio.is_active:
                        await asyncio.to_thread(self.call_audio.stop)
                    out_dev = "Phone Earpiece"
                    in_dev = "Phone Mic"

                self.active_call = {
                    "state": "active",
                    "name": use_name or "Active Call",
                    "number": use_number,
                    "audio_on_pc": audio_on_pc,
                    "muted": muted,
                    "output_device": out_dev,
                    "input_device": in_dev,
                    "started_ts": started_ts,
                    "ignored": False,
                }
            else:
                self.notifications.dismiss_incoming_call()
                if self.call_audio.is_active:
                    await asyncio.to_thread(self.call_audio.stop)
                self.phone_state["call_audio_on_pc"] = False
                self.active_call = self._default_active_call()
            return

        if action == "get_wallpaper":
            wp_b64 = await asyncio.to_thread(get_wallpaper_b64)
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "wallpaper_data",
                    "ok": wp_b64 is not None,
                    "image_b64": wp_b64,
                },
            )
            return

        if action == "get_settings":
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "settings_state",
                    "toggles": asdict(self.settings.toggles),
                },
            )
            return

        if action == "set_toggle":
            feature = str(payload.get("feature", ""))
            enabled = bool(payload.get("enabled", False))
            ok = self.settings.set_feature(feature, enabled)

            if ok and feature == "clipboard_sync" and enabled:
                cb_ok, current_text = await asyncio.to_thread(get_clipboard_text)
                if cb_ok and current_text:
                    self._last_clipboard_text = current_text
            if ok and feature == "remote_pc_on_phone" and not enabled:
                for active_id in list(self._pc_screen_tasks.keys()):
                    await self._stop_pc_screen_stream(
                        active_id, notify=True, reason="PC Screen on Phone turned OFF"
                    )
            if ok and feature == "universal_input" and not enabled:
                self.universal_input.set_active(False)
            if ok and feature == "proximity_auto_lock" and not enabled:
                self._cancel_proximity_lock()
            if ok and feature == "phone_camera" and not enabled:
                self._vcam_phone_streaming = False
                self.phone_state["vcam_active"] = False
                self.vcam.set_phone_online(False)
                await self._send_encrypted(
                    websocket, device_id, {"action": "vcam_control", "cmd": "stop"}
                )
            if ok and feature == "vlc_cinema_mode" and not enabled:
                await asyncio.to_thread(self.vlc_cinema.detach_phone)
                self._last_vlc_cinema_sig = (False, "stopped", "", (), 0, False)
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "vlc_cinema_state", "active": False, "state": "stopped"},
                )
            if ok and feature == "remote_pc_unlock":
                await asyncio.to_thread(self._sync_unlock_config_to_programdata, enabled)

            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "settings_state",
                    "ok": ok,
                    "toggles": asdict(self.settings.toggles),
                },
            )
            return

        # --- Phone Notification Sync + Auto OTP Copy + Direct Reply ---
        if action == "phone_notification":
            app_name = str(payload.get("app_name", "Phone")).strip() or "Phone"
            package_name = str(payload.get("package_name", "")).strip()
            notif_key = str(payload.get("notif_key", "")).strip()
            can_reply = bool(payload.get("can_reply", False))
            title = str(payload.get("title", "")).strip()
            text = str(payload.get("text", "")).strip()
            auto_copy_otp = bool(payload.get("auto_copy_otp", True))
            notif_ts = int(payload.get("ts", int(time.time())))

            otp = str(payload.get("otp", "")).strip()
            if not otp:
                otp = extract_otp_code(title, text)

            otp_copied = False
            if otp and auto_copy_otp:
                self._last_clipboard_text = otp
                cb_ok, _ = await asyncio.to_thread(set_clipboard_text, otp)
                otp_copied = bool(cb_ok)

            self.notifications.show_notification(
                app_name=app_name,
                title=title,
                text=text,
                otp=otp,
                otp_copied=otp_copied,
                package_name=package_name,
                notif_key=notif_key,
                can_reply=can_reply,
                ts=notif_ts,
            )

            if otp and otp_copied:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": True,
                        "silent": False,
                        "message": f"OTP {otp} auto-copied to PC",
                    },
                )
            return

        # --- Wireless Touchpad & Keyboard ---
        if action in (
            "mouse_move",
            "mouse_click",
            "mouse_button",
            "mouse_scroll",
            "keyboard_text",
            "keyboard_key",
            "keyboard_shortcut",
        ):
            if not self._is_feature_enabled("wireless_mouse_keyboard"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Wireless Mouse & Keyboard is OFF in Settings",
                    },
                )
                return

            if action == "mouse_move":
                dx = int(round(float(payload.get("dx", 0))))
                dy = int(round(float(payload.get("dy", 0))))
                move_mouse(dx, dy)
                return

            if action == "mouse_click":
                button = str(payload.get("button", "left"))
                double = bool(payload.get("double", False))
                click_mouse(button=button, double=double)
                return

            if action == "mouse_button":
                button = str(payload.get("button", "left"))
                state = str(payload.get("state", "up"))
                set_mouse_button(button=button, state=state)
                return

            if action == "mouse_scroll":
                delta = int(round(float(payload.get("delta", 0))))
                scroll_mouse(delta)
                return

            if action == "keyboard_text":
                text = str(payload.get("text", ""))
                if text:
                    type_text(text)
                return

            if action == "keyboard_key":
                key_name = str(payload.get("key", ""))
                if key_name:
                    press_key(key_name)
                return

            if action == "keyboard_shortcut":
                keys = payload.get("keys", [])
                if isinstance(keys, list) and keys:
                    press_shortcut([str(k) for k in keys])
                return

        # --- Clipboard Sync ---
        if action == "clipboard_push":
            is_auto = bool(payload.get("auto", False))
            if not self._is_feature_enabled("clipboard_sync"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "silent": is_auto,
                        "message": "Clipboard Sync is OFF in Settings",
                    },
                )
                return

            text = str(payload.get("text", ""))
            if not text or len(text) > MAX_CLIPBOARD_CHARS:
                return

            if text == self._last_clipboard_text:
                if not is_auto:
                    await self._send_encrypted(
                        websocket,
                        device_id,
                        {
                            "action": "control_ack",
                            "ok": True,
                            "message": "Already synced to PC clipboard",
                        },
                    )
                return

            self._last_clipboard_text = text
            ok, msg = await asyncio.to_thread(set_clipboard_text, text)
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "ok": ok,
                    "message": "Clipboard synced to PC" if (ok and is_auto) else msg,
                },
            )
            return

        if action == "clipboard_pull":
            if not self._is_feature_enabled("clipboard_sync"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Clipboard Sync is OFF in Settings",
                    },
                )
                return

            ok, result = await asyncio.to_thread(get_clipboard_text)
            if ok and result:
                self._last_clipboard_text = result
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "clipboard_data",
                    "ok": ok,
                    "text": result if ok else "",
                    "message": "Synced from PC clipboard" if ok else result,
                },
            )
            return

        if action == "clipboard_image_push":
            is_auto = bool(payload.get("auto", False))
            if not self._is_feature_enabled("clipboard_sync"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "silent": is_auto,
                        "message": "Clipboard Sync is OFF in Settings",
                    },
                )
                return

            img_b64 = str(payload.get("image_b64", ""))
            if not img_b64:
                return
            digest = hashlib.blake2b(img_b64.encode("ascii", errors="ignore"), digest_size=16).hexdigest()
            if digest == self._last_clipboard_img_hash:
                return
            ok, msg = await asyncio.to_thread(set_clipboard_image_b64, img_b64)
            if ok:
                _, new_hash, _ = await asyncio.to_thread(get_clipboard_image_b64)
                self._last_clipboard_img_hash = new_hash or digest
                print(f"[CLIPBOARD IMAGE AUTO] Phone -> PC ({len(img_b64) // 1024} KB)")
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "ok": ok,
                    "message": "Image copied to PC clipboard" if ok else msg,
                },
            )
            return

        if action in ("phone_fs_response", "sms_response", "apps_response"):
            req_id = str(payload.get("req_id", ""))
            fut = self._pending_phone_requests.get(req_id)
            if fut is not None and not fut.done():
                fut.set_result(payload)
            return

        if action == "pc_fs_roots":
            roots = await asyncio.to_thread(self._list_pc_roots)
            await self._send_encrypted(
                websocket,
                device_id,
                {"action": "pc_fs_roots_data", "ok": True, "roots": roots},
            )
            return

        if action == "pc_fs_list":
            req_id = str(payload.get("req_id", ""))
            raw_path = str(payload.get("path", ""))
            listing = await asyncio.to_thread(self._list_pc_directory, raw_path)
            listing["action"] = "pc_fs_list_data"
            listing["req_id"] = req_id
            await self._send_encrypted(websocket, device_id, listing)
            return

        if action == "pc_fs_thumb":
            req_id = str(payload.get("req_id", ""))
            raw_path = str(payload.get("path", ""))
            max_px = int(payload.get("max_px", 220) or 220)
            try:
                img_b64 = await asyncio.to_thread(
                    self._make_pc_thumb_b64, raw_path, max_px
                )
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "pc_fs_thumb_data",
                        "req_id": req_id,
                        "ok": bool(img_b64),
                        "path": raw_path,
                        "image_b64": img_b64,
                    },
                )
            except Exception as exc:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "pc_fs_thumb_data",
                        "req_id": req_id,
                        "ok": False,
                        "path": raw_path,
                        "image_b64": "",
                        "message": str(exc),
                    },
                )
            return

        if action == "pc_fs_download":
            if not self._is_feature_enabled("file_sharing"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "File Sharing is OFF in Settings",
                    },
                )
                return
            paths = payload.get("paths", [])
            if not isinstance(paths, list) or not paths:
                return
            try:
                batch = self.transfer_server.register_outgoing_batch([str(p) for p in paths])
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "incoming_file_batch",
                        "batch_id": batch.batch_id,
                        "total_files": len(batch.files),
                        "total_bytes": batch.total_bytes,
                    },
                )
            except Exception as exc:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "control_ack", "ok": False, "message": str(exc)},
                )
            return

        if action == "macro_run":
            if not self._is_feature_enabled("macro_deck"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Macro Deck is OFF in Settings",
                    },
                )
                return
            macro_type = str(payload.get("macro_type", ""))
            value = str(payload.get("value", ""))
            label = str(payload.get("label", ""))
            ok, msg = await asyncio.to_thread(run_macro_action, macro_type, value, label)
            await self._send_encrypted(
                websocket,
                device_id,
                {"action": "control_ack", "ok": ok, "message": msg},
            )
            return

        # --- Media & Volume Control ---
        if action == "media_control":
            if not self._is_feature_enabled("media_volume_control"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Media & Volume Control is OFF in Settings",
                    },
                )
                return

            cmd = str(payload.get("command", ""))
            ok, msg = await asyncio.to_thread(send_media_command, cmd)
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "ok": ok,
                    "silent": ok,
                    "message": msg,
                },
            )
            return

        # --- Power & Lock Control ---
        if action == "power_control":
            if not self._is_feature_enabled("power_lock_control"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Power & Lock Control is OFF in Settings",
                    },
                )
                return

            cmd = str(payload.get("command", ""))
            ok, msg = await asyncio.to_thread(run_power_command, cmd)
            await self._send_encrypted(
                websocket,
                device_id,
                {"action": "control_ack", "ok": ok, "message": msg},
            )
            return

        # --- Link Handoff (Phone -> PC Browser) ---
        if action == "link_handoff":
            if not self._is_feature_enabled("link_handoff"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Link Handoff is OFF in Settings",
                    },
                )
                return

            raw_url = str(payload.get("url", "")).strip()
            pos_sec = int(payload.get("position_sec", 0) or 0)
            final_url = _extract_and_prepare_url(raw_url, position_sec=pos_sec)
            if not final_url:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "Invalid link for handoff",
                    },
                )
                return

            opened = await asyncio.to_thread(webbrowser.open, final_url, 2)
            print(f"[LINK HANDOFF] Phone -> PC ({'OK' if opened else 'FAIL'}): {final_url}")
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "ok": bool(opened),
                    "message": "Opened link in PC browser" if opened else "Could not open PC browser",
                },
            )
            return

        # --- PC Screen on Phone (Live Desktop Stream + Remote Control) ---
        if action == "pc_screen_start":
            if not self._is_feature_enabled("remote_pc_on_phone"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "pc_screen_status",
                        "active": False,
                        "message": "PC Screen on Phone is OFF in Settings",
                    },
                )
                return

            max_w = int(payload.get("max_width", 1280) or 1280)
            quality = int(payload.get("quality", 60) or 60)
            await self._start_pc_screen_stream(
                websocket, device_id, max_width=max_w, quality=quality
            )
            if (
                self.client_modes.get(device_id) == "local"
                and self._is_feature_enabled("vlc_cinema_mode")
            ):
                await asyncio.to_thread(self.vlc_cinema.poll_vlc_sync)
                vlc_payload = self.vlc_cinema.build_state_payload(local_ip=get_local_ip())
                vlc_payload["pc_locked"] = await asyncio.to_thread(
                    is_windows_workstation_locked
                )
                await self._send_encrypted(websocket, device_id, vlc_payload)
            return

        if action == "pc_screen_stop":
            await self._stop_pc_screen_stream(device_id, notify=True, reason="Stopped")
            return

        if action == "vlc_cinema_control":
            if not self._is_feature_enabled("vlc_cinema_mode"):
                return
            cmd = str(payload.get("cmd", "")).strip().lower()
            if cmd == "attach":
                if self.client_modes.get(device_id) == "local":
                    await asyncio.to_thread(self.vlc_cinema.attach_phone)
            elif cmd == "detach":
                await asyncio.to_thread(self.vlc_cinema.detach_phone)
            elif cmd == "lock_pc":
                self.vlc_cinema.set_keep_awake(True)
                ok, msg = await asyncio.to_thread(run_power_command, "lock_display_off")
                if ok:
                    vlc_payload = self.vlc_cinema.build_state_payload(local_ip=get_local_ip())
                    vlc_payload["pc_locked"] = True
                    await self._push_vlc_cinema_to_local_phones(vlc_payload)
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "control_ack", "ok": ok, "message": msg},
                )
            elif cmd in ("play", "pause", "toggle_pause", "seek", "stop"):
                await asyncio.to_thread(self.vlc_cinema.send_command, cmd, payload.get("val"))
                await asyncio.to_thread(self.vlc_cinema.poll_vlc_sync)
                vlc_payload = self.vlc_cinema.build_state_payload(local_ip=get_local_ip())
                vlc_payload["pc_locked"] = await asyncio.to_thread(
                    is_windows_workstation_locked
                )
                await self._push_vlc_cinema_to_local_phones(vlc_payload)
            return

        if action == "pc_screen_ack":
            st = self._pc_screen_states.get(device_id)
            if st is not None:
                ack_seq = int(payload.get("seq", 0) or 0)
                if ack_seq > st.get("acked_seq", 0):
                    st["acked_seq"] = ack_seq
            return

        if action == "pc_screen_input":
            if not self._is_feature_enabled("remote_pc_on_phone"):
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {
                        "action": "control_ack",
                        "ok": False,
                        "message": "PC Screen on Phone is OFF in Settings",
                    },
                )
                return

            cmd = str(payload.get("cmd", "")).strip()
            if cmd == "move":
                move_mouse_abs(
                    float(payload.get("nx", 0.5)),
                    float(payload.get("ny", 0.5)),
                )
            elif cmd == "tap":
                click_mouse_abs(
                    float(payload.get("nx", 0.5)),
                    float(payload.get("ny", 0.5)),
                    button=str(payload.get("button", "left")),
                    double=bool(payload.get("double", False)),
                )
            elif cmd == "mouse_button":
                set_mouse_button_abs(
                    float(payload.get("nx", 0.5)),
                    float(payload.get("ny", 0.5)),
                    button=str(payload.get("button", "left")),
                    state=str(payload.get("state", "up")),
                )
            elif cmd == "scroll":
                scroll_mouse_at(
                    float(payload.get("nx", 0.5)),
                    float(payload.get("ny", 0.5)),
                    int(round(float(payload.get("delta", 0)))),
                )
            elif cmd == "text":
                text = str(payload.get("text", ""))
                if text:
                    type_text(text)
            elif cmd == "key":
                key_name = str(payload.get("key", ""))
                if key_name:
                    press_key(key_name)
            elif cmd == "shortcut":
                keys = payload.get("keys", [])
                if isinstance(keys, list) and keys:
                    press_shortcut([str(k) for k in keys])
            return

        # --- Quick Document Scan & Snap to PC ---
        if action == "doc_scan_result":
            raw_name = Path(str(payload.get("filename", "scan.png"))).name
            safe_name = "".join(
                c if (c.isalnum() or c in "._- ") else "_" for c in raw_name
            ).strip() or "scan.png"
            data_b64 = str(payload.get("data_b64", ""))
            preview_b64 = str(payload.get("preview_b64", ""))
            copy_clipboard = bool(payload.get("copy_clipboard", True))
            mode = str(payload.get("mode", "scan_image"))

            if not data_b64:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "control_ack", "ok": False, "message": "Empty scan payload"},
                )
                return

            try:
                raw_bytes = base64.b64decode(data_b64)
            except Exception:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "control_ack", "ok": False, "message": "Invalid scan data"},
                )
                return

            dest = self.transfer_server.save_dir / safe_name
            if dest.exists():
                stem, suf = dest.stem, dest.suffix
                for idx in range(1, 500):
                    cand = self.transfer_server.save_dir / f"{stem}_{idx}{suf}"
                    if not cand.exists():
                        dest = cand
                        break

            await asyncio.to_thread(dest.write_bytes, raw_bytes)

            cb_img_b64 = preview_b64 or (data_b64 if not safe_name.lower().endswith(".pdf") else "")
            copied_cb = False
            if copy_clipboard and cb_img_b64:
                cb_ok, _ = await asyncio.to_thread(set_clipboard_image_b64, cb_img_b64)
                copied_cb = bool(cb_ok)
                if copied_cb:
                    _, init_h, _ = await asyncio.to_thread(get_clipboard_image_b64)
                    if init_h:
                        self._last_clipboard_img_hash = init_h

            label = "Photo Snapped" if mode == "snap_photo" else "Document Scanned"
            extra = " + copied to Clipboard" if copied_cb else ""
            self.notifications.show_notification(
                app_name="Document Scanner",
                title=f"{label}: {dest.name}",
                text=f"Saved to All Connect folder{extra}",
                can_reply=False,
            )
            print(f"[DOC SCAN] Saved {dest} ({len(raw_bytes) // 1024} KB)")
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "ok": True,
                    "message": f"Saved {dest.name}{extra}",
                },
            )
            return

        # --- Presentation Remote + Air Pointer ---
        if action == "presentation_cmd":
            cmd = str(payload.get("cmd", "")).strip()
            if cmd == "next":
                await asyncio.to_thread(press_key, "right")
            elif cmd == "prev":
                await asyncio.to_thread(press_key, "left")
            elif cmd == "start":
                await asyncio.to_thread(press_key, "f5")
            elif cmd == "end":
                await asyncio.to_thread(press_key, "esc")
            elif cmd == "black":
                await asyncio.to_thread(press_key, "b")
            elif cmd == "laser_move":
                nx = float(payload.get("nx", 0.5))
                ny = float(payload.get("ny", 0.5))
                if not self._laser_logged_active:
                    self._laser_logged_active = True
                    print(f"[AIR POINTER] Active ({nx:.2f}, {ny:.2f})")
                self.laser_overlay.move_pointer(nx, ny)
            elif cmd == "laser_hide":
                self._laser_logged_active = False
                self.laser_overlay.hide_pointer()
            return

        # --- Virtual Camera Live Frame & Status ---
        if action == "vcam_frame":
            if not self._is_feature_enabled("phone_camera"):
                return
            frame_b64 = str(payload.get("frame_b64", ""))
            sensor_orient = int(payload.get("sensor_orientation", 0) or 0)
            if not frame_b64 or self._vcam_busy:
                return
            self._vcam_busy = True
            try:
                jpg_bytes = base64.b64decode(frame_b64)
                ok_push = await asyncio.to_thread(self.vcam.push_jpeg_frame, jpg_bytes, sensor_orient)
                if ok_push and not self._vcam_first_frame_logged:
                    self._vcam_first_frame_logged = True
                    print("[VCAM] First live frame written to SHM from phone!")
            except Exception:
                pass
            finally:
                self._vcam_busy = False
            return

        if action == "vcam_status":
            active = bool(payload.get("active", False))
            self.phone_state["vcam_active"] = active
            self.vcam.configure(
                lens=payload.get("lens"),
                torch=payload.get("torch") if "torch" in payload else None,
            )
            msg = str(payload.get("message", "")).strip()
            if msg:
                print(f"[VCAM PHONE] active={active} lens={payload.get('lens')} msg={msg}")
            return

        if action == "camera_request_rejected":
            kind = str(payload.get("kind", "vcam")).strip()
            reason = str(payload.get("reason", "Rejected on phone")).strip()
            if kind == "vcam":
                self._vcam_rejected_until_close = True
                self._vcam_phone_streaming = False
                self.phone_state["vcam_active"] = False
                self.vcam.last_error = "Rejected on Phone"
                print(f"[VCAM] Rejected on phone: {reason}")
            else:
                print(f"[DOC SCAN] Rejected on phone: {reason}")

            notif_text = (
                "Phone user rejected opening the camera for Quick Scan / Snap."
                if kind == "doc_scan"
                else "Phone user rejected opening the camera for PC Webcam."
            )
            self.notifications.show_notification(
                app_name="Phone Camera Security",
                title="Camera Request Rejected",
                text=notif_text,
                can_reply=False,
            )
            return

        # --- Zero-Trust Remote Biometric Unlock Key Enrollment ---
        if action == "enroll_unlock_device":
            spki_b64 = str(payload.get("public_key_spki_b64", "")).strip()
            phone_name = str(
                payload.get("device_name", "")
                or self.phone_state.get("phone_name", "Android Phone")
            ).strip()
            ok_enroll, enroll_msg, vault_ready = await asyncio.to_thread(
                self._enroll_unlock_device_sync,
                device_id,
                phone_name,
                spki_b64,
            )
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "enroll_unlock_result",
                    "ok": ok_enroll,
                    "message": enroll_msg,
                    "pc_id": self.security.identity.get("device_name", "PC"),
                    "vault_ready": vault_ready,
                },
            )
            return

        # --- Instant Photo OCR ---
        if action == "ocr_result":
            text = str(payload.get("text", "")).strip()
            if not text:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "control_ack", "ok": False, "message": "No OCR text received"},
                )
                return
            self._last_clipboard_text = text
            ok, msg = await asyncio.to_thread(set_clipboard_text, text)
            if ok:
                preview = text if len(text) <= 100 else text[:97] + "..."
                self.notifications.show_notification(
                    app_name="Instant Photo OCR",
                    title="Scanned Text Copied to Clipboard",
                    text=preview,
                    can_reply=False,
                )
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "ok": ok,
                    "message": "OCR text copied to PC clipboard!" if ok else msg,
                },
            )
            return

        await self._send_encrypted(
            websocket,
            device_id,
            {
                "action": "error",
                "message": f"Unknown command: {action}",
            },
        )

    async def _connection_handler(self, websocket: websockets.ServerConnection) -> None:
        req = getattr(websocket, "request", None)
        req_path = getattr(req, "path", "/") if req is not None else "/"
        if str(req_path).startswith("/transfer"):
            await self.transfer_server.handle_ws_transfer(websocket)
            return
        if str(req_path).startswith("/screen_viewer"):
            await self._handle_screen_viewer(websocket)
            return

        is_global = self._is_global_connection(websocket)
        conn_mode = "global" if is_global else "local"
        mode_tag = "GLOBAL CLOUD" if is_global else "LOCAL WI-FI"

        authed_device_id: str | None = None
        auth_deadline = time.monotonic() + 12.0
        try:
            while True:
                try:
                    if authed_device_id is None:
                        remaining = auth_deadline - time.monotonic()
                        if remaining <= 0:
                            await websocket.close(code=4001, reason="Authentication timeout")
                            return
                        raw_message = await asyncio.wait_for(
                            websocket.recv(),
                            timeout=remaining,
                        )
                    else:
                        raw_message = await websocket.recv()
                except asyncio.TimeoutError:
                    await websocket.close(code=4001, reason="Authentication timeout")
                    return

                try:
                    msg = json.loads(raw_message)
                except json.JSONDecodeError:
                    await websocket.send(json.dumps({"type": "error", "message": "Invalid JSON format"}))
                    continue

                msg_type = msg.get("type")

                if msg_type == "pair_request":
                    phone_id = str(msg.get("device_id", ""))
                    phone_name = str(msg.get("device_name", "Android Phone"))
                    phone_pub = str(msg.get("public_key", ""))
                    token = str(msg.get("token", ""))

                    ok, status_msg = self.security.complete_pairing(
                        phone_id=phone_id,
                        phone_name=phone_name,
                        phone_public_key_b64=phone_pub,
                        submitted_token=token,
                    )
                    if not ok:
                        await websocket.send(
                            json.dumps({"type": "pair_response", "ok": False, "message": status_msg})
                        )
                        continue

                    authed_device_id = phone_id
                    old_ws = self.connected_clients.get(phone_id)
                    if old_ws is not None and old_ws is not websocket:
                        asyncio.create_task(
                            old_ws.close(code=4000, reason="Replaced by newer connection")
                        )
                    self.connected_clients[phone_id] = websocket
                    self.client_modes[phone_id] = conn_mode
                    self._vcam_last_start_ts = 0.0
                    self.last_seen[phone_id] = int(time.time())
                    self.phone_state["phone_name"] = phone_name
                    self.bt_audio.set_paired_phone_bt(name=phone_name)
                    self._cancel_proximity_lock(reset_samples=True)
                    transfer_key = self.transfer_keys.get_or_create_key_b64(phone_id)
                    print(f"[PAIRED via {mode_tag}] {phone_name} ({phone_id}) connected!")

                    welcome_packet = self.security.encrypt_for_device(
                        phone_id,
                        {
                            "action": "welcome",
                            "status": "online",
                            "mode": conn_mode,
                            "pc_id": self.security.identity["device_id"],
                            "pc_name": self.security.identity["device_name"],
                            "pc_bt_mac": self._pc_bt_mac,
                            "pc_bt_name": self._pc_bt_name,
                            "laptop_battery": get_laptop_battery_info(),
                            "toggles": asdict(self.settings.toggles),
                            "transfer_port": self.transfer_port,
                            "transfer_key": transfer_key,
                            "global_ws_url": self.global_tunnel.wss_url,
                            "firebase_db_url": self.firebase_sync.db_url,
                        },
                    )
                    await websocket.send(
                        json.dumps(
                            {
                                "type": "pair_response",
                                "ok": True,
                                "message": "Paired successfully",
                                "packet": welcome_packet,
                            }
                        )
                    )
                    if self._pc_bt_mac or self._pc_bt_name:
                        try:
                            await self._send_encrypted(
                                websocket,
                                phone_id,
                                {
                                    "action": "trigger_bt_connect",
                                    "pc_bt_mac": self._pc_bt_mac,
                                    "pc_bt_name": self._pc_bt_name,
                                },
                            )
                        except Exception:
                            pass
                    asyncio.create_task(self._publish_firebase_endpoints(force=True))
                    continue

                if msg_type == "auth":
                    phone_id = str(msg.get("device_id", ""))
                    packet = msg.get("packet")

                    if not self.security.is_trusted_device(phone_id) or not isinstance(packet, dict):
                        await websocket.send(
                            json.dumps({"type": "auth_response", "ok": False, "message": "Unauthorized device"})
                        )
                        continue

                    try:
                        hello = self.security.decrypt_from_device(phone_id, packet)
                    except (InvalidTag, KeyError, ValueError):
                        await websocket.send(
                            json.dumps({"type": "auth_response", "ok": False, "message": "Encryption verification failed"})
                        )
                        continue

                    now = int(time.time())
                    client_ts = int(hello.get("ts", 0))
                    if hello.get("action") != "hello" or abs(now - client_ts) > 60:
                        await websocket.send(
                            json.dumps({"type": "auth_response", "ok": False, "message": "Expired authentication packet"})
                        )
                        continue

                    authed_device_id = phone_id
                    old_ws = self.connected_clients.get(phone_id)
                    if old_ws is not None and old_ws is not websocket:
                        asyncio.create_task(
                            old_ws.close(code=4000, reason="Replaced by newer connection")
                        )
                    self.connected_clients[phone_id] = websocket
                    self.client_modes[phone_id] = conn_mode
                    self._vcam_last_start_ts = 0.0
                    self.last_seen[phone_id] = now
                    self._cancel_proximity_lock(reset_samples=True)
                    asyncio.create_task(
                        self.bt_audio.try_reconnect_profile(
                            str(self.phone_state.get("phone_name", ""))
                        )
                    )
                    transfer_key = self.transfer_keys.get_or_create_key_b64(phone_id)
                    print(f"[ONLINE via {mode_tag}] Trusted device {phone_id} reconnected!")

                    ack_packet = self.security.encrypt_for_device(
                        phone_id,
                        {
                            "action": "auth_ok",
                            "status": "online",
                            "mode": conn_mode,
                            "pc_name": self.security.identity["device_name"],
                            "pc_bt_mac": self._pc_bt_mac,
                            "pc_bt_name": self._pc_bt_name,
                            "laptop_battery": get_laptop_battery_info(),
                            "toggles": asdict(self.settings.toggles),
                            "transfer_port": self.transfer_port,
                            "transfer_key": transfer_key,
                            "global_ws_url": self.global_tunnel.wss_url,
                            "firebase_db_url": self.firebase_sync.db_url,
                        },
                    )
                    await websocket.send(
                        json.dumps({"type": "auth_response", "ok": True, "packet": ack_packet})
                    )
                    continue

                if msg_type == "encrypted":
                    if not authed_device_id:
                        await websocket.send(
                            json.dumps({"type": "error", "message": "Device not verified"})
                        )
                        continue

                    packet = msg.get("packet")
                    try:
                        payload = self.security.decrypt_from_device(authed_device_id, packet)
                    except (InvalidTag, KeyError, ValueError, TypeError):
                        await websocket.send(
                            json.dumps({"type": "error", "message": "Failed to decrypt payload"})
                        )
                        continue

                    await self._handle_encrypted_action(
                        websocket, authed_device_id, payload, conn_mode
                    )
                    continue

                await websocket.send(json.dumps({"type": "error", "message": "Invalid request type"}))

        except websockets.exceptions.ConnectionClosed:
            pass
        finally:
            if authed_device_id and self.connected_clients.get(authed_device_id) is websocket:
                await self._stop_pc_screen_stream(authed_device_id, notify=False)
                del self.connected_clients[authed_device_id]
                self.client_modes.pop(authed_device_id, None)
                self.phone_state["is_ringing"] = False
                if self.screen_cast_active:
                    self.screen_cast_active = False
                    self.phone_state["screen_cast_active"] = False
                    await self._broadcast_screen_data(
                        json.dumps({"type": "screen_state", "active": False})
                    )
                print(f"[OFFLINE] Device {authed_device_id} disconnected.")
                if not self.connected_clients:
                    self.universal_input.set_active(False)
                    self.laser_overlay.hide_pointer()
                    self._vcam_phone_streaming = False
                    self.phone_state["vcam_active"] = False
                    self.vcam.set_phone_online(False)
                    self.notifications.dismiss_incoming_call()
                    await asyncio.to_thread(self.call_audio.stop)
                    self.phone_state["call_audio_on_pc"] = False
                    self.active_call = self._default_active_call()
                if not any(m == "local" for m in self.client_modes.values()):
                    await asyncio.to_thread(self.vlc_cinema.detach_phone)
                if conn_mode == "local" and not any(
                    m == "local" for m in self.client_modes.values()
                ):
                    self._schedule_proximity_lock("Paired phone disconnected")

    async def start(self, force_open_qr: bool = False) -> None:
        if self.enable_discovery:
            await self.discovery.async_start()

        await self.transfer_server.start()
        await self.usb_bridge.start()
        self._ipc_server = await asyncio.start_server(
            self._handle_ipc_client,
            host="127.0.0.1",
            port=self.ipc_port,
        )

        self.laser_overlay.warmup()
        self.universal_input.start()
        try:
            await asyncio.to_thread(self.vcam.start)
        except Exception as e:
            print(f"[VCAM] Startup note: {e}")
        await self.vlc_cinema.start()
        self._clipboard_task = asyncio.create_task(self._clipboard_watcher_loop())
        self._network_sync_task = asyncio.create_task(self._network_sync_loop())
        self._universal_input_task = asyncio.create_task(self._universal_input_loop())
        self._vcam_task = asyncio.create_task(self._vcam_watcher_loop())
        self._vlc_cinema_task = asyncio.create_task(self._vlc_cinema_watcher_loop())
        self._bt_reconnect_task = asyncio.create_task(self._bt_auto_reconnect_loop())

        try:
            async with websockets.serve(
                self._connection_handler,
                self.host,
                self.port,
                max_size=4 * 1024 * 1024,
                ping_interval=15,
                ping_timeout=15,
            ):
                if self.enable_global_tunnel:
                    await self.global_tunnel.start(
                        wait_timeout=10.0,
                        on_url_ready=self._on_global_url_ready,
                    )
                    self.firebase_sync.set_db_url(self.global_tunnel.firebase_db_url)
                    await self._publish_firebase_endpoints(force=True)

                session = self.generate_pairing_qr()
                print("==========================================")
                print("   All Connect Secure Server is ONLINE!")
                print("==========================================")
                print(f"PC Name         : {session['pc_name']}")
                print(f"Local Control   : ws://{session['ip']}:{session['port']}")
                print(
                    f"Global Cloud    : {self.global_tunnel.wss_url or 'Not active (install cloudflared)'}"
                )
                print("Notifications   : Premium PyQt6 Popup + Direct Reply + Auto OTP")
                print(f"Save Folder     : {self.transfer_server.save_dir}")
                print("Press Ctrl + C to stop.")

                if (
                    force_open_qr or not self._has_paired_devices()
                ) and sys.platform == "win32":
                    try:
                        os.startfile(str(self.last_qr_path))
                    except OSError:
                        pass

                await asyncio.Future()
        finally:
            self._cancel_proximity_lock()
            for task in (
                self._clipboard_task,
                self._network_sync_task,
                self._universal_input_task,
                self._vcam_task,
                self._vlc_cinema_task,
                self._bt_reconnect_task,
            ):
                if task:
                    task.cancel()
                    try:
                        await task
                    except asyncio.CancelledError:
                        pass
            self.universal_input.stop()
            self.laser_overlay.stop()
            self.vcam.stop()
            await self.vlc_cinema.stop()
            if self._ipc_server is not None:
                self._ipc_server.close()
                await self._ipc_server.wait_closed()
            await self.bt_audio.stop()
            await asyncio.to_thread(self.call_audio.stop)
            self.notifications.stop()
            await self.global_tunnel.stop()
            await self.usb_bridge.stop()
            await self.transfer_server.stop()
            if self.enable_discovery:
                await self.discovery.async_stop()


async def run_self_test() -> None:
    test_port = 8775
    test_transfer_port = 8776
    test_ipc_port = 8777
    server = AllConnectServer(
        host="127.0.0.1",
        port=test_port,
        transfer_port=test_transfer_port,
        ipc_port=test_ipc_port,
        enable_discovery=False,
        enable_global_tunnel=False,
    )
    qr_session = server.generate_pairing_qr(host_ip="127.0.0.1")
    print(f"1. QR code saved: {server.last_qr_path}")

    test_phone_id = "phone-self-test-01"
    phone_priv = X25519PrivateKey.generate()
    phone_pub_b64 = b64e(
        phone_priv.public_key().public_bytes(
            encoding=serialization.Encoding.Raw,
            format=serialization.PublicFormat.Raw,
        )
    )
    phone_aes_key = derive_shared_key(
        phone_priv,
        b64d(qr_session["pc_public_key"]),
        b64d(qr_session["token"]),
    )

    async with websockets.serve(
        server._connection_handler, "127.0.0.1", test_port
    ):
        uri = f"ws://127.0.0.1:{test_port}"

        async with websockets.connect(uri) as ws:
            await ws.send(
                json.dumps(
                    {
                        "type": "pair_request",
                        "device_id": test_phone_id,
                        "device_name": "Appu Test Phone",
                        "public_key": phone_pub_b64,
                        "token": qr_session["token"],
                    }
                )
            )
            pair_reply = json.loads(await ws.recv())
            assert pair_reply["ok"] is True, f"Pairing failed: {pair_reply}"
            welcome = decrypt_payload(
                phone_aes_key, pair_reply["packet"], aad_text=test_phone_id
            )
            print(f"2. Pairing OK! Transfer port: {welcome['transfer_port']}")

    server.security.unpair_device(test_phone_id)
    server.transfer_keys.remove_device(test_phone_id)
    print("Secure server self-test 100% PASSED!")


def run_server_main() -> None:
    _setup_silent_logging()
    if "--test" in sys.argv:
        asyncio.run(run_self_test())
    else:
        try:
            asyncio.run(AllConnectServer().start(force_open_qr="--qr" in sys.argv))
        except KeyboardInterrupt:
            print("\nAll Connect server stopped.")
        except OSError as exc:
            print(f"\n[ERROR] Could not start server (already running?): {exc}")


if __name__ == "__main__":
    run_server_main()
