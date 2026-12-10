//! A line that ends at a soft hyphen shows a hyphen, which takes room at
//! the line's end (css-text-3 §5.4), in paragraphs whose font the `font`
//! shorthand sets, from a sheet read at run time. Beside the float, "phen"
//! fits and "phen" with its hyphen does not, so the line has no room for
//! its content and moves below the float (CSS 2.2 §9.5), where it is cut
//! again. The first float ends above the second line, which stays where
//! it is.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime float: []const zui.Tape.Class) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"outer"}) }, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .classes = float }));
    ui.write("hy\u{ad}phen\u{ad}ate!", .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    paragraph(ui, classes(&.{ "float", "short" }));
    paragraph(ui, classes(&.{ "float", "middle" }));
    paragraph(ui, classes(&.{ "float", "tall" }));
}
