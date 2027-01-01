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
import secrets
import socket
import subprocess
import sys

from app_paths import get_data_dir
from unlock_service import UNLOCK_VAULT_DIR, dpapi_protect_machine


BASE_DIR = get_data_dir()
STAGING_ENROLL_FILE = BASE_DIR / "unlock_enrollment_staging.json"


def _atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f"{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp")
    tmp.write_bytes(data)
    os.replace(tmp, path)


def _atomic_write_text(path: Path, text: str) -> None:
    _atomic_write_bytes(path, text.encode("utf-8"))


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


def refresh_public_unlock_meta(vault_dir: Path = UNLOCK_VAULT_DIR) -> None:
    """Writes non-secret unlock status flags outside the ACL-locked vault dir."""
    meta_file = vault_dir.parent / "unlock_meta.json"
    creds_saved = False
    try:
        creds_saved = (vault_dir / "unlock_vault.bin").is_file()
    except OSError:
        creds_saved = False

    cfg_data: dict = {}
    try:
        cfg_file = vault_dir / "unlock_config.json"
        if cfg_file.is_file():
            loaded = json.loads(cfg_file.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                cfg_data = loaded
    except Exception:
        cfg_data = {}

    synced_ids: list[str] = []
    try:
        h_file = vault_dir / "unlock_hmac_devices.json"
        if h_file.is_file():
            h_json = json.loads(h_file.read_text(encoding="utf-8"))
            devs = h_json.get("devices") if isinstance(h_json, dict) else None
            if isinstance(devs, dict):
                synced_ids = sorted(str(k) for k in devs.keys() if str(k).strip())
    except Exception:
        pass

    enrolled_ids: list[str] = []
    try:
        d_file = vault_dir / "unlock_devices.json"
        if d_file.is_file():
            d_json = json.loads(d_file.read_text(encoding="utf-8"))
            devs = d_json.get("devices") if isinstance(d_json, dict) else None
            if isinstance(devs, dict):
                enrolled_ids = sorted(str(k) for k in devs.keys() if str(k).strip())
    except Exception:
        pass

    payload = {
        "credentials_saved": creds_saved,
        "remote_pc_unlock": bool(cfg_data.get("remote_pc_unlock", False)),
        "pc_id": str(cfg_data.get("pc_id", "")),
        "firebase_db_url_set": bool(str(cfg_data.get("firebase_db_url", "")).strip()),
        "synced_device_ids": synced_ids,
        "enrolled_device_ids": enrolled_ids,
    }
    try:
        _atomic_write_text(meta_file, json.dumps(payload, indent=2))
    except Exception:
        pass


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
    _atomic_write_bytes(vault_file, encrypted)
    refresh_public_unlock_meta(vault_dir)
    return vault_file


def save_config(
    enabled: bool,
    vault_dir: Path = UNLOCK_VAULT_DIR,
    pc_id: str | None = None,
    firebase_db_url: str | None = None,
    cloudflared_exe: str | None = None,
) -> None:
    ensure_secure_vault_dir(vault_dir)
    cfg_file = vault_dir / "unlock_config.json"
    existing = {}
    if cfg_file.exists():
        try:
            existing = json.loads(cfg_file.read_text(encoding="utf-8"))
        except Exception:
            existing = {}
    existing["remote_pc_unlock"] = bool(enabled)
    if pc_id:
        existing["pc_id"] = str(pc_id)
    elif not existing.get("pc_id"):
        existing["pc_id"] = socket.gethostname()
    if firebase_db_url is not None and str(firebase_db_url).strip():
        existing["firebase_db_url"] = str(firebase_db_url).strip()
    if cloudflared_exe is not None and str(cloudflared_exe).strip():
        existing["cloudflared_exe"] = str(cloudflared_exe).strip()
    _atomic_write_text(cfg_file, json.dumps(existing, indent=2))
    refresh_public_unlock_meta(vault_dir)


def sync_hmac_devices(
    hmac_devices: dict[str, dict[str, str]],
    vault_dir: Path = UNLOCK_VAULT_DIR,
) -> None:
    ensure_secure_vault_dir(vault_dir)
    hmac_file = vault_dir / "unlock_hmac_devices.json"
    _atomic_write_text(hmac_file, json.dumps({"devices": hmac_devices}, indent=2))
    refresh_public_unlock_meta(vault_dir)


def apply_device_enrollment(
    device_id: str,
    device_name: str,
    public_key_spki_b64: str,
    vault_dir: Path = UNLOCK_VAULT_DIR,
    shared_key_b64: str = "",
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
    _atomic_write_text(dev_file, json.dumps(data, indent=2))

    if shared_key_b64:
        hmac_file = vault_dir / "unlock_hmac_devices.json"
        h_data = {"devices": {}}
        if hmac_file.exists():
            try:
                h_data = json.loads(hmac_file.read_text(encoding="utf-8"))
            except Exception:
                h_data = {"devices": {}}
        if not isinstance(h_data.get("devices"), dict):
            h_data["devices"] = {}
        h_data["devices"][device_id] = {
            "device_name": device_name,
            "shared_key": shared_key_b64,
        }
        _atomic_write_text(hmac_file, json.dumps(h_data, indent=2))
    refresh_public_unlock_meta(vault_dir)


def main() -> int:
    parser = argparse.ArgumentParser(description="All Connect Biometric Unlock Admin Setup")
    parser.add_argument("--apply-enroll", type=str, default="", help="Path to staging JSON")
    parser.add_argument("--install-vault-blob", type=str, default="", help="Path to DPAPI-protected vault blob")
    parser.add_argument("--save-creds", action="store_true", help="Interactive credential vault setup")
    parser.add_argument("--sync-meta", type=str, default="", help="Optional JSON path containing pc_id/firebase/hmac_devices")
    parser.add_argument("--clear-vault", action="store_true", help="Remove saved DPAPI vault")
    parser.add_argument("--set-enabled", type=str, default="", help="true or false")
    parser.add_argument("--status", action="store_true", help="Show enrollment status")
    args = parser.parse_args()

    def _apply_sync_meta_file(meta_path_str: str) -> None:
        if not meta_path_str:
            return
        mp = Path(meta_path_str)
        if not mp.is_file():
            return
        try:
            meta_j = json.loads(mp.read_text(encoding="utf-8"))
        except Exception:
            return
        if isinstance(meta_j, dict):
            save_config(
                bool(meta_j.get("remote_pc_unlock", True)),
                pc_id=str(meta_j.get("pc_id", "")) or None,
                firebase_db_url=str(meta_j.get("firebase_db_url", "")) or None,
                cloudflared_exe=str(meta_j.get("cloudflared_exe", "")) or None,
            )
            if isinstance(meta_j.get("hmac_devices"), dict) and meta_j["hmac_devices"]:
                sync_hmac_devices(meta_j["hmac_devices"])
        try:
            mp.unlink()
        except Exception:
            pass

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
        refresh_public_unlock_meta(UNLOCK_VAULT_DIR)
        print("[OK] Removed DPAPI credential vault.")
        return 0

    if args.install_vault_blob:
        blob_path = Path(args.install_vault_blob)
        if not blob_path.is_file():
            print(f"[ERROR] Vault blob not found: {blob_path}")
            return 1
        ensure_secure_vault_dir(UNLOCK_VAULT_DIR)
        vault_file = UNLOCK_VAULT_DIR / "unlock_vault.bin"
        _atomic_write_bytes(vault_file, blob_path.read_bytes())
        try:
            blob_path.unlink()
        except Exception:
            pass
        save_config(True)
        _apply_sync_meta_file(args.sync_meta)
        save_config(True)
        refresh_public_unlock_meta(UNLOCK_VAULT_DIR)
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
            shared_key_b64=str(st.get("shared_key_b64", "")),
        )
        if st.get("pc_id") or st.get("firebase_db_url") or st.get("cloudflared_exe"):
            save_config(
                True,
                pc_id=str(st.get("pc_id", "")) or None,
                firebase_db_url=str(st.get("firebase_db_url", "")) or None,
                cloudflared_exe=str(st.get("cloudflared_exe", "")) or None,
            )
        if isinstance(st.get("hmac_devices"), dict) and st["hmac_devices"]:
            sync_hmac_devices(st["hmac_devices"])
        _apply_sync_meta_file(args.sync_meta)
        try:
            p.unlink(missing_ok=True)
        except Exception:
            pass
        print(f"[OK] Enrolled phone '{st.get('device_name')}' ({st['device_id']}) for unlock.")
        return 0

    if args.set_enabled in ("true", "false"):
        save_config(args.set_enabled == "true")
        _apply_sync_meta_file(args.sync_meta)
        print(f"[OK] remote_pc_unlock set to {args.set_enabled}")
        return 0

    if args.sync_meta:
        _apply_sync_meta_file(args.sync_meta)
        print("[OK] Synced unlock metadata.")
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

    try:
        from global_tunnel import find_cloudflared_executable

        pc_id_val = ""
        id_f = BASE_DIR / "pc_identity.json"
        if id_f.is_file():
            pc_id_val = str(json.loads(id_f.read_text(encoding="utf-8")).get("device_id", ""))
        fb_val = ""
        gt_f = BASE_DIR / "global_tunnel_config.json"
        if gt_f.is_file():
            fb_val = str(json.loads(gt_f.read_text(encoding="utf-8")).get("firebase_db_url", ""))
        cf_val = find_cloudflared_executable(BASE_DIR) or ""
        pd_f = BASE_DIR / "paired_devices.json"
        hmac_devs: dict[str, dict[str, str]] = {}
        if pd_f.is_file():
            raw_pd = json.loads(pd_f.read_text(encoding="utf-8"))
            if isinstance(raw_pd, dict):
                for dev_id, info in raw_pd.items():
                    if isinstance(info, dict) and info.get("shared_key"):
                        hmac_devs[str(dev_id)] = {
                            "shared_key": str(info["shared_key"]),
                            "device_name": str(info.get("device_name", "Android Phone")),
                        }
        if hmac_devs:
            sync_hmac_devices(hmac_devs)
        if pc_id_val or fb_val or cf_val:
            save_config(
                True,
                pc_id=pc_id_val or None,
                firebase_db_url=fb_val or None,
                cloudflared_exe=cf_val or None,
            )
    except Exception:
        pass

    if STAGING_ENROLL_FILE.exists():
        try:
            st = json.loads(STAGING_ENROLL_FILE.read_text(encoding="utf-8"))
            if st.get("pc_id") or st.get("firebase_db_url") or st.get("cloudflared_exe"):
                save_config(
                    True,
                    pc_id=str(st.get("pc_id", "")) or None,
                    firebase_db_url=str(st.get("firebase_db_url", "")) or None,
                    cloudflared_exe=str(st.get("cloudflared_exe", "")) or None,
                )
            if isinstance(st.get("hmac_devices"), dict) and st["hmac_devices"]:
                sync_hmac_devices(st["hmac_devices"])
            if st.get("device_id") and st.get("public_key_spki_b64"):
                apply_device_enrollment(
                    str(st["device_id"]),
                    str(st.get("device_name", "Android Phone")),
                    str(st["public_key_spki_b64"]),
                    shared_key_b64=str(st.get("shared_key_b64", "")),
                )
                print(f"[OK] Also imported staged phone key: {st.get('device_name')}")
        except Exception as e:
            print(f"[WARN] Could not import staged phone key: {e}")

    print("[DONE] Boot & Lock Screen Biometric Unlock is configured cleanly.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
