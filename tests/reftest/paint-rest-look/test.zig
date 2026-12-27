//! `image-rendering` of an element reaches the pictures inside it.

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
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "sharp" }) });
        defer ui.close(row);
        _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{});
        ui.close(ui.open(.{ .classes = classes(&.{"checks"}) }));
    }
    const row = ui.open(.{ .classes = classes(&.{ "row", "sharp" }) });
    defer ui.close(row);
    {
        const plain = ui.open(.{});
        defer ui.close(plain);
        _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{});
    }
    const plain = ui.open(.{});
    defer ui.close(plain);
    ui.close(ui.open(.{ .classes = classes(&.{"checks"}) }));
}
