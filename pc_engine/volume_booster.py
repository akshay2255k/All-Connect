"""Windows 11 Native System-Wide Self Volume Booster (100%..400%) with AI Clarity Ultra DSP.

ZERO third-party apps — powered by our own signed AllConnectAudioAPO.dll
controlled in <1ms via shared memory (Global\\AllConnectAudioBoostMem).
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
import json
import math
from pathlib import Path
import struct
import sys
from typing import Any

from app_paths import get_data_dir, get_programdata_dir

PACK_ID = "volume_booster"
APO_CLSID = "{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}"
SHM_NAME = r"Global\AllConnectAudioBoostMem"
SHM_MAGIC = 0x41434150
SHM_VERSION = 2
SHM_FMT = "<IIIIIIIIQII"
SHM_SIZE = struct.calcsize(SHM_FMT)  # 48 bytes

_FILE_MAP_READ_WRITE = 0x0006
_PAGE_READWRITE = 0x04
_INVALID_HANDLE = wintypes.HANDLE(-1)

_MEMORY_STATE: dict[str, Any] = {
    "boost_percent": 100,
    "ai_clarity": True,
    "engine_setup_done": False,
}

_SHM_HANDLE: Any = None
_SHM_VIEW: Any = None


def _pack_dir() -> Path:
    return get_data_dir() / "additional_packs" / PACK_ID


def _state_file() -> Path:
    return _pack_dir() / "booster_state.json"


def _installed_dll_path() -> Path:
    return get_programdata_dir() / "audio_apo" / "AllConnectAudioAPO.dll"


def _pack_dll_path() -> Path:
    return _pack_dir() / "AllConnectAudioAPO.dll"


def is_pack_installed() -> bool:
    pdir = _pack_dir()
    return (
        pdir.is_dir()
        and (pdir / "pack_manifest.json").is_file()
        and _pack_dll_path().is_file()
    )


def percent_to_db(percent: int) -> float:
    clamped = max(100, min(400, int(percent)))
    if clamped <= 100:
        return 0.0
    return round(20.0 * math.log10(clamped / 100.0), 2)


def is_engine_registered() -> bool:
    if sys.platform != "win32":
        return False
    if not _installed_dll_path().is_file():
        return False
    try:
        import winreg

        key_path = rf"CLSID\{APO_CLSID}\InprocServer32"
        with winreg.OpenKey(winreg.HKEY_CLASSES_ROOT, key_path, 0, winreg.KEY_READ):
            return True
    except OSError:
        return False


def _ensure_shm() -> tuple[Any, Any]:
    global _SHM_HANDLE, _SHM_VIEW
    if sys.platform != "win32":
        return None, None
    if _SHM_VIEW:
        return _SHM_HANDLE, _SHM_VIEW

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    adv = ctypes.WinDLL("advapi32", use_last_error=True)

    k32.OpenFileMappingW.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.LPCWSTR]
    k32.OpenFileMappingW.restype = wintypes.HANDLE
    k32.MapViewOfFile.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_size_t,
    ]
    k32.MapViewOfFile.restype = ctypes.c_void_p

    h_map = k32.OpenFileMappingW(_FILE_MAP_READ_WRITE, False, SHM_NAME)
    if not h_map:
        class _SECURITY_ATTRIBUTES(ctypes.Structure):
            _fields_ = [
                ("nLength", wintypes.DWORD),
                ("lpSecurityDescriptor", ctypes.c_void_p),
                ("bInheritHandle", wintypes.BOOL),
            ]

        p_sd = ctypes.c_void_p()
        sddl = "D:(A;;GA;;;SY)(A;;GA;;;LS)(A;;GA;;;NS)(A;;GA;;;BA)(A;;GA;;;AU)(A;;GA;;;AC)S:(ML;;NW;;;LW)"
        adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [
            wintypes.LPCWSTR,
            wintypes.DWORD,
            ctypes.POINTER(ctypes.c_void_p),
            ctypes.POINTER(wintypes.ULONG),
        ]
        adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.restype = wintypes.BOOL
        ok_sd = adv.ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl, 1, ctypes.byref(p_sd), None
        )
        sa = _SECURITY_ATTRIBUTES(
            ctypes.sizeof(_SECURITY_ATTRIBUTES),
            p_sd if ok_sd else None,
            False,
        )
        k32.CreateFileMappingW.argtypes = [
            wintypes.HANDLE,
            ctypes.POINTER(_SECURITY_ATTRIBUTES),
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.LPCWSTR,
        ]
        k32.CreateFileMappingW.restype = wintypes.HANDLE
        h_map = k32.CreateFileMappingW(
            _INVALID_HANDLE,
            ctypes.byref(sa) if ok_sd else None,
            _PAGE_READWRITE,
            0,
            SHM_SIZE,
            SHM_NAME,
        )
        if ok_sd and p_sd:
            k32.LocalFree.argtypes = [ctypes.c_void_p]
            k32.LocalFree(p_sd)

    if not h_map:
        return None, None

    p_view = k32.MapViewOfFile(h_map, _FILE_MAP_READ_WRITE, 0, 0, SHM_SIZE)
    if not p_view:
        k32.CloseHandle.argtypes = [wintypes.HANDLE]
        k32.CloseHandle(h_map)
        return None, None

    _SHM_HANDLE = h_map
    _SHM_VIEW = p_view
    # Initialize header only if blank
    try:
        magic = struct.unpack_from("<I", ctypes.string_at(p_view, 4), 0)[0]
        if magic != SHM_MAGIC:
            ctypes.memmove(
                p_view,
                struct.pack(SHM_FMT, SHM_MAGIC, SHM_VERSION, 1, 0, 100, 1, 0, 0, 0, 0, 0),
                SHM_SIZE,
            )
    except Exception:
        pass
    return _SHM_HANDLE, _SHM_VIEW


def _read_shm_telemetry() -> dict[str, int]:
    _, view = _ensure_shm()
    if not view:
        return {"sample_rate": 0, "channels": 0, "processed_frames": 0, "active_instances": 0, "seq": 0}
    try:
        raw = ctypes.string_at(view, SHM_SIZE)
        magic, _ver, seq, _en, _bp, _cl, sr, ch, frames, inst, _res = struct.unpack(SHM_FMT, raw)
        if magic != SHM_MAGIC:
            return {"sample_rate": 0, "channels": 0, "processed_frames": 0, "active_instances": 0, "seq": 0}
        return {
            "sample_rate": int(sr),
            "channels": int(ch),
            "processed_frames": int(frames),
            "active_instances": int(inst),
            "seq": int(seq),
        }
    except Exception:
        return {"sample_rate": 0, "channels": 0, "processed_frames": 0, "active_instances": 0, "seq": 0}


def _write_shm_control(enabled: bool, boost_percent: int, ai_clarity: bool) -> bool:
    _, view = _ensure_shm()
    if not view:
        return False
    try:
        cur = _read_shm_telemetry()
        next_seq = (cur["seq"] + 1) & 0xFFFFFFFF
        clamped = max(100, min(400, int(boost_percent)))
        # Write magic+ver+seq+enabled+boost_percent+ai_clarity ONLY (preserve telemetry!)
        ctypes.memmove(
            view,
            struct.pack(
                "<IIIIII",
                SHM_MAGIC,
                SHM_VERSION,
                next_seq,
                1 if (enabled and clamped > 100) else 0,
                clamped,
                1 if ai_clarity else 0,
            ),
            24,
        )
        return True
    except Exception:
        return False


def _load_persisted_state() -> tuple[int, bool, bool]:
    sf = _state_file()
    if sf.is_file():
        try:
            data = json.loads(sf.read_text(encoding="utf-8"))
            pct = max(100, min(400, int(data.get("boost_percent", 100))))
            clarity = bool(data.get("ai_clarity", True))
            done = bool(data.get("engine_setup_done", False))
            _MEMORY_STATE["boost_percent"] = pct
            _MEMORY_STATE["ai_clarity"] = clarity
            _MEMORY_STATE["engine_setup_done"] = done
            return pct, clarity, done
        except Exception:
            pass
    return (
        int(_MEMORY_STATE["boost_percent"]),
        bool(_MEMORY_STATE["ai_clarity"]),
        bool(_MEMORY_STATE.get("engine_setup_done", False)),
    )


def _save_persisted_state(
    percent: int,
    ai_clarity: bool,
    engine_setup_done: bool | None = None,
) -> None:
    if engine_setup_done is None:
        _, _, engine_setup_done = _load_persisted_state()
    _MEMORY_STATE["boost_percent"] = percent
    _MEMORY_STATE["ai_clarity"] = ai_clarity
    _MEMORY_STATE["engine_setup_done"] = bool(engine_setup_done)
    pdir = _pack_dir()
    if pdir.is_dir():
        _state_file().write_text(
            json.dumps(
                {
                    "boost_percent": percent,
                    "ai_clarity": ai_clarity,
                    "engine_setup_done": bool(engine_setup_done),
                },
                indent=2,
            ),
            encoding="utf-8",
        )


def get_state() -> dict[str, Any]:
    installed = is_pack_installed()
    pct, clarity, done = _load_persisted_state() if installed else (100, True, False)
    engine_ok = is_engine_registered()
    shm_ok = bool(_ensure_shm()[1]) if sys.platform == "win32" else False
    engine_ready = engine_ok and shm_ok
    if engine_ready and installed and not done:
        _save_persisted_state(pct, clarity, engine_setup_done=True)
        done = True

    telemetry = _read_shm_telemetry() if engine_ready else {
        "sample_rate": 0,
        "channels": 0,
        "processed_frames": 0,
        "active_instances": 0,
    }
    active = bool(engine_ready and installed and pct > 100)

    if not installed:
        status_label = "Not installed"
    elif not engine_ok:
        status_label = "Native Audio Engine setup needed (Admin)"
    elif pct <= 100:
        status_label = "Standby (100% standard)"
    elif active:
        status_label = (
            f"Boosting {pct}% (+{percent_to_db(pct):.1f} dB)"
            f"{' • AI Clarity Ultra' if clarity else ''}"
        )
    else:
        status_label = "Ready — move slider to boost"

    return {
        "installed": installed,
        "engine": "AllConnectAudioAPO.dll",
        "boost_percent": pct,
        "gain_db": percent_to_db(pct),
        "ai_clarity": clarity,
        "engine_ready": engine_ready,
        "apo_installed": engine_ok,
        "apo_writable": engine_ready,
        "apo_ready": engine_ready,
        "engine_setup_done": done,
        "apo_active": active,
        "processed_frames": telemetry["processed_frames"],
        "active_instances": telemetry["active_instances"],
        "sample_rate": telemetry["sample_rate"],
        "channels": telemetry["channels"],
        "status_label": status_label,
    }


def set_boost(percent: int, ai_clarity: bool | None = None) -> dict[str, Any]:
    if not is_pack_installed():
        return {"ok": False, "message": "Volume Booster pack is not downloaded.", **get_state()}

    _, cur_clarity, done = _load_persisted_state()
    next_pct = max(100, min(400, int(percent)))
    next_clarity = cur_clarity if ai_clarity is None else bool(ai_clarity)

    engine_ok = is_engine_registered()
    shm_written = _write_shm_control(next_pct > 100, next_pct, next_clarity)

    if next_pct > 100 and not (engine_ok and shm_written):
        _save_persisted_state(next_pct, next_clarity, engine_setup_done=done)
        msg = (
            "Click 'Enable System Audio Engine (Admin)' once to activate native boosting."
            if not engine_ok
            else "Audio engine shared memory unavailable."
        )
        return {
            "ok": False,
            "applied_system_wide": False,
            "message": msg,
            **get_state(),
        }

    _save_persisted_state(next_pct, next_clarity, engine_setup_done=(done or (engine_ok and shm_written)))
    msg = (
        "Standby (100% standard volume)"
        if next_pct <= 100
        else f"Active (+{percent_to_db(next_pct):.1f} dB native system-wide)"
    )
    return {
        "ok": True,
        "applied_system_wide": bool(engine_ok and shm_written),
        "message": msg,
        **get_state(),
    }


def reset_and_cleanup() -> None:
    """Reset self-boost to 100% and cleanly unregister AllConnectAudioAPO.dll."""
    _MEMORY_STATE["boost_percent"] = 100
    _MEMORY_STATE["ai_clarity"] = True
    _MEMORY_STATE["engine_setup_done"] = False
    _write_shm_control(False, 100, True)

    if sys.platform == "win32" and is_engine_registered():
        unreg = _pack_dir() / "scripts" / "unregister_audio_apo.ps1"
        if unreg.is_file():
            try:
                params = f'-NoProfile -ExecutionPolicy Bypass -File "{unreg}" -Silent'
                ctypes.windll.shell32.ShellExecuteW(None, "runas", "powershell.exe", params, None, 0)
            except Exception:
                pass


def trigger_apo_setup() -> tuple[bool, str]:
    """Register our native AllConnectAudioAPO.dll with UAC elevation (ZERO third-party apps)."""
    if sys.platform != "win32":
        return False, "Windows only"
    helper = _pack_dir() / "scripts" / "register_audio_apo.ps1"
    dll = _pack_dll_path()
    if not helper.is_file() or not dll.is_file():
        return False, "Native audio engine files missing. Re-download Volume Booster v2.0.0."
    try:
        _ensure_shm()
        params = f'-NoProfile -ExecutionPolicy Bypass -File "{helper}" -DllSource "{dll}"'
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "powershell.exe", params, None, 1)
        if rc > 32:
            return True, "Launched native Audio Engine setup (approve UAC prompt)."
        return False, f"UAC elevation cancelled or failed (code {rc})."
    except Exception as exc:
        return False, f"Could not launch native Audio Engine setup: {exc}"
