//! Paints an element whose corners or whose edges a `style.paint.Contour`
//! gives, which no record rounds: every part of it in a run cut by the edge
//! that part follows (css-borders-4 §corner-shape-rendering and
//! §border-shape-prop). The background goes in a run cut by the edge of its
//! `background-clip`, and a border in one that its outer edge cuts from
//! outside and its inner edge from inside. A run is a run of the segment's
//! `clips`, cut as a rounded clip cuts what it holds, so the parts are the
//! records that any element paints.

const std = @import("std");
const Allocator = std.mem.Allocator;
const attached_layers = @import("attached_layers.zig");
const border_image = @import("border_image.zig");
const contour = @import("contour.zig");
const filter_reach = @import("filter_reach.zig");
const Outline = @import("Outline.zig");
const geometry = @import("../geometry.zig");
const layers = @import("layers.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const table = @import("../layout/table.zig");
const Tape = @import("../Tape.zig");
const Figure = style.shape.Figure;
const Color = geometry.Color;
const Edges = geometry.Edges;
const Record = scene.Record;
const Rect = geometry.Rect;
const Segment = scene.Segment;
const Shade = style.paint.Shade;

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
    /// What this paint traced of the edges of figures, whose lines are in
    /// `points`, and what the paint before did, whose lines are in
    /// `points_before`.
    traced: std.ArrayList(Traced) = .empty,
    traced_before: std.ArrayList(Traced) = .empty,
    points_before: std.ArrayList([2]f32) = .empty,
    /// Where in `traced_before` the next edge likely is.
    next: usize = 0,
    /// The figure that `hashOf` hashed last in this paint, during which
    /// nothing changes what a figure points at.
    hashed: ?struct { Figure, u64 } = null,

    pub const none = std.math.maxInt(u32);

    /// An edge of a figure whose box starts at the origin, and what it was
    /// traced from.
    pub const Traced = struct {
        figure: u64,
        form: Outline.Form,
        scale: f32,
        outline: Outline,
        /// The rectangles of `Outline.trace`.
        rect: Rect,
        bounds: Rect,
        /// `stampOf` the edge.
        stamp: u64,
    };

    /// How many edges a search looks at.
    const near = 8;

    pub fn deinit(traces: *Traces, gpa: Allocator) void {
        traces.shapes.deinit(gpa);
        traces.points.deinit(gpa);
        for (traces.blurs.items) |filter| gpa.destroy(filter);
        traces.blurs.deinit(gpa);
        traces.traced.deinit(gpa);
        traces.traced_before.deinit(gpa);
        traces.points_before.deinit(gpa);
        traces.* = undefined;
    }

    /// Starts another paint, which may take over what this one traced.
    pub fn clearRetainingCapacity(traces: *Traces) void {
        if (traces.traced.items.len != 0) {
            std.mem.swap(std.ArrayList(Traced), &traces.traced, &traces.traced_before);
            std.mem.swap(std.ArrayList([2]f32), &traces.points, &traces.points_before);
            traces.traced.clearRetainingCapacity();
        }
        traces.next = 0;
        traces.hashed = null;
        traces.shapes.clearRetainingCapacity();
        traces.points.clearRetainingCapacity();
        traces.blurs_len = 0;
    }

    /// Keeps `shape`, whose points are the last in `points`, and returns the
    /// curve record that cuts a run by it, as `cut` does.
    pub fn add(traces: *Traces, gpa: Allocator, shape: contour.Shape, is_outside: bool) Allocator.Error!Record {
        return traces.append(gpa, shape, traces.stampOf(&shape), is_outside);
    }

    fn append(traces: *Traces, gpa: Allocator, shape: contour.Shape, stamp: u64, is_outside: bool) Allocator.Error!Record {
        try traces.shapes.append(gpa, shape);
        if (traces.traced.items.len != 0) {
            // The next paint writes over what the one before this traced.
            try traces.traced_before.ensureTotalCapacityPrecise(gpa, traces.traced.capacity);
            try traces.points_before.ensureTotalCapacityPrecise(gpa, traces.points.capacity);
        }
        return .contour(shape.rect, @intCast(traces.shapes.items.len - 1), @truncate(stamp), is_outside);
    }

    /// A hash of all of `shape`, whose points are the last in `points`, but
    /// its rectangle.
    fn stampOf(traces: *const Traces, shape: *const contour.Shape) u64 {
        var stamp: std.hash.Wyhash = .init(0);
        if (shape.outline) |*outline| {
            stamp.update(std.mem.sliceAsBytes(traces.points.items[outline.first..]));
            outline.hash(&stamp);
        } else for (shape.cuts) |line| stamp.update(std.mem.sliceAsBytes(traces.points.items[line.first..][0..line.len]));
        return stamp.final();
    }

    /// The edge that `form` says of `figure`, whose box starts at the origin,
    /// with its lines in `points`: one that this paint or the paint before
    /// traced from the same, or else traced now.
    pub fn take(traces: *Traces, gpa: Allocator, figure: *const Figure, form: Outline.Form, scale: f32) Allocator.Error!*const Traced {
        const hash = traces.hashOf(figure);
        var at = traces.traced.items.len;
        while (at > 0 and at + near > traces.traced.items.len) {
            at -= 1;
            if (isOf(&traces.traced.items[at], hash, form, scale)) return &traces.traced.items[at];
        }
        const first: u32 = @intCast(traces.points.items.len);
        const taken = try traces.traced.addOne(gpa);
        errdefer traces.traced.items.len -= 1;
        const before = traces.traced_before.items;
        for (0..@min(near, before.len)) |ahead| {
            at = (traces.next + ahead) % before.len;
            if (!isOf(&before[at], hash, form, scale)) continue;
            taken.* = before[at];
            taken.outline.first = first;
            try traces.points.appendSlice(gpa, traces.points_before.items[before[at].outline.first..][0 .. 2 * @as(usize, taken.outline.len)]);
            traces.next = at + 1;
            return taken;
        }
        const outline, const rect, const bounds = try Outline.trace(figure, gpa, &traces.points, form, scale);
        taken.* = .{ .figure = hash, .form = form, .scale = scale, .outline = outline, .rect = rect, .bounds = bounds, .stamp = traces.stampOf(&.{ .rect = rect, .outline = outline }) };
        return taken;
    }

    fn isOf(traced: *const Traced, figure: u64, form: Outline.Form, scale: f32) bool {
        return traced.figure == figure and traced.scale == scale and std.meta.eql(traced.form, form);
    }

    /// A hash of all that `figure` holds. The next paint may find something
    /// else where a figure points, so that only this tells two figures apart.
    fn hashOf(traces: *Traces, figure: *const Figure) u64 {
        if (traces.hashed) |last| if (std.meta.eql(last[0], figure.*)) return last[1];
        var hasher: std.hash.Wyhash = .init(0);
        figure.hash(&hasher);
        traces.hashed = .{ figure.*, hasher.final() };
        return traces.hashed.?[1];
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

/// Traces `side` for a paint into segment `index`, moved by `offset`, and
/// returns the curve record that cuts a run by it: to what is inside the
/// edge, or with `is_outside` to what is outside it. The record's rectangle
/// holds the edge. The run may hold what lies past a straight side of the
/// edge only inside `held`.
pub fn cut(target: *scene.Scene, gpa: Allocator, index: u32, side: *const contour.Side, offset: geometry.Point, is_outside: bool, held: ?Rect) Allocator.Error!Record {
    const traces = try tracesOf(target, gpa, index);
    target.extras.curves = true;
    if (side.* == .figure) {
        const taken, const origin = try takeSide(traces, gpa, side, target.scale);
        const rect = movedBy(taken.rect, .{ .x = origin.x + offset.x, .y = origin.y + offset.y });
        return traces.append(gpa, .{ .rect = rect, .outline = taken.outline }, taken.stamp, is_outside);
    }
    var shape = try side.trace(gpa, &traces.points, target.scale, held);
    shape.rect = movedBy(shape.rect, offset);
    return traces.add(gpa, shape, is_outside);
}

fn tracesOf(target: *scene.Scene, gpa: Allocator, index: u32) Allocator.Error!*Traces {
    if (target.contours.items.len <= index) try target.contours.appendNTimes(gpa, .{}, index + 1 - target.contours.items.len);
    return &target.contours.items[index];
}

/// `Traces.take` for `side`, the edge of a figure, and where the origin of
/// what it returns is.
fn takeSide(traces: *Traces, gpa: Allocator, side: *const contour.Side, scale: f32) Allocator.Error!struct { *const Traces.Traced, geometry.Point } {
    var figure = side.figure.figure;
    const origin = figure.takeOrigin();
    return .{ try traces.take(gpa, &figure, side.figure.form, scale), origin };
}

fn movedBy(rect: Rect, by: geometry.Point) Rect {
    return .{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h };
}

/// The edges of element `n` of `tape`, which declares `declared` and a
/// border of `widths`.
pub fn edgeOf(tape: *const Tape, n: u32, declared: style.paint.Contour, widths: Edges) contour.Edge {
    if (declared.border_shape) |shape| return shapedEdgeOf(tape, n, shape, .{});
    const nodes = tape.nodes.slice();
    return .ofBox(nodes.items(.rect)[n], declared, nodes.items(.paint)[n].radius, widths);
}

/// The edges that the border shape `shape` gives element `n` of `tape` with
/// its border box `margin` larger at each side.
pub noinline fn shapedEdgeOf(tape: *const Tape, n: u32, shape: *const style.paint.BorderShape, margin: Edges) contour.Edge {
    var boxes = position.boxesOf(tape, n);
    const styles: style.BorderStyles = if (tape.decorOf(n)) |decor| tape.decors.items[decor].effect.border_styles else .{};
    boxes.widths = scene.borderWidthsOf(boxes.widths, styles);
    const box = &boxes.border;
    box.* = .{ .x = box.x - margin.left, .y = box.y - margin.top, .w = box.w + margin.left + margin.right, .h = box.h + margin.top + margin.bottom };
    return .ofShape(shape, boxes, .relevant(styles, tape.isRightToLeft(n)));
}

/// What `paint` needs to know of an element.
pub const Element = struct {
    edge: contour.Edge,
    /// Its border box.
    rect: Rect,
    look: Tape.Paint,
    /// The element's layout padding, which holds its border.
    insets: Edges,
    decor: Tape.Decor,
    /// Whether a look rewrites the element's color, so that its quad is
    /// there even when it shows nothing.
    has_look: bool,

    /// Whether the rounded box that a border shape is draws the border as
    /// the shape does, whose border is one stroke in one color.
    pub fn drawsAsBox(effect: Tape.Effect, widths: Edges) bool {
        if (!scene.hasBorder(widths)) return true;
        if (!effect.border_styles.isSolid()) return false;
        const sides = effect.border_colors orelse return true;
        return sides.isUniform();
    }

    /// `effect` with what a border shape draws as a box can draw it, where a
    /// box stands in for `shaped`: every side of the border in the style and
    /// the color of the relevant one. `color` is the border's own, which a
    /// look changes where `has_look`.
    pub fn boxed(effect: Tape.Effect, color: Color, shaped: *const contour.Edge.Shaped, has_look: bool) Tape.Effect {
        var result = effect;
        const look = shaped.styleIn(effect.border_styles);
        const own = colorOf(effect, color, shaped.relevant);
        result.border_styles = .all(look);
        if (effect.border_colors != null) result.border_colors = .all(own);
        if (!has_look) if (shadeOf(look)) |shade| {
            result.border_styles = .solid;
            result.border_colors = .all(shade.of(own));
        };
        if (result.outline) |*outline| if (shadeOf(outline.style)) |shade| {
            outline.style = .solid;
            outline.color = shade.of(outline.color);
        };
        return result;
    }

    /// The edge of its content box. That of a border shape is its inner
    /// edge, which `contentRect` cuts too.
    fn content(element: *const Element) contour.Side {
        if (element.edge.shaped != null) return element.edge.inner;
        const widths = element.edge.widths;
        const declared = scene.borderWidthsOf(element.look.border_widths, element.decor.effect.border_styles);
        const insets = element.insets;
        return element.edge.outer.movedIn(.{
            .top = widths.top + insets.top - declared.top,
            .right = widths.right + insets.right - declared.right,
            .bottom = widths.bottom + insets.bottom - declared.bottom,
            .left = widths.left + insets.left - declared.left,
        });
    }

    fn contentRect(element: *const Element) Rect {
        return if (element.edge.shaped == null) scene.everywhere else inside(element.rect, element.insets);
    }

    /// The region that a background clipped to `clip` fills. One clipped to
    /// the border box keeps `bleed` inside it.
    fn backgroundOf(element: *const Element, clip: style.paint.BoxEdge, bleed: f32) struct { contour.Side, Rect } {
        return switch (clip) {
            .padding_box => .{ element.edge.inner, scene.everywhere },
            .content_box => .{ element.content(), element.contentRect() },
            .border_box, .text, .border_area, .border_area_text, .no_clip => .{ element.edge.outer.movedIn(.all(bleed)), scene.everywhere },
        };
    }

    /// `scene.bleedInset` of an element whose corners are round by its
    /// contour.
    fn bleedOf(element: *const Element, scale: f32) f32 {
        var look = element.look;
        look.radius = .all(1);
        const shaped = element.edge.shaped orelse return scene.bleedInset(look, element.decor.effect, scale);
        if (shaped.stroked == null) return 0;
        look.border_widths = element.edge.widths;
        look.border_color = colorOf(element.decor.effect, look.border_color, shaped.relevant);
        return scene.bleedInset(look, .{ .border_styles = .all(shaped.styleIn(element.decor.effect.border_styles)) }, scale);
    }
};

/// The parts of a painted element that a look recolors.
pub const Painted = struct {
    /// A rectangle that holds what the element drew.
    drawn: ?Rect,
    /// The records of its background and its first shadow, or `none`.
    quad: u32 = Traces.none,
    shadow: u32 = Traces.none,
    /// The records of its border, when they follow one another, and what
    /// they were drawn by.
    sides: u32 = Traces.none,
    sides_len: u8 = 0,
    ring: Ring,
};

/// What `appendRing` needs to draw the ring between two edges again.
pub const Ring = struct {
    /// A rectangle that holds the outer edge.
    box: Rect,
    widths: Edges,
    /// The closest that a rounded box comes to the outer edge.
    radii: geometry.Corners,
    /// The side whose color all of a border shape's border has, or null.
    relevant: ?contour.BoxSide,
    /// The shade of that color, for a border that sinks or rises.
    shade: ?Shade = null,

    fn of(edge: *const contour.Edge, box: Rect) Ring {
        const radii: geometry.Corners = if (edge.outer == .box) roundOf(edge.outer.box.corners) else .{};
        return .{ .box = box, .widths = edge.widths, .radii = radii, .relevant = if (edge.shaped) |shaped| shaped.relevant else null };
    }

    /// Whether the element draws a border at all: a border shape of two
    /// shapes is filled between them however wide the border is.
    fn hasBorder(edge: *const contour.Edge) bool {
        if (edge.shaped) |shaped| if (shaped.stroked == null) return true;
        return scene.hasBorder(edge.widths);
    }
};

/// The runs of one element of segment `index` as they are painted.
pub const Painter = struct {
    target: *scene.Scene,
    gpa: Allocator,
    segment: *Segment,
    index: u32,
    edge: *const contour.Edge,
    drawn: ?Rect = null,

    /// Opens a run that `side`, moved by `offset`, and `rect` cut.
    fn open(painter: *Painter, side: contour.Side, offset: geometry.Point, is_outside: bool, rect: Rect) Allocator.Error!Run {
        return painter.start(try painter.trace(side, offset, is_outside), rect);
    }

    fn trace(painter: *Painter, side: contour.Side, offset: geometry.Point, is_outside: bool) Allocator.Error!Record {
        return cut(painter.target, painter.gpa, painter.index, &side, offset, is_outside, null);
    }

    /// The box whose corners the outer edge has, or the smallest rectangle
    /// that holds the edge of a figure.
    fn outerBox(painter: *Painter) Allocator.Error!Rect {
        const side = &painter.edge.outer;
        if (side.* == .box) return side.box.corners.rect;
        const taken, const origin = try takeSide(try tracesOf(painter.target, painter.gpa, painter.index), painter.gpa, side, painter.target.scale);
        return movedBy(taken.bounds, origin);
    }

    /// `open` for what is inside `side` and may fill all of `held`.
    fn openAround(painter: *Painter, side: contour.Side, held: Rect, rect: Rect) Allocator.Error!Run {
        return painter.start(try cut(painter.target, painter.gpa, painter.index, &side, .{}, false, held), rect);
    }

    /// Opens a run that `curve` and `rect` cut. What a plane holds has its
    /// runs among the plane's.
    fn start(painter: *Painter, curve: Record, rect: Rect) Allocator.Error!Run {
        if (painter.segment.planes_of != scene.Plane.none) {
            const runs = &painter.target.spatial.items[painter.segment.planes_of].runs;
            try runs.append(painter.gpa, .ofCurve(painter.segment, rect));
            try painter.segment.records.append(painter.gpa, curve);
            return .{ .index = @intCast(runs.items.len - 1), .rect = curve.rect };
        }
        const index: u32 = @intCast(painter.segment.clips.items.len);
        try painter.segment.clips.ensureUnusedCapacity(painter.gpa, 1);
        try painter.segment.stacking.sources.ensureUnusedCapacity(painter.gpa, 1);
        try painter.segment.records.ensureTotalCapacity(painter.gpa, painter.segment.records.items.len + 1);
        scene.openRun(painter.segment, .{}, rect);
        painter.segment.stacking.sources.appendAssumeCapacity(position.none);
        painter.segment.records.appendAssumeCapacity(curve);
        return .{ .index = index, .rect = curve.rect };
    }

    /// A run that is open, and a rectangle that holds the edge that cuts it.
    const Run = struct { index: u32, rect: Rect };

    fn close(painter: *Painter, run: Run) void {
        closeRun(painter.target, painter.segment, run.index);
    }

    fn append(painter: *Painter, record: Record) Allocator.Error!void {
        try painter.segment.records.append(painter.gpa, record);
        painter.reach(record.rect);
    }

    fn reach(painter: *Painter, rect: Rect) void {
        painter.drawn = if (painter.drawn) |held| scene.hull(held, rect) else rect;
    }

    /// Fills `side`, moved by `offset`, or with a `hole` all of that
    /// rectangle but `side`, with `color`, blurred by `deviation`, and
    /// returns the record that fills it.
    fn shade(painter: *Painter, side: contour.Side, offset: geometry.Point, color: Color, deviation: f32, hole: ?Rect) Allocator.Error!u32 {
        const curve = try painter.trace(side, offset, hole != null);
        const filled = hole orelse curve.rect;
        // Three standard deviations, as a filter draws one.
        const reached = grown(filled, 3 * deviation);
        // `PlaneGroups` finds how far a filter in a plane reaches.
        const is_held = painter.segment.planes_of != scene.Plane.none;
        var group: u32 = undefined;
        var filtered: u32 = undefined;
        if (deviation > 0) {
            const traces = &painter.target.contours.items[painter.index];
            const filter = try traces.blur(painter.gpa, deviation);
            const effects = &painter.target.effects;
            if (effects.items.len <= painter.index) try effects.appendNTimes(painter.gpa, .{}, painter.index + 1 - effects.items.len);
            const groups = &effects.items[painter.index].groups;
            try groups.append(painter.gpa, .{ .box = reached, .radii = .{}, .filter = filter, .is_shadow = true, .reach = 3 * deviation, .source = reached });
            group = @intCast(groups.items.len - 1);
            try painter.append(.group(group, reached, .open));
            if (!is_held) filtered = try filter_reach.open(painter.target, painter.gpa, painter.segment, reached, 3 * deviation);
        }
        const run = try painter.start(curve, scene.everywhere);
        const record: u32 = @intCast(painter.segment.records.items.len);
        try painter.append(.quad(.{ .rect = filled, .background = color }));
        painter.close(run);
        if (deviation > 0) {
            if (!is_held) filter_reach.close(painter.segment, filtered);
            try painter.append(.group(group, reached, .close));
        }
        return record;
    }

    /// Draws a border of `widths` inside the edge `from` of a box, one ring
    /// for each part of the sides' styles that lies between the same two
    /// edges. Returns the records of the ring when there is one.
    fn border(painter: *Painter, from: contour.Side, widths: Edges, effect: Tape.Effect, color: Color) Allocator.Error!struct { u32, u8 } {
        var rings: usize = 0;
        var first: u32 = Traces.none;
        var len: u8 = 0;
        for (Part.all) |part| {
            const styles = part.stylesOf(effect.border_styles) orelse continue;
            rings += 1;
            const outer = try painter.open(from.movedIn(shareOf(widths, part.from)), .{}, false, scene.everywhere);
            const inner = try painter.open(from.movedIn(shareOf(widths, part.to)), .{}, true, scene.everywhere);
            var sides = effect;
            sides.border_styles = styles;
            const corners = from.boxOf();
            first, len = try painter.fillRing(.{ .box = inside(corners.rect, from.box.insets), .widths = widths, .radii = roundOf(corners), .relevant = null }, sides, color);
            painter.close(inner);
            painter.close(outer);
        }
        return if (rings == 1) .{ first, len } else .{ Traces.none, 0 };
    }

    /// Draws the border of the element, whose `shaped` its edge holds, in
    /// the color of its relevant side and a stroke in that side's style
    /// (css-borders-4 §border-shape-prop).
    fn shapedBorder(painter: *Painter, shaped: *const contour.Edge.Shaped, effect: Tape.Effect, color: Color) Allocator.Error!struct { u32, u8 } {
        const edge = painter.edge;
        const look = shaped.styleIn(effect.border_styles);
        switch (look) {
            .none, .hidden, .solid, .inset, .outset => {},
            .dashed, .dotted, .double, .groove, .ridge => {
                try painter.drawLine(.{}, .{ .width = edge.widths.top, .style = look, .color = colorOf(effect, color, shaped.relevant) });
                return .{ Traces.none, 0 };
            },
        }
        const inner: ?Run = if (shaped.stroked != null and edge.outer == .figure) null else try painter.open(edge.inner, .{}, true, scene.everywhere);
        const outer = try painter.open(if (inner != null) edge.outer else .{ .figure = .{
            .figure = shaped.stroked.?,
            .form = .{ .stroke = .{ .half = edge.widths.top / 2 } },
        } }, .{}, false, scene.everywhere);
        var ring: Ring = .of(edge, outer.rect);
        ring.shade = shadeOf(look);
        const first, const len = try painter.fillRing(ring, effect, color);
        painter.close(outer);
        if (inner) |run| painter.close(run);
        return .{ first, len };
    }

    /// Draws `outline` around the element: css-ui-4 §outline-props has it
    /// follow the border's edge, out by its offset.
    fn outlineAround(painter: *Painter, outline: style.Outline) Allocator.Error!void {
        const from: Edges = switch (painter.edge.outer) {
            .figure => .all(-outline.offset - outline.width),
            .box => |box| from: {
                const out = outline.reach(.{ .w = box.corners.rect.w, .h = box.corners.rect.h });
                break :from .{ .top = -out.h, .right = -out.w, .bottom = -out.h, .left = -out.w };
            },
        };
        return painter.drawLine(from, outline);
    }

    /// Draws the line of `outline`, whose offset it does not read, from the
    /// edge `from` inside the outer one inward.
    fn drawLine(painter: *Painter, from: Edges, outline: style.Outline) Allocator.Error!void {
        const edge = painter.edge;
        if (outline.isDashed() and isOutlineApart(edge, outline)) return painter.drawDashes(from, outline);
        if (edge.shaped != null) return painter.drawRings(from, outline);
        _ = try painter.border(edge.outer.movedIn(from), .all(outline.width), .{ .border_styles = .all(outline.style) }, outline.color);
    }

    /// Draws `outline` around a border shape as one ring for each part of
    /// its style. A shape has no sides to shade apart, so that each ring has
    /// the shade of a top side.
    fn drawRings(painter: *Painter, from: Edges, outline: style.Outline) Allocator.Error!void {
        const edge = painter.edge;
        const styles: style.BorderStyles = .{ .top = outline.style, .right = .hidden, .bottom = .hidden, .left = .hidden };
        for (Part.all) |part| {
            const drawn = part.stylesOf(styles) orelse continue;
            const color = if (shadeOf(drawn.top)) |way| way.of(outline.color) else outline.color;
            const ring: style.Outline = .{
                .width = outline.width * (part.to - part.from),
                .offset = -from.top - outline.width * part.to,
                .color = color,
                .style = .solid,
            };
            if (edge.outer == .box and from.top == from.left and isQuad(&edge.outer.box.corners, ring)) {
                const corners = &edge.outer.box.corners;
                try painter.segment.records.ensureUnusedCapacity(painter.gpa, 1);
                if (scene.appendOutline(&painter.segment.records, corners.rect, corners.plain().?, ring)) |rect| painter.reach(rect);
                continue;
            }
            const outermost = edge.outer.movedIn(from);
            const outer = try painter.open(outermost.movedIn(.all(outline.width * part.from)), .{}, false, scene.everywhere);
            const inner = try painter.open(outermost.movedIn(.all(outline.width * part.to)), .{}, true, scene.everywhere);
            try painter.append(.quad(.{ .rect = outer.rect, .background = color }));
            painter.close(inner);
            painter.close(outer);
        }
    }

    /// Draws the dashes or the dots of `outline` along the middle of its line.
    fn drawDashes(painter: *Painter, from: Edges, outline: style.Outline) Allocator.Error!void {
        const edge = painter.edge;
        const width = outline.width;
        const half: Edges = .all(width / 2);
        const middle = edge.outer.movedIn(from).movedIn(half);
        const figure: style.shape.Figure, const out: f32 = switch (middle) {
            .box => |box| .{ .ofCorners(box.corners, box.insets), 0 },
            .figure => |drawn| .{ drawn.figure, drawn.form.edge },
        };
        var stroke: contour.Side = .{ .figure = .{ .figure = figure, .form = .{ .stroke = .{ .half = width / 2, .out = out, .dash = .of(width, outline.style == .dotted) } } } };
        // Around an oval they start where its own outline does.
        if (edge.shaped) |shaped| if (shaped.stroked) |stroked| if (stroked == .oval) {
            const by = (edge.widths.top - width) / 2;
            stroke.figure.figure = .{ .oval = .{ .center = stroked.oval.center, .radii = .{
                .w = @max(stroked.oval.radii.w + by - from.left, 0),
                .h = @max(stroked.oval.radii.h + by - from.top, 0),
            } } };
        };
        // A bend tighter than the line is far folds it over, past the ring
        // that the dashes are part of.
        const ring: ?[2]Run = if (edge.outer == .box) null else .{
            try painter.open(edge.outer.movedIn(from), .{}, false, scene.everywhere),
            try painter.open(edge.outer.movedIn(from).movedIn(.all(width)), .{}, true, scene.everywhere),
        };
        const run = try painter.open(stroke, .{}, false, scene.everywhere);
        try painter.append(.quad(.{ .rect = run.rect, .background = outline.color }));
        painter.close(run);
        if (ring) |runs| {
            painter.close(runs[1]);
            painter.close(runs[0]);
        }
    }

    /// Draws the border of `widths` and `styles` in white, as the mask of
    /// what is clipped to the border's area.
    pub fn maskBorder(painter: *Painter, widths: Edges, styles: style.BorderStyles) Allocator.Error!void {
        const white: Color = .{ .r = 255, .g = 255, .b = 255, .a = 255 };
        const shaped = if (painter.edge.shaped) |*shaped| shaped else {
            _ = try painter.border(painter.edge.outer, widths, .{ .border_styles = styles }, white);
            return;
        };
        // A shade is no part of the area.
        const look = shaped.styleIn(styles);
        if (Ring.hasBorder(painter.edge)) _ = try painter.shapedBorder(shaped, .{ .border_styles = .all(if (style.BorderStyles.all(look).isShaded()) .solid else look) }, white);
    }

    fn fillRing(painter: *Painter, ring: Ring, effect: Tape.Effect, color: Color) Allocator.Error!struct { u32, u8 } {
        const records = &painter.segment.records;
        try records.ensureTotalCapacity(painter.gpa, records.items.len + 4);
        const first: u32 = @intCast(records.items.len);
        appendRing(records, ring, effect, color);
        painter.reach(ring.box);
        return .{ first, @intCast(records.items.len - first) };
    }
};

/// Appends the records that fill `ring` with a border's colors, at most
/// four, which the runs around them cut to the ring.
pub fn appendRing(out: *std.ArrayList(Record), ring: Ring, effect: Tape.Effect, color: Color) void {
    if (ring.relevant) |side| {
        const own = colorOf(effect, color, side);
        out.appendAssumeCapacity(.quad(.{ .rect = ring.box, .background = if (ring.shade) |shade| shade.of(own) else own }));
        return;
    }
    const sides = effect.border_colors orelse style.BorderColors.all(color);
    const styles = effect.border_styles;
    const box = ring.box;
    const widths = ring.widths;
    if (styles.isSolid() and isOneColor(sides)) {
        out.appendAssumeCapacity(.quad(.{ .rect = box, .background = sides.top }));
        return;
    }
    // Two sides meet along the line through the outer and the inner corner
    // of the box, which wider sides in the same proportion draw as far as
    // the ring turns.
    var look: Tape.Paint = .{ .background = .transparent, .border_color = color, .border_widths = widths, .radius = .{} };
    if (hasGaps(styles)) {
        look.radius = ring.radii;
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

/// The color of `side` in a border whose own color is `color`.
fn colorOf(effect: Tape.Effect, color: Color, side: contour.BoxSide) Color {
    const own = effect.border_colors orelse return color;
    return own.sides()[@backingInt(side)];
}

/// The shade of a border shape's border, or of a ring around one, that is
/// drawn in `look`, or null for a style that has none or two.
fn shadeOf(look: style.BorderStyle) ?Shade {
    return switch (look) {
        .inset => .darken,
        .outset => .lighten,
        else => null,
    };
}

/// The part of a border's width that one ring of it takes.
const Part = struct {
    from: f32 = 0,
    to: f32 = 1,

    const all = [_]Part{ .{}, .{ .to = 1.0 / 3.0 }, .{ .from = 2.0 / 3.0 }, .{ .to = 0.5 }, .{ .from = 0.5 } };

    /// The style each side draws in the ring, with the sides that draw
    /// nothing there hidden, or null where none draws.
    fn stylesOf(part: Part, styles: style.BorderStyles) ?style.BorderStyles {
        var shown = styles;
        var is_shown = false;
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            const drawn = part.styleOf(@field(styles, side));
            @field(shown, side) = drawn orelse .hidden;
            is_shown = is_shown or drawn != null;
        }
        return if (is_shown) shown else null;
    }

    /// What css-backgrounds-3 §border-style makes of `side` in the ring: a
    /// double line is two solid ones a third as wide, and a groove and a
    /// ridge are an inset and an outset half as wide each.
    fn styleOf(part: Part, side: style.BorderStyle) ?style.BorderStyle {
        const third = part.to - part.from < 0.4;
        const half = !third and part.to - part.from < 1;
        return switch (side) {
            .none, .hidden => null,
            .double => if (third) .solid else null,
            .groove => if (half) (if (part.from == 0) .inset else .outset) else null,
            .ridge => if (half) (if (part.from == 0) .outset else .inset) else null,
            else => if (third or half) null else side,
        };
    }
};

/// Paints what `element` draws of its own but its picture, its text and
/// what it holds, into segment `index`, in the order of css-backgrounds-3
/// §shadow-layers: its outer shadows, its background, its inset shadows,
/// its border and its outline.
pub fn paint(target: *scene.Scene, gpa: Allocator, system: anytype, frame: u32, tape: *Tape, segment: *Segment, index: u32, n: usize, element: *const Element) @TypeOf(system.*).Error!Painted {
    const edge = &element.edge;
    const effect = element.decor.effect;
    var painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .edge = edge };
    var painted: Painted = .{ .drawn = null, .ring = .of(edge, if (edge.outer == .box) edge.outer.box.corners.rect else .{}) };

    const more = effect.moreShadows();
    var at = more.len + 1;
    while (at > 0) {
        at -= 1;
        const cast = if (at > 0) more[at - 1] else element.decor.shadow orelse break;
        if (cast.inset or (cast.color.a == 0 and !element.has_look)) continue;
        // css-backgrounds-3 §shadow-shape: a shadow is not drawn under the
        // border box.
        const run = try painter.open(edge.outer, .{}, true, scene.everywhere);
        const record = try painter.shade(edge.outer.movedIn(.all(-cast.spread)), cast.offset, cast.color, @max(cast.blur, 0) / 2, null);
        if (at == 0) painted.shadow = record;
        painter.close(run);
    }

    const is_collapsed = if (edge.shaped) |shaped| shaped.is_collapsed else false;
    var look = element.look;
    look.radius = .{};
    if (edge.shaped == null) look.border_widths = edge.widths;
    const pictures: layers.Pictures = .{ .target = target, .atlas = &system.atlas, .decor = &element.decor, .tape = tape };
    const bleed = element.bleedOf(target.scale);
    var boxes = layers.Boxes.of(element.rect, .{}, scene.borderWidthsOf(element.look.border_widths, effect.border_styles), element.insets).shrunk(bleed);
    const backgrounds: []const style.Background = if (is_collapsed) &.{} else effect.backgrounds;
    const imaged: ?style.BorderImage = if (effect.images) |images| images.border else null;
    // The box that a border shape draws stands in for the border box, which
    // only a picture reads.
    if (edge.shaped != null and (backgrounds.len != 0 or imaged != null)) {
        boxes.border = try painter.outerBox();
        boxes = boxes.shrunk(bleed);
    }
    if (element.has_look or (!is_collapsed and (element.look.background.a != 0 or element.decor.gradient != null))) {
        var quad: scene.EffectQuad = .contoured(effect, element.insets, target.scale);
        const clip: style.paint.BoxEdge = if (backgrounds.len != 0) attached_layers.boxOf(tape, @intCast(n), backgrounds[backgrounds.len - 1]) else .border_box;
        quad.is_color_apart = backgrounds.len != 0 and attached_layers.scrollsColor(tape, @intCast(n), backgrounds[backgrounds.len - 1]);
        const side, const rect = element.backgroundOf(clip, bleed);
        const cutting: Rect = if (is_collapsed) .{} else rect;
        const run = if (edge.shaped != null and element.decor.gradient != null)
            try painter.openAround(side, scene.hull(side.bounds(), element.rect), cutting)
        else
            try painter.open(side, .{}, false, cutting);
        painted.quad = @intCast(segment.records.items.len);
        const held = if (edge.shaped == null) element.rect else run.rect;
        try painter.append(backgroundQuad(quad, element.rect, held, edge.shaped != null, look, element.decor.gradient));
        painter.close(run);
    }
    if (backgrounds.len != 0) switch (scene.LayerPaint.of(backgrounds)) {
        .plain, .attached => {
            var attached: attached_layers.Element = .{ .target = target, .tape = tape, .segment = segment, .index = index, .node = @intCast(n), .pictures = pictures, .boxes = boxes };
            var i = backgrounds.len;
            while (i > 0) {
                i -= 1;
                var layer = backgrounds[i];
                const side, const rect = element.backgroundOf(attached_layers.boxOf(tape, @intCast(n), layer), bleed);
                const run = try painter.open(side, .{}, false, rect);
                if (edge.shaped != null and layer.attachment != .local and !layer.clip.isShape()) {
                    // The run cuts the layer, which may reach out of the
                    // box that it is clipped to.
                    layer.clip = .border_box;
                    attached.boxes.border_clip = run.rect;
                }
                if (i == backgrounds.len - 1 and attached_layers.scrollsColor(tape, @intCast(n), layer)) {
                    if (try attached_layers.appendColor(gpa, attached, layer, look.background)) |drawn| painter.reach(drawn);
                }
                if (try attached_layers.appendLayer(gpa, attached, layer)) |drawn| painter.reach(drawn);
                painter.close(run);
            }
        },
        .clipped_to_text, .clipped_and_blended => {
            // The border's area ends at the edge, which would cut the pixels
            // on it twice.
            const is_area = for (backgrounds) |layer| {
                if (layer.clip != .border_area) break false;
            } else true;
            const run: ?Painter.Run = if (is_area) null else try painter.open(edge.outer, .{}, false, scene.everywhere);
            if (try scene.appendClippedToText(target, gpa, system, frame, tape, segment, index, n, pictures, boxes, backgrounds, element.rect, look, effect.border_styles, &painter)) |rect| painter.reach(rect);
            if (run) |opened| painter.close(opened);
        },
        .blended => {
            const run = try painter.open(edge.outer.movedIn(.all(bleed)), .{}, false, scene.everywhere);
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
        // A blur fills more than the box, whose sides end it too.
        const is_box = edge.inner == .box;
        const run = if (is_box)
            try painter.openAround(edge.inner, grown(edge.inner.bounds(), 3 * deviation), scene.everywhere)
        else
            try painter.open(edge.inner, .{}, false, scene.everywhere);
        const hole = if (is_box) run.rect else grown(run.rect, 3 * deviation);
        const record = try painter.shade(edge.inner.movedIn(.all(cast.spread)), cast.offset, cast.color, deviation, hole);
        if (at == 0) painted.shadow = record;
        painter.close(run);
    }

    const is_imaged = if (imaged) |image| border_image.isReady(pictures, image) else false;
    if (is_imaged) {
        if (try border_image.append(gpa, &segment.records, pictures, boxes, imaged.?)) |rect| painter.reach(rect);
    } else if (Ring.hasBorder(edge) and (element.has_look or scene.hasColor(look.border_color, effect.border_colors))) {
        painted.sides, painted.sides_len = if (edge.shaped) |*shaped|
            try painter.shapedBorder(shaped, effect, look.border_color)
        else
            try painter.border(edge.outer, edge.widths, effect, look.border_color);
        if (edge.shaped) |shaped| if (painted.sides != Traces.none) {
            painted.ring.box = segment.records.items[painted.sides].rect;
            painted.ring.shade = shadeOf(shaped.styleIn(effect.border_styles));
        };
    }
    if (effect.outline) |outline| if (outline.width > 0 and !outline.style.isNone() and outline.color.a != 0) try painter.outlineAround(outline);
    painted.drawn = painter.drawn;
    return painted;
}

/// Whether `outline` around `edge` is drawn apart from the box that has its
/// corners: dashes run along what is not straight, one quad has not every
/// two edges, and around a border shape, which has no sides, each ring has
/// one shade.
pub fn isOutlineApart(edge: *const contour.Edge, outline: style.Outline) bool {
    return switch (outline.style) {
        .none, .hidden => false,
        .dashed, .dotted => edge.shaped != null or !edge.outer.box.corners.isSquare(),
        .solid, .double => edge.outer == .box and !isQuad(&edge.outer.box.corners, outline),
        .groove, .ridge, .inset, .outset => edge.shaped != null or !isQuad(&edge.outer.box.corners, outline),
    };
}

/// Whether one quad draws `outline` around the box of `corners`. The radii
/// inside a quad's border are those outside less its width, and a corner
/// smaller than its distance grows by less than that.
fn isQuad(corners: *const contour.Corners, outline: style.Outline) bool {
    const radii = corners.plain() orelse return false;
    if (std.meta.eql(radii, .{})) return true;
    const reach = outline.reach(.{ .w = corners.rect.w, .h = corners.rect.h });
    const out = @max(reach.w, reach.h);
    const outer = scene.grownCorners(radii, corners.rect, out);
    const inner = scene.grownCorners(radii, corners.rect, out - outline.width);
    inline for (@typeInfo(geometry.Corners).@"struct".field_names) |name| {
        if (@field(inner, name) - @max(@field(outer, name) - outline.width, 0) > max_corner_error) return false;
    }
    return true;
}

/// How far in logical pixels a quad's inner radius may fall short.
const max_corner_error = 0.125;

/// Draws `outline` around `edge` and returns a rectangle that holds it, or
/// null when it shows nothing.
pub fn paintOutline(target: *scene.Scene, gpa: Allocator, segment: *Segment, index: u32, edge: *const contour.Edge, outline: style.Outline) Allocator.Error!?Rect {
    if (!(outline.width > 0) or outline.color.a == 0) return null;
    var painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .edge = edge };
    try painter.outlineAround(outline);
    return painter.drawn;
}

/// The record that fills the background of the element at `rect` with the
/// color of `look`, or with `gradient`, in a run whose edge `held` holds. A
/// border shape may reach out of the element, which a gradient then repeats
/// in (css-backgrounds-3 §background-repeat).
pub fn backgroundQuad(quad: scene.EffectQuad, rect: Rect, held: Rect, is_shaped: bool, look: Tape.Paint, gradient: ?style.Gradient) Record {
    var square = look;
    square.radius = .{};
    if (!is_shaped) return quad.record(rect, square, gradient);
    if (gradient == null) {
        var record = quad.record(held, square, null);
        record.rect = held;
        return record;
    }
    const box = scene.hull(held, rect);
    const tile = inside(rect, scene.borderWidthsOf(look.border_widths, quad.border_styles));
    square.border_widths = .{
        .top = tile.y - box.y,
        .right = box.x + box.w - tile.x - tile.w,
        .bottom = box.y + box.h - tile.y - tile.h,
        .left = tile.x - box.x,
    };
    return quad.record(box, square, gradient);
}

/// Opens a run cut by the edge of the content box of `element`, for the
/// picture it draws, and returns it for `closeRun`.
pub fn openContent(target: *scene.Scene, gpa: Allocator, segment: *Segment, index: u32, element: *const Element) Allocator.Error!u32 {
    var painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .edge = &element.edge };
    const run = if (element.edge.shaped == null)
        try painter.open(element.content(), .{}, false, element.contentRect())
    else
        try painter.openAround(element.content(), element.contentRect(), element.contentRect());
    return run.index;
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
        const effect = tape.decors.items[tape.decorOf(cell).?].effect;
        const widths = scene.borderWidthsOf(tape.nodes.items(.paint)[cell].border_widths, effect.border_styles);
        const edge = edgeOf(tape, cell, effect.images.?.contour.?, widths);
        const side = edge.underCell();
        if (side == .box) if (side.box.corners.plain()) |radii| return .{ .rect = side.box.corners.rect, .radii = radii };
        var painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .edge = &edge };
        const run = try painter.open(side, .{}, false, scene.everywhere);
        return .{ .rect = run.rect, .radii = .{}, .run = run.index };
    }

    pub fn close(under: Under, target: *const scene.Scene, segment: *Segment) void {
        if (under.run) |run| closeRun(target, segment, run);
    }
};

/// Draws the backdrop filter of the element at `rect` inside its outer
/// edge, faded by `alpha`, in a group that holds nothing else.
pub fn paintBackdrop(target: *scene.Scene, gpa: Allocator, segment: *Segment, index: u32, edge: *const contour.Edge, rect: Rect, filters: []const style.Filter, alpha: f32) Allocator.Error!void {
    var painter: Painter = .{ .target = target, .gpa = gpa, .segment = segment, .index = index, .edge = edge };
    const groups = &target.effects.items[index].groups;
    const box = if (edge.shaped == null) rect else try painter.outerBox();
    try groups.append(gpa, .{ .box = box, .radii = .{}, .backdrop_filter = filters, .alpha = alpha });
    const group: u32 = @intCast(groups.items.len - 1);
    const run = try painter.open(edge.outer, .{}, false, scene.everywhere);
    try painter.append(.group(group, box, .open));
    try painter.append(.group(group, box, .close));
    painter.close(run);
}

/// Ends `run` of `segment`, which a `Painter` or `openContent` opened.
pub fn closeRun(target: *const scene.Scene, segment: *Segment, run: u32) void {
    if (segment.planes_of != scene.Plane.none) {
        const runs = target.spatial.items[segment.planes_of].runs.items;
        runs[run].end = @intCast(segment.records.items.len);
        runs[run].end_child = @intCast(segment.children.items.len);
        runs[run].end_run = @intCast(runs.len);
        return;
    }
    const opened = &segment.clips.items[run];
    opened.end = @intCast(segment.records.items.len);
    opened.end_child = @intCast(segment.children.items.len);
    opened.end_clip = @intCast(segment.clips.items.len);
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

fn shareOf(widths: Edges, share: f32) Edges {
    return .{ .top = widths.top * share, .right = widths.right * share, .bottom = widths.bottom * share, .left = widths.left * share };
}

/// `rect` moved in by `insets`.
pub fn inside(rect: Rect, insets: Edges) Rect {
    return .{
        .x = rect.x + insets.left,
        .y = rect.y + insets.top,
        .w = @max(rect.w - insets.left - insets.right, 0),
        .h = @max(rect.h - insets.top - insets.bottom, 0),
    };
}

fn grown(rect: Rect, by: f32) Rect {
    return .{ .x = rect.x - by, .y = rect.y - by, .w = rect.w + 2 * by, .h = rect.h + 2 * by };
}

fn isOneColor(by_side: style.BorderColors) bool {
    const sides = by_side.sides();
    for (sides[1..]) |side| if (!std.meta.eql(side, sides[0])) return false;
    return true;
}

fn hasGaps(styles: style.BorderStyles) bool {
    inline for (.{ styles.top, styles.right, styles.bottom, styles.left }) |side| {
        if (side == .dashed or side == .dotted) return true;
    }
    return false;
}
