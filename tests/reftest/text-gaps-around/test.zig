//! The wrapping of a paragraph acts on every line, whatever room each line
//! has beside a float or under a `text-indent`. Beside a float, a word too
//! long for the room there breaks within it under `overflow-wrap:
//! anywhere`, and each row of a paragraph that does not wrap ends in an
//! ellipsis at the edge of its own room. Under an indent, `hyphens`,
//! `text-align: justify` and `text-align-last` act as on any paragraph,
//! and a clamped block keeps two lines and ends the second in an ellipsis.
//! `text-wrap: balance` balances the lines of an indented paragraph, the
//! indent kept, and WebKitGTK leaves the lines beside a float as they are.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime box: []const zui.Tape.Class, comptime own: []const zui.Tape.Class, has_float: bool, words: []const []const u8) void {
    const outer = ui.open(.{ .classes = box });
    defer ui.close(outer);
    if (has_float) ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
    const p = ui.openParagraph(.{ .classes = own }, .{});
    defer ui.closeParagraph(p);
    for (words) |run| ui.write(run, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    paragraph(ui, classes(&.{"box"}), classes(&.{"anywhere"}), true, &.{"Beside it Pneumonoultramicroscopic breaks."});
    paragraph(ui, classes(&.{"box"}), classes(&.{ "indent", "hyphens" }), false, &.{"An indented para\u{ad}graph justi\u{ad}fies its lines with hy\u{ad}phens and ends right."});
    paragraph(ui, classes(&.{"box"}), classes(&.{"ellipsis"}), true, &.{ "A row beside the float far too long\n", "and the row under it, too long too" });
    paragraph(ui, classes(&.{ "box", "clamp" }), classes(&.{ "indent", "anywhere" }), false, &.{"Indented Incomprehensibilities, clamped to two lines of the five it has, ending in an ellipsis."});
    paragraph(ui, classes(&.{"box"}), classes(&.{ "indent", "balance" }), false, &.{"An indented paragraph balanced over its lines."});
    paragraph(ui, classes(&.{"box"}), classes(&.{"balance"}), true, &.{"A paragraph beside a float balanced over its lines too."});
}
