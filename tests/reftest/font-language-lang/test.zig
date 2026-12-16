//! Han whose language comes from the `lang` attribute of its element or of
//! an element around it, as a page gives it, with no language from the
//! program: the column says Simplified Chinese, which the first two lines
//! inherit, the next two say their own, and the last says with an empty
//! `lang` that its language is unknown, which takes the guess. It expects a
//! process's locale that asks for no forms of Han, as `en_US.UTF-8` does.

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

/// The attributes of an element whose `lang` is `tag`, a constant, as the
/// tape reads them after this returns.
fn lang(comptime tag: []const u8) []const zui.style.Attribute {
    return comptime &.{.{ .name = .named("lang"), .value = tag }};
}

/// A paragraph of `words` with the classes `names` and the attributes
/// `attributes`.
fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, attributes: []const zui.style.Attribute) void {
    const p = ui.openParagraph(.{ .classes = classes(names), .attributes = attributes }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}), .attributes = lang("zh-Hans") });
    defer ui.close(column);
    paragraph(ui, &.{}, &.{});
    paragraph(ui, &.{"upper"}, &.{});
    paragraph(ui, &.{}, lang("ja"));
    paragraph(ui, &.{}, lang("zh-Hant"));
    paragraph(ui, &.{}, lang(""));
}
