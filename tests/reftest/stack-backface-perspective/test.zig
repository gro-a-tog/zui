//! A plane that hides its back hides wherever its back faces the viewer,
//! under any perspective (css-transforms-2 section 6): also a plane turned
//! less than a quarter, whose matrix has a positive entry at row 3, column
//! 3, standing off to the viewer's side.

const zui = @import("zui");
const std = @import("std");

fn plane(ui: *zui.Ui, left: f32, turn: f32) void {
    ui.close(ui.open(.{
        .margin = .{ .left = .{ .fixed = left }, .top = .{ .fixed = 70 } },
        .width = .{ .fixed = 60 },
        .height = .{ .fixed = 60 },
        .transform = .rotationY(turn),
        .backface_visibility = .hidden,
        .background = .rgb(0xef4444),
    }));
}

pub fn declare(ui: *zui.Ui) void {
    {
        const stage = ui.open(.{ .direction = .row, .width = .{ .fixed = 400 }, .height = .{ .fixed = 200 }, .perspective = 200, .background = .rgb(0xe5e7eb) });
        defer ui.close(stage);
        plane(ui, 170, 2.0 * std.math.pi / 3.0);
        plane(ui, 70, std.math.pi / 3.0);
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .background = .rgb(0x3b82f6) }));
}

pub const known_difference = "WebKitGTK in the reference harness paints 3D transforms without compositing: it drops the perspective (.audit/probes/css-map/README.md) and flattens each plane to an affine map, whose back never shows, so it draws both planes turned and flat, where zui hides both.";
