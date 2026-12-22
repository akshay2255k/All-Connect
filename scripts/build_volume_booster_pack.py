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
        "profile": "all_connect_ai_clarity_v2",
        "speaker_protection_hpf_hz": 75,
        "bands": [
            {"freq_hz": 250, "gain_db": -1.5, "q": 1.0, "purpose": "cut_mud"},
            {"freq_hz": 1800, "gain_db": 2.0, "q": 1.1, "purpose": "vocal_clarity"},
            {"freq_hz": 3500, "gain_db": -1.8, "q": 1.8, "purpose": "tame_harshness"},
            {"freq_hz": 8000, "gain_db": -1.5, "q": 1.5, "purpose": "smooth_sibilance"},
        ],
        "soft_limiter_ceiling_db": -0.5,
    }

    android_profile = {
        "max_boost_percent": 300,
        "loudness_enhancer_max_mb": 1500,
        "dynamics_processing": {
            "channels": 2,
            "pre_eq_hpf_hz": 90,
            "clarity_boost_hz": 2200,
            "clarity_boost_db": 2.0,
            "mbc_threshold_db": -6.0,
            "mbc_ratio": 1.8,
            "mbc_post_gain_db": 2.0,
            "limiter_threshold_db": -0.5,
        },
    }

    windows_apo_template = (
        "# All Connect Volume Booster AI Clarity Template\n"
        "Device: all\n"
        "Preamp: {gain_db} dB\n"
        "Filter 1: ON HPQ Fc 75 Hz Q 0.707\n"
        "Filter 2: ON PK Fc 250 Hz Gain -1.5 dB Q 1.0\n"
        "Filter 3: ON PK Fc 1800 Hz Gain 2.0 dB Q 1.1\n"
        "Filter 4: ON PK Fc 3500 Hz Gain -1.8 dB Q 1.8\n"
        "Filter 5: ON PK Fc 8000 Hz Gain -1.5 dB Q 1.5\n"
        "Preamp: -0.40 dB\n"
    )

    setup_ps1 = r"""# All Connect - Equalizer APO System Audio Engine Setup (Admin)
$ErrorActionPreference = 'Continue'
$LogDir = Join-Path $env:LOCALAPPDATA 'AllConnect\additional_packs\volume_booster'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$LogFile = Join-Path $LogDir 'apo_setup.log'

function Write-Log([string]$msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $msg"
    Write-Host $line
    Add-Content -Path $LogFile -Value $line
}

$ApoDir = 'C:\Program Files\EqualizerAPO'
$ApoConfigDir = Join-Path $ApoDir 'config'
$ApoConfig = Join-Path $ApoConfigDir 'config.txt'
$Configurator = Join-Path $ApoDir 'Configurator.exe'

Write-Log 'Starting All Connect System Audio Engine setup...'

if (-not (Test-Path $ApoConfig)) {
    $installed = $false
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Log 'Installing Equalizer APO via winget...'
        winget install --id EqualizerAPO.EqualizerAPO -e --silent --accept-package-agreements --accept-source-agreements 2>&1 | Tee-Object -FilePath $LogFile -Append
        Start-Sleep -Seconds 3
        $installed = Test-Path $ApoConfig
    }
    if (-not $installed) {
        Write-Log 'winget did not complete installation. Downloading official Equalizer APO 64-bit installer...'
        $tmpExe = Join-Path $env:TEMP 'EqualizerAPO64-Setup.exe'
        $urls = @(
            'https://downloads.sourceforge.net/project/equalizerapo/1.4.2/EqualizerAPO-x64-1.4.2.exe',
            'https://downloads.sourceforge.net/project/equalizerapo/1.3.2/EqualizerAPO64-1.3.2.exe'
        )
        foreach ($u in $urls) {
            try {
                Invoke-WebRequest -Uri $u -OutFile $tmpExe -UseBasicParsing -MaximumRedirection 8 -TimeoutSec 60
                if ((Test-Path $tmpExe) -and (Get-Item $tmpExe).Length -gt 1000000) {
                    Write-Log "Running silent installer from $u..."
                    Start-Process -FilePath $tmpExe -ArgumentList '/S' -Wait
                    Start-Sleep -Seconds 3
                    if (Test-Path $ApoConfig) { $installed = $true; break }
                }
            } catch {
                Write-Log "Download/install failed from $u : $($_.Exception.Message)"
            }
        }
        Remove-Item -Path $tmpExe -Force -ErrorAction SilentlyContinue
    }
}

if (-not (Test-Path $ApoConfig)) {
    Write-Log 'Equalizer APO could not be installed automatically. Opening official download page...'
    Start-Process 'https://sourceforge.net/projects/equalizerapo/'
    exit 1
}

Write-Log 'Granting Users modify permission on Equalizer APO config folder...'
icacls $ApoConfigDir /grant '*S-1-5-32-545:(OI)(CI)M' /T /C | Out-Null

if (Test-Path $Configurator) {
    Write-Log 'Launching Equalizer APO Configurator — select your speakers/headphones if prompted, then close.'
    Start-Process -FilePath $Configurator -Wait
}

Write-Log 'Restarting Windows Audio service cleanly...'
try {
    Restart-Service -Name audiosrv -Force -ErrorAction Stop
    Write-Log 'Windows Audio service restarted.'
} catch {
    Write-Log "Audio service restart note: $($_.Exception.Message)"
}

Write-Log 'Equalizer APO setup complete!'
exit 0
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
