from __future__ import annotations

import base64
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path


def _format_bytes(num_bytes: int) -> str:
    value = float(max(0, num_bytes))
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            if unit == "B":
                return f"{int(value)} B"
            return f"{value:.2f} {unit}"
        value /= 1024.0
    return f"{num_bytes} B"


def _format_duration(seconds: float) -> str:
    total = max(0, int(seconds))
    hrs, rem = divmod(total, 3600)
    mins, secs = divmod(rem, 60)
    if hrs > 0:
        return f"{hrs}:{mins:02d}:{secs:02d}"
    return f"{mins:02d}:{secs:02d}"


def _format_speed(speed_mbs: float) -> str:
    mbps = max(0.0, speed_mbs * 8.0)
    return f"{mbps:.0f} Mbps ({speed_mbs:.1f} MB/s)"


def encode_pipe_payload(payload: dict) -> bytes:
    raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    return b"B64:" + base64.b64encode(raw) + b"\n"


def decode_pipe_line(raw_line: bytes | str) -> dict | None:
    if isinstance(raw_line, bytes):
        text = raw_line.decode("utf-8", errors="replace").strip()
    else:
        text = str(raw_line).strip()
    if not text:
        return None
    if text.startswith("B64:"):
        try:
            raw_json = base64.b64decode(text[4:].encode("ascii")).decode("utf-8", errors="replace")
            obj = json.loads(raw_json)
            return obj if isinstance(obj, dict) else None
        except Exception:
            return None
    try:
        obj = json.loads(text)
        return obj if isinstance(obj, dict) else None
    except Exception:
        return None


class TransferPopupManager:
    """Isolated PyQt6 Turbo Transfer popup (Live Time + Channel + Mbps, zero tkinter)."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._proc: subprocess.Popen[bytes] | None = None

    def _ensure_started(self) -> subprocess.Popen[bytes] | None:
        with self._lock:
            if self._proc is not None and self._proc.poll() is None:
                return self._proc
            if getattr(sys, "frozen", False):
                cmd = [sys.executable, "--mode", "transfer-popup"]
            else:
                cmd = [sys.executable, str(Path(__file__).resolve()), "--ui-worker"]
            kw: dict = {
                "stdin": subprocess.PIPE,
                "stdout": subprocess.DEVNULL,
                "stderr": subprocess.DEVNULL,
            }
            if sys.platform == "win32":
                kw["creationflags"] = subprocess.CREATE_NO_WINDOW
            try:
                self._proc = subprocess.Popen(cmd, **kw)
            except Exception:
                self._proc = None
            return self._proc

    def _send(self, payload: dict) -> None:
        proc = self._ensure_started()
        if proc is None or proc.stdin is None:
            return
        try:
            proc.stdin.write(encode_pipe_payload(payload))
            proc.stdin.flush()
        except Exception:
            with self._lock:
                self._proc = None

    def start_batch(
        self,
        batch_id: str,
        total_files: int,
        total_bytes: int,
        direction: str = "receive",
        channel_mode: str = "Single Channel (Local Wi-Fi)",
    ) -> None:
        self._send(
            {
                "event": "batch_start",
                "batch_id": batch_id,
                "total_files": total_files,
                "total_bytes": total_bytes,
                "direction": direction,
                "channel_mode": channel_mode,
            }
        )

    def update_progress(
        self,
        batch_id: str,
        file_name: str,
        current_index: int,
        total_files: int,
        batch_received: int,
        batch_total: int,
        speed_mbs: float,
        direction: str = "receive",
        channel_mode: str = "Single Channel (Local Wi-Fi)",
        elapsed_sec: float = 0.0,
    ) -> None:
        self._send(
            {
                "event": "progress",
                "batch_id": batch_id,
                "file_name": file_name,
                "current_index": current_index,
                "total_files": total_files,
                "batch_received": batch_received,
                "batch_total": batch_total,
                "speed_mbs": speed_mbs,
                "direction": direction,
                "channel_mode": channel_mode,
                "elapsed_sec": elapsed_sec,
            }
        )

    def finish_batch(
        self,
        batch_id: str,
        files_received: int,
        total_bytes: int,
        avg_speed_mbs: float,
        save_dir: str = "",
        direction: str = "receive",
        channel_mode: str = "Single Channel (Local Wi-Fi)",
        elapsed_sec: float = 0.0,
    ) -> None:
        self._send(
            {
                "event": "batch_done",
                "batch_id": batch_id,
                "files_received": files_received,
                "total_bytes": total_bytes,
                "avg_speed_mbs": avg_speed_mbs,
                "save_dir": save_dir,
                "direction": direction,
                "channel_mode": channel_mode,
                "elapsed_sec": elapsed_sec,
            }
        )

    def show_error(self, batch_id: str, message: str) -> None:
        self._send(
            {
                "event": "error",
                "batch_id": batch_id,
                "message": message,
            }
        )

    def stop(self) -> None:
        with self._lock:
            proc = self._proc
            self._proc = None
        if proc is not None and proc.poll() is None:
            try:
                if proc.stdin is not None:
                    proc.stdin.write(encode_pipe_payload({"event": "shutdown"}))
                    proc.stdin.flush()
                proc.wait(timeout=1.5)
            except Exception:
                try:
                    proc.terminate()
                except Exception:
                    pass


def run_transfer_popup_ui_main() -> int:
    try:
        from PyQt6.QtCore import QTimer, Qt
        from PyQt6.QtGui import QFont
        from PyQt6.QtWidgets import (
            QApplication,
            QFrame,
            QHBoxLayout,
            QLabel,
            QProgressBar,
            QPushButton,
            QVBoxLayout,
            QWidget,
        )
    except Exception:
        return 1

    import queue

    app = QApplication(sys.argv[:1])
    app.setQuitOnLastWindowClosed(False)

    win = QWidget()
    win.setWindowTitle("All Connect Transfer")
    win.setWindowFlags(
        Qt.WindowType.FramelessWindowHint
        | Qt.WindowType.WindowStaysOnTopHint
        | Qt.WindowType.Tool
    )
    win.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
    win.setFixedSize(412, 186)

    outer = QVBoxLayout(win)
    outer.setContentsMargins(0, 0, 0, 0)

    card = QFrame()
    card.setObjectName("card")
    card.setStyleSheet(
        "#card { background-color: #131B2E; border: 1px solid #00D2B8; border-radius: 12px; }"
    )
    outer.addWidget(card)

    vbox = QVBoxLayout(card)
    vbox.setContentsMargins(14, 12, 14, 12)
    vbox.setSpacing(6)

    header = QHBoxLayout()
    title_lbl = QLabel("All Connect • Turbo Transfer")
    title_lbl.setFont(QFont("Segoe UI", 10, QFont.Weight.Bold))
    title_lbl.setStyleSheet("color: #00D2B8; background: transparent;")
    title_lbl.setTextFormat(Qt.TextFormat.PlainText)
    header.addWidget(title_lbl, 1)

    close_btn = QPushButton("✕")
    close_btn.setFixedSize(24, 22)
    close_btn.setStyleSheet(
        "QPushButton { background: transparent; color: #94A3B8; border: none; font-weight: bold; }"
        "QPushButton:hover { color: #FFFFFF; }"
    )
    header.addWidget(close_btn)
    vbox.addLayout(header)

    file_lbl = QLabel("Preparing transfer...")
    file_lbl.setFont(QFont("Segoe UI", 9))
    file_lbl.setStyleSheet("color: #E2E8F0; background: transparent;")
    file_lbl.setTextFormat(Qt.TextFormat.PlainText)
    vbox.addWidget(file_lbl)

    bar = QProgressBar()
    bar.setRange(0, 100)
    bar.setValue(0)
    bar.setTextVisible(False)
    bar.setFixedHeight(8)
    bar.setStyleSheet(
        "QProgressBar { background-color: #1E293B; border-radius: 4px; border: none; }"
        "QProgressBar::chunk { background-color: #00D2B8; border-radius: 4px; }"
    )
    vbox.addWidget(bar)

    stats_lbl = QLabel("0 B / 0 B • 0 Mbps")
    stats_lbl.setFont(QFont("Segoe UI", 9, QFont.Weight.DemiBold))
    stats_lbl.setStyleSheet("color: #38BDF8; background: transparent;")
    stats_lbl.setTextFormat(Qt.TextFormat.PlainText)
    vbox.addWidget(stats_lbl)

    meta_lbl = QLabel("Channel: Local Wi-Fi • Elapsed: 00:00")
    meta_lbl.setFont(QFont("Segoe UI", 8))
    meta_lbl.setStyleSheet("color: #94A3B8; background: transparent;")
    meta_lbl.setTextFormat(Qt.TextFormat.PlainText)
    vbox.addWidget(meta_lbl)

    btn_row = QHBoxLayout()
    btn_row.addStretch(1)
    open_btn = QPushButton("Open Folder")
    open_btn.setVisible(False)
    open_btn.setStyleSheet(
        "QPushButton { background-color: #00D2B8; color: #0B101B; border-radius: 6px; padding: 4px 12px; font-weight: bold; }"
        "QPushButton:hover { background-color: #14E6CC; }"
    )
    btn_row.addWidget(open_btn)
    vbox.addLayout(btn_row)

    state = {
        "batch_id": "",
        "hidden_for_batch": False,
        "save_dir": "",
        "active": False,
        "start_perf": 0.0,
    }

    auto_hide_timer = QTimer()
    auto_hide_timer.setSingleShot(True)

    def place_bottom_right() -> None:
        screen = app.primaryScreen()
        if screen is not None:
            geo = screen.availableGeometry()
            win.move(max(12, geo.right() - win.width() - 16), max(12, geo.bottom() - win.height() - 18))

    def hide_popup() -> None:
        auto_hide_timer.stop()
        state["hidden_for_batch"] = True
        win.hide()

    def open_save_folder() -> None:
        save_dir = state["save_dir"]
        if save_dir and os.path.isdir(save_dir):
            try:
                if sys.platform == "win32":
                    os.startfile(save_dir)
                else:
                    subprocess.Popen(["xdg-open", save_dir])
            except Exception:
                pass

    auto_hide_timer.timeout.connect(hide_popup)
    close_btn.clicked.connect(hide_popup)
    open_btn.clicked.connect(open_save_folder)

    ev_q: queue.Queue[dict] = queue.Queue()

    def stdin_reader() -> None:
        buf_in = getattr(sys.stdin, "buffer", None)
        if buf_in is None:
            return
        while True:
            raw = buf_in.readline()
            if not raw:
                ev_q.put({"event": "shutdown"})
                break
            msg = decode_pipe_line(raw)
            if msg is not None:
                ev_q.put(msg)

    threading.Thread(target=stdin_reader, daemon=True).start()

    def poll_events() -> None:
        while True:
            try:
                item = ev_q.get_nowait()
            except queue.Empty:
                break
            ev = item.get("event")
            if ev == "shutdown":
                app.quit()
                return

            bid = str(item.get("batch_id", ""))
            if ev == "batch_start":
                state["batch_id"] = bid
                state["hidden_for_batch"] = False
                state["save_dir"] = ""
                state["active"] = True
                state["start_perf"] = time.perf_counter()
                auto_hide_timer.stop()
                open_btn.setVisible(False)
                direction = item.get("direction", "receive")
                ch = item.get("channel_mode", "Local Wi-Fi")
                tot_f = int(item.get("total_files", 1))
                tot_b = int(item.get("total_bytes", 0))
                title_lbl.setText(
                    "All Connect • Sending to Phone" if direction == "send" else "All Connect • Receiving Files"
                )
                file_lbl.setText(f"Starting {tot_f} file(s) ({_format_bytes(tot_b)})...")
                bar.setValue(0)
                stats_lbl.setText(f"0 B / {_format_bytes(tot_b)} • 0 Mbps")
                meta_lbl.setText(f"{ch} • Elapsed: 00:00")
                place_bottom_right()
                win.show()
                win.raise_()
            elif ev == "progress":
                if bid != state["batch_id"]:
                    state["batch_id"] = bid
                    state["hidden_for_batch"] = False
                    state["start_perf"] = time.perf_counter()
                if state["hidden_for_batch"]:
                    continue
                state["active"] = True
                auto_hide_timer.stop()
                open_btn.setVisible(False)
                fname = str(item.get("file_name", ""))
                if len(fname) > 40:
                    fname = fname[:37] + "..."
                cur_i = int(item.get("current_index", 1))
                tot_f = int(item.get("total_files", 1))
                recv_b = int(item.get("batch_received", 0))
                tot_b = max(1, int(item.get("batch_total", 1)))
                spd = float(item.get("speed_mbs", 0.0))
                el = float(item.get("elapsed_sec", 0.0))
                if el <= 0 and state["start_perf"] > 0:
                    el = time.perf_counter() - state["start_perf"]
                pct = min(100, max(0, int((recv_b * 100) / tot_b)))
                bar.setValue(pct)
                file_lbl.setText(f"({cur_i}/{tot_f}) {fname}")
                stats_lbl.setText(f"{_format_bytes(recv_b)} / {_format_bytes(tot_b)} • {_format_speed(spd)}")
                meta_lbl.setText(f"{item.get('channel_mode', 'Local Wi-Fi')} • Elapsed: {_format_duration(el)}")
                if not win.isVisible():
                    place_bottom_right()
                    win.show()
            elif ev == "batch_done":
                bid = str(item.get("batch_id", ""))
                if bid and bid != state["batch_id"]:
                    state["batch_id"] = bid
                    state["hidden_for_batch"] = False
                state["active"] = False
                state["save_dir"] = str(item.get("save_dir", ""))
                files_n = int(item.get("files_received", 0))
                tot_b = int(item.get("total_bytes", 0))
                spd = float(item.get("avg_speed_mbs", 0.0))
                el = float(item.get("elapsed_sec", 0.0))
                if el <= 0 and state["start_perf"] > 0:
                    el = time.perf_counter() - state["start_perf"]
                bar.setValue(100)
                title_lbl.setText("All Connect • Transfer Complete")
                file_lbl.setText(f"{files_n} file(s) • {_format_bytes(tot_b)}")
                stats_lbl.setText(f"Avg: {_format_speed(spd)}")
                meta_lbl.setText(f"{item.get('channel_mode', 'Local Wi-Fi')} • Time: {_format_duration(el)}")
                open_btn.setVisible(bool(state["save_dir"] and os.path.isdir(state["save_dir"])))
                if not state["hidden_for_batch"]:
                    place_bottom_right()
                    win.show()
                    win.raise_()
                auto_hide_timer.start(4500)
            elif ev == "error":
                state["active"] = False
                bar.setValue(0)
                title_lbl.setText("All Connect • Transfer Error")
                file_lbl.setText(str(item.get("message", "Transfer failed"))[:72])
                stats_lbl.setText("Check connection and retry")
                open_btn.setVisible(False)
                place_bottom_right()
                win.show()
                win.raise_()
                auto_hide_timer.start(4500)

    timer = QTimer()
    timer.timeout.connect(poll_events)
    timer.start(40)
    return app.exec()


if __name__ == "__main__":
    if "--ui-worker" in sys.argv:
        raise SystemExit(run_transfer_popup_ui_main())
