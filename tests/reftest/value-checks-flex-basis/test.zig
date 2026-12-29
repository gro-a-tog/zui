//! Items whose `flex` names no basis, in columns of a definite height, of a
//! least height and of none, and in rows as wide as they are
//! (css-flexbox-1 §7.2).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A container and its items, each the name of its class and that of the box
/// in it.
fn container(ui: *zui.Ui, comptime names: []const []const u8, comptime items: []const [2][]const u8) void {
    const outer = ui.open(.{ .classes = classes(names) });
    defer ui.close(outer);
    inline for (items) |item| {
        const around = ui.open(.{ .classes = classes(item[0..1]) });
        defer ui.close(around);
        ui.close(ui.open(.{ .classes = classes(item[1..2]) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const shares: []const [2][]const u8 = &.{ .{ "one", "low" }, .{ "two", "high" } };
    container(ui, &.{"column"}, shares ++ [_][2][]const u8{ .{ "hidden", "low" }, .{ "still", "low" } });
    container(ui, &.{ "column", "tall" }, shares);
    container(ui, &.{ "column", "least" }, shares);
    container(ui, &.{"row"}, shares);
    container(ui, &.{"row"}, &.{ .{ "still", "low" }, .{ "hidden", "high" } });
}
