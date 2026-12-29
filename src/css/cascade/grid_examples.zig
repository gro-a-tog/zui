//! The areas that a grid gives its items and the boxes out of flow in it, and
//! the room that its tracks repeat in (css-grid-2), as tests of what a user of
//! zui sees. Each declares elements in a window on the testing backend, styles
//! it with a sheet read at run time as `examples.zig` does, and reads back
//! where they stand.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element with the class `name`, which is its id too, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

/// Fails unless the element named `name` of `window` is at `expected` from the
/// corner of the element named `grid`: its corner and its size.
fn expectAt(window: anytype, comptime name: []const u8, expected: [4]f32) !void {
    const around = examples.rect(window, .named("grid"));
    const rect = examples.rect(window, .named(name));
    try testing.expectEqual(expected, [4]f32{ rect.x - around.x, rect.y - around.y, rect.w, rect.h });
}

const base =
    \\.page { display: block; width: 400px }
    \\.grid { display: grid; position: relative }
    \\.first, .second, .out { display: block }
    \\
;

test "the insets of a relative item are shares of its area, along the lines and across them (css-grid-2 §5.2, css-position-3 §3.4)" {
    const items = comptime [_]Element{ box("first", &.{}), box("second", &.{}) };
    const blocks = comptime box("page", &.{box("grid", &items)});
    var lines = comptime box("page", &.{box("grid", &items)});
    lines.is_paragraph = true;
    inline for (.{
        .{ "", .{ 65, 10, 40, 10 } },
        .{ ".grid { direction: rtl }", .{ 225, 10, 40, 10 } },
        .{ ".grid { writing-mode: vertical-lr }", .{ 10, 65, 10, 40 } },
        // No share is of the container.
        .{ ".grid { width: 200px; height: auto }", .{ 65, 10, 40, 10 } },
        .{ ".second { left: calc(50% - 5px); top: calc(50% + 1px) }", .{ 60, 11, 40, 10 } },
        .{ ".grid { display: inline-grid }", .{ 65, 10, 40, 10 } },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        const root = if (std.mem.find(u8, case[0], "inline-grid") == null) &blocks else &lines;
        var window = try examples.open(root, base ++
            \\.grid { grid-template: 20px / 50px 30px; width: 300px; height: 100px; align-content: start; justify-content: start }
            \\.second { position: relative; left: 50%; top: 50%; inline-size: 40px; block-size: 10px }
        ++ case[0]);
        defer window.deinit();
        try expectAt(&window, "second", case[1]);
    }
}

test "a box out of flow whose two lines are one is in the area that starts there (css-grid-2 §8.3.1, §9)" {
    const root = comptime box("page", &.{box("grid", &.{ box("first", &.{}), box("out", &.{}) })});
    inline for (.{
        .{ "grid-area: 1 / 1 / 1 / 1; width: 100%; height: 100%", .{ 0, 0, 50, 40 } },
        .{ "grid-area: 2 / 2 / 2 / 2; width: 100%; height: 100%", .{ 50, 40, 20, 10 } },
        .{ "grid-area: 1 / 1 / 1 / 1; padding: 20%", .{ 0, 0, 20, 20 } },
        // One line alone leaves the other edge to the container.
        .{ "grid-area: 2 / 2; width: 100%; height: 100%", .{ 50, 40, 150, 60 } },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++
            ".grid { grid-template: 40px 10px / 50px 20px; width: 200px; height: 100px } .out { position: absolute; top: 0; left: 0; " ++ case[0] ++ " }");
        defer window.deinit();
        try expectAt(&window, "out", case[1]);
    }
}

test "an area that ends at a track that collapsed ends with the last one that shows (css-grid-2 §7.2.3.2, §9)" {
    const root = comptime box("page", &.{box("grid", &.{ box("first", &.{}), box("out", &.{}) })});
    inline for (.{ .{ "", 0 }, .{ ".grid { direction: rtl }", 185 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++
            \\.grid { grid: 10px / repeat(auto-fit, 30px) 50px; gap: 5px; width: 250px }
            \\.first { grid-column: 2 / 4 }
            \\.out { grid-column: 2 / 5; position: absolute; inset: 0 }
        ++ case[0]);
        defer window.deinit();
        inline for (.{ "first", "out" }) |name| try expectAt(&window, name, .{ case[1], 0, 65, 10 });
    }
}

test "a grid of a contained size has for its least width what its tracks keep under a min-content constraint (css-contain-2 §containment-size)" {
    const root = comptime box("page", &.{box("grid", &.{box("first", &.{})})});
    inline for (.{ .{ "min-content", 0 }, .{ "max-content", 100 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++ ".grid { contain: size; grid: 10px / minmax(200%, 100px); width: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("grid")).w);
    }
}

test "a track repeats in the room that a percent padding leaves in the largest width (css-grid-2 §7.2.3.2)" {
    const root = comptime box("page", &.{box("grid", &.{box("first", &.{})})});
    inline for (.{ .{ "min-content", "10%", 280 }, .{ "max-content", "10%", 280 }, .{ "max-content", "1%", 308 }, .{ "200px", "10%", 200 } }) |case| {
        errdefer std.log.err("{s} {s}", .{ case[0], case[1] });
        var window = try examples.open(&root, base ++ ".grid { box-sizing: border-box; grid: 50px / repeat(auto-fill, 100px); max-width: 320px; width: " ++ case[0] ++ "; padding: " ++ case[1] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[2], examples.rect(&window, .named("grid")).w);
    }
}
