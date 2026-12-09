//! A sheet's width and height over the size the body gave a picture of 32
//! by 16 texels: a width over a square of 64, a width and a height over
//! sides left to the picture, a height beside a width of 96, both over a
//! square of 24, and the picture at its own size where no rule sets one.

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

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .all(8) });
    defer ui.close(row);
    _ = ui.image(picture, .{ .classes = classes(&.{"wide"}), .width = .{ .fixed = 64 }, .height = .{ .fixed = 64 } }, .{});
    _ = ui.image(picture, .{ .classes = classes(&.{"narrow"}) }, .{});
    _ = ui.image(picture, .{ .classes = classes(&.{"tall"}) }, .{});
    _ = ui.image(picture, .{ .classes = classes(&.{"short"}), .width = .{ .fixed = 96 } }, .{});
    _ = ui.image(picture, .{ .classes = classes(&.{"both"}), .width = .{ .fixed = 24 }, .height = .{ .fixed = 24 } }, .{});
    _ = ui.image(picture, .{}, .{});
}
