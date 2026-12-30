//! A virtual list whose rows have different heights, as gpui's `list()`. A
//! body declares one with `Ui.measuredList`, and inside it only the rows the
//! result names, and says with `Ui.replaceRows` when rows change other than
//! at the end. The scroll position is a row and a distance into it, so a row
//! above it whose height becomes known moves nothing on screen.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const geometry = @import("geometry.zig");
const scroll = @import("scroll.zig");
const selection = @import("selection.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Ui = @import("Ui.zig");
const Core = @import("Window.zig");

/// What `Ui.measuredList` takes.
pub const Options = struct {
    /// How many rows the list has.
    count: usize,
    /// The height, in logical pixels, that the list takes a row to have
    /// while it has laid out none of its rows. Once it has, a row it has
    /// not laid out counts as the mean of those it has.
    estimate: f32 = 24,
    /// How many rows the body declares past each edge of what shows, beyond
    /// the one row on each side that the keyboard's focus moves to. A scroll
    /// that stays inside them runs no body.
    overscan: u32 = 4,
    /// Where rows that do not fill the list stand, and where a list that no
    /// frame has shown starts.
    alignment: Alignment = .top,
    /// Whether a list at its end stays there.
    follow: Follow = .none,
    /// The container: how it sizes, its padding, and what it paints. The
    /// list lays its rows out in a column with no gap between them, and
    /// scrolls them up and down, or also to the side when this scrolls
    /// along both axes or to the side.
    box: style.Box = .{ .width = .fill, .height = .fill },
};

/// Where rows that do not fill a list stand, as gpui's `ListAlignment`
/// says.
pub const Alignment = enum {
    /// At the top, and a new list shows its first row.
    top,
    /// At the bottom, as a chat's messages do. A new list shows its last
    /// row, and a list that shows its end keeps showing it as rows arrive,
    /// as one that follows its end does.
    bottom,
};

/// Whether a list follows its end, as gpui's `FollowMode` says.
pub const Follow = enum {
    /// It stays where it was scrolled to.
    none,
    /// While it shows its end, it keeps showing it as rows arrive and as
    /// its last rows grow. A scroll up stops that, and a scroll back to the
    /// end starts it again. A new list starts at its end.
    end,
};

/// Where a list is scrolled to: the row at the top of what shows and how
/// far down into it the top is, or the list's end, which keeps the bottom
/// of its last row at the bottom whatever the rows' heights become. gpui's
/// `ListOffset` is the first, with the count for a row as the second. The
/// distance is below zero only for the first row, in the padding above it.
pub const Anchor = struct {
    row: u32 = 0,
    within: f32 = 0,
    is_end: bool = false,
};

/// A list's rows that show, and the rows a body declares: those, one more
/// on each side, and the overscan.
pub const Rows = struct {
    shown: Tape.List.Rows,
    declared: Tape.List.Rows,
};

/// A row that a body asked to show whole, and where it was then.
pub const Reveal = struct {
    row: u32,
    /// Above what showed, below it, or among it, which tells the least
    /// distance to scroll: to put it at the top, at the bottom, or the
    /// least that shows it whole.
    side: enum { above, below, near } = .near,
    /// Whether the list glides to the row or is there at once, as
    /// `Ui.ScrollOptions` says.
    behavior: scroll.Behavior = .auto,
};

/// The most rows a list counts as showing, so that rows of no height make
/// a walk that ends.
const most_shown = 4096;

/// The most lists that went whose places a window keeps. When one more
/// goes, the list that went first is dropped, with its heights.
pub const most_gone = 64;

/// The heights of a list's rows, the sum of every run from the first row,
/// and the row at each height. A row whose height no frame has measured
/// counts as `estimate`.
///
/// A Fenwick tree over the rows, kept beside each row's own height: the
/// node at place `k`, counted from one, holds the rows from `k` less its
/// lowest set bit up to `k`. It keeps the known heights' sum and how many
/// are known, and the estimate goes over the rest when a sum is read.
pub const Heights = struct {
    rows: std.ArrayList(Row) = .empty,
    /// The sum of every known height, and how many rows are known.
    known_sum: f64 = 0,
    known_count: u32 = 0,
    /// What a row counts as while no row is known.
    fallback: f32 = 24,

    pub const empty: Heights = .{};

    /// What `height` of a row holds while no frame has measured it.
    pub const unknown: f32 = -1;

    const Row = struct {
        /// The node of the tree at this place: the sum of the known heights
        /// it holds, and how many of its rows are known.
        sum: f64,
        count: u32,
        /// The row's own height, or `unknown`.
        height: f32,

        const blank: Row = .{ .sum = 0, .count = 0, .height = unknown };
    };

    pub fn deinit(heights: *Heights, gpa: Allocator) void {
        heights.rows.deinit(gpa);
        heights.* = undefined;
    }

    /// How many rows there are.
    pub fn len(heights: *const Heights) u32 {
        return @intCast(heights.rows.items.len);
    }

    /// What a row that no frame has measured counts as: the mean of the
    /// rows that one has, or `fallback` while none has.
    pub fn estimate(heights: *const Heights) f32 {
        if (heights.known_count == 0) return heights.fallback;
        return @floatCast(heights.known_sum / @as(f64, @floatFromInt(heights.known_count)));
    }

    /// Whether a frame measured row `row`.
    pub fn isKnown(heights: *const Heights, row: u32) bool {
        return heights.rows.items[row].height != unknown;
    }

    /// The height of row `row`, as measured or as estimated.
    pub fn height(heights: *const Heights, row: u32) f32 {
        const own = heights.rows.items[row].height;
        return if (own != unknown) own else heights.estimate();
    }

    /// Makes row `row` as tall as `measured`, which is zero or more.
    pub fn set(heights: *Heights, row: u32, measured: f32) void {
        assert(measured >= 0);
        const own = &heights.rows.items[row].height;
        if (own.* == measured) return;
        var sum: f64 = measured;
        var count: i64 = 1;
        if (own.* != unknown) {
            sum -= own.*;
            count = 0;
        }
        own.* = measured;
        heights.known_sum += sum;
        heights.known_count = @intCast(@as(i64, heights.known_count) + count);
        const nodes = heights.rows.items;
        var k: usize = @as(usize, row) + 1;
        while (k <= nodes.len) : (k += lowBit(k)) {
            nodes[k - 1].sum += sum;
            nodes[k - 1].count = @intCast(@as(i64, nodes[k - 1].count) + count);
        }
    }

    /// Gives the list `count` rows: the rows past it go, and the rows it
    /// adds at the end are unknown, as rows that arrive at the end of a log
    /// are.
    pub fn resize(heights: *Heights, gpa: Allocator, count: u32) Allocator.Error!void {
        const old = heights.len();
        if (count <= old) return heights.shrinkRetainingCapacity(count);
        try heights.rows.ensureTotalCapacity(gpa, count);
        // Many rows at once cost less built over again than one at a time.
        if (count - old > old / 8) {
            heights.rows.appendNTimesAssumeCapacity(.blank, count - old);
            heights.rebuild();
            return;
        }
        for (old..count) |_| heights.appendUnknownAssumeCapacity();
    }

    /// Keeps the first `count` rows, which are no more than there are.
    pub fn shrinkRetainingCapacity(heights: *Heights, count: u32) void {
        for (heights.rows.items[count..]) |row| {
            if (row.height == unknown) continue;
            heights.known_sum -= row.height;
            heights.known_count -= 1;
        }
        // A node holds rows before it and none after, so the nodes that stay
        // hold only rows that stay.
        heights.rows.shrinkRetainingCapacity(count);
    }

    /// Adds an unknown row at the end, whose node holds the rows before it
    /// that its place covers.
    fn appendUnknownAssumeCapacity(heights: *Heights) void {
        const k = heights.rows.items.len + 1;
        var node: Row = .blank;
        const stop = k - lowBit(k);
        var j = k - 1;
        while (j > stop) : (j -= lowBit(j)) {
            node.sum += heights.rows.items[j - 1].sum;
            node.count += heights.rows.items[j - 1].count;
        }
        heights.rows.appendAssumeCapacity(node);
    }

    /// Replaces the `len` rows from `start` with `count` unknown rows, as
    /// `std.ArrayList.replaceRange` replaces items.
    pub fn replaceRange(heights: *Heights, gpa: Allocator, start: u32, length: u32, count: u32) Allocator.Error!void {
        assert(start + length <= heights.len());
        if (start + length == heights.len()) {
            heights.shrinkRetainingCapacity(start);
            return heights.resize(gpa, start + count);
        }
        for (heights.rows.items[start..][0..length]) |row| {
            if (row.height == unknown) continue;
            heights.known_sum -= row.height;
            heights.known_count -= 1;
        }
        const old = heights.rows.items.len;
        const new = old - length + count;
        try heights.rows.ensureTotalCapacity(gpa, new);
        const tail = old - (start + length);
        heights.rows.items.len = @max(old, new);
        const items = heights.rows.items;
        @memmove(items[start + count ..][0..tail], items[start + length ..][0..tail]);
        @memset(items[start..][0..count], .blank);
        heights.rows.items.len = new;
        heights.rebuild();
    }

    /// Moves every row `by` places down the list, or up when `by` is
    /// negative, as rows that came in front of them or went from there
    /// would, and keeps how many rows there are: rows moved past an end go,
    /// and those left at the other end are unknown. It moves the rows with
    /// `@memmove`, as `replaceRangeAssumeCapacity` of std/array_list.zig
    /// moves the tail, and so allocates nothing.
    pub fn shift(heights: *Heights, by: i64) void {
        const items = heights.rows.items;
        const moved: usize = @intCast(@min(@abs(by), items.len));
        const kept = items.len - moved;
        for (if (by > 0) items[kept..] else items[0..moved]) |row| {
            if (row.height == unknown) continue;
            heights.known_sum -= row.height;
            heights.known_count -= 1;
        }
        if (by > 0) {
            @memmove(items[moved..], items[0..kept]);
            @memset(items[0..moved], .blank);
        } else {
            @memmove(items[0..kept], items[moved..]);
            @memset(items[kept..], .blank);
        }
        heights.rebuild();
    }

    /// Builds every node again from the rows' own heights, in one pass.
    fn rebuild(heights: *Heights) void {
        const nodes = heights.rows.items;
        for (nodes) |*node| {
            const known = node.height != unknown;
            node.sum = if (known) node.height else 0;
            node.count = @intFromBool(known);
        }
        for (1..nodes.len + 1) |k| {
            const parent = k + lowBit(k);
            if (parent > nodes.len) continue;
            nodes[parent - 1].sum += nodes[k - 1].sum;
            nodes[parent - 1].count += nodes[k - 1].count;
        }
    }

    /// The height of the rows before row `row`, which is where it starts.
    pub fn prefix(heights: *const Heights, row: u32) f64 {
        const nodes = heights.rows.items;
        var sum: f64 = 0;
        var count: u64 = 0;
        var k: usize = row;
        while (k > 0) : (k -= lowBit(k)) {
            sum += nodes[k - 1].sum;
            count += nodes[k - 1].count;
        }
        return sum + (@as(f64, @floatFromInt(row - count)) * heights.estimate());
    }

    /// The height of every row.
    pub fn total(heights: *const Heights) f64 {
        const unknown_rows: f64 = @floatFromInt(heights.len() - heights.known_count);
        return heights.known_sum + (unknown_rows * heights.estimate());
    }

    /// The row whose box holds the height `y` from the top of the first
    /// row, and how far into it `y` is, or the end past the last row. A
    /// height above the first row is in it, that far above its top.
    pub fn locate(heights: *const Heights, y: f64) Anchor {
        if (y <= 0) return .{ .within = @floatCast(y) };
        const nodes = heights.rows.items;
        const mean: f64 = heights.estimate();
        var at: usize = 0;
        var below: f64 = 0;
        var step: usize = if (nodes.len == 0) 0 else std.math.floorPowerOfTwo(usize, nodes.len);
        while (step > 0) : (step >>= 1) {
            const k = at + step;
            if (k > nodes.len) continue;
            const node = nodes[k - 1];
            const span = node.sum + (@as(f64, @floatFromInt(step - node.count)) * mean);
            if (below + span > y) continue;
            at = k;
            below += span;
        }
        if (at >= nodes.len) return .{ .row = heights.len(), .is_end = true };
        return .{ .row = @intCast(at), .within = @floatCast(y - below) };
    }

    fn lowBit(k: usize) usize {
        return k & (~k +% 1);
    }
};

/// What zui keeps for each measured list of a window, by the list's key:
/// the lists that show, and the places of the `most_gone` lists that went
/// last, for the next list declared under each key.
pub const Store = struct {
    states: std.array_hash_map.Auto(Tape.Key, State) = .empty,
    /// How many of `states` are of lists that went.
    gone: u32 = 0,
    /// How many times a list of the window went, which numbers each going,
    /// so that the list that went first is the first dropped.
    goings: u64 = 0,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        for (store.states.values()) |*state| state.heights.deinit(gpa);
        store.states.deinit(gpa);
        store.* = undefined;
    }

    /// Keeps `state`, of a list that went, until a list is declared under
    /// its key again or `most_gone` others went after it.
    fn keepGone(store: *Store, state: *State) void {
        state.went = store.goings;
        state.kept = null;
        store.goings += 1;
        store.gone += 1;
    }

    /// Takes back `state`, of a list that went, for the list declared under
    /// its key. Its clip is new and stands at 0, which says nothing of where
    /// the list is, so no scroll is read from it until a paint places the
    /// rows.
    fn takeBack(store: *Store, state: *State) void {
        state.went = null;
        store.gone -= 1;
        state.is_placed = false;
        state.is_back = true;
    }

    /// Drops the lists that went first while more than `most_gone` went.
    fn dropFirstGone(store: *Store, gpa: Allocator) void {
        while (store.gone > most_gone) {
            const states = store.states.values();
            var first: usize = 0;
            var first_went: u64 = std.math.maxInt(u64);
            for (states, 0..) |state, at| {
                const went = state.went orelse continue;
                if (went >= first_went) continue;
                first = at;
                first_went = went;
            }
            states[first].heights.deinit(gpa);
            store.states.swapRemoveAt(first);
            store.gone -= 1;
        }
    }
};

/// What zui keeps for one measured list.
pub const State = struct {
    heights: Heights = .empty,
    anchor: Anchor = .{},
    /// The view that declares the list, its key, and its `renders` the last
    /// time it did.
    view: u32,
    view_key: Tape.Key,
    renders: u32,
    follow: Follow = .none,
    alignment: Alignment = .top,
    /// The rows the last render declared, and how far down the clip's
    /// content the first of them stood at the last paint.
    rows: Tape.List.Rows = .{},
    top: f32 = 0,
    /// What the last paint found of `Tape.List.reach_top` and
    /// `reach_bottom`, which a render that declares the same rows keeps.
    reach_top: f32 = -std.math.inf(f32),
    reach_bottom: f32 = std.math.inf(f32),
    /// The offset the last paint left the list at, and the most offset its
    /// content allowed then. A scroll moves the offset with no word to the
    /// list, so an offset that differs is one a scroll moved, whose anchor
    /// comes from where that paint put the rows.
    anchored_at: f32 = 0,
    limit: f32 = 0,
    /// A row that a body asked to show whole, which the next paint that has
    /// it scrolls to.
    reveal: ?Reveal = null,
    /// Whether a paint has placed the rows of `rows` since a replacement
    /// that moved them, so that `top` says where they are.
    is_placed: bool = false,
    /// Whether no paint has measured the list.
    is_new: bool = true,
    /// The number of its going, while no render declares the list: since
    /// its view went, or since a render of its view left it out.
    went: ?u64 = null,
    /// The anchor's row as the list's view left it when it went, which the
    /// list looks for among the rows it declares when it comes back.
    kept: ?Kept = null,
    /// Whether the list came back, or an element that is not displayed holds
    /// it, and no paint has placed it since, so that each render puts its
    /// clip at the anchor.
    is_back: bool = false,

    /// The row at the top of a list whose view went, by the key its body
    /// gave the row's element, as `Ui.mount` and `Ui.open` give one.
    pub const Kept = struct {
        key: Tape.Key,
        /// Where `heights` holds the row's height: its place when the list
        /// went, moved by `replaceRows` and by rows the list took to have
        /// come in front of it.
        row: u32,
        /// How far down the row the list's top stood.
        within: f32,
        /// How many rows the list had then, or after the last `replaceRows`
        /// since: more when it comes back are rows nobody told it of.
        count: u32,
    };

    /// The rows that show when the list scrolls to `anchor` in a clip whose
    /// rows have `room` to stand in, and the rows a body declares for that,
    /// `overscan` and one more past each edge.
    pub fn window(state: *const State, anchor: Anchor, room: f32, overscan: u32) Rows {
        const heights = &state.heights;
        const count = heights.len();
        var shown: Tape.List.Rows = .{};
        if (anchor.is_end or anchor.row >= count) {
            shown.end = count;
            shown.first = rowsAbove(heights, count, room);
        } else {
            var filled = -anchor.within;
            var end = anchor.row;
            while (end < count and filled < room and end - anchor.row < most_shown) : (end += 1) filled += heights.height(end);
            shown = .{ .first = anchor.row, .end = end };
            // Rows that end above the list's bottom pull in the rows before
            // the anchor, as gpui's list walks up when its rows do not fill
            // it.
            if (filled < room) shown.first = rowsAbove(heights, anchor.row, room - filled);
            // An anchor above its row's top shows the rows there.
            if (anchor.within < 0) shown.first = @min(shown.first, rowsAbove(heights, anchor.row, -anchor.within));
        }
        const margin = overscan +| 1;
        return .{ .shown = shown, .declared = .{ .first = shown.first -| margin, .end = @min(shown.end +| margin, count) } };
    }

    /// The anchor that puts the bottom of row `row` at the bottom of a clip
    /// whose rows have `room` to stand in, by the heights known now.
    fn anchorBelow(state: *const State, row: u32, room: f32) Anchor {
        const heights = &state.heights;
        var filled: f32 = 0;
        var first = row + 1;
        while (first > 0 and filled < room and row + 1 - first < most_shown) {
            first -= 1;
            filled += heights.height(first);
        }
        return .{ .row = first, .within = @max(filled - room, 0) };
    }

    /// The anchor of the height `offset` down the clip's content, by where
    /// the last paint put the rows and the heights known now.
    fn locateOffset(state: *const State, offset: f32) Anchor {
        const y = state.heights.prefix(state.rows.first) + (offset - state.top);
        return state.heights.locate(y);
    }

    /// Takes the anchor from `offset` when a scroll moved the list there
    /// since the last paint, by where that paint put the rows.
    fn followScroll(state: *State, offset: f32) void {
        if (!state.is_placed or offset == state.anchored_at) return;
        state.anchor = anchorAt(state, offset, state.limit);
        state.anchored_at = offset;
    }

    /// The offset that shows the anchor, by the heights known now, when row
    /// `first` stands `top` down the clip's content and `bottom` of padding
    /// follows the last row: the top of the anchor's row and `within`, or
    /// for the end the content's height, which paint cuts to the most the
    /// content allows.
    fn offsetOf(state: *const State, first: u32, top: f32, bottom: f32) f32 {
        const heights = &state.heights;
        const before = heights.prefix(first);
        if (state.anchor.is_end) return top + @as(f32, @floatCast(heights.total() - before)) + bottom;
        return @max(top + @as(f32, @floatCast(heights.prefix(state.anchor.row) - before)) + state.anchor.within, 0);
    }
};

/// The first of the rows before row `end` that fill `room`, walking up.
fn rowsAbove(heights: *const Heights, end: u32, room: f32) u32 {
    var filled: f32 = 0;
    var first = end;
    while (first > 0 and filled < room and end - first < most_shown) {
        first -= 1;
        filled += heights.height(first);
    }
    return first;
}

/// Declares a measured list. `Ui` documents it as `measuredList`.
pub fn declare(ui: *Ui, id: Tape.Id, options: Options) Ui.List {
    var box = options.box;
    box.id = id;
    box.direction = .column;
    box.gap = 0;
    box.scroll = if (box.scroll.isHorizontal()) .both else .vertical;
    const node = ui.open(box);
    if (ui.err != null) return .{ .node = node, .first = 0, .end = 0, .row_height = 0 };
    const key = ui.nodes.items(.key)[@backingInt(node)];
    const count: u32 = @intCast(options.count);
    var space: f32 = 0;
    var rows: Tape.List.Rows = .{};
    switch (ui.mode) {
        .event => {
            // The rows the last render declared, which the event found the
            // list showing, and of them those that still exist.
            const tape = ui.core.tapeOf(ui.current);
            if (tape.clipByKey(key)) |clip| if (tape.clips.items[clip].list) |list| {
                const end = @min(list.rows.end, count);
                rows = .{ .first = @min(list.rows.first, end), .end = end };
            };
        },
        .render => {
            const declared = render(ui, key, options, box) catch |err| {
                ui.err = err;
                return .{ .node = node, .first = 0, .end = 0, .row_height = 0 };
            };
            rows = declared.rows;
            space = declared.space;
        },
    }
    // Stands for the rows before the first one declared, and for the room
    // above rows that stand at the bottom.
    ui.close(ui.open(.{ .height = .{ .fixed = space } }));
    return .{ .node = node, .first = rows.first, .end = rows.end, .row_height = 0, .key = key };
}

const Declared = struct { rows: Tape.List.Rows, space: f32 };

/// Chooses the rows a render declares, and keeps them with the list's clip.
fn render(ui: *Ui, key: Tape.Key, options: Options, box: style.Box) Allocator.Error!Declared {
    const core = ui.core;
    const count: u32 = @intCast(options.count);
    const clips = ui.tape.clips.items;
    const clip = &clips[clips.len - 1];
    const entry = try core.lists.states.getOrPut(core.gpa, key);
    if (!entry.found_existing) entry.value_ptr.* = .{ .view = ui.current, .view_key = ui.key, .renders = 0 };
    const state = entry.value_ptr;
    // A list that went and is declared again stands where it was.
    if (state.went != null) core.lists.takeBack(state);
    const views = core.views.slice();
    state.view = ui.current;
    state.view_key = views.items(.key)[ui.current];
    state.renders = views.items(.renders)[ui.current];
    state.follow = options.follow;
    state.alignment = options.alignment;
    state.heights.fallback = options.estimate;
    state.followScroll(clip.offset.y);
    try state.heights.resize(core.gpa, count);
    if (!state.anchor.is_end and state.anchor.row >= count) state.anchor = .{ .is_end = true };

    // A list that no frame has painted guesses that it is as tall as the
    // window. Paint measures it, and a list whose rows then fall short runs
    // again in the same frame.
    const extent = if (clip.rect.h > 0) clip.rect.h else core.scene.viewport.h;
    const room = @max(extent - box.padding.top - box.padding.bottom, 0);
    if (state.is_new) {
        // A new list shows its padding above the first row, or its end.
        state.anchor = .{ .within = -box.padding.top };
        if (options.alignment == .bottom or options.follow == .end) state.anchor = .{ .is_end = true };
    } else if ((options.follow == .end or options.alignment == .bottom) and !state.is_back and isAtEnd(clip.*)) {
        state.anchor = .{ .is_end = true };
    }
    var rows = state.window(state.anchor, room, options.overscan);
    if (state.reveal) |*reveal| if (reveal.row < count) {
        // A row past the rows that show brings them to it, and the paint
        // that has it scrolls it whole into view the least distance.
        if (reveal.row < rows.shown.first) {
            reveal.side = .above;
            state.anchor = .{ .row = reveal.row };
        } else if (reveal.row + 1 >= rows.shown.end) {
            reveal.side = .below;
            state.anchor = state.anchorBelow(reveal.row, room);
        }
        rows = state.window(state.anchor, room, options.overscan);
    };
    const declared = rows.declared;
    var space: f32 = @floatCast(state.heights.prefix(declared.first));
    if (options.alignment == .bottom and declared.first == 0) {
        const all: f32 = @floatCast(state.heights.total());
        if (all < room) space = room - all;
    }
    // On a device pixel, as layout/position.zig puts every box, so that the
    // rows stand where the heights put them, and where the offset below
    // expects them, when rows above count at the estimate.
    const scale = core.scene.scale;
    space = @round(space * scale) / scale;
    // A clip new to the tape stands at 0. Put where the anchor stands, paint
    // draws the rows there, and nothing scrolls to put them there.
    if (state.is_back or state.is_new) clip.offset.y = state.offsetOf(declared.first, box.padding.top + space, box.padding.bottom);
    // A render that declares the rows it declared before keeps what paint
    // found of them, so that it declares what it did and keeps its tape.
    const is_same = state.rows.first == declared.first and state.rows.end == declared.end;
    clip.list = .{
        .count = count,
        .row_height = 0,
        .overscan = options.overscan,
        .lead = box.padding.top,
        .rows = declared,
        .reach_top = if (is_same) state.reach_top else 0,
        .reach_bottom = if (is_same) state.reach_bottom else 0,
    };
    state.rows = declared;
    return .{ .rows = declared, .space = space };
}

/// Whether the clip of a list showed the end of its content at the last
/// paint, or the content was shorter than the clip.
fn isAtEnd(clip: Tape.Clip) bool {
    return clip.rect.h > 0 and clip.offset.y + 0.5 >= clip.limit().y;
}

/// Takes in what the paint of view `index` laid out of the measured list
/// of its clip `at`: the heights of the rows it declared, the height of
/// its content with the rows it did not, how far a scroll may go before
/// the body must declare other rows, and the offset that puts the anchor
/// back where it was. `settleAll` calls this after paint.
fn settle(core: *Core, index: u32, at: u32) void {
    const tape = core.tapeOf(index);
    const clip = &tape.clips.items[at];
    const list = &clip.list.?;
    const state = core.lists.states.getPtr(clip.key) orelse return;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const n = clip.node;
    const space = n + 1;
    if (space >= ends[n]) return;
    // Rows that are not displayed have no box (css-display-3 §2.5), which
    // says nothing of their heights: taken as heights of zero, they would
    // have the body declare every row.
    if (rects[n].w == 0 and rects[n].h == 0) {
        state.is_placed = false;
        state.is_back = true;
        return;
    }

    // Each row from the top of one to the top of the next, which counts a
    // margin between them, and the last by its own box.
    var row = list.rows.first;
    var child = ends[space];
    var first_top: f32 = clip.rect.y + list.lead;
    var bottom: f32 = first_top;
    var anchor_top: ?f32 = null;
    var revealed: ?geometry.Rect = null;
    var first_height: f32 = 0;
    var last_top: f32 = first_top;
    while (child < ends[n] and row < list.rows.end) : (row += 1) {
        const next = ends[child];
        const top = rects[child].y;
        const measured = if (next < ends[n] and row + 1 < list.rows.end) rects[next].y - top else rects[child].h;
        state.heights.set(row, @max(measured, 0));
        if (row == list.rows.first) {
            first_top = top;
            first_height = measured;
        }
        if (row == state.anchor.row) anchor_top = top - clip.rect.y;
        if (state.reveal) |reveal| if (reveal.row == row) {
            revealed = rects[child];
        };
        last_top = top;
        bottom = top + rects[child].h;
        child = next;
    }
    const declared_end = row;

    const count = state.heights.len();
    const after: f32 = if (declared_end < count) @floatCast(state.heights.total() - state.heights.prefix(declared_end)) else 0;
    const layout = nodes.items(.layout)[n];
    const widths = nodes.items(.paint)[n].border_widths;
    clip.content.h = @max(clip.content.h, bottom + after + layout.padding.bottom - widths.bottom - clip.rect.y);

    state.top = first_top - clip.rect.y;
    state.reach_top = if (list.rows.first > 0) state.top + first_height else -std.math.inf(f32);
    state.reach_bottom = if (declared_end < count) last_top - clip.rect.y else std.math.inf(f32);
    list.reach_top = state.reach_top;
    list.reach_bottom = state.reach_bottom;
    state.is_placed = true;
    state.is_new = false;
    state.is_back = false;

    // Rows at the bottom that fall short of it, or reach past it, by heights
    // that paint just measured: the body declares the room above them again.
    if (state.alignment == .bottom and list.rows.first == 0 and declared_end == count) {
        const room = @max(clip.rect.h - list.lead - (layout.padding.bottom - widths.bottom), 0);
        const wanted = @max(room - (bottom - first_top), 0);
        if (@abs(wanted - rects[space].h) > 0.5) core.invalidate(index);
    }

    const limit = @max(clip.content.h - clip.rect.h, 0);
    var offset = clip.offset.y;
    if (state.anchor.is_end) {
        offset = limit;
    } else if (anchor_top) |top| {
        offset = top + state.anchor.within;
    }
    // Where a list that glides to the row it was asked to show rests.
    var glide_to: ?f32 = null;
    if (revealed) |rect| {
        var shown = clip.*;
        shown.offset.y = switch (state.reveal.?.side) {
            .above => std.math.inf(f32),
            .below => -std.math.inf(f32),
            .near => offset,
        };
        // The padding before the first row and after the last shows with it.
        const row_index = state.reveal.?.row;
        const from = if (row_index == 0) clip.rect.y else rect.y;
        const to = if (row_index + 1 == count) clip.rect.y + clip.content.h else rect.y + rect.h;
        offset = shown.reveal(.{ .x = clip.rect.x + clip.offset.x, .y = from, .h = to - from }).y;
        if (scroll.glides(core, clip.key, state.reveal.?.behavior)) {
            // It glides from where it is, or from its own height away when
            // the row is farther off than that, so that the rows it passes
            // are those the body declared around the row.
            glide_to = std.math.clamp(offset, 0, limit);
            offset = std.math.clamp(clip.offset.y, glide_to.? - clip.rect.h, glide_to.? + clip.rect.h);
        }
        state.reveal = null;
    } else if (state.reveal) |wanted| if (wanted.row < count) {
        // The rows the body declared fall short of the row: it declares
        // the rows around it again, which the frame does before it ends.
        core.invalidate(index);
    };
    // Nothing shows above the content's top, so no anchor stands there.
    if (offset < 0 and !state.anchor.is_end) state.anchor.within -= offset;
    offset = std.math.clamp(offset, 0, limit);
    if (revealed != null) state.anchor = anchorAt(state, offset, limit);
    state.limit = limit;
    // A scroll checks what the rows declared cover, and so does an offset
    // that stays.
    const stood = clip.offset.y;
    if (offset == clip.offset.y or !core.scrollTo(index, at, .{ .x = clip.offset.x, .y = offset })) {
        if (!list.covers(clip.offset.y, clip.rect.h)) core.invalidate(index);
    } else {
        if (core.overlays.is_active) core.after_paint.has_moved = true;
        // A list that coasts or glides goes on from where its rows now
        // stand.
        if (scroll.isMoving(core)) scroll.shift(core, clip.key, .{ .y = clip.offset.y - stood });
    }
    state.anchored_at = clip.offset.y;
    if (glide_to) |y| _ = scroll.to(core, index, at, .{ .x = clip.offset.x, .y = y }, .smooth);
}

/// Takes the anchor of each measured list from a scroll since its last
/// paint. `Window` calls it before each paint, which cuts the list's offset to
/// its new size and to content that leaves out the rows not declared. Out of
/// line for the reason `settleAll` is.
pub noinline fn followScrolls(core: *Core) void {
    for (core.lists.states.keys(), core.lists.states.values()) |key, *state| {
        if (state.went != null) continue;
        const tape = core.tapeOf(state.view);
        if (tape.clipByKey(key)) |clip| state.followScroll(tape.clips.items[clip].offset.y);
    }
}

/// Settles every measured list of view `index` that paint just measured,
/// as `settle` does, and marks the view to run when a list of rows of one
/// height lacks rows it shows. `Window` calls it after it paints a view that
/// has one. Out of line, as `hashLong` is in std/hash/xxhash.zig, so that the
/// paint of a view with no such list pays nothing for it.
pub noinline fn settleAll(core: *Core, index: u32) void {
    const clips = core.tapeOf(index).clips.items;
    for (clips, 0..) |clip, at| {
        const list = clip.list orelse continue;
        if (list.row_height == 0) {
            settle(core, index, @intCast(at));
        } else if (!list.covers(clip.offset.y, clip.rect.h)) {
            core.invalidate(index);
        }
    }
}

/// The anchor of a list scrolled to `offset`, of at most `limit`. A list
/// that follows its end, or stands at its bottom, and shows its end keeps
/// showing it, as gpui's list aligned to its bottom drops its anchor there.
fn anchorAt(state: *const State, offset: f32, limit: f32) Anchor {
    if ((state.follow == .end or state.alignment == .bottom) and offset + 0.5 >= limit) return .{ .is_end = true };
    return state.locateOffset(offset);
}

/// Replaces the `length` rows of the measured list `key` from `start` with
/// `count` new ones, which no frame has measured, and keeps the row at the
/// top in place: rows replaced above it move it down the list by how many
/// more there are, and a replaced row at the top gives its place to the
/// first new one, as gpui's `ListState::splice` does. `Ui` documents it as
/// `replaceRows`.
pub fn replaceRows(core: *Core, key: Tape.Key, start: usize, length: usize, count: usize) Allocator.Error!void {
    const state = core.lists.states.getPtr(key) orelse return;
    // A list that went has no clip, and no view to run.
    const is_shown = state.went == null;
    if (is_shown) {
        const tape = core.tapeOf(state.view);
        if (tape.clipByKey(key)) |clip| state.followScroll(tape.clips.items[clip].offset.y);
    }
    const old = state.heights.len();
    const from: u32 = @intCast(@min(start, old));
    const gone: u32 = @intCast(@min(length, old - from));
    const added: u32 = @intCast(count);
    try state.heights.replaceRange(core.gpa, from, gone, added);
    selection.replaceRows(core, key, from, gone, added);
    const anchor = &state.anchor;
    if (!anchor.is_end) {
        if (anchor.row >= from + gone) {
            anchor.row = anchor.row - gone + added;
        } else if (anchor.row >= from) {
            // The row went, and the first new one takes its place.
            anchor.* = .{ .row = from };
            state.kept = null;
        }
    }
    if (state.kept) |*kept| {
        kept.row = anchor.row;
        kept.count = state.heights.len();
    }
    const rows = &state.rows;
    if (from + gone <= rows.first) {
        // The rows on screen stay where they are, under other numbers.
        rows.first = rows.first - gone + added;
        rows.end = rows.end - gone + added;
    } else if (from < rows.end) {
        state.is_placed = false;
    }
    if (state.reveal) |*reveal| if (reveal.row >= from) {
        reveal.row = if (reveal.row >= from + gone) reveal.row - gone + added else from;
    };
    if (is_shown) core.invalidate(state.view);
}

/// Asks the next paint of the measured list `key` to scroll row `row` whole
/// into view, the least distance, in a glide or at once as `behavior` and
/// the list's sheet say. `Ui.scrollToRowWith` calls this.
pub fn revealRow(core: *Core, key: Tape.Key, row: usize, behavior: scroll.Behavior) void {
    const state = core.lists.states.getPtr(key) orelse return;
    state.reveal = .{ .row = @intCast(row), .behavior = behavior };
    state.kept = null;
    if (state.went == null) core.invalidate(state.view);
}

/// Moves the measured list `key` so that the point `offset` of its content
/// shows at its top, as a body's `Ui.scrollTo` asks while it renders. A
/// list that came back and no paint has placed takes its anchor from the
/// heights it kept, and the body's scroll wins over the place it kept.
pub fn scrollTo(core: *Core, key: Tape.Key, offset: f32) void {
    const state = core.lists.states.getPtr(key) orelse return;
    if (state.is_back) {
        const tape = core.tapeOf(state.view);
        const at = tape.clipByKey(key) orelse return;
        const lead = if (tape.clips.items[at].list) |list| list.lead else 0;
        state.anchor = state.heights.locate(offset - lead);
        state.kept = null;
        return;
    }
    state.followScroll(offset);
}

/// Keeps the places of the lists that the renders of this pass left out,
/// finds the row of each list that came back with its view (`findKept`), and
/// drops the lists that went first while more than `most_gone` went.
/// `Window` calls it once every view of a pass declared its lists, so that a
/// list that comes back in the frame another goes is not the one dropped.
/// Out of line for the reason `settleAll` is.
pub noinline fn sweep(core: *Core) void {
    const store = &core.lists;
    const renders = core.views.items(.renders);
    for (store.states.keys(), store.states.values()) |key, *state| {
        if (state.went != null) continue;
        if (state.renders != renders[state.view]) {
            // The render that left the list out keeps the clips of the one
            // before it.
            for (core.tapeOf(state.view).last_clips.items) |clip| {
                if (clip.key == key) state.followScroll(clip.offset.y);
            }
            store.keepGone(state);
        } else if (state.kept != null) {
            findKept(core, key, state);
        }
    }
    store.dropFirstGone(core.gpa);
}

/// Keeps the places of the lists of view `index`, which is going, each with
/// the key of the row at its top, from the view's tape before `Window`
/// clears it. `Window` calls it as it destroys a view of a window that has
/// a list, and `sweep` drops those beyond `most_gone` after the pass. Out of
/// line for the reason `sweep` is.
pub noinline fn retire(core: *Core, index: u32) void {
    const store = &core.lists;
    const tape = core.tapeOf(index);
    for (store.states.keys(), store.states.values()) |key, *state| {
        if (state.went != null or state.view != index) continue;
        store.keepGone(state);
        const at = tape.clipByKey(key) orelse continue;
        // A scroll that stayed inside the rows declared ran no body, so the
        // anchor still says where the last render stood: follow the clip,
        // as `replaceRows` does, before keeping it.
        state.followScroll(tape.clips.items[at].offset.y);
        // A list at its end comes back at its end, and one no paint placed
        // starts as a new one does.
        if (state.anchor.is_end or state.is_new) continue;
        var rows: RowIterator = .init(tape, at);
        while (rows.next()) |row| {
            if (row.index != state.anchor.row) continue;
            state.kept = .{ .key = row.key, .row = row.index, .within = state.anchor.within, .count = state.heights.len() };
            break;
        }
    }
}

/// Finds the row that stood at the top of a list when its view went, among
/// the rows the list's body declared around the anchor, by the key the
/// body gave it, and puts the anchor there, and the heights the list kept
/// with the rows they belong to. When none has it and rows came while the
/// list was gone, nobody told it where, so it looks once more where the
/// row stands if they all came in front of it, as a page of older messages
/// does; and when it finds the row in neither place, the row went, and the
/// list shows its end. A list whose anchor or heights moved runs its view
/// again, in the same frame.
fn findKept(core: *Core, key: Tape.Key, state: *State) void {
    const kept = state.kept.?;
    const tape = core.tapeOf(state.view);
    const found: ?u32 = if (tape.clipByKey(key)) |at| find: {
        var rows: RowIterator = .init(tape, at);
        while (rows.next()) |row| {
            if (row.key == kept.key) break :find row.index;
        }
        break :find null;
    } else null;
    const count = state.heights.len();
    if (found) |row| {
        state.kept = null;
        if (row == kept.row and !state.anchor.is_end and state.anchor.row == row) return;
        if (row != kept.row) state.heights.shift(@as(i64, row) - kept.row);
        state.anchor = .{ .row = row, .within = kept.within };
    } else if (!state.anchor.is_end and count > kept.count) {
        const came = count - kept.count;
        state.heights.shift(came);
        state.anchor = .{ .row = kept.row + came, .within = kept.within };
        state.kept = .{ .key = kept.key, .row = kept.row + came, .within = kept.within, .count = count };
    } else {
        state.kept = null;
        state.anchor = .{ .is_end = true };
    }
    core.invalidate(state.view);
}

/// The rows a render declared in a measured list's clip, in order, each
/// with its number and its element's key, as std/mem.zig's iterators hand
/// out their items with `next`.
const RowIterator = struct {
    ends: []const u32,
    keys: []const Tape.Key,
    /// The list's element, and the row's element and its number.
    list: u32,
    child: u32,
    index: u32,
    end: u32,

    const Row = struct { index: u32, key: Tape.Key };

    fn init(tape: *const Tape, at: u32) RowIterator {
        const clip = tape.clips.items[at];
        const declared: Tape.List.Rows = if (clip.list) |list| list.rows else .{};
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const n = clip.node;
        // The first child stands for the rows before those declared.
        const first = if (n + 1 < ends[n]) ends[n + 1] else ends[n];
        return .{ .ends = ends, .keys = nodes.items(.key), .list = n, .child = first, .index = declared.first, .end = declared.end };
    }

    fn next(rows: *RowIterator) ?Row {
        if (rows.child >= rows.ends[rows.list] or rows.index >= rows.end) return null;
        const row: Row = .{ .index = rows.index, .key = rows.keys[rows.child] };
        rows.child = rows.ends[rows.child];
        rows.index += 1;
        return row;
    }
};

const testing = std.testing;

test Heights {
    const gpa = testing.allocator;
    var heights: Heights = .{ .fallback = 10 };
    defer heights.deinit(gpa);
    try heights.resize(gpa, 100);
    // No row is known, so each counts as the fallback.
    try testing.expectEqual(10, heights.estimate());
    try testing.expectEqual(1000, heights.total());
    try testing.expectEqual(250, heights.prefix(25));
    try testing.expectEqual(Anchor{ .row = 25, .within = 5 }, heights.locate(255));

    // Two rows of 30 make the mean 30, which every other row takes.
    heights.set(3, 30);
    heights.set(4, 30);
    try testing.expectEqual(30, heights.estimate());
    try testing.expectEqual(3000, heights.total());
    try testing.expectEqual(90, heights.prefix(3));
    heights.set(4, 50);
    try testing.expectEqual(40, heights.estimate());
    try testing.expectEqual(120 + 30 + 50, heights.prefix(5));
    try testing.expectEqual(Anchor{ .row = 4, .within = 10 }, heights.locate(160));
    try testing.expectEqual(Anchor{ .row = 100, .is_end = true }, heights.locate(1e9));

    // Rows that arrive one at a time, and many at once, keep every sum.
    try heights.resize(gpa, 103);
    try heights.resize(gpa, 1000);
    heights.set(999, 40);
    try testing.expectEqual(40, heights.estimate());
    try testing.expectEqual(40 * 1000, heights.total());
    try heights.resize(gpa, 4);
    try testing.expectEqual(30, heights.estimate());
    try testing.expectEqual(120, heights.total());
}

test "a replacement of rows keeps the heights of the rows around it" {
    const gpa = testing.allocator;
    var heights: Heights = .{ .fallback = 10 };
    defer heights.deinit(gpa);
    try heights.resize(gpa, 8);
    for (0..8) |row| heights.set(@intCast(row), @floatFromInt(row + 1));
    // Rows 2, 3 and 4 give way to one unknown row, which takes the mean of
    // the seven left: (1 + 2 + 6 + 7 + 8) / 5.
    try heights.replaceRange(gpa, 2, 3, 1);
    try testing.expectEqual(6, heights.len());
    try testing.expect(!heights.isKnown(2));
    try testing.expectEqual(4.8, heights.estimate());
    try testing.expectEqual(6, heights.height(3));
    try testing.expectApproxEqAbs(1 + 2 + 4.8, heights.prefix(3), 1e-5);
    try heights.replaceRange(gpa, 0, 0, 2);
    try testing.expectEqual(8, heights.len());
    try testing.expectEqual(1, heights.height(2));
    try testing.expectEqual(8, heights.height(7));
}

const Harness = @import("testing.zig").Harness;

/// A log under a bar 20 high, in a window 200 by 120, so that its list has
/// 100 to show rows in. Each row is a box as tall as `heights` says for
/// its id, and a click on the bar makes the change `Data.edit` names.
const Log = struct {
    pub const Props = struct { state: *Data };

    const Data = struct {
        /// The id of each row, in order, and the height of each id.
        ids: std.ArrayList(u32) = .empty,
        heights: std.ArrayList(f32) = .empty,
        estimate: f32 = 20,
        alignment: Alignment = .top,
        follow: Follow = .none,
        /// The list's padding, on every side.
        padding: f32 = 0,
        edit: Edit = .none,
        /// What the bar over the list says.
        title: []const u8 = "",
        /// Whether the body leaves the list out.
        is_hidden: bool = false,
        /// The `display` of the element that the list is in.
        display: style.Display = .flex,
        /// The list the body last declared, by which a body of another
        /// view tells it of rows it replaced.
        list: ?Ui.List = null,
        /// Where the next render scrolls the list, as `Ui.scrollTo` does.
        scroll_to: ?f32 = null,
        /// Times the log's body ran, to render and for events.
        runs: u32 = 0,

        const Edit = union(enum) {
            none,
            /// Puts `count` new rows in place of the `len` from `start`, and
            /// tells the list.
            replace: struct { start: usize, len: usize, count: usize },
            /// Brings a row into view.
            reveal: usize,
        };

        /// Gives the log `count` rows, whose ids are their places and whose
        /// heights are 20, 30 and 10 in turn.
        fn init(gpa: Allocator, count: usize) !Data {
            var state: Data = .{};
            try state.add(gpa, count);
            return state;
        }

        fn deinit(state: *Data, gpa: Allocator) void {
            state.ids.deinit(gpa);
            state.heights.deinit(gpa);
        }

        /// Adds `count` rows at the end, as a log takes lines.
        fn add(state: *Data, gpa: Allocator, count: usize) !void {
            for (0..count) |_| try state.newRow(gpa, state.ids.items.len);
        }

        fn newRow(state: *Data, gpa: Allocator, at: usize) !void {
            const id: u32 = @intCast(state.heights.items.len);
            try state.heights.append(gpa, cycle[id % cycle.len]);
            try state.ids.insert(gpa, at, id);
        }

        const cycle = [_]f32{ 20, 30, 10 };
    };

    pub fn render(_: *Log, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const bar = ui.open(.{ .id = .named("bar"), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true });
        const is_clicked = ui.wasClicked(bar);
        if (state.title.len != 0) ui.write(state.title, .{});
        ui.close(bar);
        if (state.is_hidden) return;
        const frame = ui.open(.{ .classes = comptime &.{.fromName("frame")}, .width = .fill, .height = .fill, .display = state.display });
        defer ui.close(frame);
        const list = ui.measuredList(.named("log"), .{
            .count = state.ids.items.len,
            .estimate = state.estimate,
            .overscan = 2,
            .alignment = state.alignment,
            .follow = state.follow,
            .box = .{ .width = .fill, .height = .fill, .padding = .all(state.padding) },
        });
        defer ui.close(list.node);
        state.list = list;
        if (state.scroll_to) |y| ui.scrollTo(list.node, .{ .y = y });
        state.scroll_to = null;
        if (is_clicked) switch (state.edit) {
            .none => {},
            .replace => |replace| {
                state.ids.replaceRangeAssumeCapacity(replace.start, replace.len, &.{});
                for (0..replace.count) |i| state.newRow(testing.allocator, replace.start + i) catch {};
                ui.replaceRows(list, replace.start, replace.len, replace.count);
            },
            .reveal => |row| ui.scrollToRow(list, row),
        };
        for (list.first..list.end) |i| {
            const id = state.ids.items[i];
            ui.close(ui.open(.{ .id = .index(id), .width = .fill, .height = .{ .fixed = state.heights.items[id] } }));
        }
    }
};

const log_target: Harness.Target = .{ .id = .named("log") };

fn openLog(harness: *Harness, state: *Log.Data) !*Harness.Driver {
    return harness.openWindow(Log, .{ .state = state }, .{ .size = .{ .w = 200, .h = 120 } });
}

/// The rows the log's list declared, and its clip, from the root's tape.
fn logClip(driver: *Harness.Driver) Tape.Clip {
    const core = &driver.window.core;
    for (core.tapeOf(Core.root).clips.items) |clip| {
        if (clip.list != null) return clip;
    } else unreachable;
}

/// Where row `id` of the log stands in the window.
fn rowRect(driver: *const Harness.Driver, id: u32) !geometry.Rect {
    return (try driver.find(.{ .id = .index(id), .in = .named("log") })).rect;
}

test "a measured list declares the rows that fill it by their heights, and counts the others at the mean of those it laid out" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 1000);
    defer state.deinit(testing.allocator);
    // A guess far off: the first frame declares rows for 50 each.
    state.estimate = 50;
    const log = try openLog(&harness, &state);

    // The window's 120 took three rows of 50 to fill, and three more go
    // below them: one for the focus and the overscan of two. Laid out, the
    // six are 20, 30, 10, 20, 30 and 10, and the first five fill the 100.
    const clip = logClip(log);
    try testing.expectEqual(Tape.List.Rows{ .first = 0, .end = 6 }, clip.list.?.rows);
    try testing.expectEqual(geometry.Rect{ .y = 40, .w = 200, .h = 30 }, try rowRect(log, 1));
    // Their mean is 20, which each of the 994 rows not laid out counts as.
    try testing.expectEqual(120 + (994 * 20), clip.content.h);
    try testing.expectEqual(1, state.runs);

    // At the end, the rows declared there are laid out, and the content
    // ends with the last of them, at the list's bottom.
    try log.scroll(log_target, .{ .y = 1e9 });
    try testing.expectEqual(Tape.List.Rows{ .first = 992, .end = 1000 }, logClip(log).list.?.rows);
    const last = try rowRect(log, 999);
    try testing.expectEqual(120, last.y + last.h);
    try testing.expectEqual(20, last.h);
}

test "rows that grow above the row at the top of a measured list leave that row where it was" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 200);
    defer state.deinit(testing.allocator);
    @memset(state.heights.items, 20);
    const log = try openLog(&harness, &state);
    // Twenty rows down, row 20 is at the list's top, and rows 17 to 19 are
    // declared above it.
    try log.scroll(log_target, .{ .y = 400 });
    try testing.expectEqual(20, (try rowRect(log, 20)).y);
    try testing.expectEqual(17, logClip(log).list.?.rows.first);
    const runs = state.runs;

    // The three rows above grow to 50, which moves row 20 down the content
    // by 90. The list moves its content up by as much, and row 20 stays.
    for (17..20) |id| state.heights.items[id] = 50;
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(runs + 1, state.runs);
    try testing.expectEqual(geometry.Rect{ .y = 20, .w = 200, .h = 20 }, try rowRect(log, 20));
    try testing.expectEqual(-30, (try rowRect(log, 19)).y);
    try testing.expectEqual(400 + 90, (try log.scrollOffset(log_target)).y);
}

test "a scroll that runs no body moves the anchor, which a layout after it keeps" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 200);
    defer state.deinit(testing.allocator);
    @memset(state.heights.items, 20);
    const log = try openLog(&harness, &state);
    const runs = state.runs;
    // Two rows down, inside the rows declared, so no body runs.
    try log.scroll(log_target, .{ .y = 40 });
    try testing.expectEqual(runs, state.runs);
    try testing.expectEqual(20, (try rowRect(log, 2)).y);
    // A wider window lays the list out and paints it again, with no body
    // run, and row 2 stays at the top.
    try log.act(&.{.{ .resize = .{ .size = .{ .w = 300, .h = 120 }, .scale = 1 } }});
    try testing.expectEqual(runs, state.runs);
    try testing.expectEqual(geometry.Rect{ .y = 20, .w = 300, .h = 20 }, try rowRect(log, 2));
}

test "a scroll that runs no body moves the anchor, which a paint with no layout after it keeps" {
    const cases = [_]struct { follow: Follow, start: f32, by: f32 }{
        .{ .follow = .none, .start = 0, .by = 40 },
        .{ .follow = .none, .start = 2000, .by = 40 },
        .{ .follow = .end, .start = 0, .by = -40 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Log.Data = try .init(testing.allocator, 200);
        defer state.deinit(testing.allocator);
        @memset(state.heights.items, 20);
        state.follow = case.follow;
        const log = try harness.openWindow(Log, .{ .state = &state }, .{
            .size = .{ .w = 200, .h = 120 },
            .sheet = "@media (prefers-color-scheme: dark) { .frame { background: black; color: white } }",
        });
        try log.scroll(log_target, .{ .y = case.start });
        const runs = state.runs;
        try log.scroll(log_target, .{ .y = case.by });
        const kept = try log.scrollOffset(log_target);

        const layouts = log.window.core.scene.layouts;
        const paints = log.window.core.frame;
        log.window.setPreferences(.{ .color_scheme = .dark });
        try log.settle();
        try testing.expect(log.window.core.frame != paints);
        try testing.expectEqual(layouts, log.window.core.scene.layouts);
        try testing.expectEqual(runs, state.runs);
        try testing.expectEqual(kept, try log.scrollOffset(log_target));
    }
}

test "a list keeps its place and the height of all its rows when a text's atlas starts over" {
    for ([_]struct { follow: Follow, start: f32, by: f32, then: f32 }{
        .{ .follow = .none, .start = 0, .by = 40, .then = 600 },
        .{ .follow = .none, .start = 2000, .by = 40, .then = 600 },
        .{ .follow = .end, .start = 0, .by = -40, .then = 30 },
    }) |case| for ([_]bool{ true, false }) |is_drawn| {
        errdefer std.debug.print("{any}, drawn before the scroll: {}\n", .{ case, is_drawn });
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Log.Data = try .init(testing.allocator, 200);
        defer state.deinit(testing.allocator);
        @memset(state.heights.items, 20);
        state.follow = case.follow;
        state.title = "log";
        const log = try harness.openWindow(Log, .{ .state = &state }, .{ .size = .{ .w = 200, .h = 120 } });
        if (case.start != 0) try log.scroll(log_target, .{ .y = case.start });
        try log.scroll(log_target, .{ .y = case.by });
        const kept = try log.scrollOffset(log_target);

        // As the first pop-up of a window has it, which also asks for a frame.
        log.window.text.atlas.clear();
        if (is_drawn) {
            log.window.core.is_stale = true;
            try log.settle();
            try testing.expectEqual(kept, try log.scrollOffset(log_target));
            try testing.expectEqual(4000, logClip(log).content.h);
        }
        try log.scroll(log_target, .{ .y = case.then });
        try testing.expectEqual(log.window.text.atlas.generation, log.window.core.atlas_generation);
        try testing.expectEqual(geometry.Point{ .y = kept.y + case.then }, try log.scrollOffset(log_target));
        try testing.expectEqual(4000, logClip(log).content.h);
    };
}

test "a measured list scrolled at once to its top, from rows that lowered the mean of those before them, shows its first rows and rests" {
    for ([_]bool{ false, true }) |is_paged| {
        errdefer std.debug.print("a page came before the paint: {}\n", .{is_paged});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Log.Data = try .init(testing.allocator, 200);
        defer state.deinit(testing.allocator);
        try state.ids.ensureTotalCapacity(testing.allocator, 300);
        @memset(state.heights.items[0..100], 20);
        @memset(state.heights.items[100..], 15);
        const log = try openLog(&harness, &state);
        // Row 100 stands 2000 down by the mean of 20 before it was laid out,
        // and less than that by the mean with it.
        try log.scroll(log_target, .{ .y = 2000 });
        try testing.expectEqual(20, (try rowRect(log, 100)).y);

        if (!is_paged) {
            try log.scroll(log_target, .{ .y = -1e9 });
            try testing.expectEqual(20, (try rowRect(log, 0)).y);
            try testing.expectEqual(100, (try rowRect(log, 4)).y);
        } else {
            // Rows come in front in the frame that the scroll waits for.
            try log.window.dispatch(.{ .scroll = .{ .position = (try log.find(log_target)).center(), .delta = .{ .y = -1e9 } } });
        }
        for (0..40) |i| try state.newRow(testing.allocator, i);
        try replaceRows(&log.window.core, state.list.?.key, 0, 0, 40);
        try log.settle();
        const clip = logClip(log);
        try testing.expect(clip.list.?.covers(clip.offset.y, clip.rect.h));
        const first = state.ids.items[clip.list.?.rows.first];
        try testing.expect((try rowRect(log, first)).y <= 20);
    }
}

test "rows replaced above the row at the top of a measured list leave it there, and a replaced row at the top gives its place to the first new one" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 100);
    defer state.deinit(testing.allocator);
    try state.ids.ensureTotalCapacity(testing.allocator, 200);
    @memset(state.heights.items, 20);
    const log = try openLog(&harness, &state);
    try log.scroll(log_target, .{ .y = 200 });
    try testing.expectEqual(20, (try rowRect(log, 10)).y);

    // Five rows go in at the start. Row 10 is the fifteenth now, and stays.
    state.edit = .{ .replace = .{ .start = 0, .len = 0, .count = 5 } };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(15, std.mem.findScalar(u32, state.ids.items, 10));
    try testing.expectEqual(20, (try rowRect(log, 10)).y);
    try testing.expectEqual(105, logClip(log).list.?.count);

    // Eight rows from the third go, which takes row 10 down to the seventh,
    // and it stays.
    state.edit = .{ .replace = .{ .start = 2, .len = 8, .count = 0 } };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(20, (try rowRect(log, 10)).y);

    // The row at the top and the one after it give way to one new row,
    // which stands at the top.
    const at = std.mem.findScalar(u32, state.ids.items, 10).?;
    state.edit = .{ .replace = .{ .start = at, .len = 2, .count = 1 } };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(20, (try rowRect(log, state.ids.items[at])).y);
    try testing.expectError(error.TargetNotFound, rowRect(log, 10));
}

test "a measured list scrolls a row whole into view the least distance" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 1000);
    defer state.deinit(testing.allocator);
    const log = try openLog(&harness, &state);

    // Row 600 is below what shows, so it comes in at the bottom.
    state.edit = .{ .reveal = 600 };
    try log.click(.{ .id = .named("bar") });
    const below = try rowRect(log, 600);
    try testing.expectEqual(120, below.y + below.h);
    // Row 590 is above, so it goes to the top.
    state.edit = .{ .reveal = 590 };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(20, (try rowRect(log, 590)).y);
    // Row 592 shows whole already, so nothing moves on screen. The rows
    // above those declared count at a mean that changed, so the content
    // may move under them, and the offset with it.
    const shown = try rowRect(log, 592);
    state.edit = .{ .reveal = 592 };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(shown, try rowRect(log, 592));
    try testing.expectEqual(20, (try rowRect(log, 590)).y);
}

test "a measured list scrolled to its first or its last row shows the padding beyond it, and follows its end from there" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 100);
    defer state.deinit(testing.allocator);
    state.padding = 12;
    state.follow = .end;
    const log = try openLog(&harness, &state);

    // The list's 100 start at 20, and its padding ends at 32 and at 108.
    state.edit = .{ .reveal = 0 };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(32, (try rowRect(log, 0)).y);
    // A row between the two comes in at the list's edge.
    state.edit = .{ .reveal = 50 };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(120, bottomOf(try rowRect(log, 50)));
    state.edit = .{ .reveal = 99 };
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(108, bottomOf(try rowRect(log, 99)));

    // The list stands at its end, so it follows the rows that arrive.
    try state.add(testing.allocator, 5);
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(108, bottomOf(try rowRect(log, 104)));
}

test "rows of a list aligned to its bottom stand at its bottom, and a new one shows its end" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 3);
    defer state.deinit(testing.allocator);
    state.alignment = .bottom;
    // A guess far off, which the paint corrects in the same frame.
    state.estimate = 5;
    const log = try openLog(&harness, &state);
    // Rows of 20, 30 and 10 stand in the bottom 60 of the 100.
    try testing.expectEqual(60, (try rowRect(log, 0)).y);
    const last = try rowRect(log, 2);
    try testing.expectEqual(120, last.y + last.h);

    // Past the list's height, it shows its last row at its bottom.
    try state.add(testing.allocator, 30);
    log.window.invalidate();
    try log.settle();
    const end = try rowRect(log, 32);
    try testing.expectEqual(120, end.y + end.h);
    try testing.expectEqual(0, (try log.scrollOffset(log_target)).y + 100 - logClip(log).content.h);
}

test "a list that follows its end stays there as rows arrive, stops when scrolled up, and follows again from its end" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 10);
    defer state.deinit(testing.allocator);
    state.follow = .end;
    const log = try openLog(&harness, &state);
    try testing.expectEqual(120, bottomOf(try rowRect(log, 9)));

    try state.add(testing.allocator, 5);
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(120, bottomOf(try rowRect(log, 14)));

    // A scroll up stops it: rows that arrive leave the rows where they are.
    try log.scroll(log_target, .{ .y = -50 });
    const kept = try rowRect(log, 10);
    try state.add(testing.allocator, 5);
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(kept, try rowRect(log, 10));
    try testing.expect(bottomOf(try rowRect(log, 14)) > 120);

    // A scroll back to the end starts it again.
    try log.scroll(log_target, .{ .y = 1e9 });
    try state.add(testing.allocator, 5);
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(120, bottomOf(try rowRect(log, 24)));
}

/// A list 120 high of 30 rows, the first 24 of them 10 high and the others
/// 40, that shows its end. Each row is a view, and row `open` has a
/// positioned element, which it hands to the list.
const Handing = struct {
    pub const Props = struct { open: *const ?usize };

    pub fn render(_: *Handing, ui: *Ui, props: Props) !void {
        const list = ui.measuredList(.named("log"), .{
            .count = 30,
            .estimate = 40,
            .overscan = 2,
            .follow = .end,
            .box = .{ .width = .fill, .height = .fill },
        });
        defer ui.close(list.node);
        for (list.first..list.end) |i| {
            _ = ui.mount(Row, .{ .height = if (i < 24) 10 else 40, .is_open = props.open.* == i }, .{ .id = .index(i), .width = .fill });
        }
    }

    const Row = struct {
        pub const Props = struct { height: f32, is_open: bool };

        pub fn render(_: *Row, ui: *Ui, props: Row.Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .{ .fixed = props.height } });
            defer ui.close(root);
            const more = ui.open(.{ .id = .named("more"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 } });
            ui.close(more);
            if (props.is_open) ui.close(ui.open(.{ .id = .named("bar"), .position = .absolute, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 } }));
        }
    };
};

test "a list that follows its end and is scrolled up from it stays there when a view in it hands it a positioned element in the frame that has the list take in a row" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var open: ?usize = null;
    const window = try harness.openWindow(Handing, .{ .open = &open }, .{ .size = .{ .w = 200, .h = 120 } });
    const more: Harness.Target = .{ .id = .named("more"), .in = .index(27) };
    // Up by less than the rows declared, so that the list takes in row 23
    // only as its body runs next, in the frame that shows the element.
    try window.scroll(.{ .id = .named("log") }, .{ .y = -30 });
    const before = (try window.find(more)).rect;
    open = 27;
    // As an animation in the row does, so that the row paints before the
    // list, and has the list paint for the element.
    const core = &window.window.core;
    try @import("animation.zig").repaint(core, core.by_key.get((try window.find(more)).view).?);
    window.window.invalidate();
    try window.settle();
    try testing.expectEqual(before, (try window.find(more)).rect);
    window.window.invalidate();
    try window.settle();
    try testing.expectEqual(before, (try window.find(more)).rect);
}

test "a list that follows its end and is scrolled back there still shows it after its window grows and shrinks" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 20);
    defer state.deinit(testing.allocator);
    state.follow = .end;
    const log = try openLog(&harness, &state);

    for ([_]f32{ 121, 180 }) |taller| {
        // A frame with the list above its end, and a scroll down from there
        // that runs no body.
        try log.scroll(log_target, .{ .y = -30 });
        log.window.invalidate();
        try log.settle();
        const runs = state.runs;
        try log.scroll(log_target, .{ .y = 1e9 });
        try testing.expectEqual(runs, state.runs);

        try log.window.resize(.{ .w = 200, .h = taller }, 1);
        try log.settle();
        try testing.expectEqual(taller, bottomOf(try rowRect(log, 19)));
        try log.window.resize(.{ .w = 200, .h = 120 }, 1);
        try log.settle();
        try testing.expectEqual(120, bottomOf(try rowRect(log, 19)));
    }
}

test "a list that follows its end and is scrolled back there still shows it when a press comes before the first frame on a display of another scale" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 20);
    defer state.deinit(testing.allocator);
    state.follow = .end;
    const log = try openLog(&harness, &state);
    try log.scroll(log_target, .{ .y = -30 });
    log.window.invalidate();
    try log.settle();
    try log.scroll(log_target, .{ .y = 1e9 });

    // A new scale lays out every view, which the press does ahead of the
    // frame.
    try log.window.resize(.{ .w = 200, .h = 180 }, 2);
    const runs = state.runs;
    try log.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = 10, .y = 60 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 10, .y = 60 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(runs, state.runs);
    try testing.expectEqual(180, bottomOf(try rowRect(log, 19)));
    try log.window.resize(.{ .w = 200, .h = 120 }, 1);
    try log.settle();
    try testing.expectEqual(120, bottomOf(try rowRect(log, 19)));
}

test "a measured list scrolled near its end stands there again after its window grows and shrinks" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 20);
    defer state.deinit(testing.allocator);
    const log = try openLog(&harness, &state);
    try log.scroll(log_target, .{ .y = 1e9 });
    log.window.invalidate();
    try log.settle();

    try log.scroll(log_target, .{ .y = -20 });
    const kept = try rowRect(log, 17);
    try log.window.resize(.{ .w = 200, .h = 180 }, 1);
    try log.settle();
    try testing.expectEqual(180, bottomOf(try rowRect(log, 19)));
    try log.window.resize(.{ .w = 200, .h = 120 }, 1);
    try log.settle();
    try testing.expectEqual(kept, try rowRect(log, 17));
}

test "a list that follows its end and is scrolled up from it stays there after its window grows and shrinks" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 20);
    defer state.deinit(testing.allocator);
    state.follow = .end;
    const log = try openLog(&harness, &state);

    try log.scroll(log_target, .{ .y = -30 });
    const kept = try rowRect(log, 17);
    try log.window.resize(.{ .w = 200, .h = 130 }, 1);
    try log.settle();
    try testing.expectEqual(kept, try rowRect(log, 17));
    try log.window.resize(.{ .w = 200, .h = 120 }, 1);
    try log.settle();
    try testing.expectEqual(kept, try rowRect(log, 17));
}

fn bottomOf(rect: geometry.Rect) f32 {
    return rect.y + rect.h;
}

test "a measured list allocates nothing in a frame that declares no more than one before it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 1000);
    defer state.deinit(testing.allocator);
    // Rows of one height declare as many rows at a place on every visit.
    @memset(state.heights.items, 20);
    const log = try openLog(&harness, &state);
    // The first trip down and back has the lists to grow.
    for (0..2) |trip| {
        try log.scroll(log_target, .{ .y = 3000 });
        if (trip == 1) try testing.expectEqual(0, log.lastFrame().allocated_bytes);
        try log.scroll(log_target, .{ .y = 40 });
        if (trip == 1) try testing.expectEqual(0, log.lastFrame().allocated_bytes);
        try log.scroll(log_target, .{ .y = -3040 });
        if (trip == 1) try testing.expectEqual(0, log.lastFrame().allocated_bytes);
    }
    try testing.expect(state.runs > 3);
}

/// A window that shows one of `logs` at a time, each a `Log` mounted under
/// a key of its own, as a chat shows one room: showing another destroys
/// the view of the one it showed. Its bar, 20 high above the log's, makes
/// the change `edit` names when clicked, to any log, shown or gone.
const Rooms = struct {
    pub const Props = struct {
        logs: []Log.Data,
        shown: *const usize,
        edit: *const Edit,
    };

    /// Puts `count` new rows in place of the `len` from `start` of log
    /// `log`, and tells its list, through the list its view last declared.
    const Edit = struct { log: usize = 0, start: usize = 0, len: usize = 0, count: usize = 0 };

    pub fn render(_: *Rooms, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const bar = ui.open(.{ .id = .named("rooms"), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true });
        if (ui.wasClicked(bar)) {
            const edit = props.edit.*;
            const log = &props.logs[edit.log];
            log.ids.replaceRangeAssumeCapacity(edit.start, edit.len, &.{});
            for (0..edit.count) |i| log.newRow(testing.allocator, edit.start + i) catch {};
            ui.replaceRows(log.list.?, edit.start, edit.len, edit.count);
        }
        ui.close(bar);
        const shown = props.shown.*;
        _ = ui.mount(Log, .{ .state = &props.logs[shown] }, .{ .id = .index(shown), .width = .fill, .height = .fill });
    }
};

/// Opens a window of 200 by 140 that shows log `shown.*` of `logs`, whose
/// list has the 100 from 40 down to the window's bottom.
fn openRooms(harness: *Harness, logs: []Log.Data, shown: *usize, edit: *Rooms.Edit) !*Harness.Driver {
    return harness.openWindow(Rooms, .{ .logs = logs, .shown = shown, .edit = edit }, .{ .size = .{ .w = 200, .h = 140 } });
}

/// Shows log `log` in place of the one shown, in one frame.
fn show(driver: *Harness.Driver, shown: *usize, log: usize) !void {
    shown.* = log;
    driver.window.invalidate();
    try driver.window.frame();
}

/// Runs the body of the log shown, as a wake would, and the frames after.
fn wakeShown(driver: *Harness.Driver) !void {
    const core = &driver.window.core;
    core.invalidate(core.by_key.get((try driver.find(log_target)).view).?);
    try driver.settle();
}

/// The clip of the log's list, from the tape of the view that shows it.
fn listClip(driver: *const Harness.Driver) !Tape.Clip {
    const key = (try driver.find(log_target)).key;
    for (driver.window.core.views.items(.tape)) |*tape| {
        const at = tape.clipByKey(key) orelse continue;
        return tape.clips.items[at];
    }
    return error.TargetNotFound;
}

/// A row of a log, by its id, and where its top stands in the window.
const Placed = struct { id: u32, y: f32 };

/// The row of `log` that its list, whose top is `top` down the window,
/// shows at its top.
fn topRow(driver: *const Harness.Driver, log: *const Log.Data, top: f32) !Placed {
    const rows = (try listClip(driver)).list.?.rows;
    for (rows.first..rows.end) |row| {
        const id = log.ids.items[row];
        const rect = try rowRect(driver, id);
        if (rect.y + rect.h > top) return .{ .id = id, .y = rect.y };
    }
    return error.TargetNotFound;
}

/// How many scrollbars show in the window.
fn barsShown(driver: *const Harness.Driver) usize {
    return driver.window.core.scrollbars.bars.count();
}

test "a measured list whose view goes and comes back under its key shows the row it showed, where it showed it, from its first frame" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 1000), try .init(testing.allocator, 1000) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    // Far down the first log, a row stands across the list's top.
    try rooms.scroll(log_target, .{ .y = 7005 });
    const left = try topRow(rooms, &logs[0], 40);
    try testing.expect(left.id > 100);

    // The second log takes its place, and the bar the scroll showed fades.
    try show(rooms, &shown, 1);
    try rooms.settle();
    try harness.advance(.fromSeconds(2));
    try testing.expectEqual(0, barsShown(rooms));

    // Shown again, the first log shows that row where it stood, in the
    // frame that mounts it. Nothing scrolled to put it there, so no bar
    // shows.
    try show(rooms, &shown, 0);
    try testing.expectEqual(left, try topRow(rooms, &logs[0], 40));
    try rooms.settle();
    try testing.expectEqual(left, try topRow(rooms, &logs[0], 40));
    try testing.expectEqual(0, barsShown(rooms));
}

test "a measured list whose view goes after a scroll that ran no body comes back where that scroll left it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 1000), try .init(testing.allocator, 1000) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try rooms.scroll(log_target, .{ .y = 7005 });
    // Two rows on, inside the rows declared: no body runs, so the anchor
    // the last render took lags the offset.
    const runs = logs[0].runs;
    try rooms.scroll(log_target, .{ .y = 40 });
    try testing.expectEqual(runs, logs[0].runs);
    const left = try topRow(rooms, &logs[0], 40);

    try show(rooms, &shown, 1);
    try rooms.settle();
    try show(rooms, &shown, 0);
    try testing.expectEqual(left, try topRow(rooms, &logs[0], 40));
}

test "a measured list that follows its end and goes after a scroll up from it that ran no body comes back where that scroll left it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 50), try .init(testing.allocator, 50) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    logs[0].follow = .end;
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 49)));
    const runs = logs[0].runs;
    try rooms.scroll(log_target, .{ .y = -45 });
    try testing.expectEqual(runs, logs[0].runs);
    const left = try topRow(rooms, &logs[0], 40);

    try show(rooms, &shown, 1);
    try rooms.settle();
    try show(rooms, &shown, 0);
    try testing.expectEqual(left, try topRow(rooms, &logs[0], 40));
}

test "a measured list that went at its end comes back at its end with the rows that came while it was gone, and follows the rows that come after" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 50), try .init(testing.allocator, 50) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    logs[0].follow = .end;
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 49)));

    // Seven rows come while the second log shows.
    try show(rooms, &shown, 1);
    try rooms.settle();
    try logs[0].add(testing.allocator, 7);
    try show(rooms, &shown, 0);
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 56)));
    try rooms.settle();
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 56)));

    try logs[0].add(testing.allocator, 3);
    try wakeShown(rooms);
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 59)));
}

test "a measured list never shown starts at its top or at its end, as its alignment and its following say, with no scroll" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [3]Log.Data = .{ try .init(testing.allocator, 50), try .init(testing.allocator, 50), try .init(testing.allocator, 50) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    logs[1].alignment = .bottom;
    logs[2].follow = .end;
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try testing.expectEqual(40, (try rowRect(rooms, 0)).y);
    try testing.expectEqual(0, barsShown(rooms));
    for (1..3) |log| {
        try show(rooms, &shown, log);
        try testing.expectEqual(140, bottomOf(try rowRect(rooms, 49)));
        try rooms.settle();
        try testing.expectEqual(140, bottomOf(try rowRect(rooms, 49)));
        try testing.expectEqual(0, barsShown(rooms));
    }
}

test "a measured list that its body leaves out and declares again stands where it was" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 1000);
    defer state.deinit(testing.allocator);
    const log = try openLog(&harness, &state);
    try log.scroll(log_target, .{ .y = 4005 });
    const left = try topRow(log, &state, 20);
    try testing.expect(left.id > 100);

    state.is_hidden = true;
    log.window.invalidate();
    try log.settle();
    try testing.expectError(error.TargetNotFound, log.find(log_target));
    state.is_hidden = false;
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(left, try topRow(log, &state, 20));
}

test "a measured list that its body leaves out after a scroll that ran no body stands where that scroll left it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]f32{ 0, 4005 }) |far| {
        var state: Log.Data = try .init(testing.allocator, 1000);
        defer state.deinit(testing.allocator);
        const log = try openLog(&harness, &state);
        try log.scroll(log_target, .{ .y = far });
        // Two rows on, inside the rows declared.
        const runs = state.runs;
        try log.scroll(log_target, .{ .y = 40 });
        try testing.expectEqual(runs, state.runs);
        const left = try topRow(log, &state, 20);

        state.is_hidden = true;
        log.window.invalidate();
        try log.settle();
        try testing.expectError(error.TargetNotFound, log.find(log_target));
        state.is_hidden = false;
        log.window.invalidate();
        try log.window.frame();
        try testing.expectEqual(left, try topRow(log, &state, 20));
    }
}

test "a measured list that comes back with fewer rows than the row it showed shows its end" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 1000), try .init(testing.allocator, 1000) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try rooms.scroll(log_target, .{ .y = 10000 });
    try testing.expect((try topRow(rooms, &logs[0], 40)).id > 100);

    try show(rooms, &shown, 1);
    try rooms.settle();
    logs[0].ids.shrinkRetainingCapacity(100);
    try show(rooms, &shown, 0);
    try rooms.settle();
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 99)));
}

test "rows replaced while a measured list is gone leave the row it showed in place" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 300), try .init(testing.allocator, 300) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    try logs[0].ids.ensureTotalCapacity(testing.allocator, 400);
    @memset(logs[0].heights.items, 20);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try rooms.scroll(log_target, .{ .y = 2000 });
    try testing.expectEqual(Placed{ .id = 100, .y = 40 }, try topRow(rooms, &logs[0], 40));

    // Five rows go in at the start of the first log while the second shows,
    // and a body tells its list.
    try show(rooms, &shown, 1);
    try rooms.settle();
    edit = .{ .log = 0, .start = 0, .len = 0, .count = 5 };
    try rooms.click(.{ .id = .named("rooms") });
    try testing.expectEqual(305, logs[0].ids.items.len);
    try show(rooms, &shown, 0);
    try rooms.settle();
    try testing.expectEqual(Placed{ .id = 100, .y = 40 }, try topRow(rooms, &logs[0], 40));
}

test "rows put in front of a measured list while its view is gone, of which nobody tells it, leave the row it showed where it showed it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 1000), try .init(testing.allocator, 1000) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try rooms.scroll(log_target, .{ .y = 7005 });
    const left = try topRow(rooms, &logs[0], 40);

    // Three rows, fewer than the list declares past its top; a page of
    // fifty, more than it declares, as a chat's older messages come; and a
    // page with two rows at the end, as messages come while a room is
    // away. Each time the rows come while the second log shows, and no body
    // tells the first log's list.
    for ([_][2]usize{ .{ 3, 0 }, .{ 50, 0 }, .{ 50, 2 } }) |came| {
        try show(rooms, &shown, 1);
        try rooms.settle();
        try harness.advance(.fromSeconds(2));
        for (0..came[0]) |row| try logs[0].newRow(testing.allocator, row);
        try logs[0].add(testing.allocator, came[1]);
        try show(rooms, &shown, 0);
        try testing.expectEqual(left, try topRow(rooms, &logs[0], 40));
        try rooms.settle();
        try testing.expectEqual(left, try topRow(rooms, &logs[0], 40));
        try testing.expectEqual(0, barsShown(rooms));
    }
}

test "a measured list whose rows all went while its view was gone shows its end when it comes back" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 1000), try .init(testing.allocator, 1000) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);

    // Each time, in the middle of the log, which then starts over while
    // the second log shows: with fewer rows than the row it showed, and
    // with more rows than it had.
    for ([_]usize{ 40, 1200 }) |count| {
        try rooms.scroll(log_target, .{ .y = 7005 });
        try testing.expect((try topRow(rooms, &logs[0], 40)).id > 100);
        try show(rooms, &shown, 1);
        try rooms.settle();
        logs[0].ids.clearRetainingCapacity();
        try logs[0].add(testing.allocator, count);
        try show(rooms, &shown, 0);
        const last = logs[0].ids.items[count - 1];
        try testing.expectEqual(140, bottomOf(try rowRect(rooms, last)));
        try rooms.settle();
        try testing.expectEqual(140, bottomOf(try rowRect(rooms, last)));
        try rooms.scroll(log_target, .{ .y = -1e6 });
    }
}

test "a body that scrolls a measured list in the render that brings it back shows where it scrolled, not the place the list kept" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [2]Log.Data = .{ try .init(testing.allocator, 1000), try .init(testing.allocator, 1000) };
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    try rooms.scroll(log_target, .{ .y = 7005 });

    // To its end, as a chat that opens a room at its newest message asks.
    try show(rooms, &shown, 1);
    try rooms.settle();
    logs[0].scroll_to = std.math.floatMax(f32);
    try show(rooms, &shown, 0);
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 999)));
    try rooms.settle();
    try testing.expectEqual(140, bottomOf(try rowRect(rooms, 999)));

    // To a row's top: row 3 starts 20 + 30 + 10 down the content.
    try show(rooms, &shown, 1);
    try rooms.settle();
    logs[0].scroll_to = 60;
    try show(rooms, &shown, 0);
    try testing.expectEqual(Placed{ .id = 3, .y = 40 }, try topRow(rooms, &logs[0], 40));
    try rooms.settle();
    try testing.expectEqual(Placed{ .id = 3, .y = 40 }, try topRow(rooms, &logs[0], 40));
}

test "a window keeps the places of the measured lists that went last, as many as `most_gone`" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var logs: [most_gone + 2]Log.Data = undefined;
    for (&logs) |*log| {
        log.* = try .init(testing.allocator, 300);
        @memset(log.heights.items, 20);
    }
    defer for (&logs) |*log| log.deinit(testing.allocator);
    var shown: usize = 0;
    var edit: Rooms.Edit = .{};
    const rooms = try openRooms(&harness, &logs, &shown, &edit);
    // The first two logs stand at their row 100.
    try rooms.scroll(log_target, .{ .y = 2000 });
    try show(rooms, &shown, 1);
    try rooms.settle();
    try rooms.scroll(log_target, .{ .y = 2000 });
    try testing.expectEqual(Placed{ .id = 100, .y = 40 }, try topRow(rooms, &logs[1], 40));

    // Each log after them shows in turn, which makes one more go. Once the
    // last shows, one more than `most_gone` went, and the first went
    // first.
    for (2..logs.len) |log| {
        try show(rooms, &shown, log);
        try rooms.settle();
    }
    // The second comes back where it was, though the last goes in the same
    // frame and it went before every other kept.
    try show(rooms, &shown, 1);
    try rooms.settle();
    try testing.expectEqual(Placed{ .id = 100, .y = 40 }, try topRow(rooms, &logs[1], 40));
    // The first comes back new, at its top.
    try show(rooms, &shown, 0);
    try rooms.settle();
    try testing.expectEqual(Placed{ .id = 0, .y = 40 }, try topRow(rooms, &logs[0], 40));
}

test "a measured list in an element that is not displayed declares no more rows from frame to frame, runs its body once in each, and shows the row it showed when it is displayed again" {
    const By = enum { body, sheet };
    for ([_]Alignment{ .top, .bottom }) |alignment| for ([_]Follow{ .none, .end }) |follow| for ([_]f32{ 0, 12 }) |padding| for ([_]By{ .body, .sheet }) |by| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Log.Data = try .init(testing.allocator, 200);
        defer state.deinit(testing.allocator);
        state.alignment = alignment;
        state.follow = follow;
        state.padding = padding;
        state.display = .none;
        const log = try openLog(&harness, &state);
        try expectWarm(log, &state);

        // Shown for the first time, it starts as a new list does.
        state.display = .flex;
        log.window.invalidate();
        try log.settle();
        const is_at_end = alignment == .bottom or follow == .end;
        const edge = try rowRect(log, if (is_at_end) 199 else 0);
        try testing.expectEqual(if (is_at_end) 120 - padding else 20 + padding, if (is_at_end) edge.y + edge.h else edge.y);

        try log.scroll(log_target, .{ .y = if (is_at_end) -1000 else 1000 });
        const middle = middleRow(log);
        const before = try rowRect(log, middle);
        for (0..2) |_| {
            switch (by) {
                .body => {
                    state.display = .none;
                    log.window.invalidate();
                },
                .sheet => try log.window.setSheet(".frame { display: none }", null),
            }
            try log.settle();
            try expectWarm(log, &state);
            switch (by) {
                .body => {
                    state.display = .flex;
                    log.window.invalidate();
                },
                .sheet => try log.window.setSheet(null, null),
            }
            try log.settle();
            try testing.expectEqual(before, try rowRect(log, middle));
        }
    };
}

/// Expects frames in which the log's body runs, and nothing it reads
/// changed, to run it once each and to declare the rows it declared.
fn expectWarm(log: *Harness.Driver, state: *const Log.Data) !void {
    // A scroll that ran no body leaves the next run other rows to declare.
    log.window.invalidate();
    try log.settle();
    const rows = logClip(log).list.?.rows;
    for (0..3) |_| {
        const runs = state.runs;
        log.window.invalidate();
        try log.window.frame();
        try testing.expectEqual(runs + 1, state.runs);
        try testing.expectEqual(rows, logClip(log).list.?.rows);
        try testing.expect(!log.window.core.needsFrame());
    }
}

/// The row in the middle of those the log's list declared, which shows.
fn middleRow(log: *Harness.Driver) u32 {
    const rows = logClip(log).list.?.rows;
    return (rows.first + rows.end) / 2;
}

test "rows put in front of those a measured list shows while it is not displayed leave them in place" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 200);
    defer state.deinit(testing.allocator);
    try state.ids.ensureTotalCapacity(testing.allocator, 300);
    state.alignment = .bottom;
    state.follow = .end;
    state.edit = .{ .replace = .{ .start = 0, .len = 0, .count = 100 } };
    const log = try openLog(&harness, &state);
    try log.scroll(log_target, .{ .y = -1000 });
    const shown = try topRow(log, &state, 20);

    // The rows that come are taller together than all those from the one at
    // the top down, and the body runs more than once before the list shows.
    state.display = .none;
    try log.click(.{ .id = .named("bar") });
    try testing.expectEqual(300, state.ids.items.len);
    for (0..2) |_| {
        log.window.invalidate();
        try log.settle();
    }
    state.display = .flex;
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(shown, try topRow(log, &state, 20));
}

test "a body that scrolls a measured list while it is not displayed shows it there when it is displayed again" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Log.Data = try .init(testing.allocator, 200);
    defer state.deinit(testing.allocator);
    @memset(state.heights.items, 20);
    const log = try openLog(&harness, &state);
    try log.scroll(log_target, .{ .y = 1000 });

    state.display = .none;
    log.window.invalidate();
    try log.settle();
    state.scroll_to = 2000;
    log.window.invalidate();
    try log.settle();
    state.display = .flex;
    log.window.invalidate();
    try log.settle();
    try testing.expectEqual(Placed{ .id = 100, .y = 20 }, try topRow(log, &state, 20));
}
