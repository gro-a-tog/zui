//! Texts beside floats that read right to left or end in an ellipsis
//! (CSS 2.2 section 9.5). A row that does not wrap stays beside the float,
//! as WebKit keeps it, with its ellipsis within the room the float leaves.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
        defer ui.close(outer);
        ui.styleDirection(.right_to_left);
        ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 90 }, .height = .{ .fixed = 40 }, .background = .rgb(0x3b82f6) }));
        ui.write("A text that reads right to left ends each row at the right of the room beside the float, and the rows under it at the right of the box.", .{ .wrap = .words });
    }
    {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .margin = .{ .top = .{ .fixed = 10 } }, .background = .rgb(0xfef3c7) });
        defer ui.close(outer);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 90 }, .height = .{ .fixed = 20 }, .background = .rgb(0x10b981) }));
        ui.write("A row that never wraps runs past the box and ends in an ellipsis", .{ .overflow = .ellipsis, .wrap = .none });
    }
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .margin = .{ .top = .{ .fixed = 10 } }, .background = .rgb(0xfce7f3) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 90 }, .height = .{ .fixed = 20 }, .background = .rgb(0xec4899) }));
    ui.write("A short row\nA second row beside the float ends in an ellipsis within its room\nA third row below the float ends in an ellipsis at the right of the box", .{ .overflow = .ellipsis, .wrap = .none });
}
