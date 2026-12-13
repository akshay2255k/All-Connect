import asyncio


def get_pc_bluetooth_info() -> tuple[str, str]:
    """Returns Windows Bluetooth adapter (mac, name)."""
    import sys

    if sys.platform != "win32":
        return "", ""
    try:
        import ctypes
        from ctypes import wintypes

        bth = ctypes.WinDLL("bthprops.cpl")

        class BLUETOOTH_FIND_RADIO_PARAMS(ctypes.Structure):
            _fields_ = [("dwSize", wintypes.DWORD)]

        class BLUETOOTH_RADIO_INFO(ctypes.Structure):
            _fields_ = [
                ("dwSize", wintypes.DWORD),
                ("address", ctypes.c_uint64),
                ("szName", wintypes.WCHAR * 248),
                ("ulClassofDevice", wintypes.ULONG),
                ("lmpSubversion", wintypes.USHORT),
                ("manufacturer", wintypes.USHORT),
            ]

        bth.BluetoothFindFirstRadio.argtypes = [
            ctypes.POINTER(BLUETOOTH_FIND_RADIO_PARAMS),
            ctypes.POINTER(wintypes.HANDLE),
        ]
        bth.BluetoothFindFirstRadio.restype = ctypes.c_void_p
        bth.BluetoothGetRadioInfo.argtypes = [
            wintypes.HANDLE,
            ctypes.POINTER(BLUETOOTH_RADIO_INFO),
        ]
        bth.BluetoothGetRadioInfo.restype = wintypes.DWORD
        bth.BluetoothFindRadioClose.argtypes = [ctypes.c_void_p]
        bth.BluetoothFindRadioClose.restype = wintypes.BOOL
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]

        params = BLUETOOTH_FIND_RADIO_PARAMS(
            dwSize=ctypes.sizeof(BLUETOOTH_FIND_RADIO_PARAMS)
        )
        h_radio = wintypes.HANDLE()
        h_find = bth.BluetoothFindFirstRadio(
            ctypes.byref(params), ctypes.byref(h_radio)
        )
        if not h_find:
            return "", ""
        try:
            info = BLUETOOTH_RADIO_INFO(dwSize=ctypes.sizeof(BLUETOOTH_RADIO_INFO))
            rc = bth.BluetoothGetRadioInfo(h_radio, ctypes.byref(info))
            if rc == 0:
                raw_addr = info.address
                octets = [f"{(raw_addr >> (8 * i)) & 0xFF:02X}" for i in range(5, -1, -1)]
                mac = ":".join(octets)
                return mac, (info.szName or "").strip()
        finally:
            if h_radio.value:
                kernel32.CloseHandle(h_radio)
            bth.BluetoothFindRadioClose(h_find)
    except Exception:
        pass
    return "", ""


class BluetoothAudioBridge:
    """
    Windows 11 Bluetooth A2DP Sink bridge to route Spotify / YouTube media audio
    from the paired phone to the laptop and back.
    """

    def __init__(self) -> None:
        self._connections: list = []
        self._active = False
        self._lock = asyncio.Lock()
        self._paired_phone_bt_mac = ""
        self._paired_phone_bt_name = ""

    def set_paired_phone_bt(self, mac: str = "", name: str = "") -> None:
        self._paired_phone_bt_mac = (mac or "").strip().upper()
        self._paired_phone_bt_name = (name or "").strip()

    async def try_winrt_bt_reconnect(self, mac: str = "", name: str = "") -> bool:
        """Non-blocking WinRT Bluetooth device / audio profile wake for bonded phone."""
        import sys

        if sys.platform != "win32":
            return False
        target_mac = (mac or self._paired_phone_bt_mac or "").strip().replace(":", "").replace("-", "")
        if not target_mac:
            return False

        def _wake() -> bool:
            import subprocess

            ps_cmd = (
                f"$addr = [Convert]::ToUInt64('{target_mac}', 16); "
                "$null = [Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]; "
                "$op = [Windows.Devices.Bluetooth.BluetoothDevice]::FromBluetoothAddressAsync($addr); "
                "$task = [System.WindowsRuntimeSystemExtensions]::AsTask($op); "
                "$task.Wait(2500) | Out-Null; "
                "if ($task.IsCompletedSuccessfully -and $task.Result) { "
                "  $dev = $task.Result; "
                "  if ($dev.ConnectionStatus -eq 'Connected') { exit 0 }; "
                "  $rf = $dev.GetRfcommServicesAsync(); "
                "  $rt = [System.WindowsRuntimeSystemExtensions]::AsTask($rf); "
                "  $rt.Wait(2500) | Out-Null; "
                "  exit 0 "
                "}; exit 1"
            )
            res = subprocess.run(
                ["powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps_cmd],
                capture_output=True,
                timeout=6,
                creationflags=subprocess.CREATE_NO_WINDOW,
            )
            return res.returncode == 0

        try:
            return await asyncio.to_thread(_wake)
        except Exception:
            return False

    async def try_reconnect_profile(self, preferred_name: str = "") -> bool:
        """
        Non-blocking check and gentle WinRT wake when paired phone returns in range.
        """
        if self._active:
            return True
        name = (preferred_name or self._paired_phone_bt_name or "").strip()
        try:
            if await self.has_windows_hfp_device(preferred_name=name):
                return True
            return await self.try_winrt_bt_reconnect(name=name)
        except Exception:
            return False

    @property
    def is_active(self) -> bool:
        return self._active

    async def set_audio_to_pc(
        self, enable: bool, preferred_name: str = ""
    ) -> tuple[bool, str]:
        async with self._lock:
            if not enable:
                await self._close_all_locked()
                return True, "Audio switched back to Phone"

            try:
                from winrt.windows.devices.enumeration import DeviceInformation
                from winrt.windows.media.audio import (
                    AudioPlaybackConnection,
                    AudioPlaybackConnectionOpenResultStatus,
                )
            except ImportError:
                return (
                    False,
                    "Run 'python -m pip install winrt-Windows.Devices.Enumeration winrt-Windows.Media.Audio' for PC audio routing.",
                )

            await self._close_all_locked()

            try:
                selector = AudioPlaybackConnection.get_device_selector()
                devices = await DeviceInformation.find_all_async_aqs_filter(selector)
            except Exception as exc:
                return False, f"Bluetooth audio scan failed: {exc}"

            if not devices or len(devices) == 0:
                return (
                    False,
                    "Pair your phone with laptop via Bluetooth first for audio transfer.",
                )

            dev_list = list(devices)
            pref = preferred_name.strip().lower()
            if pref:
                dev_list.sort(
                    key=lambda d: (
                        0
                        if pref in (d.name or "").lower()
                        or (d.name or "").lower() in pref
                        else 1
                    )
                )

            opened_names: list[str] = []
            for dev in dev_list:
                try:
                    conn = AudioPlaybackConnection.try_create_from_id(dev.id)
                    if conn is None:
                        continue
                    await conn.start_async()
                    result = await conn.open_async()
                    if result.status == AudioPlaybackConnectionOpenResultStatus.SUCCESS:
                        self._connections.append(conn)
                        opened_names.append(dev.name)
                        break
                    else:
                        try:
                            conn.close()
                        except Exception:
                            pass
                except Exception:
                    continue

            if self._connections:
                self._active = True
                dev_name = opened_names[0] if opened_names else "Phone"
                print(f"[BT AUDIO] Streaming phone audio to laptop ({dev_name})")
                return True, f"Audio routed to This PC ({dev_name})"

            return (
                False,
                "Could not connect Bluetooth audio. Make sure phone Bluetooth is ON and paired.",
            )

    async def has_windows_hfp_device(self, preferred_name: str = "") -> bool:
        """Windows- Bluetooth Hands-Free (HFP) ."""
        try:
            from winrt.windows.devices.enumeration import DeviceClass, DeviceInformation

            pref = preferred_name.strip().lower()
            for cls in (DeviceClass.AUDIO_CAPTURE, DeviceClass.AUDIO_RENDER):
                devs = await DeviceInformation.find_all_async(cls)
                for dev in devs:
                    name = (dev.name or "").lower()
                    if "hands-free" in name or "hfp" in name:
                        if not pref or pref in name or "bluetooth" in name:
                            return True
            return False
        except Exception:
            return False

    async def _close_all_locked(self) -> None:
        for conn in self._connections:
            try:
                conn.close()
            except Exception:
                pass
        self._connections.clear()
        if self._active:
            print("[BT AUDIO] Audio returned to phone")
        self._active = False

    async def stop(self) -> None:
        async with self._lock:
            await self._close_all_locked()


class CallAudioBridge:
    """
    Low-latency Windows WASAPI Duplex bridge for active cellular calls.

    Routes audio bidirectionally between:
      1) Paired Phone Bluetooth HFP (Hands-Free) Capture & Render endpoints
      2) Laptop's active external Bluetooth Headset / Earbuds (preferred) or
         wired headset / Laptop Default Communications Speakers & Microphone.

    Strictly excludes the paired phone's own audio endpoints from target
    selection to prevent feedback loops, and supports hot-plug re-binding if a
    Bluetooth headset connects or disconnects mid-call.
    """

    def __init__(self) -> None:
        import threading

        self._lock = threading.Lock()
        self._active = False
        self._stop_evt = threading.Event()
        self._rebind_evt = threading.Event()
        self._worker_thread: threading.Thread | None = None
        self._phone_name = ""
        self._output_label = ""
        self._input_label = ""
        self._last_error = ""
        self._streams: list = []

    @property
    def is_active(self) -> bool:
        return self._active

    @property
    def output_device(self) -> str:
        return self._output_label

    @property
    def input_device(self) -> str:
        return self._input_label

    @property
    def last_error(self) -> str:
        return self._last_error

    @staticmethod
    def _is_phone_device(name_lower: str, phone_tokens: list[str]) -> bool:
        if not name_lower:
            return False
        for tok in phone_tokens:
            if tok and tok in name_lower:
                return True
        return False

    @staticmethod
    def _is_bluetooth_headset_name(name_lower: str) -> bool:
        bt_markers = (
            "bluetooth",
            "bth",
            "hands-free",
            "hfp",
            "buds",
            "airpods",
            "earbuds",
            "tws",
            "neckband",
            "sony",
            "jbl",
            "boat",
            "oneplus",
            "realme",
            "nothing ear",
            "bose",
            "sennheiser",
            "soundcore",
            "anker",
            "qcy",
            "skullcandy",
            "marshall",
            "jabra",
            "plantronics",
            "poly",
            "headset",
            "headphones",
        )
        builtin_markers = (
            "realtek",
            "intel",
            "intel sst",
            "smart sound",
            "amd ",
            "nvidia",
            "conexant",
            "synaptics",
            "cirrus",
            "nahimic",
            "sonic studio",
            "dolby",
            "high definition audio",
            "internal",
            "built-in",
            "speaker (2-",
            "microphone array",
            "stereo mix",
        )
        if any(b in name_lower for b in builtin_markers):
            return False
        return any(m in name_lower for m in bt_markers)

    @staticmethod
    def _clean_device_label(raw_name: str, fallback: str) -> str:
        import re

        clean = (raw_name or "").strip()
        clean = re.sub(r"\s*\([^)]*Hands-Free[^)]*\)\s*", "", clean, flags=re.I).strip()
        clean = re.sub(r"\b(Hands-Free AG Audio|Hands-Free|Stereo)\b", "", clean, flags=re.I).strip(" -()")
        if not clean:
            return fallback
        if len(clean) > 34:
            clean = clean[:31].rstrip() + "..."
        return clean

    @classmethod
    def _select_devices(cls, sd, phone_name: str) -> dict:
        devices = sd.query_devices()
        hostapis = sd.query_hostapis()

        wasapi_idx = None
        for i, api in enumerate(hostapis):
            if "wasapi" in (api.get("name") or "").lower():
                wasapi_idx = i
                break

        def in_preferred_api(dev: dict) -> bool:
            if wasapi_idx is None:
                return True
            return dev.get("hostapi") == wasapi_idx

        phone_raw = (phone_name or "").strip().lower()
        phone_tokens = [t for t in phone_raw.replace("-", " ").replace("_", " ").split() if len(t) >= 3]
        if phone_raw and phone_raw not in phone_tokens:
            phone_tokens.insert(0, phone_raw)

        def is_hfp(name_low: str) -> bool:
            return "hands-free" in name_low or "hfp" in name_low or "ag audio" in name_low

        # 1. Paired phone HFP capture (caller -> laptop) and render (laptop mic -> caller)
        hfp_in = None
        hfp_out = None
        hfp_in_score = -1
        hfp_out_score = -1

        for idx, dev in enumerate(devices):
            if not in_preferred_api(dev):
                continue
            name = (dev.get("name") or "").strip()
            low = name.lower()
            if not is_hfp(low):
                continue
            matches_phone = cls._is_phone_device(low, phone_tokens)
            # Only consider phone's HFP (or generic phone/mobile HFP if unnamed)
            if phone_tokens and not matches_phone:
                continue
            score = 100 if matches_phone else 20
            if dev.get("max_input_channels", 0) > 0 and score > hfp_in_score:
                hfp_in = (idx, dev)
                hfp_in_score = score
            if dev.get("max_output_channels", 0) > 0 and score > hfp_out_score:
                hfp_out = (idx, dev)
                hfp_out_score = score

        # Fallback: if phone name wasn't matched cleanly, accept any HFP device if not already excluded
        if hfp_in is None or hfp_out is None:
            for idx, dev in enumerate(devices):
                if not in_preferred_api(dev):
                    continue
                low = (dev.get("name") or "").lower()
                if not is_hfp(low):
                    continue
                if hfp_in is None and dev.get("max_input_channels", 0) > 0:
                    hfp_in = (idx, dev)
                if hfp_out is None and dev.get("max_output_channels", 0) > 0:
                    hfp_out = (idx, dev)

        # 2. Target Output & Input on Laptop (Prefer External BT Headset / Earbuds, NEVER Phone)
        api_def_out = hostapis[wasapi_idx]["default_output_device"] if wasapi_idx is not None else sd.default.device[1]
        api_def_in = hostapis[wasapi_idx]["default_input_device"] if wasapi_idx is not None else sd.default.device[0]

        def valid_target_dev(idx: int, dev: dict, need_out: bool) -> bool:
            if need_out and dev.get("max_output_channels", 0) <= 0:
                return False
            if not need_out and dev.get("max_input_channels", 0) <= 0:
                return False
            low = (dev.get("name") or "").lower()
            if "loopback" in low or "mapper" in low or "primary sound" in low or "stereo mix" in low:
                return False
            if cls._is_phone_device(low, phone_tokens):
                return False
            if hfp_in and idx == hfp_in[0]:
                return False
            if hfp_out and idx == hfp_out[0]:
                return False
            # Also exclude phone's non-HFP Stereo endpoint
            if phone_tokens and any(tok in low for tok in phone_tokens):
                return False
            return True

        best_out = None
        best_out_rank = -1
        best_out_label = "Laptop Speakers"

        for idx, dev in enumerate(devices):
            if not in_preferred_api(dev) or not valid_target_dev(idx, dev, need_out=True):
                continue
            name = (dev.get("name") or "").strip()
            low = name.lower()
            is_bt_or_ext = cls._is_bluetooth_headset_name(low)
            rank = 0
            if is_bt_or_ext and ("hands-free" in low or "headset" in low):
                rank = 95
            elif is_bt_or_ext:
                rank = 90
            elif "usb" in low:
                rank = 75
            elif idx == api_def_out:
                rank = 60
            else:
                rank = 30
            if rank > best_out_rank:
                best_out_rank = rank
                best_out = (idx, dev)
                if is_bt_or_ext:
                    best_out_label = f"BT Headset: {cls._clean_device_label(name, 'Headset')}"
                elif "usb" in low or "headphone" in low:
                    best_out_label = f"Headset: {cls._clean_device_label(name, 'Headset')}"
                else:
                    best_out_label = "Laptop Speakers"

        best_in = None
        best_in_rank = -1
        best_in_label = "Laptop Mic"

        for idx, dev in enumerate(devices):
            if not in_preferred_api(dev) or not valid_target_dev(idx, dev, need_out=False):
                continue
            name = (dev.get("name") or "").strip()
            low = name.lower()
            is_bt_or_ext = cls._is_bluetooth_headset_name(low)
            rank = 0
            if is_bt_or_ext and ("hands-free" in low or "headset" in low):
                rank = 95
            elif is_bt_or_ext:
                rank = 88
            elif "usb" in low:
                rank = 75
            elif idx == api_def_in:
                rank = 60
            else:
                rank = 30
            if rank > best_in_rank:
                best_in_rank = rank
                best_in = (idx, dev)
                if is_bt_or_ext:
                    best_in_label = f"BT Mic: {cls._clean_device_label(name, 'Headset')}"
                elif "usb" in low or "headset" in low:
                    best_in_label = f"Headset Mic: {cls._clean_device_label(name, 'Headset')}"
                else:
                    best_in_label = "Laptop Mic"

        return {
            "hfp_in": hfp_in,
            "hfp_out": hfp_out,
            "target_out": best_out,
            "target_in": best_in,
            "output_label": best_out_label,
            "input_label": best_in_label,
        }

    @staticmethod
    def _resample_mono(samples, src_rate: float, dst_rate: float):
        import numpy as np

        arr = np.asarray(samples, dtype=np.float32)
        if arr.ndim == 2:
            arr = arr.mean(axis=1)
        if len(arr) == 0 or abs(src_rate - dst_rate) < 1.0:
            return arr
        out_len = max(1, int(round(len(arr) * (dst_rate / src_rate))))
        xp = np.linspace(0.0, 1.0, len(arr), endpoint=False, dtype=np.float32)
        x_new = np.linspace(0.0, 1.0, out_len, endpoint=False, dtype=np.float32)
        return np.interp(x_new, xp, arr).astype(np.float32)

    @staticmethod
    def _snapshot_windows_audio_endpoints() -> tuple[str, ...]:
        """Lists active Windows render/capture endpoints via WinRT without resetting PortAudio."""
        try:
            import asyncio
            from winrt.windows.devices.enumeration import DeviceClass, DeviceInformation

            async def _fetch() -> tuple[str, ...]:
                names: list[str] = []
                for cls in (DeviceClass.AUDIO_RENDER, DeviceClass.AUDIO_CAPTURE):
                    devs = await DeviceInformation.find_all_async(cls)
                    for d in devs:
                        names.append(f"{cls}:{d.id}")
                return tuple(sorted(names))

            return asyncio.run(_fetch())
        except Exception:
            return ()

    def start(self, phone_name: str = "") -> tuple[bool, str]:
        import threading

        clean_phone = (phone_name or "").strip()
        with self._lock:
            self._phone_name = clean_phone
            if self._active and self._worker_thread is not None and self._worker_thread.is_alive():
                self._rebind_evt.set()
                return True, f"Call audio active ({self._output_label})"

            self._stop_evt.clear()
            self._rebind_evt.clear()
            self._active = True
            self._last_error = ""
            t = threading.Thread(
                target=self._run_bridge_loop,
                name="allconnect-call-audio-bridge",
                daemon=True,
            )
            self._worker_thread = t
            t.start()

        # Give worker a brief window to resolve initial devices & labels
        import time

        deadline = time.monotonic() + 1.2
        while time.monotonic() < deadline:
            if self._output_label or self._last_error or not self._active:
                break
            time.sleep(0.05)

        if self._last_error and not self._streams:
            return False, self._last_error
        return True, f"Call audio routed to {self._output_label or 'Laptop Speakers'}"

    def stop(self) -> None:
        with self._lock:
            self._active = False
            self._stop_evt.set()
            self._rebind_evt.set()
            t = self._worker_thread
            self._worker_thread = None
        if t is not None and t.is_alive():
            t.join(timeout=2.0)
        self._close_streams()
        self._output_label = ""
        self._input_label = ""

    def _close_streams(self) -> None:
        streams = list(self._streams)
        self._streams.clear()
        for st in streams:
            try:
                st.stop()
            except Exception:
                pass
            try:
                st.close()
            except Exception:
                pass

    def _open_pair_streams(self, sd, phone_name: str) -> tuple[bool, str]:
        import queue
        import numpy as np

        sel = self._select_devices(sd, phone_name)
        self._output_label = sel["output_label"]
        self._input_label = sel["input_label"]

        hfp_in = sel["hfp_in"]
        hfp_out = sel["hfp_out"]
        target_out = sel["target_out"]
        target_in = sel["target_in"]

        if hfp_in is None or hfp_out is None:
            return (
                False,
                "Waiting for phone Bluetooth Hands-Free (HFP) call endpoint...",
            )
        if target_out is None or target_in is None:
            return False, "No laptop headset or speaker/mic audio endpoint found"

        hfp_in_idx, hfp_in_dev = hfp_in
        hfp_out_idx, hfp_out_dev = hfp_out
        t_out_idx, t_out_dev = target_out
        t_in_idx, t_in_dev = target_in

        hfp_in_sr = float(hfp_in_dev.get("default_samplerate") or 16000.0)
        hfp_out_sr = float(hfp_out_dev.get("default_samplerate") or 16000.0)
        t_out_sr = float(t_out_dev.get("default_samplerate") or 48000.0)
        t_in_sr = float(t_in_dev.get("default_samplerate") or 48000.0)

        t_out_ch = min(2, max(1, int(t_out_dev.get("max_output_channels") or 1)))
        t_in_ch = min(2, max(1, int(t_in_dev.get("max_input_channels") or 1)))
        hfp_in_ch = 1
        hfp_out_ch = 1

        downlink_q: queue.Queue = queue.Queue(maxsize=8)
        uplink_q: queue.Queue = queue.Queue(maxsize=8)
        down_carry = np.empty(0, dtype=np.float32)
        up_carry = np.empty(0, dtype=np.float32)

        def push_nonblocking(q: queue.Queue, chunk) -> None:
            try:
                if q.full():
                    try:
                        q.get_nowait()
                    except queue.Empty:
                        pass
                q.put_nowait(chunk)
            except Exception:
                pass

        def on_hfp_in(indata, frames, time_info, status):
            mono = self._resample_mono(indata[:, 0], hfp_in_sr, t_out_sr)
            push_nonblocking(downlink_q, mono)

        def on_target_out(outdata, frames, time_info, status):
            nonlocal down_carry
            while len(down_carry) < frames:
                try:
                    nxt = downlink_q.get_nowait()
                    down_carry = np.concatenate((down_carry, nxt)) if len(down_carry) else nxt
                except queue.Empty:
                    break
            if len(down_carry) >= frames:
                chunk = down_carry[:frames]
                down_carry = down_carry[frames:]
            elif len(down_carry) > 0:
                chunk = np.pad(down_carry, (0, frames - len(down_carry)))
                down_carry = np.empty(0, dtype=np.float32)
            else:
                chunk = np.zeros(frames, dtype=np.float32)
            for c in range(outdata.shape[1]):
                outdata[:, c] = chunk

        def on_target_in(indata, frames, time_info, status):
            mono = self._resample_mono(indata, t_in_sr, hfp_out_sr)
            push_nonblocking(uplink_q, mono)

        def on_hfp_out(outdata, frames, time_info, status):
            nonlocal up_carry
            while len(up_carry) < frames:
                try:
                    nxt = uplink_q.get_nowait()
                    up_carry = np.concatenate((up_carry, nxt)) if len(up_carry) else nxt
                except queue.Empty:
                    break
            if len(up_carry) >= frames:
                chunk = up_carry[:frames]
                up_carry = up_carry[frames:]
            elif len(up_carry) > 0:
                chunk = np.pad(up_carry, (0, frames - len(up_carry)))
                up_carry = np.empty(0, dtype=np.float32)
            else:
                chunk = np.zeros(frames, dtype=np.float32)
            outdata[:, 0] = chunk

        opened = []
        try:
            st_hfp_in = sd.InputStream(
                device=hfp_in_idx,
                samplerate=hfp_in_sr,
                channels=hfp_in_ch,
                dtype="float32",
                blocksize=max(160, int(round(hfp_in_sr * 0.02))),
                latency="low",
                callback=on_hfp_in,
            )
            opened.append(st_hfp_in)
            st_t_out = sd.OutputStream(
                device=t_out_idx,
                samplerate=t_out_sr,
                channels=t_out_ch,
                dtype="float32",
                blocksize=max(256, int(round(t_out_sr * 0.02))),
                latency="low",
                callback=on_target_out,
            )
            opened.append(st_t_out)
            st_t_in = sd.InputStream(
                device=t_in_idx,
                samplerate=t_in_sr,
                channels=t_in_ch,
                dtype="float32",
                blocksize=max(256, int(round(t_in_sr * 0.02))),
                latency="low",
                callback=on_target_in,
            )
            opened.append(st_t_in)
            st_hfp_out = sd.OutputStream(
                device=hfp_out_idx,
                samplerate=hfp_out_sr,
                channels=hfp_out_ch,
                dtype="float32",
                blocksize=max(160, int(round(hfp_out_sr * 0.02))),
                latency="low",
                callback=on_hfp_out,
            )
            opened.append(st_hfp_out)

            for st in opened:
                st.start()
            self._streams = opened
            print(
                f"[CALL AUDIO] Duplex active: HFP({hfp_in_dev['name']}) <-> "
                f"{self._output_label} / {self._input_label}"
            )
            return True, f"Routed to {self._output_label}"
        except Exception as exc:
            for st in opened:
                try:
                    st.stop()
                except Exception:
                    pass
                try:
                    st.close()
                except Exception:
                    pass
            return False, f"WASAPI duplex start failed: {exc}"

    def _run_bridge_loop(self) -> None:
        import time

        try:
            import numpy as _np  # noqa: F401
            import sounddevice as sd
        except ImportError as exc:
            self._last_error = f"Call audio packages missing ({exc})"
            self._active = False
            return

        last_snapshot = self._snapshot_windows_audio_endpoints()

        while not self._stop_evt.is_set():
            self._close_streams()
            try:
                sd._terminate()
                sd._initialize()
            except Exception:
                pass

            ok, err = self._open_pair_streams(sd, self._phone_name)
            if not ok:
                self._last_error = err
                # Wait briefly for BT SCO/HFP endpoint to come up after acceptRingingCall
                self._rebind_evt.wait(timeout=0.75)
                self._rebind_evt.clear()
                continue

            self._last_error = ""
            # Monitor for mid-call BT headset connect/disconnect or stream failure
            while not self._stop_evt.is_set():
                if self._rebind_evt.wait(timeout=1.5):
                    self._rebind_evt.clear()
                    break
                if not all(getattr(st, "active", False) for st in list(self._streams)):
                    print("[CALL AUDIO] Stream stopped; re-binding audio devices...")
                    break
                cur_snap = self._snapshot_windows_audio_endpoints()
                if cur_snap and cur_snap != last_snapshot:
                    last_snapshot = cur_snap
                    print("[CALL AUDIO] Windows audio endpoints changed mid-call; re-binding...")
                    break

        self._close_streams()
        self._active = False
