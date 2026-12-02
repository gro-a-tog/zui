//! `clear`: a block that clears the right float goes below it, with its
//! margins, and the margin after it collapses with the next one's; a
//! paragraph that clears the left float starts below that one; a block whose
//! margin already takes it past the float it clears needs no clearance; and
//! a float that clears goes below the floats before it (CSS 2.2 section
//! 9.5.2).

const zui = @import("zui");

fn float(ui: *zui.Ui, side: zui.style.Float, width: f32, height: f32, color: u24) void {
    ui.close(ui.open(.{ .float = side, .width = .{ .fixed = width }, .height = .{ .fixed = height }, .background = .rgb(color) }));
}

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    float(ui, .left, 60, 50, 0x3b82f6);
    float(ui, .right, 50, 30, 0xf59e0b);
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("Short lines between two floats.", .{});
    }
    // Beside the left float, out of its way: WebKit paints a float above
    // the blocks after it, and zui in declaration order.
    ui.close(ui.open(.{ .display = .block, .clear = .right, .height = .{ .fixed = 12 }, .margin = .{ .top = .{ .fixed = 4 }, .bottom = .{ .fixed = 15 }, .left = .{ .fixed = 70 } }, .background = .rgb(0x10b981) }));
    {
        const p = ui.openParagraph(.{ .clear = .left, .margin = margins(5, 0) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A paragraph that clears the left float starts below it.", .{});
    }
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(0, 8), .background = .rgb(0xa78bfa) }));
    float(ui, .right, 40, 20, 0xef4444);
    ui.close(ui.open(.{ .display = .block, .clear = .both, .height = .{ .fixed = 10 }, .margin = margins(30, 0), .background = .rgb(0x0ea5e9) }));
    float(ui, .left, 30, 15, 0x6366f1);
    ui.close(ui.open(.{ .float = .left, .clear = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 15 }, .background = .rgb(0xec4899) }));
}
