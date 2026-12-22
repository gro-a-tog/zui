//! Boxes that fit a word. A text keeps the fraction of its width, as CSS
//! keeps it, and each edge snaps to the nearest pixel: "Manage" in Inter at
//! 14 pixels is 53.39 wide, so its box of 83.39 snaps to 83.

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
