//! Tiles colored by feature queries that zui and WebKit decide alike, and
//! by feature queries and media queries inside each other.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const swatches = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (swatches) |name| ui.close(ui.open(.{ .classes = classes(&.{ "t", name }) }));
}
