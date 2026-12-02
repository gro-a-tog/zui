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
//! The Vulkan renderer is built on a task of the window's own, which starts
//! with the first frame drawn on the CPU and waits for the context. Its
//! pipelines need the swapchain's format, which the surface gives, and on
//! the first launch of a program whose shaders the driver has not compiled
//! they took 400 ms to make, which the window's loop spent unable to take a
//! click, a key or a resize (`.audit/probes/startup-stall/`). The task makes
//! them where the loop does not wait, and the context's pipeline cache,
//! which every zui program shares, spares a program the compile that
//! another program already did.
//!
//! The GPU takes over at the first frame after the task has built the
//! renderer. When nothing changes, the app's loop asks for that frame
//! itself: the task wakes the window's loop through the wake that `setWake`
//! handed over, and `needsRedraw` says that the last frame should be drawn
//! again. The Vulkan renderer then takes every texel the atlases gained so
//! far and draws the whole scene, and the CPU's renderer and its buffer go.
//!
//! A wrapper that forwards to the renderer it holds once there is one, as
//! `std.testing.FailingAllocator` forwards to its `internal_allocator`
//! (std/testing/FailingAllocator.zig). The tasks are started with
//! `io.async` and their results handed over through an `Io.Event`, as
//! `std.Io.Event` (std/Io.zig) releases what was written before its `set`
//! to the thread its `wait` returns on.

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
/// The task that builds the Vulkan renderer, from the first frame drawn on
/// the CPU until `deinit`.
build: ?Io.Future(Io.Cancelable!void) = null,
/// What the task built.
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

    /// What the task that makes the Vulkan context hands the windows. It
    /// stays at one address, since the app moves its context and the
    /// renderers point at the Vulkan context.
    const Shared = struct {
        /// Set once `vulkan` holds the Vulkan context, or the error that
        /// making it met.
        is_made: Io.Event = .unset,
        vulkan: MakeError!Vulkan.Context = undefined,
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

    fn make(gpa: Allocator, io: Io, shared: *Shared) void {
        // Without the directory, which only memory running out takes away,
        // the cache lives in memory.
        const dir = Vulkan.PipelineCache.userDir(gpa) catch null;
        defer if (dir) |owned| gpa.free(owned);
        shared.vulkan = Vulkan.Context.initOptions(gpa, io, .{ .pipeline_cache_dir = dir });
        shared.is_made.set(io);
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

/// What the task that builds the Vulkan renderer hands the window.
const Built = struct {
    /// Set once `vulkan` holds the renderer, or the error that making it or
    /// the context met.
    is_done: Io.Event = .unset,
    vulkan: (Context.MakeError || InitError)!Vulkan = undefined,
    /// Whether `takeOver` took `vulkan`, which is then the renderer's.
    is_taken: bool = false,
};

/// Makes the Vulkan renderer at once on a headless surface, or when the
/// context is already up. Otherwise draws on the CPU until it is built,
/// from the first frame after `setWake`, which starts the context and the
/// task that builds it.
pub fn init(gpa: Allocator, io: Io, context: *Context, surface: zui.backend.Surface, size: [2]u32) !Renderer {
    var renderer: Renderer = .{ .gpa = gpa, .io = io, .context = context, .surface = surface, .size = size, .stand_in = null };
    switch (surface) {
        .wayland => if (!context.isDone()) {
            renderer.stand_in = .{ .software = try .init(gpa, io, .headless, size) };
            return renderer;
        },
        .headless => {},
    }
    renderer.vulkan = try .init(gpa, io, try context.get(), surface, size);
    return renderer;
}

/// Stops the task that builds the Vulkan renderer, waiting for it when it
/// is past the point where it can stop.
pub fn deinit(renderer: *Renderer) void {
    if (renderer.build) |*task| {
        // It returns `error.Canceled` when it stopped, which was asked.
        task.cancel(renderer.io) catch {};
        const built = &renderer.built;
        if (!built.is_taken and built.is_done.isSet()) {
            if (built.vulkan) |*vulkan| vulkan.deinit() else |_| {}
        }
    }
    if (renderer.stand_in) |*stand_in| stand_in.deinit(renderer.gpa);
    if (renderer.vulkan) |*vulkan| vulkan.deinit();
    renderer.* = undefined;
}

/// Hands the renderer the wake of its window's loop, so that frames before
/// the Vulkan renderer is built are drawn on the CPU, and the task that
/// builds it can ask for the frame that the GPU draws. The app calls it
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

/// Draws `drawn` with the Vulkan renderer, taking it over first when the
/// task has built it since the last frame. Before that, draws it on the CPU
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
    }
    try software.draw(drawn);
    try stand_in.keepUploads(renderer.gpa, drawn);
    // A first frame shows on a surface that showed nothing.
    const whole = [1]zui.scene.PixelRect{.{ .w = software.size[0], .h = software.size[1] }};
    const changed = if (stand_in.last == null) &whole else drawn.damage.rects();
    try stand_in.image.?.show(software.pixels(), software.size, changed);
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
/// said may.
pub fn redraw(renderer: *Renderer) !void {
    return renderer.takeOver(renderer.stand_in.?.last.?);
}

/// Starts the context, and the task that builds the Vulkan renderer at the
/// renderer's size, unless they have started.
fn startBuild(renderer: *Renderer) void {
    if (renderer.build != null) return;
    renderer.context.start();
    renderer.build = renderer.io.async(buildVulkan, .{ renderer.gpa, renderer.io, renderer.context.shared, renderer.surface, renderer.size, &renderer.built, renderer.stand_in.?.wake.? });
}

/// Whether the task has built the Vulkan renderer, or failed to, so that
/// `takeOver` takes what it built at once.
fn isBuilt(renderer: *const Renderer) bool {
    return renderer.build != null and !renderer.built.is_taken and renderer.built.is_done.isSet();
}

/// The task that builds the Vulkan renderer: it waits for the Vulkan
/// context, makes the renderer, hands it over in `built` and wakes the
/// window's loop. The pipelines it compiled then go to the pipeline cache's
/// file, while the GPU takes over.
fn buildVulkan(gpa: Allocator, io: Io, shared: *Context.Shared, surface: zui.backend.Surface, size: [2]u32, built: *Built, wake: *zui.input.Wake) Io.Cancelable!void {
    try shared.is_made.wait(io);
    const context = if (shared.vulkan) |*made| made else |err| {
        built.vulkan = err;
        built.is_done.set(io);
        wake.notifyFn(wake, io);
        return;
    };
    built.vulkan = Vulkan.init(gpa, io, context, surface, size);
    const is_made = if (built.vulkan) |_| true else |_| false;
    built.is_done.set(io);
    wake.notifyFn(wake, io);
    if (!is_made) return;
    context.savePipelineCache(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => log.info("the pipeline cache is not saved: {t}", .{err}),
    };
}

/// Takes over from the CPU with the Vulkan renderer that the task built,
/// waiting for it, or makes one here when no task is building one, and
/// draws all of `drawn` with it, after every texel the atlases gained in
/// the frames drawn on the CPU. The CPU's renderer and its buffer go.
fn takeOver(renderer: *Renderer, drawn: *const Scene) !void {
    const gpa = renderer.gpa;
    const stand_in = &renderer.stand_in.?;
    // The CPU's image and atlases go first, and the window shows what the
    // compositor kept until the GPU's frame replaces it.
    if (stand_in.software) |*software| software.deinit();
    stand_in.software = null;
    renderer.vulkan = try renderer.takeBuilt();
    const vulkan = &renderer.vulkan.?;
    // The window may have changed its size while the task built it.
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
}

/// The Vulkan renderer the task built, or one made here when no task
/// builds one, or what the task built failed and this is another try.
fn takeBuilt(renderer: *Renderer) !Vulkan {
    const built = &renderer.built;
    if (renderer.build == null or built.is_taken) {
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
