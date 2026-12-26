//! Rows of cards in ports that run right to left, each card as far as its
//! view across the port has come from the right.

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
    inline for (.{ "inline", "across", "padded", "named", "turned", "ltr" }) |kind| {
        const port = ui.open(.{ .id = .named(kind), .classes = classes(&.{ "port", kind }) });
        defer ui.close(port);
        for (0..6) |i| {
            const slot = ui.open(.{ .id = .index(i), .classes = if (i == 0) classes(&.{ "slot", "first" }) else classes(&.{"slot"}) });
            defer ui.close(slot);
            ui.close(ui.open(.{ .classes = classes(&.{"card"}) }));
        }
    }
}
