//! The message of the chat client that showed where a web address breaks:
//! a paragraph under `overflow-wrap: anywhere` whose address is an inline
//! box, at four widths. At 530 and 550 the address fits a line of its own,
//! and the line before it ends at the space before it, since the break
//! after its first slash ranks below that space (css-text-3 §5.1), as
//! `.audit/probes/url-break/README.md` says.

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
    inline for (.{ "w430", "w490", "w530", "w550" }) |width| {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "body", width }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("@demo, could you look at the timeline patch when you have a minute? ", .{});
        const link = ui.open(.{ .classes = classes(&.{"link"}) });
        defer ui.close(link);
        ui.write("https://example.org/patches/412", .{});
    }
}
