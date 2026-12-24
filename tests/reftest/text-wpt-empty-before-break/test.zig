//! An inline box with no text right before a forced break stands on the line the
//! break ends, and with it the box around it (css-text-3 §5.1).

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
    write(ui, "One ", "an empty box ", &.{});
    write(ui, "Two ", "edges alone ", &.{"edges"});
    write(ui, "Three ", "a box out of flow ", &.{"mark"});
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Four\n", .{});
        ui.close(ui.open(.{ .classes = classes(&.{"edges"}) }));
        ui.write("\nand the next line", .{});
    }
}

/// Writes a line that ends in a box with the classes `names` and no text,
/// inside a box around `inside`, and one line after it.
fn write(ui: *zui.Ui, before: []const u8, inside: []const u8, comptime names: []const []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(before, .{});
    {
        const look = ui.open(.{ .classes = classes(&.{"look"}) });
        defer ui.close(look);
        ui.write(inside, .{});
        ui.close(ui.open(.{ .classes = classes(names) }));
    }
    ui.write("\nand the next line", .{});
}
