//! A hidden element hands its visibility down: a child that asks for
//! `visible` shows, in its place inside the hidden parent's padding, and
//! one that asks for nothing stays hidden (CSS 2.2 §11.2). The second line
//! holds the children in a view mounted in the hidden element, and one
//! more in a view that view mounts, which hide and show element by element
//! as the first line's do.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The children of the second line's hidden element, in a view of their
/// own, with a view of one more child inside.
const Panel = struct {
    pub const Props = struct {};

    pub fn render(_: *Panel, ui: *zui.Ui, _: Props) !void {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"shown"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
        _ = ui.mount(Leaf, .{}, .{ .classes = classes(&.{"leaf"}) });
    }
};

const Leaf = struct {
    pub const Props = struct {};

    pub fn render(_: *Leaf, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = classes(&.{"deep"}) }));
    }
};

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const line = ui.open(.{ .classes = classes(&.{"line"}) });
        defer ui.close(line);
        ui.close(ui.open(.{ .classes = classes(&.{"marker"}) }));
        {
            const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
            defer ui.close(outer);
            ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"shown"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
        }
        ui.close(ui.open(.{ .classes = classes(&.{"marker"}) }));
    }
    const line = ui.open(.{ .classes = classes(&.{"line"}) });
    defer ui.close(line);
    ui.close(ui.open(.{ .classes = classes(&.{"marker"}) }));
    {
        const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
        defer ui.close(outer);
        _ = ui.mount(Panel, .{}, .{ .classes = classes(&.{"panel"}) });
    }
    ui.close(ui.open(.{ .classes = classes(&.{"marker"}) }));
}
