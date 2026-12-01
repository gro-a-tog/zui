//! What the renderers of one app share: a Vulkan instance and a device. An
//! app makes one before its first window and passes it to the renderer of
//! each, as `std.http.Client` (std/http/Client.zig) stands in front of the
//! connections that point back at it.
//!
//! One context is the fix for a fault, and not only a saving. Each instance
//! makes the Vulkan loader load the driver, and destroying it unloads the
//! driver again. With the NVIDIA driver that load brings in libraries with
//! thread-local storage, and glibc places those in a static TLS reserve of
//! about 1.6 KB that it does not get back on unload while `libgcc_s` comes
//! and goes with them. After about 30 instances the reserve is gone, the
//! loader fails to open the driver with "cannot allocate memory in static TLS
//! block", and `vkCreateInstance` reports no driver. A debug build hid it,
//! because the validation layer keeps `libgcc_s` loaded. While any instance
//! lives, the driver stays loaded and the next instance costs nothing of the
//! reserve. So an app makes one context and keeps it while it has windows.
//!
//! The renderers of a context share the device's one queue, and each submits
//! and presents from a worker of its own. Vulkan lets one thread at a time
//! use a queue, so every use of it goes through the context, which holds a
//! lock for it, as `std.http.Client.ConnectionPool` (std/http/Client.zig)
//! holds one for its connections.

const Context = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const vk = @import("ffi/vk.zig");

instance: vk.Instance,
device: vk.Device,
/// Whether a renderer can draw into a Wayland window. The instance enables
/// the surface extensions when the loader offers them, and the device the
/// swapchain when it offers it.
can_present: bool,
/// Held while a thread submits to the device's queue, presents on it, or
/// waits for the device to be idle, which Vulkan counts as a use of every
/// queue.
queue_lock: std.Io.Mutex = .init,

/// Loads the driver and picks the device that every renderer of the context
/// draws with.
///
/// A debug build loads the Khronos validation layer when it is installed and
/// logs what it reports under the scope `vulkan`.
pub fn init(gpa: Allocator, io: std.Io) !Context {
    // Vulkan allocates through the driver and does its own waiting.
    _ = gpa;
    _ = io;

    const wayland = vk.hasWaylandExtensions();
    var instance: vk.Instance = try .init(.{
        .wayland = wayland,
        .validate = builtin.mode == .debug,
    });
    errdefer instance.deinit();

    const physical = try instance.selectDevice(null);
    const can_present = wayland and physical.has_swapchain;
    var device: vk.Device = try .init(physical, .{ .swapchain = can_present });
    errdefer device.deinit();

    return .{ .instance = instance, .device = device, .can_present = can_present };
}

/// Every renderer made from the context must be gone.
pub fn deinit(context: *Context) void {
    context.device.deinit();
    context.instance.deinit();
    context.* = undefined;
}

/// Submits `commands` to the device's queue.
///
/// Threadsafe.
pub fn submit(context: *Context, io: std.Io, commands: vk.CommandBuffer, options: vk.Device.Submit) vk.Error!void {
    context.queue_lock.lockUncancelable(io);
    defer context.queue_lock.unlock(io);
    return context.device.submit(commands, options);
}

/// Presents image `index` of `swapchain` on the device's queue, as
/// `vk.Swapchain.present` does, and returns what it returns.
///
/// Threadsafe.
pub fn present(context: *Context, io: std.Io, swapchain: *const vk.Swapchain, index: u32, wait: vk.Semaphore, changed: []const vk.Area) vk.Error!bool {
    context.queue_lock.lockUncancelable(io);
    defer context.queue_lock.unlock(io);
    return swapchain.present(context.device, index, wait, changed);
}

/// Blocks until the device has finished everything submitted to it, by any
/// renderer of the context.
///
/// Threadsafe.
pub fn waitIdle(context: *Context, io: std.Io) void {
    context.queue_lock.lockUncancelable(io);
    defer context.queue_lock.unlock(io);
    context.device.waitIdle();
}
