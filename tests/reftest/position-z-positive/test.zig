//! Positioned elements at level `auto` or 0 paint in declaration order over
//! everything in flow, and those with a positive `z-index` paint after them
//! in ascending order, declaration order breaking a tie (CSS 2.2 Appendix E,
//! steps 8 and 9). A `z-index` inside a stacking context orders only what
//! that context holds: the box at 100 stays under the box at 1 beside it.

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

/// A box points at its insets, which here are constants, since the box
/// outlives this call.
fn placed(comptime top: f32, comptime left: f32, z: ?i32, color: u24) style.Box {
    return .{
        .position = .absolute,
        .inset = comptime &.{ .top = px(top), .left = px(left) },
        .z_index = z,
        .width = .{ .fixed = 100 },
        .height = .{ .fixed = 80 },
        .background = .rgb(color),
    };
}

fn leaf(ui: *zui.Ui, box: style.Box) void {
    ui.close(ui.open(box));
}

pub fn declare(ui: *zui.Ui) void {
    const frame = ui.open(.{ .display = .block, .position = .relative, .width = .{ .fixed = 320 }, .height = .{ .fixed = 220 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(frame);
    leaf(ui, placed(10, 10, 3, 0xfca5a5));
    leaf(ui, placed(40, 40, 1, 0xfdba74));
    leaf(ui, placed(70, 70, null, 0x86efac));
    leaf(ui, placed(100, 100, 2, 0x93c5fd));
    leaf(ui, placed(20, 120, 1, 0xc4b5fd));
    const context = ui.open(placed(120, 200, 0, 0xf9a8d4));
    defer ui.close(context);
    leaf(ui, .{
        .position = .absolute,
        .inset = &.{ .top = px(-40), .left = px(-40) },
        .z_index = 100,
        .width = .{ .fixed = 60 },
        .height = .{ .fixed = 60 },
        .background = .rgb(0xbe185d),
    });
}
