//! `direction: rtl` with `text-align: start`: each line of a paragraph
//! that reads right to left starts at the right of its width, the period at
//! the end of its text goes to its left end, a sentence in English wraps
//! and keeps each line at the right, and `end` puts a line at the left.

const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    const lines = [_]struct { []const u8, zui.geometry.Color, zui.paragraph.TextAlign, f32 }{
        .{ "\u{5e9}\u{5d5}\u{5e8}\u{5d4} \u{5e8}\u{5d0}\u{5e9}\u{5d5}\u{5e0}\u{5d4} \u{5de}\u{5d9}\u{5d5}\u{5e9}\u{5e8}\u{5ea} \u{5dc}\u{5d9}\u{5de}\u{5d9}\u{5df}.", .rgb(0xf1f5f9), .start, 220 },
        .{ "English text in a paragraph that reads right to left.", .rgb(0xfef9c3), .start, 200 },
        .{ "\u{5e1}\u{5d5}\u{5e3} \u{5d4}\u{5e9}\u{5d5}\u{5e8}\u{5d4}", .rgb(0xdcfce7), .end, 200 },
    };
    for (lines) |line| {
        const p = ui.openParagraph(.{ .width = .{ .fixed = line[3] }, .padding = .all(8), .background = line[1] }, .{ .text_align = line[2] });
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write(line[0], .{});
    }
}
