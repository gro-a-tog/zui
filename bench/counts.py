#!/usr/bin/env python3
"""usage: counts.py [--video] [--worst N] <commit>...

Counts every scene of the benchmark in each commit, as `zig build
bench-check` counts the tree, against the baseline that the commit holds. It
prints each scene that costs more than the check allows, the N scenes that
come closest to that, five unless told, with the instructions that each has
left, and how many bytes of code the program holds.

With --video, the count is of the build that plays video, against its own
baseline.

It counts the binary that bench/compare.py keeps of the commit, in half a
second, and has compare.py build one that is not kept. The exit code is 1 when
a scene of any commit costs more than the check allows.
"""

import argparse
import subprocess
import sys
import tempfile

import compare
import steady

# What the check allows over a baseline, as `zui-bench check` has it.
ALLOWED = 0.001


def rows(text):
    """The name, the baseline and the count of each scene in the table that
    `zui-bench check` prints."""
    for line in text.splitlines():
        match = steady.ROW.match(line.rstrip())
        if match and match["now"].isdigit() and match["baseline"].isdigit():
            yield match["name"], int(match["baseline"]), int(match["now"])


def code_of(binary):
    """The bytes of the program's code."""
    lines = subprocess.run(["size", "-A", "-d", binary], check=True, capture_output=True, text=True).stdout.splitlines()
    return next(int(line.split()[1]) for line in lines if line.startswith(".text "))


def main():
    parser = argparse.ArgumentParser(usage=__doc__.split("\n\n")[0].removeprefix("usage: "))
    parser.add_argument("--video", action="store_true")
    parser.add_argument("--worst", type=int, default=5)
    parser.add_argument("commits", nargs="+")
    options = parser.parse_args()
    baseline = "bench/baseline-video.zon" if options.video else "bench/baseline.zon"
    is_over = False
    for commit in options.commits:
        side, binary = compare.build(commit, video=options.video)
        with tempfile.NamedTemporaryFile("w", suffix=".zon") as file:
            file.write(compare.git("show", f"{commit}:{baseline}"))
            file.flush()
            check = subprocess.run([binary, "check", file.name], capture_output=True, text=True)
        scenes = sorted(rows(check.stdout), key=lambda row: row[1] / row[2])
        if not scenes or check.returncode not in (0, 1):
            raise SystemExit(f"counts.py: zui-bench of {side} counted nothing:\n{check.stdout}{check.stderr}")
        over = [name for name, before, now in scenes if now > before * (1 + ALLOWED)]
        if bool(over) != (check.returncode == 1):
            raise SystemExit(f"counts.py: zui-bench of {side} exited {check.returncode}, which its table does not say:\n{check.stdout}{check.stderr}")
        is_over = is_over or bool(over)
        print(f"{side}: {len(over) or 'no'} scenes over the limit, {code_of(binary):,} bytes of code")
        for name, before, now in scenes[: max(options.worst, len(over))]:
            left = int(before * (1 + ALLOWED)) - now
            print(f"  {name:28} {before:>11,} {now:>11,} {now / before - 1:+.4%}  {f'{left:,} left' if left >= 0 else f'{-left:,} OVER'}")
    sys.exit(is_over)


if __name__ == "__main__":
    main()
