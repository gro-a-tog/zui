//! A paragraph takes no fewer lines to the next column than `widows` asks, and
//! leaves the room that this makes (css-break-3 §3.3).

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
        const box_1 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_1);
        ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
        {
            const text_2 = ui.openParagraph(.{ .classes = classes(&.{"one"}) }, .{});
            defer ui.closeParagraph(text_2);
            ui.write("A column ends where its height does, and the next li", .{});
        }
    }
    {
        const box_3 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_3);
        ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
        {
            const text_4 = ui.openParagraph(.{ .classes = classes(&.{"three"}) }, .{});
            defer ui.closeParagraph(text_4);
            ui.write("A column ends where its height does, and the next li", .{});
        }
    }
}
