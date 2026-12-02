//! Arabic in paragraphs that read right to left: the letters join as
//! HarfBuzz shapes a run in its direction, each line starts at the right,
//! and the lines wrap on the logical text.

const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write("\u{645}\u{631}\u{62d}\u{628}\u{627} \u{628}\u{627}\u{644}\u{639}\u{627}\u{644}\u{645}\u{60c} \u{647}\u{630}\u{647} \u{641}\u{642}\u{631}\u{629} \u{628}\u{627}\u{644}\u{644}\u{63a}\u{629} \u{627}\u{644}\u{639}\u{631}\u{628}\u{64a}\u{629} \u{62a}\u{644}\u{62a}\u{641} \u{625}\u{644}\u{649} \u{639}\u{631}\u{636}\u{647}\u{627}.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = .rgb(0xfef9c3) }, .{});
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write("\u{643}\u{62a}\u{627}\u{628} \u{62c}\u{62f}\u{64a}\u{62f}", .{});
    }
}
