//! A program that draws one picture with the Vulkan renderer, for proof by
//! eye: into a file, or into a window.
//!
//!     vulkan-demo headless <out.pam>
//!     vulkan-demo window
//!
//! `window` connects to the compositor that `WAYLAND_DISPLAY` names. Run it
//! only inside the isolated compositor of the `verify-zui` skill.

const std = @import("std");
const zui = @import("zui");
const scene = zui.scene;
const Renderer = @import("vulkan");
const picture = @import("picture.zig");
const Window = @import("ffi/Window.zig");

/// The size of the isolated compositor's output, so that the two modes draw
/// the same picture.
const default_size: [2]u32 = .{ 1280, 720 };

/// The frames the window mode draws before the picture stands still.
const moving_frames = 90;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 3 and std.mem.eql(u8, args[1], "headless")) return drawToFile(init, args[2]);
    if (args.len == 2 and std.mem.eql(u8, args[1], "window")) return drawToWindow(init);
    std.debug.print("usage: vulkan-demo headless <out.pam>\n       vulkan-demo window\n", .{});
    std.process.exit(2);
}

fn logicalSize(size: [2]u32) zui.geometry.Size {
    return .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
}

/// Draws the picture as it stands at the end and writes it as a PAM image,
/// which is a short text header and then the RGBA bytes.
fn drawToFile(init: std.process.Init, path: []const u8) !void {
    const gpa = init.gpa;
    const io = init.io;
    var renderer: Renderer = try .init(gpa, io, .headless, default_size);
    defer renderer.deinit();
    var drawn: scene.Scene = .empty;
    defer drawn.deinit(gpa);
    try picture.build(gpa, &drawn, logicalSize(default_size), 1, true);
    try renderer.draw(&drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);

    var header_buffer: [128]u8 = undefined;
    const header = try std.mem.print(&header_buffer, "P7\nWIDTH {d}\nHEIGHT {d}\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n", .{ default_size[0], default_size[1] });
    var file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, header);
    try file.writeStreamingAll(io, pixels);
}

/// Draws the picture in a window: first with its bar crossing, to present a
/// run of frames, and then standing still until the window closes. The
/// middle third of the run is drawn at half the size, so that the run also
/// replaces the swapchain twice.
fn drawToWindow(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const window = try Window.create(gpa, "zui vulkan demo", default_size);
    defer window.destroy(gpa);
    var renderer: Renderer = try .init(gpa, io, window.rendererSurface(), window.size);
    defer renderer.deinit();
    var drawn: scene.Scene = .empty;
    defer drawn.deinit(gpa);

    const start = std.Io.Timestamp.now(io, .awake);
    var size = window.size;
    var resizes: u32 = 0;
    var frame: u32 = 0;
    while (!window.is_closed) {
        const is_small = frame >= moving_frames / 3 and frame < moving_frames / 3 * 2;
        const wanted: [2]u32 = if (is_small) .{ window.size[0] / 2, window.size[1] / 2 } else window.size;
        if (!std.mem.eql(u32, &size, &wanted)) {
            size = wanted;
            try renderer.resize(size);
            resizes += 1;
            // Draw the last frame again when the window changed afterwards.
            frame = @min(frame, moving_frames - 1);
        }
        if (frame == moving_frames) {
            try window.wait();
            continue;
        }
        const progress = @as(f32, @floatFromInt(frame)) / (moving_frames - 1);
        try picture.build(gpa, &drawn, logicalSize(size), progress, frame == 0);
        try renderer.draw(&drawn);
        frame += 1;
        try window.pump();
        if (frame == moving_frames) {
            const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
            std.debug.print("presented {d} frames in {d} ms, the last of {d} by {d}, after {d} resizes\n", .{ frame, elapsed.toMilliseconds(), size[0], size[1], resizes });
        }
    }
}
