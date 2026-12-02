//! Percent insets and sizes of absolute elements are of the containing
//! block's padding box, its height for `top`, `bottom` and `height` and its
//! width for the others, and an axis whose two insets are `auto` keeps the
//! static position (css-position-3 sections 3.2 and 2.2). A relative
//! element's percent insets are of its containing block's content box.

const zui = @import("zui");
const style = zui.style;

fn pct(fraction: f32) style.Length {
    return .{ .percent = fraction };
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
    const frame = ui.open(sized(300, 200, 0xe5e7eb, .{ .display = .block, .position = .relative, .margin = .all(10), .padding = .all(20) }));
    defer ui.close(frame);
    leaf(ui, sized(100, 30, 0xfca5a5, .{}));
    leaf(ui, .{ .position = .absolute, .inset = &.{ .left = pct(0.1), .top = pct(0.25) }, .width = .{ .percent = 0.2 }, .height = .{ .percent = 0.1 }, .background = .rgb(0xfdba74) });
    leaf(ui, sized(50, 50, 0x86efac, .{ .position = .absolute, .inset = &.{ .right = pct(0.05), .bottom = pct(0.1) } }));
    leaf(ui, sized(30, 30, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .left = pct(0.5) } }));
    leaf(ui, sized(40, 20, 0xc4b5fd, .{ .position = .absolute, .inset = &.{ .top = pct(0.75) } }));
    leaf(ui, sized(40, 20, 0xbe185d, .{ .position = .relative, .inset = &.{ .left = pct(0.6), .top = pct(0.1) } }));
}
