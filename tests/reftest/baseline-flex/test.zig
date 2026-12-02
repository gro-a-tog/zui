//! Flex items on a baseline, css-align-3 §9 and css-flexbox-1 §8.3: texts
//! of different sizes and numbers of lines stand on their first baselines
//! in one row and on their last baselines in another, and a box takes the
//! baseline of the text inside it, below its padding or its margin. Each
//! item has a width of its own, so that every text starts on a whole pixel,
//! where WebKit would start one at the fraction where its neighbour ends.

const zui = @import("zui");

const gray: zui.geometry.Color = .rgb(0xe5e7eb);

/// An item 90 wide with `color` behind it and one text in it.
fn item(ui: *zui.Ui, color: u24, extra: zui.style.Box, bytes: []const u8, look: zui.style.Text) void {
    var box = extra;
    box.width = .{ .fixed = 90 };
    box.background = .rgb(color);
    const element = ui.open(box);
    defer ui.close(element);
    ui.write(bytes, look);
}

const wraps: zui.style.Text = .{ .size = 24, .width = .fill, .wrap = .words };

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 380 }, .margin = .all(10), .align_cross = .baseline, .background = gray });
        defer ui.close(row);
        item(ui, 0xfde68a, .{}, "Small", .{ .size = 13 });
        item(ui, 0xbfdbfe, .{}, "Large text", wraps);
        item(ui, 0xbbf7d0, .{ .padding = .{ .top = 12 } }, "Padded", .{ .size = 16 });
        item(ui, 0xfecaca, .{ .margin = .{ .top = .{ .fixed = 6 } } }, "Margin", .{ .size = 18 });
    }
    const row = ui.open(.{
        .direction = .row,
        .width = .{ .fixed = 380 },
        .height = .{ .fixed = 100 },
        .margin = .{ .left = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } },
        .align_cross = .last_baseline,
        .background = gray,
    });
    defer ui.close(row);
    item(ui, 0xfde68a, .{}, "Small", .{ .size = 13 });
    item(ui, 0xbfdbfe, .{}, "Large text", wraps);
    item(ui, 0xbbf7d0, .{ .padding = .{ .bottom = 8 } }, "Padded", .{ .size = 16 });
}
