//! The pointer rests on the first of three cards, whose hover rule grows
//! its padding, and rules on its hover reach the bars inside it and the
//! card after it.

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
    for (0..3) |_| {
        const card = ui.open(.{ .classes = classes(&.{"card"}) });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
    }
}
