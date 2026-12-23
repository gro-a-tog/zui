//! Boxes whose size is contained and that say what their content counts for
//! (css-sizing-4 §5), as flex items, as blocks and as grids.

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
    {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        {
            const box = ui.open(.{ .classes = classes(&.{ "box", "both" }) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{ "box", "wide" }) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{ "box", "remembered" }) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{ "box", "none" }) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{ "box", "logical" }) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{ "box", "unread" }) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"stack"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"held"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"grid"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
        }
    }
}
