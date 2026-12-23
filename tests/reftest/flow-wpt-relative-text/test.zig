//! Relatively positioned inline boxes, one of which wraps and holds another:
//! each moves its text with its background and leaves the lines around it
//! where they were (CSS 2.2 section 9.4.3).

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
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Text before ", .{});
        {
            const span = ui.open(.{ .display = .@"inline", .classes = classes(&.{"up"}) });
            defer ui.close(span);
            ui.write("a raised span", .{});
            ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
        }
        ui.write(" and the text after it.", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Words, then ", .{});
        {
            const span = ui.open(.{ .display = .@"inline", .classes = classes(&.{"along"}) });
            defer ui.close(span);
            ui.write("a span that wraps, with ", .{});
            {
                const inside = ui.open(.{ .display = .@"inline", .classes = classes(&.{"up"}) });
                defer ui.close(inside);
                ui.write("another inside", .{});
            }
            ui.write(" it", .{});
        }
        ui.write(", and more words.", .{});
    }
}
