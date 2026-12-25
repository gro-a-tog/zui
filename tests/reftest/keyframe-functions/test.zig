//! Boxes held on the way between lists of transform functions, by paused
//! keyframes and by transitions that a click starts.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Whether a click turned the page on, as its `onclick` toggles its class.
var is_on = false;

fn row(ui: *zui.Ui, comptime names: []const []const []const u8) void {
    const line = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(line);
    inline for (names) |box| {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(box) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    row(ui, &.{ &.{ "box", "orbit" }, &.{ "box", "flip" }, &.{ "box", "lean" }, &.{ "box", "place" } });
    row(ui, &.{ &.{ "box", "pop" }, &.{ "box", "shorter" } });
    row(ui, &.{ &.{ "box", "turn", "t1" }, &.{ "box", "turn", "t2" }, &.{ "box", "turn", "t3" }, &.{ "box", "turn", "t4" } });
}
