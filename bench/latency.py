#!/usr/bin/env python3
"""usage: latency.py [--rounds N] [--clicks N] [--sides zui,gpui] <run-dir>

Times how long a click takes to reach the screen in zui's window of the
click scene and in gpui's, bench/zui/click.zig and bench/gpui/src/click.rs:
the small grid, styled, in which each click of the left button changes one
cell. A round opens each side in an isolated compositor of the verify-zui
skill, which starts no window on the desktop, and clicks it N times.

For each click it holds the button down, takes a picture of the output as
the reference, asks the compositor for the next frame that changes the
output (zwlr_screencopy_frame_v1.copy_with_damage), reads the awake clock,
and releases the button through inject.py's seat. Both windows answer a
click at its release. The latency is the time from that reading to the time
the compositor's `ready` event gives for the first frame whose pixels
differ from the reference, which is when it committed the frame to its
output, on the same clock. The release also crosses inject.py's socket to
its seat process before the compositor has it, so the line gives how long
that took as well.

The headless output of the compositor shows 60 frames a second, so the
latency of a click is the window's work plus up to one frame of waiting for
the output, which differs from click to click. A round gives the median of
its clicks. The summary gives the median and the range of the rounds' medians
on each side.

It builds zui's window and gpui-bench from the source as it is before the
rounds, and writes each round's clicks to <run-dir>/latency-<side>-<round>.txt
and the summary to <run-dir>/latency-summary.txt.
"""

import argparse
import importlib.util
import mmap
import os
import statistics
import struct
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPTS = os.path.join(ROOT, ".claude", "skills", "verify-zui", "scripts")
COMPOSITOR = os.path.join(SCRIPTS, "compositor.sh")
ZUI = os.path.join(ROOT, "zig-out", "bin", "bench-window-click")
GPUI = os.path.join(ROOT, "bench", "gpui", "target", "release", "gpui-bench")
RUST_BIN = os.environ.get("RUST_BIN", os.path.expanduser("~/opt/rust-1.100.0/toolchain/bin"))

# Where the clicks land, in the pixels of the session's output: the middle of
# the grid, which fills the window.
POINT = (640, 360)


def load_inject():
    """inject.py of the verify-zui skill, as a module. It writes no
    compiled copy into the skill's directory."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("inject", os.path.join(SCRIPTS, "inject.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


inject = load_inject()


def awake_ns():
    """The awake clock, CLOCK_MONOTONIC, which zui's frames and the
    compositor's `ready` events read."""
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC)


class Screencopy:
    """A client of one session that takes pictures of its output."""

    def __init__(self, socket_path):
        self.connection = inject.Connection(socket_path)
        connection = self.connection
        self.manager = connection.bind("zwlr_screencopy_manager_v1", 3)
        self.output = connection.bind("wl_output", 1)
        self.shm = connection.bind("wl_shm", 1)
        connection.round_trip()
        self.buffer = None
        self.size = None

    def frame(self, damage):
        """Takes the next picture: at once, or with `damage` the next frame
        that changes the output. Returns its bytes and the time `ready`
        gives, or None when the compositor failed it. Call `start` and then
        `finish` to read the clock in between."""
        self.start(damage)
        return self.finish()

    def start(self, damage):
        connection = self.connection
        frame = connection.new_id()
        events = {}

        def on_frame(opcode, arguments):
            events.setdefault(opcode, []).append(arguments)

        connection.handlers[frame] = on_frame
        # capture_output(frame, overlay_cursor, output): no cursor, so that
        # only the window's pixels change the picture.
        connection.request(self.manager, 0, struct.pack("=III", frame, 0, self.output))
        # The buffer's size and format come first, and buffer_done ends them.
        while 6 not in events and 3 not in events:
            connection.dispatch()
        if 3 in events:
            raise inject.ProtocolError("the compositor failed the picture")
        if self.buffer is None:
            self.make_buffer(events[0])
        # copy or copy_with_damage
        connection.request(frame, 2 if damage else 0, struct.pack("=I", self.buffer))
        self.pending = (frame, events)

    def finish(self):
        connection = self.connection
        frame, events = self.pending
        while 2 not in events and 3 not in events:
            connection.dispatch()
        connection.request(frame, 1)  # destroy
        del connection.handlers[frame]
        if 3 in events:
            return None
        hi, lo, nsec = struct.unpack("=III", events[2][0])
        return bytes(self.pixels), ((hi << 32) | lo) * 1_000_000_000 + nsec

    def make_buffer(self, offers):
        """Makes the buffer the pictures go to, in the first format of
        wl_shm the compositor offers for them. Two pictures are compared
        only with each other, so any format does."""
        format, width, height, stride = struct.unpack("=IIII", offers[0])
        size = stride * height
        fd = os.memfd_create("latency")
        os.ftruncate(fd, size)
        self.pixels = mmap.mmap(fd, size)
        connection = self.connection
        pool = connection.new_id()
        connection.request(self.shm, 0, struct.pack("=Ii", pool, size), fds=[fd])
        self.buffer = connection.new_id()
        connection.request(pool, 0, struct.pack("=IiiiiI", self.buffer, 0, width, height, stride, format))
        os.close(fd)


def build():
    print("latency.py: building zui's window and gpui-bench from the source as it is", file=sys.stderr)
    subprocess.run(["zig", "build", "bench-window-click", "-Doptimize=fast"], cwd=ROOT, check=True)
    env = dict(os.environ)
    if os.path.isdir(RUST_BIN):
        env["PATH"] = RUST_BIN + os.pathsep + env["PATH"]
    subprocess.run(
        ["cargo", "build", "--release", "--quiet", "--manifest-path", os.path.join(ROOT, "bench", "gpui", "Cargo.toml")],
        env=env,
        check=True,
    )


def command(side):
    return [ZUI] if side == "zui" else [GPUI, "click"]


def wait_for(path, text, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            with open(path, errors="replace") as file:
                if text in file.read():
                    return True
        except OSError:
            pass
        time.sleep(0.05)
    return False


def measure(state, clicks):
    """Clicks the window of the session in `state` and returns, for each
    click, the latency and the time the release took to send, both in
    nanoseconds."""
    with open(os.path.join(state, "runtime")) as file:
        runtime = file.read().strip()
    capture = Screencopy(os.path.join(runtime, "wayland-0"))
    inject.send(state, "move", [str(POINT[0]), str(POINT[1])])
    time.sleep(0.5)
    results = []
    misses = 0
    while len(results) < clicks:
        inject.send(state, "press", [str(POINT[0]), str(POINT[1])])
        time.sleep(0.15)
        reference, _ = capture.frame(damage=False)
        capture.start(damage=True)
        sent = awake_ns()
        inject.send(state, "lift", [str(POINT[0]), str(POINT[1])])
        delivered = awake_ns()
        while True:
            taken = capture.finish()
            if taken is not None and taken[0] != reference:
                break
            # A frame that changed nothing the eye sees, or a failed one.
            capture.start(damage=True)
        latency = taken[1] - sent
        if latency <= 0:
            misses += 1
            if misses > clicks:
                raise SystemExit("latency.py: the frames come before the clicks; the clocks differ")
            continue
        results.append((latency, delivered - sent))
        time.sleep(0.25)
    return results


def run_side(run_dir, side, round_number, clicks):
    state = os.path.join(run_dir, f"latency-{side}-{round_number}")
    shell = "sleep 1; exec " + " ".join(command(side))
    subprocess.run([COMPOSITOR, "start", state, "--", "sh", "-c", shell], check=True, stdout=subprocess.DEVNULL)
    try:
        if not wait_for(os.path.join(state, "cage.log"), "ready", 30):
            raise SystemExit(f"latency.py: {side}'s window did not come up; see {state}/cage.log")
        # The first frame is up. Let the window settle.
        time.sleep(1)
        results = measure(state, clicks)
    finally:
        subprocess.run([COMPOSITOR, "stop", state], check=False, stdout=subprocess.DEVNULL)
    with open(os.path.join(run_dir, f"latency-{side}-{round_number}.txt"), "w") as file:
        file.write("latency_ns send_ns\n")
        for latency, send in results:
            file.write(f"{latency} {send}\n")
    return results


def ms(ns):
    return ns / 1e6


def main():
    parser = argparse.ArgumentParser(usage=__doc__.split("\n\n")[0].removeprefix("usage: "))
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--clicks", type=int, default=20)
    parser.add_argument("--sides", default="zui,gpui")
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("run_dir")
    options = parser.parse_args()
    sides = options.sides.split(",")
    run_dir = os.path.abspath(options.run_dir)
    os.makedirs(run_dir, exist_ok=True)
    if not options.no_build:
        build()
    with open("/proc/loadavg") as file:
        load_before = file.read().split()[:3]

    medians = {side: [] for side in sides}
    sends = {side: [] for side in sides}
    for round_number in range(1, options.rounds + 1):
        # Each round takes the sides in the other order, so that a load that
        # grows or falls over the rounds falls on both alike.
        order = sides if round_number % 2 else list(reversed(sides))
        for side in order:
            results = run_side(run_dir, side, round_number, options.clicks)
            median = statistics.median(latency for latency, _ in results)
            medians[side].append(median)
            sends[side].extend(send for _, send in results)
            print(f"latency.py: round {round_number} {side}: median {ms(median):.2f} ms of {len(results)} clicks", file=sys.stderr)

    with open("/proc/loadavg") as file:
        load_after = file.read().split()[:3]
    lines = [
        f"click to the screen, the median of each round's {options.clicks} clicks, over {options.rounds} rounds",
        f"{'side':6} {'median':>10} {'min':>10} {'max':>10}  rounds (ms)",
    ]
    for side in sides:
        values = medians[side]
        lines.append(
            f"{side:6} {ms(statistics.median(values)):>8.2f}ms {ms(min(values)):>8.2f}ms {ms(max(values)):>8.2f}ms  "
            + " ".join(f"{ms(value):.2f}" for value in values)
        )
    for side in sides:
        values = sends[side]
        lines.append(f"sending a release to {side}'s session took {ms(statistics.median(values)):.3f} ms at the median, {ms(max(values)):.3f} ms at most")
    lines.append(f"load average before {' '.join(load_before)}, after {' '.join(load_after)}")
    text = "\n".join(lines) + "\n"
    with open(os.path.join(run_dir, "latency-summary.txt"), "w") as file:
        file.write(text)
    sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
