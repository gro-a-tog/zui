# Running the benchmark

The benchmark builds the same grid in zui and in gpui and compares the CPU
time each needs to build one frame. `scenes.md` defines the scenes and what
one sample measures. This file says how to build both sides, run them, read
the table, and what a number must meet before you report it.

## Build each side

gpui needs Rust 1.100.0. `gpui/rust-toolchain.toml` pins it, so `rustup`
fetches it on the first build.

```sh
cd bench/gpui && cargo build --release
```

`run.sh` builds zui's side itself before the rounds, so it never times an old binary. It refuses gpui's binary when a file of `bench/gpui/` is newer than it, and names the command above to build it again.

That writes `bench/gpui/target/release/gpui-bench`.

zui needs the Zig that the repository follows.

```sh
zig build bench
```

That writes `zig-out/bin/zui-bench`, built in release mode.

Both binaries take `<size> <variant> <frames> <warmup> [style]` and print one
JSON object for the run. gpui's side scrolls `scroll` with a `ScrollHandle` on
a div with `overflow_y_scroll`, and hands it each turn of the wheel with
`Window::dispatch_event`. A binary exits with code 3 for a configuration it
does not implement.

## Run

```sh
bench/run.sh 5 >runs.jsonl
bench/summarize.py <runs.jsonl
```

`run.sh [rounds]` runs every configuration of `scenes.md` once per round with
each binary that exists, and prints the JSON lines on stdout. The default is 5
rounds. It prints `uptime` on stderr before and after, a line for each binary
it did not find, and a line for each configuration a binary skipped with code
3. Any other failure stops the run with a non-zero exit code.

Inside a round it runs the two libraries one after the other on each
configuration, and each round takes them in the opposite order to the one
before. Drift in the machine then hits both alike.

`GPUI_BENCH` and `ZUI_BENCH` name the binaries when they are somewhere else,
such as in another worktree:

```sh
GPUI_BENCH=/path/to/gpui-bench ZUI_BENCH=/path/to/zui-bench bench/run.sh 5
```

Save the runs to a file as above when the numbers matter. `run.sh |
summarize.py` works for a quick look, but a pipe hides the exit code of
`run.sh`, and a run that stopped early then prints a table that looks whole.

## Read the table

`summarize.py` prints one row per configuration. Each library has four
columns:

| Column | Meaning |
|---|---|
| `runs` | How many runs of this configuration the input holds. It is 0 where the library skipped the configuration. |
| `median ms (range)` | The median of the run medians, then the lowest and the highest run median. Each run median is the median frame time of that run. |
| `rects` | The rectangles in the finished scene. It shows that the work happened. gpui splits a bordered or rounded rectangle into several, so its `styled` count is higher than the element count. In `scroll`, gpui's scene holds only what the container shows, because gpui leaves out a primitive that its clip hides, while zui keeps every rectangle and clips it. gpui's side then checks its count and colors against the rows and cells the container shows. |
| `rows` | The rows whose view code ran per frame, for `one-cell` only. It shows whether the library kept the rows that did not change. |

When both libraries ran a configuration, the last column is gpui's median
divided by zui's, so a value above 1 means zui is faster. The column says
`(ranges overlap)` when the two ranges overlap, which means the runs show no
measurable difference. It says `withheld` when either side has fewer than 5
runs. A ratio from fewer rounds cannot show whether the gap is larger than
the variation from one run to the next.

Lines under the table flag a ballpark run, a withheld ratio, a run whose
painted colors did not match the scene, and a rectangle count that changed
between runs.

## Rules for a number you report

A number from this benchmark is a result only when it meets all of these.
Anything less is a ballpark, and say so when you quote it.

- **A quiet machine.** Check the two `uptime` lines and `nproc`. If the load
  is not near zero, find what is running and stop it. If you cannot stop it,
  say so next to the number.
- **At least five interleaved rounds.** `run.sh` interleaves the libraries.
  Give it 5 rounds or more.
- **The median with its range.** Report the median of the run medians, the
  range, and the number of runs, as the table prints them. A gap smaller than
  the range is no measurable difference.
- **What limits the result.** Name what the time goes to, from a profile
  taken in a run you do not report, since a profiler slows the work down. A
  difference whose cause you cannot name is inconclusive.
- **The work happened, and it was right.** The `rects` column matches what
  `scenes.md` says the scene holds, no line under the table reports wrong
  colors, and both sides are release builds.

One round is enough for a ballpark. It is never enough to choose between two
designs.
