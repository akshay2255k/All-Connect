"""
VLC Direct 4K Cinema Stream Manager (Local Wi-Fi + Global Cloud Tunnel).

1. Auto-configures VLC HTTP interface (127.0.0.1:8089 + random password in vlcrc).
2. Polls VLC playback status & active playlist file URI.
3. Streams original 4K/HDR media + sidecar subtitles (.srt/.ass/.vtt) via secure
   token-gated async HTTP 206 Partial Content on both LAN port 8768 and unified
   Cloudflare-tunneled port 8765 (/cinema/stream/<media_id>?token=...).
4. Auto-mutes laptop VLC while streaming to phone and safely restores volume.
5. Supports two-way playback controls (play/pause/toggle_pause/seek/stop).
"""

from __future__ import annotations

import asyncio
import base64
import ctypes
import hashlib
import hmac
import json
import mimetypes
import os
from pathlib import Path
import secrets
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Awaitable, Callable, Optional

import psutil

from app_paths import get_data_dir


BASE_DIR = get_data_dir()
VLC_CONFIG_FILE = BASE_DIR / "vlc_cinema_config.json"

DEFAULT_VLC_HTTP_PORT = 8089
DEFAULT_STREAM_PORT = 8768
CHUNK_SIZE = 512 * 1024  # 512 KB chunks for fast HTTP/2 & LAN saturation
ES_CONTINUOUS = 0x80000000
ES_SYSTEM_REQUIRED = 0x00000001

VIDEO_EXTS = {
    ".mkv",
    ".mp4",
    ".m4v",
    ".mov",
    ".avi",
    ".webm",
    ".ts",
    ".m2ts",
    ".flv",
    ".wmv",
    ".mpg",
    ".mpeg",
    ".ogv",
    ".3gp",
}

SUBTITLE_EXTS = {".srt", ".ass", ".vtt"}

EXTRA_MIME_TYPES = {
    ".mkv": "video/x-matroska",
    ".mp4": "video/mp4",
    ".m4v": "video/mp4",
    ".mov": "video/quicktime",
    ".webm": "video/webm",
    ".avi": "video/x-msvideo",
    ".ts": "video/mp2t",
    ".m2ts": "video/mp2t",
    ".flv": "video/x-flv",
    ".wmv": "video/x-ms-wmv",
    ".srt": "application/x-subrip; charset=utf-8",
    ".vtt": "text/vtt; charset=utf-8",
    ".ass": "text/plain; charset=utf-8",
}


def decode_file_uri(uri: str) -> Optional[Path]:
    """Converts VLC file:///... URI into a normalized Windows/POSIX Path."""
    if not uri or not uri.startswith("file://"):
        return None
    parsed = urllib.parse.urlparse(uri)
    if parsed.scheme.lower() != "file":
        return None
    raw = urllib.parse.unquote(parsed.path or "")
    if os.name == "nt":
        # Strip leading '/' before Windows drive letter e.g. /D:/Movies/clip.mkv -> D:/Movies/clip.mkv
        if len(raw) >= 3 and raw[0] == "/" and raw[2] == ":":
            raw = raw[1:]
        if parsed.netloc and parsed.netloc.lower() != "localhost":
            raw = f"\\\\{parsed.netloc}{raw.replace('/', '\\')}"
        else:
            raw = raw.replace("/", "\\")
    return Path(raw)


def _find_active_playlist_uri(node: Any) -> str:
    """Recursively finds the node marked current='current' in VLC playlist.json."""
    if isinstance(node, dict):
        if node.get("current") == "current" and node.get("uri"):
            return str(node.get("uri"))
        for child in node.get("children", []) or []:
            found = _find_active_playlist_uri(child)
            if found:
                return found
    elif isinstance(node, list):
        for item in node:
            found = _find_active_playlist_uri(item)
            if found:
                return found
    return ""


def _discover_subtitles(video_path: Path) -> list[Path]:
    """Finds sidecar .srt/.ass/.vtt subtitle files matching the active video."""
    parent = video_path.parent
    if not parent.is_dir():
        return []
    stem_l = video_path.stem.lower()
    exact: list[Path] = []
    prefixed: list[Path] = []
    try:
        for entry in parent.iterdir():
            if not entry.is_file():
                continue
            ext_l = entry.suffix.lower()
            if ext_l not in SUBTITLE_EXTS:
                continue
            es = entry.stem.lower()
            if es == stem_l:
                exact.append(entry)
            elif es.startswith(stem_l + ".") or es.startswith(stem_l + "_") or es.startswith(stem_l + " "):
                prefixed.append(entry)
    except OSError:
        return []
    return (sorted(exact) + sorted(prefixed))[:12]


class VlcCinemaManager:
    """Manages VLC HTTP polling, vlcrc setup, auto-mute, and Range HTTP streaming."""

    def __init__(
        self,
        vlc_http_port: int = DEFAULT_VLC_HTTP_PORT,
        stream_port: int = DEFAULT_STREAM_PORT,
        config_path: Path = VLC_CONFIG_FILE,
        vlcrc_path: Optional[Path] = None,
    ):
        self.vlc_http_port = vlc_http_port
        self.stream_port = stream_port
        self.config_path = config_path
        self._explicit_vlcrc_path = vlcrc_path

        self.vlc_password = self._load_or_create_password()
        self.needs_vlc_restart: bool = False

        self._http_server: Optional[asyncio.AbstractServer] = None
        self._token: str = ""
        self._media_id: str = ""
        self._current_file: Optional[Path] = None
        self._current_uri: str = ""
        self._subtitles: list[Path] = []
        self._stream_generation: int = 0
        self._active_video_tasks: dict[int, set[asyncio.Task[Any]]] = {}

        self._state: str = "stopped"  # playing | paused | stopped
        self._title: str = ""
        self._time_sec: float = 0.0
        self._duration_sec: float = 0.0
        self._file_size: int = 0
        self._last_vlc_volume: int = 256
        self._phone_attached: bool = False
        self._saved_volume: Optional[int] = None
        self._token_verifier: Optional[Callable[[str, str, str], tuple[bool, str, str]]] = None

    def set_token_verifier(
        self, verifier: Optional[Callable[[str, str, str], tuple[bool, str, str]]]
    ) -> None:
        self._token_verifier = verifier

    def _load_or_create_password(self) -> str:
        try:
            if self.config_path.exists():
                data = json.loads(self.config_path.read_text(encoding="utf-8"))
                pw = str(data.get("vlc_http_password", "")).strip()
                if pw:
                    return pw
        except Exception:
            pass
        pw = secrets.token_urlsafe(18)
        try:
            self.config_path.write_text(
                json.dumps(
                    {
                        "vlc_http_port": self.vlc_http_port,
                        "vlc_http_password": pw,
                    },
                    indent=2,
                ),
                encoding="utf-8",
            )
        except Exception:
            pass
        return pw

    @staticmethod
    def get_vlcrc_path() -> Optional[Path]:
        appdata = os.environ.get("APPDATA", "")
        if not appdata:
            return None
        try:
            p = Path(appdata) / "vlc" / "vlcrc"
            return p if p.exists() else None
        except OSError:
            return None

    _vlc_proc_cache_ts: float = 0.0
    _vlc_proc_cache_val: bool = False

    @classmethod
    def is_vlc_process_running(cls) -> bool:
        now = time.monotonic()
        if (now - cls._vlc_proc_cache_ts) < 6.0:
            return cls._vlc_proc_cache_val
        running = False
        try:
            for proc in psutil.process_iter(["name"]):
                name = (proc.info.get("name") or "").lower()
                if name in ("vlc.exe", "vlc"):
                    running = True
                    break
        except Exception:
            pass
        cls._vlc_proc_cache_ts = now
        cls._vlc_proc_cache_val = running
        return running

    def ensure_vlcrc_configured(self, vlcrc_path: Optional[Path] = None) -> bool:
        """
        Safely ensures VLC HTTP interface (127.0.0.1:8089 + password) is enabled
        in vlcrc without corrupting existing VLC settings. Returns True if modified.
        """
        try:
            path = vlcrc_path or self._explicit_vlcrc_path or self.get_vlcrc_path()
            if path is None:
                appdata = os.environ.get("APPDATA", "")
                if appdata:
                    vlc_dir = Path(appdata) / "vlc"
                    if vlc_dir.is_dir():
                        path = vlc_dir / "vlcrc"
                        path.write_text("", encoding="utf-8")
            if path is None or not path.exists():
                return False
            original = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            return False

        newline = "\r\n" if "\r\n" in original else "\n"
        lines = original.splitlines()

        found = {
            "extraintf": False,
            "http-host": False,
            "http-port": False,
            "http-password": False,
        }
        modified = False
        out_lines: list[str] = []

        for line in lines:
            stripped = line.strip()
            uncommented = stripped[1:].strip() if stripped.startswith("#") else stripped

            if uncommented.startswith("extraintf="):
                if not found["extraintf"]:
                    found["extraintf"] = True
                    existing_val = "" if stripped.startswith("#") else uncommented.split("=", 1)[1].strip()
                    parts = [p.strip() for p in existing_val.replace(",", ":").split(":") if p.strip()]
                    if "http" not in parts:
                        parts.append("http")
                    new_line = "extraintf=" + ":".join(parts)
                    if line != new_line:
                        modified = True
                    out_lines.append(new_line)
                    continue
            elif uncommented.startswith("http-host="):
                if not found["http-host"]:
                    found["http-host"] = True
                    new_line = "http-host=127.0.0.1"
                    if line != new_line:
                        modified = True
                    out_lines.append(new_line)
                    continue
            elif uncommented.startswith("http-port="):
                if not found["http-port"]:
                    found["http-port"] = True
                    new_line = f"http-port={self.vlc_http_port}"
                    if line != new_line:
                        modified = True
                    out_lines.append(new_line)
                    continue
            elif uncommented.startswith("http-password="):
                if not found["http-password"]:
                    found["http-password"] = True
                    new_line = f"http-password={self.vlc_password}"
                    if line != new_line:
                        modified = True
                    out_lines.append(new_line)
                    continue

            out_lines.append(line)

        if not found["extraintf"]:
            out_lines.append("extraintf=http")
            modified = True
        if not found["http-host"]:
            out_lines.append("http-host=127.0.0.1")
            modified = True
        if not found["http-port"]:
            out_lines.append(f"http-port={self.vlc_http_port}")
            modified = True
        if not found["http-password"]:
            out_lines.append(f"http-password={self.vlc_password}")
            modified = True

        if modified:
            try:
                path.write_text(newline.join(out_lines) + newline, encoding="utf-8")
            except OSError:
                return False
        return modified

    async def start(self) -> None:
        modified = self.ensure_vlcrc_configured()
        if modified and self.is_vlc_process_running():
            # Verify whether HTTP was already listening before flagging restart needed
            test_status = await asyncio.to_thread(self._fetch_vlc_json, "/requests/status.json")
            self.needs_vlc_restart = test_status is None

        if self._http_server is None:
            self._http_server = await asyncio.start_server(
                self._handle_http_client,
                host="0.0.0.0",
                port=self.stream_port,
            )

    def _cancel_active_video_tasks(self) -> None:
        for _gen, bucket in list(self._active_video_tasks.items()):
            for task in list(bucket):
                if not task.done():
                    task.cancel()
        self._active_video_tasks.clear()

    async def stop(self) -> None:
        self._cancel_active_video_tasks()
        await asyncio.to_thread(self.detach_phone)
        self.set_keep_awake(False)
        self._stop_keep_awake_worker()
        if self._http_server is not None:
            self._http_server.close()
            try:
                await self._http_server.wait_closed()
            except Exception:
                pass
            self._http_server = None
        self._reset_media()

    def _reset_media(self) -> None:
        self._cancel_active_video_tasks()
        self._token = ""
        self._media_id = ""
        self._current_file = None
        self._current_uri = ""
        self._subtitles = []
        self._state = "stopped"
        self._title = ""
        self._time_sec = 0.0
        self._duration_sec = 0.0
        self._file_size = 0

    def _auth_header(self) -> str:
        raw = f":{self.vlc_password}".encode("utf-8")
        return "Basic " + base64.b64encode(raw).decode("ascii")

    def _fetch_vlc_json(self, path_and_query: str) -> Optional[dict]:
        url = f"http://127.0.0.1:{self.vlc_http_port}{path_and_query}"
        req = urllib.request.Request(
            url,
            headers={"Authorization": self._auth_header()},
        )
        try:
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            with opener.open(req, timeout=0.6) as resp:
                if resp.status != 200:
                    return None
                return json.loads(resp.read().decode("utf-8", errors="ignore"))
        except Exception:
            return None

    def poll_vlc_sync(self) -> dict:
        """Synchronously polls VLC HTTP API and updates active media & Range token."""
        status_json = self._fetch_vlc_json("/requests/status.json")
        if status_json is None:
            if not self.is_vlc_process_running():
                self.needs_vlc_restart = False
            if self._phone_attached:
                # VLC exited; restore local state cleanly
                self._phone_attached = False
                self._saved_volume = None
                self.set_keep_awake(False)
            self._reset_media()
            return self.build_state_payload(local_ip="")

        self.needs_vlc_restart = False
        vlc_state = str(status_json.get("state", "stopped")).lower()
        try:
            self._last_vlc_volume = int(status_json.get("volume", self._last_vlc_volume))
        except Exception:
            pass

        if vlc_state not in ("playing", "paused"):
            if self._phone_attached:
                self.detach_phone()
            self._reset_media()
            return self.build_state_payload(local_ip="")

        playlist_json = self._fetch_vlc_json("/requests/playlist.json")
        active_uri = _find_active_playlist_uri(playlist_json) if playlist_json else ""
        media_path = decode_file_uri(active_uri)

        if (
            media_path is None
            or not media_path.is_file()
            or media_path.suffix.lower() not in VIDEO_EXTS
        ):
            if self._phone_attached:
                self.detach_phone()
            self._reset_media()
            return self.build_state_payload(local_ip="")

        # Issue new session token only when the active media file changes
        if self._current_file != media_path or not self._token:
            self._token = secrets.token_urlsafe(24)
            self._media_id = hashlib.sha256(
                str(media_path).encode("utf-8", errors="ignore")
            ).hexdigest()[:12]
            self._current_file = media_path
            self._current_uri = active_uri
            self._subtitles = _discover_subtitles(media_path)
            try:
                self._file_size = media_path.stat().st_size
            except OSError:
                self._file_size = 0

        meta = (
            status_json.get("information", {})
            .get("category", {})
            .get("meta", {})
        )
        title = str(meta.get("title") or meta.get("filename") or media_path.stem).strip()

        self._state = vlc_state
        self._title = title or media_path.stem
        try:
            self._time_sec = max(0.0, float(status_json.get("time", 0.0)))
        except Exception:
            self._time_sec = 0.0
        try:
            self._duration_sec = max(0.0, float(status_json.get("length", 0.0)))
        except Exception:
            self._duration_sec = 0.0

        if self._phone_attached:
            self.set_keep_awake(True)

        return self.build_state_payload(local_ip="")

    def _keep_awake_loop(self) -> None:
        """Runs on a single dedicated OS thread so SetThreadExecutionState stays deterministic."""
        last_applied: Optional[bool] = None
        last_refresh = 0.0
        while not getattr(self, "_keep_awake_stop", False):
            desired = bool(getattr(self, "_keep_awake_enabled", False))
            now = time.monotonic()
            if desired != last_applied or (desired and (now - last_refresh) >= 15.0):
                if os.name == "nt":
                    try:
                        flags = ES_CONTINUOUS | ES_SYSTEM_REQUIRED if desired else ES_CONTINUOUS
                        ctypes.windll.kernel32.SetThreadExecutionState(flags)
                    except Exception:
                        pass
                last_applied = desired
                last_refresh = now
            evt = getattr(self, "_keep_awake_event", None)
            if evt is not None:
                evt.wait(timeout=5.0)
                evt.clear()
            else:
                time.sleep(1.0)
        if os.name == "nt":
            try:
                ctypes.windll.kernel32.SetThreadExecutionState(ES_CONTINUOUS)
            except Exception:
                pass

    def _ensure_keep_awake_worker(self) -> None:
        t = getattr(self, "_keep_awake_thread", None)
        if t is not None and t.is_alive():
            return
        self._keep_awake_stop = False
        if getattr(self, "_keep_awake_event", None) is None:
            self._keep_awake_event = threading.Event()
        t = threading.Thread(
            target=self._keep_awake_loop,
            name="vlc-cinema-keep-awake",
            daemon=True,
        )
        self._keep_awake_thread = t
        t.start()

    def _stop_keep_awake_worker(self) -> None:
        self._keep_awake_enabled = False
        self._keep_awake_stop = True
        evt = getattr(self, "_keep_awake_event", None)
        if evt is not None:
            evt.set()

    def set_keep_awake(self, enable: bool) -> None:
        """Prevents system sleep (ES_SYSTEM_REQUIRED without ES_DISPLAY_REQUIRED)."""
        if os.name != "nt":
            return
        self._keep_awake_enabled = bool(enable)
        if enable:
            self._ensure_keep_awake_worker()
        evt = getattr(self, "_keep_awake_event", None)
        if evt is not None:
            evt.set()
        elif not enable:
            try:
                ctypes.windll.kernel32.SetThreadExecutionState(ES_CONTINUOUS)
            except Exception:
                pass

    def attach_phone(self) -> None:
        """Saves laptop VLC volume and mutes laptop VLC while phone streams audio."""
        self.set_keep_awake(True)
        if self._phone_attached:
            return
        status_json = self._fetch_vlc_json("/requests/status.json")
        if status_json is None:
            return
        try:
            cur_vol = int(status_json.get("volume", 256))
        except Exception:
            cur_vol = 256
        if cur_vol > 0:
            self._saved_volume = cur_vol
        elif self._saved_volume is None:
            self._saved_volume = 256
        self._phone_attached = True
        self._fetch_vlc_json("/requests/status.json?command=volume&val=0")

    def detach_phone(self) -> None:
        """Restores saved laptop VLC volume when streaming ends or phone disconnects."""
        self.set_keep_awake(False)
        if not self._phone_attached:
            return
        restore_vol = self._saved_volume
        self._phone_attached = False
        self._saved_volume = None
        if restore_vol is not None and restore_vol > 0:
            self._fetch_vlc_json(f"/requests/status.json?command=volume&val={int(restore_vol)}")

    def send_command(self, cmd: str, val: Any = None) -> bool:
        """Forwards remote playback commands (play/pause/toggle_pause/seek/stop) to VLC."""
        clean = str(cmd or "").strip().lower()
        if clean == "toggle_pause":
            return self._fetch_vlc_json("/requests/status.json?command=pl_pause") is not None
        if clean == "play":
            st = self._fetch_vlc_json("/requests/status.json")
            if st and str(st.get("state", "")).lower() == "paused":
                return self._fetch_vlc_json("/requests/status.json?command=pl_pause") is not None
            return self._fetch_vlc_json("/requests/status.json?command=pl_play") is not None
        if clean == "pause":
            st = self._fetch_vlc_json("/requests/status.json")
            if st and str(st.get("state", "")).lower() == "playing":
                return self._fetch_vlc_json("/requests/status.json?command=pl_pause") is not None
            return True
        if clean == "seek":
            try:
                sec = max(0, int(round(float(val))))
            except Exception:
                return False
            return self._fetch_vlc_json(f"/requests/status.json?command=seek&val={sec}") is not None
        if clean == "stop":
            res = self._fetch_vlc_json("/requests/status.json?command=pl_stop") is not None
            self.detach_phone()
            return res
        return False

    def build_state_payload(self, local_ip: str, global_ws_url: str = "") -> dict:
        is_active = bool(
            self._current_file is not None
            and self._token
            and self._state in ("playing", "paused")
        )
        lan_base = f"http://{local_ip}:{self.stream_port}" if local_ip else ""
        cloud_base = ""
        if global_ws_url:
            clean_g = global_ws_url.strip().rstrip("/")
            if clean_g.startswith("wss://"):
                cloud_base = "https://" + clean_g[6:]
            elif clean_g.startswith("ws://"):
                cloud_base = "http://" + clean_g[5:]
            elif clean_g.startswith(("https://", "http://")):
                cloud_base = clean_g

        media_id = self._media_id or "active"
        media_rel = f"/cinema/stream/{media_id}?token={self._token}" if is_active else ""

        subs = []
        if is_active and (lan_base or cloud_base):
            for idx, sub_path in enumerate(self._subtitles):
                sub_rel = f"/cinema/sub/{idx}?token={self._token}"
                subs.append(
                    {
                        "name": sub_path.name,
                        "url": f"{lan_base}/sub/{idx}?token={self._token}" if lan_base else "",
                        "cloud_url": f"{cloud_base}{sub_rel}" if cloud_base else "",
                        "path": sub_rel,
                    }
                )
        return {
            "action": "vlc_cinema_state",
            "active": is_active,
            "state": self._state if is_active else "stopped",
            "title": self._title if is_active else "",
            "media_id": media_id if is_active else "",
            "stream_path": media_rel,
            "stream_url": (
                f"{lan_base}/stream?token={self._token}" if (is_active and lan_base) else ""
            ),
            "cloud_stream_url": (
                f"{cloud_base}{media_rel}" if (is_active and cloud_base) else ""
            ),
            "subtitles": subs,
            "time_sec": self._time_sec if is_active else 0.0,
            "duration_sec": self._duration_sec if is_active else 0.0,
            "file_size": self._file_size if is_active else 0,
            "needs_vlc_restart": self.needs_vlc_restart,
        }

    def status_summary(self) -> dict:
        is_active = bool(
            self._current_file is not None
            and self._token
            and self._state in ("playing", "paused")
        )
        return {
            "active": is_active,
            "state": self._state if is_active else "stopped",
            "title": self._title if is_active else "",
            "needs_vlc_restart": self.needs_vlc_restart,
            "stream_port": self.stream_port,
        }

    @staticmethod
    def _enable_tcp_nodelay(transport: Any) -> None:
        if transport is None:
            return
        try:
            sock = transport.get_extra_info("socket")
            if sock is not None:
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except Exception:
            pass

    async def handle_ws_http_request(
        self,
        method: str,
        raw_target: str,
        headers: dict[str, str],
        write_fn: Callable[[bytes], Awaitable[None]],
        hmac_verifier: Optional[Callable[[str, str, dict[str, str]], bool]] = None,
        keep_alive: bool = False,
    ) -> bool:
        """Serves /cinema/stream/... and /cinema/sub/... over port 8765 / cloudflared."""
        try:
            return await self._dispatch_cinema_http(
                method,
                raw_target,
                headers,
                write_fn,
                hmac_verifier=hmac_verifier,
                keep_alive=keep_alive,
            )
        except (ConnectionResetError, BrokenPipeError, asyncio.CancelledError):
            return False

    async def _handle_http_client(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        self._enable_tcp_nodelay(writer.transport)
        try:
            raw_head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=10.0)
        except Exception:
            writer.close()
            return

        async def write_fn(data: bytes) -> None:
            writer.write(data)
            await writer.drain()

        headers_sent = False
        try:
            head_text = raw_head.decode("iso-8859-1", errors="replace")
            lines = head_text.split("\r\n")
            req_parts = lines[0].split(" ")
            if len(req_parts) < 2:
                await self._send_http_error(write_fn, 400, "Bad Request")
                return

            method = req_parts[0].upper()
            target = req_parts[1]
            if method not in ("GET", "HEAD"):
                await self._send_http_error(write_fn, 405, "Method Not Allowed")
                return

            headers: dict[str, str] = {}
            for line in lines[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            async def _tracking_write_fn(data: bytes) -> None:
                nonlocal headers_sent
                headers_sent = True
                await write_fn(data)

            await self._dispatch_cinema_http(method, target, headers, _tracking_write_fn)
        except (ConnectionResetError, BrokenPipeError, asyncio.CancelledError):
            pass
        except Exception:
            if not headers_sent:
                try:
                    await self._send_http_error(write_fn, 500, "Internal Server Error")
                except Exception:
                    pass
        finally:
            try:
                writer.close()
            except Exception:
                pass

    def _is_authorized_cinema_token(
        self,
        token: str,
        target_id: str,
        method: str,
        path_only: str,
        headers: dict[str, str],
        hmac_verifier: Optional[Callable[[str, str, dict[str, str]], bool]] = None,
    ) -> tuple[bool, int]:
        if hmac_verifier is not None and headers.get("x-ac-device") and headers.get("x-ac-sig"):
            if hmac_verifier(method, path_only, headers):
                return True, 200
            return False, 403

        if not token:
            return False, 401

        expected_token = self._token
        if expected_token and hmac.compare_digest(token, expected_token):
            return True, 200

        if self._token_verifier is not None:
            ok, _, _ = self._token_verifier(token, "cinema", target_id)
            if ok:
                return True, 200

        return False, 403

    async def _dispatch_cinema_http(
        self,
        method: str,
        target: str,
        headers: dict[str, str],
        write_fn: Callable[[bytes], Awaitable[None]],
        hmac_verifier: Optional[Callable[[str, str, dict[str, str]], bool]] = None,
        keep_alive: bool = False,
    ) -> bool:
        parsed = urllib.parse.urlsplit(target)
        query = urllib.parse.parse_qs(parsed.query)
        token = (query.get("token") or [""])[0]
        path_clean = parsed.path

        is_video_path = (
            path_clean == "/stream"
            or path_clean == "/cinema/stream"
            or path_clean.startswith("/cinema/stream/")
        )
        req_mid = ""
        if path_clean.startswith("/cinema/stream/"):
            req_mid = path_clean[len("/cinema/stream/") :].strip("/")

        auth_ok, auth_code = self._is_authorized_cinema_token(
            token,
            req_mid or self._media_id or "active",
            method,
            path_clean,
            headers,
            hmac_verifier=hmac_verifier,
        )
        if not auth_ok:
            reason = "Unauthorized" if auth_code == 401 else "Forbidden"
            await self._send_http_error(write_fn, auth_code, reason)
            return False

        active_file = self._current_file
        if not active_file or not active_file.is_file():
            await self._send_http_error(write_fn, 404, "No Active Media")
            return False

        range_hdr = headers.get("range", "")

        if is_video_path:
            if req_mid and self._media_id and not hmac.compare_digest(req_mid, self._media_id):
                await self._send_http_error(write_fn, 404, "Media Expired")
                return False
            return await self._serve_range_file(
                write_fn,
                active_file,
                method,
                range_hdr,
                is_video=True,
                keep_alive=keep_alive,
            )

        sub_idx_str = None
        if path_clean.startswith("/sub/"):
            sub_idx_str = path_clean[len("/sub/") :]
        elif path_clean.startswith("/cinema/sub/"):
            sub_idx_str = path_clean[len("/cinema/sub/") :]

        if sub_idx_str is not None:
            try:
                sub_idx = int(sub_idx_str)
            except ValueError:
                await self._send_http_error(write_fn, 404, "Not Found")
                return False
            if sub_idx < 0 or sub_idx >= len(self._subtitles):
                await self._send_http_error(write_fn, 404, "Subtitle Not Found")
                return False
            sub_file = self._subtitles[sub_idx]
            if not sub_file.is_file():
                await self._send_http_error(write_fn, 404, "Subtitle Missing")
                return False
            return await self._serve_range_file(
                write_fn,
                sub_file,
                method,
                range_hdr,
                is_video=False,
                keep_alive=keep_alive,
            )

        await self._send_http_error(write_fn, 404, "Not Found")
        return False

    async def _send_http_error(
        self,
        write_fn: Callable[[bytes], Awaitable[None]],
        code: int,
        reason: str,
    ) -> None:
        body = f"{code} {reason}\n".encode("utf-8")
        hdr = (
            f"HTTP/1.1 {code} {reason}\r\n"
            f"Content-Type: text/plain; charset=utf-8\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("ascii")
        await write_fn(hdr + body)

    async def _serve_range_file(
        self,
        write_fn: Callable[[bytes], Awaitable[None]],
        file_path: Path,
        method: str,
        range_header: str,
        *,
        is_video: bool = False,
        keep_alive: bool = False,
    ) -> bool:
        file_size = file_path.stat().st_size
        ext = file_path.suffix.lower()
        content_type = (
            EXTRA_MIME_TYPES.get(ext)
            or mimetypes.guess_type(str(file_path))[0]
            or "application/octet-stream"
        )

        start = 0
        end = max(0, file_size - 1)
        status_line = "HTTP/1.1 200 OK"
        extra_headers = ""

        if range_header and file_size > 0:
            rh = range_header.strip().lower()
            if not rh.startswith("bytes="):
                await write_fn(
                    f"HTTP/1.1 416 Range Not Satisfiable\r\n"
                    f"Content-Range: bytes */{file_size}\r\n"
                    f"Connection: close\r\n\r\n".encode("ascii")
                )
                return False
            spec = rh[6:].split(",")[0].strip()
            if "-" not in spec:
                await self._send_http_error(write_fn, 416, "Range Not Satisfiable")
                return False
            s_part, e_part = spec.split("-", 1)
            try:
                if s_part == "":
                    suffix = int(e_part)
                    start = max(0, file_size - suffix)
                    end = file_size - 1
                else:
                    start = int(s_part)
                    end = int(e_part) if e_part else file_size - 1
            except ValueError:
                await self._send_http_error(write_fn, 416, "Range Not Satisfiable")
                return False

            end = min(end, file_size - 1)
            if start < 0 or start >= file_size or start > end:
                await write_fn(
                    f"HTTP/1.1 416 Range Not Satisfiable\r\n"
                    f"Content-Range: bytes */{file_size}\r\n"
                    f"Connection: close\r\n\r\n".encode("ascii")
                )
                return False

            status_line = "HTTP/1.1 206 Partial Content"
            extra_headers = f"Content-Range: bytes {start}-{end}/{file_size}\r\n"

        content_len = (end - start + 1) if file_size > 0 else 0
        is_long_video_stream = is_video and content_len > 8 * 1024 * 1024
        # Close sockets after video range responses so HTTP/1.1 keep-alive pipelining or
        # Cloudflare proxy buffering never stalls or interferes with concurrent 206 ranges.
        effective_keep_alive = bool(keep_alive) and not is_video and not is_long_video_stream
        conn_hdr = "keep-alive" if effective_keep_alive else "close"
        resp_hdr = (
            f"{status_line}\r\n"
            f"Content-Type: {content_type}\r\n"
            f"Accept-Ranges: bytes\r\n"
            f"{extra_headers}"
            f"Content-Length: {content_len}\r\n"
            f"Cache-Control: no-store\r\n"
            f"Access-Control-Allow-Origin: *\r\n"
            f"Connection: {conn_hdr}\r\n\r\n"
        ).encode("ascii")
        await write_fn(resp_hdr)

        if method == "HEAD" or content_len == 0:
            return effective_keep_alive

        cur_task = asyncio.current_task()
        my_gen = self._stream_generation
        if is_long_video_stream and cur_task is not None:
            self._active_video_tasks.setdefault(my_gen, set()).add(cur_task)

        completed_full = True
        try:
            with open(file_path, "rb") as f:
                f.seek(start)
                remaining = content_len
                while remaining > 0:
                    to_read = min(CHUNK_SIZE, remaining)
                    chunk = await asyncio.to_thread(f.read, to_read)
                    if not chunk:
                        completed_full = False
                        break
                    await write_fn(chunk)
                    remaining -= len(chunk)
        finally:
            if is_long_video_stream and cur_task is not None:
                bucket = self._active_video_tasks.get(my_gen)
                if bucket is not None:
                    bucket.discard(cur_task)
                    if not bucket:
                        self._active_video_tasks.pop(my_gen, None)
        return bool(effective_keep_alive and completed_full)
