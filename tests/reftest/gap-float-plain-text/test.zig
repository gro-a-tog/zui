//! Texts written straight into a block beside floats: one wraps in the
//! room a float leaves, and one that does not wrap and is too wide goes
//! below the float (CSS 2.2 section 9.5).

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 80 }, .height = .{ .fixed = 50 }, .margin = .{ .right = .{ .fixed = 10 } }, .background = .rgb(0x3b82f6) }));
    ui.write("A text written straight into the box wraps beside the float.", .{ .wrap = .words });
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 220 }, .height = .{ .fixed = 30 }, .background = .rgb(0xf59e0b) }));
    ui.write("This one goes below the float.", .{ .wrap = .none });
}
