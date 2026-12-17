//! Tests of a rounded clip after its first frame: what it holds stays cut
//! by its curve through a repaint of a look, of a view's body, a scroll, a
//! resize and a change of the window's focus, with and without an effect
//! group around it, as css-backgrounds-3 §corner-clipping asks of every
//! frame and not only of the first. The Matrix client's room is such a
//! sheet, inside a shell that blurs what is behind it, and
//! `.audit/probes/round-clip-repaint/README.md` says what lost its curve.
//!
//! Modelled on `round_clip_test.zig`, which declares a rounded clip and
//! reads the pixels the software renderer drew.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const paper: Color = .rgb(0x202020);
const lit: Color = .rgb(0x404040);
const green: Color = .rgb(0x00a000);
const frost = [_]style.Filter{.{ .blur = 2 }};

/// What the foot paints, which a test changes and then runs the body of
/// `Room` again.
var foot_color: Color = paper;

/// A list that scrolls, in a positioned frame, painted to its edges, as
/// the client's timeline is.
const Timeline = struct {
    pub const Props = struct {};

    pub fn render(_: *Timeline, ui: *Ui, _: Props) !void {
        const frame = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(frame);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .background = paper });
        ui.styleScrollbar(.{ .width = .none });
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = paper, .hover = .{ .background = lit } }));
        ui.close(list);
    }
};

/// A sheet rounded by 16 that clips the timeline and a foot, 10 in from
/// the window's edges and as large as the window leaves it, inside a shell
/// that, with `glass`, blurs what is behind it, as the client's does. With
/// `nested`, the foot is a clip of its own rounded by 8 at its top-left
/// corner, which a green child fills.
const Room = struct {
    pub const Props = struct { glass: bool = false, nested: bool = false };

    pub fn render(_: *Room, ui: *Ui, props: Props) !void {
        const shell = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .backdrop_filter = if (props.glass) &frost else &.{} });
        defer ui.close(shell);
        const sheet = ui.open(.{ .id = .named("sheet"), .width = .fill, .height = .fill, .clip = true, .radius = .all(16), .background = paper });
        defer ui.close(sheet);
        _ = ui.mount(Timeline, .{}, .{ .id = .named("timeline"), .width = .fill, .height = .fill });
        const foot = ui.open(.{ .id = .named("foot"), .width = .fill, .height = .{ .fixed = 20 }, .clip = props.nested, .radius = if (props.nested) .{ .top_left = 8 } else .{}, .background = if (props.nested) .transparent else foot_color, .hover = .{ .background = lit } });
        defer ui.close(foot);
        if (props.nested) ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = green }));
    }
};

fn expectPixel(window: *Window, x: usize, y: usize, expected: Color) !void {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    const actual: [4]u8 = bytes.*;
    const wanted: [4]u8 = .{ expected.r, expected.g, expected.b, expected.a };
    for (wanted, actual) |want, got| {
        if (@max(want, got) - @min(want, got) > 2) {
            std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, wanted, actual });
            return error.TestExpectedEqual;
        }
    }
}

/// The four corners of the sheet, which spans the window but 10 at each
/// edge, show the page.
fn expectRound(window: *Window) !void {
    const w: usize = @intFromFloat(window.core.scene.viewport.w);
    const h: usize = @intFromFloat(window.core.scene.viewport.h);
    try expectPixel(window, 11, 11, white);
    try expectPixel(window, w - 12, 11, white);
    try expectPixel(window, w - 12, h - 12, white);
    try expectPixel(window, 11, h - 12, white);
}

fn open(props: Room.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Room, props, .{ .size = .{ .w = 100, .h = 100 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

test "a rounded clip keeps its curve through a hover, a focus change and a scroll" {
    for ([_]bool{ false, true }) |glass| {
        var window = try open(.{ .glass = glass });
        defer window.deinit();
        try expectRound(&window);
        try window.dispatch(.{ .focus = true });
        try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 20 } });
        try window.frame();
        try expectPixel(&window, 40, 20, lit);
        try expectRound(&window);
        try window.dispatch(.{ .scroll = .{ .position = .{ .x = 40, .y = 20 }, .delta = .{ .y = 10 } } });
        try window.frame();
        try testing.expect(window.core.scene.extras.curves);
        try expectRound(&window);
    }
}

test "a rounded clip keeps its curve when the body of its view runs again" {
    for ([_]bool{ false, true }) |glass| {
        foot_color = paper;
        defer foot_color = paper;
        var window = try open(.{ .glass = glass });
        defer window.deinit();
        foot_color = green;
        window.invalidate();
        try window.frame();
        try expectPixel(&window, 50, 80, green);
        try expectRound(&window);
    }
}

test "a rounded clip keeps its curve through a resize" {
    for ([_]bool{ false, true }) |glass| {
        var window = try open(.{ .glass = glass });
        defer window.deinit();
        try window.resize(.{ .w = 130, .h = 120 }, 1);
        try window.frame();
        try expectPixel(&window, 65, 40, paper);
        try expectRound(&window);
    }
}

test "a rounded clip inside another keeps both curves through a look over the inner one" {
    for ([_]bool{ false, true }) |glass| {
        var window = try open(.{ .glass = glass, .nested = true });
        defer window.deinit();
        // The foot is 20 high at the bottom of the sheet, from 70 to 90,
        // and its own curve cuts its green child at its top-left corner,
        // where the sheet's paper shows.
        try expectPixel(&window, 11, 71, paper);
        try expectPixel(&window, 50, 80, green);
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 80 } });
        try window.frame();
        try expectPixel(&window, 11, 71, paper);
        try expectPixel(&window, 50, 80, green);
        try expectRound(&window);
    }
}
