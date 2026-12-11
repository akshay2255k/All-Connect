import json
import os
import socket
import subprocess
import sys
from pathlib import Path

IPC_HOST = "127.0.0.1"
IPC_PORT = 8767


def _show_popup(title: str, message: str, is_error: bool = False) -> None:
    try:
        import tkinter as tk
        from tkinter import messagebox

        root = tk.Tk()
        root.withdraw()
        root.attributes("-topmost", True)
        if is_error:
            messagebox.showerror(title, message, parent=root)
        else:
            messagebox.showinfo(title, message, parent=root)
        root.destroy()
    except Exception:
        print(f"[{title}] {message}")


def _pick_files_dialog() -> list[str]:
    import tkinter as tk
    from tkinter import filedialog

    root = tk.Tk()
    root.withdraw()
    root.attributes("-topmost", True)
    selected = filedialog.askopenfilenames(
        title="All Connect • Select Files to Send to Phone"
    )
    root.destroy()
    return list(selected)


def install_windows_sendto() -> None:
    """Windows-ലെ Right-Click > Send to മെനുവിൽ 'All Connect' ഷോർട്ട്കട്ട് ചേർക്കുന്നു."""
    if sys.platform != "win32":
        print("Windows Send To shortcut is supported on Windows only.")
        return

    appdata = os.environ.get("APPDATA", "")
    if not appdata:
        print("Could not locate APPDATA folder.")
        return

    sendto_dir = Path(appdata) / "Microsoft" / "Windows" / "SendTo"
    sendto_dir.mkdir(parents=True, exist_ok=True)
    shortcut_path = sendto_dir / "All Connect.lnk"

    script_path = Path(__file__).resolve()
    python_exe = Path(sys.executable).resolve()
    pythonw_exe = python_exe.with_name("pythonw.exe")
    target_exe = pythonw_exe if pythonw_exe.is_file() else python_exe

    ps_script = (
        "$ws = New-Object -ComObject WScript.Shell; "
        f"$sc = $ws.CreateShortcut('{str(shortcut_path).replace(chr(39), chr(39)*2)}'); "
        f"$sc.TargetPath = '{str(target_exe).replace(chr(39), chr(39)*2)}'; "
        f"$sc.Arguments = '\"{str(script_path)}\"'; "
        f"$sc.WorkingDirectory = '{str(script_path.parent).replace(chr(39), chr(39)*2)}'; "
        "$sc.Description = 'Send files to phone with All Connect Turbo'; "
        "$sc.Save();"
    )

    subprocess.run(
        ["powershell", "-NoProfile", "-Command", ps_script],
        check=True,
    )
    print(f"[OK] Added to Windows Send To menu: {shortcut_path}")
    print("Now Right-Click any file(s) -> Show more options -> Send to -> All Connect!")


def send_paths_to_server(paths: list[str], silent_ui: bool = False) -> None:
    valid = [str(Path(p).resolve()) for p in paths if Path(p).exists()]
    if not valid:
        msg = "No valid files selected."
        if silent_ui:
            _show_popup("All Connect", msg, is_error=True)
        else:
            print(msg)
        return

    payload = (json.dumps({"action": "send_files", "paths": valid}) + "\n").encode(
        "utf-8"
    )

    try:
        with socket.create_connection((IPC_HOST, IPC_PORT), timeout=4.0) as sock:
            sock.sendall(payload)
            data = b""
            while not data.endswith(b"\n"):
                chunk = sock.recv(4096)
                if not chunk:
                    break
                data += chunk
        resp = json.loads(data.decode("utf-8"))
        ok = bool(resp.get("ok", False))
        msg = str(resp.get("message", ""))
        if not ok:
            if silent_ui:
                _show_popup("All Connect", msg, is_error=True)
            else:
                print(f"[ERROR] {msg}")
        else:
            if not silent_ui:
                print(f"[OK] {msg}")
    except ConnectionRefusedError:
        msg = "All Connect PC server is not running.\nStart 'python server.py' first."
        if silent_ui:
            _show_popup("All Connect", msg, is_error=True)
        else:
            print(f"[ERROR] {msg}")
    except Exception as exc:
        msg = f"Failed to start transfer: {exc}"
        if silent_ui:
            _show_popup("All Connect", msg, is_error=True)
        else:
            print(f"[ERROR] {msg}")


def main() -> None:
    args = sys.argv[1:]
    if "--install-sendto" in args:
        install_windows_sendto()
        return

    is_pythonw = Path(sys.executable).name.lower() == "pythonw.exe"
    if not args:
        picked = _pick_files_dialog()
        if not picked:
            return
        send_paths_to_server(picked, silent_ui=is_pythonw)
    else:
        send_paths_to_server(args, silent_ui=is_pythonw)


if __name__ == "__main__":
    main()