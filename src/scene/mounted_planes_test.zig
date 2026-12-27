//! Tests of a view mounted inside a plane of another view: what changes in it
//! shows, and its own planes draw flat into the plane around it.

const std = @import("std");
const Software = @import("../software/Renderer.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const examples = @import("../css/cascade/examples.zig");
const motion_examples = @import("../css/cascade/motion_examples.zig");
const geometry = @import("../geometry.zig");

const testing = std.testing;

/// A box, and in it a view of one box in a box.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const holder = ui.open(.{ .classes = examples.classes(&.{"holder"}) });
        defer ui.close(holder);
        _ = ui.mount(Held, .{}, .{});
    }

    const Held = struct {
        pub const Props = struct {};

        pub fn render(_: *Held, ui: *Ui, _: Held.Props) !void {
            const outer = ui.open(.{ .classes = examples.classes(&.{"outer"}) });
            defer ui.close(outer);
            ui.close(ui.open(.{ .classes = examples.classes(&.{"inner"}) }));
        }
    };

    /// The inner box is 12 by 12 from (29, 29).
    const sheet =
        \\.page { width: 120px; height: 100px; padding: 20px; background-color: #ffffff }
        \\.holder { width: 60px; height: 40px; padding: 5px; background-color: #c0c0c0; transform: translateZ(1px) }
        \\.outer { width: 40px; height: 24px; padding: 4px; background-color: #0000ff }
        \\.inner { width: 12px; height: 12px; background-color: #ff0000 }
        \\
    ;

    fn open(rules: []const u8, buffer: []u8, gpa: std.mem.Allocator) !TestWindow {
        return .init(gpa, testing.io, Page, .{}, .{ .sheet = try std.mem.print(buffer, "{s}{s}", .{ sheet, rules }), .has_damage = true, .size = .{ .w = 120, .h = 100 } });
    }
};

/// Two pictures of a window, one drawn from its damage alone.
const Pictures = struct {
    partial: Software,
    whole: Software,

    fn init(window: *TestWindow) !Pictures {
        const size = window.core.scene.pixelSize();
        var partial: Software = try .init(testing.allocator, testing.io, .headless, size);
        errdefer partial.deinit();
        var pictures: Pictures = .{ .partial = partial, .whole = try .init(testing.allocator, testing.io, .headless, size) };
        errdefer pictures.deinit();
        try pictures.draw(window);
        return pictures;
    }

    fn deinit(pictures: *Pictures) void {
        pictures.partial.deinit();
        pictures.whole.deinit();
    }

    /// Fails unless both show the same.
    fn draw(pictures: *Pictures, window: *TestWindow) !void {
        try motion_examples.expectSamePicture(window, &pictures.partial, &pictures.whole);
    }

    fn drawAt(pictures: *Pictures, window: *TestWindow, milliseconds: i96) !void {
        try window.runTimers(.fromNanoseconds(milliseconds * std.time.ns_per_ms));
        try window.runFrameTimers();
        try pictures.draw(window);
    }

    fn expectColor(pictures: *const Pictures, x: usize, y: usize, color: u24) !void {
        const got = pictures.whole.pixels()[(y * pictures.whole.size[0] + x) * 4 ..][0..3];
        try testing.expectEqual(color, std.mem.readInt(u24, got, .big));
    }
};

test "a view in a plane shows what a hover changes, its own planes too, and damages it" {
    const Case = struct {
        rules: []const u8,
        /// Where the pointer goes.
        over: geometry.Point = .{ .x = 34, .y = 34 },
        /// The pixel to look at, and its color at rest and under the pointer.
        x: usize = 34,
        y: usize = 34,
        rest: u24 = 0xff0000,
        hovered: u24 = 0x00ff00,
    };
    const green = ".inner:hover { background-color: #00ff00 } ";
    for ([_]Case{
        .{ .rules = green },
        .{ .rules = green ++ ".inner { transition: background-color 100ms linear }" },
        .{ .rules = ".outer:hover .inner { width: 20px }", .x = 45, .rest = 0x0000ff, .hovered = 0xff0000 },
        // Past the edge of the view, and of the box whose plane holds it.
        .{ .rules = green ++ ".inner { margin-left: 70px; flex-shrink: 0 }", .over = .{ .x = 104, .y = 34 }, .x = 104 },
        .{ .rules = ".inner { box-shadow: 0 0 0 0 #00ff00; transition: box-shadow 100ms linear } .inner:hover { box-shadow: 70px 0 0 0 #00ff00 }", .x = 104, .rest = 0xffffff },
        .{ .rules = ".inner:hover { box-shadow: 70px 0 0 0 #00ff00 }", .x = 104, .rest = 0xffffff },
        .{ .rules = green ++ ".inner { transform: translateZ(1px) }" },
        .{ .rules = green ++ ".inner { transform: translate(20px, 0) }", .over = .{ .x = 54, .y = 34 }, .x = 54 },
        .{ .rules = ".outer:hover .inner { transform: translateX(20px) }", .x = 54, .rest = 0x0000ff, .hovered = 0xff0000 },
        .{ .rules = ".inner { transition: transform 100ms linear } .outer:hover .inner { transform: translateX(20px) }", .x = 54, .rest = 0x0000ff, .hovered = 0xff0000 },
        // A plane in a plane of the view, and one that shows its back.
        .{ .rules = green ++ ".outer { transform: translateX(2px); transform-style: preserve-3d } .inner { transform: translateX(2px) }" },
        .{ .rules = ".inner { transform: rotateY(180deg) } .outer:hover .inner { backface-visibility: hidden }", .hovered = 0x0000ff },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        var buffer: [1024]u8 = undefined;
        var window: TestWindow = try Page.open(case.rules, &buffer, testing.allocator);
        defer window.deinit();
        var pictures: Pictures = try .init(&window);
        defer pictures.deinit();
        try pictures.expectColor(case.x, case.y, case.rest);
        for ([_]geometry.Point{ case.over, .{ .x = 10, .y = 90 } }, [_]u24{ case.hovered, case.rest }, [_]i96{ 0, 200 }) |point, color, start| {
            try window.dispatch(.{ .pointer_move = point });
            for ([_]i96{ 0, 40, 100 }) |after| try pictures.drawAt(&window, start + after);
            try pictures.expectColor(case.x, case.y, color);
        }
    }
}

test "a view in a plane shows where it scrolled to" {
    var buffer: [1024]u8 = undefined;
    var window: TestWindow = try Page.open(".outer { overflow: scroll } .inner { margin-bottom: 40px; flex-shrink: 0 }", &buffer, testing.allocator);
    defer window.deinit();
    var pictures: Pictures = try .init(&window);
    defer pictures.deinit();
    try pictures.expectColor(34, 39, 0xff0000);
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 34, .y = 34 }, .delta = .{ .y = 6 } } });
    try pictures.drawAt(&window, 0);
    try testing.expectEqual(0, window.core.stats.segments_painted);
    try pictures.expectColor(34, 30, 0xff0000);
    try pictures.expectColor(34, 39, 0x0000ff);
}

test "a warm frame of a view in a plane allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var buffer: [1024]u8 = undefined;
    var window: TestWindow = try Page.open(".inner { transition: transform 100ms linear } .inner:hover { transform: translateX(5px); background-color: #00ff00 }", &buffer, failing.allocator());
    defer window.deinit();
    var allocated_bytes: usize = 0;
    for (0..12) |round| {
        if (round == 4) allocated_bytes = failing.allocated_bytes;
        try window.dispatch(.{ .pointer_move = .{ .x = if (round % 2 == 0) 36 else 100, .y = 34 } });
        for (0..5) |turn| {
            try window.runTimers(.fromNanoseconds(@intCast((round * 200 + turn * 40) * std.time.ns_per_ms)));
            try window.runFrameTimers();
            try window.frame();
        }
    }
    try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
}

test "a view that is gone takes its planes with it, and what they showed" {
    const Room = struct {
        pub const Props = struct { is_open: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const room = ui.open(.{ .width = .{ .grow = 1 }, .height = .{ .grow = 1 }, .background = .rgb(0xffffff) });
            defer ui.close(room);
            if (props.is_open.*) _ = ui.mount(Page, .{}, .{});
        }
    };
    var is_open = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Room, .{ .is_open = &is_open }, .{
        .sheet = Page.sheet ++ ".holder { overflow: hidden }",
        .has_damage = true,
        .size = .{ .w = 120, .h = 100 },
    });
    defer window.deinit();
    var pictures: Pictures = try .init(&window);
    defer pictures.deinit();
    try pictures.expectColor(34, 34, 0xff0000);
    for ([_]bool{ false, true, false }) |opens| {
        is_open = opens;
        window.invalidate();
        try pictures.drawAt(&window, 0);
        try pictures.expectColor(34, 34, if (opens) 0xff0000 else 0xffffff);
        for (window.core.scene.spatial.items) |spatial| if (!opens) try testing.expectEqual(0, spatial.planes.items.len);
    }
}
