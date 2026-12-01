//! Pictures placed by CSS's `object-position`: a row of squares of 64
//! pixels that show a picture of 32 by 16 texels at its own size at the top
//! left, the bottom right, `25% 75%` and `10px -4px`, and a row where it
//! covers the square from the left and from the right, and is contained at
//! the bottom and at the top left.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

const square: zui.style.Box = .{ .width = .{ .fixed = 64 }, .height = .{ .fixed = 64 }, .background = .rgb(0xcccccc) };

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .all(8) });
        defer ui.close(row);
        _ = ui.image(picture, square, .{ .fit = .none, .position = .top_left });
        _ = ui.image(picture, square, .{ .fit = .none, .position = .bottom_right });
        _ = ui.image(picture, square, .{ .fit = .none, .position = .{ .x = .{ .percent = 0.25 }, .y = .{ .percent = 0.75 } } });
        _ = ui.image(picture, square, .{ .fit = .none, .position = .{ .x = .{ .fixed = 10 }, .y = .{ .fixed = -4 } } });
    }
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .symmetric(8, 0) });
    defer ui.close(row);
    _ = ui.image(picture, square, .{ .fit = .cover, .position = .top_left });
    _ = ui.image(picture, square, .{ .fit = .cover, .position = .{ .x = .end, .y = .start } });
    _ = ui.image(picture, square, .{ .fit = .contain, .position = .{ .x = .center, .y = .end } });
    _ = ui.image(picture, square, .{ .fit = .contain, .position = .top_left });
}
