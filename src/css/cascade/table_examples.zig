//! The sizes that a table gives its columns, its rows and what stands in them
//! (css-tables-3), as tests of what a user of zui sees. Each declares elements
//! in a window on the testing backend, styles it with a sheet read at run time
//! as `examples.zig` does, and reads back where they stand.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element with the class `name`, which is its id too, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

/// `box` for a paragraph, whose children flow in lines.
fn lines(comptime name: []const u8, comptime children: []const Element) Element {
    var result = box(name, children);
    result.is_paragraph = true;
    return result;
}

const base =
    \\.page { display: block; width: 300px }
    \\.table, .other-table { display: table; border-spacing: 0 }
    \\.row, .other-row { display: table-row }
    \\.a, .b, .c { display: table-cell }
    \\.wide, .high { display: block }
    \\
;

test "a table of fixed layout with no column of `auto` gives what it has left to its fixed columns, or to its percent ones (css-tables-3 §distributing-width-to-columns)" {
    const root = comptime box("page", &.{box("table", &.{box("row", &.{ box("a", &.{}), box("b", &.{}), box("c", &.{}) })})});
    inline for (.{
        .{ ".a { width: 20px } .b { width: 10px } .c { width: 10% }", .{ 180, 90, 30 } },
        .{ ".a { width: 20% } .b { width: 10% } .c { width: 10% }", .{ 150, 75, 75 } },
        // A cell is never narrower than its padding.
        .{ ".a { width: 30px; padding: 0 50px }", .{ 100, 100, 100 } },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++ ".table { table-layout: fixed; width: 300px } " ++ case[0]);
        defer window.deinit();
        inline for (.{ "a", "b", "c" }, case[1]) |id, width| try testing.expectEqual(width, examples.rect(&window, .named(id)).w);
    }
}

test "a cell of no width asks for no more than its content must have in a column where another cell has one (css-tables-3 §outer-max-content)" {
    const root = comptime box("page", &.{box("table", &.{
        box("row", &.{box("a", &.{})}),
        box("other-row", &.{lines("b", &.{ box("one", &.{}), box("two", &.{}) })}),
    })});
    inline for (.{ .{ "50px", 50 }, .{ "30px", 40 }, .{ "auto", 80 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++ ".one, .two { display: inline-block; width: 40px; height: 9px } .a { width: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("table")).w);
    }
}

test "the rows of a table with no cell are as wide as it is, and take no room of their own (css-tables-3 §3.7)" {
    const root = comptime box("page", &.{box("table", &.{ box("row", &.{}), box("other-row", &.{}) })});
    inline for (.{
        .{ "height: 60px; width: 60px", 60, 60, 15 },
        .{ "width: 60px", 60, 0, 0 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++ ".table { border-spacing: 10px; " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[2], examples.rect(&window, .named("table")).h);
        inline for (.{ "row", "other-row" }) |id| {
            try testing.expectEqual(case[1], examples.rect(&window, .named(id)).w);
            try testing.expectEqual(case[3], examples.rect(&window, .named(id)).h);
        }
    }
}

test "the percent padding of a cell is of the width of its row, and makes the cell no wider (css-tables-3 §3.8)" {
    const root = comptime box("page", &.{box("table", &.{box("row", &.{box("a", &.{box("wide", &.{})})})})});
    var window = try examples.open(&root, base ++ ".table { width: 100px } .a { padding: 30% } .wide { height: 9px }");
    defer window.deinit();
    try testing.expectEqual(100, examples.rect(&window, .named("a")).w);
    const inside = examples.rect(&window, .named("wide"));
    try testing.expectEqual(30, inside.x - examples.rect(&window, .named("a")).x);
    try testing.expectEqual(40, inside.w);
}

test "a table in a cell fills the cell where a column of its is a percent, and asks for no more than its content (css-tables-3 §computing-the-table-width)" {
    const root = comptime box("page", &.{box("table", &.{box("row", &.{
        box("a", &.{box("other-table", &.{box("other-row", &.{box("c", &.{box("wide", &.{})})})})}),
        box("b", &.{box("high", &.{})}),
    })})});
    var window = try examples.open(&root, base ++ ".table { width: 300px } .c { width: 1% } .wide { width: 20px; height: 9px } .high { width: 40px; height: 9px }");
    defer window.deinit();
    try testing.expectEqual(100, examples.rect(&window, .named("a")).w);
    try testing.expectEqual(100, examples.rect(&window, .named("c")).w);
    try testing.expectEqual(200, examples.rect(&window, .named("b")).w);
}

test "a column that no cell reaches gives a table in a cell no room for its spacing (css-tables-3 §track-merging)" {
    const root = comptime box("page", &.{box("table", &.{box("row", &.{box("a", &.{
        box("other-table", &.{ box("columns", &.{ box("one", &.{}), box("two", &.{}) }), box("other-row", &.{box("c", &.{box("wide", &.{})})}) }),
    })})})});
    var window = try examples.open(&root, base ++ ".table { width: 200px } .other-table { border-spacing: 10px } .columns { display: table-column-group } .one, .two { display: table-column } .wide { width: 20px; height: 9px }");
    defer window.deinit();
    try testing.expectEqual(40, examples.rect(&window, .named("other-table")).w);
}

test "a percent height in the lines of a cell is `auto` until the rows have their heights, and stays so in a cell that declares none (css-tables-3 §computing-the-table-height)" {
    const root = comptime box("page", &.{box("table", &.{box("row", &.{lines("a", &.{box("one", &.{})})})})});
    inline for (.{ .{ ".a { height: 100px }", 100 }, .{ ".row { height: 100px }", 0 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, base ++ ".one { display: inline-block; width: 40px; height: 100% } " ++ case[0]);
        defer window.deinit();
        try testing.expectEqual(100, examples.rect(&window, .named("a")).h);
        try testing.expectEqual(case[1], examples.rect(&window, .named("one")).h);
    }
}

test "a table is no shorter than its rows, whatever share of its container it declares (CSS 2.2 §17.5.3)" {
    const root = comptime box("page", &.{box("table", &.{box("row", &.{box("a", &.{box("high", &.{})})})})});
    inline for (.{ "position: static", "position: absolute" }) |position| {
        inline for (.{ "height: 100%", "max-height: 100%", "height: 80px; max-height: 100%", "max-height: 10px", "height: 10px" }) |height| {
            errdefer std.log.err("{s}; {s}", .{ position, height });
            var window = try examples.open(&root, base ++ ".page { position: relative; height: 10px } .high { width: 9px; height: 40px } .table { " ++ position ++ "; " ++ height ++ " }");
            defer window.deinit();
            try testing.expectEqual(40, examples.rect(&window, .named("table")).h);
        }
    }
}

test "a share that holds an absolute table counts no caption, and holds a box with a table in it by the box alone (CSS 2.2 §10.7, §17.4)" {
    const root = comptime box("page", &.{ box("table", &.{ box("caption", &.{}), box("row", &.{box("a", &.{box("high", &.{})})}) }), box("around", &.{box("other-table", &.{box("other-row", &.{box("b", &.{})})})}) });
    var window = try examples.open(&root, base ++ ".page { position: relative; height: 100px } .page > * { position: absolute; height: 80px; max-height: 50% } .caption { display: table-caption; height: 5px } .high { height: 40px } .around { display: block }");
    defer window.deinit();
    const table = examples.rect(&window, .named("table"));
    try testing.expectEqual(.{ 5, 50 }, .{ table.y, table.h });
    try testing.expectEqual(50, examples.rect(&window, .named("around")).h);
}

test "the share that a table beside a float is held to is of its container, and not of the room that the float leaves (CSS 2.2 §10.4)" {
    const root = comptime box("page", &.{ box("float", &.{}), box("table", &.{box("row", &.{lines("a", &.{ box("one", &.{}), box("two", &.{}), box("three", &.{}) })})}) });
    var window = try examples.open(&root, base ++ ".page { width: 100px } .float { float: right; width: 50px; height: 100px } .table { max-width: 50% } .one, .two, .three { display: inline-block; width: 20px; height: 9px }");
    defer window.deinit();
    try testing.expectEqual(50, examples.rect(&window, .named("table")).w);
}
