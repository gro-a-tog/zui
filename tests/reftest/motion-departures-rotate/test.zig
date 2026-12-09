//! Boxes half way along motion paths, turned by keyframes of
//! `offset-rotate` that run paused.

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
    inline for (.{ "turn", "back", "follow" }) |name| {
        const track = ui.open(.{ .classes = classes(&.{"track"}) });
        defer ui.close(track);
        ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    }
}
