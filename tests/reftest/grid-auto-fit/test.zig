//! An auto-fit repeat whose empty columns collapse, centered.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `auto-fit-centered` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{.{ .repeat = .{ .count = .auto_fit, .parts = &.{.{ .track = .fixed(60) }} } }},
    .column_gap = .{ .fixed = 10 },
    .row_gap = .{ .fixed = 0 },
    .justify_content = .center,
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
        words(ui, 2);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 2);
    }
}
