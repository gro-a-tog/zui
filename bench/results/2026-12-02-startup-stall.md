# zui's start-up after lane startup-stall, beside gpui, Electron and Tauri, 2026-12-02

The start-up, memory and idle rounds of the notes app and the scenes' windows after lane startup-stall. A zui window of the native backend still draws its first frames on the CPU while the GPU's driver makes the Vulkan instance and device. The thread that makes them now builds the window's Vulkan renderer right after, so on a launch whose shaders the driver has not compiled the window takes clicks and keys while the pipelines compile, and every zui program makes its pipelines with one pipeline cache under the user's cache directory. `.audit/probes/startup-stall/rounds.sh` ran `bench/run-web.sh 5 startup both` and then `bench/run-web.sh 5 idle both`, every side five times, reversing the order of the sides each round, with zui's pipeline cache in a directory of the run's own and every other cache as the user has it. `bench/web/summarize.py` made the tables from the lines, which are `.audit/probes/startup-stall/runs.jsonl`. `.audit/probes/startup-stall/README.md` has the loop's stalls, the times to the GPU's taking over and the memory of a cold launch, before and after.

| | |
|---|---|
| zui | branch `startup-stall` at `8fa3e2e`, which merges `master` at `a557a37`, `-Doptimize=fast`, Zig `0.18.0-dev.1375+c37d733de` |
| gpui | Zed at `9a1128236c49bf49e3e866be655f129838ab6e7c`, `gpui-bench` of the same branch, `cargo build --release` with Rust 1.100.0, on gpui's Wayland platform |
| Electron | 45.5.0 from npm, Chromium 156.0.8078.109 |
| Tauri | 2.13.0 with wry 0.58.2 on the system's WebKitGTK 2.54.0, `cargo build --release` with Rust 1.100.0 |
| Display | cage 0.3.1 headless, 1280 by 720 at scale 1, rendered with the NVIDIA driver 595.104.02 on an RTX 2060, the open kernel module with its GSP firmware |
| Machine | 32 cores. Load average 9.7 at the start of the start-up rounds, 10:51 local time, 8.9 at their end and the start of the idle rounds, and 5.4 at their end, 11:09. Other lanes were building and testing throughout |

Before the rounds, `rounds.sh` opened each of zui's four windows once. The first wrote the pipeline cache, and the other three took their pipelines from it.

## Start-up, memory and idle

| side | app | runs | first frame ms | PSS MiB | RSS MiB | idle wakeups per minute | idle CPU ms per minute | processes | threads |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| zui | grid-large | 5 and 5 | 47.400 (46.700 to 54.200) | 101.060 (100.892 to 101.161) | 152.074 (151.945 to 152.188) | 27.000 (23.000 to 44.000) | 0.32000 (0.24000 to 0.61000) | 1 | 7 |
| zui | grid-small | 5 and 5 | 39.000 (38.700 to 40.600) | 98.455 (98.344 to 98.654) | 149.551 (149.359 to 149.688) | 27.000 (23.000 to 35.000) | 0.32000 (0.24000 to 0.50000) | 1 | 7 |
| zui | notes | 5 and 5 | 52.700 (52.500 to 57.200) | 104.535 (86.493 to 104.723) | 156.133 (156.062 to 156.324) | 23.000 (23.000 to 39.000) | 0.24000 (0.23000 to 0.58000) | 1 | 7 |
| zui | notes-edited | 5 and 0 | 1757.400 (1738.600 to 1773.600) | 107.415 (89.272 to 107.521) | 159.066 (158.938 to 159.109) | - | - | 1 | - |
| zui | table | 5 and 5 | 46.000 (44.100 to 51.500) | 98.220 (98.142 to 98.281) | 149.156 (149.121 to 149.297) | 23.000 (23.000 to 56.000) | 0.25000 (0.25000 to 0.63000) | 1 | 7 |
| gpui | grid-large | 5 and 5 | 596.100 (576.300 to 658.700) | 225.073 (224.621 to 225.146) | 274.316 (273.777 to 274.340) | 6971.000 (6969.000 to 6985.000) | 40.730 (35.540 to 62.730) | 1 | 43 |
| gpui | grid-small | 5 and 5 | 309.100 (286.100 to 473.600) | 131.008 (130.091 to 131.246) | 180.316 (179.207 to 180.469) | 6970.000 (6967.000 to 6984.000) | 57.250 (38.730 to 68.410) | 1 | 43 |
| gpui | notes | 5 and 5 | 285.100 (272.400 to 421.000) | 118.158 (100.864 to 118.412) | 167.582 (167.426 to 167.707) | 6970.000 (6965.000 to 6996.000) | 40.030 (33.770 to 53.650) | 1 | 43 |
| gpui | notes-edited | 5 and 0 | 1873.400 (1870.000 to 1884.500) | 119.886 (102.711 to 120.223) | 169.340 (169.223 to 169.668) | - | - | 1 | - |
| gpui | table | 5 and 5 | 274.600 (266.400 to 288.000) | 114.317 (114.030 to 114.794) | 163.605 (163.207 to 163.922) | 6971.000 (6968.000 to 6986.000) | 37.100 (32.860 to 54.680) | 1 | 43 |
| electron | grid-large | 5 and 5 | 469.000 (466.300 to 475.800) | 329.407 (319.687 to 329.715) | 705.516 (687.316 to 706.508) | 27350.000 (27174.000 to 27669.000) | 231.780 (208.430 to 283.530) | 8 to 9 | 111 to 121 |
| electron | grid-small | 5 and 5 | 421.100 (416.200 to 884.000) | 281.939 (271.521 to 282.352) | 656.098 (615.270 to 657.938) | 27311.000 (7437.000 to 27399.000) | 220.960 (99.810 to 267.250) | 8 to 9 | 80 to 115 |
| electron | notes | 5 and 5 | 415.800 (410.900 to 527.600) | 286.637 (265.326 to 287.234) | 665.281 (653.660 to 666.055) | 7601.000 (7572.000 to 27707.000) | 127.810 (122.750 to 232.950) | 8 to 9 | 96 to 128 |
| electron | notes-edited | 5 and 0 | 2049.400 (2047.900 to 2172.300) | 399.192 (398.692 to 400.393) | 778.355 (774.816 to 779.832) | - | - | 8 | - |
| electron | table | 5 and 5 | 408.000 (400.200 to 492.600) | 274.992 (266.160 to 275.193) | 649.004 (633.887 to 651.430) | 27472.000 (27131.000 to 27704.000) | 224.170 (201.870 to 261.690) | 8 to 9 | 110 to 111 |
| tauri | grid-large | 5 and 5 | 463.200 (454.800 to 552.900) | 228.057 (171.510 to 228.545) | 359.008 (358.656 to 359.145) | 62.000 (45.000 to 78.000) | 8.170 (6.850 to 9.070) | 3 | 60 to 61 |
| tauri | grid-small | 5 and 5 | 275.900 (261.300 to 333.900) | 201.500 (201.175 to 201.763) | 332.145 (331.852 to 332.199) | 105.000 (94.000 to 115.000) | 8.710 (7.750 to 9.320) | 3 | 60 to 61 |
| tauri | notes | 5 and 5 | 300.400 (284.400 to 380.500) | 206.784 (147.183 to 210.105) | 338.031 (337.410 to 344.688) | 1363.000 (1334.000 to 1637.000) | 282.760 (215.280 to 330.770) | 3 | 60 to 61 |
| tauri | notes-edited | 5 and 0 | 1924.100 (1910.200 to 1971.800) | 209.821 (206.546 to 210.527) | 344.164 (337.695 to 344.805) | - | - | 3 | - |
| tauri | table | 5 and 5 | 252.600 (241.800 to 256.400) | 199.107 (141.939 to 199.646) | 329.801 (329.664 to 330.492) | 254.000 (222.000 to 295.000) | 16.670 (12.780 to 17.510) | 3 | 60 to 61 |
| tauri-ipc | notes | 5 and 5 | 308.500 (295.600 to 322.600) | 208.410 (148.780 to 209.033) | 342.656 (336.238 to 343.562) | 1596.000 (1431.000 to 1720.000) | 305.420 (279.200 to 316.580) | 3 | 61 to 62 |
| tauri-ipc | notes-edited | 5 and 0 | 3490.400 (3457.000 to 3494.600) | 210.780 (210.603 to 211.226) | 345.230 (344.898 to 345.633) | - | - | 3 | - |

The runs column gives the start-up runs and the idle runs. `notes-edited` is the time to the frame of the hundredth edit, not a start-up, and its memory is the memory after the edits. Two ratios against gpui say that the ranges of the notes app's PSS overlap: one start-up of zui's notes app and of its edited run read a PSS 18 MiB under the other four, with the same resident memory, which is what pages shared with another process on the machine do. The resident memory's ranges do not overlap.

### zui's advantage on each measure

| side | app | against | first frame ms | PSS MiB | RSS MiB | idle wakeups per minute | idle CPU ms per minute |
| --- | --- | --- | --- | --- | --- | --- | --- |
| gpui | grid-large | grid-large | 12.6x | 2.2x | 1.8x | 258.2x | 127.3x |
| gpui | grid-small | grid-small | 7.9x | 1.3x | 1.2x | 258.1x | 178.9x |
| gpui | notes | notes | 5.4x | 1.1x (ranges overlap) | 1.1x | 303.0x | 166.8x |
| gpui | notes-edited | notes-edited | 1.1x | 1.1x (ranges overlap) | 1.1x | - | - |
| gpui | table | table | 6.0x | 1.2x | 1.1x | 303.1x | 148.4x |
| electron | grid-large | grid-large | 9.9x | 3.3x | 4.6x | 1013.0x | 724.3x |
| electron | grid-small | grid-small | 10.8x | 2.9x | 4.4x | 1011.5x | 690.5x |
| electron | notes | notes | 7.9x | 2.7x | 4.3x | 330.5x | 532.5x |
| electron | notes-edited | notes-edited | 1.2x | 3.7x | 4.9x | - | - |
| electron | table | table | 8.9x | 2.8x | 4.4x | 1194.4x | 896.7x |
| tauri | grid-large | grid-large | 9.8x | 2.3x | 2.4x | 2.3x | 25.5x |
| tauri | grid-small | grid-small | 7.1x | 2.0x | 2.2x | 3.9x | 27.2x |
| tauri | notes | notes | 5.7x | 2.0x | 2.2x | 59.3x | 1178.2x |
| tauri | notes-edited | notes-edited | 1.1x | 2.0x | 2.2x | - | - |
| tauri | table | table | 5.5x | 2.0x | 2.2x | 11.0x | 66.7x |
| tauri-ipc | notes | notes | 5.9x | 2.0x | 2.2x | 69.4x | 1272.6x |
| tauri-ipc | notes-edited | notes-edited | 2.0x | 2.0x | 2.2x | - | - |

A ratio is the other side's median over zui's, set against zui's app of the same name.

## Before and after on the same machine

Five launches each of the notes app before the lane, at `1538730`, and at the lane's head, taken in turn by `.audit/probes/startup-speed/startup.sh` with the same caches, at a load of 10:

| code | first frame ms | PSS MiB | RSS MiB |
| --- | --- | --- | --- |
| before | 55.6 (54.0 to 61.2) | 89.2 (89.1 to 89.7) | 158.8 (158.5 to 158.9) |
| after | 56.3 (54.7 to 66.3) | 89.1 (89.0 to 107.2) | 158.5 (158.3 to 158.8) |

A warm launch takes as much time and memory as before, 0.2 MiB less resident. The lane's first commit, which built the GPU's renderer on a thread of each window's own, read 0.5 MiB more than before in the same comparison, 159.3 against 158.8, and the head builds on the context's thread instead.

Against `2026-12-02-startup.md`, zui's notes app shows its first frame in 52.7 ms where it read 59.7, and its resident memory reads 156.1 MiB where it read 144.0. gpui's notes app read 167.6 where it read 159.2 and Tauri's 338.0 where it read 324.1, in the same rounds, so most of that rise is the machine's on the day, not the lane's, as the comparison above shows. zui's windows woke 23 to 27 times a minute and used 0.24 to 0.32 ms of CPU, where they woke 25 or 26 times and used 0.26 to 0.28.

On a launch whose shaders the driver has not compiled, five runs each, the loop's stretch that takes over is now 4.4 ms (3.8 to 5.8) where it was 405.7 (341.9 to 407.3), a notes app that the driver has never seen takes over at 279.6 ms (277.6 to 282.8) from the pipeline cache that `example-counter` wrote, where with no cache it takes over at 630.1 (612.7 to 683.9), and a warm launch takes over at 284.9 (255.7 to 296.7), all at a load of 10 to 12. The probe's README has these at a load of 1.2 for the lane's first commit: 583.3, 260.3 and 242.4 ms.

## Whether zui meets the bar

The bar of `2026-12-01-web-app.md`: on every measure, Electron's and Tauri's medians are at least twice zui's, and their ranges do not overlap zui's.

- **Start-up: met.** The notes app shows its first frame in 52.7 ms, against Tauri's 300.4 and 308.5 and Electron's 415.8: 5.7, 5.9 and 7.9 times, and zui's slowest run, 57.2 ms, is under half of Tauri's fastest, 284.4. The scenes' windows show theirs 5.5 to 9.8 times sooner than Tauri's and 8.9 to 10.8 times sooner than Electron's.
- **Memory: met**, on resident memory, 2.2 to 2.4 times against Tauri and 4.3 to 4.9 times against Electron, after start and after the edits.
- **Idle: met.** zui's windows woke 23 to 27 times a minute and used 0.24 to 0.32 ms of CPU, against Tauri's 62 to 1,596 wakeups and 8.2 to 305 ms, and Electron's 7,601 to 27,472 wakeups and 128 to 232 ms.
- **Frames:** these rounds did not run them. The frames after the GPU takes over are the Vulkan renderer's, which the lane did not change, and `zig build bench-check` read every scene of the benchmark within 0.1% of `bench/baseline.zon`.

## gpui beside them

gpui's notes app shows its first frame in 285.1 ms, 5.4 times zui's, its scenes 6.0 to 12.6 times later, and it holds 1.1 to 1.8 times zui's resident memory. Idle, it wakes 6,970 or 6,971 times a minute, 258 to 303 times as often as zui, and uses 127 to 179 times its CPU.

## What limits this

- **A loaded machine.** Other lanes built and tested through the rounds, at a load of 5 to 10, and the timings of the probe ran at 10 to 12. Every side ran in the same rounds, so the ratios hold, but each time reads longer than on a quiet machine, and the probe's README gives the quiet times of the lane's first commit beside them.
- **One GPU and one driver.** The pipeline cache's data is valid for one device and one driver version, and the NVIDIA driver writes what a program takes from it into its own cache of the program, which costs the first launch about 18 ms and 12 MiB of heap (`.audit/probes/startup-stall/README.md`).
- **The first launch of a new build with no zui program before it** still compiles the pipelines, for about 350 ms, now on the context's thread while the window answers.
