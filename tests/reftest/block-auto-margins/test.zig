//! `auto` margins across a block: two center a block with a width, one
//! takes all that is left, a block with none is over-constrained and keeps
//! its left margin, `auto` margins beside an `auto` width are zero, and a
//! block wider than its container has `auto` margins of zero (CSS 2.2
//! sections 10.3.3 and 10.4).

const zui = @import("zui");

fn px(value: f32) zui.style.Length {
    return .{ .fixed = value };
}

fn bar(ui: *zui.Ui, width: zui.style.Sizing, margin: zui.style.Margin, color: u24) void {
    ui.close(ui.open(.{ .display = .block, .width = width, .height = .{ .fixed = 10 }, .margin = margin, .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .padding = .{ .top = 5, .bottom = 5 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    bar(ui, .{ .fixed = 100 }, .{ .left = .auto, .right = .auto }, 0xfca5a5);
    bar(ui, .{ .fixed = 100 }, .{ .left = .auto, .right = px(20) }, 0xfdba74);
    bar(ui, .{ .fixed = 100 }, .{ .left = px(30), .right = .auto }, 0xfde68a);
    bar(ui, .{ .fixed = 100 }, .{ .left = px(30), .right = px(50) }, 0x86efac);
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .max_width = .{ .fixed = 200 }, .margin = .{ .left = .auto, .right = .auto }, .background = .rgb(0x93c5fd) }));
    bar(ui, .{ .fixed = 350 }, .{ .left = .auto, .right = .auto }, 0xc4b5fd);
    bar(ui, .{ .percent = 0.5 }, .{ .top = px(5), .bottom = px(5), .left = .auto, .right = .auto }, 0xf9a8d4);
    bar(ui, .auto, .{ .left = .auto, .right = .auto }, 0xd9f99d);
    bar(ui, .{ .fixed = 60 }, .{ .left = .auto }, 0x0f766e);
}
