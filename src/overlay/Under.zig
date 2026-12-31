//! What shows through a pop-up whose element has a `backdrop-filter`. A
//! pop-up's surface holds nothing behind the element, and the system shows
//! the window under it as it is. So the pop-up first draws what the window shows
//! there, filtered, and cut and faded as the element is.

const Under = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const style = @import("../style.zig");
const Core = @import("../Window.zig");
const Layer = @import("Layer.zig");
const PlaneGroups = @import("../scene/PlaneGroups.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Record = scenes.Record;
const Scene = scenes.Scene;

/// The segment that holds the marks of the groups around what the window
/// shows, which the window's scene keeps, or `none`.
segment: u32 = none,
/// The records that the next `compose` writes, kept for their capacity.
records: std.ArrayList(Record) = .empty,
/// What filters the window past one of its edges and past a corner, which the
/// groups point at.
edge_filters: [2]std.ArrayList(style.Filter) = @splat(.empty),

pub const empty: Under = .{};

pub const none = std.math.maxInt(u32);

/// A blur leaves half of the alpha at the edge of what it reads, and a quarter
/// at a corner. These make up for it.
const edge_matrices = [2]style.paint.ColorMatrix{ alphaTimes(2), alphaTimes(4) };

fn alphaTimes(factor: f32) style.paint.ColorMatrix {
    return .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, factor, 0 } };
}

/// The `backdrop-filter` of a pop-up's element.
pub const Backdrop = struct {
    /// The group that holds it, in the window's scene.
    group: *scenes.Group,
    /// The curve record of the contour that cuts the group, which its segment
    /// has, or null where the radii of the group do.
    curve: ?Record,

    /// The one of `open`, which top run `run` of its view's segment draws, or
    /// null when it has none. Null too where an effect draws the element and
    /// its backdrop as one, and where a plane holds the element.
    pub fn of(core: *const Core, open: Layer.Open, run: u32) ?Backdrop {
        const tape = &core.views.items(.tape)[open.view];
        const decor = tape.decorOf(open.node) orelse return null;
        if (tape.decors.items[decor].effect.backdrop_filter.len == 0) return null;
        const segment = core.views.items(.segment)[open.view];
        if (segment >= core.scene.effects.items.len) return null;
        const view = &core.scene.segments.items[segment];
        // A paint that failed may have left the run out.
        if (run >= view.clips.items.len) return null;
        const drawn = view.clips.items[run];
        // The element is the first that the run draws.
        for (view.records.items[drawn.first..drawn.end], drawn.first..) |record, at| {
            const mark = record.groupOf() orelse continue;
            const group = &core.scene.effects.items[segment].groups.items[mark.index];
            if (group.backdrop_filter.len == 0 or group.holdsBackdrop()) return null;
            const is_contoured = group.node == null and at != drawn.first and view.records.items[at - 1].isCurve();
            return .{ .group = group, .curve = if (is_contoured) view.records.items[at - 1] else null };
        }
        return null;
    }
};

pub fn deinit(under: *Under, gpa: Allocator) void {
    under.records.deinit(gpa);
    for (&under.edge_filters) |*filters| filters.deinit(gpa);
    under.* = undefined;
}

/// Puts what `window` shows under a pop-up at `at` before all that `drawn`
/// draws, the pop-up's scene, which shares the segments of `window` and holds
/// no item yet. `top` is where the pop-up shows its element. Returns whether the
/// window shows anything there.
pub fn compose(under: *Under, gpa: Allocator, window: *const Scene, drawn: *Scene, backdrop: Backdrop, top: scenes.Top, at: Point) Allocator.Error!bool {
    const group = backdrop.group;
    const origin = window.segments.items[top.segment].clips.items[top.run].origin;
    const offset: Point = .{ .x = top.offset.x + origin.x, .y = top.offset.y + origin.y };
    const shown: Rect = .{ .x = -at.x - offset.x, .y = -at.y - offset.y, .w = window.viewport.w, .h = window.viewport.h };
    const inside = scenes.intersect(group.box, shown);
    if (inside.w == 0 or inside.h == 0) return false;

    const groups = &drawn.effects.items[under.segment].groups;
    groups.clearRetainingCapacity();
    under.records.clearRetainingCapacity();
    try groups.append(gpa, .{ .box = group.box, .radii = .{}, .clip_path = group.clip_path, .alpha = group.alpha });
    try under.records.append(gpa, .group(0, group.box, .open));
    try under.records.append(gpa, .quad(.{ .rect = inside, .background = window.background }));
    const after = under.records.items.len;
    try under.appendFilters(gpa, groups, group, shown, window.filters);
    try under.records.append(gpa, .group(0, group.box, .close));
    try under.keep(gpa, drawn, group.box);

    const last: u32 = @intCast(under.records.items.len - 1);
    const whole: Rect = .{ .w = drawn.viewport.w, .h = drawn.viewport.h };
    const count = window.placements.items.len;
    try drawn.placements.ensureUnusedCapacity(gpa, count + 2);
    try drawn.placement_curves.ensureUnusedCapacity(gpa, count + 2);
    try drawn.curves.ensureUnusedCapacity(gpa, window.curves.items.len + 1);
    try drawn.items.ensureUnusedCapacity(gpa, window.items.items.len + 4);
    // The curve cuts what the outer group composites, and nothing inside it.
    const curve = scenes.appendCurve(drawn, top.segment, backdrop.curve orelse .quad(.{ .rect = group.box, .corner_radii = group.radii }), offset, scenes.Curve.none);
    for ([_]u32{ curve, scenes.Curve.none }) |cutting| {
        drawn.placements.appendAssumeCapacity(.{ .offset = offset, .clip = whole, .opacity = 1 });
        drawn.placement_curves.appendAssumeCapacity(cutting);
    }
    const first_curve = curve + 1;
    for (window.curves.items) |cutting| {
        var moved = cutting;
        moved.rect.x -= at.x;
        moved.rect.y -= at.y;
        if (moved.parent != scenes.Curve.none) moved.parent += first_curve;
        drawn.curves.appendAssumeCapacity(moved);
    }
    // The filter reads nothing past the element, and the surface may reach there.
    const read: Rect = .{ .x = offset.x + group.box.x, .y = offset.y + group.box.y, .w = group.box.w, .h = group.box.h };
    for (window.placements.items, 0..) |placement, index| {
        var moved = placement;
        moved.offset = .{ .x = placement.offset.x - at.x, .y = placement.offset.y - at.y };
        moved.clip.x -= at.x;
        moved.clip.y -= at.y;
        drawn.placements.appendAssumeCapacity(moved);
        const cutting = window.curveOf(@intCast(index));
        drawn.placement_curves.appendAssumeCapacity(if (cutting == scenes.Curve.none) cutting else cutting + first_curve);
    }
    drawn.items.appendAssumeCapacity(.{ .segment = under.segment, .first = 0, .len = 1, .placement = 0 });
    drawn.items.appendAssumeCapacity(.{ .segment = under.segment, .first = 1, .len = 1, .placement = 1 });
    var open_groups: usize = 0;
    for (window.items.items) |item| {
        if (PlaneGroups.hasGroups(window, item.segment)) {
            for (window.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
                const mark = record.groupOf() orelse continue;
                switch (mark.part) {
                    .open => open_groups += 1,
                    .mask => {},
                    .close => open_groups -= 1,
                }
            }
        } else if (open_groups == 0 and !shows(window, item, .{ .x = at.x + read.x, .y = at.y + read.y, .w = read.w, .h = read.h })) {
            continue;
        } else if (open_groups == 0) {
            // A group of the window's reads past what shows of it.
            const clip = &drawn.placements.items[item.placement + 2].clip;
            clip.* = scenes.intersect(clip.*, read);
        }
        drawn.items.appendAssumeCapacity(.{ .segment = item.segment, .first = item.first, .len = item.len, .placement = item.placement + 2 });
    }
    drawn.items.appendAssumeCapacity(.{ .segment = under.segment, .first = @intCast(after), .len = @intCast(last - after), .placement = 1 });
    drawn.items.appendAssumeCapacity(.{ .segment = under.segment, .first = last, .len = 1, .placement = 0 });
    return true;
}

/// Whether `item` of `scene` may show in `area`, in window coordinates.
fn shows(scene: *const Scene, item: scenes.DrawItem, area: Rect) bool {
    const placement = scene.placements.items[item.placement];
    const cut = scenes.intersect(placement.clip, area);
    if (cut.w == 0 or cut.h == 0) return false;
    const bounds = scene.segments.items[item.segment].bounds;
    // The segments that no view paints may leave them empty.
    if (!(bounds.w > 0 and bounds.h > 0)) return true;
    const reached = scenes.intersect(cut, .{ .x = placement.offset.x + bounds.x, .y = placement.offset.y + bounds.y, .w = bounds.w, .h = bounds.h });
    return reached.w > 0 and reached.h > 0;
}

/// A part of an axis: what a filter covers there, and what it reads.
const Span = struct {
    covers: [2]f32,
    reads: [2]f32,

    /// The parts before, inside and after a window that starts at `start` and is
    /// `len` long, which a blur carries `reach` past its ends.
    fn around(start: f32, len: f32, reach: f32) [3]Span {
        const end = start + len;
        return .{
            .{ .covers = .{ start - reach, start }, .reads = .{ start - reach, start + reach } },
            .{ .covers = .{ start, end }, .reads = .{ start, end } },
            .{ .covers = .{ end, end + reach }, .reads = .{ end - reach, end + reach } },
        };
    }
};

/// Filters the window, which shows at `shown`, as the filter of `element` does.
/// Inside the window that mirrors at its edges, as for an element in it. Past an
/// edge that the element crosses, the blur runs out from what it is at the edge.
fn appendFilters(under: *Under, gpa: Allocator, groups: *std.ArrayList(scenes.Group), element: *const scenes.Group, shown: Rect, elements: []const style.paint.FilterElement) Allocator.Error!void {
    const reach = style.Filter.reachOf(element.backdrop_filter, elements);
    for (&under.edge_filters, &edge_matrices) |*filters, *matrix| {
        filters.clearRetainingCapacity();
        try filters.appendSlice(gpa, element.backdrop_filter);
        try filters.append(gpa, .{ .color_matrix = matrix });
    }
    const columns = Span.around(shown.x, shown.w, reach);
    const rows = Span.around(shown.y, shown.h, reach);
    // Each reads the window before a filter covers it, so the corners come first
    // and the inside last.
    for ([_]usize{ 2, 1, 0 }) |crossed| for (columns, 0..) |column, x| for (rows, 0..) |row, y| {
        if (@as(usize, @intFromBool(x != 1)) + @intFromBool(y != 1) != crossed) continue;
        const covered = scenes.intersect(between(column.covers, row.covers), element.box);
        if (covered.w == 0 or covered.h == 0) continue;
        const index: u32 = @intCast(groups.items.len);
        try groups.append(gpa, .{
            .box = scenes.intersect(between(column.reads, row.reads), element.box),
            .radii = .{},
            .backdrop_filter = if (crossed == 0) element.backdrop_filter else under.edge_filters[crossed - 1].items,
            .clip_path = if (crossed == 0) null else .{ .box = .{ .corners = .init(covered, .{}, .{}) } },
        });
        try under.records.append(gpa, .group(index, covered, .open));
        try under.records.append(gpa, .group(index, covered, .close));
    };
}

fn between(across: [2]f32, down: [2]f32) Rect {
    return .{ .x = across[0], .y = down[0], .w = across[1] - across[0], .h = down[1] - down[0] };
}

/// Hands the records to the segment, which draws inside `bounds`. Its generation
/// moves on where they differ from those it holds.
fn keep(under: *Under, gpa: Allocator, drawn: *Scene, bounds: Rect) Allocator.Error!void {
    const segment = &drawn.segments.items[under.segment];
    segment.bounds = bounds;
    if (std.mem.eql(u8, std.mem.sliceAsBytes(segment.records.items), std.mem.sliceAsBytes(under.records.items))) return;
    segment.records.clearRetainingCapacity();
    try segment.records.appendSlice(gpa, under.records.items);
    segment.generation +%= 1;
}
