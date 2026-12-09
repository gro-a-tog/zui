//! Inline boxes with padding and a border at the start and the end of the
//! lines of paragraphs that read right to left. The bidi algorithm turns
//! each line, and each box keeps its start edge, on its right, and its end
//! edge, on its left, inside the line's content box, as WebKit draws them:
//! a box of Hebrew that opens a line, one that closes it, and one that
//! closes it and holds a Latin word, which reads at a higher level.

const zui = @import("zui");

pub const system_fonts = true;

const shalom = "\u{5e9}\u{5dc}\u{5d5}\u{5dd}";
const olam = "\u{5e2}\u{5d5}\u{5dc}\u{5dd}";
const tov = "\u{5d8}\u{5d5}\u{5d1}";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{ .text_align = .start });
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        const span = ui.open(.{ .padding = .{ .right = 6, .left = 4 }, .border = .{ .widths = .all(1), .color = .rgb(0x2563eb) }, .background = .rgb(0xfde68a) });
        ui.write(shalom ++ " " ++ olam, .{});
        ui.close(span);
        ui.write(" " ++ tov ++ ".", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{ .text_align = .start });
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write(tov ++ " ", .{});
        const span = ui.open(.{ .padding = .{ .right = 6, .left = 4 }, .border = .{ .widths = .all(1), .color = .rgb(0x2563eb) }, .background = .rgb(0xfde68a) });
        ui.write(shalom ++ " " ++ olam, .{});
        ui.close(span);
    }
    const p = ui.openParagraph(.{ .width = .{ .fixed = 200 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{ .text_align = .start });
    defer ui.closeParagraph(p);
    ui.styleDirection(.right_to_left);
    ui.write(tov ++ " ", .{});
    const span = ui.open(.{ .padding = .{ .right = 6, .left = 4 }, .border = .{ .widths = .all(1), .color = .rgb(0x2563eb) }, .background = .rgb(0xfde68a) });
    ui.write("zui " ++ shalom, .{});
    ui.close(span);
}
