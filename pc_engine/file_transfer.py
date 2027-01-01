import asyncio
import base64
from collections import deque
import json
import os
import re
import secrets
import shutil
import socket
import struct
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from transfer_popup import TransferPopupManager

DEFAULT_TRANSFER_PORT = 8766
MAGIC_HEADER = b"ACFT"
CHUNK_SIZE = 1024 * 1024 # 1 MB 
WS_CHUNK_SIZE = 512 * 1024 # 512 KB WSS 
DUAL_THRESHOLD_BYTES = 4 * 1024 * 1024 # 4 MB+ Dual-Channel
MAX_FRAME_LEN = 4 * 1024 * 1024 + 1024
DISK_BUFFER_BYTES = 4 * 1024 * 1024
SOCKET_BUFFER_BYTES = 4 * 1024 * 1024

TAG_CHUNK = 1
TAG_FILE_EOF = 2
TAG_BATCH_CLOSE = 3

SINGLE_CHANNEL_LABEL = "Single Channel (Local Wi-Fi)"
DUAL_CHANNEL_LABEL = "Dual Channel (Wi-Fi + USB)"
GLOBAL_CHANNEL_LABEL = "Global Cloud (WSS Tunnel)"

_INVALID_WIN_CHARS = re.compile(r'[<>:"/\\|?*\x00-\x1f]')


def get_default_save_dir() -> Path:
    save_dir = Path.home() / "Downloads" / "All Connect"
    save_dir.mkdir(parents=True, exist_ok=True)
    return save_dir


def sanitize_filename(raw_name: str, fallback_index: int) -> str:
    name = os.path.basename(raw_name.strip())
    name = _INVALID_WIN_CHARS.sub("_", name).strip(". ")
    if not name:
        return f"received_file_{fallback_index}"
    return name


def unique_destination_path(directory: Path, filename: str) -> Path:
    candidate = directory / filename
    if not candidate.exists():
        return candidate

    stem = candidate.stem
    suffix = candidate.suffix
    counter = 1
    while True:
        alt = directory / f"{stem} ({counter}){suffix}"
        if not alt.exists():
            return alt
        counter += 1


class _NonceGenerator:
    def __init__(self) -> None:
        self._salt = secrets.token_bytes(4)
        self._counter = 1

    def next(self) -> bytes:
        nonce = self._salt + struct.pack(">Q", self._counter)
        self._counter += 1
        return nonce


@dataclass
class OutgoingBatch:
    batch_id: str
    files: list[Path]
    total_bytes: int
    created_at: float
    target_dir: str = ""


@dataclass
class _DualFileSlot:
    index: int
    final_path: Path
    part_path: Path
    fh: object
    use_dual: bool
    lock: threading.Lock = field(default_factory=threading.Lock)
    bytes_written: int = 0
    expected_size: int = 0
    primary_eof: bool = False
    secondary_eof: bool = False
    done_event: asyncio.Event = field(default_factory=asyncio.Event)


@dataclass
class _DualReceiveSession:
    batch_id: str
    total_files: int
    total_bytes: int
    start_time: float
    device_id: str = ""
    secondary_joined: asyncio.Event = field(default_factory=asyncio.Event)
    secondary_alive: bool = False
    used_dual: bool = False
    open_files: dict[int, _DualFileSlot] = field(default_factory=dict)
    stats_lock: threading.Lock = field(default_factory=threading.Lock)
    batch_received: int = 0
    current_index: int = 1
    current_name: str = ""
    last_ui_update: float = 0.0


@dataclass
class _DualSendSession:
    batch_id: str
    device_id: str = ""
    secondary_joined: asyncio.Event = field(default_factory=asyncio.Event)
    finished_event: asyncio.Event = field(default_factory=asyncio.Event)
    secondary_alive: bool = False
    used_dual: bool = False
    sec_writer: asyncio.StreamWriter | None = None
    sec_aesgcm: AESGCM | None = None
    sec_nonces: _NonceGenerator | None = None


class TransferKeyStore:
    """ 256-bit AES ."""

    def __init__(self, store_path: Path):
        self.store_path = store_path
        self._keys: dict[str, str] = {}
        self._load()

    def _load(self) -> None:
        if not self.store_path.is_file():
            return
        try:
            data = json.loads(self.store_path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                self._keys = {str(k): str(v) for k, v in data.items()}
        except Exception:
            self._keys = {}

    def _save(self) -> None:
        try:
            self.store_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.store_path.with_suffix(".tmp")
            tmp.write_text(
                json.dumps(self._keys, indent=2),
                encoding="utf-8",
            )
            os.replace(tmp, self.store_path)
        except OSError:
            pass

    def get_or_create_key_b64(self, device_id: str) -> str:
        existing = self._keys.get(device_id)
        if existing:
            return existing
        new_key = base64.b64encode(secrets.token_bytes(32)).decode("ascii")
        self._keys[device_id] = new_key
        self._save()
        return new_key

    def get_key_bytes(self, device_id: str) -> bytes | None:
        b64 = self._keys.get(device_id)
        if not b64:
            return None
        try:
            raw = base64.b64decode(b64)
            return raw if len(raw) == 32 else None
        except Exception:
            return None

    def remove_device(self, device_id: str) -> None:
        if device_id in self._keys:
            del self._keys[device_id]
            self._save()


def _decrypt_and_write(aesgcm: AESGCM, nonce: bytes, ct_and_tag: bytes, fh) -> int:
    plain = aesgcm.decrypt(nonce, ct_and_tag, None)
    if plain:
        fh.write(plain)
    return len(plain)


def _decrypt_dual_frame(aesgcm: AESGCM, nonce: bytes, ct_and_tag: bytes) -> bytes:
    return aesgcm.decrypt(nonce, ct_and_tag, None)


def _write_at_offset(slot: _DualFileSlot, offset: int, data: memoryview) -> int:
    with slot.lock:
        slot.fh.seek(offset)
        slot.fh.write(data)
        slot.bytes_written += len(data)
    return len(data)


def _read_and_encrypt(fh, aesgcm: AESGCM, nonce: bytes) -> tuple[int, bytes]:
    chunk = fh.read(CHUNK_SIZE)
    if not chunk:
        return 0, b""
    encrypted = aesgcm.encrypt(nonce, chunk, None)
    frame = nonce + encrypted
    return len(chunk), struct.pack(">I", len(frame)) + frame


def _read_and_encrypt_ws(fh, aesgcm: AESGCM, nonce: bytes) -> tuple[int, bytes]:
    chunk = fh.read(WS_CHUNK_SIZE)
    if not chunk:
        return 0, b""
    encrypted = aesgcm.encrypt(nonce, chunk, None)
    return len(chunk), nonce + encrypted


def _encrypt_tagged_chunk(
    aesgcm: AESGCM,
    nonce: bytes,
    file_idx: int,
    offset: int,
    chunk: bytes,
) -> bytes:
    payload = struct.pack(">BIQ", TAG_CHUNK, file_idx, offset) + chunk
    encrypted = aesgcm.encrypt(nonce, payload, None)
    frame = nonce + encrypted
    return struct.pack(">I", len(frame)) + frame


class FileTransferServer:
    """Raw TCP (Local + Dual USB) + Global Cloud WSS 2- - ."""

    def __init__(
        self,
        key_store: TransferKeyStore,
        is_enabled_fn: Callable[[], bool],
        host: str = "0.0.0.0",
        port: int = DEFAULT_TRANSFER_PORT,
    ):
        self.key_store = key_store
        self.is_enabled_fn = is_enabled_fn
        self.host = host
        self.port = port
        self.save_dir = get_default_save_dir()
        self.popup = TransferPopupManager()
        self._server: asyncio.AbstractServer | None = None
        self._outgoing_batches: dict[str, OutgoingBatch] = {}
        self._dual_recv_sessions: dict[str, _DualReceiveSession] = {}
        self._dual_send_sessions: dict[str, _DualSendSession] = {}

    def register_outgoing_batch(
        self, raw_paths: list[str], target_dir: str = ""
    ) -> OutgoingBatch:
        """ ."""
        now = time.time()
        expired = [
            bid
            for bid, b in self._outgoing_batches.items()
            if now - b.created_at > 600
        ]
        for bid in expired:
            del self._outgoing_batches[bid]

        files: list[Path] = []
        for item in raw_paths:
            p = Path(item)
            if p.is_file():
                files.append(p)
            elif p.is_dir():
                for child in sorted(p.rglob("*")):
                    if child.is_file():
                        files.append(child)

        if not files:
            raise ValueError("No valid files found to send")

        total_bytes = sum(f.stat().st_size for f in files)
        batch_id = f"pc-{int(now * 1000)}-{secrets.token_hex(3)}"
        batch = OutgoingBatch(
            batch_id=batch_id,
            files=files,
            total_bytes=total_bytes,
            created_at=now,
            target_dir=target_dir.strip(),
        )
        self._outgoing_batches[batch_id] = batch
        return batch

    async def start(self) -> None:
        self._server = await asyncio.start_server(
            self._handle_client,
            host=self.host,
            port=self.port,
            limit=SOCKET_BUFFER_BYTES,
        )

    async def stop(self) -> None:
        if self._server is not None:
            self._server.close()
            await self._server.wait_closed()
            self._server = None
        self.popup.stop()

    # =====================================================
    # GLOBAL CLOUD WSS TRANSFER (/transfer endpoint)
    # =====================================================
    async def _ws_read_encrypted(self, websocket, aesgcm: AESGCM) -> bytes:
        frame = await websocket.recv()
        if not isinstance(frame, (bytes, bytearray)) or len(frame) < 28:
            raise ValueError("Invalid encrypted WebSocket frame")
        return await asyncio.to_thread(
            _decrypt_dual_frame, aesgcm, bytes(frame[:12]), bytes(frame[12:])
        )

    async def _ws_send_encrypted_bytes(
        self, websocket, aesgcm: AESGCM, nonces: _NonceGenerator, plain: bytes
    ) -> None:
        nonce = nonces.next()
        encrypted = await asyncio.to_thread(aesgcm.encrypt, nonce, plain, None)
        await websocket.send(nonce + encrypted)

    async def _ws_send_encrypted_json(
        self, websocket, aesgcm: AESGCM, nonces: _NonceGenerator, data: dict
    ) -> None:
        plain = json.dumps(data, ensure_ascii=False).encode("utf-8")
        await self._ws_send_encrypted_bytes(websocket, aesgcm, nonces, plain)

    async def handle_ws_transfer(self, websocket) -> None:
        """Cloudflare Tunnel (/transfer) 2-Way ."""
        try:
            hello_raw = await asyncio.wait_for(websocket.recv(), timeout=15.0)
            if isinstance(hello_raw, (bytes, bytearray)):
                hello_text = hello_raw.decode("utf-8")
            else:
                hello_text = str(hello_raw)
            hello = json.loads(hello_text)
            if hello.get("type") != "ws_hello":
                return

            device_id = str(hello.get("device_id", ""))
            key_bytes = self.key_store.get_key_bytes(device_id)
            if key_bytes is None:
                print(f"[GLOBAL TRANSFER] Rejected unauthorized device: {device_id}")
                return

            aesgcm = AESGCM(key_bytes)
            nonces = _NonceGenerator()

            first_raw = await asyncio.wait_for(
                self._ws_read_encrypted(websocket, aesgcm), timeout=15.0
            )
            first_msg = json.loads(first_raw.decode("utf-8"))
            msg_type = first_msg.get("type")

            if msg_type == "batch_start":
                await self._ws_receive_from_phone(
                    websocket, aesgcm, nonces, device_id, first_msg
                )
            elif msg_type == "batch_pull":
                await self._ws_send_to_phone(
                    websocket, aesgcm, nonces, device_id, first_msg
                )
        except Exception as exc:
            print(f"[GLOBAL TRANSFER ERROR] {exc}")

    async def _ws_receive_from_phone(
        self, websocket, aesgcm: AESGCM, nonces: _NonceGenerator, device_id: str, batch_start: dict
    ) -> None:
        batch_id = ""
        current_part_path: Path | None = None
        current_fh = None
        popup_started = False

        try:
            if not self.is_enabled_fn():
                await self._ws_send_encrypted_json(
                    websocket,
                    aesgcm,
                    nonces,
                    {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings",
                    },
                )
                return

            batch_id = str(batch_start.get("batch_id", int(time.time())))
            total_files = max(1, int(batch_start.get("total_files", 1)))
            total_bytes = max(0, int(batch_start.get("total_bytes", 0)))

            self.save_dir.mkdir(parents=True, exist_ok=True)
            await self._ws_send_encrypted_json(
                websocket,
                aesgcm,
                nonces,
                {"ok": True, "save_dir": str(self.save_dir)},
            )

            print(
                f"[GLOBAL TRANSFER IN] {total_files} file(s) from {device_id} "
                f"({total_bytes / (1024 * 1024):.2f} MB)"
            )
            self.popup.start_batch(
                batch_id,
                total_files,
                total_bytes,
                direction="receive",
                channel_mode=GLOBAL_CHANNEL_LABEL,
            )
            popup_started = True

            batch_start_time = time.perf_counter()
            batch_received = 0
            files_received = 0
            last_ui_update = 0.0

            for file_idx in range(1, total_files + 1):
                file_meta_raw = await self._ws_read_encrypted(websocket, aesgcm)
                file_meta = json.loads(file_meta_raw.decode("utf-8"))
                if file_meta.get("type") != "file_start":
                    raise ValueError("Expected file_start packet")

                raw_name = str(file_meta.get("name", f"file_{file_idx}"))
                expected_file_size = int(file_meta.get("size", 0) or 0)
                if expected_file_size > 0:
                    try:
                        free_bytes = shutil.disk_usage(self.save_dir).free
                        if free_bytes < expected_file_size + (16 * 1024 * 1024):
                            raise OSError("Insufficient disk space on PC")
                    except OSError:
                        raise
                    except Exception:
                        pass
                safe_name = sanitize_filename(raw_name, file_idx)
                final_path = unique_destination_path(self.save_dir, safe_name)
                current_part_path = final_path.with_name(
                    f".{final_path.name}.{secrets.token_hex(4)}.part"
                )
                current_fh = open(
                    current_part_path, "wb", buffering=DISK_BUFFER_BYTES
                )

                file_received = 0
                self.popup.update_progress(
                    batch_id=batch_id,
                    file_name=final_path.name,
                    current_index=file_idx,
                    total_files=total_files,
                    batch_received=batch_received,
                    batch_total=max(total_bytes, batch_received),
                    speed_mbs=0.0,
                    direction="receive",
                    channel_mode=GLOBAL_CHANNEL_LABEL,
                    elapsed_sec=time.perf_counter() - batch_start_time,
                )

                while True:
                    frame = await websocket.recv()
                    if not isinstance(frame, (bytes, bytearray)) or len(frame) < 28:
                        raise ValueError("Invalid encrypted chunk frame")
                    written = await asyncio.to_thread(
                        _decrypt_and_write,
                        aesgcm,
                        bytes(frame[:12]),
                        bytes(frame[12:]),
                        current_fh,
                    )
                    if written == 0:
                        break

                    file_received += written
                    batch_received += written

                    now = time.perf_counter()
                    if now - last_ui_update >= 0.12:
                        last_ui_update = now
                        elapsed = max(0.001, now - batch_start_time)
                        speed_mbs = (batch_received / (1024 * 1024)) / elapsed
                        self.popup.update_progress(
                            batch_id=batch_id,
                            file_name=final_path.name,
                            current_index=file_idx,
                            total_files=total_files,
                            batch_received=batch_received,
                            batch_total=max(total_bytes, batch_received),
                            speed_mbs=speed_mbs,
                            direction="receive",
                            channel_mode=GLOBAL_CHANNEL_LABEL,
                            elapsed_sec=elapsed,
                        )

                await asyncio.to_thread(current_fh.close)
                current_fh = None
                if expected_file_size > 0 and file_received != expected_file_size:
                    current_part_path.unlink(missing_ok=True)
                    current_part_path = None
                    raise ValueError(
                        f"Incomplete file transfer ({file_received}/{expected_file_size} bytes)"
                    )
                current_part_path.replace(final_path)
                current_part_path = None
                files_received += 1

                await self._ws_send_encrypted_json(
                    websocket,
                    aesgcm,
                    nonces,
                    {
                        "ok": True,
                        "index": file_idx,
                        "saved_name": final_path.name,
                        "bytes": file_received,
                    },
                )

            end_raw = await self._ws_read_encrypted(websocket, aesgcm)
            end_msg = json.loads(end_raw.decode("utf-8"))
            if end_msg.get("type") == "batch_end":
                elapsed = max(0.001, time.perf_counter() - batch_start_time)
                avg_mbs = (batch_received / (1024 * 1024)) / elapsed
                print(
                    f"[GLOBAL TRANSFER IN DONE] {files_received} file(s) in {elapsed:.1f}s "
                    f"({avg_mbs * 8:.0f} Mbps / {avg_mbs:.1f} MB/s)"
                )
                self.popup.finish_batch(
                    batch_id=batch_id,
                    files_received=files_received,
                    total_bytes=batch_received,
                    avg_speed_mbs=avg_mbs,
                    save_dir=str(self.save_dir),
                    direction="receive",
                    channel_mode=GLOBAL_CHANNEL_LABEL,
                    elapsed_sec=elapsed,
                )
                await self._ws_send_encrypted_json(
                    websocket,
                    aesgcm,
                    nonces,
                    {
                        "ok": True,
                        "files_received": files_received,
                        "total_bytes": batch_received,
                        "avg_speed_mbps": round(avg_mbs * 8.0, 2),
                    },
                )
        except Exception as exc:
            if popup_started:
                print(f"[GLOBAL TRANSFER IN] Stopped: {exc}")
                self.popup.show_error(batch_id, "Global transfer interrupted")
        finally:
            if current_fh is not None:
                try:
                    current_fh.close()
                except Exception:
                    pass
            if current_part_path is not None and current_part_path.exists():
                try:
                    current_part_path.unlink()
                except OSError:
                    pass

    async def _ws_send_to_phone(
        self, websocket, aesgcm: AESGCM, nonces: _NonceGenerator, device_id: str, pull_msg: dict
    ) -> None:
        batch_id = str(pull_msg.get("batch_id", ""))
        batch = self._outgoing_batches.pop(batch_id, None)
        current_fh = None
        popup_started = False

        try:
            if not self.is_enabled_fn():
                await self._ws_send_encrypted_json(
                    websocket,
                    aesgcm,
                    nonces,
                    {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings",
                    },
                )
                return

            if batch is None:
                await self._ws_send_encrypted_json(
                    websocket,
                    aesgcm,
                    nonces,
                    {"ok": False, "message": "Transfer batch expired or not found"},
                )
                return

            total_files = len(batch.files)
            total_bytes = batch.total_bytes

            await self._ws_send_encrypted_json(
                websocket,
                aesgcm,
                nonces,
                {
                    "ok": True,
                    "total_files": total_files,
                    "total_bytes": total_bytes,
                },
            )

            print(
                f"[GLOBAL TRANSFER OUT] Sending {total_files} file(s) to {device_id} "
                f"({total_bytes / (1024 * 1024):.2f} MB)"
            )
            self.popup.start_batch(
                batch_id,
                total_files,
                total_bytes,
                direction="send",
                channel_mode=GLOBAL_CHANNEL_LABEL,
            )
            popup_started = True

            batch_start_time = time.perf_counter()
            batch_sent = 0
            files_sent = 0
            last_ui_update = 0.0

            for file_idx, file_path in enumerate(batch.files, start=1):
                file_size = file_path.stat().st_size
                await self._ws_send_encrypted_json(
                    websocket,
                    aesgcm,
                    nonces,
                    {
                        "type": "file_start",
                        "index": file_idx,
                        "name": file_path.name,
                        "size": file_size,
                    },
                )

                self.popup.update_progress(
                    batch_id=batch_id,
                    file_name=file_path.name,
                    current_index=file_idx,
                    total_files=total_files,
                    batch_received=batch_sent,
                    batch_total=max(total_bytes, batch_sent),
                    speed_mbs=0.0,
                    direction="send",
                    channel_mode=GLOBAL_CHANNEL_LABEL,
                    elapsed_sec=time.perf_counter() - batch_start_time,
                )

                current_fh = open(file_path, "rb", buffering=DISK_BUFFER_BYTES)
                while True:
                    nonce = nonces.next()
                    plain_len, wire_frame = await asyncio.to_thread(
                        _read_and_encrypt_ws, current_fh, aesgcm, nonce
                    )
                    if plain_len == 0:
                        break

                    await websocket.send(wire_frame)
                    batch_sent += plain_len

                    now = time.perf_counter()
                    if now - last_ui_update >= 0.12:
                        last_ui_update = now
                        elapsed = max(0.001, now - batch_start_time)
                        speed_mbs = (batch_sent / (1024 * 1024)) / elapsed
                        self.popup.update_progress(
                            batch_id=batch_id,
                            file_name=file_path.name,
                            current_index=file_idx,
                            total_files=total_files,
                            batch_received=batch_sent,
                            batch_total=max(total_bytes, batch_sent),
                            speed_mbs=speed_mbs,
                            direction="send",
                            channel_mode=GLOBAL_CHANNEL_LABEL,
                            elapsed_sec=elapsed,
                        )

                await asyncio.to_thread(current_fh.close)
                current_fh = None

                # EOF (0-byte )
                await self._ws_send_encrypted_bytes(websocket, aesgcm, nonces, b"")

                ack_raw = await self._ws_read_encrypted(websocket, aesgcm)
                ack = json.loads(ack_raw.decode("utf-8"))
                if not ack.get("ok"):
                    raise ValueError(f"Phone rejected file {file_path.name}")
                files_sent += 1

            await self._ws_send_encrypted_json(
                websocket, aesgcm, nonces, {"type": "batch_end"}
            )
            end_ack_raw = await self._ws_read_encrypted(websocket, aesgcm)
            end_ack = json.loads(end_ack_raw.decode("utf-8"))
            if end_ack.get("ok"):
                elapsed = max(0.001, time.perf_counter() - batch_start_time)
                avg_mbs = (batch_sent / (1024 * 1024)) / elapsed
                print(
                    f"[GLOBAL TRANSFER OUT DONE] Sent {files_sent} file(s) in {elapsed:.1f}s "
                    f"({avg_mbs * 8:.0f} Mbps / {avg_mbs:.1f} MB/s)"
                )
                self.popup.finish_batch(
                    batch_id=batch_id,
                    files_received=files_sent,
                    total_bytes=batch_sent,
                    avg_speed_mbs=avg_mbs,
                    save_dir="",
                    direction="send",
                    channel_mode=GLOBAL_CHANNEL_LABEL,
                    elapsed_sec=elapsed,
                )
        except Exception as exc:
            if popup_started:
                print(f"[GLOBAL TRANSFER OUT] Stopped: {exc}")
                self.popup.show_error(batch_id, "Global send interrupted")
        finally:
            if current_fh is not None:
                try:
                    current_fh.close()
                except Exception:
                    pass

    # =====================================================
    # LOCAL RAW TCP TRANSFER (Single Wi-Fi & Dual Wi-Fi + USB)
    # =====================================================
    async def _read_encrypted_frame(
        self, reader: asyncio.StreamReader, aesgcm: AESGCM
    ) -> bytes:
        header = await reader.readexactly(4)
        (frame_len,) = struct.unpack(">I", header)
        if frame_len < 28 or frame_len > MAX_FRAME_LEN:
            raise ValueError(f"Invalid frame size: {frame_len}")
        frame = await reader.readexactly(frame_len)
        return await asyncio.to_thread(
            _decrypt_dual_frame, aesgcm, frame[:12], frame[12:]
        )

    async def _send_encrypted_bytes(
        self,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        plain: bytes,
    ) -> None:
        nonce = nonces.next()
        encrypted = aesgcm.encrypt(nonce, plain, None)
        frame = nonce + encrypted
        writer.write(struct.pack(">I", len(frame)) + frame)
        await writer.drain()

    async def _send_encrypted_json(
        self,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        data: dict,
    ) -> None:
        plain = json.dumps(data, ensure_ascii=False).encode("utf-8")
        await self._send_encrypted_bytes(writer, aesgcm, nonces, plain)

    async def _handle_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        sock = writer.get_extra_info("socket")
        if sock is not None:
            try:
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                sock.setsockopt(
                    socket.SOL_SOCKET, socket.SO_RCVBUF, SOCKET_BUFFER_BYTES
                )
                sock.setsockopt(
                    socket.SOL_SOCKET, socket.SO_SNDBUF, SOCKET_BUFFER_BYTES
                )
            except OSError:
                pass

        try:
            magic = await asyncio.wait_for(reader.readexactly(4), timeout=10.0)
            if magic != MAGIC_HEADER:
                return

            (dev_len,) = struct.unpack(">H", await reader.readexactly(2))
            if dev_len == 0 or dev_len > 256:
                return
            device_id = (await reader.readexactly(dev_len)).decode("utf-8")

            key_bytes = self.key_store.get_key_bytes(device_id)
            if key_bytes is None:
                print(f"[TRANSFER] Rejected unauthorized device: {device_id}")
                return

            aesgcm = AESGCM(key_bytes)
            nonces = _NonceGenerator()

            first_raw = await asyncio.wait_for(
                self._read_encrypted_frame(reader, aesgcm), timeout=15.0
            )
            first_msg = json.loads(first_raw.decode("utf-8"))
            msg_type = first_msg.get("type")

            if msg_type == "batch_start":
                if first_msg.get("dual_channel") is True:
                    await self._handle_dual_receive_primary(
                        reader, writer, aesgcm, nonces, device_id, first_msg
                    )
                else:
                    await self._handle_receive_from_phone(
                        reader, writer, aesgcm, nonces, device_id, first_msg
                    )
            elif msg_type == "dual_send_join":
                await self._handle_dual_receive_secondary(
                    reader, writer, aesgcm, nonces, first_msg, device_id=device_id
                )
            elif msg_type == "batch_pull":
                if first_msg.get("dual_channel") is True:
                    await self._handle_dual_send_primary(
                        reader, writer, aesgcm, nonces, device_id, first_msg
                    )
                else:
                    await self._handle_send_to_phone(
                        reader, writer, aesgcm, nonces, device_id, first_msg
                    )
            elif msg_type == "dual_pull_join":
                await self._handle_dual_send_secondary(
                    writer, aesgcm, nonces, first_msg, device_id=device_id
                )
        except Exception as exc:
            print(f"[TRANSFER ERROR] {exc}")
        finally:
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass

    # =====================================================
    # 1A. PHONE -> LAPTOP (Single-Channel Wi-Fi)
    # =====================================================
    async def _handle_receive_from_phone(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        device_id: str,
        batch_start: dict,
    ) -> None:
        batch_id = ""
        current_part_path: Path | None = None
        current_fh = None
        popup_started = False

        try:
            if not self.is_enabled_fn():
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings",
                    },
                )
                return

            batch_id = str(batch_start.get("batch_id", int(time.time())))
            total_files = max(1, int(batch_start.get("total_files", 1)))
            total_bytes = max(0, int(batch_start.get("total_bytes", 0)))

            self.save_dir.mkdir(parents=True, exist_ok=True)
            await self._send_encrypted_json(
                writer,
                aesgcm,
                nonces,
                {"ok": True, "save_dir": str(self.save_dir)},
            )

            print(
                f"[TRANSFER IN] {total_files} file(s) via {SINGLE_CHANNEL_LABEL} "
                f"from {device_id} ({total_bytes / (1024 * 1024):.2f} MB)"
            )
            self.popup.start_batch(
                batch_id,
                total_files,
                total_bytes,
                direction="receive",
                channel_mode=SINGLE_CHANNEL_LABEL,
            )
            popup_started = True

            batch_start_time = time.perf_counter()
            batch_received = 0
            files_received = 0
            last_ui_update = 0.0

            for file_idx in range(1, total_files + 1):
                file_meta_raw = await self._read_encrypted_frame(reader, aesgcm)
                file_meta = json.loads(file_meta_raw.decode("utf-8"))
                if file_meta.get("type") != "file_start":
                    raise ValueError("Expected file_start packet")

                raw_name = str(file_meta.get("name", f"file_{file_idx}"))
                expected_file_size = int(file_meta.get("size", 0) or 0)
                if expected_file_size > 0:
                    try:
                        free_bytes = shutil.disk_usage(self.save_dir).free
                        if free_bytes < expected_file_size + (16 * 1024 * 1024):
                            raise OSError("Insufficient disk space on PC")
                    except OSError:
                        raise
                    except Exception:
                        pass
                safe_name = sanitize_filename(raw_name, file_idx)
                final_path = unique_destination_path(self.save_dir, safe_name)
                current_part_path = final_path.with_name(
                    f".{final_path.name}.{secrets.token_hex(4)}.part"
                )
                current_fh = open(
                    current_part_path, "wb", buffering=DISK_BUFFER_BYTES
                )

                file_received = 0
                self.popup.update_progress(
                    batch_id=batch_id,
                    file_name=final_path.name,
                    current_index=file_idx,
                    total_files=total_files,
                    batch_received=batch_received,
                    batch_total=max(total_bytes, batch_received),
                    speed_mbs=0.0,
                    direction="receive",
                    channel_mode=SINGLE_CHANNEL_LABEL,
                    elapsed_sec=time.perf_counter() - batch_start_time,
                )

                while True:
                    hdr = await reader.readexactly(4)
                    (frame_len,) = struct.unpack(">I", hdr)
                    if frame_len < 28 or frame_len > MAX_FRAME_LEN:
                        raise ValueError(f"Invalid chunk length: {frame_len}")
                    frame = await reader.readexactly(frame_len)
                    nonce = frame[:12]
                    ct_and_tag = frame[12:]

                    written = await asyncio.to_thread(
                        _decrypt_and_write, aesgcm, nonce, ct_and_tag, current_fh
                    )
                    if written == 0:
                        break

                    file_received += written
                    batch_received += written

                    now = time.perf_counter()
                    if now - last_ui_update >= 0.12:
                        last_ui_update = now
                        elapsed = max(0.001, now - batch_start_time)
                        speed_mbs = (batch_received / (1024 * 1024)) / elapsed
                        self.popup.update_progress(
                            batch_id=batch_id,
                            file_name=final_path.name,
                            current_index=file_idx,
                            total_files=total_files,
                            batch_received=batch_received,
                            batch_total=max(total_bytes, batch_received),
                            speed_mbs=speed_mbs,
                            direction="receive",
                            channel_mode=SINGLE_CHANNEL_LABEL,
                            elapsed_sec=elapsed,
                        )

                await asyncio.to_thread(current_fh.close)
                current_fh = None
                if expected_file_size > 0 and file_received != expected_file_size:
                    current_part_path.unlink(missing_ok=True)
                    current_part_path = None
                    raise ValueError(
                        f"Incomplete file transfer ({file_received}/{expected_file_size} bytes)"
                    )
                current_part_path.replace(final_path)
                current_part_path = None
                files_received += 1

                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": True,
                        "index": file_idx,
                        "saved_name": final_path.name,
                        "bytes": file_received,
                    },
                )

            end_raw = await self._read_encrypted_frame(reader, aesgcm)
            end_msg = json.loads(end_raw.decode("utf-8"))
            if end_msg.get("type") == "batch_end":
                elapsed = max(0.001, time.perf_counter() - batch_start_time)
                avg_mbs = (batch_received / (1024 * 1024)) / elapsed
                print(
                    f"[TRANSFER IN DONE] {files_received} file(s) via {SINGLE_CHANNEL_LABEL} "
                    f"in {elapsed:.1f}s ({avg_mbs * 8:.0f} Mbps / {avg_mbs:.1f} MB/s)"
                )
                self.popup.finish_batch(
                    batch_id=batch_id,
                    files_received=files_received,
                    total_bytes=batch_received,
                    avg_speed_mbs=avg_mbs,
                    save_dir=str(self.save_dir),
                    direction="receive",
                    channel_mode=SINGLE_CHANNEL_LABEL,
                    elapsed_sec=elapsed,
                )
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": True,
                        "files_received": files_received,
                        "total_bytes": batch_received,
                        "avg_speed_mbps": round(avg_mbs * 8.0, 2),
                    },
                )

        except (
            asyncio.IncompleteReadError,
            ConnectionResetError,
            BrokenPipeError,
            TimeoutError,
        ):
            if popup_started:
                print("[TRANSFER IN] Cancelled or connection dropped.")
                self.popup.show_error(batch_id, "Transfer cancelled")
        except (InvalidTag, ValueError, json.JSONDecodeError) as exc:
            print(f"[TRANSFER IN ERROR] {exc}")
            if popup_started:
                self.popup.show_error(batch_id, "Transfer verification failed")
        except OSError as exc:
            print(f"[TRANSFER IN IO ERROR] {exc}")
            if popup_started:
                self.popup.show_error(batch_id, f"Disk error: {exc}")
        finally:
            if current_fh is not None:
                try:
                    current_fh.close()
                except Exception:
                    pass
            if current_part_path is not None and current_part_path.exists():
                try:
                    current_part_path.unlink()
                except OSError:
                    pass

    # =====================================================
    # 1B. PHONE -> LAPTOP (Wi-Fi + USB Dual-Channel)
    # =====================================================
    def _record_dual_recv_progress(
        self, session: _DualReceiveSession, written: int
    ) -> None:
        now = time.perf_counter()
        should_emit = False
        batch_rec = 0
        speed_mbs = 0.0
        elapsed = 0.0
        fname = ""
        cidx = 1

        with session.stats_lock:
            session.batch_received += written
            if now - session.last_ui_update >= 0.12:
                session.last_ui_update = now
                should_emit = True
                batch_rec = session.batch_received
                elapsed = max(0.001, now - session.start_time)
                speed_mbs = (batch_rec / (1024 * 1024)) / elapsed
                fname = session.current_name
                cidx = session.current_index

        if should_emit:
            live_mode = (
                DUAL_CHANNEL_LABEL if session.secondary_alive else SINGLE_CHANNEL_LABEL
            )
            self.popup.update_progress(
                batch_id=session.batch_id,
                file_name=fname,
                current_index=cidx,
                total_files=session.total_files,
                batch_received=batch_rec,
                batch_total=max(session.total_bytes, batch_rec),
                speed_mbs=speed_mbs,
                direction="receive",
                channel_mode=live_mode,
                elapsed_sec=elapsed,
            )

    def _check_slot_done(
        self, session: _DualReceiveSession, slot: _DualFileSlot
    ) -> None:
        if not slot.use_dual:
            if slot.primary_eof:
                slot.done_event.set()
        else:
            if slot.primary_eof and (
                slot.secondary_eof
                or not session.secondary_alive
                or (slot.expected_size > 0 and slot.bytes_written >= slot.expected_size)
            ):
                slot.done_event.set()

    async def _handle_dual_receive_secondary(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        join_msg: dict,
        device_id: str = "",
    ) -> None:
        batch_id = str(join_msg.get("batch_id", ""))
        session = self._dual_recv_sessions.get(batch_id)
        if session is None:
            await self._send_encrypted_json(
                writer, aesgcm, nonces, {"ok": False, "message": "Session not found"}
            )
            return
        if session.device_id and device_id and session.device_id != device_id:
            await self._send_encrypted_json(
                writer, aesgcm, nonces, {"ok": False, "message": "Device mismatch"}
            )
            return

        session.secondary_alive = True
        session.used_dual = True
        session.secondary_joined.set()
        await self._send_encrypted_json(writer, aesgcm, nonces, {"ok": True})

        try:
            while True:
                plain = await asyncio.wait_for(
                    self._read_encrypted_frame(reader, aesgcm), timeout=15.0
                )
                if not plain:
                    continue
                tag = plain[0]
                if tag == TAG_CHUNK and len(plain) >= 13:
                    file_idx, offset = struct.unpack(">IQ", plain[1:13])
                    slot = session.open_files.get(file_idx)
                    if slot is not None:
                        written = await asyncio.to_thread(
                            _write_at_offset, slot, offset, memoryview(plain)[13:]
                        )
                        self._record_dual_recv_progress(session, written)
                elif tag == TAG_FILE_EOF and len(plain) >= 5:
                    (file_idx,) = struct.unpack(">I", plain[1:5])
                    slot = session.open_files.get(file_idx)
                    if slot is not None:
                        slot.secondary_eof = True
                        self._check_slot_done(session, slot)
                elif tag == TAG_BATCH_CLOSE:
                    break
        except Exception:
            pass
        finally:
            session.secondary_alive = False
            for slot in list(session.open_files.values()):
                self._check_slot_done(session, slot)

    async def _handle_dual_receive_primary(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        device_id: str,
        batch_start: dict,
    ) -> None:
        batch_id = str(batch_start.get("batch_id", int(time.time())))
        total_files = max(1, int(batch_start.get("total_files", 1)))
        total_bytes = max(0, int(batch_start.get("total_bytes", 0)))
        popup_started = False
        session: _DualReceiveSession | None = None

        try:
            if not self.is_enabled_fn():
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings",
                    },
                )
                return

            self.save_dir.mkdir(parents=True, exist_ok=True)
            session = _DualReceiveSession(
                batch_id=batch_id,
                total_files=total_files,
                total_bytes=total_bytes,
                start_time=time.perf_counter(),
                device_id=device_id,
            )
            self._dual_recv_sessions[batch_id] = session

            await self._send_encrypted_json(
                writer,
                aesgcm,
                nonces,
                {"ok": True, "dual_ready": True, "save_dir": str(self.save_dir)},
            )

            try:
                await asyncio.wait_for(session.secondary_joined.wait(), timeout=3.0)
            except TimeoutError:
                session.secondary_alive = False

            initial_mode = (
                DUAL_CHANNEL_LABEL if session.secondary_alive else SINGLE_CHANNEL_LABEL
            )
            print(
                f"[TRANSFER IN] {total_files} file(s) via {initial_mode} from {device_id} "
                f"({total_bytes / (1024 * 1024):.2f} MB)"
            )
            self.popup.start_batch(
                batch_id,
                total_files,
                total_bytes,
                direction="receive",
                channel_mode=initial_mode,
            )
            popup_started = True
            session.start_time = time.perf_counter()

            files_received = 0

            for file_idx in range(1, total_files + 1):
                file_meta_raw = await self._read_encrypted_frame(reader, aesgcm)
                file_meta = json.loads(file_meta_raw.decode("utf-8"))
                if file_meta.get("type") != "file_start":
                    raise ValueError("Expected file_start packet")

                raw_name = str(file_meta.get("name", f"file_{file_idx}"))
                expected_file_size = int(file_meta.get("size", 0) or 0)
                if expected_file_size > 0:
                    try:
                        free_bytes = shutil.disk_usage(self.save_dir).free
                        if free_bytes < expected_file_size + (16 * 1024 * 1024):
                            raise OSError("Insufficient disk space on PC")
                    except OSError:
                        raise
                    except Exception:
                        pass
                use_dual = bool(file_meta.get("dual", False)) and session.secondary_alive
                safe_name = sanitize_filename(raw_name, file_idx)
                final_path = unique_destination_path(self.save_dir, safe_name)
                part_path = final_path.with_name(
                    f".{final_path.name}.{secrets.token_hex(4)}.part"
                )
                fh = open(part_path, "wb", buffering=DISK_BUFFER_BYTES)

                slot = _DualFileSlot(
                    index=file_idx,
                    final_path=final_path,
                    part_path=part_path,
                    fh=fh,
                    use_dual=use_dual,
                    expected_size=expected_file_size,
                )
                session.open_files[file_idx] = slot
                with session.stats_lock:
                    session.current_index = file_idx
                    session.current_name = final_path.name

                live_mode = (
                    DUAL_CHANNEL_LABEL if use_dual else SINGLE_CHANNEL_LABEL
                )
                self.popup.update_progress(
                    batch_id=batch_id,
                    file_name=final_path.name,
                    current_index=file_idx,
                    total_files=total_files,
                    batch_received=session.batch_received,
                    batch_total=max(total_bytes, session.batch_received),
                    speed_mbs=0.0,
                    direction="receive",
                    channel_mode=live_mode,
                    elapsed_sec=time.perf_counter() - session.start_time,
                )

                await self._send_encrypted_json(
                    writer, aesgcm, nonces, {"ok": True, "dual": use_dual}
                )

                while True:
                    plain = await self._read_encrypted_frame(reader, aesgcm)
                    if not plain:
                        continue
                    tag = plain[0]
                    if tag == TAG_CHUNK and len(plain) >= 13:
                        f_idx, offset = struct.unpack(">IQ", plain[1:13])
                        target = session.open_files.get(f_idx)
                        if target is not None:
                            written = await asyncio.to_thread(
                                _write_at_offset, target, offset, memoryview(plain)[13:]
                            )
                            self._record_dual_recv_progress(session, written)
                    elif tag == TAG_FILE_EOF and len(plain) >= 5:
                        (f_idx,) = struct.unpack(">I", plain[1:5])
                        if f_idx == file_idx:
                            slot.primary_eof = True
                            self._check_slot_done(session, slot)
                            break

                await asyncio.wait_for(slot.done_event.wait(), timeout=60.0)

                session.open_files.pop(file_idx, None)
                await asyncio.to_thread(slot.fh.close)
                if expected_file_size > 0 and slot.bytes_written != expected_file_size:
                    slot.part_path.unlink(missing_ok=True)
                    raise ValueError(
                        f"Incomplete file transfer ({slot.bytes_written}/{expected_file_size} bytes)"
                    )
                slot.part_path.replace(slot.final_path)
                files_received += 1

                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": True,
                        "index": file_idx,
                        "saved_name": slot.final_path.name,
                        "bytes": slot.bytes_written,
                    },
                )

            end_raw = await self._read_encrypted_frame(reader, aesgcm)
            end_msg = json.loads(end_raw.decode("utf-8"))
            if end_msg.get("type") == "batch_end":
                elapsed = max(0.001, time.perf_counter() - session.start_time)
                avg_mbs = (session.batch_received / (1024 * 1024)) / elapsed
                final_mode = (
                    DUAL_CHANNEL_LABEL if session.used_dual else SINGLE_CHANNEL_LABEL
                )
                print(
                    f"[TRANSFER IN DONE] {files_received} file(s) via {final_mode} "
                    f"in {elapsed:.1f}s ({avg_mbs * 8:.0f} Mbps / {avg_mbs:.1f} MB/s)"
                )
                self.popup.finish_batch(
                    batch_id=batch_id,
                    files_received=files_received,
                    total_bytes=session.batch_received,
                    avg_speed_mbs=avg_mbs,
                    save_dir=str(self.save_dir),
                    direction="receive",
                    channel_mode=final_mode,
                    elapsed_sec=elapsed,
                )
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": True,
                        "files_received": files_received,
                        "total_bytes": session.batch_received,
                        "avg_speed_mbps": round(avg_mbs * 8.0, 2),
                    },
                )

        except (
            asyncio.IncompleteReadError,
            ConnectionResetError,
            BrokenPipeError,
            TimeoutError,
        ):
            if popup_started:
                print("[TRANSFER IN] Dual transfer cancelled or dropped.")
                self.popup.show_error(batch_id, "Transfer cancelled")
        except (InvalidTag, ValueError, json.JSONDecodeError) as exc:
            print(f"[TRANSFER IN ERROR] {exc}")
            if popup_started:
                self.popup.show_error(batch_id, "Transfer verification failed")
        except OSError as exc:
            print(f"[TRANSFER IN IO ERROR] {exc}")
            if popup_started:
                self.popup.show_error(batch_id, f"Disk error: {exc}")
        finally:
            self._dual_recv_sessions.pop(batch_id, None)
            if session is not None:
                for slot in list(session.open_files.values()):
                    try:
                        slot.fh.close()
                    except Exception:
                        pass
                    if slot.part_path.exists():
                        try:
                            slot.part_path.unlink()
                        except OSError:
                            pass
                session.open_files.clear()

    # =====================================================
    # 2A. LAPTOP -> PHONE (Single-Channel Wi-Fi)
    # =====================================================
    async def _handle_send_to_phone(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        device_id: str,
        pull_msg: dict,
    ) -> None:
        batch_id = str(pull_msg.get("batch_id", ""))
        batch = self._outgoing_batches.pop(batch_id, None)
        current_fh = None
        popup_started = False

        try:
            if not self.is_enabled_fn():
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings",
                    },
                )
                return

            if batch is None:
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {"ok": False, "message": "Transfer batch expired or not found"},
                )
                return

            total_files = len(batch.files)
            total_bytes = batch.total_bytes

            await self._send_encrypted_json(
                writer,
                aesgcm,
                nonces,
                {
                    "ok": True,
                    "total_files": total_files,
                    "total_bytes": total_bytes,
                },
            )

            print(
                f"[TRANSFER OUT] Sending {total_files} file(s) via {SINGLE_CHANNEL_LABEL} "
                f"to {device_id} ({total_bytes / (1024 * 1024):.2f} MB)"
            )
            self.popup.start_batch(
                batch_id,
                total_files,
                total_bytes,
                direction="send",
                channel_mode=SINGLE_CHANNEL_LABEL,
            )
            popup_started = True

            batch_start_time = time.perf_counter()
            batch_sent = 0
            files_sent = 0
            last_ui_update = 0.0

            for file_idx, file_path in enumerate(batch.files, start=1):
                file_size = file_path.stat().st_size
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "type": "file_start",
                        "index": file_idx,
                        "name": file_path.name,
                        "size": file_size,
                    },
                )

                self.popup.update_progress(
                    batch_id=batch_id,
                    file_name=file_path.name,
                    current_index=file_idx,
                    total_files=total_files,
                    batch_received=batch_sent,
                    batch_total=max(total_bytes, batch_sent),
                    speed_mbs=0.0,
                    direction="send",
                    channel_mode=SINGLE_CHANNEL_LABEL,
                    elapsed_sec=time.perf_counter() - batch_start_time,
                )

                current_fh = open(file_path, "rb", buffering=DISK_BUFFER_BYTES)
                while True:
                    nonce = nonces.next()
                    plain_len, wire_frame = await asyncio.to_thread(
                        _read_and_encrypt, current_fh, aesgcm, nonce
                    )
                    if plain_len == 0:
                        break

                    writer.write(wire_frame)
                    await writer.drain()
                    batch_sent += plain_len

                    now = time.perf_counter()
                    if now - last_ui_update >= 0.12:
                        last_ui_update = now
                        elapsed = max(0.001, now - batch_start_time)
                        speed_mbs = (batch_sent / (1024 * 1024)) / elapsed
                        self.popup.update_progress(
                            batch_id=batch_id,
                            file_name=file_path.name,
                            current_index=file_idx,
                            total_files=total_files,
                            batch_received=batch_sent,
                            batch_total=max(total_bytes, batch_sent),
                            speed_mbs=speed_mbs,
                            direction="send",
                            channel_mode=SINGLE_CHANNEL_LABEL,
                            elapsed_sec=elapsed,
                        )

                await asyncio.to_thread(current_fh.close)
                current_fh = None

                await self._send_encrypted_bytes(writer, aesgcm, nonces, b"")

                ack_raw = await self._read_encrypted_frame(reader, aesgcm)
                ack = json.loads(ack_raw.decode("utf-8"))
                if not ack.get("ok"):
                    raise ValueError(f"Phone rejected file {file_path.name}")
                files_sent += 1

            await self._send_encrypted_json(
                writer, aesgcm, nonces, {"type": "batch_end"}
            )
            end_ack_raw = await self._read_encrypted_frame(reader, aesgcm)
            end_ack = json.loads(end_ack_raw.decode("utf-8"))
            if end_ack.get("ok"):
                elapsed = max(0.001, time.perf_counter() - batch_start_time)
                avg_mbs = (batch_sent / (1024 * 1024)) / elapsed
                print(
                    f"[TRANSFER OUT DONE] Sent {files_sent} file(s) via {SINGLE_CHANNEL_LABEL} "
                    f"in {elapsed:.1f}s ({avg_mbs * 8:.0f} Mbps / {avg_mbs:.1f} MB/s)"
                )
                self.popup.finish_batch(
                    batch_id=batch_id,
                    files_received=files_sent,
                    total_bytes=batch_sent,
                    avg_speed_mbs=avg_mbs,
                    save_dir="",
                    direction="send",
                    channel_mode=SINGLE_CHANNEL_LABEL,
                    elapsed_sec=elapsed,
                )

        except (
            asyncio.IncompleteReadError,
            ConnectionResetError,
            BrokenPipeError,
            TimeoutError,
        ):
            if popup_started:
                print("[TRANSFER OUT] Cancelled or phone disconnected.")
                self.popup.show_error(batch_id, "Send to phone cancelled")
        except Exception as exc:
            print(f"[TRANSFER OUT ERROR] {exc}")
            if popup_started:
                self.popup.show_error(batch_id, f"Send failed: {exc}")
        finally:
            if current_fh is not None:
                try:
                    current_fh.close()
                except Exception:
                    pass

    # =====================================================
    # 2B. LAPTOP -> PHONE (Wi-Fi + USB Dual-Channel)
    # =====================================================
    async def _handle_dual_send_secondary(
        self,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        join_msg: dict,
        device_id: str = "",
    ) -> None:
        batch_id = str(join_msg.get("batch_id", ""))
        session = self._dual_send_sessions.get(batch_id)
        if session is None:
            await self._send_encrypted_json(
                writer, aesgcm, nonces, {"ok": False, "message": "Session not found"}
            )
            return
        if session.device_id and device_id and session.device_id != device_id:
            await self._send_encrypted_json(
                writer, aesgcm, nonces, {"ok": False, "message": "Device mismatch"}
            )
            return

        session.sec_writer = writer
        session.sec_aesgcm = aesgcm
        session.sec_nonces = nonces
        session.secondary_alive = True
        session.used_dual = True
        await self._send_encrypted_json(writer, aesgcm, nonces, {"ok": True})
        session.secondary_joined.set()

        await session.finished_event.wait()

    async def _handle_dual_send_primary(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        aesgcm: AESGCM,
        nonces: _NonceGenerator,
        device_id: str,
        pull_msg: dict,
    ) -> None:
        batch_id = str(pull_msg.get("batch_id", ""))
        batch = self._outgoing_batches.pop(batch_id, None)
        session: _DualSendSession | None = None
        current_fh = None
        popup_started = False

        try:
            if not self.is_enabled_fn():
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "ok": False,
                        "message": "Ultra-Fast File Sharing is OFF in Settings",
                    },
                )
                return

            if batch is None:
                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {"ok": False, "message": "Transfer batch expired or not found"},
                )
                return

            total_files = len(batch.files)
            total_bytes = batch.total_bytes

            session = _DualSendSession(batch_id=batch_id, device_id=device_id)
            self._dual_send_sessions[batch_id] = session

            await self._send_encrypted_json(
                writer,
                aesgcm,
                nonces,
                {
                    "ok": True,
                    "dual_ready": True,
                    "total_files": total_files,
                    "total_bytes": total_bytes,
                },
            )

            try:
                await asyncio.wait_for(session.secondary_joined.wait(), timeout=3.0)
            except TimeoutError:
                session.secondary_alive = False

            initial_mode = (
                DUAL_CHANNEL_LABEL if session.secondary_alive else SINGLE_CHANNEL_LABEL
            )
            print(
                f"[TRANSFER OUT] Sending {total_files} file(s) via {initial_mode} "
                f"to {device_id} ({total_bytes / (1024 * 1024):.2f} MB)"
            )
            self.popup.start_batch(
                batch_id,
                total_files,
                total_bytes,
                direction="send",
                channel_mode=initial_mode,
            )
            popup_started = True

            batch_start_time = time.perf_counter()
            batch_sent = 0
            files_sent = 0
            last_ui_update = 0.0

            def record_sent(n: int, fname: str, fidx: int) -> None:
                nonlocal batch_sent, last_ui_update
                assert session is not None
                batch_sent += n
                now = time.perf_counter()
                if now - last_ui_update >= 0.12:
                    last_ui_update = now
                    elapsed = max(0.001, now - batch_start_time)
                    speed_mbs = (batch_sent / (1024 * 1024)) / elapsed
                    live_mode = (
                        DUAL_CHANNEL_LABEL
                        if session.secondary_alive
                        else SINGLE_CHANNEL_LABEL
                    )
                    self.popup.update_progress(
                        batch_id=batch_id,
                        file_name=fname,
                        current_index=fidx,
                        total_files=total_files,
                        batch_received=batch_sent,
                        batch_total=max(total_bytes, batch_sent),
                        speed_mbs=speed_mbs,
                        direction="send",
                        channel_mode=live_mode,
                        elapsed_sec=elapsed,
                    )

            for file_idx, file_path in enumerate(batch.files, start=1):
                file_size = file_path.stat().st_size
                want_dual = (
                    session.secondary_alive and file_size >= DUAL_THRESHOLD_BYTES
                )

                await self._send_encrypted_json(
                    writer,
                    aesgcm,
                    nonces,
                    {
                        "type": "file_start",
                        "index": file_idx,
                        "name": file_path.name,
                        "size": file_size,
                        "dual": want_dual,
                    },
                )

                ready_raw = await self._read_encrypted_frame(reader, aesgcm)
                ready = json.loads(ready_raw.decode("utf-8"))
                if not ready.get("ok"):
                    raise ValueError(f"Phone could not prepare {file_path.name}")

                use_dual = want_dual and bool(ready.get("dual", False))
                file_mode = DUAL_CHANNEL_LABEL if use_dual else SINGLE_CHANNEL_LABEL

                self.popup.update_progress(
                    batch_id=batch_id,
                    file_name=file_path.name,
                    current_index=file_idx,
                    total_files=total_files,
                    batch_received=batch_sent,
                    batch_total=max(total_bytes, batch_sent),
                    speed_mbs=0.0,
                    direction="send",
                    channel_mode=file_mode,
                    elapsed_sec=time.perf_counter() - batch_start_time,
                )

                current_fh = open(file_path, "rb", buffering=DISK_BUFFER_BYTES)
                read_lock = threading.Lock()
                next_offset = [0]
                retry_queue: deque[tuple[int, bytes]] = deque()

                def next_chunk() -> tuple[int, bytes] | None:
                    with read_lock:
                        if retry_queue:
                            return retry_queue.popleft()
                        data = current_fh.read(CHUNK_SIZE)
                        if not data:
                            return None
                        off = next_offset[0]
                        next_offset[0] += len(data)
                        return off, data

                async def worker_primary() -> None:
                    while True:
                        item = await asyncio.to_thread(next_chunk)
                        if item is None:
                            break
                        off, chunk = item
                        wire = await asyncio.to_thread(
                            _encrypt_tagged_chunk,
                            aesgcm,
                            nonces.next(),
                            file_idx,
                            off,
                            chunk,
                        )
                        writer.write(wire)
                        await writer.drain()
                        record_sent(len(chunk), file_path.name, file_idx)

                async def worker_secondary() -> None:
                    assert session is not None
                    sec_w = session.sec_writer
                    sec_a = session.sec_aesgcm
                    sec_n = session.sec_nonces
                    if sec_w is None or sec_a is None or sec_n is None:
                        session.secondary_alive = False
                        return
                    while session.secondary_alive:
                        item = await asyncio.to_thread(next_chunk)
                        if item is None:
                            break
                        off, chunk = item
                        try:
                            wire = await asyncio.to_thread(
                                _encrypt_tagged_chunk,
                                sec_a,
                                sec_n.next(),
                                file_idx,
                                off,
                                chunk,
                            )
                            sec_w.write(wire)
                            await sec_w.drain()
                            record_sent(len(chunk), file_path.name, file_idx)
                        except Exception:
                            with read_lock:
                                retry_queue.append((off, chunk))
                            session.secondary_alive = False
                            return

                    if session.secondary_alive:
                        try:
                            eof_bytes = struct.pack(">BI", TAG_FILE_EOF, file_idx)
                            await self._send_encrypted_bytes(
                                sec_w, sec_a, sec_n, eof_bytes
                            )
                        except Exception:
                            session.secondary_alive = False

                if use_dual:
                    await asyncio.gather(worker_primary(), worker_secondary())
                    while retry_queue:
                        off, chunk = retry_queue.popleft()
                        wire = await asyncio.to_thread(
                            _encrypt_tagged_chunk,
                            aesgcm,
                            nonces.next(),
                            file_idx,
                            off,
                            chunk,
                        )
                        writer.write(wire)
                        await writer.drain()
                        record_sent(len(chunk), file_path.name, file_idx)
                else:
                    await worker_primary()

                await asyncio.to_thread(current_fh.close)
                current_fh = None

                eof_bytes = struct.pack(">BI", TAG_FILE_EOF, file_idx)
                await self._send_encrypted_bytes(writer, aesgcm, nonces, eof_bytes)

                ack_raw = await self._read_encrypted_frame(reader, aesgcm)
                ack = json.loads(ack_raw.decode("utf-8"))
                if not ack.get("ok"):
                    raise ValueError(f"Phone rejected file {file_path.name}")
                files_sent += 1

            if (
                session.secondary_alive
                and session.sec_writer is not None
                and session.sec_aesgcm is not None
                and session.sec_nonces is not None
            ):
                try:
                    await self._send_encrypted_bytes(
                        session.sec_writer,
                        session.sec_aesgcm,
                        session.sec_nonces,
                        bytes([TAG_BATCH_CLOSE]),
                    )
                except Exception:
                    pass

            await self._send_encrypted_json(
                writer, aesgcm, nonces, {"type": "batch_end"}
            )
            end_ack_raw = await self._read_encrypted_frame(reader, aesgcm)
            end_ack = json.loads(end_ack_raw.decode("utf-8"))
            if end_ack.get("ok"):
                elapsed = max(0.001, time.perf_counter() - batch_start_time)
                avg_mbs = (batch_sent / (1024 * 1024)) / elapsed
                final_mode = (
                    DUAL_CHANNEL_LABEL if session.used_dual else SINGLE_CHANNEL_LABEL
                )
                print(
                    f"[TRANSFER OUT DONE] Sent {files_sent} file(s) via {final_mode} "
                    f"in {elapsed:.1f}s ({avg_mbs * 8:.0f} Mbps / {avg_mbs:.1f} MB/s)"
                )
                self.popup.finish_batch(
                    batch_id=batch_id,
                    files_received=files_sent,
                    total_bytes=batch_sent,
                    avg_speed_mbs=avg_mbs,
                    save_dir="",
                    direction="send",
                    channel_mode=final_mode,
                    elapsed_sec=elapsed,
                )

        except (
            asyncio.IncompleteReadError,
            ConnectionResetError,
            BrokenPipeError,
            TimeoutError,
        ):
            if popup_started:
                print("[TRANSFER OUT] Dual send cancelled or disconnected.")
                self.popup.show_error(batch_id, "Send to phone cancelled")
        except Exception as exc:
            print(f"[TRANSFER OUT ERROR] {exc}")
            if popup_started:
                self.popup.show_error(batch_id, f"Send failed: {exc}")
        finally:
            if current_fh is not None:
                try:
                    current_fh.close()
                except Exception:
                    pass
            self._dual_send_sessions.pop(batch_id, None)
            if session is not None:
                session.finished_event.set()
