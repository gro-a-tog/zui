//! Hebrew that starts with kaf and lamed, a pair that Liberation Sans kerns
//! by moving kaf off its pen. Each line turns within the room of its pens,
//! and kaf keeps its offset, as WebKit draws it: a text on its own, a
//! paragraph, and a paragraph where the pair follows the start edge of an
//! inline box with padding, which moves its pen.

const zui = @import("zui");

pub const system_fonts = true;

const kaf_lamed = "\u{5db}\u{5dc} \u{5d8}\u{5d5}\u{5d1}";
const to_you = " \u{5dc}\u{5da}.";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    {
        const box = ui.open(.{ .padding = .all(8), .background = .rgb(0xf1f5f9) });
        defer ui.close(box);
        ui.styleDirection(.right_to_left);
        ui.write(kaf_lamed ++ to_you, .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 160 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{ .text_align = .start });
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write(kaf_lamed ++ to_you, .{});
    }
    const p = ui.openParagraph(.{ .width = .{ .fixed = 160 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{ .text_align = .start });
    defer ui.closeParagraph(p);
    ui.styleDirection(.right_to_left);
    ui.write("\u{5dc}\u{5da} ", .{});
    const span = ui.open(.{ .padding = .{ .right = 6 }, .background = .rgb(0xfde68a) });
    ui.write(kaf_lamed, .{});
    ui.close(span);
    ui.write(".", .{});
}
