//! Where the lines in the gaps of a container of `grid-lanes` start and end
//! (css-gaps-1 §3.1): before each item of a track but the first, and between
//! two tracks, where those gaps and the items across both tracks break them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css_gaps = @import("gaps.zig");
const css_grid = @import("grid.zig");
const css_grid_lanes = @import("grid_lanes.zig");
const gap_rules = @import("../style.zig").gap_rules;
const Axis = gap_rules.Axis;
const End = css_gaps.End;
const Finder = css_gaps.Finder;
const Slice = css_gaps.Slice;

/// An item in one of its tracks, from the start of the content box.
pub const Spot = struct {
    track: u32,
    /// Which item of the container it is, in the order of the document, and how
    /// many items of the track start before it.
    item: u32,
    place: u32 = 0,
    /// Where its margin box starts and ends before its self-alignment, and
    /// after.
    range: [2]f32,
    aligned: [2]f32,
    /// Where its border box does after it.
    edges: [2]f32,
    /// Whether it goes on in the next track.
    is_across: bool,
    /// Whether it reaches into the track once it is aligned across.
    is_inside: bool,

    fn isBefore(_: void, a: Spot, b: Spot) bool {
        return if (a.track != b.track) a.track < b.track else a.range[0] < b.range[0];
    }

    /// What an item across two tracks takes of the gap between them: its margin
    /// box with a gap of `gap` on each side, and its own box, which negative
    /// margins leave outside of that.
    fn crossed(spot: *const Spot, gap: f32) [2]f32 {
        return .{ @min(spot.aligned[0] - gap, spot.edges[0]), @max(spot.aligned[1] + gap, spot.edges[1]) };
    }
};

/// What layout notes of a container of lanes, beside its tracks.
pub const Noted = struct {
    /// The axis of the lines before the items of a track.
    axis: ?Axis = null,
    gap: f32 = 0,
    /// Where the items stack, from the start of the content box.
    range: [2]f32 = .{ 0, 0 },
    /// Whether the items stack from the end, and whether they take the last
    /// tracks first, which is where the lines take their values from
    /// (§3.6).
    is_fill_reversed: bool = false,
    is_track_reversed: bool = false,
    track_count: usize = 0,
    /// The items of each track after those of the track before, from the start
    /// of the stacking axis on.
    spots: std.ArrayList(Spot) = .empty,

    pub fn deinit(noted: *Noted, gpa: Allocator) void {
        noted.spots.deinit(gpa);
        noted.* = undefined;
    }

    /// Notes the items of the grid that `layout` lays out for `root`, whose
    /// container stacks them along `axis`. Its content box starts at `base`
    /// along each axis of `layout`, its tracks start and end where `tracks`
    /// says, and `ordinals` has for each how many before it did not collapse.
    pub fn note(noted: *Noted, gpa: Allocator, layout: *const css_grid.Layout, items: []const css_grid.Item, axis: Axis, base: [2]f32, tracks: []const [2]f32, ordinals: []const u32) Allocator.Error!void {
        const stacking = layout.stack.axis.?;
        const index = @backingInt(stacking);
        const is_turned = layout.is_reversed[index];
        noted.axis = axis;
        noted.gap = layout.gap[index];
        noted.is_fill_reversed = layout.stack.is_reversed != is_turned;
        noted.is_track_reversed = layout.stack.is_track_reversed;
        noted.range = flowEdges(layout, stacking, layout.stack.reach);
        noted.track_count = tracks.len;
        noted.spots.clearRetainingCapacity();
        var item: u32 = 0;
        for (layout.view, 0..) |*placed, number| {
            if (!layout.owns(placed)) continue;
            defer item += 1;
            const run = layout.itemTracks(stacking.other(), number);
            const range = css_grid_lanes.rangeOf(layout, number);
            const margin = &items[layout.base + number].margin;
            const start = placed.offset[index] - base[index];
            const end = start + placed.size[index];
            const margins = .{ margin.start(stacking).resolve(placed.area[0]) orelse 0, margin.end(stacking).resolve(placed.area[0]) orelse 0 };
            const other = @backingInt(stacking.other());
            const beside = placed.offset[other] - base[other];
            const across = flowEdges(layout, stacking.other(), .{ beside, beside + placed.size[other] });
            const first, const last = .{ ordinals[run.start], ordinals[run.end] };
            for (first..last) |track| try noted.spots.append(gpa, .{
                .track = @intCast(track),
                .item = item,
                .range = flowEdges(layout, stacking, range),
                .aligned = flowEdges(layout, stacking, .{ start - margins[0], end + margins[1] }),
                .edges = flowEdges(layout, stacking, .{ start, end }),
                .is_across = track + 1 < last,
                .is_inside = across[0] < tracks[track][1] and tracks[track][0] < across[1],
            });
        }
        const spots = noted.spots.items;
        std.sort.pdq(Spot, spots, {}, Spot.isBefore);
        for (spots, 0..) |*spot, i| spot.place = if (i != 0 and spots[i - 1].track == spot.track) spots[i - 1].place + 1 else 0;
    }

    /// `edges` from where the text of the container starts along `axis`.
    fn flowEdges(layout: *const css_grid.Layout, axis: css_grid.Axis, edges: [2]f32) [2]f32 {
        const index = @backingInt(axis);
        return if (layout.is_reversed[index]) .{ layout.size[index] - edges[1], layout.size[index] - edges[0] } else edges;
    }

    /// The items as they stand in `slice` of the container, whose item `i` goes
    /// through its columns as `bands[i]`, and where they stack there. It writes
    /// them to the scratch of `finder`.
    fn cut(noted: *const Noted, finder: *const Finder, bands: []const css_gaps.Band, slice: *const Slice) Allocator.Error!View {
        const spots = &finder.scratch.spots;
        spots.clearRetainingCapacity();
        for (noted.spots.items) |spot| {
            if (spot.item >= bands.len) continue;
            const band = &bands[spot.item];
            const edges = band.edgesIn(slice) orelse continue;
            var moved = spot;
            inline for (.{ "range", "aligned", "edges" }) |name| {
                const own = &@field(moved, name);
                own[0] = if (band.first == slice.column) own[0] - band.natural[0] + edges[0] else 0;
                own[1] = if (band.last == slice.column) own[1] - band.natural[1] + edges[1] else slice.height;
            }
            try spots.append(finder.gpa, moved);
        }
        var is_first = true;
        var is_last = true;
        for (bands) |*band| {
            if (band.first < slice.column) is_first = false;
            if (band.last > slice.column) is_last = false;
        }
        var range: [2]f32 = .{ slice.height, 0 };
        for (spots.items) |*spot| range = .{ @min(range[0], spot.range[0]), @max(range[1], spot.range[1]) };
        if (!is_first) range[0] = 0;
        if (!is_last) range[1] = slice.height;
        return .{ .finder = finder, .noted = noted, .spots = spots.items, .range = range };
    }
};

/// The items of `track` among `spots`.
fn itemsOf(spots: []const Spot, track: usize) []const Spot {
    return spots[std.sort.lowerBound(Spot, spots, track, compareTrack)..std.sort.upperBound(Spot, spots, track, compareTrack)];
}

fn compareTrack(track: usize, spot: Spot) std.math.Order {
    return std.math.order(track, spot.track);
}

/// What stands of a container in one part of it, or in the whole.
const View = struct {
    finder: *const Finder,
    noted: *const Noted,
    /// Its tracks there, from track `first` of the container on.
    tracks: []const [2]f32 = &.{},
    first: usize = 0,
    spots: []const Spot,
    /// Where the items stack there.
    range: [2]f32,

    /// Track `track` of those that stand there.
    fn laneOf(view: *const View, track: usize) Lane {
        const is_reversed = view.noted.is_fill_reversed;
        const items = itemsOf(view.spots, view.first + track);
        const all = itemsOf(view.noted.spots.items, view.first + track);
        if (items.len == 0) return .{ .view = view, .items = items, .gaps = items, .count = 0 };
        // An item under one of another track has a gap before it in each of its
        // own, and the first where the items stack has none. A break takes the
        // gap before the item that it moves.
        const leads = leadsIn(all, view.noted.range, is_reversed);
        const is_led = leadsIn(items, view.range, is_reversed) and (leads or items[if (is_reversed) items.len - 1 else 0].place != if (is_reversed) all.len - 1 else 0);
        const skipped = @intFromBool(!is_led);
        return .{
            .view = view,
            .items = items,
            .gaps = if (is_reversed) items[0 .. items.len - skipped] else items[skipped..],
            .count = @intCast(all.len - @intFromBool(!leads)),
        };
    }

    /// Whether the item that `items` start with stands off the start of `range`.
    fn leadsIn(items: []const Spot, range: [2]f32, is_reversed: bool) bool {
        return if (is_reversed) items[items.len - 1].range[1] < range[1] else items[0].range[0] > range[0];
    }

    /// Which gap between tracks the one after track `track` is from where
    /// placement starts.
    fn trackGap(view: *const View, track: usize) u32 {
        const gap = view.first + track;
        return @intCast(if (view.noted.is_track_reversed) view.noted.track_count - 2 - gap else gap);
    }
};

/// A track with its items and the gaps before them (css-grid-3 §gutters).
const Lane = struct {
    view: *const View,
    items: []const Spot,
    /// Those of them with a gap before them.
    gaps: []const Spot,
    /// How many gaps the track has in the whole container.
    count: u32,

    /// Gap `at` from the start of the stacking axis.
    fn gapAt(lane: *const Lane, at: usize) [2]f32 {
        const noted = lane.view.noted;
        const range = &lane.gaps[at].range;
        return if (noted.is_fill_reversed) .{ range[1], range[1] + noted.gap } else .{ range[0] - noted.gap, range[0] };
    }

    /// Which gap of its track that is from where the items stack.
    fn indexOf(lane: *const Lane, at: usize) u32 {
        const noted = lane.view.noted;
        const place = lane.gaps[at].place;
        const all: u32 = @intCast(itemsOf(noted.spots.items, lane.gaps[at].track).len);
        return if (noted.is_fill_reversed) lane.count - 1 - place else place - (all - lane.count);
    }
};

/// Finds the lines of the container of `finder`, or those in `slice` of it,
/// whose tracks from `first` on start and end there where `tracks` says.
pub noinline fn find(finder: *const Finder, noted: *const Noted, tracks: []const [2]f32, first: usize, bands: []const css_gaps.Band, slice: ?*const Slice) Allocator.Error!void {
    const axis = noted.axis.?;
    var view: View = .{ .finder = finder, .noted = noted, .spots = noted.spots.items, .range = noted.range };
    // Where the items stack across the columns, only the tracks break.
    if (axis == .row) if (slice) |part| {
        view = try noted.cut(finder, bands, part);
        if (view.spots.len == 0) return;
    };
    view.tracks = tracks;
    view.first = first;
    if (finder.rules.of(axis.other()).isShown()) for (0..tracks.len -| 1) |track| try betweenTracks(&view, track);
    if (finder.rules.of(axis).isShown()) for (0..tracks.len) |track| try inTrack(&view, track);
}

/// Appends the lines before the items of `track`, each within the track.
fn inTrack(view: *const View, track: usize) Allocator.Error!void {
    const finder = view.finder;
    const tracks = view.tracks;
    const axis = view.noted.axis.?;
    const lane = view.laneOf(track);
    const across = finder.rules.of(axis.other());
    const count: u32 = @intCast(view.noted.track_count - 1);
    const parts = &finder.scratch.parts;
    for (0..lane.gaps.len) |at| {
        parts.clearRetainingCapacity();
        try parts.append(finder.gpa, .{
            .start = if (track == 0) .{ .at = tracks[0][0] } else .{
                .at = tracks[track][0],
                .crossing = tracks[track][0] - tracks[track - 1][1],
                .line = across.widthAt(view.trackGap(track - 1), count, finder.scale),
            },
            .end = if (track + 1 == tracks.len) .{ .at = tracks[track][1] } else .{
                .at = tracks[track][1],
                .crossing = tracks[track + 1][0] - tracks[track][1],
                .line = across.widthAt(view.trackGap(track), count, finder.scale),
            },
        });
        try finder.scratch.join(finder.gpa, finder.rules.of(axis), .none, .kept, .{
            .axis = axis,
            .across = lane.gapAt(at),
            .along = undefined,
            .index = lane.indexOf(at),
            .count = lane.count,
            .frame = finder.frame(),
        });
    }
}

/// Appends the lines in the gap between `track` and the next.
fn betweenTracks(view: *const View, track: usize) Allocator.Error!void {
    const finder = view.finder;
    const axis = view.noted.axis.?.other();
    const rule = finder.rules.of(axis);
    const sides: [2]Lane = .{ view.laneOf(track), view.laneOf(track + 1) };
    const parts = &finder.scratch.parts;
    parts.clearRetainingCapacity();
    var next: [2]usize = .{ 0, 0 };
    var start: End = .{ .at = view.range[0] };
    while (nextCrossing(view, &sides, &next)) |crossing| {
        var end = crossing;
        end.at = crossing.at - crossing.crossing;
        try appendParts(view, &sides, start, end);
        // An item across both tracks that lies in the crossing leaves no part
        // to hold it.
        for (sides[0].items) |*spot| {
            if (!spot.is_across or spot.aligned[0] < end.at or crossing.at < spot.aligned[1]) continue;
            try parts.append(finder.gpa, .{ .start = crossing, .end = crossing, .is_crossed = true });
            break;
        }
        start = crossing;
    }
    try appendParts(view, &sides, start, .{ .at = view.range[1] });
    try finder.scratch.join(finder.gpa, rule, rule.breaks, .kept, .{
        .axis = axis,
        .across = .{ view.tracks[track][1], view.tracks[track + 1][0] },
        .along = undefined,
        .index = view.trackGap(track),
        .count = @intCast(view.noted.track_count - 1),
        .frame = finder.frame(),
    });
}

/// The end of the next stretch where a gap of either track meets the gap between
/// them, and how long that is, or null after the last (§3.1.1).
fn nextCrossing(view: *const View, sides: *const [2]Lane, next: *[2]usize) ?End {
    const rule = view.finder.rules.of(view.noted.axis.?);
    var found: ?[2]f32 = null;
    var width: f32 = 0;
    while (true) {
        var first: ?usize = null;
        for (sides, next, 0..) |*lane, at, side| {
            if (at >= lane.gaps.len) continue;
            if (first == null or lane.gapAt(at)[0] < sides[first.?].gapAt(next[first.?])[0]) first = side;
        }
        const side = first orelse break;
        const lane = &sides[side];
        const gap = lane.gapAt(next[side]);
        if (found) |*edges| {
            if (gap[0] > edges[1]) break;
            edges[1] = @max(edges[1], gap[1]);
        } else found = gap;
        width = @max(width, rule.widthAt(lane.indexOf(next[side]), lane.count, view.finder.scale));
        next[side] += 1;
    }
    const edges = found orelse return null;
    return .{ .at = edges[1], .crossing = edges[1] - edges[0], .line = width };
}

/// Appends what lies between two crossings, cut where an item across both tracks
/// starts and ends with the gaps around it, and where the items beside it leave
/// it out of sight (§3.1.1, §3.4).
fn appendParts(view: *const View, sides: *const [2]Lane, start: End, end: End) Allocator.Error!void {
    const finder = view.finder;
    const noted = view.noted;
    const parts = &finder.scratch.parts;
    const visibility = finder.rules.of(noted.axis.?.other()).visibility;
    var from = start;
    while (true) {
        // Up to where the next change is.
        var to = end.at;
        const at = from.at;
        for (sides, 0..) |*lane, side| for (lane.items) |*spot| {
            if (side == 0 and spot.is_across) {
                for (spot.crossed(noted.gap)) |edge| if (edge > at) {
                    to = @min(to, edge);
                };
            } else if (visibility == .between and !spot.is_across) for (spot.edges) |edge| if (edge > at) {
                to = @min(to, edge);
            };
        };
        const is_last = to >= end.at;
        const middle = (at + to) / 2;
        var is_crossed = false;
        var is_beside: [2]bool = .{ false, false };
        for (sides, &is_beside, 0..) |*lane, *beside, side| for (lane.items) |*spot| {
            if (side == 0 and spot.is_across) {
                const crossed = spot.crossed(noted.gap);
                if (crossed[0] <= middle and middle <= crossed[1]) is_crossed = true;
            }
            if (spot.is_inside and @max(spot.edges[0], at) < @min(spot.edges[1], to)) beside.* = true;
        };
        try parts.append(finder.gpa, .{
            .start = from,
            .end = if (is_last) end else .{ .at = to },
            .is_crossed = is_crossed,
            .is_shown = switch (visibility) {
                .all, .normal => true,
                .around => is_beside[0] or is_beside[1],
                .between => is_beside[0] and is_beside[1],
            },
            .is_joined = from.at != start.at,
        });
        if (is_last) return;
        from = .{ .at = to };
    }
}
