#!/usr/bin/env python3
"""usage: compare.py [--top N] [--patch FILE] [--video] <commit-a> <commit-b> <scene>...

Says by function what a change costs a frame of the benchmark between two
commits. It builds zui-bench of each commit into a directory of its own,
runs each scene under callgrind, and prints the instructions per frame of
each function on each side, its own and with what it calls, sorted by how
much its own count changed.

With --patch, the second side is commit-b with FILE applied, as a probe's
patch applies to the commit it was made on, so that a commit can be set
against itself with a change on top that no commit holds.

A scene is named as bench-check names it, such as "sheet hover", "grid
small one-cell styled", "paragraph cold", "gradients radius", "boxes
resize", "pictures advance", "seek glide 6", "blocks resize", "damage rows"
or "messages hover", and "table" for both kinds of the table's frames together. Quote a name of more
than one word.

The count per frame is the difference between two runs of the same scene
that differ only in their number of frames, divided by that number, so the
start-up of the program and the warm-up drop out of it. Both runs sort
their samples, which adds about a hundred instructions per frame to a
sorting function on each side alike.

LLVM inlines one function into another as it sees fit, and a change of
that decision is a common cause of a cost.
A function that was inlined on one side and called on the other shows as
one that appears, with its caller's own count falling by about as much.

With --video, both sides are the build that plays video.

A binary is built once for every checkout of the repository. The newest KEPT
stay in the directory zui-bench of the common git directory, each by the
files and the compiler it was built from. BUILDS builds run at a time over
all checkouts, once there is memory for one.

Everything else goes under .verify/compare/ in the repository: the callgrind
files of each binary under counts/ and the binary's name, the log of a build
under the commit's short hash, and each comparison's report under
<a>-<b>/<scene>.txt.
"""

import argparse
import concurrent.futures
import fcntl
import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, ".verify", "compare")

# What of a commit the build of the benchmark does not read, by the start of
# its path. Every hidden file is among it.
UNREAD = (".", "docs/", "examples/", "lint/", "tests/", "AGENTS.md", "CLAUDE.md", "README.md", "bench/baseline", "bench/compare.py", "bench/counts.py", "bench/latency.py", "bench/steady.py")
# The files that hold tests and what tests share, by the end of the path. The
# benchmark is built without them.
TESTS = re.compile(r"(^|[/_])(test|examples)\.zig$")
# How many binaries are kept.
KEPT = 20
# How many release builds of the benchmark run at once over all checkouts,
# and the gigabytes of memory that must be free for one to start.
BUILDS = 2
GIGABYTES = 12
# The gigabytes that a compiler grows to, by a word of its command line.
GROWS = {"-Ofast": 7, "test": 3.5}

# For each kind of scene: the frames of the shorter run and the warm-up of
# both. The longer run measures twice as many frames. The counts keep a run
# under callgrind to a minute or so.
FRAMES = {
    "grid small": (100, 30),
    "grid large": (20, 10),
    "table": (300, 30),
    "paragraph": (20, 5),
    "sheet apply": (4, 2),
    "sheet class": (50, 10),
    "sheet hover": (1000, 30),
    "gradients": (100, 30),
    "boxes": (50, 10),
    "pictures": (100, 30),
    "seek": (100, 30),
    "blocks": (50, 10),
    "damage": (100, 30),
    "messages": (300, 30),
    "variables": (50, 10),
    "sizes": (50, 10),
    "hovers": (50, 10),
    "planes": (50, 10),
    "light": (100, 30),
}

# Parts of a function's name that differ from one build to the next: the
# numbers Zig gives anonymous functions and types, and the depth of a
# recursion that callgrind adds.
VOLATILE = re.compile(r"__(?:func|anon|struct|enum|union|opaque)_\d+|'\d+$")
LINE = re.compile(r"^\s*([\d,]+)\s+(?:\(\s*[\d.]+%\)\s+)?(.+?)\s*$")


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def program(sha, compiler, video, mark=""):
    """Where the binary of the commit `sha` is kept. `mark` tells apart one
    built with a patch on top."""
    lines = git("ls-tree", "-r", "--full-tree", sha).split("\n")
    paths = {line: line.split("\t", 1)[1] for line in lines}
    read = "\n".join(line for line, path in paths.items() if not path.startswith(UNREAD) and not TESTS.search(path))
    files = hashlib.sha1(read.encode()).hexdigest()
    directory = pathlib.Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")) / "zui-bench"
    return directory / f"{files}.{compiler}{'-video' if video else ''}{mark}"


def keep(built, binary):
    """Keeps a built binary, and drops the oldest past KEPT."""
    binary.parent.mkdir(parents=True, exist_ok=True)
    part = binary.with_name(f".{binary.name}.{os.getpid()}")
    shutil.copy(built, part)
    part.replace(binary)
    kept = [file for file in binary.parent.iterdir() if not file.name.startswith(".")]
    try:
        for old in sorted(kept, key=lambda file: file.stat().st_mtime)[:-KEPT]:
            old.unlink()
    except FileNotFoundError:
        pass  # Another keeper drops the same ones.


def available():
    """The gigabytes of memory that a program can take. ZUI_MEMINFO names
    another /proc/meminfo, for a test."""
    with open(os.environ.get("ZUI_MEMINFO", "/proc/meminfo")) as file:
        line = next(line for line in file if line.startswith("MemAvailable:"))
    return int(line.split()[1]) / 1048576


def unpromised():
    """The gigabytes that are available without those that the compilers now
    at work have not taken yet."""
    free = available()
    for process in pathlib.Path("/proc").glob("[0-9]*"):
        try:
            words = (process / "cmdline").read_bytes().decode(errors="replace").split("\0")
            held = int((process / "statm").read_text().split()[1]) * os.sysconf("SC_PAGE_SIZE") / 1073741824
        except (OSError, IndexError):
            continue  # It ended, or is another user's.
        if words[0].endswith("/zig"):
            free -= max(0, max((size for word, size in GROWS.items() if word in words), default=0) - held)
    return free


def hold(path):
    """The lock file of `path`, held until it is closed, or None when
    another holds it."""
    file = open(path, "w")
    try:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        file.close()
        return None
    return file


def claim(binary, is_first=False):
    """The locks under which one builds `binary`: its own, so that nobody
    builds it twice, and one of the BUILDS places. None while another builds
    it, no place is free or memory is short, or while a caller that
    `is_first` asks again and again for a place of its own."""
    binary.parent.mkdir(parents=True, exist_ok=True)
    lock = hold(binary.with_name(f".lock-{binary.name}"))
    if lock is None:
        return None
    line = binary.with_name(".first")
    if is_first:
        line.touch()
    if (is_first or not is_recent(line)) and unpromised() >= GIGABYTES:
        for i in range(BUILDS):
            if place := hold(binary.with_name(f".place-{i}")):
                if is_first:
                    line.unlink(missing_ok=True)
                return lock, place
    lock.close()
    return None


def is_recent(path):
    """Whether the file was touched in the last five seconds."""
    try:
        return time.time() - path.stat().st_mtime < 5
    except FileNotFoundError:
        return False


def build(commit, patch=None, video=False):
    """Builds zui-bench of `commit`, with `patch` applied when it names
    one, unless it is kept, and returns the name of that side and its
    binary's path."""
    sha = git("rev-parse", "--verify", f"{commit}^{{commit}}")
    short = sha[:12] + ("-video" if video else "")
    mark = ""
    if patch:
        with open(patch, "rb") as file:
            mark = "+" + hashlib.sha256(file.read()).hexdigest()[:8]
    short += mark
    compiler = subprocess.run(["zig", "version"], check=True, capture_output=True, text=True).stdout.strip()
    binary = program(sha, compiler, video, mark)
    told = False
    while not binary.exists():
        if locks := claim(binary):
            try:
                keep(make(sha, short, patch, video), binary)
            finally:
                for lock in locks:
                    lock.close()
            shutil.rmtree(os.path.join(OUT, short, "out"))
            break
        if not told:
            print(f"compare.py: waiting for {short}, which another builds, or for {GIGABYTES} GB of memory and one of {BUILDS} places", file=sys.stderr)
            told = True
        time.sleep(2)
    # The newest are the ones that stay.
    os.utime(binary)
    return short, str(binary)


def make(sha, short, patch, video):
    """Builds zui-bench of the commit `sha` in a tree of its own, and
    returns its path."""
    home = os.path.join(OUT, short)
    tree = os.path.join(home, "tree")
    shutil.rmtree(tree, ignore_errors=True)
    os.makedirs(tree)
    archive = subprocess.Popen(["git", "archive", sha], cwd=ROOT, stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", tree], stdin=archive.stdout, check=True)
    if archive.wait() != 0:
        raise SystemExit(f"compare.py: git archive {sha} failed")
    # What the checkout has fetched is not fetched again, and a package that
    # only this machine has is found. The files are links and the directory
    # is not, since a build leaves the package it runs in by "../..".
    packages = os.path.join(ROOT, "zig-pkg")
    os.makedirs(packages, exist_ok=True)
    shutil.copytree(packages, os.path.join(tree, "zig-pkg"), symlinks=True, copy_function=os.link)
    # The tree lies inside the checkout, and git apply run inside a
    # repository skips, without a word, each path outside the directory it
    # runs in. With the repository out of its reach it patches the tree.
    outside = dict(os.environ, GIT_CEILING_DIRECTORIES=home)
    if patch and subprocess.run(["git", "apply", patch], cwd=tree, env=outside).returncode != 0:
        raise SystemExit(f"compare.py: {patch} does not apply to {sha}")
    print(f"compare.py: building zui-bench of {short}", file=sys.stderr)
    with open(os.path.join(home, "build.log"), "w") as log:
        command = ["zig", "build", "bench", *(["-Dvideo"] if video else []), "--prefix", os.path.join(home, "out")]
        built = subprocess.run(command, cwd=tree, stdout=log, stderr=subprocess.STDOUT)
    if built.returncode != 0:
        raise SystemExit(f"compare.py: the build of {short} failed; see {home}/build.log")
    shutil.rmtree(tree)
    return os.path.join(home, "out", "bin", "zui-bench")


def arguments(scene, frames, warmup):
    """The arguments of zui-bench that run `scene` for `frames` frames."""
    words = scene.split()
    kind = words[0]
    if kind == "grid" and len(words) == 4:
        return [words[1], words[2], str(frames), str(warmup), words[3]]
    if kind == "table" and len(words) == 1:
        return ["table", str(frames), str(warmup)]
    if kind in ("paragraph", "sheet", "damage", "variables", "sizes", "hovers", "planes") and len(words) == 2:
        return [kind, words[1], str(frames), str(warmup)]
    if kind == "gradients" and len(words) <= 2:
        return ["gradients", str(frames), str(warmup)]
    if kind == "boxes" and len(words) <= 2:
        return ["boxes", str(frames), str(warmup)]
    if kind == "pictures" and len(words) <= 2:
        return ["pictures", str(frames), str(warmup)]
    if kind == "seek" and len(words) == 3:
        return ["seek", words[1], words[2], str(frames), str(warmup)]
    if kind == "blocks" and len(words) <= 2:
        return ["blocks", str(frames), str(warmup)]
    if kind == "messages" and len(words) <= 2:
        return ["messages", str(frames), str(warmup)]
    if kind == "light" and len(words) <= 2:
        return ["light", str(frames), str(warmup)]
    raise SystemExit(f"compare.py: no scene is named {scene!r}")


def frames_of(scene):
    words = scene.split()
    for key in (" ".join(words[:2]), words[0]):
        if key in FRAMES:
            return FRAMES[key]
    raise SystemExit(f"compare.py: no scene is named {scene!r}")


def profile(binary, short, scene, frames, warmup):
    """Runs one scene under callgrind and returns its callgrind file."""
    slug = scene.replace(" ", "-")
    # A binary's name says the files and the compiler it was built from.
    home = os.path.join(OUT, "counts", os.path.basename(binary))
    os.makedirs(home, exist_ok=True)
    out = os.path.join(home, f"{slug}-{frames}.callgrind")
    if os.path.exists(out):
        return out
    log = os.path.join(home, f"{slug}-{frames}.log")
    with open(log, "w") as file:
        ran = subprocess.run(
            ["valgrind", "--tool=callgrind", f"--callgrind-out-file={out}.part", binary, *arguments(scene, frames, warmup)],
            stdout=file,
            stderr=subprocess.STDOUT,
        )
    if ran.returncode != 0:
        raise SystemExit(f"compare.py: {scene!r} failed under callgrind on {short}; see {log}")
    os.rename(f"{out}.part", out)
    return out


def costs(callgrind_file, inclusive):
    """The instructions of each function in a callgrind file, its own or
    inclusive, by its name with what differs between builds taken out."""
    text = subprocess.run(
        ["callgrind_annotate", "--threshold=100", "--auto=no", f"--inclusive={'yes' if inclusive else 'no'}", callgrind_file],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    found = {}
    total = 0
    in_functions = False
    for line in text.splitlines():
        if "file:function" in line:
            in_functions = True
            continue
        match = LINE.match(line)
        if not match:
            continue
        count = int(match[1].replace(",", ""))
        where = match[2]
        if where.endswith("PROGRAM TOTALS"):
            total = count
            continue
        if not in_functions:
            continue
        where = re.sub(r"\s+\[[^\]]*\]$", "", where)
        name = where.split(":", 1)[1] if ":" in where else where
        name = VOLATILE.sub("", name)
        # A function inlined code from another file, or recursed: its
        # entries add up under one name. Inclusive counts of a recursion
        # would count the inner calls twice, so take the largest.
        if inclusive:
            found[name] = max(found.get(name, 0), count)
        else:
            found[name] = found.get(name, 0) + count
    return total, found


def per_frame(short_file, long_file, frames, inclusive):
    """Instructions per frame of each function: the long run less the
    short, over the frames between them."""
    short_total, short = costs(short_file, inclusive)
    long_total, long = costs(long_file, inclusive)
    names = set(short) | set(long)
    each = {name: (long.get(name, 0) - short.get(name, 0)) / frames for name in names}
    return (long_total - short_total) / frames, each


def report(scene, side_a, side_b, files, frames, top):
    total_a, self_a = per_frame(files[side_a][0], files[side_a][1], frames, False)
    total_b, self_b = per_frame(files[side_b][0], files[side_b][1], frames, False)
    _, incl_a = per_frame(files[side_a][0], files[side_a][1], frames, True)
    _, incl_b = per_frame(files[side_b][0], files[side_b][1], frames, True)
    names = set(self_a) | set(self_b)
    rows = []
    for name in names:
        a, b = self_a.get(name, 0.0), self_b.get(name, 0.0)
        if abs(a) < 0.5 and abs(b) < 0.5:
            continue
        rows.append((b - a, a, b, incl_a.get(name, 0.0), incl_b.get(name, 0.0), name))
    rows.sort(key=lambda row: (-abs(row[0]), row[5]))
    change = 100.0 * (total_b - total_a) / total_a if total_a else 0.0
    lines = [
        f"{scene}: instructions per frame, {side_a} then {side_b}, from runs of {frames} and {2 * frames} frames",
        f"whole frame: {total_a:,.0f} then {total_b:,.0f}, {total_b - total_a:+,.0f} ({change:+.2f}%)",
        "",
        f"{'change':>10} {'own a':>10} {'own b':>10} {'with calls a':>13} {'with calls b':>13}  function",
    ]
    for delta, a, b, ia, ib, name in rows[:top]:
        lines.append(f"{delta:>+10,.0f} {a:>10,.0f} {b:>10,.0f} {ia:>13,.0f} {ib:>13,.0f}  {name}")
    if len(rows) > top:
        rest = sum(row[0] for row in rows[top:])
        lines.append(f"{rest:>+10,.0f} in {len(rows) - top} more functions")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(usage=__doc__.split("\n\n")[0].removeprefix("usage: "))
    parser.add_argument("--top", type=int, default=25)
    parser.add_argument("--patch", type=os.path.abspath)
    parser.add_argument("--video", action="store_true")
    parser.add_argument("commit_a")
    parser.add_argument("commit_b")
    parser.add_argument("scenes", nargs="+")
    options = parser.parse_args()
    for tool in ("valgrind", "callgrind_annotate", "zig"):
        if not shutil.which(tool):
            raise SystemExit(f"compare.py: {tool} is not on PATH")
    for scene in options.scenes:
        arguments(scene, 1, 0)
    os.chdir(ROOT)
    os.makedirs(OUT, exist_ok=True)

    with concurrent.futures.ThreadPoolExecutor() as pool:
        built = list(pool.map(build, (options.commit_a, options.commit_b), (None, options.patch), (options.video,) * 2))
    (side_a, binary_a), (side_b, binary_b) = built
    if side_a == side_b:
        raise SystemExit("compare.py: both commits are the same")

    jobs = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count()) as pool:
        for scene in options.scenes:
            frames, warmup = frames_of(scene)
            for side, binary in ((side_a, binary_a), (side_b, binary_b)):
                for count in (frames, 2 * frames):
                    jobs[(scene, side, count)] = pool.submit(profile, binary, side, scene, count, warmup)
        results = {key: job.result() for key, job in jobs.items()}

    pair = os.path.join(OUT, f"{side_a}-{side_b}")
    os.makedirs(pair, exist_ok=True)
    for scene in options.scenes:
        frames, _ = frames_of(scene)
        files = {side: (results[(scene, side, frames)], results[(scene, side, 2 * frames)]) for side in (side_a, side_b)}
        text = report(scene, side_a, side_b, files, frames, options.top)
        with open(os.path.join(pair, scene.replace(" ", "-") + ".txt"), "w") as file:
            file.write(text)
        sys.stdout.write(text + "\n")
    print(f"compare.py: the reports are in {pair}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
