//! Blocks inside the inline boxes of a paragraph, which break the lines around
//! them (CSS 2.2 §9.2.1.1): between words, in a row, alone in a link, in a
//! paragraph that shrinks to fit, and in one that reads right to left.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    for ([_]bool{ false, true }) |is_second| {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        if (is_second) second(ui) else first(ui);
    }
}

fn first(ui: *zui.Ui) void {
    {
        const p = open(ui, classes(&.{ "paragraph", "indented" }));
        defer ui.closeParagraph(p);
        ui.write("Some words and a ", .{});
        const link = ui.open(.{ .classes = classes(&.{"link"}) });
        ui.write("link around", .{});
        text(ui, classes(&.{"block"}), "a block that wraps in the paragraph");
        ui.write("and more", .{});
        ui.close(link);
        ui.write(" words after it.", .{});
    }
    {
        const p = open(ui, classes(&.{ "paragraph", "centered" }));
        defer ui.closeParagraph(p);
        ui.write("Two in a row", .{});
        text(ui, classes(&.{ "block", "apart" }), "One");
        text(ui, classes(&.{ "block", "apart", "narrow" }), "Two");
        ui.write("and a line", .{});
    }
}

fn second(ui: *zui.Ui) void {
    {
        const p = open(ui, classes(&.{"paragraph"}));
        defer ui.closeParagraph(p);
        const link = ui.open(.{ .classes = classes(&.{ "link", "plain" }) });
        defer ui.close(link);
        text(ui, classes(&.{ "block", "deep" }), "Alone in it");
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        const p = open(ui, classes(&.{ "paragraph", "fitting" }));
        defer ui.closeParagraph(p);
        ui.write("A note", .{});
        text(ui, classes(&.{"block"}), "with a wider block");
        text(ui, classes(&.{"block"}), "and one more");
    }
    const p = open(ui, classes(&.{ "paragraph", "reversed" }));
    defer ui.closeParagraph(p);
    ui.write("Right to left", .{});
    text(ui, classes(&.{ "block", "narrow" }), "a block");
    ui.write("and after", .{});
}

fn open(ui: *zui.Ui, names: []const zui.Tape.Class) zui.Tape.Node {
    return ui.openParagraph(.{ .classes = names }, .{});
}

fn text(ui: *zui.Ui, names: []const zui.Tape.Class, words: []const u8) void {
    const p = open(ui, names);
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}
