# Security Policy

## Security Architecture

**All Connect** is built around a **local-first, zero-trust** architecture so your personal notifications, clipboard, files, webcam frames, and Windows credentials remain under your direct control:

1. **Transport Encryption (X25519 + HKDF + AES-256-GCM):**
   - Pairing establishes an X25519 Diffie-Hellman shared secret per device and derives per-device AES-256-GCM session keys using HKDF.
   - All control messages, notifications, OTPs, clipboard payloads, and encrypted endpoint discovery packets are authenticated with AAD (`device_id`) and AES-256-GCM.
2. **Rotating Pairing Tokens & Clock-Skew Resilience:**
   - The Windows Setup Guide rotates pairing QR sessions every **60 seconds** (with a **120-second** server-side grace window so scans near rotation boundaries succeed without trusting stale codes indefinitely).
3. **Biometric Boot & Lock Screen Unlock Isolation:**
   - Windows sign-in credentials are verified via `LogonUserW`, encrypted at rest using Windows **DPAPI (`CRYPTPROTECT_LOCAL_MACHINE`)** with high-entropy salt, and stored in `C:\ProgramData\AllConnect\unlock\` with strict NTFS ACLs limited solely to `NT AUTHORITY\SYSTEM` and `BUILTIN\Administrators`.
   - Cryptographic challenge-response verification runs inside an isolated minimal Session 0 Windows Service (`AllConnectUnlockService`) listening strictly on RFC1918 private LAN subnets + loopback (port `8769`) — **never exposed** over the Global Cloud Tunnel.
   - Mobile private keys live inside hardware-backed **AndroidKeyStore** (`BiometricPrompt` + `CryptoObject`) using ECDSA P-256 with single-use 15-second nonces and brute-force lockout protection (3 failed attempts → 60s lockout).
4. **Encrypted Global Discovery & Camera Consent:**
   - When remote cloud sync is enabled, only AES-256-GCM encrypted endpoint metadata (`local_ip`, `port`, `global_ws_url`) is stored per `(pc_id, device_id)` in Firebase RTDB (`docs/firebase_security_rules.json` enforces root read/write lockdown).
   - Opening the phone camera remotely triggers an explicit confirmation prompt with **Allow / Reject** notification controls on the phone.

## Supported Versions

| Version | Supported |
| :--- | :---: |
| `1.0.x` | Yes |
| `< 1.0.0` | No |

## Reporting a Vulnerability

If you discover a security vulnerability in **All Connect**, please **do not disclose it publicly in regular issues or pull requests**. Instead:

- Report it privately via [**GitHub Security Advisories**](https://github.com/akshay2255k/All-Connect/security/advisories/new).
- Include clear reproduction steps, affected component (`pc_engine`, `windows_app`, `mobile_app`, or `unlock_cpp`), and platform/OS versions.

You will receive an acknowledgment as soon as possible, and verified fixes will be shipped in an expedited point release with credit (unless anonymity is preferred).
