//! Paints an element whose corners a `style.paint.Contour` gives, which no
//! record rounds: every part of it in a run cut by the edge that part
//! follows (css-borders-4 §corner-shape-rendering). The background goes in
//! a run cut by the edge of its `background-clip`, and a border in one that
//! its outer edge cuts from outside and its inner edge from inside. A run
//! is a run of the segment's `clips`, cut as a rounded clip cuts what it
//! holds, so the parts are the records that any element paints.

const std = @import("std");
const Allocator = std.mem.Allocator;
const attached_layers = @import("attached_layers.zig");
const border_image = @import("border_image.zig");
const contour = @import("contour.zig");
const filter_reach = @import("filter_reach.zig");
const geometry = @import("../geometry.zig");
const layers = @import("layers.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const table = @import("../layout/table.zig");
const Tape = @import("../Tape.zig");
const Color = geometry.Color;
const Edges = geometry.Edges;
const Record = scene.Record;
const Rect = geometry.Rect;
const Segment = scene.Segment;

/// The traced edges of one segment, by the index their curve records name.
/// `Scene.contours` holds one for each segment that ever drew a contour,
/// and each paint of the segment writes them again.
pub const Traces = struct {
    shapes: std.ArrayList(contour.Shape) = .empty,
    points: std.ArrayList([2]f32) = .empty,
    /// The filter of each blurred shadow, which its group points at: made
    /// once, and used again by the next paint.
    blurs: std.ArrayList(*[1]style.Filter) = .empty,
    blurs_len: usize = 0,

    pub const none = std.math.maxInt(u32);

    pub fn deinit(traces: *Traces, gpa: Allocator) void {
        traces.shapes.deinit(gpa);
        traces.points.deinit(gpa);
        for (traces.blurs.items) |filter| gpa.destroy(filter);
        traces.blurs.deinit(gpa);
        traces.* = undefined;
    }

    pub fn clearRetainingCapacity(traces: *Traces) void {
        traces.shapes.clearRetainingCapacity();
        traces.points.clearRetainingCapacity();
        traces.blurs_len = 0;
    }

    fn blur(traces: *Traces, gpa: Allocator, deviation: f32) Allocator.Error![]const style.Filter {
        if (traces.blurs_len == traces.blurs.items.len) {
            try traces.blurs.ensureUnusedCapacity(gpa, 1);
            traces.blurs.appendAssumeCapacity(try gpa.create([1]style.Filter));
        }
        defer traces.blurs_len += 1;
        const filter = traces.blurs.items[traces.blurs_len];
        filter.* = .{.{ .blur = deviation }};
        return filter;
    }
};

/// Traces the edge `insets` inside the border box of `corners` for a paint
/// into segment `index`, moved by `offset`, and returns the curve record
/// that cuts a run by it: to what is inside the edge, or with `is_outside`
/// to what is outside it. What the run holds ends at the edge's sides, or at
/// those of `around`.
pub fn cut(target: *scene.Scene, gpa: Allocator, index: u32, corners: contour.Corners, insets: Edges, offset: geometry.Point, is_outside: bool, around: ?Rect) Allocator.Error!Record {
    if (target.contours.items.len <= index) try target.contours.appendNTimes(gpa, .{}, index + 1 - target.contours.items.len);
    const traces = &target.contours.items[index];
    const first = traces.points.items.len;
    var shape = if (around) |rect|
        try corners.traceIn(gpa, &traces.points, insets, target.scale, rect)
    else
        try corners.trace(gpa, &traces.points, insets, target.scale);
    shape.rect.x += offset.x;
    shape.rect.y += offset.y;
    var stamp: std.hash.Wyhash = .init(0);
    stamp.update(std.mem.sliceAsBytes(traces.points.items[first..]));
    try traces.shapes.append(gpa, shape);
    target.extras.curves = true;
    return .contour(shape.rect, @intCast(traces.shapes.items.len - 1), @truncate(stamp.final()), is_outside);
}

/// What `paint` needs to know of an element.
pub const Element = struct {
    edge: contour.Edge,
    /// `contour.Edge.innerOf` its edge.
    inner: ?contour.Corners,
    /// Its border box.
    rect: Rect,
    look: Tape.Paint,
    /// The element's layout padding, which holds its border.
    insets: Edges,
    decor: Tape.Decor,
    /// Whether a look rewrites the element's color, so that its quad is
    /// there even when it shows nothing.
    has_look: bool,

    /// How far inside the edge its content box is.
    fn content(element: Element) Edges {
        const widths = element.edge.widths;
        const declared = scene.borderWidthsOf(element.look.border_widths, element.decor.effect.border_styles);
        const insets = element.insets;
        return .{
            .top = widths.top + insets.top - declared.top,
            .right = widths.right + insets.right - declared.right,
            .bottom = widths.bottom + insets.bottom - declared.bottom,
            .left = widths.left + insets.left - declared.left,
        };
    }
};

/// The parts of a painted element that a look recolors.
pub const Painted = struct {
    /// A rectangle that holds what the element drew.
    drawn: ?Rect,
    /// The records of its background and its first shadow, or `none`.
    quad: u32 = Traces.none,
    shadow: u32 = Traces.none,
    /// The records of its border, when they follow one another.
    sides: u32 = Traces.none,
    sides_len: u8 = 0,
};

/// The runs of one element of segment `index` as they are painted.
pub const Painter = struct {
    target: *scene.Scene,
    gpa: Allocator,
    segment: *Segment,
    index: u32,
    corners: contour.Corners,
    /// The corners of what is `widths` and more inside the edge, where they
    /// are its own.
    inner: ?contour.Corners = null,
    widths: Edges = .{},
    /// What the next run holds, where it reaches out of the edge's sides.
    around: ?Rect = null,
    drawn: ?Rect = null,

    fn init(target: *scene.Scene, gpa: Allocator, segment: *Segment, index: u32, element: Element) Painter {
        return .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .corners = element.edge.corners, .inner = element.inner, .widths = element.edge.widths };
    }

    /// Opens a run that the edge `insets` inside the border box cuts.
    fn open(painter: Painter, insets: Edges, offset: geometry.Point, is_outside: bool) Allocator.Error!u32 {
        const run: u32 = @intCast(painter.segment.clips.items.len);
        const corners, const inside = painter.edgeAt(insets);
        const record = try cut(painter.target, painter.gpa, painter.index, corners, inside, offset, is_outside, painter.around);
        try painter.segment.clips.ensureUnusedCapacity(painter.gpa, 1);
        try painter.segment.stacking.sources.ensureUnusedCapacity(painter.gpa, 1);
        try painter.segment.records.ensureTotalCapacity(painter.gpa, painter.segment.records.items.len + 1);
        scene.openRun(painter.segment, .{}, scene.everywhere);
        painter.segment.stacking.sources.appendAssumeCapacity(position.none);
        painter.segment.records.appendAssumeCapacity(record);
        return run;
    }

    fn close(painter: Painter, run: u32) void {
        const segment = painter.segment;
        const opened = &segment.clips.items[run];
        opened.end = @intCast(segment.records.items.len);
        opened.end_child = @intCast(segment.children.items.len);
        opened.end_clip = @intCast(segment.clips.items.len);
    }

    fn append(painter: *Painter, record: Record) Allocator.Error!void {
        try painter.segment.records.append(painter.gpa, record);
        painter.reach(record.rect);
    }

    fn reach(painter: *Painter, rect: Rect) void {
        painter.drawn = if (painter.drawn) |inside| scene.hull(inside, rect) else rect;
    }

    /// The corners that what is `insets` inside the edge follows, and how
    /// far inside those corners it is.
    fn edgeAt(painter: Painter, insets: Edges) struct { contour.Corners, Edges } {
        const inner = painter.inner orelse return .{ painter.corners, insets };
        const widths = painter.widths;
        if (insets.top < widths.top or insets.right < widths.right or insets.bottom < widths.bottom or insets.left < widths.left) return .{ painter.corners, insets };
        return .{ inner, .{
            .top = insets.top - widths.top,
            .right = insets.right - widths.right,
            .bottom = insets.bottom - widths.bottom,
            .left = insets.left - widths.left,
        } };
    }

    /// The border box moved in by `insets`.
    fn boxIn(painter: Painter, insets: Edges) Rect {
        const rect = painter.corners.rect;
        return .{
            .x = rect.x + insets.left,
            .y = rect.y + insets.top,
            .w = @max(rect.w - insets.left - insets.right, 0),
            .h = @max(rect.h - insets.top - insets.bottom, 0),
        };
    }

    /// Fills the edge `insets` inside the border box, moved by `offset`,
    /// or with `is_hole` all of `around` but that, with `color`, blurred by
    /// `deviation`, and returns the record that fills it.
    fn shade(painter: *Painter, insets: Edges, offset: geometry.Point, color: Color, deviation: f32, hole: ?Rect) Allocator.Error!u32 {
        const inside = painter.boxIn(insets);
        const filled: Rect = hole orelse .{ .x = inside.x + offset.x, .y = inside.y + offset.y, .w = inside.w, .h = inside.h };
        // Three standard deviations, as a filter draws one.
        const reached = grown(filled, 3 * deviation);
        var group: u32 = undefined;
        var filtered: u32 = undefined;
        if (deviation > 0) {
            const traces = &painter.target.contours.items[painter.index];
            const filter = try traces.blur(painter.gpa, deviation);
            const effects = &painter.target.effects;
            if (effects.items.len <= painter.index) try effects.appendNTimes(painter.gpa, .{}, painter.index + 1 - effects.items.len);
            const groups = &effects.items[painter.index].groups;
            try groups.append(painter.gpa, .{ .box = reached, .radii = .{}, .filter = filter, .reach = 3 * deviation, .source = reached });
            group = @intCast(groups.items.len - 1);
            try painter.append(.group(group, reached, .open));
            filtered = try filter_reach.open(painter.target, painter.gpa, painter.segment, reached, 3 * deviation);
        }
        const run = try painter.open(insets, offset, hole != null);
        const record: u32 = @intCast(painter.segment.records.items.len);
        try painter.append(.quad(.{ .rect = filled, .background = color }));
        painter.close(run);
        if (deviation > 0) {
            filter_reach.close(painter.segment, filtered);
            try painter.append(.group(group, reached, .close));
        }
        return record;
    }

    /// Draws a border of `widths` whose outer edge is `base` inside the
    /// border box, one ring for each part of the sides' styles that lies
    /// between the same two edges. Returns the records of the ring when
    /// there is one.
    pub fn border(painter: *Painter, base: Edges, widths: Edges, effect: Tape.Effect, color: Color) Allocator.Error!struct { u32, u8 } {
        var rings: usize = 0;
        var first: u32 = Traces.none;
        var len: u8 = 0;
        for ([_]Ring{ .{}, .{ .to = 1.0 / 3.0 }, .{ .from = 2.0 / 3.0 }, .{ .to = 0.5 }, .{ .from = 0.5 } }) |ring| {
            const styles = ring.stylesOf(effect.border_styles) orelse continue;
            rings += 1;
            const outer = try painter.open(between(base, widths, ring.from), .{}, false);
            const inner = try painter.open(between(base, widths, ring.to), .{}, true);
            first = @intCast(painter.segment.records.items.len);
            var sides = effect;
            sides.border_styles = styles;
            try painter.sidesOf(base, widths, sides, color);
            len = @intCast(painter.segment.records.items.len - first);
            painter.close(inner);
            painter.close(outer);
        }
        return if (rings == 1) .{ first, len } else .{ Traces.none, 0 };
    }

    /// Draws the border of `widths` and `styles` in white, as the mask of
    /// what is clipped to the border's area.
    pub fn maskBorder(painter: *Painter, widths: Edges, styles: style.BorderStyles) Allocator.Error!void {
        _ = try painter.border(.{}, widths, .{ .border_styles = styles }, .{ .r = 255, .g = 255, .b = 255, .a = 255 });
    }

    fn sidesOf(painter: *Painter, base: Edges, widths: Edges, effect: Tape.Effect, color: Color) Allocator.Error!void {
        const records = &painter.segment.records;
        try records.ensureTotalCapacity(painter.gpa, records.items.len + 4);
        appendRing(records, painter.boxIn(base), widths, effect, color, painter.corners, shapeOf(effect) != null);
        painter.reach(painter.boxIn(base));
    }
};

/// Appends the records that fill a ring between two edges with a border's
/// colors, at most four, which the runs around them cut to the ring. The
/// outer edge is in `box`. With `has_one_side` the ring is that of a border
/// shape, whose one side sinks or rises in one shade.
pub fn appendRing(out: *std.ArrayList(Record), box: Rect, widths: Edges, effect: Tape.Effect, color: Color, corners: contour.Corners, has_one_side: bool) void {
    const colors = effect.border_colors orelse style.BorderColors.all(color);
    const styles = effect.border_styles;
    if (has_one_side) if (shadeOf(styles.top)) |shade| {
        out.appendAssumeCapacity(.quad(.{ .rect = box, .background = shade.of(colors.top) }));
        return;
    };
    if (styles.isSolid() and isOneColor(colors)) {
        out.appendAssumeCapacity(.quad(.{ .rect = box, .background = colors.top }));
        return;
    }
    // Two sides meet along the line through the outer and the inner corner
    // of the box, which wider sides in the same proportion draw as far as
    // the ring turns.
    var look: Tape.Paint = .{ .background = .transparent, .border_color = color, .border_widths = widths, .radius = .{} };
    if (hasGaps(styles)) {
        look.radius = roundOf(corners);
    } else {
        const across = widths.left + widths.right;
        const down = widths.top + widths.bottom;
        const by_width = if (across > 0) box.w / across else std.math.inf(f32);
        const by_height = if (down > 0) box.h / down else std.math.inf(f32);
        const factor = std.math.clamp(@min(by_width, by_height), 1, 4096);
        look.border_widths = .{ .top = widths.top * factor, .right = widths.right * factor, .bottom = widths.bottom * factor, .left = widths.left * factor };
    }
    scene.appendSides(out, box, look, effect, true);
}

fn shapeOf(effect: Tape.Effect) ?*const style.paint.BorderShape {
    const images = effect.images orelse return null;
    return (images.contour orelse return null).border_shape;
}

/// The effect that has a rounded box draw what `effect` and a border of
/// `color` draw along a border shape, or null where one side takes two
/// shades, or with `has_look` one shade of a color that a look changes.
pub fn roundedOf(effect: Tape.Effect, color: Color, has_look: bool) ?Tape.Effect {
    if (shapeOf(effect) == null) return effect;
    var result = borderOf(effect);
    const colors = result.border_colors orelse style.BorderColors.all(color);
    if (result.border_styles.isShaded()) {
        if (has_look) return null;
        const shade = shadeOf(result.border_styles.top) orelse return null;
        result.border_styles = .solid;
        result.border_colors = .all(shade.of(colors.top));
    }
    if (result.outline) |*outline| if (style.BorderStyles.all(outline.style).isShaded()) {
        const shade = shadeOf(outline.style) orelse return null;
        outline.style = .solid;
        outline.color = shade.of(outline.color);
    };
    return result;
}

/// The shade of the one side of a border shape in `look`, or null for a
/// style that has none or two.
fn shadeOf(look: style.BorderStyle) ?style.paint.Shade {
    return switch (look) {
        .inset => .darken,
        .outset => .lighten,
        else => null,
    };
}

/// `effect` with every side of the border as a border shape draws it: in
/// the color of the shape's relevant side (css-borders-4
/// §relevant-side-for-border-shape), and in its style along a single shape.
pub fn borderOf(effect: Tape.Effect) Tape.Effect {
    const shape = shapeOf(effect) orelse return effect;
    var result = effect;
    inline for (.{ "top", "left", "bottom", "right" }) |side| {
        const look = @field(effect.border_styles, side);
        if (!look.isNone()) {
            result.border_styles = .all(if (shape.inner == null) look else .solid);
            if (effect.border_colors) |colors| result.border_colors = .all(@field(colors, side));
            return result;
        }
    }
    return result;
}

/// The part of a border's width that one ring of it takes.
const Ring = struct {
    from: f32 = 0,
    to: f32 = 1,

    /// The style each side draws in the ring, with the sides that draw
    /// nothing there hidden, or null where none draws.
    fn stylesOf(ring: Ring, styles: style.BorderStyles) ?style.BorderStyles {
        var shown = styles;
        var is_shown = false;
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            const drawn = ring.styleOf(@field(styles, side));
            @field(shown, side) = drawn orelse .hidden;
            is_shown = is_shown or drawn != null;
        }
        return if (is_shown) shown else null;
    }

    /// What css-backgrounds-3 §border-style makes of `side` in the ring: a
    /// double line is two solid ones a third as wide, and a groove and a
    /// ridge are an inset and an outset half as wide each.
    fn styleOf(ring: Ring, side: style.BorderStyle) ?style.BorderStyle {
        const third = ring.to - ring.from < 0.4;
        const half = !third and ring.to - ring.from < 1;
        return switch (side) {
            .none, .hidden => null,
            .double => if (third) .solid else null,
            .groove => if (half) (if (ring.from == 0) .inset else .outset) else null,
            .ridge => if (half) (if (ring.from == 0) .outset else .inset) else null,
            else => if (third or half) null else side,
        };
    }
};

/// Paints what `element` draws of its own but its picture, its text and
/// what it holds, into segment `index`, in the order of css-backgrounds-3
/// §shadow-layers: its outer shadows, its background, its inset shadows,
/// its border and its outline.
pub fn paint(target: *scene.Scene, gpa: Allocator, system: anytype, frame: u32, tape: *Tape, segment: *Segment, index: u32, n: usize, element: Element) @TypeOf(system.*).Error!Painted {
    const corners = element.edge.corners;
    const effect = element.decor.effect;
    const widths = element.edge.widths;
    const content = element.content();
    var painter: Painter = .init(target, gpa, segment, index, element);
    var painted: Painted = .{ .drawn = null };

    const more = effect.moreShadows();
    var at = more.len + 1;
    while (at > 0) {
        at -= 1;
        const cast = if (at > 0) more[at - 1] else element.decor.shadow orelse break;
        if (cast.inset or (cast.color.a == 0 and !element.has_look)) continue;
        // css-backgrounds-3 §shadow-shape: a shadow is not drawn under the
        // border box.
        const run = try painter.open(.{}, .{}, true);
        const record = try painter.shade(.all(-cast.spread), cast.offset, cast.color, @max(cast.blur, 0) / 2, null);
        if (at == 0) painted.shadow = record;
        painter.close(run);
    }

    var look = element.look;
    look.radius = .{};
    look.border_widths = widths;
    const bleed = bleedOf(element, target.scale);
    var boxes = layers.Boxes.of(element.rect, .{}, scene.borderWidthsOf(element.look.border_widths, effect.border_styles), element.insets).shrunk(bleed);
    // The edge that a border shape draws stands in for the border box.
    const is_moved = !std.meta.eql(corners.rect, element.rect);
    if (is_moved) {
        boxes.border = corners.rect;
        boxes = boxes.shrunk(bleed);
    }
    const quad: scene.EffectQuad = .contoured(effect, element.insets, target.scale);
    const pictures: layers.Pictures = .{ .target = target, .atlas = &system.atlas, .images = effect.images };
    const declared = scene.borderWidthsOf(element.look.border_widths, effect.border_styles);
    const is_empty = shapeOf(effect) != null and contour.Edge.isCollapsed(element.rect, effect.images.?.contour.?, declared, element.insets);
    const backgrounds: []const style.paint.Background = if (is_empty) &.{} else effect.backgrounds;
    if (element.has_look or (!is_empty and (element.look.background.a != 0 or element.decor.gradient != null))) {
        const clip: style.paint.BoxEdge = if (backgrounds.len != 0) attached_layers.colorBox(tape, @intCast(n), backgrounds[backgrounds.len - 1]) else .border_box;
        // A gradient fills the element's own box, whose sides the run cuts.
        if (is_moved and element.decor.gradient != null) painter.around = element.rect;
        const run = try painter.open(edgeOf(clip, widths, content, bleed), .{}, false);
        painter.around = null;
        painted.quad = @intCast(segment.records.items.len);
        try painter.append(quad.record(filledBox(element.rect, corners, element.decor.gradient), look, element.decor.gradient));
        painter.close(run);
    }
    if (backgrounds.len != 0) switch (scene.LayerPaint.of(backgrounds)) {
        .plain, .attached => {
            const attached: attached_layers.Element = .{ .target = target, .tape = tape, .segment = segment, .index = index, .node = @intCast(n), .pictures = pictures, .boxes = boxes };
            var i = backgrounds.len;
            while (i > 0) {
                i -= 1;
                const run = try painter.open(edgeOf(attached_layers.colorBox(tape, @intCast(n), backgrounds[i]), widths, content, bleed), .{}, false);
                if (try attached_layers.appendLayer(gpa, attached, backgrounds[i])) |rect| painter.reach(rect);
                painter.close(run);
            }
        },
        .clipped_to_text, .clipped_and_blended => {
            // The border's area ends at the edge, which would cut the pixels
            // on it twice.
            const is_area = for (backgrounds) |layer| {
                if (layer.clip != .border_area) break false;
            } else true;
            const run: ?u32 = if (is_area) null else try painter.open(.{}, .{}, false);
            if (try scene.appendClippedToText(target, gpa, system, frame, tape, segment, index, n, pictures, boxes, backgrounds, element.rect, look, borderOf(effect).border_styles, &painter)) |rect| painter.reach(rect);
            if (run) |opened| painter.close(opened);
        },
        .blended => {
            const run = try painter.open(.all(bleed), .{}, false);
            if (try scene.appendBlended(target, gpa, segment, index, pictures, boxes, backgrounds, look.background)) |rect| painter.reach(rect);
            painter.close(run);
        },
    };

    at = more.len + 1;
    while (at > 0) {
        at -= 1;
        const cast = if (at > 0) more[at - 1] else element.decor.shadow orelse break;
        if (!cast.inset or (cast.color.a == 0 and !element.has_look)) continue;
        const deviation = @max(cast.blur, 0) / 2;
        const run = try painter.open(widths, .{}, false);
        const hole: Edges = .{ .top = widths.top + cast.spread, .right = widths.right + cast.spread, .bottom = widths.bottom + cast.spread, .left = widths.left + cast.spread };
        const record = try painter.shade(hole, cast.offset, cast.color, deviation, grown(painter.boxIn(widths), 3 * deviation));
        if (at == 0) painted.shadow = record;
        painter.close(run);
    }

    const imaged: ?style.BorderImage = if (effect.images) |images| images.border else null;
    const is_imaged = if (imaged) |image| border_image.isReady(pictures, image) else false;
    if (is_imaged) {
        if (try border_image.append(gpa, &segment.records, pictures, boxes, imaged.?)) |rect| painter.reach(rect);
    } else if (scene.hasBorder(widths) and (element.has_look or scene.hasColor(look.border_color, effect.border_colors))) {
        painted.sides, painted.sides_len = try painter.border(.{}, widths, borderOf(effect), look.border_color);
    }
    if (effect.outline) |outline| if (outline.width > 0 and !outline.style.isNone() and outline.color.a != 0) {
        // css-ui-4 §outline-props: the outline follows the border's edge,
        // out by its offset.
        const reach = outline.reach(.{ .w = corners.rect.w, .h = corners.rect.h });
        _ = try painter.border(.{ .top = -reach.h, .right = -reach.w, .bottom = -reach.h, .left = -reach.w }, .all(outline.width), .{ .border_styles = .all(outline.style), .images = effect.images }, outline.color);
    };
    painted.drawn = painter.drawn;
    return painted;
}

/// Opens a run cut by the edge of the content box of `element`, for the
/// picture it draws, and returns it for `closeRun`.
pub fn openContent(target: *scene.Scene, gpa: Allocator, segment: *Segment, index: u32, element: Element) Allocator.Error!u32 {
    const painter: Painter = .init(target, gpa, segment, index, element);
    return painter.open(element.content(), .{}, false);
}

/// Where a row or a column paints its background under one cell.
pub const Under = struct {
    rect: Rect,
    radii: geometry.Corners,
    /// The run that cuts what is painted there, where no radii do.
    run: ?u32 = null,

    /// Finds the corners of the cell of `piece`, and opens a run where a
    /// contour gives them, which `close` ends.
    pub fn open(target: *scene.Scene, gpa: Allocator, tape: *const Tape, segment: *Segment, index: u32, piece: table.Piece) Allocator.Error!Under {
        const cell = piece.contoured;
        if (cell == table.none) return .{ .rect = piece.rect, .radii = piece.radii };
        const nodes = tape.nodes.slice();
        const effect = tape.decors.items[tape.decorOf(cell).?].effect;
        const widths = scene.borderWidthsOf(nodes.items(.paint)[cell].border_widths, effect.border_styles);
        const corners = contour.Edge.underCell(piece.rect, effect.images.?.contour.?, piece.radii, widths, nodes.items(.layout)[cell].padding);
        if (corners.plain()) |radii| return .{ .rect = corners.rect, .radii = radii };
        const painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .corners = corners };
        return .{ .rect = corners.rect, .radii = .{}, .run = try painter.open(.{}, .{}, false) };
    }

    pub fn close(under: Under, segment: *Segment) void {
        if (under.run) |run| closeRun(segment, run);
    }
};

/// Draws the backdrop filter of the element at `rect` inside its edge
/// `corners`, faded by `alpha`, in a group that holds nothing else.
pub fn paintBackdrop(target: *scene.Scene, gpa: Allocator, segment: *Segment, index: u32, corners: contour.Corners, rect: Rect, filters: []const style.Filter, alpha: f32) Allocator.Error!void {
    var painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .corners = corners };
    const groups = &target.effects.items[index].groups;
    try groups.append(gpa, .{ .box = rect, .radii = .{}, .backdrop_filter = filters, .backdrop_alpha = alpha });
    const group: u32 = @intCast(groups.items.len - 1);
    const run = try painter.open(.{}, .{}, false);
    try painter.append(.group(group, rect, .open));
    try painter.append(.group(group, rect, .close));
    painter.close(run);
}

/// The box that the color or the gradient of the element at `rect` fills:
/// its own for a gradient, and that of its edge for a color.
pub fn filledBox(rect: Rect, corners: contour.Corners, gradient: ?style.Gradient) Rect {
    return if (gradient != null) rect else corners.rect;
}

pub fn closeRun(segment: *Segment, run: u32) void {
    const opened = &segment.clips.items[run];
    opened.end = @intCast(segment.records.items.len);
    opened.end_child = @intCast(segment.children.items.len);
    opened.end_clip = @intCast(segment.clips.items.len);
}

/// How far inside the border box a background clipped to `clip` ends. One
/// clipped to the border box keeps `bleed` inside it.
fn edgeOf(clip: style.paint.BoxEdge, widths: Edges, insets: Edges, bleed: f32) Edges {
    return switch (clip) {
        .padding_box => widths,
        .content_box => insets,
        .border_box, .text, .border_area, .border_area_text, .no_clip => .all(bleed),
    };
}

/// `scene.bleedInset` of an element whose corners are round by its contour.
fn bleedOf(element: Element, scale: f32) f32 {
    var look = element.look;
    look.radius = .all(1);
    return scene.bleedInset(look, element.decor.effect, scale);
}

/// The corners of an ordinary box closest to `corners`, for what draws
/// along a rounded side and not a contour: the smaller radius of each.
pub fn roundOf(corners: contour.Corners) geometry.Corners {
    var radii: [4]f32 = undefined;
    for (&radii, corners.radii, corners.shapes) |*radius, both, shape| {
        radius.* = if (shape == style.paint.Contour.square) 0 else @min(both[0], both[1]);
    }
    return .{ .top_left = radii[0], .top_right = radii[1], .bottom_right = radii[2], .bottom_left = radii[3] };
}

fn between(base: Edges, widths: Edges, share: f32) Edges {
    return .{
        .top = base.top + widths.top * share,
        .right = base.right + widths.right * share,
        .bottom = base.bottom + widths.bottom * share,
        .left = base.left + widths.left * share,
    };
}

fn grown(rect: Rect, by: f32) Rect {
    return .{ .x = rect.x - by, .y = rect.y - by, .w = rect.w + 2 * by, .h = rect.h + 2 * by };
}

fn isOneColor(colors: style.BorderColors) bool {
    const sides = colors.sides();
    for (sides[1..]) |side| if (!std.meta.eql(side, sides[0])) return false;
    return true;
}

fn hasGaps(styles: style.BorderStyles) bool {
    inline for (.{ styles.top, styles.right, styles.bottom, styles.left }) |side| {
        if (side == .dashed or side == .dotted) return true;
    }
    return false;
}
