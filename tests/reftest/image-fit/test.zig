//! Pictures in each of CSS's `object-fit` modes: a row of squares of 64
//! pixels that show a picture of 32 by 16 texels as fill, contain, cover,
//! none and scale-down, and a row with a square whose padding and border
//! cut what covers it, a square of 24 that scales it down, a width that
//! gives the height in proportion, and the picture at its own size.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

const square: zui.style.Box = .{ .width = .{ .fixed = 64 }, .height = .{ .fixed = 64 }, .background = .rgb(0xcccccc) };

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .all(8) });
        defer ui.close(row);
        for ([_]zui.image.Fit{ .fill, .contain, .cover, .none, .scale_down }) |fit| {
            _ = ui.image(picture, square, .{ .fit = fit });
        }
    }
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .symmetric(8, 0) });
    defer ui.close(row);
    var framed = square;
    framed.padding = .all(6);
    framed.border = .{ .widths = .all(2), .color = .rgb(0x333333) };
    _ = ui.image(picture, framed, .{ .fit = .cover });
    _ = ui.image(picture, .{ .width = .{ .fixed = 24 }, .height = .{ .fixed = 24 }, .background = .rgb(0xcccccc) }, .{ .fit = .scale_down });
    _ = ui.image(picture, .{ .width = .{ .fixed = 96 } }, .{});
    _ = ui.image(picture, .{}, .{});
}
