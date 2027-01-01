import ctypes
from ctypes import wintypes
import queue
import sys
import threading
import time
from typing import Callable

if sys.platform == "win32":
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    WH_KEYBOARD_LL = 13
    WH_MOUSE_LL = 14
    WM_QUIT = 0x0012
    WM_HOTKEY = 0x0312
    WM_KEYDOWN = 0x0100
    WM_KEYUP = 0x0101
    WM_SYSKEYDOWN = 0x0104
    WM_SYSKEYUP = 0x0105

    MOD_ALT = 0x0001
    MOD_CONTROL = 0x0002
    MOD_NOREPEAT = 0x4000

    WM_MOUSEMOVE = 0x0200
    WM_LBUTTONDOWN = 0x0201
    WM_RBUTTONDOWN = 0x0204
    WM_MOUSEWHEEL = 0x020A
    WM_INPUT = 0x00FF

    HWND_MESSAGE = wintypes.HWND(-3)
    HID_USAGE_PAGE_GENERIC = 0x01
    HID_USAGE_GENERIC_MOUSE = 0x02
    RIDEV_INPUTSINK = 0x00000100
    RIDEV_REMOVE = 0x00000001
    RID_INPUT = 0x10000003
    RIM_TYPEMOUSE = 0
    MOUSE_MOVE_ABSOLUTE = 0x0001
    RI_MOUSE_WHEEL = 0x0400

    VK_SHIFT = 0x10
    VK_CONTROL = 0x11
    VK_MENU = 0x12
    VK_CAPITAL = 0x14
    VK_LSHIFT = 0xA0
    VK_RSHIFT = 0xA1
    VK_LCONTROL = 0xA2
    VK_RCONTROL = 0xA3
    VK_LMENU = 0xA4
    VK_RMENU = 0xA5
    VK_BACK = 0x08
    VK_TAB = 0x09
    VK_RETURN = 0x0D
    VK_ESCAPE = 0x1B
    VK_SPACE = 0x20
    VK_LEFT = 0x25
    VK_UP = 0x26
    VK_RIGHT = 0x27
    VK_DOWN = 0x28
    VK_A = 0x41
    VK_C = 0x43
    VK_P = 0x50

    ULONG_PTR = (
        ctypes.c_uint64 if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_uint32
    )
    LRESULT = ctypes.c_ssize_t

    class POINT(ctypes.Structure):
        _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]

    class RAWINPUTDEVICE(ctypes.Structure):
        _fields_ = [
            ("usUsagePage", wintypes.USHORT),
            ("usUsage", wintypes.USHORT),
            ("dwFlags", wintypes.DWORD),
            ("hwndTarget", wintypes.HWND),
        ]

    class RAWINPUTHEADER(ctypes.Structure):
        _fields_ = [
            ("dwType", wintypes.DWORD),
            ("dwSize", wintypes.DWORD),
            ("hDevice", wintypes.HANDLE),
            ("wParam", wintypes.WPARAM),
        ]

    class RAWMOUSE_BUTTONS(ctypes.Structure):
        _fields_ = [
            ("usButtonFlags", wintypes.USHORT),
            ("usButtonData", wintypes.USHORT),
        ]

    class RAWMOUSE_UNION(ctypes.Union):
        _fields_ = [
            ("ulButtons", wintypes.ULONG),
            ("buttons", RAWMOUSE_BUTTONS),
        ]

    class RAWMOUSE(ctypes.Structure):
        _anonymous_ = ("u",)
        _fields_ = [
            ("usFlags", wintypes.USHORT),
            ("u", RAWMOUSE_UNION),
            ("ulRawButtons", wintypes.ULONG),
            ("lLastX", ctypes.c_long),
            ("lLastY", ctypes.c_long),
            ("ulExtraInformation", wintypes.ULONG),
        ]

    class RAWINPUT_DATA(ctypes.Union):
        _fields_ = [("mouse", RAWMOUSE)]

    class RAWINPUT(ctypes.Structure):
        _fields_ = [
            ("header", RAWINPUTHEADER),
            ("data", RAWINPUT_DATA),
        ]

    WNDPROC = ctypes.WINFUNCTYPE(
        LRESULT, wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM
    )

    class WNDCLASSW(ctypes.Structure):
        _fields_ = [
            ("style", wintypes.UINT),
            ("lpfnWndProc", WNDPROC),
            ("cbClsExtra", ctypes.c_int),
            ("cbWndExtra", ctypes.c_int),
            ("hInstance", wintypes.HINSTANCE),
            ("hIcon", wintypes.HICON),
            ("hCursor", wintypes.HANDLE),
            ("hbrBackground", wintypes.HBRUSH),
            ("lpszMenuName", wintypes.LPCWSTR),
            ("lpszClassName", wintypes.LPCWSTR),
        ]

    user32.DefWindowProcW.argtypes = [
        wintypes.HWND,
        wintypes.UINT,
        wintypes.WPARAM,
        wintypes.LPARAM,
    ]
    user32.DefWindowProcW.restype = LRESULT
    user32.RegisterClassW.argtypes = [ctypes.POINTER(WNDCLASSW)]
    user32.RegisterClassW.restype = wintypes.ATOM
    user32.CreateWindowExW.argtypes = [
        wintypes.DWORD,
        wintypes.LPCWSTR,
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.HWND,
        wintypes.HMENU,
        wintypes.HINSTANCE,
        wintypes.LPVOID,
    ]
    user32.CreateWindowExW.restype = wintypes.HWND
    user32.DestroyWindow.argtypes = [wintypes.HWND]
    user32.DestroyWindow.restype = wintypes.BOOL
    user32.RegisterRawInputDevices.argtypes = [
        ctypes.POINTER(RAWINPUTDEVICE),
        wintypes.UINT,
        wintypes.UINT,
    ]
    user32.RegisterRawInputDevices.restype = wintypes.BOOL
    user32.GetRawInputData.argtypes = [
        wintypes.HANDLE,
        wintypes.UINT,
        wintypes.LPVOID,
        ctypes.POINTER(wintypes.UINT),
        wintypes.UINT,
    ]
    user32.GetRawInputData.restype = wintypes.UINT

    class KBDLLHOOKSTRUCT(ctypes.Structure):
        _fields_ = [
            ("vkCode", wintypes.DWORD),
            ("scanCode", wintypes.DWORD),
            ("flags", wintypes.DWORD),
            ("time", wintypes.DWORD),
            ("dwExtraInfo", ULONG_PTR),
        ]

    class MSLLHOOKSTRUCT(ctypes.Structure):
        _fields_ = [
            ("pt", POINT),
            ("mouseData", wintypes.DWORD),
            ("flags", wintypes.DWORD),
            ("time", wintypes.DWORD),
            ("dwExtraInfo", ULONG_PTR),
        ]

    class MSG(ctypes.Structure):
        _fields_ = [
            ("hwnd", wintypes.HWND),
            ("message", wintypes.UINT),
            ("wParam", wintypes.WPARAM),
            ("lParam", wintypes.LPARAM),
            ("time", wintypes.DWORD),
            ("pt", POINT),
        ]

    HOOKPROC = ctypes.WINFUNCTYPE(
        LRESULT, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM
    )

    user32.SetWindowsHookExW.argtypes = [
        ctypes.c_int,
        HOOKPROC,
        wintypes.HINSTANCE,
        wintypes.DWORD,
    ]
    user32.SetWindowsHookExW.restype = wintypes.HANDLE
    user32.UnhookWindowsHookEx.argtypes = [wintypes.HANDLE]
    user32.UnhookWindowsHookEx.restype = wintypes.BOOL
    user32.CallNextHookEx.argtypes = [
        wintypes.HANDLE,
        ctypes.c_int,
        wintypes.WPARAM,
        wintypes.LPARAM,
    ]
    user32.CallNextHookEx.restype = LRESULT
    user32.GetKeyState.argtypes = [ctypes.c_int]
    user32.GetKeyState.restype = ctypes.c_short
    user32.GetAsyncKeyState.argtypes = [ctypes.c_int]
    user32.GetAsyncKeyState.restype = ctypes.c_short
    user32.RegisterHotKey.argtypes = [
        wintypes.HWND,
        ctypes.c_int,
        wintypes.UINT,
        wintypes.UINT,
    ]
    user32.RegisterHotKey.restype = wintypes.BOOL
    user32.UnregisterHotKey.argtypes = [wintypes.HWND, ctypes.c_int]
    user32.UnregisterHotKey.restype = wintypes.BOOL
    user32.ToUnicode.argtypes = [
        wintypes.UINT,
        wintypes.UINT,
        ctypes.POINTER(ctypes.c_ubyte),
        ctypes.c_wchar_p,
        ctypes.c_int,
        wintypes.UINT,
    ]
    user32.ToUnicode.restype = ctypes.c_int
    user32.GetKeyboardState.argtypes = [ctypes.POINTER(ctypes.c_ubyte)]
    user32.GetKeyboardState.restype = wintypes.BOOL
    user32.SetCursorPos.argtypes = [ctypes.c_int, ctypes.c_int]
    user32.SetCursorPos.restype = wintypes.BOOL
    user32.GetSystemMetrics.argtypes = [ctypes.c_int]
    user32.GetSystemMetrics.restype = ctypes.c_int
    user32.PostThreadMessageW.argtypes = [
        wintypes.DWORD,
        wintypes.UINT,
        wintypes.WPARAM,
        wintypes.LPARAM,
    ]
    user32.PostThreadMessageW.restype = wintypes.BOOL
    kernel32.GetCurrentThreadId.restype = wintypes.DWORD
    kernel32.GetModuleHandleW.argtypes = [wintypes.LPCWSTR]
    kernel32.GetModuleHandleW.restype = wintypes.HMODULE


class UniversalInputManager:
    """
    Windows- Ctrl + Alt + P 
    (Apple Universal Control ).
    """

    def __init__(
        self,
        is_allowed_fn: Callable[[], bool],
    ) -> None:
        self._is_allowed_fn = is_allowed_fn
        self.events: queue.Queue[dict] = queue.Queue(maxsize=400)
        self._active = False
        self._running = False
        self._thread: threading.Thread | None = None
        self._thread_id: int = 0
        self._kb_hook = None
        self._mouse_hook = None
        self._kb_proc = None
        self._mouse_proc = None
        self._anchor_x: int | None = None
        self._anchor_y: int | None = None
        self._last_toggle_ts: float = 0.0
        self._last_panel_shortcut_ts: float = 0.0
        self._scroll_accum: int = 0
        self._raw_hwnd = None
        self._raw_wndproc = None
        self._ctrl_down = False
        self._alt_down = False
        self._shift_down = False

    @property
    def is_active(self) -> bool:
        return self._active

    def set_active(self, enable: bool) -> bool:
        if enable and not self._is_allowed_fn():
            self._active = False
            return False
        if self._active == enable:
            return self._active
        self._active = enable
        self._anchor_x = None
        self._anchor_y = None
        if enable and sys.platform == "win32":
            self._ctrl_down = bool(
                (user32.GetAsyncKeyState(VK_CONTROL) & 0x8000)
                or (user32.GetAsyncKeyState(VK_LCONTROL) & 0x8000)
                or (user32.GetAsyncKeyState(VK_RCONTROL) & 0x8000)
            )
            self._alt_down = bool(
                (user32.GetAsyncKeyState(VK_MENU) & 0x8000)
                or (user32.GetAsyncKeyState(VK_LMENU) & 0x8000)
                or (user32.GetAsyncKeyState(VK_RMENU) & 0x8000)
            )
            self._shift_down = bool(
                (user32.GetAsyncKeyState(VK_SHIFT) & 0x8000)
                or (user32.GetAsyncKeyState(VK_LSHIFT) & 0x8000)
                or (user32.GetAsyncKeyState(VK_RSHIFT) & 0x8000)
            )
        else:
            self._ctrl_down = False
            self._alt_down = False
            self._shift_down = False
        self._push_event({"cmd": "mode_changed", "active": self._active})
        if self._active:
            self._push_event({"cmd": "universal_show_cursor"})
        return self._active

    def start(self) -> None:
        if sys.platform != "win32" or self._running:
            return
        self._running = True
        self._thread = threading.Thread(
            target=self._hook_loop,
            name="AllConnectUniversalInput",
            daemon=True,
        )
        self._thread.start()

    def stop(self) -> None:
        self._active = False
        self._running = False
        if sys.platform == "win32" and self._thread_id:
            try:
                user32.PostThreadMessageW(self._thread_id, WM_QUIT, 0, 0)
            except Exception:
                pass
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=1.5)
        self._thread = None

    def _push_event(self, item: dict) -> None:
        try:
            self.events.put_nowait(item)
        except queue.Full:
            try:
                self.events.get_nowait()
                self.events.put_nowait(item)
            except Exception:
                pass

    def _vk_to_char(self, vk: int, scan: int) -> str:
        try:
            key_state = (ctypes.c_ubyte * 256)()
            if (
                self._shift_down
                or (user32.GetKeyState(VK_SHIFT) & 0x8000)
                or (user32.GetAsyncKeyState(VK_SHIFT) & 0x8000)
            ):
                key_state[VK_SHIFT] = 0x80
            if user32.GetKeyState(VK_CAPITAL) & 0x0001:
                key_state[VK_CAPITAL] = 0x01
            buf = ctypes.create_unicode_buffer(8)
            res = user32.ToUnicode(vk, scan, key_state, buf, 8, 0)
            if res > 0:
                ch = buf.value[:res]
                if ch and ord(ch[0]) >= 32:
                    return ch
        except Exception:
            pass
        return ""

    def _trigger_doc_scan_shortcut(self) -> None:
        if not self._is_allowed_fn():
            return
        now = time.monotonic()
        if now - self._last_toggle_ts > 0.35:
            self._last_toggle_ts = now
            self._push_event({"cmd": "shortcut_doc_scan"})

    def _trigger_companion_panel_shortcut(self) -> None:
        if not self._is_allowed_fn():
            return
        now = time.monotonic()
        if now - self._last_panel_shortcut_ts > 0.35:
            self._last_panel_shortcut_ts = now
            self._push_event({"cmd": "shortcut_companion_panel"})

    def _trigger_universal_toggle(self, force_off: bool = False) -> None:
        if not force_off and not self._is_allowed_fn():
            return
        now = time.monotonic()
        if now - self._last_toggle_ts > 0.35:
            self._last_toggle_ts = now
            next_state = False if force_off else (not self._active)
            self.set_active(next_state)

    def _hook_loop(self) -> None:
        self._thread_id = int(kernel32.GetCurrentThreadId())

        def kb_callback(nCode: int, wParam: int, lParam: int) -> int:
            if nCode >= 0 and lParam:
                info = ctypes.cast(lParam, ctypes.POINTER(KBDLLHOOKSTRUCT)).contents
                vk = int(info.vkCode)
                is_down = wParam in (WM_KEYDOWN, WM_SYSKEYDOWN)
                is_up = wParam in (WM_KEYUP, WM_SYSKEYUP)

                is_mod_key = vk in (
                    VK_CONTROL,
                    VK_LCONTROL,
                    VK_RCONTROL,
                    VK_MENU,
                    VK_LMENU,
                    VK_RMENU,
                    VK_SHIFT,
                    VK_LSHIFT,
                    VK_RSHIFT,
                )

                if vk in (VK_CONTROL, VK_LCONTROL, VK_RCONTROL):
                    self._ctrl_down = is_down if not is_up else False
                elif vk in (VK_MENU, VK_LMENU, VK_RMENU):
                    self._alt_down = is_down if not is_up else False
                elif vk in (VK_SHIFT, VK_LSHIFT, VK_RSHIFT):
                    self._shift_down = is_down if not is_up else False

                # Always pass modifier KEYUP to Windows so Ctrl/Alt/Shift never get stuck
                if is_up and is_mod_key:
                    return user32.CallNextHookEx(self._kb_hook, nCode, wParam, lParam)

                ctrl_held = (
                    self._ctrl_down
                    or bool(user32.GetAsyncKeyState(VK_CONTROL) & 0x8000)
                    or bool(user32.GetAsyncKeyState(VK_LCONTROL) & 0x8000)
                    or bool(user32.GetAsyncKeyState(VK_RCONTROL) & 0x8000)
                )
                alt_held = (
                    self._alt_down
                    or bool(user32.GetAsyncKeyState(VK_MENU) & 0x8000)
                    or bool(user32.GetAsyncKeyState(VK_LMENU) & 0x8000)
                    or bool(user32.GetAsyncKeyState(VK_RMENU) & 0x8000)
                )

                if is_down and ctrl_held and alt_held and vk == VK_C:
                    if not self._is_allowed_fn():
                        return user32.CallNextHookEx(self._kb_hook, nCode, wParam, lParam)
                    self._trigger_doc_scan_shortcut()
                    return 1

                if is_down and ctrl_held and alt_held and vk == VK_A:
                    if not self._is_allowed_fn():
                        return user32.CallNextHookEx(self._kb_hook, nCode, wParam, lParam)
                    self._trigger_companion_panel_shortcut()
                    return 1

                if is_down and ctrl_held and alt_held and vk in (VK_P, VK_ESCAPE):
                    if vk == VK_P and not self._active and not self._is_allowed_fn():
                        return user32.CallNextHookEx(self._kb_hook, nCode, wParam, lParam)
                    self._trigger_universal_toggle(force_off=(vk == VK_ESCAPE))
                    return 1

                if self._active:
                    if not self._is_allowed_fn():
                        self.set_active(False)
                        return user32.CallNextHookEx(self._kb_hook, nCode, wParam, lParam)

                    if is_down:
                        if vk == VK_BACK:
                            self._push_event({"cmd": "universal_key", "key": "backspace"})
                        elif vk == VK_RETURN:
                            self._push_event({"cmd": "universal_key", "key": "enter"})
                        elif vk == VK_ESCAPE:
                            self._push_event({"cmd": "universal_key", "key": "back"})
                        elif vk == VK_SPACE:
                            self._push_event({"cmd": "universal_text", "text": " "})
                        elif vk == VK_TAB:
                            self._push_event({"cmd": "universal_key", "key": "tab"})
                        elif vk in (VK_LEFT, VK_UP, VK_RIGHT, VK_DOWN):
                            arrow_map = {
                                VK_LEFT: "left",
                                VK_UP: "up",
                                VK_RIGHT: "right",
                                VK_DOWN: "down",
                            }
                            self._push_event(
                                {"cmd": "universal_key", "key": arrow_map[vk]}
                            )
                        elif not ctrl_held and not alt_held:
                            ch = self._vk_to_char(vk, int(info.scanCode))
                            if ch:
                                self._push_event({"cmd": "universal_text", "text": ch})
                    return 1
            return user32.CallNextHookEx(self._kb_hook, nCode, wParam, lParam)

        def mouse_callback(nCode: int, wParam: int, lParam: int) -> int:
            if nCode >= 0 and lParam and self._active:
                if not self._is_allowed_fn():
                    self.set_active(False)
                    return user32.CallNextHookEx(self._mouse_hook, nCode, wParam, lParam)

                info = ctypes.cast(lParam, ctypes.POINTER(MSLLHOOKSTRUCT)).contents
                if wParam == WM_MOUSEMOVE:
                    # Keep Windows cursor pinned at center while WM_INPUT handles mouse + Precision Touchpad deltas
                    if self._anchor_x is None or self._anchor_y is None:
                        sw = int(user32.GetSystemMetrics(0)) or 1920
                        sh = int(user32.GetSystemMetrics(1)) or 1080
                        cx, cy = sw // 2, sh // 2
                        user32.SetCursorPos(cx, cy)
                        self._anchor_x, self._anchor_y = cx, cy
                    return 1
                if wParam == WM_LBUTTONDOWN:
                    self._push_event({"cmd": "universal_click", "button": "left"})
                    return 1
                if wParam == WM_RBUTTONDOWN:
                    self._push_event({"cmd": "universal_click", "button": "back"})
                    return 1
                # Never swallow mouse-button-UP events so Windows buttons never get stuck down
                if wParam in (0x0202, 0x0205, 0x0208):  # WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP
                    return user32.CallNextHookEx(self._mouse_hook, nCode, wParam, lParam)
                if wParam == WM_MOUSEWHEEL:
                    return 1
                return 1
            return user32.CallNextHookEx(self._mouse_hook, nCode, wParam, lParam)

        def raw_wnd_proc(hwnd: wintypes.HWND, msg_id: int, wparam: int, lparam: int) -> int:
            if msg_id == WM_INPUT and self._active:
                if not self._is_allowed_fn():
                    self.set_active(False)
                    return 0
                try:
                    sz = wintypes.UINT(0)
                    hdr_sz = ctypes.sizeof(RAWINPUTHEADER)
                    user32.GetRawInputData(
                        wintypes.HANDLE(lparam),
                        RID_INPUT,
                        None,
                        ctypes.byref(sz),
                        hdr_sz,
                    )
                    if sz.value >= hdr_sz:
                        buf = (ctypes.c_ubyte * sz.value)()
                        copied = user32.GetRawInputData(
                            wintypes.HANDLE(lparam),
                            RID_INPUT,
                            buf,
                            ctypes.byref(sz),
                            hdr_sz,
                        )
                        if copied > 0:
                            raw = ctypes.cast(buf, ctypes.POINTER(RAWINPUT)).contents
                            if raw.header.dwType == RIM_TYPEMOUSE:
                                rm = raw.data.mouse
                                if (rm.usFlags & MOUSE_MOVE_ABSOLUTE) == 0:
                                    dx = int(rm.lLastX)
                                    dy = int(rm.lLastY)
                                    if dx != 0 or dy != 0:
                                        self._push_event(
                                            {"cmd": "universal_move", "dx": dx, "dy": dy}
                                        )
                                if rm.usButtonFlags & RI_MOUSE_WHEEL:
                                    w_delta = ctypes.c_short(rm.usButtonData).value
                                    if w_delta != 0:
                                        self._scroll_accum += int(w_delta)
                                        if abs(self._scroll_accum) >= 40:
                                            self._push_event(
                                                {
                                                    "cmd": "universal_scroll",
                                                    "delta": int(self._scroll_accum),
                                                }
                                            )
                                            self._scroll_accum = 0
                except Exception:
                    pass
                return 0
            return user32.DefWindowProcW(hwnd, msg_id, wparam, lparam)

        self._kb_proc = HOOKPROC(kb_callback)
        self._mouse_proc = HOOKPROC(mouse_callback)
        self._raw_wndproc = WNDPROC(raw_wnd_proc)
        h_mod = kernel32.GetModuleHandleW(None)

        raw_registered = False
        cls_name = f"AllConnectRawInput_{threading.get_ident()}"
        wc = WNDCLASSW()
        wc.lpfnWndProc = self._raw_wndproc
        wc.hInstance = h_mod
        wc.lpszClassName = cls_name
        if user32.RegisterClassW(ctypes.byref(wc)):
            self._raw_hwnd = user32.CreateWindowExW(
                0,
                cls_name,
                cls_name,
                0,
                0,
                0,
                0,
                0,
                HWND_MESSAGE,
                None,
                h_mod,
                None,
            )
            if self._raw_hwnd:
                rid = RAWINPUTDEVICE()
                rid.usUsagePage = HID_USAGE_PAGE_GENERIC
                rid.usUsage = HID_USAGE_GENERIC_MOUSE
                rid.dwFlags = RIDEV_INPUTSINK
                rid.hwndTarget = self._raw_hwnd
                raw_registered = bool(
                    user32.RegisterRawInputDevices(
                        ctypes.byref(rid), 1, ctypes.sizeof(RAWINPUTDEVICE)
                    )
                )
        self._kb_hook = user32.SetWindowsHookExW(WH_KEYBOARD_LL, self._kb_proc, h_mod, 0)
        if not self._kb_hook:
            self._kb_hook = user32.SetWindowsHookExW(WH_KEYBOARD_LL, self._kb_proc, 0, 0)
        if not self._kb_hook:
            print(f"[UNIVERSAL INPUT] Warning: keyboard hook failed (err={ctypes.get_last_error()})")
        self._mouse_hook = user32.SetWindowsHookExW(WH_MOUSE_LL, self._mouse_proc, h_mod, 0)
        if not self._mouse_hook:
            self._mouse_hook = user32.SetWindowsHookExW(WH_MOUSE_LL, self._mouse_proc, 0, 0)
        if not self._mouse_hook:
            print(f"[UNIVERSAL INPUT] Warning: mouse hook failed (err={ctypes.get_last_error()})")

        # Register Win32 global hotkeys as resilient fallback if low-level hook is missed
        hk_p = bool(user32.RegisterHotKey(None, 1, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_P))
        hk_c = bool(user32.RegisterHotKey(None, 2, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_C))
        hk_esc = bool(user32.RegisterHotKey(None, 3, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_ESCAPE))
        hk_a = bool(user32.RegisterHotKey(None, 4, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_A))

        msg = MSG()
        while self._running and user32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
            if msg.message == WM_HOTKEY:
                hk_id = int(msg.wParam)
                if hk_id == 1:
                    self._trigger_universal_toggle(force_off=False)
                elif hk_id == 2:
                    self._trigger_doc_scan_shortcut()
                elif hk_id == 3:
                    self._trigger_universal_toggle(force_off=True)
                elif hk_id == 4:
                    self._trigger_companion_panel_shortcut()
                continue
            user32.TranslateMessage(ctypes.byref(msg))
            user32.DispatchMessageW(ctypes.byref(msg))

        if raw_registered:
            try:
                rid_rm = RAWINPUTDEVICE()
                rid_rm.usUsagePage = HID_USAGE_PAGE_GENERIC
                rid_rm.usUsage = HID_USAGE_GENERIC_MOUSE
                rid_rm.dwFlags = RIDEV_REMOVE
                rid_rm.hwndTarget = None
                user32.RegisterRawInputDevices(
                    ctypes.byref(rid_rm), 1, ctypes.sizeof(RAWINPUTDEVICE)
                )
            except Exception:
                pass
        if self._raw_hwnd:
            try:
                user32.DestroyWindow(self._raw_hwnd)
            except Exception:
                pass
            self._raw_hwnd = None

        for hk_id, ok_reg in ((1, hk_p), (2, hk_c), (3, hk_esc), (4, hk_a)):
            if ok_reg:
                try:
                    user32.UnregisterHotKey(None, hk_id)
                except Exception:
                    pass
        if self._kb_hook:
            user32.UnhookWindowsHookEx(self._kb_hook)
            self._kb_hook = None
        if self._mouse_hook:
            user32.UnhookWindowsHookEx(self._mouse_hook)
            self._mouse_hook = None
        self._thread_id = 0
