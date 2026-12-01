//! A minimum and a maximum bound a block's width and height, the minimum
//! winning where the two disagree, and a `content_box` size leaves its
//! padding out (CSS 2.2 sections 10.4 and 10.7, CSS Box Sizing 3).

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .min_width = .{ .fixed = 150 }, .height = .{ .fixed = 10 }, .background = .rgb(0xfca5a5) }));
    ui.close(ui.open(.{ .display = .block, .max_width = .{ .percent = 0.5 }, .height = .{ .fixed = 10 }, .background = .rgb(0xfdba74) }));
    ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .padding = .all(5), .box_sizing = .content_box, .background = .rgb(0xfde68a) }));
    ui.close(ui.open(.{ .display = .block, .min_height = .{ .fixed = 25 }, .background = .rgb(0x86efac) }));
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 50 }, .max_height = .{ .fixed = 20 }, .background = .rgb(0x93c5fd) }));
    ui.close(ui.open(.{ .display = .block, .max_width = .{ .fixed = 80 }, .min_width = .{ .fixed = 120 }, .height = .{ .fixed = 10 }, .background = .rgb(0xc4b5fd) }));
    {
        const low = ui.open(.{ .display = .block, .max_height = .{ .fixed = 15 }, .background = .rgb(0xf9a8d4) });
        defer ui.close(low);
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .background = .rgb(0x831843) }));
    }
    ui.close(ui.open(.{ .display = .block, .min_height = .{ .fixed = 10 }, .max_height = .{ .fixed = 5 }, .background = .rgb(0xd9f99d) }));
    ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .max_width = .{ .fixed = 120 }, .min_height = .{ .fixed = 12 }, .margin = .{ .left = .auto, .right = .auto }, .background = .rgb(0x0f766e) }));
}
