//! A picture of 4 by 4 texels that a sheet scales by its nearest texels, as
//! `image-rendering: pixelated` and `crisp-edges` ask (css-images-3
//! §the-image-rendering). The body names no rendering.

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

/// The size the body gives each picture.
const sizes = [_][2]f32{ .{ 48, 48 }, .{ 64, 32 }, .{ 44, 44 }, .{ 20, 20 }, .{ 48, 48 }, .{ 72, 48 } };
const extras = [_][]const u8{ "plain", "plain", "plain", "plain", "rounded", "contained" };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "pixelated", "crisp" }) |mode| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (sizes, extras) |size, extra| {
            _ = ui.image(picture, .{ .width = .{ .fixed = size[0] }, .height = .{ .fixed = size[1] }, .classes = classes(&.{ mode, extra }) }, .{});
        }
    }
}
