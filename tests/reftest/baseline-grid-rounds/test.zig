//! The second round of the grid sizing algorithm, css-grid-2 §12.1 steps 3
//! and 4: an item whose height is a percent of its row and whose width
//! follows from it by an aspect ratio has no width until the rows are
//! sized, so the columns are sized again once its row gives it a height.

const zui = @import("zui");
const grid = zui.grid;

const two: grid.Template = .{ .columns = &.{ .{ .track = .auto }, .{ .track = .auto } } };
const three: grid.Template = .{ .columns = &.{ .{ .track = .auto }, .{ .track = .auto }, .{ .track = .auto } }, .column_gap = .{ .fixed = 10 } };

const gray: zui.geometry.Color = .rgb(0xe5e7eb);

pub fn declare(ui: *zui.Ui) void {
    {
        const container = ui.open(.{ .width = .{ .fixed = 300 }, .grid = &two, .margin = .all(10), .background = gray });
        defer ui.close(container);
        ui.close(ui.open(.{ .height = .{ .percent = 1 }, .aspect_ratio = 1, .justify_self = .start, .background = .rgb(0x6366f1) }));
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 }, .background = .rgb(0xf59e0b) }));
    }
    const container = ui.open(.{ .width = .{ .fixed = 300 }, .grid = &three, .margin = .all(10), .background = gray });
    defer ui.close(container);
    ui.close(ui.open(.{ .height = .{ .percent = 1 }, .aspect_ratio = 2, .justify_self = .start, .background = .rgb(0x10b981) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 60 }, .background = .rgb(0xf43f5e) }));
    ui.close(ui.open(.{ .height = .{ .percent = 1 }, .aspect_ratio = 0.5, .justify_self = .end, .background = .rgb(0x0ea5e9) }));
}
