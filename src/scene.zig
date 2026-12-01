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
pub const Segment = struct {
    /// Changes whenever `records` changes, so that a renderer can keep a
    /// copy on the GPU and upload again only when it differs.
    generation: u32 = 0,
    records: std.ArrayList(Record) = .empty,
    /// The segments of the views this one mounts, in paint order. A renderer
    /// does not read them: `compose` turns them into placements and items.
    children: std.ArrayList(Child) = .empty,
    /// A rectangle that holds every record, in the segment's coordinates.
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
    segment.records.clearRetainingCapacity();
    segment.children.clearRetainingCapacity();
    segment.generation +%= 1;

    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    const kinds = nodes.items(.kind);
    const looks = nodes.items(.paint);
    const rects = nodes.items(.rect);
    var runs: Runs = .{ .targets = tape.targets.items, .end = nodes.len };
    while (runs.next(segment.records.items.len)) |run| switch (run.has_look) {
        // Each case is a loop of its own, so that the loop over elements
        // with no look does not ask about one.
        inline else => |has_look| for (kinds[run.start..run.end], looks[run.start..run.end], rects[run.start..run.end], run.start..) |kind, *look, rect, n| {
            if (has_look or look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths))) {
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
            switch (kind) {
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
    };
    segment.bounds = if (segment.records.items.len == 0) .{} else .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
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

fn hasBorder(widths: geometry.Edges) bool {
    return widths.top > 0 or widths.right > 0 or widths.bottom > 0 or widths.left > 0;
}

/// The elements of a tape as paint walks them: the elements between two
/// targets in one run, and an element with a look in a run of its own. An
/// element with no target then costs nothing for the targets of others.
/// An iterator with a `next`, as `std.mem.TokenIterator` is.
const Runs = struct {
    /// The targets no run has reached, in the order of their elements.
    targets: []Tape.Target,
    /// The first element no run has covered.
    start: usize = 0,
    /// One past the last element.
    end: usize,

    const Run = struct {
        start: usize,
        end: usize,
        /// The run is one element that has a look. It paints a record even
        /// when it shows nothing, because the look rewrites that record.
        has_look: bool,
    };

    /// Returns the next run. `record` is where the first record that the
    /// run paints will be, which an element with a look is told.
    fn next(runs: *Runs, record: usize) ?Run {
        const start = runs.start;
        while (runs.targets.len != 0) {
            const target = &runs.targets[0];
            if (target.node > start) {
                runs.start = target.node;
                return .{ .start = start, .end = target.node, .has_look = false };
            }
            runs.targets = runs.targets[1..];
            if (!target.flags.hasAny(.looks)) continue;
            target.record = @intCast(record);
            runs.start = start + 1;
            return .{ .start = start, .end = start + 1, .has_look = true };
        }
        if (start == runs.end) return null;
        runs.start = runs.end;
        return .{ .start = start, .end = runs.end, .has_look = false };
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
/// placement, and one item for each run of its records between two children,
/// so the cost follows the segments and not the records in them.
pub fn compose(scene: *Scene, gpa: Allocator, root: u32) Allocator.Error!void {
    scene.placements.clearRetainingCapacity();
    scene.items.clearRetainingCapacity();
    // A segment is reached once. It has one run more than it has children,
    // and every segment but the root is one child, so twice the segments
    // bounds the items.
    const count = scene.segments.items.len;
    try scene.placements.ensureTotalCapacity(gpa, count);
    try scene.items.ensureTotalCapacity(gpa, 2 * count);
    composeSegment(scene, root, .{}, .{ .w = scene.viewport.w, .h = scene.viewport.h });
}

fn composeSegment(scene: *Scene, index: u32, offset: Point, clip: Rect) void {
    const segment = &scene.segments.items[index];
    const len: u32 = @intCast(segment.records.items.len);
    const bounds = segment.bounds;
    const is_visible = len > 0 and
        offset.x + bounds.x < clip.x + clip.w and offset.x + bounds.x + bounds.w > clip.x and
        offset.y + bounds.y < clip.y + clip.h and offset.y + bounds.y + bounds.h > clip.y;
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
