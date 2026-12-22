//! Pictures that a sheet read at run time fits, places and masks, and a box
//! cut by the border of a mask. The body names no fit, place or mask.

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
    inline for (.{ "cover", "contain", "none", "masked" }) |name| {
        _ = ui.image(picture, .{ .width = .{ .fixed = 64 }, .height = .{ .fixed = 64 }, .classes = classes(&.{ "tile", name }) }, .{});
    }
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "framed" }) }));
}
