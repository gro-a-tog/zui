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

/// The classes of each row's three boxes, the box's own value replaced,
/// added to and accumulated onto, in a list a runtime loop reads, so that
/// the boxes do not unroll into the body's evaluation at compile time.
const rows = [_][3][]const zui.Tape.Class{
    .{ classes(&.{"w"}), classes(&.{ "w", "add" }), classes(&.{ "w", "acc" }) },
    .{ classes(&.{"t"}), classes(&.{ "t", "add" }), classes(&.{ "t", "acc" }) },
    .{ classes(&.{"o"}), classes(&.{ "o", "add" }), classes(&.{ "o", "acc" }) },
};

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    for (rows) |boxes| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (boxes) |names| {
            const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
            defer ui.close(cell);
            ui.close(ui.open(.{ .classes = names }));
        }
    }
}
