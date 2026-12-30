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
    /// Whether this file sizes the tracks of the layout: those of a container
    /// of lanes, and those that such a container takes from its parent.
    is_sizing: bool = false,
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
    /// Whether the items stack from the end of the content box back, as
    /// `arrange` last placed them.
    is_reversed: bool = false,
    /// Where the first items of the lanes may start and the last ones end,
    /// from the start of the content box, once `arrange` placed them.
    reach: [2]f32 = .{ 0, 0 },
    is_dense: bool = false,
    /// How far the left edge of the container was from the pixel that layout
    /// put it on, for an item that stacking down gives other columns.
    rest: f32 = 0,
    /// The items whose baselines are the container's first and last, as
    /// `noteBaselines` found them where the items stack down.
    edges: [2]u32 = .{ none, none },
    /// How often an automatic repeat of tracks that their items size repeats
    /// (§intrinsic-repeat), or 0 where the template has none.
    repeats: u32 = 0,
    /// Whether `repeats` is counted for rows, since the items were placed.
    is_counted: bool = false,
    /// The space along the grid axis that such a repeat fills.
    fit: Space = .max_content,
    /// Whether the rows came out others than those that the items were stacked
    /// across in, by their number or by the sizes that stacking read.
    is_recounted: bool = false,
    /// Whether the items gave the rows the sizes that they have.
    has_rows: bool = false,
    /// Whether stacking gave an item of the grid other columns, whose
    /// baselines `realign` then lines up. The root's alone says so.
    is_moved: bool = false,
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

    /// Makes the layout one of a grid, whose items stack along no axis.
    pub fn leave(stack: *Stack) void {
        stack.axis = null;
        stack.is_sizing = false;
    }

    /// Forgets the rows of the last layout, before the first pass of the next,
    /// which may be of another container.
    pub fn restart(stack: *Stack) void {
        stack.repeats = 0;
        stack.is_recounted = false;
        stack.has_rows = false;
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

/// The grid that a layout is in, which sizes the tracks that a subgrid takes
/// from its parent.
const Tree = struct {
    root: *Layout,
    /// The items of `root`, those of its subgrids among them.
    items: []const Item,

    /// The grid of `root`, where `items` are those of `layout`, which is `root`
    /// or lays out a subgrid in it.
    fn of(root: *Layout, layout: *const Layout, items: []const Item) Tree {
        return .{ .root = root, .items = (items.ptr - layout.base)[0..root.placed.items.len] };
    }

    /// The items whose grid `layout` lays out, and those in the subgrids there.
    fn itemsOf(tree: Tree, layout: *const Layout) []const Item {
        return tree.items[layout.base..][0..layout.view.len];
    }

    /// The layout of the grid that the subgrid or item at `number` is in.
    fn parentOf(tree: Tree, number: u32) *Layout {
        const owner = tree.root.placed.items[number].owner;
        return if (owner == Placed.none) tree.root else &tree.root.subgrids.items[tree.root.placed.items[owner].child];
    }

    /// The layout that sizes the tracks of `layout` along `axis`.
    fn sizerOf(tree: Tree, layout: *Layout, axis: Axis) *Layout {
        var own = layout;
        while (own.self != Placed.none and tree.items[own.self].subgrid.?.axis(axis)) own = tree.parentOf(own.self);
        return own;
    }

    /// The tracks of the grid axis of `layout`, where its parent has them if it
    /// takes them from there.
    fn tracksOf(tree: Tree, layout: *Layout) Tracks {
        const axis = layout.stack.axis.?.other();
        const from = tree.sizerOf(layout, axis);
        const all = from.tracks[@backingInt(axis)].items;
        if (from == layout) return .{ .all = all, .is_mirrored = false };
        const run = tree.root.placed.items[layout.self].outer[@backingInt(axis)];
        return .{ .all = all[run.start..run.end], .is_mirrored = layout.isTurned(axis) != from.isTurned(axis) };
    }

    /// Where the items of the subgrid at `number` may lie in the tracks of
    /// `axis` that `layout` sizes, which `is_free` leaves it as it does any item
    /// of `placesOf`.
    fn roomOf(tree: Tree, layout: *const Layout, axis: Axis, number: u32, is_free: bool) Room {
        const index = @backingInt(axis);
        const item = &tree.items[number];
        const placed = &tree.root.placed.items[number];
        const places = tree.placesOf(layout, axis, item, placed, is_free);
        const child = &tree.root.subgrids.items[placed.child];
        const margins = [2]f32{ item.margin.start(axis).resolve(null) orelse 0, item.margin.end(axis).resolve(null) orelse 0 };
        const insets = &item.subgrid.?.insets;
        return .{
            .tracks = .{ .start = places.starts.start, .end = places.starts.end - 1 + places.span },
            .is_fixed = places.starts.count() == 1 and !places.is_spread,
            .span = places.span,
            .has_lanes = child.stack.axis == axis.other(),
            .edges = .{ places.extra[0] + margins[0] + insets.start(axis), places.extra[1] + margins[1] + insets.end(axis) },
            .half = (child.gap[index] - tree.root.sizerGap(tree.items, number, axis)) / 2,
        };
    }

    /// The places that an item could take in the tracks of `axis` that `layout`
    /// sizes: every one for an item that finds its own (§track-sizing), and
    /// inside a subgrid every one that the subgrid leaves it
    /// (§subgrid-item-contributions). Where `is_free`, those are all.
    fn placesOf(tree: Tree, layout: *const Layout, axis: Axis, item: *const Item, placed: *const Placed, is_free: bool) Places {
        const index = @backingInt(axis);
        if (placed.owner != layout.self) return tree.roomOf(layout, axis, placed.owner, is_free).place(axis, item, placed, is_free);
        const span = if (is_free) spanOf(item.placement(axis)) else placed.outer[index].count();
        const is_spread = is_free or (layout.stack.axis == axis.other() and placed.resolved[index] == .auto);
        const count: u32 = @intCast(layout.tracks[index].items.len);
        return .{
            .starts = if (is_spread) .{ .start = 0, .end = count + 1 - span } else .from(placed.outer[index].start, 1),
            .span = span,
            .extra = placed.extra[index],
            .is_spread = is_spread,
        };
    }
};

/// Tracks of a grid axis in the order that a container has them.
const Tracks = struct {
    all: []grid.Track,
    is_mirrored: bool,

    fn at(tracks: Tracks, position: usize) *grid.Track {
        return &tracks.all[if (tracks.is_mirrored) tracks.all.len - 1 - position else position];
    }
};

/// The first tracks that an item could take, how many it spans, and what the
/// subgrids around it keep clear at its edges.
const Places = struct {
    starts: Run,
    span: u32,
    extra: [2]f32,
    /// Whether it finds its tracks as the items are stacked.
    is_spread: bool,
};

/// Where the items of a subgrid may lie in the tracks that a layout sizes.
const Room = struct {
    tracks: Run,
    /// Whether the subgrid is in those tracks, and not in some of them.
    is_fixed: bool,
    span: u32,
    /// Whether its items stack across the axis.
    has_lanes: bool,
    /// What its margin, border and padding take at each edge, those around it
    /// included, and what its gap takes at each side of an item away from them.
    edges: [2]f32,
    half: f32,

    /// The places of `item` in it. One that finds its lanes takes the most
    /// that any place would have it take.
    fn place(room: Room, axis: Axis, item: *const Item, placed: *const Placed, is_free: bool) Places {
        const index = @backingInt(axis);
        // The room is one track where the number of tracks decides its span,
        // whatever that was when the item was placed.
        const run: Run = if (is_free and placed.run[index].end > room.span) .from(0, room.span) else placed.run[index];
        const span = if (is_free) @min(spanOf(item.placement(axis)), room.span) else run.count();
        const is_auto = room.has_lanes and placed.resolved[index] == .auto;
        const is_spread = is_auto or !room.is_fixed;
        var before = run.start;
        var after = room.span - run.end;
        if (item.is_in_reversed[index]) std.mem.swap(u32, &before, &after);
        if (is_auto) before, after = .{ 0, 0 };
        return .{
            .starts = if (is_spread) .{ .start = room.tracks.start, .end = room.tracks.end + 1 - span } else .from(placed.outer[index].start, 1),
            .span = span,
            .extra = .{ if (before == 0) room.edges[0] else room.half, if (after == 0) room.edges[1] else room.half },
            .is_spread = is_spread,
        };
    }
};

/// Makes `subgrid`, whose parent stacks its items along `stacking`, what it is
/// laid out as, and returns the axis that its own items stack along
/// (§subgrids). An axis that it takes from the stacking axis of its parent
/// stacks in it too, and makes a grid a container of lanes.
pub noinline fn join(subgrid: *grid.Subgrid, stacking: ?Axis) ?Axis {
    const own = subgrid.template.stackingAxis(.{ .columns = subgrid.columns, .rows = subgrid.rows });
    const axis = if (stacking) |parent| (if (subgrid.axis(parent)) parent else own) else own;
    const found = axis orelse return null;
    var lanes = subgrid.template.lanes orelse grid.Lanes{};
    lanes.direction = switch (found) {
        .horizontal => .row,
        .vertical => .column,
    };
    subgrid.template.lanes = lanes;
    switch (found) {
        .horizontal => subgrid.columns = false,
        .vertical => subgrid.rows = false,
    }
    return found;
}

/// Readies the stack of a subgrid that `template` lays out.
pub fn enter(stack: *Stack, template: *const Template) void {
    stack.leave();
    if (template.lanes != null) {
        @branchHint(.unlikely);
        const lanes = template.lanes.?;
        stack.axis = template.stackingAxis(.{});
        stack.is_sizing = true;
        stack.is_track_reversed = lanes.is_track_reversed;
        stack.is_dense = lanes.is_dense;
        stack.room = null;
        stack.repeats = 0;
    }
}

/// Forgets the sizes of the last layout that the subgrids in `root` stack their
/// items by before this one has any, where the items keep their placement.
pub fn restartSubgrids(root: *Layout) void {
    var has_lanes = false;
    for (root.view) |*placed| {
        if (placed.child == Placed.none or root.subgrids.items[placed.child].stack.axis == null) continue;
        root.subgrids.items[placed.child].stack.room = null;
        placed.size = @splat(0);
        has_lanes = true;
    }
    if (!has_lanes) return;
    clearTracks(root);
    for (root.subgrids.items) |*child| clearTracks(child);
}

fn clearTracks(layout: *Layout) void {
    for (&layout.tracks) |*tracks| {
        for (tracks.items) |*track| track.base = 0;
    }
}

/// Finds which layouts of the grid of `root` size tracks that the items of a
/// container of lanes find, once all of them are placed.
pub noinline fn markSizers(root: *Layout, items: []const Item) void {
    const tree: Tree = .of(root, root, items);
    for (items, root.placed.items) |*item, *placed| {
        if (item.subgrid == null) continue;
        const child = &root.subgrids.items[placed.child];
        const axis = child.stack.axis orelse continue;
        tree.sizerOf(child, axis.other()).stack.is_sizing = true;
    }
}

/// Takes up what `template` declares of the lanes of a container that is no
/// subgrid, for content boxes of `spaces`, and returns `key`, the hash of what
/// placement reads, with it. Sets in `repeats` how often a repeat of tracks
/// that their items size last repeated, which `sizeTracks` counts again.
pub noinline fn prepare(layout: *Layout, template: *const Template, spaces: [2]Space, key: u64, repeats: *[2]u32) u64 {
    const stack = &layout.stack;
    const lanes = template.lanes.?;
    const axis = template.stackingAxis(.{}).?;
    stack.axis = axis;
    stack.is_sizing = true;
    stack.room = spaces[@backingInt(axis)].size();
    stack.is_track_reversed = lanes.is_track_reversed;
    stack.is_dense = lanes.is_dense;
    const across = @backingInt(axis.other());
    stack.fit = spaces[across];
    if (hasContentRepeat(template.tracks(axis.other()))) {
        stack.repeats = @max(stack.repeats, 1);
        stack.is_counted = false;
        repeats[across] = stack.repeats;
    } else stack.repeats = 0;
    return (key +% stack.repeats) *% 3 +% 1 +% @backingInt(axis);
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

/// `Layout.sizeTracks` where the items of a container of lanes find the tracks:
/// sizes those of the grid axis, or stacks the items along the other, and
/// returns the size of the tracks or of the stacking range. `root` lays out the
/// grid that `layout` is in, itself for one of its own.
pub noinline fn sizeTracks(root: *Layout, layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, space: Space) Allocator.Error!f32 {
    const tree: Tree = .of(root, layout, items);
    if (layout.stack.axis == axis) {
        if (axis == .horizontal) {
            if (!layout.stack.has_rows and readsRows(layout, template)) guessRows(layout, template);
            try stackAcross(tree, layout, gpa, template, space);
        } else if (layout.stack.has_share) {
            if (space.size()) |size| {
                const room = if (space.is_open) null else size;
                if (room != null or template.gap(axis).isShare()) try restack(tree, layout, gpa, template, room, size);
            }
        }
        return layout.stack.extent;
    }
    const index = @backingInt(axis);
    layout.is_open[index] = space.is_open or space.size() == null;
    const is_stacked = axis == .vertical and readsRows(layout, template);
    const stacked: u64 = if (is_stacked) hashRows(layout, layout.size[index]) else 0;
    defer if (is_stacked) {
        const size = space.size() orelse std.math.clamp(layout.sum(axis), space.min, @max(space.min, space.max));
        layout.stack.has_rows = true;
        if (hashRows(layout, size) != stacked) layout.stack.is_recounted = true;
    };
    if (layout.stack.repeats != 0 and !layout.stack.is_counted) {
        // Items that fill the rows are as high as the count has made those.
        layout.stack.is_counted = axis == .vertical;
        const repeats = try countRepeats(tree, layout, gpa, axis, template);
        if (repeats != layout.stack.repeats) {
            layout.stack.repeats = repeats;
            // The next layout counts from one repetition again.
            layout.is_placed = false;
            var both: [2]u32 = @splat(0);
            both[index] = repeats;
            try layout.placeTree(gpa, template, items, both);
            if (axis == .vertical) layout.stack.is_recounted = true;
        }
    }
    try sizeIntrinsic(tree, layout, gpa, axis, template, space, false);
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
    if (layout.sharers[index].items.len != 0) try layout.shimBaselines(gpa, axis, template, items, true);
    return layout.sum(axis);
}

/// Whether stacking the items of `layout` across reads the sizes of its rows:
/// for a tolerance that is a share of them, or to find a space as high.
fn readsRows(layout: *const Layout, template: *const Template) bool {
    if (layout.self != Placed.none) return false;
    // A grid around a container of lanes sizes rows for it.
    const lanes = template.lanes orelse return false;
    return lanes.tolerance.isShare() or lanes.is_dense;
}

/// Sizes the rows, and the content box down them, as though they held no item,
/// before the items have heights.
fn guessRows(layout: *Layout, template: *const Template) void {
    const space = layout.stack.fit;
    const own = layout.view;
    layout.view = &.{};
    defer layout.view = own;
    layout.group.clearRetainingCapacity();
    layout.flexible.clearRetainingCapacity();
    layout.initTracks(.vertical, template, space);
    layout.resolveIntrinsic(.vertical, space);
    layout.maximize(.vertical, space);
    layout.expandFlexible(.vertical, space);
    layout.stretchAuto(.vertical, template.content(.vertical), space);
    layout.size[1] = space.size() orelse std.math.clamp(layout.sum(.vertical), space.min, @max(space.min, space.max));
}

/// A hash of the rows of `layout`, in a content box `size` high.
fn hashRows(layout: *const Layout, size: f32) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    std.hash.autoHash(&hasher, @as(u32, @bitCast(size)));
    for (layout.tracks[1].items) |*track| std.hash.autoHash(&hasher, @as(u32, @bitCast(track.base)));
    return hasher.final();
}

/// Gives the tracks of `axis` what the items need of them at each place they
/// could take (css-grid-2 §algo-init, §algo-content). Where `is_free`, so
/// could those that declare their tracks.
fn sizeIntrinsic(tree: Tree, layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, space: Space, is_free: bool) Allocator.Error!void {
    layout.initTracks(axis, template, space);
    layout.group.clearRetainingCapacity();
    layout.flexible.clearRetainingCapacity();
    layout.stack.copies.clearRetainingCapacity();
    if (isContentSized(layout.tracks[@backingInt(axis)].items, space)) try gather(tree, layout, gpa, axis, template, is_free);
    const own = layout.view;
    layout.view = layout.stack.copies.items;
    defer layout.view = own;
    layout.resolveIntrinsic(axis, space);
}

/// How often the automatic repeat of `template` along `axis` repeats, where
/// the items size its tracks (§intrinsic-repeat). It counts each track of a
/// repetition at the largest size that it takes in as many repetitions as hold
/// every place of an item, wherever the items declare that they go.
fn countRepeats(tree: Tree, layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template) Allocator.Error!u32 {
    const index = @backingInt(axis);
    const space = layout.stack.fit;
    var room: grid.RepeatRoom = grid.RepeatRoom.of(space, template.gap(axis)) orelse return 1;
    var widest: u32 = 1;
    for (tree.itemsOf(layout), layout.view) |*item, *placed| {
        if (placed.sizer[index] == layout.depth) widest = @max(widest, spanOf(item.placement(axis)));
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
    try sizeIntrinsic(tree, layout, gpa, axis, template, space, true);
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
/// most that any of them contributes there. Items that may go in any track and
/// span as many share a copy at each place, since the tracks take the largest
/// contribution alone (§optimized-track-sizing).
fn gather(tree: Tree, layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, is_free: bool) Allocator.Error!void {
    const index = @backingInt(axis);
    const items = tree.itemsOf(layout);
    const tracks = layout.tracks[index].items;
    const copies = &layout.stack.copies;
    const has_sharers = layout.sharers[index].items.len != 0;
    if (has_sharers) try reachBaselines(tree, layout, gpa, axis, is_free);
    for (items, layout.view, layout.base..) |*item, *placed, number| {
        if (!layout.isSizing(placed, axis)) {
            if (placed.is_empty[index] and placed.sizer[index] == layout.depth) try holdEdges(tree, layout, gpa, axis, @intCast(number), is_free);
            continue;
        }
        const own, const own_extra = .{ placed.outer[index], placed.extra[index] };
        defer placed.outer[index], placed.extra[index] = .{ own, own_extra };
        const places = tree.placesOf(layout, axis, item, placed, is_free);
        const span = places.span;
        placed.extra[index] = places.extra;
        const is_plain = grid.isPlain(item, axis, layout.ownerTemplate(template, items, placed));
        const sharer = if (has_sharers) layout.sharerOf(axis, placed) else null;
        const is_anywhere = places.is_spread and places.starts.count() == tracks.len + 1 - span;
        // The copies of a span lie one after another from its first place.
        const first = if (!is_anywhere) copies.items.len else for (copies.items, 0..) |*copy, at| {
            if (copy.resolved[index] == .auto and copy.resolved[index].auto == span) break at;
        } else copies.items.len;
        if (first == copies.items.len) for (places.starts.start..places.starts.end) |start| {
            try addCopy(layout, gpa, index, .from(@intCast(start), span), .{});
            if (is_anywhere) copies.items[copies.items.len - 1].resolved[index] = .{ .auto = span };
        };
        var contribution: grid.Contribution = .{};
        var is_known = false;
        for (copies.items[first..][0..places.starts.count()], places.starts.start..) |*copy, start| {
            if (places.is_spread and holdsClosed(tracks[start..][0..span])) {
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

/// Counts what the subgrid at `number` keeps clear at its edges in each track
/// where one of them could be, as an item of no size there would take it
/// (css-grid-2 §subgrid-size-contribution).
fn holdEdges(tree: Tree, layout: *Layout, gpa: Allocator, axis: Axis, number: u32, is_free: bool) Allocator.Error!void {
    const index = @backingInt(axis);
    const placed = &tree.root.placed.items[number];
    const room = tree.roomOf(layout, axis, number, is_free);
    var edges = room.edges;
    // The items of a grid that stays where it is hold its edges.
    if (room.is_fixed and !room.has_lanes) for (&edges, placed.has_edge[index]) |*edge, has_item| {
        if (has_item) edge.* = 0;
    };
    if (layout.isTurned(axis)) std.mem.swap(f32, &edges[0], &edges[1]);
    if (room.span == 1) edges = .{ edges[0] + edges[1], 0 };
    if (room.is_fixed or room.span == 1) {
        for (room.tracks.start..room.tracks.end + 1 - room.span) |start| {
            for ([2]usize{ start, start + room.span - 1 }, edges) |at, edge| try holdTrack(layout, gpa, index, @intCast(at), edge);
        }
        return;
    }
    // No section says that each track counts the most that any of them would
    // where the subgrid finds its own, but the tests have it. An empty one
    // keeps the sides of its gaps clear too.
    const half = if (tree.root.subgrids.items[placed.child].view.len == 0) room.half else 0;
    const most = @max(edges[0] + half, edges[1] + half, if (room.span > 2) 2 * half else 0);
    for (room.tracks.start..room.tracks.end) |at| try holdTrack(layout, gpa, index, @intCast(at), most);
}

/// Has track `at` count `size`, what something of no size keeps clear in it.
fn holdTrack(layout: *Layout, gpa: Allocator, index: usize, at: u32, size: f32) Allocator.Error!void {
    if (size > 0) try addCopy(layout, gpa, index, .from(at, 1), .{ .minimum = size, .min_content = size, .max_content = size });
}

/// Whether one of `tracks` collapsed, so that no item goes in them unless it
/// declares it.
fn holdsClosed(tracks: []const grid.Track) bool {
    for (tracks) |*track| {
        if (track.is_collapsed) return true;
    }
    return false;
}

/// Finds for each track of `axis` how far the baselines lie inside it of the
/// items that align by one and could share that of the track
/// (§masonry-intrinsic-sizing).
fn reachBaselines(tree: Tree, layout: *Layout, gpa: Allocator, axis: Axis, is_free: bool) Allocator.Error!void {
    const index = @backingInt(axis);
    const reaches = &layout.baseline_reaches;
    try reaches.resize(gpa, layout.tracks[index].items.len);
    @memset(reaches.items, .{ -inf, -inf });
    for (layout.sharers[index].items) |*sharer| {
        const item = &tree.itemsOf(layout)[sharer.number];
        const placed = &layout.view[sharer.number];
        const places = tree.placesOf(layout, axis, item, placed, is_free);
        const own = placed.extra[index];
        defer placed.extra[index] = own;
        placed.extra[index] = places.extra;
        const reach = sharer.reach(axis, item, placed);
        for (places.starts.start..places.starts.end) |start| {
            const run: Run = .from(@intCast(start), places.span);
            if (grid.Sharer.isCyclic(axis, item, run, layout.tracks[index].items, layout.is_open[index])) continue;
            const most = &reaches.items[layout.sharedTrackIn(axis, sharer, run)][@intFromBool(sharer.baseline.is_high)];
            most.* = @max(most.*, reach);
        }
    }
}

/// Gives `sharer` the space that lines its baseline up with the others of the
/// tracks that `placed` says.
fn shim(layout: *const Layout, axis: Axis, sharer: *grid.Sharer, item: *const Item, placed: *const Placed) void {
    const index = @backingInt(axis);
    sharer.shim = null;
    if (grid.Sharer.isCyclic(axis, item, placed.outer[index], layout.tracks[index].items, layout.is_open[index])) return;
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

/// Readies `stack` for the first item, in a content box `size` long along the
/// stacking axis, or as long as its items for null. The gap takes a share of
/// `size`, and the items one of `room`.
fn begin(tree: Tree, layout: *Layout, gpa: Allocator, template: *const Template, room: ?f32, size: ?f32) Allocator.Error!void {
    const stack = &layout.stack;
    const axis = stack.axis.?;
    const tracks = tree.tracksOf(layout);
    const count = tracks.all.len;
    const lanes = template.lanes.?;
    try stack.lanes.resize(gpa, count);
    for (stack.lanes.items, 0..) |*lane, at| {
        lane.* = .{ .is_closed = tracks.at(if (stack.is_track_reversed) count - 1 - at else at).is_collapsed };
    }
    try stack.spots.resize(gpa, layout.view.len);
    stack.holes.clearRetainingCapacity();
    stack.cursor = 0;
    stack.extent = 0;
    stack.room = room;
    stack.has_share = template.gap(axis).isShare();
    for (tree.itemsOf(layout), layout.view) |*item, *placed| {
        if (!layout.owns(placed)) continue;
        if (item.size(axis).isShare() or item.minimum(axis).isShare() or item.maximum(axis).isShare()) stack.has_share = true;
    }
    stack.tolerance = if (lanes.tolerance == .auto) inf else @max(lanes.tolerance.resolve(sizeAcross(tree, layout)) orelse 0, 0);
    layout.gap[@backingInt(axis)] = grid.resolveGap(template.gap(axis), size);
}

/// The size of the content box of `layout` along its grid axis.
fn sizeAcross(tree: Tree, layout: *const Layout) f32 {
    const axis = layout.stack.axis.?.other();
    if (layout.self == Placed.none) return layout.size[@backingInt(axis)];
    return tree.items[layout.self].subgrid.?.content(axis, &tree.root.placed.items[layout.self]);
}

/// Gives item `number` the tracks where the shortest lanes are, and returns
/// whether they are others than it had.
fn choose(tree: Tree, layout: *Layout, number: u32) bool {
    const stack = &layout.stack;
    const index = @backingInt(stack.axis.?.other());
    const span = switch (layout.view[number].resolved[index]) {
        .definite => return false,
        .auto => |span| span,
    };
    return take(tree, layout, number, stack.turned(stack.find(span)));
}

fn take(tree: Tree, layout: *Layout, number: u32, run: Run) bool {
    const placed = &layout.view[number];
    const index = @backingInt(layout.stack.axis.?.other());
    if (std.meta.eql(placed.run[index], run)) return false;
    placed.run[index] = run;
    if (tree.root.has_subgrids) {
        const at = layout.base + number;
        tree.root.liftRange(tree.items, at, endOf(tree.items, at));
    } else placed.outer[index] = run;
    return true;
}

/// One past the last item inside item `number` of `items`, itself for one that
/// is no subgrid.
fn endOf(items: []const Item, number: usize) usize {
    return number + 1 + if (items[number].subgrid != null) grid.subgridCount(items, number) else 0;
}

/// Stacks item `number`, whose margin box is `outer` long, in its tracks, or
/// under dense packing in the highest space that holds it, and returns whether
/// that gave it other tracks, which it never does where `keeps_tracks`.
fn stackItem(tree: Tree, layout: *Layout, gpa: Allocator, number: u32, outer: f32, keeps_tracks: bool) Allocator.Error!bool {
    const stack = &layout.stack;
    const axis = stack.axis.?;
    const index = @backingInt(axis.other());
    const gap = layout.gap[@backingInt(axis)];
    const placed = &layout.view[number];
    const run = stack.turned(placed.run[index]);
    if (stack.is_dense and stack.holes.items.len != 0) {
        if (findSpace(tree, layout, keeps_tracks or placed.resolved[index] == .definite, run, outer)) |found| {
            try stack.fill(gpa, number, found.run, found.start, outer, gap);
            return take(tree, layout, number, stack.turned(found.run));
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
fn findSpace(tree: Tree, layout: *Layout, keeps_tracks: bool, run: Run, outer: f32) ?struct { run: Run, start: f32 } {
    const stack = &layout.stack;
    const end = stack.level(run) orelse return null;
    const tracks = tree.tracksOf(layout);
    const size = usedSize(stack, tracks, run);
    const first, const last = if (keeps_tracks) .{ run.start, run.start + 1 } else .{ 0, @as(u32, @intCast(stack.lanes.items.len)) + 1 - run.count() };
    var least = end;
    for ([2]bool{ false, true }) |is_final| {
        for (first..last) |at| {
            const other: Run = .from(@intCast(at), run.count());
            const skipped = if (@abs(usedSize(stack, tracks, other) - size) <= slack) stack.spaceIn(other, outer) else null;
            const start = skipped orelse if (at == run.start) end else continue;
            if (start > end) continue;
            if (is_final and start <= least + stack.tolerance) return if (skipped == null) null else .{ .run = other, .start = start };
            least = @min(least, start);
        }
    }
    return null;
}

/// The size of the tracks of the lanes `run`.
fn usedSize(stack: *const Stack, tracks: Tracks, run: Run) f32 {
    const turned = stack.turned(run);
    var size: f32 = 0;
    for (turned.start..turned.end) |at| size += tracks.at(at).base;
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
fn stackAcross(tree: Tree, layout: *Layout, gpa: Allocator, template: *const Template, space: Space) Allocator.Error!void {
    const items = tree.itemsOf(layout);
    try begin(tree, layout, gpa, template, space.size(), space.size());
    for (layout.order.items) |number| {
        _ = choose(tree, layout, number);
        const outer = outerSize(.horizontal, &items[number], &layout.view[number], layout.stack.room, space.constraint());
        _ = try stackItem(tree, layout, gpa, number, outer, false);
    }
}

/// Stacks the items down, once the columns are placed: asks `context` for the
/// height of each at the width of the columns it finds, which `context` first
/// lays it out in where they are others than before. `root` lays out the grid
/// that `layout` is in, itself for one of its own.
pub fn stackDown(root: *Layout, layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, context: anytype) !void {
    const tree: Tree = .of(root, layout, items);
    layout.sharers[1].clearRetainingCapacity();
    try begin(tree, layout, gpa, template, layout.stack.room, layout.stack.room);
    var is_moved = false;
    for (layout.order.items) |number| {
        const placed = &layout.view[number];
        if (choose(tree, layout, number)) {
            is_moved = true;
            try moveAcross(tree, layout, gpa, template, number, context);
        }
        if (placed.child == Placed.none) {
            const height = try context.height(layout.base + number, placed.size[0]);
            placed.content[1] = .{ height, height };
        }
        if (try stackItem(tree, layout, gpa, number, outerSize(.vertical, &items[number], placed, layout.stack.room, null), false)) {
            is_moved = true;
            try moveAcross(tree, layout, gpa, template, number, context);
        }
    }
    if (is_moved) root.stack.is_moved = true;
}

/// Lines the items of each column of the grid of `root` up by their baselines
/// again, and those of its subgrids, once stacking gave some of them other
/// columns.
pub noinline fn realign(root: *Layout, gpa: Allocator, template: *const Template, items: []const Item, context: anytype) !void {
    try realignOwn(root, root, gpa, template, items, context);
    for (items, 0..) |*item, number| {
        const subgrid = item.subgrid orelse continue;
        if (subgrid.columns) continue;
        const own = items[number + 1 ..][0..grid.subgridCount(items, number)];
        try realignOwn(root, &root.subgrids.items[root.view[number].child], gpa, &subgrid.template, own, context);
    }
    root.stack.is_moved = false;
}

fn realignOwn(root: *Layout, layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, context: anytype) !void {
    if (layout.sharers[0].items.len == 0 or layout.stack.axis == .horizontal) return;
    try layout.shimBaselines(gpa, .horizontal, template, items, true);
    const tree: Tree = .of(root, layout, items);
    for (layout.sharers[0].items) |*sharer| try moveAcross(tree, layout, gpa, template, sharer.number, context);
}

/// What asking `Context` for the size of an item fails with, or memory.
fn Failure(Context: type) type {
    const Result = @typeInfo(@TypeOf(Context.height)).@"fn".return_type.?;
    return switch (@typeInfo(Result)) {
        .error_union => |result| result.error_set || Allocator.Error,
        else => Allocator.Error,
    };
}

/// Tells `context` that item `number` now goes at `rect` across, and has it
/// lay the item out there, with what it holds where it `is_whole`. A context
/// whose items hold nothing to lay out declares no `placeAcross`.
fn layAcross(context: anytype, number: usize, rect: grid.Rect, is_whole: bool) Failure(@TypeOf(context))!void {
    if (comptime !std.meta.hasMethod(@TypeOf(context), "placeAcross")) return;
    context.placeAcross(number, rect);
    try context.layAcross(number, is_whole);
}

/// Gives item `number` its place in the columns that stacking found for it,
/// and where it is another than before, lays out what it holds there again.
fn moveAcross(tree: Tree, layout: *Layout, gpa: Allocator, template: *const Template, number: u32, context: anytype) Failure(@TypeOf(context))!void {
    const root = tree.root;
    const first = layout.base + number;
    const last = endOf(tree.items, first);
    const moved = &root.placed.items[first];
    const offset, const size = .{ moved.offset[0], moved.size[0] };
    const sizer = tree.sizerOf(layout, .horizontal);
    const items = tree.itemsOf(sizer);
    // Where the content box of the grid that sizes the columns starts.
    const base = if (sizer.self == Placed.none) 0 else root.placed.items[sizer.self].offset[0] + tree.items[sizer.self].subgrid.?.insets.left;
    for (first..last) |at| {
        if (at != first) {
            // A gap that is a share of the subgrid has its size only now.
            const subgrid = tree.items[at - 1].subgrid orelse continue;
            if (!root.has_share_gap or !subgrid.columns or !root.regap(.horizontal, tree.items, at - 1)) continue;
            root.liftRange(tree.items, at, last);
        }
        for (tree.items[at..last], root.placed.items[at..last]) |*item, *placed| {
            if (placed.sizer[0] != sizer.depth) continue;
            if (!placed.is_empty[0]) settle(sizer, .horizontal, template, items, item, placed);
            sizer.placeInTracks(.horizontal, template, items, item, placed);
            placed.offset[0] += base;
        }
    }
    if (moved.offset[0] == offset and moved.size[0] == size) return;
    if (last > first + 1) try root.arrangeSubgrids(gpa, .horizontal, tree.items, first, last);
    for (tree.items[first..last], first..) |*item, at| {
        try layAcross(context, at, root.itemRect(at), item.subgrid == null);
    }
    if (last > first + 1) try root.measureSubgrids(gpa, .vertical, tree.items, first, last, context);
}

/// Stacks the items down again in the tracks they have, in a content box
/// `size` high, with their shares taken of `room`.
fn restack(tree: Tree, layout: *Layout, gpa: Allocator, template: *const Template, room: ?f32, size: f32) Allocator.Error!void {
    const items = tree.itemsOf(layout);
    try begin(tree, layout, gpa, template, room, size);
    for (layout.order.items) |number| {
        const outer = outerSize(.vertical, &items[number], &layout.view[number], room, null);
        _ = try stackItem(tree, layout, gpa, number, outer, true);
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
    stack.is_reversed = is_turned;
    const free = size - stack.extent;
    const content = template.content(axis);
    const origin = css_alignment.ofStack(content, way).offset(free);
    // The last items reach to the end of a content box that the range starts
    // in, though §masonry-align has them reach to the lowest of them.
    const end = switch (content) {
        .normal, .stretch, .space_between, .flow_start => @max(stack.extent, size),
        else => stack.extent,
    };
    stack.reach = if (is_turned) .{ origin + stack.extent - end, origin + stack.extent } else .{ origin, origin + end };
    layout.tracks[index].items[0].offset = origin;
    layout.tracks[index].items[0].base = stack.extent;
    layout.size[index] = size;
    for (layout.order.items) |number| {
        const item = &items[number];
        const placed = &layout.view[number];
        const spot = &stack.spots.items[number];
        const limit = @min(spot.limit, end);
        placed.area[index] = size;
        // `normal` gives an item the size of its content, but fills the area
        // across with a subgrid inside another, as no section says and the
        // tests have it.
        const normal: grid.SelfAlignment = if (axis == .horizontal and layout.self != Placed.none and item.subgrid != null) .stretch else .flow_start;
        alignItem(axis, template, item, placed, way, normal, spot.outer, stack.room, limit - spot.start);
        placed.offset[index] += base + origin + if (is_turned) stack.extent - limit else spot.start;
    }
}

/// Where item `number` starts and ends along the stacking axis, from the start
/// of the content box, before its self-alignment moves it.
pub fn rangeOf(layout: *const Layout, number: usize) [2]f32 {
    const stack = &layout.stack;
    const spot = &stack.spots.items[number];
    const origin = layout.tracks[@backingInt(stack.axis.?)].items[0].offset;
    const start = origin + if (stack.is_reversed) stack.extent - spot.start - spot.outer else spot.start;
    return .{ start, start + spot.outer };
}

/// Sizes and places an item along the stacking axis, `area` long from the
/// gap before it to the one after, where its content gives its margin box a
/// length of `outer`. `normal` is what it aligns as where it declares nothing.
fn alignItem(axis: Axis, template: *const Template, item: *const Item, placed: *Placed, way: css_alignment.Way, normal: grid.SelfAlignment, outer: f32, room: ?f32, area: f32) void {
    const index = @backingInt(axis);
    const width = placed.area[0];
    const margins = [2]grid.Length{ item.margin.start(axis), item.margin.end(axis) };
    const before = (margins[0].resolve(width) orelse 0) + placed.extra[index][0];
    const after = (margins[1].resolve(width) orelse 0) + placed.extra[index][1];
    const is_auto_margin = margins[0] == .auto or margins[1] == .auto;
    const alignment = switch (item.declaredAlignment(axis, template)) {
        .auto, .normal => normal,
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

const testing = std.testing;

/// Items whose content is a box of a width and a height.
const Boxes = struct {
    sizes: []const [2]f32,

    pub fn width(boxes: Boxes, item: usize, _: grid.Intrinsic, _: ?f32) error{}!f32 {
        return boxes.sizes[item][0];
    }

    pub fn height(boxes: Boxes, item: usize, _: f32) error{}!f32 {
        return boxes.sizes[item][1];
    }
};

/// A track list of `count` tracks of `size`.
fn repeated(comptime count: u32, comptime size: grid.TrackSize) []const TrackPart {
    return &.{.{ .repeat = .{ .count = .{ .times = count }, .parts = &.{.{ .track = size }} } }};
}

/// Lays `items` out in a content box of `spaces` and compares where each goes:
/// its `x`, `y`, `w` and `h`.
fn expectStacked(expected: []const [4]f32, template: Template, items: []const Item, spaces: [2]Space, sizes: []const [2]f32) !void {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, items, spaces, Boxes{ .sizes = sizes });
    for (expected, 0..) |at, number| {
        errdefer std.debug.print("item {d}: {any}\n", .{ number, layout.itemRect(number) });
        const rect = layout.itemRect(number);
        try testing.expectEqual(at, .{ rect.x, rect.y, rect.w, rect.h });
    }
}

const three: Template = .{ .columns = repeated(3, .fixed(100)), .lanes = .{ .tolerance = .zero } };
const in_three: [2]Space = .{ .definite(300), .max_content };

test "§masonry-layout-algorithm: each item goes in the shortest lane, after the gap" {
    var template = three;
    template.row_gap = .{ .fixed = 10 };
    try expectStacked(&.{
        .{ 0, 0, 100, 50 },
        .{ 100, 0, 100, 80 },
        .{ 200, 0, 100, 30 },
        .{ 200, 40, 100, 40 },
        .{ 0, 60, 100, 20 },
    }, template, &@as([5]Item, @splat(.{})), in_three, &.{ .{ 0, 50 }, .{ 0, 80 }, .{ 0, 30 }, .{ 0, 40 }, .{ 0, 20 } });
}

test "§masonry-layout-algorithm: lanes within the tolerance count as level, and the first after the last item is next" {
    var template = three;
    template.lanes.?.tolerance = .{ .fixed = 30 };
    try expectStacked(&.{
        .{ 0, 0, 100, 25 },
        .{ 100, 0, 100, 20 },
        .{ 200, 0, 100, 30 },
        .{ 0, 25, 100, 10 },
        .{ 100, 20, 100, 10 },
    }, template, &@as([5]Item, @splat(.{})), in_three, &.{ .{ 0, 25 }, .{ 0, 20 }, .{ 0, 30 }, .{ 0, 10 }, .{ 0, 10 } });
}

test "§masonry-layout-algorithm: an item across several lanes starts under the longest, and dense packing fills the space it leaves" {
    const items: []const Item = &.{ .{}, .{ .column = .lines(1, 3) }, .{ .column = .at(2) } };
    const sizes: []const [2]f32 = &.{ .{ 0, 50 }, .{ 0, 20 }, .{ 0, 30 } };
    try expectStacked(&.{ .{ 0, 0, 100, 50 }, .{ 0, 50, 200, 20 }, .{ 100, 70, 100, 30 } }, three, items, in_three, sizes);
    var dense = three;
    dense.lanes.?.is_dense = true;
    try expectStacked(&.{ .{ 0, 0, 100, 50 }, .{ 0, 50, 200, 20 }, .{ 100, 0, 100, 30 } }, dense, items, in_three, sizes);
}

test "§grid-lanes-direction-property: the items stack from the end, or take the last lanes first" {
    const sizes: []const [2]f32 = &.{ .{ 0, 50 }, .{ 0, 80 }, .{ 0, 30 }, .{ 0, 10 } };
    const items: []const Item = &@as([4]Item, @splat(.{}));
    var from_end = three;
    from_end.lanes.?.is_fill_reversed = true;
    try expectStacked(&.{ .{ 0, 30, 100, 50 }, .{ 100, 0, 100, 80 }, .{ 200, 50, 100, 30 }, .{ 200, 40, 100, 10 } }, from_end, items, in_three, sizes);
    var from_last = three;
    from_last.lanes.?.is_track_reversed = true;
    try expectStacked(&.{ .{ 200, 0, 100, 50 }, .{ 100, 0, 100, 80 }, .{ 0, 0, 100, 30 }, .{ 0, 30, 100, 10 } }, from_last, items, in_three, sizes);
}

test "§grid-lanes-direction-property: rows alone have the items stack across" {
    const template: Template = .{ .rows = repeated(2, .fixed(40)), .column_gap = .{ .fixed = 5 }, .lanes = .{ .tolerance = .zero } };
    try expectStacked(&.{
        .{ 0, 0, 60, 40 },
        .{ 0, 40, 20, 40 },
        .{ 25, 40, 30, 40 },
        .{ 60, 40, 10, 40 },
    }, template, &@as([4]Item, @splat(.{})), .{ .max_content, .max_content }, &.{ .{ 60, 10 }, .{ 20, 10 }, .{ 30, 10 }, .{ 10, 10 } });
}

test "§track-sizing: an item that finds its own lane counts in every one, and one that declares its lane in that alone" {
    const template: Template = .{ .columns = repeated(3, .auto), .lanes = .{} };
    const items: []const Item = &.{ .{}, .{ .column = .at(2) } };
    try expectStacked(&.{ .{ 0, 0, 30, 10 }, .{ 30, 0, 80, 10 } }, template, items, .{ .max_content, .max_content }, &.{ .{ 30, 10 }, .{ 80, 10 } });
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const size = try layout.layOut(testing.allocator, &template, items, .{ .max_content, .max_content }, Boxes{ .sizes = &.{ .{ 30, 10 }, .{ 80, 10 } } });
    try testing.expectEqual(140, size.w);
}

test "§intrinsic-repeat: a repeat of tracks that the items size repeats as often as the largest item has room" {
    const template: Template = .{ .columns = &.{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .auto }} } }}, .lanes = .{}, .justify_content = .start };
    try expectStacked(&.{ .{ 0, 0, 60, 10 }, .{ 60, 0, 60, 10 }, .{ 120, 0, 60, 10 }, .{ 0, 10, 60, 10 } }, template, &@as([4]Item, @splat(.{})), .{ .definite(200), .max_content }, &.{ .{ 60, 10 }, .{ 40, 10 }, .{ 50, 10 }, .{ 20, 10 } });
}

test "§repeat-auto-fit: the tracks that no item is expected in collapse" {
    const template: Template = .{ .columns = &.{.{ .repeat = .{ .count = .auto_fit, .parts = &.{.{ .track = .fixed(100) }} } }}, .lanes = .{}, .justify_content = .end };
    try expectStacked(&.{ .{ 100, 0, 100, 10 }, .{ 200, 0, 100, 10 } }, template, &@as([2]Item, @splat(.{})), in_three, &.{ .{ 0, 10 }, .{ 0, 10 } });
}

test "§masonry-align: an item aligns in the space up to the next one, and the last in what is left of the content box" {
    const items: []const Item = &.{ .{ .align_self = .end }, .{ .column = .at(2) }, .{ .column = .lines(1, 3) }, .{ .column = .at(1), .align_self = .stretch } };
    try expectStacked(&.{ .{ 0, 40, 100, 10 }, .{ 100, 0, 100, 50 }, .{ 0, 50, 200, 20 }, .{ 0, 70, 100, 130 } }, three, items, .{ .definite(300), .definite(200) }, &.{ .{ 0, 10 }, .{ 0, 50 }, .{ 0, 20 }, .{ 0, 5 } });
}

test "§masonry-content-align: the stacked items align as one in a taller content box" {
    var template = three;
    template.align_content = .center;
    try expectStacked(&.{ .{ 0, 75, 100, 50 }, .{ 100, 75, 100, 10 } }, template, &@as([2]Item, @splat(.{})), .{ .definite(300), .definite(200) }, &.{ .{ 0, 50 }, .{ 0, 10 } });
}

test "§subgrids: an axis that a subgrid takes from the stacking axis stacks, and the other has the tracks of its parent" {
    const nested: grid.Subgrid = nested: {
        var own: grid.Subgrid = .{ .columns = true, .rows = true, .count = 3 };
        _ = join(&own, .vertical);
        break :nested own;
    };
    const items: []const Item = &.{ .{}, .{ .column = .lines(2, 4), .subgrid = &nested }, .{}, .{}, .{} };
    try expectStacked(&.{
        .{ 0, 0, 100, 15 },
        .{ 100, 0, 200, 40 },
        .{ 100, 0, 100, 30 },
        .{ 200, 0, 100, 10 },
        .{ 200, 10, 100, 30 },
    }, three, items, in_three, &.{ .{ 0, 15 }, .{ 0, 0 }, .{ 0, 30 }, .{ 0, 10 }, .{ 0, 30 } });
}

test "a container of lanes laid out again allocates nothing" {
    const template: Template = .{ .columns = repeated(4, .auto), .row_gap = .{ .fixed = 4 }, .lanes = .{ .is_dense = true } };
    var items: [64]Item = @splat(.{});
    var sizes: [64][2]f32 = undefined;
    for (&items, &sizes, 0..) |*item, *size, i| {
        size.* = .{ 20, @floatFromInt(10 + ((i * 7) % 50)) };
        if (i % 9 == 4) item.column = .span(2);
    }
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var layout: Layout = .empty;
    defer layout.deinit(gpa);
    _ = try layout.layOut(gpa, &template, &items, in_three, Boxes{ .sizes = &sizes });
    const before = failing.allocations;
    for (0..3) |_| {
        // Another height has every item stacked anew.
        sizes[5][1] += 3;
        _ = try layout.layOut(gpa, &template, &items, in_three, Boxes{ .sizes = &sizes });
    }
    try testing.expectEqual(before, failing.allocations);
}
