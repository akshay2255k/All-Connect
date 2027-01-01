import base64
from collections import deque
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
import unicodedata

def _safe_truncate(text: str, max_len: int) -> str:
    if len(text) <= max_len:
        return text
    cut = max_len - 3
    while cut > 0 and (
        unicodedata.combining(text[cut])
        or text[cut] in ("\u200d", "\u200c", "\ufe0f", "\u0d4d")
        or (cut > 0 and text[cut - 1] in ("\u200d", "\u0d4d"))
    ):
        cut -= 1
    return text[:max(1, cut)] + "..."

from app_paths import get_data_dir, get_engine_dir, is_frozen

BASE_DIR = get_data_dir()
POPUP_LOG_PATH = BASE_DIR / "notification_popup.log"
CALL_POPUP_PREFS_FILE = BASE_DIR / "call_popup_prefs.json"
DRAG_THRESHOLD_PX = 5
DEFAULT_IPC_PORT = 8767
_NOTIF_FONT_FAMILIES = [
    "Nirmala UI",
    "Segoe UI",
    "Segoe UI Emoji",
    "Segoe UI Symbol",
]


def clamp_position_to_work_area(
    x: int,
    y: int,
    win_w: int,
    win_h: int,
    avail_left: int,
    avail_top: int,
    avail_right: int,
    avail_bottom: int,
    margin: int = 0,
) -> tuple[int, int]:
    """Clamps a window position cleanly inside the active monitor's rcWork bounds."""
    min_x = int(avail_left) + margin
    min_y = int(avail_top) + margin
    max_x = max(min_x, int(avail_right) - max(1, int(win_w)) - margin)
    max_y = max(min_y, int(avail_bottom) - max(1, int(win_h)) - margin)
    return (max(min_x, min(max_x, int(x))), max(min_y, min(max_y, int(y))))


def load_call_popup_prefs(path: Path | None = None) -> dict:
    target = path or CALL_POPUP_PREFS_FILE
    try:
        if target.is_file():
            raw = json.loads(target.read_text(encoding="utf-8", errors="ignore"))
            if isinstance(raw, dict):
                return raw
    except Exception:
        pass
    return {}


def save_call_popup_prefs(prefs: dict, path: Path | None = None) -> None:
    target = path or CALL_POPUP_PREFS_FILE
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        tmp = target.with_suffix(".tmp")
        tmp.write_text(json.dumps(prefs, indent=2), encoding="utf-8")
        tmp.replace(target)
    except Exception:
        pass


def encode_pipe_payload(payload: dict) -> str:
    raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    return "B64:" + base64.b64encode(raw).decode("ascii") + "\n"


def decode_pipe_line(line: str) -> dict | None:
    s = (line or "").strip()
    if not s:
        return None
    if s.startswith("B64:"):
        raw_bytes = base64.b64decode(s[4:].encode("ascii"))
        obj = json.loads(raw_bytes.decode("utf-8"))
    else:
        obj = json.loads(s)
    return obj if isinstance(obj, dict) else None


def get_notif_icons_dir() -> Path:
    meipass = getattr(sys, "_MEIPASS", "")
    if meipass:
        cand = Path(meipass) / "assets" / "notif_icons"
        if cand.is_dir():
            return cand
    return get_engine_dir() / "assets" / "notif_icons"


def get_app_icon_cache_dir() -> Path:
    cache_dir = get_data_dir() / "app_icon_cache"
    try:
        cache_dir.mkdir(parents=True, exist_ok=True)
    except OSError:
        pass
    return cache_dir


def _safe_pkg_filename(package_name: str) -> str:
    clean = re.sub(r"[^A-Za-z0-9._-]+", "_", (package_name or "").strip())
    return clean.strip("._")[:120]


def save_cached_app_icon(package_name: str, icon_b64: str) -> Path | None:
    safe_pkg = _safe_pkg_filename(package_name)
    raw_b64 = (icon_b64 or "").strip()
    if not safe_pkg or not raw_b64:
        return None
    try:
        raw_bytes = base64.b64decode(raw_b64, validate=False)
    except Exception:
        return None
    if len(raw_bytes) < 32 or len(raw_bytes) > 256 * 1024:
        return None
    target = get_app_icon_cache_dir() / f"{safe_pkg}.png"
    try:
        if target.is_file() and target.stat().st_size == len(raw_bytes):
            return target
        tmp = target.with_suffix(".tmp")
        tmp.write_bytes(raw_bytes)
        tmp.replace(target)
        return target
    except Exception:
        return None


def resolve_notification_icon(
    app_name: str,
    package_name: str,
    has_otp: bool,
    is_call: bool = False,
) -> Path | None:
    icons_dir = get_notif_icons_dir()
    if has_otp:
        otp_icon = icons_dir / "otp-logo.png"
        if otp_icon.is_file():
            return otp_icon
    if is_call:
        call_icon = icons_dir / "call-logo.png"
        if call_icon.is_file():
            return call_icon

    safe_pkg = _safe_pkg_filename(package_name)
    if safe_pkg:
        cached = get_app_icon_cache_dir() / f"{safe_pkg}.png"
        if cached.is_file() and cached.stat().st_size > 32:
            return cached

    low = f"{app_name} {package_name}".lower()
    if "whatsapp" in low:
        cand = icons_dir / "whatsapp-logo.png"
        if cand.is_file():
            return cand
    if "instagram" in low:
        cand = icons_dir / "instagram-logo.png"
        if cand.is_file():
            return cand
    if any(tok in low for tok in ("message", "sms", "mms", "messaging")):
        cand = icons_dir / "messages-logo.png"
        if cand.is_file():
            return cand

    default_icon = icons_dir / "default-logo.png"
    return default_icon if default_icon.is_file() else None

_OTP_KEYWORD_RE = re.compile(
    r"\b(otp|one[\s-]?time[\s-]?pass(?:word|code)?|verification[\s-]?code|"
    r"verify|passcode|security[\s-]?code|login[\s-]?code|auth[\s-]?code|"
    r"confirmation[\s-]?code|secret[\s-]?code|code|pin)\b",
    re.IGNORECASE,
)

_IGNORE_PREFIX_RE = re.compile(
    r"(?:rs\.?|inr|₹|\$|usd|a/c|acct|account|card\s*(?:no\.?|ending)?|xx+)\s*$",
    re.IGNORECASE,
)

_STRONG_OTP_PREFIX_RE = re.compile(
    r"(?:otp|code|pin|passcode|is|use|enter|:)\s*$",
    re.IGNORECASE,
)

_CODE_CANDIDATE_RE = re.compile(
    r"(?<![A-Za-z0-9])(?:G-)?(\d{3}[\s-]\d{3}|\d{4,8})(?![A-Za-z0-9])"
)


def extract_otp_code(title: str, text: str) -> str:
    """ OTP ."""
    combined = f"{title} {text}".strip()
    if not combined:
        return ""

    keyword_positions = [m.start() for m in _OTP_KEYWORD_RE.finditer(combined)]
    if not keyword_positions:
        return ""

    best_code = ""
    best_score = float("inf")

    for match in _CODE_CANDIDATE_RE.finditer(combined):
        raw_digits = match.group(1)
        clean_digits = re.sub(r"[\s-]+", "", raw_digits)
        start_idx = match.start()
        prefix = combined[max(0, start_idx - 20) : start_idx]

        if _IGNORE_PREFIX_RE.search(prefix):
            continue

        if len(clean_digits) == 4 and 1990 <= int(clean_digits) <= 2035:
            near_prefix = combined[max(0, start_idx - 12) : start_idx]
            if not _STRONG_OTP_PREFIX_RE.search(near_prefix):
                continue

        min_dist = min(abs(start_idx - kp) for kp in keyword_positions)
        length_bonus = -15 if len(clean_digits) in (4, 6) else 0
        score = min_dist + length_bonus

        if score < best_score:
            best_score = score
            best_code = clean_digits

    return best_code


def _find_python_exe() -> Path:
    current = Path(sys.executable).resolve()
    if current.name.lower() == "pythonw.exe":
        py_console = current.with_name("python.exe")
        if py_console.is_file():
            return py_console
    return current


def _send_reply_ipc(notif_key: str, reply_text: str, ipc_port: int = DEFAULT_IPC_PORT) -> tuple[bool, str]:
    """- IPC server.py- ."""
    payload = {
        "action": "reply_notification",
        "notif_key": notif_key,
        "reply_text": reply_text,
    }
    try:
        with socket.create_connection(("127.0.0.1", ipc_port), timeout=4.0) as sock:
            sock.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
            chunks: list[bytes] = []
            while True:
                data = sock.recv(4096)
                if not data:
                    break
                chunks.append(data)
                if b"\n" in data:
                    break
            raw = b"".join(chunks).decode("utf-8", errors="ignore").strip()
            if raw:
                resp = json.loads(raw.splitlines()[0])
                if isinstance(resp, dict):
                    return bool(resp.get("ok", False)), str(resp.get("message", ""))
            return False, "No response from server"
    except Exception as exc:
        return False, f"Reply failed: {exc}"


def _send_call_action_ipc(call_action: str, ipc_port: int = DEFAULT_IPC_PORT) -> None:
    """ Answer / Decline / Ignore IPC server.py- ."""
    payload = {
        "action": "call_action",
        "command": call_action,
    }
    try:
        with socket.create_connection(("127.0.0.1", ipc_port), timeout=4.0) as sock:
            sock.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
    except Exception:
        pass


def _send_simple_ipc(
    action_name: str,
    ipc_port: int = DEFAULT_IPC_PORT,
    extra: dict | None = None,
) -> None:
    payload: dict = {"action": action_name}
    if extra:
        payload.update(extra)
    try:
        with socket.create_connection(("127.0.0.1", ipc_port), timeout=4.0) as sock:
            sock.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
    except Exception:
        pass


class NotificationPopupManager:
    """ PyQt6 - ."""

    def __init__(self, max_history: int = 50, ipc_port: int = DEFAULT_IPC_PORT) -> None:
        self._history: deque[dict] = deque(maxlen=max_history)
        self._seq_id: int = 0
        self._ipc_port = ipc_port
        self._lock = threading.Lock()
        self._proc: subprocess.Popen[str] | None = None
        self._err_fh = None

    def get_history(self) -> list[dict]:
        with self._lock:
            return list(self._history)

    def clear_history(self) -> None:
        with self._lock:
            self._history.clear()

    def _ensure_worker_locked(self) -> subprocess.Popen[str] | None:
        if self._proc is not None and self._proc.poll() is None:
            return self._proc

        script_path = Path(__file__).resolve()
        target_exe = _find_python_exe()

        try:
            if self._err_fh is not None:
                try:
                    self._err_fh.close()
                except Exception:
                    pass
            self._err_fh = open(POPUP_LOG_PATH, "a", encoding="utf-8", buffering=1)
        except OSError:
            self._err_fh = None

        env = os.environ.copy()
        env["PYTHONUTF8"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"

        kwargs: dict = {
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
                    "popup",
                    "--ui-worker",
                    "--ipc-port",
                    str(self._ipc_port),
                ]
            else:
                cmd = [
                    str(target_exe),
                    str(script_path),
                    "--ui-worker",
                    "--ipc-port",
                    str(self._ipc_port),
                ]
            self._proc = subprocess.Popen(
                cmd,
                **kwargs,
            )
            return self._proc
        except Exception as exc:
            print(f"[NOTIF POPUP ERROR] Could not start popup worker: {exc}")
            self._proc = None
            return None

    def show_notification(
        self,
        app_name: str,
        title: str,
        text: str,
        otp: str = "",
        otp_copied: bool = False,
        package_name: str = "",
        notif_key: str = "",
        can_reply: bool = False,
        ts: int | None = None,
        icon_b64: str = "",
    ) -> dict:
        clean_app = app_name.strip() or "Phone"
        clean_pkg = package_name.strip()
        if icon_b64 and clean_pkg:
            save_cached_app_icon(clean_pkg, icon_b64)
        icon_path = resolve_notification_icon(
            clean_app, clean_pkg, bool(otp.strip())
        )
        with self._lock:
            self._seq_id += 1
            item = {
                "id": f"n-{int(time.time() * 1000)}-{self._seq_id}",
                "app_name": clean_app,
                "package_name": clean_pkg,
                "notif_key": notif_key.strip(),
                "can_reply": bool(can_reply and notif_key.strip()),
                "title": title.strip(),
                "text": text.strip(),
                "otp": otp.strip(),
                "otp_copied": bool(otp_copied),
                "icon_path": str(icon_path) if icon_path else "",
                "ts": int(ts or time.time()),
            }
            self._history.appendleft(item)
            for attempt in range(2):
                proc = self._ensure_worker_locked()
                if proc is None or proc.stdin is None:
                    break
                try:
                    proc.stdin.write(encode_pipe_payload(item))
                    proc.stdin.flush()
                    break
                except Exception as exc:
                    print(f"[NOTIF POPUP] Pipe write failed (try {attempt + 1}): {exc}")
                    try:
                        proc.terminate()
                    except Exception:
                        pass
                    self._proc = None

        return item

    def remove_by_notif_key(self, notif_key: str, item_id: str = "") -> bool:
        clean_key = (notif_key or "").strip()
        clean_id = (item_id or "").strip()
        if not clean_key and not clean_id:
            return False
        removed = False
        with self._lock:
            kept: list[dict] = []
            for entry in self._history:
                match_key = clean_key and entry.get("notif_key") == clean_key
                match_id = clean_id and entry.get("id") == clean_id
                if match_key or match_id:
                    removed = True
                    continue
                kept.append(entry)
            if removed:
                self._history.clear()
                self._history.extend(kept)
            proc = self._proc
            if clean_key and proc is not None and proc.poll() is None and proc.stdin is not None:
                try:
                    proc.stdin.write(
                        encode_pipe_payload(
                            {"event": "notification_dismiss_key", "notif_key": clean_key}
                        )
                    )
                    proc.stdin.flush()
                except Exception:
                    pass
        return removed

    def _send_worker_cmd(self, payload: dict) -> None:
        with self._lock:
            for attempt in range(2):
                proc = self._ensure_worker_locked()
                if proc is None or proc.stdin is None:
                    break
                try:
                    proc.stdin.write(encode_pipe_payload(payload))
                    proc.stdin.flush()
                    break
                except Exception as exc:
                    print(f"[NOTIF POPUP] Pipe write failed (try {attempt + 1}): {exc}")
                    try:
                        proc.terminate()
                    except Exception:
                        pass
                    self._proc = None

    def show_incoming_call(
        self,
        name: str,
        number: str,
        ts: int | None = None,
        *,
        direction: str = "incoming",
        phase: str = "ringing",
        audio_on_pc: bool = False,
        muted: bool = False,
        speaker_on: bool = False,
        ai_tag: str = "",
        quick_reply: str = "",
        quick_replies: list[str] | None = None,
        privacy_masked: bool = False,
        call_controls_visibility: dict | None = None,
        start_minimized_pill: bool = False,
    ) -> None:
        self._send_worker_cmd(
            {
                "event": "incoming_call_show",
                "name": (name or "").strip(),
                "number": (number or "").strip(),
                "ts": int(ts or time.time()),
                "direction": str(direction or "incoming"),
                "phase": str(phase or "ringing"),
                "audio_on_pc": bool(audio_on_pc),
                "muted": bool(muted),
                "speaker_on": bool(speaker_on),
                "ai_tag": str(ai_tag or "").strip(),
                "quick_reply": str(quick_reply or "").strip(),
                "quick_replies": list(quick_replies or []),
                "privacy_masked": bool(privacy_masked),
                "call_controls_visibility": dict(call_controls_visibility or {}),
                "start_minimized_pill": bool(start_minimized_pill),
            }
        )

    def dismiss_incoming_call(self) -> None:
        with self._lock:
            proc = self._proc
            if proc is None or proc.poll() is not None or proc.stdin is None:
                return
            try:
                proc.stdin.write(encode_pipe_payload({"event": "incoming_call_hide"}))
                proc.stdin.flush()
            except Exception:
                pass

    def show_proximity_lock_warning(self, seconds: int = 5, reason: str = "") -> None:
        self._send_worker_cmd(
            {
                "event": "proximity_lock_warn_show",
                "seconds": max(1, int(seconds)),
                "reason": (reason or "Phone moving away").strip(),
            }
        )

    def dismiss_proximity_lock_warning(self) -> None:
        with self._lock:
            proc = self._proc
            if proc is None or proc.poll() is not None or proc.stdin is None:
                return
            try:
                proc.stdin.write(encode_pipe_payload({"event": "proximity_lock_warn_hide"}))
                proc.stdin.flush()
            except Exception:
                pass

    def stop(self) -> None:
        with self._lock:
            proc = self._proc
            self._proc = None
            err_fh = self._err_fh
            self._err_fh = None
            if proc is not None and proc.stdin is not None:
                try:
                    proc.stdin.write(encode_pipe_payload({"event": "shutdown"}))
                    proc.stdin.flush()
                    proc.stdin.close()
                except Exception:
                    pass
                try:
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


def _pick_app_theme(app_name: str, package_name: str, has_otp: bool) -> tuple[str, str, str]:
    """(accent_hex, badge_bg_rgba, glyph_letter) ."""
    if has_otp:
        return "#F59E0B", "rgba(245, 158, 11, 0.16)", "🔑"
    low = f"{app_name} {package_name}".lower()
    if "whatsapp" in low:
        return "#22C55E", "rgba(34, 197, 94, 0.16)", "W"
    if "instagram" in low:
        return "#EC4899", "rgba(236, 72, 153, 0.16)", "IG"
    if "telegram" in low:
        return "#38BDF8", "rgba(56, 189, 248, 0.16)", "TG"
    if "message" in low or "sms" in low or "mms" in low:
        return "#3B82F6", "rgba(59, 130, 246, 0.16)", "SMS"
    letter = (app_name.strip()[:1] or "P").upper()
    return "#00D2B8", "rgba(0, 210, 184, 0.16)", letter


def _run_ui_worker(ipc_port: int = DEFAULT_IPC_PORT) -> None:
    from PyQt6.QtCore import (
        QEasingCurve,
        QPoint,
        QPropertyAnimation,
        Qt,
        QTimer,
        pyqtSignal,
    )
    from PyQt6.QtGui import QColor, QFont, QPainter, QPainterPath, QPixmap
    from PyQt6.QtWidgets import (
        QApplication,
        QFrame,
        QGraphicsDropShadowEffect,
        QHBoxLayout,
        QLabel,
        QLineEdit,
        QPushButton,
        QVBoxLayout,
        QWidget,
    )

    msg_queue: queue.Queue[dict] = queue.Queue()

    def stdin_reader() -> None:
        try:
            buf_in = getattr(sys.stdin, "buffer", None)
            if buf_in is not None:
                for raw_line in buf_in:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line:
                        continue
                    try:
                        data = decode_pipe_line(line)
                        if data is not None:
                            msg_queue.put(data)
                            if data.get("event") == "shutdown":
                                return
                    except Exception:
                        continue
            else:
                for line in sys.stdin:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        data = decode_pipe_line(line)
                        if data is not None:
                            msg_queue.put(data)
                            if data.get("event") == "shutdown":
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
    base_font.setFamilies(_NOTIF_FONT_FAMILIES)
    app.setFont(base_font)

    class ReplyLineEdit(QLineEdit):
        focusChanged = pyqtSignal(bool)

        def mousePressEvent(self, event) -> None:
            win = self.window()
            if win is not None:
                win.activateWindow()
                win.raise_()
            super().mousePressEvent(event)
            self.setFocus()

        def focusInEvent(self, event) -> None:
            super().focusInEvent(event)
            self.focusChanged.emit(True)

        def focusOutEvent(self, event) -> None:
            super().focusOutEvent(event)
            self.focusChanged.emit(False)

    class PremiumNotificationToast(QWidget):
        replyFinished = pyqtSignal(str, bool, str)

        def __init__(self) -> None:
            super().__init__()
            self.setWindowFlags(
                Qt.WindowType.FramelessWindowHint
                | Qt.WindowType.WindowStaysOnTopHint
                | Qt.WindowType.Tool
            )
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)

            self._card_width = 404
            self._margin = 16
            self.setFixedWidth(self._card_width + self._margin * 2)

            self._current_otp = ""
            self._current_notif_key = ""
            self._active_notif_key = ""
            self._is_hovered = False
            self._reply_focused = False
            self._sending_reply = False
            self._hide_delay_ms = 6500

            self._hide_timer = QTimer(self)
            self._hide_timer.setSingleShot(True)
            self._hide_timer.timeout.connect(self._on_auto_hide_timeout)

            self._reply_dismiss_timer = QTimer(self)
            self._reply_dismiss_timer.setSingleShot(True)
            self._reply_dismiss_timer.timeout.connect(self.dismiss)

            self._slide_anim: QPropertyAnimation | None = None
            self._fade_anim: QPropertyAnimation | None = None

            self.replyFinished.connect(self._on_reply_finished)
            self._build_ui()

        def _build_ui(self) -> None:
            outer_layout = QVBoxLayout(self)
            outer_layout.setContentsMargins(
                self._margin, self._margin, self._margin, self._margin
            )
            outer_layout.setSpacing(0)

            self.card = QFrame(self)
            self.card.setObjectName("ToastCard")
            shadow = QGraphicsDropShadowEffect(self.card)
            shadow.setBlurRadius(28)
            shadow.setXOffset(0)
            shadow.setYOffset(8)
            shadow.setColor(QColor(0, 0, 0, 175))
            self.card.setGraphicsEffect(shadow)

            outer_layout.addWidget(self.card)

            card_layout = QVBoxLayout(self.card)
            card_layout.setContentsMargins(16, 14, 16, 14)
            card_layout.setSpacing(10)

            # 1. Header Row: App Badge + Name + Time + Close
            header_row = QHBoxLayout()
            header_row.setSpacing(10)

            self.badge_lbl = QLabel("W", self.card)
            self.badge_lbl.setFixedSize(34, 34)
            self.badge_lbl.setAlignment(Qt.AlignmentFlag.AlignCenter)
            header_row.addWidget(self.badge_lbl)

            meta_col = QVBoxLayout()
            meta_col.setSpacing(1)
            meta_col.setContentsMargins(0, 0, 0, 0)

            self.app_lbl = QLabel("WhatsApp", self.card)
            self.app_lbl.setObjectName("AppLabel")
            self.app_lbl.setTextFormat(Qt.TextFormat.PlainText)
            meta_col.addWidget(self.app_lbl)

            self.sub_lbl = QLabel("All Connect • Just now", self.card)
            self.sub_lbl.setObjectName("SubLabel")
            self.sub_lbl.setTextFormat(Qt.TextFormat.PlainText)
            meta_col.addWidget(self.sub_lbl)

            header_row.addLayout(meta_col, 1)

            self.close_btn = QPushButton("✕", self.card)
            self.close_btn.setObjectName("CloseBtn")
            self.close_btn.setFixedSize(26, 26)
            self.close_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.close_btn.clicked.connect(lambda: self.dismiss(notify_phone=True))
            header_row.addWidget(self.close_btn, 0, Qt.AlignmentFlag.AlignTop)

            card_layout.addLayout(header_row)

            # 2. Message Content ( )
            content_col = QVBoxLayout()
            content_col.setSpacing(3)
            content_col.setContentsMargins(2, 0, 2, 0)

            self.title_lbl = QLabel("", self.card)
            self.title_lbl.setObjectName("TitleLabel")
            self.title_lbl.setWordWrap(True)
            self.title_lbl.setTextFormat(Qt.TextFormat.PlainText)
            title_font = QFont("Segoe UI", 10, QFont.Weight.Bold)
            title_font.setFamilies(_NOTIF_FONT_FAMILIES)
            self.title_lbl.setFont(title_font)
            content_col.addWidget(self.title_lbl)

            self.body_lbl = QLabel("", self.card)
            self.body_lbl.setObjectName("BodyLabel")
            self.body_lbl.setWordWrap(True)
            self.body_lbl.setTextFormat(Qt.TextFormat.PlainText)
            body_font = QFont("Segoe UI", 9)
            body_font.setFamilies(_NOTIF_FONT_FAMILIES)
            self.body_lbl.setFont(body_font)
            content_col.addWidget(self.body_lbl)

            card_layout.addLayout(content_col)

            # 3. OTP Bar (OTP )
            self.otp_frame = QFrame(self.card)
            self.otp_frame.setObjectName("OtpFrame")
            otp_layout = QHBoxLayout(self.otp_frame)
            otp_layout.setContentsMargins(12, 8, 8, 8)
            otp_layout.setSpacing(8)

            self.otp_lbl = QLabel("", self.otp_frame)
            self.otp_lbl.setObjectName("OtpLabel")
            otp_layout.addWidget(self.otp_lbl, 1)

            self.copy_btn = QPushButton("Copy OTP", self.otp_frame)
            self.copy_btn.setObjectName("CopyBtn")
            self.copy_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.copy_btn.clicked.connect(self._copy_otp)
            otp_layout.addWidget(self.copy_btn)

            card_layout.addWidget(self.otp_frame)
            self.otp_frame.hide()

            # 4. Direct Reply Bar ( )
            self.reply_frame = QFrame(self.card)
            self.reply_frame.setObjectName("ReplyFrame")
            reply_layout = QHBoxLayout(self.reply_frame)
            reply_layout.setContentsMargins(10, 5, 6, 5)
            reply_layout.setSpacing(8)

            self.reply_input = ReplyLineEdit(self.reply_frame)
            self.reply_input.setObjectName("ReplyInput")
            self.reply_input.setPlaceholderText("Write a quick reply & press Enter...")
            self.reply_input.returnPressed.connect(self._submit_reply)
            self.reply_input.focusChanged.connect(self._on_reply_focus_changed)
            reply_layout.addWidget(self.reply_input, 1)

            self.send_btn = QPushButton("Send", self.reply_frame)
            self.send_btn.setObjectName("SendBtn")
            self.send_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.send_btn.clicked.connect(self._submit_reply)
            reply_layout.addWidget(self.send_btn)

            card_layout.addWidget(self.reply_frame)
            self.reply_frame.hide()

            self._apply_accent("#00D2B8", "rgba(0, 210, 184, 0.16)")

        def _apply_accent(self, accent: str, badge_bg: str) -> None:
            self.setStyleSheet(
                f"""
                QFrame#ToastCard {{
                    background-color: #0E1420;
                    border: 1.5px solid {accent};
                    border-radius: 18px;
                }}
                QLabel#AppLabel {{
                    color: {accent};
                    font-size: 12px;
                    font-weight: 700;
                }}
                QLabel#SubLabel {{
                    color: #64748B;
                    font-size: 10.5px;
                    font-weight: 600;
                }}
                QLabel#TitleLabel {{
                    color: #F8FAFC;
                    font-size: 13.5px;
                    font-weight: 700;
                }}
                QLabel#BodyLabel {{
                    color: #CBD5E1;
                    font-size: 12.5px;
                    font-weight: 400;
                }}
                QPushButton#CloseBtn {{
                    background-color: rgba(148, 163, 184, 0.12);
                    color: #94A3B8;
                    border: none;
                    border-radius: 13px;
                    font-size: 11px;
                    font-weight: 700;
                }}
                QPushButton#CloseBtn:hover {{
                    background-color: rgba(239, 68, 68, 0.22);
                    color: #F87171;
                }}
                QFrame#OtpFrame {{
                    background-color: rgba(245, 158, 11, 0.10);
                    border: 1px solid rgba(245, 158, 11, 0.35);
                    border-radius: 12px;
                }}
                QLabel#OtpLabel {{
                    color: #FBBF24;
                    font-family: 'Consolas', 'Segoe UI', monospace;
                    font-size: 13px;
                    font-weight: 700;
                    letter-spacing: 0.8px;
                }}
                QPushButton#CopyBtn {{
                    background-color: #F59E0B;
                    color: #090D16;
                    border: none;
                    border-radius: 9px;
                    padding: 5px 12px;
                    font-size: 11px;
                    font-weight: 700;
                }}
                QPushButton#CopyBtn:hover {{
                    background-color: #FBBF24;
                }}
                QFrame#ReplyFrame {{
                    background-color: #161F33;
                    border: 1px solid rgba(148, 163, 184, 0.22);
                    border-radius: 12px;
                }}
                QLineEdit#ReplyInput {{
                    background: transparent;
                    border: none;
                    color: #F8FAFC;
                    font-size: 12px;
                    padding: 4px 2px;
                    selection-background-color: {accent};
                }}
                QPushButton#SendBtn {{
                    background-color: {accent};
                    color: #061311;
                    border: none;
                    border-radius: 9px;
                    padding: 6px 14px;
                    font-size: 11.5px;
                    font-weight: 700;
                }}
                QPushButton#SendBtn:hover {{
                    opacity: 0.9;
                }}
                QPushButton#SendBtn:disabled {{
                    background-color: #334155;
                    color: #94A3B8;
                }}
                """
            )
            self.badge_lbl.setStyleSheet(
                f"""
                background-color: {badge_bg};
                color: {accent};
                border: 1px solid {accent};
                border-radius: 11px;
                font-size: 11px;
                font-weight: 800;
                """
            )

        def enterEvent(self, event) -> None:
            self._is_hovered = True
            self._hide_timer.stop()
            super().enterEvent(event)

        def leaveEvent(self, event) -> None:
            self._is_hovered = False
            self._maybe_resume_auto_hide()
            super().leaveEvent(event)

        def _on_reply_focus_changed(self, focused: bool) -> None:
            self._reply_focused = focused
            if focused:
                self._hide_timer.stop()
            else:
                self._maybe_resume_auto_hide()

        def _maybe_resume_auto_hide(self) -> None:
            if self._is_hovered or self._reply_focused or self._sending_reply:
                return
            if self.reply_input.text().strip():
                return
            if self.isVisible():
                self._hide_timer.start(3500)

        def _on_auto_hide_timeout(self) -> None:
            if self._is_hovered or self._reply_focused or self._sending_reply:
                return
            if self.reply_input.text().strip():
                return
            self.dismiss()

        def _copy_otp(self) -> None:
            if not self._current_otp:
                return
            cb = QApplication.clipboard()
            if cb is not None:
                cb.setText(self._current_otp)
            self.copy_btn.setText("Copied ✓")
            self.copy_btn.setStyleSheet(
                "background-color: #22C55E; color: #061311; border: none; "
                "border-radius: 9px; padding: 5px 12px; font-size: 11px; font-weight: 700;"
            )

        def _submit_reply(self) -> None:
            if self._sending_reply or not self._current_notif_key:
                return
            reply_text = self.reply_input.text().strip()
            if not reply_text:
                return

            self._sending_reply = True
            self._hide_timer.stop()
            self.reply_input.setEnabled(False)
            self.send_btn.setEnabled(False)
            self.send_btn.setText("Sending...")

            key_copy = self._current_notif_key

            def worker() -> None:
                ok, msg = _send_reply_ipc(key_copy, reply_text, ipc_port=ipc_port)
                self.replyFinished.emit(key_copy, ok, msg)

            threading.Thread(target=worker, daemon=True).start()

        def _on_reply_finished(self, target_key: str, ok: bool, msg: str) -> None:
            if target_key != self._active_notif_key:
                return
            self._sending_reply = False
            if ok:
                self.reply_input.clear()
                self.send_btn.setText("Sent ✓")
                self.send_btn.setStyleSheet(
                    "background-color: #22C55E; color: #061311; border: none; "
                    "border-radius: 9px; padding: 6px 14px; font-size: 11.5px; font-weight: 700;"
                )
                self._reply_dismiss_timer.start(1100)
            else:
                self.reply_input.setEnabled(True)
                self.send_btn.setEnabled(True)
                self.send_btn.setText("Retry")
                self.sub_lbl.setText(msg or "Could not send reply")

        def show_item(self, item: dict) -> None:
            self._hide_timer.stop()
            self._reply_dismiss_timer.stop()
            self._sending_reply = False
            self.copy_btn.setStyleSheet("")
            self.send_btn.setStyleSheet("")

            app_name = str(item.get("app_name", "Phone")).strip() or "Phone"
            pkg = str(item.get("package_name", "")).strip()
            title = str(item.get("title", "")).strip()
            text = str(item.get("text", "")).strip()
            otp = str(item.get("otp", "")).strip()
            otp_copied = bool(item.get("otp_copied", False))
            notif_key = str(item.get("notif_key", "")).strip()
            can_reply = bool(item.get("can_reply", False) and notif_key)
            ts = int(item.get("ts") or time.time())

            title = _safe_truncate(title, 90)
            text = _safe_truncate(text, 220)

            self._current_otp = otp
            self._current_notif_key = notif_key if can_reply else ""
            self._active_notif_key = notif_key

            accent, badge_bg, glyph = _pick_app_theme(app_name, pkg, bool(otp))
            self._apply_accent(accent, badge_bg)
            icon_path = str(item.get("icon_path", "")).strip()
            if not icon_path:
                resolved = resolve_notification_icon(app_name, pkg, bool(otp))
                icon_path = str(resolved) if resolved else ""
            loaded_pixmap = False
            if icon_path and os.path.isfile(icon_path):
                pm = QPixmap(icon_path)
                if not pm.isNull():
                    scaled = pm.scaled(
                        34,
                        34,
                        Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                        Qt.TransformationMode.SmoothTransformation,
                    )
                    rounded = QPixmap(34, 34)
                    rounded.fill(Qt.GlobalColor.transparent)
                    painter = QPainter(rounded)
                    painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
                    clip = QPainterPath()
                    clip.addRoundedRect(0.0, 0.0, 34.0, 34.0, 10.0, 10.0)
                    painter.setClipPath(clip)
                    painter.drawPixmap(0, 0, scaled)
                    painter.end()
                    self.badge_lbl.setText("")
                    self.badge_lbl.setPixmap(rounded)
                    self.badge_lbl.setStyleSheet(
                        "background: transparent; border: none; border-radius: 10px;"
                    )
                    loaded_pixmap = True
            if not loaded_pixmap:
                self.badge_lbl.setPixmap(QPixmap())
                self.badge_lbl.setText(glyph)

            time_str = time.strftime("%I:%M %p", time.localtime(ts)).lstrip("0")
            self.app_lbl.setText(f"{app_name}  •  OTP" if otp else app_name)
            self.sub_lbl.setText(f"All Connect  •  {time_str}")
            self.title_lbl.setText(title or app_name)
            self.body_lbl.setText(text or "New notification")

            if otp:
                self.otp_lbl.setText(
                    f"OTP  {otp}   •   Auto-copied" if otp_copied else f"OTP  {otp}"
                )
                self.copy_btn.setText("Copied ✓" if otp_copied else "Copy OTP")
                self.otp_frame.show()
                self._hide_delay_ms = 11000
            else:
                self.otp_frame.hide()
                self._hide_delay_ms = 8000 if can_reply else 6000

            if can_reply:
                self.reply_input.setEnabled(True)
                self.reply_input.clear()
                self.send_btn.setEnabled(True)
                self.send_btn.setText("Send")
                self.reply_frame.show()
            else:
                self.reply_frame.hide()

            self.adjustSize()

            screen = QApplication.primaryScreen()
            avail = screen.availableGeometry() if screen is not None else None
            if avail is not None:
                final_x = avail.right() - self.width() + self._margin - 16
                final_y = avail.bottom() - self.height() + self._margin - 14
            else:
                final_x, final_y = 900, 500

            start_pos = QPoint(final_x, final_y + 26)
            end_pos = QPoint(final_x, final_y)

            self.setWindowOpacity(0.0)
            self.move(start_pos)
            self.show()
            self.raise_()

            self._slide_anim = QPropertyAnimation(self, b"pos", self)
            self._slide_anim.setDuration(230)
            self._slide_anim.setStartValue(start_pos)
            self._slide_anim.setEndValue(end_pos)
            self._slide_anim.setEasingCurve(QEasingCurve.Type.OutCubic)
            self._slide_anim.start()

            self._fade_anim = QPropertyAnimation(self, b"windowOpacity", self)
            self._fade_anim.setDuration(200)
            self._fade_anim.setStartValue(0.0)
            self._fade_anim.setEndValue(1.0)
            self._fade_anim.start()

            self._hide_timer.start(self._hide_delay_ms)

        def dismiss(self, notify_phone: bool = False) -> None:
            self._hide_timer.stop()
            self._is_hovered = False
            self._reply_focused = False
            self.reply_input.clearFocus()
            key_to_dismiss = self._active_notif_key if notify_phone else ""
            self._active_notif_key = ""
            self.hide()
            if key_to_dismiss:
                threading.Thread(
                    target=_send_simple_ipc,
                    args=("dismiss_notification", ipc_port, {"notif_key": key_to_dismiss}),
                    daemon=True,
                ).start()

    toast = PremiumNotificationToast()

    class CallMiniPill(QWidget):
        """Compact draggable floating corner capsule for active/ringing calls."""

        def __init__(self, on_expand, on_end_call) -> None:
            super().__init__()
            self.setWindowFlags(
                Qt.WindowType.FramelessWindowHint
                | Qt.WindowType.WindowStaysOnTopHint
                | Qt.WindowType.Tool
            )
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
            self._on_expand = on_expand
            self._on_end_call = on_end_call
            self._pill_w = 176
            self._pill_h = 36
            self.setFixedSize(self._pill_w, self._pill_h)
            self._drag_origin_global: QPoint | None = None
            self._drag_start_pos: QPoint | None = None
            self._drag_moved = False
            self._phase = "ringing"
            self._pulse_on = True
            self._pulse_timer = QTimer(self)
            self._pulse_timer.setInterval(650)
            self._pulse_timer.timeout.connect(self._toggle_pulse)
            self._build_ui()

        def _build_ui(self) -> None:
            outer = QHBoxLayout(self)
            outer.setContentsMargins(0, 0, 0, 0)
            outer.setSpacing(0)

            self.capsule = QFrame(self)
            self.capsule.setObjectName("MiniPillCapsule")
            self.capsule.setStyleSheet(
                "QFrame#MiniPillCapsule {"
                "background-color: rgba(11, 16, 27, 232);"
                "border: 1px solid rgba(148, 163, 184, 72);"
                "border-radius: 18px;"
                "}"
            )
            outer.addWidget(self.capsule)

            row = QHBoxLayout(self.capsule)
            row.setContentsMargins(11, 0, 6, 0)
            row.setSpacing(7)

            self.dot_lbl = QLabel("", self.capsule)
            self.dot_lbl.setFixedSize(8, 8)
            row.addWidget(self.dot_lbl)

            self.name_lbl = QLabel("Call", self.capsule)
            self.name_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.name_lbl.setStyleSheet(
                "color: #F8FAFC; font-size: 11.5px; font-weight: 700; background: transparent; border: none;"
            )
            row.addWidget(self.name_lbl, 1)

            self.time_lbl = QLabel("Ring", self.capsule)
            self.time_lbl.setStyleSheet(
                "color: #94A3B8; font-size: 11px; font-weight: 700; background: transparent; border: none;"
            )
            row.addWidget(self.time_lbl)

            self.end_btn = QPushButton("×", self.capsule)
            self.end_btn.setToolTip("End Call")
            self.end_btn.setFixedSize(24, 24)
            self.end_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.end_btn.setStyleSheet(
                "QPushButton { background-color: #DC2626; color: #FFFFFF; border: none; "
                "border-radius: 12px; font-size: 13px; font-weight: 800; padding-bottom: 1px; }"
                "QPushButton:hover { background-color: #EF4444; }"
            )
            self.end_btn.clicked.connect(self._on_end_call)
            row.addWidget(self.end_btn)

            self._apply_dot()

        def _toggle_pulse(self) -> None:
            self._pulse_on = not self._pulse_on
            self._apply_dot()

        def _apply_dot(self) -> None:
            if self._phase == "ringing":
                color = "#F59E0B" if self._pulse_on else "rgba(245, 158, 11, 0.35)"
            else:
                color = "#10B981" if self._pulse_on else "rgba(16, 185, 129, 0.45)"
            self.dot_lbl.setStyleSheet(
                f"background-color: {color}; border-radius: 4px; border: none;"
            )

        def update_content(self, caller: str, timer_text: str, phase: str) -> None:
            self._phase = phase
            short = _safe_truncate((caller or "Call").strip(), 13)
            self.name_lbl.setText(short)
            self.time_lbl.setText(timer_text)
            self._apply_dot()

        def _active_avail_geom(self):
            scr = QApplication.screenAt(self.frameGeometry().center()) or QApplication.primaryScreen()
            return scr.availableGeometry() if scr is not None else None

        def show_at_saved_or_default(self) -> None:
            prefs = load_call_popup_prefs()
            saved = prefs.get("pill") if isinstance(prefs.get("pill"), dict) else None
            avail = self._active_avail_geom()
            if avail is not None:
                if saved and "x" in saved and "y" in saved:
                    x, y = clamp_position_to_work_area(
                        int(saved["x"]),
                        int(saved["y"]),
                        self._pill_w,
                        self._pill_h,
                        avail.left(),
                        avail.top(),
                        avail.right() + 1,
                        avail.bottom() + 1,
                        margin=8,
                    )
                else:
                    x = avail.right() + 1 - self._pill_w - 16
                    y = avail.bottom() + 1 - self._pill_h - 16
                self.move(x, y)
            self.show()
            self.raise_()
            self._pulse_timer.start()

        def hide_pill(self) -> None:
            self._pulse_timer.stop()
            self.hide()

        def mousePressEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton:
                self._drag_origin_global = event.globalPosition().toPoint()
                self._drag_start_pos = self.pos()
                self._drag_moved = False
            super().mousePressEvent(event)

        def mouseMoveEvent(self, event) -> None:
            if self._drag_origin_global is not None and self._drag_start_pos is not None:
                delta = event.globalPosition().toPoint() - self._drag_origin_global
                if not self._drag_moved and (abs(delta.x()) >= DRAG_THRESHOLD_PX or abs(delta.y()) >= DRAG_THRESHOLD_PX):
                    self._drag_moved = True
                if self._drag_moved:
                    nx = self._drag_start_pos.x() + delta.x()
                    ny = self._drag_start_pos.y() + delta.y()
                    avail = self._active_avail_geom()
                    if avail is not None:
                        nx, ny = clamp_position_to_work_area(
                            nx, ny, self._pill_w, self._pill_h,
                            avail.left(), avail.top(), avail.right() + 1, avail.bottom() + 1,
                            margin=4,
                        )
                    self.move(nx, ny)
            super().mouseMoveEvent(event)

        def mouseReleaseEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton and self._drag_origin_global is not None:
                was_drag = self._drag_moved
                self._drag_origin_global = None
                self._drag_start_pos = None
                self._drag_moved = False
                if was_drag:
                    prefs = load_call_popup_prefs()
                    prefs["pill"] = {"x": int(self.x()), "y": int(self.y())}
                    save_call_popup_prefs(prefs)
                else:
                    self._on_expand()
            super().mouseReleaseEvent(event)

    class IncomingCallPopup(QWidget):
        def __init__(self) -> None:
            super().__init__()
            self.setWindowFlags(
                Qt.WindowType.FramelessWindowHint
                | Qt.WindowType.WindowStaysOnTopHint
                | Qt.WindowType.Tool
            )
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)

            self._card_width = 412
            self._margin = 16
            self.setFixedWidth(self._card_width + self._margin * 2)
            self._slide_anim: QPropertyAnimation | None = None
            self._fade_anim: QPropertyAnimation | None = None
            self._drag_origin_global: QPoint | None = None
            self._drag_start_pos: QPoint | None = None
            self._drag_moved = False
            self._minimized = False
            self._call_session_key = ""
            self._phase = "ringing"
            self._direction = "incoming"
            self._audio_on_pc = False
            self._muted = False
            self._speaker_on = False
            self._call_vis: dict = {}
            self._started_ts = 0
            self._raw_name = ""
            self._raw_number = ""
            self._privacy_masked = False
            self._privacy_revealed = False
            self._quick_reply_text = ""
            self._mini_pill = CallMiniPill(self._expand_from_pill, self._on_pill_end_call)
            self._call_timer = QTimer(self)
            self._call_timer.setInterval(1000)
            self._call_timer.timeout.connect(self._tick_timer)
            self._build_ui()

        def _build_ui(self) -> None:
            outer = QVBoxLayout(self)
            outer.setContentsMargins(
                self._margin, self._margin, self._margin, self._margin
            )
            outer.setSpacing(0)

            self.card = QFrame(self)
            self.card.setObjectName("CallCard")
            shadow = QGraphicsDropShadowEffect(self.card)
            shadow.setBlurRadius(30)
            shadow.setXOffset(0)
            shadow.setYOffset(10)
            shadow.setColor(QColor(0, 0, 0, 190))
            self.card.setGraphicsEffect(shadow)
            outer.addWidget(self.card)

            layout = QVBoxLayout(self.card)
            layout.setContentsMargins(16, 14, 16, 15)
            layout.setSpacing(12)

            header = QHBoxLayout()
            header.setSpacing(10)

            icon_lbl = QLabel("CALL", self.card)
            icon_lbl.setFixedSize(38, 38)
            icon_lbl.setAlignment(Qt.AlignmentFlag.AlignCenter)
            call_logo = get_notif_icons_dir() / "call-logo.png"
            call_pm = QPixmap(str(call_logo)) if call_logo.is_file() else QPixmap()
            if not call_pm.isNull():
                icon_lbl.setText("")
                icon_lbl.setPixmap(
                    call_pm.scaled(
                        36,
                        36,
                        Qt.AspectRatioMode.KeepAspectRatio,
                        Qt.TransformationMode.SmoothTransformation,
                    )
                )
                icon_lbl.setStyleSheet("background: transparent; border: none;")
            else:
                icon_lbl.setStyleSheet(
                    "background-color: rgba(0, 210, 184, 0.16); color: #00D2B8; "
                    "border: 1px solid #00D2B8; border-radius: 12px; "
                    "font-size: 10px; font-weight: 800;"
                )
            header.addWidget(icon_lbl)

            col = QVBoxLayout()
            col.setSpacing(1)
            col.setContentsMargins(0, 0, 0, 0)

            self.badge_lbl = QLabel("INCOMING CALL  •  ALL CONNECT", self.card)
            self.badge_lbl.setStyleSheet(
                "color: #00D2B8; font-size: 10.5px; font-weight: 800; letter-spacing: 0.6px;"
            )
            col.addWidget(self.badge_lbl)

            self.caller_lbl = QLabel("Incoming Call", self.card)
            self.caller_lbl.setWordWrap(True)
            self.caller_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.caller_lbl.setStyleSheet(
                "color: #F8FAFC; font-size: 15px; font-weight: 700;"
            )
            col.addWidget(self.caller_lbl)

            self.number_lbl = QLabel("", self.card)
            self.number_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.number_lbl.setStyleSheet(
                "color: #94A3B8; font-size: 12px; font-weight: 600;"
            )
            col.addWidget(self.number_lbl)

            self.tag_lbl = QLabel("", self.card)
            self.tag_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.tag_lbl.setStyleSheet(
                "color: #F59E0B; font-size: 11px; font-weight: 700;"
            )
            self.tag_lbl.hide()
            col.addWidget(self.tag_lbl)

            header.addLayout(col, 1)

            self.min_btn = QPushButton("−", self.card)
            self.min_btn.setToolTip("Minimize to Mini-Pill")
            self.min_btn.setFixedSize(26, 26)
            self.min_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.min_btn.setStyleSheet(
                "QPushButton { background-color: rgba(148, 163, 184, 0.14); color: #CBD5E1; "
                "border: 1px solid rgba(148, 163, 184, 0.28); border-radius: 13px; "
                "font-size: 14px; font-weight: 700; padding-bottom: 2px; }"
                "QPushButton:hover { background-color: rgba(0, 210, 184, 0.22); color: #FFFFFF; }"
            )
            self.min_btn.clicked.connect(self.collapse_to_pill)
            header.addWidget(self.min_btn, 0, Qt.AlignmentFlag.AlignTop)

            layout.addLayout(header)

            self.privacy_btn = QPushButton("Private Call — Click to reveal", self.card)
            self.privacy_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.privacy_btn.setStyleSheet(
                "QPushButton { background-color: rgba(245, 158, 11, 0.14); color: #FBBF24; "
                "border: 1px solid rgba(245, 158, 11, 0.45); border-radius: 9px; "
                "padding: 5px 10px; font-size: 11.5px; font-weight: 700; }"
            )
            self.privacy_btn.clicked.connect(self._reveal_privacy)
            self.privacy_btn.hide()
            layout.addWidget(self.privacy_btn)

            btn_row = QHBoxLayout()
            btn_row.setSpacing(8)

            self.answer_btn = QPushButton("Answer", self.card)
            self.answer_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.answer_btn.setStyleSheet(
                "QPushButton { background-color: #16A34A; color: #FFFFFF; border: none; "
                "border-radius: 10px; padding: 9px 14px; font-size: 12.5px; font-weight: 700; }"
                "QPushButton:hover { background-color: #22C55E; }"
            )
            self.answer_btn.clicked.connect(self._on_primary_clicked)
            btn_row.addWidget(self.answer_btn, 1)

            self.speaker_btn = QPushButton("Speaker", self.card)
            self.speaker_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.speaker_btn.clicked.connect(lambda: self._trigger("toggle_speaker", dismiss_now=False))
            self.speaker_btn.hide()
            btn_row.addWidget(self.speaker_btn, 1)

            self.mute_btn = QPushButton("Mute", self.card)
            self.mute_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.mute_btn.clicked.connect(lambda: self._trigger("toggle_mute", dismiss_now=False))
            self.mute_btn.hide()
            btn_row.addWidget(self.mute_btn, 1)

            self.decline_btn = QPushButton("Decline", self.card)
            self.decline_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.decline_btn.setStyleSheet(
                "QPushButton { background-color: #DC2626; color: #FFFFFF; border: none; "
                "border-radius: 10px; padding: 9px 14px; font-size: 12.5px; font-weight: 700; }"
                "QPushButton:hover { background-color: #EF4444; }"
            )
            self.decline_btn.clicked.connect(self._on_secondary_clicked)
            btn_row.addWidget(self.decline_btn, 1)

            self.ignore_btn = QPushButton("Ignore", self.card)
            self.ignore_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.ignore_btn.setStyleSheet(
                "QPushButton { background-color: #1E293B; color: #CBD5E1; "
                "border: 1px solid rgba(148, 163, 184, 0.3); "
                "border-radius: 10px; padding: 9px 12px; font-size: 12px; font-weight: 600; }"
                "QPushButton:hover { background-color: #334155; color: #FFFFFF; }"
            )
            self.ignore_btn.clicked.connect(self.collapse_to_pill)
            btn_row.addWidget(self.ignore_btn)

            layout.addLayout(btn_row)

            self.reply_btn = QPushButton("", self.card)
            self.reply_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            self.reply_btn.setStyleSheet(
                "QPushButton { background-color: rgba(0, 210, 184, 0.14); color: #5EEAD4; "
                "border: 1px solid rgba(0, 210, 184, 0.35); border-radius: 9px; "
                "padding: 6px 10px; font-size: 11px; font-weight: 600; text-align: left; }"
                "QPushButton:hover { background-color: rgba(0, 210, 184, 0.25); color: #FFFFFF; }"
            )
            self.reply_btn.clicked.connect(self._on_quick_reply)
            self.reply_btn.hide()
            layout.addWidget(self.reply_btn)

            self.setStyleSheet(
                "QFrame#CallCard {"
                "background-color: #0E1420;"
                "border: 1.5px solid #00D2B8;"
                "border-radius: 18px;"
                "}"
            )

        def _active_avail_geom(self):
            scr = QApplication.screenAt(self.frameGeometry().center()) or QApplication.primaryScreen()
            return scr.availableGeometry() if scr is not None else None

        def mousePressEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton:
                self._drag_origin_global = event.globalPosition().toPoint()
                self._drag_start_pos = self.pos()
                self._drag_moved = False
            super().mousePressEvent(event)

        def mouseMoveEvent(self, event) -> None:
            if self._drag_origin_global is not None and self._drag_start_pos is not None:
                delta = event.globalPosition().toPoint() - self._drag_origin_global
                if not self._drag_moved and (abs(delta.x()) >= DRAG_THRESHOLD_PX or abs(delta.y()) >= DRAG_THRESHOLD_PX):
                    self._drag_moved = True
                if self._drag_moved:
                    nx = self._drag_start_pos.x() + delta.x()
                    ny = self._drag_start_pos.y() + delta.y()
                    avail = self._active_avail_geom()
                    if avail is not None:
                        nx, ny = clamp_position_to_work_area(
                            nx, ny, self.width(), self.height(),
                            avail.left() - self._margin,
                            avail.top() - self._margin,
                            avail.right() + 1 + self._margin,
                            avail.bottom() + 1 + self._margin,
                        )
                    self.move(nx, ny)
            super().mouseMoveEvent(event)

        def mouseReleaseEvent(self, event) -> None:
            if event.button() == Qt.MouseButton.LeftButton and self._drag_origin_global is not None:
                was_drag = self._drag_moved
                self._drag_origin_global = None
                self._drag_start_pos = None
                self._drag_moved = False
                if was_drag:
                    prefs = load_call_popup_prefs()
                    prefs["full"] = {"x": int(self.x()), "y": int(self.y())}
                    save_call_popup_prefs(prefs)
            super().mouseReleaseEvent(event)

        def _update_pill_text(self) -> None:
            masked = self._privacy_masked and not self._privacy_revealed
            caller = "Private" if masked else (self._raw_name or self._raw_number or "Call")
            timer_txt = "Ring" if self._phase == "ringing" else self._format_elapsed()
            self._mini_pill.update_content(caller, timer_txt, self._phase)

        def collapse_to_pill(self) -> None:
            self._minimized = True
            self.hide()
            self._update_pill_text()
            self._mini_pill.show_at_saved_or_default()

        def _expand_from_pill(self) -> None:
            self._minimized = False
            self._mini_pill.hide_pill()
            self._show_full_positioned(animate=True)

        def _on_pill_end_call(self) -> None:
            cmd = "decline" if self._phase == "ringing" else "end_call"
            self._trigger(cmd, dismiss_now=True)

        def _reveal_privacy(self) -> None:
            self._privacy_revealed = True
            self.privacy_btn.hide()
            self._refresh_labels()

        def _on_primary_clicked(self) -> None:
            if self._phase == "ringing":
                self._trigger("answer_on_pc", dismiss_now=False)
            else:
                self._trigger(
                    "transfer_to_phone" if self._audio_on_pc else "switch_to_pc",
                    dismiss_now=False,
                )

        def _on_secondary_clicked(self) -> None:
            if self._phase == "ringing":
                self._trigger("decline", dismiss_now=True)
            else:
                self._trigger("end_call", dismiss_now=True)

        def _on_quick_reply(self) -> None:
            if not self._quick_reply_text:
                return
            self.dismiss()
            threading.Thread(
                target=_send_simple_ipc,
                args=(
                    "call_action",
                    ipc_port,
                    {
                        "command": "decline_with_sms",
                        "number": self._raw_number,
                        "message": self._quick_reply_text,
                    },
                ),
                daemon=True,
            ).start()

        def _tick_timer(self) -> None:
            if self._phase in ("active", "dialing") and self._started_ts > 0:
                self._refresh_labels()
            if self._minimized:
                self._update_pill_text()

        def _format_elapsed(self) -> str:
            if self._started_ts <= 0:
                return "Dialing"
            sec = max(0, int(time.time()) - self._started_ts)
            return f"{sec // 60:02d}:{sec % 60:02d}"

        def _refresh_labels(self) -> None:
            masked = self._privacy_masked and not self._privacy_revealed
            if masked:
                self.caller_lbl.setText("Private Call")
                self.number_lbl.setText("Hidden while screen sharing")
                self.privacy_btn.show()
            else:
                self.privacy_btn.hide()
                disp = self._raw_name or self._raw_number or (
                    "Outgoing Call" if self._direction == "outgoing" else "Incoming Call"
                )
                if len(disp) > 48:
                    disp = disp[:45] + "..."
                self.caller_lbl.setText(disp)
                if self._phase == "ringing":
                    sub = self._raw_number if (self._raw_number and self._raw_number != disp) else "Ringing on Phone"
                elif self._phase == "dialing":
                    sub = f"{self._raw_number} • Dialing..." if (self._raw_number and self._raw_number != disp) else "Dialing..."
                else:
                    elapsed = self._format_elapsed()
                    sub = f"{self._raw_number} • {elapsed}" if (self._raw_number and self._raw_number != disp) else elapsed
                self.number_lbl.setText(sub)
            self.number_lbl.show()
            if self._minimized:
                self._update_pill_text()

        def _apply_toggle_btn_style(self, btn: QPushButton, active: bool, accent_hex: str) -> None:
            if active:
                btn.setStyleSheet(
                    f"QPushButton {{ background-color: {accent_hex}; color: #0B101B; "
                    f"border: 1px solid {accent_hex}; border-radius: 10px; "
                    f"padding: 9px 10px; font-size: 12px; font-weight: 800; }}"
                )
            else:
                btn.setStyleSheet(
                    "QPushButton { background-color: #1E293B; color: #E2E8F0; "
                    "border: 1px solid rgba(148, 163, 184, 0.30); border-radius: 10px; "
                    "padding: 9px 10px; font-size: 12px; font-weight: 600; }"
                    "QPushButton:hover { background-color: #334155; color: #FFFFFF; }"
                )

        def _show_full_positioned(self, animate: bool = True) -> None:
            self.adjustSize()
            prefs = load_call_popup_prefs()
            saved = prefs.get("full") if isinstance(prefs.get("full"), dict) else None
            avail = self._active_avail_geom()
            if avail is not None:
                if saved and "x" in saved and "y" in saved:
                    final_x, final_y = clamp_position_to_work_area(
                        int(saved["x"]),
                        int(saved["y"]),
                        self.width(),
                        self.height(),
                        avail.left() - self._margin,
                        avail.top() - self._margin,
                        avail.right() + 1 + self._margin,
                        avail.bottom() + 1 + self._margin,
                    )
                else:
                    final_x = avail.right() - self.width() + self._margin - 16
                    final_y = avail.top() + 14 - self._margin
            else:
                final_x, final_y = 900, 24

            end_pos = QPoint(final_x, final_y)
            if not animate:
                self.move(end_pos)
                self.setWindowOpacity(1.0)
                self.show()
                self.raise_()
                return

            start_pos = QPoint(final_x, final_y - 22)
            self.setWindowOpacity(0.0)
            self.move(start_pos)
            self.show()
            self.raise_()

            self._slide_anim = QPropertyAnimation(self, b"pos", self)
            self._slide_anim.setDuration(210)
            self._slide_anim.setStartValue(start_pos)
            self._slide_anim.setEndValue(end_pos)
            self._slide_anim.setEasingCurve(QEasingCurve.Type.OutCubic)
            self._slide_anim.start()

            self._fade_anim = QPropertyAnimation(self, b"windowOpacity", self)
            self._fade_anim.setDuration(180)
            self._fade_anim.setStartValue(0.0)
            self._fade_anim.setEndValue(1.0)
            self._fade_anim.start()

        def _trigger(self, cmd: str, dismiss_now: bool = True) -> None:
            if dismiss_now:
                self._call_timer.stop()
                self.dismiss()
            threading.Thread(
                target=_send_call_action_ipc,
                args=(cmd, ipc_port),
                daemon=True,
            ).start()

        def show_call(
            self,
            name: str,
            number: str,
            *,
            direction: str = "incoming",
            phase: str = "ringing",
            ts: int = 0,
            audio_on_pc: bool = False,
            muted: bool = False,
            speaker_on: bool = False,
            ai_tag: str = "",
            quick_reply: str = "",
            privacy_masked: bool = False,
            call_controls_visibility: dict | None = None,
            start_minimized_pill: bool = False,
        ) -> None:
            prev_visible = self.isVisible() or self._mini_pill.isVisible()
            new_session_key = f"{(number or '').strip()}|{(direction or 'incoming').lower()}"
            is_new_call = (not prev_visible) or (new_session_key != self._call_session_key)
            self._call_session_key = new_session_key

            self._raw_name = (name or "").strip()
            self._raw_number = (number or "").strip()
            self._direction = str(direction or "incoming").lower()
            self._phase = str(phase or "ringing").lower()
            self._audio_on_pc = bool(audio_on_pc)
            self._muted = bool(muted)
            self._speaker_on = bool(speaker_on)
            self._call_vis = dict(call_controls_visibility or {})
            self._started_ts = int(ts or 0)
            if self._privacy_masked != bool(privacy_masked):
                self._privacy_revealed = False
            self._privacy_masked = bool(privacy_masked)
            self._quick_reply_text = (quick_reply or "").strip()

            pc_route_ok = bool(self._call_vis.get("pc_audio_route_available", False))
            show_route_btn = bool(self._call_vis.get("show_audio_route_toggle", pc_route_ok))
            show_mute = bool(self._call_vis.get("show_mute", True))
            show_speaker = bool(self._call_vis.get("show_speaker_loud", True))

            if self._phase == "ringing":
                self.badge_lbl.setText("INCOMING CALL  •  ALL CONNECT")
                self.answer_btn.setText("Answer on PC" if pc_route_ok else "Answer")
                self.answer_btn.setStyleSheet(
                    "QPushButton { background-color: #16A34A; color: #FFFFFF; border: none; "
                    "border-radius: 10px; padding: 9px 14px; font-size: 12px; font-weight: 700; }"
                    "QPushButton:hover { background-color: #22C55E; }"
                )
                self.answer_btn.show()
                self.speaker_btn.hide()
                self.mute_btn.hide()
                self.decline_btn.setText("Decline")
                self.ignore_btn.setText("Pill")
                self.ignore_btn.setToolTip("Minimize to Mini-Pill")
                self.ignore_btn.show()
                self._call_timer.stop()
                if self._quick_reply_text and not (privacy_masked and not self._privacy_revealed):
                    self.reply_btn.setText(f"SMS & Decline: {self._quick_reply_text[:48]}")
                    self.reply_btn.show()
                else:
                    self.reply_btn.hide()
            else:
                lbl = "OUTGOING CALL  •  ALL CONNECT" if self._direction == "outgoing" else "ACTIVE CALL  •  ALL CONNECT"
                self.badge_lbl.setText(lbl)
                if show_route_btn:
                    self.answer_btn.setText("On Phone" if self._audio_on_pc else "PC / BT Audio")
                    self.answer_btn.setStyleSheet(
                        "QPushButton { background-color: #0F766E; color: #FFFFFF; border: none; "
                        "border-radius: 10px; padding: 9px 10px; font-size: 11.5px; font-weight: 700; }"
                        "QPushButton:hover { background-color: #14B8A6; }"
                    )
                    self.answer_btn.show()
                else:
                    self.answer_btn.hide()

                if show_mute:
                    self.mute_btn.setText("Unmute" if self._muted else "Mute")
                    self._apply_toggle_btn_style(self.mute_btn, self._muted, "#F59E0B")
                    self.mute_btn.show()
                else:
                    self.mute_btn.hide()

                if show_speaker:
                    self.speaker_btn.setText("Speaker ON" if self._speaker_on else "Speaker")
                    self._apply_toggle_btn_style(self.speaker_btn, self._speaker_on, "#00D2B8")
                    self.speaker_btn.show()
                else:
                    self.speaker_btn.hide()

                self.decline_btn.setText("End Call")
                self.ignore_btn.hide()
                self.reply_btn.hide()
                if self._started_ts <= 0:
                    self._started_ts = int(time.time())
                self._call_timer.start()

            if ai_tag and not (privacy_masked and not self._privacy_revealed):
                self.tag_lbl.setText(ai_tag)
                self.tag_lbl.show()
            else:
                self.tag_lbl.hide()

            self._refresh_labels()
            self.adjustSize()

            want_pill = bool(start_minimized_pill or self._call_vis.get("start_minimized_pill", False))
            if is_new_call:
                self._minimized = want_pill
                if want_pill:
                    self.hide()
                    self._update_pill_text()
                    self._mini_pill.show_at_saved_or_default()
                else:
                    self._mini_pill.hide_pill()
                    self._show_full_positioned(animate=True)
            else:
                if self._minimized:
                    self.hide()
                    self._update_pill_text()
                    if not self._mini_pill.isVisible():
                        self._mini_pill.show_at_saved_or_default()
                else:
                    self._mini_pill.hide_pill()
                    if not self.isVisible():
                        self._show_full_positioned(animate=False)

        def dismiss(self) -> None:
            self._call_timer.stop()
            self._minimized = False
            self._call_session_key = ""
            self._mini_pill.hide_pill()
            self.hide()

    call_popup = IncomingCallPopup()

    class ProximityLockWarningPopup(QWidget):
        def __init__(self) -> None:
            super().__init__()
            self.setWindowFlags(
                Qt.WindowType.FramelessWindowHint
                | Qt.WindowType.WindowStaysOnTopHint
                | Qt.WindowType.Tool
            )
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
            self._margin = 16
            self.setFixedWidth(392 + self._margin * 2)
            self._remaining = 5
            self._timer = QTimer(self)
            self._timer.timeout.connect(self._tick)
            self._build_ui()

        def _build_ui(self) -> None:
            font_stack = "'Segoe UI', 'Nirmala UI', sans-serif"
            outer = QVBoxLayout(self)
            outer.setContentsMargins(self._margin, self._margin, self._margin, self._margin)
            card = QFrame(self)
            card.setObjectName("ProxCard")
            shadow = QGraphicsDropShadowEffect(card)
            shadow.setBlurRadius(26)
            shadow.setYOffset(8)
            shadow.setColor(QColor(0, 0, 0, 185))
            card.setGraphicsEffect(shadow)
            outer.addWidget(card)

            row = QHBoxLayout(card)
            row.setContentsMargins(14, 12, 14, 12)
            row.setSpacing(10)

            col = QVBoxLayout()
            col.setSpacing(2)
            self.title_lbl = QLabel("Phone moving away — Locking in 5s", card)
            self.title_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.title_lbl.setStyleSheet(
                "color: #F8FAFC; font-size: 13px; font-weight: 700;"
            )
            col.addWidget(self.title_lbl)
            self.sub_lbl = QLabel("All Connect • Phone as Key", card)
            self.sub_lbl.setTextFormat(Qt.TextFormat.PlainText)
            self.sub_lbl.setStyleSheet(
                "color: #F59E0B; font-size: 11px; font-weight: 600;"
            )
            col.addWidget(self.sub_lbl)
            row.addLayout(col, 1)

            cancel_btn = QPushButton("Cancel", card)
            cancel_btn.setCursor(Qt.CursorShape.PointingHandCursor)
            cancel_btn.setStyleSheet(
                "QPushButton { background-color: #F59E0B; color: #090D16; border: none; "
                "border-radius: 9px; padding: 7px 14px; font-size: 12px; font-weight: 700; }"
                "QPushButton:hover { background-color: #FBBF24; }"
            )
            cancel_btn.clicked.connect(self._on_cancel)
            row.addWidget(cancel_btn)

            self.setStyleSheet(
                "QFrame#ProxCard {"
                "background-color: #0E1420;"
                "border: 1.5px solid #F59E0B;"
                "border-radius: 16px;"
                "}"
            )

        def show_warning(self, seconds: int, reason: str) -> None:
            self._remaining = max(1, seconds)
            self.title_lbl.setText(f"Phone moving away — Locking in {self._remaining}s")
            self.sub_lbl.setText(reason or "All Connect • Phone as Key")
            self.adjustSize()
            screen = QApplication.primaryScreen()
            avail = screen.availableGeometry() if screen is not None else None
            if avail is not None:
                x = avail.right() - self.width() + self._margin - 16
                y = avail.top() + 18 - self._margin
                self.move(x, y)
            self.show()
            self.raise_()
            self._timer.start(1000)

        def _tick(self) -> None:
            self._remaining -= 1
            if self._remaining <= 0:
                self._timer.stop()
                self.hide()
            else:
                self.title_lbl.setText(f"Phone moving away — Locking in {self._remaining}s")

        def _on_cancel(self) -> None:
            self._timer.stop()
            self.hide()
            threading.Thread(
                target=_send_simple_ipc,
                args=("cancel_proximity_lock", ipc_port),
                daemon=True,
            ).start()

        def dismiss(self) -> None:
            self._timer.stop()
            self.hide()

    prox_popup = ProximityLockWarningPopup()

    def poll_queue() -> None:
        try:
            while True:
                msg = msg_queue.get_nowait()
                ev = msg.get("event")
                if ev == "shutdown":
                    prox_popup.dismiss()
                    call_popup.dismiss()
                    toast.dismiss()
                    app.quit()
                    return
                if ev == "proximity_lock_warn_show":
                    prox_popup.show_warning(
                        int(msg.get("seconds", 5)),
                        str(msg.get("reason", "")),
                    )
                    continue
                if ev == "proximity_lock_warn_hide":
                    prox_popup.dismiss()
                    continue
                if ev == "incoming_call_show":
                    call_popup.show_call(
                        str(msg.get("name", "")),
                        str(msg.get("number", "")),
                        direction=str(msg.get("direction", "incoming")),
                        phase=str(msg.get("phase", "ringing")),
                        ts=int(msg.get("ts", 0) or 0),
                        audio_on_pc=bool(msg.get("audio_on_pc", False)),
                        muted=bool(msg.get("muted", False)),
                        speaker_on=bool(msg.get("speaker_on", False)),
                        ai_tag=str(msg.get("ai_tag", "")),
                        quick_reply=str(msg.get("quick_reply", "")),
                        privacy_masked=bool(msg.get("privacy_masked", False)),
                        call_controls_visibility=msg.get("call_controls_visibility") if isinstance(msg.get("call_controls_visibility"), dict) else None,
                        start_minimized_pill=bool(msg.get("start_minimized_pill", False)),
                    )
                    continue
                if ev == "incoming_call_hide":
                    call_popup._call_timer.stop()
                    call_popup.dismiss()
                    continue
                if ev == "notification_dismiss_key":
                    dkey = str(msg.get("notif_key", "")).strip()
                    if dkey and toast.isVisible() and toast._active_notif_key == dkey:
                        toast.dismiss(notify_phone=False)
                    continue
                toast.show_item(msg)
        except queue.Empty:
            pass

    poll_timer = QTimer()
    poll_timer.timeout.connect(poll_queue)
    poll_timer.start(60)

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
    elif "--test" in sys.argv:
        mgr = NotificationPopupManager(ipc_port=port)
        mgr.show_notification(
            app_name="WhatsApp",
            package_name="com.whatsapp",
            title="അപ്പുകുട്ടാ • Akshay 🔥",
            text="അപ്പുകുട്ടാ, മലയാളം കൂട്ടക്ഷരങ്ങൾ & ചില്ലക്ഷരങ്ങൾ! हिन्दी + English *100%* ✅",
            notif_key="test-key-1",
            can_reply=True,
        )
        print("Premium popup sent! Check bottom-right corner for 8 seconds...")
        time.sleep(8.5)
        mgr.stop()


if __name__ == "__main__":
    run_cli_main()
