//! Registered custom properties held at four times by the keyframes of a
//! paused animation, and an unregistered one that the keyframes flip half
//! way.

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
    for ([_][]const zui.Tape.Class{
        classes(&.{ "tile", "t0" }),
        classes(&.{ "tile", "t1" }),
        classes(&.{ "tile", "t2" }),
        classes(&.{ "tile", "t3" }),
        classes(&.{ "flip", "f0" }),
        classes(&.{ "flip", "f1" }),
    }) |names| {
        ui.close(ui.open(.{ .classes = names }));
    }
}
