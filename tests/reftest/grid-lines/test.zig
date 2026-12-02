//! Named and negative lines, and implicit columns before and after the explicit ones.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `lines` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .names = &.{"a"} }, .{ .track = .fixed(50) }, .{ .names = &.{"b"} }, .{ .track = .fixed(60) }, .{ .names = &.{"a"} }, .{ .track = .fixed(70) }, .{ .names = &.{"b"} } },
    .auto_columns = &.{ .fixed(20), .fixed(30) },
    .column_gap = .{ .fixed = 0 },
    .row_gap = .{ .fixed = 0 },
};

fn words(ui: *zui.Ui, count: usize) void {
    for (0..count) |index| {
        const word = ui.open(.{ .id = .index(index), .width = .{ .fixed = 10 }, .height = .{ .fixed = 20 } });
        ui.close(word);
    }
}

pub fn declare(ui: *zui.Ui) void {
    const container = ui.open(.{ .width = .{ .fixed = 380 }, .grid = &template });
    defer ui.close(container);
    {
        const item = ui.open(.{ .id = .index(0), .background = .rgb(0xe6194b), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = 2, .name = "a" } }, .end = .{ .span = .{ .count = 1, .name = "b" } } } });
        defer ui.close(item);
        words(ui, 1);
    }
    {
        const item = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = -5 } }, .end = .auto }, .grid_row = &.{ .start = .{ .nth = .{ .index = 2 } }, .end = .auto } });
        defer ui.close(item);
        words(ui, 1);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .ident = "b" }, .end = .{ .nth = .{ .index = -1 } } }, .grid_row = &.{ .start = .{ .nth = .{ .index = 3 } }, .end = .auto } });
        defer ui.close(item);
        words(ui, 1);
    }
    {
        const item = ui.open(.{ .id = .index(3), .background = .rgb(0xf58231), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = 5 } }, .end = .{ .span = .{ .count = 2 } } }, .grid_row = &.{ .start = .{ .nth = .{ .index = 4 } }, .end = .auto } });
        defer ui.close(item);
        words(ui, 1);
    }
}
