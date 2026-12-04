#!/usr/bin/env python3
"""Tk GUI for loading a raw RV32 binary over the board's UART bridge."""

from __future__ import annotations

import codecs
import errno
import faulthandler
import fcntl
import glob
import os
from pathlib import Path
import queue
import re
import select
import stat
import struct
import termios
import threading
import time
import tkinter as tk
from datetime import datetime
from tkinter import filedialog, messagebox, ttk
from zoneinfo import ZoneInfo


BAUD_RATE = 115_200
MAX_IMAGE_BYTES = 16 * 1024
DEVICE_PATTERNS = ("/dev/ttyACM*", "/dev/ttyUSB*")
IO_POLL_SECONDS = 0.05
TRANSFER_TIMEOUT_SECONDS = 5.0
RX_BATCH_SECONDS = 0.025
RX_BATCH_BYTES = 4096
GUI_POLL_MS = 25
GUI_MESSAGE_LIMIT = 80
GUI_BYTE_LIMIT = 32 * 1024
GUI_TIME_BUDGET = 0.008
LOG_CHAR_LIMIT = 200_000
MESSAGE_QUEUE_LIMIT = 1024


def default_firmware(project_dir: Path) -> Path | None:
    """Prefer exported UART firmware; never pick the Flash constants image."""
    exports = []
    for path in (project_dir / "tools" / "outputs").glob("helloworld_*.bin"):
        match = re.fullmatch(r"helloworld_(\d{8})_(\d{6})(?:_(\d+))?\.bin", path.name)
        if match:
            exports.append(((match[1], match[2], int(match[3] or 0)), path))
    exports = [path for _, path in sorted(exports, reverse=True)]
    candidates = exports + [project_dir / path for path in (
        "cmake-build-debug/helloworld.bin", "build/helloworld.bin", "firmware/hi.bin")]
    for path in candidates:
        try:
            if path.is_file() and 0 < path.stat().st_size <= MAX_IMAGE_BYTES:
                return path
        except OSError:
            continue
    return None


def find_serial_devices() -> list[str]:
    """Return the USB serial devices relevant to this board."""
    devices: set[str] = set()
    for pattern in DEVICE_PATTERNS:
        devices.update(glob.glob(pattern))
    return sorted(devices)


def find_port_holders(device: str) -> list[tuple[int, str]]:
    """Return (pid, comm) for every process that currently has `device` open.

    Scans /proc instead of shelling out to lsof/fuser: neither is guaranteed to
    be installed (both were missing on the machine this was written on), and
    scanning /proc cannot be fooled by a tool that simply prints nothing.
    Processes we cannot inspect (other users) are skipped silently.
    """
    target = os.path.realpath(device)
    me = os.getpid()
    holders: list[tuple[int, str]] = []

    for entry in glob.glob("/proc/[0-9]*"):
        try:
            pid = int(entry.rsplit("/", 1)[1])
        except ValueError:
            continue
        if pid == me or pid == 1:
            continue

        fd_dir = os.path.join(entry, "fd")
        try:
            fds = os.listdir(fd_dir)
        except OSError:
            continue  # 进程已经退出，或者没有权限看

        busy = False
        for name in fds:
            try:
                link = os.readlink(os.path.join(fd_dir, name))
            except OSError:
                continue
            if link == device or os.path.realpath(link) == target:
                busy = True
                break
        if not busy:
            continue

        try:
            with open(os.path.join(entry, "comm"), "r") as handle:
                comm = handle.read().strip()
        except OSError:
            comm = "?"
        holders.append((pid, comm))

    return holders


def transmit_image(fd: int, data: bytes, stop: threading.Event, progress) -> None:
    """Send without tcdrain's unbounded wait; cancellation stays responsive."""
    deadline = time.monotonic() + max(
        TRANSFER_TIMEOUT_SECONDS, len(data) * 30 / BAUD_RATE + 2.0)
    wire_done = time.monotonic()
    view = memoryview(data)
    sent = 0
    while sent < len(data):
        if stop.is_set():
            raise InterruptedError("用户取消")
        if time.monotonic() >= deadline:
            raise TimeoutError("串口发送超时，请检查 USB 连接，按 RESET 后重新下载。")
        _, writable, _ = select.select([], [fd], [], IO_POLL_SECONDS)
        if not writable:
            continue
        try:
            count = os.write(fd, view[sent:sent + 256])
        except BlockingIOError:
            continue
        if count <= 0:
            raise OSError("串口写入返回 0 字节")
        sent += count
        # Some USB drivers report an empty host queue before the bridge has
        # clocked out the bytes. Also allow their full 8-N-1 wire time.
        wire_done = max(wire_done, time.monotonic()) + count * 10 / BAUD_RATE
        progress(sent, len(data))

    while True:
        if stop.is_set():
            raise InterruptedError("用户取消")
        now = time.monotonic()
        try:
            queued = struct.unpack("I", fcntl.ioctl(
                fd, termios.TIOCOUTQ, struct.pack("I", 0)))[0]
        except OSError as exc:
            if exc.errno not in (errno.ENOTTY, errno.EINVAL, errno.ENOSYS):
                raise
            queued = 0  # Unsupported driver: retain the wire-time bound.
        if queued == 0 and now >= wire_done + 0.05:
            return
        if now >= deadline:
            raise TimeoutError("串口发送队列未排空，请检查 USB 连接后重试。")
        stop.wait(IO_POLL_SECONDS)


def configure_serial_115200_8n1(fd: int) -> None:
    """Put an already opened Linux tty into raw 115200-8-N-1 mode."""
    attrs = termios.tcgetattr(fd)

    # Raw input/output: do not translate bytes or perform software flow control.
    attrs[0] = 0
    attrs[1] = 0

    cflag = attrs[2]
    cflag &= ~(termios.CSIZE | termios.PARENB | termios.CSTOPB)
    if hasattr(termios, "CRTSCTS"):
        cflag &= ~termios.CRTSCTS
    cflag |= termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[2] = cflag

    # No canonical processing, echo, or signal-character handling.
    attrs[3] = 0
    attrs[4] = termios.B115200
    attrs[5] = termios.B115200
    attrs[6][termios.VMIN] = 0
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)


class UartLoaderGui:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.messages: queue.Queue[tuple] = queue.Queue(maxsize=MESSAGE_QUEUE_LIMIT)
        self.stop_event = threading.Event()
        self.worker: threading.Thread | None = None
        # 会话序号：旧会话退出时也会丢一条 done 进队列，如果不带序号，
        # 它会把刚开起来的新会话状态清掉。
        self.session_seq = 0
        self.active = False
        self.stopping = False
        self.closing = False
        self.closed = False
        self.stop_poll_scheduled = False
        self.pending_download: tuple[str, str, bytes] | None = None
        self.log_chars = 0
        self.rx_decoder = codecs.getincrementaldecoder("utf-8")("backslashreplace")

        project_dir = Path(__file__).resolve().parent.parent
        default_image = default_firmware(project_dir)

        root.title("RV32 UART 程序下载器")
        root.minsize(680, 480)
        root.columnconfigure(0, weight=1)
        root.rowconfigure(0, weight=1)

        outer = ttk.Frame(root, padding=14)
        outer.grid(row=0, column=0, sticky="nsew")
        outer.columnconfigure(1, weight=1)
        outer.rowconfigure(6, weight=1)

        ttk.Label(outer, text="串口设备").grid(
            row=0, column=0, padx=(0, 8), pady=5, sticky="w"
        )
        self.device_var = tk.StringVar()
        self.device_box = ttk.Combobox(
            outer, textvariable=self.device_var, state="normal"
        )
        self.device_box.grid(row=0, column=1, pady=5, sticky="ew")
        self.refresh_button = ttk.Button(
            outer, text="刷新", command=self.refresh_devices
        )
        self.refresh_button.grid(row=0, column=2, padx=(8, 0), pady=5)

        ttk.Label(outer, text="程序镜像").grid(
            row=1, column=0, padx=(0, 8), pady=5, sticky="w"
        )
        self.image_var = tk.StringVar(
            value=str(default_image) if default_image is not None else ""
        )
        self.image_entry = ttk.Entry(outer, textvariable=self.image_var)
        self.image_entry.grid(row=1, column=1, pady=5, sticky="ew")
        self.browse_button = ttk.Button(
            outer, text="选择…", command=self.choose_image
        )
        self.browse_button.grid(row=1, column=2, padx=(8, 0), pady=5)

        ttk.Label(outer, text="串口格式").grid(
            row=2, column=0, padx=(0, 8), pady=5, sticky="w"
        )
        ttk.Label(outer, text="115200 baud，8-N-1，无流控").grid(
            row=2, column=1, columnspan=2, pady=5, sticky="w"
        )

        self.progress = ttk.Progressbar(outer, mode="determinate", maximum=100)
        self.progress.grid(row=3, column=0, columnspan=3, pady=(10, 4), sticky="ew")

        button_row = ttk.Frame(outer)
        button_row.grid(row=4, column=0, columnspan=3, pady=8, sticky="ew")
        button_row.columnconfigure(0, weight=1)
        self.download_button = ttk.Button(
            button_row, text="下载并监听串口", command=self.start_download
        )
        self.download_button.grid(row=0, column=0, sticky="ew")
        self.disconnect_button = ttk.Button(
            button_row, text="断开", command=self.disconnect, state="disabled"
        )
        self.disconnect_button.grid(row=0, column=1, padx=(8, 0))

        self.status_var = tk.StringVar(value="先按一下板上 RESET，再点击下载。")
        ttk.Label(outer, textvariable=self.status_var).grid(
            row=5, column=0, columnspan=3, pady=(0, 8), sticky="w"
        )

        log_frame = ttk.LabelFrame(outer, text="串口输出 / 操作日志", padding=6)
        log_frame.grid(row=6, column=0, columnspan=3, sticky="nsew")
        log_frame.columnconfigure(0, weight=1)
        log_frame.rowconfigure(0, weight=1)
        self.log = tk.Text(log_frame, height=15, wrap="char", state="disabled")
        self.log.grid(row=0, column=0, sticky="nsew")
        scrollbar = ttk.Scrollbar(log_frame, orient="vertical", command=self.log.yview)
        scrollbar.grid(row=0, column=1, sticky="ns")
        self.log.configure(yscrollcommand=scrollbar.set)

        hint = (
            "流程：按 RESET → 点击“下载并监听串口” → 提示完成后按 START。"
            "下载的是易失性程序 RAM，重新复位后需要再次下载。"
        )
        ttk.Label(outer, text=hint, wraplength=640).grid(
            row=7, column=0, columnspan=3, pady=(10, 0), sticky="w"
        )

        self.refresh_devices()
        self.poll_after_id = self.root.after(GUI_POLL_MS, self.poll_messages)
        self.root.protocol("WM_DELETE_WINDOW", self.close_window)

    def refresh_devices(self) -> None:
        previous = self.device_var.get().strip()
        devices = find_serial_devices()
        self.device_box["values"] = devices
        if previous and previous in devices:
            self.device_var.set(previous)
        elif devices:
            self.device_var.set(devices[0])
        elif not previous:
            self.device_var.set("")
        self.status_var.set(
            f"找到 {len(devices)} 个 USB 串口。" if devices else
            "没有找到 ttyACM/ttyUSB 设备，请检查连接后刷新。"
        )

    def choose_image(self) -> None:
        initial = Path(self.image_var.get()).expanduser()
        filename = filedialog.askopenfilename(
            title="选择 RV32 裸二进制镜像",
            initialdir=str(initial.parent if initial.parent.is_dir() else Path.cwd()),
            filetypes=(("Binary image", "*.bin"), ("All files", "*")),
        )
        if filename:
            self.image_var.set(filename)

    def append_log(self, text: str) -> None:
        self.log.configure(state="normal")
        self.log.insert("end", text)
        self.log_chars += len(text)
        if self.log_chars > LOG_CHAR_LIMIT:
            excess = self.log_chars - LOG_CHAR_LIMIT
            self.log.delete("1.0", f"1.0 + {excess} chars")
            self.log_chars -= excess
        self.log.see("end")
        self.log.configure(state="disabled")

    def set_controls_active(self, active: bool) -> None:
        self.active = active
        # A second download waits asynchronously for the previous descriptor to
        # close. Never join a worker from a Tk callback.
        self.device_box.configure(state="normal")
        self.image_entry.configure(state="normal")
        self.refresh_button.configure(state="normal")
        self.browse_button.configure(state="normal")
        self.download_button.configure(
            state="disabled" if self.stopping or self.closing else "normal")
        self.disconnect_button.configure(
            state="normal" if active and not self.stopping else "disabled")

    def stop_worker(self, reason: str = "") -> None:
        """Request cancellation and let Tk keep servicing input while it exits."""
        self.stop_event.set()
        self.stopping = True
        if reason:
            self.append_log(f"[{reason}]\n")
        self.status_var.set("正在释放串口…")
        self.set_controls_active(self.worker is not None)
        self.schedule_worker_check()

    def schedule_worker_check(self) -> None:
        if not self.stop_poll_scheduled and not self.closed:
            self.stop_poll_scheduled = True
            self.root.after(20, self.finish_worker)

    def finish_worker(self) -> None:
        self.stop_poll_scheduled = False
        if self.worker is not None and self.worker.is_alive():
            self.schedule_worker_check()
            return
        self.worker = None
        was_stopping = self.stopping
        self.stopping = False
        self.set_controls_active(False)
        if was_stopping:
            self.status_var.set("已断开。按 RESET 后可重新下载。")
        if self.closing:
            self.closed = True
            if self.poll_after_id is not None:
                self.root.after_cancel(self.poll_after_id)
                self.poll_after_id = None
            self.root.destroy()
        elif self.pending_download is not None:
            device, image_name, data = self.pending_download
            self.pending_download = None
            self.begin_download(device, image_name, data)

    def start_download(self) -> None:
        device = self.device_var.get().strip()
        image_path = Path(self.image_var.get()).expanduser()
        if not device:
            messagebox.showerror("没有串口", "请选择串口设备。")
            return
        if not image_path.is_file():
            messagebox.showerror("文件不存在", f"找不到程序镜像：\n{image_path}")
            return
        if image_path.name.startswith("helloworld_flash_"):
            messagebox.showerror(
                "请选择 UART 固件",
                "这是外部 Flash 的常量镜像。UART 下载请选择 helloworld_时间.bin。")
            return

        try:
            if image_path.stat().st_size > MAX_IMAGE_BYTES:
                messagebox.showerror("镜像过大", "UART 程序镜像不能超过 16 KiB。")
                return
            data = image_path.read_bytes()
        except OSError as exc:
            messagebox.showerror("读取失败", str(exc))
            return

        if not data:
            messagebox.showerror("空镜像", "不能下载空文件。")
            return
        if len(data) > MAX_IMAGE_BYTES:
            messagebox.showerror(
                "镜像过大",
                f"当前程序 RAM 最多容纳 {MAX_IMAGE_BYTES} 字节，"
                f"所选文件为 {len(data)} 字节。",
            )
            return

        if self.closing:
            return
        if self.worker is not None:
            self.pending_download = (device, image_path.name, data)
            self.stop_worker("重新下载，先释放上一次的串口；板上需先按 RESET")
            return
        self.begin_download(device, image_path.name, data)

    def begin_download(self, device: str, image_name: str, data: bytes) -> None:
        stop_event = threading.Event()
        self.stop_event = stop_event
        self.session_seq += 1
        session_id = self.session_seq
        self.rx_decoder.reset()

        self.progress["value"] = 0
        self.append_log(
            f"\n--- 打开 {device}，下载 {image_name}（{len(data)} 字节）---\n"
        )
        self.status_var.set("正在打开串口…")
        self.set_controls_active(True)
        self.worker = threading.Thread(
            target=self.transfer_worker,
            args=(device, data, stop_event, session_id),
            daemon=True,
            name="uart-transfer",
        )
        self.worker.start()

    def transfer_worker(self, device: str, data: bytes,
                        stop_event: threading.Event, session_id: int) -> None:
        fd = -1
        exclusive = False

        def post(kind: str, *values) -> None:
            # Bound memory if the UI is temporarily occupied by a file dialog.
            # Cancellation must also release a producer waiting on a full queue.
            while True:
                try:
                    self.messages.put((session_id, kind, *values), timeout=IO_POLL_SECONDS)
                    return
                except queue.Full:
                    if stop_event.is_set():
                        return

        try:
            if stop_event.is_set():
                raise InterruptedError("用户取消")
            holders = find_port_holders(device)
            if holders:
                raise OSError(errno.EBUSY, "设备正被其他程序占用")
            fd = os.open(device, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
            if not stat.S_ISCHR(os.fstat(fd).st_mode) or not os.isatty(fd):
                raise OSError(errno.ENOTTY, "所选路径不是串口设备")
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.ioctl(fd, termios.TIOCEXCL)
            exclusive = True
            configure_serial_115200_8n1(fd)
            termios.tcflush(fd, termios.TCIFLUSH)
            post("status", "正在以 115200 baud 下载…")
            transmit_image(fd, data, stop_event,
                           lambda sent, total: post("progress", sent, total))
            post("uploaded", len(data))

            # Keep the descriptor open so CPU UART output appears in this GUI
            # immediately after the user presses the physical START button.
            received_batch = bytearray()
            flush_at = 0.0
            while not stop_event.is_set():
                timeout = max(0.0, flush_at - time.monotonic()) if received_batch else IO_POLL_SECONDS
                readable, _, _ = select.select([fd], [], [], timeout)
                if readable:
                    try:
                        received = os.read(fd, RX_BATCH_BYTES)
                    except BlockingIOError:
                        received = None
                    if received == b"":
                        raise OSError(errno.ENODEV, "串口已断开")
                    if received:
                        if not received_batch:
                            flush_at = time.monotonic() + RX_BATCH_SECONDS
                        received_batch.extend(received)
                if received_batch and (len(received_batch) >= RX_BATCH_BYTES or
                                       time.monotonic() >= flush_at):
                    post("rx", bytes(received_batch))
                    received_batch.clear()

        except InterruptedError as exc:
            post("status", str(exc))
            post("log", "\n[已断开]\n")
        except PermissionError:
            post("error",
                "没有串口访问权限",
                f"无法打开 {device}。请检查设备权限，或将当前用户加入 dialout 组。")
        except (OSError, termios.error) as exc:
            detail = getattr(exc, "strerror", None) or str(exc)
            error_number = getattr(exc, "errno", None)
            if error_number in (errno.EBUSY, errno.EAGAIN):
                holders = find_port_holders(device)
                detail = "设备正被占用，请关闭占用程序后重试"
                if holders:
                    detail += "：" + ", ".join(
                        f"pid={pid} {comm}" for pid, comm in holders)
            post("error", "串口操作失败", f"{device}: {detail}")
        finally:
            if fd >= 0:
                try:
                    if stop_event.is_set():
                        termios.tcflush(fd, termios.TCOFLUSH)
                except (OSError, termios.error):
                    pass
                try:
                    if exclusive:
                        fcntl.ioctl(fd, termios.TIOCNXCL)
                except OSError:
                    pass
                try:
                    os.close(fd)
                except OSError:
                    pass
            post("done")

    def disconnect(self) -> None:
        if self.active:
            self.pending_download = None
            self.stop_worker("用户断开")

    def poll_messages(self) -> None:
        if self.closed:
            return
        if self.poll_after_id is not None:
            self.root.after_cancel(self.poll_after_id)
            self.poll_after_id = None
        # Both count and time are bounded. A continuous UART stream must never
        # monopolize Tk and prevent its buttons/window manager from running.
        deadline = time.monotonic() + GUI_TIME_BUDGET
        text_parts: list[str] = []
        byte_count = 0
        try:
            for _ in range(GUI_MESSAGE_LIMIT):
                if time.monotonic() >= deadline or byte_count >= GUI_BYTE_LIMIT:
                    break
                message = self.messages.get_nowait()
                session_id, kind, *values = message
                if session_id != self.session_seq:
                    continue
                if self.stopping and kind in ("status", "progress", "uploaded", "rx"):
                    continue
                if kind == "status":
                    self.status_var.set(values[0])
                elif kind == "progress":
                    sent, total = values
                    self.progress["value"] = sent * 95 / total
                    self.status_var.set(f"正在发送：{sent}/{total} 字节；请等待发送完成。")
                elif kind == "uploaded":
                    count = values[0]
                    self.progress["value"] = 100
                    self.status_var.set("下载完成：现在按一下板上的 START。")
                    text_parts.append(
                        f"[下载完成：{count} 字节；正在监听，请按 START]\n"
                    )
                elif kind == "rx":
                    byte_count += len(values[0])
                    text_parts.append(self.rx_decoder.decode(values[0]))
                elif kind == "log":
                    text_parts.append(values[0])
                elif kind == "error":
                    self.status_var.set(values[0])
                    text_parts.append(f"[错误] {values[1]}\n")
                elif kind == "done":
                    self.schedule_worker_check()
        except queue.Empty:
            pass

        if text_parts:
            self.append_log("".join(text_parts))
        if not self.closed:
            self.poll_after_id = self.root.after(GUI_POLL_MS, self.poll_messages)

    def close_window(self) -> None:
        if self.closing:
            return
        self.closing = True
        self.pending_download = None
        self.stop_worker()


def main() -> None:
    # A stalled GUI needs evidence from that actual run. An independent C
    # watchdog can dump all Python threads even when Tk stops servicing events.
    diagnostics = None
    try:
        stamp = datetime.now(ZoneInfo("Asia/Shanghai")).strftime("%Y%m%d_%H%M%S")
        output = Path(__file__).resolve().parent / "outputs"
        output.mkdir(exist_ok=True)
        path = output / f"uart_loader_{os.getpid()}_{stamp}.log"
        diagnostics = path.open("w", buffering=1)
        diagnostics.write(f"UART GUI diagnostics; PID {os.getpid()}\n")
        print(f"GUI 无响应时会自动记录线程栈：{path}", flush=True)
    except OSError:
        pass  # Still run the GUI; faulthandler falls back to terminal stderr.
    faulthandler.dump_traceback_later(3, repeat=True, file=diagnostics)
    try:
        root = tk.Tk()

        def heartbeat() -> None:
            faulthandler.dump_traceback_later(3, repeat=True, file=diagnostics)
            root.after(1000, heartbeat)

        UartLoaderGui(root)
        heartbeat()
        root.mainloop()
    finally:
        faulthandler.cancel_dump_traceback_later()
        if diagnostics is not None:
            diagnostics.close()


if __name__ == "__main__":
    main()
