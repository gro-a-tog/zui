//! Boxes that zui once placed, sized or painted otherwise than every
//! browser: under a pulled block, in tables, down a flex column, past the height
//! of a row, between the insets of a box out of flow and out of a clip in a faded
//! box.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Opens an element of class `name`.
fn open(ui: *zui.Ui, comptime name: []const u8) zui.Ui.Node {
    return ui.open(.{ .classes = classes(&.{name}) });
}

fn empty(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(open(ui, name));
}

fn row(ui: *zui.Ui, comptime cells: []const []const u8) void {
    const element = open(ui, "row");
    defer ui.close(element);
    inline for (cells) |name| empty(ui, name);
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, "page");
    defer ui.close(page);
    {
        const stack = open(ui, "stack");
        defer ui.close(stack);
        const clips = open(ui, "clips");
        const line = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        empty(ui, "inner");
        ui.closeParagraph(line);
        ui.close(clips);
        empty(ui, "pulled");
    }
    empty(ui, "table");
    {
        const held = open(ui, "held");
        defer ui.close(held);
        const line = open(ui, "row");
        defer ui.close(line);
        const cell = open(ui, "cell");
        defer ui.close(cell);
        empty(ui, "twice");
    }
    {
        const column = open(ui, "column");
        defer ui.close(column);
        const item = open(ui, "item");
        defer ui.close(item);
        empty(ui, "high");
    }
    {
        const stack = open(ui, "stack");
        defer ui.close(stack);
        const spills = open(ui, "spills");
        empty(ui, "tall");
        ui.close(spills);
        empty(ui, "after");
    }
    {
        const joints = open(ui, "joints");
        defer ui.close(joints);
        row(ui, &.{ "first", "second" });
        row(ui, &.{ "second", "first" });
    }
    {
        const around = open(ui, "around");
        defer ui.close(around);
        empty(ui, "apart");
        empty(ui, "within");
    }
    const around = open(ui, "around");
    defer ui.close(around);
    const cut = open(ui, "cut");
    defer ui.close(cut);
    const faded = open(ui, "faded");
    defer ui.close(faded);
    empty(ui, "escaped");
}
