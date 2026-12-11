//! Opens one window of animated pictures: `examples/animated.gif` as it
//! plays, the same file held on its first frame, the file drawn small, at
//! a level of its mipmap, and the file as the background of a box, from a
//! sheet's `url()`. They stand in a page that scrolls, above a tall band,
//! so that a scroll moves them out of the window, where they stop.
//!
//! The file's frames each show a field of another hue, a white bar that
//! moves down and a dark disc that moves across, so two pictures of the
//! window taken apart differ.
//!
//! The body logs each time it runs: once for the first frame, which shows
//! "loading", and once more when the file is decoded. When the window
//! closes the example logs how often the app woke, how many frames it drew
//! and how many bodies it ran, which shows that the pictures' frames ran
//! none.
//!
//! Run it from the repository's root, since the sheet names the file by
//! its path from there.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

/// Gives a box the file as a background that repeats, four tiles of 64 by
/// 64.
const sheet =
    \\.backed { width: 128px; height: 128px; background-image: url(examples/animated.gif); background-size: 64px 64px }
;

const file = @embedFile("animated.gif");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.animated" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts, {d} segments painted", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        app.stats.segments_painted,
    });
    const window = try app.openWindow(Gallery, .{}, .{ .title = "zui animated pictures", .size = .{ .w = 720, .h = 320 } });
    try window.content.setSheet(sheet, null);
    try app.run();
}

const page: Color = .rgb(0x1e222a);
const tile: Color = .rgb(0x2c313a);
const ink: Color = .rgb(0xabb2bf);

/// The window: a row of the file in each way of showing it, and a band
/// under it that is taller than the window.
const Gallery = struct {
    runs: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Gallery, ui: *zui.Ui, _: Props) !void {
        self.runs += 1;
        std.log.info("the body ran {d} times", .{self.runs});
        const root = ui.scroll(.{ .id = .named("page"), .width = .fill, .height = .fill, .padding = .all(20), .gap = 16, .background = page });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 14 });
        {
            const row = ui.open(.{ .direction = .row, .gap = 12 });
            defer ui.close(row);
            const large: zui.style.Box = .{ .width = .{ .fixed = 128 }, .height = .{ .fixed = 128 }, .background = tile };
            labelled(ui, "plays", large, .{});
            labelled(ui, "still", large, .{ .is_still = true });
            labelled(ui, "small, a mipmap level", .{ .width = .{ .fixed = 24 }, .height = .{ .fixed = 24 }, .background = tile }, .{});
            {
                const cell = ui.open(.{ .gap = 6 });
                defer ui.close(cell);
                ui.close(ui.open(.{ .classes = &.{.named("backed")} }));
                ui.write("a sheet's background", .{});
            }
        }
        ui.write("Scroll down, and the pictures stop while they are out of the window.", .{});
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 1200 }, .background = tile }));
    }
};

/// The file in `box` as `look` says, or "loading" in its place, with
/// `label` under it.
fn labelled(ui: *zui.Ui, label: []const u8, box: zui.style.Box, look: zui.image.Look) void {
    const cell = ui.open(.{ .id = .index(std.hash.Wyhash.hash(0, label)), .gap = 6 });
    defer ui.close(cell);
    switch (ui.image(.{ .bytes = file }, box, look)) {
        .shown => {},
        .loading, .failed => {
            var stand_in = box;
            stand_in.align_main = .center;
            stand_in.align_cross = .center;
            const node = ui.open(stand_in);
            defer ui.close(node);
            ui.write("loading", .{});
        },
    }
    ui.write(label, .{});
}
