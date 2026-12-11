import asyncio
import os
import shutil
import subprocess
import sys
from pathlib import Path

USB_TUNNEL_PORT = 8769


def find_adb_executable() -> str | None:
    """സിസ്റ്റത്തിലെ adb.exe പാത്ത് കണ്ടുപിടിക്കുന്നു."""
    found = shutil.which("adb")
    if found:
        return found

    if sys.platform == "win32":
        local_app_data = os.environ.get("LOCALAPPDATA", "")
        if local_app_data:
            candidate = (
                Path(local_app_data)
                / "Android"
                / "Sdk"
                / "platform-tools"
                / "adb.exe"
            )
            if candidate.is_file():
                return str(candidate)
    return None


def _run_adb(adb_exe: str, args: list[str], timeout: float = 4.0) -> tuple[int, str]:
    kwargs: dict = {
        "capture_output": True,
        "text": True,
        "timeout": timeout,
    }
    if sys.platform == "win32":
        kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
    try:
        proc = subprocess.run([adb_exe, *args], **kwargs)
        return proc.returncode, (proc.stdout or "")
    except Exception:
        return -1, ""


def _list_usb_serials(adb_exe: str) -> list[str]:
    """വയർലെസ്സ് ADB ഒഴിവാക്കി യഥാർത്ഥ USB കേബിൾ വഴി കണക്റ്റ് ചെയ്ത ഫോണുകൾ മാത്രം എടുക്കുന്നു."""
    code, out = _run_adb(adb_exe, ["devices"])
    if code != 0:
        return []

    serials: list[str] = []
    for line in out.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and parts[1] == "device":
            serial = parts[0]
            # IP:Port (wireless adb) അല്ലെങ്കിൽ emulator ഒഴിവാക്കുന്നു
            if ":" not in serial and not serial.startswith("emulator-"):
                serials.append(serial)
    return serials


class UsbBridgeManager:
    """USB കേബിൾ കുത്തുമ്പോൾ തനിയെ ADB Reverse ടണൽ (8769 -> 8766) ഓൺ ആക്കുന്നു."""

    def __init__(self, target_port: int = 8766, usb_port: int = USB_TUNNEL_PORT) -> None:
        self.target_port = target_port
        self.usb_port = usb_port
        self.adb_exe = find_adb_executable()
        self._active_serials: set[str] = set()
        self._task: asyncio.Task | None = None

    async def start(self) -> None:
        if not self.adb_exe:
            print("[USB TURBO] adb.exe not found — Wi-Fi only mode.")
            return
        self._task = asyncio.create_task(self._watch_loop())

    async def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
            self._task = None

        if self.adb_exe and self._active_serials:
            for serial in list(self._active_serials):
                await asyncio.to_thread(
                    _run_adb,
                    self.adb_exe,
                    ["-s", serial, "reverse", "--remove", f"tcp:{self.usb_port}"],
                )
            self._active_serials.clear()

    async def _watch_loop(self) -> None:
        assert self.adb_exe is not None
        while True:
            try:
                current = set(await asyncio.to_thread(_list_usb_serials, self.adb_exe))

                # പുതുതായി കുത്തിയ USB ഫോണുകളിൽ ടണൽ ഓൺ ആക്കുന്നു
                for serial in current - self._active_serials:
                    code, _ = await asyncio.to_thread(
                        _run_adb,
                        self.adb_exe,
                        [
                            "-s",
                            serial,
                            "reverse",
                            f"tcp:{self.usb_port}",
                            f"tcp:{self.target_port}",
                        ],
                    )
                    if code == 0:
                        self._active_serials.add(serial)
                        print(
                            f"[USB TURBO] USB cable ready ({serial}) — "
                            f"Wi-Fi + USB Dual-Channel enabled!"
                        )

                # ഊരിയ ഫോണുകൾ ലിസ്റ്റിൽ നിന്ന് നീക്കുന്നു
                for removed in list(self._active_serials - current):
                    self._active_serials.discard(removed)
                    print(
                        f"[USB TURBO] USB cable disconnected ({removed}) — "
                        "Wi-Fi only mode."
                    )
            except asyncio.CancelledError:
                raise
            except Exception:
                pass

            await asyncio.sleep(3.0)