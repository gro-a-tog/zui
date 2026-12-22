//! The automatic minimum of a flex item that holds a paragraph
//! (css-flexbox-1 §4.5): squeezed by a sibling that does not shrink, it
//! stops at its longest word, where its paragraph wraps.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    const row = ui.open(.{ .display = .flex, .direction = .row, .align_cross = .start, .width = .{ .fixed = 150 }, .background = .rgb(0xfde68a) });
    defer ui.close(row);
    {
        const item = ui.open(.{ .display = .block, .flex = .initial, .background = .rgb(0x93c5fd) });
        defer ui.close(item);
        const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("several words wrapping", .{});
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 140 }, .height = .{ .fixed = 20 }, .background = .rgb(0x1e3a8a) }));
}
