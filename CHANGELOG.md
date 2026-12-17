# Changelog

All notable changes to **All Connect** are documented in this file.

Format inspired by [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), following [Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-15

### Added
- **Standalone Distribution Pipeline:** Unified PyInstaller `onedir` frozen engine (`AllConnectEngine.exe` with bundled `cloudflared.exe`), Inno Setup 6 Windows 11 Installer (`AllConnect_Setup_v1.0.0.exe`), and V1+V2 signed ProGuard/R8 release Android APK (`AllConnect_v1.0.0.apk`).
- **Windows Onboarding & Strict Pairing Flow:** Obsidian Minimal Setup Guide with pre-checklists, optional 1-click Admin System Setup, live 60s rotating QR pairing (120s server grace window), mandatory post-QR Bluetooth pairing gate, and instant `Unpair Phone` + clean process restart.
- **UI Redesign:** Windows Desktop `Obsidian Minimal` default + 6 layout-adaptive glassmorphism themes (`Nebula Glass`, `Crystal Frost`, `Cyber Neon`, `Aurora Emerald`, `Sunset Velvet`, `Obsidian Minimal`); Mobile App Light & Dark Liquid Glassmorphism themes with custom wallpaper (`bg-2.jpg`) and drag-and-drop Quick Controls customizer.
- **Remote Biometric PC Unlock:** Android `AndroidKeyStore` + `BiometricPrompt` ECDSA P-256 signing paired with Session 0 Windows Service (`AllConnectUnlockService`), DPAPI machine-encrypted credential vault, and Credential Provider V2 (`AllConnectUnlock.dll`) working on both Cold Boot and Lock Screen.
- **Smart Calls & Bluetooth Audio Routing:** Incoming Call PyQt6 laptop popup (`Answer`, `Decline`, `Ignore`), dynamic Windows Active Call Bar, WASAPI duplex `CallAudioBridge` favoring external Bluetooth headsets/earbuds, Phone ↔ PC call audio handoff, and automatic Bluetooth HFP/A2DP reconnect.
- **VLC Direct 4K Cinema Stream:** Zero-reencoding local Wi-Fi HTTP 206 streaming for 4K/HDR video + original audio + sidecar subtitles with PC lock-and-display-off power saving.
- **Global Cloud & Auto-Updater:** Encrypted `cloudflared` tunnel fallback, encrypted Firebase RTDB endpoint sync, and live in-app GitHub Releases updater on both Windows and Android.
- **Universal OEM Support:** Dynamic Windows 11 runtime paths across any user/OEM laptop, plus universal Android OEM battery/background settings router (`OemSettingsRouter`) and UPI/Google Pay Safe Mode guidance.

### Fixed
- Resolved frozen `pc_engine/config.py` `NameError: Path` crash on startup.
- Added Windows-safe locked DLL/EXE replacement (`_safe_replace_file` with service stop ordering, SHA-256 skip check, `.old` rename, and `MOVEFILE_DELAY_UNTIL_REBOOT`) plus `psutil.AccessDenied` guards during `--uninstall`.
- Stopped `pairing_qr.png` from auto-launching in Windows Photos on server boot (served strictly in-memory inside the Windows Onboarding Wizard).
- Enabled both V1 (JAR) and V2 APK signature schemes plus R8 keep rules (`keep.xml` + ProGuard) for broad direct Android sideload compatibility.
- Fixed WebSocket connection leaks, reliable background service reconnects, Universal Input modifier `KEYUP` stuck keys, and Phone-as-Key false proximity auto-lock triggers.
