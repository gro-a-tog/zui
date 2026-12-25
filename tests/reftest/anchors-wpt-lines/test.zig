//! Boxes against words of a paragraph, on one line and over two, from a sheet
//! read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn open(ui: *zui.Ui, comptime names: []const []const u8) zui.Ui.Node {
    return ui.open(.{ .classes = classes(names) });
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(open(ui, names));
}

fn word(ui: *zui.Ui, comptime names: []const []const u8, comptime words: []const u8) void {
    const node = open(ui, names);
    defer ui.close(node);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const paragraph = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("A comment stands against ", .{});
        word(ui, &.{"word"}, "one");
        ui.write(" word, or against ", .{});
        word(ui, &.{"phrase"}, "a phrase that goes over the end of its line");
        ui.write(", or none.", .{});
    }
    leaf(ui, &.{"note"});
    leaf(ui, &.{"frame"});
    leaf(ui, &.{"under"});
}
