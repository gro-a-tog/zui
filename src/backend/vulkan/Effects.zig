//! The effect groups of the Vulkan renderer. A group's records draw into a
//! texture at a home of their own in a layer image, and passes of the record
//! shader filter it, clip it, mask it and composite it with its blend mode.
//! The texture stays while the group's records do not change, as
//! `scene.Group` asks. A pass never reads the image it draws into.

const Effects = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const geometry = zui.geometry;
const scene = zui.scene;
const filter_reach = scene.filter_reach;
const group_stamp = scene.group_stamp;
const space = zui.space;
const style = zui.style;
const Figure = style.shape.Figure;
const vk = @import("ffi/vk.zig");

/// The first three layers, as `Layer` names them, each null until a frame
/// draws into it.
layers: [3]?Image = @splat(null),
/// A texture of one transparent texel, which a pipeline binds where it
/// reads no layer, and in place of a layer that is not made.
blank: vk.Image,
/// The size of the target, in device pixels, which bounds the layers: each
/// is at most as wide and three times as tall, but for a group whose filter
/// reads past the target, and the texture of the backdrops at most twice as
/// tall.
size: [2]u32,
/// The most pixels along a side of an image that the device makes.
largest: u32,
format: vk.Format,
/// What the pipelines read a layer through.
sampler: vk.Sampler,
/// A pipeline that reads each layer alone, by `Layer`.
reading: [3]vk.Pipeline,
/// A pipeline that reads the first or the second layer, and the third as a
/// mask and as a backdrop.
compositing: [2]vk.Pipeline,
/// What the worker's layers hold: a group's texture, by the group, and the
/// stamp of what drew it. Only the worker reads and writes it, but for
/// `useLayer` and `release`, which run while no frame in flight draws a
/// group.
kept: std.ArrayList(Kept) = .empty,
/// The texture of the kept pictures of backdrop filters, and what it holds.
backdrops: Backdrops = .{},
/// How many draws in a row planned no group, up to `release_after`, and
/// one past it once the renderer released the layers.
idle_draws: u32 = 0,
/// How many draws in a row left much of a layer unused, and by `Layer` the
/// most that they reached of each.
roomy_draws: u32 = 0,
reached: [4][2]u32 = @splat(.{ 0, 0 }),

/// The draws in a row that plan no group before the layers are released, and
/// that leave much of a layer unused before it is made smaller. A group drawn
/// now and then, such as a menu's blurred backdrop, keeps them, while a window
/// with none for a few seconds gives their memory back.
pub const release_after = 120;

/// The image of a layer, and its size in device pixels.
pub const Image = struct {
    image: vk.Image,
    size: [2]u32,
};

pub const Layer = enum(u2) {
    first,
    second,
    third,
    /// The texture of `Backdrops`, which a kept backdrop's last filter draws
    /// into and its picture reads.
    kept,
};

/// The texture that keeps the pictures of backdrop filters between frames,
/// and what it holds. The caller's thread makes the texture and its
/// pipeline, as it makes a layer, and only the worker reads and writes
/// `held` otherwise.
pub const Backdrops = struct {
    /// Made by the first frame that keeps a picture, as a layer is, and
    /// gone with the layers.
    texture: ?Image = null,
    /// A pipeline that reads the texture alone, as `reading` reads a
    /// layer, made with the first texture, and reading `blank` while there
    /// is none. It goes when the target's format changes.
    pipeline: ?vk.Pipeline = null,
    /// The pictures the texture holds.
    held: std.ArrayList(Held) = .empty,

    /// A picture the texture holds: a group's, by its segment and its
    /// open record, drawn as `Backdrop.stamp` says, at `place`.
    pub const Held = struct { segment: u32, record: u32, stamp: u64, place: scene.PixelRect };

    /// How many times as tall as the target the texture is at most: once for
    /// the pictures where they show, and once more for those that show over
    /// another.
    const most_heights = 2;
};

/// A backdrop filter whose picture the texture of `Backdrops` keeps.
pub const Backdrop = struct {
    mode: Mode = .none,
    /// Its element's border box in device pixels of the window: what its
    /// filters read of the target, and where its picture shows.
    box: scene.PixelRect = .{},
    /// Where the texture keeps its picture.
    place: scene.PixelRect = .{},
    /// Where its filters draw in the first two layers, but for the last.
    home: scene.PixelRect = .{},
    /// How far a pixel of the picture reads across and down, in device
    /// pixels: the radii of the blurs of its filters, as the shader takes
    /// them, added up.
    reach: [2]u32 = .{ 0, 0 },
    /// A hash of how its filters draw the picture: what they read, where
    /// they draw, and the passes with their amounts.
    stamp: u64 = 0,

    /// What a frame filters of what is behind the element. Each frame draws
    /// the picture from the texture where it draws.
    pub const Mode = enum {
        /// The texture keeps no picture of it: each frame filters all of
        /// what is behind it, as for a backdrop inside a group.
        none,
        /// Nothing behind it changed, so the frame filters nothing.
        keep,
        /// Something behind it changed, and the frame's damage holds the
        /// change grown by twice the reach. Each area that the frame draws
        /// filters the pixels whose reads it holds, which take in every
        /// pixel the change reaches.
        patch,
        /// The texture does not hold the picture, and the frame's damage
        /// holds all of what the filters read, so the frame filters it all.
        whole,
    };

    /// The pixels of the picture that an area `area` of the target can
    /// filter exactly when it holds what is behind the element and the
    /// texture holds the rest: those that read nothing of `box` outside
    /// `area`. A filter reads nothing outside `box`, and what it reads
    /// mirrored at an edge is nearer than what the edge hides.
    pub fn exactIn(backdrop: Backdrop, area: scene.PixelRect) scene.PixelRect {
        const reads = backdrop.box;
        const left = if (area.x <= reads.x) reads.x else area.x + backdrop.reach[0];
        const top = if (area.y <= reads.y) reads.y else area.y + backdrop.reach[1];
        const right = if (area.x + area.w >= reads.x + reads.w) reads.x + reads.w else (area.x + area.w) -| backdrop.reach[0];
        const bottom = if (area.y + area.h >= reads.y + reads.h) reads.y + reads.h else (area.y + area.h) -| backdrop.reach[1];
        if (right <= left or bottom <= top) return .{};
        return (scene.PixelRect{ .x = left, .y = top, .w = right - left, .h = bottom - top }).intersect(backdrop.box);
    }

    /// `rect` grown by `times` the reach on every side, inside `box`.
    pub fn grow(backdrop: Backdrop, rect: scene.PixelRect, times: u32) scene.PixelRect {
        const across = times * backdrop.reach[0];
        const down = times * backdrop.reach[1];
        const left = rect.x -| across;
        const top = rect.y -| down;
        const grown: scene.PixelRect = .{ .x = left, .y = top, .w = rect.x + rect.w + across - left, .h = rect.y + rect.h + down - top };
        return grown.intersect(backdrop.box);
    }

    /// Where `rect`, a part of `box`, is in a copy of the box at `at`.
    pub fn movedTo(backdrop: Backdrop, at: scene.PixelRect, rect: scene.PixelRect) scene.PixelRect {
        return .{ .x = rect.x - backdrop.box.x + at.x, .y = rect.y - backdrop.box.y + at.y, .w = rect.w, .h = rect.h };
    }
};

/// What the pipelines are made from, as `vk.Pipeline.Options` takes it.
pub const Options = struct {
    vertex: []align(4) const u8,
    fragment: []align(4) const u8,
    stride: u32,
    attributes: []const vk.Pipeline.Attribute,
    push_constant_size: u32,
    sampler: vk.Sampler,
    sets: u32,
    cache: ?vk.PipelineCache = null,
};

/// A pass, laid out as `scene.Record` is, which the record shader draws by
/// its `kind`. `record.frag` says what each kind reads of `a`, `b` and
/// `flags`.
pub const Pass = extern struct {
    /// Where the pass draws, in logical pixels.
    rect: geometry.Rect,
    /// The rectangle it reads of its source, in texels.
    a: [4]u16,
    b: [4]u16 = @splat(0),
    color: geometry.Color = .transparent,
    border_color: geometry.Color = .transparent,
    kind: Kind,
    flags: u8 = 0,
    page: u16 = 0,
    end_color: geometry.Color = .transparent,

    pub const Kind = enum(u8) {
        blur_across = 16,
        blur_down = 17,
        color = 18,
        bake = 19,
        /// A group over what is behind it, with blend mode `b[0]`, faded by
        /// `b[1]` of 65535.
        composite = 20,
        /// The picture of a backdrop filter, cut to the shape `b[1]` and to
        /// the one before `b[0]`, unless that is 0, and faded by `b[2]` of
        /// 65535.
        backdrop = 21,
        /// The first step of a drop shadow: the source's alpha, moved by
        /// `b[0]` and `b[1]`, signed device pixels, or, when `b[3]` is 1,
        /// from where the map whose rows start at `b[2]` in the buffer of
        /// planes takes each pixel, and multiplied by `color`.
        drop = 22,
        /// A layer of a mask folded into the mask that the layers before
        /// it made: the layer's mask value, read from the third layer at
        /// `b[0]` and `b[1]`, met with the source's alpha by the
        /// composite in the low two bits of `b[2]`, as its luminance when
        /// bit 2 is set, and taken as it is when bit 3 says it is the
        /// first.
        fold = 23,
        /// A picture of a view transition (`scene.Picture`): the source
        /// stretched over the rectangle of the pass, faded by `b[1]` of
        /// 65535, and added to what is behind it, read from the third
        /// layer, when `b[0]` is 1.
        picture = 24,
    };

    /// No shape in `b[1]`.
    pub const no_shape = std.math.maxInt(u16);
};

comptime {
    std.safety.assert(@sizeOf(Pass) == @sizeOf(scene.Record));
    std.safety.assert(@offsetOf(Pass, "kind") == @offsetOf(scene.Record, "kind"));
    std.safety.assert(@offsetOf(Pass, "flags") == @offsetOf(scene.Record, "padding"));
    std.safety.assert(@offsetOf(Pass, "b") == @offsetOf(scene.Record, "b"));
}

/// One step of a group: a pass from one layer into another or into the
/// target, or a copy of the target into the third layer.
pub const Step = struct {
    what: What,
    /// The pass, as an index into the frame's buffer of passes.
    pass: u32 = 0,
    /// The layer the pass reads.
    from: Layer = .first,
    /// The layer it draws into, or the target. A `copy_behind` copies
    /// from this layer, or from the target.
    to: ?Layer = null,
    /// Whether it reads the third layer as well, as a mask or a backdrop.
    composites: bool = false,
    /// Whether it draws over what its layer holds, as a step into the
    /// target does, rather than clearing its rectangle first.
    keeps: bool = false,
    /// What it draws, in device pixels of the window, or of the layer for a
    /// step into a layer, which it clears first unless it `keeps`.
    rect: scene.PixelRect,

    pub const What = enum { pass, copy_behind };
};

/// No group: the target is what a group composites into.
pub const none = std.math.maxInt(u32);

/// How deep groups nest with an effect of their own. One inside them
/// draws its records into the group around it.
pub const max_depth = 8;

/// One group the items draw, as `plan` found it.
pub const Draw = struct {
    /// The item that holds its open record, as an index into the items, and
    /// that record, as an index into the item's segment.
    open_item: u32,
    open_record: u32,
    /// Where its mask's records start, or its close record when it has no
    /// mask, and where its close record is.
    mask_item: u32,
    mask_record: u32,
    close_item: u32,
    close_record: u32,
    has_mask: bool,
    segment: u32,
    /// The runs of records that draw its texture and then its mask, from
    /// `first_run` up to `mask_run` and from there up to `end_run` in the
    /// plan's runs.
    first_run: u32,
    mask_run: u32,
    end_run: u32,
    /// What the group shows, in device pixels of the window.
    rect: scene.PixelRect,
    /// What its texture holds and what it composites of that.
    texture: filter_reach.Texture,
    /// Where its texture is in the first two layers, as large as what it
    /// holds.
    home: scene.PixelRect,
    /// A hash of everything that draws the group's texture, and the part of
    /// it that the groups inside have no share in.
    stamp: u64 = 0,
    own_stamp: u64 = 0,
    /// What its open record adds to that.
    open_stamp: u64 = 0,
    /// The steps before its records draw: its backdrop filter, whose last
    /// draws its picture, unless `holds_backdrop` leaves that one to a run.
    first_backdrop: u32,
    end_backdrop: u32,
    /// Whether the picture of its backdrop filter goes into its texture, as
    /// `scene.Group.holdsBackdrop` says. No frame keeps such a texture.
    holds_backdrop: bool = false,
    /// The steps after its records draw: its filters and its mask, which
    /// end with its texture in `layer`.
    first_step: u32,
    end_step: u32,
    layer: Layer,
    /// The steps of its composite, into the target or into the texture
    /// of the group around it.
    first_composite: u32,
    end_composite: u32,
    /// The group around it, as an index into the plan's draws, or `none`
    /// when it composites into the target.
    parent: u32 = none,
    /// Its group's `alpha`, as its passes have it.
    alpha: f32 = 1,
    /// Whether it composites into the mask of the group around it, in the
    /// third layer, and not into that group's texture.
    in_mask: bool = false,
    /// Whether a change of its records changes only the pixels where they
    /// draw: it has no filter, mask, blend mode or picture, each of which
    /// reads past a pixel or moves it. A clip path cuts each pixel alone.
    is_local: bool = false,
    /// Whether a group inside it has a backdrop filter, which carries a change of
    /// the texture on to pixels where no record changed.
    has_inner_backdrop: bool = false,
    /// Whether its stamp says what its records are, and not only that some
    /// record of their segment changed. A change costs all of the texture of a
    /// group that is not local, of one inside another, and of one around
    /// another.
    is_exact: bool = false,
    /// Whether it does nothing to what its records draw but fade it, as
    /// `isPlain` says, and whether it has no texture then: a group that does
    /// not fade draws its records over the picture of its backdrop filter.
    is_plain: bool = false,
    is_bare: bool = false,
    /// A hash of its own effects and the box they are measured in. A paint may
    /// change what they draw and no record, which the scene's damage does not
    /// hold then.
    look: u64 = 0,
    /// Its backdrop filter, when the texture of `Backdrops` keeps its
    /// picture.
    backdrop: Backdrop = .{},
    /// The layer its records draw into, at its home.
    records: Layer = .first,
    /// How the layer of its mask that the walk is in meets the layers
    /// before it.
    mask_look: scene.Record.MaskLook = .{},
    /// For a mask that folds its layers: where the mask they made so far
    /// is, in the first two layers, and in which of them, and whether a
    /// layer folded into it yet.
    fold_home: scene.PixelRect = .{},
    fold_layer: Layer = .first,
    has_total: bool = false,
};

/// A run of one item's records that draws into a group's texture or its
/// mask, as indices into the item's segment, the place among a group's
/// runs where a group inside it draws, a 3D context that draws into a
/// group's texture through its planes, or a video that draws into it with
/// a pipeline of its own.
pub const Run = struct {
    item: u32,
    /// For `nested`, the inner group, as an index into the plan's draws.
    /// For `context`, the context's record, until the renderer gives the
    /// context maps moved to the group's home and names its pieces here,
    /// as a range of its own list of them. For `video`, the video's
    /// record, until the renderer names its draw among the frame's videos
    /// here, or `none` when the frame draws no picture of it.
    first: u32,
    end: u32,
    /// The group whose texture or mask it draws into, as an index into the
    /// plan's draws.
    owner: u32,
    part: Part,
    /// The record that a `context` or a `video` stands for, which `first`
    /// names no more once the renderer placed it.
    record: u32 = 0,
    /// What the run adds to the stamp of its owner, and for a context the
    /// version that it draws so.
    stamp: u64 = 0,
    version: ?scene.context_stamp.Version = null,
    /// The alphas of the groups around it that draw with no effect of their
    /// own, multiplied.
    opacity: f32 = 1,

    /// For `fold` and `folded`, `first` and `end` are a range of the
    /// plan's steps: those that fold the layer of the mask drawn before
    /// into the mask the layers before it made, and for `folded`, the
    /// last such and the copy of the mask into the third layer.
    /// `mask_context` is a `context` that draws into the mask. `backdrop`
    /// names the step that draws the picture of the group's backdrop filter
    /// into its texture, before its records.
    pub const Part = enum { records, mask, nested, context, mask_context, video, fold, folded, backdrop };
};

/// A group's texture that the layers keep.
const Kept = struct {
    segment: u32,
    record: u32,
    stamp: u64,
    layer: Layer,
    rect: scene.PixelRect,
};

/// Makes the pipelines of the effect groups for a target of `size` in
/// `format`, each reading `blank` in place of the layers, which the first
/// frame that draws a group makes, and records the first clear of `blank`
/// into `commands`.
pub fn init(device: vk.Device, commands: vk.CommandBuffer, format: vk.Format, size: [2]u32, options: Options) !Effects {
    var blank: vk.Image = try .init(device, .{ .format = format, .size = .{ 1, 1 }, .layers = 1, .usage = .{ .sampled = true, .transfer_destination = true } });
    errdefer blank.deinit(device);
    commands.transition(blank.view, .undefined, .transfer_destination);
    commands.clear(blank.view, @splat(0));
    commands.transition(blank.view, .transfer_destination, .shader_read);
    var effects: Effects = .{ .blank = blank, .largest = vk.largestSide(device), .size = targetSize(size), .format = format, .sampler = options.sampler, .reading = undefined, .compositing = undefined };
    try makePipelines(device, format, options, blank, &effects.reading, &effects.compositing);
    return effects;
}

pub fn deinit(effects: *Effects, gpa: Allocator, device: vk.Device) void {
    for (&effects.layers) |*layer| if (layer.*) |*made| made.image.deinit(device);
    if (effects.backdrops.texture) |*made| made.image.deinit(device);
    effects.freePipelines(device);
    effects.blank.deinit(device);
    effects.kept.deinit(gpa);
    effects.backdrops.held.deinit(gpa);
    effects.* = undefined;
}

/// Forgets the layers for a target of `size` in `format`, which the next
/// frame that draws a group makes again, and makes the pipelines again when
/// the format changes. The GPU must have finished with the layers and the
/// pipelines.
pub fn resize(effects: *Effects, device: vk.Device, format: vk.Format, size: [2]u32, options: Options) !void {
    effects.release(device);
    effects.size = targetSize(size);
    if (format == effects.format) return;
    // The new ones first, so that a failure leaves the old.
    var reading: [3]vk.Pipeline = undefined;
    var compositing: [2]vk.Pipeline = undefined;
    try makePipelines(device, format, options, effects.blank, &reading, &compositing);
    effects.freePipelines(device);
    effects.reading = reading;
    effects.compositing = compositing;
    effects.format = format;
}

/// A target's size as the layers measure it, with no side of zero pixels,
/// which Vulkan has no image of.
fn targetSize(size: [2]u32) [2]u32 {
    return .{ @max(size[0], 1), @max(size[1], 1) };
}

/// Makes the pipelines of `reading` and `compositing`, each reading `blank`
/// in place of every layer.
fn makePipelines(device: vk.Device, format: vk.Format, options: Options, blank: vk.Image, reading: *[3]vk.Pipeline, compositing: *[2]vk.Pipeline) !void {
    const views: [4]vk.ImageView = @splat(blank.view);
    var made: usize = 0;
    errdefer for (reading[0..@min(made, 3)]) |*pipeline| pipeline.deinit(device);
    for (reading) |*pipeline| {
        pipeline.* = try makePipeline(device, format, options, views);
        made += 1;
    }
    var composites: usize = 0;
    errdefer for (compositing[0..composites]) |*pipeline| pipeline.deinit(device);
    for (compositing) |*pipeline| {
        pipeline.* = try makePipeline(device, format, options, views);
        composites += 1;
    }
}

fn freePipelines(effects: *Effects, device: vk.Device) void {
    if (effects.backdrops.pipeline) |*pipeline| pipeline.deinit(device);
    effects.backdrops.pipeline = null;
    for (&effects.compositing) |*pipeline| pipeline.deinit(device);
    for (&effects.reading) |*pipeline| pipeline.deinit(device);
}

/// Makes the pipeline that reads the texture of the backdrops, reading
/// `blank` until `useLayer` gives it the texture, unless it is made.
pub fn makeBackdropPipeline(effects: *Effects, device: vk.Device, options: Options) !void {
    if (effects.backdrops.pipeline != null) return;
    effects.backdrops.pipeline = try makePipeline(device, effects.format, options, @splat(effects.blank.view));
}

fn makePipeline(device: vk.Device, format: vk.Format, options: Options, views: [4]vk.ImageView) !vk.Pipeline {
    var textures: [4]vk.Pipeline.Texture = undefined;
    for (&textures, views) |*texture, view| texture.* = .{ .view = view, .sampler = options.sampler };
    return .init(device, .{
        .vertex = options.vertex,
        .fragment = options.fragment,
        .stride = options.stride,
        .attributes = options.attributes,
        .push_constant_size = options.push_constant_size,
        .textures = &textures,
        .sets = options.sets,
        .target_format = format,
        .draws_passes = true,
        .cache = options.cache,
    });
}

/// The size to make `layer` at for a frame whose plan reaches `extent` of
/// it, or null when its image holds that much or it reaches none. A layer
/// grows to twice its size on each short side, or to `extent` where that is
/// longer. It passes the target only as far as `extent` does, for a group
/// whose filter reads past the target, and for what steps and groups inside
/// others take below it, which few frames do.
pub fn growthOf(effects: *const Effects, layer: Layer, extent: [2]u32) ?[2]u32 {
    if (extent[0] == 0 or extent[1] == 0) return null;
    const has = effects.sizeOf(layer);
    if (extent[0] <= has[0] and extent[1] <= has[1]) return null;
    const w, const h = effects.size;
    const tall = Shelves.texture_heights * h;
    // A menu a little taller than the last one makes no larger texture.
    const eighth = h / 8 + 1;
    const bound: [2]u32 = if (layer == .kept) .{ w, @max(h, @min(Backdrops.most_heights * h, (extent[1] + eighth - 1) / eighth * eighth)) } else .{ w, if (extent[1] <= tall) tall else @min(Shelves.most_heights * h, extent[1] + h / 4) };
    var grown: [2]u32 = undefined;
    for (&grown, extent, has, bound) |*side, reach, had, most| {
        side.* = if (reach <= had) had else @max(reach, @min(most, 2 * had));
    }
    return grown;
}

/// Counts a draw whose plan reaches `extents` of the layers. At the
/// `release_after`th in a row that leaves much of one unused, returns the size
/// to make each such layer again at, which is the most that those draws reached
/// of it, or zero where none used it.
pub fn shrinkageOf(effects: *Effects, extents: [4][2]u32) ?[4]?[2]u32 {
    if (effects.roomyOf(extents) == null) {
        effects.roomy_draws = 0;
        return null;
    }
    if (effects.roomy_draws == 0) effects.reached = @splat(.{ 0, 0 });
    for (&effects.reached, extents) |*most, extent| most.* = .{ @max(most[0], extent[0]), @max(most[1], extent[1]) };
    effects.roomy_draws += 1;
    if (effects.roomy_draws < release_after) return null;
    effects.roomy_draws = 0;
    return effects.roomyOf(effects.reached);
}

/// `extents` for each layer that holds more pixels past it than an eighth of
/// the target has, or null when none does.
fn roomyOf(effects: *const Effects, extents: [4][2]u32) ?[4]?[2]u32 {
    const spare = pixelsOf(effects.size) / 8;
    var roomy: [4]?[2]u32 = @splat(null);
    var has_roomy = false;
    for (&roomy, extents, 0..) |*size, extent, index| {
        if (pixelsOf(effects.sizeOf(@fromBackingInt(@intCast(index)))) <= pixelsOf(extent) + spare) continue;
        size.* = extent;
        has_roomy = true;
    }
    return if (has_roomy) roomy else null;
}

fn pixelsOf(size: [2]u32) u64 {
    return @as(u64, size[0]) * size[1];
}

/// Takes `made` as layer `layer`, destroying the image it had, makes the
/// pipelines read it, and forgets what the layers kept. A frame clears it
/// before anything reads it. No frame in flight may draw a group, and the
/// worker may record none.
pub fn useLayer(effects: *Effects, device: vk.Device, layer: Layer, made: Image) void {
    effects.bindLayer(device, layer, made.image.view);
    const held = effects.imageOf(layer);
    if (held.*) |*old| old.image.deinit(device);
    held.* = made;
    effects.kept.clearRetainingCapacity();
    if (layer == .kept) effects.backdrops.held.clearRetainingCapacity();
}

/// Destroys the layers and the texture of the backdrops, and forgets what
/// they kept. The pipelines read `blank` until a frame makes the layers
/// again. No frame in flight may draw a group, and the worker may record
/// none.
pub fn release(effects: *Effects, device: vk.Device) void {
    for (std.enums.values(Layer)) |layer| effects.releaseLayer(device, layer);
}

/// `release` for `layer` alone.
pub fn releaseLayer(effects: *Effects, device: vk.Device, layer: Layer) void {
    const held = effects.imageOf(layer);
    if (held.*) |*made| {
        effects.bindLayer(device, layer, effects.blank.view);
        made.image.deinit(device);
        held.* = null;
    }
    effects.kept.clearRetainingCapacity();
    if (layer == .kept) effects.backdrops.held.clearRetainingCapacity();
}

fn imageOf(effects: *Effects, layer: Layer) *?Image {
    return switch (layer) {
        .first, .second, .third => &effects.layers[@backingInt(layer)],
        .kept => &effects.backdrops.texture,
    };
}

/// Whether a layer or the texture of the backdrops is made.
pub fn holdsLayers(effects: *const Effects) bool {
    for (effects.layers) |layer| {
        if (layer != null) return true;
    }
    return effects.backdrops.texture != null;
}

/// Makes every pipeline that reads `layer` read `view` in its place.
fn bindLayer(effects: *Effects, device: vk.Device, layer: Layer, view: vk.ImageView) void {
    const texture: vk.Pipeline.Texture = .{ .view = view, .sampler = effects.sampler };
    for (0..effects.reading[0].set_count) |set_index| {
        const set: u32 = @intCast(set_index);
        switch (layer) {
            .first, .second => {
                effects.reading[@backingInt(layer)].useTexture(device, set, 0, texture);
                effects.compositing[@backingInt(layer)].useTexture(device, set, 0, texture);
            },
            .third => {
                effects.reading[2].useTexture(device, set, 0, texture);
                for (&effects.compositing) |*pipeline| {
                    pipeline.useTexture(device, set, 2, texture);
                    pipeline.useTexture(device, set, 3, texture);
                }
            },
            .kept => if (effects.backdrops.pipeline) |*pipeline| pipeline.useTexture(device, set, 0, texture),
        }
    }
}

/// The pipeline a step draws with.
pub fn pipelineOf(effects: *const Effects, step: Step) vk.Pipeline {
    if (step.from == .kept) return effects.backdrops.pipeline.?;
    if (step.composites) return effects.compositing[@backingInt(step.from) & 1];
    return effects.reading[@backingInt(step.from)];
}

/// The image of `layer`, which is made.
pub fn viewOf(effects: *const Effects, layer: Layer) vk.ImageView {
    return switch (layer) {
        .first, .second, .third => effects.layers[@backingInt(layer)].?.image.view,
        .kept => effects.backdrops.texture.?.image.view,
    };
}

/// The size of `layer` in pixels, or zero for one that is not made.
pub fn sizeOf(effects: *const Effects, layer: Layer) [2]u32 {
    const held = switch (layer) {
        .first, .second, .third => effects.layers[@backingInt(layer)],
        .kept => effects.backdrops.texture,
    };
    return if (held) |made| made.size else .{ 0, 0 };
}

/// Readies the backdrops' texture for the frame of plan `out`: each kept
/// backdrop the texture does not hold turns `whole`. That is right only
/// where the frame draws, so the caller's thread planned such pictures as
/// `whole` already, and only a frame that draws all of the target,
/// `is_whole`, turns one the caller planned to keep.
pub fn prepareBackdrops(effects: *Effects, gpa: Allocator, out: *Plan, is_whole: bool) Allocator.Error!void {
    if (!out.has_kept_backdrop) return;
    const backdrops = &effects.backdrops;
    std.safety.assert(backdrops.texture != null);
    // A target that holds nothing was drawn by no frame that this
    // texture's pictures followed.
    if (is_whole) backdrops.held.clearRetainingCapacity();
    for (out.draws.items) |*draw| {
        const backdrop = &draw.backdrop;
        if (backdrop.mode == .none) continue;
        const found = for (backdrops.held.items) |held| {
            if (held.segment == draw.segment and held.record == draw.open_record) break held;
        } else null;
        if (found) |held| if (held.stamp == backdrop.stamp and backdrop.mode != .whole) continue;
        backdrop.mode = .whole;
        var i: usize = 0;
        while (i < backdrops.held.items.len) {
            const held = backdrops.held.items[i];
            if ((held.segment == draw.segment and held.record == draw.open_record) or held.place.overlaps(backdrop.place)) {
                _ = backdrops.held.swapRemove(i);
                continue;
            }
            i += 1;
        }
        try backdrops.held.append(gpa, .{ .segment = draw.segment, .record = draw.open_record, .stamp = backdrop.stamp, .place = backdrop.place });
    }
}

/// Whether the layers keep the texture of `draw` as its stamp says.
pub fn isKept(effects: *const Effects, draw: Draw) bool {
    if (draw.holds_backdrop) return false;
    for (effects.kept.items) |kept| {
        if (kept.segment == draw.segment and kept.record == draw.open_record) {
            return kept.stamp == draw.stamp and std.meta.eql(kept.rect, draw.home) and kept.layer == draw.layer;
        }
    }
    return false;
}

/// Whether the layers hold a texture of `draw` at its home, in its layer,
/// though perhaps one that records of another stamp drew.
pub fn holdsHome(effects: *const Effects, draw: Draw) bool {
    for (effects.kept.items) |kept| {
        if (kept.segment == draw.segment and kept.record == draw.open_record) {
            return std.meta.eql(kept.rect, draw.home) and kept.layer == draw.layer;
        }
    }
    return false;
}

/// Says that the layers now keep the texture of `draw`, and that every
/// other texture its rectangle reaches is gone.
pub fn keep(effects: *Effects, gpa: Allocator, draw: Draw) Allocator.Error!void {
    effects.forget(draw.home);
    for (effects.kept.items, 0..) |kept, i| {
        if (kept.segment != draw.segment or kept.record != draw.open_record) continue;
        _ = effects.kept.swapRemove(i);
        break;
    }
    try effects.kept.append(gpa, .{ .segment = draw.segment, .record = draw.open_record, .stamp = draw.stamp, .layer = draw.layer, .rect = draw.home });
}

/// Says that the layers keep no texture that `rect` reaches, since a step
/// draws there.
pub fn forget(effects: *Effects, rect: scene.PixelRect) void {
    var i: usize = 0;
    while (i < effects.kept.items.len) {
        if (effects.kept.items[i].rect.overlaps(rect)) {
            _ = effects.kept.swapRemove(i);
        } else {
            i += 1;
        }
    }
}

/// Homes packed in shelves, left to right and then down, in the first two
/// layers, as wide as the largest texture.
const Shelves = struct {
    /// The size of the target, or more on a side where a texture reaches
    /// past it.
    size: [2]u32,
    /// The most pixels a layer may have along a side.
    largest: u32,
    end: End = .{},
    /// The home that the filters of backdrops share, since each backdrop's
    /// picture is drawn before the next one's filters.
    shared: scene.PixelRect = .{},
    /// The shared home that `spare` packs textures into, those that find no
    /// room outside it.
    spare_home: scene.PixelRect = .{},
    spare: End = .{},
    /// Where the homes of what is inside the innermost open group begin, or
    /// null while none of them may give its home up.
    mark: ?Mark = null,

    const Mark = struct { end: End, shared: scene.PixelRect };

    /// Where the next home of an area goes: from `x` on in the row that begins
    /// at `y` and is `row` tall so far.
    const End = struct {
        x: u32 = 0,
        y: u32 = 0,
        row: u32 = 0,

        /// A home of `rect`'s size in `area`, or null when none is left.
        fn place(end: *End, area: scene.PixelRect, rect: scene.PixelRect) ?scene.PixelRect {
            if (rect.w > area.w) return null;
            if (end.x + rect.w > area.w) {
                end.y += end.row;
                end.x = 0;
                end.row = 0;
            }
            if (end.y + rect.h > area.h) return null;
            const home: scene.PixelRect = .{ .x = area.x + end.x, .y = area.y + end.y, .w = rect.w, .h = rect.h };
            end.x += rect.w;
            end.row = @max(end.row, rect.h);
            return home;
        }
    };

    /// How many times as tall as `size` the shelves are for the texture of a
    /// group with none around it, before `placeTexture` looks further.
    const texture_heights = 2;
    /// How many for everything else.
    const most_heights = 3;
    /// How many for what is inside a group and finds no room in those, where
    /// `largest` allows: a group of the window's size at each depth needs
    /// one height more, and with no home it draws with no effect.
    const nested_heights = 6;

    /// A home of `rect`'s size in shelves `heights` times as tall as `size`,
    /// and whether it fits. One that does not is `rect` itself, which
    /// overlaps other homes.
    fn place(shelves: *Shelves, rect: scene.PixelRect, heights: u32) struct { scene.PixelRect, bool } {
        const area: scene.PixelRect = .{ .x = 0, .y = 0, .w = shelves.size[0], .h = heights * shelves.size[1] };
        const home = shelves.end.place(area, rect) orelse return .{ rect, false };
        return .{ home, true };
    }

    /// A home for the texture of a group with none around it. With no room in
    /// its shelves it is a part of the home that the filters of backdrops
    /// share, which keeps it until a backdrop is filtered again. With none there
    /// it is as far below the shelves as that home is tall, and at last `rect`
    /// itself.
    fn placeTexture(shelves: *Shelves, rect: scene.PixelRect) scene.PixelRect {
        const home, const is_own = shelves.place(rect, texture_heights);
        if (is_own) return home;
        if (!std.meta.eql(shelves.spare_home, shelves.shared)) {
            shelves.spare_home = shelves.shared;
            shelves.spare = .{};
        }
        if (shelves.spare.place(shelves.spare_home, rect)) |inside| return inside;
        const area: scene.PixelRect = .{ .x = 0, .y = 0, .w = shelves.size[0], .h = texture_heights * shelves.size[1] + shelves.shared.h };
        return shelves.end.place(area, rect) orelse rect;
    }

    /// A home for something inside a group, or for a step of the innermost
    /// open one, as `place` gives one. With no room left it takes the homes
    /// of the groups that closed inside the innermost, since each has drawn
    /// into its texture by then, and more heights after that.
    fn placeInside(shelves: *Shelves, rect: scene.PixelRect) struct { scene.PixelRect, bool } {
        const home, const is_own = shelves.place(rect, most_heights);
        if (is_own) return .{ home, true };
        const full = shelves.*;
        if (shelves.mark) |mark| {
            shelves.rewind(mark);
            const again, const has_room = shelves.place(rect, most_heights);
            if (has_room) return .{ again, true };
        }
        const below, const has_room = shelves.place(rect, @max(most_heights, @min(nested_heights, shelves.largest / shelves.size[1])));
        if (!has_room) shelves.* = full;
        return .{ below, has_room };
    }

    fn here(shelves: *const Shelves) Mark {
        return .{ .end = shelves.end, .shared = shelves.shared };
    }

    fn rewind(shelves: *Shelves, mark: Mark) void {
        shelves.end = mark.end;
        shelves.shared = mark.shared;
    }

    /// Makes the shelves as large as `extent` needs, which may reach past
    /// the target, and returns whether layers of `largest` pixels along each
    /// side hold them.
    fn widen(shelves: *Shelves, extent: filter_reach.Extent, largest: u32) bool {
        const w = @max(shelves.size[0], extent.w);
        const h = @max(shelves.size[1], extent.h);
        if (w > @max(shelves.size[0], largest)) return false;
        if (h > shelves.size[1] and most_heights * h > largest) return false;
        shelves.size = .{ w, h };
        return true;
    }

    /// Where the filters of a backdrop as large as `rect` draw: the shared
    /// home when it holds `rect`, and a new one that later backdrops share
    /// otherwise. With no room for one, `rect` itself for a group with none
    /// around it, and null for one inside `parent`, whose texture is half
    /// drawn, as is every texture around it.
    fn placeBackdrop(shelves: *Shelves, draws: []const Draw, parent: u32, rect: scene.PixelRect) ?scene.PixelRect {
        const home: scene.PixelRect = .{ .x = shelves.shared.x, .y = shelves.shared.y, .w = rect.w, .h = rect.h };
        const is_free = rect.w <= shelves.shared.w and rect.h <= shelves.shared.h and is_free: {
            var around = parent;
            while (around != none) : (around = draws[around].parent) {
                if (draws[around].home.overlaps(home)) break :is_free false;
            }
            break :is_free true;
        };
        if (is_free) return home;
        const own, const is_own = if (parent == none) shelves.place(rect, most_heights) else shelves.placeInside(rect);
        if (is_own) shelves.shared = own;
        return if (is_own or parent == none) own else null;
    }
};

/// What `plan` writes for the frame.
pub const Plan = struct {
    draws: std.ArrayList(Draw) = .empty,
    runs: std.ArrayList(Run) = .empty,
    steps: std.ArrayList(Step) = .empty,
    passes: std.ArrayList(Pass) = .empty,
    /// The shapes of the clip paths and of the backdrops' corners, as
    /// `record.frag` reads them from the buffer of planes, each from its
    /// first vector on.
    shapes: std.ArrayList([4]f32) = .empty,
    /// The version of the segment of each item of the scene that the stamps
    /// are worked out for, or none before the first are.
    versions: std.ArrayList(Version) = .empty,
    /// Whether a draw keeps the picture of its backdrop filter.
    has_kept_backdrop: bool = false,
    /// Whether a run has an `opacity`, which `stamp` does not work out again.
    has_faded_run: bool = false,
    /// Whether `stamp` changed a pass since the renderer last wrote them.
    has_new_pass: bool = false,

    /// What moves on when the records of a segment, or texels that they draw,
    /// change.
    const Version = struct {
        generation: u32,
        texels: u32,

        fn of(drawn: *const scene.Scene, segment: u32) Version {
            return .{ .generation = drawn.segments.items[segment].generation, .texels = drawn.texelMovesOf(segment) };
        }
    };

    pub fn clear(planned: *Plan) void {
        planned.versions.clearRetainingCapacity();
        planned.has_kept_backdrop = false;
        planned.has_faded_run = false;
        planned.has_new_pass = false;
        planned.draws.clearRetainingCapacity();
        planned.runs.clearRetainingCapacity();
        planned.steps.clearRetainingCapacity();
        planned.passes.clearRetainingCapacity();
        planned.shapes.clearRetainingCapacity();
    }

    pub fn deinit(planned: *Plan, gpa: Allocator) void {
        planned.draws.deinit(gpa);
        planned.runs.deinit(gpa);
        planned.steps.deinit(gpa);
        planned.passes.deinit(gpa);
        planned.shapes.deinit(gpa);
        planned.versions.deinit(gpa);
        planned.* = undefined;
    }

    /// How large each layer, by `Layer`, must be for the plan's frame: out to
    /// the farthest corner its groups and steps draw there, or zero for a
    /// layer it does not use. Whatever a pass reads, the plan drew first, so
    /// the reads need no look of their own.
    pub fn extents(planned: *const Plan) [4][2]u32 {
        var reach: [4][2]u32 = @splat(.{ 0, 0 });
        for (planned.draws.items) |draw| {
            extend(&reach, draw.records, draw.home);
            if (draw.has_mask) extend(&reach, .third, draw.home);
        }
        for (planned.steps.items) |step| switch (step.what) {
            .copy_behind => {
                extend(&reach, .third, step.rect);
                if (step.to) |from| extend(&reach, from, step.rect);
            },
            .pass => if (step.to) |to| extend(&reach, to, step.rect),
        };
        return reach;
    }

    /// Whether each group still has a texture where it needs one: a plain one
    /// that begins to fade does, and one that ends does not.
    pub fn standsFor(planned: *const Plan, drawn: *const scene.Scene) bool {
        for (planned.draws.items) |draw| {
            if (draw.is_plain and draw.is_bare != (groupOf(drawn, draw).alpha == 1)) return false;
        }
        return true;
    }

    fn extend(reach: *[4][2]u32, layer: Layer, rect: scene.PixelRect) void {
        if (rect.isEmpty()) return;
        const extent = &reach[@backingInt(layer)];
        extent[0] = @max(extent[0], rect.x + rect.w);
        extent[1] = @max(extent[1], rect.y + rect.h);
    }
};

/// Finds the groups the items of `drawn` draw, those inside others too,
/// as deep as `max_depth`, and writes their steps and passes into `plan`,
/// for a target `size` large and layers of at most `largest` pixels along a
/// side. `shapes_base` is where the shapes will start in the buffer of
/// planes, and `half_planes` is the renderer's, as `scene.emitContext` takes
/// it. The draws are in the order of their open records, so each comes after
/// the group around it.
pub fn plan(gpa: Allocator, out: *Plan, drawn: *const scene.Scene, size: [2]u32, largest: u32, shapes_base: u32, half_planes: *std.ArrayList(space.HalfPlane)) Allocator.Error!void {
    out.clear();
    if (drawn.effects.items.len == 0) return;
    const items = drawn.items.items;
    // The groups open, outermost first, as indices into the draws, each
    // with whether its mask's records have begun.
    var open: [max_depth]u32 = undefined;
    var masking: [max_depth]bool = undefined;
    // Where the homes of what each holds begin.
    var marks: [max_depth]Shelves.Mark = undefined;
    var depth: u32 = 0;
    // The groups open inside the innermost of those that draw with no
    // effect of their own, and the depth among them of the first whose
    // mask's records the walk passes over, or 0.
    var ignored: u32 = 0;
    var skipping: u32 = 0;
    // The alphas of those groups, multiplied, but for one at 0, whose
    // records the walk passes over.
    var faded: f32 = 1;
    var shelves: Shelves = .{ .size = size, .largest = largest };
    // Where the pictures of backdrops that show over others are kept.
    var pictures: Shelves = .{ .size = size, .largest = largest, .end = .{ .y = size[1] } };
    const has_videos = drawn.videos.entries.items.len != 0;
    for (items, 0..) |item, item_index| {
        if (item.len == 0) continue;
        const records = drawn.segments.items[item.segment].records.items[item.first..][0..item.len];
        // The run of this item's records that draws into the innermost
        // open group.
        var run_start: ?u32 = if (depth != 0 and skipping == 0) item.first else null;
        var stops: scene.Stops = .init(drawn, item, depth != 0);
        while (stops.next()) |index| {
            const record = records[index - item.first];
            const mark = record.groupOf();
            const is_context = record.contextIndex() != null and record.rect.w > 0;
            const video = if (has_videos and depth != 0) record.videoIndex() else null;
            if (depth != 0 and (mark != null or is_context or video != null)) {
                if (run_start) |run| try appendRun(gpa, out, .{ .item = @intCast(item_index), .first = run, .end = index, .owner = open[depth - 1], .part = if (masking[depth - 1]) .mask else .records, .opacity = faded });
                run_start = null;
                // A 3D context inside a group draws into its texture, as
                // the software renderer draws it, and moves with its planes.
                if (is_context and skipping == 0) try appendRun(gpa, out, .{ .item = @intCast(item_index), .first = index, .end = index + 1, .owner = open[depth - 1], .part = if (masking[depth - 1]) .mask_context else .context, .record = index, .opacity = faded });
                // A video draws its picture there with its own pipeline.
                if (video != null and skipping == 0 and !masking[depth - 1]) try appendRun(gpa, out, .{ .item = @intCast(item_index), .first = index, .end = index + 1, .owner = open[depth - 1], .part = .video, .record = index, .opacity = faded });
            }
            if (mark == null) {
                if (depth != 0 and skipping == 0 and (is_context or video != null)) run_start = index + 1;
                continue;
            }
            switch (mark.?.part) {
                .open => open: {
                    const group = &drawn.effects.items[item.segment].groups.items[mark.?.index];
                    if (ignored != 0 or depth == max_depth) {
                        ignored += 1;
                        ignore(out, bareAlpha(group), ignored, &faded, &skipping);
                        break :open;
                    }
                    const placement = drawn.placements.items[item.placement];
                    const parent: u32 = if (depth == 0) none else open[depth - 1];
                    const within: filter_reach.Extent = if (parent == none) .ofWindow(size) else out.draws.items[parent].texture.held;
                    var texture: filter_reach.Texture = .of(group, record.rect, placement, drawn.scale, within);
                    if (!std.meta.eql(texture.held, texture.shown) and !shelves.widen(texture.held, largest)) texture.held = texture.shown;
                    const held: scene.PixelRect = .{ .x = @intCast(@max(texture.held.x, 0)), .y = @intCast(@max(texture.held.y, 0)), .w = texture.held.w, .h = texture.held.h };
                    // A group that composites into the target places its
                    // home after its backdrop filter's, so that the
                    // filter's steps, which draw into both of the first two
                    // layers, draw at the top of them.
                    const is_backdrop_first = parent == none and group.backdrop_filter.len != 0;
                    const is_plain = parent == none and isPlain(drawn, item_index, index, texture.shown);
                    const is_bare = is_plain and group.alpha == 1;
                    // A texture that finds no room overlaps others, and the
                    // one drawn last stays, as `keep` says. A group inside
                    // another cannot share one, and draws with no effect.
                    const home, const is_own = if (held.isEmpty() or is_backdrop_first or is_bare) .{ held, false } else if (parent == none) .{ shelves.placeTexture(held), true } else shelves.placeInside(held);
                    // A picture has no step that draws into the layer of
                    // the group around it, so its own rectangle in the
                    // other layer serves it inside a group too. Its
                    // records drawn with no effect would show the old
                    // state of a view transition over the new one.
                    if (held.isEmpty() or (!is_own and parent != none and group.picture == null)) {
                        ignored += 1;
                        ignore(out, bareAlpha(group), ignored, &faded, &skipping);
                        break :open;
                    }
                    const draw_index: u32 = @intCast(out.draws.items.len);
                    if (parent != none) try appendRun(gpa, out, .{ .item = @intCast(item_index), .first = draw_index, .end = draw_index + 1, .owner = parent, .part = .nested });
                    var draw: Draw = .{
                        .open_item = @intCast(item_index),
                        .open_record = index,
                        .mask_item = 0,
                        .mask_record = 0,
                        .close_item = 0,
                        .close_record = 0,
                        .has_mask = false,
                        .segment = item.segment,
                        .first_run = @intCast(out.runs.items.len),
                        .mask_run = 0,
                        .end_run = 0,
                        .rect = texture.shown.inWindow(size),
                        .texture = texture,
                        .home = home,
                        .first_backdrop = 0,
                        .end_backdrop = 0,
                        .first_step = 0,
                        .end_step = 0,
                        .layer = .first,
                        .first_composite = 0,
                        .end_composite = 0,
                        .parent = parent,
                        .in_mask = parent != none and masking[depth - 1],
                        .alpha = group.alpha,
                        .is_plain = is_plain,
                        .is_bare = is_bare,
                        .records = if (parent == none) .first else recordsLayer(group, drawn.filters, out.draws.items[parent].records),
                    };
                    // The filters of its backdrop keep out of its home.
                    shelves.mark = null;
                    try planBackdrop(gpa, out, drawn, group, placement, size, shapes_base, &shelves, &pictures, &draw, @intCast(item_index));
                    if (is_bare) {
                        endWhereItOpens(out, group, &draw);
                        try out.draws.append(gpa, draw);
                        break :open;
                    }
                    if (is_backdrop_first) draw.home = shelves.placeTexture(held);
                    try placeHeldBackdrop(gpa, out, drawn, group, placement, size, shapes_base, &draw);
                    try out.draws.append(gpa, draw);
                    open[depth] = draw_index;
                    masking[depth] = false;
                    marks[depth] = shelves.here();
                    shelves.mark = marks[depth];
                    depth += 1;
                },
                .mask => if (ignored != 0) {
                    if (skipping == 0) skipping = ignored;
                } else if (depth != 0) {
                    const draw = &out.draws.items[open[depth - 1]];
                    // No run holds the record, which says how the layer meets
                    // those before it.
                    draw.own_stamp = std.hash.Wyhash.hash(draw.own_stamp, std.mem.asBytes(&record.a));
                    const is_folded = draw.mask_look.is_folded;
                    if (draw.has_mask) {
                        if (is_folded) try planFold(gpa, out, drawn.scale, open[depth - 1], @intCast(item_index), false);
                        draw.mask_look = mark.?.mask;
                        draw.mask_look.is_folded = is_folded;
                    } else {
                        draw.has_mask = true;
                        draw.mask_item = @intCast(item_index);
                        draw.mask_record = index;
                        draw.mask_run = @intCast(out.runs.items.len);
                        draw.mask_look = mark.?.mask;
                        // A mask that folds its layers needs a second home,
                        // and one that finds none draws its layers over
                        // each other.
                        if (draw.mask_look.is_folded) {
                            const fold_home, const is_own = shelves.placeInside(draw.home);
                            marks[depth - 1] = shelves.here();
                            shelves.mark = marks[depth - 1];
                            draw.fold_home = fold_home;
                            draw.mask_look.is_folded = is_own;
                        }
                    }
                    masking[depth - 1] = true;
                },
                .close => if (ignored != 0) {
                    if (skipping == ignored) skipping = 0;
                    ignored -= 1;
                    if (faded != 1) {
                        const alpha = drawn.effects.items[item.segment].groups.items[mark.?.index].alpha;
                        faded = if (ignored == 0) 1 else if (alpha > 0) faded / alpha else faded;
                    }
                } else if (depth != 0) {
                    depth -= 1;
                    const draw_index = open[depth];
                    const draw = &out.draws.items[draw_index];
                    draw.close_item = @intCast(item_index);
                    draw.close_record = index;
                    if (draw.has_mask and draw.mask_look.is_folded) try planFold(gpa, out, drawn.scale, draw_index, @intCast(item_index), true);
                    draw.end_run = @intCast(out.runs.items.len);
                    if (!draw.has_mask) {
                        draw.mask_item = draw.close_item;
                        draw.mask_record = draw.close_record;
                        draw.mask_run = draw.end_run;
                    }
                    const open_item = items[draw.open_item];
                    const record_at = drawn.segments.items[open_item.segment].records.items[draw.open_record];
                    const group = &drawn.effects.items[open_item.segment].groups.items[record_at.groupOf().?.index];
                    draw.is_local = group.filter.len == 0 and group.blend == .normal and group.picture == null and !draw.has_mask;
                    draw.look = group_stamp.look(group);
                    try planSteps(gpa, out, drawn, group, drawn.placements.items[open_item.placement], size, shapes_base, &shelves, draw_index);
                    shelves.mark = if (depth == 0) null else marks[depth - 1];
                },
            }
            if (depth != 0 and skipping == 0) run_start = index + 1;
        }
        if (run_start) |run| try appendRun(gpa, out, .{ .item = @intCast(item_index), .first = run, .end = item.first + item.len, .owner = open[depth - 1], .part = if (masking[depth - 1]) .mask else .records, .opacity = faded });
    }
    for (out.draws.items) |*draw| {
        if (draw.parent != none) out.draws.items[draw.parent].is_exact = true;
        draw.is_exact = !draw.is_local or draw.parent != none;
    }
    try stamp(gpa, out, drawn, half_planes);
}

/// The alpha of `group` when it draws with no effect of its own, which
/// leaves out a shadow.
fn bareAlpha(group: *const scene.Group) f32 {
    return if (group.is_shadow) 0 else group.alpha;
}

/// Counts the alpha of a group that draws with no effect of its own, the
/// `ignored`th open, into `faded`, or has the walk pass over the records of
/// one at 0.
fn ignore(out: *Plan, alpha: f32, ignored: u32, faded: *f32, skipping: *u32) void {
    if (alpha == 1) return;
    out.has_faded_run = true;
    if (alpha > 0) {
        faded.* *= alpha;
    } else if (skipping.* == 0) {
        skipping.* = ignored;
    }
}

/// Works out the stamp of each draw of `planned`, which `plan` made for the
/// items that `drawn` still has where they were: a hash of all that draws
/// into its texture. Past the first time only the runs whose records changed
/// since are hashed. Gives the passes of a group whose alpha changed the one
/// it has now. `half_planes` is the renderer's, as `plan` takes it.
pub fn stamp(gpa: Allocator, planned: *Plan, drawn: *const scene.Scene, half_planes: *std.ArrayList(space.HalfPlane)) Allocator.Error!void {
    const items = drawn.items.items;
    const draws = planned.draws.items;
    const is_first = planned.versions.items.len != items.len;
    for (draws) |*draw| {
        const item = items[draw.open_item];
        const version: Plan.Version = .of(drawn, item.segment);
        if (!is_first and std.meta.eql(planned.versions.items[draw.open_item], version)) continue;
        var hasher: std.hash.Wyhash = .init(0);
        hasher.update(std.mem.asBytes(&drawn.segments.items[item.segment].records.items[draw.open_record].rect));
        hasher.update(std.mem.asBytes(&drawn.scale));
        hasher.update(std.mem.asBytes(&item.segment));
        hasher.update(std.mem.asBytes(&drawn.placements.items[item.placement]));
        if (draw.is_exact) {
            hasher.update(std.mem.asBytes(&draw.texture));
            hasher.update(std.mem.asBytes(&group_stamp.lookOfTexture(groupOf(drawn, draw.*))));
        } else hasher.update(std.mem.asBytes(&version));
        const opened = hasher.final();
        draw.own_stamp = draw.own_stamp -% draw.open_stamp +% opened;
        draw.open_stamp = opened;
    }
    for (planned.runs.items) |*run| {
        const item = items[run.item];
        const segment = &drawn.segments.items[item.segment];
        const version: Plan.Version = .of(drawn, item.segment);
        const is_changed = is_first or !std.meta.eql(planned.versions.items[run.item], version);
        const hash: u64 = switch (run.part) {
            .records, .mask => hash: {
                if (!is_changed) continue;
                var hasher: std.hash.Wyhash = .init(run.item - draws[run.owner].open_item);
                hasher.update(std.mem.asBytes(&[_]u32{ item.segment, run.first, run.end, @intFromBool(run.part == .mask) }));
                hasher.update(std.mem.asBytes(&placementOf(drawn, item, run.*)));
                if (draws[run.owner].is_exact) {
                    group_stamp.hashRecords(&hasher, drawn, item.segment, run.first, run.end, item.placement);
                } else hasher.update(std.mem.asBytes(&version));
                break :hash hasher.final();
            },
            .context, .mask_context => hash: {
                const record = segment.records.items[run.record];
                const planes = scene.context_stamp.versionOf(drawn, item.segment, record);
                if (!is_first and planes != null and std.meta.eql(planes, run.version)) continue;
                run.version = planes;
                const Hashed = extern struct { stamp: u64, segment: u32, record: u32, is_mask: u32, placement: scene.Placement };
                break :hash std.hash.Wyhash.hash(run.item - draws[run.owner].open_item, std.mem.asBytes(&Hashed{
                    .stamp = try scene.context_stamp.of(drawn, gpa, half_planes, item.segment, record),
                    .segment = item.segment,
                    .record = run.record,
                    .is_mask = @intFromBool(run.part == .mask_context),
                    .placement = placementOf(drawn, item, run.*),
                }));
            },
            // A new picture changes no record.
            .video => hash: {
                const player = drawn.videos.playerAt(segment.records.items[run.record].videoIndex().?) orelse continue;
                const shown = player.showing() orelse continue;
                break :hash std.hash.Wyhash.hash(run.item - draws[run.owner].open_item, std.mem.asBytes(&shown.stamp));
            },
            .nested, .fold, .folded, .backdrop => continue,
        };
        const draw = &draws[run.owner];
        draw.own_stamp = draw.own_stamp -% run.stamp +% hash;
        run.stamp = hash;
    }
    try planned.versions.resize(gpa, items.len);
    for (planned.versions.items, items) |*seen, item| seen.* = .of(drawn, item.segment);
    for (draws) |*draw| {
        draw.stamp = draw.own_stamp;
        const group = groupOf(drawn, draw.*);
        if (group.alpha != draw.alpha) refade(planned, drawn, draw, group);
    }
    // A draw comes after the group around it, so from the last back each is
    // whole when the one around it takes it.
    var index = draws.len;
    while (index != 0) {
        index -= 1;
        const draw = &draws[index];
        if (draw.parent == none) continue;
        const around = &draws[draw.parent];
        const alpha: u32 = @bitCast(draw.alpha);
        around.stamp = std.hash.Wyhash.hash(around.stamp, std.mem.asBytes(&[_]u64{ draw.stamp, (@as(u64, alpha) << 32) | (draw.first_run - around.first_run) }));
        // A picture moves with no record changed.
        if (groupOf(drawn, draw.*).picture) |shown| around.stamp = std.hash.Wyhash.hash(around.stamp, std.mem.asBytes(shown));
    }
}

/// The group that `draw` draws.
fn groupOf(drawn: *const scene.Scene, draw: Draw) *const scene.Group {
    const record = drawn.segments.items[draw.segment].records.items[draw.open_record];
    return &drawn.effects.items[draw.segment].groups.items[record.groupOf().?.index];
}

/// Where the records of `run`, a run of `item`, draw, with its opacity.
fn placementOf(drawn: *const scene.Scene, item: scene.DrawItem, run: Run) scene.Placement {
    var placement = drawn.placements.items[item.placement];
    placement.opacity *= run.opacity;
    return placement;
}

/// Whether the group that record `open_record` of item `open_item` opens does
/// nothing to what its records draw but fade it, and nothing inside it reads
/// only what the group drew, as a backdrop filter or a blend mode does
/// (filter-effects-2 §BackdropRoot). A group that draws nothing and holds only
/// its own backdrop filter is one too. A curve that cuts the group cuts its
/// texture once, and would cut each of its records alone.
fn isPlain(drawn: *const scene.Scene, open_item: usize, open_record: u32, shown: filter_reach.Extent) bool {
    const items = drawn.items.items;
    const own_segment = items[open_item].segment;
    const own_records = drawn.segments.items[own_segment].records.items;
    const own = &drawn.effects.items[own_segment].groups.items[own_records[open_record].groupOf().?.index];
    if (own.filter.len != 0 or own.blend != .normal or own.picture != null or own.has_mask) return false;
    if (open_record + 1 < items[open_item].first + items[open_item].len) {
        if (own_records[open_record + 1].groupOf()) |next| if (next.part == .close) return true;
    }
    if (own.clip_path != null or isCutRound(drawn, items[open_item].placement, shown)) return false;
    var depth: u32 = 0;
    for (items[open_item..], open_item..) |item, item_index| {
        if (item.segment >= drawn.effects.items.len) continue;
        const groups = drawn.effects.items[item.segment].groups.items;
        if (groups.len == 0) continue;
        const first = if (item_index == open_item) open_record else item.first;
        for (drawn.segments.items[item.segment].records.items[first .. item.first + item.len]) |record| {
            const mark = record.groupOf() orelse continue;
            switch (mark.part) {
                .open => {
                    const group = &groups[mark.index];
                    if (depth != 0 and (group.backdrop_filter.len != 0 or group.blend != .normal)) return false;
                    depth += 1;
                },
                .mask => {},
                .close => {
                    depth -= 1;
                    if (depth == 0) return true;
                },
            }
        }
    }
    return true;
}

/// Whether a curve that cuts placement `placement` may cut something of
/// `shown`, pixels of the window: a traced edge, or a corner that reaches it.
fn isCutRound(drawn: *const scene.Scene, placement: u32, shown: filter_reach.Extent) bool {
    const rect: geometry.Rect = .{ .x = @floatFromInt(shown.x), .y = @floatFromInt(shown.y), .w = @floatFromInt(shown.w), .h = @floatFromInt(shown.h) };
    var at = drawn.curveOf(placement);
    while (at != scene.Curve.none) : (at = drawn.curves.items[at].parent) {
        const curve = drawn.curves.items[at];
        if (curve.traced != scene.Curve.none or !curve.padding().scaled(drawn.scale).clears(rect, 1)) return true;
    }
    return false;
}

/// Makes `draw`, a bare group, end where it opens, with no texture: the walk of
/// the items goes on with its records.
fn endWhereItOpens(out: *const Plan, group: *const scene.Group, draw: *Draw) void {
    draw.is_local = true;
    draw.look = group_stamp.look(group);
    draw.home = .{};
    draw.close_item = draw.open_item;
    draw.close_record = draw.open_record;
    draw.mask_item = draw.open_item;
    draw.mask_record = draw.open_record;
    draw.mask_run = draw.first_run;
    draw.end_run = draw.first_run;
    draw.first_step = @intCast(out.steps.items.len);
    draw.end_step = draw.first_step;
    draw.first_composite = draw.first_step;
    draw.end_composite = draw.first_step;
}

/// Gives the passes that draw `draw` from its texture the alpha that its
/// group, `group`, has now.
fn refade(planned: *Plan, drawn: *const scene.Scene, draw: *Draw, group: *const scene.Group) void {
    draw.alpha = group.alpha;
    planned.has_new_pass = true;
    const steps = planned.steps.items;
    if (group.picture == null) planned.passes.items[steps[draw.end_composite - 1].pass].b[1] = unorm(1 - group.alpha);
    if (draw.end_backdrop != draw.first_backdrop and !draw.holds_backdrop) {
        const placement = drawn.placements.items[drawn.items.items[draw.open_item].placement];
        planned.passes.items[steps[draw.end_backdrop - 1].pass].b[2] = unorm(1 - backdropAlpha(group, placement));
    }
    draw.look = group_stamp.look(group);
}

/// How far the picture of `group`'s backdrop filter shows where it draws:
/// a texture that holds it fades with the group.
fn backdropAlpha(group: *const scene.Group, placement: scene.Placement) f32 {
    const alpha = group.backdrop_alpha * placement.opacity;
    return std.math.clamp(if (group.holdsBackdrop()) alpha else alpha * group.alpha, 0, 1);
}

/// `value` of 0 to 1 as a pass holds it.
fn unorm(value: f32) u16 {
    return @round(std.math.clamp(value, 0, 1) * 65535);
}

/// Plans the fold of the layer of draw `index`'s mask that its runs drew
/// last into the mask that the layers before it made, at its second home,
/// from one of the first two layers into the other, and the run of item
/// `item` that records it among the group's runs. The last fold copies
/// the mask into the third layer at the group's home, where the pass that
/// multiplies the texture by it reads it.
fn planFold(gpa: Allocator, out: *Plan, scale: f32, index: u32, item: u32, is_last: bool) Allocator.Error!void {
    const draw = &out.draws.items[index];
    const first: u32 = @intCast(out.steps.items.len);
    const look = draw.mask_look;
    const flags: u16 = @as(u16, @backingInt(look.composite)) | (@as(u16, @intFromBool(look.is_luminance)) << 2) | (@as(u16, @intFromBool(!draw.has_total)) << 3);
    const to = other(draw.fold_layer);
    try appendPass(gpa, out, .{
        .rect = logical(draw.fold_home, scale),
        .a = texels(draw.fold_home, 0),
        .b = .{ @intCast(draw.home.x), @intCast(draw.home.y), flags, 0 },
        .kind = .fold,
    }, .{ .what = .pass, .from = draw.fold_layer, .to = to, .composites = true, .rect = draw.fold_home });
    draw.fold_layer = to;
    draw.has_total = true;
    if (is_last) {
        try appendPass(gpa, out, .{ .rect = logical(draw.home, scale), .a = texels(draw.fold_home, 0), .kind = .composite }, .{ .what = .pass, .from = to, .to = .third, .rect = draw.home });
    }
    try appendRun(gpa, out, .{ .item = item, .first = first, .end = @intCast(out.steps.items.len), .owner = index, .part = if (is_last) .folded else .fold });
}

fn appendRun(gpa: Allocator, out: *Plan, run: Run) Allocator.Error!void {
    if (run.end > run.first) try out.runs.append(gpa, run);
}

/// The layer that a group inside one whose records draw into `around`
/// draws its records into: the one that its filters and its clip path
/// leave its texture in another layer than `around`, so that its
/// composite reads no image it draws into. A mask, which the walk meets
/// later, may take one more step, which `planSteps` then makes up for.
fn recordsLayer(group: *const scene.Group, elements: []const style.paint.FilterElement, around: Layer) Layer {
    const steps = @as(u32, @intFromBool(group.clip_path != null)) + filterSteps(group.filter, elements);
    return if (steps % 2 == 0) other(around) else around;
}

/// How many passes from one of the first two layers to the other the
/// filters of `filters` take, as `appendFilters` makes them: none for a
/// list that does not resolve, which draws no filter.
fn filterSteps(filters: []const style.Filter, elements: []const style.paint.FilterElement) u32 {
    if (!style.Filter.resolves(filters, elements)) return 0;
    var steps: u32 = 0;
    for (filters) |filter| steps += switch (filter) {
        .blur => 2,
        .url => |id| filterSteps(style.paint.FilterElement.find(elements, id).?.primitives, &.{}),
        else => 1,
    };
    return steps;
}

/// The other of the first two layers.
fn other(layer: Layer) Layer {
    return if (layer == .first) .second else .first;
}

/// The rectangle of `rect` in logical pixels of a scene at `scale`.
fn logical(rect: scene.PixelRect, scale: f32) geometry.Rect {
    return .{
        .x = @as(f32, @floatFromInt(rect.x)) / scale,
        .y = @as(f32, @floatFromInt(rect.y)) / scale,
        .w = @as(f32, @floatFromInt(rect.w)) / scale,
        .h = @as(f32, @floatFromInt(rect.h)) / scale,
    };
}

fn texels(rect: scene.PixelRect, down: u32) [4]u16 {
    return .{ @intCast(rect.x), @intCast(rect.y + down), @intCast(rect.w), @intCast(rect.h) };
}

/// Appends the passes of `filters` that read `source`, a rectangle of layer
/// `from`, and draw at `home`, from one of the first two layers to the
/// other, and returns the layer and the rectangle that hold the result.
/// `shift` is how far the source is from where it stands in the window. A
/// blur reads nothing past the source, or with `mirrors` its mirror image. A
/// drop shadow takes a second home from `shelves`, and draws nothing when
/// none fits or when it reads the third layer, as the first filter of a
/// backdrop does.
fn appendFilters(gpa: Allocator, out: *Plan, filters: []const style.Filter, elements: []const style.paint.FilterElement, scale: f32, source: scene.PixelRect, from: Layer, home: scene.PixelRect, shift: [2]f32, mirrors: bool, shapes_base: u32, shelves: *Shelves) Allocator.Error!struct { Layer, scene.PixelRect } {
    var at = from;
    var reads = source;
    // A list that names an element the window lacks draws no filter,
    // filter-effects-1 §FilterProperty.
    if (!style.Filter.resolves(filters, elements)) return .{ at, reads };
    for (filters) |filter| {
        if (filter == .url) {
            const element = style.paint.FilterElement.find(elements, filter.url).?;
            at, reads = try appendFilters(gpa, out, element.primitives, &.{}, scale, reads, at, home, shift, mirrors, shapes_base, shelves);
            continue;
        }
        if (filter == .drop_shadow) {
            if (at == .third) continue;
            at, reads = try appendDropShadow(gpa, out, filter.drop_shadow, scale, reads, at, home, shift, shapes_base, shelves) orelse continue;
            continue;
        }
        const functions: [2]?Pass.Kind = switch (filter) {
            .blur => .{ .blur_across, .blur_down },
            else => .{ .color, null },
        };
        for (functions) |maybe| {
            const kind = maybe orelse continue;
            const to: Layer = if (at == .first) .second else .first;
            var pass: Pass = .{ .rect = logical(home, scale), .a = texels(reads, 0), .kind = kind, .flags = @intFromBool(mirrors) };
            switch (filter) {
                .blur => |deviation| pass.b[0] = blurSteps(deviation, scale),
                else => {
                    const id: u16, const amount: f32 = switch (filter) {
                        .brightness => |v| .{ 1, v },
                        .contrast => |v| .{ 2, v },
                        .grayscale => |v| .{ 3, v },
                        .hue_rotate => |v| .{ 4, v },
                        .invert => |v| .{ 5, v },
                        .opacity => |v| .{ 6, v },
                        .saturate => |v| .{ 7, v },
                        .sepia => |v| .{ 8, v },
                        .color_matrix => .{ 9, 0 },
                        .blur, .drop_shadow, .url => unreachable,
                    };
                    const bits: u32 = @bitCast(amount);
                    pass.b = .{ @truncate(bits), @truncate(bits >> 16), id, 0 };
                    // A color matrix's twenty numbers go after the shapes,
                    // its four rows and then its constants, and the pass
                    // names where they start.
                    if (filter == .color_matrix) {
                        const m = filter.color_matrix;
                        pass.b[3] = @intCast(shapes_base + out.shapes.items.len);
                        for (m) |matrix_row| try out.shapes.append(gpa, matrix_row[0..4].*);
                        try out.shapes.append(gpa, .{ m[0][4], m[1][4], m[2][4], m[3][4] });
                    }
                },
            }
            try out.passes.append(gpa, pass);
            try out.steps.append(gpa, .{ .what = .pass, .pass = @intCast(out.passes.items.len - 1), .from = at, .to = to, .rect = home });
            at = to;
            reads = home;
        }
    }
    return .{ at, reads };
}

/// The standard deviation of a blur as a pass holds it, in 64ths of a
/// device pixel.
fn blurSteps(deviation: f32, scale: f32) u16 {
    return @intFromFloat(@round(std.math.clamp(deviation * scale * 64, 0, 65535)));
}

/// Appends the passes of `drop-shadow()` over `source`, a rectangle of layer
/// `from`, as filter-effects-1 draws it: the source's alpha, moved, colored
/// and blurred at a second home, then the shadow and the source over it at
/// `home` in the other layer. Returns that layer and `home`, or null when no
/// second home fits. `shift` is as `appendFilters` takes it.
fn appendDropShadow(gpa: Allocator, out: *Plan, cast: style.DropShadow, scale: f32, source: scene.PixelRect, from: Layer, home: scene.PixelRect, shift: [2]f32, shapes_base: u32, shelves: *Shelves) Allocator.Error!?struct { Layer, scene.PixelRect } {
    const second, const is_own = shelves.placeInside(home);
    if (!is_own) return null;
    const to = other(from);
    const dx: i16 = @intFromFloat(std.math.clamp(@round(cast.offset.x * scale), -32768, 32767));
    const dy: i16 = @intFromFloat(std.math.clamp(@round(cast.offset.y * scale), -32768, 32767));
    var bent: [2]u16 = .{ 0, 0 };
    if (cast.bend) |bend| {
        bent = .{ @intCast(shapes_base + out.shapes.items.len), 1 };
        // From a pixel of the second home to the window's logical pixels,
        // through the bend, and to a texel of the source.
        const to_x = shift[0] - @as(f32, @floatFromInt(source.x)) + @as(f32, @floatFromInt(second.x));
        const to_y = shift[1] - @as(f32, @floatFromInt(source.y)) + @as(f32, @floatFromInt(second.y));
        const before: space.Homography = .{ .h = .{ .{ 1 / scale, 0, -to_x / scale }, .{ 0, 1 / scale, -to_y / scale }, .{ 0, 0, 1 } } };
        const after: space.Homography = .{ .h = .{ .{ scale, 0, shift[0] }, .{ 0, scale, shift[1] }, .{ 0, 0, 1 } } };
        for (after.times(bend.*).times(before).h) |row| try out.shapes.append(gpa, .{ row[0], row[1], row[2], 0 });
    }
    try appendPass(gpa, out, .{ .rect = logical(second, scale), .a = texels(source, 0), .b = .{ @bitCast(dx), @bitCast(dy), bent[0], bent[1] }, .color = cast.color, .kind = .drop }, .{ .what = .pass, .from = from, .to = .third, .rect = second });
    if (cast.blur > 0) {
        const steps = blurSteps(cast.blur, scale);
        try appendPass(gpa, out, .{ .rect = logical(second, scale), .a = texels(second, 0), .b = .{ steps, 0, 0, 0 }, .kind = .blur_across }, .{ .what = .pass, .from = .third, .to = to, .rect = second });
        try appendPass(gpa, out, .{ .rect = logical(second, scale), .a = texels(second, 0), .b = .{ steps, 0, 0, 0 }, .kind = .blur_down }, .{ .what = .pass, .from = to, .to = .third, .rect = second });
    }
    try appendPass(gpa, out, .{ .rect = logical(home, scale), .a = texels(second, 0), .kind = .composite }, .{ .what = .pass, .from = .third, .to = to, .rect = home });
    try appendPass(gpa, out, .{ .rect = logical(home, scale), .a = texels(source, 0), .kind = .composite }, .{ .what = .pass, .from = from, .to = to, .keeps = true, .rect = home });
    return .{ to, home };
}

/// Appends `pass` and the step that draws it, which names it.
fn appendPass(gpa: Allocator, out: *Plan, pass: Pass, step: Step) Allocator.Error!void {
    try out.passes.append(gpa, pass);
    var named = step;
    named.pass = @intCast(out.passes.items.len - 1);
    try out.steps.append(gpa, named);
}

/// Appends a pass that copies `rect` of layer `from`, one of the first two,
/// to the same place in the other, and returns the other.
fn appendCopy(gpa: Allocator, out: *Plan, scale: f32, from: Layer, rect: scene.PixelRect) Allocator.Error!Layer {
    const to = other(from);
    try appendPass(gpa, out, .{ .rect = logical(rect, scale), .a = texels(rect, 0), .kind = .composite }, .{ .what = .pass, .from = from, .to = to, .rect = rect });
    return to;
}

/// Where `extent`, a part of what the texture of `around` holds, is in the
/// layers.
pub fn shifted(extent: filter_reach.Extent, around: Draw) scene.PixelRect {
    const held = around.texture.held;
    return .{
        .x = @as(u32, @intCast(extent.x - held.x)) + around.home.x,
        .y = @as(u32, @intCast(extent.y - held.y)) + around.home.y,
        .w = extent.w,
        .h = extent.h,
    };
}

/// Where `extent` composites: in the texture of `around`, or in the target
/// when no group is around it, whose pixels it then lies in.
fn composited(extent: filter_reach.Extent, around: ?Draw) scene.PixelRect {
    if (around) |outer| return shifted(extent, outer);
    return .{ .x = @intCast(extent.x), .y = @intCast(extent.y), .w = extent.w, .h = extent.h };
}

/// What the backdrop filter of `draw` reads, in device pixels of a window `size`
/// large. Its picture shows nowhere else.
pub fn backdropReads(of: *const Plan, draw: Draw, size: [2]u32) scene.PixelRect {
    const behind = of.steps.items[draw.first_backdrop].rect;
    if (draw.parent == none) return behind;
    const outer = of.draws.items[draw.parent];
    const held = outer.texture.held;
    var extent: filter_reach.Extent = .ofPixels(behind);
    extent.x += held.x - @as(i32, @intCast(outer.home.x));
    extent.y += held.y - @as(i32, @intCast(outer.home.y));
    return composited(extent.intersect(.ofWindow(size)), null);
}

/// How far `around`'s texture is from where it stands in the window, in
/// device pixels, or nothing for no group.
pub fn shiftOf(around: ?Draw) [2]f32 {
    const draw = around orelse return .{ 0, 0 };
    return .{
        @as(f32, @floatFromInt(draw.home.x)) - @as(f32, @floatFromInt(draw.texture.held.x)),
        @as(f32, @floatFromInt(draw.home.y)) - @as(f32, @floatFromInt(draw.texture.held.y)),
    };
}

/// Appends `figure`, a clip path or the path of a backdrop, or the rounded
/// border box of `group` where it is null, to the shapes, in device pixels
/// `shift` from those of the window, and returns where it starts in the
/// buffer of planes, or `Pass.no_shape` past the places a pass can name.
fn appendShape(gpa: Allocator, out: *Plan, figure: ?Figure, group: *const scene.Group, placement: scene.Placement, scale: f32, shapes_base: u32, shift: [2]f32) Allocator.Error!u16 {
    const start = shapes_base + out.shapes.items.len;
    if (start >= Pass.no_shape - 1) return Pass.no_shape;
    const whole: Figure = .{ .box = .{ .corners = .init(group.box, .{}, group.radii) } };
    const placed = (figure orelse whole).placed(placement.offset, scale).placed(.{ .x = shift[0], .y = shift[1] }, 1);
    if (placed.plain()) |plain| {
        const rect, const r = plain;
        const kind: f32 = if (figure == null) 5 else 1;
        try out.shapes.appendSlice(gpa, &.{ .{ kind, 0, 0, 0 }, .{ rect.x, rect.y, rect.w, rect.h }, .{ r.top_left, r.top_right, r.bottom_right, r.bottom_left } });
    } else if (placed == .oval) {
        const oval = placed.oval;
        const is_circle = oval.radii.w == oval.radii.h and oval.radii.w > 0;
        try out.shapes.appendSlice(gpa, &.{ .{ if (is_circle) 4 else 2, 0, 0, 0 }, .{ oval.center.x, oval.center.y, oval.radii.w, oval.radii.h } });
    } else {
        const head = out.shapes.items.len;
        try out.shapes.append(gpa, undefined);
        var walk = placed.lines(.closed, line_tolerance);
        while (walk.next()) |line| try out.shapes.append(gpa, .{ line[0].x, line[0].y, line[1].x, line[1].y });
        out.shapes.items[head] = .{ 3, @floatFromInt(out.shapes.items.len - head - 1), @floatFromInt(@backingInt(placed.rule())), 0 };
    }
    return @intCast(start);
}

/// How far the lines of a shape stray from a curve at most, in device
/// pixels.
const line_tolerance = 0.025;

/// Plans a group's backdrop filter: a copy of what is behind its border box
/// into the third layer, the filters at a home of their own, and the
/// picture's pass, cut to the box's rounded corners, into the target, the
/// texture of the group around it, or the group's own, by a run of item
/// `item`. `pictures` holds the places of the kept pictures past the target's
/// own.
fn planBackdrop(gpa: Allocator, out: *Plan, drawn: *const scene.Scene, group: *const scene.Group, placement: scene.Placement, size: [2]u32, shapes_base: u32, shelves: *Shelves, pictures: *Shelves, draw: *Draw, item: u32) Allocator.Error!void {
    draw.first_backdrop = @intCast(out.steps.items.len);
    draw.end_backdrop = draw.first_backdrop;
    const faded = 1 - backdropAlpha(group, placement);
    if (group.backdrop_filter.len == 0 or !(faded < 1)) return;
    const box: geometry.Rect = .{ .x = group.box.x + placement.offset.x, .y = group.box.y + placement.offset.y, .w = group.box.w, .h = group.box.h };
    const around: ?Draw = if (draw.parent != none) out.draws.items[draw.parent] else null;
    const within: filter_reach.Extent = if (around) |outer| outer.texture.held else .ofWindow(size);
    const held = filter_reach.Extent.of(box, drawn.scale).intersect(within);
    if (held.isEmpty()) return;
    const target = composited(held, around);
    const home = shelves.placeBackdrop(out.draws.items, draw.parent, target) orelse return;
    const into: ?Layer = if (around) |outer| outer.records else null;
    var outer_index = draw.parent;
    while (outer_index != none) {
        const outer = &out.draws.items[outer_index];
        outer.has_inner_backdrop = true;
        outer_index = outer.parent;
    }
    try out.steps.append(gpa, .{ .what = .copy_behind, .to = into, .rect = target });
    const first_filter: u32 = @intCast(out.steps.items.len);
    const first_shape = out.shapes.items.len;
    var result, const holds = try appendFilters(gpa, out, group.backdrop_filter, drawn.filters, drawn.scale, target, .third, home, shiftOf(around), true, shapes_base, shelves);
    draw.holds_backdrop = group.holdsBackdrop();
    const to: ?Layer = if (draw.holds_backdrop) draw.records else into;
    if (to) |layer| if (result == layer) {
        result = try appendCopy(gpa, out, drawn.scale, result, holds);
    };
    const end_shape = out.shapes.items.len;
    // A group with a backdrop and none around it has its home placed after
    // this, so the pass into its texture waits for `placeHeldBackdrop`.
    var pass: Pass = .{ .rect = undefined, .a = texels(holds, 0), .kind = .backdrop };
    pass.b[2] = unorm(faded);
    if (draw.holds_backdrop) {
        draw.end_backdrop = @intCast(out.steps.items.len);
        try appendPass(gpa, out, pass, .{ .what = .pass, .from = result, .to = to, .keeps = true, .rect = target });
        return appendRun(gpa, out, .{ .item = item, .first = draw.end_backdrop, .end = draw.end_backdrop + 1, .owner = @intCast(out.draws.items.len), .part = .backdrop });
    }
    pass.b[1] = try appendShape(gpa, out, if (group.backdrop_path) |path| path.* else null, group, placement, drawn.scale, shapes_base, shiftOf(around));
    if (group.clip_path) |clip| pass.b[0] = (try appendShape(gpa, out, clip, group, placement, drawn.scale, shapes_base, shiftOf(around))) +% 1;
    pass.rect = logical(target, drawn.scale);
    var step: Step = .{ .what = .pass, .from = result, .to = to, .keeps = true, .rect = target };
    if (around == null) if (keepBackdrop(out, drawn.scale, first_filter, out.shapes.items[first_shape..end_shape], target, home, pictures)) |backdrop| {
        pass.a = texels(backdrop.place, 0);
        step.from = .kept;
        draw.backdrop = backdrop;
        out.has_kept_backdrop = true;
    };
    try appendPass(gpa, out, pass, step);
    draw.end_backdrop = @intCast(out.steps.items.len);
}

/// Places the pass that draws the picture of `draw`'s backdrop filter into
/// its texture, at the home the texture now has.
fn placeHeldBackdrop(gpa: Allocator, out: *Plan, drawn: *const scene.Scene, group: *const scene.Group, placement: scene.Placement, size: [2]u32, shapes_base: u32, draw: *const Draw) Allocator.Error!void {
    if (!draw.holds_backdrop) return;
    const step = &out.steps.items[draw.end_backdrop];
    const pass = &out.passes.items[step.pass];
    pass.b[1] = try appendShape(gpa, out, if (group.backdrop_path) |path| path.* else null, group, placement, drawn.scale, shapes_base, shiftOf(draw.*));
    const box: geometry.Rect = .{ .x = group.box.x + placement.offset.x, .y = group.box.y + placement.offset.y, .w = group.box.w, .h = group.box.h };
    const within: filter_reach.Extent = if (draw.parent != none) out.draws.items[draw.parent].texture.held else .ofWindow(size);
    const filtered = filter_reach.Extent.of(box, drawn.scale).intersect(within);
    const shown = filtered.intersect(draw.texture.shown);
    // A box that the group shows nothing of draws nothing.
    if (shown.isEmpty()) {
        step.rect = .{};
        pass.rect = .{};
        return;
    }
    pass.a[0] += @intCast(shown.x - filtered.x);
    pass.a[1] += @intCast(shown.y - filtered.y);
    step.rect = shifted(shown, draw.*);
    pass.a[2] = @intCast(shown.w);
    pass.a[3] = @intCast(shown.h);
    pass.rect = logical(step.rect, drawn.scale);
}

/// Turns the backdrop filters that the steps from `first_filter` on draw
/// into those of a kept picture of `box`, whose last pass draws into the
/// backdrops' texture: at the window's pixels, or where `pictures` has room
/// when it shows over another kept picture. Returns the backdrop in mode
/// `whole`, or null and changes nothing unless the filters are blurs and
/// color functions alone and the texture has room.
fn keepBackdrop(out: *Plan, scale: f32, first_filter: u32, shapes: []const [4]f32, box: scene.PixelRect, home: scene.PixelRect, pictures: *Shelves) ?Backdrop {
    const filters = out.steps.items[first_filter..];
    if (filters.len == 0) return null;
    var reach: [2]u32 = .{ 0, 0 };
    var hasher: std.hash.Wyhash = .init(0);
    for (filters) |step| {
        if (step.what != .pass) return null;
        const pass = out.passes.items[step.pass];
        switch (pass.kind) {
            // `record.frag` reads three standard deviations each way,
            // rounded up, and a pass holds one in 64ths of a pixel.
            .blur_across => reach[0] += std.math.divCeil(u32, 3 * @as(u32, pass.b[0]), 64) catch unreachable,
            .blur_down => reach[1] += std.math.divCeil(u32, 3 * @as(u32, pass.b[0]), 64) catch unreachable,
            .color => {},
            else => return null,
        }
        hasher.update(std.mem.asBytes(&pass));
    }
    var place = box;
    for (out.draws.items) |draw| {
        if (draw.backdrop.mode == .none or !draw.backdrop.place.overlaps(box)) continue;
        const heights = @min(Backdrops.most_heights, pictures.largest / pictures.size[1]);
        const below, const has_room = pictures.place(box, heights);
        if (!has_room) return null;
        place = below;
        break;
    }
    hasher.update(std.mem.sliceAsBytes(shapes));
    hasher.update(std.mem.asBytes(&[_]scene.PixelRect{ box, place }));
    hasher.update(std.mem.asBytes(&scale));
    const last = &out.steps.items[out.steps.items.len - 1];
    last.to = .kept;
    last.rect = place;
    out.passes.items[last.pass].rect = logical(place, scale);
    return .{ .mode = .whole, .box = box, .place = place, .home = home, .reach = reach, .stamp = hasher.final() };
}

/// Plans the composite of a group that shows as a picture: the part of
/// its texture that `draw` holds, stretched over the part of `shown.to`
/// that shows it, faded, and added to what is behind it for
/// `Picture.Blend.add`, which reads a copy of that from the third layer as
/// a blend mode does.
fn appendPicture(gpa: Allocator, out: *Plan, shown: *const scene.Picture, scale: f32, size: [2]u32, draw: Draw, around: ?Draw, at: Layer, into: ?Layer) Allocator.Error!void {
    if (shown.from.w <= 0 or shown.from.h <= 0 or shown.to.w <= 0 or shown.to.h <= 0) return;
    // The texture holds the part of `from` inside the window, and that
    // part shows over the same share of `to`.
    const held = draw.texture.held.logical(scale);
    const sx = shown.to.w / shown.from.w;
    const sy = shown.to.h / shown.from.h;
    var to: geometry.Rect = .{
        .x = shown.to.x + (held.x - shown.from.x) * sx,
        .y = shown.to.y + (held.y - shown.from.y) * sy,
        .w = held.w * sx,
        .h = held.h * sy,
    };
    const within: filter_reach.Extent = if (around) |outer| outer.texture.held else .ofWindow(size);
    const inside = filter_reach.Extent.of(to, scale).intersect(within);
    if (inside.isEmpty()) return;
    const covered = composited(inside, around);
    const shift = shiftOf(around);
    to.x += shift[0] / scale;
    to.y += shift[1] / scale;
    if (shown.blend == .add) try out.steps.append(gpa, .{ .what = .copy_behind, .to = into, .rect = covered });
    var pass: Pass = .{ .rect = to, .a = texels(draw.home, 0), .kind = .picture };
    pass.b[0] = @backingInt(shown.blend);
    pass.b[1] = unorm(shown.opacity);
    try appendPass(gpa, out, pass, .{ .what = .pass, .from = at, .to = into, .keeps = true, .composites = true, .rect = covered });
}

/// Plans what follows the records of draw `index`, which drew at its home
/// in its layer of records: its filters, the pass that cuts it to its clip
/// path and multiplies it by its mask, which drew at its home in the third
/// layer, and its composite with its blend mode into the target or into the
/// texture of the group around it.
fn planSteps(gpa: Allocator, out: *Plan, drawn: *const scene.Scene, group: *const scene.Group, placement: scene.Placement, size: [2]u32, shapes_base: u32, shelves: *Shelves, index: u32) Allocator.Error!void {
    const scale = drawn.scale;
    var draw = out.draws.items[index];
    const home = draw.home;
    draw.first_step = @intCast(out.steps.items.len);
    var at, _ = try appendFilters(gpa, out, group.filter, drawn.filters, scale, home, draw.records, home, shiftOf(draw), false, shapes_base, shelves);
    if (group.clip_path != null or draw.has_mask) {
        var pass: Pass = .{ .rect = logical(home, scale), .a = texels(home, 0), .kind = .bake, .flags = @intFromBool(draw.has_mask) };
        pass.b[1] = if (group.clip_path) |clip| try appendShape(gpa, out, clip, group, placement, scale, shapes_base, shiftOf(draw)) else Pass.no_shape;
        const to = other(at);
        try appendPass(gpa, out, pass, .{ .what = .pass, .from = at, .to = to, .composites = true, .rect = home });
        at = to;
    }
    const around: ?Draw = if (draw.parent != none) out.draws.items[draw.parent] else null;
    if (around) |outer| if (at == outer.records and !draw.in_mask) {
        at = try appendCopy(gpa, out, scale, at, home);
    };
    draw.end_step = @intCast(out.steps.items.len);
    draw.layer = at;
    draw.first_composite = @intCast(out.steps.items.len);
    const into: ?Layer = if (draw.in_mask) .third else if (around) |outer| outer.records else null;
    const target = composited(draw.texture.shown, around);
    if (group.picture) |shown| {
        try appendPicture(gpa, out, shown, scale, size, draw, around, at, into);
        draw.end_composite = @intCast(out.steps.items.len);
        out.draws.items[index] = draw;
        return;
    }
    // A mask is one of its layers over the other, and a pass into the third
    // layer reads nothing of it, so a group there composites as `normal`.
    const blend: style.Blend = if (draw.in_mask) .normal else group.blend;
    if (blend != .normal) try out.steps.append(gpa, .{ .what = .copy_behind, .to = into, .rect = target });
    var pass: Pass = .{ .rect = logical(target, scale), .a = texels(shifted(draw.texture.shown, draw), 0), .kind = .composite };
    pass.b[0] = @backingInt(blend);
    pass.b[1] = unorm(1 - group.alpha);
    try appendPass(gpa, out, pass, .{ .what = .pass, .from = at, .to = into, .keeps = true, .composites = !draw.in_mask, .rect = target });
    draw.end_composite = @intCast(out.steps.items.len);
    out.draws.items[index] = draw;
}
