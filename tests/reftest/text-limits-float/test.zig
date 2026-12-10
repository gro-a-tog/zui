//! A float at the very start of a paragraph brings no break opportunity,
//! since css-text-3 §5.1 says that out-of-flow elements introduce no soft
//! wrap opportunity, so no empty first row stands beside it. A word too
//! wide for the room beside the float moves down past it, as CSS 2.2 §9.5
//! moves a line box with no room for its content and WebKitGTK draws it:
//! right below a float shorter than a row, below a taller one, and below
//! it too for a word wider than the whole paragraph, which overflows
//! there. A word that fits beside the float stays there.

const zui = @import("zui");

fn paragraph(ui: *zui.Ui, words: []const u8, height: f32) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 160 }, .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = height }, .background = .rgb(0xf59e0b) }));
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 12 });
    defer ui.close(column);
    paragraph(ui, "Incomprehensibilities and short words after it.", 8);
    paragraph(ui, "Incomprehensibilities and short words after it.", 30);
    paragraph(ui, "Antidisestablishmentarianisms", 8);
    paragraph(ui, "Fit and words after it.", 30);
}
