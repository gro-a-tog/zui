//! `box-decoration-break: clone` gives each line of an inline box both its edges,
//! which its lines leave room for, and `slice` leaves them at the ends of the box
//! (css-break-3 §5.4).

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

/// A paragraph of `class` that holds `texts`, the second in an inline box of
/// `box`.
fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, comptime box: []const zui.Tape.Class, texts: [3][]const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    if (texts[0].len != 0) ui.write(texts[0], .{});
    {
        const span = ui.open(.{ .classes = box, .display = .@"inline" });
        defer ui.close(span);
        ui.write(texts[1], .{});
    }
    if (texts[2].len != 0) ui.write(texts[2], .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const cloned = comptime classes(&.{ "box", "clone" });
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        paragraph(ui, classes(&.{"text"}), cloned, .{ "Each line of a ", "cloned box repeats the edges of the box", " it breaks." });
        paragraph(ui, classes(&.{"text"}), classes(&.{"box"}), .{ "Only the ends of a ", "sliced box have the edges of the box", " itself." });
    }
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "text", "end" }), cloned, .{ "To the right ", "both lines end in an edge", "" });
    paragraph(ui, classes(&.{ "text", "hyphen" }), cloned, .{ "", "A hyphen\u{ad}ated word", "" });
}
