//! A blended element inside a stacking context of each kind, which it mixes
//! with alone, and inside an element that makes none.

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
    inline for (.{ &.{"card"}, &.{ "card", "level" }, &.{ "card", "faded" }, &.{ "card", "apart" }, &.{ "card", "joined" }, &.{ "card", "apart", "open" } }) |names| {
        const card = ui.open(.{ .classes = classes(names) });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = classes(&.{"blob"}) }));
    }
}
