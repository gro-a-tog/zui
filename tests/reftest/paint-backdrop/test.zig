//! A backdrop blur over stripes and a picture of colors, cut to the
//! element's rounded corners, with a translucent fill over it, as a frosted
//! panel is made.

const zui = @import("zui");

pub const known_difference = "WebKitGTK in the harness draws no backdrop-filter: its picture shows the stripes behind both boxes as sharp as around them (.audit/probes/paint-css/README.md)";

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .width = .{ .fixed = 400 }, .height = .{ .fixed = 300 }, .backgrounds = &stripes });
    defer ui.close(page);
    const row = ui.open(.{ .direction = .row, .padding = .all(40), .gap = 30 });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 100 }, .backdrop_filter = &.{.{ .blur = 6 }} }));
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 100 }, .radius = .all(20), .background = .rgba(0xffffff4d), .backdrop_filter = &.{.{ .blur = 3 }} }));
}

const stripes = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 90, .repeating = true, .stops = &.{
    .{ .color = .rgb(0xdc2626), .at = .pixels(0) }, .{ .color = .rgb(0xdc2626), .at = .pixels(8) },
    .{ .color = .rgb(0x2563eb), .at = .pixels(8) }, .{ .color = .rgb(0x2563eb), .at = .pixels(16) },
} } } }};
