//! Grid items on a baseline, css-grid-2 §11 and css-align-3 §9.3: in each
//! row, the items that align by their first baselines line up, a box
//! taking the baseline of the text inside it below its padding or its
//! margin, and the row is as tall as the shims make it, while an item that
//! aligns to the start keeps the row's top. In a row of a fixed height, the
//! items line up their last baselines at its end. The columns have widths
//! of their own, so that every text starts on a whole pixel.

const zui = @import("zui");
const grid = zui.grid;

const columns: []const grid.TrackPart = &.{ .{ .track = .fixed(90) }, .{ .track = .fixed(90) }, .{ .track = .fixed(90) }, .{ .track = .fixed(90) } };

const first: grid.Template = .{ .columns = columns, .column_gap = .{ .fixed = 4 }, .row_gap = .{ .fixed = 4 }, .align_items = .baseline };
const last: grid.Template = .{
    .columns = columns,
    .rows = &.{.{ .track = .fixed(90) }},
    .column_gap = .{ .fixed = 4 },
    .row_gap = .{ .fixed = 4 },
    .align_items = .last_baseline,
};

const gray: zui.geometry.Color = .rgb(0xe5e7eb);

fn item(ui: *zui.Ui, color: u24, extra: zui.style.Box, bytes: []const u8, look: zui.style.Text) void {
    var box = extra;
    box.background = .rgb(color);
    const element = ui.open(box);
    defer ui.close(element);
    ui.write(bytes, look);
}

const wraps: zui.style.Text = .{ .size = 24, .width = .fill, .wrap = .words };

pub fn declare(ui: *zui.Ui) void {
    {
        const container = ui.open(.{ .grid = &first, .margin = .all(10), .background = gray });
        defer ui.close(container);
        item(ui, 0xfde68a, .{}, "Small", .{ .size = 13 });
        item(ui, 0xbfdbfe, .{}, "Large text", wraps);
        item(ui, 0xbbf7d0, .{ .padding = .{ .top = 12 } }, "Padded", .{ .size = 16 });
        item(ui, 0xfecaca, .{ .align_self = .start }, "Start", .{ .size = 18 });
        item(ui, 0xfde68a, .{}, "Next", .{ .size = 20 });
        item(ui, 0xbfdbfe, .{ .margin = .{ .top = .{ .fixed = 8 } } }, "row", .{ .size = 13 });
    }
    const container = ui.open(.{ .grid = &last, .margin = .all(10), .background = gray });
    defer ui.close(container);
    item(ui, 0xfde68a, .{}, "Small", .{ .size = 13 });
    item(ui, 0xbfdbfe, .{}, "Large text", wraps);
    item(ui, 0xbbf7d0, .{ .padding = .{ .bottom = 10 } }, "Padded", .{ .size = 16 });
}
