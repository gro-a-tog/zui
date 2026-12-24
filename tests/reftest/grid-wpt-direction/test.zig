//! Flexboxes and grids in a right-to-left direction (css-flexbox-1 §5.1,
//! css-grid-2 §4.1): the row, the columns, `start`, `left` and `self-start`.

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
        const box = ui.open(.{ .classes = classes(&.{ "box", "row" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "reverse" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "left" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "start" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "column" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "wrap" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "grid" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "grid", "end" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "self" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{ "a", "ltr" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
}
