//! Auto-placement by columns, with an item ordered first, in a grid that fits its columns.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `column-flow` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .rows = &.{ .{ .track = .fixed(40) }, .{ .track = .fixed(40) }, .{ .track = .fixed(40) } },
    .auto_columns = &.{.fixed(70)},
    .flow = .column,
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
    const container = ui.open(.{ .grid = &template });
    defer ui.close(container);
    {
        const item = ui.open(.{ .id = .index(0), .background = .rgb(0xe6194b), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 1);
    }
    {
        const item = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap, .grid_row = &.{ .start = .{ .span = .{ .count = 2 } }, .end = .auto } });
        defer ui.close(item);
        words(ui, 2);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 3);
    }
    {
        const item = ui.open(.{ .id = .index(3), .background = .rgb(0xf58231), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 4);
    }
    {
        const item = ui.open(.{ .id = .index(4), .background = .rgb(0x911eb4), .direction = .row, .wrap = .wrap, .order = -1 });
        defer ui.close(item);
        words(ui, 5);
    }
    {
        const item = ui.open(.{ .id = .index(5), .background = .rgb(0x46f0f0), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 6);
    }
}
