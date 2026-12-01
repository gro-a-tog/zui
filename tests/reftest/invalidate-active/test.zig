//! The left button holds the first tool of a toolbar down, so rules read
//! the `:active` of the tool and of the toolbar around it, and of the
//! tool before the second.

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
    for ([_]usize{ 3, 2 }) |tools| {
        const toolbar = ui.open(.{ .classes = classes(&.{"toolbar"}) });
        defer ui.close(toolbar);
        for (0..tools) |_| ui.close(ui.open(.{ .classes = classes(&.{"tool"}), .clickable = true }));
    }
}
