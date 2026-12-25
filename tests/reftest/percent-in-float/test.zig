//! Flex containers of a percent width in floats, and in a column and a row
//! that fit their content, from a sheet read at run time.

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

fn bar(ui: *zui.Ui) void {
    ui.close(open(ui, &.{"bar"}));
}

fn text(ui: *zui.Ui, words: []const u8) void {
    const paragraph = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
    defer ui.closeParagraph(paragraph);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const root = open(ui, &.{"root"});
        defer ui.close(root);
        {
            const float = open(ui, &.{ "float", "bars" });
            defer ui.close(float);
            const column = open(ui, &.{ "column", "half" });
            defer ui.close(column);
            bar(ui);
        }
        {
            const float = open(ui, &.{"float"});
            defer ui.close(float);
            const row = open(ui, &.{ "row", "whole" });
            defer ui.close(row);
            text(ui, "In a row");
        }
    }
    {
        const fit = open(ui, &.{"fit"});
        defer ui.close(fit);
        const row = open(ui, &.{ "row", "whole" });
        defer ui.close(row);
        bar(ui);
        text(ui, "after it");
    }
    {
        const fit = open(ui, &.{ "fit", "row", "filled" });
        defer ui.close(fit);
        {
            const column = open(ui, &.{ "column", "half" });
            defer ui.close(column);
            bar(ui);
        }
        bar(ui);
    }
}
