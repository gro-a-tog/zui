//! Stacking contexts with a negative `z-index` paint over their stacking
//! context's own background and under everything in flow in it, the more
//! negative first (CSS 2.2 Appendix E, step 2). In a flex container, a
//! `z-index` makes an item a stacking context though it is not positioned
//! (css-flexbox-1 section 5.4), and the row is no stacking context, so its
//! item at -1 paints under the row's own background.

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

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
        const context = ui.open(sized(300, 150, 0xe5e7eb, .{ .display = .block, .position = .relative, .z_index = 0, .padding = .all(20) }));
        defer ui.close(context);
        leaf(ui, sized(120, 60, 0xfca5a5, .{}));
        leaf(ui, sized(120, 60, 0x1e40af, .{ .position = .absolute, .z_index = -1, .inset = &.{ .top = px(40), .left = px(40) } }));
        leaf(ui, sized(120, 60, 0x86efac, .{ .position = .absolute, .z_index = -2, .inset = &.{ .top = px(60), .left = px(60) } }));
        leaf(ui, sized(60, 30, 0xfde68a, .{ .position = .relative, .inset = &.{ .top = px(-20), .left = px(80) } }));
    }
    const row = ui.open(.{ .direction = .row, .margin = .{ .top = px(10) }, .padding = .all(10), .background = .rgb(0xe5e7eb) });
    defer ui.close(row);
    leaf(ui, sized(80, 60, 0xfca5a5, .{ .z_index = 2 }));
    leaf(ui, sized(80, 60, 0x86efac, .{ .margin = .{ .left = px(-30), .top = px(10) } }));
    leaf(ui, sized(80, 60, 0x93c5fd, .{ .z_index = -1, .margin = .{ .left = px(-30), .top = px(20) } }));
    leaf(ui, sized(80, 60, 0xc4b5fd, .{ .z_index = 0, .margin = .{ .left = px(-30) } }));
}
