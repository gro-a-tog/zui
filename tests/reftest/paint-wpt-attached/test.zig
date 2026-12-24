//! Backgrounds fixed to the window, which run on from one box to the next,
//! and backgrounds placed in all that a box holds.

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
    inline for (.{ "short", "mid", "tall" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bubble", name }) }));
    ui.close(ui.open(.{ .classes = classes(&.{"dots"}) }));
    inline for (.{ "plain", "under", "color" }) |name| {
        const list = ui.open(.{ .classes = classes(&.{ "list", name }) });
        defer ui.close(list);
        ui.close(ui.open(.{ .classes = classes(&.{"rows"}) }));
    }
}
