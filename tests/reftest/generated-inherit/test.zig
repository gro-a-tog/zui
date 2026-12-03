//! A generated box takes the color and the size of its element's text,
//! and a rule of its own goes over the color, in a sheet read at run time.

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
    for ([_][]const zui.Tape.Class{ classes(&.{"note"}), classes(&.{ "note", "blue" }) }) |names| {
        const note = ui.open(.{ .classes = names });
        defer ui.close(note);
        ui.write("Careful", .{});
    }
}
