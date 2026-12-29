//! Scroll containers whose content starts at each of their edges, scrolled to
//! the end that is farthest from there.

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
    // Each with the way to its far end.
    inline for (.{
        .{ "rtl", -1, 1 },
        .{ "row-reverse", -1, 1 },
        .{ "column-reverse", 1, -1 },
        .{ "wrap-reverse", 1, -1 },
        .{ "both", -1, -1 },
        .{ "centered", 1, 1 },
        .{ "ended", 1, -1 },
        .{ "block", 1, -1 },
        .{ "grid", -1, 1 },
        .{ "tracks", 1, 1 },
        .{ "vertical", 1, 1 },
        .{ "cancelled", 1, 1 },
    }, 0..) |case, i| {
        const port = ui.open(.{ .id = .index(i), .classes = classes(&.{ "port", case[0] }) });
        defer ui.close(port);
        inline for (.{ "a", "b", "c", "d" }) |item| ui.close(ui.open(.{ .classes = classes(&.{ "item", item }) }));
        // An offset past an end stops there.
        ui.scrollTo(port, .{ .x = 1000 * case[1], .y = 1000 * case[2] });
    }
}
