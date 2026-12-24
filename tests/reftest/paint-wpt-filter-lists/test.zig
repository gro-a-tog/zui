//! Animations between lists of filters, paused half way: each function moves
//! on its own, in the order the lists are written (filter-effects-1
//! §interpolation-of-filters).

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
    inline for (.{ "sepia", "order", "shadow", "longer", "twice", "jumps" }) |name| {
        const frame = ui.open(.{ .classes = classes(&.{"frame"}) });
        defer ui.close(frame);
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
