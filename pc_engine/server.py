import asyncio
import base64
from collections import deque
import ctypes
import hashlib
import hmac
import io
import json
import mimetypes
import os
import queue
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from dataclasses import asdict
from pathlib import Path
from typing import Any

import qrcode
import websockets
import websockets.asyncio.server
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

from app_paths import get_data_dir, get_engine_dir, get_programdata_dir, is_frozen
from bt_audio import BluetoothAudioBridge, get_pc_bluetooth_info
from adaptive_ai import AdaptiveAiProfiler, set_process_eco_qos
from plugin_loader import PluginLoader
from call_audio import CallAudioBridge
from companion_panel import CompanionPanelManager
from multi_app import MultiAppManager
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
from discovery import DEFAULT_WS_PORT, DiscoveryService, get_all_local_ips, get_local_ip
from file_transfer import (
    DEFAULT_TRANSFER_PORT,
    FileTransferServer,
    TransferKeyStore,
    get_default_save_dir,
    sanitize_filename,
    unique_destination_path,
)
from firebase_sync import FirebaseSyncManager
from global_tunnel import GlobalTunnelManager, find_cloudflared_executable
from laser_overlay import LaserOverlayManager
from notification_popup import NotificationPopupManager, extract_otp_code
from pc_screen import capture_screen_jpeg
from security import (
    SecurityManager,
    b64d,
    b64e,
    decrypt_payload,
    derive_shared_key,
    effective_client_ip,
    encrypt_payload,
    is_safe_pc_path,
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
        adaptive_profile_path: Path | None = None,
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
        self._hfp_status: dict = {}
        self._phone_call_caps: dict = {"mute_supported": True, "speaker_supported": True}
        self._sync_hashes: dict[str, str] = {"wallpaper": "", "contacts": "", "call_log": ""}
        self._ai_paused_media: bool = False
        self.call_audio = CallAudioBridge()
        self.companion_panel = CompanionPanelManager(ipc_port=ipc_port)
        self.multi_app = MultiAppManager(ipc_port=ipc_port, ws_port=self.port)
        self.adaptive_ai = (
            AdaptiveAiProfiler(profile_path=adaptive_profile_path)
            if adaptive_profile_path is not None
            else AdaptiveAiProfiler()
        )
        threading.Thread(target=self.adaptive_ai.rescan_pc, daemon=True).start()
        try:
            from system_setup import register_user_tel_protocol

            threading.Thread(target=register_user_tel_protocol, daemon=True).start()
        except Exception:
            pass
        try:
            _cached_pc = self.adaptive_ai.get_profile().get("pc") or {}
            self.call_audio.set_oem_audio_stacks(_cached_pc.get("oem_audio_stacks") or [])
            self.call_audio.set_clear_voice_enabled(
                bool(self.adaptive_ai.get_options().get("call_ai_clear_voice", True))
            )
        except Exception:
            pass
        self.plugin_loader = PluginLoader(server=self)
        try:
            import additional_packs

            additional_packs.bind_plugin_loader(self.plugin_loader)
        except Exception:
            pass
        self._master_ai_task: asyncio.Task | None = None
        self._otp_autoclear_task: asyncio.Task | None = None
        self._otp_autoclear_secret: str = ""
        self._last_heartbeat_ts: dict[str, float] = {}
        self.mirror_quality_tier: str = "auto"
        self._mirror_fps_window_start: float = time.monotonic()
        self._mirror_fps_count: int = 0
        self._mirror_bytes_sum: int = 0
        self.mirror_live_fps: float = 0.0
        self.mirror_live_bitrate_mbps: float = 0.0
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
        self._last_incoming_img_digest: str = ""
        self._clipboard_img_suppress_until: float = 0.0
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
        self._call_end_cooldown_until: float = 0.0
        self._call_disconnect_stop_task: asyncio.Task | None = None
        self._active_webcam_ws: websockets.ServerConnection | None = None
        self._active_phone_screen_ws: websockets.ServerConnection | None = None
        self._vcam_busy: bool = False
        self._vcam_rejected_until_close: bool = False
        self._vcam_last_seq: int = -1
        self._vcam_last_start_ts: float = 0.0
        self._vcam_first_frame_logged: bool = False
        self._last_vlc_cinema_sig: tuple | None = None
        self._last_vlc_sync_ts: float = 0.0
        self._last_published_ips: list[str] | None = None
        self.laser_overlay = LaserOverlayManager()
        self.vcam = VCamManager()
        self.vlc_cinema = VlcCinemaManager()
        self.vlc_cinema.set_token_verifier(self.security.verify_scoped_token)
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
            "wallpaper_hash": "",
        }
        self._bt_state_path = BASE_DIR / "bt_paired_state.json"
        self._bt_onboarding_verified: bool = False
        self._load_bt_paired_state()
        self.phone_contacts: list[dict] = []
        self.phone_call_log: list[dict] = []
        self.active_call: dict = self._default_active_call()
        self._call_audio_handshake_until: float = 0.0
        self._bt_reconnect_backoff: float = 20.0
        self.phone_media_state: dict = {
            "has_session": False,
            "is_playing": False,
            "title": "",
            "artist": "",
            "app_name": "",
            "media_volume": 50,
            "ring_volume": 70,
            "alarm_volume": 70,
            "muted": False,
            "ringer_mode": "normal",
            "notification_access": False,
            "dnd_access": False,
        }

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

    def _combined_phone_bt_label(self) -> str:
        p = str(self.phone_state.get("phone_name", "") or "").strip()
        bt = str(self.phone_state.get("phone_bt_name", "") or "").strip()
        if p and bt and bt.lower() not in p.lower():
            return f"{p} {bt}".strip()
        return p or bt

    def _update_phone_media_state(self, raw: dict) -> None:
        if not isinstance(raw, dict):
            return
        for key in (
            "has_session",
            "is_playing",
            "notification_access",
            "dnd_access",
            "muted",
        ):
            if key in raw and raw[key] is not None:
                self.phone_media_state[key] = bool(raw[key])
        for key in ("title", "artist", "app_name", "ringer_mode"):
            if key in raw and raw[key] is not None:
                self.phone_media_state[key] = str(raw[key])
        for key in ("media_volume", "ring_volume", "alarm_volume"):
            if key in raw and raw[key] is not None:
                try:
                    self.phone_media_state[key] = max(0, min(100, int(raw[key])))
                except Exception:
                    pass
        if raw is not None:
            pass

    def is_call_bt_locked(self) -> bool:
        """STRICT Call-Time BT Lock: blocks A2DP/reconnect churn during any active call."""
        return self.active_call.get("state") in ("ringing", "dialing", "active")

    async def _bt_auto_reconnect_loop(self) -> None:
        while True:
            try:
                await asyncio.sleep(self._bt_reconnect_backoff)
                if not self.security.paired_devices or not self.connected_clients:
                    continue
                if self.is_call_bt_locked():
                    continue
                if self.bt_audio.is_active:
                    continue
                if self.phone_state.get("bt_call_audio_ready") or self.phone_state.get("bt_pc_in_range"):
                    self._bt_reconnect_backoff = 30.0
                    continue
                ok = await self.bt_audio.try_reconnect_profile()
                if ok:
                    self._bt_reconnect_backoff = 30.0
                else:
                    self._bt_reconnect_backoff = min(300.0, max(30.0, self._bt_reconnect_backoff * 1.8))
            except asyncio.CancelledError:
                break
            except Exception:
                pass

    def _default_active_call(self) -> dict:
        return {
            "state": "idle",
            "direction": "incoming",
            "phase": "idle",
            "name": "",
            "number": "",
            "ai_tag": "",
            "audio_on_pc": False,
            "muted": False,
            "speaker_on": False,
            "mute_supported": True,
            "speaker_supported": True,
            "output_device": "",
            "input_device": "",
            "started_ts": 0,
            "ignored": False,
        }

    def _get_call_controls_visibility(self, *, is_fullscreen: bool | None = None) -> dict:
        from adaptive_ai import compute_call_controls_visibility

        if is_fullscreen is None:
            try:
                is_fullscreen = bool(is_fullscreen_app_active())
            except Exception:
                is_fullscreen = False
        return compute_call_controls_visibility(
            hfp_status=self._hfp_status,
            call_state=str(self.active_call.get("state", "idle")),
            phone_call_caps=self._phone_call_caps,
            is_fullscreen=bool(is_fullscreen),
        )

    def _is_low_power_background_mode(self) -> bool:
        try:
            batt = int(self.phone_state.get("battery_percent", 100) or 100)
            charging = bool(self.phone_state.get("is_charging", True))
            if 0 < batt < 20 and not charging:
                return True
        except Exception:
            pass
        try:
            if is_windows_workstation_locked():
                return True
        except Exception:
            pass
        return False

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

    def _collect_unlock_sync_meta(self, enabled: bool | None = None) -> dict:
        fb_url = (
            getattr(self.global_tunnel, "firebase_db_url", "")
            or getattr(self.firebase_sync, "db_url", "")
        )
        return {
            "remote_pc_unlock": (
                self._is_feature_enabled("remote_pc_unlock")
                if enabled is None
                else bool(enabled)
            ),
            "pc_id": self.security.get_pc_id(),
            "firebase_db_url": fb_url,
            "cloudflared_exe": find_cloudflared_executable(get_engine_dir()) or "",
            "hmac_devices": self.security.export_hmac_devices(),
        }

    def _write_unlock_sync_meta_file(self, enabled: bool | None = None) -> Path:
        meta_path = BASE_DIR / f"unlock_sync_meta_{secrets.token_hex(4)}.json"
        meta_path.write_text(
            json.dumps(self._collect_unlock_sync_meta(enabled), indent=2),
            encoding="utf-8",
        )
        return meta_path

    def _sync_unlock_metadata_if_admin(self, enabled: bool | None = None) -> bool:
        try:
            is_admin = bool(ctypes.windll.shell32.IsUserAnAdmin())
        except Exception:
            is_admin = False
        if not is_admin:
            return False
        try:
            from setup_unlock_admin import save_config, sync_hmac_devices

            meta = self._collect_unlock_sync_meta(enabled)
            save_config(
                bool(meta["remote_pc_unlock"]),
                pc_id=str(meta["pc_id"]) or None,
                firebase_db_url=str(meta["firebase_db_url"]) or None,
                cloudflared_exe=str(meta["cloudflared_exe"]) or None,
            )
            if meta["hmac_devices"]:
                sync_hmac_devices(meta["hmac_devices"])
            return True
        except Exception:
            return False

    def _read_public_unlock_meta(self) -> dict:
        meta_file = get_programdata_dir() / "unlock_meta.json"
        try:
            if meta_file.is_file():
                data = json.loads(meta_file.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    return data
        except Exception:
            pass
        return {}

    def _has_unlock_vault(self) -> bool:
        vault_bin = get_programdata_dir() / "unlock" / "unlock_vault.bin"
        try:
            if vault_bin.is_file():
                return True
        except OSError:
            pass
        meta = self._read_public_unlock_meta()
        return bool(meta.get("credentials_saved", False))

    def _sync_unlock_after_pairing(self) -> None:
        if self._sync_unlock_metadata_if_admin():
            return
        if self._has_unlock_vault() and not self._is_unlock_hmac_synced():
            try:
                meta_file = self._write_unlock_sync_meta_file()
                launched = self._run_elevated_setup(f'--sync-meta "{meta_file}"')
                if not launched:
                    meta_file.unlink(missing_ok=True)
            except Exception:
                pass

    def _is_unlock_hmac_synced(self) -> bool:
        hmac_devs = self.security.export_hmac_devices()
        if not hmac_devs:
            return False
        expected_pc_id = self.security.get_pc_id()
        expected_fb = (
            getattr(self.global_tunnel, "firebase_db_url", "")
            or getattr(self.firebase_sync, "db_url", "")
        ).strip()
        unlock_dir = get_programdata_dir() / "unlock"
        cfg_file = unlock_dir / "unlock_config.json"
        hmac_file = unlock_dir / "unlock_hmac_devices.json"
        try:
            if cfg_file.is_file() and hmac_file.is_file():
                cfg_j = json.loads(cfg_file.read_text(encoding="utf-8"))
                if not isinstance(cfg_j, dict):
                    return False
                if expected_pc_id and str(cfg_j.get("pc_id", "")).strip() != expected_pc_id:
                    return False
                if expected_fb and not str(cfg_j.get("firebase_db_url", "")).strip():
                    return False

                raw_h = json.loads(hmac_file.read_text(encoding="utf-8"))
                if not isinstance(raw_h, dict):
                    return False
                synced_map = (
                    raw_h["devices"] if isinstance(raw_h.get("devices"), dict) else raw_h
                )
                for dev_id, info in hmac_devs.items():
                    entry = synced_map.get(dev_id)
                    if not isinstance(entry, dict):
                        return False
                    if str(entry.get("shared_key", "")) != str(info.get("shared_key", "")):
                        return False
                return True
        except PermissionError:
            pass
        except Exception:
            pass

        meta = self._read_public_unlock_meta()
        if not meta:
            return False
        if expected_pc_id and str(meta.get("pc_id", "")).strip() != expected_pc_id:
            return False
        if expected_fb and not bool(meta.get("firebase_db_url_set", False)):
            return False
        synced_ids = set(str(x) for x in (meta.get("synced_device_ids") or []))
        return all(str(dev_id) in synced_ids for dev_id in hmac_devs.keys())

    def _get_unlock_status_summary(self) -> dict:
        vault_ready = self._has_unlock_vault()
        try:
            staged = (BASE_DIR / "unlock_enrollment_staging.json").exists()
        except OSError:
            staged = False
        return {
            "enabled": self._is_feature_enabled("remote_pc_unlock"),
            "vault_ready": vault_ready,
            "staged": staged,
            "hmac_synced": self._is_unlock_hmac_synced(),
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
        if self._sync_unlock_metadata_if_admin(enabled=enabled):
            return
        try:
            meta_file = self._write_unlock_sync_meta_file(enabled=enabled)
            launched = self._run_elevated_setup(
                f'--set-enabled {flag} --sync-meta "{meta_file}"'
            )
            if not launched:
                meta_file.unlink(missing_ok=True)
        except Exception:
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

        hmac_devs = self.security.export_hmac_devices()
        dev_shared_key = (hmac_devs.get(device_id) or {}).get("shared_key", "")
        fb_url = (
            getattr(self.global_tunnel, "firebase_db_url", "")
            or getattr(self.firebase_sync, "db_url", "")
        )
        cf_exe = find_cloudflared_executable(get_engine_dir()) or ""
        pc_id = self.security.get_pc_id()

        staging_path = BASE_DIR / "unlock_enrollment_staging.json"
        staging_path.write_text(
            json.dumps(
                {
                    "device_id": device_id,
                    "device_name": phone_name,
                    "public_key_spki_b64": spki_b64,
                    "shared_key_b64": dev_shared_key,
                    "pc_id": pc_id,
                    "firebase_db_url": fb_url,
                    "cloudflared_exe": cf_exe,
                    "hmac_devices": hmac_devs,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

        vault_ready = self._has_unlock_vault()

        try:
            is_admin = bool(ctypes.windll.shell32.IsUserAnAdmin())
        except Exception:
            is_admin = False

        if is_admin:
            from setup_unlock_admin import apply_device_enrollment, save_config, sync_hmac_devices
            apply_device_enrollment(
                device_id,
                phone_name,
                spki_b64,
                shared_key_b64=dev_shared_key,
            )
            if hmac_devs:
                sync_hmac_devices(hmac_devs)
            if self._is_feature_enabled("remote_pc_unlock"):
                save_config(
                    True,
                    pc_id=pc_id,
                    firebase_db_url=fb_url,
                    cloudflared_exe=cf_exe,
                )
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
        session["local_ips"] = get_all_local_ips() or ([ip_to_use] if ip_to_use else [])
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
        dead: list[str] = []
        for dev_id, ws in list(self.connected_clients.items()):
            try:
                await self._send_encrypted(ws, dev_id, payload)
                sent = True
            except websockets.exceptions.ConnectionClosed:
                dead.append(dev_id)
            except Exception:
                dead.append(dev_id)
        for dev_id in dead:
            self.connected_clients.pop(dev_id, None)
            self.client_modes.pop(dev_id, None)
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
        temp_raw = self.phone_state.get("battery_temp_c")
        temp_c = float(temp_raw) if temp_raw not in (None, "", 0) else None
        phone_name = str(self.phone_state.get("phone_name", "Phone")) or "Phone"
        if pct <= 0:
            return
        alerts = self.adaptive_ai.evaluate_phone_battery(
            pct,
            charging,
            temp_c=temp_c,
            phone_name=phone_name,
        )
        for alert in alerts:
            suppress, _ = self.adaptive_ai.should_suppress_popup(is_call=False, is_otp=False)
            if suppress:
                self.adaptive_ai.queue_digest_notification("Battery Alert", alert["title"], alert["body"])
            else:
                self.notifications.show_notification(
                    app_name="Battery Alert",
                    title=alert["title"],
                    text=alert["body"],
                    can_reply=False,
                )

    def _schedule_secret_clipboard_autoclear(self, secret_text: str, delay_sec: int = 60) -> None:
        if not self.adaptive_ai.get_options().get("otp_auto_clear_60s", True):
            return
        if not secret_text:
            return
        self._otp_autoclear_secret = secret_text
        if self._otp_autoclear_task is not None and not self._otp_autoclear_task.done():
            self._otp_autoclear_task.cancel()

        async def _clear_worker() -> None:
            try:
                await asyncio.sleep(max(1, int(delay_sec)))
                ok, current = await asyncio.to_thread(get_clipboard_text)
                if ok and current and current.strip() == secret_text.strip():
                    await asyncio.to_thread(set_clipboard_text, "")
                    self._last_clipboard_text = ""
                    self.adaptive_ai.log_decision(
                        "privacy",
                        f"OTP / secret detected → Clipboard auto-cleared after {delay_sec}s",
                    )
            except asyncio.CancelledError:
                pass
            except Exception:
                pass

        self._otp_autoclear_task = asyncio.create_task(_clear_worker())

    def can_open_companion_panel(self) -> tuple[bool, str]:
        """Strictly blocks Companion Side Panel when toggled OFF OR during Auto Game Mode / VLC Hibernate / Battery Standby."""
        if not self._is_feature_enabled("companion_side_panel"):
            return False, "Companion Side Panel is OFF (click the Phone logo to enable)"
        if self.adaptive_ai.laptop_battery_standby:
            return False, "Paused while laptop is in 20% Battery Standby (auto-resumes at 21%)"
        if self.adaptive_ai.vlc_fullscreen_hibernate:
            return False, "Paused while VLC Full-Screen Peak Hibernation is active"
        if self.adaptive_ai.game_mode_active:
            return False, "Blocked while Auto Game Mode is active"
        return True, ""

    async def _enter_laptop_battery_standby(self, pct: int) -> None:
        msg = f"Laptop battery hit {pct}% — All Connect paused (auto-resumes at 21%)"
        if self.connected_clients:
            try:
                await self._forward_to_phone(
                    {
                        "action": "laptop_battery_standby",
                        "active": True,
                        "battery_percent": pct,
                        "message": msg,
                    }
                )
                await asyncio.sleep(0.25)
            except Exception:
                pass
        try:
            self.screen_cast_active = False
            self._vcam_phone_streaming = False
            self.phone_state["vcam_active"] = False
            if self.universal_input.is_active:
                self.universal_input.stop()
            if self.companion_panel.is_open():
                self.companion_panel.hide()
        except Exception:
            pass
        # Close active phone WebSockets cleanly so CPU/network drain drops near 0%
        for dev_id, ws in list(self.connected_clients.items()):
            try:
                await ws.close(code=4005, reason="Laptop battery standby")
            except Exception:
                pass
            self.connected_clients.pop(dev_id, None)
        if self.enable_global_tunnel:
            try:
                await self.global_tunnel.stop()
            except Exception:
                pass
        try:
            import gc as _gc

            _gc.collect()
            set_process_eco_qos(True)
        except Exception:
            pass

    async def _exit_laptop_battery_standby(self) -> None:
        try:
            set_process_eco_qos(False)
        except Exception:
            pass
        if self.enable_global_tunnel:
            try:
                await self.global_tunnel.start(
                    wait_timeout=10.0,
                    on_url_ready=self._on_global_url_ready,
                )
                await self._publish_firebase_endpoints(force=True)
            except Exception:
                pass

    async def _master_ai_loop(self) -> None:
        """Silent <0.5% CPU background Master AI loop (VLC hibernate, 20%/21% standby, modes, battery, digest, watchdog)."""
        no_client_since: float | None = None
        last_full_tick_ts = 0.0
        while True:
            try:
                now_mono = time.monotonic()
                pc_vis = self.adaptive_ai.get_pc_feature_visibility()
                has_batt = bool(pc_vis.get("laptop_battery_standby_20", pc_vis.get("laptop_battery_alerts", True)))

                # 1. Laptop 20% Battery Auto-Standby / exact 21% Auto-Resume hysteresis
                if has_batt:
                    bat_info = await asyncio.to_thread(get_laptop_battery_info)
                    lp_pct = bat_info.get("battery_percent")
                    lp_chg = bool(bat_info.get("is_charging", False))
                    st_action, st_pct = self.adaptive_ai.evaluate_laptop_battery_standby(
                        has_battery=has_batt,
                        battery_percent=lp_pct,
                        is_charging=lp_chg,
                        now_mono=now_mono,
                    )
                    if st_action == "enter":
                        await self._enter_laptop_battery_standby(st_pct)
                        await asyncio.sleep(15.0)
                        continue
                    elif st_action == "exit":
                        await self._exit_laptop_battery_standby()
                else:
                    bat_info = {}
                    lp_pct = None
                    lp_chg = True

                # While in 20% Battery Standby, keep ONLY ultra-light 15s battery watcher
                if self.adaptive_ai.laptop_battery_standby:
                    await asyncio.sleep(15.0)
                    continue

                # 2. VLC Full-Screen Peak Hibernation (1.5s debounce enter, immediate exit)
                cinema_attached = bool(self.vlc_cinema.state == "playing" and getattr(self.vlc_cinema, "client_attached", False))
                vlc_changed, vlc_hib = await asyncio.to_thread(
                    lambda: self.adaptive_ai.evaluate_vlc_fullscreen_hibernate(
                        vlc_cinema_attached=cinema_attached,
                        now_mono=now_mono,
                    )
                )
                if vlc_changed:
                    if vlc_hib and self.companion_panel.is_open():
                        self.companion_panel.hide()
                    if self.connected_clients:
                        await self._forward_to_phone(
                            {
                                "action": "ai_mode_sync",
                                "vlc_fullscreen_hibernate": vlc_hib,
                            }
                        )
                if vlc_hib:
                    # Keep ONLY lightweight 2s foreground-window exit probe while hibernating
                    await asyncio.sleep(2.0)
                    continue

                # 3. Idle / Battery EcoQoS throttling (restores immediately when active stream runs)
                active_stream = bool(
                    self.screen_cast_active
                    or self._vcam_phone_streaming
                    or self.vlc_cinema.state == "playing"
                    or self.active_call.get("state") in ("ringing", "active")
                    or getattr(self.transfer_server, "is_transferring", False)
                )
                if self.connected_clients:
                    no_client_since = None
                elif no_client_since is None:
                    no_client_since = now_mono
                idle_long = no_client_since is not None and (now_mono - no_client_since) >= 60.0
                if active_stream:
                    set_process_eco_qos(False)
                elif (has_batt and not lp_chg) or idle_long:
                    set_process_eco_qos(True)
                else:
                    set_process_eco_qos(False)

                # Run full heavy AI tick every 10-15s (or 25s on battery/idle) while keeping VLC probe at 2s
                eff = self.adaptive_ai.get_performance_state().get("effective_mode", "balanced")
                full_interval = 25.0 if ((has_batt and not lp_chg) or idle_long) else (15.0 if eff == "quiet" else 10.0)
                if (now_mono - last_full_tick_ts) < full_interval:
                    await asyncio.sleep(2.0)
                    continue
                last_full_tick_ts = now_mono

                wl = "vlc_cinema" if self.vlc_cinema.state == "playing" else "normal"
                await asyncio.to_thread(self.adaptive_ai.update_runtime_metrics, wl)
                try:
                    _pc_info = self.adaptive_ai.get_profile().get("pc") or {}
                    self.call_audio.set_oem_audio_stacks(_pc_info.get("oem_audio_stacks") or [])
                except Exception:
                    pass
                if len(self._last_heartbeat_ts) > 64:
                    active_ids = set(self.connected_clients.keys())
                    self._last_heartbeat_ts = {
                        k: v for k, v in self._last_heartbeat_ts.items() if k in active_ids
                    }
                if self.adaptive_ai.game_mode_active and self.companion_panel.is_open():
                    self.companion_panel.hide()

                # Laptop -> Phone exact battery health alerts (20% drain; 70/80/90/100% charge)
                # Auto-skipped on Desktop PCs without an internal battery!
                if pc_vis.get("laptop_battery_alerts", True):
                    new_pwr_prof = self.adaptive_ai.apply_power_state_check(lp_chg)
                    if new_pwr_prof is not None and self.mirror_quality_tier == "auto" and self.connected_clients:
                        await self._forward_to_phone(
                            {
                                "action": "phone_control",
                                "command": "set_mirror_quality",
                                "tier": str(new_pwr_prof.get("tier", "auto")),
                            }
                        )
                    if self._is_feature_enabled("battery_alerts"):
                        if lp_pct is not None and int(lp_pct) > 0:
                            pc_name = str(self.security.identity.get("device_name", "Laptop") or "Laptop")
                            alerts = self.adaptive_ai.evaluate_laptop_battery(
                                int(lp_pct), lp_chg, pc_name=pc_name
                            )
                            for alert in alerts:
                                if self.connected_clients:
                                    await self._forward_to_phone(
                                        {
                                            "action": "laptop_battery_alert",
                                            "threshold": alert["threshold"],
                                            "percent": alert["percent"],
                                            "is_charging": alert["is_charging"],
                                            "title": alert["title"],
                                            "body": alert["body"],
                                        }
                                    )

                # Deliver consolidated Missed-While-Away Smart Digest when focus mode ends
                digest = self.adaptive_ai.pop_ready_digest()
                if digest is not None:
                    self.notifications.show_notification(
                        app_name="All Connect Digest",
                        title=f"While You Were Focused ({digest['count']})",
                        text=digest["summary"],
                        can_reply=False,
                    )
                for mc in self.adaptive_ai.pop_ready_missed_calls():
                    self.notifications.show_notification(
                        app_name="Missed Call",
                        title=f"Call Back {mc['name']}",
                        text=f"Missed call from {mc['number'] or mc['name']} while focused.",
                        can_reply=False,
                    )

                # Silent Self-Healing Watchdog check for core workers
                for task_name, task_obj in (
                    ("clipboard_watcher", self._clipboard_task),
                    ("network_sync", self._network_sync_task),
                ):
                    if task_obj is not None and task_obj.done() and not task_obj.cancelled():
                        self.adaptive_ai.record_watchdog_event(task_name, "restarting stalled task")
                        if task_name == "clipboard_watcher":
                            self._clipboard_task = asyncio.create_task(self._clipboard_watcher_loop())
                        elif task_name == "network_sync":
                            self._network_sync_task = asyncio.create_task(self._network_sync_loop())

                self.adaptive_ai.ml.save()
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            await asyncio.sleep(2.0)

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
            await asyncio.sleep(0.012 if self.universal_input.is_active else 0.08)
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
                if cmd == "shortcut_companion_panel":
                    from companion_panel import is_foreground_fullscreen
                    allowed, _ = self.can_open_companion_panel()
                    if allowed and not is_foreground_fullscreen():
                        self.companion_panel.toggle()
                    continue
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
                adaptive_delay = 0.12 if is_global else 0.06
                last_rtt_ms = float(state.get("last_send_ms", 0.0))
                if is_global and last_rtt_ms > 120.0:
                    target_w = min(target_w, 720)
                    target_q = min(target_q, 42)
                    adaptive_delay = 0.18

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
                    send_t0 = time.monotonic()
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
                    state["last_send_ms"] = (time.monotonic() - send_t0) * 1000.0

                min_interval = adaptive_delay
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
        local_ips = await asyncio.to_thread(get_all_local_ips)
        local_ip = local_ips[0] if local_ips else await asyncio.to_thread(get_local_ip)
        raw_global_url = str(self.global_tunnel.wss_url or "").strip()
        # Never overwrite Firebase global_url with "" during transient tunnel restarts.
        global_url = raw_global_url or str(self._last_published_global or "").strip()
        pc_locked = await asyncio.to_thread(is_windows_workstation_locked)
        prev_ips = getattr(self, "_last_published_ips", None)
        prev_locked = getattr(self, "_last_published_locked", None)
        ip_changed = prev_ips is not None and local_ips != prev_ips
        locked_changed = prev_locked is not None and pc_locked != prev_locked
        # Catch Wi-Fi off -> on toggles even when the same DHCP IP returns.
        had_no_ip = prev_ips is not None and not prev_ips and bool(local_ips)
        if ip_changed or had_no_ip:
            self.global_tunnel.notify_network_change()
        if (
            not force
            and not ip_changed
            and not locked_changed
            and local_ip == self._last_published_ip
            and global_url == self._last_published_global
        ):
            return

        pc_id = str(self.security.identity.get("device_id", ""))
        pc_name = str(self.security.identity.get("device_name", socket.gethostname()))
        ok_gw = await self.firebase_sync.publish_gateway_metadata(
            pc_id=pc_id,
            pc_name=pc_name,
            local_ips=local_ips,
            port=self.port,
            global_ws_url=global_url,
            pc_locked=pc_locked,
        )

        device_ids = self._get_all_paired_device_ids()
        count = 0
        if device_ids:
            count = await self.firebase_sync.publish_for_devices(
                pc_id=pc_id,
                device_ids=device_ids,
                encrypt_fn=self.security.encrypt_for_device,
                local_ip=local_ip,
                local_port=self.port,
                global_ws_url=global_url,
            )
        if count > 0 or ok_gw:
            self._last_published_ip = local_ip
            self._last_published_ips = list(local_ips)
            self._last_published_global = global_url
            self._last_published_locked = pc_locked

    async def _network_sync_loop(self) -> None:
        while True:
            hib = self.adaptive_ai.vlc_fullscreen_hibernate or self.adaptive_ai.laptop_battery_standby
            await asyncio.sleep(15.0 if hib else (10.0 if not self.connected_clients else 5.0))
            if hib:
                continue
            try:
                await self._publish_firebase_endpoints(force=False)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass

    async def _vcam_watcher_loop(self) -> None:
        """Polls Global\\AllConnectVCamMem stream_active and auto-toggles phone camera."""
        while True:
            await asyncio.sleep(0.05 if self._vcam_phone_streaming else 0.25)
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
                    elif (now - self._vcam_last_start_ts) >= 30.0:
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

    async def _push_vlc_cinema_to_phones(self, payload: dict) -> None:
        for dev_id, ws in list(self.connected_clients.items()):
            try:
                await self._send_encrypted(ws, dev_id, payload)
            except Exception:
                pass

    async def _vlc_cinema_watcher_loop(self) -> None:
        """Polls VLC HTTP API when any phone is connected and pushes LAN/Cloud updates."""
        last_needs_restart_logged = False
        while True:
            await asyncio.sleep(0.5)
            try:
                has_clients = bool(self.connected_clients)
                enabled = self._is_feature_enabled("vlc_cinema_mode")
                pc_locked = await asyncio.to_thread(is_windows_workstation_locked)
                if not has_clients or not enabled:
                    await asyncio.to_thread(self.vlc_cinema.detach_phone)
                    if self._last_vlc_cinema_sig is not None and (
                        self._last_vlc_cinema_sig[0] or self._last_vlc_cinema_sig[-1] != pc_locked
                    ):
                        self._last_vlc_cinema_sig = (False, "stopped", "", "", (), 0, False, pc_locked)
                        if has_clients:
                            await self._push_vlc_cinema_to_phones(
                                {
                                    "action": "vlc_cinema_state",
                                    "active": False,
                                    "state": "stopped",
                                    "pc_locked": pc_locked,
                                }
                            )
                    continue

                if not self.vlc_cinema.state in ("playing", "paused"):
                    await asyncio.sleep(1.0)
                await asyncio.to_thread(self.vlc_cinema.poll_vlc_sync)
                if self.vlc_cinema.needs_vlc_restart and not last_needs_restart_logged:
                    last_needs_restart_logged = True
                    print("[VLC CINEMA] vlcrc updated — restart VLC once to enable HTTP 4K streaming.")
                elif not self.vlc_cinema.needs_vlc_restart:
                    last_needs_restart_logged = False

                payload = self.vlc_cinema.build_state_payload(
                    local_ip=get_local_ip(),
                    global_ws_url=getattr(self.global_tunnel, "wss_url", ""),
                )
                payload["pc_locked"] = pc_locked
                sig = (
                    bool(payload.get("active", False)),
                    str(payload.get("state", "stopped")),
                    str(payload.get("stream_url", "")),
                    str(payload.get("cloud_stream_url", "")),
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
                    await self._push_vlc_cinema_to_phones(payload)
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
                hist = self.notifications.get_history()
                for entry in hist:
                    self.adaptive_ai.ml.notif_importance.record_feedback(
                        str(entry.get("app_name", "")),
                        str(entry.get("title", "")),
                        str(entry.get("text", "")),
                        "noise",
                    )
                self.adaptive_ai.ml.save()
                if self.connected_clients:
                    for entry in hist:
                        nk = str(entry.get("notif_key") or "").strip()
                        if nk:
                            await self._forward_to_phone(
                                {"action": "notification_dismiss", "notif_key": nk}
                            )
                self.notifications.clear_history()
                resp = {"ok": True}
            elif action == "dismiss_notification":
                notif_key = str(req.get("notif_key", "")).strip()
                item_id = str(req.get("id", "")).strip()
                for entry in self.notifications.get_history():
                    if (notif_key and str(entry.get("notif_key", "")) == notif_key) or (
                        item_id and str(entry.get("id", "")) == item_id
                    ):
                        self.adaptive_ai.ml.notif_importance.record_feedback(
                            str(entry.get("app_name", "")),
                            str(entry.get("title", "")),
                            str(entry.get("text", "")),
                            "noise",
                        )
                        self.adaptive_ai.ml.save()
                        break
                self.notifications.remove_by_notif_key(notif_key, item_id=item_id)
                sent = False
                if notif_key and self.connected_clients:
                    sent = await self._forward_to_phone(
                        {
                            "action": "notification_dismiss",
                            "notif_key": notif_key,
                        }
                    )
                resp = {"ok": True, "synced_to_phone": sent}
            elif action == "get_adaptive_profile":
                resp = {"ok": True, "profile": self.adaptive_ai.get_profile()}
            elif action == "rescan_adaptive_profile":
                prof = await asyncio.to_thread(self.adaptive_ai.rescan_pc)
                resp = {"ok": True, "profile": prof}
            elif action == "get_adaptive_ai_details":
                resp = {"ok": True, **self.adaptive_ai.get_details()}
            elif action == "set_performance_mode":
                auto_arg = req.get("auto") if "auto" in req else None
                mode_arg = str(req.get("mode", "")).strip() if "mode" in req else None
                perf = self.adaptive_ai.set_performance_mode(
                    auto=None if auto_arg is None else bool(auto_arg),
                    mode=mode_arg or None,
                )
                if self.connected_clients:
                    await self._forward_to_phone(
                        {"action": "adaptive_ai_sync", "adaptive_ai": self.adaptive_ai.get_sync_summary()}
                    )
                resp = {"ok": True, "performance": perf, "profile": self.adaptive_ai.get_profile()}
            elif action == "set_adaptive_ai_option":
                opt_name = str(req.get("option", "")).strip()
                opt_val = bool(req.get("enabled", False))
                ok_opt, opts = self.adaptive_ai.set_option(opt_name, opt_val)
                if opt_name == "call_ai_clear_voice":
                    self.call_audio.set_clear_voice_enabled(opt_val)
                resp = {"ok": ok_opt, "options": opts}
            elif action == "record_notification_feedback":
                self.adaptive_ai.ml.notif_importance.record_feedback(
                    str(req.get("app", "")),
                    str(req.get("sender", "")),
                    str(req.get("text", "")),
                    str(req.get("label", "noise")),
                )
                self.adaptive_ai.ml.save(force=True)
                resp = {"ok": True, "summary": self.adaptive_ai.ml.notif_importance.summary()}
            elif action == "run_storage_cleanup":
                res_cl = await asyncio.to_thread(
                    self.adaptive_ai.run_storage_cache_cleanup,
                    dry_run=bool(req.get("dry_run", False)),
                    force=True,
                )
                resp = {"ok": True, **res_cl}
            elif action == "open_smart_suggestion":
                target = str(req.get("target", "") or "").strip()
                opened = False
                if target.startswith(("http://", "https://")):
                    import webbrowser
                    opened = bool(webbrowser.open(target))
                elif target and Path(target).is_file():
                    os.startfile(target)
                    opened = True
                resp = {"ok": opened, "message": f"Opened {target}" if opened else "Nothing to open"}
            elif action == "clear_ai_timeline":
                self.adaptive_ai.clear_timeline()
                resp = {"ok": True, "timeline": []}
            elif action == "toggle_companion_panel":
                allowed, deny_msg = self.can_open_companion_panel()
                if not allowed:
                    resp = {"ok": False, "message": deny_msg}
                else:
                    opened_now = self.companion_panel.toggle()
                    resp = {"ok": True, "companion_panel_open": bool(opened_now)}
            elif action == "set_mirror_quality":
                tier = str(req.get("tier", "auto") or "auto").strip().lower()
                if tier not in ("auto", "4k", "2k", "1080p", "720p"):
                    tier = "auto"
                self.mirror_quality_tier = tier
                sent = False
                if self.connected_clients:
                    sent = await self._forward_to_phone(
                        {"action": "phone_control", "command": "set_mirror_quality", "tier": tier}
                    )
                resp = {"ok": True, "tier": tier, "sent": sent}
            elif action == "open_virtual_phone":
                if not self._is_feature_enabled("remote_phone_on_pc"):
                    resp = {"ok": False, "message": "Phone Screen on PC is OFF in Settings"}
                else:
                    if self.connected_clients and not self.screen_cast_active:
                        await self._forward_to_phone(
                            {"action": "phone_control", "command": "start_screen_cast"}
                        )
                    self.multi_app.show_window(
                        app_name=str(self.phone_state.get("phone_name") or "Phone"),
                        mode_label="Virtual Phone",
                        quality_tier=self.mirror_quality_tier,
                    )
                    resp = {"ok": True, "message": "Frameless Virtual Phone opened"}
            elif action == "send_clipboard_to_phone":
                if not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                elif not self._is_feature_enabled("clipboard_sync"):
                    resp = {"ok": False, "message": "Clipboard Sync is OFF in Settings"}
                else:
                    cb_ok, cb_text = await asyncio.to_thread(get_clipboard_text)
                    if cb_ok and cb_text:
                        self._last_clipboard_text = cb_text
                        sent = await self._forward_to_phone(
                            {"action": "clipboard_sync_update", "text": cb_text}
                        )
                        resp = {
                            "ok": sent,
                            "message": "Clipboard text sent to phone" if sent else "Could not reach phone",
                        }
                    else:
                        img_ok, img_hash, img_b64 = await asyncio.to_thread(get_clipboard_image_b64)
                        if img_ok and img_b64:
                            self._last_clipboard_img_hash = img_hash
                            sent = await self._forward_to_phone(
                                {"action": "clipboard_image_update", "image_b64": img_b64, "digest": img_hash}
                            )
                            resp = {
                                "ok": sent,
                                "message": "Clipboard image sent to phone" if sent else "Could not reach phone",
                            }
                        else:
                            resp = {"ok": False, "message": "PC clipboard is empty"}
            elif action == "phone_screen_input":
                if not self._is_feature_enabled("remote_phone_on_pc"):
                    resp = {"ok": False, "message": "Phone Screen on PC is OFF in Settings"}
                elif not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline"}
                else:
                    fwd_payload: dict[str, Any] = {"action": "phone_screen_input"}
                    for k in ("cmd", "x", "y", "x1", "y1", "x2", "y2", "ms", "key", "text"):
                        if k in req:
                            fwd_payload[k] = req[k]
                    sent = await self._forward_to_phone(fwd_payload)
                    resp = {"ok": sent}
            elif action == "multi_app_status":
                adb_st = await asyncio.to_thread(self.multi_app.get_adb_status)
                resp = {
                    "ok": True,
                    "multi_app_pack_installed": self.multi_app.is_pack_installed(),
                    "active_windows_count": self.multi_app.get_active_windows_count(),
                    **adb_st,
                }
            elif action == "multi_app_adb_pair":
                resp = await asyncio.to_thread(
                    self.multi_app.adb_pair_and_connect,
                    str(req.get("pair_addr", "")),
                    str(req.get("pair_code", "")),
                    str(req.get("connect_addr", "")),
                )
            elif action == "cleanup_multi_app":
                await asyncio.to_thread(self.multi_app.cleanup_virtual_display)
                if not self.screen_viewers and self.screen_cast_active and self.connected_clients:
                    await self._forward_to_phone(
                        {"action": "phone_control", "command": "stop_screen_cast"}
                    )
                resp = {"ok": True}
            elif action == "open_app_in_window":
                pkg = str(req.get("package", "")).strip()
                app_name = str(req.get("name", pkg)).strip() or pkg
                if not pkg:
                    resp = {"ok": False, "message": "Missing package name"}
                else:
                    scrcpy_ok, scrcpy_msg = await asyncio.to_thread(
                        self.multi_app.launch_scrcpy_virtual_display, pkg, app_name
                    )
                    if scrcpy_ok:
                        resp = {
                            "ok": True,
                            "mode": "scrcpy_virtual_display",
                            "active_windows_count": self.multi_app.get_active_windows_count(),
                            "message": scrcpy_msg,
                        }
                    else:
                        vd_ok, disp_id = await asyncio.to_thread(
                            self.multi_app.try_launch_virtual_display, pkg
                        )
                        if vd_ok:
                            await self._forward_to_phone(
                                {"action": "phone_control", "command": "start_screen_cast"}
                            )
                            self.multi_app.show_window(
                                app_name=app_name,
                                package=pkg,
                                mode_label=f"Virtual Display #{disp_id}",
                            )
                            resp = {
                                "ok": True,
                                "mode": "virtual_display",
                                "message": f"Opened {app_name} on Virtual Display #{disp_id}",
                            }
                        else:
                            launch_resp = await self._request_from_phone(
                                {"action": "apps_request", "op": "launch", "package": pkg},
                                timeout=10.0,
                            )
                            await self._forward_to_phone(
                                {"action": "phone_control", "command": "start_screen_cast"}
                            )
                            self.multi_app.show_window(
                                app_name=app_name,
                                package=pkg,
                                mode_label="Pop-Out Mirror",
                            )
                            resp = {
                                "ok": bool(launch_resp.get("ok", True)),
                                "mode": "pop_out_fallback",
                                "message": f"Opened {app_name} in Pop-Out Window",
                            }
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
                        self.adaptive_ai.ml.notif_importance.record_feedback(
                            "", "", reply_text, "important"
                        )
                        self.adaptive_ai.ml.save()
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
                        {"action": "phone_control", "command": "sync_calls_data", "force": True}
                    )
                    resp = {
                        "ok": sent,
                        "message": "Syncing contacts & call history..."
                        if sent
                        else "Could not reach phone",
                    }
            elif action == "get_status":
                state_copy = dict(self.phone_state)
                if req.get("omit_wallpaper"):
                    state_copy.pop("wallpaper_b64", None)
                state_copy["audio_on_pc"] = (
                    self.bt_audio.is_active
                    or bool(self.phone_state.get("call_audio_on_pc", False))
                )
                state_copy["screen_cast_active"] = self.screen_cast_active
                state_copy["universal_input_active"] = self.universal_input.is_active
                state_copy["vcam_active"] = bool(self.phone_state.get("vcam_active", False))
                call_copy = dict(self.active_call)
                call_copy["bt_hfp_available"] = self.call_audio.hfp_available
                call_copy["audio_error"] = self.call_audio.last_error or ""
                if call_copy.get("audio_on_pc") and call_copy.get("state") in ("ringing", "active"):
                    if self.call_audio.output_device:
                        call_copy["output_device"] = self.call_audio.output_device
                    if self.call_audio.input_device:
                        call_copy["input_device"] = self.call_audio.input_device
                bt_conn = bool(
                    self.phone_state.get("bt_call_audio_ready")
                    or self.phone_state.get("bt_pc_in_range")
                )
                now_st = time.monotonic()
                if (now_st - getattr(self, "_status_cache_ts", 0.0)) >= 3.0 or not getattr(self, "_status_local_ip_cache", ""):
                    self._status_local_ip_cache = get_local_ip()
                    self._status_unlock_cache = self._get_unlock_status_summary()
                    self._status_cache_ts = now_st
                unlock_summary = self._status_unlock_cache
                gw_mode = self._current_connection_mode()
                cf_exe = getattr(self.global_tunnel, "cloudflared_exe", None)
                tunnel_url = self.global_tunnel.wss_url
                tunnel_health = (
                    "connected"
                    if tunnel_url
                    else ("reconnecting" if cf_exe else "unavailable")
                )
                resp = {
                    "ok": True,
                    "gateway_version": 2,
                    "pc_id": self.security.get_pc_id(),
                    "pc_name": self.security.identity.get("device_name", "PC"),
                    "has_paired_devices": bool(self.security.paired_devices),
                    "connected_devices": list(self.connected_clients.keys()),
                    "connection_mode": gw_mode,
                    "security_mode": "Cloud TLS + HMAC" if gw_mode == "global" else "LAN Strict HMAC",
                    "local_ip": getattr(self, "_status_local_ip_cache", "") or get_local_ip(),
                    "local_port": self.port,
                    "global_ws_url": tunnel_url,
                    "global_tunnel_health": tunnel_health,
                    "boot_unlock_ready": bool(unlock_summary.get("vault_ready", False)),
                    "firebase_configured": self.firebase_sync.is_configured,
                    "save_dir": str(self.transfer_server.save_dir),
                    "toggles": asdict(self.settings.toggles),
                    "phone_state": state_copy,
                    "active_call": call_copy,
                    "phone_media_state": dict(self.phone_media_state),
                    "vcam_status": self.vcam.status(),
                    "vlc_cinema": self.vlc_cinema.status_summary(),
                    "unlock_status": unlock_summary,
                    "hfp_status": dict(self._hfp_status),
                    "call_controls_visibility": self._get_call_controls_visibility(is_fullscreen=False),
                    "sync_hashes": dict(self._sync_hashes),
                    "bt_connected": bt_conn,
                    "pc_bt_mac": self._pc_bt_mac,
                    "pc_bt_name": self._pc_bt_name,
                    "phone_bt_mac": str(self.phone_state.get("phone_bt_mac", "") or ""),
                    "phone_bt_name": str(self.phone_state.get("phone_bt_name", "") or ""),
                    "bt_onboarding_verified": bool(self._bt_onboarding_verified),
                    "vlc_fullscreen_hibernate": self.adaptive_ai.vlc_fullscreen_hibernate,
                    "laptop_battery_standby": self.adaptive_ai.laptop_battery_standby,
                    "phone_game_mode_suspended": self.adaptive_ai.phone_game_mode_suspended,
                    "adaptive_profile": self.adaptive_ai.get_profile(),
                    "pc_feature_visibility": self.adaptive_ai.get_pc_feature_visibility(),
                    "companion_panel_open": self.companion_panel.is_open(),
                    "mirror_quality_tier": self.mirror_quality_tier,
                    "mirror_live_fps": round(self.mirror_live_fps, 1),
                    "mirror_live_bitrate_mbps": round(self.mirror_live_bitrate_mbps, 2),
                }
            elif action == "reconnect_global_tunnel":
                if getattr(self.global_tunnel, "cloudflared_exe", None):
                    await asyncio.to_thread(self.global_tunnel.reconnect_now)
                    resp = {"ok": True, "message": "Global Cloud tunnel reconnect triggered"}
                else:
                    resp = {"ok": False, "message": "cloudflared.exe not installed"}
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
                    self._call_audio_handshake_until = time.monotonic() + 5.5
                    self.active_call["ignored"] = False
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "answer_on_pc"}
                    )
                    phone_name = self._combined_phone_bt_label()
                    hfp_res = await self.bt_audio.ensure_windows_hfp_connected(
                        phone_name,
                        phone_bt_mac=str(self.phone_state.get("phone_bt_mac", "") or ""),
                    )
                    self._hfp_status = dict(hfp_res) if isinstance(hfp_res, dict) else {}
                    if isinstance(hfp_res, dict) and hfp_res.get("native_win_hfp_active"):
                        from call_audio import _get_windows_default_audio_names
                        defs = await asyncio.to_thread(_get_windows_default_audio_names)
                        out_lbl = defs.get("comm_out") or defs.get("media_out") or "Windows Speakers"
                        in_lbl = defs.get("comm_in") or defs.get("media_in") or "Windows Mic"
                        self.active_call["state"] = "active"
                        self.active_call["phase"] = "active"
                        self.active_call["audio_on_pc"] = True
                        self.active_call["output_device"] = out_lbl
                        self.active_call["input_device"] = in_lbl
                        self.phone_state["call_audio_on_pc"] = True
                        self.phone_state["bt_call_audio_ready"] = True
                        self.notifications.show_incoming_call(
                            name=str(self.active_call.get("name") or "Active Call"),
                            number=str(self.active_call.get("number") or ""),
                            direction=str(self.active_call.get("direction") or "incoming"),
                            phase="active",
                            ts=int(self.active_call.get("started_ts") or time.time()),
                            audio_on_pc=True,
                            muted=bool(self.active_call.get("muted", False)),
                            privacy_masked=bool(self.adaptive_ai.get_context_state().get("screen_share_active")),
                        )
                        resp = {
                            "ok": True,
                            "message": str(hfp_res.get("message") or "Native Windows 11 HFP Call Audio active"),
                            "active_call": dict(self.active_call),
                            "hfp_status": dict(self._hfp_status),
                        }
                    else:
                        await asyncio.sleep(0.35)
                        ok_bridge, msg_bridge = await asyncio.to_thread(
                            self.call_audio.start, phone_name
                        )
                        if ok_bridge:
                            self.active_call["state"] = "active"
                            self.active_call["phase"] = "active"
                            self.active_call["audio_on_pc"] = True
                            self.active_call["output_device"] = (
                                self.call_audio.output_device or "Laptop Speakers"
                            )
                            self.active_call["input_device"] = (
                                self.call_audio.input_device or "Laptop Mic"
                            )
                            self.phone_state["call_audio_on_pc"] = True
                            self.notifications.show_incoming_call(
                                name=str(self.active_call.get("name") or "Active Call"),
                                number=str(self.active_call.get("number") or ""),
                                direction=str(self.active_call.get("direction") or "incoming"),
                                phase="active",
                                ts=int(self.active_call.get("started_ts") or time.time()),
                                audio_on_pc=True,
                                muted=bool(self.active_call.get("muted", False)),
                                privacy_masked=bool(self.adaptive_ai.get_context_state().get("screen_share_active")),
                            )
                            resp = {
                                "ok": True,
                                "message": msg_bridge,
                                "active_call": dict(self.active_call),
                                "hfp_status": dict(self._hfp_status),
                            }
                        else:
                            await asyncio.to_thread(self.call_audio.stop)
                            await self._forward_to_phone(
                                {"action": "call_control", "cmd": "transfer_to_phone"}
                            )
                            self.active_call["audio_on_pc"] = False
                            self.active_call["output_device"] = "Phone Earpiece"
                            self.active_call["input_device"] = "Phone Mic"
                            self.phone_state["call_audio_on_pc"] = False
                            fallback_msg = (
                                str(hfp_res.get("message") or "").strip()
                                if isinstance(hfp_res, dict) and hfp_res.get("phone_link_conflict")
                                else "Answered on phone (Reconnect PC Bluetooth for laptop call audio)"
                            )
                            resp = {
                                "ok": sent,
                                "message": fallback_msg,
                                "active_call": dict(self.active_call),
                                "hfp_status": dict(self._hfp_status),
                            }
                elif cmd == "decline_with_sms":
                    self._call_end_cooldown_until = time.monotonic() + 2.5
                    num = str(req.get("number") or self.active_call.get("number") or "").strip()
                    msg_txt = str(req.get("message") or self.adaptive_ai.get_contextual_quick_reply()).strip()
                    if num:
                        self.adaptive_ai.ml.caller_risk.record_decline(num)
                    self.notifications.dismiss_incoming_call()
                    await asyncio.to_thread(self.call_audio.stop)
                    self.active_call = self._default_active_call()
                    self.phone_state["call_audio_on_pc"] = False
                    sent = await self._forward_to_phone({"action": "call_control", "cmd": "decline"})
                    if num and msg_txt:
                        await self._forward_to_phone(
                            {
                                "action": "sms_request",
                                "op": "send",
                                "req_id": f"qs_{int(time.time() * 1000)}",
                                "address": num,
                                "body": msg_txt,
                            }
                        )
                    resp = {"ok": sent, "message": f"Declined & sent quick SMS to {num}" if num else "Call declined"}
                elif cmd in ("decline", "end_call"):
                    if cmd == "decline" and self.active_call.get("number"):
                        self.adaptive_ai.ml.caller_risk.record_decline(str(self.active_call.get("number")))
                    self._call_end_cooldown_until = time.monotonic() + 2.5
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
                    if self.active_call.get("state") in ("active", "dialing"):
                        self.notifications.show_incoming_call(
                            name=str(self.active_call.get("name") or "Active Call"),
                            number=str(self.active_call.get("number") or ""),
                            direction=str(self.active_call.get("direction") or "incoming"),
                            phase=str(self.active_call.get("phase") or "active"),
                            ts=int(self.active_call.get("started_ts") or time.time()),
                            audio_on_pc=False,
                            muted=bool(self.active_call.get("muted", False)),
                            privacy_masked=bool(self.adaptive_ai.get_context_state().get("screen_share_active")),
                        )
                    resp = {
                        "ok": sent,
                        "message": "Call audio transferred to Phone",
                        "active_call": dict(self.active_call),
                    }
                elif cmd == "switch_to_pc":
                    self._call_audio_handshake_until = time.monotonic() + 5.5
                    phone_name = self._combined_phone_bt_label()
                    hfp_res = await self.bt_audio.ensure_windows_hfp_connected(
                        phone_name,
                        phone_bt_mac=str(self.phone_state.get("phone_bt_mac", "") or ""),
                    )
                    self._hfp_status = dict(hfp_res) if isinstance(hfp_res, dict) else {}
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "switch_to_pc"}
                    )
                    if isinstance(hfp_res, dict) and hfp_res.get("native_win_hfp_active"):
                        from call_audio import _get_windows_default_audio_names
                        defs = await asyncio.to_thread(_get_windows_default_audio_names)
                        out_lbl = defs.get("comm_out") or defs.get("media_out") or "Windows Speakers"
                        in_lbl = defs.get("comm_in") or defs.get("media_in") or "Windows Mic"
                        self.active_call["audio_on_pc"] = True
                        self.active_call["output_device"] = out_lbl
                        self.active_call["input_device"] = in_lbl
                        self.phone_state["call_audio_on_pc"] = True
                        self.phone_state["bt_call_audio_ready"] = True
                        if self.active_call.get("state") in ("active", "dialing"):
                            self.notifications.show_incoming_call(
                                name=str(self.active_call.get("name") or "Active Call"),
                                number=str(self.active_call.get("number") or ""),
                                direction=str(self.active_call.get("direction") or "incoming"),
                                phase=str(self.active_call.get("phase") or "active"),
                                ts=int(self.active_call.get("started_ts") or time.time()),
                                audio_on_pc=True,
                                muted=bool(self.active_call.get("muted", False)),
                                privacy_masked=bool(self.adaptive_ai.get_context_state().get("screen_share_active")),
                            )
                        resp = {
                            "ok": True,
                            "message": str(hfp_res.get("message") or "Native Windows 11 HFP Call Audio active"),
                            "active_call": dict(self.active_call),
                            "hfp_status": dict(self._hfp_status),
                        }
                    else:
                        await asyncio.sleep(0.35)
                        ok_bridge, msg_bridge = await asyncio.to_thread(
                            self.call_audio.start, phone_name
                        )
                        if ok_bridge:
                            self.active_call["audio_on_pc"] = True
                            self.active_call["output_device"] = (
                                self.call_audio.output_device or "Laptop Speakers"
                            )
                            self.active_call["input_device"] = (
                                self.call_audio.input_device or "Laptop Mic"
                            )
                            self.phone_state["call_audio_on_pc"] = True
                            if self.active_call.get("state") in ("active", "dialing"):
                                self.notifications.show_incoming_call(
                                    name=str(self.active_call.get("name") or "Active Call"),
                                    number=str(self.active_call.get("number") or ""),
                                    direction=str(self.active_call.get("direction") or "incoming"),
                                    phase=str(self.active_call.get("phase") or "active"),
                                    ts=int(self.active_call.get("started_ts") or time.time()),
                                    audio_on_pc=True,
                                    muted=bool(self.active_call.get("muted", False)),
                                    privacy_masked=bool(self.adaptive_ai.get_context_state().get("screen_share_active")),
                                )
                            resp = {
                                "ok": True,
                                "message": msg_bridge,
                                "active_call": dict(self.active_call),
                                "hfp_status": dict(self._hfp_status),
                            }
                        else:
                            # Dual-silence guard: immediately return audio to phone so call never goes silent!
                            await asyncio.to_thread(self.call_audio.stop)
                            await self._forward_to_phone(
                                {"action": "call_control", "cmd": "transfer_to_phone"}
                            )
                            self.active_call["audio_on_pc"] = False
                            self.active_call["output_device"] = "Phone Earpiece"
                            self.active_call["input_device"] = "Phone Mic"
                            self.phone_state["call_audio_on_pc"] = False
                            resp = {
                                "ok": False,
                                "message": str(hfp_res.get("message") or msg_bridge) if isinstance(hfp_res, dict) and hfp_res.get("phone_link_conflict") else msg_bridge,
                                "active_call": dict(self.active_call),
                                "hfp_status": dict(self._hfp_status),
                            }
                elif cmd == "toggle_mute":
                    next_muted = not bool(self.active_call.get("muted", False))
                    self.active_call["muted"] = next_muted
                    self.call_audio.set_muted(next_muted)
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "set_mute", "muted": next_muted}
                    )
                    resp = {
                        "ok": sent,
                        "muted": next_muted,
                        "message": "Mic muted" if next_muted else "Mic unmuted",
                    }
                elif cmd in ("toggle_speaker", "set_speaker"):
                    next_spk = (
                        bool(req.get("speaker_on"))
                        if cmd == "set_speaker" and "speaker_on" in req
                        else not bool(self.active_call.get("speaker_on", False))
                    )
                    self.active_call["speaker_on"] = next_spk
                    if next_spk:
                        if self.call_audio.is_active:
                            await asyncio.to_thread(self.call_audio.stop)
                        self.active_call["audio_on_pc"] = False
                        self.phone_state["call_audio_on_pc"] = False
                    sent = await self._forward_to_phone(
                        {"action": "call_control", "cmd": "set_speaker", "speaker_on": next_spk}
                    )
                    resp = {
                        "ok": sent,
                        "speaker_on": next_spk,
                        "message": "Phone speaker ON" if next_spk else "Phone speaker OFF",
                    }
                else:
                    resp = {"ok": False, "message": f"Unknown call action: {cmd}"}
            elif action == "offline_bt_hotspot":
                from bt_audio import trigger_offline_bt_hotspot
                shared_key = None
                for did in list(self.security.paired_devices.keys()):
                    shared_key = self.security.get_hmac_key(did)
                    if shared_key:
                        break
                ok_hs, msg_hs = await trigger_offline_bt_hotspot(
                    phone_name=str(self.phone_state.get("phone_name", "") or ""),
                    phone_bt_name=str(self.phone_state.get("phone_bt_name", "") or ""),
                    shared_key_bytes=shared_key,
                )
                resp = {"ok": ok_hs, "message": msg_hs}
            elif action == "phone_control":
                cmd = str(req.get("command", "")).strip()
                if cmd == "transfer_audio":
                    to_pc = bool(req.get("to_pc", False))
                    ok_media, msg_media = await self.bt_audio.set_audio_to_pc(
                        to_pc,
                        preferred_name=self._combined_phone_bt_label(),
                    )
                    self.phone_state["media_audio_on_pc"] = bool(self.bt_audio.is_active)
                    self.phone_state["audio_on_pc"] = bool(self.bt_audio.is_active)
                    final_msg = msg_media
                    if not to_pc:
                        final_msg = "Media audio returned to Phone"
                    resp = {
                        "ok": ok_media,
                        "message": final_msg,
                        "audio_on_pc": bool(self.bt_audio.is_active),
                    }
                elif cmd == "ring_phone" and bool(req.get("ring", False)) and not self._is_feature_enabled("find_my_phone"):
                    resp = {
                        "ok": False,
                        "message": "Find My Phone is OFF in Settings",
                    }
                elif not self.connected_clients:
                    if cmd == "toggle_hotspot":
                        from bt_audio import trigger_offline_bt_hotspot
                        shared_key = None
                        for did in list(self.security.paired_devices.keys()):
                            shared_key = self.security.get_hmac_key(did)
                            if shared_key:
                                break
                        ok_hs, msg_hs = await trigger_offline_bt_hotspot(
                            phone_name=str(self.phone_state.get("phone_name", "") or ""),
                            phone_bt_name=str(self.phone_state.get("phone_bt_name", "") or ""),
                            shared_key_bytes=shared_key,
                        )
                        resp = {"ok": ok_hs, "message": msg_hs, "offline_bt": True}
                    else:
                        resp = {"ok": False, "message": "Phone is offline"}
                else:
                    if cmd == "set_dnd":
                        en_dnd = bool(req.get("enabled", False))
                        self.phone_state["dnd_enabled"] = en_dnd
                        if en_dnd:
                            # DND ON automatically turns Mute ON too.
                            self.phone_state["is_muted"] = True
                    elif cmd == "set_mute":
                        self.phone_state["is_muted"] = bool(req.get("muted", False))
                    elif cmd == "ring_phone":
                        self.phone_state["is_ringing"] = bool(req.get("ring", False))
                    elif cmd == "place_call":
                        self._call_audio_handshake_until = time.monotonic() + 5.5
                        dial_num = str(req.get("number") or "").strip()
                        dial_name = self._resolve_caller_name("", dial_num)
                        self.phone_state["call_audio_on_pc"] = True
                        self.active_call = {
                            "state": "active",
                            "direction": "outgoing",
                            "phase": "dialing",
                            "name": dial_name or dial_num or "Outgoing Call",
                            "number": dial_num,
                            "ai_tag": "",
                            "audio_on_pc": True,
                            "muted": False,
                            "speaker_on": False,
                            "mute_supported": bool(self._phone_call_caps.get("mute_supported", True)),
                            "speaker_supported": bool(self._phone_call_caps.get("speaker_supported", True)),
                            "output_device": "Connecting...",
                            "input_device": "Connecting...",
                            "started_ts": int(time.time()),
                            "ignored": False,
                        }
                        self.notifications.show_incoming_call(
                            name=self.active_call["name"],
                            number=dial_num,
                            direction="outgoing",
                            phase="dialing",
                            ts=self.active_call["started_ts"],
                            audio_on_pc=True,
                            muted=False,
                            privacy_masked=bool(self.adaptive_ai.get_context_state().get("screen_share_active")),
                        )
                        phone_name = self._combined_phone_bt_label()
                        if not self.call_audio.is_active:
                            async def _start_dial_bridge(p_name: str = phone_name) -> None:
                                hfp_res = await self.bt_audio.ensure_windows_hfp_connected(
                                    p_name,
                                    phone_bt_mac=str(self.phone_state.get("phone_bt_mac", "") or ""),
                                )
                                self._hfp_status = dict(hfp_res) if isinstance(hfp_res, dict) else {}
                                if isinstance(hfp_res, dict) and hfp_res.get("native_win_hfp_active"):
                                    from call_audio import _get_windows_default_audio_names
                                    defs = await asyncio.to_thread(_get_windows_default_audio_names)
                                    self.active_call["output_device"] = defs.get("comm_out") or defs.get("media_out") or "Windows Speakers"
                                    self.active_call["input_device"] = defs.get("comm_in") or defs.get("media_in") or "Windows Mic"
                                    self.phone_state["bt_call_audio_ready"] = True
                                    return
                                ok_b, _ = await asyncio.to_thread(self.call_audio.start, p_name)
                                if not ok_b and self.active_call.get("state") in ("ringing", "dialing", "active"):
                                    if time.monotonic() >= self._call_audio_handshake_until:
                                        self.active_call["audio_on_pc"] = False
                                        self.phone_state["call_audio_on_pc"] = False
                            asyncio.create_task(_start_dial_bridge())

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
            elif action == "get_call_audio_devices":
                phone_name = self._combined_phone_bt_label()
                resp = await asyncio.to_thread(self.call_audio.list_target_devices, phone_name)
            elif action == "set_call_audio_device":
                out_name = str(req.get("output_name", "auto") or "auto")
                in_name = str(req.get("input_name", "") or "")
                self.call_audio.set_preferred_devices(output_name=out_name, input_name=in_name)
                if self.active_call.get("state") == "active":
                    if not self.call_audio.is_active:
                        phone_name = self._combined_phone_bt_label()
                        await asyncio.to_thread(self.call_audio.start, phone_name)
                    await asyncio.sleep(0.35)
                resp = {
                    "ok": True,
                    "output_device": self.call_audio.output_device or "Laptop Speakers",
                    "input_device": self.call_audio.input_device or "Laptop Mic",
                    "message": "Call audio routing updated",
                }
            elif action == "get_phone_media_state":
                if not self._is_feature_enabled("media_volume_control"):
                    resp = {"ok": False, "message": "Media & Volume Control is OFF in Settings"}
                elif not self.connected_clients:
                    resp = {"ok": False, "message": "Phone is offline", "state": dict(self.phone_media_state)}
                else:
                    r = await self._request_from_phone(
                        {"action": "media_request", "op": "get_state"},
                        timeout=6.0,
                    )
                    if r.get("ok"):
                        self._update_phone_media_state(r)
                    resp = {"ok": bool(r.get("ok")), "state": dict(self.phone_media_state), "message": r.get("message", "")}
            elif action == "phone_media_control":
                if not self._is_feature_enabled("media_volume_control"):
                    resp = {"ok": False, "message": "Media & Volume Control is OFF in Settings"}
                else:
                    cmd = str(req.get("command", "play_pause")).strip()
                    r = await self._request_from_phone(
                        {"action": "media_request", "op": "control", "command": cmd},
                        timeout=6.0,
                    )
                    if r.get("ok"):
                        self._update_phone_media_state(r)
                    resp = r
            elif action == "phone_volume_set":
                if not self._is_feature_enabled("media_volume_control"):
                    resp = {"ok": False, "message": "Media & Volume Control is OFF in Settings"}
                elif bool(req.get("toggle_mute", False)):
                    r = await self._request_from_phone(
                        {"action": "media_request", "op": "toggle_mute"},
                        timeout=6.0,
                    )
                    if r.get("ok"):
                        self._update_phone_media_state(r)
                    resp = r
                else:
                    stream = str(req.get("stream", "media")).strip()
                    percent = int(req.get("percent", 50) or 0)
                    r = await self._request_from_phone(
                        {"action": "media_request", "op": "set_volume", "stream": stream, "percent": percent},
                        timeout=6.0,
                    )
                    if r.get("ok"):
                        self._update_phone_media_state(r)
                    resp = r
            elif action == "phone_ringer_mode":
                if not self._is_feature_enabled("media_volume_control"):
                    resp = {"ok": False, "message": "Media & Volume Control is OFF in Settings"}
                else:
                    mode = str(req.get("mode", "normal")).strip().lower()
                    r = await self._request_from_phone(
                        {"action": "media_request", "op": "set_ringer_mode", "mode": mode},
                        timeout=6.0,
                    )
                    if r.get("ok"):
                        self._update_phone_media_state(r)
                    resp = r
            elif action == "set_toggle":
                feature = str(req.get("feature", ""))
                enabled = bool(req.get("enabled", False))
                ok = self.settings.set_feature(feature, enabled)
                toggles_dict = asdict(self.settings.toggles)
                if ok:
                    await self._apply_toggle_side_effects(feature, enabled)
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
                await self._perform_unpair_cleanup(notify_phone=True)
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
                if not phone_enrolled:
                    meta = self._read_public_unlock_meta()
                    if meta.get("enrolled_device_ids"):
                        phone_enrolled = True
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
                    "hmac_synced": self._is_unlock_hmac_synced(),
                }
            elif action == "sync_unlock_metadata":
                if not self._has_unlock_vault():
                    resp = {"ok": False, "message": "Save your Windows unlock credentials first."}
                elif await asyncio.to_thread(self._sync_unlock_metadata_if_admin):
                    resp = {
                        "ok": True,
                        "synced": True,
                        "message": "Unlock keys synced with SYSTEM service.",
                    }
                else:
                    try:
                        meta_file = self._write_unlock_sync_meta_file()
                        launched = await asyncio.to_thread(
                            self._run_elevated_setup, f'--sync-meta "{meta_file}"'
                        )
                        if not launched:
                            meta_file.unlink(missing_ok=True)
                            resp = {
                                "ok": False,
                                "message": "Administrator approval (UAC) is required to sync unlock keys.",
                            }
                        else:
                            resp = {
                                "ok": True,
                                "synced": False,
                                "message": "UAC approval requested — unlock keys will sync shortly.",
                            }
                    except Exception as exc:
                        resp = {"ok": False, "message": f"Sync launch failed: {exc}"}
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
                            self.settings.set_feature("remote_pc_unlock", True)
                            await asyncio.to_thread(
                                self._sync_unlock_metadata_if_admin, True
                            )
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
                            tmp_meta = self._write_unlock_sync_meta_file(enabled=True)
                            ok_uac = await asyncio.to_thread(
                                self._run_elevated_setup,
                                f'--install-vault-blob "{tmp_blob}" --sync-meta "{tmp_meta}"',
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
                                try:
                                    tmp_meta.unlink(missing_ok=True)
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
            elif action == "send_link":
                if not self._is_feature_enabled("link_handoff"):
                    resp = {"ok": False, "message": "Link Handoff is turned OFF in settings."}
                elif not self.connected_clients:
                    resp = {
                        "ok": False,
                        "message": "No phone connected. Make sure All Connect is Online on your phone.",
                    }
                else:
                    url = str(req.get("url", "")).strip()
                    if not url:
                        resp = {"ok": False, "message": "No link provided."}
                    else:
                        sent = await self._forward_to_phone(
                            {
                                "action": "open_url",
                                "url": url,
                            }
                        )
                        resp = {
                            "ok": sent,
                            "message": "Sent link to phone." if sent else "Failed to notify connected phone.",
                        }
            elif action == "send_text":
                if not self._is_feature_enabled("clipboard_sync"):
                    resp = {"ok": False, "message": "Clipboard Sync is turned OFF in settings."}
                elif not self.connected_clients:
                    resp = {
                        "ok": False,
                        "message": "No phone connected. Make sure All Connect is Online on your phone.",
                    }
                else:
                    text = str(req.get("text", ""))
                    if not text.strip():
                        resp = {"ok": False, "message": "No text provided."}
                    else:
                        trimmed = text[:MAX_CLIPBOARD_CHARS]
                        sent = await self._forward_to_phone(
                            {
                                "action": "clipboard_sync_update",
                                "text": trimmed,
                            }
                        )
                        resp = {
                            "ok": sent,
                            "message": "Sent text to phone clipboard." if sent else "Failed to notify connected phone.",
                        }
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
                            "refresh": bool(req.get("refresh", False)),
                        },
                        timeout=14.0,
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
                        timeout=14.0,
                    )
            elif action == "send_sms":
                if not self._is_feature_enabled("sms_sync"):
                    resp = {"ok": False, "message": "SMS Sync is OFF in Settings"}
                else:
                    img_b64 = str(req.get("image_b64", "")).strip()
                    img_mime = str(req.get("image_mime", "image/jpeg")).strip() or "image/jpeg"
                    addr_val = str(req.get("address", ""))
                    is_group = ("," in addr_val) or (";" in addr_val)
                    op_name = "send_mms" if (img_b64 or is_group) else "send"
                    resp = await self._request_from_phone(
                        {
                            "action": "sms_request",
                            "op": op_name,
                            "address": addr_val,
                            "body": str(req.get("body", "")),
                            "thread_id": str(req.get("thread_id", "")),
                            "image_b64": img_b64,
                            "image_mime": img_mime,
                        },
                        timeout=18.0,
                    )
            elif action == "pick_mms_image":
                def _pick_img() -> dict:
                    try:
                        import mimetypes
                        ps_script = (
                            "Add-Type -AssemblyName System.Windows.Forms; "
                            "$owner = New-Object System.Windows.Forms.Form; "
                            "$owner.TopMost = $true; $owner.ShowInTaskbar = $false; "
                            "$owner.StartPosition = 'Manual'; $owner.Location = New-Object System.Drawing.Point(-32000,-32000); "
                            "$owner.Show(); $owner.Hide(); "
                            "$d = New-Object System.Windows.Forms.OpenFileDialog; "
                            "$d.Title = 'Select Image or GIF for MMS'; "
                            "$d.Filter = 'Images & GIFs|*.png;*.jpg;*.jpeg;*.gif;*.webp'; "
                            "if ($d.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output $d.FileName }; "
                            "$owner.Dispose()"
                        )
                        proc = subprocess.run(
                            ["powershell.exe", "-NoProfile", "-STA", "-Command", ps_script],
                            capture_output=True,
                            text=True,
                            timeout=120,
                            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                        )
                        path = (proc.stdout or "").strip()
                        if not path:
                            return {"ok": False, "cancelled": True}
                        p = Path(path)
                        raw = p.read_bytes()
                        if len(raw) > 600 * 1024:
                            return {"ok": False, "message": "Image exceeds 600 KB MMS limit"}
                        mime = mimetypes.guess_type(str(p))[0] or "image/jpeg"
                        return {
                            "ok": True,
                            "name": p.name,
                            "mime": mime,
                            "b64": base64.b64encode(raw).decode("ascii"),
                        }
                    except Exception as exc:
                        return {"ok": False, "message": f"File picker error: {exc}"}
                resp = await asyncio.to_thread(_pick_img)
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
            elif action == "get_additional_packs":
                import additional_packs

                force_refresh = bool(req.get("refresh", False))
                packs = await asyncio.to_thread(additional_packs.list_packs, refresh=force_refresh)
                mounts = await asyncio.to_thread(additional_packs.get_dynamic_mounts)
                resp = {"ok": True, "packs": packs, "mounts": mounts}
            elif action == "get_dynamic_mounts":
                import additional_packs

                if req.get("refresh"):
                    await asyncio.to_thread(additional_packs.refresh_catalog, force=True)
                mounts = await asyncio.to_thread(additional_packs.get_dynamic_mounts)
                resp = {"ok": True, "mounts": mounts}
            elif action == "plugin_action":
                pack_id = str(req.get("pack_id", "")).strip()
                op = str(req.get("op", "")).strip()
                resp = await self.plugin_loader.dispatch_plugin_action(pack_id, op, req)
            elif action == "install_additional_pack":
                import additional_packs

                pack_id = str(req.get("pack_id", "")).strip()
                ok, msg, extra = await asyncio.to_thread(additional_packs.install_pack, pack_id)
                resp = {"ok": ok, "message": msg, **extra}
            elif action == "uninstall_additional_pack":
                import additional_packs

                pack_id = str(req.get("pack_id", "")).strip()
                ok, msg, extra = await asyncio.to_thread(additional_packs.uninstall_pack, pack_id)
                resp = {"ok": ok, "message": msg, **extra}
            elif action == "get_volume_booster_state":
                import volume_booster

                st = await asyncio.to_thread(volume_booster.get_state)
                resp = {"ok": True, **st}
            elif action == "set_volume_booster":
                import volume_booster

                pct = int(req.get("boost_percent", 100) or 100)
                clarity = req.get("ai_clarity") if "ai_clarity" in req else None
                enabled_arg = req.get("enabled") if "enabled" in req else None
                res = await asyncio.to_thread(
                    volume_booster.set_boost,
                    pct,
                    None if clarity is None else bool(clarity),
                    None if enabled_arg is None else bool(enabled_arg),
                )
                resp = res
            elif action == "setup_volume_booster_engine":
                import volume_booster

                ok, msg = await asyncio.to_thread(volume_booster.trigger_apo_setup)
                st = await asyncio.to_thread(volume_booster.get_state)
                resp = {"ok": ok, "message": msg, **st}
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
            elif self.plugin_loader.has_direct_action(action):
                dyn_resp = await self.plugin_loader.dispatch_direct_action(action, req)
                resp = dyn_resp if isinstance(dyn_resp, dict) else {"ok": False, "message": "Invalid plugin response"}
            else:
                resp = {"ok": False, "message": "Invalid IPC action"}

            writer.write((json.dumps(resp, ensure_ascii=False) + "\n").encode("utf-8"))
            await writer.drain()
        except Exception as exc:
            try:
                err_resp = json.dumps({"ok": False, "message": str(exc)}) + "\n"
                writer.write(err_resp.encode("utf-8"))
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
        last_seq = -1

        while True:
            hib = self.adaptive_ai.vlc_fullscreen_hibernate or self.adaptive_ai.laptop_battery_standby
            await asyncio.sleep(3.0 if (hib or not self.connected_clients) else 0.6)
            if hib or not self.connected_clients or not self._is_feature_enabled("clipboard_sync"):
                continue

            if sys.platform == "win32":
                try:
                    cur_seq = int(ctypes.windll.user32.GetClipboardSequenceNumber())
                    if cur_seq == last_seq:
                        continue
                    last_seq = cur_seq
                except Exception:
                    pass

            ok, current_text = await asyncio.to_thread(get_clipboard_text)
            if ok and current_text and current_text != self._last_clipboard_text:
                if len(current_text) <= MAX_CLIPBOARD_CHARS:
                    self._last_clipboard_text = current_text
                    cb_cls = self.adaptive_ai.ml.clipboard_intent.classify(current_text)
                    if cb_cls.get("auto_clear_sec", 0) > 0:
                        self._schedule_secret_clipboard_autoclear(
                            current_text, delay_sec=int(cb_cls["auto_clear_sec"])
                        )
                    print(f"[CLIPBOARD AUTO] PC -> Phone ({len(current_text)} chars)")
                    await self._forward_to_phone(
                        {
                            "action": "clipboard_sync_update",
                            "text": current_text,
                        }
                    )
                continue

            if time.monotonic() >= self._clipboard_img_suppress_until:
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
            now_hb = time.monotonic()
            prev_hb = self._last_heartbeat_ts.get(device_id)
            self._last_heartbeat_ts[device_id] = now_hb
            if prev_hb is not None:
                gap_ms = max(0.0, (now_hb - prev_hb - 8.0) * 1000.0)
                self.adaptive_ai.ml.network_drop.observe(gap_ms)
            pc_locked, hb_ips, hb_bat = await asyncio.gather(
                asyncio.to_thread(is_windows_workstation_locked),
                asyncio.to_thread(get_all_local_ips),
                asyncio.to_thread(get_laptop_battery_info),
            )
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "heartbeat_ack",
                    "status": "online",
                    "mode": conn_mode,
                    "pc_id": self.security.identity["device_id"],
                    "pc_name": self.security.identity["device_name"],
                    "local_ips": hb_ips,
                    "laptop_battery": hb_bat,
                    "pc_locked": pc_locked,
                    "adaptive_ai": self.adaptive_ai.get_sync_summary(),
                    "global_ws_url": self.global_tunnel.wss_url,
                    "firebase_db_url": self.firebase_sync.db_url,
                    "server_time": int(time.time()),
                },
            )
            return

        if action == "set_performance_mode":
            auto_arg = payload.get("auto") if "auto" in payload else None
            mode_arg = str(payload.get("mode", "")).strip() if "mode" in payload else None
            self.adaptive_ai.set_performance_mode(
                auto=None if auto_arg is None else bool(auto_arg),
                mode=mode_arg or None,
            )
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "adaptive_ai_sync",
                    "adaptive_ai": self.adaptive_ai.get_sync_summary(),
                },
            )
            return

        if action == "plugin_action":
            pack_id = str(payload.get("pack_id", "")).strip()
            op = str(payload.get("op", "")).strip()
            plug_resp = await self.plugin_loader.dispatch_plugin_action(pack_id, op, payload)
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "plugin_action_response",
                    "req_id": str(payload.get("req_id", "")),
                    **plug_resp,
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
            w = int(payload.get("w") or 0)
            h = int(payload.get("h") or 0)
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
            if not connected:
                self._bt_reconnect_backoff = 20.0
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
                "battery_temp_c",
                "is_charging",
                "permissions",
                "wifi_connected",
                "bluetooth_connected",
                "hotspot_enabled",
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
            if "capabilities" in payload and isinstance(payload["capabilities"], dict):
                self.phone_state["capabilities"] = payload["capabilities"]
                self.adaptive_ai.update_phone_capabilities(payload["capabilities"])
            if "phone_ai" in payload and isinstance(payload["phone_ai"], dict):
                self.phone_state["phone_ai"] = payload["phone_ai"]
                self.adaptive_ai.update_phone_ai_state(payload["phone_ai"])
            if "phone_game_mode" in payload:
                self.phone_state["phone_game_mode"] = bool(payload["phone_game_mode"])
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
                wp_sha = hashlib.sha256(wp_b64.encode("ascii", errors="ignore")).hexdigest()
                if not payload.get("force") and wp_sha == self._sync_hashes.get("wallpaper"):
                    return
                self._sync_hashes["wallpaper"] = wp_sha
                self.phone_state["wallpaper_b64"] = wp_b64
                self.phone_state["wallpaper_hash"] = hashlib.blake2b(
                    wp_b64.encode("ascii", errors="ignore"), digest_size=8
                ).hexdigest()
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
                c_sha = hashlib.sha256(
                    json.dumps(cleaned, sort_keys=True, ensure_ascii=False).encode("utf-8")
                ).hexdigest()
                if not payload.get("force") and c_sha == self._sync_hashes.get("contacts"):
                    return
                self._sync_hashes["contacts"] = c_sha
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
                l_sha = hashlib.sha256(
                    json.dumps(cleaned_logs, sort_keys=True, ensure_ascii=False).encode("utf-8")
                ).hexdigest()
                if not payload.get("force") and l_sha == self._sync_hashes.get("call_log"):
                    return
                self._sync_hashes["call_log"] = l_sha
                self.phone_call_log = cleaned_logs
                print(f"[CALL LOG] Synced {len(cleaned_logs)} recent calls from phone")
            return

        if action == "phone_game_mode_suspended":
            active = bool(payload.get("active", True))
            pkg = str(payload.get("game_package") or "").strip()
            self.adaptive_ai.set_phone_game_mode_suspended(active, pkg)
            self.phone_state["phone_game_mode"] = active
            self.phone_state["phone_game_mode_suspended"] = active
            return

        if action == "phone_battery_auto_shutdown":
            pct = int(payload.get("battery_percent", 15) or 15)
            msg = str(
                payload.get("message")
                or f"Phone battery hit {pct}% — All Connect shutting down automatically to save battery"
            ).strip()
            self.adaptive_ai.log_decision("battery", msg)
            self.notifications.show_notification(
                app_name="Battery Saver",
                title=f"Phone Auto-OFF ({pct}% Battery)",
                text=msg,
                can_reply=False,
            )
            return

        if action == "call_state_update":
            state = str(payload.get("state", "idle")).strip().lower()
            direction = str(payload.get("direction", "")).strip().lower()
            phase = str(payload.get("phase", "")).strip().lower()
            raw_number = str(payload.get("number", "")).strip()
            raw_name = str(payload.get("name", "")).strip()
            audio_on_pc = bool(payload.get("audio_on_pc", False))
            muted = bool(payload.get("muted", False))
            speaker_on = bool(payload.get("speaker_on", False))
            if "mute_supported" in payload:
                self._phone_call_caps["mute_supported"] = bool(payload.get("mute_supported", True))
            if "speaker_supported" in payload:
                self._phone_call_caps["speaker_supported"] = bool(payload.get("speaker_supported", True))
            ts = int(payload.get("ts", 0) or time.time())

            is_fs = False
            try:
                is_fs = bool(await asyncio.to_thread(is_fullscreen_app_active))
            except Exception:
                is_fs = False
            call_vis = self._get_call_controls_visibility(is_fullscreen=is_fs)

            resolved_name = self._resolve_caller_name(raw_name, raw_number)
            ctx_ai = self.adaptive_ai.get_context_state()
            privacy_masked = bool(ctx_ai.get("screen_share_active"))
            risk_info = self.adaptive_ai.ml.caller_risk.score_caller(resolved_name, raw_number)
            ai_tag = str(risk_info.get("tag") or "")

            if state == "ringing":
                if self.adaptive_ai.on_phone_call_state_changed("ringing") == "pause":
                    self._ai_paused_media = True
                    try:
                        from controls import send_media_command
                        await asyncio.to_thread(send_media_command, "play_pause")
                    except Exception:
                        pass
                self.call_audio.set_muted(False)
                if time.monotonic() < self._call_end_cooldown_until:
                    return
                prev_state = self.active_call.get("state")
                same_ring = (
                    prev_state == "ringing"
                    and self.active_call.get("number", "") == raw_number
                )
                ignored = bool(self.active_call.get("ignored", False)) if same_ring else False
                self.active_call = {
                    "state": "ringing",
                    "direction": "incoming",
                    "phase": "ringing",
                    "name": resolved_name,
                    "number": raw_number,
                    "ai_tag": ai_tag,
                    "audio_on_pc": False,
                    "muted": False,
                    "speaker_on": False,
                    "mute_supported": bool(self._phone_call_caps.get("mute_supported", True)),
                    "speaker_supported": bool(self._phone_call_caps.get("speaker_supported", True)),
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
                        direction="incoming",
                        phase="ringing",
                        audio_on_pc=False,
                        muted=False,
                        speaker_on=False,
                        ai_tag=ai_tag,
                        quick_reply=self.adaptive_ai.get_contextual_quick_reply(is_fullscreen=is_fs),
                        privacy_masked=privacy_masked,
                        call_controls_visibility=call_vis,
                        start_minimized_pill=is_fs,
                    )
            elif state in ("active", "dialing"):
                prev_state = self.active_call.get("state")
                eff_dir = direction if direction in ("incoming", "outgoing") else (
                    str(self.active_call.get("direction") or "incoming")
                    if prev_state in ("ringing", "active", "dialing")
                    else "outgoing"
                )
                eff_phase = phase if phase in ("dialing", "active") else (
                    "dialing" if (eff_dir == "outgoing" and prev_state == "idle") else "active"
                )
                if prev_state == "idle":
                    if self.adaptive_ai.on_phone_call_state_changed("active") == "pause":
                        self._ai_paused_media = True
                        try:
                            from controls import send_media_command
                            await asyncio.to_thread(send_media_command, "play_pause")
                        except Exception:
                            pass
                started_ts = (
                    int(self.active_call.get("started_ts") or 0)
                    if prev_state in ("active", "dialing")
                    else ts
                )
                if started_ts <= 0:
                    started_ts = int(time.time())
                use_name = resolved_name
                if use_name in ("Incoming Call", "Outgoing Call", "Active Call", "") and self.active_call.get("name"):
                    use_name = str(self.active_call["name"])
                use_number = raw_number or str(self.active_call.get("number", ""))

                in_handshake = time.monotonic() < self._call_audio_handshake_until
                self.phone_state["call_audio_on_pc"] = audio_on_pc
                if audio_on_pc:
                    if bool(self._hfp_status.get("native_win_hfp_active")):
                        # Preserve native Win11 HFP call audio — never start software bridge
                        # or send transfer_to_phone after handshake window.
                        out_dev = str(self.active_call.get("output_device") or "Windows Speakers")
                        in_dev = str(self.active_call.get("input_device") or "Windows Mic")
                    else:
                        phone_name = self._combined_phone_bt_label()
                        ok_bridge = self.call_audio.is_active
                        if not ok_bridge:
                            ok_bridge, _ = await asyncio.to_thread(self.call_audio.start, phone_name)
                        if not ok_bridge and not in_handshake:
                            await asyncio.to_thread(self.call_audio.stop)
                            await self._forward_to_phone({"action": "call_control", "cmd": "transfer_to_phone"})
                            audio_on_pc = False
                            self.phone_state["call_audio_on_pc"] = False
                            out_dev = "Phone Speaker" if speaker_on else "Phone Earpiece"
                            in_dev = "Phone Mic"
                        elif ok_bridge:
                            out_dev = self.call_audio.output_device or "Laptop Speakers"
                            in_dev = self.call_audio.input_device or "Laptop Mic"
                        else:
                            out_dev = "Connecting..."
                            in_dev = "Connecting..."
                else:
                    if not in_handshake and self.call_audio.is_active:
                        await asyncio.to_thread(self.call_audio.stop)
                    out_dev = "Phone Speaker" if speaker_on else "Phone Earpiece"
                    in_dev = "Phone Mic"

                self.active_call = {
                    "state": "active",
                    "direction": eff_dir,
                    "phase": eff_phase,
                    "name": use_name or ("Outgoing Call" if eff_dir == "outgoing" else "Active Call"),
                    "number": use_number,
                    "ai_tag": ai_tag,
                    "audio_on_pc": audio_on_pc,
                    "muted": muted,
                    "speaker_on": speaker_on,
                    "mute_supported": bool(self._phone_call_caps.get("mute_supported", True)),
                    "speaker_supported": bool(self._phone_call_caps.get("speaker_supported", True)),
                    "output_device": out_dev,
                    "input_device": in_dev,
                    "started_ts": started_ts,
                    "ignored": False,
                }
                # Smoothly keep/transition floating Live Call Bar (NEVER blindly kill while active!)
                self.notifications.show_incoming_call(
                    name=self.active_call["name"],
                    number=use_number,
                    ts=started_ts,
                    direction=eff_dir,
                    phase=eff_phase,
                    audio_on_pc=audio_on_pc,
                    muted=muted,
                    speaker_on=speaker_on,
                    ai_tag=ai_tag,
                    privacy_masked=privacy_masked,
                    call_controls_visibility=call_vis,
                    start_minimized_pill=is_fs,
                )
            else:
                prev_state = self.active_call.get("state")
                if prev_state == "ringing" and (
                    ctx_ai.get("game_mode_active")
                    or ctx_ai.get("meeting_mode_active")
                    or ctx_ai.get("screen_share_active")
                ):
                    self.adaptive_ai.queue_missed_call_reminder(
                        str(self.active_call.get("name") or ""),
                        str(self.active_call.get("number") or ""),
                    )
                if self.adaptive_ai.on_phone_call_state_changed("idle") == "resume" or self._ai_paused_media:
                    if self._ai_paused_media:
                        self._ai_paused_media = False
                        try:
                            from controls import send_media_command
                            await asyncio.to_thread(send_media_command, "play_pause")
                        except Exception:
                            pass
                self.notifications.dismiss_incoming_call()
                self.call_audio.set_muted(False)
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

        if action == "phone_unpaired":
            await self._perform_unpair_cleanup(notify_phone=False)
            return

        if action == "set_toggle":
            feature = str(payload.get("feature", ""))
            enabled = bool(payload.get("enabled", False))
            ok = self.settings.set_feature(feature, enabled)

            if ok:
                await self._apply_toggle_side_effects(feature, enabled)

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
            if not self._is_feature_enabled("notifications_sync"):
                return
            app_name = str(payload.get("app_name", "Phone")).strip() or "Phone"
            package_name = str(payload.get("package_name", "")).strip()
            notif_key = str(payload.get("notif_key", "")).strip()
            can_reply = bool(payload.get("can_reply", False))
            title = str(payload.get("title", "")).strip()
            text = str(payload.get("text", "")).strip()
            auto_copy_otp = bool(payload.get("auto_copy_otp", True)) and self._is_feature_enabled("auto_otp_copy")
            notif_ts = int(payload.get("ts", int(time.time())))
            icon_b64 = str(payload.get("icon_b64", "")).strip()

            otp = str(payload.get("otp", "")).strip()
            if not otp:
                otp = extract_otp_code(title, text)

            otp_copied = False
            if otp and auto_copy_otp:
                cb_ok, _ = await asyncio.to_thread(set_clipboard_text, otp)
                if cb_ok:
                    self._last_clipboard_text = otp
                    self._schedule_secret_clipboard_autoclear(otp, delay_sec=60)
                otp_copied = bool(cb_ok)

            # Duplicate call toast suppression: custom Call Popup / Ultra Mini-Pill handles active calls.
            _low_pkg = package_name.lower()
            _low_app = app_name.lower()
            _is_call_toast = (
                "dialer" in _low_pkg
                or "incallui" in _low_pkg
                or "telecom" in _low_pkg
                or _low_app in ("phone", "dialer", "calls", "incoming call")
            )
            if _is_call_toast and self.active_call.get("state") in ("ringing", "active", "dialing"):
                return

            pred = self.adaptive_ai.ml.notif_importance.predict(app_name, title, title, text)
            suppress_popup, _ = self.adaptive_ai.should_suppress_popup(
                is_call=("call" in app_name.lower()),
                is_otp=bool(otp),
            )
            if suppress_popup and pred.get("priority") != "urgent":
                self.adaptive_ai.queue_digest_notification(app_name, title, text)
            else:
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
                    icon_b64=icon_b64,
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

        if action == "phone_notification_removed":
            notif_key = str(payload.get("notif_key", "")).strip()
            if notif_key:
                self.notifications.remove_by_notif_key(notif_key)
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

            ok, msg = await asyncio.to_thread(set_clipboard_text, text)
            if ok:
                self._last_clipboard_text = text
                cb_cls = self.adaptive_ai.ml.clipboard_intent.classify(text)
                if cb_cls.get("auto_clear_sec", 0) > 0:
                    self._schedule_secret_clipboard_autoclear(
                        text, delay_sec=int(cb_cls["auto_clear_sec"])
                    )
                else:
                    sug = self.adaptive_ai.register_smart_suggestion(text=text)
                    if sug is not None:
                        sup_s, _ = self.adaptive_ai.should_suppress_popup(is_call=False, is_otp=False)
                        if not sup_s:
                            self.notifications.show_notification(
                                app_name="Smart Assistant",
                                title=sug["label"],
                                text=sug["target"][:140],
                                can_reply=False,
                            )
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
            if digest == self._last_incoming_img_digest or digest == self._last_clipboard_img_hash:
                return
            self._clipboard_img_suppress_until = time.monotonic() + 1.5
            ok, msg = await asyncio.to_thread(set_clipboard_image_b64, img_b64)
            if ok:
                self._last_incoming_img_digest = digest
                _, new_hash, _ = await asyncio.to_thread(get_clipboard_image_b64)
                self._last_clipboard_img_hash = new_hash or digest
                print(f"[CLIPBOARD IMAGE AUTO] Phone -> PC ({len(img_b64) // 1024} KB)")
                if is_auto and str(payload.get("source", "")).lower() == "screenshot":
                    self.notifications.show_notification(
                        app_name="All Connect",
                        title="Phone Screenshot Copied",
                        text="Ready to paste (Ctrl+V) on your laptop.",
                    )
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

        if action == "phone_media_state":
            self._update_phone_media_state(payload)
            return

        if action in ("phone_fs_response", "sms_response", "apps_response", "media_response"):
            if action == "media_response" and payload.get("ok"):
                self._update_phone_media_state(payload)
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
            if raw_path:
                safe_ok, resolved_p, path_err = is_safe_pc_path(raw_path)
                if not safe_ok or resolved_p is None:
                    await self._send_encrypted(
                        websocket,
                        device_id,
                        {"action": "pc_fs_list_data", "req_id": req_id, "ok": False, "error": path_err, "message": path_err},
                    )
                    return
                raw_path = str(resolved_p)
            listing = await asyncio.to_thread(self._list_pc_directory, raw_path)
            listing["action"] = "pc_fs_list_data"
            listing["req_id"] = req_id
            await self._send_encrypted(websocket, device_id, listing)
            return

        if action == "pc_fs_thumb":
            req_id = str(payload.get("req_id", ""))
            raw_path = str(payload.get("path", ""))
            safe_ok, resolved_p, path_err = is_safe_pc_path(raw_path)
            if not safe_ok or resolved_p is None:
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "pc_fs_thumb_data", "req_id": req_id, "ok": False, "path": raw_path, "image_b64": "", "message": path_err},
                )
                return
            max_px = int(payload.get("max_px", 220) or 220)
            try:
                img_b64 = await asyncio.to_thread(
                    self._make_pc_thumb_b64, str(resolved_p), max_px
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
            safe_paths: list[str] = []
            for p in paths:
                safe_ok, resolved_p, path_err = is_safe_pc_path(str(p))
                if not safe_ok or resolved_p is None:
                    await self._send_encrypted(
                        websocket,
                        device_id,
                        {"action": "control_ack", "ok": False, "message": path_err},
                    )
                    return
                safe_paths.append(str(resolved_p))
            try:
                batch = self.transfer_server.register_outgoing_batch(safe_paths)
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

            cmd = str(payload.get("command", "")).strip()
            ok, msg = await asyncio.to_thread(run_power_command, cmd)
            if ok and cmd.lower() in ("lock", "lock_display_off", "display_off"):
                is_lock_action = cmd.lower() in ("lock", "lock_display_off")

                async def _post_lock_push() -> None:
                    await asyncio.sleep(0.5)
                    locked_now = await asyncio.to_thread(is_windows_workstation_locked)
                    await self._publish_firebase_endpoints(force=True)
                    await self._push_vlc_cinema_to_phones(
                        {"action": "pc_lock_state", "pc_locked": locked_now}
                    )
                    if is_lock_action and not locked_now:
                        await asyncio.sleep(1.3)
                        locked_retry = await asyncio.to_thread(is_windows_workstation_locked)
                        await self._publish_firebase_endpoints(force=True)
                        await self._push_vlc_cinema_to_phones(
                            {"action": "pc_lock_state", "pc_locked": locked_retry}
                        )

                asyncio.create_task(_post_lock_push())
            await self._send_encrypted(
                websocket,
                device_id,
                {
                    "action": "control_ack",
                    "for_action": "power_control",
                    "command": cmd,
                    "ok": ok,
                    "message": msg,
                },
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
                self.client_modes.get(device_id) in ("local", "global")
                and self._is_feature_enabled("vlc_cinema_mode")
            ):
                if not self.vlc_cinema.state in ("playing", "paused"):
                    await asyncio.sleep(1.0)
                await asyncio.to_thread(self.vlc_cinema.poll_vlc_sync)
                vlc_payload = self.vlc_cinema.build_state_payload(
                    local_ip=get_local_ip(),
                    global_ws_url=getattr(self.global_tunnel, "wss_url", ""),
                )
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
                await asyncio.to_thread(self.vlc_cinema.attach_phone)
            elif cmd == "detach":
                await asyncio.to_thread(self.vlc_cinema.detach_phone)
            elif cmd == "lock_pc":
                self.vlc_cinema.set_keep_awake(True)
                ok, msg = await asyncio.to_thread(run_power_command, "lock_display_off")
                if ok:
                    vlc_payload = self.vlc_cinema.build_state_payload(
                        local_ip=get_local_ip(),
                        global_ws_url=getattr(self.global_tunnel, "wss_url", ""),
                    )
                    vlc_payload["pc_locked"] = True
                    await self._push_vlc_cinema_to_phones(vlc_payload)
                    asyncio.create_task(self._publish_firebase_endpoints(force=True))
                await self._send_encrypted(
                    websocket,
                    device_id,
                    {"action": "control_ack", "ok": ok, "message": msg},
                )
            elif cmd in ("play", "pause", "toggle_pause", "seek", "stop"):
                await asyncio.to_thread(self.vlc_cinema.send_command, cmd, payload.get("val"))
                if not self.vlc_cinema.state in ("playing", "paused"):
                    await asyncio.sleep(1.0)
                await asyncio.to_thread(self.vlc_cinema.poll_vlc_sync)
                vlc_payload = self.vlc_cinema.build_state_payload(
                    local_ip=get_local_ip(),
                    global_ws_url=getattr(self.global_tunnel, "wss_url", ""),
                )
                vlc_payload["pc_locked"] = await asyncio.to_thread(
                    is_windows_workstation_locked
                )
                await self._push_vlc_cinema_to_phones(vlc_payload)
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

            self.transfer_server.save_dir.mkdir(parents=True, exist_ok=True)
            dest = self.transfer_server.save_dir / safe_name
            if dest.exists():
                stem, suf = dest.stem, dest.suffix
                found_unique = False
                for idx in range(1, 500):
                    cand = self.transfer_server.save_dir / f"{stem}_{idx}{suf}"
                    if not cand.exists():
                        dest = cand
                        found_unique = True
                        break
                if not found_unique:
                    dest = self.transfer_server.save_dir / f"{stem}_{secrets.token_hex(4)}{suf}"

            await asyncio.to_thread(dest.write_bytes, raw_bytes)

            cb_img_b64 = preview_b64 or (data_b64 if not safe_name.lower().endswith(".pdf") else "")
            copied_cb = False
            if copy_clipboard and cb_img_b64:
                cb_ok, _ = await asyncio.to_thread(set_clipboard_image_b64, cb_img_b64)
                copied_cb = bool(cb_ok)
                if copied_cb:
                    self._clipboard_img_suppress_until = time.monotonic() + 1.5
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
                    "pc_id": self.security.get_pc_id(),
                    "pc_name": self.security.identity.get("device_name", "PC"),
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
            ok, msg = await asyncio.to_thread(set_clipboard_text, text)
            if ok:
                self._last_clipboard_text = text
                cb_cls = self.adaptive_ai.ml.clipboard_intent.classify(text)
                if cb_cls.get("auto_clear_sec", 0) > 0:
                    self._schedule_secret_clipboard_autoclear(
                        text, delay_sec=int(cb_cls["auto_clear_sec"])
                    )
                else:
                    sug = self.adaptive_ai.register_smart_suggestion(text=text)
                    if sug is not None:
                        sup_s, _ = self.adaptive_ai.should_suppress_popup(is_call=False, is_otp=False)
                        if not sup_s:
                            self.notifications.show_notification(
                                app_name="Smart Assistant",
                                title=sug["label"],
                                text=sug["target"][:140],
                                can_reply=False,
                            )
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

        if action == "control_ack":
            return

        await self._send_encrypted(
            websocket,
            device_id,
            {
                "action": "error",
                "message": f"Unknown command: {action}",
            },
        )

    @staticmethod
    async def _send_http_json_response(
        write_fn,
        status: int,
        data: dict,
        *,
        keep_alive: bool = False,
    ) -> None:
        reason = {
            200: "OK",
            201: "Created",
            400: "Bad Request",
            401: "Unauthorized",
            403: "Forbidden",
            404: "Not Found",
            405: "Method Not Allowed",
            409: "Conflict",
            429: "Too Many Requests",
            500: "Internal Server Error",
            503: "Service Unavailable",
        }.get(status, "OK")
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        conn_val = "keep-alive" if keep_alive else "close"
        hdr = (
            f"HTTP/1.1 {status} {reason}\r\n"
            f"Content-Type: application/json; charset=utf-8\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Cache-Control: no-store\r\n"
            f"Access-Control-Allow-Origin: *\r\n"
            f"Connection: {conn_val}\r\n\r\n"
        ).encode("ascii")
        await write_fn(hdr + body)

    def _authenticate_http_request(
        self,
        method: str,
        path_only: str,
        query: dict[str, list[str]],
        headers: dict[str, str],
        peer_ip: str,
        required_scope: str = "",
    ) -> tuple[bool, int, str, str]:
        if headers.get("x-ac-device") or headers.get("x-ac-sig"):
            eff_ip = effective_client_ip(peer_ip, headers)
            ok, dev_id, msg = self.security.verify_http_hmac(
                method, path_only, headers, peer_ip=eff_ip
            )
            if ok:
                return True, 200, dev_id, "OK"
            code = 429 if "rate limited" in msg.lower() else 401
            return False, code, dev_id, msg

        if required_scope:
            tok = (query.get("token") or [""])[0]
            if not tok:
                return False, 401, "", "Missing authentication token or HMAC headers"
            ok_tok, dev_id, msg = self.security.verify_scoped_token(tok, required_scope)
            if ok_tok:
                return True, 200, dev_id, "OK"
            return False, 403, dev_id, msg

        return False, 401, "", "Missing HMAC authentication headers"

    @staticmethod
    async def _read_http_body_bytes(
        reader: asyncio.StreamReader,
        headers: dict[str, str],
        max_bytes: int = 262144,
    ) -> bytes:
        te = headers.get("transfer-encoding", "").lower()
        if "chunked" in te:
            buf = bytearray()
            while True:
                line = await asyncio.wait_for(reader.readline(), timeout=15.0)
                if not line:
                    break
                sz_str = line.decode("ascii", errors="ignore").split(";", 1)[0].strip()
                if not sz_str:
                    continue
                sz = int(sz_str, 16)
                if sz == 0:
                    # Consume trailing CRLF
                    await asyncio.wait_for(reader.readline(), timeout=5.0)
                    break
                if len(buf) + sz > max_bytes:
                    raise ValueError("Request body too large")
                chunk = await asyncio.wait_for(reader.readexactly(sz), timeout=30.0)
                buf.extend(chunk)
                await asyncio.wait_for(reader.readline(), timeout=5.0)
            return bytes(buf)

        clen_raw = headers.get("content-length", "").strip()
        if not clen_raw:
            return b""
        try:
            clen = int(clen_raw)
            if clen < 0:
                raise ValueError("Invalid Content-Length header")
        except ValueError as exc:
            raise ValueError("Invalid Content-Length header") from exc
        if clen == 0:
            return b""
        if clen > max_bytes:
            raise ValueError("Request body too large")
        return await asyncio.wait_for(reader.readexactly(clen), timeout=30.0)

    async def _handle_gateway_upload(
        self,
        raw_target: str,
        headers: dict[str, str],
        reader: asyncio.StreamReader,
        write_fn,
        peer_ip: str,
        keep_alive: bool,
        resume_read_fn=None,
    ) -> bool:
        parsed = urllib.parse.urlsplit(raw_target)
        query = urllib.parse.parse_qs(parsed.query)
        ok_auth, status_c, _, err_msg = self._authenticate_http_request(
            headers.get(":method", "POST"),
            parsed.path,
            query,
            headers,
            peer_ip,
            required_scope="files",
        )
        if not ok_auth:
            await self._send_http_json_response(
                write_fn, status_c, {"ok": False, "error": err_msg}, keep_alive=False
            )
            return False

        if not self._is_feature_enabled("file_sharing"):
            await self._send_http_json_response(
                write_fn, 403, {"ok": False, "error": "File Sharing is OFF in Settings"}, keep_alive=False
            )
            return False

        clen_raw = headers.get("content-length", "").strip()
        clen = 0
        if clen_raw:
            try:
                clen = int(clen_raw)
                if clen < 0:
                    raise ValueError("Negative Content-Length")
            except ValueError:
                await self._send_http_json_response(
                    write_fn,
                    400,
                    {"ok": False, "error": "Invalid Content-Length header"},
                    keep_alive=False,
                )
                return False

        raw_q_name = (query.get("name") or [""])[0]
        raw_hdr_name = headers.get("x-file-name", "")
        raw_name = raw_q_name or (urllib.parse.unquote(raw_hdr_name) if raw_hdr_name else "")
        te = headers.get("transfer-encoding", "").lower()
        if clen <= 0 and "chunked" not in te:
            await self._send_http_json_response(
                write_fn,
                400,
                {"ok": False, "error": "Missing positive Content-Length or chunked Transfer-Encoding"},
                keep_alive=False,
            )
            return False
        raw_dir = (query.get("dir") or [""])[0]
        if raw_dir:
            safe_ok, dir_path, path_err = is_safe_pc_path(raw_dir)
            if not safe_ok or dir_path is None:
                await self._send_http_json_response(
                    write_fn, 403, {"ok": False, "error": path_err}, keep_alive=False
                )
                return False
            dir_path.mkdir(parents=True, exist_ok=True)
            save_dir = dir_path
        else:
            save_dir = get_default_save_dir()

        import shutil as _shutil
        try:
            free_bytes = _shutil.disk_usage(save_dir).free
            if clen > 0 and free_bytes < (clen + 16 * 1024 * 1024):
                await self._send_http_json_response(
                    write_fn,
                    507,
                    {"ok": False, "error": "Insufficient disk space on PC"},
                    keep_alive=False,
                )
                return False
            if free_bytes < (16 * 1024 * 1024):
                await self._send_http_json_response(
                    write_fn,
                    507,
                    {"ok": False, "error": "Insufficient disk space on PC"},
                    keep_alive=False,
                )
                return False
        except OSError:
            pass

        if headers.get("expect", "").strip().lower() == "100-continue":
            await write_fn(b"HTTP/1.1 100 Continue\r\n\r\n")

        clean_name = sanitize_filename(raw_name, 1)
        dest_path = unique_destination_path(save_dir, clean_name)
        part_path = dest_path.with_name(f"{dest_path.name}.part.{secrets.token_hex(4)}")
        written = 0
        t_start = time.perf_counter()

        chunk_error_msg = ""
        try:
            with open(part_path, "wb") as fh:
                if "chunked" in te:
                    while True:
                        line = await asyncio.wait_for(reader.readline(), timeout=30.0)
                        if resume_read_fn is not None:
                            resume_read_fn()
                        if not line:
                            break
                        sz_str = line.decode("ascii", errors="ignore").split(";", 1)[0].strip()
                        if not sz_str:
                            continue
                        try:
                            sz = int(sz_str, 16)
                        except ValueError:
                            chunk_error_msg = "Malformed chunk size"
                            break
                        if sz < 0:
                            chunk_error_msg = "Negative chunk size"
                            break
                        if sz == 0:
                            await asyncio.wait_for(reader.readline(), timeout=5.0)
                            if resume_read_fn is not None:
                                resume_read_fn()
                            break
                        try:
                            if _shutil.disk_usage(save_dir).free < (sz + 8 * 1024 * 1024):
                                raise OSError(28, "Insufficient disk space during upload")
                        except OSError as disk_exc:
                            if getattr(disk_exc, "errno", None) == 28:
                                raise
                        rem = sz
                        while rem > 0:
                            piece = await asyncio.wait_for(
                                reader.read(min(512 * 1024, rem)), timeout=60.0
                            )
                            if resume_read_fn is not None:
                                resume_read_fn()
                            if not piece:
                                raise EOFError("Unexpected EOF during chunked upload")
                            await asyncio.to_thread(fh.write, piece)
                            written += len(piece)
                            rem -= len(piece)
                        await asyncio.wait_for(reader.readline(), timeout=5.0)
                        if resume_read_fn is not None:
                            resume_read_fn()
                elif clen > 0:
                    rem = clen
                    while rem > 0:
                        piece = await asyncio.wait_for(
                            reader.read(min(512 * 1024, rem)), timeout=60.0
                        )
                        if resume_read_fn is not None:
                            resume_read_fn()
                        if not piece:
                            raise EOFError("Unexpected EOF during upload")
                        await asyncio.to_thread(fh.write, piece)
                        written += len(piece)
                        rem -= len(piece)
            if chunk_error_msg:
                try:
                    part_path.unlink(missing_ok=True)
                except Exception:
                    pass
                await self._send_http_json_response(
                    write_fn,
                    400,
                    {"ok": False, "error": chunk_error_msg},
                    keep_alive=False,
                )
                return False
            os.replace(part_path, dest_path)
        except Exception as exc:
            try:
                part_path.unlink(missing_ok=True)
            except Exception:
                pass
            err_status = 507 if getattr(exc, "errno", None) == 28 else 500
            try:
                await self._send_http_json_response(
                    write_fn, err_status, {"ok": False, "error": f"Upload failed: {exc}"}, keep_alive=False
                )
            except Exception:
                pass
            return False
        finally:
            if resume_read_fn is not None:
                try:
                    resume_read_fn()
                except Exception:
                    pass

        await self._send_http_json_response(
            write_fn,
            201,
            {"ok": True, "path": str(dest_path), "name": dest_path.name, "size": written},
            keep_alive=keep_alive,
        )

        # Non-blocking Windows notification + transfer popup completion feedback
        try:
            elapsed = max(0.001, time.perf_counter() - t_start)
            avg_mbs = (written / (1024 * 1024)) / elapsed
            via_cf = bool(headers.get("cf-connecting-ip") or headers.get("x-forwarded-for"))
            ch_label = "Global Cloud (HTTPS)" if via_cf else "Local HTTP Gateway"
            self.transfer_server.popup.finish_batch(
                batch_id=f"gw-{int(time.time() * 1000)}",
                files_received=1,
                total_bytes=written,
                avg_speed_mbs=avg_mbs,
                save_dir=str(save_dir),
                direction="receive",
                channel_mode=ch_label,
                elapsed_sec=elapsed,
            )
            size_lbl = (
                f"{written / (1024 * 1024):.1f} MB"
                if written >= 1024 * 1024
                else f"{max(1, written // 1024)} KB"
            )
            self.notifications.show_notification(
                app_name="File Transfer",
                title=f"Received: {dest_path.name}",
                text=f"Saved to {save_dir.name or str(save_dir)} ({size_lbl})",
                can_reply=False,
            )
        except Exception:
            pass
        return keep_alive

    async def _handle_gateway_unlock(
        self,
        method: str,
        path_only: str,
        headers: dict[str, str],
        body_bytes: bytes,
        peer_ip: str,
        write_fn,
        keep_alive: bool,
    ) -> bool:
        ok_auth, status_c, dev_id, err_msg = self._authenticate_http_request(
            method, path_only, {}, headers, peer_ip, required_scope=""
        )
        if not ok_auth:
            await self._send_http_json_response(
                write_fn, status_c, {"ok": False, "error": err_msg}, keep_alive=False
            )
            return False

        try:
            body_json = json.loads(body_bytes.decode("utf-8")) if body_bytes else {}
            if not isinstance(body_json, dict):
                body_json = {}
        except Exception:
            await self._send_http_json_response(
                write_fn, 400, {"ok": False, "error": "Invalid JSON body"}, keep_alive=keep_alive
            )
            return keep_alive

        # Proxy request to Session 0 AllConnectUnlockService on 127.0.0.1:8769 with fresh HMAC
        key = self.security.get_hmac_key(dev_id)
        if key is None:
            await self._send_http_json_response(
                write_fn, 401, {"ok": False, "error": "Device key unavailable"}, keep_alive=False
            )
            return False

        def _forward_to_unlock_service() -> tuple[int, dict]:
            from security import compute_hmac_sig_b64

            fwd_ts = str(int(time.time()))
            fwd_nonce = secrets.token_urlsafe(12)
            fwd_sig = compute_hmac_sig_b64(key, "POST", "/unlock", dev_id, fwd_ts, fwd_nonce)
            raw_body = json.dumps(body_json, ensure_ascii=False).encode("utf-8")
            req = urllib.request.Request(
                "http://127.0.0.1:8769/unlock",
                data=raw_body,
                method="POST",
                headers={
                    "Content-Type": "application/json",
                    "X-AC-Device": dev_id,
                    "X-AC-Ts": fwd_ts,
                    "X-AC-Nonce": fwd_nonce,
                    "X-AC-Sig": fwd_sig,
                },
            )
            try:
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                with opener.open(req, timeout=6.0) as resp:
                    return resp.status, json.loads(resp.read().decode("utf-8"))
            except urllib.error.HTTPError as e:
                try:
                    return e.code, json.loads(e.read().decode("utf-8"))
                except Exception:
                    return e.code, {"ok": False, "error": str(e)}
            except Exception as exc:
                return 503, {"ok": False, "error": f"Unlock service unavailable: {exc}"}

        st_code, unlock_resp = await asyncio.to_thread(_forward_to_unlock_service)
        if st_code == 200 and unlock_resp.get("ok") and body_json.get("mode", "hmac_unlock") == "hmac_unlock":
            await asyncio.sleep(0.25)
        pc_locked = await asyncio.to_thread(is_windows_workstation_locked)
        unlock_resp["pc_locked"] = pc_locked
        await self._send_http_json_response(
            write_fn, st_code, unlock_resp, keep_alive=keep_alive
        )
        return keep_alive

    async def _handle_gateway_http(
        self,
        method: str,
        raw_target: str,
        headers: dict[str, str],
        reader: asyncio.StreamReader,
        write_fn,
        peer_ip: str,
        resume_read_fn=None,
    ) -> bool:
        keep_alive = headers.get("connection", "").lower() != "close"
        parsed = urllib.parse.urlsplit(raw_target)
        path_only = parsed.path
        query = urllib.parse.parse_qs(parsed.query)

        if path_only in ("/files/upload", "/files/upload/"):
            headers_with_method = dict(headers)
            headers_with_method[":method"] = method
            return await self._handle_gateway_upload(
                raw_target,
                headers_with_method,
                reader,
                write_fn,
                peer_ip,
                keep_alive,
                resume_read_fn=resume_read_fn,
            )

        # Read request body cleanly for non-upload HTTP endpoints (POST /unlock, /auth/token, etc.)
        try:
            body_bytes = await self._read_http_body_bytes(reader, headers, max_bytes=262144)
        except Exception as exc:
            await self._send_http_json_response(
                write_fn, 400, {"ok": False, "error": str(exc)}, keep_alive=False
            )
            return False

        if method == "GET" and path_only == "/health":
            pc_locked = await asyncio.to_thread(is_windows_workstation_locked)
            await self._send_http_json_response(
                write_fn,
                200,
                {
                    "ok": True,
                    "gateway": 2,
                    "pc_id": self.security.get_pc_id(),
                    "pc_name": str(self.security.identity.get("device_name", "")),
                    "pc_locked": pc_locked,
                },
                keep_alive=keep_alive,
            )
            return keep_alive

        if path_only == "/auth/token" and method == "POST":
            ok_auth, status_c, dev_id, err_msg = self._authenticate_http_request(
                method, path_only, query, headers, peer_ip, required_scope=""
            )
            if not ok_auth:
                await self._send_http_json_response(
                    write_fn, status_c, {"ok": False, "error": err_msg}, keep_alive=False
                )
                return False
            try:
                req_j = json.loads(body_bytes.decode("utf-8")) if body_bytes else {}
            except Exception:
                req_j = {}
            scope = str(req_j.get("scope", "cinema")).strip()
            target = str(req_j.get("target", ""))
            max_ttl = 14400 if scope.lower() == "cinema" else 3600
            try:
                raw_ttl = int(req_j.get("ttl", 900) or 900)
            except (ValueError, TypeError):
                raw_ttl = 900
            ttl = min(max_ttl, max(60, raw_ttl))
            tok = self.security.mint_scoped_token(dev_id, scope=scope, target=target, ttl_seconds=ttl)
            await self._send_http_json_response(
                write_fn, 200, {"ok": True, "token": tok, "expires_in": ttl}, keep_alive=keep_alive
            )
            return keep_alive

        if path_only == "/unlock" and method == "POST":
            return await self._handle_gateway_unlock(
                method, path_only, headers, body_bytes, peer_ip, write_fn, keep_alive
            )

        if path_only.startswith("/cinema/"):
            return await self.vlc_cinema.handle_ws_http_request(
                method,
                raw_target,
                headers,
                write_fn,
                hmac_verifier=lambda m, p, h: self.security.verify_http_hmac(
                    m, p, h, peer_ip=effective_client_ip(peer_ip, h)
                )[0],
                keep_alive=keep_alive,
            )

        if path_only.startswith("/files/"):
            ok_auth, status_c, _, err_msg = self._authenticate_http_request(
                method, path_only, query, headers, peer_ip, required_scope="files"
            )
            if not ok_auth:
                await self._send_http_json_response(
                    write_fn, status_c, {"ok": False, "error": err_msg}, keep_alive=False
                )
                return False
            if not self._is_feature_enabled("file_sharing"):
                await self._send_http_json_response(
                    write_fn, 403, {"ok": False, "error": "File Sharing is OFF in Settings"}, keep_alive=keep_alive
                )
                return keep_alive

            if path_only == "/files/roots" and method == "GET":
                roots = await asyncio.to_thread(self._list_pc_roots)
                await self._send_http_json_response(
                    write_fn, 200, {"ok": True, "roots": roots}, keep_alive=keep_alive
                )
                return keep_alive

            if path_only == "/files/list" and method == "GET":
                raw_p = (query.get("path") or [""])[0]
                if raw_p:
                    safe_ok, resolved_p, p_err = is_safe_pc_path(raw_p)
                    if not safe_ok or resolved_p is None:
                        await self._send_http_json_response(
                            write_fn, 403, {"ok": False, "error": p_err}, keep_alive=keep_alive
                        )
                        return keep_alive
                    raw_p = str(resolved_p)
                listing = await asyncio.to_thread(self._list_pc_directory, raw_p)
                await self._send_http_json_response(
                    write_fn, 200 if listing.get("ok") else 404, listing, keep_alive=keep_alive
                )
                return keep_alive

            if path_only == "/files/download" and method in ("GET", "HEAD"):
                raw_p = (query.get("path") or [""])[0]
                safe_ok, resolved_p, p_err = is_safe_pc_path(raw_p)
                if not safe_ok or resolved_p is None:
                    await self._send_http_json_response(
                        write_fn, 403, {"ok": False, "error": p_err}, keep_alive=keep_alive
                    )
                    return keep_alive
                if not resolved_p.is_file():
                    await self._send_http_json_response(
                        write_fn, 404, {"ok": False, "error": "File not found"}, keep_alive=keep_alive
                    )
                    return keep_alive
                return await self.vlc_cinema._serve_range_file(
                    write_fn,
                    resolved_p,
                    method,
                    headers.get("range", ""),
                    is_video=False,
                    keep_alive=keep_alive,
                )

        await self._send_http_json_response(
            write_fn, 404, {"ok": False, "error": "Endpoint not found"}, keep_alive=False
        )
        return False

    async def _authenticate_ws_stream(
        self, websocket: websockets.ServerConnection, req_path: str
    ) -> tuple[bool, str]:
        parsed = urllib.parse.urlsplit(req_path)
        query = urllib.parse.parse_qs(parsed.query)
        req = getattr(websocket, "request", None)
        raw_hdrs = getattr(req, "headers", None) or {}
        headers = {str(k).lower(): str(v) for k, v in raw_hdrs.items()}
        if not headers.get("x-ac-device") and query.get("device_id"):
            headers["x-ac-device"] = (query.get("device_id") or [""])[0]
            headers["x-ac-ts"] = (query.get("ts") or [""])[0]
            headers["x-ac-nonce"] = (query.get("nonce") or [""])[0]
            headers["x-ac-sig"] = (query.get("sig") or [""])[0]
        remote = getattr(websocket, "remote_address", None)
        raw_ip = str(remote[0]) if isinstance(remote, tuple) and remote else ""
        peer_ip = effective_client_ip(raw_ip, headers)
        ok, _, dev_id, _ = self._authenticate_http_request(
            "GET", parsed.path, query, headers, peer_ip, required_scope="stream"
        )
        return ok, dev_id

    async def _handle_binary_mirror_ws(
        self, websocket: websockets.ServerConnection, req_path: str
    ) -> None:
        ok, dev_id = await self._authenticate_ws_stream(websocket, req_path)
        if not ok:
            await websocket.close(code=4001, reason="Unauthorized stream")
            return
        if not self._is_feature_enabled("remote_pc_on_phone"):
            await websocket.close(code=4003, reason="Feature disabled")
            return

        is_global = self._is_global_connection(websocket)
        # Adaptive tiers: (max_width, jpeg_quality, min_interval_sec)
        tiers = (
            (1280, 62, 0.05),
            (1024, 52, 0.08),
            (854, 45, 0.11),
            (640, 38, 0.15),
        )
        tier_idx = 1 if is_global else 0
        last_digest = b""
        last_sent_at = 0.0
        prev_w, prev_h = 0, 0
        send_times: deque[float] = deque()
        ack_event = asyncio.Event()
        max_inflight = 2
        closed_by_reader = False

        async def _ack_reader() -> None:
            nonlocal tier_idx, closed_by_reader
            try:
                async for msg in websocket:
                    if isinstance(msg, str) and msg == "a":
                        if send_times:
                            rtt_ms = (time.monotonic() - send_times.popleft()) * 1000.0
                            if rtt_ms > 220.0 and tier_idx < len(tiers) - 1:
                                tier_idx += 1
                            elif rtt_ms < 95.0 and tier_idx > (1 if is_global else 0):
                                tier_idx -= 1
                        ack_event.set()
            except (websockets.exceptions.ConnectionClosed, asyncio.CancelledError):
                pass
            finally:
                closed_by_reader = True
                ack_event.set()

        ack_task = asyncio.create_task(_ack_reader())
        try:
            while not closed_by_reader:
                if not self._is_feature_enabled("remote_pc_on_phone"):
                    await websocket.close(code=4003, reason="Feature disabled")
                    break
                t0 = time.monotonic()
                if len(send_times) >= max_inflight:
                    oldest_age = time.monotonic() - send_times[0]
                    if oldest_age >= 2.5:
                        send_times.clear()
                    else:
                        ack_event.clear()
                        wait_s = max(0.01, min(0.25, 2.5 - oldest_age))
                        try:
                            await asyncio.wait_for(ack_event.wait(), timeout=wait_s)
                        except asyncio.TimeoutError:
                            pass
                        continue

                max_w, qual, min_int = tiers[tier_idx]
                _, w, h, jpg_bytes = await asyncio.to_thread(
                    capture_screen_jpeg, max_width=max_w, quality=qual
                )
                digest = hashlib.blake2b(jpg_bytes, digest_size=16).digest()
                now = time.monotonic()
                if digest != last_digest or (now - last_sent_at) >= 1.5:
                    last_digest = digest
                    last_sent_at = now
                    if (w, h) != (prev_w, prev_h):
                        prev_w, prev_h = w, h
                        await websocket.send(json.dumps({"type": "mirror_meta", "w": w, "h": h}))
                    send_times.append(time.monotonic())
                    await websocket.send(jpg_bytes)
                elapsed = time.monotonic() - t0
                if elapsed < min_int:
                    await asyncio.sleep(min_int - elapsed)
        except (websockets.exceptions.ConnectionClosed, asyncio.CancelledError):
            pass
        finally:
            ack_task.cancel()
            try:
                await ack_task
            except asyncio.CancelledError:
                pass

    async def _handle_binary_webcam_ws(
        self, websocket: websockets.ServerConnection, req_path: str
    ) -> None:
        ok, dev_id = await self._authenticate_ws_stream(websocket, req_path)
        if not ok:
            await websocket.close(code=4001, reason="Unauthorized stream")
            return
        if not self._is_feature_enabled("phone_camera"):
            await websocket.close(code=4003, reason="Feature disabled")
            return

        parsed_wc = urllib.parse.urlsplit(req_path)
        wc_query = urllib.parse.parse_qs(parsed_wc.query)
        try:
            sensor_orient = int((wc_query.get("orient") or ["0"])[0] or 0)
        except Exception:
            sensor_orient = 0
        self._active_webcam_ws = websocket
        self._vcam_phone_streaming = True
        self.phone_state["vcam_active"] = True
        try:
            async for msg in websocket:
                if not self._is_feature_enabled("phone_camera"):
                    await websocket.close(code=4003, reason="Feature disabled")
                    break
                if isinstance(msg, str):
                    try:
                        ctrl = json.loads(msg)
                        if isinstance(ctrl, dict) and "sensor_orientation" in ctrl:
                            sensor_orient = int(ctrl.get("sensor_orientation", 0) or 0)
                    except Exception:
                        pass
                elif isinstance(msg, bytes):
                    if not msg:
                        continue
                    if not self._vcam_busy:
                        self._vcam_busy = True
                        try:
                            await asyncio.to_thread(
                                self.vcam.push_jpeg_frame, msg, sensor_orient
                            )
                        finally:
                            self._vcam_busy = False
                    try:
                        await websocket.send("a")
                    except Exception:
                        pass
        except (websockets.exceptions.ConnectionClosed, asyncio.CancelledError):
            pass
        finally:
            if self._active_webcam_ws is websocket:
                self._active_webcam_ws = None
                self._vcam_phone_streaming = False
                self.phone_state["vcam_active"] = False

    async def _handle_binary_phone_screen_ws(
        self, websocket: websockets.ServerConnection, req_path: str
    ) -> None:
        ok, _ = await self._authenticate_ws_stream(websocket, req_path)
        if not ok:
            await websocket.close(code=4001, reason="Unauthorized stream")
            return
        if not self._is_feature_enabled("remote_phone_on_pc"):
            await websocket.close(code=4003, reason="Feature disabled")
            return

        parsed_sc = urllib.parse.urlsplit(req_path)
        sc_query = urllib.parse.parse_qs(parsed_sc.query)
        try:
            cur_w = int((sc_query.get("w") or ["0"])[0] or 0)
            cur_h = int((sc_query.get("h") or ["0"])[0] or 0)
        except Exception:
            cur_w, cur_h = 0, 0

        self._active_phone_screen_ws = websocket
        try:
            async for msg in websocket:
                if not self._is_feature_enabled("remote_phone_on_pc"):
                    await websocket.close(code=4003, reason="Feature disabled")
                    break
                if isinstance(msg, str):
                    try:
                        meta = json.loads(msg)
                        if isinstance(meta, dict):
                            nw = int(meta.get("w", cur_w) or 0)
                            nh = int(meta.get("h", cur_h) or 0)
                            if nw > 0 and nh > 0:
                                cur_w, cur_h = nw, nh
                    except Exception:
                        pass
                elif isinstance(msg, bytes):
                    if not msg:
                        continue
                    was_active = self.screen_cast_active
                    dims_changed = (cur_w > 0 and cur_h > 0) and (
                        cur_w != self.screen_width or cur_h != self.screen_height
                    )
                    self.screen_cast_active = True
                    if cur_w > 0 and cur_h > 0:
                        self.screen_width = cur_w
                        self.screen_height = cur_h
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
                        await self._broadcast_screen_data(msg)
                    self._mirror_fps_count += 1
                    self._mirror_bytes_sum += len(msg)
                    now_m = time.monotonic()
                    dt_m = now_m - self._mirror_fps_window_start
                    if dt_m >= 1.0:
                        self.mirror_live_fps = self._mirror_fps_count / dt_m
                        self.mirror_live_bitrate_mbps = (self._mirror_bytes_sum * 8.0) / (dt_m * 1_000_000.0)
                        self._mirror_fps_window_start = now_m
                        self._mirror_fps_count = 0
                        self._mirror_bytes_sum = 0
                    try:
                        await websocket.send("a")
                    except Exception:
                        pass
        except (websockets.exceptions.ConnectionClosed, asyncio.CancelledError):
            pass
        finally:
            if self._active_phone_screen_ws is websocket:
                self._active_phone_screen_ws = None
                if self.screen_cast_active or self.phone_state.get("screen_cast_active"):
                    self.screen_cast_active = False
                    self.phone_state["screen_cast_active"] = False
                    try:
                        await self._broadcast_screen_data(
                            json.dumps({"type": "screen_state", "active": False})
                        )
                    except Exception:
                        pass

    async def _apply_toggle_side_effects(self, feature: str, enabled: bool) -> None:
        if feature == "clipboard_sync" and enabled:
            cb_ok, current_text = await asyncio.to_thread(get_clipboard_text)
            if cb_ok and current_text:
                self._last_clipboard_text = current_text
        if feature == "companion_side_panel" and not enabled:
            self.companion_panel.hide()
        if feature == "remote_pc_on_phone" and not enabled:
            for active_id in list(self._pc_screen_tasks.keys()):
                await self._stop_pc_screen_stream(
                    active_id, notify=True, reason="PC Screen on Phone turned OFF"
                )
        if feature == "remote_phone_on_pc" and not enabled and self.screen_cast_active:
            await self._forward_to_phone(
                {"action": "phone_control", "command": "stop_screen_cast"}
            )
        if feature == "universal_input" and not enabled:
            self.universal_input.set_active(False)
        if feature == "proximity_auto_lock" and not enabled:
            self._cancel_proximity_lock()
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
            self._last_vlc_cinema_sig = (False, "stopped", "", "", (), 0, False, False)
            await self._push_vlc_cinema_to_phones(
                {"action": "vlc_cinema_state", "active": False, "state": "stopped"}
            )
        if feature == "remote_pc_unlock":
            await asyncio.to_thread(self._sync_unlock_config_to_programdata, enabled)

    async def _perform_unpair_cleanup(self, notify_phone: bool = True) -> None:
        if notify_phone:
            try:
                await self._forward_to_phone({"action": "unpaired"})
                await asyncio.sleep(0.08)
            except Exception:
                pass
        for dev_id in list(self.connected_clients.keys()):
            ws = self.connected_clients.get(dev_id)
            if ws is not None:
                try:
                    await ws.close(code=4000, reason="Unpaired")
                except Exception:
                    pass
            self.transfer_keys.remove_device(dev_id)
        for dev_id in list(self.security.paired_devices.keys()):
            self.transfer_keys.remove_device(dev_id)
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
        self.phone_contacts = []
        self.phone_call_log = []
        self.notifications.clear_history()
        self.phone_state["phone_name"] = "Android Phone"
        self.phone_state["bluetooth_connected"] = False
        self.phone_state["bt_call_audio_ready"] = False
        self.phone_state["bt_pc_in_range"] = False
        self.phone_state["phone_bt_mac"] = ""
        self.phone_state["phone_bt_name"] = ""
        self.phone_state["wallpaper_b64"] = ""
        self.phone_state["wallpaper_hash"] = ""
        self.phone_state["wifi_connected"] = False
        self.phone_state["hotspot_enabled"] = False
        self.phone_state["network_bars"] = 0
        self.phone_state["network_type"] = ""
        self.phone_state["battery_percent"] = 0
        self.phone_state["capabilities"] = {}
        self._bt_onboarding_verified = False
        self.active_call = self._default_active_call()
        try:
            self.bt_audio.set_paired_phone_bt(mac="", name="")
            self.call_audio.stop()
        except Exception:
            pass
        self.phone_media_state["has_session"] = False
        self.phone_media_state["is_playing"] = False
        self.phone_media_state["title"] = ""
        self.phone_media_state["artist"] = ""
        for p in (
            BASE_DIR / "unlock_enrollment_staging.json",
            Path(r"C:\ProgramData\AllConnect\unlock\unlock_devices.json"),
            self._bt_state_path,
        ):
            try:
                if p.is_file():
                    p.unlink()
            except Exception as exc:
                print(f"[UNPAIR] Could not remove {p}: {exc}")
        try:
            def _notify_unlock_unpair():
                req = urllib.request.Request(
                    "http://127.0.0.1:8769/internal/unpair-cleanup",
                    data=b"{}",
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=3):
                    pass
            await asyncio.to_thread(_notify_unlock_unpair)
        except Exception:
            pass
        print("[UNPAIR] Phone unpaired and pairing data cleared.")

    async def _connection_handler(self, websocket: websockets.ServerConnection) -> None:
        if getattr(websocket, "_gw_mode", None) == "http":
            return
        req = getattr(websocket, "request", None)
        req_path = str(getattr(req, "path", "/") if req is not None else "/")
        raw_ws_hdrs = getattr(req, "headers", None) or {}
        ws_headers = {str(k).lower(): str(v) for k, v in raw_ws_hdrs.items()}
        if req_path.startswith("/transfer"):
            await self.transfer_server.handle_ws_transfer(websocket)
            return
        if req_path.startswith("/screen_viewer"):
            await self._handle_screen_viewer(websocket)
            return
        if req_path.startswith("/stream/mirror"):
            await self._handle_binary_mirror_ws(websocket, req_path)
            return
        if req_path.startswith("/stream/webcam"):
            await self._handle_binary_webcam_ws(websocket, req_path)
            return
        if req_path.startswith("/stream/phone_screen"):
            await self._handle_binary_phone_screen_ws(websocket, req_path)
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

                    remote = getattr(websocket, "remote_address", None)
                    raw_ip = str(remote[0]) if isinstance(remote, tuple) and remote else ""
                    peer_ip = effective_client_ip(raw_ip, ws_headers)
                    blocked, rem = self.security.rate_limiter.is_blocked(peer_ip)
                    if blocked:
                        await websocket.send(
                            json.dumps({"type": "pair_response", "ok": False, "message": f"Too many attempts. Retry in {rem}s"})
                        )
                        continue
                    ok, status_msg = self.security.complete_pairing(
                        phone_id=phone_id,
                        phone_name=phone_name,
                        phone_public_key_b64=phone_pub,
                        submitted_token=token,
                    )
                    if not ok:
                        self.security.rate_limiter.record_failure(peer_ip)
                        await websocket.send(
                            json.dumps({"type": "pair_response", "ok": False, "message": status_msg})
                        )
                        continue
                    self.security.rate_limiter.clear(peer_ip)
                    asyncio.create_task(
                        asyncio.to_thread(self._sync_unlock_after_pairing)
                    )
                    try:
                        st_p = BASE_DIR / "unlock_enrollment_staging.json"
                        if st_p.is_file():
                            st_j = json.loads(st_p.read_text(encoding="utf-8"))
                            if isinstance(st_j, dict):
                                meta = self._collect_unlock_sync_meta()
                                st_j["pc_id"] = meta["pc_id"]
                                st_j["firebase_db_url"] = meta["firebase_db_url"]
                                st_j["cloudflared_exe"] = meta["cloudflared_exe"]
                                st_j["hmac_devices"] = meta["hmac_devices"]
                                st_p.write_text(json.dumps(st_j, indent=2), encoding="utf-8")
                    except Exception:
                        pass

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

                    pc_locked_now = await asyncio.to_thread(is_windows_workstation_locked)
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
                            "pc_locked": pc_locked_now,
                            "adaptive_ai": self.adaptive_ai.get_sync_summary(),
                            "toggles": asdict(self.settings.toggles),
                            "transfer_port": self.transfer_port,
                            "transfer_key": transfer_key,
                            "local_ips": get_all_local_ips(),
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
                    remote = getattr(websocket, "remote_address", None)
                    raw_ip = str(remote[0]) if isinstance(remote, tuple) and remote else ""
                    peer_ip = effective_client_ip(raw_ip, ws_headers)

                    for rk in (peer_ip, phone_id):
                        blocked, rem = self.security.rate_limiter.is_blocked(rk)
                        if blocked:
                            await websocket.send(
                                json.dumps({"type": "auth_response", "ok": False, "message": f"Rate limited. Retry in {rem}s"})
                            )
                            break
                    else:
                        if not self.security.is_trusted_device(phone_id) or not isinstance(packet, dict):
                            self.security.rate_limiter.record_failure(peer_ip)
                            await websocket.send(
                                json.dumps({"type": "auth_response", "ok": False, "message": "Unauthorized device"})
                            )
                            continue

                        try:
                            hello = self.security.decrypt_from_device(phone_id, packet)
                        except (InvalidTag, KeyError, ValueError):
                            if peer_ip:
                                self.security.rate_limiter.record_failure(peer_ip)
                            elif phone_id:
                                self.security.rate_limiter.record_failure(phone_id)
                            await websocket.send(
                                json.dumps({"type": "auth_response", "ok": False, "message": "Encryption verification failed"})
                            )
                            continue

                        now = int(time.time())
                        try:
                            client_ts = int(hello.get("ts", 0) or 0)
                        except (TypeError, ValueError):
                            client_ts = 0
                        if hello.get("action") != "hello" or abs(now - client_ts) > 180:
                            await websocket.send(
                                json.dumps({"type": "auth_response", "ok": False, "message": "Expired authentication packet"})
                            )
                            continue
                        self.security.rate_limiter.clear(peer_ip)
                        self.security.rate_limiter.clear(phone_id)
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
                        self._bt_reconnect_backoff = 20.0
                        if not self.phone_state.get("bt_call_audio_ready"):
                            asyncio.create_task(
                                self.bt_audio.try_reconnect_profile(
                                    str(self.phone_state.get("phone_name", ""))
                                )
                            )
                        transfer_key = self.transfer_keys.get_or_create_key_b64(phone_id)
                        pc_locked_now = await asyncio.to_thread(is_windows_workstation_locked)
                        print(f"[ONLINE via {mode_tag}] Trusted device {phone_id} reconnected!")

                        ack_packet = self.security.encrypt_for_device(
                            phone_id,
                            {
                                "action": "auth_ok",
                                "status": "online",
                                "mode": conn_mode,
                                "pc_id": self.security.get_pc_id(),
                                "pc_name": self.security.identity["device_name"],
                                "pc_bt_mac": self._pc_bt_mac,
                                "pc_bt_name": self._pc_bt_name,
                                "laptop_battery": get_laptop_battery_info(),
                                "pc_locked": pc_locked_now,
                                "toggles": asdict(self.settings.toggles),
                                "transfer_port": self.transfer_port,
                                "transfer_key": transfer_key,
                                "local_ips": get_all_local_ips(),
                                "global_ws_url": self.global_tunnel.wss_url,
                                "firebase_db_url": self.firebase_sync.db_url,
                            },
                        )
                        await websocket.send(
                            json.dumps({"type": "auth_response", "ok": True, "packet": ack_packet})
                        )
                        continue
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

                    try:
                        await self._handle_encrypted_action(
                            websocket, authed_device_id, payload, conn_mode
                        )
                    except (websockets.exceptions.ConnectionClosed, asyncio.CancelledError):
                        raise
                    except Exception as act_exc:
                        act_name = payload.get("action") if isinstance(payload, dict) else "?"
                        print(f"[WS ACTION ERROR] action={act_name}: {act_exc!r}")
                        traceback.print_exc()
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
                    if self.call_audio.is_active:
                        async def _delayed_call_stop() -> None:
                            await asyncio.sleep(10.0)
                            if not self.connected_clients and self.call_audio.is_active:
                                await asyncio.to_thread(self.call_audio.stop)
                                self.phone_state["call_audio_on_pc"] = False
                                self.active_call = self._default_active_call()
                        if self._call_disconnect_stop_task:
                            self._call_disconnect_stop_task.cancel()
                        self._call_disconnect_stop_task = asyncio.create_task(_delayed_call_stop())
                    else:
                        self.phone_state["call_audio_on_pc"] = False
                        self.active_call = self._default_active_call()
                    self.phone_media_state["has_session"] = False
                    self.phone_media_state["is_playing"] = False
                if not self.connected_clients:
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
            limit=8 * 1024 * 1024,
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
        self._master_ai_task = asyncio.create_task(self._master_ai_loop())
        try:
            import additional_packs

            self.plugin_loader.load_all_installed(additional_packs.load_state_map())
        except Exception:
            pass

        srv_ref = self

        class _UnifiedGatewayConnection(websockets.asyncio.server.ServerConnection):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, **kwargs)
                self._sniff_buf = bytearray()
                self._gw_mode: str | None = None
                self._http_reader: asyncio.StreamReader | None = None
                self._http_ready_evt: asyncio.Event | None = None

            def connection_made(self, transport: asyncio.BaseTransport) -> None:
                try:
                    sock = transport.get_extra_info("socket")
                    if sock is not None:
                        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                        sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                except Exception:
                    pass
                self._http_ready_evt = asyncio.Event()
                super().connection_made(transport)

            def _maybe_pause_http_reading(self) -> None:
                try:
                    if (
                        self.transport is not None
                        and not self.transport.is_closing()
                        and self._http_reader is not None
                        and len(getattr(self._http_reader, "_buffer", b"")) > 4 * 1024 * 1024
                    ):
                        self.transport.pause_reading()
                except Exception:
                    pass

            def data_received(self, data: bytes) -> None:
                if self._gw_mode == "ws":
                    super().data_received(data)
                    return
                if self._gw_mode == "http":
                    if self._http_reader is not None:
                        self._http_reader.feed_data(data)
                        self._maybe_pause_http_reading()
                    return

                self._sniff_buf.extend(data)
                if len(self._sniff_buf) > 32768:
                    self._gw_mode = "ws"
                    buf = bytes(self._sniff_buf)
                    self._sniff_buf.clear()
                    super().data_received(buf)
                    if self._http_ready_evt is not None:
                        self._http_ready_evt.set()
                    return

                hdr_end = self._sniff_buf.find(b"\r\n\r\n")
                if hdr_end == -1:
                    return

                raw_hdr = bytes(self._sniff_buf[:hdr_end]).decode("iso-8859-1", errors="replace")
                is_ws = False
                for line in raw_hdr.split("\r\n")[1:]:
                    if ":" in line:
                        k, v = line.split(":", 1)
                        if k.strip().lower() == "upgrade" and "websocket" in v.lower():
                            is_ws = True
                            break

                buf = bytes(self._sniff_buf)
                self._sniff_buf.clear()
                if is_ws:
                    self._gw_mode = "ws"
                    super().data_received(buf)
                    if self._http_ready_evt is not None:
                        self._http_ready_evt.set()
                else:
                    self._gw_mode = "http"
                    self._http_reader = asyncio.StreamReader()
                    self._http_reader.feed_data(buf)
                    self._maybe_pause_http_reading()
                    if self._http_ready_evt is not None:
                        self._http_ready_evt.set()

            def eof_received(self) -> bool | None:
                if self._gw_mode == "http" and self._http_reader is not None:
                    self._http_reader.feed_eof()
                    return False
                return super().eof_received()

            def connection_lost(self, exc: Exception | None) -> None:
                if self._gw_mode == "http":
                    if self._http_reader is not None:
                        try:
                            if getattr(self._http_reader, "_exception", None) is None:
                                if exc is not None:
                                    self._http_reader.set_exception(exc)
                                elif not getattr(self._http_reader, "_eof", False):
                                    self._http_reader.set_exception(
                                        ConnectionResetError("Connection lost")
                                    )
                                else:
                                    self._http_reader.feed_eof()
                        except Exception:
                            pass
                    return
                super().connection_lost(exc)

            async def handshake(
                self,
                process_request=None,
                process_response=None,
                server_header=websockets.asyncio.server.SERVER,
            ) -> None:
                evt = self._http_ready_evt or asyncio.Event()
                wait_evt_task = asyncio.create_task(evt.wait())
                try:
                    await asyncio.wait_for(
                        asyncio.wait(
                            [wait_evt_task, self.connection_lost_waiter],
                            return_when=asyncio.FIRST_COMPLETED,
                        ),
                        timeout=10.0,
                    )
                finally:
                    if not wait_evt_task.done():
                        wait_evt_task.cancel()

                if self._gw_mode == "http" and self._http_reader is not None:
                    peer = self.transport.get_extra_info("peername") if self.transport else None
                    peer_ip = str(peer[0]) if isinstance(peer, tuple) and peer else ""

                    async def write_fn(chunk: bytes) -> None:
                        if self.transport is None or self.transport.is_closing():
                            raise ConnectionResetError("Transport closing")
                        self.transport.write(chunk)
                        await self.drain()

                    def resume_read_fn() -> None:
                        try:
                            if (
                                self.transport is not None
                                and not self.transport.is_closing()
                                and self._http_reader is not None
                                and len(getattr(self._http_reader, "_buffer", b"")) < 1 * 1024 * 1024
                            ):
                                self.transport.resume_reading()
                        except Exception:
                            pass

                    try:
                        while True:
                            try:
                                raw_head = await asyncio.wait_for(
                                    self._http_reader.readuntil(b"\r\n\r\n"),
                                    timeout=30.0,
                                )
                                resume_read_fn()
                            except Exception:
                                break
                            head_text = raw_head[:-4].decode("iso-8859-1", errors="replace")
                            lines = head_text.split("\r\n")
                            req_parts = lines[0].split(" ")
                            if len(req_parts) < 2:
                                await srv_ref._send_http_json_response(
                                    write_fn, 400, {"ok": False, "error": "Bad Request"}, keep_alive=False
                                )
                                break
                            method = req_parts[0].upper()
                            raw_target = req_parts[1]
                            hdrs: dict[str, str] = {}
                            for line in lines[1:]:
                                if ":" in line:
                                    k, v = line.split(":", 1)
                                    hdrs[k.strip().lower()] = v.strip()

                            keep = await srv_ref._handle_gateway_http(
                                method,
                                raw_target,
                                hdrs,
                                self._http_reader,
                                write_fn,
                                peer_ip,
                                resume_read_fn=resume_read_fn,
                            )
                            if not keep:
                                break
                    except (ConnectionResetError, BrokenPipeError, asyncio.CancelledError):
                        pass
                    finally:
                        if self.transport is not None:
                            self.transport.close()
                    return

                await super().handshake(process_request, process_response, server_header)

        import socket as _sock_mod

        server_mutex_handle = None
        if sys.platform == "win32":
            try:
                import ctypes as _ct
                k32 = _ct.windll.kernel32
                mutex_name = f"Local\\AllConnectEngineServer_{int(self.port)}"
                server_mutex_handle = k32.CreateMutexW(None, True, mutex_name)
                if server_mutex_handle and k32.GetLastError() == 183:  # ERROR_ALREADY_EXISTS
                    print(f"[ENGINE] Another AllConnectEngine instance already owns port {self.port} — exiting cleanly.")
                    k32.CloseHandle(server_mutex_handle)
                    return
            except Exception:
                pass

        listen_sock = None
        if sys.platform == "win32":
            try:
                so_excl = getattr(_sock_mod, "SO_EXCLUSIVEADDRUSE", None)
                s = _sock_mod.socket(_sock_mod.AF_INET, _sock_mod.SOCK_STREAM)
                if so_excl is not None:
                    s.setsockopt(_sock_mod.SOL_SOCKET, so_excl, 1)
                s.bind((self.host, int(self.port)))
                s.listen(128)
                s.setblocking(False)
                listen_sock = s
            except OSError as exc:
                print(f"[ENGINE] Port {self.port} already exclusively bound ({exc}) — exiting cleanly.")
                if listen_sock is not None:
                    try:
                        listen_sock.close()
                    except Exception:
                        pass
                if server_mutex_handle:
                    try:
                        ctypes.windll.kernel32.CloseHandle(server_mutex_handle)
                    except Exception:
                        pass
                return

        try:
            serve_kwargs: dict = {
                "max_size": 12 * 1024 * 1024,
                "compression": None,
                "ping_interval": 20,
                "ping_timeout": 25,
                "open_timeout": None,
                "create_connection": _UnifiedGatewayConnection,
            }
            if listen_sock is not None:
                serve_ctx = websockets.serve(self._connection_handler, sock=listen_sock, **serve_kwargs)
            else:
                serve_ctx = websockets.serve(self._connection_handler, self.host, self.port, **serve_kwargs)
            async with serve_ctx:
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

                # Pairing QR is served in-memory (qr_png_b64) directly to the Windows app.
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
                self._master_ai_task,
                self._otp_autoclear_task,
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
            self.companion_panel.stop()
            self.multi_app.stop()
            await self.global_tunnel.stop()
            await self.usb_bridge.stop()
            await self.transfer_server.stop()
            if self.enable_discovery:
                await self.discovery.async_stop()
            if server_mutex_handle:
                try:
                    ctypes.windll.kernel32.CloseHandle(server_mutex_handle)
                except Exception:
                    pass


async def run_self_test() -> None:
    import tempfile
    test_port = 8775
    test_transfer_port = 8776
    test_ipc_port = 8777
    tmp_dir = Path(tempfile.mkdtemp(prefix="ac_selftest_"))
    server = AllConnectServer(
        host="127.0.0.1",
        port=test_port,
        transfer_port=test_transfer_port,
        ipc_port=test_ipc_port,
        enable_discovery=False,
        enable_global_tunnel=False,
        adaptive_profile_path=tmp_dir / "adaptive_profile.json",
    )
    test_phone_id = "phone-self-test-01"
    try:
        qr_session = server.generate_pairing_qr(host_ip="127.0.0.1")
        print(f"1. QR code saved: {server.last_qr_path}")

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
            server._connection_handler,
            "127.0.0.1",
            test_port,
            compression=None,
        ):
            uri = f"ws://127.0.0.1:{test_port}"

            async with websockets.connect(uri, proxy=None) as ws:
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

                telem_pkt = encrypt_payload(
                    phone_aes_key,
                    {
                        "action": "phone_telemetry",
                        "phone_name": "Appu Test Phone",
                        "battery_percent": 88,
                        "is_charging": True,
                        "wifi_connected": True,
                        "bluetooth_connected": True,
                        "hotspot_enabled": True,
                        "capabilities": {
                            "sdk_int": 35,
                            "bluetooth_supported": True,
                            "mms_supported": True,
                            "has_gyroscope": True,
                        },
                    },
                    aad_text=test_phone_id,
                )
                await ws.send(json.dumps({"type": "encrypted", "packet": telem_pkt}))

                hb_pkt = encrypt_payload(
                    phone_aes_key,
                    {"action": "heartbeat"},
                    aad_text=test_phone_id,
                )
                await ws.send(json.dumps({"type": "encrypted", "packet": hb_pkt}))

                hb_ack = None
                for _ in range(5):
                    raw_msg = json.loads(await asyncio.wait_for(ws.recv(), timeout=5.0))
                    if raw_msg.get("type") == "encrypted":
                        dec = decrypt_payload(
                            phone_aes_key, raw_msg["packet"], aad_text=test_phone_id
                        )
                        if dec.get("action") == "heartbeat_ack":
                            hb_ack = dec
                            break
                assert hb_ack is not None and hb_ack.get("status") == "online", f"Bad hb_ack: {hb_ack}"
                assert server.phone_state.get("hotspot_enabled") is True, "hotspot_enabled not updated!"
                print("3. Telemetry + Hotspot + Heartbeat ACK OK!")
    finally:
        server.security.unpair_device(test_phone_id)
        server.transfer_keys.remove_device(test_phone_id)
        import shutil
        shutil.rmtree(tmp_dir, ignore_errors=True)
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
