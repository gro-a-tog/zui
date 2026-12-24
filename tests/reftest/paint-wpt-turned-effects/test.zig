//! Effects of elements that a transform moves, and of elements inside one:
//! each turns with its element.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const kinds = .{ "cut", "soft", "dark", "faded", "mixed", "cast" };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (kinds) |kind| ui.close(ui.open(.{ .classes = classes(&.{ "tile", "turned", kind }) }));
    }
    const row = ui.open(.{ .classes = classes(&.{ "row", "half" }) });
    defer ui.close(row);
    inline for (kinds) |kind| ui.close(ui.open(.{ .classes = classes(&.{ "tile", kind }) }));
}
