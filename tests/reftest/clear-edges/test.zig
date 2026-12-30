//! A picture with clear pixels, larger and smaller than it is stored, as an
//! image and as a background, and a colored glyph in a plane.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Discs.ttf", .bytes = @embedFile("Discs.ttf") }};

const disc: zui.image.Source = .{ .bytes = @embedFile("disc.png") };
const squares: zui.image.Source = .{ .bytes = @embedFile("squares.png") };

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Each picture and the size the body gives it.
const pictures = [_]struct { zui.image.Source, f32 }{ .{ disc, 96 }, .{ disc, 40 }, .{ disc, 20 }, .{ squares, 90 }, .{ squares, 20 } };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (pictures) |picture| {
            _ = ui.image(picture[0], .{ .width = .{ .fixed = picture[1] }, .height = .{ .fixed = picture[1] } }, .{});
        }
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "large", "small", "partly" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ "plain", "turned", "larger", "smaller" }) |name| {
        const box = ui.open(.{ .classes = classes(&.{ "glyphs", name }) });
        defer ui.close(box);
        ui.write("oh", .{});
    }
}
