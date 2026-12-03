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
//! The renderers of a context make their pipelines with one pipeline cache,
//! which `PipelineCache.zig` keeps in a file that every zui program reads
//! when the context is made with a directory for it.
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
const PipelineCache = @import("PipelineCache.zig");
const Names = @import("debug/Names.zig");
const RenderDoc = @import("debug/RenderDoc.zig");
const trace = @import("zui").trace;

const log = std.log.scoped(.vulkan);

gpa: Allocator,
instance: vk.Instance,
device: vk.Device,
/// What every renderer of the context makes its pipelines with.
pipeline_cache: PipelineCache,
/// Whether a renderer can draw into a Wayland window. The instance enables
/// the surface extensions when the loader offers them, and the device the
/// swapchain when it offers it.
can_present: bool,
/// Held while a thread submits to the device's queue, presents on it, or
/// waits for the device to be idle, which Vulkan counts as a use of every
/// queue.
queue_lock: std.Io.Mutex = .init,
/// What names the renderers' objects and passes, in a debug build and while
/// RenderDoc captures.
names: Names = .none,
/// The frame that RenderDoc captures, when `ZUI_RENDERDOC` asks for one.
capture: RenderDoc.Capture = .{},

pub const Options = struct {
    /// The directory of the pipeline caches, which `PipelineCache.userDir`
    /// gives for the user. The renderers start from the cache of the device
    /// there, and `savePipelineCache` writes it back. Null keeps the cache
    /// in memory, for this context only.
    pipeline_cache_dir: ?[]const u8 = null,
};

/// Loads the driver and picks the device that every renderer of the context
/// draws with, with a pipeline cache in memory only. The driver's threads
/// may fire their timers up to `driver_timer_slack_ns` late, which keeps an
/// idle window asleep.
///
/// A debug build loads the Khronos validation layer when it is installed and
/// logs what it reports under the scope `vulkan`.
pub fn init(gpa: Allocator, io: std.Io) !Context {
    return initOptions(gpa, io, .{});
}

/// `init` with the options that it leaves at their defaults, as
/// `std.Io.Dir.readFileAllocOptions` (std/Io/Dir.zig) stands beside
/// `readFileAlloc`. Reads the pipeline cache's file, when `options` names a
/// directory for it, with `io`.
pub fn initOptions(gpa: Allocator, io: std.Io, options: Options) !Context {
    // RenderDoc hooks only an instance made after it loaded, and its layer
    // then leaves out of the instance's extensions those it cannot capture.
    const capture: RenderDoc.Capture = .fromEnvironment();
    const wayland = vk.hasWaylandExtensions();
    if (capture.renderdoc != null and !wayland) log.warn("RenderDoc's layer offers no Wayland surface, so no window draws with Vulkan while it captures. Capture a headless renderer, such as `vulkan-demo headless`, or use a RenderDoc built with Wayland", .{});
    var instance: vk.Instance = try .init(.{
        .wayland = wayland,
        .validate = builtin.mode == .debug,
        .names = builtin.mode == .debug or capture.renderdoc != null,
    });
    errdefer instance.deinit();
    trace.mark("context/vk-instance");

    const physical = try instance.selectDevice(null);
    trace.mark("context/vk-select");
    const can_present = wayland and physical.has_swapchain;
    var device: vk.Device = try initDevice(physical, .{ .swapchain = can_present });
    errdefer device.deinit();
    trace.mark("context/vk-device");
    const pipeline_cache: PipelineCache = try .init(gpa, io, device, .of(physical), options.pipeline_cache_dir);

    return .{ .gpa = gpa, .instance = instance, .device = device, .pipeline_cache = pipeline_cache, .can_present = can_present, .names = .init(instance), .capture = capture };
}

/// How late a timer of the driver's own threads may fire, in nanoseconds.
///
/// The NVIDIA driver starts threads inside `vkCreateDevice` that wake on
/// timers whether anything draws or not: one every 10 ms, one every 100 ms,
/// one every 250 ms, and one every 2 s. They woke an idle window about 6,900
/// times a minute, and nothing the app does with the device stops them. A
/// thread starts with the timer slack of the thread that made it, and the
/// kernel fires a timer of a thread anywhere from its deadline to its slack
/// past it, together with the next timer that fires on that processor. So
/// with this slack an idle window wakes a few times a minute.
///
/// Only a timer waits longer. A thread that another thread wakes wakes at
/// once, so a frame, a fence and a present take no longer. The thread of
/// 10 ms reads what looks like the GPU's error notifiers, and may see a
/// fault up to this much later. `.audit/probes/idle-driver/findings.md` has
/// the measures and the evidence.
pub const driver_timer_slack_ns = 10 * std.time.ns_per_s;

/// Makes the device with this thread's timer slack set to
/// `driver_timer_slack_ns`, so that the threads the driver starts in it keep
/// that slack, and then sets this thread's slack back.
fn initDevice(physical: vk.PhysicalDevice, options: vk.Device.Options) vk.Error!vk.Device {
    if (builtin.os.tag != .linux) return .init(physical, options);
    // Not `std.posix.prctl`, which narrows what it returns to a `u31`, and
    // a slack of more than about two seconds does not fit. Neither call can
    // fail: the slack is a number of nanoseconds, and a thread with a
    // realtime policy ignores it.
    const linux = std.os.linux;
    const previous = linux.prctl(@backingInt(linux.PR.GET_TIMERSLACK), 0, 0, 0, 0);
    _ = linux.prctl(@backingInt(linux.PR.SET_TIMERSLACK), driver_timer_slack_ns, 0, 0, 0);
    defer _ = linux.prctl(@backingInt(linux.PR.SET_TIMERSLACK), previous, 0, 0, 0);
    return .init(physical, options);
}

/// Every renderer made from the context must be gone.
pub fn deinit(context: *Context) void {
    context.pipeline_cache.deinit(context.gpa, context.device);
    context.device.deinit();
    context.instance.deinit();
    context.* = undefined;
}

/// Writes the pipeline cache to its file when the driver compiled pipelines
/// that the file lacks, as on the first launch of a program after its
/// shaders changed. A context with no directory for it writes nothing.
///
/// Threadsafe.
pub fn savePipelineCache(context: *Context, io: std.Io) !void {
    return context.pipeline_cache.save(context.gpa, io, context.device);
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
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "present" });
    defer zone.end();
    trace.frameMark();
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

const testing = std.testing;

/// Whether every pipeline of `renderer` came from its context's pipeline
/// cache, and none was compiled.
fn isEveryPipelineCached(renderer: *const @import("Renderer.zig")) bool {
    var is_cached = renderer.pipeline.is_cached;
    for (renderer.effects.reading) |pipeline| is_cached = is_cached and pipeline.is_cached;
    for (renderer.effects.compositing) |pipeline| is_cached = is_cached and pipeline.is_cached;
    return is_cached;
}

/// Makes a context with its pipeline cache in `dir`, and a renderer of it,
/// and returns whether the renderer took every pipeline from the cache.
/// Saves the cache when `is_saved`.
fn makeRenderer(dir: []const u8, is_saved: bool) !bool {
    var context: Context = try .initOptions(testing.allocator, testing.io, .{ .pipeline_cache_dir = dir });
    defer context.deinit();
    var renderer: @import("Renderer.zig") = try .init(testing.allocator, testing.io, &context, .headless, .{ 8, 8 });
    defer renderer.deinit();
    if (is_saved) try context.savePipelineCache(testing.io);
    return isEveryPipelineCached(&renderer);
}

test "a context makes its pipelines from the file that another context saved, and compiles them when the file is cut short" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try std.Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer testing.allocator.free(dir);

    // With no file, the driver compiles them, and the save writes the file.
    try testing.expect(!try makeRenderer(dir, true));
    try testing.expect(try makeRenderer(dir, false));

    var entries = tmp.dir.iterate();
    const name = (try entries.next(testing.io)).?.name;
    const bytes = try tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = bytes[0 .. bytes.len - 1] });
    try testing.expect(!try makeRenderer(dir, false));
}
