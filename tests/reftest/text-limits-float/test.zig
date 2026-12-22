//! A float at the start of a paragraph brings no break opportunity
//! (css-text-3 §5.1), and a word too wide for the room beside it moves down
//! past it (CSS 2.2 §9.5), as WebKitGTK draws it.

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
