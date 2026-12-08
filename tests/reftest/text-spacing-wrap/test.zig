//! Letter and word spacing on paragraphs that wrap, and on a plain text,
//! from a sheet read at run time: each paragraph breaks where its spaced
//! text reaches its width.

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
    {
        const heading = ui.open(.{ .classes = classes(&.{"heading"}) });
        defer ui.close(heading);
        ui.write("Spaced heading", .{});
    }
    paragraph(ui, "letters", "Letters spaced apart take more room, so these words wrap sooner than they would.");
    paragraph(ui, "words", "Words spaced apart wrap sooner too, though the letters in each stay as close as ever.");
    paragraph(ui, "both", "Letters drawn closer and words set wider apart, in ems of the paragraph's own size.");
}
