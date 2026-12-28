//! The items of containers of `grid-lanes` (css-grid-3), as tests that cascade a
//! sheet read at run time over a window's tree.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

/// A page with one lane of an item that takes half the height of its lane and
/// one 40 pixels high.
const page: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .id = .named("lanes"), .classes = classes(&.{"lanes"}) }, .children = &.{
        .{ .box = .{ .id = .named("half"), .classes = classes(&.{"half"}) }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"content"}) } },
        } },
        .{ .box = .{ .id = .named("rest"), .classes = classes(&.{"rest"}) } },
    } },
} };

test "an item takes a share of the height of its container only where the content does not give it, CSS 2.2 §10.5" {
    const Case = struct {
        rules: []const u8,
        /// The heights of the item and of the gap after it.
        half: f32,
        gap: f32 = 0,
        height: f32,
    };
    const cases = [_]Case{
        .{ .rules = "", .half = 12, .height = 52 },
        .{ .rules = ".lanes { min-height: 100px }", .half = 12, .height = 100 },
        .{ .rules = ".lanes { row-gap: 25% }", .half = 12, .gap = 13, .height = 52 },
        .{ .rules = ".lanes { height: 100px }", .half = 50, .height = 100 },
        .{ .rules = ".lanes { height: 100px; row-gap: 5% }", .half = 50, .gap = 5, .height = 100 },
        .{ .rules = ".page { display: flex; flex-flow: row; align-items: stretch; height: 80px }", .half = 40, .height = 80 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer, "{s}{s}", .{
            \\.page { display: block; width: 50px }
            \\.lanes { display: grid-lanes; grid-template-columns: 50px }
            \\.half { display: block; height: 50% }
            \\.content { display: block; height: 12px }
            \\.rest { height: 40px }
            \\
            ,
            case.rules,
        });
        var window = try examples.open(&page, sheet);
        defer window.deinit();
        try testing.expectEqual(case.height, examples.rect(&window, .named("lanes")).h);
        const half = examples.rect(&window, .named("half"));
        try testing.expectEqual(case.half, half.h);
        try testing.expectEqual(half.y + half.h + case.gap, examples.rect(&window, .named("rest")).y);
    }
}
