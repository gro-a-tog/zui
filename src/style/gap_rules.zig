//! The lines that a grid, a flex container or a container of columns draws in
//! its gaps, as css-gaps-1 gives them with `column-rule`, `row-rule` and their
//! kin. A box holds them in `style.Lengths`, since few elements draw any.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const motion = @import("../motion.zig");
const paint = @import("paint.zig");
const Color = geometry.Color;
const BorderStyle = paint.BorderStyle;

/// The lines in the gaps of both axes.
pub const Rules = struct {
    /// Those between two columns, or two items of a row.
    column: Rule = .{},
    /// Those between two rows, or two lines of a flex container.
    row: Rule = .{},
    overlap: Overlap = .row_over_column,
    /// The color of a line that names none.
    ink: Color = .rgb(0x000000),

    pub fn of(rules: *const Rules, axis: Axis) *const Rule {
        return switch (axis) {
            .column => &rules.column,
            .row => &rules.row,
        };
    }

    /// Whether some gap may show a line.
    pub fn isShown(rules: *const Rules) bool {
        return rules.column.isShown() or rules.row.isShown();
    }
};

/// Which gaps a line is in: those between columns, or those between rows.
pub const Axis = enum {
    column,
    row,

    pub fn other(axis: Axis) Axis {
        return switch (axis) {
            .column => .row,
            .row => .column,
        };
    }
};

/// The lines in the gaps of one axis, each field at the initial value of its
/// property.
pub const Rule = struct {
    /// How wide, in what style and in what color each line is (§4). A null
    /// color is `Rules.ink`.
    widths: List(f32) = .{ .leading = &.{medium} },
    styles: List(BorderStyle) = .{ .leading = &.{.none} },
    colors: List(?Color) = .{ .leading = &.{null} },
    breaks: Break = .normal,
    visibility: Visibility = .normal,
    insets: Insets = .{},

    pub const medium: f32 = 3;

    /// Whether a line of some gap has a style that shows.
    pub fn isShown(rule: *const Rule) bool {
        inline for (.{ "leading", "auto", "trailing" }) |part| {
            for (@field(rule.styles, part)) |drawn| if (!drawn.isNone()) return true;
        }
        return false;
    }

    /// How wide the line of gap `index` of `count` is on a screen of `scale`:
    /// whole device pixels, and nothing for one with no style.
    ///
    /// Asserts that `index` is one of the gaps.
    pub fn widthAt(rule: *const Rule, index: usize, count: usize, scale: f32) f32 {
        const width = rule.widths.at(index, count);
        if (width <= 0 or rule.styles.at(index, count).isNone()) return 0;
        return @max(@floor(width * scale), 1) / scale;
    }
};

/// The values that the gaps of an axis take in turn (§4.5): those of
/// `leading` for the first gaps, those of `trailing` for the last, and those
/// of `auto`, over and over, for the gaps between. A list with no `auto` has
/// no `trailing` and starts again after its last value.
pub fn List(comptime T: type) type {
    return struct {
        const Self = @This();

        leading: []const T,
        auto: []const T = &.{},
        trailing: []const T = &.{},

        /// The value of gap `index` of `count` (§4.6).
        ///
        /// Asserts that `index` is one of them.
        pub fn at(list: *const Self, index: usize, count: usize) T {
            std.safety.assert(index < count);
            if (list.auto.len == 0) return list.leading[index % list.leading.len];
            if (index < list.leading.len) return list.leading[index];
            const last = @max(count -| list.trailing.len, list.leading.len);
            if (index >= last) return list.trailing[index - last];
            return list.auto[(index - list.leading.len) % list.auto.len];
        }

        /// A copy of the list, whose values `arena` holds.
        pub fn clone(list: *const Self, arena: Allocator) Allocator.Error!Self {
            return .{
                .leading = try arena.dupe(T, list.leading),
                .auto = try arena.dupe(T, list.auto),
                .trailing = try arena.dupe(T, list.trailing),
            };
        }

        /// Whether a motion between `a` and `b` goes through lists of their
        /// kind, and not from one to the other half way (§4.7).
        pub fn isMovable(a: *const Self, b: *const Self) bool {
            if ((a.auto.len == 0) != (b.auto.len == 0)) return false;
            const is_auto = a.auto.len != 0;
            if (is_auto and (a.leading.len != b.leading.len or a.trailing.len != b.trailing.len)) return false;
            return is_auto or commonLen(a.leading.len, b.leading.len) != null;
        }

        /// The list `t` of the way from `a` to `b`, which `isMovable` says
        /// move into each other, its values in `arena`. `context` says with
        /// `mix(a, b, t)` what lies between two of them.
        pub fn between(arena: Allocator, a: *const Self, b: *const Self, t: f32, context: anytype) Allocator.Error!Self {
            return .{
                .leading = try mixed(arena, a.leading, b.leading, t, context),
                .auto = try mixed(arena, a.auto, b.auto, t, context),
                .trailing = try mixed(arena, a.trailing, b.trailing, t, context),
            };
        }

        /// The values between those of `a` and of `b`, each repeated until
        /// both are as long (web-animations-2 §repeatable-lists).
        fn mixed(arena: Allocator, a: []const T, b: []const T, t: f32, context: anytype) Allocator.Error![]const T {
            if (a.len == 0) return &.{};
            const made = try arena.alloc(T, commonLen(a.len, b.len) orelse @max(a.len, b.len));
            for (made, 0..) |*value, i| value.* = context.mix(a[i % a.len], b[i % b.len], t);
            return made;
        }
    };
}

/// The least length that both `a` and `b` divide, or null for one past what a
/// motion makes a list of.
fn commonLen(a: usize, b: usize) ?usize {
    const len = a / std.math.gcd(a, b) * b;
    return if (len <= max_len) len else null;
}

/// The most values a list keeps, which stops a sheet from asking for more
/// memory than a view can use.
pub const max_len = 1024;

/// Mixes two widths, for `List.between`.
pub const Widths = struct {
    pub fn mix(_: Widths, a: f32, b: f32, t: f32) f32 {
        // An easing may overshoot.
        return @max(motion.interpolate.lerp(f32, a, b, t), 0);
    }
};

/// Mixes two colors, for `List.between`, of which a null one is `ink`.
pub const Colors = struct {
    ink: Color,

    pub fn mix(colors: Colors, a: ?Color, b: ?Color, t: f32) ?Color {
        if (a == null and b == null) return null;
        return motion.interpolate.lerp(Color, a orelse colors.ink, b orelse colors.ink, t);
    }
};

/// Where the lines of a gap start and end (§3.2).
pub const Break = enum(u8) {
    /// One line from one end of the gap to the other.
    none,
    /// What the container's kind says.
    normal,
    /// Lines that end wherever a gap crosses or meets theirs.
    intersection,
};

/// Beside which areas of a container a gap shows its line (§3.4).
pub const Visibility = enum(u8) {
    all,
    /// Where an item lies on one side of the gap at least.
    around,
    /// Where an item lies on each side.
    between,
    normal,
};

/// Which lines lie on top where two cross (§3.5).
pub const Overlap = enum(u8) { row_over_column, column_over_row };

/// How far inside its ends each line starts and ends (§3.3): at a cap, which
/// no other line meets, and at a junction with others.
pub const Insets = struct {
    cap_start: Inset = .zero,
    cap_end: Inset = .zero,
    junction_start: Inset = .zero,
    junction_end: Inset = .zero,
};

pub const Inset = union(enum) {
    /// A share is of the width of the gap that crosses the line's there.
    distance: paint.Distance,
    /// Far enough into a junction that the line joins those that meet it.
    overlap_join,

    pub const zero: Inset = .{ .distance = .{} };

    /// How far the end of a line goes inwards, where a gap `crossing` wide
    /// whose own line is `line` wide crosses its gap, or at a cap, which has
    /// no `line`.
    pub fn resolve(inset: Inset, crossing: f32, line: ?f32) f32 {
        return switch (inset) {
            .distance => |distance| distance.resolve(crossing),
            .overlap_join => if (line) |width| -(crossing + width) / 2 else 0,
        };
    }
};

const testing = std.testing;

fn valuesOf(comptime T: type, list: List(T), comptime count: usize) [count]T {
    var values: [count]T = undefined;
    for (&values, 0..) |*value, i| value.* = list.at(i, count);
    return values;
}

test "a list gives each gap its value, css-gaps-1 §4.6" {
    const cycled: List(u8) = .{ .leading = "ab" };
    try testing.expectEqualStrings("ababa", &valuesOf(u8, cycled, 5));
    const filled: List(u8) = .{ .leading = "x", .auto = "ab", .trailing = "yz" };
    try testing.expectEqualStrings("xababyz", &valuesOf(u8, filled, 7));
    try testing.expectEqualStrings("xyz", &valuesOf(u8, filled, 3));
    // The first of the trailing values goes to the first gap left.
    try testing.expectEqualStrings("xy", &valuesOf(u8, filled, 2));
    try testing.expectEqualStrings("x", &valuesOf(u8, filled, 1));
    const auto: List(u8) = .{ .leading = "", .auto = "ab" };
    try testing.expectEqualStrings("aba", &valuesOf(u8, auto, 3));
}

test "two lists move into each other by the least length both divide, css-gaps-1 §4.7" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Case = struct { List(f32), List(f32), ?List(f32) };
    for ([_]Case{
        .{ .{ .leading = &.{10} }, .{ .leading = &.{ 20, 40 } }, .{ .leading = &.{ 15, 25 } } },
        .{ .{ .leading = &.{ 10, 20 } }, .{ .leading = &.{ 20, 30, 40 } }, .{ .leading = &.{ 15, 25, 25, 20, 20, 30 } } },
        .{
            .{ .leading = &.{ 10, 20 }, .auto = &.{20}, .trailing = &.{30} },
            .{ .leading = &.{ 20, 30 }, .auto = &.{ 40, 50 }, .trailing = &.{40} },
            .{ .leading = &.{ 15, 25 }, .auto = &.{ 30, 35 }, .trailing = &.{35} },
        },
        .{ .{ .leading = &.{10}, .auto = &.{20} }, .{ .leading = &.{ 20, 30 }, .auto = &.{ 40, 50 } }, null },
        .{ .{ .leading = &.{10}, .auto = &.{20}, .trailing = &.{30} }, .{ .leading = &.{20} }, null },
    }) |case| {
        const a, const b, const expected = case;
        try testing.expectEqual(expected != null, a.isMovable(&b));
        const wanted = expected orelse continue;
        const list: List(f32) = try .between(arena.allocator(), &a, &b, 0.5, Widths{});
        try testing.expectEqualDeep(wanted, list);
    }
}

test "a color that is the text's moves from it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const red: Color = .rgb(0xff0000);
    const ink: List(?Color) = .{ .leading = &.{null} };
    const named: List(?Color) = .{ .leading = &.{red} };
    const colors: Colors = .{ .ink = red };
    try testing.expectEqualDeep(named, try List(?Color).between(arena.allocator(), &ink, &named, 0.5, colors));
    try testing.expectEqualDeep(ink, try List(?Color).between(arena.allocator(), &ink, &ink, 0.5, colors));
}

test "a line joins those it meets at a junction and not at a cap, css-gaps-1 §3.3" {
    const join: Inset = .overlap_join;
    try testing.expectEqual(-7.5, join.resolve(10, 5));
    try testing.expectEqual(0, join.resolve(10, null));
    const half: Inset = .{ .distance = .{ .px = 1, .percent = 0.5 } };
    try testing.expectEqual(6, half.resolve(10, 5));
    try testing.expectEqual(1, half.resolve(0, null));
}

test "a rule with no style draws nothing" {
    const row: Rule = .{ .styles = .{ .leading = &.{.none}, .auto = &.{ .hidden, .dotted } } };
    try testing.expect(!(Rules{}).isShown());
    try testing.expect((Rules{ .row = row }).isShown());
}
