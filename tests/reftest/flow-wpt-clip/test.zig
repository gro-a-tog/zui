//! Where a clip that does not scroll cuts: both axes and one alone, past and
//! inside its padding edge by `overflow-clip-margin`, by side, from a parent that
//! clips nothing, and for a box whose paint is contained (css-overflow-3 section
//! 3.1, css-overflow-4 section 3.2).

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
        const page_box = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page_box);
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "both" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "across" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "down" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "past" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "border" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "content" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "uneven" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
            {
                const given_box = ui.open(.{ .classes = classes(&.{"given"}) });
                defer ui.close(given_box);
                {
                    const box_box = ui.open(.{ .classes = classes(&.{ "box", "taker" }) });
                    defer ui.close(box_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
                }
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "pane" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"ink"}) }));
            }
        }
    }
}
