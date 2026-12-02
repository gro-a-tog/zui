//! A box that clips holds what is in flow inside it, a relative element
//! included, but not an absolute element whose containing block is outside
//! it (css-overflow-3 section 3): the first box is not positioned, so the
//! window places its absolute child, which shows whole. The second box is
//! positioned and clips its absolute children, the one at level 5 too,
//! which paints over everything after it and is still cut by the box.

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
        const open = ui.open(sized(150, 100, 0xe5e7eb, .{ .display = .block, .clip = true, .margin = .all(10) }));
        defer ui.close(open);
        leaf(ui, sized(120, 80, 0xfca5a5, .{ .position = .absolute, .inset = &.{ .top = px(60), .left = px(100) } }));
        leaf(ui, sized(120, 30, 0x86efac, .{ .position = .relative, .inset = &.{ .left = px(100) } }));
    }
    const closed = ui.open(sized(150, 100, 0xe5e7eb, .{ .display = .block, .position = .relative, .clip = true, .margin = .all(10) }));
    defer ui.close(closed);
    leaf(ui, sized(120, 80, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .top = px(60), .left = px(100) } }));
    leaf(ui, sized(60, 60, 0xc4b5fd, .{ .position = .absolute, .z_index = 5, .inset = &.{ .top = px(-20), .left = px(-20) } }));
    leaf(ui, sized(50, 50, 0xfde68a, .{}));
}
