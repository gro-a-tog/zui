//! Three boxes, each holding a red box positioned at a level and a slot
//! that mounts a view whose root makes no stacking context, and in which a
//! blue box is positioned at a level of its own. The view hands the blue
//! box to the view around it, so the levels of the red box and the blue
//! one order the two as one stacking context, the root's, as CSS 2.2
//! Appendix E orders the positioned elements of an element that makes
//! none: the blue box at level 2 over the red one at level 1, and the blue
//! one at level 1 under the red one at level 2. The third box makes a
//! stacking context with a `z-index` of 0 and holds a yellow strip in flow
//! above the slot, and its blue box at level -1, moved up over the strip,
//! paints after the box's own background and under the strip, at step 2
//! of the box's context, where the view's slot would paint it over the
//! strip.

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

const Case = struct { own: i32, handed: i32, is_context: bool = false };

const cases = [_]Case{
    .{ .own = 1, .handed = 2 },
    .{ .own = 2, .handed = 1 },
    .{ .own = 1, .handed = -1, .is_context = true },
};

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .margin = .{ .top = px(20) } });
    defer ui.close(row);
    for (cases, 0..) |case, i| {
        const frame = ui.open(sized(110, 140, 0xe5e7eb, .{
            .id = .index(i),
            .display = .block,
            .position = .relative,
            .z_index = if (case.is_context) 0 else null,
            .margin = .all(10),
        }));
        defer ui.close(frame);
        ui.close(ui.open(sized(60, 50, 0xfca5a5, .{ .position = .absolute, .inset = &.{ .left = px(30), .top = px(30) }, .z_index = case.own })));
        if (case.is_context) ui.close(ui.open(.{ .display = .block, .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0xfde68a) }));
        _ = ui.mount(Handing, .{ .z = case.handed, .top = if (case.is_context) -30 else 0 }, .{ .display = .block, .position = .relative, .width = .{ .fixed = 80 }, .height = .{ .fixed = 90 }, .margin = .all(10) });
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
