//! The flow-relative margins, padding, borders, corners and sizes of
//! css-logical-1 from a sheet read at run time, each in a box that reads
//! left to right and in one that reads right to left: an inline start is
//! the left in the first and the right in the second. The last box has two
//! physical corners, which no class mapped before.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn boxes(ui: *zui.Ui, comptime kind: []const u8) void {
    inline for (.{ &.{ "box", kind }, &.{ "box", kind, "rtl" } }) |names| {
        const box = ui.open(.{ .classes = classes(names) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"inner"}) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ .{ "margins", "padding" }, .{ "borders", "pair" } }) |kinds| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        boxes(ui, kinds[0]);
        boxes(ui, kinds[1]);
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ &.{"radii"}, &.{ "radii", "rtl" }, &.{"sizes"}, &.{ "sizes", "rtl" }, &.{"physical"} }) |names| {
        ui.close(ui.open(.{ .classes = classes(names) }));
    }
}
