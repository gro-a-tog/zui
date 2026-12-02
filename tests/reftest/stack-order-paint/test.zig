//! Flex and grid items paint in the order their `order` gives, as they lay
//! out: order-modified document order (css-flexbox-1 section 5.4,
//! css-grid-2 section 9). Each container declares red, green and blue, and
//! their `order` puts green first and red last, so where two overlap the
//! later one in that order covers the other.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{ .columns = &.{ .{ .track = .fixed(40) }, .{ .track = .fixed(40) }, .{ .track = .fixed(60) } } };

fn item(ui: *zui.Ui, order: i32, color: u24, overlap: f32) void {
    ui.close(ui.open(.{ .order = order, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .margin = .{ .right = .{ .fixed = overlap } }, .background = .rgb(color) }));
}

fn items(ui: *zui.Ui, overlap: f32) void {
    item(ui, 2, 0xef4444, overlap);
    item(ui, 0, 0x22c55e, overlap);
    item(ui, 1, 0x3b82f6, overlap);
}

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        items(ui, -20);
    }
    {
        const cells = ui.open(.{ .grid = &template, .margin = .{ .top = .{ .fixed = 10 } }, .padding = .all(10), .background = .rgb(0xe5e7eb) });
        defer ui.close(cells);
        items(ui, 0);
    }
}
