#!/usr/bin/env python3
"""Capture or replay ElasTech V2.0 USB receiver frames for bench validation."""

import argparse
import csv
import os
import select
import sys
import time
from contextlib import ExitStack, contextmanager
from pathlib import Path


class FrameDecoder:
    """Extract five-byte frames across reads and skip malformed framing."""

    def __init__(self):
        self.pending = bytearray()
        self.discarded_bytes = 0

    def feed(self, data):
        self.pending.extend(data)
        while self.pending:
            header = self.pending.find(b"\xfa")
            if header < 0:
                self.discarded_bytes += len(self.pending)
                self.pending.clear()
                return
            if header:
                self.discarded_bytes += header
                del self.pending[:header]
            if len(self.pending) < 5:
                return
            if self.pending[4] != 0xAA:
                self.discarded_bytes += 1
                del self.pending[0]
                continue
            frame = bytes(self.pending[:5])
            del self.pending[:5]
            yield frame


@contextmanager
def open_receiver(path):
    """Open a POSIX CH340 serial port at 115200 baud with raw 8N1 framing."""
    import termios
    import tty

    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        original = termios.tcgetattr(fd)
        try:
            tty.setraw(fd)
            settings = termios.tcgetattr(fd)
            settings[2] |= termios.CLOCAL | termios.CREAD
            settings[2] &= ~(
                termios.CSTOPB | getattr(termios, "CRTSCTS", 0)
            )
            settings[4] = settings[5] = termios.B115200
            termios.tcsetattr(fd, termios.TCSANOW, settings)
            yield fd
        finally:
            termios.tcsetattr(fd, termios.TCSANOW, original)
    finally:
        os.close(fd)


def receiver_reads(fd, seconds):
    """Yield serial reads with the observation time of each chunk."""
    deadline = time.monotonic() + seconds
    while (remaining := deadline - time.monotonic()) > 0:
        ready, _, _ = select.select([fd], [], [], remaining)
        if not ready:
            break
        try:
            data = os.read(fd, 4096)
        except BlockingIOError:
            continue
        if not data:
            raise OSError("Serial receiver disconnected")
        yield data, time.monotonic_ns(), time.time_ns()


def file_reads(source):
    """Replay saved bytes without assigning fictional receive timestamps."""
    while data := source.read(4096):
        yield data, None, None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--port", help="macOS /dev/cu.* or Linux /dev/ttyUSB*")
    source.add_argument("--input", type=Path, help="previously captured binary data")
    parser.add_argument("--seconds", type=float, default=20, help="serial capture duration")
    parser.add_argument("--output", type=Path, required=True, help="new CSV file")
    parser.add_argument("--raw-output", type=Path, help="new binary file (live capture)")
    args = parser.parse_args()
    if not 0 < args.seconds < float("inf"):
        parser.error("--seconds must be finite and positive")
    if args.input is not None and args.raw_output is not None:
        parser.error("--raw-output requires --port")
    if args.raw_output is not None and args.raw_output.resolve() == args.output.resolve():
        parser.error("--output and --raw-output must be different files")
    for path in (args.output, args.raw_output):
        if path is not None and path.exists():
            parser.error(f"output already exists: {path}")

    decoder = FrameDecoder()
    frames = 0
    try:
        with ExitStack() as stack:
            if args.input is not None:
                reads = file_reads(stack.enter_context(args.input.open("rb")))
            else:
                fd = stack.enter_context(open_receiver(args.port))
                reads = receiver_reads(fd, args.seconds)
            output = stack.enter_context(
                args.output.open("x", encoding="utf-8", newline="", buffering=1)
            )
            raw = stack.enter_context(args.raw_output.open("xb")) if args.raw_output else None
            writer = csv.writer(output)
            writer.writerow([
                "frame_index", "read_index", "received_monotonic_ns",
                "received_utc_ns", "stretch_raw", "rate_field_raw", "frame_hex",
            ])
            for read_index, (chunk, monotonic_ns, utc_ns) in enumerate(reads):
                if raw is not None:
                    raw.write(chunk)
                for frame in decoder.feed(chunk):
                    writer.writerow([
                        frames, read_index, monotonic_ns, utc_ns,
                        int.from_bytes(frame[1:3], "big"), frame[3], frame.hex(),
                    ])
                    frames += 1
    except KeyboardInterrupt:
        pass
    except OSError as error:
        print(f"Capture error: {error}", file=sys.stderr)
        return 1

    print(
        f"frames={frames}, discarded_bytes={decoder.discarded_bytes}, "
        f"trailing_bytes={len(decoder.pending)}",
        file=sys.stderr,
    )
    return 0 if frames else 1


if __name__ == "__main__":
    sys.exit(main())
