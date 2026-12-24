"""Build the separate cloud-only volume_booster v3.0.0 pack zip + manifest.json.

ZERO third-party apps — ships our own native signed AllConnectAudioAPO.dll
with 900% PC / 500% Phone Intelligent AI Clarity Ultra DSP and Acer TrueHarmony
clean OEM audio restoration.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parent.parent
APO_DIR = ROOT / "pc_engine" / "audio_apo"
DLL_PATH = APO_DIR / "AllConnectAudioAPO.dll"
REG_PS1 = APO_DIR / "register_audio_apo.ps1"
UNREG_PS1 = APO_DIR / "unregister_audio_apo.ps1"

PACK_VERSION = "4.1.0"
PACK_OUT = ROOT / "packs" / "volume_booster" / f"v{PACK_VERSION}"
ZIP_PATH = PACK_OUT / "volume_booster_pack.zip"
MANIFEST_PATH = PACK_OUT / "manifest.json"


def main() -> None:
    for required in (DLL_PATH, REG_PS1, UNREG_PS1):
        if not required.is_file():
            raise FileNotFoundError(f"Required native audio file missing: {required}")

    PACK_OUT.mkdir(parents=True, exist_ok=True)

    ai_clarity_ultra = {
        "profile": "all_connect_ai_clarity_ultra_pro_v4",
        "engine": "AllConnectAudioAPO.dll",
        "clsid": "{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}",
        "shm_name": "Global\\AllConnectAudioBoostMem",
        "windows": {
            "max_boost_percent": 900,
            "speaker_protection_hpf_hz_range": [75, 115],
            "virtual_bass_harmonic_exciter": True,
            "crossover_hz": [180, 700, 3500],
            "vocal_clarity_hz": 2400,
            "air_shelf_hz": 9600,
            "stereo_widener_side_gain": [1.28, 1.42],
            "upward_loudness_rider": True,
            "de_harsh_hz": [6400, 9600],
            "lookahead_ms": 3.0,
            "brickwall_ceiling_db": -0.25,
            "scene_adaptive_rms_crest_zcr": True,
        },
        "android": {
            "max_boost_percent": 500,
            "loudness_enhancer_max_mb": 1800,
            "channels": 2,
            "pre_eq_bands": 10,
            "mbc_bands": 4,
            "mbc_threshold_db": -7.0,
            "mbc_ratio": 1.75,
            "mbc_post_gain_db_range": [2.2, 4.0],
            "post_eq_bands": 4,
            "limiter_threshold_db": -0.35,
        },
    }

    pack_manifest = {
        "id": "volume_booster",
        "name": "Volume Booster",
        "version": PACK_VERSION,
        "engine": "AllConnectAudioAPO.dll",
        "default_boost_percent": 100,
        "max_boost_pc_percent": 900,
        "max_boost_mobile_percent": 500,
        "where_to_access_pc": "Open the Media Controller from the bottom bar → Self Volume Boost",
        "where_to_access_mobile": "Open Media & Volume → scroll to Self Boost at the bottom",
    }

    with zipfile.ZipFile(ZIP_PATH, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("pack_manifest.json", json.dumps(pack_manifest, indent=2))
        zf.writestr("dsp/ai_clarity_ultra_pro.json", json.dumps(ai_clarity_ultra, indent=2))
        zf.write(DLL_PATH, arcname="AllConnectAudioAPO.dll")
        zf.write(REG_PS1, arcname="scripts/register_audio_apo.ps1")
        zf.write(UNREG_PS1, arcname="scripts/unregister_audio_apo.ps1")

    raw = ZIP_PATH.read_bytes()
    sha = hashlib.sha256(raw).hexdigest().lower()
    manifest = {
        **pack_manifest,
        "archive_name": ZIP_PATH.name,
        "size_bytes": len(raw),
        "sha256": sha,
        "download_url": (
            "https://raw.githubusercontent.com/akshay2255k/All-Connect/"
            f"main/packs/volume_booster/v{PACK_VERSION}/volume_booster_pack.zip"
        ),
        "description": (
            "Built-in native Windows Audio Engine (zero third-party apps) + Android AI Clarity Ultra! "
            "Boost laptop audio up to 900% and phone audio up to 500% with intelligent scene-adaptive loudness, "
            "virtual bass exciter, 4-band compression, vocal clarity, brickwall anti-clipping, and instant OEM restoration."
        ),
        "icon": "volume_up",
    }
    MANIFEST_PATH.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(f"Built {ZIP_PATH} ({len(raw)} bytes, sha256={sha})")


if __name__ == "__main__":
    main()
