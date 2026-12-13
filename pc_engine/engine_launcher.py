"""
Unified entrypoint for frozen All Connect Engine (PyInstaller onedir build).

Modes:
  --mode server          Start AllConnectServer (default)
  --mode unlock-service  Run Session 0 AllConnectUnlockService (--service)
  --mode popup           Run Notification/Call PyQt6 UI worker (--ui-worker)
  --mode system-setup    Run elevated/status system diagnostics (--status / --apply-all / --uninstall)
  --mode unlock-setup    Run Admin DPAPI credential / key setup (--apply-enroll / --install-vault-blob / ...)
"""

from __future__ import annotations

import argparse
import multiprocessing
from pathlib import Path
import sys


def _ensure_engine_on_path() -> None:
    if not getattr(sys, "frozen", False):
        here = str(Path(__file__).resolve().parent)
        if here not in sys.path:
            sys.path.insert(0, here)


def main() -> int:
    if sys.platform == "win32":
        multiprocessing.freeze_support()
    _ensure_engine_on_path()

    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument(
        "--mode",
        default="server",
        choices=("server", "unlock-service", "popup", "system-setup", "unlock-setup"),
    )
    args, remaining = parser.parse_known_args(sys.argv[1:])
    sys.argv = [sys.argv[0], *remaining]

    if args.mode == "unlock-service":
        import unlock_service

        return int(unlock_service.main() or 0)
    if args.mode == "popup":
        import notification_popup

        notification_popup.run_cli_main()
        return 0
    if args.mode == "system-setup":
        import system_setup

        system_setup.main()
        return 0
    if args.mode == "unlock-setup":
        import setup_unlock_admin

        return int(setup_unlock_admin.main() or 0)

    import server

    server.run_server_main()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
