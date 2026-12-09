//! A text with more rows beside floats than a fixed list of bands held:
//! at 4 pixels a row, about seventy rows stand beside a float 290 high, and
//! the first half of them beside a second float on the other side too.
//! Each row takes the room both floats leave it, as CSS 2.2 section 9.5
//! shortens each line box beside a float, down to the last row beside one.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.styleText(.{ .size = 5, .line_height = 4 });
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 230 }, .height = .{ .fixed = 290 }, .background = .rgb(0x3b82f6) }));
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 20 }, .height = .{ .fixed = 150 }, .background = .rgb(0xf59e0b) }));
    ui.write("one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten red sky one two six ten", .{ .wrap = .words });
}
