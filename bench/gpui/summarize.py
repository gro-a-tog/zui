#!/usr/bin/env python3
"""Reads gpui-bench JSON lines on stdin and prints the median of medians per configuration."""
import json
import statistics
import sys

runs = {}
for line in sys.stdin:
    run = json.loads(line)
    key = (run["scene_access"], run["size"], run["variant"], run["style"])
    runs.setdefault(key, []).append(run)

print("scene_access  size   variant   style   runs  median_ms  min_ms   max_ms   clear_ms  quads  rows_rendered")
for (access, size, variant, style), group in runs.items():
    medians = [run["median_ns"] / 1e6 for run in group]
    clears = [run["arena_clear_median_ns"] / 1e6 for run in group]
    last = group[-1]
    print(
        f"{access:<13} {size:<6} {variant:<9} {style:<7} {len(group):<5} {statistics.median(medians):<10.3f} "
        f"{min(medians):<8.3f} {max(medians):<8.3f} {statistics.median(clears):<9.3f} "
        f"{last['quads']}  {last['rows_rendered_per_frame']}"
    )
