//! Cuts the content of columns, which `layout.zig` laid out as one tall
//! column, into the columns of its container, as css-break-3 and
//! css-multicol-1 say.
//!
//! The walk gives each element its place in the *flow* of its container: a
//! coordinate that runs down one column and goes on at the top of the next.
//! What must not be cut moves to the start of the next column, what follows
//! moves with it, and a box whose height is `auto` grows by as much. `finish`
//! then moves what stands in each column to where the column stands.

const std = @import("std");
const Allocator = std.mem.Allocator;
const block_item = @import("block_item.zig");
const css_alignment = @import("alignment.zig");
const css_columns = @import("columns.zig");
const css_flows = @import("flows.zig");
const css_gaps = @import("gaps.zig");
const css_grid = @import("grid.zig");
const css_grid_lanes = @import("grid_lanes.zig");
const geometry = @import("../geometry.zig");
const grid_area = @import("grid_area.zig");
const inline_layout = @import("inline.zig");
const layout = @import("../layout.zig");
const logical = @import("../css/logical.zig");
const position = @import("position.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;
const Point = geometry.Point;
const Container = css_columns.Container;
const Fits = @import("text_fit.zig").Fits;

const none = css_columns.none;
const inf = std.math.inf(f32);

/// The least of the flow that a column holds, however low it is, so that a
/// walk always goes on (css-break-3 §4.4).
const least_height = 1;

/// The most columns that a container has.
const max_columns = 10_000;

/// How far apart two edges count as one, less than a pixel of any screen.
pub const tolerance = 1.0 / 64.0;

/// One column of a container.
pub const Column = struct {
    /// Where it starts in the flow of its container, and how much of that
    /// flow it holds.
    start: f32,
    height: f32,
    /// How much of the flow may start in it, which is less than its height
    /// where something that cannot be cut goes past its end.
    room: f32,
    /// The element that goes past `room`, down to `height`, or none.
    past: u32 = none,
    /// The row of columns it stands in.
    row: u32,
    /// Whether all that it holds is past the end of a box that clips it.
    is_hidden: bool = false,
    /// Where in the flow the rows before a forced break of a table end it.
    stop: f32 = inf,
    /// How far what stands in it moves from the flow to the view, and its
    /// top left corner there, both in the flow of its container.
    by: Point = .{},
    at: Point = .{},
    /// The first and the last baseline in it, as `baselinesIn` finds them.
    baselines: [2]Baseline = @splat(.{}),

    const Baseline = struct {
        /// How far below the top of the content box of the container it lies.
        y: f32 = 0,
        /// The box whose baseline it is, or `none`.
        of: u32 = none,
    };

    /// Down to where box `n` goes in it before it goes on in the next one:
    /// what goes past its room, the boxes around that and those inside it go
    /// to the end of that, and every other box to the end of the room.
    pub fn heightFor(column: *const Column, n: u32, ends: []const u32) f32 {
        const past = column.past;
        if (past == none or (n <= past and past < ends[n]) or (past < n and n < ends[past])) return column.height;
        return column.room;
    }
};

/// The columns of a container that stand beside each other, between two
/// elements that span them and in one column of the container around.
pub const Row = struct {
    /// Its top, in the flow of the container around.
    y: f32,
    /// The column of the container around that it stands in.
    outer: u32,
    /// Its first column.
    first: u32,
    height: f32,
    /// The most that its height may be.
    limit: f32,
    /// How far down the rules between its columns go: its height, and in the
    /// last row to the end of the content box.
    shown: f32 = 0,
    /// The least height that would hold one more thing in one of its columns.
    shortage: f32 = inf,
    /// Whether it holds content, all of which ends above the element that
    /// spans the columns under it.
    is_apart: bool = false,
    /// Whether an element that spans the columns stands above it.
    is_under_span: bool = false,
};

/// The gap between two tiers of columns (css-multicol-2 §3.4).
pub const TierGap = struct {
    /// Where it starts and ends, in the flow of the container around.
    top: f32,
    bottom: f32,
    /// The column of the container around that it stands in, or `none` where a
    /// break took it (css-align-3 §8).
    outer: u32,
};

/// What the walks so far found of a row of columns.
pub const Plan = struct {
    phase: enum {
        /// Where it stands is still to say what room it has.
        unknown,
        /// Its content stands in one column, to be measured.
        measuring,
        /// `height` is a guess, no more than the height that holds all of
        /// its content.
        trying,
        settled,
    } = .measuring,
    height: f32 = inf,
    /// Whether it takes all the height there is, with each column filled
    /// before the next (css-multicol-1 §7.1).
    is_filled: bool = false,
    /// Whether its content needs more room than the column around has left.
    skips: bool = false,
    /// Whether it is only taken to fill its tier, and is to be balanced where
    /// it does not.
    is_tentative: bool = false,
    /// The least height that a walk at `height`, which broke elsewhere, found
    /// would hold one more thing.
    shortage: f32 = inf,

    fn grow(plan: *Plan, height: f32) void {
        plan.height = height;
        plan.shortage = inf;
    }
};

/// Where the walk put an element in the flow of its container.
pub const Place = struct {
    /// The container whose flow it is in, or `none` for one that spans the
    /// columns of a container that no other holds.
    flow: u32 = none,
    /// Its first and last columns.
    first: u32 = 0,
    last: u32 = 0,
    /// Its top border edge, not a number for an element that the walk did not
    /// place.
    top: f32 = std.math.nan(f32),
    bottom: f32 = 0,
    /// What the boxes around it that draw their edges on every fragment take
    /// at the top and the bottom of each column, up to the column `until`,
    /// where they end.
    over: f32 = 0,
    under: f32 = 0,
    until: u32 = std.math.maxInt(u32),
    /// Where a height of its own ends it, before the row under an element
    /// that spans the columns, down to which it holds.
    stop: f32 = inf,
    /// Whether it is a box on the lines of a paragraph that is broken, which
    /// goes from `over` to `bottom` in the flow, where its paragraph stands.
    is_line: bool = false,
    /// Whether it is a float that a break took over to a later column.
    is_dropped: bool = false,

    pub fn isSet(place: Place) bool {
        return !std.math.isNan(place.top);
    }
};

/// The lines of a paragraph that stand in one column.
pub const Piece = struct {
    node: u32,
    /// Its first line and the one past its last.
    first: u32,
    end: u32,
    flow: u32,
    column: u32,
    /// How far the lines moved in the flow, and after `finish`, how far they
    /// stand from where the paragraph's corner puts them.
    by: Point,
    /// Where the first line of the element would stand before the cut.
    top: f32,
};

/// A part of a box that is broken.
pub const Fragment = struct {
    node: u32,
    flow: u32,
    column: u32,
    /// Where it stands in the view.
    rect: Rect,
    /// Where it starts in its flow.
    start: f32,
    /// How much of the box stands before it in its flow.
    offset: f32,
    /// The height of the whole box there.
    whole: f32,
    is_first: bool,
    is_last: bool,
    /// The first record that paint drew it with, or `none`, and whether that
    /// is a quad of its own and not the whole box cut to it.
    record: u32 = none,
    is_slice: bool = false,
};

/// A header or a footer of a table that stands in one more column that the
/// table goes through (css-tables-3 §repeated-headers).
pub const Repeat = struct {
    node: u32,
    /// How far it stands there from where it is laid out.
    by: Point,
};

/// The records that paint drew an element of a `Repeat` with once more.
pub const Copy = struct { node: u32, from: u32, to: u32, count: u32, by: Point };

/// What a walk found and paint reads.
pub const Cut = struct {
    places: std.ArrayList(Place) = .empty,
    pieces: std.ArrayList(Piece) = .empty,
    /// The fragments of each broken box, by element and then by column.
    broken: std.ArrayList(Fragment) = .empty,
    early: std.ArrayList(Early) = .empty,
    floats: std.ArrayList(Float) = .empty,
    /// The boxes being placed that go beside no float, the outermost first,
    /// and the columns that those which are placed start under a float in.
    apart: std.ArrayList(Apart) = .empty,
    lows: std.ArrayList(Low) = .empty,
    /// The rows of boxes being placed, and their boxes.
    bands: std.ArrayList(Band) = .empty,
    items: std.ArrayList(Item) = .empty,
    /// The lanes of the containers being placed that stack their boxes down.
    lanes: std.ArrayList(Lane) = .empty,
    /// The column whose part of a transformed box paint draws, or null while
    /// it draws every column.
    shown: ?Spot = null,
    /// The column whose part of an element paint draws, or null for each.
    column: ?u32 = null,
    /// What each step of paint that opens or closes a plane goes on to draw,
    /// and how many of them it has taken.
    turns: std.ArrayList(Turn) = .empty,
    turned: usize = 0,
    repeats: std.ArrayList(Repeat) = .empty,
    copies: std.ArrayList(Copy) = .empty,

    pub fn deinit(cut: *Cut, gpa: Allocator) void {
        cut.repeats.deinit(gpa);
        cut.copies.deinit(gpa);
        cut.turns.deinit(gpa);
        cut.places.deinit(gpa);
        cut.pieces.deinit(gpa);
        cut.broken.deinit(gpa);
        cut.early.deinit(gpa);
        cut.floats.deinit(gpa);
        cut.apart.deinit(gpa);
        cut.lows.deinit(gpa);
        cut.bands.deinit(gpa);
        cut.items.deinit(gpa);
        cut.lanes.deinit(gpa);
    }

    /// The fragments of element `n`, empty where it is not broken.
    pub fn fragmentsOf(cut: *const Cut, n: u32) []Fragment {
        const range = std.sort.equalRange(Fragment, cut.broken.items, n, orderFragment);
        return cut.broken.items[range[0]..range[1]];
    }

    /// The parts of the lines of element `n`, empty where all of them stand
    /// where its corner puts them.
    pub fn piecesOf(cut: *const Cut, n: u32) []const Piece {
        const range = std.sort.equalRange(Piece, cut.pieces.items, n, orderPiece);
        return cut.pieces.items[range[0]..range[1]];
    }
};

/// One column of a container.
pub const Spot = struct {
    flow: u32,
    column: u32,

    /// Whether column `column` of container `flow` is this one or stands in it.
    pub fn holds(spot: Spot, columns: *const css_columns.Scratch, flow: u32, column: u32) bool {
        return columnIn(columns, flow, column, spot.flow) == spot.column;
    }
};

/// A step of paint that opens or closes a plane: the column that it draws from
/// there on, and whether the plane is that of one fragment.
pub const Turn = struct { spot: ?Spot, is_fragment: bool = false };

/// The column of container `around` that column `column` of container `flow`
/// stands in, or null where it stands in none.
pub fn columnIn(columns: *const css_columns.Scratch, flow: u32, column: u32, around: u32) ?u32 {
    const all = columns.all();
    var at = flow;
    var k = column;
    while (at != none) {
        if (at == around) return k;
        k = all[at].rows.items[all[at].columns.items[k].row].outer;
        at = columns.cut.places.items[all[at].node].flow;
    }
    return null;
}

/// Where the cut placed element `n`, or for one that it placed with the lines
/// or the box around it, that.
pub fn placeOf(tape: *const Tape, n: u32) Place {
    const places = tape.layout_scratch.?.columns.?.cut.places.items;
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (!places[at].isSet() and !places[at].is_line) : (at = parents[at]) if (at == 0) return .{};
    return places[at];
}

/// The columns that break element `node`, for what paint places by lines
/// through the whole of it, as the collapsed borders of a table.
pub const Breaks = struct {
    columns: *const css_columns.Scratch,
    rects: []const Rect,
    flow: u32,
    first: u32,
    last: u32,
    /// How far down a relative position moved the element after the cut.
    moved: f32,
    scale: f32,
    /// The mode of the columns.
    mode: style.WritingMode,

    /// `tape` is in the flow of the columns where `rectInFlow` is to be read.
    /// Null for an element that no column breaks.
    pub fn of(tape: *const Tape, node: u32, scale: f32) ?Breaks {
        const columns = tape.columnScratch() orelse return null;
        const fragments = columns.cut.fragmentsOf(node);
        if (fragments.len == 0) return null;
        const place = columns.cut.places.items[node];
        const by = columns.all()[place.flow].columns.items[place.first].by;
        const mode = flowMode(columns, place.flow);
        return .{
            .columns = columns,
            .rects = tape.nodes.items(.rect),
            .flow = place.flow,
            .first = place.first,
            .last = place.last,
            .moved = mode.flowRect(fragments[0].rect, .{}).y - snapped(place.top + by.y, scale, layout.halvesOf(mode)[1]),
            .scale = scale,
            .mode = mode,
        };
    }

    /// Where element `n` stands in the flow, which is one tall column.
    pub fn rectInFlow(breaks: *const Breaks, n: u32) Rect {
        const place = breaks.columns.cut.places.items[n];
        const fragments = breaks.columns.cut.fragmentsOf(n);
        const rect = if (fragments.len != 0) breaks.mode.flowRect(fragments[0].rect, .{}) else breaks.rects[n];
        if (!place.isSet() or place.flow != breaks.flow) return rect;
        const by = breaks.all()[place.first].by.x;
        const exact = exactAcross(rect, &breaks.columns.all()[breaks.flow], by, breaks.scale, breaks.mode);
        return .{ .x = exact.x - by, .y = place.top, .w = exact.w, .h = place.bottom - place.top };
    }

    /// `at`, a corner in the flow, on the device pixels that layout gives its edges.
    fn cornerOf(breaks: *const Breaks, at: geometry.Point) geometry.Point {
        const halves = layout.halvesOf(breaks.mode);
        return .{ .x = snapped(at.x, breaks.scale, halves[0]), .y = snapped(at.y, breaks.scale, halves[1]) };
    }

    /// Whether a column ends between what ends at `end` and what starts at
    /// `start` under it.
    pub fn areApart(breaks: *const Breaks, end: f32, start: f32) bool {
        for (breaks.all()[breaks.first + 1 .. breaks.last + 1]) |column| {
            if (column.start >= end - tolerance and column.start <= start + tolerance) return true;
        }
        return false;
    }

    /// `rect`, which is in the flow, as whole as it is there, where the column
    /// that holds `part` of the view shows it.
    pub fn around(breaks: *const Breaks, rect: Rect, part: Rect) Rect {
        const center: Point = .{ .x = part.x + part.w / 2, .y = part.y + part.h / 2 };
        const width = breaks.columns.all()[breaks.flow].width;
        const by = for (breaks.all()[breaks.first .. breaks.last + 1]) |column| {
            if (holds(.{ .x = column.at.x, .y = column.at.y, .w = width, .h = column.height }, center)) break column.by;
        } else return rect;
        const corner = breaks.cornerOf(.{ .x = rect.x + by.x, .y = rect.y + by.y });
        return .{ .x = corner.x, .y = corner.y + breaks.moved, .w = rect.w, .h = rect.h };
    }

    /// `rect`, which holds what stands from `top` to `bottom` in the flow,
    /// without the room that the end of a column leaves above or below that.
    pub fn trimmed(breaks: *const Breaks, rect: Rect, top: f32, bottom: f32) Rect {
        var start = rect.y;
        for (breaks.all()[breaks.first + 1 .. breaks.last + 1]) |column| {
            if (column.start <= top + tolerance) start = @max(start, column.start);
        }
        const end = if (breaks.areApart(bottom, rect.y + rect.h)) bottom else rect.y + rect.h;
        return .{ .x = rect.x, .y = start, .w = rect.w, .h = end - start };
    }

    /// The parts of `rect`, which is in the flow, in the columns. With
    /// `inside`, none covers what the boxes around that element take at the top
    /// and the bottom of each column.
    pub fn parts(breaks: *const Breaks, rect: Rect, inside: ?u32) Parts {
        return .{ .breaks = breaks, .rect = rect, .place = if (inside) |n| breaks.columns.cut.places.items[n] else .{}, .k = breaks.first };
    }

    pub const Parts = struct {
        breaks: *const Breaks,
        rect: Rect,
        place: Place,
        k: u32,

        pub fn next(it: *Parts) ?Rect {
            const breaks = it.breaks;
            const rect = it.rect;
            while (it.k <= breaks.last) {
                const k = it.k;
                it.k += 1;
                const column = breaks.all()[k];
                const over = if (k <= it.place.until) it.place.over else 0;
                const under = if (k < it.place.until) it.place.under else 0;
                const top = if (k == breaks.first) rect.y else @max(rect.y, column.start + over);
                const bottom = if (k == breaks.last) rect.y + rect.h else @min(rect.y + rect.h, column.start + column.height - under);
                if (bottom - top <= tolerance) continue;
                const low = breaks.cornerOf(.{ .x = rect.x + column.by.x, .y = top + column.by.y });
                const high = breaks.cornerOf(.{ .x = rect.x + rect.w + column.by.x, .y = bottom + column.by.y });
                return .{ .x = low.x, .y = low.y + breaks.moved, .w = high.x - low.x, .h = high.y - low.y };
            }
            return null;
        }
    };

    fn all(breaks: *const Breaks) []const Column {
        return breaks.columns.all()[breaks.flow].columns.items;
    }
};

/// The corners at `side` of a box.
pub fn cornersAt(side: logical.Side) [2]std.meta.FieldEnum(geometry.Corners) {
    return switch (side) {
        .top => .{ .top_left, .top_right },
        .right => .{ .top_right, .bottom_right },
        .bottom => .{ .bottom_left, .bottom_right },
        .left => .{ .top_left, .bottom_left },
    };
}

/// Takes the round corners at `side` of a box away.
pub fn squareOff(radii: *geometry.Corners, side: logical.Side) void {
    for (cornersAt(side)) |corner| switch (corner) {
        inline else => |name| @field(radii, @tagName(name)) = 0,
    };
}

fn orderFragment(n: u32, fragment: Fragment) std.math.Order {
    return std.math.order(n, fragment.node);
}

fn orderPiece(n: u32, piece: Piece) std.math.Order {
    return std.math.order(n, piece.node);
}

/// A break that a later one gave way to, since it breaks fewer of the rules
/// of css-break-3 §4.4.
const Early = struct { flow: u32, node: u32, line: u32 };

/// A float that the walk placed, whose bottom margin edge was `natural`
/// before the cut and is `bottom` in `column` after it. The flow met it in
/// column `from`, when there were `pieces` pieces and `floats` floats.
const Float = struct { node: u32, side: style.Float, natural: f32, bottom: f32, from: u32, column: u32, pieces: usize, floats: usize };

/// A box that no float may overlap, which the first `floats` floats came
/// before (CSS 2.2 §9.5), and the `State.over` around it.
const Apart = struct { node: u32, floats: usize, over: f32 };

/// Where box `node` goes on in column `column`, under the floats there.
const Low = struct { node: u32, column: u32, top: f32, over: f32 };

/// Boxes that stand beside each other and go on by themselves: a line of a
/// flex container, or a row of a grid or a table.
const Band = struct {
    /// Its edges before the cut.
    top: f32,
    bottom: f32,
    /// Its lowest edge but for the margins of its boxes.
    solid: f32 = -inf,
    /// The element of a table's row, or `none`.
    row: u32 = none,
    /// Its boxes in `Cut.items`, and the most bands that one of them goes
    /// through, or how many lanes its box takes.
    first: u32,
    count: u32 = 0,
    span: u32 = 1,
    /// Whether it starts a line of a column flex container, which stands
    /// beside the ones before.
    is_first: bool = false,
    /// Whether it is a row that lengths alone size.
    is_bounded: bool = false,
};

/// Where the flow of one lane of a container that stacks its boxes down
/// stands, which goes on by itself (css-grid-3 §7.1).
const Lane = struct {
    cursor: Cursor,
    best: ?Candidate,
    kept: ?Candidate,
    run: f32,
    /// The band that came last in it.
    last: usize = 0,
};

const Item = struct {
    node: u32,
    /// The band it starts in, and how many it goes through, or its first lane.
    first: u32 = 0,
    span: u32 = 1,
    /// Where the walk left it.
    end: ?End = null,
    /// Whether it ended above a break that moved the rest of its bands on.
    has_ended: bool = false,
};

/// How well a break keeps the rules, the best last. Those for lines go
/// before those of `avoid` where not all can be kept (css-break-3 §4.4).
const Appeal = enum { last_resort, violates_avoid, violates_lines, perfect };

/// A place to break at `y` in `column`, before a child, a line or a band.
const Candidate = struct { node: u32, line: u32, appeal: Appeal, y: f32, column: u32 };

const Error = error{
    /// The container `Walk.again` is walked again.
    Again,
} || Allocator.Error;

/// The room for a row of columns that css-multicol-2 §3 has go on under each
/// other, in the flow around. What spans the columns parts it into several of
/// the rows that `Row` tells of.
const Tier = struct {
    top: f32 = 0,
    end: f32 = inf,
    /// How much of the flow around the container left out, where it went on in
    /// a later column.
    passed: f32 = 0,
    is_empty: bool = false,
    /// Where the container ends while the tier is empty, and the height of its
    /// content there.
    before: End = .{ .bottom = 0, .column = 0 },
    held: f32 = 0,

    /// Has what is left of the tier start `by` further on.
    fn pass(tier: *Tier, by: f32) void {
        tier.top += by;
        tier.end += by;
        tier.passed += by;
    }
};

/// What of the walk belongs to the flow of one container.
const State = struct {
    flow: u32 = none,
    /// The box being placed.
    at: u32 = 0,
    /// Whether nothing breaks here, as inside a box that cannot be cut.
    is_whole: bool = true,
    /// The state of the flow around, while this one is walked.
    outer: ?*State = null,
    best: ?Candidate = null,
    /// Where the box around with a height of its own ends, and the best place
    /// above that. A break in what goes past the box moves nothing that comes
    /// after it.
    bound: f32 = inf,
    kept: ?Candidate = null,
    is_avoiding: bool = false,
    /// Whether a break in the row of columns keeps less than all the rules.
    is_violating: bool = false,
    /// Whether the last thing in the flow is an element that spans the
    /// columns, with nothing after it.
    is_after_span: bool = false,
    /// What the boxes around that draw their edges on every fragment take at
    /// the top and the bottom of each column, and the last column that they
    /// reach by a height of their own.
    over: f32 = 0,
    under: f32 = 0,
    until: u32 = std.math.maxInt(u32),
    orphans: u32 = 2,
    widows: u32 = 2,
    /// The least height that holds one more thing than some column does.
    shortage: f32 = inf,
    /// While a row is measured, where the flow goes on after the last place to
    /// break it.
    run: f32 = 0,
    /// The tallest thing that cannot be cut, and the lowest bottom of what
    /// stands beside the flow.
    tallest: f32 = 0,
    lowest: f32 = 0,
    /// The most that a line may hang over both ends of a column, where
    /// `text-box-trim` cuts it.
    hang: f32 = 0,
    /// The bottom margin of the last element that spans the columns, while
    /// nothing follows it, and its bottom edge around.
    margin: f32 = 0,
    edge: f32 = 0,
    /// The height of those elements, with their margins.
    spent: f32 = 0,
    /// Whether the container is where no column around holds more of it.
    is_pinned: bool = false,
    /// The last of its tiers, where it has them.
    tier: Tier = .{},

    /// What of `over` the top of column `k` has.
    fn overAt(state: *const State, k: u32) f32 {
        return if (k <= state.until) state.over else 0;
    }

    /// What of `under` the bottom of column `k` has. A box that ends in it
    /// has its own bottom edge there, over what goes past it.
    fn underAt(state: *const State, k: u32) f32 {
        return if (k < state.until) state.under else 0;
    }
};

/// Where the flow stands after a box: its bottom edge and the column of it.
const End = struct { bottom: f32, column: u32 };

/// Where the flow stands among the children of a box.
const Cursor = struct {
    /// How far what comes next moves from where the layout put it.
    shift: f32,
    column: u32,
    /// The bottom of the last child in flow before the cut, with none the
    /// top of the content.
    natural: f32,
    has_content: bool = false,
};

const Walk = struct {
    scratch: *css_columns.Scratch,
    tape: *const Tape,
    scale: f32,
    kinds: []const Tape.Kind,
    ends: []const u32,
    parents: []const u32,
    layouts: []const Tape.Layout,
    rects: []const Rect,
    positions: ?*const position.Scratch,
    paragraphs: ?*const inline_layout.Scratch,
    /// The writing modes of the elements where they have more than one.
    turned: ?*const css_flows.Scratch,
    state: State = .{},
    /// The element out of flow that it walks, which changes the height of no
    /// row around it, or 0.
    out_of_flow: u32 = 0,
    /// The container that `error.Again` walks again, and whether that is
    /// since its first line has no room.
    again: u32 = none,
    has_no_room: bool = false,

    fn init(tape: *const Tape, scale: f32) Walk {
        const nodes = tape.nodes.slice();
        return .{
            .scratch = tape.layout_scratch.?.columns.?,
            .tape = tape,
            .scale = scale,
            .kinds = nodes.items(.kind),
            .ends = nodes.items(.end),
            .parents = nodes.items(.parent),
            .layouts = nodes.items(.layout),
            .rects = nodes.items(.rect),
            .positions = if (tape.declaredPositions().len != 0) tape.positionScratch() else null,
            .paragraphs = if (tape.declaredParagraphs().len != 0) tape.paragraphScratch() else null,
            .turned = position.turnedFlows(tape),
        };
    }

    /// Whether element `n` lays out in another mode than the flow that is cut,
    /// which no break of that flow goes through.
    fn isTurned(walk: *const Walk, n: u32) bool {
        const turned = walk.turned orelse return false;
        return turned.modes.items[n] != turned.frame;
    }

    fn gpaOf(walk: *const Walk) Allocator {
        return walk.scratch.gpa;
    }

    fn cutOf(walk: *const Walk) *Cut {
        return &walk.scratch.cut;
    }

    fn recordOf(walk: *const Walk, n: u32) ?*const Tape.RareLayout {
        const i = walk.scratch.records.items[n];
        return if (i == none) null else &walk.tape.rare_layouts.items[i];
    }

    /// What element `n` declares of columns and breaks.
    fn declaredOf(walk: *const Walk, n: u32) *const style.columns.Columns {
        const record = walk.recordOf(n) orelse return &.{};
        const lengths = walk.tape.lengthsOf(record) orelse return &.{};
        return &lengths.columns;
    }

    fn displayOf(walk: *const Walk, n: u32) style.Display {
        return if (walk.recordOf(n)) |record| record.display else .flex;
    }

    fn isOut(walk: *const Walk, n: u32) bool {
        const positions = walk.positions orelse return false;
        return positions.positionOf(n).isOutOfFlow();
    }

    fn floatOf(walk: *const Walk, n: u32) style.Float {
        return if (walk.recordOf(n)) |record| record.float else .none;
    }

    fn paragraphOf(walk: *const Walk, n: u32) ?u32 {
        const paragraphs = walk.paragraphs orelse return null;
        if (walk.kinds[n] != .box) return null;
        return paragraphs.paragraphOfNode(n);
    }

    fn container(walk: *const Walk) *Container {
        return &walk.scratch.all()[walk.state.flow];
    }

    fn put(walk: *const Walk, n: u32, top: f32, bottom: f32, first: u32, last: u32) void {
        walk.cutOf().places.items[n] = .{
            .flow = walk.state.flow,
            .first = first,
            .last = last,
            .top = top,
            .bottom = bottom,
            .over = walk.state.over,
            .under = walk.state.under,
            .until = walk.state.until,
        };
    }

    /// Where content ends in column `k`.
    fn endOf(walk: *const Walk, k: u32) f32 {
        if (walk.state.is_whole) return inf;
        const column = &walk.container().columns.items[k];
        return column.start + @max(column.room - walk.state.underAt(k), walk.state.overAt(k) + least_height);
    }

    /// Where the boxes around the content are cut at the end of column `k`,
    /// which is lower than `endOf` where something that cannot be cut goes
    /// past it.
    fn cutOffOf(walk: *const Walk, k: u32) f32 {
        if (walk.state.is_whole) return inf;
        const all = walk.container().columns.items;
        const column = &all[k];
        // One that an element which spans the columns ended may be empty.
        const least: f32 = if (column.height == 0 and k + 1 < all.len and all[k + 1].row != column.row) 0 else least_height;
        return column.start + @max(column.heightFor(walk.state.at, walk.ends) - walk.state.underAt(k), walk.state.overAt(k) + least);
    }

    /// Makes column `k` hold something that ends at `bottom` and cannot be
    /// cut, with the boxes around it, where no column follows yet.
    fn stretch(walk: *Walk, k: u32, bottom: f32) void {
        if (walk.state.is_whole) return;
        walk.state.is_violating = true;
        const all = walk.container().columns.items;
        if (k + 1 != all.len) return;
        const height = bottom + walk.state.underAt(k) - all[k].start;
        if (height <= all[k].height) return;
        all[k].height = height;
        all[k].past = walk.state.at;
    }

    /// Where content starts in column `k`.
    fn startOf(walk: *const Walk, k: u32) f32 {
        if (walk.state.is_whole) return -inf;
        const start = walk.container().columns.items[k].start;
        if (walk.cutOf().apart.items.len != 0) return walk.startUnder(k, start);
        return start + walk.state.overAt(k);
    }

    /// `startOf` where the column starts at `start` and a box around the
    /// content goes beside no float.
    noinline fn startUnder(walk: *const Walk, k: u32, start: f32) f32 {
        const over = walk.state.overAt(k);
        var top = start;
        var taken: f32 = 0;
        for (walk.cutOf().apart.items) |apart| {
            if (walk.cutOf().places.items[apart.node].flow != walk.state.flow) continue;
            const around = @min(apart.over, over);
            top = walk.clearOf(apart, k, top + around - taken);
            taken = around;
        }
        return top + over - taken;
    }

    /// Where box `apart` has room in column `k` from `top` on: under each
    /// float that stands there and would overlap it.
    fn clearOf(walk: *const Walk, apart: Apart, k: u32, top: f32) f32 {
        const rect = walk.rects[apart.node];
        var under = top;
        for (walk.cutOf().floats.items[0..apart.floats]) |float| {
            const place = walk.cutOf().places.items[float.node];
            if (place.flow != walk.state.flow or k < place.first or k > place.last) continue;
            if (k == place.first and place.top - walk.marginOf(float.node, .top) > under + tolerance) continue;
            const beside = walk.rects[float.node];
            const left = beside.x - walk.marginOf(float.node, .left);
            const right = beside.x + beside.w + walk.marginOf(float.node, .right);
            if (@min(right, rect.x + rect.w) - @max(left, rect.x) <= tolerance) continue;
            under = @max(under, if (k == place.last) float.bottom else walk.endOf(k));
        }
        return under;
    }

    fn isMeasuring(walk: *const Walk) bool {
        return walk.state.is_whole or walk.isMeasured(&walk.state);
    }

    /// Whether the last row of the flow of `state` has no height yet.
    fn isMeasured(walk: *const Walk, state: *const State) bool {
        if (state.is_whole) return false;
        const c = &walk.scratch.all()[state.flow];
        return c.plan.items[c.rows.items.len - 1].phase == .measuring;
    }

    /// `height` with the room that adding up parts of it may need.
    fn roomFor(height: f32) f32 {
        return @ceil(height / tolerance) * tolerance;
    }

    fn restart(walk: *Walk, flow: u32) Error {
        walk.again = flow;
        return error.Again;
    }

    /// Notes that column height that much more would hold something that has
    /// to break.
    fn noteShortage(walk: *Walk, amount: f32) void {
        if (amount > tolerance) walk.state.shortage = @min(walk.state.shortage, amount);
    }

    fn noteWhole(walk: *Walk, height: f32) void {
        walk.state.tallest = @max(walk.state.tallest, height + walk.state.over + walk.state.under);
    }

    /// Notes that a break may go between what ends at `bottom` and what starts
    /// at `top`: a column has to hold whole what is between that place and the
    /// one before, with the edges of the boxes that end or start there
    /// (css-break-3 §4.1).
    fn endRun(walk: *Walk, bottom: f32, top: f32) void {
        if (walk.state.is_avoiding or !walk.isMeasured(&walk.state)) return;
        walk.noteWhole(bottom - walk.state.run - walk.state.hang);
        walk.state.run = top;
    }

    /// The column after `k`, for content whose flow stands at `y`. Walks the
    /// container again where its columns can grow to hold what is left.
    fn next(walk: *Walk, k: u32, y: f32) Error!u32 {
        var column = try walk.columnAfter(k, y);
        if (walk.cutOf().apart.items.len == 0) return column;
        // The floats before a box that goes beside none may fill a column.
        while (walk.startOf(column) > walk.endOf(column) - tolerance) column = try walk.columnAfter(column, walk.endOf(column));
        return column;
    }

    fn columnAfter(walk: *Walk, k: u32, y: f32) Error!u32 {
        const c = walk.container();
        const gpa = walk.gpaOf();
        c.columns.items[k].stop = inf;
        if (k + 1 < c.columns.items.len) {
            c.columns.items[k + 1].is_hidden = false;
            return k + 1;
        }
        const r = c.rows.items.len - 1;
        const row = c.rows.items[r];
        const plan = &c.plan.items[r];
        const last = &c.columns.items[c.columns.items.len - 1];
        if (last.height == inf and hasTiers(c) and c.columns.items.len - row.first >= c.count) {
            _ = try walk.closeRow(y, k);
        } else if (last.height == inf) {
            // Only a forced break ends a column that has no end.
            last.height = @max(y, walk.state.lowest) - last.start;
            last.room = last.height;
            const start = last.start + last.height;
            try c.columns.append(gpa, .{ .start = start, .height = inf, .room = inf, .row = @intCast(r) });
            return k + 1;
        }
        const count = c.columns.items.len - row.first;
        if (count >= c.count) {
            if (plan.phase == .trying) {
                if (plan.height + tolerance < row.limit and walk.state.shortage < inf) {
                    plan.grow(@min(roomFor(plan.height + walk.state.shortage), row.limit));
                    walk.forgetEarly(walk.state.flow);
                    return walk.restart(walk.state.flow);
                }
                plan.phase = .settled;
            }
            if (hasTiers(c) and walk.fillsTier(&c.rows.items[r]) and c.rows.items.len < max_columns) {
                try walk.nextTier(&c.rows.items[r]);
                return @intCast(c.columns.items.len - 1);
            }
            if (walk.state.outer) |outer| if (!outer.is_whole and (hasTiers(c) or walk.heightLeft(c) > tolerance)) {
                try walk.nextRow(outer);
                return @intCast(c.columns.items.len - 1);
            };
        }
        const start = last.start + last.height;
        // The last of more columns than a view can use holds all that is
        // left.
        const own = if (walk.isSettled(c) and plan.is_filled and plan.height < inf) plan.height else row.height;
        const height = if (c.columns.items.len < max_columns) @max(own, least_height) else inf;
        try c.columns.append(gpa, .{ .start = start, .height = height, .room = height, .row = @intCast(r) });
        return k + 1;
    }

    /// The column after `k` for content under a forced break at `y`.
    fn force(walk: *Walk, k: u32, y: f32) Error!u32 {
        const c = walk.container();
        const r = c.rows.items.len - 1;
        const plan = &c.plan.items[r];
        if (plan.is_tentative and k + 1 == c.columns.items.len and k + 1 - c.rows.items[r].first >= c.count) {
            plan.* = .{ .skips = plan.skips };
            return walk.restart(walk.state.flow);
        }
        walk.endRun(y, y);
        const column = try walk.next(k, y);
        walk.state.run = walk.startOf(column);
        return column;
    }

    /// Whether columns that do not fit beside each other in `c` go on in
    /// another tier.
    fn hasTiers(c: *const Container) bool {
        return switch (c.declared.column_wrap) {
            .auto => c.declared.column_height != null,
            .nowrap => false,
            .wrap => true,
        };
    }

    /// How high the tiers of `c` are, or endless where each is as high as its
    /// columns.
    fn heightOfTier(walk: *const Walk, c: *const Container) f32 {
        return c.declared.column_height orelse if (walk.hasOwnHeight(c.node)) walk.ownLimit(c) else inf;
    }

    /// Whether `row` goes down to the end of its tier, and not only to that of
    /// the column around it.
    fn fillsTier(walk: *const Walk, row: *const Row) bool {
        const end = walk.state.tier.end;
        return if (end < inf) row.y + row.limit >= end - tolerance else row.limit == inf or row.height + tolerance < row.limit;
    }

    /// Goes on with a row of columns in the tier after that of `row`.
    fn nextTier(walk: *Walk, row: *const Row) Error!void {
        const at = try walk.tierAfter(row.y + row.height, row.outer);
        try walk.openRow(at.bottom, at.column);
    }

    /// Starts the next tier for content at `y` in column `k` around, and
    /// returns where that goes. What spans the columns may reach over the gap
    /// into the tier, and the content then goes under it.
    fn tierAfter(walk: *Walk, y: f32, k: u32) Error!End {
        const c = walk.container();
        const tier = &walk.state.tier;
        const gap = @max(c.declared.row_gap.px, 0);
        const height = tier.end - tier.top;
        const bottom = if (height < inf) @max(y, tier.end) else y;
        var top = (if (height < inf) tier.end else y) + gap;
        if (y > top) {
            const pitch = @max(height + gap, least_height);
            top += @floor((y - top) / pitch) * pitch;
            if (y > top and y >= top + height - tolerance) top += pitch;
        }
        if (height == inf) walk.state.spent += gap;
        const start = if (height < inf) tier.end else y;
        const is_clear = y <= start + tolerance;
        if (is_clear) try c.gaps.append(walk.gpaOf(), .{ .top = start, .bottom = top, .outer = k });
        tier.* = .{
            .top = top,
            .end = top + height,
            .passed = tier.passed,
            .before = .{ .bottom = bottom, .column = k },
            .held = bottom - c.rows.items[0].y - tier.passed,
        };
        var at: End = .{ .bottom = @max(y, top), .column = k };
        const outer = walk.state.outer orelse return at;
        if (outer.is_whole or y > top) return at;
        // One that the column around has no room for goes into the next.
        const over = (if (height < inf) tier.end else top + least_height) - walk.endAround(k);
        const inner = walk.state;
        walk.state = outer.*;
        const is_moved = over > tolerance and top > walk.startOf(k) + tolerance;
        if (is_moved) {
            walk.noteShortage(over);
            at.column = try walk.next(k, top);
            at.bottom = walk.startOf(at.column);
            walk.state.best = null;
        }
        outer.* = walk.state;
        walk.state = inner;
        if (is_moved) walk.state.tier.pass(at.bottom - top);
        if (is_moved and is_clear) c.gaps.items[c.gaps.items.len - 1].outer = none;
        return at;
    }

    /// Whether the rows of container `c` have their heights, since what it walks
    /// is out of flow in them. Columns inside that have not.
    fn isSettled(walk: *const Walk, c: *const Container) bool {
        return c.node < walk.out_of_flow;
    }

    /// Where the content of column `k` around the container ends.
    fn endAround(walk: *const Walk, k: u32) f32 {
        const outer = walk.state.outer orelse return inf;
        if (outer.is_whole) return inf;
        const around = &walk.scratch.all()[outer.flow].columns.items[k];
        return around.start + around.height - outer.underAt(k);
    }

    /// Goes on with a row of columns in the next column around.
    fn nextRow(walk: *Walk, outer: *State) Error!void {
        const c = walk.container();
        const row = c.rows.items[c.rows.items.len - 1];
        outer.shortage = @min(outer.shortage, walk.state.shortage);
        const inner = walk.state;
        walk.state = outer.*;
        const k = try walk.next(row.outer, row.y + row.height);
        const y = walk.startOf(k);
        walk.state.best = null;
        outer.* = walk.state;
        walk.state = inner;
        walk.state.tier.pass(y - (row.y + if (walk.state.tier.end < inf) row.limit else row.height));
        try walk.openRow(y, k);
    }

    /// Starts a row of columns at `y` in column `outer_column` around.
    fn openRow(walk: *Walk, y: f32, outer_column: u32) Error!void {
        const c = walk.container();
        const gpa = walk.gpaOf();
        const r = c.rows.items.len;
        var at = y;
        var k = outer_column;
        if (r == 0) {
            const height = if (hasTiers(c)) walk.heightOfTier(c) else inf;
            walk.state.tier = .{ .top = y, .end = y + height };
        }
        const skips = r < c.plan.items.len and c.plan.items[r].skips;
        const tier = &walk.state.tier;
        if (tier.end < inf and y > tier.top and (y >= tier.end - tolerance or (skips and tier.end <= walk.endAround(k) + tolerance))) {
            const start = try walk.tierAfter(y, k);
            at = start.bottom;
            k = start.column;
        } else if (skips) {
            const outer = walk.state.outer.?;
            const inner = walk.state;
            walk.state = outer.*;
            k = try walk.next(k, y);
            at = walk.startOf(k);
            outer.* = walk.state;
            walk.state = inner;
            tier.pass(at - y);
        }
        var limit = @min(if (tier.end < inf) tier.end - at else walk.heightLeft(c), walk.endAround(k) - at);
        if (!hasTiers(c)) limit = @min(limit, c.declared.column_height orelse inf);
        limit = @max(limit, 0);
        if (r == c.plan.items.len) try c.plan.append(gpa, .{ .phase = .unknown });
        const plan = &c.plan.items[r];
        if (plan.phase == .unknown) {
            const is_measured = if (walk.state.outer) |outer| walk.isMeasured(outer) else false;
            plan.* = if (walk.isSettled(c))
                .{ .phase = .settled, .height = if (limit < inf) limit else c.rows.items[r - 1].height, .is_filled = true }
            else if (tier.end < inf and c.declared.column_fill == .balance)
                .{ .phase = .settled, .height = limit, .is_filled = true, .is_tentative = true }
            else if (c.declared.column_fill == .balance or (limit == inf and is_measured))
                .{}
            else if (limit < inf)
                .{ .phase = .settled, .height = limit, .is_filled = true }
            else
                .{ .is_filled = true };
            plan.skips = skips;
        }
        const height = @min(plan.height, if (plan.phase == .measuring) inf else limit);
        const start = if (c.columns.items.len == 0) walk.contentTop(c.node) else blk: {
            const last = &c.columns.items[c.columns.items.len - 1];
            break :blk last.start + last.height;
        };
        try c.rows.append(gpa, .{ .y = at, .outer = k, .first = @intCast(c.columns.items.len), .height = height, .limit = limit });
        const least = @max(height, least_height);
        try c.columns.append(gpa, .{ .start = start, .height = least, .room = least, .row = @intCast(r) });
        walk.state.shortage = plan.shortage;
        walk.state.run = start;
        walk.state.tallest = 0;
        walk.state.hang = 0;
        walk.state.lowest = start;
        walk.state.best = null;
        walk.state.is_violating = false;
    }

    /// What the rows of container `c` leave of the most height that its columns
    /// may have. Nothing is left of a height that ends in the last row, and
    /// more columns than fit then stand beside it, css-multicol-1 §8.2.
    fn heightLeft(walk: *const Walk, c: *const Container) f32 {
        var left = walk.ownLimit(c) - walk.state.spent;
        for (c.rows.items) |row| left -= row.height;
        return left;
    }

    /// The most that the declared height of container `c` and its limit
    /// leave its columns.
    fn ownLimit(walk: *const Walk, c: *const Container) f32 {
        const padding = walk.layouts[c.node].padding;
        const height = @max(walk.rects[c.node].h - padding.top - padding.bottom, 0);
        if (walk.hasOwnHeight(c.node)) return height;
        if (walk.heightInLine(c.node)) |line| return line;
        const record = walk.recordOf(c.node) orelse return inf;
        return switch (record.max_height) {
            .percent => if (c.held != null and height + tolerance < c.held.?) height else inf,
            else => walk.mostHeight(c.node),
        };
    }

    /// Whether the height of element `n` does not follow its content.
    fn hasOwnHeight(walk: *const Walk, n: u32) bool {
        return switch (walk.layouts[n].height) {
            .fixed => !walk.isByContent(n),
            // A percent of a height that is not definite is `auto`.
            .percent => walk.isDefiniteAround(n),
            else => false,
        };
    }

    /// Whether `n` is an item of a flex container that is a column as high as
    /// its items, with a basis that puts its content before the height it
    /// declares (css-flexbox-1 §9.2).
    fn isByContent(walk: *const Walk, n: u32) bool {
        const record = walk.recordOf(n) orelse return false;
        switch (record.flex.basis) {
            .content, .min_content, .max_content, .fit_content => {},
            .auto, .fixed, .percent => return false,
        }
        if (n == 0 or walk.isOut(n)) return false;
        const parent = walk.parents[n];
        const display = walk.displayOf(parent);
        return (display == .flex or display == .inline_flex) and walk.layouts[parent].direction == .column and walk.layouts[parent].height == .fit;
    }

    /// Whether the containing block of `n`, whose height is a percent, has a
    /// height of its own.
    fn isDefiniteAround(walk: *const Walk, n: u32) bool {
        if (n == 0) return std.math.isFinite(walk.scratch.room_height);
        if (walk.isOut(n)) return true;
        var at = walk.parents[n];
        while (at != 0 and walk.displayOf(at) == .contents) at = walk.parents[at];
        return switch (walk.layouts[at].height) {
            .fixed => true,
            .percent => walk.isDefiniteAround(at),
            .grow => at == 0 and std.math.isFinite(walk.scratch.room_height),
            else => false,
        };
    }

    fn contentTop(walk: *const Walk, n: u32) f32 {
        return walk.rects[n].y + walk.layouts[n].padding.top;
    }

    /// Ends the last row of columns, whose flow stands at `y` in column `k`,
    /// and returns its bottom in the flow around. Walks the container again
    /// where the row has another height than the content needs.
    fn closeRow(walk: *Walk, y: f32, k: u32) Error!f32 {
        const c = walk.container();
        const r = c.rows.items.len - 1;
        const row = &c.rows.items[r];
        const plan = &c.plan.items[r];
        const last_bottom = @max(y, walk.state.lowest);
        if (plan.is_tentative) {
            plan.* = .{ .skips = plan.skips };
            return walk.restart(walk.state.flow);
        }
        switch (plan.phase) {
            .unknown => unreachable,
            // A row that nothing filled is as high as its content.
            .settled => if (plan.is_filled and k <= row.first and c.columns.items.len == row.first + 1) {
                const floor = if (c.floor_row == r) c.floor else 0;
                row.height = std.math.clamp(@max(last_bottom - c.columns.items[row.first].start, floor), 0, row.height);
            },
            .trying => {
                // Higher columns may keep the rules that a break did not.
                if (walk.state.is_violating and walk.state.shortage < inf and plan.height + tolerance < row.limit) {
                    plan.grow(@min(roomFor(plan.height + walk.state.shortage), row.limit));
                    walk.forgetEarly(walk.state.flow);
                    return walk.restart(walk.state.flow);
                }
                plan.phase = .settled;
            },
            .measuring => {
                const last = &c.columns.items[c.columns.items.len - 1];
                last.height = @max((if (k == c.columns.items.len - 1) last_bottom else walk.state.lowest) - last.start, 0);
                const runs = c.columns.items[row.first..];
                const floor = if (c.floor_row == r) c.floor else 0;
                const needed = @max(shared(runs, if (plan.is_filled) 1 else c.count) - walk.state.hang, walk.state.tallest, floor);
                if (needed <= tolerance) {
                    plan.phase = .settled;
                    plan.height = 0;
                    row.height = 0;
                    return row.y;
                }
                plan.phase = if (plan.is_filled) .settled else .trying;
                plan.height = @min(roomFor(needed), @max(row.limit, 0));
                walk.forgetEarly(walk.state.flow);
                return walk.restart(walk.state.flow);
            },
        }
        row.shortage = walk.state.shortage;
        return row.y + row.height;
    }

    /// Whether a later column around has more room for a row than the one that
    /// `row` stands in.
    fn hasMoreRoom(walk: *const Walk, row: Row) bool {
        if (walk.state.tier.end < inf and walk.fillsTier(&row)) return row.y > walk.state.tier.top + tolerance;
        const outer = walk.state.outer orelse return false;
        if (outer.is_whole) return false;
        const around = &walk.scratch.all()[outer.flow].columns.items[row.outer];
        return row.y > around.start + outer.overAt(row.outer) + tolerance;
    }

    /// How high a row may be that goes on after `row`, in the next tier or in
    /// the next column around.
    fn roomAfter(walk: *const Walk, row: *const Row) f32 {
        const tier = walk.state.tier;
        if (tier.end < inf and walk.fillsTier(row)) return tier.end - tier.top;
        const outer = walk.state.outer orelse return 0;
        const around = &walk.scratch.all()[outer.flow].columns.items[row.outer];
        return around.height - outer.over - outer.under;
    }

    /// A column for something `height` high that column `k`, which holds
    /// nothing yet, is too low for: the first of a new row in the next column
    /// around, where that has more room. Null where none does, or where the
    /// break that this takes keeps the rules no better than `appeal`, that of
    /// what stays.
    fn higher(walk: *Walk, k: u32, height: f32, appeal: Appeal) Error!?u32 {
        if (walk.state.is_whole) return null;
        const c = walk.container();
        const r = c.columns.items[k].row;
        const row = c.rows.items[r];
        if (height + walk.state.over + walk.state.under <= row.height + tolerance) return null;
        if (r + 1 < c.rows.items.len) {
            // What stands beside the flow has opened the next row already.
            const below = c.rows.items[r + 1];
            return if (!below.is_under_span and below.height > row.height + tolerance) below.first else null;
        }
        const plan = &c.plan.items[r];
        if (plan.phase == .measuring or (k == row.first and k + 1 != c.columns.items.len) or !walk.hasMoreRoom(row)) return null;
        if (plan.height + tolerance < row.limit) return null;
        if (appeal == .violates_lines and height > walk.roomAfter(&row) + tolerance) return null;
        if (k != row.first) {
            // The boxes around it go on through the columns that it leaves.
            while (c.columns.items.len - row.first < c.count) _ = try walk.next(@intCast(c.columns.items.len - 1), walk.startOf(k));
            if (walk.state.tier.end < inf and walk.fillsTier(&row)) try walk.nextTier(&row) else try walk.nextRow(walk.state.outer.?);
            return @intCast(c.columns.items.len - 1);
        }
        if (r != 0) {
            if (plan.skips) return null;
            plan.* = .{ .phase = .unknown, .skips = true };
            return walk.restart(walk.state.flow);
        }
        if (walk.state.is_pinned) return null;
        if (walk.state.outer.?.best) |best| if (@backingInt(best.appeal) <= @backingInt(appeal)) return null;
        walk.has_no_room = true;
        return walk.restart(walk.state.flow);
    }

    /// The least height at which `count` columns share out runs of content,
    /// each of which starts a column, as if all of it could be cut anywhere.
    fn shared(runs: []const Column, count: u32) f32 {
        var tallest: f32 = 0;
        for (runs) |run| tallest = @max(tallest, run.height);
        if (runs.len >= count) return tallest;
        // Each column that is left goes to the run whose share is highest.
        var low: f32 = 0;
        var high = tallest;
        var steps: u32 = 0;
        while (steps < 40) : (steps += 1) {
            const middle = (low + high) / 2;
            if (middle <= 0) break;
            var needed: f32 = 0;
            for (runs) |run| needed += columnsAt(run.height, middle);
            if (needed <= @as(f32, @floatFromInt(count))) high = middle else low = middle;
        }
        // The share of a run to the last bit, which the halving comes near.
        var share: f32 = 0;
        for (runs) |run| share = @max(share, run.height / columnsAt(run.height, high));
        return share;
    }

    /// How many columns of `height` a run of content `run` high fills.
    fn columnsAt(run: f32, height: f32) f32 {
        return @max(@ceil(run / height - 1e-4), 1);
    }

    /// The least of element `n` that a column has to hold for `n` to start in
    /// it.
    fn leastOf(walk: *const Walk, n: u32) f32 {
        const height = walk.rects[n].h;
        if (walk.kinds[n] != .box or walk.isMonolithic(n) or walk.declaredOf(n).break_inside == .avoid) return height;
        const top = walk.layouts[n].padding.top;
        if (walk.paragraphOf(n)) |p| {
            if (walk.edgeBlock(n, p, .first)) |c| return walk.rects[c].y - walk.rects[n].y + walk.leastOf(c);
            const all = walk.paragraphs.?.kept.items[p].lines.lines.items;
            return if (all.len == 0) height else top + (all[0].top + all[0].height) / walk.scale;
        }
        const first = walk.edgeChild(n, .first) orelse return height;
        return walk.rects[first].y - walk.rects[n].y + walk.leastOf(first);
    }

    fn leastOfBand(walk: *const Walk, band: Band) f32 {
        if (band.row != none and walk.declaredOf(band.row).break_inside == .avoid) return band.bottom - band.top;
        var most: f32 = 0;
        for (walk.cutOf().items.items[band.first..][0..band.count]) |item| {
            most = @max(most, walk.rects[item.node].y - band.top + walk.leastOf(item.node));
        }
        return most;
    }

    fn isEarly(walk: *const Walk, n: u32, line: u32) bool {
        for (walk.cutOf().early.items) |early| {
            if (early.flow == walk.state.flow and early.node == n and early.line == line) return true;
        }
        return false;
    }

    fn forgetEarly(walk: *Walk, flow: u32) void {
        const early = &walk.cutOf().early;
        var i = early.items.len;
        while (i > 0) {
            i -= 1;
            if (early.items[i].flow == flow) _ = early.swapRemove(i);
        }
    }

    /// Takes a break of `appeal`, unless an earlier place in the column keeps
    /// more of the rules, where the next walk of the container then breaks.
    fn takeBreak(walk: *Walk, appeal: Appeal) Error!void {
        if (walk.state.best) |best| {
            if (@backingInt(best.appeal) > @backingInt(appeal) and !walk.isEarly(best.node, best.line)) {
                try walk.cutOf().early.append(walk.gpaOf(), .{ .flow = walk.state.flow, .node = best.node, .line = best.line });
                const plans = walk.container().plan.items;
                const plan = &plans[walk.container().rows.items.len - 1];
                plan.shortage = @min(plan.shortage, walk.state.shortage);
                return walk.restart(walk.state.flow);
            }
        }
        if (appeal != .perfect) walk.state.is_violating = true;
        walk.state.best = null;
    }

    fn offer(walk: *Walk, new: Candidate) void {
        if (walk.state.is_whole) return;
        if (new.y < walk.state.bound - tolerance) {
            if (walk.state.kept == null or walk.state.kept.?.column != new.column or @backingInt(walk.state.kept.?.appeal) <= @backingInt(new.appeal)) walk.state.kept = new;
        }
        if (walk.state.best) |best| if (@backingInt(best.appeal) > @backingInt(new.appeal)) return;
        walk.state.best = new;
    }

    /// Puts everything inside element `n` where `shift` moves it, in column
    /// `k`, with no break in it.
    fn putWhole(walk: *Walk, n: u32, shift: f32, k: u32) Error!void {
        var i = n;
        while (i < walk.ends[n]) {
            const rect = walk.rects[i];
            const own = if (walk.isTurned(i)) null else walk.scratch.containerAt(i);
            if (own) |m| {
                const was = walk.state;
                walk.state.is_whole = true;
                walk.state.orphans, walk.state.widows = leastLines(walk, i);
                _ = try walk.columns(m, i, rect.y + shift, k, true);
                walk.state = was;
                i = walk.ends[i];
                continue;
            }
            if (i != n and walk.isOut(i)) {
                walk.putOut(i, k, 0);
                i = walk.ends[i];
                continue;
            }
            walk.put(i, rect.y + shift, rect.y + rect.h + shift, k, k);
            i += 1;
        }
    }

    /// Places element `n`, which no break goes through. Null where it has no
    /// room in column `k` and another column may have it.
    fn whole(walk: *Walk, n: u32, top: f32, k: u32, is_pinned: bool) Error!?End {
        const rect = walk.rects[n];
        walk.noteWhole(rect.h);
        const over = top + rect.h - walk.endOf(k);
        if (over > tolerance) {
            walk.noteShortage(over);
            if (!is_pinned) return null;
            if (try walk.higher(k, rect.h, .last_resort)) |column| return walk.whole(n, walk.startOf(column), column, true);
            walk.stretch(k, top + rect.h);
        }
        try walk.putWhole(n, top - rect.y, k);
        return .{ .bottom = top + rect.h, .column = k };
    }

    /// Places element `n` with its top border edge at `top` in column `k`.
    /// Null where nothing of it has room there. It has where `is_pinned`,
    /// since nothing stands before it in the column.
    fn box(walk: *Walk, n: u32, top: f32, k: u32, is_pinned: bool) Error!?End {
        if (walk.cutOf().floats.items.len != 0 and !walk.state.is_whole and walk.isApart(n)) return walk.boxApart(n, top, k, is_pinned);
        return walk.boxOf(n, top, k, is_pinned);
    }

    /// Whether `n` is in a flow where it goes beside no float that would
    /// overlap it: a table, a picture or a formatting context (CSS 2.2 §9.5).
    fn isApart(walk: *const Walk, n: u32) bool {
        if (n == 0 or walk.kinds[n] == .text or walk.floatOf(n) != .none) return false;
        const parent = walk.parents[n];
        return walk.isContextRoot(n) and ((walk.isBlockContainer(walk.displayOf(parent)) and !walk.isGrid(parent)) or walk.paragraphAround(n) != null);
    }

    /// `box` for one that goes beside no float, in each column that it goes
    /// through.
    noinline fn boxApart(walk: *Walk, n: u32, top: f32, k: u32, is_pinned: bool) Error!?End {
        const cut = walk.cutOf();
        const gpa = walk.gpaOf();
        const over = walk.state.over;
        const count = cut.apart.items.len;
        const apart: Apart = .{ .node = n, .floats = cut.floats.items.len, .over = over };
        // `startUnder` asks whose flow it is in.
        cut.places.items[n].flow = walk.state.flow;
        try cut.apart.append(gpa, apart);
        defer cut.apart.shrinkRetainingCapacity(count);
        var at: End = .{ .bottom = walk.clearOf(apart, k, top), .column = k };
        if (at.bottom > top + tolerance) walk.endRun(top, at.bottom);
        var pinned = is_pinned;
        if (at.bottom > top + tolerance and at.bottom > walk.endOf(k) - tolerance) {
            at.column = try walk.next(k, walk.endOf(k));
            at.bottom = walk.startOf(at.column);
            walk.state.best = null;
            pinned = true;
        }
        const end = try walk.boxOf(n, at.bottom, at.column, pinned) orelse return null;
        // What a walk before this one found.
        var i = cut.lows.items.len;
        while (i != 0) {
            i -= 1;
            if (cut.lows.items[i].node == n) _ = cut.lows.orderedRemove(i);
        }
        const place = cut.places.items[n];
        if (!place.isSet() or place.flow != walk.state.flow) return end;
        for (place.first + 1..place.last + 1) |column| {
            const low = walk.startOf(@intCast(column));
            if (low <= walk.container().columns.items[column].start + walk.state.overAt(@intCast(column)) + tolerance) continue;
            try cut.lows.append(gpa, .{ .node = n, .column = @intCast(column), .top = low, .over = over });
        }
        return end;
    }

    fn boxOf(walk: *Walk, n: u32, top: f32, k: u32, is_pinned: bool) Error!?End {
        const mark = walk.cutOf().pieces.items.len;
        const declared = walk.declaredOf(n);
        const was = walk.state;
        const avoids = declared.break_inside == .avoid and !walk.isOut(n);
        if (avoids and !walk.state.is_whole) {
            const height = walk.rects[n].h;
            walk.noteWhole(height);
            const over = top + height - walk.endOf(k);
            if (over > tolerance) {
                walk.noteShortage(over);
                if (!is_pinned) return null;
                if (try walk.higher(k, height, .violates_avoid)) |column| return walk.box(n, walk.startOf(column), column, true);
                walk.state.is_violating = true;
            }
            walk.state.is_avoiding = true;
        }
        if (declared.orphans) |count| walk.state.orphans = @intCast(@max(count, 1));
        if (declared.widows) |count| walk.state.widows = @intCast(@max(count, 1));
        const shown = if (walk.isClip(n)) shownIn(walk.container()) else 0;
        walk.state.at = n;
        const end = try walk.inside(n, declared, top, k, is_pinned);
        walk.state.at = was.at;
        if (shown != 0) if (end) |found| hideFrom(walk.container(), @max(shown, found.column + 1));
        walk.state.is_avoiding = was.is_avoiding;
        walk.state.orphans = was.orphans;
        walk.state.widows = was.widows;
        if (end == null) walk.cutOf().pieces.shrinkRetainingCapacity(mark);
        return end;
    }

    /// Whether box `n` hides what goes past it, `overflow: clip` for one that
    /// a break goes through.
    fn isClip(walk: *const Walk, n: u32) bool {
        return !walk.state.is_whole and walk.state.flow != none and walk.tape.clips.items.len != 0 and clipsDown(walk.tape, n);
    }

    fn inside(walk: *Walk, n: u32, declared: *const style.columns.Columns, top: f32, k: u32, is_pinned: bool) Error!?End {
        if (walk.isTurned(n)) return walk.whole(n, top, k, is_pinned);
        if (walk.scratch.containerAt(n)) |m| return walk.columns(m, n, top, k, is_pinned);
        switch (walk.kinds[n]) {
            // A text here is outside a paragraph, and moves whole.
            .slot, .icon, .text => return walk.whole(n, top, k, is_pinned),
            .box => {},
        }
        if (walk.isMonolithic(n)) return walk.whole(n, top, k, is_pinned);
        if (walk.paragraphOf(n)) |p| return walk.block(n, declared, .{ .paragraph = p }, top, k, is_pinned);
        const display = walk.displayOf(n);
        if ((walk.ends[n] == n + 1 and walk.gapsOf(n) == null) or (walk.isBlockContainer(display) and !walk.isGrid(n))) return walk.block(n, declared, .children, top, k, is_pinned);
        if (display.isTable()) return walk.table(n, declared, top, k, is_pinned);
        return walk.block(n, declared, .bands, top, k, is_pinned);
    }

    fn isBlockContainer(_: *const Walk, display: style.Display) bool {
        return display.isBlock() or display == .table_cell or display == .table_caption;
    }

    /// Whether css-break-3 §3 has no break go through element `n`: a scroll
    /// container, a box sized without its content, a picture, and as browsers
    /// have it a box with a writing mode of its own.
    fn isMonolithic(walk: *const Walk, n: u32) bool {
        if (walk.layouts[n].scroll != .none or walk.isTurned(n)) return true;
        const record = walk.recordOf(n) orelse return walk.hasPicture(n);
        if (record.contain.size == .size or record.context == .scroll_container) return true;
        return walk.isAtomic(n, record) or walk.hasPicture(n);
    }

    /// Whether `n` is an atomic inline in a line of text. Anywhere else a box
    /// with such a display is a block (CSS 2.2 §9.7, css-display-3 §2.7).
    fn isAtomic(walk: *const Walk, n: u32, record: *const Tape.RareLayout) bool {
        return record.display.isAtomicInline() and record.float == .none and !walk.isOut(n) and walk.paragraphAround(n) != null;
    }

    fn isGrid(walk: *const Walk, n: u32) bool {
        const found = std.sort.binarySearch(Tape.Grid, walk.tape.grids.items, n, orderGrid) orelse return false;
        const grid = &walk.tape.grids.items[found];
        return grid.template != null or grid.subgrid.isAny();
    }

    /// The first area of a box out of flow in the grid container `n`, or none.
    fn outsOf(walk: *const Walk, n: u32) u32 {
        const found = std.sort.binarySearch(Tape.Grid, walk.tape.grids.items, n, orderGrid) orelse return grid_area.Area.none;
        return walk.tape.grids.items[found].outs;
    }

    /// Whether `n` stacks its boxes down lanes, where it has no rows.
    fn stacksDown(walk: *const Walk, n: u32) bool {
        const found = std.sort.binarySearch(Tape.Grid, walk.tape.grids.items, n, orderGrid) orelse return false;
        const grid = &walk.tape.grids.items[found];
        const template = grid.template orelse return false;
        return template.stackingAxis(grid.subgrid) == .vertical;
    }

    /// Whether item `n` is a subgrid of the rows around it, which its boxes
    /// have sized already (css-grid-2 §9).
    fn takesRows(walk: *const Walk, n: u32) bool {
        const found = std.sort.binarySearch(Tape.Grid, walk.tape.grids.items, n, orderGrid) orelse return false;
        const grid = &walk.tape.grids.items[found];
        if (grid.template == null or !grid.subgrid.rows or n == 0 or !walk.isGrid(walk.parents[n])) return false;
        if (walk.stacksDown(n) or walk.stacksDown(walk.parents[n])) return false;
        return if (walk.recordOf(n)) |record| !record.contain.isIndependent() else true;
    }

    fn hasPicture(walk: *const Walk, n: u32) bool {
        const d = walk.tape.decorOf(n) orelse return false;
        const decor = &walk.tape.decors.items[d];
        return decor.image != null or decor.path != Tape.Decor.none;
    }

    /// What a block container holds.
    const Content = union(enum) {
        /// Blocks, one under the other.
        children,
        /// Rows of boxes beside each other.
        bands,
        paragraph: u32,
    };

    fn block(walk: *Walk, n: u32, declared: *const style.columns.Columns, content: Content, top: f32, k: u32, is_pinned: bool) Error!?End {
        const rect = walk.rects[n];
        const lift = walk.liftOf(n, content, top, k);
        const padding = walk.paddingOf(n, content, lift);
        // As browsers have it, a column may end in the top padding of a grid that
        // has no border.
        const is_grid = content == .bands and walk.isGrid(n);
        const is_past = walk.cutsEdge(if (is_grid and walk.tape.nodes.items(.paint)[n].border_widths.top == 0) 0 else padding.top, top, k);
        if (is_past and !is_pinned) return null;
        const is_clone = declared.box_decoration_break == .clone and !walk.state.is_whole;
        const outer = .{ walk.state.over, walk.state.under, walk.state.until, walk.state.bound };
        const kept = walk.state.kept;
        var height = rect.h - padding.top - padding.bottom;
        if (is_clone) {
            walk.state.over += padding.top;
            walk.state.under += padding.bottom;
            if (walk.hasOwnHeight(n)) height = walk.cloneHeight(n, top + padding.top, k, height);
        }
        const is_root = walk.isContextRoot(n);
        const base = walk.cutOf().floats.items.len;
        const row_before = walk.rowUnderSpan();
        var inner: End = .{ .bottom = top + padding.top, .column = k };
        if (is_grid and !is_clone) inner = try walk.slide(inner) else if (is_past and !is_grid) {
            walk.stretch(k, inner.bottom);
            if (walk.ends[n] != n + 1) {
                inner.column = try walk.next(k, inner.bottom);
                inner.bottom = walk.startOf(inner.column);
                walk.state.best = null;
            }
        }
        const shift = inner.bottom - rect.y - padding.top;
        // What goes past a box whose own height has room does not move it.
        const is_held = !is_pinned and !walk.state.is_whole and walk.hasOwnHeight(n) and top + rect.h <= walk.endOf(k) + tolerance;
        // `State.over` holds the edge that each fragment draws.
        if (is_clone) walk.state.run += padding.top;
        if (walk.hasOwnHeight(n)) {
            walk.state.bound = @min(walk.state.bound, top + rect.h);
            walk.state.kept = walk.state.best;
        }
        if (content == .paragraph) walk.endRunOverLines(n, content, inner.bottom);
        const cursor = try walk.flowOf(n, content, shift, lift, inner.column, is_pinned or is_held);
        const reach = if (is_root) walk.lowestFrom(base) else null;
        if (is_root) walk.cutOf().floats.shrinkRetainingCapacity(base);
        const found = cursor orelse {
            walk.state.over, walk.state.under, walk.state.until, walk.state.bound = outer;
            return null;
        };
        var end: End = .{ .bottom = inner.bottom + height, .column = inner.column };
        const content_end = walk.contentEnd(n, found, shift, reach);
        if (walk.hasOwnHeight(n)) {
            walk.state.lowest = @max(walk.state.lowest, content_end.bottom, if (found.has_content) found.natural + found.shift else -inf);
        } else {
            end = content_end;
            const natural = rect.y + rect.h - padding.bottom;
            if (walk.isStretched(n) and found.natural > natural + tolerance) {
                // The line around it, and not its content, gave it a height.
                end.bottom = @min(end.bottom, natural + shift);
            }
            end.bottom = @min(end.bottom, inner.bottom + walk.mostHeight(n));
            end.bottom = @max(end.bottom, inner.bottom + walk.leastHeight(n));
            if (found.has_content and found.natural + found.shift > end.bottom + tolerance) {
                walk.state.lowest = @max(walk.state.lowest, found.natural + found.shift);
                end = walk.settled(.{ .bottom = end.bottom, .column = @max(end.column, found.column) }, inner.column);
            }
        }
        if (end.column > inner.column and end.bottom + tolerance < content_end.bottom) end = walk.settled(end, inner.column);
        // The end of a column cuts the margin of the last child off
        // (css-break-3 §5.2).
        const margin = if (content != .bands and found.has_content and !walk.hasOwnHeight(n)) @max(walk.bottomMargin(n), 0) else 0;
        const is_margin = margin > tolerance and @abs(found.natural + found.shift + margin - end.bottom) <= tolerance;
        const stop = if (walk.hasOwnHeight(n) and walk.rowUnderSpan() != row_before) end.bottom + padding.bottom else inf;
        end = walk.pastSpan(if (is_margin) try walk.slideWithMargin(end.bottom - margin, end.bottom, end.column) else try walk.slide(end), row_before);
        const is_apart = found.natural + found.shift + margin + tolerance < end.bottom;
        if (is_apart) walk.endRun(found.natural + found.shift + margin, end.bottom);
        walk.state.over, walk.state.under, walk.state.until, walk.state.bound = outer;
        if (is_clone) walk.state.run -= padding.top;
        if (found.has_content and walk.state.best != null and !walk.state.is_whole and padding.bottom > tolerance) {
            // No break goes between the content and an edge that touches it
            // (css-break-3 §4.1).
            const over = end.bottom + padding.bottom - walk.endOf(end.column);
            if (over > tolerance and !is_apart and padding.bottom <= walk.container().columns.items[end.column].height) {
                walk.noteShortage(over);
                try walk.takeBreak(.last_resort);
            }
        }
        end.bottom += padding.bottom;
        // Each column kept the room for the edge of a clone.
        if (!is_clone) end = try walk.slide(end);
        if (walk.hasOwnHeight(n)) {
            const best = walk.state.best;
            if (best == null or best.?.y >= end.bottom - tolerance) {
                walk.state.best = if (walk.state.kept) |last| if (last.column == end.column) last else null else null;
            }
            walk.state.kept = if (walk.state.best) |last| if (last.y < walk.state.bound - tolerance) last else kept else kept;
        }
        walk.put(n, top, end.bottom, k, end.column);
        if (stop < end.bottom) walk.cutOf().places.items[n].stop = stop;
        return end;
    }

    /// How far the content of `n` goes up where a break goes through it. The
    /// parts of cells have no common baseline to line up on, and the content
    /// of a block starts at the top of its first fragment whatever its
    /// `align-content`, since css-align-3 says nothing of a box in fragments.
    fn liftOf(walk: *const Walk, n: u32, content: Content, top: f32, k: u32) f32 {
        const record = walk.recordOf(n) orelse return 0;
        if (top + walk.rects[n].h <= walk.endOf(k) + tolerance) return 0;
        if (record.display == .table_cell) {
            if (record.vertical_align != .baseline) return 0;
            return switch (content) {
                .paragraph => |p| walk.paragraphs.?.kept.items[p].fall,
                .children, .bands => walk.fallOf(n),
            };
        }
        return if (record.align_content == .stretch) 0 else walk.alignedBy(record, content);
    }

    /// How far cell `n` puts its content below the top of its content box.
    fn fallOf(walk: *const Walk, n: u32) f32 {
        if (walk.displayOf(n) != .table_cell) return 0;
        const first = walk.edgeChild(n, .first) orelse return 0;
        return @max(walk.rects[first].y - walk.topMargin(first) - walk.contentTop(n), 0);
    }

    /// Notes the place to break over the lines of `n`, whose content box
    /// starts at `top`, where its alignment moved them down.
    fn endRunOverLines(walk: *Walk, n: u32, content: Content, top: f32) void {
        const fall = walk.fallOf(n);
        if (fall > tolerance) return walk.endRun(top, top + fall);
        const record = walk.recordOf(n) orelse return;
        if (record.align_content == .stretch) return;
        const offset = walk.alignedBy(record, content);
        if (offset > tolerance) walk.endRun(top - offset, top);
    }

    /// How far down the `align-content` of the block container of `record`
    /// moved its content before the cut.
    fn alignedBy(walk: *const Walk, record: *const Tape.RareLayout, content: Content) f32 {
        const n = record.node;
        if (!record.display.isBlock()) return 0;
        switch (content) {
            .children => {
                var c = n + 1;
                const first = walk.nextInFlow(&c, walk.ends[n]) orelse return 0;
                const margin = if (walk.floatOf(first) == .none) walk.topMargin(first) else walk.marginOf(first, .top);
                return walk.rects[first].y - margin - walk.contentTop(n);
            },
            // The padding that moved the lines down.
            .paragraph => |p| {
                const padding = walk.layouts[n].padding;
                const height = walk.paragraphs.?.kept.items[p].lines.size.h / walk.scale;
                return css_alignment.ofBlocks(record.align_content).offset(walk.rects[n].h - padding.top - padding.bottom - height);
            },
            .bands => return 0,
        }
    }

    /// The padding of `n` without what moved the lines of a paragraph down by
    /// `lift` before the cut.
    fn paddingOf(walk: *const Walk, n: u32, content: Content, lift: f32) geometry.Edges {
        var padding = walk.layouts[n].padding;
        if (content == .paragraph) {
            padding.top -= lift;
            // Layout adds to the top of a cell alone.
            if (walk.displayOf(n) != .table_cell) padding.bottom += lift;
        }
        return padding;
    }

    /// The height of the content of `n`, a box with a height of its own that
    /// draws its edges on every fragment, `height` on one alone. It starts at
    /// `y` in column `k`. Finds the column where it ends.
    fn cloneHeight(walk: *Walk, n: u32, y: f32, k: u32, height: f32) f32 {
        const container_of = walk.container();
        const all = container_of.columns.items;
        const edges = walk.layouts[n].padding.top + walk.layouts[n].padding.bottom;
        const is_border_box = if (walk.recordOf(n)) |record| record.box_sizing == .border_box else true;
        var content = height;
        var rest = height;
        var at = y;
        var column = k;
        while (column < max_columns) : (column += 1) {
            const own = if (column < all.len) all[column].room else container_of.rows.items[container_of.rows.items.len - 1].height;
            const room = @max(if (column == k) all[k].start + own - walk.state.under - at else own - walk.state.over - walk.state.under, least_height);
            if (rest <= room + tolerance) break;
            rest -= room;
            if (is_border_box) {
                // The edges of the next fragment are part of the height.
                rest = @max(rest - edges, 0);
                content = @max(content - edges, 0);
            }
            at = 0;
        }
        walk.state.until = @min(walk.state.until, column);
        return content;
    }

    /// Whether the end of column `k` is in the top edge of a box, `height` of
    /// border and padding from `top` on. No break goes through it, so it goes
    /// past the end of a column that it starts (css-break-3 §4.1).
    fn cutsEdge(walk: *Walk, height: f32, top: f32, k: u32) bool {
        if (walk.state.is_whole or height == 0) return false;
        const over = top + height - walk.endOf(k);
        if (over <= tolerance) return false;
        walk.noteShortage(over);
        return true;
    }

    /// The last row under an element that spans the columns, or null.
    fn rowUnderSpan(walk: *const Walk) ?usize {
        if (walk.state.is_whole) return null;
        const rows = walk.container().rows.items;
        var i = rows.len;
        while (i > 0) {
            i -= 1;
            if (rows[i].is_under_span) return i;
        }
        return null;
    }

    /// `end`, or the start of the last row under an element that spans the
    /// columns where that is later and was not `known`: what follows such an
    /// element stands under it, however low the box around it is.
    fn pastSpan(walk: *const Walk, end: End, known: ?usize) End {
        const row = walk.rowUnderSpan();
        if (row == known) return end;
        const first = walk.container().rows.items[row.?].first;
        if (end.column >= first) return end;
        return .{ .bottom = walk.startOf(first), .column = first };
    }

    /// The bottom of the content box of `n`, whose height is `auto`, after
    /// the walk of its content left the flow at `cursor` and moved it by
    /// `shift` before. It holds the floats that end at `reach`.
    fn contentEnd(walk: *const Walk, n: u32, cursor: Cursor, shift: f32, reach: ?Float) End {
        const rect = walk.rects[n];
        const natural = rect.y + rect.h - walk.layouts[n].padding.bottom;
        const top = rect.y + walk.layouts[n].padding.top;
        var bottom = natural + cursor.shift;
        // Where a minimum or the line around made the box taller than its
        // content, what its content grew takes that room first.
        const slack = natural - if (reach) |float| @max(cursor.natural, float.natural) else cursor.natural;
        if (walk.isStretched(n) and slack > tolerance) {
            bottom = @max(natural + shift, cursor.natural + cursor.shift);
        } else if (reach) |float| {
            if (float.natural + tolerance >= natural) bottom = @max(cursor.natural, top) + cursor.shift;
            bottom = @max(bottom, float.bottom);
        }
        const from_float = if (reach) |float| float.bottom >= bottom - tolerance else false;
        return .{ .bottom = bottom, .column = if (from_float) @max(cursor.column, reach.?.column) else cursor.column };
    }

    /// The lowest bottom margin edge of the floats from `base` on, before the
    /// cut and after it. Null with none.
    fn lowestFrom(walk: *const Walk, base: usize) ?Float {
        const floats = walk.cutOf().floats.items[base..];
        if (floats.len == 0) return null;
        var lowest = floats[0];
        for (floats[1..]) |float| {
            const natural = @max(lowest.natural, float.natural);
            if (float.bottom > lowest.bottom) lowest = float;
            lowest.natural = natural;
        }
        return lowest;
    }

    /// Whether something but its content may give `n` its height.
    fn isStretched(walk: *const Walk, n: u32) bool {
        const record = walk.recordOf(n);
        if (record) |found| if (found.min_height != .auto and !found.min_height.isZero()) return true;
        if (walk.layouts[n].height == .grow) return true;
        if (n == 0) return false;
        // Its insets may.
        if (walk.isOut(n)) return true;
        const parent = walk.parents[n];
        return !walk.isBlockContainer(walk.displayOf(parent)) or walk.isGrid(parent);
    }

    /// Whether item `n` of a flex container's line, or of a row of a grid or a
    /// table, is as high as what it is in (css-flexbox-1 §9.4, css-grid-2 §6.2).
    fn isStretchedAcross(walk: *const Walk, n: u32) bool {
        // Columns are as high as their own rows make them.
        if (walk.scratch.containerAt(n) != null) return false;
        if (walk.displayOf(n) == .table_cell) return true;
        if (n == 0 or walk.hasOwnHeight(n)) return false;
        const parent = walk.parents[n];
        const is_grid = walk.isGrid(parent);
        if (!is_grid) {
            if (walk.layouts[parent].direction != .row) return false;
            if (walk.hasDefiniteLine(parent)) return false;
        }
        return walk.alignsToStretch(n);
    }

    /// Whether `item` overflows `band`, the row it is in, and does not make it
    /// higher where a break makes the item so.
    fn isHeld(walk: *const Walk, item: *const Item, band: Band) bool {
        return band.is_bounded and item.span == 1 and walk.declaredOf(item.node).box_decoration_break != .clone;
    }

    /// Ends the items of the bands from `from` on that go through band `b` and
    /// ended above column `k`, where a break moves the band.
    fn endOver(walk: *const Walk, from: usize, b: usize, k: u32) void {
        const cut = walk.cutOf();
        for (cut.bands.items[from..b], from..) |*earlier, e| {
            if (e + earlier.span <= b) continue;
            for (cut.items.items[earlier.first..][0..earlier.count]) |*item| {
                const end = item.end orelse continue;
                if (e + item.span > b and end.column < k) item.has_ended = true;
            }
        }
    }

    /// Ends item `n` where the height that layout gave it does, however far a
    /// break moved its content.
    fn holdHeight(walk: *Walk, n: u32) Error!void {
        const place = &walk.cutOf().places.items[n];
        if (walk.state.is_whole or place.flow != walk.state.flow or !place.isSet() or place.first == place.last) return;
        const to = try walk.slide(.{ .bottom = place.top + walk.rects[n].h, .column = place.first });
        if (to.column > place.last or to.bottom >= place.bottom - tolerance) return;
        place.bottom = to.bottom;
        place.last = to.column;
    }

    /// Whether flex container `n` has one line, as high as `n` itself.
    fn hasDefiniteLine(walk: *const Walk, n: u32) bool {
        const wraps = if (walk.recordOf(n)) |record| record.wrap != .nowrap else false;
        return !wraps and walk.hasOwnHeight(n);
    }

    /// The height of the content box of `n` where it is a flex item stretched
    /// to a line with a height of its own, which is definite (css-flexbox-1
    /// §9.8). Null for any other element.
    fn heightInLine(walk: *const Walk, n: u32) ?f32 {
        if (n == 0 or walk.isOut(n) or walk.hasOwnHeight(n)) return null;
        const parent = walk.parents[n];
        if (walk.isBlockContainer(walk.displayOf(parent)) or walk.displayOf(parent).isTableKind() or walk.isGrid(parent)) return null;
        if (walk.layouts[parent].direction != .row or !walk.hasDefiniteLine(parent) or !walk.alignsToStretch(n)) return null;
        const around = walk.layouts[parent].padding;
        const own = walk.layouts[n].padding;
        const line = walk.rects[parent].h - around.top - around.bottom - walk.marginOf(n, .top) - walk.marginOf(n, .bottom);
        return @min(@max(line - own.top - own.bottom, 0), walk.mostHeight(n));
    }

    /// Whether the alignment of flex or grid item `n` stretches it.
    fn alignsToStretch(walk: *const Walk, n: u32) bool {
        const parent = walk.parents[n];
        if (walk.recordOf(n)) |record| {
            if (record.margin.top == .auto or record.margin.bottom == .auto) return false;
            if (record.align_self != .auto) return record.align_self.isStretch();
        }
        if (!walk.isGrid(parent)) return walk.layouts[parent].align_cross.isStretch();
        const found = std.sort.binarySearch(Tape.Grid, walk.tape.grids.items, parent, orderGrid).?;
        const template = walk.tape.grids.items[found].template orelse return true;
        return switch (template.align_items) {
            .stretch => true,
            // Boxes stacked down are as high as their content.
            .auto, .normal => template.stackingAxis(.{}) != .vertical,
            else => false,
        };
    }

    /// Has box `n`, which is placed, go on to the end of what it is in.
    fn stretchTo(walk: *Walk, n: u32, end: End) void {
        const place = &walk.cutOf().places.items[n];
        if (place.flow != walk.state.flow or !place.isSet()) return;
        const padding = walk.layouts[n].padding;
        const bottom = @min(end.bottom - walk.marginOf(n, .bottom), place.top + walk.mostHeight(n) + padding.top + padding.bottom);
        if (bottom <= place.bottom + tolerance) return;
        const to = walk.settled(.{ .bottom = bottom, .column = end.column }, place.last);
        place.bottom = to.bottom;
        place.last = to.column;
    }

    /// The most height of the content box that `n` declares in pixels.
    fn mostHeight(walk: *const Walk, n: u32) f32 {
        const record = walk.recordOf(n) orelse return inf;
        const padding = walk.layouts[n].padding;
        const extra = if (record.box_sizing == .content_box) 0 else padding.top + padding.bottom;
        return switch (record.max_height) {
            .fixed => |most| @max(most - extra, 0),
            else => inf,
        };
    }

    /// The least height of the content box that `n` declares in pixels.
    fn leastHeight(walk: *const Walk, n: u32) f32 {
        const record = walk.recordOf(n) orelse return 0;
        const padding = walk.layouts[n].padding;
        const extra = if (record.box_sizing == .content_box) 0 else padding.top + padding.bottom;
        return switch (record.min_height) {
            .fixed => |least| @max(least - extra, 0),
            else => 0,
        };
    }

    /// `end` in the column that holds its bottom, from `first` on, where what
    /// goes past the bottom ended in a later one.
    fn settled(walk: *const Walk, end: End, first: u32) End {
        if (walk.state.is_whole) return end;
        const all = walk.container().columns.items;
        var k = end.column;
        while (k > first and all[k].row == all[k - 1].row and end.bottom <= all[k].start + tolerance) k -= 1;
        return .{ .bottom = end.bottom, .column = k };
    }

    /// Moves `end` on through the columns that a box which ends there goes
    /// through, since its edges can be cut anywhere.
    fn slide(walk: *Walk, end: End) Error!End {
        var at = end;
        while (true) {
            const limit = walk.cutOffOf(at.column);
            const left = at.bottom - limit;
            if (left <= tolerance) return at;
            const c = walk.container();
            if (at.column + 1 == c.columns.items.len) walk.noteShortage(left / @as(f32, @floatFromInt(c.count)));
            const k = try walk.next(at.column, limit);
            walk.state.best = null;
            at = .{ .bottom = walk.startOf(k) + left, .column = k };
        }
    }

    /// Whether `n` holds the floats inside it (CSS 2.2 §9.4.1).
    fn isContextRoot(walk: *const Walk, n: u32) bool {
        if (n == 0) return true;
        const record = walk.recordOf(n) orelse return true;
        if (!record.display.isPlainBlock() or record.float != .none or walk.isOut(n)) return true;
        if (walk.layouts[n].scroll != .none) return true;
        const parent = walk.parents[n];
        return !walk.isBlockContainer(walk.displayOf(parent)) and walk.displayOf(parent) != .contents and walk.paragraphAround(n) == null;
    }

    /// Places what `n` holds, from its content box's top, moved by `down`
    /// in column `k`, and up by `lift`, the space over it before the cut.
    fn flowOf(walk: *Walk, n: u32, content: Content, down: f32, lift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        const shift = down - lift;
        return switch (content) {
            .children => walk.children(n, walk.contentTop(n) + lift, shift, k, is_pinned),
            .bands => walk.parallel(n, shift, k, is_pinned),
            .paragraph => |p| walk.paragraph(n, p, shift, k, is_pinned),
        };
    }

    /// What the values of `break-before` and `break-after` at one place come
    /// to (css-break-3 §4.3).
    const Joint = struct {
        is_forced: bool = false,
        avoids: bool = false,

        fn with(joint: Joint, value: style.columns.Break) Joint {
            return .{ .is_forced = joint.is_forced or value.isForced(), .avoids = joint.avoids or value == .avoid };
        }
    };

    /// What `n` and the boxes that start where it does ask of the break
    /// before it (css-break-3 §3.1).
    fn before(walk: *const Walk, n: u32, joint: Joint) Joint {
        return walk.edge(n, .first, joint.with(walk.declaredOf(n).break_before));
    }

    fn after(walk: *const Walk, n: u32, joint: Joint) Joint {
        return walk.edge(n, .last, joint.with(walk.declaredOf(n).break_after));
    }

    const Edge = enum { first, last };

    /// `joint` with what the children of `n` at that edge of it ask.
    fn edge(walk: *const Walk, n: u32, comptime which: Edge, joint: Joint) Joint {
        if (walk.kinds[n] != .box or walk.isMonolithic(n)) return joint;
        // Layout containment keeps the breaks inside from the box
        // (css-contain-2 §3.2).
        if (walk.recordOf(n)) |record| if (record.contain.layout) return joint;
        const step = if (which == .first) before else after;
        if (walk.paragraphOf(n)) |p| return step(walk, walk.edgeBlock(n, p, which) orelse return joint, joint);
        if (walk.scratch.containerAt(n)) |m| {
            // Only what spans its columns is in the flow around it.
            const child = walk.edgeChild(n, which) orelse return joint;
            return if (walk.spans(child, m)) step(walk, child, joint) else joint;
        }
        const display = walk.displayOf(n);
        if (walk.isBlockContainer(display) and !walk.isGrid(n)) {
            return step(walk, walk.edgeChild(n, which) orelse return joint, joint);
        }
        const limit = walk.edgeOfItems(n, which);
        const is_flex = !display.isTableKind() and !walk.isGrid(n);
        const is_beside = is_flex and walk.layouts[n].direction == .row and (if (walk.recordOf(n)) |record| record.wrap == .nowrap else true);
        var result = joint;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| {
            if (!is_beside and @abs(walk.itemEdge(child, which) - limit) > tolerance) continue;
            result = step(walk, child, result);
        }
        return result;
    }

    /// Whether element `n` spans the columns of container `m`.
    fn spans(walk: *const Walk, n: u32, m: u32) bool {
        const record = walk.recordOf(n) orelse return false;
        return walk.scratch.spannedBy(record) == m;
    }

    /// The highest top margin edge of the children of `n`, or their lowest
    /// bottom margin edge.
    fn edgeOfItems(walk: *const Walk, n: u32, comptime which: Edge) f32 {
        var found: f32 = if (which == .first) inf else -inf;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| {
            const own = walk.itemEdge(child, which);
            found = if (which == .first) @min(found, own) else @max(found, own);
        }
        return found;
    }

    fn itemEdge(walk: *const Walk, c: u32, comptime which: Edge) f32 {
        const rect = walk.rects[c];
        return if (which == .first) rect.y - walk.marginOf(c, .top) else rect.y + rect.h + walk.marginOf(c, .bottom);
    }

    /// The next child in flow from `at` on, which moves past it, among those
    /// of a box that ends at `end`.
    fn nextInFlow(walk: *const Walk, at: *u32, end: u32) ?u32 {
        while (at.* < end) {
            const c = at.*;
            const display = walk.displayOf(c);
            if (display == .contents) {
                at.* = c + 1;
                continue;
            }
            at.* = walk.ends[c];
            if (display == .none or walk.isOut(c)) continue;
            return c;
        }
        return null;
    }

    /// The first or the last child in flow of `n`.
    fn edgeChild(walk: *const Walk, n: u32, comptime which: Edge) ?u32 {
        var found: ?u32 = null;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| {
            if (walk.floatOf(child) != .none) continue;
            if (which == .first) return child;
            found = child;
        }
        return found;
    }

    /// The first or the last box in flow of `n`, unless lines are outside it.
    fn edgeBox(walk: *const Walk, n: u32, comptime which: Edge) ?u32 {
        return if (walk.paragraphOf(n)) |p| walk.edgeBlock(n, p, which) else walk.edgeChild(n, which);
    }

    /// The top margin of `n` with those of the children that collapse with
    /// it (CSS 2.2 §8.3.1).
    fn topMargin(walk: *const Walk, n: u32) f32 {
        var most: f32 = 0;
        var least: f32 = 0;
        var at = n;
        while (true) {
            const margin = walk.marginOf(at, .top);
            most = @max(most, margin);
            least = @min(least, margin);
            if (walk.kinds[at] != .box or !walk.displayOf(at).isPlainBlock() or walk.layouts[at].padding.top != 0 or walk.isMonolithic(at)) break;
            at = walk.edgeBox(at, .first) orelse break;
            if (walk.recordOf(at)) |record| if (walk.scratch.spannedBy(record) != null) break;
        }
        return most + least;
    }

    /// How far the top margin of an element that spans the columns moved `c`,
    /// whose first child in flow it is, from `previous`. It collapses with
    /// no margin outside the row of columns.
    fn spanLift(walk: *const Walk, c: u32, previous: ?u32) f32 {
        var most: f32 = 0;
        var least: f32 = 0;
        if (previous) |last| {
            const margin = walk.marginOf(last, .bottom);
            most = @max(margin, 0);
            least = @min(margin, 0);
        }
        var at = c;
        while (true) {
            const spanned = if (walk.recordOf(at)) |record| walk.scratch.spannedBy(record) != null else false;
            const margin = walk.marginOf(at, .top);
            if (spanned) return @max(most, margin) + @min(least, margin) - most - least;
            most = @max(most, margin);
            least = @min(least, margin);
            if (walk.kinds[at] != .box or !walk.displayOf(at).isPlainBlock() or walk.layouts[at].padding.top != 0) return 0;
            at = walk.edgeBox(at, .first) orelse return 0;
        }
    }

    /// How far the margin of a box inside `previous` moved `sibling`, where that
    /// box is in a later column than `column`, in which `previous` ends. It is
    /// in a parallel flow, which `sibling` does not follow (css-break-3 §3).
    fn tailLift(walk: *const Walk, sibling: *const Sibling, previous: ?u32, column: u32) f32 {
        const last = previous orelse return 0;
        const gap = sibling.edges(walk)[0] - walk.rects[last].y - walk.rects[last].h;
        const own = @max(walk.marginOf(last, .bottom), sibling.topMargin(walk));
        if (gap <= own + tolerance) return 0;
        var at = last;
        while (walk.edgeBox(at, .last)) |child| {
            if (walk.cutOf().places.items[child].first > column) return gap - own;
            if (walk.kinds[child] != .box) break;
            at = child;
        }
        return 0;
    }

    /// Whether the first thing in the flow of `c` is an element that spans the
    /// columns, so that none of `c` stands above it.
    fn startsWithSpan(walk: *const Walk, c: u32) bool {
        var at = c;
        while (true) {
            if (walk.recordOf(at)) |record| if (walk.scratch.spannedBy(record) != null) return true;
            if (walk.kinds[at] != .box or !walk.displayOf(at).isPlainBlock() or walk.layouts[at].padding.top != 0) return false;
            at = walk.edgeBox(at, .first) orelse return false;
        }
    }

    /// The bottom margin of the last child of `n` with those of its children
    /// that collapse with it.
    fn bottomMargin(walk: *const Walk, n: u32) f32 {
        var most: f32 = 0;
        var least: f32 = 0;
        var at = n;
        while (walk.edgeBox(at, .last)) |last| {
            if (walk.kinds[last] != .box) break;
            const margin = walk.marginOf(last, .bottom);
            most = @max(most, margin);
            least = @min(least, margin);
            const layout_of = &walk.layouts[last];
            if (!walk.displayOf(last).isPlainBlock() or layout_of.padding.bottom != 0 or layout_of.height == .fixed or walk.isMonolithic(last)) break;
            at = last;
        }
        return most + least;
    }

    fn marginOf(walk: *const Walk, n: u32, comptime side: enum { top, bottom, left, right }) f32 {
        const record = walk.recordOf(n) orelse return 0;
        return switch (@field(record.margin, @tagName(side))) {
            .fixed => |length| length,
            .percent => |fraction| blk: {
                const parent = walk.paragraphAround(n) orelse walk.parents[n];
                const padding = walk.layouts[parent].padding;
                const width = @max(walk.rects[parent].w - padding.left - padding.right, 0);
                const offset = if (walk.tape.lengthsOf(record)) |lengths| @field(lengths.marginIn(width), @tagName(side)) else 0;
                break :blk fraction * width + offset;
            },
            else => 0,
        };
    }

    /// What stands in the flow of a block container: a box, or the lines
    /// between two boxes, which are as if in a block of their own (CSS 2.2
    /// §9.2.1.1).
    const Sibling = union(enum) {
        box: u32,
        lines: struct { node: u32, all: Lines },

        /// Its top and its bottom border edge before the cut.
        fn edges(sibling: *const Sibling, walk: *const Walk) [2]f32 {
            return switch (sibling.*) {
                .box => |c| .{ walk.rects[c].y, walk.rects[c].y + walk.rects[c].h },
                .lines => |lines_of| .{ lines_of.all.start, lines_of.all.of(lines_of.all.count - 1, walk.scale)[1] },
            };
        }

        fn topMargin(sibling: *const Sibling, walk: *const Walk) f32 {
            return switch (sibling.*) {
                .box => |c| walk.topMargin(c),
                .lines => 0,
            };
        }

        fn before(sibling: *const Sibling, walk: *const Walk, joint: Joint) Joint {
            return switch (sibling.*) {
                .box => |c| walk.before(c, joint),
                .lines => joint,
            };
        }

        /// The place to break before it, as `isEarly` asks for one.
        fn breakAt(sibling: *const Sibling) struct { u32, u32 } {
            return switch (sibling.*) {
                .box => |c| .{ c, 0 },
                .lines => |lines_of| .{ lines_of.node, lines_of.all.base },
            };
        }

        /// `Walk.box` for either.
        fn place(sibling: *const Sibling, walk: *Walk, top: f32, k: u32, is_pinned: bool) Error!?End {
            switch (sibling.*) {
                .box => |c| return walk.box(c, top, k, is_pinned),
                .lines => |lines_of| {
                    const cursor = try walk.lines(lines_of.node, lines_of.all, top - lines_of.all.start, k, is_pinned) orelse return null;
                    return .{ .bottom = cursor.natural + cursor.shift, .column = cursor.column };
                },
            }
        }
    };

    /// Where the flow of a block container stands, and what came last in it.
    const Siblings = struct {
        cursor: Cursor,
        previous: union(enum) { none, box: u32, lines } = .none,
        is_under_span: bool = false,
        /// Whether a break before the next one keeps to the orphans and widows.
        keeps: bool = true,

        fn lastBox(siblings: *const Siblings) ?u32 {
            return if (siblings.previous == .box) siblings.previous.box else null;
        }

        /// What the last one asks of the break after it.
        fn after(siblings: *const Siblings, walk: *const Walk) Joint {
            return if (siblings.lastBox()) |last| walk.after(last, .{}) else .{};
        }
    };

    /// Places the children of block container `n`, which start at `natural`
    /// before the cut, moved by `shift`, from column `k` on. Null where the
    /// first of them has no room.
    fn children(walk: *Walk, n: u32, natural: f32, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        var siblings: Siblings = .{ .cursor = .{ .shift = shift, .column = k, .natural = natural } };
        const cursor = &siblings.cursor;
        var c = n + 1;
        while (c < walk.ends[n]) {
            const display = walk.displayOf(c);
            const record = walk.recordOf(c);
            if (display == .contents) {
                walk.cutOf().places.items[c] = .{};
                c += 1;
                continue;
            }
            defer c = walk.ends[c];
            if (display == .none) {
                @memset(walk.cutOf().places.items[c..walk.ends[c]], .{});
                continue;
            }
            if (walk.isOut(c)) {
                // What spans the columns above it is in the flow around.
                const by = if (siblings.is_under_span) walk.startOf(cursor.column) - walk.state.edge - walk.state.margin else 0;
                walk.putOut(c, cursor.column, by);
                continue;
            }
            if (walk.floatOf(c) != .none) {
                try walk.floating(c, cursor.*, is_pinned and !cursor.has_content);
                continue;
            }
            if (record != null and !walk.state.is_whole) {
                if (walk.scratch.spannedBy(record.?)) |spanned| if (spanned == walk.state.flow) {
                    const rect = walk.rects[c];
                    const y = cursor.natural + cursor.shift;
                    const joint = walk.before(c, siblings.after(walk));
                    const started = try walk.span(c, y, cursor.column, joint.is_forced, siblings.is_under_span);
                    cursor.* = .{ .shift = started.bottom - (rect.y + rect.h), .column = started.column, .natural = rect.y + rect.h, .has_content = true };
                    siblings.previous = .{ .box = c };
                    siblings.is_under_span = true;
                    continue;
                };
            }
            if (!try walk.follow(&siblings, &.{ .box = c }, is_pinned)) return null;
        }
        return cursor.*;
    }

    /// Places `sibling` after `siblings`, which it joins. False where it is the
    /// first of them and has no room.
    inline fn follow(walk: *Walk, siblings: *Siblings, sibling: *const Sibling, is_pinned: bool) Error!bool {
        const cursor = &siblings.cursor;
        const natural, const bottom = sibling.edges(walk);
        var top = natural + cursor.shift;
        if (!walk.state.is_whole) {
            if (sibling.* == .box) top -= walk.spanLift(sibling.box, siblings.lastBox());
            top -= walk.tailLift(sibling, siblings.lastBox(), cursor.column);
        }
        var column = cursor.column;
        var is_fresh = false;
        if (walk.state.is_after_span and cursor.has_content and cursor.natural + cursor.shift <= walk.startOf(column) + tolerance) {
            // The columns beside it hold no more.
            is_fresh = true;
            // The margins of what spans the columns do not reach here.
            top = walk.startOf(column) + sibling.topMargin(walk);
            siblings.previous = .none;
        } else if (sibling.* == .box) {
            const under = walk.underFloats(sibling.box, cursor.*, .{ .bottom = top, .column = column });
            top = under.bottom;
            column = under.column;
        }
        // Between the top of a box and that of its first child is a place
        // to break only where a float keeps them apart (css-break-3 §4.1).
        const lead = if (sibling.* == .box) walk.captionsAbove(sibling.box) else 0;
        const is_first = siblings.previous == .none;
        // A margin alone may go past the end of the column (§5.2).
        const is_apart = is_first and !cursor.has_content and (top > cursor.natural + cursor.shift + sibling.topMargin(walk) + tolerance or
            (!walk.state.is_whole and sibling.topMargin(walk) > tolerance and top > walk.endOf(column) - tolerance));
        var pinned = is_fresh or (is_pinned and !cursor.has_content and !is_apart);
        if (!is_first or is_apart) {
            const joint = if (is_first) Joint{} else sibling.before(walk, siblings.after(walk));
            if (joint.is_forced and !walk.state.is_whole) {
                column = try walk.force(column, cursor.natural + cursor.shift);
                walk.state.best = null;
                top = walk.startOf(column) + sibling.topMargin(walk) + lead;
                pinned = true;
            } else if (!walk.state.is_whole) {
                const appeal: Appeal = if (joint.avoids) .violates_avoid else walk.appealOfLines(siblings.keeps);
                const end = walk.endOf(column);
                const node, const line = sibling.breakAt();
                const is_early = walk.isEarly(node, line);
                if (is_early or top - lead > end + tolerance or (top - lead > end - tolerance and bottom - natural + lead > tolerance and !(sibling.* == .box and walk.startsWithSpan(sibling.box)))) {
                    if (!is_early) {
                        walk.noteShortage(top - lead - end + walk.leastOfSibling(sibling));
                        try walk.takeBreak(appeal);
                    }
                    column = try walk.next(column, top);
                    walk.state.best = null;
                    top = walk.startOf(column) + lead;
                    pinned = true;
                } else if (top - lead <= walk.startOf(column) + tolerance) {
                    // A break here would leave the column empty.
                    pinned = true;
                } else {
                    walk.offer(.{ .node = node, .line = line, .appeal = appeal, .y = top - lead, .column = column });
                    if (appeal == .perfect) walk.endRun(cursor.natural + cursor.shift, top - lead);
                }
            }
        }
        const end = try sibling.place(walk, top, column, pinned) orelse moved: {
            if (is_first and !is_apart) {
                if (!cursor.has_content) return false;
            } else {
                const joint = if (is_first) Joint{} else sibling.before(walk, siblings.after(walk));
                try walk.takeBreak(if (joint.avoids) .violates_avoid else walk.appealOfLines(siblings.keeps));
            }
            column = try walk.next(column, top);
            walk.state.best = null;
            break :moved (try sibling.place(walk, walk.startOf(column) + lead, column, true)).?;
        };
        cursor.* = .{ .shift = end.bottom - bottom, .column = end.column, .natural = bottom, .has_content = true };
        if (end.bottom > walk.startOf(end.column) + tolerance) walk.state.is_after_span = false;
        siblings.previous = switch (sibling.*) {
            .box => |c| .{ .box = c },
            .lines => .lines,
        };
        siblings.is_under_span = false;
        return true;
    }

    /// The least of `sibling` that a column has to hold for it to start there.
    fn leastOfSibling(walk: *const Walk, sibling: *const Sibling) f32 {
        return switch (sibling.*) {
            .box => |c| walk.leastOf(c),
            .lines => |lines_of| lines_of.all.of(0, walk.scale)[1] - lines_of.all.start,
        };
    }

    /// Places `c` at the top of the column after `k`.
    fn afterBreak(walk: *Walk, c: u32, k: u32, y: f32) Error!End {
        const column = try walk.next(k, y);
        walk.state.best = null;
        return (try walk.box(c, walk.startOf(column) + walk.captionsAbove(c), column, true)).?;
    }

    /// How far above the box of `c`, a table, its captions start.
    fn captionsAbove(walk: *const Walk, c: u32) f32 {
        if (walk.kinds[c] != .box or !walk.displayOf(c).isTable()) return 0;
        var top = walk.rects[c].y;
        var at = c + 1;
        while (walk.nextInFlow(&at, walk.ends[c])) |child| {
            if (walk.displayOf(child) == .table_caption) top = @min(top, walk.rects[child].y - walk.marginOf(child, .top));
        }
        return walk.rects[c].y - top;
    }

    /// Where child `c` of a block container goes, which stands at `at` with
    /// nothing beside it and which the flow reaches at `cursor`: under the
    /// lowest float that it clears, or under one that it had no room beside
    /// (CSS 2.2 §9.5).
    fn underFloats(walk: *const Walk, c: u32, cursor: Cursor, at: End) End {
        const floats = walk.cutOf().floats.items;
        if (floats.len == 0) return at;
        const y = walk.rects[c].y;
        const clear = if (walk.recordOf(c)) |record| record.clear else .none;
        if (clear == .none and y <= cursor.natural + walk.topMargin(c) + tolerance) return at;
        var top = at.bottom;
        var lowest: ?Float = null;
        for (floats) |float| {
            if (clear == .none) {
                if (@abs(float.natural - y) > tolerance) continue;
                // One in a later column leaves it the rest of this one.
                if (!walk.state.is_whole and walk.cutOf().places.items[float.node].first > at.column) {
                    return .{ .bottom = cursor.natural + cursor.shift + walk.topMargin(c), .column = at.column };
                }
            } else {
                if (float.natural > y + tolerance) continue;
                if ((clear == .left and float.side != .left) or (clear == .right and float.side != .right)) continue;
                if (float.from > at.column and !walk.state.is_whole) {
                    // It is in what goes past a box that ended before.
                    top = @min(top, cursor.natural + cursor.shift + walk.topMargin(c));
                    continue;
                }
            }
            if (lowest == null or float.bottom > lowest.?.bottom) lowest = float;
        }
        const float = lowest orelse return .{ .bottom = top, .column = at.column };
        if (float.bottom < top - tolerance) return .{ .bottom = top, .column = at.column };
        return .{ .bottom = @max(top, float.bottom), .column = @max(at.column, float.column) };
    }

    /// Where a line goes that a float before the cut left no room above
    /// `natural`, in the column that holds it: under the float, but not above
    /// `y`, where the flow stands. Where `end` says with no such float.
    fn underFloat(walk: *Walk, natural: f32, y: f32, end: End) End {
        var lowest: ?Float = null;
        for (walk.cutOf().floats.items) |float| {
            if (@abs(float.natural - natural) > tolerance) continue;
            if (lowest == null or float.bottom > lowest.?.bottom) lowest = float;
        }
        var under = end;
        if (lowest) |float| {
            under.bottom = @max(float.bottom, y);
            if (float.bottom > y) under.column = @max(float.column, end.column);
        }
        const columns_of = walk.container().columns.items;
        while (under.column + 1 < columns_of.len and under.bottom >= walk.endOf(under.column) - tolerance) {
            under.column += 1;
            under.bottom = @max(under.bottom, walk.startOf(under.column));
        }
        return under;
    }

    /// Places float `c`, which breaks by itself (css-break-3 §4.4).
    fn floating(walk: *Walk, c: u32, cursor: Cursor, is_pinned: bool) Error!void {
        const rect = walk.rects[c];
        const margin = .{ walk.marginOf(c, .top), walk.marginOf(c, .bottom) };
        const floats = &walk.cutOf().floats;
        var top = rect.y + cursor.shift;
        // A float that stands under another goes down with it.
        for (floats.items) |float| {
            if (@abs(float.natural - (rect.y - margin[0])) < tolerance) top = @max(top, float.bottom + margin[0]);
        }
        if (walk.isMonolithic(c)) walk.noteWhole(top + rect.h + margin[1] - @max(top - margin[0], walk.startOf(cursor.column)));
        const best = walk.state.best;
        const kept = walk.state.kept;
        const run = walk.state.run;
        const mark = .{ walk.cutOf().pieces.items.len, floats.items.len };
        var k = cursor.column;
        const slack: f32 = if (rect.h > tolerance) tolerance else -tolerance;
        while (!walk.state.is_whole and top > walk.endOf(k) - slack and k + 1 < walk.container().columns.items.len) {
            k += 1;
            if (top < walk.startOf(k)) top = walk.startOf(k);
        }
        // The break before it took its margin (css-break-3 §5.2).
        if (@abs(top - margin[0] - walk.startOf(k)) <= tolerance and walk.scratch.dropOf(walk.tape.nodes.items(.key)[c]) != 0) top = walk.startOf(k);
        // The margin under a float that no break goes through needs room too.
        const under = if (walk.isMonolithic(c) or walk.declaredOf(c).break_inside == .avoid) rect.h + margin[1] else 0;
        const is_past = !walk.state.is_whole and (if (is_pinned or top <= walk.startOf(k) + tolerance) false else (top > walk.endOf(k) - tolerance and rect.h > tolerance) or (under != 0 and top + under > walk.endOf(k) + tolerance));
        if (is_past) walk.noteShortage(top + under - walk.endOf(k));
        walk.state.run = top;
        const end = (if (is_past) null else try walk.box(c, top, k, is_pinned or (!walk.state.is_whole and top <= walk.startOf(k) + tolerance))) orelse dropped: {
            const end = try walk.afterBreak(c, k, top);
            walk.cutOf().places.items[c].is_dropped = true;
            break :dropped end;
        };
        walk.state.best = best;
        walk.state.kept = kept;
        walk.endRun(end.bottom, run);
        walk.state.run = run;
        const bottom = end.bottom + margin[1];
        try floats.append(walk.gpaOf(), .{
            .node = c,
            .side = walk.floatOf(c),
            .natural = rect.y + rect.h + margin[1],
            .bottom = bottom,
            .from = cursor.column,
            .column = end.column,
            .pieces = mark[0],
            .floats = mark[1],
        });
        walk.state.lowest = @max(walk.state.lowest, bottom);
    }

    /// Places what `n` holds in rows: the lines of a flex container, the rows
    /// of a grid or of a table, in which each box goes on by itself from
    /// where its row starts. Null where nothing has room in column `k`.
    fn parallel(walk: *Walk, n: u32, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        const cut = walk.cutOf();
        const mark = .{ cut.bands.items.len, cut.items.items.len };
        defer {
            cut.bands.shrinkRetainingCapacity(mark[0]);
            cut.items.shrinkRetainingCapacity(mark[1]);
        }
        try walk.gather(n, k);
        if (walk.isGrid(n)) if (walk.stackOf(n, cut.items.items.len - mark[1])) |stacked| return walk.lanes(n, stacked, mark, shift, k, is_pinned);
        if (walk.gapsOf(n)) |gaps| try gaps.startBands(walk.tape.layout_scratch.?.gpa, walk.recordOf(n).?.lengths, cut.bands.items.len - mark[0]);
        return walk.bandsFrom(n, mark[0], shift, k, is_pinned);
    }

    /// Where the bands of `n` are noted for the lines in its gaps, or null for
    /// one that draws none.
    fn gapsOf(walk: *const Walk, n: u32) ?*css_gaps.Scratch {
        const gaps = walk.tape.layout_scratch.?.gaps orelse return null;
        const record = walk.recordOf(n) orelse return null;
        const lengths = walk.tape.lengthsOf(record) orelse return null;
        return if (lengths.gap_rules == null) null else gaps;
    }

    /// Places the boxes of `n` that `stacked` put in lanes, whose bands and
    /// lanes `gatherLanes` lists. Each lane goes on by itself, and a box in
    /// several of them starts under the lowest (css-grid-3 §7.1).
    noinline fn lanes(walk: *Walk, n: u32, stacked: *const css_grid.Layout, mark: [2]usize, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        const cut = walk.cutOf();
        try walk.gatherLanes(n, stacked, mark);
        if (walk.gapsOf(n)) |gaps| try gaps.startBands(walk.tape.layout_scratch.?.gpa, walk.recordOf(n).?.lengths, cut.bands.items.len - mark[0]);
        const gap = stacked.gap[1];
        const base = cut.lanes.items.len;
        defer cut.lanes.shrinkRetainingCapacity(base);
        const was = walk.state;
        try cut.lanes.appendNTimes(walk.gpaOf(), .{
            .cursor = .{ .shift = shift, .column = k, .natural = walk.contentTop(n) },
            .best = was.best,
            .kept = was.kept,
            .run = was.run,
        }, stacked.stack.lanes.items.len);
        var result: Cursor = .{ .shift = shift, .column = k, .natural = -inf };
        var bottom: f32 = -inf;
        for (mark[0]..cut.bands.items.len) |b| {
            const band = cut.bands.items[b];
            const item = cut.items.items[band.first];
            const line: u32 = @intCast(b - mark[0]);
            const own = .{ base + item.first, base + item.first + band.span };
            // Where the lowest of its lanes has it start.
            var least = inf;
            var top = -inf;
            var column = k;
            var joint: Joint = .{};
            var above: ?*const Lane = null;
            walk.state.best = null;
            walk.state.kept = null;
            for (cut.lanes.items[own[0]..own[1]]) |*lane| {
                least = @min(least, lane.cursor.shift);
                if (lane.best) |best| walk.offer(best);
                if (!lane.cursor.has_content) continue;
                const under = lane.cursor.natural + lane.cursor.shift + gap;
                if (under >= top) {
                    top = under;
                    column = @max(column, lane.cursor.column);
                    above = lane;
                }
                joint = walk.after(cut.items.items[cut.bands.items[lane.last].first].node, joint);
            }
            top = @max(top, band.top + least);
            const lowest: ?End = if (above) |lane| .{ .bottom = lane.cursor.natural + lane.cursor.shift, .column = lane.cursor.column } else null;
            const is_first = lowest == null;
            var is_top = is_pinned and is_first;
            var is_cut = false;
            var appeal: Appeal = .last_resort;
            if (!walk.state.is_whole) {
                joint = walk.before(item.node, joint);
                if (is_first) {
                    // A break before the first box of a lane moves it alone.
                    if (joint.is_forced and walk.rects[item.node].y + shift > walk.startOf(k) + tolerance) {
                        column = try walk.next(k, walk.endOf(k));
                        top = walk.startOf(column);
                        is_top = true;
                    }
                } else {
                    appeal = if (joint.avoids or walk.state.is_avoiding) .violates_avoid else .perfect;
                    const end = walk.endOf(column);
                    if (joint.is_forced) {
                        column = try walk.force(column, lowest.?.bottom);
                        walk.state.best = null;
                        top = walk.startOf(column);
                        is_top = true;
                    } else if (walk.isEarly(n, line) or top > end + tolerance or (top > end - tolerance and band.bottom - band.top > tolerance)) {
                        is_cut = walk.isEarly(n, line);
                        if (!is_cut) {
                            walk.noteShortage(top - end + walk.leastOfBand(band));
                            try walk.takeBreak(appeal);
                        }
                        column = try walk.next(column, top);
                        walk.state.best = null;
                        top = walk.startOf(column);
                        is_top = true;
                    } else {
                        is_top = top <= walk.startOf(column) + tolerance;
                        if (!is_top) {
                            walk.offer(.{ .node = n, .line = line, .appeal = appeal, .y = top, .column = column });
                            for (cut.lanes.items[own[0]..own[1]]) |*lane| {
                                walk.state.run = lane.run;
                                if (appeal == .perfect and lane.cursor.has_content) walk.endRun(cut.bands.items[lane.last].solid + lane.cursor.shift, top);
                                lane.run = walk.state.run;
                            }
                        }
                    }
                }
            }
            walk.state.run = inf;
            for (cut.lanes.items[own[0]..own[1]]) |*lane| walk.state.run = @min(walk.state.run, lane.run);
            const end = try walk.bandAt(b, b, .{ top, 0 }, column, is_top, is_cut) orelse moved: {
                if (is_first and !result.has_content and band.span == stacked.stack.lanes.items.len) return null;
                try walk.takeBreak(if (is_first) (if (walk.state.is_avoiding) .violates_avoid else .perfect) else appeal);
                column = try walk.next(column, if (is_first) walk.endOf(column) else top);
                walk.state.best = null;
                break :moved (try walk.bandAt(b, b, .{ walk.startOf(column), 0 }, column, true, true)).?;
            };
            if (walk.gapsOf(n)) |gaps| {
                const start = walk.contentTop(n);
                try gaps.noteBand(walk.tape.layout_scratch.?.gpa, walk.recordOf(n).?.lengths, band.first - mark[1], .{
                    .natural = .{ band.top - start, band.bottom - start },
                    .top = top,
                    .first = column,
                    .bottom = end.bottom,
                    .last = end.column,
                }, 0);
            }
            for (cut.lanes.items[own[0]..own[1]]) |*lane| lane.* = .{
                .cursor = .{ .shift = end.bottom - band.bottom, .column = end.column, .natural = band.bottom, .has_content = true },
                .best = walk.state.best,
                .kept = walk.state.kept,
                .run = walk.state.run,
                .last = b,
            };
            result.has_content = true;
            result.natural = @max(result.natural, band.bottom);
            if (end.bottom > bottom) {
                bottom = end.bottom;
                result.column = end.column;
            }
        }
        walk.state.best = if (result.column == k) was.best else null;
        walk.state.kept = was.kept;
        if (!result.has_content) return .{ .shift = shift, .column = k, .natural = walk.contentTop(n) };
        result.shift = bottom - result.natural;
        for (cut.lanes.items[base..]) |*lane| {
            if (!lane.cursor.has_content or lane.cursor.natural + lane.cursor.shift < bottom - tolerance) continue;
            walk.state.run = lane.run;
            if (stacked.stack.lanes.items.len == 1) {
                walk.state.best = lane.best;
                walk.state.kept = lane.kept;
            }
        }
        return result;
    }

    /// Lists the boxes of `n` that `stacked` put in lanes, each as a band, from
    /// the top down, in place of the bands that `gather` listed from `mark` on.
    fn gatherLanes(walk: *Walk, n: u32, stacked: *const css_grid.Layout, mark: [2]usize) Error!void {
        const cut = walk.cutOf();
        cut.bands.shrinkRetainingCapacity(mark[0]);
        const items = cut.items.items[mark[1]..];
        try cut.bands.ensureUnusedCapacity(walk.gpaOf(), items.len);
        const top = walk.contentTop(n);
        var c = n + 1;
        var i = mark[1];
        var is_ordered = false;
        for (stacked.view, 0..) |*placed, number| {
            if (!stacked.owns(placed)) continue;
            const node = walk.nextInFlow(&c, walk.ends[n]).?;
            const run = placed.run[0];
            const start, const end = css_grid_lanes.rangeOf(stacked, number);
            cut.items.items[i] = .{ .node = node, .first = run.start };
            cut.bands.appendAssumeCapacity(.{
                .top = @min(top + start, walk.itemEdge(node, .first)),
                .bottom = @max(top + end, walk.itemEdge(node, .last)),
                .solid = walk.rects[node].y + walk.rects[node].h,
                .first = @intCast(i),
                .count = 1,
                .span = run.count(),
            });
            is_ordered = is_ordered or walk.orderOf(node) != 0;
            i += 1;
        }
        const bands = cut.bands.items[mark[0]..];
        if (is_ordered) std.sort.pdq(Band, bands, walk, isBandOrderedBefore);
        if (stacked.stack.is_reversed) std.mem.reverse(Band, bands);
        if (stacked.stack.is_dense) std.sort.block(Band, bands, {}, isAbove);
    }

    fn isBandOrderedBefore(walk: *const Walk, a: Band, b: Band) bool {
        const items = walk.cutOf().items.items;
        return walk.isOrderedBefore(items[a.first], items[b.first]);
    }

    /// Whether `stacked`, whose grid `root` lays out, put the boxes of `n` down
    /// lanes where they lie, `count` of them.
    fn isStackOf(walk: *const Walk, n: u32, count: usize, root: *const css_grid.Layout, stacked: *const css_grid.Layout) bool {
        if (stacked.stack.axis != .vertical) return false;
        const rect = walk.rects[n];
        var corner: Point = .{ .x = rect.x + walk.layouts[n].padding.left, .y = walk.contentTop(n) };
        if (stacked != root) {
            const own = root.itemRect(stacked.self);
            corner = .{ .x = rect.x - own.x, .y = rect.y - own.y };
        }
        var left = count;
        var c = n + 1;
        for (stacked.view, 0..) |*placed, number| {
            if (!stacked.owns(placed)) continue;
            if (left == 0) return false;
            left -= 1;
            const own = walk.rects[walk.nextInFlow(&c, walk.ends[n]) orelse return false];
            const at = stacked.itemRect(number);
            if (@abs(corner.y + at.y - own.y) > 1 or @abs(corner.x + at.x - own.x) > 1 or @abs(at.h - own.h) > 1) return false;
        }
        return left == 0;
    }

    /// The layout that stacked the `count` boxes of `n` down lanes, or null
    /// where they stack down none or what the layout keeps is of another
    /// container.
    fn stackOf(walk: *const Walk, n: u32, count: usize) ?*const css_grid.Layout {
        for (walk.tape.layout_scratch.?.grid_layouts.items) |*root| {
            if (walk.isStackOf(n, count, root, root)) return root;
            if (!root.has_subgrids) continue;
            for (root.subgrids.items) |*subgrid| if (walk.isStackOf(n, count, root, subgrid)) return subgrid;
        }
        return null;
    }

    /// Places the bands of `n` from `from` on, of which each run of a column
    /// flex container starts at the top.
    fn bandsFrom(walk: *Walk, n: u32, from: usize, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        const last = walk.cutOf().bands.items.len;
        const best = walk.state.best;
        const kept = walk.state.kept;
        var result: Cursor = .{ .shift = shift, .column = k, .natural = -inf };
        var bottom: f32 = -inf;
        var first = from;
        while (first < last) {
            var end = first + 1;
            while (end < last and !walk.cutOf().bands.items[end].is_first) end += 1;
            walk.state.best = best;
            walk.state.kept = kept;
            var top = shift;
            var column = k;
            var is_top = is_pinned;
            // A line of a column starts at the top beside those before it, and
            // a break before it moves it alone.
            if (first != from and !walk.state.is_whole and walk.opens(first, shift, k)) {
                column = try walk.next(k, walk.endOf(k));
                top = walk.startOf(column) - walk.cutOf().bands.items[first].top;
                is_top = true;
            }
            const cursor = try walk.stack(n, from, .{ first, end }, top, column, is_top) orelse moved: {
                if (!result.has_content) return null;
                try walk.takeBreak(if (walk.state.is_avoiding) .violates_avoid else .perfect);
                column = try walk.next(k, walk.endOf(k));
                walk.state.best = null;
                break :moved (try walk.stack(n, from, .{ first, end }, walk.startOf(column) - walk.cutOf().bands.items[first].top, column, true)).?;
            };
            result.has_content = true;
            result.natural = @max(result.natural, cursor.natural);
            if (cursor.natural + cursor.shift > bottom) {
                bottom = cursor.natural + cursor.shift;
                result.column = cursor.column;
            }
            first = end;
        }
        if (result.has_content) result.shift = bottom - result.natural else result.natural = walk.contentTop(n);
        return result;
    }

    /// Whether a break is forced before a box of band `b`, which `shift`
    /// moves, and the box stands under the top of column `k`.
    fn opens(walk: *const Walk, b: usize, shift: f32, k: u32) bool {
        const cut = walk.cutOf();
        for (cut.items.items[cut.bands.items[b].first..][0..cut.bands.items[b].count]) |item| {
            if (walk.rects[item.node].y + shift > walk.startOf(k) + tolerance and walk.before(item.node, .{}).is_forced) return true;
        }
        return false;
    }

    /// Places the bands of `range` one under the other, among those of `n`
    /// that start at `from`.
    fn stack(walk: *Walk, n: u32, from: usize, range: [2]usize, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        var cursor: Cursor = .{ .shift = shift, .column = k, .natural = walk.contentTop(n) };
        const around: [2]f32 = .{ walk.state.over, walk.state.under };
        const heads: [2]f32 = if (walk.displayOf(n).isTable() and !walk.state.is_whole) walk.headsOf(n, k) else .{ 0, 0 };
        defer {
            walk.state.over = around[0];
            walk.state.under = around[1];
        }
        const outs = walk.outsOf(n);
        for (range[0]..range[1]) |b| {
            const band = walk.cutOf().bands.items[b];
            if (heads[0] != 0 or heads[1] != 0) {
                const display = if (band.row != none or band.count == 0) .table_row else walk.displayOf(walk.cutOf().items.items[band.first].node);
                walk.state.over = around[0] + if (display == .table_header_group or display == .table_caption) 0 else heads[0];
                walk.state.under = around[1] + if (display == .table_footer_group or display == .table_caption) 0 else heads[1];
            }
            const line: u32 = @intCast(b - from);
            var is_top = is_pinned and !cursor.has_content;
            var is_cut = false;
            var top = band.top + cursor.shift;
            var column = cursor.column;
            var appeal: Appeal = .last_resort;
            if (cursor.has_content and !walk.state.is_whole) {
                const joint = walk.between(walk.cutOf().bands.items[b - 1], band);
                appeal = if (joint.avoids or walk.state.is_avoiding) .violates_avoid else .perfect;
                const end = walk.endOf(column);
                if (joint.is_forced) {
                    const bottom = cursor.natural + cursor.shift;
                    const last = column;
                    column = try walk.force(last, bottom);
                    const above = walk.cutOf().bands.items[b - 1];
                    if (above.row != none or walk.displayOf(walk.cutOf().items.items[above.first].node).isRowGroup()) walk.container().columns.items[last].stop = bottom;
                    walk.state.best = null;
                    walk.endOver(range[0], b, column);
                    top = walk.startOf(column);
                    is_top = true;
                } else if (walk.isEarly(n, line) or top > end + tolerance or (top > end - tolerance and band.bottom - band.top > tolerance)) {
                    // What does not reach the end of its column is moved out
                    // of it by the break alone.
                    is_cut = walk.isEarly(n, line);
                    if (!is_cut) {
                        walk.noteShortage(top - end + walk.leastOfBand(band));
                        try walk.takeBreak(appeal);
                    }
                    column = try walk.next(column, top);
                    walk.state.best = null;
                    walk.endOver(range[0], b, column);
                    top = walk.startOf(column);
                    is_top = true;
                } else {
                    is_top = top <= walk.startOf(column) + tolerance;
                    if (!is_top) {
                        walk.offer(.{ .node = n, .line = line, .appeal = appeal, .y = top, .column = column });
                        if (appeal == .perfect) walk.endRunOverBand(b, cursor.shift, top);
                    }
                }
            }
            var held = walk.gapOver(b, range[0], top, cursor, column);
            const end = try walk.bandAt(b, range[0], .{ top, held }, column, is_top, is_cut) orelse moved: {
                if (!cursor.has_content) return null;
                try walk.takeBreak(appeal);
                column = try walk.next(column, top);
                walk.state.best = null;
                walk.endOver(range[0], b, column);
                top = walk.startOf(column);
                held = walk.gapOver(b, range[0], top, cursor, column);
                break :moved (try walk.bandAt(b, range[0], .{ top, held }, column, true, true)).?;
            };
            if (outs != grid_area.Area.none) {
                const start = walk.contentTop(n);
                const start_moved = start + shift;
                grid_area.moveRow(walk.tape.layout_scratch.?.grid_areas.areas.items, outs, .{ band.top - start, band.bottom - start }, .{ top - start_moved, end.bottom - start_moved });
            }
            if (walk.gapsOf(n)) |gaps| {
                const start = walk.contentTop(n);
                const lengths = walk.recordOf(n).?.lengths;
                const own = walk.cutOf().items.items[band.first..][0..band.count];
                try gaps.noteBand(walk.tape.layout_scratch.?.gpa, lengths, line, .{
                    .natural = .{ band.top - start, band.bottom - start },
                    .top = top,
                    .first = column,
                    .bottom = end.bottom,
                    .last = end.column,
                }, band.count);
                for (own) |item| {
                    const last = item.end orelse end;
                    gaps.noteEnd(lengths, last.column, last.bottom);
                }
            }
            cursor = .{ .shift = end.bottom - band.bottom, .column = end.column, .natural = band.bottom, .has_content = true };
        }
        return cursor;
    }

    /// How much of the gap over band `b` lies in the column `k` that the end of
    /// the one before moved the band to the `top` of. The band takes it as well
    /// where a box goes on over the gap, so that what follows stays beside it.
    fn gapOver(walk: *Walk, b: usize, from: usize, top: f32, above: Cursor, k: u32) f32 {
        if (!above.has_content or k != above.column + 1) return 0;
        const cut = walk.cutOf();
        const over = cut.bands.items[b].top + above.shift - walk.endOf(above.column);
        if (over <= tolerance or top > walk.startOf(k) + tolerance) return 0;
        for (cut.bands.items[from..b], from..) |*earlier, e| {
            if (e + earlier.span <= b) continue;
            for (cut.items.items[earlier.first..][0..earlier.count]) |item| {
                if (e + item.span > b) return over;
            }
        }
        return 0;
    }

    /// Notes the place to break over band `b`, which starts at `top` under one
    /// that `shift` moves. A break there cuts off the margins on both sides
    /// (css-break-3 §5.2).
    fn endRunOverBand(walk: *Walk, b: usize, shift: f32, top: f32) void {
        const above = walk.cutOf().bands.items[b - 1];
        const band = walk.cutOf().bands.items[b];
        var least: f32 = if (band.count == 0) 0 else inf;
        for (walk.cutOf().items.items[band.first..][0..band.count]) |item| least = @min(least, walk.marginOver(item.node));
        walk.endRun((if (above.solid == -inf) above.bottom else above.solid) + shift, top + least);
    }

    /// What the header and the footer of table `n` take of each column that it
    /// goes through from `k` on, with the space between each and the rows, and
    /// the outer half of its border where borders collapse: 0 for one that is
    /// not repeated.
    fn headsOf(walk: *const Walk, n: u32, k: u32) [2]f32 {
        const room = walk.container().columns.items[k].room;
        var heads: [2]?u32 = .{ null, null };
        var top = inf;
        var bottom = -inf;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| {
            const rect = walk.rects[child];
            switch (walk.displayOf(child)) {
                .table_header_group => heads[0] = if (isRepeated(walk.tape, child, rect.h, room)) child else null,
                .table_footer_group => heads[1] = if (isRepeated(walk.tape, child, rect.h, room)) child else null,
                .table_caption => {},
                else => {
                    top = @min(top, rect.y);
                    bottom = @max(bottom, rect.y + rect.h);
                },
            }
        }
        if (top > bottom or (heads[0] == null and heads[1] == null)) return .{ 0, 0 };
        const outer: geometry.Edges = if (TableValues.of(walk.tape, n).collapse == .collapse) walk.layouts[n].padding else .{};
        return .{
            if (heads[0]) |head| top - walk.rects[head].y + outer.top else 0,
            if (heads[1]) |foot| walk.rects[foot].y + walk.rects[foot].h - bottom + outer.bottom else 0,
        };
    }

    /// The margin over flex item `item`, which a break before it that is not
    /// forced cuts off (css-break-3 §5.2).
    fn marginOver(walk: *const Walk, item: u32) f32 {
        const parent = walk.parents[item];
        if (walk.isGrid(parent) or walk.displayOf(parent).isTableKind()) return 0;
        return @max(walk.marginOf(item, .top), 0);
    }

    /// Places the boxes of band `b`, whose run starts at band `from`, each
    /// as a flow of its own, and returns where the lowest of those that end
    /// in the band ends. Null where the band has to start in another column.
    /// `start` is the top of the band and how much longer it is by a gap.
    fn bandAt(walk: *Walk, b: usize, from: usize, start: [2]f32, k: u32, is_top: bool, is_cut: bool) Error!?End {
        const cut = walk.cutOf();
        const top, const held = start;
        var band = cut.bands.items[b];
        if (band.solid == -inf) band.solid = band.bottom;
        const shift = top - band.top;
        const was = walk.state;
        const mark = .{ cut.pieces.items.len, cut.floats.items.len };
        defer walk.state.is_avoiding = was.is_avoiding;
        if (band.row != none and !walk.state.is_whole and walk.declaredOf(band.row).break_inside == .avoid) {
            const height = band.bottom - band.top;
            if (walk.isMeasuring()) walk.noteWhole(height);
            const over = top + height - walk.endOf(k);
            if (over > tolerance) {
                walk.noteShortage(over);
                if (!is_top) return null;
            }
            walk.state.is_avoiding = true;
        }
        // The room that alignment leaves over an item can hold the break before
        // it, with its line above (css-break-3 §4.1).
        var has_room = false;
        var has_placed = false;
        // How much less the band takes with those margins cut off.
        var least: f32 = if (is_cut and band.count != 0) std.math.inf(f32) else 0;
        // The run that goes on under the band is the longest of its boxes that
        // reach its bottom.
        var run: f32 = band.bottom + shift;
        for (band.first..band.first + band.count) |i| {
            walk.state.best = was.best;
            walk.state.run = was.run;
            const over = if (is_cut) walk.marginOver(cut.items.items[i].node) else 0;
            least = @min(least, over);
            const at = try walk.itemTop(cut.items.items[i].node, shift - over, k);
            const is_pinned = (is_top and at.column == k and at.bottom <= top + tolerance) or at.bottom <= walk.startOf(at.column) + tolerance;
            const lead = @max(walk.marginOf(cut.items.items[i].node, .top), 0);
            if (at.bottom - lead > top + tolerance) walk.endRun(top, at.bottom - lead);
            const end = try walk.box(cut.items.items[i].node, at.bottom, at.column, is_pinned);
            if (end) |own| {
                const under = @max(walk.marginOf(cut.items.items[i].node, .bottom), 0);
                if (cut.items.items[i].span == 1 and own.bottom + under >= band.bottom + shift - tolerance) {
                    run = @min(run, walk.state.run);
                } else walk.endRun(own.bottom, own.bottom);
            }
            // Its row goes to the next column whole, where that holds more.
            if (end == null) has_room = has_room or at.column != k or walk.rects[cut.items.items[i].node].y > band.top + tolerance;
            if (end == null and !is_top and !has_room) {
                cut.pieces.shrinkRetainingCapacity(mark[0]);
                cut.floats.shrinkRetainingCapacity(mark[1]);
                // A break inside one box of the line may keep more of the
                // rules than one before the line.
                const inner = walk.state.best;
                walk.state.best = was.best;
                if (inner) |best| if (walk.isInside(best.node, cut.items.items[i].node)) walk.offer(best);
                return null;
            }
            if (end == null) if (walk.state.best) |best| if (walk.isInside(best.node, cut.items.items[i].node)) try walk.takeBreak(.last_resort);
            cut.items.items[i].end = end;
            has_placed = has_placed or end != null;
        }
        // A break inside the only box of the band is one that a later break may
        // go back to.
        walk.state.run = run;
        const inner: ?Candidate = if (band.count == 1 and has_placed) walk.state.best else null;
        walk.state.best = was.best;
        if (!has_placed and !has_room and !is_top and band.count != 0) return null;
        for (band.first..band.first + band.count) |i| {
            const item = &cut.items.items[i];
            if (item.end != null) continue;
            const at = try walk.itemTop(item.node, shift, k);
            try walk.takeBreak(if (walk.state.is_avoiding) .violates_avoid else .perfect);
            item.end = try walk.afterBreak(item.node, at.column, at.bottom);
            walk.state.best = was.best;
        }
        var end = try walk.slideWithMargin(band.solid + shift - least + held, band.bottom + shift - least + held, k);
        for (cut.bands.items[from .. b + 1], from..) |*earlier, e| {
            if (e + earlier.span <= b) continue;
            for (cut.items.items[earlier.first..][0..earlier.count]) |*item| {
                if (@min(e + item.span, cut.bands.items.len) != b + 1 or walk.takesRows(item.node)) continue;
                if (item.has_ended) continue;
                if (walk.isHeld(item, band)) {
                    try walk.holdHeight(item.node);
                    continue;
                }
                const own = item.end.?;
                const outer = try walk.slideWithMargin(own.bottom, own.bottom + walk.marginOf(item.node, .bottom), own.column);
                if (outer.bottom > end.bottom + tolerance) end = .{ .bottom = outer.bottom, .column = @max(end.column, outer.column) };
            }
        }
        if (!walk.state.is_whole) for (cut.bands.items[from .. b + 1], from..) |*earlier, e| {
            for (cut.items.items[earlier.first..][0..earlier.count]) |*item| {
                if (item.has_ended or walk.isHeld(item, band)) continue;
                if (@min(e + item.span, cut.bands.items.len) == b + 1 and walk.isStretchedAcross(item.node) and !walk.takesRows(item.node)) walk.stretchTo(item.node, end);
            }
        };
        if (band.row != none) walk.put(band.row, top, end.bottom, k, end.column);
        walk.state.best = inner orelse if (end.column == k) was.best else null;
        walk.state.kept = if (inner != null and inner.?.y < walk.state.bound - tolerance) inner else was.kept;
        walk.state.is_after_span = false;
        return end;
    }

    fn isInside(walk: *const Walk, n: u32, around: u32) bool {
        return around <= n and n < walk.ends[around];
    }

    /// Where box `n` of a band starts, moved by `shift` from column `k` on. The
    /// end of a column cuts off the top margin of a caption, a block-level box,
    /// and none of an item's (css-break-3 §5.2), which a column of no height
    /// has no room for.
    fn itemTop(walk: *Walk, n: u32, shift: f32, k: u32) Error!End {
        const top = walk.rects[n].y + shift;
        const is_cut = walk.displayOf(n) == .table_caption or (!walk.state.is_whole and walk.container().columns.items[k].room <= least_height);
        const margin = if (is_cut) @max(walk.marginOf(n, .top), 0) else 0;
        const at = try walk.slide(.{ .bottom = top - margin, .column = k });
        const limit = walk.cutOffOf(at.column);
        if (at.bottom + margin <= limit + tolerance) return .{ .bottom = at.bottom + margin, .column = at.column };
        const column = try walk.next(at.column, limit);
        walk.state.best = null;
        return .{ .bottom = walk.startOf(column), .column = column };
    }

    /// Where something ends in column `k` or after it whose bottom edge is at
    /// `bottom` and whose bottom margin edge at `outer`. The end of a column
    /// cuts a margin off (css-break-3 §5.2).
    fn slideWithMargin(walk: *Walk, bottom: f32, outer: f32, k: u32) Error!End {
        const end = try walk.slide(.{ .bottom = bottom, .column = k });
        const limit = walk.cutOffOf(end.column);
        return .{ .bottom = @min(end.bottom + outer - bottom, @max(limit, end.bottom)), .column = end.column };
    }

    /// What the boxes of two bands ask of the break between them.
    fn between(walk: *const Walk, above: Band, below: Band) Joint {
        var joint: Joint = .{};
        const items = walk.cutOf().items.items;
        if (above.row != none) joint = joint.with(walk.declaredOf(above.row).break_after);
        for (items[above.first..][0..above.count]) |item| {
            if (item.span == 1) joint = walk.after(item.node, joint);
        }
        if (below.row != none) joint = joint.with(walk.declaredOf(below.row).break_before);
        for (items[below.first..][0..below.count]) |item| joint = walk.before(item.node, joint);
        return joint;
    }

    /// Lists the bands of `n`, with the boxes of each, for column `k`.
    fn gather(walk: *Walk, n: u32, k: u32) Error!void {
        var c = n + 1;
        while (c < walk.ends[n]) {
            const display = walk.displayOf(c);
            if (display == .contents) {
                walk.cutOf().places.items[c] = .{};
                c += 1;
                continue;
            }
            if (display == .none) @memset(walk.cutOf().places.items[c..walk.ends[c]], .{}) else if (walk.isOut(c)) walk.putOut(c, k, 0);
            c = walk.ends[c];
        }
        const display = walk.displayOf(n);
        if (walk.isGrid(n)) return walk.gatherGrid(n);
        if (display.isTable() or display.isTablePart()) return walk.gatherRows(n);
        return walk.gatherFlex(n);
    }

    /// Lists the lines of flex container `n`, in which a line of a row is a
    /// band and each item of a column is one.
    fn gatherFlex(walk: *Walk, n: u32) Error!void {
        const gpa = walk.gpaOf();
        const cut = walk.cutOf();
        const record = walk.recordOf(n);
        const items = &cut.items;
        const from = items.items.len;
        var is_ordered = false;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| {
            try items.append(gpa, .{ .node = child });
            if (walk.recordOf(child)) |own| is_ordered = is_ordered or own.order != 0;
        }
        const own = items.items[from..];
        if (is_ordered) std.sort.pdq(Item, own, walk, isOrderedBefore);
        const is_reverse = if (record) |found| found.reverse else false;
        const wraps = if (record) |found| found.wrap != .nowrap else false;
        const is_column = walk.layouts[n].direction == .column;
        if (is_reverse and is_column) std.mem.reverse(Item, own);
        const first_band = cut.bands.items.len;
        for (own, from..) |item, i| {
            const edges = walk.spanOf(item.node, is_column);
            const starts = i == from or (wraps and line: {
                const before_it = walk.spanOf(cut.items.items[i - 1].node, is_column);
                break :line if (is_reverse and !is_column) edges[1] > before_it[0] + tolerance else edges[0] < before_it[1] - tolerance;
            });
            const top = walk.itemEdge(item.node, .first);
            const bottom = walk.itemEdge(item.node, .last);
            if (is_column or starts) {
                try cut.bands.append(gpa, .{ .top = top, .bottom = bottom, .first = @intCast(i), .is_first = is_column and starts });
            }
            const band = &cut.bands.items[cut.bands.items.len - 1];
            band.count += 1;
            band.top = @min(band.top, top);
            band.bottom = @max(band.bottom, bottom);
            band.solid = @max(band.solid, walk.rects[item.node].y + walk.rects[item.node].h);
        }
        const bands = cut.bands.items[first_band..];
        if (bands.len == 0) return;
        if (!is_column) std.sort.insertion(Band, bands, {}, isAbove);
        if (is_column) for (bands) |*band| {
            if (band.is_first) band.top = @min(band.top, walk.contentTop(n));
        } else bands[0].top = @min(bands[0].top, walk.contentTop(n));
        bands[0].is_first = true;
    }

    /// The margin edges of `n` along the main axis of its flex container.
    fn spanOf(walk: *const Walk, n: u32, is_column: bool) [2]f32 {
        if (is_column) return .{ walk.itemEdge(n, .first), walk.itemEdge(n, .last) };
        const rect = walk.rects[n];
        return .{ rect.x - walk.marginOf(n, .left), rect.x + rect.w + walk.marginOf(n, .right) };
    }

    fn isOrderedBefore(walk: *const Walk, a: Item, b: Item) bool {
        const left = walk.orderOf(a.node);
        const right = walk.orderOf(b.node);
        return if (left != right) left < right else a.node < b.node;
    }

    fn orderOf(walk: *const Walk, n: u32) i32 {
        return if (walk.recordOf(n)) |record| record.order else 0;
    }

    fn isAbove(_: void, a: Band, b: Band) bool {
        return a.top < b.top;
    }

    /// Lists the rows of grid container `n`, with the boxes that start in
    /// each.
    fn gatherGrid(walk: *Walk, n: u32) Error!void {
        const gpa = walk.gpaOf();
        const cut = walk.cutOf();
        const from = cut.items.items.len;
        const first_band = cut.bands.items.len;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| try cut.items.append(gpa, .{ .node = child });
        const items = cut.items.items[from..];
        if (walk.gapsOf(n)) |gaps| {
            const top = walk.contentTop(n);
            for (gaps.rowsOf(walk.recordOf(n).?.lengths)) |row| {
                try cut.bands.append(gpa, .{ .top = top + row[0], .bottom = top + row[1], .first = 0 });
            }
            const bands = cut.bands.items[first_band..];
            for (items) |*item| walk.putInBands(bands, item);
        } else if (try walk.bandsAround(n)) {
            const bands = cut.bands.items[first_band..];
            for (cut.items.items[from..]) |*item| walk.putInBands(bands, item);
        } else if (items.len == 0) {
            return;
        } else if (walk.tracksOf(n, items)) |grid| {
            var at: usize = 0;
            for (items) |*item| {
                const tracks = grid.itemTracks(.vertical, nextOwn(grid, &at).?);
                item.first = tracks.start;
                item.span = @max(tracks.end - tracks.start, 1);
            }
            const top = walk.contentTop(n);
            for (0..grid.trackCount(.vertical)) |track| {
                const y = top + grid.trackOffset(.vertical, track);
                try cut.bands.append(gpa, .{ .top = y, .bottom = y + grid.trackSize(.vertical, track), .first = 0 });
            }
        } else {
            // A row starts wherever a box does.
            std.sort.pdq(Item, items, walk, isHigher);
            for (items) |*item| {
                const top = walk.itemEdge(item.node, .first);
                const bands = cut.bands.items[first_band..];
                if (bands.len == 0 or top > bands[bands.len - 1].top + tolerance) try cut.bands.append(gpa, .{ .top = top, .bottom = top, .first = 0 });
                item.first = @intCast(cut.bands.items.len - first_band - 1);
            }
            const bands = cut.bands.items[first_band..];
            for (items) |*item| {
                const bottom = walk.itemEdge(item.node, .last);
                var last = item.first;
                while (last + 1 < bands.len and bands[last + 1].top < bottom - tolerance) last += 1;
                item.span = last - item.first + 1;
                bands[last].bottom = @max(bands[last].bottom, bottom);
            }
        }
        const bands = cut.bands.items[first_band..];
        if (walk.tracksOf(n, items)) |grid| if (grid.trackCount(.vertical) == bands.len) {
            for (bands, 0..) |*band, track| band.is_bounded = grid.isTrackBounded(.vertical, track);
        };
        std.sort.block(Item, items, {}, isEarlier);
        if (bands.len == 0) return;
        bands[0].is_first = true;
        for (items, from..) |item, i| {
            const band = &bands[@min(item.first, bands.len - 1)];
            if (band.count == 0) band.first = @intCast(i);
            band.count += 1;
            band.span = @max(band.span, item.span);
        }
    }

    /// Has grid item `item` go through the bands of `bands` that it lies in.
    fn putInBands(walk: *const Walk, bands: []const Band, item: *Item) void {
        const top = walk.itemEdge(item.node, .first);
        const bottom = walk.itemEdge(item.node, .last);
        while (item.first + 1 < bands.len and bands[item.first + 1].top <= top + tolerance) item.first += 1;
        while (item.first + item.span < bands.len and bands[item.first + item.span].top < bottom - tolerance) item.span += 1;
    }

    /// Lists the rows that subgrid `n` takes from the grid around it, each
    /// without its share of a wider gap (css-grid-2 §9). Returns false for a
    /// grid that takes none.
    fn bandsAround(walk: *Walk, n: u32) Error!bool {
        if (!walk.takesRows(n)) return false;
        const cut = walk.cutOf();
        const at = for (cut.items.items, 0..) |item, i| {
            if (item.node == n) break i;
        } else return false;
        const top = walk.contentTop(n);
        const padding = walk.layouts[n].padding;
        const bottom = walk.rects[n].y + walk.rects[n].h - padding.bottom;
        var b = cut.bands.items.len;
        while (b > 0) : (b -= 1) {
            const band = cut.bands.items[b - 1];
            if (band.count != 0 and band.first <= at and at < band.first + band.count) break;
        } else return false;
        const first = b - 1;
        const end = @min(first + cut.items.items[at].span, cut.bands.items.len);
        const half = (walk.rowGapOf(n) - walk.rowGapOf(walk.parents[n])) / 2;
        for (first..end) |i| {
            const band = cut.bands.items[i];
            try cut.bands.append(walk.gpaOf(), .{
                .top = if (i == first) top else band.top + half,
                .bottom = if (i + 1 == end) bottom else band.bottom - half,
                .first = 0,
            });
        }
        return true;
    }

    /// The gap between the rows of grid `n`, which for a subgrid that sets none
    /// is that of the grid around it.
    fn rowGapOf(walk: *const Walk, n: u32) f32 {
        const found = std.sort.binarySearch(Tape.Grid, walk.tape.grids.items, n, orderGrid) orelse return 0;
        const template = walk.tape.grids.items[found].template orelse return 0;
        if (template.row_gap == .auto) return if (walk.takesRows(n)) walk.rowGapOf(walk.parents[n]) else 0;
        const padding = walk.layouts[n].padding;
        return @max(template.row_gap.resolve(walk.rects[n].h - padding.top - padding.bottom) orelse 0, 0);
    }

    fn isHigher(walk: *const Walk, a: Item, b: Item) bool {
        const left = walk.itemEdge(a.node, .first);
        const right = walk.itemEdge(b.node, .first);
        return if (left != right) left < right else a.node < b.node;
    }

    fn isEarlier(_: void, a: Item, b: Item) bool {
        return a.first < b.first;
    }

    /// The tracks that the layout sized for grid container `n`, or null where
    /// what it keeps is of another grid.
    fn tracksOf(walk: *const Walk, n: u32, items: []const Item) ?*const css_grid.Layout {
        const corner: Point = .{ .x = walk.rects[n].x + walk.layouts[n].padding.left, .y = walk.contentTop(n) };
        search: for (walk.tape.layout_scratch.?.grid_layouts.items) |*grid| {
            if (grid.view.len < items.len or grid.trackCount(.vertical) == 0) continue;
            var at: usize = 0;
            for (items) |item| {
                const rect = walk.rects[item.node];
                const placed = grid.itemRect(nextOwn(grid, &at) orelse continue :search);
                if (@abs(corner.y + placed.y - rect.y) > 1 or @abs(corner.x + placed.x - rect.x) > 1 or @abs(placed.h - rect.h) > 1) continue :search;
            }
            if (nextOwn(grid, &at) == null) return grid;
        }
        return null;
    }

    /// The next item of `grid` from `at` on that is not in a subgrid of it.
    fn nextOwn(grid: *const css_grid.Layout, at: *usize) ?usize {
        while (at.* < grid.view.len) {
            defer at.* += 1;
            if (grid.owns(&grid.view[at.*])) return at.*;
        }
        return null;
    }

    /// Lists the groups of rows of table `n` one under the other, or the rows
    /// of a group with their cells, or the cells of a row.
    fn gatherRows(walk: *Walk, n: u32) Error!void {
        const gpa = walk.gpaOf();
        const cut = walk.cutOf();
        const first_band = cut.bands.items.len;
        const is_row = walk.displayOf(n) == .table_row;
        var is_open = false;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| {
            const display = walk.displayOf(child);
            if (display == .table_caption) continue;
            if (display == .table_column or display == .table_column_group) continue;
            const rect = walk.rects[child];
            if (display == .table_row and !is_row) {
                is_open = false;
                try cut.bands.append(gpa, .{ .top = rect.y, .bottom = rect.y + rect.h, .row = child, .first = @intCast(cut.items.items.len) });
                walk.cutOf().places.items[child] = .{};
                var cell = child + 1;
                while (walk.nextInFlow(&cell, walk.ends[child])) |own| {
                    const spanned = if (walk.recordOf(own)) |record| record.row_span else 1;
                    try cut.items.append(gpa, .{ .node = own, .span = @max(spanned, 1) });
                    const band = &cut.bands.items[cut.bands.items.len - 1];
                    band.count += 1;
                    band.span = @max(band.span, spanned);
                }
                continue;
            }
            const is_group = display.isRowGroup();
            // Cells with no row of their own share one that has no box.
            if (is_group or !is_open or rect.y >= cut.bands.items[cut.bands.items.len - 1].bottom - tolerance) {
                try cut.bands.append(gpa, .{ .top = rect.y, .bottom = rect.y + rect.h, .first = @intCast(cut.items.items.len) });
            }
            is_open = !is_group;
            try cut.items.append(gpa, .{ .node = child });
            const band = &cut.bands.items[cut.bands.items.len - 1];
            band.count += 1;
            band.top = @min(band.top, rect.y);
            band.bottom = @max(band.bottom, rect.y + rect.h);
        }
        const bands = cut.bands.items[first_band..];
        if (bands.len == 0) return;
        std.sort.block(Band, bands, {}, isAbove);
        bands[0].is_first = true;
    }

    /// Places table `n`, whose captions stand above and below its box.
    fn table(walk: *Walk, n: u32, declared: *const style.columns.Columns, top: f32, k: u32, is_pinned: bool) Error!?End {
        const cut = walk.cutOf();
        const rect = walk.rects[n];
        var has_caption = false;
        var c = n + 1;
        while (walk.nextInFlow(&c, walk.ends[n])) |child| has_caption = has_caption or walk.displayOf(child) == .table_caption;
        if (!has_caption) return walk.block(n, declared, .bands, top, k, is_pinned);
        const mark = .{ cut.bands.items.len, cut.items.items.len };
        defer {
            cut.bands.shrinkRetainingCapacity(mark[0]);
            cut.items.shrinkRetainingCapacity(mark[1]);
        }
        var end: End = .{ .bottom = top, .column = k };
        var pinned = is_pinned;
        var is_after_caption = false;
        inline for (.{ true, false }) |is_above| {
            cut.bands.shrinkRetainingCapacity(mark[0]);
            cut.items.shrinkRetainingCapacity(mark[1]);
            c = n + 1;
            while (walk.nextInFlow(&c, walk.ends[n])) |child| {
                if (walk.displayOf(child) != .table_caption or (walk.rects[child].y < rect.y) != is_above) continue;
                try cut.bands.append(walk.gpaOf(), .{ .top = walk.itemEdge(child, .first), .bottom = walk.itemEdge(child, .last), .first = @intCast(cut.items.items.len), .count = 1, .is_first = cut.bands.items.len == mark[0] });
                try cut.items.append(walk.gpaOf(), .{ .node = child });
            }
            if (cut.bands.items.len != mark[0]) {
                const shift = if (is_above) top - rect.y else end.bottom - (rect.y + rect.h);
                const cursor = try walk.bandsFrom(n, mark[0], shift, end.column, pinned) orelse moved: {
                    if (is_above) return null;
                    const column = try walk.next(end.column, end.bottom);
                    walk.state.best = null;
                    break :moved (try walk.bandsFrom(n, mark[0], walk.startOf(column) - cut.bands.items[mark[0]].top, column, true)).?;
                };
                // What follows the table stands where the table's own box
                // would end with the captions as high as the layout had them.
                end = .{ .bottom = if (is_above) rect.y + cursor.shift else rect.y + rect.h + cursor.shift, .column = cursor.column };
                pinned = false;
                is_after_caption = true;
            }
            if (is_above) end = try walk.block(n, declared, .bands, end.bottom, end.column, pinned) orelse moved: {
                if (!is_after_caption) return null;
                const column = try walk.next(end.column, end.bottom);
                walk.state.best = null;
                break :moved (try walk.block(n, declared, .bands, walk.startOf(column), column, true)).?;
            };
            pinned = false;
        }
        return end;
    }

    /// Notes that element `c`, which is out of flow, would stand in column
    /// `k`, `by` further down than the lines around it say, for `cutOut`.
    fn putOut(walk: *Walk, c: u32, k: u32, by: f32) void {
        @memset(walk.cutOf().places.items[c..walk.ends[c]], .{ .flow = walk.state.flow, .first = k, .last = k, .bottom = by });
    }

    /// Places element `c`, which spans the columns, under the row of columns
    /// that ends at `y` in column `k`, and starts the row after it. Returns
    /// where that row starts in the flow. `is_after_span` says whether the
    /// sibling before it spans them too: where the edge of a box is between
    /// two, the row that it stands in parts their margins (css-multicol-1 §3).
    fn span(walk: *Walk, c: u32, y: f32, k: u32, is_forced: bool, is_after_span: bool) Error!End {
        const m = walk.container();
        const r = m.rows.items.len - 1;
        const is_empty = y - m.columns.items[m.rows.items[r].first].start <= tolerance and walk.state.lowest <= y + tolerance;
        // The content before it is shared out, whatever `column-fill` says.
        if (m.plan.items[r].is_filled) {
            m.plan.items[r] = .{ .skips = m.plan.items[r].skips };
            return walk.restart(walk.state.flow);
        }
        walk.endRun(y, y);
        const bottom = try walk.closeRow(y, k);
        m.rows.items[r].is_apart = !is_empty and walk.parents[c] == m.node;
        if (m.floor > 0 and m.floor_row == r) {
            // What is out of flow goes on through all of the row.
            while (m.columns.items.len - m.rows.items[r].first < m.count) {
                _ = try walk.next(@intCast(m.columns.items.len - 1), y);
                m.columns.items[m.columns.items.len - 1].is_hidden = true;
            }
        } else if (k + 1 == m.columns.items.len) {
            // The boxes around it end where their content did, and go on after it.
            const last = &m.columns.items[k];
            last.height = std.math.clamp(y - last.start, 0, last.height);
        }
        const row = m.rows.items[m.rows.items.len - 1];
        const top_margin = walk.topMargin(c);
        const is_adjoining = is_empty and is_after_span;
        const above = if (is_adjoining) walk.state.margin else 0;
        const margin = @max(top_margin, above, 0) + @min(top_margin, above, 0);
        const outer = walk.state.outer.?;
        var at = if (is_adjoining and walk.state.spent != 0) walk.state.edge + margin else bottom + margin;
        var column = row.outer;
        if (walk.state.tier.end < inf) {
            const tier = walk.state.tier;
            at = @max(at, tier.top);
            if (at > tier.top + tolerance and at + walk.rects[c].h > tier.end + tolerance) {
                const start = try walk.tierAfter(bottom, column);
                at = start.bottom;
                column = start.column;
            }
        }
        const placed = at;
        var inner = walk.state;
        walk.state = outer.*;
        const is_first = m.rows.items.len == 1 and is_empty;
        if (!walk.state.is_whole and (at > walk.endOf(column) - tolerance or (is_forced and !is_first and at > walk.startOf(column) + tolerance))) {
            // A forced break is one of the columns around these, and the one
            // before the first child goes before the container.
            column = try walk.next(column, at);
            at = walk.startOf(column);
        }
        walk.state.run = at;
        var end = try walk.box(c, at, column, is_first and !walk.state.is_whole and at <= walk.startOf(column) + tolerance) orelse try walk.afterBreak(c, column, at);
        inner.tier.pass(walk.cutOf().places.items[c].top - placed);
        const is_ended = !walk.state.is_whole and walk.endsForced(c, m);
        if (is_ended) {
            const next_column = try walk.next(end.column, end.bottom);
            inner.tier.pass(walk.startOf(next_column) - end.bottom);
            end = .{ .bottom = walk.startOf(next_column), .column = next_column };
        }
        outer.* = walk.state;
        walk.state = inner;
        walk.state.margin = if (is_ended) 0 else walk.marginOf(c, .bottom);
        walk.state.edge = end.bottom;
        walk.state.spent += margin + walk.rects[c].h + walk.state.margin - above;
        walk.state.is_after_span = true;
        try walk.openRow(end.bottom + walk.state.margin, end.column);
        m.rows.items[m.rows.items.len - 1].is_under_span = true;
        const first: u32 = @intCast(m.columns.items.len - 1);
        return .{ .bottom = walk.startOf(first), .column = first };
    }

    /// Whether a break is forced between `c`, which spans the columns of `m`,
    /// and what is after it in them.
    fn endsForced(walk: *const Walk, c: u32, m: *const Container) bool {
        if (!walk.after(c, .{}).is_forced) return false;
        var at = c;
        while (at != m.node) : (at = walk.parents[at]) {
            var i = walk.ends[at];
            const found = walk.nextInFlow(&i, walk.ends[walk.parents[at]]) orelse continue;
            return !walk.spans(found, walk.scratch.containerAt(m.node).?);
        }
        return false;
    }

    /// Lays the content of container `m`, element `n`, in columns, with its
    /// top border edge at `top` in column `k` around.
    fn columns(walk: *Walk, m: u32, n: u32, top: f32, k: u32, is_pinned: bool) Error!?End {
        const c = &walk.scratch.all()[m];
        if (!c.is_fit) {
            const sides = walk.layouts[n].padding;
            _ = c.fit(walk.rects[n].x + sides.left, @max(walk.rects[n].w - sides.left - sides.right, 0));
        }
        const cut = walk.cutOf();
        const content: Content = if (walk.paragraphOf(n)) |p| .{ .paragraph = p } else .children;
        const aligned = if (walk.recordOf(n)) |record| (if (record.align_content == .stretch or !record.display.isBlock()) null else record) else null;
        const lift = if (aligned) |record| walk.alignedBy(record, content) else walk.fallOf(n);
        const padding = walk.paddingOf(n, content, if (aligned == null) 0 else lift);
        // A cell keeps its content where its `vertical-align` puts it.
        const down = if (aligned == null) lift - walk.liftOf(n, content, top, k) else 0;
        // How far down `align-content` moves the rows as one, once they have
        // their heights (css-align-3 §5.1.2).
        var lead: ?f32 = null;
        if (walk.cutsEdge(walk.layouts[n].padding.top, top, k)) {
            if (!is_pinned) return null;
            walk.stretch(k, top + padding.top);
        }
        const around = walk.state;
        var height = walk.rects[n].h - padding.top - padding.bottom;
        if (c.declared.box_decoration_break == .clone and !around.is_whole) {
            walk.state.over += padding.top;
            walk.state.under += padding.bottom;
            if (walk.hasOwnHeight(n)) height = walk.cloneHeight(n, top + padding.top, k, height);
        }
        // The columns inside break as those around need.
        walk.endRun(top + padding.top, top + padding.top);
        const original = walk.state;
        var outer = original;
        const mark = .{ cut.pieces.items.len, cut.floats.items.len };
        c.plan.clearRetainingCapacity();
        walk.forgetEarly(m);
        var rounds: u32 = 0;
        const bottom = while (true) : (rounds += 1) {
            outer = original;
            c.columns.clearRetainingCapacity();
            c.rows.clearRetainingCapacity();
            c.gaps.clearRetainingCapacity();
            cut.pieces.shrinkRetainingCapacity(mark[0]);
            cut.floats.shrinkRetainingCapacity(mark[1]);
            walk.state = .{ .flow = m, .is_whole = false, .outer = &outer, .orphans = original.orphans, .widows = original.widows, .is_pinned = is_pinned };
            const start = top + padding.top + down;
            if (walk.fill(n, content, lift, start + (lead orelse 0), k)) |bottom| {
                if (aligned == null or lead != null) break bottom;
                const used = bottom - start;
                const box_height = if (walk.hasOwnHeight(n)) height else @max(used, walk.leastHeight(n));
                const is_broken = !around.is_whole and start + box_height + padding.bottom > walk.endOf(k) + tolerance;
                lead = if (is_broken) 0 else css_alignment.ofBlocks(aligned.?.align_content).offset(box_height - used);
                if (lead == 0) break bottom;
            } else |err| {
                if (err != error.Again or walk.again != m) return err;
                if (walk.has_no_room) {
                    walk.has_no_room = false;
                    walk.state = around;
                    walk.state.tallest = @max(walk.state.tallest, outer.tallest);
                    return null;
                }
                if (rounds > max_rounds) for (c.plan.items) |*plan| {
                    plan.phase = .settled;
                };
            }
        };
        const last = &c.rows.items[c.rows.items.len - 1];
        outer.tallest = @max(outer.tallest, walk.state.tallest);
        var held = walk.state.spent;
        for (c.rows.items) |*row| {
            held += row.height;
            row.shown = row.height;
        }
        var end: End = .{ .bottom = bottom, .column = last.outer };
        const is_wrapped = hasTiers(c);
        if (is_wrapped) {
            const tier = walk.state.tier;
            if (tier.end < inf) end.bottom = @max(bottom, tier.end);
            held = end.bottom - c.rows.items[0].y - tier.passed;
            if (tier.is_empty) {
                end = tier.before;
                held = tier.held;
                if (c.gaps.items.len != 0 and c.gaps.items[c.gaps.items.len - 1].bottom >= last.y - tolerance) c.gaps.items.len -= 1;
            }
        }
        walk.state = outer;
        cut.floats.shrinkRetainingCapacity(mark[1]);
        const inner = top + padding.top;
        if (walk.hasOwnHeight(n)) {
            end = .{ .bottom = inner + height, .column = k };
            // A row is as high as the content of a cell needs, whatever height
            // the cell declares (CSS 2.2 §17.5.3).
            if (walk.displayOf(n) == .table_cell) c.held = held;
        } else {
            // Columns with a height keep it where their content is less.
            const least = if (is_wrapped) 0 else c.declared.column_height orelse 0;
            c.held = @max(held, least);
            end.bottom = @max(end.bottom, inner + @max(walk.leastHeight(n), least));
        }
        end = try walk.slide(end);
        const bottom_around = if (end.column == last.outer) end.bottom else if (end.column > last.outer) walk.cutOffOf(last.outer) else last.y;
        if (bottom_around < inf and !is_wrapped) last.shown = @max(last.shown, bottom_around - last.y);
        walk.state.over = around.over;
        walk.state.under = around.under;
        walk.state.until = around.until;
        walk.state.run = end.bottom;
        end.bottom += padding.bottom;
        end = try walk.slide(end);
        walk.put(n, top, end.bottom, k, end.column);
        return end;
    }

    const max_rounds = 200;

    /// Walks the content of the container of `walk.state` once, from `top`
    /// in column `k` around, and returns its bottom. The content of a cell
    /// and the boxes in any other start `lift` down before the cut.
    fn fill(walk: *Walk, n: u32, content: Content, lift: f32, top: f32, k: u32) Error!f32 {
        try walk.openRow(top, k);
        const cursor = (try walk.flowOf(n, content, 0, if (content == .children) lift else walk.fallOf(n), 0, true)).?;
        const natural = @max(cursor.natural, walk.contentTop(n));
        // The margin under the last box is inside, but the end of a column
        // cuts it off.
        const end = natural + cursor.shift;
        const margin = if (content != .bands and cursor.has_content and !walk.state.is_after_span) walk.bottomMargin(n) else 0;
        const y = @max(if (margin > 0) @max(@min(end + margin, walk.endOf(cursor.column)), end) else end, walk.state.lowest);
        walk.endRun(end, end);
        const c = walk.container();
        const last = c.rows.items[c.rows.items.len - 1];
        walk.state.tier.is_empty = c.rows.items.len > 1 and cursor.column == last.first and y <= c.columns.items[last.first].start + tolerance and last.y == walk.state.tier.top;
        return walk.closeRow(y, cursor.column);
    }

    /// Places element `n`, which is out of flow, from `top` in the flow of the
    /// container on.
    fn fromTop(walk: *Walk, n: u32, top: f32, around: u32) Error!End {
        var k: u32 = 0;
        while (true) {
            const c = walk.container();
            const column = c.columns.items[k];
            if (top + tolerance < column.start + @max(column.height, least_height)) break;
            if (k + 1 == max_columns) break;
            k = try walk.next(k, column.start + column.height);
        }
        // Nothing that is before it moves with it, so it stays where it is,
        // unless that is in a column before those of its containing block.
        const place = walk.cutOf().places.items[around];
        const is_pinned = place.flow != walk.state.flow or k >= place.first;
        return try walk.box(n, top, k, is_pinned) orelse walk.afterBreak(n, k, top);
    }

    /// The lines of a paragraph, before the cut.
    const Lines = struct {
        /// Where the first starts.
        top: f32,
        count: u32,
        /// The lines in device pixels, and the bottom of the last, where its
        /// block ends.
        items: []const inline_layout.Line,
        bottom: f32 = inf,
        trims: Trims = .{},
        /// The factors of the lines where `text-fit` scales them, or null.
        fits: ?*const Fits = null,
        /// The floats among them, as how far each is from the paragraph.
        floats: []const u32 = &.{},
        /// Where the flow stands before the first, and which line of the
        /// paragraph it is.
        start: f32,
        base: u32 = 0,
        /// Whether blocks stand among the lines, of which these are some.
        is_part: bool = false,
        /// How many lines that count with these stand before them in `column`,
        /// and how many come after them.
        before: u32 = 0,
        column: u32 = 0,
        after: u32 = 0,

        fn of(all: Lines, i: u32, scale: f32) [2]f32 {
            const line = all.items[i];
            return .{ all.top + @max(line.top, 0) / scale, @min(all.top + (line.top + line.height) / scale, all.bottom) };
        }

        /// How far line `i` goes over the top of a column that it starts. The
        /// first line of a block that trims it is over the block already.
        fn above(all: Lines, i: u32, scale: f32) f32 {
            const over = all.trims.over orelse return 0;
            if (all.items[i].top < 0) return 0;
            return (all.items[i].baseline - over * all.factorOf(i)) / scale;
        }

        /// How far line `i` goes past the end of a column that it ends.
        fn below(all: Lines, i: u32, scale: f32) f32 {
            const under = all.trims.under orelse return 0;
            const line = all.items[i];
            const cut = all.top + (line.top + line.baseline + under * all.factorOf(i)) / scale;
            return @max(all.of(i, scale)[1] - cut, 0);
        }

        /// The factor at which `text-fit` scales line `i` apart from the others.
        fn factorOf(all: Lines, i: u32) f32 {
            return if (all.fits) |fits| fits.ownFactor(all.base + i) else 1;
        }

        /// Whether they take no height, as lines that hold nothing do, and so
        /// are no block.
        fn isEmpty(all: Lines, scale: f32) bool {
            return all.count == 0 or all.of(all.count - 1, scale)[1] <= all.start + tolerance;
        }

        /// How many of the last ones have no height, as the one that a float
        /// after a forced break stands on, which are no line boxes (CSS 2.2
        /// §9.4.2).
        fn emptyAtEnd(all: Lines) u32 {
            var count: u32 = 0;
            while (count < all.count and all.items[all.count - 1 - count].height == 0) count += 1;
            return count;
        }

        /// The piece in `column` of those from the first of `range` up to the
        /// second, which moved by `by`.
        fn piece(all: Lines, walk: *const Walk, n: u32, range: [2]u32, by: f32, column: u32) Piece {
            return .{ .node = n, .first = all.base + range[0], .end = all.base + range[1], .flow = walk.state.flow, .column = column, .by = .{ .y = by }, .top = all.top };
        }
    };

    /// The edges that `text-box-trim` cuts the lines at the start and the end
    /// of each column to, as `inline_layout.Trim` holds them. A container
    /// trims the columns of its first row at the start and of its last at the
    /// end, and a box in them that draws its edges on every fragment trims
    /// each fragment (css-inline-3 §5.3).
    const Trims = struct {
        over: ?f32 = null,
        under: ?f32 = null,
        /// Whether the container trims the start.
        is_first_row: bool = false,
    };

    fn trimsOf(walk: *const Walk, n: u32, p: u32) Trims {
        const trim = walk.paragraphs.?.kept.items[p].lines.trim;
        if (walk.state.is_whole or (trim.column_over == .none and trim.column_under == .none)) return .{};
        const text = walk.tape.texts.items[walk.paragraphs.?.declared.items[p].anchor];
        const trimmed = walk.tape.spacings.?.get(text.spacing).text_box;
        const start: ?u32 = if (trim.column_over != .none) walk.trimmerOf(n, trimmed.start_owner, .top) else null;
        const end: ?u32 = if (trim.column_under != .none) walk.trimmerOf(n, trimmed.end_owner, .bottom) else null;
        const root = walk.container().node;
        return .{
            .over = if (start != null) trim.column_over.unwrap() else null,
            .under = if (end != null and (end.? != root or !walk.spansAfter(n))) trim.column_under.unwrap() else null,
            .is_first_row = start == root,
        };
    }

    /// The element that trims the lines of paragraph `n` where a column cuts
    /// them, if the one `owner` names does, with no edge of a box between the
    /// two there.
    fn trimmerOf(walk: *const Walk, n: u32, owner: u16, comptime side: enum { top, bottom }) ?u32 {
        const root = walk.container().node;
        var at = n;
        while (true) : (at = walk.parents[at]) {
            const is_trimmer = style.text_spacing.TextBox.ownerOf(at) == owner;
            if (at == root) return if (is_trimmer) at else null;
            const is_cloned = walk.declaredOf(at).box_decoration_break == .clone;
            if (is_trimmer) return if (is_cloned) at else null;
            if ((is_cloned and @field(walk.layouts[at].padding, @tagName(side)) != 0) or at == 0) return null;
        }
    }

    /// Whether an element after `n` spans the columns.
    fn spansAfter(walk: *const Walk, n: u32) bool {
        const flow = walk.state.flow;
        for (walk.ends[n]..@max(walk.ends[walk.container().node], walk.ends[n])) |i| {
            const record = walk.recordOf(@intCast(i)) orelse continue;
            if (walk.scratch.spannedBy(record) == flow) return true;
        }
        return false;
    }

    /// How far line `i` moves to start column `k`.
    fn shiftTo(walk: *const Walk, all: Lines, i: u32, k: u32) f32 {
        const top = walk.startOf(k) - all.of(i, walk.scale)[0];
        if (all.trims.is_first_row and (k == 0 or walk.container().columns.items[k].row != 0)) return top;
        return if (i == 0 and !all.trims.is_first_row) top else top - all.above(i, walk.scale);
    }

    fn paragraph(walk: *Walk, n: u32, p: u32, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        const paragraphs = walk.paragraphs.?;
        const kept = &paragraphs.kept.items[p];
        const first_piece = walk.cutOf().pieces.items.len;
        const holds_blocks = kept.lines.blocks.items.len != 0 and !walk.state.is_whole;
        // A line box that holds nothing takes no height (CSS 2.2 §9.4.2).
        const count: usize = if (kept.lines.size.h == 0 and !holds_blocks) 0 else kept.lines.lines.items.len;
        // The blocks stand where the content of a cell went down to.
        const fall = if (holds_blocks) 0 else walk.fallOf(n);
        const top = walk.contentTop(n) + if (holds_blocks) walk.fallOf(n) else 0;
        const all: Lines = .{
            .top = top,
            .start = top,
            .count = @intCast(count),
            .items = kept.lines.lines.items[0..count],
            .bottom = if (kept.lines.trim.under != .none) top + kept.lines.size.h / walk.scale else inf,
            .trims = walk.trimsOf(n, p),
            .fits = if (kept.lines.fitsOf().is_scaled) kept.lines.fits else null,
            .floats = kept.floats.items,
        };
        const first_float = walk.cutOf().floats.items.len;
        const cursor = try if (holds_blocks) walk.linesAndBlocks(n, kept, all, shift, k, is_pinned) else walk.lines(n, all, shift + fall, k, is_pinned);
        if (cursor == null) {
            walk.cutOf().pieces.shrinkRetainingCapacity(first_piece);
            walk.cutOf().floats.shrinkRetainingCapacity(first_float);
            return null;
        }
        // What is on the lines goes with them.
        const is_cut = for (walk.cutOf().pieces.items[first_piece..]) |piece| {
            if (piece.node == n) break true;
        } else false;
        const places = walk.cutOf().places.items;
        const all_blocks: BlockOffsets = .{ .kept = kept, .left = if (holds_blocks) kept.lines.blocks.items else &.{} };
        var blocks = all_blocks;
        var i = n + 1;
        while (i < walk.ends[n]) : (i += 1) {
            if ((walk.floatOf(i) != .none and !walk.isOut(i)) or blocks.has(i - n)) {
                i = walk.ends[i] - 1;
                continue;
            }
            const rect = walk.rects[i];
            if (!is_cut) {
                walk.put(i, rect.y + shift, rect.y + rect.h + shift, k, k);
                continue;
            }
            const y = rect.y - fall;
            const first = walk.pieceAt(n, first_piece, all, y);
            const end = @max(y + rect.h - 2 * tolerance, y);
            const last = if (holds_blocks) walk.lastPieceAt(n, first_piece, all, end) else walk.pieceAt(n, first_piece, all, end);
            places[i] = .{
                .flow = walk.state.flow,
                .first = first.column,
                .last = last.column,
                .over = y + first.by.y,
                .bottom = y + rect.h + last.by.y,
                .is_line = true,
            };
        }
        for (kept.outs.items) |offset| {
            const piece = walk.pieceAt(n, first_piece, all, walk.rects[n + offset].y - fall);
            walk.putOut(n + offset, if (is_cut) piece.column else k, if (is_cut) piece.by.y - fall - shift else 0);
        }
        blocks = all_blocks;
        for (kept.atomics.items) |offset| {
            if (blocks.has(offset)) continue;
            const piece = walk.pieceAt(n, first_piece, all, walk.rects[n + offset].y - fall);
            try walk.putWhole(n + offset, if (is_cut) piece.by.y - fall else shift, if (is_cut) piece.column else k);
        }
        return cursor;
    }

    /// `lines` for a paragraph with block-level boxes among its runs, which
    /// breaks go through as through any other.
    noinline fn linesAndBlocks(walk: *Walk, n: u32, kept: *const inline_layout.Kept, all: Lines, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        const cut = walk.cutOf();
        var siblings: Siblings = .{ .cursor = .{ .shift = shift, .column = k, .natural = all.top } };
        const blocks = kept.lines.blocks.items;
        // The first line and the first float that are not placed yet.
        var line: u32 = 0;
        var float: usize = 0;
        var counted: Counted = .{ .first = 0, .end = walk.countedEnd(n, kept, 0, all) };
        for (0..blocks.len + 1) |b| {
            const has_block = b < blocks.len and block_item.lineOf(kept, blocks[b]) < all.count;
            const end = if (has_block) block_item.lineOf(kept, blocks[b]) else all.count;
            const float_end = if (has_block) @max(block_item.floatsBefore(kept, blocks[b]), float) else all.floats.len;
            var column = siblings.cursor.column;
            var some = all;
            some.items = all.items[line..end];
            some.count = end - line;
            some.base = line;
            if (line != 0) {
                some.start = all.of(line - 1, walk.scale)[1];
                some.trims.is_first_row = false;
            }
            some.floats = all.floats[float..float_end];
            some.is_part = true;
            some.before = line - counted.first;
            some.column = column;
            some.after = counted.end -| end;
            siblings.keeps = some.before == 0 or some.before >= walk.state.orphans;
            if (!try walk.linesBetween(n, some, &siblings, is_pinned)) return null;
            if (some.isEmpty(walk.scale)) counted.first += some.count;
            if (siblings.cursor.column != column) counted.first = cut.pieces.getLast().first;
            if (!has_block) break;

            const c = n + kept.shaped.units.items[blocks[b].unit].element;
            const is_counted = walk.isInInlineBox(c);
            column = siblings.cursor.column;
            siblings.keeps = !is_counted or end == counted.first or (end - counted.first >= walk.state.orphans and counted.end -| end >= walk.state.widows);
            if (!try walk.follow(&siblings, &.{ .box = c }, is_pinned)) return null;
            // What is around the block on its line starts and ends with it.
            const place = cut.places.items[c];
            const cursor = siblings.cursor;
            const first = if (place.isSet() and place.flow == walk.state.flow) place.first else cursor.column;
            try cut.pieces.append(walk.gpaOf(), all.piece(walk, n, .{ end, end + 1 }, if (place.isSet()) place.top - walk.rects[c].y else cursor.shift, first));
            if (first != cursor.column) try cut.pieces.append(walk.gpaOf(), all.piece(walk, n, .{ end, end + 1 }, cursor.shift, cursor.column));
            line = end + 1;
            float = float_end;
            if (!is_counted) {
                counted = .{ .first = line, .end = walk.countedEnd(n, kept, b + 1, all) };
            } else if (cursor.column != column) counted.first = end;
        }
        return siblings.cursor;
    }

    /// The lines that count together for the orphans and the widows, from the
    /// first of them in the column that the flow stands in. A block in an
    /// inline box is one of them, as in browsers, and a block straight in the
    /// paragraph parts them.
    const Counted = struct { first: u32, end: u32 };

    /// The end of the lines that count together up to block `from` of `n`.
    fn countedEnd(walk: *const Walk, n: u32, kept: *const inline_layout.Kept, from: usize, all: Lines) u32 {
        var end = all.count;
        // The end of the last block that counts, however low it is.
        var least: u32 = 0;
        for (kept.lines.blocks.items[from..]) |item| {
            const line = @min(block_item.lineOf(kept, item), all.count);
            if (!walk.isInInlineBox(n + kept.shaped.units.items[item.unit].element)) {
                end = line;
                break;
            }
            least = @min(line + 1, all.count);
        }
        while (end > least and all.items[end - 1].height == 0) end -= 1;
        return end;
    }

    fn isInInlineBox(walk: *const Walk, c: u32) bool {
        var at = walk.parents[c];
        while (walk.displayOf(at) == .contents) at = walk.parents[at];
        return walk.paragraphOf(at) == null;
    }

    /// Places `some` of the lines of `n`, and the floats among them, after
    /// `siblings`. False where they are the first and have no room.
    fn linesBetween(walk: *Walk, n: u32, some: Lines, siblings: *Siblings, is_pinned: bool) Error!bool {
        if (!some.isEmpty(walk.scale)) return walk.follow(siblings, &.{ .lines = .{ .node = n, .all = some } }, is_pinned);
        const cursor = &siblings.cursor;
        for (some.floats) |offset| {
            if (!walk.isOut(n + offset)) try walk.floating(n + offset, cursor.*, is_pinned and !cursor.has_content);
        }
        if (some.count != 0) try walk.cutOf().pieces.append(walk.gpaOf(), some.piece(walk, n, .{ 0, some.count }, cursor.shift, cursor.column));
        return true;
    }

    /// The block-level boxes among the runs of a paragraph, for one pass over
    /// its elements.
    const BlockOffsets = struct {
        kept: *const inline_layout.Kept,
        left: []const block_item.Item,

        /// Whether the element at `offset` from the paragraph is one of them.
        /// Each call names a later element than the one before.
        fn has(offsets: *BlockOffsets, offset: u32) bool {
            while (offsets.left.len != 0) : (offsets.left = offsets.left[1..]) {
                const element = offsets.kept.shaped.units.items[offsets.left[0].unit].element;
                if (element >= offset) return element == offset;
            }
            return false;
        }
    };

    /// The block-level box that stands at that edge of paragraph `n`, with no
    /// line outside it, or null.
    fn edgeBlock(walk: *const Walk, n: u32, p: u32, comptime which: Edge) ?u32 {
        const kept = &walk.paragraphs.?.kept.items[p];
        const blocks = kept.lines.blocks.items;
        if (blocks.len == 0) return null;
        const item = if (which == .first) blocks[0] else blocks[blocks.len - 1];
        const line = block_item.lineOf(kept, item);
        const all = kept.lines.lines.items;
        const outside = if (which == .first) all[0..line] else all[@min(line + 1, all.len)..];
        for (outside) |other| if (other.height != 0) return null;
        return n + kept.shaped.units.items[item.unit].element;
    }

    /// The paragraph that block-level box `n` stands among the runs of, or
    /// null for a box in the flow of its parent.
    noinline fn paragraphAround(walk: *const Walk, n: u32) ?u32 {
        var at = n;
        while (at != 0) {
            at = walk.parents[at];
            if (walk.paragraphOf(at) != null) return at;
            const display = walk.displayOf(at);
            if (!(display == .flex or display == .contents or display.isInlineBox()) or walk.floatOf(at) != .none or walk.isOut(at)) return null;
        }
        return null;
    }

    /// The piece of paragraph `n`, of those from `first` on, whose lines hold
    /// `y` before the cut.
    fn pieceAt(walk: *const Walk, n: u32, first: usize, all: Lines, y: f32) Piece {
        var found: Piece = .{ .node = n, .first = 0, .end = 0, .flow = 0, .column = 0, .by = .{}, .top = 0 };
        for (walk.cutOf().pieces.items[first..]) |piece| {
            if (piece.node != n) continue;
            found = piece;
            if (piece.end > piece.first and y < all.of(piece.end - 1, walk.scale)[1] - tolerance) break;
        }
        return found;
    }

    /// `pieceAt` for the end of a box, where a block that a break goes through
    /// has two.
    fn lastPieceAt(walk: *const Walk, n: u32, first: usize, all: Lines, y: f32) Piece {
        var found = walk.pieceAt(n, first, all, y);
        for (walk.cutOf().pieces.items[first..]) |piece| {
            if (piece.node == n and piece.first == found.first and piece.column > found.column) found = piece;
        }
        return found;
    }

    /// Places the floats of paragraph `n` from the one at `from` on whose top
    /// is above `y` before the cut, moved by `shift` from column `k` on.
    /// Returns the first that is not.
    fn floatsAbove(walk: *Walk, n: u32, all: Lines, from: usize, y: f32, shift: f32, k: u32) Error!usize {
        for (all.floats[from..], from..) |offset, i| {
            const f = n + offset;
            if (walk.isOut(f)) continue;
            if (walk.rects[f].y - walk.marginOf(f, .top) > y - tolerance) return i;
            try walk.floating(f, .{ .shift = shift, .column = k, .natural = 0 }, false);
        }
        return all.floats.len;
    }

    /// Takes back the floats of paragraph `n`, of the first `count`, that
    /// `floatsAbove` does not place for `y`. Returns the first of them.
    fn takeBackFloats(walk: *Walk, n: u32, all: Lines, count: usize, y: f32) usize {
        const cut = walk.cutOf();
        var i = count;
        while (i > 0) : (i -= 1) {
            const f = n + all.floats[i - 1];
            if (walk.isOut(f)) continue;
            if (walk.rects[f].y - walk.marginOf(f, .top) <= y - tolerance) break;
            const placed = cut.floats.items[cut.floats.items.len - 1];
            cut.pieces.shrinkRetainingCapacity(placed.pieces);
            cut.floats.shrinkRetainingCapacity(placed.floats);
        }
        return i;
    }

    /// How good a break between two lines is, which `keeps` to the orphans and
    /// the widows or not.
    fn appealOfLines(walk: *const Walk, keeps: bool) Appeal {
        if (walk.state.is_avoiding) return .violates_avoid;
        return if (keeps) .perfect else .violates_lines;
    }

    /// Whether a break before line `i` of `count` leaves the orphans, which end
    /// at line `least`, before it and the `widows` after it. Where none leaves
    /// both, the one right after the orphans does, as browsers have it.
    fn keepsLines(walk: *const Walk, i: u32, least: u32, count: u32, widows: u32) bool {
        if (i < least or i >= count) return false;
        return count - i >= widows or (i == least and walk.state.widows <= walk.state.orphans);
    }

    /// Places the lines of `n`, moved by `shift`, from column `k` on, with no
    /// break that leaves fewer than `orphans` before it or `widows` after it
    /// where another keeps to them (css-break-3 §3.3). Null where the first
    /// ones have no room.
    fn lines(walk: *Walk, n: u32, all: Lines, shift: f32, k: u32, is_pinned: bool) Error!?Cursor {
        var by = shift;
        var column = k;
        // The first line that stands in the column.
        var first: u32 = 0;
        var pinned = is_pinned;
        var is_moved = false;
        var orphans = @max(walk.state.orphans -| if (k == all.column) all.before else 0, 1);
        const widows = @max(walk.state.widows -| all.after, 1) + all.emptyAtEnd();
        // With too few above them, a break before the first is no better than
        // one between them.
        const is_short = k == all.column and all.before != 0 and all.before < walk.state.orphans;
        const pieces = &walk.cutOf().pieces;
        const floats = &walk.cutOf().floats;
        const mark = .{ pieces.items.len, floats.items.len };
        // The first of its floats that is not placed yet.
        var float: usize = 0;
        if (all.trims.is_first_row and all.count != 0 and @abs(all.top + by - walk.startOf(k)) <= tolerance) {
            by = walk.shiftTo(all, 0, k);
            is_moved = by != shift;
        }
        var i: u32 = 0;
        while (i < all.count) {
            const line = all.of(i, walk.scale);
            if (i > first and !walk.state.is_whole) {
                if (walk.isEarly(n, all.base + i)) {
                    try pieces.append(walk.gpaOf(), all.piece(walk, n, .{ first, i }, by, column));
                    column = try walk.next(column, line[0] + by);
                    walk.state.best = null;
                    by = walk.shiftTo(all, i, column);
                    first = i;
                    orphans = walk.state.orphans;
                    pinned = true;
                    continue;
                }
                const appeal = walk.appealOfLines(i >= first + orphans and all.count - i >= widows);
                walk.offer(.{ .node = n, .line = all.base + i, .appeal = appeal, .y = line[0] + by, .column = column });
                if (walk.keepsLines(i, first + orphans, all.count, widows) and !walk.state.is_avoiding) walk.endRun(all.of(i - 1, walk.scale)[1] - all.below(i - 1, walk.scale) + by, line[0] + all.above(i, walk.scale) + by);
            }
            if (float < all.floats.len) float = try walk.floatsAbove(n, all, float, line[0], by, column);
            const hang = all.below(i, walk.scale);
            const cut = hang + all.above(i, walk.scale);
            walk.state.hang = @max(walk.state.hang, cut);
            const height = @max(line[1] - line[0] - cut, 0);
            walk.state.is_after_span = false;
            if (line[0] > (if (i == 0) all.start else all.of(i - 1, walk.scale)[1]) + tolerance and !walk.state.is_whole) {
                // A float left the line no room higher up (CSS 2.2 §9.5), which
                // one that ended in a column before this does not.
                const y = (if (i == 0) all.start else all.of(i - 1, walk.scale)[1]) + by;
                var under = walk.underFloat(line[0], @max(y, walk.startOf(column)), .{ .bottom = line[0] + by, .column = column });
                walk.endRun(y, under.bottom);
                while (under.bottom > walk.endOf(under.column) - tolerance) {
                    walk.noteShortage(under.bottom + height - walk.endOf(under.column));
                    under.column = try walk.next(under.column, under.bottom);
                    walk.state.best = null;
                }
                if (under.column != column or @abs(under.bottom - line[0] - by) > tolerance) {
                    if (i != first) try pieces.append(walk.gpaOf(), all.piece(walk, n, .{ first, i }, by, column));
                    if (under.column != column) orphans = walk.state.orphans;
                    column = under.column;
                    by = under.bottom - line[0];
                    first = i;
                    pinned = is_pinned or by + line[0] <= walk.startOf(column) + tolerance;
                    is_moved = true;
                }
            }
            if (walk.isMeasuring() and !walk.state.is_whole) walk.noteWhole(height);
            const over = line[1] + by - walk.endOf(column);
            if (over - hang <= tolerance) {
                i += 1;
                continue;
            }
            walk.noteShortage(over - hang);
            var at = i;
            // Lines move over to make the widows up.
            if (all.count - at < widows) at = all.count - @min(widows, all.count);
            const least = first + orphans;
            if (at < least and i >= least and walk.keepsLines(least, least, all.count, widows)) at = least;
            const keeps = at >= least and at > first;
            if (!keeps) {
                if (i == 0 and line[0] > all.start + tolerance and line[0] + by > walk.startOf(column) + tolerance) {
                    // A float holds the line below the top of its box, and the
                    // column may end between the two.
                    try walk.takeBreak(walk.appealOfLines(true));
                    column = try walk.next(column, line[0] + by);
                    by = walk.shiftTo(all, 0, column);
                    pinned = true;
                    is_moved = true;
                    continue;
                }
                if (first == 0 and !pinned and (i == 0 or !is_short)) {
                    pieces.shrinkRetainingCapacity(mark[0]);
                    floats.shrinkRetainingCapacity(mark[1]);
                    return null;
                }
                // Not all can have their number of lines, so those above the break
                // have theirs before those under it.
                at = if (at < i and first + orphans <= i) first + orphans else i;
                if (first == 0 and i != 0 and !walk.state.is_violating and !walk.state.is_avoiding) {
                    const together = if (walk.keepsLines(least, least, all.count, widows)) least else all.count;
                    if (try walk.higher(column, all.of(together - 1, walk.scale)[1] - all.of(0, walk.scale)[0], .violates_lines)) |higher_one| {
                        float = walk.takeBackFloats(n, all, float, all.of(0, walk.scale)[0]);
                        column = higher_one;
                        by = walk.shiftTo(all, 0, column);
                        is_moved = true;
                        i = 0;
                        continue;
                    }
                }
                if (at == first) {
                    if (first == 0) if (try walk.higher(column, height, .last_resort)) |higher_one| {
                        column = higher_one;
                        by = walk.shiftTo(all, 0, column);
                        is_moved = true;
                        continue;
                    };
                    // The column holds no line, and no other holds more.
                    walk.stretch(column, line[1] + by);
                    i += 1;
                    continue;
                }
            }
            try walk.takeBreak(walk.appealOfLines(keeps));
            if (at < i) float = walk.takeBackFloats(n, all, float, all.of(at, walk.scale)[0]);
            try pieces.append(walk.gpaOf(), all.piece(walk, n, .{ first, at }, by, column));
            column = try walk.next(column, all.of(at, walk.scale)[0] + by);
            by = walk.shiftTo(all, at, column);
            first = at;
            orphans = walk.state.orphans;
            i = at;
            pinned = true;
        }
        _ = try walk.floatsAbove(n, all, float, inf, by, column);
        // Paint takes a text with no piece from the corner around every fragment
        // of its box, so one whose box goes on under it needs a piece too.
        const goes_on = !walk.state.is_whole and walk.rects[n].y + walk.rects[n].h + by > walk.endOf(column) + tolerance;
        if (first != 0 or is_moved or goes_on or all.is_part) try pieces.append(walk.gpaOf(), all.piece(walk, n, .{ first, all.count }, by, column));
        const natural = if (all.count == 0) all.start else all.of(all.count - 1, walk.scale)[1];
        return .{ .shift = by, .column = column, .natural = natural, .has_content = all.count != 0 };
    }
};

fn orderGrid(n: u32, grid: Tape.Grid) std.math.Order {
    return std.math.order(n, grid.node);
}

/// Cuts what is in flow in each container of `tape` that no other holds, from
/// where the layout put it, and leaves in the tape the place of each element
/// in the flow. `rows` gives the height of the rows of each text in columns.
/// Notes in the scratch whether a container has another height than the
/// layout gave it.
pub noinline fn cutFlow(tape: *Tape, scale: f32) Allocator.Error!void {
    const scratch = tape.layout_scratch.?.columns.?;
    const cut = &scratch.cut;
    try cut.places.resize(scratch.gpa, tape.nodes.len);
    @memset(cut.places.items, .{});
    cut.pieces.clearRetainingCapacity();
    cut.early.clearRetainingCapacity();
    cut.floats.clearRetainingCapacity();
    cut.lows.clearRetainingCapacity();
    cut.broken.clearRetainingCapacity();
    if (position.turnedFlows(tape)) |turned| return cutTurned(turned, tape, scale, none, false);
    var walk: Walk = .init(tape, scale);
    for (scratch.all(), 0..) |*container, m| {
        if (container.outer == none and container.out == none) try cutOne(&walk, @intCast(m));
    }
    noteHeights(&walk, none);
    try dropFloats(&walk, 0, @intCast(tape.nodes.len));
    noteBaselines(&walk, none);
    putDown(tape, 0, @intCast(tape.nodes.len), 0);
}

/// `cutFlow` for the containers inside `out`, of a tape with more than one
/// writing mode: cuts each in its own flow once those around it are cut. Where
/// `is_cut`, those that no box of another mode holds are cut already.
noinline fn cutTurned(turned: *const css_flows.Scratch, tape: *Tape, scale: f32, out: u32, is_cut: bool) Allocator.Error!void {
    const scratch = tape.layout_scratch.?.columns.?;
    const places = scratch.cut.places.items;
    const frame = turned.frame;
    defer css_flows.turnTo(tape, frame, turned.screen);
    for (scratch.all(), 0..) |*container, m| {
        if (container.out != out or (container.outer != none and scratch.all()[container.outer].out == out)) continue;
        if (is_cut and container.mode == frame and css_columns.isInMode(turned.modes.items, tape.nodes.items(.parent), container.node, out)) continue;
        css_flows.turnTo(tape, container.mode, turned.screen);
        const n = container.node;
        const end = tape.nodes.items(.end)[n];
        const place = places[n];
        @memset(places[n + 1 .. end], .{});
        var walk: Walk = .init(tape, scale);
        try cutOne(&walk, @intCast(m));
        container.is_apart = true;
        noteHeights(&walk, out);
        try dropFloats(&walk, n + 1, end);
        noteBaselines(&walk, out);
        putDown(tape, n + 1, end, 0);
        places[n] = place;
    }
}

/// Notes whether a container inside `out`, the nearest element out of flow
/// around it, has another height than the layout gave it.
fn noteHeights(walk: *const Walk, out: u32) void {
    for (walk.scratch.all()) |*container| {
        const held = container.held orelse continue;
        const n = container.node;
        if (container.out != out or walk.isTurned(n)) continue;
        // The walk moves what is under a container in a column, but the line
        // or the row that holds one takes its height from layout.
        const is_inside = container.outer != none and walk.scratch.all()[container.outer].out == out;
        if (is_inside and !isInLine(walk, n, walk.scratch.all()[container.outer].node)) continue;
        // The other cells of its row may make a cell higher than its content,
        // and the walk has given one inside a container its new height already.
        if (walk.displayOf(n) == .table_cell or (is_inside and !walk.hasOwnHeight(n))) {
            if (@abs(held - container.laid) > tolerance) walk.scratch.is_changed = true;
            continue;
        }
        const padding = walk.layouts[n].padding;
        const now = walk.rects[n].h - padding.top - padding.bottom;
        if (!walk.hasOwnHeight(n) and @abs(@max(held, walk.leastHeight(n)) - now) > tolerance) walk.scratch.is_changed = true;
    }
}

/// Has layout put each float from element `first` up to `end` that a break took
/// over as far down as its new column starts, so that what is beside it goes
/// around it there (CSS 2.2 §9.5).
fn dropFloats(walk: *const Walk, first: u32, end: u32) Allocator.Error!void {
    const scratch = walk.scratch;
    if (scratch.is_last) return;
    for (walk.tape.rare_layouts.items) |*record| {
        const f = record.node;
        if (record.float == .none or f < first or f >= end) continue;
        const place = scratch.cut.places.items[f];
        if (!place.is_dropped) continue;
        const by = place.top + walk.marginOf(f, .top) - shiftUnder(walk, f, place) - walk.rects[f].y;
        if (by <= tolerance) continue;
        try scratch.dropFloat(walk.tape.nodes.items(.key)[f], by);
        const holder = holderOf(walk, f) orelse continue;
        const kept = &walk.paragraphs.?.kept.items[holder.paragraph];
        const drops = &kept.lines.float_drops;
        if (drops.items.len <= holder.index) try drops.appendNTimes(walk.paragraphs.?.gpa, 0, holder.index + 1 - drops.items.len);
        drops.items[holder.index] += by;
        kept.limit = std.math.nan(f32);
    }
}

/// Has the next layout of `tape` place the floats of each paragraph anew,
/// from where the flow puts them.
fn forgetDrops(tape: *const Tape) void {
    const paragraphs = tape.paragraphScratch() orelse return;
    for (paragraphs.kept.items) |*kept| {
        if (kept.lines.float_drops.items.len == 0) continue;
        kept.lines.float_drops.clearRetainingCapacity();
        kept.laid_contents = kept.contents -% 1;
    }
}

/// How far the cut moved what comes after float `f` where the column starts
/// that `f` went over to.
fn shiftUnder(walk: *const Walk, f: u32, place: Place) f32 {
    const cut = walk.cutOf();
    const flow = walk.scratch.all()[place.flow].node;
    for (cut.pieces.items) |piece| {
        // The rest of the lines around it.
        if (piece.flow == place.flow and piece.column == place.first and piece.node < f and walk.ends[piece.node] > f) return piece.by.y;
    }
    var n = walk.ends[f];
    while (n < walk.ends[flow]) : (n += 1) {
        const at = cut.places.items[n];
        if (!at.isSet() or at.flow != place.flow or walk.isOut(n) or walk.floatOf(n) != .none) {
            n = walk.ends[n] - 1;
            continue;
        }
        if (at.first > place.first) break;
        if (at.first == place.first) return at.top - walk.rects[n].y;
        for (cut.pieces.items) |piece| {
            if (piece.node == n and piece.column == place.first) return piece.by.y;
        }
    }
    return 0;
}

/// The paragraph whose lines hold float `f`, and which of its floats that is.
fn holderOf(walk: *const Walk, f: u32) ?struct { paragraph: u32, index: usize } {
    var at = f;
    while (at != 0) {
        at = walk.parents[at];
        const p = walk.paragraphOf(at) orelse continue;
        const kept = &walk.paragraphs.?.kept.items[p];
        const i = std.mem.findScalar(u32, kept.floats.items, f - at) orelse return null;
        const letter = &kept.typographic;
        return .{ .paragraph = p, .index = i + @intFromBool(letter.isLetterFloating() and i >= letter.letter_float) };
    }
    return null;
}

/// Finds where the columns put the baselines of each container inside `out`
/// that something aligns by them: the highest of the first ones and the lowest
/// of the last ones in its columns (css-align-3 §9.1).
fn noteBaselines(walk: *const Walk, out: u32) void {
    if (walk.paragraphs == null) return;
    for (walk.scratch.all()) |*container| {
        if (!container.is_aligned or container.out != out or walk.isTurned(container.node)) continue;
        const found = if (container.columns.items.len > 1) baselinesIn(walk, container) else null;
        const had = container.baselines;
        container.baselines = found;
        const is_same = if (found) |now| had != null and @abs(now[0] - had.?[0]) <= tolerance and @abs(now[1] - had.?[1]) <= tolerance else had == null;
        if (!is_same) walk.scratch.is_changed = true;
    }
}

/// The highest first and the lowest last baseline of the columns of
/// `container`, from the top of its content box, or null where it has none.
fn baselinesIn(walk: *const Walk, container: *Container) ?[2]f32 {
    const all = walk.scratch.all();
    const places = walk.cutOf().places.items;
    const around = places[container.node].flow;
    for (container.columns.items) |*column| column.baselines = @splat(.{});
    // A paragraph may hold its lines in columns of its own.
    var n = container.node;
    while (n < walk.ends[container.node]) : (n += 1) {
        if (n != container.node and (walk.isOut(n) or walk.floatOf(n) != .none)) {
            n = walk.ends[n] - 1;
            continue;
        }
        const lines = &walk.paragraphs.?.kept.items[walk.paragraphOf(n) orelse continue].lines;
        const of = stackedAround(walk, n, container.node);
        for (lines.lines.items, 0..) |line, i| {
            var y = walk.contentTop(n) + (line.top + line.baseline) / walk.scale;
            var flow = places[n].flow;
            var k = places[n].first;
            for (walk.cutOf().pieces.items) |piece| {
                if (piece.node != n or i < piece.first or i >= piece.end) continue;
                flow = piece.flow;
                k = piece.column;
                y += piece.by.y;
                break;
            } else {
                // One in no columns stands where the layout put it.
                if (places[n].isSet()) y += places[n].top - walk.rects[n].y;
                y += walk.fallOf(n);
            }
            // Out of the columns that hold the line to those around these.
            var own = k;
            while (flow != around and flow != none) {
                own = k;
                const row = all[flow].rows.items[all[flow].columns.items[k].row];
                y += row.y - all[flow].columns.items[k].start;
                k = row.outer;
                flow = places[all[flow].node].flow;
            }
            y -= container.rows.items[0].y;
            const baselines = &container.columns.items[own].baselines;
            const first = &baselines[0];
            const last = &baselines[1];
            if (first.of == none) first.* = .{ .y = y, .of = of } else if (first.of == of) first.y = @min(first.y, y);
            last.* = .{ .y = if (last.of == of) @max(last.y, y) else y, .of = of };
        }
        n = walk.ends[n] - 1;
    }
    var found: ?[2]f32 = null;
    for (container.columns.items) |column| {
        const first, const last = column.baselines;
        if (first.of == none) continue;
        found = if (found) |had| .{ @min(had[0], first.y), @max(had[1], last.y) } else .{ first.y, last.y };
    }
    return found;
}

/// The outermost box around `n` inside `around`, or `n` itself, that only block
/// containers hold there, so that it stands over or under what is beside it.
fn stackedAround(walk: *const Walk, n: u32, around: u32) u32 {
    var found = n;
    var at = n;
    while (at != around) : (at = walk.parents[at]) {
        if (!walk.isBlockContainer(walk.displayOf(at)) or walk.isGrid(at)) found = at;
    }
    return found;
}

/// Whether layout alone places what goes on beside or under `n` inside
/// `around`: a line of text or of a flex container or a row of a grid or a
/// table holds it, a float, or a box that no break goes through. CSS makes a
/// table around a cell or a caption that has none (CSS 2.2 §17.2.1).
fn isInLine(walk: *const Walk, n: u32, around: u32) bool {
    if (walk.recordOf(n)) |record| if (walk.isAtomic(n, record)) return true;
    var at = n;
    while (at != around) {
        if (walk.displayOf(at).isTablePart()) return true;
        if (walk.floatOf(at) != .none) return true;
        at = walk.parents[at];
        if (!walk.isBlockContainer(walk.displayOf(at)) or walk.isGrid(at)) return true;
        if (at != around and walk.isMonolithic(at)) return true;
    }
    return false;
}

/// Gives the elements of `tape` from `first` up to `end` the edges that the
/// walk found for them.
/// `by` further down, which is what a relative position moves them by.
fn putDown(tape: *Tape, first: u32, end: u32, by: f32) void {
    const places = tape.layout_scratch.?.columns.?.cut.places.items;
    for (places[first..end], tape.nodes.items(.rect)[first..end]) |place, *rect| {
        if (!place.isSet() and !place.is_line) continue;
        const top = if (place.is_line) place.over else place.top;
        rect.y = top + by;
        rect.h = place.bottom - top;
    }
}

/// How far down a relative position moved element `n`, or the box around it
/// that has a place, since the cut.
fn movedBy(tape: *const Tape, n: u32) f32 {
    const scratch = tape.layout_scratch.?.columns.?;
    const rects = tape.nodes.items(.rect);
    var at = n;
    while (true) : (at = tape.nodes.items(.parent)[at]) {
        const place = scratch.cut.places.items[at];
        if (place.isSet()) return rects[at].y - place.top;
        if (place.is_line) return rects[at].y - place.over;
        if (scratch.containerAt(at)) |m| return rects[at].y - scratch.all()[m].top;
        if (at == 0) return 0;
    }
}

/// The writing mode of the columns that hold element `around`, or null where
/// none do.
pub fn modeOfFlow(tape: *const Tape, around: ?u32) ?style.WritingMode {
    const flow = flowAround(tape, around orelse return null);
    return if (flow == none) null else tape.columnScratch().?.all()[flow].mode;
}

/// What `position.zig` knows of an element out of flow.
pub const Out = struct {
    /// The element whose box is its containing block, or null for one that no
    /// column breaks.
    around: ?u32,
    /// Whether it stands at its static position across, and down.
    is_static: [2]bool,
};

/// Cuts element `n` of `tape`, which is out of flow and placed, with what is
/// in flow inside it. It breaks across the columns that its containing block
/// is in, however far its place among its siblings is inside other columns.
/// The tape is in the flow that `modeOfFlow` says.
pub noinline fn cutOut(tape: *Tape, scale: f32, n: u32, out: Out) Allocator.Error!void {
    const scratch = tape.layout_scratch.?.columns.?;
    const places = scratch.cut.places.items;
    const end = tape.nodes.items(.end)[n];
    var noted = places[n];
    if (out.is_static[1] and Tape.generatedOf(tape.nodes.slice(), n) == .marker) {
        // It stands beside the first line of its item (css-lists-3 §3.4).
        if (position.firstTextIn(tape.positionScratch().?, tape, tape.nodes.items(.parent)[n])) |text| {
            if (places[text].flow != none) noted = .{ .flow = places[text].flow, .first = places[text].first };
        }
    }
    @memset(places[n..end], .{});
    const flow = if (out.around) |around| flowAround(tape, around) else none;
    var by: Point = .{};
    const turned = position.turnedFlows(tape);
    if (noted.flow != none) by = .{ .y = noted.bottom };
    var at = noted.flow;
    var k = noted.first;
    if (at != flow and at != none and out.is_static[1] and isAligned(tape, n)) {
        // Its container may align it to a later column than the one that the
        // container starts in.
        const all = scratch.all()[at].columns.items;
        const rect = tape.nodes.items(.rect)[n];
        const y = (if (turned) |flows| css_flows.rectBetween(rect, flows.frame, scratch.all()[at].mode, flows.screen) else rect).y + by.y;
        while (k + 1 < all.len and y > all[k].start + all[k].height - tolerance) k += 1;
    }
    // From the column where its siblings are to those of its containing
    // block, or to the view.
    while (at != flow and at != none) {
        const container = &scratch.all()[at];
        const column = container.columns.items[k];
        const row = container.rows.items[column.row];
        const step: Point = .{ .x = @as(f32, @floatFromInt(k - row.first)) * (container.width + container.gap), .y = row.y - column.start };
        const moved = if (turned) |flows| css_flows.vectorBetween(step, container.mode, flows.frame) else step;
        by.x += moved.x;
        by.y += moved.y;
        k = row.outer;
        at = places[container.node].flow;
    }
    if (!out.is_static[0]) by.x = 0;
    if (!out.is_static[1]) by.y = 0;
    if (by.x != 0 or by.y != 0) for (tape.nodes.items(.rect)[n..end]) |*rect| {
        rect.x += by.x;
        rect.y += by.y;
    };
    if (flow == none) if (turned) |flows| return cutTurned(flows, tape, scale, n, false);
    var walk: Walk = .init(tape, scale);
    if (flow == none) {
        for (scratch.all(), 0..) |*container, m| {
            if (container.out == n and (container.outer == none or scratch.all()[container.outer].out != n)) try cutOne(&walk, @intCast(m));
        }
        try dropFloats(&walk, n, end);
        noteBaselines(&walk, n);
        putDown(tape, n, end, 0);
    } else {
        // It breaks where it stands with its containing block not moved.
        const moved = movedBy(tape, out.around.?);
        for (tape.nodes.items(.rect)[n..end]) |*rect| rect.y -= moved;
        walk.state.flow = flow;
        var shown: [max_nesting]u32 = undefined;
        var outer = flow;
        for (&shown) |*count| {
            if (outer == none) break;
            count.* = shownIn(&scratch.all()[outer]);
            outer = scratch.all()[outer].outer;
        }
        try cutAcross(&walk, n, out.around.?, flow);
        if (clipAround(tape, out.around.?, flow)) |last| hidePast(scratch.all(), flow, last, &shown);
        putDown(tape, n, end, moved);
        if (turned) |flows| try cutTurned(flows, tape, scale, n, true);
    }
    noteHeights(&walk, n);
}

/// Whether the static position of element `n` is where a flex or a grid
/// container aligns it.
fn isAligned(tape: *const Tape, n: u32) bool {
    const parent = tape.nodes.items(.parent)[n];
    const i = tape.columnScratch().?.records.items[parent];
    if (i == none) return true;
    return !tape.rare_layouts.items[i].display.isBlockContainer() or std.sort.binarySearch(Tape.Grid, tape.grids.items, parent, orderGrid) != null;
}

/// The container whose flow element `n` is in, or `none`.
fn flowAround(tape: *const Tape, n: u32) u32 {
    return placeOf(tape, n).flow;
}

/// Whether element `n` hides what goes past its bottom edge.
fn clipsDown(tape: *const Tape, n: u32) bool {
    return if (tape.clipOf(n)) |i| !tape.clips.items[i].edge.is_open_down else false;
}

/// The last column of the nearest box that clips element `n` down, or `n`
/// itself, in the columns of container `flow`. Null where none does.
fn clipAround(tape: *const Tape, n: u32, flow: u32) ?u32 {
    const scratch = tape.layout_scratch.?.columns.?;
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (at != scratch.all()[flow].node) : (at = parents[at]) {
        const place = scratch.cut.places.items[at];
        if (place.isSet() and place.flow == flow and clipsDown(tape, at)) return place.last;
        if (at == 0) return null;
    }
    return null;
}

/// How many columns of `container` there are up to the last one that shows
/// something.
fn shownIn(container: *const Container) u32 {
    const all = container.columns.items;
    var count = all.len;
    while (count > 1 and all[count - 1].is_hidden) count -= 1;
    return @intCast(count);
}

/// Hides the columns of `container` from `k` on, which hold what a clip cuts
/// off.
fn hideFrom(container: *Container, k: u32) void {
    const all = container.columns.items;
    for (all[@min(k, all.len)..]) |*column| column.is_hidden = true;
}

/// Hides what an element opened past column `last` of container `flow`, where a
/// box around it clips it, and the columns around that hold no other. `shown`
/// counts the columns of each container that showed something, from `flow` outward.
fn hidePast(all: []Container, flow: u32, last: u32, shown: *const [max_nesting]u32) void {
    var at = flow;
    var k = last;
    for (shown) |count| {
        const container = &all[at];
        hideFrom(container, @max(count, k + 1));
        if (container.outer == none) return;
        k = container.rows.items[container.columns.items[shownIn(container) - 1].row].outer;
        at = container.outer;
    }
}

/// The most containers around each other whose columns an element out of flow
/// goes on through.
const max_nesting = 16;

/// Places element `n`, which is out of flow, in the flow of container `flow`,
/// whose columns are settled and hold its containing block, `around`.
fn cutAcross(walk: *Walk, n: u32, around: u32, flow: u32) Allocator.Error!void {
    const cut = walk.cutOf();
    const all = walk.scratch.all();
    var states: [max_nesting]State = undefined;
    var marks: [max_nesting][2]usize = undefined;
    var depth: usize = 0;
    var at = flow;
    while (at != none and depth < max_nesting) : (depth += 1) {
        const c = &all[at];
        for (c.plan.items) |*plan| plan.phase = .settled;
        states[depth] = .{ .flow = at, .is_whole = false };
        if (depth != 0) states[depth - 1].outer = &states[depth];
        // The last columns are as high as they may be, however little is in
        // flow in them.
        const plan = &c.plan.items[c.rows.items.len - 1];
        if (plan.is_filled and plan.height < inf) {
            const last = &c.columns.items[c.columns.items.len - 1];
            last.height = @max(last.height, plan.height);
            last.room = last.height;
        }
        marks[depth] = .{ c.columns.items.len, c.rows.items.len };
        at = cut.places.items[c.node].flow;
    }
    states[0].orphans, states[0].widows = leastLines(walk, n);
    walk.out_of_flow = n;
    const c = &all[flow];
    const r = rowUnder(walk, c, flow, around);
    const row = c.rows.items[r];
    const pieces = cut.pieces.items.len;
    const top = walk.rects[n].y;
    walk.forgetEarly(flow);
    const end = while (true) {
        walk.state = states[0];
        if (walk.fromTop(n, top, around)) |end| break end else |err| switch (err) {
            error.OutOfMemory => |oom| return oom,
            error.Again => {},
        }
        cut.pieces.shrinkRetainingCapacity(pieces);
        cut.floats.clearRetainingCapacity();
        at = flow;
        for (marks[0..depth]) |mark| {
            all[at].columns.shrinkRetainingCapacity(mark[0]);
            all[at].rows.shrinkRetainingCapacity(mark[1]);
            at = cut.places.items[all[at].node].flow;
        }
    };
    cut.floats.clearRetainingCapacity();
    // Balanced columns are as high as it takes for what is out of flow to
    // end in one of them.
    const is_last = r + 1 == marks[0][1];
    if (is_last and c.declared.column_fill != .balance) return growFilled(walk, flow, if (depth > 1) marks[1][1] - 1 else 0, end.bottom);
    if (is_last and c.columns.items.len - row.first <= c.count) {
        if (walk.state.tallest > row.height + tolerance and row.height + tolerance < row.limit) growTo(walk, c, r, walk.state.tallest);
        return;
    }
    const count: f32 = @floatFromInt(c.count);
    const first = c.columns.items[row.first];
    const past = end.bottom - first.start - count * @max(row.height, least_height);
    const step = @max(past / count, if (row.shortage < inf) @min(row.shortage, past) else 0);
    if (step <= tolerance) return;
    if (row.height + tolerance < row.limit) return growTo(walk, c, r, @max(row.height + step, (end.bottom - first.start) / count));
    if (!is_last) return;
    // The columns around that hold them to their height grow first.
    at = flow;
    for (marks[1..@max(depth, 1)]) |mark| {
        at = cut.places.items[all[at].node].flow;
        const holder = &all[at];
        if (holder.declared.column_fill != .balance) return;
        const held = holder.rows.items[mark[1] - 1];
        if (held.height + tolerance < held.limit) return growTo(walk, holder, mark[1] - 1, held.height + step);
    }
}

/// Has the last row of columns of container `flow`, which fill one after the
/// other, stand as high as they may where what is out of flow goes on past
/// the first of them, down to `bottom`. Columns around them that are balanced,
/// in whose row `outer` they are, grow until they hold it.
fn growFilled(walk: *Walk, flow: u32, outer: usize, bottom: f32) void {
    const all = walk.scratch.all();
    const c = &all[flow];
    const r = c.rows.items.len - 1;
    const row = c.rows.items[r];
    const plan = c.plan.items[r];
    if (!plan.is_filled or plan.height == inf) return;
    if (c.columns.items.len > row.first + 1 and row.height + tolerance < plan.height) return growTo(walk, c, r, plan.height);
    const around = walk.cutOf().places.items[c.node].flow;
    if (around == none) return;
    const holder = &all[around];
    const held = holder.rows.items[outer];
    if (holder.declared.column_fill != .balance or holder.columns.items.len - held.first <= holder.count) return;
    const needed = (bottom - c.columns.items[0].start) / @as(f32, @floatFromInt(c.count * holder.count));
    if (needed > held.height + tolerance and held.height + tolerance < held.limit) growTo(walk, holder, outer, needed);
}

/// The row of columns of `c`, the container `flow`, that holds what is out of
/// flow in `around`: the one that an element which spans the columns ends under
/// it, or else the last.
fn rowUnder(walk: *const Walk, c: *const Container, flow: u32, around: u32) usize {
    const last = c.rows.items.len - 1;
    const place = walk.cutOf().places.items[around];
    if (around == c.node or !place.isSet() or place.flow != flow) return last;
    const r = c.columns.items[place.last].row;
    return if (r < last and c.rows.items[r].is_apart and c.declared.column_height == null) r else last;
}

/// Has row `r` of the columns of `c` stand at least `height` high in the
/// passes that follow.
fn growTo(walk: *Walk, c: *Container, r: usize, height: f32) void {
    c.floor = height;
    c.floor_row = @intCast(r);
    walk.scratch.is_changed = true;
}

/// The least lines before and after a break that element `n` takes from what
/// is around it.
fn leastLines(walk: *const Walk, n: u32) struct { u32, u32 } {
    var at = n;
    var orphans: ?i32 = null;
    var widows: ?i32 = null;
    while (true) {
        const declared = walk.declaredOf(at);
        orphans = orphans orelse declared.orphans;
        widows = widows orelse declared.widows;
        if (at == 0) break;
        at = walk.parents[at];
    }
    return .{ @intCast(@max(orphans orelse 2, 1)), @intCast(@max(widows orelse 2, 1)) };
}

/// Cuts the content of container `m` and of those inside it, which stands in
/// no columns itself.
fn cutOne(walk: *Walk, m: u32) Allocator.Error!void {
    const n = walk.scratch.all()[m].node;
    walk.state = .{};
    walk.state.orphans, walk.state.widows = leastLines(walk, n);
    walk.scratch.all()[m].top = walk.rects[n].y;
    _ = walk.columns(m, n, walk.rects[n].y, 0, true) catch |err| switch (err) {
        error.Again => unreachable,
        error.OutOfMemory => |oom| return oom,
    };
    // The container itself stands where the layout put it.
    walk.cutOf().places.items[n] = .{};
}

/// Moves what stands in each column of `tape` from the flow to where the
/// column stands in the view, and lists the fragments of each box that is
/// broken.
pub noinline fn finish(tape: *Tape, scale: f32) Allocator.Error!void {
    const scratch = tape.layout_scratch.?.columns.?;
    const cut = &scratch.cut;
    const turned = position.turnedFlows(tape);
    // The containers go in the order of their elements, so the one around is
    // done before those inside it.
    for (scratch.all()) |*container| {
        if (turned) |flows| css_flows.turnTo(tape, container.mode, flows.screen);
        const nodes = tape.nodes.slice();
        const rect = nodes.items(.rect)[container.node];
        container.left = rect.x + nodes.items(.layout)[container.node].padding.left;
        // What a relative position moved the container by since the cut, which
        // moved what is inside it too.
        const place = cut.places.items[container.node];
        const moved = rect.y - if (place.isSet() and !container.is_apart) place.top else container.top;
        const around = if (container.is_apart and place.flow != none)
            css_flows.vectorBetween(byOf(scratch, place.flow, place.first), scratch.all()[place.flow].mode, container.mode)
        else
            null;
        for (container.columns.items, 0..) |*column, k| {
            const row = container.rows.items[column.row];
            const across = container.acrossOf(@intCast(k - row.first));
            const by = around orelse byOf(scratch, place.flow, row.outer);
            column.by = .{ .x = across + by.x, .y = row.y - column.start + by.y };
            column.at = .{ .x = container.left + column.by.x, .y = row.y + by.y + moved };
        }
    }
    if (scratch.drops.items.len != 0) forgetDrops(tape);
    cut.broken.clearRetainingCapacity();
    std.sort.pdq(Piece, cut.pieces.items, {}, isPieceBefore);
    if (turned) |flows| {
        for (std.enums.values(style.WritingMode)) |mode| {
            if (std.mem.findScalar(style.WritingMode, flows.modes.items, mode) == null) continue;
            css_flows.turnTo(tape, mode, flows.screen);
            try finishIn(true, tape, scale);
        }
        std.sort.pdq(Fragment, cut.broken.items, {}, isFragmentBefore);
    } else try finishIn(false, tape, scale);
    try repeatHeads(tape);
}

/// The mode of the columns of container `flow`, or `otherwise` for none.
fn modeOf(scratch: *const css_columns.Scratch, flow: u32, otherwise: style.WritingMode) style.WritingMode {
    return if (flow == none) otherwise else scratch.all()[flow].mode;
}

/// Turns the fragments of `tape`, which is in the flow of `frame` in a space
/// `box` large there, to the screen, and the corners of its columns to a flow
/// whose corner is that of the view.
pub noinline fn show(tape: *Tape, frame: style.WritingMode, box: geometry.Size) void {
    const scratch = tape.columnScratch() orelse return;
    const turned = position.turnedFlows(tape);
    const screen = if (turned) |flows| flows.screen else frame.sizeOf(box);
    const all = scratch.all();
    const has_vertical = for (all) |container| {
        if (container.mode.isVertical()) break true;
    } else false;
    if (!has_vertical) return;
    for (all) |container| for (container.columns.items) |*column| {
        const corner = css_flows.rectBetween(.{ .x = column.at.x, .y = column.at.y, .w = 0, .h = 0 }, container.mode, .horizontal_tb, screen);
        const at = container.mode.flowRect(corner, .{});
        column.at = .{ .x = at.x, .y = at.y };
    };
    for (scratch.cut.broken.items) |*fragment| {
        fragment.rect = css_flows.rectBetween(fragment.rect, all[fragment.flow].mode, .horizontal_tb, screen);
    }
    for (scratch.cut.repeats.items) |*repeat| {
        repeat.by = css_flows.vectorBetween(repeat.by, all[scratch.cut.places.items[repeat.node].flow].mode, .horizontal_tb);
    }
}

/// Moves the fragments and the columns that the elements of `tape` from `begin`
/// up to `end` are in by `by`, once `tape` is on screen.
pub fn move(tape: *Tape, begin: u32, end: u32, by: geometry.Point) void {
    const scratch = tape.columnScratch() orelse return;
    for (scratch.all()) |container| {
        if (container.node < begin or container.node >= end) continue;
        const along = css_flows.vectorBetween(by, .horizontal_tb, container.mode);
        for (container.columns.items) |*column| {
            column.at.x += along.x;
            column.at.y += along.y;
        }
    }
    for (scratch.cut.broken.items) |*fragment| {
        if (fragment.node < begin or fragment.node >= end) continue;
        fragment.rect.x += by.x;
        fragment.rect.y += by.y;
    }
}

/// The writing mode of the columns of container `flow`, in which `none` has
/// that of the screen.
pub fn flowMode(scratch: *const css_columns.Scratch, flow: u32) style.WritingMode {
    return modeOf(scratch, flow, .horizontal_tb);
}

fn isFragmentBefore(_: void, a: Fragment, b: Fragment) bool {
    return a.node < b.node or (a.node == b.node and a.column < b.column);
}

/// `finish` for what stands in columns of the flow that `tape` is in, which
/// are all of them where not `can_turn`, once the containers are where they
/// stand.
inline fn finishIn(comptime can_turn: bool, tape: *Tape, scale: f32) Allocator.Error!void {
    const scratch = tape.layout_scratch.?.columns.?;
    const cut = &scratch.cut;
    const gpa = scratch.gpa;
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const layouts = nodes.items(.layout);
    const ends = nodes.items(.end);
    const halves: [2]f32 = if (can_turn) layout.halvesOf(tape.layout_scratch.?.flows.?.frame) else .{ 0.5, 0.5 };
    for (cut.places.items, 0..) |place, i| {
        const n: u32 = @intCast(i);
        const rect = &rects[n];
        if (can_turn) {
            const flows = tape.layout_scratch.?.flows.?;
            const own = flows.modes.items[n];
            if (modeOf(scratch, place.flow, own) != flows.frame) {
                // Its height in its own flow keeps the fractions of a device
                // pixel that a column of another flow rounds only across.
                if (own == flows.frame) rect.* = snappedDown(rect.*, 0, scale, halves[1]);
                continue;
            }
        }
        const pieces = cut.piecesOf(n);
        // Where the content box starts in the flow, with no line moved yet.
        var from: Point = .{ .x = rect.x + layouts[n].padding.left, .y = rect.y + layouts[n].padding.top };
        if (pieces.len != 0) {
            const flow = &scratch.all()[pieces[0].flow];
            from.y = if (flow.node == n) flow.columns.items[0].start else if (place.isSet()) pieces[0].top + rect.y - place.top else from.y - pieces[0].by.y;
            if (!place.isSet()) finishLines(tape, scale, n, from);
        }
        if (!place.isSet() or place.flow == none) {
            rect.* = snappedDown(rect.*, 0, scale, halves[1]);
            if (can_turn) {
                // The box around may have another mode, whose blocks kept the
                // fractions that this one has along its lines.
                const right = snapped(rect.x + rect.w, scale, halves[0]);
                rect.x = snapped(rect.x, scale, halves[0]);
                rect.w = right - rect.x;
            }
            continue;
        }
        const columns = scratch.all()[place.flow].columns.items;
        if (place.first == place.last) {
            const by = columns[place.first].by;
            moveAcross(rect, &scratch.all()[place.flow], by.x, scale, halves[0]);
            rect.* = snappedDown(rect.*, by.y, scale, halves[1]);
        } else {
            const moved = rect.y - place.top;
            const least = if (isCloned(tape, n)) layouts[n].padding.top + layouts[n].padding.bottom + least_height else 0;
            const natural = rect.*;
            const whole = place.bottom - place.top;
            var hull: ?Rect = null;
            for (columns[place.first .. place.last + 1], place.first..) |column, k| {
                const over = if (k <= place.until) place.over else 0;
                const start = if (k == place.first) place.top else if (lowOf(tape, n, @intCast(k))) |low| low.top + @max(over - low.over, 0) else column.start + over;
                const limit = column.start + column.heightFor(n, ends) - if (k < place.until) place.under else 0;
                const end = if (k == place.last) place.bottom else @max(@min(@max(limit, start + least), place.stop), start);
                var part: Rect = .{ .x = natural.x, .y = start + moved + column.by.y, .w = natural.w, .h = @max(end - start, 0) };
                moveAcross(&part, &scratch.all()[place.flow], column.by.x, scale, halves[0]);
                part = snappedDown(part, 0, scale, halves[1]);
                try cut.broken.append(gpa, .{
                    .node = n,
                    .flow = place.flow,
                    .column = @intCast(k),
                    .rect = part,
                    .start = start,
                    .offset = 0,
                    .whole = whole,
                    .is_first = k == place.first,
                    .is_last = k == place.last,
                });
                hull = if (hull) |inside| hullOf(inside, part) else part;
            }
            const own = cut.broken.items[cut.broken.items.len - (place.last - place.first + 1) ..];
            var offset: f32 = 0;
            for (own) |*fragment| {
                fragment.offset = offset;
                offset += fragment.rect.h;
            }
            for (own) |*fragment| fragment.whole = offset;
            rect.* = hull.?;
        }
        if (pieces.len != 0) finishLines(tape, scale, n, from);
    }
}

/// Where the innermost box around `n`, or `n` itself, goes on under a float in
/// column `k` of the flow of `n`.
fn lowOf(tape: *const Tape, n: u32, k: u32) ?Low {
    const cut = &tape.columnScratch().?.cut;
    const ends = tape.nodes.items(.end);
    // A box is placed after what is in it.
    for (cut.lows.items) |low| {
        if (low.column != k or n < low.node or n >= ends[low.node]) continue;
        if (cut.places.items[low.node].flow == cut.places.items[n].flow) return low;
    }
    return null;
}

/// Moves `rect` across by `by`, from the first column of `container`. An
/// edge that layout put on the device pixel nearest to an edge of the column
/// goes on the one nearest to where that edge goes. `half` is what
/// `layout.halvesOf` adds to an edge across.
fn moveAcross(rect: *Rect, container: *const Container, by: f32, scale: f32, half: f32) void {
    const left = container.left;
    const right = left + container.width;
    const from = if (rect.x == snapped(left, scale, half)) left else rect.x;
    const to = if (rect.x + rect.w == snapped(right, scale, half)) right else rect.x + rect.w;
    rect.x = snapped(from + by, scale, half);
    rect.w = snapped(to + by, scale, half) - rect.x;
}

/// `rect`, which `moveAcross` put in the column that stands `by` from the first
/// of `container`, with each edge that is one of the column's where that is. It
/// rounds down to 1/64 of a pixel, as browsers do, so that an edge that a third
/// of a width puts at half a pixel does not round away from the boxes beside it.
pub fn exactAcross(rect: Rect, container: *const Container, by: f32, scale: f32, mode: style.WritingMode) Rect {
    const left = @floor((container.left + by) * 64) / 64;
    const right = left + container.width;
    const half = layout.halvesOf(mode)[0];
    const from = if (rect.x == snapped(left, scale, half)) left else rect.x;
    const to = if (rect.x + rect.w == snapped(right, scale, half)) right else rect.x + rect.w;
    return .{ .x = from, .y = rect.y, .w = to - from, .h = rect.h };
}

/// `rect` moved down by `by`, with its edges on the nearest device pixels. `half`
/// is what `layout.halvesOf` adds to an edge down.
fn snappedDown(rect: Rect, by: f32, scale: f32, half: f32) Rect {
    const top = snapped(rect.y + by, scale, half);
    return .{ .x = rect.x, .y = top, .w = rect.w, .h = snapped(rect.y + by + rect.h, scale, half) - top };
}

/// `value` at the nearest device pixel, as layout rounds an edge along an axis to
/// which `layout.halvesOf` adds `half`.
fn snapped(value: f32, scale: f32, half: f32) f32 {
    return @floor(value * scale + half) / scale;
}

/// Whether section `n` of a table, `height` high, stands in each column that
/// the table goes through, the first of which is `room` high: no break may go
/// through it, and it takes a quarter of the column at most (css-tables-3
/// §repeated-headers).
fn isRepeated(tape: *const Tape, n: u32, height: f32, room: f32) bool {
    const i = tape.columnScratch().?.records.items[n];
    if (i == none) return false;
    const declared = tape.lengthsOf(&tape.rare_layouts.items[i]) orelse return false;
    return declared.columns.break_inside == .avoid and height > 0 and height <= room / 4;
}

/// Whether each fragment of element `n` has the edges of a box of its own
/// (css-break-3 §5.4).
pub fn isCloned(tape: *const Tape, n: u32) bool {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return false;
    const lengths = tape.lengthsOf(&tape.rare_layouts.items[found]) orelse return false;
    return lengths.columns.box_decoration_break == .clone;
}

fn orderRareLayout(n: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(n, record.node);
}

/// Notes where the headers and the footers of tables stand again.
noinline fn repeatHeads(tape: *Tape) Allocator.Error!void {
    const scratch = tape.columnScratch().?;
    const cut = &scratch.cut;
    const parents = tape.nodes.items(.parent);
    const ends = tape.nodes.items(.end);
    cut.repeats.clearRetainingCapacity();
    for (tape.rare_layouts.items) |*record| {
        if (record.display != .table_header_group and record.display != .table_footer_group) continue;
        const n = record.node;
        const table = parents[n];
        // Beside boxes that no table holds, it stands in one of its own.
        const holder = scratch.records.items[table];
        if (holder == none or !tape.rare_layouts.items[holder].display.isTable()) continue;
        const own = cut.places.items[n];
        const whole = cut.places.items[table];
        if (!own.isSet() or !whole.isSet() or own.flow == none or own.flow != whole.flow or own.first != own.last) continue;
        const columns = scratch.all()[own.flow].columns.items;
        const height = own.bottom - own.top;
        if (!isRepeated(tape, n, height, columns[whole.first].room)) continue;
        // The columns of the rows between the two.
        var rows: ?[2]u32 = null;
        var room: [2]f32 = undefined;
        var c = table + 1;
        while (c < ends[table]) : (c = ends[c]) {
            const place = cut.places.items[c];
            if (!place.isSet() or place.flow != own.flow) continue;
            const at = scratch.records.items[c];
            if (at != none) switch (tape.rare_layouts.items[at].display) {
                .table_header_group, .table_footer_group, .table_caption => continue,
                else => {},
            };
            rows = if (rows) |known| .{ @min(known[0], place.first), @max(known[1], place.last) } else .{ place.first, place.last };
            room = .{ place.over, place.under };
        }
        const range = rows orelse continue;
        const is_header = record.display == .table_header_group;
        const spacing = TableValues.of(tape, table).rowSpacing();
        for (if (is_header) own.first + 1 else range[0]..if (is_header) range[1] + 1 else @min(range[1] + 1, own.first)) |k| {
            const column = &columns[k];
            const top = if (is_header) column.start + room[0] - height - spacing else @min(column.start + column.heightFor(n, ends) - room[1], column.stop) + spacing;
            const by = columns[own.first].by;
            try cut.repeats.append(scratch.gpa, .{ .node = n, .by = .{ .x = column.by.x - by.x, .y = top + column.by.y - own.top - by.y } });
        }
    }
}

/// How the borders of a table lie, which takes what it does not declare from
/// the elements around it (css-tables-3 §3.4).
pub const TableValues = struct {
    collapse: style.BorderCollapse = .separate,
    spacing: style.BorderSpacing = .{},

    /// Those of table `n`.
    pub fn of(tape: *const Tape, n: u32) TableValues {
        const parents = tape.nodes.items(.parent);
        var collapse: ?style.BorderCollapse = null;
        var spacing: ?style.BorderSpacing = null;
        var at = n;
        while (true) : (at = parents[at]) {
            const record = position.rareLayoutOf(tape, at);
            if (collapse == null and record.table.has_border_collapse) collapse = record.table.border_collapse;
            if (spacing == null and record.table.has_border_spacing) spacing = record.border_spacing;
            if (at == 0) break;
        }
        return .{ .collapse = collapse orelse .separate, .spacing = spacing orelse .{} };
    }

    /// The space between two rows.
    pub fn rowSpacing(values: TableValues) f32 {
        return if (values.collapse == .collapse) 0 else @max(values.spacing.vertical, 0);
    }

    /// The space between two columns.
    pub fn columnSpacing(values: TableValues) f32 {
        return if (values.collapse == .collapse) 0 else @max(values.spacing.horizontal, 0);
    }
};

fn isPieceBefore(_: void, a: Piece, b: Piece) bool {
    return a.node < b.node or (a.node == b.node and (a.first < b.first or (a.first == b.first and a.column < b.column)));
}

/// How far what stands in column `k` of container `flow` moves to the view.
fn byOf(scratch: *const css_columns.Scratch, flow: u32, k: u32) Point {
    if (flow == none) return .{};
    return scratch.all()[flow].columns.items[k].by;
}

/// Turns the pieces of the lines of element `n` into how far they stand from
/// where paint puts them, which is from the corner of the rectangle around
/// all of them, where the layout had its content box start at `from`, and
/// puts what is on the lines there.
fn finishLines(tape: *Tape, scale: f32, n: u32, from: Point) void {
    const scratch = tape.layout_scratch.?.columns.?;
    const cut = &scratch.cut;
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const padding = nodes.items(.layout)[n].padding;
    const corner: Point = .{ .x = rects[n].x + padding.left, .y = rects[n].y + padding.top };
    const range = std.sort.equalRange(Piece, cut.pieces.items, n, orderPiece);
    const pieces = cut.pieces.items[range[0]..range[1]];
    for (pieces) |*piece| {
        const by = byOf(scratch, piece.flow, piece.column);
        piece.by = .{ .x = from.x + by.x - corner.x, .y = from.y + piece.by.y + by.y - corner.y };
    }
    const paragraphs = tape.paragraphScratch() orelse return;
    if (nodes.items(.kind)[n] != .box) return;
    const p = paragraphs.paragraphOfNode(n) orelse return;
    const kept = &paragraphs.kept.items[p];
    const all = kept.lines.lines.items;
    const placed = kept.placed.items;
    const ends = nodes.items(.end);
    var i = n + 1;
    while (i < ends[n]) : (i += 1) {
        const place = cut.places.items[i];
        // A block or a float among the lines has lines of its own.
        if (place.isSet()) i = ends[i] - 1;
        if (!place.is_line) continue;
        const at = i - n - 1;
        const own = if (at < placed.len) placed[at] else Rect{};
        // What a relative position moved it by.
        const moved: Point = .{ .x = rects[i].x - from.x - own.x, .y = rects[i].y - place.over };
        var hull: ?Rect = null;
        for (pieces) |piece| {
            if (piece.end == piece.first or (own.w == 0 and own.h == 0)) continue;
            const top = all[piece.first].top / scale;
            const bottom = (all[piece.end - 1].top + all[piece.end - 1].height) / scale;
            const y = @max(own.y, top);
            const end = @min(own.y + own.h, bottom);
            if (end - y <= tolerance) continue;
            const part: Rect = .{ .x = corner.x + own.x + piece.by.x + moved.x, .y = corner.y + y + piece.by.y + moved.y, .w = own.w, .h = end - y };
            hull = if (hull) |inside| hullOf(inside, part) else part;
        }
        rects[i] = hull orelse .{ .x = corner.x + own.x + pieces[0].by.x + moved.x, .y = corner.y + own.y + pieces[0].by.y + moved.y, .w = own.w, .h = own.h };
    }
}

/// Whether something of element `n` stands in column `spot`.
pub fn isIn(tape: *const Tape, n: u32, spot: Spot) bool {
    const place = placeOf(tape, n);
    if (place.flow == none) return true;
    for (place.first..place.last + 1) |k| if (spot.holds(tape.columnScratch().?, place.flow, @intCast(k))) return true;
    return false;
}

/// Whether paint shows what is in `rect` now, which stands in one column:
/// inside the plane of a fragment it shows one column alone.
pub fn isShown(tape: *const Tape, rect: Rect) bool {
    const columns = tape.columnScratch() orelse return true;
    const spot = columns.cut.shown orelse return true;
    const container = &columns.all()[spot.flow];
    const column = container.columns.items[spot.column];
    const inside = container.mode.flowRect(rect, .{});
    const x = inside.x + inside.w / 2 - column.at.x;
    const y = inside.y + inside.h / 2 - column.at.y;
    return x >= 0 and x <= container.width and y >= 0 and y <= column.height;
}

/// The fragment of element `n` in column `spot`, or null where the element is
/// not broken.
pub fn fragmentIn(tape: *const Tape, n: u32, spot: Spot) ?Rect {
    const columns = tape.columnScratch().?;
    for (columns.cut.fragmentsOf(n)) |fragment| if (spot.holds(columns, fragment.flow, fragment.column)) return fragment.rect;
    return null;
}

/// Whether `point`, in the coordinates of `tape`, is on element `n` in one of
/// the columns it stands in, or on a line of one that is an inline box. With
/// `spot`, only what stands in that column is there.
pub noinline fn isOn(tape: *const Tape, n: u32, point: Point, scale: f32, spot: ?Spot) bool {
    if (isOnPart(tape, n, point, scale, spot)) return true;
    if (spot != null) return false;
    for (tape.columnScratch().?.cut.repeats.items) |repeat| {
        if (!isRepeatedWith(tape, n, repeat.node)) continue;
        if (isOnPart(tape, n, .{ .x = point.x - repeat.by.x, .y = point.y - repeat.by.y }, scale, null)) return true;
    }
    return false;
}

/// Whether section `head` of a table holds element `n` with the boxes that
/// contain it.
pub fn isRepeatedWith(tape: *const Tape, n: u32, head: u32) bool {
    if (n < head or n >= tape.nodes.items(.end)[head]) return false;
    const positions = tape.positionScratch() orelse return true;
    var at = n;
    while (at > head) {
        const declared = positions.positionOf(at);
        at = if (declared.isOutOfFlow()) position.containerPastSpans(positions, tape, at, declared) orelse return false else tape.nodes.items(.parent)[at];
    }
    return at == head;
}

fn isOnPart(tape: *const Tape, n: u32, point: Point, scale: f32, spot: ?Spot) bool {
    const columns = tape.columnScratch().?;
    const cut = &columns.cut;
    const rects = tape.nodes.items(.rect);
    const broken = cut.fragmentsOf(n);
    if (broken.len != 0) {
        for (broken) |fragment| {
            if (spot) |shown| if (!shown.holds(columns, fragment.flow, fragment.column)) continue;
            if (holds(fragment.rect, point)) return true;
        }
        return false;
    }
    if (spot) |shown| if (!isIn(tape, n, shown)) return false;
    const paragraphs = tape.paragraphScratch() orelse return holds(rects[n], point);
    const lines = paragraphs.fragmentsOf(tape, n) orelse return holds(rects[n], point);
    const flow: css_flows.Lines = .of(tape, lines.paragraph);
    const origin = position.lineOrigin(tape, lines.paragraph, lines.inset, n);
    for (lines.all) |fragment| {
        if (fragment.box != lines.box) continue;
        const piece = pieceOf(tape, lines.paragraph, fragment, scale);
        if (spot) |shown| if (piece) |held| if (!shown.holds(columns, placeOf(tape, n).flow, held.column)) continue;
        const by: Point = if (piece) |held| flow.vectorToTape(held.by) else .{};
        const corner: Point = .{ .x = origin.x + by.x, .y = origin.y + by.y };
        if (holds(inline_layout.Fragments.rectIn(flow, fragment, corner, lines.at, scale), point)) return true;
    }
    return false;
}

fn holds(rect: Rect, point: Point) bool {
    return point.x >= rect.x and point.x < rect.x + rect.w and point.y >= rect.y and point.y < rect.y + rect.h;
}

/// The part of the lines of paragraph `n` of `tape` that holds the line of
/// `fragment`, as `pieceAround` finds it.
pub fn pieceOf(tape: *const Tape, n: u32, fragment: inline_layout.Fragment, scale: f32) ?*const Piece {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const kept = &paragraphs.kept.items[paragraphs.paragraphOfNode(n) orelse return null];
    return pieceAround(tape, n, kept.inset.y + kept.middleOf(fragment) / scale, scale);
}

/// The part of the lines of element `n` of `tape` that holds the line at `y`,
/// which its corner puts that far below it. Null where every line stands
/// where the corner puts it.
pub fn pieceAround(tape: *const Tape, n: u32, y: f32, scale: f32) ?*const Piece {
    const columns = tape.columnScratch() orelse return null;
    const pieces = columns.cut.piecesOf(n);
    if (pieces.len == 0) return null;
    const paragraphs = tape.paragraphScratch() orelse return null;
    const kept = &paragraphs.kept.items[paragraphs.paragraphOfNode(n) orelse return null];
    const line = std.sort.upperBound(inline_layout.Line, kept.lines.lines.items, (y - kept.inset.y) * scale, orderLine);
    for (pieces) |*piece| if (line < piece.end) return piece;
    return &pieces[pieces.len - 1];
}

fn orderLine(y: f32, line: inline_layout.Line) std.math.Order {
    return std.math.order(y, line.top + line.height);
}

fn hullOf(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

const testing = std.testing;

/// A box of a test's tree, with those inside it.
const Tree = struct {
    box: style.Box,
    of: []const Tree = &.{},

    /// A block container with `lengths` that holds `of`.
    fn block(box: style.Box, lengths: *const style.Lengths, of: []const Tree) Tree {
        var own = box;
        own.display = .block;
        own.lengths = lengths;
        return .{ .box = own, .of = of };
    }

    /// A block `height` high.
    fn high(height: f32) Tree {
        return .{ .box = .{ .display = .block, .height = .{ .fixed = height } } };
    }

    /// A block `height` high that no break may go through.
    fn kept(height: f32) Tree {
        return .block(.{ .height = .{ .fixed = height } }, &.{ .columns = .{ .break_inside = .avoid } }, &.{});
    }

    /// A block `height` high that scrolls, which nothing breaks.
    fn whole(height: f32) Tree {
        return .{ .box = .{ .display = .block, .scroll = .vertical, .height = .{ .fixed = height } } };
    }

    fn append(tree: Tree, tape: *Tape, parent: ?u32) Allocator.Error!void {
        const gpa = testing.allocator;
        const n: u32 = @intCast(tape.nodes.len);
        try tape.nodes.append(gpa, .{
            .kind = .box,
            .parent = parent orelse n,
            .end = n + 1,
            .key = @fromBackingInt(n),
            .layout = .{
                .direction = tree.box.direction,
                .align_main = tree.box.align_main,
                .align_cross = tree.box.align_cross,
                .width = tree.box.width,
                .height = tree.box.height,
                .padding = tree.box.insets(),
                .gap = tree.box.gap,
                .scroll = tree.box.scroll,
            },
            .paint = .{
                .background = tree.box.background,
                .border_color = tree.box.border.color,
                .border_widths = tree.box.border.widths,
                .radius = tree.box.radius,
            },
            .payload = 0,
            .rect = .{},
        });
        if (tree.box.hasRareLayout()) try tape.appendRareLayout(gpa, .init(n, tree.box), tree.box.lengths);
        if (tree.box.isGrid()) try tape.grids.append(gpa, .init(n, tree.box));
        if (tree.box.isPositioned()) try tape.appendPosition(gpa, .init(n, tree.box));
        if (tree.box.isClip()) {
            try tape.clips.ensureUnusedCapacity(gpa, 1);
            tape.appendClipAssumeCapacity(n, @fromBackingInt(n), Tape.Clip.none, tree.box.scroll);
        }
        for (tree.of) |child| try child.append(tape, n);
        tape.nodes.items(.end)[n] = @intCast(tape.nodes.len);
    }
};

fn noLeaf(_: void, _: Tape.Node, _: ?f32) Allocator.Error!geometry.Size {
    unreachable;
}

fn layOut(tape: *Tape) Allocator.Error!void {
    _ = try layout.run(Allocator.Error, tape, .{ .width = 200, .height = 400, .scale = 1 }, {}, noLeaf);
}

/// Lays `tree` out, 200 pixels wide, and compares where each element after
/// the first stands: `x`, `y`, `w` and `h` of each of its fragments.
fn expectCut(expected: []const []const [4]f32, tree: Tree) !void {
    var tape: Tape = .{};
    defer tape.deinit(testing.allocator);
    var root = tree;
    root.box.width = .{ .fixed = 200 };
    try root.append(&tape, null);
    try layOut(&tape);
    try testing.expectEqual(expected.len, tape.nodes.len - 1);
    const cut = &tape.layout_scratch.?.columns.?.cut;
    for (expected, 1..) |parts, n| {
        const fragments = cut.fragmentsOf(@intCast(n));
        errdefer for (fragments) |fragment| std.debug.print("element {d}: {any}\n", .{ n, fragment.rect });
        if (fragments.len == 0) {
            try testing.expectEqual(1, parts.len);
            try testing.expectEqual(parts[0], partsOf(tape.nodes.items(.rect)[n]));
            continue;
        }
        try testing.expectEqual(parts.len, fragments.len);
        for (parts, fragments) |part, fragment| try testing.expectEqual(part, partsOf(fragment.rect));
    }
}

fn partsOf(rect: Rect) [4]f32 {
    return .{ rect.x, rect.y, rect.w, rect.h };
}

const two: style.Lengths = .{ .columns = .{ .column_count = 2 } };
const two_filled: style.Lengths = .{ .columns = .{ .column_count = 2, .column_fill = .auto } };
const spanning: style.Lengths = .{ .columns = .{ .column_span = .all } };

test "columns share the content out evenly, css-multicol-1 §7.1" {
    try expectCut(&.{&.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 50 } }}, .block(.{}, &two, &.{.high(100)}));
    try expectCut(&.{ &.{.{ 0, 0, 100, 60 }}, &.{.{ 100, 0, 100, 40 }} }, .block(.{}, &two, &.{ .kept(60), .kept(40) }));
}

test "a column fills before the next under column-fill: auto, and more columns than there are go past the end" {
    try expectCut(&.{&.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 20 } }}, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{.high(100)}));
    try expectCut(&.{&.{ .{ 0, 0, 100, 40 }, .{ 100, 0, 100, 40 }, .{ 200, 0, 100, 20 } }}, .block(.{ .height = .{ .fixed = 40 } }, &two_filled, &.{.high(100)}));
}

test "a box that a short row has no column for leaves the row and goes on in the next, and the boxes around it go through all of the row, css-multicol-1 §8.2" {
    // The second line of the flexbox finds the row that the first opened.
    const flexbox: Tree = .{ .box = .{ .direction = .column, .wrap = .wrap, .height = .{ .fixed = 250 } }, .of = &.{ narrow(50), narrowKept(200), narrow(50), narrowKept(200) } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{ .{ 0, 50, 100, 50 }, .{ 100, 0, 100, 100 } },
        &.{ .{ 0, 50, 50, 50 }, .{ 50, 50, 50, 50 }, .{ 100, 0, 50, 100 }, .{ 150, 0, 50, 50 } },
        &.{.{ 0, 50, 25, 50 }},
        &.{ .{ 100, 0, 25, 100 }, .{ 150, 0, 25, 100 } },
        &.{.{ 25, 50, 25, 50 }},
        &.{ .{ 125, 0, 25, 100 }, .{ 175, 0, 25, 100 } },
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{ .high(50), .block(.{}, &two_filled, &.{flexbox}) }));
}

fn narrow(height: f32) Tree {
    return .block(.{ .width = .{ .fixed = 25 }, .height = .{ .fixed = height } }, &.{}, &.{});
}

fn narrowKept(height: f32) Tree {
    return .block(.{ .width = .{ .fixed = 25 }, .height = .{ .fixed = height } }, &.{ .columns = .{ .break_inside = .avoid } }, &.{});
}

const two_lanes: css_grid.Template = .{
    .columns = &.{.{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .track = .fixed(50) }} } }},
    .lanes = .{},
};
const first_lane: css_grid.Placement = .at(1);
const second_lane: css_grid.Placement = .at(2);
const both_lanes: css_grid.Placement = .lines(1, 3);

/// `tree` in the lanes that `placement` names.
fn inLane(placement: *const css_grid.Placement, tree: Tree) Tree {
    var own = tree;
    own.box.grid_column = placement;
    return own;
}

/// Compares where the box of `two_lanes` goes, and each box in it, where it
/// holds `of` in two columns 100 high.
fn expectLanesCut(expected: []const []const [4]f32, of: []const Tree) !void {
    const box: Tree = .{ .box = .{ .display = .block, .grid = &two_lanes }, .of = of };
    try expectCut(expected, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{box}));
}

test "each lane breaks by itself, and what a break has an item grow by pushes the items under it, css-grid-3 §7.1" {
    const broken: Tree = .block(.{}, &.{}, &.{ .kept(80), .kept(30) });
    try expectLanesCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 100 }, .{ 100, 0, 50, 30 } },
        &.{.{ 0, 0, 50, 80 }},
        &.{.{ 100, 0, 50, 30 }},
        &.{ .{ 50, 0, 50, 100 }, .{ 150, 0, 50, 10 } },
        &.{.{ 100, 30, 50, 20 }},
        &.{.{ 150, 10, 50, 20 }},
    }, &.{ inLane(&first_lane, broken), inLane(&second_lane, .high(110)), inLane(&first_lane, .high(20)), inLane(&second_lane, .high(20)) });
}

test "a subgrid of rows in a lane that stacks down has none to take, and pushes the items under it, css-grid-3 §7.1" {
    const taking: Tree = .{ .box = .{ .display = .block, .grid = &.{}, .subgrid = .{ .rows = true } }, .of = &.{ .kept(80), .kept(30) } };
    try expectLanesCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 100 }, .{ 100, 0, 50, 30 } },
        &.{.{ 0, 0, 50, 80 }},
        &.{.{ 100, 0, 50, 30 }},
        &.{.{ 100, 30, 50, 20 }},
    }, &.{ inLane(&first_lane, taking), inLane(&first_lane, .high(20)) });
}

test "a break forced before an item moves its lane alone, and one across both lanes starts under the lowest, css-grid-3 §7.1" {
    const forced: Tree = .block(.{ .height = .{ .fixed = 20 } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    try expectLanesCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 30 } },
        &.{.{ 0, 0, 50, 10 }},
        &.{.{ 50, 0, 50, 40 }},
        &.{.{ 100, 0, 50, 20 }},
        &.{.{ 100, 20, 100, 10 }},
    }, &.{ inLane(&first_lane, .high(10)), inLane(&second_lane, .high(40)), inLane(&first_lane, forced), inLane(&both_lanes, .high(10)) });
}

const first_track: css_grid.Placement = .at(1);
const second_track: css_grid.Placement = .at(2);
const both_tracks: css_grid.Placement = .lines(1, 3);

/// `tree` in the row and the column that the placements name.
fn inCell(row: *const css_grid.Placement, column: *const css_grid.Placement, tree: Tree) Tree {
    var own = tree;
    own.box.grid_row = row;
    own.box.grid_column = column;
    return own;
}

/// Compares where a grid of two columns of 50 and the rows `rows` goes, and
/// each box in it, where it holds `of` in columns 100 high.
fn expectRowsCut(expected: []const []const [4]f32, rows: []const css_grid.TrackPart, of: []const Tree) !void {
    const template: css_grid.Template = .{ .rows = rows, .columns = two_lanes.columns };
    try expectCut(expected, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.{ .box = .{ .display = .block, .grid = &template }, .of = of }}));
}

test "a break in an item makes a row of its content higher, and none that a length sizes, css-grid-2 §pagination" {
    const forced: Tree = .block(.{ .height = .{ .fixed = 30 } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    const items = [_]Tree{
        inCell(&first_track, &first_track, .block(.{}, &.{}, &.{ .high(30), forced })),
        inCell(&second_track, &first_track, .high(20)),
    };
    try expectRowsCut(&.{
        &.{.{ 0, 0, 100, 80 }},
        &.{.{ 0, 0, 50, 60 }},
        &.{.{ 0, 0, 50, 30 }},
        &.{.{ 100, 0, 50, 30 }},
        &.{.{ 0, 60, 50, 20 }},
    }, &.{ .{ .track = .fixed(60) }, .{ .track = .auto } }, &items);
    try expectRowsCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 100 }, .{ 100, 0, 50, 30 } },
        &.{.{ 0, 0, 50, 30 }},
        &.{.{ 100, 0, 50, 30 }},
        &.{.{ 100, 30, 50, 20 }},
    }, &.{ .{ .track = .auto }, .{ .track = .auto } }, &items);
}

test "the area of a box out of flow goes with a row that a break moves, css-grid-2 §9" {
    const zero: style.Length = .{ .fixed = 0 };
    const out: Tree = .{ .box = .{ .position = .absolute, .inset = &.{ .top = zero, .right = zero, .bottom = zero, .left = zero }, .grid_row = &second_track } };
    const template: css_grid.Template = .{ .rows = &.{ .{ .track = .auto }, .{ .track = .fixed(30) } }, .columns = two_lanes.columns };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 100 } },
        &.{ .{ 0, 0, 50, 100 }, .{ 100, 0, 50, 70 } },
        &.{.{ 0, 0, 50, 70 }},
        &.{.{ 100, 0, 50, 70 }},
        &.{.{ 100, 70, 100, 30 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.{ .box = .{ .display = .block, .position = .relative, .grid = &template }, .of = &.{
        inCell(&first_track, &first_track, .block(.{}, &.{}, &.{ .kept(70), .kept(70) })),
        out,
    } }}));
}

test "an item that ended above a break before its last row does not go on under it, css-break-3 §3.1" {
    const forced: Tree = .block(.{ .height = .{ .fixed = 40 } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    for ([_]f32{ 40, 70 }, [_][]const [4]f32{ &.{.{ 50, 0, 50, 80 }}, &.{ .{ 50, 0, 50, 100 }, .{ 150, 0, 50, 40 } } }) |first, expected| {
        errdefer std.debug.print("a first row of {d}\n", .{first});
        try expectRowsCut(&.{
            &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 40 } },
            expected,
            &.{.{ 100, 0, 50, 40 }},
        }, &.{ .{ .track = .fixed(first) }, .{ .track = .auto } }, &.{
            inCell(&both_tracks, &second_track, .block(.{}, &.{}, &.{})),
            inCell(&second_track, &first_track, forced),
        });
    }
}

test "a box that may not break goes to the next column, and one higher than every column goes past the end, css-break-3 §3 and §4.4" {
    try expectCut(&.{ &.{.{ 0, 0, 100, 50 }}, &.{.{ 100, 0, 100, 50 }} }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ .high(50), .kept(50) }));
    const clipping: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 120 }, .clip = true } };
    try expectCut(&.{ &.{.{ 0, 0, 100, 120 }}, &.{.{ 100, 0, 100, 10 }} }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ clipping, .high(10) }));
}

test "what goes past a column does not move the end of the box beside it, css-break-3 §3" {
    const past: Tree = .{ .box = .{ .display = .block, .scroll = .vertical, .width = .{ .fixed = 50 }, .height = .{ .fixed = 90 } } };
    const beside: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 50 } }, .of = &.{.high(120)} };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 90 }, .{ 100, 0, 100, 60 } },
        &.{.{ 0, 0, 50, 90 }},
        &.{ .{ 50, 0, 50, 60 }, .{ 150, 0, 50, 60 } },
        &.{ .{ 50, 0, 50, 60 }, .{ 150, 0, 50, 60 } },
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .row, .align_cross = .start }, .of = &.{ past, beside } }}));
}

test "no break goes through the top padding of a box, css-break-3 §4.1" {
    // One that fits in no column goes past the end of the one it starts.
    const padded: Tree = .block(.{ .padding = .{ .top = 60 } }, &.{}, &.{.high(20)});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 60 }},
        &.{.{ 100, 0, 100, 80 }},
        &.{.{ 100, 60, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{ .high(60), padded }));
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 20 } },
        &.{.{ 100, 0, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 40 } }, &two_filled, &.{padded}));
    // Browsers cut that of a grid, whose row goes on from there.
    const template: css_grid.Template = .{};
    const grid: Tree = .{ .box = .{ .grid = &template, .padding = .{ .top = 60 } }, .of = &.{.high(20)} };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 40 }, .{ 100, 0, 100, 40 } },
        &.{.{ 100, 20, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 40 } }, &two_filled, &.{grid}));
}

test "no break parts the last child from the bottom padding that it touches, css-break-3 §4.1" {
    const tall: Tree = .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.block(.{ .padding = .{ .bottom = 50 } }, &.{}, &.{ .high(50), .high(50) })});
    try expectCut(&.{ &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 100 } }, &.{.{ 0, 0, 100, 50 }}, &.{.{ 100, 0, 100, 50 }} }, tall);
    // The room under the last child is a place to break.
    const roomy: Tree = .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.block(.{ .padding = .{ .bottom = 50 }, .height = .{ .fixed = 130 } }, &.{}, &.{ .high(50), .high(10) })});
    try expectCut(&.{ &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 30 } }, &.{.{ 0, 0, 100, 50 }}, &.{.{ 0, 50, 100, 10 }} }, roomy);
}

test "break-before and break-after start a column, css-break-3 §3.1" {
    const before: Tree = .block(.{ .height = .{ .fixed = 20 } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    try expectCut(&.{ &.{.{ 0, 0, 100, 10 }}, &.{.{ 100, 0, 100, 20 }} }, .block(.{}, &two, &.{ .high(10), before }));
    const after: Tree = .block(.{ .height = .{ .fixed = 20 } }, &.{ .columns = .{ .break_after = .column } }, &.{});
    try expectCut(&.{ &.{.{ 0, 0, 100, 20 }}, &.{.{ 100, 0, 100, 10 }} }, .block(.{}, &two, &.{ after, .high(10) }));
}

test "a break that break-before: avoid forbids goes where an earlier one is allowed, css-break-3 §4.4" {
    const kept: Tree = .block(.{ .height = .{ .fixed = 30 } }, &.{ .columns = .{ .break_before = .avoid, .break_inside = .avoid } }, &.{});
    try expectCut(&.{ &.{.{ 0, 0, 100, 30 }}, &.{.{ 100, 0, 100, 30 }}, &.{.{ 100, 30, 100, 30 }} }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ .kept(30), .kept(30), kept }));
}

test "an unforced break cuts the margin before it off, css-break-3 §5.2" {
    const apart: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 20 }, .margin = .{ .top = .{ .fixed = 40 } } } };
    try expectCut(&.{ &.{.{ 0, 0, 100, 60 }}, &.{.{ 100, 0, 100, 20 }} }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ .high(60), apart }));
}

test "the end of a column cuts the margin of the last child of a formatting context off, css-break-3 §5.2" {
    const context: Tree = .{ .box = .{ .display = .flow_root }, .of = &.{.{ .box = .{ .display = .block, .height = .{ .fixed = 40 }, .margin = .{ .bottom = .{ .fixed = 50 } } } }} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 60 }},
        &.{.{ 0, 0, 100, 40 }},
        &.{.{ 100, 0, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ context, .high(10) }));
}

test "a box that spans the columns ends a row of them, css-multicol-1 §6" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 20 }, .{ 100, 0, 100, 20 } },
        &.{.{ 0, 20, 200, 10 }},
        &.{ .{ 0, 30, 100, 30 }, .{ 100, 30, 100, 30 } },
    }, .block(.{}, &two, &.{ .high(40), wide, .high(60) }));
}

test "a forced break before a box that spans the columns breaks the column around them, css-break-3 §3.1" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &.{ .columns = .{ .column_span = .all, .break_before = .column } }, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 10 } },
        &.{ .{ 0, 0, 50, 10 }, .{ 50, 0, 50, 10 } },
        &.{.{ 100, 0, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.block(.{}, &two, &.{ .high(20), wide })}));
}

test "a break before the first child that spans the columns goes before their container, and one after the last goes after it, css-break-3 §3.1" {
    const before_it: Tree = .block(.{ .height = .{ .fixed = 10 } }, &.{ .columns = .{ .column_span = .all, .break_before = .column } }, &.{});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 20 }},
        &.{.{ 100, 0, 100, 10 }},
        &.{.{ 100, 0, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(20), .block(.{}, &two, &.{before_it}) }));
    const after_it: Tree = .block(.{ .height = .{ .fixed = 10 } }, &.{ .columns = .{ .column_span = .all, .break_after = .column } }, &.{});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 10 }},
        &.{.{ 0, 0, 100, 10 }},
        &.{.{ 100, 0, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .block(.{}, &two, &.{after_it}), .high(20) }));
}

test "a forced break after a box that spans the columns starts their next row in the next column around, css-break-3 §3.1" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &.{ .columns = .{ .column_span = .all, .break_after = .column } }, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 20 } },
        &.{.{ 0, 0, 100, 10 }},
        &.{ .{ 100, 0, 50, 20 }, .{ 150, 0, 50, 20 } },
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.block(.{}, &two, &.{ wide, .high(40) })}));
}

test "a row that only what overflows a box fills is as high as that" {
    const inner: Tree = .block(.{}, &two_filled, &.{.{ .box = .{ .display = .block, .height = .{ .fixed = 90 } }, .of = &.{.high(130)} }});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 10 } },
        &.{ .{ 0, 0, 50, 60 }, .{ 50, 0, 50, 30 } },
        &.{ .{ 0, 0, 50, 60 }, .{ 50, 0, 50, 60 }, .{ 100, 0, 50, 10 } },
        &.{.{ 100, 10, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ inner, .high(20) }));
}

/// A box that spans two columns between margins, over a box 20 high.
const TrimmedSpan = struct {
    pub const Props = struct {};

    pub fn render(_: *TrimmedSpan, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 } });
        defer ui.close(page);
        const columns = ui.open(.{ .classes = comptime &.{.fromName("trims")}, .display = .block, .lengths = &two });
        ui.close(ui.open(.{ .display = .block, .margin = .all(10), .height = .{ .fixed = 30 }, .lengths = &spanning }));
        ui.close(columns);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 } }));
    }
};

test "the margins of two boxes that span the columns collapse where they are siblings, css-multicol-1 §3" {
    const over: Tree = .block(.{ .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } } }, &spanning, &.{});
    const held: Tree = .block(.{}, &.{}, &.{over});
    for ([_][2]Tree{ .{ over, over }, .{ over, held }, .{ held, over }, .{ held, held } }, [_]f32{ 50, 60, 60, 60 }) |of, height| {
        try expectBalanced(height, 2, .block(.{}, &.{}, &of));
    }
}

test "margin-trim cuts the margins of a box that spans the columns at the edges of their container, css-box-4 §margin-trim" {
    for ([_][]const u8{ "", ".trims { margin-trim: block-start }", ".trims { margin-trim: block-end }", ".trims { margin-trim: block }" }, [_][2]f32{ .{ 10, 50 }, .{ 0, 40 }, .{ 10, 40 }, .{ 0, 30 } }) |sheet, tops| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(TrimmedSpan, .{}, .{ .size = .{ .w = 400, .h = 200 }, .sheet = sheet });
        const tape = &driver.window.core.views.items(.tape)[0];
        const rects = tape.nodes.items(.rect);
        try testing.expectEqual(tops, [2]f32{ rects[2].y, rects[3].y });
        // The records say again what the sheet declares.
        for (tape.rare_layouts.items) |record| if (record.node == 2) try testing.expectEqual(style.Length{ .fixed = 10 }, record.margin.top);
    }
}

test "a box under one that spans the columns stands in the first column though no room is left, css-multicol-1 §6" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    const whole: Tree = .{ .box = .{ .display = .block, .scroll = .vertical, .height = .{ .fixed = 10 } } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 20 }, .{ 100, 0, 100, 20 } },
        &.{.{ 0, 20, 200, 10 }},
        &.{.{ 0, 30, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 20 } }, &two, &.{ .high(40), wide, whole }));
}

test "columns over a spanning box grow until what is out of flow in them ends there" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    const past: Tree = .{ .box = .{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 } }, .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 } } };
    var holder: Tree = .block(.{}, &.{}, &.{ .high(20), past });
    holder.box.position = .relative;
    try expectCut(&.{
        &.{.{ 0, 0, 100, 20 }},
        &.{.{ 0, 0, 100, 20 }},
        &.{ .{ 0, 0, 20, 40 }, .{ 100, 0, 20, 40 } },
        &.{.{ 0, 40, 200, 10 }},
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 50, 100, 10 } },
    }, .block(.{}, &two, &.{ holder, wide, .high(20) }));
}

test "a box whose first child spans the columns has all of its height under it" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 0 }, .{ 0, 10, 100, 20 }, .{ 100, 10, 100, 20 } },
        &.{.{ 0, 0, 200, 10 }},
    }, .block(.{}, &two, &.{.block(.{ .height = .{ .fixed = 40 } }, &.{}, &.{wide})}));
}

test "a box with a height of its own ends beside the content that a spanning box in it follows" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 10 }, .{ 100, 0, 100, 10 }, .{ 0, 20, 100, 10 }, .{ 100, 20, 100, 5 }, .{ 0, 40, 100, 0 } },
        &.{ .{ 0, 0, 100, 10 }, .{ 100, 0, 100, 10 } },
        &.{.{ 0, 10, 200, 10 }},
        &.{ .{ 0, 20, 100, 10 }, .{ 100, 20, 100, 10 } },
        &.{.{ 0, 30, 200, 10 }},
    }, .block(.{}, &two, &.{.block(.{ .height = .{ .fixed = 35 } }, &.{}, &.{ .high(20), wide, .high(20), wide })}));
}

test "columns inside a column go on in the next one, css-multicol-1 §8.2" {
    const inner: Tree = .block(.{}, &two, &.{.high(120)});
    try expectCut(&.{
        &.{ .{ 0, 20, 100, 40 }, .{ 100, 20, 100, 20 } },
        &.{ .{ 0, 20, 50, 40 }, .{ 50, 20, 50, 40 }, .{ 100, 20, 50, 20 }, .{ 150, 20, 50, 20 } },
    }, .block(.{ .height = .{ .fixed = 60 }, .padding = .{ .top = 20 }, .box_sizing = .border_box }, &two_filled, &.{inner}));
}

test "columns inside a column that fill their own height go on beside them, css-multicol-1 §8.2" {
    const inner: Tree = .block(.{ .height = .{ .fixed = 30 } }, &two_filled, &.{.high(120)});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 30 }},
        &.{ .{ 0, 0, 50, 30 }, .{ 50, 0, 50, 30 }, .{ 100, 0, 50, 30 }, .{ 150, 0, 50, 30 } },
    }, .block(.{ .height = .{ .fixed = 40 } }, &two_filled, &.{inner}));
}

test "the row under a spanning box starts in the next column around where this one leaves it too little, css-multicol-1 §6.1" {
    const span: Tree = .block(.{ .height = .{ .fixed = 20 } }, &spanning, &.{});
    const split: Tree = .{ .box = .{ .display = .block }, .of = &.{ span, .kept(50), .kept(50) } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 60 }},
        &.{ .{ 0, 60, 100, 50 }, .{ 100, 0, 100, 100 } },
        &.{ .{ 0, 60, 50, 20 }, .{ 50, 60, 50, 20 } },
        // Nothing of it stands in the 10 under the spanning box.
        &.{ .{ 50, 80, 50, 0 }, .{ 100, 0, 50, 100 } },
        &.{.{ 0, 80, 100, 20 }},
        &.{.{ 100, 0, 50, 50 }},
        &.{.{ 100, 50, 50, 50 }},
    }, .block(.{ .height = .{ .fixed = 110 } }, &two_filled, &.{ .high(60), .block(.{}, &two_filled, &.{ .high(40), split }) }));
}

test "what goes past a box with a height of its own goes on in the next column, and what follows the box does not" {
    const short: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 20 } }, .of = &.{.high(100)} };
    try expectCut(&.{ &.{.{ 0, 0, 100, 20 }}, &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 20 } }, &.{.{ 0, 20, 100, 10 }} }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ short, .high(10) }));
    const limited: Tree = .{ .box = .{ .display = .block, .max_height = .{ .fixed = 90 } }, .of = &.{.high(100)} };
    try expectCut(&.{ &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 10 } }, &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 20 } }, &.{.{ 100, 10, 100, 10 }} }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ limited, .high(10) }));
}

test "the items of a flex container's line break each by itself, and the line grows by the most, css-flexbox-1 §10" {
    const line: Tree = .{ .box = .{ .display = .flex, .direction = .row, .align_cross = .start }, .of = &.{
        .{ .box = .{ .display = .block, .width = .{ .fixed = 50 } }, .of = &.{ .kept(50), .kept(50) } },
        .{ .box = .{ .display = .block, .width = .{ .fixed = 50 } }, .of = &.{.high(60)} },
    } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 80 }, .{ 100, 0, 50, 50 } },
        &.{.{ 0, 0, 50, 50 }},
        &.{.{ 100, 0, 50, 50 }},
        &.{.{ 50, 0, 50, 60 }},
        &.{.{ 50, 0, 50, 60 }},
        &.{.{ 100, 50, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{ line, .high(10) }));
}

test "a box that its line or its row stretches goes on where the line grows, css-flexbox-1 §9.4" {
    const columns: Tree = .{ .box = .{ .display = .flex, .direction = .row, .align_cross = .stretch }, .of = &.{
        .{ .box = .{ .display = .block, .width = .{ .fixed = 50 } } },
        .{ .box = .{ .display = .block, .width = .{ .fixed = 50 } }, .of = &.{ .kept(50), .kept(50) } },
    } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 80 }, .{ 100, 0, 50, 50 } },
        &.{ .{ 50, 0, 50, 80 }, .{ 150, 0, 50, 50 } },
        &.{.{ 50, 0, 50, 50 }},
        &.{.{ 150, 0, 50, 50 }},
    }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{columns}));
    // `align-items: stretch` of a sheet reads the same.
    var filled = columns;
    filled.box.align_cross = .fill;
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 80 }, .{ 100, 0, 50, 50 } },
        &.{ .{ 50, 0, 50, 80 }, .{ 150, 0, 50, 50 } },
        &.{.{ 50, 0, 50, 50 }},
        &.{.{ 150, 0, 50, 50 }},
    }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{filled}));
    // One that its alignment leaves as high as its content does not.
    var short = columns;
    short.box.align_cross = .start;
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 80 }, .{ 100, 0, 100, 50 } },
        &.{.{ 0, 0, 50, 0 }},
        &.{ .{ 50, 0, 50, 80 }, .{ 150, 0, 50, 50 } },
        &.{.{ 50, 0, 50, 50 }},
        &.{.{ 150, 0, 50, 50 }},
    }, .block(.{ .height = .{ .fixed = 80 } }, &two_filled, &.{short}));
}

test "the content of a block that breaks starts at its top whatever its align-content" {
    for ([_]style.AlignContent{ .start, .center, .end, .end_unsafe }) |alignment| {
        const broken: Tree = .block(.{ .height = .{ .fixed = 90 }, .align_content = alignment }, &.{}, &.{ .high(10), .kept(45) });
        try expectCut(&.{
            &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 40 } },
            &.{.{ 0, 0, 100, 10 }},
            &.{.{ 100, 0, 100, 45 }},
        }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{broken}));
    }
    // One that a column holds whole is aligned.
    const whole: Tree = .block(.{ .height = .{ .fixed = 40 }, .align_content = .end }, &.{}, &.{.high(10)});
    try expectCut(&.{ &.{.{ 0, 0, 100, 40 }}, &.{.{ 0, 30, 100, 10 }} }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{whole}));
}

test "align-content moves the rows of columns as one, css-align-3 §5.1.2" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    for ([_]struct { alignment: style.AlignContent, y: f32 }{
        .{ .alignment = .start, .y = 0 },
        .{ .alignment = .center, .y = 25 },
        .{ .alignment = .end, .y = 50 },
    }) |case| {
        const y = case.y;
        try expectCut(&.{
            &.{ .{ 0, y, 100, 40 }, .{ 100, y, 100, 40 } },
            &.{.{ 0, y + 40, 200, 10 }},
        }, .block(.{ .height = .{ .fixed = 100 }, .align_content = case.alignment }, &two, &.{ .high(80), wide }));
    }
}

test "a box that spans the columns stands under their floats and not beside them, css-multicol-1 §6" {
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 } } };
    try expectCut(&.{
        &.{.{ 0, 0, 40, 30 }},
        &.{.{ 0, 30, 200, 10 }},
    }, .block(.{}, &.{ .columns = .{ .column_count = 1 } }, &.{ float, .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{}) }));
}

test "columns with a height go on in rows of their own, css-multicol-2 §3.4" {
    const lengths: style.Lengths = .{ .columns = .{ .column_count = 2, .column_fill = .auto, .column_height = 20, .row_gap = .{ .px = 5 } } };
    try expectCut(&.{&.{ .{ 0, 0, 100, 20 }, .{ 100, 0, 100, 20 }, .{ 0, 25, 100, 20 } }}, .block(.{}, &lengths, &.{.high(60)}));
}

/// Two columns `height` high, whose rows stand `gap` apart.
fn tiered(height: ?f32, gap: f32, fill: style.columns.Fill) style.Lengths {
    return .{ .columns = .{ .column_count = 2, .column_fill = fill, .column_height = height, .column_wrap = .wrap, .row_gap = .{ .px = gap } } };
}

fn spanningHigh(height: f32) Tree {
    return .block(.{ .height = .{ .fixed = height } }, &spanning, &.{});
}

test "the last row of columns with a height shares its content out and keeps its room, css-multicol-2 §3.3" {
    const lengths = tiered(20, 5, .balance);
    try expectCut(&.{
        &.{.{ 0, 0, 200, 45 }},
        &.{ .{ 0, 0, 100, 20 }, .{ 100, 0, 100, 20 }, .{ 0, 25, 100, 5 }, .{ 100, 25, 100, 5 } },
        &.{.{ 0, 45, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &lengths, &.{.high(50)}), .high(10) } });
    const single: style.Lengths = .{ .columns = .{ .column_count = 2, .column_height = 40, .column_wrap = .nowrap } };
    try expectCut(&.{
        &.{.{ 0, 0, 200, 40 }},
        &.{ .{ 0, 0, 100, 10 }, .{ 100, 0, 100, 10 } },
        &.{.{ 0, 40, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &single, &.{.high(20)}), .high(10) } });
}

test "what spans the columns starts the next row where it does not fit, and may reach into the one after, css-multicol-2 §3.3" {
    const shared = tiered(20, 10, .balance);
    try expectCut(&.{
        &.{.{ 0, 0, 200, 110 }},
        &.{ .{ 0, 0, 100, 10 }, .{ 100, 0, 100, 10 } },
        &.{.{ 0, 30, 200, 25 }},
        &.{ .{ 0, 60, 100, 20 }, .{ 100, 60, 100, 20 }, .{ 0, 90, 100, 10 }, .{ 100, 90, 100, 10 } },
        &.{.{ 0, 110, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &shared, &.{ .high(20), spanningHigh(25), .high(60) }), .high(10) } });
    const filled = tiered(10, 5, .auto);
    try expectCut(&.{
        &.{.{ 0, 0, 200, 40 }},
        &.{.{ 0, 0, 200, 22 }},
        &.{ .{ 0, 22, 100, 3 }, .{ 100, 22, 100, 3 }, .{ 0, 30, 100, 10 } },
        &.{.{ 0, 40, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &filled, &.{ spanningHigh(22), .high(16) }), .high(10) } });
}

test "content goes to the row after what spans the columns down into a gap" {
    const lengths = tiered(10, 5, .auto);
    try expectCut(&.{ &.{.{ 0, 0, 200, 27 }}, &.{.{ 0, 30, 100, 6 }} }, .block(.{}, &lengths, &.{ spanningHigh(27), .high(6) }));
    try expectCut(&.{ &.{.{ 0, 0, 200, 47 }}, &.{.{ 0, 47, 100, 6 }} }, .block(.{}, &lengths, &.{ spanningHigh(47), .high(6) }));
}

test "two boxes that span the columns share a row, and none follows the last" {
    const lengths = tiered(20, 10, .balance);
    try expectCut(&.{
        &.{.{ 0, 0, 200, 80 }},
        &.{ .{ 0, 0, 100, 5 }, .{ 100, 0, 100, 5 } },
        &.{.{ 0, 5, 200, 10 }},
        &.{.{ 0, 30, 200, 20 }},
        &.{.{ 0, 60, 200, 15 }},
        &.{.{ 0, 80, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &lengths, &.{ .high(10), spanningHigh(10), spanningHigh(20), spanningHigh(15) }), .high(10) } });
    try expectCut(&.{
        &.{.{ 0, 0, 200, 50 }},
        &.{ .{ 0, 0, 100, 10 }, .{ 100, 0, 100, 10 } },
        &.{.{ 0, 30, 200, 20 }},
        &.{.{ 0, 50, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &lengths, &.{ .high(20), spanningHigh(20) }), .high(10) } });
}

test "what cannot be cut goes to the next row where it does not fit under what spans the columns" {
    const lengths = tiered(40, 10, .auto);
    try expectCut(&.{ &.{.{ 0, 0, 200, 10 }}, &.{.{ 0, 50, 100, 40 }} }, .block(.{}, &lengths, &.{ spanningHigh(10), .kept(40) }));
    try expectCut(&.{ &.{.{ 0, 0, 200, 10 }}, &.{.{ 0, 10, 100, 20 }}, &.{.{ 0, 50, 100, 40 }} }, .block(.{}, &lengths, &.{ spanningHigh(10), .kept(20), .kept(40) }));
}

test "a row that the column around has no room for goes to the next, and one higher than that column goes on in it" {
    const around: style.Lengths = two_filled;
    const shared = tiered(60, 13, .auto);
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 60 } },
        &.{ .{ 0, 0, 50, 50 }, .{ 50, 0, 50, 50 } },
        &.{.{ 100, 0, 100, 20 }},
        &.{ .{ 100, 20, 50, 40 }, .{ 150, 20, 50, 40 } },
    }, .block(.{ .height = .{ .fixed = 100 } }, &around, &.{.block(.{}, &shared, &.{ .high(100), spanningHigh(20), .high(80) })}));
    const high = tiered(150, 10, .auto);
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 50, 100 }, .{ 50, 0, 50, 100 }, .{ 100, 0, 50, 50 } },
        &.{.{ 100, 50, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &around, &.{ .block(.{}, &high, &.{.high(250)}), .high(10) }));
}

test "a row that goes on in the next column around counts none of the edges between the two" {
    const lengths = tiered(100, 10, .auto);
    const cloned: style.Lengths = .{ .columns = .{ .box_decoration_break = .clone } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 100 }, .{ 200, 0, 100, 100 }, .{ 300, 0, 100, 40 } },
        &.{ .{ 0, 10, 100, 80 }, .{ 100, 10, 100, 80 }, .{ 200, 10, 100, 80 }, .{ 300, 10, 100, 20 } },
        &.{ .{ 0, 10, 50, 80 }, .{ 50, 10, 50, 80 }, .{ 100, 10, 50, 20 }, .{ 150, 10, 50, 20 }, .{ 200, 10, 50, 60 } },
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.block(.{ .padding = .{ .top = 10, .bottom = 10 } }, &cloned, &.{.block(.{}, &lengths, &.{.high(260)})})}));
}

test "what spans the columns takes none of its row where it goes to the next column around" {
    const lengths = tiered(150, 10, .auto);
    const kept: style.Lengths = .{ .columns = .{ .column_span = .all, .break_inside = .avoid } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 60 } },
        &.{ .{ 0, 0, 50, 90 }, .{ 50, 0, 50, 90 } },
        &.{.{ 100, 0, 100, 20 }},
        &.{ .{ 100, 20, 50, 40 }, .{ 150, 20, 50, 20 } },
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.block(.{}, &lengths, &.{ .high(180), .block(.{ .height = .{ .fixed = 20 } }, &kept, &.{}), .high(60) })}));
    const last: style.Lengths = .{ .columns = .{ .column_span = .all, .break_after = .column } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 100 }, .{ 200, 0, 100, 30 } },
        &.{.{ 0, 0, 100, 20 }},
        &.{ .{ 100, 0, 50, 100 }, .{ 150, 0, 50, 80 } },
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.block(.{}, &lengths, &.{ .block(.{ .height = .{ .fixed = 20 } }, &last, &.{}), .high(180) })}));
}

test "column-wrap: wrap takes the height of the container, or that of the columns up to a forced break, css-multicol-2 §3.4" {
    const lengths = tiered(null, 10, .balance);
    try expectCut(&.{&.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 50 }, .{ 0, 60, 100, 40 }, .{ 100, 60, 100, 40 } }}, .block(.{ .height = .{ .fixed = 50 } }, &lengths, &.{.high(180)}));
    const after: style.Lengths = .{ .columns = .{ .break_after = .column } };
    try expectCut(&.{
        &.{.{ 0, 0, 200, 80 }},
        &.{.{ 0, 0, 100, 20 }},
        &.{.{ 100, 0, 100, 10 }},
        &.{.{ 0, 30, 100, 50 }},
        &.{.{ 100, 30, 100, 5 }},
        &.{.{ 0, 80, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &lengths, &.{
        .block(.{ .height = .{ .fixed = 20 } }, &after, &.{}),
        .block(.{ .height = .{ .fixed = 10 } }, &after, &.{}),
        .block(.{ .height = .{ .fixed = 50 } }, &after, &.{}),
        .high(5),
    }), .high(10) } });
}

test "a row whose columns end in forced breaks is as high as they are, css-multicol-2 §3.3" {
    const lengths = tiered(20, 5, .balance);
    const before: Tree = .block(.{ .height = .{ .fixed = 1 } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 1 }, .{ 100, 0, 100, 1 }, .{ 0, 25, 100, 1 } },
        &.{.{ 0, 0, 100, 1 }},
        &.{.{ 100, 0, 100, 1 }},
        &.{.{ 0, 25, 100, 1 }},
    }, .block(.{}, &lengths, &.{.{ .box = .{ .display = .block }, .of = &.{ before, before, before } }}));
}

test "rows of columns without a height stand their gap apart, and each holds something" {
    const lengths = tiered(0, 49, .auto);
    try expectCut(&.{
        &.{.{ 0, 0, 200, 98 }},
        &.{ .{ 0, 0, 100, 1 }, .{ 100, 0, 100, 1 }, .{ 0, 49, 100, 1 }, .{ 100, 49, 100, 1 }, .{ 0, 98, 100, 1 } },
        &.{.{ 0, 98, 200, 10 }},
    }, .{ .box = .{ .display = .block }, .of = &.{ .block(.{}, &lengths, &.{.high(5)}), .high(10) } });
}

test "each fragment of box-decoration-break: clone keeps its padding, css-break-3 §5.4" {
    const lengths: style.Lengths = .{ .columns = .{ .box_decoration_break = .clone } };
    const cloned: Tree = .block(.{ .padding = .{ .top = 10, .bottom = 10 } }, &lengths, &.{.high(60)});
    try expectCut(&.{ &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 50 } }, &.{ .{ 0, 10, 100, 30 }, .{ 100, 10, 100, 30 } } }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{cloned}));
    // One of its own height takes a pixel of it in each column of no height.
    const short: Tree = .block(.{ .padding = .{ .top = 5, .bottom = 5 }, .height = .{ .fixed = 2 }, .box_sizing = .content_box }, &lengths, &.{});
    try expectCut(&.{&.{ .{ 0, 0, 100, 11 }, .{ 100, 0, 100, 11 } }}, .block(.{ .height = .{ .fixed = 0 } }, &two_filled, &.{short}));
}

test "a box out of flow breaks across the columns that its containing block is in, css-break-3 §4.4" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 10 }, .left = .{ .fixed = 5 } }, .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } } };
    const around: Tree = .{ .box = .{ .display = .block, .position = .relative, .height = .{ .fixed = 40 } }, .of = &.{out} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 30 }},
        &.{ .{ 0, 30, 100, 20 }, .{ 100, 0, 100, 20 } },
        &.{ .{ 5, 40, 50, 10 }, .{ 105, 0, 50, 50 }, .{ 205, 0, 50, 40 } },
    }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{ .high(30), around }));
}

test "an inline display keeps no box whole that is a block for where it stands, CSS 2.2 §9.7" {
    const around: style.Box = .{ .display = .block, .position = .relative, .height = .{ .fixed = 100 } };
    for ([_]style.Display{ .block, .inline_block, .inline_flex }) |display| {
        const out: Tree = .{ .box = .{ .display = display, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 } }, .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } } };
        const float: Tree = .{ .box = .{ .display = display, .float = .left, .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } } };
        const item: Tree = .{ .box = .{ .display = display, .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } } };
        for ([_]Tree{
            .{ .box = around, .of = &.{out} },
            .{ .box = around, .of = &.{float} },
            .{ .box = .{ .display = .flex, .height = .{ .fixed = 100 } }, .of = &.{item} },
        }) |tree| try expectCut(&.{
            &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 50 } },
            &.{ .{ 0, 0, 50, 50 }, .{ 100, 0, 50, 50 } },
        }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{tree}));
    }
}

test "a box out of flow whose containing block is around the columns stands whole where the flow reached" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } } };
    try expectCut(&.{ &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 20 } }, &.{.{ 100, 20, 50, 100 }} }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{ .high(70), out }));
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    try expectCut(&.{ &.{.{ 0, 0, 200, 10 }}, &.{.{ 0, 10, 50, 100 }}, &.{.{ 0, 10, 100, 20 }} }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{ wide, out, .high(20) }));
}

test "nothing between a box that spans the columns and their container contains what is out of flow in it, css-multicol-1 §6.1" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 } }, .width = .{ .fixed = 30 }, .height = .{ .fixed = 5 } } };
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{out});
    const around: Tree = .{ .box = .{ .display = .block, .position = .relative }, .of = &.{wide} };
    try expectCut(&.{ &.{ .{ 0, 0, 100, 10 }, .{ 100, 0, 100, 10 } }, &.{ .{ 100, 10, 100, 0 }, .{ 0, 20, 100, 0 } }, &.{.{ 0, 10, 200, 10 }}, &.{.{ 0, 0, 30, 5 }} }, .block(.{}, &two, &.{ .high(20), around }));
}

/// Checks how high `count` balanced columns with `of` in them are.
fn expectBalanced(expected: f32, count: u16, of: Tree) !void {
    var tape: Tape = .{};
    defer tape.deinit(testing.allocator);
    const root: Tree = .block(.{ .width = .{ .fixed = 200 } }, &.{ .columns = .{ .column_count = count } }, &.{of});
    try root.append(&tape, null);
    try layOut(&tape);
    try testing.expectApproxEqAbs(expected, tape.nodes.items(.rect)[0].h, tolerance);
}

test "balanced columns hold the edges of a box with what touches them, css-break-3 §4.1" {
    const Of = struct {
        fn edges(top: f32, bottom: f32, border: bool, of: []const Tree) Tree {
            const padding: geometry.Edges = .{ .top = top, .bottom = bottom };
            return .{ .box = .{ .display = .block, .padding = padding, .border = if (border) .{ .widths = padding } else .{} }, .of = of };
        }

        fn whole(height: f32) Tree {
            return .{ .box = .{ .display = .block, .scroll = .vertical, .height = .{ .fixed = height } } };
        }

        fn under(margin: f32, of: []const Tree) Tree {
            return .{ .box = .{ .display = .block, .margin = .{ .top = .{ .fixed = margin } } }, .of = of };
        }
    };
    try expectBalanced(100, 2, Of.edges(25, 25, false, &.{Of.whole(50)}));
    try expectBalanced(100, 4, Of.under(50, &.{ Of.whole(50), Of.whole(25) }));
    try expectBalanced(100, 2, Of.edges(50, 0, true, &.{}));
    try expectBalanced(100, 2, Of.edges(0, 50, true, &.{}));
    try expectBalanced(100, 10, Of.edges(40, 40, true, &.{ Of.whole(20), Of.whole(20) }));
    try expectBalanced(100, 10, Of.edges(20, 20, true, &.{Of.whole(20)}));
    // A row of a flex container holds what is in it with the edges around.
    const row: Tree = .{ .box = .{ .display = .flex, .direction = .row, .padding = .{ .top = 25, .bottom = 25 } }, .of = &.{ Of.whole(50), .high(10) } };
    try expectBalanced(100, 2, row);
    // A break goes through a height that holds nothing, and between the end of
    // the content and an edge that does not touch it.
    try expectBalanced(50, 2, Of.edges(25, 25, false, &.{.high(50)}));
    const tall: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 150 }, .padding = .{ .top = 25, .bottom = 25 } }, .of = &.{Of.whole(50)} };
    try expectBalanced(75, 2, tall);
    // Columns in the columns, a float, and the margin over a flex item that a
    // break cuts off hold nothing together.
    try expectBalanced(50, 2, .block(.{}, &.{ .columns = .{ .column_count = 1 } }, &.{ Of.whole(50), Of.whole(50) }));
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 20 } }, .of = &.{ Of.whole(20), Of.whole(20) } };
    try expectBalanced(50, 2, .{ .box = .{ .display = .block }, .of = &.{ Of.whole(50), float } });
    // The margin of a float above the top of the columns takes none of them.
    const above: Tree = .{ .box = .{ .display = .block, .margin = .{ .bottom = .{ .fixed = -30 } } } };
    const low: Tree = .{ .box = .{ .display = .block, .float = .left, .scroll = .vertical, .width = .{ .fixed = 10 }, .height = .{ .fixed = 20 }, .margin = .{ .top = .{ .fixed = 40 }, .bottom = .{ .fixed = 70 } } } };
    try expectBalanced(100, 2, .{ .box = .{ .display = .block }, .of = &.{ above, low } });
    const item: Tree = .{ .box = .{ .display = .block, .scroll = .vertical, .height = .{ .fixed = 40 }, .margin = .{ .top = .{ .fixed = 20 } } } };
    try expectBalanced(50, 2, .{ .box = .{ .display = .flex }, .of = &.{ Of.whole(40), item } });
}

test "what a clip cuts off shows in no column, nor in the columns around its own, css-multicol-1 §4" {
    const past: Tree = .{ .box = .{ .display = .block, .position = .absolute, .width = .{ .fixed = 20 } }, .of = &.{.high(600)} };
    const clipping: Tree = .{ .box = .{ .display = .block, .position = .relative, .clip = true, .height = .{ .fixed = 200 } }, .of = &.{past} };
    var tape: Tape = .{};
    defer tape.deinit(testing.allocator);
    // The clip ends in the second of the inner columns, which are two to an
    // outer one, and what is in it goes on through four more.
    try Tree.block(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 } }, &two_filled, &.{.block(.{}, &two_filled, &.{clipping})}).append(&tape, null);
    // `overflow: clip` starts no formatting context.
    tape.rare_layouts.items[2].context = .around;
    try layOut(&tape);
    const all = tape.layout_scratch.?.columns.?.all();
    for (all, [_]u32{ 3, 6 }, [_]u32{ 1, 2 }) |*container, count, shown| {
        try testing.expectEqual(count, container.columns.items.len);
        try testing.expectEqual(shown, shownIn(container));
    }
}

test "balanced columns grow until what is out of flow ends in one of them" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 } }, .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } } };
    const around: Tree = .{ .box = .{ .display = .block, .position = .relative }, .of = &.{out} };
    try expectCut(&.{ &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 40 } }, &.{.{ 100, 40, 100, 0 }}, &.{ .{ 100, 40, 50, 20 }, .{ 200, 0, 50, 60 }, .{ 300, 0, 50, 20 } } }, .block(.{ .height = .{ .fixed = 60 } }, &two, &.{ .high(100), around }));
    try expectCut(&.{ &.{.{ 0, 0, 100, 100 }}, &.{.{ 0, 100, 100, 0 }}, &.{.{ 100, 0, 50, 100 }} }, .block(.{}, &two, &.{ .kept(100), around }));
    // Those around grow first where they hold the inner ones to their height.
    const one: style.Lengths = .{ .columns = .{ .column_count = 1 } };
    const inner: Tree = .block(.{}, &two, &.{ .kept(100), .kept(100), around });
    try expectCut(&.{
        &.{.{ 0, 0, 200, 200 }},
        &.{.{ 0, 0, 100, 100 }},
        &.{.{ 0, 100, 100, 100 }},
        &.{.{ 0, 200, 100, 0 }},
        &.{.{ 100, 0, 50, 100 }},
    }, .block(.{}, &one, &.{inner}));
}

test "balanced columns are as high as a box that a break should not go through in one out of flow" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 } }, .width = .{ .fixed = 50 } }, .of = &.{.kept(100)} };
    const around: Tree = .{ .box = .{ .display = .block, .position = .relative, .height = .{ .fixed = 100 } }, .of = &.{out} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{ .{ 0, 50, 100, 50 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 50, 50, 50 }, .{ 100, 0, 50, 50 } },
        &.{ .{ 0, 50, 50, 50 }, .{ 100, 0, 50, 50 } },
    }, .block(.{}, &two, &.{ .high(50), around }));
}

test "columns that fill in columns that are balanced hold what is out of flow in them" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .width = .{ .fixed = 20 }, .height = .{ .fixed = 160 } } };
    const inner: Tree = .block(.{}, &two_filled, &.{.{ .box = .{ .display = .block, .position = .relative }, .of = &.{out} }});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 0 }},
        &.{.{ 0, 0, 50, 0 }},
        &.{ .{ 0, 0, 20, 40 }, .{ 50, 0, 20, 40 }, .{ 100, 0, 20, 40 }, .{ 150, 0, 20, 40 } },
    }, .block(.{}, &two, &.{inner}));
}

test "a relative offset moves each fragment after the break, css-break-3 §5.1" {
    const moved: Tree = .{ .box = .{ .display = .block, .position = .relative, .inset = &.{ .top = .{ .fixed = 5 } }, .height = .{ .fixed = 60 } } };
    try expectCut(&.{&.{ .{ 0, 5, 100, 50 }, .{ 100, 5, 100, 10 } }}, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{moved}));
}

test "a box inside a scroll container spans no columns outside it, css-multicol-1 §6" {
    const wide: Tree = .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{});
    const clipping: Tree = .{ .box = .{ .display = .block, .clip = true }, .of = &.{wide} };
    try expectCut(&.{ &.{.{ 0, 0, 100, 10 }}, &.{.{ 0, 0, 100, 10 }} }, .block(.{}, &two, &.{clipping}));
}

test "a margin in what goes past the end of a box does not move the box under it" {
    const last: Tree = .{ .box = .{ .display = .flow_root, .margin = .{ .bottom = .{ .fixed = 30 } } } };
    const none_high: Tree = .{ .box = .{ .display = .block, .max_height = .{ .fixed = 0 } }, .of = &.{ .high(50), last } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 0 }},
        &.{ .{ 0, 0, 100, 40 }, .{ 100, 0, 100, 10 } },
        &.{.{ 100, 10, 100, 0 }},
        &.{ .{ 0, 0, 100, 40 }, .{ 100, 0, 100, 20 } },
    }, .block(.{ .height = .{ .fixed = 40 } }, &two_filled, &.{ none_high, .high(60) }));
}

test "no margin goes through a box that spans the columns, css-multicol-1 §6.1" {
    const inner: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = 5 }, .bottom = .{ .fixed = 5 } } } };
    try expectCut(&.{
        &.{.{ 0, 0, 200, 20 }},
        &.{.{ 0, 5, 200, 10 }},
    }, .block(.{}, &two, &.{.block(.{}, &spanning, &.{inner})}));
}

test "a first child breaks from the top of its box only under a float that it clears, css-break-3 §4.1" {
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 } } };
    const cleared: Tree = .{ .box = .{ .display = .block, .clear = .left }, .of = &.{.high(60)} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{ .{ 0, 50, 100, 50 }, .{ 100, 0, 100, 60 } },
        &.{.{ 0, 50, 100, 50 }},
        &.{.{ 100, 0, 100, 60 }},
        &.{.{ 100, 0, 100, 60 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{ .high(50), .{ .box = .{ .display = .block }, .of = &.{ float, cleared } } }));
}

test "a box clears no float that goes past one before it into a later column" {
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } } };
    const over: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 40 } }, .of = &.{ .high(80), float } };
    const cleared: Tree = .{ .box = .{ .display = .block, .clear = .left, .height = .{ .fixed = 10 } } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 40 }},
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 20 } },
        &.{.{ 100, 20, 20, 10 }},
        &.{.{ 0, 40, 100, 10 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ over, cleared }));
}

test "a formatting context holds the floats inside it in the column where they end, CSS 2.2 §10.6.7" {
    const lengths: style.Lengths = .{ .columns = .{ .break_inside = .avoid } };
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 50 }, .lengths = &lengths } };
    const inner: Tree = .{ .box = .{ .display = .block }, .of = &.{ .high(10), float } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 20 }},
        &.{ .{ 0, 20, 100, 40 }, .{ 100, 0, 100, 50 } },
        &.{.{ 0, 20, 100, 10 }},
        &.{.{ 0, 20, 100, 10 }},
        &.{.{ 100, 0, 20, 50 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(20), .{ .box = .{ .display = .flow_root }, .of = &.{inner} } }));
    // A float that a box in it makes higher than the layout did.
    const broken: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 20 } }, .of = &.{ .kept(30), .kept(30) } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 20 }},
        &.{ .{ 0, 20, 100, 40 }, .{ 100, 0, 100, 30 } },
        &.{ .{ 0, 20, 20, 40 }, .{ 100, 0, 20, 30 } },
        &.{.{ 0, 20, 20, 30 }},
        &.{.{ 100, 0, 20, 30 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(20), .{ .box = .{ .display = .flow_root }, .of = &.{broken} } }));
}

test "columns in a flex item stretched to a line with a height of its own are no higher, css-flexbox-1 §9.8" {
    const inner: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 50 }, .lengths = &two }, .of = &.{ .kept(40), .kept(40), .kept(40) } };
    try expectCut(&.{
        &.{.{ 0, 0, 50, 60 }},
        &.{.{ 0, 0, 25, 40 }},
        &.{.{ 25, 0, 25, 40 }},
        &.{.{ 50, 0, 25, 40 }},
    }, .{ .box = .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .fixed = 60 } }, .of = &.{inner} });
}

test "a margin that goes past the end of the column ends there, css-break-3 §5.2" {
    var pushed: Tree = .high(80);
    pushed.box.margin = .{ .top = .{ .fixed = 130 } };
    try expectCut(&.{&.{ .{ 100, 0, 100, 60 }, .{ 200, 0, 100, 20 } }}, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{pushed}));
}

test "a line that holds columns is as high as they are and not as their content, css-flexbox-1 §9.4" {
    const inner: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 50 }, .lengths = &two }, .of = &.{.high(80)} };
    const item: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 } } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 0, 0, 50, 40 }},
        &.{ .{ 0, 0, 25, 40 }, .{ 25, 0, 25, 40 } },
        &.{.{ 0, 40, 50, 10 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .column, .align_cross = .start }, .of = &.{ inner, item } }}));
}

test "the first item of a flex container can go to the next column without it, css-break-3 §4.1" {
    const item: Tree = .{ .box = .{ .display = .block, .scroll = .vertical, .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 } } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 20 }},
        &.{ .{ 0, 20, 100, 40 }, .{ 100, 0, 100, 10 } },
        &.{.{ 100, 0, 50, 20 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(20), .{ .box = .{ .display = .flex, .direction = .column, .align_main = .end, .align_cross = .start, .height = .{ .fixed = 50 } }, .of = &.{item} } }));
}

test "an item of a column flexbox whose basis is its content goes on over a break past the height it declares, css-flexbox-1 §9.2" {
    const item: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .flex = .{ .shrink = 1, .basis = .content } }, .of = &.{ .high(50), .high(100) } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{.{ 0, 0, 100, 50 }},
        &.{ .{ 0, 50, 100, 50 }, .{ 100, 0, 100, 50 } },
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .column }, .of = &.{item} }}));
    // In a flexbox with a height the item keeps its share of that, though its
    // second child goes on to the second column whole.
    const whole: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 100 }, .scroll = .vertical } };
    const held: Tree = .{ .box = item.box, .of = &.{ .high(50), whole } };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 100 } },
        &.{ .{ 0, 0, 100, 100 }, .{ 100, 0, 100, 50 } },
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 100, 0, 100, 100 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .column, .height = .{ .fixed = 200 } }, .of = &.{held} }}));
}

test "a break before an item of a flexbox cuts the margin above it off, css-break-3 §5.2" {
    const item: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .margin = .{ .top = .{ .fixed = 10 } } }, &.{}, &.{});
    const with_it: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } }, &.{ .columns = .{ .break_before = .avoid } }, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 30 } },
        &.{.{ 0, 0, 0, 20 }},
        &.{.{ 100, 0, 20, 20 }},
        &.{.{ 100, 20, 20, 10 }},
    }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .column }, .of = &.{ .high(20), item, with_it } }}));
}

test "a forced break before the first item of a later line of a column flexbox moves that line alone, css-break-3 §3.1" {
    const first: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 } }, &.{}, &.{});
    const later: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 30 }, .margin = .{ .top = .{ .fixed = 10 } } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 50 } },
        &.{ .{ 0, 0, 20, 50 }, .{ 100, 0, 20, 30 } },
        &.{.{ 150, 10, 20, 30 }},
    }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .column, .wrap = .wrap, .height = .{ .fixed = 100 } }, .of = &.{ first, later } }}));
}

test "a break before the first item of any line of a column flexbox goes before the flexbox, css-break-3 §3.1" {
    const first: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 40 } }, &.{}, &.{});
    const later: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 40 } }, &.{ .columns = .{ .break_before = .column } }, &.{});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 10 }},
        &.{.{ 100, 0, 100, 40 }},
        &.{.{ 100, 0, 20, 40 }},
        &.{.{ 150, 0, 20, 40 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(10), .{ .box = .{ .display = .flex, .direction = .column, .wrap = .wrap, .height = .{ .fixed = 40 } }, .of = &.{ first, later } } }));
}

test "an item goes to the next column without its row where its border starts under the top of the row, css-break-3 §4.1" {
    const low: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 30 }, .margin = .{ .top = .{ .fixed = 20 } } }, &.{ .columns = .{ .break_inside = .avoid } }, &.{});
    const high: Tree = .block(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } }, &.{}, &.{});
    try expectCut(&.{
        &.{.{ 0, 0, 100, 10 }},
        &.{ .{ 0, 10, 100, 40 }, .{ 100, 0, 100, 30 } },
        &.{.{ 0, 10, 20, 20 }},
        &.{.{ 120, 0, 20, 30 }},
    }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{ .high(10), .{ .box = .{ .display = .flex, .direction = .row, .align_cross = .start }, .of = &.{ high, low } } }));
}

test "columns of no height take no margin of a flex item, css-break-3 §5.2" {
    var low: Tree = .whole(10);
    low.box.margin = .{ .top = .{ .fixed = 5 } };
    const row: Tree = .{ .box = .{ .display = .flex, .direction = .row, .align_cross = .start }, .of = &.{ low, .whole(20) } };
    var tape: Tape = .{};
    defer tape.deinit(testing.allocator);
    try Tree.block(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 0 } }, &two_filled, &.{row}).append(&tape, null);
    try layOut(&tape);
    try testing.expectEqual(.{ 100, 0, 0, 10 }, partsOf(tape.nodes.items(.rect)[2]));
    try testing.expectEqual(.{ 0, 0, 0, 20 }, partsOf(tape.nodes.items(.rect)[3]));
}

test "a box out of flow that its flexbox aligns past the end of a column stands in the column that it reaches, css-flexbox-1 §4.1" {
    const out: Tree = .{ .box = .{ .display = .block, .position = .absolute, .width = .{ .fixed = 10 }, .height = .{ .fixed = 20 } } };
    const end: Tree = .{ .box = .{ .display = .flex, .direction = .column, .align_main = .end, .height = .{ .fixed = 100 } }, .of = &.{out} };
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 50 } },
        &.{.{ 100, 30, 10, 20 }},
    }, .block(.{ .height = .{ .fixed = 50 }, .position = .relative }, &two_filled, &.{end}));
}

test "a table goes to the next column with the caption above it" {
    const caption: Tree = .{ .box = .{ .display = .table_caption }, .of = &.{.kept(20)} };
    const cell: Tree = .{ .box = .{ .display = .table_cell, .height = .{ .fixed = 30 } } };
    const row: Tree = .{ .box = .{ .display = .table_row }, .of = &.{cell} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 45 }},
        &.{.{ 100, 20, 100, 30 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{.{ 100, 20, 100, 30 }},
        &.{.{ 100, 20, 100, 30 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(45), .{ .box = .{ .display = .table, .width = .{ .fixed = 100 } }, .of = &.{ caption, row } } }));
}

fn expectRepeats(expected: []const Repeat, tree: Tree) !void {
    var tape: Tape = .{};
    defer tape.deinit(testing.allocator);
    var root = tree;
    root.box.width = .{ .fixed = 200 };
    try root.append(&tape, null);
    try layOut(&tape);
    try testing.expectEqualSlices(Repeat, expected, tape.layout_scratch.?.columns.?.cut.repeats.items);
}

fn tableOf(comptime box: style.Box, comptime parts: []const Tree) Tree {
    comptime var own = box;
    own.display = .table;
    own.width = .{ .fixed = 100 };
    return .{ .box = own, .of = parts };
}

/// A part of a table `height` high, whose break rules are `rules`.
fn partOf(comptime display: style.Display, comptime height: f32, comptime rules: style.columns.Columns) Tree {
    const cell: Tree = .{ .box = .{ .display = .table_cell, .height = .{ .fixed = height } } };
    const row: Tree = .{ .box = .{ .display = .table_row }, .of = &.{cell} };
    const own: Tree = .{ .box = .{ .display = display, .lengths = &.{ .columns = rules } }, .of = if (display == .table_row) row.of else &.{row} };
    return own;
}

test "the header and the footer of a table that no break may go through stand in each of its columns, css-tables-3 §repeated-headers" {
    const header = comptime partOf(.table_header_group, 10, .{ .break_inside = .avoid });
    const footer = comptime partOf(.table_footer_group, 15, .{ .break_inside = .avoid });
    const rows = comptime partOf(.table_row_group, 90, .{});
    const box: style.Box = .{ .height = .{ .fixed = 60 } };
    try expectRepeats(&.{
        .{ .node = 2, .by = .{ .x = 100, .y = 0 } },
        .{ .node = 2, .by = .{ .x = 200, .y = 0 } },
        .{ .node = 8, .by = .{ .x = -200, .y = 15 } },
        .{ .node = 8, .by = .{ .x = -100, .y = 15 } },
    }, .block(box, &two_filled, &.{tableOf(.{}, &.{ header, rows, footer })}));
    // The rows keep the space between them and the header, and the one over
    // the header stays with the table's top.
    try expectRepeats(&.{
        .{ .node = 2, .by = .{ .x = 100, .y = -5 } },
        .{ .node = 2, .by = .{ .x = 200, .y = -5 } },
    }, .block(box, &two_filled, &.{tableOf(.{ .border_spacing = .{ .vertical = 5 } }, &.{ header, rows })}));
    // A table takes the space from the elements around it.
    try expectRepeats(&.{
        .{ .node = 2, .by = .{ .x = 100, .y = -5 } },
        .{ .node = 2, .by = .{ .x = 200, .y = -5 } },
    }, .block(.{ .height = .{ .fixed = 60 }, .border_spacing = .{ .vertical = 5 } }, &two_filled, &.{tableOf(.{}, &.{ header, rows })}));
    // More than a quarter of a column is too much to take from each.
    try expectRepeats(&.{}, .block(box, &two_filled, &.{tableOf(.{}, &.{ comptime partOf(.table_header_group, 16, .{ .break_inside = .avoid }), rows })}));
    try expectRepeats(&.{}, .block(box, &two_filled, &.{tableOf(.{}, &.{ comptime partOf(.table_header_group, 10, .{}), rows })}));
}

test "the rows of a table leave room for its header and footer in each column, and its captions do not, css-tables-3 §repeated-headers" {
    const header = comptime partOf(.table_header_group, 10, .{ .break_inside = .avoid });
    const footer = comptime partOf(.table_footer_group, 15, .{ .break_inside = .avoid });
    const caption = comptime Tree{ .box = .{ .display = .table_caption }, .of = &.{.high(70)} };
    try expectCut(&.{
        &.{ .{ 100, 10, 100, 50 }, .{ 200, 0, 100, 60 } },
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 10 } },
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 10 } },
        &.{.{ 100, 10, 100, 10 }},
        &.{.{ 100, 10, 100, 10 }},
        &.{.{ 100, 10, 100, 10 }},
        &.{ .{ 100, 20, 100, 25 }, .{ 200, 10, 100, 35 } },
        &.{ .{ 100, 20, 100, 25 }, .{ 200, 10, 100, 35 } },
        &.{ .{ 100, 20, 100, 25 }, .{ 200, 10, 100, 35 } },
        &.{.{ 200, 45, 100, 15 }},
        &.{.{ 200, 45, 100, 15 }},
        &.{.{ 200, 45, 100, 15 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{tableOf(.{}, &.{ caption, header, comptime partOf(.table_row_group, 60, .{}), footer })}));
}

test "a footer that no table holds takes the boxes beside it for no rows, css-tables-3 §repeated-headers" {
    const footer = comptime partOf(.table_footer_group, 10, .{ .break_inside = .avoid });
    try expectRepeats(&.{}, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.{ .box = .{ .display = .block }, .of = &.{ footer, .kept(55) } }}));
}

test "the footer of a table stands right under the rows before a forced break, css-tables-3 §repeated-headers" {
    const footer = comptime partOf(.table_footer_group, 10, .{ .break_inside = .avoid });
    try expectRepeats(&.{.{ .node = 6, .by = .{ .x = -100, .y = -10 } }}, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{
        tableOf(.{}, &.{ comptime partOf(.table_row, 20, .{ .break_after = .column }), comptime partOf(.table_row, 30, .{}), footer }),
    }));
}

test "a break goes back into the box before one that a break may not part from it, css-break-3 §4.4" {
    const first: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 100 } }, .of = &.{ .kept(20), .kept(20) } };
    const second: Tree = .block(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 } }, &.{ .columns = .{ .break_before = .avoid } }, &.{});
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 50 }, .{ 100, 0, 100, 40 } },
        &.{ .{ 0, 10, 100, 40 }, .{ 100, 0, 100, 20 } },
        &.{.{ 0, 10, 100, 20 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{.{ 100, 20, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 50 } }, &two_filled, &.{.{ .box = .{ .display = .flex, .direction = .column, .padding = .{ .top = 10 } }, .of = &.{ first, second } }}));
}

test "a break in what goes past a box with a height of its own does not part what comes after the box from it, css-break-3 §4.4" {
    const lengths: style.Lengths = .{ .columns = .{ .break_before = .avoid, .break_inside = .avoid } };
    const last: Tree = .block(.{ .height = .{ .fixed = 30 } }, &lengths, &.{});
    const short: Tree = .{ .box = .{ .display = .block, .height = .{ .fixed = 5 } }, .of = &.{ .kept(10), .kept(10) } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 40 }},
        &.{.{ 100, 0, 100, 5 }},
        &.{.{ 100, 0, 100, 10 }},
        &.{.{ 100, 10, 100, 10 }},
        &.{.{ 100, 5, 100, 30 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(40), short, last }));
    // The break goes back past the box where it may not stand before it.
    var held = short;
    held.box.lengths = &.{ .columns = .{ .break_before = .avoid } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 30 }},
        &.{.{ 100, 0, 100, 10 }},
        &.{.{ 100, 10, 100, 5 }},
        &.{.{ 100, 10, 100, 10 }},
        &.{.{ 100, 20, 100, 10 }},
        &.{.{ 100, 15, 100, 30 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(30), .high(10), held, last }));
}

test "what overflows a box into a new row of nested columns leaves the box after it where it stood, css-break-3 §5.1" {
    try expectCut(&.{
        &.{ .{ 0, 0, 100, 60 }, .{ 100, 0, 100, 5 } },
        &.{.{ 0, 0, 50, 10 }},
        &.{ .{ 0, 0, 50, 60 }, .{ 50, 0, 50, 60 }, .{ 100, 0, 50, 5 }, .{ 150, 0, 50, 5 } },
        &.{.{ 0, 10, 50, 40 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.block(.{}, &two, &.{
        .{ .box = .{ .display = .block, .height = .{ .fixed = 10 } }, .of = &.{.high(130)} },
        .high(40),
    })}));
}

test "a row keeps the break rules of its cells and of what is in them, css-break-3 §3.1" {
    const avoiding: style.Lengths = .{ .columns = .{ .break_before = .avoid, .break_inside = .avoid } };
    const row: Tree = .{ .box = .{ .display = .table_row }, .of = &.{.block(.{ .height = .{ .fixed = 40 } }, &.{ .columns = .{ .break_inside = .avoid } }, &.{})} };
    const cell: Tree = .{ .box = .{ .display = .table_cell, .height = .{ .fixed = 40 }, .lengths = &avoiding } };
    const holder: Tree = .{ .box = .{ .display = .table_cell }, .of = &.{.block(.{ .height = .{ .fixed = 40 } }, &avoiding, &.{})} };
    for ([_]Tree{ cell, holder }) |last| {
        var tape: Tape = .{};
        defer tape.deinit(testing.allocator);
        const root: Tree = .block(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 } }, &two_filled, &.{
            .{ .box = .{ .display = .table, .width = .{ .fixed = 50 } }, .of = &.{ row, row, .{ .box = .{ .display = .table_row }, .of = &.{last} } } },
        });
        try root.append(&tape, null);
        try layOut(&tape);
        for ([_]u32{ 2, 4, 6 }, [_]f32{ 0, 100, 100 }, [_]f32{ 0, 0, 40 }) |row_node, x, y| {
            const rect = tape.nodes.items(.rect)[row_node];
            try testing.expectEqual([2]f32{ x, y }, [2]f32{ rect.x, rect.y });
        }
    }
}

test "a cell with a height of its own goes by the height that its columns make of its content" {
    const cell: Tree = .{ .box = .{ .display = .table_cell, .width = .{ .fixed = 90 }, .height = .{ .fixed = 100 }, .lengths = &two }, .of = &.{.high(150)} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{ .{ 0, 50, 90, 50 }, .{ 100, 0, 90, 50 } },
        &.{ .{ 0, 50, 45, 50 }, .{ 45, 50, 45, 50 }, .{ 100, 0, 45, 25 }, .{ 145, 0, 45, 25 } },
        &.{.{ 100, 50, 100, 20 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{ .high(50), cell, .high(20) }));
}

test "a cell with no table around it goes on in the next column" {
    const content: Tree = .{ .box = .{ .display = .block, .width = .{ .fixed = 50 }, .height = .{ .fixed = 90 } } };
    const parts = &.{ .{ 0, 0, 50, 60 }, .{ 100, 0, 50, 30 } };
    try expectCut(&.{ parts, parts }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.{ .box = .{ .display = .table_cell }, .of = &.{content} }}));
}

test "the cells of a row that a break goes through start at its top" {
    const low: Tree = .{ .box = .{ .display = .table_cell }, .of = &.{.kept(40)} };
    const tall: Tree = .{ .box = .{ .display = .table_cell }, .of = &.{.high(90)} };
    const row: Tree = .{ .box = .{ .display = .table_row }, .of = &.{ low, tall } };
    try expectCut(&.{
        &.{ .{ 0, 0, 50, 60 }, .{ 100, 0, 50, 30 } },
        &.{ .{ 0, 0, 50, 60 }, .{ 100, 0, 50, 30 } },
        &.{ .{ 0, 0, 25, 60 }, .{ 100, 0, 25, 30 } },
        &.{.{ 0, 0, 25, 40 }},
        &.{ .{ 25, 0, 25, 60 }, .{ 125, 0, 25, 30 } },
        &.{ .{ 25, 0, 25, 60 }, .{ 125, 0, 25, 30 } },
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{.{ .box = .{ .display = .table, .width = .{ .fixed = 50 } }, .of = &.{row} }}));
}

const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");

/// Four lines under a box `top` tall, in columns 60 tall.
const FourLines = struct {
    pub const Props = struct {
        top: f32 = 0,
        orphans: i32 = 1,
        widows: i32 = 1,
        line_height: f32 = 20,
        text: []const u8 = "aaaa bbbb cccc dddd eeee ffff gggg hhhh",
        /// How high a float as wide as the column is above them.
        float: f32 = 0,
        avoids_before: bool = false,
        /// How high a box on a line of a flexbox is that the paragraph stands
        /// beside, at the bottom.
        beside: ?f32 = null,
        /// The classes of the columns, and those of the paragraph.
        columns: []const Tape.Class = &.{},
        block: []const Tape.Class = &.{},
    };

    pub fn render(_: *FourLines, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = props.columns, .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{
            .column_count = 2,
            .column_fill = .auto,
            .orphans = props.orphans,
            .widows = props.widows,
        } } });
        defer ui.close(page);
        if (props.float != 0) ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = props.float } }));
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = props.top } }));
        const line = if (props.beside) |height| line: {
            const line = ui.open(.{ .direction = .row, .align_cross = .end });
            ui.close(ui.open(.{ .height = .{ .fixed = height } }));
            break :line line;
        } else null;
        defer if (line) |opened| ui.close(opened);
        const paragraph = ui.openParagraph(.{ .classes = props.block, .display = .block, .width = if (line != null) .{ .fixed = 100 } else .auto, .lengths = if (props.avoids_before) &.{ .columns = .{ .break_before = .avoid } } else null }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write(props.text, .{ .size = 20, .line_height = props.line_height, .wrap = .words });
    }
};

/// A cell 120 wide of three words, each 40 wide, in three columns.
const TextCell = struct {
    pub const Props = struct { height: f32 = 20 };

    pub fn render(_: *TextCell, ui: *Ui, props: Props) !void {
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const cell = ui.openParagraph(.{ .display = .table_cell, .vertical_align = .middle, .width = .{ .fixed = 120 }, .height = .{ .fixed = props.height }, .lengths = &.{ .columns = .{ .column_count = 3, .orphans = 1, .widows = 1 } } }, .{});
        defer ui.closeParagraph(cell);
        ui.write("aaaa bbbb cccc", .{ .size = 20, .line_height = 20, .wrap = .words });
    }
};

test "a cell that holds only text shares its width out to its columns once, css-multicol-1 §3" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TextCell, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const cell = tape.paragraphScratch().?.declared.items[0].node;
    try testing.expectEqual(.{ 0, 0, 120, 20 }, partsOf(tape.nodes.items(.rect)[cell]));
    const pieces = tape.columnScratch().?.cut.piecesOf(cell);
    try testing.expectEqual(3, pieces.len);
    for (pieces, 0..) |piece, k| {
        try testing.expectEqual(k, piece.column);
        try testing.expectEqual(40 * @as(f32, @floatFromInt(k)), piece.by.x);
    }
}

test "a cell aligns its columns by the height that they have, CSS 2.2 §17.5.3" {
    const cell: Tree = .{ .box = .{ .display = .table_cell, .vertical_align = .middle, .height = .{ .fixed = 120 }, .lengths = &two }, .of = &.{.high(100)} };
    try expectCut(&.{
        &.{.{ 0, 0, 200, 120 }},
        &.{.{ 0, 0, 200, 120 }},
        &.{.{ 0, 0, 200, 120 }},
        &.{ .{ 0, 35, 100, 50 }, .{ 100, 35, 100, 50 } },
    }, .block(.{}, &.{}, &.{.{ .box = .{ .display = .table, .width = .{ .fixed = 200 } }, .of = &.{.{ .box = .{ .display = .table_row }, .of = &.{cell} }} }}));

    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TextCell, .{ .height = 60 }, .{ .size = .{ .w = 300, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const n = tape.paragraphScratch().?.declared.items[0].node;
    const pieces = tape.columnScratch().?.cut.piecesOf(n);
    try testing.expectEqual(3, pieces.len);
    // Each piece is a line, which stood 20 below the one before it.
    for (pieces, 0..) |piece, i| try testing.expectEqual(20, tape.nodes.items(.layout)[n].padding.top + 20 * @as(f32, @floatFromInt(i)) + piece.by.y);
}

/// A row in columns 50 tall, whose second cell has three lines 20 tall that
/// stand on the baseline of the higher line in the first.
const BaselineCells = struct {
    pub const Props = struct {};

    pub fn render(_: *BaselineCells, ui: *Ui, _: Props) !void {
        const columns = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 50 }, .lengths = &two_filled });
        defer ui.close(columns);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        for ([_][]const u8{ "a", "b\nb\nb" }, [_]f32{ 40, 20 }) |text, size| {
            const cell = ui.openParagraph(.{ .display = .table_cell }, .{});
            defer ui.closeParagraph(cell);
            ui.write(text, .{ .size = size, .line_height = size });
        }
    }
};

test "a cell of text that a break goes through starts at its top and not at the baseline of its row" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(BaselineCells, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const n = tape.paragraphScratch().?.declared.items[1].node;
    const top = tape.nodes.items(.layout)[n].padding.top;
    try testing.expect(top > 0);
    const pieces = tape.columnScratch().?.cut.piecesOf(n);
    try testing.expectEqual(2, pieces.len);
    try testing.expectEqual(0, top + pieces[0].by.y);
    // The third line is the first of the second column.
    try testing.expectEqual(2, pieces[1].first);
    try testing.expectEqual(0, top + 2 * 20 + pieces[1].by.y);
}

/// A paragraph that stands `top` below the corner, with a box in its line, and
/// a text under it, in the first column of the page or above a box in columns.
const PixelLine = struct {
    pub const Props = struct { top: f32, columns: enum { none, around, below } };

    pub fn render(_: *PixelLine, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .height = .{ .fixed = 150 }, .lengths = if (props.columns == .around) &two_filled else null });
        defer ui.close(page);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = props.top } }));
        {
            const paragraph = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("a", .{ .size = 11, .line_height = 17.3 });
            ui.close(ui.open(.{ .id = .named("inside"), .display = .inline_block, .width = .{ .fixed = 5 }, .height = .{ .fixed = 6 } }));
        }
        ui.write("b", .{ .size = 11, .line_height = 17.3 });
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .lengths = if (props.columns == .below) &two_filled else null }));
    }
};

test "a text and a box in its line stand on the same pixels in a column, above columns, and in a page without them" {
    const window_size: geometry.Size = .{ .w = 300, .h = 200 };
    const inside: Tape.Id = .named("inside");
    for (0..8) |i| {
        const top = 10 + @as(f32, @floatFromInt(i)) / 8;
        errdefer std.debug.print("{d} from the top\n", .{top});
        var found: [3][3]Rect = undefined;
        for (&found, [_]@FieldType(PixelLine.Props, "columns"){ .none, .around, .below }) |*rects, columns| {
            var harness: Harness = .init(testing.allocator, testing.io, .{});
            defer harness.deinit();
            const driver = try harness.openWindow(PixelLine, .{ .top = top, .columns = columns }, .{ .size = window_size });
            rects[0] = (try driver.find(.{ .id = inside })).rect;
            var count: usize = 1;
            for (driver.window.core.scene.segments.items) |*segment| for (segment.records.items) |record| if (record.kind == .glyph) {
                rects[count] = record.rect;
                count += 1;
            };
        }
        try testing.expectEqual(found[0], found[1]);
        try testing.expectEqual(found[0], found[2]);
    }
}

test "a break leaves as many lines before it as orphans asks and after it as widows asks, css-break-3 §3.3" {
    const Case = struct { props: FourLines.Props, pieces: []const [3]u32 };
    for ([_]Case{
        .{ .props = .{ .top = 0, .orphans = 1, .widows = 1 }, .pieces = &.{ .{ 0, 3, 0 }, .{ 3, 4, 1 } } },
        .{ .props = .{ .top = 0, .orphans = 1, .widows = 2 }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } } },
        .{ .props = .{ .top = 20, .orphans = 2, .widows = 2 }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } } },
        .{ .props = .{ .top = 20, .orphans = 3, .widows = 1 }, .pieces = &.{ .{ 0, 3, 1 }, .{ 3, 4, 2 } } },
        // Four lines are too few for both, so those above the break come first.
        .{ .props = .{ .orphans = 2, .widows = 3 }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } } },
        // The rule for lines goes before the one of `avoid` (§4.4).
        .{ .props = .{ .top = 20, .orphans = 3, .widows = 1, .avoids_before = true }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } } },
        // The same beside another box on a line of a flexbox, and where the
        // line starts its column but the paragraph stands lower.
        .{ .props = .{ .top = 20, .orphans = 3, .widows = 1, .avoids_before = true, .beside = 0 }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } } },
        .{ .props = .{ .top = 0, .orphans = 3, .widows = 1, .beside = 100 }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } } },
        // The box stays above a break between its top and the line that a
        // float holds down (§4.1).
        .{ .props = .{ .top = 10, .float = 55 }, .pieces = &.{ .{ 0, 3, 1 }, .{ 3, 4, 2 } } },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(FourLines, case.props, .{ .size = .{ .w = 300, .h = 200 } });
        const tape = &driver.window.core.views.items(.tape)[0];
        const pieces = tape.columnScratch().?.cut.piecesOf(tape.paragraphScratch().?.declared.items[0].node);
        try testing.expectEqual(case.pieces.len, pieces.len);
        for (case.pieces, pieces) |expected, piece| try testing.expectEqual(expected, .{ piece.first, piece.end, piece.column });
    }
}

/// Lines in balanced columns.
const FewLines = struct {
    pub const Props = struct {
        text: []const u8,
        /// The lines of a paragraph under it.
        after: []const u8 = "",
        count: u16,
        orphans: ?i32 = null,
        widows: ?i32 = null,
    };

    pub fn render(_: *FewLines, ui: *Ui, props: Props) !void {
        const columns = ui.open(.{ .id = .named("columns"), .display = .block, .width = .{ .fixed = 300 }, .lengths = &.{ .columns = .{ .column_count = props.count, .orphans = props.orphans, .widows = props.widows } } });
        defer ui.close(columns);
        for ([_][]const u8{ props.text, props.after }) |text| {
            if (text.len == 0) continue;
            const paragraph = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write(text, .{ .size = 20, .line_height = 20 });
        }
    }
};

test "a paragraph with fewer lines than its orphans and widows breaks after the orphans, unless it asks for more widows, css-break-3 §3.3" {
    const three = "a\nb\nc";
    const five = "a\nb\nc\nd\ne";
    for ([_]struct { FewLines.Props, f32 }{
        .{ .{ .text = three, .count = 2 }, 40 },
        .{ .{ .text = three, .count = 3 }, 40 },
        .{ .{ .text = five, .count = 3 }, 40 },
        // The first one breaks though a taller row would keep it whole.
        .{ .{ .text = three, .after = "d", .count = 2 }, 40 },
        .{ .{ .text = three, .count = 2, .orphans = 3, .widows = 1 }, 60 },
        .{ .{ .text = three, .count = 2, .orphans = 4, .widows = 1 }, 60 },
        .{ .{ .text = three, .count = 2, .orphans = 1, .widows = 3 }, 60 },
        .{ .{ .text = three, .count = 3, .orphans = 1, .widows = 1 }, 20 },
    }) |case| {
        errdefer std.log.err("{any}", .{case[0]});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(FewLines, case[0], .{ .size = .{ .w = 400, .h = 200 } });
        try testing.expectEqual(case[1], (try driver.find(.{ .id = .named("columns") })).rect.h);
    }
}

/// Three lines in columns inside a column, which leaves the first row of them
/// 40 of its 100 pixels.
const ShortRow = struct {
    pub const Props = struct {
        /// How high a box above the lines is, and whether no break may go
        /// through it.
        above: f32 = 0,
        is_kept: bool = false,
        /// Whether no break may go before the columns.
        is_held: bool = false,
        line_height: f32 = 20,
        orphans: ?i32 = null,
    };

    pub fn render(_: *ShortRow, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 600 }, .height = .{ .fixed = 100 }, .lengths = &two_filled });
        defer ui.close(page);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 60 } }));
        const columns = ui.open(.{ .display = .block, .lengths = &.{ .columns = .{ .column_count = 3, .column_fill = .auto, .break_before = if (props.is_held) .avoid else .auto } } });
        defer ui.close(columns);
        if (props.above != 0) ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = props.above }, .lengths = if (props.is_kept) &.{ .columns = .{ .break_inside = .avoid } } else null }));
        const paragraph = ui.openParagraph(.{ .display = .block, .lengths = &.{ .columns = .{ .orphans = props.orphans } } }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("aa\nbb\ncc", .{ .size = 20, .line_height = props.line_height });
    }
};

test "lines go to the next column around where a short row keeps too few of them together, css-break-3 §4.4" {
    const Case = struct { props: ShortRow.Props, pieces: []const [3]u32, first_row: f32 };
    for ([_]Case{
        // A break before the columns keeps every rule.
        .{ .props = .{ .orphans = 3 }, .pieces = &.{}, .first_row = 100 },
        .{ .props = .{ .orphans = 4 }, .pieces = &.{}, .first_row = 100 },
        // The row goes on without lines to its third column.
        .{ .props = .{ .orphans = 3, .above = 30 }, .pieces = &.{.{ 0, 3, 3 }}, .first_row = 40 },
        // No column holds three of these.
        .{ .props = .{ .orphans = 3, .line_height = 40 }, .pieces = &.{ .{ 0, 1, 0 }, .{ 1, 2, 1 }, .{ 2, 3, 2 } }, .first_row = 40 },
        // Two orphans stay together, and the one line that is left goes on.
        .{ .props = .{}, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 3, 1 } }, .first_row = 40 },
        .{ .props = .{ .above = 30 }, .pieces = &.{ .{ 0, 2, 1 }, .{ 2, 3, 2 } }, .first_row = 40 },
        .{ .props = .{ .line_height = 40 }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 3, 1 } }, .first_row = 100 },
        // No break between the rows keeps the rule that the box above broke.
        .{ .props = .{ .above = 50, .is_kept = true, .is_held = true }, .pieces = &.{ .{ 0, 2, 2 }, .{ 2, 3, 3 } }, .first_row = 40 },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(ShortRow, case.props, .{ .size = .{ .w = 700, .h = 200 } });
        const tape = &driver.window.core.views.items(.tape)[0];
        const scratch = tape.columnScratch().?;
        const pieces = scratch.cut.piecesOf(tape.paragraphScratch().?.declared.items[0].node);
        try testing.expectEqual(case.first_row, scratch.all()[1].rows.items[0].limit);
        try testing.expectEqual(case.pieces.len, pieces.len);
        for (case.pieces, pieces) |expected, piece| try testing.expectEqual(expected, .{ piece.first, piece.end, piece.column });
    }
}

test "text-box-trim cuts the lines at both ends of every column of the container that sets it, and of a box that breaks with whole edges, css-inline-3 §5.3" {
    // A line of 40 has 10 above its text and 10 below, so a column holds two
    // that are cut at both ends of it, and one that is not. The empty box above
    // the paragraph leaves the first column of the container none to cut.
    const two_each: []const [3]u32 = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } };
    const one_first: []const [3]u32 = &.{ .{ 0, 1, 0 }, .{ 1, 3, 1 }, .{ 3, 4, 2 } };
    const one_each: []const [3]u32 = &.{ .{ 0, 1, 0 }, .{ 1, 2, 1 }, .{ 2, 3, 2 }, .{ 3, 4, 3 } };
    const trims: []const Tape.Class = comptime &.{.fromName("trims")};
    const Case = struct { props: FourLines.Props, pieces: []const [3]u32 };
    for ([_]Case{
        .{ .props = .{}, .pieces = one_each },
        .{ .props = .{ .columns = trims }, .pieces = one_first },
        .{ .props = .{ .top = 50, .columns = trims }, .pieces = &.{ .{ 0, 2, 1 }, .{ 2, 4, 2 } } },
        .{ .props = .{ .block = trims }, .pieces = one_each },
        .{ .props = .{ .columns = trims, .block = trims }, .pieces = one_each },
        .{ .props = .{ .block = comptime &.{ .fromName("trims"), .fromName("whole") } }, .pieces = two_each },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var props = case.props;
        props.line_height = 40;
        const driver = try harness.openWindow(FourLines, props, .{ .size = .{ .w = 800, .h = 200 }, .sheet = ".trims { text-box-trim: trim-both } .whole { box-decoration-break: clone }" });
        const tape = &driver.window.core.views.items(.tape)[0];
        const pieces = tape.columnScratch().?.cut.piecesOf(tape.paragraphScratch().?.declared.items[0].node);
        errdefer std.debug.print("columns {d}, block {d}\n", .{ case.props.columns.len, case.props.block.len });
        try testing.expectEqual(case.pieces.len, pieces.len);
        for (case.pieces, pieces) |expected, piece| try testing.expectEqual(expected, .{ piece.first, piece.end, piece.column });
    }
}

test "a clamp has no effect on a container of columns, css-overflow-4 §line-clamp" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(FourLines, .{ .columns = &.{.named("clamped")} }, .{ .size = .{ .w = 300, .h = 200 }, .sheet = ".clamped { line-clamp: 2 }" });
    const tape = &driver.window.core.views.items(.tape)[0];
    const pieces = tape.columnScratch().?.cut.piecesOf(tape.paragraphScratch().?.declared.items[0].node);
    try testing.expectEqual(2, pieces.len);
    try testing.expectEqual(4, pieces[1].end);
}

/// Four paragraphs of a line in two columns of the class `clamped`, over a
/// float 100 high.
const ClampedColumns = struct {
    pub const Props = struct {};

    pub fn render(_: *ClampedColumns, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = comptime &.{.fromName("clamped")}, .display = .block, .width = .{ .fixed = 200 }, .lengths = &.{ .columns = .{ .column_count = 2 } } });
        defer ui.close(page);
        for (0..4) |_| {
            const paragraph = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("aaaa", .{ .size = 16, .line_height = 20 });
        }
        ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .fixed = 10 }, .height = .{ .fixed = 100 } }));
    }
};

test "a clamp hides no block and no float of a container of columns, css-overflow-4 §line-clamp" {
    var rects: [2]std.ArrayList(Rect) = @splat(.empty);
    defer for (&rects) |*list| list.deinit(testing.allocator);
    for (&rects, [_][]const u8{ ".clamped { line-clamp: none }", ".clamped { line-clamp: 2 }" }) |*list, sheet| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(ClampedColumns, .{}, .{ .size = .{ .w = 300, .h = 200 }, .sheet = sheet });
        try list.appendSlice(testing.allocator, driver.window.core.views.items(.tape)[0].nodes.items(.rect));
    }
    // The four lines and the float are 180 high.
    try testing.expectEqual(90, rects[0].items[0].h);
    try testing.expectEqualSlices(Rect, rects[0].items, rects[1].items);
}

test "a box beside a float that goes over to the next column takes the room that it leaves, CSS 2.2 §9.5" {
    const avoiding: style.Lengths = .{ .columns = .{ .break_inside = .avoid } };
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .margin = .{ .top = .{ .fixed = 10 } }, .width = .{ .fixed = 40 }, .height = .{ .fixed = 50 }, .lengths = &avoiding } };
    const beside: Tree = .{ .box = .{ .display = .flow_root, .height = .{ .fixed = 40 } } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 20 }},
        &.{.{ 100, 0, 40, 50 }},
        &.{.{ 0, 20, 100, 40 }},
        &.{.{ 140, 0, 60, 40 }},
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(20), float, beside, beside }));
}

test "a formatting context goes on under the floats of each column that leave it no room, CSS 2.2 §9.5" {
    const avoiding: style.Lengths = .{ .columns = .{ .break_inside = .avoid } };
    const wide = struct {
        fn float(height: f32) Tree {
            return .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = height }, .lengths = &avoiding } };
        }

        fn root(height: f32, children: []const Tree) Tree {
            return .{ .box = .{ .display = .flow_root, .width = .{ .fixed = 100 }, .height = .{ .fixed = height } }, .of = children };
        }
    };
    const filled: style.Box = .{ .height = .{ .fixed = 60 } };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 20, 100, 40 }, .{ 200, 0, 100, 10 } },
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 20, 100, 40 }, .{ 200, 0, 100, 10 } },
    }, .block(filled, &two_filled, &.{ .high(50), wide.float(20), wide.root(60, &.{.high(60)}) }));
    // One that fills a column has it go on in the next.
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 100, 0, 100, 60 }},
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 60, 100, 0 }, .{ 200, 0, 100, 40 } },
    }, .block(filled, &two_filled, &.{ .high(50), wide.float(60), wide.root(50, &.{}) }));
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 100, 0, 100, 60 }},
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 60, 100, 0 }, .{ 200, 0, 100, 30 } },
        &.{.{ 0, 50, 100, 10 }},
        &.{.{ 200, 0, 100, 20 }},
    }, .block(filled, &two_filled, &.{ .high(50), wide.float(60), wide.root(40, &.{ .high(10), .kept(20) }) }));
    // One that goes over goes under it too, as does what is in it.
    var kept = wide.root(40, &.{.high(30)});
    kept.box.lengths = &avoiding;
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{.{ 100, 20, 100, 40 }},
        &.{.{ 100, 20, 100, 30 }},
    }, .block(filled, &two_filled, &.{ .high(50), wide.float(20), kept }));
    // One longer than a column has it go on under its end.
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{ .{ 100, 0, 100, 60 }, .{ 200, 0, 100, 20 } },
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 60, 100, 0 }, .{ 200, 20, 100, 30 } },
        &.{ .{ 0, 50, 100, 10 }, .{ 100, 60, 100, 0 }, .{ 200, 20, 100, 30 } },
    }, .block(filled, &two_filled, &.{ .high(50), wide.float(80), wide.root(40, &.{.high(40)}) }));
    // A box that has room beside it does not go under.
    var slim = wide.float(20);
    slim.box.width = .{ .fixed = 40 };
    var beside = wide.root(60, &.{});
    beside.box.width = .{ .fixed = 60 };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 100, 0, 40, 20 }},
        &.{ .{ 40, 50, 60, 10 }, .{ 140, 0, 60, 50 } },
    }, .block(filled, &two_filled, &.{ .high(50), slim, beside }));
    // One that ends with the column sends it to the next, under the float
    // that is there.
    slim.box.width = .{ .fixed = 50 };
    var taller = slim;
    taller.box.height = .{ .fixed = 30 };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 40 }},
        &.{.{ 0, 40, 50, 20 }},
        &.{.{ 150, 0, 50, 30 }},
        &.{.{ 100, 30, 100, 20 }},
        &.{.{ 100, 30, 100, 20 }},
    }, .block(filled, &two_filled, &.{ .high(40), slim, taller, wide.root(20, &.{.high(20)}) }));
    // One that starts lower than the box does does not hold it down.
    slim.box.width = .{ .fixed = 60 };
    var lower = slim;
    lower.box.float = .right;
    var short = wide.root(20, &.{});
    short.box.width = .{ .fixed = 40 };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 45 }},
        &.{.{ 100, 0, 60, 20 }},
        &.{.{ 140, 20, 60, 20 }},
        &.{ .{ 60, 45, 40, 15 }, .{ 160, 0, 40, 5 } },
    }, .block(filled, &two_filled, &.{ .high(45), slim, lower, short }));
}

test "a box with its own edges in each column stands under the float that its formatting context is under, css-break-3 §5.4" {
    const avoiding: style.Lengths = .{ .columns = .{ .break_inside = .avoid } };
    const cloning: style.Lengths = .{ .columns = .{ .box_decoration_break = .clone } };
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .lengths = &avoiding } };
    const cloned: Tree = .{ .box = .{ .display = .block, .padding = .{ .top = 5, .bottom = 5 }, .lengths = &cloning }, .of = &.{.high(40)} };
    const root: Tree = .{ .box = .{ .display = .flow_root, .width = .{ .fixed = 100 } }, .of = &.{cloned} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 45 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{ .{ 0, 45, 100, 15 }, .{ 100, 20, 100, 40 }, .{ 200, 0, 100, 15 } },
        &.{ .{ 0, 45, 100, 15 }, .{ 100, 20, 100, 40 }, .{ 200, 0, 100, 15 } },
        &.{ .{ 0, 50, 100, 5 }, .{ 100, 25, 100, 30 }, .{ 200, 5, 100, 5 } },
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(45), float, root }));
    // The edges of a box around it are over it once, in the room beside the
    // float, where they go above the float's end.
    const inside: Tree = .{ .box = .{ .display = .flow_root, .width = .{ .fixed = 100 } }, .of = &.{.high(40)} };
    const around: Tree = .{ .box = cloned.box, .of = &.{inside} };
    try expectCut(&.{
        &.{.{ 0, 0, 100, 45 }},
        &.{.{ 100, 0, 100, 20 }},
        &.{ .{ 0, 45, 100, 15 }, .{ 100, 0, 100, 60 } },
        &.{ .{ 0, 50, 100, 5 }, .{ 100, 20, 100, 35 } },
        &.{ .{ 0, 50, 100, 5 }, .{ 100, 20, 100, 35 } },
    }, .block(.{ .height = .{ .fixed = 60 } }, &two_filled, &.{ .high(45), float, around }));
}

test "a float and the formatting context beside it move on together, css-break-3 §4.1" {
    const floating: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } } };
    const slim: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 100 } } };
    const root: Tree = .{ .box = .{ .display = .flow_root, .width = .{ .fixed = 80 }, .height = .{ .fixed = 100 }, .lengths = &.{ .columns = .{ .break_inside = .avoid } } } };
    // Nothing parts the top of the box from the context, which has no room.
    try expectCut(&.{
        &.{.{ 0, 0, 100, 50 }},
        &.{.{ 0, 50, 100, 40 }},
        &.{.{ 100, 0, 100, 100 }},
        &.{.{ 100, 0, 20, 100 }},
        &.{.{ 120, 0, 80, 100 }},
    }, .block(.{ .height = .{ .fixed = 100 } }, &two_filled, &.{ .high(50), floating, .{ .box = .{ .display = .block, .clear = .both }, .of = &.{ slim, root } } }));
}

test "a formatting context stands where the last height of its columns has it, CSS 2.2 §9.5" {
    const float: Tree = .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .lengths = &.{ .columns = .{ .break_inside = .avoid } } } };
    const root: Tree = .{ .box = .{ .display = .flow_root, .width = .{ .fixed = 50 } }, .of = &.{ .high(15), .kept(30) } };
    // The columns start 64.5 high, where the float goes to the second and the
    // box on under it, and grow until the float stays in the first.
    try expectCut(&.{
        &.{.{ 0, 0, 50, 45 }},
        &.{.{ 0, 45, 50, 20 }},
        &.{ .{ 0, 65, 50, 15 }, .{ 50, 0, 50, 30 } },
        &.{.{ 0, 65, 50, 15 }},
        &.{.{ 50, 0, 50, 30 }},
        &.{.{ 50, 30, 50, 40 }},
        &.{.{ 100, 0, 50, 44 }},
        &.{.{ 150, 0, 50, 64 }},
    }, .block(.{}, &.{ .columns = .{ .column_count = 4 } }, &.{ .high(45), float, root, .kept(40), .kept(44), .kept(64) }));
}

/// Columns with a text beside a float that goes to the second.
const TextBeside = struct {
    pub const Props = struct {};

    pub fn render(_: *TextBeside, ui: *Ui, _: Props) !void {
        const columns = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &two_filled });
        defer ui.close(columns);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 40 } }));
        ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .lengths = &.{ .columns = .{ .break_inside = .avoid } } }));
        ui.write("aaaa bbbb cccc", .{ .size = 20, .line_height = 20, .wrap = .words });
    }
};

test "a text goes on beside the float that goes to the next column with it, CSS 2.2 §9.5" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TextBeside, .{}, .{ .size = .{ .w = 400, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const rects = tape.nodes.items(.rect);
    const n = rects.len - 1;
    try testing.expectEqual(.text, tape.nodes.items(.kind)[n]);
    try testing.expectEqual(.{ 100, 0, 40, 30 }, partsOf(rects[n - 1]));
    try testing.expectEqual(.{ 100, 0, 100, 60 }, partsOf(rects[n]));
}

const BesideColumns = struct {
    pub const Props = struct {};

    pub fn render(_: *BesideColumns, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .align_cross = .baseline });
        defer ui.close(row);
        writeLine(ui);
        const columns = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &two_filled });
        defer ui.close(columns);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 60 } }));
        writeLine(ui);
    }

    fn writeLine(ui: *Ui) void {
        const paragraph = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("aaaa", .{ .size = 20, .line_height = 20 });
    }
};

test "columns align by the highest line in any of them, css-align-3 §9.1" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(BesideColumns, .{}, .{ .size = .{ .w = 400, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const found = tape.paragraphScratch().?.declared.items;
    const rects = tape.nodes.items(.rect);
    // The second line stands at the top of the second column.
    try testing.expectEqual(Point{ .x = rects[found[0].node].w + 100, .y = rects[found[0].node].y }, Point{ .x = rects[found[1].node].x, .y = rects[found[1].node].y });
}

/// A line beside a column of two lines, the second of which stands `up` above
/// the end of the first.
const Overlapping = struct {
    pub const Props = struct { alignment: style.AlignCross, up: f32 };

    pub fn render(_: *Overlapping, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .align_cross = props.alignment, .padding = .{ .top = 50 } });
        defer ui.close(row);
        BesideColumns.writeLine(ui);
        const columns = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &two_filled });
        defer ui.close(columns);
        BesideColumns.writeLine(ui);
        {
            const second = ui.open(.{ .display = .block, .margin = .{ .top = .{ .fixed = -props.up } } });
            defer ui.close(second);
            BesideColumns.writeLine(ui);
        }
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 60 } }));
    }
};

test "columns align by the first or the last box in each, wherever it stands, css-align-3 §9.1" {
    for ([_]style.AlignCross{ .baseline, .last_baseline }, [_]usize{ 1, 2 }) |alignment, line| for ([_]f32{ 0, 30 }) |up| {
        errdefer std.debug.print("{t}, {d} up\n", .{ alignment, up });
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Overlapping, .{ .alignment = alignment, .up = up }, .{ .size = .{ .w = 400, .h = 200 } });
        const tape = &driver.window.core.views.items(.tape)[0];
        const found = tape.paragraphScratch().?.declared.items;
        const rects = tape.nodes.items(.rect);
        try testing.expectEqual(rects[found[line].node].y, rects[found[0].node].y);
    };
}

/// Columns two lines high, whose paragraph holds a relative inline box of
/// three lines with an absolute box as large as its containing block.
const SpanAcross = struct {
    pub const Props = struct {};

    pub fn render(_: *SpanAcross, ui: *Ui, _: Props) !void {
        const columns = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 50 }, .lengths = &two_filled });
        defer ui.close(columns);
        const paragraph = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(paragraph);
        ui.styleText(.{ .size = 20, .line_height = 20 });
        ui.write("aa", .{});
        const span = ui.open(.{ .display = .@"inline", .position = .relative });
        defer ui.close(span);
        ui.write("bbbb\ncc\ndddddd", .{});
        ui.close(ui.open(.{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .right = .{ .fixed = 0 }, .bottom = .{ .fixed = 0 }, .left = .{ .fixed = 0 } } }));
    }
};

test "the containing block of an inline box goes over the columns that its lines are in, css-position-3 §2.1" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(SpanAcross, .{}, .{ .size = .{ .w = 400, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const fragments = tape.columnScratch().?.cut.fragmentsOf(tape.positionScratch().?.outs.items[0]);
    try testing.expectEqual(2, fragments.len);
    // The room under the second line, which holds no third, is in it too.
    try testing.expectEqual(Rect{ .x = 20, .y = 0, .w = 40, .h = 50 }, fragments[0].rect);
    try testing.expectEqual(Rect{ .x = 120, .y = 0, .w = 40, .h = 20 }, fragments[1].rect);
}

/// A box 80 tall in columns 50 tall, which a sheet says will have a position,
/// with an absolute box at its bottom.
const WillContain = struct {
    pub const Props = struct {};

    pub fn render(_: *WillContain, ui: *Ui, _: Props) !void {
        const columns = ui.open(.{ .classes = &.{.named("columns")} });
        defer ui.close(columns);
        const block = ui.open(.{ .classes = &.{.named("will")} });
        defer ui.close(block);
        ui.close(ui.open(.{ .id = .named("out"), .classes = &.{.named("out")} }));
    }
};

test "a box whose will-change names position contains an absolute box in the column that it ends in (css-will-change-1 §3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(WillContain, .{}, .{
        .size = .{ .w = 400, .h = 200 },
        .sheet = ".columns { display: block; width: 200px; height: 50px; columns: 2; column-gap: 0; column-fill: auto } .will { display: block; margin-left: 10px; height: 80px; will-change: position } .out { display: block; position: absolute; left: 0; bottom: 0; width: 10px; height: 10px }",
    });
    try testing.expectEqual(Rect{ .x = 110, .y = 20, .w = 10, .h = 10 }, (try driver.find(.{ .id = .named("out") })).rect);
}

/// A fixed box in a relative one in the box that contains it, which is relative
/// too, in columns 50 tall.
const OffsetInside = struct {
    pub const Props = struct {};

    pub fn render(_: *OffsetInside, ui: *Ui, _: Props) !void {
        const columns = ui.open(.{ .classes = &.{.named("columns")} });
        defer ui.close(columns);
        const around = ui.open(.{ .classes = &.{.named("around")} });
        defer ui.close(around);
        const holder = ui.open(.{ .classes = &.{.named("holder")} });
        defer ui.close(holder);
        ui.close(ui.open(.{ .classes = &.{.named("out")} }));
    }
};

test "a relative offset inside the containing block of a box out of flow moves the box before the break, css-break-3 §5.1" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(OffsetInside, .{}, .{
        .size = .{ .w = 400, .h = 200 },
        .sheet = ".columns { display: block; width: 200px; height: 50px; columns: 2; column-gap: 0; column-fill: auto } .around { display: block; position: relative; top: 5px; will-change: transform } .holder { display: block; position: relative; top: 40px; left: 10px } .out { display: block; position: fixed; width: 50px; height: 60px }",
    });
    const tape = &driver.window.core.views.items(.tape)[0];
    const fragments = tape.columnScratch().?.cut.fragmentsOf(tape.positionScratch().?.outs.items[0]);
    try testing.expectEqual(2, fragments.len);
    // The offset of the box that contains it moves both parts.
    try testing.expectEqual(Rect{ .x = 10, .y = 45, .w = 50, .h = 10 }, fragments[0].rect);
    try testing.expectEqual(Rect{ .x = 110, .y = 5, .w = 50, .h = 50 }, fragments[1].rect);
}

/// Columns in a box out of flow, which is itself in columns, or on a line in
/// that box.
const ColumnsInside = struct {
    pub const Props = struct { is_on_line: bool };

    pub fn render(_: *ColumnsInside, ui: *Ui, props: Props) !void {
        const columns = ui.open(.{ .classes = &.{.named("columns")} });
        defer ui.close(columns);
        const around = ui.open(.{ .classes = &.{.named("around")} });
        defer ui.close(around);
        const out = ui.open(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = if (props.is_on_line) 0 else 30 } }, .classes = &.{.named("out")} });
        defer ui.close(out);
        const line = if (props.is_on_line) ui.openParagraph(.{ .width = .fill }, .{}) else null;
        defer if (line) |opened| ui.close(opened);
        const inside = ui.open(.{ .display = if (props.is_on_line) .inline_block else .block, .classes = &.{.named("inside")} });
        defer ui.close(inside);
        for (0..4) |at| ui.close(ui.open(.{ .id = .index(at), .classes = &.{.named("block")} }));
    }
};

test "columns in a box out of flow have the height that their content gives them, css-multicol-1 §7" {
    const sheet = ".columns { display: block; width: 200px; height: 50px; columns: 2; column-gap: 0; column-fill: auto } .around { display: block; position: relative } .out { display: block; width: 100px } .inside { width: 100px; columns: 2; column-gap: 0 } .block { display: block; height: 20px }";
    const Case = struct { bool, [4][2]f32 };
    for ([_]Case{
        // They go on in the next column, and each part of them balances.
        .{ false, .{ .{ 0, 30 }, .{ 50, 30 }, .{ 100, 0 }, .{ 150, 0 } } },
        // They stay whole on the line, where nothing limits them.
        .{ true, .{ .{ 0, 0 }, .{ 0, 20 }, .{ 50, 0 }, .{ 50, 20 } } },
    }) |case| {
        const is_on_line, const places = case;
        errdefer std.debug.print("on a line: {}\n", .{is_on_line});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(ColumnsInside, .{ .is_on_line = is_on_line }, .{ .size = .{ .w = 400, .h = 200 }, .sheet = sheet });
        for (places, 0..) |place, at| try testing.expectEqual(Rect{ .x = place[0], .y = place[1], .w = 50, .h = 20 }, (try driver.find(.{ .id = .index(at) })).rect);
    }
}

test "a box with a filter contains a fixed box over the columns that it goes on in, filter-effects-1 §5" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(WillContain, .{}, .{
        .size = .{ .w = 400, .h = 200 },
        .sheet = ".columns { display: block; width: 200px; height: 50px; columns: 2; column-gap: 0; column-fill: auto } .will { display: block; margin-left: 10px; height: 80px; filter: blur(0) } .out { display: block; position: fixed; left: 0; bottom: 0; width: 10px; height: 10px }",
    });
    try testing.expectEqual(Rect{ .x = 110, .y = 20, .w = 10, .h = 10 }, (try driver.find(.{ .id = .named("out") })).rect);
}

const LetterColumns = struct {
    /// What the container holds: a block for each column, the same with a
    /// float between them, or the letters themselves.
    pub const Props = struct { content: enum { blocks, floats, letters } };

    pub fn render(_: *LetterColumns, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const classes: []const Tape.Class = &.{.named("columns")};
        if (props.content == .letters) {
            const columns = ui.openParagraph(.{ .display = .block, .classes = classes }, .{});
            defer ui.closeParagraph(columns);
            return ui.write("A\nA\nA\nA", .{ .size = 13.25, .line_height = 16 });
        }
        const columns = ui.open(.{ .classes = classes });
        defer ui.close(columns);
        for ([_]Tape.Class{ .named("first"), .named("next") }) |class| {
            const block = ui.open(.{ .classes = &.{class} });
            defer ui.close(block);
            if (props.content == .floats) ui.close(ui.open(.{ .display = .block, .float = .left }));
            const paragraph = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("A\nA", .{ .size = 13.25, .line_height = 16 });
        }
    }
};

test "a container that is as wide as its columns keeps them all where its edge stands on a device pixel" {
    for ([_]LetterColumns.Props{ .{ .content = .blocks }, .{ .content = .floats }, .{ .content = .letters } }) |props| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        // Two digits are 13.25 pixels wide, and the box is on 13.
        const driver = try harness.openWindow(LetterColumns, props, .{
            .size = .{ .w = 400, .h = 200 },
            .sheet = ".columns { display: block; float: left; columns: 2 1ch; column-gap: 0; height: 40px; column-fill: auto; font-size: 13.25px } .first, .next { display: block } .next { break-before: column }",
        });
        const tape = &driver.window.core.views.items(.tape)[0];
        errdefer std.debug.print("{t}\n", .{props.content});
        try testing.expectEqual(1, tape.columnScratch().?.all().len);
        const container = &tape.columnScratch().?.all()[0];
        try testing.expectEqual(13, tape.nodes.items(.rect)[container.node].w);
        try testing.expectEqual(2, container.count);
        try testing.expectEqual(2, container.columns.items.len);
    }
}

const ItemOverColumns = struct {
    pub const Props = struct {};

    pub fn render(_: *ItemOverColumns, ui: *Ui, _: Props) !void {
        const columns = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &two_filled });
        defer ui.close(columns);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 45 } }));
        const item = ui.open(.{ .classes = &.{.named("item")} });
        defer ui.close(item);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 } }));
        const paragraph = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("aaaa", .{ .size = 20, .line_height = 20 });
    }
};

test "the marker of a list item stands in the column of the item's first line, css-lists-3 §3.4" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(ItemOverColumns, .{}, .{ .size = .{ .w = 400, .h = 200 }, .sheet = ".item { display: list-item; list-style-type: disc; font-size: 20px; line-height: 20px }" });
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[0];
    const nodes = tape.nodes.slice();
    const marker: u32 = for (0..nodes.len) |n| {
        if (Tape.generatedOf(nodes, @intCast(n)) == .marker) break @intCast(n);
    } else return error.TestUnexpectedResult;
    const rects = nodes.items(.rect);
    // The first box in the item stands in the first column.
    try testing.expectEqual(Point{ .x = 0, .y = 45 }, Point{ .x = rects[marker + 2].x, .y = rects[marker + 2].y });
    try testing.expectEqual(Point{ .x = 100, .y = 0 }, Point{ .x = rects[marker].x + rects[marker].w, .y = rects[marker].y });
    // The bullet is painted before the item's content there as well.
    const run = tape.texts.items[nodes.items(.payload)[marker + 1]];
    const bullet = core.scene.segments.items[0].records.items[run.first_record];
    try testing.expectEqual(.quad, bullet.kind);
    try testing.expect(bullet.rect.x < 100 - 7);
}

const FloatInLines = struct {
    pub const Props = struct { before: []const u8, after: []const u8, float: [2]f32, avoids: bool = false, is_styled: bool = false };

    pub fn render(_: *FloatInLines, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_count = 3, .column_fill = .auto, .orphans = 1, .widows = 2 } } });
        defer ui.close(page);
        const paragraph = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(paragraph);
        if (props.is_styled) ui.styleText(.{ .spacing = &.{ .wrapping = .{ .collapse = .preserve_breaks, .mode = .wrap } } });
        ui.write(props.before, .{ .size = 20, .line_height = 20, .wrap = .words });
        ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .fixed = props.float[0] }, .height = .{ .fixed = props.float[1] }, .lengths = if (props.avoids) &.{ .columns = .{ .break_inside = .avoid } } else null }));
        if (props.after.len != 0) ui.write(props.after, .{ .size = 20, .line_height = 20, .wrap = .words });
    }
};

test "a float in a paragraph goes with the lines around it, and the lines that it leaves no room stand under it" {
    for ([_]struct { props: FloatInLines.Props, pieces: []const [3]u32, float: [2]u32 }{
        .{ .props = .{ .before = "", .after = "aaaa bbbb cccc dddd eeee ffff", .float = .{ 100, 90 } }, .pieces = &.{ .{ 0, 1, 1 }, .{ 1, 3, 2 } }, .float = .{ 0, 1 } },
        // The widows take the third line over, and the float beside it.
        .{ .props = .{ .before = "aaaa bbbb cccc dddd eeee ", .after = "ffff gggg hhhh", .float = .{ 0, 10 } }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 4, 1 } }, .float = .{ 1, 1 } },
        // The float ends where a column does, and the lines go to the next.
        .{ .props = .{ .before = "", .after = "aaaa bbbb cccc dddd eeee ffff", .float = .{ 100, 120 } }, .pieces = &.{.{ 0, 3, 2 }}, .float = .{ 0, 1 } },
        // The column ends between the top of the box and its first line.
        .{ .props = .{ .before = "", .after = "aaaa bbbb cccc dddd eeee ffff", .float = .{ 100, 50 } }, .pieces = &.{.{ 0, 3, 1 }}, .float = .{ 0, 0 } },
        // The float after the last forced break stands on no line, so the
        // widows are the two above it.
        .{ .props = .{ .before = "aaaa\nbbbb\ncccc\ndddd\n", .after = "", .float = .{ 10, 10 }, .is_styled = true }, .pieces = &.{ .{ 0, 2, 0 }, .{ 2, 5, 1 } }, .float = .{ 1, 1 } },
        // The two lines above the break have all of the width, since the
        // float that they went around has no room beside them.
        .{ .props = .{ .before = "aaaa bbbb ", .after = "cccc dddd eeee ffff gggg hhhh", .float = .{ 50, 50 }, .avoids = true }, .pieces = &.{ .{ 0, 3, 0 }, .{ 3, 5, 1 } }, .float = .{ 1, 1 } },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(FloatInLines, case.props, .{ .size = .{ .w = 300, .h = 200 } });
        const tape = &driver.window.core.views.items(.tape)[0];
        const cut = &tape.columnScratch().?.cut;
        const n = tape.paragraphScratch().?.declared.items[0].node;
        const pieces = cut.piecesOf(n);
        try testing.expectEqual(case.pieces.len, pieces.len);
        for (case.pieces, pieces) |expected, piece| try testing.expectEqual(expected, .{ piece.first, piece.end, piece.column });
        const f = for (tape.nodes.items(.kind)[n + 1 ..], n + 1..) |kind, i| {
            if (kind == .box) break i;
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(case.float, .{ cut.places.items[f].first, cut.places.items[f].last });
    }
}

test "a text stands in the first part of a box that goes on under it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(FourLines, .{ .text = "aaaa bbbb", .top = 20, .block = comptime &.{.fromName("tall")} }, .{ .size = .{ .w = 800, .h = 200 }, .sheet = ".tall { height: 60px }" });
    const tape = &driver.window.core.views.items(.tape)[0];
    const pieces = tape.columnScratch().?.cut.piecesOf(tape.paragraphScratch().?.declared.items[0].node);
    // The box ends at the top of the second column, so the corner around its
    // two parts is 20 above its first line.
    try testing.expectEqual(1, pieces.len);
    try testing.expectEqual(Point{ .x = 0, .y = 20 }, pieces[0].by);
}

/// Columns of three boxes or lines on a line of a paragraph, and a box under
/// the line, as a sheet styles them.
const ColumnsOnLine = struct {
    pub const Props = struct {
        /// Whether a box on the line holds the columns.
        has_box: bool = false,
        /// Whether lines of text are in the columns, whose baseline has layout run
        /// again by itself.
        has_text: bool = false,
        /// Whether the box under the line is on one too.
        has_line: bool = false,
    };

    pub fn render(_: *ColumnsOnLine, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .classes = &.{.named("root")} });
        defer ui.close(root);
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        const line = ui.openParagraph(.{ .classes = &.{.named("line")} }, .{});
        defer ui.closeParagraph(line);
        ui.write("x", .{ .size = 5, .line_height = 5 });
        {
            const held = if (props.has_box) ui.open(.{ .classes = &.{.named("held")} }) else null;
            defer if (held) |box| ui.close(box);
            const spec: style.Box = .{ .id = .named("columns"), .classes = &.{.named("columns")} };
            if (props.has_text) {
                const columns = ui.openParagraph(spec, .{});
                defer ui.closeParagraph(columns);
                ui.write("a\nb\nc", .{ .size = 10, .line_height = 10 });
            } else {
                const columns = ui.open(spec);
                defer ui.close(columns);
                for (0..3) |_| ui.close(ui.open(.{ .classes = &.{.named("part")} }));
            }
        }
        if (props.has_line) ui.write("\n", .{ .size = 5, .line_height = 5 });
        ui.close(ui.open(.{ .id = .named("after"), .classes = if (props.has_line) &.{.named("atomic")} else &.{.named("block")} }));
    }
};

test "a float whose display is inline and a box on a line of a column hold their own columns (css-multicol-1 §3, css-display-3 §2.7)" {
    const plain = ".root, .page, .line, .block { display: block; font-size: 5px; line-height: 5px } .atomic { display: inline-block; width: 1px } .block, .atomic { height: 1px; clear: both } .held, .atomic { vertical-align: top } .columns { columns: 3; column-gap: 0; width: 60px; vertical-align: top } .part { display: block; height: 10px } ";
    const Case = struct { sheet: []const u8, has_box: bool = false, has_text: bool = false, has_line: bool = false, after: f32 = 10 };
    inline for ([_]Case{
        .{ .sheet = ".columns { display: inline-block }" },
        .{ .sheet = ".columns { display: inline; float: left }" },
        .{ .sheet = ".columns { display: inline; position: absolute }", .after = 5 },
        .{ .sheet = ".held { display: inline-flex } .columns { display: inline }", .has_box = true },
        // In a column that the content does not make high.
        .{ .sheet = ".page { columns: 1; height: 100px } .columns { display: inline-block }", .has_line = true },
        .{ .sheet = ".page { columns: 1; height: 100px } .columns { display: inline-block; orphans: 1; widows: 1; font-size: 10px; line-height: 10px }", .has_text = true, .has_line = true },
        .{ .sheet = ".page { columns: 1; height: 100px } .held { display: inline-block } .columns { display: block }", .has_box = true, .has_line = true },
        .{ .sheet = ".page { columns: 1; height: 100px } .held { display: inline-flex } .columns { display: inline }", .has_box = true, .has_line = true },
        .{ .sheet = ".page { columns: 1; height: 100px } .held { display: block; overflow: hidden } .columns { display: block }", .has_box = true, .after = 15 },
        .{ .sheet = ".page { columns: 1; height: 100px } .columns { display: inline; float: left }" },
        .{ .sheet = ".page { columns: 1; height: 100px } .held { display: block; float: left } .columns { display: block }", .has_box = true },
        .{ .sheet = ".page { columns: 1; height: 100px; position: absolute } .columns { display: inline-block }", .has_line = true },
    }) |case| {
        errdefer std.log.err("{s}", .{case.sheet});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(ColumnsOnLine, .{ .has_box = case.has_box, .has_text = case.has_text, .has_line = case.has_line }, .{ .size = .{ .w = 400, .h = 200 }, .sheet = plain ++ case.sheet });
        try testing.expectEqual(10, (try driver.find(.{ .id = .named("columns") })).rect.h);
        try testing.expectEqual(case.after, (try driver.find(.{ .id = .named("after") })).rect.y);
    }
}

test "columns laid out again as they were allocate nothing" {
    const tree: Tree = .block(.{ .width = .{ .fixed = 200 } }, &two, &.{ .high(40), .block(.{ .height = .{ .fixed = 10 } }, &spanning, &.{}), .block(.{}, &two, &.{ .kept(30), .high(50) }) });
    var tape: Tape = .{};
    defer tape.deinit(testing.allocator);
    try tree.append(&tape, null);
    try layOut(&tape);
    const scratch = tape.layout_scratch.?.columns.?;
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    const gpa = scratch.gpa;
    scratch.gpa = failing.allocator();
    defer scratch.gpa = gpa;
    try layOut(&tape);
    try testing.expectEqual(0, failing.allocated_bytes);
}

/// Columns on a line, which hold a line of their own and a float under it.
const FloatUnderLine = struct {
    pub const Props = struct {};

    pub fn render(_: *FloatUnderLine, ui: *Ui, _: Props) !void {
        const line = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(line);
        const inside = ui.open(.{ .display = .inline_block, .classes = &.{.named("inside")} });
        defer ui.close(inside);
        const columns = ui.openParagraph(.{ .classes = &.{.named("columns")} }, .{});
        defer ui.closeParagraph(columns);
        ui.write("A", .{ .size = 13.25, .line_height = 20 });
        ui.close(ui.open(.{ .id = .named("float"), .classes = &.{.named("float")} }));
    }
};

test "columns on a line whose own line stays in the first one stand on the baseline of that line, css-align-3 §9.1" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(FloatUnderLine, .{}, .{
        .size = .{ .w = 400, .h = 200 },
        .sheet = ".inside { width: 100px; height: 100px } .columns { display: block; columns: 2; column-gap: 0; orphans: 1; widows: 1 } .float { display: block; float: left; width: 100%; height: 20px; margin: 40px 0; contain: size }",
    });
    try testing.expectEqual(Rect{ .x = 50, .y = 0, .w = 50, .h = 20 }, (try driver.find(.{ .id = .named("float") })).rect);
}
