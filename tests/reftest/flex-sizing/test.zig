//! What any element declares of its own box: `box_sizing`, a minimum and a
//! maximum, a percent maximum, an aspect ratio from a width and from a
//! height, margins, a border that takes layout space, and a percent margin,
//! which is of the parent's width.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .width = .{ .fixed = 300 }, .margin = .all(10), .gap = 4, .background = .rgb(0xe5e7eb) });
    defer ui.close(column);
    ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .padding = .all(10), .box_sizing = .content_box, .background = .rgb(0xfca5a5) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .min_width = .{ .fixed = 150 }, .background = .rgb(0xfdba74) }));
    ui.close(ui.open(.{ .height = .{ .fixed = 10 }, .align_self = .stretch, .max_width = .{ .percent = 0.5 }, .background = .rgb(0xfde68a) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .padding = .all(5), .box_sizing = .content_box, .min_width = .{ .fixed = 60 }, .background = .rgb(0x86efac) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .aspect_ratio = 4, .background = .rgb(0x93c5fd) }));
    ui.close(ui.open(.{ .height = .{ .fixed = 20 }, .aspect_ratio = 3, .background = .rgb(0xc4b5fd) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = 5 }, .bottom = .{ .fixed = 5 }, .left = .{ .fixed = 20 } }, .background = .rgb(0xf9a8d4) }));
    {
        const framed = ui.open(.{ .padding = .all(2), .border = .{ .widths = .all(3), .color = .rgb(0x0f766e) }, .background = .rgb(0xa5f3fc) });
        defer ui.close(framed);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = .rgb(0x134e4a) }));
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 }, .margin = .{ .left = .{ .percent = 0.1 } }, .background = .rgb(0xd9f99d) }));
}
