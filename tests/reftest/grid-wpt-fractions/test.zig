//! Texts whose widths end between device pixels (css-sizing-3 §5.1).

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
        const row_2 = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row_2);
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("fifth", .{});
        }
        {
            const b_3 = ui.openParagraph(.{ .classes = classes(&.{"b"}) }, .{});
            defer ui.closeParagraph(b_3);
            ui.write("Willow", .{});
        }
        {
            const c_3 = ui.openParagraph(.{ .classes = classes(&.{"c"}) }, .{});
            defer ui.closeParagraph(c_3);
            ui.write("jagged little", .{});
        }
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{ "row", "end" }) });
        defer ui.close(row_2);
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("fifth", .{});
        }
        {
            const b_3 = ui.openParagraph(.{ .classes = classes(&.{"b"}) }, .{});
            defer ui.closeParagraph(b_3);
            ui.write("Willow", .{});
        }
        {
            const c_3 = ui.openParagraph(.{ .classes = classes(&.{"c"}) }, .{});
            defer ui.closeParagraph(c_3);
            ui.write("jagged little", .{});
        }
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{ "row", "middle" }) });
        defer ui.close(row_2);
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("fifth", .{});
        }
        {
            const b_3 = ui.openParagraph(.{ .classes = classes(&.{"b"}) }, .{});
            defer ui.closeParagraph(b_3);
            ui.write("Willow", .{});
        }
        {
            const c_3 = ui.openParagraph(.{ .classes = classes(&.{"c"}) }, .{});
            defer ui.closeParagraph(c_3);
            ui.write("jagged little", .{});
        }
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{ "row", "apart" }) });
        defer ui.close(row_2);
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("fifth", .{});
        }
        {
            const b_3 = ui.openParagraph(.{ .classes = classes(&.{"b"}) }, .{});
            defer ui.closeParagraph(b_3);
            ui.write("Willow", .{});
        }
        {
            const c_3 = ui.openParagraph(.{ .classes = classes(&.{"c"}) }, .{});
            defer ui.closeParagraph(c_3);
            ui.write("jagged little", .{});
        }
    }
    {
        const lines_2 = ui.open(.{ .classes = classes(&.{"lines"}) });
        defer ui.close(lines_2);
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("fifth ill", .{});
        }
        {
            const b_3 = ui.openParagraph(.{ .classes = classes(&.{"b"}) }, .{});
            defer ui.closeParagraph(b_3);
            ui.write("Willow", .{});
        }
        {
            const c_3 = ui.openParagraph(.{ .classes = classes(&.{"c"}) }, .{});
            defer ui.closeParagraph(c_3);
            ui.write("jagged little", .{});
        }
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("in a line", .{});
        }
    }
    {
        const grid_2 = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid_2);
        {
            const a_3 = ui.openParagraph(.{ .classes = classes(&.{"a"}) }, .{});
            defer ui.closeParagraph(a_3);
            ui.write("fifth", .{});
        }
        {
            const b_3 = ui.openParagraph(.{ .classes = classes(&.{"b"}) }, .{});
            defer ui.closeParagraph(b_3);
            ui.write("Willow", .{});
        }
        {
            const c_3 = ui.openParagraph(.{ .classes = classes(&.{"c"}) }, .{});
            defer ui.closeParagraph(c_3);
            ui.write("jagged little", .{});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        {
            const right_3 = ui.openParagraph(.{ .classes = classes(&.{ "right", "a" }) }, .{});
            defer ui.closeParagraph(right_3);
            ui.write("fifth", .{});
        }
        {
            const right_3 = ui.openParagraph(.{ .classes = classes(&.{ "right", "b" }) }, .{});
            defer ui.closeParagraph(right_3);
            ui.write("Willow", .{});
        }
        {
            const left_3 = ui.openParagraph(.{ .classes = classes(&.{ "left", "c" }) }, .{});
            defer ui.closeParagraph(left_3);
            ui.write("jagged little", .{});
        }
        {
            const left_3 = ui.openParagraph(.{ .classes = classes(&.{ "left", "a" }) }, .{});
            defer ui.closeParagraph(left_3);
            ui.write("ill", .{});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        {
            const far_3 = ui.openParagraph(.{ .classes = classes(&.{ "far", "a" }) }, .{});
            defer ui.closeParagraph(far_3);
            ui.write("jagged little fifth", .{});
        }
        {
            const centered_3 = ui.openParagraph(.{ .classes = classes(&.{ "centered", "b" }) }, .{});
            defer ui.closeParagraph(centered_3);
            ui.write("Willow", .{});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        {
            const shrunk_3 = ui.open(.{ .classes = classes(&.{ "shrunk", "a" }) });
            defer ui.close(shrunk_3);
            {
                const words_4 = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
                defer ui.closeParagraph(words_4);
                ui.write("Willow in jagged light", .{});
            }
            {
                const over_4 = ui.openParagraph(.{ .classes = classes(&.{"over"}) }, .{});
                defer ui.closeParagraph(over_4);
                ui.write("fifth", .{});
            }
        }
    }
    {
        const words_2 = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
        defer ui.closeParagraph(words_2);
        ui.write("On ", .{});
        {
            const inline_3 = ui.open(.{ .classes = classes(&.{ "inline", "a" }) });
            defer ui.close(inline_3);
            {
                const word_4 = ui.open(.{ .classes = classes(&.{"word"}) });
                defer ui.close(word_4);
                ui.write("fifth", .{});
            }
            {
                const word_4 = ui.open(.{ .classes = classes(&.{"word"}) });
                defer ui.close(word_4);
                ui.write("ill", .{});
            }
        }
        ui.write(" a ", .{});
        {
            const box_3 = ui.open(.{ .classes = classes(&.{ "box", "b" }) });
            defer ui.close(box_3);
            ui.write("Willow", .{});
        }
        ui.write(" line ", .{});
        {
            const box_3 = ui.open(.{ .classes = classes(&.{ "box", "c" }) });
            defer ui.close(box_3);
            ui.write("jagged ", .{});
            {
                const box_4 = ui.open(.{ .classes = classes(&.{ "box", "a" }) });
                defer ui.close(box_4);
                ui.write("little", .{});
            }
        }
        ui.write(" end", .{});
    }
}
