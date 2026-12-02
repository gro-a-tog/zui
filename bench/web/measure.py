#!/usr/bin/env python3
"""Measures one session of run-web.sh: the time to the first frame, and the
memory of the app's processes.

usage: measure.py first-frame <state-dir>
       measure.py memory <state-dir>
       measure.py startup <state-dir> <lib> <app>
       measure.py counters <state-dir> <file>
       measure.py idle <state-dir> <lib> <app> <file> <seconds>

first-frame prints the milliseconds from the launch to the first frame of
the scene on screen, or nothing while there is none yet. The session runs
with WAYLAND_DEBUG=1, so the compositor's log holds every request the app
sent, each with the time of day. A frame is on screen once the app attaches
a buffer to a surface and commits it. A web page reports when it built the
scene, and the frame that shows it is the first buffer attached after that,
since WebKitGTK attaches an empty window before the page has drawn. A zui
window draws its scene in its first frame. A gpui window reports when its
first frame on screen began to draw, and the first buffer attached after
that shows it.

memory prints the proportional set size and the resident set size of the
app's processes, in KiB, summed. The proportional size divides each shared
page among the processes that map it, so a library that Electron's
processes share counts once. Memory a GPU driver holds for the app is in
neither.

startup prints one JSON line with both, for the session's app. When the
app printed what its scene holds, as zui's and gpui's windows of each scene
do once their first frame is up, the line also holds the count of its
elements and of its rectangles, the rows a table declared, and whether the
colors match the scene, and a scene in the wrong colors fails the run. The
notes app prints, on every side, the rows its list shows, the note it
shows, its title and the length of its first paragraph, the edits it made,
and whether what it shows matches its state, and an app that shows what
its state does not say fails the run.

counters saves to <file> the CPU time and the context switches of every
thread of the app's processes, and idle prints one JSON line with what each
grew by since then, over <seconds> in which nothing changed. A voluntary
switch is a thread going to sleep, so the voluntary switches count the
wakeups. The CPU time is from each thread's schedstat, in nanoseconds. A
thread that ended in between takes its counts with it, and a thread that
began counts whole.
"""
import datetime
import json
import os
import re
import sys

# libwayland's debug lines start with the time of day: [06:08:11.681755].
ATTACH = re.compile(r"^\[(\d\d):(\d\d):(\d\d)\.(\d{6})\].*-> wl_surface#\d+\.attach\(wl_buffer#")


def fail(message):
    print(f"measure.py: {message}", file=sys.stderr)
    sys.exit(1)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as file:
        return file.read()


def scene_ms(state):
    """The wall clock in milliseconds when the page built its scene, or None."""
    path = os.path.join(state, "out.jsonl")
    if not os.path.exists(path):
        return None
    for line in read(path).splitlines():
        if line.startswith("{"):
            return json.loads(line).get("first_frame_epoch_ms")
    return None


def checked(state):
    """What the app's first line says its scene holds, or nothing when it
    says nothing of that. A web page's startup line says nothing of it."""
    path = os.path.join(state, "out.jsonl")
    if not os.path.exists(path):
        return {}
    for line in read(path).splitlines():
        if line.startswith("{"):
            report = json.loads(line)
            keys = ("elements", "rows_declared", "quads", "colors_match", "rows", "shown", "title", "paragraph_bytes", "edits", "output_matches")
            return {key: report[key] for key in keys if key in report}
    return {}


def first_frame(state):
    launch_ns = int(read(os.path.join(state, "launch_ns")).strip())
    launch = datetime.datetime.fromtimestamp(launch_ns / 1e9, datetime.timezone.utc)
    after_ms = scene_ms(state)
    # libwayland prints the local time of day, which is also UTC on many
    # machines. Each attach is placed on the day of the launch in both, and
    # the one that falls within a minute after the launch is the right one.
    zones = {launch.astimezone().utcoffset(), datetime.timedelta(0)}
    for line in read(os.path.join(state, "cage.log")).splitlines():
        match = ATTACH.match(line)
        if not match:
            continue
        hour, minute, second, micro = (int(part) for part in match.groups())
        for offset in zones:
            local = launch + offset
            seen = local.replace(hour=hour, minute=minute, second=second, microsecond=micro) - offset
            ms = (seen - launch).total_seconds() * 1000
            if 0 <= ms < 60000:
                break
        else:
            continue
        if after_ms is not None and launch_ns / 1e6 + ms < after_ms:
            continue
        return ms
    return None


def descendants(pid):
    children = {}
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            stat = read(f"/proc/{entry}/stat")
        except OSError:
            continue
        # The command name is in parentheses and may hold spaces.
        parent = int(stat[stat.rindex(")") + 2 :].split()[1])
        children.setdefault(parent, []).append(int(entry))
    found = []
    stack = list(children.get(pid, []))
    while stack:
        child = stack.pop()
        found.append(child)
        stack.extend(children.get(child, []))
    return found


def memory(state):
    # cage's child is session.sh, and the app is everything below it.
    processes = app_processes(state)
    pss = rss = 0
    for pid in processes:
        try:
            rollup = read(f"/proc/{pid}/smaps_rollup")
        except OSError:
            continue
        pss += int(re.search(r"^Pss:\s+(\d+) kB", rollup, re.M).group(1))
        rss += int(re.search(r"^Rss:\s+(\d+) kB", rollup, re.M).group(1))
    return {"processes": len(processes), "pss_kib": pss, "rss_kib": rss}


def app_processes(state):
    cage = int(read(os.path.join(state, "cage.pid")).strip())
    sessions = descendants(cage)
    if not sessions:
        fail(f"the compositor of {state} runs no app")
    return descendants(min(sessions))


def counters(state):
    """{"pid/tid": [cpu_ns, voluntary, nonvoluntary]} for every thread of the app."""
    found = {}
    for pid in app_processes(state):
        try:
            tids = os.listdir(f"/proc/{pid}/task")
        except OSError:
            continue
        for tid in tids:
            try:
                cpu = int(read(f"/proc/{pid}/task/{tid}/schedstat").split()[0])
                status = read(f"/proc/{pid}/task/{tid}/status")
            except OSError:
                continue
            voluntary = int(re.search(r"^voluntary_ctxt_switches:\s+(\d+)", status, re.M).group(1))
            nonvoluntary = int(re.search(r"^nonvoluntary_ctxt_switches:\s+(\d+)", status, re.M).group(1))
            found[f"{pid}/{tid}"] = [cpu, voluntary, nonvoluntary]
    return found


def idle(state, before, seconds):
    after = counters(state)
    grown = [0, 0, 0]
    for key, now in after.items():
        then = before.get(key, [0, 0, 0])
        for i in range(3):
            grown[i] += now[i] - then[i]
    return {
        "seconds": seconds,
        "cpu_ms": round(grown[0] / 1e6, 2),
        "wakeups": grown[1],
        "preemptions": grown[2],
        "threads": len(after),
    }


def main():
    if len(sys.argv) < 3:
        fail("usage: measure.py first-frame|memory|startup <state-dir> [lib app]")
    command, state = sys.argv[1], sys.argv[2]
    if command == "first-frame":
        ms = first_frame(state)
        if ms is not None:
            print(f"{ms:.1f}")
    elif command == "memory":
        print(json.dumps(memory(state)))
    elif command == "startup" and len(sys.argv) == 5:
        ms = first_frame(state)
        if ms is None:
            fail(f"no frame of the scene in {state}/cage.log")
        line = {"kind": "startup", "lib": sys.argv[3], "app": sys.argv[4], "first_frame_ms": round(ms, 1)}
        line.update(memory(state))
        scene = checked(state)
        if scene.get("colors_match") is False:
            fail(f"{sys.argv[3]} painted {sys.argv[4]} in colors that are not the scene's; see {state}/out.jsonl")
        if scene.get("output_matches") is False:
            fail(f"{sys.argv[3]} showed {sys.argv[4]} other than its state says; see {state}/out.jsonl")
        line.update(scene)
        print(json.dumps(line))
    elif command == "counters" and len(sys.argv) == 4:
        with open(sys.argv[3], "w", encoding="utf-8") as file:
            json.dump(counters(state), file)
    elif command == "idle" and len(sys.argv) == 7:
        with open(sys.argv[5], encoding="utf-8") as file:
            before = json.load(file)
        line = {"kind": "idle", "lib": sys.argv[3], "app": sys.argv[4]}
        line.update(idle(state, before, int(sys.argv[6])))
        print(json.dumps(line))
    else:
        fail(f"no command {command}")


if __name__ == "__main__":
    main()
