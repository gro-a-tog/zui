//! Pictures at their own size inside a zoom, as elements and as layers.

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
    _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{});
    {
        const twice = ui.open(.{ .classes = classes(&.{"twice"}) });
        defer ui.close(twice);
        _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{});
        _ = ui.image(picture, .{ .classes = classes(&.{ "picture", "wide" }) }, .{});
    }
    {
        const half = ui.open(.{ .classes = classes(&.{"half"}) });
        defer ui.close(half);
        _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{});
    }
    ui.close(ui.open(.{ .classes = classes(&.{"layer"}) }));
    const twice = ui.open(.{ .classes = classes(&.{"twice"}) });
    defer ui.close(twice);
    ui.close(ui.open(.{ .classes = classes(&.{"layer"}) }));
}
