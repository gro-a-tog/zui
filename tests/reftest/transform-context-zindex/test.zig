//! Two boxes turned by a transform, each holding a yellow strip in flow and
//! three boxes positioned against it: a green one at level -1 and a red and
//! a blue one that overlap. A transform makes a stacking context
//! (css-transforms-1 section 2), so the levels inside it order its own
//! elements as CSS 2.2 Appendix E does: the green box paints after the
//! turned box's background and under the strip, and the red box at level 2
//! over the blue one at level 1 in the first box, the blue box over the red
//! one in the second, turned through 90 and 180 degrees with them.

const std = @import("std");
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

fn turned(ui: *zui.Ui, transform: zui.space.Mat4, red: i32, blue: i32) void {
    const box = ui.open(sized(160, 160, 0xe5e7eb, .{ .display = .block, .margin = .symmetric(10, 20), .transform = transform }));
    defer ui.close(box);
    leaf(ui, sized(120, 30, 0xfde68a, .{ .display = .block }));
    leaf(ui, sized(50, 60, 0x86efac, .{ .position = .absolute, .inset = &.{ .left = px(10), .top = px(10) }, .z_index = -1 }));
    leaf(ui, sized(70, 50, 0xfca5a5, .{ .position = .absolute, .inset = &.{ .left = px(20), .top = px(40) }, .z_index = red }));
    leaf(ui, sized(70, 50, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .left = px(60), .top = px(70) }, .z_index = blue }));
}

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    turned(ui, .rotationZ(std.math.pi / 2.0), 2, 1);
    turned(ui, .rotationZ(std.math.pi), 1, 2);
}
