//! A subgrid with padding, whose items size the parent's columns with it.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `subgrid-padding` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .track = .fixed(60) }, .{ .track = .auto }, .{ .track = .auto }, .{ .track = .fixed(60) } },
    .column_gap = .{ .fixed = 0 },
    .row_gap = .{ .fixed = 0 },
    .justify_content = .start,
};
const subgrid_0: grid.Template = .{
    .rows = &.{ .{ .track = .auto }, .{ .track = .auto } },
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
        const item = ui.open(.{ .id = .index(0), .grid = &subgrid_0, .subgrid = .{ .columns = true, .rows = false }, .padding = .{ .top = 6, .right = 10, .bottom = 6, .left = 40 }, .grid_column = &.{ .start = .{ .nth = .{ .index = 2 } }, .end = .{ .span = .{ .count = 2 } } } });
        defer ui.close(item);
        {
            const inner = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = 1 } }, .end = .auto }, .grid_row = &.{ .start = .{ .nth = .{ .index = 1 } }, .end = .auto } });
            defer ui.close(inner);
            words(ui, 5);
        }
        {
            const inner = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = 2 } }, .end = .auto }, .grid_row = &.{ .start = .{ .nth = .{ .index = 1 } }, .end = .auto } });
            defer ui.close(inner);
            words(ui, 3);
        }
        {
            const inner = ui.open(.{ .id = .index(3), .background = .rgb(0xf58231), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = 1 } }, .end = .{ .nth = .{ .index = 3 } } }, .grid_row = &.{ .start = .{ .nth = .{ .index = 2 } }, .end = .auto } });
            defer ui.close(inner);
            words(ui, 12);
        }
    }
    {
        const item = ui.open(.{ .id = .index(4), .background = .rgb(0x911eb4), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .nth = .{ .index = 1 } }, .end = .auto } });
        defer ui.close(item);
        words(ui, 2);
    }
}
