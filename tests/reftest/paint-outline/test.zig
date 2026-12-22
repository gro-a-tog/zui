//! Outlines with offsets, dashed and inside the box, each taking no space.
//! CSS computes a side of style `none` to no width, which zui does not, so
//! the page declares those widths 0.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(20), .gap = 24 });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = .rgb(0xdbeafe), .outline = &.{ .width = 3, .color = .rgb(0xdc2626), .offset = 4 } }));
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = .rgb(0xdcfce7), .outline = &.{ .width = 2, .style = .dashed, .color = .rgb(0x15803d), .offset = 2 } }));
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = .rgb(0xf3e8ff), .outline = &.{ .width = 4, .color = .rgb(0x6b21a8), .offset = -10 } }));
    ui.close(ui.open(.{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 60 },
        .background = .rgb(0xfef3c7),
        .border = .{ .widths = .{ .top = 5, .bottom = 5 }, .color = .rgb(0xb45309), .styles = .{ .left = .none, .right = .none } },
    }));
}
