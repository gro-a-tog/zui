//! Tests of the text that a copy of a selection gives. Letters are 10 wide
//! and lines 20 tall.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Harness = @import("../testing.zig").Harness;
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Point = geometry.Point;

const look: style.Text = .{ .size = 20, .line_height = 20 };

/// Drags from `from` to `to` and returns what the copy key then copies.
fn copyBetween(w: *Harness.Driver, from: Point, to: Point) ![]const u8 {
    try w.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        .{ .pointer_move = to },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
    });
    try w.key("ctrl+c");
    return w.takeCopy(.clipboard) orelse error.TestExpectedCopy;
}

/// A line over three rows of three cells, each 50 wide, some of them empty, and
/// a line under them.
const Grid = struct {
    pub const Props = struct { kind: Kind };

    /// Rows of a table, tables with no row in them, and boxes in a row that
    /// describe themselves as cells.
    const Kind = enum { table, rowless, described };

    const rows = [3][3][]const u8{ .{ "aa", "bb", "" }, .{ "", "cc", "dd" }, .{ "ee", "", "" } };

    pub fn render(_: *Grid, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.write("head", look);
        for (rows, 0..) |row, r| {
            const holder = ui.open(.{
                .id = .index(r),
                .display = switch (props.kind) {
                    .table, .rowless => .table,
                    .described => .flex,
                },
                .direction = .row,
            });
            defer ui.close(holder);
            if (props.kind == .table) {
                const inner = ui.open(.{ .display = .table_row });
                defer ui.close(inner);
                for (row) |bytes| cell(ui, props.kind, bytes);
            } else for (row) |bytes| cell(ui, props.kind, bytes);
            if (props.kind == .described) ui.describe(holder, .{ .role = .row });
        }
        ui.write("tail", look);
    }

    fn cell(ui: *Ui, kind: Kind, bytes: []const u8) void {
        const opened = ui.open(.{ .display = if (kind == .described) .flex else .table_cell, .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 } });
        defer ui.close(opened);
        if (kind == .described) ui.describe(opened, .{ .role = .cell });
        if (bytes.len != 0) ui.write(bytes, look);
    }
};

test "a copy puts a tab between two cells of a row and each row on a line of its own" {
    for (std.enums.values(Grid.Kind)) |kind| {
        errdefer std.debug.print("in a grid of kind {t}\n", .{kind});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const w = try harness.openWindow(Grid, .{ .kind = kind }, .{ .size = .{ .w = 200, .h = 200 } });
        try testing.expectEqualStrings("head\naa\tbb\t\n\tcc\tdd\nee\t\t\ntail", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 41, .y = 90 }));
        // From inside one cell to inside another.
        try testing.expectEqualStrings("a\tb", try copyBetween(w, .{ .x = 11, .y = 30 }, .{ .x = 59, .y = 30 }));
        try testing.expectEqualStrings("b\t\n\tc", try copyBetween(w, .{ .x = 61, .y = 30 }, .{ .x = 59, .y = 50 }));
        try testing.expectEqualStrings("d\nee", try copyBetween(w, .{ .x = 111, .y = 50 }, .{ .x = 45, .y = 70 }));
        // One that ends before the first letter of a cell ends with the text
        // before it.
        try testing.expectEqualStrings("b", try copyBetween(w, .{ .x = 61, .y = 30 }, .{ .x = 51, .y = 50 }));
    }
}

/// A line with a box 20 wide after "a " that shows a picture, with a span
/// around it that names it, and one after it that has no name.
const Pictures = struct {
    pub const Props = struct {};

    pub fn render(_: *Pictures, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.write("a ", look);
        {
            const named = ui.open(.{ .display = .@"inline" });
            defer ui.close(named);
            ui.describe(named, .{ .role = .image, .name = ":cat:" });
            for (0..2) |_| ui.close(ui.open(box));
        }
        ui.write(" b", look);
        const unnamed = ui.open(box);
        ui.describe(unnamed, .{ .role = .image });
        ui.close(unnamed);
        ui.write("c", look);
    }

    const box: style.Box = .{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } };
};

test "a copy names the picture in a line where the picture has a name" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Pictures, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqualStrings("a :cat: bc", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 99, .y = 10 }));
    // The picture stands from 20 to 40.
    try testing.expectEqualStrings("a", std.mem.trimEnd(u8, try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 21, .y = 10 }), " "));
    try testing.expectEqualStrings("b", std.mem.trimStart(u8, try copyBetween(w, .{ .x = 41, .y = 10 }, .{ .x = 59, .y = 10 }), " "));
}

/// Four lines, of which the second is hidden and the third shows in the same
/// hidden element.
const Hidden = struct {
    pub const Props = struct {};

    pub fn render(_: *Hidden, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.write("one", look);
        {
            const hidden = ui.open(.{});
            defer ui.close(hidden);
            ui.styleVisibility(.hidden);
            _ = ui.mount(Line, .{}, .{});
            const shown = ui.open(.{});
            defer ui.close(shown);
            ui.styleVisibility(.visible);
            ui.write("three", look);
        }
        ui.write("four", look);
    }

    const Line = struct {
        pub const Props = struct {};

        pub fn render(_: *Line, ui: *Ui, _: Line.Props) !void {
            ui.write("two", look);
        }
    };
};

test "a hidden text takes no part in a selection, and the pointer is no I-beam on it (CSS 2.2 §11.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Hidden, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqualStrings("one\nthree\nfour", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 41, .y = 70 }));
    for ([_]style.Cursor{ .text, .default, .text, .text }, 0..) |shape, line| {
        try w.act(&.{.{ .pointer_move = .{ .x = 15, .y = @floatFromInt(10 + (20 * line)) } }});
        try testing.expectEqual(shape, w.cursor());
    }
}
