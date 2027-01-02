"""
All Connect Background Adaptive Master AI Engine (100% offline, <1% CPU).
Unites hardware probing, autonomous focus/game/cinema/meeting/coding/night modes,
deep-idle RAM/CPU trimming, exact two-way battery health alerts (zero spam),
Performance controller (AI Auto + Quiet/Balanced/Performance), Smart Digest,
Zero-Trust Public Wi-Fi shield, rolling 100-event AI Decision Timeline, and
10 pure-Python on-device ML modules (adaptive_ml.py).
"""

from __future__ import annotations

from collections import deque
import ctypes
import gc
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import threading
import time
from typing import Any

from adaptive_ml import AdaptiveMlEngine
from app_paths import get_data_dir

ADAPTIVE_PROFILE_FILE = get_data_dir() / "adaptive_profile.json"

PHONE_CHARGE_THRESHOLDS: tuple[int, ...] = (75, 80, 85, 90, 100)
PHONE_DISCHARGE_THRESHOLDS: tuple[int, ...] = (20,)
LAPTOP_CHARGE_THRESHOLDS: tuple[int, ...] = (70, 80, 90, 100)
LAPTOP_DISCHARGE_THRESHOLDS: tuple[int, ...] = (20,)
BATTERY_HYSTERESIS_PCT = 3

VALID_PERF_MODES: tuple[str, ...] = ("quiet", "balanced", "performance")

_OEM_AUDIO_SIGNATURES: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("Acer TrueHarmony", ("trueharmony", "acerartaimmx")),
    ("Acer PurifiedVoice", ("purifiedvoice", "purified voice")),
    ("Dolby Atmos", ("dolby", "dax3", "dolbyatmos", "dolbydax")),
    ("DTS:X Ultra", ("dts", "dtsx", "dtsapo", "dts sound")),
    ("Realtek Audio Console", ("realtek", "rtkaudio", "rtkaud", "ravbg64")),
    ("Dell Waves MaxxAudio", ("waves", "maxxaudio")),
    ("Nahimic", ("nahimic", "a-volute")),
    ("HP Bang & Olufsen", ("bang & olufsen", "b&o", "hpaudio", "hp audio")),
    ("ASUS Sonic Studio", ("sonic studio", "sonicstudio")),
    ("Harman Kardon", ("harman", "kardon")),
    ("Intel SST", ("intcaudiobus", "intel smart sound", "intel sst")),
)


def normalize_oem_brand(manufacturer: str) -> str:
    """Normalizes raw BIOS SystemManufacturer strings to canonical PC brands."""
    low = str(manufacturer or "").strip().lower()
    if not low:
        return "Custom/Other"
    if "hewlett-packard" in low or low == "hp" or low.startswith("hp ") or "hp inc" in low:
        return "HP"
    if "acer" in low:
        return "Acer"
    if "micro-star" in low or low == "msi" or "msi " in low:
        return "MSI"
    if "dell" in low or "alienware" in low:
        return "Dell"
    if "lenovo" in low:
        return "Lenovo"
    if "asus" in low or "asustek" in low or "rog" in low:
        return "ASUS"
    if "microsoft" in low or "surface" in low:
        return "Microsoft"
    if "gigabyte" in low or "aorus" in low:
        return "Gigabyte"
    return "Custom/Other"


class _SYSTEM_POWER_STATUS(ctypes.Structure):
    _fields_ = [
        ("ACLineStatus", ctypes.c_byte),
        ("BatteryFlag", ctypes.c_byte),
        ("BatteryLifePercent", ctypes.c_byte),
        ("SystemStatusFlag", ctypes.c_byte),
        ("BatteryLifeTime", ctypes.c_ulong),
        ("BatteryFullLifeTime", ctypes.c_ulong),
    ]


def _probe_has_battery() -> bool:
    """Detects real battery presence via Win32 GetSystemPowerStatus (BatteryFlag != 128)."""
    if sys.platform == "win32":
        try:
            sps = _SYSTEM_POWER_STATUS()
            if ctypes.windll.kernel32.GetSystemPowerStatus(ctypes.byref(sps)):
                flag = int(sps.BatteryFlag) & 0xFF
                if flag != 255:
                    return (flag & 128) == 0
        except Exception:
            pass
    try:
        import psutil

        return psutil.sensors_battery() is not None
    except Exception:
        return False


def _probe_display_geometry() -> dict[str, int]:
    """Reads primary monitor pixel dimensions and Windows DPI scale percentage safely."""
    screen_w = 1920
    screen_h = 1080
    dpi_pct = 100
    if sys.platform == "win32":
        try:
            user32 = ctypes.windll.user32
            sw = int(user32.GetSystemMetrics(0) or 0)
            sh = int(user32.GetSystemMetrics(1) or 0)
            if sw >= 640 and sh >= 480:
                screen_w, screen_h = sw, sh
            dpi = 96
            if hasattr(user32, "GetDpiForSystem"):
                d = int(user32.GetDpiForSystem() or 0)
                if 72 <= d <= 384:
                    dpi = d
            else:
                gdi32 = ctypes.windll.gdi32
                hdc = user32.GetDC(0)
                if hdc:
                    try:
                        d = int(gdi32.GetDeviceCaps(hdc, 88) or 96)
                        if 72 <= d <= 384:
                            dpi = d
                    finally:
                        user32.ReleaseDC(0, hdc)
            dpi_pct = int(round((dpi / 96.0) * 100.0 / 25.0) * 25)
            dpi_pct = max(100, min(250, dpi_pct))
        except Exception:
            pass
    return {"screen_w": screen_w, "screen_h": screen_h, "dpi_scale_pct": dpi_pct}


def compute_pc_feature_visibility(
    pc: dict[str, Any] | None,
    phone: dict[str, Any] | None = None,
    opt_tier: str = "balanced",
) -> dict[str, Any]:
    """
    Deterministic Universal PC Feature Hide/Unhide map derived from REAL hardware/OEM probes
    and synced phone capabilities. Works identically on laptops, desktops, and tablets.
    """
    pc_d = pc if isinstance(pc, dict) else {}
    ph_d = phone if isinstance(phone, dict) else {}
    ph_vis = ph_d.get("phone_feature_visibility") if isinstance(ph_d.get("phone_feature_visibility"), dict) else {}

    has_battery = bool(pc_d.get("has_battery", True))
    has_pc_bt = bool(pc_d.get("has_pc_bluetooth", True))
    has_pc_wifi = bool(pc_d.get("has_pc_wifi", True))
    ram_mb = int(pc_d.get("ram_mb", 8192) or 8192)
    ram_gb = float(pc_d.get("total_ram_gb") or round(ram_mb / 1024.0, 1))
    has_dgpu = bool(pc_d.get("has_dedicated_gpu", False))
    oem_brand = str(pc_d.get("oem_brand") or normalize_oem_brand(str(pc_d.get("manufacturer", ""))))

    # Phone telephony coordination (defaults visible until a tablet explicitly reports no SIM/telephony)
    phone_has_tel = True
    if ph_d:
        if "calls_and_sms" in ph_vis:
            phone_has_tel = bool(ph_vis["calls_and_sms"])
        elif "has_telephony" in ph_d:
            phone_has_tel = bool(ph_d["has_telephony"])
    phone_bt_ok = bool(ph_d.get("bluetooth_supported", True)) if ph_d else True
    phone_ram_low = str(ph_d.get("performance_tier", "")).lower() == "low"
    phone_mirror_4k_ok = bool(ph_vis.get("mirror_4k_allowed", not phone_ram_low))

    mirror_4k_tier = bool((ram_gb >= 8.0 or has_dgpu) and phone_mirror_4k_ok)
    if ram_gb <= 6.0 and not has_dgpu:
        default_mirror_tier = "720p" if ram_gb <= 4.5 else "1080p"
    elif has_dgpu and ram_gb >= 12.0 and phone_mirror_4k_ok:
        default_mirror_tier = "4k"
    else:
        default_mirror_tier = "1080p"

    heavy_glass_blur = bool((opt_tier != "eco") and (ram_gb > 6.0 or has_dgpu))

    visibility: dict[str, Any] = {
        "laptop_battery_alerts": has_battery,
        "laptop_battery_standby_20": has_battery,
        "smart_power_display_profile": has_battery,
        "bluetooth_features": has_pc_bt,
        "offline_bt_hotspot": has_pc_bt,
        "bt_call_audio": bool(has_pc_bt and phone_bt_ok and phone_has_tel),
        "bt_media_audio": has_pc_bt,
        "walk_away_bt_lock": has_pc_bt,
        "wifi_lan_features": has_pc_wifi,
        "mirror_4k_tier": mirror_4k_tier,
        "default_mirror_tier": default_mirror_tier,
        "heavy_glass_blur": heavy_glass_blur,
        "calls_tab": phone_has_tel,
        "sms_tab": phone_has_tel,
    }

    auto_applied: list[str] = []
    hidden: list[dict[str, str]] = []
    form_label = "Laptop" if has_battery else "Desktop PC"
    if has_dgpu and ram_gb >= 12.0 and opt_tier == "ultra":
        auto_applied.append(f"{oem_brand} RTX/Dedicated GPU {form_label} → 4K Ultra + Glass UI unlocked")
    elif not has_dgpu and ram_gb <= 6.0:
        auto_applied.append(f"{oem_brand} Eco {form_label} ({ram_gb:.0f} GB RAM) → Blur reduced, default mirror {default_mirror_tier.upper()}")
    else:
        auto_applied.append(f"{oem_brand} {form_label} ({ram_gb:.0f} GB RAM) → Balanced {default_mirror_tier.upper()} profile active")

    if not has_battery:
        hidden.append({"key": "laptop_battery_alerts", "label": "Laptop Battery Health Alerts", "reason": "Desktop PC detected (no internal battery)"})
        hidden.append({"key": "laptop_battery_standby_20", "label": "Laptop 20% Battery Auto-Standby", "reason": "Desktop PC detected (no internal battery)"})
        hidden.append({"key": "smart_power_display_profile", "label": "AC/Battery Display Profile", "reason": "Desktop PC always runs on AC power"})
        auto_applied.append("Desktop PC detected → Battery alerts auto-hidden")
    if not has_pc_bt:
        hidden.append({"key": "bluetooth_features", "label": "Bluetooth Audio, Hotspot & Walk-Away Lock", "reason": "No Bluetooth adapter detected on this PC"})
        auto_applied.append("No PC Bluetooth adapter → Bluetooth controls auto-hidden")
    if not phone_has_tel:
        hidden.append({"key": "calls_tab", "label": "Calls & SMS Tabs", "reason": "Connected Android device has no cellular telephony (Wi-Fi tablet)"})
        auto_applied.append("Wi-Fi Android tablet detected → Calls & SMS auto-hidden")
    if not heavy_glass_blur:
        hidden.append({"key": "heavy_glass_blur", "label": "Heavy Glass Backdrop Blur", "reason": f"Auto-disabled on {opt_tier.upper()} / {ram_gb:.0f} GB RAM tier for smooth 60 FPS"})
    if not mirror_4k_tier:
        hidden.append({"key": "mirror_4k_tier", "label": "4K Ultra Mirroring Tier", "reason": "Capped below 4K to protect low-RAM device smoothness"})

    oem_audio = pc_d.get("oem_audio_stacks")
    if isinstance(oem_audio, list) and oem_audio:
        auto_applied.append(f"OEM Audio detected ({', '.join(str(x) for x in oem_audio[:2])}) → Shared-mode safe call routing")

    ph_aggr = str(ph_d.get("oem_killer_aggressiveness") or "").lower()
    ph_mfg = str(ph_d.get("manufacturer") or "").strip()
    if ph_aggr == "high" and ph_mfg:
        auto_applied.append(f"{ph_mfg} aggressive ROM detected → Tuned KeepAlive persistence guard active")

    return {
        "visibility": visibility,
        "auto_applied": auto_applied,
        "hidden_features": hidden,
    }

def compute_call_controls_visibility(
    hfp_status: dict[str, Any] | None = None,
    call_state: str = "idle",
    phone_call_caps: dict[str, Any] | None = None,
    is_fullscreen: bool = False,
) -> dict[str, Any]:
    """
    Deterministic AI Dynamic Call Controls Visibility engine.
    - Automatically hides non-working PC audio routing / Clear Voice DSP controls
      whenever Windows 11 HFP / classic BT HFP is unavailable.
    - Keeps only the working phone-side controls (Mute, Speaker/Loud, End Call)
      during active/outgoing calls (plus Answer/Decline/Quick SMS when ringing).
    - Auto-unhides PC audio routing controls the moment HFP flips to native_hfp_ready.
    - Collapses call popup straight to Ultra Mini-Pill when fullscreen app/game is active.
    """
    hfp = hfp_status if isinstance(hfp_status, dict) else {}
    caps = phone_call_caps if isinstance(phone_call_caps, dict) else {}
    status_code = str(hfp.get("status_code") or "").strip().lower()
    if not status_code:
        if hfp.get("ok") or hfp.get("native_win_hfp_active"):
            status_code = "native_hfp_ready"
        elif int(hfp.get("access_status", -1) if hfp.get("access_status") is not None else -1) == 3:
            status_code = "windows_hfp_restricted"
        elif hfp.get("phone_link_conflict"):
            status_code = "phone_link_conflict"
        else:
            status_code = "phone_audio_only"

    pc_audio_ok = status_code == "native_hfp_ready"
    mute_supported = bool(caps.get("mute_supported", True))
    speaker_supported = bool(caps.get("speaker_supported", True))

    hidden: dict[str, str] = {}
    if not pc_audio_ok:
        reason = str(hfp.get("label") or hfp.get("message") or "PC Hands-Free call audio unavailable")
        hidden["audio_route_toggle"] = reason
        hidden["transfer_to_pc"] = reason
        hidden["clear_voice_dsp"] = reason
    if not mute_supported:
        hidden["mute"] = "Microphone mute not supported by device/OS in background"
    if not speaker_supported:
        hidden["speaker_loud"] = "Speakerphone toggle not supported by device/OS in background"

    return {
        "status_code": status_code,
        "call_state": str(call_state or "idle").strip().lower(),
        "pc_audio_route_available": pc_audio_ok,
        "show_audio_route_toggle": pc_audio_ok,
        "show_transfer_to_pc": pc_audio_ok,
        "show_clear_voice_dsp": pc_audio_ok,
        "show_mute": mute_supported,
        "show_speaker_loud": speaker_supported,
        "show_end_call": True,
        "start_minimized_pill": bool(is_fullscreen),
        "hidden_controls": hidden,
        "mode_label": "full_pc_audio" if pc_audio_ok else "phone_controls_only",
    }


_GAME_PROCESS_HINTS: tuple[str, ...] = (
    "valorant",
    "cs2",
    "csgo",
    "dota2",
    "gta5",
    "gtav",
    "fortnite",
    "cyberpunk",
    "eldenring",
    "rdr2",
    "minecraft",
    "javaw",
    "roblox",
    "apex",
    "overwatch",
    "rocketleague",
    "fc24",
    "fc25",
    "asphalt",
    "pubg",
    "bgmi",
    "genshin",
    "wuthering",
    "forzahorizon",
    "cod",
    "warzone",
    "witcher3",
    "starfield",
    "hogwarts",
    "steamwebhelper",
)
_CINEMA_PROCESS_HINTS: tuple[str, ...] = ("vlc", "mpc-hc", "mpc-be", "mpv", "potplayer", "netflix")
_MEETING_PROCESS_HINTS: tuple[str, ...] = ("zoom", "teams", "ms-teams", "discord", "webex", "slack")
_CODING_PROCESS_HINTS: tuple[str, ...] = (
    "code",
    "cursor",
    "studio64",
    "pycharm",
    "idea64",
    "rider64",
    "clion",
    "webstorm",
    "devenv",
    "notepad++",
    "acrord32",
    "acrobat",
    "sumatrapdf",
    "foxit",
)
_MEETING_TITLE_HINTS: tuple[str, ...] = ("google meet", "zoom meeting", "microsoft teams", "discord", "huddle")
_CINEMA_TITLE_HINTS: tuple[str, ...] = ("youtube", "netflix", "prime video", "hotstar", "jiohotstar", "vlc media player")
_GAME_TITLE_HINTS: tuple[str, ...] = ("steam", "epic games", "riot client", "asphalt", "valorant", "counter-strike", "minecraft")
_SCREEN_SHARE_PROCESS_HINTS: tuple[str, ...] = (
    "obs64",
    "obs32",
    "obs",
    "gamebar",
    "bcastdvr",
    "zoom",
    "teams",
    "ms-teams",
    "discord",
)
_SCREEN_SHARE_TITLE_HINTS: tuple[str, ...] = (
    "is sharing your screen",
    "sharing your screen",
    "you are screen sharing",
    "present now",
    "google meet",
    "obs studio",
    "screen recording",
)
_SMART_URL_RE = re.compile(r"https?://[^\s<>\"']+", re.IGNORECASE)
_DOCUMENT_EXTS: tuple[str, ...] = (".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt", ".csv")


def get_recommended_mirror_profile_for_power(on_ac: bool) -> dict[str, Any]:
    """Smart Power & Display Profile: full 4K on AC, crisp 1080p @ 30fps Eco on Battery."""
    if on_ac:
        return {
            "mode": "ac_ultra",
            "tier": "4k",
            "label": "4K Ultra (2160p)",
            "max_dim": 2160,
            "fps": 40,
            "animations": "full",
        }
    return {
        "mode": "battery_eco",
        "tier": "1080p",
        "label": "1080p @ 30fps Eco",
        "max_dim": 1080,
        "fps": 30,
        "animations": "lightweight",
    }


def detect_screen_share_active(
    *,
    process_names: list[str] | None = None,
    window_titles: list[str] | None = None,
) -> tuple[bool, str]:
    """Detects active screen recording or screen sharing apps (OBS/GameBar/Zoom/Meet/Teams/Discord)."""
    procs: list[str] = []
    titles: list[str] = []
    if process_names is not None or window_titles is not None:
        procs = [str(p or "").lower() for p in (process_names or [])]
        titles = [str(t or "").lower() for t in (window_titles or [])]
    else:
        try:
            import psutil

            for p in psutil.process_iter(["name"]):
                nm = (p.info.get("name") or "").lower()
                if nm:
                    procs.append(nm)
        except Exception:
            pass
        if sys.platform == "win32":
            try:
                user32 = ctypes.windll.user32
                WNDENUMPROC = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)

                def _cb(hwnd: int, _lp: int) -> bool:
                    if user32.IsWindowVisible(hwnd):
                        ln = user32.GetWindowTextLengthW(hwnd)
                        if ln > 0:
                            buf = ctypes.create_unicode_buffer(ln + 1)
                            user32.GetWindowTextW(hwnd, buf, ln + 1)
                            val = (buf.value or "").strip().lower()
                            if val:
                                titles.append(val)
                    return True

                user32.EnumWindows(WNDENUMPROC(_cb), 0)
            except Exception:
                pass

    for t in titles:
        for h in _SCREEN_SHARE_TITLE_HINTS:
            if h in t:
                return True, h.title()
    for p in procs:
        for h in _SCREEN_SHARE_PROCESS_HINTS:
            if h in p:
                return True, p.replace(".exe", "").upper()
    return False, ""


def analyze_smart_link_or_file(text: str = "", file_path: str = "") -> dict[str, Any] | None:
    """Produces a sleek 1-click suggestion for YouTube links, web URLs, or documents."""
    raw_file = (file_path or "").strip()
    if raw_file:
        ext = Path(raw_file).suffix.lower()
        if ext in _DOCUMENT_EXTS:
            return {
                "kind": "document",
                "label": f"Open {Path(raw_file).name}",
                "target": raw_file,
                "ts": int(time.time()),
            }
    raw_text = (text or "").strip()
    if raw_text:
        m = _SMART_URL_RE.search(raw_text)
        if m:
            url = m.group(0).rstrip(".,);]")
            low = url.lower()
            is_yt = any(tok in low for tok in ("youtube.com/watch", "youtu.be/", "youtube.com/shorts", "music.youtube.com"))
            return {
                "kind": "youtube" if is_yt else "url",
                "label": "Open YouTube on Laptop" if is_yt else "Open Link on Laptop",
                "target": url,
                "ts": int(time.time()),
            }
    return None


def is_laptop_media_playing() -> bool:
    """Uses Windows GSMTC to confirm active media playback before AI sends play/pause."""
    if sys.platform != "win32":
        return False
    try:
        import asyncio
        from winrt.windows.media.control import (
            GlobalSystemMediaTransportControlsSessionManager as SessionMgr,
            GlobalSystemMediaTransportControlsSessionPlaybackStatus as PlayStatus,
        )

        async def _probe() -> bool:
            mgr = await SessionMgr.request_async()
            sess = mgr.get_current_session()
            if sess is None:
                return False
            pb = sess.get_playback_info()
            return pb is not None and pb.playback_status == PlayStatus.PLAYING

        loop = asyncio.new_event_loop()
        try:
            return bool(loop.run_until_complete(asyncio.wait_for(_probe(), timeout=1.5)))
        finally:
            loop.close()
    except Exception:
        return False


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


def _probe_pc_gpu() -> dict[str, Any]:
    gpus: list[str] = []
    if sys.platform == "win32":
        import winreg

        base = r"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, base) as root:
                for i in range(16):
                    try:
                        sub_name = winreg.EnumKey(root, i)
                        if not sub_name.isdigit():
                            continue
                        with winreg.OpenKey(root, sub_name) as sub:
                            desc, _ = winreg.QueryValueEx(sub, "DriverDesc")
                            s = str(desc or "").strip()
                            if s and "microsoft basic" not in s.lower():
                                gpus.append(s)
                    except OSError:
                        continue
        except OSError:
            pass
    ded_markers = ("nvidia", "geforce", "rtx", "gtx", "quadro", "radeon rx", "radeon pro", "arc ")
    has_dedicated = any(any(m in g.lower() for m in ded_markers) for g in gpus)
    high_markers = ("rtx", "rx 6", "rx 7", "rx 8", "arc a7", "arc b5")
    if has_dedicated and any(any(m in g.lower() for m in high_markers) for g in gpus):
        gpu_tier = "dedicated_high"
    elif has_dedicated:
        gpu_tier = "dedicated_mid"
    else:
        gpu_tier = "integrated"
    primary_gpu = gpus[0] if gpus else "Integrated Graphics"
    for g in gpus:
        if any(m in g.lower() for m in ded_markers):
            primary_gpu = g
            break
    pg_low = primary_gpu.lower()
    if any(t in pg_low for t in ("nvidia", "geforce", "rtx", "gtx", "quadro")):
        gpu_vendor = "nvidia"
    elif any(t in pg_low for t in ("amd", "radeon", "rx ")):
        gpu_vendor = "amd"
    elif any(t in pg_low for t in ("intel", "uhd", "iris", "arc ")):
        gpu_vendor = "intel"
    else:
        gpu_vendor = "unknown"
    return {
        "gpu_name": primary_gpu,
        "gpu_vendor": gpu_vendor,
        "gpus": gpus,
        "has_dedicated_gpu": has_dedicated,
        "gpu_tier": gpu_tier,
    }


def _get_display_refresh_hz() -> int:
    if sys.platform != "win32":
        return 60
    try:
        class _DEVMODEW(ctypes.Structure):
            _fields_ = [
                ("dmDeviceName", ctypes.c_wchar * 32),
                ("dmSpecVersion", ctypes.c_uint16),
                ("dmDriverVersion", ctypes.c_uint16),
                ("dmSize", ctypes.c_uint16),
                ("dmDriverExtra", ctypes.c_uint16),
                ("dmFields", ctypes.c_uint32),
                ("dmPositionX", ctypes.c_int32),
                ("dmPositionY", ctypes.c_int32),
                ("dmDisplayOrientation", ctypes.c_uint32),
                ("dmDisplayFixedOutput", ctypes.c_uint32),
                ("dmColor", ctypes.c_int16),
                ("dmDuplex", ctypes.c_int16),
                ("dmYResolution", ctypes.c_int16),
                ("dmTTOption", ctypes.c_int16),
                ("dmCollate", ctypes.c_int16),
                ("dmFormName", ctypes.c_wchar * 32),
                ("dmLogPixels", ctypes.c_uint16),
                ("dmBitsPerPel", ctypes.c_uint32),
                ("dmPelsWidth", ctypes.c_uint32),
                ("dmPelsHeight", ctypes.c_uint32),
                ("dmDisplayFlags", ctypes.c_uint32),
                ("dmDisplayFrequency", ctypes.c_uint32),
                ("dmICMMethod", ctypes.c_uint32),
                ("dmICMIntent", ctypes.c_uint32),
                ("dmMediaType", ctypes.c_uint32),
                ("dmDitherType", ctypes.c_uint32),
                ("dmReserved1", ctypes.c_uint32),
                ("dmReserved2", ctypes.c_uint32),
                ("dmPanningWidth", ctypes.c_uint32),
                ("dmPanningHeight", ctypes.c_uint32),
            ]

        dm = _DEVMODEW()
        dm.dmSize = ctypes.sizeof(_DEVMODEW)
        if ctypes.windll.user32.EnumDisplaySettingsW(None, -1, ctypes.byref(dm)):
            hz = int(dm.dmDisplayFrequency or 60)
            return hz if 30 <= hz <= 480 else 60
    except Exception:
        pass
    return 60


def _get_foreground_context() -> dict[str, Any]:
    """Reads active foreground process name, title, and fullscreen status safely."""
    info: dict[str, Any] = {
        "process": "",
        "title": "",
        "fullscreen": False,
    }
    if sys.platform != "win32":
        return info
    try:
        user32 = ctypes.windll.user32
        hwnd = user32.GetForegroundWindow()
        if not hwnd:
            return info
        buf = ctypes.create_unicode_buffer(256)
        user32.GetWindowTextW(hwnd, buf, 256)
        info["title"] = (buf.value or "").strip()

        pid = ctypes.c_ulong(0)
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value:
            try:
                import psutil

                info["process"] = psutil.Process(pid.value).name().lower()
            except Exception:
                pass

        class _RECT(ctypes.Structure):
            _fields_ = [
                ("left", ctypes.c_long),
                ("top", ctypes.c_long),
                ("right", ctypes.c_long),
                ("bottom", ctypes.c_long),
            ]

        rect = _RECT()
        if user32.GetWindowRect(hwnd, ctypes.byref(rect)):
            sw = int(user32.GetSystemMetrics(0))
            sh = int(user32.GetSystemMetrics(1))
            # Ignore desktop/explorer shell covering entire monitor
            proc = info["process"]
            if proc not in ("explorer.exe", "shellexperiencehost.exe", "searchhost.exe", "lockapp.exe"):
                info["fullscreen"] = (
                    (rect.right - rect.left) >= (sw - 4)
                    and (rect.bottom - rect.top) >= (sh - 4)
                )
    except Exception:
        pass
    return info


def _is_public_wifi_network() -> bool:
    """Checks active Windows connection profile NetworkCategory == Public."""
    if sys.platform != "win32":
        return False
    try:
        proc = subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                "(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object {$_.IPv4Connectivity -eq 'Internet'} | Select-Object -First 1 -ExpandProperty NetworkCategory)",
            ],
            capture_output=True,
            text=True,
            timeout=3,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        cat = (proc.stdout or "").strip().lower()
        return cat == "public"
    except Exception:
        return False


def _trim_process_working_set() -> None:
    try:
        gc.collect()
        if sys.platform == "win32":
            from ctypes import wintypes

            psapi = ctypes.windll.psapi
            k32 = ctypes.windll.kernel32
            k32.GetCurrentProcess.argtypes = []
            k32.GetCurrentProcess.restype = wintypes.HANDLE
            psapi.EmptyWorkingSet.argtypes = [wintypes.HANDLE]
            psapi.EmptyWorkingSet.restype = wintypes.BOOL
            psapi.EmptyWorkingSet(k32.GetCurrentProcess())
    except Exception:
        pass


def set_process_eco_qos(low: bool) -> bool:
    """Applies Windows EcoQoS (ProcessPowerThrottling) + priority class safely."""
    if sys.platform != "win32":
        return False
    try:
        from ctypes import wintypes

        class _ProcessPowerThrottlingState(ctypes.Structure):
            _fields_ = [
                ("Version", wintypes.ULONG),
                ("ControlMask", wintypes.ULONG),
                ("StateMask", wintypes.ULONG),
            ]

        k32 = ctypes.windll.kernel32
        k32.GetCurrentProcess.argtypes = []
        k32.GetCurrentProcess.restype = wintypes.HANDLE
        k32.SetProcessInformation.argtypes = [
            wintypes.HANDLE,
            ctypes.c_int,
            ctypes.c_void_p,
            wintypes.DWORD,
        ]
        k32.SetProcessInformation.restype = wintypes.BOOL
        k32.SetPriorityClass.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        k32.SetPriorityClass.restype = wintypes.BOOL

        proc = k32.GetCurrentProcess()
        state = _ProcessPowerThrottlingState()
        state.Version = 1
        state.ControlMask = 0x1
        state.StateMask = 0x1 if low else 0x0
        k32.SetProcessInformation(proc, 4, ctypes.byref(state), ctypes.sizeof(state))
        k32.SetPriorityClass(proc, 0x00004000 if low else 0x00000020)
        return True
    except Exception:
        return False


def detect_foreground_vlc_fullscreen() -> bool:
    """Returns True ONLY when foreground window is non-minimized vlc.exe in TRUE full-screen."""
    if sys.platform != "win32":
        return False
    try:
        from ctypes import wintypes

        class _MonitorInfo(ctypes.Structure):
            _fields_ = [
                ("cbSize", wintypes.DWORD),
                ("rcMonitor", wintypes.RECT),
                ("rcWork", wintypes.RECT),
                ("dwFlags", wintypes.DWORD),
            ]

        u32 = ctypes.windll.user32
        k32 = ctypes.windll.kernel32

        u32.GetForegroundWindow.argtypes = []
        u32.GetForegroundWindow.restype = wintypes.HWND
        u32.IsIconic.argtypes = [wintypes.HWND]
        u32.IsIconic.restype = wintypes.BOOL
        u32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
        u32.GetWindowThreadProcessId.restype = wintypes.DWORD
        u32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        u32.GetWindowRect.restype = wintypes.BOOL
        u32.GetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int]
        u32.GetWindowLongW.restype = wintypes.LONG
        u32.MonitorFromWindow.argtypes = [wintypes.HWND, wintypes.DWORD]
        u32.MonitorFromWindow.restype = wintypes.HMONITOR
        u32.GetMonitorInfoW.argtypes = [wintypes.HMONITOR, ctypes.POINTER(_MonitorInfo)]
        u32.GetMonitorInfoW.restype = wintypes.BOOL

        k32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        k32.OpenProcess.restype = wintypes.HANDLE
        k32.QueryFullProcessImageNameW.argtypes = [
            wintypes.HANDLE,
            wintypes.DWORD,
            wintypes.LPWSTR,
            ctypes.POINTER(wintypes.DWORD),
        ]
        k32.QueryFullProcessImageNameW.restype = wintypes.BOOL
        k32.CloseHandle.argtypes = [wintypes.HANDLE]
        k32.CloseHandle.restype = wintypes.BOOL

        hwnd = u32.GetForegroundWindow()
        if not hwnd or u32.IsIconic(hwnd):
            return False

        pid = wintypes.DWORD(0)
        u32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if not pid.value:
            return False

        hproc = k32.OpenProcess(0x1000, False, pid.value)
        if not hproc:
            return False
        try:
            buf_len = wintypes.DWORD(512)
            buf = ctypes.create_unicode_buffer(512)
            if not k32.QueryFullProcessImageNameW(hproc, 0, buf, ctypes.byref(buf_len)):
                return False
            exe_name = Path(buf.value).name.lower()
            if exe_name != "vlc.exe":
                return False
        finally:
            k32.CloseHandle(hproc)

        rect = wintypes.RECT()
        if not u32.GetWindowRect(hwnd, ctypes.byref(rect)):
            return False
        hmon = u32.MonitorFromWindow(hwnd, 2)
        if not hmon:
            return False
        mi = _MonitorInfo()
        mi.cbSize = ctypes.sizeof(_MonitorInfo)
        if not u32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
            return False

        mon = mi.rcMonitor
        work = mi.rcWork
        covers_monitor = (
            rect.left <= mon.left + 2
            and rect.top <= mon.top + 2
            and rect.right >= mon.right - 2
            and rect.bottom >= mon.bottom - 2
        )
        if not covers_monitor:
            return False

        style = int(u32.GetWindowLongW(hwnd, -16))
        is_borderless = (style & 0x00C00000) == 0
        covers_taskbar = (
            work.left != mon.left
            or work.top != mon.top
            or work.right != mon.right
            or work.bottom != mon.bottom
        )
        return bool(is_borderless or covers_taskbar)
    except Exception:
        return False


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
    oem_brand = normalize_oem_brand(manufacturer)
    has_battery = _probe_has_battery()
    has_bt = _detect_has_pc_bluetooth()
    has_wifi = _detect_has_pc_wifi()
    vlc_path = find_vlc_exe()
    adb_path = find_adb_exe()
    ram_mb = _get_pc_ram_mb()
    total_ram_gb = round(ram_mb / 1024.0, 1) if ram_mb > 0 else 0.0
    cpu_cores = os.cpu_count() or 4
    cpu_physical = cpu_cores
    try:
        import psutil

        cpu_physical = psutil.cpu_count(logical=False) or cpu_cores
    except Exception:
        pass
    gpu_info = _probe_pc_gpu()
    refresh_hz = _get_display_refresh_hz()
    disp = _probe_display_geometry()

    return {
        "os_label": os_label,
        "windows_build": build,
        "is_windows_11": is_win11,
        "manufacturer": manufacturer or "Windows PC",
        "oem_brand": oem_brand,
        "model": model or "",
        "has_battery": has_battery,
        "form_factor": "laptop" if has_battery else "desktop",
        "oem_audio_stacks": oem_audio,
        "has_pc_bluetooth": has_bt,
        "has_pc_wifi": has_wifi,
        "has_vlc": bool(vlc_path),
        "vlc_path": vlc_path,
        "has_adb": bool(adb_path),
        "adb_path": adb_path,
        "ram_mb": ram_mb,
        "total_ram_gb": total_ram_gb,
        "cpu_cores": cpu_cores,
        "cpu_physical": cpu_physical,
        "gpu_name": gpu_info["gpu_name"],
        "gpu_vendor": gpu_info["gpu_vendor"],
        "has_dedicated_gpu": gpu_info["has_dedicated_gpu"],
        "gpu_tier": gpu_info["gpu_tier"],
        "refresh_hz": refresh_hz,
        "screen_w": disp["screen_w"],
        "screen_h": disp["screen_h"],
        "dpi_scale_pct": disp["dpi_scale_pct"],
        "scanned_at": int(time.time()),
    }


class _BatteryThresholdTracker:
    """Fires each threshold strictly once per charge/discharge cycle with hysteresis."""

    def __init__(
        self,
        charge_thresholds: tuple[int, ...],
        discharge_thresholds: tuple[int, ...],
        hysteresis_pct: int = BATTERY_HYSTERESIS_PCT,
    ) -> None:
        self.charge_thresholds = tuple(sorted(charge_thresholds))
        self.discharge_thresholds = tuple(sorted(discharge_thresholds, reverse=True))
        self.hysteresis = max(1, int(hysteresis_pct))
        self._fired_charge: set[int] = set()
        self._fired_discharge: set[int] = set()
        self._last_charging: bool | None = None

    def update(self, percent: int, is_charging: bool) -> list[int]:
        pct = max(0, min(100, int(percent)))
        if pct <= 0:
            return []
        chg = bool(is_charging)
        # Flipping charge state resets the opposite cycle tracker cleanly.
        if self._last_charging is not None and self._last_charging != chg:
            if chg:
                self._fired_discharge.clear()
            else:
                self._fired_charge.clear()
        self._last_charging = chg

        alerts: list[int] = []
        if chg:
            # Hysteresis reset for thresholds dropped below (th - hysteresis)
            self._fired_charge = {th for th in self._fired_charge if pct > (th - self.hysteresis)}
            crossed = [th for th in self.charge_thresholds if pct >= th and th not in self._fired_charge]
            if crossed:
                # Fire the highest newly crossed threshold; mark lower ones done to avoid burst spam.
                for th in crossed:
                    self._fired_charge.add(th)
                alerts.append(crossed[-1])
        else:
            self._fired_discharge = {th for th in self._fired_discharge if pct < (th + self.hysteresis)}
            crossed = [th for th in self.discharge_thresholds if pct <= th and th not in self._fired_discharge]
            if crossed:
                for th in crossed:
                    self._fired_discharge.add(th)
                alerts.append(crossed[-1])
        return alerts


class AdaptiveAiProfiler:
    """Master background AI engine + ML facade + Battery Health + Performance Controller."""

    def __init__(self, profile_path: Path = ADAPTIVE_PROFILE_FILE) -> None:
        self.profile_path = profile_path
        ml_path = profile_path.parent / "adaptive_ml_state.json"
        self.ml = AdaptiveMlEngine(state_path=ml_path)
        self._lock = threading.RLock()
        self._pc_profile: dict[str, Any] = {}
        self._phone_caps: dict[str, Any] = {}
        self._runtime_metrics: dict[str, Any] = {
            "cpu_percent": 0.0,
            "ram_percent": 0.0,
            "battery_percent": 100,
            "on_ac": True,
            "workload": "normal",
        }
        self._combined: dict[str, Any] = {}
        self._bg_scanning = False
        self._last_metrics_ts = 0.0
        self._last_wifi_probe_ts = 0.0
        self._last_deep_idle_trim_ts = 0.0
        self._priority_lowered = False

        # Performance controller state
        self._performance_auto: bool = True
        self._manual_performance_mode: str = "balanced"
        self._effective_performance_mode: str = "balanced"

        # Toggleable AI options
        self._options: dict[str, bool] = {
            "auto_game_mode": True,
            "smart_battery_alerts": True,
            "otp_auto_clear_60s": True,
            "smart_file_auto_sort": False,
            "public_wifi_shield": True,
            "walk_away_privacy": False,
            "digest_mode": True,
            # 5 Phase 2B Smart Laptop AI modules
            "smart_power_display_profile": True,
            "screen_share_privacy_shield": True,
            "smart_link_action_assistant": True,
            "media_auto_handoff": True,
            "storage_cache_auto_cleaner": True,
            "call_ai_clear_voice": True,
            "vlc_fullscreen_hibernate": True,
            "laptop_battery_standby_20": True,
        }
        self._missed_call_reminders: list[dict[str, Any]] = []

        # Live context flags
        self._game_mode_active: bool = False
        self._game_name: str = ""
        self._cinema_mode_active: bool = False
        self._vlc_fullscreen_hibernate: bool = False
        self._vlc_fs_candidate_since: float | None = None
        self._vlc_cinema_exempt: bool = False
        self._laptop_battery_standby: bool = False
        self._laptop_low_batt_streak: int = 0
        self._laptop_low_batt_since: float | None = None
        self._phone_game_mode_suspended: bool = False
        self._phone_game_package: str = ""
        self._meeting_mode_active: bool = False
        self._coding_focus_active: bool = False
        self._night_profile_active: bool = False
        self._deep_idle_active: bool = False
        self._public_wifi_active: bool = False
        self._walk_away_privacy_active: bool = False
        self._screen_share_active: bool = False
        self._screen_share_app: str = ""
        self._last_power_on_ac: bool | None = None
        self._power_display_profile: dict[str, Any] = get_recommended_mirror_profile_for_power(True)
        self._last_link_suggestion: dict[str, Any] | None = None
        self._media_paused_by_ai: bool = False
        self._last_cleanup_ts: float = 0.0
        self._last_cleanup_freed_mb: float = 0.0
        self._last_cleanup_files_removed: int = 0
        self._last_screen_share_probe_ts: float = 0.0
        self._phone_battery_pct: int = 0
        self._phone_is_charging: bool = False
        self._phone_temp_c: float = 0.0
        self._phone_ai_state: dict[str, Any] = {}
        self._active_app_label: str = ""

        # Missed-while-away digest queue
        self._digest_queue: list[dict[str, str]] = []
        self._was_quiet_session: bool = False

        # Two-way battery health trackers
        self._phone_batt_tracker = _BatteryThresholdTracker(
            PHONE_CHARGE_THRESHOLDS, PHONE_DISCHARGE_THRESHOLDS
        )
        self._laptop_batt_tracker = _BatteryThresholdTracker(
            LAPTOP_CHARGE_THRESHOLDS, LAPTOP_DISCHARGE_THRESHOLDS
        )

        # Rolling 100-entry AI decision timeline
        self._timeline: deque[dict[str, Any]] = deque(maxlen=100)

        self._load_cached()
        if not self._pc_profile:
            self._start_bg_scan()

    # ------------------------------------------------------------------
    # Timeline & Logging
    # ------------------------------------------------------------------
    def log_decision(self, category: str, message: str, detail: str = "") -> dict[str, Any]:
        now = time.time()
        entry = {
            "ts": int(now),
            "time_label": time.strftime("%H:%M", time.localtime(now)),
            "category": str(category or "ai"),
            "message": str(message or "").strip(),
            "detail": str(detail or "").strip(),
        }
        with self._lock:
            # Avoid spamming identical consecutive message within 10s
            if (
                self._timeline
                and self._timeline[0]["message"] == entry["message"]
                and (entry["ts"] - int(self._timeline[0]["ts"])) < 10
            ):
                return dict(self._timeline[0])
            self._timeline.appendleft(entry)
        return entry

    def get_timeline(self) -> list[dict[str, Any]]:
        with self._lock:
            return [dict(e) for e in self._timeline]

    def clear_timeline(self) -> None:
        with self._lock:
            self._timeline.clear()

    # ------------------------------------------------------------------
    # Performance Controller & Options
    # ------------------------------------------------------------------
    def set_performance_mode(
        self,
        *,
        auto: bool | None = None,
        mode: str | None = None,
    ) -> dict[str, Any]:
        with self._lock:
            if auto is not None:
                self._performance_auto = bool(auto)
            if mode is not None:
                clean = str(mode).strip().lower()
                if clean in VALID_PERF_MODES:
                    self._manual_performance_mode = clean
                    if auto is None:
                        self._performance_auto = False
            self._rebuild_locked()
            self.log_decision(
                "performance",
                (
                    f"Performance set to AI Auto ({self._effective_performance_mode.upper()})"
                    if self._performance_auto
                    else f"Performance set to Manual {self._manual_performance_mode.upper()}"
                ),
            )
            return self.get_performance_state()

    def get_performance_state(self) -> dict[str, Any]:
        with self._lock:
            return {
                "auto": self._performance_auto,
                "manual_mode": self._manual_performance_mode,
                "effective_mode": self._effective_performance_mode,
                "game_mode_active": self._game_mode_active,
            }

    def set_option(self, option: str, enabled: bool) -> tuple[bool, dict[str, bool]]:
        key = str(option or "").strip()
        with self._lock:
            if key not in self._options:
                return False, dict(self._options)
            self._options[key] = bool(enabled)
            self._rebuild_locked()
            self.log_decision("settings", f"AI option '{key}' turned {'ON' if enabled else 'OFF'}")
            return True, dict(self._options)

    def get_options(self) -> dict[str, bool]:
        with self._lock:
            return dict(self._options)

    # ------------------------------------------------------------------
    # Context Modes & Digest Queue
    # ------------------------------------------------------------------
    @property
    def game_mode_active(self) -> bool:
        with self._lock:
            return self._game_mode_active

    @property
    def vlc_fullscreen_hibernate(self) -> bool:
        with self._lock:
            return self._vlc_fullscreen_hibernate

    @property
    def laptop_battery_standby(self) -> bool:
        with self._lock:
            return self._laptop_battery_standby

    @property
    def phone_game_mode_suspended(self) -> bool:
        with self._lock:
            return self._phone_game_mode_suspended

    def set_phone_game_mode_suspended(self, active: bool, package: str = "") -> None:
        with self._lock:
            prev = self._phone_game_mode_suspended
            self._phone_game_mode_suspended = bool(active)
            self._phone_game_package = str(package or "").strip()[:80] if active else ""
            if bool(active) != prev:
                self.log_decision(
                    "game_mode",
                    f"Phone Gaming — Paused ({self._phone_game_package or 'Game'})"
                    if active
                    else "Phone exited game — Resuming sync",
                )

    def evaluate_vlc_fullscreen_hibernate(
        self,
        *,
        is_vlc_fullscreen: bool | None = None,
        vlc_cinema_attached: bool = False,
        now_mono: float | None = None,
    ) -> tuple[bool, bool]:
        """Returns (changed, active). Debounces entry 1.5s; exits immediately."""
        now = time.monotonic() if now_mono is None else float(now_mono)
        raw_fs = (
            detect_foreground_vlc_fullscreen()
            if is_vlc_fullscreen is None
            else bool(is_vlc_fullscreen)
        )
        with self._lock:
            self._vlc_cinema_exempt = bool(vlc_cinema_attached)
            enabled = self._options.get("vlc_fullscreen_hibernate", True)
            prev = self._vlc_fullscreen_hibernate
            if not enabled or not raw_fs:
                self._vlc_fs_candidate_since = None
                if prev:
                    self._vlc_fullscreen_hibernate = False
                    self._apply_process_priority(low=False)
                    self.log_decision(
                        "vlc_hibernate",
                        "VLC exited full-screen → Full All Connect activity restored",
                    )
                    return True, False
                return False, False

            if prev:
                return False, True
            if self._vlc_fs_candidate_since is None:
                self._vlc_fs_candidate_since = now
                return False, False
            if (now - self._vlc_fs_candidate_since) >= 1.5:
                self._vlc_fullscreen_hibernate = True
                self._apply_process_priority(low=True)
                self.log_decision(
                    "vlc_hibernate",
                    "VLC Full-Screen Peak Hibernation active"
                    + (" (4K Cinema stream exempted)" if vlc_cinema_attached else ""),
                )
                return True, True
            return False, False

    def evaluate_laptop_battery_standby(
        self,
        *,
        has_battery: bool,
        battery_percent: int | None,
        is_charging: bool,
        now_mono: float | None = None,
    ) -> tuple[str, int]:
        """
        Strict 20% enter / 21% resume hysteresis.
        Returns ('enter' | 'exit' | 'none', pct).
        Desktop PCs without battery NEVER enter standby.
        """
        if not has_battery or battery_percent is None:
            return "none", 0
        try:
            pct = int(battery_percent)
        except (TypeError, ValueError):
            return "none", 0
        if not (1 <= pct <= 100):
            return "none", 0

        now = time.monotonic() if now_mono is None else float(now_mono)
        with self._lock:
            enabled = self._options.get("laptop_battery_standby_20", True)
            if not enabled:
                self._laptop_low_batt_streak = 0
                self._laptop_low_batt_since = None
                if self._laptop_battery_standby:
                    self._laptop_battery_standby = False
                    self._apply_process_priority(low=False)
                    self.log_decision("battery", "Laptop 20% Battery Standby disabled → Resumed")
                    return "exit", pct
                return "none", pct

            if self._laptop_battery_standby:
                if pct >= 21:
                    self._laptop_battery_standby = False
                    self._laptop_low_batt_streak = 0
                    self._laptop_low_batt_since = None
                    self._apply_process_priority(low=False)
                    self.log_decision(
                        "battery",
                        f"Laptop battery reached {pct}% → Auto-resumed all services",
                    )
                    return "exit", pct
                return "none", pct

            if not is_charging and pct <= 20:
                self._laptop_low_batt_streak += 1
                if self._laptop_low_batt_since is None:
                    self._laptop_low_batt_since = now
                if self._laptop_low_batt_streak >= 2 or (now - self._laptop_low_batt_since) >= 5.0:
                    self._laptop_battery_standby = True
                    self._apply_process_priority(low=True)
                    self.log_decision(
                        "battery",
                        f"Laptop battery hit {pct}% → Entered Battery Standby (auto-resumes at 21%)",
                    )
                    return "enter", pct
            else:
                self._laptop_low_batt_streak = 0
                self._laptop_low_batt_since = None
            return "none", pct

    @property
    def public_wifi_shield_active(self) -> bool:
        with self._lock:
            return self._options.get("public_wifi_shield", True) and self._public_wifi_active

    def should_suppress_popup(self, *, is_call: bool = False, is_otp: bool = False) -> tuple[bool, str]:
        """Always lets Calls pass; masks private popups & OTPs during Screen-Share Privacy Shield."""
        if is_call:
            return False, ""
        with self._lock:
            if self._vlc_fullscreen_hibernate:
                return True, "VLC Full-Screen Peak Hibernation"
            if self._screen_share_active and self._options.get("screen_share_privacy_shield", True):
                return True, f"Screen-Share Privacy Shield ({self._screen_share_app or 'Sharing'})"
            if self._game_mode_active and self._options.get("auto_game_mode", True):
                return True, f"Auto Game Mode ({self._game_name or 'Game'})"
            if self._cinema_mode_active:
                return True, "Smart Cinema Focus"
            if self._meeting_mode_active:
                return True, "Meeting Focus"
            if self._coding_focus_active and not is_otp:
                return True, "Coding / Study Focus"
            return False, ""

    # ------------------------------------------------------------------
    # Phase 2B: 5 Smart Laptop AI Modules
    # ------------------------------------------------------------------
    def update_phone_ai_state(self, state: dict[str, Any]) -> None:
        if not isinstance(state, dict):
            return
        with self._lock:
            self._phone_ai_state = dict(state)

    def get_power_display_profile(self) -> dict[str, Any]:
        with self._lock:
            return dict(self._power_display_profile)

    def apply_power_state_check(self, on_ac: bool) -> dict[str, Any] | None:
        """Returns new mirror profile dict when AC<->Battery switches while enabled."""
        with self._lock:
            prev = self._last_power_on_ac
            self._last_power_on_ac = bool(on_ac)
            prof = get_recommended_mirror_profile_for_power(bool(on_ac))
            self._power_display_profile = prof
            if not self._options.get("smart_power_display_profile", True):
                return None
            if prev is None or prev != bool(on_ac):
                self.log_decision(
                    "power",
                    f"Smart Power ({'AC' if on_ac else 'Battery'}) → {prof['label']} ({prof['animations']} UI)",
                )
                return dict(prof)
            return None

    def set_screen_share_state(self, active: bool, app_label: str = "") -> None:
        with self._lock:
            prev = self._screen_share_active
            self._screen_share_active = bool(active)
            self._screen_share_app = (app_label or "").strip()[:48] if active else ""
            if bool(active) != prev:
                self.log_decision(
                    "privacy",
                    f"Screen-Share Privacy Shield ON ({self._screen_share_app or 'Active'}) → private popups masked"
                    if active
                    else "Screen-Share Privacy Shield OFF → popups restored",
                )

    def register_smart_suggestion(self, *, text: str = "", file_path: str = "") -> dict[str, Any] | None:
        with self._lock:
            if not self._options.get("smart_link_action_assistant", True):
                return None
        suggestion = analyze_smart_link_or_file(text=text, file_path=file_path)
        if suggestion is not None:
            with self._lock:
                self._last_link_suggestion = suggestion
                self.log_decision("assistant", f"Smart Action ready: {suggestion['label']}")
        return suggestion

    def on_phone_call_state_changed(
        self,
        state: str,
        *,
        media_is_playing: bool | None = None,
    ) -> str:
        """
        Media Auto-Handoff:
        - Returns 'pause' when a call rings/starts and media is confirmed actively playing.
        - Returns 'resume' when call ends ONLY if AI was the one that paused it.
        """
        st = str(state or "").strip().lower()
        with self._lock:
            if not self._options.get("media_auto_handoff", True):
                return "none"
            if st in ("ringing", "active"):
                if self._media_paused_by_ai:
                    return "none"
                playing = is_laptop_media_playing() if media_is_playing is None else bool(media_is_playing)
                if playing:
                    self._media_paused_by_ai = True
                    self.log_decision("media", "Media Auto-Handoff → Paused laptop media for phone call")
                    return "pause"
                return "none"
            if st in ("idle", "ended"):
                if self._media_paused_by_ai:
                    self._media_paused_by_ai = False
                    self.log_decision("media", "Media Auto-Handoff → Resumed laptop media after call ended")
                    return "resume"
            return "none"

    def rank_contextual_quick_replies(
        self,
        *,
        is_fullscreen: bool = False,
        frequent_caller: bool = False,
    ) -> list[str]:
        """Ranks contextual quick-reply SMS chips heuristically for the current situation."""
        with self._lock:
            chips: list[tuple[int, str]] = []
            if is_fullscreen or self._game_mode_active:
                chips.append((100, "Busy right now, I'll call you back soon!"))
                chips.append((85, "In a game right now, I'll call you back shortly!"))
            if self._meeting_mode_active or self._screen_share_active:
                chips.append((98, "In a meeting right now, I'll call you back soon."))
            if self._coding_focus_active:
                chips.append((88, "Busy working on my laptop right now — will call back soon!"))
            if frequent_caller:
                chips.append((92, "Hey! Busy right now, calling you right back."))
            if self._cinema_mode_active:
                chips.append((80, "Busy right now, can I call you back in a bit?"))
            chips.append((70, "Can't talk right now. I'll call you back shortly!"))
            chips.append((60, "On my way / will text you in a minute."))
            chips.append((50, "Please send a message if it's urgent."))
            chips.sort(key=lambda item: item[0], reverse=True)
            deduped: list[str] = []
            for _, text in chips:
                if text not in deduped:
                    deduped.append(text)
            return deduped[:4]

    def get_contextual_quick_reply(
        self,
        *,
        is_fullscreen: bool = False,
        frequent_caller: bool = False,
    ) -> str:
        """Context-aware 1-click SMS decline reply based on current AI focus mode."""
        ranked = self.rank_contextual_quick_replies(
            is_fullscreen=is_fullscreen,
            frequent_caller=frequent_caller,
        )
        return ranked[0] if ranked else "Can't talk right now. I'll call you back shortly!"

    def queue_missed_call_reminder(self, name: str, number: str) -> None:
        with self._lock:
            self._missed_call_reminders.append(
                {
                    "name": str(name or "").strip() or str(number or "Caller"),
                    "number": str(number or "").strip(),
                    "ts": int(time.time()),
                }
            )
            if len(self._missed_call_reminders) > 20:
                del self._missed_call_reminders[:-20]
            self.log_decision("calls", f"Missed-call reminder queued for {name or number}")

    def pop_ready_missed_calls(self) -> list[dict[str, Any]]:
        with self._lock:
            in_quiet = self._game_mode_active or self._meeting_mode_active or self._screen_share_active
            if in_quiet or not self._missed_call_reminders:
                return []
            out = list(self._missed_call_reminders)
            self._missed_call_reminders.clear()
            return out

    def run_storage_cache_cleanup(
        self,
        *,
        cache_dirs: list[Path] | None = None,
        max_age_days: float = 7.0,
        dry_run: bool = False,
        force: bool = False,
    ) -> dict[str, Any]:
        """Silently cleans stale cache files older than max_age_days (NEVER touches Downloads/settings)."""
        now = time.time()
        with self._lock:
            if not force and not self._options.get("storage_cache_auto_cleaner", True):
                return {"skipped": True, "reason": "disabled", "files_removed": 0, "freed_mb": 0.0}
            if not force and (now - self._last_cleanup_ts) < (7 * 86400):
                return {"skipped": True, "reason": "cooldown", "files_removed": 0, "freed_mb": 0.0}

        cutoff = now - (max(0.0, float(max_age_days)) * 86400.0)
        targets = cache_dirs if cache_dirs is not None else [
            self.profile_path.parent / "app_icon_cache",
            self.profile_path.parent / "mirror_cache",
        ]
        removed = 0
        freed_bytes = 0
        for d in targets:
            try:
                p = Path(d)
                if not p.is_dir():
                    continue
                for child in list(p.iterdir()):
                    if not child.is_file():
                        continue
                    # Extra safety: never touch JSON config/pairing files even if passed by mistake
                    if child.suffix.lower() in (".json", ".key", ".pem", ".jks"):
                        continue
                    st = child.stat()
                    if st.st_mtime < cutoff:
                        freed_bytes += st.st_size
                        removed += 1
                        if not dry_run:
                            child.unlink(missing_ok=True)
            except Exception:
                continue

        # Also clean rotated *.old / *.log.1 / *.tmp inside data dir when using default targets
        if cache_dirs is None:
            try:
                for child in list(self.profile_path.parent.iterdir()):
                    if not child.is_file():
                        continue
                    nm = child.name.lower()
                    if nm.endswith((".log.1", ".old", ".tmp")) and child.stat().st_mtime < cutoff:
                        freed_bytes += child.stat().st_size
                        removed += 1
                        if not dry_run:
                            child.unlink(missing_ok=True)
            except Exception:
                pass

        freed_mb = round(freed_bytes / (1024.0 * 1024.0), 3)
        if not dry_run:
            with self._lock:
                self._last_cleanup_ts = now
                self._last_cleanup_freed_mb = freed_mb
                self._last_cleanup_files_removed = removed
            if removed > 0:
                self.log_decision("storage", f"Cache Auto-Cleaner freed {freed_mb:.2f} MB ({removed} stale files)")
        return {"skipped": False, "dry_run": dry_run, "files_removed": removed, "freed_bytes": freed_bytes, "freed_mb": freed_mb}

    def queue_digest_notification(self, app_name: str, title: str, text: str) -> None:
        with self._lock:
            if not self._options.get("digest_mode", True):
                return
            self._digest_queue.append(
                {
                    "app": str(app_name or "Phone")[:60],
                    "title": str(title or "")[:120],
                    "text": str(text or "")[:200],
                    "ts": str(int(time.time())),
                }
            )
            if len(self._digest_queue) > 40:
                del self._digest_queue[:-40]

    def pop_ready_digest(self) -> dict[str, Any] | None:
        with self._lock:
            in_quiet = self._game_mode_active or self._cinema_mode_active or self._meeting_mode_active
            if in_quiet or not self._digest_queue:
                return None
            items = list(self._digest_queue)
            self._digest_queue.clear()
            apps: dict[str, int] = {}
            for it in items:
                a = it.get("app") or "Phone"
                apps[a] = apps.get(a, 0) + 1
            parts = [f"{a} ({c})" for a, c in sorted(apps.items(), key=lambda x: -x[1])[:4]]
            summary = f"{len(items)} missed notification(s): " + ", ".join(parts)
            self.log_decision("digest", f"Smart Digest delivered ({len(items)} queued)")
            return {"count": len(items), "summary": summary, "items": items}

    def set_foreground_context_override(
        self,
        *,
        process: str = "",
        title: str = "",
        fullscreen: bool = False,
        idle_sec: float = 0.0,
        hour: int | None = None,
    ) -> dict[str, Any]:
        """Deterministic hook (used by tests & live watcher) to evaluate focus modes."""
        proc_low = (process or "").lower()
        title_low = (title or "").lower()
        hr = int(hour if hour is not None else time.localtime().tm_hour)

        is_game = bool(
            self._options.get("auto_game_mode", True)
            and fullscreen
            and (
                any(h in proc_low for h in _GAME_PROCESS_HINTS)
                or any(h in title_low for h in _GAME_TITLE_HINTS)
            )
        )
        is_cinema = bool(
            (not is_game)
            and fullscreen
            and (
                any(h in proc_low for h in _CINEMA_PROCESS_HINTS)
                or any(h in title_low for h in _CINEMA_TITLE_HINTS)
            )
        )
        is_meeting = bool(
            (not is_game)
            and (
                any(h in proc_low for h in _MEETING_PROCESS_HINTS)
                or any(h in title_low for h in _MEETING_TITLE_HINTS)
            )
        )
        is_coding = bool(
            (not is_game)
            and (not is_cinema)
            and (not is_meeting)
            and any(h in proc_low for h in _CODING_PROCESS_HINTS)
        )
        is_night = (hr >= 23) or (hr < 6) or (hr == 6 and time.localtime().tm_min <= 30)
        is_deep_idle = float(idle_sec) >= 300.0

        with self._lock:
            prev_game = self._game_mode_active
            prev_idle = self._deep_idle_active
            self._game_mode_active = is_game
            self._game_name = (title or process).strip()[:48] if is_game else ""
            self._cinema_mode_active = is_cinema
            self._meeting_mode_active = is_meeting
            self._coding_focus_active = is_coding
            self._night_profile_active = is_night
            self._deep_idle_active = is_deep_idle
            self._active_app_label = (title or process).strip()[:48]

            if is_game and not prev_game:
                self._apply_process_priority(low=True)
                self.log_decision(
                    "game_mode",
                    f"Auto Game Mode active ({self._game_name or 'Game'}) → Companion Panel blocked",
                )
            elif prev_game and not is_game:
                self._apply_process_priority(low=False)
                self.log_decision("game_mode", "Auto Game Mode exited → Normal priority restored")

            if is_deep_idle and not prev_idle:
                now_m = time.monotonic()
                if (now_m - self._last_deep_idle_trim_ts) >= 60.0:
                    self._last_deep_idle_trim_ts = now_m
                    _trim_process_working_set()
                    self.log_decision("idle", "Deep-Idle mode active → RAM working set trimmed")
            elif prev_idle and not is_deep_idle:
                self.log_decision("idle", "Woke from Deep-Idle (<200ms response)")

            self._was_quiet_session = is_game or is_cinema or is_meeting
            if self._pc_profile:
                self._rebuild_locked()
            return self.get_context_state()

    def _apply_process_priority(self, *, low: bool) -> None:
        if sys.platform != "win32":
            return
        if low == self._priority_lowered:
            return
        try:
            set_process_eco_qos(low)
            self._priority_lowered = low
        except Exception:
            pass

    def get_context_state(self) -> dict[str, Any]:
        with self._lock:
            return {
                "game_mode_active": self._game_mode_active,
                "game_name": self._game_name,
                "cinema_mode_active": self._cinema_mode_active,
                "vlc_fullscreen_hibernate": self._vlc_fullscreen_hibernate,
                "vlc_cinema_exempt": self._vlc_cinema_exempt,
                "laptop_battery_standby": self._laptop_battery_standby,
                "phone_game_mode_suspended": self._phone_game_mode_suspended,
                "phone_game_package": self._phone_game_package,
                "meeting_mode_active": self._meeting_mode_active,
                "coding_focus_active": self._coding_focus_active,
                "night_profile_active": self._night_profile_active,
                "deep_idle_active": self._deep_idle_active,
                "public_wifi_active": self._public_wifi_active,
                "walk_away_privacy_active": self._walk_away_privacy_active,
                "screen_share_active": self._screen_share_active,
                "screen_share_app": self._screen_share_app,
                "power_display_profile": dict(self._power_display_profile),
                "last_link_suggestion": dict(self._last_link_suggestion) if self._last_link_suggestion else None,
                "media_paused_by_ai": self._media_paused_by_ai,
                "last_cleanup_freed_mb": self._last_cleanup_freed_mb,
                "last_cleanup_files_removed": self._last_cleanup_files_removed,
                "phone_ai": dict(self._phone_ai_state),
                "active_app": self._active_app_label,
                "digest_queued_count": len(self._digest_queue),
            }

    def set_walk_away_privacy(self, active: bool) -> None:
        with self._lock:
            enabled = self._options.get("walk_away_privacy", False)
            next_val = bool(active and enabled)
            if next_val != self._walk_away_privacy_active:
                self._walk_away_privacy_active = next_val
                self.log_decision(
                    "privacy",
                    "Walk-away privacy mask ON" if next_val else "Walk-away privacy mask cleared",
                )

    def recommend_mirror_policy(
        self,
        network_profile: str = "lan",
        content_type: str = "active",
    ) -> dict[str, Any]:
        arm = self.ml.mirror_bandit.select_arm(network_profile)
        with self._lock:
            mode = self._effective_performance_mode
        if content_type == "static":
            return {
                "arm_id": "static_low_power",
                "max_width": min(arm["max_width"], 1280),
                "fps": 12 if mode == "quiet" else 18,
                "bitrate_mbps": 2,
                "quality": 70,
            }
        if mode == "quiet":
            return {
                **arm,
                "fps": min(arm["fps"], 30),
                "bitrate_mbps": min(arm["bitrate_mbps"], 6),
            }
        return arm

    def record_watchdog_event(self, component: str, status: str, action_taken: str = "") -> None:
        self.log_decision(
            "watchdog",
            f"Watchdog [{component}]: {status}",
            detail=action_taken,
        )

    # ------------------------------------------------------------------
    # Two-Way Smart Battery Health Alerts (Exact Thresholds, Zero Spam)
    # ------------------------------------------------------------------
    def evaluate_phone_battery(
        self,
        percent: int,
        is_charging: bool,
        *,
        temp_c: float | None = None,
        phone_name: str = "Phone",
    ) -> list[dict[str, Any]]:
        pct = max(0, min(100, int(percent)))
        if pct <= 0:
            return []
        with self._lock:
            self._phone_battery_pct = pct
            self._phone_is_charging = bool(is_charging)
            if temp_c is not None and float(temp_c) > 0:
                self._phone_temp_c = float(temp_c)
            self.ml.battery_eta.observe("phone", pct, is_charging, temp_c=temp_c)
            self.ml.save()
            if not self._options.get("smart_battery_alerts", True):
                return []
            thresholds = self._phone_batt_tracker.update(pct, is_charging)
        alerts: list[dict[str, Any]] = []
        for th in thresholds:
            if is_charging:
                if th >= 100:
                    title = f"{phone_name} Fully Charged (100%)"
                    body = "Phone battery reached 100% — unplug charger to protect battery health."
                else:
                    title = f"{phone_name} Reached {th}%"
                    body = f"Phone reached {th}% — unplug to protect battery health."
            else:
                title = f"{phone_name} Battery Low ({pct}%)"
                body = f"Phone battery low ({pct}%) — consider charging."
            self.log_decision("battery", f"Phone reached {pct}% ({'charging' if is_charging else 'discharging'}) → Alert {th}%")
            alerts.append({"device": "phone", "threshold": th, "percent": pct, "is_charging": bool(is_charging), "title": title, "body": body})
        return alerts

    def evaluate_laptop_battery(
        self,
        percent: int,
        is_charging: bool,
        *,
        pc_name: str = "Laptop",
    ) -> list[dict[str, Any]]:
        pct = max(0, min(100, int(percent)))
        if pct <= 0:
            return []
        with self._lock:
            self.ml.battery_eta.observe("laptop", pct, is_charging)
            self.ml.save()
            if not self._options.get("smart_battery_alerts", True):
                return []
            thresholds = self._laptop_batt_tracker.update(pct, is_charging)
        alerts: list[dict[str, Any]] = []
        for th in thresholds:
            if is_charging:
                if th >= 100:
                    title = f"{pc_name} Fully Charged (100%)"
                    body = "Laptop fully charged (100%) — unplug charger to protect battery health."
                else:
                    title = f"{pc_name} Reached {th}%"
                    body = f"Laptop reached {th}% — unplug to protect battery health."
            else:
                title = f"{pc_name} Battery Low ({pct}%)"
                body = f"Laptop battery low ({pct}%) — plug in charger."
            self.log_decision("battery", f"Laptop reached {pct}% ({'charging' if is_charging else 'discharging'}) → Alert {th}%")
            alerts.append({"device": "laptop", "threshold": th, "percent": pct, "is_charging": bool(is_charging), "title": title, "body": body})
        return alerts

    # ------------------------------------------------------------------
    # Hardware Scan & Caching (Backward Compatible)
    # ------------------------------------------------------------------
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
                    perf = data.get("performance")
                    if isinstance(perf, dict):
                        self._performance_auto = perf.get("auto", True) is not False
                        mm = str(perf.get("manual_mode", "balanced")).lower()
                        if mm in VALID_PERF_MODES:
                            self._manual_performance_mode = mm
                    opts = data.get("options")
                    if isinstance(opts, dict):
                        for k in list(self._options.keys()):
                            if k in opts:
                                self._options[k] = bool(opts[k])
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

    def update_runtime_metrics(
        self,
        workload: str = "normal",
        self_healing: list[str] | None = None,
        *,
        idle_sec: float | None = None,
    ) -> dict[str, Any]:
        now = time.monotonic()
        if (now - self._last_metrics_ts) < 9.5 and self._combined.get("optimization_plan"):
            return dict(self._combined)
        self._last_metrics_ts = now
        cpu_pct = 0.0
        ram_pct = 0.0
        bat_pct = 100
        on_ac = True
        try:
            import psutil

            cpu_pct = float(psutil.cpu_percent(interval=None))
            ram_pct = float(psutil.virtual_memory().percent)
            bat = psutil.sensors_battery()
            if bat is not None:
                bat_pct = int(round(bat.percent))
                on_ac = bool(bat.power_plugged)
        except Exception:
            pass

        fg = _get_foreground_context()
        if idle_sec is not None:
            idle_val = float(idle_sec)
        else:
            try:
                from controls import get_idle_seconds

                idle_val = float(get_idle_seconds())
            except Exception:
                idle_val = 0.0
        self.set_foreground_context_override(
            process=fg["process"],
            title=fg["title"],
            fullscreen=bool(fg["fullscreen"]),
            idle_sec=idle_val,
        )

        # Thermal slope check using phone temp or synthetic CPU temp proxy
        temp_in = self._phone_temp_c if self._phone_temp_c > 0 else (34.0 + cpu_pct * 0.25)
        self.ml.thermal_slope.observe(temp_in, cpu_percent=cpu_pct)

        # Check public Wi-Fi profile sparingly (every 45s)
        if (now - self._last_wifi_probe_ts) >= 45.0:
            self._last_wifi_probe_ts = now
            try:
                is_pub = _is_public_wifi_network()
                with self._lock:
                    if is_pub != self._public_wifi_active:
                        self._public_wifi_active = is_pub
                        self.log_decision(
                            "security",
                            "Public Wi-Fi Shield active → Restricted broadcast & strict crypto"
                            if is_pub
                            else "Trusted/Private network detected → Normal LAN discovery",
                        )
            except Exception:
                pass

        # Check screen-share/recording privacy shield sparingly (every 20s)
        if (now - self._last_screen_share_probe_ts) >= 20.0:
            self._last_screen_share_probe_ts = now
            try:
                ss_active, ss_app = detect_screen_share_active()
                self.set_screen_share_state(ss_active, ss_app)
            except Exception:
                pass

        # Smart Power & Display Profile (AC 4K <-> Battery 1080p@30fps Eco)
        self.apply_power_state_check(on_ac)

        # Weekly Storage & Cache Auto-Cleaner (self-gated by 7-day cooldown)
        try:
            if idle_val >= 120.0:
                self.run_storage_cache_cleanup(dry_run=False, force=False)
        except Exception:
            pass

        with self._lock:
            self._runtime_metrics = {
                "cpu_percent": round(cpu_pct, 1),
                "ram_percent": round(ram_pct, 1),
                "battery_percent": bat_pct,
                "on_ac": on_ac,
                "workload": workload or ("gaming_fullscreen" if self._game_mode_active else "normal"),
            }
            if self_healing is not None:
                self._runtime_metrics["self_healing"] = list(self_healing)
            if self._pc_profile:
                self._rebuild_locked()
            return dict(self._combined)

    def get_profile(self) -> dict[str, Any]:
        with self._lock:
            if not self._pc_profile:
                self._start_bg_scan()
            return dict(self._combined)

    def get_details(self) -> dict[str, Any]:
        """Full live AI telemetry, Performance state, Context, ML summary & 100-event timeline."""
        with self._lock:
            return {
                "profile": dict(self._combined),
                "pc_feature_visibility": dict(self._combined.get("pc_feature_visibility") or {}),
                "auto_applied_optimizations": list(self._combined.get("auto_applied_optimizations") or []),
                "hidden_features": list(self._combined.get("hidden_features") or []),
                "performance": self.get_performance_state(),
                "options": dict(self._options),
                "context": self.get_context_state(),
                "ml": self.ml.summary(),
                "timeline": self.get_timeline(),
            }

    def get_pc_feature_visibility(self) -> dict[str, Any]:
        with self._lock:
            vis = self._combined.get("pc_feature_visibility")
            if isinstance(vis, dict) and vis:
                return dict(vis)
            return dict(compute_pc_feature_visibility(self._pc_profile, self._phone_caps, "balanced")["visibility"])

    def get_sync_summary(self) -> dict[str, Any]:
        """Compact summary pushed to Mobile in welcome/auth_ok/heartbeat_ack."""
        with self._lock:
            vis = self._combined.get("pc_feature_visibility") or {}
            return {
                "auto": self._performance_auto,
                "manual_mode": self._manual_performance_mode,
                "effective_mode": self._effective_performance_mode,
                "game_mode_active": self._game_mode_active,
                "cinema_mode_active": self._cinema_mode_active,
                "vlc_fullscreen_hibernate": self._vlc_fullscreen_hibernate,
                "laptop_battery_standby": self._laptop_battery_standby,
                "phone_game_mode_suspended": self._phone_game_mode_suspended,
                "meeting_mode_active": self._meeting_mode_active,
                "phone_eta_to_80_min": self.ml.battery_eta.predict("phone").get("phone_eta_to_80_min"),
                "laptop_eta_to_80_min": self.ml.battery_eta.predict("laptop").get("laptop_eta_to_80_min"),
                "drop_risk_score": self.ml.network_drop.summary().get("drop_risk_score", 0.0),
                "pc_has_battery": bool(self._pc_profile.get("has_battery", True)),
                "pc_has_bluetooth": bool(self._pc_profile.get("has_pc_bluetooth", True)),
                "pc_tier": str((self._combined.get("optimization_plan") or {}).get("tier", "balanced")),
                "pc_mirror_4k_tier": bool(vis.get("mirror_4k_tier", True)),
            }

    def _compute_effective_perf_mode_locked(self) -> str:
        if not self._performance_auto:
            return self._manual_performance_mode
        rt = self._runtime_metrics
        bat_pct = int(rt.get("battery_percent", 100) or 100)
        on_ac = bool(rt.get("on_ac", True))
        cpu_pct = float(rt.get("cpu_percent", 0.0) or 0.0)
        ram_pct = float(rt.get("ram_percent", 0.0) or 0.0)
        thermal_trim = bool(self.ml.thermal_slope.summary().get("trim_recommended", False))

        if (
            self._deep_idle_active
            or self._night_profile_active
            or ((not on_ac) and bat_pct < 25)
            or (0 < self._phone_battery_pct < 20 and not self._phone_is_charging)
            or thermal_trim
            or self._game_mode_active
        ):
            return "quiet"
        if on_ac and cpu_pct < 60.0 and ram_pct < 82.0 and not self._game_mode_active:
            return "performance"
        return "balanced"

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
        pc_ram = int(pc.get("ram_mb", 8192) or 8192)
        has_dgpu = bool(pc.get("has_dedicated_gpu", False))
        rt = self._runtime_metrics
        cpu_pct = float(rt.get("cpu_percent", 0.0) or 0.0)
        ram_pct = float(rt.get("ram_percent", 0.0) or 0.0)
        bat_pct = int(rt.get("battery_percent", 100) or 100)
        on_ac = bool(rt.get("on_ac", True))
        workload = str(rt.get("workload", "normal") or "normal")

        self._effective_performance_mode = self._compute_effective_perf_mode_locked()
        eff = self._effective_performance_mode

        low_battery = (not on_ac) and bat_pct < 25
        high_load = cpu_pct > 80.0 or ram_pct > 90.0 or self._game_mode_active or workload == "gaming_fullscreen"
        low_spec = not has_dgpu and pc_ram <= 8192

        if eff == "quiet" or low_battery or high_load or low_spec:
            opt_tier = "eco"
        elif eff == "performance" and has_dgpu and pc_ram >= 12288:
            opt_tier = "ultra"
        else:
            opt_tier = "balanced"

        compat = compute_pc_feature_visibility(pc, phone, opt_tier)
        pc_vis = compat["visibility"]
        ui_blur_enabled = bool(pc_vis["heavy_glass_blur"]) and (not low_battery) and (cpu_pct <= 80.0)
        pc_vis["heavy_glass_blur"] = ui_blur_enabled
        poll_interval_ms = 4000 if (eff == "quiet" or self._deep_idle_active) else (
            1500 if eff == "performance" else 2200
        )
        if opt_tier == "ultra":
            mirror_prof = {"max_width": 1920, "quality": 86, "fps_cap": 60}
            audio_backend = "directml_gpu" if (has_dgpu and pc_ram >= 12288) else "cpu_avx2"
        elif opt_tier == "balanced":
            mirror_prof = {"max_width": 1280, "quality": 76, "fps_cap": 45}
            audio_backend = "cpu_avx2"
        else:
            mirror_prof = {"max_width": 800, "quality": 58, "fps_cap": 30}
            audio_backend = "light_dsp"

        healing_notes = list(rt.get("self_healing", []))
        health_score = 100
        if cpu_pct > 85.0:
            health_score -= 15
        if ram_pct > 88.0:
            health_score -= 10
        if low_battery:
            health_score -= 10
        if healing_notes:
            health_score -= min(25, len(healing_notes) * 8)
        health_score = max(40, min(100, health_score))

        active_opts: list[str] = [f"Tier: {opt_tier.title()}"]
        if not ui_blur_enabled:
            active_opts.append("Glass Blur Auto-Reduced")
        if poll_interval_ms >= 3500:
            active_opts.append(f"Eco Poll {poll_interval_ms / 1000:.1f}s")
        if self._game_mode_active:
            active_opts.append("Auto Game Mode")
        if self._cinema_mode_active:
            active_opts.append("Cinema Focus")
        if self._meeting_mode_active:
            active_opts.append("Meeting Focus")
        if self._coding_focus_active:
            active_opts.append("Coding Focus")
        if self._night_profile_active:
            active_opts.append("Night Profile")
        if self._deep_idle_active:
            active_opts.append("Deep Idle Trim")
        if self.public_wifi_shield_active:
            active_opts.append("Public Wi-Fi Shield")
        if phone.get("thermal_status") in ("moderate", "severe") or self._phone_temp_c >= 41.0:
            active_opts.append("Phone Thermal Throttle")

        optimization_plan = {
            "tier": opt_tier,
            "ui_blur_enabled": ui_blur_enabled,
            "poll_interval_ms": poll_interval_ms,
            "pc_mirror_profile": mirror_prof,
            "audio_ai_backend": audio_backend,
            "health_score": health_score,
            "self_healing": healing_notes,
            "active_optimizations": active_opts,
            "cpu_percent": cpu_pct,
            "ram_percent": ram_pct,
        }

        new_combined = {
            "pc": pc,
            "phone": phone,
            "availability": availability,
            "pc_feature_visibility": pc_vis,
            "auto_applied_optimizations": compat["auto_applied"],
            "hidden_features": compat["hidden_features"],
            "auto_enabled_count": auto_enabled,
            "fallbacks": fallbacks,
            "optimization_plan": optimization_plan,
            "performance": {
                "auto": self._performance_auto,
                "manual_mode": self._manual_performance_mode,
                "effective_mode": self._effective_performance_mode,
            },
            "options": dict(self._options),
            "context": {
                "game_mode_active": self._game_mode_active,
                "game_name": self._game_name,
                "cinema_mode_active": self._cinema_mode_active,
                "meeting_mode_active": self._meeting_mode_active,
                "coding_focus_active": self._coding_focus_active,
                "night_profile_active": self._night_profile_active,
                "deep_idle_active": self._deep_idle_active,
                "public_wifi_active": self._public_wifi_active,
                "walk_away_privacy_active": self._walk_away_privacy_active,
                "screen_share_active": self._screen_share_active,
                "screen_share_app": self._screen_share_app,
                "power_display_profile": dict(self._power_display_profile),
                "media_paused_by_ai": self._media_paused_by_ai,
                "last_cleanup_freed_mb": self._last_cleanup_freed_mb,
                "phone_ai": dict(self._phone_ai_state),
            },
            "ml_summary": self.ml.summary(),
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
