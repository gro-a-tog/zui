//! Blocks inside the inline boxes of a paragraph beside floats, where their
//! lines and the formatting contexts in them go around the floats (CSS 2.2
//! §9.5), and their margins, which collapse with those of the paragraph
//! (§8.3.1).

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
        if (is_second) margins(ui) else floats(ui);
    }
}

fn floats(ui: *zui.Ui) void {
    {
        const p = open(ui, classes(&.{ "paragraph", "apart" }));
        defer ui.closeParagraph(p);
        box(ui, classes(&.{"float"}));
        const link = ui.open(.{ .classes = classes(&.{"link"}) });
        ui.write("A link", .{});
        text(ui, classes(&.{"block"}), "with a block of words that go around the float and then below it");
        ui.close(link);
        ui.write("and more", .{});
    }
    {
        const p = open(ui, classes(&.{ "paragraph", "apart" }));
        defer ui.closeParagraph(p);
        box(ui, classes(&.{"float"}));
        box(ui, classes(&.{ "float", "after" }));
        text(ui, classes(&.{"context"}), "Beside both");
        text(ui, classes(&.{ "context", "wide" }), "Under the left one");
    }
    const p = open(ui, classes(&.{"paragraph"}));
    defer ui.closeParagraph(p);
    box(ui, classes(&.{"float"}));
    ui.write("Beside", .{});
    text(ui, classes(&.{ "block", "clearing" }), "Under");
}

fn margins(ui: *zui.Ui) void {
    box(ui, classes(&.{"line"}));
    {
        const p = open(ui, classes(&.{"paragraph"}));
        defer ui.closeParagraph(p);
        const link = ui.open(.{ .classes = classes(&.{"link"}) });
        defer ui.close(link);
        text(ui, classes(&.{ "block", "spaced" }), "First");
        ui.write("between", .{});
        text(ui, classes(&.{ "block", "spaced" }), "Last");
    }
    box(ui, classes(&.{"line"}));
    {
        const p = open(ui, classes(&.{ "paragraph", "held" }));
        defer ui.closeParagraph(p);
        text(ui, classes(&.{ "block", "spaced" }), "Held inside");
    }
    box(ui, classes(&.{"line"}));
    {
        const p = open(ui, classes(&.{"paragraph"}));
        defer ui.closeParagraph(p);
        box(ui, classes(&.{"empty"}));
        box(ui, classes(&.{"empty"}));
    }
    box(ui, classes(&.{"line"}));
    {
        const p = open(ui, classes(&.{"paragraph"}));
        defer ui.closeParagraph(p);
        box(ui, classes(&.{"empty"}));
        text(ui, classes(&.{ "block", "spaced" }), "After an empty one");
        box(ui, classes(&.{"empty"}));
    }
    box(ui, classes(&.{"line"}));
}

fn open(ui: *zui.Ui, names: []const zui.Tape.Class) zui.Tape.Node {
    return ui.openParagraph(.{ .classes = names }, .{});
}

fn text(ui: *zui.Ui, names: []const zui.Tape.Class, words: []const u8) void {
    const p = open(ui, names);
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn box(ui: *zui.Ui, list: []const zui.Tape.Class) void {
    ui.close(ui.open(.{ .classes = list }));
}
