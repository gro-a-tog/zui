//! Pictures that a sheet read at run time fits and places, a picture cut
//! by a mask, and a box cut by the border of a mask: a picture of 32 by 16
//! texels covering a square from its right, contained at its top left, at
//! its own size 10 pixels across and 20 down, covering a square cut to a
//! disc, and a box whose mask's border leaves a frame. The body names no
//! fit, place or mask.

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
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    // The body gives each picture its square, since `Ui.image` gives a
    // picture its own size, which a sheet's width and height do not
    // replace (`.audit/probes/paint-layers/README.md`).
    inline for (.{ "cover", "contain", "none", "masked" }) |name| {
        _ = ui.image(picture, .{ .width = .{ .fixed = 64 }, .height = .{ .fixed = 64 }, .classes = classes(&.{ "tile", name }) }, .{});
    }
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "framed" }) }));
}
