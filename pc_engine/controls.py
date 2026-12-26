import base64
import ctypes
from ctypes import wintypes
import hashlib
import io
import os
import subprocess
import sys
import threading
import webbrowser

import psutil
import pyperclip
from PIL import Image, ImageGrab

INPUT_MOUSE = 0
INPUT_KEYBOARD = 1

MOUSEEVENTF_MOVE = 0x0001
MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
MOUSEEVENTF_RIGHTDOWN = 0x0008
MOUSEEVENTF_RIGHTUP = 0x0010
MOUSEEVENTF_MIDDLEDOWN = 0x0020
MOUSEEVENTF_MIDDLEUP = 0x0040
MOUSEEVENTF_WHEEL = 0x0800
MOUSEEVENTF_ABSOLUTE = 0x8000

KEYEVENTF_EXTENDEDKEY = 0x0001
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004

ULONG_PTR = (
    ctypes.c_uint64 if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_uint32
)


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", ctypes.c_long),
        ("dy", ctypes.c_long),
        ("mouseData", ctypes.c_long),
        ("dwFlags", ctypes.c_ulong),
        ("time", ctypes.c_ulong),
        ("dwExtraInfo", ULONG_PTR),
    ]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", ctypes.c_ushort),
        ("wScan", ctypes.c_ushort),
        ("dwFlags", ctypes.c_ulong),
        ("time", ctypes.c_ulong),
        ("dwExtraInfo", ULONG_PTR),
    ]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", ctypes.c_ulong),
        ("wParamL", ctypes.c_ushort),
        ("wParamH", ctypes.c_ushort),
    ]


class _INPUT_UNION(ctypes.Union):
    _fields_ = [
        ("mi", MOUSEINPUT),
        ("ki", KEYBDINPUT),
        ("hi", HARDWAREINPUT),
    ]


class INPUT(ctypes.Structure):
    _anonymous_ = ("u",)
    _fields_ = [
        ("type", ctypes.c_ulong),
        ("u", _INPUT_UNION),
    ]


if sys.platform == "win32":
    _send_input_fn = ctypes.windll.user32.SendInput
    _send_input_fn.argtypes = (ctypes.c_uint, ctypes.POINTER(INPUT), ctypes.c_int)
    _send_input_fn.restype = ctypes.c_uint
else:
    _send_input_fn = None


def _dispatch_inputs(items: list[INPUT]) -> bool:
    if sys.platform != "win32" or _send_input_fn is None or not items:
        return False
    arr = (INPUT * len(items))(*items)
    sent = _send_input_fn(len(items), arr, ctypes.sizeof(INPUT))
    return sent == len(items)


MEDIA_VK_CODES: dict[str, tuple[int, str]] = {
    "play_pause": (0xB3, "Play / Pause toggled"),
    "next": (0xB0, "Skipped to next track"),
    "prev": (0xB1, "Returned to previous track"),
    "stop": (0xB2, "Media stopped"),
    "vol_up": (0xAF, "Volume increased"),
    "vol_down": (0xAE, "Volume decreased"),
    "mute": (0xAD, "Mute toggled"),
}

SPECIAL_VK_CODES: dict[str, int] = {
    "backspace": 0x08,
    "tab": 0x09,
    "enter": 0x0D,
    "shift": 0x10,
    "ctrl": 0x11,
    "alt": 0x12,
    "esc": 0x1B,
    "space": 0x20,
    "page_up": 0x21,
    "page_down": 0x22,
    "end": 0x23,
    "home": 0x24,
    "left": 0x25,
    "up": 0x26,
    "right": 0x27,
    "down": 0x28,
    "delete": 0x2E,
    "win": 0x5B,
    "f1": 0x70,
    "f2": 0x71,
    "f3": 0x72,
    "f4": 0x73,
    "f5": 0x74,
    "f6": 0x75,
    "f7": 0x76,
    "f8": 0x77,
    "f9": 0x78,
    "f10": 0x79,
    "f11": 0x7A,
    "f12": 0x7B,
}

EXTENDED_VK_SET = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2E, 0x5B}


def _resolve_vk(key_name: str) -> int | None:
    k = key_name.strip().lower()
    if k in SPECIAL_VK_CODES:
        return SPECIAL_VK_CODES[k]
    if len(k) == 1 and ("a" <= k <= "z" or "0" <= k <= "9"):
        return ord(k.upper())
    return None


def _make_key_input(vk: int, key_up: bool = False) -> INPUT:
    flags = KEYEVENTF_EXTENDEDKEY if vk in EXTENDED_VK_SET else 0
    if key_up:
        flags |= KEYEVENTF_KEYUP
    return INPUT(
        type=INPUT_KEYBOARD,
        ki=KEYBDINPUT(wVk=vk, wScan=0, dwFlags=flags, time=0, dwExtraInfo=0),
    )


def _make_mouse_input(dx: int = 0, dy: int = 0, data: int = 0, flags: int = 0) -> INPUT:
    return INPUT(
        type=INPUT_MOUSE,
        mi=MOUSEINPUT(
            dx=dx,
            dy=dy,
            mouseData=data,
            dwFlags=flags,
            time=0,
            dwExtraInfo=0,
        ),
    )


# --- Clipboard ---
def get_clipboard_text() -> tuple[bool, str]:
    """ ."""
    try:
        text = pyperclip.paste()
        return True, text if isinstance(text, str) else ""
    except Exception as exc:
        return False, f"Failed to read PC clipboard: {exc}"


def set_clipboard_text(text: str) -> tuple[bool, str]:
    """ ."""
    try:
        pyperclip.copy(text)
        return True, "Copied to PC clipboard"
    except Exception as exc:
        return False, f"Failed to write PC clipboard: {exc}"


_CLIP_IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".bmp"}


def _image_to_compressed_b64(img: Image.Image, max_dim: int = 1600) -> tuple[str, str]:
    if img.mode not in ("RGB", "RGBA"):
        img = img.convert("RGB")
    w, h = img.size
    if max(w, h) > max_dim:
        scale = max_dim / float(max(w, h))
        img = img.resize(
            (max(1, int(round(w * scale))), max(1, int(round(h * scale)))),
            Image.Resampling.LANCZOS,
        )
    if img.mode == "RGBA":
        bg = Image.new("RGB", img.size, (255, 255, 255))
        bg.paste(img, mask=img.split()[3])
        img = bg
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=85, optimize=True)
    raw = buf.getvalue()
    digest = hashlib.blake2b(raw, digest_size=16).hexdigest()
    return digest, base64.b64encode(raw).decode("ascii")


def get_clipboard_image_b64(max_dim: int = 1600) -> tuple[bool, str, str]:
    """ 64 ."""
    if sys.platform != "win32":
        return False, "", ""
    try:
        clip = ImageGrab.grabclipboard()
        if isinstance(clip, Image.Image):
            digest, b64 = _image_to_compressed_b64(clip, max_dim=max_dim)
            return True, digest, b64
        if isinstance(clip, list) and len(clip) == 1:
            p = str(clip[0])
            ext = os.path.splitext(p)[1].lower()
            if ext in _CLIP_IMAGE_EXTS and os.path.isfile(p):
                with Image.open(p) as im:
                    digest, b64 = _image_to_compressed_b64(im, max_dim=max_dim)
                    return True, digest, b64
        return False, "", ""
    except Exception:
        return False, "", ""


def set_clipboard_image_b64(img_b64: str) -> tuple[bool, str]:
    """ Windows CF_DIB ."""
    if sys.platform != "win32":
        return False, "Image clipboard is supported on Windows only"
    try:
        raw = base64.b64decode(img_b64)
        with Image.open(io.BytesIO(raw)) as im:
            rgb = im.convert("RGB")
            bmp_buf = io.BytesIO()
            rgb.save(bmp_buf, format="BMP")
            dib_data = bmp_buf.getvalue()[14:] # BMP 14-byte header 

        user32 = ctypes.windll.user32
        kernel32 = ctypes.windll.kernel32

        kernel32.GlobalAlloc.argtypes = [ctypes.c_uint, ctypes.c_size_t]
        kernel32.GlobalAlloc.restype = ctypes.c_void_p
        kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
        kernel32.GlobalLock.restype = ctypes.c_void_p
        kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
        kernel32.GlobalUnlock.restype = ctypes.c_int
        kernel32.GlobalFree.argtypes = [ctypes.c_void_p]
        kernel32.GlobalFree.restype = ctypes.c_void_p
        user32.OpenClipboard.argtypes = [ctypes.c_void_p]
        user32.OpenClipboard.restype = ctypes.c_int
        user32.EmptyClipboard.restype = ctypes.c_int
        user32.SetClipboardData.argtypes = [ctypes.c_uint, ctypes.c_void_p]
        user32.SetClipboardData.restype = ctypes.c_void_p
        user32.CloseClipboard.restype = ctypes.c_int

        CF_DIB = 8
        GMEM_MOVEABLE = 0x0002

        if not user32.OpenClipboard(None):
            return False, "Could not open Windows clipboard"
        try:
            user32.EmptyClipboard()
            h_mem = kernel32.GlobalAlloc(GMEM_MOVEABLE, len(dib_data))
            if not h_mem:
                return False, "GlobalAlloc failed"
            ptr = kernel32.GlobalLock(h_mem)
            if not ptr:
                kernel32.GlobalFree(h_mem)
                return False, "GlobalLock failed"
            ctypes.memmove(ptr, dib_data, len(dib_data))
            kernel32.GlobalUnlock(h_mem)
            if not user32.SetClipboardData(CF_DIB, h_mem):
                kernel32.GlobalFree(h_mem)
                return False, "SetClipboardData failed"
            return True, "Image copied to PC clipboard"
        finally:
            user32.CloseClipboard()
    except Exception as exc:
        return False, f"Image clipboard error: {exc}"


# --- Media & Volume ---
def send_media_command(command: str) -> tuple[bool, str]:
    """Windows- , ."""
    if sys.platform != "win32":
        return False, "Media controls are supported on Windows only"

    entry = MEDIA_VK_CODES.get(command)
    if entry is None:
        return False, f"Unknown media command: {command}"

    vk_code, label = entry
    try:
        ctypes.windll.user32.keybd_event(vk_code, 0, 0, 0)
        ctypes.windll.user32.keybd_event(vk_code, 0, KEYEVENTF_KEYUP, 0)
        return True, label
    except Exception as exc:
        return False, f"Media command failed: {exc}"


ES_CONTINUOUS = 0x80000000
ES_SYSTEM_REQUIRED = 0x00000001
HWND_BROADCAST = 0xFFFF
WM_SYSCOMMAND = 0x0112
SC_MONITORPOWER = 0xF170
MONITOR_OFF = 2


# --- Power & Lock ---
def get_idle_seconds() -> float:
    """Returns seconds since last keyboard or mouse input using Win32 GetLastInputInfo."""
    if sys.platform != "win32":
        return 9999.0
    try:
        class LASTINPUTINFO(ctypes.Structure):
            _fields_ = [
                ("cbSize", wintypes.UINT),
                ("dwTime", wintypes.DWORD),
            ]

        lii = LASTINPUTINFO(cbSize=ctypes.sizeof(LASTINPUTINFO))
        if not ctypes.windll.user32.GetLastInputInfo(ctypes.byref(lii)):
            return 9999.0
        kernel32 = ctypes.windll.kernel32
        kernel32.GetTickCount64.restype = ctypes.c_uint64
        now_ms = int(kernel32.GetTickCount64())
        # dwTime is 32-bit GetTickCount; compute modular delta safely
        delta_ms = (now_ms & 0xFFFFFFFF) - int(lii.dwTime)
        if delta_ms < 0:
            delta_ms += 0x100000000
        return max(0.0, delta_ms / 1000.0)
    except Exception:
        return 9999.0


def is_fullscreen_app_active() -> bool:
    """Returns True if the foreground window occupies the full monitor (video/presentation/game)."""
    if sys.platform != "win32":
        return False
    try:
        user32 = ctypes.windll.user32
        user32.GetForegroundWindow.restype = ctypes.c_void_p
        hwnd = user32.GetForegroundWindow()
        if not hwnd:
            return False

        class MONITORINFO(ctypes.Structure):
            _fields_ = [
                ("cbSize", wintypes.DWORD),
                ("rcMonitor", wintypes.RECT),
                ("rcWork", wintypes.RECT),
                ("dwFlags", wintypes.DWORD),
            ]

        MONITOR_DEFAULTTONEAREST = 2
        user32.MonitorFromWindow.argtypes = [ctypes.c_void_p, wintypes.DWORD]
        user32.MonitorFromWindow.restype = ctypes.c_void_p
        hmon = user32.MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)
        if not hmon:
            return False

        win_rect = wintypes.RECT()
        if not user32.GetWindowRect(ctypes.c_void_p(hwnd), ctypes.byref(win_rect)):
            return False

        mi = MONITORINFO(cbSize=ctypes.sizeof(MONITORINFO))
        if not user32.GetMonitorInfoW(ctypes.c_void_p(hmon), ctypes.byref(mi)):
            return False

        mon_w = max(1, mi.rcMonitor.right - mi.rcMonitor.left)
        mon_h = max(1, mi.rcMonitor.bottom - mi.rcMonitor.top)
        win_w = win_rect.right - win_rect.left
        win_h = win_rect.bottom - win_rect.top
        return win_w >= (mon_w - 4) and win_h >= (mon_h - 4)
    except Exception:
        return False


def is_windows_workstation_locked() -> bool:
    """Returns True when Windows is locked or showing the Winlogon/Lock desktop."""
    if sys.platform != "win32":
        return False

    user32 = ctypes.windll.user32
    user32.OpenInputDesktop.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    user32.OpenInputDesktop.restype = ctypes.c_void_p
    user32.GetUserObjectInformationW.argtypes = [
        ctypes.c_void_p,
        ctypes.c_int,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
    ]
    user32.GetUserObjectInformationW.restype = wintypes.BOOL
    user32.CloseDesktop.argtypes = [ctypes.c_void_p]
    user32.CloseDesktop.restype = wintypes.BOOL

    DESKTOP_READOBJECTS = 0x0001
    UOI_NAME = 2

    h_desk = user32.OpenInputDesktop(0, False, DESKTOP_READOBJECTS)
    if not h_desk:
        return True

    try:
        buf = ctypes.create_unicode_buffer(128)
        needed = wintypes.DWORD(0)
        ok = user32.GetUserObjectInformationW(
            h_desk,
            UOI_NAME,
            buf,
            ctypes.sizeof(buf),
            ctypes.byref(needed),
        )
        if ok:
            if buf.value.strip().lower() != "default":
                return True
    except Exception:
        pass
    finally:
        user32.CloseDesktop(h_desk)

    # Secondary Windows 10/11 session lock state check via WTSQuerySessionInformationW (WTSSessionInfoEx = 25)
    try:
        wts = ctypes.WinDLL("wtsapi32", use_last_error=True)
        wts.WTSQuerySessionInformationW.argtypes = [
            wintypes.HANDLE,
            wintypes.DWORD,
            ctypes.c_int,
            ctypes.POINTER(ctypes.c_void_p),
            ctypes.POINTER(wintypes.DWORD),
        ]
        wts.WTSQuerySessionInformationW.restype = wintypes.BOOL
        wts.WTSFreeMemory.argtypes = [ctypes.c_void_p]
        ptr = ctypes.c_void_p()
        byte_cnt = wintypes.DWORD(0)
        if wts.WTSQuerySessionInformationW(
            None, 0xFFFFFFFF, 25, ctypes.byref(ptr), ctypes.byref(byte_cnt)
        ):
            try:
                is_64 = ctypes.sizeof(ctypes.c_void_p) == 8
                flags_idx = 4 if is_64 else 3
                min_bytes = (flags_idx + 1) * 4
                if byte_cnt.value >= min_bytes and ptr.value:
                    hdr = (ctypes.c_uint32 * (flags_idx + 1)).from_address(ptr.value)
                    # Level == 1 and SessionFlags == 0 (WTS_SESSIONSTATE_LOCK)
                    # Note: on 64-bit Windows WTSINFOEXW adds 4 bytes alignment padding before the union.
                    if hdr[0] == 1 and hdr[flags_idx] == 0:
                        return True
            finally:
                wts.WTSFreeMemory(ptr)
    except Exception:
        pass

    return False


def _power_off_monitor_async() -> None:
    """Turns off the laptop display after LockWorkStation switches to Winlogon."""
    try:
        user32 = ctypes.windll.user32
        user32.PostMessageW.argtypes = [
            wintypes.HWND,
            wintypes.UINT,
            wintypes.WPARAM,
            wintypes.LPARAM,
        ]
        user32.PostMessageW.restype = wintypes.BOOL
        user32.PostMessageW(
            HWND_BROADCAST,
            WM_SYSCOMMAND,
            SC_MONITORPOWER,
            MONITOR_OFF,
        )
    except Exception:
        pass


def _sleep_workstation_async() -> None:
    """Puts Windows to Sleep (S3 / Modern Standby) via Win32 SetSuspendState."""
    try:
        powr = ctypes.WinDLL("powrprof", use_last_error=True)
        powr.SetSuspendState.argtypes = [
            wintypes.BOOLEAN,
            wintypes.BOOLEAN,
            wintypes.BOOLEAN,
        ]
        powr.SetSuspendState.restype = wintypes.BOOLEAN
        powr.SetSuspendState(False, False, False)
    except Exception:
        pass


def run_power_command(command: str) -> tuple[bool, str]:
    """Executes Windows workstation power & lock commands."""
    if sys.platform != "win32":
        return False, "Power controls are supported on Windows only"

    cmd = str(command or "").strip().lower()
    no_win = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)

    try:
        if cmd == "lock":
            ok = bool(ctypes.windll.user32.LockWorkStation())
            return (True, "Laptop locked") if ok else (False, "LockWorkStation rejected by Windows")

        if cmd == "lock_display_off":
            # Prevent Windows Sleep/Modern Standby before locking so LAN HTTP streams survive.
            ctypes.windll.kernel32.SetThreadExecutionState(
                ES_CONTINUOUS | ES_SYSTEM_REQUIRED
            )
            ok = bool(ctypes.windll.user32.LockWorkStation())
            if not ok:
                return False, "LockWorkStation rejected by Windows"
            timer = threading.Timer(0.35, _power_off_monitor_async)
            timer.daemon = True
            timer.start()
            return True, "Laptop locked & screen turned off"

        if cmd == "display_off":
            timer = threading.Timer(0.15, _power_off_monitor_async)
            timer.daemon = True
            timer.start()
            return True, "Turning off laptop display"

        if cmd == "sleep":
            timer = threading.Timer(0.2, _sleep_workstation_async)
            timer.daemon = True
            timer.start()
            return True, "Putting laptop to sleep"

        if cmd == "restart":
            subprocess.Popen(["shutdown", "/r", "/t", "5"], creationflags=no_win)
            return True, "Restarting laptop in 5 seconds"

        if cmd == "shutdown":
            subprocess.Popen(["shutdown", "/s", "/t", "5"], creationflags=no_win)
            return True, "Shutting down laptop in 5 seconds"

        if cmd == "cancel_shutdown":
            subprocess.Popen(["shutdown", "/a"], creationflags=no_win)
            return True, "Cancelled pending power action"

        return False, f"Unknown power command: {command}"
    except Exception as exc:
        return False, f"Power command failed: {exc}"


def _to_abs_coords(nx: float, ny: float) -> tuple[int, int]:
    """0.0..1.0 Windows ABSOLUTE (0..65535) ."""
    cx = max(0.0, min(1.0, float(nx)))
    cy = max(0.0, min(1.0, float(ny)))
    return int(round(cx * 65535.0)), int(round(cy * 65535.0))


def move_mouse_abs(nx: float, ny: float) -> bool:
    """ (0..1) ."""
    ax, ay = _to_abs_coords(nx, ny)
    return _dispatch_inputs(
        [_make_mouse_input(dx=ax, dy=ay, flags=MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE)]
    )


def click_mouse_abs(
    nx: float, ny: float, button: str = "left", double: bool = False
) -> bool:
    """ / ."""
    pairs = {
        "left": (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
        "right": (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
        "middle": (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
    }
    pair = pairs.get(button.lower())
    if pair is None:
        return False

    ax, ay = _to_abs_coords(nx, ny)
    down_flag, up_flag = pair
    events = [
        _make_mouse_input(dx=ax, dy=ay, flags=MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE),
        _make_mouse_input(
            dx=ax, dy=ay, flags=down_flag | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE
        ),
        _make_mouse_input(
            dx=ax, dy=ay, flags=up_flag | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE
        ),
    ]
    if double:
        events.extend(
            [
                _make_mouse_input(
                    dx=ax,
                    dy=ay,
                    flags=down_flag | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE,
                ),
                _make_mouse_input(
                    dx=ax,
                    dy=ay,
                    flags=up_flag | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE,
                ),
            ]
        )
    return _dispatch_inputs(events)


def set_mouse_button_abs(nx: float, ny: float, button: str, state: str) -> bool:
    """ (Drag & Drop)."""
    mapping = {
        ("left", "down"): MOUSEEVENTF_LEFTDOWN,
        ("left", "up"): MOUSEEVENTF_LEFTUP,
        ("right", "down"): MOUSEEVENTF_RIGHTDOWN,
        ("right", "up"): MOUSEEVENTF_RIGHTUP,
        ("middle", "down"): MOUSEEVENTF_MIDDLEDOWN,
        ("middle", "up"): MOUSEEVENTF_MIDDLEUP,
    }
    flag = mapping.get((button.lower(), state.lower()))
    if flag is None:
        return False
    ax, ay = _to_abs_coords(nx, ny)
    return _dispatch_inputs(
        [
            _make_mouse_input(
                dx=ax, dy=ay, flags=flag | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE
            )
        ]
    )


def scroll_mouse_at(nx: float, ny: float, delta: int) -> bool:
    """ ."""
    ax, ay = _to_abs_coords(nx, ny)
    events = [
        _make_mouse_input(dx=ax, dy=ay, flags=MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE)
    ]
    if delta != 0:
        events.append(_make_mouse_input(data=delta, flags=MOUSEEVENTF_WHEEL))
    return _dispatch_inputs(events)


# --- Wireless Mouse & Keyboard ---
def move_mouse(dx: int, dy: int) -> bool:
    """ ."""
    if dx == 0 and dy == 0:
        return True
    return _dispatch_inputs([_make_mouse_input(dx=dx, dy=dy, flags=MOUSEEVENTF_MOVE)])


def set_mouse_button(button: str, state: str) -> bool:
    """ (Drag & Drop)."""
    mapping = {
        ("left", "down"): MOUSEEVENTF_LEFTDOWN,
        ("left", "up"): MOUSEEVENTF_LEFTUP,
        ("right", "down"): MOUSEEVENTF_RIGHTDOWN,
        ("right", "up"): MOUSEEVENTF_RIGHTUP,
        ("middle", "down"): MOUSEEVENTF_MIDDLEDOWN,
        ("middle", "up"): MOUSEEVENTF_MIDDLEUP,
    }
    flag = mapping.get((button.lower(), state.lower()))
    if flag is None:
        return False
    return _dispatch_inputs([_make_mouse_input(flags=flag)])


def click_mouse(button: str = "left", double: bool = False) -> bool:
    """ / ."""
    pairs = {
        "left": (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
        "right": (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
        "middle": (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
    }
    pair = pairs.get(button.lower())
    if pair is None:
        return False

    down_flag, up_flag = pair
    events = [
        _make_mouse_input(flags=down_flag),
        _make_mouse_input(flags=up_flag),
    ]
    if double:
        events.extend(
            [
                _make_mouse_input(flags=down_flag),
                _make_mouse_input(flags=up_flag),
            ]
        )
    return _dispatch_inputs(events)


def scroll_mouse(delta: int) -> bool:
    """ ( = , = )."""
    if delta == 0:
        return True
    return _dispatch_inputs([_make_mouse_input(data=delta, flags=MOUSEEVENTF_WHEEL)])


def type_text(text: str) -> bool:
    """ ."""
    if not text:
        return True
    events: list[INPUT] = []
    for ch in text:
        if ch == "\n" or ch == "\r":
            events.append(_make_key_input(0x0D, key_up=False))
            events.append(_make_key_input(0x0D, key_up=True))
            continue
        encoded = ch.encode("utf-16-le")
        for i in range(0, len(encoded), 2):
            code_unit = int.from_bytes(encoded[i : i + 2], "little")
            events.append(
                INPUT(
                    type=INPUT_KEYBOARD,
                    ki=KEYBDINPUT(
                        wVk=0,
                        wScan=code_unit,
                        dwFlags=KEYEVENTF_UNICODE,
                        time=0,
                        dwExtraInfo=0,
                    ),
                )
            )
            events.append(
                INPUT(
                    type=INPUT_KEYBOARD,
                    ki=KEYBDINPUT(
                        wVk=0,
                        wScan=code_unit,
                        dwFlags=KEYEVENTF_UNICODE | KEYEVENTF_KEYUP,
                        time=0,
                        dwExtraInfo=0,
                    ),
                )
            )
    return _dispatch_inputs(events)


def press_key(key_name: str) -> bool:
    """Enter, Backspace, Arrow keys ."""
    vk = _resolve_vk(key_name)
    if vk is None:
        return False
    return _dispatch_inputs(
        [_make_key_input(vk, key_up=False), _make_key_input(vk, key_up=True)]
    )


def press_shortcut(keys: list[str]) -> bool:
    """Ctrl+C, Alt+Tab, Win+D ."""
    vks: list[int] = []
    for k in keys:
        vk = _resolve_vk(str(k))
        if vk is None:
            return False
        vks.append(vk)
    if not vks:
        return False

    events = [_make_key_input(vk, key_up=False) for vk in vks]
    events.extend(_make_key_input(vk, key_up=True) for vk in reversed(vks))
    return _dispatch_inputs(events)


_APP_ALIASES: dict[str, list[str]] = {
    "vscode": ["code"],
    "code": ["code"],
    "chrome": ["cmd", "/c", "start", "", "chrome"],
    "edge": ["cmd", "/c", "start", "", "msedge"],
    "explorer": ["explorer.exe"],
    "notepad": ["notepad.exe"],
    "calc": ["calc.exe"],
    "calculator": ["calc.exe"],
    "cmd": ["cmd.exe"],
    "powershell": ["powershell.exe"],
    "terminal": ["wt.exe"],
    "taskmgr": ["taskmgr.exe"],
    "snippingtool": ["snippingtool.exe"],
    "settings": ["cmd", "/c", "start", "", "ms-settings:"],
}


def run_macro_action(macro_type: str, value: str, label: str = "") -> tuple[bool, str]:
    """Custom Macro Deck ."""
    mtype = (macro_type or "").strip().lower()
    val = (value or "").strip()
    title = (label or val or mtype).strip()

    if not mtype or not val:
        return False, "Empty macro action"

    try:
        if mtype == "shortcut":
            parts = [p.strip().lower() for p in val.split("+") if p.strip()]
            ok = press_shortcut(parts)
            return ok, f"Executed {title}" if ok else f"Unknown shortcut: {val}"

        if mtype == "key":
            ok = press_key(val)
            return ok, f"Pressed {title}" if ok else f"Unknown key: {val}"

        if mtype == "media":
            return send_media_command(val)

        if mtype == "power":
            return run_power_command(val)

        if mtype == "url":
            url = val if val.lower().startswith(("http://", "https://")) else f"https://{val}"
            ok = webbrowser.open(url, new=2)
            return bool(ok), f"Opened {title}" if ok else "Could not open URL"

        if mtype == "app":
            alias = _APP_ALIASES.get(val.lower())
            if alias is not None:
                kw = {"creationflags": subprocess.CREATE_NO_WINDOW} if sys.platform == "win32" else {}
                subprocess.Popen(alias, shell=(alias[0] == "code"), **kw)
                return True, f"Launched {title}"
            if os.path.exists(val):
                os.startfile(val)
                return True, f"Opened {title}"
            if any(ch in val for ch in ("&", "|", ";", ">", "<", "^", "`", "\n", "\r")):
                return False, "Rejected unsafe characters in app launch"
            kw = {"creationflags": subprocess.CREATE_NO_WINDOW} if sys.platform == "win32" else {}
            subprocess.Popen([val], shell=False, **kw)
            return True, f"Launched {title}"

        if mtype == "command":
            kw = {"creationflags": subprocess.CREATE_NO_WINDOW} if sys.platform == "win32" else {}
            subprocess.Popen(val, shell=True, **kw)
            return True, f"Ran {title}"

        return False, f"Unknown macro type: {mtype}"
    except Exception as exc:
        return False, f"Macro failed: {exc}"
