//! A program that draws one picture with the Vulkan renderer, for proof by
//! eye: into a file, or into a window of zui's Wayland platform.
//!
//!     vulkan-demo headless <out.png>
//!     vulkan-demo window
//!     vulkan-demo cube
//!
//! `window` connects to the compositor that `WAYLAND_DISPLAY` names, and so
//! does `cube`, which opens a zui app whose window shows CSS's 3D planes:
//! a cube and two panels that pass through each other. Run both only
//! inside the isolated compositor of the `verify-zui` skill.
//!
//! Modelled on `src/backend/wayland/demo.zig`, the platform's own demo, for
//! the loop over the platform's events.

const std = @import("std");
const zui = @import("zui");
const scene = zui.scene;
const Platform = @import("wayland");
const Renderer = @import("vulkan");
const picture = @import("picture.zig");
const space = @import("space.zig");

/// The size of the isolated compositor's output, so that the two modes draw
/// the same picture.
const default_size: [2]u32 = .{ 1280, 720 };

/// The frames the window mode draws before the picture stands still.
const moving_frames = 90;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 3 and std.mem.eql(u8, args[1], "headless")) return drawToFile(init, args[2]);
    if (args.len == 2 and std.mem.eql(u8, args[1], "window")) return drawToWindow(init);
    if (args.len == 2 and std.mem.eql(u8, args[1], "cube")) return space.run(init);
    std.debug.print("usage: vulkan-demo headless <out.png>\n       vulkan-demo window\n       vulkan-demo cube\n", .{});
    std.process.exit(2);
}

fn logicalSize(size: [2]u32) zui.geometry.Size {
    return .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
}

/// Draws the picture as it stands at the end and saves it as a PNG.
fn drawToFile(init: std.process.Init, path: []const u8) !void {
    const gpa = init.gpa;
    const io = init.io;
    var context: Renderer.Context = try .init(gpa, io);
    defer context.deinit();
    var renderer: Renderer = try .init(gpa, io, &context, .headless, default_size);
    defer renderer.deinit();
    var drawn: scene.Scene = .empty;
    defer drawn.deinit(gpa);
    try picture.build(gpa, io, &drawn, logicalSize(default_size), 1, 1, true, 0);
    try renderer.draw(&drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    Renderer.unpremultiply(pixels);
    try zui.image.writePngFile(gpa, io, .cwd(), path, default_size[0], default_size[1], pixels);
}

/// Draws the picture in a window: first with its pill crossing, a frame
/// each time the compositor is ready for one, and then standing still until
/// the window closes. The middle third of the run is drawn at half the
/// window's size in pixels, so that the run also replaces the swapchain
/// twice.
fn drawToWindow(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var platform: Platform = try .init(gpa, io, .{ .app_id = "dev.zui.vulkan-demo" });
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "zui vulkan demo", .size = logicalSize(default_size) });
    defer platform.closeWindow(window);

    var context: Renderer.Context = try .init(gpa, io);
    defer context.deinit();
    // A swapchain needs a window the compositor has configured, so the
    // renderer comes with the first `resize` event.
    var renderer: ?Renderer = null;
    defer if (renderer) |*created| created.deinit();
    var drawn: scene.Scene = .empty;
    defer drawn.deinit(gpa);

    const start = std.Io.Timestamp.now(io, .awake);
    var target_size: [2]u32 = .{ 0, 0 };
    var resizes: u32 = 0;
    var frame: u32 = 0;
    // Each build of the picture gets a generation of its own.
    var builds: u32 = 0;
    var envelopes: [32]zui.input.Envelope = undefined;
    while (true) {
        const count = try platform.wait(.none, &envelopes);
        var is_due = false;
        for (envelopes[0..count]) |envelope| switch (envelope.event) {
            // After the run, a window that changed shows its last frame
            // again.
            .resize => is_due = true,
            .frame_ready => is_due = is_due or frame < moving_frames,
            .close_requested => return,
            else => {},
        };
        if (!is_due) continue;

        const index = @min(frame, moving_frames - 1);
        const is_small = index >= moving_frames / 3 and index < moving_frames / 3 * 2;
        const window_pixels = window.pixelSize();
        const size: [2]u32 = if (is_small) .{ window_pixels[0] / 2, window_pixels[1] / 2 } else window_pixels;
        const scale = if (is_small) window.scale() / 2 else window.scale();
        if (renderer) |*created| {
            if (!std.mem.eql(u32, &size, &target_size)) {
                try created.resize(size);
                resizes += 1;
            }
        } else {
            renderer = try .init(gpa, io, &context, window.surface(), size);
        }
        target_size = size;

        const progress = @as(f32, @floatFromInt(index)) / (moving_frames - 1);
        builds +%= 1;
        try picture.build(gpa, io, &drawn, window.size(), scale, progress, frame == 0, builds);
        try renderer.?.draw(&drawn);
        if (frame >= moving_frames) continue;

        frame += 1;
        if (frame < moving_frames) {
            window.requestFrame();
        } else {
            const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
            std.debug.print("presented {d} frames in {d} ms, the last of {d} by {d}, after {d} resizes\n", .{ frame, elapsed.toMilliseconds(), size[0], size[1], resizes });
        }
    }
}
