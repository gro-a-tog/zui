//! A picture that `image-rendering: pixelated` scales by one and a half, two
//! and a half, a half and five quarters, where the centers of pixels fall
//! between two texels, as an image, as a background and turned.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn image(ui: *zui.Ui, comptime name: []const u8, side: f32) void {
    _ = ui.image(picture, .{ .width = .{ .fixed = side }, .height = .{ .fixed = side }, .classes = classes(&.{name}) }, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for ([_]f32{ 48, 80, 16, 40 }) |side| image(ui, "plain", side);
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "back48", "back80", "back16", "back40", "repeated" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ "quarter", "half", "mirrored", "crisp" }) |name| image(ui, name, 48);
    ui.close(ui.open(.{ .classes = classes(&.{ "back48", "quarter" }) }));
}
