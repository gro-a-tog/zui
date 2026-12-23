//! Blocks that cut the margins at their own edges with `margin-trim`, with and
//! without a border (css-box-4 section 3.3).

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
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "start" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "start", "edged" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "end" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "end", "edged" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "both" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "both", "edged" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "both" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "both", "edged" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                {
                    const nest_box = ui.open(.{ .classes = classes(&.{"nest"}) });
                    defer ui.close(nest_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                    ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                }
            }
            ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
        }
    }
}
