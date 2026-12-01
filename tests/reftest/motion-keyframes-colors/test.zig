//! Tiles that a keyframe animation of the background and the border color
//! holds at 0, 1, 2 and 3 seconds of 4, paused there by a negative delay,
//! and one that `forwards` holds at its end, with the colors mixed as CSS
//! mixes them, in gamma-encoded sRGB.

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
    ui.close(ui.open(.{ .classes = classes(&.{"tile"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "t1" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "t2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "t3" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "end" }) }));
}
