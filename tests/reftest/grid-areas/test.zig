//! A page of four named areas.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `areas` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .track = .fixed(80) }, .{ .track = .fr(1) } },
    .rows = &.{ .{ .track = .fixed(30) }, .{ .track = .auto }, .{ .track = .fixed(20) } },
    .areas = &.{ "head head", "nav  main", "foot foot" },
    .column_gap = .{ .fixed = 4 },
    .row_gap = .{ .fixed = 4 },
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
        const item = ui.open(.{ .id = .index(0), .background = .rgb(0xe6194b), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .ident = "main" }, .end = .{ .ident = "main" } }, .grid_row = &.{ .start = .{ .ident = "main" }, .end = .{ .ident = "main" } } });
        defer ui.close(item);
        words(ui, 40);
    }
    {
        const item = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .ident = "head" }, .end = .{ .ident = "head" } }, .grid_row = &.{ .start = .{ .ident = "head" }, .end = .{ .ident = "head" } } });
        defer ui.close(item);
        words(ui, 0);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .ident = "foot" }, .end = .{ .ident = "foot" } }, .grid_row = &.{ .start = .{ .ident = "foot" }, .end = .{ .ident = "foot" } } });
        defer ui.close(item);
        words(ui, 0);
    }
    {
        const item = ui.open(.{ .id = .index(3), .background = .rgb(0xf58231), .direction = .row, .wrap = .wrap, .grid_column = &.{ .start = .{ .ident = "nav" }, .end = .{ .ident = "nav" } }, .grid_row = &.{ .start = .{ .ident = "nav" }, .end = .{ .ident = "nav" } } });
        defer ui.close(item);
        words(ui, 3);
    }
}
