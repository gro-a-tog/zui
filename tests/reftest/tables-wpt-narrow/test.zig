//! Inline blocks in the cells of a narrow table and in a float, and a table
//! out of flow before its containing block, from a sheet read at run time.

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

/// `text` in a paragraph of the classes `names`, inside an inline block there
/// where `is_inline`.
fn write(ui: *zui.Ui, comptime names: []const []const u8, text: []const u8, is_inline: bool) void {
    const paragraph = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(paragraph);
    if (!is_inline) return ui.write(text, .{});
    const block = ui.openParagraph(.{ .classes = classes(&.{"inline"}) }, .{});
    defer ui.closeParagraph(block);
    ui.write(text, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const narrow = open(ui, &.{"narrow"});
        defer ui.close(narrow);
        const table = open(ui, &.{"table"});
        defer ui.close(table);
        const row = open(ui, &.{"row"});
        defer ui.close(row);
        write(ui, &.{"cell"}, "aa bb cc", true);
        write(ui, &.{ "cell", "plain" }, "aa bb cc", false);
    }
    {
        const narrow = open(ui, &.{"narrow"});
        defer ui.close(narrow);
        write(ui, &.{"float"}, "aa bb cc dd ee ff", true);
    }
    const block = open(ui, &.{"block"});
    defer ui.close(block);
    const table = open(ui, &.{ "table", "placed" });
    defer ui.close(table);
    const row = open(ui, &.{"row"});
    defer ui.close(row);
    write(ui, &.{ "cell", "plain" }, "aa bb cc dd ee ff gg hh", false);
}
