//! What belongs to a line goes with it down the screen: a first letter, ruby,
//! spacing, an indent, the alignment, a hyphen, the direction of its
//! words and the room beside a float (css-writing-modes-4 §3.1 and §6).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A paragraph of the class `line` and of `names`, which holds `words`.
fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(.{"line"} ++ names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

/// `paragraph`, with a float of the class `side` before its words.
fn beside(ui: *zui.Ui, comptime mode: []const u8, comptime side: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", mode }) }, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .classes = classes(&.{ "box", side }) }));
    ui.write("words that run past a box and take the room under it", .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        paragraph(ui, &.{ "rl", "first" }, "First letter");
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "rl" }) }, .{});
            defer ui.closeParagraph(p);
            ui.write("to ", .{});
            const ruby = ui.open(.{ .classes = classes(&.{"ruby"}) });
            defer ui.close(ruby);
            ui.write("words", .{});
            const annotation = ui.openParagraph(.{ .classes = classes(&.{"annotation"}) }, .{});
            defer ui.closeParagraph(annotation);
            ui.write("a note", .{});
        }
        paragraph(ui, &.{ "rl", "letters" }, "letters");
        paragraph(ui, &.{ "rl", "words" }, "a few words");
        paragraph(ui, &.{ "rl", "indent" }, "words after an indent");
        paragraph(ui, &.{ "rl", "end" }, "at the end");
        paragraph(ui, &.{ "lr", "justify" }, "words that reach both ends of their line");
        paragraph(ui, &.{ "rl", "hyphen" }, "an extra\u{ad}ordinary word");
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    beside(ui, "rl", "left");
    beside(ui, "lr", "right");
    beside(ui, "up", "left");
    paragraph(ui, &.{ "rl", "rtl" }, "(words) from the end, 12!");
    paragraph(ui, &.{ "lr", "override" }, "words read backwards 12");
    paragraph(ui, &.{ "up", "rtl" }, "up, then down.");
}
