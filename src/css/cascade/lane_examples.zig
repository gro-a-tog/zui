//! The items of containers of `grid-lanes` (css-grid-3), as tests that cascade a
//! sheet read at run time over a window's tree.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const Tape = @import("../../Tape.zig");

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

/// A page with one container of an item that is in its last track.
const last: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .id = .named("lanes"), .classes = classes(&.{"lanes"}) }, .children = &.{
        .{ .box = .{ .id = .named("last"), .classes = classes(&.{"last"}) } },
    } },
} };

test "an automatic repeat fills the size that the limits of its container leave it, css-grid-2 §auto-repeat" {
    const Case = struct {
        rules: []const u8,
        /// How far the last track starts from the corner of the container.
        x: f32 = 0,
        y: f32 = 0,
    };
    const rows = ".lanes { grid-template-rows: repeat(auto-fill, 50px) } .last { grid-row: -2 } ";
    const columns = ".lanes { grid-template-columns: repeat(auto-fill, 50px) } .last { grid-column: -2 } ";
    const cases = [_]Case{
        .{ .rules = rows ++ ".lanes { height: 100px; min-height: 200px }", .y = 150 },
        .{ .rules = rows ++ ".lanes { height: 100px; min-height: 80% }", .y = 150 },
        .{ .rules = rows ++ ".lanes { height: 300px; max-height: 100px }", .y = 50 },
        .{ .rules = columns ++ ".lanes { width: min-content; max-width: 50% }", .x = 100 },
        .{ .rules = columns ++ ".lanes { width: max-content; min-width: 50% }", .x = 100 },
    };
    for ([_][]const u8{ "grid", "grid-lanes" }) |display| for (cases) |case| {
        errdefer std.debug.print("{s}: {s}\n", .{ display, case.rules });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.page {{ display: block; width: 300px; height: 250px }}
            \\.lanes {{ display: {s} }}
            \\.last {{ width: 10px; height: 10px }}
            \\{s}
        , .{ display, case.rules });
        var window = try examples.open(&last, sheet);
        defer window.deinit();
        const lanes = examples.rect(&window, .named("lanes"));
        const own = examples.rect(&window, .named("last"));
        try testing.expectEqual([2]f32{ case.x, case.y }, .{ own.x - lanes.x, own.y - lanes.y });
    };
}

/// A page with one container of three items.
const three: Element = .{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .classes = classes(&.{"lanes"}) }, .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
        .{ .box = .{ .id = .named("c"), .classes = classes(&.{"c"}) } },
    } },
} };

test "the rows of an automatic repeat fill a height that the container has from what is around it, css-grid-2 §auto-repeat" {
    const Case = struct {
        rules: []const u8,
        rows: f32 = 2,
    };
    const cases = [_]Case{
        .{ .rules = ".page { display: flex; flex-flow: column } .lanes { flex: 1 }" },
        .{ .rules = ".page { display: flex; flex-flow: row; align-items: stretch }" },
        .{ .rules = ".page { display: block } .lanes { height: 100% }" },
        .{ .rules = ".page { display: grid }" },
        // Its content alone gives it a height.
        .{ .rules = ".page { display: block }", .rows = 1 },
    };
    for ([_][]const u8{ "grid", "grid-lanes" }) |display| for (cases) |case| {
        errdefer std.debug.print("{s}: {s}\n", .{ display, case.rules });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.page {{ width: 100px; height: 120px }}
            \\.lanes {{ display: {s}; grid-auto-flow: column; justify-content: start; grid-template-rows: repeat(auto-fill, 60px) }}
            \\.a {{ width: 20px }} .b {{ width: 10px }} .c {{ width: 15px }}
            \\{s}
        , .{ display, case.rules });
        var window = try examples.open(&three, sheet);
        defer window.deinit();
        const page_rect = examples.rect(&window, .named("page"));
        const corners: [3][2]f32 = if (case.rows == 2) .{ .{ 0, 0 }, .{ 0, 60 }, .{ 20, 0 } } else .{ .{ 0, 0 }, .{ 20, 0 }, .{ 30, 0 } };
        for (corners, [_]Tape.Id{ .named("a"), .named("b"), .named("c") }) |corner, name| {
            const own = examples.rect(&window, name);
            try testing.expectEqual(corner, .{ own.x - page_rect.x, own.y - page_rect.y });
        }
    };
}

/// A container of a subgrid of a subgrid of an item.
const nested: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .id = .named("lanes"), .classes = classes(&.{"lanes"}) }, .children = &.{
        .{ .box = .{ .id = .named("subgrid"), .classes = classes(&.{"subgrid"}) }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"nested"}) }, .children = &.{
                .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) } },
            } },
        } },
    } },
} };

test "a share that fits is one of the height that the container has from what is around it, css-grid-3 §fit-tolerance" {
    const Case = struct {
        rules: []const u8,
        /// Where the last item starts.
        x: f32,
        y: f32,
    };
    const cases = [_]Case{
        // A tenth of 300 pixels takes in the 26 between the lanes.
        .{ .rules = ".page { display: grid; grid-template-rows: 300px }", .x = 36, .y = 0 },
        .{ .rules = ".page { display: flex; flex-flow: row; align-items: stretch; height: 300px }", .x = 36, .y = 0 },
        .{ .rules = ".page { display: block } .lanes { height: 300px }", .x = 36, .y = 0 },
        // And a tenth of 200 does not.
        .{ .rules = ".page { display: block }", .x = 10, .y = 100 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.lanes {{ display: grid-lanes; fit-tolerance: 10%; grid-template-rows: repeat(2, 100px) }}
            \\.a {{ width: 36px }} .b, .c {{ width: 10px }}
            \\{s}
        , .{case.rules});
        var window = try examples.open(&three, sheet);
        defer window.deinit();
        const around = examples.rect(&window, .named("page"));
        const own = examples.rect(&window, .named("c"));
        try testing.expectEqual([2]f32{ case.x, case.y }, .{ own.x - around.x, own.y - around.y });
    }
}

test "a subgrid that runs the other way than its parent has the names of its lines before its items take them, css-grid-2 §subgrid-line-name-inheritance" {
    for ([_][]const u8{ "grid", "grid-lanes" }) |display| for ([_][]const u8{ "1 / b", "b / -1" }, [_][2]f32{ .{ 20, 100 }, .{ 120, 80 } }) |column, expected| {
        errdefer std.debug.print("{s}: {s}\n", .{ display, column });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.page {{ display: block; width: 500px }}
            \\.lanes {{ display: {0s}; grid-template-columns: 20px 40px 60px 80px 100px 120px }}
            \\.subgrid {{ display: {0s}; grid-template-columns: subgrid [] [] [b]; grid-column: 2 / 6; direction: rtl }}
            \\.nested {{ display: {0s}; grid-template-columns: subgrid; grid-column: 2 / 5; direction: ltr }}
            \\.item {{ height: 24px; grid-column: {1s} }}
        , .{ display, column });
        var window = try examples.open(&nested, sheet);
        defer window.deinit();
        const item = examples.rect(&window, .named("item"));
        try testing.expectEqual(expected, .{ item.x - examples.rect(&window, .named("lanes")).x, item.w });
    };
}

/// A container of a subgrid of an item.
const crossed: Element = .{ .box = .{ .id = .named("lanes"), .classes = classes(&.{"lanes"}) }, .children = &.{
    .{ .box = .{ .classes = classes(&.{"subgrid"}) }, .children = &.{
        .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) } },
    } },
} };

test "left and right are the edges of the lines of a subgrid that run across those of its parent, css-align-3 §4.1" {
    const Case = struct {
        rules: []const u8,
        left: f32,
        right: f32,
    };
    // The rows of the parent are 24 and 72 pixels high.
    const cases = [_]Case{
        .{ .rules = "writing-mode: vertical-rl", .left = 24, .right = 76 },
        .{ .rules = "writing-mode: vertical-lr; direction: rtl", .left = 0, .right = 4 },
        .{ .rules = "writing-mode: sideways-lr", .left = 4, .right = 0 },
        .{ .rules = "writing-mode: sideways-lr; direction: rtl", .left = 76, .right = 24 },
    };
    for ([_][]const u8{ "justify-self", "justify-items" }) |property| for (cases) |case| for ([_][]const u8{ "left", "right" }, [_]f32{ case.left, case.right }) |side, expected| {
        errdefer std.debug.print("{s}: {s}, {s}\n", .{ property, side, case.rules });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.lanes {{ display: grid; grid-template: 24px 72px / 24px 72px; width: 96px }}
            \\.subgrid {{ display: grid-lanes; grid-template-columns: subgrid; grid-area: 1 / 1 / -1 / -1; {s} }}
            \\.item {{ grid-column: 2; width: 20px; height: 20px }}
            \\{s} {{ {s}: {s} }}
        , .{ case.rules, if (std.mem.eql(u8, property, "justify-self")) ".item" else ".subgrid", property, side });
        var window = try examples.open(&crossed, sheet);
        defer window.deinit();
        try testing.expectEqual(expected, examples.rect(&window, .named("item")).y - examples.rect(&window, .named("lanes")).y);
    };
}

test "an item in a subgrid of lanes takes its height from the width of its column where its own is a share (css-grid-3 §subgrids, css-sizing-4 §5.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"lanes"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"first"}) } },
        .{ .box = .{ .classes = classes(&.{"subgrid"}) }, .children = &.{
            .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) } },
        } },
    } };
    var window = try examples.open(&root,
        \\.lanes { display: grid-lanes; grid-template-columns: 50px 100px; fit-tolerance: 0; width: 150px }
        \\.first { display: block; grid-column: 1; height: 100px }
        \\.subgrid { display: grid; writing-mode: vertical-rl; grid: subgrid / auto; grid-column: span 1; overflow: hidden }
        \\.item { display: block; aspect-ratio: 1; height: 100% }
    );
    defer window.deinit();
    const item = examples.rect(&window, .named("item"));
    try testing.expectEqual(50, item.x);
    try testing.expectEqual(100, item.w);
    try testing.expectEqual(100, item.h);
}

test "an empty subgrid that finds its tracks has each of them hold the sides of its gaps" {
    const Case = struct {
        rules: []const u8,
        width: f32,
    };
    // Half of what the gap of 100 pixels has over the 20 of the container lies
    // on each side of it.
    const cases = [_]Case{
        .{ .rules = "", .width = (3 * 80) + (2 * 20) },
        .{ .rules = ".subgrid, .nested { grid-column: span 2 }", .width = (3 * 40) + (2 * 20) },
        .{ .rules = ".nested { margin-left: 70px }", .width = (3 * 110) + (2 * 20) },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer, "{s}\n{s}", .{
            \\.page { display: block; width: 900px }
            \\.lanes { display: grid-lanes; grid-template-columns: auto auto auto; gap: 20px; width: max-content }
            \\.subgrid, .nested { display: grid; grid-template-columns: subgrid; gap: 100px; grid-column: span 3 }
            \\.item { display: none }
            ,
            case.rules,
        });
        var window = try examples.open(&nested, sheet);
        defer window.deinit();
        try testing.expectEqual(case.width, examples.rect(&window, .named("lanes")).w);
    }
}

test "an item that stacking gives another lane stands as far from its pixel as the lane does" {
    const word: Element = .{ .box = .{ .classes = classes(&.{"item"}) }, .text = "a" };
    const items: Element = .{ .box = .{ .classes = classes(&.{"lanes"}) }, .children = &.{ word, word, word, word } };
    var window = try examples.open(&items,
        \\.lanes { display: grid-lanes; grid-template-columns: repeat(2, 100px); margin-left: 0.25px }
        \\.item { height: 60px }
        \\.item:nth-child(1) { height: 200px }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[0];
    var count: u32 = 0;
    for (tape.nodes.items(.kind), 0..) |kind, n| if (kind == .text) {
        try testing.expectEqual(0.25, tape.cornerOf(n).x);
        count += 1;
    };
    try testing.expectEqual(items.children.len, count);
}

const moved: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .classes = classes(&.{"lanes"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"above"}) } },
        .{ .box = .{ .id = .named("subgrid"), .classes = classes(&.{"subgrid"}) }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"item"}) } },
        } },
    } },
} };

test "a subgrid that stacking gives another lane has its edges on whole pixels" {
    var window = try examples.open(&moved,
        \\.page { display: block; width: 300px }
        \\.lanes { display: grid-lanes; grid-template-columns: min-content max-content; width: max-content }
        \\.above { grid-column: 1; width: 8px; height: 20px }
        \\.subgrid { display: grid-lanes; grid-template-columns: subgrid; border: 2px solid green }
        \\.item { width: 40.25px; height: 20px }
    );
    defer window.deinit();
    const subgrid = examples.rect(&window, .named("subgrid"));
    try testing.expectEqual([2]f32{ 44, 45 }, .{ subgrid.x, subgrid.w });
}
