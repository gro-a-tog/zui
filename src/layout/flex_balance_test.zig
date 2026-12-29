//! Flex containers whose lines balance, laid out in a window that a sheet
//! styles (css-flexbox-2 §5.2, §5.3 and §9.3.1).

const std = @import("std");
const testing = std.testing;
const Rect = @import("../geometry.zig").Rect;
const examples = @import("../css/cascade/examples.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Element = examples.Element;
const classes = examples.classes;
const TestWindow = @import("../testing.zig").Window;

fn box(comptime name: []const u8, children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{ name, "item" }) }, .children = children };
}

fn flex(children: []const Element) Element {
    return .{ .box = .{ .id = .named("flex"), .classes = classes(&.{"flex"}) }, .children = children };
}

const three: []const Element = &.{ box("a", &.{}), box("b", &.{}), box("c", &.{}) };
const four: []const Element = three ++ &[_]Element{box("d", &.{})};
/// An item whose lines hold two boxes.
const lined: []const Element = &.{.{ .box = .{ .id = .named("a"), .classes = classes(&.{"lined"}) }, .is_paragraph = true, .children = &.{ box("b", &.{}), box("c", &.{}) } }};

/// A box, with its left and its top edge, its width and its height.
const Place = struct { Tape.Id, [4]f32 };

/// Expects the sheet `css` to put the boxes of `content` at `expected`.
fn expectPlaces(content: Element, css: []const u8, expected: []const Place) !void {
    errdefer std.debug.print("{s}\n", .{css});
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{content} };
    const sheet = try testing.allocator.printSentinel(".page {{ display: flow-root; width: 400px; height: 300px }}\n.flex {{ display: flex; flex-direction: row }}\n.lined {{ display: flow-root; line-height: 0 }}\n{s}", .{css}, 0);
    defer testing.allocator.free(sheet);
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    for (expected, 0..) |place, index| {
        const name, const rect = place;
        errdefer std.debug.print("place {d}\n", .{index});
        const found: Rect = examples.rect(&window, name);
        try testing.expectEqual(rect, .{ found.x, found.y, found.w, found.h });
    }
}

test "the lines of a row leave alike as much room (css-flexbox-2 §9.3.1)" {
    const cases = [_]struct { []const u8, []const Place }{
        .{ "flex-wrap: wrap", &.{ .{ .named("b"), .{ 30, 0, 30, 10 } }, .{ .named("c"), .{ 60, 0, 30, 10 } }, .{ .named("d"), .{ 0, 10, 30, 10 } } } },
        .{ "flex-wrap: balance", &.{ .{ .named("b"), .{ 30, 0, 30, 10 } }, .{ .named("c"), .{ 0, 10, 30, 10 } }, .{ .named("d"), .{ 30, 10, 30, 10 } } } },
        .{ "flex-wrap: wrap-reverse balance", &.{ .{ .named("a"), .{ 0, 10, 30, 10 } }, .{ .named("b"), .{ 30, 10, 30, 10 } }, .{ .named("c"), .{ 0, 0, 30, 10 } } } },
        .{ "flex-flow: row-reverse balance", &.{ .{ .named("a"), .{ 70, 0, 30, 10 } }, .{ .named("b"), .{ 40, 0, 30, 10 } }, .{ .named("c"), .{ 70, 10, 30, 10 } } } },
        .{ "flex-wrap: balance; gap: 10%", &.{ .{ .named("b"), .{ 40, 0, 30, 10 } }, .{ .named("c"), .{ 0, 10, 30, 10 } }, .{ .named("d"), .{ 40, 10, 30, 10 } } } },
        // More lines than the items need.
        .{ "flex-wrap: balance; flex-line-count: 3", &.{ .{ .named("b"), .{ 30, 0, 30, 10 } }, .{ .named("c"), .{ 0, 10, 30, 10 } }, .{ .named("d"), .{ 0, 20, 30, 10 } } } },
        .{ "flex-wrap: balance; flex-line-count: 9", &.{ .{ .named("b"), .{ 0, 10, 30, 10 } }, .{ .named("d"), .{ 0, 30, 30, 10 } } } },
        // Which a container that does not balance has no use for.
        .{ "flex-wrap: wrap; flex-line-count: 3", &.{ .{ .named("c"), .{ 60, 0, 30, 10 } }, .{ .named("d"), .{ 0, 10, 30, 10 } } } },
        .{ "display: -webkit-box; flex-wrap: balance", &.{ .{ .named("b"), .{ 30, 0, 30, 10 } }, .{ .named("d"), .{ 90, 0, 30, 10 } } } },
    };
    for (cases) |case| {
        const css, const places = case;
        const sheet = try testing.allocator.print(".flex {{ width: 100px; {s} }} .item {{ width: 30px; height: 10px; flex-shrink: 0 }}", .{css});
        defer testing.allocator.free(sheet);
        try expectPlaces(flex(four), sheet, places);
    }
    try expectPlaces(flex(four), ".flex { flex-wrap: balance; width: 100px } .item { flex: 1 1 30px; height: 10px }", &.{
        .{ .named("a"), .{ 0, 0, 50, 10 } }, .{ .named("b"), .{ 50, 0, 50, 10 } }, .{ .named("c"), .{ 0, 10, 50, 10 } },
    });
    try expectPlaces(flex(four), ".flex { flex-wrap: balance; width: 100px } .item { width: 30px; height: 10px } .a { order: 1; width: 90px }", &.{
        .{ .named("a"), .{ 0, 10, 90, 10 } }, .{ .named("b"), .{ 0, 0, 30, 10 } }, .{ .named("d"), .{ 60, 0, 30, 10 } },
    });
    // An item is no shorter than nothing.
    try expectPlaces(flex(four), ".flex { flex-wrap: balance; width: 100px } .item { width: 40px; height: 10px } .b { margin-left: -60px }", &.{
        .{ .named("b"), .{ -20, 0, 40, 10 } }, .{ .named("c"), .{ 20, 0, 40, 10 } }, .{ .named("d"), .{ 0, 10, 40, 10 } },
    });
}

test "a container that balances is as long as its longest line (css-flexbox-2 §5.3)" {
    try expectPlaces(flex(three), ".flex { width: max-content; flex-wrap: balance; flex-line-count: 2; gap: 20px } .item { width: 40px; height: 10px }", &.{
        .{ .named("flex"), .{ 0, 0, 100, 40 } }, .{ .named("b"), .{ 60, 0, 40, 10 } }, .{ .named("c"), .{ 0, 30, 40, 10 } },
    });
    try expectPlaces(flex(three), ".flex { width: min-content; flex-wrap: balance; flex-line-count: 2 } .item { width: 40px; height: 10px }", &.{
        .{ .named("flex"), .{ 0, 0, 40, 30 } }, .{ .named("c"), .{ 0, 20, 40, 10 } },
    });
    const column = ".flex { width: max-content; flex-flow: column balance; ";
    try expectPlaces(flex(three), column ++ "flex-line-count: 2; gap: 20px } .item { width: 40px; height: 40px } .a { height: 80px }", &.{
        .{ .named("flex"), .{ 0, 0, 100, 100 } }, .{ .named("a"), .{ 0, 0, 40, 80 } }, .{ .named("b"), .{ 60, 0, 40, 40 } }, .{ .named("c"), .{ 60, 60, 40, 40 } },
    });
    const small = " } .item { width: 20px; height: 20px }";
    try expectPlaces(flex(four), column ++ "max-height: 70px" ++ small, &.{
        .{ .named("flex"), .{ 0, 0, 40, 40 } }, .{ .named("b"), .{ 0, 20, 20, 20 } }, .{ .named("c"), .{ 20, 0, 20, 20 } },
    });
    try expectPlaces(flex(four), column ++ "max-height: 70px; flex-line-count: 3" ++ small, &.{
        .{ .named("flex"), .{ 0, 0, 60, 40 } }, .{ .named("b"), .{ 0, 20, 20, 20 } }, .{ .named("c"), .{ 20, 0, 20, 20 } }, .{ .named("d"), .{ 40, 0, 20, 20 } },
    });
    try expectPlaces(flex(four), column ++ "height: 70px" ++ small, &.{
        .{ .named("flex"), .{ 0, 0, 40, 70 } }, .{ .named("b"), .{ 0, 20, 20, 20 } }, .{ .named("c"), .{ 20, 0, 20, 20 } },
    });
    // Its lines have no end, and are as long as its content.
    try expectPlaces(flex(four), column ++ "flex-line-count: 2; height: calc-size(auto, size + 10px)" ++ small, &.{
        .{ .named("flex"), .{ 0, 0, 40, 50 } }, .{ .named("b"), .{ 0, 20, 20, 20 } }, .{ .named("c"), .{ 20, 0, 20, 20 } },
    });
}

test "a container that balances holds others that do" {
    const inside = [_]Element{
        .{ .box = .{ .id = .named("first"), .classes = classes(&.{"lines"}) }, .children = &.{ box("a", &.{}), box("b", &.{}), box("c", &.{}), box("d", &.{}) } },
        .{ .box = .{ .id = .named("second"), .classes = classes(&.{"lines"}) }, .children = &.{ box("e", &.{}), box("f", &.{}) } },
        .{ .box = .{ .id = .named("third"), .classes = classes(&.{"wide"}) } },
    };
    try expectPlaces(flex(&inside),
        \\.flex { width: max-content; flex-wrap: balance; flex-line-count: 2; gap: 10px }
        \\.lines { display: flex; flex-flow: column balance; flex-line-count: 2 }
        \\.item { width: 20px; height: 20px }
        \\.wide { width: 50px; height: 10px }
    , &.{
        .{ .named("flex"), .{ 0, 0, 90, 60 } },    .{ .named("first"), .{ 0, 0, 40, 40 } }, .{ .named("c"), .{ 20, 0, 20, 20 } },
        .{ .named("second"), .{ 50, 0, 40, 20 } }, .{ .named("f"), .{ 70, 0, 20, 20 } },    .{ .named("third"), .{ 0, 50, 50, 10 } },
    });
}

test "each of the lines that `flex-line-count` asks for has as much of the room across for an item (css-flexbox-2 §5.3)" {
    const css = "; flex-line-count: 2; width: 220px; height: 100px; column-gap: 20px; align-items: flex-start; align-content: flex-start } .item { display: inline-block; vertical-align: top; width: 100px; height: 20px }";
    for ([_]struct { []const u8, [4]f32 }{
        .{ ".flex { flex-flow: column balance", .{ 0, 0, 100, 40 } },
        // Whether the container balances or not.
        .{ ".flex { flex-flow: column wrap", .{ 0, 0, 100, 40 } },
        .{ ".lined { width: fit-content } .flex { flex-flow: column wrap", .{ 0, 0, 100, 40 } },
        .{ ".flex { flex-flow: column nowrap", .{ 0, 0, 200, 20 } },
        // A share is of the container.
        .{ ".lined { width: 50%; height: 10px } .flex { flex-flow: column wrap", .{ 0, 0, 110, 10 } },
    }) |case| {
        const start, const expected = case;
        const sheet = try testing.allocator.print("{s}{s}", .{ start, css });
        defer testing.allocator.free(sheet);
        try expectPlaces(flex(lined), sheet, &.{.{ .named("a"), expected }});
    }
    // An item that fits its content does so before the column has its lines.
    try expectPlaces(flex(lined), ".flex { flex-flow: column wrap; width: 100px; height: 100px } .lined { width: fit-content } .item { display: inline-block; vertical-align: top; width: 100px; height: 20px }", &.{
        .{ .named("a"), .{ 0, 0, 100, 40 } },
    });
    // Along lines that run down, the room is the height of a row.
    try expectPlaces(flex(lined),
        \\.flex { flex-wrap: balance; flex-line-count: 2; height: 220px; gap: 20px; align-items: flex-start; align-content: flex-start }
        \\.lined { writing-mode: vertical-rl }
        \\.item { display: inline-block; vertical-align: top; width: 20px; height: 100px }
    , &.{ .{ .named("a"), .{ 0, 0, 40, 100 } }, .{ .named("b"), .{ 20, 0, 20, 100 } }, .{ .named("c"), .{ 0, 0, 20, 100 } } });
}

test "a column whose lines balance has the baseline of its first or last line (css-flexbox-1 §8.5)" {
    const outer = [_]Element{
        .{ .box = .{ .classes = classes(&.{"lines"}) }, .children = four },
        .{ .box = .{ .id = .named("beside"), .classes = classes(&.{"beside"}) } },
    };
    const css =
        \\.lines { display: flex; flex-flow: column balance; height: 60px; justify-content: flex-end; align-items: flex-start }
        \\.item { width: 20px; height: 20px }
        \\.d { height: 10px }
        \\.beside { width: 10px; height: 10px }
        \\
    ;
    try expectPlaces(flex(&outer), css ++ ".flex { align-items: baseline }", &.{ .{ .named("a"), .{ 0, 20, 20, 20 } }, .{ .named("beside"), .{ 40, 30, 10, 10 } } });
    try expectPlaces(flex(&outer), css ++ ".flex { align-items: last baseline } .lines { justify-content: flex-start }", &.{
        .{ .named("c"), .{ 20, 0, 20, 20 } }, .{ .named("d"), .{ 20, 20, 20, 10 } }, .{ .named("beside"), .{ 40, 20, 10, 10 } },
    });
}

/// A row and a column whose lines balance.
const Lines = struct {
    pub const Props = struct {};

    pub fn render(_: *Lines, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        inline for (.{ "row", "column" }) |name| {
            const lines = ui.open(.{ .classes = &.{.named(name)} });
            defer ui.close(lines);
            for (0..9) |_| ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
    }
};

test "a warm frame of lines that balance allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Lines, .{}, .{ .sheet =
        \\.row { display: flex; flex-flow: row balance; width: 100px }
        \\.column { display: flex; flex-flow: column balance; flex-line-count: 4 }
        \\.item { width: 30px; height: 10px }
    });
    defer window.deinit();
    for (0..4) |frame| {
        const before = failing;
        window.invalidate();
        try window.frame();
        if (frame > 1) try testing.expectEqual(before.allocations, failing.allocations);
    }
}
