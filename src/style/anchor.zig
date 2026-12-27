//! What an element declares of css-anchor-position-1: the names it gives
//! itself as an anchor, and what an absolutely positioned one takes from the
//! anchors around it. Modelled on std/Target/Query.zig, whose fields each hold
//! what was asked for or nothing.

const std = @import("std");
const values = @import("../css/values.zig");
const Calculation = @import("calculation.zig").Calculation;

/// The properties of an element, each at its initial value. A name is a
/// dashed identifier as the sheet writes it, which `values.eqlCustomName`
/// compares.
pub const Properties = struct {
    /// The names it has as an anchor (§2.1).
    anchor_name: []const []const u8 = &.{},
    anchor_scope: Scope = .none,
    position_anchor: Default = .normal,
    /// The part of the grid around its default anchor that is its containing
    /// block, or null for none (§3.1).
    position_area: ?Area = null,
    /// What `align-self` and `justify-self` say word for word, which the
    /// fields of a box round to what a flex and a grid container do.
    align_anchored: Alignment = .{},
    justify_anchored: Alignment = .{},
    /// The positions it tries, in this order, where the one it declares does
    /// not fit (§6.1).
    position_try_fallbacks: []const Fallback = &.{},
    position_try_order: Order = .normal,
    position_visibility: Visibility = .initial,
};

/// A position that an element tries where another does not fit: an item of
/// CSS's `position-try-fallbacks` (§6.1).
pub const Fallback = union(enum) {
    /// The `@position-try` rule of this name over what the element declares,
    /// or that alone for null, with `flips` applied to it.
    option: struct { name: ?[]const u8 = null, flips: Flips = .none },
    /// What the element declares, with this area for its own.
    area: Area,
};

/// The most fallbacks an element tries. The draft allows a limit of five or
/// more (§6.5).
pub const max_fallbacks = 16;

/// Which way a flip turns the position of a box: CSS's `<try-tactic>` (§6.1).
pub const Flip = enum { block, @"inline", start, x, y };

/// The flips of one fallback, in order, each once at most.
pub const Flips = struct {
    items: [std.enums.values(Flip).len]?Flip = @splat(null),

    pub const none: Flips = .{};

    pub fn of(flips: []const Flip) Flips {
        var made: Flips = .none;
        for (flips, made.items[0..flips.len]) |flip, *item| item.* = flip;
        return made;
    }
};

/// By which size of the space it leaves an element sorts the positions it
/// tries: CSS's `position-try-order` (§6.2). `normal` keeps their order.
pub const Order = enum { normal, most_width, most_height, most_block_size, most_inline_size };

/// What hides an element that its anchor or its position leaves without a
/// place: CSS's `position-visibility` (§6.6), and none of them for `always`.
pub const Visibility = struct {
    /// It names a default anchor, and has none.
    anchor_valid: bool = false,
    /// Its default anchor is hidden, or cut away whole by what is between it
    /// and the containing block of the element.
    anchor_visible: bool = false,
    /// It fits in none of its positions.
    no_overflow: bool = false,

    pub const initial: Visibility = .{ .anchor_visible = true };
};

/// The alignment of an element along one axis: `<self-position>` of
/// css-align-3 with its overflow position, and `anchor-center` (§4.2).
pub const Alignment = struct {
    keyword: Keyword = .auto,
    overflow: Overflow = .auto,

    pub const Keyword = enum { auto, normal, stretch, start, end, center, anchor_center, self_start, self_end, left, right };

    pub const Overflow = enum {
        /// Neither `safe` nor `unsafe`.
        auto,
        safe,
        unsafe,
    };
};

/// Which names of the anchors in an element only the elements inside it find,
/// and find only there: CSS's `anchor-scope` (§2.2).
pub const Scope = union(enum) {
    none,
    all,
    names: []const []const u8,

    /// Whether the scope holds `name`.
    pub fn holds(scope: Scope, name: []const u8) bool {
        return switch (scope) {
            .none => false,
            .all => true,
            .names => |names| isAmong(names, name),
        };
    }
};

/// Whether one of `names` is `name`.
pub fn isAmong(names: []const []const u8, name: []const u8) bool {
    for (names) |own| {
        if (values.eqlCustomName(own, name)) return true;
    }
    return false;
}

/// The default anchor of an element: CSS's `position-anchor` (§2.4).
pub const Default = union(enum) {
    /// The implicit anchor where the element has an area, and none elsewhere.
    normal,
    none,
    /// The implicit anchor.
    auto,
    /// The default anchor of its parent.
    match_parent,
    name: []const u8,
};

/// A part of the three rows and three columns that the edges of an element's
/// containing block and of its default anchor make: CSS's `position-area`
/// (§3.1.2).
pub const Area = struct {
    across: Tracks,
    down: Tracks,
    /// Whose lines `across` runs along where they run down: CSS names an axis
    /// or a side of it by the text and the blocks of a box, or by the screen.
    along: By = .physical,

    /// The area with `across` across the screen, where the lines of the
    /// containing block and of the element run down as `is_upright` and
    /// `is_self_upright` say.
    pub fn onScreen(area: Area, is_upright: bool, is_self_upright: bool) Area {
        const is_turned = switch (area.along) {
            .physical => false,
            .container => is_upright,
            .self => is_self_upright,
        };
        return if (is_turned) .{ .across = area.down, .down = area.across } else .{ .across = area.across, .down = area.down };
    }

    /// The tracks it spans along an axis.
    pub const Tracks = struct {
        span: Span = .all,
        by: By = .container,

        pub const all: Tracks = .{};

        /// The tracks counted from the low end of the axis, which is the left
        /// or the top, where the containing block and the element read
        /// towards it as `is_reversed` and `is_self_reversed` say.
        pub fn physical(tracks: Tracks, is_reversed: bool, is_self_reversed: bool) Span {
            const is_opposite = switch (tracks.by) {
                .physical => false,
                .container => is_reversed,
                .self => is_self_reversed,
            };
            return if (is_opposite) tracks.span.opposite() else tracks.span;
        }
    };

    pub const Span = enum {
        start,
        center,
        end,
        /// The one in the middle and the one before or after it.
        to_start,
        to_end,
        all,

        /// The span from the other end.
        pub fn opposite(span: Span) Span {
            return switch (span) {
                .start => .end,
                .end => .start,
                .to_start => .to_end,
                .to_end => .to_start,
                .center, .all => span,
            };
        }

        /// Whether the side of the anchor is where the tracks start.
        pub fn isFromAnchor(span: Span) bool {
            return span == .center or span == .end or span == .to_end;
        }

        /// Whether the side of the anchor is where they end.
        pub fn isToAnchor(span: Span) bool {
            return span.opposite().isFromAnchor();
        }
    };

    /// What the start of an axis is: its left or its top, or where the text
    /// or the blocks of the containing block or of the element start.
    pub const By = enum { physical, container, self };
};

/// A function that takes a length from an anchor.
pub const Function = struct {
    /// The name of the anchor, or null for the default anchor.
    name: ?[]const u8 = null,
    takes: Takes,

    pub const Takes = union(enum) {
        /// How far one of its sides is from the edge that the inset measures
        /// from: `anchor()` (§3.2).
        side: Side,
        /// How large it is: `anchor-size()` (§5.1).
        size: Dimension,
    };
};

/// A side of an anchor, or a place between two of them.
pub const Side = union(enum) {
    /// The side that the inset is of, and the one across from it.
    inside,
    outside,
    top,
    right,
    bottom,
    left,
    /// Where the containing block or the element starts and ends.
    start,
    end,
    self_start,
    self_end,
    /// The share of the way from the start to the end, from 0 to 1.
    share: f32,
};

/// An axis whose size an `anchor-size()` takes.
pub const Dimension = enum {
    /// That of the property it stands in.
    own,
    width,
    height,
    block,
    @"inline",
    self_block,
    self_inline,
};

/// A calculation that takes lengths from anchors, which only the layout of an
/// absolutely positioned element finds.
pub const Anchored = struct {
    /// Its tree, whose nodes of the tag `anchor` each name one of `functions`
    /// by their value.
    nodes: []const values.Node,
    functions: []const Function,
    /// Its tree where no function finds an anchor, or null where that leaves
    /// the declaration invalid (§3.2.1).
    without: ?[]const values.Node,

    /// The calculation of `nodes`, whose functions find what `lengths` hold
    /// for each, or null where one that counts finds nothing and has no
    /// fallback. `buffer` has room for `nodes`.
    pub fn resolved(anchored: *const Anchored, lengths: []const ?f32, buffer: []values.Node) ?Calculation {
        std.safety.assert(lengths.len == anchored.functions.len);
        const tree = values.withAnchors(anchored.nodes, lengths, buffer) orelse return null;
        return .{ .nodes = tree };
    }
};

test Scope {
    const scope: Scope = .{ .names = &.{ "--a", "--b" } };
    try std.testing.expect(scope.holds("--b"));
    try std.testing.expect(!scope.holds("--c"));
    try std.testing.expect((Scope{ .all = {} }).holds("--c"));
    try std.testing.expect(!(Scope{ .none = {} }).holds("--a"));
    // An escape of a name is the name.
    try std.testing.expect(scope.holds("--\\61"));
}
