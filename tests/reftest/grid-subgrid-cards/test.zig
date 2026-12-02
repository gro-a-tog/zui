//! Two cards that take their rows from the grid, so that their sections line up.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `subgrid-cards` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .track = .fixed(120) }, .{ .track = .fixed(120) } },
    .rows = &.{ .{ .track = .auto }, .{ .track = .auto } },
    .column_gap = .{ .fixed = 10 },
    .row_gap = .{ .fixed = 0 },
};
const subgrid_0: grid.Template = .{
    .column_gap = .{ .fixed = 0 },
    .row_gap = .{ .fixed = 0 },
};
const subgrid_3: grid.Template = .{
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
        const item = ui.open(.{ .id = .index(0), .grid = &subgrid_0, .subgrid = .{ .columns = false, .rows = true }, .grid_row = &.{ .start = .{ .span = .{ .count = 2 } }, .end = .auto } });
        defer ui.close(item);
        {
            const inner = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap });
            defer ui.close(inner);
            words(ui, 30);
        }
        {
            const inner = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap });
            defer ui.close(inner);
            words(ui, 10);
        }
    }
    {
        const item = ui.open(.{ .id = .index(3), .grid = &subgrid_3, .subgrid = .{ .columns = false, .rows = true }, .grid_row = &.{ .start = .{ .span = .{ .count = 2 } }, .end = .auto } });
        defer ui.close(item);
        {
            const inner = ui.open(.{ .id = .index(4), .background = .rgb(0x911eb4), .direction = .row, .wrap = .wrap });
            defer ui.close(inner);
            words(ui, 10);
        }
        {
            const inner = ui.open(.{ .id = .index(5), .background = .rgb(0x46f0f0), .direction = .row, .wrap = .wrap });
            defer ui.close(inner);
            words(ui, 50);
        }
    }
}
