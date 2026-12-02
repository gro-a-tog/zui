//! A blur of a box, and of a box with a child that overflows it, which
//! the blur spreads past the box as one picture.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(30), .gap = 40 });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = .rgb(0x1d4ed8), .filter = &.{.{ .blur = 4 }} }));
    {
        const parent = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = .rgb(0xf59e0b), .filter = &.{.{ .blur = 2 }} });
        defer ui.close(parent);
        ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .background = .rgb(0x000000), .margin = .{ .top = .{ .fixed = 30 } } }));
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = .rgb(0x10b981), .radius = .all(40), .filter = &.{.{ .blur = 8 }} }));
}
