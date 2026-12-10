//! Outside markers whose font the `font` shorthand sets, from a sheet read
//! at run time, in an item that holds nothing and one whose paragraph's
//! line holds only an empty inline box. That line is not there for the
//! marker (CSS 2.2 §9.4.2), which stands in both as in the item that holds
//! nothing, though the line has a baseline.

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
