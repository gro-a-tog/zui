//! Text in the system's default face, dark on light, at 11, 12, 13 and 15 pixels and at
//! 48, drawn as zui draws text by default: FreeType darkens the stems, and
//! the renderer corrects each glyph's coverage by the luminance of its
//! color. WebKitGTK does neither, so the pixels along the stems of small
//! text differ, and the text at 48 pixels, which darkening leaves alone,
//! differs least.

const zui = @import("zui");

pub const stem_darkening = true;
pub const known_difference = "zui darkens stems and corrects the coverage of glyphs, which WebKitGTK does not";
pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 4, .background = .rgb(0xffffff) });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .sans }, .color = .rgb(0x000000) });
    const lines = [_]struct { px: f32, line_height: f32, text: []const u8 }{
        .{ .px = 11, .line_height = 16, .text = "Small text keeps its weight at eleven pixels." },
        .{ .px = 11, .line_height = 16, .text = "the quick brown fox jumps over a lazy dog" },
        .{ .px = 12, .line_height = 18, .text = "Small text keeps its weight at twelve pixels." },
        .{ .px = 12, .line_height = 18, .text = "the quick brown fox jumps over a lazy dog" },
        .{ .px = 13, .line_height = 19, .text = "Small text keeps its weight at thirteen pixels." },
        .{ .px = 13, .line_height = 19, .text = "the quick brown fox jumps over a lazy dog" },
        .{ .px = 15, .line_height = 21, .text = "Small text keeps its weight at fifteen pixels." },
        .{ .px = 15, .line_height = 21, .text = "the quick brown fox jumps over a lazy dog" },
        .{ .px = 48, .line_height = 57, .text = "Hamburg" },
    };
    for (lines, 0..) |line, index| {
        const box = ui.open(.{ .id = .index(index) });
        defer ui.close(box);
        ui.styleText(.{ .size = line.px, .line_height = line.line_height });
        ui.write(line.text, .{});
    }
}
