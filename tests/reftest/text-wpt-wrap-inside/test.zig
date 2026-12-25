//! A line ends inside a box of `wrap-inside: avoid` only where it has no other
//! place to end (css-text-4 §5.2).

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
    write(ui, "The words of a line and ", &.{"look"}, "a box that breaks", " after them");
    write(ui, "The words of a line and ", &.{ "look", "avoid" }, "a box that stays whole", " after them");
    write(ui, "The words of a line and ", &.{ "look", "avoid" }, "a box that is wider than any line and so breaks after all", " at its end");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Two words ", .{});
        {
            const outer = ui.open(.{ .classes = classes(&.{ "look", "avoid" }) });
            defer ui.close(outer);
            ui.write("an outer box with ", .{});
            {
                const inner = ui.open(.{ .classes = classes(&.{"avoid"}) });
                defer ui.close(inner);
                ui.write("an inner one", .{});
            }
            ui.write(" in it", .{});
        }
        ui.write(" after them", .{});
    }
}

fn write(ui: *zui.Ui, before: []const u8, comptime names: []const []const u8, inside: []const u8, after: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(before, .{});
    {
        const box = ui.open(.{ .classes = classes(names) });
        defer ui.close(box);
        ui.write(inside, .{});
    }
    ui.write(after, .{});
}
