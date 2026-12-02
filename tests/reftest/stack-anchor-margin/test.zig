//! An anchored element keeps its insets and margins from its anchor, as
//! `position-area` has them (css-anchor-position-1 section 3.1): the area on
//! its side of the anchor shrinks by its insets, and its margin box lines
//! up in what is left. Below the anchor and lined up by its start, the red
//! box moves down by its top inset and margin and right by its left ones.
//! Right of the anchor and lined up by its end, the blue box moves right by
//! its left margin and up by its bottom inset and margin.

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

fn size(length: f32) style.Sizing {
    return .{ .fixed = length };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .width = size(400), .height = size(300) });
    defer ui.close(page);
    const target = ui.open(.{ .width = size(80), .height = size(30), .margin = .{ .top = px(40), .left = px(60) }, .background = .rgb(0x9ca3af) });
    ui.close(target);
    ui.close(ui.open(.{
        .position = .{ .anchored = .{ .to = target, .side = .bottom, .alignment = .start } },
        .inset = &.{ .top = px(5), .left = px(6) },
        .margin = .{ .top = px(3), .left = px(4) },
        .width = size(50),
        .height = size(20),
        .background = .rgb(0xef4444),
    }));
    ui.close(ui.open(.{
        .position = .{ .anchored = .{ .to = target, .side = .right, .alignment = .end } },
        .inset = &.{ .bottom = px(2) },
        .margin = .{ .left = px(8), .bottom = px(3) },
        .width = size(20),
        .height = size(20),
        .background = .rgb(0x3b82f6),
    }));
}
