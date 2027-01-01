# Changelog

All notable changes to **All Connect** are documented in this file.

Format inspired by [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), following [Semantic Versioning](https://semver.org/).

> **Future Release Policy:** Every future feature addition or change MUST update both the English and Malayalam sections in `windows_app/lib/about_view.dart` and `mobile_app/lib/screens/about_screen.dart` before pushing.

## [1.3.9] - 2027-01-01

### Security & Stability Hardening
- **Windows Privilege & DLL Security:** Locked down `C:\ProgramData\AllConnect\audio_apo` NTFS ACLs, enforced Authenticode verification on DLL upgrades (fallback to UAC setup when unsigned), validated trusted loopback peers on `/internal/unpair-cleanup`, and hardened `is_safe_pc_path()`, `verify_scoped_token()`, `verify_http_hmac()`, and Firebase `/devices/$pcId` security rules.
- **Native C++ Fixes:** Fixed COM lifecycle/shutdown refcounting and mutex handling in `AllConnectVCam.dll`; added `ReadExact()` loop, `ClearPendingCredentials()`, and process critical section guards in `AllConnectUnlock.dll` / `AllConnectUnlockSvcHost.exe`; added 24h pruning in `share_target.cpp`; fixed `DefWindowProc(hwnd, ...)` and double-`OnDestroy()` guard in `win32_window.cpp`.
- **PC Engine & Call Audio:** Preserved native Win11 HFP audio during active calls, fixed speaker/call routing state sync, added disk-space (`HTTP 507`) and dual-channel identity checks in file transfers, fixed chunked upload error handling, guarded `volume_booster.py` shared memory with `RLock`, and hardened `plugin_loader.py` against symlinks.
- **Android Native Hardening:** Enforced `isWithinStorageRoot()` path-traversal checks and bitmap recycling in `PhoneStorageHelper.kt`; added `AtomicBoolean` concurrency guard in `TurboTransferEngine.kt`; fixed `PhoneCompanionController.kt` Bluetooth profile checks; offloaded `PhoneCallMonitor.kt` contact queries off main thread; hardened MMS parsing/cap and `VolumeBoosterEngine.kt` call-state bypass & debounce.
- **Mobile & Windows Flutter Fixes:** Hardened `security_service.dart` (`resetOnError`, clock offset sync, strict packet validation), replaced `certutil` with pure-Dart streaming SHA-256 in Windows `update_service.dart`, enforced strict SHA-256 & PE/APK checks across both updaters, unified Light/Dark Liquid Glass contrast across all screens & dialogs, fixed `pc_screen_viewer_screen.dart` libmpv dispose/tap/drag/keyboard races, and made all Windows dialogs responsive for `960x640` minimum window size.

## [1.3.8] - 2027-01-01

### Added & Upgraded
- **Draggable Call Popup, Persistent Position & Ultra Mini-Pill Capsule:** Left-click drag & drop on both the Full Call Popup and the new `CallMiniPill` (`176×36 px`, obsidian glass capsule with pulsing amber/emerald status dot, truncated caller name, live `mm:ss` / `"Ring"` timer, and quick red End Call button) using a `>= 5px` drag-vs-click threshold. Positions save separately in `call_popup_prefs.json` and clamp to active monitor `rcWork` bounds across DPI/multi-monitor setups. Includes a `−` Collapse to Mini-Pill button without ending the call.
- **Honest Windows 11 HFP / Phone Link Diagnostics:** Classified `ensure_windows_hfp_connected()` with structured `status_code`, `label`, and `message` (`native_hfp_ready`, `windows_hfp_restricted`, `phone_link_conflict`, `bt_not_paired`, `phone_audio_only`). Stops falsely blaming Phone Link for Windows 11 `DeniedBySystem (status=3)` and updates the Windows Calls tab pill to a calm slate/amber/emerald status badge with accurate tooltip.
- **AI Dynamic `call_controls_visibility` Engine:** Auto-hides non-working PC audio route toggle, Transfer to PC, and Clear Voice DSP controls when PC Hands-Free is unavailable — showing only **Mute**, **Speaker (Loud)**, and **End Call** (plus Answer/Decline/Quick SMS when ringing), and auto-unhides when `native_hfp_ready` becomes available.
- **Real Android Call Mute & Speaker Confirmation:** Added `setCallSpeaker` (`AudioManager.setCommunicationDevice(TYPE_BUILTIN_SPEAKER)` on Android 12+ with `isSpeakerphoneOn` fallback) and real OS read-back for both mute and speaker (`muted`, `speaker_on`, `mute_supported`, `speaker_supported`) with automatic reset on call end.
- **AI App-Wide Optimizations:** SHA-256 hash-guarded reconnect sync deduplication for wallpaper, contacts, and call log (manual Refresh forces full sync); fullscreen/game-aware Ultra Mini-Pill auto-collapse; smart media auto-pause & conditional resume (`_ai_paused_media`); idle/lock/low-battery adaptive background check (`_is_low_power_background_mode`); duplicate call toast suppression; and contextual quick-reply SMS chip ranking (`rank_contextual_quick_replies`).

## [1.3.7] - 2026-12-28

### Fixed & Upgraded
- **Permanent Phone Screen Mirroring Fix & Local Wi-Fi Binary Stream:** Removed `android:noHistory="true"` from `ScreenPermissionHelperActivity`, added Android 14/15/16 `MediaProjectionConfig.createConfigForDefaultDisplay()` ("Entire Screen" default), fixed `finishSilently()` vs `startForeground()` race condition, added `ScreenCastService` crash guard, upgraded Local Wi-Fi screen mirroring to fast binary `/stream/phone_screen` WebSocket (eliminating double-Base64 lag), stabilized `Auto` tier to crisp 1440p/35fps (4K on demand), and fixed `maxDim`/`maxWidth` sync.
- **Windows Single-Instance Port `8765` Split-Brain Protection:** Added per-port Windows mutex + `SO_EXCLUSIVEADDRUSE` socket guard so multiple PC engine instances can never split-bind port `8765`, plus tighter portrait aspect-ratio clamping in Frameless Virtual Phone.
- **Permanent Android Recents-Swipe Persistence Fix:** Headless-first `ConnectionService.init()` in `main()`, `MainActivity.getCachedEngineId()` honoring `shouldDestroyEngineWithHost() = false`, `NativeBridge` zombie-engine eviction & lifecycle guard, and live notification status preservation.
- **Top-Level `Fix UPI Payment Block` Card (No Restart Needed):** Placed directly on the main Mobile Settings screen with live status pills, 1-Click `disableSelf()` OFF for Auto-Copy & Remote Control, direct Display Over Apps button, and 4-step GPay/PhonePe/Paytm guide.
- **Windows 11 `tel:` & `callto:` Dialer, Phone Link-Grade Calls & Call AI:** Zero-UAC `HKCU` + Inno Setup protocol registration, single-instance `WM_COPYDATA` URI forwarding with tray restore, real Caller Name/Number + Outgoing/Active Floating Call Popup, fixed `"realme"` headset filter, bundled WinRT Bluetooth/Calls + Sparse MSIX HFP Bridge (`AllConnectHfpBridge.exe`) + Phone Link conflict status pill, Strict Call-Time BT Lock, Call AI Clear Voice DSP & Contextual SMS Reply, and cleaned Calls tab.
- **Universal All-Laptop & All-Phone OEM/Hardware AI Auto-Optimization & Cloudflare Watchdog Fix:** Real hardware/OEM detection across Windows laptops/desktops and Android OEMs with dynamic feature Hide/Unhide, Adaptive Glass Blur gating, DPI-safe Virtual Phone clamping, and local `cloudflared --metrics` `/ready` watchdog probes.

## [1.3.6] - 2026-12-27

### Fixed & Upgraded
- **Permanent Android Recents-Swipe Persistence Fix:** Headless-first `ConnectionService.init()` in `main()`, `MainActivity.getCachedEngineId()` honoring `shouldDestroyEngineWithHost() = false`, `NativeBridge` zombie-engine eviction & lifecycle guard, and `KeepAliveService`/`BootReceiver` live status preservation with bounded `PARTIAL_WAKE_LOCK`.
- **Top-Level `Fix UPI Payment Block` Card (No Phone Restart Needed):** Moved directly onto the main Mobile Settings screen with live status pills (`Auto-Copy`, `Remote Control`, `Display over other apps`), **1-Click OFF** via Android's official `disableSelf()` API, direct `Display Over Apps` shortcut, and a clear 4-step GPay/PhonePe/Paytm unblock guide without duplicate Master controls.
- **Windows 11 `tel:` & `callto:` Dialer Integration:** Zero-UAC auto-registration (`HKCU` + `OpenWithProgids` + `RegisteredApplications` + Inno Setup `[Registry]`), Win32 single-instance mutex + `WM_COPYDATA` URI forwarding with hidden/tray window restore, and automatic Calls tab pre-fill for 1-click dialing from any browser or app.
- **Phone Link-Grade Calls, Caller Identity, Call AI & Bluetooth Lock:** Real-time Caller Name & Number extraction from Android dialer notifications, Outgoing & Active Floating Call Popup with live timer and controls, fixed `"realme"` smartphone vs headset audio filter, bundled WinRT Bluetooth/Calls namespaces + upgraded Sparse MSIX HFP Bridge (`AllConnectHfpBridge.exe`) + Phone Link conflict status pill, Strict Call-Time Bluetooth Lock (zero A2DP drops during calls), Call AI (Clear Voice DSP, BT Call-Shield, Contextual 1-Click SMS Reply, ML Unknown/Spam Tag, Missed-Call Callback Reminder, Call Privacy Mask, Auto Media Pause/Resume), and cleaned Windows Calls tab (`Auto AI` and `Virtual Phone` removed).
- **Universal All-Laptop & All-Phone OEM/Hardware AI Auto-Optimization:** Real Windows OEM/GPU/RAM/Battery/DPI/Audio-Stack detection (HP, Acer, MSI, Dell, Lenovo, ASUS, Desktops) and Android OEM/ROM/5G/Telephony/Sensor/RAM detection (ColorOS, OxygenOS, HyperOS/MIUI, OneUI, Funtouch, Stock Android) with dynamic feature Hide/Unhide, Adaptive Glass Blur gating, DPI-safe Virtual Phone clamping, and core polling/diffing optimizations.
- **Cloudflare Tunnel Watchdog Fix:** Replaced DNS-sensitive public polling with local `cloudflared --metrics` `/ready` health probes, 60s startup grace period, and network-switch debounce to eliminate false restart loops.

## [1.3.5] - 2026-12-26

### Added & Upgraded
- **Zero-Update Dynamic Additional Store:** Live remote `packs/catalog.json`, Dynamic Mount Slots (`ui_schema.json`), Windows runtime `plugin_loader.py`, Mobile Universal Action Engine, and clean `Self Boost` placement (Bottom Bar on Windows / Quick Controls on Mobile) with the untouched `v1.2.9` PC Volume Booster engine (`v4.1.0`) and upgraded Mobile Volume Booster.
- **True 4K Ultra-HD Frameless Virtual Phone:** Per-monitor High-DPI 4K/2K/1080p/720p/Auto AI mirroring, Android-Studio-style frameless phone chassis with 7-second hover controls (timer cancels on control-strip hover) and official All Connect taskbar/window icon, plus stay-in-app translucent screen permission helper (`ScreenPermissionHelperActivity`).
- **Adaptive Master AI + 10 On-Device ML Modules (PC & Phone):** Auto Game Mode (PC & Phone auto-suspend/resume), 15% Phone Battery Auto Master-OFF, Two-Way Battery Health Alerts (Phone `20% | 75/80/85/90/100%`, Laptop `20% | 70/80/90/100%`), 4G-only Data Saver (5G NR unrestricted), Smart Power 4K ↔ 1080p profile, Auto Screen-Share Privacy Shield (OBS/Game Bar/Zoom/Meet/Teams/Discord), Smart Link & File Action Assistant, Media Auto-Handoff on calls, 60s OTP Clipboard Auto-Clear, Weekly Storage Auto-Cleaner, and Settings `Performance` controller (`Quiet / Balanced / Performance / AI Auto`).
- **Core Stability, Security & UI Overhaul:** All 265+ audit fixes (`unlock_service.py` LPE hardening, Zero-Lag PC engine, Recents swipe persistence via `AlarmManager`, exact Mute vs DND logic, Companion Panel Phone-Logo toggle + strict Game Mode block, consolidated `Background Sync & Permissions` with restored UPI Payment Unblock & Android 13–16 Restricted Settings guide, dedicated `Adaptive AI`, `Device Details`, and `Themes` dialogs, Animated Blue Wi-Fi, Live Dual-SIM Signal, Offline BT Instant Hotspot, `Ctrl+Alt+P` Touchpad+Mouse, and Mobile Light Liquid Glass theme).

## [1.2.9] - 2026-12-24

### Fixed & Upgraded
- **Rock-Solid 24/7 Connection & Sleep/Resume Recovery:** Fixed WebSocket socket-generation races (`connection_service.dart`, `server.py`), added `KeepAliveService` wake/screen-on reconnect recovery, and eliminated false LAN/Cloud disconnect loops.
- **Volume Booster `v4.1.0` & Universal OEM Audio Restoration:** Added `oem_audio_original_backup.json` pristine snapshot + atomic restore (`register_audio_apo.ps1` / `unregister_audio_apo.ps1`), restarted `RtkAudioUniversalService` cleanly on uninstall/off, and kept `packs/` 100% cloud-only (zero bundling).
- **Laptop/Earphone Call Audio & Audio Route:** Prevented Bluetooth earbuds from being mistaken for phone HFP (`call_audio.py`), added clean HFP/earphone routing and fallback rollback (`server.py`), and fixed Android SCO/earpiece restoration.
- **Companion Side Panel & Multi-App Polish:** Fixed IPC actions (`send_clipboard_to_phone`, `send_files`, `ring_phone`, `set_dnd`, `phone_screen_input`, `cleanup_multi_app`), added `B64:` UTF-8 pipe framing, fullscreen foreground detection, ADB virtual display restoration, and letterbox-accurate touch mapping.
- **Security, 2-Way Unpair & Bilingual UI Polish:** Enforced `is_safe_pc_path()` across PC file browser handlers, added full 2-way unpair cleanup, unified `set_toggle` / `clear_notifications` sync, and polished Malayalam/Hindi/Emoji notification popups and About pages.

## [1.2.8] - 2026-12-24

### Fixed & Upgraded
- **Laptop/Earphone Phone Call Audio & Mic Routing:** Fixed Windows 11 AMD/Realtek Bluetooth HFP endpoint matching (`call_audio.py`), added Bluetooth HFP wake + `transfer_to_phone` rollback on `answer_on_pc`/`switch_to_pc` failure to prevent dual-silence (`server.py`), and fixed Android `OFFHOOK` SCO routing and `clearBluetoothCallRoute` earpiece restoration (`PhoneCallMonitor.kt`, `PhoneCompanionController.kt`).
- **Acer TrueHarmony™ & Universal OEM Audio Protection:** `register_audio_apo.ps1` now ignores stale `DisableProtectedAudioDG=1` when capturing pristine OEM snapshots, and `unregister_audio_apo.ps1` cleanly deletes `DisableProtectedAudioDG`, verifies `SysFx` enabled, and restarts OEM audio services (`RtkAudioUniversalService`, `DtsApo4Service`, `DolbyDAXAPI`, etc.).
- **AI Clarity Ultra Pro (`v4.0.0` Cloud Pack):** Upgraded `AllConnectAudioAPO.dll` and Android `VolumeBoosterEngine.kt` with upward quiet-dialogue loudness riding, 290 Hz anti-mud cut, 2.4 kHz vocal clarity, 6.4 kHz de-esser, 9.6 kHz air shelf, and Mid/Side stereo soundstage widening.
- **Malayalam / Hindi / Emoji Notification Popups:** Fixed Windows `cmd.exe` stdin pipe corruption on `&`, `+`, `*`, and non-ASCII text via `B64:` UTF-8 JSON framing (`notification_popup.py`), prioritized `Nirmala UI` font stack, and enforced `Qt.TextFormat.PlainText`.
- **Companion Side Panel Live ON/OFF State & Cleanups:** Added live `Panel ON` / `Panel OFF` header pill and Settings badge (`windows_app/lib/main.dart`), replaced Phone Screen app audio slider with a quick **Audio Route** button, removed `screen_audio.py` and broken Offline BT RFCOMM Hotspot, and updated Bilingual English/Malayalam About pages.

## [1.2.7] - 2026-12-23

### Added & Upgraded
- **Adaptive AI Device Auto-Configurator (`adaptive_ai.py`):** Offline <1% CPU hardware, OS, OEM ROM, RAM tier, sensor, Bluetooth, VLC, and ADB auto-profiler with automatic stream tuning, sensor fallback, OEM-specific Quick Settings keywords, and Settings Re-Scan cards on both Windows and Android.
- **Desktop Companion Mini Side Panel (`companion_panel.py`, `Ctrl + Alt + A`):** Right-edge liquid glass drawer with live phone telemetry, clickable quick toggles, recent notifications with PNG logos, inline replies, 2-way dismiss, SMS snippet, clipboard sync, and drag-and-drop file sending (auto-skips fullscreen apps & VLC Cinema).
- **Multi-App Streaming (`multi_app.py`):** Virtual Display primary mode (ADB / Wireless Debugging on Android 11+) with automatic zero-setup Standalone Pop-Out App Window fallback.
- **Malayalam / Hindi / Emoji Notifications & 2-Way Dismiss Sync:** Strict UTF-8 + `Segoe UI` / `Nirmala UI` / `Segoe UI Emoji` / `Segoe UI Symbol` rendering, 6 built-in 128×128 PNG logos (`pc_engine/assets/notif_icons/`), per-package `app_icon_cache`, and bidirectional notification dismiss sync.
- **Screen Mirror App Audio Streaming:** Captures Android 10+ media/game/app audio (`AudioPlaybackCaptureConfiguration`) over `/stream/phone_audio` (`screen_audio.py`) with Mute/Volume controls in Windows.
- **SMS Emoji Picker, Group Chat & MMS Preview/Send:** Added Windows Emoji Picker, MMS thread/image/GIF preview, and `SmsManager.sendMultimediaMessage()` support.
- **Clickable Wi-Fi / Bluetooth / Hotspot Toggles & Offline BT Instant Hotspot:** Clickable status bar pills on Windows plus offline Bluetooth RFCOMM Instant Hotspot trigger + `netsh wlan connect`.
- **AI Volume Booster v3.0.0 (900% PC / 500% Phone) & Universal OEM Audio Protection:** Cloud-only pack (`packs/volume_booster/v3.0.0/`) with immutable OEM registry snapshot & restore (`oem_audio_original_backup.json`).
- **Phone Screenshot → Laptop Clipboard Sync & Complete Bilingual About Pages:** Instant zero-bounce screenshot sync plus 33-feature English/Malayalam About pages with tiny top language switch.

## [1.2.6] - 2026-12-23

### Added & Upgraded
- **Self-Contained Native Windows Audio Engine (`AllConnectAudioAPO.dll` — Zero Third-Party Apps):** Replaced Equalizer APO completely with our own signed 64-bit Windows Audio Processing Object (`AllConnectAudioAPO.dll`, COM aggregation compliant, < 1 ms shared-memory control via `Global\AllConnectAudioBoostMem`) inside the cloud-only `volume_booster` `v2.0.0` pack (`110,313` bytes). Verified live inside Windows 11 `audiodg.exe` (`48 kHz` stereo, `PROCESSED_FRAMES=98400`, clean backup & restore on uninstall).
- **Ultra-Premium AI Clarity DSP (Laptop 400% & Phone 300%):** Windows APO adds adaptive smart RMS loudness, 80 Hz speaker-protection HPF, 3-band Linkwitz-Riley multiband dynamic compressor, psychoacoustic vocal clarity + dynamic de-harsher, and 2.5 ms look-ahead brickwall soft limiter (`-0.3 dBFS`). Android `VolumeBoosterEngine` upgraded to 10-band Pre-EQ, 4-band adaptive MBC (`+2.5 dB` makeup), 4-band Post-EQ, and `-0.4 dB` brickwall limiter. Setup button hides permanently once active.
- **Phone Settings `ADDITIONAL` Section:** Moved **Additional Features** out of *Security & Device* into its own dedicated **`ADDITIONAL`** section directly below **Master Power Control**.

### Fixed
- **Unbreakable Wi-Fi, Mobile Hotspot & Global Cloud Reconnection:** Always probes LAN with fast `750ms` timeout on cellular/hotspot (never skips LAN), verifies hotspot reachability before tearing down LAN sockets on cellular callbacks, auto-recovers stuck Boot Unlock state when port `8765` responds alongside `8769`, eliminates stale-gen/timed-out socket leaks with `expectedGen` and `.then()` cleanup, widens watchdog to `30s` and heartbeat probes to `5000ms` with channel-identity guards, respects `Retry in Xs` rate limits, rejects reserved `trycloudflare.com` hosts (`api`, `www`, `dash`, `status`, `update`, `argotunnel`, or non-hyphenated subdomains) on both PC and phone, adds a `25s` tunnel startup watchdog, runs `_network_sync_loop` every `5s` without overwriting Firebase `global_url` with `""`, separates `http_rate_limiter` from WS `rate_limiter` (`HMAC_SKEW_SECONDS = 180`), and restricts `directPollRunnable` clipboard polling to foreground in `KeepAliveService.kt` with `onLinkPropertiesChanged`.

## [1.2.5] - 2026-12-22

### Fixed & Upgraded
- **Unbreakable 24/7 Connection & Auto-Reconnect:** Guarded stale socket `onError`/`onDone` callbacks with `identical(_channel, channel)`, removed stale-generation `_closeSocketOnly()` calls, added `pingInterval = 15s` and `6s` Cloud WS connect timeout, refreshed active transport before skipping LAN probes, handled VPN transport (`TRANSPORT_VPN`), eliminated duplicate `ACTION_START` & reconnect tick loops, tolerated minor clock drift (`180s`) without rate-limit bans, and added IPC error replies & dead-socket pruning on the PC server.
- **Zero-Blink Windows UI & Additional Features Store Polish:** Added dedicated `_packsUiTick` notifier so `WindowsSelfVolumeBoostCard` never rebuilds/blinks on 2-second polls, only bumped `_mediaUiTick` when media values actually change, moved Android pack storage to persistent `filesDir`, added `threading.Lock` + `is_relative_to()` zip-slip guard in `additional_packs.py`, cached mobile Self Boost slot state, and wrapped `showPowerSheet` in `ListenableBuilder`.
- **Real Phone 300% & Laptop 400% AI Volume Booster:** Raised Android `LoudnessEnhancer` ceiling to `+1500 mB` (`+15 dB`) with stereo peak-only `DynamicsProcessing` (fixing MBC attenuation cancelling boost), official `ACTION_OPEN/CLOSE_AUDIO_EFFECT_CONTROL_SESSION` tracking + `USAGE_MEDIA`/`USAGE_GAME` filtering on a dedicated executor; added `Device: all`, `apo_writable`/`apo_ready` checks, reliable `setup_equalizer_apo.ps1` with `apo_setup.log`, and permanent auto-hide of the Admin setup button once the system audio engine is active.

## [1.1.4] - 2026-12-22

### Added
- **Additional Features Store (Cloud-Only, Zero Install Bloat):** Added the **Additional** tab in Windows (`index 7`) and **Settings → Additional Features** on Android with **Available Features** / **Downloaded Features** sections, **Where to Access** detail cards, live HTTPS cloud download progress with SHA-256 verification, and full-space **Uninstall** cleanup.
- **Volume Booster Pack (`v1.0.0`, Separate Cloud Download):** Download `volume_booster_pack.zip` (`1,919` bytes) directly from GitHub on demand to self-boost **Phone** background audio up to **300%** (`LoudnessEnhancer` + `DynamicsProcessing` multi-band limiter & clarity EQ) and **Laptop** background audio up to **400%** (Equalizer APO live DSP with `70 Hz` HPQ speaker protection, vocal clarity EQ, harsh-treble taming, and soft-limiter headroom).

### Fixed
- **Connection Drops & Stuck Reconnects:** Added `12s` staleness watchdogs for `_isConnecting` and `_handlingNetworkSwitch`, hard timeout on Firebase gateway reads, bounded `[2, 4, 8, 15]` reconnect backoff, `20s` background health-probe ticks in `KeepAliveService`, `2.5s` resume heartbeat checks, and `ping_interval=20, ping_timeout=25` on the PC server.
- **Phone Screen → PC Touch & Navigation Control:** Switched the Windows Phone Screen preview to `BoxFit.contain` with exact rendered-image rectangle coordinate mapping (ignoring outer letterboxing), bumped Android tap stroke duration to `75ms` clamped to `[1, size-2]`, added `GestureResultCallback` logging/latch reporting, and guaranteed `performGlobalAction` executes on the main UI thread.
- **Cleaner PC Notifications Tab:** Removed the duplicate inline Phone Media card from the Notifications workspace while preserving the bottom Media Controller dialog.

## [1.1.3] - 2026-12-21

### Added
- **Native Windows 11 Share Sheet Integration (`windows.shareTarget`):** Added a C++/WinRT Share Target handler (`AllConnectShareTarget.exe`) and signed Sparse MSIX package (`AllConnectShareTarget.msix`) so **All Connect** appears natively inside the Windows 11 **Share** menu for single/multi-file transfers, photos/bitmaps, web links (`send_link` -> phone URL open/clipboard), and plain text (`send_text`), integrated into `system_setup.py` and Inno Setup.

### Fixed & Hardened
- **Bulletproof Android & Windows In-App Updater:** Added download size (`> 5 MB`), header (`PK\x03\x04` / `MZ`), and `SHA256SUMS.txt` verification via `cryptography` (Android) and `certutil` (Windows), pre-checked `canRequestPackageInstalls()` with direct `ACTION_MANAGE_UNKNOWN_APP_SOURCES` launch, stopped `KeepAliveService` off the UI thread (`350ms`), switched Android APK installation to `PackageInstaller.Session` with explicit `RECEIVER_NOT_EXPORTED` `BroadcastReceiver` status forwarding + `FileProvider` fallback so installs never hang, and killed `AllConnectShareTarget.exe` during Windows upgrades.

## [1.1.2] - 2026-12-18

### Added
- **Phone Media & Volume Control from Laptop:** Control active phone media playback (`Play/Pause`, `Previous`, `Next`, Now Playing metadata via `MediaSessionManager`), smooth `Media` and `Ring` volume sliders, Quick Media Mute, and `Normal` / `Vibrate` / `Silent` ringer modes directly from Windows over both Local Wi-Fi and Global Cloud, with live updates inside the Windows Media dialog (`ValueNotifier`).
- **Live Active Call Audio Selector:** Added an interactive `Audio: <Active Device / BT Headset>` selector in the Windows Active Call Bar backed by dynamic CoreAudio default endpoint & Bluetooth headset routing.

### Fixed
- **Local Wi-Fi Detection & Disconnect/Reconnect Stability:** Deduplicated Android `NetworkCallback` transport/handle changes, raised LAN handshake probe timeouts (`1500ms`/`1200ms`) and dead-socket heartbeat thresholds (`25s`), verified `profile=any` Windows Firewall rules for Public Wi-Fi networks, and synced dynamic `local_ips` across `welcome`, `auth_ok`, and `heartbeat_ack` for fast Cloud-to-LAN recovery.
- **Global Cloud Speed & Phone-to-PC Mirroring:** Disabled redundant WebSocket compression on both PC and phone, added binary `/stream/phone_screen` JPEG streaming with 2-frame `"a"` ack backpressure, coalesced touchpad/scroll/laser inputs at ~45Hz, preserved stream dimensions on Accessibility hints, and ensured clean stream reset on disconnect.
- **Messages (SMS Inbox) & Permissions:** Raised Windows SMS IPC timeouts (`16s`), batched contact name resolution, fixed null cursor/column handling and OEM privacy detection (`permission_missing`), capped threads/messages safely (`60` threads / `300` messages), added a phone notification permission prompt, and auto-refreshed active conversations after send.
- **Permanent Bluetooth & Call Audio Reliability:** Eliminated background A2DP/RFCOMM polling churn with exponential backoff, routed laptop-placed calls (`place_call`) to PC audio by default with VoLTE retries (`900ms`/`2400ms`), prevented PortAudio `_terminate`/`_initialize` mid-call crashes, filtered Bluetooth headsets out of phone HFP fallback, and explicitly bundled `call_audio` in `AllConnectEngine.spec`.
- **Touch/Nav, Background App Launcher & Universal Input:** Added tap-to-allow Screen Cast notification prompt for background consent, UI-thread Accessibility virtual cursor overlays, Android 14/15 `MODE_BACKGROUND_ACTIVITY_START_ALLOWED` PendingIntent launch support with overlay contexts, and 64-bit `GetModuleHandleW` + synced Ctrl/Alt modifier tracking for `Ctrl+Alt+P` / `Ctrl+Alt+Esc`.

## [1.1.1] - 2026-12-18

### Fixed
- **Power & Lock Controls (LAN & Cloud):** Fixed 64-bit Windows `WTSQuerySessionInformationW` (`WTSINFOEXW` `SessionFlags`) offset causing `pc_locked` to misreport `True` when unlocked, switched `sleep` from `rundll32.exe` to Win32 `powrprof.SetSuspendState(False, False, False)`, added delayed lock-state re-verification (`0.5s` / `1.8s`), prevented ack hijacking on `_powerAckCompleter`, enabled the Unlock Screen tile offline when Boot Unlock is ready, and surfaced server feedback SnackBars on all power actions.
- **Biometric Unlock Reliability & Security:** Redacted `hmac_device_ids`, `enrolled_device_ids`, and `vault_ready` from tunneled/non-local `/health` responses in `AllConnectUnlockService`, synced non-secret status via `unlock_meta.json` for non-admin queries, terminated stale port `8769` listeners during setup/uninstall, bypassed HTTP proxies on `127.0.0.1` loopback calls, auto-enabled `remote_pc_unlock` on upgrade when a vault exists, added 1-click **"Sync Unlock Keys (Admin)"** in Windows Settings, allowed `BIOMETRIC_STRONG | BIOMETRIC_WEAK` fallback in `verifyBiometricOnly()`, and continued across `0`/`404`/`5xx` candidates.
- **VLC 4K Cinema Smoothness:** Verified inbound firewall rule for port `8768`, enforced `Connection: close` without cancelling concurrent `206` range probes, routed LAN playback directly through port `8768` with `_activeLanIp` host rewrite and `400ms` port `8768` reachability fallback to gateway `:8765`, initialized `VideoController` before `NativePlayer` overrides (`mediacodec,mediacodec-copy,auto-safe`, `48 MB` buffers, `vd-lavc-fast`, `framedrop=vo`, `video-sync=audio`), and tightened `_vlcErrorSub` recovery.
- **Instant LAN ↔ Global Cloud Auto-Switching:** Added startup active transport detection (`getActiveNetworkTransport`), reduced `KeepAliveService` network debounce to `200ms`, queued rapid switch events, short-circuited cellular/offline LAN probes, superseded stale connect attempts via `_connectGen`, and tightened heartbeat (`5s` interval / `12s` timeout) + `6s` Wi-Fi return probe.
- **Installer, Quick Controls & In-App Updater:** Removed `'file_transfer'` from Mobile Quick Controls (keeping Share Sheet, PC File Browser & live transfer banners intact), terminated `cloudflared.exe` in Inno Setup, paused & resumed `KeepAliveService` around Android APK updates, added a **"Download in Browser"** fallback, and formatted release notes cleanly without raw Markdown/HTML symbols.

## [1.1.0] - 2026-12-18

### Added
- **Unified Cloud Gateway v2:** Consolidated WebSocket control, binary screen mirroring (`/stream/mirror`), webcam uplink (`/stream/webcam`), HTTP 206 file downloads/uploads, and 4K cinema streaming on port `8765` and the Cloudflare TLS tunnel with strict HMAC-SHA256 + timestamp + anti-replay nonce authentication on both LAN and Global 5G.
- **Global Fingerprint Lock & Pre-Login Boot Unlock:** Added remote Windows unlock over the Cloudflare tunnel (`/unlock` proxy when signed in, plus automatic pre-login boot tunnel in Session 0 `AllConnectUnlockService`), paired-device HMAC vault sync, parallel `:8769` LAN race, and real-time `pc_locked` state synchronization.
- **Self-Healing Tunnel & Auto LAN ↔ Cloud Switch:** Added Firebase SSE + RTDB isolated `/devices/<pc_id>` gateway sync, instant reconnect on tunnel rotation, automatic background LAN ↔ Global switching, and `Unpair`-safe cleanup.
- **Global Files, Screen Mirroring & Webcam:** Upgraded Global transfers to streaming HTTP `206` range downloads and chunked/fixed uploads with upload backpressure, and added binary `/stream/mirror` + `/stream/webcam` sockets with RTT acks and adaptive quality scaling.
- **Lossless 4K Cinema & Single Lock ↔ Unlock Toggle:** Unified HTTPS tunnel cinema streaming (`/cinema/stream/<media_id>`, `/cinema/sub/<idx>`) using 4-hour scoped tokens (`ttl=14400`), 8 MB probe protection, auto-recovery on 5G handoff, and a single contextual **Lock Screen ↔ Unlock Screen** toggle button.

### Fixed
- Resolved Cloudflare loopback rate-limiter self-DoS via `effective_client_ip()` (`CF-Connecting-IP` / `X-Forwarded-For`), chunked POST body parsing in `AllConnectUnlockService`, boot tunnel stdout pipe deadlock, `toHttpBaseUrl()` `wss://`/`ws://` substring offsets, and Windows-only `100-continue` / Unicode filename decoding.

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
