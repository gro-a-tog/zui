//! The scene: everything a renderer draws.
//!
//! The scene is kept between frames. Each view paints into a segment it owns,
//! in the segment's own coordinates, and a segment changes only when its view
//! repaints. A frame says where each visible segment goes with a `Placement`
//! and what to draw, in order, with a list of `DrawItem`. A renderer draws
//! every item's records as instanced rectangles, in order, and needs no other
//! input.
//!
//! This file is the contract between the core and a renderer. Records are
//! extern structs whose bytes go to the GPU unchanged.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const icon = @import("icon.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const text_element = @import("text/element.zig");
const Color = geometry.Color;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Size = geometry.Size;

/// The width and height of an atlas page, in texels.
pub const atlas_page_size = 2048;

/// The number of pages an atlas can hold. A renderer creates each atlas as
/// one array texture with this many layers.
pub const atlas_max_pages = 4;

/// The two atlases. Glyph bitmaps are coverage in `a8`. Color glyphs and
/// images are `rgba8` with straight alpha.
pub const AtlasFormat = enum(u8) { a8, rgba8 };

/// A rectangle of texels in one atlas page.
pub const AtlasRect = extern struct {
    x: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    h: u16 = 0,
};

/// One rectangle to draw. Records are drawn in order, later over earlier.
pub const Record = extern struct {
    /// Where to draw, in the segment's coordinates, in logical pixels. For
    /// a shadow, its rectangle before the blur, which draws past it.
    rect: Rect,
    /// For a quad, a gradient or a shadow, the corner radii as fixed-point
    /// lengths: top-left, top-right, bottom-right, bottom-left. For a glyph
    /// or an image, the source texels: x, y, width, height.
    a: [4]u16,
    /// For a quad or a gradient, the border widths as fixed-point lengths:
    /// top, right, bottom, left. For a shadow, its blur as a fixed-point
    /// length first, which is twice the standard deviation of the Gaussian,
    /// and then zeros.
    b: [4]u16 = @splat(0),
    /// For a quad, the background. For a gradient, the color where its line
    /// starts. For a shadow, its color. For a glyph, the color of the text.
    /// For an image, a tint that multiplies every texel.
    color: Color,
    /// For a quad or a gradient, the color of its border.
    border_color: Color = .transparent,
    kind: Kind,
    padding: u8 = 0,
    /// For a glyph or an image, the atlas page. For a gradient, where its
    /// line points, in steps of `angle_steps` to a turn clockwise from up.
    page: u16 = 0,
    /// For a gradient, the color where its line ends.
    end_color: Color = .transparent,

    pub const Kind = enum(u8) {
        /// A rectangle with a background, borders and rounded corners.
        quad,
        /// Coverage from the `a8` atlas, colored.
        glyph,
        /// Texels from the `rgba8` atlas, tinted.
        image,
        /// A rectangle with rounded corners, blurred by a Gaussian, in one
        /// color. It draws over its rectangle grown on every side by three
        /// standard deviations and half a device pixel. With no blur it
        /// draws as a quad with no border does.
        shadow,
        /// A quad whose background changes along a line from `color` to
        /// `end_color`. The line runs through the center of the rectangle,
        /// and its two ends are where lines across it through the corners
        /// farthest along it cross it. The colors mix with their alpha
        /// multiplied in.
        gradient,
    };

    /// The number of steps in one turn of a gradient's angle.
    pub const angle_steps = 65536;

    /// The number of fixed-point steps in one logical pixel.
    pub const fixed_steps = 64;

    /// A length as fixed point. Lengths past the largest that fits saturate.
    pub fn fixed(length: f32) u16 {
        const largest: f32 = std.math.maxInt(u16);
        return @round(std.math.clamp(length * fixed_steps, 0, largest));
    }

    pub const Quad = struct {
        rect: Rect,
        background: Color = .transparent,
        border_color: Color = .transparent,
        border_widths: geometry.Edges = .{},
        corner_radii: geometry.Corners = .{},
    };

    /// A rectangle with a background, borders and rounded corners.
    pub fn quad(options: Quad) Record {
        const radii = options.corner_radii;
        const widths = options.border_widths;
        return .{
            .rect = options.rect,
            .a = .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) },
            .b = .{ fixed(widths.top), fixed(widths.right), fixed(widths.bottom), fixed(widths.left) },
            .color = options.background,
            .border_color = options.border_color,
            .kind = .quad,
        };
    }

    pub const Shadow = struct {
        /// The shadow's rectangle before the blur.
        rect: Rect,
        corner_radii: geometry.Corners = .{},
        /// Twice the standard deviation of the Gaussian, in logical pixels,
        /// as `style.Shadow.blur` is.
        blur: f32 = 0,
        color: Color,
    };

    /// A rectangle with rounded corners, blurred.
    pub fn shadow(options: Shadow) Record {
        const radii = options.corner_radii;
        return .{
            .rect = options.rect,
            .a = .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) },
            .b = .{ fixed(options.blur), 0, 0, 0 },
            .color = options.color,
            .kind = .shadow,
        };
    }

    /// A quad whose background is `linear` in place of `options.background`.
    pub fn gradient(options: Quad, linear: style.Gradient) Record {
        var record: Record = .quad(options);
        record.kind = .gradient;
        record.color = linear.from;
        record.end_color = linear.to;
        record.page = angleOf(linear.angle);
        return record;
    }

    /// An angle in degrees as steps of `angle_steps` to a turn, the nearest
    /// one, from 0 up to a turn.
    pub fn angleOf(degrees: f32) u16 {
        const steps = @round(degrees * (@as(f32, angle_steps) / 360.0));
        return @trunc(@mod(steps, angle_steps));
    }

    /// The record with the alpha of each of its colors multiplied by
    /// `alpha`, which is from 0 to 1, to the nearest of 256 steps.
    pub fn faded(record: Record, alpha: f32) Record {
        var result = record;
        inline for (.{ "color", "border_color", "end_color" }) |name| {
            const color = &@field(result, name);
            color.a = @round(@as(f32, @floatFromInt(color.a)) * alpha);
        }
        return result;
    }

    /// One glyph bitmap from the `a8` atlas, drawn in `color`.
    pub fn glyph(rect: Rect, source: AtlasRect, page: u16, color: Color) Record {
        return .{ .rect = rect, .a = .{ source.x, source.y, source.w, source.h }, .color = color, .kind = .glyph, .page = page };
    }

    /// A bitmap from the `rgba8` atlas, multiplied by `tint`.
    pub fn image(rect: Rect, source: AtlasRect, page: u16, tint: Color) Record {
        return .{ .rect = rect, .a = .{ source.x, source.y, source.w, source.h }, .color = tint, .kind = .image, .page = page };
    }
};

comptime {
    std.debug.assert(@sizeOf(Record) == 48);
    std.debug.assert(@offsetOf(Record, "a") == 16);
    std.debug.assert(@offsetOf(Record, "color") == 32);
    std.debug.assert(@offsetOf(Record, "kind") == 40);
    std.debug.assert(@offsetOf(Record, "page") == 42);
    std.debug.assert(@offsetOf(Record, "end_color") == 44);
}

/// Where one segment is drawn in a frame.
pub const Placement = extern struct {
    /// Added to every record's rectangle, giving window coordinates.
    offset: Point = .{},
    /// Nothing is drawn outside this rectangle, in window coordinates.
    clip: Rect,
    /// Multiplies the alpha of every record.
    opacity: f32 = 1,
};

/// A run of one segment's records, drawn with one placement.
pub const DrawItem = struct {
    segment: u32,
    /// The first record of the run, and how many records it has.
    first: u32,
    len: u32,
    placement: u32,
};

/// Texels the core added to an atlas, for the renderer to copy into its
/// texture.
pub const AtlasUpload = struct {
    format: AtlasFormat,
    page: u16,
    rect: AtlasRect,
    /// Where the texels start in `Scene.upload_bytes`, row by row: one byte a
    /// texel for `a8`, four for `rgba8`.
    start: u32,
};

/// What one view painted, in its own coordinates.
///
/// What a scroll container or a box that clips holds is a run of the same
/// segment, which draws with a placement of its own. A scroll then moves
/// that one placement, and every record stays where its view painted it,
/// so that a look still finds its element's record in its view's segment.
pub const Segment = struct {
    /// Changes whenever `records` changes, so that a renderer can keep a
    /// copy on the GPU and upload again only when it differs.
    generation: u32 = 0,
    records: std.ArrayList(Record) = .empty,
    /// The segments of the views this one mounts, in paint order. A renderer
    /// does not read them: `compose` turns them into placements and items.
    children: std.ArrayList(Child) = .empty,
    /// The runs that clip, in paint order, an outer one before the runs
    /// inside it. A renderer does not read them either.
    clips: std.ArrayList(Clip) = .empty,
    /// A rectangle that holds everything the segment draws and every
    /// element of its view that input can reach, in the segment's
    /// coordinates.
    bounds: Rect = .{},

    /// A segment that draws inside another one.
    pub const Child = struct {
        segment: u32,
        /// How many of the parent's records draw before the child. The rest
        /// draw over it.
        before: u32,
        /// Where the child's origin is, in the parent's coordinates.
        origin: Point,
        /// Multiplies the alpha of everything the child draws: the opacity
        /// of the elements around its slot in the parent's view.
        opacity: f32 = 1,
    };

    /// A run of the segment's records, with the children painted among
    /// them, that draws moved by `origin` and cut by `rect`. Runs nest as
    /// elements do in a tape: `end_clip` is one past the last run inside
    /// this one, as `end` is one past the last descendant there.
    pub const Clip = struct {
        /// The run's records, from `first` up to `end`.
        first: u32,
        end: u32,
        /// The children painted in the run, from `first_child` up to
        /// `end_child`.
        first_child: u32,
        end_child: u32,
        end_clip: u32,
        /// Added to the place of the run's records and children: the scroll
        /// offset of its element, negated.
        origin: Point,
        /// Nothing in the run draws outside this, in the segment's
        /// coordinates as they are before `origin` moves anything.
        rect: Rect,
    };
};

pub const Scene = struct {
    /// The window's size in logical pixels.
    viewport: Size = .{},
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// What the window shows where nothing is drawn.
    background: Color = .transparent,
    segments: std.ArrayList(Segment) = .empty,
    /// What to draw this frame, in order, and where.
    placements: std.ArrayList(Placement) = .empty,
    items: std.ArrayList(DrawItem) = .empty,
    /// Texels the atlases gained since the last draw. The core empties both
    /// lists after the renderer's `draw` returns.
    uploads: std.ArrayList(AtlasUpload) = .empty,
    upload_bytes: std.ArrayList(u8) = .empty,

    pub const empty: Scene = .{};

    pub fn deinit(scene: *Scene, gpa: Allocator) void {
        for (scene.segments.items) |*segment| {
            segment.records.deinit(gpa);
            segment.children.deinit(gpa);
            segment.clips.deinit(gpa);
        }
        scene.segments.deinit(gpa);
        scene.placements.deinit(gpa);
        scene.items.deinit(gpa);
        scene.uploads.deinit(gpa);
        scene.upload_bytes.deinit(gpa);
        scene.* = undefined;
    }
};

/// Paints a laid-out tape into the segment of its view: one quad for each
/// element that has a background, a border or a look, in declaration order,
/// the glyphs of each text, and one child for each slot. An element with a
/// shadow paints it first, an element with a gradient paints a gradient for
/// its quad, and an element's opacity fades every record it and its
/// descendants paint and every child they hold. Every element
/// paints as it does at rest, and each target learns where its record is.
/// `segments` gives the segment of each view, by the index a slot holds.
/// `system` is a pointer to the `text.System` that laid the texts out, and
/// what it rasterizes on the way goes to `scene.uploads`. `frame` is the
/// number of the frame, which `text/element.zig` explains.
pub fn paint(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    // A tape with no decor walks as it did before decors existed: no group
    // of elements under an opacity to track, and no alpha to apply. Each
    // has a copy of the walk, as `std/crypto/tls/Client.zig` has one of its
    // decryption for each cipher.
    if (tape.decors.items.len == 0) return paintTape(false, scene, gpa, system, frame, tape, index, segments);
    return paintTape(true, scene, gpa, system, frame, tape, index, segments);
}

/// `paint` for a tape that has a decor when `decorated` is true, and has
/// none otherwise.
fn paintTape(
    comptime decorated: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    const segment = &scene.segments.items[index];
    const nodes = tape.nodes.slice();
    // Room for a quad for each element and a shadow for each decor. A text
    // takes more and gives the elements after it their room back.
    try segment.records.ensureTotalCapacity(gpa, nodes.len + tape.decors.items.len);
    try segment.clips.ensureTotalCapacity(gpa, tape.clips.items.len);
    segment.records.clearRetainingCapacity();
    segment.children.clearRetainingCapacity();
    segment.clips.clearRetainingCapacity();
    segment.generation +%= 1;

    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    const kinds = nodes.items(.kind);
    const looks = nodes.items(.paint);
    const rects = nodes.items(.rect);
    var runs: Runs = .{
        .targets = tape.targets.items,
        .decors = tape.decors.items,
        .clips = tape.clips.items,
        .ends = nodes.items(.end),
        .len = nodes.len,
    };
    while (runs.next(segment.records.items.len, decorated)) |run| {
        const first = segment.records.items.len;
        switch (run.kind) {
            // Each case is a loop of its own, so that the loop over elements
            // with no look does not ask about one.
            inline .elements, .look => |kind| for (kinds[run.start..run.end], looks[run.start..run.end], rects[run.start..run.end], run.start..) |element, *look, rect, n| {
                if (kind == .look or look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths))) {
                    segment.records.appendAssumeCapacity(.quad(.{
                        .rect = rect,
                        .background = look.background,
                        .border_color = look.border_color,
                        .border_widths = look.border_widths,
                        .corner_radii = look.radius,
                    }));
                    low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                    high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                }
                switch (element) {
                    .box => {},
                    .slot => try appendChild(gpa, &nodes, segment, segments, n, rect, if (decorated) runs.alpha else 1),
                    .text => {
                        const drawn = try paintText(scene, gpa, system, frame, tape, segment, n);
                        low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                        high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                    },
                    .icon => if (try paintIcon(scene, gpa, system, tape, segment, n)) |drawn| {
                        low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                        high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                    },
                }
            },
            .decor => if (decorated) {
                const drawn = try paintDecorated(scene, gpa, system, frame, tape, segment, segments, run, runs.alpha);
                if (drawn) |rect| {
                    low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                    high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                }
            } else unreachable,
            .open => {
                const rect = openClip(scene.scale, tape, segment, @intCast(run.start));
                low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
            },
            .close => {
                const clip = &segment.clips.items[run.start];
                clip.end = @intCast(segment.records.items.len);
                clip.end_child = @intCast(segment.children.items.len);
                clip.end_clip = @intCast(segment.clips.items.len);
            },
            .ungroup => {},
        }
        // A run paints inside one set of elements with an opacity, so every
        // record it painted takes the same alpha, once.
        if (decorated and runs.alpha != 1) {
            for (segment.records.items[first..]) |*record| record.* = record.faded(runs.alpha);
        }
    }
    // The hit test passes over a view whose bounds leave a point out.
    for (tape.targets.items) |target| {
        const rect = rects[target.node];
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    }
    const is_empty = segment.records.items.len == 0 and tape.targets.items.len == 0;
    segment.bounds = if (is_empty) .{} else .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

/// Adds the view that slot `n` of `nodes` mounts, whose rectangle is
/// `rect`, to a segment's children, faded by `alpha`, and makes room first.
inline fn appendChild(gpa: Allocator, nodes: *const std.MultiArrayList(Tape.Element).Slice, segment: *Segment, segments: []const u32, n: usize, rect: Rect, alpha: f32) Allocator.Error!void {
    if (segment.children.items.len == segment.children.capacity) try growChildren(gpa, segment);
    appendChildAssumeCapacity(nodes, segment, segments, n, rect, alpha);
}

noinline fn growChildren(gpa: Allocator, segment: *Segment) Allocator.Error!void {
    @branchHint(.cold);
    try segment.children.ensureUnusedCapacity(gpa, 1);
}

/// `appendChild` once there is room. Out of line, as `paintText` is, and it
/// calls nothing, so that it saves no register. The columns come by
/// pointer, so that each costs one load: inline, the slot's code made the
/// loop over elements spill, and with the columns found again from the
/// tape, or the growth in here, a slot cost about 50 instructions.
noinline fn appendChildAssumeCapacity(nodes: *const std.MultiArrayList(Tape.Element).Slice, segment: *Segment, segments: []const u32, n: usize, rect: Rect, alpha: f32) void {
    const padding = nodes.items(.layout)[n].padding;
    segment.children.appendAssumeCapacity(.{
        .segment = segments[nodes.items(.payload)[n]],
        .before = @intCast(segment.records.items.len),
        .origin = .{ .x = rect.x + padding.left, .y = rect.y + padding.top },
        .opacity = alpha,
    });
}

/// Paints the element of a run of kind `decor`: its shadow, its quad or
/// gradient, and what a slot or a text holds. Returns a rectangle that
/// holds what it drew, or null when it drew nothing. Out of line, as
/// `paintText` is, so that a tape with no decor does not pay for its code.
noinline fn paintDecorated(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    run: Runs.Run,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const n = run.start;
    const decor = tape.decors.items[run.decor];
    const rect = nodes.items(.rect)[n];
    var drawn = appendDecorated(&segment.records, rect, nodes.items(.paint)[n], decor.shadow, decor.gradient, run.has_look);
    switch (nodes.items(.kind)[n]) {
        .box => {},
        .slot => try appendChild(gpa, &nodes, segment, segments, n, rect, alpha),
        .text => {
            const text_rect = try paintText(scene, gpa, system, frame, tape, segment, n);
            drawn = if (drawn) |inside| hull(inside, text_rect) else text_rect;
        },
        .icon => if (try paintIcon(scene, gpa, system, tape, segment, n)) |icon_rect| {
            drawn = if (drawn) |inside| hull(inside, icon_rect) else icon_rect;
        },
    }
    return drawn;
}

/// Appends the records of an element with a decor to `out`, which has room
/// for two: a shadow, when `shadow` is not null, and then a quad, or a
/// gradient when `gradient` is not null, when it shows anything or when
/// `always` is true. An element with a look always has the second, so that
/// the look has a record to rewrite. Returns a rectangle that holds what
/// the records draw, or null when there are none.
pub fn appendDecorated(
    out: *std.ArrayList(Record),
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    always: bool,
) ?Rect {
    var drawn: ?Rect = null;
    if (shadow) |cast| {
        const spread = cast.spread;
        const radii = look.radius;
        const shape: Rect = .{
            .x = rect.x + cast.offset.x - spread,
            .y = rect.y + cast.offset.y - spread,
            .w = @max(rect.w + 2 * spread, 0),
            .h = @max(rect.h + 2 * spread, 0),
        };
        const blur = @max(cast.blur, 0);
        out.appendAssumeCapacity(.shadow(.{
            .rect = shape,
            .corner_radii = .{
                .top_left = grownRadius(radii.top_left, spread),
                .top_right = grownRadius(radii.top_right, spread),
                .bottom_right = grownRadius(radii.bottom_right, spread),
                .bottom_left = grownRadius(radii.bottom_left, spread),
            },
            .blur = blur,
            .color = cast.color,
        }));
        // Three standard deviations, as the renderers draw it.
        const reach = 1.5 * blur;
        drawn = .{ .x = shape.x - reach, .y = shape.y - reach, .w = shape.w + 2 * reach, .h = shape.h + 2 * reach };
    }
    const shows = gradient != null or look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths));
    if (always or shows) {
        const quad: Record.Quad = .{
            .rect = rect,
            .background = look.background,
            .border_color = look.border_color,
            .border_widths = look.border_widths,
            .corner_radii = look.radius,
        };
        out.appendAssumeCapacity(if (gradient) |linear| .gradient(quad, linear) else .quad(quad));
        drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    return drawn;
}

/// A rounded corner of a shadow grows with its spread, and a square one
/// stays square.
fn grownRadius(radius: f32, spread: f32) f32 {
    return if (radius > 0) @max(radius + spread, 0) else 0;
}

/// The smallest rectangle that holds both.
fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

/// Rewrites the records of an element with a look, which start at `first`
/// in `segment`, to what `look`, `shadow` and `gradient` paint, faded by
/// `alpha`, and returns whether that changed them. An element whose records
/// are not there, as after a paint that failed before it reached them, is
/// left as it is.
pub fn repaint(
    segment: *Segment,
    first: u32,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    var buffer: [2]Record = undefined;
    var next: std.ArrayList(Record) = .initBuffer(&buffer);
    _ = appendDecorated(&next, rect, look, shadow, gradient, true);
    if (first >= segment.records.items.len or segment.records.items.len - first < next.items.len) return false;
    const records = segment.records.items[first..][0..next.items.len];
    var is_changed = false;
    for (records, next.items) |*record, painted| {
        const faded = painted.faded(alpha);
        if (std.meta.eql(record.*, faded)) continue;
        record.* = faded;
        is_changed = true;
    }
    if (is_changed) segment.generation +%= 1;
    return is_changed;
}

/// Appends the glyphs of text element `n` of `tape` to a segment, leaves
/// room for a quad for each element after it, and returns a rectangle that
/// holds the element and its text. The text learns where its glyphs are,
/// which a look that colors it rewrites.
///
/// Never inline, and it reads the element itself: with the code of a text
/// in the loop of `paint`, or the loop handing it the element's columns, a
/// tape with no text paid for it. The loop then ran up to 29% more
/// instructions on the benchmark's `small rebuild`, counted with
/// `perf stat`.
noinline fn paintText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    n: usize,
) @TypeOf(system.*).Error!Rect {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const index = nodes.items(.payload)[n];
    const first = segment.records.items.len;
    const size = try text_element.paint(system, gpa, tape, index, rect, frame, scene, &segment.records);
    const run = &tape.texts.items[index];
    run.first_record = @intCast(first);
    run.end_record = @intCast(segment.records.items.len);
    try segment.records.ensureUnusedCapacity(gpa, nodes.len - n + tape.decors.items.len);
    return .{ .x = rect.x, .y = rect.y, .w = @max(rect.w, size.w), .h = @max(rect.h, size.h) };
}

/// Appends the glyph record of icon element `n` of `tape` to a segment, and
/// returns its rectangle, or null when it draws nothing. The icon learns
/// where its record is. An icon at a size the atlas lacks is rasterized by
/// the text stack of `system`, and its texels go to `scene.uploads`. A stack that declares no
/// `rasterizeIcon`, which `text.check` does not ask for, draws no icon.
/// Never inline, as `paintText` is not, so that a tape with no icon does
/// not pay for its code.
noinline fn paintIcon(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    tape: *Tape,
    segment: *Segment,
    n: usize,
) Allocator.Error!?Rect {
    const nodes = tape.nodes.slice();
    const entry = &tape.icons.items[nodes.items(.payload)[n]];
    entry.record = Tape.Target.no_record;
    if (comptime !@hasDecl(@TypeOf(system.stack), "rasterizeIcon")) return null;
    const rasterizer: IconRasterizer(@TypeOf(system.stack)) = .{ .stack = &system.stack };
    const record = try icon.record(&system.atlas, gpa, rasterizer, entry.drawn, nodes.items(.rect)[n], entry.color, scene) orelse return null;
    entry.record = @intCast(segment.records.items.len);
    try segment.records.append(gpa, record);
    return record.rect;
}

const log = std.log.scoped(.icon);

/// Hands an icon to a text stack to rasterize, as `icon.record` asks of a
/// backend. An icon that the stack fails to draw, for any reason but
/// memory, draws nothing: its raster in the atlas is empty, so the failure
/// is logged once for each size. A broken document then costs its own
/// pixels and not every frame, and a `text.System.Error` names the errors
/// of glyphs and not of icons.
fn IconRasterizer(comptime Stack: type) type {
    return struct {
        stack: *Stack,

        pub fn rasterizeIcon(rasterizer: @This(), gpa: Allocator, drawn: icon.Icon, width: u16, height: u16, out: *std.ArrayList(u8)) Allocator.Error!void {
            const start = out.items.len;
            rasterizer.stack.rasterizeIcon(gpa, drawn, width, height, out) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                log.warn("an icon {d} by {d} pixels drew nothing: {t}", .{ width, height, err });
                out.shrinkRetainingCapacity(start);
                try out.appendNTimes(gpa, 0, @as(usize, width) * height);
            };
        }
    };
}

/// Opens the run of clip `index` of `tape` in `segment`, right after paint
/// wrote the clip's element. Measures the element's content, keeps its
/// offset within it, and returns the rectangle the run is cut by.
fn openClip(scale: f32, tape: *Tape, segment: *Segment, index: u32) Rect {
    const nodes = tape.nodes.slice();
    const clip = &tape.clips.items[index];
    const n = clip.node;
    const rect = nodes.items(.rect)[n];
    const widths = nodes.items(.paint)[n].border_widths;
    clip.rect = .{
        .x = rect.x + widths.left,
        .y = rect.y + widths.top,
        .w = @max(rect.w - widths.left - widths.right, 0),
        .h = @max(rect.h - widths.top - widths.bottom, 0),
    };
    if (clip.scroll != .none) {
        const ends = nodes.items(.end);
        const rects = nodes.items(.rect);
        const padding = nodes.items(.layout)[n].padding;
        var right = clip.rect.x + clip.rect.w;
        var bottom = clip.rect.y + clip.rect.h;
        var child = n + 1;
        while (child < ends[n]) : (child = ends[child]) {
            right = @max(right, rects[child].x + rects[child].w + padding.right);
            bottom = @max(bottom, rects[child].y + rects[child].h + padding.bottom);
        }
        // A virtual list holds every row, declared or not.
        if (clip.list) |list| {
            const rows = @as(f32, @floatFromInt(list.count)) * list.row_height;
            bottom = @max(bottom, rect.y + padding.top + rows + padding.bottom);
        }
        clip.content = .{ .w = right - clip.rect.x, .h = bottom - clip.rect.y };
    }
    clip.offset = clip.clamp(clip.offset);
    const placed = clip.placed(scale);
    // A slot's view is the child that paint added for the slot just now.
    const is_slot = nodes.items(.kind)[n] == .slot;
    segment.clips.appendAssumeCapacity(.{
        .first = @intCast(segment.records.items.len),
        .end = 0,
        .first_child = @intCast(segment.children.items.len - @intFromBool(is_slot)),
        .end_child = 0,
        .end_clip = 0,
        .origin = .{ .x = -placed.x, .y = -placed.y },
        .rect = clip.rect,
    });
    return clip.rect;
}

fn hasBorder(widths: geometry.Edges) bool {
    return widths.top > 0 or widths.right > 0 or widths.bottom > 0 or widths.left > 0;
}

/// The elements of a tape as paint walks them: the elements between two
/// targets or decors in one run, and an element with a look or a decor in a
/// run of its own. An element with neither then costs nothing for the
/// targets and decors of others. Where the descendants of an element that
/// clips start and end, a run opens or closes the clip instead, and where
/// the descendants of an element with an opacity under one end, a run says
/// so. An iterator with a `next`, as `std.mem.TokenIterator` is.
const Runs = struct {
    /// The targets no run has reached, in the order of their elements.
    targets: []Tape.Target,
    decors: []Tape.Decor,
    clips: []const Tape.Clip,
    ends: []const u32,
    /// How many elements the tape has.
    len: usize,
    /// The first element no run has covered.
    start: usize = 0,
    /// The next clip to open.
    next_clip: u32 = 0,
    /// The innermost open clip, or `Tape.Clip.none`.
    innermost: u32 = Tape.Clip.none,
    /// The next decor to reach.
    next_decor: u32 = 0,
    /// The innermost element whose opacity is under one, whose run has been
    /// reached and the run of whose last descendant has not, as an index
    /// into `decors`, or `Tape.Decor.none`.
    group: u32 = Tape.Decor.none,
    /// What multiplies the alpha of what the next run paints: the opacity
    /// of `group` and of every such element around it.
    alpha: f32 = 1,

    const Run = struct {
        kind: Kind,
        /// For elements, the first of them and one past the last. For a
        /// clip, `start` is its index.
        start: usize,
        end: usize,
        /// For a decor, its index in `decors`.
        decor: u32 = 0,
        /// For a decor, whether its element has a look too.
        has_look: bool = false,
    };

    const Kind = enum {
        elements,
        /// One element that has a look. It paints a record even when it
        /// shows nothing, because the look rewrites that record.
        look,
        /// One element that has a decor, and perhaps a look.
        decor,
        /// The descendants of a clip's element start here.
        open,
        /// The descendants of the innermost open clip's element end here.
        close,
        /// The descendants of the element of `group` end here, and `alpha`
        /// is back to what it was before them.
        ungroup,
    };

    /// Returns the next run. `record` is where the first record that the
    /// run paints will be, which an element with a look is told. With
    /// `decorated` false, the tape has no decor, and the walk passes over
    /// groups and decors: every alpha is 1, as declaring the targets left
    /// them, since nothing but a decor changes one.
    fn next(runs: *Runs, record: usize, comptime decorated: bool) ?Run {
        const start = runs.start;
        // Where the innermost clip closes, or where the next one opens if
        // its element comes first, or where the innermost group ends if
        // that comes first.
        var stop = if (runs.innermost == Tape.Clip.none) runs.len else runs.ends[runs.clips[runs.innermost].node];
        var opens = false;
        if (runs.next_clip < runs.clips.len and runs.clips[runs.next_clip].node < stop) {
            stop = runs.clips[runs.next_clip].node + 1;
            opens = true;
        }
        if (decorated and runs.group != Tape.Decor.none and runs.ends[runs.decors[runs.group].node] < stop) {
            stop = runs.ends[runs.decors[runs.group].node];
            opens = false;
        }
        if (start == stop) {
            if (opens) {
                const clip = runs.next_clip;
                runs.next_clip += 1;
                runs.innermost = clip;
                return .{ .kind = .open, .start = clip, .end = clip };
            }
            // A group and a clip that end together paint nothing between
            // them, so either may end first.
            if (decorated and runs.group != Tape.Decor.none and runs.ends[runs.decors[runs.group].node] == start) {
                const group = runs.group;
                runs.group = runs.decors[group].parent;
                runs.alpha = if (runs.group == Tape.Decor.none) 1 else runs.decors[runs.group].alpha;
                return .{ .kind = .ungroup, .start = group, .end = group };
            }
            if (runs.innermost == Tape.Clip.none) return null;
            const clip = runs.innermost;
            runs.innermost = runs.clips[clip].parent;
            return .{ .kind = .close, .start = clip, .end = clip };
        }
        if (!decorated) {
            while (runs.targets.len != 0) {
                const target = &runs.targets[0];
                if (target.node > start) {
                    runs.start = @min(target.node, stop);
                    return .{ .kind = .elements, .start = start, .end = runs.start };
                }
                runs.targets = runs.targets[1..];
                if (!target.flags.hasAny(.looks)) continue;
                target.record = @intCast(record);
                runs.start = start + 1;
                return .{ .kind = .look, .start = start, .end = start + 1 };
            }
            runs.start = stop;
            return .{ .kind = .elements, .start = start, .end = stop };
        }
        while (true) {
            const target_node: usize = if (runs.targets.len != 0) runs.targets[0].node else runs.len;
            const decor_node: usize = if (runs.next_decor < runs.decors.len) runs.decors[runs.next_decor].node else runs.len;
            const node = @min(target_node, decor_node);
            if (node > start) {
                runs.start = @min(node, stop);
                return .{ .kind = .elements, .start = start, .end = runs.start };
            }
            var looked: ?*Tape.Target = null;
            if (target_node == start) {
                const target = &runs.targets[0];
                runs.targets = runs.targets[1..];
                if (target.flags.hasAny(.looks)) looked = target;
            }
            var run: Run = .{ .kind = .look, .start = start, .end = start + 1 };
            if (decor_node == start) {
                const index = runs.next_decor;
                runs.next_decor += 1;
                const decor = &runs.decors[index];
                // The element's own records take its opacity.
                if (decor.opacity != 1) {
                    decor.parent = runs.group;
                    runs.group = index;
                    runs.alpha *= std.math.clamp(decor.opacity, 0, 1);
                    decor.alpha = runs.alpha;
                }
                run = .{ .kind = .decor, .start = start, .end = start + 1, .decor = index, .has_look = looked != null };
            } else if (looked == null) continue;
            if (looked) |target| {
                target.record = @intCast(record);
                target.alpha = runs.alpha;
            }
            runs.start = start + 1;
            return run;
        }
    }
};

/// Fills `placements` and `items` for the segments that show in the
/// viewport, walking down from the segment `root`. A segment gets one
/// placement, and each run that clips one more, and one item for each run
/// of records between two children or clips, so the cost follows the
/// segments and their clips and not the records in them.
pub fn compose(scene: *Scene, gpa: Allocator, root: u32) Allocator.Error!void {
    scene.placements.clearRetainingCapacity();
    scene.items.clearRetainingCapacity();
    // A segment or a clip is reached once and has one placement. Its items
    // are one more than the children and clips directly inside it, and
    // every segment but the root is one child and every clip is inside one
    // segment or clip, so twice the sum bounds the items.
    var count = scene.segments.items.len;
    for (scene.segments.items) |*segment| count += segment.clips.items.len;
    try scene.placements.ensureTotalCapacity(gpa, count);
    try scene.items.ensureTotalCapacity(gpa, 2 * count);
    composeSegment(scene, root, .{}, .{ .w = scene.viewport.w, .h = scene.viewport.h }, 1);
}

/// What one placement of a segment draws: a range of its records, and the
/// children and clips painted among them.
const Span = struct {
    first: u32,
    end: u32,
    first_child: u32,
    end_child: u32,
    first_clip: u32,
    end_clip: u32,
};

/// `opacity` multiplies the alpha of everything the segment draws, and is
/// what the opacity of the elements around it in the views above comes to.
fn composeSegment(scene: *Scene, index: u32, offset: Point, clip: Rect, opacity: f32) void {
    const segment = &scene.segments.items[index];
    const len: u32 = @intCast(segment.records.items.len);
    const bounds = segment.bounds;
    const is_visible = len > 0 and clip.w > 0 and clip.h > 0 and
        offset.x + bounds.x < clip.x + clip.w and offset.x + bounds.x + bounds.w > clip.x and
        offset.y + bounds.y < clip.y + clip.h and offset.y + bounds.y + bounds.h > clip.y;
    if (segment.clips.items.len != 0) return composeSpan(scene, index, .{
        .first = 0,
        .end = len,
        .first_child = 0,
        .end_child = @intCast(segment.children.items.len),
        .first_clip = 0,
        .end_clip = @intCast(segment.clips.items.len),
    }, offset, clip, opacity, is_visible);

    // Most segments clip nothing, and the frame that changes one cell of
    // the benchmark's large grid spends a tenth of its time here.
    const placement: u32 = @intCast(scene.placements.items.len);
    if (is_visible) scene.placements.appendAssumeCapacity(.{ .offset = offset, .clip = clip, .opacity = opacity });
    var first: u32 = 0;
    for (segment.children.items) |child| {
        if (is_visible and child.before > first) {
            scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = child.before - first, .placement = placement });
            first = child.before;
        }
        composeSegment(scene, child.segment, .{ .x = offset.x + child.origin.x, .y = offset.y + child.origin.y }, clip, opacity * child.opacity);
    }
    if (is_visible and len > first) {
        scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = len - first, .placement = placement });
    }
}

fn composeSpan(scene: *Scene, index: u32, span: Span, offset: Point, clip: Rect, opacity: f32, is_visible: bool) void {
    const segment = &scene.segments.items[index];
    const placement: u32 = @intCast(scene.placements.items.len);
    if (is_visible) scene.placements.appendAssumeCapacity(.{ .offset = offset, .clip = clip, .opacity = opacity });

    var first = span.first;
    var child = span.first_child;
    var next_clip = span.first_clip;
    while (true) {
        const children_end = if (next_clip < span.end_clip) segment.clips.items[next_clip].first_child else span.end_child;
        while (child < children_end) : (child += 1) {
            const inner = segment.children.items[child];
            if (is_visible and inner.before > first) {
                scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = inner.before - first, .placement = placement });
                first = inner.before;
            }
            composeSegment(scene, inner.segment, .{ .x = offset.x + inner.origin.x, .y = offset.y + inner.origin.y }, clip, opacity * inner.opacity);
        }
        if (next_clip == span.end_clip) break;
        const run = segment.clips.items[next_clip];
        if (is_visible and run.first > first) {
            scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = run.first - first, .placement = placement });
        }
        const cut = intersect(clip, .{ .x = offset.x + run.rect.x, .y = offset.y + run.rect.y, .w = run.rect.w, .h = run.rect.h });
        composeSpan(scene, index, .{
            .first = run.first,
            .end = run.end,
            .first_child = run.first_child,
            .end_child = run.end_child,
            .first_clip = next_clip + 1,
            .end_clip = run.end_clip,
        }, .{ .x = offset.x + run.origin.x, .y = offset.y + run.origin.y }, cut, opacity, run.end > run.first and cut.w > 0 and cut.h > 0);
        first = run.end;
        child = run.end_child;
        next_clip = run.end_clip;
    }
    if (is_visible and span.end > first) {
        scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = span.end - first, .placement = placement });
    }
}

/// The part of `a` that is inside `b`, which is empty where they do not
/// meet.
pub fn intersect(a: Rect, b: Rect) Rect {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(@min(a.x + a.w, b.x + b.w) - x, 0), .h = @max(@min(a.y + a.h, b.y + b.h) - y, 0) };
}

/// Moves the run of clip `index` of a segment to show `placed`, the scroll
/// offset on device pixels. The records stay as they are, so a renderer
/// uploads nothing, and the next `compose` places the run anew.
pub fn moveClip(segment: *Segment, index: u32, placed: Point) void {
    // A paint that failed may have left the run out.
    if (index >= segment.clips.items.len) return;
    segment.clips.items[index].origin = .{ .x = -placed.x, .y = -placed.y };
}

test "a quad keeps radii and border widths to a sixty-fourth of a pixel" {
    const record: Record = .quad(.{
        .rect = .{ .w = 10, .h = 10 },
        .corner_radii = .all(4.5),
        .border_widths = .{ .top = 1, .left = 0.25 },
    });
    try std.testing.expectEqual(.quad, record.kind);
    try std.testing.expectEqual([4]u16{ 288, 288, 288, 288 }, record.a);
    try std.testing.expectEqual([4]u16{ 64, 0, 0, 16 }, record.b);
}

test "a length too large for fixed point saturates" {
    try std.testing.expectEqual(std.math.maxInt(u16), Record.fixed(5000));
    try std.testing.expectEqual(0, Record.fixed(-3));
}

test "a glyph carries its source texels and page" {
    const record: Record = .glyph(.{ .x = 3, .y = 4, .w = 7, .h = 9 }, .{ .x = 100, .y = 200, .w = 7, .h = 9 }, 2, .rgb(0xffffff));
    try std.testing.expectEqual(.glyph, record.kind);
    try std.testing.expectEqual([4]u16{ 100, 200, 7, 9 }, record.a);
    try std.testing.expectEqual(2, record.page);
}

test "a gradient's angle turns into steps of a turn, from 0 up to a turn" {
    try std.testing.expectEqual(0, Record.angleOf(0));
    try std.testing.expectEqual(16384, Record.angleOf(90));
    try std.testing.expectEqual(49152, Record.angleOf(-90));
    try std.testing.expectEqual(0, Record.angleOf(360));
    try std.testing.expectEqual(16384, Record.angleOf(450));
}

test "fading a record scales the alpha of each of its colors and nothing else" {
    const record: Record = .gradient(.{ .rect = .{ .w = 4, .h = 4 }, .border_color = .rgba(0x11223380), .border_widths = .all(1) }, .{ .from = .rgb(0x445566), .to = .rgba(0x77889940) });
    const faded = record.faded(0.5);
    try std.testing.expectEqual(Color.rgba(0x44556680), faded.color);
    try std.testing.expectEqual(Color.rgba(0x11223340), faded.border_color);
    try std.testing.expectEqual(Color.rgba(0x77889920), faded.end_color);
    try std.testing.expectEqual(record.rect, faded.rect);
    try std.testing.expectEqual(record.page, faded.page);
    try std.testing.expectEqual(record, record.faded(1));
}

const testing = std.testing;
const TestWindow = @import("testing.zig").Window;
const Ui = @import("Ui.zig");

const shade: Color = .rgba(0x00000080);
const dark: Color = .rgba(0x000000ff);
const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);
const gray: Color = .rgb(0x808080);

/// A card with a shadow and a gradient, whose hover look darkens the shadow
/// and turns the gradient green.
const Card = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.close(ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 30 },
            .radius = .{ .top_left = 4, .bottom_right = 6 },
            .shadow = .{ .offset = .{ .y = 2 }, .blur = 6, .spread = 1, .color = shade },
            .gradient = .{ .angle = 90, .from = red, .to = blue },
            .hover = .{ .shadow_color = dark, .gradient = .{ .angle = 90, .from = green, .to = blue } },
        }));
    }
};

test "an element paints its shadow under it and its gradient in place of its background" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Card, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqualSlices(Record, &.{
        // Moved down by two, grown by one on each side, with each rounded
        // corner grown by one too.
        .shadow(.{ .rect = .{ .x = 9, .y = 11, .w = 42, .h = 32 }, .corner_radii = .{ .top_left = 5, .bottom_right = 7 }, .blur = 6, .color = shade }),
        .gradient(.{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 30 }, .corner_radii = .{ .top_left = 4, .bottom_right = 6 } }, .{ .angle = 90, .from = red, .to = blue }),
    }, records);
    // The blur reaches three standard deviations past the shadow, and the
    // segment holds it, so that compose does not leave it out.
    const bounds = window.core.scene.segments.items[0].bounds;
    try testing.expectEqual(Rect{ .x = 0, .y = 2, .w = 60, .h = 50 }, bounds);
}

test "a hover look changes a shadow's color and a gradient's colors, and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Card, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(rest);

    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(1, window.core.stats.records_patched);
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(2, hovered.len);
    try testing.expectEqual(dark, hovered[0].color);
    try testing.expectEqual(rest[0].rect, hovered[0].rect);
    try testing.expectEqual(rest[0].b, hovered[0].b);
    try testing.expectEqual(green, hovered[1].color);
    try testing.expectEqual(blue, hovered[1].end_color);
    try testing.expectEqual(rest[1].page, hovered[1].page);

    // The pointer leaves, and the card paints as it did at rest.
    try window.dispatch(.{ .pointer_move = .{ .x = 90, .y = 55 } });
    try window.frame();
    try testing.expectEqual(1, runs);
    const left = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(left);
    try testing.expectEqualSlices(Record, rest, left);
}

/// A gray box that `Panel` mounts.
const Tile = struct {
    pub const Props = struct {};

    pub fn render(_: *Tile, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = gray }));
    }
};

/// A panel at half opacity that holds a red box, a panel at half opacity
/// again with a blue box and a hover look, and a mounted tile, with a green
/// box after it.
const Panel = struct {
    pub const Props = struct {};

    pub fn render(_: *Panel, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 5 });
        defer ui.close(page);
        {
            const panel = ui.open(.{ .opacity = 0.5, .background = gray, .padding = .all(5), .gap = 5 });
            defer ui.close(panel);
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = red }));
            {
                const inner = ui.open(.{ .opacity = 0.5 });
                defer ui.close(inner);
                ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = blue, .hover = .{ .background = red } }));
            }
            _ = ui.mount(Tile, .{}, .{});
        }
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = green }));
    }
};

test "an element's opacity fades what it and its children paint, and the views they mount" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(5, records.len);
    // Half of 255 is 127.5, and a quarter 63.75.
    try testing.expectEqual(Color.rgba(0x80808080), records[0].color);
    try testing.expectEqual(Color.rgba(0xff000080), records[1].color);
    try testing.expectEqual(Color.rgba(0x0000ff40), records[2].color);
    // The tile's own record stays as it painted it, and its placement fades
    // it.
    try testing.expectEqual(gray, records[3].color);
    try testing.expectEqual(green, records[4].color);

    const drawn = &window.core.scene;
    var tile_opacity: ?f32 = null;
    for (drawn.items.items) |item| {
        const opacity = drawn.placements.items[item.placement].opacity;
        if (item.segment == 0) {
            try testing.expectEqual(1, opacity);
        } else {
            tile_opacity = opacity;
        }
    }
    try testing.expectEqual(0.5, tile_opacity);

    // A look inside the faded panels keeps their fade.
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 25 } });
    try window.frame();
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(Color.rgba(0xff000040), hovered[2].color);
}

test "a warm frame with shadows, gradients and opacity allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Panel, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
