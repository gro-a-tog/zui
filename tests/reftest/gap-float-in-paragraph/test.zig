//! Floats declared among a paragraph's runs. Each leaves the line and goes
//! to the top of the line that holds it, where the room there holds it
//! beside the content before it, and to the top of the next line otherwise
//! (CSS 2.2 section 9.5.1), and the lines beside it are shortened.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("A float that fits ", .{});
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .margin = .{ .left = .{ .fixed = 6 } }, .background = .rgb(0xf59e0b) }));
    ui.write("stands at the top of its line, and the lines beside it are shorter. One that comes at the end of a full line", .{});
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 50 }, .height = .{ .fixed = 30 }, .margin = .{ .right = .{ .fixed = 6 } }, .background = .rgb(0x3b82f6) }));
    ui.write(" waits for the next.", .{});
}
