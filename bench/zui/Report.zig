//! What a window of one of the benchmark's scenes shows once its first
//! frame is up, which it prints as one line of JSON: how many elements its
//! root view declared, how many rectangles its scene draws, and whether
//! those are the scene's own, in their order and their colors. The web
//! pages check their scenes the same way, by counting their elements and
//! the painted ones and reading each color back (`bench/web/pages/`).
//!
//! The line is this struct, which `std.json.Stringify.value` writes as
//! std/json/Stringify.zig writes any struct, leaving out the fields that
//! are null because they belong to the other scene.

const Report = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const grid = @import("grid.zig");
const table = @import("table.zig");

kind: []const u8 = "startup",
lib: []const u8 = "zui",
scene: []const u8,
/// The grid's size, the variant that lays it out and its style, as
/// `bench/scenes.md` names them.
size: ?[]const u8 = null,
variant: ?[]const u8 = null,
style: ?[]const u8 = null,
/// The table's rows and the cells of each.
rows: ?u32 = null,
cells: ?u32 = null,
/// The elements of the grid's root view: the root, the rows and the cells.
elements: ?usize = null,
/// The rows the table declared, past the edges of what shows as well.
rows_declared: ?u32 = null,
/// The rectangles the scene draws.
quads: usize,
/// Whether the rectangles are the scene's, in order, each in its color,
/// and nothing else.
colors_match: bool,
/// The window's size in logical pixels, and the device pixels each of
/// them covers.
viewport: [2]f32,
scale: f32,

/// What a window shows of the grid in `state`, laid out by `grid.Whole`,
/// from its `scene` and the tape of its root view. `size` names the grid.
pub fn ofGrid(gpa: Allocator, scene: *const zui.scene.Scene, root: *const zui.Tape, state: *const grid.State, size: []const u8) Allocator.Error!Report {
    const records = try drawnRecords(gpa, scene);
    defer gpa.free(records);
    return .{
        .scene = "grid",
        .size = size,
        .variant = "rebuild",
        .style = @tagName(state.style),
        .elements = root.nodes.len,
        .quads = records.len,
        .colors_match = grid.matches(state, records, false),
        .viewport = .{ scene.viewport.w, scene.viewport.h },
        .scale = scene.scale,
    };
}

/// What a window shows of the table, laid out by `table.Table` and not
/// scrolled, from its `scene` and the tape of its root view. The table has
/// drawn a frame, so its list has declared its rows.
pub fn ofTable(gpa: Allocator, scene: *const zui.scene.Scene, root: *const zui.Tape) Allocator.Error!Report {
    const records = try drawnRecords(gpa, scene);
    defer gpa.free(records);
    const declared = root.clips.items[0].list.?.rows;
    return .{
        .scene = "table",
        .rows = table.rows,
        .cells = table.cells,
        .rows_declared = declared.end - declared.first,
        .quads = records.len,
        .colors_match = showsTable(records, scene.viewport.h, scene.scale),
        .viewport = .{ scene.viewport.w, scene.viewport.h },
        .scale = scene.scale,
    };
}

/// Writes the report as one line of JSON.
pub fn write(report: Report, writer: *Io.Writer) Io.Writer.Error!void {
    try std.json.Stringify.value(report, .{ .emit_null_optional_fields = false }, writer);
    try writer.writeByte('\n');
}

/// Every record `scene` draws, in the order a renderer draws them, with its
/// rectangle in window coordinates. The testing renderer lists them for the
/// scene it holds, whichever window drew it. The caller frees the result.
fn drawnRecords(gpa: Allocator, scene: *const zui.scene.Scene) Allocator.Error![]zui.scene.Record {
    const reader: zui.testing.Backend.Renderer = .{ .scene = scene, .size = .{ 0, 0 } };
    return reader.records(gpa);
}

/// Whether `records` are the rows at the top of the table that reach into a
/// window `height` logical pixels high, each row and then its cells, in
/// their colors and at their places. `table.matches` asks for each place
/// exactly, which holds at a scale of 1. At another scale every edge snaps
/// to a device pixel, so a place may be off by half of one.
fn showsTable(records: []const zui.scene.Record, height: f32, scale: f32) bool {
    const end: usize = @min(@as(usize, @trunc(@ceil(height / table.row_height))), table.rows);
    if (records.len != end * (1 + table.cells)) return false;
    // A little more than half a device pixel, for the rounding of the
    // products that snap an edge.
    const off = (0.5 / scale) + 0.001;
    for (0..end) |row| {
        const at = records[row * (1 + table.cells) ..][0 .. 1 + table.cells];
        const top = @as(f32, @floatFromInt(row)) * table.row_height;
        if (!std.meta.eql(at[0].color, if (row % 2 == 0) table.even_row else table.odd_row)) return false;
        if (@abs(at[0].rect.y - top) > off) return false;
        for (at[1..], 0..) |cell, index| {
            if (!std.meta.eql(cell.color, table.cellColor(row, index))) return false;
            if (@abs(cell.rect.y - (top + table.row_pad)) > off) return false;
        }
    }
    return true;
}

const testing = std.testing;
const Window = zui.testing.Window;

/// The window of the isolated compositor, 1280 by 720, as the platform of
/// `fit.zig` hands it to the app.
const fitted: Window.Options = .{ .size = .{ .w = 1920, .h = 1080 }, .scale = 1280.0 / 1920.0 };

test "a grid's window reports the scene's elements and rectangles in its colors, laid out at 1920 by 1080 and drawn at two thirds" {
    const gpa = testing.allocator;
    for ([_]grid.Grid{ .small, .large }, [_][]const u8{ "small", "large" }) |size, name| {
        var state: grid.State = try .init(gpa, size, .styled);
        defer state.deinit(gpa);
        var window: Window = try .init(gpa, testing.io, grid.Whole, .{ .state = &state }, fitted);
        defer window.deinit();
        try window.frame();

        const report: Report = try .ofGrid(gpa, &window.core.scene, &window.core.views.items(.tape)[0], &state, name);
        try testing.expectEqual(size.elements(), report.elements.?);
        try testing.expectEqual(size.rectangles(), report.quads);
        try testing.expect(report.colors_match);
        try testing.expectEqualStrings(name, report.size.?);
        try testing.expectEqualStrings("styled", report.style.?);
        try testing.expectEqual([2]f32{ 1920, 1080 }, report.viewport);
        try testing.expectEqual(1280, @round(report.viewport[0] * report.scale));
        try testing.expectEqual(720, @round(report.viewport[1] * report.scale));
    }
}

test "a grid whose state moved on from the picture does not match" {
    const gpa = testing.allocator;
    var state: grid.State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, grid.Whole, .{ .state = &state }, fitted);
    defer window.deinit();
    try window.frame();

    // The cell's color changes in the state and not in the scene, which has
    // drawn no frame since.
    state.versions[421] += 1;
    const report: Report = try .ofGrid(gpa, &window.core.scene, &window.core.views.items(.tape)[0], &state, "small");
    try testing.expect(!report.colors_match);
    try testing.expectEqual(1050, report.quads);
}

test "the table's window reports the 45 rows that show, the rows it declared, and their colors, at either scale" {
    const gpa = testing.allocator;
    for ([_]Window.Options{ fitted, .{ .size = .{ .w = 1920, .h = 1080 } } }) |options| {
        var window: Window = try .init(gpa, testing.io, table.Table, .{}, options);
        defer window.deinit();
        try window.frame();

        const report: Report = try .ofTable(gpa, &window.core.scene, &window.core.views.items(.tape)[0]);
        try testing.expectEqual(45 * 6, report.quads);
        // One row past the bottom edge and eight more, and none above the
        // first row.
        try testing.expectEqual(45 + 1 + table.overscan, report.rows_declared.?);
        try testing.expect(report.colors_match);
        try testing.expectEqual(100_000, report.rows.?);
    }
}

test "the table's check refuses rows out of order and a cell in the wrong color" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, table.Table, .{}, fitted);
    defer window.deinit();
    try window.frame();
    const records = try drawnRecords(gpa, &window.core.scene);
    defer gpa.free(records);
    try testing.expect(showsTable(records, 1080, fitted.scale));

    std.mem.swap(zui.scene.Record, &records[0], &records[6]);
    try testing.expect(!showsTable(records, 1080, fitted.scale));
    std.mem.swap(zui.scene.Record, &records[0], &records[6]);
    records[8].color = .rgb(0xffffff);
    try testing.expect(!showsTable(records, 1080, fitted.scale));
    try testing.expect(!showsTable(records[6..], 1080, fitted.scale));
}

test "each scene's line holds the fields of its scene and none of the other's" {
    const gpa = testing.allocator;
    const grid_report: Report = .{ .scene = "grid", .size = "small", .variant = "rebuild", .style = "styled", .elements = 1051, .quads = 1050, .colors_match = true, .viewport = .{ 1920, 1080 }, .scale = 1 };
    const table_report: Report = .{ .scene = "table", .rows = 100_000, .cells = 5, .rows_declared = 54, .quads = 270, .colors_match = true, .viewport = .{ 1920, 1080 }, .scale = 1 };

    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try grid_report.write(&out.writer);
    try table_report.write(&out.writer);
    var lines = std.mem.splitScalar(u8, out.written(), '\n');

    const grid_line = try std.json.parseFromSlice(std.json.Value, gpa, lines.next().?, .{});
    defer grid_line.deinit();
    const grid_fields = grid_line.value.object;
    try testing.expectEqualStrings("startup", grid_fields.get("kind").?.string);
    try testing.expectEqualStrings("zui", grid_fields.get("lib").?.string);
    try testing.expectEqual(1051, grid_fields.get("elements").?.integer);
    try testing.expectEqual(true, grid_fields.get("colors_match").?.bool);
    try testing.expectEqual(null, grid_fields.get("rows_declared"));

    const table_line = try std.json.parseFromSlice(std.json.Value, gpa, lines.next().?, .{});
    defer table_line.deinit();
    const table_fields = table_line.value.object;
    try testing.expectEqual(54, table_fields.get("rows_declared").?.integer);
    try testing.expectEqual(270, table_fields.get("quads").?.integer);
    try testing.expectEqual(null, table_fields.get("size"));
    try testing.expectEqual(null, table_fields.get("elements"));
    try testing.expectEqualStrings("", lines.rest());
}
