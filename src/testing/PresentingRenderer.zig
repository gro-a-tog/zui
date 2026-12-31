//! The testing backend's renderer, presenting each frame it draws on the
//! window's surface as the Vulkan renderer does. A test makes the next frame
//! show nothing new, or says that a present failed.

const PresentingRenderer = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const Renderer = @import("Renderer.zig");
const Scene = @import("../scene.zig").Scene;

internal_renderer: Renderer,
/// Whether the next draw presents. It goes back to true after each.
presents_next: bool = true,
/// Whether a draw since the last `takePresent` handed over a frame to
/// present.
has_present: bool = false,
/// Whether a present failed since the last `takeMissedPresent`.
has_missed: bool = false,

pub fn init(gpa: Allocator, io: Io, surface: backend.Surface, size: [2]u32) !PresentingRenderer {
    return .{ .internal_renderer = try .init(gpa, io, surface, size) };
}

pub fn deinit(renderer: *PresentingRenderer) void {
    renderer.internal_renderer.deinit();
}

pub fn resize(renderer: *PresentingRenderer, size: [2]u32) !void {
    try renderer.internal_renderer.resize(size);
}

pub fn draw(renderer: *PresentingRenderer, drawn: *const Scene) !void {
    try renderer.internal_renderer.draw(drawn);
    defer renderer.presents_next = true;
    if (renderer.presents_next) renderer.has_present = true;
}

pub fn takePresent(renderer: *PresentingRenderer) bool {
    defer renderer.has_present = false;
    return renderer.has_present;
}

pub fn takeMissedPresent(renderer: *PresentingRenderer) bool {
    defer renderer.has_missed = false;
    return renderer.has_missed;
}

/// How many scenes it was handed.
pub fn draws(renderer: *const PresentingRenderer) u32 {
    return renderer.internal_renderer.draws;
}
