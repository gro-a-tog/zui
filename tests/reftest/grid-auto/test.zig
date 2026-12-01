//! Auto columns that share the width by their content.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `auto-wrap` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .track = .auto }, .{ .track = .auto }, .{ .track = .auto } },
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
    const container = ui.open(.{ .width = .{ .fixed = 300 }, .grid = &template });
    defer ui.close(container);
    {
        const item = ui.open(.{ .id = .index(0), .background = .rgb(0xe6194b), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 3);
    }
    {
        const item = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 8);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 30);
    }
}
