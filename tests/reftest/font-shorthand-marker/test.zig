//! Outside markers in an empty item and in one whose line holds only an
//! empty inline box, which is not there for the marker (CSS 2.2 §9.4.2).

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
        const slot = ui.open(.{ .classes = classes(&.{"slot"}) });
        defer ui.close(slot);
        ui.close(ui.open(.{ .classes = classes(&.{"li"}) }));
    }
    const slot = ui.open(.{ .classes = classes(&.{"slot"}) });
    defer ui.close(slot);
    const li = ui.open(.{ .classes = classes(&.{"li"}) });
    defer ui.close(li);
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{}));
}
