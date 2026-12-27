from __future__ import annotations

import asyncio
from collections import deque
import queue
import re
import sys
import threading
import time

_SD_INIT_LOCK = threading.Lock()


def _clean_device_label(raw_name: str, fallback: str) -> str:
    clean = (raw_name or "").strip()
    clean = re.sub(r"\s*\([^)]*Hands-Free[^)]*\)\s*", "", clean, flags=re.I).strip()
    clean = re.sub(r"\b(Hands-Free AG Audio|Hands-Free|Stereo)\b", "", clean, flags=re.I).strip(" -()")
    if not clean:
        return fallback
    if len(clean) > 34:
        clean = clean[:31].rstrip() + "..."
    return clean


def _headset_base_key(raw_name: str) -> str:
    """Normalizes Bluetooth/headset names so Stereo and Hands-Free endpoints match."""
    s = (raw_name or "").strip().lower()
    s = re.sub(r"^(headphones|headset|earphones|microphone|speakers)\s*\(", "", s)
    s = s.rstrip(")")
    s = re.sub(r"\b(hands-free ag audio|hands-free|stereo|audio|ag audio)\b", "", s)
    s = re.sub(r"[^a-z0-9]+", " ", s).strip()
    return s


def _get_windows_default_audio_names() -> dict[str, str]:
    """
    Queries Windows CoreAudio (IMMDeviceEnumerator) for the active default
    Communications & Multimedia render/capture friendly names via pure ctypes.
    Returns empty strings on failure without raising.
    """
    result = {
        "comm_out": "",
        "media_out": "",
        "comm_in": "",
        "media_in": "",
    }
    if sys.platform != "win32":
        return result

    import ctypes
    from ctypes import wintypes

    ole32 = ctypes.WinDLL("ole32")

    class GUID(ctypes.Structure):
        _fields_ = [
            ("Data1", wintypes.DWORD),
            ("Data2", wintypes.WORD),
            ("Data3", wintypes.WORD),
            ("Data4", ctypes.c_ubyte * 8),
        ]

        @classmethod
        def from_str(cls, s: str) -> "GUID":
            import uuid

            u = uuid.UUID(s)
            b = u.bytes_le
            g = cls()
            ctypes.memmove(ctypes.byref(g), b, 16)
            return g

    class PROPERTYKEY(ctypes.Structure):
        _fields_ = [("fmtid", GUID), ("pid", wintypes.DWORD)]

    class PROPVARIANT(ctypes.Structure):
        _fields_ = [
            ("vt", wintypes.USHORT),
            ("wReserved1", wintypes.USHORT),
            ("wReserved2", wintypes.USHORT),
            ("wReserved3", wintypes.USHORT),
            ("pwszVal", ctypes.c_void_p),
            ("extra", ctypes.c_void_p),
        ]

    CLSID_MMDeviceEnumerator = GUID.from_str("BCDE0395-E52F-467C-8E3D-C4579291692E")
    IID_IMMDeviceEnumerator = GUID.from_str("A95664D2-9614-4F35-A746-DE8DB63617E6")
    PKEY_Device_FriendlyName = PROPERTYKEY(
        fmtid=GUID.from_str("A45C254E-DF1C-4EFD-8020-67D146A850E0"),
        pid=14,
    )

    COINIT_MULTITHREADED = 0x0
    CLSCTX_INPROC_SERVER = 0x1
    STGM_READ = 0
    VT_LPWSTR = 31

    ole32.CoInitializeEx.argtypes = [ctypes.c_void_p, wintypes.DWORD]
    ole32.CoInitializeEx.restype = ctypes.c_long
    ole32.CoCreateInstance.argtypes = [
        ctypes.POINTER(GUID),
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(GUID),
        ctypes.POINTER(ctypes.c_void_p),
    ]
    ole32.CoCreateInstance.restype = ctypes.c_long
    ole32.PropVariantClear.argtypes = [ctypes.POINTER(PROPVARIANT)]
    ole32.PropVariantClear.restype = ctypes.c_long

    def com_vtable_fn(obj_ptr: ctypes.c_void_p, index: int, restype, *argtypes):
        vtable_ptr = ctypes.cast(obj_ptr, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
        fn_addr = vtable_ptr[index]
        proto = ctypes.WINFUNCTYPE(restype, ctypes.c_void_p, *argtypes)
        return proto(fn_addr)

    hr_init = ole32.CoInitializeEx(None, COINIT_MULTITHREADED)
    should_uninit = hr_init in (0, 1)

    enum_ptr = ctypes.c_void_p()
    try:
        hr = ole32.CoCreateInstance(
            ctypes.byref(CLSID_MMDeviceEnumerator),
            None,
            CLSCTX_INPROC_SERVER,
            ctypes.byref(IID_IMMDeviceEnumerator),
            ctypes.byref(enum_ptr),
        )
        if hr != 0 or not enum_ptr.value:
            return result

        # IMMDeviceEnumerator::GetDefaultAudioEndpoint is vtable slot 4 (IUnknown: 0,1,2; EnumAudioEndpoints: 3)
        get_default = com_vtable_fn(
            enum_ptr, 4, ctypes.c_long, ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.c_void_p)
        )

        queries = (
            ("comm_out", 0, 2),   # eRender, eCommunications
            ("media_out", 0, 0),  # eRender, eConsole/Multimedia
            ("comm_in", 1, 2),    # eCapture, eCommunications
            ("media_in", 1, 0),   # eCapture, eConsole/Multimedia
        )
        for key, data_flow, role in queries:
            dev_ptr = ctypes.c_void_p()
            prop_ptr = ctypes.c_void_p()
            try:
                if get_default(enum_ptr, data_flow, role, ctypes.byref(dev_ptr)) != 0 or not dev_ptr.value:
                    continue
                # IMMDevice::OpenPropertyStore is vtable slot 4 (IUnknown: 0,1,2; Activate: 3)
                open_props = com_vtable_fn(
                    dev_ptr, 4, ctypes.c_long, wintypes.DWORD, ctypes.POINTER(ctypes.c_void_p)
                )
                if open_props(dev_ptr, STGM_READ, ctypes.byref(prop_ptr)) != 0 or not prop_ptr.value:
                    continue
                # IPropertyStore::GetValue is vtable slot 5 (IUnknown: 0,1,2; GetCount: 3; GetAt: 4)
                get_val = com_vtable_fn(
                    prop_ptr, 5, ctypes.c_long, ctypes.POINTER(PROPERTYKEY), ctypes.POINTER(PROPVARIANT)
                )
                pv = PROPVARIANT()
                try:
                    if get_val(prop_ptr, ctypes.byref(PKEY_Device_FriendlyName), ctypes.byref(pv)) == 0:
                        if pv.vt == VT_LPWSTR and pv.pwszVal:
                            result[key] = str(ctypes.wstring_at(pv.pwszVal)).strip()
                finally:
                    ole32.PropVariantClear(ctypes.byref(pv))
            except Exception:
                pass
            finally:
                if prop_ptr.value:
                    try:
                        com_vtable_fn(prop_ptr, 2, wintypes.ULONG)(prop_ptr)
                    except Exception:
                        pass
                if dev_ptr.value:
                    try:
                        com_vtable_fn(dev_ptr, 2, wintypes.ULONG)(dev_ptr)
                    except Exception:
                        pass
    except Exception:
        pass
    finally:
        if enum_ptr.value:
            try:
                com_vtable_fn(enum_ptr, 2, wintypes.ULONG)(enum_ptr)
            except Exception:
                pass
        if should_uninit:
            try:
                ole32.CoUninitialize()
            except Exception:
                pass
    return result


class CallAudioBridge:
    """
    Low-latency Windows WASAPI Duplex bridge for active cellular calls.

    Routes audio bidirectionally between:
      1) Paired Phone Bluetooth HFP (Hands-Free) Capture & Render endpoints
      2) Active Windows Default Communications / Multimedia playback & capture
         devices (automatically following connected Bluetooth Headsets / Earbuds
         and avoiding Bluetooth A2DP-Stereo + HFP-Mic conflict).

    Strictly excludes the paired phone's own audio endpoints from target
    selection to prevent feedback loops, supports hot-plug re-binding when a
    Bluetooth headset or Windows default device changes mid-call, and allows
    explicit laptop audio device selection.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._active = False
        self._stop_evt = threading.Event()
        self._rebind_evt = threading.Event()
        self._worker_thread: threading.Thread | None = None
        self._phone_name = ""
        self._preferred_output_name = ""
        self._preferred_input_name = ""
        self._output_label = ""
        self._input_label = ""
        self._hfp_available = False
        self._last_error = ""
        self._muted = False
        self._clear_voice_enabled = True
        self._oem_audio_stacks: list[str] = []
        self._streams: list = []
        self._downlink_rms = 0.0
        self._uplink_hpf_prev_x = 0.0
        self._uplink_hpf_prev_y = 0.0
        self._downlink_agc_gain = 1.0

    def set_clear_voice_enabled(self, enabled: bool) -> None:
        self._clear_voice_enabled = bool(enabled)

    def set_oem_audio_stacks(self, stacks: list[str] | tuple[str, ...]) -> None:
        """Records detected OEM audio suites so virtual loopback filters stay excluded."""
        self._oem_audio_stacks = [str(s).strip() for s in (stacks or ()) if str(s).strip()]

    @staticmethod
    def _is_virtual_oem_loopback(name_lower: str) -> bool:
        virtual_markers = (
            "nahimic mirroring",
            "sonic radar",
            "waves soundgrid",
            "vb-audio",
            "voicemeeter",
            "virtual cable",
            "cable output",
            "cable input",
        )
        return any(m in (name_lower or "") for m in virtual_markers)

    def process_uplink_voice(self, samples, sample_rate: float, *, using_speakers: bool = False):
        """
        Call-only pure-numpy Clear Voice DSP (NEVER touches Music or Volume Booster!):
        - 1st-order ~100 Hz HPF removes fan & desk rumble
        - Smooth RMS noise gate silences keyboard hiss
        - Gentle echo attenuation ONLY when output is Laptop Speakers (not headsets!)
        """
        import numpy as np

        arr = np.asarray(samples, dtype=np.float32)
        if len(arr) == 0 or not self._clear_voice_enabled:
            return arr
        # Sanitize NaN/Inf safely
        arr = np.nan_to_num(arr, nan=0.0, posinf=1.0, neginf=-1.0)
        sr = max(8000.0, float(sample_rate))
        rc = 1.0 / (2.0 * 3.14159265 * 100.0)
        dt = 1.0 / sr
        alpha = float(rc / (rc + dt))
        out = np.empty_like(arr)
        px = float(self._uplink_hpf_prev_x)
        py = float(self._uplink_hpf_prev_y)
        for i in range(len(arr)):
            x = float(arr[i])
            y = alpha * (py + x - px)
            out[i] = y
            px = x
            py = y
        self._uplink_hpf_prev_x = px
        self._uplink_hpf_prev_y = py

        rms = float(np.sqrt(np.mean(out * out))) if len(out) else 0.0
        # Smooth noise gate below -46 dBFS (~0.005)
        if rms < 0.005:
            out *= 0.15
        # Adaptive loudspeaker echo ducking ONLY when using open Laptop Speakers
        if using_speakers and self._downlink_rms > 0.045:
            out *= 0.35
        return np.clip(out, -0.98, 0.98).astype(np.float32)

    def process_downlink_voice(self, samples):
        """Call-only soft AGC leveling + soft-clip limiter so quiet callers sound clear."""
        import numpy as np

        arr = np.asarray(samples, dtype=np.float32)
        if len(arr) == 0:
            self._downlink_rms = 0.0
            return arr
        arr = np.nan_to_num(arr, nan=0.0, posinf=1.0, neginf=-1.0)
        rms = float(np.sqrt(np.mean(arr * arr)))
        self._downlink_rms = 0.7 * self._downlink_rms + 0.3 * rms
        if not self._clear_voice_enabled:
            return np.clip(arr, -0.98, 0.98).astype(np.float32)
        if rms > 0.008:
            target_rms = 0.16
            desired = max(0.65, min(2.6, target_rms / rms))
            self._downlink_agc_gain = self._downlink_agc_gain * 0.85 + desired * 0.15
        out = arr * float(self._downlink_agc_gain)
        # Soft tanh saturation limiter avoids harsh clipping
        out = np.tanh(out * 1.1) / float(np.tanh(1.1))
        return np.clip(out, -0.98, 0.98).astype(np.float32)

    def set_muted(self, muted: bool) -> None:
        self._muted = bool(muted)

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
    def hfp_available(self) -> bool:
        return self._hfp_available

    @property
    def last_error(self) -> str:
        return self._last_error

    def set_preferred_devices(self, output_name: str = "", input_name: str = "") -> None:
        out_clean = (output_name or "").strip()
        in_clean = (input_name or "").strip()
        if out_clean.lower() == "auto":
            out_clean = ""
        if in_clean.lower() == "auto":
            in_clean = ""
        with self._lock:
            self._preferred_output_name = out_clean
            self._preferred_input_name = in_clean
        self._rebind_evt.set()

    def request_rebind(self) -> None:
        self._rebind_evt.set()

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
        """
        Detects actual Bluetooth audio accessories (earbuds/headsets/headphones).
        Smartphone brands (realme, oneplus, samsung, sony, xiaomi, vivo, oppo) are
        NEVER matched bare so a paired phone like 'realme RMX3782 Hands-Free' is
        never mistaken for a Bluetooth headset!
        """
        name_lower = (name_lower or "").lower()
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

        # Strong accessory keywords unambiguously identify earbuds/headphones/headsets.
        accessory_markers = (
            "buds",
            "airpods",
            "earbuds",
            "tws",
            "neckband",
            "bullets",
            "airdopes",
            "nirvana",
            "encobuds",
            "nothing ear",
            "headset",
            "headphones",
            "earphones",
            "over-ear",
            "in-ear",
            "soundcore",
            "jabra",
            "plantronics",
            "skullcandy",
            "bose",
            "sennheiser",
            "marshall",
            "jbl",
            "boat ",
            "qcy",
            "anker",
            "poly ",
            "wh-",
            "wf-",
            "wi-",
            "quietcomfort",
            "soundpeats",
            "edifier",
            "rockerz",
            "beats",
        )
        if any(m in name_lower for m in accessory_markers):
            return True

        # Reject bare phone model patterns (e.g., "realme rmx3782 hands-free", "sm-s918b", "pixel 8")
        phone_model_hints = (
            "rmx",
            "sm-",
            "cph",
            "v22",
            "v23",
            "m21",
            "2201",
            "2301",
            "pixel ",
            "iphone",
            "galaxy s",
            "galaxy a",
            "galaxy m",
            "galaxy f",
            "redmi note",
            "poco ",
            "realme ",
            "oneplus ",
            "samsung ",
            "xiaomi ",
            "vivo ",
            "oppo ",
        )
        if any(p in name_lower for p in phone_model_hints):
            return False

        if "bluetooth" in name_lower or "bth" in name_lower or "hands-free" in name_lower or "hfp" in name_lower:
            return True
        return False

    @classmethod
    def _format_target_label(cls, name: str, is_capture: bool) -> str:
        low = (name or "").lower()
        if cls._is_bluetooth_headset_name(low):
            prefix = "BT Mic" if is_capture else "BT Headset"
            return f"{prefix}: {_clean_device_label(name, 'Headset')}"
        if "usb" in low or "headset" in low or "headphone" in low:
            prefix = "Headset Mic" if is_capture else "Headset"
            return f"{prefix}: {_clean_device_label(name, 'Headset')}"
        return "Laptop Mic" if is_capture else "Laptop Speakers"

    @classmethod
    def _select_devices(
        cls,
        sd,
        phone_name: str,
        preferred_out: str = "",
        preferred_in: str = "",
    ) -> dict:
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
            return (
                "hands-free" in name_low
                or "hfp" in name_low
                or "ag audio" in name_low
                or "bthhf" in name_low
                or "bluetooth audio device" in name_low
                or "amd bluetooth" in name_low
            )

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
            if not is_hfp(low) or cls._is_virtual_oem_loopback(low):
                continue
            matches_phone = cls._is_phone_device(low, phone_tokens)
            if phone_tokens and not matches_phone:
                continue
            score = 100 if matches_phone else 20
            if dev.get("max_input_channels", 0) > 0 and score > hfp_in_score:
                hfp_in = (idx, dev)
                hfp_in_score = score
            if dev.get("max_output_channels", 0) > 0 and score > hfp_out_score:
                hfp_out = (idx, dev)
                hfp_out_score = score

        if hfp_in is None or hfp_out is None:
            for idx, dev in enumerate(devices):
                if not in_preferred_api(dev):
                    continue
                low = (dev.get("name") or "").lower()
                if not is_hfp(low) or cls._is_virtual_oem_loopback(low):
                    continue
                if cls._is_bluetooth_headset_name(low) and not cls._is_phone_device(low, phone_tokens):
                    continue
                if hfp_in is None and dev.get("max_input_channels", 0) > 0:
                    hfp_in = (idx, dev)
                if hfp_out is None and dev.get("max_output_channels", 0) > 0:
                    hfp_out = (idx, dev)

        # 2. Target Output & Input on Laptop (Never pick phone's own audio)
        api_def_out = (
            hostapis[wasapi_idx]["default_output_device"]
            if wasapi_idx is not None
            else sd.default.device[1]
        )
        api_def_in = (
            hostapis[wasapi_idx]["default_input_device"]
            if wasapi_idx is not None
            else sd.default.device[0]
        )
        win_defaults = _get_windows_default_audio_names()
        comm_out_low = (win_defaults.get("comm_out") or "").lower()
        media_out_low = (win_defaults.get("media_out") or "").lower()
        comm_in_low = (win_defaults.get("comm_in") or "").lower()
        media_in_low = (win_defaults.get("media_in") or "").lower()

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
            return True

        valid_outs = [
            (idx, dev)
            for idx, dev in enumerate(devices)
            if in_preferred_api(dev) and valid_target_dev(idx, dev, need_out=True)
        ]
        valid_ins = [
            (idx, dev)
            for idx, dev in enumerate(devices)
            if in_preferred_api(dev) and valid_target_dev(idx, dev, need_out=False)
        ]

        def score_out(idx: int, dev: dict) -> int:
            name = (dev.get("name") or "").strip()
            low = name.lower()
            if preferred_out and preferred_out.lower() in low:
                return 1000
            is_bt = cls._is_bluetooth_headset_name(low)
            if comm_out_low and (comm_out_low == low or comm_out_low in low or low in comm_out_low):
                # Prefer HFP Hands-Free if this BT headset also provides mic capture
                return 420 if is_hfp(low) else 390
            if media_out_low and (media_out_low == low or media_out_low in low or low in media_out_low):
                return 360 if is_hfp(low) else 340
            if idx == api_def_out:
                return 300 if not is_bt or is_hfp(low) else 280
            if is_bt and (is_hfp(low) or "headset" in low):
                return 250
            if is_bt:
                return 210
            if "usb" in low or "headphone" in low:
                return 160
            return 80

        def score_in(idx: int, dev: dict, chosen_out_dev: dict | None) -> int:
            name = (dev.get("name") or "").strip()
            low = name.lower()
            if preferred_in and preferred_in.lower() in low:
                return 1000
            if chosen_out_dev is not None:
                out_low = (chosen_out_dev.get("name") or "").lower()
                if cls._is_bluetooth_headset_name(out_low) and cls._is_bluetooth_headset_name(low):
                    b1 = _headset_base_key(out_low)
                    b2 = _headset_base_key(low)
                    if b1 and b2 and (b1 == b2 or b1 in b2 or b2 in b1):
                        return 600
            is_bt = cls._is_bluetooth_headset_name(low)
            if comm_in_low and (comm_in_low == low or comm_in_low in low or low in comm_in_low):
                return 420
            if media_in_low and (media_in_low == low or media_in_low in low or low in media_in_low):
                return 350
            if idx == api_def_in:
                return 300
            if is_bt and (is_hfp(low) or "headset" in low):
                return 250
            if is_bt:
                return 210
            if "usb" in low or "headset" in low:
                return 160
            return 80

        best_out = max(valid_outs, key=lambda pair: score_out(pair[0], pair[1]), default=None)

        # Critical Windows BT headset safeguard:
        # If the selected output is Bluetooth A2DP "Stereo" and the same headset also has
        # a bidirectional "Hands-Free" render + capture pair, switch output to Hands-Free so
        # both speaker + mic work together over Bluetooth without dead audio.
        if best_out is not None and not preferred_out:
            out_name_low = (best_out[1].get("name") or "").lower()
            if cls._is_bluetooth_headset_name(out_name_low) and not is_hfp(out_name_low):
                out_base = _headset_base_key(out_name_low)
                has_matching_bt_in = any(
                    _headset_base_key(d.get("name") or "") == out_base
                    for _, d in valid_ins
                    if out_base
                )
                if has_matching_bt_in:
                    for idx, d in valid_outs:
                        d_low = (d.get("name") or "").lower()
                        if is_hfp(d_low) and _headset_base_key(d_low) == out_base:
                            best_out = (idx, d)
                            break

        best_in = max(
            valid_ins,
            key=lambda pair: score_in(pair[0], pair[1], best_out[1] if best_out else None),
            default=None,
        )

        best_out_label = (
            cls._format_target_label((best_out[1].get("name") or ""), is_capture=False)
            if best_out is not None
            else "Laptop Speakers"
        )
        best_in_label = (
            cls._format_target_label((best_in[1].get("name") or ""), is_capture=True)
            if best_in is not None
            else "Laptop Mic"
        )

        return {
            "hfp_in": hfp_in,
            "hfp_out": hfp_out,
            "target_out": best_out,
            "target_in": best_in,
            "output_label": best_out_label,
            "input_label": best_in_label,
            "win_defaults": win_defaults,
            "valid_outs": valid_outs,
            "valid_ins": valid_ins,
        }

    def list_target_devices(self, phone_name: str = "") -> dict:
        """Lists available laptop output/input audio endpoints for call routing UI."""
        try:
            import sounddevice as sd

            if not self._active and not self._streams:
                with _SD_INIT_LOCK:
                    try:
                        sd._terminate()
                        sd._initialize()
                    except Exception:
                        pass
            sel = self._select_devices(
                sd,
                phone_name or self._phone_name,
                preferred_out=self._preferred_output_name,
                preferred_in=self._preferred_input_name,
            )
            outputs = []
            seen_out: set[str] = set()
            for _, dev in sel["valid_outs"]:
                raw_name = (dev.get("name") or "").strip()
                if not raw_name or raw_name in seen_out:
                    continue
                seen_out.add(raw_name)
                outputs.append(
                    {
                        "name": raw_name,
                        "label": self._format_target_label(raw_name, is_capture=False),
                        "is_bt": self._is_bluetooth_headset_name(raw_name.lower()),
                    }
                )
            inputs = []
            seen_in: set[str] = set()
            for _, dev in sel["valid_ins"]:
                raw_name = (dev.get("name") or "").strip()
                if not raw_name or raw_name in seen_in:
                    continue
                seen_in.add(raw_name)
                inputs.append(
                    {
                        "name": raw_name,
                        "label": self._format_target_label(raw_name, is_capture=True),
                        "is_bt": self._is_bluetooth_headset_name(raw_name.lower()),
                    }
                )
            return {
                "ok": True,
                "outputs": outputs,
                "inputs": inputs,
                "selected_output": self._preferred_output_name or "auto",
                "selected_input": self._preferred_input_name or "auto",
                "active_output_label": self._output_label or sel["output_label"],
                "active_input_label": self._input_label or sel["input_label"],
                "hfp_available": bool(sel["hfp_in"] and sel["hfp_out"]),
            }
        except Exception as exc:
            return {"ok": False, "message": str(exc), "outputs": [], "inputs": []}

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
    def _snapshot_audio_signature() -> tuple:
        """Captures both WinRT active endpoints AND Windows Default Comm/Multimedia devices."""
        win_defs = _get_windows_default_audio_names()
        def_sig = (
            win_defs.get("comm_out", ""),
            win_defs.get("media_out", ""),
            win_defs.get("comm_in", ""),
            win_defs.get("media_in", ""),
        )
        winrt_ids: tuple[str, ...] = ()
        try:
            from winrt.windows.devices.enumeration import DeviceClass, DeviceInformation

            async def _fetch() -> tuple[str, ...]:
                names: list[str] = []
                for cls in (DeviceClass.AUDIO_RENDER, DeviceClass.AUDIO_CAPTURE):
                    devs = await DeviceInformation.find_all_async(cls)
                    for d in devs:
                        names.append(f"{cls}:{d.id}")
                return tuple(sorted(names))

            winrt_ids = asyncio.run(_fetch())
        except Exception:
            winrt_ids = ()
        return (def_sig, winrt_ids)

    def start(self, phone_name: str = "") -> tuple[bool, str]:
        clean_phone = (phone_name or "").strip()
        with self._lock:
            self._phone_name = clean_phone
            if self._active and self._worker_thread is not None and self._worker_thread.is_alive():
                self._rebind_evt.set()
                return True, f"Call audio active ({self._output_label or 'Laptop Audio'})"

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

        deadline = time.monotonic() + 4.5
        while time.monotonic() < deadline:
            if self._streams or not self._active:
                break
            time.sleep(0.20)

        if not self._streams:
            err_msg = self._last_error or "Could not open Windows Bluetooth Hands-Free audio stream"
            self.stop()
            return False, err_msg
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
        self._hfp_available = False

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
        import numpy as np

        with self._lock:
            pref_out = self._preferred_output_name
            pref_in = self._preferred_input_name

        sel = self._select_devices(
            sd,
            phone_name,
            preferred_out=pref_out,
            preferred_in=pref_in,
        )
        self._output_label = sel["output_label"]
        self._input_label = sel["input_label"]

        hfp_in = sel["hfp_in"]
        hfp_out = sel["hfp_out"]
        target_out = sel["target_out"]
        target_in = sel["target_in"]
        self._hfp_available = bool(hfp_in is not None and hfp_out is not None)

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
        hfp_in_max = max(1, int(hfp_in_dev.get("max_input_channels") or 1))
        hfp_out_max = max(1, int(hfp_out_dev.get("max_output_channels") or 1))
        hfp_in_ch = 1
        hfp_out_ch = 1

        downlink_q: deque = deque(maxlen=12)
        uplink_q: deque = deque(maxlen=12)
        down_buf = np.zeros(0, dtype=np.float32)
        up_buf = np.zeros(0, dtype=np.float32)

        def push_nonblocking(q: deque, chunk) -> None:
            try:
                q.append(chunk)
            except Exception:
                pass

        def pop_samples(q: deque, carry, frames: int, out_mono):
            pos = 0
            if len(carry) > 0:
                take = min(len(carry), frames)
                out_mono[:take] = carry[:take]
                carry = carry[take:]
                pos += take
            while pos < frames:
                try:
                    nxt = q.popleft()
                except IndexError:
                    break
                need = frames - pos
                if len(nxt) <= need:
                    out_mono[pos:pos + len(nxt)] = nxt
                    pos += len(nxt)
                else:
                    out_mono[pos:frames] = nxt[:need]
                    carry = nxt[need:]
                    pos = frames
            if pos < frames:
                out_mono[pos:frames] = 0.0
            return carry

        def on_hfp_in(indata, frames, time_info, status):
            ch_in = indata.mean(axis=1) if (indata.ndim > 1 and indata.shape[1] > 1) else indata[:, 0]
            mono = self._resample_mono(ch_in, hfp_in_sr, t_out_sr)
            mono = self.process_downlink_voice(mono)
            push_nonblocking(downlink_q, mono)

        scratch_out = np.empty(0, dtype=np.float32)
        using_open_speakers = not self._is_bluetooth_headset_name((t_out_dev.get("name") or "").lower()) and "headset" not in (t_out_dev.get("name") or "").lower()

        def on_target_out(outdata, frames, time_info, status):
            nonlocal down_buf, scratch_out
            if scratch_out.shape[0] != frames:
                scratch_out = np.empty(frames, dtype=np.float32)
            down_buf = pop_samples(downlink_q, down_buf, frames, scratch_out)
            for c in range(outdata.shape[1]):
                outdata[:, c] = scratch_out

        def on_target_in(indata, frames, time_info, status):
            if self._muted:
                out_len = max(1, int(round(frames * (hfp_out_sr / max(1.0, t_in_sr)))))
                push_nonblocking(uplink_q, np.zeros(out_len, dtype=np.float32))
                return
            mono = self._resample_mono(indata, t_in_sr, hfp_out_sr)
            mono = self.process_uplink_voice(mono, hfp_out_sr, using_speakers=using_open_speakers)
            push_nonblocking(uplink_q, mono)

        def on_hfp_out(outdata, frames, time_info, status):
            nonlocal up_buf
            if self._muted:
                outdata.fill(0.0)
                return
            chunk = np.empty(frames, dtype=np.float32)
            up_buf = pop_samples(uplink_q, up_buf, frames, chunk)
            for c in range(outdata.shape[1]):
                outdata[:, c] = chunk

        opened = []
        try:
            st_hfp_in = None
            for ch_try in (min(2, hfp_in_max), 1) if hfp_in_max > 1 else (1,):
                try:
                    st_hfp_in = sd.InputStream(
                        device=hfp_in_idx,
                        samplerate=hfp_in_sr,
                        channels=ch_try,
                        dtype="float32",
                        blocksize=max(160, int(round(hfp_in_sr * 0.02))),
                        latency="low",
                        callback=on_hfp_in,
                    )
                    hfp_in_ch = ch_try
                    break
                except Exception:
                    st_hfp_in = None
            if st_hfp_in is None:
                st_hfp_in = sd.InputStream(
                    device=hfp_in_idx,
                    samplerate=hfp_in_sr,
                    channels=1,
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
            st_hfp_out = None
            for ch_try in (1, min(2, hfp_out_max)) if hfp_out_max > 1 else (1,):
                try:
                    st_hfp_out = sd.OutputStream(
                        device=hfp_out_idx,
                        samplerate=hfp_out_sr,
                        channels=ch_try,
                        dtype="float32",
                        blocksize=max(160, int(round(hfp_out_sr * 0.02))),
                        latency="low",
                        callback=on_hfp_out,
                    )
                    hfp_out_ch = ch_try
                    break
                except Exception:
                    st_hfp_out = None
            if st_hfp_out is None:
                st_hfp_out = sd.OutputStream(
                    device=hfp_out_idx,
                    samplerate=hfp_out_sr,
                    channels=1,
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
        try:
            import numpy as _np  # noqa: F401
            import sounddevice as sd
        except ImportError as exc:
            self._last_error = f"Call audio packages missing ({exc})"
            self._active = False
            return

        last_sig = self._snapshot_audio_signature()
        retry_delay = 0.8

        while not self._stop_evt.is_set():
            self._close_streams()
            with _SD_INIT_LOCK:
                try:
                    sd._terminate()
                    sd._initialize()
                except Exception:
                    pass

            ok, err = self._open_pair_streams(sd, self._phone_name)
            if not ok:
                self._last_error = err
                if self._rebind_evt.wait(timeout=retry_delay):
                    self._rebind_evt.clear()
                    retry_delay = 0.8
                else:
                    retry_delay = min(3.0, retry_delay + 0.5)
                continue

            retry_delay = 0.8
            self._last_error = ""
            last_sig = self._snapshot_audio_signature()

            while not self._stop_evt.is_set():
                if self._rebind_evt.wait(timeout=1.5):
                    self._rebind_evt.clear()
                    break
                if not all(getattr(st, "active", False) for st in list(self._streams)):
                    print("[CALL AUDIO] Stream stopped; re-binding audio devices...")
                    break
                cur_sig = self._snapshot_audio_signature()
                if cur_sig != last_sig:
                    last_sig = cur_sig
                    print("[CALL AUDIO] Active Windows audio devices changed; re-binding...")
                    break

        self._close_streams()
        self._active = False
