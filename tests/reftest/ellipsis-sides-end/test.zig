//! `text-overflow` at the end of a line, by one value and by two
//! (css-overflow-4 §4.1): of two, a line takes the one at its end, the
//! right for left to right and the left for right to left. A paragraph that
//! reads right to left still draws its ellipsis at its right, so the one
//! such row here clips.
//!
//! WebKitGTK reads no second value, so each rule of two follows a rule of
//! one value that draws the same, which WebKitGTK keeps and zui reads over.

const zui = @import("zui");

pub const system_fonts = true;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn block(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const div = ui.open(.{ .classes = class });
    defer ui.close(div);
    ui.write(words, .{});
}

const latin = "A row far too long for its block runs past it.";
const hebrew = "\u{5e9}\u{5d5}\u{5e8}\u{5d4} \u{5d0}\u{5e8}\u{5d5}\u{5db}\u{5d4} \u{5de}\u{5d3}\u{5d9} \u{5dc}\u{5e8}\u{5d5}\u{5d7}\u{5d1}\u{5e9}\u{5dc}\u{5d4} \u{5e0}\u{5d7}\u{5ea}\u{5db}\u{5ea} \u{5d1}\u{5e1}\u{5d5}\u{5e3} \u{5e9}\u{5dc}\u{5d4}";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "line", "end" }), latin);
    paragraph(ui, classes(&.{ "line", "right" }), latin);
    paragraph(ui, classes(&.{ "line", "clip-right" }), latin);
    paragraph(ui, classes(&.{ "line", "clip-left", "rtl" }), hebrew);
    block(ui, classes(&.{ "line", "block", "end", "rtl" }), hebrew);
    block(ui, classes(&.{ "line", "block", "left", "rtl" }), hebrew);
    block(ui, classes(&.{ "line", "block", "right" }), "A text far too long for its block runs past it.");
    block(ui, classes(&.{ "line", "block", "clip-right" }), "A text far too long for its block runs past it.");
}
