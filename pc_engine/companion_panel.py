"""
Desktop Companion Mini Side Panel (Windows 11 Liquid Glass Drawer).
Triggered via Ctrl+Alt+A, System Tray, or the Windows app Companion button.
Auto-hides on outside click / Esc and never pops over fullscreen games or VLC Cinema.
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
import json
import os
from pathlib import Path
import queue
import socket
import subprocess
import sys
import threading
import time
from typing import Any

from app_paths import get_data_dir, is_frozen
from notification_popup import encode_pipe_payload, decode_pipe_line

DEFAULT_IPC_PORT = 8767
PANEL_LOG_PATH = get_data_dir() / "companion_panel.log"
PANEL_OPEN_FLAG = get_data_dir() / "companion_panel_open.flag"
_FONT_FAMILIES = ["Nirmala UI", "Segoe UI", "Segoe UI Emoji", "Segoe UI Symbol"]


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


def is_foreground_fullscreen() -> bool:
    if sys.platform != "win32":
        return False
    try:
        user32 = ctypes.windll.user32
        hwnd = user32.GetForegroundWindow()
        if not hwnd:
            return False
        rect = wintypes.RECT()
        if not user32.GetWindowRect(hwnd, ctypes.byref(rect)):
            return False
        # Exclude desktop/shell windows and normal maximized windows (with caption/thickframe)
        cls_buf = ctypes.create_unicode_buffer(64)
        user32.GetClassNameW(hwnd, cls_buf, 64)
        if cls_buf.value in ("Progman", "WorkerW", "Shell_TrayWnd"):
            return False
        GWL_STYLE = -16
        WS_CAPTION = 0x00C00000
        WS_THICKFRAME = 0x00040000
        style = user32.GetWindowLongW(hwnd, GWL_STYLE)
        if (style & WS_CAPTION) == WS_CAPTION or (style & WS_THICKFRAME):
            return False

        class MONITORINFO(ctypes.Structure):
            _fields_ = [
                ("cbSize", wintypes.DWORD),
                ("rcMonitor", wintypes.RECT),
                ("rcWork", wintypes.RECT),
                ("dwFlags", wintypes.DWORD),
            ]

        MONITOR_DEFAULTTONEAREST = 2
        hmon = user32.MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)
        if hmon:
            mi = MONITORINFO()
            mi.cbSize = ctypes.sizeof(MONITORINFO)
            if user32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
                mr = mi.rcMonitor
                return (
                    rect.left <= mr.left
                    and rect.top <= mr.top
                    and rect.right >= mr.right
                    and rect.bottom >= mr.bottom
                )

        sw = user32.GetSystemMetrics(0)
        sh = user32.GetSystemMetrics(1)
        w = rect.right - rect.left
        h = rect.bottom - rect.top
        return rect.left <= 0 and rect.top <= 0 and w >= sw and h >= sh
    except Exception:
        return False


class CompanionPanelManager:
    def __init__(self, ipc_port: int = DEFAULT_IPC_PORT) -> None:
        self._ipc_port = ipc_port
        self._lock = threading.Lock()
        self._proc: subprocess.Popen[str] | None = None
        self._err_fh = None
        self._open_expected = False
        try:
            PANEL_OPEN_FLAG.unlink(missing_ok=True)
        except OSError:
            pass

    def _ensure_worker_locked(self) -> subprocess.Popen[str] | None:
        if self._proc is not None and self._proc.poll() is None:
            return self._proc
        try:
            if self._err_fh is not None:
                try:
                    self._err_fh.close()
                except Exception:
                    pass
            self._err_fh = open(PANEL_LOG_PATH, "a", encoding="utf-8", buffering=1)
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
                    "companion-panel",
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
            print(f"[COMPANION PANEL] Worker start failed: {exc}")
            self._proc = None
            return None

    def is_open(self) -> bool:
        with self._lock:
            alive = self._proc is not None and self._proc.poll() is None
            if not alive:
                self._open_expected = False
                return False
        return PANEL_OPEN_FLAG.is_file()

    def toggle(self) -> bool:
        if is_foreground_fullscreen():
            return self.is_open()
        next_state = not self.is_open()
        self._open_expected = next_state
        self._send_cmd({"event": "toggle"})
        return next_state

    def show(self) -> None:
        if is_foreground_fullscreen():
            return
        self._open_expected = True
        self._send_cmd({"event": "show"})

    def hide(self) -> None:
        self._open_expected = False
        self._send_cmd({"event": "hide"})

    def _send_cmd(self, payload: dict[str, Any]) -> None:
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
        self._open_expected = False
        try:
            PANEL_OPEN_FLAG.unlink(missing_ok=True)
        except OSError:
            pass
        with self._lock:
            proc = self._proc
            self._proc = None
            err_fh = self._err_fh
            self._err_fh = None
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
    from PyQt6.QtCore import QEvent, QPoint, QPropertyAnimation, QEasingCurve, Qt, QTimer, pyqtSignal
    from PyQt6.QtGui import QColor, QFont, QPainter, QPainterPath, QPixmap
    from PyQt6.QtWidgets import (
        QApplication,
        QFrame,
        QGraphicsDropShadowEffect,
        QHBoxLayout,
        QLabel,
        QLineEdit,
        QPushButton,
        QScrollArea,
        QVBoxLayout,
        QWidget,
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
    base_font = QFont("Segoe UI", 10)
    base_font.setFamilies(_FONT_FAMILIES)
    app.setFont(base_font)

    class DropZoneFrame(QFrame):
        filesDropped = pyqtSignal(list)

        def __init__(self, parent=None) -> None:
            super().__init__(parent)
            self.setAcceptDrops(True)
            self.setObjectName("DropZone")

        def dragEnterEvent(self, event) -> None:
            if event.mimeData().hasUrls():
                event.acceptProposedAction()

        def dropEvent(self, event) -> None:
            urls = event.mimeData().urls()
            paths = [u.toLocalFile() for u in urls if u.isLocalFile() and u.toLocalFile()]
            if paths:
                self.filesDropped.emit(paths)

    class CompanionSidePanel(QWidget):
        dataLoaded = pyqtSignal(dict)
        actionBanner = pyqtSignal(str)

        def __init__(self) -> None:
            super().__init__()
            self.setWindowFlags(
                Qt.WindowType.FramelessWindowHint
                | Qt.WindowType.WindowStaysOnTopHint
                | Qt.WindowType.Tool
            )
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self._width = 368
            self._height = 660
            self._margin = 12
            self.setFixedSize(self._width + self._margin * 2, self._height + self._margin * 2)
            self._anim: QPropertyAnimation | None = None
            self._phone_connected = False
            self._dnd_enabled = False
            self._is_ringing = False
            self._fetching = False
            self._last_notif_sig: tuple = ()
            self._last_auto_hide_ts = 0.0
            self._last_refresh_ts = 0.0
            self._refresh_timer = QTimer(self)
            self._refresh_timer.timeout.connect(self._fetch_state_async)
            self.dataLoaded.connect(self._apply_state)
            self.actionBanner.connect(self._show_status_hint)
            try:
                PANEL_OPEN_FLAG.unlink(missing_ok=True)
            except OSError:
                pass
            self._build_ui()

        def _build_ui(self) -> None:
            font_stack = "'Nirmala UI', 'Segoe UI', 'Segoe UI Emoji', 'Segoe UI Symbol', sans-serif"
            outer = QVBoxLayout(self)
            outer.setContentsMargins(self._margin, self._margin, self._margin, self._margin)

            self.card = QFrame(self)
            self.card.setObjectName("PanelCard")
            shadow = QGraphicsDropShadowEffect(self.card)
            shadow.setBlurRadius(28)
            shadow.setXOffset(-4)
            shadow.setYOffset(6)
            shadow.setColor(QColor(0, 0, 0, 190))
            self.card.setGraphicsEffect(shadow)
            outer.addWidget(self.card)

            root = QVBoxLayout(self.card)
            root.setContentsMargins(16, 14, 16, 14)
            root.setSpacing(10)

            # Header
            hdr = QHBoxLayout()
            self.phone_lbl = QLabel("All Connect", self.card)
            self.phone_lbl.setObjectName("PhoneTitle")
            self.phone_lbl.setTextFormat(Qt.TextFormat.PlainText)
            hdr.addWidget(self.phone_lbl, 1)

            self.mode_badge = QLabel("OFFLINE", self.card)
            self.mode_badge.setObjectName("ModeBadge")
            hdr.addWidget(self.mode_badge)

            self.batt_lbl = QLabel("--%", self.card)
            self.batt_lbl.setObjectName("BattLabel")
            hdr.addWidget(self.batt_lbl)

            close_btn = QPushButton("✕", self.card)
            close_btn.setObjectName("CloseBtn")
            close_btn.setFixedSize(24, 24)
            close_btn.clicked.connect(self.hide_panel)
            hdr.addWidget(close_btn)
            root.addLayout(hdr)

            self.hint_lbl = QLabel("Ctrl+Alt+A • Quick Phone Companion", self.card)
            self.hint_lbl.setObjectName("HintLabel")
            self.hint_lbl.setTextFormat(Qt.TextFormat.PlainText)
            root.addWidget(self.hint_lbl)

            # Quick Toggles Row
            toggles_row = QHBoxLayout()
            toggles_row.setSpacing(6)
            self.btn_wifi = QPushButton("Wi-Fi", self.card)
            self.btn_bt = QPushButton("BT", self.card)
            self.btn_hotspot = QPushButton("Hotspot", self.card)
            self.btn_dnd = QPushButton("DND", self.card)
            self.btn_ring = QPushButton("Ring", self.card)
            for b, cmd in (
                (self.btn_wifi, "toggle_wifi"),
                (self.btn_bt, "toggle_bluetooth"),
                (self.btn_hotspot, "toggle_hotspot"),
                (self.btn_dnd, "set_dnd"),
                (self.btn_ring, "ring_phone"),
            ):
                b.setObjectName("QuickBtn")
                b.setCursor(Qt.CursorShape.PointingHandCursor)
                b.clicked.connect(lambda _, c=cmd: self._run_quick_cmd(c))
                toggles_row.addWidget(b)
            self.btn_hotspot.hide()
            root.addLayout(toggles_row)

            # Clipboard + SMS snippet bar
            clip_row = QHBoxLayout()
            self.sms_lbl = QLabel("Offline", self.card)
            self.sms_lbl.setObjectName("SmsSnippet")
            self.sms_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.sms_lbl.setWordWrap(True)
            clip_row.addWidget(self.sms_lbl, 1)

            clip_btn = QPushButton("Send Clipboard", self.card)
            clip_btn.setObjectName("AccentBtn")
            clip_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            clip_btn.clicked.connect(self._send_clipboard)
            clip_row.addWidget(clip_btn)
            root.addLayout(clip_row)

            # Notifications Scroll List
            notif_hdr = QLabel("RECENT NOTIFICATIONS", self.card)
            notif_hdr.setObjectName("SectionHdr")
            root.addWidget(notif_hdr)

            self.scroll = QScrollArea(self.card)
            self.scroll.setWidgetResizable(True)
            self.scroll.setFrameShape(QFrame.Shape.NoFrame)
            self.scroll.setStyleSheet("background: transparent;")
            self.notif_container = QWidget()
            self.notif_container.setStyleSheet("background: transparent;")
            self.notif_layout = QVBoxLayout(self.notif_container)
            self.notif_layout.setContentsMargins(0, 0, 4, 0)
            self.notif_layout.setSpacing(8)
            self.notif_layout.addStretch(1)
            self.scroll.setWidget(self.notif_container)
            root.addWidget(self.scroll, 1)

            # Drag & Drop File Zone
            self.drop_zone = DropZoneFrame(self.card)
            dz_lay = QHBoxLayout(self.drop_zone)
            dz_lay.setContentsMargins(12, 10, 12, 10)
            dz_lbl = QLabel("Drop files here to send to Phone immediately", self.drop_zone)
            dz_lbl.setObjectName("DropLabel")
            dz_lbl.setAlignment(Qt.AlignmentFlag.AlignCenter)
            dz_lay.addWidget(dz_lbl)
            self.drop_zone.filesDropped.connect(self._on_files_dropped)
            root.addWidget(self.drop_zone)

            self.setStyleSheet(
                """
                QFrame#PanelCard {
                    background-color: rgba(13, 19, 33, 245);
                    border: 1.5px solid rgba(0, 210, 184, 0.45);
                    border-radius: 18px;
                }
                QLabel#PhoneTitle {
                    color: #F8FAFC; font-size: 14px; font-weight: 800;
                }
                QLabel#ModeBadge {
                    background-color: rgba(0, 210, 184, 0.16); color: #00D2B8;
                    border-radius: 8px; padding: 2px 7px; font-size: 10px; font-weight: 800;
                }
                QLabel#BattLabel {
                    color: #CBD5E1; font-size: 11px; font-weight: 700;
                }
                QLabel#HintLabel {
                    color: #64748B; font-size: 11px;
                }
                QLabel#SectionHdr {
                    color: #94A3B8; font-size: 10px; font-weight: 800; letter-spacing: 0.8px;
                }
                QLabel#SmsSnippet {
                    color: #CBD5E1; font-size: 11px;
                }
                QPushButton#CloseBtn {
                    background-color: rgba(148,163,184,0.14); color: #94A3B8;
                    border: none; border-radius: 12px; font-weight: 700;
                }
                QPushButton#CloseBtn:hover {
                    background-color: rgba(239,68,68,0.25); color: #F87171;
                }
                QPushButton#QuickBtn {
                    background-color: #161F33; color: #E2E8F0;
                    border: 1px solid rgba(148,163,184,0.22); border-radius: 9px;
                    padding: 6px 8px; font-size: 11px; font-weight: 700;
                }
                QPushButton#QuickBtn:hover {
                    border-color: #00D2B8; color: #00D2B8;
                }
                QPushButton#AccentBtn {
                    background-color: #00D2B8; color: #061311; border: none;
                    border-radius: 9px; padding: 6px 10px; font-size: 11px; font-weight: 800;
                }
                QFrame#NotifItem {
                    background-color: #141D30; border: 1px solid rgba(148,163,184,0.18);
                    border-radius: 12px;
                }
                QFrame#DropZone {
                    background-color: rgba(0, 210, 184, 0.08);
                    border: 1.5px dashed rgba(0, 210, 184, 0.5);
                    border-radius: 12px;
                }
                QLabel#DropLabel {
                    color: #00D2B8; font-size: 11.5px; font-weight: 700;
                }
                """
            )

        def _show_status_hint(self, text: str) -> None:
            self.hint_lbl.setText(text)

        def _run_quick_cmd(self, cmd: str) -> None:
            def worker() -> None:
                if cmd == "ring_phone":
                    res = _ipc_call({"action": "phone_control", "command": "ring_phone", "ring": not self._is_ringing}, ipc_port=ipc_port)
                elif cmd == "set_dnd":
                    res = _ipc_call({"action": "phone_control", "command": "set_dnd", "enabled": not self._dnd_enabled}, ipc_port=ipc_port)
                else:
                    res = _ipc_call({"action": "phone_control", "command": cmd}, ipc_port=ipc_port)
                msg = str(res.get("message") or ("Done" if res.get("ok") else "Failed"))
                self.actionBanner.emit(msg)
                self._fetch_state_async()

            threading.Thread(target=worker, daemon=True).start()

        def _send_clipboard(self) -> None:
            def worker() -> None:
                res = _ipc_call({"action": "send_clipboard_to_phone"}, ipc_port=ipc_port)
                self.actionBanner.emit(str(res.get("message") or "Clipboard synced"))

            threading.Thread(target=worker, daemon=True).start()

        def _on_files_dropped(self, paths: list[str]) -> None:
            def worker() -> None:
                res = _ipc_call(
                    {"action": "send_files", "paths": paths},
                    ipc_port=ipc_port,
                    timeout=15.0,
                )
                self.actionBanner.emit(str(res.get("message") or f"Sending {len(paths)} file(s)..."))

            threading.Thread(target=worker, daemon=True).start()

        def _fetch_state_async(self) -> None:
            if self._fetching:
                return
            self._fetching = True

            def worker() -> None:
                try:
                    st = _ipc_call({"action": "get_status", "omit_wallpaper": True}, ipc_port=ipc_port, timeout=3.0)
                    notifs = _ipc_call({"action": "get_notifications"}, ipc_port=ipc_port, timeout=3.0)
                    self.dataLoaded.emit({"status": st, "notifs": notifs})
                finally:
                    self._fetching = False

            threading.Thread(target=worker, daemon=True).start()

        def _style_toggle_btn(self, btn: QPushButton, active: bool, accent: str = "#00D2B8") -> None:
            if active:
                btn.setStyleSheet(
                    f"background-color: rgba(0,210,184,0.18); color: {accent}; "
                    f"border: 1px solid {accent}; border-radius: 9px; padding: 6px 8px; font-size: 11px; font-weight: 800;"
                )
            else:
                btn.setStyleSheet("")

        def _has_active_reply_input(self) -> bool:
            for inp in self.notif_container.findChildren(QLineEdit):
                if inp.hasFocus() or inp.text().strip():
                    return True
            return False

        def _apply_state(self, bundle: dict[str, Any]) -> None:
            st = bundle.get("status") or {}
            ps = st.get("phone_state") or {}
            self._phone_connected = bool(st.get("connected_devices"))
            pname = str(ps.get("phone_name") or "All Connect").strip()
            self.phone_lbl.setText(pname)
            mode = str(st.get("connection_mode") or "offline").upper()
            self.mode_badge.setText(mode if self._phone_connected else "OFFLINE")
            batt = ps.get("battery_percent")
            chg = " ⚡" if ps.get("is_charging") else ""
            if self._phone_connected and isinstance(batt, (int, float)) and batt > 0:
                self.batt_lbl.setText(f"{int(batt)}%{chg}")
            else:
                self.batt_lbl.setText("--%")

            wifi_on = bool(ps.get("wifi_connected"))
            bt_on = bool(ps.get("bluetooth_connected"))
            hs_on = bool(ps.get("hotspot_enabled"))
            self._dnd_enabled = bool(ps.get("dnd_enabled"))
            self._is_ringing = bool(ps.get("is_ringing"))
            self._style_toggle_btn(self.btn_wifi, self._phone_connected and wifi_on)
            self._style_toggle_btn(self.btn_bt, self._phone_connected and bt_on, "#3B82F6")
            if self._phone_connected and hs_on:
                self.btn_hotspot.show()
                self._style_toggle_btn(self.btn_hotspot, True, "#F59E0B")
            else:
                self.btn_hotspot.hide()
            self._style_toggle_btn(self.btn_dnd, self._phone_connected and self._dnd_enabled, "#A855F7")
            self.btn_ring.setText("Stop Ring" if self._is_ringing else "Ring")
            self._style_toggle_btn(self.btn_ring, self._phone_connected and self._is_ringing, "#EF4444")

            notifs_raw = (bundle.get("notifs") or {}).get("notifications") or []
            sms_snip = ""
            for n in notifs_raw:
                pkg = str(n.get("package_name") or "").lower()
                aname = str(n.get("app_name") or "").lower()
                if "messaging" in pkg or "sms" in aname or "messages" in aname:
                    t = str(n.get("title") or "").strip()
                    b = str(n.get("text") or "").strip()
                    sms_snip = f"SMS • {t}: {b}" if t else f"SMS • {b}"
                    break
            if sms_snip:
                self.sms_lbl.setText(sms_snip[:70] + ("..." if len(sms_snip) > 70 else ""))
            else:
                self.sms_lbl.setText("Connected • Ready" if self._phone_connected else "Offline")

            sig = tuple(
                (str(n.get("id") or ""), str(n.get("notif_key") or ""), str(n.get("title") or ""), str(n.get("text") or ""))
                for n in notifs_raw[:5]
            )
            if sig == self._last_notif_sig or self._has_active_reply_input():
                return
            self._last_notif_sig = sig

            while self.notif_layout.count() > 1:
                it = self.notif_layout.takeAt(0)
                if it.widget() is not None:
                    it.widget().deleteLater()

            if not notifs_raw:
                empty = QLabel("No recent notifications", self.notif_container)
                empty.setStyleSheet("color: #64748B; font-size: 12px; padding: 8px;")
                self.notif_layout.insertWidget(0, empty)
            else:
                for n in notifs_raw[:5]:
                    card = self._make_notif_card(n)
                    self.notif_layout.insertWidget(self.notif_layout.count() - 1, card)

        def _make_notif_card(self, n: dict[str, Any]) -> QFrame:
            frame = QFrame(self.notif_container)
            frame.setObjectName("NotifItem")
            lay = QVBoxLayout(frame)
            lay.setContentsMargins(10, 8, 10, 8)
            lay.setSpacing(5)

            top = QHBoxLayout()
            icon_lbl = QLabel(frame)
            icon_lbl.setFixedSize(26, 26)
            icon_path = str(n.get("icon_path") or "").strip()
            if icon_path and os.path.isfile(icon_path):
                pm = QPixmap(icon_path)
                if not pm.isNull():
                    scaled = pm.scaled(26, 26, Qt.AspectRatioMode.KeepAspectRatioByExpanding, Qt.TransformationMode.SmoothTransformation)
                    rounded = QPixmap(26, 26)
                    rounded.fill(Qt.GlobalColor.transparent)
                    p = QPainter(rounded)
                    p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
                    cp = QPainterPath()
                    cp.addRoundedRect(0, 0, 26, 26, 7, 7)
                    p.setClipPath(cp)
                    p.drawPixmap(0, 0, scaled)
                    p.end()
                    icon_lbl.setPixmap(rounded)
            top.addWidget(icon_lbl)

            app_lbl = QLabel(str(n.get("app_name") or "Phone"), frame)
            app_lbl.setTextFormat(Qt.TextFormat.PlainText)
            app_lbl.setStyleSheet("color: #00D2B8; font-size: 11px; font-weight: 700;")
            top.addWidget(app_lbl, 1)

            nkey = str(n.get("notif_key") or "").strip()
            nid = str(n.get("id") or "").strip()
            d_btn = QPushButton("✕", frame)
            d_btn.setFixedSize(20, 20)
            d_btn.setStyleSheet("background: transparent; color: #94A3B8; border: none; font-weight: 700;")
            d_btn.clicked.connect(lambda _, k=nkey, i=nid: self._dismiss_notif(k, i))
            top.addWidget(d_btn)
            lay.addLayout(top)

            title = str(n.get("title") or "").strip()
            body = str(n.get("text") or "").strip()
            if title:
                tl = QLabel(title, frame)
                tl.setWordWrap(True)
                tl.setTextFormat(Qt.TextFormat.PlainText)
                tl.setStyleSheet("color: #F8FAFC; font-size: 12px; font-weight: 700;")
                lay.addWidget(tl)
            if body:
                bl = QLabel(body[:140], frame)
                bl.setWordWrap(True)
                bl.setTextFormat(Qt.TextFormat.PlainText)
                bl.setStyleSheet("color: #CBD5E1; font-size: 11.5px;")
                lay.addWidget(bl)

            if n.get("can_reply") and nkey:
                rep_row = QHBoxLayout()
                inp = QLineEdit(frame)
                inp.setPlaceholderText("Quick reply...")
                inp.setStyleSheet("background: #0B101B; color: #F8FAFC; border: 1px solid #334155; border-radius: 7px; padding: 3px 6px; font-size: 11px;")
                sbtn = QPushButton("Send", frame)
                sbtn.setStyleSheet("background: #00D2B8; color: #061311; border: none; border-radius: 7px; padding: 4px 8px; font-size: 10.5px; font-weight: 800;")
                sbtn.clicked.connect(lambda _, k=nkey, box=inp: self._send_reply(k, box))
                inp.returnPressed.connect(lambda k=nkey, box=inp: self._send_reply(k, box))
                rep_row.addWidget(inp, 1)
                rep_row.addWidget(sbtn)
                lay.addLayout(rep_row)
            return frame

        def _dismiss_notif(self, nkey: str, nid: str) -> None:
            def worker() -> None:
                _ipc_call({"action": "dismiss_notification", "notif_key": nkey, "id": nid}, ipc_port=ipc_port)
                self._fetch_state_async()

            threading.Thread(target=worker, daemon=True).start()

        def _send_reply(self, nkey: str, box: QLineEdit) -> None:
            txt = box.text().strip()
            if not txt:
                return
            box.clear()

            def worker() -> None:
                res = _ipc_call({"action": "reply_notification", "notif_key": nkey, "reply_text": txt}, ipc_port=ipc_port)
                self.actionBanner.emit(str(res.get("message") or "Reply sent"))

            threading.Thread(target=worker, daemon=True).start()

        def show_panel(self) -> None:
            screen = QApplication.primaryScreen()
            avail = screen.availableGeometry() if screen else None
            if avail is not None:
                end_x = avail.right() - self.width() + self._margin - 10
                end_y = avail.top() + max(16, (avail.height() - self.height()) // 2)
            else:
                end_x, end_y = 900, 120
            start_pos = QPoint(end_x + 40, end_y)
            end_pos = QPoint(end_x, end_y)
            self.move(start_pos)
            self.show()
            self.activateWindow()
            self.raise_()
            self._anim = QPropertyAnimation(self, b"pos", self)
            self._anim.setDuration(190)
            self._anim.setStartValue(start_pos)
            self._anim.setEndValue(end_pos)
            self._anim.setEasingCurve(QEasingCurve.Type.OutCubic)
            self._anim.start()
            try:
                PANEL_OPEN_FLAG.write_text("1", encoding="utf-8")
            except OSError:
                pass
            self._fetch_state_async()
            self._refresh_timer.start(2500)

        def hide_panel(self) -> None:
            self._refresh_timer.stop()
            try:
                PANEL_OPEN_FLAG.unlink(missing_ok=True)
            except OSError:
                pass
            self.hide()

        def keyPressEvent(self, event) -> None:
            if event.key() == Qt.Key.Key_Escape:
                self.hide_panel()
                return
            super().keyPressEvent(event)

        def changeEvent(self, event) -> None:
            if event.type() == QEvent.Type.ActivationChange and not self.isActiveWindow():
                if self.isVisible():
                    self._last_auto_hide_ts = time.monotonic()
                self.hide_panel()
            super().changeEvent(event)

    panel = CompanionSidePanel()

    def poll_queue() -> None:
        try:
            while True:
                msg = msg_queue.get_nowait()
                ev = msg.get("event")
                if ev == "shutdown":
                    panel.hide_panel()
                    app.quit()
                    return
                if ev == "toggle":
                    if panel.isVisible():
                        panel.hide_panel()
                    elif (time.monotonic() - panel._last_auto_hide_ts) < 0.35:
                        panel.hide_panel()
                    else:
                        panel.show_panel()
                elif ev == "show":
                    panel.show_panel()
                elif ev == "hide":
                    panel.hide_panel()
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
