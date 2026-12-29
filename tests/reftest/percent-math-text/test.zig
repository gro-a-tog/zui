//! The indent of paragraphs, and the spacing and the underlines of texts of two
//! font sizes, that a math function of a length and a percentage gives
//! (css-text-4 §8.2, css-text-decor-4 §2.4 and §2.8), in a page on each side
//! of where the indent turns.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "first", "each", "hanging" }, 0..) |name, index| {
        paragraph(ui, index, &.{comptime .fromName(name)}, "The indent moves this line in.\nAnother line comes after it.");
    }
    inline for (.{ "letters", "words", "lined" }, 0..) |name, index| {
        inline for (.{ "small", "large" }, 0..) |size, side| {
            paragraph(ui, 3 + 2 * index + side, &.{ comptime .fromName(name), comptime .fromName(size) }, "ab cd ef");
        }
    }
}

fn paragraph(ui: *zui.Ui, index: usize, classes: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .id = .index(index), .classes = classes }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}
