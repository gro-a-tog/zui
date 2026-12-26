//! Blocks among the runs of a paragraph in columns, which break where any
//! other block does while the lines around them go on after them (css-break-3
//! §3).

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
    {
        const p = open(ui, classes(&.{"columns"}));
        defer ui.closeParagraph(p);
        const link = ui.open(.{ .classes = classes(&.{"link"}) });
        ui.write("A link ", .{});
        text(ui, classes(&.{"block"}), "with a block of words that go on from one column to the next one");
        ui.close(link);
        ui.write("and what comes after it", .{});
    }
    {
        const p = open(ui, classes(&.{ "columns", "short" }));
        defer ui.closeParagraph(p);
        ui.write("Two lines of words here", .{});
        box(ui, classes(&.{"whole"}));
        ui.write("and", .{});
        box(ui, classes(&.{"last"}));
        ui.write("the end", .{});
    }
    const p = open(ui, classes(&.{"columns"}));
    defer ui.closeParagraph(p);
    box(ui, classes(&.{"float"}));
    ui.write("Beside", .{});
    text(ui, classes(&.{"beside"}), "the float in each column");
    ui.write("it goes on", .{});
    box(ui, classes(&.{"bar"}));
    ui.write("Below", .{});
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
