//! Motions of the colors of a border's sides, each of which css-backgrounds-3
//! §border-color gives by itself.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const arrive = @import("shadow_motion_examples.zig").arrive;
const Color = geometry.Color;
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;

/// What an element shows at a quarter, a half and three quarters of a motion.
/// `shows` is what WebKitGTK shows: the red, the green, the blue and the alpha of
/// each side that has a width, from the top one on, and 0 for one that has none.
const Case = struct {
    own: []const u8,
    /// What it declares next, after its transition took it in.
    next: []const u8 = "",
    /// The keyframes of an animation, and of one over that.
    frames: []const u8 = "",
    second: []const u8 = "",
    /// What `@starting-style` declares.
    start: []const u8 = "",
    shows: [3][4]u32,
};

const cases = [_]Case{
    // One color goes to four, four to one, and four to four.
    .{ .own = "border: 2px solid #ff0000; transition: all 1s linear", .next = "border-color: #00ff00 #0000ff #ffff00 #000000", .shows = .{ .{ 0xbf4000ff, 0xbf0040ff, 0xff4000ff, 0xbf0000ff }, .{ 0x808000ff, 0x800080ff, 0xff8000ff, 0x800000ff }, .{ 0x40bf00ff, 0x4000bfff, 0xffbf00ff, 0x400000ff } } },
    .{ .own = "border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; transition: all 1s linear", .next = "border-color: #ff0000", .shows = .{ .{ 0x40bf00ff, 0x4000bfff, 0xffbf00ff, 0x400000ff }, .{ 0x808000ff, 0x800080ff, 0xff8000ff, 0x800000ff }, .{ 0xbf4000ff, 0xbf0040ff, 0xff4000ff, 0xbf0000ff } } },
    .{ .own = "border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; transition: border-color 1s linear", .next = "border-color: #000000 #ffff00 #0000ff #00ff00", .shows = .{ .{ 0x00bf00ff, 0x4040bfff, 0xbfbf40ff, 0x004000ff }, .{ 0x008000ff, 0x808080ff, 0x808080ff, 0x008000ff }, .{ 0x004000ff, 0xbfbf40ff, 0x4040bfff, 0x00bf00ff } } },
    // The underline of a tab, alone and beside a border of another color.
    .{ .own = "border: 0px solid; border-bottom: 2px solid transparent; transition: border-bottom-color 1s linear", .next = "border-bottom-color: #0080ff", .shows = .{ .{ 0x00000000, 0x00000000, 0x0080ff40, 0x00000000 }, .{ 0x00000000, 0x00000000, 0x0080ff80, 0x00000000 }, .{ 0x00000000, 0x00000000, 0x0080ffbf, 0x00000000 } } },
    .{ .own = "border: 1px solid #808080; border-bottom: 2px solid transparent; transition: border-bottom-color 1s linear", .next = "border-bottom-color: #0080ff", .shows = .{ .{ 0x808080ff, 0x808080ff, 0x0080ff40, 0x808080ff }, .{ 0x808080ff, 0x808080ff, 0x0080ff80, 0x808080ff }, .{ 0x808080ff, 0x808080ff, 0x0080ffbf, 0x808080ff } } },
    .{ .own = "border: 1px solid #808080; transition: border 1s linear", .next = "border-left-color: #0080ff", .shows = .{ .{ 0x808080ff, 0x808080ff, 0x808080ff, 0x6080a0ff }, .{ 0x808080ff, 0x808080ff, 0x808080ff, 0x4080c0ff }, .{ 0x808080ff, 0x808080ff, 0x808080ff, 0x2080dfff } } },
    .{ .own = "border: 1px solid #808080; transition: border-left-color 1s linear, border-right 1s linear", .next = "border-inline-start-color: #0080ff; border-inline-end-color: rgb(0 0 0 / 50%)", .shows = .{ .{ 0x808080ff, 0x6e6e6edf, 0x808080ff, 0x6080a0ff }, .{ 0x808080ff, 0x555555c0, 0x808080ff, 0x4080c0ff }, .{ 0x808080ff, 0x333333a0, 0x808080ff, 0x2080dfff } } },
    .{ .own = "color: #ff0000; border: 1px solid #808080; border-top-color: currentcolor; transition: border-color 1s linear", .next = "border-top-color: #0000ff", .shows = .{ .{ 0xbf0040ff, 0x808080ff, 0x808080ff, 0x808080ff }, .{ 0x800080ff, 0x808080ff, 0x808080ff, 0x808080ff }, .{ 0x4000bfff, 0x808080ff, 0x808080ff, 0x808080ff } } },
    // Keyframes of one side leave the others to the element.
    .{ .own = "border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-top-color: #ff0000 } to { border-top-color: #0000ff }", .shows = .{ .{ 0xbf0040ff, 0x808080ff, 0x808080ff, 0x808080ff }, .{ 0x800080ff, 0x808080ff, 0x808080ff, 0x808080ff }, .{ 0x4000bfff, 0x808080ff, 0x808080ff, 0x808080ff } } },
    .{ .own = "border: 2px solid #808080; animation: first 1s linear", .frames = "to { border-bottom-color: #0000ff }", .shows = .{ .{ 0x808080ff, 0x808080ff, 0x6060a0ff, 0x808080ff }, .{ 0x808080ff, 0x808080ff, 0x4040c0ff, 0x808080ff }, .{ 0x808080ff, 0x808080ff, 0x2020dfff, 0x808080ff } } },
    .{ .own = "border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; animation: first 1s linear", .frames = "to { border-left-color: #ffffff }", .shows = .{ .{ 0x00ff00ff, 0x0000ffff, 0xffff00ff, 0x404040ff }, .{ 0x00ff00ff, 0x0000ffff, 0xffff00ff, 0x808080ff }, .{ 0x00ff00ff, 0x0000ffff, 0xffff00ff, 0xbfbfbfff } } },
    .{ .own = "border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; animation: first 1s linear", .frames = "to { border-color: #ff0000 }", .shows = .{ .{ 0x40bf00ff, 0x4000bfff, 0xffbf00ff, 0x400000ff }, .{ 0x808000ff, 0x800080ff, 0xff8000ff, 0x800000ff }, .{ 0xbf4000ff, 0xbf0040ff, 0xff4000ff, 0xbf0000ff } } },
    .{ .own = "border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; animation: first 1s linear", .frames = "from { border-color: #ff0000 } to { border-color: #ffffff }", .shows = .{ .{ 0xff4040ff, 0xff4040ff, 0xff4040ff, 0xff4040ff }, .{ 0xff8080ff, 0xff8080ff, 0xff8080ff, 0xff8080ff }, .{ 0xffbfbfff, 0xffbfbfff, 0xffbfbfff, 0xffbfbfff } } },
    .{ .own = "border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-color: #ff0000 #00ff00 #0000ff #000000 } to { border-color: #ffffff }", .shows = .{ .{ 0xff4040ff, 0x40ff40ff, 0x4040ffff, 0x404040ff }, .{ 0xff8080ff, 0x80ff80ff, 0x8080ffff, 0x808080ff }, .{ 0xffbfbfff, 0xbfffbfff, 0xbfbfffff, 0xbfbfbfff } } },
    .{ .own = "border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-color: #ff0000; border-right-color: #00ff00 } 50% { border-top-color: #0000ff } to { border-color: #ffffff; border-left: 2px solid #000000 }", .shows = .{ .{ 0x800080ff, 0x40ff40ff, 0xff4040ff, 0xbf0000ff }, .{ 0x0000ffff, 0x80ff80ff, 0xff8080ff, 0x800000ff }, .{ 0x8080ffff, 0xbfffbfff, 0xffbfbfff, 0x400000ff } } },
    .{ .own = "border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-right-color: #00ff00; border-color: #ff0000 } to { border-inline-start-color: #000000 }", .shows = .{ .{ 0xdf2020ff, 0xdf2020ff, 0xdf2020ff, 0xbf0000ff }, .{ 0xc04040ff, 0xc04040ff, 0xc04040ff, 0x800000ff }, .{ 0xa06060ff, 0xa06060ff, 0xa06060ff, 0x400000ff } } },
    .{ .own = "direction: rtl; border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-inline-start-color: #00ff00 } to { border-inline-start-color: #000000 }", .shows = .{ .{ 0x808080ff, 0x00bf00ff, 0x808080ff, 0x808080ff }, .{ 0x808080ff, 0x008000ff, 0x808080ff, 0x808080ff }, .{ 0x808080ff, 0x004000ff, 0x808080ff, 0x808080ff } } },
    .{ .own = "color: #ff0000; border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-top-color: currentcolor } to { border-top: 2px solid; border-left-color: #000000 }", .shows = .{ .{ 0xff0000ff, 0x808080ff, 0x808080ff, 0x606060ff }, .{ 0xff0000ff, 0x808080ff, 0x808080ff, 0x404040ff }, .{ 0xff0000ff, 0x808080ff, 0x808080ff, 0x202020ff } } },
    .{ .own = "color: #ff0000; border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; animation: first 1s linear", .frames = "from { border-top-color: initial; border-right-color: revert-layer } to { border-top-color: #000000; border-right-color: #000000 }", .shows = .{ .{ 0xbf0000ff, 0x0000bfff, 0xffff00ff, 0x000000ff }, .{ 0x800000ff, 0x000080ff, 0xffff00ff, 0x000000ff }, .{ 0x400000ff, 0x000040ff, 0xffff00ff, 0x000000ff } } },
    .{ .own = "border: 2px solid #808080; animation: first 1s linear", .frames = "from { border-top-color: revert-layer } to { border-top-color: #000000 }", .shows = .{ .{ 0x606060ff, 0x808080ff, 0x808080ff, 0x808080ff }, .{ 0x404040ff, 0x808080ff, 0x808080ff, 0x808080ff }, .{ 0x202020ff, 0x808080ff, 0x808080ff, 0x808080ff } } },
    // A second animation goes over the first side by side, and adds to it.
    .{ .own = "border: 2px solid #808080; animation: first 1s linear, second 1s linear", .frames = "from { border-top-color: #ff0000 } to { border-top-color: #0000ff }", .second = "from { border-left-color: #ff0000 } to { border-left-color: #0000ff }", .shows = .{ .{ 0xbf0040ff, 0x808080ff, 0x808080ff, 0xbf0040ff }, .{ 0x800080ff, 0x808080ff, 0x808080ff, 0x800080ff }, .{ 0x4000bfff, 0x808080ff, 0x808080ff, 0x4000bfff } } },
    .{ .own = "border: 2px solid; border-color: #004000 #000040 #404000 #000000; animation: first 1s linear; animation-composition: add", .frames = "from { border-color: #200000 } to { border-color: #600000 }", .shows = .{ .{ 0x304000ff, 0x300040ff, 0x704000ff, 0x300000ff }, .{ 0x404000ff, 0x400040ff, 0x804000ff, 0x400000ff }, .{ 0x504000ff, 0x500040ff, 0x904000ff, 0x500000ff } } },
    .{ .own = "border: 2px solid #004000; animation: first 1s linear; animation-composition: add", .frames = "from { border-top-color: #200000 } to { border-top-color: #600000 }", .shows = .{ .{ 0x304000ff, 0x004000ff, 0x004000ff, 0x004000ff }, .{ 0x404000ff, 0x004000ff, 0x004000ff, 0x004000ff }, .{ 0x504000ff, 0x004000ff, 0x004000ff, 0x004000ff } } },
    // A starting style gives one side, or all four.
    .{ .own = "border: 2px solid #808080; transition: all 1s linear", .start = "border-left-color: #ff0000", .shows = .{ .{ 0x808080ff, 0x808080ff, 0x808080ff, 0xdf2020ff }, .{ 0x808080ff, 0x808080ff, 0x808080ff, 0xc04040ff }, .{ 0x808080ff, 0x808080ff, 0x808080ff, 0xa06060ff } } },
    .{ .own = "border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; transition: all 1s linear", .start = "border-color: #ff0000", .shows = .{ .{ 0xbf4000ff, 0xbf0040ff, 0xff4000ff, 0xbf0000ff }, .{ 0x808000ff, 0x800080ff, 0xff8000ff, 0x800000ff }, .{ 0x40bf00ff, 0x4000bfff, 0xffbf00ff, 0x400000ff } } },
    .{ .own = "border: 2px solid #808080; transition: all 1s linear", .start = "border-color: #00ff00 #0000ff #ffff00 #000000", .shows = .{ .{ 0x20df20ff, 0x2020dfff, 0xdfdf20ff, 0x202020ff }, .{ 0x40c040ff, 0x4040c0ff, 0xc0c040ff, 0x404040ff }, .{ 0x60a060ff, 0x6060a0ff, 0xa0a060ff, 0x606060ff } } },
};

/// The color of each side that the inner element of `window` paints with a width.
fn sidesOf(window: *const TestWindow) [4]Color {
    const tape = &window.core.views.items(.tape)[0];
    const node = examples.find(window, .named("inner"));
    const paint = tape.nodes.items(.paint)[node];
    const by_side = if (tape.decorOf(node)) |at| tape.decors.items[at].effect.border_colors else null;
    var colors: [4]Color = if (by_side) |found| found.sides() else @splat(paint.border_color);
    const widths = paint.border_widths;
    for (&colors, [4]f32{ widths.top, widths.right, widths.bottom, widths.left }) |*color, width| if (width == 0) {
        color.* = .transparent;
    };
    return colors;
}

fn expectSides(window: *const TestWindow, wanted: [4]u32) !void {
    const shown = sidesOf(window);
    errdefer std.debug.print("{any} is not {any}\n", .{ shown, wanted });
    for (wanted, shown) |numbers, color| {
        const all: [4]u8 = .{ @truncate(numbers >> 24), @truncate(numbers >> 16), @truncate(numbers >> 8), @truncate(numbers) };
        for (all, [4]u8{ color.r, color.g, color.b, color.a }) |a, b| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(a)), @as(f32, @floatFromInt(b)), 1);
    }
}

test "each side of a border moves from its own color to its own (css-backgrounds-3 §border-color, css-transitions-1 §starting, css-animations-1 §keyframes)" {
    for (&cases) |*case| for ([_]bool{ true, false }) |runs| {
        if (!runs and case.next.len == 0) continue;
        errdefer std.debug.print("{s} | {s} | {s} | {s} | {s}, a body runs: {}\n", .{ case.own, case.next, case.frames, case.second, case.start, runs });
        var buffer: [1024]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes first {{ {s} }} @keyframes second {{ {s} }}
            \\.card {{ width: 200px; height: 100px }}
            \\.inner {{ width: 40px; height: 40px; {s} }}
            \\@starting-style {{ .inner {{ {s} }} }}
            \\.on .inner, .card:hover .inner {{ {s} }}
        , .{ case.frames, case.second, case.own, case.start, case.next }));
        defer dial.window.deinit();
        if (!runs) {
            try dial.window.dispatch(.{ .pointer_move = .{ .x = 150, .y = 90 } });
            try dial.window.frame();
        } else if (case.next.len != 0) {
            dial.window.core.allowKeep(0);
            try dial.turn(true);
        }
        for (case.shows, [_]i96{ 250, 500, 750 }) |wanted, at| {
            try dial.step(at);
            try testing.expectEqual(0, dial.window.core.stats.views_rendered);
            try expectSides(&dial.window, wanted);
        }
        try dial.step(1000);
        try dial.step(1001);
        try testing.expect(!dial.window.hasFrameTimers());
    };
}

/// How many records of `window` draw a border of `color`.
fn drawnIn(window: *const TestWindow, color: Color) !usize {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.border_color, color)) count += 1;
    }
    return count;
}

test "the sides of a border in motion draw each in its color, and a border that comes to rest in one color draws in one quad" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 40px; border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; transition: all 1s linear }
        \\.on .inner { border-color: #ff0000 }
    );
    defer dial.window.deinit();
    dial.window.core.allowKeep(0);
    try dial.turn(true);
    try dial.step(500);
    for (sidesOf(&dial.window)) |color| try testing.expectEqual(1, try drawnIn(&dial.window, color));
    try dial.step(1000);
    try dial.step(1001);
    try testing.expectEqual(1, try drawnIn(&dial.window, .rgb(0xff0000)));
    const tape = &dial.window.core.views.items(.tape)[0];
    const at = tape.decorOf(examples.find(&dial.window, .named("inner"))).?;
    try testing.expectEqual(null, tape.decors.items[at].effect.border_colors);
}

test "the sides of a border turn back from where they are, and go on to a third color from there (css-transitions-1 §reversing)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 40px; border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000; transition: all 1s linear }
        \\.on .inner { border-color: #ff0000 }
        \\.inner:hover { border-color: #000000 }
    );
    defer dial.window.deinit();
    const quarter = [4]u32{ 0x40bf00ff, 0x4000bfff, 0xffbf00ff, 0x400000ff };
    const half = [4]u32{ 0x808000ff, 0x800080ff, 0xff8000ff, 0x800000ff };
    try dial.turn(true);
    try dial.step(500);
    try expectSides(&dial.window, half);
    try dial.turn(false);
    try dial.step(750);
    try expectSides(&dial.window, quarter);
    try dial.step(1000);
    try expectSides(&dial.window, .{ 0x00ff00ff, 0x0000ffff, 0xffff00ff, 0x000000ff });
    try dial.turn(true);
    try dial.step(1500);
    try expectSides(&dial.window, half);
    // The pointer comes over the element half way.
    try dial.window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try dial.window.frame();
    try expectSides(&dial.window, half);
    try dial.step(2000);
    try expectSides(&dial.window, .{ 0x404000ff, 0x400040ff, 0x804000ff, 0x400000ff });
    try dial.step(2500);
    try expectSides(&dial.window, @splat(0x000000ff));
}

test "a motion of the sides of a border that comes with a new sheet or a component's look starts from the last colors" {
    const wanted = [4]u32{ 0x808000ff, 0x800080ff, 0xff8000ff, 0x800000ff };
    const own = ".inner { width: 40px; height: 40px; border: 2px solid; border-color: #00ff00 #0000ff #ffff00 #000000 }";
    var dial: Dial = .{};
    try dial.init(own);
    defer dial.window.deinit();
    try dial.window.setSheet(".inner { width: 40px; height: 40px; border: 2px solid #ff0000; transition: all 1s linear }", null);
    try dial.window.frame();
    try dial.step(500);
    try expectSides(&dial.window, wanted);

    var window: TestWindow = undefined;
    var is_on = false;
    try arrive(&window, &is_on, own ++ " .on { border-color: #ff0000; transition: all 1s linear }");
    defer window.deinit();
    try stepTo(&window, 500);
    try expectSides(&window, wanted);
}

test "an important side holds against an animation of the border, and the others move (css-cascade-5 §cascade-sort)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes move { from { border-color: #ff0000 } to { border-color: #0000ff } }
        \\.inner { width: 40px; height: 40px; border: 2px solid #808080; border-left-color: #00ff00 !important; animation: move 1s linear }
    );
    defer dial.window.deinit();
    try dial.step(500);
    try expectSides(&dial.window, .{ 0x800080ff, 0x800080ff, 0x800080ff, 0x00ff00ff });
}

test "a border whose sides share a color keeps nothing of its sides while it moves" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes move { from { border-color: #ff0000 } to { border-color: #0000ff } }
        \\.card { width: 200px; height: 100px; border: 2px solid #808080; animation: move 1s linear infinite }
        \\.inner { width: 40px; height: 40px; border: 2px solid #808080; transition: border-color 1s linear }
        \\.on .inner { border-color: #ff0000 }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectSides(&dial.window, @splat(0xc04040ff));
    try testing.expectEqual(0, dial.window.core.scene.animations.stored.count());
    try testing.expectEqual(0, dial.window.core.views.items(.tape)[0].decors.items.len);
}

test "a frame that moves the sides of a border allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, font_size_examples.Card, .{ .is_on = &is_on }, .{ .sheet =
        \\@keyframes move { from { border-top-color: #ff0000 } to { border-color: #00ff00 #0000ff #ffff00 #000000 } }
        \\.card { width: 200px; height: 100px; border: 2px solid #808080; animation: move 300ms linear infinite alternate, move 400ms linear infinite; animation-composition: replace, add }
        \\.inner { width: 40px; height: 40px; border: 2px solid #ff0000; transition: all 1s linear }
        \\.on .inner { border-color: #00ff00 #0000ff #ffff00 #000000 }
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    var last = sidesOf(&window);
    for (1..9) |tenth| {
        const before = failing;
        try stepTo(&window, @as(i96, tenth) * 100);
        const shown = sidesOf(&window);
        try testing.expect(!std.meta.eql(last, shown));
        last = shown;
        if (tenth < 3) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
