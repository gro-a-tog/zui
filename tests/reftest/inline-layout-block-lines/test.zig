//! An `inline-block` that breaks its text into two lines stands on the
//! baseline of the second (CSS 2.2 §9.2.4, §10.8.1), and one with no width
//! is as wide as its text to the fraction of a pixel (§10.3.9).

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
            const block = ui.openParagraph(.{ .classes = classes(&.{"ib"}) }, .{});
            defer ui.closeParagraph(block);
            ui.write("a block of two lines", .{});
        }
        ui.write(" and the text after it, on lines that wrap.", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Words, then ", .{});
        {
            const block = ui.openParagraph(.{ .classes = classes(&.{"fit"}) }, .{});
            defer ui.closeParagraph(block);
            ui.write("a box that fits", .{});
        }
        ui.write(" its text, and more words.", .{});
    }
}
