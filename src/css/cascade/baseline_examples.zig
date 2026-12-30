//! The baselines that a box gives the row it is in (css-align-3 §9.1), as
//! tests of what a user of zui sees. Each declares elements in a window on the
//! testing backend, styles it with a sheet read at run time as `examples.zig`
//! does, and reads back where they stand.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const TestWindow = @import("../../testing.zig").Window;
const Element = examples.Element;

/// An element with the class `name`, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .classes = examples.classes(&.{name}) }, .children = children };
}

fn named(comptime id: []const u8, comptime class: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(id), .classes = examples.classes(&.{class}) }, .children = children };
}

/// How far below the top of a box its first and its last baseline lie.
const Baselines = struct { first: f32, last: f32 };

/// Expects `expected` of a box with the class `subject` that holds `children`
/// under `sheet`: beside a box whose baseline is its bottom edge, in a row that
/// lines up first baselines and in one that lines up last ones.
fn expectBaselines(comptime children: []const Element, comptime sheet: []const u8, expected: Baselines) !void {
    const root = comptime box("root", &.{
        box("first", &.{ named("first mark", "mark", &.{}), named("first subject", "subject", children) }),
        box("last", &.{ named("last mark", "mark", &.{}), named("last subject", "subject", children) }),
    });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.first { display: flex; flex-direction: row; align-items: baseline }
        \\.last { display: flex; flex-direction: row; align-items: last baseline }
        \\.mark { width: 10px; height: 100px }
        \\
    ++ sheet);
    defer window.deinit();
    const found: Baselines = .{ .first = apart(&window, "first"), .last = apart(&window, "last") };
    try testing.expectEqual(expected, found);
}

/// How far below the top of the subject of row `which` the bottom of its mark
/// lies.
fn apart(window: anytype, comptime which: []const u8) f32 {
    const mark = examples.rect(window, .named(which ++ " mark"));
    return mark.y + mark.h - examples.rect(window, .named(which ++ " subject")).y;
}

const grid_sheet =
    \\.subject { display: grid; grid-template: 50px 60px / 40px 40px; row-gap: 5px; padding: 3px }
    \\.ten { width: 10px; height: 10px; align-self: start }
    \\.twenty { width: 10px; height: 20px; align-self: start }
    \\.end { width: 10px; height: 10px; align-self: end }
    \\.shared { width: 10px; height: 20px; align-self: baseline }
    \\.shared-last { width: 10px; height: 20px; align-self: last baseline }
    \\
;

test "a grid container takes its baselines from its first and its last row: from an item that shares one, or from the first or the last item (css-grid-2 §10.7)" {
    // The items at either end of the grid, whatever their rows align.
    try expectBaselines(&.{ box("ten", &.{}), box("twenty", &.{}), box("twenty", &.{}), box("end", &.{}) }, grid_sheet, .{ .first = 13, .last = 118 });
    // The items that share a baseline of the row that is asked for.
    try expectBaselines(&.{ box("ten", &.{}), box("shared", &.{}), box("shared", &.{}), box("ten", &.{}) }, grid_sheet, .{ .first = 23, .last = 78 });
    // One that shares the other baseline comes after one that shares the
    // wanted one.
    try expectBaselines(&.{ box("shared-last", &.{}), box("shared", &.{}), box("shared", &.{}), box("shared-last", &.{}) }, grid_sheet, .{ .first = 23, .last = 118 });
    try expectBaselines(&.{ box("ten", &.{}), box("shared-last", &.{}), box("ten", &.{}), box("ten", &.{}) }, grid_sheet, .{ .first = 53, .last = 68 });
    // The first row is the first with an item, wherever the items are
    // declared, and one that spans rows is in the last of them.
    try expectBaselines(&.{ box("low", &.{}), box("high", &.{}) }, grid_sheet ++
        \\.low { grid-area: 3 / 1; width: 10px; height: 10px }
        \\.high { grid-area: 2 / 2; width: 10px; height: 30px; align-self: start }
    , .{ .first = 88, .last = 133 });
    try expectBaselines(&.{ box("tall", &.{}), box("ten", &.{}) }, grid_sheet ++
        \\.tall { grid-row: span 2; align-self: end; width: 10px; height: 10px }
    , .{ .first = 118, .last = 118 });
}

test "a subgrid takes its baselines from the rows it stands in, its own or those of the grid around it (css-grid-2 §10.7)" {
    const own = comptime [_]Element{ box("subgrid", &.{ box("ten", &.{}), box("shared", &.{}), box("shared", &.{}) }), box("thirty", &.{}) };
    // Its rows are its own, so its first one is as high as what it holds.
    try expectBaselines(&own,
        \\.subject { display: grid; grid-template-columns: 40px 40px 40px; align-items: baseline }
        \\.subgrid { grid-column: span 2; display: grid; grid-template-columns: subgrid; padding: 2px }
        \\.ten { height: 10px }
        \\.thirty { height: 30px }
        \\.shared { height: 20px; align-self: baseline }
    , .{ .first = 30, .last = 30 });
    try expectBaselines(&own,
        \\.subject { display: grid; grid-template: 50px 60px / 40px 40px 40px }
        \\.subgrid { grid-column: span 2; grid-row: span 2; display: grid; grid-template-columns: subgrid; grid-template-rows: subgrid; padding: 2px }
        \\.ten { height: 10px }
        \\.thirty { height: 30px; align-self: end }
        \\.shared { height: 20px; align-self: baseline }
    , .{ .first = 22, .last = 70 });
}

test "a column that wraps takes its baselines from its first and its last line, which wrap-reverse and column-reverse turn (css-flexbox-1 §8.5)" {
    const items = comptime [_]Element{ box("ten", &.{}), box("twenty", &.{}), box("thirty", &.{}), box("fifteen", &.{}) };
    const sheet =
        \\.ten { height: 10px; width: 10px }
        \\.twenty { height: 20px; width: 10px }
        \\.thirty { height: 30px; width: 10px }
        \\.fifteen { height: 15px; width: 10px }
        \\
    ;
    // Two lines: 10 and 20, then 30 and 15.
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: column wrap; height: 50px }", .{ .first = 10, .last = 45 });
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: column wrap-reverse; height: 50px }", .{ .first = 30, .last = 30 });
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: column-reverse wrap; height: 50px }", .{ .first = 40, .last = 50 });
    // The last line keeps 5 pixels free above its items.
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: column wrap; height: 50px; justify-content: end }", .{ .first = 30, .last = 50 });
}

test "a table takes its last baseline from its last row, and a row with no text the bottom of its lowest content edge (css-align-3 §9.1, CSS 2.2 §17.5.3)" {
    const row = comptime box("row", &.{ box("thin", &.{}), box("thick", &.{}) });
    try expectBaselines(&.{ row, row },
        \\.subject { display: table; border-spacing: 0 }
        \\.row { display: table-row }
        \\.thin { display: table-cell; padding: 5px }
        \\.thick { display: table-cell; padding: 20px }
    , .{ .first = 35, .last = 75 });
}

test "a scroll container keeps its baselines inside its border edges (css-align-3 §9.1)" {
    const sheet =
        \\.up { display: block; margin-top: -200px }
        \\.ten { display: flex; height: 10px }
        \\.dot { width: 10px; height: 10px }
        \\
    ;
    const dots = comptime [_]Element{box("up", &.{box("ten", &.{box("dot", &.{})})})};
    try expectBaselines(&dots, sheet ++ ".subject { display: block; overflow: hidden; height: 40px }", .{ .first = 0, .last = 0 });
    try expectBaselines(&dots, sheet ++ ".subject { display: flex; overflow: auto; height: 40px } .up { margin-top: 70px }", .{ .first = 40, .last = 40 });
    try expectBaselines(&dots, sheet ++ ".subject { display: grid; overflow: scroll; height: 40px } .up { margin-top: 70px }", .{ .first = 40, .last = 40 });
    // What `clip` cuts scrolls nowhere, and leaves the baseline.
    try expectBaselines(&dots, sheet ++ ".subject { display: flow-root; overflow: clip; height: 40px } .up { margin-top: 70px }", .{ .first = 80, .last = 80 });
}

test "a box out of flow in a flex container shares its baseline with nothing, and stands at the start of the container for a first one and at its end for a last (css-align-3 §9.3, css-flexbox-1 §4.1)" {
    const root = comptime box("root", &.{
        box("row", &.{named("row first", "baseline", &.{})}),
        box("row", &.{named("row last", "last-baseline", &.{})}),
        box("back", &.{named("back first", "baseline", &.{})}),
        box("back", &.{named("back last", "last-baseline", &.{})}),
        box("low", &.{named("low last", "last-baseline", &.{})}),
        box("column", &.{named("column first", "baseline", &.{})}),
        box("column", &.{named("column last", "last-baseline", &.{})}),
        box("leftward", &.{named("leftward first", "baseline", &.{})}),
        box("leftward", &.{named("leftward last", "last-baseline", &.{})}),
    });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: flex; flex-direction: row; position: relative; width: 40px; height: 30px }
        \\.root > * > * { position: absolute; width: 10px; height: 10px }
        \\.back { flex-wrap: wrap-reverse }
        \\.root > .low { height: 4px }
        \\.column { flex-flow: column wrap-reverse }
        \\.leftward { flex-flow: column; direction: rtl }
        \\.leftward > * { direction: ltr }
        \\.baseline { align-self: baseline }
        \\.last-baseline { align-self: last baseline }
    );
    defer window.deinit();
    inline for (.{
        .{ "row first", 0, 0 },       .{ "row last", 0, 50 },
        .{ "back first", 0, 60 },     .{ "back last", 0, 110 },
        // One that does not fit runs past the start.
        .{ "low last", 0, 114 },      .{ "column first", 0, 124 },
        .{ "column last", 30, 154 },  .{ "leftward first", 30, 184 },
        .{ "leftward last", 0, 214 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        const rect = examples.rect(&window, .named(case[0]));
        try testing.expectEqual([2]f32{ case[1], case[2] }, .{ rect.x, rect.y });
    }
}

test "a row that wraps back takes its baselines from its top and its bottom line, whose items it stretches from the top (css-flexbox-1 §8.5)" {
    const items = comptime [_]Element{ box("twenty", &.{box("a", &.{})}), box("thirty", &.{box("b", &.{})}), box("ten", &.{box("c", &.{})}), box("forty", &.{box("d", &.{})}) };
    const sheet =
        \\.twenty, .thirty, .ten, .forty { width: 25px; flex-shrink: 0 }
        \\.a { width: 5px; height: 20px }
        \\.b { width: 5px; height: 30px }
        \\.c { width: 5px; height: 10px }
        \\.d { width: 5px; height: 40px }
        \\
    ;
    // Two lines: 10 and 40 above 20 and 30.
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: wrap-reverse; align-items: stretch; width: 50px }", .{ .first = 10, .last = 70 });
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: row-reverse wrap-reverse; align-items: stretch; width: 50px }", .{ .first = 40, .last = 60 });
    // A limit keeps an item from the top of its line.
    try expectBaselines(&items, sheet ++ ".subject { display: flex; flex-flow: wrap-reverse; align-items: stretch; width: 50px } .ten { max-height: 25px }", .{ .first = 25, .last = 70 });
}

test "the space that lines an item up by its baseline counts as its margin in its automatic minimum, which fixed tracks hold (css-grid-2 §6.6, §12.5)" {
    const root = comptime box("root", &.{named("grid", "grid", &.{ box("tall", &.{}), box("item", &.{box("five", &.{})}) })});
    // The second item is 15 high and stands 35 down, where the first ends.
    inline for (.{ .{ "auto", 50 }, .{ "48px", 48 }, .{ "40px", 45 } }) |case| {
        errdefer std.log.err("a maximum of {s}", .{case[0]});
        var window = try examples.open(&root,
            \\.root { display: block }
            \\.grid { display: grid; grid-template-columns: 20px 20px; align-items: baseline }
            \\.tall { height: 40px }
            \\.item { padding-bottom: 10px }
            \\.five { height: 5px }
            \\
        ++ ".grid { grid-template-rows: minmax(auto, " ++ case[0] ++ ") }");
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("grid")).h);
    }
}

test "a column is as wide as the items that share an edge across it take beside each other (css-flexbox-1 §9.4 step 8, css-align-3 §9.1)" {
    const root = comptime box("root", &.{
        named("first", "column", &.{ box("wide", &.{}), box("moved", &.{}) }),
        named("last", "column", &.{ box("wide", &.{}), box("moved", &.{}) }),
    });
    var window = try examples.open(&root,
        \\.root { display: flex; flex-direction: row; align-items: start }
        \\.column { display: flex; flex-direction: column; align-items: baseline }
        \\#last { align-items: last baseline }
        \\.wide { width: 100px; height: 10px }
        \\.moved { width: 30px; height: 10px; margin: 0 7px 0 12px }
    );
    defer window.deinit();
    try testing.expectEqual(112, examples.rect(&window, .named("first")).w);
    try testing.expectEqual(112, examples.rect(&window, .named("last")).w);
}

test "a turned paragraph gives a column its last baseline from its lines, however high they are (css-align-3 §9.1)" {
    const root = comptime box("root", &.{
        .{ .box = .{ .id = .named("low"), .classes = examples.classes(&.{"low"}) }, .is_paragraph = true, .text = "a" },
        .{ .box = .{ .id = .named("high"), .classes = examples.classes(&.{"high"}) }, .is_paragraph = true, .text = "a" },
    });
    // Both baselines lie in the middle of the one line.
    inline for (.{ .{ "baseline", 20, 0 }, .{ "last baseline", 160, 140 } }) |case| {
        errdefer std.log.err("align-items: {s}", .{case[0]});
        var window = try examples.open(&root,
            \\.root { display: flex; flex-direction: column; width: 200px }
            \\.low, .high { display: block; writing-mode: vertical-lr; line-height: 20px }
            \\.high { line-height: 60px }
            \\
        ++ ".root { align-items: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("low")).x);
        try testing.expectEqual(case[2], examples.rect(&window, .named("high")).x);
    }
}

test "a box with no baseline stands by its middle where its container has the central one, also when the axis runs along its lines (css-align-3 §9.1, §9.3)" {
    const root = comptime box("root", &.{ named("large", "large", &.{}), named("small", "small", &.{}) });
    inline for (.{ .{ "mixed", 10 }, .{ "sideways", 20 } }) |case| {
        errdefer std.log.err("text-orientation: {s}", .{case[0]});
        var window = try examples.open(&root,
            \\.root { display: flex; flex-direction: column; align-items: baseline; writing-mode: vertical-rl; height: 100px }
            \\.large { width: 40px; height: 40px }
            \\.small { width: 20px; height: 20px }
            \\
        ++ ".root { text-orientation: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(0, examples.rect(&window, .named("large")).y);
        try testing.expectEqual(case[1], examples.rect(&window, .named("small")).y);
    }
}

test "a grid in a line of flipped lines stands by the edge that is under them (css-align-3 §9.1, css-writing-modes-4 §6.3)" {
    const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        named("block", "block", &.{}),
        named("grid", "grid", &.{box("item", &.{})}),
    } }});
    inline for (.{ "vertical-lr", "vertical-rl" }) |mode| {
        errdefer std.log.err("writing-mode: {s}", .{mode});
        var window = try examples.open(&root,
            \\.root { display: block }
            \\.line { display: block; text-orientation: sideways; line-height: 0; width: 75px }
            \\.block { display: inline-block; width: 20px; height: 10px }
            \\.grid { display: inline-grid }
            \\.item { width: 75px; height: 50px }
            \\
        ++ ".line { writing-mode: " ++ mode ++ " }");
        defer window.deinit();
        try testing.expectEqual(0, examples.rect(&window, .named("block")).x);
        try testing.expectEqual(0, examples.rect(&window, .named("grid")).x);
    }
}

test "a turned box in a line lays out with a baseline to share, which only a grid asks it for (css-align-3 §9.1)" {
    const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        .{ .box = .{ .id = .named("first"), .classes = examples.classes(&.{"turned"}), .display = .@"inline" }, .text = "a" },
        .{ .box = .{ .id = .named("second"), .classes = examples.classes(&.{"turned"}), .display = .@"inline" }, .text = "a" },
    } }});
    var window = try examples.open(&root,
        \\.root, .line { display: block }
        \\.turned { display: inline-block; justify-self: baseline; writing-mode: vertical-lr; line-height: 20px }
    );
    defer window.deinit();
    try testing.expectEqual(0, examples.rect(&window, .named("first")).x);
    try testing.expectEqual(20, examples.rect(&window, .named("second")).x);
}

test "items of a grid line up by the baselines that the sizes they take in their rows give them (css-align-3 §9.1)" {
    const root = comptime box("root", &.{named("grid", "grid", &.{ named("item", "item", &.{}), named("mark", "mark", &.{}) })});
    inline for (.{
        .{ "grid-template-rows: 200px", "height: 50%", 0, 60 },
        .{ "grid-template-rows: 50%; height: 400px", "height: 50%", 0, 60 },
        .{ "grid-template-rows: 1fr; height: 200px", "height: 50%", 0, 60 },
        .{ "grid-template-rows: 200px", "height: 100px; max-height: 10%", 20, 0 },
        .{ "grid-template-rows: auto", "height: 20px; max-height: 25%", 30, 0 },
        .{ "grid-template-rows: auto; align-items: last baseline", "height: 20px; max-height: 25%", 30, 0 },
        // A share of a row that its content sizes shares no baseline.
        .{ "grid-template-rows: auto", "height: 200%", 0, 0 },
        .{ "grid-template-rows: 1fr", "height: 200%", 0, 0 },
        .{ "grid-template-rows: minmax(0, 1fr)", "height: 200%", 0, 0 },
    }) |case| {
        errdefer std.log.err("{s}; {s}", .{ case[0], case[1] });
        var window = try examples.open(&root,
            \\.root { display: block }
            \\.grid { display: grid; grid-template-columns: 20px 20px; align-items: baseline }
            \\.mark { height: 40px }
            \\
        ++ ".grid { " ++ case[0] ++ " } .item { " ++ case[1] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[2], examples.rect(&window, .named("item")).y);
        try testing.expectEqual(case[3], examples.rect(&window, .named("mark")).y);
    }
}

test "an item over a row of a length and one of its content makes room for the baseline that a share of the first gives (css-grid-2 §11.5)" {
    const root = comptime box("root", &.{named("grid", "grid", &.{ named("item", "item", &.{}), named("over", "over", &.{named("mark", "mark", &.{})}) })});
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.grid { display: grid; grid-template: 100px auto / 20px 20px; align-items: baseline }
        \\.item { height: 90% }
        \\.over { display: flex; align-items: flex-start; grid-row: span 2; height: 120px }
        \\.mark { height: 10px }
    );
    defer window.deinit();
    try testing.expectEqual(80, examples.rect(&window, .named("over")).y);
    try testing.expectEqual(200, examples.rect(&window, .named("grid")).h);
}

test "a turned item gives its row the bottom edge that it has once the row wraps its lines (css-align-3 §9.1)" {
    const root = comptime box("root", &.{named("grid", "grid", &.{
        .{ .box = .{ .id = .named("turned"), .classes = examples.classes(&.{"turned"}) }, .is_paragraph = true, .text = "a a a a a a a a a a a a a a a a" },
        named("mark", "mark", &.{}),
    })});
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.grid { display: grid; grid-template: 50px / 100px 20px; align-items: baseline }
        \\.turned { display: block; writing-mode: vertical-rl }
        \\.mark { height: 10px }
    );
    defer window.deinit();
    try testing.expectEqual(50, examples.rect(&window, .named("turned")).h);
    try testing.expectEqual(0, examples.rect(&window, .named("turned")).y);
    try testing.expectEqual(40, examples.rect(&window, .named("mark")).y);
}

test "turned items line up across the columns by the widths they take in them, unless a share of the column gives it its width (css-grid-2 §10.7)" {
    const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        named("grid", "grid", &.{ named("item", "item", &.{}), named("mark", "mark", &.{}) }),
    } }});
    inline for (.{
        .{ "width: 100px", "width: 50%", 50, 50 },
        .{ "width: auto", "width: 200%", 0, 0 },
    }) |case| {
        errdefer std.log.err("{s}; {s}", .{ case[0], case[1] });
        var window = try examples.open(&root,
            \\.root, .line { display: block }
            \\.grid { display: inline-grid; grid-template: 20px 20px / 1fr; justify-items: baseline }
            \\.item, .mark { writing-mode: vertical-rl; text-orientation: sideways }
            \\.mark { width: 20px }
            \\
        ++ ".grid { " ++ case[0] ++ " } .item { " ++ case[1] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[2], examples.rect(&window, .named("item")).x);
        try testing.expectEqual(case[3], examples.rect(&window, .named("mark")).x);
    }
}

test "a box in a line of another writing mode has no baseline for it, whatever it holds, and stands on the edge under the line (css-align-3 §9.1)" {
    const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        named("mark", "mark", &.{}),
        named("subject", "subject", &.{.{ .box = .{ .classes = examples.classes(&.{"held"}) }, .text = "a" }}),
    } }});
    const modes = [_][]const u8{ "horizontal-tb", "vertical-rl", "vertical-lr", "sideways-rl", "sideways-lr" };
    // What makes the subject and what it holds, and which of them takes the mode.
    for ([_][2][]const u8{
        .{ ".subject { display: inline-block } .held { display: block }", ".subject" },
        .{ ".subject { display: inline-block } .held { display: block }", ".held" },
        .{ ".subject { display: inline-flex } .held { display: block }", ".subject" },
        .{ ".subject { display: inline-flex } .held { display: block }", ".held" },
        .{ ".subject { display: inline-table } .held { display: table-cell; padding: 0 }", ".subject" },
    }) |case| for (modes) |around| for (modes) |mode| {
        errdefer std.log.err("{s} in {s} within {s}: {s}", .{ case[1], mode, around, case[0] });
        const sheet = try testing.allocator.print(
            \\.root, .line {{ display: block }}
            \\.line {{ text-orientation: sideways; line-height: 20px; writing-mode: {s} }}
            \\.mark {{ display: inline-block; width: 10px; height: 10px }}
            \\{s} {s} {{ writing-mode: {s} }}
        , .{ around, case[0], case[1], mode });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        const mark = examples.rect(&window, .named("mark"));
        const subject = examples.rect(&window, .named("subject"));
        const below = if (std.mem.eql(u8, around, "horizontal-tb"))
            subject.y + subject.h - (mark.y + mark.h)
        else if (std.mem.eql(u8, around, "sideways-lr"))
            subject.x + subject.w - (mark.x + mark.w)
        else
            mark.x - subject.x;
        // The mark stands on the baseline of the line, which the descent goes past.
        try testing.expectEqual(!std.mem.eql(u8, around, mode), below == 0);
    };
}

/// How far below the top of an inline block that holds `children` under `sheet`
/// the baseline of its line is, and how high the inline block is.
fn expectOnLine(comptime children: []const Element, sheet: []const u8, expected: [2]f32) !void {
    const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        named("mark", "mark", &.{}),
        named("subject", "subject", children),
    } }});
    const all = try std.mem.concat(testing.allocator, u8, &.{
        \\.root, .line, .held { display: block }
        \\.mark, .subject { display: inline-block }
        \\.mark { width: 10px; height: 100px }
        \\.ten { display: block; width: 10px; height: 10px }
        \\
        ,
        sheet,
    });
    defer testing.allocator.free(all);
    errdefer std.log.err("{s}", .{sheet});
    var window = try examples.open(&root, all);
    defer window.deinit();
    const mark = examples.rect(&window, .named("mark"));
    const subject = examples.rect(&window, .named("subject"));
    try testing.expectEqual(expected, .{ mark.y + mark.h - subject.y, subject.h });
}

test "an inline block has no baseline from a table in it (css-align-3 §9.1)" {
    const cell: Element = comptime .{ .box = .{ .classes = examples.classes(&.{"cell"}) }, .is_paragraph = true, .text = "a" };
    const table = comptime box("table", &.{box("row", &.{cell})});
    const sheet = ".table { display: table; border-spacing: 0 } .row { display: table-row } .cell { display: table-cell; padding: 10px; font-size: 10px; line-height: 10px } ";
    try expectOnLine(&.{table}, sheet, .{ 30, 30 });
    try expectOnLine(&.{table}, sheet ++ ".subject { baseline-source: first }", .{ 30, 30 });
    try expectOnLine(&.{ table, box("ten", &.{}) }, sheet, .{ 40, 40 });
    try expectOnLine(&.{box("held", &.{table})}, sheet ++ ".held { padding: 5px 0 }", .{ 40, 40 });
}

test "an inline block has the first baseline of a flex or a grid container in it, as browsers have it" {
    const held = comptime box("held", &.{ box("ten", &.{}), box("ten", &.{}) });
    try expectOnLine(&.{held}, ".held { display: flex; flex-direction: column }", .{ 10, 20 });
    try expectOnLine(&.{held}, ".held { display: grid }", .{ 10, 20 });
    try expectOnLine(&.{held}, ".held { display: grid } .subject { baseline-source: last }", .{ 20, 20 });
}

test "a table on a line has the baseline of the cells in its first row that align by theirs, and else its lowest content edge (CSS 2.2 §17.5.3)" {
    const text: Element = comptime .{ .box = .{ .classes = examples.classes(&.{ "cell", "text" }) }, .is_paragraph = true, .text = "a" };
    const low: Element = comptime .{ .box = .{ .classes = examples.classes(&.{ "cell", "low" }) }, .children = &.{box("ten", &.{})} };
    const row = comptime box("row", &.{ text, low });
    const rows = comptime [_]Element{ row, row };
    const sheet =
        \\.row { display: table-row }
        \\.cell { display: table-cell; vertical-align: middle; padding: 10px 0 5px; font-size: 10px; line-height: 10px }
        \\.low { height: 50px; padding-bottom: 2px; box-sizing: border-box }
        \\
    ;
    const on_line = sheet ++ ".subject { display: inline-table; border-spacing: 0 }";
    try expectOnLine(&rows, on_line, .{ 48, 100 });
    try expectOnLine(&rows, on_line ++ ".subject { baseline-source: last }", .{ 98, 100 });
    try expectOnLine(&rows, on_line ++ ".text { vertical-align: baseline }", .{ 17, 100 });
    // A cell without a line has the bottom of what it holds.
    try expectOnLine(&rows, on_line ++ ".low { vertical-align: baseline }", .{ 20, 100 });
    // Half of a collapsed border is the cell's.
    const collapsed = on_line ++ ".subject { border-collapse: collapse } .cell { border: 4px solid }";
    try expectOnLine(&rows, collapsed, .{ 48, 104 });
    try expectOnLine(&rows, collapsed ++ ".line { position: absolute }", .{ 48, 104 });
    // A table inside a flex or a grid container of the line is no other.
    const held = comptime box("held", &rows);
    const inside = sheet ++ ".held { display: table; border-spacing: 0 }";
    try expectOnLine(&.{held}, inside ++ ".subject { display: inline-flex }", .{ 48, 100 });
    try expectOnLine(&.{held}, inside ++ ".subject { display: inline-grid; baseline-source: last }", .{ 98, 100 });
}

test "a text right inside an inline block has its last line on the baseline around it, whatever the line height" {
    inline for (.{ "a", "a\nb" }, .{ 0, 1 }) |words, above| {
        const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
            named("mark", "mark", &.{}),
            .{ .box = .{ .id = .named("subject"), .classes = examples.classes(&.{"subject"}) }, .text = words },
        } }});
        for ([_]struct { []const u8, f32, f32 }{
            .{ "", 16, 12 },
            .{ "line-height: 0", 0, 4 },
            .{ "line-height: 19px", 19, 13.5 },
            .{ "line-height: 20.4px", 20.4, 14.2 },
            .{ "line-height: 20.4px; height: 60px", 20.4, 14.2 },
        }) |case| {
            const sheet = try testing.allocator.print(
                \\.root, .line {{ display: block }}
                \\.mark, .subject {{ display: inline-block }}
                \\.mark {{ width: 10px; height: 100px }}
                \\.subject {{ font-size: 16px; {s} }}
            , .{case[0]});
            defer testing.allocator.free(sheet);
            errdefer std.log.err("{s} {s}", .{ words, case[0] });
            var window = try examples.open(&root, sheet);
            defer window.deinit();
            const mark = examples.rect(&window, .named("mark"));
            const subject = examples.rect(&window, .named("subject"));
            try testing.expectApproxEqAbs(above * case[1] + case[2], mark.y + mark.h - subject.y, 0.5);
        }
    }
}

test "a line of columns whose line height is 0 is as high as the box on it" {
    const box_on_line: Element = comptime .{ .box = .{ .id = .named("block"), .classes = examples.classes(&.{"block"}) }, .text = "" };
    const root = comptime box("root", &.{.{ .box = .{ .id = .named("line"), .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{box_on_line} }});
    // A line without an end would fill the columns for ever.
    const buffer = try testing.allocator.alloc(u8, 1 << 26);
    defer testing.allocator.free(buffer);
    var bounded: std.heap.FixedBufferAllocator = .init(buffer);
    var window: TestWindow = try .init(bounded.allocator(), testing.io, examples.Page, .{ .root = &root }, .{ .sheet =
        \\.root { display: block; columns: 2; font-size: 20px; line-height: 0 }
        \\.line { display: block }
        \\.block { display: inline-block; width: 20px; height: 20px }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(20, examples.rect(&window, .named("block")).h);
    try testing.expectEqual(20, examples.rect(&window, .named("line")).h);
}

test "a table without a cell has the baseline of the text in it" {
    const text: Element = comptime .{ .box = .{ .classes = examples.classes(&.{"text"}) }, .is_paragraph = true, .text = "a" };
    const sheet = ".text { font-size: 16px; line-height: 16px; padding-bottom: 5px } ";
    try expectOnLine(&.{text}, sheet ++ ".subject { display: inline-table }", .{ 12, 21 });
    try expectOnLine(&.{ text, text }, sheet ++ ".subject { display: inline-table; baseline-source: last }", .{ 33, 42 });
    const held = comptime box("held", &.{text});
    try expectOnLine(&.{held}, sheet ++ ".subject { display: inline-flex } .held { display: table }", .{ 12, 21 });
    try expectOnLine(&.{held}, sheet ++ ".subject { display: inline-flex; baseline-source: last } .held { display: table }", .{ 12, 21 });
    // A caption is no row, and gives the table box under it no baseline.
    try expectOnLine(&.{text}, sheet ++ ".subject { display: inline-table } .text { display: table-caption }", .{ 0, 0 });
}

test "a table without a cell in a flex container that asks for its last baseline ends the search for one (css-align-3 §9.1)" {
    const root = comptime box("root", &.{.{ .box = .{ .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        named("mark", "mark", &.{}),
        named("subject", "subject", &.{box("table", &.{})}),
    } }});
    var window = try examples.open(&root,
        \\.root, .line { display: block }
        \\.mark { display: inline-block; width: 10px; height: 100px }
        \\.subject { display: inline-flex; baseline-source: last }
        \\.table { display: table; width: 10px; height: 20px }
        \\
    );
    defer window.deinit();
    const mark = examples.rect(&window, .named("mark"));
    const subject = examples.rect(&window, .named("subject"));
    try testing.expectEqual(20, subject.h);
    try testing.expectEqual(mark.y + mark.h, subject.y + subject.h);
}
