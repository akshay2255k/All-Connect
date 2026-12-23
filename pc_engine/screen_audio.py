"""
Real-time Phone Screen Mirror App Audio Player (48 kHz Stereo 16-bit PCM).
Receives PCM frames from Android AudioPlaybackCapture (/stream/phone_audio)
and plays them on the PC's default output device with low-latency bounded buffering.
"""

from __future__ import annotations

import queue
import threading
from typing import Any


class ScreenAudioPlayer:
    def __init__(self, sample_rate: int = 48000, channels: int = 2) -> None:
        self.sample_rate = int(sample_rate)
        self.channels = int(channels)
        self._lock = threading.Lock()
        self._active = False
        self._muted = False
        self._volume = 1.0
        self._packets = 0
        self._stream: Any = None
        self._queue: queue.Queue[bytes] = queue.Queue(maxsize=24)
        self._pending = bytearray()

    def start(self, sample_rate: int = 48000, channels: int = 2) -> bool:
        with self._lock:
            self.sample_rate = int(sample_rate or 48000)
            self.channels = int(channels or 2)
            if self._active and self._stream is not None:
                return True
            self._stop_locked()
            try:
                import numpy as np
                import sounddevice as sd
            except Exception as exc:
                print(f"[SCREEN AUDIO] sounddevice/numpy unavailable: {exc}")
                return False

            bytes_per_frame = self.channels * 2

            def _callback(outdata, frames: int, _time_info, _status) -> None:
                needed = frames * bytes_per_frame
                buf = self._pending
                while len(buf) < needed:
                    try:
                        chunk = self._queue.get_nowait()
                        if chunk:
                            buf.extend(chunk)
                    except queue.Empty:
                        break
                if len(buf) >= needed:
                    raw = bytes(buf[:needed])
                    del buf[:needed]
                else:
                    raw = bytes(buf) + b"\x00" * (needed - len(buf))
                    buf.clear()

                arr = np.frombuffer(raw, dtype=np.int16).reshape(-1, self.channels)
                if self._muted or self._volume <= 0.001:
                    outdata.fill(0)
                    return
                vol = float(self._volume)
                if vol >= 0.999:
                    outdata[:] = arr.astype(np.float32) / 32768.0
                else:
                    outdata[:] = (arr.astype(np.float32) / 32768.0) * vol

            try:
                stream = sd.OutputStream(
                    samplerate=self.sample_rate,
                    channels=self.channels,
                    dtype="float32",
                    blocksize=960,
                    latency="low",
                    callback=_callback,
                )
                stream.start()
                self._stream = stream
                self._active = True
                return True
            except Exception as exc:
                print(f"[SCREEN AUDIO] Could not start OutputStream: {exc}")
                self._stream = None
                self._active = False
                return False

    def feed_pcm(self, pcm_bytes: bytes) -> None:
        if not pcm_bytes or not self._active:
            return
        self._packets += 1
        if self._queue.full():
            try:
                self._queue.get_nowait()
            except queue.Empty:
                pass
        try:
            self._queue.put_nowait(pcm_bytes)
        except queue.Full:
            pass

    def set_muted(self, muted: bool) -> None:
        self._muted = bool(muted)

    def set_volume(self, volume: float) -> None:
        self._volume = max(0.0, min(1.0, float(volume)))

    def get_state(self) -> dict[str, Any]:
        return {
            "active": self._active,
            "muted": self._muted,
            "volume": round(self._volume, 2),
            "packets": self._packets,
        }

    def _stop_locked(self) -> None:
        self._active = False
        if self._stream is not None:
            try:
                self._stream.stop()
            except Exception:
                pass
            try:
                self._stream.close()
            except Exception:
                pass
            self._stream = None
        while not self._queue.empty():
            try:
                self._queue.get_nowait()
            except queue.Empty:
                break
        self._pending.clear()

    def stop(self) -> None:
        with self._lock:
            self._stop_locked()
