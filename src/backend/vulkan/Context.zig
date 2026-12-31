//! What the renderers of one app share: a Vulkan instance, a device with
//! its one queue behind the context's lock, and a pipeline cache. Make one
//! before the first window and keep it: on each load NVIDIA's driver takes
//! static TLS that glibc never gives back, and it fails after about 30.

const Context = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const vk = @import("ffi/vk.zig");
const PipelineCache = @import("PipelineCache.zig");
const Names = @import("debug/Names.zig");
const RenderDoc = @import("debug/RenderDoc.zig");
const Renderer = @import("Renderer.zig");
const Video = @import("Video.zig");
const trace = @import("zui").trace;

const log = std.log.scoped(.vulkan);

/// The hash of all that the pipelines of this program are made from, which names the
/// file of its pipeline cache.
const shaders_hash: u64 = hash: {
    @setEvalBranchQuota(1 << 24);
    var hasher: std.hash.Wyhash = .init(0);
    for (Renderer.shaders ++ Video.shaders) |shader| hasher.update(shader);
    break :hash hasher.final();
};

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
    /// Whether to load the Khronos validation layer when it is installed. The
    /// layer hands out handles of its own and never one twice, as a driver
    /// does.
    validate: bool = builtin.mode == .debug,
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

/// `init` with `options`. Reads the pipeline cache's file with `io`, when
/// `options` names a directory for it.
pub fn initOptions(gpa: Allocator, io: std.Io, options: Options) !Context {
    // RenderDoc hooks only an instance made after it loaded, and its layer
    // then leaves out of the instance's extensions those it cannot capture.
    const capture: RenderDoc.Capture = .fromEnvironment();
    const wayland = vk.hasWaylandExtensions();
    if (capture.renderdoc != null and !wayland) log.warn("RenderDoc's layer offers no Wayland surface, so no window draws with Vulkan while it captures. Capture a headless renderer, such as `vulkan-demo headless`, or use a RenderDoc built with Wayland", .{});
    var instance: vk.Instance = try .init(.{
        .wayland = wayland,
        .validate = options.validate,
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
    const pipeline_cache: PipelineCache = try .init(gpa, io, device, .of(physical), shaders_hash, options.pipeline_cache_dir);

    return .{ .gpa = gpa, .instance = instance, .device = device, .pipeline_cache = pipeline_cache, .can_present = can_present, .names = .init(instance), .capture = capture };
}

/// How late a timer of the driver's own threads may fire, in nanoseconds.
/// The NVIDIA driver starts threads in `vkCreateDevice` that wake on timers
/// of 10 ms to 2 s whether anything draws or not, about 6,900 times a minute
/// in an idle window. A thread takes the timer slack of the thread that made
/// it, so with this slack an idle window wakes a few times a minute. Only a
/// timer waits longer, so a frame, a fence and a present take no longer.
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
/// that the file lacks, as on the first launch of a program whose shaders no
/// other one has. A context with no directory for it writes nothing.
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
const test_context = @import("test_context.zig");

/// The context of a program of its own. The one that the other tests share
/// stays beside it, so that no test loads the driver again.
fn initProgram(options: Options) !Context {
    _ = try test_context.get();
    return initOptions(testing.allocator, testing.io, options);
}

/// Whether every pipeline of `renderer` came from its context's pipeline
/// cache, and none was compiled.
fn isEveryPipelineCached(renderer: *const Renderer) bool {
    var is_cached = renderer.pipeline.is_cached;
    for (renderer.effects.reading) |pipeline| is_cached = is_cached and pipeline.is_cached;
    for (renderer.effects.compositing) |pipeline| is_cached = is_cached and pipeline.is_cached;
    return is_cached;
}

/// Makes a context with its pipeline cache in `dir`, and a renderer of it,
/// and returns whether the renderer took every pipeline from the cache.
/// Saves the cache when `is_saved`.
fn makeRenderer(dir: []const u8, is_saved: bool) !bool {
    var context = try initProgram(.{ .pipeline_cache_dir = dir });
    defer context.deinit();
    const is_cached = try makeRendererOf(&context);
    if (is_saved) try context.savePipelineCache(testing.io);
    return is_cached;
}

fn makeRendererOf(context: *Context) !bool {
    var renderer: Renderer = try .init(testing.allocator, testing.io, context, .headless, .{ 8, 8 });
    defer renderer.deinit();
    return isEveryPipelineCached(&renderer);
}

/// Gives `context` the pipeline cache in `dir` of a program whose shaders have the
/// hash `shaders`.
fn setShaders(context: *Context, dir: []const u8, shaders: u64) !void {
    const cache: PipelineCache = try .init(testing.allocator, testing.io, context.device, context.pipeline_cache.identity, shaders, dir);
    context.pipeline_cache.deinit(testing.allocator, context.device);
    context.pipeline_cache = cache;
}

/// How many files are in `dir`.
fn countFiles(dir: std.Io.Dir) !usize {
    var count: usize = 0;
    var entries = dir.iterate();
    while (try entries.next(testing.io)) |_| count += 1;
    return count;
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

test "a renderer has its records' pipelines compiled by tasks only where no file gave the cache any" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer testing.allocator.free(dir);
    for ([_]bool{ true, false }) |is_first| {
        var context = try initProgram(.{ .pipeline_cache_dir = dir });
        defer context.deinit();
        try testing.expectEqual(is_first, context.pipeline_cache.isCold(io));
        var renderer: Renderer = try .init(testing.allocator, io, &context, .headless, .{ 8, 8 });
        defer renderer.deinit();
        // The tasks left them in the cache, and the renderer compiled those of
        // the effect groups itself.
        try testing.expect(renderer.pipeline.is_cached);
        try testing.expectEqual(!is_first, renderer.effects.reading[0].is_cached);
        try context.savePipelineCache(io);
        try testing.expect(!context.pipeline_cache.isCold(io));
    }
}

test "a build that is canceled while tasks compile for it ends after they do" {
    const io = testing.io;
    var context = try initProgram(.{});
    defer context.deinit();
    try testing.expect(context.pipeline_cache.isCold(io));
    var build = io.async(Renderer.init, .{ testing.allocator, io, &context, .headless, .{ 8, 8 } });
    if (build.cancel(io)) |made| {
        var renderer = made;
        renderer.deinit();
    } else |err| try testing.expectEqual(error.Canceled, err);
    // No task uses the cache any more, so another build may.
    _ = try makeRendererOf(&context);
}

test "programs with other shaders that start at once each keep a pipeline cache of their own" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try std.Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer testing.allocator.free(dir);
    var saved: [2]usize = @splat(0);
    for (0..2) |start| {
        var contexts: [2]Context = undefined;
        for (&contexts, 0..) |*context, program| {
            context.* = try initProgram(.{});
            errdefer for (contexts[0 .. program + 1]) |*made| made.deinit();
            try setShaders(context, dir, program);
        }
        defer for (&contexts) |*context| context.deinit();
        for (&contexts, &saved) |*context, *len| {
            try testing.expectEqual(len.*, context.pipeline_cache.saved_len);
            try testing.expectEqual(start == 1, try makeRendererOf(context));
            try context.savePipelineCache(testing.io);
            len.* = context.pipeline_cache.saved_len;
        }
        try testing.expectEqual(2, try countFiles(tmp.dir));
    }
}

test "a save deletes the pipeline caches that no program has read for a month, and nothing else" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try std.Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer testing.allocator.free(dir);
    const device = "10de-1f08-94dc01c0-2023ab31fb531283eeae0f83f60a14f8";
    const files = [_]struct { name: []const u8, days: i64, stays: bool }{
        .{ .name = device ++ "-0123456789abcdef", .days = 31, .stays = false },
        // The name before it had the hash of the shaders, and a vendor of five digits.
        .{ .name = device, .days = 31, .stays = false },
        .{ .name = "10005-0000-00000001-2023ab31fb531283eeae0f83f60a14f8-0123456789abcdef", .days = 400, .stays = false },
        .{ .name = device ++ "-fedcba9876543210", .days = 29, .stays = true },
        // Files that no pipeline cache has the name of.
        .{ .name = device ++ "-0123456789abcdef.old", .days = 400, .stays = true },
        .{ .name = device ++ "-0123456789abcdef-1", .days = 400, .stays = true },
        .{ .name = "10de-1f08-94dc01c0", .days = 400, .stays = true },
        .{ .name = "notes", .days = 400, .stays = true },
    };
    for (files) |file| {
        try tmp.dir.writeFile(io, .{ .sub_path = file.name, .data = "" });
        const time = std.Io.Timestamp.now(io, .real).subDuration(.fromSeconds(file.days * std.time.s_per_day));
        try tmp.dir.setTimestamps(io, file.name, .{ .modify_timestamp = .{ .new = time } });
    }
    try testing.expect(!try makeRenderer(dir, true));
    for (files) |file| {
        errdefer std.log.err("{s}", .{file.name});
        if (file.stays) try tmp.dir.access(io, file.name, .{}) else try testing.expectError(error.FileNotFound, tmp.dir.access(io, file.name, .{}));
    }
    // A program that compiled nothing looks at no file.
    try tmp.dir.writeFile(io, .{ .sub_path = files[0].name, .data = "" });
    try tmp.dir.setTimestamps(io, files[0].name, .{ .modify_timestamp = .{ .new = .zero } });
    try testing.expect(try makeRenderer(dir, true));
    try tmp.dir.access(io, files[0].name, .{});
}

test "a pipeline cache past its limit starts anew with the next program" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try std.Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer testing.allocator.free(dir);
    try testing.expect(!try makeRenderer(dir, true));
    {
        var context = try initProgram(.{ .pipeline_cache_dir = dir });
        defer context.deinit();
        const cache = &context.pipeline_cache;
        cache.limit = cache.saved_len;
        // As a pipeline that the file lacks leaves it.
        cache.saved_len -= 1;
        try context.savePipelineCache(testing.io);
        try testing.expectEqual(0, try countFiles(tmp.dir));
        // It writes none that is as large.
        try context.savePipelineCache(testing.io);
        try testing.expectEqual(0, try countFiles(tmp.dir));
    }
    try testing.expect(!try makeRenderer(dir, true));
    try testing.expect(try makeRenderer(dir, true));
    try testing.expectEqual(1, try countFiles(tmp.dir));
}
