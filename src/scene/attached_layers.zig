//! The layers of a background that `background-attachment` fixes to the
//! window or to what the element scrolls (css-backgrounds-3
//! §background-attachment), each in a run of its own, so that a scroll moves
//! it, or leaves it where it stands, with no paint.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const layers = @import("layers.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const scrollable_overflow = @import("scrollable_overflow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Background = style.Background;
const Rect = geometry.Rect;
const Record = scene.Record;

/// Whether a layer of `backgrounds` is fixed to more than its element.
pub fn isAttached(backgrounds: []const Background) bool {
    for (backgrounds) |layer| {
        if (layer.attachment != .scroll) return true;
    }
    return false;
}

/// The element whose layers `append` paints.
pub const Element = struct {
    target: *scene.Scene,
    tape: *Tape,
    segment: *scene.Segment,
    /// The segment's index.
    index: u32,
    node: u32,
    pictures: layers.Pictures,
    boxes: layers.Boxes,

    /// Whether the segment takes a run here. The segment of a view's planes
    /// takes none, where css-transforms-1 §transform-rendering has a `fixed`
    /// layer scroll.
    fn takesRuns(element: Element) bool {
        if (!element.tape.isStepped()) return false;
        for (element.target.spatial.items) |spatial| {
            if (spatial.segment == element.index) return false;
        }
        return true;
    }

    /// Opens a run that `rect` and `curve` cut, whose origin is `origin`
    /// and which the scroll of the clip `source` moves.
    fn open(element: Element, gpa: Allocator, rect: Rect, curve: Record, origin: geometry.Point, source: u32) Allocator.Error!usize {
        const segment = element.segment;
        try segment.clips.ensureUnusedCapacity(gpa, 1);
        try segment.stacking.sources.ensureUnusedCapacity(gpa, 1);
        try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1);
        scene.openRun(segment, origin, rect);
        segment.stacking.sources.appendAssumeCapacity(source);
        segment.records.appendAssumeCapacity(curve);
        element.target.extras.curves = true;
        return segment.clips.items.len - 1;
    }

    fn close(element: Element, run: usize) void {
        const segment = element.segment;
        const opened = &segment.clips.items[run];
        opened.end = @intCast(segment.records.items.len);
        opened.end_child = @intCast(segment.children.items.len);
        opened.end_clip = @intCast(segment.clips.items.len);
    }
};

/// What cuts the background color of an element, whose bottom layer is `bottom`:
/// the box that the layer paints in, or a shape where the color `scrollsColor`,
/// which leaves it out of the element's quad. Out of line, as `append` is.
pub noinline fn colorBox(tape: *const Tape, node: u32, bottom: Background) style.paint.BoxEdge {
    return if (scrollsColor(tape, node, bottom)) .text else boxOf(tape, node, bottom);
}

/// The box of the element that cuts what `layer` paints.
pub fn boxOf(tape: *const Tape, node: u32, layer: Background) style.paint.BoxEdge {
    if (layer.attachment != .local or layer.clip.isShape() or tape.clipOf(node) == null) return layer.clip;
    return .padding_box;
}

/// Whether the background color of an element, whose bottom layer is `bottom`,
/// scrolls with what the element holds, so that `appendColor` paints it.
/// css-backgrounds-3 §background-color cuts it as that layer is cut.
pub fn scrollsColor(tape: *const Tape, node: u32, bottom: Background) bool {
    return mayScrollColor(bottom) and tape.clipOf(node) != null;
}

/// `scrollsColor` for an element that may clip nothing.
pub fn mayScrollColor(bottom: Background) bool {
    return bottom.attachment == .local and bottom.clip == .content_box;
}

/// `layers.append` for layers that `isAttached` finds, over `color` where that
/// `scrollsColor`. Out of line, so that an element without them does not pay
/// for its code.
pub noinline fn append(gpa: Allocator, element: Element, backgrounds: []const Background, color: geometry.Color) Allocator.Error!?Rect {
    var drawn: ?Rect = null;
    const bottom = backgrounds[backgrounds.len - 1];
    if (scrollsColor(element.tape, element.node, bottom)) drawn = try appendColor(gpa, element, bottom, color);
    var i = backgrounds.len;
    while (i > 0) {
        i -= 1;
        const painted = try appendLayer(gpa, element, backgrounds[i]) orelse continue;
        drawn = if (drawn) |inside| scene.hull(inside, painted) else painted;
    }
    return drawn;
}

/// `layers.appendLayer` for a layer of any attachment.
pub fn appendLayer(gpa: Allocator, element: Element, layer: Background) Allocator.Error!?Rect {
    return switch (layer.attachment) {
        .scroll => layers.appendLayer(gpa, &element.segment.records, element.pictures, element.boxes, layer),
        .local => appendLocal(gpa, element, layer, null),
        .fixed => appendFixed(gpa, element, layer),
    };
}

/// Appends the background color `color` of an element, where the bottom layer
/// `bottom` paints.
pub fn appendColor(gpa: Allocator, element: Element, bottom: Background, color: geometry.Color) Allocator.Error!?Rect {
    return if (color.a == 0) null else appendLocal(gpa, element, bottom, color);
}

/// Appends a layer placed and painted in the area that its element scrolls,
/// which the element's padding edge cuts, or `color` in the layer's place.
fn appendLocal(gpa: Allocator, element: Element, layer: Background, color: ?geometry.Color) Allocator.Error!?Rect {
    const boxes = element.boxes;
    const records = &element.segment.records;
    // An element that clips nothing is no scroll container, and its layer
    // scrolls with it.
    const index = element.tape.clipOf(element.node) orelse return layers.appendLayer(gpa, records, element.pictures, boxes, layer);
    const port = scene.measureClip(element.target, element.tape, index);
    const clip = &element.tape.clips.items[index];
    const placed = clip.placed(element.target.scale);
    var area = port;
    if (clip.scroll == .none) {
        const far = scrollable_overflow.farCornerInside(element.tape, index, .{ .x = port.x, .y = port.y });
        area.w = @max(area.w, far.x - port.x);
        area.h = @max(area.h, far.y - port.y);
    } else {
        area.w = clip.content.w;
        area.h = clip.content.h;
    }
    const origin = inBox(boxes, layer.origin, area);
    const is_inner = layer.clip == .content_box;
    // Where the border hides the edge of a layer that reaches under it, the
    // layer does so by a pixel, so that nothing shows through between the two.
    const under = if (layer.clip == .border_box) boxes.border_clip.x - boxes.border.x else 0;
    const cut = grown(port, under);
    const inner = boxes.radiiOf(.padding_box);
    const radii: geometry.Corners = .{
        .top_left = inner.top_left + under,
        .top_right = inner.top_right + under,
        .bottom_right = inner.bottom_right + under,
        .bottom_left = inner.bottom_left + under,
    };
    const painted = grown(inBox(boxes, layer.clip, area), under);
    if (!element.takesRuns() or (clip.scroll == .none and !is_inner)) {
        // With no run to cut it, a content box is cut as a rectangle.
        const shown = if (is_inner) scene.intersect(cut, movedBack(painted, placed)) else cut;
        const corners: geometry.Corners = if (std.meta.eql(shown, cut)) radii else .{};
        return appendPainted(gpa, element, layer, color, movedBack(origin, placed), shown, corners);
    }
    const run = try element.open(gpa, cut, .curve(cut, radii, .{}), .{ .x = -placed.x, .y = -placed.y }, index);
    defer element.close(run);
    _ = try appendPainted(gpa, element, layer, color, origin, painted, .{}) orelse return null;
    return cut;
}

/// `layers.appendPlaced`, or `color` over all of `painted`.
fn appendPainted(gpa: Allocator, element: Element, layer: Background, color: ?geometry.Color, area: Rect, painted: Rect, radii: geometry.Corners) Allocator.Error!?Rect {
    const records = &element.segment.records;
    const filled = color orelse return layers.appendPlaced(gpa, records, element.pictures, layer, area, painted, radii);
    if (!(painted.w > 0 and painted.h > 0)) return null;
    try records.append(gpa, .quad(.{ .rect = painted, .background = filled, .corner_radii = radii }));
    return painted;
}

fn movedBack(rect: Rect, by: geometry.Point) Rect {
    return .{ .x = rect.x - by.x, .y = rect.y - by.y, .w = rect.w, .h = rect.h };
}

fn grown(rect: Rect, by: f32) Rect {
    return .{ .x = rect.x - by, .y = rect.y - by, .w = rect.w + 2 * by, .h = rect.h + 2 * by };
}

/// The area that an element scrolls, less its padding for the content box.
fn inBox(boxes: layers.Boxes, which: style.paint.BoxEdge, area: Rect) Rect {
    if (which != .content_box) return area;
    const by = boxes.padding_widths;
    return .{ .x = area.x + by.left, .y = area.y + by.top, .w = @max(area.w - by.left - by.right, 0), .h = @max(area.h - by.top - by.bottom, 0) };
}

/// Appends a layer placed in the window, which the element's box cuts.
fn appendFixed(gpa: Allocator, element: Element, layer: Background) Allocator.Error!?Rect {
    const target = element.target;
    const records = &element.segment.records;
    const boxes = element.boxes;
    const cut = boxes.clipOf(layer.clip);
    const radii = boxes.radiiOf(layer.clip);
    const window: Rect = .{ .w = target.viewport.w, .h = target.viewport.h };
    if (!element.takesRuns()) return layers.appendLayer(gpa, records, element.pictures, boxes, layer);
    const positions = element.tape.positionScratch().?;
    positions.has_fixed_layer = true;
    // Outside every run of the root view, the element stands in the window's
    // own coordinates.
    if (element.index == scene.root_segment and positions.pending.items.len == 0) {
        return layers.appendPlaced(gpa, records, element.pictures, layer, window, cut, radii);
    }
    const run = try element.open(gpa, cut, .windowCurve(cut, radii), .{}, position.none);
    defer element.close(run);
    _ = try layers.appendPlaced(gpa, records, element.pictures, layer, window, window, .{}) orelse return null;
    return cut;
}
