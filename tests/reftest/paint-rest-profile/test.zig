//! A picture shows the colors that the ICC profile of its file gives its bytes,
//! and those of sRGB where the file has none.

const zui = @import("zui");

const pictures = [_]zui.image.Source{ .{ .bytes = @embedFile("tagged.png") }, .{ .bytes = @embedFile("plain.png") } };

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
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (pictures) |picture| _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{});
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ "tagged", "plain" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "layer", name }) }));
}
