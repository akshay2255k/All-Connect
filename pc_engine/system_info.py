import base64
import ctypes
import io
import os
import sys
from pathlib import Path

import psutil
from PIL import Image, ImageOps

SPI_GETDESKWALLPAPER = 0x0073


class _SYSTEM_POWER_STATUS(ctypes.Structure):
    _fields_ = [
        ("ACLineStatus", ctypes.c_byte),
        ("BatteryFlag", ctypes.c_byte),
        ("BatteryLifePercent", ctypes.c_byte),
        ("SystemStatusFlag", ctypes.c_byte),
        ("BatteryLifeTime", ctypes.c_ulong),
        ("BatteryFullLifeTime", ctypes.c_ulong),
    ]


def get_system_power_form_factor() -> dict:
    """Real Desktop vs Laptop probe via Win32 GetSystemPowerStatus (BatteryFlag != 128)."""
    has_battery = False
    on_ac = True
    if sys.platform == "win32":
        try:
            sps = _SYSTEM_POWER_STATUS()
            if ctypes.windll.kernel32.GetSystemPowerStatus(ctypes.byref(sps)):
                flag = int(sps.BatteryFlag) & 0xFF
                ac = int(sps.ACLineStatus) & 0xFF
                if ac in (0, 1):
                    on_ac = ac == 1
                if flag != 255:
                    has_battery = (flag & 128) == 0
                    return {
                        "has_battery": has_battery,
                        "on_ac": on_ac,
                        "form_factor": "laptop" if has_battery else "desktop",
                    }
        except Exception:
            pass
    try:
        battery = psutil.sensors_battery()
        if battery is not None:
            has_battery = True
            on_ac = bool(battery.power_plugged)
    except Exception:
        pass
    return {
        "has_battery": has_battery,
        "on_ac": on_ac,
        "form_factor": "laptop" if has_battery else "desktop",
    }


def get_laptop_battery_info() -> dict:
    """ ."""
    try:
        battery = psutil.sensors_battery()
    except Exception:
        battery = None
    if battery is None:
        return {"battery_percent": None, "is_charging": False}
    return {
        "battery_percent": round(battery.percent),
        "is_charging": bool(battery.power_plugged),
    }


def _get_original_wallpaper_from_registry() -> Path | None:
    """EXIF ."""
    if sys.platform != "win32":
        return None
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER, r"Control Panel\Desktop"
        ) as key:
            data, _ = winreg.QueryValueEx(key, "TranscodedImageCache")

        if isinstance(data, bytes) and len(data) > 24:
            raw_path = (
                data[24:]
                .decode("utf-16le", errors="ignore")
                .split("\x00", 1)[0]
                .strip()
            )
            if raw_path:
                path = Path(raw_path)
                if path.is_file():
                    return path
    except Exception:
        pass
    return None


def _find_wallpaper_path() -> Path | None:
    """Windows 11- ."""
    candidates: list[Path] = []

    reg_path = _get_original_wallpaper_from_registry()
    if reg_path is not None:
        candidates.append(reg_path)

    if sys.platform == "win32":
        buf = ctypes.create_unicode_buffer(512)
        ok = ctypes.windll.user32.SystemParametersInfoW(
            SPI_GETDESKWALLPAPER, len(buf), buf, 0
        )
        if ok and buf.value:
            candidates.append(Path(buf.value))

        appdata = os.environ.get("APPDATA", "")
        if appdata:
            candidates.append(
                Path(appdata)
                / "Microsoft"
                / "Windows"
                / "Themes"
                / "TranscodedWallpaper"
            )

    for path in candidates:
        if path.is_file():
            return path
    return None


def get_wallpaper_b64(max_size: int = 1280) -> str | None:
    """ EXIF JPEG ."""
    wp_path = _find_wallpaper_path()
    if wp_path is None:
        return None

    try:
        with Image.open(wp_path) as img:
            fixed_img = ImageOps.exif_transpose(img).convert("RGB")
            fixed_img.thumbnail((max_size, max_size), Image.Resampling.LANCZOS)

            buffer = io.BytesIO()
            fixed_img.save(buffer, format="JPEG", quality=82, optimize=True)
            return base64.b64encode(buffer.getvalue()).decode("ascii")
    except Exception:
        return None
