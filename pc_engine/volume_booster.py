"""Windows 11 System-Wide Self Volume Booster (100%..400%) with AI Clarity DSP."""

from __future__ import annotations

import ctypes
import json
import math
from pathlib import Path
import sys
from typing import Any

from app_paths import get_data_dir

PACK_ID = "volume_booster"
APO_DIR = Path(r"C:\Program Files\EqualizerAPO")
APO_CONFIG_DIR = APO_DIR / "config"
APO_MAIN_CONFIG = APO_CONFIG_DIR / "config.txt"
APO_INCLUDE_NAME = "all_connect_volume_booster.txt"
APO_INCLUDE_LINE = f"Include: {APO_INCLUDE_NAME}"
APO_BOOSTER_FILE = APO_CONFIG_DIR / APO_INCLUDE_NAME

_MEMORY_STATE: dict[str, Any] = {
    "boost_percent": 100,
    "ai_clarity": True,
}


def _pack_dir() -> Path:
    return get_data_dir() / "additional_packs" / PACK_ID


def _state_file() -> Path:
    return _pack_dir() / "booster_state.json"


def _local_dsp_file() -> Path:
    return _pack_dir() / "active_dsp.txt"


def is_pack_installed() -> bool:
    pdir = _pack_dir()
    return pdir.is_dir() and (pdir / "pack_manifest.json").is_file()


def percent_to_db(percent: int) -> float:
    clamped = max(100, min(400, int(percent)))
    if clamped <= 100:
        return 0.0
    return round(20.0 * math.log10(clamped / 100.0), 2)


def is_apo_installed() -> bool:
    return sys.platform == "win32" and APO_MAIN_CONFIG.is_file()


def build_apo_dsp_config(percent: int, ai_clarity: bool) -> str:
    clamped = max(100, min(400, int(percent)))
    raw_db = percent_to_db(clamped)
    # Apply subtle anti-clipping ceiling trim at higher boosts when AI Clarity is enabled.
    limiter_trim = -0.6 if (ai_clarity and clamped > 200) else (-0.2 if (ai_clarity and clamped > 100) else 0.0)
    effective_db = round(max(0.0, raw_db + limiter_trim), 2) if clamped > 100 else 0.0

    lines = [
        "# All Connect Self Volume Booster (auto-generated)",
        f"# Boost: {clamped}% (raw +{raw_db:.2f} dB, effective +{effective_db:.2f} dB)",
        f"# AI Clarity & Anti-Noise: {'ON' if ai_clarity else 'OFF'}",
    ]
    if clamped > 100:
        lines.append(f"Preamp: {effective_db:.2f} dB")
    else:
        lines.append("Preamp: 0.00 dB")

    if ai_clarity and clamped > 100:
        lines.extend(
            [
                "# Speaker protection HPF (removes laptop speaker rattle/buzz)",
                "Filter 1: ON HPQ Fc 70 Hz Q 0.707",
                "# Cut muddy lower-mid resonance",
                "Filter 2: ON PK Fc 250 Hz Gain -1.5 dB Q 1.0",
                "# Vocal & dialogue clarity lift",
                "Filter 3: ON PK Fc 1800 Hz Gain 2.0 dB Q 1.1",
                "# Tame harsh upper-mid ear fatigue",
                "Filter 4: ON PK Fc 3500 Hz Gain -1.8 dB Q 1.8",
                "# Smooth hiss/sibilance at high boost",
                "Filter 5: ON PK Fc 8000 Hz Gain -1.5 dB Q 1.5",
                "# Soft-limiter safety headroom",
                "Preamp: -0.40 dB",
            ]
        )
    return "\n".join(lines) + "\n"


def _load_persisted_state() -> tuple[int, bool]:
    sf = _state_file()
    if sf.is_file():
        try:
            data = json.loads(sf.read_text(encoding="utf-8"))
            pct = max(100, min(400, int(data.get("boost_percent", 100))))
            clarity = bool(data.get("ai_clarity", True))
            _MEMORY_STATE["boost_percent"] = pct
            _MEMORY_STATE["ai_clarity"] = clarity
            return pct, clarity
        except Exception:
            pass
    return int(_MEMORY_STATE["boost_percent"]), bool(_MEMORY_STATE["ai_clarity"])


def _save_persisted_state(percent: int, ai_clarity: bool) -> None:
    _MEMORY_STATE["boost_percent"] = percent
    _MEMORY_STATE["ai_clarity"] = ai_clarity
    pdir = _pack_dir()
    if pdir.is_dir():
        _state_file().write_text(
            json.dumps(
                {"boost_percent": percent, "ai_clarity": ai_clarity},
                indent=2,
            ),
            encoding="utf-8",
        )


def _ensure_apo_include(enable: bool) -> tuple[bool, str]:
    if not is_apo_installed():
        return False, "apo_not_installed"
    try:
        content = APO_MAIN_CONFIG.read_text(encoding="utf-8", errors="replace")
        lines = [ln for ln in content.splitlines() if ln.strip().lower() != APO_INCLUDE_LINE.lower()]
        if enable:
            lines.append(APO_INCLUDE_LINE)
        new_text = "\n".join(lines).rstrip() + "\n"
        if new_text != content:
            APO_MAIN_CONFIG.write_text(new_text, encoding="utf-8")
        return True, "ok"
    except PermissionError:
        return False, "admin_required"
    except Exception as exc:
        return False, str(exc)


def _apply_dsp_to_disk(percent: int, ai_clarity: bool) -> tuple[bool, str]:
    dsp_text = build_apo_dsp_config(percent, ai_clarity)

    # Always write local preview/active DSP file inside pack folder when installed.
    pdir = _pack_dir()
    if pdir.is_dir():
        try:
            _local_dsp_file().write_text(dsp_text, encoding="utf-8")
        except Exception:
            pass

    if not is_apo_installed():
        return False, "Install Equalizer APO (Admin) to apply system-wide Windows boost"

    if percent <= 100:
        _ensure_apo_include(False)
        try:
            if APO_BOOSTER_FILE.exists():
                APO_BOOSTER_FILE.unlink(missing_ok=True)
        except Exception:
            pass
        return True, "Bypassed (100% standard volume)"

    try:
        APO_BOOSTER_FILE.write_text(dsp_text, encoding="utf-8")
        inc_ok, inc_msg = _ensure_apo_include(True)
        if not inc_ok:
            return False, inc_msg
        return True, f"Active (+{percent_to_db(percent):.1f} dB system-wide)"
    except PermissionError:
        return False, "admin_required"
    except Exception as exc:
        return False, str(exc)


def get_state() -> dict[str, Any]:
    installed = is_pack_installed()
    pct, clarity = _load_persisted_state() if installed else (100, True)
    apo_ok = is_apo_installed()
    apo_active = bool(apo_ok and installed and pct > 100 and APO_BOOSTER_FILE.is_file())
    if not installed:
        status_label = "Not installed"
    elif not apo_ok:
        status_label = "System Audio Engine setup needed (Admin)"
    elif pct <= 100:
        status_label = "Standby (100% standard)"
    elif apo_active:
        status_label = f"Boosting {pct}% (+{percent_to_db(pct):.1f} dB){' • AI Clarity' if clarity else ''}"
    else:
        status_label = "Enable System Audio Engine (Admin)"

    return {
        "installed": installed,
        "boost_percent": pct,
        "gain_db": percent_to_db(pct),
        "ai_clarity": clarity,
        "apo_installed": apo_ok,
        "apo_active": apo_active,
        "apo_config_path": str(APO_BOOSTER_FILE),
        "active_dsp_path": str(_local_dsp_file()),
        "status_label": status_label,
    }


def set_boost(percent: int, ai_clarity: bool | None = None) -> dict[str, Any]:
    if not is_pack_installed():
        return {"ok": False, "message": "Volume Booster pack is not downloaded.", **get_state()}

    _, cur_clarity = _load_persisted_state()
    next_pct = max(100, min(400, int(percent)))
    next_clarity = cur_clarity if ai_clarity is None else bool(ai_clarity)
    _save_persisted_state(next_pct, next_clarity)
    applied, msg = _apply_dsp_to_disk(next_pct, next_clarity)
    st = get_state()
    return {
        "ok": True,
        "applied_system_wide": applied,
        "message": msg,
        **st,
    }


def reset_and_cleanup() -> None:
    """Reset self-boost to 100% and cleanly remove all Equalizer APO includes/files."""
    _MEMORY_STATE["boost_percent"] = 100
    _MEMORY_STATE["ai_clarity"] = True
    try:
        if is_apo_installed():
            _ensure_apo_include(False)
        if APO_BOOSTER_FILE.exists():
            APO_BOOSTER_FILE.unlink(missing_ok=True)
    except Exception:
        pass
    try:
        if _local_dsp_file().exists():
            _local_dsp_file().unlink(missing_ok=True)
    except Exception:
        pass


def trigger_apo_setup() -> tuple[bool, str]:
    """Run bundled Equalizer APO configuration/installer helper with UAC elevation."""
    if sys.platform != "win32":
        return False, "Windows only"
    helper = _pack_dir() / "scripts" / "setup_equalizer_apo.ps1"
    if not helper.is_file():
        return False, "Helper script not found. Re-download Volume Booster pack."
    try:
        params = f'-NoProfile -ExecutionPolicy Bypass -File "{helper}"'
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "powershell.exe", params, None, 1)
        if rc > 32:
            return True, "Launched System Audio Engine setup (approve UAC prompt)."
        return False, f"UAC elevation cancelled or failed (code {rc})."
    except Exception as exc:
        return False, f"Could not launch System Audio Engine setup: {exc}"
