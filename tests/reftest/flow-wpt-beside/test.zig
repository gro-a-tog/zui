//! Boxes that start a block formatting context beside floats: one that
//! narrows, ones with margins that a float stands in, one that moves down
//! past a float, one whose height grows beside a second float once it is
//! narrow, one that hides its overflow and holds its floats, one that clips
//! its overflow and so starts none, and floats that shrink to fit a float and
//! a box beside it (CSS 2.2 sections 9.5 and 10.6.7, css-overflow-3 section
//! 3.1).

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
            ui.close(ui.open(.{ .classes = classes(&.{"left"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"right"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"root"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"inset"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"away"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"wide"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"hidden"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"small"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"small"}) }));
            }
        }
        {
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"left"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"low"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"root"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"word"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"word"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"word"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"word"}) }));
            }
            {
                const inside = ui.open(.{ .classes = classes(&.{"fit"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"small"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"held"}) }));
            }
        }
        {
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"right"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"wide"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"fit"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"left"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"small"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"held"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
            {
                const inside = ui.open(.{ .classes = classes(&.{"cut"}) });
                defer ui.close(inside);
                ui.close(ui.open(.{ .classes = classes(&.{"under"}) }));
            }
        }
    }
}
