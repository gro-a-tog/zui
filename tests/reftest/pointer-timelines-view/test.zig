//! The rows of three lists, whose cards go as far as each row has come
//! through the list that scrolls it.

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
    inline for (.{ "passing", "lit", "sliding" }) |kind| {
        // The body scrolls it while it renders, which takes a container
        // that the body declares.
        const list = ui.open(.{ .id = .named(kind), .classes = classes(&.{ "list", kind }), .scroll = .vertical });
        defer ui.close(list);
        for (0..9) |i| {
            const row = ui.open(.{ .id = .index(i), .classes = classes(&.{"row"}) });
            defer ui.close(row);
            ui.close(ui.open(.{ .classes = classes(&.{"card"}) }));
        }
        ui.scrollTo(list, .{ .y = 90 });
    }
}
