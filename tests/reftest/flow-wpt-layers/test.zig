//! Blocks that stand over one another with no position and no float: the background
//! of the later one goes over the earlier one's and under its text (CSS 2.2
//! Appendix E).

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
                const under_box = ui.open(.{ .classes = classes(&.{"under"}) });
                defer ui.close(under_box);
                ui.write("Text of the block below", .{});
            }
            {
                const over_box = ui.open(.{ .classes = classes(&.{"over"}) });
                defer ui.close(over_box);
                ui.write("The block above", .{});
            }
            ui.close(ui.open(.{ .classes = classes(&.{"back"}) }));
            {
                const under_box = ui.open(.{ .classes = classes(&.{"under"}) });
                defer ui.close(under_box);
                ui.write("Again under it", .{});
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const low_box = ui.open(.{ .classes = classes(&.{"low"}) });
                defer ui.close(low_box);
                ui.write("Lines lower than their font run over", .{});
            }
            {
                const next_box = ui.open(.{ .classes = classes(&.{"next"}) });
                defer ui.close(next_box);
                ui.write("the block after them.", .{});
            }
            {
                const low_box = ui.open(.{ .classes = classes(&.{"low"}) });
                defer ui.close(low_box);
                ui.write("So do these", .{});
            }
            ui.close(ui.open(.{ .classes = classes(&.{"back"}) }));
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const lines_box = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
                defer ui.closeParagraph(lines_box);
                ui.write("Text and ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"chip"}) }));
                ui.write(" a chip", .{});
            }
            ui.close(ui.open(.{ .classes = classes(&.{"edge"}) }));
            {
                const row_box = ui.open(.{ .classes = classes(&.{"row"}) });
                defer ui.close(row_box);
                ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{ "item", "second" }) }));
                ui.close(ui.open(.{ .classes = classes(&.{ "item", "third" }) }));
            }
        }
    }
}
