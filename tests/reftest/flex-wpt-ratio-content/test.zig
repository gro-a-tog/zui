//! What a box with an aspect ratio adds to the content of its container
//! (css-sizing-4 §5.1, css-flexbox-1 §4.5 and §9.8). A container of
//! `min-content` width is as wide as the box whose ratio makes its width of
//! its height. A height of content is the height the ratio gives. An item
//! of a set width and height shrinks no further than its ratio makes of its
//! height, so it leaves a row of no width. A row that fits its content is
//! as wide as the item whose ratio makes its width of the height it
//! stretches to, with the item's margins.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    {
        const narrow = ui.open(.{ .display = .block, .width = .min_content, .padding = .all(5), .background = .rgb(0xfde68a) });
        defer ui.close(narrow);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 40 }, .aspect_ratio = 2, .background = .rgb(0x713f12) }));
    }
    ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .height = .min_content, .aspect_ratio = 4, .background = .rgb(0x86efac) }));
    {
        const row = ui.open(.{ .display = .flex, .direction = .row, .align_cross = .start, .width = .{ .fixed = 0 }, .height = .{ .fixed = 50 }, .background = .rgb(0x94a3b8) });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .aspect_ratio = 1, .flex = .initial, .background = .rgb(0x93c5fd) }));
    }
    {
        const column = ui.open(.{ .display = .flex, .direction = .column, .align_cross = .start });
        defer ui.close(column);
        const row = ui.open(.{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .fixed = 60 }, .background = .rgb(0xc4b5fd) });
        defer ui.close(row);
        ui.close(ui.open(.{ .aspect_ratio = 1, .margin = .all(10), .flex = .initial, .background = .rgb(0x4c1d95) }));
    }
}
