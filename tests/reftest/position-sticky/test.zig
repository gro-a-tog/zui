//! A sticky element lies where flow puts it until its inset would leave the
//! scrollport's edge, and then moves no further than that edge, while it
//! stays inside its parent (css-position-3 section 3.4). The first box
//! scrolls nothing: a `top` already inside the scrollport moves nothing, and
//! a `bottom` past the scrollport's bottom pulls its box up into view. With
//! no scroll container around it, the window is the scrollport.

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

fn high(h: f32, color: u24, extra: style.Box) style.Box {
    var box = extra;
    box.display = .block;
    box.height = .{ .fixed = h };
    box.background = .rgb(color);
    return box;
}

fn leaf(ui: *zui.Ui, box: style.Box) void {
    ui.close(ui.open(box));
}

pub fn declare(ui: *zui.Ui) void {
    {
        const list = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 120 }, .scroll = .vertical, .background = .rgb(0xe5e7eb) });
        defer ui.close(list);
        leaf(ui, high(30, 0xfca5a5, .{}));
        leaf(ui, high(20, 0xfdba74, .{ .position = .sticky, .inset = &.{ .top = px(10) } }));
        leaf(ui, high(150, 0x86efac, .{}));
        leaf(ui, high(20, 0x93c5fd, .{ .position = .sticky, .inset = &.{ .bottom = px(5) } }));
    }
    const frame = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 }, .margin = .{ .top = px(10) }, .background = .rgb(0xe5e7eb) });
    defer ui.close(frame);
    leaf(ui, high(20, 0xc4b5fd, .{ .position = .sticky, .inset = &.{ .top = px(140) } }));
}
