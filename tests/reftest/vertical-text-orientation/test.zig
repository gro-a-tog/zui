//! Ideographs stand upright and Latin letters lie on their side in a line that runs
//! down, unless `text-orientation` has all of them stand or all of them lie, and
//! every glyph of a `sideways` mode turns with its line (css-writing-modes-4 §3.2
//! and §5.1). A span of another orientation keeps the baseline of its paragraph
//! (css-inline-3 §4.2.1). WebKitGTK stands letters over each other and moves brackets half their
//! height down, so its page has each upright glyph in a horizontal box of its own.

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

/// A paragraph of the class `line` and of `class`, which holds `words`.
fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", class }) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

/// Words of a paragraph, and the classes of the span they stand in, if any.
const Run = struct { []const u8, []const []const u8 };

/// A paragraph of the class `line` and of `class`, which holds `runs`, each in a
/// span of its classes where it has some.
fn mixedParagraph(ui: *zui.Ui, comptime class: []const u8, comptime runs: []const Run) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", class }) }, .{});
    defer ui.closeParagraph(p);
    inline for (runs) |run| {
        if (run[1].len == 0) {
            ui.write(run[0], .{});
        } else {
            const span = ui.open(.{ .display = .@"inline", .classes = classes(run[1]) });
            defer ui.close(span);
            ui.write(run[0], .{});
        }
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    paragraph(ui, "rl", "日本語abc、「縦書」。xー");
    paragraph(ui, "upright", "日ABC本");
    paragraph(ui, "sideways", "日本語のabcと文字");
    paragraph(ui, "lr", "日本語abc、「縦書」。xー");
    paragraph(ui, "sideways-rl", "日本 sideways");
    paragraph(ui, "sideways-lr", "日本 sideways");
    const lying: []const Run = &.{ .{ "ab", &.{} }, .{ "日本語cd", &.{"lying"} }, .{ "ef", &.{} }, .{ "日本gh", &.{ "lying", "small" } }, .{ "ij", &.{} } };
    mixedParagraph(ui, "rl", lying);
    mixedParagraph(ui, "rl", &.{ .{ "ab", &.{} }, .{ "日本語cd", &.{ "lying", "raised" } }, .{ "ef", &.{} } });
    mixedParagraph(ui, "sideways", &.{ .{ "日本", &.{} }, .{ "abcd", &.{"standing"} }, .{ "文字", &.{} } });
    mixedParagraph(ui, "lr", lying);
}
