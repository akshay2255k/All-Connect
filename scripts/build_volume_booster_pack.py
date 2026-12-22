"""Build the real downloadable volume_booster v1.0.0 pack zip + manifest.json."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parent.parent
PACK_OUT = ROOT / "packs" / "volume_booster" / "v1.0.0"
ZIP_PATH = PACK_OUT / "volume_booster_pack.zip"
MANIFEST_PATH = PACK_OUT / "manifest.json"


def main() -> None:
    PACK_OUT.mkdir(parents=True, exist_ok=True)

    ai_clarity_eq = {
        "profile": "all_connect_ai_clarity_v1",
        "speaker_protection_hpf_hz": 70,
        "bands": [
            {"freq_hz": 250, "gain_db": -1.5, "q": 1.0, "purpose": "cut_mud"},
            {"freq_hz": 1800, "gain_db": 2.0, "q": 1.1, "purpose": "vocal_clarity"},
            {"freq_hz": 3500, "gain_db": -1.8, "q": 1.8, "purpose": "tame_harshness"},
            {"freq_hz": 8000, "gain_db": -1.5, "q": 1.5, "purpose": "smooth_sibilance"},
        ],
        "soft_limiter_ceiling_db": -0.6,
    }

    android_profile = {
        "max_boost_percent": 300,
        "loudness_enhancer_max_mb": 954,
        "dynamics_processing": {
            "pre_eq_hpf_hz": 70,
            "clarity_boost_hz": 2000,
            "clarity_boost_db": 2.0,
            "limiter_attack_ms": 2.0,
            "limiter_release_ms": 80.0,
            "limiter_ratio": 12.0,
            "limiter_threshold_db": -1.0,
        },
    }

    windows_apo_template = (
        "# All Connect Volume Booster AI Clarity Template\n"
        "Preamp: {gain_db} dB\n"
        "Filter 1: ON HPQ Fc 70 Hz Q 0.707\n"
        "Filter 2: ON PK Fc 250 Hz Gain -1.5 dB Q 1.0\n"
        "Filter 3: ON PK Fc 1800 Hz Gain 2.0 dB Q 1.1\n"
        "Filter 4: ON PK Fc 3500 Hz Gain -1.8 dB Q 1.8\n"
        "Filter 5: ON PK Fc 8000 Hz Gain -1.5 dB Q 1.5\n"
    )

    setup_ps1 = r"""# All Connect - Equalizer APO System Audio Engine Helper (Admin)
$ErrorActionPreference = 'Stop'
$ApoDir = 'C:\Program Files\EqualizerAPO'
$ApoConfig = Join-Path $ApoDir 'config\config.txt'
if (Test-Path $ApoConfig) {
    Write-Host 'Equalizer APO is already installed and ready!' -ForegroundColor Green
    $cfgDir = Split-Path -Parent $ApoConfig
    icacls $cfgDir /grant "*S-1-5-32-545:(OI)(CI)M" /T | Out-Null
    Write-Host 'Granted Users modify permission on Equalizer APO config folder for live slider updates.'
    Start-Sleep -Seconds 2
    exit 0
}
Write-Host 'Equalizer APO is not yet installed on this PC.' -ForegroundColor Yellow
if (Get-Command winget -ErrorAction SilentlyContinue) {
    Write-Host 'Attempting winget install for Equalizer APO...' -ForegroundColor Cyan
    winget install --id EqualizerAPO.EqualizerAPO --accept-package-agreements --accept-source-agreements
} else {
    Start-Process 'https://sourceforge.net/projects/equalizerapo/'
}
Start-Sleep -Seconds 2
"""

    pack_manifest = {
        "id": "volume_booster",
        "name": "Volume Booster",
        "version": "1.0.0",
        "default_boost_percent": 100,
        "max_boost_pc_percent": 400,
        "max_boost_mobile_percent": 300,
        "where_to_access_pc": "Open the Media Controller from the bottom bar → Self Volume Boost",
        "where_to_access_mobile": "Open Media & Volume → scroll to Self Boost at the bottom",
    }

    with zipfile.ZipFile(ZIP_PATH, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("pack_manifest.json", json.dumps(pack_manifest, indent=2))
        zf.writestr("dsp/ai_clarity_eq.json", json.dumps(ai_clarity_eq, indent=2))
        zf.writestr("dsp/android_profile.json", json.dumps(android_profile, indent=2))
        zf.writestr("dsp/windows_apo_template.txt", windows_apo_template)
        zf.writestr("scripts/setup_equalizer_apo.ps1", setup_ps1)

    raw = ZIP_PATH.read_bytes()
    sha = hashlib.sha256(raw).hexdigest().lower()
    manifest = {
        **pack_manifest,
        "archive_name": ZIP_PATH.name,
        "size_bytes": len(raw),
        "sha256": sha,
        "download_url": (
            "https://raw.githubusercontent.com/akshay2255k/All-Connect/"
            "main/packs/volume_booster/v1.0.0/volume_booster_pack.zip"
        ),
        "description": (
            "Boost your laptop (up to 400%) or phone (up to 300%) audio output cleanly "
            "with real-time AI Clarity EQ, speaker-protection high-pass filtering, and "
            "soft-limiting anti-distortion protection."
        ),
        "icon": "volume_up",
    }
    MANIFEST_PATH.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(f"Built {ZIP_PATH} ({len(raw)} bytes, sha256={sha})")


if __name__ == "__main__":
    main()
