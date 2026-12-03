//! An underline that skips the ink of descenders, beside one that crosses
//! it, and the gaps a thick, a double and a dotted underline leave.

const zui = @import("zui");

pub const known_difference = "zui finds where a glyph's ink crosses an underline from the coverage of its bitmap, where WebKit intersects its outline: the tail of the Q ends a hair inside the line's first row, which WebKit cuts and zui does not, and a few gaps end a fraction of a pixel apart, as .audit/probes/text-decoration/README.md says.";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(12), .gap = 12 });
    defer ui.close(column);
    line(ui, .underline, .{ .size = 20 }, "Skipping ink: gjpqy, Quay");
    line(ui, .{ .line = .{ .underline = true }, .skip_ink = .none }, .{ .size = 20 }, "Crossing ink: gjpqy, Quay");
    line(ui, .{ .line = .{ .underline = true }, .thickness = .{ .length = 3 } }, .{ .size = 24, .color = .rgb(0x1d4ed8) }, "Thick, skipping: gyp");
    line(ui, .{ .line = .{ .underline = true }, .style = .double }, .{ .size = 20 }, "Double, skipping: jog");
    line(ui, .{ .line = .{ .underline = true }, .style = .dotted, .thickness = .{ .length = 2 } }, .{ .size = 20 }, "Dotted, skipping: pygmy");
}

fn line(ui: *zui.Ui, decoration: zui.style.TextDecoration, look: zui.style.Inherited, bytes: []const u8) void {
    const box = ui.open(.{});
    defer ui.close(box);
    ui.styleText(look);
    ui.decorateText(decoration);
    ui.write(bytes, .{});
}
