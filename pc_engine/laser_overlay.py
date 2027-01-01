import ctypes
from ctypes import wintypes
import math
import sys
import threading
import time

if sys.platform == "win32":
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    gdi32 = ctypes.WinDLL("gdi32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    WS_POPUP = 0x80000000
    WS_EX_TOPMOST = 0x00000008
    WS_EX_TRANSPARENT = 0x00000020
    WS_EX_TOOLWINDOW = 0x00000080
    WS_EX_LAYERED = 0x00080000
    WS_EX_NOACTIVATE = 0x08000000

    SW_HIDE = 0
    SW_SHOWNA = 8
    HWND_TOPMOST = wintypes.HWND(-1)
    SWP_NOSIZE = 0x0001
    SWP_NOMOVE = 0x0002
    SWP_NOACTIVATE = 0x0010
    SWP_SHOWWINDOW = 0x0040

    SM_CXSCREEN = 0
    SM_CYSCREEN = 1

    WM_DESTROY = 0x0002
    WM_TIMER = 0x0113
    WM_APP = 0x8000
    WM_APP_MOVE = WM_APP + 1
    WM_APP_HIDE = WM_APP + 2
    WM_APP_QUIT = WM_APP + 3

    ULW_ALPHA = 0x02
    AC_SRC_OVER = 0x00
    AC_SRC_ALPHA = 0x01
    BI_RGB = 0
    DIB_RGB_COLORS = 0

    LRESULT = ctypes.c_ssize_t
    WNDPROC = ctypes.WINFUNCTYPE(
        LRESULT, wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM
    )

    class POINT(ctypes.Structure):
        _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]

    class SIZE(ctypes.Structure):
        _fields_ = [("cx", ctypes.c_long), ("cy", ctypes.c_long)]

    class BLENDFUNCTION(ctypes.Structure):
        _fields_ = [
            ("BlendOp", ctypes.c_ubyte),
            ("BlendFlags", ctypes.c_ubyte),
            ("SourceConstantAlpha", ctypes.c_ubyte),
            ("AlphaFormat", ctypes.c_ubyte),
        ]

    class BITMAPINFOHEADER(ctypes.Structure):
        _fields_ = [
            ("biSize", wintypes.DWORD),
            ("biWidth", ctypes.c_long),
            ("biHeight", ctypes.c_long),
            ("biPlanes", wintypes.WORD),
            ("biBitCount", wintypes.WORD),
            ("biCompression", wintypes.DWORD),
            ("biSizeImage", wintypes.DWORD),
            ("biXPelsPerMeter", ctypes.c_long),
            ("biYPelsPerMeter", ctypes.c_long),
            ("biClrUsed", wintypes.DWORD),
            ("biClrImportant", wintypes.DWORD),
        ]

    class BITMAPINFO(ctypes.Structure):
        _fields_ = [
            ("bmiHeader", BITMAPINFOHEADER),
            ("bmiColors", wintypes.DWORD * 3),
        ]

    class WNDCLASSEXW(ctypes.Structure):
        _fields_ = [
            ("cbSize", wintypes.UINT),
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
            ("hIconSm", wintypes.HICON),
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

    user32.DefWindowProcW.argtypes = [
        wintypes.HWND,
        wintypes.UINT,
        wintypes.WPARAM,
        wintypes.LPARAM,
    ]
    user32.DefWindowProcW.restype = LRESULT
    user32.RegisterClassExW.argtypes = [ctypes.POINTER(WNDCLASSEXW)]
    user32.RegisterClassExW.restype = wintypes.ATOM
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
    user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
    user32.ShowWindow.restype = wintypes.BOOL
    user32.SetWindowPos.argtypes = [
        wintypes.HWND,
        wintypes.HWND,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.UINT,
    ]
    user32.SetWindowPos.restype = wintypes.BOOL
    user32.PostMessageW.argtypes = [
        wintypes.HWND,
        wintypes.UINT,
        wintypes.WPARAM,
        wintypes.LPARAM,
    ]
    user32.PostMessageW.restype = wintypes.BOOL
    user32.SetTimer.argtypes = [
        wintypes.HWND,
        ctypes.c_size_t,
        wintypes.UINT,
        ctypes.c_void_p,
    ]
    user32.SetTimer.restype = ctypes.c_size_t
    user32.KillTimer.argtypes = [wintypes.HWND, ctypes.c_size_t]
    user32.KillTimer.restype = wintypes.BOOL
    user32.GetMessageW.argtypes = [
        ctypes.POINTER(MSG),
        wintypes.HWND,
        wintypes.UINT,
        wintypes.UINT,
    ]
    user32.GetMessageW.restype = wintypes.BOOL
    user32.TranslateMessage.argtypes = [ctypes.POINTER(MSG)]
    user32.DispatchMessageW.argtypes = [ctypes.POINTER(MSG)]
    user32.PostQuitMessage.argtypes = [ctypes.c_int]
    user32.GetDC.argtypes = [wintypes.HWND]
    user32.GetDC.restype = wintypes.HDC
    user32.ReleaseDC.argtypes = [wintypes.HWND, wintypes.HDC]
    user32.GetForegroundWindow.argtypes = []
    user32.GetForegroundWindow.restype = wintypes.HWND
    user32.MonitorFromWindow.argtypes = [wintypes.HWND, wintypes.DWORD]
    user32.MonitorFromWindow.restype = wintypes.HMONITOR
    user32.MonitorFromPoint.argtypes = [wintypes.POINT, wintypes.DWORD]
    user32.MonitorFromPoint.restype = wintypes.HMONITOR
    user32.GetMonitorInfoW.argtypes = [wintypes.HMONITOR, ctypes.c_void_p]
    user32.GetMonitorInfoW.restype = wintypes.BOOL
    user32.GetSystemMetrics.argtypes = [ctypes.c_int]
    user32.GetSystemMetrics.restype = ctypes.c_int
    user32.UpdateLayeredWindow.argtypes = [
        wintypes.HWND,
        wintypes.HDC,
        ctypes.POINTER(POINT),
        ctypes.POINTER(SIZE),
        wintypes.HDC,
        ctypes.POINTER(POINT),
        wintypes.COLORREF,
        ctypes.POINTER(BLENDFUNCTION),
        wintypes.DWORD,
    ]
    user32.UpdateLayeredWindow.restype = wintypes.BOOL

    gdi32.CreateCompatibleDC.argtypes = [wintypes.HDC]
    gdi32.CreateCompatibleDC.restype = wintypes.HDC
    gdi32.DeleteDC.argtypes = [wintypes.HDC]
    gdi32.SelectObject.argtypes = [wintypes.HDC, wintypes.HGDIOBJ]
    gdi32.SelectObject.restype = wintypes.HGDIOBJ
    gdi32.DeleteObject.argtypes = [wintypes.HGDIOBJ]
    gdi32.CreateDIBSection.argtypes = [
        wintypes.HDC,
        ctypes.POINTER(BITMAPINFO),
        wintypes.UINT,
        ctypes.POINTER(ctypes.c_void_p),
        wintypes.HANDLE,
        wintypes.DWORD,
    ]
    gdi32.CreateDIBSection.restype = wintypes.HBITMAP
    kernel32.GetModuleHandleW.argtypes = [wintypes.LPCWSTR]
    kernel32.GetModuleHandleW.restype = wintypes.HINSTANCE


DOT_SIZE = 64


class LaserOverlayManager:
    """
    Zero-latency Win32 UpdateLayeredWindow Air Pointer overlay.
    Qt <0.1ms SetWindowPos .
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._thread: threading.Thread | None = None
        self._hwnd: wintypes.HWND | None = None
        self._ready = threading.Event()
        self._stop_flag = False

        self._target_nx = 0.5
        self._target_ny = 0.5
        self._cur_nx = 0.5
        self._cur_ny = 0.5
        self._active = False
        self._visible = False
        self._last_move = 0.0

    def _ensure_started(self) -> None:
        if sys.platform != "win32":
            return
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop_flag = False
            self._ready.clear()
            self._thread = threading.Thread(
                target=self._win32_loop,
                name="AllConnectLaserOverlay",
                daemon=True,
            )
            self._thread.start()
        self._ready.wait(timeout=1.0)

    def warmup(self) -> None:
        self._ensure_started()

    def move_pointer(self, nx: float, ny: float) -> None:
        self._ensure_started()
        clamped_x = max(0.0, min(1.0, float(nx)))
        clamped_y = max(0.0, min(1.0, float(ny)))
        with self._lock:
            was_active = self._active
            self._target_nx = clamped_x
            self._target_ny = clamped_y
            if not was_active:
                self._cur_nx = clamped_x
                self._cur_ny = clamped_y
            self._active = True
            self._last_move = time.monotonic()
            hwnd = self._hwnd
        if sys.platform == "win32" and hwnd:
            user32.PostMessageW(hwnd, WM_APP_MOVE, 0, 0)

    def hide_pointer(self) -> None:
        with self._lock:
            self._active = False
            hwnd = self._hwnd
        if sys.platform == "win32" and hwnd:
            user32.PostMessageW(hwnd, WM_APP_HIDE, 0, 0)

    def stop(self) -> None:
        self._stop_flag = True
        with self._lock:
            self._active = False
            hwnd = self._hwnd
            self._hwnd = None
        if sys.platform == "win32" and hwnd:
            try:
                user32.PostMessageW(hwnd, WM_APP_QUIT, 0, 0)
            except Exception:
                pass
        t = self._thread
        if t is not None and t.is_alive():
            t.join(timeout=1.0)
        self._thread = None

    def _render_laser_bitmap(self, screen_dc: wintypes.HDC):
        bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
        bmi.bmiHeader.biWidth = DOT_SIZE
        bmi.bmiHeader.biHeight = -DOT_SIZE  # top-down
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        bmi.bmiHeader.biCompression = BI_RGB

        bits_ptr = ctypes.c_void_p()
        hbmp = gdi32.CreateDIBSection(
            screen_dc,
            ctypes.byref(bmi),
            DIB_RGB_COLORS,
            ctypes.byref(bits_ptr),
            None,
            0,
        )
        if not hbmp or not bits_ptr.value:
            return None

        # Pre-multiplied BGRA pixels: glowing crimson aura + bright white laser core
        buf = (ctypes.c_uint32 * (DOT_SIZE * DOT_SIZE)).from_address(bits_ptr.value)
        center = (DOT_SIZE - 1) / 2.0
        max_r = DOT_SIZE / 2.0 - 2.0
        for y in range(DOT_SIZE):
            dy = y - center
            for x in range(DOT_SIZE):
                dx = x - center
                r = math.hypot(dx, dy)
                if r >= max_r:
                    buf[y * DOT_SIZE + x] = 0
                    continue
                if r <= 4.8:
                    # Bright white-pink core
                    t = r / 4.8
                    alpha = 255
                    red = 255
                    green = int(255 * (1.0 - 0.72 * t))
                    blue = int(255 * (1.0 - 0.72 * t))
                elif r <= 10.5:
                    # Crisp laser body
                    t = (r - 4.8) / 5.7
                    alpha = int(245 - 65 * t)
                    red = 255
                    green = int(60 * (1.0 - t))
                    blue = int(60 * (1.0 - t))
                else:
                    # Smooth outer halo
                    t = (r - 10.5) / (max_r - 10.5)
                    alpha = int(175 * ((1.0 - t) ** 2.2))
                    red = 255
                    green = 20
                    blue = 20

                # Premultiply RGB with alpha for AC_SRC_ALPHA
                pr = (red * alpha) // 255
                pg = (green * alpha) // 255
                pb = (blue * alpha) // 255
                buf[y * DOT_SIZE + x] = (
                    (alpha << 24) | (pr << 16) | (pg << 8) | pb
                )
        return hbmp

    def _win32_loop(self) -> None:
        hinst = kernel32.GetModuleHandleW(None)
        class_name = f"AllConnectLaserClass_{threading.get_ident()}"

        def place_window(hwnd: wintypes.HWND, nx: float, ny: float, show: bool) -> None:
            left = 0
            top = 0
            sw = int(user32.GetSystemMetrics(SM_CXSCREEN)) or 1920
            sh = int(user32.GetSystemMetrics(SM_CYSCREEN)) or 1080
            try:
                class MONITORINFO(ctypes.Structure):
                    _fields_ = [
                        ("cbSize", wintypes.DWORD),
                        ("rcMonitor", wintypes.RECT),
                        ("rcWork", wintypes.RECT),
                        ("dwFlags", wintypes.DWORD),
                    ]
                fg = user32.GetForegroundWindow()
                hmon = user32.MonitorFromWindow(fg, 2) if fg else user32.MonitorFromPoint(wintypes.POINT(0, 0), 1)
                if hmon:
                    mi = MONITORINFO()
                    mi.cbSize = ctypes.sizeof(MONITORINFO)
                    if user32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
                        left = int(mi.rcMonitor.left)
                        top = int(mi.rcMonitor.top)
                        sw = max(1, int(mi.rcMonitor.right - mi.rcMonitor.left))
                        sh = max(1, int(mi.rcMonitor.bottom - mi.rcMonitor.top))
            except Exception:
                pass
            px = left + int(round(nx * sw)) - DOT_SIZE // 2
            py = top + int(round(ny * sh)) - DOT_SIZE // 2
            flags = SWP_NOSIZE | SWP_NOACTIVATE
            if show:
                flags |= SWP_SHOWWINDOW
            user32.SetWindowPos(hwnd, HWND_TOPMOST, px, py, 0, 0, flags)
            self._visible = True

        def wnd_proc(hwnd: wintypes.HWND, msg: int, wparam: int, lparam: int) -> int:
            if msg == WM_APP_MOVE:
                with self._lock:
                    active = self._active
                    tnx = self._target_nx
                    tny = self._target_ny
                    first_show = not self._visible
                    if first_show:
                        self._cur_nx = tnx
                        self._cur_ny = tny
                if active:
                    # Immediate 1:1 placement for 0ms air-remote response
                    self._cur_nx = tnx
                    self._cur_ny = tny
                    place_window(hwnd, self._cur_nx, self._cur_ny, show=first_show)
                    user32.SetTimer(hwnd, 1, 8, None)
                return 0

            if msg == WM_APP_HIDE:
                user32.KillTimer(hwnd, 1)
                if self._visible:
                    user32.ShowWindow(hwnd, SW_HIDE)
                    self._visible = False
                return 0

            if msg == WM_TIMER:
                with self._lock:
                    active = self._active
                    last_t = self._last_move
                    tnx = self._target_nx
                    tny = self._target_ny
                if not active:
                    user32.KillTimer(hwnd, 1)
                    return 0
                if (time.monotonic() - last_t) > 2.2:
                    with self._lock:
                        self._active = False
                    user32.KillTimer(hwnd, 1)
                    if self._visible:
                        user32.ShowWindow(hwnd, SW_HIDE)
                        self._visible = False
                    return 0
                dx = tnx - self._cur_nx
                dy = tny - self._cur_ny
                if abs(dx) > 0.0003 or abs(dy) > 0.0003:
                    self._cur_nx += dx * 0.55
                    self._cur_ny += dy * 0.55
                    place_window(hwnd, self._cur_nx, self._cur_ny, show=not self._visible)
                return 0

            if msg == WM_APP_QUIT:
                user32.DestroyWindow(hwnd)
                return 0

            if msg == WM_DESTROY:
                user32.KillTimer(hwnd, 1)
                user32.PostQuitMessage(0)
                return 0

            return user32.DefWindowProcW(hwnd, msg, wparam, lparam)

        proc_ref = WNDPROC(wnd_proc)
        wc = WNDCLASSEXW()
        wc.cbSize = ctypes.sizeof(WNDCLASSEXW)
        wc.lpfnWndProc = proc_ref
        wc.hInstance = hinst
        wc.lpszClassName = class_name
        user32.RegisterClassExW(ctypes.byref(wc))

        ex_style = (
            WS_EX_LAYERED
            | WS_EX_TRANSPARENT
            | WS_EX_TOPMOST
            | WS_EX_TOOLWINDOW
            | WS_EX_NOACTIVATE
        )
        hwnd = user32.CreateWindowExW(
            ex_style,
            class_name,
            "AllConnectAirPointer",
            WS_POPUP,
            0,
            0,
            DOT_SIZE,
            DOT_SIZE,
            None,
            None,
            hinst,
            None,
        )

        if not hwnd:
            self._ready.set()
            return

        screen_dc = user32.GetDC(None)
        mem_dc = gdi32.CreateCompatibleDC(screen_dc)
        hbmp = self._render_laser_bitmap(screen_dc)
        old_obj = gdi32.SelectObject(mem_dc, hbmp) if hbmp else None

        if hbmp:
            pt_dst = POINT(0, 0)
            sz = SIZE(DOT_SIZE, DOT_SIZE)
            pt_src = POINT(0, 0)
            blend = BLENDFUNCTION(AC_SRC_OVER, 0, 255, AC_SRC_ALPHA)
            user32.UpdateLayeredWindow(
                hwnd,
                screen_dc,
                ctypes.byref(pt_dst),
                ctypes.byref(sz),
                mem_dc,
                ctypes.byref(pt_src),
                0,
                ctypes.byref(blend),
                ULW_ALPHA,
            )

        with self._lock:
            self._hwnd = hwnd
        self._ready.set()

        msg = MSG()
        while not self._stop_flag and user32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
            user32.TranslateMessage(ctypes.byref(msg))
            user32.DispatchMessageW(ctypes.byref(msg))

        if old_obj:
            gdi32.SelectObject(mem_dc, old_obj)
        if hbmp:
            gdi32.DeleteObject(hbmp)
        if mem_dc:
            gdi32.DeleteDC(mem_dc)
        if screen_dc:
            user32.ReleaseDC(None, screen_dc)
        with self._lock:
            if self._hwnd == hwnd:
                self._hwnd = None
