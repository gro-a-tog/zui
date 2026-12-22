//! The native renderer: Vulkan, with the first frames of a window drawn on
//! the CPU while the GPU's driver loads and the GPU's renderer is built.
//!
//! Making a Vulkan instance and a device takes the driver longer than the
//! rest of an app's start together: about 170 ms of the 230 ms to a first
//! frame on an RTX 2060 with NVIDIA's driver 595, most of it in the kernel,
//! and the same in a C program that does nothing else
//! (`.audit/probes/startup-speed/`). So a window's frames are drawn by
//! `zui.software.Renderer` into memory shared with the compositor until
//! they are up, and the context makes them on another thread once the
//! first of those frames is on screen. That renderer is the reference the Vulkan one is
//! held to, within one step of a channel
//! (`src/backend/vulkan/software_test.zig`), so the picture does not change
//! when the GPU takes over.
//!
//! The thread that makes the context then builds the Vulkan renderer of
//! each window whose first frame came before the context was up. Its
//! pipelines need the swapchain's format, which the surface gives, and on
//! the first launch of a program whose shaders the driver has not compiled
//! they took 400 ms to make, which the window's loop spent unable to take a
//! click, a key or a resize (`.audit/probes/startup-stall/`). The context's
//! thread makes them where the loop does not wait, and the context's
//! pipeline cache, which every zui program shares, spares a program the
//! compile that another program already did. A thread of the window's own
//! would cost the window 0.6 MiB more, since the driver's allocations from
//! a new thread go to a new arena of glibc's. A window whose first frame
//! comes after the context is up makes its Vulkan renderer on its loop, as
//! a window opened then does, which the pipeline cache makes quick.
//!
//! The context's thread makes no swapchain: the Vulkan renderer takes the
//! format from the surface and makes the swapchain at its first draw, which
//! is the loop's, after the last frame from shared memory. A driver that
//! presents with explicit sync ties the surface to the swapchain when it is
//! made, and a compositor that offers explicit sync then refuses a buffer in
//! shared memory on that surface and ends the connection. With the
//! swapchain made on the context's thread, a window on such a compositor
//! died at its second frame (`.audit/probes/explicit-sync/`).
//!
//! The GPU takes over at the first frame after the renderer is built. When
//! nothing changes, the app's loop asks for that frame itself: the context's
//! thread wakes the window's loop through the wake that `setWake` handed
//! over, and `needsRedraw` says that the last frame should be drawn again.
//! The Vulkan renderer then takes every texel the atlases gained so far and
//! draws the whole scene, and once that draw is done, the CPU's renderer
//! and its buffer go.
//!
//! When the GPU has no memory for the Vulkan renderer, or for its first
//! frame, as when a game holds most of it, the window keeps drawing on the
//! CPU, and a task builds the renderer again later, off the loop, and wakes
//! the window as the context's thread does. Before, the window's draw
//! returned the error, which ended the app's `poll` and the program (entry
//! 30 of the Matrix client's `.audit/probes/app-frontend/zui-gaps.md`). The
//! task waits a second before the first try, and twice as long before each
//! next one, up to 32 seconds: a GPU that stays full costs the window a
//! failed build about twice a minute, and a window takes over within half a
//! minute once the game lets go of the memory. A first draw that fails
//! takes the Vulkan renderer down with its swapchain, after which the
//! surface takes buffers in shared memory again
//! (`.audit/probes/gpu-fallback/`). Only a lack of memory waits: what making
//! the context met, and every other error, reaches the app as before, since
//! no wait clears it.
//!
//! Once the GPU has taken over, the Vulkan renderer makes an atlas page or
//! an effect group's layer when a frame first needs it, and holds a frame
//! that the GPU has no room for: the window keeps its last picture and goes
//! on taking input, and a try after a wait draws every frame held. This
//! renderer hands it the window's wake and passes `needsRedraw` and
//! `redraw` on to it. A first draw that the Vulkan renderer held counts as
//! one that failed, so that the window stays on the CPU, whose frames are
//! live, until a retry takes it over.
//!
//! A wrapper that forwards to the renderer it holds once there is one, as
//! `std.testing.FailingAllocator` forwards to its `internal_allocator`
//! (std/testing/FailingAllocator.zig). A renderer built on the context's
//! thread is handed over through an `Io.Event`, as `std.Io.Event`
//! (std/Io.zig) releases what was written before its `set` to the thread
//! its `wait` returns on. A retry is a task that `io.concurrent` runs and
//! `cancel` stops in its wait, as the Vulkan renderer runs its worker.

const Renderer = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const options = @import("native_options");
const zui = @import("zui");
const Scene = zui.scene.Scene;
const Software = zui.software.Renderer;
// The annotation is for the linter, which cannot follow a named import from
// a module that is not a program's root and would take this for a value.
const Vulkan: type = @import("vulkan");
const Wayland: type = @import("wayland");

const log = std.log.scoped(.vulkan);

gpa: Allocator,
io: Io,
context: *Context,
surface: zui.backend.Surface,
/// The size in device pixels, which the Vulkan renderer is made with.
size: [2]u32,
/// The renderer that draws once the GPU has taken over.
vulkan: ?Vulkan = null,
/// What draws the frames before that, or null once the Vulkan renderer has
/// taken over.
stand_in: ?StandIn,
/// Where the Vulkan renderer comes from, once the first frame drawn on the
/// CPU has asked for it. Only the loop's thread reads and writes it.
build: Build = .unstarted,
/// What the context's thread or a retry built, when `build` is `queued` or
/// `retrying`.
built: Built = .{},
/// How many builds and first draws in a row the GPU had no memory for,
/// which sets how long the next retry waits.
failures: u32 = 0,
/// The task of the retry, while `build` is `retrying`.
retry: ?Io.Future(void) = null,
/// When the loop may build the Vulkan renderer again, while `build` is
/// `here` after a failure, with an `io` that runs no task beside the loop.
/// Aligned as a pointer, and not as its `i96`, so that the renderer, and
/// the app's window that holds it, keep the alignment of the window's wake,
/// from which the app's `@fieldParentPtr` finds the window.
retry_at: ?Io.Clock.Timestamp align(@alignOf(usize)) = null,
/// The Vulkan renderer's statistics of the last draw. A draw on the CPU
/// uploads no record.
stats: Vulkan.Stats = .{},
/// Whether a frame drawn on the CPU since the last `takePresent` committed
/// the surface.
has_present: bool = false,

/// Both renderers draw only the damage of a frame they keep.
pub const draws_damage = true;

comptime {
    zui.backend.checkRenderer(Renderer);
}

/// What making the Vulkan renderer fails with.
const InitError = @typeInfo(@typeInfo(@TypeOf(Vulkan.init)).@"fn".return_type.?).error_union.error_set;

/// What the renderers of an app's windows share: the Vulkan instance and
/// device, made on another thread through `std.Io` once a window's first
/// frame is on screen, or when a renderer needs them before that, with the
/// pipeline cache in the user's cache directory.
///
/// They start then and not in `init`, because loading the driver slows the
/// thread that draws the first frame: started in `init`, it made the first
/// calls into FreeType and HarfBuzz take 12 ms instead of 0.1, and started
/// with the first renderer, it made the first frame's body, paint and
/// buffer take 7 ms more (`.audit/probes/startup-speed/`).
pub const Context = struct {
    gpa: Allocator,
    io: Io,
    /// Makes the Vulkan context, once a renderer started it.
    future: ?Io.Future(void) = null,
    shared: *Shared,
    /// How long a window waits before it builds its Vulkan renderer again
    /// after the GPU had no memory for it, which doubles with each failure
    /// in a row up to 32 times this. A test makes it short. Aligned as a
    /// pointer, and not as its `i96`, for the reason `retry_at` gives.
    first_retry: Io.Duration align(@alignOf(usize)) = .fromSeconds(1),

    pub const MakeError = @typeInfo(@typeInfo(@TypeOf(Vulkan.Context.initOptions)).@"fn".return_type.?).error_union.error_set;

    /// What building a window's Vulkan renderer fails with: what making the
    /// Vulkan context met, or what the build met.
    pub const BuildError = MakeError || InitError;

    /// What the task that makes the Vulkan context shares with the windows.
    /// It stays at one address, since the app moves its context and the
    /// renderers point at the Vulkan context.
    const Shared = struct {
        /// Guards `builds`, the `is_queued` of each build in it, and the
        /// setting of `is_made`.
        mutex: Io.Mutex = .init,
        /// Set once `vulkan` holds the Vulkan context, or the error that
        /// making it met.
        is_made: Io.Event = .unset,
        vulkan: MakeError!Vulkan.Context = undefined,
        /// The windows whose Vulkan renderer the task builds once the
        /// context is made.
        builds: std.DoublyLinkedList = .{},
        /// The failures that the builds take, from any thread.
        injected: Injected = .{},
    };

    /// What `injectFailures` makes fail.
    pub const Failures = struct {
        /// How many of the next builds of a window's Vulkan renderer fail.
        builds: u32 = 0,
        /// How many of the next first draws at a taking over fail, each
        /// once its draw is done, so that the window's swapchain exists.
        first_draws: u32 = 0,
        /// How many of the next images that the Vulkan renderers make as
        /// they draw, an atlas page or an effect group's layer, the GPU has
        /// no room for, so that a window holds its frames until a try has
        /// room.
        images: u32 = 0,
        /// The same for the buffers that they grow and the swapchains that
        /// they make again once they took a window over.
        buffers: u32 = 0,
        swapchains: u32 = 0,
        /// What each of them fails with.
        err: BuildError = error.OutOfDeviceMemory,
    };

    /// Makes the next builds of a window's Vulkan renderer, and the next
    /// first draws at a taking over, fail with `failures.err`, and the next
    /// images, buffers and swapchains its draws make fail with
    /// `error.OutOfDeviceMemory`, as `std.testing.FailingAllocator`
    /// (std/testing/FailingAllocator.zig) fails allocations, so that a test
    /// shows what a window does when the GPU has no memory for it. A
    /// program built with one of the `-Dgpu-*-failures` options starts with
    /// those counts. Only a test or such a program can call it: any other build
    /// holds no count and checks none. Call it with another `err` only
    /// while no build runs.
    pub fn injectFailures(context: *Context, failures: Failures) void {
        comptime if (!Injected.is_compiled) @compileError("only a test, or a build with one of the -Dgpu-*-failures options, injects failures");
        const injected = &context.shared.injected;
        // A build may read it, so it changes only when asked to.
        if (injected.err != failures.err) injected.err = failures.err;
        injected.builds.store(failures.builds, .release);
        injected.first_draws.store(failures.first_draws, .release);
        injected.images.store(failures.images, .release);
        injected.buffers.store(failures.buffers, .release);
        injected.swapchains.store(failures.swapchains, .release);
    }

    pub fn init(gpa: Allocator, io: Io) Allocator.Error!Context {
        const shared = try gpa.create(Shared);
        shared.* = .{};
        return .{ .gpa = gpa, .io = io, .shared = shared };
    }

    /// Every renderer made from the context must be gone. Waits for the
    /// Vulkan context if it is still being made.
    pub fn deinit(context: *Context) void {
        if (context.future) |*future| {
            future.await(context.io);
            if (context.shared.vulkan) |*made| made.deinit() else |_| {}
        }
        context.gpa.destroy(context.shared);
        context.* = undefined;
    }

    /// Starts making the Vulkan context, which loads the driver, on another
    /// thread when `io` has one, unless it has started. An `io` with none
    /// makes it before this returns. Call it from one thread.
    fn start(context: *Context) void {
        if (context.future != null) return;
        context.future = context.io.async(make, .{ context.gpa, context.io, context.shared });
    }

    /// The Vulkan context, starting it if need be and waiting for it while
    /// it is still being made. Call it from one thread.
    fn get(context: *Context) MakeError!*Vulkan.Context {
        context.start();
        context.shared.is_made.waitUncancelable(context.io);
        return if (context.shared.vulkan) |*made| made else |err| err;
    }

    /// Whether the Vulkan context is made, or failed, so that `get` returns
    /// at once.
    fn isDone(context: *const Context) bool {
        return context.future != null and context.shared.is_made.isSet();
    }

    /// Whether the Vulkan context is made and did not fail. Call it once
    /// `isDone`.
    fn isMade(context: *const Context) bool {
        return if (context.shared.vulkan) |_| true else |_| false;
    }

    /// Makes the Vulkan context, then the Vulkan renderer of each window
    /// that queued its build before, and then saves the pipelines it
    /// compiled to the pipeline cache's file.
    fn make(gpa: Allocator, io: Io, shared: *Shared) void {
        zui.trace.setThreadName("vulkan context");
        // Without the directory, which only memory running out takes away,
        // the cache lives in memory. A test keeps it there, as the Vulkan
        // renderer's tests do, and writes none of the user's files.
        const dir = if (builtin.is_test) null else Vulkan.PipelineCache.userDir(gpa) catch null;
        defer if (dir) |owned| gpa.free(owned);
        shared.vulkan = Vulkan.Context.initOptions(gpa, io, .{ .pipeline_cache_dir = dir });
        zui.trace.mark("context/pipeline-cache");
        zui.trace.mark("build/context-made");
        var queued: std.DoublyLinkedList = undefined;
        {
            shared.mutex.lockUncancelable(io);
            defer shared.mutex.unlock(io);
            shared.is_made.set(io);
            queued = shared.builds;
            shared.builds = .{};
            var node = queued.first;
            while (node) |queued_node| : (node = queued_node.next) {
                const built: *Built = @fieldParentPtr("node", queued_node);
                built.is_queued = false;
            }
        }
        var is_any_built = false;
        while (queued.popFirst()) |node| {
            const built: *Built = @fieldParentPtr("node", node);
            built.vulkan = buildVulkan(gpa, io, shared, built.surface, built.size);
            zui.trace.mark("build/vk-renderer");
            if (comptime zui.trace.marks or zui.trace.enabled) if (built.vulkan) |*made| zui.trace.print("zui-cache {s} format {t}", .{ if (made.effects.reading[0].is_cached) "hit" else "miss", made.target.unshown.format }) else |_| {};
            if (built.vulkan) |_| {
                is_any_built = true;
            } else |_| {}
            // The window may go once `is_done` is set, and waits for the
            // mutex before it does, so the wake is still there.
            shared.mutex.lockUncancelable(io);
            defer shared.mutex.unlock(io);
            built.is_done.set(io);
            if (built.wake) |wake| wake.notifyFn(wake, io);
        }
        if (!is_any_built) return;
        const context = if (shared.vulkan) |*made| made else |_| unreachable;
        context.savePipelineCache(io) catch |err| log.info("the pipeline cache is not saved: {t}", .{err});
        zui.trace.mark("build/saved");
    }
};

/// Builds a window's Vulkan renderer on the context that `shared` made, or
/// fails with what making the context met, or with a failure injected.
/// Call it once `shared.is_made` is set.
fn buildVulkan(gpa: Allocator, io: Io, shared: *Context.Shared, surface: zui.backend.Surface, size: [2]u32) Context.BuildError!Vulkan {
    const context = if (shared.vulkan) |*made| made else |err| return err;
    if (shared.injected.take(.builds)) |err| return err;
    var vulkan: Vulkan = try .init(gpa, io, context, surface, size);
    if (Injected.is_compiled) vulkan.image_failures = &shared.injected.images;
    return vulkan;
}

/// The failures that `Context.injectFailures` and the build's options
/// inject, which the builds take one at a time from any thread, as
/// `std.testing.FailingAllocator` counts down to its `fail_index`.
const Injected = struct {
    builds: Count = .init(options.gpu_failures),
    first_draws: Count = .init(options.gpu_draw_failures),
    /// The Vulkan renderers count these down themselves, through
    /// `image_failures`, `buffer_failures` and `swapchain_failures`.
    images: Count = .init(options.gpu_image_failures),
    buffers: Count = .init(options.gpu_buffer_failures),
    swapchains: Count = .init(options.gpu_swapchain_failures),
    err: if (is_compiled) Context.BuildError else void = if (is_compiled) error.OutOfDeviceMemory else {},

    /// Whether the build can inject a failure: a test, or a program built
    /// with one of the options. Any other holds no count and checks none.
    const is_compiled = builtin.is_test or options.gpu_failures != 0 or options.gpu_draw_failures != 0 or
        options.gpu_image_failures != 0 or options.gpu_buffer_failures != 0 or options.gpu_swapchain_failures != 0;

    const Count = if (is_compiled) std.atomic.Value(u32) else struct {
        fn init(_: u32) @This() {
            return .{};
        }
    };

    /// The error that the next of `which` fails with, which uses one up,
    /// or null when none is left.
    fn take(injected: *Injected, comptime which: enum { builds, first_draws }) ?Context.BuildError {
        if (!is_compiled) return null;
        const count = &@field(injected, @tagName(which));
        var left = count.load(.monotonic);
        while (left != 0) left = count.cmpxchgWeak(left, left - 1, .acquire, .monotonic) orelse return injected.err;
        return null;
    }
};

/// The CPU's renderer of a window's first frames, and what the Vulkan
/// renderer needs from it to take over.
const StandIn = struct {
    software: Software,
    /// Shows what `software` drew on the window's surface, once the first
    /// frame has made it. A headless surface has none.
    image: ?Wayland.SharedImage = null,
    /// Wakes the window's loop once the Vulkan renderer is built. Without
    /// one nothing is drawn on the CPU, since nothing would ask for the
    /// frame that the GPU draws, unless the GPU had no memory for it.
    wake: ?*zui.input.Wake = null,
    /// Every texel the atlases gained in the frames drawn on the CPU, in
    /// order, which the Vulkan renderer takes in its first draw.
    uploads: std.ArrayList(zui.scene.AtlasUpload) = .empty,
    upload_bytes: std.ArrayList(u8) = .empty,
    /// The scene of the last frame drawn on the CPU, which stays in place
    /// until the next frame.
    last: ?*const Scene = null,

    fn deinit(stand_in: *StandIn, gpa: Allocator) void {
        if (stand_in.image) |*image| image.deinit();
        stand_in.uploads.deinit(gpa);
        stand_in.upload_bytes.deinit(gpa);
        stand_in.software.deinit();
        stand_in.* = undefined;
    }

    /// Adds the uploads of `drawn` to those kept.
    fn keepUploads(stand_in: *StandIn, gpa: Allocator, drawn: *const Scene) Allocator.Error!void {
        const base = std.math.cast(u32, stand_in.upload_bytes.items.len) orelse return error.OutOfMemory;
        try stand_in.uploads.ensureUnusedCapacity(gpa, drawn.uploads.items.len);
        try stand_in.upload_bytes.appendSlice(gpa, drawn.upload_bytes.items);
        for (drawn.uploads.items) |upload| {
            var kept = upload;
            kept.start = base + upload.start;
            stand_in.uploads.appendAssumeCapacity(kept);
        }
    }
};

/// Where a renderer's Vulkan renderer comes from.
const Build = enum {
    /// Nothing builds it: no frame has been drawn on the CPU yet, or the
    /// last build was taken.
    unstarted,
    /// The context's thread builds it once the context is made, in `built`.
    queued,
    /// The loop makes it in `takeOver`, once the context is made, and after
    /// a failure once `retry_at` has come.
    here,
    /// The task of `retry` builds it in `built` once its wait is over,
    /// since the GPU had no memory for the last build or first draw.
    retrying,
};

/// A window's Vulkan renderer, as the context's thread or a retry builds
/// it.
const Built = struct {
    /// In `Context.Shared.builds` while `is_queued`. Both are the shared
    /// mutex's.
    node: std.DoublyLinkedList.Node = .{},
    is_queued: bool = false,
    /// What the renderer is built with, set when it is queued.
    surface: zui.backend.Surface = .headless,
    size: [2]u32 = .{ 0, 0 },
    /// The window's wake, or null for a renderer that has none.
    wake: ?*zui.input.Wake = null,
    /// Set once `vulkan` holds the renderer, or the error that making it or
    /// the context met.
    is_done: Io.Event = .unset,
    vulkan: Context.BuildError!Vulkan = undefined,
};

/// Makes the Vulkan renderer at once when the context is already up.
/// Otherwise, or when the GPU has no memory for it, draws on the CPU until
/// it is built, from the first frame after `setWake`, which starts the
/// context or the wait for a retry. On a headless surface, which nothing
/// shows, the frames drawn on the CPU stay in the CPU's image.
pub fn init(gpa: Allocator, io: Io, context: *Context, surface: zui.backend.Surface, size: [2]u32) !Renderer {
    var renderer: Renderer = .{ .gpa = gpa, .io = io, .context = context, .surface = surface, .size = size, .stand_in = null };
    if (context.isDone()) {
        _ = try context.get();
        if (buildVulkan(gpa, io, context.shared, surface, size)) |vulkan| {
            renderer.vulkan = vulkan;
            return renderer;
        } else |err| {
            // The retry starts with the first frame, once the renderer is
            // at the address it keeps.
            try renderer.noteFailure(err);
        }
    }
    renderer.stand_in = .{ .software = try .init(gpa, io, .headless, size) };
    zui.trace.mark("software-init");
    return renderer;
}

/// Takes the window's build out of the context's queue, or waits for the
/// context's thread to finish it when it has started, and stops a retry in
/// its wait, or waits for the build after it.
pub fn deinit(renderer: *Renderer) void {
    const built = &renderer.built;
    switch (renderer.build) {
        .unstarted, .here => {},
        .queued => {
            const shared = renderer.context.shared;
            shared.mutex.lockUncancelable(renderer.io);
            const was_queued = built.is_queued;
            if (was_queued) shared.builds.remove(&built.node);
            shared.mutex.unlock(renderer.io);
            if (!was_queued) {
                built.is_done.waitUncancelable(renderer.io);
                // The context's thread wakes the window under the mutex
                // after it set `is_done`.
                shared.mutex.lockUncancelable(renderer.io);
                shared.mutex.unlock(renderer.io);
                if (built.vulkan) |*vulkan| vulkan.deinit() else |_| {}
            }
        },
        .retrying => {
            renderer.retry.?.cancel(renderer.io);
            if (built.is_done.isSet()) {
                if (built.vulkan) |*vulkan| vulkan.deinit() else |_| {}
            }
        },
    }
    if (renderer.stand_in) |*stand_in| stand_in.deinit(renderer.gpa);
    if (renderer.vulkan) |*vulkan| vulkan.deinit();
    renderer.* = undefined;
}

/// Hands the renderer the wake of its window's loop, so that frames before
/// the Vulkan renderer is built are drawn on the CPU, and the context's
/// thread can ask for the frame that the GPU draws. The Vulkan renderer
/// gets it once it has taken over, to ask for a try at the frames it held.
/// The app calls it once the renderer is at the address it keeps, before
/// the window's first frame. `wake` outlives the renderer.
pub fn setWake(renderer: *Renderer, wake: *zui.input.Wake) void {
    if (renderer.vulkan) |*vulkan| return vulkan.setWake(wake);
    const stand_in = &(renderer.stand_in orelse return);
    stand_in.wake = wake;
}

pub fn resize(renderer: *Renderer, size: [2]u32) !void {
    renderer.size = size;
    if (renderer.vulkan) |*vulkan| return vulkan.resize(size);
    if (renderer.stand_in) |*stand_in| {
        const software = &stand_in.software;
        if (!std.mem.eql(u32, &software.size, &size)) try software.resize(size);
    }
}

/// Draws `drawn` with the Vulkan renderer, taking it over first when it has
/// been built since the last frame. Before that, and while the GPU has no
/// memory for it, draws it on the CPU and shows it in the window.
pub fn draw(renderer: *Renderer, drawn: *const Scene) !void {
    if (renderer.vulkan) |*vulkan| {
        try vulkan.draw(drawn);
        renderer.stats = vulkan.stats;
        return;
    }
    const stand_in = &renderer.stand_in.?;
    if (renderer.isBuilt() or (stand_in.wake == null and renderer.failures == 0)) {
        if (try renderer.takeOver(drawn)) return;
    }
    if (renderer.surface == .wayland and stand_in.image == null) {
        stand_in.image = Wayland.SharedImage.init(renderer.io, renderer.surface) catch |err| switch (err) {
            // Waiting for the GPU then is all there is to do, and a window
            // whose GPU has no memory for it shows nothing until a retry
            // takes over.
            error.ShmUnsupported => {
                if (renderer.failures == 0) _ = try renderer.takeOver(drawn);
                return;
            },
            error.OutOfMemory, error.NoSurface, error.ConnectionLost => |other| return other,
        };
        zui.trace.mark("shared-image");
    }
    const software = &stand_in.software;
    try software.draw(drawn);
    if (stand_in.last == null) zui.trace.mark("software-draw");
    zui.trace.mark("cpu/frame");
    try stand_in.keepUploads(renderer.gpa, drawn);
    if (stand_in.image) |*image| {
        // A first frame shows on a surface that showed nothing.
        const whole = [1]zui.scene.PixelRect{.{ .w = software.size[0], .h = software.size[1] }};
        const changed = if (stand_in.last == null) &whole else drawn.damage.rects();
        try image.show(software.pixels(), software.size, changed);
        zui.trace.frameMark();
        if (stand_in.last == null) zui.trace.mark("shown");
        renderer.has_present = true;
    }
    stand_in.last = drawn;
    renderer.startBuild();
}

/// Whether the last frame was drawn on the CPU and the Vulkan renderer is
/// built, so that `redraw` draws it with the GPU, or the Vulkan renderer
/// holds frames that the GPU had no room for and may try them. It does not
/// wait.
pub fn needsRedraw(renderer: *Renderer) bool {
    if (renderer.vulkan) |*vulkan| return vulkan.needsRedraw();
    const stand_in = &(renderer.stand_in orelse return false);
    return stand_in.last != null and renderer.isBuilt();
}

/// Draws the last frame again with the Vulkan renderer, which `needsRedraw`
/// said may. `drawn` is the scene of that frame, which the window hands
/// again with whatever it laid over the scene for the draw on the CPU laid
/// over it again, since it took that off after the draw. When the GPU has
/// no memory for the renderer or for the frame, the window keeps showing
/// the frame the CPU drew, and nothing is drawn. Once the GPU has taken
/// over, the Vulkan renderer tries the frames it held with `drawn`.
pub fn redraw(renderer: *Renderer, drawn: *const Scene) !void {
    if (renderer.vulkan) |*vulkan| {
        try vulkan.redraw(drawn);
        renderer.stats = vulkan.stats;
        return;
    }
    std.lang.assert(drawn == renderer.stand_in.?.last.?);
    _ = try renderer.takeOver(drawn);
}

/// Queues the build of the Vulkan renderer at the renderer's size for the
/// context's thread, unless the context is made, and starts the context,
/// unless they have started. After a failure, starts a retry instead.
fn startBuild(renderer: *Renderer) void {
    if (renderer.build != .unstarted) return;
    if (renderer.failures != 0) return renderer.startRetry();
    const shared = renderer.context.shared;
    const built = &renderer.built;
    shared.mutex.lockUncancelable(renderer.io);
    if (shared.is_made.isSet()) {
        renderer.build = .here;
    } else {
        renderer.build = .queued;
        built.surface = renderer.surface;
        built.size = renderer.size;
        built.wake = renderer.stand_in.?.wake;
        built.is_queued = true;
        shared.builds.append(&built.node);
    }
    shared.mutex.unlock(renderer.io);
    renderer.context.start();
}

/// Starts a task that waits, the longer the more builds failed in a row,
/// then builds the Vulkan renderer at the renderer's size, off the loop,
/// and wakes the window, as the context's thread does for a first build.
/// With an `io` that runs no task beside the loop, the loop builds it at
/// the first frame after the wait instead.
fn startRetry(renderer: *Renderer) void {
    const wait: Io.Clock.Duration = .{ .raw = retryWait(renderer.context.first_retry, renderer.failures), .clock = .awake };
    renderer.built = .{ .surface = renderer.surface, .size = renderer.size, .wake = renderer.stand_in.?.wake };
    // The context's allocator, which takes allocations from any thread, as
    // the context's thread builds with it.
    if (renderer.io.concurrent(rebuild, .{ renderer.context.gpa, renderer.io, renderer.context.shared, &renderer.built, wait })) |future| {
        renderer.retry = future;
        renderer.build = .retrying;
    } else |err| switch (err) {
        error.ConcurrencyUnavailable => {
            renderer.retry_at = .fromNow(renderer.io, wait);
            renderer.build = .here;
        },
    }
}

/// Waits `wait`, then builds a window's Vulkan renderer into `built` and
/// wakes the window. Only the window's `deinit` cancels it: in the wait,
/// and the build never starts, or in the build, which then runs to its end,
/// so that the window frees what it made.
fn rebuild(gpa: Allocator, io: Io, shared: *Context.Shared, built: *Built, wait: Io.Clock.Duration) void {
    wait.sleep(io) catch |err| switch (err) {
        error.Canceled => return,
    };
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    zui.trace.mark("gpu/retry");
    built.vulkan = buildVulkan(gpa, io, shared, built.surface, built.size);
    built.is_done.set(io);
    if (built.wake) |wake| wake.notifyFn(wake, io);
}

/// How long a window waits before it builds its Vulkan renderer again
/// after `failures` builds or first draws in a row that the GPU had no
/// memory for: `first` after one, twice as long after each one more, and
/// 32 times `first` at most.
fn retryWait(first: Io.Duration, failures: u32) Io.Duration {
    const doublings: u7 = @intCast(@min(failures -| 1, 5));
    return .{ .nanoseconds = first.nanoseconds << doublings };
}

/// Whether the Vulkan renderer is built, or failed to be, or can be made
/// here, so that `takeOver` takes over at once.
fn isBuilt(renderer: *const Renderer) bool {
    return switch (renderer.build) {
        .unstarted => false,
        .queued, .retrying => renderer.built.is_done.isSet(),
        .here => renderer.context.isDone() and renderer.isRetryDue(),
    };
}

/// Whether the wait for a retry on the loop is over, or there is none.
fn isRetryDue(renderer: *const Renderer) bool {
    const at = renderer.retry_at orelse return true;
    return Io.Clock.Timestamp.now(renderer.io, at.clock).compare(.gte, at);
}

/// Takes over from the CPU with the Vulkan renderer that the context's
/// thread or a retry built, waiting for it, or makes one here, and draws
/// all of `drawn` with it, after every texel the atlases gained in the
/// frames drawn on the CPU. Once that draw is done, the CPU's renderer and
/// its buffer go. Returns false when the GPU had no memory for the renderer
/// or for that draw: the window then stays on the CPU, and a retry starts.
fn takeOver(renderer: *Renderer, drawn: *const Scene) !bool {
    renderer.vulkan = renderer.takeBuilt() catch |err| return renderer.fallBack(err);
    const vulkan = &renderer.vulkan.?;
    renderer.drawFirst(vulkan, drawn) catch |err| {
        // Its swapchain goes with it, after which the surface takes buffers
        // in shared memory again.
        vulkan.deinit();
        renderer.vulkan = null;
        return renderer.fallBack(err);
    };
    renderer.stats = vulkan.stats;
    // From here on, so that what the first draw makes, whose refusal a
    // failed first draw covers, counts none.
    if (Injected.is_compiled) {
        vulkan.buffer_failures = &renderer.context.shared.injected.buffers;
        vulkan.swapchain_failures = &renderer.context.shared.injected.swapchains;
    }
    if (renderer.failures != 0) log.info("the GPU took a window over after {d} tries that it had no memory for", .{renderer.failures});
    if (renderer.stand_in.?.wake) |wake| vulkan.setWake(wake);
    renderer.stand_in.?.deinit(renderer.gpa);
    renderer.stand_in = null;
    zui.trace.mark("gpu/takeover-end");
    return true;
}

/// Draws all of `drawn` with `vulkan` at the window's size, after every
/// texel the atlases gained in the frames drawn on the CPU.
fn drawFirst(renderer: *Renderer, vulkan: *Vulkan, drawn: *const Scene) !void {
    // The window may have changed its size while the renderer was built.
    try vulkan.resize(renderer.size);
    const stand_in = &renderer.stand_in.?;
    if (stand_in.uploads.items.len == 0) {
        try vulkan.draw(drawn);
    } else {
        // The uploads kept stay those of the frames the CPU drew, should
        // the CPU draw this one after all.
        const kept = stand_in.uploads.items.len;
        const kept_bytes = stand_in.upload_bytes.items.len;
        defer {
            stand_in.uploads.shrinkRetainingCapacity(kept);
            stand_in.upload_bytes.shrinkRetainingCapacity(kept_bytes);
        }
        try stand_in.keepUploads(renderer.gpa, drawn);
        var all = drawn.*;
        all.uploads = stand_in.uploads;
        all.upload_bytes = stand_in.upload_bytes;
        try vulkan.draw(&all);
    }
    // A first frame that the GPU had no room for showed nothing, as one
    // that failed did, and the CPU's frames go on until a retry.
    if (vulkan.isHolding()) return error.OutOfDeviceMemory;
    if (renderer.context.shared.injected.take(.first_draws)) |err| return err;
}

/// Keeps the window on the CPU after the GPU had no memory for its Vulkan
/// renderer or for that renderer's first draw, and starts a retry. Returns
/// false, or `err` when waiting would not clear it.
fn fallBack(renderer: *Renderer, err: anytype) @TypeOf(err)!bool {
    try renderer.noteFailure(err);
    renderer.startRetry();
    return false;
}

/// Counts a build or first draw that the GPU had no memory for, or returns
/// `err` when it is another error, or what making the context met, which
/// the context keeps: no wait clears those.
fn noteFailure(renderer: *Renderer, err: anytype) @TypeOf(err)!void {
    switch (err) {
        error.OutOfDeviceMemory, error.OutOfMemory => if (!renderer.context.isMade()) return err,
        else => return err,
    }
    renderer.failures +|= 1;
    zui.trace.mark("gpu/fallback");
    const wait_ms = @divFloor(retryWait(renderer.context.first_retry, renderer.failures).nanoseconds, std.time.ns_per_ms);
    if (renderer.failures == 1) {
        log.warn("the GPU has no memory for a window's renderer ({t}), so the window draws on the CPU and tries again in {d} ms", .{ err, wait_ms });
    } else {
        log.debug("the GPU still has no memory for a window's renderer ({t}), try {d}, next in {d} ms", .{ err, renderer.failures, wait_ms });
    }
}

/// The Vulkan renderer the context's thread or a retry built, waiting for
/// it, or one made here when nothing else builds one.
fn takeBuilt(renderer: *Renderer) Context.BuildError!Vulkan {
    const build = renderer.build;
    renderer.build = .unstarted;
    renderer.retry_at = null;
    const built = &renderer.built;
    switch (build) {
        .unstarted, .here => {
            _ = try renderer.context.get();
            return buildVulkan(renderer.gpa, renderer.io, renderer.context.shared, renderer.surface, renderer.size);
        },
        .queued => {
            built.is_done.waitUncancelable(renderer.io);
            // The context's thread wakes the window under the mutex after it
            // set `is_done`, and is done with `built` once it lets go.
            const shared = renderer.context.shared;
            shared.mutex.lockUncancelable(renderer.io);
            shared.mutex.unlock(renderer.io);
        },
        .retrying => {
            // The task ends with the wake, after `is_done`.
            renderer.retry.?.await(renderer.io);
            renderer.retry = null;
        },
    }
    return built.vulkan;
}

/// Whether a draw since the last call committed the window's surface, on
/// the CPU or through a present of the Vulkan renderer.
pub fn takePresent(renderer: *Renderer) bool {
    const has_present = renderer.has_present;
    renderer.has_present = false;
    const vulkan = &(renderer.vulkan orelse return has_present);
    return vulkan.takePresent() or has_present;
}

pub fn takeMissedPresent(renderer: *Renderer) bool {
    const vulkan = &(renderer.vulkan orelse return false);
    return vulkan.takeMissedPresent();
}
