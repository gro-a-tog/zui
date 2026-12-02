//! Boxes that start a block formatting context of their own stand clear of
//! the floats of the one they are in, as CSS 2.2 section 9.5 has it: a flow
//! root whose width is `auto` narrows to the room beside a float and its
//! text wraps there, one with a width too wide for that room moves down
//! below the float, and a flex container narrows beside a right float as a
//! flow root does beside a left one.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 60 }, .height = .{ .fixed = 70 }, .background = .rgb(0x3b82f6) }));
    {
        const narrowed = ui.open(.{ .display = .flow_root, .padding = .all(4), .background = .rgb(0xdbeafe) });
        defer ui.close(narrowed);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A flow root beside a float narrows to the room it leaves, and its text wraps there.", .{});
    }
    ui.close(ui.open(.{ .display = .flow_root, .width = .{ .fixed = 250 }, .height = .{ .fixed = 16 }, .margin = .{ .top = .{ .fixed = 6 } }, .background = .rgb(0xf59e0b) }));
    {
        const flex = ui.open(.{ .padding = .all(4), .background = .rgb(0xbbf7d0) });
        defer ui.close(flex);
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = .rgb(0x16a34a) }));
    }
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 50 }, .height = .{ .fixed = 40 }, .margin = .{ .top = .{ .fixed = 8 } }, .background = .rgb(0x8b5cf6) }));
    const flex = ui.open(.{ .padding = .all(4), .margin = .{ .top = .{ .fixed = 8 } }, .background = .rgb(0xfde68a) });
    defer ui.close(flex);
    ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = .rgb(0xb45309) }));
}
