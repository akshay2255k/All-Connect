"""
Multi-App Streaming Manager for All Connect:
- Primary Mode: Real Virtual Display via ADB / Wireless Debugging (Android 11+ / API 30+).
- Automatic Fallback Mode: Standalone movable Pop-Out App Window (100% zero-setup,
  works on all phones & 5G Global Cloud by streaming over /screen_viewer + IPC input).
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
from app_paths import get_data_dir, is_frozen
from notification_popup import encode_pipe_payload, decode_pipe_line

DEFAULT_IPC_PORT = 8767
MULTI_APP_LOG = get_data_dir() / "multi_app.log"
_FONT_FAMILIES = ["Segoe UI", "Nirmala UI", "Segoe UI Emoji", "Segoe UI Symbol"]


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
        self._created_overlay_vd = False
        self._vd_serial = ""
        self._orig_overlay_val: str | None = None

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
            return {"ok": bool(st.get("device_connected")), "message": "Wireless Debugging connected!" if st.get("device_connected") else "Paired — connect ADB port to finish", **st}
        except Exception as exc:
            return {"ok": False, "message": f"ADB error: {exc}"}

    def try_launch_virtual_display(self, package: str) -> tuple[bool, int]:
        st = self.get_adb_status()
        if not st.get("virtual_display_ready"):
            return False, 0
        adb = find_adb_exe()
        serial = str(st.get("serial") or "")
        if not adb or not serial:
            return False, 0
        cflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        try:
            orig_p = subprocess.run(
                [adb, "-s", serial, "shell", "settings", "get", "global", "overlay_display_devices"],
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=cflags,
            )
            orig_val = (orig_p.stdout or "").strip()
            self._vd_serial = serial
            self._orig_overlay_val = None if (not orig_val or orig_val.lower() == "null") else orig_val

            subprocess.run(
                [adb, "-s", serial, "shell", "settings", "put", "global", "overlay_display_devices", "540x1140/240"],
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=cflags,
            )
            self._created_overlay_vd = True
            time.sleep(0.35)
            dp = subprocess.run(
                [adb, "-s", serial, "shell", "dumpsys", "display"],
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=cflags,
            )
            dp_text = dp.stdout or ""
            sec_ids: list[int] = []
            for m in re.finditer(r"mDisplayId=(\d+)(.*?)(?=mDisplayId=\d+|\Z)", dp_text, re.S):
                did = int(m.group(1))
                block = m.group(2)
                if did > 0 and "ScreenCastService" not in block and "com.appu.allconnect" not in block:
                    sec_ids.append(did)
            if not sec_ids:
                self.cleanup_virtual_display()
                return False, 0
            disp_id = sec_ids[-1]
            res_p = subprocess.run(
                [adb, "-s", serial, "shell", "cmd", "package", "resolve-activity", "--brief", package],
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=cflags,
            )
            comp_pat = re.compile(rf"^{re.escape(package)}/[A-Za-z0-9_.$]+$")
            comp_lines = [ln.strip() for ln in (res_p.stdout or "").splitlines() if comp_pat.match(ln.strip())]
            if not comp_lines:
                self.cleanup_virtual_display()
                return False, 0
            am_p = subprocess.run(
                [adb, "-s", serial, "shell", "am", "start", "--display", str(disp_id), "-n", comp_lines[-1]],
                capture_output=True,
                text=True,
                timeout=5,
                creationflags=cflags,
            )
            am_out = f"{am_p.stdout} {am_p.stderr}"
            if am_p.returncode != 0 or any(e in am_out for e in ("Error:", "SecurityException", "Exception")):
                self.cleanup_virtual_display()
                return False, 0
            return True, disp_id
        except Exception:
            self.cleanup_virtual_display()
            return False, 0

    def cleanup_virtual_display(self) -> None:
        if not self._created_overlay_vd:
            return
        self._created_overlay_vd = False
        adb = find_adb_exe()
        if not adb:
            return
        cmd_prefix = [adb, "-s", self._vd_serial] if self._vd_serial else [adb]
        try:
            if self._orig_overlay_val:
                args = cmd_prefix + ["shell", "settings", "put", "global", "overlay_display_devices", self._orig_overlay_val]
            else:
                args = cmd_prefix + ["shell", "settings", "delete", "global", "overlay_display_devices"]
            subprocess.run(
                args,
                capture_output=True,
                text=True,
                timeout=4,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        except Exception:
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
            print(f"[MULTI APP] Worker start failed: {exc}")
            self._proc = None
            return None

    def show_window(self, app_name: str, package: str, mode_label: str) -> None:
        payload = {
            "event": "show_app",
            "app_name": app_name,
            "package": package,
            "mode_label": mode_label,
            "ws_port": int(self._ws_port),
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
    from PyQt6.QtCore import Qt, QTimer, pyqtSignal
    from PyQt6.QtGui import QFont, QImage, QPixmap
    from PyQt6.QtWidgets import (
        QApplication,
        QFrame,
        QHBoxLayout,
        QLabel,
        QPushButton,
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

    class PopOutAppWindow(QWidget):
        frameReceived = pyqtSignal(bytes)

        def __init__(self) -> None:
            super().__init__()
            self.setWindowTitle("All Connect — Pop-Out App")
            self.resize(410, 780)
            self._always_on_top = False
            self._muted = False
            self._down_pos = None
            self._ws_running = False
            self._ws_port = 8765
            self._ws_loop = None
            self._ws_conn = None
            self._ws_thread: threading.Thread | None = None
            self.frameReceived.connect(self._on_frame)
            self._build_ui()

        def _build_ui(self) -> None:
            from PyQt6.QtWidgets import QSizePolicy
            self.setStyleSheet("background-color: #0B101B; color: #F8FAFC;")
            root = QVBoxLayout(self)
            root.setContentsMargins(10, 8, 10, 8)
            root.setSpacing(8)

            hdr = QHBoxLayout()
            self.title_lbl = QLabel("Phone App", self)
            self.title_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.title_lbl.setStyleSheet("font-size: 13.5px; font-weight: 800; color: #F8FAFC;")
            hdr.addWidget(self.title_lbl, 1)

            self.mode_lbl = QLabel("Pop-Out Mirror", self)
            self.mode_lbl.setStyleSheet(
                "background: rgba(0,210,184,0.16); color: #00D2B8; border-radius: 8px; padding: 2px 8px; font-size: 10.5px; font-weight: 700;"
            )
            hdr.addWidget(self.mode_lbl)

            self.pin_btn = QPushButton("Pin", self)
            self.pin_btn.setStyleSheet("background: #161F33; border: 1px solid #334155; border-radius: 8px; padding: 4px 8px; font-size: 11px;")
            self.pin_btn.clicked.connect(self._toggle_pin)
            hdr.addWidget(self.pin_btn)
            root.addLayout(hdr)

            self.screen_lbl = QLabel("Connecting to app stream...", self)
            self.screen_lbl.setAlignment(Qt.AlignmentFlag.AlignCenter)
            self.screen_lbl.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Ignored)
            self.screen_lbl.setStyleSheet("background-color: #050811; border: 1px solid #1E293B; border-radius: 14px; color: #94A3B8;")
            self.screen_lbl.setMinimumSize(240, 420)
            root.addWidget(self.screen_lbl, 1)

            nav = QHBoxLayout()
            for label, key in (("Back", "back"), ("Home", "home"), ("Recents", "recents")):
                btn = QPushButton(label, self)
                btn.setStyleSheet("background: #161F33; border: 1px solid #334155; border-radius: 9px; padding: 6px 12px; font-size: 11.5px; font-weight: 700;")
                btn.clicked.connect(lambda _, k=key: self._send_nav(k))
                nav.addWidget(btn)
            root.addLayout(nav)

        def _toggle_pin(self) -> None:
            self._always_on_top = not self._always_on_top
            self.setWindowFlag(Qt.WindowType.WindowStaysOnTopHint, self._always_on_top)
            self.pin_btn.setText("Pinned" if self._always_on_top else "Pin")
            self.show()

        def _send_nav(self, key: str) -> None:
            threading.Thread(
                target=_ipc_call,
                args=({"action": "phone_screen_input", "cmd": "nav", "key": key}, ipc_port),
                daemon=True,
            ).start()

        def _rendered_pixmap_rect(self):
            geo = self.screen_lbl.geometry()
            pm = self.screen_lbl.pixmap()
            if pm is None or pm.isNull():
                return geo
            pw, ph = pm.width(), pm.height()
            rx = geo.left() + (geo.width() - pw) / 2.0
            ry = geo.top() + (geo.height() - ph) / 2.0
            from PyQt6.QtCore import QRectF
            return QRectF(rx, ry, float(max(1, pw)), float(max(1, ph)))

        def mousePressEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton:
                self._down_pos = event.position()
            super().mousePressEvent(event)

        def mouseReleaseEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton and self._down_pos is not None:
                p0 = self._down_pos
                p1 = event.position()
                self._down_pos = None
                r = self._rendered_pixmap_rect()
                if r.contains(p1):
                    nx1 = max(0.0, min(1.0, (p0.x() - r.left()) / max(1.0, r.width())))
                    ny1 = max(0.0, min(1.0, (p0.y() - r.top()) / max(1.0, r.height())))
                    nx2 = max(0.0, min(1.0, (p1.x() - r.left()) / max(1.0, r.width())))
                    ny2 = max(0.0, min(1.0, (p1.y() - r.top()) / max(1.0, r.height())))
                    dist = ((p1.x() - p0.x()) ** 2 + (p1.y() - p0.y()) ** 2) ** 0.5
                    payload = (
                        {"action": "phone_screen_input", "cmd": "tap", "x": nx2, "y": ny2}
                        if dist < 12
                        else {"action": "phone_screen_input", "cmd": "swipe", "x1": nx1, "y1": ny1, "x2": nx2, "y2": ny2, "ms": 220}
                    )
                    threading.Thread(target=_ipc_call, args=(payload, ipc_port), daemon=True).start()
            super().mouseReleaseEvent(event)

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
            pm = QPixmap.fromImage(img).scaled(
                self.screen_lbl.size(),
                Qt.AspectRatioMode.KeepAspectRatio,
                Qt.TransformationMode.SmoothTransformation,
            )
            self.screen_lbl.setPixmap(pm)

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
                            async with websockets.connect(f"ws://127.0.0.1:{self._ws_port}/screen_viewer", proxy=None) as ws:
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

            t = threading.Thread(target=runner, daemon=True)
            self._ws_thread = t
            t.start()

        def open_for_app(self, app_name: str, mode_label: str, ws_port: int = 8765) -> None:
            self._ws_port = int(ws_port or 8765)
            self.setWindowTitle(f"{app_name} — All Connect")
            self.title_lbl.setText(app_name)
            self.mode_lbl.setText(mode_label)
            self._start_ws()
            self.show()
            self.raise_()
            self.activateWindow()

        def closeEvent(self, event) -> None:
            self._stop_ws()
            threading.Thread(
                target=_ipc_call,
                args=({"action": "cleanup_multi_app"}, ipc_port),
                daemon=True,
            ).start()
            event.ignore()
            self.hide()

    win = PopOutAppWindow()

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
                        str(msg.get("app_name") or "Phone App"),
                        str(msg.get("mode_label") or "Pop-Out Mirror"),
                        int(msg.get("ws_port") or 8765),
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
