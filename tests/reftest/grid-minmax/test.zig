//! Percent and minmax columns, and a row of at least a length.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `minmax-percent` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .track = .percent(0.25) }, .{ .track = .minmax(.{ .fixed = 50 }, .{ .fr = 1 }) }, .{ .track = .minmax(.min_content, .{ .fixed = 80 }) } },
    .rows = &.{ .{ .track = .fixed(30) }, .{ .track = .minmax(.{ .fixed = 10 }, .auto) } },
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
        const item = ui.open(.{ .id = .index(0), .background = .rgb(0xe6194b), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 2);
    }
    {
        const item = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 30);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 9);
    }
    {
        const item = ui.open(.{ .id = .index(3), .background = .rgb(0xf58231), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 1);
    }
    {
        const item = ui.open(.{ .id = .index(4), .background = .rgb(0x911eb4), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 0);
    }
    {
        const item = ui.open(.{ .id = .index(5), .background = .rgb(0x46f0f0), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 4);
    }
}
