//! Decorations in paragraphs: a span's underline goes on across a span
//! inside it, in the outer span's color, under the line the inner one adds,
//! a paragraph's underline follows each of its lines, and a link is a span
//! underlined in its own color.

const zui = @import("zui");

pub const known_difference = "zui finds where a glyph's ink crosses an underline from the coverage of its bitmap, where WebKit intersects its outline, so the gap after the slanted descender of one y ends a fraction of a pixel later and drops the last pixel of the line, as .audit/probes/text-decoration/README.md says.";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("Plain text, then ", .{});
        {
            const span = ui.open(.{});
            defer ui.close(span);
            ui.styleText(.{ .color = .rgb(0x1d4ed8) });
            ui.decorateText(.underline);
            ui.write("an underlined span with ", .{});
            {
                const inner = ui.open(.{});
                defer ui.close(inner);
                ui.styleText(.{ .color = .rgb(0xdc2626) });
                ui.decorateText(.line_through);
                ui.write("a struck red span", .{});
            }
            ui.write(" inside it", .{});
        }
        ui.write(", and plain again.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 220 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .color = .rgb(0x14532d) });
        ui.decorateText(.underline);
        ui.write("A whole paragraph underlined, its lines wrapped at a width, each line its own.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("A link: ", .{});
        {
            const link = ui.open(.{});
            defer ui.close(link);
            ui.styleText(.{ .color = .rgb(0x1d4ed8) });
            ui.decorateText(.underline);
            ui.write("read the guide", .{});
        }
        ui.write(" before you write.", .{});
    }
}
