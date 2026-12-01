//! A platform with no display. It hands out windows that are only a size
//! and a scale, and it never has an event to report.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const Platform = @This();

gpa: Allocator,
/// How many windows it has opened, which numbers the next one.
opened: u32 = 0,

pub const Options = struct {};

pub const Window = struct {
    number: input.WindowId,
    logical_size: geometry.Size,
    /// The shape the last `setCursor` gave the pointer.
    cursor: backend.Cursor = .default,

    pub fn id(window: *const Window) input.WindowId {
        return window.number;
    }

    pub fn size(window: *const Window) geometry.Size {
        return window.logical_size;
    }

    pub fn scale(window: *const Window) f32 {
        _ = window;
        return 1;
    }

    pub fn surface(window: *Window) backend.Surface {
        _ = window;
        return .headless;
    }

    pub fn requestFrame(window: *Window) void {
        _ = window;
    }

    pub fn wake(window: *Window) void {
        _ = window;
    }

    pub fn setCursor(window: *Window, shape: backend.Cursor) void {
        window.cursor = shape;
    }
};

pub fn init(gpa: Allocator, io: Io, options: Options) !Platform {
    _ = io;
    _ = options;
    return .{ .gpa = gpa };
}

pub fn deinit(platform: *Platform) void {
    platform.* = undefined;
}

pub fn openWindow(platform: *Platform, options: backend.WindowOptions) !*Window {
    const window = try platform.gpa.create(Window);
    window.* = .{ .number = @fromBackingInt(platform.opened), .logical_size = options.size };
    platform.opened += 1;
    return window;
}

pub fn closeWindow(platform: *Platform, window: *Window) void {
    platform.gpa.destroy(window);
}

pub fn wait(platform: *Platform, timeout: Io.Timeout, out: []input.Envelope) !usize {
    _ = platform;
    _ = timeout;
    _ = out;
    return 0;
}

test Platform {
    var platform: Platform = try .init(std.testing.allocator, std.testing.io, .{});
    defer platform.deinit();
    const window = try platform.openWindow(.{ .size = .{ .w = 320, .h = 200 } });
    defer platform.closeWindow(window);
    try std.testing.expectEqual(geometry.Size{ .w = 320, .h = 200 }, window.size());
    try std.testing.expectEqual(.headless, std.meta.activeTag(window.surface()));
    var events: [4]input.Envelope = undefined;
    try std.testing.expectEqual(0, try platform.wait(.none, &events));
}
