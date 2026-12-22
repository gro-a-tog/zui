//! A view's root positioned with a `z-index` of 0 makes a stacking context
//! that keeps its boxes (css-position-3 section 4); a root that makes none
//! hands them to the view around it, where they paint over its boxes.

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

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    for ([_]bool{ true, false }, 0..) |is_context, i| {
        const frame = ui.open(sized(160, 160, 0xe5e7eb, .{ .id = .index(i), .display = .block, .position = .relative, .margin = .all(20) }));
        defer ui.close(frame);
        ui.close(ui.open(sized(80, 60, 0xfca5a5, .{ .position = .absolute, .inset = &.{ .left = px(40), .top = px(40) }, .z_index = 1 })));
        _ = ui.mount(Boxes, .{ .is_context = is_context }, .{ .display = .block, .position = .relative, .width = .{ .fixed = 120 }, .height = .{ .fixed = 120 }, .margin = .all(10) });
    }
}

/// A view with a blue box at level 2 and a green one at level 3, whose root
/// makes a stacking context when `is_context`.
const Boxes = struct {
    pub const Props = struct { is_context: bool };

    pub fn render(_: *Boxes, ui: *zui.Ui, props: Props) !void {
        const root = ui.open(.{
            .display = .block,
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 120 },
            .position = if (props.is_context) .relative else .static,
            .z_index = if (props.is_context) 0 else null,
        });
        defer ui.close(root);
        ui.close(ui.open(sized(80, 60, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .left = px(0), .top = px(0) }, .z_index = 2 })));
        ui.close(ui.open(sized(40, 40, 0x86efac, .{ .position = .absolute, .inset = &.{ .left = px(20), .top = px(50) }, .z_index = 3 })));
    }
};
