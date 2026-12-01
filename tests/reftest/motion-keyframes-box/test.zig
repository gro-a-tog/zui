//! Boxes that a keyframe animation of the padding, the border width and
//! the radius holds at 0, 0.5, 1 and 1.5 seconds of 2, around a fixed
//! square, tiles with nothing inside them whose opacity an animation holds
//! at the same times, and rows of squares whose gap one holds.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const boxes = [_][]const zui.Tape.Class{ classes(&.{"box"}), classes(&.{ "box", "q1" }), classes(&.{ "box", "q2" }), classes(&.{ "box", "q3" }) };
const tiles = [_][]const zui.Tape.Class{ classes(&.{"tile"}), classes(&.{ "tile", "q1" }), classes(&.{ "tile", "q2" }), classes(&.{ "tile", "q3" }) };
const rows = [_][]const zui.Tape.Class{ classes(&.{"dots"}), classes(&.{ "dots", "q1" }), classes(&.{ "dots", "q2" }), classes(&.{ "dots", "q3" }) };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (boxes) |names| {
            const box = ui.open(.{ .classes = names });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
        }
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (tiles) |names| ui.close(ui.open(.{ .classes = names }));
    }
    for (rows) |names| {
        const dots = ui.open(.{ .classes = names });
        defer ui.close(dots);
        for (0..3) |_| ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
    }
}
