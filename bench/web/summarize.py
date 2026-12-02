#!/usr/bin/env python3
"""Reads the JSON lines of run-web.sh on stdin and prints Markdown tables.

The first table has one row per configuration of the grid and one per kind
of frame of the table, and for each side the number of runs, the time of a
frame with its range, and the rectangle count. The last columns divide each
web side's time by zui's, so a value above 1 means zui is faster. The
second table has one row per app that the startup and idle runs opened, on
zui, gpui and each web side: the time from the launch to the first frame on
screen, the memory of its processes once the scene was up, and its cost
over an idle minute. The third divides each of those of gpui and the web
sides by zui's window of the same scene.

The notes app's frames have a table of their own, one row per action, with
each side's time and its ratio to zui's, then a check that every side
showed the same rows, note and paragraph, and the parts of Tauri's IPC.
Its start-up, memory and idle lines join the second and third tables as
the apps `notes` and `notes-edited`.

bench/summarize.py reads the lines of run.sh. This reads the lines of
run-web.sh, which hold the table's two kinds of frame in one line, the
startup lines, and the lines of a side whose clock is too coarse for a
median.
"""
import json
import statistics
import sys

# A ratio from fewer rounds cannot show whether the gap between the sides
# is larger than the variation from one run to the next.
MIN_ROUNDS = 5
SUBJECT = "zui"
SIDES = ["zui", "gpui", "electron", "tauri", "tauri-ipc"]
# The zui window that shows the same scene as an app of gpui or of a web
# side, for a ratio of start-up, memory and idle cost. Each scene of the
# benchmark has a window of its own on zui, bench/zui/window.zig, and on
# gpui, bench/gpui/src/window.rs. An app with no pair here is set against
# the zui app that measured worst, which can only make zui's ratio smaller.
PAIRS = {"grid-small": "grid-small", "grid-large": "grid-large", "table": "table", "notes": "notes", "notes-edited": "notes-edited"}
# A clock that steps by this much or more cannot time a frame of a few
# milliseconds one by one, so a run on it reports the mean of frames that
# start at random points between the steps, which bench.js arranges.
COARSE_NS = 100_000


def fail(message):
    print(f"summarize.py: {message}", file=sys.stderr)
    sys.exit(1)


def center(run):
    """The time of a frame in a run, in nanoseconds, and whether it is a mean."""
    if run.get("timer_resolution_ns", 0) >= COARSE_NS:
        return run["mean_ns"], True
    return run["median_ns"], False


def flatten(run):
    """The frame lines in one run, keyed by configuration."""
    if run.get("scene") == "table":
        for kind in ("inside", "past"):
            line = dict(run[kind])
            line.update(lib=run["lib"], quads=run.get("quads"), colors_match=run.get("colors_match"))
            line["timer_resolution_ns"] = run.get("timer_resolution_ns", 0)
            yield ("table", kind, "-"), line
    elif run.get("scene") == "notes":
        yield ("notes", run["action"], "-"), run
    else:
        yield (run["size"], run["variant"], run["style"]), run


def read(lines):
    frames, startups = {}, {}
    idles = {}
    for number, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            run = json.loads(line)
            if run.get("kind") == "startup":
                startups.setdefault((run["app"], run["lib"]), []).append(run)
                continue
            if run.get("kind") == "idle":
                idles.setdefault((run["app"], run["lib"]), []).append(run)
                continue
            for key, flat in flatten(run):
                center(flat)
                frames.setdefault(key, {}).setdefault(flat["lib"], []).append(flat)
        except (ValueError, KeyError, TypeError) as error:
            fail(f"line {number} is not a run of run-web.sh: {error!r}")
    return frames, startups, idles


def digits(value):
    return 3 if value >= 1 else 5


def spread(values, unit=""):
    median = statistics.median(values)
    d = digits(median)
    return f"{median:.{d}f}{unit} ({min(values):.{d}f} to {max(values):.{d}f})"


def ms(group):
    return [center(run)[0] / 1e6 for run in group]


def count(group, field):
    values = {run.get(field) for run in group}
    values.discard(None)
    if not values:
        return "-"
    return str(values.pop()) if len(values) == 1 else f"{min(values)} to {max(values)}"


def ratio(side, subject):
    if min(len(side), len(subject)) < MIN_ROUNDS:
        return "withheld"
    a, b = ms(side), ms(subject)
    cell = f"{statistics.median(a) / statistics.median(b):.1f}x"
    if min(a) <= max(b) and min(b) <= max(a):
        cell += " (ranges overlap)"
    return cell


def frames_table(frames):
    seen = {lib for row in frames.values() for lib in row}
    sides = [lib for lib in SIDES if lib in seen] + sorted(seen - set(SIDES))
    others = [lib for lib in sides if lib != SUBJECT]
    header = ["size", "variant", "style"]
    for lib in sides:
        header += [f"{lib} runs", f"{lib} ms (range)", f"{lib} rects"]
    if SUBJECT in seen:
        header += [f"{lib} / {SUBJECT}" for lib in others]
    print("| " + " | ".join(header) + " |")
    print("|" + "|".join(" --- " for _ in header) + "|")
    notes, means = [], set()
    for key, row in frames.items():
        cells = list(key)
        for lib in sides:
            group = row.get(lib)
            if not group:
                cells += ["0", "-", "-"]
                continue
            mark = ""
            if any(center(run)[1] for run in group):
                mark = " †"
                means.add(lib)
            cells += [str(len(group)), spread(ms(group)) + mark, count(group, "quads")]
            name = " ".join(part for part in key if part != "-")
            if any(run.get("colors_match") is False for run in group):
                notes.append(f"Wrong output. {lib} painted colors that do not match the scene in {name}.")
            if len({run.get("quads") for run in group}) > 1:
                notes.append(f"Unsteady work. The rectangle count of {lib} changed between runs of {name}.")
        if SUBJECT in seen:
            for lib in others:
                cells.append(ratio(row[lib], row[SUBJECT]) if lib in row and SUBJECT in row else "-")
        print("| " + " | ".join(cells) + " |")
    for lib in sorted(means):
        notes.append(
            f"† {lib}'s clock steps by a millisecond or more, so its time is the mean of the frames of each "
            "run, each started at a random point between two steps, and not their median."
        )
    fewest = min(len(group) for row in frames.values() for group in row.values())
    if fewest < MIN_ROUNDS:
        notes.append(
            f"Ballpark only. The fewest runs of any configuration is {fewest}, and a number to report "
            f"needs at least {MIN_ROUNDS} interleaved rounds."
        )
    if notes:
        print("\n" + "\n\n".join(notes))


# The measures of an app, as its title, the kind of run that holds it, and
# how to read it from a run.
MEASURES = [
    ("first frame ms", "startup", lambda run: run["first_frame_ms"]),
    ("PSS MiB", "startup", lambda run: run["pss_kib"] / 1024),
    ("RSS MiB", "startup", lambda run: run["rss_kib"] / 1024),
    ("idle wakeups per minute", "idle", lambda run: run["wakeups"] * 60 / run["seconds"]),
    ("idle CPU ms per minute", "idle", lambda run: run["cpu_ms"] * 60 / run["seconds"]),
]


def side_order(lib):
    return SIDES.index(lib) if lib in SIDES else len(SIDES)


def apps_table(startups, idles):
    """One row per app, with the median and range of each measure."""
    keys = sorted(set(startups) | set(idles), key=lambda key: (side_order(key[1]), key[0]))
    header = ["side", "app", "runs"] + [title for title, _, _ in MEASURES] + ["processes", "threads"]
    print("| " + " | ".join(header) + " |")
    print("|" + "|".join(" --- " for _ in header) + "|")
    sources = {"startup": startups, "idle": idles}
    for key in keys:
        app, lib = key
        cells = [lib, app, f"{len(startups.get(key, []))} and {len(idles.get(key, []))}"]
        for _, where, value in MEASURES:
            group = sources[where].get(key)
            cells.append(spread([value(run) for run in group]) if group else "-")
        cells.append(count(startups.get(key, []), "processes"))
        cells.append(count(idles.get(key, []), "threads"))
        print("| " + " | ".join(cells) + " |")
    print("\nThe runs column gives the startup runs and the idle runs.")


def app_ratio(side, subject):
    """The other side's median over zui's, with a note when the ranges overlap."""
    if min(len(side), len(subject)) < MIN_ROUNDS:
        return "withheld"
    if statistics.median(subject) == 0:
        return "zui at 0"
    value = statistics.median(side) / statistics.median(subject)
    # Below 1, zui does worse, and the cell says by how much.
    cell = f"{value:.1f}x" if value >= 1 else f"{value:.3f}x, zui {1 / value:.1f}x worse"
    if min(side) <= max(subject) and min(subject) <= max(side):
        cell += " (ranges overlap)"
    return cell


def ratio_table(startups, idles):
    """zui's advantage on each measure, as the other side's median over zui's."""
    sources = {"startup": startups, "idle": idles}
    others = sorted({key for source in sources.values() for key in source if key[1] != SUBJECT}, key=lambda key: (side_order(key[1]), key[0]))
    header = ["side", "app", "against"] + [title for title, _, _ in MEASURES]
    print("| " + " | ".join(header) + " |")
    print("|" + "|".join(" --- " for _ in header) + "|")
    for app, lib in others:
        against = PAIRS.get(app)
        cells = [lib, app, against or "zui's worst example"]
        for _, where, value in MEASURES:
            source = sources[where]
            side = [value(run) for run in source.get((app, lib), [])]
            if against:
                subject = [value(run) for run in source.get((against, SUBJECT), [])]
            else:
                # The zui example whose median is the highest.
                groups = [[value(run) for run in group] for (name, lib2), group in source.items() if lib2 == SUBJECT]
                subject = max(groups, key=statistics.median) if groups else []
            cells.append(app_ratio(side, subject) if side and subject else "-")
        print("| " + " | ".join(cells) + " |")
    print(
        "\nA ratio is the other side's median over zui's, so a value above 1 means zui does better. "
        "It says (ranges overlap) when the two ranges overlap, and withheld below "
        f"{MIN_ROUNDS} runs a side."
    )


# What every side of the notes app must show alike after the same changes.
SHOWN = ("rows", "shown", "title", "paragraph_bytes")


def notes_table(frames):
    """One row per action of the notes app, and what each side showed."""
    seen = {lib for row in frames.values() for lib in row}
    sides = [lib for lib in SIDES if lib in seen] + sorted(seen - set(SIDES))
    others = [lib for lib in sides if lib != SUBJECT]
    header = ["action"]
    for lib in sides:
        header += [f"{lib} runs", f"{lib} ms (range)"]
    if SUBJECT in seen:
        header += [f"{lib} / {SUBJECT}" for lib in others]
    print("| " + " | ".join(header) + " |")
    print("|" + "|".join(" --- " for _ in header) + "|")
    notes, means = [], set()
    for (_, action, _), row in frames.items():
        cells = [action]
        for lib in sides:
            group = row.get(lib)
            if not group:
                cells += ["0", "-"]
                continue
            mark = ""
            if any(center(run)[1] for run in group):
                mark = " †"
                means.add(lib)
            cells += [str(len(group)), spread(ms(group)) + mark]
            if any(run.get("output_matches") is not True for run in group):
                notes.append(f"Wrong output. {lib} showed what its state does not say in {action}.")
        if SUBJECT in seen:
            for lib in others:
                cells.append(ratio(row[lib], row[SUBJECT]) if lib in row and SUBJECT in row else "-")
        print("| " + " | ".join(cells) + " |")
        shown = {tuple(run.get(key) for key in SHOWN) for group in row.values() for run in group}
        if len(shown) > 1:
            notes.append(f"Unequal output. The sides showed different rows, notes or paragraphs in {action}: {sorted(shown, key=str)}.")
        else:
            rows, note, title, length = shown.pop()
            notes.append(f"Every run of {action} ended showing {rows} rows and note {note}, {title!r}, whose first paragraph is {length} bytes.")
    for lib in sorted(means):
        notes.append(
            f"† {lib}'s clock steps by a millisecond or more, so its time is the mean of the frames of each "
            "run, each started at a random point between two steps, and not their median."
        )
    print("\n" + "\n\n".join(notes))
    ipc = {key: row["tauri-ipc"] for key, row in frames.items() if "tauri-ipc" in row}
    if ipc:
        print("\nTauri's IPC, part by part, in milliseconds, the medians over the runs of each run's mean:\n")
        print("| action | call to result | DOM and frame | empty round trip | whole |")
        print("| --- | --- | --- | --- | --- |")
        for (_, action, _), group in ipc.items():
            parts = [statistics.median(run[field] for run in group) / 1e6 for field in ("ipc_mean_ns", "render_mean_ns", "ipc_noop_mean_ns", "mean_ns")]
            print(f"| {action} | " + " | ".join(f"{part:.3f}" for part in parts) + " |")


def main():
    frames, startups, idles = read(sys.stdin)
    if not frames and not startups and not idles:
        fail("no runs on stdin")
    app_frames = {key: row for key, row in frames.items() if key[0] == "notes"}
    frames = {key: row for key, row in frames.items() if key[0] != "notes"}
    if frames:
        frames_table(frames)
    if app_frames:
        if frames:
            print()
        notes_table(app_frames)
    if startups or idles:
        if frames or app_frames:
            print()
        apps_table(startups, idles)
        print()
        ratio_table(startups, idles)


if __name__ == "__main__":
    main()
