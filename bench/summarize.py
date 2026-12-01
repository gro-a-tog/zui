#!/usr/bin/env python3
"""Reads the JSON lines of run.sh on stdin and prints a Markdown table.

The table has one row per configuration. For each library it gives the number
of runs, the median of the run medians with its range, the rectangle count,
and the rows rendered per frame. Where both gpui and zui ran a configuration,
the last column is the ratio of gpui's median to zui's.

The table scene takes two rows, one for each kind of frame zui reports: those
that stayed inside its overscan margin and those that left it. gpui has no
margin and reports one kind of frame, so its runs stand in both rows.
"""
import json
import statistics
import sys

# A ratio from fewer rounds cannot show whether the gap between the libraries
# is larger than the variation from one run to the next.
MIN_ROUNDS = 5

# The ratio is this pair's, in this order. Any other library gets its columns
# and no ratio.
BASELINE = "gpui"
SUBJECT = "zui"


def fail(message):
    print(f"summarize.py: {message}", file=sys.stderr)
    sys.exit(1)


# The kinds of frame of the table scene, as zui names them in its JSON line.
TABLE_FRAMES = ("inside", "past")


def table_rows(run):
    """The table scene's run as one (configuration, run) pair per kind of frame."""
    if run["lib"] != SUBJECT:
        # gpui builds each row that shows, and its first row twice more to measure them.
        run["rows_rendered_per_frame"] = run.get("rows_built_most")
        return [(("table", "-", kind, "-"), run) for kind in TABLE_FRAMES]
    pairs = []
    for kind in TABLE_FRAMES:
        frames = dict(run[kind], lib=run["lib"], quads=run["quads"])
        # The table's own body runs with the rows that came in.
        frames["rows_rendered_per_frame"] = max(frames["views_rendered_most"] - 1, 0)
        pairs.append((("table", "-", kind, "-"), frames))
    return pairs


def read_runs(lines):
    """Returns {configuration: {library: [run, ...]}} in the order of the input."""
    table = {}
    for number, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            run = json.loads(line)
            if run.get("scene") == "table":
                pairs = table_rows(run)
            else:
                pairs = [((run.get("scene", "grid"), run["size"], run["variant"], run["style"]), run)]
            for key, frames in pairs:
                frames["median_ns"] + 0
        except (ValueError, KeyError, TypeError) as error:
            fail(f"line {number} is not a benchmark run: {error!r}")
        for key, frames in pairs:
            table.setdefault(key, {}).setdefault(run["lib"], []).append(frames)
    return table


def milliseconds(group):
    return [run["median_ns"] / 1e6 for run in group]


def timing(group):
    """The median of the run medians and their range, as one cell."""
    medians = milliseconds(group)
    median = statistics.median(medians)
    # A frame that takes microseconds needs more digits than one that takes milliseconds.
    digits = 3 if median >= 1 else 5
    return f"{median:.{digits}f} ({min(medians):.{digits}f} to {max(medians):.{digits}f})"


def count(group, field):
    """A count every run should agree on. Shows the spread when they do not."""
    values = {run.get(field) for run in group}
    values.discard(None)
    if not values:
        return "-"
    if len(values) == 1:
        return str(values.pop())
    return f"{min(values)} to {max(values)}"


def ratio(baseline, subject):
    if min(len(baseline), len(subject)) < MIN_ROUNDS:
        return "withheld"
    a, b = milliseconds(baseline), milliseconds(subject)
    if statistics.median(b) == 0:
        return "-"
    cell = f"{statistics.median(a) / statistics.median(b):.2f}x"
    if min(a) <= max(b) and min(b) <= max(a):
        cell += " (ranges overlap)"
    return cell


def main():
    table = read_runs(sys.stdin)
    if not table:
        fail("no runs on stdin")

    seen = {library for row in table.values() for library in row}
    libraries = [name for name in (BASELINE, SUBJECT) if name in seen]
    libraries += sorted(seen - {BASELINE, SUBJECT})
    has_ratio = BASELINE in seen and SUBJECT in seen

    header = ["scene", "size", "variant", "style"]
    for library in libraries:
        header += [f"{library} runs", f"{library} median ms (range)", f"{library} rects", f"{library} rows"]
    if has_ratio:
        header.append(f"{BASELINE} / {SUBJECT}")

    rows = []
    withheld = []
    for key, row in table.items():
        cells = list(key)
        for library in libraries:
            group = row.get(library)
            if group is None:
                cells += ["0", "-", "-", "-"]
                continue
            cells += [
                str(len(group)),
                timing(group),
                count(group, "quads"),
                count(group, "rows_rendered_per_frame"),
            ]
        if has_ratio:
            if BASELINE in row and SUBJECT in row:
                cell = ratio(row[BASELINE], row[SUBJECT])
                if cell == "withheld":
                    withheld.append((len(row[BASELINE]), len(row[SUBJECT])))
                cells.append(cell)
            else:
                cells.append("-")
        rows.append(cells)

    print("| " + " | ".join(header) + " |")
    print("|" + "|".join(" --- " for _ in header) + "|")
    for cells in rows:
        print("| " + " | ".join(cells) + " |")

    notes = []
    if any(key[0] == "table" for key in table):
        notes.append(
            "The table scene. zui's frames that stayed inside its overscan margin are the row "
            "`inside`, and those that left it the row `past`. gpui's `uniform_list` has no margin "
            "and builds the rows that show in every frame, so both rows give gpui's one set of frames."
        )
    fewest = min(len(group) for row in table.values() for group in row.values())
    if fewest < MIN_ROUNDS:
        notes.append(
            f"Ballpark only. The fewest runs of any configuration is {fewest}, and a number to "
            f"report needs at least {MIN_ROUNDS} interleaved rounds."
        )
    if withheld:
        fewest_baseline = min(pair[0] for pair in withheld)
        fewest_subject = min(pair[1] for pair in withheld)
        notes.append(
            f"Ratio withheld. A ratio needs at least {MIN_ROUNDS} rounds per side, and this input has "
            f"as few as {fewest_baseline} for {BASELINE} and {fewest_subject} for {SUBJECT}. "
            "Fewer rounds cannot show whether the gap is larger than the variation between runs."
        )
    for key, row in table.items():
        for library, group in row.items():
            name = " ".join(key)
            if any(run.get("colors_match") is False for run in group):
                notes.append(f"Wrong output. {library} painted colors that do not match the scene in {name}.")
            if len({run["quads"] for run in group if run.get("quads") is not None}) > 1:
                notes.append(f"Unsteady work. The rectangle count of {library} changed between runs of {name}.")
    if notes:
        print("\n" + "\n\n".join(notes))


if __name__ == "__main__":
    main()
