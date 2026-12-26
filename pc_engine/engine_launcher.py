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
        choices=("server", "unlock-service", "popup", "transfer-popup", "companion-panel", "multi-app", "system-setup", "unlock-setup"),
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
    if args.mode == "transfer-popup":
        import transfer_popup

        return int(transfer_popup.run_transfer_popup_ui_main() or 0)
    if args.mode == "companion-panel":
        import companion_panel

        companion_panel.run_cli_main()
        return 0
    if args.mode == "multi-app":
        import multi_app

        multi_app.run_cli_main()
        return 0
    if args.mode == "system-setup":
        import traceback
        import system_setup

        try:
            system_setup.main()
        except SystemExit:
            raise
        except Exception as exc:
            import json
            system_setup._log_setup(
                f"[FATAL] system-setup unhandled error:\n{traceback.format_exc()}"
            )
            print(json.dumps({"ok": False, "message": str(exc)}))
            return 1
        return 0
    if args.mode == "unlock-setup":
        import traceback
        import setup_unlock_admin
        from app_paths import get_data_dir

        try:
            return int(setup_unlock_admin.main() or 0)
        except SystemExit:
            raise
        except Exception as exc:
            try:
                log_p = get_data_dir() / "system_setup.log"
                log_p.parent.mkdir(parents=True, exist_ok=True)
                with open(log_p, "a", encoding="utf-8") as fh:
                    fh.write(f"[FATAL] unlock-setup error: {exc}\n{traceback.format_exc()}\n")
            except Exception:
                pass
            return 1

    import server

    server.run_server_main()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
