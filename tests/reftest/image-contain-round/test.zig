//! Contained pictures in boxes with rounded corners, whose curve cuts a
//! picture where the band beside it is thinner than the corner is round
//! (css-backgrounds-3 §corner-clipping).

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .all(16) });
        defer ui.close(row);
        _ = ui.image(picture, .{ .width = .{ .fixed = 82 }, .height = .{ .fixed = 60 }, .radius = .all(20) }, .{ .fit = .contain });
        _ = ui.image(picture, .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 61.5 }, .radius = .all(24) }, .{ .fit = .contain });
        _ = ui.image(picture, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .radius = .all(20) }, .{ .fit = .contain });
    }
    const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .all(16) });
    defer ui.close(row);
    _ = ui.image(picture, .{ .width = .{ .fixed = 94 }, .height = .{ .fixed = 72 }, .padding = .all(6), .radius = .all(24) }, .{ .fit = .contain });
    _ = ui.image(picture, .{ .width = .{ .fixed = 96 }, .height = .{ .fixed = 60 }, .radius = .all(30) }, .{ .fit = .contain, .position = .{ .x = .start } });
}
