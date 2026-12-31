//! How the Vulkan renderer draws a video record with a pipeline of its own.
//! A picture in memory is NV12, 12 bits a texel, copied once into the
//! video's textures. A picture the GPU decoded is sampled in FFmpeg's image,
//! and the frame's submission waits for the decoder by its semaphore. Without
//! `-Dvideo`, `is_enabled` is false and each function returns at once.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const geometry = zui.geometry;
const scene = zui.scene;
const Player = zui.video.Player;
const Context = @import("Context.zig");
const vk = @import("ffi/vk.zig");
const ffi = @import("ffi/video.zig");
const Video = @This();

const log = std.log.scoped(.vulkan);

pub const is_enabled = zui.video.has_files;

/// What `Draw.none` is to a list of draws: no draw.
pub const none = std.math.maxInt(u32);

const vertex_shader: [@embedFile("video.vert.spv").len]u8 align(4) = @embedFile("video.vert.spv").*;
const fragment_shader: [@embedFile("video.frag.spv").len]u8 align(4) = @embedFile("video.frag.spv").*;

/// The SPIR-V that the pipelines of a video are made from, none where no video plays.
pub const shaders: []const []const u8 = if (is_enabled) &.{ &vertex_shader, &fragment_shader } else &.{};

/// How many pictures can have their planes named at once: the textures of
/// the videos a window shows, and each image a GPU decoder of one of them
/// writes its pictures into in turn, which is a few more than the pictures
/// its codec refers back to.
const max_sets = 256;

/// Made when a frame first draws a video.
pipeline: ?ffi.Pipeline = null,
/// The variant that draws a video where it lies flat, made with `pipeline`.
flat: ?ffi.Pipeline.Variant = null,
/// The variant that draws one through a plane, made when a frame first does.
projective: ?ffi.Pipeline.Variant = null,
/// The textures of each video the renderer drew.
textures: std.ArrayList(Texture) = .empty,
/// Textures no video draws any more, which a frame in flight may still
/// read.
retired: std.ArrayList(Retired) = .empty,
/// How many frames `place` was called for.
placed: u64 = 0,
/// The device as a decoder takes it, once `place` has looked for it.
gpu: ?Player.File.Gpu = null,
has_looked: bool = false,
stats: Stats = .{},

/// What the renderer counted, for a test or a report.
pub const Stats = struct {
    /// Pictures copied into textures.
    uploads: u64 = 0,
    /// The bytes of those pictures.
    upload_bytes: u64 = 0,
    /// Pictures drawn from the image the GPU decoded them into, counted
    /// once for each frame that drew one.
    sampled: u64 = 0,
    /// Images of a decoder that the renderer made views of.
    borrowed: u64 = 0,
};

/// The two planes of one video's picture.
const Texture = struct {
    /// The entry of the scene's videos it is for, and the entry's
    /// generation then.
    index: u32,
    generation: u32,
    source: Source,
    set: ffi.Set,
    /// The picture its planes hold, or zero before the first.
    stamp: u64 = 0,
    /// How the picture it holds turns into colors, and where its color
    /// differences lie.
    color: zui.video.Color = .{},
    lies: [2]f32 = .{ 0, 0 },

    const Source = union(enum) {
        /// Textures of the renderer's, which it copies pictures into: one
        /// of luma and one of pairs of color differences, or the one of a
        /// picture stored as RGBA.
        own: struct { layout: Layout, luma: vk.Image, chroma: ?vk.Image },
        /// Views of an image that a GPU decoder writes pictures into,
        /// which FFmpeg owns.
        borrowed: struct { image: u64, pool: u64, planes: ffi.Planes },
    };

    /// What decides the textures a picture needs.
    const Layout = struct {
        width: u32,
        height: u32,
        /// How many pairs of color differences it has across and down.
        pairs: [2]u32,
        samples: Samples,

        const Samples = enum {
            /// A byte each, in two planes.
            bytes,
            /// Two bytes each, in two planes.
            deep,
            /// Red, green, blue and alpha in one texture.
            rgba,
        };

        fn of(picture: *const Player.Picture) Layout {
            return .{
                .width = picture.width,
                .height = picture.height,
                .pairs = if (picture.format == .rgba) .{ 0, 0 } else picture.chromaSize(),
                .samples = if (picture.format == .rgba) .rgba else if (picture.sampleLen() == 2) .deep else .bytes,
            };
        }
    };

    fn deinit(texture: *Texture, device: vk.Device, pipeline: ffi.Pipeline) void {
        pipeline.freeSet(device, texture.set);
        switch (texture.source) {
            .own => |*own| {
                own.luma.deinit(device);
                if (own.chroma) |*chroma| chroma.deinit(device);
            },
            .borrowed => |*borrowed| borrowed.planes.deinit(device),
        }
        texture.* = undefined;
    }
};

const Retired = struct {
    texture: Texture,
    /// The frame `place` retired it at.
    at: u64,
};

/// What one frame in flight holds of the videos it draws.
pub const Frame = struct {
    /// The pictures on their way to the textures.
    staging: ?vk.Buffer = null,
    uploads: std.ArrayList(Upload) = .empty,
    draws: std.ArrayList(Draw) = .empty,
    /// The video records in the frame's planes, which the renderer lists
    /// before `place`.
    in_planes: std.ArrayList(InPlane) = .empty,
    /// The pictures it samples from the images a GPU decoded them into,
    /// each kept from being decoded over until the GPU has finished the
    /// frame.
    holds: std.ArrayList(Hold) = .empty,
    /// The semaphores of those images, which the frame's submission waits
    /// for and signals.
    timelines: std.ArrayList(ffi.Timeline) = .empty,
    /// Moves those images to the sampled layout, from the renderer's pool.
    /// Made for the first picture that a decoder left in another.
    moves: ?vk.CommandBuffer = null,

    /// The GPU must have finished the frame.
    pub fn deinit(frame: *Frame, gpa: Allocator, device: vk.Device) void {
        if (frame.staging) |*staging| staging.deinit(device);
        frame.release();
        frame.uploads.deinit(gpa);
        frame.draws.deinit(gpa);
        frame.in_planes.deinit(gpa);
        frame.holds.deinit(gpa);
        frame.timelines.deinit(gpa);
        frame.* = undefined;
    }

    /// Whether the frame holds nothing of a video, so that a scene with
    /// none needs no `place` for it.
    pub fn isIdle(frame: *const Frame) bool {
        return frame.draws.items.len == 0 and frame.uploads.items.len == 0 and frame.holds.items.len == 0;
    }

    fn release(frame: *Frame) void {
        if (!is_enabled) return;
        for (frame.holds.items) |hold| hold.player.release(hold.slot);
        frame.holds.clearRetainingCapacity();
    }

    /// As `release`, but for the pictures of a player that was destroyed, whose
    /// images go with its last hold. `place` retires the views of them first. The
    /// GPU must have finished the frame.
    pub fn releaseLive(frame: *Frame) void {
        if (!is_enabled) return;
        var kept: usize = 0;
        for (frame.holds.items) |hold| {
            if (hold.player.is_destroyed) {
                frame.holds.items[kept] = hold;
                kept += 1;
            } else hold.player.release(hold.slot);
        }
        frame.holds.shrinkRetainingCapacity(kept);
    }
};

/// A picture on the GPU that a frame samples.
const Hold = struct {
    player: *Player,
    slot: u8,

    fn image(held: Hold) Player.File.Image {
        return held.player.pictureAt(held.slot).held.image.?;
    }

    fn isBefore(_: void, a: Hold, b: Hold) bool {
        return @intFromPtr(a.player) < @intFromPtr(b.player);
    }
};

/// A picture to copy from the frame's staging buffer into a texture.
const Upload = struct {
    luma: vk.ImageView,
    /// Null for a picture stored as RGBA, which is one texture.
    chroma: ?vk.ImageView,
    width: u32,
    height: u32,
    pairs: [2]u32,
    /// Where the luma, or the RGBA, and the color differences start in
    /// the staging buffer.
    offsets: [2]usize,
    /// Whether the planes hold a picture already, and so are laid out for
    /// a shader to read.
    is_filled: bool,
    /// The picture's bytes where the player keeps them, plane by plane,
    /// which only `place` reads, before it returns.
    planes: [2][]const u8,
};

/// A video record that a plane of a 3D rendering context draws.
pub const InPlane = struct {
    /// The entry of the scene's videos.
    entry: u32,
    record: scene.Record,
    /// The run of the frame's planes that draws it, by its index.
    run: u32,
    /// Whether an opaque picture of it hides the last record of the run
    /// before, as `scene.Record.hides` says.
    hides_last: bool,
};

pub const Found = struct {
    /// The record, by its index in its segment.
    record: u32,
    /// The entry of the scene's videos.
    entry: u32,
};

/// The first record of segment `segment` from `first` up to `end` that draws
/// a video with a player, or null when none does.
pub fn findRecord(drawn: *const scene.Scene, segment: u32, first: u32, end: u32) ?Found {
    const records = drawn.segments.items[segment].records.items;
    var found: ?Found = null;
    for (drawn.videos.entries.items, 0..) |entry, index| {
        if (entry.player == null) continue;
        for (entry.places.items) |noted| {
            if (noted.segment != segment or noted.record < first or noted.record >= end) continue;
            if (found) |nearest| if (nearest.record <= noted.record) continue;
            const drawn_entry = records[noted.record].videoIndex() orelse continue;
            if (drawn_entry == index) found = .{ .record = noted.record, .entry = @intCast(index) };
        }
    }
    return found;
}

/// What a copy from a buffer into a texture starts at a multiple of: the
/// bytes of the widest texel a picture has, which is a pair of samples of
/// two bytes, or four bytes of RGBA.
const staging_alignment = 4;

/// One video record of the frame's items, or of its planes.
pub const Draw = struct {
    place: Place,
    /// The box that cuts the picture, in its segment's coordinates, and the
    /// part of the video that would fill it, which ends before 0 or after 1
    /// where the box is larger than the picture.
    rect: geometry.Rect,
    part: [4]f32,
    /// The record's rectangle where `rect` is larger: only its pixels draw.
    within: ?geometry.Rect,
    /// In logical pixels.
    radii: [4]f32,
    alpha: f32,
    turns: u2,
    color: zui.video.Color,
    /// Whether the picture is stored as RGBA, and its colors are read as
    /// they are.
    is_rgba: bool = false,
    /// How far a pair of color differences lies before the middle of its
    /// texels, across and down, in pairs.
    lies: [2]f32 = .{ 0, 0 },
    /// The part of the planes across and down that the picture is. An
    /// image of a GPU decoder is larger than its picture.
    extent: [2]f32 = .{ 1, 1 },
    /// Whether the picture hides the last record of the run before it.
    hides_last: bool = false,
    set: ffi.Set,

    pub const Place = union(enum) {
        item: struct {
            /// The item, by its index among the scene's items, and the
            /// record, by its index in the item's segment.
            item: u32,
            record: u32,
            /// Where the record draws, in window coordinates, for the
            /// renderer to cull it by.
            box: geometry.Rect,
        },
        /// The run of the frame's planes, by its index.
        run: u32,
    };

    /// The draw of `shown` before the picture is known.
    fn init(at: Place, shown: scene.Record) Draw {
        const steps: f32 = scene.Record.fixed_steps;
        const cut = shown.videoCut();
        return .{
            .place = at,
            .rect = cut.box,
            .part = if (cut.is_larger) partIn(cut, shown.rect) else cut.part,
            .within = if (cut.is_larger) shown.rect else null,
            .radii = scene.fitRadii(.{
                @as(f32, @floatFromInt(shown.a[0])) / steps,
                @as(f32, @floatFromInt(shown.a[1])) / steps,
                @as(f32, @floatFromInt(shown.a[2])) / steps,
                @as(f32, @floatFromInt(shown.a[3])) / steps,
            }, cut.box.w, cut.box.h),
            .alpha = @as(f32, @floatFromInt(shown.end_color.a)) / 255,
            .turns = 0,
            .color = .{},
            .set = undefined,
        };
    }
};

pub fn deinit(video: *Video, gpa: Allocator, device: vk.Device) void {
    if (!is_enabled) return;
    if (video.pipeline) |*pipeline| {
        for (video.textures.items) |*texture| texture.deinit(device, pipeline.*);
        for (video.retired.items) |*retired| retired.texture.deinit(device, pipeline.*);
        pipeline.deinit(device);
    }
    if (video.flat) |*flat| flat.deinit(device);
    if (video.projective) |*projective| projective.deinit(device);
    video.textures.deinit(gpa);
    video.retired.deinit(gpa);
    video.* = undefined;
}

pub const Options = struct {
    io: std.Io,
    context: *Context,
    device: vk.Device,
    sampler: vk.Sampler,
    /// The renderer's pipeline of the records.
    records: *const vk.Pipeline,
    target_format: vk.Format,
    /// The renderer's counts of textures and staging buffers to refuse, as
    /// `Renderer.image_failures` and `Renderer.buffer_failures` say.
    image_failures: ?*std.atomic.Value(u32) = null,
    buffer_failures: ?*std.atomic.Value(u32) = null,
};

/// Lists in `frame` the draw of each video record that `drawn` draws and of
/// each that `Frame.in_planes` names, with an upload when its texture lacks
/// the player's picture, and starts a player no renderer drew before decoding.
/// The GPU must have finished what `frame` held before. Without room it fails
/// as though it had not been called.
pub fn place(video: *Video, gpa: Allocator, options: Options, frame: *Frame, drawn: *const scene.Scene) (vk.Error || Allocator.Error)!void {
    if (!is_enabled) return;
    const device = options.device;
    frame.uploads.clearRetainingCapacity();
    frame.draws.clearRetainingCapacity();
    video.placed += 1;
    errdefer video.unplace(frame);
    if (!video.has_looked) {
        video.has_looked = true;
        if (device.decoding) |*decoding| video.gpu = decoding.gpu(options.context.instance, device, &options.context.queue_lock);
    }
    const made: ffi.Pipeline.Options = .{
        .vertex = &vertex_shader,
        .fragment = &fragment_shader,
        .records = options.records,
        .target_format = options.target_format,
        .sets = max_sets,
        .cache = options.context.pipeline_cache.cache,
    };
    if (video.pipeline == null) video.pipeline = try .init(device, made);
    const pipeline = video.pipeline.?;
    if (video.flat == null) video.flat = try makeVariant(pipeline, options, made, .flat);
    if (video.projective == null and frame.in_planes.items.len != 0) video.projective = try makeVariant(pipeline, options, made, .projective);
    // Before the holds go, since the release of a player's last hold may
    // free the player, and with it the images that retired views are of.
    video.collect(device, pipeline, drawn);
    frame.release();

    // The pictures to upload, and how many bytes they are, before the
    // staging buffer is made large enough for them.
    var staged: usize = 0;
    for (drawn.videos.entries.items, 0..) |entry, index| {
        const player = entry.player orelse continue;
        if (entry.places.items.len == 0) continue;
        const first_draw = frame.draws.items.len;
        for (entry.places.items) |at| try listDraws(gpa, frame, drawn, at, @intCast(index));
        for (frame.in_planes.items) |shown| {
            if (shown.entry != index) continue;
            try frame.draws.append(gpa, .init(.{ .run = shown.run }, shown.record));
            frame.draws.items[frame.draws.items.len - 1].hides_last = shown.hides_last;
        }
        if (frame.draws.items.len == first_draw) continue;
        player.begin(.{ .format = .planes, .is_deep = true, .gpu = video.gpu });
        const picture = player.showing() orelse {
            frame.draws.shrinkRetainingCapacity(first_draw);
            continue;
        };
        if (picture.format == .gpu) {
            const image = picture.held.image.?;
            const borrowed = video.borrow(gpa, frame, device, pipeline, options.sampler, @intCast(index), entry.generation, image) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                else => |e| none: {
                    log.warn("no view of a video's picture on the GPU, which draws nothing: {t}", .{e});
                    break :none null;
                },
            };
            const texture = borrowed orelse {
                frame.draws.shrinkRetainingCapacity(first_draw);
                continue;
            };
            // `borrow` made room for both.
            frame.holds.appendAssumeCapacity(.{ .player = player, .slot = player.hold().? });
            video.stats.sampled += 1;
            const extent: [2]f32 = .{
                @as(f32, @floatFromInt(picture.width)) / @as(f32, @floatFromInt(image.width)),
                @as(f32, @floatFromInt(picture.height)) / @as(f32, @floatFromInt(image.height)),
            };
            for (frame.draws.items[first_draw..]) |*draw| {
                draw.set = texture.set;
                draw.color = picture.color;
                draw.lies = picture.siting.offset(picture.chroma_shift);
                draw.turns = player.info.turns;
                draw.extent = extent;
            }
            continue;
        }
        if (picture.width == 0 or picture.height == 0) {
            frame.draws.shrinkRetainingCapacity(first_draw);
            continue;
        }
        // An RGB picture shown while the player waits for its first picture
        // for this renderer was decoded for the renderer before. Copying it
        // would leave an RGBA staging buffer and texture behind, so it draws
        // nothing unless a texture already holds it, as after a seek in an RGB
        // file.
        if (picture.format == .rgba and player.awaits_picture and video.find(@intCast(index), entry.generation) == null) {
            frame.draws.shrinkRetainingCapacity(first_draw);
            continue;
        }
        const texture = video.textureFor(gpa, device, pipeline, options.sampler, @intCast(index), entry.generation, picture, options.image_failures) catch |err| switch (err) {
            error.OutOfMemory, error.OutOfDeviceMemory => |e| return e,
            else => |e| {
                log.warn("no texture for a video, which draws nothing: {t}", .{e});
                frame.draws.shrinkRetainingCapacity(first_draw);
                continue;
            },
        };
        const own = &texture.source.own;
        if (texture.stamp != picture.stamp) {
            const planes: [2][]const u8 = if (own.chroma == null) .{ picture.bytes, &.{} } else .{ picture.luma(), picture.chroma() };
            const second = std.mem.alignForward(usize, staged + planes[0].len, staging_alignment);
            try frame.uploads.append(gpa, .{
                .luma = own.luma.view,
                .chroma = if (own.chroma) |chroma| chroma.view else null,
                .width = picture.width,
                .height = picture.height,
                .pairs = own.layout.pairs,
                .offsets = .{ staged, second },
                .is_filled = texture.stamp != 0,
                .planes = planes,
            });
            staged = std.mem.alignForward(usize, second + planes[1].len, staging_alignment);
            texture.stamp = picture.stamp;
            texture.color = picture.color;
            texture.lies = picture.siting.offset(picture.chroma_shift);
        }
        for (frame.draws.items[first_draw..]) |*draw| {
            draw.set = texture.set;
            draw.color = texture.color;
            draw.is_rgba = own.chroma == null;
            draw.lies = texture.lies;
            draw.turns = player.info.turns;
            if (picture.has_alpha) draw.hides_last = false;
        }
    }
    if (frame.uploads.items.len == 0) return;
    if (frame.staging == null or frame.staging.?.bytes.len < staged) {
        if (frame.staging) |*staging| staging.deinit(device);
        frame.staging = null;
        if (vk.takeRefusal(options.buffer_failures)) return error.OutOfDeviceMemory;
        frame.staging = try .init(device, staged, .transfer_source);
    }
    // The one copy the renderer makes of a picture in memory.
    for (frame.uploads.items) |upload| {
        for (upload.planes, upload.offsets) |plane, offset| @memcpy(frame.staging.?.bytes[offset..][0..plane.len], plane);
        video.stats.uploads += 1;
        video.stats.upload_bytes += upload.planes[0].len + upload.planes[1].len;
    }
}

/// Makes `variant` from the context's pipeline cache, and saves the cache
/// when the driver compiled it.
fn makeVariant(pipeline: ffi.Pipeline, options: Options, made: ffi.Pipeline.Options, variant: vk.Pipeline.Variant) vk.Error!ffi.Pipeline.Variant {
    const result = try pipeline.initVariant(options.device, made, variant);
    options.context.savePipelineCache(options.io) catch |err| log.info("the pipeline cache is not saved: {t}", .{err});
    return result;
}

/// Undoes the last `place` of `frame`, whose frame is not drawn: each
/// texture forgets the picture it was to take, so that the next `place`
/// uploads it, and a texture retired then waits for the next.
pub fn unplace(video: *Video, frame: *Frame) void {
    if (!is_enabled) return;
    video.placed -= 1;
    for (frame.uploads.items) |upload| {
        for (video.textures.items) |*texture| {
            if (texture.source == .own and texture.source.own.luma.view.handle == upload.luma.handle) texture.stamp = 0;
        }
    }
    frame.uploads.clearRetainingCapacity();
}

/// Appends to the draws of `frame` each item of `drawn` that holds the
/// record at `at`, which stands for entry `index` of the scene's videos.
fn listDraws(gpa: Allocator, frame: *Frame, drawn: *const scene.Scene, at: zui.video.Table.Place, index: u32) Allocator.Error!void {
    const segments = drawn.segments.items;
    if (at.segment >= segments.len or at.record >= segments[at.segment].records.items.len) return;
    const shown = segments[at.segment].records.items[at.record];
    if (shown.videoIndex() != index) return;
    for (drawn.items.items, 0..) |item, item_index| {
        if (item.segment != at.segment or at.record < item.first or at.record - item.first >= item.len) continue;
        const offset = drawn.placements.items[item.placement].offset;
        try frame.draws.append(gpa, .init(.{ .item = .{
            .item = @intCast(item_index),
            .record = at.record,
            .box = .{ .x = shown.rect.x + offset.x, .y = shown.rect.y + offset.y, .w = shown.rect.w, .h = shown.rect.h },
        } }, shown));
    }
}

/// The part of the video that would fill the box of `cut`, whose own part
/// fills `rect`.
fn partIn(cut: scene.Record.VideoCut, rect: geometry.Rect) [4]f32 {
    const share = .{ (cut.part[2] - cut.part[0]) / rect.w, (cut.part[3] - cut.part[1]) / rect.h };
    return .{
        cut.part[0] - (rect.x - cut.box.x) * share[0],
        cut.part[1] - (rect.y - cut.box.y) * share[1],
        cut.part[2] + (cut.box.x + cut.box.w - rect.x - rect.w) * share[0],
        cut.part[3] + (cut.box.y + cut.box.h - rect.y - rect.h) * share[1],
    };
}

test partIn {
    // Half of the video in a box that is twice as high as what it shows.
    const cut: scene.Record.VideoCut = .{ .box = .{ .x = 10, .y = 0, .w = 50, .h = 40 }, .part = .{ 0.5, 0, 1, 1 }, .is_larger = true };
    try std.testing.expectEqual([4]f32{ 0.5, -0.5, 1, 1.5 }, partIn(cut, .{ .x = 10, .y = 10, .w = 50, .h = 20 }));
}

/// The pixels of a target `size` device pixels large whose centers lie in
/// `rect`, which is in device pixels too, as a triangle of it covers them.
fn pixelsIn(rect: geometry.Rect, size: [2]u32) scene.PixelRect {
    const left = edge(rect.x, size[0]);
    const top = edge(rect.y, size[1]);
    return .{ .x = left, .y = top, .w = edge(rect.x + rect.w, size[0]) - left, .h = edge(rect.y + rect.h, size[1]) - top };
}

/// The first pixel whose center is at or past `at`, of `count` in a row.
fn edge(at: f32, count: u32) u32 {
    return @intFromFloat(std.math.clamp(@ceil(at - 0.5), 0, @as(f32, @floatFromInt(count))));
}

test pixelsIn {
    try std.testing.expectEqual(scene.PixelRect{ .x = 1, .y = 1, .w = 3, .h = 4 }, pixelsIn(.{ .x = 0.6, .y = 1.5, .w = 3.4, .h = 4 }, .{ 10, 10 }));
    try std.testing.expectEqual(scene.PixelRect{ .x = 0, .y = 0, .w = 10, .h = 10 }, pixelsIn(.{ .x = -5, .y = -5, .w = 50, .h = 50 }, .{ 10, 10 }));
}

/// Retires the texture of each video that is gone, and destroys the
/// textures retired before the frame the GPU has just finished.
fn collect(video: *Video, device: vk.Device, pipeline: ffi.Pipeline, drawn: *const scene.Scene) void {
    var kept: usize = 0;
    for (video.retired.items) |*retired| {
        // The caller waited for the frame it reuses, and the worker holds
        // at most the one after it, which `place` listed no draw of this
        // texture for.
        if (retired.at < video.placed) {
            retired.texture.deinit(device, pipeline);
            continue;
        }
        video.retired.items[kept] = retired.*;
        kept += 1;
    }
    video.retired.shrinkRetainingCapacity(kept);
    const entries = drawn.videos.entries.items;
    var at: usize = 0;
    while (at < video.textures.items.len) {
        const texture = video.textures.items[at];
        const is_live = texture.index < entries.len and entries[texture.index].player != null and entries[texture.index].generation == texture.generation;
        if (is_live) {
            at += 1;
            continue;
        }
        video.retire(at);
    }
}

fn find(video: *Video, index: u32, generation: u32) ?*Texture {
    for (video.textures.items) |*texture| {
        if (texture.index == index and texture.generation == generation and texture.source == .own) return texture;
    }
    return null;
}

/// Moves texture `at` to the retired ones, which `reserve` made room for.
fn retire(video: *Video, at: usize) void {
    video.retired.appendAssumeCapacity(.{ .texture = video.textures.swapRemove(at), .at = video.placed });
}

/// Makes room for one more texture, and for every texture to be retired.
fn reserve(video: *Video, gpa: Allocator) Allocator.Error!void {
    try video.textures.ensureUnusedCapacity(gpa, 1);
    try video.retired.ensureTotalCapacity(gpa, video.retired.items.len + video.textures.items.len + 1);
}

/// The views of `image`, which a GPU decoder wrote the picture of entry
/// `index` into, made the first time a picture is in that image. Null
/// when the frame samples as many images of decoders as one submission
/// can wait for.
fn borrow(video: *Video, gpa: Allocator, frame: *Frame, device: vk.Device, pipeline: ffi.Pipeline, sampler: vk.Sampler, index: u32, generation: u32, image: Player.File.Image) (vk.Error || Allocator.Error)!?*Texture {
    if (frame.holds.items.len == ffi.max_timelines) return null;
    try frame.holds.ensureUnusedCapacity(gpa, 1);
    try frame.timelines.ensureTotalCapacity(gpa, frame.holds.items.len + 1);
    var found: ?usize = null;
    var at: usize = 0;
    while (at < video.textures.items.len) {
        const texture = &video.textures.items[at];
        if (texture.index != index or texture.generation != generation or texture.source != .borrowed) {
            at += 1;
            continue;
        }
        const borrowed = texture.source.borrowed;
        if (borrowed.pool != image.pool) {
            // The decoder made its images again, as it does when the size
            // of the pictures changes, and those of the pool before are
            // gone or going.
            video.retire(at);
            continue;
        }
        if (borrowed.image == image.handle) found = at;
        at += 1;
    }
    if (found) |known| return &video.textures.items[known];
    try video.reserve(gpa);
    var planes: ffi.Planes = try .init(device, image.handle, image.is_deep);
    errdefer planes.deinit(device);
    const set = try pipeline.allocateSet(device, sampler, planes.luma, planes.chroma);
    video.textures.appendAssumeCapacity(.{
        .index = index,
        .generation = generation,
        .source = .{ .borrowed = .{ .image = image.handle, .pool = image.pool, .planes = planes } },
        .set = set,
    });
    video.stats.borrowed += 1;
    return &video.textures.items[video.textures.items.len - 1];
}

/// The texture of entry `index`, laid out as `picture` is, which it makes
/// when the entry has none or one of another size, depth or kind: a file
/// may change the size of its pictures as it plays.
fn textureFor(video: *Video, gpa: Allocator, device: vk.Device, pipeline: ffi.Pipeline, sampler: vk.Sampler, index: u32, generation: u32, picture: *const Player.Picture, refusals: ?*std.atomic.Value(u32)) (vk.Error || Allocator.Error)!*Texture {
    const layout: Texture.Layout = .of(picture);
    if (video.find(index, generation)) |texture| {
        if (std.meta.eql(texture.source.own.layout, layout)) return texture;
        const at = (@intFromPtr(texture) - @intFromPtr(video.textures.items.ptr)) / @sizeOf(Texture);
        video.retire(at);
    }
    try video.reserve(gpa);
    if (vk.takeRefusal(refusals)) return error.OutOfDeviceMemory;
    var luma: vk.Image = try .init(device, .{
        .format = switch (layout.samples) {
            .bytes => .r8_unorm,
            .deep => ffi.deep_format,
            .rgba => .r8g8b8a8_unorm,
        },
        .size = .{ picture.width, picture.height },
        .usage = .{ .sampled = true, .transfer_destination = true },
    });
    errdefer luma.deinit(device);
    var chroma: ?vk.Image = if (layout.samples == .rgba) null else try .init(device, .{
        .format = if (layout.samples == .deep) ffi.deep_pair_format else ffi.pair_format,
        .size = layout.pairs,
        .usage = .{ .sampled = true, .transfer_destination = true },
    });
    errdefer if (chroma) |*made| made.deinit(device);
    // A picture stored as RGBA has no second plane, and the shader reads
    // none for it, so its one texture stands in both places of the set.
    const set = try pipeline.allocateSet(device, sampler, luma.view, if (chroma) |made| made.view else luma.view);
    video.textures.appendAssumeCapacity(.{
        .index = index,
        .generation = generation,
        .source = .{ .own = .{ .layout = layout, .luma = luma, .chroma = chroma } },
        .set = set,
    });
    return &video.textures.items[video.textures.items.len - 1];
}

/// Records the copies of the frame's pictures into their textures. Call it
/// outside a render pass.
pub fn recordUploads(commands: vk.CommandBuffer, frame: *const Frame) void {
    if (!is_enabled) return;
    for (frame.uploads.items) |upload| {
        const from: vk.Layout = if (upload.is_filled) .shader_read else .undefined;
        commands.transition(upload.luma, from, .transfer_destination);
        commands.copyBufferToImage(frame.staging.?, upload.offsets[0], upload.luma, 0, .{ .w = upload.width, .h = upload.height });
        commands.transition(upload.luma, .transfer_destination, .shader_read);
        const chroma = upload.chroma orelse continue;
        commands.transition(chroma, from, .transfer_destination);
        commands.copyBufferToImage(frame.staging.?, upload.offsets[1], chroma, 0, .{ .w = upload.pairs[0], .h = upload.pairs[1] });
        commands.transition(chroma, .transfer_destination, .shader_read);
    }
}

/// Submits `commands`, which draw what `frame` lists, with `options`, to run
/// once the decoders have written the pictures that they sample. `pool` is the
/// one that `commands` came from.
pub fn submit(frame: *Frame, context: *Context, io: std.Io, pool: vk.CommandPool, commands: vk.CommandBuffer, options: vk.Device.Submit) vk.Error!void {
    if (!is_enabled or frame.holds.items.len == 0) return context.submit(io, commands, options);
    // Each image stays locked until the submission is in the queue. A renderer
    // that submitted in between would wait there for a signal after it, and the
    // queue for good. Every renderer locks in the order of the players, so that
    // no two of them wait for each other.
    std.sort.insertion(Hold, frame.holds.items, {}, Hold.isBefore);
    frame.timelines.clearRetainingCapacity();
    defer for (frame.holds.items[0..frame.timelines.items.len]) |hold| hold.image().unlock();
    var moves: ?vk.CommandBuffer = null;
    for (frame.holds.items) |hold| {
        const image = hold.image();
        const use = image.lock();
        // `borrow` made room.
        frame.timelines.appendAssumeCapacity(.{ .semaphore = use.semaphore, .wait = use.value, .signal = use.value + 1 });
        if (use.layout == ffi.sampled_layout) continue;
        if (moves == null) {
            if (frame.moves == null) frame.moves = try pool.allocate(context.device);
            try frame.moves.?.begin();
            moves = frame.moves;
        }
        ffi.makeSampled(moves.?, image.handle, use.layout);
    }
    if (moves) |recorded| try recorded.end();
    var waiting = options;
    waiting.first = moves;
    waiting.timelines = frame.timelines.items;
    try context.submit(io, commands, waiting);
    for (frame.holds.items, frame.timelines.items) |hold, timeline| hold.image().noteUse(timeline.signal, ffi.sampled_layout, ffi.sampled_access);
}

/// The target of a draw, and how the renderer cuts and fades it.
pub const Target = struct {
    /// In device pixels.
    size: [2]u32,
    scale: f32,
    opacity: f32,
    /// The renderer's pipeline of the records, and its set whose buffer
    /// holds the curves and the maps.
    records: *const vk.Pipeline,
    set: u32,
};

/// Where a placement puts the records of an item.
pub const Placed = struct {
    target: Target,
    offset: geometry.Point,
    /// The curves of the rounded clips that cut the item, in the buffer of
    /// `Target.set`.
    first_curve: u32,
    curve_count: u32,
    /// The scissor that is set, which stays set.
    scissor: vk.Area,
};

/// Records draw `index` of the frame inside the scissor that is set. The
/// caller binds its own pipeline again after it.
pub fn record(video: *const Video, commands: vk.CommandBuffer, frame: *const Frame, index: u32, placed: Placed) void {
    if (!is_enabled) return;
    const draw = frame.draws.items[index];
    const target = placed.target;
    if (!(draw.alpha * target.opacity > 0)) return;
    const s = target.scale;
    const constants = constantsOf(draw, target, placed.offset, placed.first_curve, placed.curve_count);
    const pipeline = video.pipeline.?;
    const flat = video.flat.?;
    const within = draw.within orelse return pipeline.draw(flat, commands, draw.set, target.records, target.set, &constants);
    const outer = placed.scissor;
    const shown = pixelsIn(.{ .x = (within.x + placed.offset.x) * s, .y = (within.y + placed.offset.y) * s, .w = within.w * s, .h = within.h * s }, target.size)
        .intersect(.{ .x = outer.x, .y = outer.y, .w = outer.w, .h = outer.h });
    if (shown.isEmpty()) return;
    commands.setScissor(.{ .x = shown.x, .y = shown.y, .w = shown.w, .h = shown.h });
    pipeline.draw(flat, commands, draw.set, target.records, target.set, &constants);
    commands.setScissor(outer);
}

/// Records draw `index` of the frame, one of a run of a plane, whose map is
/// at `plane` in the buffer of `Target.set` with `half_planes` half-planes
/// after it. The caller binds its own pipeline again after it.
pub fn recordInPlane(video: *const Video, commands: vk.CommandBuffer, frame: *const Frame, index: u32, target: Target, plane: u32, half_planes: u32) void {
    if (!is_enabled) return;
    const draw = frame.draws.items[index];
    if (!(draw.alpha * target.opacity > 0)) return;
    const constants = constantsOf(draw, target, .{}, plane, half_planes);
    video.pipeline.?.draw(video.projective.?, commands, draw.set, target.records, target.set, &constants);
}

fn constantsOf(draw: Draw, target: Target, offset: geometry.Point, first_cut: u32, cut_count: u32) ffi.Constants {
    const s = target.scale;
    const matrix = draw.color.matrix();
    return .{
        .rect = .{ (draw.rect.x + offset.x) * s, (draw.rect.y + offset.y) * s, draw.rect.w * s, draw.rect.h * s },
        .target = .{ .width = @intCast(target.size[0]), .height = @intCast(target.size[1]) },
        .cuts = first_cut,
        .how = .{ .turns = draw.turns, .is_rgba = draw.is_rgba, .cuts = @intCast(cut_count) },
        .alpha = draw.alpha * target.opacity,
        .part = draw.part,
        .radii = .{ draw.radii[0] * s, draw.radii[1] * s, draw.radii[2] * s, draw.radii[3] * s },
        .from_luma = matrix.columns[0] ++ .{draw.extent[0]},
        .from_blue = matrix.columns[1] ++ .{draw.extent[1]},
        .from_red = matrix.columns[2] ++ .{draw.lies[0]},
        .offset = matrix.offset ++ .{draw.lies[1]},
    };
}
