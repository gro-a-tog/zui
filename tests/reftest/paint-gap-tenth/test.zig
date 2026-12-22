//! A picture of 400 by 400 texels drawn at a tenth, a quarter and half its
//! size, the first two from mipmaps. WebKitGTK samples the picture itself,
//! which differs only on lines finer than a pixel, so the page has none.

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
