//! A picture of 9000 by 320 texels, whose tiles outnumber the atlas's
//! pages, drawn at 320 by 120, at 160 by 60 and at 80 by 30. Its red grows
//! to the right and its green grows down.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

fn sized(w: f32, h: f32) zui.style.Box {
    return .{ .width = .{ .fixed = w }, .height = .{ .fixed = h } };
}

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .all(20) });
        defer ui.close(row);
        _ = ui.image(picture, sized(320, 120), .{ .fit = .fill });
    }
    const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .symmetric(20, 0) });
    defer ui.close(row);
    _ = ui.image(picture, sized(160, 60), .{ .fit = .fill });
    _ = ui.image(picture, sized(80, 30), .{ .fit = .fill });
}
