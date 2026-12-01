# Start-up, memory and idle on the benchmark's scenes, 2026-12-01

The second run of start-up, memory and idle against the web pages, with a zui window of each scene in place of zui's examples, so that every side shows the same scene, and the first since lane `idle-driver` landed. `bench/run-web.sh 5 startup` opened the small grid, the large grid and the table on zui, in Electron and in Tauri, five times each, reversing the order of the sides each round, and `bench/run-web.sh 5 idle` opened them five times more, a round at once, for the idle cost. `bench/web/summarize.py` made the tables, with each web scene set against zui's window of the same scene, by the command in `.audit/probes/bench-windows/README.md`. The lines of the runs are in that directory. The time of a frame on each side is in `2026-12-01-web.md`. This run times no frame, since zui's frames come from `zui-bench` on the testing backend, and a window changes none of them.

| | |
|---|---|
| zui | branch `bench-windows` at `2a7aec2`, which merges `master` at `f47bad3`, `idle-driver`'s landing `b6baace` among its commits, built with `zig build bench-window-grid-small bench-window-grid-large bench-window-table -Doptimize=fast`, Zig `0.18.0-dev.1375+c37d733de` |
| Electron | 45.5.0 from npm, Chromium 156.0.8078.109, the release binary npm installs |
| Tauri | 2.13.0 with tauri-build 2.8.0, wry 0.58.2 and webkit2gtk-rs 3.0.0, on the system's WebKitGTK 2.54.0, `cargo build --release` with Rust 1.100.0, LTO and one codegen unit |
| Display | cage 0.3.1 headless, a 1280 by 720 output at scale 1, rendered with the NVIDIA driver 595.104.02 on an RTX 2060 |
| Machine | 32 cores. Load average 3.1 at the start of the start-up rounds, from 04:21 to 04:22 local time, and 2.8 at their end, 2.6 at the start of the idle rounds, from 04:22 to 04:28, and 0.4 at their end |

## What each side was given

- **The same scene on every side.** zui's window of a scene, `bench/zui/window.zig`, builds it with the headless benchmark's own code: `grid.Whole` over a `grid.State` of the small or the large grid, styled, with every version at 0, and `table.Table` at the top of its list. The pages show the same scenes, `grid.html` in the `rebuild` layout, styled, and `table.html`. Once its first frame was up, each zui window printed what it showed, and all 15 start-up runs read 1,051 elements and 1,050 rectangles for the small grid, 10,101 and 10,100 for the large grid, and 270 rectangles of 54 declared rows for the table, every rectangle in the scene's color. `bench/web/measure.py` fails a run in the wrong colors. A page prints no count in start-up mode, and its frames runs in the first results counted the same elements and rectangles.
- **The same size and scale.** Each page lays its scene out at 1920 by 1080 CSS pixels, and a CSS transform scales it to fit the 1280 by 720 window. zui's window tells zui that it is 1920 by 1080 at a scale of two thirds (`bench/zui/fit.zig`), so zui lays the scene out at the size `bench/scenes.md` gives, and its renderer draws the window's 1280 by 720 device pixels, as the engines raster the pages.
- **The same picture.** zui's picture differs from Electron's in 4.1% of the pixels of the small grid, 5.5% of the large grid and 0.36% of the table, and from Tauri's by about as much. Every pixel that differs is on the edge of a cell, which zui draws sharp and the browsers blend (`.audit/probes/bench-windows/README.md`). Electron's and Tauri's pictures differ in 0.03%, 0.66% and 0.0005%.
- **Release builds on every side.** zui's windows were built with `-Doptimize=fast`. The Tauri app is a `--release` build with LTO, and Electron is the binary npm ships.
- **Default engine settings**, as in the first results. Electron gets `--ozone-platform=wayland`, and its window has no menu bar. Tauri's window has no decorations. Both serve the pages with the headers of cross-origin isolation.
- **One way to measure.** `bench/web/measure.py` measures every side alike: the first frame from the first buffer the app attached once its scene was built, read from libwayland's log, the memory summed over every process of the app once its picture settled, and the wakeups and the CPU time of every thread over an idle minute.

## Start-up, memory and idle

The first frame is the time from the launch, taken in `bench/web/session.sh` just before the app starts, to the first buffer the app attached once its scene was built. The memory is the proportional set size and the resident set size summed over every process under the app, once the scene was up and its picture had settled. The idle cost is the wakeups and the CPU time of every thread of the app over one minute in which nothing changed.

| side | app | runs | first frame ms | PSS MiB | RSS MiB | idle wakeups per minute | idle CPU ms per minute | processes | threads |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| zui | grid-large | 5 and 5 | 218.600 (205.900 to 228.200) | 79.334 (79.300 to 79.374) | 161.207 (161.156 to 161.363) | 25.000 (23.000 to 28.000) | 0.29000 (0.26000 to 0.31000) | 1 | 7 |
| zui | grid-small | 5 and 5 | 210.300 (206.100 to 226.000) | 75.588 (75.498 to 75.607) | 157.520 (157.375 to 157.715) | 26.000 (23.000 to 27.000) | 0.30000 (0.27000 to 0.32000) | 1 | 7 |
| zui | table | 5 and 5 | 210.100 (199.900 to 213.000) | 75.341 (75.258 to 75.405) | 157.184 (157.113 to 157.367) | 32.000 (23.000 to 34.000) | 0.36000 (0.25000 to 0.38000) | 1 | 7 |
| electron | grid-large | 5 and 5 | 457.200 (450.300 to 487.000) | 345.482 (343.237 to 345.831) | 828.977 (821.660 to 829.609) | 7241.000 (7238.000 to 27293.000) | 85.420 (80.660 to 212.110) | 9 | 78 to 111 |
| electron | grid-small | 5 and 5 | 415.100 (379.700 to 440.600) | 297.994 (295.422 to 298.991) | 780.629 (770.887 to 782.848) | 27108.000 (26686.000 to 27379.000) | 197.760 (191.430 to 212.950) | 8 to 9 | 110 to 112 |
| electron | table | 5 and 5 | 385.100 (379.300 to 436.800) | 290.433 (289.700 to 291.711) | 772.449 (766.152 to 775.141) | 26980.000 (7463.000 to 27350.000) | 200.900 (90.190 to 202.710) | 8 to 9 | 78 to 112 |
| tauri | grid-large | 5 and 5 | 476.300 (439.600 to 508.300) | 199.972 (199.891 to 200.377) | 365.434 (365.207 to 366.000) | 96.000 (86.000 to 98.000) | 9.750 (9.430 to 10.030) | 3 | 60 |
| tauri | grid-small | 5 and 5 | 261.000 (251.600 to 282.500) | 173.315 (173.151 to 173.446) | 338.602 (338.473 to 338.664) | 99.000 (92.000 to 121.000) | 8.190 (7.660 to 8.570) | 3 | 60 |
| tauri | table | 5 and 5 | 242.000 (231.000 to 256.600) | 170.983 (170.802 to 171.197) | 336.297 (336.031 to 336.691) | 289.000 (280.000 to 303.000) | 12.080 (11.820 to 13.010) | 3 | 61 |

The runs column gives the startup runs and the idle runs.

### zui's advantage on each measure

Each web scene is set against zui's window of the same scene.

| side | app | against | first frame ms | PSS MiB | RSS MiB | idle wakeups per minute | idle CPU ms per minute |
| --- | --- | --- | --- | --- | --- | --- | --- |
| electron | grid-large | grid-large | 2.1x | 4.4x | 5.1x | 289.6x | 294.6x |
| electron | grid-small | grid-small | 2.0x | 3.9x | 5.0x | 1042.6x | 659.2x |
| electron | table | table | 1.8x | 3.9x | 4.9x | 843.1x | 558.1x |
| tauri | grid-large | grid-large | 2.2x | 2.5x | 2.3x | 3.8x | 33.6x |
| tauri | grid-small | grid-small | 1.2x | 2.3x | 2.1x | 3.8x | 27.3x |
| tauri | table | table | 1.2x | 2.3x | 2.1x | 9.0x | 33.6x |

A ratio is the web side's median over zui's, so a value above 1 means zui does better. It says (ranges overlap) when the two ranges overlap, and withheld below 5 runs a side.

## Before idle-driver landed

The same five rounds ran twice before, on this branch, at a load average of 2 to 5: from 03:42 to 03:49 on the tree of `fbe7546`, before `master` brought in the landings of damage, the accessibility tree, style sheets, suspended windows and compose, and from 04:05 to 04:12 on `839e3bc`, after them and before `idle-driver`. Their lines are `runs-before-merge.jsonl` and `runs-before-idle-driver.jsonl` in the probe directory. zui's medians over the three scenes in each run:

| zui's median | `fbe7546`, 03:42 | `839e3bc`, 04:05 | `2a7aec2`, 04:21 |
| --- | --- | --- | --- |
| first frame ms | 244 to 263 | 208 to 212 | 210 to 219 |
| PSS MiB | 46 to 49 | 75 to 79 | 75 to 79 |
| RSS MiB | 157 to 161 | 157 to 161 | 157 to 161 |
| idle wakeups per minute | 6,905 to 6,907 | 6,904 to 6,905 | 25 to 32 |
| idle CPU ms per minute | 35 to 38 | 35 to 42 | 0.29 to 0.36 |

`idle-driver` took zui's idle cost from about 6,905 wakeups and 35 to 42 ms of CPU a minute to 25 to 32 wakeups and 0.29 to 0.36 ms, and left its start-up and its memory as they were. Before it landed, zui lost on idle cost to Tauri by 24 to 74 times in wakeups and 2.8 to 4.7 times in CPU, and beat Electron there by 1.1 to 3.9 times and 2.3 to 6.1 times. The first frames of the first run ranged over 197 to 286 ms and those of the others over 185 to 272 and 200 to 228 ms, so the ranges overlap and the difference between the medians is not a measured change. The PSS of every side moved between the runs with what else ran on the machine, as the next section says.

## Against the first run

In the first results, at a load average of 7 to 30, zui's examples took 263 to 315 ms to the first frame, held 155.6 to 156.5 MiB resident, and woke about 6,930 times and used about 120 ms of CPU a minute. zui's windows of the scenes hold 1 to 6 MiB more resident memory than the examples did.

## What limits this

- **PSS moves with what else runs.** Of a zui window's 158 MiB resident, 15 MiB is zui's heap and anonymous memory, and most of the rest is the NVIDIA driver's libraries, its control device and LLVM, which up to 15 processes of the machine map. PSS divides each shared page among them, so as other lanes started and ended windows and compositors, the same window's PSS was 55 MiB at 03:49 and 75 MiB at 04:12 with the same resident size (`.audit/probes/bench-windows/README.md`). In the last round of the first run, every side's PSS rose by 12 to 30 MiB while its RSS stayed. So zui's PSS advantage over Tauri was 3.4x to 3.7x in the first run and 2.3x to 2.5x in the two after it. The RSS ratios held in all three, 2.1x to 2.3x against Tauri and 4.9x to 5.2x against Electron.
- **RSS counts a shared page once in each process.** Electron runs 8 or 9 processes and Tauri 3, so their RSS counts the libraries their processes share several times, and zui's one process counts each once. The RSS ratios favor zui by that much, and the PSS ratios do not.
- **zui's idle wakeups are the GPU driver's.** zui's own loop woke 3 times in each window's whole life, by the line each window logs when it closes: `3 wakeups, 4 events, 1 frames` in all 45 idle windows of the three runs, each open for more than a minute. The 23 to 34 wakeups a minute that remain come from the NVIDIA driver's timer threads, whose timers `idle-driver` lets the kernel fire up to ten seconds late and together, and over a quiet minute zui's loop and render worker made no system call (`.audit/probes/idle-driver/findings.md`). Tauri woke 86 to 303 times.
- **46 MiB of a zui window is Mesa's LLVM.** The NVIDIA driver opens EGL, glvnd loads every vendor's EGL library, and Mesa's brings LLVM and gallium in, though zui calls no EGL (`.audit/probes/bench-windows/README.md`). Every zui window on this driver carries them.
- **Start-up holds the Vulkan device.** A zui window's first frame, 200 to 228 ms here, includes creating its Vulkan device. On this quiet machine Tauri brought up its small grid and its table in 231 to 283 ms, so zui leads there by 1.2 times, the narrowest margin of any measure. Where zui's time goes was not profiled.
- **The idle round brings up nine apps at once**, each in a compositor of its own, so each minute holds the load of the other eight as well as the other lanes'.
- **Electron's idle has two values.** In all 45 of its idle minutes over the three runs, an Electron page woke either 7,202 to 7,463 times or 26,686 to 27,555 times, and its median follows whichever came up more often, which is why its ratios range from 290 to 1,043. Why was not studied.
- **zui draws at a scale of two thirds.** It moves every edge to a device pixel, so a place may be half a device pixel from where the headless benchmark puts it at a scale of 1. The pictures differ from the pages' only on the edges of cells.

## Reading it

On the same scene, zui does better than both web apps on every measure. It starts 1.8 to 2.1 times sooner than Electron and 1.2 to 2.2 times sooner than Tauri, the small grid and the table against Tauri by the narrowest margin. It holds 3.9 to 4.4 times less PSS than Electron and 2.3 to 2.5 times less than Tauri, which was 3.4 to 3.7 times when the machine's other processes shared more of the driver's libraries, and 4.9 to 5.1 and 2.1 to 2.3 times less RSS. While idle it wakes 3.8 to 9.0 times less often than Tauri and 290 to 1,043 times less often than Electron, and uses 27 to 34 times less CPU than Tauri and 295 to 659 times less than Electron.
