//! The Vulkan renderer. It draws a `scene.Scene` as instanced rectangles,
//! into a window's swapchain or an image a test reads back. It draws only
//! the scene's damage into an image that keeps the last frame, copies a
//! segment again only when its `generation` changes, and records and
//! presents on a worker task, with two frames in flight.

const Renderer = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const zui = @import("zui");
const geometry = zui.geometry;
const scene = zui.scene;
const Outline = scene.Outline;
const space = zui.space;
const vk = @import("ffi/vk.zig");
pub const Context = @import("Context.zig");
pub const PipelineCache = @import("PipelineCache.zig");
const Effects = @import("Effects.zig");
const Video = @import("Video.zig");

/// The renderer draws only the scene's damage, so the core works it out.
pub const draws_damage = true;

const log = std.log.scoped(.vulkan);

gpa: Allocator,
/// What the worker runs on, and what its waits block through.
io: std.Io,
/// Where the instance and the device come from.
context: *Context,
/// The window's surface, or null when headless.
surface: ?vk.Surface,
/// The context's device.
device: vk.Device,
pool: vk.CommandPool,
setup: Setup,
sampler: vk.Sampler,
/// The `a8` and the `rgba8` atlas, in the order of `scene.AtlasFormat`.
atlases: [atlas_count]Atlas = @splat(.{}),
pipeline: vk.Pipeline,
/// The layers and pipelines of the effect groups, and what the layers keep.
effects: Effects,
/// What the last frame that draws planned, which the plan of the next compares
/// with, and what the frame being filled plans, which takes its place once the
/// frame is to draw. Only the caller's thread reads and writes them.
planned: Planned = .{},
planning: Planned = .{},
target: Target,
frames: [frame_count]Frame,
/// Counts draws, so that a slot can say which draw last looked at it.
draws: u32 = 0,
/// What the last draw did.
stats: Stats = .{},
/// The textures and the pipeline that draw the pictures of videos, which a
/// renderer that draws no video leaves empty.
video: Video = .{},
/// The task that records, submits and presents what `draw` hands it.
worker: Worker = .unstarted,
/// Guards `handed`, `finished` and `failure`, which `draw` and the worker
/// share.
lock: std.Io.Mutex = .init,
/// Signaled when `handed` grows.
handed_changed: std.Io.Condition = .init,
/// Signaled when `finished` grows.
finished_changed: std.Io.Condition = .init,
/// The frames handed to the worker, and the frames it finished, each
/// counted from the first and wrapping. Frame `n` is `frames[n % frame_count]`,
/// so the next draw records `frames[handed % frame_count]`.
handed: u32 = 0,
finished: u32 = 0,
/// The first error the worker met. Every later draw returns it, since the
/// frame that failed may have left a fence that is never signaled.
failure: ?vk.Error = null,
/// Whether the target's image holds the last frame, so that a frame needs
/// to draw only the damage. The worker reads and writes it, and the caller's
/// thread only once the worker has finished.
is_kept: bool = false,
/// The frame that the worker last submitted, whose timestamps and pixels
/// `gpuNanoseconds` and `pixelsDrawn` read. Null when it drew nothing.
submitted: ?*Frame = null,
/// Whether the next draw on a window presents even when its scene has no
/// damage, because the window shows nothing of the canvas: the swapchain is
/// new, or a frame before failed to reach the surface. Only the caller's
/// thread reads and writes it.
must_present: bool = false,
/// Whether a draw since the last `takePresent` handed the worker a frame to
/// present. Only the caller's thread reads and writes it.
has_present: bool = false,
/// How many frames that `draw` handed the worker to present failed to reach
/// the surface, counted from the first and wrapping. Guarded by `lock`.
misses: u32 = 0,
/// `misses` as the last draw saw it, and as the last `takeMissedPresent`
/// saw it. Only the caller's thread reads and writes them.
misses_drawn: u32 = 0,
misses_taken: u32 = 0,
/// The half-planes of the piece that `scene.emitContext` hands out, kept
/// for their capacity. Only the caller's thread uses it.
half_planes: std.ArrayList(space.HalfPlane) = .empty,
/// What the next frame's buffer of planes gets: for each run of a 3D
/// context, three rows of its map and its half-planes, as `planes` in
/// `shaders/record.vert` lays them out. Only the caller's thread uses it.
plane_vectors: std.ArrayList([4]f32) = .empty,
/// Where the chain of each curve of the scene that `draw` last placed
/// starts in `plane_vectors`, by the curve's index in `Scene.curves`. Only
/// the caller's thread uses it.
curve_cuts: std.ArrayList(Snapshot.Cuts) = .empty,
/// Whether the swapchain changed size or format since the effect groups'
/// layers were made, so that the next `draw` makes them again. Atomic, since
/// the worker may set it while the caller's thread plans.
is_effects_stale: std.atomic.Value(bool) = .init(false),
/// How many of the next images for the atlases, the layers and the videos'
/// textures fail with `error.OutOfDeviceMemory`, counted down from any thread,
/// as `std.testing.FailingAllocator` fails allocations. Null fails none.
image_failures: ?*std.atomic.Value(u32) = null,
/// The same for the swapchains that the renderer makes, the canvases made
/// with them, and the buffers that a draw grows or that a video stages its
/// pictures in.
swapchain_failures: ?*std.atomic.Value(u32) = null,
canvas_failures: ?*std.atomic.Value(u32) = null,
buffer_failures: ?*std.atomic.Value(u32) = null,
/// How many of the next acquires of a swapchain image find the surface out
/// of date. Only a test has it.
acquire_failures: if (builtin.is_test) ?*std.atomic.Value(u32) else void = if (builtin.is_test) null else {},
/// Where the worker stops before it submits a frame it recorded. Only a test
/// has it.
submit_gate: if (builtin.is_test) ?*Gate else void = if (builtin.is_test) null else {},
/// Whether a headless renderer presents and draws as one with a window's
/// surface does. Only a test has it.
is_as_shown: if (builtin.is_test) bool else void = if (builtin.is_test) false else {},
/// Set by the worker when the GPU had no room for the swapchain that it
/// made again for a surface out of date, so that the next draw makes the
/// window's swapchain on the caller's thread, which may hold the frame.
is_window_lost: std.atomic.Value(bool) = .init(false),
/// The draws that the GPU had no room for, which the renderer holds until
/// a try draws them.
held: Held = .{},
/// Wakes the window's loop once the wait for the next try is over, when
/// the app handed the renderer one with `setWake`.
wake: ?*zui.input.Wake = null,
/// The task that waits for the next try and then wakes the loop.
retry: ?std.Io.Future(void) = null,
/// How long the renderer waits before the first try after a draw that the
/// GPU had no room for, which doubles with each try that fails in a row,
/// up to 16 times this. A test makes it short or long. Aligned as a
/// pointer, for the reason `Held.retry_at` gives.
first_retry: std.Io.Duration align(@alignOf(usize)) = .fromMilliseconds(250),

/// What a frame planned of its effect groups.
const Planned = struct {
    /// The stamp of each group, by its segment and its open record, so that
    /// `draw` widens the damage of a group that will draw again.
    groups: std.ArrayList(Group) = .empty,
    /// Each backdrop that no group is around, where the frame keeps the picture
    /// of one, so that `draw` knows whether the texture of the backdrops holds it
    /// and whether what is behind it changed.
    backdrops: std.ArrayList(Backdrop) = .empty,

    const Group = struct { segment: u32, record: u32, stamp: u64, look: u64 };

    /// A backdrop's group, the stamp of how the filters of a kept one draw,
    /// `behindOf` it, and the pixels its filters read.
    const Backdrop = struct { segment: u32, record: u32, stamp: u64, behind: u64, reads: scene.PixelRect };

    fn deinit(planned: *Planned, gpa: Allocator) void {
        planned.groups.deinit(gpa);
        planned.backdrops.deinit(gpa);
    }

    fn clear(planned: *Planned) void {
        planned.groups.clearRetainingCapacity();
        planned.backdrops.clearRetainingCapacity();
    }
};

/// Whether the worker runs.
const Worker = union(enum) {
    /// No draw has started it yet.
    unstarted,
    /// `io` runs nothing concurrently, so `draw` records each frame itself.
    unavailable,
    running: std.Io.Future(std.Io.Cancelable!void),
};

/// What the draws that the GPU had no room for brought, which the core
/// forgets once `draw` returns: every texel they uploaded, in order, and
/// every pixel they changed. The next try draws them with its own scene,
/// so that the picture is the one the window declared once there is room.
/// The lists keep their capacity, as a frame's do.
const Held = struct {
    /// The tries in a row that the GPU had no room for, or zero when the
    /// renderer holds nothing.
    tries: u32 = 0,
    /// When the next try may come, once `tries` is not zero. Aligned as a
    /// pointer, not as its `i96`, so that the window holding the renderer
    /// keeps the alignment of its wake, from which `@fieldParentPtr` finds it.
    retry_at: std.Io.Clock.Timestamp align(@alignOf(usize)) = undefined,
    uploads: std.ArrayList(scene.AtlasUpload) = .empty,
    upload_bytes: std.ArrayList(u8) = .empty,
    damage: scene.Damage = .{},

    fn deinit(held: *Held, gpa: Allocator) void {
        held.uploads.deinit(gpa);
        held.upload_bytes.deinit(gpa);
        held.* = undefined;
    }

    /// Adds what `drawn` uploads and the pixels it changed. An upload to the
    /// place of one held takes that one's texels, so that an animated picture
    /// holds one frame however long the GPU stays full.
    fn keep(held: *Held, gpa: Allocator, drawn: *const scene.Scene) Allocator.Error!void {
        held.damage.addAll(&drawn.damage);
        for (drawn.uploads.items) |upload| {
            const texels = drawn.upload_bytes.items[upload.start..][0..texelBytes(upload)];
            if (held.findPlace(upload)) |kept| {
                @memcpy(held.upload_bytes.items[kept.start..][0..texels.len], texels);
                continue;
            }
            const start = std.math.cast(u32, held.upload_bytes.items.len) orelse return error.OutOfMemory;
            try held.uploads.ensureUnusedCapacity(gpa, 1);
            try held.upload_bytes.appendSlice(gpa, texels);
            var kept = upload;
            kept.start = start;
            held.uploads.appendAssumeCapacity(kept);
        }
    }

    /// The held upload to the very place of `upload`, unless an upload held
    /// after it reaches into that place, which `upload` would then draw
    /// under instead of over.
    fn findPlace(held: *const Held, upload: scene.AtlasUpload) ?scene.AtlasUpload {
        var index = held.uploads.items.len;
        while (index > 0) {
            index -= 1;
            const kept = held.uploads.items[index];
            if (kept.format != upload.format or kept.page != upload.page) continue;
            if (std.meta.eql(kept.rect, upload.rect)) return kept;
            const a = kept.rect;
            const b = upload.rect;
            if (a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h) return null;
        }
        return null;
    }

    /// Forgets what it held, once a try drew it.
    fn clear(held: *Held) void {
        held.tries = 0;
        held.uploads.clearRetainingCapacity();
        held.upload_bytes.clearRetainingCapacity();
        held.damage.clear();
    }
};

/// What one draw did, for a test or a benchmark to read.
pub const Stats = struct {
    /// The records the draw copied to memory the GPU reads. A segment that
    /// changed is copied by the next draw into each frame in flight, so
    /// twice in all.
    records_uploaded: usize = 0,
    /// Whether the draw kept the plan of its groups, its contexts and its
    /// curves, since the scene changed in what its records hold alone.
    is_kept: bool = false,
};

const frame_count = 2;

/// Holds a worker until a test lets it go on.
pub const Gate = struct {
    is_reached: std.Io.Event = .unset,
    is_open: std.Io.Event = .unset,

    fn pass(gate: *Gate, io: std.Io) void {
        gate.is_reached.set(io);
        gate.is_open.waitUncancelable(io);
    }
};
const atlas_count = @typeInfo(scene.AtlasFormat).@"enum".field_names.len;
/// The format of each atlas's texture, in the order of `scene.AtlasFormat`.
const atlas_formats = [atlas_count]vk.Format{ .r8_unorm, .r8g8b8a8_unorm };

/// The texture of one atlas: an array texture as wide as a page, of the
/// pages the uploads reached, each with the rows they reached on any page.
/// No image before the first upload of its format, while the pipeline reads
/// `Effects.blank` in its place.
const Atlas = struct {
    image: ?vk.Image = null,
    pages: u32 = 0,
    rows: u32 = 0,

    /// The rows an atlas starts with. A window's text takes a few shelves
    /// of a page, so an eighth of one holds it in 512 KiB of `a8`, and the
    /// rows double from there.
    const first_rows = scene.atlas_page_size / 8;

    /// The pages and the rows to make the atlas with so that it holds
    /// `pages` pages and `rows` rows of each, or null when it does.
    fn growthTo(atlas: Atlas, pages: u32, rows: u32) ?[2]u32 {
        if (pages <= atlas.pages and rows <= atlas.rows) return null;
        const grown_rows = if (rows <= atlas.rows) atlas.rows else @min(scene.atlas_page_size, std.math.ceilPowerOfTwoAssert(u32, @max(rows, first_rows)));
        return .{ @max(pages, atlas.pages), grown_rows };
    }
};

/// What an atlas held before `draw` made it again larger for a frame, which
/// the frame copies into the new image after it clears it.
const Growth = struct {
    /// Null for an atlas that had no image.
    old: ?vk.Image,
    pages: u32,
    rows: u32,
};

const vertex_shader: [@embedFile("record.vert.spv").len]u8 align(4) = @embedFile("record.vert.spv").*;
const fragment_shader: [@embedFile("record.frag.spv").len]u8 align(4) = @embedFile("record.frag.spv").*;

/// The SPIR-V that the renderer makes its pipelines from.
pub const shaders: []const []const u8 = &.{ &vertex_shader, &fragment_shader };

/// How the fields of a `scene.Record` reach the vertex shader.
const attributes = [_]vk.Pipeline.Attribute{
    .{ .location = 0, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(scene.Record, "rect") },
    .{ .location = 1, .format = .r16g16b16a16_uint, .offset = @offsetOf(scene.Record, "a") },
    .{ .location = 2, .format = .r16g16b16a16_uint, .offset = @offsetOf(scene.Record, "b") },
    .{ .location = 3, .format = .r8g8b8a8_unorm, .offset = @offsetOf(scene.Record, "color") },
    .{ .location = 4, .format = .r8g8b8a8_unorm, .offset = @offsetOf(scene.Record, "border_color") },
    .{ .location = 5, .format = .r8_uint, .offset = @offsetOf(scene.Record, "kind") },
    .{ .location = 6, .format = .r16_uint, .offset = @offsetOf(scene.Record, "page") },
    .{ .location = 7, .format = .r8g8b8a8_unorm, .offset = @offsetOf(scene.Record, "end_color") },
    .{ .location = 8, .format = .r8_uint, .offset = @offsetOf(scene.Record, "padding") },
};

/// What the vertex stage reads for one draw item, laid out as the `Frame`
/// block of `shaders/record.vert`.
const PushConstants = extern struct {
    /// The target's size in logical pixels.
    viewport: geometry.Size,
    /// Added to every record's rectangle, or for a run of a 3D context to
    /// that of each letter.
    offset: geometry.Point,
    /// Device pixels for each logical pixel.
    scale: f32,
    /// Multiplies the alpha of every record.
    opacity: f32,
    /// For a run of a 3D context, where its map starts in the frame's
    /// buffer of planes, and how many half-planes follow. The map names the
    /// curves of the rounded clips that cut the run. For a flat draw,
    /// where the curves of the rounded clips that cut it start there, and
    /// how many there are, which are zero where none cuts.
    plane: u32 = 0,
    half_planes: u32 = 0,
};

comptime {
    assert(@sizeOf(PushConstants) == 32);
    assert(@offsetOf(scene.Record, "b") == 24);
    assert(@offsetOf(scene.Record, "border_color") == 36);
    zui.backend.checkRenderer(Renderer);
}

/// One command buffer for work outside a frame, which its caller waits for.
const Setup = struct {
    commands: vk.CommandBuffer,
    finished: vk.Fence,

    fn init(device: vk.Device, pool: vk.CommandPool) !Setup {
        const commands = try pool.allocate(device);
        return .{ .commands = commands, .finished = try device.createFence() };
    }

    fn deinit(setup: *Setup, device: vk.Device) void {
        device.destroyFence(setup.finished);
        setup.* = undefined;
    }

    fn begin(setup: Setup) !vk.CommandBuffer {
        try setup.commands.begin();
        return setup.commands;
    }

    /// Submits what was recorded since `begin` and blocks until the GPU has
    /// finished it.
    fn finish(setup: Setup, context: *Context, io: std.Io) !void {
        try setup.commands.end();
        try context.device.resetFence(setup.finished);
        try context.submit(io, setup.commands, .{ .fence = setup.finished });
        try context.device.waitForFence(setup.finished);
    }
};

/// What one frame owns while the GPU may still be reading it.
const Frame = struct {
    commands: vk.CommandBuffer,
    /// Signaled when the GPU has finished the frame.
    finished: vk.Fence,
    /// Signaled when the swapchain image the frame draws into may be written.
    acquired: vk.Semaphore,
    /// The records of every segment the frame holds a copy of, each in a run
    /// of its own that `slots` says.
    instances: vk.Buffer,
    /// Where each segment's copy is in `instances`, by the segment's index.
    slots: std.ArrayList(Slot) = .empty,
    /// The records `instances` holds runs for. Past it the buffer is free.
    used: u32 = 0,
    /// Atlas texels on their way to the textures.
    staging: vk.Buffer,
    /// The maps and the half-planes of the runs of 3D contexts the frame
    /// draws, as `plane_vectors` laid them out.
    planes: vk.Buffer,
    /// The pipeline's descriptor set that holds `planes`.
    set: u32,
    /// The effect groups the frame draws, and the passes of their steps.
    plan: Effects.Plan = .{},
    passes: vk.Buffer,
    /// What the worker records the frame from.
    snapshot: Snapshot = .{},
    /// What the contexts, the plan and the curves were worked out for.
    arranged: Arranged = .{},
    /// The videos the frame draws, and the pictures on their way to their
    /// textures.
    video: Video.Frame = .{},
    /// When the GPU started and finished the frame.
    timestamps: vk.Timestamps,
    /// The device pixels the frame drew: the damage, or all of the target
    /// when its image held nothing to keep.
    pixels_drawn: u64 = 0,
    /// The pixels the passes of its backdrop filters drew, in the layers
    /// and in the texture of the backdrops.
    pixels_filtered: u64 = 0,
    /// The pixels the frame draws of the layers of the effect groups, which
    /// `pixelsLayered` returns.
    pixels_layered: u64 = 0,
    /// What the frame draws of the target, which `pixels_drawn` counts.
    drawing: scene.Damage = .{},
    /// For each atlas that `draw` made again for the frame, what it held,
    /// which the frame copies into the new image after it clears it.
    growths: [atlas_count]?Growth = @splat(null),
    /// Each layer, by `Effects.Layer`, that `draw` made for the frame, which
    /// the frame clears before anything draws into it.
    fresh_layers: [4]bool = @splat(false),
    /// Whether `growths` or `fresh_layers` holds anything.
    has_fresh: bool = false,
    /// The atlases the frame copied from, which go once the GPU has
    /// finished it.
    retired: [atlas_count]?vk.Image = @splat(null),

    /// What decides where a frame draws, apart from the records. Two frames
    /// with one arrangement of a scene differ in what records hold alone.
    const Arranged = struct { arrangement: u32 = 0, size: [2]u32 = @splat(0), largest: u32 = 0 };

    /// The copy of one segment.
    const Slot = struct {
        /// The run of `instances` the copy occupies, in records.
        first: u32 = 0,
        capacity: u32 = 0,
        /// What the segment held when it was copied.
        len: u32 = 0,
        generation: u32 = 0,
        is_copied: bool = false,
        /// The draw that last looked at the slot, so that a segment with
        /// many items is looked at once.
        draw: u32 = 0,
    };

    const initial_record_capacity = 1024;
    const initial_staging_capacity = 64 * 1024;
    /// Enough for a context of a few dozen planes. A frame with none still
    /// binds the buffer, which the shaders declare.
    const initial_plane_capacity = 4 * 1024;

    fn init(device: vk.Device, pool: vk.CommandPool, set: u32) !Frame {
        const commands = try pool.allocate(device);
        const finished = try device.createFence();
        errdefer device.destroyFence(finished);
        const acquired = try device.createSemaphore();
        errdefer device.destroySemaphore(acquired);
        var instances: vk.Buffer = try .init(device, initial_record_capacity * @sizeOf(scene.Record), .vertex);
        errdefer instances.deinit(device);
        var staging: vk.Buffer = try .init(device, initial_staging_capacity, .transfer_source);
        errdefer staging.deinit(device);
        var planes: vk.Buffer = try .init(device, initial_plane_capacity, .storage);
        errdefer planes.deinit(device);
        var passes: vk.Buffer = try .init(device, 64 * @sizeOf(Effects.Pass), .vertex);
        errdefer passes.deinit(device);
        const timestamps: vk.Timestamps = try .init(device);
        return .{
            .commands = commands,
            .finished = finished,
            .acquired = acquired,
            .instances = instances,
            .staging = staging,
            .planes = planes,
            .set = set,
            .passes = passes,
            .timestamps = timestamps,
        };
    }

    /// Destroys the atlases the frame copied from. The GPU must have
    /// finished the frame.
    fn releaseRetired(frame: *Frame, device: vk.Device) void {
        for (&frame.retired) |*retired| {
            if (retired.*) |*image| image.deinit(device);
            retired.* = null;
        }
    }

    fn deinit(frame: *Frame, gpa: Allocator, device: vk.Device) void {
        frame.releaseRetired(device);
        for (&frame.growths) |*growth| {
            if (growth.*) |*pending| if (pending.old) |*old| old.deinit(device);
        }
        frame.snapshot.deinit(gpa);
        frame.video.deinit(gpa, device);
        frame.plan.deinit(gpa);
        frame.passes.deinit(device);
        frame.slots.deinit(gpa);
        frame.timestamps.deinit(device);
        frame.planes.deinit(device);
        frame.staging.deinit(device);
        frame.instances.deinit(device);
        device.destroySemaphore(frame.acquired);
        device.destroyFence(frame.finished);
        frame.* = undefined;
    }
};

/// What recording a frame reads of the scene, copied by `draw`, so that the
/// core may rewrite the scene while the worker records.
const Snapshot = struct {
    scale: f32 = 1,
    background: geometry.Color = .transparent,
    /// The device pixels that changed since the frame before.
    damage: scene.Damage = .{},
    /// Whether the frame goes to the window's surface. `draw` decides it on
    /// the caller's thread, which then knows whether a present will commit
    /// the surface, and the worker presents exactly the frames it says.
    presents: bool = false,
    items: std.ArrayList(scene.DrawItem) = .empty,
    /// The bounds of each item's segment, by the item's index, which say
    /// what of the target the item can reach.
    bounds: std.ArrayList(geometry.Rect) = .empty,
    placements: std.ArrayList(scene.Placement) = .empty,
    /// Where each upload goes in an atlas. `draw` has already copied the
    /// texels to the frame's staging buffer, so `start` is not read.
    uploads: std.ArrayList(scene.AtlasUpload) = .empty,
    /// The 3D contexts the items draw, in the order of the items, and in
    /// the order of their records within one item.
    contexts: std.ArrayList(ContextDraw) = .empty,
    /// The runs of records the contexts draw through their planes, each
    /// context's back to front.
    runs: std.ArrayList(PlaneDraw) = .empty,
    /// The curves that cut each placement, by its index, as `Cuts` says.
    /// Empty in a frame of a scene that has no rounded clip, and a
    /// placement past its end has none.
    placement_cuts: std.ArrayList(Cuts) = .empty,
    /// The curves that cut each run of the plan that draws into a group's
    /// texture or mask, by run, moved to the group's home, then those that cut
    /// each group's composite, by group, moved to the home around it. Empty
    /// where `placement_cuts` is, and in a frame with no group.
    run_cuts: std.ArrayList(Cuts) = .empty,
    composite_cuts: std.ArrayList(Cuts) = .empty,

    /// The curves of rounded clips that cut a draw: `len` of them from
    /// `first` in the frame's buffer of planes, innermost first, three
    /// vectors each, as `clipCoverage` in `shaders/record.frag` reads them.
    const Cuts = struct { first: u32 = 0, len: u32 = 0 };

    fn cutsOf(snapshot: *const Snapshot, placement: u32) Cuts {
        const cuts = snapshot.placement_cuts.items;
        return if (placement < cuts.len) cuts[placement] else .{};
    }

    /// The curves that cut run `run` of the frame's plan.
    fn runCutsOf(snapshot: *const Snapshot, run: usize) Cuts {
        const cuts = snapshot.run_cuts.items;
        return if (run < cuts.len) cuts[run] else .{};
    }

    /// The curves that cut the composite of group `group` of the frame's
    /// plan.
    fn compositeCutsOf(snapshot: *const Snapshot, group: u32) Cuts {
        const cuts = snapshot.composite_cuts.items;
        return if (group < cuts.len) cuts[group] else .{};
    }

    /// A 3D context, which an item draws in place of the record that
    /// stands for it.
    const ContextDraw = struct {
        /// The item, by its index in `items`, and the record, by its index
        /// in the item's segment.
        item: u32,
        record: u32,
        /// Its runs, from `first_run` up to `end_run` in `runs`.
        first_run: u32,
        end_run: u32,
        /// A rectangle that holds what it draws, in window coordinates.
        box: geometry.Rect,
        /// For the record of a video, which is listed here to draw in its
        /// place among the records as a context does, its draw among the
        /// frame's. It has no runs.
        video: u32 = Video.none,
    };

    /// A run of one segment's records, drawn through the map that `plane`
    /// names and cut by the half-planes after it. A run of no records is a
    /// video, whose `first` is its draw among the frame's, or `Video.none`.
    const PlaneDraw = struct {
        segment: u32,
        first: u32,
        len: u32,
        /// Where the map starts in the frame's buffer of planes, and how
        /// many half-planes follow it.
        plane: u32,
        half_planes: u32,
        /// Multiplies the alpha of every record, with the placement's.
        opacity: f32,
        /// What to add to the place of each letter among the records.
        letter_shift: geometry.Point,
    };

    /// Copies what recording reads of `drawn`, keeping the lists' memory.
    fn copy(snapshot: *Snapshot, gpa: Allocator, drawn: *const scene.Scene) Allocator.Error!void {
        snapshot.scale = drawn.scale;
        snapshot.background = drawn.background;
        snapshot.damage = drawn.damage;
        snapshot.items.clearRetainingCapacity();
        try snapshot.items.appendSlice(gpa, drawn.items.items);
        snapshot.bounds.clearRetainingCapacity();
        try snapshot.bounds.ensureTotalCapacity(gpa, drawn.items.items.len);
        for (drawn.items.items) |item| snapshot.bounds.appendAssumeCapacity(drawn.segments.items[item.segment].bounds);
        snapshot.placements.clearRetainingCapacity();
        try snapshot.placements.appendSlice(gpa, drawn.placements.items);
        snapshot.uploads.clearRetainingCapacity();
        try snapshot.uploads.appendSlice(gpa, drawn.uploads.items);
    }

    fn deinit(snapshot: *Snapshot, gpa: Allocator) void {
        snapshot.items.deinit(gpa);
        snapshot.bounds.deinit(gpa);
        snapshot.placements.deinit(gpa);
        snapshot.uploads.deinit(gpa);
        snapshot.contexts.deinit(gpa);
        snapshot.runs.deinit(gpa);
        snapshot.placement_cuts.deinit(gpa);
        snapshot.run_cuts.deinit(gpa);
        snapshot.composite_cuts.deinit(gpa);
        snapshot.* = undefined;
    }
};

/// Replaces `buffer` with a larger one when it holds fewer than `size` bytes,
/// or leaves it as it was when the GPU has no room for one. The old contents
/// are not kept. The GPU must have finished with the buffer.
fn ensureCapacity(renderer: *const Renderer, buffer: *vk.Buffer, size: usize, usage: vk.Buffer.Usage) vk.Error!void {
    if (buffer.bytes.len >= size) return;
    if (vk.takeRefusal(renderer.buffer_failures)) return error.OutOfDeviceMemory;
    var larger: vk.Buffer = try .init(renderer.device, std.ArrayList(u8).growCapacity(size), usage);
    larger.generation = buffer.generation +% 1;
    buffer.deinit(renderer.device);
    buffer.* = larger;
}

/// An image of the renderer's own to draw into, and where to read it back.
const Headless = struct {
    image: vk.Image,
    readback: vk.Buffer,
    size: [2]u32,

    const format: vk.Format = .r8g8b8a8_unorm;
    const bytes_per_pixel = 4;

    /// The image starts transparent and readable, so `readPixels` is valid
    /// before the first draw.
    fn init(context: *Context, io: std.Io, setup: Setup, requested: [2]u32) !Headless {
        const device = context.device;
        // Vulkan has no image without pixels.
        const size: [2]u32 = .{ @max(requested[0], 1), @max(requested[1], 1) };
        var image: vk.Image = try .init(device, .{
            .format = format,
            .size = size,
            .usage = .{ .color_attachment = true, .transfer_source = true, .transfer_destination = true },
        });
        errdefer image.deinit(device);
        var readback: vk.Buffer = try .init(device, @as(usize, size[0]) * size[1] * bytes_per_pixel, .transfer_destination);
        errdefer readback.deinit(device);

        const commands = try setup.begin();
        commands.transition(image.view, .undefined, .transfer_destination);
        commands.clear(image.view, @splat(0));
        commands.transition(image.view, .transfer_destination, .transfer_source);
        try setup.finish(context, io);
        return .{ .image = image, .readback = readback, .size = size };
    }

    fn deinit(headless: *Headless, device: vk.Device) void {
        headless.readback.deinit(device);
        headless.image.deinit(device);
        headless.* = undefined;
    }
};

/// A window's swapchain, and the image the renderer draws into.
const Window = struct {
    swapchain: vk.Swapchain,
    /// One for each swapchain image, signaled when the image is ready to
    /// present.
    rendered: []vk.Semaphore,
    /// What the renderer draws into. It keeps the last frame, and each frame
    /// copies from it to the swapchain image it presents.
    canvas: vk.Image,
    /// The pixels each swapchain image lacks of the canvas, by the image's
    /// index. Null for an image that holds nothing of it yet.
    stale: []?scene.Damage,

    /// Makes the swapchain of `renderer`'s surface, which retires `old`'s
    /// even when it fails, and the canvas, or refuses one as
    /// `swapchain_failures` and `canvas_failures` say.
    fn init(renderer: *const Renderer, size: [2]u32, old: ?*const Window) !Window {
        const gpa = renderer.gpa;
        const device = renderer.device;
        var swapchain: vk.Swapchain = try .init(gpa, device, renderer.surface.?, size, if (old) |window| &window.swapchain else null);
        errdefer swapchain.deinit(gpa, device);
        // Made first, so that a refusal retires the old one as a real one does.
        if (vk.takeRefusal(renderer.swapchain_failures)) return error.OutOfDeviceMemory;
        const rendered = try gpa.alloc(vk.Semaphore, swapchain.views.len);
        errdefer gpa.free(rendered);
        var created: usize = 0;
        errdefer for (rendered[0..created]) |semaphore| device.destroySemaphore(semaphore);
        for (rendered) |*semaphore| {
            semaphore.* = try device.createSemaphore();
            created += 1;
        }
        if (vk.takeRefusal(renderer.canvas_failures)) return error.OutOfDeviceMemory;
        var canvas: vk.Image = try .init(device, .{
            .format = swapchain.format,
            .size = swapchain.size,
            .usage = .{ .color_attachment = true, .transfer_source = true },
        });
        errdefer canvas.deinit(device);
        const stale = try gpa.alloc(?scene.Damage, swapchain.views.len);
        @memset(stale, null);
        return .{ .swapchain = swapchain, .rendered = rendered, .canvas = canvas, .stale = stale };
    }

    fn deinit(window: *Window, gpa: Allocator, device: vk.Device) void {
        gpa.free(window.stale);
        window.canvas.deinit(device);
        for (window.rendered) |semaphore| device.destroySemaphore(semaphore);
        gpa.free(window.rendered);
        window.swapchain.deinit(gpa, device);
        window.* = undefined;
    }
};

/// A window's target before the first draw, which makes its swapchain on
/// the thread that draws. A driver with explicit sync ties the surface to
/// the swapchain when it is made, and the compositor then refuses the
/// shared-memory buffers the native renderer still shows meanwhile, and
/// ends the connection.
const Unshown = struct {
    /// The format the swapchain will have, which the pipelines are made for.
    format: vk.Format,
    size: [2]u32,
};

const Target = union(enum) {
    headless: Headless,
    window: Window,
    unshown: Unshown,

    fn format(target: Target) vk.Format {
        return switch (target) {
            .headless => Headless.format,
            .window => |window| window.swapchain.format,
            .unshown => |unshown| unshown.format,
        };
    }

    /// The image a frame draws into, which keeps the last frame. A window's
    /// has one once the first draw made the swapchain.
    fn canvas(target: Target) vk.ImageView {
        return switch (target) {
            .headless => |headless| headless.image.view,
            .window => |window| window.canvas.view,
            .unshown => unreachable,
        };
    }

    /// The size of `canvas` in device pixels.
    fn size(target: Target) [2]u32 {
        return switch (target) {
            .headless => |headless| headless.size,
            .window => |window| window.swapchain.size,
            .unshown => |unshown| unshown.size,
        };
    }

    fn deinit(target: *Target, gpa: Allocator, device: vk.Device) void {
        switch (target.*) {
            .headless => |*headless| headless.deinit(device),
            .window => |*window| window.deinit(gpa, device),
            .unshown => {},
        }
    }
};

/// Creates a renderer that draws on `surface`, `size` device pixels large,
/// with `context`, which outlives it and keeps its address. Renderers of one
/// context may draw from threads of their own. The renderer keeps its
/// address from its first draw until `deinit`, since its worker points at
/// it, and the worker makes the swapchain again with `gpa`, which must then
/// be threadsafe. A surface the device cannot present to fails with
/// `error.NoSuitableDevice`.
pub fn init(gpa: Allocator, io: std.Io, context: *Context, surface: zui.backend.Surface, size: [2]u32) !Renderer {
    const device = context.device;

    const window_surface: ?vk.Surface = switch (surface) {
        .headless => null,
        .wayland => |wayland| created: {
            if (!context.can_present) return error.NoSuitableDevice;
            const created = try context.instance.createWaylandSurface(wayland.display, wayland.surface);
            errdefer context.instance.destroySurface(created);
            if (!try device.canPresent(created)) return error.NoSuitableDevice;
            break :created created;
        },
    };
    errdefer if (window_surface) |created| context.instance.destroySurface(created);

    var pool: vk.CommandPool = try .init(device);
    errdefer pool.deinit(device);
    var setup: Setup = try .init(device, pool);
    errdefer setup.deinit(device);

    var target: Target = switch (surface) {
        .headless => .{ .headless = try .init(context, io, setup, size) },
        .wayland => .{ .unshown = .{ .format = try vk.Swapchain.formatOf(device, window_surface.?), .size = size } },
    };
    errdefer target.deinit(gpa, device);
    // Start-up traces time the pipelines from this mark.
    zui.trace.mark("build/surface-swapchain");

    const sampler = try device.createSampler();
    errdefer device.destroySampler(sampler);

    // The atlases are made by the first draw that uploads to them.
    const atlases: [atlas_count]Atlas = @splat(.{});
    // The driver takes most of a second to compile the pipelines one after
    // another. So where the cache has none, two tasks compile those of the
    // records into it while this thread makes those of the effect groups.
    // `createPipeline` then takes them from there.
    const is_cold = context.pipeline_cache.isCold(io);
    var flat = if (is_cold) io.async(warmPipeline, .{ context, target.format(), .flat }) else null;
    defer if (flat) |*task| task.await(io);
    var projective = if (is_cold) io.async(warmPipeline, .{ context, target.format(), .projective }) else null;
    defer if (projective) |*task| task.await(io);

    const commands = try setup.begin();
    var effects: Effects = try .init(device, commands, target.format(), target.size(), effectOptions(context, sampler));
    errdefer effects.deinit(gpa, device);
    zui.trace.mark("build/effects-pipelines");
    try setup.finish(context, io);
    zui.trace.mark("build/setup");

    if (flat) |*task| task.await(io);
    if (projective) |*task| task.await(io);
    var pipeline = try createPipeline(context, target.format(), atlases, sampler, effects.blank);
    errdefer pipeline.deinit(device);
    zui.trace.mark("build/record-pipeline");

    var frames: [frame_count]Frame = undefined;
    var frames_created: usize = 0;
    errdefer for (frames[0..frames_created]) |*frame| frame.deinit(gpa, device);
    for (&frames, 0..) |*frame, index| {
        frame.* = try .init(device, pool, @intCast(index));
        frames_created += 1;
    }
    nameObjects(context, pipeline, &frames, target);

    return .{
        .gpa = gpa,
        .io = io,
        .context = context,
        .surface = window_surface,
        .device = device,
        .pool = pool,
        .setup = setup,
        .sampler = sampler,
        .pipeline = pipeline,
        .effects = effects,
        .target = target,
        .frames = frames,
        .must_present = window_surface != null,
    };
}

/// Names what `init` made, for a RenderDoc capture and the validation
/// layer's messages. A buffer that a frame grows later goes unnamed, and
/// `growAtlases` names an atlas when it makes one.
fn nameObjects(context: *Context, pipeline: vk.Pipeline, frames: *const [frame_count]Frame, target: Target) void {
    const names = context.names;
    if (!names.isActive()) return;
    const device = context.device;
    names.name(device, pipeline, "zui record pipeline", .{});
    if (target != .unshown) names.name(device, target.canvas(), "zui canvas", .{});
    for (frames, 0..) |frame, index| {
        names.name(device, frame.commands, "zui frame {d} commands", .{index});
        names.name(device, frame.instances, "zui frame {d} records", .{index});
        names.name(device, frame.staging, "zui frame {d} uploads", .{index});
    }
}

/// Stops the worker once it has finished the frames it was handed, and
/// destroys what the renderer made.
pub fn deinit(renderer: *Renderer) void {
    if (renderer.retry) |*retry| retry.cancel(renderer.io);
    switch (renderer.worker) {
        // The worker returns `error.Canceled`, which is what was asked.
        .running => |*future| future.cancel(renderer.io) catch {},
        .unstarted, .unavailable => {},
    }
    const device = renderer.device;
    renderer.context.waitIdle(renderer.io);
    // Before the frames, whose holds keep a decoder's images, which the
    // views are of.
    renderer.video.deinit(renderer.gpa, device);
    for (&renderer.frames) |*frame| frame.deinit(renderer.gpa, device);
    renderer.pipeline.deinit(device);
    renderer.effects.deinit(renderer.gpa, device);
    renderer.planned.deinit(renderer.gpa);
    renderer.planning.deinit(renderer.gpa);
    for (&renderer.atlases) |*atlas| if (atlas.image) |*image| image.deinit(device);
    device.destroySampler(renderer.sampler);
    renderer.target.deinit(renderer.gpa, device);
    renderer.setup.deinit(device);
    renderer.pool.deinit(device);
    if (renderer.surface) |surface| renderer.context.instance.destroySurface(surface);
    renderer.half_planes.deinit(renderer.gpa);
    renderer.curve_cuts.deinit(renderer.gpa);
    renderer.plane_vectors.deinit(renderer.gpa);
    renderer.held.deinit(renderer.gpa);
    renderer.* = undefined;
}

/// The renderer's pipeline, which reads the atlases, and in place of the
/// layers of the effect groups, which only their passes read, `blank`, as
/// it does in place of an atlas that has no image yet.
fn createPipeline(context: *Context, target_format: vk.Format, atlases: [atlas_count]Atlas, sampler: vk.Sampler, blank: vk.Image) !vk.Pipeline {
    var textures: [4]vk.Pipeline.Texture = undefined;
    for (textures[0..atlas_count], atlases) |*texture, atlas| {
        texture.* = .{ .view = if (atlas.image) |image| image.view else blank.view, .sampler = sampler };
    }
    for (textures[atlas_count..]) |*texture| texture.* = .{ .view = blank.view, .sampler = sampler };
    return .init(context.device, pipelineOptions(context, target_format, &textures));
}

/// Compiles a variant of the records' pipeline into the context's pipeline
/// cache, for a `createPipeline` that comes after.
fn warmPipeline(context: *Context, target_format: vk.Format, variant: vk.Pipeline.Variant) void {
    // The driver compiles for how many textures there are, and reads none.
    const textures: [4]vk.Pipeline.Texture = undefined;
    vk.Pipeline.warm(context.device, pipelineOptions(context, target_format, &textures), variant);
}

fn pipelineOptions(context: *Context, target_format: vk.Format, textures: *const [4]vk.Pipeline.Texture) vk.Pipeline.Options {
    return .{
        .vertex = &vertex_shader,
        .fragment = &fragment_shader,
        .stride = @sizeOf(scene.Record),
        .attributes = &attributes,
        .push_constant_size = @sizeOf(PushConstants),
        .textures = textures,
        .sets = frame_count,
        .target_format = target_format,
        .cache = context.pipeline_cache.cache,
    };
}

/// What the effect groups' pipelines are made from: the renderer's shaders
/// and records, and the context's pipeline cache.
fn effectOptions(context: *Context, sampler: vk.Sampler) Effects.Options {
    return .{
        .vertex = &vertex_shader,
        .fragment = &fragment_shader,
        .stride = @sizeOf(scene.Record),
        .attributes = &attributes,
        .push_constant_size = @sizeOf(PushConstants),
        .sampler = sampler,
        .sets = frame_count,
        .cache = context.pipeline_cache.cache,
    };
}

/// Forgets the layers of the effect groups, which the next frame with a
/// group makes for the target as it is, and makes their pipelines again for
/// its format. The GPU must have finished every frame.
fn resizeEffects(renderer: *Renderer) !void {
    try renderer.effects.resize(renderer.device, renderer.target.format(), renderer.target.size(), effectOptions(renderer.context, renderer.sampler));
}

/// Makes the target `size` device pixels large once the worker is done with
/// it. What it showed is gone until the next draw. Without room for a
/// window's new swapchain or canvas, the window holds its draws as `draw` does.
pub fn resize(renderer: *Renderer, size: [2]u32) !void {
    try renderer.waitForWorker(0);
    try renderer.takeLostWindow();
    const device = renderer.device;
    switch (renderer.target) {
        .headless => |*headless| {
            if (std.mem.eql(u32, &headless.size, &.{ @max(size[0], 1), @max(size[1], 1) })) return;
            renderer.context.waitIdle(renderer.io);
            const replacement: Headless = try .init(renderer.context, renderer.io, renderer.setup, size);
            headless.deinit(device);
            headless.* = replacement;
            renderer.is_kept = false;
            try renderer.resizeEffects();
        },
        .window => |*window| {
            if (std.mem.eql(u32, &window.swapchain.size, &size)) return;
            renderer.replaceSwapchain(window, size) catch |err| switch (err) {
                error.OutOfDeviceMemory => {
                    try renderer.loseWindow(size);
                    // A draw held already tries again on its own wait.
                    if (renderer.held.tries == 0) renderer.noteNoRoom();
                    return;
                },
                else => |other| return other,
            };
            renderer.must_present = true;
        },
        .unshown => |*unshown| {
            if (std.mem.eql(u32, &unshown.size, &size)) return;
            unshown.size = size;
            try renderer.resizeEffects();
        },
    }
}

/// Makes the swapchain of a window's target, at the first draw and on the
/// thread that draws, after which the window's surface takes buffers from
/// the swapchain alone.
fn makeSwapchain(renderer: *Renderer) !void {
    const unshown = renderer.target.unshown;
    const device = renderer.device;
    {
        var window: Window = try .init(renderer, unshown.size, null);
        errdefer window.deinit(renderer.gpa, device);
        if (window.swapchain.format != unshown.format) {
            const pipeline = try createPipeline(renderer.context, window.swapchain.format, renderer.atlases, renderer.sampler, renderer.effects.blank);
            renderer.pipeline.deinit(device);
            renderer.pipeline = pipeline;
        }
        renderer.target = .{ .window = window };
    }
    const names = renderer.context.names;
    if (names.isActive()) names.name(device, renderer.target.canvas(), "zui canvas", .{});
    zui.trace.mark("gpu/swapchain");
    const window = &renderer.target.window;
    if (window.swapchain.format != unshown.format or !std.mem.eql(u32, &window.swapchain.size, &unshown.size)) try renderer.resizeEffects();
}

/// Destroys the window's swapchain and canvas to give the GPU their room
/// back, and leaves the target unshown at `size` until a draw makes them.
/// The GPU must have finished every frame.
fn loseWindow(renderer: *Renderer, size: [2]u32) !void {
    const window = &renderer.target.window;
    const format = window.swapchain.format;
    const is_resized = !std.mem.eql(u32, &window.swapchain.size, &size);
    window.deinit(renderer.gpa, renderer.device);
    renderer.target = .{ .unshown = .{ .format = format, .size = size } };
    renderer.is_kept = false;
    renderer.must_present = true;
    if (is_resized) try renderer.resizeEffects();
}

/// Loses the window whose swapchain the worker could not make again, once
/// the worker and the GPU are done with it.
fn takeLostWindow(renderer: *Renderer) !void {
    if (!renderer.is_window_lost.load(.acquire)) return;
    try renderer.waitIdle();
    try renderer.loseWindow(renderer.target.size());
    renderer.is_window_lost.store(false, .monotonic);
}

/// Makes the swapchain again, from the worker when the surface says it is out
/// of date and from `resize` once the worker has finished. A swapchain of
/// another size or format leaves the layers of the effect groups to the next
/// `draw`, since the caller's thread may be making them while the worker
/// runs; a frame planned for the old swapchain draws its groups in the old
/// layers. `vk.Swapchain.formatOf` picks the same format for the same
/// surface, so the worker never meets a new one.
fn replaceSwapchain(renderer: *Renderer, window: *Window, size: [2]u32) !void {
    const device = renderer.device;
    renderer.context.waitIdle(renderer.io);
    var replacement: Window = try .init(renderer, size, window);
    errdefer replacement.deinit(renderer.gpa, device);
    if (replacement.swapchain.format != window.swapchain.format) {
        const pipeline = try createPipeline(renderer.context, replacement.swapchain.format, renderer.atlases, renderer.sampler, renderer.effects.blank);
        renderer.pipeline.deinit(device);
        renderer.pipeline = pipeline;
    }
    const is_changed = replacement.swapchain.format != window.swapchain.format or !std.mem.eql(u32, &replacement.swapchain.size, &window.swapchain.size);
    window.deinit(renderer.gpa, device);
    window.* = replacement;
    renderer.is_kept = false;
    if (is_changed) renderer.is_effects_stale.store(true, .release);
}

/// Copies the scene's atlas uploads, draws the scene's damage, or all of it
/// when the image keeps nothing, and presents; headless, `readPixels` reads
/// it. The worker draws after `draw` returns, so the scene may change at
/// once, and an error it met returns from every later draw. A frame the GPU
/// has no room for is held for a later try, which `needsRedraw` reports.
pub fn draw(renderer: *Renderer, drawn: *const scene.Scene) !void {
    const zone = zui.trace.Zone.begin(.{ .src = @src(), .name = "vulkan draw" });
    defer zone.end();
    if (renderer.held.tries != 0) return renderer.drawHeld(drawn);
    if (!try renderer.drawFrame(drawn)) try renderer.hold(drawn);
}

/// Draws `drawn` as `draw` says, or returns false, having handed the
/// worker nothing, when the GPU has no room for the window's swapchain or
/// canvas, or for an image or a buffer that the frame needs. A draw that
/// returned false changed nothing that the next one does not set right.
fn drawFrame(renderer: *Renderer, drawn: *const scene.Scene) !bool {
    const device = renderer.device;
    try renderer.takeLostWindow();
    if (renderer.target == .unshown) renderer.makeSwapchain() catch |err| switch (err) {
        error.OutOfDeviceMemory => return false,
        else => |other| return other,
    };
    try renderer.waitForWorker(frame_count - 1);
    if (renderer.is_effects_stale.load(.acquire)) {
        try renderer.waitIdle();
        try renderer.resizeEffects();
        renderer.is_effects_stale.store(false, .monotonic);
    }
    const frame = &renderer.frames[renderer.handed % frame_count];
    try device.waitForFence(frame.finished);
    frame.releaseRetired(device);
    renderer.fillFrame(frame, drawn) catch |err| switch (err) {
        error.OutOfDeviceMemory => return false,
        else => |other| return other,
    };
    frame.snapshot.presents = renderer.decidePresent(drawn);
    // A window's frame that presents nothing draws nothing, so the textures stay
    // as the frame before it left them.
    if (frame.plan.draws.items.len != 0 and (frame.snapshot.presents or !renderer.isShown())) std.mem.swap(Planned, &renderer.planned, &renderer.planning);
    try renderer.handOff(frame);
    return true;
}

/// Fills `frame` with what the worker reads to draw `drawn`. Fails with
/// `error.OutOfDeviceMemory` when the GPU has no room, leaving nothing that
/// the next fill does not set right.
fn fillFrame(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    // Everything that can fail for want of memory happens before an image
    // is acquired, since an acquired image has to be presented. A scene
    // with no 3D context, drawn into a frame that kept none, has none to
    // place.
    const has_videos = Video.is_enabled and (drawn.videos.entries.items.len != 0 or !frame.video.isIdle());
    // A video takes a place among the contexts anew each frame.
    const arranged: Frame.Arranged = .{ .arrangement = drawn.arrangement, .size = renderer.target.size(), .largest = renderer.effects.largest };
    const is_kept = drawn.arrangement != 0 and !has_videos and !frame.plan.has_faded_run and std.meta.eql(frame.arranged, arranged) and frame.plan.standsFor(drawn);
    frame.arranged = .{};
    if (!is_kept and (drawn.spatial.items.len != 0 or frame.snapshot.contexts.items.len != 0)) try renderer.placeContexts(frame, drawn);
    if (has_videos) try renderer.placeVideos(frame, drawn);
    errdefer if (has_videos) renderer.video.unplace(&frame.video);
    if (drawn.uploads.items.len != 0) try renderer.growAtlases(frame, drawn);
    try renderer.copySegments(frame, drawn);
    var staged_size: usize = 0;
    for (drawn.uploads.items) |upload| staged_size = stagedOffset(staged_size) + texelBytes(upload);
    try renderer.ensureCapacity(&frame.staging, staged_size, .transfer_source);
    stageUploads(frame, drawn);
    try frame.snapshot.copy(renderer.gpa, drawn);
    try renderer.planGroups(frame, drawn, is_kept);
    if (is_kept) {
        renderer.stats.is_kept = true;
    } else if (drawn.curves.items.len != 0 or frame.snapshot.placement_cuts.items.len != 0) {
        try renderer.placeCurves(frame, drawn);
    }
    frame.arranged = arranged;
}

/// Holds `drawn`, which the GPU had no room to draw, and starts the wait
/// for a try.
fn hold(renderer: *Renderer, drawn: *const scene.Scene) !void {
    try renderer.held.keep(renderer.gpa, drawn);
    renderer.noteNoRoom();
}

/// Adds `drawn` to the frames held, and once the wait for a try is over,
/// draws them all with its scene. A try that the GPU has no room for
/// either starts a longer wait.
fn drawHeld(renderer: *Renderer, drawn: *const scene.Scene) !void {
    const held = &renderer.held;
    try held.keep(renderer.gpa, drawn);
    if (!renderer.isRetryDue()) return;
    // The scene's lists are read and not changed, so a copy that points at
    // the held ones draws them, as the native renderer's first draw on the
    // GPU draws the uploads of the frames the CPU drew.
    var all = drawn.*;
    all.uploads = held.uploads;
    all.upload_bytes = held.upload_bytes;
    all.damage = held.damage;
    if (!try renderer.drawFrame(&all)) return renderer.noteNoRoom();
    log.info("the GPU had room for a window's frame after {d} tries that it had none for", .{held.tries});
    held.clear();
}

/// Counts a try that the GPU had no room for, and starts the wait for the
/// next.
fn noteNoRoom(renderer: *Renderer) void {
    const held = &renderer.held;
    held.tries +|= 1;
    const wait = retryWait(renderer.first_retry, held.tries);
    held.retry_at = .fromNow(renderer.io, .{ .raw = wait, .clock = .awake });
    const wait_ms = @divFloor(wait.nanoseconds, std.time.ns_per_ms);
    if (held.tries == 1) {
        log.warn("the GPU has no room for what a window's frame needs, so the window keeps its last frame and tries again in {d} ms", .{wait_ms});
    } else {
        log.debug("the GPU still has no room for a window's frame, try {d}, next in {d} ms", .{ held.tries, wait_ms });
    }
    const wake = renderer.wake orelse return;
    if (renderer.retry) |*retry| retry.cancel(renderer.io);
    renderer.retry = renderer.io.concurrent(wakeAt, .{ renderer.io, wake, held.retry_at }) catch |err| switch (err) {
        // The next draw after the wait tries, as the loop draws one.
        error.ConcurrencyUnavailable => null,
    };
}

/// How long the renderer waits for a try after `tries` tries in a row that
/// the GPU had no room for: `first`, doubled for each one more, and 16 times
/// `first` at most. A GPU that stays full then costs a window a try every
/// four seconds, and a window draws within four seconds of room coming back.
fn retryWait(first: std.Io.Duration, tries: u32) std.Io.Duration {
    const doublings: u7 = @intCast(@min(tries -| 1, 4));
    return .{ .nanoseconds = first.nanoseconds << doublings };
}

/// Waits until `at`, then wakes the window's loop, which asks
/// `needsRedraw`. Only `deinit` and the next wait cancel it, in its wait.
fn wakeAt(io: std.Io, wake: *zui.input.Wake, at: std.Io.Clock.Timestamp) void {
    at.wait(io) catch |err| switch (err) {
        error.Canceled => return,
    };
    wake.notifyFn(wake, io);
}

/// Whether the wait for the next try is over.
fn isRetryDue(renderer: *const Renderer) bool {
    const at = renderer.held.retry_at;
    return std.Io.Clock.Timestamp.now(renderer.io, at.clock).compare(.gte, at);
}

/// Whether the renderer holds frames that the GPU had no room for and the
/// wait for a try is over, or lost its window's swapchain, so that `redraw`
/// tries. It does not wait.
pub fn needsRedraw(renderer: *const Renderer) bool {
    return (renderer.held.tries != 0 and renderer.isRetryDue()) or renderer.is_window_lost.load(.acquire);
}

/// Tries to draw the frames held, with `drawn`, the window's scene as the
/// last draw left it, once `needsRedraw` said so.
pub fn redraw(renderer: *Renderer, drawn: *const scene.Scene) !void {
    return renderer.draw(drawn);
}

/// Whether the renderer holds frames that the GPU had no room for.
pub fn isHolding(renderer: *const Renderer) bool {
    return renderer.held.tries != 0;
}

/// Hands the renderer the wake of its window's loop, with which it asks
/// for a try once the wait after a frame that the GPU had no room for is
/// over. `wake` outlives the renderer.
pub fn setWake(renderer: *Renderer, wake: *zui.input.Wake) void {
    renderer.wake = wake;
}

/// Makes again, larger, each atlas that the uploads of `drawn` reach past,
/// as `Atlas.growthTo` sizes it, and leaves in `frame` what it held, which
/// the frame copies into the new image. Every frame's descriptor set names
/// the atlases, so the GPU finishes every frame first, which is rare, as
/// growing is. A failure leaves the atlases as they were.
fn growAtlases(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    var reach: [atlas_count][2]u32 = @splat(.{ 0, 0 });
    for (drawn.uploads.items) |upload| {
        if (texelBytes(upload) == 0) continue;
        const pages_rows = &reach[@backingInt(upload.format)];
        pages_rows[0] = @max(pages_rows[0], @as(u32, upload.page) + 1);
        pages_rows[1] = @max(pages_rows[1], @as(u32, upload.rect.y) + upload.rect.h);
    }
    var growths: [atlas_count]?[2]u32 = undefined;
    var is_growing = false;
    for (&growths, renderer.atlases, reach) |*growth, atlas, pages_rows| {
        growth.* = if (pages_rows[0] == 0) null else atlas.growthTo(pages_rows[0], pages_rows[1]);
        if (growth.* != null) is_growing = true;
    }
    if (!is_growing) return;
    try renderer.waitIdle();
    const device = renderer.device;
    var made: [atlas_count]?vk.Image = @splat(null);
    errdefer for (&made) |*image| if (image.*) |*held| held.deinit(device);
    for (&made, growths, atlas_formats) |*image, growth, format| {
        const pages_rows = growth orelse continue;
        image.* = try renderer.makeImage(.{
            .format = format,
            .size = .{ scene.atlas_page_size, pages_rows[1] },
            .layers = pages_rows[0],
            .usage = .{ .sampled = true, .transfer_source = true, .transfer_destination = true },
        });
    }
    const names = renderer.context.names;
    for (&renderer.atlases, &frame.growths, made, growths, 0..) |*atlas, *pending, image, growth, index| {
        const pages_rows = growth orelse continue;
        if (pending.* == null) {
            pending.* = .{ .old = atlas.image, .pages = atlas.pages, .rows = atlas.rows };
        } else {
            // A draw of this frame that failed made the atlas already, and
            // no frame drew with it.
            atlas.image.?.deinit(device);
        }
        atlas.* = .{ .image = image, .pages = pages_rows[0], .rows = pages_rows[1] };
        for (0..frame_count) |set| {
            renderer.pipeline.useTexture(device, @intCast(set), @intCast(index), .{ .view = image.?.view, .sampler = renderer.sampler });
        }
        if (names.isActive()) names.name(device, image.?, "zui atlas {d}", .{index});
    }
    frame.has_fresh = true;
}

/// Makes an image for an atlas or a layer, or refuses it as a GPU with no
/// room left would while `image_failures` counts one.
fn makeImage(renderer: *Renderer, options: vk.Image.Options) vk.Error!vk.Image {
    if (vk.takeRefusal(renderer.image_failures)) return error.OutOfDeviceMemory;
    return .init(renderer.device, options);
}

/// Makes each layer of the effect groups that the plan of `frame` reaches past
/// larger, as `Effects.growthOf` sizes it. Where it reaches past none, makes
/// each that the last draws left much of smaller, as `Effects.shrinkageOf` does.
fn makeLayers(renderer: *Renderer, frame: *Frame) !void {
    const effects = &renderer.effects;
    const extents = frame.plan.extents();
    var sizes: [4]?[2]u32 = undefined;
    var is_growing = false;
    for (&sizes, extents, 0..) |*size, extent, index| {
        size.* = effects.growthOf(@fromBackingInt(@intCast(index)), extent);
        if (size.* != null) is_growing = true;
    }
    if (is_growing) {
        effects.roomy_draws = 0;
        return renderer.replaceLayers(frame, sizes);
    }
    const smaller = effects.shrinkageOf(extents) orelse return;
    // With no room for a smaller image beside the old, the old one stays.
    renderer.replaceLayers(frame, smaller) catch |err| switch (err) {
        error.OutOfDeviceMemory => {},
        else => |other| return other,
    };
}

/// Makes each layer that `sizes` gives a size at that size, or releases it
/// where the size is zero, and the backdrops' pipeline with their texture. A
/// new layer holds nothing, so the worker draws each group's texture whole.
/// The GPU finishes the frames in flight first. A failure leaves the layers as
/// they were.
fn replaceLayers(renderer: *Renderer, frame: *Frame, sizes: [4]?[2]u32) !void {
    const effects = &renderer.effects;
    const other = &renderer.frames[(renderer.handed +% 1) % frame_count];
    if (other.plan.draws.items.len != 0) try renderer.waitIdle();
    const device = renderer.device;
    var made: [4]?vk.Image = @splat(null);
    errdefer for (&made) |*image| if (image.*) |*held| held.deinit(device);
    for (&made, sizes, 0..) |*image, size, index| {
        const extent = size orelse continue;
        if (extent[0] == 0 or extent[1] == 0) continue;
        image.* = try renderer.makeImage(.{
            .format = effects.format,
            .size = extent,
            .layers = 1,
            .usage = .{
                .color_attachment = true,
                .sampled = true,
                // The first three are copied from, the texture of the
                // backdrops never.
                .transfer_source = index != @backingInt(Effects.Layer.kept),
                .transfer_destination = true,
            },
        });
    }
    if (sizes[@backingInt(Effects.Layer.kept)] != null) try effects.makeBackdropPipeline(device, effectOptions(renderer.context, renderer.sampler));
    const names = renderer.context.names;
    for (made, sizes, 0..) |image, size, index| {
        const layer: Effects.Layer = @fromBackingInt(@intCast(index));
        if (size == null) continue;
        const new = image orelse {
            effects.releaseLayer(device, layer);
            continue;
        };
        effects.useLayer(device, layer, .{ .image = new, .size = size.? });
        frame.fresh_layers[index] = true;
        if (names.isActive()) names.name(device, new, "zui layer {t}", .{layer});
    }
    frame.has_fresh = true;
}

/// Counts a draw that planned no group, and at the `Effects.release_after`th
/// in a row gives back the layers of the effect groups, once the frame in
/// flight draws no group either: a draw that failed counts too, and handed
/// over no frame. Past it, until a draw plans a group, a draw does nothing
/// here.
fn noteNoGroup(renderer: *Renderer) void {
    const effects = &renderer.effects;
    if (effects.idle_draws > Effects.release_after) return;
    effects.idle_draws += 1;
    if (effects.idle_draws < Effects.release_after) return;
    const other = &renderer.frames[(renderer.handed +% 1) % frame_count];
    if (other.plan.draws.items.len != 0) {
        effects.idle_draws -= 1;
        return;
    }
    effects.release(renderer.device);
    effects.idle_draws += 1;
}

/// Writes the curves of the rounded clips that cut the placements of
/// `drawn` into the frame's buffer of planes, each followed by the curves
/// around it, and keeps where each placement's start. A curve is three
/// vectors: the center and half size of its padding box, then its radii,
/// or for a traced edge a first radius of -1 and where its lines are, and
/// for an outline one of -2, where its lines are and what `appendOutline`
/// says of them.
fn placeCurves(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    const snapshot = &frame.snapshot;
    snapshot.placement_cuts.clearRetainingCapacity();
    snapshot.run_cuts.clearRetainingCapacity();
    snapshot.composite_cuts.clearRetainingCapacity();
    if (drawn.curves.items.len == 0) return;
    const gpa = renderer.gpa;
    const vectors = &renderer.plane_vectors;
    // The planes and the shapes of groups that this frame wrote stay.
    if (drawn.spatial.items.len == 0 and frame.plan.draws.items.len == 0) vectors.clearRetainingCapacity();
    const chains = &renderer.curve_cuts;
    chains.clearRetainingCapacity();
    try chains.ensureTotalCapacity(gpa, drawn.curves.items.len);
    for (drawn.curves.items) |curve| {
        // A curve comes after the one around it, whose chain it ends with.
        const around: Snapshot.Cuts = if (curve.parent == scene.Curve.none) .{} else chains.items[curve.parent];
        const outline: ?Outline = if (curve.traced == scene.Curve.none) null else drawn.contours.items[curve.traced].shapes.items[curve.edge].outline;
        const lines: ?u32 = if (curve.traced == scene.Curve.none) null else if (outline) |its|
            try appendOutline(vectors, gpa, drawn, curve, its)
        else
            try appendTraced(vectors, gpa, drawn, curve);
        const first: u32 = @intCast(vectors.items.len);
        try vectors.ensureUnusedCapacity(gpa, 3 * (1 + around.len));
        const padding = curve.padding().scaled(drawn.scale);
        const box = padding.box;
        vectors.appendAssumeCapacity(.{ box.x + box.w / 2, box.y + box.h / 2, box.w / 2, box.h / 2 });
        if (outline) |its| {
            const by, const flags: u32 = switch (its.form) {
                .edge => |by| .{ by, 0 },
                .stroke => |stroke| .{ stroke.half, if (stroke.dash == null) 2 else 6 },
            };
            const is_even_odd: u32 = @intFromBool(its.rule == .even_odd);
            const is_calm_inside: u32 = @intFromBool(its.is_calm_inside);
            vectors.appendAssumeCapacity(.{ -2, @floatFromInt(lines.?), @floatFromInt(curve.is_outside), @floatFromInt(its.len) });
            vectors.appendAssumeCapacity(.{ by * drawn.scale, @floatFromInt(its.drawn), its.miter, @floatFromInt(flags | is_even_odd | (is_calm_inside << 3)) });
        } else if (lines) |at| {
            vectors.appendAssumeCapacity(.{ -1, @floatFromInt(at), @floatFromInt(curve.is_outside), 0 });
            vectors.appendAssumeCapacity(@splat(0));
        } else {
            vectors.appendAssumeCapacity(padding.across);
            vectors.appendAssumeCapacity(padding.down);
        }
        for (around.first..around.first + 3 * around.len) |at| vectors.appendAssumeCapacity(vectors.items[at]);
        chains.appendAssumeCapacity(.{ .first = first, .len = 1 + around.len });
    }
    try snapshot.placement_cuts.ensureTotalCapacity(gpa, drawn.placement_curves.items.len);
    for (drawn.placement_curves.items) |curve| {
        snapshot.placement_cuts.appendAssumeCapacity(if (curve == scene.Curve.none) .{} else chains.items[curve]);
    }
    for (snapshot.contexts.items) |context| {
        const cuts = snapshot.cutsOf(drawn.items.items[context.item].placement);
        if (cuts.len != 0) nameCurves(vectors.items, snapshot.runs.items[context.first_run..context.end_run], cuts);
    }
    if (frame.plan.draws.items.len != 0) try renderer.placeGroupCurves(frame, drawn);
    const bytes = std.mem.sliceAsBytes(vectors.items);
    try renderer.ensureCapacity(&frame.planes, bytes.len, .storage);
    @memcpy(frame.planes.bytes[0..bytes.len], bytes);
}

/// Writes into the map of each of `runs` in `vectors` where the curves that
/// cut the run start and how many there are, as `shaders/record.vert` says.
fn nameCurves(vectors: [][4]f32, runs: []const Snapshot.PlaneDraw, cuts: Snapshot.Cuts) void {
    for (runs) |run| {
        vectors[run.plane][3] = @floatFromInt(cuts.first);
        vectors[run.plane + 1][3] = @floatFromInt(cuts.len);
    }
}

/// Appends to `vectors` what the traced edge of `curve` cuts out of each
/// corner, and returns where: how far the corner's line reaches across and
/// down, where its pieces start and how many it has, for the four corners
/// in turn, and then every piece as its two ends, from the corner into the
/// box, in device pixels.
fn appendTraced(vectors: *std.ArrayList([4]f32), gpa: Allocator, drawn: *const scene.Scene, curve: scene.Curve) Allocator.Error!u32 {
    const traces = &drawn.contours.items[curve.traced];
    const cuts = traces.shapes.items[curve.edge].cuts;
    const at: u32 = @intCast(vectors.items.len);
    var len: u32 = cuts.len;
    for (cuts) |cut| len += cut.len -| 1;
    try vectors.ensureUnusedCapacity(gpa, len);
    var next = at + @as(u32, cuts.len);
    for (cuts) |cut| {
        const pieces = cut.len -| 1;
        vectors.appendAssumeCapacity(.{ cut.reach[0] * drawn.scale, cut.reach[1] * drawn.scale, @floatFromInt(next), @floatFromInt(pieces) });
        next += pieces;
    }
    for (cuts) |cut| {
        const points = traces.points.items[cut.first..][0..cut.len];
        for (points[0..points.len -| 1], points[@min(points.len, 1)..]) |from, to| {
            vectors.appendAssumeCapacity(.{ from[0] * drawn.scale, from[1] * drawn.scale, to[0] * drawn.scale, to[1] * drawn.scale });
        }
    }
    return at;
}

/// Appends to `vectors` the lines of `outline`, the traced edge of `curve`,
/// each as its two ends from the corner of its box in device pixels, and
/// returns where. Its calm rectangle goes before them, and before that the
/// dashes of a stroke: how long each is, their period, and whether they are
/// dots.
fn appendOutline(vectors: *std.ArrayList([4]f32), gpa: Allocator, drawn: *const scene.Scene, curve: scene.Curve, outline: Outline) Allocator.Error!u32 {
    const points = drawn.contours.items[curve.traced].points.items[outline.first..][0 .. 2 * @as(usize, outline.len)];
    try vectors.ensureUnusedCapacity(gpa, 2 + @as(usize, outline.len));
    if (outline.form == .stroke) if (outline.form.stroke.dash) |dash| {
        vectors.appendAssumeCapacity(.{ dash.on * drawn.scale, dash.period * drawn.scale, @floatFromInt(@intFromBool(dash.is_dotted)), 0 });
    };
    vectors.appendAssumeCapacity(@as(@Vector(4, f32), outline.calm) * @as(@Vector(4, f32), @splat(drawn.scale)));
    const at: u32 = @intCast(vectors.items.len);
    var i: usize = 0;
    while (i < points.len) : (i += 2) {
        const from = points[i];
        const to = points[i + 1];
        vectors.appendAssumeCapacity(.{ from[0] * drawn.scale, from[1] * drawn.scale, to[0] * drawn.scale, to[1] * drawn.scale });
    }
    return at;
}

/// Writes after the curves of `placeCurves` those that cut what the plan's
/// groups draw, as the software renderer's `cutBy` chooses them: a run into
/// a group is cut by the curves inside the group, and a composite by those
/// inside the group around it, each moved to the home it draws at, so that
/// a curve cuts what a group draws once.
fn placeGroupCurves(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) Allocator.Error!void {
    const gpa = renderer.gpa;
    const snapshot = &frame.snapshot;
    const plan = &frame.plan;
    const items = drawn.items.items;
    try snapshot.composite_cuts.ensureTotalCapacity(gpa, plan.draws.items.len);
    for (plan.draws.items) |group| {
        const curve = drawn.curveOf(items[group.open_item].placement);
        if (group.parent == Effects.none) {
            snapshot.composite_cuts.appendAssumeCapacity(if (curve == scene.Curve.none) .{} else renderer.curve_cuts.items[curve]);
            continue;
        }
        const around = plan.draws.items[group.parent];
        snapshot.composite_cuts.appendAssumeCapacity(try renderer.appendCurveChain(drawn, curve, drawn.curveOf(items[around.open_item].placement), around));
    }
    try snapshot.run_cuts.ensureTotalCapacity(gpa, plan.runs.items.len);
    // The runs of one group mostly share a placement's curve, and then its
    // chain.
    var last: struct { owner: u32 = Effects.none, curve: u32 = scene.Curve.none, cuts: Snapshot.Cuts = .{} } = .{};
    for (plan.runs.items) |run| {
        const is_context = run.part == .context or run.part == .mask_context;
        if (run.part != .records and run.part != .mask and run.part != .video and !is_context) {
            snapshot.run_cuts.appendAssumeCapacity(.{});
            continue;
        }
        const curve = drawn.curveOf(items[run.item].placement);
        if (run.owner != last.owner or curve != last.curve) {
            const group = plan.draws.items[run.owner];
            last = .{ .owner = run.owner, .curve = curve, .cuts = try renderer.appendCurveChain(drawn, curve, drawn.curveOf(items[group.open_item].placement), group) };
        }
        snapshot.run_cuts.appendAssumeCapacity(last.cuts);
        if (is_context and last.cuts.len != 0) nameCurves(renderer.plane_vectors.items, snapshot.runs.items[run.first..run.end], last.cuts);
    }
}

/// Copies to the end of `plane_vectors` the curves of the chain that
/// `placeCurves` wrote for curve `curve`, up to curve `stop`, which it
/// leaves out, each moved from where `group` stands in the target to its
/// home, and returns where the copies are.
fn appendCurveChain(renderer: *Renderer, drawn: *const scene.Scene, curve: u32, stop: u32, group: Effects.Draw) Allocator.Error!Snapshot.Cuts {
    const vectors = &renderer.plane_vectors;
    const shift_x, const shift_y = Effects.shiftOf(group);
    const first: u32 = @intCast(vectors.items.len);
    var at = curve;
    while (at != stop and at != scene.Curve.none) : (at = drawn.curves.items[at].parent) {
        const from = renderer.curve_cuts.items[at].first;
        try vectors.ensureUnusedCapacity(renderer.gpa, 3);
        const box = vectors.items[from];
        vectors.appendAssumeCapacity(.{ box[0] + shift_x, box[1] + shift_y, box[2], box[3] });
        vectors.appendAssumeCapacity(vectors.items[from + 1]);
        vectors.appendAssumeCapacity(vectors.items[from + 2]);
    }
    return .{ .first = first, .len = @intCast((vectors.items.len - first) / 3) };
}

/// Lists the videos that `drawn` draws, as `Video.place` finds them, and
/// gives each a place among the frame's contexts, in the order of the items
/// and of their records, so that `recordRun` draws it where its record
/// stands. One in a plane goes to the run that `placeContexts` left for it.
fn placeVideos(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    try renderer.video.place(renderer.gpa, .{
        .io = renderer.io,
        .context = renderer.context,
        .device = renderer.device,
        .sampler = renderer.sampler,
        .records = &renderer.pipeline,
        .target_format = renderer.target.format(),
        .image_failures = renderer.image_failures,
        .buffer_failures = renderer.buffer_failures,
    }, &frame.video, drawn);
    errdefer renderer.video.unplace(&frame.video);
    const contexts = &frame.snapshot.contexts;
    try contexts.ensureUnusedCapacity(renderer.gpa, frame.video.draws.items.len);
    for (frame.video.draws.items, 0..) |listed, index| {
        const shown = switch (listed.place) {
            .item => |item| item,
            .run => |run| {
                const runs = frame.snapshot.runs.items;
                runs[run].first = @intCast(index);
                if (listed.hides_last) {
                    runs[run - 1].len -= 1;
                    if (runs[run - 1].len == 0) runs[run - 1].first = Video.none;
                }
                continue;
            },
        };
        var at: usize = 0;
        while (at < contexts.items.len and (contexts.items[at].item < shown.item or (contexts.items[at].item == shown.item and contexts.items[at].record < shown.record))) at += 1;
        contexts.insertAssumeCapacity(at, .{ .item = shown.item, .record = shown.record, .first_run = 0, .end_run = 0, .box = shown.box, .video = @intCast(index) });
    }
}

/// Plans the effect groups that `drawn` draws, writes their passes and
/// shapes, and widens the snapshot's damage by what each group draws again:
/// all of a new group, of one whose own effects changed, and of one whose
/// filter, mask, blend mode or picture spreads a change of its records. It
/// compares with `planned` and leaves in `planning` what the frame plans. A
/// scene with no group only counts the draw, after enough of which the layers
/// go. With `is_kept` the plan that `frame` has stands, and only what its
/// groups draw may have changed.
fn planGroups(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene, is_kept: bool) !void {
    if (drawn.effects.items.len == 0 and frame.plan.draws.items.len == 0) return renderer.noteNoGroup();
    const gpa = renderer.gpa;
    const plan = &frame.plan;
    if (is_kept) {
        try Effects.stamp(gpa, plan, drawn, &renderer.half_planes);
        if (plan.has_new_pass) {
            const passes = std.mem.sliceAsBytes(plan.passes.items);
            @memcpy(frame.passes.bytes[0..passes.len], passes);
            plan.has_new_pass = false;
        }
    } else {
        if (drawn.spatial.items.len == 0) renderer.plane_vectors.clearRetainingCapacity();
        const shapes_base: u32 = @intCast(renderer.plane_vectors.items.len);
        try Effects.plan(gpa, plan, drawn, renderer.target.size(), renderer.effects.largest, shapes_base, &renderer.half_planes);
    }
    if (plan.draws.items.len == 0) return renderer.noteNoGroup();
    renderer.effects.idle_draws = 0;
    try renderer.makeLayers(frame);
    // A texture of the backdrops that the frame makes holds no picture, so
    // each kept backdrop filters all it reads, which the damage must hold.
    if (frame.fresh_layers[@backingInt(Effects.Layer.kept)]) renderer.planned.backdrops.clearRetainingCapacity();
    if (!is_kept) try renderer.placeGroups(frame, drawn);

    renderer.planning.clear();
    const damage = &frame.snapshot.damage;
    for (plan.draws.items) |group| {
        const found = for (renderer.planned.groups.items) |*planned| {
            if (planned.segment == group.segment and planned.record == group.open_record) break planned;
        } else null;
        const is_spread = if (found) |planned| planned.look != group.look or (!group.is_local and planned.stamp != group.stamp) else true;
        if (is_spread) damage.add(group.rect);
    }
    for (plan.draws.items) |group| try renderer.planning.groups.append(gpa, .{ .segment = group.segment, .record = group.open_record, .stamp = group.stamp, .look = group.look });
    try renderer.planBackdrops(frame, drawn);
}

/// Writes the shapes, the contexts and the passes of the plan of `frame`
/// into its buffers, after the planes that `placeContexts` wrote.
fn placeGroups(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    const plan = &frame.plan;
    try renderer.plane_vectors.appendSlice(renderer.gpa, plan.shapes.items);
    try renderer.placeGroupContexts(frame);
    if (Video.is_enabled and drawn.videos.entries.items.len != 0) placeGroupVideos(frame);
    const vectors = std.mem.sliceAsBytes(renderer.plane_vectors.items);
    try renderer.ensureCapacity(&frame.planes, vectors.len, .storage);
    @memcpy(frame.planes.bytes[0..vectors.len], vectors);
    const passes = std.mem.sliceAsBytes(plan.passes.items);
    try renderer.ensureCapacity(&frame.passes, passes.len, .vertex);
    @memcpy(frame.passes.bytes[0..passes.len], passes);
}

/// Decides what the frame filters of each backdrop of its plan, and widens
/// the damage by what that filtering reads. A kept backdrop the texture does
/// not hold filters all it reads. One whose reads the damage reaches widens
/// it by twice its reach only when `behindOf` it changed. One that cannot be
/// kept filters all it reads when the damage reaches it.
fn planBackdrops(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) Allocator.Error!void {
    const plan = &frame.plan;
    const damage = &frame.snapshot.damage;
    const last = renderer.planned.backdrops.items;
    const next = &renderer.planning.backdrops;
    // In the order they draw, so that what one adds to the damage reaches
    // those over it.
    if (plan.has_kept_backdrop) for (plan.draws.items, 0..) |*group, index| {
        if (group.end_backdrop == group.first_backdrop or group.parent != Effects.none) continue;
        const backdrop = &group.backdrop;
        const reads = plan.steps.items[group.first_backdrop].rect;
        const found = for (last) |planned| {
            if (planned.segment == group.segment and planned.record == group.open_record) break planned;
        } else null;
        const is_held = found != null and found.?.stamp == backdrop.stamp;
        const is_reached = touches(damage, reads);
        const behind = if (is_held and !is_reached) found.?.behind else try renderer.behindOf(plan, drawn, index, next.items);
        if (backdrop.mode != .none) {
            backdrop.mode = if (!is_held) .whole else if (behind == found.?.behind) .keep else .patch;
        }
        switch (backdrop.mode) {
            .none => if (is_reached) damage.add(reads),
            .keep => {},
            .whole => damage.add(reads),
            .patch => {
                const changed = damage.*;
                for (changed.rects()) |rect| {
                    if (rect.overlaps(reads)) damage.add(backdrop.grow(rect, 2));
                }
            },
        }
        try next.append(renderer.gpa, .{ .segment = group.segment, .record = group.open_record, .stamp = backdrop.stamp, .behind = behind, .reads = reads });
    };
    // A backdrop inside another group reads that group's texture, and carries
    // on what changed there. One that reads all it reads again may reach
    // another, so this goes on until none adds to the damage.
    var is_widened = true;
    while (is_widened) {
        is_widened = false;
        for (plan.draws.items, 0..) |group, index| {
            if (group.end_backdrop == group.first_backdrop or group.backdrop.mode != .none) continue;
            if (group.parent != Effects.none) {
                if (!renderer.isTextureChanged(plan, index)) continue;
                const reads = Effects.backdropReads(plan, group, renderer.target.size());
                if (damage.holds(reads) or !touches(damage, reads)) continue;
                damage.add(reads);
                is_widened = true;
                continue;
            }
            const behind = plan.steps.items[group.first_backdrop].rect;
            // A texture that holds the picture draws all of itself again.
            const reaches = touches(damage, behind) or (group.holds_backdrop and touches(damage, group.rect));
            if (!reaches or (damage.holds(behind) and (!group.holds_backdrop or damage.holds(group.rect)))) continue;
            damage.add(behind);
            if (group.holds_backdrop) damage.add(group.rect);
            is_widened = true;
        }
    }
}

/// A hash of all that the backdrop filter of group `index` of `plan` reads:
/// what `group_stamp.behind` finds, and what a filter carries there from
/// farther away, which is what is behind each of `before`, the backdrops that
/// draw earlier, and what each earlier group that is not local, or that has a
/// backdrop inside it, draws.
fn behindOf(renderer: *Renderer, plan: *const Effects.Plan, drawn: *const scene.Scene, index: usize, before: []const Planned.Backdrop) Allocator.Error!u64 {
    const group = plan.draws.items[index];
    const reads = plan.steps.items[group.first_backdrop].rect;
    var hasher: std.hash.Wyhash = .init(try scene.group_stamp.behind(drawn, renderer.gpa, &renderer.half_planes, .{ .item = group.open_item, .segment = group.segment, .record = group.open_record }, reads, renderer.target.size()));
    for (before) |backdrop| {
        if (backdrop.reads.overlaps(reads)) hasher.update(std.mem.asBytes(&backdrop.behind));
    }
    for (plan.draws.items[0..index]) |earlier| {
        if ((!earlier.is_local or earlier.has_inner_backdrop) and earlier.parent == Effects.none and earlier.rect.overlaps(reads)) hasher.update(std.mem.asBytes(&earlier.stamp));
    }
    return hasher.final();
}

/// Whether the texture of the outermost group around group `index` of `plan`
/// draws something else than in the last frame.
fn isTextureChanged(renderer: *const Renderer, plan: *const Effects.Plan, index: usize) bool {
    var outer = plan.draws.items[index];
    while (outer.parent != Effects.none) outer = plan.draws.items[outer.parent];
    return for (renderer.planned.groups.items) |planned| {
        if (planned.segment == outer.segment and planned.record == outer.open_record) break planned.stamp != outer.stamp;
    } else true;
}

/// Whether any rectangle of `damage` overlaps `rect`.
fn touches(damage: *const scene.Damage, rect: scene.PixelRect) bool {
    for (damage.rects()) |held| {
        if (held.overlaps(rect)) return true;
    }
    return false;
}

/// Gives each 3D context that draws into a group's texture maps of its
/// own, after the planes and the shapes: those of its pieces moved from
/// where the group stands in the target to its home in the layer, each
/// followed by its half-planes, which are in the plane's own pixels and
/// stay as they are. A run of the plan for such a context then names its
/// pieces among the snapshot's runs.
fn placeGroupContexts(renderer: *Renderer, frame: *Frame) Allocator.Error!void {
    const gpa = renderer.gpa;
    const snapshot = &frame.snapshot;
    const plan = &frame.plan;
    // Both lists are in the order of the items and of their records.
    var at_context: usize = 0;
    for (plan.runs.items) |*run| {
        if (run.part != .context and run.part != .mask_context) continue;
        const group = plan.draws.items[run.owner];
        const shift_x, const shift_y = Effects.shiftOf(group);
        const first: u32 = @intCast(snapshot.runs.items.len);
        const found = while (at_context < snapshot.contexts.items.len) : (at_context += 1) {
            const context = snapshot.contexts.items[at_context];
            if (context.item == run.item and context.record == run.first) break context;
            if (context.item > run.item or (context.item == run.item and context.record > run.first)) break null;
        } else null;
        if (found) |context| for (context.first_run..context.end_run) |at| {
            var piece = snapshot.runs.items[at];
            const vectors = &renderer.plane_vectors;
            try vectors.ensureUnusedCapacity(gpa, 3 + piece.half_planes);
            const map_x = vectors.items[piece.plane];
            const map_y = vectors.items[piece.plane + 1];
            const map_w = vectors.items[piece.plane + 2];
            const moved: u32 = @intCast(vectors.items.len);
            vectors.appendAssumeCapacity(.{ map_x[0] + shift_x * map_w[0], map_x[1] + shift_x * map_w[1], map_x[2] + shift_x * map_w[2], map_x[3] });
            vectors.appendAssumeCapacity(.{ map_y[0] + shift_y * map_w[0], map_y[1] + shift_y * map_w[1], map_y[2] + shift_y * map_w[2], map_y[3] });
            vectors.appendAssumeCapacity(map_w);
            for (piece.plane + 3..piece.plane + 3 + piece.half_planes) |half| vectors.appendAssumeCapacity(vectors.items[half]);
            piece.plane = moved;
            try snapshot.runs.append(gpa, piece);
        };
        run.first = first;
        run.end = @intCast(snapshot.runs.items.len);
    }
}

/// Names in each run of the plan for a video inside a group the video's
/// draw among the frame's, which `placeVideos` listed, or `Video.none`
/// when the frame draws no picture of it.
fn placeGroupVideos(frame: *Frame) void {
    for (frame.plan.runs.items) |*run| {
        if (run.part != .video) continue;
        const found = for (frame.video.draws.items, 0..) |shown, index| {
            if (shown.place == .item and shown.place.item.item == run.item and shown.place.item.record == run.first) break index;
        } else null;
        run.first = if (found) |index| @intCast(index) else Video.none;
        run.end = run.first +% 1;
    }
}

/// Whether a frame of `drawn` goes to the window's surface: on a window,
/// when the scene changed, or when the window shows nothing of the canvas.
/// The worker presents what this decides, so the caller's thread knows
/// whether a present will commit the surface, and may commit it itself
/// when none will.
fn decidePresent(renderer: *Renderer, drawn: *const scene.Scene) bool {
    if (!renderer.isShown()) return false;
    const io = renderer.io;
    renderer.lock.lockUncancelable(io);
    const misses = renderer.misses;
    renderer.lock.unlock(io);
    // A frame that missed never showed, whatever this one's damage says.
    if (misses != renderer.misses_drawn) {
        renderer.misses_drawn = misses;
        renderer.must_present = true;
    }
    if (!renderer.must_present and drawn.damage.isEmpty()) return false;
    renderer.must_present = false;
    renderer.has_present = true;
    return true;
}

/// Whether the renderer has a window's surface, and so draws only the frames
/// that `decidePresent` lets present.
fn isShown(renderer: *const Renderer) bool {
    return renderer.surface != null or (builtin.is_test and renderer.is_as_shown);
}

/// Gives the worker `frame`, which is ready to record, and starts the worker
/// with the first frame. When `io` runs nothing concurrently, records the
/// frame here instead.
fn handOff(renderer: *Renderer, frame: *Frame) !void {
    assert(frame == &renderer.frames[renderer.handed % frame_count]);
    const io = renderer.io;
    if (renderer.worker == .unstarted) {
        renderer.worker = if (io.concurrent(work, .{renderer})) |future| .{ .running = future } else |_| .unavailable;
    }
    switch (renderer.worker) {
        .unstarted => unreachable,
        .running => {
            renderer.lock.lockUncancelable(io);
            renderer.handed +%= 1;
            renderer.lock.unlock(io);
            renderer.handed_changed.signal(io);
        },
        .unavailable => {
            renderer.handed +%= 1;
            renderer.finished +%= 1;
            const is_shown = try renderer.record(frame);
            if (frame.snapshot.presents and !is_shown) renderer.misses +%= 1;
        },
    }
}

/// Blocks until at most `unfinished` of the frames handed to the worker are
/// left for it to finish, and returns the first error it met.
fn waitForWorker(renderer: *Renderer, unfinished: u32) vk.Error!void {
    const io = renderer.io;
    renderer.lock.lockUncancelable(io);
    defer renderer.lock.unlock(io);
    while (renderer.handed -% renderer.finished > unfinished) renderer.finished_changed.waitUncancelable(io, &renderer.lock);
    if (renderer.failure) |failure| return failure;
}

/// The worker: records, submits and presents each frame `draw` hands it, in
/// order, until `deinit` cancels it. Waiting for a frame is its one
/// cancelation point, so it finishes every frame it was handed first.
fn work(renderer: *Renderer) std.Io.Cancelable!void {
    zui.trace.setThreadName("vulkan worker");
    const io = renderer.io;
    while (true) {
        const next = next: {
            renderer.lock.lockUncancelable(io);
            defer renderer.lock.unlock(io);
            while (renderer.handed == renderer.finished) try renderer.handed_changed.wait(io, &renderer.lock);
            break :next renderer.finished;
        };
        const frame = &renderer.frames[next % frame_count];
        const result = renderer.record(frame);
        {
            renderer.lock.lockUncancelable(io);
            defer renderer.lock.unlock(io);
            renderer.finished = next +% 1;
            const is_shown = result catch |err| failed: {
                if (renderer.failure == null) renderer.failure = err;
                break :failed false;
            };
            if (frame.snapshot.presents and !is_shown) renderer.misses +%= 1;
        }
        renderer.finished_changed.signal(io);
    }
}

/// Whether a draw since the last call handed the worker a frame that
/// presents, and so commits the window's surface with what the platform
/// asked of the next commit. Call it from the thread that draws.
pub fn takePresent(renderer: *Renderer) bool {
    defer renderer.has_present = false;
    return renderer.has_present;
}

/// Whether a frame handed to the worker to present has failed to reach the
/// surface since the last call, as on an out-of-date swapchain. It committed
/// nothing, so what the platform asked of the next commit is still to send.
/// Call it from the thread that draws.
pub fn takeMissedPresent(renderer: *Renderer) bool {
    const io = renderer.io;
    renderer.lock.lockUncancelable(io);
    const misses = renderer.misses;
    renderer.lock.unlock(io);
    defer renderer.misses_taken = misses;
    return misses != renderer.misses_taken;
}

/// Blocks until the GPU has finished every frame drawn so far, and returns
/// the first error the worker met.
pub fn waitIdle(renderer: *Renderer) !void {
    try renderer.waitForWorker(0);
    for (renderer.frames) |frame| try renderer.device.waitForFence(frame.finished);
}

/// Gives the decoders back the pictures that only frames which the GPU has
/// finished still hold, as the next draw does, for a renderer that has nothing
/// to draw while a video plays on. It does not wait.
pub fn releaseVideos(renderer: *Renderer) void {
    if (!Video.is_enabled) return;
    {
        renderer.lock.lockUncancelable(renderer.io);
        defer renderer.lock.unlock(renderer.io);
        if (renderer.handed != renderer.finished) return;
    }
    for (&renderer.frames) |*frame| {
        if (!frame.video.isIdle() and renderer.device.isFenceSignaled(frame.finished)) frame.video.releaseLive();
    }
}

/// Records the commands of `frame` from its snapshot, submits them, and on a
/// window presents the picture. Returns whether the picture reached the
/// window's surface. The frame draws the snapshot's damage, or all of the
/// target when its image holds nothing to keep. A headless frame with
/// nothing to draw, and a window's frame that `draw` said does not present,
/// acquire no image and present nothing.
fn record(renderer: *Renderer, frame: *Frame) vk.Error!bool {
    const zone = zui.trace.Zone.begin(.{ .src = @src(), .name = "vulkan record" });
    defer zone.end();
    const device = renderer.device;
    const drawn = &frame.snapshot;
    renderer.submitted = null;
    frame.pixels_drawn = 0;
    const commands = frame.commands;
    const is_drawn = switch (renderer.target) {
        .headless => if (renderer.isShown()) drawn.presents else !renderer.areasToDraw(drawn).isEmpty(),
        // The caller's thread commits the surface itself when no present
        // will, so a frame it was told presents nothing must not. A lost
        // window has only a retired swapchain, which acquires nothing.
        .window => drawn.presents and !renderer.is_window_lost.load(.monotonic),
        // `draw` made the swapchain before it handed the frame over.
        .unshown => unreachable,
    };
    if (!is_drawn) return renderer.recordUnseen(frame);
    const is_captured = renderer.context.capture.begin();
    defer if (is_captured) renderer.context.capture.end();

    const acquired: ?u32 = switch (renderer.target) {
        .headless => null,
        .window => |*window| try renderer.acquire(window, frame) orelse index: {
            if (!try renderer.replaceOutOfDate(window)) return renderer.recordUnseen(frame);
            break :index try renderer.acquire(window, frame) orelse {
                log.warn("the swapchain was out of date twice in a row, so one frame was not drawn", .{});
                // Its damage never reached the image, so the next frame
                // draws all of it.
                renderer.is_kept = false;
                return renderer.recordUnseen(frame);
            };
        },
        .unshown => unreachable,
    };
    // A swapchain made again just now holds nothing, and neither does its
    // image to draw into. A frame that presents shows all of the target
    // when its damage lies wholly in the pixel by which a scene can
    // overhang the target.
    var drawing = renderer.areasToDraw(drawn);
    if (drawing.isEmpty()) drawing.add(.{ .w = renderer.target.size()[0], .h = renderer.target.size()[1] });
    const is_whole = !renderer.is_kept;
    renderer.is_kept = false;
    for (drawing.rects()) |rect| frame.pixels_drawn += rect.pixels();
    frame.drawing = drawing;
    frame.pixels_filtered = 0;
    frame.pixels_layered = 0;

    const canvas = renderer.target.canvas();
    const size = renderer.target.size();
    try commands.begin();
    commands.resetTimestamps(frame.timestamps);
    commands.writeTimestamp(frame.timestamps, .start);
    renderer.recordFresh(commands, frame);
    renderer.recordUploads(commands, frame, drawn);
    Video.recordUploads(commands, &frame.video);
    try renderer.effects.prepareBackdrops(renderer.gpa, &frame.plan, is_whole);
    commands.transition(canvas, if (is_whole) .undefined else .transfer_source, .color_attachment);
    renderer.context.names.beginLabel(commands, "zui records");
    commands.beginRendering(canvas, size, .keep);
    // The pipeline may be new since the last frame, if the swapchain was
    // made again in another format.
    renderer.pipeline.useBuffer(device, frame.set, frame.planes);
    if (frame.plan.draws.items.len != 0) {
        for (&renderer.effects.reading) |*pipeline| pipeline.useBuffer(device, frame.set, frame.planes);
        for (&renderer.effects.compositing) |*pipeline| pipeline.useBuffer(device, frame.set, frame.planes);
        if (renderer.effects.backdrops.pipeline) |*pipeline| pipeline.useBuffer(device, frame.set, frame.planes);
    }
    commands.bindPipeline(renderer.pipeline, frame.set, frame.instances);
    const background = premultiply(drawn.background);
    for (drawing.rects()) |rect| {
        const area = areaOf(rect);
        commands.clearArea(area, background);
        try renderer.recordItems(commands, frame, drawn, size, area);
    }
    commands.endRendering();
    renderer.context.names.endLabel(commands);
    commands.transition(canvas, .color_attachment, .transfer_source);
    if (acquired) |index| renderer.recordCopy(commands, index, &drawing);
    commands.writeTimestamp(frame.timestamps, .end);
    try commands.end();
    if (builtin.is_test) if (renderer.submit_gate) |gate| gate.pass(renderer.io);

    try device.resetFence(frame.finished);
    switch (renderer.target) {
        .headless => {
            try Video.submit(&frame.video, renderer.context, renderer.io, renderer.pool, commands, .{ .fence = frame.finished });
            renderer.is_kept = true;
            renderer.submitted = frame;
            return drawn.presents;
        },
        .window => |*window| {
            const index = acquired.?;
            const rendered = window.rendered[index];
            try Video.submit(&frame.video, renderer.context, renderer.io, renderer.pool, commands, .{ .wait = frame.acquired, .signal = rendered, .fence = frame.finished });
            renderer.is_kept = true;
            renderer.submitted = frame;
            var changed: [scene.Damage.capacity]vk.Area = undefined;
            for (changed[0..drawing.rects().len], drawing.rects()) |*area, rect| area.* = areaOf(rect);
            if (try renderer.context.present(renderer.io, &window.swapchain, index, rendered, changed[0..drawing.rects().len])) return true;
            _ = try renderer.replaceOutOfDate(window);
            return false;
        },
        .unshown => unreachable,
    }
}

/// The index of the next image of `window`'s swapchain to draw into, or
/// null when the surface is out of date, as `acquire_failures` makes it in
/// a test.
fn acquire(renderer: *Renderer, window: *const Window, frame: *const Frame) vk.Error!?u32 {
    if (builtin.is_test and vk.takeRefusal(renderer.acquire_failures)) return null;
    return window.swapchain.acquire(renderer.device, frame.acquired);
}

/// Makes the swapchain again on the worker for a surface out of date.
/// Returns false when the GPU had no room, and leaves the window lost for
/// the next draw, which the wake asks for, to make it.
fn replaceOutOfDate(renderer: *Renderer, window: *Window) vk.Error!bool {
    renderer.replaceSwapchain(window, window.swapchain.size) catch |err| switch (err) {
        error.OutOfDeviceMemory => {
            log.warn("the GPU has no room for the swapchain of a surface out of date, so the window keeps its last frame until a draw makes one", .{});
            renderer.is_kept = false;
            renderer.is_window_lost.store(true, .release);
            if (renderer.wake) |wake| wake.notifyFn(wake, renderer.io);
            return false;
        },
        else => |other| return other,
    };
    return true;
}

/// Records and submits what a frame that shows no pixel still owes the
/// textures: the texels the scene added to the atlases, which the core
/// forgets after `draw`, and the atlases and the layers that `draw` made
/// for it. Returns false, since nothing reached the window's surface.
fn recordUnseen(renderer: *Renderer, frame: *Frame) vk.Error!bool {
    const drawn = &frame.snapshot;
    if (drawn.uploads.items.len == 0 and frame.video.uploads.items.len == 0 and !frame.has_fresh) return false;
    const commands = frame.commands;
    try commands.begin();
    renderer.recordFresh(commands, frame);
    renderer.recordUploads(commands, frame, drawn);
    Video.recordUploads(commands, &frame.video);
    try commands.end();
    try renderer.device.resetFence(frame.finished);
    try renderer.context.submit(renderer.io, commands, .{ .fence = frame.finished });
    return false;
}

/// Records what `draw` made for the frame: clears each atlas it made
/// again and copies into it the pages that the old one held, which goes
/// once the GPU has finished the frame, and clears each layer it made, so
/// that a texel nothing drew reads as zero.
fn recordFresh(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame) void {
    if (!frame.has_fresh) return;
    frame.has_fresh = false;
    renderer.context.names.beginLabel(commands, "zui new textures");
    defer renderer.context.names.endLabel(commands);
    for (&frame.growths, renderer.atlases, &frame.retired) |*growth, atlas, *retired| {
        const grown = growth.* orelse continue;
        growth.* = null;
        const view = atlas.image.?.view;
        commands.transition(view, .undefined, .transfer_destination);
        commands.clear(view, @splat(0));
        if (grown.old) |old| {
            // The copy writes over what the clear wrote.
            commands.transition(view, .transfer_destination, .transfer_destination);
            commands.transition(old.view, .shader_read, .transfer_source);
            commands.copyLayers(old.view, view, .{ scene.atlas_page_size, grown.rows }, grown.pages);
            assert(retired.* == null);
            retired.* = old;
        }
        commands.transition(view, .transfer_destination, .shader_read);
    }
    const effects = &renderer.effects;
    for (&frame.fresh_layers, 0..) |*is_fresh, index| {
        if (!is_fresh.*) continue;
        is_fresh.* = false;
        const layer: Effects.Layer = @fromBackingInt(@intCast(index));
        // A draw that failed after it made the layer may have been followed
        // by enough without a group to release it.
        if (effects.sizeOf(layer)[0] == 0) continue;
        const view = effects.viewOf(layer);
        commands.transition(view, .undefined, .transfer_destination);
        commands.clear(view, @splat(0));
        commands.transition(view, .transfer_destination, .shader_read);
    }
}

/// The device pixels a frame from `drawn` draws: the damage inside the
/// target, or all of the target when its image holds nothing to keep.
fn areasToDraw(renderer: *const Renderer, drawn: *const Snapshot) scene.Damage {
    const size = renderer.target.size();
    const whole: scene.PixelRect = .{ .w = size[0], .h = size[1] };
    var areas: scene.Damage = .{};
    if (!renderer.is_kept) {
        areas.add(whole);
        return areas;
    }
    // The scene's size and the target's differ by a pixel when a window's
    // size is not a whole number of device pixels.
    for (drawn.damage.rects()) |rect| areas.add(rect.intersect(whole));
    return areas;
}

/// Records the copy of the pixels that swapchain image `index` lacks, now
/// that the canvas changed by `drawing`, and its move to be presented.
fn recordCopy(renderer: *Renderer, commands: vk.CommandBuffer, index: u32, drawing: *const scene.Damage) void {
    renderer.context.names.beginLabel(commands, "zui copy to window");
    defer renderer.context.names.endLabel(commands);
    const window = &renderer.target.window;
    const image = window.swapchain.views[index];
    const size = window.swapchain.size;
    var lacking: scene.Damage = .{};
    if (window.stale[index]) |stale| {
        lacking = stale;
        lacking.addAll(drawing);
    } else {
        lacking.add(.{ .w = size[0], .h = size[1] });
    }
    var areas: [scene.Damage.capacity]vk.Area = undefined;
    for (areas[0..lacking.rects().len], lacking.rects()) |*area, rect| area.* = areaOf(rect);
    commands.transition(image, if (window.stale[index] == null) .undefined else .present, .transfer_destination);
    commands.copyImage(renderer.target.canvas(), image, areas[0..lacking.rects().len]);
    commands.transition(image, .transfer_destination, .present);
    for (window.stale, 0..) |*stale, other| {
        if (other == index) {
            stale.* = .{};
        } else if (stale.*) |*damage| {
            damage.addAll(drawing);
        }
    }
}

/// The nanoseconds the GPU took over the last frame, from its first command
/// to its last, or null when that frame drew nothing or the device writes
/// no timestamps. Waits for the worker and the GPU to finish it.
pub fn gpuNanoseconds(renderer: *Renderer) !?u64 {
    try renderer.waitIdle();
    const frame = renderer.submitted orelse return null;
    return frame.timestamps.elapsed(renderer.device);
}

/// The device pixels the last frame drew: the scene's damage, or all of the
/// target when its image held nothing to keep. Waits for the worker to
/// finish the frame.
pub fn pixelsDrawn(renderer: *Renderer) !u64 {
    try renderer.waitForWorker(0);
    const frame = renderer.submitted orelse return 0;
    return frame.pixels_drawn;
}

/// The pixels the passes of the backdrop filters of the last frame drew,
/// which a frame that keeps the picture of each draws only where something
/// behind it changed. Waits for the worker to finish that frame.
pub fn pixelsFiltered(renderer: *Renderer) !u64 {
    try renderer.waitForWorker(0);
    const frame = renderer.submitted orelse return 0;
    return frame.pixels_filtered;
}

/// The pixels of the layers of the effect groups that the last frame drew,
/// counted once for the records of each texture and once for each pass. A
/// frame that keeps a texture draws none of it. Waits for the worker to
/// finish that frame.
pub fn pixelsLayered(renderer: *Renderer) !u64 {
    try renderer.waitForWorker(0);
    const frame = renderer.submitted orelse return 0;
    return frame.pixels_layered;
}

fn areaOf(rect: scene.PixelRect) vk.Area {
    return .{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
}

/// The pixels both areas hold, or null when they share none.
fn meetArea(a: vk.Area, b: vk.Area) ?vk.Area {
    const rect = scene.PixelRect.intersect(.{ .x = a.x, .y = a.y, .w = a.w, .h = a.h }, .{ .x = b.x, .y = b.y, .w = b.w, .h = b.h });
    if (rect.isEmpty()) return null;
    return areaOf(rect);
}

/// Hands each 3D context that an item of `drawn` draws to
/// `scene.emitContext`, keeps where it stands and the runs of records it
/// draws in the frame's snapshot, and the map and the half-planes of each
/// run in the frame's buffer of planes.
fn placeContexts(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    const snapshot = &frame.snapshot;
    snapshot.contexts.clearRetainingCapacity();
    snapshot.runs.clearRetainingCapacity();
    frame.video.in_planes.clearRetainingCapacity();
    // A frame with no context then holds no run, which `draw` relies on to
    // pass over a frame of a scene with no 3D context.
    errdefer {
        snapshot.contexts.clearRetainingCapacity();
        snapshot.runs.clearRetainingCapacity();
        frame.video.in_planes.clearRetainingCapacity();
    }
    if (drawn.spatial.items.len == 0) return;
    const gpa = renderer.gpa;
    renderer.plane_vectors.clearRetainingCapacity();
    for (drawn.items.items, 0..) |item, index| {
        if (item.segment >= drawn.spatial.items.len) continue;
        for (drawn.spatial.items[item.segment].contexts.items, 0..) |context, which| {
            // One that draws nothing leaves the run around its record whole.
            if (!(context.box.w > 0) or context.record < item.first or context.record - item.first >= item.len) continue;
            const placement = drawn.placements.items[item.placement];
            const first_run: u32 = @intCast(snapshot.runs.items.len);
            var collector: Collector = .{ .renderer = renderer, .snapshot = snapshot, .drawn = drawn };
            try scene.emitContext(drawn, gpa, &renderer.half_planes, item.segment, @intCast(which), placement.offset, &collector);
            if (collector.failure) |failure| return failure;
            if (Video.is_enabled and drawn.videos.entries.items.len != 0) try renderer.splitRuns(frame, drawn, first_run);
            try snapshot.contexts.append(gpa, .{
                .item = @intCast(index),
                .record = context.record,
                .first_run = first_run,
                .end_run = @intCast(snapshot.runs.items.len),
                .box = .{ .x = placement.offset.x + context.box.x, .y = placement.offset.y + context.box.y, .w = context.box.w, .h = context.box.h },
            });
        }
    }
    const vectors = std.mem.sliceAsBytes(renderer.plane_vectors.items);
    try renderer.ensureCapacity(&frame.planes, vectors.len, .storage);
    @memcpy(frame.planes.bytes[0..vectors.len], vectors);
}

/// What `scene.emitContext` hands the runs of a context to: it keeps each
/// run in the snapshot and its map and half-planes in `plane_vectors`.
/// `drawItem` returns nothing, so the first allocation that fails waits in
/// `failure` for `placeContexts` to return it.
const Collector = struct {
    renderer: *Renderer,
    snapshot: *Snapshot,
    drawn: *const scene.Scene,
    failure: ?Allocator.Error = null,

    pub fn drawItem(collector: *Collector, item: scene.PlaneItem) void {
        if (collector.failure != null) return;
        collector.add(item) catch |err| {
            collector.failure = err;
        };
    }

    fn add(collector: *Collector, item: scene.PlaneItem) Allocator.Error!void {
        const gpa = collector.renderer.gpa;
        const vectors = &collector.renderer.plane_vectors;
        const plane: u32 = @intCast(vectors.items.len);
        try vectors.ensureUnusedCapacity(gpa, 3 + item.half_planes.len);
        const map: space.Homography = .of(item.matrix);
        for (map.h) |row| vectors.appendAssumeCapacity(.{ row[0], row[1], row[2], 0 });
        // The fragment stage measures in the plane's device pixels.
        const s = collector.drawn.scale;
        for (item.half_planes) |half| vectors.appendAssumeCapacity(.{ half.a, half.b, half.c * s, 0 });

        try collector.snapshot.runs.append(gpa, .{
            .segment = item.segment,
            .first = item.first,
            .len = item.len,
            .plane = plane,
            .half_planes = @intCast(item.half_planes.len),
            .opacity = item.opacity,
            .letter_shift = item.letter_shift,
        });
    }
};

/// Splits each run of the snapshot from `first` on at the videos it holds,
/// gives each of those a run of its own, and lists it for `Video.place`.
fn splitRuns(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene, first: u32) Allocator.Error!void {
    const runs = &frame.snapshot.runs;
    var at: usize = first;
    while (at < runs.items.len) : (at += 1) {
        const whole = runs.items[at];
        const end = whole.first + whole.len;
        const found = Video.findRecord(drawn, whole.segment, whole.first, end) orelse continue;
        // `video.vert` takes the scale from the map's third row.
        renderer.plane_vectors.items[whole.plane + 2][3] = drawn.scale;
        var before = whole;
        before.len = found.record - whole.first;
        var shown = whole;
        shown.first = Video.none;
        shown.len = 0;
        var after = whole;
        after.first = found.record + 1;
        after.len = end - after.first;
        const pieces = [_]Snapshot.PlaneDraw{ before, shown, after };
        const start = @intFromBool(before.len == 0);
        try runs.replaceRange(renderer.gpa, at, 1, pieces[start .. pieces.len - @intFromBool(after.len == 0)]);
        // What comes after the video is the next run to look at.
        at += 1 - start;
        const records = drawn.segments.items[whole.segment].records.items;
        const video = records[found.record];
        try frame.video.in_planes.append(renderer.gpa, .{
            .entry = found.entry,
            .record = video,
            .run = @intCast(at),
            .hides_last = before.len != 0 and video.hides(records[found.record - 1]),
        });
    }
}

/// Brings the frame's copy of every segment an item or a 3D context's run
/// draws up to date. A segment that changed is copied over its old run when
/// it fits, else after the used part. With no room left, the buffer starts
/// over with only this scene's segments, and grows first if they do not fit.
fn copySegments(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    const segments = drawn.segments.items;
    if (frame.slots.items.len < segments.len) {
        try frame.slots.appendNTimes(renderer.gpa, .{}, segments.len - frame.slots.items.len);
    }
    renderer.stats = .{};
    if (renderer.copyChanged(frame, drawn) and renderer.copyRunsChanged(frame, drawn)) return;

    var needed: usize = 0;
    renderer.nextDraw();
    inline for (.{ drawn.items.items, frame.snapshot.runs.items }) |uses| {
        for (uses) |use| {
            const slot = &frame.slots.items[use.segment];
            if (slot.draw == renderer.draws) continue;
            slot.draw = renderer.draws;
            needed += segments[use.segment].records.items.len;
        }
    }
    try renderer.ensureCapacity(&frame.instances, needed * @sizeOf(scene.Record), .vertex);
    for (frame.slots.items) |*slot| slot.is_copied = false;
    frame.used = 0;
    renderer.stats = .{};
    const fits = renderer.copyChanged(frame, drawn) and renderer.copyRunsChanged(frame, drawn);
    assert(fits);
}

/// Copies what changed of the segments the items draw, and returns whether
/// the buffer had room for all of it. The copies made before it ran out of
/// room stay valid.
fn copyChanged(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) bool {
    renderer.nextDraw();
    const capacity = frame.instances.bytes.len / @sizeOf(scene.Record);
    const copies = std.mem.bytesAsSlice(scene.Record, frame.instances.bytes[0 .. capacity * @sizeOf(scene.Record)]);
    for (drawn.items.items) |item| {
        if (item.len == 0) continue;
        if (!copySegment(renderer, frame, drawn, item.segment, copies)) return false;
    }
    return true;
}

/// `copyChanged` for the runs of 3D contexts, after it, in the same draw:
/// a segment that an item and a run both draw is copied once. A scene with
/// no 3D context costs a comparison.
inline fn copyRunsChanged(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) bool {
    return frame.snapshot.runs.items.len == 0 or renderer.copyRuns(frame, drawn);
}

/// Out of line, as `scene.paintSpatial` is, so that the loop over the
/// items keeps what it holds in registers. With the loop over the runs in
/// `copyChanged`, a draw of `vulkan-bench one-cell` with no run retired 109
/// instructions more, one for each item, to read a pointer back from the
/// stack.
noinline fn copyRuns(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) bool {
    const capacity = frame.instances.bytes.len / @sizeOf(scene.Record);
    const copies = std.mem.bytesAsSlice(scene.Record, frame.instances.bytes[0 .. capacity * @sizeOf(scene.Record)]);
    for (frame.snapshot.runs.items) |run| {
        if (!copySegment(renderer, frame, drawn, run.segment, copies)) return false;
    }
    return true;
}

/// Copies segment `index` into `copies` unless this draw has looked at it
/// already or its copy is up to date, and returns whether it had room.
inline fn copySegment(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene, index: u32, copies: []align(1) scene.Record) bool {
    const slot = &frame.slots.items[index];
    if (slot.draw == renderer.draws) return true;
    slot.draw = renderer.draws;
    const segment = &drawn.segments.items[index];
    const records = segment.records.items;
    const len: u32 = @intCast(records.len);
    if (slot.is_copied and slot.generation == segment.generation and slot.len == len) return true;
    if (!slot.is_copied or len > slot.capacity) {
        if (frame.used + len > copies.len) return false;
        slot.first = frame.used;
        slot.capacity = len;
        frame.used += len;
    }
    @memcpy(copies[slot.first..][0..len], records);
    slot.len = len;
    slot.generation = segment.generation;
    slot.is_copied = true;
    renderer.stats.records_uploaded += len;
    return true;
}

/// Moves `draws` on. When it wraps, no slot may keep a count that a later
/// draw will reach again.
fn nextDraw(renderer: *Renderer) void {
    renderer.draws +%= 1;
    if (renderer.draws != 0) return;
    for (&renderer.frames) |*frame| {
        for (frame.slots.items) |*slot| slot.draw = 0;
    }
    renderer.draws = 1;
}

/// The number of bytes the texels of `upload` take in `Scene.upload_bytes`.
fn texelBytes(upload: scene.AtlasUpload) usize {
    const texel_size: usize = switch (upload.format) {
        .a8 => 1,
        .rgba8 => 4,
    };
    return @as(usize, upload.rect.w) * upload.rect.h * texel_size;
}

/// Where the next upload starts in the staging buffer. A copy into an image
/// must start at a multiple of the texel size, and four suits both formats.
fn stagedOffset(end_of_previous: usize) usize {
    return std.mem.alignForward(usize, end_of_previous, 4);
}

/// Copies the texels of the scene's uploads to the frame's staging buffer,
/// where `recordUploads` finds them.
fn stageUploads(frame: *Frame, drawn: *const scene.Scene) void {
    var end: usize = 0;
    for (drawn.uploads.items) |upload| {
        const size = texelBytes(upload);
        if (size == 0) continue;
        const start = stagedOffset(end);
        end = start + size;
        @memcpy(frame.staging.bytes[start..end], drawn.upload_bytes.items[upload.start..][0..size]);
    }
}

/// Records the copies of the staged uploads into the atlases.
fn recordUploads(renderer: *const Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot) void {
    const zone = zui.trace.Zone.begin(.{ .src = @src(), .name = "upload" });
    defer zone.end();
    renderer.context.names.beginLabel(commands, "zui uploads");
    defer renderer.context.names.endLabel(commands);
    var has_uploads: [atlas_count]bool = @splat(false);
    for (drawn.uploads.items) |upload| {
        if (texelBytes(upload) != 0) has_uploads[@backingInt(upload.format)] = true;
    }
    var end: usize = 0;
    for (renderer.atlases, has_uploads, 0..) |atlas, has_upload, atlas_index| {
        if (!has_upload) continue;
        const view = atlas.image.?.view;
        commands.transition(view, .shader_read, .transfer_destination);
        end = 0;
        for (drawn.uploads.items) |upload| {
            const size = texelBytes(upload);
            if (size == 0) continue;
            const start = stagedOffset(end);
            end = start + size;
            if (@backingInt(upload.format) != atlas_index) continue;
            // `growAtlases` made the atlas large enough.
            assert(upload.page < atlas.pages);
            assert(@as(u32, upload.rect.x) + upload.rect.w <= scene.atlas_page_size);
            assert(@as(u32, upload.rect.y) + upload.rect.h <= atlas.rows);
            commands.copyBufferToImage(frame.staging, start, view, upload.page, .{
                .x = upload.rect.x,
                .y = upload.rect.y,
                .w = upload.rect.w,
                .h = upload.rect.h,
            });
        }
        commands.transition(view, .transfer_destination, .shader_read);
    }
}

/// Records the draw of each item that shows in `area`, from its segment's
/// copy in the instance buffer, with nothing drawn outside `area`.
fn recordItems(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, size: [2]u32, area: vk.Area) Allocator.Error!void {
    // The target's size in logical pixels, and not the scene's viewport. The
    // two differ when a window's size is not a whole number of device pixels,
    // or when a scene laid out for one size is drawn on a target of another.
    // Mapping by the target keeps one device pixel for each texel of a glyph.
    const viewport: geometry.Size = .{
        .w = @as(f32, @floatFromInt(size[0])) / drawn.scale,
        .h = @as(f32, @floatFromInt(size[1])) / drawn.scale,
    };
    // The placement whose scissor and constants are set, and whether
    // anything drawn with it can show.
    var placement_index: ?u32 = null;
    var is_visible = false;
    var constants: PushConstants = undefined;
    // The first context of `drawn.contexts` that a later item draws.
    var next_context: usize = 0;
    // The groups, in the order of their open records, and the first one no
    // item has reached. The records of a group draw into its texture, so
    // the walk passes over them, up to `resume_at`. A group inside another
    // draws with the one around it.
    const groups = frame.plan.draws.items;
    var next_group: usize = 0;
    var resume_at: ?Cursor = null;
    for (drawn.items.items, drawn.bounds.items, 0..) |item, bounds, index| {
        const first_context = next_context;
        while (next_context < drawn.contexts.items.len and drawn.contexts.items[next_context].item == index) next_context += 1;
        if (item.len == 0) continue;
        var first = item.first;
        const end = item.first + item.len;
        if (resume_at) |at| {
            if (at.item > index) continue;
            first = at.record;
            resume_at = null;
        }
        const placement = drawn.placements.items[item.placement];
        if (placement_index != item.placement) {
            placement_index = item.placement;
            const cut = if (scissor(placement.clip, drawn.scale, size)) |clip| meetArea(clip, area) else null;
            is_visible = cut != null and placement.opacity > 0;
            if (is_visible) {
                commands.setScissor(cut.?);
                const cuts = drawn.cutsOf(item.placement);
                constants = .{
                    .viewport = viewport,
                    .offset = placement.offset,
                    .scale = drawn.scale,
                    .opacity = placement.opacity,
                    .plane = cuts.first,
                    .half_planes = cuts.len,
                };
                commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
            }
        }
        // Each group that opens in this item draws whether or not the item
        // shows, since its records may stand in other items, and the walk
        // carries on after its close.
        while (true) {
            while (next_group < groups.len and groups[next_group].parent != Effects.none) next_group += 1;
            if (next_group == groups.len or groups[next_group].open_item != index) break;
            const group = groups[next_group];
            const group_index: u32 = @intCast(next_group);
            next_group += 1;
            if (is_visible and group.open_record > first) renderer.recordRun(commands, frame, drawn, item, drawn.contexts.items[first_context..next_context], first, group.open_record, constants, size, area);
            try renderer.recordGroup(commands, frame, drawn, group_index, size, area);
            commands.bindPipeline(renderer.pipeline, frame.set, frame.instances);
            if (group.close_item != index) {
                resume_at = .{ .item = group.close_item, .record = group.close_record + 1 };
                // Whatever item it closes in sets its placement again.
                placement_index = null;
                break;
            }
            first = group.close_record + 1;
            if (is_visible) {
                commands.setScissor((if (scissor(placement.clip, drawn.scale, size)) |clip| meetArea(clip, area) else null).?);
                commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
            }
        }
        if (resume_at != null) continue;
        if (!is_visible) continue;
        // Everything a segment draws is inside its bounds, so an item whose
        // segment reaches no pixel of the area draws nothing there. A scene
        // made by hand may leave the bounds empty, and draws all of it.
        const reach: scene.PixelRect = .of(.{ .x = placement.offset.x + bounds.x, .y = placement.offset.y + bounds.y, .w = bounds.w, .h = bounds.h }, drawn.scale, size);
        const is_bounded = bounds.w > 0 and bounds.h > 0;
        if (is_bounded and !reach.overlaps(.{ .x = area.x, .y = area.y, .w = area.w, .h = area.h })) continue;
        const contexts = drawn.contexts.items[first_context..next_context];
        if (contexts.len == 0) {
            if (end > first) commands.draw(4, end - first, frame.slots.items[item.segment].first + first);
            continue;
        }
        renderer.recordRun(commands, frame, drawn, item, contexts, first, end, constants, size, area);
    }
}

/// Draws the records of `item` from `first` up to `end`, in parts, with
/// each of `contexts` among them in place of its record. A group that
/// opens in the item ends a run, so a context before it draws as one
/// after it does.
fn recordRun(renderer: *const Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, item: scene.DrawItem, contexts: []const Snapshot.ContextDraw, first: u32, end: u32, constants: PushConstants, size: [2]u32, area: vk.Area) void {
    const first_instance = frame.slots.items[item.segment].first;
    var at = first;
    for (contexts) |context| {
        if (context.record < at or context.record >= end) continue;
        if (context.record > at) commands.draw(4, context.record - at, first_instance + at);
        at = context.record + 1;
        renderer.recordContext(commands, frame, drawn, context, constants, size, area);
    }
    if (end > at) commands.draw(4, end - at, first_instance + at);
}

/// A place among the records the items name: item `item`, and record
/// `record` of its segment.
const Cursor = struct { item: usize, record: u32 };

/// Records effect group `index` of the frame's plan, one that no group is
/// around, inside the area `area` of the target, while the target is being
/// drawn into: its backdrop filter, its records into its texture and its
/// filters, unless its layer keeps the texture, and its composite. A bare one
/// has the first alone. Leaves the target being drawn into, with no pipeline
/// of the renderer's bound.
fn recordGroup(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, index: u32, size: [2]u32, area: vk.Area) Allocator.Error!void {
    const effects = &renderer.effects;
    const group = frame.plan.draws.items[index];
    const steps = frame.plan.steps.items;
    const canvas = renderer.target.canvas();
    // A kept texture, under no backdrop or one whose kept picture the area
    // filters nothing of, composites inside the target's drawing as it
    // goes on, after the picture, which ends and begins nothing.
    const composites = steps[group.first_composite..group.end_composite];
    const has_backdrop = group.end_backdrop != group.first_backdrop;
    const is_backdrop_kept = !has_backdrop or (group.backdrop.mode != .none and !filtersIn(group.backdrop, rectOf(area)));
    if (is_backdrop_kept and (group.is_bare or (composites.len == 1 and effects.isKept(group)))) {
        const cuts = drawn.compositeCutsOf(index);
        if (has_backdrop) renderer.recordStepInto(commands, frame, drawn, steps[group.end_backdrop - 1], cuts, size, area);
        if (!group.is_bare) renderer.recordStepInto(commands, frame, drawn, composites[0], cuts, size, area);
        return;
    }
    commands.endRendering();
    try renderer.recordGroupSteps(commands, frame, drawn, index, size, area);
    commands.beginRendering(canvas, size, .keep);
}

/// Whether a kept backdrop filters anything in area `area` of the target.
fn filtersIn(backdrop: Effects.Backdrop, area: scene.PixelRect) bool {
    return switch (backdrop.mode) {
        .none => unreachable,
        .keep => false,
        .whole => area.overlaps(backdrop.box),
        .patch => !backdrop.exactIn(area).isEmpty(),
    };
}

/// Records the steps of effect group `index` of the frame's plan, while
/// nothing is being drawn into: its backdrop filter, its records into its
/// texture and its filters, unless its layer keeps the texture, and its
/// composite into the target or into the texture of the group around it. A
/// bare group has the first alone.
/// A texture whose records changed only where they draw, which `isPatched`
/// says, is drawn again only inside what the frame draws.
fn recordGroupSteps(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, index: u32, size: [2]u32, area: vk.Area) Allocator.Error!void {
    const effects = &renderer.effects;
    const group = frame.plan.draws.items[index];
    const steps = frame.plan.steps.items;
    // The backdrop's picture, its last step, draws where the composite
    // does, and the curves around the group cut both.
    const cuts = drawn.compositeCutsOf(index);
    const backdrop = steps[group.first_backdrop..group.end_backdrop];
    if (group.backdrop.mode != .none) {
        renderer.recordKeptBackdrop(commands, frame, drawn, index, size, area);
    } else if (backdrop.len != 0 and (group.holds_backdrop or backdrop[backdrop.len - 1].to != null or meetArea(areaOf(backdrop[backdrop.len - 1].rect), area) != null)) {
        // A picture into the target that the area does not meet draws
        // nothing there, and nothing else reads what its filters draw.
        const filters = if (group.holds_backdrop) backdrop else backdrop[0 .. backdrop.len - 1];
        for (filters) |step| {
            renderer.recordStep(commands, frame, drawn, step, .{}, size, area);
            if (step.what != .pass) continue;
            effects.forget(step.rect);
            frame.pixels_filtered += step.rect.pixels();
        }
        if (!group.holds_backdrop) renderer.recordStep(commands, frame, drawn, backdrop[backdrop.len - 1], cuts, size, area);
    }
    if (group.is_bare) return;
    if (!effects.isKept(group)) {
        if (renderer.isPatched(frame, index)) {
            // Every area of the frame at once, since the texture is then
            // kept for the areas after this one.
            for (frame.drawing.rects()) |rect| {
                const inside = rect.intersect(group.rect);
                if (inside.isEmpty()) continue;
                const patch = areaOf(Effects.shifted(.{ .x = @intCast(inside.x), .y = @intCast(inside.y), .w = inside.w, .h = inside.h }, group));
                try renderer.recordGroupRecords(commands, frame, drawn, index, size, area, patch);
                for (steps[group.first_step..group.end_step]) |step| {
                    if (meetArea(areaOf(step.rect), patch)) |cut| renderer.recordLayerPass(commands, frame, drawn, step, .{}, cut);
                }
            }
        } else {
            try renderer.recordGroupRecords(commands, frame, drawn, index, size, area, null);
            for (steps[group.first_step..group.end_step]) |step| renderer.recordStep(commands, frame, drawn, step, .{}, size, area);
        }
        // Its second homes may be those of groups inside it that closed.
        for (steps[group.first_step..group.end_step]) |step| effects.forget(step.rect);
        effects.forget(group.fold_home);
        try effects.keep(renderer.gpa, group);
    }
    for (steps[group.first_composite..group.end_composite]) |step| renderer.recordStep(commands, frame, drawn, step, cuts, size, area);
}

/// Whether the texture of group `index`, whose records changed, is drawn
/// again only inside what the frame draws: the group is local, as
/// `Effects.Draw.is_local` says, so the damage holds each pixel its change
/// reaches, its layer holds its texture at its home from an earlier
/// frame, and no group inside it composites over what that texture holds.
fn isPatched(renderer: *const Renderer, frame: *const Frame, index: u32) bool {
    const group = frame.plan.draws.items[index];
    if (!group.is_local or group.parent != Effects.none or !renderer.effects.holdsHome(group)) return false;
    for (frame.plan.runs.items[group.first_run..group.end_run]) |run| {
        if (run.owner == index and run.part != .records and run.part != .context and run.part != .video) return false;
    }
    return true;
}

/// Records the backdrop filter of group `index`, whose picture the texture
/// of the backdrops keeps, inside area `area` of the target, while nothing
/// is being drawn into: the filters of what is behind it, as much of them
/// as its mode asks of the area, and the picture from the texture.
fn recordKeptBackdrop(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, index: u32, size: [2]u32, area: vk.Area) void {
    const group = &frame.plan.draws.items[index];
    const backdrop = &group.backdrop;
    const target = rectOf(area);
    if (!target.overlaps(backdrop.box)) return;
    switch (backdrop.mode) {
        .none => unreachable,
        .keep => {},
        .whole => {
            renderer.recordBackdropFilters(commands, frame, drawn, group.*, backdrop.box, backdrop.box);
            // The other areas of the frame draw the picture this one
            // filtered.
            backdrop.mode = .keep;
        },
        .patch => {
            const out = backdrop.exactIn(target);
            if (!out.isEmpty()) renderer.recordBackdropFilters(commands, frame, drawn, group.*, backdrop.grow(out, 1), out);
        },
    }
    renderer.recordStep(commands, frame, drawn, frame.plan.steps.items[group.end_backdrop - 1], drawn.compositeCutsOf(index), size, area);
}

/// Records the filters of the kept backdrop of `group` over what the
/// target holds in `reads`, which holds every pixel that a pixel of `out`
/// reads, into the texture of the backdrops where it keeps `out`: the copy
/// of `reads` into the third layer, each pass but the last over the same
/// pixels of the backdrop's home, and the last over `out`. A pass reads what
/// the one before drew, and what it reads past `reads` it draws only outside
/// `out`.
fn recordBackdropFilters(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, group: Effects.Draw, reads: scene.PixelRect, out: scene.PixelRect) void {
    const backdrop = group.backdrop;
    const steps = frame.plan.steps.items[group.first_backdrop..group.end_backdrop];
    renderer.copyBehind(commands, steps[0].to, reads);
    const at_home = backdrop.movedTo(backdrop.home, reads);
    renderer.effects.forget(at_home);
    for (steps[1 .. steps.len - 1]) |step| {
        const cut = if (step.to == .kept) backdrop.movedTo(backdrop.place, out) else at_home;
        renderer.recordLayerPass(commands, frame, drawn, step, .{}, areaOf(cut));
        frame.pixels_filtered += cut.pixels();
    }
}

/// The pixels of the target that `area` names.
fn rectOf(area: vk.Area) scene.PixelRect {
    return .{ .x = area.x, .y = area.y, .w = area.w, .h = area.h };
}

/// Draws the records of effect group `index` at its home in its layer of
/// records, and its mask's at its home in the third, each placement moved
/// to the home, and the groups inside it where the plan's runs say. The
/// mask's home is cleared when the mask begins, and for each layer of a
/// folded mask. With `patch`, the records draw only in that part.
fn recordGroupRecords(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, index: u32, size: [2]u32, area: vk.Area, patch: ?vk.Area) Allocator.Error!void {
    const group = frame.plan.draws.items[index];
    const home = group.home;
    const region = patch orelse areaOf(home);
    frame.pixels_layered += rectOf(region).pixels();
    const shift = Effects.shiftOf(group);
    // The layer being drawn into, and whether the mask's home is clear.
    var drawing: ?Effects.Layer = group.records;
    var is_mask_clear = false;
    renderer.beginLayer(commands, frame, group.records);
    commands.setScissor(region);
    commands.clearArea(region, @splat(0));
    for (frame.plan.runs.items[group.first_run..group.end_run], group.first_run..) |run, run_index| {
        if (run.owner != index) continue;
        if (run.part == .nested) {
            if (frame.plan.draws.items[run.first].in_mask and !is_mask_clear) {
                renderer.clearMask(commands, frame, home, drawing);
                drawing = .third;
                is_mask_clear = true;
            }
            if (drawing) |layer| renderer.endLayer(commands, layer);
            drawing = null;
            try renderer.recordGroupSteps(commands, frame, drawn, run.first, size, area);
            continue;
        }
        if (run.part == .backdrop) {
            if (drawing) |layer| renderer.endLayer(commands, layer);
            drawing = null;
            renderer.recordStep(commands, frame, drawn, frame.plan.steps.items[run.first], .{}, size, area);
            continue;
        }
        if (run.part == .fold or run.part == .folded) {
            // The layer of the mask drawn before folds into the mask, from
            // the mask's home, cleared where the layer drew nothing.
            if (!is_mask_clear) {
                renderer.clearMask(commands, frame, home, drawing);
                drawing = .third;
            }
            if (drawing) |open| renderer.endLayer(commands, open);
            drawing = null;
            for (frame.plan.steps.items[run.first..run.end]) |step| renderer.recordStep(commands, frame, drawn, step, .{}, size, area);
            // The next layer clears the home first, and the last fold
            // leaves the mask there.
            is_mask_clear = run.part == .folded;
            continue;
        }
        const layer: Effects.Layer = if (run.part == .mask or run.part == .mask_context) .third else group.records;
        if (layer == .third and !is_mask_clear) {
            renderer.clearMask(commands, frame, home, drawing);
            is_mask_clear = true;
        } else if (drawing != layer) {
            if (drawing) |open| renderer.endLayer(commands, open);
            renderer.beginLayer(commands, frame, layer);
        }
        drawing = layer;
        const item = drawn.items.items[run.item];
        const placement = drawn.placements.items[item.placement];
        const cut = scene.filter_reach.Extent.scissored(placement.clip, drawn.scale).intersect(group.texture.held);
        if (cut.isEmpty()) continue;
        const shown = meetArea(areaOf(Effects.shifted(cut, group)), region) orelse continue;
        commands.setScissor(shown);
        // Each layer is as large as the plan reached in it, and the
        // vertex stage measures it by the viewport.
        const layer_size = renderer.effects.sizeOf(layer);
        const viewport: geometry.Size = .{
            .w = @as(f32, @floatFromInt(layer_size[0])) / drawn.scale,
            .h = @as(f32, @floatFromInt(layer_size[1])) / drawn.scale,
        };
        if (run.part == .context or run.part == .mask_context) {
            renderer.recordPieces(commands, frame, drawn.runs.items[run.first..run.end], drawn.scale, placement.opacity * run.opacity, layer_size);
            commands.bindVariant(renderer.pipeline, .flat);
            continue;
        }
        if (run.part == .video) {
            if (run.first == Video.none) continue;
            const cuts = drawn.runCutsOf(run_index);
            renderer.video.record(commands, &frame.video, run.first, .{
                .target = .{
                    .size = layer_size,
                    .scale = drawn.scale,
                    .opacity = placement.opacity * run.opacity,
                    .records = &renderer.pipeline,
                    .set = frame.set,
                },
                .offset = .{
                    .x = placement.offset.x + shift[0] / drawn.scale,
                    .y = placement.offset.y + shift[1] / drawn.scale,
                },
                .first_curve = cuts.first,
                .curve_count = cuts.len,
                .scissor = shown,
            });
            commands.bindPipeline(renderer.pipeline, frame.set, frame.instances);
            continue;
        }
        const cuts = drawn.runCutsOf(run_index);
        const constants: PushConstants = .{
            .viewport = viewport,
            .offset = .{
                .x = placement.offset.x + shift[0] / drawn.scale,
                .y = placement.offset.y + shift[1] / drawn.scale,
            },
            .scale = drawn.scale,
            .opacity = placement.opacity * run.opacity,
            .plane = cuts.first,
            .half_planes = cuts.len,
        };
        commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
        commands.draw(4, run.end - run.first, frame.slots.items[item.segment].first + run.first);
    }
    if (group.has_mask and !is_mask_clear) {
        renderer.clearMask(commands, frame, home, drawing);
        drawing = .third;
    }
    if (drawing) |open| renderer.endLayer(commands, open);
}

/// Clears `home` of the third layer, where a group's mask draws, and leaves
/// that layer being drawn into, in place of `drawing`.
fn clearMask(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, home: scene.PixelRect, drawing: ?Effects.Layer) void {
    if (drawing != .third) {
        if (drawing) |open| renderer.endLayer(commands, open);
        renderer.beginLayer(commands, frame, .third);
    }
    commands.setScissor(areaOf(home));
    commands.clearArea(areaOf(home), @splat(0));
}

/// Draws `pieces` of a 3D context through their planes into a target `size`
/// device pixels large, inside the scissor that is set, and leaves the
/// projective pipeline bound.
fn recordPieces(renderer: *const Renderer, commands: vk.CommandBuffer, frame: *Frame, pieces: []const Snapshot.PlaneDraw, scale: f32, opacity: f32, size: [2]u32) void {
    switch (Video.is_enabled and frame.video.in_planes.items.len != 0) {
        inline else => |has_videos| renderer.recordPiecesOf(has_videos, commands, frame, pieces, scale, opacity, size),
    }
}

/// `recordPieces` of a frame where a plane holds a video, if `has_videos`.
fn recordPiecesOf(renderer: *const Renderer, comptime has_videos: bool, commands: vk.CommandBuffer, frame: *Frame, pieces: []const Snapshot.PlaneDraw, scale: f32, opacity: f32, size: [2]u32) void {
    commands.bindVariant(renderer.pipeline, .projective);
    const viewport: geometry.Size = .{ .w = @as(f32, @floatFromInt(size[0])) / scale, .h = @as(f32, @floatFromInt(size[1])) / scale };
    for (pieces) |piece| {
        // The map places the records, so the offset moves only letters.
        const constants: PushConstants = .{
            .viewport = viewport,
            .offset = piece.letter_shift,
            .scale = scale,
            .opacity = opacity * piece.opacity,
            .plane = piece.plane,
            .half_planes = piece.half_planes,
        };
        if (!(constants.opacity > 0)) continue;
        if (has_videos and piece.len == 0) {
            if (piece.first == Video.none) continue;
            renderer.video.recordInPlane(commands, &frame.video, piece.first, .{
                .size = size,
                .scale = scale,
                .opacity = constants.opacity,
                .records = &renderer.pipeline,
                .set = frame.set,
            }, piece.plane, piece.half_planes);
            commands.bindPipeline(renderer.pipeline, frame.set, frame.instances);
            commands.bindVariant(renderer.pipeline, .projective);
            continue;
        }
        commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
        commands.draw(4, piece.len, frame.slots.items[piece.segment].first + piece.first);
    }
}

/// Starts drawing records into `layer`, at the size it was made, with the
/// renderer's pipeline.
fn beginLayer(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, layer: Effects.Layer) void {
    const view = renderer.effects.viewOf(layer);
    renderer.context.names.beginLabel(commands, "zui effect layer");
    commands.transition(view, .shader_read, .color_attachment);
    commands.beginRendering(view, renderer.effects.sizeOf(layer), .keep);
    commands.bindPipeline(renderer.pipeline, frame.set, frame.instances);
}

/// Ends drawing into `layer`, which the passes may then read.
fn endLayer(renderer: *Renderer, commands: vk.CommandBuffer, layer: Effects.Layer) void {
    commands.endRendering();
    commands.transition(renderer.effects.viewOf(layer), .color_attachment, .shader_read);
    renderer.context.names.endLabel(commands);
}

/// Records one step of a group: a copy of what the target holds into the
/// third layer, or a pass into a layer, which it clears first, or into the
/// target, cut to `area`. The curves of `cuts` cut what a pass draws.
fn recordStep(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, step: Effects.Step, cuts: Snapshot.Cuts, size: [2]u32, area: vk.Area) void {
    const effects = &renderer.effects;
    const canvas = renderer.target.canvas();
    switch (step.what) {
        .copy_behind => renderer.copyBehind(commands, step.to, step.rect),
        .pass => {
            const pipeline = effects.pipelineOf(step);
            if (step.to != null) {
                renderer.recordLayerPass(commands, frame, drawn, step, cuts, areaOf(step.rect));
            } else {
                const shown = meetArea(areaOf(step.rect), area) orelse return;
                commands.beginRendering(canvas, size, .keep);
                commands.setScissor(shown);
                commands.bindPipeline(pipeline, frame.set, frame.passes);
                pushPass(commands, pipeline, size, drawn.scale, cuts);
                commands.draw(4, 1, step.pass);
                commands.endRendering();
            }
        },
    }
}

/// Records the copy of `rect` of the target, or of layer `from`, into the
/// same pixels of the third layer.
fn copyBehind(renderer: *Renderer, commands: vk.CommandBuffer, from: ?Effects.Layer, rect: scene.PixelRect) void {
    const third = renderer.effects.viewOf(.third);
    // From the target, or from the texture of the group around.
    const source = if (from) |layer| renderer.effects.viewOf(layer) else renderer.target.canvas();
    const held: vk.Layout = if (from != null) .shader_read else .color_attachment;
    commands.transition(source, held, .transfer_source);
    commands.transition(third, .shader_read, .transfer_destination);
    commands.copyImage(source, third, &.{areaOf(rect)});
    commands.transition(third, .transfer_destination, .shader_read);
    commands.transition(source, .transfer_source, held);
}

/// Records a step's pass into its layer, cut to `cut` and by the curves of
/// `cuts`, which it clears first unless the step keeps what is there.
fn recordLayerPass(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, step: Effects.Step, cuts: Snapshot.Cuts, cut: vk.Area) void {
    const effects = &renderer.effects;
    const pipeline = effects.pipelineOf(step);
    const view = effects.viewOf(step.to.?);
    const layer_size = effects.sizeOf(step.to.?);
    frame.pixels_layered += rectOf(cut).pixels();
    commands.transition(view, .shader_read, .color_attachment);
    commands.beginRendering(view, layer_size, .keep);
    commands.setScissor(cut);
    if (!step.keeps) commands.clearArea(cut, @splat(0));
    commands.bindPipeline(pipeline, frame.set, frame.passes);
    pushPass(commands, pipeline, layer_size, drawn.scale, cuts);
    commands.draw(4, 1, step.pass);
    commands.endRendering();
    commands.transition(view, .color_attachment, .shader_read);
}

/// Records a step's pass into the target while the target is being drawn
/// into, cut to `area` and by the curves of `cuts`.
fn recordStepInto(renderer: *Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, step: Effects.Step, cuts: Snapshot.Cuts, size: [2]u32, area: vk.Area) void {
    const shown = meetArea(areaOf(step.rect), area) orelse return;
    const pipeline = renderer.effects.pipelineOf(step);
    commands.setScissor(shown);
    commands.bindPipeline(pipeline, frame.set, frame.passes);
    pushPass(commands, pipeline, size, drawn.scale, cuts);
    commands.draw(4, 1, step.pass);
}

/// Pushes the constants of a pass into a target `size` device pixels large,
/// whose rectangle has no offset, cut by the curves of `cuts`.
fn pushPass(commands: vk.CommandBuffer, pipeline: vk.Pipeline, size: [2]u32, scale: f32, cuts: Snapshot.Cuts) void {
    const constants: PushConstants = .{
        .viewport = .{ .w = @as(f32, @floatFromInt(size[0])) / scale, .h = @as(f32, @floatFromInt(size[1])) / scale },
        .offset = .{},
        .scale = scale,
        .opacity = 1,
        .plane = cuts.first,
        .half_planes = cuts.len,
    };
    commands.pushConstants(pipeline, std.mem.asBytes(&constants));
}

/// Records the runs of `context` through their planes, with the scissor
/// of the item that draws it, and then binds the flat pipeline and pushes
/// `constants` again for the rest of the item.
fn recordContext(renderer: *const Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const Snapshot, context: Snapshot.ContextDraw, constants: PushConstants, size: [2]u32, area: vk.Area) void {
    const reach: scene.PixelRect = .of(context.box, drawn.scale, size);
    if (!reach.overlaps(.{ .x = area.x, .y = area.y, .w = area.w, .h = area.h })) return;
    if (context.video != Video.none) {
        const placement = drawn.placements.items[drawn.items.items[context.item].placement];
        renderer.video.record(commands, &frame.video, context.video, .{
            .target = .{
                .size = size,
                .scale = constants.scale,
                .opacity = constants.opacity,
                .records = &renderer.pipeline,
                .set = frame.set,
            },
            .offset = constants.offset,
            .first_curve = constants.plane,
            .curve_count = constants.half_planes,
            // The item shows, so the two meet.
            .scissor = meetArea(scissor(placement.clip, drawn.scale, size).?, area).?,
        });
        commands.bindPipeline(renderer.pipeline, frame.set, frame.instances);
        commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
        return;
    }
    renderer.recordPieces(commands, frame, drawn.runs.items[context.first_run..context.end_run], constants.scale, constants.opacity, size);
    commands.bindVariant(renderer.pipeline, .flat);
    commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
}

/// The device pixels of a target `size` large that `clip`, in logical pixels,
/// lets through, or null when it lets none through. An edge between two
/// pixels moves to the nearer pixel boundary.
fn scissor(clip: geometry.Rect, scale: f32, size: [2]u32) ?vk.Area {
    const width: f32 = @floatFromInt(size[0]);
    const height: f32 = @floatFromInt(size[1]);
    const left = std.math.clamp(@round(clip.x * scale), 0, width);
    const top = std.math.clamp(@round(clip.y * scale), 0, height);
    const right = std.math.clamp(@round((clip.x + clip.w) * scale), 0, width);
    const bottom = std.math.clamp(@round((clip.y + clip.h) * scale), 0, height);
    // Written so that a NaN, which compares false, lets nothing through.
    if (!(right > left and bottom > top)) return null;
    return .{
        .x = @trunc(left),
        .y = @trunc(top),
        .w = @trunc(right - left),
        .h = @trunc(bottom - top),
    };
}

/// A color as the premultiplied floats a `UNORM` target is cleared with.
fn premultiply(color: geometry.Color) [4]f32 {
    const alpha = @as(f32, color.a) / 255;
    return .{
        @as(f32, color.r) / 255 * alpha,
        @as(f32, color.g) / 255 * alpha,
        @as(f32, color.b) / 255 * alpha,
        alpha,
    };
}

/// Returns what the last draw left in the target as premultiplied RGBA8,
/// row by row from the top. The caller owns the result. Asserts that a draw
/// made the window's swapchain.
pub fn readPixels(renderer: *Renderer, gpa: Allocator) ![]u8 {
    try renderer.waitIdle();
    const device = renderer.device;
    const window_readback: ?vk.Buffer = switch (renderer.target) {
        .headless => null,
        .window => |window| try .init(device, @as(usize, window.swapchain.size[0]) * window.swapchain.size[1] * 4, .transfer_destination),
        .unshown => unreachable,
    };
    defer if (window_readback) |readback| {
        var made = readback;
        made.deinit(device);
    };
    const readback = window_readback orelse renderer.target.headless.readback;
    const pixels = try gpa.alloc(u8, readback.bytes.len);
    errdefer gpa.free(pixels);

    const commands = try renderer.setup.begin();
    commands.copyImageToBuffer(renderer.target.canvas(), renderer.target.size(), readback);
    try renderer.setup.finish(renderer.context, renderer.io);
    @memcpy(pixels, readback.bytes);
    if (renderer.target.format() == .b8g8r8a8_unorm) {
        var index: usize = 0;
        while (index < pixels.len) : (index += 4) std.mem.swap(u8, &pixels[index], &pixels[index + 2]);
    }
    return pixels;
}

/// Turns pixels that `readPixels` returned into pixels with straight alpha,
/// in place. A picture file holds straight alpha, and so does what
/// `zui.image` writes.
pub fn unpremultiply(pixels: []u8) void {
    assert(pixels.len % 4 == 0);
    var index: usize = 0;
    while (index < pixels.len) : (index += 4) {
        const pixel = pixels[index..][0..4];
        const alpha: u32 = pixel[3];
        // Nothing shows through a pixel with no alpha, and an opaque one is
        // already its own color.
        if (alpha == 0 or alpha == 255) continue;
        for (pixel[0..3]) |*channel| {
            channel.* = @intCast(@min(255, (@as(u32, channel.*) * 255 + alpha / 2) / alpha));
        }
    }
}

test {
    _ = Context;
    _ = PipelineCache;
    _ = @import("test.zig");
    _ = @import("software_test.zig");
    _ = @import("space_test.zig");
    _ = @import("effects_test.zig");
    _ = @import("backdrop_test.zig");
    _ = @import("popup_test.zig");
    _ = @import("layered_glass_test.zig");
    _ = @import("round_clip_test.zig");
    _ = @import("gradient_test.zig");
    _ = @import("paint_modes_test.zig");
    _ = @import("memory_test.zig");
    _ = @import("room_test.zig");
    if (Video.is_enabled) {
        _ = @import("video_test.zig");
        _ = @import("video_room_test.zig");
    }
}
