//! A different style on each side of one border. Where two sides of
//! different styles meet, WebKit clips each to its half of the corner with
//! an antialiased edge and draws them one after the other, so the
//! background shows through a seam along the diagonal; zui gives each pixel
//! of the corner to one side.

const zui = @import("zui");

pub const known_difference = "WebKit draws a light seam along each corner where two sides of different styles meet, from clipping each side with an antialiased mitre; zui gives each pixel to one side (.audit/probes/paint-css/README.md)";

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(20), .gap = 24 });
    defer ui.close(row);
    ui.close(ui.open(.{
        .width = .{ .fixed = 90 },
        .height = .{ .fixed = 60 },
        .background = .rgb(0xfef3c7),
        .border = .{ .widths = .all(6), .color = .rgb(0x92400e), .styles = .{ .top = .dashed, .right = .solid, .bottom = .dotted, .left = .double } },
    }));
}
