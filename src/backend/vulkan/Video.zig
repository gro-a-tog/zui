//! How the Vulkan renderer draws a video: the textures a picture's planes
//! are in, the frame's copies into them, and the draw of each video record.
//!
//! A record of the scene that stands for a video (`scene.Record.video`)
//! draws nothing through the record pipeline. `place` finds each one among
//! the frame's items on the caller's thread, and `record` draws it in its
//! place among the records, with a pipeline of its own that samples a plane
//! of luma and a plane of color differences and turns them into colors by
//! the matrix of the file.
//!
//! A picture reaches its planes one of two ways.
//!
//! A picture in memory, which a software decoder made, is NV12 in the
//! player's slot. `place` copies its bytes once into the frame's staging
//! buffer, and the frame's commands copy them from there into the two
//! textures of the video, once for each new picture: a frame that draws
//! the picture it drew before copies nothing.
//!
//! The renderer asks a player for NV12, so that a picture is uploaded at
//! twelve bits a texel and not at thirty-two.
//!
//! A picture that the GPU decoded is in an image of this device already,
//! which FFmpeg's decoder made and wrote: the renderer hands its device to
//! the player (`ffi.Decoding.gpu`) with the lock it holds on its queue,
//! which FFmpeg takes for each submission of its own. `place` makes a view
//! of each plane of that image the first time a picture is in it, and the
//! frame samples the image where it is. No byte of the picture is copied.
//! The frame's submission waits for the decoder by the image's semaphore
//! and signals it, so that the decoder, which may read the image again as
//! a reference for later pictures, waits for the frame in turn. The player
//! keeps the picture from being decoded over until the GPU has finished
//! the frame (`Player.hold`).
//!
//! Only a build with `-Dvideo` compiles any of this, since only it has the
//! shaders. Without, `is_enabled` is false and each function returns at
//! once.
//!
//! The types follow `Effects.zig` beside it: what the renderer keeps for
//! as long as it lives, and what one frame in flight holds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const geometry = zui.geometry;
const scene = zui.scene;
const Player = zui.video.Player;
const vk = @import("ffi/vk.zig");
const ffi = @import("ffi/video.zig");
const Video = @This();

const log = std.log.scoped(.vulkan);

pub const is_enabled = zui.video.has_files;

/// What `Draw.none` is to a list of draws: no draw.
pub const none = std.math.maxInt(u32);

const vertex_shader: [@embedFile("video.vert.spv").len]u8 align(4) = @embedFile("video.vert.spv").*;
const fragment_shader: [@embedFile("video.frag.spv").len]u8 align(4) = @embedFile("video.frag.spv").*;

/// How many pictures can have their planes named at once: the textures of
/// the videos a window shows, and each image a GPU decoder of one of them
/// writes its pictures into in turn, which is a few more than the pictures
/// its codec refers back to.
const max_sets = 256;

/// Made when a frame first draws a video.
pipeline: ?ffi.Pipeline = null,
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
    /// The pictures it samples from the images a GPU decoded them into,
    /// each kept from being decoded over until the GPU has finished the
    /// frame.
    holds: std.ArrayList(Hold) = .empty,
    /// The semaphores of those images, which the frame's submission waits
    /// for and signals.
    timelines: std.ArrayList(ffi.Timeline) = .empty,

    /// The GPU must have finished the frame.
    pub fn deinit(frame: *Frame, gpa: Allocator, device: vk.Device) void {
        if (frame.staging) |*staging| staging.deinit(device);
        frame.release();
        frame.uploads.deinit(gpa);
        frame.draws.deinit(gpa);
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
};

/// A picture on the GPU that a frame samples.
const Hold = struct {
    player: *Player,
    slot: u8,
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

/// What a copy from a buffer into a texture starts at a multiple of: the
/// bytes of the widest texel a picture has, which is a pair of samples of
/// two bytes, or four bytes of RGBA.
const staging_alignment = 4;

/// One video record of the frame's items.
pub const Draw = struct {
    /// The item, by its index among the scene's items, and the record, by
    /// its index in the item's segment.
    item: u32,
    record: u32,
    /// Where the record draws, in window coordinates, for the renderer to
    /// cull it by.
    box: geometry.Rect,
    /// The record's rectangle, in its segment's coordinates.
    rect: geometry.Rect,
    part: [4]f32,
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
    set: ffi.Set,
};

pub fn deinit(video: *Video, gpa: Allocator, device: vk.Device) void {
    if (!is_enabled) return;
    if (video.pipeline) |*pipeline| {
        for (video.textures.items) |*texture| texture.deinit(device, pipeline.*);
        for (video.retired.items) |*retired| retired.texture.deinit(device, pipeline.*);
        pipeline.deinit(device);
    }
    video.textures.deinit(gpa);
    video.retired.deinit(gpa);
    video.* = undefined;
}

pub const Options = struct {
    instance: vk.Instance,
    device: vk.Device,
    sampler: vk.Sampler,
    target_format: vk.Format,
    /// The lock the renderer holds while it submits to the device's queue,
    /// which a decoder on the device takes too. It outlives every player.
    queue_lock: *std.Io.Mutex,
    /// The renderer's counts of textures and staging buffers to refuse, as
    /// `Renderer.image_failures` and `Renderer.buffer_failures` say.
    image_failures: ?*std.atomic.Value(u32) = null,
    buffer_failures: ?*std.atomic.Value(u32) = null,
};

/// Finds each video record that an item of `drawn` draws, and lists in
/// `frame` its draw and, when the player shows a picture its texture does
/// not hold, the picture's upload, whose bytes it copies to the frame's
/// staging buffer. A player that no renderer drew before starts to decode.
/// The caller's thread calls this, after the GPU has finished the frame
/// that `frame` held before. When the GPU has no room for a texture, the
/// staging buffer or the pipeline, it fails with `error.OutOfDeviceMemory`
/// as though it had not been called.
pub fn place(video: *Video, gpa: Allocator, options: Options, frame: *Frame, drawn: *const scene.Scene) (vk.Error || Allocator.Error)!void {
    if (!is_enabled) return;
    const device = options.device;
    frame.uploads.clearRetainingCapacity();
    frame.draws.clearRetainingCapacity();
    frame.timelines.clearRetainingCapacity();
    video.placed += 1;
    errdefer video.unplace(frame);
    if (!video.has_looked) {
        video.has_looked = true;
        if (device.decoding) |*decoding| video.gpu = decoding.gpu(options.instance, device, options.queue_lock);
    }
    if (video.pipeline == null) video.pipeline = try .init(device, .{
        .vertex = &vertex_shader,
        .fragment = &fragment_shader,
        .target_format = options.target_format,
        .sets = max_sets,
    });
    const pipeline = video.pipeline.?;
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
        // A picture in red, green and blue that shows while the player
        // waits for its first picture for this renderer was decoded for
        // the renderer this one took the window over from. Copying it
        // would leave a staging buffer and a texture of four bytes a
        // texel behind, for the few frames until a picture in planes
        // comes, so it draws nothing, unless a texture already holds it:
        // then the file is one of red, green and blue after a seek.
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
        const steps: f32 = scene.Record.fixed_steps;
        try frame.draws.append(gpa, .{
            .item = @intCast(item_index),
            .record = at.record,
            .box = .{ .x = shown.rect.x + offset.x, .y = shown.rect.y + offset.y, .w = shown.rect.w, .h = shown.rect.h },
            .rect = shown.rect,
            .part = .{ fraction(shown.b[0]), fraction(shown.b[1]), fraction(shown.b[2]), fraction(shown.b[3]) },
            .radii = .{
                @as(f32, @floatFromInt(shown.a[0])) / steps,
                @as(f32, @floatFromInt(shown.a[1])) / steps,
                @as(f32, @floatFromInt(shown.a[2])) / steps,
                @as(f32, @floatFromInt(shown.a[3])) / steps,
            },
            .alpha = @as(f32, @floatFromInt(shown.end_color.a)) / 255,
            .turns = 0,
            .color = .{},
            .set = undefined,
        });
    }
}

fn fraction(part: u16) f32 {
    return @as(f32, @floatFromInt(part)) / 65535;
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
    const handle, const pool = image.name();
    var found: ?usize = null;
    var at: usize = 0;
    while (at < video.textures.items.len) {
        const texture = &video.textures.items[at];
        if (texture.index != index or texture.generation != generation or texture.source != .borrowed) {
            at += 1;
            continue;
        }
        const borrowed = texture.source.borrowed;
        if (borrowed.pool != pool) {
            // The decoder made its images again, as it does when the size
            // of the pictures changes, and those of the pool before are
            // gone or going.
            video.retire(at);
            continue;
        }
        if (borrowed.image == handle) found = at;
        at += 1;
    }
    if (found) |known| return &video.textures.items[known];
    try video.reserve(gpa);
    var planes: ffi.Planes = try .init(device, handle, image.is_deep);
    errdefer planes.deinit(device);
    const set = try pipeline.allocateSet(device, sampler, planes.luma, planes.chroma);
    video.textures.appendAssumeCapacity(.{
        .index = index,
        .generation = generation,
        .source = .{ .borrowed = .{ .image = handle, .pool = pool, .planes = planes } },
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

/// Records the copies of the frame's pictures into their textures, and
/// for each picture it samples from a decoder's image the move of that
/// image to the layout a shader samples, whose semaphore it lists for the
/// frame's submission. Called outside a render pass, on the thread that
/// submits the commands, which it must do once this was called: the
/// decoder is told here that the submission comes, and waits for it.
pub fn recordUploads(commands: vk.CommandBuffer, frame: *Frame) void {
    if (!is_enabled) return;
    frame.timelines.clearRetainingCapacity();
    for (frame.holds.items) |hold| {
        const image = hold.player.pictureAt(hold.slot).held.image orelse continue;
        const use = image.use(ffi.sampled_layout, ffi.sampled_access);
        if (use.layout != ffi.sampled_layout) ffi.makeSampled(commands, use.image, use.layout);
        frame.timelines.appendAssumeCapacity(.{ .semaphore = use.semaphore, .wait = use.value, .signal = use.value + 1 });
    }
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

/// Where and how a placement puts the records of an item.
pub const Placed = struct {
    /// The target's size in device pixels.
    size: [2]u32,
    offset: geometry.Point,
    scale: f32,
    opacity: f32,
};

/// Records draw `index` of the frame with `pipeline`, the renderer's, inside
/// the scissor that is set. The caller binds its own pipeline again after
/// it.
pub fn record(pipeline: ?ffi.Pipeline, commands: vk.CommandBuffer, frame: *const Frame, index: u32, placed: Placed) void {
    if (!is_enabled) return;
    const draw = frame.draws.items[index];
    const alpha = draw.alpha * placed.opacity;
    if (!(alpha > 0)) return;
    const s = placed.scale;
    const matrix = draw.color.matrix();
    const constants: ffi.Constants = .{
        .rect = .{ (draw.rect.x + placed.offset.x) * s, (draw.rect.y + placed.offset.y) * s, draw.rect.w * s, draw.rect.h * s },
        .target = .{ @floatFromInt(placed.size[0]), @floatFromInt(placed.size[1]) },
        // Four more than the turns says that the picture is stored as
        // RGBA.
        .turns = @floatFromInt(@as(u8, draw.turns) + @as(u8, if (draw.is_rgba) 4 else 0)),
        .alpha = alpha,
        .part = draw.part,
        .radii = .{ draw.radii[0] * s, draw.radii[1] * s, draw.radii[2] * s, draw.radii[3] * s },
        .from_luma = matrix.columns[0] ++ .{draw.extent[0]},
        .from_blue = matrix.columns[1] ++ .{draw.extent[1]},
        .from_red = matrix.columns[2] ++ .{draw.lies[0]},
        .offset = matrix.offset ++ .{draw.lies[1]},
    };
    pipeline.?.draw(commands, draw.set, &constants);
}
