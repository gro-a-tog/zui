//! A unitless line height through nested font sizes: each paragraph's
//! lines are the number times its own font size, from a sheet read at run
//! time, beside a percentage that computes to one length for the elements
//! inside.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "large", "Large words wrap at twenty pixels, and each of their lines is thirty high.");
    paragraph(ui, "small", "Small words at ten pixels take lines fifteen high, so more of them fit in the same height of the page.");
    {
        const nested = ui.open(.{ .classes = classes(&.{"nested"}) });
        defer ui.close(nested);
        paragraph(ui, "tight", "A block that sets its own number hands it to the paragraph inside.");
    }
    {
        const percent = ui.open(.{ .classes = classes(&.{"percent"}) });
        defer ui.close(percent);
        paragraph(ui, "wide", "A percentage is twenty pixels for every size inside.");
    }
}
