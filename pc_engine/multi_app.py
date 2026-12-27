"""
Multi-App & Android-Studio-Style Frameless Virtual Phone Popup Window for All Connect.
- 100% Frameless translucent phone chassis (NO Windows titlebar or rectangular OS box!).
- Per-Monitor DPI Awareness V2 (zero scaling blur on 125%/150% displays!).
- Crisp 4K/2K/1080p/720p/Auto AI quality selector with sharp native-resolution rendering.
- Hover-only floating control strip (Close, Minimize, Pin, Quality, Rotate, Screenshot, Vol+/-, Power, Nav).
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import queue
import re
import socket
import subprocess
import sys
import threading
import time
from typing import Any

from adaptive_ai import find_adb_exe
from app_paths import get_data_dir, get_engine_dir, is_frozen
from notification_popup import encode_pipe_payload, decode_pipe_line

DEFAULT_IPC_PORT = 8767
HOVER_HIDE_DELAY_MS = 7000
VIRTUAL_PHONE_APP_USER_MODEL_ID = "AllConnect.VirtualPhone"
MULTI_APP_LOG = get_data_dir() / "multi_app.log"
_FONT_FAMILIES = ["Segoe UI", "Nirmala UI", "Segoe UI Emoji", "Segoe UI Symbol"]


def set_virtual_phone_app_user_model_id(app_id: str = VIRTUAL_PHONE_APP_USER_MODEL_ID) -> bool:
    """Assigns a dedicated Windows AppUserModelID so taskbar/Alt+Tab never group under Python."""
    if sys.platform != "win32":
        return False
    try:
        import ctypes

        hr = ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID(str(app_id))
        return int(hr) == 0
    except Exception:
        return False


def find_app_icon_path() -> Path | None:
    """Locates the official All Connect app_icon.ico in both frozen and dev layouts."""
    candidates: list[Path] = []
    meipass = getattr(sys, "_MEIPASS", "")
    if meipass:
        candidates.append(Path(meipass) / "assets" / "app_icon.ico")
        candidates.append(Path(meipass) / "app_icon.ico")
    eng = get_engine_dir()
    candidates.extend(
        [
            eng / "assets" / "app_icon.ico",
            eng / "app_icon.ico",
            eng.parent / "windows_app" / "windows" / "runner" / "resources" / "app_icon.ico",
            eng.parent / "app_icon.ico",
        ]
    )
    for cand in candidates:
        try:
            if cand.is_file() and cand.stat().st_size > 0:
                return cand
        except OSError:
            continue
    return None


def apply_win32_window_icon(hwnd: int, icon_path: Path | None) -> bool:
    """Applies official All Connect .ico via Win32 WM_SETICON (ICON_SMALL & ICON_BIG)."""
    if sys.platform != "win32" or not hwnd or icon_path is None or not icon_path.is_file():
        return False
    try:
        import ctypes

        user32 = ctypes.windll.user32
        IMAGE_ICON = 1
        LR_LOADFROMFILE = 0x0010
        WM_SETICON = 0x0080
        ICON_SMALL = 0
        ICON_BIG = 1
        path_str = str(icon_path.resolve())
        user32.LoadImageW.restype = ctypes.c_void_p
        user32.SendMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_size_t, ctypes.c_void_p]
        h_small = user32.LoadImageW(None, path_str, IMAGE_ICON, 16, 16, LR_LOADFROMFILE)
        h_big = user32.LoadImageW(None, path_str, IMAGE_ICON, 48, 48, LR_LOADFROMFILE)
        if not h_big:
            h_big = user32.LoadImageW(None, path_str, IMAGE_ICON, 32, 32, LR_LOADFROMFILE)
        applied = False
        if h_small:
            user32.SendMessageW(ctypes.c_void_p(int(hwnd)), WM_SETICON, ICON_SMALL, ctypes.c_void_p(h_small))
            applied = True
        if h_big:
            user32.SendMessageW(ctypes.c_void_p(int(hwnd)), WM_SETICON, ICON_BIG, ctypes.c_void_p(h_big))
            applied = True
        return applied
    except Exception:
        return False

MIRROR_QUALITY_PROFILES: dict[str, dict[str, Any]] = {
    "auto": {"label": "Auto AI", "max_dim": 1440, "quality": 86, "fps_cap": 35, "bitrate_mbps": 14},
    "4k": {"label": "4K Ultra (2160p)", "max_dim": 2160, "quality": 92, "fps_cap": 40, "bitrate_mbps": 24},
    "2k": {"label": "2K QHD (1440p)", "max_dim": 1440, "quality": 88, "fps_cap": 38, "bitrate_mbps": 16},
    "1080p": {"label": "1080p Crisp", "max_dim": 1080, "quality": 84, "fps_cap": 35, "bitrate_mbps": 10},
    "720p": {"label": "720p Eco", "max_dim": 720, "quality": 72, "fps_cap": 28, "bitrate_mbps": 5},
}


def enable_per_monitor_dpi_v2() -> bool:
    """Enables DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 on Windows so mirrored UI stays razor-sharp."""
    if sys.platform != "win32":
        return False
    try:
        import ctypes

        # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 == (DPI_AWARENESS_CONTEXT)-4
        res = ctypes.windll.user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
        return bool(res)
    except Exception:
        try:
            import ctypes

            ctypes.windll.shcore.SetProcessDpiAwareness(2)
            return True
        except Exception:
            return False


def clamp_virtual_phone_size(
    screen_w: int,
    screen_h: int,
    dpi_scale_pct: int = 100,
    aspect: float = 9.0 / 19.5,
    strip_w: int = 48,
    min_strip_h: int = 360,
    is_landscape: bool = False,
    work_area_is_logical: bool = False,
) -> dict[str, int]:
    """
    Computes DPI-safe Virtual Phone dimensions clamped to the active monitor work area
    (rcWork) so neither the phone chassis nor the 7s hover control strip ever clips off-screen.
    """
    scale = 1.0 if work_area_is_logical else max(1.0, float(dpi_scale_pct or 100) / 100.0)
    logical_w = max(480.0, float(screen_w or 1920) / scale)
    logical_h = max(400.0, float(screen_h or 1080) / scale)
    max_total_w = logical_w * 0.92
    max_total_h = logical_h * 0.86
    safe_aspect = max(0.38, min(2.6, float(aspect or (9.0 / 19.5))))

    if is_landscape:
        target_w = min(860.0, max_total_w - strip_w)
        target_h = target_w / safe_aspect
        if target_h > max_total_h:
            target_h = max_total_h
            target_w = target_h * safe_aspect
        phone_w = int(max(360, min(920, round(target_w))))
        phone_h = int(max(220, min(max_total_h, round(target_h))))
    else:
        target_h = min(760.0, max_total_h)
        target_w = target_h * safe_aspect
        if (target_w + strip_w) > max_total_w:
            target_w = max(200.0, max_total_w - strip_w)
            target_h = target_w / safe_aspect
        phone_h = int(max(360, min(820, round(target_h))))
        phone_w = int(max(200, min(max_total_w - strip_w, round(target_w))))

    total_w = phone_w + int(strip_w)
    total_h = max(phone_h, min(int(min_strip_h), int(logical_h * 0.92)))
    return {
        "logical_w": int(round(logical_w)),
        "logical_h": int(round(logical_h)),
        "phone_w": phone_w,
        "phone_h": phone_h,
        "total_w": total_w,
        "total_h": total_h,
    }


def map_window_to_normalized(
    px: float,
    py: float,
    screen_rect: tuple[float, float, float, float],
    rotation_deg: int = 0,
) -> tuple[float, float] | None:
    """
    Maps a local click position inside the virtual phone window to normalized (0..1, 0..1)
    device coordinates, accounting for bezel margins and optional 0/90/180/270° rotation.
    screen_rect = (left, top, width, height) in the same logical space as (px, py).
    Returns None if the click is outside the active phone screen rect.
    """
    left, top, width, height = screen_rect
    if width <= 1.0 or height <= 1.0:
        return None
    if px < left or py < top or px > (left + width) or py > (top + height):
        return None
    u = max(0.0, min(1.0, (px - left) / width))
    v = max(0.0, min(1.0, (py - top) / height))
    rot = int(rotation_deg) % 360
    if rot == 90:
        return (v, 1.0 - u)
    if rot == 180:
        return (1.0 - u, 1.0 - v)
    if rot == 270:
        return (1.0 - v, u)
    return (u, v)


def _ipc_call(payload: dict[str, Any], ipc_port: int = DEFAULT_IPC_PORT, timeout: float = 4.0) -> dict[str, Any]:
    try:
        with socket.create_connection(("127.0.0.1", ipc_port), timeout=timeout) as sock:
            sock.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
            chunks: list[bytes] = []
            while True:
                data = sock.recv(8192)
                if not data:
                    break
                chunks.append(data)
                if b"\n" in data:
                    break
            raw = b"".join(chunks).decode("utf-8", errors="ignore").strip()
            if raw:
                obj = json.loads(raw.splitlines()[0])
                if isinstance(obj, dict):
                    return obj
    except Exception:
        pass
    return {"ok": False}


class MultiAppManager:
    def __init__(self, ipc_port: int = DEFAULT_IPC_PORT, ws_port: int = 8765) -> None:
        self._ipc_port = ipc_port
        self._ws_port = ws_port
        self._lock = threading.Lock()
        self._proc: subprocess.Popen[str] | None = None
        self._err_fh = None
        self._vd_procs: dict[str, subprocess.Popen[Any]] = {}
        self._created_overlay_vd = False
        self._vd_serial = ""
        self._orig_overlay_val: str | None = None

    @staticmethod
    def find_scrcpy_exe() -> str | None:
        try:
            pack_dir = get_data_dir() / "additional_packs" / "multi_app_engine"
            if pack_dir.is_dir():
                for cand in pack_dir.rglob("scrcpy.exe"):
                    if cand.is_file():
                        return str(cand)
        except Exception:
            pass
        return None

    def is_pack_installed(self) -> bool:
        return self.find_scrcpy_exe() is not None

    def get_active_windows_count(self) -> int:
        with self._lock:
            alive = {k: p for k, p in self._vd_procs.items() if p.poll() is None}
            self._vd_procs = alive
            cnt = len(alive)
            if self._proc is not None and self._proc.poll() is None:
                cnt += 1
            return cnt

    def launch_scrcpy_virtual_display(self, package: str, app_name: str) -> tuple[bool, str]:
        scrcpy = self.find_scrcpy_exe()
        if not scrcpy:
            return False, "Multi-App Virtual Display pack not installed"
        adb_info = self.get_adb_status()
        if not adb_info.get("device_connected"):
            return False, "No ADB device connected"
        serial = str(adb_info.get("serial", "")).strip()
        sdk = int(adb_info.get("sdk_int", 0) or 0)
        if sdk < 30:
            return False, "Android 11+ required for Virtual Display"
        clean_pkg = re.sub(r"[^A-Za-z0-9_.]", "", (package or "").strip())
        if not clean_pkg:
            return False, "Invalid package name"

        with self._lock:
            existing = self._vd_procs.get(clean_pkg)
            if existing is not None and existing.poll() is None:
                return True, f"{app_name} Virtual Display already open"

            title = f"{(app_name or clean_pkg).strip()} — All Connect"
            cmd = [
                scrcpy,
                "--serial",
                serial,
                "--new-display=1080x2280/320",
                f"--start-app={clean_pkg}",
                f"--window-title={title}",
                "--no-vd-destroy-content",
            ]
            kw: dict[str, Any] = {
                "stdout": subprocess.DEVNULL,
                "stderr": subprocess.DEVNULL,
            }
            if sys.platform == "win32":
                kw["creationflags"] = subprocess.CREATE_NO_WINDOW
            try:
                proc = subprocess.Popen(cmd, **kw)
                self._vd_procs[clean_pkg] = proc
                return True, f"Opened {app_name} in Virtual Display"
            except Exception as exc:
                return False, f"scrcpy launch failed: {exc}"

    def get_adb_status(self) -> dict[str, Any]:
        adb = find_adb_exe()
        if not adb:
            return {"adb_available": False, "device_connected": False, "virtual_display_ready": False, "sdk_int": 0}
        try:
            proc = subprocess.run(
                [adb, "devices"],
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
            lines = [ln.strip() for ln in (proc.stdout or "").splitlines()[1:] if ln.strip()]
            online = [ln.split()[0] for ln in lines if "\tdevice" in ln]
            if not online:
                return {"adb_available": True, "device_connected": False, "virtual_display_ready": False, "sdk_int": 0}
            sdk_proc = subprocess.run(
                [adb, "-s", online[0], "shell", "getprop", "ro.build.version.sdk"],
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
            sdk = int((sdk_proc.stdout or "0").strip() or 0)
            return {
                "adb_available": True,
                "device_connected": True,
                "serial": online[0],
                "sdk_int": sdk,
                "virtual_display_ready": sdk >= 30,
            }
        except Exception:
            return {"adb_available": True, "device_connected": False, "virtual_display_ready": False, "sdk_int": 0}

    def adb_pair_and_connect(self, pair_addr: str, pair_code: str, connect_addr: str = "") -> dict[str, Any]:
        adb = find_adb_exe()
        if not adb:
            return {"ok": False, "message": "ADB binary not found on this PC (Pop-Out fallback works automatically)"}
        cflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        try:
            if pair_addr.strip() and pair_code.strip():
                p = subprocess.run(
                    [adb, "pair", pair_addr.strip(), pair_code.strip()],
                    capture_output=True,
                    text=True,
                    timeout=10,
                    creationflags=cflags,
                )
                out = f"{p.stdout} {p.stderr}".strip()
                if p.returncode != 0 and "successfully paired" not in out.lower():
                    return {"ok": False, "message": out or "ADB pairing failed"}
            target = connect_addr.strip()
            if target:
                c = subprocess.run(
                    [adb, "connect", target],
                    capture_output=True,
                    text=True,
                    timeout=8,
                    creationflags=cflags,
                )
                cout = f"{c.stdout} {c.stderr}".strip()
                if c.returncode != 0 and "connected" not in cout.lower():
                    return {"ok": False, "message": cout or "ADB connect failed"}
            st = self.get_adb_status()
            return {"ok": bool(st.get("device_connected")), "message": "Wireless Debugging connected!" if st.get("device_connected") else "Paired", **st}
        except Exception as exc:
            return {"ok": False, "message": f"ADB error: {exc}"}

    def try_launch_virtual_display(self, package: str) -> tuple[bool, int]:
        return False, 0

    def cleanup_virtual_display(self) -> None:
        if not self._created_overlay_vd:
            return
        self._created_overlay_vd = False

    def _ensure_worker_locked(self) -> subprocess.Popen[str] | None:
        if self._proc is not None and self._proc.poll() is None:
            return self._proc
        try:
            if self._err_fh is not None:
                try:
                    self._err_fh.close()
                except Exception:
                    pass
            self._err_fh = open(MULTI_APP_LOG, "a", encoding="utf-8", buffering=1)
        except OSError:
            self._err_fh = None

        env = os.environ.copy()
        env["PYTHONUTF8"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        kwargs: dict[str, Any] = {
            "stdin": subprocess.PIPE,
            "stdout": subprocess.DEVNULL,
            "stderr": self._err_fh if self._err_fh is not None else subprocess.DEVNULL,
            "text": True,
            "encoding": "utf-8",
            "errors": "replace",
            "bufsize": 1,
            "env": env,
        }
        if sys.platform == "win32":
            kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
        try:
            if is_frozen():
                cmd = [
                    str(Path(sys.executable).resolve()),
                    "--mode",
                    "multi-app",
                    "--ui-worker",
                    "--ipc-port",
                    str(self._ipc_port),
                ]
            else:
                cmd = [
                    str(Path(sys.executable).resolve()),
                    str(Path(__file__).resolve()),
                    "--ui-worker",
                    "--ipc-port",
                    str(self._ipc_port),
                ]
            self._proc = subprocess.Popen(cmd, **kwargs)
            return self._proc
        except Exception as exc:
            print(f"[VIRTUAL PHONE] Worker start failed: {exc}")
            self._proc = None
            return None

    def show_window(
        self,
        app_name: str,
        package: str = "",
        mode_label: str = "Virtual Phone",
        quality_tier: str = "auto",
    ) -> None:
        payload = {
            "event": "show_app",
            "app_name": app_name,
            "package": package,
            "mode_label": mode_label,
            "ws_port": int(self._ws_port),
            "quality_tier": str(quality_tier or "auto"),
        }
        with self._lock:
            for _ in range(2):
                proc = self._ensure_worker_locked()
                if proc is None or proc.stdin is None:
                    break
                try:
                    proc.stdin.write(encode_pipe_payload(payload))
                    proc.stdin.flush()
                    break
                except Exception:
                    try:
                        proc.terminate()
                    except Exception:
                        pass
                    self._proc = None

    def stop(self) -> None:
        self.cleanup_virtual_display()
        with self._lock:
            vd_procs = list(self._vd_procs.values())
            self._vd_procs.clear()
            proc = self._proc
            self._proc = None
            err_fh = self._err_fh
            self._err_fh = None
        for vp in vd_procs:
            try:
                if vp.poll() is None:
                    vp.terminate()
            except Exception:
                pass
        if proc is not None:
            try:
                if proc.stdin is not None:
                    proc.stdin.write(encode_pipe_payload({"event": "shutdown"}))
                    proc.stdin.flush()
                    proc.stdin.close()
                proc.wait(timeout=2)
            except Exception:
                try:
                    proc.terminate()
                except Exception:
                    pass
        if err_fh is not None:
            try:
                err_fh.close()
            except Exception:
                pass


def _run_ui_worker(ipc_port: int = DEFAULT_IPC_PORT) -> None:
    # MUST run BEFORE QApplication so Windows 125%/150% DPI NEVER blurs the mirror framebuffer!
    enable_per_monitor_dpi_v2()
    set_virtual_phone_app_user_model_id(VIRTUAL_PHONE_APP_USER_MODEL_ID)

    from PyQt6.QtCore import QEvent, QPoint, QRectF, Qt, QTimer, pyqtSignal
    from PyQt6.QtGui import (
        QColor,
        QCursor,
        QFont,
        QIcon,
        QImage,
        QPainter,
        QPainterPath,
        QPen,
        QPixmap,
    )
    from PyQt6.QtWidgets import (
        QApplication,
        QMenu,
        QPushButton,
        QVBoxLayout,
        QWidget,
    )

    QApplication.setHighDpiScaleFactorRoundingPolicy(
        Qt.HighDpiScaleFactorRoundingPolicy.PassThrough
    )

    msg_queue: queue.Queue[dict[str, Any]] = queue.Queue()

    def stdin_reader() -> None:
        try:
            buf_in = getattr(sys.stdin, "buffer", None)
            if buf_in is not None:
                for raw_line in buf_in:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line:
                        continue
                    try:
                        obj = decode_pipe_line(line)
                        if isinstance(obj, dict):
                            msg_queue.put(obj)
                            if obj.get("event") == "shutdown":
                                return
                    except Exception:
                        continue
            else:
                for line in sys.stdin:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        obj = decode_pipe_line(line)
                        if isinstance(obj, dict):
                            msg_queue.put(obj)
                            if obj.get("event") == "shutdown":
                                return
                    except Exception:
                        continue
        except Exception:
            pass
        msg_queue.put({"event": "shutdown"})

    threading.Thread(target=stdin_reader, daemon=True).start()

    app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(False)
    app_icon_path = find_app_icon_path()
    app_icon = QIcon(str(app_icon_path)) if app_icon_path is not None else QIcon()
    if not app_icon.isNull():
        app.setWindowIcon(app_icon)
    base_font = QFont("Segoe UI", 9)
    base_font.setFamilies(_FONT_FAMILIES)
    app.setFont(base_font)

    class FramelessVirtualPhoneWindow(QWidget):
        """Android-Studio-Emulator-style 100% frameless floating Virtual Phone popup."""

        frameReceived = pyqtSignal(bytes)

        BEZEL_PAD = 11
        OUTER_RADIUS = 38
        SCREEN_RADIUS = 29
        STRIP_W = 40
        STRIP_GAP = 8
        RESIZE_HANDLE = 18
        HOVER_HIDE_MS = HOVER_HIDE_DELAY_MS

        def __init__(self) -> None:
            super().__init__()
            # 100% frameless, transparent outer canvas (ZERO Windows titlebar / box!)
            self.setWindowFlags(
                Qt.WindowType.FramelessWindowHint
                | Qt.WindowType.Window
                | Qt.WindowType.WindowStaysOnTopHint
            )
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self.setMouseTracking(True)
            self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
            self.setWindowTitle("All Connect Virtual Phone")
            if not app_icon.isNull():
                self.setWindowIcon(app_icon)

            self._always_on_top = True
            self._hovered = False
            self._strip_hovered = False
            self._strip_menu_open = False
            self._win32_icon_applied = False
            self._show_punch_hole = True
            self._rotation_deg = 0
            self._quality_tier = "auto"
            self._aspect = 9.0 / 19.5
            self._phone_w = 340
            self._phone_h = 736
            self._clamp_to_work_area(is_landscape=False)
            self._drag_mode: str | None = None
            self._drag_start_global: QPoint | None = None
            self._drag_start_pos: QPoint | None = None
            self._drag_start_size: tuple[int, int] | None = None
            self._touch_down_pos: tuple[float, float] | None = None

            self._latest_image: QImage | None = None
            self._last_jpg_bytes: bytes = b""
            self._ws_running = False
            self._ws_port = 8765
            self._ws_loop = None
            self._ws_conn = None
            self._app_name = "Phone"

            self._hide_strip_timer = QTimer(self)
            self._hide_strip_timer.setSingleShot(True)
            self._hide_strip_timer.setInterval(self.HOVER_HIDE_MS)
            self._hide_strip_timer.timeout.connect(self._on_hide_strip_timeout)

            self.frameReceived.connect(self._on_frame)
            self._build_hover_strip()
            self._sync_window_geometry()

        def _build_hover_strip(self) -> None:
            self._strip = QWidget(self)
            self._strip.setObjectName("HoverStrip")
            self._strip.setMouseTracking(True)
            self._strip.installEventFilter(self)
            self._strip.setStyleSheet(
                """
                QWidget#HoverStrip {
                    background-color: rgba(11, 16, 27, 232);
                    border: 1px solid rgba(148, 163, 184, 70);
                    border-radius: 16px;
                }
                QPushButton {
                    background: transparent;
                    color: #E2E8F0;
                    border: none;
                    border-radius: 9px;
                    font-size: 13px;
                    font-weight: 700;
                    padding: 4px;
                }
                QPushButton:hover {
                    background: rgba(0, 210, 184, 52);
                    color: #FFFFFF;
                }
                """
            )
            lay = QVBoxLayout(self._strip)
            lay.setContentsMargins(4, 6, 4, 6)
            lay.setSpacing(3)

            def add_btn(label: str, tip: str, slot) -> QPushButton:
                b = QPushButton(label, self._strip)
                b.setFixedSize(32, 30)
                b.setToolTip(tip)
                b.setMouseTracking(True)
                b.installEventFilter(self)
                b.setCursor(QCursor(Qt.CursorShape.PointingHandCursor))
                b.clicked.connect(slot)
                lay.addWidget(b)
                return b

            add_btn("×", "Close Virtual Phone", self.hide_phone)
            add_btn("—", "Minimize", self.showMinimized)
            self._pin_btn = add_btn("📌", "Always on Top (ON)", self._toggle_pin)
            self._qual_btn = add_btn("HD", "Quality: Auto AI (Click to choose 4K / 2K / 1080p)", self._pick_quality)
            add_btn("⟳", "Rotate View (90°)", self._rotate_view)
            add_btn("📷", "Save Crisp Screenshot", self._save_screenshot)
            add_btn("＋", "Volume Up", lambda: self._send_media("vol_up"))
            add_btn("－", "Volume Down", lambda: self._send_media("vol_down"))
            add_btn("⏻", "Power / Wake", lambda: self._send_nav("power"))
            add_btn("◁", "Back", lambda: self._send_nav("back"))
            add_btn("○", "Home", lambda: self._send_nav("home"))
            add_btn("□", "Recents", lambda: self._send_nav("recents"))
            self._strip.adjustSize()
            self._strip.hide()

        def _phone_rect(self) -> QRectF:
            return QRectF(0.0, 0.0, float(self._phone_w), float(self._phone_h))

        def _screen_rect(self) -> QRectF:
            p = float(self.BEZEL_PAD)
            return QRectF(p, p, max(40.0, self._phone_w - 2 * p), max(40.0, self._phone_h - 2 * p))

        def _clamp_to_work_area(self, is_landscape: bool = False) -> None:
            try:
                scr = QApplication.primaryScreen()
                if scr is not None:
                    geo = scr.availableGeometry()
                    dims = clamp_virtual_phone_size(
                        geo.width(),
                        geo.height(),
                        dpi_scale_pct=100,
                        aspect=self._aspect,
                        strip_w=self.STRIP_GAP + self.STRIP_W,
                        is_landscape=is_landscape,
                        work_area_is_logical=True,
                    )
                    self._phone_w = dims["phone_w"]
                    self._phone_h = dims["phone_h"]
            except Exception:
                pass

        def _sync_window_geometry(self) -> None:
            strip_h = max(self._strip.sizeHint().height(), 360)
            total_w = self._phone_w + self.STRIP_GAP + self.STRIP_W
            total_h = max(self._phone_h, strip_h)
            self.setFixedSize(int(total_w), int(total_h))
            self._strip.move(self._phone_w + self.STRIP_GAP, 12)
            self._strip.setFixedWidth(self.STRIP_W)
            try:
                scr = QApplication.primaryScreen()
                if scr is not None:
                    geo = scr.availableGeometry()
                    x = max(geo.left() + 8, min(self.x(), geo.right() - int(total_w) - 8))
                    y = max(geo.top() + 8, min(self.y(), geo.bottom() - int(total_h) - 8))
                    if x != self.x() or y != self.y():
                        self.move(int(x), int(y))
            except Exception:
                pass
            self.update()

        def _toggle_pin(self) -> None:
            self._always_on_top = not self._always_on_top
            self.setWindowFlag(Qt.WindowType.WindowStaysOnTopHint, self._always_on_top)
            self._pin_btn.setToolTip(f"Always on Top ({'ON' if self._always_on_top else 'OFF'})")
            self.show()

        def _pick_quality(self) -> None:
            self._hide_strip_timer.stop()
            self._strip_menu_open = True
            try:
                menu = QMenu(self)
                menu.setStyleSheet(
                    "QMenu { background: #0F172A; color: #F8FAFC; border: 1px solid #334155; border-radius: 10px; padding: 4px; }"
                    "QMenu::item:selected { background: #00D2B8; color: #0B101B; border-radius: 6px; }"
                )
                for key, meta in MIRROR_QUALITY_PROFILES.items():
                    prefix = "✓ " if key == self._quality_tier else "   "
                    act = menu.addAction(f"{prefix}{meta['label']}")
                    act.triggered.connect(lambda _, k=key: self._set_quality_tier(k))
                menu.exec(self._qual_btn.mapToGlobal(QPoint(0, self._qual_btn.height())))
            finally:
                self._strip_menu_open = False
                if not self._is_cursor_over_any():
                    self._schedule_strip_hide()

        def _set_quality_tier(self, tier: str) -> None:
            self._quality_tier = tier
            short = {"auto": "AI", "4k": "4K", "2k": "2K", "1080p": "FHD", "720p": "ECO"}.get(tier, "AI")
            self._qual_btn.setText(short)
            self._qual_btn.setToolTip(f"Quality: {MIRROR_QUALITY_PROFILES.get(tier, {}).get('label', tier)}")
            threading.Thread(
                target=_ipc_call,
                args=({"action": "set_mirror_quality", "tier": tier}, ipc_port),
                daemon=True,
            ).start()

        def _rotate_view(self) -> None:
            self._rotation_deg = (self._rotation_deg + 90) % 360
            self._phone_w, self._phone_h = self._phone_h, self._phone_w
            self._aspect = self._phone_w / max(1.0, float(self._phone_h))
            self._clamp_to_work_area(is_landscape=(self._phone_w > self._phone_h))
            self._sync_window_geometry()

        def _save_screenshot(self) -> None:
            if self._latest_image is None or self._latest_image.isNull():
                return
            out_dir = Path.home() / "Downloads" / "All Connect"
            try:
                out_dir.mkdir(parents=True, exist_ok=True)
                out_file = out_dir / f"Phone_Mirror_{int(time.time())}.png"
                self._latest_image.save(str(out_file), "PNG")
                QApplication.clipboard().setImage(self._latest_image)
            except Exception:
                pass

        def _send_nav(self, key: str) -> None:
            threading.Thread(
                target=_ipc_call,
                args=({"action": "phone_screen_input", "cmd": "nav", "key": key}, ipc_port),
                daemon=True,
            ).start()

        def _send_media(self, cmd: str) -> None:
            threading.Thread(
                target=_ipc_call,
                args=({"action": "phone_media_control", "command": cmd}, ipc_port),
                daemon=True,
            ).start()

        def _is_cursor_over_any(self) -> bool:
            try:
                local = self.mapFromGlobal(QCursor.pos())
                return self.rect().contains(local) or (
                    self._strip.isVisible() and self._strip.geometry().contains(local)
                )
            except Exception:
                return False

        def _show_strip_now(self) -> None:
            self._hide_strip_timer.stop()
            self._hovered = True
            self._strip.show()
            self.update()

        def _schedule_strip_hide(self) -> None:
            if self._strip_menu_open or self._strip_hovered:
                self._hide_strip_timer.stop()
                return
            self._hide_strip_timer.start(self.HOVER_HIDE_MS)

        def _on_hide_strip_timeout(self) -> None:
            if self._strip_menu_open or self._strip_hovered or self._is_cursor_over_any():
                return
            self._hovered = False
            self._strip.hide()
            self.update()

        def eventFilter(self, obj, event) -> bool:
            et = event.type()
            if et == QEvent.Type.Enter:
                self._strip_hovered = True
                self._show_strip_now()
            elif et == QEvent.Type.Leave:
                self._strip_hovered = False
                if not self._is_cursor_over_any():
                    self._schedule_strip_hide()
            return super().eventFilter(obj, event)

        def enterEvent(self, event) -> None:
            self._show_strip_now()
            super().enterEvent(event)

        def leaveEvent(self, event) -> None:
            if not self._strip_hovered and not self._strip_menu_open:
                self._schedule_strip_hide()
            super().leaveEvent(event)

        def showEvent(self, event) -> None:
            super().showEvent(event)
            if not self._win32_icon_applied and app_icon_path is not None:
                try:
                    self._win32_icon_applied = apply_win32_window_icon(int(self.winId()), app_icon_path)
                except Exception:
                    pass

        def paintEvent(self, event) -> None:
            painter = QPainter(self)
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

            pr = self._phone_rect()
            sr = self._screen_rect()

            # 1. Outer Titanium/Obsidian Smartphone Chassis (NO Windows box!)
            chassis_path = QPainterPath()
            chassis_path.addRoundedRect(pr, self.OUTER_RADIUS, self.OUTER_RADIUS)
            painter.fillPath(chassis_path, QColor("#111620"))
            painter.setPen(QPen(QColor(148, 163, 184, 115), 1.6))
            painter.drawPath(chassis_path)

            # Subtle inner rim highlight
            inner_rim = pr.adjusted(1.5, 1.5, -1.5, -1.5)
            rim_path = QPainterPath()
            rim_path.addRoundedRect(inner_rim, self.OUTER_RADIUS - 1, self.OUTER_RADIUS - 1)
            painter.setPen(QPen(QColor(255, 255, 255, 28), 0.9))
            painter.drawPath(rim_path)

            # Subtle painted hardware keys on left/right outer rim
            painter.setPen(Qt.PenStyle.NoPen)
            painter.setBrush(QColor("#27303F"))
            if self._phone_h >= self._phone_w:
                painter.drawRoundedRect(QRectF(pr.right() - 1.5, 155, 2.5, 58), 1.2, 1.2)
                painter.drawRoundedRect(QRectF(pr.right() - 1.5, 232, 2.5, 36), 1.2, 1.2)

            # 2. Clipped Rounded Phone Screen Area
            scr_path = QPainterPath()
            scr_path.addRoundedRect(sr, self.SCREEN_RADIUS, self.SCREEN_RADIUS)
            painter.save()
            painter.setClipPath(scr_path)
            painter.fillPath(scr_path, QColor("#050811"))

            if self._latest_image is not None and not self._latest_image.isNull():
                dpr = max(1.0, float(self.devicePixelRatioF()))
                img = self._latest_image
                target_pw = max(1, int(round(sr.width() * dpr)))
                target_ph = max(1, int(round(sr.height() * dpr)))
                scaled_pm = QPixmap.fromImage(
                    img.scaled(
                        target_pw,
                        target_ph,
                        Qt.AspectRatioMode.KeepAspectRatio,
                        Qt.TransformationMode.SmoothTransformation,
                    )
                )
                scaled_pm.setDevicePixelRatio(dpr)
                draw_w = scaled_pm.width() / dpr
                draw_h = scaled_pm.height() / dpr
                dx = sr.left() + (sr.width() - draw_w) / 2.0
                dy = sr.top() + (sr.height() - draw_h) / 2.0
                painter.drawPixmap(QRectF(dx, dy, draw_w, draw_h), scaled_pm, QRectF(0, 0, scaled_pm.width(), scaled_pm.height()))
            else:
                painter.setPen(QColor("#94A3B8"))
                painter.drawText(sr, Qt.AlignmentFlag.AlignCenter, f"Connecting to {self._app_name}...")

            # Subtle toggleable front camera punch-hole dot (portrait)
            if self._show_punch_hole and self._phone_h >= self._phone_w:
                cx = sr.center().x()
                cy = sr.top() + 12.0
                painter.setPen(Qt.PenStyle.NoPen)
                painter.setBrush(QColor(8, 10, 14, 235))
                painter.drawEllipse(QRectF(cx - 5.5, cy - 5.5, 11.0, 11.0))
                painter.setBrush(QColor(56, 189, 248, 70))
                painter.drawEllipse(QRectF(cx - 2.0, cy - 2.0, 4.0, 4.0))
            painter.restore()

            # 3. Hover-only corner resize handle grip
            if self._hovered:
                painter.setPen(QPen(QColor(0, 210, 184, 180), 2.0, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap))
                rx = pr.right() - 10
                ry = pr.bottom() - 10
                painter.drawLine(QPoint(int(rx - 8), int(ry)), QPoint(int(rx), int(ry - 8)))
                painter.drawLine(QPoint(int(rx - 4), int(ry)), QPoint(int(rx), int(ry - 4)))

        def _is_resize_grip(self, pos) -> bool:
            pr = self._phone_rect()
            return (
                abs(pos.x() - pr.right()) <= self.RESIZE_HANDLE + 6
                and abs(pos.y() - pr.bottom()) <= self.RESIZE_HANDLE + 6
            )

        def mousePressEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton:
                pos = event.position()
                mods = event.modifiers()
                sr = self._screen_rect()
                if self._is_resize_grip(pos):
                    self._drag_mode = "resize"
                    self._drag_start_global = event.globalPosition().toPoint()
                    self._drag_start_size = (self._phone_w, self._phone_h)
                    return
                if (mods & Qt.KeyboardModifier.AltModifier) or not sr.contains(pos):
                    if self._phone_rect().contains(pos):
                        self._drag_mode = "move"
                        self._drag_start_global = event.globalPosition().toPoint()
                        self._drag_start_pos = self.pos()
                        return
                self._drag_mode = "touch"
                self._touch_down_pos = (pos.x(), pos.y())
            super().mousePressEvent(event)

        def mouseMoveEvent(self, event) -> None:
            pos = event.position()
            if self._drag_mode == "move" and self._drag_start_global is not None and self._drag_start_pos is not None:
                delta = event.globalPosition().toPoint() - self._drag_start_global
                self.move(self._drag_start_pos + delta)
                return
            if self._drag_mode == "resize" and self._drag_start_global is not None and self._drag_start_size is not None:
                delta = event.globalPosition().toPoint() - self._drag_start_global
                w0, h0 = self._drag_start_size
                new_h = max(420, min(1100, h0 + delta.y()))
                new_w = max(230, int(round(new_h * self._aspect)))
                self._phone_w = new_w
                self._phone_h = new_h
                self._sync_window_geometry()
                return
            if self._is_resize_grip(pos):
                self.setCursor(Qt.CursorShape.SizeFDiagCursor)
            elif not self._screen_rect().contains(pos) and self._phone_rect().contains(pos):
                self.setCursor(Qt.CursorShape.SizeAllCursor)
            else:
                self.setCursor(Qt.CursorShape.PointingHandCursor)
            super().mouseMoveEvent(event)

        def mouseReleaseEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton:
                if self._drag_mode == "touch" and self._touch_down_pos is not None:
                    p0 = self._touch_down_pos
                    p1 = (event.position().x(), event.position().y())
                    sr = self._screen_rect()
                    srect = (sr.left(), sr.top(), sr.width(), sr.height())
                    n0 = map_window_to_normalized(p0[0], p0[1], srect, self._rotation_deg)
                    n1 = map_window_to_normalized(p1[0], p1[1], srect, self._rotation_deg)
                    if n0 is not None and n1 is not None:
                        dist = ((p1[0] - p0[0]) ** 2 + (p1[1] - p0[1]) ** 2) ** 0.5
                        payload = (
                            {"action": "phone_screen_input", "cmd": "tap", "x": n1[0], "y": n1[1]}
                            if dist < 12
                            else {
                                "action": "phone_screen_input",
                                "cmd": "swipe",
                                "x1": n0[0],
                                "y1": n0[1],
                                "x2": n1[0],
                                "y2": n1[1],
                                "ms": 220,
                            }
                        )
                        threading.Thread(target=_ipc_call, args=(payload, ipc_port), daemon=True).start()
                self._drag_mode = None
                self._touch_down_pos = None
            super().mouseReleaseEvent(event)

        def wheelEvent(self, event) -> None:
            sr = self._screen_rect()
            srect = (sr.left(), sr.top(), sr.width(), sr.height())
            norm = map_window_to_normalized(event.position().x(), event.position().y(), srect, self._rotation_deg)
            if norm is not None:
                dy = event.angleDelta().y()
                y2 = max(0.05, min(0.95, norm[1] + (0.28 if dy > 0 else -0.28)))
                threading.Thread(
                    target=_ipc_call,
                    args=(
                        {"action": "phone_screen_input", "cmd": "swipe", "x1": norm[0], "y1": norm[1], "x2": norm[0], "y2": y2, "ms": 180},
                        ipc_port,
                    ),
                    daemon=True,
                ).start()

        def keyPressEvent(self, event) -> None:
            k = event.key()
            if k == Qt.Key.Key_Escape:
                self._send_nav("back")
                return
            if k == Qt.Key.Key_Backspace:
                threading.Thread(target=_ipc_call, args=({"action": "phone_screen_input", "cmd": "text", "text": "__BACKSPACE__"}, ipc_port), daemon=True).start()
                return
            if k in (Qt.Key.Key_Return, Qt.Key.Key_Enter):
                threading.Thread(target=_ipc_call, args=({"action": "phone_screen_input", "cmd": "text", "text": "\n"}, ipc_port), daemon=True).start()
                return
            txt = event.text()
            if txt and txt.isprintable():
                threading.Thread(target=_ipc_call, args=({"action": "phone_screen_input", "cmd": "text", "text": txt}, ipc_port), daemon=True).start()
                return
            super().keyPressEvent(event)

        def _on_frame(self, jpg_bytes: bytes) -> None:
            img = QImage.fromData(jpg_bytes, "JPG")
            if img.isNull():
                return
            self._latest_image = img
            self._last_jpg_bytes = jpg_bytes
            iw, ih = img.width(), img.height()
            if iw > 0 and ih > 0:
                is_land = iw > ih
                was_land = self._phone_w > self._phone_h
                new_aspect = iw / float(ih)
                if abs(new_aspect - self._aspect) > 0.08:
                    self._aspect = new_aspect
                    if is_land != was_land:
                        self._clamp_to_work_area(is_landscape=is_land)
                    self._sync_window_geometry()
            self.update()

        def _stop_ws(self) -> None:
            self._ws_running = False
            loop = self._ws_loop
            ws = self._ws_conn
            if loop is not None and ws is not None:
                try:
                    loop.call_soon_threadsafe(lambda: loop.create_task(ws.close()))
                except Exception:
                    pass

        def _start_ws(self) -> None:
            if self._ws_running:
                return
            self._ws_running = True

            def runner() -> None:
                import asyncio
                import websockets

                async def loop_fn() -> None:
                    self._ws_loop = asyncio.get_running_loop()
                    while self._ws_running:
                        try:
                            async with websockets.connect(
                                f"ws://127.0.0.1:{self._ws_port}/screen_viewer",
                                proxy=None,
                                max_size=12 * 1024 * 1024,
                            ) as ws:
                                self._ws_conn = ws
                                async for msg in ws:
                                    if not self._ws_running:
                                        break
                                    if isinstance(msg, bytes) and msg:
                                        self.frameReceived.emit(msg)
                        except Exception:
                            await asyncio.sleep(1.0)
                        finally:
                            self._ws_conn = None

                asyncio.run(loop_fn())

            threading.Thread(target=runner, daemon=True).start()

        def open_for_app(
            self,
            app_name: str,
            mode_label: str,
            ws_port: int = 8765,
            quality_tier: str = "auto",
        ) -> None:
            self._app_name = app_name
            self._ws_port = int(ws_port or 8765)
            self._quality_tier = str(quality_tier or "auto")
            short = {"auto": "AI", "4k": "4K", "2k": "2K", "1080p": "FHD", "720p": "ECO"}.get(self._quality_tier, "AI")
            self._qual_btn.setText(short)
            self._start_ws()
            self._clamp_to_work_area(is_landscape=(self._phone_w > self._phone_h))
            self._sync_window_geometry()
            self.show()
            if not self._win32_icon_applied and app_icon_path is not None:
                try:
                    self._win32_icon_applied = apply_win32_window_icon(int(self.winId()), app_icon_path)
                except Exception:
                    pass
            self.raise_()
            self.activateWindow()

        def hide_phone(self) -> None:
            self._hide_strip_timer.stop()
            self._stop_ws()
            threading.Thread(
                target=_ipc_call,
                args=({"action": "cleanup_multi_app"}, ipc_port),
                daemon=True,
            ).start()
            self.hide()

        def closeEvent(self, event) -> None:
            self.hide_phone()
            event.ignore()

    win = FramelessVirtualPhoneWindow()

    def poll_queue() -> None:
        try:
            while True:
                msg = msg_queue.get_nowait()
                ev = msg.get("event")
                if ev == "shutdown":
                    win._ws_running = False
                    win.hide()
                    app.quit()
                    return
                if ev == "show_app":
                    win.open_for_app(
                        str(msg.get("app_name") or "Phone"),
                        str(msg.get("mode_label") or "Virtual Phone"),
                        int(msg.get("ws_port") or 8765),
                        str(msg.get("quality_tier") or "auto"),
                    )
        except queue.Empty:
            pass

    t = QTimer()
    t.timeout.connect(poll_queue)
    t.start(60)
    app.exec()


def run_cli_main() -> None:
    port = DEFAULT_IPC_PORT
    if "--ipc-port" in sys.argv:
        idx = sys.argv.index("--ipc-port")
        if idx + 1 < len(sys.argv):
            try:
                port = int(sys.argv[idx + 1])
            except ValueError:
                pass
    if "--ui-worker" in sys.argv:
        _run_ui_worker(ipc_port=port)


if __name__ == "__main__":
    run_cli_main()
