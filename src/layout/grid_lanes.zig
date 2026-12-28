//! The layout of a container of `display: grid-lanes`, by css-grid-3
//! (https://drafts.csswg.org/css-grid-3/): its grid axis has the tracks of a
//! grid, and along its stacking axis each item goes after those before it in
//! the same tracks. A § in a comment names a section of that text by its
//! anchor.
//!
//! The functions work on the `grid.Layout` of the container, whose `stack`
//! holds what they keep. A list in it is scratch that keeps its capacity, as
//! those of `std.array_list` do.

const std = @import("std");
const css_alignment = @import("alignment.zig");
const grid = @import("grid.zig");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const Axis = grid.Axis;
const Item = grid.Item;
const Layout = grid.Layout;
const Placed = grid.Placed;
const Run = grid.Run;
const Space = grid.Space;
const Template = grid.Template;
const TrackPart = grid.TrackPart;

const inf = std.math.inf(f32);
const none = std.math.maxInt(u32);

/// What the layout of a grid keeps to stack its items.
pub const Stack = struct {
    /// The axis that the items stack along, or null in a grid.
    axis: ?Axis = null,
    lanes: std.ArrayList(Lane) = .empty,
    /// Where each item of the layout lies along the stacking axis.
    spots: std.ArrayList(Spot) = .empty,
    /// The spaces that dense packing may fill.
    holes: std.ArrayList(Hole) = .empty,
    /// The items as the tracks are sized with: each one that finds its own
    /// tracks counts in every place it could go (§track-sizing).
    copies: std.ArrayList(Placed) = .empty,
    /// The lane that the last item to find its own place ends at.
    cursor: u32 = 0,
    /// How far a lane may reach past the shortest and count as level with it.
    tolerance: f32 = 0,
    /// The size of the stacking range, from the start of the first items to
    /// the end of the last.
    extent: f32 = 0,
    /// The content box along the stacking axis that the items were stacked
    /// in, or null where it is as long as they are.
    room: ?f32 = null,
    /// Whether an item or the gap has a share of that box.
    has_share: bool = false,
    is_track_reversed: bool = false,
    is_dense: bool = false,
    /// The items whose baselines are the container's first and last, as
    /// `noteBaselines` found them where the items stack down.
    edges: [2]u32 = .{ none, none },
    /// How often an automatic repeat of tracks that their items size repeats
    /// (§intrinsic-repeat), or 0 where the template has none.
    repeats: u32 = 0,
    /// The space along the grid axis that such a repeat fills.
    fit: Space = .max_content,
    /// Whether that number changed after the items were stacked across.
    is_recounted: bool = false,
    /// The tracks that `countRepeats` sizes to find it.
    tracks: std.ArrayList(grid.Track) = .empty,

    pub fn deinit(stack: *Stack, gpa: Allocator) void {
        stack.lanes.deinit(gpa);
        stack.tracks.deinit(gpa);
        stack.spots.deinit(gpa);
        stack.holes.deinit(gpa);
        stack.copies.deinit(gpa);
        stack.* = undefined;
    }

    /// Whether placement takes the last tracks of `axis` first, which is then
    /// where `flow-start` lies.
    pub fn isTurned(stack: *const Stack, axis: Axis) bool {
        return stack.is_track_reversed and stack.axis != axis;
    }

    /// The lanes of a run of tracks, or the tracks of a run of lanes.
    fn turned(stack: *const Stack, run: Run) Run {
        if (!stack.is_track_reversed) return run;
        const count: u32 = @intCast(stack.lanes.items.len);
        return .{ .start = count - run.end, .end = count - run.start };
    }

    /// How far the longest of the lanes `run` reaches, or null where one of
    /// them takes no item.
    fn level(stack: *const Stack, run: Run) ?f32 {
        var end: f32 = 0;
        for (stack.lanes.items[run.start..run.end]) |*lane| {
            if (lane.is_closed) return null;
            end = @max(end, lane.end);
        }
        return end;
    }

    /// The lanes that an item across `span` of them takes: the first from the
    /// cursor on that are level with the shortest, or the first of all
    /// (§masonry-layout-algorithm).
    fn find(stack: *const Stack, span: u32) Run {
        const places: u32 = @intCast(stack.lanes.items.len + 1 - span);
        var least: f32 = inf;
        for (0..places) |at| {
            const end = stack.level(.from(@intCast(at), span)) orelse continue;
            least = @min(least, end);
        }
        var first: ?Run = null;
        for (0..places) |at| {
            const run: Run = .from(@intCast(at), span);
            const end = stack.level(run) orelse continue;
            if (end > least + stack.tolerance) continue;
            if (at >= stack.cursor) return run;
            if (first == null) first = run;
        }
        return first orelse .from(0, span);
    }

    /// Puts item `number`, whose margin box is `outer` long, after the items in
    /// the lanes `run`, with `gap` between.
    fn put(stack: *Stack, gpa: Allocator, number: u32, run: Run, outer: f32, gap: f32) Allocator.Error!void {
        var start: f32 = 0;
        for (stack.lanes.items[run.start..run.end]) |*lane| start = @max(start, lane.end);
        stack.spots.items[number] = .{ .start = start, .outer = outer };
        for (run.start..run.end) |at| try stack.extend(gpa, number, at, start, gap);
        stack.extent = @max(stack.extent, start + outer);
    }

    /// Ends lane `at` with item `number`, which starts at `start`.
    fn extend(stack: *Stack, gpa: Allocator, number: u32, at: usize, start: f32, gap: f32) Allocator.Error!void {
        const lane = &stack.lanes.items[at];
        if (lane.last != none) stack.spots.items[lane.last].hold(start - gap) else lane.first = number;
        if (stack.is_dense and start - gap > lane.end)
            try stack.holes.append(gpa, .{ .lane = @intCast(at), .start = lane.end, .end = start - gap, .before = lane.last });
        // §masonry-layout-algorithm has a negative size count as zero here, and
        // the tests have it take from the gap.
        lane.end = @max(lane.end, start + stack.spots.items[number].outer + gap);
        lane.last = number;
    }

    /// Where an item `outer` long goes in the lanes `run` if a space that was
    /// skipped in one of them holds it, or null.
    fn spaceIn(stack: *const Stack, run: Run, outer: f32) ?f32 {
        if (stack.level(run) == null) return null;
        var start: f32 = 0;
        while (true) {
            var next = start;
            var is_skipped = false;
            for (run.start..run.end) |at| {
                var first = @max(stack.lanes.items[at].end, start);
                var is_open = true;
                for (stack.holes.items) |*hole| {
                    const from = @max(hole.start, start);
                    if (hole.lane != at or from >= first or hole.end - from < outer - slack) continue;
                    first = from;
                    is_open = false;
                }
                if (!is_open) is_skipped = true;
                next = @max(next, first);
            }
            if (next == start) return if (is_skipped) start else null;
            start = next;
        }
    }

    /// Puts item `number` at `start` in the lanes `run`, in a space that
    /// `spaceIn` found.
    fn fill(stack: *Stack, gpa: Allocator, number: u32, run: Run, start: f32, outer: f32, gap: f32) Allocator.Error!void {
        stack.spots.items[number] = .{ .start = start, .outer = outer };
        const end = start + outer;
        for (run.start..run.end) |at| {
            const found = for (stack.holes.items, 0..) |*hole, index| {
                if (hole.lane == at and hole.start <= start and hole.end >= end - slack) break index;
            } else {
                try stack.extend(gpa, number, at, start, gap);
                continue;
            };
            const hole = stack.holes.items[found];
            stack.spots.items[number].hold(hole.end);
            if (hole.before != none) stack.spots.items[hole.before].hold(start - gap) else stack.lanes.items[at].first = number;
            _ = stack.holes.swapRemove(found);
            const rest = @max(start, end + gap);
            if (hole.end > rest) try stack.holes.append(gpa, .{ .lane = hole.lane, .start = rest, .end = hole.end, .before = number });
            if (start - gap > hole.start) try stack.holes.append(gpa, .{ .lane = hole.lane, .start = hole.start, .end = start - gap, .before = hole.before });
        }
        stack.extent = @max(stack.extent, end);
    }
};

/// What rounding may take off a space that an item just fits in.
const slack = 1e-3;

/// How far the items of one track of the grid axis reach. The lanes are
/// numbered in the order placement takes the tracks, which `track-reverse`
/// turns around.
const Lane = struct {
    /// Where the next item starts at the earliest, past the gap after the last.
    end: f32 = 0,
    first: u32 = none,
    last: u32 = none,
    /// Whether its track collapsed, and takes no item that finds its own
    /// place (§repeat-auto-fit).
    is_closed: bool = false,
};


/// Where an item lies along the stacking axis, from the side that the items
/// stack from.
const Spot = struct {
    start: f32 = 0,
    /// The length of its margin box, which may be negative.
    outer: f32 = 0,
    /// Where the gap before the next item of its lanes starts, which the item
    /// aligns up to (§masonry-align).
    limit: f32 = inf,

    fn hold(spot: *Spot, limit: f32) void {
        spot.limit = @min(spot.limit, limit);
    }
};

/// A space that an item across several lanes left before it in one of them.
const Hole = struct {
    lane: u32,
    start: f32,
    end: f32,
    /// The item before it, or `none`.
    before: u32,
};

/// Takes up what `template` declares of the lanes of a container that is no
/// subgrid, for content boxes of `spaces`, and returns `key`, the hash of what
/// placement reads, with it. Sets in `repeats` how often a repeat of tracks
/// that their items size last repeated, which `sizeTracks` counts again.
pub noinline fn prepare(layout: *Layout, template: *const Template, spaces: [2]Space, key: u64, repeats: *[2]u32) u64 {
    const stack = &layout.stack;
    const lanes = template.lanes.?;
    const axis = template.stackingAxis(.{}).?;
    stack.axis = axis;
    stack.room = spaces[@backingInt(axis)].size();
    stack.is_track_reversed = lanes.is_track_reversed;
    stack.is_dense = lanes.is_dense;
    const across = @backingInt(axis.other());
    stack.fit = spaces[across];
    if (hasContentRepeat(template.tracks(axis.other()))) {
        stack.repeats = @max(stack.repeats, 1);
        repeats[across] = stack.repeats;
    } else stack.repeats = 0;
    return key *% 3 +% 1 +% @backingInt(axis);
}

/// Whether the items size a track of the automatic repeat in `parts`.
fn hasContentRepeat(parts: []const TrackPart) bool {
    for (parts) |part| {
        if (part != .repeat or part.repeat.count == .times) continue;
        for (part.repeat.parts) |inner| {
            if (inner == .track and grid.definiteSize(inner.track, 0) == null) return true;
        }
    }
    return false;
}

/// The lines and tracks of the stacking axis, in place of what the template
/// gives it: one track, which is the stacking range (§abspos).
pub noinline fn dropTracks(layout: *Layout, gpa: Allocator, axis: Axis) Allocator.Error!void {
    const index = @backingInt(axis);
    try layout.explicit[index].resize(gpa, 1);
    layout.explicit[index].items[0] = .{ .size = .auto };
    layout.explicit_count[index] = 1;
    layout.area_count[index] = @min(layout.area_count[index], 1);
    for (layout.areas.items) |*area| area.run[index] = .{ .start = 0, .end = 1 };
}

/// Resolves the tracks that the items declare, builds the tracks of the grid
/// axis, and gives every other item tracks to start with, which stacking
/// settles. A grid axis that `spans` gives has as many tracks and no implicit
/// ones.
pub noinline fn place(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, spans: [2]?u32) Allocator.Error!void {
    const along = @backingInt(layout.stack.axis.?);
    const axis = layout.stack.axis.?.other();
    const index = @backingInt(axis);
    var least: i32 = 0;
    var most: i32 = @intCast(layout.explicit_count[index]);
    var widest: u32 = 1;
    for (items, layout.view) |*item, *placed| {
        if (!layout.owns(placed)) continue;
        var resolved = layout.resolve(axis, item.placement(axis));
        if (spans[index]) |span| resolved = resolved.within(span);
        placed.resolved[index] = resolved;
        placed.resolved[along] = .{ .auto = 1 };
        placed.run[along] = .{ .start = 0, .end = 1 };
        switch (resolved) {
            .definite => |lines| {
                least = @min(least, lines.start);
                most = @max(most, lines.end);
            },
            .auto => |span| widest = @max(widest, span),
        }
    }
    layout.offset = @splat(0);
    layout.offset[index] = @intCast(-least);
    var counts: [2]u32 = @splat(1);
    counts[index] = @intCast(most - least);
    try layout.sortOrder(gpa, items);
    if (layout.order.items.len != 0) counts[index] = @max(counts[index], widest);

    var cursor: u32 = 0;
    for (layout.order.items) |number| {
        const placed = &layout.view[number];
        placed.run[index] = switch (placed.resolved[index]) {
            .definite => |lines| .{ .start = @intCast(lines.start - least), .end = @intCast(lines.end - least) },
            .auto => |span| next: {
                if (cursor + span > counts[index]) cursor = 0;
                defer cursor += span;
                const start = if (layout.stack.is_track_reversed) counts[index] - cursor - span else cursor;
                break :next .from(start, span);
            },
        };
    }
    try layout.buildTracks(gpa, template, counts);
    collapse(layout);
}

/// Collapses the tracks of an `auto-fit` repeat that no item is expected in.
/// The items that declare their tracks are in those, and the others are taken
/// to fill as many tracks from the first on as they span together, where
/// §repeat-auto-fit counts only tracks that hold none of the former.
fn collapse(layout: *Layout) void {
    const index = @backingInt(layout.stack.axis.?.other());
    const tracks = layout.tracks[index].items;
    const has_fit = for (tracks) |*track| {
        if (track.is_auto_fit) break true;
    } else false;
    if (!has_fit) return;
    for (tracks) |*track| track.is_collapsed = true;
    var spans: u32 = 0;
    for (layout.view) |*placed| {
        if (!layout.owns(placed)) continue;
        switch (placed.resolved[index]) {
            .definite => for (tracks[placed.run[index].start..placed.run[index].end]) |*track| {
                track.is_collapsed = false;
            },
            .auto => |span| spans +|= span,
        }
    }
    for (tracks, 0..) |*track, at| {
        if (at < spans or !track.is_auto_fit) track.is_collapsed = false;
    }
}

/// `Layout.sizeTracks` for a container of `grid-lanes`: sizes the tracks of
/// the grid axis, or stacks the items along the other, and returns the size
/// of the tracks or of the stacking range.
pub noinline fn sizeTracks(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, space: Space) Allocator.Error!f32 {
    if (layout.stack.axis == axis) {
        if (axis == .horizontal) {
            try stackAcross(layout, gpa, template, items, space);
        } else if (layout.stack.has_share and !std.meta.eql(space.size(), layout.stack.room)) {
            try restack(layout, gpa, template, items, space.size());
        }
        return layout.stack.extent;
    }
    const index = @backingInt(axis);
    if (layout.stack.repeats != 0) {
        const repeats = try countRepeats(layout, gpa, axis, template, items);
        if (repeats != layout.stack.repeats) {
            layout.stack.repeats = repeats;
            var both: [2]u32 = @splat(0);
            both[index] = repeats;
            try layout.placeTree(gpa, template, items, both);
            if (axis == .vertical) layout.stack.is_recounted = true;
        }
    }
    try sizeIntrinsic(layout, gpa, axis, template, items, space, false);
    {
        const own = layout.view;
        layout.view = layout.stack.copies.items;
        defer layout.view = own;
        layout.maximize(axis, space);
        layout.expandFlexible(axis, space);
        layout.stretchAuto(axis, template.content(axis), space);
    }
    for (items, layout.view) |*item, *placed| {
        if (layout.isSizing(placed, axis)) settle(layout, axis, template, items, item, placed);
    }
    if (layout.sharers[index].items.len != 0) try layout.shimBaselines(gpa, axis, items);
    return layout.sum(axis);
}

/// Gives the tracks of `axis` what the items need of them at each place they
/// could take (css-grid-2 §algo-init, §algo-content). Where `is_free`, so
/// could those that declare their tracks.
fn sizeIntrinsic(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, space: Space, is_free: bool) Allocator.Error!void {
    layout.initTracks(axis, template, space);
    layout.group.clearRetainingCapacity();
    layout.flexible.clearRetainingCapacity();
    layout.stack.copies.clearRetainingCapacity();
    if (isContentSized(layout.tracks[@backingInt(axis)].items, space)) try gather(layout, gpa, axis, template, items, is_free);
    const own = layout.view;
    layout.view = layout.stack.copies.items;
    defer layout.view = own;
    layout.resolveIntrinsic(axis, space);
}

/// How often the automatic repeat of `template` along `axis` repeats, where
/// the items size its tracks (§intrinsic-repeat). It counts each track of a
/// repetition at the largest size that it takes in as many repetitions as hold
/// every place of an item, wherever the items declare that they go.
fn countRepeats(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item) Allocator.Error!u32 {
    const index = @backingInt(axis);
    const space = layout.stack.fit;
    var room: grid.RepeatRoom = grid.RepeatRoom.of(space, template.gap(axis)) orelse return 1;
    var widest: u32 = 1;
    for (items, layout.view) |*item, *placed| {
        if (layout.isSizing(placed, axis)) widest = @max(widest, spanOf(item.placement(axis)));
    }
    const tracks = &layout.stack.tracks;
    tracks.clearRetainingCapacity();
    // The first track of the repeat, how many it has, and how often they are
    // here.
    var first: usize = 0;
    var each: usize = 0;
    var times: usize = 0;
    for (template.tracks(axis)) |part| switch (part) {
        .names => {},
        .track => |size| try tracks.append(gpa, .{ .size = size }),
        .repeat => |repeat| {
            const own = tracks.items.len;
            for (repeat.parts) |inner| {
                if (inner == .track) try tracks.append(gpa, .{ .size = inner.track });
            }
            const length = tracks.items.len - own;
            if (length == 0) continue;
            const copies = if (repeat.count == .times) @max(repeat.count.times, 1) else (2 * length + widest - 2) / length;
            try tracks.ensureUnusedCapacity(gpa, (copies - 1) * length);
            for (1..copies) |_| tracks.appendSliceAssumeCapacity(tracks.items[own..][0..length]);
            if (repeat.count != .times) {
                first, each, times = .{ own, length, copies };
            }
        },
    };
    std.mem.swap(std.ArrayList(grid.Track), tracks, &layout.tracks[index]);
    defer std.mem.swap(std.ArrayList(grid.Track), tracks, &layout.tracks[index]);
    try sizeIntrinsic(layout, gpa, axis, template, items, space, true);
    const sized = layout.tracks[index].items;
    for (sized, 0..) |*track, at| {
        if (at >= first and at < first + each * times) continue;
        room.fixed += sizeOf(track, room.target);
        room.fixed_count += 1;
    }
    for (0..each) |at| {
        var most: f32 = 0;
        for (0..times) |time| most = @max(most, sizeOf(&sized[first + time * each + at], room.target));
        room.each += most;
        room.each_count += 1;
    }
    return room.count();
}

/// The size a track counts as when an automatic repeat is counted, once the
/// items have sized it: the most it may take, as for a track of a length.
fn sizeOf(track: *const grid.Track, basis: f32) f32 {
    return grid.definiteSize(track.size, basis) orelse if (track.limit == inf) track.base else track.limit;
}

/// How many tracks an item of `placement` spans wherever it goes: one where
/// the number of tracks decides that.
fn spanOf(placement: grid.Placement) u32 {
    if (placement.start == .span) return @max(placement.start.span.count, 1);
    if (placement.end == .span) return @max(placement.end.span.count, 1);
    if (placement.start != .nth or placement.end != .nth) return 1;
    const start, const end = .{ placement.start.nth, placement.end.nth };
    if (start.name != null or end.name != null or (start.index < 0) != (end.index < 0)) return 1;
    return @max(@abs(end.index - start.index), 1);
}

/// Whether the content of the items has a say in the sizes of `tracks`.
fn isContentSized(tracks: []const grid.Track, space: Space) bool {
    for (tracks) |*track| {
        if (track.min.isIntrinsic() or track.max.isIntrinsic()) return true;
        if (track.max.isFlexible() and space.available == .max_content) return true;
    }
    return false;
}

/// Finds what item `placed` needs to be placed in its own tracks of `axis`.
fn settle(layout: *const Layout, axis: Axis, template: *const Template, items: []const Item, item: *const Item, placed: *Placed) void {
    const index = @backingInt(axis);
    placed.is_plain[index] = grid.isPlain(item, axis, layout.ownerTemplate(template, items, placed));
    placed.automatic[index] = @max(layout.automaticMinimum(axis, item, placed, null), item.padding[index]);
}

/// Fills `copies` with the items at every place they could take, with the
/// most that any of them contributes there. Items that find their own tracks
/// and span as many share a copy at each place, since the tracks take the
/// largest contribution alone (§optimized-track-sizing).
fn gather(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, is_free: bool) Allocator.Error!void {
    const index = @backingInt(axis);
    const tracks = layout.tracks[index].items;
    const copies = &layout.stack.copies;
    const has_sharers = layout.sharers[index].items.len != 0;
    if (has_sharers) try reachBaselines(layout, gpa, axis, items, is_free);
    for (items, layout.view) |*item, *placed| {
        if (!layout.isSizing(placed, axis)) continue;
        const own = placed.outer[index];
        defer placed.outer[index] = own;
        const is_plain = grid.isPlain(item, axis, layout.ownerTemplate(template, items, placed));
        const sharer = if (has_sharers) layout.sharerOf(axis, placed) else null;
        if (!is_free and placed.resolved[index] == .definite) {
            if (sharer) |found| shim(layout, axis, found, item, placed);
            try addCopy(layout, gpa, index, own, contributionOf(layout, axis, item, placed, is_plain));
            continue;
        }
        const own_places = placesOf(layout, axis, item, placed, is_free);
        const span = own_places.span;
        const places = own_places.starts.end;
        // The copies of a span lie one after another from its first place.
        const first = for (copies.items, 0..) |*copy, at| {
            if (copy.resolved[index] == .auto and copy.resolved[index].auto == span) break at;
        } else new: {
            const at = copies.items.len;
            for (0..places) |start| {
                try addCopy(layout, gpa, index, .from(@intCast(start), span), .{});
                copies.items[copies.items.len - 1].resolved[index] = .{ .auto = span };
            }
            break :new at;
        };
        var contribution: grid.Contribution = .{};
        var is_known = false;
        for (copies.items[first..][0..places], 0..) |*copy, start| {
            if (holdsClosed(tracks[start..][0..span])) {
                is_known = false;
                continue;
            }
            // Tracks that size alike take the same from an item that lines up
            // with none in them.
            if (!is_known or sharer != null or !tracks[start - 1].sizesAs(&tracks[start + span - 1])) {
                is_known = true;
                placed.outer[index] = copy.outer[index];
                if (sharer) |found| shim(layout, axis, found, item, placed);
                contribution = contributionOf(layout, axis, item, placed, is_plain);
            }
            const most = &copy.contribution[index];
            most.minimum = @max(most.minimum, contribution.minimum);
            most.min_content = @max(most.min_content, contribution.min_content);
            most.max_content = @max(most.max_content, contribution.max_content);
        }
    }
    for (copies.items, 0..) |*copy, number| {
        const run = copy.outer[index];
        copy.is_flexible[index] = layout.spansFlexible(axis, run);
        if (copy.is_flexible[index]) {
            try layout.flexible.append(gpa, @intCast(number));
        } else if (run.count() > 1) {
            try layout.group.append(gpa, @intCast(number));
        }
    }
}

/// Whether one of `tracks` collapsed, so that no item goes in them unless it
/// declares it.
fn holdsClosed(tracks: []const grid.Track) bool {
    for (tracks) |*track| {
        if (track.is_collapsed) return true;
    }
    return false;
}

/// The tracks of `axis` that `placed` may start in, and how many it spans.
/// Where `is_free`, one that declares its tracks may go in all of them.
fn placesOf(layout: *const Layout, axis: Axis, item: *const Item, placed: *const Placed, is_free: bool) struct { starts: Run, span: u32 } {
    const index = @backingInt(axis);
    const count: u32 = @intCast(layout.tracks[index].items.len);
    if (!is_free) switch (placed.resolved[index]) {
        .definite => {
            const run = placed.outer[index];
            return .{ .starts = .from(run.start, 1), .span = run.count() };
        },
        .auto => |span| return .{ .starts = .{ .start = 0, .end = count + 1 - span }, .span = span },
    };
    const span = spanOf(item.placement(axis));
    return .{ .starts = .{ .start = 0, .end = count + 1 - span }, .span = span };
}

/// Finds for each track of `axis` how far the baselines lie inside it of the
/// items that align by one and could share that of the track
/// (§masonry-intrinsic-sizing).
fn reachBaselines(layout: *Layout, gpa: Allocator, axis: Axis, items: []const Item, is_free: bool) Allocator.Error!void {
    const index = @backingInt(axis);
    const reaches = &layout.baseline_reaches;
    try reaches.resize(gpa, layout.tracks[index].items.len);
    @memset(reaches.items, .{ 0, 0 });
    for (layout.sharers[index].items) |*sharer| {
        const item = &items[sharer.number];
        const placed = &layout.view[sharer.number];
        if (grid.Sharer.isCyclic(axis, item, placed, layout.tracks[index].items)) continue;
        const reach = sharer.reach(axis, item, placed);
        const places = placesOf(layout, axis, item, placed, is_free);
        for (places.starts.start..places.starts.end) |start| {
            const most = &reaches.items[layout.sharedTrackIn(axis, sharer, .from(@intCast(start), places.span))][@intFromBool(sharer.baseline.is_high)];
            most.* = @max(most.*, reach);
        }
    }
}

/// Gives `sharer` the space that lines its baseline up with the others of the
/// tracks that `placed` says.
fn shim(layout: *const Layout, axis: Axis, sharer: *grid.Sharer, item: *const Item, placed: *const Placed) void {
    const index = @backingInt(axis);
    sharer.shim = null;
    if (grid.Sharer.isCyclic(axis, item, placed, layout.tracks[index].items)) return;
    const track = layout.sharedTrackIn(axis, sharer, placed.outer[index]);
    sharer.shim = layout.baseline_reaches.items[track][@intFromBool(sharer.baseline.is_high)] - sharer.reach(axis, item, placed);
}

fn addCopy(layout: *Layout, gpa: Allocator, index: usize, run: Run, contribution: grid.Contribution) Allocator.Error!void {
    const copy = try layout.stack.copies.addOne(gpa);
    copy.* = .{ .resolved = @splat(.{ .definite = .{ .start = 0, .end = 1 } }) };
    copy.sizer[index] = layout.depth;
    copy.outer[index] = run;
    copy.contribution[index] = contribution;
}

/// What `item` contributes to the tracks of `axis` that `placed` says.
fn contributionOf(layout: *const Layout, axis: Axis, item: *const Item, placed: *const Placed, is_plain: bool) grid.Contribution {
    const index = @backingInt(axis);
    const automatic = @max(layout.automaticMinimum(axis, item, placed, null), item.padding[index]);
    if (!is_plain) {
        var contribution = Layout.contributions(axis, item, placed, automatic);
        const space = layout.shimOf(axis, placed);
        contribution.minimum += space;
        contribution.min_content += space;
        contribution.max_content += space;
        return contribution;
    }
    const extra = placed.extra[index][0] + placed.extra[index][1];
    return .{
        .minimum = automatic + extra,
        .min_content = placed.content[index][0] + extra,
        .max_content = placed.content[index][1] + extra,
    };
}

/// Readies `stack` for the first item, in a content box `room` long along the
/// stacking axis, or as long as its items for null.
fn begin(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, room: ?f32) Allocator.Error!void {
    const stack = &layout.stack;
    const axis = stack.axis.?;
    const across = @backingInt(axis.other());
    const tracks = layout.tracks[across].items;
    const lanes = template.lanes.?;
    try stack.lanes.resize(gpa, tracks.len);
    for (stack.lanes.items, 0..) |*lane, at| {
        lane.* = .{ .is_closed = tracks[if (stack.is_track_reversed) tracks.len - 1 - at else at].is_collapsed };
    }
    try stack.spots.resize(gpa, layout.view.len);
    stack.holes.clearRetainingCapacity();
    stack.cursor = 0;
    stack.extent = 0;
    stack.room = room;
    stack.has_share = template.gap(axis).isShare();
    for (items, layout.view) |*item, *placed| {
        if (!layout.owns(placed)) continue;
        if (item.size(axis).isShare() or item.minimum(axis).isShare() or item.maximum(axis).isShare()) stack.has_share = true;
    }
    stack.tolerance = if (lanes.tolerance == .auto) inf else @max(lanes.tolerance.resolve(layout.size[across]) orelse 0, 0);
    layout.gap[@backingInt(axis)] = grid.resolveGap(template.gap(axis), room);
}

/// Gives item `number` the tracks where the shortest lanes are, and returns
/// whether they are others than it had.
fn choose(layout: *Layout, number: u32) bool {
    const stack = &layout.stack;
    const index = @backingInt(stack.axis.?.other());
    const span = switch (layout.view[number].resolved[index]) {
        .definite => return false,
        .auto => |span| span,
    };
    return take(layout, number, stack.turned(stack.find(span)));
}

fn take(layout: *Layout, number: u32, run: Run) bool {
    const placed = &layout.view[number];
    const index = @backingInt(layout.stack.axis.?.other());
    if (std.meta.eql(placed.run[index], run)) return false;
    placed.run[index] = run;
    placed.outer[index] = run;
    return true;
}

/// Stacks item `number`, whose margin box is `outer` long, in its tracks, or
/// under dense packing in the highest space that holds it, and returns whether
/// that gave it other tracks, which it never does where `keeps_tracks`.
fn stackItem(layout: *Layout, gpa: Allocator, number: u32, outer: f32, keeps_tracks: bool) Allocator.Error!bool {
    const stack = &layout.stack;
    const axis = stack.axis.?;
    const index = @backingInt(axis.other());
    const gap = layout.gap[@backingInt(axis)];
    const placed = &layout.view[number];
    const run = stack.turned(placed.run[index]);
    if (stack.is_dense and stack.holes.items.len != 0) {
        if (findSpace(layout, keeps_tracks or placed.resolved[index] == .definite, run, outer)) |found| {
            try stack.fill(gpa, number, found.run, found.start, outer, gap);
            return take(layout, number, stack.turned(found.run));
        }
    }
    try stack.put(gpa, number, run, outer, gap);
    if (placed.resolved[index] == .auto) stack.cursor = run.end;
    return false;
}

/// The highest space that holds an item `outer` long and lies across tracks
/// as wide in all as those of `run`, where it would go after the others, or
/// null where it goes there. Of the places that are level, the first
/// (§masonry-layout-algorithm). An item that `keeps_tracks` looks in its own
/// alone.
fn findSpace(layout: *const Layout, keeps_tracks: bool, run: Run, outer: f32) ?struct { run: Run, start: f32 } {
    const stack = &layout.stack;
    const end = stack.level(run) orelse return null;
    const size = usedSize(layout, run);
    const first, const last = if (keeps_tracks) .{ run.start, run.start + 1 } else .{ 0, @as(u32, @intCast(stack.lanes.items.len)) + 1 - run.count() };
    var least = end;
    for ([2]bool{ false, true }) |is_final| {
        for (first..last) |at| {
            const other: Run = .from(@intCast(at), run.count());
            const skipped = if (@abs(usedSize(layout, other) - size) <= slack) stack.spaceIn(other, outer) else null;
            const start = skipped orelse if (at == run.start) end else continue;
            if (start > end) continue;
            if (is_final and start <= least + stack.tolerance) return if (skipped == null) null else .{ .run = other, .start = start };
            least = @min(least, start);
        }
    }
    return null;
}

/// The size of the tracks of the lanes `run`.
fn usedSize(layout: *const Layout, run: Run) f32 {
    const tracks = layout.stack.turned(run);
    var size: f32 = 0;
    for (layout.tracks[@backingInt(layout.stack.axis.?.other())].items[tracks.start..tracks.end]) |*track| size += track.base;
    return size;
}

/// The length along the stacking axis of the margin box of an item that its
/// content sizes there, in a content box `room` long, or under `constraint`
/// for null.
fn outerSize(axis: Axis, item: *const Item, placed: *Placed, room: ?f32, constraint: ?grid.Intrinsic) f32 {
    const index = @backingInt(axis);
    const known = room orelse {
        const contribution = Layout.contributions(axis, item, placed, 0);
        return if (constraint == .min_content) contribution.min_content else contribution.max_content;
    };
    if (axis == .horizontal) placed.area[0] = known;
    const margins = Layout.marginSum(axis, item, placed, false) + placed.extra[index][0] + placed.extra[index][1];
    const content = placed.content[index];
    const left = known - margins;
    const preferred = item.size(axis).resolve(known) orelse item.size(axis).ofContent(content, known, left) orelse switch (axis) {
        .horizontal => @min(content[1], @max(content[0], left)),
        .vertical => content[1],
    };
    const least, const most = limitsOf(axis, item, content, known, left);
    return @max(@min(preferred, most), least) + margins;
}

/// The least and the most that `item` may be along the stacking axis.
fn limitsOf(axis: Axis, item: *const Item, content: [2]f32, room: ?f32, left: f32) [2]f32 {
    const minimum = item.minimum(axis);
    const maximum = item.maximum(axis);
    return .{
        @max(minimum.resolve(room) orelse minimum.ofContent(content, room, left) orelse 0, item.padding[@backingInt(axis)]),
        maximum.resolve(room) orelse maximum.ofContent(content, room, left) orelse inf,
    };
}

/// Stacks the items across, from the widths that `Layout.measure` left.
fn stackAcross(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, space: Space) Allocator.Error!void {
    try begin(layout, gpa, template, items, space.size());
    for (layout.order.items) |number| {
        _ = choose(layout, number);
        const outer = outerSize(.horizontal, &items[number], &layout.view[number], layout.stack.room, space.constraint());
        _ = try stackItem(layout, gpa, number, outer, false);
    }
}

/// Stacks the items down, once the columns are placed: asks `context` for the
/// height of each at the width of the columns it finds, which `context` first
/// lays it out in where they are others than before.
pub fn stackDown(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, context: anytype) !void {
    layout.sharers[1].clearRetainingCapacity();
    try begin(layout, gpa, template, items, layout.stack.room);
    var is_moved = false;
    for (layout.order.items) |number| {
        const placed = &layout.view[number];
        if (choose(layout, number)) {
            is_moved = true;
            if (moveAcross(layout, template, items, number)) try context.layAcross(layout.base + number, layout.itemRect(number));
        }
        const height = try context.height(layout.base + number, placed.size[0]);
        placed.content[1] = .{ height, height };
        if (try stackItem(layout, gpa, number, outerSize(.vertical, &items[number], placed, layout.stack.room, null), false)) {
            is_moved = true;
            if (moveAcross(layout, template, items, number)) try context.layAcross(layout.base + number, layout.itemRect(number));
        }
    }
    if (is_moved and layout.sharers[0].items.len != 0) try realign(layout, gpa, template, items, context);
}

/// Lines the items of each column up by their baselines again, once stacking
/// gave some of them other columns.
noinline fn realign(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, context: anytype) !void {
    try layout.shimBaselines(gpa, .horizontal, items);
    for (layout.sharers[0].items) |*sharer| {
        const placed = &layout.view[sharer.number];
        const offset = placed.offset[0];
        layout.placeInTracks(.horizontal, template, items, &items[sharer.number], placed);
        if (placed.offset[0] != offset) try context.layAcross(layout.base + sharer.number, layout.itemRect(sharer.number));
    }
}

/// Gives item `number` its place in its columns, and returns whether it is
/// another than before.
fn moveAcross(layout: *Layout, template: *const Template, items: []const Item, number: u32) bool {
    const placed = &layout.view[number];
    const offset, const size = .{ placed.offset[0], placed.size[0] };
    settle(layout, .horizontal, template, items, &items[number], placed);
    layout.placeInTracks(.horizontal, template, items, &items[number], placed);
    return placed.offset[0] != offset or placed.size[0] != size;
}

/// Stacks the items down again in the tracks they have, in a content box
/// `room` high.
fn restack(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, room: ?f32) Allocator.Error!void {
    try begin(layout, gpa, template, items, room);
    for (layout.order.items) |number| {
        const outer = outerSize(.vertical, &items[number], &layout.view[number], room, null);
        _ = try stackItem(layout, gpa, number, outer, true);
    }
}

/// Places the stacking range in a content box of `size` by the content
/// alignment of the container (§masonry-content-align), then each item
/// between the gaps before and after it by its self-alignment
/// (§masonry-align), `base` from the start of the root's content box.
pub noinline fn arrange(layout: *Layout, template: *const Template, items: []const Item, size: f32, base: f32) void {
    const stack = &layout.stack;
    const axis = stack.axis.?;
    const index = @backingInt(axis);
    const way: css_alignment.Way = .{
        .is_reversed = layout.is_reversed[index],
        .is_leftward = if (axis == .horizontal) false else null,
        .is_flow_reversed = template.lanes.?.is_fill_reversed,
    };
    const is_turned = way.is_reversed != way.is_flow_reversed;
    const free = size - stack.extent;
    const content = template.content(axis);
    const origin = css_alignment.ofStack(content, way).offset(free);
    // The last items reach to the end of a content box that the range starts
    // in, though §masonry-align has them reach to the lowest of them.
    const end = switch (content) {
        .normal, .stretch, .space_between, .flow_start => @max(stack.extent, size),
        else => stack.extent,
    };
    layout.tracks[index].items[0].offset = origin;
    layout.tracks[index].items[0].base = stack.extent;
    layout.size[index] = size;
    for (layout.order.items) |number| {
        const item = &items[number];
        const placed = &layout.view[number];
        const spot = &stack.spots.items[number];
        const limit = @min(spot.limit, end);
        placed.area[index] = size;
        alignItem(axis, template, item, placed, way, spot.outer, stack.room, limit - spot.start);
        placed.offset[index] += base + origin + if (is_turned) stack.extent - limit else spot.start;
    }
}

/// Sizes and places an item along the stacking axis, `area` long from the
/// gap before it to the one after, where its content gives its margin box a
/// length of `outer`.
fn alignItem(axis: Axis, template: *const Template, item: *const Item, placed: *Placed, way: css_alignment.Way, outer: f32, room: ?f32, area: f32) void {
    const index = @backingInt(axis);
    const width = placed.area[0];
    const margins = [2]grid.Length{ item.margin.start(axis), item.margin.end(axis) };
    const before = (margins[0].resolve(width) orelse 0) + placed.extra[index][0];
    const after = (margins[1].resolve(width) orelse 0) + placed.extra[index][1];
    const is_auto_margin = margins[0] == .auto or margins[1] == .auto;
    const alignment = switch (item.declaredAlignment(axis, template)) {
        // `normal` gives an item the size of its content, as no section says
        // and the tests have it.
        .auto, .normal => .flow_start,
        else => |alignment| alignment,
    };
    var size = outer - before - after;
    if (alignment == .stretch and item.size(axis) == .auto and !is_auto_margin) {
        const least, const most = limitsOf(axis, item, placed.content[index], room, area - before - after);
        size = @max(@min(area - before - after, most), least);
    }
    const free = area - before - after - size;
    placed.size[index] = size;
    placed.offset[index] = before + if (!is_auto_margin) offset: {
        var own = way;
        own.is_self_reversed = item.is_reversed[index];
        break :offset css_alignment.ofItem(alignment, own).offset(free);
    } else if (margins[0] == .auto and margins[1] == .auto) @max(free, 0) / 2 else if (margins[0] == .auto) @max(free, 0) else 0;
}

/// Finds the items that give the container its first and its last baseline
/// where they stack down: of the first items of the columns the one whose
/// baseline is the highest, and of the last items the one whose last baseline
/// is the lowest (§masonry-item-baseline-alignment). An item that holds no
/// baseline counts only where none of them holds one.
pub fn noteBaselines(layout: *Layout, context: anytype) void {
    const stack = &layout.stack;
    for ([2]bool{ true, false }, &stack.edges) |is_first, *edge| {
        edge.* = none;
        var best: f32 = 0;
        for ([2]bool{ false, true }) |stands_in| {
            for (stack.lanes.items) |*lane| {
                const number = if (is_first) lane.first else lane.last;
                if (number == none) continue;
                const at = context.baselineIn(layout.base + number, layout.itemRect(number), is_first, stands_in) orelse continue;
                if (edge.* != none and (if (is_first) at >= best else at <= best)) continue;
                edge.* = number;
                best = at;
            }
            if (edge.* != none) break;
        }
    }
}

/// The item that gives the container its first or its last baseline down, by
/// itself: the one that `noteBaselines` found, or where the items stack across
/// the first of the first row or the last of the last. Null for a container
/// with no item.
pub fn edgeItem(layout: *const Layout, is_first: bool) ?u32 {
    const stack = &layout.stack;
    if (stack.axis == .vertical) {
        const edge = stack.edges[@intFromBool(!is_first)];
        return if (edge == none) null else edge;
    }
    const count = stack.lanes.items.len;
    for (0..count) |at| {
        const track = if (is_first) at else count - 1 - at;
        const lane = &stack.lanes.items[if (stack.is_track_reversed) count - 1 - track else track];
        if (lane.last != none) return if (is_first) lane.first else lane.last;
    }
    return null;
}
