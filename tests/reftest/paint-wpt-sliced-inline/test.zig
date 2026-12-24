//! Inline boxes that a line cuts, whose decoration goes on from one line to
//! the next.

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
    inline for (.{ "plain", "shade", "masked" }) |name| {
        const text = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
        defer ui.closeParagraph(text);
        const box = ui.open(.{ .classes = classes(&.{ "box", name }) });
        defer ui.close(box);
        ui.write("one box that two lines cut", .{});
    }
}
