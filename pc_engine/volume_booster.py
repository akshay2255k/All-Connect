"""Windows 11 Native System-Wide Self Volume Booster (100%..900%) with AI Clarity Ultra DSP.

ZERO third-party apps — powered by our own signed AllConnectAudioAPO.dll
controlled in <1ms via shared memory (Global\\AllConnectAudioBoostMem),
with instant Acer TrueHarmony / OEM audio restoration when toggled OFF.
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
import json
import math
from pathlib import Path
import struct
import sys
import threading
from typing import Any
import urllib.request

from app_paths import get_data_dir, get_programdata_dir

PACK_ID = "volume_booster"
APO_CLSID = "{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}"
SHM_NAME = r"Global\AllConnectAudioBoostMem"
SHM_MAGIC = 0x41434150
SHM_VERSION = 2
SHM_FMT = "<IIIIIIIIQII"
SHM_SIZE = struct.calcsize(SHM_FMT)  # 48 bytes
MAX_BOOST_PERCENT = 900

_FILE_MAP_READ_WRITE = 0x0006
_PAGE_READWRITE = 0x04
_INVALID_HANDLE = wintypes.HANDLE(-1)

_MEMORY_STATE: dict[str, Any] = {
    "enabled": True,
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


def _installed_apo_dir() -> Path:
    return get_programdata_dir() / "audio_apo"


def _installed_dll_path() -> Path:
    return _installed_apo_dir() / "AllConnectAudioAPO.dll"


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
    clamped = max(100, min(MAX_BOOST_PERCENT, int(percent)))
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


def is_apo_attached_to_endpoints() -> bool:
    """True when our CLSID is currently attached to at least one active render endpoint FxProperties."""
    if sys.platform != "win32":
        return False
    try:
        import winreg

        render_path = r"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"
        clsid_u = APO_CLSID.upper()
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, render_path, 0, winreg.KEY_READ) as root:
            idx = 0
            while True:
                try:
                    ep = winreg.EnumKey(root, idx)
                    idx += 1
                except OSError:
                    break
                try:
                    with winreg.OpenKey(root, rf"{ep}\FxProperties", 0, winreg.KEY_READ) as fx:
                        for prop_name in (
                            "{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15",
                            "{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14",
                            "{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13",
                        ):
                            try:
                                val, _ = winreg.QueryValueEx(fx, prop_name)
                                items = val if isinstance(val, list) else [str(val)]
                                if any(str(x).upper() == clsid_u for x in items):
                                    return True
                            except OSError:
                                pass
                except OSError:
                    pass
    except OSError:
        pass
    return False


_SHM_LOCK = threading.RLock()


def _ensure_shm() -> tuple[Any, Any]:
    with _SHM_LOCK:
        return _ensure_shm_unlocked()


def _ensure_shm_unlocked() -> tuple[Any, Any]:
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
    with _SHM_LOCK:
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
    with _SHM_LOCK:
        _, view = _ensure_shm()
        if not view:
            return False
        try:
            cur = _read_shm_telemetry()
            next_seq = (cur["seq"] + 1) & 0xFFFFFFFF
            clamped = max(100, min(MAX_BOOST_PERCENT, int(boost_percent)))
            ctypes.memmove(
                view,
                struct.pack(
                    "<IIIIII",
                    SHM_MAGIC,
                    SHM_VERSION,
                    next_seq,
                    1 if (enabled and (clamped > 100 or ai_clarity)) else 0,
                    clamped,
                    1 if ai_clarity else 0,
                ),
                24,
            )
            return True
        except Exception:
            return False


def _load_persisted_state() -> tuple[bool, int, bool, bool]:
    sf = _state_file()
    if sf.is_file():
        try:
            data = json.loads(sf.read_text(encoding="utf-8"))
            en = bool(data.get("enabled", True))
            pct = max(100, min(MAX_BOOST_PERCENT, int(data.get("boost_percent", 100))))
            clarity = bool(data.get("ai_clarity", True))
            done = bool(data.get("engine_setup_done", False))
            _MEMORY_STATE["enabled"] = en
            _MEMORY_STATE["boost_percent"] = pct
            _MEMORY_STATE["ai_clarity"] = clarity
            _MEMORY_STATE["engine_setup_done"] = done
            return en, pct, clarity, done
        except Exception:
            pass
    return (
        bool(_MEMORY_STATE.get("enabled", True)),
        int(_MEMORY_STATE["boost_percent"]),
        bool(_MEMORY_STATE["ai_clarity"]),
        bool(_MEMORY_STATE.get("engine_setup_done", False)),
    )


def _save_persisted_state(
    enabled: bool,
    percent: int,
    ai_clarity: bool,
    engine_setup_done: bool | None = None,
) -> None:
    if engine_setup_done is None:
        _, _, _, engine_setup_done = _load_persisted_state()
    _MEMORY_STATE["enabled"] = bool(enabled)
    _MEMORY_STATE["boost_percent"] = percent
    _MEMORY_STATE["ai_clarity"] = ai_clarity
    _MEMORY_STATE["engine_setup_done"] = bool(engine_setup_done)
    pdir = _pack_dir()
    if pdir.is_dir():
        _state_file().write_text(
            json.dumps(
                {
                    "enabled": bool(enabled),
                    "boost_percent": percent,
                    "ai_clarity": ai_clarity,
                    "engine_setup_done": bool(engine_setup_done),
                },
                indent=2,
            ),
            encoding="utf-8",
        )


def _call_unlock_audio_toggle(action: str, extra: dict[str, Any] | None = None) -> tuple[bool, str]:
    """Ask Session-0 LocalSystem AllConnectUnlockService to attach/detach/upgrade/uninstall APO with ZERO UAC."""
    url = "http://127.0.0.1:8769/internal/audio-toggle"
    payload = {"action": action}
    if extra:
        payload.update(extra)
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        method="POST",
        headers={"Content-Type": "application/json"},
    )
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(req, timeout=38) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            if data.get("ok"):
                return True, "ok"
            return False, str(data.get("error") or f"rc={data.get('rc')}")
    except Exception as exc:
        return False, str(exc)


def sync_installed_engine() -> tuple[bool, str]:
    """Stage newly downloaded DLL/scripts into ProgramData when engine is already registered."""
    if sys.platform != "win32" or not is_engine_registered() or not is_pack_installed():
        return True, "not_registered"
    ok, msg = _call_unlock_audio_toggle(
        "upgrade",
        extra={
            "dll_source": str(_pack_dll_path()),
            "scripts_dir": str(_pack_dir() / "scripts"),
        },
    )
    if not ok and "uac_required" in (msg or "").lower():
        return trigger_apo_setup()
    return ok, msg


def _is_protected_dg_set() -> bool:
    if sys.platform != "win32":
        return False
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Audio", 0, winreg.KEY_READ) as k:
            val, _ = winreg.QueryValueEx(k, "DisableProtectedAudioDG")
            return int(val) == 1
    except OSError:
        return False


def _run_elevated_ps1_wait(script_path: Path, args: str) -> tuple[bool, str]:
    import subprocess
    if not script_path.is_file():
        return False, f"Script missing: {script_path}"
    ps_cmd = (
        f"$p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -PassThru "
        f"-ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \"{script_path}\" {args}'; "
        f"exit $p.ExitCode"
    )
    try:
        proc = subprocess.run(
            ["powershell.exe", "-NoProfile", "-Command", ps_cmd],
            capture_output=True,
            text=True,
            timeout=45,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if proc.returncode == 0:
            return True, "ok"
        return False, (proc.stderr or proc.stdout or f"Elevation failed (rc={proc.returncode})").strip()
    except Exception as exc:
        return False, str(exc)


def get_state() -> dict[str, Any]:
    installed = is_pack_installed()
    enabled, pct, clarity, done = _load_persisted_state() if installed else (False, 100, True, False)
    engine_ok = is_engine_registered()
    shm_ok = bool(_ensure_shm()[1]) if sys.platform == "win32" else False
    engine_ready = engine_ok and shm_ok
    if engine_ready and installed and not done:
        _save_persisted_state(enabled, pct, clarity, engine_setup_done=True)
        done = True

    telemetry = _read_shm_telemetry() if engine_ready else {
        "sample_rate": 0,
        "channels": 0,
        "processed_frames": 0,
        "active_instances": 0,
    }
    attached = is_apo_attached_to_endpoints() if (engine_ok and enabled) else False
    active = bool(engine_ready and installed and enabled and (pct > 100 or clarity))

    if not installed:
        status_label = "Not installed"
    elif not enabled:
        status_label = "Boost OFF • OEM Audio active"
    elif not engine_ok:
        status_label = "Native Audio Engine setup needed (Admin)"
    elif pct <= 100 and clarity:
        status_label = "AI Clarity Ultra Pro (100%)"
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
        "enabled": bool(enabled),
        "engine": "AllConnectAudioAPO.dll",
        "boost_percent": pct,
        "max_boost_percent": MAX_BOOST_PERCENT,
        "gain_db": percent_to_db(pct) if enabled else 0.0,
        "ai_clarity": clarity,
        "engine_ready": engine_ready,
        "apo_installed": engine_ok,
        "apo_writable": engine_ready,
        "apo_ready": engine_ready,
        "apo_attached": attached,
        "engine_setup_done": done,
        "apo_active": active,
        "processed_frames": telemetry["processed_frames"],
        "active_instances": telemetry["active_instances"],
        "sample_rate": telemetry["sample_rate"],
        "channels": telemetry["channels"],
        "status_label": status_label,
    }


def set_boost(
    percent: int,
    ai_clarity: bool | None = None,
    enabled: bool | None = None,
) -> dict[str, Any]:
    if not is_pack_installed():
        return {"ok": False, "message": "Volume Booster pack is not downloaded.", **get_state()}

    cur_enabled, cur_pct, cur_clarity, done = _load_persisted_state()
    next_enabled = cur_enabled if enabled is None else bool(enabled)
    next_pct = max(100, min(MAX_BOOST_PERCENT, int(percent)))
    next_clarity = cur_clarity if ai_clarity is None else bool(ai_clarity)
    engine_ok = is_engine_registered()

    # Handle Mini ON/OFF toggle transition cleanly (Acer TrueHarmony restoration!)
    needs_detach = (enabled is not None and not next_enabled) and (
        next_enabled != cur_enabled or is_apo_attached_to_endpoints() or _is_protected_dg_set()
    )
    if engine_ok and needs_detach:
        _write_shm_control(False, next_pct, next_clarity)
        ok_t, msg_t = _call_unlock_audio_toggle("disable")
        if not ok_t and sys.platform == "win32":
            unreg = _pack_dir() / "scripts" / "unregister_audio_apo.ps1"
            backup = _installed_apo_dir() / "oem_audio_original_backup.json"
            ok_t, msg_t = _run_elevated_ps1_wait(unreg, f'-BackupPath "{backup}" -DetachOnly -Silent')
        if not ok_t or is_apo_attached_to_endpoints():
            return {
                "ok": False,
                "applied_system_wide": False,
                "message": f"Could not restore OEM audio: {msg_t}",
                **get_state(),
            }
        _save_persisted_state(False, next_pct, next_clarity, engine_setup_done=done)
        return {
            "ok": True,
            "applied_system_wide": False,
            "message": "Boost OFF • OEM Audio restored.",
            **get_state(),
        }

    if enabled is not None and next_enabled and (next_enabled != cur_enabled or not is_apo_attached_to_endpoints()) and engine_ok:
        if not is_apo_attached_to_endpoints():
            ok_t, msg_t = _call_unlock_audio_toggle("enable")
            if not ok_t and sys.platform == "win32":
                reg = _pack_dir() / "scripts" / "register_audio_apo.ps1"
                backup = _installed_apo_dir() / "oem_audio_original_backup.json"
                dll = _pack_dll_path()
                ok_t, msg_t = _run_elevated_ps1_wait(reg, f'-DllSource "{dll}" -BackupPath "{backup}" -Silent')
            if not ok_t:
                return {
                    "ok": False,
                    "applied_system_wide": False,
                    "message": f"Could not enable Audio Engine: {msg_t}",
                    **get_state(),
                }
        shm_written = _write_shm_control(True, next_pct, next_clarity)
        _save_persisted_state(True, next_pct, next_clarity, engine_setup_done=done)
        return {
            "ok": True,
            "applied_system_wide": bool(shm_written),
            "message": f"Boost ON ({next_pct}%)",
            **get_state(),
        }

    if not next_enabled:
        _write_shm_control(False, next_pct, next_clarity)
        _save_persisted_state(False, next_pct, next_clarity, engine_setup_done=done)
        return {
            "ok": True,
            "applied_system_wide": False,
            "message": "Boost OFF",
            **get_state(),
        }

    shm_written = _write_shm_control(next_pct > 100 or next_clarity, next_pct, next_clarity)
    if next_pct > 100 and not (engine_ok and shm_written):
        _save_persisted_state(next_enabled, next_pct, next_clarity, engine_setup_done=done)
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

    _save_persisted_state(next_enabled, next_pct, next_clarity, engine_setup_done=(done or (engine_ok and shm_written)))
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


def reset_and_cleanup() -> tuple[bool, str]:
    """Reset self-boost to 100% and cleanly unregister AllConnectAudioAPO.dll."""
    _MEMORY_STATE["enabled"] = False
    _MEMORY_STATE["boost_percent"] = 100
    _MEMORY_STATE["ai_clarity"] = True
    _MEMORY_STATE["engine_setup_done"] = False
    _write_shm_control(False, 100, True)

    if sys.platform == "win32" and (is_engine_registered() or is_apo_attached_to_endpoints() or _is_protected_dg_set()):
        ok_u, msg_u = _call_unlock_audio_toggle("uninstall")
        if not ok_u:
            import shutil, tempfile
            unreg = _pack_dir() / "scripts" / "unregister_audio_apo.ps1"
            if unreg.is_file():
                tmp_ps1 = Path(tempfile.gettempdir()) / "allconnect_unreg_apo.ps1"
                try:
                    shutil.copy2(unreg, tmp_ps1)
                    backup = _installed_apo_dir() / "oem_audio_original_backup.json"
                    ok_u, msg_u = _run_elevated_ps1_wait(tmp_ps1, f'-BackupPath "{backup}" -Silent')
                finally:
                    tmp_ps1.unlink(missing_ok=True)
        if not ok_u:
            return False, f"Could not unregister system audio engine: {msg_u}"
    return True, "ok"


def trigger_apo_setup() -> tuple[bool, str]:
    """Register our native AllConnectAudioAPO.dll with UAC elevation (ZERO third-party apps)."""
    if sys.platform != "win32":
        return False, "Windows only"
    helper = _pack_dir() / "scripts" / "register_audio_apo.ps1"
    dll = _pack_dll_path()
    if not helper.is_file() or not dll.is_file():
        return False, "Native audio engine files missing. Re-download Volume Booster v4.1.0."
    try:
        _ensure_shm()
        backup = _installed_apo_dir() / "oem_audio_original_backup.json"
        params = f'-NoProfile -ExecutionPolicy Bypass -File "{helper}" -DllSource "{dll}" -BackupPath "{backup}"'
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "powershell.exe", params, None, 1)
        if rc > 32:
            return True, "Launched native Audio Engine setup (approve UAC prompt)."
        return False, f"UAC elevation cancelled or failed (code {rc})."
    except Exception as exc:
        return False, f"Could not launch native Audio Engine setup: {exc}"
