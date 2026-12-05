import csv
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

from tools.elastech_capture import FrameDecoder


SCRIPT = Path(__file__).resolve().parents[1] / "elastech_capture.py"


class FrameDecoderTest(unittest.TestCase):
    def test_split_frames_noise_and_variable_rate_field(self):
        decoder = FrameDecoder()
        self.assertEqual(list(decoder.feed(bytes.fromhex("00 FA 20"))), [])
        received = list(decoder.feed(bytes.fromhex("EE 0A AA FA FA AA 14 AA")))
        self.assertEqual(
            received,
            [bytes.fromhex("FA 20 EE 0A AA"), bytes.fromhex("FA FA AA 14 AA")],
        )
        self.assertEqual(decoder.discarded_bytes, 1)

    def test_recovers_after_invalid_footer_and_keeps_partial_frame(self):
        decoder = FrameDecoder()
        received = list(decoder.feed(bytes.fromhex("FA 11 22 33 00 FA 20 EE 0A AA FA 11")))
        self.assertEqual(received, [bytes.fromhex("FA 20 EE 0A AA")])
        self.assertEqual(decoder.discarded_bytes, 5)
        self.assertEqual(decoder.pending, bytes.fromhex("FA 11"))


class CaptureTest(unittest.TestCase):
    def test_replay_exports_frame_without_receive_timestamps(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "raw.bin"
            output = Path(temp) / "samples.csv"
            source.write_bytes(bytes.fromhex("FA 20 EE 0A AA"))
            subprocess.run(
                [sys.executable, str(SCRIPT), "--input", str(source), "--output", str(output)],
                check=True,
                capture_output=True,
                timeout=5,
            )
            with output.open(newline="") as stream:
                self.assertEqual(list(csv.DictReader(stream)), [{
                    "frame_index": "0",
                    "read_index": "0",
                    "received_monotonic_ns": "",
                    "received_utc_ns": "",
                    "stretch_raw": "8430",
                    "rate_field_raw": "10",
                    "frame_hex": "fa20ee0aaa",
                }])

    @unittest.skipUnless(os.name == "posix", "Serial capture uses a POSIX TTY")
    def test_live_capture_with_pseudo_terminal(self):
        import pty

        master, slave = pty.openpty()
        try:
            with tempfile.TemporaryDirectory() as temp:
                output = Path(temp) / "samples.csv"
                raw = Path(temp) / "raw.bin"
                with subprocess.Popen(
                    [sys.executable, str(SCRIPT), "--port", os.ttyname(slave),
                     "--seconds", "0.4", "--output", str(output), "--raw-output", str(raw)],
                    stderr=subprocess.PIPE,
                    text=True,
                ) as capture:
                    deadline = time.monotonic() + 3
                    while not raw.exists() and capture.poll() is None and time.monotonic() < deadline:
                        time.sleep(0.01)
                    payload = bytes.fromhex("00 FA 20 EE 0A AA FA 01 02 12 AA")
                    os.write(master, payload)
                    _, stderr = capture.communicate(timeout=5)
                    self.assertEqual(capture.returncode, 0, stderr)
                self.assertEqual(raw.read_bytes(), payload)
                with output.open(newline="") as stream:
                    rows = list(csv.DictReader(stream))
                self.assertEqual([int(row["stretch_raw"]) for row in rows], [8430, 258])
                self.assertTrue(all(int(row["received_monotonic_ns"]) > 0 for row in rows))
                self.assertTrue(all(int(row["received_utc_ns"]) > 0 for row in rows))
        finally:
            os.close(slave)
            os.close(master)
