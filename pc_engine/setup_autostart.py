import os
import subprocess
import sys
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
SHORTCUT_NAME = "All Connect Server.lnk"


def _startup_shortcut_path() -> Path:
    appdata = os.environ.get("APPDATA", "")
    if not appdata:
        raise RuntimeError("APPDATA environment variable not found.")
    startup_dir = (
        Path(appdata)
        / "Microsoft"
        / "Windows"
        / "Start Menu"
        / "Programs"
        / "Startup"
    )
    startup_dir.mkdir(parents=True, exist_ok=True)
    return startup_dir / SHORTCUT_NAME


def _find_pythonw() -> Path:
    venv_pythonw = BASE_DIR / "venv" / "Scripts" / "pythonw.exe"
    if venv_pythonw.is_file():
        return venv_pythonw
    current_pythonw = Path(sys.executable).resolve().with_name("pythonw.exe")
    if current_pythonw.is_file():
        return current_pythonw
    return Path(sys.executable).resolve()


def install_autostart() -> None:
    if sys.platform != "win32":
        print("Windows Auto-Start is supported on Windows only.")
        return

    shortcut_path = _startup_shortcut_path()
    pythonw = _find_pythonw()
    server_script = BASE_DIR / "server.py"

    ps_script = (
        "$ws = New-Object -ComObject WScript.Shell; "
        f"$sc = $ws.CreateShortcut('{str(shortcut_path).replace(chr(39), chr(39)*2)}'); "
        f"$sc.TargetPath = '{str(pythonw).replace(chr(39), chr(39)*2)}'; "
        f"$sc.Arguments = '\"{str(server_script)}\"'; "
        f"$sc.WorkingDirectory = '{str(BASE_DIR).replace(chr(39), chr(39)*2)}'; "
        "$sc.WindowStyle = 7; "
        "$sc.Description = 'All Connect Secure Background Server'; "
        "$sc.Save();"
    )

    subprocess.run(
        ["powershell", "-NoProfile", "-Command", ps_script],
        check=True,
    )
    print(f"[OK] Silent Auto-Start installed: {shortcut_path}")
    print(f"     Target : {pythonw}")
    print("     Logs   : pc_engine/server.log")
    print("Now All Connect starts silently every time Windows boots!")


def uninstall_autostart() -> None:
    shortcut_path = _startup_shortcut_path()
    if shortcut_path.exists():
        shortcut_path.unlink()
        print(f"[OK] Removed Auto-Start shortcut: {shortcut_path}")
    else:
        print("Auto-Start shortcut was not installed.")


def stop_background_server() -> None:
    if sys.platform != "win32":
        return
    ps_cmd = (
        "Get-CimInstance Win32_Process | "
        "Where-Object { $_.CommandLine -like '*server.py*' -and ($_.CommandLine -like '*pc_engine*' -or $_.CommandLine -like '*AllConnect*') } | "
        "ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Output ('Stopped PID ' + $_.ProcessId) }"
    )
    res = subprocess.run(
        ["powershell", "-NoProfile", "-Command", ps_cmd],
        capture_output=True,
        text=True,
    )
    out = (res.stdout or "").strip()
    print(out if out else "No background All Connect server process found.")


def start_background_now() -> None:
    pythonw = _find_pythonw()
    server_script = BASE_DIR / "server.py"
    subprocess.Popen(
        [str(pythonw), str(server_script)],
        cwd=str(BASE_DIR),
        creationflags=subprocess.DETACHED_PROCESS | subprocess.CREATE_NO_WINDOW,
    )
    print("[OK] All Connect server started silently in background! (Check server.log)")


if __name__ == "__main__":
    args = sys.argv[1:]
    if "--uninstall" in args:
        uninstall_autostart()
    elif "--stop" in args:
        stop_background_server()
    elif "--start" in args:
        start_background_now()
    else:
        install_autostart()