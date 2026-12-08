//! A link that the pointer is over, whose hover rule turns its text and
//! its underline red, and one beside it with an underline of its own
//! color.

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
    line(ui, classes(&.{"link"}), "A link under the pointer");
    line(ui, classes(&.{"marked"}), "A link with an amber line");
}

fn line(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const box = ui.open(.{ .classes = names });
    defer ui.close(box);
    ui.write(bytes, .{});
}
