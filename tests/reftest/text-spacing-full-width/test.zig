//! `text-transform: full-width` from a sheet read at run time: digits and
//! letters in their full-width forms, which a face of the machine draws.

const zui = @import("zui");

/// Full-width forms need a face Inter lacks, which both sides take from
/// the machine's fonts.
pub const system_fonts = true;

pub const known_difference = "WebKitGTK 2.54 draws text-transform: full-width as none, so its digits keep their own width (.audit/probes/text-spacing/README.md)";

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

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, &.{}, "Digits 2024 and AB in their own width:");
    paragraph(ui, classes(&.{"wide"}), "2024 AB");
}
