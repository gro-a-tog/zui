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
//! draws the whole scene, and the CPU's renderer and its buffer go.
//!
//! A wrapper that forwards to the renderer it holds once there is one, as
//! `std.testing.FailingAllocator` forwards to its `internal_allocator`
//! (std/testing/FailingAllocator.zig). A renderer built on the context's
//! thread is handed over through an `Io.Event`, as `std.Io.Event`
//! (std/Io.zig) releases what was written before its `set` to the thread
//! its `wait` returns on.

const Renderer = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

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
/// taken over or when there is none, as on a headless surface.
stand_in: ?StandIn,
/// Where the Vulkan renderer comes from, once the first frame drawn on the
/// CPU has asked for it. Only the loop's thread reads and writes it.
build: Build = .unstarted,
/// What the context's thread built, when `build` is `queued`.
built: Built = .{},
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

    pub const MakeError = @typeInfo(@typeInfo(@TypeOf(Vulkan.Context.initOptions)).@"fn".return_type.?).error_union.error_set;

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
    };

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

    /// Makes the Vulkan context, then the Vulkan renderer of each window
    /// that queued its build before, and then saves the pipelines it
    /// compiled to the pipeline cache's file.
    fn make(gpa: Allocator, io: Io, shared: *Shared) void {
        zui.trace.setThreadName("vulkan context");
        // Without the directory, which only memory running out takes away,
        // the cache lives in memory.
        const dir = Vulkan.PipelineCache.userDir(gpa) catch null;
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
            built.vulkan = if (shared.vulkan) |*made| Vulkan.init(gpa, io, made, built.surface, built.size) else |err| err;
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
            built.wake.notifyFn(built.wake, io);
        }
        if (!is_any_built) return;
        const context = if (shared.vulkan) |*made| made else |_| unreachable;
        context.savePipelineCache(io) catch |err| log.info("the pipeline cache is not saved: {t}", .{err});
        zui.trace.mark("build/saved");
    }
};

/// The CPU's renderer of a window's first frames, and what the Vulkan
/// renderer needs from it to take over.
const StandIn = struct {
    /// Null once the Vulkan renderer is taking over.
    software: ?Software,
    /// Shows what `software` drew on the window's surface, once the first
    /// frame has made it.
    image: ?Wayland.SharedImage = null,
    /// Wakes the window's loop once the Vulkan renderer is built. Without
    /// one nothing is drawn on the CPU, since nothing would ask for the
    /// frame that the GPU draws.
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
        if (stand_in.software) |*software| software.deinit();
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
    /// No frame has been drawn on the CPU yet.
    unstarted,
    /// The context's thread builds it once the context is made, in `built`.
    queued,
    /// The loop makes it in `takeOver`, once the context is made.
    here,
};

/// A window's Vulkan renderer, as the context's thread builds it.
const Built = struct {
    /// In `Context.Shared.builds` while `is_queued`. Both are the shared
    /// mutex's.
    node: std.DoublyLinkedList.Node = .{},
    is_queued: bool = false,
    /// What the renderer is built with, set when it is queued.
    surface: zui.backend.Surface = .headless,
    size: [2]u32 = .{ 0, 0 },
    wake: *zui.input.Wake = undefined,
    /// Set once `vulkan` holds the renderer, or the error that making it or
    /// the context met.
    is_done: Io.Event = .unset,
    vulkan: (Context.MakeError || InitError)!Vulkan = undefined,
    /// Whether `takeOver` took `vulkan`, which is then the renderer's.
    is_taken: bool = false,
};

/// Makes the Vulkan renderer at once on a headless surface, or when the
/// context is already up. Otherwise draws on the CPU until it is built,
/// from the first frame after `setWake`, which starts the context.
pub fn init(gpa: Allocator, io: Io, context: *Context, surface: zui.backend.Surface, size: [2]u32) !Renderer {
    var renderer: Renderer = .{ .gpa = gpa, .io = io, .context = context, .surface = surface, .size = size, .stand_in = null };
    switch (surface) {
        .wayland => if (!context.isDone()) {
            renderer.stand_in = .{ .software = try .init(gpa, io, .headless, size) };
            zui.trace.mark("software-init");
            return renderer;
        },
        .headless => {},
    }
    renderer.vulkan = try .init(gpa, io, try context.get(), surface, size);
    return renderer;
}

/// Takes the window's build out of the context's queue, or waits for the
/// context's thread to finish it when it has started.
pub fn deinit(renderer: *Renderer) void {
    if (renderer.build == .queued) {
        const built = &renderer.built;
        const shared = renderer.context.shared;
        shared.mutex.lockUncancelable(renderer.io);
        const was_queued = built.is_queued;
        if (was_queued) shared.builds.remove(&built.node);
        shared.mutex.unlock(renderer.io);
        if (!was_queued) {
            built.is_done.waitUncancelable(renderer.io);
            // The context's thread wakes the window under the mutex after
            // it set `is_done`.
            shared.mutex.lockUncancelable(renderer.io);
            shared.mutex.unlock(renderer.io);
            if (!built.is_taken) {
                if (built.vulkan) |*vulkan| vulkan.deinit() else |_| {}
            }
        }
    }
    if (renderer.stand_in) |*stand_in| stand_in.deinit(renderer.gpa);
    if (renderer.vulkan) |*vulkan| vulkan.deinit();
    renderer.* = undefined;
}

/// Hands the renderer the wake of its window's loop, so that frames before
/// the Vulkan renderer is built are drawn on the CPU, and the context's
/// thread can ask for the frame that the GPU draws. The app calls it
/// once the renderer is at the address it keeps, before the window's first
/// frame. `wake` outlives the renderer.
pub fn setWake(renderer: *Renderer, wake: *zui.input.Wake) void {
    const stand_in = &(renderer.stand_in orelse return);
    stand_in.wake = wake;
}

pub fn resize(renderer: *Renderer, size: [2]u32) !void {
    renderer.size = size;
    if (renderer.vulkan) |*vulkan| return vulkan.resize(size);
    if (renderer.stand_in) |*stand_in| {
        const software = &(stand_in.software orelse return);
        if (!std.mem.eql(u32, &software.size, &size)) try software.resize(size);
    }
}

/// Draws `drawn` with the Vulkan renderer, taking it over first when it has
/// been built since the last frame. Before that, draws it on the CPU
/// and shows it in the window.
pub fn draw(renderer: *Renderer, drawn: *const Scene) !void {
    if (renderer.vulkan) |*vulkan| {
        try vulkan.draw(drawn);
        renderer.stats = vulkan.stats;
        return;
    }
    const stand_in = &renderer.stand_in.?;
    if (stand_in.wake == null or stand_in.software == null or renderer.isBuilt()) return renderer.takeOver(drawn);
    const software = &stand_in.software.?;
    if (stand_in.image == null) {
        stand_in.image = Wayland.SharedImage.init(renderer.io, renderer.surface) catch |err| switch (err) {
            // Waiting for the GPU then is all there is to do.
            error.ShmUnsupported => return renderer.takeOver(drawn),
            error.OutOfMemory, error.NoSurface, error.ConnectionLost => |other| return other,
        };
        zui.trace.mark("shared-image");
    }
    try software.draw(drawn);
    if (stand_in.last == null) zui.trace.mark("software-draw");
    try stand_in.keepUploads(renderer.gpa, drawn);
    // A first frame shows on a surface that showed nothing.
    const whole = [1]zui.scene.PixelRect{.{ .w = software.size[0], .h = software.size[1] }};
    const changed = if (stand_in.last == null) &whole else drawn.damage.rects();
    try stand_in.image.?.show(software.pixels(), software.size, changed);
    zui.trace.frameMark();
    if (stand_in.last == null) zui.trace.mark("shown");
    stand_in.last = drawn;
    renderer.has_present = true;
    renderer.startBuild();
}

/// Whether the last frame was drawn on the CPU and the Vulkan renderer is
/// built, so that `redraw` draws it with the GPU. It does not wait.
pub fn needsRedraw(renderer: *Renderer) bool {
    const stand_in = &(renderer.stand_in orelse return false);
    return stand_in.last != null and renderer.isBuilt();
}

/// Draws the last frame again with the Vulkan renderer, which `needsRedraw`
/// said may. `drawn` is the scene of that frame, which the window hands
/// again with whatever it laid over the scene for the draw on the CPU laid
/// over it again, since it took that off after the draw.
pub fn redraw(renderer: *Renderer, drawn: *const Scene) !void {
    std.lang.assert(drawn == renderer.stand_in.?.last.?);
    return renderer.takeOver(drawn);
}

/// Queues the build of the Vulkan renderer at the renderer's size for the
/// context's thread, unless the context is made, and starts the context,
/// unless they have started.
fn startBuild(renderer: *Renderer) void {
    if (renderer.build != .unstarted) return;
    const shared = renderer.context.shared;
    const built = &renderer.built;
    shared.mutex.lockUncancelable(renderer.io);
    if (shared.is_made.isSet()) {
        renderer.build = .here;
    } else {
        renderer.build = .queued;
        built.surface = renderer.surface;
        built.size = renderer.size;
        built.wake = renderer.stand_in.?.wake.?;
        built.is_queued = true;
        shared.builds.append(&built.node);
    }
    shared.mutex.unlock(renderer.io);
    renderer.context.start();
}

/// Whether the Vulkan renderer is built, or failed to be, or can be made
/// here, so that `takeOver` takes over at once.
fn isBuilt(renderer: *const Renderer) bool {
    return switch (renderer.build) {
        .unstarted => false,
        .queued => !renderer.built.is_taken and renderer.built.is_done.isSet(),
        .here => renderer.context.isDone(),
    };
}

/// Takes over from the CPU with the Vulkan renderer that the context's
/// thread built, waiting for it, or makes one here, and draws all of
/// `drawn` with it, after every texel the atlases gained in the frames
/// drawn on the CPU. The CPU's renderer and its buffer go.
fn takeOver(renderer: *Renderer, drawn: *const Scene) !void {
    const gpa = renderer.gpa;
    const stand_in = &renderer.stand_in.?;
    // The CPU's image and atlases go first, and the window shows what the
    // compositor kept until the GPU's frame replaces it.
    if (stand_in.software) |*software| software.deinit();
    stand_in.software = null;
    renderer.vulkan = try renderer.takeBuilt();
    const vulkan = &renderer.vulkan.?;
    // The window may have changed its size while the context's thread
    // built it.
    try vulkan.resize(renderer.size);
    if (stand_in.uploads.items.len == 0) {
        try vulkan.draw(drawn);
    } else {
        try stand_in.keepUploads(gpa, drawn);
        var all = drawn.*;
        all.uploads = stand_in.uploads;
        all.upload_bytes = stand_in.upload_bytes;
        try vulkan.draw(&all);
    }
    renderer.stats = vulkan.stats;
    stand_in.deinit(gpa);
    renderer.stand_in = null;
    zui.trace.mark("gpu/takeover-end");
}

/// The Vulkan renderer the context's thread built, or one made here when
/// that thread builds none, or when what it built failed and this is
/// another try.
fn takeBuilt(renderer: *Renderer) !Vulkan {
    const built = &renderer.built;
    if (renderer.build != .queued or built.is_taken) {
        return .init(renderer.gpa, renderer.io, try renderer.context.get(), renderer.surface, renderer.size);
    }
    built.is_done.waitUncancelable(renderer.io);
    built.is_taken = true;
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
