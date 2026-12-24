//! Boxes that do not fit their container under `safe`, `unsafe` and no
//! overflow keyword (css-align-3 §4.4), in flexboxes and grids.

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
        const box = ui.open(.{ .classes = classes(&.{ "box", "main" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "main-safe" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "end" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "end-safe" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "cross" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "cross-safe" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "lines" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "lines-end" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "grid" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", "grid-safe" }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"big"}) }));
    }
}
