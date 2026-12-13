"""
Dynamic runtime path resolution for All Connect PC Engine.
Works identically in development mode and PyInstaller frozen executables,
for any Windows username, drive letter, or OEM laptop.
"""

from __future__ import annotations

import os
from pathlib import Path
import sys


def is_frozen() -> bool:
    return bool(getattr(sys, "frozen", False))


def get_engine_dir() -> Path:
    if is_frozen():
        return Path(sys.executable).resolve().parent
    return Path(__file__).resolve().parent


def get_data_dir() -> Path:
    engine_dir = get_engine_dir()
    if not is_frozen() and os.access(engine_dir, os.W_OK):
        return engine_dir
    local_app = Path(
        os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    )
    data_dir = local_app / "AllConnect"
    data_dir.mkdir(parents=True, exist_ok=True)
    return data_dir


def get_programdata_dir() -> Path:
    base = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData"))
    p = base / "AllConnect"
    return p


def get_downloads_dir() -> Path:
    d = Path.home() / "Downloads" / "All Connect"
    d.mkdir(parents=True, exist_ok=True)
    return d
