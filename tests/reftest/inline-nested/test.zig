//! Inline boxes inside inline boxes: each takes its padding where it starts
//! and ends, and paints its background over its parent's, on every line it
//! reaches.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("Outer ", .{});
        const outer = ui.open(.{ .background = .rgb(0xfde68a), .padding = .symmetric(6, 0) });
        ui.write("yellow box ", .{});
        const inner = ui.open(.{ .background = .rgb(0xf9a8d4), .padding = .symmetric(4, 0) });
        ui.write("with a pink one", .{});
        ui.close(inner);
        ui.write(" inside", .{});
        ui.close(outer);
        ui.write(" and the end.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 120 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("Nested ", .{});
        const outer = ui.open(.{ .background = .rgb(0xa7f3d0), .padding = .symmetric(5, 0) });
        ui.write("boxes ", .{});
        const inner = ui.open(.{ .background = .rgb(0x93c5fd), .padding = .symmetric(3, 0) });
        ui.write("break across", .{});
        ui.close(inner);
        ui.write(" lines", .{});
        ui.close(outer);
        ui.write(" too.", .{});
    }
}
