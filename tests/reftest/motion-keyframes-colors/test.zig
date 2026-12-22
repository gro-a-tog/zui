//! Background and border colors held by a keyframe animation at four times
//! and at its end by `forwards`, mixed as CSS mixes them, in gamma-encoded
//! sRGB.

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
