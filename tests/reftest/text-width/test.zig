//! Boxes that fit a word. In Inter at 14 pixels "Manage" is 53.39 pixels
//! wide and "Dismiss" 51.32, so each box's right edge lands near the middle
//! of a pixel. A text keeps the fraction of its width, as CSS keeps it, and
//! each edge snaps to the nearest pixel, so the boxes are 83.39 and 81.32
//! wide before their right edges snap to 83 and 81.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    for ([_][]const u8{ "Manage", "Dismiss" }, [_]u24{ 0xdbeafe, 0xdcfce7 }, 0..) |word, color, index| {
        const box = ui.open(.{ .id = .index(index), .padding = .symmetric(10, 6), .background = .rgb(color) });
        defer ui.close(box);
        ui.write(word, .{});
    }
}
