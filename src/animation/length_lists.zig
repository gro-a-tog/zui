//! Lengths in motion that math functions give (css-values-4 §combine-math):
//! the lengths of one value of a property, and the values that one element
//! shows of it while they move. Only an element with such a value keeps any.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Calculation = @import("../style.zig").Calculation;
const AnyDistance = @import("../style.zig").paint.AnyDistance;
const deep = @import("../style/deep.zig");

/// The lengths of one value, in the order that `animation.Shown` numbers them, or
/// the colors of the sides of a border, two items to a side.
pub const List = struct {
    items: [max]AnyDistance = @splat(.{}),
    /// Of a margin or an inset, the sides that are `auto`, top first.
    autos: u4 = 0,
    /// Of the sizes of background layers, `animation.Shown.filters`.
    kinds: u32 = 0,
    /// Of a size, the keyword that its length is over.
    basis: Basis = .none,

    pub const max = 8;

    /// The keywords of the sizes of content that a `calc-size()` may be over
    /// (css-values-5 §calc-size), or `none` for a length.
    pub const Basis = enum {
        none,
        /// The percentage of a `calc-size()`, which no keyword meets.
        share,
        stretch,
        auto,
        min_content,
        max_content,
        fit_content,

        /// Whether a size over `a` moves to one over `b` (css-values-5
        /// §interp-calc-size).
        pub fn meets(a: Basis, b: Basis) bool {
            return a == .none or b == .none or a == b;
        }

        /// Whether it is a keyword.
        pub fn isKeyword(basis: Basis) bool {
            return basis != .none and basis != .share;
        }
    };

    /// The list of `lengths`, the rest of it nothing.
    pub fn of(lengths: []const AnyDistance) List {
        var list: List = .{};
        for (list.items[0..lengths.len], lengths) |*item, any| item.* = if (any.calculation) |calculation| .{ .calculation = calculation } else any;
        return list;
    }

    pub fn eql(a: *const List, b: *const List) bool {
        return a == b or (a.autos == b.autos and a.kinds == b.kinds and a.basis == b.basis and deep.eql(a.items, b.items));
    }

    /// Whether every function among the lengths moves to any other length.
    pub fn isMovable(list: *const List) bool {
        return for (0..max) |i| {
            if (!list.moves(i)) break false;
        } else true;
    }

    /// Whether its length `i` moves to any other.
    pub fn moves(list: *const List, i: usize) bool {
        return if (list.items[i].calculation) |calculation| calculation.isMovable() else true;
    }

    /// How many trees its lengths hold together.
    pub fn countParts(list: *const List) usize {
        var count: usize = 0;
        for (list.items) |item| if (item.calculation) |calculation| {
            count += calculation.countParts();
        };
        return count;
    }
};

/// The lists that one element shows of one property while a transition or an
/// animation moves it. `ensureRoom` makes room, so that a step allocates
/// nothing.
pub const Lists = struct {
    /// Copies of the lists that motions go between, since the sheet or the
    /// tape that they come from may go first: two under way, what the element
    /// declared since, and what the next motion starts from.
    copies: [4]Copy = @splat(.{}),
    /// What a frame shows, made in turn. An animation makes three of each step
    /// from what the one under it shows.
    shown: [4]Shown = @splat(.{}),
    next: u2 = 0,

    const Copy = struct {
        list: List = .{},
        /// What the functions of `list` are in.
        arena: std.heap.ArenaAllocator.State = .init,
    };

    pub const Shown = struct {
        list: List = .{},
        sums: Calculation.Sums = .{},
    };

    pub fn deinit(lists: *Lists, gpa: Allocator) void {
        for (&lists.copies) |*copy| copy.arena.promote(gpa).deinit();
        for (&lists.shown) |*shown| shown.sums.deinit(gpa);
        lists.* = undefined;
    }

    /// The copy of `list`, made where none is equal, in the place of one that
    /// `used` does not hold, with room for a motion between any two.
    pub fn keep(lists: *Lists, gpa: Allocator, list: *const List, used: []const ?*const List) Allocator.Error!*const List {
        for (&lists.copies) |*copy| if (copy.list.eql(list)) return &copy.list;
        const copy = for (&lists.copies) |*copy| {
            if (std.mem.findScalar(?*const List, used, &copy.list) == null) break copy;
        } else unreachable;
        var arena = copy.arena.promote(gpa);
        defer copy.arena = arena.state;
        copy.list = .{};
        _ = arena.reset(.retain_capacity);
        copy.list = try deep.dupe(arena.allocator(), list.*);
        var parts: usize = 0;
        for (&lists.copies) |*held| parts += held.list.countParts();
        try lists.ensureRoom(gpa, parts);
        return &copy.list;
    }

    /// Makes room for `parts` trees in each list that a frame shows.
    pub fn ensureRoom(lists: *Lists, gpa: Allocator, parts: usize) Allocator.Error!void {
        for (&lists.shown) |*shown| try shown.sums.ensureRoom(gpa, List.max, parts);
    }

    /// The list `t` of the way from `from` to `to`, whose sides `autos` are
    /// `auto`. A side that is `auto` at one end stands where it is at the other.
    /// It lasts until three more are made.
    pub fn between(lists: *Lists, from: *const List, to: *const List, t: f32, autos: u4) *const List {
        const shown = lists.start(autos);
        shown.list.kinds = to.kinds;
        shown.list.basis = basisOf(from, to);
        for (&shown.list.items, from.items, to.items, 0..) |*item, a, b, i| {
            const side = if (i < 4) @as(u4, 1) << @intCast(i) else 0;
            item.* = if (from.autos & side != 0) b else if (to.autos & side != 0) a else shown.sums.add(&.{ .{ .of = a, .weight = 1 - t }, .{ .of = b, .weight = t } });
        }
        return &shown.list;
    }

    /// The lengths of `a` and of `b` added, with the sides `auto` that `b` has
    /// so. It lasts as what `between` gives does.
    pub fn sum(lists: *Lists, a: *const List, b: *const List) *const List {
        const shown = lists.start(b.autos);
        shown.list.kinds = b.kinds;
        shown.list.basis = basisOf(a, b);
        for (&shown.list.items, a.items, b.items) |*item, one, other| item.* = shown.sums.add(&.{ .{ .of = one }, .{ .of = other } });
        return &shown.list;
    }

    /// A copy of `list` that lasts as what `between` gives does. A length that
    /// does not move is that of `list`.
    pub fn show(lists: *Lists, list: *const List) *const List {
        const shown = lists.start(list.autos);
        shown.list.kinds = list.kinds;
        shown.list.basis = list.basis;
        for (&shown.list.items, list.items, 0..) |*item, held, i| item.* = if (list.moves(i)) shown.sums.add(&.{.{ .of = held }}) else held;
        return &shown.list;
    }

    /// The keyword that the sum of `a` and `b`, which meet, is over.
    fn basisOf(a: *const List, b: *const List) List.Basis {
        return if (a.basis == .none) b.basis else a.basis;
    }

    /// An empty list with the sides `autos`, which a frame fills. It lasts as what
    /// `between` gives does.
    pub fn start(lists: *Lists, autos: u4) *Shown {
        const shown = &lists.shown[lists.next];
        lists.next +%= 1;
        shown.sums.clear();
        shown.list = .{ .autos = autos };
        return shown;
    }
};

const testing = std.testing;
const values = @import("../css/values.zig");

/// The tree of `max(40%, px)`.
fn largest(px: f64) [3]values.Node {
    return .{
        .{ .tag = .max, .first = @fromBackingInt(1) },
        .{ .tag = .value, .value = .init(40, .percent), .next = @fromBackingInt(2) },
        .{ .tag = .value, .value = .init(px, .px) },
    };
}

test "a length moves between two functions as the sum of both, and a turn back adds to the parts it has (css-values-4 §combine-math)" {
    const gpa = testing.allocator;
    var lists: Lists = .{};
    defer lists.deinit(gpa);
    const a: Calculation = .{ .nodes = &largest(10) };
    const b: Calculation = .{ .nodes = &largest(90) };
    const first: List = .of(&.{ .{ .calculation = &a }, .pixels(4) });
    const second: List = .of(&.{ .{ .calculation = &b }, .share(0.5) });
    const from = try lists.keep(gpa, &first, &.{});
    const to = try lists.keep(gpa, &second, &.{from});
    try testing.expectEqual(from, try lists.keep(gpa, &first, &.{ from, to }));

    // At a basis of 100 the ends are 40 and 90.
    var shown = lists.between(from, to, 0.5, 0);
    try testing.expectApproxEqAbs(65, shown.items[0].resolve(100), 1e-3);
    try testing.expectEqual(AnyDistance{ .distance = .{ .px = 2, .percent = 0.25 } }, shown.items[1]);

    // Each turn starts from what shows, which holds two trees however often
    // it turns.
    var ends: [2]*const List = .{ from, to };
    for (0..6) |i| {
        shown = lists.between(ends[0], ends[1], 0.5, 0);
        const next = try lists.keep(gpa, if (i % 2 == 0) &first else &second, &ends);
        ends = .{ try lists.keep(gpa, shown, &.{ next, ends[0], ends[1] }), next };
        shown = lists.between(ends[0], ends[1], 0, 0);
        try testing.expectEqual(2, shown.countParts());
    }
    try testing.expectEqual(1, lists.between(ends[0], ends[1], 1, 0).countParts());
}

test "a side that is auto at one end stands where it is at the other, and lists add length by length" {
    const gpa = testing.allocator;
    var lists: Lists = .{};
    defer lists.deinit(gpa);
    const a: Calculation = .{ .nodes = &largest(10) };
    var list: List = .of(&.{ .{}, .{ .calculation = &a } });
    list.autos = 0b0001;
    const from = try lists.keep(gpa, &list, &.{});
    const to = try lists.keep(gpa, &.of(&.{ .pixels(8), .pixels(20) }), &.{from});
    const shown = lists.between(from, to, 0.25, 0);
    try testing.expectEqual(AnyDistance.pixels(8), shown.items[0]);
    try testing.expectApproxEqAbs(35, shown.items[1].resolve(100), 1e-3);
    try testing.expectApproxEqAbs(75, lists.sum(shown, from).items[1].resolve(100), 1e-3);
}

test "a length that does not move shows as it is" {
    const gpa = testing.allocator;
    var lists: Lists = .{};
    defer lists.deinit(gpa);
    const fixed: Calculation = .{ .limit = &largest(10) };
    const list: List = .of(&.{ .pixels(4), .{ .calculation = &fixed } });
    try testing.expect(list.moves(0) and !list.moves(1) and !list.isMovable());
    try testing.expectEqual(list.items, lists.show(&list).items);
}
