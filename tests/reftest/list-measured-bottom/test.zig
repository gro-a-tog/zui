//! Rows that do not fill a list aligned to its bottom stand at its bottom, as
//! `justify-content: flex-end` stands them, above its padding. The list
//! first guesses each row at 5, and puts the room above them right once
//! paint has measured them, within the same frame.

const zui = @import("zui");

const heights = [_]f32{ 20, 30, 10 };
const colors = [_]u24{ 0xfca5a5, 0x93c5fd, 0x86efac };

pub fn declare(ui: *zui.Ui) void {
    const list = ui.measuredList(.named("rows"), .{
        .count = 3,
        .estimate = 5,
        .alignment = .bottom,
        .box = .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 120 }, .padding = .all(4), .background = .rgb(0xe5e7eb) },
    });
    defer ui.close(list.node);
    for (list.first..list.end) |i| {
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = heights[i % 3] }, .background = .rgb(colors[i % 3]) }));
    }
}
