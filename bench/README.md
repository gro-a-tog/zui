# Running the benchmark

The benchmark builds the same scenes in zui and in gpui, a grid and a table
of 100,000 rows, and compares the CPU time each needs to build one frame. `scenes.md` defines the scenes and what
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

Both binaries also take `table <frames> <warmup>` for the table scene, and
print one JSON object for the run. gpui's side builds the table with
`uniform_list`, which builds the rows that reach into the list and none past
them, so it has no margin, every frame is of one kind, and its object says
`"margin":"none"` and holds one set of frames. `uniform_list` also builds its
first row twice more in each frame to measure the rows, so `rows_built_most`
is the rows that show and two. gpui's side fails when a frame built any other
number of rows, and when the finished scene holds other than six rectangles
for each row that reaches into the window. zui's side puts the frames that
stayed inside its overscan margin in `inside` and those that left it in
`past`.

## Run

```sh
bench/run.sh 5 >runs.jsonl
bench/summarize.py <runs.jsonl
```

`run.sh [rounds]` runs every configuration of `scenes.md`, the grid's and the
table's, once per round with each binary that exists, and prints the JSON lines on stdout. The default is 5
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

`summarize.py` prints one row per configuration. The table scene takes two
rows, `inside` and `past`, one for each kind of zui's frames. gpui has no
margin, so its one set of frames stands in both rows, and a line under the
table says so. Each library has four columns:

| Column | Meaning |
|---|---|
| `runs` | How many runs of this configuration the input holds. It is 0 where the library skipped the configuration. |
| `median ms (range)` | The median of the run medians, then the lowest and the highest run median. Each run median is the median frame time of that run. |
| `rects` | The rectangles in the finished scene. It shows that the work happened. gpui splits a bordered or rounded rectangle into several, so its `styled` count is higher than the element count. In `scroll`, gpui's scene holds only what the container shows, because gpui leaves out a primitive that its clip hides, while zui keeps every rectangle and clips it. gpui's side then checks its count and colors against the rows and cells the container shows. |
| `rows` | The rows whose view code ran per frame, for `one-cell` and the table. In `one-cell` it shows whether the library kept the rows that did not change. In the table it is the most in any frame: for gpui the rows its list callback built, which are the rows that show and two to measure them, and for zui the row views whose body ran. |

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

## The web side: Electron and Tauri

`run-web.sh` runs the same scenes as web pages, in Electron and in Tauri, beside zui, so that "faster than a web app" is a number. `web/pages/` holds one page per scene, `grid.html` and `table.html`, written as a competent web developer would write them: the elements are made once, a `requestAnimationFrame` callback changes what the frame changes, a row of the grid is contained with CSS `contain` so that a change inside it stays inside it, and the table is a virtual list that keeps the same rows past each edge as zui's side does. Each page checks its colors and counts its elements and painted rectangles once its frames are done, and prints the same JSON fields as `zui-bench`, with `lib` set to `electron` or `tauri`.

`web/electron/` is a minimal Electron app and `web/tauri/` a minimal Tauri 2 app, each opening one page in one window. They are benchmark targets, as gpui's checkout is, and not dependencies of zui.

### Build each side

Electron comes from npm, pinned in `web/electron/package.json`:

```sh
cd bench/web/electron && npm ci
```

npm 11.20 installed the package without running its install script, so the Electron binary was missing. If `node_modules/electron/dist/electron` does not exist after `npm ci`, run `node node_modules/electron/install.js` there.

Tauri needs Rust 1.92 or newer and the WebKitGTK 4.1 development files. It was built with Rust 1.100.0 and WebKitGTK 2.54. On the maintainer's machine Rust 1.100.0 lives in `~/opt/rust-1.100.0/toolchain/bin`, and `run-web.sh` puts that directory first on `PATH`. `RUST_BIN` names another. `run-web.sh` builds it with `cargo build --release` before the rounds, because the app holds the pages in its binary and an old build would time old pages.

### Run

```sh
bench/run-web.sh 5 >runs.jsonl
bench/web/summarize.py <runs.jsonl
```

`run-web.sh [rounds] [frames|startup|idle|all]` takes 5 rounds and `all` by default. `frames` runs every configuration of `scenes.md` and the table once per round on each side, zui's with `zui-bench` as `run.sh` does, and reverses the order of the sides each round. The grid also runs on a fourth side, `tauri-ipc`, which the next section but one describes. `startup` opens the grid pages and the table on each web side, and zui's and gpui's window of each of those scenes, once per round, and measures the time from the launch to the first frame of the scene on screen and the memory of the app's processes once the scene is up. `idle` opens the same apps, all of a round at once, each in a compositor of its own, and counts the wakeups and the CPU time of their threads over one minute in which nothing changes. It prints `uptime` on stderr before and after, and one JSON line per run on stdout.

Every window opens inside an isolated compositor, `tools/compositor/compositor.sh`, one compositor to a run. What each session left, the compositor's log, what the app printed, and a screenshot of each startup scene, is under `WEB_BENCH_STATE`, `.verify/web-bench/<time>` by default.

`bench/summarize.py` reads the lines of `run.sh` only. `web/summarize.py` reads those of `run-web.sh`: a table of the frames with the ratio of each web side to zui, where a value above 1 means zui is faster, a table of the start-up time, the memory and the idle cost of each app, and a table of the ratio of each other app's median to zui's on each of those measures.

### What a web sample holds

A sample starts in the `requestAnimationFrame` callback, before the change, and ends when a message the callback posted to its own window arrives. The browser runs that message after the frame's style, layout, paint and commit, so the sample holds the work of `scenes.md` and leaves out raster and the GPU, which run on other threads. A page also reports the part of the median that its own script took, `script_median_ns`, and the style and layout it forced right after, `layout_median_ns`.

- **Clocks.** Electron serves the pages with the headers of cross-origin isolation, and Chromium then steps `performance.now()` by 5 microseconds. WebKitGTK steps it by a whole millisecond even so. A Tauri frame therefore starts at a random point between two steps of the clock, which makes the step count right on average, and `web/summarize.py` reports the mean of a Tauri run instead of its median, marked with a dagger.
- **The wheel.** A page cannot send itself a wheel event that scrolls. The `scroll` variant and the table set `scrollTop` in the frame's callback instead, and the table's list declares its rows in the same callback, as its scroll handler would. A web sample holds no input dispatch, where zui's does.
- **The window.** The isolated compositor's window is 1280 by 720. A page lays its scene out at 1920 by 1080 and scales it down with a CSS transform to fit, which changes no layout.
- **Raster in WebKitGTK.** Where WebKitGTK rasterizes a frame was not checked. If it paints tiles on its main thread before the message runs, a Tauri sample holds raster that an Electron sample leaves out. The time after style and layout, the frame less `script_median_ns` and `layout_median_ns`, is several times larger in Tauri than in Electron on the grid.

### Tauri with its state in Rust

A Tauri app keeps its state in Rust and sends each change to its page through Tauri's IPC. With `state=rust` in its query, which `run-web.sh` gives the `tauri-ipc` side, the grid page keeps no state of the scene. Every frame it calls the command `grid_advance` of `web/tauri/src/main.rs`, which changes the versions or the scroll offset in Rust as `scenes.md` says and returns what changed as binary 32-bit words, every color for `rebuild` and `text`, one index and color for `one-cell`, and the offset for `scroll`. The page keeps the result as it arrives and puts it in the DOM in the next `requestAnimationFrame` callback, as an app batches its DOM writes.

A sample is the time from the call to the result's arrival, which holds both crossings of the IPC and the work in Rust, plus the time from the start of that callback to the end of its frame. The wait for the display's frame between the two is left out. The line also gives the two parts, `ipc_mean_ns` and `render_mean_ns`, and `ipc_noop_mean_ns`, the round trip of an empty command. A pushed event would cross the IPC once where a command crosses it twice, so the empty round trip says how much of `ipc_mean_ns` is the request. Once the frames are done the page asks Rust for every version and checks its colors against them.

The table has no `tauri-ipc` side: its state is the scroll offset, which the browser keeps.

### Start-up and memory

A startup run sets `WAYLAND_DEBUG=1`, and `web/measure.py` reads the time of each `wl_surface.attach` from the compositor's log. The first frame of a zui window is its first buffer. A web page reports when it built its scene, and its first frame is the first buffer attached after that, since WebKitGTK attaches an empty window first. A gpui window reports when its first frame on screen began to draw, and its first frame is the first buffer attached after that, which is also the first buffer it attaches. The clock starts in `web/session.sh`, just before the app, and leaves out the compositor's start.

The memory is the proportional set size of every process under the app, summed, once the scene is up and the picture has settled. Shared pages count once, divided among the processes that map them. Memory that a GPU driver holds for the app is in neither the proportional nor the resident size.

### Idle

An idle round brings up every app of the round in a compositor of its own, all at once, waits for each scene to settle, and reads the counters of every thread of each app, then reads them again a minute later. A wakeup is a voluntary context switch, which a thread makes each time it sleeps. The CPU time is the sum of each thread's `schedstat`, in nanoseconds. A thread that ended in the minute takes its counts with it.

Each scene has a zui window of its own, `zui/window.zig`, and a gpui window of its own, `gpui/src/window.rs`, each built from its side's headless benchmark, so a ratio of start-up, memory or idle cost sets each web scene and each gpui window against zui's window of the same scene.

### gpui's windows

Start-up and idle open each scene in a window of gpui too, so that a report of start-up, memory or idle puts gpui beside zui. `gpui-bench window grid-small`, `gpui-bench window grid-large` and `gpui-bench window table` show on gpui's Wayland platform the scene that `gpui/src/grid.rs` and `gpui/src/table.rs` build for the headless frames: the grid as its `rebuild` variant lays it out, styled, with every version at 0, and the table at its top. `run-web.sh` builds `gpui/target/release/gpui-bench` with `cargo build --release` before start-up and idle, with the Rust of `RUST_BIN`, which is the 1.100.0 that `gpui/rust-toolchain.toml` pins.

gpui lays a window out at the size and scale its compositor gives, which in the isolated compositor is 1280 by 720 at a scale of 1. A platform that wraps gpui's own, `gpui/src/fit.rs`, tells gpui that each window is 1920 by 1080 at a scale of two thirds, as `zui/fit.zig` tells zui, and passes every other call to gpui's platform and window unchanged. gpui then lays the scene out at the size `scenes.md` gives, and its renderer draws the window's 1280 by 720 device pixels.

Once its first frame is on screen, a gpui window prints what it shows as one line of JSON with the fields of zui's line: the grid's elements, the rectangles of gpui's finished scene, the rows the table's list built for that frame, whether the painted colors are the scene's, the viewport and the scale, and the time its first frame began to draw. `web/measure.py` fails a scene in the wrong colors. The window is built with the benchmark's default features, which turn on gpui's `test-support` so that the window can read its finished scene, as the headless frames do.

- **gpui rounds lengths to device pixels before layout.** At a scale that is not whole, gpui rounds every padding, gap, border and fixed size to whole device pixels before it lays the scene out, halves toward zero (`crates/gpui/src/taffy.rs` at the pinned Zed). At two thirds the small grid's padding and gap of 2 pixels become 1 device pixel where zui draws 1.33, so the last row of the small grid's picture that its cells light is 552, where zui's, Electron's and Tauri's is 602, and the large grid's padding of 1 pixel becomes 1 device pixel where zui draws 0.67, so the large grid's last lit row is 702, where the others' is 669. Every cell is there in its color, in a grid of other proportions.
- **gpui splits a rounded rectangle, and how far depends on the scale.** It paints a cell's background and its border as two quads, and splits a rounded quad into its interior and four strips around it where the interior is not empty, so a styled cell of the small grid is 9 rectangles and a row 5. At two thirds the small grid's finished scene holds 9,250 rectangles, as at a scale of 1, and the large grid's 60,500, 6 to a cell, against 90,500 at a scale of 1, since the large grid's cells are too small for one of their quads to split.
- **gpui draws once before the window has its size.** `App::open_window` draws the scene before it returns, before the compositor has sized the window, and that frame never reaches the screen. The first frame on screen is the next one. The table's list builds 94 rows for it, twice the 45 that show and the 2 more it builds to measure them, and 47 for each frame after it.
