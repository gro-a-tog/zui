//! Cards that lean and light up by where the pointer is across each, with
//! bars that follow the card around them.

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
        ui.close(ui.open(.{ .classes = classes(&.{ "bar", "late" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "bar", "twice" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "bar", "back" }) }));
    }
}
