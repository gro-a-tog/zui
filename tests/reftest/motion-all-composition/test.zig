//! Boxes whose keyframes, paused half way, replace, add to or accumulate
//! onto the box's own width, transform and opacity, as
//! `animation-composition` says.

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
    inline for (.{ "w", "t", "o" }) |kind| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ &.{kind}, &.{ kind, "add" }, &.{ kind, "acc" } }) |names| {
            const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
            defer ui.close(cell);
            ui.close(ui.open(.{ .classes = classes(names) }));
        }
    }
}
