//! Which lines a clamp counts, those of its own formatting context alone, how
//! tall its floats make it, and which boxes `-webkit-line-clamp` clamps
//! (css-overflow-4 sections 4.2 and 5.1).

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
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "old" }) });
                defer ui.close(box_box);
                {
                    const text_box = ui.open(.{ .classes = classes(&.{"text"}) });
                    defer ui.close(text_box);
                    ui.write("One line.", .{});
                }
                {
                    const text_box = ui.open(.{ .classes = classes(&.{"text"}) });
                    defer ui.close(text_box);
                    ui.write("These words take more lines than two of them.", .{});
                }
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "clamp" }) });
                defer ui.close(box_box);
                {
                    const apart_box = ui.open(.{ .classes = classes(&.{"apart"}) });
                    defer ui.close(apart_box);
                    ui.write("A box apart keeps all of its lines, four or so in all.", .{});
                }
                {
                    const text_box = ui.open(.{ .classes = classes(&.{ "text", "last" }) });
                    defer ui.close(text_box);
                    ui.write("Its lines count for nothing in the clamp around it, which keeps three.", .{});
                }
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "clamp", "around" }) });
                defer ui.close(box_box);
                ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
                {
                    const text_box = ui.open(.{ .classes = classes(&.{"text"}) });
                    defer ui.close(text_box);
                    ui.write("A float makes no clamp taller.", .{});
                }
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "clamp" }) });
                defer ui.close(box_box);
                {
                    const scroll_box = ui.open(.{ .classes = classes(&.{"scroll"}) });
                    defer ui.close(scroll_box);
                    ui.write("So does a box that hides its overflow, four lines.", .{});
                }
                {
                    const text_box = ui.open(.{ .classes = classes(&.{ "text", "last" }) });
                    defer ui.close(text_box);
                    ui.write("And its text counts for nothing in the clamp around it, which keeps three.", .{});
                }
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "plain" }) });
                defer ui.close(box_box);
                {
                    const text_box = ui.open(.{ .classes = classes(&.{"text"}) });
                    defer ui.close(text_box);
                    ui.write("A block takes no notice of the old name.", .{});
                }
            }
            {
                const box_box = ui.open(.{ .classes = classes(&.{ "box", "row" }) });
                defer ui.close(box_box);
                {
                    const half_box = ui.open(.{ .classes = classes(&.{"half"}) });
                    defer ui.close(half_box);
                    ui.write("Nor do two boxes.", .{});
                }
                {
                    const half_box = ui.open(.{ .classes = classes(&.{"half"}) });
                    defer ui.close(half_box);
                    ui.write("That stand here.", .{});
                }
            }
        }
    }
}
