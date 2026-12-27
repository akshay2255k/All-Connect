# -*- mode: python ; coding: utf-8 -*-
"""PyInstaller onedir spec for All Connect Engine (AllConnectEngine.exe)."""

import os
import shutil
from pathlib import Path
from PyInstaller.utils.hooks import collect_all, collect_submodules

ROOT_DIR = Path(SPECPATH).resolve().parent
ENGINE_DIR = ROOT_DIR / "pc_engine"
ICON_PATH = ROOT_DIR / "windows_app" / "windows" / "runner" / "resources" / "app_icon.ico"

binaries = []
datas = [
    (str(ENGINE_DIR / "assets" / "notif_icons"), "assets/notif_icons"),
]
if ICON_PATH.is_file():
    datas.append((str(ICON_PATH), "assets"))
hiddenimports = [
    "engine_launcher",
    "server",
    "adaptive_ai",
    "adaptive_ml",
    "plugin_loader",
    "unlock_service",
    "notification_popup",
    "companion_panel",
    "multi_app",
    "system_setup",
    "setup_unlock_admin",
    "setup_autostart",
    "additional_packs",
    "volume_booster",
    "app_paths",
    "bt_audio",
    "call_audio",
    "config",
    "controls",
    "discovery",
    "file_transfer",
    "firebase_sync",
    "global_tunnel",
    "laser_overlay",
    "pc_screen",
    "security",
    "send_to_phone",
    "system_info",
    "transfer_popup",
    "universal_input",
    "usb_bridge",
    "vcam_manager",
    "vlc_cinema",
    "PyQt6",
    "PyQt6.QtCore",
    "PyQt6.QtGui",
    "PyQt6.QtWidgets",
    "PyQt6.sip",
    "PIL",
    "PIL.Image",
    "PIL.ImageGrab",
    "PIL.ImageOps",
    "qrcode",
    "psutil",
    "pyperclip",
    "tkinter",
    "tkinter.filedialog",
    "tkinter.messagebox",
    "websockets",
    "cryptography",
    "win32service",
    "win32timezone",
    "winrt.windows.devices.bluetooth",
    "winrt.windows.devices.bluetooth.rfcomm",
    "winrt.windows.devices.enumeration",
    "winrt.windows.devices.radios",
    "winrt.windows.networking",
    "winrt.windows.networking.sockets",
    "winrt.windows.applicationmodel.calls",
    "winrt.windows.media.audio",
    "winrt.windows.security.cryptography",
    "winrt.windows.storage.streams",
]

for pkg in ("sounddevice", "_sounddevice_data", "numpy", "winrt"):
    try:
        pkg_datas, pkg_bins, pkg_hidden = collect_all(pkg)
        datas.extend(pkg_datas)
        binaries.extend(pkg_bins)
        hiddenimports.extend(pkg_hidden)
    except Exception:
        pass

for sub_pkg in ("zeroconf", "websockets", "cryptography"):
    try:
        hiddenimports.extend(collect_submodules(sub_pkg))
    except Exception:
        pass

# Optional extra binaries stay handled by Inno Setup or build_release.ps1 to avoid PyInstaller 6 _internal duplication.

a = Analysis(
    [str(ENGINE_DIR / "engine_launcher.py")],
    pathex=[str(ENGINE_DIR)],
    binaries=binaries,
    datas=datas,
    hiddenimports=list(dict.fromkeys(hiddenimports)),
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=["matplotlib", "scipy", "pandas", "pytest", "IPython"],
    noarchive=False,
)

pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="AllConnectEngine",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=str(ICON_PATH) if ICON_PATH.is_file() else None,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name="AllConnectEngine",
)
