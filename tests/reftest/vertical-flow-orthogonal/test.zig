//! A block of one writing mode inside a block of another: it is as large as its
//! content across the flow around it, or fills it where both run along one axis,
//! and stands between its neighbors there (css-writing-modes-4 §7.3).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ .{ "htb", "vrl" }, .{ "htb", "vlr" }, .{ "vrl", "htb" }, .{ "vlr", "htb" }, .{ "slr", "htb" }, .{ "vrl", "vlr" }, .{ "vlr", "vrl" }, .{ "slr", "vrl" } }) |modes| {
        const box = ui.open(.{ .classes = classes(&.{ "box", modes[0] }) });
        defer ui.close(box);
        leaf(ui, &.{"before"});
        {
            const inner = ui.open(.{ .classes = classes(&.{ "inner", modes[1] }) });
            defer ui.close(inner);
            leaf(ui, &.{"line"});
            leaf(ui, &.{ "line", "half" });
            leaf(ui, &.{"line"});
        }
        leaf(ui, &.{"after"});
    }
}
