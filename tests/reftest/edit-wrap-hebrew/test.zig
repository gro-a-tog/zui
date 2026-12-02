//! Paragraphs of Hebrew that read right to left: two that wrap and one
//! that does not. Each line starts at the right of its width, and the
//! white space a soft wrap leaves at the end of a line hangs past its left
//! end, as WebKit hangs it.

const zui = @import("zui");

pub const system_fonts = true;

pub const known_difference = "a line whose first letter Liberation Sans kerns with the next, as kaf with lamed in the first and last paragraphs, " ++
    "stands 0.28 pixels right of WebKit's: HarfBuzz writes the kern of a right-to-left pair into the first glyph's offset as well as its advance, " ++
    "and bidi.reorderSpans takes a stretch's room from its glyphs' x, offsets included, rather than from their pens " ++
    "(.audit/probes/edit-finish/README.md, \"A kerned first letter moves a right-to-left line\")";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    const rows = [_]struct { []const u8, f32 }{
        .{ "\u{5db}\u{5dc} \u{5d4}\u{5db}\u{5d1}\u{5d5}\u{5d3} \u{5dc}\u{5da} \u{5e2}\u{5dc} \u{5d4}\u{5e2}\u{5d1}\u{5d5}\u{5d3}\u{5d4} \u{5d4}\u{5e7}\u{5e9}\u{5d4} \u{5d5}\u{5d4}\u{5de}\u{5e1}\u{5d5}\u{5e8}\u{5d4} \u{5e9}\u{5dc}\u{5da}.", 160 },
        .{ "\u{5e9}\u{5d5}\u{5e8}\u{5d4} \u{5e8}\u{5d0}\u{5e9}\u{5d5}\u{5e0}\u{5d4} \u{5de}\u{5d9}\u{5d5}\u{5e9}\u{5e8}\u{5ea} \u{5dc}\u{5d9}\u{5de}\u{5d9}\u{5df}. \u{5e9}\u{5d5}\u{5e8}\u{5d4} \u{5e9}\u{5e0}\u{5d9}\u{5d9}\u{5d4}.", 200 },
        .{ "\u{5db}\u{5dc} \u{5d8}\u{5d5}\u{5d1} \u{5dc}\u{5da}.", 160 },
    };
    for (rows) |row| {
        const p = ui.openParagraph(.{ .width = .{ .fixed = row[1] }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{ .text_align = .start });
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write(row[0], .{});
    }
}
