//! Opens the small grid of `bench/scenes.md` in a window, styled and with a
//! view for each row as its `one-cell` variant lays it out, and changes one
//! cell at each click of the pointer's left button: the next cell in order
//! takes its next version, and so its next color. gpui's window of the same
//! scene is `gpui-bench click` (`bench/gpui/src/click.rs`), and
//! `bench/latency.py` times the time from the release of a button to the
//! frame that shows the change reaching the screen on both.
//!
//! The scene keeps its 1920 by 1080 logical pixels, and the platform of
//! `fit.zig` draws it shrunk to fit the window, as `window.zig` does. Once
//! the first frame is up the program prints `ready` on a line of its own,
//! then sleeps in the loop until the window closes.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Native = @import("native");
const fit = @import("fit.zig");
const grid = @import("grid.zig");

/// The size `bench/scenes.md` gives every scene.
const design: zui.geometry.Size = .{ .w = 1920, .h = 1080 };

/// The native backend, whose windows lay their scene out at `design`.
const Backend = struct {
    pub const Platform = fit.Platform(Native.Platform, design);
    pub const Renderer = Native.Renderer;
    pub const Text = Native.Text;
};

const App = zui.App(Backend);

/// The root: the rows of `grid.ByRow`, and a click anywhere on them
/// changes the next cell.
const Clicks = struct {
    clicks: usize = 0,

    pub const Props = struct { state: *grid.State };

    pub fn render(clicks: *Clicks, ui: *zui.Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{
            .id = .named("clicks"),
            .width = .fill,
            .height = .fill,
            .padding = .all(state.grid.root_pad),
            .gap = state.grid.gap,
            .clickable = true,
        });
        defer ui.close(root);
        if (ui.wasClicked(root)) {
            clicks.clicks += 1;
            state.advance(.one_cell, clicks.clicks);
        }
        for (state.revisions, 0..) |revision, row| {
            _ = ui.mount(grid.Row, .{ .state = state, .row = @intCast(row), .revision = revision }, .{ .id = .index(row), .width = .fill });
        }
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    // The window's views read the state until the app closes the window.
    var state: grid.State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    var app: App = try .init(gpa, init.io, .{ .app_id = "dev.zui.bench" });
    defer app.deinit();
    _ = try app.openWindow(Clicks, .{ .state = &state }, .{ .title = "zui click", .size = design });
    while (app.stats.frames == 0) {
        if (app.windows.items.len == 0) return;
        try app.poll(.none);
    }
    var buffer: [16]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buffer);
    try stdout.interface.writeAll("ready\n");
    try stdout.interface.flush();
    try app.run();
}
