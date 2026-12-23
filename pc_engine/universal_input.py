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
        now = time.monotonic()
        if now - self._last_toggle_ts > 0.35:
            self._last_toggle_ts = now
            self._push_event({"cmd": "shortcut_doc_scan"})

    def _trigger_universal_toggle(self, force_off: bool = False) -> None:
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
                    self._trigger_doc_scan_shortcut()
                    return 1

                if is_down and ctrl_held and alt_held and vk == VK_A:
                    self._push_event({"cmd": "shortcut_companion_panel"})
                    return 1

                if is_down and ctrl_held and alt_held and vk in (VK_P, VK_ESCAPE):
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
                    x, y = int(info.pt.x), int(info.pt.y)
                    if self._anchor_x is None or self._anchor_y is None:
                        sw = int(user32.GetSystemMetrics(0)) or 1920
                        sh = int(user32.GetSystemMetrics(1)) or 1080
                        cx, cy = sw // 2, sh // 2
                        user32.SetCursorPos(cx, cy)
                        self._anchor_x, self._anchor_y = cx, cy
                    else:
                        dx = x - self._anchor_x
                        dy = y - self._anchor_y
                        if dx != 0 or dy != 0:
                            self._push_event({"cmd": "universal_move", "dx": dx, "dy": dy})
                    return 1
                if wParam == WM_LBUTTONDOWN:
                    self._push_event({"cmd": "universal_click", "button": "left"})
                    return 1
                if wParam == WM_RBUTTONDOWN:
                    self._push_event({"cmd": "universal_click", "button": "back"})
                    return 1
                if wParam == WM_MOUSEWHEEL:
                    delta = ctypes.c_short((info.mouseData >> 16) & 0xFFFF).value
                    if delta != 0:
                        self._push_event({"cmd": "universal_scroll", "delta": int(delta)})
                    return 1
                return 1
            return user32.CallNextHookEx(self._mouse_hook, nCode, wParam, lParam)

        self._kb_proc = HOOKPROC(kb_callback)
        self._mouse_proc = HOOKPROC(mouse_callback)
        h_mod = kernel32.GetModuleHandleW(None)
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
                    self._push_event({"cmd": "shortcut_companion_panel"})
                continue
            user32.TranslateMessage(ctypes.byref(msg))
            user32.DispatchMessageW(ctypes.byref(msg))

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
