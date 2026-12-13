"""
All Connect Admin Setup & Vault Tool for Remote Biometric PC Unlock.

Run as Administrator to:
1. Verify & store Windows account credentials DPAPI-encrypted (CRYPTPROTECT_LOCAL_MACHINE).
2. Import pending/paired phone ECDSA P-256 public key into C:\\ProgramData\\AllConnect\\unlock\\unlock_devices.json.
3. Toggle remote_pc_unlock in C:\\ProgramData\\AllConnect\\unlock\\unlock_config.json.
4. Enforce strict NTFS ACLs (SYSTEM + Administrators only; zero Users access).
"""

from __future__ import annotations

import argparse
import ctypes
from ctypes import wintypes
import getpass
import json
import os
from pathlib import Path
import socket
import subprocess
import sys

from app_paths import get_data_dir
from unlock_service import UNLOCK_VAULT_DIR, dpapi_protect_machine


BASE_DIR = get_data_dir()
STAGING_ENROLL_FILE = BASE_DIR / "unlock_enrollment_staging.json"


def is_admin() -> bool:
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def verify_windows_credentials(domain: str, username: str, password: str) -> bool:
    """Verifies local/domain Windows login credentials using Win32 LogonUserW."""
    adv = ctypes.WinDLL("advapi32", use_last_error=True)
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    adv.LogonUserW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.LPCWSTR,
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.HANDLE),
    ]
    adv.LogonUserW.restype = wintypes.BOOL
    k32.CloseHandle.argtypes = [wintypes.HANDLE]

    LOGON32_LOGON_INTERACTIVE = 2
    LOGON32_PROVIDER_DEFAULT = 0
    h_token = wintypes.HANDLE(0)
    dom_arg = domain.strip() or "."
    ok = adv.LogonUserW(
        username,
        dom_arg,
        password,
        LOGON32_LOGON_INTERACTIVE,
        LOGON32_PROVIDER_DEFAULT,
        ctypes.byref(h_token),
    )
    if ok and h_token.value:
        k32.CloseHandle(h_token)
        return True
    return False


def ensure_secure_vault_dir(vault_dir: Path = UNLOCK_VAULT_DIR) -> None:
    vault_dir.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "icacls",
            str(vault_dir),
            "/inheritance:r",
            "/grant:r",
            "NT AUTHORITY\\SYSTEM:(OI)(CI)F",
            "/grant:r",
            "BUILTIN\\Administrators:(OI)(CI)F",
        ],
        check=False,
        capture_output=True,
    )


def save_credentials_to_vault(
    domain: str,
    username: str,
    password: str,
    vault_dir: Path = UNLOCK_VAULT_DIR,
) -> Path:
    ensure_secure_vault_dir(vault_dir)
    payload = json.dumps(
        {
            "domain": domain,
            "username": username,
            "password": password,
        },
        ensure_ascii=False,
    ).encode("utf-8")
    encrypted = dpapi_protect_machine(payload)
    vault_file = vault_dir / "unlock_vault.bin"
    vault_file.write_bytes(encrypted)
    return vault_file


def save_config(enabled: bool, vault_dir: Path = UNLOCK_VAULT_DIR) -> None:
    ensure_secure_vault_dir(vault_dir)
    cfg_file = vault_dir / "unlock_config.json"
    existing = {}
    if cfg_file.exists():
        try:
            existing = json.loads(cfg_file.read_text(encoding="utf-8"))
        except Exception:
            existing = {}
    existing["remote_pc_unlock"] = bool(enabled)
    if not existing.get("pc_id"):
        existing["pc_id"] = socket.gethostname()
    cfg_file.write_text(json.dumps(existing, indent=2), encoding="utf-8")


def apply_device_enrollment(
    device_id: str,
    device_name: str,
    public_key_spki_b64: str,
    vault_dir: Path = UNLOCK_VAULT_DIR,
) -> None:
    ensure_secure_vault_dir(vault_dir)
    dev_file = vault_dir / "unlock_devices.json"
    data = {"devices": {}}
    if dev_file.exists():
        try:
            data = json.loads(dev_file.read_text(encoding="utf-8"))
        except Exception:
            data = {"devices": {}}
    if not isinstance(data.get("devices"), dict):
        data["devices"] = {}
    data["devices"][device_id] = {
        "device_name": device_name,
        "public_key_spki_b64": public_key_spki_b64,
    }
    dev_file.write_text(json.dumps(data, indent=2), encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="All Connect Biometric Unlock Admin Setup")
    parser.add_argument("--apply-enroll", type=str, default="", help="Path to staging JSON")
    parser.add_argument("--install-vault-blob", type=str, default="", help="Path to DPAPI-protected vault blob")
    parser.add_argument("--clear-vault", action="store_true", help="Remove saved DPAPI vault")
    parser.add_argument("--set-enabled", type=str, default="", help="true or false")
    parser.add_argument("--status", action="store_true", help="Show enrollment status")
    args = parser.parse_args()

    if args.status:
        cfg = UNLOCK_VAULT_DIR / "unlock_config.json"
        devs = UNLOCK_VAULT_DIR / "unlock_devices.json"
        vault = UNLOCK_VAULT_DIR / "unlock_vault.bin"
        print(f"Vault exists   : {vault.exists()}")
        print(f"Config exists  : {cfg.exists()}")
        print(f"Devices exists : {devs.exists()}")
        return 0

    if not is_admin():
        print("[ERROR] Please run this script from an Administrator terminal!")
        return 1

    if args.clear_vault:
        vault = UNLOCK_VAULT_DIR / "unlock_vault.bin"
        if vault.exists():
            vault.unlink()
        try:
            meta = UNLOCK_VAULT_DIR.parent / "unlock_meta.json"
            meta.write_text(json.dumps({"credentials_saved": False}), encoding="utf-8")
        except Exception:
            pass
        print("[OK] Removed DPAPI credential vault.")
        return 0

    if args.install_vault_blob:
        blob_path = Path(args.install_vault_blob)
        if not blob_path.is_file():
            print(f"[ERROR] Vault blob not found: {blob_path}")
            return 1
        ensure_secure_vault_dir(UNLOCK_VAULT_DIR)
        vault_file = UNLOCK_VAULT_DIR / "unlock_vault.bin"
        vault_file.write_bytes(blob_path.read_bytes())
        try:
            blob_path.unlink()
        except Exception:
            pass
        try:
            meta = UNLOCK_VAULT_DIR.parent / "unlock_meta.json"
            meta.write_text(json.dumps({"credentials_saved": True}), encoding="utf-8")
        except Exception:
            pass
        save_config(True)
        print(f"[OK] DPAPI Machine Vault saved: {vault_file}")
        return 0

    if args.apply_enroll:
        p = Path(args.apply_enroll)
        if not p.exists():
            print(f"[ERROR] Staging file not found: {p}")
            return 1
        st = json.loads(p.read_text(encoding="utf-8"))
        apply_device_enrollment(
            str(st["device_id"]),
            str(st.get("device_name", "Android Phone")),
            str(st["public_key_spki_b64"]),
        )
        print(f"[OK] Enrolled phone '{st.get('device_name')}' ({st['device_id']}) for unlock.")
        return 0

    if args.set_enabled in ("true", "false"):
        save_config(args.set_enabled == "true")
        print(f"[OK] remote_pc_unlock set to {args.set_enabled}")
        return 0

    # Interactive Credential Enrollment Flow
    print("====================================================")
    print("  All Connect Biometric PC Unlock — Vault Setup")
    print("====================================================")
    default_user = os.environ.get("USERNAME", "")
    default_dom = os.environ.get("USERDOMAIN", ".")
    domain = input(f"Windows Domain [{default_dom} or .]: ").strip() or "."
    username = input(f"Windows Username [{default_user}]: ").strip() or default_user
    password = getpass.getpass("Windows Login Password (masked): ")
    if not password:
        print("[ERROR] Password cannot be empty.")
        return 1

    print("Verifying Windows account via LogonUserW...")
    if not verify_windows_credentials(domain, username, password):
        print("[ERROR] Windows credential verification FAILED! Vault not modified.")
        return 1

    vault_file = save_credentials_to_vault(domain, username, password)
    del password
    save_config(True)
    print(f"[OK] DPAPI Machine Vault saved: {vault_file}")

    if STAGING_ENROLL_FILE.exists():
        try:
            st = json.loads(STAGING_ENROLL_FILE.read_text(encoding="utf-8"))
            if st.get("device_id") and st.get("public_key_spki_b64"):
                apply_device_enrollment(
                    str(st["device_id"]),
                    str(st.get("device_name", "Android Phone")),
                    str(st["public_key_spki_b64"]),
                )
                print(f"[OK] Also imported staged phone key: {st.get('device_name')}")
        except Exception as e:
            print(f"[WARN] Could not import staged phone key: {e}")

    print("[DONE] Boot & Lock Screen Biometric Unlock is configured cleanly.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
