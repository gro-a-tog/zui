//! A picture of 400 by 400 texels, a gradient with three squares on it,
//! drawn at a tenth, a quarter and half its size. zui draws the first two
//! from mipmaps, its third and second levels, and the third from its own
//! texels. WebKitGTK samples the picture itself, which for a picture with
//! no lines finer than a pixel gives the same, so the page has none:
//! `.audit/probes/paint-gaps/README.md` shows what it does to thin lines.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

fn sized(side: f32) zui.style.Box {
    return .{ .width = .{ .fixed = side }, .height = .{ .fixed = side } };
}

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .all(20) });
    defer ui.close(row);
    _ = ui.image(picture, sized(40), .{ .fit = .fill });
    _ = ui.image(picture, sized(100), .{ .fit = .fill });
    _ = ui.image(picture, sized(200), .{ .fit = .fill });
}
