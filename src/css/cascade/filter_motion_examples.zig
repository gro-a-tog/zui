//! Tests of how lists of filters move that no numbers hold, those of a `url()`
//! or of many functions, and of what a keyframe's filters take from the element.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const TestWindow = @import("../../testing.zig").Window;
const Dial = font_size_examples.Dial;
const Filter = style.Filter;

/// The filters of the card of `dial`, or of what is behind it.
fn shownIn(dial: *const Dial, property: []const u8) []const Filter {
    const tape = &dial.window.core.views.items(.tape)[0];
    const decor = tape.decorOf(examples.find(&dial.window, .named("card"))) orelse return &.{};
    const effect = &tape.decors.items[decor].effect;
    return if (std.mem.eql(u8, property, "filter")) effect.filter else effect.backdrop_filter;
}

/// Checks that the card of `dial` shows what `expected`, a list as a sheet
/// writes one, does in a window at rest.
fn expectShown(dial: *const Dial, property: []const u8, expected: []const u8) !void {
    var buffer: [512]u8 = undefined;
    var rest: Dial = .{};
    try rest.init(try std.mem.print(&buffer, ".card {{ {s}: {s} }}", .{ property, expected }));
    defer rest.window.deinit();
    try testing.expectEqualDeep(shownIn(&rest, property), shownIn(dial, property));
}

const properties = [_][]const u8{ "filter", "backdrop-filter" };

test "a list with a url() flips half way in keyframes (filter-effects-1 §interpolation-of-filters)" {
    // What the element has, its keyframes, and what shows a quarter and three
    // quarters of the way.
    const Case = struct { []const u8, []const u8, []const u8, []const u8, []const u8, []const u8 };
    const cases = [_]Case{
        .{ "hue-rotate(10deg)", "replace", "url(#a)", "none", "url(#a)", "none" },
        .{ "hue-rotate(10deg)", "replace", "blur(5px)", "url(#a) blur(1px)", "blur(5px)", "url(#a) blur(1px)" },
        .{ "url(#a)", "add", "grayscale(0.5) blur(30px)", "grayscale(0.25) blur(40px)", "url(#a) grayscale(0.5) blur(30px)", "url(#a) grayscale(0.25) blur(40px)" },
        .{ "blur(10px)", "add", "url(#a) sepia(1)", "url(#b) sepia(0.5)", "blur(10px) url(#a) sepia(1)", "blur(10px) url(#b) sepia(0.5)" },
        .{ "url(#a)", "accumulate", "url(#b)", "url(#c)", "url(#b)", "url(#c)" },
        // A function that does nothing holds its place.
        .{ "blur(10px)", "replace", "grayscale(0) blur(0px)", "blur(10px)", "grayscale(0) blur(0px)", "blur(10px)" },
        .{ "blur(10px)", "add", "sepia(0) url(#a)", "url(#a) sepia(0)", "blur(10px) sepia(0) url(#a)", "blur(10px) url(#a) sepia(0)" },
        .{ "blur(10px)", "accumulate", "blur(40px)", "saturate(1)", "blur(50px)", "saturate(1)" },
        // More numbers than a vector holds.
        .{ "blur(2px) sepia(0.5)", "add", "drop-shadow(4px 4px 4px #ff0000)", "drop-shadow(8px 8px 8px #ff0000)", "blur(2px) sepia(0.5) drop-shadow(5px 5px 5px #ff0000)", "blur(2px) sepia(0.5) drop-shadow(7px 7px 7px #ff0000)" },
        // More functions than there is room for.
        .{ "blur(1px) blur(2px) blur(3px) blur(4px) blur(5px)", "add", "url(#a) blur(1px) blur(2px) blur(3px)", "blur(1px)", "url(#a) blur(1px) blur(2px) blur(3px)", "blur(1px) blur(2px) blur(3px) blur(4px) blur(5px) blur(1px)" },
    };
    for (cases) |case| for (properties) |property| {
        var buffer: [1024]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes move {{ from {{ {0s}: {3s} }} to {{ {0s}: {4s} }} }}
            \\.card {{ {0s}: {1s} }}
            \\.on {{ animation: move 1s linear; animation-composition: {2s} }}
        , .{ property, case[0], case[1], case[2], case[3] }));
        defer dial.window.deinit();
        errdefer std.debug.print("{s} {s} {s} {s}\n", .{ property, case[0], case[2], case[3] });
        try dial.turn(true);
        try dial.step(250);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectShown(&dial, property, case[4]);
        try dial.step(750);
        try expectShown(&dial, property, case[5]);
        try dial.step(1001);
        try expectShown(&dial, property, case[0]);
    };
}

test "a transition to or from a url() flips where it may and jumps where it may not (css-transitions-2 §transition-behavior)" {
    const lists = [_][2][]const u8{ .{ "url(#a)", "none" }, .{ "none", "url(#a) blur(2px)" }, .{ "url(#a)", "url(#b)" }, .{ "url(#a) blur(1px)", "blur(5px)" } };
    for (lists) |ends| for (properties) |property| for ([_]bool{ true, false }) |is_allowed| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ {0s}: {1s}; transition: all 1s linear{2s} }}
            \\.on {{ {0s}: {3s} }}
        , .{ property, ends[0], if (is_allowed) " allow-discrete" else "", ends[1] }));
        defer dial.window.deinit();
        errdefer std.debug.print("{s} {s} {s} {}\n", .{ property, ends[0], ends[1], is_allowed });
        try dial.turn(true);
        try dial.step(250);
        try expectShown(&dial, property, ends[@intFromBool(!is_allowed)]);
        try dial.step(750);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectShown(&dial, property, ends[1]);
        // It goes back from what it shows.
        try dial.turn(false);
        try dial.step(1000);
        try expectShown(&dial, property, ends[@intFromBool(is_allowed)]);
        try dial.step(1500);
        try expectShown(&dial, property, ends[0]);
        try dial.step(1751);
        try testing.expect(!dial.window.hasFrameTimers());
    };
}

test "a flip keeps a list whose sheet is gone, and stops with its element" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { filter: url(#a) blur(2px); transition: filter 1s linear allow-discrete }
        \\.on { filter: url(#b) }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(100);
    try dial.window.setSheet(
        \\.card { filter: url(#a) blur(2px); transition: filter 1s linear allow-discrete }
        \\.on { filter: url(#c) blur(3px) }
    , null);
    try dial.window.frame();
    try dial.step(400);
    try expectShown(&dial, "filter", "url(#a) blur(2px)");
    try dial.step(700);
    try expectShown(&dial, "filter", "url(#c) blur(3px)");
    try dial.window.setSheet(".card { filter: url(#d) }", null);
    try dial.window.frame();
    try expectShown(&dial, "filter", "url(#d)");
}

test "a drop-shadow() of a keyframe that names no color takes the element's (filter-effects-1 §funcdef-filter-drop-shadow)" {
    for (properties) |property| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes move {{ from {{ {0s}: drop-shadow(0px 0px) }} to {{ {0s}: drop-shadow(20px 10px 30px #00ff00) }} }}
            \\.card {{ color: #0000ff }}
            \\.on {{ animation: move 1s linear }}
        , .{property}));
        defer dial.window.deinit();
        try dial.turn(true);
        try expectShown(&dial, property, "drop-shadow(0px 0px #0000ff)");
        try dial.step(500);
        try expectShown(&dial, property, "drop-shadow(10px 5px 15px #008080)");
    }
}

test "a warm frame of a list that flips or that numbers do not hold allocates nothing" {
    const sheets = [_][]const u8{
        ".card { filter: url(#a); transition: filter 1s linear allow-discrete } .on { filter: url(#b) }",
        "@keyframes move { from { filter: url(#a) } to { filter: drop-shadow(1px 1px red) } } .card { filter: blur(2px) sepia(0.5) } .on { animation: move 1s linear infinite; animation-composition: add }",
        "@keyframes move { from { filter: drop-shadow(1px 1px red) } to { filter: drop-shadow(3px 1px red) } } .card { filter: blur(2px) sepia(0.5) } .on { animation: move 1s linear infinite; animation-composition: add }",
    };
    for (sheets) |sheet| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var is_on = false;
        var window: TestWindow = try .init(failing.allocator(), testing.io, font_size_examples.Card, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        is_on = true;
        window.invalidate();
        try window.frame();
        for (1..9) |tenth| {
            const before = failing;
            try font_size_examples.stepTo(&window, @as(i96, tenth) * 100);
            if (tenth < 3) continue;
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
    }
}
