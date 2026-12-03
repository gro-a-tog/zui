//! Three boxes moved by a transform, each holding a red box positioned at
//! a level and a slot that mounts a view whose root makes no stacking
//! context, and in which a blue box is positioned at a level of its own. A
//! transform makes a stacking context and the containing block of the
//! positioned elements inside it (css-transforms-1 section 2), so the view
//! hands the blue box to the transformed box, whose context orders it
//! among the red one, as CSS 2.2 Appendix E does: the blue box at level 2
//! over the red one at level 1 in the box turned through 90 degrees, under
//! the red one at level 2 in the translated box, and in the box turned
//! through 180 degrees, which holds a yellow strip in flow above the slot,
//! the blue box at level -1, moved up over the strip, paints after the
//! box's background and under the strip.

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

const Case = struct { transform: zui.space.Mat4, own: i32, handed: i32, has_strip: bool = false };

pub fn declare(ui: *zui.Ui) void {
    const cases = [_]Case{
        .{ .transform = .rotationZ(std.math.pi / 2.0), .own = 1, .handed = 2 },
        .{ .transform = .translation(.{ .x = 5, .y = 10, .z = 0 }), .own = 2, .handed = 1 },
        .{ .transform = .rotationZ(std.math.pi), .own = 1, .handed = -1, .has_strip = true },
    };
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    for (cases, 0..) |case, i| {
        const frame = ui.open(sized(110, 140, 0xe5e7eb, .{ .id = .index(i), .display = .block, .margin = .symmetric(10, 20), .transform = case.transform }));
        defer ui.close(frame);
        ui.close(ui.open(sized(60, 50, 0xfca5a5, .{ .position = .absolute, .inset = &.{ .left = px(30), .top = px(30) }, .z_index = case.own })));
        if (case.has_strip) ui.close(ui.open(sized(110, 30, 0xfde68a, .{ .display = .block })));
        _ = ui.mount(Handing, .{ .z = case.handed, .top = if (case.has_strip) -30 else 0 }, .{ .display = .block, .position = .relative, .width = .{ .fixed = 80 }, .height = .{ .fixed = 90 }, .margin = .all(10) });
    }
}

/// A view whose root makes no stacking context, with a blue box positioned
/// at level `z`, `top` from the top of its slot.
const Handing = struct {
    pub const Props = struct { z: i32, top: f32 };

    pub fn render(_: *Handing, ui: *zui.Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        ui.close(ui.open(sized(60, 50, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .left = px(0), .top = px(props.top) }, .z_index = props.z })));
    }
};
