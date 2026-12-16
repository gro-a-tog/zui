//! The forms of Han of five regions from one face that holds them all:
//! each line gives its text a language, as a program does with
//! `Ui.styleText`, and the shaper picks that language's `locl` forms.
//! Beside them, `font-language-override` from the sheet, and an override
//! that the program gives over a language.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "NotoSansCJK-Subset.otf", .bytes = @embedFile("NotoSansCJK-Subset.otf") }};

const words = "直骨化一今令";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A paragraph of `words` whose text has the variant `variant`, or that
/// of the element around it when null.
fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, comptime variant: ?zui.text.Variant) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    if (variant) |asked| ui.styleText(.{ .spacing = comptime &.{ .variant = asked } });
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, &.{}, .{ .language = .of("ja") });
    paragraph(ui, &.{}, .{ .language = .of("ko") });
    paragraph(ui, &.{}, .{ .language = .of("zh-Hans") });
    paragraph(ui, &.{}, .{ .language = .of("zh-Hant") });
    paragraph(ui, &.{}, .{ .language = .of("zh-HK") });
    paragraph(ui, &.{"override"}, null);
    paragraph(ui, &.{}, .{ .language = .of("ja"), .language_override = zui.text.LanguageSystem.of("ZHH").? });
}
