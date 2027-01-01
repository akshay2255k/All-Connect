import base64
import ctypes
from ctypes import wintypes
import io
import sys
from PIL import Image, ImageGrab

if sys.platform == "win32":
    user32 = ctypes.windll.user32
    gdi32 = ctypes.windll.gdi32

    user32.GetDC.argtypes = [wintypes.HWND]
    user32.GetDC.restype = wintypes.HDC
    user32.ReleaseDC.argtypes = [wintypes.HWND, wintypes.HDC]
    user32.ReleaseDC.restype = ctypes.c_int
    user32.GetSystemMetrics.argtypes = [ctypes.c_int]
    user32.GetSystemMetrics.restype = ctypes.c_int

    gdi32.GetDeviceCaps.argtypes = [wintypes.HDC, ctypes.c_int]
    gdi32.GetDeviceCaps.restype = ctypes.c_int
    gdi32.CreateCompatibleDC.argtypes = [wintypes.HDC]
    gdi32.CreateCompatibleDC.restype = wintypes.HDC
    gdi32.CreateCompatibleBitmap.argtypes = [wintypes.HDC, ctypes.c_int, ctypes.c_int]
    gdi32.CreateCompatibleBitmap.restype = wintypes.HBITMAP
    gdi32.SelectObject.argtypes = [wintypes.HDC, wintypes.HGDIOBJ]
    gdi32.SelectObject.restype = wintypes.HGDIOBJ
    gdi32.BitBlt.argtypes = [
        wintypes.HDC,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.HDC,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.DWORD,
    ]
    gdi32.BitBlt.restype = wintypes.BOOL
    gdi32.GetDIBits.argtypes = [
        wintypes.HDC,
        wintypes.HBITMAP,
        wintypes.UINT,
        wintypes.UINT,
        ctypes.c_void_p,
        ctypes.c_void_p,
        wintypes.UINT,
    ]
    gdi32.GetDIBits.restype = ctypes.c_int
    gdi32.DeleteObject.argtypes = [wintypes.HGDIOBJ]
    gdi32.DeleteObject.restype = wintypes.BOOL
    gdi32.DeleteDC.argtypes = [wintypes.HDC]
    gdi32.DeleteDC.restype = wintypes.BOOL

    SRCCOPY = 0x00CC0020
    CAPTUREBLT = 0x40000000
    DIB_RGB_COLORS = 0

    class BITMAPINFOHEADER(ctypes.Structure):
        _fields_ = [
            ("biSize", wintypes.DWORD),
            ("biWidth", wintypes.LONG),
            ("biHeight", wintypes.LONG),
            ("biPlanes", wintypes.WORD),
            ("biBitCount", wintypes.WORD),
            ("biCompression", wintypes.DWORD),
            ("biSizeImage", wintypes.DWORD),
            ("biXPelsPerMeter", wintypes.LONG),
            ("biYPelsPerMeter", wintypes.LONG),
            ("biClrUsed", wintypes.DWORD),
            ("biClrImportant", wintypes.DWORD),
        ]

    class BITMAPINFO(ctypes.Structure):
        _fields_ = [
            ("bmiHeader", BITMAPINFOHEADER),
            ("bmiColors", wintypes.DWORD * 3),
        ]

    def _get_physical_screen_size() -> tuple[int, int]:
        """DPI ."""
        try:
            hdc = user32.GetDC(0)
            if hdc:
                try:
                    # DESKTOPHORZRES = 118, DESKTOPVERTRES = 117
                    w = gdi32.GetDeviceCaps(hdc, 118)
                    h = gdi32.GetDeviceCaps(hdc, 117)
                    if w > 0 and h > 0:
                        return int(w), int(h)
                finally:
                    user32.ReleaseDC(0, hdc)
        except Exception:
            pass
        return int(user32.GetSystemMetrics(0)), int(user32.GetSystemMetrics(1))

    def _grab_win32_gdi() -> Image.Image:
        width, height = _get_physical_screen_size()
        if width <= 0 or height <= 0:
            raise RuntimeError("Invalid screen size")

        hwnd_dc = user32.GetDC(0)
        if not hwnd_dc:
            raise RuntimeError("GetDC failed")

        mem_dc = gdi32.CreateCompatibleDC(hwnd_dc)
        bitmap = gdi32.CreateCompatibleBitmap(hwnd_dc, width, height)
        old_obj = None
        try:
            old_obj = gdi32.SelectObject(mem_dc, bitmap)
            ok = gdi32.BitBlt(
                mem_dc,
                0,
                0,
                width,
                height,
                hwnd_dc,
                0,
                0,
                SRCCOPY | CAPTUREBLT,
            )
            if not ok:
                raise RuntimeError("BitBlt failed")

            bmi = BITMAPINFO()
            bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
            bmi.bmiHeader.biWidth = width
            bmi.bmiHeader.biHeight = -height  # top-down DIB
            bmi.bmiHeader.biPlanes = 1
            bmi.bmiHeader.biBitCount = 32
            bmi.bmiHeader.biCompression = 0  # BI_RGB

            buf_size = width * height * 4
            raw_buf = (ctypes.c_ubyte * buf_size)()
            lines = gdi32.GetDIBits(
                mem_dc,
                bitmap,
                0,
                height,
                raw_buf,
                ctypes.byref(bmi),
                DIB_RGB_COLORS,
            )
            if lines != height:
                raise RuntimeError("GetDIBits incomplete")

            return Image.frombuffer(
                "RGB",
                (width, height),
                raw_buf,
                "raw",
                "BGRX",
                0,
                1,
            )
        finally:
            if old_obj:
                gdi32.SelectObject(mem_dc, old_obj)
            if bitmap:
                gdi32.DeleteObject(bitmap)
            if mem_dc:
                gdi32.DeleteDC(mem_dc)
            user32.ReleaseDC(0, hwnd_dc)
else:
    def _grab_win32_gdi() -> Image.Image:
        return ImageGrab.grab()


def capture_screen_jpeg(
    max_width: int = 1280,
    quality: int = 60,
) -> tuple[str, int, int, bytes]:
    """
    JPEG 64 .
    : (jpg_b64, stream_w, stream_h, raw_jpeg_bytes)
    """
    try:
        img = _grab_win32_gdi()
    except Exception:
        img = ImageGrab.grab()

    if img.mode != "RGB":
        img = img.convert("RGB")

    src_w, src_h = img.size
    clamped_max_w = max(480, min(1920, int(max_width)))
    if src_w > clamped_max_w:
        ratio = clamped_max_w / float(src_w)
        target_w = max(2, int(round(src_w * ratio)))
        target_h = max(2, int(round(src_h * ratio)))
        img = img.resize((target_w, target_h), Image.Resampling.BILINEAR)
    else:
        target_w, target_h = src_w, src_h

    buf = io.BytesIO()
    clamped_q = max(25, min(90, int(quality)))
    img.save(buf, format="JPEG", quality=clamped_q, optimize=False)
    jpg_bytes = buf.getvalue()
    return base64.b64encode(jpg_bytes).decode("ascii"), target_w, target_h, jpg_bytes
