//! A list that follows its end, and is longer than it is high, shows its end
//! as a new list: the last row stands on its bottom padding, and the rows
//! above it run up past its top, as `justify-content: flex-end` lets
//! overflowing items run past the start of a column.

const zui = @import("zui");

const heights = [_]f32{ 20, 30, 10 };
const colors = [_]u24{ 0xfca5a5, 0x93c5fd, 0x86efac };

pub fn declare(ui: *zui.Ui) void {
    const list = ui.measuredList(.named("rows"), .{
        .count = 40,
        .follow = .end,
        .box = .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 120 }, .padding = .all(4), .background = .rgb(0xe5e7eb) },
    });
    defer ui.close(list.node);
    // As `overflow: hidden` on the HTML side, it draws no scrollbar.
    ui.styleScrollbar(.{ .width = .none });
    for (list.first..list.end) |i| {
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = heights[i % 3] }, .background = .rgb(colors[i % 3]) }));
    }
}
