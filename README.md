# zui

A user interface library for Zig that draws on the GPU. You declare
elements with plain Zig calls and style them with CSS. zui reruns and
repaints only the parts of the interface that changed.

From [gpui](https://github.com/zed-industries/zed/tree/main/crates/gpui),
the UI framework of the Zed editor, zui takes views whose state outlives
the frame, a retained GPU scene drawn with signed-distance shaders, and
layout and shaped text cached between frames. From
[dvui](https://github.com/david-vanderson/dvui) it takes the immediate-mode
way of declaring a frame: plain function calls with struct-literal options,
scopes closed with `defer`, input reported by return values, and a backend
chosen at compile time.

## How it works

- **Views.** A view is a struct whose fields are state that zui keeps.
  `Props` is what its parent passes it, and `render` declares its elements
  and handles their input in the same code.
- **Work follows what changed.** A view's `render` runs only when the hash
  of its props changes, or when an input event, a timer or a wake from
  another thread targets it or a descendant. Hover and focus styles,
  scrolling, transitions and animations run no app code. Each view paints
  into its own segment of the scene, which stays on the GPU until it
  changes.
- **Immediate or retained.** An immediate-mode program is one view that
  calls `window.invalidate()` when its state changes. A retained program
  splits its tree into views, and zui skips each view whose props did not
  change. Both use the same API.
- **Styling.** An element takes its style from fields set in Zig, from
  classes of a stylesheet parsed at compile time, or from a stylesheet
  loaded at run time with the full cascade. The CSS engine follows the W3C
  specifications and aims to cover all of CSS that applies to an interface
  without HTML.

## Platforms

zui runs on Linux under Wayland and draws with Vulkan 1.3. A window draws
its first frames on the CPU while the Vulkan driver loads, then the GPU
takes over. X11, macOS, Windows and an OpenGL renderer are planned and not
yet written. Until the OpenGL renderer exists, a machine without a Vulkan
1.3 device cannot run a zui window: the program exits with an error after
the first frames.

## Requirements

- zui follows Zig master. This version is tested with 0.18.0-dev.2036
  ([x86_64 Linux](https://ziglang.org/builds/zig-x86_64-linux-0.18.0-dev.2036+f914f9f60.tar.xz)),
  the newest build on ziglang.org on 2026-12-29, and needs that build or a
  newer one.
- The development files of Wayland, wayland-protocols, xkbcommon, the
  Vulkan loader, Fontconfig, FreeType and HarfBuzz, and `pkg-config`.
- With `-Dvideo`, libpipewire-0.3 from PipeWire 1.4 or newer. FFmpeg is
  built from source.

The `zui` module is pure Zig and links nothing. Only the `native` backend
module links the system libraries, so a test or a custom backend needs
none of them.

## Install

```sh
zig fetch --save git+https://github.com/gro-a-tog/zui#<commit>
```

```zig
// build.zig
const zui_dep = b.dependency("zui", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zui", zui_dep.module("zui"));
exe.root_module.addImport("native", zui_dep.module("native"));
```

Build options go in the same call, such as `.video = true`.

## Usage

```zig
const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const Counter = struct {
    count: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Counter, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 12, .background = .rgb(0xffffff) });
        defer ui.close(root);
        ui.print("Clicked {d} times", .{self.count}, .{ .size = 18 });

        const button = ui.open(.{
            .id = .named("increment"),
            .padding = .symmetric(16, 8),
            .radius = .all(6),
            .background = .rgb(0x3e63dd),
            .hover = .{ .background = .rgb(0x30a46c) },
            .clickable = true,
            .focusable = true,
        });
        defer ui.close(button);
        ui.describe(button, .{ .role = .button });
        ui.write("Increment", .{ .color = .rgb(0xffffff) });
        if (ui.wasClicked(button)) self.count += 1;
    }
};

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "com.example.counter" });
    defer app.deinit();
    _ = try app.openWindow(Counter, .{}, .{ .title = "Counter" });
    try app.run();
}
```

The hover color is data, so the pointer moving over the button runs no
`render`. To style a window from CSS instead, call
`try window.content.setSheet(@embedFile("app.css"), null)` on the window
that `openWindow` returns, and give elements classes with
`.classes = &.{.named("card")}`.

`examples/` holds about 50 programs, among them a table of 100,000 rows, a
notes app, a video player and menus. `zig build example-<name>` builds one.

## Features

- **Layout.** Block and inline flow, flexbox with wrapping, grid, tables,
  columns, ruby, positioning, anchor positioning, floats whose lines follow
  a shape (`shape-outside`, `shape-margin` and `shape-image-threshold`), and
  stacking contexts.
- **CSS.** Syntax Level 3 and Selectors Level 4, the cascade with layers,
  inheritance, custom properties and `calc()`, media and container queries,
  pseudo-elements, `@font-face`, transitions, and `@keyframes` animations
  that follow the clock, a scroll area or the pointer
  (`animation-timeline`).
- **Paint.** Backgrounds with images and gradients, every border style,
  `corner-shape` and `border-shape`, shadows, 2D and 3D transforms,
  filters, `backdrop-filter`, clipping, masks and blend modes.
- **Text.** Shaping with HarfBuzz, font matching with Fontconfig, and
  glyphs from FreeType in a GPU atlas. Unicode line breaking and
  bidirectional text, and `hyphens: auto` through
  [hyphenz](https://github.com/gro-a-tog/hyphenz). The Inter typeface is
  built in, so text draws when no installed font matches.
- **Images.** PNG, JPEG, GIF, WebP and the other formats
  [zigimg](https://github.com/gro-a-tog/zigimg) reads, decoded without
  blocking a frame, with animated GIF and APNG. SVG icons become TinyVG at
  build time, a program's own through `Icons` in zui's `build.zig`, and
  code can build vector paths.
- **Video.** With `-Dvideo`, a player that decodes with FFmpeg, plays sound
  through PipeWire, and has controls a sheet can style.
- **Input and editing.** Pointer, touchpad and keyboard, focus and Tab
  order, shortcuts, drag and drop, text fields and areas, selection, the
  clipboard, and input methods.
- **Scrolling and overlays.** Kinetic scrolling, virtual lists of fixed or
  measured row heights, menus, popovers, tooltips and modal dialogs.
- **Accessibility.** An AT-SPI2 provider written in Zig, so a screen
  reader such as Orca can read a window and press its buttons.
- **Desktop.** The user's color scheme, accent color, contrast and
  reduced-motion setting, file dialogs and links through the XDG desktop
  portal, notifications, and secrets in the Secret Service.
- **Threads and windows.** Several windows per app, timers, and work on
  other threads through `std.Io` that wakes the view it updates.
- **Tools.** `zui.testing.Harness` drives the real frame pipeline with no
  display. There is also a CPU renderer, an inspector that shows why an
  element looks as it does, a frame-cost overlay on Ctrl+Shift+F12, and
  Tracy profiling.

## Build and test

| Command | What it does |
|---|---|
| `zig build test` | Runs the tests that need no display, GPU or system service. |
| `zig build lint` | Runs zlinter with std's naming conventions, and the repository's own checks. |
| `zig build example-<name>` | Builds `examples/<name>.zig` into `zig-out/bin`. |
| `zig build programs` | Compiles every program that a step installs, without writing binaries. |
| `zig build test-vulkan`, `test-wayland`, `test-text-stack` | Run the tests that need a GPU, a Wayland display or the system libraries. `zig build --help` lists the rest. |
| `zig build reftest` | Compares zui's rendering of each page in `tests/reftest/` with WebKitGTK's. |
| `zig build wpt` | Runs the CSS tests of web-platform-tests that compare pictures or positions or that crashed a browser, and fails on a crash or on a test that passed before. |
| `zig build bench` | Builds the benchmark program `zui-bench` in release mode. |
| `zig build bench-check` | Fails when a benchmark scene costs over 0.1% more instructions per frame than `bench/baseline.zon`. |

| Option | Default | What it does |
|---|---|---|
| `-Dvideo` | off | Enables `zui.video`. Fetches and builds FFmpeg and links PipeWire. |
| `-Dvideo-sound` | on | With `-Dvideo`, plays sound through PipeWire. `false` plays video silently and links no PipeWire. |
| `-Dhyphenation=<tag>` | `en-us`, `en-gb` | The languages whose hyphenation patterns are embedded. Repeat it, give `all`, or leave it empty for none. |
| `-Dtracy` | off | Links the Tracy 0.13.1 profiler client. |
| `-Dstale-check` | off | After each frame, runs every view the frame skipped and reports one whose output would differ, such as a view that reads through a pointer with no revision in its props. |
| `-Dhang-monitor` | on in debug builds | Reports a frame that blocks the main loop too long. |
| `-Dstrip` | by mode | Omits debug information from every program a step installs. |
| `-Dtest-filter` | none | Runs only the tests that match. May be repeated. |

## Performance

On 2026-12-02 a notes app, written once in CSS, started five times each on
zui, gpui, Tauri and Electron:

| Median of five | zui | gpui | Tauri | Electron |
|---|---|---|---|---|
| First frame, ms | 59.7 | 287.8 | 277.4 | 395.1 |
| Resident memory, MiB | 144 | 159 | 324 | 756 |
| Wakeups in an idle minute | 26 | 6,959 | 1,651 | 27,360 |

All were release builds in a headless compositor at 1280 by 720, on a
32-core machine with an RTX 2060.
[bench/results/2026-12-02-startup.md](bench/results/2026-12-02-startup.md)
has the ranges and versions. On the benchmark's grid of 10,100 flat
rectangles whose colors all change every frame, zui built a frame in
0.255 ms of CPU time and gpui in 23.9 ms, medians of five interleaved
rounds, as [bench/results/2026-12-01-gpui.md](bench/results/2026-12-01-gpui.md)
records. [bench/README.md](bench/README.md) explains the method.

## Status

zui is at version 0.0.0, and its API still changes. The roadmap's phases
up to threads, several windows and accessibility are done, and so are its
CSS milestones. `tests/wpt/passes.txt` lists over 16,500 CSS tests of
web-platform-tests that zui passes. Other platforms come next. zui has
no C API, and none is planned. The video player has no HDR tone mapping,
subtitles or deinterlacing yet. The first application built on zui is
[Akroma](https://github.com/gro-a-tog/akroma), a Matrix client.

[docs/design.md](docs/design.md) explains the design and its tradeoffs, and
[docs/roadmap.md](docs/roadmap.md) has the plan.

## License

MIT. See [LICENSE](LICENSE).

Programs that use the native backend embed the Inter typeface, under the
SIL Open Font License 1.1. A build with `-Dvideo` links FFmpeg, under the
LGPL 2.1 or later. Each language's hyphenation patterns carry their own
license, which hyphenz lists. The default English ones are permissive.
