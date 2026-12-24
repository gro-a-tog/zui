//! Aspect ratios on boxes out of flow, on flex and grid items, and through the
//! limits and the shares of a height (css-sizing-4 §5.1).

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
            const box = ui.open(.{ .classes = classes(&.{"block"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{ "out", "three" }) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"block"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{ "out", "held" }) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"grid"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"normal"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"down"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"both"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"block"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"share"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(box);
            {
                const inner = ui.open(.{ .classes = classes(&.{"narrow"}) });
                defer ui.close(inner);
                ui.close(ui.open(.{ .classes = classes(&.{"tall"}) }));
            }
        }
        ui.close(ui.open(.{ .classes = classes(&.{"least"}) }));
        {
            const box = ui.open(.{ .classes = classes(&.{"fill"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
        }
        {
            const box = ui.open(.{ .classes = classes(&.{"flat"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classes(&.{"rigid"}) }));
        }
    }
}
