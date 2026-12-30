//! Tests of how a color moves that a sheet writes in a syntax past the legacy
//! ones of sRGB, such as `oklch()`: through Oklab (css-color-4 §12.1).

const std = @import("std");
const testing = std.testing;
const change_examples = @import("change_examples.zig");
const color_math = @import("../../color.zig");
const font_size_examples = @import("font_size_examples.zig");
const Color = @import("../../geometry.zig").Color;
const Dial = font_size_examples.Dial;

/// What `Dial` draws around each color.
const around = ".card { width: 60px; height: 30px; outline: 2px solid #00ff00; text-decoration: underline #00ff00; border: 1px solid #00ff00 } ";

/// Each property with a color, and what stands before the color in its value.
const properties = [_][2][]const u8{
    .{ "background-color", "" },
    .{ "color", "" },
    .{ "border-color", "" },
    .{ "outline-color", "" },
    .{ "text-decoration-color", "" },
    .{ "box-shadow", "1px 2px 3px " },
    .{ "text-shadow", "1px 2px 3px " },
};

/// Checks that `dial` draws what it does at rest with `property` of its card at
/// `value` and then the color `color`.
fn expectShown(dial: *Dial, property: [2][]const u8, color: Color) !void {
    var buffer: [512]u8 = undefined;
    var rest: Dial = .{};
    try rest.init(try std.mem.print(&buffer, "{s} .card {{ {s}: {s} #{x:0>2}{x:0>2}{x:0>2}{x:0>2} }}", .{ around, property[0], property[1], color.r, color.g, color.b, color.a }));
    defer rest.window.deinit();
    errdefer std.log.err("{s}: {any}", .{ property[0], color });
    try change_examples.expectSameRecords(&rest.window, &dial.window);
}

const black: Color = .rgb(0x000000);
const white: Color = .rgb(0xffffff);
const gray: Color = .rgb(0x808080);

test "a transition from or to a color of a modern syntax goes through Oklab, and any other through sRGB" {
    const Case = struct { []const u8, []const u8, bool };
    for ([_]Case{
        .{ "#000000", "#ffffff", false },
        .{ "#000000", "oklch(1 0 0)", true },
        .{ "color(srgb 0 0 0)", "#ffffff", true },
        .{ "lab(0 0 0)", "color-mix(in srgb, white, white)", true },
        .{ "#000000", "rgb(from white r g b)", true },
        .{ "#000000", "var(--modern)", true },
        .{ "var(--modern-dark)", "var(--legacy)", true },
        .{ "#000000", "var(--legacy)", false },
    }) |case| for (properties) |property| {
        var buffer: [1024]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\{s} .card {{ --modern: oklab(1 0 0); --modern-dark: oklab(0 0 0); --legacy: #ffffff; {s}: {s} {s}; transition: all 1s linear }}
            \\.card.on {{ {s}: {s} {s} }}
        , .{ around, property[0], property[1], case[0], property[0], property[1], case[1] }));
        defer dial.window.deinit();
        errdefer std.log.err("{s} to {s}", .{ case[0], case[1] });
        try dial.turn(true);
        try dial.step(500);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectShown(&dial, property, if (case[2]) color_math.mix(black, white, 0.5) else gray);
        // Back takes it as long as it went, the same way. A shadow goes on from
        // the color that it drew.
        try dial.turn(false);
        try dial.step(750);
        const is_shadow = std.mem.endsWith(u8, property[0], "shadow");
        const back = if (is_shadow) color_math.mix(black, color_math.mix(black, white, 0.5), 0.5) else color_math.mix(black, white, 0.25);
        try expectShown(&dial, property, if (case[2]) back else .rgb(0x404040));
        try dial.step(1001);
        try expectShown(&dial, property, black);
    };
}

test "a color goes on from what it shows, and one of sRGB moves there again once it rested" {
    var dial: Dial = .{};
    try dial.init(around ++
        \\.card { background-color: #000000; transition: background-color 1s linear }
        \\.card.on { background-color: oklch(1 0 0) }
        \\.card:hover { background-color: #ffffff }
    );
    defer dial.window.deinit();
    const background = properties[0];
    // To a modern color and back to rest.
    try dial.turn(true);
    try dial.step(1001);
    try expectShown(&dial, background, white);
    try dial.turn(false);
    try dial.step(1501);
    try expectShown(&dial, background, color_math.mix(white, black, 0.5));
    try dial.step(2002);
    try expectShown(&dial, background, black);
    // A look of sRGB over a color of sRGB.
    try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try dial.window.frame();
    try dial.step(2502);
    try expectShown(&dial, background, gray);
    // On its way it turns to a modern color, and goes on from what it shows.
    try dial.turn(true);
    try dial.step(2502);
    try dial.window.dispatch(.{ .pointer_move = .{ .x = 500, .y = 500 } });
    try dial.window.frame();
    try dial.step(3002);
    try expectShown(&dial, background, color_math.mix(gray, white, 0.5));
}

test "a color goes to and from a look through Oklab where one of the two is in a modern syntax" {
    const Case = struct { []const u8, Color, []const u8, bool };
    for ([_]Case{
        .{ "background-color: #000000;", black, "#ffffff", false },
        .{ "background-color: #000000;", black, "oklch(1 0 0)", true },
        .{ "background-color: oklab(0 0 0);", black, "oklch(1 0 0)", true },
        .{ "background-color: oklab(0 0 0);", black, "#ffffff", true },
        .{ "", .transparent, "oklch(1 0 0)", true },
    }) |case| {
        var dial: Dial = .{};
        var buffer: [512]u8 = undefined;
        try dial.init(try std.mem.print(&buffer,
            \\{s} .card {{ {s} transition: background-color 1s linear }}
            \\.card:hover {{ background-color: {s} }}
        , .{ around, case[0], case[2] }));
        defer dial.window.deinit();
        errdefer std.log.err("{s} to {s}", .{ case[0], case[2] });
        for ([_]f32{ 5, 500 }, [_]i96{ 500, 1501 }) |x, ms| {
            try dial.window.dispatch(.{ .pointer_move = .{ .x = x, .y = 5 } });
            try dial.window.frame();
            try dial.step(ms);
            try expectShown(&dial, properties[0], if (case[3]) color_math.mix(case[1], white, 0.5) else gray);
            try dial.step(ms + 501);
        }
        try expectShown(&dial, properties[0], case[1]);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    }
}

test "keyframes go through Oklab between two colors of which one is modern, or the element's own" {
    // What the element has, its composition, its keyframes, and the two colors
    // that it moves between.
    const Case = struct { []const u8, []const u8, []const u8, []const u8, Color, Color, bool };
    for ([_]Case{
        .{ "#ff0000", "replace", "#000000", "#ffffff", black, white, false },
        .{ "#ff0000", "replace", "#000000", "oklab(1 0 0)", black, white, true },
        .{ "#ff0000", "replace", "var(--dark)", "#ffffff", black, white, true },
        .{ "oklab(0 0 0)", "replace", "", "#ffffff", black, white, true },
        .{ "#000000", "replace", "", "#ffffff", black, white, false },
        .{ "oklab(0 0 0)", "replace", "#ffffff", "", white, black, true },
        .{ "#102030", "add", "#000000", "oklab(1 0 0)", .rgb(0x102030), white, true },
    }) |case| for (properties) |property| {
        // Shadows that add stand side by side.
        if (std.mem.endsWith(u8, property[0], "shadow") and std.mem.eql(u8, case[1], "add")) continue;
        var buffer: [1024]u8 = undefined;
        var frames: [2][128]u8 = undefined;
        var written: [2][]const u8 = undefined;
        for (&written, &frames, [_][]const u8{ case[2], case[3] }) |*text, *into, color| {
            text.* = if (color.len == 0) "" else try std.mem.print(into, "{s}: {s} {s}", .{ property[0], property[1], color });
        }
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes tint {{ from {{ {s} }} to {{ {s} }} }}
            \\{s} .card {{ --dark: oklch(0 0 0); {s}: {s} {s} }}
            \\.on {{ animation: tint 1s linear; animation-composition: {s} }}
        , .{ written[0], written[1], around, property[0], property[1], case[0], case[1] }));
        defer dial.window.deinit();
        errdefer std.log.err("{s}: {s} to {s} over {s}", .{ case[1], case[2], case[3], case[0] });
        try dial.turn(true);
        for ([_]f32{ 0.25, 0.5 }) |at| {
            try dial.step(@intFromFloat(at * 1000));
            try expectShown(&dial, property, if (case[6]) color_math.mix(case[4], case[5], at) else if (at == 0.25) .rgb(0x404040) else gray);
        }
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    };
}

test "a starting style in a modern syntax starts a transition through Oklab" {
    for ([_][]const u8{ "oklab(0 0 0)", "#000000" }, [_]bool{ true, false }) |start, is_modern| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\{s} .card {{ background-color: #ffffff; transition: background-color 1s linear }}
            \\@starting-style {{ .card {{ background-color: {s} }} }}
        , .{ around, start }));
        defer dial.window.deinit();
        try dial.step(500);
        try expectShown(&dial, properties[0], if (is_modern) color_math.mix(black, white, 0.5) else gray);
    }
}

test "each shadow of a list goes through Oklab by itself where its color or the one across is modern" {
    var dial: Dial = .{};
    try dial.init(around ++
        \\.card { box-shadow: 1px 1px #000000, 2px 2px #000000; transition: box-shadow 1s linear }
        \\.card.on { box-shadow: 1px 1px oklab(1 0 0), 2px 2px oklab(1 0 0) }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectShown(&dial, .{ "box-shadow", "1px 1px #636363, 2px 2px " }, .rgb(0x636363));
}
