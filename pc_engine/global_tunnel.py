import asyncio
import json
import os
import re
import shutil
import subprocess
import sys
from collections.abc import Awaitable, Callable
from pathlib import Path

from app_paths import get_engine_dir
from firebase_sync import normalize_firebase_db_url

_TRY_CF_RE = re.compile(r"https://([a-zA-Z0-9-]+\.trycloudflare\.com)")


def find_cloudflared_executable(base_dir: Path) -> str | None:
    """Locate cloudflared.exe in bundled engine dir, data dir, PATH, or WinGet."""
    engine_dir = get_engine_dir()
    meipass = getattr(sys, "_MEIPASS", None)
    candidates: list[Path] = [
        engine_dir / "cloudflared.exe",
        engine_dir / "bin" / "cloudflared.exe",
        engine_dir / "_internal" / "cloudflared.exe",
        base_dir / "cloudflared.exe",
        base_dir / "bin" / "cloudflared.exe",
    ]
    if meipass:
        candidates.insert(2, Path(meipass) / "cloudflared.exe")
    for path in candidates:
        if path.is_file():
            return str(path)

    found = shutil.which("cloudflared")
    if found:
        return found

    extra_candidates: list[Path] = []
    if sys.platform == "win32":
        local_app = os.environ.get("LOCALAPPDATA", "")
        prog_files = os.environ.get("ProgramFiles", r"C:\Program Files")
        prog_x86 = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
        if local_app:
            extra_candidates.append(
                Path(local_app)
                / "Microsoft"
                / "WinGet"
                / "Links"
                / "cloudflared.exe"
            )
        extra_candidates.extend(
            [
                Path(prog_x86) / "cloudflared" / "cloudflared.exe",
                Path(prog_files) / "cloudflared" / "cloudflared.exe",
            ]
        )

    for path in extra_candidates:
        if path.is_file():
            return str(path)
    return None


class GlobalTunnelManager:
    """Cloudflare Tunnel Global WSS ."""

    def __init__(self, local_port: int, base_dir: Path) -> None:
        self.local_port = local_port
        self.base_dir = base_dir
        self.config_path = base_dir / "global_tunnel_config.json"
        self.cloudflared_exe = find_cloudflared_executable(base_dir)
        self.wss_url: str = ""
        self.firebase_db_url: str = ""
        self._proc: subprocess.Popen[str] | None = None
        self._supervisor_task: asyncio.Task | None = None
        self._url_ready = asyncio.Event()
        self._stopping = False
        self._on_url_ready: Callable[[str], Awaitable[None]] | None = None

    def load_config(self) -> dict:
        default_cfg = {
            "enabled": True,
            "firebase_db_url": "",
            "named_tunnel_token": "",
            "custom_wss_url": "",
        }
        changed = False
        if not self.config_path.is_file():
            changed = True
            cfg = dict(default_cfg)
        else:
            cfg = dict(default_cfg)
            try:
                data = json.loads(self.config_path.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    for k in default_cfg:
                        if k not in data:
                            changed = True
                    cfg.update(data)
            except Exception:
                changed = True

        if changed:
            try:
                self.config_path.write_text(
                    json.dumps(cfg, indent=2),
                    encoding="utf-8",
                )
            except OSError:
                pass

        self.firebase_db_url = normalize_firebase_db_url(
            str(cfg.get("firebase_db_url", ""))
        )
        return cfg

    async def start(
        self,
        wait_timeout: float = 10.0,
        on_url_ready: Callable[[str], Awaitable[None]] | None = None,
    ) -> str:
        self._on_url_ready = on_url_ready
        self._stopping = False
        cfg = self.load_config()

        if not cfg.get("enabled", True):
            print("[GLOBAL] Global Tunnel disabled in global_tunnel_config.json")
            return ""

        self.cloudflared_exe = find_cloudflared_executable(self.base_dir)
        if not self.cloudflared_exe:
            print(
                "[GLOBAL] cloudflared not installed — Local Wi-Fi only.\n"
                "         Install once: winget install --id Cloudflare.cloudflared -e"
            )
            return ""

        named_token = str(cfg.get("named_tunnel_token", "")).strip()
        custom_url = str(cfg.get("custom_wss_url", "")).strip().rstrip("/")

        if named_token and custom_url:
            if custom_url.startswith("https://"):
                custom_url = "wss://" + custom_url[len("https://") :]
            elif not custom_url.startswith("wss://"):
                custom_url = "wss://" + custom_url
            cmd = [
                self.cloudflared_exe,
                "tunnel",
                "--no-autoupdate",
                "run",
                "--token",
                named_token,
            ]
            self.wss_url = custom_url
            self._url_ready.set()
            is_named = True
        else:
            cmd = [
                self.cloudflared_exe,
                "tunnel",
                "--url",
                f"http://127.0.0.1:{self.local_port}",
                "--no-autoupdate",
            ]
            is_named = False

        self._supervisor_task = asyncio.create_task(
            self._supervisor_loop(cmd, is_named)
        )

        if not self._url_ready.is_set():
            print("[GLOBAL] Starting Cloudflare Global Tunnel...")
            try:
                await asyncio.wait_for(self._url_ready.wait(), timeout=wait_timeout)
            except TimeoutError:
                print(
                    "[GLOBAL] Tunnel is still connecting in background — "
                    "URL will auto-sync once ready."
                )

        return self.wss_url

    async def _supervisor_loop(self, cmd: list[str], is_named: bool) -> None:
        kwargs: dict = {
            "stdout": subprocess.PIPE,
            "stderr": subprocess.STDOUT,
            "text": True,
            "encoding": "utf-8",
            "errors": "replace",
            "bufsize": 1,
        }
        if sys.platform == "win32":
            kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW

        while not self._stopping:
            if not is_named:
                self.wss_url = ""
            try:
                self._proc = subprocess.Popen(cmd, **kwargs)
            except Exception as exc:
                print(f"[GLOBAL] Failed to launch cloudflared: {exc}")
                await asyncio.sleep(8.0)
                continue

            proc = self._proc
            announced_this_run = False
            try:
                if proc.stdout is not None:
                    while not self._stopping:
                        line = await asyncio.to_thread(proc.stdout.readline)
                        if not line:
                            break
                        if not is_named and not announced_this_run:
                            match = _TRY_CF_RE.search(line)
                            if match:
                                announced_this_run = True
                                self.wss_url = f"wss://{match.group(1)}"
                                self._url_ready.set()
                                print(f"[GLOBAL READY] {self.wss_url}")
                                if self._on_url_ready is not None:
                                    try:
                                        await self._on_url_ready(self.wss_url)
                                    except Exception:
                                        pass
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            finally:
                if proc.poll() is None:
                    try:
                        proc.terminate()
                    except Exception:
                        pass

            if self._stopping:
                break

            print("[GLOBAL] Tunnel disconnected — restarting automatically in 5s...")
            await asyncio.sleep(5.0)

    async def stop(self) -> None:
        self._stopping = True
        if self._proc is not None:
            try:
                self._proc.terminate()
                await asyncio.to_thread(self._proc.wait, 3)
            except Exception:
                try:
                    self._proc.kill()
                except Exception:
                    pass
            self._proc = None

        if self._supervisor_task is not None:
            self._supervisor_task.cancel()
            try:
                await self._supervisor_task
            except asyncio.CancelledError:
                pass
            self._supervisor_task = None
