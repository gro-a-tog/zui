//! A tiled picture in boxes whose corners are rounder than a tile, clipped
//! to each corner's curve across the tiles it reaches (css-backgrounds-3
//! §corner-clipping).

const zui = @import("zui");

const tile: zui.style.paint.Image = .{ .url = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAIUlEQVR42mNUTX7NAANXM7XgbEYqSvw6IwrnaE+/RgsJAOE7GUHEuIfRAAAAAElFTkSuQmCC" };
const tiles = [_]zui.style.Background{.{ .image = tile }};
const padded = [_]zui.style.Background{.{ .image = tile, .clip = .padding_box }};

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .all(20) });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .radius = .all(18), .backgrounds = &tiles }));
    ui.close(ui.open(.{
        .width = .{ .fixed = 120 },
        .height = .{ .fixed = 80 },
        .padding = .all(6),
        .border = .{ .widths = .all(6), .color = .rgba(0x00000040) },
        .radius = .all(24),
        .backgrounds = &padded,
    }));
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .radius = .all(40), .backgrounds = &tiles }));
}
