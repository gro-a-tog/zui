//! Texts whose boxes start at a quarter, a half and three quarters of a
//! pixel, down, across and both at once. WebKit rounds where a glyph stands
//! once, from its place on the page: a baseline goes to the nearest pixel
//! from the box's unrounded top and the row's fraction together
//! (`TextBoxPainter::textOriginFromPaintRect`), and a pen picks the bitmap
//! of the quarter of a pixel it stands at on the page
//! (`SkGlyphPositionRoundingSpec`). The bars and the ticks put each box
//! off a pixel, and the line heights of 18.5 and of 1.25 times the size put
//! a row's baseline at a fraction too.

const zui = @import("zui");

const blue: zui.geometry.Color = .rgb(0x2563eb);

fn bar(ui: *zui.Ui, height: f32) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 110 }, .height = .{ .fixed = height }, .background = blue }));
}

fn down(ui: *zui.Ui, words: []const u8, background: u24, line_height: ?f32) void {
    const box = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 110 }, .background = .rgb(background) });
    defer ui.close(box);
    ui.write(words, .{ .line_height = line_height, .wrap = .words });
}

fn across(ui: *zui.Ui, tick: f32, words: []const u8, background: u24, line_height: ?f32) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = tick }, .height = .{ .fixed = 6 }, .background = blue }));
    const box = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 110 }, .background = .rgb(background) });
    defer ui.close(box);
    ui.write(words, .{ .line_height = line_height, .wrap = .words });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(page);
    ui.styleText(.{ .font = .{ .family = .named("Inter") } });
    const normal: ?f32 = null;
    {
        const column = ui.open(.{});
        defer ui.close(column);
        bar(ui, 3.25);
        down(ui, "a quarter of a pixel down", 0xf1f5f9, 18.5);
        bar(ui, 3.5);
        down(ui, "half a pixel further down", 0xfef9c3, zui.style.line_height.times(1.25));
        bar(ui, 3.5);
        down(ui, "three quarters of a pixel", 0xdcfce7, 18.5);
        bar(ui, 3.25);
        down(ui, "and back on a whole pixel", 0xfde68a, 20);
    }
    const column = ui.open(.{ .gap = 4 });
    defer ui.close(column);
    across(ui, 12.25, "a quarter across", 0xf1f5f9, normal);
    across(ui, 12.5, "a half across", 0xfef9c3, normal);
    across(ui, 12.75, "three quarters", 0xdcfce7, normal);
    ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 2.5 }, .background = blue }));
    across(ui, 12.5, "half a pixel on both axes at once", 0xfde68a, 18.5);
    ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 2.75 }, .background = blue }));
    across(ui, 12.25, "a quarter on both axes at once", 0xe9d5ff, 18.5);
}
