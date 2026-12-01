//! The demo's window of CSS's 3D planes: a cube and two panels that pass
//! through each other, declared as an app declares them and drawn by this
//! renderer in a window of zui's Wayland platform, through `zui.App`.
//!
//! The backend is the native one with the testing backend's text stack in
//! place of the system's, since nothing here draws text, so the demo links
//! no font library. Modelled on `examples/counter.zig`, the smallest app.

const std = @import("std");
const zui = @import("zui");
const Color = zui.geometry.Color;
const Mat4 = zui.space.Mat4;

const Backend = struct {
    // The annotations are for the linter, which takes a named import for a
    // value that wants a snake_case name.
    pub const Platform: type = @import("wayland");
    pub const Renderer: type = @import("vulkan");
    pub const Text = zui.testing.Backend.Text;
};

const faces = [_]Color{ .rgb(0xe06c75), .rgb(0x98c379), .rgb(0x61afef), .rgb(0xe5c07b), .rgb(0xc678dd), .rgb(0x56b6c2) };
const edge: Color = .rgb(0xf4f4f4);

/// Opens the window and runs until it closes.
pub fn run(init: std.process.Init) !void {
    var app: zui.App(Backend) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.vulkan-demo" });
    defer app.deinit();
    _ = try app.openWindow(Planes, .{}, .{ .title = "zui 3D planes", .size = .{ .w = 1280, .h = 720 } });
    try app.run();
}

/// A cube on the left and two crossing panels on the right, each in a 3D
/// rendering context of its own.
const Planes = struct {
    pub const Props = struct {};

    pub fn render(_: *Planes, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .gap = 160, .background = .rgb(0x282c34) });
        defer ui.close(page);
        cube(ui);
        crossing(ui);
    }
};

/// A cube of six faces 200 pixels wide, turned to show three of them, seen
/// through a perspective of 800 pixels.
fn cube(ui: *zui.Ui) void {
    const viewer = ui.open(.{ .width = .{ .fixed = 360 }, .height = .{ .fixed = 360 }, .align_main = .center, .align_cross = .center, .perspective = 800 });
    defer ui.close(viewer);
    const body = ui.open(.{
        .width = .{ .fixed = 200 },
        .height = .{ .fixed = 200 },
        .transform_style = .preserve_3d,
        .transform = Mat4.rotationX(-0.45).times(.rotationY(0.6)),
    });
    defer ui.close(body);
    const sides = [6]Mat4{
        .identity,
        .rotationY(std.math.pi),
        .rotationY(std.math.pi / 2.0),
        .rotationY(-std.math.pi / 2.0),
        .rotationX(std.math.pi / 2.0),
        .rotationX(-std.math.pi / 2.0),
    };
    // Each face is laid out under the one before, and its transform brings
    // it back to the cube's middle and out to its side.
    for (sides, faces, 0..) |side, face, i| {
        const up: f32 = @floatFromInt(i * 200);
        ui.close(ui.open(.{
            .id = .index(i),
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 200 },
            .background = face,
            .radius = .all(18),
            .border = .{ .widths = .all(4), .color = edge },
            .transform = Mat4.translation(.{ .x = 0, .y = -up, .z = 0 }).times(side).times(.translation(.{ .x = 0, .y = 0, .z = 100 })),
        }));
    }
}

/// Two panels that pass through each other, each turned 43 degrees about
/// its vertical middle, seen through a perspective of 900 pixels.
fn crossing(ui: *zui.Ui) void {
    const viewer = ui.open(.{ .width = .{ .fixed = 360 }, .height = .{ .fixed = 360 }, .align_main = .center, .align_cross = .center, .perspective = 900 });
    defer ui.close(viewer);
    const stage = ui.open(.{
        .width = .{ .fixed = 260 },
        .height = .{ .fixed = 180 },
        .transform_style = .preserve_3d,
        .transform = Mat4.rotationX(-0.3).times(.rotationY(0.25)),
    });
    defer ui.close(stage);
    // The second panel is laid out under the first, and its transform moves
    // it up onto the first.
    for ([_]Mat4{ .rotationY(0.75), Mat4.translation(.{ .x = 0, .y = -180, .z = 0 }).times(.rotationY(-0.75)) }, [_]Color{ faces[0], faces[2] }, 0..) |transform, face, i| {
        ui.close(ui.open(.{
            .id = .index(i),
            .width = .{ .fixed = 260 },
            .height = .{ .fixed = 180 },
            .background = face,
            .radius = .all(16),
            .border = .{ .widths = .all(4), .color = edge },
            .transform = transform,
        }));
    }
}
