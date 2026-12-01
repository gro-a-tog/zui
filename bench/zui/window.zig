//! Opens a window of one scene of `bench/scenes.md` as the benchmark's web
//! pages show it at start-up: the small or the large grid, styled and laid
//! out as its `rebuild` variant lays it out, with every version at 0, or
//! the table scrolled to its top. The build picks the scene, so that each
//! is a program of its own, and `bench/run-web.sh` measures its start-up,
//! its memory and its idle cost beside the pages.
//!
//! The scene keeps its 1920 by 1080 logical pixels, and the platform of
//! `fit.zig` draws it shrunk to fit the window, as each page's CSS
//! transform does. Once the first frame is up the program prints what the
//! window shows as one line of JSON (`Report.zig`), then sleeps in the loop
//! until the window closes, as an app with nothing to do does. When it
//! closes it logs how often the loop woke.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Native = @import("native");
const build_options = @import("build_options");
const Report = @import("Report.zig");
const fit = @import("fit.zig");
const grid = @import("grid.zig");
const table = @import("table.zig");

/// The scenes that the web pages show at start-up.
const Scene = enum { grid_small, grid_large, table };

const scene = std.meta.stringToEnum(Scene, build_options.scene) orelse
    @compileError("bench/zui/window.zig shows no scene named " ++ build_options.scene);

/// The size `bench/scenes.md` gives every scene.
const design: zui.geometry.Size = .{ .w = 1920, .h = 1080 };

/// The native backend, whose windows lay their scene out at `design`.
const Backend = struct {
    pub const Platform = fit.Platform(Native.Platform, design);
    pub const Renderer = Native.Renderer;
    pub const Text = Native.Text;
};

const App = zui.App(Backend);

const window_options: App.WindowOptions = .{ .title = "zui " ++ build_options.scene, .size = design };

pub fn main(init: std.process.Init) !void {
    switch (scene) {
        .grid_small => try showGrid(init, .small, "small"),
        .grid_large => try showGrid(init, .large, "large"),
        .table => try showTable(init),
    }
}

fn showGrid(init: std.process.Init, size: grid.Grid, name: []const u8) !void {
    const gpa = init.gpa;
    // The window's views read the state until the app closes the window.
    var state: grid.State = try .init(gpa, size, .styled);
    defer state.deinit(gpa);
    var app: App = try .init(gpa, init.io, .{ .app_id = "dev.zui.bench" });
    defer app.deinit();
    defer logStats(&app);
    const window = try app.openWindow(grid.Whole, .{ .state = &state }, window_options);
    if (!try drawFirstFrame(&app)) return;
    const core = &window.content.core;
    try print(init.io, try .ofGrid(gpa, &core.scene, &core.views.items(.tape)[0], &state, name));
    try app.run();
}

fn showTable(init: std.process.Init) !void {
    const gpa = init.gpa;
    var app: App = try .init(gpa, init.io, .{ .app_id = "dev.zui.bench" });
    defer app.deinit();
    defer logStats(&app);
    const window = try app.openWindow(table.Table, .{}, window_options);
    if (!try drawFirstFrame(&app)) return;
    const core = &window.content.core;
    try print(init.io, try .ofTable(gpa, &core.scene, &core.views.items(.tape)[0]));
    try app.run();
}

/// Turns the loop until the window has drawn its first frame, and says
/// whether it did before it closed.
fn drawFirstFrame(app: *App) !bool {
    while (app.stats.frames == 0) {
        if (app.windows.items.len == 0) return false;
        try app.poll(.none);
    }
    return true;
}

fn print(io: Io, report: Report) !void {
    var buffer: [512]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try report.write(&stdout.interface);
    try stdout.interface.flush();
}

fn logStats(app: *const App) void {
    std.log.info("{d} wakeups, {d} events, {d} frames", .{ app.stats.wakeups, app.stats.events, app.stats.frames });
}
