//! Boxes against a row of a list that has scrolled, one that follows it and one
//! that no longer fits above it, from a sheet read at run time.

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

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const list = ui.open(.{ .classes = classes(&.{"list"}), .scroll = .vertical });
        defer ui.close(list);
        leaf(ui, &.{"row"});
        leaf(ui, &.{"row"});
        leaf(ui, &.{ "row", "anchor" });
        leaf(ui, &.{"row"});
        leaf(ui, &.{"row"});
        leaf(ui, &.{"row"});
        leaf(ui, &.{"row"});
        ui.scrollTo(list, .{ .y = 90 });
    }
    leaf(ui, &.{"beside"});
    leaf(ui, &.{"line"});
    leaf(ui, &.{"over"});
}
