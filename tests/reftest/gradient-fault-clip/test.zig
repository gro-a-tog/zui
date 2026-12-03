//! Each background layer of a rounded box with a thick border that shows
//! what is under it, clipped to the curve that `background-clip` names:
//! the border box's, the padding box's and the content box's, as
//! css-backgrounds-3 §corner-clipping clips a background. A conic, a
//! repeating and a picture layer are clipped the same, and a color as its
//! bottom layer is.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const tiles = [_]zui.style.Background{.{ .image = .{ .url = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAIUlEQVR42mNUTX7NAANXM7XgbEYqSvw6IwrnaE+/RgsJAOE7GUHEuIfRAAAAAElFTkSuQmCC" } }};

pub fn declare(ui: *zui.Ui) void {
    const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
    defer ui.close(stage);
    inline for (.{ "", "padding", "content", "conic", "stripes" }) |name| {
        ui.close(ui.open(.{ .classes = if (name.len == 0) classes(&.{"box"}) else classes(&.{ "box", name }) }));
    }
    ui.close(ui.open(.{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 80 },
        .padding = .all(12),
        .border = .{ .widths = .all(12), .color = .rgba(0x0f172a66) },
        .radius = .all(30),
        .backgrounds = &tiles,
    }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "color" }) }));
}
