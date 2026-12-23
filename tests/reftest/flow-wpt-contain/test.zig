//! Containment of each kind and `content-visibility`: a box and a grid whose
//! size is contained, one that skips its contents and one that shows them, a
//! float, a fixed box, margins and a baseline that stay in a box whose layout is
//! contained, an overflow and an absolute box that a paint containment cuts at
//! its rounded edge, and a counter that style containment starts anew
//! (css-contain-2 sections 3 and 4).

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
                const sized_box = ui.open(.{ .classes = classes(&.{"sized"}) });
                defer ui.close(sized_box);
                ui.close(ui.open(.{ .classes = classes(&.{"spill"}) }));
            }
            {
                const tracks_box = ui.open(.{ .classes = classes(&.{"tracks"}) });
                defer ui.close(tracks_box);
                ui.close(ui.open(.{ .classes = classes(&.{"cell"}) }));
            }
            {
                const shut_box = ui.open(.{ .classes = classes(&.{"shut"}) });
                defer ui.close(shut_box);
                ui.close(ui.open(.{ .classes = classes(&.{"block"}) }));
            }
            {
                const open_box = ui.open(.{ .classes = classes(&.{"open"}) });
                defer ui.close(open_box);
                ui.close(ui.open(.{ .classes = classes(&.{"block"}) }));
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const apart_box = ui.open(.{ .classes = classes(&.{"apart"}) });
                defer ui.close(apart_box);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"corner"}) }));
            }
            {
                const apart_box = ui.open(.{ .classes = classes(&.{"apart"}) });
                defer ui.close(apart_box);
                ui.close(ui.open(.{ .classes = classes(&.{"block"}) }));
            }
            {
                const row_box = ui.open(.{ .classes = classes(&.{"row"}) });
                defer ui.close(row_box);
                {
                    const item_box = ui.open(.{ .classes = classes(&.{"item"}) });
                    defer ui.close(item_box);
                    ui.write("one", .{});
                }
                {
                    const bare_box = ui.open(.{ .classes = classes(&.{"bare"}) });
                    defer ui.close(bare_box);
                    ui.write("two", .{});
                }
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const pane_box = ui.open(.{ .classes = classes(&.{"pane"}) });
                defer ui.close(pane_box);
                ui.close(ui.open(.{ .classes = classes(&.{"wide"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"badge"}) }));
            }
            {
                const list_box = ui.open(.{ .classes = classes(&.{"list"}) });
                defer ui.close(list_box);
                ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
                {
                    const scope_box = ui.open(.{ .classes = classes(&.{"scope"}) });
                    defer ui.close(scope_box);
                    ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
                    ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
                }
                ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
            }
        }
    }
}
