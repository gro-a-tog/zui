//! Two boxes moved by a transform, the first scaled to half its size and
//! the second turned through 180 degrees, each holding a list scrolled down
//! whose header is sticky (css-position-3 section 3.4): 0 from the top of
//! the first list, scrolled 50, and 10 from the top of the second,
//! scrolled 70. A transform makes the containing block and the stacking
//! context of what it holds (css-transforms-1 section 2), and the header
//! sticks to its scroll container inside it, so each header stands at its
//! inset from the top of its list, scaled or turned with the box.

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

fn moved(ui: *zui.Ui, transform: zui.space.Mat4, comptime name: []const u8, top: f32, scroll: f32) void {
    const box = ui.open(sized(160, 200, 0xe5e7eb, .{ .display = .block, .margin = .all(20), .transform = transform }));
    defer ui.close(box);
    const list = ui.open(sized(140, 120, 0xf1f5f9, .{ .id = .named(name), .display = .block, .margin = .all(10), .scroll = .vertical }));
    defer ui.close(list);
    leaf(ui, .{ .display = .block, .position = .sticky, .inset = &.{ .top = px(top) }, .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0xfdba74) });
    for (0..6) |i| leaf(ui, .{ .id = .index(i), .display = .block, .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(if (i % 2 == 0) 0x93c5fd else 0x86efac) });
    ui.scrollTo(list, .{ .y = scroll });
}

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    moved(ui, .scaling(.{ .x = 0.5, .y = 0.5, .z = 1 }), "first", 0, 50);
    moved(ui, .rotationZ(std.math.pi), "second", 10, 70);
}
