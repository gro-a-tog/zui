//! An absolute element whose insets along an axis are both `auto` keeps its
//! static position there (css-position-3 section 2.2): in block flow, under
//! the block before it and that block's bottom margin, and in a flex
//! container, where the container would put it as its only item, by
//! `justify-content` and `align-items` (css-flexbox-1 section 4.1). An inset
//! on the other axis places it from the containing block, here the window.

const zui = @import("zui");
const style = zui.style;

fn sized(w: f32, h: f32, color: u24, extra: style.Box) style.Box {
    var box = extra;
    box.width = .{ .fixed = w };
    box.height = .{ .fixed = h };
    box.background = .rgb(color);
    return box;
}

fn leaf(ui: *zui.Ui, box: style.Box) void {
    ui.close(ui.open(box));
}

pub fn declare(ui: *zui.Ui) void {
    {
        const blocks = ui.open(.{ .display = .block, .width = .{ .fixed = 150 }, .padding = .all(10), .background = .rgb(0xe5e7eb) });
        defer ui.close(blocks);
        leaf(ui, .{ .display = .block, .height = .{ .fixed = 20 }, .margin = .{ .bottom = .{ .fixed = 10 } }, .background = .rgb(0xfca5a5) });
        leaf(ui, sized(30, 30, 0xfdba74, .{ .position = .absolute }));
        leaf(ui, .{ .display = .block, .height = .{ .fixed = 20 }, .background = .rgb(0x86efac) });
        leaf(ui, sized(20, 20, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 100 } } }));
    }
    {
        const centered = ui.open(sized(200, 60, 0xe5e7eb, .{ .direction = .row, .margin = .{ .top = .{ .fixed = 10 } }, .align_main = .center, .align_cross = .center }));
        defer ui.close(centered);
        leaf(ui, sized(40, 20, 0xc4b5fd, .{ .position = .absolute }));
    }
    const ended = ui.open(sized(200, 60, 0xe5e7eb, .{ .margin = .{ .top = .{ .fixed = 10 } }, .align_main = .end, .align_cross = .end }));
    defer ui.close(ended);
    leaf(ui, sized(30, 10, 0xf9a8d4, .{}));
    leaf(ui, sized(40, 20, 0xbe185d, .{ .position = .absolute }));
}
