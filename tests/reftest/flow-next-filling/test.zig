//! Columns that fill a row with less room than their content, which are as
//! narrow as a longest word or the widest child of a row that wraps
//! (css-flexbox-1 §4.5 and §9.9.1), a minimum of the column's own, a row as
//! wide as its columns' content, which they share alike, and a row that
//! breaks its lines by those widths (§9.3).

const zui = @import("zui");

const filling: zui.style.Box = .{ .width = .fill, .background = .rgb(0xfde68a) };
const more: zui.style.Box = .{ .width = .{ .grow = 3 }, .background = .rgb(0xbfdbfe) };

fn openRow(ui: *zui.Ui, width: f32, gap: f32) zui.Tape.Node {
    return ui.open(.{ .direction = .row, .width = .{ .fixed = width }, .gap = gap, .background = .rgb(0xe2e8f0) });
}

fn column(ui: *zui.Ui, box: zui.style.Box, text: []const u8) void {
    const node = ui.open(box);
    defer ui.close(node);
    ui.write(text, .{});
}

fn side(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = .rgb(0x1e3a8a) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(8), .gap = 8 });
    defer ui.close(page);
    {
        const row = openRow(ui, 230, 0);
        defer ui.close(row);
        {
            const node = ui.open(filling);
            defer ui.close(node);
            const tiles = ui.open(.{ .direction = .row, .wrap = .wrap, .gap = 6, .line_gap = 6 });
            defer ui.close(tiles);
            for (0..3) |_| ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 14 }, .background = .rgb(0x3b82f6) }));
        }
        side(ui);
    }
    {
        const row = openRow(ui, 260, 6);
        defer ui.close(row);
        column(ui, filling, "some words that wrap");
        column(ui, more, "other words that wrap in a wider column");
    }
    {
        const row = openRow(ui, 150, 6);
        defer ui.close(row);
        column(ui, filling, "unbreakable words");
        side(ui);
        side(ui);
    }
    {
        const row = openRow(ui, 200, 0);
        defer ui.close(row);
        var box = filling;
        box.min_width = .{ .fixed = 160 };
        column(ui, box, "a minimum of its own");
        side(ui);
    }
    {
        const row = ui.open(.{ .direction = .row, .background = .rgb(0xe2e8f0) });
        defer ui.close(row);
        column(ui, filling, "a few words");
        column(ui, filling, "more");
    }
    const row = ui.open(.{ .direction = .row, .wrap = .wrap, .width = .{ .fixed = 200 }, .background = .rgb(0xe2e8f0) });
    defer ui.close(row);
    column(ui, filling, "first of three");
    column(ui, more, "second of them");
    column(ui, filling, "Mississippi");
}
