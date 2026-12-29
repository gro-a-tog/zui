//! Scroll containers whose content starts at each of their edges, as they show
//! it at first.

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
    inline for (.{ "rtl", "row-reverse", "column-reverse", "wrap-reverse", "both", "centered", "ended", "block", "grid", "tracks", "vertical", "cancelled" }, 0..) |name, i| {
        const port = ui.open(.{ .id = .index(i), .classes = classes(&.{ "port", name }) });
        defer ui.close(port);
        inline for (.{ "a", "b", "c", "d" }) |item| ui.close(ui.open(.{ .classes = classes(&.{ "item", item }) }));
    }
}
