//! Text after boxes whose widths have a fraction of a pixel: bars a quarter,
//! a half and three quarters of a pixel over a whole width, texts, whose
//! widths are the sum of their glyphs' advances, a gap of six and a half
//! pixels, and inline boxes with a fraction of padding. WebKit keeps where
//! the next text starts as it is and rounds each glyph's pen from the page
//! (`SkGlyphPositionRoundingSpec`), so the text stands at the quarter of a
//! pixel its place has, and never at the pixel its box rounds to.

const zui = @import("zui");

const blue: zui.geometry.Color = .rgb(0x2563eb);
const green: zui.geometry.Color = .rgb(0x15803d);
const red: zui.geometry.Color = .rgb(0xb91c1c);

fn tick(ui: *zui.Ui, width: f32) void {
    ui.close(ui.open(.{ .width = .{ .fixed = width }, .height = .{ .fixed = 6 }, .background = blue }));
}

fn after(ui: *zui.Ui, width: f32, words: []const u8) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    tick(ui, width);
    ui.write(words, .{});
}

fn shaded(ui: *zui.Ui, words: []const u8) void {
    const box = ui.open(.{ .background = .rgb(0xe5e7eb) });
    defer ui.close(box);
    ui.write(words, .{});
}

fn inlineBox(ui: *zui.Ui, words: []const u8, background: u24, padding: f32) void {
    const box = ui.open(.{ .background = .rgb(background), .padding = .symmetric(padding, 0) });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(12), .gap = 5 });
    defer ui.close(page);
    ui.styleText(.{ .font = .{ .family = .named("Inter") } });
    after(ui, 7.25, "after a quarter of a pixel");
    after(ui, 7.5, "after half a pixel");
    after(ui, 7.75, "after three quarters");
    {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        ui.write("1.", .{ .color = green });
        ui.write("the first step", .{});
        ui.write(", then", .{ .color = red });
        ui.write("the fifth", .{});
    }
    {
        const row = ui.open(.{ .direction = .row, .gap = 6.5 });
        defer ui.close(row);
        shaded(ui, "«");
        ui.write("middle", .{});
        shaded(ui, "»");
        ui.write("and the end", .{});
    }
    {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        tick(ui, 9.25);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 220 }, .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A paragraph after a quarter of a pixel that wraps to a second line.", .{ .line_height = 19 });
    }
    {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        ui.write("Label:", .{ .color = green });
        const p = ui.openParagraph(.{ .width = .{ .fixed = 220 }, .background = .rgb(0xfef9c3) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A paragraph after a text, whose width has a fraction too.", .{ .line_height = 19 });
    }
    const p = ui.openParagraph(.{ .width = .{ .fixed = 300 }, .background = .rgb(0xdcfce7) }, .{});
    defer ui.closeParagraph(p);
    ui.styleText(.{ .line_height = 19 });
    ui.write("Words, ", .{});
    inlineBox(ui, "a box", 0xbfdbfe, 2.5);
    ui.write(" of five more pixels, ", .{});
    inlineBox(ui, "one", 0xfde68a, 1.25);
    ui.write(" of two and a half, ", .{});
    inlineBox(ui, "a third", 0xbfdbfe, 2.5);
    inlineBox(ui, "and", 0xfde68a, 1.25);
    ui.write(" a last word.", .{});
}
