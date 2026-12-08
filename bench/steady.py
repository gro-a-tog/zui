#!/usr/bin/env python3
"""usage: steady.py <run-dir> [zui-bench]

Shows how far each scene's count of instructions per frame moves with the
environment that `zui-bench check` starts in. It runs the check six ways and
prints, for each scene of the benchmark, the fewest and the most
instructions any run counted and how far apart they are:

  pad-0, pad-100, pad-1000, pad-20000
      the environment of this script, with one more variable whose value
      is that many bytes long;
  capture
      inside capture.sh of the verify-zui skill, which gives the program a
      display and a session bus of its own;
  elsewhere
      through a link of a longer name to the binary, from another working
      directory, with an empty environment.

The binary is zig-out/bin/zui-bench unless named, and the script builds it
first when it is not named, so that it measures the source as it is. Each
run's table goes to <run-dir>/steady-<way>.out, and the summary to
<run-dir>/steady-summary.txt as well as stdout.

The check fails a scene that costs more than bench/baseline.zon allows, and
this script reads its table either way, so its exit code is that of the
script, not of the check.
"""

import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAPTURE = os.path.join(ROOT, ".claude", "skills", "verify-zui", "scripts", "capture.sh")
PADS = (0, 100, 1000, 20000)

# A row of the check's table: the scene's name, its baseline, its count now
# and the change, with columns that the name may run into.
ROW = re.compile(r"^(?P<name>\S.*?)\s+(?P<baseline>\d+|-)\s+(?P<now>\d+|-)\s+(?P<change>\S+)$")


def counts_of(text):
    """The count of each scene in the table that `zui-bench check` prints."""
    counts = {}
    for line in text.splitlines():
        match = ROW.match(line.rstrip())
        if not match or match["name"] == "scene" or match["now"] == "-":
            continue
        counts[match["name"]] = int(match["now"])
    return counts


def run(run_dir, way, argv, env, cwd=ROOT):
    result = subprocess.run(argv, env=env, cwd=cwd, capture_output=True, text=True)
    with open(os.path.join(run_dir, f"steady-{way}.out"), "w") as file:
        file.write(result.stdout)
        file.write(result.stderr)
    counts = counts_of(result.stdout)
    if not counts:
        raise SystemExit(f"steady.py: the {way} run printed no table; see {run_dir}/steady-{way}.out")
    return counts


def main():
    if len(sys.argv) not in (2, 3):
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 2
    run_dir = os.path.abspath(sys.argv[1])
    os.makedirs(run_dir, exist_ok=True)
    if len(sys.argv) == 3:
        binary = os.path.abspath(sys.argv[2])
    else:
        subprocess.run(["zig", "build", "bench"], cwd=ROOT, check=True)
        binary = os.path.join(ROOT, "zig-out", "bin", "zui-bench")
    baseline = os.path.join(ROOT, "bench", "baseline.zon")

    runs = {}
    for pad in PADS:
        env = dict(os.environ)
        if pad:
            env["ZUI_STEADY_PAD"] = "x" * pad
        runs[f"pad-{pad}"] = run(run_dir, f"pad-{pad}", [binary, "check", baseline], env)

    runs["capture"] = run(run_dir, "capture", [CAPTURE, run_dir, "steady-capture-run", "--", binary, "check", baseline], dict(os.environ))

    with tempfile.TemporaryDirectory(prefix="zui-steady-") as elsewhere:
        link = os.path.join(elsewhere, "a-much-longer-name-for-the-benchmark-program-than-it-has")
        os.symlink(binary, link)
        runs["elsewhere"] = run(run_dir, "elsewhere", [link, "check", baseline], {}, cwd=elsewhere)

    ways = list(runs)
    names = list(runs[ways[0]])
    # Relative to the checkout, so that a table kept under .audit/probes/
    # names no directory of one machine.
    lines = [f"binary: {os.path.relpath(binary, ROOT)}", ""]
    lines.append(f"{'scene':<28} {'fewest':>10} {'most':>10} {'spread':>8}  " + " ".join(f"{way:>10}" for way in ways))
    widest = 0.0
    for name in names:
        counts = [runs[way].get(name) for way in ways]
        known = [count for count in counts if count is not None]
        fewest, most = min(known), max(known)
        spread = 100.0 * (most - fewest) / fewest
        widest = max(widest, spread)
        cells = " ".join(f"{count if count is not None else '-':>10}" for count in counts)
        lines.append(f"{name:<28} {fewest:>10} {most:>10} {spread:>7.3f}%  {cells}")
    lines.append("")
    lines.append(f"The widest spread is {widest:.3f}% over {len(ways)} runs of {len(names)} scenes.")
    summary = "\n".join(lines) + "\n"
    with open(os.path.join(run_dir, "steady-summary.txt"), "w") as file:
        file.write(summary)
    sys.stdout.write(summary)
    return 0


if __name__ == "__main__":
    sys.exit(main())
