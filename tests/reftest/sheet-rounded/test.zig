//! Pictures cut by the rounded corners that a sheet read at run time gives
//! their boxes, as CSS trims a replaced element to its content box's curve:
//! the same corners all round, inside a padding that leaves the content
//! box's corners less round, one corner alone, and a round box. The sheet
//! gives the corners, the padding and the colors, and the body the sizes.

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

/// The size of each picture's box, which the body gives, since `Ui.image`
/// makes a size the body leaves the picture's own and the element's, which
/// a sheet's normal rule does not win over. The sheet gives the same.
const sizes = [_][2]f32{ .{ 96, 64 }, .{ 96, 64 }, .{ 96, 64 }, .{ 64, 64 } };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "round", "padded", "corner", "circle" }, sizes) |name, size| {
        _ = ui.image(picture, .{ .classes = classes(&.{ "pic", name }), .width = .{ .fixed = size[0] }, .height = .{ .fixed = size[1] } }, .{});
    }
}
