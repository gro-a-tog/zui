//! An opacity under one makes a stacking context that paints at level 0
//! (css-color-4 section 15), so a `z-index` of 10 inside it orders only what
//! it holds, and the box at level 1 paints over it. Stacking contexts and
//! positioned elements at level 0 paint in declaration order. No faded
//! element here holds two boxes that overlap, where zui fades each record
//! on its own and CSS fades the group.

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
    const frame = ui.open(sized(300, 200, 0xe5e7eb, .{ .display = .block, .position = .relative }));
    defer ui.close(frame);
    {
        const faded = ui.open(.{ .display = .block, .opacity = 0.5, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
        defer ui.close(faded);
        leaf(ui, sized(100, 100, 0x1e40af, .{ .position = .relative, .z_index = 10 }));
    }
    leaf(ui, sized(100, 100, 0xfca5a5, .{ .position = .absolute, .z_index = 1, .inset = &.{ .top = px(50), .left = px(50) } }));
    leaf(ui, sized(80, 80, 0x86efac, .{ .position = .absolute, .inset = &.{ .top = px(20), .left = px(150) } }));
    leaf(ui, sized(60, 60, 0xfde68a, .{ .opacity = 0.6, .position = .relative, .inset = &.{ .left = px(120), .top = px(-40) } }));
    leaf(ui, sized(100, 40, 0xbe185d, .{ .opacity = 0.5, .margin = .{ .top = px(10) } }));
}
