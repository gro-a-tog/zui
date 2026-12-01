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
    /// Where to draw, in the segment's coordinates, in logical pixels.
    rect: Rect,
    /// For a quad, the corner radii as fixed-point lengths: top-left,
    /// top-right, bottom-right, bottom-left. For a glyph or an image, the
    /// source texels: x, y, width, height.
    a: [4]u16,
    /// For a quad, the border widths as fixed-point lengths: top, right,
    /// bottom, left.
    b: [4]u16 = @splat(0),
    /// For a quad, the background. For a glyph, the color of the text. For
    /// an image, a tint that multiplies every texel.
    color: Color,
    /// For a quad, the color of its border.
    border_color: Color = .transparent,
    kind: Kind,
    padding: u8 = 0,
    /// For a glyph or an image, the atlas page.
    page: u16 = 0,
    reserved: u32 = 0,

    pub const Kind = enum(u8) {
        /// A rectangle with a background, borders and rounded corners.
        quad,
        /// Coverage from the `a8` atlas, colored.
        glyph,
        /// Texels from the `rgba8` atlas, tinted.
        image,
    };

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
/// the glyphs of each text, and one child for each slot. Every element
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
    const segment = &scene.segments.items[index];
    const nodes = tape.nodes.slice();
    // Room for a quad for each element. A text takes more and gives the
    // elements after it their room back.
    try segment.records.ensureTotalCapacity(gpa, nodes.len);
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
    var runs: Runs = .{ .targets = tape.targets.items, .clips = tape.clips.items, .ends = nodes.items(.end), .len = nodes.len };
    while (runs.next(segment.records.items.len)) |run| switch (run.kind) {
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
                .slot => {
                    const padding = nodes.items(.layout)[n].padding;
                    try segment.children.append(gpa, .{
                        .segment = segments[nodes.items(.payload)[n]],
                        .before = @intCast(segment.records.items.len),
                        .origin = .{ .x = rect.x + padding.left, .y = rect.y + padding.top },
                    });
                },
                .text => {
                    const drawn = try paintText(scene, gpa, system, frame, tape, segment, n);
                    low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                    high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                },
            }
        },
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
    };
    // The hit test passes over a view whose bounds leave a point out.
    for (tape.targets.items) |target| {
        const rect = rects[target.node];
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    }
    const is_empty = segment.records.items.len == 0 and tape.targets.items.len == 0;
    segment.bounds = if (is_empty) .{} else .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

/// Appends the glyphs of text element `n` of `tape` to a segment, leaves
/// room for a quad for each element after it, and returns a rectangle that
/// holds the element and its text.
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
    const size = try text_element.paint(system, gpa, tape, nodes.items(.payload)[n], rect, frame, scene, &segment.records);
    try segment.records.ensureUnusedCapacity(gpa, nodes.len - n);
    return .{ .x = rect.x, .y = rect.y, .w = @max(rect.w, size.w), .h = @max(rect.h, size.h) };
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
            // The layout's padding holds the border, which is outside the
            // clip.
            right = @max(right, rects[child].x + rects[child].w + padding.right - widths.right);
            bottom = @max(bottom, rects[child].y + rects[child].h + padding.bottom - widths.bottom);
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
/// targets in one run, and an element with a look in a run of its own. An
/// element with no target then costs nothing for the targets of others.
/// Where the descendants of an element that clips start and end, a run
/// opens or closes the clip instead. An iterator with a `next`, as
/// `std.mem.TokenIterator` is.
const Runs = struct {
    /// The targets no run has reached, in the order of their elements.
    targets: []Tape.Target,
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

    const Run = struct {
        kind: Kind,
        /// For elements, the first of them and one past the last. For a
        /// clip, `start` is its index.
        start: usize,
        end: usize,
    };

    const Kind = enum {
        elements,
        /// One element that has a look. It paints a record even when it
        /// shows nothing, because the look rewrites that record.
        look,
        /// The descendants of a clip's element start here.
        open,
        /// The descendants of the innermost open clip's element end here.
        close,
    };

    /// Returns the next run. `record` is where the first record that the
    /// run paints will be, which an element with a look is told.
    fn next(runs: *Runs, record: usize) ?Run {
        const start = runs.start;
        // Where the innermost clip closes, or where the next one opens if
        // its element comes first.
        var stop = if (runs.innermost == Tape.Clip.none) runs.len else runs.ends[runs.clips[runs.innermost].node];
        var opens = false;
        if (runs.next_clip < runs.clips.len and runs.clips[runs.next_clip].node < stop) {
            stop = runs.clips[runs.next_clip].node + 1;
            opens = true;
        }
        if (start == stop) {
            if (opens) {
                const clip = runs.next_clip;
                runs.next_clip += 1;
                runs.innermost = clip;
                return .{ .kind = .open, .start = clip, .end = clip };
            }
            if (runs.innermost == Tape.Clip.none) return null;
            const clip = runs.innermost;
            runs.innermost = runs.clips[clip].parent;
            return .{ .kind = .close, .start = clip, .end = clip };
        }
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
};

/// The record of an element whose rectangle is `rect` and that paints as
/// `look` says, which is the record `paint` writes for it.
pub fn quadOf(rect: Rect, look: Tape.Paint) Record {
    return .quad(.{
        .rect = rect,
        .background = look.background,
        .border_color = look.border_color,
        .border_widths = look.border_widths,
        .corner_radii = look.radius,
    });
}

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
    composeSegment(scene, root, .{}, .{ .w = scene.viewport.w, .h = scene.viewport.h });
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

fn composeSegment(scene: *Scene, index: u32, offset: Point, clip: Rect) void {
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
    }, offset, clip, is_visible);

    // Most segments clip nothing, and the frame that changes one cell of
    // the benchmark's large grid spends a tenth of its time here.
    const placement: u32 = @intCast(scene.placements.items.len);
    if (is_visible) scene.placements.appendAssumeCapacity(.{ .offset = offset, .clip = clip });
    var first: u32 = 0;
    for (segment.children.items) |child| {
        if (is_visible and child.before > first) {
            scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = child.before - first, .placement = placement });
            first = child.before;
        }
        composeSegment(scene, child.segment, .{ .x = offset.x + child.origin.x, .y = offset.y + child.origin.y }, clip);
    }
    if (is_visible and len > first) {
        scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = len - first, .placement = placement });
    }
}

fn composeSpan(scene: *Scene, index: u32, span: Span, offset: Point, clip: Rect, is_visible: bool) void {
    const segment = &scene.segments.items[index];
    const placement: u32 = @intCast(scene.placements.items.len);
    if (is_visible) scene.placements.appendAssumeCapacity(.{ .offset = offset, .clip = clip });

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
            composeSegment(scene, inner.segment, .{ .x = offset.x + inner.origin.x, .y = offset.y + inner.origin.y }, clip);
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
        }, .{ .x = offset.x + run.origin.x, .y = offset.y + run.origin.y }, cut, run.end > run.first and cut.w > 0 and cut.h > 0);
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
