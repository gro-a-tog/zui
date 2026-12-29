//! The lines in the gaps of grids, flex containers and columns (css-gaps-1),
//! as tests that cascade a sheet read at run time over a window's tree.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Rect = geometry.Rect;
const Element = examples.Element;
const classes = examples.classes;
const open = examples.open;

/// A box of class `name`, named after it, around `children`.
fn box(comptime name: []const u8, children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

/// Expects the rectangles of what is drawn in `color` to be `expected`, in
/// order.
fn expectDrawn(window: anytype, color: geometry.Color, expected: []const Rect) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var drawn: std.ArrayList(Rect) = .empty;
    defer drawn.deinit(testing.allocator);
    for (records) |record| if (std.meta.eql(record.color, color)) try drawn.append(testing.allocator, record.rect);
    try testing.expectEqualSlices(Rect, expected, drawn.items);
}

test "lines cross in the gaps of a grid, css-gaps-1 §3" {
    const four = [_]Element{ .{}, .{}, .{}, .{} };
    var window = try open(&box("page", &.{ box("text", &.{}), box("grid", &four) }),
        \\.page { display: block }
        \\.grid { display: grid; width: 100px; height: 60px; grid-template-columns: 1fr 1fr; gap: 10px; column-rule: 4px solid red; row-rule: 2px solid blue }
    );
    defer window.deinit();
    try expectDrawn(&window, .rgb(0xff0000), &.{.{ .x = 48, .y = 0, .w = 4, .h = 60 }});
    try expectDrawn(&window, .rgb(0x0000ff), &.{.{ .x = 0, .y = 29, .w = 100, .h = 2 }});
}

test "a line ends where two items of a flex line lie over each other, css-gaps-1 §3.1.2" {
    const items = [_]Element{ box("one", &.{}), box("two", &.{}), box("three", &.{}), box("four", &.{}) };
    var window = try open(&.{ .box = .{ .id = .named("flex"), .classes = classes(&.{"flex"}), .direction = .row, .gap = -4 }, .children = &items },
        \\.flex { flex-wrap: wrap; width: 100px; height: 60px; row-gap: 10px; row-rule: 2px solid blue; row-rule-break: intersection }
        \\.one, .two, .three, .four { width: 40px; height: 25px; flex-shrink: 0 }
    );
    defer window.deinit();
    try expectDrawn(&window, .rgb(0x0000ff), &.{.{ .x = 0, .y = 29, .w = 100, .h = 2 }});
}

const red: geometry.Color = .rgb(0xff0000);
const lime: geometry.Color = .rgb(0x00ff00);
const blue: geometry.Color = .rgb(0x0000ff);

/// A grid of two columns and three rows, 100 pixels square, whose gaps are 20
/// wide and 5 high.
const grid_sheet =
    \\.grid { display: grid; width: 100px; height: 100px; grid-template-columns: 1fr 1fr; grid-template-rows: repeat(3, 30px); gap: 5px 20px }
    \\
;

test "a gap takes the keywords of a line's width, css-gaps-1 §2.1" {
    var window = try open(&box("grid", &.{}), grid_sheet ++ ".grid { width: 101px; gap: medium thick; row-rule: thin solid red; row-rule-break: intersection }");
    defer window.deinit();
    // Rows of 30 pixels with 3 between them, and columns of 48 with 5.
    try expectDrawn(&window, red, &.{ .{ .x = 0, .y = 31, .w = 48, .h = 1 }, .{ .x = 53, .y = 31, .w = 48, .h = 1 }, .{ .x = 0, .y = 64, .w = 48, .h = 1 }, .{ .x = 53, .y = 64, .w = 48, .h = 1 } });
}

test "each gap takes its value of a list, css-gaps-1 §4.5" {
    var window = try open(&box("grid", &.{}),
        \\.grid { display: grid; width: 100px; height: 90px; grid-template-rows: repeat(5, 10px); row-gap: 10px }
        \\.grid { row-rule: 4px solid red, repeat(auto, 2px solid lime), 6px solid blue }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 0, .y = 13, .w = 100, .h = 4 }});
    try expectDrawn(&window, lime, &.{ .{ .x = 0, .y = 34, .w = 100, .h = 2 }, .{ .x = 0, .y = 54, .w = 100, .h = 2 } });
    try expectDrawn(&window, blue, &.{.{ .x = 0, .y = 72, .w = 100, .h = 6 }});
}

test "a list that does not fit its property is dropped whole, css-gaps-1 §4.5" {
    var window = try open(&box("grid", &.{}), grid_sheet ++
        \\.grid { row-rule: 2px solid red }
        \\.grid { row-rule-width: repeat(auto, 1px), repeat(auto, 3px); row-rule-color: repeat(0, lime); row-rule-style: solid, }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{ .{ .x = 0, .y = 32, .w = 100, .h = 2 }, .{ .x = 0, .y = 67, .w = 100, .h = 2 } });
}

test "`rule` sets both axes, and a line with no color takes the text's" {
    var window = try open(&box("grid", &.{}), grid_sheet ++
        \\.grid { color: blue; rule: 1px solid; row-rule-color: lime }
    );
    defer window.deinit();
    try expectDrawn(&window, blue, &.{.{ .x = 50, .y = 0, .w = 1, .h = 100 }});
    try expectDrawn(&window, lime, &.{ .{ .x = 0, .y = 32, .w = 100, .h = 1 }, .{ .x = 0, .y = 67, .w = 100, .h = 1 } });
}

test "a body declares the lines without a sheet" {
    const lines: style.gap_rules.Rules = .{ .column = .{ .widths = .{ .leading = &.{2} }, .styles = .{ .leading = &.{.solid} }, .colors = .{ .leading = &.{red} } } };
    const items = [_]Element{ box("item", &.{}), box("item", &.{}) };
    var window = try open(&.{ .box = .{ .direction = .row, .gap = 10, .lengths = &.{ .gap_rules = &lines } }, .children = &items },
        \\.item { width: 20px; height: 30px }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 24, .y = 0, .w = 2, .h = 30 }});
}

test "lines go around an item that spans a gap, css-gaps-1 §3.2" {
    const items = [_]Element{ box("wide", &.{}), box("item", &.{}), box("item", &.{}) };
    const page = box("grid", &items);
    const cases = [_]struct { []const u8, []const Rect }{
        .{ "normal", &.{.{ .x = 49, .y = 35, .w = 2, .h = 65 }} },
        .{ "none", &.{.{ .x = 49, .y = 0, .w = 2, .h = 100 }} },
        .{ "intersection", &.{ .{ .x = 49, .y = 35, .w = 2, .h = 30 }, .{ .x = 49, .y = 70, .w = 2, .h = 30 } } },
    };
    inline for (cases) |case| {
        var window = try open(&page, grid_sheet ++ ".wide { grid-column: span 2 } .grid { column-rule: 2px solid red; column-rule-break: " ++ case[0] ++ " }");
        defer window.deinit();
        try expectDrawn(&window, red, case[1]);
    }
}

test "insets move the ends of a line, a share of the gap that crosses there, css-gaps-1 §3.3" {
    var window = try open(&box("grid", &.{}), grid_sheet ++
        \\.grid { rule: 2px solid red; row-rule-color: blue; row-rule-break: intersection; row-rule-inset: 3px / 50%; column-rule-inset-cap: 7px -1px }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 49, .y = 7, .w = 2, .h = 94 }});
    try expectDrawn(&window, blue, &.{
        .{ .x = 3, .y = 32, .w = 27, .h = 2 }, .{ .x = 70, .y = 32, .w = 27, .h = 2 },
        .{ .x = 3, .y = 67, .w = 27, .h = 2 }, .{ .x = 70, .y = 67, .w = 27, .h = 2 },
    });
}

test "`overlap-join` has lines meet where they cross, css-gaps-1 §3.3" {
    const items = [_]Element{ box("wide", &.{}), box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("grid", &items), grid_sheet ++
        \\.wide { grid-column: span 2 }
        \\.grid { column-rule: 2px solid red; row-rule: 3px solid blue; column-rule-inset: overlap-join }
    );
    defer window.deinit();
    // It starts at the middle of the gap less half of the line there.
    try expectDrawn(&window, red, &.{.{ .x = 49, .y = 31, .w = 2, .h = 69 }});
}

test "a gap shows its line beside the items that ask for it, css-gaps-1 §3.4" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    const page = box("grid", &items);
    const cases = [_]struct { []const u8, []const Rect }{
        .{ "all", &.{.{ .x = 49, .y = 0, .w = 2, .h = 100 }} },
        .{ "around", &.{.{ .x = 49, .y = 0, .w = 2, .h = 65 }} },
        .{ "between", &.{.{ .x = 49, .y = 0, .w = 2, .h = 30 }} },
    };
    inline for (cases) |case| {
        var window = try open(&page, grid_sheet ++ ".grid { column-rule: 2px solid red; column-rule-visibility-items: " ++ case[0] ++ " }");
        defer window.deinit();
        try expectDrawn(&window, red, case[1]);
    }
}

test "`rule-overlap` says which lines lie on top, css-gaps-1 §3.5" {
    inline for (.{ .{ "row-over-column", blue }, .{ "column-over-row", red } }) |case| {
        var window = try open(&box("grid", &.{}), grid_sheet ++ ".grid { column-rule: 2px solid red; row-rule: 2px solid blue; rule-overlap: " ++ case[0] ++ " }");
        defer window.deinit();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(case[1], records[records.len - 1].color);
    }
}

test "lines lie over the background of their container and under its items, css-gaps-1 §3" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("grid", &items), grid_sheet ++
        \\.grid { column-rule: 2px solid red; background: lime }
        \\.item { background: blue; margin: 0 -20px }
    );
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var order: [4]geometry.Color = undefined;
    var len: usize = 0;
    for (records) |record| {
        if (record.color.a == 0 or len == order.len) continue;
        order[len] = record.color;
        len += 1;
    }
    try testing.expectEqualSlices(geometry.Color, &.{ lime, red, blue, blue }, order[0..len]);
}

test "lines follow the items of a flex container that wraps, css-gaps-1 §3.1" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    const page = box("flex", &items);
    const base = ".item { width: 40px; height: 20px } .flex { display: flex; flex-direction: row; flex-wrap: wrap; width: 100px; height: 50px; gap: 10px; align-content: start; column-rule: 2px solid red; row-rule: 2px solid blue } ";
    // One line has two items, whose gap is all that the column rule fills.
    const cases = [_]struct { []const u8, Rect, Rect }{
        .{ "", .{ .x = 44, .y = 0, .w = 2, .h = 20 }, .{ .x = 0, .y = 24, .w = 100, .h = 2 } },
        .{ ".flex { flex-direction: row-reverse }", .{ .x = 54, .y = 0, .w = 2, .h = 20 }, .{ .x = 0, .y = 24, .w = 100, .h = 2 } },
        .{ ".flex { flex-wrap: wrap-reverse }", .{ .x = 44, .y = 30, .w = 2, .h = 20 }, .{ .x = 0, .y = 24, .w = 100, .h = 2 } },
        .{ ".flex { align-content: space-between; height: 80px }", .{ .x = 44, .y = 0, .w = 2, .h = 20 }, .{ .x = 0, .y = 39, .w = 100, .h = 2 } },
        .{ ".flex { flex-wrap: nowrap; justify-content: space-between; width: 200px }", .{ .x = 59, .y = 0, .w = 2, .h = 50 }, .{} },
    };
    inline for (cases, 0..) |case, i| {
        var window = try open(&page, base ++ case[0]);
        defer window.deinit();
        if (i + 1 == cases.len) {
            try expectDrawn(&window, red, &.{ case[1], .{ .x = 139, .y = 0, .w = 2, .h = 50 } });
            try expectDrawn(&window, blue, &.{});
        } else {
            try expectDrawn(&window, red, &.{case[1]});
            try expectDrawn(&window, blue, &.{case[2]});
        }
    }
}

test "a line stands in the middle of a gap at a fraction of a pixel" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("flex", &items),
        \\.flex { display: flex; flex-direction: row; width: 100px; height: 10px; gap: 5px; column-rule: 3px solid red }
        \\.item { flex: 1 }
    );
    defer window.deinit();
    // The gaps start at 30 and at 65, and the lines one pixel after that.
    try expectDrawn(&window, red, &.{ .{ .x = 31, .y = 0, .w = 3, .h = 10 }, .{ .x = 66, .y = 0, .w = 3, .h = 10 } });
}

test "lines turn with the writing mode of their container, css-gaps-1 §2" {
    var window = try open(&box("page", &.{box("grid", &.{})}),
        \\.page { display: block }
        \\.grid { display: grid; writing-mode: vertical-rl; width: 60px; height: 100px; grid-template-columns: 60px 30px; grid-template-rows: 20px 30px; gap: 10px }
        \\.grid { column-rule: 2px solid red; row-rule: 4px solid blue }
    );
    defer window.deinit();
    // Its columns go down, and its rows from the right.
    try expectDrawn(&window, red, &.{.{ .x = 0, .y = 64, .w = 60, .h = 2 }});
    try expectDrawn(&window, blue, &.{.{ .x = 33, .y = 0, .w = 4, .h = 100 }});
}

test "a list goes from the right where columns do" {
    var window = try open(&box("page", &.{box("grid", &.{})}),
        \\.page { display: block }
        \\.grid { display: grid; direction: rtl; width: 100px; grid-template-columns: 10px 20px 50px; grid-template-rows: 10px; column-gap: 10px }
        \\.grid { column-rule: 2px solid; column-rule-color: red, blue }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 84, .y = 0, .w = 2, .h = 10 }});
    try expectDrawn(&window, blue, &.{.{ .x = 54, .y = 0, .w = 2, .h = 10 }});
}

test "columns break the lines of a grid, css-gaps-1 §3.6" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    const base =
        \\.columns { display: block; width: 210px; height: 50px; columns: 2; column-gap: 10px; column-fill: auto }
        \\.grid { display: grid; grid-template-rows: repeat(4, 20px); row-gap: 10px; row-rule: 2px solid; row-rule-color: red, blue, lime }
        \\
    ;
    // The second gap is at the break, and takes its color without a line.
    inline for (.{ box("grid", &items), box("grid", &.{}) }) |grid| {
        var window = try open(&box("columns", &.{grid}), base);
        defer window.deinit();
        try expectDrawn(&window, red, &.{.{ .x = 0, .y = 24, .w = 100, .h = 2 }});
        try expectDrawn(&window, blue, &.{});
        try expectDrawn(&window, lime, &.{.{ .x = 110, .y = 24, .w = 100, .h = 2 }});
    }
    // Its rows go on where a height of its own ends its box.
    var window = try open(&box("columns", &.{box("grid", &items)}), base ++ ".grid { height: 30px }");
    defer window.deinit();
    try expectDrawn(&window, lime, &.{.{ .x = 110, .y = 24, .w = 100, .h = 2 }});
}

test "columns break the lines of a flex container" {
    const items = [_]Element{ box("short", &.{}), box("tall", &.{}), box("short", &.{}) };
    var window = try open(&box("columns", &.{box("flex", &items)}),
        \\.columns { display: block; width: 210px; height: 50px; columns: 2; column-gap: 10px; column-fill: auto }
        \\.flex { display: flex; flex-direction: row; gap: 10px; align-items: start; column-rule: 2px solid; column-rule-color: red, blue }
        \\.short { width: 20px; height: 20px }
        \\.tall { width: 20px; height: 80px }
    );
    defer window.deinit();
    // The item at the end of the second gap is in the first column alone.
    try expectDrawn(&window, red, &.{ .{ .x = 24, .y = 0, .w = 2, .h = 50 }, .{ .x = 134, .y = 0, .w = 2, .h = 30 } });
    try expectDrawn(&window, blue, &.{.{ .x = 54, .y = 0, .w = 2, .h = 50 }});
}

test "a container that no break goes through has its lines in one column, css-break-3 §3" {
    const items: [4]Element = @splat(box("item", &.{}));
    const base =
        \\.columns { display: block; width: 210px; height: 40px; columns: 2; column-gap: 10px; column-fill: auto }
        \\.item { width: 20px; height: 10px }
        \\.kept { gap: 10px; width: 50px; padding: 5px 0; column-rule: 2px solid red; row-rule: 4px solid blue }
        \\
    ;
    const Case = struct { []const u8, []const Rect, []const Rect };
    const upright: Rect = .{ .x = 24, .y = 5, .w = 2, .h = 30 };
    const level: Rect = .{ .x = 0, .y = 18, .w = 50, .h = 4 };
    // The line between two items of a flex line is as high as that.
    const parts = [_]Rect{ .{ .x = 24, .y = 5, .w = 2, .h = 10 }, .{ .x = 24, .y = 25, .w = 2, .h = 10 } };
    const lanes = [_]Rect{ .{ .x = 0, .y = 18, .w = 20, .h = 4 }, .{ .x = 30, .y = 18, .w = 20, .h = 4 } };
    inline for ([_]Case{
        .{ "display: flex; flex-flow: row wrap", &parts, &.{level} },
        .{ "display: grid; grid-template-columns: 20px 20px", &.{upright}, &.{level} },
        .{ "display: grid-lanes; grid-template-columns: 20px 20px", &.{upright}, &lanes },
    }) |case| {
        const display, const between, const across = case;
        errdefer std.debug.print("{s}\n", .{display});
        const sheet = base ++ ".kept { " ++ display ++ " } ";
        // A break takes the gap between the rows, whose line then goes.
        var window = try open(&box("columns", &.{box("kept", &items)}), sheet ++ ".columns { height: 20px }");
        defer window.deinit();
        try expectDrawn(&window, blue, &.{});
        try window.setSheet(sheet ++ ".kept { overflow: hidden }", null);
        try window.frame();
        try expectDrawn(&window, red, between);
        try expectDrawn(&window, blue, across);
    }
}

test "a line as wide as its gap meets the boxes beside it in each column" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("columns", &.{box("grid", &items)}),
        \\.columns { display: block; width: 100px; height: 20px; columns: 3; column-gap: 0; column-fill: auto }
        \\.grid { display: grid; grid-template-columns: 1fr 1fr; grid-auto-rows: 20px; column-gap: 10px; column-rule: 10px solid red }
        \\.item { background: blue }
    );
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var edges: std.ArrayList(f32) = .empty;
    defer edges.deinit(testing.allocator);
    for (records) |record| if (std.meta.eql(record.color, blue)) try edges.appendSlice(testing.allocator, &.{ record.rect.x, record.rect.x + record.rect.w });
    var lines: usize = 0;
    for (records) |record| if (std.meta.eql(record.color, red)) {
        try testing.expect(std.mem.findScalar(f32, edges.items, record.rect.x) != null);
        try testing.expect(std.mem.findScalar(f32, edges.items, record.rect.x + record.rect.w) != null);
        lines += 1;
    };
    try testing.expectEqual(3, lines);
}

test "a subgrid draws lines in the gaps it takes, css-gaps-1 §3" {
    const inner = [_]Element{ box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("grid", &.{box("sub", &inner)}), grid_sheet ++
        \\.sub { display: grid; grid-column: span 2; grid-template-columns: subgrid; column-rule: 2px solid red }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 49, .y = 0, .w = 2, .h = 30 }});
}

test "columns break a subgrid where they break the rows it takes, css-gaps-1 §3.6" {
    const items = comptime [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    const base =
        \\.columns { display: block; width: 210px; height: 50px; columns: 2; column-gap: 10px; column-fill: auto }
        \\.grid { display: grid; grid-template-rows: repeat(4, 20px); row-gap: 10px; row-rule: 2px solid red }
        \\.sub { display: grid; grid-row: span 3; grid-template-rows: subgrid; row-rule: 2px solid lime; background: aqua }
        \\.item { background: blue }
        \\
    ;
    // The third row starts the second column. It takes what the column left of
    // the gap over it, which the subgrid spans, but the box of the subgrid does
    // not, as in Chromium.
    const under: Rect = .{ .x = 110, .y = 34, .w = 100, .h = 2 };
    const cases = [_]struct { []const u8, []const Element, f32, []const Rect, []const Rect }{
        .{ "", &.{}, 20, &.{.{ .x = 0, .y = 24, .w = 100, .h = 2 }}, &.{} },
        .{ "", &items, 20, &.{.{ .x = 0, .y = 24, .w = 100, .h = 2 }}, &.{ .{ .x = 0, .y = 0, .w = 100, .h = 20 }, .{ .x = 0, .y = 30, .w = 100, .h = 20 }, .{ .x = 110, .y = 0, .w = 100, .h = 20 } } },
        .{ ".sub { row-gap: 20px }", &items, 15, &.{.{ .x = 0, .y = 24, .w = 100, .h = 2 }}, &.{ .{ .x = 0, .y = 0, .w = 100, .h = 15 }, .{ .x = 0, .y = 35, .w = 100, .h = 10 }, .{ .x = 110, .y = 0, .w = 100, .h = 15 } } },
    };
    inline for (cases) |case| {
        errdefer std.debug.print("{s} {d}\n", .{ case[0], case[1].len });
        var window = try open(&box("columns", &.{box("grid", &.{box("sub", case[1])})}), base ++ case[0]);
        defer window.deinit();
        try expectDrawn(&window, red, &.{under});
        try expectDrawn(&window, .rgb(0x00ffff), &.{ .{ .x = 0, .y = 0, .w = 100, .h = 50 }, .{ .x = 110, .y = 0, .w = 100, .h = case[2] } });
        try expectDrawn(&window, lime, case[3]);
        try expectDrawn(&window, blue, case[4]);
    }
}

/// Two columns of 40 pixels with 20 between them, in tiers 30 high with 10
/// between those.
const column_sheet =
    \\.columns { display: block; width: 100px; columns: 2; column-height: 30px; column-wrap: wrap; column-fill: auto; gap: 10px 20px }
    \\.item { height: 30px }
    \\.half { height: 15px }
    \\.across { column-span: all; height: 10px }
    \\
;

test "lines stand between the columns of each tier and between the tiers, css-gaps-1 §3.2" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    const base = column_sheet ++ ".columns { column-rule: 2px solid red; row-rule: 4px solid; row-rule-color: blue, lime } ";
    const upper: Rect = .{ .x = 49, .y = 0, .w = 2, .h = 30 };
    const lower: Rect = .{ .x = 49, .y = 40, .w = 2, .h = 30 };
    // The last tier has one column.
    const cases = [_]struct { []const u8, []const Rect, []const Rect }{
        .{ "", &.{ upper, lower }, &.{.{ .x = 0, .y = 73, .w = 100, .h = 4 }} },
        .{ "rule-break: none", &.{.{ .x = 49, .y = 0, .w = 2, .h = 70 }}, &.{.{ .x = 0, .y = 73, .w = 100, .h = 4 }} },
        .{ "rule-visibility-items: all", &.{ upper, lower, .{ .x = 49, .y = 80, .w = 2, .h = 30 } }, &.{.{ .x = 0, .y = 73, .w = 100, .h = 4 }} },
        .{ "rule-visibility-items: between", &.{ upper, lower }, &.{.{ .x = 0, .y = 73, .w = 40, .h = 4 }} },
        .{ "row-rule-break: intersection; row-rule-inset: 1px / 5px", &.{ upper, lower }, &.{ .{ .x = 1, .y = 73, .w = 34, .h = 4 }, .{ .x = 65, .y = 73, .w = 34, .h = 4 } } },
        .{ "column-rule-inset: overlap-join", &.{ .{ .x = 49, .y = 0, .w = 2, .h = 37 }, .{ .x = 49, .y = 33, .w = 2, .h = 44 } }, &.{.{ .x = 0, .y = 73, .w = 100, .h = 4 }} },
    };
    inline for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try open(&box("columns", &items), base ++ ".columns { " ++ case[0] ++ " }");
        defer window.deinit();
        try expectDrawn(&window, red, case[1]);
        try expectDrawn(&window, lime, case[2]);
    }
}

test "a line ends at what spans the columns, css-gaps-1 §3.2" {
    // The row under the element that spans them has one column.
    const items = [_]Element{ box("half", &.{}), box("half", &.{}), box("across", &.{}), box("half", &.{}) };
    const cases = [_]struct { []const u8, []const Rect }{
        .{ "", &.{.{ .x = 49, .y = 0, .w = 2, .h = 15 }} },
        .{ "column-rule-inset: 3px / 50%", &.{.{ .x = 49, .y = 3, .w = 2, .h = 9 }} },
        .{ "rule-visibility-items: around", &.{ .{ .x = 49, .y = 0, .w = 2, .h = 15 }, .{ .x = 49, .y = 25, .w = 2, .h = 15 } } },
        .{ "rule-visibility-items: around; rule-break: none", &.{.{ .x = 49, .y = 0, .w = 2, .h = 40 }} },
        .{ "rule-break: none", &.{.{ .x = 49, .y = 0, .w = 2, .h = 25 }} },
    };
    inline for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try open(&box("columns", &items), column_sheet ++ ".columns { column-height: auto; column-rule: 2px solid red; " ++ case[0] ++ " }");
        defer window.deinit();
        try expectDrawn(&window, red, case[1]);
    }
}

test "`all` shows lines beside the columns that a count asks for, css-gaps-1 §3.4" {
    inline for (.{ .{ "columns: 3", 2 }, .{ "columns: 40px", 0 } }) |case| {
        var window = try open(&box("columns", &.{box("item", &.{})}), ".columns { display: block; width: 160px; height: 50px; column-fill: auto; column-gap: 20px; column-rule: 2px solid red; rule-visibility-items: all; " ++ case[0] ++ " } .item { height: 30px }");
        defer window.deinit();
        const both = [_]Rect{ .{ .x = 49, .y = 0, .w = 2, .h = 50 }, .{ .x = 109, .y = 0, .w = 2, .h = 50 } };
        try expectDrawn(&window, red, both[0..case[1]]);
    }
}

test "a gap that a break took keeps its place in a list, css-gaps-1 §3.6" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("outer", &.{box("columns", &items)}), column_sheet ++
        \\.outer { display: block; width: 210px; height: 75px; columns: 2; column-gap: 10px; column-fill: auto }
        \\.columns { column-count: 1; row-rule: 2px solid; row-rule-color: red, blue, lime }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 0, .y = 34, .w = 100, .h = 2 }});
    try expectDrawn(&window, blue, &.{});
    try expectDrawn(&window, lime, &.{.{ .x = 110, .y = 34, .w = 100, .h = 2 }});
}

test "columns and their lines go from the right to the left, css-multicol-1 §3" {
    const items = [_]Element{ box("item", &.{}), box("item", &.{}), box("item", &.{}) };
    var window = try open(&box("page", &.{box("columns", &items)}),
        \\.page { display: block }
        \\.columns { display: block; direction: rtl; width: 100px; height: 20px; columns: 3; column-fill: auto; column-gap: 20px; column-rule: 2px solid; column-rule-color: red, blue }
        \\.item { height: 20px; width: 10px; background: lime }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 69, .y = 0, .w = 2, .h = 20 }});
    try expectDrawn(&window, blue, &.{.{ .x = 29, .y = 0, .w = 2, .h = 20 }});
    try expectDrawn(&window, lime, &.{ .{ .x = 90, .y = 0, .w = 10, .h = 20 }, .{ .x = 50, .y = 0, .w = 10, .h = 20 }, .{ .x = 10, .y = 0, .w = 10, .h = 20 } });
}

/// A list, chips that wrap, a grid of figures and columns, with lines between all
/// of them.
const Lines = struct {
    pub const Props = struct { revision: *const u32 };

    pub fn render(_: *Lines, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        inline for (.{ "list", "chips", "figures", "columns" }, .{ "row", "chip", "cell", "chip" }) |name, item| {
            const container = ui.open(.{ .classes = classes(&.{name}) });
            defer ui.close(container);
            for (0..12) |_| ui.close(ui.open(.{ .classes = classes(&.{item}), .background = if (props.revision.* % 2 == 0) red else blue }));
        }
    }
};

test "a warm frame with lines in its gaps allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var revision: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Lines, .{ .revision = &revision }, .{ .sheet =
        \\.page { display: flex; flex-direction: column; gap: 10px; width: 300px }
        \\.list { display: flex; flex-direction: column; gap: 5px; row-rule: 1px solid red }
        \\.chips { display: flex; flex-flow: row wrap; gap: 5px 9px; column-rule: 2px dotted blue; row-rule: 1px solid red; row-rule-break: intersection }
        \\.figures { display: grid; grid-template-columns: 2fr 1fr 1fr; gap: 5px 9px; row-rule: 2px solid red, repeat(auto, 1px solid blue); column-rule: 1px solid red; column-rule-inset: 2px }
        \\.columns { display: block; columns: 3; column-height: 20px; column-wrap: wrap; gap: 5px; rule: 1px solid red }
        \\.row { height: 10px }
        \\.chip { width: 60px; height: 10px }
        \\.cell { height: 10px }
    });
    defer window.deinit();
    for (0..2) |_| {
        revision += 1;
        window.invalidate();
        try window.frame();
    }
    for (0..3) |_| {
        revision += 1;
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
    }
    try testing.expect(window.core.views.items(.tape)[Core.root].layout_scratch.?.gaps.?.noted.items.len != 0);
}
