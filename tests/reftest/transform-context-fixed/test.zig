//! A page scrolled 40 down, holding a box moved by a transform with two
//! `fixed` boxes inside it, a purple one 10 from its bottom right corner
//! and a red one a fifth of its width from its left at its top, and an
//! orange `fixed` box outside it. A transform makes the containing block of
//! the fixed elements inside it (css-transforms-1 section 2), so the purple
//! and red boxes stand against the moved box and scroll with the page,
//! while the orange box stands 10 from the bottom right corner of the
//! window.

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
    const page = ui.open(.{ .id = .named("page"), .display = .block, .width = .{ .fixed = 400 }, .height = .{ .fixed = 300 }, .scroll = .vertical });
    defer ui.close(page);
    // As `overflow: hidden` on the HTML side, it draws no scrollbar.
    ui.styleScrollbar(.{ .width = .none });
    {
        const moved = ui.open(sized(200, 120, 0xe5e7eb, .{
            .display = .block,
            .margin = .{ .top = px(60), .right = px(20), .bottom = px(20), .left = px(20) },
            .transform = .translation(.{ .x = 10, .y = 10, .z = 0 }),
        }));
        defer ui.close(moved);
        leaf(ui, sized(40, 20, 0xa855f7, .{ .position = .fixed, .inset = &.{ .right = px(10), .bottom = px(10) } }));
        leaf(ui, sized(30, 30, 0xfca5a5, .{ .position = .fixed, .inset = &.{ .left = .{ .percent = 0.2 }, .top = px(0) } }));
    }
    leaf(ui, sized(50, 30, 0xfdba74, .{ .position = .fixed, .inset = &.{ .right = px(10), .bottom = px(10) } }));
    leaf(ui, sized(20, 500, 0xf1f5f9, .{ .display = .block }));
    ui.scrollTo(page, .{ .y = 40 });
}
