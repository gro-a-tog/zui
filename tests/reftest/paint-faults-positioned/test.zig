//! An absolute and a fixed element that draw their own underlines, and a
//! decorated element whose text in flow takes its underline while a box
//! out of flow inside it takes none.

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
    {
        const decorated = ui.open(.{ .classes = classes(&.{"decorated"}) });
        defer ui.close(decorated);
        ui.write("In flow, underlined", .{});
        line(ui, classes(&.{"out"}), "Out of flow, no line");
    }
    line(ui, classes(&.{"absolute"}), "Absolute");
    line(ui, classes(&.{"fixed"}), "Fixed");
}

fn line(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const box = ui.open(.{ .classes = names });
    defer ui.close(box);
    ui.write(bytes, .{});
}
