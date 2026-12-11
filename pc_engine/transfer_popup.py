import os
import queue
import sys
import threading
import time
from pathlib import Path


def _format_bytes(num_bytes: int) -> str:
    value = float(max(0, num_bytes))
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            if unit == "B":
                return f"{int(value)} B"
            return f"{value:.2f} {unit}"
        value /= 1024.0
    return f"{num_bytes} B"


def _format_duration(seconds: float) -> str:
    total = max(0, int(seconds))
    hrs, rem = divmod(total, 3600)
    mins, secs = divmod(rem, 60)
    if hrs > 0:
        return f"{hrs}:{mins:02d}:{secs:02d}"
    return f"{mins:02d}:{secs:02d}"


def _format_speed(speed_mbs: float) -> str:
    mbps = max(0.0, speed_mbs * 8.0)
    return f"{mbps:.0f} Mbps ({speed_mbs:.1f} MB/s)"


class TransferPopupManager:
    """Windows-ൽ താഴെ വലതുവശത്ത് വരുന്ന 2-വേ ഫയൽ ട്രാൻസ്ഫർ പോപ്പ്-അപ്പ് (Live Time + Channel + Mbps)."""

    def __init__(self) -> None:
        self._queue: queue.Queue[dict] = queue.Queue()
        self._started = False
        self._lock = threading.Lock()
        self._thread: threading.Thread | None = None

    def _ensure_started(self) -> None:
        with self._lock:
            if self._started:
                return
            self._started = True
            self._thread = threading.Thread(
                target=self._run_tk_loop,
                name="AllConnectTransferPopup",
                daemon=True,
            )
            self._thread.start()

    def start_batch(
        self,
        batch_id: str,
        total_files: int,
        total_bytes: int,
        direction: str = "receive",
        channel_mode: str = "Single Channel (Local Wi-Fi)",
    ) -> None:
        self._ensure_started()
        self._queue.put(
            {
                "event": "batch_start",
                "batch_id": batch_id,
                "total_files": total_files,
                "total_bytes": total_bytes,
                "direction": direction,
                "channel_mode": channel_mode,
            }
        )

    def update_progress(
        self,
        batch_id: str,
        file_name: str,
        current_index: int,
        total_files: int,
        batch_received: int,
        batch_total: int,
        speed_mbs: float,
        direction: str = "receive",
        channel_mode: str = "Single Channel (Local Wi-Fi)",
        elapsed_sec: float = 0.0,
    ) -> None:
        self._ensure_started()
        self._queue.put(
            {
                "event": "progress",
                "batch_id": batch_id,
                "file_name": file_name,
                "current_index": current_index,
                "total_files": total_files,
                "batch_received": batch_received,
                "batch_total": batch_total,
                "speed_mbs": speed_mbs,
                "direction": direction,
                "channel_mode": channel_mode,
                "elapsed_sec": elapsed_sec,
            }
        )

    def finish_batch(
        self,
        batch_id: str,
        files_received: int,
        total_bytes: int,
        avg_speed_mbs: float,
        save_dir: str = "",
        direction: str = "receive",
        channel_mode: str = "Single Channel (Local Wi-Fi)",
        elapsed_sec: float = 0.0,
    ) -> None:
        self._ensure_started()
        self._queue.put(
            {
                "event": "batch_done",
                "batch_id": batch_id,
                "files_received": files_received,
                "total_bytes": total_bytes,
                "avg_speed_mbs": avg_speed_mbs,
                "save_dir": save_dir,
                "direction": direction,
                "channel_mode": channel_mode,
                "elapsed_sec": elapsed_sec,
            }
        )

    def show_error(self, batch_id: str, message: str) -> None:
        self._ensure_started()
        self._queue.put(
            {
                "event": "error",
                "batch_id": batch_id,
                "message": message,
            }
        )

    def stop(self) -> None:
        if self._started:
            self._queue.put({"event": "shutdown"})

    def _run_tk_loop(self) -> None:
        try:
            import tkinter as tk
        except Exception:
            return

        try:
            root = tk.Tk()
        except Exception:
            return

        root.title("All Connect Transfer")
        root.overrideredirect(True)
        root.attributes("-topmost", True)
        root.configure(bg="#00D2B8")
        root.withdraw()

        win_w = 404
        win_h = 180
        screen_w = root.winfo_screenwidth()
        screen_h = root.winfo_screenheight()
        pos_x = max(12, screen_w - win_w - 18)
        pos_y = max(12, screen_h - win_h - 62)
        root.geometry(f"{win_w}x{win_h}+{pos_x}+{pos_y}")

        card = tk.Frame(root, bg="#131B2E", padx=14, pady=12)
        card.pack(fill="both", expand=True, padx=1, pady=1)

        header_row = tk.Frame(card, bg="#131B2E")
        header_row.pack(fill="x")

        title_var = tk.StringVar(value="All Connect • Turbo Transfer")
        title_lbl = tk.Label(
            header_row,
            textvariable=title_var,
            bg="#131B2E",
            fg="#00D2B8",
            font=("Segoe UI", 10, "bold"),
            anchor="w",
        )
        title_lbl.pack(side="left", fill="x", expand=True)

        state = {
            "batch_id": "",
            "hidden_for_batch": False,
            "save_dir": "",
            "auto_hide_job": None,
            "active": False,
            "start_perf": 0.0,
        }

        def cancel_auto_hide() -> None:
            job = state["auto_hide_job"]
            if job is not None:
                try:
                    root.after_cancel(job)
                except Exception:
                    pass
                state["auto_hide_job"] = None

        def hide_popup() -> None:
            cancel_auto_hide()
            state["hidden_for_batch"] = True
            root.withdraw()

        def open_save_folder() -> None:
            folder = state["save_dir"]
            if folder and Path(folder).exists() and sys.platform == "win32":
                try:
                    os.startfile(folder)
                except OSError:
                    pass

        hide_btn = tk.Button(
            header_row,
            text="Hide",
            command=hide_popup,
            bg="#1E293B",
            fg="#E2E8F0",
            activebackground="#334155",
            activeforeground="#FFFFFF",
            relief="flat",
            bd=0,
            padx=10,
            pady=2,
            cursor="hand2",
            font=("Segoe UI", 8, "bold"),
        )
        hide_btn.pack(side="right")

        # Channel Badge + Live Elapsed Time Row
        meta_row = tk.Frame(card, bg="#131B2E")
        meta_row.pack(fill="x", pady=(6, 4))

        channel_var = tk.StringVar(value="Single Channel (Local Wi-Fi)")
        channel_lbl = tk.Label(
            meta_row,
            textvariable=channel_var,
            bg="#1E293B",
            fg="#93C5FD",
            font=("Segoe UI", 8, "bold"),
            padx=8,
            pady=2,
            anchor="w",
        )
        channel_lbl.pack(side="left")

        time_var = tk.StringVar(value="Time: 00:00")
        time_lbl = tk.Label(
            meta_row,
            textvariable=time_var,
            bg="#131B2E",
            fg="#F8FAFC",
            font=("Segoe UI", 8, "bold"),
            anchor="e",
        )
        time_lbl.pack(side="right")

        file_var = tk.StringVar(value="Preparing turbo transfer...")
        file_lbl = tk.Label(
            card,
            textvariable=file_var,
            bg="#131B2E",
            fg="#F8FAFC",
            font=("Segoe UI", 9, "bold"),
            anchor="w",
        )
        file_lbl.pack(fill="x", pady=(4, 6))

        bar_canvas = tk.Canvas(
            card,
            height=10,
            bg="#0B101B",
            highlightthickness=0,
            bd=0,
        )
        bar_canvas.pack(fill="x", pady=(0, 8))
        bar_rect = bar_canvas.create_rectangle(0, 0, 0, 10, fill="#00D2B8", width=0)

        bottom_row = tk.Frame(card, bg="#131B2E")
        bottom_row.pack(fill="x")

        stats_var = tk.StringVar(value="0% • 0 Mbps (0.0 MB/s)")
        stats_lbl = tk.Label(
            bottom_row,
            textvariable=stats_var,
            bg="#131B2E",
            fg="#94A3B8",
            font=("Segoe UI", 8),
            anchor="w",
        )
        stats_lbl.pack(side="left", fill="x", expand=True)

        open_btn = tk.Button(
            bottom_row,
            text="Open Folder",
            command=open_save_folder,
            bg="#00D2B8",
            fg="#0B101B",
            activebackground="#14B8A6",
            activeforeground="#0B101B",
            relief="flat",
            bd=0,
            padx=10,
            pady=2,
            cursor="hand2",
            font=("Segoe UI", 8, "bold"),
        )

        def apply_channel_badge(mode_text: str) -> None:
            channel_var.set(mode_text)
            if "dual" in mode_text.lower():
                channel_lbl.config(bg="#0F2E32", fg="#00D2B8")
            else:
                channel_lbl.config(bg="#1E293B", fg="#93C5FD")

        def set_bar(percent: float, color: str = "#00D2B8") -> None:
            clamped = max(0.0, min(100.0, percent))
            width = bar_canvas.winfo_width()
            if width <= 1:
                width = win_w - 30
            fill_w = int((width * clamped) / 100.0)
            bar_canvas.coords(bar_rect, 0, 0, fill_w, 10)
            bar_canvas.itemconfig(bar_rect, fill=color)

        def show_window() -> None:
            root.deiconify()
            root.attributes("-topmost", True)
            root.lift()

        def poll_queue() -> None:
            try:
                while True:
                    msg = self._queue.get_nowait()
                    ev = msg.get("event")

                    if ev == "shutdown":
                        root.destroy()
                        return

                    if ev == "batch_start":
                        cancel_auto_hide()
                        direction = str(msg.get("direction", "receive"))
                        mode_text = str(
                            msg.get("channel_mode", "Single Channel (Local Wi-Fi)")
                        )
                        state["batch_id"] = str(msg.get("batch_id", ""))
                        state["hidden_for_batch"] = False
                        state["active"] = True
                        state["start_perf"] = time.perf_counter()
                        open_btn.pack_forget()
                        hide_btn.config(text="Hide")
                        total_files = int(msg.get("total_files", 1))
                        total_bytes = int(msg.get("total_bytes", 0))
                        if direction == "send":
                            title_var.set("All Connect • Turbo Sending to Phone")
                            file_var.set(f"Sending {total_files} file(s)...")
                        else:
                            title_var.set("All Connect • Turbo Receiving")
                            file_var.set(f"Receiving {total_files} file(s)...")
                        title_lbl.config(fg="#00D2B8")
                        apply_channel_badge(mode_text)
                        time_var.set("Time: 00:00")
                        stats_var.set(f"0% • 0 B / {_format_bytes(total_bytes)}")
                        set_bar(0.0, "#00D2B8")
                        show_window()

                    elif ev == "progress":
                        if state["hidden_for_batch"]:
                            continue
                        cur = int(msg.get("current_index", 1))
                        total_files = int(msg.get("total_files", 1))
                        fname = str(msg.get("file_name", "file"))
                        if len(fname) > 36:
                            fname = fname[:33] + "..."
                        rec = int(msg.get("batch_received", 0))
                        tot = int(msg.get("batch_total", 0))
                        speed_mbs = float(msg.get("speed_mbs", 0.0))
                        mode_text = str(
                            msg.get("channel_mode", "Single Channel (Local Wi-Fi)")
                        )
                        elapsed = float(msg.get("elapsed_sec", 0.0))
                        pct = (rec * 100.0 / tot) if tot > 0 else 0.0

                        apply_channel_badge(mode_text)
                        time_var.set(f"Time: {_format_duration(elapsed)}")
                        file_var.set(f"File {cur}/{total_files} • {fname}")
                        stats_var.set(
                            f"{pct:.0f}% • {_format_speed(speed_mbs)} • {_format_bytes(rec)} / {_format_bytes(tot)}"
                        )
                        set_bar(pct, "#00D2B8")

                    elif ev == "batch_done":
                        cancel_auto_hide()
                        state["active"] = False
                        direction = str(msg.get("direction", "receive"))
                        count = int(msg.get("files_received", 0))
                        tot = int(msg.get("total_bytes", 0))
                        avg_mbs = float(msg.get("avg_speed_mbs", 0.0))
                        elapsed = float(msg.get("elapsed_sec", 0.0))
                        mode_text = str(
                            msg.get("channel_mode", "Single Channel (Local Wi-Fi)")
                        )
                        state["save_dir"] = str(msg.get("save_dir", ""))

                        if not state["hidden_for_batch"]:
                            label = "1 file" if count == 1 else f"{count} files"
                            title_lbl.config(fg="#22C55E")
                            apply_channel_badge(mode_text)
                            time_var.set(f"Done in {_format_duration(elapsed)}")
                            if direction == "send":
                                title_var.set("All Connect • Sent to Phone")
                                file_var.set(f"{label} sent successfully!")
                                open_btn.pack_forget()
                            else:
                                title_var.set("All Connect • Transfer Complete")
                                file_var.set(f"{label} received successfully!")
                                if state["save_dir"]:
                                    open_btn.pack(side="right")
                            stats_var.set(
                                f"{_format_bytes(tot)} • Avg {_format_speed(avg_mbs)}"
                            )
                            set_bar(100.0, "#22C55E")
                            hide_btn.config(text="Close")
                            show_window()
                            state["auto_hide_job"] = root.after(8000, hide_popup)

                    elif ev == "error":
                        cancel_auto_hide()
                        state["active"] = False
                        err_msg = str(msg.get("message", "Transfer interrupted"))
                        if not state["hidden_for_batch"]:
                            title_var.set("All Connect • Transfer Stopped")
                            title_lbl.config(fg="#F59E0B")
                            file_var.set(err_msg)
                            stats_var.set("Check connection and try again")
                            set_bar(100.0, "#F59E0B")
                            hide_btn.config(text="Close")
                            open_btn.pack_forget()
                            show_window()
                            state["auto_hide_job"] = root.after(4000, hide_popup)

            except queue.Empty:
                pass

            if state["active"] and not state["hidden_for_batch"]:
                live_elapsed = time.perf_counter() - state["start_perf"]
                time_var.set(f"Time: {_format_duration(live_elapsed)}")

            root.after(100, poll_queue)

        root.after(100, poll_queue)
        root.mainloop()