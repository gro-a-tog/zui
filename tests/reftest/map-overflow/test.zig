//! `overflow` set by a sheet alone: `hidden` and `clip` cut a child at the
//! padding box, one clip inside another cuts at both, and `visible` lets
//! a child show past its parent.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element of the classes `names`, with nothing inside.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const hidden = ui.open(.{ .classes = classes(&.{"hidden"}) });
        defer ui.close(hidden);
        leaf(ui, &.{"big"});
    }
    {
        const clip = ui.open(.{ .classes = classes(&.{"clip"}) });
        defer ui.close(clip);
        const inner = ui.open(.{ .classes = classes(&.{"inner"}) });
        defer ui.close(inner);
        leaf(ui, &.{"wide"});
    }
    const visible = ui.open(.{ .classes = classes(&.{"visible"}) });
    defer ui.close(visible);
    leaf(ui, &.{"big"});
}
