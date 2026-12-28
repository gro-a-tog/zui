//! Text that zui once drew otherwise than every browser: a hyphen in a
//! larger inline box, a collapsible space after a preserved one, and a box
//! out of flow alone in an indented paragraph.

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
        const p = ui.openParagraph(.{ .classes = classes(&.{"hyphens"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("so ", .{});
        const large = ui.open(.{ .classes = classes(&.{"large"}) });
        defer ui.close(large);
        ui.write("win\u{ad}dow", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"spaces"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("a", .{});
        const kept = ui.open(.{ .classes = classes(&.{"kept"}) });
        ui.write(" ", .{});
        ui.close(kept);
        ui.write(" b", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"indented"}) }, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .classes = classes(&.{"mark"}) }));
}
