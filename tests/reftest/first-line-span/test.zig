//! A span that crosses the end of the first line takes the first line's
//! color there and the paragraph's after it, and a span with a color of
//! its own keeps it, from a sheet read at run time.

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
        ui.write("Words before ", .{});
        span(ui, "strong", "a bold span that runs past the end of the first line");
        ui.write(" and more words after it.", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("A ", .{});
    span(ui, "own", "red span");
    ui.write(" keeps its own color on the first line of this paragraph.", .{});
}

fn span(ui: *zui.Ui, comptime name: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
