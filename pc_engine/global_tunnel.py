import asyncio
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from collections.abc import Awaitable, Callable
from pathlib import Path

from app_paths import get_engine_dir
from firebase_sync import normalize_firebase_db_url

_TRY_CF_RE = re.compile(r"https://([a-zA-Z0-9-]+\.trycloudflare\.com)")
_RESERVED_CF_SUBDOMAINS = {"api", "www", "dash", "status", "update", "argotunnel"}


def is_valid_trycloudflare_host(host: str) -> bool:
    """Reject reserved Cloudflare hosts and quick-tunnel subdomains missing a hyphen."""
    clean = str(host or "").strip().lower().rstrip(".")
    if not clean.endswith(".trycloudflare.com"):
        return False
    sub = clean[: -len(".trycloudflare.com")]
    if not sub or "." in sub:
        return False
    if sub in _RESERVED_CF_SUBDOMAINS:
        return False
    if "-" not in sub:
        return False
    return True
DEFAULT_FIREBASE_DB_URL = (
    "https://all-connect2255-default-rtdb.asia-southeast1.firebasedatabase.app"
)


def find_cloudflared_executable(base_dir: Path | None = None) -> str | None:
    """Locate cloudflared.exe in bundled engine dir, installed Program Files, data dir, or PATH."""
    engine_dir = get_engine_dir()
    meipass = getattr(sys, "_MEIPASS", None)
    prog_files = os.environ.get("ProgramFiles", r"C:\Program Files")
    prog_x86 = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
    candidates: list[Path] = [
        engine_dir / "cloudflared.exe",
        engine_dir / "bin" / "cloudflared.exe",
        engine_dir / "_internal" / "cloudflared.exe",
        engine_dir.parent / "engine" / "cloudflared.exe",
        Path(prog_files) / "All Connect" / "engine" / "cloudflared.exe",
        Path(prog_x86) / "All Connect" / "engine" / "cloudflared.exe",
    ]
    if base_dir is not None:
        candidates.extend(
            [
                base_dir / "cloudflared.exe",
                base_dir / "bin" / "cloudflared.exe",
            ]
        )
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
        self._watchdog_task: asyncio.Task | None = None
        self._url_ready = asyncio.Event()
        self._restart_requested = asyncio.Event()
        self._stopping = False
        self._on_url_ready: Callable[[str], Awaitable[None]] | None = None
        self._last_cmd: list[str] = []
        self._is_named: bool = False
        self._consecutive_failures: int = 0
        self._force_restart_now: bool = False
        self._proc_started_at: float = 0.0
        self._network_change_pending: bool = False

    def load_config(self) -> dict:
        default_cfg = {
            "enabled": True,
            "firebase_db_url": DEFAULT_FIREBASE_DB_URL,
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
            str(cfg.get("firebase_db_url", "")).strip() or DEFAULT_FIREBASE_DB_URL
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

        self._last_cmd = cmd
        self._is_named = is_named
        self._supervisor_task = asyncio.create_task(
            self._supervisor_loop(cmd, is_named)
        )
        self._watchdog_task = asyncio.create_task(self._health_watchdog_loop())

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

    def notify_network_change(self) -> None:
        """Signals watchdog to re-verify tunnel health immediately after network switches."""
        self._network_change_pending = True
        self._restart_requested.set()

    def reconnect_now(self) -> None:
        """Triggers an immediate cloudflared restart with reset backoff."""
        self._consecutive_failures = 0
        self._force_restart_now = True
        self._restart_requested.set()
        proc = self._proc
        if proc is not None:
            try:
                self._kill_proc(proc)
            except Exception:
                pass

    @staticmethod
    def _kill_proc(proc: subprocess.Popen[str] | None) -> None:
        if proc is None:
            return
        try:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=2.5)
                except Exception:
                    proc.kill()
        except Exception:
            pass

    @staticmethod
    def _probe_tunnel_health_sync(wss_url: str) -> bool:
        if not wss_url:
            return False
        https_url = wss_url
        if https_url.startswith("wss://"):
            https_url = "https://" + https_url[6:]
        elif https_url.startswith("ws://"):
            https_url = "http://" + https_url[5:]
        req = urllib.request.Request(
            f"{https_url.rstrip('/')}/health",
            method="GET",
            headers={"User-Agent": "AllConnect-Watchdog"},
        )
        try:
            with urllib.request.urlopen(req, timeout=6.0) as resp:
                return 200 <= resp.status < 300
        except Exception:
            return False

    async def _health_watchdog_loop(self) -> None:
        """Monitors cloudflared startup (25s) + public /health reachability every 15s."""
        while not self._stopping:
            try:
                triggered_by_network = False
                try:
                    await asyncio.wait_for(self._restart_requested.wait(), timeout=15.0)
                    self._restart_requested.clear()
                    triggered_by_network = self._network_change_pending
                    self._network_change_pending = False
                    await asyncio.sleep(1.5)
                except TimeoutError:
                    pass

                if self._stopping:
                    break
                proc = self._proc
                if proc is None or proc.poll() is not None:
                    continue

                # 25-second startup watchdog for quick tunnels that never emitted a valid URL
                if not self._is_named and not self.wss_url:
                    if (
                        self._proc_started_at > 0.0
                        and (time.monotonic() - self._proc_started_at) >= 25.0
                    ):
                        print(
                            "[GLOBAL WATCHDOG] Tunnel startup exceeded 25s without URL — restarting cloudflared..."
                        )
                        self._proc_started_at = time.monotonic()
                        await asyncio.to_thread(self._kill_proc, proc)
                    continue

                if not self.wss_url:
                    continue

                ok = await asyncio.to_thread(self._probe_tunnel_health_sync, self.wss_url)
                if ok:
                    self._consecutive_failures = 0
                    continue

                self._consecutive_failures += 1
                if triggered_by_network or self._consecutive_failures >= 2:
                    reason = (
                        "Network changed & health probe failed"
                        if triggered_by_network
                        else "Tunnel stalled"
                    )
                    print(f"[GLOBAL WATCHDOG] {reason} — restarting cloudflared cleanly...")
                    self._consecutive_failures = 0
                    await asyncio.to_thread(self._kill_proc, proc)
            except asyncio.CancelledError:
                raise
            except Exception:
                await asyncio.sleep(5.0)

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

        backoff_steps = (2.0, 5.0, 10.0, 20.0, 30.0)
        attempt = 0

        while not self._stopping:
            if not is_named:
                self.wss_url = ""
            self._consecutive_failures = 0
            try:
                self._proc_started_at = time.monotonic()
                self._proc = subprocess.Popen(cmd, **kwargs)
            except Exception as exc:
                print(f"[GLOBAL] Failed to launch cloudflared: {exc}")
                delay = backoff_steps[min(attempt, len(backoff_steps) - 1)]
                attempt += 1
                await asyncio.sleep(delay)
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
                            if match and is_valid_trycloudflare_host(match.group(1)):
                                announced_this_run = True
                                attempt = 0
                                self.wss_url = f"wss://{match.group(1).lower()}"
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
                await asyncio.to_thread(self._kill_proc, proc)

            if self._stopping:
                break

            if self._force_restart_now:
                self._force_restart_now = False
                attempt = 0
                print("[GLOBAL] Manual tunnel reconnect requested...")
                await asyncio.sleep(0.35)
                continue

            delay = backoff_steps[min(attempt, len(backoff_steps) - 1)]
            attempt += 1
            print(f"[GLOBAL] Tunnel disconnected — restarting automatically in {int(delay)}s...")
            await asyncio.sleep(delay)

    async def stop(self) -> None:
        self._stopping = True
        self._restart_requested.set()
        if self._watchdog_task is not None:
            self._watchdog_task.cancel()
            try:
                await self._watchdog_task
            except asyncio.CancelledError:
                pass
            self._watchdog_task = None
        if self._proc is not None:
            await asyncio.to_thread(self._kill_proc, self._proc)
            self._proc = None

        if self._supervisor_task is not None:
            self._supervisor_task.cancel()
            try:
                await self._supervisor_task
            except asyncio.CancelledError:
                pass
            self._supervisor_task = None
