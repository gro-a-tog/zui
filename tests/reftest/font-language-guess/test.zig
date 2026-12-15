//! Texts with no language, whose Han takes the forms the script around it
//! says: kana Japanese, Hangul Korean, and with nothing to go on Japanese,
//! the first region of the fixed order. It expects a process's locale that
//! asks for no forms of Han, as `en_US.UTF-8` does, since that comes before
//! the script.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "NotoSansCJK-Subset.otf", .bytes = @embedFile("NotoSansCJK-Subset.otf") }};

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, words: []const u8) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "こんにちは 直骨化");
    paragraph(ui, "한直骨化");
    paragraph(ui, "直骨化 一今令");
    paragraph(ui, "直骨化、こんにちは");
}
