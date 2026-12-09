//! Animations that compose onto those before them in their list, and onto
//! a box's own rotate and scale, paused half way.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The classes of the bars and of the squares of the row, in lists a
/// runtime loop reads, so that the boxes do not unroll into the body's
/// evaluation at compile time.
const bars = [_][]const zui.Tape.Class{ classes(&.{"a"}), classes(&.{"b"}) };
const squares = [_][]const zui.Tape.Class{ classes(&.{"c"}), classes(&.{"d"}), classes(&.{"e"}) };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    for (bars) |names| ui.close(ui.open(.{ .classes = names }));
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    for (squares) |names| ui.close(ui.open(.{ .classes = names }));
}
