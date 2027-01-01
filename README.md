<div align="center">

# All Connect

**Encrypted cross-device ecosystem bridging Windows 11 and Android.**

Biometric PC Boot/Lock Unlock · Smart Calls & Bluetooth Audio · Live Notifications & Auto-OTP · Two-Way Clipboard · Screen Mirroring & Phone Webcam · VLC 4K Cinema · 5G Cloud Tunnel

[![Latest Release](https://img.shields.io/github/v/release/akshay2255k/All-Connect?style=for-the-badge&color=00D2B8&label=Release)](https://github.com/akshay2255k/All-Connect/releases/latest)
[![Total Downloads](https://img.shields.io/github/downloads/akshay2255k/All-Connect/total?style=for-the-badge&color=3B82F6&label=Downloads)](https://github.com/akshay2255k/All-Connect/releases/latest)
[![Platforms](https://img.shields.io/badge/Platforms-Windows%2011%20%7C%20Android%207%2B-131B2E?style=for-the-badge&logo=windows11&logoColor=white)](https://akshay2255k.github.io/All-Connect/)
[![Tech Stack](https://img.shields.io/badge/Stack-Flutter%20%C2%B7%20Python%20%C2%B7%20Kotlin%20%C2%B7%20C%2B%2B-6366F1?style=for-the-badge)](https://github.com/akshay2255k/All-Connect)
[![License: MIT](https://img.shields.io/badge/License-MIT-22C55E?style=for-the-badge)](LICENSE)

[**Download Portal (Live Site)**](https://akshay2255k.github.io/All-Connect/) · [**Windows 11 Installer (.exe)**](https://github.com/akshay2255k/All-Connect/releases/latest/download/AllConnect_Setup_v1.3.9.exe) · [**Android App (.apk)**](https://github.com/akshay2255k/All-Connect/releases/latest/download/AllConnect_v1.3.9.apk) · [**All Releases**](https://github.com/akshay2255k/All-Connect/releases/latest)

</div>

---

## Direct Downloads (v1.3.9)

> Always download the latest binaries from [GitHub Releases](https://github.com/akshay2255k/All-Connect/releases/latest) and verify hashes with [SHA256SUMS.txt](https://github.com/akshay2255k/All-Connect/releases/latest/download/SHA256SUMS.txt).

- **Windows 11 (x64):** [AllConnect_Setup_v1.3.9.exe](https://github.com/akshay2255k/All-Connect/releases/latest/download/AllConnect_Setup_v1.3.9.exe)
- **Android (7.0+ / API 24+):** [AllConnect_v1.3.9.apk](https://github.com/akshay2255k/All-Connect/releases/latest/download/AllConnect_v1.3.9.apk)
- **Checksums:** [SHA256SUMS.txt](https://github.com/akshay2255k/All-Connect/releases/latest/download/SHA256SUMS.txt)

### Highlights in v1.3.9
- **Security Hardening:** NTFS ACL lockdown on `audio_apo`, Authenticode verification on DLL upgrades, strict loopback peer checks, path-traversal protection across PC & Android storage browsers, and hardened HMAC/token/Firebase rules.
- **Native C++ & Engine Reliability:** Fixed COM refcounts/mutexes in `AllConnectVCam.dll`, credential cleanup & critical sections in `AllConnectUnlock`, double-destroy guard in `win32_window.cpp`, native Win11 HFP call audio preservation, and `HTTP 507`/chunked upload safety.
- **Updaters & Pack Store:** Pure-Dart streaming SHA-256 verification (eliminates `certutil` false positives), strict PE/APK header & checksum validation, atomic staging installs, and safe rollback.
- **UI & Light Mode Polish:** Full Dark/Light Liquid Glass contrast across Mobile & Windows, responsive `960x640` Windows dialogs, smoother 4K Cinema/Mirror touch gestures, race-free SMS/App Launcher/File Browser loading, and zero stale `material_ui` dependencies.

> Zero Python or SDK setup required on end-user PCs — the standalone Windows installer bundles the frozen engine (`AllConnectEngine.exe`), `cloudflared.exe`, Windows Credential Provider DLLs, and virtual webcam components automatically.

---

## Core Features

| Category | Capabilities |
| :--- | :--- |
| **Biometric PC Unlock** | Unlock both **Cold Boot** and **Lock Screen** on Windows 11 using your phone's fingerprint via `AndroidKeyStore` + native Session 0 Credential Provider V2 (`AllConnectUnlock.dll`) + DPAPI-protected credential vault. |
| **Smart Calls & Bluetooth** | Real-time laptop incoming call popup (**Answer**, **Decline**, **Ignore**), dynamic Windows Call Bar, automatic Bluetooth headset/earbuds WASAPI duplex routing, HFP/A2DP auto-reconnect, and seamless Phone ↔ PC call audio handoff. |
| **Notifications & OTP** | Live mirrored Android notifications with quick inline WhatsApp/SMS replies, one-click smart **Auto-OTP detection & copy** to the Windows clipboard, plus SMS Inbox & reply support. |
| **Clipboard & Links** | Encrypted two-way background clipboard sync (text & images) plus instant cross-device link handoff. |
| **Turbo File Transfer** | Ultra-fast LAN Wi-Fi and USB Turbo transfers with batch progress overlays, drag-and-drop uploads, and a full remote Phone File Browser + PC File Browser with image previews. |
| **Screen, Camera & Cinema** | Interactive low-latency **Phone Screen Mirroring**, wireless Touchpad/Keyboard + Presentation Remote (Touch Aim + Gyro Air Pointer), custom Macro Deck, **Phone-as-Webcam** (`AllConnectVCam.dll` for Zoom/Meet/Camera), and **VLC Direct 4K Cinema Stream** with lock-PC display-off battery saving. |
| **Global 5G Cloud Tunnel** | Encrypted automatic fallback via bundled `cloudflared` tunnel + zero-knowledge encrypted Firebase endpoint discovery when outside your home Wi-Fi. |
| **Design & Auto-Updater** | **Windows:** Default **Obsidian Minimal** dark glassmorphism + 6 distinct layout-adaptive themes.<br>**Android:** Liquid Glassmorphism **Light & Dark** themes with custom wallpaper (`bg-2.jpg`) and drag-and-drop Quick Controls organizer.<br>**Built-in Updater:** Live in-app update checker, progress downloader, and installer on both Windows and Android. |

---

## System Architecture

```mermaid
flowchart LR
    subgraph PC["Windows 11 PC"]
        WIN["windows_app (Flutter Desktop)"]
        ENG["pc_engine (AllConnectEngine.exe)"]
        SVC["AllConnectUnlockService (Session 0)"]
        CP["AllConnectUnlock.dll + AllConnectVCam.dll"]
        CF["Bundled cloudflared.exe"]

        WIN <-->|"Local TCP IPC (8767)"| ENG
        ENG <-->|"Windows COM / Shared Mem"| CP
        SVC <-->|"SYSTEM Named Pipe"| CP
        ENG <-->|"Local Loopback"| CF
    end

    subgraph NET["Encrypted Transport Layer (X25519 + AES-256-GCM)"]
        LAN["Local Wi-Fi WebSocket (8765) / HTTP (8766, 8768)"]
        USB["USB ADB Bridge"]
        BT["Bluetooth HFP / A2DP"]
        WAN["Global 5G Cloud WSS + Unlock LAN (8769)"]
    end

    subgraph PH["Android Device"]
        MOB["mobile_app (Flutter UI)"]
        KT["Kotlin Native Services\n(KeepAlive · Calls · Notifications · Keystore)"]
        MOB <-->|"MethodChannel"| KT
    end

    ENG <--> LAN
    ENG <--> USB
    ENG <--> BT
    CF <--> WAN
    SVC <-->|"LAN Port 8769"| WAN

    LAN <--> KT
    USB <--> KT
    BT <--> KT
    WAN <--> MOB
```

---

## First-Time Installation Guide

### 1. Windows 11 Setup
1. Download and launch [`AllConnect_Setup_v1.0.0.exe`](https://github.com/akshay2255k/All-Connect/releases/latest/download/AllConnect_Setup_v1.0.0.exe).
2. **SmartScreen Notice:** Because independent open-source releases do not use an expensive EV code-signing certificate yet, Windows Defender SmartScreen may display *"Windows protected your PC"*. Click **More info → Run anyway** (you can verify the file hash against [`SHA256SUMS.txt`](https://github.com/akshay2255k/All-Connect/releases/latest/download/SHA256SUMS.txt) anytime).
3. Approve the single **UAC Administrator prompt** during setup so the installer can configure Windows Firewall rules, auto-start tasks, the Biometric Unlock Windows Service, and Virtual Camera drivers cleanly.

### 2. Android Setup
1. Download [`AllConnect_v1.0.0.apk`](https://github.com/akshay2255k/All-Connect/releases/latest/download/AllConnect_v1.0.0.apk) on your Android phone (Android 7.0+).
2. When prompted, allow **Install unknown apps** for your browser or file manager.
3. **Google Play Protect Notice:** Because All Connect uses SMS, Call Management, Notification Listener, Storage, and optional Accessibility permissions for genuine cross-device features, Google Play Protect may warn or pause sideloaded installs on some devices. If blocked, temporarily toggle off **Play Protect scanning** in Google Play Store → Play Protect → Settings to complete installation, and turn Play Protect right back on immediately afterward.
4. *(If upgrading from an older local debug APK, uninstall the debug build once before installing this release-signed APK; future in-app updates will upgrade seamlessly in place.)*

### 3. Pair Your Devices
1. Connect both your Windows 11 laptop and Android phone to the same **Wi-Fi / Hotspot** and turn **Bluetooth ON** on both devices.
2. Walk through the built-in **Obsidian Minimal Setup Guide** in the Windows app until the live **60-second rotating QR code** appears.
3. Tap **Scan QR Code** in the mobile app, grant the requested companion permissions, and accept the one-time **Bluetooth Pair** confirmation dialog.

---

## Build From Source

Developers can clone the repository and inspect or rebuild every module using the unified build pipeline:

```text
All-Connect/
├── pc_engine/       # Python background engine, PyQt6 popups, VLC stream, Session 0 service, C++ DLLs
├── windows_app/     # Flutter Desktop Windows 11 application (6 themes, Onboarding Wizard)
├── mobile_app/      # Flutter + Kotlin Android companion app (Liquid Glassmorphism, Keystore)
├── installer/       # PyInstaller AllConnectEngine.spec & Inno Setup AllConnect.iss
├── docs/            # Obsidian Minimal download website (GitHub Pages) & Firebase security rules
└── build_release.ps1
```

Prerequisites on Windows 11: Python 3.11+ (`pc_engine/venv`), Flutter SDK, Android SDK / JBR (`keytool`), PyInstaller, and Inno Setup 6 (`ISCC.exe`).

```powershell
# Run the complete 4-stage standalone release build
powershell -NoProfile -ExecutionPolicy Bypass -File .\build_release.ps1
```

---

## Creator & Links

Developed by **Akshay K** (**Across**) with privacy, performance, and cross-device freedom at the core.

- **GitHub:** [https://github.com/akshay2255k](https://github.com/akshay2255k)
- **LinkedIn:** [https://www.linkedin.com/in/akshay-k-ai/](https://www.linkedin.com/in/akshay-k-ai/)
- **Instagram:** [https://www.instagram.com/akshaye_e_/](https://www.instagram.com/akshaye_e_/)

Licensed under the [MIT License](LICENSE).
