//! A list of rows of different heights at its top: rows of 20, 30 and 10 in
//! turn fill the list from its padding down and run past its bottom, cut by
//! its edge. The list first guesses each row at 50, declares too few, and
//! declares the rest once paint has measured them, within the same frame.

const zui = @import("zui");

const heights = [_]f32{ 20, 30, 10 };
const colors = [_]u24{ 0xfca5a5, 0x93c5fd, 0x86efac };

pub fn declare(ui: *zui.Ui) void {
    const list = ui.measuredList(.named("rows"), .{
        .count = 50,
        .estimate = 50,
        .box = .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 120 }, .padding = .all(4), .background = .rgb(0xe5e7eb) },
    });
    defer ui.close(list.node);
    for (list.first..list.end) |i| {
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = heights[i % 3] }, .background = .rgb(colors[i % 3]) }));
    }
}
