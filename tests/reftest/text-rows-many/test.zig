//! A text with about seventy rows beside floats, each taking the room both
//! floats leave it, as CSS 2.2 section 9.5 shortens each line box.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.styleText(.{ .size = 5, .line_height = 4 });
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 230 }, .height = .{ .fixed = 290 }, .background = .rgb(0x3b82f6) }));
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 20 }, .height = .{ .fixed = 150 }, .background = .rgb(0xf59e0b) }));
    ui.write("one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten", .{ .wrap = .words });
}
