"""
All Connect Adaptive AI Auto-Configurator (100% offline, <1% CPU).
Automatically probes Windows PC hardware, OS build, OEM audio stacks,
Bluetooth/Wi-Fi/VLC/ADB availability, and combines them with the paired
Android device's capabilities to auto-tune streaming & hide/fallback
unsupported features cleanly.
"""

from __future__ import annotations

import ctypes
import json
import os
from pathlib import Path
import platform
import shutil
import sys
import threading
import time
from typing import Any

from app_paths import get_data_dir

ADAPTIVE_PROFILE_FILE = get_data_dir() / "adaptive_profile.json"

_OEM_AUDIO_SIGNATURES: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("Acer TrueHarmony", ("trueharmony", "acerartaimmx")),
    ("Dolby Atmos", ("dolby", "dax3", "dolbyatmos", "dolbydax")),
    ("DTS:X Ultra", ("dts", "dtsx", "dtsapo")),
    ("Realtek Audio Console", ("realtek", "rtkaudio", "rtkaud", "ravbg64")),
    ("Dell Waves MaxxAudio", ("waves", "maxxaudio")),
    ("Nahimic", ("nahimic", "a-volute")),
    ("HP Bang & Olufsen", ("bang & olufsen", "b&o", "hpaudio")),
    ("ASUS Sonic Studio", ("sonic studio", "sonicstudio")),
    ("Harman Kardon", ("harman", "kardon")),
)


class _MEMORYSTATUSEX(ctypes.Structure):
    _fields_ = [
        ("dwLength", ctypes.c_ulong),
        ("dwMemoryLoad", ctypes.c_ulong),
        ("ullTotalPhys", ctypes.c_ulonglong),
        ("ullAvailPhys", ctypes.c_ulonglong),
        ("ullTotalPageFile", ctypes.c_ulonglong),
        ("ullAvailPageFile", ctypes.c_ulonglong),
        ("ullTotalVirtual", ctypes.c_ulonglong),
        ("ullAvailVirtual", ctypes.c_ulonglong),
        ("sullAvailExtendedVirtual", ctypes.c_ulonglong),
    ]


def _get_pc_ram_mb() -> int:
    try:
        ms = _MEMORYSTATUSEX()
        ms.dwLength = ctypes.sizeof(_MEMORYSTATUSEX)
        if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(ms)):
            return int(ms.ullTotalPhys // (1024 * 1024))
    except Exception:
        pass
    return 0


def _read_reg_str(root: Any, subkey: str, value_name: str) -> str:
    if sys.platform != "win32":
        return ""
    try:
        import winreg

        with winreg.OpenKey(root, subkey) as k:
            val, _ = winreg.QueryValueEx(k, value_name)
            return str(val or "").strip()
    except Exception:
        return ""


def _detect_oem_audio_stacks(manufacturer: str = "") -> list[str]:
    if sys.platform != "win32":
        return []
    found: list[str] = []
    haystacks: list[str] = []
    try:
        import winreg

        for reg_path in (
            r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
            r"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
        ):
            try:
                with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, reg_path) as root_k:
                    i = 0
                    while True:
                        try:
                            sub = winreg.EnumKey(root_k, i)
                            i += 1
                            with winreg.OpenKey(root_k, sub) as sk:
                                try:
                                    dn, _ = winreg.QueryValueEx(sk, "DisplayName")
                                    if dn:
                                        haystacks.append(str(dn).lower())
                                except OSError:
                                    pass
                        except OSError:
                            break
            except OSError:
                pass

        try:
            with winreg.OpenKey(
                winreg.HKEY_LOCAL_MACHINE,
                r"SYSTEM\CurrentControlSet\Services",
            ) as svc_k:
                i = 0
                while True:
                    try:
                        sn = winreg.EnumKey(svc_k, i)
                        i += 1
                        low = sn.lower()
                        if any(
                            tok in low
                            for tok in (
                                "dolby",
                                "dts",
                                "realtek",
                                "rtk",
                                "nahimic",
                                "waves",
                                "harman",
                                "acer",
                            )
                        ):
                            haystacks.append(low)
                    except OSError:
                        break
        except OSError:
            pass
    except Exception:
        pass

    joined = " | ".join(haystacks)
    for label, tokens in _OEM_AUDIO_SIGNATURES:
        if any(tok in joined for tok in tokens):
            found.append(label)
    return found


def _detect_has_pc_bluetooth() -> bool:
    if sys.platform != "win32":
        return False
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE,
            r"SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\LocalServices",
        ):
            return True
    except OSError:
        pass
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE,
            r"SYSTEM\CurrentControlSet\Services\BthEnum",
        ):
            return True
    except OSError:
        return False


def _detect_has_pc_wifi() -> bool:
    if sys.platform != "win32":
        return False
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE,
            r"SYSTEM\CurrentControlSet\Services\WlanSvc",
        ) as k:
            val, _ = winreg.QueryValueEx(k, "Start")
            return int(val) != 4
    except Exception:
        return True


def find_vlc_exe() -> str:
    for p in (
        r"C:\Program Files\VideoLAN\VLC\vlc.exe",
        r"C:\Program Files (x86)\VideoLAN\VLC\vlc.exe",
    ):
        if Path(p).is_file():
            return p
    found = shutil.which("vlc")
    return found or ""


def find_adb_exe() -> str:
    found = shutil.which("adb")
    if found:
        return found
    local_app = os.environ.get("LOCALAPPDATA", "")
    if local_app:
        cand = Path(local_app) / "Android" / "Sdk" / "platform-tools" / "adb.exe"
        if cand.is_file():
            return str(cand)
    return ""


def scan_pc_profile() -> dict[str, Any]:
    win_ver = sys.getwindowsversion() if hasattr(sys, "getwindowsversion") else None
    build = int(getattr(win_ver, "build", 0) or 0)
    is_win11 = build >= 22000
    os_label = (
        f"Windows 11 (Build {build})"
        if is_win11
        else (f"Windows 10 (Build {build})" if build > 0 else platform.platform())
    )

    manufacturer = ""
    model = ""
    if sys.platform == "win32":
        import winreg

        manufacturer = _read_reg_str(
            winreg.HKEY_LOCAL_MACHINE,
            r"HARDWARE\DESCRIPTION\System\BIOS",
            "SystemManufacturer",
        )
        model = _read_reg_str(
            winreg.HKEY_LOCAL_MACHINE,
            r"HARDWARE\DESCRIPTION\System\BIOS",
            "SystemProductName",
        )

    oem_audio = _detect_oem_audio_stacks(manufacturer)
    has_bt = _detect_has_pc_bluetooth()
    has_wifi = _detect_has_pc_wifi()
    vlc_path = find_vlc_exe()
    adb_path = find_adb_exe()
    ram_mb = _get_pc_ram_mb()
    cpu_cores = os.cpu_count() or 4

    return {
        "os_label": os_label,
        "windows_build": build,
        "is_windows_11": is_win11,
        "manufacturer": manufacturer or "Windows PC",
        "model": model or "",
        "oem_audio_stacks": oem_audio,
        "has_pc_bluetooth": has_bt,
        "has_pc_wifi": has_wifi,
        "has_vlc": bool(vlc_path),
        "vlc_path": vlc_path,
        "has_adb": bool(adb_path),
        "adb_path": adb_path,
        "ram_mb": ram_mb,
        "cpu_cores": cpu_cores,
        "scanned_at": int(time.time()),
    }


class AdaptiveAiProfiler:
    def __init__(self, profile_path: Path = ADAPTIVE_PROFILE_FILE) -> None:
        self.profile_path = profile_path
        self._lock = threading.Lock()
        self._pc_profile: dict[str, Any] = {}
        self._phone_caps: dict[str, Any] = {}
        self._combined: dict[str, Any] = {}
        self._bg_scanning = False
        self._load_cached()
        if not self._pc_profile:
            self._start_bg_scan()

    def _start_bg_scan(self) -> None:
        if self._bg_scanning:
            return
        self._bg_scanning = True

        def _worker() -> None:
            try:
                pc = scan_pc_profile()
                with self._lock:
                    self._pc_profile = pc
                    self._rebuild_locked()
            except Exception:
                pass
            finally:
                self._bg_scanning = False

        threading.Thread(target=_worker, daemon=True, name="AdaptiveAiScan").start()

    def _load_cached(self) -> None:
        try:
            if self.profile_path.is_file():
                data = json.loads(self.profile_path.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    self._combined = data
                    if isinstance(data.get("pc"), dict):
                        self._pc_profile = data["pc"]
                    if isinstance(data.get("phone"), dict):
                        self._phone_caps = data["phone"]
        except Exception:
            pass

    def rescan_pc(self) -> dict[str, Any]:
        pc = scan_pc_profile()
        with self._lock:
            self._pc_profile = pc
            self._rebuild_locked()
            return dict(self._combined)

    def update_phone_capabilities(self, caps: dict[str, Any]) -> dict[str, Any]:
        if not isinstance(caps, dict):
            return self.get_profile()
        with self._lock:
            self._phone_caps = dict(caps)
            if not self._pc_profile:
                self._start_bg_scan()
                return dict(self._combined)
            self._rebuild_locked()
            return dict(self._combined)

    def get_profile(self) -> dict[str, Any]:
        with self._lock:
            if not self._pc_profile:
                self._start_bg_scan()
            return dict(self._combined)

    def _rebuild_locked(self) -> None:
        pc = self._pc_profile
        phone = self._phone_caps

        has_pc_bt = bool(pc.get("has_pc_bluetooth", True))
        has_vlc = bool(pc.get("has_vlc", False))
        is_win11 = bool(pc.get("is_windows_11", True))
        mms_ok = bool(phone.get("mms_supported", False))
        has_gyro = bool(phone.get("has_gyroscope", True)) or bool(
            phone.get("has_rotation_vector", True)
        )
        ram_tier = str(phone.get("performance_tier", "mid") or "mid")

        availability = {
            "win11_share_sheet": is_win11,
            "bt_call_audio": has_pc_bt and bool(phone.get("bluetooth_supported", True)),
            "proximity_lock": has_pc_bt,
            "vlc_cinema": has_vlc,
            "mms_attach": mms_ok,
            "gyro_air_laser": has_gyro,
            "virtual_display_multi_app": bool(pc.get("has_adb", False))
            and int(phone.get("sdk_int", 0) or 0) >= 30,
        }

        fallbacks: list[str] = []
        if not is_win11:
            fallbacks.append("Windows 10 detected: using classic Send-to-Phone menu")
        if not has_pc_bt:
            fallbacks.append("No PC Bluetooth radio: BT Call Audio hidden")
        if phone and not has_gyro:
            fallbacks.append("No Gyroscope sensor: Air-Laser defaults to Touch Pointer")
        if ram_tier == "low":
            fallbacks.append("<=4 GB Phone RAM: lightweight stream profile active")
        if not availability["virtual_display_multi_app"]:
            fallbacks.append("Multi-App uses zero-setup Pop-Out App Window")

        def _semantic_strip(obj: dict[str, Any]) -> dict[str, Any]:
            if not isinstance(obj, dict):
                return {}
            out = dict(obj)
            out.pop("updated_at", None)
            if isinstance(out.get("pc"), dict):
                pc_copy = dict(out["pc"])
                pc_copy.pop("scanned_at", None)
                out["pc"] = pc_copy
            return out

        auto_enabled = sum(1 for v in availability.values() if v)
        new_combined = {
            "pc": pc,
            "phone": phone,
            "availability": availability,
            "auto_enabled_count": auto_enabled,
            "fallbacks": fallbacks,
            "updated_at": int(time.time()),
        }
        changed = _semantic_strip(new_combined) != _semantic_strip(self._combined)
        self._combined = new_combined
        if changed or not self.profile_path.is_file():
            try:
                self.profile_path.write_text(
                    json.dumps(self._combined, indent=2, ensure_ascii=False),
                    encoding="utf-8",
                )
            except OSError:
                pass
