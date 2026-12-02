//! An image shown on a `wl_surface` from memory shared with the compositor,
//! for code that holds the surface that `Window.surface` gave a renderer
//! and nothing else of the platform, such as a renderer that draws a
//! window's first frames on the CPU while its GPU starts.
//!
//! It binds a `wl_shm` of its own through an event queue of its own, as a
//! Vulkan driver's window system integration does on the app's display, so
//! it shares no object with the platform's connection and nothing it does
//! dispatches the queue that the app's loop reads.
//!
//! `init` makes what `deinit` frees, as `std.heap.ArenaAllocator`
//! (std/heap/ArenaAllocator.zig) pairs them, and `attach` takes a context
//! and a function known at compile time, as `std.sort.block`
//! (std/sort/block.zig) does.

const SharedImage = @This();

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const zui = @import("zui");

const libwayland = @import("ffi/libwayland.zig");
const listen = @import("listen.zig").listen;

io: Io,
display: *wl.Display,
surface: *wl.Surface,
queue: *wl.EventQueue,
registry: *wl.Registry,
shm: *wl.Shm,
/// The buffer that `show` attached last.
buffer: ?*wl.Buffer = null,

pub const InitError = Allocator.Error || error{
    /// The surface is headless.
    NoSurface,
    /// The compositor closed the connection, or the socket failed.
    ConnectionLost,
    /// The compositor has no `wl_shm`.
    ShmUnsupported,
};

pub const AttachError = Allocator.Error || posix.MemFdCreateError || Io.File.SetLengthError || posix.MMapError;

/// Binds the compositor's `wl_shm` for `surface`, with one round trip to the
/// compositor. Call it from the thread that runs the app's loop.
pub fn init(io: Io, surface: zui.backend.Surface) InitError!SharedImage {
    const wayland = libwayland.fromBackend(surface) orelse return error.NoSurface;
    const display = wayland.display;
    const queue = try display.createQueue();
    errdefer queue.destroy();
    const registry = registry: {
        const wrapper = try libwayland.wrapDisplay(display, queue);
        defer libwayland.destroyWrapper(wrapper);
        break :registry try wrapper.getRegistry();
    };
    errdefer registry.destroy();

    // The queue is dispatched only here, so what the listener points at
    // need not outlive this call.
    var binding: Binding = .{ .registry = registry };
    listen(registry, &binding, Binding.onRegistry);
    if (display.roundtripQueue(queue) != .SUCCESS) return error.ConnectionLost;
    if (binding.failure) |err| return err;
    const shm = binding.shm orelse return error.ShmUnsupported;
    return .{ .io = io, .display = display, .surface = wayland.surface, .queue = queue, .registry = registry, .shm = shm };
}

/// Destroys the buffer that `show` attached last. The surface keeps showing
/// what the compositor took from it until another buffer replaces it.
pub fn deinit(image: *SharedImage) void {
    if (image.buffer) |buffer| buffer.destroy();
    image.shm.destroy();
    image.registry.destroy();
    // Events that came for the image and were never dispatched go too.
    image.queue.destroy();
    image.* = undefined;
}

/// Shows `rgba` over the whole surface: `extent[0]` by `extent[1]` pixels,
/// row by row from the top, four bytes a pixel, red, green, blue and alpha,
/// as `zui.software.Renderer.pixels` gives them. The alpha is ignored. The
/// extent is in device pixels, and an image of the window's `pixelSize`
/// covers it pixel for pixel. The compositor hears that the pixels of
/// `changed` differ from what the surface showed, or all of them when it is
/// null. The commit carries whatever the platform left for the next commit
/// of the surface, such as a request for a frame.
///
/// The compositor rejects a buffer on a window it has not configured, so
/// call this after the window's first `resize` event.
pub fn show(image: *SharedImage, rgba: []const u8, extent: [2]u32, changed: ?[]const zui.scene.PixelRect) (AttachError || error{FileTooBig})!void {
    const width = std.math.cast(u31, extent[0]) orelse return error.FileTooBig;
    const height = std.math.cast(u31, extent[1]) orelse return error.FileTooBig;
    assert(rgba.len == @as(usize, width) * height * 4);
    const buffer = try attach(image.io, image.shm, image.surface, width, height, changed, rgba, copyPixels);
    if (image.buffer) |old| old.destroy();
    image.buffer = buffer;
}

fn copyPixels(rgba: []const u8, pixels: [][4]u8) void {
    for (pixels, std.mem.bytesAsSlice([4]u8, rgba)) |*pixel, source| pixel.* = .{ source[2], source[1], source[0], 0xff };
}

/// Attaches a new buffer of `width` by `height` device pixels, in memory
/// shared with the compositor through `shm`, to `surface`, damages the
/// pixels of `changed`, or all of them when it is null, and commits.
/// `paintFn` fills it with `context` first, each pixel blue, green, red and
/// an unused byte, as `xrgb8888` lies in memory. Returns the buffer, which
/// the caller destroys once another one replaces it.
pub fn attach(
    io: Io,
    shm: *wl.Shm,
    surface: *wl.Surface,
    width: u31,
    height: u31,
    changed: ?[]const zui.scene.PixelRect,
    context: anytype,
    comptime paintFn: fn (@TypeOf(context), pixels: [][4]u8) void,
) (AttachError || error{FileTooBig})!*wl.Buffer {
    // `wl_shm` counts bytes in an `i32`.
    const stride = std.math.mul(u31, 4, width) catch return error.FileTooBig;
    const len = std.math.mul(u31, stride, height) catch return error.FileTooBig;

    const fd = try posix.memfd_create("zui-shared", std.os.linux.MFD.CLOEXEC);
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    defer file.close(io);
    try file.setLength(io, len);
    {
        const bytes = try posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        defer posix.munmap(bytes);
        paintFn(context, std.mem.bytesAsSlice([4]u8, bytes));
    }

    const pool = try shm.createPool(fd, len);
    defer pool.destroy();
    const buffer = try pool.createBuffer(0, width, height, stride, .xrgb8888);

    surface.attach(buffer, 0, 0);
    // A surface older than version 4 has no `damage_buffer`, and takes its
    // damage in its own coordinates, so it hears that all of it changed.
    const all = std.math.maxInt(i32);
    if (surface.getVersion() < 4) {
        surface.damage(0, 0, all, all);
    } else if (changed) |rects| {
        for (rects) |rect| surface.damageBuffer(
            std.math.lossyCast(i32, rect.x),
            std.math.lossyCast(i32, rect.y),
            std.math.lossyCast(i32, rect.w),
            std.math.lossyCast(i32, rect.h),
        );
    } else {
        surface.damageBuffer(0, 0, all, all);
    }
    surface.commit();
    return buffer;
}

/// What the registry's listener finds while `init` waits for it.
const Binding = struct {
    registry: *wl.Registry,
    shm: ?*wl.Shm = null,
    failure: ?Allocator.Error = null,

    fn onRegistry(binding: *Binding, event: wl.Registry.Event) void {
        switch (event) {
            .global => |global| {
                if (binding.shm != null or !std.mem.eql(u8, std.mem.span(global.interface), std.mem.span(wl.Shm.interface.name))) return;
                binding.shm = binding.registry.bind(global.name, wl.Shm, global.version) catch |err| {
                    binding.failure = err;
                    return;
                };
            },
            .global_remove => {},
        }
    }
};

const testing = std.testing;
const display_test = @import("test.zig");

test "a headless surface has nothing to show an image on" {
    try testing.expectError(error.NoSurface, init(testing.io, .headless));
}

test "an image shown through the surface alone carries the platform's request for a frame" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "shared image", .size = .{ .w = 64, .h = 48 } });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);

    var image = try init(testing.io, window.surface());
    defer image.deinit();
    const extent = window.pixelSize();
    const rgba = try testing.allocator.alloc(u8, @as(usize, extent[0]) * extent[1] * 4);
    defer testing.allocator.free(rgba);
    @memset(rgba, 0x80);

    window.requestFrameOnPresent();
    try image.show(rgba, extent, null);
    _ = try display_test.expectEvent(&platform, window, .frame_ready);

    // A second image replaces the first where it changed, and the
    // compositor takes both.
    window.requestFrameOnPresent();
    try image.show(rgba, extent, &.{.{ .x = 4, .y = 4, .w = 8, .h = 8 }});
    _ = try display_test.expectEvent(&platform, window, .frame_ready);
    try display_test.roundtrip(&platform);
}
