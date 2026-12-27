"""
Unified Elevated System Setup & Diagnostics for All Connect (Windows 11).

Supports:
  --status     Non-admin JSON diagnostic report of all components
  --apply-all  Idempotent elevated setup (Firewall, Task Scheduler Auto-Start,
               AllConnectUnlockService + Credential Provider, Windows Hello fix,
               cloudflared readiness, Virtual Camera DLL if present)
"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
import traceback

from app_paths import get_data_dir, get_engine_dir, get_programdata_dir, is_frozen
from bt_audio import get_pc_bluetooth_info
from send_to_phone import (
    check_windows_sendto_installed,
    get_windows_sendto_shortcut_path,
    install_windows_sendto,
)


ENGINE_DIR = get_engine_dir()
DATA_DIR = get_data_dir()
PROGRAMDATA_DIR = get_programdata_dir()
UNLOCK_DIR = PROGRAMDATA_DIR / "unlock"
STATUS_OUT_FILE = DATA_DIR / "system_setup_last_result.json"
SETUP_LOG_FILE = DATA_DIR / "system_setup.log"


def _log_setup(msg: str) -> None:
    try:
        SETUP_LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y-%m-%d %H:%M:%S")
        with open(SETUP_LOG_FILE, "a", encoding="utf-8") as fh:
            fh.write(f"[{stamp}] {msg}\n")
    except Exception:
        pass


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _schedule_delete_on_reboot(path: Path) -> None:
    if sys.platform != "win32":
        return
    try:
        MOVEFILE_DELAY_UNTIL_REBOOT = 0x4
        ctypes.windll.kernel32.MoveFileExW(str(path), None, MOVEFILE_DELAY_UNTIL_REBOOT)
    except Exception:
        pass


def _stop_port_8769_listeners() -> None:
    """Terminates any stale process holding TCP port 8769 before starting UnlockService."""
    try:
        import psutil
    except Exception:
        return
    my_pid = os.getpid()
    killed_any = False
    try:
        for conn in psutil.net_connections(kind="inet"):
            try:
                if (
                    conn.laddr
                    and conn.laddr.port == 8769
                    and conn.status == psutil.CONN_LISTEN
                    and conn.pid
                    and conn.pid != my_pid
                ):
                    proc = psutil.Process(conn.pid)
                    _log_setup(f"Stopping stale process PID={conn.pid} ({proc.name()}) holding port 8769")
                    proc.terminate()
                    killed_any = True
            except (psutil.NoSuchProcess, psutil.AccessDenied, PermissionError, OSError):
                continue
        if killed_any:
            time.sleep(0.6)
            for conn in psutil.net_connections(kind="inet"):
                try:
                    if (
                        conn.laddr
                        and conn.laddr.port == 8769
                        and conn.status == psutil.CONN_LISTEN
                        and conn.pid
                        and conn.pid != my_pid
                    ):
                        psutil.Process(conn.pid).kill()
                except (psutil.NoSuchProcess, psutil.AccessDenied, PermissionError, OSError):
                    continue
    except (psutil.AccessDenied, PermissionError, OSError):
        pass


def _stop_unlock_service_and_host(wait_seconds: float = 5.0) -> None:
    _run_cmd(["sc", "stop", UNLOCK_SERVICE_NAME], timeout=15)
    deadline = time.monotonic() + wait_seconds
    host_still_alive = False
    while time.monotonic() < deadline:
        rc, out, _ = _run_cmd(
            ["tasklist", "/FI", "IMAGENAME eq AllConnectUnlockSvcHost.exe", "/NH"],
            timeout=5,
        )
        if rc == 0 and "allconnectunlocksvchost.exe" not in out.lower():
            host_still_alive = False
            break
        host_still_alive = True
        time.sleep(0.5)
    if host_still_alive:
        _run_cmd(["taskkill", "/F", "/IM", "AllConnectUnlockSvcHost.exe", "/T"], timeout=10)
        time.sleep(0.5)
    _stop_port_8769_listeners()


def _safe_replace_file(src: Path, dst: Path) -> tuple[bool, str]:
    """Replace dst with src safely on Windows even if dst is loaded in memory."""
    try:
        if src.resolve() == dst.resolve():
            return True, "already in place"
    except OSError:
        pass

    try:
        dst.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        _log_setup(f"[WARN] Could not prepare directory for {dst}: {exc}")
        return False, f"directory error: {exc}"

    if dst.is_file():
        try:
            if _sha256_file(src) == _sha256_file(dst):
                return True, "unchanged"
        except OSError:
            pass

    try:
        shutil.copy2(src, dst)
        return True, "copied"
    except (PermissionError, OSError) as exc:
        winerr = getattr(exc, "winerror", None)
        _log_setup(f"[INFO] Direct copy to {dst} blocked (winerror={winerr}): {exc}")
        if dst.is_file():
            old_path = dst.with_name(f"{dst.name}.old.{int(time.time())}")
            try:
                dst.replace(old_path)
                _schedule_delete_on_reboot(old_path)
                shutil.copy2(src, dst)
                _log_setup(f"[OK] Replaced locked {dst}; old renamed to {old_path}")
                return True, "replaced via rename"
            except (PermissionError, OSError) as rename_exc:
                _log_setup(
                    f"[WARN] Locked file retained at {dst}; rename/copy failed: {rename_exc}"
                )
                return False, f"locked by OS ({rename_exc}); existing file retained"
        return False, f"copy failed: {exc}"

UNLOCK_CLSID = "{A11C0002-7D2B-4E91-9A4C-AC0000000002}"
TASK_NAME = "AllConnectServerAutoStart"
UNLOCK_SERVICE_NAME = "AllConnectUnlockService"


def is_admin() -> bool:
    if sys.platform != "win32":
        return False
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def _run_cmd(args: list[str], timeout: int = 20) -> tuple[int, str, str]:
    try:
        kw: dict = {
            "capture_output": True,
            "text": True,
            "timeout": timeout,
        }
        if sys.platform == "win32":
            kw["creationflags"] = subprocess.CREATE_NO_WINDOW
        res = subprocess.run(args, **kw)
        return res.returncode, (res.stdout or "").strip(), (res.stderr or "").strip()
    except Exception as exc:
        return 1, "", str(exc)


def _find_pythonw() -> Path:
    for cand in (
        ENGINE_DIR / "venv" / "Scripts" / "pythonw.exe",
        Path(sys.executable).resolve().with_name("pythonw.exe"),
        Path(sys.executable).resolve(),
    ):
        if cand.is_file():
            return cand
    return Path(sys.executable).resolve()


def _find_python_console() -> Path:
    for cand in (
        ENGINE_DIR / "venv" / "Scripts" / "python.exe",
        Path(sys.executable).resolve().with_name("python.exe"),
        Path(sys.executable).resolve(),
    ):
        if cand.is_file():
            return cand
    return Path(sys.executable).resolve()


def _find_cloudflared() -> str:
    meipass = getattr(sys, "_MEIPASS", None)
    candidates = [
        ENGINE_DIR / "cloudflared.exe",
        ENGINE_DIR / "_internal" / "cloudflared.exe",
        Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "cloudflared" / "cloudflared.exe",
        Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / "cloudflared" / "cloudflared.exe",
        Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Links" / "cloudflared.exe",
    ]
    if meipass:
        candidates.insert(1, Path(meipass) / "cloudflared.exe")
    for c in candidates:
        if c.is_file():
            return str(c)
    which = shutil.which("cloudflared")
    return which or ""


def _check_firewall_rule(rule_name: str, required_port: str | None = None) -> bool:
    rc, out, _ = _run_cmd(
        ["netsh", "advfirewall", "firewall", "show", "rule", f"name={rule_name}"],
        timeout=10,
    )
    low = out.lower()
    if rc != 0 or rule_name.lower() not in low:
        return False
    if required_port and required_port not in out:
        return False
    # Ensure rule covers Public Wi-Fi networks too (not restricted to Private only)
    if "profiles:" in low and "public" not in low:
        return False
    return True


def _check_autostart_task() -> bool:
    rc, _, _ = _run_cmd(["schtasks", "/Query", "/TN", TASK_NAME], timeout=10)
    return rc == 0


def _check_unlock_service_status() -> tuple[bool, bool]:
    """Returns (installed, running)."""
    rc, out, _ = _run_cmd(["sc", "query", UNLOCK_SERVICE_NAME], timeout=10)
    if rc != 0:
        return False, False
    running = "RUNNING" in out.upper()
    return True, running


def _check_credential_provider() -> bool:
    if sys.platform != "win32":
        return False
    try:
        import winreg

        key_path = (
            r"SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers"
            f"\\{UNLOCK_CLSID}"
        )
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, key_path):
            return True
    except OSError:
        return False


def _check_windows_hello_passwordless() -> tuple[bool, int | None]:
    """Returns (ready, raw_value). Ready when DevicePasswordLessBuildVersion != 2."""
    if sys.platform != "win32":
        return True, None
    try:
        import winreg

        path = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device"
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, path) as k:
            val, _ = winreg.QueryValueEx(k, "DevicePasswordLessBuildVersion")
            val_int = int(val)
            return val_int != 2, val_int
    except OSError:
        return True, None
    except Exception:
        return True, None


def _check_vcam_ready() -> bool:
    try:
        if (PROGRAMDATA_DIR / "AllConnectVCam.dll").is_file():
            return True
    except OSError:
        pass
    if sys.platform == "win32":
        try:
            import winreg

            with winreg.OpenKey(
                winreg.HKEY_CLASSES_ROOT,
                r"CLSID\{A11C0001-7D2B-4E91-9A4C-AC0000000001}",
            ):
                return True
        except OSError:
            pass
    return False


def _check_vault_saved() -> bool:
    try:
        if (UNLOCK_DIR / "unlock_vault.bin").is_file():
            return True
    except PermissionError:
        # Vault folder is ACL-locked to SYSTEM + Administrators; check non-secret meta
        pass
    except OSError:
        pass
    meta_file = PROGRAMDATA_DIR / "unlock_meta.json"
    try:
        if meta_file.is_file():
            data = json.loads(meta_file.read_text(encoding="utf-8"))
            if "credentials_saved" in data:
                return bool(data.get("credentials_saved", False))
    except Exception:
        pass
    # Fallback: ask local AllConnectUnlockService /health if running
    try:
        import urllib.request

        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open("http://127.0.0.1:8769/health", timeout=0.35) as resp:
            body = json.loads(resp.read().decode("utf-8"))
            if isinstance(body, dict) and body.get("mode") == "boot_unlock":
                return bool(body.get("vault_ready", False))
    except Exception:
        pass
    return False


def _find_share_target_assets() -> tuple[Path | None, Path | None, Path | None]:
    """Locate AllConnectShareTarget.exe, AllConnectShareTarget.msix, and AllConnectShareTarget.cer."""
    search_dirs = [
        ENGINE_DIR.parent,
        ENGINE_DIR,
        ENGINE_DIR.parent / "installer" / "share_target" / "out",
        Path(__file__).resolve().parent.parent / "installer" / "share_target" / "out",
    ]
    exe_path = next((d / "AllConnectShareTarget.exe" for d in search_dirs if (d / "AllConnectShareTarget.exe").is_file()), None)
    msix_path = next((d / "AllConnectShareTarget.msix" for d in search_dirs if (d / "AllConnectShareTarget.msix").is_file()), None)
    cer_path = next((d / "AllConnectShareTarget.cer" for d in search_dirs if (d / "AllConnectShareTarget.cer").is_file()), None)
    return exe_path, msix_path, cer_path


def _check_share_target_cert(cer_path: Path | None) -> bool:
    if sys.platform != "win32":
        return False
    if cer_path is not None and cer_path.is_file():
        try:
            thumb = hashlib.sha1(cer_path.read_bytes()).hexdigest().lower()
            rc, out, _ = _run_cmd(["certutil", "-store", "TrustedPeople", thumb])
            if rc == 0 and thumb in (out or "").lower():
                return True
        except Exception:
            pass
    rc, out, _ = _run_cmd(["certutil", "-store", "TrustedPeople"])
    return rc == 0 and "CN=Across" in (out or "")


def _check_share_target_package() -> bool:
    if sys.platform != "win32":
        return False
    try:
        import winreg

        pkg_root = r"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages"
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, pkg_root) as key:
            idx = 0
            while True:
                try:
                    sub = winreg.EnumKey(key, idx)
                    if sub.startswith("Across.AllConnect.ShareTarget_"):
                        return True
                    idx += 1
                except OSError:
                    break
    except OSError:
        pass
    rc, out, _ = _run_cmd(
        [
            "powershell",
            "-NoProfile",
            "-Command",
            "(Get-AppxPackage -Name 'Across.AllConnect.ShareTarget' -ErrorAction SilentlyContinue | Measure-Object).Count",
        ]
    )
    return rc == 0 and (out or "").strip().isdigit() and int((out or "0").strip()) > 0


def register_user_tel_protocol(exe_path: str | None = None) -> tuple[bool, str]:
    """
    Fast, idempotent, zero-UAC HKCU registration for tel: and callto: URL protocols
    so All Connect appears immediately in Windows 11 / Chrome / Edge 'Select an app' pickers.
    Calls SHChangeNotify(SHCNE_ASSOCCHANGED) only when a value actually changes.
    """
    if sys.platform != "win32":
        return False, "Windows only"
    try:
        import winreg

        if exe_path and Path(exe_path).is_file():
            app_exe = Path(exe_path).resolve()
        else:
            eng_dir = get_engine_dir()
            exe_candidates = [
                eng_dir.parent / "AllConnect.exe",
                eng_dir.parent / "windows_app" / "build" / "windows" / "x64" / "runner" / "Release" / "AllConnect.exe",
                eng_dir / "AllConnect.exe",
            ]
            app_exe = next((p.resolve() for p in exe_candidates if p.is_file()), (eng_dir.parent / "AllConnect.exe"))

        cmd_val = f'"{app_exe}" "%1"'
        icon_val = f"{app_exe},0"
        changed = False

        def _set_if_changed(subkey: str, name: str, value: str) -> None:
            nonlocal changed
            try:
                with winreg.OpenKey(winreg.HKEY_CURRENT_USER, subkey, 0, winreg.KEY_READ) as rk:
                    cur, cur_type = winreg.QueryValueEx(rk, name)
                    if cur_type == winreg.REG_SZ and cur == value:
                        return
            except OSError:
                pass
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, subkey) as wk:
                winreg.SetValueEx(wk, name, 0, winreg.REG_SZ, value)
                changed = True

        for proto in ("tel", "callto"):
            prog_id = f"AllConnect.{proto}"
            base = rf"Software\Classes\{prog_id}"
            _set_if_changed(base, "", f"URL:All Connect {proto.title()} Protocol")
            _set_if_changed(base, "URL Protocol", "")
            _set_if_changed(base, "FriendlyTypeName", "All Connect")
            _set_if_changed(rf"{base}\Application", "ApplicationName", "All Connect")
            _set_if_changed(rf"{base}\Application", "ApplicationDescription", "Place phone calls via All Connect")
            _set_if_changed(rf"{base}\Application", "ApplicationIcon", icon_val)
            _set_if_changed(rf"{base}\DefaultIcon", "", icon_val)
            _set_if_changed(rf"{base}\shell\open\command", "", cmd_val)
            _set_if_changed(rf"Software\Classes\{proto}\OpenWithProgids", prog_id, "")

        cap_base = r"Software\All Connect\Capabilities"
        _set_if_changed(cap_base, "ApplicationName", "All Connect")
        _set_if_changed(
            cap_base,
            "ApplicationDescription",
            "All Connect cross-device phone dialer & companion",
        )
        _set_if_changed(rf"{cap_base}\URLAssociations", "tel", "AllConnect.tel")
        _set_if_changed(rf"{cap_base}\URLAssociations", "callto", "AllConnect.callto")
        _set_if_changed(r"Software\RegisteredApplications", "All Connect", cap_base)

        if changed:
            try:
                ctypes.windll.shell32.SHChangeNotify(0x08000000, 0x0000, None, None)
            except Exception:
                pass
        return True, f"Registered tel: and callto: handlers ({app_exe})"
    except Exception as exc:
        return False, f"tel/callto registration failed: {exc}"


def register_tel_protocol_user() -> tuple[bool, str]:
    """Backward-compatible wrapper around register_user_tel_protocol()."""
    return register_user_tel_protocol()


def unregister_tel_protocol_user() -> None:
    if sys.platform != "win32":
        return
    try:
        import winreg

        for sub in (
            r"Software\Classes\AllConnect.tel\shell\open\command",
            r"Software\Classes\AllConnect.tel\shell\open",
            r"Software\Classes\AllConnect.tel\shell",
            r"Software\Classes\AllConnect.tel\DefaultIcon",
            r"Software\Classes\AllConnect.tel\Application",
            r"Software\Classes\AllConnect.tel",
            r"Software\Classes\AllConnect.callto\shell\open\command",
            r"Software\Classes\AllConnect.callto\shell\open",
            r"Software\Classes\AllConnect.callto\shell",
            r"Software\Classes\AllConnect.callto\DefaultIcon",
            r"Software\Classes\AllConnect.callto\Application",
            r"Software\Classes\AllConnect.callto",
            r"Software\All Connect\Capabilities\URLAssociations",
            r"Software\All Connect\Capabilities",
            r"Software\All Connect",
        ):
            try:
                winreg.DeleteKey(winreg.HKEY_CURRENT_USER, sub)
            except OSError:
                pass
        for sub, val_name in (
            (r"Software\Classes\tel\OpenWithProgids", "AllConnect.tel"),
            (r"Software\Classes\callto\OpenWithProgids", "AllConnect.callto"),
            (r"Software\RegisteredApplications", "All Connect"),
        ):
            try:
                with winreg.OpenKey(winreg.HKEY_CURRENT_USER, sub, 0, winreg.KEY_SET_VALUE) as k:
                    winreg.DeleteValue(k, val_name)
            except OSError:
                pass
        try:
            ctypes.windll.shell32.SHChangeNotify(0x08000000, 0x0000, None, None)
        except Exception:
            pass
    except Exception:
        pass


def register_share_target_user() -> tuple[bool, str]:
    """Install classic Send To shortcut and register Sparse MSIX Share Target for the current user."""
    if sys.platform != "win32":
        return False, "Windows only"

    notes: list[str] = []
    ok_tel, msg_tel = register_tel_protocol_user()
    notes.append(msg_tel if ok_tel else f"tel/callto: {msg_tel}")
    try:
        install_windows_sendto()
        notes.append("SendTo shortcut OK")
    except Exception as exc:
        notes.append(f"SendTo failed: {exc}")

    exe_path, msix_path, _ = _find_share_target_assets()
    if msix_path is None or exe_path is None:
        return False, "; ".join(notes + ["Share Target package/binary not found"])

    ps_msix = str(msix_path.resolve()).replace("'", "''")
    ps_ext = str(exe_path.resolve().parent).replace("'", "''")
    cmd = (
        f"Add-AppxPackage -Path '{ps_msix}' -ExternalLocation '{ps_ext}' "
        "-ForceApplicationShutdown -ErrorAction Stop"
    )
    rc, out, err = _run_cmd(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", cmd])
    if rc != 0 and ("0x80073d0b" in ((err or "") + (out or "")).lower() or "different external location" in ((err or "") + (out or "")).lower()):
        _run_cmd(
            [
                "powershell",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-Command",
                "Get-AppxPackage -Name 'Across.AllConnect.ShareTarget' -ErrorAction SilentlyContinue | Remove-AppxPackage -ErrorAction SilentlyContinue",
            ]
        )
        rc, out, err = _run_cmd(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", cmd])
    if rc == 0:
        notes.append("Windows 11 Share Sheet registered")
        return True, "; ".join(notes)

    err_txt = ((err or "") + " " + (out or "")).strip()
    return False, "; ".join(notes + [f"Share Sheet register failed: {err_txt[:180]}"])


def unregister_share_target_user() -> tuple[bool, str]:
    """Remove Send To shortcut and unregister Sparse MSIX Share Target for the current user."""
    if sys.platform != "win32":
        return True, "Skipped"

    unregister_tel_protocol_user()
    try:
        shortcut = get_windows_sendto_shortcut_path()
        if shortcut is not None:
            shortcut.unlink(missing_ok=True)
    except Exception:
        pass

    rc, out, err = _run_cmd(
        [
            "powershell",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-Command",
            "Get-AppxPackage -Name 'Across.AllConnect.ShareTarget' -ErrorAction SilentlyContinue | Remove-AppxPackage -ErrorAction SilentlyContinue",
        ]
    )
    if rc == 0:
        return True, "Share Sheet unregistered"
    return False, (err or out or "Failed").strip()


def _apply_share_target() -> tuple[bool, str]:
    """Trust Share Target signing certificate machine-wide and register in interactive user context when available."""
    if sys.platform != "win32":
        return True, "Skipped"

    _, msix_path, cer_path = _find_share_target_assets()
    if cer_path is None:
        return False, "AllConnectShareTarget.cer missing"

    msgs: list[str] = []
    for store in ("Root", "TrustedPeople"):
        rc, out, err = _run_cmd(["certutil", "-addstore", "-f", store, str(cer_path)])
        if rc != 0:
            err_txt = ((err or "") + " " + (out or "")).strip()
            return False, f"certutil {store} failed: {err_txt[:160]}"
    msgs.append("Share Target cert trusted (Root + TrustedPeople)")

    current_user = os.environ.get("USERNAME", "").strip().upper()
    if current_user and current_user != "SYSTEM" and not current_user.endswith("$") and msix_path is not None:
        u_ok, u_msg = register_share_target_user()
        msgs.append(u_msg if u_ok else f"User registration note: {u_msg}")
        return u_ok, "; ".join(msgs)

    return True, "; ".join(msgs)


def get_system_setup_status() -> dict:
    fw_local = _check_firewall_rule("AllConnect Local Ports", required_port="8768")
    fw_unlock = _check_firewall_rule("All Connect Biometric Unlock LAN 8769", required_port="8769")
    autostart_ok = _check_autostart_task()
    svc_installed, svc_running = _check_unlock_service_status()
    cred_ok = _check_credential_provider()
    hello_ready, hello_val = _check_windows_hello_passwordless()
    cf_path = _find_cloudflared()
    vault_saved = _check_vault_saved()
    vcam_ok = _check_vcam_ready()
    bt_mac, bt_name = get_pc_bluetooth_info()
    _, _, cer_path = _find_share_target_assets()
    share_cert_ok = _check_share_target_cert(cer_path)
    share_pkg_ok = _check_share_target_package()
    sendto_ok = check_windows_sendto_installed()

    return {
        "ok": True,
        "is_admin": is_admin(),
        "firewall": fw_local and fw_unlock,
        "firewall_local": fw_local,
        "firewall_unlock": fw_unlock,
        "autostart": autostart_ok,
        "unlock_service": svc_running,
        "unlock_service_installed": svc_installed,
        "credential_provider": cred_ok,
        "windows_hello_ready": hello_ready,
        "windows_hello_build_ver": hello_val,
        "cloudflared": bool(cf_path),
        "cloudflared_path": cf_path,
        "unlock_credentials_saved": vault_saved,
        "vcam_ready": vcam_ok,
        "share_target": share_cert_ok and share_pkg_ok,
        "share_target_cert": share_cert_ok,
        "share_target_package": share_pkg_ok,
        "sendto_shortcut": sendto_ok,
        "bluetooth_ready": bool(bt_mac),
        "pc_bt_name": bt_name,
    }


def _apply_firewall_rules() -> tuple[bool, str]:
    rules = [
        ("AllConnect Local Ports", "8765,8766,8768"),
        ("All Connect Biometric Unlock LAN 8769", "8769"),
    ]
    for name, ports in rules:
        _run_cmd(["netsh", "advfirewall", "firewall", "delete", "rule", f"name={name}"])
        rc, _, err = _run_cmd(
            [
                "netsh",
                "advfirewall",
                "firewall",
                "add",
                "rule",
                f"name={name}",
                "dir=in",
                "action=allow",
                "protocol=TCP",
                f"localport={ports}",
                "profile=any",
            ]
        )
        if rc != 0:
            return False, f"Firewall rule '{name}' failed: {err}"
    return True, "Firewall rules configured (8765, 8766, 8768, 8769)"


def _apply_autostart_task() -> tuple[bool, str]:
    # Clean up stale Startup folder .lnk duplicate if present
    try:
        import setup_autostart

        setup_autostart.uninstall_autostart()
    except Exception:
        pass

    frozen_engine = ENGINE_DIR / "AllConnectEngine.exe"
    legacy_frozen_exe = ENGINE_DIR / "AllConnectServer.exe"
    if is_frozen() and frozen_engine.is_file():
        exe_str = str(frozen_engine)
        args_str = "--mode server"
    elif is_frozen() and legacy_frozen_exe.is_file():
        exe_str = str(legacy_frozen_exe)
        args_str = ""
    else:
        exe_str = str(_find_pythonw())
        server_py = ENGINE_DIR / "server.py"
        args_str = f'"{server_py}"'

    esc_exe = exe_str.replace("'", "''")
    esc_args = args_str.replace("'", "''")
    esc_dir = str(ENGINE_DIR).replace("'", "''")
    esc_task = TASK_NAME.replace("'", "''")

    arg_line = f"-Argument '{esc_args}'" if esc_args else ""
    ps = (
        f"$action = New-ScheduledTaskAction -Execute '{esc_exe}' {arg_line} -WorkingDirectory '{esc_dir}'; "
        "$trigger = New-ScheduledTaskTrigger -AtLogOn; "
        "$trigger.Delay = 'PT8S'; "
        "$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries "
        "-ExecutionTimeLimit (New-TimeSpan -Seconds 0) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) "
        "-MultipleInstances IgnoreNew; "
        f"Register-ScheduledTask -TaskName '{esc_task}' -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null"
    )
    rc, _, err = _run_cmd(["powershell", "-NoProfile", "-Command", ps], timeout=25)
    if rc != 0:
        return False, f"Task Scheduler setup failed: {err}"
    return True, "Auto-Start task registered (PT8S delay)"


def _apply_unlock_service_and_cp() -> tuple[bool, str]:
    PROGRAMDATA_DIR.mkdir(parents=True, exist_ok=True)
    UNLOCK_DIR.mkdir(parents=True, exist_ok=True)

    _run_cmd(["icacls", str(PROGRAMDATA_DIR), "/grant", "NT AUTHORITY\\SYSTEM:(OI)(CI)(RX)"])
    _run_cmd(["icacls", str(PROGRAMDATA_DIR), "/grant", "Users:(OI)(CI)(RX)"])
    _run_cmd(
        [
            "icacls",
            str(UNLOCK_DIR),
            "/inheritance:r",
            "/grant:r",
            "NT AUTHORITY\\SYSTEM:(OI)(CI)F",
            "/grant:r",
            "BUILTIN\\Administrators:(OI)(CI)F",
        ]
    )

    dll_src = next(
        (
            p
            for p in (
                ENGINE_DIR / "credential_provider" / "AllConnectCredentialProvider.dll",
                ENGINE_DIR / "credential_provider" / "AllConnectUnlock.dll",
                ENGINE_DIR.parent / "credential_provider" / "AllConnectCredentialProvider.dll",
                ENGINE_DIR.parent / "credential_provider" / "AllConnectUnlock.dll",
                ENGINE_DIR / "unlock_cpp" / "AllConnectUnlock.dll",
                ENGINE_DIR / "AllConnectUnlock.dll",
                PROGRAMDATA_DIR / "AllConnectUnlock.dll",
            )
            if p.is_file()
        ),
        None,
    )
    host_src = next(
        (
            p
            for p in (
                ENGINE_DIR / "credential_provider" / "AllConnectUnlockSvcHost.exe",
                ENGINE_DIR.parent / "credential_provider" / "AllConnectUnlockSvcHost.exe",
                ENGINE_DIR / "unlock_cpp" / "AllConnectUnlockSvcHost.exe",
                ENGINE_DIR / "AllConnectUnlockSvcHost.exe",
                UNLOCK_DIR / "AllConnectUnlockSvcHost.exe",
            )
            if p.is_file()
        ),
        None,
    )
    py_svc_src = next(
        (
            p
            for p in (
                ENGINE_DIR / "unlock_service.py",
                UNLOCK_DIR / "unlock_service.py",
            )
            if p.is_file()
        ),
        None,
    )

    # Always stop AllConnectUnlockService & host process FIRST before touching any DLL/EXE
    _stop_unlock_service_and_host(wait_seconds=5.0)

    notes: list[str] = []
    if dll_src is not None:
        dll_dst = PROGRAMDATA_DIR / "AllConnectUnlock.dll"
        ok_dll, dll_msg = _safe_replace_file(dll_src, dll_dst)
        if not ok_dll:
            notes.append(f"Unlock DLL note: {dll_msg}")
        if dll_dst.is_file():
            rc_reg, _, err_reg = _run_cmd(["regsvr32", "/s", str(dll_dst)])
            if rc_reg != 0:
                return False, f"Credential Provider regsvr32 failed: {err_reg}"
            notes.append("Credential Provider registered")
    else:
        notes.append("AllConnectUnlock.dll not bundled")

    frozen_engine = ENGINE_DIR / "AllConnectEngine.exe"
    use_frozen_svc = is_frozen() and frozen_engine.is_file()
    if host_src is not None and (use_frozen_svc or py_svc_src is not None):
        host_dst = UNLOCK_DIR / "AllConnectUnlockSvcHost.exe"
        ok_host, host_msg = _safe_replace_file(host_src, host_dst)
        if not ok_host and not host_dst.is_file():
            return False, f"UnlockService host copy failed: {host_msg}"
        if not ok_host:
            notes.append(f"Unlock host note: {host_msg}")

        if use_frozen_svc:
            (UNLOCK_DIR / "service_host.cmd.txt").write_text(
                f'"{frozen_engine}" --mode unlock-service --service\n',
                encoding="utf-8",
            )
        elif py_svc_src is not None:
            py_svc_dst = UNLOCK_DIR / "unlock_service.py"
            _safe_replace_file(py_svc_src, py_svc_dst)
            py_exe = _find_python_console()
            (UNLOCK_DIR / "service_host.cmd.txt").write_text(
                f'"{py_exe}" -u "{py_svc_dst}" --service\n',
                encoding="utf-8",
            )

        _run_cmd(["sc", "delete", UNLOCK_SERVICE_NAME])
        rc_create, _, err_create = _run_cmd(
            [
                "sc",
                "create",
                UNLOCK_SERVICE_NAME,
                "binPath=",
                f'"{host_dst}"',
                "start=",
                "auto",
                "obj=",
                "LocalSystem",
                "DisplayName=",
                "All Connect Biometric Unlock Service",
            ]
        )
        if rc_create != 0:
            # Fallback: if SCM marked existing service for deletion, reconfigure it cleanly
            rc_cfg, _, err_cfg = _run_cmd(
                [
                    "sc",
                    "config",
                    UNLOCK_SERVICE_NAME,
                    "binPath=",
                    f'"{host_dst}"',
                    "start=",
                    "auto",
                    "obj=",
                    "LocalSystem",
                    "DisplayName=",
                    "All Connect Biometric Unlock Service",
                ]
            )
            if rc_cfg != 0:
                return False, f"Service creation failed: {err_create or err_cfg}"

        _run_cmd(
            [
                "sc",
                "failure",
                UNLOCK_SERVICE_NAME,
                "reset=",
                "86400",
                "actions=",
                "restart/3000/restart/3000/restart/5000",
            ]
        )
        _run_cmd(["sc", "start", UNLOCK_SERVICE_NAME])
        running = False
        for _ in range(10):
            _, running = _check_unlock_service_status()
            if running:
                break
            time.sleep(0.5)
        if not running:
            return False, "AllConnectUnlockService installed but failed to reach RUNNING state"
        notes.append("UnlockService RUNNING")
        # Ensure Realtek/Acer OEM audio service is not left stopped if installed & Automatic
        try:
            _run_cmd(["sc", "start", "RtkAudioUniversalService"])
        except Exception:
            pass

        # Sync PC ID, Firebase URL, cloudflared path, and paired HMAC keys into SYSTEM vault
        try:
            from setup_unlock_admin import (
                refresh_public_unlock_meta,
                save_config,
                sync_hmac_devices,
            )
            from global_tunnel import find_cloudflared_executable

            pc_id = ""
            id_file = DATA_DIR / "pc_identity.json"
            if id_file.is_file():
                pc_id = str(json.loads(id_file.read_text(encoding="utf-8")).get("device_id", ""))
            fb_url = ""
            gt_file = DATA_DIR / "global_tunnel_config.json"
            if gt_file.is_file():
                fb_url = str(json.loads(gt_file.read_text(encoding="utf-8")).get("firebase_db_url", ""))
            cf_path = find_cloudflared_executable(ENGINE_DIR) or ""

            pd_file = DATA_DIR / "paired_devices.json"
            hmac_devs: dict[str, dict[str, str]] = {}
            if pd_file.is_file():
                raw_pd = json.loads(pd_file.read_text(encoding="utf-8"))
                if isinstance(raw_pd, dict):
                    for dev_id, info in raw_pd.items():
                        if isinstance(info, dict) and info.get("shared_key"):
                            hmac_devs[str(dev_id)] = {
                                "shared_key": str(info["shared_key"]),
                                "device_name": str(info.get("device_name", "Android Phone")),
                            }
            if hmac_devs:
                sync_hmac_devices(hmac_devs, UNLOCK_DIR)
            cfg_cur = UNLOCK_DIR / "unlock_config.json"
            vault_present = (UNLOCK_DIR / "unlock_vault.bin").is_file()
            settings_explicit_off = False
            settings_file = DATA_DIR / "all_connect_settings.json"
            if settings_file.is_file():
                try:
                    raw_set = json.loads(settings_file.read_text(encoding="utf-8"))
                    toggles = raw_set.get("toggles") if isinstance(raw_set, dict) else None
                    if isinstance(toggles, dict) and toggles.get("remote_pc_unlock") is False:
                        settings_explicit_off = True
                except Exception:
                    pass
            if vault_present:
                cur_enabled = not settings_explicit_off
            else:
                cur_enabled = False
                if cfg_cur.is_file():
                    raw_cfg = json.loads(cfg_cur.read_text(encoding="utf-8"))
                    if "remote_pc_unlock" in raw_cfg:
                        cur_enabled = bool(raw_cfg.get("remote_pc_unlock", False))
            save_config(
                cur_enabled,
                UNLOCK_DIR,
                pc_id=pc_id or None,
                firebase_db_url=fb_url or None,
                cloudflared_exe=cf_path or None,
            )
            refresh_public_unlock_meta(UNLOCK_DIR)
        except Exception:
            pass
    else:
        notes.append("UnlockService host binary not bundled")

    # Optional: register Virtual Camera DLL if present
    vcam_src = next(
        (
            p
            for p in (
                ENGINE_DIR / "credential_provider" / "AllConnectVCam.dll",
                ENGINE_DIR.parent / "credential_provider" / "AllConnectVCam.dll",
                ENGINE_DIR / "vcam_cpp" / "AllConnectVCam.dll",
                ENGINE_DIR / "AllConnectVCam.dll",
            )
            if p.is_file()
        ),
        None,
    )
    if vcam_src is not None:
        vcam_dst = PROGRAMDATA_DIR / "AllConnectVCam.dll"
        ok_vcam, vcam_msg = _safe_replace_file(vcam_src, vcam_dst)
        if not ok_vcam:
            notes.append(f"VCam DLL note: {vcam_msg}")
        if vcam_dst.is_file():
            _run_cmd(["regsvr32", "/s", str(vcam_dst)])
            notes.append("Virtual Camera DLL registered")

    return True, ", ".join(notes)


def _apply_windows_hello_fix() -> tuple[bool, str]:
    ready, cur_val = _check_windows_hello_passwordless()
    if ready:
        return True, "Windows 11 passwordless policy already compatible"
    try:
        import winreg

        path = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device"
        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE, path, 0, winreg.KEY_SET_VALUE
        ) as k:
            winreg.SetValueEx(k, "DevicePasswordLessBuildVersion", 0, winreg.REG_DWORD, 0)
        return True, f"Updated DevicePasswordLessBuildVersion ({cur_val} -> 0)"
    except Exception as exc:
        return False, f"Registry update failed: {exc}"


def _ensure_cloudflared() -> tuple[bool, str]:
    existing = _find_cloudflared()
    if existing:
        return True, f"cloudflared ready ({existing})"
    winget = shutil.which("winget")
    if not winget:
        return False, "cloudflared not found and winget unavailable"
    rc, _, err = _run_cmd(
        [
            winget,
            "install",
            "--id",
            "Cloudflare.cloudflared",
            "-e",
            "--accept-source-agreements",
            "--accept-package-agreements",
            "--silent",
        ],
        timeout=120,
    )
    found_after = _find_cloudflared()
    if rc == 0 or found_after:
        return True, f"cloudflared installed ({found_after or 'PATH'})"
    return False, f"cloudflared install skipped/failed: {err}"


def run_apply_all() -> dict:
    if not is_admin():
        res = {
            "ok": False,
            "message": "Administrator privileges required for --apply-all",
            "steps": {},
        }
        try:
            STATUS_OUT_FILE.write_text(json.dumps(res, indent=2), encoding="utf-8")
        except Exception:
            pass
        return res

    steps: dict[str, dict] = {}
    for key, fn in (
        ("firewall", _apply_firewall_rules),
        ("autostart", _apply_autostart_task),
        ("unlock_service", _apply_unlock_service_and_cp),
        ("windows_hello_fix", _apply_windows_hello_fix),
        ("cloudflared", _ensure_cloudflared),
        ("share_target", _apply_share_target),
    ):
        try:
            ok, msg = fn()
        except Exception as exc:
            _log_setup(f"[ERROR] Step '{key}' raised exception:\n{traceback.format_exc()}")
            ok, msg = False, f"{key} failed: {exc}"
        steps[key] = {"ok": bool(ok), "message": msg}
        _log_setup(f"[STEP] {key}: ok={ok} msg={msg}")

    overall_ok = all(
        steps[k]["ok"] for k in ("firewall", "autostart", "unlock_service", "windows_hello_fix")
    )
    result = {
        "ok": overall_ok,
        "steps": steps,
        "status": get_system_setup_status(),
    }
    try:
        STATUS_OUT_FILE.write_text(json.dumps(result, indent=2), encoding="utf-8")
    except Exception:
        pass
    return result


def _stop_other_allconnect_processes() -> None:
    try:
        import psutil
    except Exception:
        return
    my_pid = os.getpid()
    targets = {
        "allconnectengine.exe",
        "allconnectserver.exe",
        "allconnect.exe",
        "windows_app.exe",
        "allconnectunlocksvchost.exe",
    }
    matched = []
    for proc in psutil.process_iter(["pid", "name"]):
        try:
            pid = proc.info.get("pid")
            name = (proc.info.get("name") or "").lower()
            if pid and pid != my_pid and name in targets:
                matched.append(proc)
                proc.terminate()
        except (psutil.NoSuchProcess, psutil.AccessDenied, PermissionError, OSError):
            continue
    if not matched:
        return
    try:
        _, alive = psutil.wait_procs(matched, timeout=3)
    except (psutil.NoSuchProcess, psutil.AccessDenied, PermissionError, OSError):
        alive = []
    for proc in alive:
        try:
            proc.kill()
        except (psutil.NoSuchProcess, psutil.AccessDenied, PermissionError, OSError):
            continue


def _delete_reg_tree_if_exists(root: int, subkey: str) -> None:
    try:
        import winreg

        with winreg.OpenKey(root, subkey, 0, winreg.KEY_ALL_ACCESS) as key:
            while True:
                try:
                    child = winreg.EnumKey(key, 0)
                    _delete_reg_tree_if_exists(root, f"{subkey}\\{child}")
                except OSError:
                    break
        winreg.DeleteKey(root, subkey)
    except OSError:
        pass


def run_uninstall() -> dict:
    """Cleanly remove services, scheduled tasks, firewall rules, and COM DLL registrations."""
    steps: dict[str, str] = {}

    # Always stop and delete the SYSTEM service BEFORE sweeping user-space processes
    _stop_unlock_service_and_host(wait_seconds=4.0)
    rc_del, _, err_del = _run_cmd(["sc", "delete", UNLOCK_SERVICE_NAME], timeout=15)
    if rc_del == 0:
        for _ in range(10):
            exists_svc, _ = _check_unlock_service_status()
            if not exists_svc:
                break
            time.sleep(0.5)
    steps["unlock_service"] = "removed" if rc_del == 0 else (err_del or "not installed")

    try:
        _stop_other_allconnect_processes()
        steps["processes"] = "stopped"
    except Exception as exc:
        steps["processes"] = f"partial ({exc})"

    rc_task, _, _ = _run_cmd(["schtasks", "/Delete", "/TN", TASK_NAME, "/F"], timeout=15)
    steps["autostart_task"] = "removed" if rc_task == 0 else "not present"
    try:
        import setup_autostart

        setup_autostart.uninstall_autostart()
    except Exception:
        pass

    for fw_name in ("AllConnect Local Ports", "All Connect Biometric Unlock LAN 8769"):
        _run_cmd(["netsh", "advfirewall", "firewall", "delete", "rule", f"name={fw_name}"])
    steps["firewall"] = "removed"

    cp_dll = PROGRAMDATA_DIR / "AllConnectUnlock.dll"
    if cp_dll.is_file():
        _run_cmd(["regsvr32", "/u", "/s", str(cp_dll)])
    vcam_dll = PROGRAMDATA_DIR / "AllConnectVCam.dll"
    if vcam_dll.is_file():
        _run_cmd(["regsvr32", "/u", "/s", str(vcam_dll)])

    if sys.platform == "win32":
        import winreg

        _delete_reg_tree_if_exists(
            winreg.HKEY_LOCAL_MACHINE,
            rf"SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{UNLOCK_CLSID}",
        )
        _delete_reg_tree_if_exists(winreg.HKEY_CLASSES_ROOT, rf"CLSID\{UNLOCK_CLSID}")
        _delete_reg_tree_if_exists(
            winreg.HKEY_CLASSES_ROOT, r"CLSID\{A11C0001-7D2B-4E91-9A4C-AC0000000001}"
        )
    steps["credential_provider"] = "unregistered"

    for leftover in (
        cp_dll,
        vcam_dll,
        UNLOCK_DIR / "AllConnectUnlockSvcHost.exe",
        UNLOCK_DIR / "service_host.cmd.txt",
        UNLOCK_DIR / "unlock_service.py",
    ):
        try:
            leftover.unlink(missing_ok=True)
        except Exception:
            pass

    st_ok, st_msg = unregister_share_target_user()
    steps["share_target"] = st_msg if st_ok else f"partial: {st_msg}"
    if sys.platform == "win32":
        _run_cmd(
            [
                "powershell",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-Command",
                "Get-AppxPackage -AllUsers -Name 'Across.AllConnect.ShareTarget' -ErrorAction SilentlyContinue | Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue",
            ]
        )

    return {"ok": True, "steps": steps}


def main() -> None:
    parser = argparse.ArgumentParser(description="All Connect System Setup & Diagnostics")
    parser.add_argument("--status", action="store_true", help="Print JSON status")
    parser.add_argument("--apply-all", action="store_true", help="Run all elevated setup steps")
    parser.add_argument(
        "--register-user-share",
        action="store_true",
        help="Register Sparse MSIX Windows 11 Share Target and Send To shortcut for current user",
    )
    parser.add_argument(
        "--unregister-user-share",
        action="store_true",
        help="Unregister Sparse MSIX Windows 11 Share Target and remove Send To shortcut for current user",
    )
    parser.add_argument(
        "--uninstall",
        action="store_true",
        help="Stop services and remove tasks, firewall rules, and COM DLL registrations",
    )
    args = parser.parse_args()

    if args.uninstall:
        res = run_uninstall()
        print(json.dumps(res, indent=2))
        sys.exit(0)
    elif args.register_user_share:
        ok, msg = register_share_target_user()
        print(json.dumps({"ok": ok, "message": msg}, indent=2))
        sys.exit(0 if ok else 1)
    elif args.unregister_user_share:
        ok, msg = unregister_share_target_user()
        print(json.dumps({"ok": ok, "message": msg}, indent=2))
        sys.exit(0 if ok else 1)
    elif args.apply_all:
        res = run_apply_all()
        print(json.dumps(res, indent=2))
        sys.exit(0 if res.get("ok") else 1)
    else:
        res = get_system_setup_status()
        print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
