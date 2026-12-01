//! Boxes that fit a word. In Inter at 14 pixels "Manage" is 53.39 pixels
//! wide and "Dismiss" 51.32, so each box's right edge lands near the middle
//! of a pixel.

const zui = @import("zui");

/// zui rounds the width of a line of text up to a whole pixel, in
/// `sizeOf` of `src/text/LineCache.zig`, so these boxes are 54 and 52
/// pixels wide inside. CSS keeps 53.39 and 51.32 and snaps each edge to the
/// nearest pixel, so WebKit's boxes end one pixel sooner.
pub const known_difference = "zui rounds a text's width up to a whole pixel, and CSS keeps the fraction";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    for ([_][]const u8{ "Manage", "Dismiss" }, [_]u24{ 0xdbeafe, 0xdcfce7 }, 0..) |word, color, index| {
        const box = ui.open(.{ .id = .index(index), .padding = .symmetric(10, 6), .background = .rgb(color) });
        defer ui.close(box);
        ui.write(word, .{});
    }
}
