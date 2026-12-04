#!/usr/bin/env python3
"""UART regression tests use pseudo terminals, never the connected board."""

import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time
import tkinter as tk
from types import SimpleNamespace
import unittest

import uart_loader_gui as loader


class SerialTests(unittest.TestCase):
    def setUp(self):
        self.master, slave = os.openpty()
        self.device = os.ttyname(slave)
        os.close(slave)
        os.set_blocking(self.master, False)
        self.stop = threading.Event()
        self.owner = SimpleNamespace(messages=queue.Queue(maxsize=1024))
        self.worker = None

    def tearDown(self):
        self.stop.set()
        if self.worker is not None:
            self.worker.join(1)
        if self.master >= 0:
            os.close(self.master)

    def start_worker(self, data, session=1):
        self.stop = threading.Event()
        self.worker = threading.Thread(target=loader.UartLoaderGui.transfer_worker,
            args=(self.owner, self.device, data, self.stop, session), daemon=True)
        self.worker.start()

    def collect_until(self, predicate, timeout=3):
        events, received = [], bytearray()
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                received.extend(os.read(self.master, 32768))
            except (BlockingIOError, OSError):
                pass  # PTY master reports EIO before its slave is opened.
            try:
                while True:
                    events.append(self.owner.messages.get_nowait())
            except queue.Empty:
                pass
            if predicate(events, received):
                return events, bytes(received)
            time.sleep(0.005)
        self.fail(f"Timed out: events={events}, received={len(received)} bytes")

    def test_binary_upload_receive_and_reconnect(self):
        data = bytes(range(256)) * 30 + b"\x13\x01\x01\xfc"
        for session in (1, 2):
            self.start_worker(data, session)
            events, received = self.collect_until(
                lambda e, r: len(r) >= len(data) and any(x[1] == "uploaded" for x in e))
            self.assertEqual(received, data)
            self.assertFalse(any(x[1] == "error" for x in events))
            reply = b"[FLASH] DONE p=10 f=0 r=1\r\n"
            os.write(self.master, reply)
            events, _ = self.collect_until(lambda e, r: any(x[1] == "rx" for x in e))
            self.assertEqual(b"".join(x[2] for x in events if x[1] == "rx"), reply)
            self.assertTrue(all(x[0] == session for x in events))
            started = time.monotonic()
            self.stop.set()
            self.worker.join(0.5)
            self.assertFalse(self.worker.is_alive())
            self.assertLess(time.monotonic() - started, 0.5)

    def test_unplug_exits_instead_of_spinning(self):
        self.start_worker(b"test")
        self.collect_until(lambda e, r: any(x[1] == "uploaded" for x in e))
        os.close(self.master)
        self.master = -1
        self.worker.join(0.5)
        self.assertFalse(self.worker.is_alive())
        events = list(self.owner.messages.queue)
        self.assertTrue(any(x[1] == "error" for x in events))

    def test_occupied_port_reports_holder_without_killing_it(self):
        code = "import os,sys; fd=os.open(sys.argv[1],os.O_RDWR); print('ready',flush=True); input()"
        child = subprocess.Popen([sys.executable, "-c", code, self.device],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(child.stdout.readline().strip(), "ready")
            self.start_worker(b"test")
            self.worker.join(1)
            self.assertFalse(self.worker.is_alive())
            self.assertIsNone(child.poll())
            errors = [x for x in self.owner.messages.queue if x[1] == "error"]
            self.assertEqual(len(errors), 1)
            self.assertIn(f"pid={child.pid}", errors[0][3])
        finally:
            child.terminate()
            child.communicate(timeout=1)

    def test_cancel_when_ui_queue_is_full(self):
        self.owner.messages = queue.Queue(maxsize=1)
        self.owner.messages.put((0, "old"))
        self.start_worker(b"test")
        time.sleep(0.1)
        self.stop.set()
        self.worker.join(0.5)
        self.assertFalse(self.worker.is_alive())


class GuiTests(unittest.TestCase):
    def setUp(self):
        try:
            self.root = tk.Tk()
        except tk.TclError as exc:
            self.skipTest(f"Tk display unavailable: {exc}")
        self.root.withdraw()
        self.gui = loader.UartLoaderGui(self.root)

    def tearDown(self):
        if hasattr(self, "gui"):
            self.gui.close_window()
            end = time.monotonic() + 1
            while not self.gui.closed and time.monotonic() < end:
                self.root.update()
                time.sleep(0.005)
            self.assertTrue(self.gui.closed)

    def pump_until(self, predicate, timeout=1):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            self.root.update()
            if predicate():
                return
            time.sleep(0.005)
        self.fail("GUI did not service its timer")

    def test_receive_flood_keeps_window_responsive(self):
        # A large pending stream used to keep poll_messages inside an unbounded
        # loop. Tk timers (and thus button/close events) must still run promptly.
        self.gui.messages = queue.Queue()
        for _ in range(30000):
            self.gui.messages.put((0, "rx", b"continuous UART output\r\n"))
        heartbeat = []
        started = time.monotonic()
        self.root.after(10, lambda: heartbeat.append(time.monotonic()))
        self.gui.poll_messages()
        self.pump_until(lambda: bool(heartbeat))
        self.assertLess(heartbeat[0] - started, 0.25)
        self.assertFalse(self.gui.messages.empty())

    def test_log_history_is_bounded(self):
        self.gui.append_log("line\n" * (loader.LOG_CHAR_LIMIT // 5 + 1000))
        self.assertLessEqual(len(self.gui.log.get("1.0", "end-1c")), loader.LOG_CHAR_LIMIT)

    def test_stopping_worker_never_waits_on_gui_thread(self):
        exited = threading.Event()
        self.gui.worker = threading.Thread(target=exited.wait, daemon=True)
        self.gui.worker.start()
        self.gui.set_controls_active(True)
        started = time.monotonic()
        self.gui.disconnect()
        self.assertLess(time.monotonic() - started, 0.1)
        self.assertTrue(self.gui.stopping)
        self.root.after(20, exited.set)
        self.pump_until(lambda: self.gui.worker is None)
        self.assertFalse(self.gui.active)

    def test_old_session_output_does_not_corrupt_new_session(self):
        self.gui.session_seq = 2
        self.gui.messages.put((1, "rx", b"OLD SESSION"))
        self.gui.messages.put((1, "done"))
        self.gui.messages.put((2, "rx", "新会话".encode()))
        self.gui.poll_messages()
        self.assertEqual(self.gui.log.get("1.0", "end-1c"), "新会话")
        self.assertFalse(self.gui.stop_poll_scheduled)

    def test_restart_waits_for_old_descriptor_without_freezing(self):
        # Hold the old session open beyond a GUI timer. The new session must
        # start only after it actually exits, without blocking Tk meanwhile.
        exited = threading.Event()
        self.gui.worker = threading.Thread(target=exited.wait, daemon=True)
        self.gui.worker.start()
        self.gui.set_controls_active(True)
        with tempfile.TemporaryDirectory() as folder:
            image = Path(folder) / "program.bin"
            image.write_bytes(b"test")
            self.gui.image_var.set(str(image))
            self.gui.device_var.set("/dev/does-not-exist")
            self.gui.start_download()
            self.assertEqual(self.gui.session_seq, 0)
            self.assertIsNotNone(self.gui.pending_download)
            self.root.after(20, exited.set)
            self.pump_until(lambda: self.gui.session_seq == 1)
            self.assertIsNone(self.gui.pending_download)
            self.pump_until(lambda: self.gui.worker is None)

    def test_flash_constants_cannot_be_sent_as_uart_firmware(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as folder:
            image = Path(folder) / "helloworld_flash_20261203_214259.bin"
            image.write_bytes(b"test")
            self.gui.image_var.set(str(image))
            self.gui.device_var.set("/dev/does-not-exist")
            with patch.object(loader.messagebox, "showerror") as error:
                self.gui.start_download()
            self.assertTrue(error.called)
            self.assertIsNone(self.gui.worker)


class ImageTests(unittest.TestCase):
    def test_default_selects_latest_uart_export_not_flash_or_legacy(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            out = root / "tools/outputs"
            out.mkdir(parents=True)
            for name in ("helloworld_20261203_211557.bin",
                         "helloworld_20261203_214259.bin",
                         "helloworld_flash_20261203_235959.bin"):
                (out / name).write_bytes(b"test")
            self.assertEqual(loader.default_firmware(root).name,
                             "helloworld_20261203_214259.bin")


if __name__ == "__main__":
    unittest.main(verbosity=2)
