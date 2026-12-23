//! Floats that move with the margins that collapse around their container,
//! and boxes that clear them: a float before the first line of a block, one
//! that a block with a larger margin clears, an empty block that clears, and
//! a percentage of an `auto` height, which lets margins through (CSS 2.2
//! sections 8.3.1, 9.5.1 and 9.5.2).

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
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"box"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"pushed"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"box"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"far"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"box"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"right"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"near"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"box"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"share"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"box"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                {
                    const deeper = ui.open(.{ .classes = classes(&.{"box"}) });
                    defer ui.close(deeper);
                    ui.close(ui.open(.{ .classes = classes(&.{"share"}) }));
                    ui.close(ui.open(.{ .classes = classes(&.{"pushed"}) }));
                }
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
    }
}
