import asyncio


from call_audio import CallAudioBridge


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
        self._last_wake_ts: float = 0.0

    def set_paired_phone_bt(self, mac: str = "", name: str = "") -> None:
        self._paired_phone_bt_mac = (mac or "").strip().upper()
        self._paired_phone_bt_name = (name or "").strip()

    async def try_winrt_bt_reconnect(self, mac: str = "", name: str = "", force: bool = False) -> bool:
        """Non-blocking WinRT Bluetooth audio profile wake for bonded phone."""
        import re
        import sys
        import time

        if sys.platform != "win32":
            return False
        now = time.monotonic()
        if not force and (now - self._last_wake_ts) < 30.0:
            return False
        self._last_wake_ts = now

        target_mac = (mac or self._paired_phone_bt_mac or "").strip().replace(":", "").replace("-", "").upper()
        if target_mac and not re.fullmatch(r"[0-9A-F]{12}", target_mac):
            target_mac = ""
        target_name = (name or self._paired_phone_bt_name or "").strip().lower()
        if not target_mac and not target_name:
            return False

        try:
            from winrt.windows.devices.enumeration import DeviceInformation
            from winrt.windows.media.audio import (
                AudioPlaybackConnection,
                AudioPlaybackConnectionOpenResultStatus,
            )
            selector = AudioPlaybackConnection.get_device_selector()
            devices = await DeviceInformation.find_all_async_aqs_filter(selector)
            if not devices:
                return False
            for dev in devices:
                d_name = (dev.name or "").lower()
                d_id = (dev.id or "").upper()
                if (target_name and (target_name in d_name or d_name in target_name)) or (
                    target_mac and target_mac in d_id
                ):
                    conn = AudioPlaybackConnection.try_create_from_id(dev.id)
                    if conn is not None:
                        await conn.start_async()
                        res = await conn.open_async()
                        await asyncio.sleep(0.35)
                        ok = res.status == AudioPlaybackConnectionOpenResultStatus.SUCCESS
                        try:
                            conn.close()
                        except Exception:
                            pass
                        if ok:
                            return True
            return False
        except Exception:
            return False

    async def try_reconnect_profile(self, preferred_name: str = "", force: bool = False) -> bool:
        """
        Non-blocking check and gentle WinRT wake when paired phone returns in range.
        Never disturbs an already active A2DP/HFP link.
        """
        if self._active:
            return True
        name = (preferred_name or self._paired_phone_bt_name or "").strip()
        try:
            if await self.has_windows_hfp_device(preferred_name=name):
                return True
            return await self.try_winrt_bt_reconnect(name=name, force=force)
        except Exception:
            return False

    def stop_call_audio_bridge(self) -> None:
        """Legacy no-op alias kept for backwards compatibility."""
        return None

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
                        try:
                            from winrt.windows.media.audio import AudioPlaybackConnectionState
                            def _on_state_changed(sender, _args):
                                try:
                                    if sender.state != AudioPlaybackConnectionState.OPENED:
                                        self._active = False
                                except Exception:
                                    pass
                            conn.add_state_changed(_on_state_changed)
                        except Exception:
                            pass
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
                    if "hands-free" in name or "hfp" in name or "bluetooth" in name:
                        if not pref:
                            earbud_markers = ("buds", "airpods", "nirvana", "airdopes", "tws", "headset", "headphones", "neckband")
                            if any(em in name for em in earbud_markers):
                                continue
                            return True
                        tokens = [t for t in pref.split() if len(t) >= 3]
                        if any(t in name for t in tokens):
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


async def trigger_offline_bt_hotspot(
    phone_name: str = "",
    phone_bt_name: str = "",
    shared_key_bytes: bytes | None = None,
) -> tuple[bool, str]:
    """Triggers Android KeepAliveService RFCOMM hotspot server over Bluetooth when LAN/Cloud are offline."""
    import hashlib
    import hmac
    import json
    import subprocess
    import sys
    import time
    import uuid

    if sys.platform != "win32":
        return False, "Offline Bluetooth Hotspot is only supported on Windows."
    if not shared_key_bytes:
        return False, "No paired device key available for Bluetooth Hotspot."

    try:
        from winrt.windows.devices.bluetooth import BluetoothDevice
        from winrt.windows.devices.bluetooth.rfcomm import RfcommServiceId
        from winrt.windows.devices.enumeration import DeviceInformation
        from winrt.windows.networking.sockets import StreamSocket
        from winrt.windows.storage.streams import DataReader, DataWriter, UnicodeEncoding
    except Exception as exc:
        return False, f"Windows Bluetooth RFCOMM unavailable: {exc}"

    HOTSPOT_UUID = uuid.UUID("8f3e6c1d-4b2a-4d7e-9a15-7c8b9e0f1a2c")
    tokens = [
        t.lower()
        for t in f"{phone_name} {phone_bt_name}".replace("_", " ").split()
        if len(t) >= 3
    ]

    try:
        selector = BluetoothDevice.get_device_selector()
        devs = await DeviceInformation.find_all_async(selector)
        candidates = []
        for dev in devs:
            dname = (dev.name or "").strip()
            if not dname:
                continue
            low = dname.lower()
            earbud_markers = ("buds", "airpods", "tws", "headset", "headphones", "neckband")
            if any(em in low for em in earbud_markers):
                continue
            score = sum(1 for t in tokens if t in low)
            candidates.append((score, dev))
        candidates.sort(key=lambda item: item[0], reverse=True)
        if not candidates:
            return False, "No paired Bluetooth phone found."

        service_id = RfcommServiceId.from_uuid(HOTSPOT_UUID)
        for score, dev in candidates:
            if tokens and score == 0 and len(candidates) > 1:
                continue
            bt_dev = None
            sock = None
            try:
                bt_dev = await BluetoothDevice.from_id_async(dev.id)
                if bt_dev is None:
                    continue
                svc_res = await bt_dev.get_rfcomm_services_for_id_async(service_id)
                if not svc_res or len(svc_res.services) == 0:
                    continue
                svc = svc_res.services[0]
                sock = StreamSocket()
                await asyncio.wait_for(
                    sock.connect_async(svc.connection_host_name, svc.connection_service_name),
                    timeout=8.0,
                )
                ts = int(time.time())
                msg = f"enable_hotspot\n{ts}".encode("utf-8")
                sig = hmac.new(shared_key_bytes, msg, hashlib.sha256).hexdigest()
                payload = json.dumps({"cmd": "enable_hotspot", "ts": ts, "sig": sig}) + "\n"

                writer = DataWriter(sock.output_stream)
                writer.unicode_encoding = UnicodeEncoding.UTF8
                writer.write_string(payload)
                await writer.store_async()

                reader = DataReader(sock.input_stream)
                reader.unicode_encoding = UnicodeEncoding.UTF8
                n = await asyncio.wait_for(reader.load_async(1024), timeout=8.0)
                resp_raw = reader.read_string(n) if n > 0 else ""
                resp = json.loads(resp_raw.strip() or "{}")
                if not resp.get("ok"):
                    return False, str(resp.get("message") or "Phone declined hotspot trigger.")

                ssid = str(resp.get("ssid") or "").strip()
                if ssid:
                    try:
                        creation_flags = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
                        subprocess.Popen(
                            ["netsh", "wlan", "connect", f"name={ssid}"],
                            creationflags=creation_flags,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                        )
                    except Exception:
                        pass
                return True, str(resp.get("message") or f"Hotspot trigger sent to {dev.name}")
            except Exception:
                continue
            finally:
                if sock is not None:
                    try:
                        sock.close()
                    except Exception:
                        pass
        return False, "Could not reach All Connect Bluetooth Hotspot service on phone."
    except Exception as exc:
        return False, f"Bluetooth hotspot trigger failed: {exc}"
