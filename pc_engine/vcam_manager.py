"""
All Connect Virtual Camera Manager (Windows 11 Media Foundation User-Mode VCam).

Communicates with AllConnectVCam.dll (COM source loaded by Windows FrameServer)
via Shared Memory (Global\\AllConnectVCamMem) and manages MFCreateVirtualCamera
lifecycle, stream_active state monitoring, and Pillow RGB24 frame pushing.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import ctypes
from ctypes import wintypes
import io
import os
import threading
import time
import winreg
from typing import Callable, Optional, Tuple

from PIL import Image, ImageOps


CLSID_ALL_CONNECT_VCAM = "{A11C0001-7D2B-4E91-9A4C-AC0000000001}"
FRIENDLY_NAME = "All Connect Phone Camera"

AC_VCAM_SHM_NAME_GLOBAL = "Global\\AllConnectVCamMem"
AC_VCAM_SHM_NAME_LOCAL = "Local\\AllConnectVCamMem"
AC_VCAM_MUTEX_NAME_GLOBAL = "Global\\AllConnectVCamMutex"
AC_VCAM_MUTEX_NAME_LOCAL = "Local\\AllConnectVCamMutex"
MUTEX_ALL_ACCESS = 0x001F0001
WAIT_OBJECT_0 = 0x00000000
WAIT_ABANDONED = 0x00000080
AC_VCAM_MAGIC = 0x4143564D  # 'ACVM'
AC_VCAM_VERSION = 1
AC_VCAM_WIDTH = 1280
AC_VCAM_HEIGHT = 720
AC_VCAM_FPS = 30
AC_VCAM_RGB_BYTES = AC_VCAM_WIDTH * AC_VCAM_HEIGHT * 3  # 2,764,800 bytes

# Win32 / COM constants
FILE_MAP_ALL_ACCESS = 0x000F001F
PAGE_READWRITE = 0x04
INVALID_HANDLE_VALUE = wintypes.HANDLE(-1).value
SDDL_REVISION_1 = 1
ERROR_ACCESS_DENIED = 5
COINIT_MULTITHREADED = 0x0
MF_VERSION = 0x00020070
MFSTARTUP_FULL = 0
MFVIRTUALCAMERA_TYPE_SOFTWARE = 0
MFVIRTUALCAMERA_LIFETIME_SESSION = 0
MFVIRTUALCAMERA_ACCESS_CURRENTUSER = 0

# D:(A;;GA;;;WD)(A;;GA;;;SY)(A;;GA;;;LS)(A;;GA;;;AU)
AC_VCAM_SDDL = "D:(A;;GA;;;WD)(A;;GA;;;SY)(A;;GA;;;LS)(A;;GA;;;AU)"


class GUID(ctypes.Structure):
    _fields_ = [
        ("Data1", wintypes.DWORD),
        ("Data2", wintypes.WORD),
        ("Data3", wintypes.WORD),
        ("Data4", ctypes.c_ubyte * 8),
    ]


# KSCATEGORY_VIDEO_CAMERA {E5323777-F976-4f5b-9B55-B94699C46E44}
KSCATEGORY_VIDEO_CAMERA = GUID(
    0xE5323777,
    0xF976,
    0x4F5B,
    (ctypes.c_ubyte * 8)(0x9B, 0x55, 0xB9, 0x46, 0x99, 0xC4, 0x6E, 0x44),
)


class SECURITY_ATTRIBUTES(ctypes.Structure):
    _fields_ = [
        ("nLength", wintypes.DWORD),
        ("lpSecurityDescriptor", ctypes.c_void_p),
        ("bInheritHandle", wintypes.BOOL),
    ]


class AllConnectVCamShm(ctypes.Structure):
    """Matches pc_engine/vcam_cpp/shared_mem.h byte-for-byte (#pragma pack(1))."""

    _pack_ = 1
    _fields_ = [
        ("magic", ctypes.c_uint32),
        ("version", ctypes.c_uint32),
        ("stream_active", ctypes.c_int32),
        ("phone_online", ctypes.c_int32),
        ("frame_seq", ctypes.c_int32),
        ("width", ctypes.c_uint32),
        ("height", ctypes.c_uint32),
        ("fps", ctypes.c_uint32),
        ("rotation", ctypes.c_uint32),
        ("lock_flag", ctypes.c_int32),
        ("last_frame_ms", ctypes.c_uint64),
        ("rgb_data", ctypes.c_uint8 * AC_VCAM_RGB_BYTES),
    ]


def _setup_win32():
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    adv = ctypes.WinDLL("advapi32", use_last_error=True)

    k32.OpenFileMappingW.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.LPCWSTR]
    k32.OpenFileMappingW.restype = wintypes.HANDLE

    k32.CreateFileMappingW.argtypes = [
        wintypes.HANDLE,
        ctypes.POINTER(SECURITY_ATTRIBUTES),
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.LPCWSTR,
    ]
    k32.CreateFileMappingW.restype = wintypes.HANDLE

    k32.MapViewOfFile.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_size_t,
    ]
    k32.MapViewOfFile.restype = ctypes.c_void_p

    k32.UnmapViewOfFile.argtypes = [ctypes.c_void_p]
    k32.UnmapViewOfFile.restype = wintypes.BOOL

    k32.CloseHandle.argtypes = [wintypes.HANDLE]
    k32.CloseHandle.restype = wintypes.BOOL

    k32.LocalFree.argtypes = [ctypes.c_void_p]
    k32.LocalFree.restype = ctypes.c_void_p

    k32.GetTickCount64.argtypes = []
    k32.GetTickCount64.restype = ctypes.c_uint64

    k32.CreateMutexW.argtypes = [ctypes.POINTER(SECURITY_ATTRIBUTES), wintypes.BOOL, wintypes.LPCWSTR]
    k32.CreateMutexW.restype = wintypes.HANDLE

    k32.OpenMutexW.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.LPCWSTR]
    k32.OpenMutexW.restype = wintypes.HANDLE

    k32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    k32.WaitForSingleObject.restype = wintypes.DWORD

    k32.ReleaseMutex.argtypes = [wintypes.HANDLE]
    k32.ReleaseMutex.restype = wintypes.BOOL

    adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(wintypes.ULONG),
    ]
    adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.restype = wintypes.BOOL

    return k32, adv


_K32, _ADV32 = _setup_win32()


def is_vcam_dll_registered() -> bool:
    """Checks HKCR/HKLM COM registration for CLSID_AllConnectVCam."""
    subkey = rf"CLSID\{CLSID_ALL_CONNECT_VCAM}\InprocServer32"
    for root in (winreg.HKEY_CLASSES_ROOT, winreg.HKEY_LOCAL_MACHINE):
        try:
            key_path = subkey if root == winreg.HKEY_CLASSES_ROOT else rf"SOFTWARE\Classes\{subkey}"
            with winreg.OpenKey(root, key_path, 0, winreg.KEY_READ) as k:
                dll_path, _ = winreg.QueryValueEx(k, "")
                if dll_path and os.path.exists(dll_path):
                    return True
        except OSError:
            continue
    return False


class VCamManager:
    """Manages Windows 11 Virtual Camera registration, SHM sync, and frame delivery."""

    # IMFVirtualCamera vtable indices (IUnknown[3] + IMFAttributes[30] + IMFVirtualCamera[...])
    _VTBL_RELEASE = 2
    _VTBL_START = 36
    _VTBL_STOP = 37
    _VTBL_REMOVE = 38
    _VTBL_SHUTDOWN = 43

    def __init__(self, on_log: Optional[Callable[[str], None]] = None):
        self._log = on_log or (lambda msg: print(msg))
        self._lock = threading.RLock()

        self._h_map: Optional[int] = None
        self._h_mutex: Optional[int] = None
        self._p_view: Optional[int] = None
        self._shm: Optional[AllConnectVCamShm] = None
        self._shm_name: str = ""

        # Dedicated COM apartment thread so CoInitializeEx/MFCreateVirtualCamera/Release/CoUninitialize
        # always execute on the exact same thread.
        self._com_executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="vcam-com")
        self._vcam_ptr = ctypes.c_void_p(0)
        self._coinit_done = False
        self._mf_started = False
        self.vcam_registered_runtime = False
        self.dll_registered = is_vcam_dll_registered()
        self.last_error: str = ""

        self._last_stream_active = False
        self._last_global_shm_probe = 0.0
        self._lock_held_since = 0.0
        self._user_rotation = 0  # Extra 0/90/180/270 degrees requested from PC UI
        self._lens = "back"
        self._torch = False

    def ensure_shm(self) -> bool:
        """Opens Global\\AllConnectVCamMem (or creates with permissive DACL / Local fallback)."""
        with self._lock:
            if self._shm is not None:
                # If currently attached to Local fallback, check if Global appeared (throttled to 2.0s)
                if self._shm_name == AC_VCAM_SHM_NAME_LOCAL:
                    now = time.monotonic()
                    if (now - self._last_global_shm_probe) >= 2.0:
                        self._last_global_shm_probe = now
                        h_global = _K32.OpenFileMappingW(FILE_MAP_ALL_ACCESS, False, AC_VCAM_SHM_NAME_GLOBAL)
                        if h_global:
                            self._close_shm_unlocked()
                            return self._attach_handle_unlocked(h_global, AC_VCAM_SHM_NAME_GLOBAL)
                return True

            # 1. Try opening existing Global shared memory created by AllConnectVCam.dll
            h_map = _K32.OpenFileMappingW(FILE_MAP_ALL_ACCESS, False, AC_VCAM_SHM_NAME_GLOBAL)
            if h_map:
                return self._attach_handle_unlocked(h_map, AC_VCAM_SHM_NAME_GLOBAL)

            # 2. Try creating Global shared memory with explicit permissive DACL
            p_sd = ctypes.c_void_p(0)
            ok_sd = _ADV32.ConvertStringSecurityDescriptorToSecurityDescriptorW(
                AC_VCAM_SDDL,
                SDDL_REVISION_1,
                ctypes.byref(p_sd),
                None,
            )
            sa = SECURITY_ATTRIBUTES()
            sa.nLength = ctypes.sizeof(SECURITY_ATTRIBUTES)
            sa.lpSecurityDescriptor = p_sd.value if ok_sd else None
            sa.bInheritHandle = False

            try:
                h_map = _K32.CreateFileMappingW(
                    INVALID_HANDLE_VALUE,
                    ctypes.byref(sa) if ok_sd else None,
                    PAGE_READWRITE,
                    0,
                    ctypes.sizeof(AllConnectVCamShm),
                    AC_VCAM_SHM_NAME_GLOBAL,
                )
            finally:
                if p_sd.value:
                    _K32.LocalFree(p_sd)

            if h_map:
                return self._attach_handle_unlocked(h_map, AC_VCAM_SHM_NAME_GLOBAL)

            # 3. Fallback to Local namespace if non-elevated session forbids SeCreateGlobalPrivilege
            h_local = _K32.CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                None,
                PAGE_READWRITE,
                0,
                ctypes.sizeof(AllConnectVCamShm),
                AC_VCAM_SHM_NAME_LOCAL,
            )
            if h_local:
                return self._attach_handle_unlocked(h_local, AC_VCAM_SHM_NAME_LOCAL)

            err = ctypes.get_last_error()
            self.last_error = f"SHM open/create failed (winerr={err})"
            return False

    def _attach_handle_unlocked(self, h_map: int, shm_name: str) -> bool:
        p_view = _K32.MapViewOfFile(h_map, FILE_MAP_ALL_ACCESS, 0, 0, ctypes.sizeof(AllConnectVCamShm))
        if not p_view:
            _K32.CloseHandle(h_map)
            return False

        self._h_map = h_map
        self._p_view = p_view
        self._shm = AllConnectVCamShm.from_address(p_view)
        self._shm_name = shm_name
        if not self._h_mutex:
            p_sd = ctypes.c_void_p(0)
            ok_sd = _ADV32.ConvertStringSecurityDescriptorToSecurityDescriptorW(
                AC_VCAM_SDDL, SDDL_REVISION_1, ctypes.byref(p_sd), None
            )
            sa = SECURITY_ATTRIBUTES()
            sa.nLength = ctypes.sizeof(SECURITY_ATTRIBUTES)
            sa.lpSecurityDescriptor = p_sd.value if ok_sd else None
            sa.bInheritHandle = False
            try:
                h_m = _K32.CreateMutexW(
                    ctypes.byref(sa) if ok_sd else None, False, AC_VCAM_MUTEX_NAME_GLOBAL
                )
                if not h_m:
                    h_m = _K32.OpenMutexW(MUTEX_ALL_ACCESS, False, AC_VCAM_MUTEX_NAME_GLOBAL)
                if not h_m:
                    h_m = _K32.CreateMutexW(
                        ctypes.byref(sa) if ok_sd else None, False, AC_VCAM_MUTEX_NAME_LOCAL
                    )
                if h_m:
                    self._h_mutex = h_m
            finally:
                if p_sd.value:
                    _K32.LocalFree(p_sd)
        if self._shm.magic != AC_VCAM_MAGIC or self._shm.version != AC_VCAM_VERSION:
            self._shm.magic = AC_VCAM_MAGIC
            self._shm.version = AC_VCAM_VERSION
            self._shm.width = AC_VCAM_WIDTH
            self._shm.height = AC_VCAM_HEIGHT
            self._shm.fps = AC_VCAM_FPS
            self._shm.rotation = self._user_rotation
            self._shm.stream_active = 0
            self._shm.phone_online = 0
            self._shm.frame_seq = 0
            self._shm.lock_flag = 0
            self._shm.last_frame_ms = 0
        return True

    def _close_shm_unlocked(self):
        self._shm = None
        self._shm_name = ""
        if self._p_view:
            try:
                _K32.UnmapViewOfFile(self._p_view)
            except Exception:
                pass
            self._p_view = None
        if self._h_map:
            try:
                _K32.CloseHandle(self._h_map)
            except Exception:
                pass
            self._h_map = None
        if self._h_mutex:
            try:
                _K32.CloseHandle(self._h_mutex)
            except Exception:
                pass
            self._h_mutex = None

    def _vtbl_call(self, slot_index: int, argtypes: list, *args) -> int:
        if not self._vcam_ptr.value:
            return -1
        vtbl_ptr = ctypes.cast(self._vcam_ptr, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
        fn_addr = vtbl_ptr[slot_index]
        proto = ctypes.WINFUNCTYPE(ctypes.c_long, ctypes.c_void_p, *argtypes)
        fn = proto(fn_addr)
        return fn(self._vcam_ptr, *args)

    def start(self) -> bool:
        """Creates and activates Windows 11 'All Connect Phone Camera' via MFCreateVirtualCamera."""
        return self._com_executor.submit(self._start_on_com_thread).result(timeout=15.0)

    def _start_on_com_thread(self) -> bool:
        with self._lock:
            self.dll_registered = is_vcam_dll_registered()
            self.ensure_shm()
            if self.vcam_registered_runtime and self._vcam_ptr.value:
                return True

            if not self.dll_registered:
                self.last_error = "AllConnectVCam.dll not registered in HKLM (run install_vcam_admin.bat as Admin)"
                self._log(f"[VCAM] {self.last_error}")
                return False

            try:
                ole32 = ctypes.WinDLL("ole32")
                mfplat = ctypes.WinDLL("mfplat")
                mfsg = ctypes.WinDLL("mfsensorgroup")
            except OSError as e:
                self.last_error = f"Required Windows 11 Media Foundation DLL missing: {e}"
                self._log(f"[VCAM] {self.last_error}")
                return False

            ole32.CoInitializeEx.argtypes = [ctypes.c_void_p, wintypes.DWORD]
            ole32.CoInitializeEx.restype = ctypes.c_long
            hr_co = ole32.CoInitializeEx(None, COINIT_MULTITHREADED)
            # S_OK (0) or S_FALSE (1) mean initialized on this thread; RPC_E_CHANGED_MODE (-2147417850) means STA already active
            if hr_co in (0, 1):
                self._coinit_done = True

            mfplat.MFStartup.argtypes = [wintypes.ULONG, wintypes.DWORD]
            mfplat.MFStartup.restype = ctypes.c_long
            hr_mf = mfplat.MFStartup(MF_VERSION, MFSTARTUP_FULL)
            if hr_mf < 0:
                self.last_error = f"MFStartup failed: 0x{hr_mf & 0xFFFFFFFF:08X}"
                self._log(f"[VCAM] {self.last_error}")
                return False
            self._mf_started = True

            mfsg.MFCreateVirtualCamera.argtypes = [
                ctypes.c_int,
                ctypes.c_int,
                ctypes.c_int,
                wintypes.LPCWSTR,
                wintypes.LPCWSTR,
                ctypes.POINTER(GUID),
                wintypes.ULONG,
                ctypes.POINTER(ctypes.c_void_p),
            ]
            mfsg.MFCreateVirtualCamera.restype = ctypes.c_long

            p_vcam = ctypes.c_void_p(0)
            hr = mfsg.MFCreateVirtualCamera(
                MFVIRTUALCAMERA_TYPE_SOFTWARE,
                MFVIRTUALCAMERA_LIFETIME_SESSION,
                MFVIRTUALCAMERA_ACCESS_CURRENTUSER,
                FRIENDLY_NAME,
                CLSID_ALL_CONNECT_VCAM,
                ctypes.byref(KSCATEGORY_VIDEO_CAMERA),
                1,
                ctypes.byref(p_vcam),
            )
            if hr < 0 or not p_vcam.value:
                self.last_error = f"MFCreateVirtualCamera failed: 0x{hr & 0xFFFFFFFF:08X}"
                self._log(f"[VCAM] {self.last_error}")
                return False

            self._vcam_ptr = p_vcam
            hr_start = self._vtbl_call(self._VTBL_START, [ctypes.c_void_p], None)
            if hr_start < 0:
                self.last_error = f"IMFVirtualCamera::Start failed: 0x{hr_start & 0xFFFFFFFF:08X}"
                self._log(f"[VCAM] {self.last_error}")
                self._release_vcam_unlocked()
                return False

            self.vcam_registered_runtime = True
            self.last_error = ""
            # Try re-attaching Global SHM now that FrameServer may have initialized the source
            self.ensure_shm()
            self._log("[VCAM] 'All Connect Phone Camera' active in Windows Camera/Apps.")
            return True

    def stop(self):
        """Stops and shuts down the session-scoped Virtual Camera cleanly."""
        try:
            self._com_executor.submit(self._stop_on_com_thread).result(timeout=10.0)
        except Exception:
            self._stop_on_com_thread()

    def _stop_on_com_thread(self):
        with self._lock:
            self._release_vcam_unlocked()
            if self._shm is not None:
                try:
                    self._shm.phone_online = 0
                    self._shm.stream_active = 0
                except Exception:
                    pass
            self._close_shm_unlocked()
            self._last_stream_active = False
            self.vcam_registered_runtime = False

    def _release_vcam_unlocked(self):
        if self._vcam_ptr.value:
            try:
                self._vtbl_call(self._VTBL_STOP, [])
            except Exception:
                pass
            try:
                self._vtbl_call(self._VTBL_REMOVE, [])
            except Exception:
                pass
            try:
                self._vtbl_call(self._VTBL_SHUTDOWN, [])
            except Exception:
                pass
            try:
                proto = ctypes.WINFUNCTYPE(wintypes.ULONG, ctypes.c_void_p)
                vtbl_ptr = ctypes.cast(self._vcam_ptr, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
                proto(vtbl_ptr[self._VTBL_RELEASE])(self._vcam_ptr)
            except Exception:
                pass
            self._vcam_ptr = ctypes.c_void_p(0)

        if self._mf_started:
            try:
                ctypes.WinDLL("mfplat").MFShutdown()
            except Exception:
                pass
            self._mf_started = False

        if self._coinit_done:
            try:
                ctypes.WinDLL("ole32").CoUninitialize()
            except Exception:
                pass
            self._coinit_done = False

    def poll_state(self) -> Tuple[bool, bool]:
        """Checks SHM stream_active flag. Returns (changed, is_active)."""
        with self._lock:
            if self._shm is None or self._shm_name != AC_VCAM_SHM_NAME_GLOBAL:
                prev_name = self._shm_name
                self.ensure_shm()
                if prev_name != self._shm_name and self._shm_name == AC_VCAM_SHM_NAME_GLOBAL:
                    self._log("[VCAM] Attached Global\\AllConnectVCamMem shared memory.")
            if self._shm is None:
                return False, False
            active = bool(self._shm.stream_active)
            if active != self._last_stream_active:
                self._last_stream_active = active
                if active:
                    self._log("[VCAM] Camera opened by app!")
                else:
                    self._log("[VCAM] Camera closed!")
                return True, active
            return False, active

    def set_phone_online(self, online: bool):
        with self._lock:
            if self._shm is None or self._shm_name != AC_VCAM_SHM_NAME_GLOBAL:
                self.ensure_shm()
            if self._shm is not None:
                self._shm.phone_online = 1 if online else 0

    def configure(self, lens: Optional[str] = None, torch: Optional[bool] = None, rotation: Optional[int] = None) -> dict:
        with self._lock:
            if lens in ("front", "back"):
                self._lens = lens
            if torch is not None:
                self._torch = bool(torch)
            if rotation is not None:
                self._user_rotation = int(rotation) % 360
                if self._shm is not None:
                    self._shm.rotation = self._user_rotation
            return self.status()

    def status(self) -> dict:
        with self._lock:
            if self._shm is None or self._shm_name != AC_VCAM_SHM_NAME_GLOBAL:
                self.ensure_shm()
            stream_active = bool(self._shm.stream_active) if self._shm is not None else False
            phone_online = bool(self._shm.phone_online) if self._shm is not None else False
            frame_seq = int(self._shm.frame_seq) if self._shm is not None else 0
            return {
                "dll_registered": self.dll_registered or is_vcam_dll_registered(),
                "vcam_ready": self.vcam_registered_runtime,
                "stream_active": stream_active,
                "phone_online": phone_online,
                "frame_seq": frame_seq,
                "shm_name": self._shm_name,
                "lens": self._lens,
                "torch": self._torch,
                "rotation": self._user_rotation,
                "last_error": self.last_error,
            }

    def push_jpeg_frame(self, jpg_bytes: bytes, sensor_orientation: int = 0) -> bool:
        """Decodes JPEG frame from phone, rotates/fits to 1280x720 RGB24, writes to SHM."""
        if not jpg_bytes:
            return False
        if not self.ensure_shm() or self._shm is None:
            return False

        try:
            with Image.open(io.BytesIO(jpg_bytes)) as raw_img:
                img = ImageOps.exif_transpose(raw_img)
                if img.mode != "RGB":
                    img = img.convert("RGB")
                total_rot = (int(sensor_orientation) + self._user_rotation) % 360
                if total_rot == 90:
                    img = img.transpose(Image.Transpose.ROTATE_270)
                elif total_rot == 180:
                    img = img.transpose(Image.Transpose.ROTATE_180)
                elif total_rot == 270:
                    img = img.transpose(Image.Transpose.ROTATE_90)
                elif total_rot:
                    img = img.rotate(-total_rot, expand=True)

                w, h = img.size
                if w == AC_VCAM_WIDTH and h == AC_VCAM_HEIGHT:
                    fitted = img
                elif w >= h:
                    fitted = ImageOps.fit(
                        img,
                        (AC_VCAM_WIDTH, AC_VCAM_HEIGHT),
                        method=Image.Resampling.BILINEAR,
                    )
                else:
                    # Preserve full portrait mobile view cleanly centered on dark backdrop
                    contained = ImageOps.contain(
                        img,
                        (AC_VCAM_WIDTH, AC_VCAM_HEIGHT),
                        method=Image.Resampling.BILINEAR,
                    )
                    fitted = Image.new("RGB", (AC_VCAM_WIDTH, AC_VCAM_HEIGHT), (15, 23, 42))
                    ox = (AC_VCAM_WIDTH - contained.width) // 2
                    oy = (AC_VCAM_HEIGHT - contained.height) // 2
                    fitted.paste(contained, (ox, oy))

                raw_rgb = fitted.tobytes()
        except Exception:
            return False

        if len(raw_rgb) != AC_VCAM_RGB_BYTES:
            return False

        with self._lock:
            if self._shm is None:
                return False
            # Synchronize SHM write via Named Mutex (5ms timeout, handles WAIT_ABANDONED)
            if self._h_mutex:
                wr = _K32.WaitForSingleObject(self._h_mutex, 5)
                if wr not in (WAIT_OBJECT_0, WAIT_ABANDONED):
                    return False
                try:
                    base_addr = ctypes.addressof(self._shm)
                    rgb_offset = AllConnectVCamShm.rgb_data.offset
                    ctypes.memmove(base_addr + rgb_offset, raw_rgb, AC_VCAM_RGB_BYTES)
                    self._shm.phone_online = 1
                    self._shm.frame_seq = int(self._shm.frame_seq) + 1
                    self._shm.last_frame_ms = _K32.GetTickCount64()
                finally:
                    _K32.ReleaseMutex(self._h_mutex)
                return True

            # Fallback spin-guard if mutex unavailable
            spins = 0
            while self._shm.lock_flag != 0 and spins < 40:
                spins += 1
                time.sleep(0.0005)
            now_m = time.monotonic()
            if self._shm.lock_flag != 0:
                if self._lock_held_since > 0.0 and (now_m - self._lock_held_since) > 0.5:
                    self._shm.lock_flag = 0
                elif self._lock_held_since == 0.0:
                    self._lock_held_since = now_m
            if self._shm.lock_flag == 0:
                self._lock_held_since = now_m
            self._shm.lock_flag = 1
            try:
                base_addr = ctypes.addressof(self._shm)
                rgb_offset = AllConnectVCamShm.rgb_data.offset
                ctypes.memmove(base_addr + rgb_offset, raw_rgb, AC_VCAM_RGB_BYTES)
                self._shm.phone_online = 1
                self._shm.frame_seq = int(self._shm.frame_seq) + 1
                self._shm.last_frame_ms = _K32.GetTickCount64()
            finally:
                self._shm.lock_flag = 0
                self._lock_held_since = 0.0
        return True
