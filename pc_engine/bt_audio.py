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

    @staticmethod
    def _is_phone_link_running() -> bool:
        try:
            import psutil

            for proc in psutil.process_iter(["name"]):
                nm = str(proc.info.get("name") or "").lower()
                if nm in ("phoneexperiencehost.exe", "crossdeviceservice.exe"):
                    return True
        except Exception:
            pass
        return False

    @staticmethod
    def _find_hfp_bridge_exe() -> str | None:
        import os
        import shutil
        from pathlib import Path

        local_app = os.environ.get("LOCALAPPDATA", "")
        if local_app:
            alias = Path(local_app) / "Microsoft" / "WindowsApps" / "AllConnectHfpBridge.exe"
            if alias.is_file():
                return str(alias)
        found = shutil.which("AllConnectHfpBridge.exe") or shutil.which("AllConnectHfpBridge")
        return found or None

    async def _run_packaged_hfp_bridge(
        self,
        target: str,
        *,
        check_only: bool = False,
    ) -> dict | None:
        import json
        import os
        import subprocess
        import tempfile
        from pathlib import Path

        bridge_exe = self._find_hfp_bridge_exe()
        if not bridge_exe:
            return None

        tmp_file = Path(tempfile.gettempdir()) / f"allconnect_hfp_{os.getpid()}_{id(self)}.json"
        mode_flag = "--hfp-status" if check_only else "--hfp-connect"
        cmd = [bridge_exe, mode_flag, "--out", str(tmp_file)]
        if target:
            cmd.extend(["--target", target])
        try:
            def _exec() -> dict | None:
                try:
                    tmp_file.unlink(missing_ok=True)
                except OSError:
                    pass
                kwargs = {
                    "stdout": subprocess.DEVNULL,
                    "stderr": subprocess.DEVNULL,
                    "timeout": 10.0,
                }
                if hasattr(subprocess, "CREATE_NO_WINDOW"):
                    kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
                subprocess.run(cmd, **kwargs)
                if tmp_file.is_file():
                    raw = tmp_file.read_text(encoding="utf-8", errors="ignore").strip()
                    tmp_file.unlink(missing_ok=True)
                    if raw:
                        data = json.loads(raw)
                        if isinstance(data, dict):
                            return data
                return None

            return await asyncio.to_thread(_exec)
        except Exception as exc:
            try:
                tmp_file.unlink(missing_ok=True)
            except OSError:
                pass
            return {
                "ok": False,
                "packaged": True,
                "transport_ready": False,
                "native_win_hfp_active": False,
                "message": f"Packaged HFP bridge failed: {exc}",
            }

    async def ensure_windows_hfp_connected(
        self,
        preferred_name: str = "",
        phone_bt_mac: str = "",
        *,
        check_only: bool = False,
    ) -> dict:
        """
        Activates Windows 11 Phone Link's Hands-Free (HFP) transport via WinRT
        PhoneLineTransportDevice (never touches A2DP AudioPlaybackConnection!).
        Prefers the signed Sparse MSIX alias (AllConnectHfpBridge.exe) so Windows 11
        grants Package Identity + bluetooth + phoneCall capability; falls back to
        direct unpackaged WinRT probe and flags Phone Link conflicts clearly.
        """
        import sys

        result: dict = {
            "ok": False,
            "packaged": False,
            "transport_ready": False,
            "native_win_hfp_active": False,
            "device_name": "",
            "device_id": "",
            "access_status": -1,
            "is_registered": False,
            "audio_routing_status": -1,
            "phone_link_running": False,
            "phone_link_conflict": False,
            "status_code": "phone_audio_only",
            "label": "Audio on Phone",
            "message": "",
        }
        if sys.platform != "win32":
            result["message"] = "Windows only"
            return result

        def _classify_hfp_result(res: dict) -> dict:
            acc = int(res.get("access_status", -1) if res.get("access_status") is not None else -1)
            pl_running = bool(res.get("phone_link_running", False))
            msg_low = str(res.get("message") or "").lower()
            is_busy_err = any(
                tok in msg_low
                for tok in ("in use", "busy", "already", "conflict", "held by", "sharing violation", "0x80070020", "0x800700aa")
            )
            if res.get("ok") or res.get("native_win_hfp_active"):
                res["status_code"] = "native_hfp_ready"
                res["label"] = "Native Win11 HFP Ready"
                res["phone_link_conflict"] = False
            elif acc == 3 or "deniedbysystem" in msg_low or "denied by system" in msg_low:
                res["status_code"] = "windows_hfp_restricted"
                res["label"] = "Audio on Phone (Win11 Restricted)"
                res["phone_link_conflict"] = False
                pl_note = (
                    " (Microsoft Phone Link is also running in the background.)"
                    if pl_running
                    else ""
                )
                res["message"] = (
                    "Windows 11 restricts self-signed apps from using phoneLineTransportManagement "
                    f"(DeniedBySystem / status=3); a Microsoft Store-approved certificate is required.{pl_note}"
                )
            elif pl_running and is_busy_err:
                res["status_code"] = "phone_link_conflict"
                res["label"] = "Audio on Phone (Phone Link Active)"
                res["phone_link_conflict"] = True
                res["message"] = (
                    "Microsoft Phone Link is actively holding your phone's Bluetooth Call transport. "
                    "Disable Calls in Phone Link or disconnect your phone there, then click Retry."
                )
            elif any(tok in msg_low for tok in ("not found", "no bluetooth hands-free", "no paired")):
                res["status_code"] = "bt_not_paired"
                res["label"] = "BT Phone Audio Not Paired"
                res["phone_link_conflict"] = False
                if not res.get("message"):
                    res["message"] = (
                        "No matching paired Bluetooth phone Hands-Free transport found. "
                        "Pair your phone in Windows Bluetooth settings and enable 'Phone calls'."
                    )
            else:
                res["status_code"] = "phone_audio_only"
                res["label"] = "Audio on Phone"
                res["phone_link_conflict"] = False
                if not res.get("message"):
                    res["message"] = "Call audio remains on phone (PC Hands-Free route unavailable)."
            return res

        phone_link_running = self._is_phone_link_running()
        result["phone_link_running"] = phone_link_running
        target_hint = (phone_bt_mac or preferred_name or self._paired_phone_bt_mac or self._paired_phone_bt_name or "").strip()

        # 1. Preferred path: Signed Sparse MSIX helper running WITH Package Identity
        pkg_res = await self._run_packaged_hfp_bridge(target_hint, check_only=check_only)
        if isinstance(pkg_res, dict):
            result.update(pkg_res)
            result["phone_link_running"] = phone_link_running
            if not result.get("ok") and not result.get("native_win_hfp_active"):
                # Classic WASAPI Hands-Free fallback check before declaring unavailable
                try:
                    if await self.has_windows_hfp_device(preferred_name=preferred_name or self._paired_phone_bt_name):
                        result["ok"] = True
                        result["native_win_hfp_active"] = False
                        result["status_code"] = "native_hfp_ready"
                        result["label"] = "BT Call Mic Ready"
                        result["phone_link_conflict"] = False
                        result["message"] = "Classic Bluetooth Hands-Free audio endpoint is ready."
                        return result
                except Exception:
                    pass
            return _classify_hfp_result(result)

        # 2. Direct unpackaged WinRT fallback (uses real PhoneLineTransport enum!)
        pref = (preferred_name or self._paired_phone_bt_name or "").strip().lower()
        target_mac = (phone_bt_mac or self._paired_phone_bt_mac or "").replace(":", "").replace("-", "").upper()
        tokens = [t for t in pref.replace("-", " ").replace("_", " ").split() if len(t) >= 3]
        try:
            from winrt.windows.applicationmodel.calls import (
                PhoneLineTransport,
                PhoneLineTransportDevice,
            )
            from winrt.windows.devices.enumeration import DeviceInformation

            selector = PhoneLineTransportDevice.get_device_selector_for_phone_line_transport(
                PhoneLineTransport.BLUETOOTH
            )
            devs = await DeviceInformation.find_all_async_aqs_filter(selector)
            if not devs or len(devs) == 0:
                result["message"] = "No Bluetooth Hands-Free phone transport devices paired on Windows."
                return _classify_hfp_result(result)

            chosen = None
            for dev in devs:
                d_name = (dev.name or "").lower()
                d_id_hex = "".join(c for c in (dev.id or "").upper() if c in "0123456789ABCDEF")
                if target_mac and len(target_mac) == 12 and target_mac in d_id_hex:
                    chosen = dev
                    break
                if tokens and any(t in d_name for t in tokens):
                    chosen = dev
                    break
            # Single paired BT phone transport alias fallback (e.g. 'Loop' for 'realme narzo 60x 5G')
            if chosen is None and len(devs) == 1:
                chosen = devs[0]
            if chosen is None and not tokens and not target_mac:
                chosen = devs[0]
            if chosen is None:
                result["message"] = f"Paired phone '{pref or target_mac}' not found among HFP transports."
                return _classify_hfp_result(result)

            result["device_name"] = str(chosen.name or "")
            result["device_id"] = str(chosen.id or "")
            transport = PhoneLineTransportDevice.from_id(chosen.id)
            if transport is None:
                result["message"] = "PhoneLineTransportDevice.from_id returned None."
                return _classify_hfp_result(result)

            result["transport_ready"] = True
            acc = int(await transport.request_access_async())
            result["access_status"] = acc
            result["audio_routing_status"] = int(transport.audio_routing_status)
            try:
                result["is_registered"] = bool(transport.is_registered())
            except Exception:
                result["is_registered"] = False

            if acc == 1 and not check_only:
                if not result["is_registered"]:
                    transport.register_app()
                    result["is_registered"] = bool(transport.is_registered())
                connected = bool(await transport.connect_async())
                result["audio_routing_status"] = int(transport.audio_routing_status)
                result["native_win_hfp_active"] = connected
                result["ok"] = connected or (result["audio_routing_status"] == 1 and result["is_registered"])
                result["message"] = (
                    f"Native Windows 11 HFP active for {result['device_name']}"
                    if result["ok"]
                    else f"HFP connect returned false for {result['device_name']}"
                )
            elif acc != 1:
                result["message"] = (
                    f"Windows 11 denied Bluetooth Call access (status={acc}). "
                    "A Store-approved cert is required for phoneLineTransportManagement."
                )
            else:
                result["ok"] = True
                result["message"] = f"HFP transport ready for {result['device_name']}"

            return _classify_hfp_result(result)
        except Exception as exc:
            result["message"] = f"WinRT HFP probe error: {exc}"
            return _classify_hfp_result(result)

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
