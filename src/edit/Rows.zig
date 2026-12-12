//! The rows a text that wraps is drawn on, and where a caret can stand on
//! each of them.
//!
//! `Field` has no layout in it: its lines end at line terminators, and a
//! move up or down means nothing to it. A field of several lines keeps the
//! rows of its last layout here, finds where such a move goes, and takes the
//! caret there with `Field.moveTo`.
//!
//! A row holds the offsets from `start` to `end`. A row that a line
//! terminator ends has its `end` before the terminator, and the row after
//! it starts past the terminator. A row that wrapping cut ends where the
//! next one starts, so that offset has two places on screen: the end of the
//! one row and the start of the other. An `Affinity` says which, as the
//! caret affinity of a browser's selection does, and a `Place` is an offset
//! with one.
//!
//! The places of a row are `caret.Edge`s in text order, with `x` from the
//! left of the rows, so the lookups of text/caret.zig serve one row as they
//! serve the line of a field of one line. The rows are a struct of
//! unmanaged lists with `empty` and `deinit(gpa)`, as std/zig/Ast.zig keeps
//! its lists, and a row is found by `std.sort.upperBound` (std/sort.zig).

const Rows = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const caret = @import("../text/caret.zig");

rows: std.ArrayList(Row) = .empty,
/// The places of every row, one row after another.
edges: std.ArrayList(Edge) = .empty,

pub const empty: Rows = .{};

pub const Edge = caret.Edge;

/// One drawn row. Lengths are in the unit of the edges' `x`.
pub const Row = struct {
    /// The offset in the text where the row starts.
    start: u32,
    /// The last offset of the row: before the line terminator that ends it,
    /// at the end of the text, or where the next row starts.
    end: u32,
    /// Whether wrapping cut the row, so that `end` starts the next one.
    is_wrapped: bool,
    /// How far below the top of the first row its top is.
    top: f32,
    height: f32,
    /// Its places in `edges`, which `append` sets.
    first_edge: u32 = 0,
    edge_count: u32 = 0,
};

/// Which of its two places a caret takes at an offset where wrapping cut a
/// row.
pub const Affinity = enum {
    /// The start of the row the offset starts. Every other offset has only
    /// this.
    downstream,
    /// The end of the row before it.
    upstream,
};

/// An offset in the text and the row it is drawn on.
pub const Place = struct {
    offset: u32,
    affinity: Affinity = .downstream,
};

pub const Direction = enum { up, down };

pub fn deinit(rows: *Rows, gpa: Allocator) void {
    rows.rows.deinit(gpa);
    rows.edges.deinit(gpa);
    rows.* = undefined;
}

pub fn clearRetainingCapacity(rows: *Rows) void {
    rows.rows.clearRetainingCapacity();
    rows.edges.clearRetainingCapacity();
}

/// Appends `row`, which starts where the row before it ended or after it,
/// with its places `edges` in text order.
pub fn append(rows: *Rows, gpa: Allocator, row: Row, edges: []const Edge) Allocator.Error!void {
    try rows.rows.ensureUnusedCapacity(gpa, 1);
    try rows.edges.appendSlice(gpa, edges);
    var appended = row;
    appended.first_edge = @intCast(rows.edges.items.len - edges.len);
    appended.edge_count = @intCast(edges.len);
    rows.rows.appendAssumeCapacity(appended);
}

pub fn count(rows: *const Rows) usize {
    return rows.rows.items.len;
}

/// The places of row `index`, in text order.
pub fn edgesOf(rows: *const Rows, index: usize) []const Edge {
    const row = rows.rows.items[index];
    return rows.edges.items[row.first_edge..][0..row.edge_count];
}

/// The row `place` is drawn on: the last one that starts at its offset or
/// before it, or the one before that for the end of a wrapped row. Rows
/// that hold no row give 0.
pub fn rowOf(rows: *const Rows, place: Place) usize {
    const list = rows.rows.items;
    const after = std.sort.upperBound(Row, list, place.offset, orderByStart);
    if (after == 0) return 0;
    const index = after - 1;
    if (place.affinity == .upstream and index > 0 and list[index].start == place.offset and list[index - 1].is_wrapped) return index - 1;
    return index;
}

fn orderByStart(offset: u32, row: Row) std.math.Order {
    return std.math.order(offset, row.start);
}

/// How far from the left of the rows a caret at `place` stands.
pub fn xOf(rows: *const Rows, place: Place) f32 {
    if (rows.count() == 0) return 0;
    return caret.xOf(rows.edgesOf(rows.rowOf(place)), place.offset);
}

/// The row that holds `y`, from the top of the first row. Above the first
/// row it is the first, and below the last, the last.
pub fn rowAt(rows: *const Rows, y: f32) usize {
    const after = std.sort.upperBound(Row, rows.rows.items, y, orderByTop);
    return if (after == 0) 0 else after - 1;
}

fn orderByTop(y: f32, row: Row) std.math.Order {
    return std.math.order(y, row.top);
}

/// The place nearest to the point `x`, `y`, on the row that holds `y`.
pub fn nearest(rows: *const Rows, x: f32, y: f32) Place {
    if (rows.count() == 0) return .{ .offset = 0 };
    return rows.nearestOn(rows.rowAt(y), x);
}

/// The place nearest to `x` on row `index`.
pub fn nearestOn(rows: *const Rows, index: usize, x: f32) Place {
    const row = rows.rows.items[index];
    const offset = caret.nearest(rows.edgesOf(index), x);
    return .{ .offset = offset, .affinity = if (row.is_wrapped and offset == row.end) .upstream else .downstream };
}

/// The offset where the grapheme cluster under the point `x`, `y` starts,
/// as `caret.clusterAt` finds it on the row that holds `y`.
pub fn clusterAt(rows: *const Rows, x: f32, y: f32) u32 {
    if (rows.count() == 0) return 0;
    const index = rows.rowAt(y);
    const edges = rows.edgesOf(index);
    if (edges.len < 2) return rows.rows.items[index].start;
    return caret.clusterAt(edges, x);
}

/// Where a caret at `from` goes one row up or down, to the place nearest to
/// `goal_x` on that row. A caller that hands the same `goal_x` to each move
/// in a run of them keeps the caret's column across a row too short to
/// reach it. Null when no row lies that way.
pub fn vertical(rows: *const Rows, from: Place, goal_x: f32, direction: Direction) ?Place {
    if (rows.count() == 0) return null;
    const index = rows.rowOf(from);
    switch (direction) {
        .up => if (index == 0) return null,
        .down => if (index + 1 == rows.count()) return null,
    }
    return rows.nearestOn(if (direction == .up) index - 1 else index + 1, goal_x);
}

/// The start of the row `place` is drawn on.
pub fn rowStart(rows: *const Rows, place: Place) Place {
    if (rows.count() == 0) return .{ .offset = 0 };
    return .{ .offset = rows.rows.items[rows.rowOf(place)].start };
}

/// The end of the row `place` is drawn on.
pub fn rowEnd(rows: *const Rows, place: Place) Place {
    if (rows.count() == 0) return place;
    const row = rows.rows.items[rows.rowOf(place)];
    return .{ .offset = row.end, .affinity = if (row.is_wrapped) .upstream else .downstream };
}

const testing = std.testing;

/// The rows of `lines` in a stack that draws each byte 10 wide on rows 20
/// high: each line is one row, and a line that ends in `\` is cut by
/// wrapping, so the next one starts at its end. Every other line ends at a
/// line terminator of one byte.
fn fixture(lines: []const []const u8) !Rows {
    var rows: Rows = .empty;
    errdefer rows.deinit(testing.allocator);
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(testing.allocator);
    var start: u32 = 0;
    for (lines, 0..) |line, index| {
        const is_wrapped = std.mem.endsWith(u8, line, "\\");
        const len: u32 = @intCast(if (is_wrapped) line.len - 1 else line.len);
        edges.clearRetainingCapacity();
        for (0..len + 1) |at| try edges.append(testing.allocator, .{ .offset = start + @as(u32, @intCast(at)), .x = @floatFromInt(at * 10) });
        try rows.append(testing.allocator, .{
            .start = start,
            .end = start + len,
            .is_wrapped = is_wrapped,
            .top = @floatFromInt(index * 20),
            .height = 20,
        }, edges.items);
        start += if (is_wrapped) len else len + 1;
    }
    return rows;
}

test "an offset is drawn on the row that holds it, and a wrapped row's end on either" {
    // "one two " wraps before "three", and a line feed ends "three".
    var rows = try fixture(&.{ "one two \\", "three", "", "four" });
    defer rows.deinit(testing.allocator);

    try testing.expectEqual(0, rows.rowOf(.{ .offset = 0 }));
    try testing.expectEqual(0, rows.rowOf(.{ .offset = 7 }));
    // Offset 8 ends the first row and starts the second.
    try testing.expectEqual(1, rows.rowOf(.{ .offset = 8 }));
    try testing.expectEqual(0, rows.rowOf(.{ .offset = 8, .affinity = .upstream }));
    try testing.expectEqual(80, rows.xOf(.{ .offset = 8, .affinity = .upstream }));
    try testing.expectEqual(0, rows.xOf(.{ .offset = 8 }));
    // Offset 13 is before the line feed and 14 after it, on the empty row.
    try testing.expectEqual(1, rows.rowOf(.{ .offset = 13 }));
    try testing.expectEqual(2, rows.rowOf(.{ .offset = 14 }));
    // An upstream affinity means nothing where no row was wrapped.
    try testing.expectEqual(2, rows.rowOf(.{ .offset = 14, .affinity = .upstream }));
    try testing.expectEqual(3, rows.rowOf(.{ .offset = 15 }));
    try testing.expectEqual(3, rows.rowOf(.{ .offset = 400 }));
}

test "a point finds the nearest place on its row" {
    var rows = try fixture(&.{ "one two \\", "three", "", "four" });
    defer rows.deinit(testing.allocator);

    try testing.expectEqual(Place{ .offset = 2 }, rows.nearest(18, 5));
    try testing.expectEqual(Place{ .offset = 10 }, rows.nearest(18, 25));
    // Past the end of a wrapped row, its end, and not the start of the next.
    try testing.expectEqual(Place{ .offset = 8, .affinity = .upstream }, rows.nearest(500, 5));
    try testing.expectEqual(Place{ .offset = 13 }, rows.nearest(500, 25));
    // An empty row has one place.
    try testing.expectEqual(Place{ .offset = 14 }, rows.nearest(70, 45));
    // Above the rows is the first row, and below them the last.
    try testing.expectEqual(Place{ .offset = 1 }, rows.nearest(12, -30));
    try testing.expectEqual(Place{ .offset = 19 }, rows.nearest(500, 900));
    try testing.expectEqual(9, rows.clusterAt(18, 25));
    try testing.expectEqual(14, rows.clusterAt(18, 45));
}

test "a move up or down keeps its column across a row too short for it" {
    var rows = try fixture(&.{ "a long first row", "ab", "", "a long last row" });
    defer rows.deinit(testing.allocator);

    // From the eleventh column of the first row, with the goal kept.
    const goal: f32 = 110;
    const first: Place = .{ .offset = 11 };
    try testing.expectEqual(goal, rows.xOf(first));
    const second = rows.vertical(first, goal, .down).?;
    try testing.expectEqual(Place{ .offset = 19 }, second);
    const third = rows.vertical(second, goal, .down).?;
    try testing.expectEqual(Place{ .offset = 20 }, third);
    const fourth = rows.vertical(third, goal, .down).?;
    try testing.expectEqual(Place{ .offset = 32 }, fourth);
    try testing.expectEqual(goal, rows.xOf(fourth));
    try testing.expectEqual(null, rows.vertical(fourth, goal, .down));
    // And back up to where it started.
    const back = rows.vertical(rows.vertical(rows.vertical(fourth, goal, .up).?, goal, .up).?, goal, .up).?;
    try testing.expectEqual(first, back);
    try testing.expectEqual(null, rows.vertical(back, goal, .up));
}

test "a move up from the start of a row after a wrap goes to the row above the wrapped one" {
    var rows = try fixture(&.{ "zero", "one two \\", "three" });
    defer rows.deinit(testing.allocator);

    // Offset 13 starts "three" and ends "one two ".
    try testing.expectEqual(Place{ .offset = 5 }, rows.vertical(.{ .offset = 13 }, 0, .up).?);
    try testing.expectEqual(Place{ .offset = 4 }, rows.vertical(.{ .offset = 13, .affinity = .upstream }, 80, .up).?);
    // A move down to the end of a wrapped row stays on that row.
    try testing.expectEqual(Place{ .offset = 13, .affinity = .upstream }, rows.vertical(.{ .offset = 4 }, 500, .down).?);
}

test "the ends of a row are its own, and a wrapped row ends upstream" {
    var rows = try fixture(&.{ "one two \\", "three", "four" });
    defer rows.deinit(testing.allocator);

    try testing.expectEqual(Place{ .offset = 0 }, rows.rowStart(.{ .offset = 3 }));
    try testing.expectEqual(Place{ .offset = 8, .affinity = .upstream }, rows.rowEnd(.{ .offset = 3 }));
    // From the start of the second row, its own ends.
    try testing.expectEqual(Place{ .offset = 8 }, rows.rowStart(.{ .offset = 8 }));
    try testing.expectEqual(Place{ .offset = 13 }, rows.rowEnd(.{ .offset = 8 }));
    // From the end of the first, the first row's.
    try testing.expectEqual(Place{ .offset = 0 }, rows.rowStart(.{ .offset = 8, .affinity = .upstream }));
    try testing.expectEqual(Place{ .offset = 8, .affinity = .upstream }, rows.rowEnd(.{ .offset = 8, .affinity = .upstream }));
}

test "rows that hold no row answer without one" {
    var rows: Rows = .empty;
    defer rows.deinit(testing.allocator);
    try testing.expectEqual(0, rows.rowOf(.{ .offset = 3 }));
    try testing.expectEqual(0, rows.xOf(.{ .offset = 3 }));
    try testing.expectEqual(Place{ .offset = 0 }, rows.nearest(10, 10));
    try testing.expectEqual(null, rows.vertical(.{ .offset = 0 }, 0, .down));
}
