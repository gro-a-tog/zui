//! How the content of a box breaks: the columns of css-multicol-1, and what
//! css-break-3 and css-break-4 let a box say of the breaks around it, inside
//! it and through its own edges. A box holds it in `style.Lengths`, since few
//! elements set any of it.

const std = @import("std");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");

/// What a box declares of columns and breaks, each field at the initial value
/// of its property.
pub const Columns = struct {
    /// The least width of a column, or null for `auto` (css-multicol-1
    /// §3.1).
    column_width: ?f32 = null,
    /// The number of columns, or 0 for `auto` (§3.2).
    column_count: i32 = 0,
    /// How far the columns stand apart (§4.1).
    gap: style.Distance = .{},
    column_fill: Fill = .balance,
    /// The height of the columns, or null for `auto`, whether they go on in
    /// a row of their own under the first where they have one, and how far
    /// the rows stand apart (css-multicol-2 §3.3 and §3.4).
    column_height: ?f32 = null,
    column_wrap: Wrap = .auto,
    row_gap: style.Distance = .{},
    column_span: Span = .none,
    /// The line between two columns (§4.2). A null color is that of the
    /// text.
    column_rule_width: f32 = medium,
    column_rule_style: style.BorderStyle = .none,
    column_rule_color: ?geometry.Color = null,
    break_before: Break = .auto,
    break_after: Break = .auto,
    break_inside: Inside = .auto,
    /// The fewest lines a break leaves before it and after it, each null
    /// where the element takes what its parent hands down (css-break-3
    /// §3.3).
    orphans: ?i32 = null,
    widows: ?i32 = null,
    box_decoration_break: Decoration = .slice,

    /// The width of a rule or a border that declares `medium`.
    pub const medium: f32 = 3;

    /// Whether a box that declares `columns` lays its content out in
    /// columns: whether it sets a width, a count or a height (css-multicol-2
    /// §3).
    pub fn isContainer(columns: *const Columns) bool {
        return columns.column_width != null or columns.column_count > 0 or columns.column_height != null;
    }

    /// How wide each column is and how many stand in a content box `inner`
    /// wide with `gap` between them, as the pseudo-algorithm of
    /// css-multicol-1 §3.4 finds them. Asserts that `columns` is a
    /// container.
    pub fn use(columns: *const Columns, inner: f32, gap: f32) Used {
        std.safety.assert(columns.isContainer());
        const most: f32 = @floatFromInt(max_count);
        var count: f32 = @floatFromInt(@min(@max(columns.column_count, 1), max_count));
        if (columns.column_width) |width| {
            const fits = @min(@floor((inner + gap) / @max(@max(width, 1) + gap, 1)), most);
            count = @max(if (columns.column_count > 0) @min(fits, count) else fits, 1);
        }
        return .{ .count = @intFromFloat(count), .width = @max((inner + gap) / count - gap, 0) };
    }

    pub const Used = struct { count: u32, width: f32 };

    /// The most columns a container has, which keeps a sheet from asking for
    /// more memory than a view can use.
    pub const max_count = 1000;
};

/// Whether the columns share the content out evenly (css-multicol-1 §7.1).
pub const Fill = enum(u8) { balance, auto };

/// Whether columns that do not fit beside each other go under each other,
/// where `auto` does with a `column_height` (css-multicol-2 §3.4).
pub const Wrap = enum(u8) { auto, nowrap, wrap };

/// Whether a box in flow goes across every column (§6.1).
pub const Span = enum(u8) { none, all };

/// What a box asks of the break before or after it (css-break-3 §3.1). A
/// break to a page or a region asks nothing of columns.
pub const Break = enum(u8) {
    auto,
    avoid,
    /// `avoid-page` and `avoid-region`, and `page`, `left`, `right`, `recto`,
    /// `verso` and `region`.
    other,
    column,

    /// Whether it forces a break between two columns.
    pub fn isForced(value: Break) bool {
        return value == .column;
    }
};

/// What a box asks of the breaks inside it (§3.2).
pub const Inside = enum(u8) { auto, avoid, other };

/// Whether the edges of a broken box are cut or drawn whole on each part
/// (§5.4).
pub const Decoration = enum(u8) { slice, clone };

/// Whether a gap is `normal`, which is `1em` between columns (css-multicol-1
/// §4.1) and nothing in any other layout. A gap written as zero is the
/// negative zero, so that only columns tell the two apart.
pub fn isNormal(gap: style.Distance) bool {
    return gap.percent == 0 and gap.px == 0 and !std.math.signbit(gap.px);
}

const testing = std.testing;

test "a width and a count give the columns of the pseudo-algorithm" {
    const Case = struct { columns: Columns, inner: f32, gap: f32, count: u32, width: f32 };
    const cases = [_]Case{
        .{ .columns = .{ .column_count = 3 }, .inner = 340, .gap = 20, .count = 3, .width = 100 },
        .{ .columns = .{ .column_width = 100 }, .inner = 340, .gap = 20, .count = 3, .width = 100 },
        .{ .columns = .{ .column_width = 100 }, .inner = 339, .gap = 20, .count = 2, .width = 159.5 },
        .{ .columns = .{ .column_width = 100, .column_count = 2 }, .inner = 340, .gap = 20, .count = 2, .width = 160 },
        .{ .columns = .{ .column_height = 50 }, .inner = 340, .gap = 20, .count = 1, .width = 340 },
        .{ .columns = .{ .column_width = 500 }, .inner = 340, .gap = 20, .count = 1, .width = 340 },
    };
    for (cases) |case| {
        const used = case.columns.use(case.inner, case.gap);
        try testing.expectEqual(case.count, used.count);
        try testing.expectEqual(case.width, used.width);
    }
}
