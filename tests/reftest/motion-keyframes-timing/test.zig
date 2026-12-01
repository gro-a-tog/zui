//! Bars that a keyframe animation of their width holds at six times of ten
//! seconds, across keyframes at 0%, 40%, 60% and 100% whose first eases by
//! `steps(4, end)` and the rest by the animation's `linear`.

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
    inline for (.{ "a", "b", "c", "d", "e", "f" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
}
