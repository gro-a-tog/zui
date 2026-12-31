//! CSS Grid Layout Module Level 2 for one grid container, citing sections by
//! their ids, so §algo-content is
//! https://drafts.csswg.org/css-grid-2/#algo-content. From a `Template` and
//! `Item`s, a `Layout` keeps what `place`, `measure`, `sizeTracks` and
//! `arrange` find, or `layOut` for all of it. A context names items by index:
//!
//!     fn width(context, item: usize, size: Intrinsic, height: ?f32) !f32
//!     fn height(context, item: usize, width: f32) !f32
//!     fn leastHeight(context, item: usize) ?f32
//!     fn baseline(context, item: usize, axis: Axis, is_first: bool) Baseline
//!     fn baselineShift(context, item: usize, axis: Axis, is_first: bool) Shift
//!
//! `width` is the border box's width, given its height when known, and
//! `height` its height at a border-box width. `leastHeight` is optional: the
//! min-content height of an item whose own lines make it shorter. `baseline` is optional, and
//! without it both baselines lie at the end edge (css-align-3 §9.1). So is `baselineShift`, which
//! says how `baseline` follows the size of an item, and without it none does.

const std = @import("std");
const style = @import("../style.zig");
const css_alignment = @import("alignment.zig");
const grid_lanes = @import("grid_lanes.zig");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;

const inf = std.math.inf(f32);

/// The most lines from the start or the end of the explicit grid that a
/// placement reaches. CSS lets a browser clamp the grid to a limit that
/// holds lines -10000 to 10000 (§overlarge-grids), and zui takes that one.
pub const line_limit = 10000;

/// How many tracks past `line_limit` auto-placement may add for each item.
const items_room = 16;

/// The axes of a grid. zui writes from left to right and from top to
/// bottom, so the columns lie along `horizontal`, which CSS calls the inline
/// axis, and the rows along `vertical`, the block axis.
pub const Axis = enum(u1) {
    horizontal,
    vertical,

    pub fn other(axis: Axis) Axis {
        return switch (axis) {
            .horizontal => .vertical,
            .vertical => .horizontal,
        };
    }
};

/// A length in logical pixels, a fraction of another length, or one that
/// layout settles: what CSS's `width` and `margin` take.
pub const Length = union(enum) {
    auto,
    fixed: f32,
    /// A fraction from 0 to 1 of the length CSS resolves it against.
    percent: f32,
    /// A fraction and a length added to it, as css-values-4 §10.9 keeps
    /// `calc(50% - 20px)`.
    mixed: Mixed,
    /// For an item's size and its limits alone: its min-content size, its
    /// max-content size, and its max-content size no larger than a limit
    /// and no smaller than its min-content size (css-sizing-3 §3.2). The
    /// limit is a fraction of the item's area and a length, and an
    /// infinite length stands for the keyword `fit-content` alone, whose
    /// limit is the room the area leaves the item.
    min_content,
    max_content,
    fit_content: Mixed,
    /// For an item's size and its limits alone: a `calc-size()` over `auto`
    /// or a size of its content (css-sizing-4 §7).
    calculated: Calculated,

    pub const zero: Length = .{ .fixed = 0 };
    /// `fit-content` with no limit of its own.
    pub const fit_content_stretch: Length = .{ .fit_content = .{ .percent = 0, .px = inf } };

    /// A fraction of a length and what it adds.
    pub const Mixed = struct {
        percent: f32,
        px: f32,
        /// What gives the length in place of the fraction, or null.
        calculation: ?*const style.Calculation = null,

        /// The fraction beside a calculation whose length may be negative,
        /// as a margin's may. That of any other length holds 0.
        pub const of_either_sign: f32 = 1;

        fn resolve(mixed: Mixed, basis: f32) f32 {
            const calculation = mixed.calculation orelse return mixed.percent * basis + mixed.px;
            const length = calculation.resolve(basis, 0);
            return (if (mixed.percent == of_either_sign) length else @max(length, 0)) + mixed.px;
        }
    };

    /// A calculation over what a keyword gives an item.
    pub const Calculated = struct {
        over: enum(u32) { auto, min_content, max_content, fit_content, stretch },
        /// What the border box holds past the size it is of.
        extra: f32,
        calculation: *const style.Calculation,

        fn keyword(calculated: Calculated) Length {
            return switch (calculated.over) {
                .auto => .auto,
                .min_content => .min_content,
                .max_content => .max_content,
                .fit_content => .fit_content_stretch,
                .stretch => .{ .percent = 1 },
            };
        }

        /// What it comes to where the keyword gives `size`, and where a
        /// percentage is of `area`, or of nothing while that is not known.
        fn resolve(calculated: Calculated, area: ?f32, size: f32) f32 {
            return @max(calculated.calculation.resolveContent(area orelse 0, size - calculated.extra), 0) + calculated.extra;
        }
    };

    /// A length, a fraction, or both.
    pub fn of(distance: style.Distance) Length {
        if (distance.percent == 0) return .{ .fixed = distance.px };
        return if (distance.px == 0) .{ .percent = distance.percent } else .{ .mixed = .{ .percent = distance.percent, .px = distance.px } };
    }

    /// A gap, `auto` for one that `style.columns.isNormal` finds `normal`.
    pub fn ofGap(gap: style.paint.AnyDistance) Length {
        if (gap.calculation) |calculation| return .{ .mixed = .{ .percent = 0, .px = 0, .calculation = calculation } };
        return if (style.columns.isNormal(gap.distance)) .auto else .of(gap.distance);
    }

    /// What `of` or `ofGap` made it from. A length of zero is no gap of
    /// `normal`.
    pub fn toDistance(length: Length) style.paint.AnyDistance {
        return switch (length) {
            .fixed => |px| .pixels(if (px == 0) -0.0 else px),
            .percent => |fraction| .share(fraction),
            .mixed => |mixed| .{
                .distance = if (mixed.calculation) |calculation| calculation.standIn() else .{ .px = mixed.px, .percent = mixed.percent },
                .calculation = mixed.calculation,
            },
            .auto, .min_content, .max_content, .fit_content, .calculated => .{},
        };
    }

    /// Its length against `basis`, or null where it is `auto`, a size of
    /// content, or a fraction of a length that is not known.
    pub fn resolve(length: Length, basis: ?f32) ?f32 {
        return switch (length) {
            .auto, .min_content, .max_content, .fit_content, .calculated => null,
            .fixed => |value| value,
            .percent => |fraction| if (basis) |known| fraction * known else null,
            .mixed => |mixed| if (basis) |known| mixed.resolve(known) else null,
        };
    }

    /// Whether it holds a fraction of the length it resolves against.
    pub fn isShare(length: Length) bool {
        return length == .percent or length == .mixed or length == .calculated;
    }

    /// The size `min_content`, `max_content` or `fit_content` gives an item
    /// whose content sizes are `content`, in an area `area` long, or null when
    /// that is not known, that leaves it `room`; null for any other length.
    pub fn ofContent(length: Length, content: [2]f32, area: ?f32, room: f32) ?f32 {
        return switch (length) {
            .min_content => content[0],
            .max_content => content[1],
            .fit_content => |limit| @min(content[1], @max(content[0], limitOf(limit, area, room))),
            .calculated => |calculated| calculated.resolve(area, if (calculated.over == .stretch and area != null) room else calculated.keyword().ofContent(content, area, room) orelse return null),
            .auto, .fixed, .percent, .mixed => null,
        };
    }

    fn limitOf(limit: Mixed, area: ?f32, room: f32) f32 {
        if (!std.math.isFinite(limit.px)) return room;
        if (limit.percent == 0) return limit.px;
        return if (area) |known| limit.resolve(known) else room;
    }
};

/// The space an item's area keeps clear around it: CSS's `margin`. A percent
/// is of the width of the item's area on every side (§item-margins), and an
/// `auto` side takes the free space of its area (§auto-margins).
pub const Margin = struct {
    top: Length = .zero,
    right: Length = .zero,
    bottom: Length = .zero,
    left: Length = .zero,

    /// The same length on every side.
    pub fn all(length: f32) Margin {
        const side: Length = .{ .fixed = length };
        return .{ .top = side, .right = side, .bottom = side, .left = side };
    }

    pub fn start(margin: Margin, axis: Axis) Length {
        return switch (axis) {
            .horizontal => margin.left,
            .vertical => margin.top,
        };
    }

    pub fn end(margin: Margin, axis: Axis) Length {
        return switch (axis) {
            .horizontal => margin.right,
            .vertical => margin.bottom,
        };
    }
};

/// One bound of a track's size: CSS's `<track-breadth>`.
pub const Breadth = union(enum) {
    /// In logical pixels.
    fixed: f32,
    /// A fraction from 0 to 1 of the container's content box along the
    /// track's axis.
    percent: f32,
    /// A share of the space the other tracks leave: CSS's `fr`. Only the
    /// upper bound may be one.
    fr: f32,
    /// The largest min-content contribution of the items in the track.
    min_content,
    /// The largest max-content contribution of the items in the track.
    max_content,
    /// As a lower bound, the items' minimum sizes. As an upper bound, their
    /// max-content contributions, and more when the content alignment
    /// stretches.
    auto,
    /// A fraction of the container's content box and a length added to it,
    /// as `calc(50% - 20px)` gives, which resolves as `percent` does
    /// (§track-sizes).
    mixed: Length.Mixed,

    /// Whether it is CSS's `<fixed-breadth>`, a length or a percent.
    fn isLength(breadth: Breadth) bool {
        return switch (breadth) {
            .fixed, .percent, .mixed => true,
            .fr, .min_content, .max_content, .auto => false,
        };
    }
};

/// How one track sizes: CSS's `<track-size>` (§track-sizes).
pub const TrackSize = union(enum) {
    /// One breadth for both bounds. A `fr` here is `minmax(auto, fr)`.
    breadth: Breadth,
    /// CSS's `minmax(min, max)`.
    range: Range,
    /// CSS's `fit-content(limit)`: as `auto`, but no larger than the limit
    /// unless its items' minimum sizes need it.
    fit_content: Length,

    /// The two bounds of `minmax()`.
    pub const Range = struct { min: Breadth, max: Breadth };

    pub const auto: TrackSize = .{ .breadth = .auto };
    pub const min_content: TrackSize = .{ .breadth = .min_content };
    pub const max_content: TrackSize = .{ .breadth = .max_content };

    /// A track of a length in logical pixels.
    pub fn fixed(length: f32) TrackSize {
        return .{ .breadth = .{ .fixed = length } };
    }

    /// A track of a fraction of the container, from 0 to 1.
    pub fn percent(fraction: f32) TrackSize {
        return .{ .breadth = .{ .percent = fraction } };
    }

    /// A flexible track of `factor` shares: CSS's `<flex>`.
    pub fn fr(factor: f32) TrackSize {
        return .{ .breadth = .{ .fr = factor } };
    }

    /// CSS's `minmax(min, max)`.
    pub fn minmax(min: Breadth, max: Breadth) TrackSize {
        return .{ .range = .{ .min = min, .max = max } };
    }

    /// CSS's `fit-content(limit)`.
    pub fn fitContent(limit: Length) TrackSize {
        return .{ .fit_content = limit };
    }

    /// Whether it is CSS's `<fixed-size>`, as each track beside an automatic
    /// repeat has to be (§auto-repeat).
    pub fn isFixed(size: TrackSize) bool {
        return switch (size) {
            .breadth => |breadth| breadth.isLength(),
            .range => |range| range.min.isLength() or range.max.isLength(),
            .fit_content => false,
        };
    }
};

/// One part of a track list, CSS's `<track-list>`: the names of the line
/// between two tracks, a track, or `repeat()` (§track-sizing).
pub const TrackPart = union(enum) {
    /// The names of a line: CSS's `[a b]`. Names next to each other belong
    /// to the same line.
    names: []const []const u8,
    track: TrackSize,
    repeat: Repeat,
};

/// CSS's `repeat()` (§repeat-notation). The parts it repeats are names and
/// tracks. A `repeat` among them is invalid and repeats nothing.
pub const Repeat = struct {
    count: Count,
    parts: []const TrackPart,

    pub const Count = union(enum) {
        /// That many times, at least once.
        times: u32,
        /// As often as the tracks fit in the container: CSS's `auto-fill`.
        auto_fill,
        /// As `auto_fill`, and then the repeated tracks that hold no item
        /// collapse: CSS's `auto-fit` (§auto-repeat).
        auto_fit,
    };
};

/// Which way the auto-placement algorithm fills the grid: CSS's
/// `grid-auto-flow` (§grid-auto-flow-property).
pub const Flow = enum(u1) {
    /// Row after row, adding rows as needed.
    row,
    /// Column after column, adding columns as needed.
    column,
};

/// Where an item goes in its area along one axis: CSS's `justify-self` and
/// `align-self`, and on the container, `justify-items` and `align-items`
/// (§row-align, §column-align).
///
/// An item that does not fit runs past the edge that its alignment has it
/// leave, and one whose alignment ends in `safe` past the end alone
/// (css-align-3 §4.4). `self_start`, `left` and their kin are safe unless
/// they end in `unsafe`.
pub const SelfAlignment = enum(u8) {
    /// What the container's `justify_items` or `align_items` says. On the
    /// container, `normal`.
    auto,
    /// CSS's `normal`, which stretches an item, as it does every item with
    /// no aspect ratio (§grid-item-sizing).
    normal,
    /// An item whose size is `auto` fills its area, within its minimum and
    /// maximum.
    stretch,
    start,
    end,
    center,
    /// Down a row, the item's first baseline lines up with those of the
    /// other items that start in the row and align so, as css-align-3 §9.3
    /// aligns a baseline-sharing group, and the group sits at the row's
    /// start. Across a column, the same with the items that start in it, and
    /// the baselines run down it.
    baseline,
    /// The same with the last baselines of the items that end in the row,
    /// and the group at the row's end.
    last_baseline,
    center_safe,
    end_safe,
    /// Where the item's own text starts.
    self_start,
    self_start_unsafe,
    self_end,
    self_end_unsafe,
    /// The left edge of a column, and `start` down a row.
    left,
    left_unsafe,
    right,
    right_unsafe,
    /// The side that the items of `grid-lanes` stack from, and `start` in a
    /// grid: CSS's `flow-start` and `flex-start` (css-align-3 §4.1).
    flow_start,
    flow_end,
    flow_end_safe,

    fn isBaseline(alignment: SelfAlignment) bool {
        return alignment == .baseline or alignment == .last_baseline;
    }
};

/// Where the baseline lies that an item aligns by along an axis, and the group
/// of its tracks that shares it (css-align-3 §9.2).
pub const Baseline = struct {
    /// Whether the group stands at the bottom or the right end of the tracks,
    /// where the blocks of the item start for its first baseline, and end for
    /// its last.
    is_high: bool,
    /// How far the baseline lies inside the edge of its border box there.
    reach: f32,
};

/// How a `Baseline` follows the size of its item, which its area may give
/// another one than its content did.
pub const Shift = struct {
    /// The size that `Baseline.reach` is for.
    size: f32,
    /// What each pixel of size past that adds to it: none for a line of text
    /// that stands at the edge, and one for a bottom edge seen from the top.
    slope: f32,
};

/// Where the tracks go when they do not fill the container along one axis:
/// CSS's `justify-content` and `align-content` (§grid-align). `safe` and
/// `unsafe` are as `SelfAlignment` says.
pub const ContentAlignment = enum(u8) {
    /// CSS's `normal`, which a grid treats as `stretch`.
    normal,
    start,
    end,
    center,
    /// The free space goes to the tracks whose upper bound is `auto`, in
    /// equal shares (§algo-stretch), and what is left as `start`.
    stretch,
    /// The free space goes between tracks, and a lone track starts at the
    /// start.
    space_between,
    /// Each track gets the same space on both its sides.
    space_around,
    /// The space at either end and between any two tracks is the same.
    space_evenly,
    start_safe,
    center_safe,
    end_safe,
    /// The left edge of the container, and `start` for rows.
    left,
    left_unsafe,
    right,
    right_unsafe,
    /// As `SelfAlignment` says.
    flow_start,
    flow_end,
    flow_end_safe,
};

/// How a container of `grid-lanes` packs its items into the tracks of its
/// grid axis (css-grid-3 §grid-lanes-model). Its stacking axis has no
/// tracks: each item goes after those before it in the same tracks.
pub const Lanes = struct {
    direction: Direction = .normal,
    /// CSS's `fill-reverse`: the items stack from the end of the stacking
    /// axis.
    is_fill_reversed: bool = false,
    /// CSS's `track-reverse`: placement takes the last tracks first.
    is_track_reversed: bool = false,
    /// CSS's `dense` in `grid-lanes-pack`: an item fills a space that a
    /// spanning item left before it.
    is_dense: bool = false,
    /// CSS's `fit-tolerance`: how much further along the stacking axis one
    /// place may lie than another and still count as level with it. A
    /// percent is of the content box along the grid axis, and `auto` is
    /// `infinite`.
    tolerance: Length = .{ .fixed = 16 },
    /// Whether `tolerance` is the font size that `fit-tolerance: normal` takes,
    /// which moves to no length.
    is_tolerance_normal: bool = false,

    /// CSS's `grid-lanes-direction` (§grid-lanes-direction-property).
    pub const Direction = enum {
        /// `row` where the template gives rows and no columns, and `column`
        /// elsewhere.
        normal,
        /// The tracks are rows, and the items stack across.
        row,
        /// The tracks are columns, and the items stack down.
        column,
    };
};

/// What a grid container declares for its grid.
pub const Template = struct {
    /// CSS's `grid-template-columns`. Empty is `none`.
    columns: []const TrackPart = &.{},
    /// CSS's `grid-template-rows`. Empty is `none`.
    rows: []const TrackPart = &.{},
    /// CSS's `grid-template-areas`, one string for each row, as CSS writes
    /// them. A template that is not valid CSS is `none`, as the
    /// specification has it (§grid-template-areas-property). Empty is
    /// `none`.
    areas: []const []const u8 = &.{},
    /// Whether each string of `areas` is a column instead.
    are_areas_turned: bool = false,
    /// CSS's `grid-auto-columns`: the sizes of the columns that the column
    /// templates do not size, repeated (§auto-tracks).
    auto_columns: []const TrackSize = &.{TrackSize.auto},
    /// CSS's `grid-auto-rows`.
    auto_rows: []const TrackSize = &.{TrackSize.auto},
    flow: Flow = .row,
    /// CSS's `dense` in `grid-auto-flow`: auto-placement fills holes earlier
    /// in the grid.
    is_dense: bool = false,
    /// CSS's `column-gap` and `row-gap` (§gutters). A percent is of the
    /// content box, and of nothing while the content box is not known.
    column_gap: Length = .zero,
    row_gap: Length = .zero,
    justify_items: SelfAlignment = .normal,
    align_items: SelfAlignment = .normal,
    justify_content: ContentAlignment = .normal,
    align_content: ContentAlignment = .normal,
    /// What CSS's `display: grid-lanes` declares past a grid, or null for a
    /// grid.
    lanes: ?Lanes = null,

    /// The axis along which the items of `grid-lanes` stack where the axes
    /// `subgrid` are its parent's, or null for a grid (css-grid-3
    /// §grid-lanes-direction-property).
    pub fn stackingAxis(template: *const Template, subgrid: Axes) ?Axis {
        const lanes = template.lanes orelse return null;
        return switch (lanes.direction) {
            .normal => if (template.columns.len == 0 and !subgrid.columns and (template.rows.len != 0 or subgrid.rows)) .horizontal else .vertical,
            .row => .horizontal,
            .column => .vertical,
        };
    }

    /// The same grid with its rows as columns and its columns as rows, where
    /// the axes `subgrid` are its parent's and its text reads right to left
    /// where `is_right_to_left`.
    pub fn turned(template: *const Template, subgrid: Axes, is_right_to_left: bool) Template {
        var lanes = template.lanes;
        if (template.stackingAxis(subgrid)) |axis| lanes.?.direction = switch (axis) {
            .horizontal => .column,
            .vertical => .row,
        };
        return .{
            .lanes = lanes,
            .columns = template.rows,
            .rows = template.columns,
            .areas = template.areas,
            .are_areas_turned = !template.are_areas_turned,
            .auto_columns = template.auto_rows,
            .auto_rows = template.auto_columns,
            .flow = switch (template.flow) {
                .row => .column,
                .column => .row,
            },
            .is_dense = template.is_dense,
            .column_gap = template.row_gap,
            .row_gap = template.column_gap,
            .justify_items = template.align_items,
            .align_items = css_alignment.alongText(template.justify_items, is_right_to_left),
            .justify_content = template.align_content,
            .align_content = css_alignment.alongText(template.justify_content, is_right_to_left),
        };
    }

    pub fn tracks(template: *const Template, axis: Axis) []const TrackPart {
        return switch (axis) {
            .horizontal => template.columns,
            .vertical => template.rows,
        };
    }

    /// Whether the tracks along `axis` have an `auto-fill` or an `auto-fit`
    /// repeat.
    pub fn hasAutoRepeat(template: *const Template, axis: Axis) bool {
        for (template.tracks(axis)) |part| if (part == .repeat and part.repeat.count != .times) return true;
        return false;
    }

    fn autoTracks(template: *const Template, axis: Axis) []const TrackSize {
        const sizes = switch (axis) {
            .horizontal => template.auto_columns,
            .vertical => template.auto_rows,
        };
        return if (sizes.len == 0) &.{TrackSize.auto} else sizes;
    }

    pub fn gap(template: *const Template, axis: Axis) Length {
        return switch (axis) {
            .horizontal => template.column_gap,
            .vertical => template.row_gap,
        };
    }

    fn items(template: *const Template, axis: Axis) SelfAlignment {
        return switch (axis) {
            .horizontal => template.justify_items,
            .vertical => template.align_items,
        };
    }

    pub fn content(template: *const Template, axis: Axis) ContentAlignment {
        return switch (axis) {
            .horizontal => template.justify_content,
            .vertical => template.align_content,
        };
    }
};

/// One edge of an item's area: CSS's `<grid-line>` (§line-placement).
pub const Line = union(enum) {
    /// Placed by the auto-placement algorithm, or one track from the other
    /// edge.
    auto,
    /// The line of that number, counted from 1 at the start of the explicit
    /// grid or from -1 at its end. With a name, only lines of that name
    /// count, and every line outside the explicit grid has every name. A
    /// number of 0 is invalid and is `auto`.
    nth: Nth,
    /// CSS's `<custom-ident>`: the edge of the area of that name, else the
    /// first line of that name.
    ident: []const u8,
    /// This many lines from the other edge, or this many lines of a name.
    span: Span,

    pub const Nth = struct { index: i32, name: ?[]const u8 = null };
    pub const Span = struct { count: u32 = 1, name: ?[]const u8 = null };
};

/// Where an item goes along one axis: CSS's `grid-column-start` and
/// `grid-column-end`, or the pair for rows.
pub const Placement = struct {
    start: Line = .auto,
    end: Line = .auto,

    /// CSS's `grid-column: <start>`: from that line, one track.
    pub fn at(start: i32) Placement {
        return .{ .start = .{ .nth = .{ .index = start } } };
    }

    /// CSS's `grid-column: <start> / <end>`.
    pub fn lines(start: i32, end: i32) Placement {
        return .{ .start = .{ .nth = .{ .index = start } }, .end = .{ .nth = .{ .index = end } } };
    }

    /// CSS's `grid-column: <start> / span <count>`.
    pub fn from(start: i32, count: u32) Placement {
        return .{ .start = .{ .nth = .{ .index = start } }, .end = .{ .span = .{ .count = count } } };
    }

    /// CSS's `grid-column: span <count>`: placed by the auto-placement
    /// algorithm, across that many tracks.
    pub fn span(count: u32) Placement {
        return .{ .start = .{ .span = .{ .count = count } } };
    }

    /// CSS's `grid-column: <name>`: across the area of that name, or at the
    /// lines of that name.
    pub fn named(name: []const u8) Placement {
        return .{ .start = .{ .ident = name }, .end = .{ .ident = name } };
    }
};

/// What a grid item declares. Sizes are of its border box, as CSS's
/// `box-sizing: border-box` measures them, and a percent of a size is of
/// its area.
pub const Item = struct {
    /// CSS's `grid-column-start` and `grid-column-end`.
    column: Placement = .{},
    /// CSS's `grid-row-start` and `grid-row-end`.
    row: Placement = .{},
    /// CSS's `order`: auto-placement takes items by it, then by their index.
    order: i32 = 0,
    justify_self: SelfAlignment = .auto,
    align_self: SelfAlignment = .auto,
    width: Length = .auto,
    height: Length = .auto,
    /// An `auto` minimum is the item's automatic minimum size (§min-size-auto).
    min_width: Length = .auto,
    min_height: Length = .auto,
    /// An `auto` maximum is none.
    max_width: Length = .auto,
    max_height: Length = .auto,
    margin: Margin = .{},
    /// What its border and padding take across and down, which it is never
    /// smaller than.
    padding: [2]f32 = .{ 0, 0 },
    /// Whether the item scrolls its content, which leaves it no automatic
    /// minimum size.
    is_scroll_container: bool = false,
    /// Whether it has an aspect ratio, which leaves `normal` less to
    /// stretch and may make its width depend on its height.
    has_ratio: bool = false,
    /// Whether it is a picture, which `normal` stretches along neither axis.
    is_replaced: bool = false,
    /// Whether it may align by a baseline across its columns. The layout looks
    /// for such an alignment only where this says so.
    may_share_columns: bool = false,
    /// Whether its own columns and text run from right to left, and its own
    /// rows from the bottom up, and whether those of the grid or subgrid it is
    /// in do.
    is_reversed: [2]bool = @splat(false),
    is_in_reversed: [2]bool = @splat(false),
    /// What it declares as a subgrid, when it is one.
    subgrid: ?*const Subgrid = null,

    /// Gives the item of a grid whose rows are its columns, and whose text
    /// reads right to left where `is_right_to_left`, its place there.
    pub noinline fn turn(item: *Item, is_right_to_left: bool) void {
        std.mem.swap(Placement, &item.column, &item.row);
        std.mem.swap(SelfAlignment, &item.justify_self, &item.align_self);
        item.align_self = css_alignment.alongText(item.align_self, is_right_to_left);
    }

    pub fn placement(item: *const Item, axis: Axis) Placement {
        return switch (axis) {
            .horizontal => item.column,
            .vertical => item.row,
        };
    }

    /// Takes the sizes, the limits and the padding of `sized`, which are of
    /// border boxes, and keeps its place.
    pub fn takeSizes(item: *Item, sized: *const Item) void {
        inline for (.{ "width", "height", "min_width", "min_height", "max_width", "max_height", "padding" }) |name| @field(item, name) = @field(sized, name);
    }

    /// Whether its content gives it its size along `axis`: a size of content,
    /// or `auto` where it does not stretch.
    pub fn isContentSized(item: *const Item, axis: Axis, template: *const Template) bool {
        return switch (item.size(axis)) {
            .min_content, .max_content, .fit_content => true,
            .auto => item.fitsContent(axis, template),
            .calculated => |calculated| switch (calculated.over) {
                .min_content, .max_content, .fit_content => true,
                .auto => item.fitsContent(axis, template),
                .stretch => false,
            },
            .fixed, .percent, .mixed => false,
        };
    }

    /// Whether a size of `auto` along `axis` is of its content.
    inline fn fitsContent(item: *const Item, axis: Axis, template: *const Template) bool {
        return item.alignment(axis, template) != .stretch or item.margin.start(axis) == .auto or item.margin.end(axis) == .auto;
    }

    pub fn alignment(item: *const Item, axis: Axis, template: *const Template) SelfAlignment {
        const used = item.declaredAlignment(axis, template);
        return switch (used) {
            .auto, .normal => if (item.has_ratio) item.ratioAlignment(axis, template) else .stretch,
            else => used,
        };
    }

    /// What it declares for its alignment along `axis`, or what the grid does
    /// for its items.
    pub inline fn declaredAlignment(item: *const Item, axis: Axis, template: *const Template) SelfAlignment {
        const own = switch (axis) {
            .horizontal => item.justify_self,
            .vertical => item.align_self,
        };
        return if (own == .auto) template.items(axis) else own;
    }

    /// What `normal` aligns an item with an aspect ratio as along `axis`
    /// (§grid-item-sizing): it stretches across unless its height gives its
    /// width, and down it takes the height its width gives it.
    noinline fn ratioAlignment(item: *const Item, axis: Axis, template: *const Template) SelfAlignment {
        if (axis == .vertical or item.is_replaced) return .start;
        return switch (item.height) {
            .fixed, .percent, .mixed => .start,
            .auto => if (item.isStretchedDown(template)) .start else .stretch,
            .calculated => |calculated| if (calculated.over == .stretch or (calculated.over == .auto and item.isStretchedDown(template))) .start else .stretch,
            .min_content, .max_content, .fit_content => .stretch,
        };
    }

    /// Whether its alignment says `stretch` down its area, and not `normal`.
    fn isStretchedDown(item: *const Item, template: *const Template) bool {
        const used = if (item.align_self == .auto) template.items(.vertical) else item.align_self;
        return used == .stretch and item.margin.start(.vertical) != .auto and item.margin.end(.vertical) != .auto;
    }

    /// Whether its width depends on the height its area gives it, which it
    /// is asked for again once its rows are sized.
    fn isHeightDependent(item: *const Item, template: *const Template) bool {
        if (!item.has_ratio) return false;
        return switch (item.height) {
            .percent, .mixed => true,
            .auto => item.isStretchedDown(template),
            .calculated => |calculated| calculated.over == .stretch or (calculated.over == .auto and item.isStretchedDown(template)),
            .fixed, .min_content, .max_content, .fit_content => false,
        };
    }

    /// The height that rows `area` high give an item that
    /// `isHeightDependent`.
    fn heightIn(item: *const Item, area: f32) f32 {
        const margins = (item.margin.start(.vertical).resolve(area) orelse 0) + (item.margin.end(.vertical).resolve(area) orelse 0);
        const height = item.height.resolve(area) orelse if (item.height == .calculated) item.height.calculated.resolve(area, area - margins) else area - margins;
        return @max(clampSize(height, item.min_height.resolve(area) orelse 0, item.max_height.resolve(area) orelse inf), 0);
    }

    pub fn size(item: *const Item, axis: Axis) Length {
        return switch (axis) {
            .horizontal => item.width,
            .vertical => item.height,
        };
    }

    pub fn minimum(item: *const Item, axis: Axis) Length {
        return switch (axis) {
            .horizontal => item.min_width,
            .vertical => item.min_height,
        };
    }

    pub fn maximum(item: *const Item, axis: Axis) Length {
        return switch (axis) {
            .horizontal => item.max_width,
            .vertical => item.max_height,
        };
    }

    /// Where it has its size, its minimum and its maximum along `axis`.
    fn lengths(item: *Item, axis: Axis) [3]*Length {
        return switch (axis) {
            .horizontal => .{ &item.width, &item.min_width, &item.max_width },
            .vertical => .{ &item.height, &item.min_height, &item.max_height },
        };
    }
};

/// The border and the padding of a subgrid on each side, which its items at
/// that edge count as margin when they size its parent's tracks
/// (§subgrid-margins).
pub const Insets = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub fn start(insets: Insets, axis: Axis) f32 {
        return switch (axis) {
            .horizontal => insets.left,
            .vertical => insets.top,
        };
    }

    pub fn end(insets: Insets, axis: Axis) f32 {
        return switch (axis) {
            .horizontal => insets.right,
            .vertical => insets.bottom,
        };
    }
};

/// The axes of a grid that a subgrid takes from its parent.
pub const Axes = struct {
    columns: bool = false,
    rows: bool = false,

    /// Whether it takes either.
    pub fn isAny(axes: Axes) bool {
        return axes.columns or axes.rows;
    }
};

/// What an item that is itself a grid declares when it takes its tracks
/// along one axis or both from the grid it is in: CSS's `subgrid` in
/// `grid-template-columns` or `grid-template-rows` (§subgrids). Its own
/// items follow it in the items, `count` of them with their own items.
pub const Subgrid = struct {
    /// Its own grid. Along an axis it takes from its parent, the track list
    /// gives only the names of its lines, one line for each `names` part, as
    /// CSS's `<line-name-list>` does, and a gap of `auto` is its parent's.
    template: Template = .{},
    /// Whether its columns, and its rows, are its parent's.
    columns: bool = false,
    rows: bool = false,
    insets: Insets = .{},
    /// How many of the items after it are its own items and theirs.
    count: u32 = 0,

    pub fn axis(subgrid: *const Subgrid, along: Axis) bool {
        return switch (along) {
            .horizontal => subgrid.columns,
            .vertical => subgrid.rows,
        };
    }

    /// The size along `along` of its content box, where `placed` says how
    /// large the subgrid is.
    pub fn content(subgrid: *const Subgrid, along: Axis, placed: *const Placed) f32 {
        return @max(placed.size[@backingInt(along)] - subgrid.insets.start(along) - subgrid.insets.end(along), 0);
    }
};

/// Which of an item's content sizes a context is asked for.
pub const Intrinsic = enum(u1) {
    /// The smallest it can be without overflowing: every soft wrap taken.
    min_content,
    /// What it takes with no wrap it need not take.
    max_content,
};

/// What the tracks of one axis are sized in.
pub const Space = struct {
    /// The size of the container's content box, or the constraint it is
    /// sized under while that is not known (§algo-terms, available grid
    /// space). A container whose height is `auto` is sized as under a
    /// max-content constraint.
    available: Available,
    /// The least and the most the content box may be.
    min: f32 = 0,
    max: f32 = inf,
    /// Whether the tracks made the content box, which a maximum then cut:
    /// they grow to their limits past it.
    is_cut: bool = false,
    /// Whether the content gives the content box its size, of which an item of
    /// lanes then takes no share (CSS 2.2 §10.5), and only the gap does.
    is_open: bool = false,

    /// A content box of a known size.
    pub fn definite(length: f32) Space {
        return .{ .available = .{ .definite = length } };
    }

    pub const min_content: Space = .{ .available = .min_content };
    pub const max_content: Space = .{ .available = .max_content };

    /// The size of the content box when it is known, within the limits.
    pub fn size(space: Space) ?f32 {
        return switch (space.available) {
            .definite => |length| clampSize(length, space.min, space.max),
            .min_content, .max_content => null,
        };
    }

    /// The constraint the container is sized under, or null for a size that
    /// is known.
    pub fn constraint(space: Space) ?Intrinsic {
        return switch (space.available) {
            .definite => null,
            .min_content => .min_content,
            .max_content => .max_content,
        };
    }
};

pub const Available = union(enum) {
    definite: f32,
    min_content,
    max_content,
};

/// An item's border box, from the start of the container's content box.
pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
};

/// A run of tracks, by the index of the first and one past the last.
pub const Run = struct {
    start: u32,
    end: u32,

    /// `span` tracks from `start` on.
    pub fn from(start: u32, span: u32) Run {
        return .{ .start = start, .end = start + span };
    }

    /// `from` in a grid of `limit` tracks: what reaches past them ends with
    /// the last, and what lies past them is in it (§overlarge-grids).
    fn clamped(start: u32, span: u32, limit: u32) Run {
        const first = @min(start, limit - 1);
        return .{ .start = first, .end = if (start < limit) @min(start + span, limit) else limit };
    }

    pub fn count(run: Run) u32 {
        return run.end - run.start;
    }
};

/// A track sizing function once percentages are resolved, or treated as
/// `auto` where they cannot be (§algo-terms).
const Function = union(enum) {
    fixed: f32,
    fr: f32,
    min_content,
    max_content,
    auto,
    /// An upper bound of `fit-content()`, with its limit.
    fit_content: f32,

    pub fn isFlexible(function: Function) bool {
        return function == .fr;
    }

    pub fn isIntrinsic(function: Function) bool {
        return switch (function) {
            .min_content, .max_content, .auto, .fit_content => true,
            .fixed, .fr => false,
        };
    }

    /// Whether an upper bound counts as `max-content`, as `auto` and
    /// `fit-content()` do except where the specification says otherwise.
    fn isMaxContent(function: Function) bool {
        return switch (function) {
            .max_content, .auto, .fit_content => true,
            .min_content, .fixed, .fr => false,
        };
    }
};

/// The lower bound of `size` (§algo-terms, min track sizing function).
fn minFunction(size: TrackSize, basis: ?f32) Function {
    return switch (size) {
        .breadth => |breadth| if (breadth == .fr) .auto else resolveBreadth(breadth, basis),
        // A `fr` lower bound is invalid CSS.
        .range => |range| if (range.min == .fr) .auto else resolveBreadth(range.min, basis),
        .fit_content => .auto,
    };
}

/// The upper bound of `size` (§algo-terms, max track sizing function).
fn maxFunction(size: TrackSize, basis: ?f32) Function {
    return switch (size) {
        .breadth => |breadth| resolveBreadth(breadth, basis),
        .range => |range| resolveBreadth(range.max, basis),
        // A limit that cannot resolve limits nothing.
        .fit_content => |limit| .{ .fit_content = limit.resolve(basis) orelse inf },
    };
}

fn resolveBreadth(breadth: Breadth, basis: ?f32) Function {
    return switch (breadth) {
        .fixed => |length| .{ .fixed = @max(length, 0) },
        // §track-sizes: a percentage of a size that depends on the tracks is
        // `auto`.
        .percent => |fraction| if (basis) |known| .{ .fixed = @max(fraction * known, 0) } else .auto,
        .mixed => |mixed| if (basis) |known| .{ .fixed = @max(mixed.resolve(known), 0) } else .auto,
        .fr => |factor| .{ .fr = @max(factor, 0) },
        .min_content => .min_content,
        .max_content => .max_content,
        .auto => .auto,
    };
}

/// CSS's clamp of a size between a minimum and a maximum, where the minimum
/// wins.
fn clampSize(value: f32, min: f32, max: f32) f32 {
    return @max(min, @min(value, max));
}

/// One track of the implicit grid and what sizing finds for it.
pub const Track = struct {
    size: TrackSize,
    /// Whether it came from an `auto-fit` repeat.
    is_auto_fit: bool = false,
    /// Whether it is an `auto-fit` track that no item is in, which sizes to
    /// nothing and takes no gutter (§auto-repeat).
    is_collapsed: bool = false,
    min: Function = .auto,
    max: Function = .auto,
    /// §algo-track-sizing: the size, which grows through the algorithm.
    base: f32 = 0,
    /// The size the base size grows towards, or infinity.
    limit: f32 = 0,
    /// Scratch of §extra-space: the planned and the item-incurred increase.
    planned: f32 = 0,
    incurred: f32 = 0,
    /// §algo-spanning-items: its growth limit became finite in the step for
    /// intrinsic maximums.
    is_growable: bool = false,
    /// Scratch: an item of the group being accommodated spans it.
    is_touched: bool = false,
    /// Scratch: it takes no more space in this distribution.
    is_frozen: bool = false,
    /// Scratch of §algo-find-fr-size.
    is_inflexible: bool = false,
    /// Where it starts after alignment, from the start of the content box.
    offset: f32 = 0,

    /// Whether it and `other` have the same sizing functions.
    pub fn sizesAs(track: *const Track, other: *const Track) bool {
        return std.meta.eql(track.min, other.min) and std.meta.eql(track.max, other.max);
    }
};

/// Where an item's placement put it along one axis before auto-placement:
/// between two lines, numbered from 0 at the start of the explicit grid, or
/// across so many tracks at a place still to find.
const Resolved = union(enum) {
    definite: struct { start: i32, end: i32 },
    auto: u32,

    pub fn isDefinite(resolved: Resolved) bool {
        return resolved == .definite;
    }

    fn count(resolved: Resolved) u32 {
        return switch (resolved) {
            .definite => |lines| @intCast(lines.end - lines.start),
            .auto => |tracks| tracks,
        };
    }

    /// The lines clamped to a grid of `span` tracks with no implicit ones,
    /// of which they hold at least one, or a span no larger than it.
    pub fn within(resolved: Resolved, span: u32) Resolved {
        const last: i32 = @intCast(span);
        return switch (resolved) {
            .definite => |lines| inside: {
                const start = std.math.clamp(lines.start, 0, last - 1);
                break :inside .{ .definite = .{ .start = start, .end = std.math.clamp(lines.end, start + 1, last) } };
            },
            .auto => |tracks| .{ .auto = @min(tracks, span) },
        };
    }
};

/// What layout keeps for one item.
pub const Placed = struct {
    resolved: [2]Resolved = .{ .{ .auto = 1 }, .{ .auto = 1 } },
    /// The tracks it is in, per axis, numbered from 0 at the start of the
    /// implicit grid.
    run: [2]Run = .{ .{ .start = 0, .end = 1 }, .{ .start = 0, .end = 1 } },
    /// The min-content and the max-content size of its border box, per axis.
    content: [2][2]f32 = .{ .{ 0, 0 }, .{ 0, 0 } },
    /// The size of its area, per axis, once arranged.
    area: [2]f32 = .{ 0, 0 },
    /// Its border box, per axis: from the start of the content box, and
    /// its size.
    offset: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    /// What it contributes to the tracks of each axis, as last sized.
    contribution: [2]Contribution = @splat(.{}),
    /// Its automatic minimum size along each axis while its area is not
    /// known (§min-size-auto).
    automatic: [2]f32 = .{ 0, 0 },
    /// Whether it spans a flexible track, per axis, as last sized.
    is_flexible: [2]bool = .{ false, false },
    /// Whether it declares no size, limit, margin or alignment of its own
    /// along an axis and its container stretches it there, which sizes it
    /// as its area.
    is_plain: [2]bool = .{ false, false },
    /// The subgrid it is an item of, as an index into the items, or `none`.
    owner: u32 = none,
    /// When it is a subgrid, its layout among `subgrids`, else `none`.
    child: u32 = none,
    /// How many subgrids it is inside.
    depth: u16 = 0,
    /// Per axis, the depth of the layout whose tracks it is in: its own
    /// grid's, or along an axis its subgrids take from their parents, the
    /// first grid up that sizes its own.
    sizer: [2]u16 = .{ 0, 0 },
    /// Whether it is a subgrid along an axis, which leaves it empty for
    /// sizing along it (§subgrid-size-contribution).
    is_empty: [2]bool = .{ false, false },
    /// The tracks it is in, per axis, numbered as the tracks of the layout
    /// that sizes them.
    outer: [2]Run = .{ .{ .start = 0, .end = 1 }, .{ .start = 0, .end = 1 } },
    /// When it is a subgrid along an axis, whether an item of its own lies
    /// at its start and at its end there.
    has_edge: [2][2]bool = .{ .{ false, false }, .{ false, false } },
    /// The margin its subgrids add at its start and end along each axis
    /// (§subgrid-margins and §subgrid-gaps).
    extra: [2][2]f32 = .{ .{ 0, 0 }, .{ 0, 0 } },
    /// Which of the `sharers` of the layout that sizes its tracks it is, per
    /// axis, where it aligns by a baseline there.
    sharer: [2]u32 = .{ 0, 0 },

    pub const none = std.math.maxInt(u32);

    /// The row it starts in, or where `is_first` is false the one it ends in,
    /// numbered as the rows of the layout that sizes them.
    fn edgeRow(placed: *const Placed, is_first: bool) u32 {
        return if (is_first) placed.outer[1].start else placed.outer[1].end - 1;
    }

    /// Whether `other` starts before it, row by row, or where `is_first` is
    /// false ends after it.
    fn isPassedBy(placed: *const Placed, other: *const Placed, is_first: bool) bool {
        const row, const column = .{ placed.edgeRow(is_first), if (is_first) placed.run[0].start else placed.run[0].end };
        const other_row, const other_column = .{ other.edgeRow(is_first), if (is_first) other.run[0].start else other.run[0].end };
        if (other_row != row) return (other_row < row) == is_first;
        return other_column != column and (other_column < column) == is_first;
    }
};

/// What one item contributes to the tracks of one axis while they are sized
/// (§algo-content, css-sizing-3 §intrinsic-contribution).
pub const Contribution = struct {
    /// The smallest outer size it can have: its minimum contribution.
    minimum: f32 = 0,
    min_content: f32 = 0,
    max_content: f32 = 0,
};

/// A name of a line of the explicit grid.
const Name = struct {
    axis: Axis,
    /// Numbered from 0 at the start of the explicit grid. A name a
    /// subgrid inherits from an area keeps the area's edge even past the
    /// subgrid's lines, and names the nearest of them.
    line: i32,
    name: []const u8,
    /// A subgrid's line inherits the names a parent's area implies, which
    /// are the area's name and `-start` or `-end` (§subgrid-area-inheritance).
    suffix: Suffix = .none,

    const Suffix = enum(u2) { none, start, end };

    /// Whether this is the name `wanted`.
    fn isNamed(entry: Name, wanted: []const u8) bool {
        return switch (entry.suffix) {
            .none => std.mem.eql(u8, entry.name, wanted),
            .start => isSuffixed(wanted, entry.name, "-start"),
            .end => isSuffixed(wanted, entry.name, "-end"),
        };
    }

    /// Whether this is the name `base` followed by `suffix`.
    fn isSuffixedName(entry: Name, base: []const u8, suffix: []const u8) bool {
        return switch (entry.suffix) {
            .none => isSuffixed(entry.name, base, suffix),
            .start => std.mem.eql(u8, suffix, "-start") and std.mem.eql(u8, entry.name, base),
            .end => std.mem.eql(u8, suffix, "-end") and std.mem.eql(u8, entry.name, base),
        };
    }
};

/// A named area of `grid-template-areas`.
const Area = struct {
    name: []const u8,
    run: [2]Run,
    cells: u32,
};

/// An item that aligns by a baseline along an axis.
pub const Sharer = struct {
    /// Its number among the items of its layout.
    number: u32,
    baseline: Baseline,
    /// Null where its size is its content's or its own, whatever its area.
    shift: ?Shift = null,
    /// What its size in its area adds to the reach of its baseline.
    grown: f32 = 0,
    /// The space that lines its baseline up with those of its group, or null
    /// where it shares none after all.
    shim: ?f32 = null,

    /// Whether its size along `axis` is a share of the `run` of `tracks` that
    /// their content sizes, as it does flexible ones where it gives the
    /// container its size, `is_open`. That leaves the item its fallback
    /// alignment (§row-align).
    pub fn isCyclic(axis: Axis, item: *const Item, run: Run, tracks: []const Track, is_open: bool) bool {
        return switch (item.size(axis)) {
            .percent, .mixed => for (tracks[run.start..run.end]) |track| {
                if (if (track.max == .fr) is_open else track.max.isIntrinsic() or track.min.isIntrinsic()) break true;
            } else false,
            else => false,
        };
    }

    /// How far its baseline lies inside the end of its tracks along `axis` that
    /// its group stands at.
    pub fn reach(sharer: *const Sharer, axis: Axis, item: *const Item, placed: *const Placed) f32 {
        const width = placed.area[0];
        const margin = if (sharer.baseline.is_high) item.margin.end(axis) else item.margin.start(axis);
        const extra = placed.extra[@backingInt(axis)][@intFromBool(sharer.baseline.is_high)];
        return (margin.resolve(if (axis == .horizontal) null else width) orelse 0) + extra + sharer.baseline.reach + sharer.grown;
    }
};

/// What layout keeps for one grid container: where its items went, its
/// tracks, and the scratch lists the algorithm reuses.
pub const Layout = struct {
    /// One for each item, in the order of the items.
    placed: std.ArrayList(Placed) = .empty,
    /// The records of this layout's items: all of `placed`, or for the
    /// layout of a subgrid, the part of its root's `placed` that holds its
    /// items.
    view: []Placed = &.{},
    /// One layout for each subgrid among the items, kept by the root.
    subgrids: std.ArrayList(Layout) = .empty,
    /// How many subgrids this layout's grid is inside, its first item's
    /// index among the root's items, and the index there of the subgrid it
    /// lays out, or `Placed.none` for the root.
    depth: u16 = 0,
    base: u32 = 0,
    self: u32 = Placed.none,
    /// The tracks of the implicit grid, per axis.
    tracks: [2]std.ArrayList(Track) = .{ .empty, .empty },
    /// The tracks of the explicit grid that the templates size, per axis,
    /// with whether each came from an `auto-fit` repeat.
    explicit: [2]std.ArrayList(Track) = .{ .empty, .empty },
    names: std.ArrayList(Name) = .empty,
    areas: std.ArrayList(Area) = .empty,
    /// The items in the order auto-placement takes them.
    order: std.ArrayList(u32) = .empty,
    /// Which cells of the grid an item covers, a row of bits for each track
    /// of the axis auto-placement fills.
    occupied: std.ArrayList(u64) = .empty,
    /// Where the last item placed in step 2 of auto-placement ends, for each
    /// track of the axis it fills.
    cursors: std.ArrayList(u32) = .empty,
    /// Scratch of §algo-content: the items that span more than one track
    /// and no flexible one, and the items that span a flexible track.
    group: std.ArrayList(u32) = .empty,
    flexible: std.ArrayList(u32) = .empty,
    /// Scratch of §algo-baseline-shims: for each track of an axis, the most
    /// room any item of the baseline-sharing group at its start needs before
    /// its baseline, and any of the one at its end after it.
    baseline_reaches: std.ArrayList([2]f32) = .empty,

    /// The tracks of the explicit grid, per axis, which is as many as the
    /// templates and the areas give.
    explicit_count: [2]u32 = .{ 0, 0 },
    /// How many tracks of the implicit grid come before the explicit grid,
    /// per axis.
    offset: [2]u32 = .{ 0, 0 },
    /// The rows and columns of the areas, or 0 when there are none.
    area_count: [2]u32 = .{ 0, 0 },
    /// Words of `occupied` for each track of the axis auto-placement fills.
    stride: u32 = 0,
    /// The gutter between two tracks, per axis, as last resolved.
    gap: [2]f32 = .{ 0, 0 },
    /// A hash of all that placement read, and whether it holds a result.
    placement_key: u64 = 0,
    is_placed: bool = false,
    /// Whether any item is a subgrid, without which every item is this
    /// layout's own and sizes its tracks as placed.
    has_subgrids: bool = false,
    /// The items of this layout's own that align by a baseline along each axis,
    /// as its tracks there were last measured.
    sharers: [2]std.ArrayList(Sharer) = .{ .empty, .empty },
    /// Whether the content gives the container its size along each axis, as the
    /// tracks of those items were last sized.
    is_open: [2]bool = @splat(false),
    /// Whether one of them has a size that only sized tracks give it.
    has_late_sharer: bool = false,
    /// Whether an item of this layout's own `isHeightDependent`, as
    /// its columns were last measured.
    has_height_dependent: bool = false,
    /// Whether the container's columns run from right to left, and its rows from
    /// the bottom up. The caller sets it on the layout of a grid of its own.
    is_reversed: [2]bool = @splat(false),
    /// Whether that differs between the grid and a subgrid in it, or
    /// between two of its subgrids.
    has_turned_subgrids: bool = false,
    /// Whether a subgrid has no item at one of its edges.
    has_bare_edges: bool = false,
    /// Whether a subgrid has a percent gap along an axis it takes from its
    /// parent, or its parent has.
    has_share_gap: bool = false,
    /// The size of the content box that `arrange` last placed the tracks of
    /// each axis in.
    size: [2]f32 = @splat(0),
    /// How the items stack in a container of `grid-lanes`.
    stack: grid_lanes.Stack = .{},

    pub const empty: Layout = .{};

    /// Whether the tracks of `axis` run from its end.
    pub fn isTurned(layout: *const Layout, axis: Axis) bool {
        return layout.is_reversed[@backingInt(axis)];
    }

    pub fn deinit(layout: *Layout, gpa: Allocator) void {
        layout.placed.deinit(gpa);
        for (layout.subgrids.items) |*child| child.deinit(gpa);
        layout.subgrids.deinit(gpa);
        for (&layout.tracks) |*list| list.deinit(gpa);
        for (&layout.explicit) |*list| list.deinit(gpa);
        layout.names.deinit(gpa);
        layout.areas.deinit(gpa);
        layout.order.deinit(gpa);
        layout.occupied.deinit(gpa);
        layout.cursors.deinit(gpa);
        layout.group.deinit(gpa);
        layout.flexible.deinit(gpa);
        layout.baseline_reaches.deinit(gpa);
        for (&layout.sharers) |*list| list.deinit(gpa);
        layout.stack.deinit(gpa);
        layout.* = undefined;
    }

    /// The tracks of `axis`, sized once `sizeTracks` ran and placed once
    /// `arrange` ran.
    pub fn trackCount(layout: *const Layout, axis: Axis) usize {
        return layout.tracks[@backingInt(axis)].items.len;
    }

    /// The size of track `index` of `axis`.
    pub fn trackSize(layout: *const Layout, axis: Axis, index: usize) f32 {
        return layout.tracks[@backingInt(axis)].items[index].base;
    }

    /// Whether lengths alone size track `index` of `axis`, so that its items
    /// overflow it.
    pub fn isTrackBounded(layout: *const Layout, axis: Axis, index: usize) bool {
        const track = &layout.tracks[@backingInt(axis)].items[index];
        return maxFunction(track.size, null) == .fixed and minFunction(track.size, null) == .fixed;
    }

    /// Where track `index` of `axis` starts, from the start of the content
    /// box.
    pub fn trackOffset(layout: *const Layout, axis: Axis, index: usize) f32 {
        return layout.tracks[@backingInt(axis)].items[index].offset;
    }

    /// The tracks item `index` is in along `axis`, numbered from 0 at the
    /// start of the implicit grid.
    pub fn itemTracks(layout: *const Layout, axis: Axis, index: usize) struct { start: u32, end: u32 } {
        const run = layout.view[index].run[@backingInt(axis)];
        return .{ .start = run.start, .end = run.end };
    }

    /// Where item `index`'s border box went, once both axes are arranged.
    pub fn itemRect(layout: *const Layout, index: usize) Rect {
        const placed = &layout.view[index];
        return .{ .x = placed.offset[0], .y = placed.offset[1], .w = placed.size[0], .h = placed.size[1] };
    }

    /// The width of the area of item `index`, once `arrange` placed the
    /// columns: the containing block of the item (§grid-item-sizing).
    pub fn areaWidth(layout: *const Layout, index: usize) f32 {
        return layout.view[index].area[0];
    }

    /// The height of the area of item `index`, once `arrange` placed the
    /// rows.
    pub fn areaHeight(layout: *const Layout, index: usize) f32 {
        return layout.view[index].area[1];
    }

    /// Lays out a grid container whose content box has a size along each
    /// axis, or fits its content, and returns the size of its content box.
    /// The items' rectangles are then in `itemRect`.
    pub fn layOut(
        layout: *Layout,
        gpa: Allocator,
        template: *const Template,
        items: []const Item,
        spaces: [2]Space,
        context: anytype,
    ) !struct { w: f32, h: f32 } {
        layout.stack.restart();
        _ = try layout.place(gpa, template, items, spaces);

        try layout.measure(gpa, .horizontal, template, items, context);
        const width = try layout.containerSize(gpa, .horizontal, template, items, spaces[0]);
        try layout.arrange(gpa, .horizontal, template, items, width);

        try layout.measure(gpa, .vertical, template, items, context);
        const height = try layout.containerSize(gpa, .vertical, template, items, spaces[1]);
        try layout.arrange(gpa, .vertical, template, items, height);

        // §algo-grid-sizing, steps 3 and 4: once, when the rows changed a
        // min-content width, or the rows are others than those that lanes were
        // stacked across in.
        if (try layout.remeasureWidths(context) or layout.stack.is_recounted) {
            _ = try layout.sizeTracks(gpa, .horizontal, template, items, sized(spaces[0], width));
            try layout.arrange(gpa, .horizontal, template, items, width);
            try layout.measure(gpa, .vertical, template, items, context);
            _ = try layout.sizeTracks(gpa, .vertical, template, items, sized(spaces[1], height));
            try layout.arrange(gpa, .vertical, template, items, height);
        }
        return .{ .w = width, .h = height };
    }

    /// The size of the content box along `axis`: the size `space` gives, or
    /// the sum of the tracks under its constraint (§intrinsic-sizes). The
    /// tracks are left sized in that box.
    fn containerSize(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, space: Space) !f32 {
        if (space.size()) |size| {
            _ = try layout.sizeTracks(gpa, axis, template, items, space);
            return size;
        }
        const grid = try layout.sizeTracks(gpa, axis, template, items, space);
        const size = clampSize(grid, space.min, space.max);
        // Sizing again in a box as large as the tracks under a max-content
        // constraint gives every track the size it has, unless a percent now
        // resolves, so zui skips it, as browsers do.
        if (space.available == .max_content and size == grid and !hasPercent(template, axis)) return size;
        _ = try layout.sizeTracks(gpa, axis, template, items, sized(space, size));
        return size;
    }

    /// `space` with its content box known to be `size`.
    fn sized(space: Space, size: f32) Space {
        return .{ .available = .{ .definite = size }, .min = space.min, .max = space.max };
    }

    // §placement and §auto-placement-algo.

    /// Puts every item in the grid: resolves its placement against the
    /// templates and the areas, and places the items that leave a position
    /// open, as the grid item placement algorithm does. `spaces` decide how
    /// often an `auto-fill` or `auto-fit` repeat repeats. Placement keeps its
    /// result while the template, the items and that count are unchanged.
    pub fn place(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, spaces: [2]Space) Allocator.Error!bool {
        var repeats: [2]u32 = .{
            autoRepeatCount(template.columns, spaces[0], template.column_gap),
            autoRepeatCount(template.rows, spaces[1], template.row_gap),
        };
        for ([2]Axis{ .horizontal, .vertical }) |axis| {
            layout.gap[@backingInt(axis)] = resolveGap(template.gap(axis), spaces[@backingInt(axis)].size());
        }
        var key = placementKey(template, items, repeats) +% @intFromBool(layout.is_reversed[0]);
        if (template.lanes != null) {
            @branchHint(.unlikely);
            key = grid_lanes.prepare(layout, template, spaces, key, &repeats);
        }
        if (layout.is_placed and key == layout.placement_key and layout.placed.items.len == items.len) {
            // Gaps, margins and insets move no item to other tracks, but the
            // margins of subgrid edges come from them.
            if (layout.has_subgrids) {
                grid_lanes.restartSubgrids(layout);
                layout.gapSubgrids(template, items);
                layout.lift(items);
            }
            return false;
        }
        layout.is_placed = false;
        if (template.lanes == null) layout.stack.leave();

        try layout.placed.resize(gpa, items.len);
        layout.view = layout.placed.items;
        @memset(layout.view, .{});
        layout.depth = 0;
        layout.base = 0;
        layout.self = Placed.none;
        const children = try layout.relate(gpa, items);
        while (layout.subgrids.items.len < children) try layout.subgrids.append(gpa, .empty);
        layout.has_subgrids = children > 0;
        layout.placement_key = key;
        try layout.placeTree(gpa, template, items, repeats);
        layout.is_placed = true;
        return true;
    }

    /// Places the items in a grid whose automatic repeats repeat `repeats`
    /// times, and those of each subgrid in it, once `relate` has related them.
    pub fn placeTree(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, repeats: [2]u32) Allocator.Error!void {
        layout.has_turned_subgrids = false;
        try layout.prepareGrid(gpa, template, repeats, .{ null, null });
        try layout.placeItems(gpa, template, items, .{ null, null });
        // Each subgrid places its items once its parent has placed it, and
        // a subgrid comes before its items.
        for (items, 0..) |*item, index| {
            const subgrid = item.subgrid orelse continue;
            const placed = &layout.view[index];
            const count = subgridCount(items, index);
            const parent: *const Layout = if (placed.owner == Placed.none) layout else &layout.subgrids.items[layout.view[placed.owner].child];
            const child = &layout.subgrids.items[placed.child];
            child.view = layout.view[index + 1 ..][0..count];
            child.base = @intCast(index + 1);
            child.self = @intCast(index);
            child.depth = placed.depth + 1;
            child.is_reversed = item.is_reversed;
            if (!std.meta.eql(item.is_reversed, item.is_in_reversed)) layout.has_turned_subgrids = true;
            try child.placeSubgrid(gpa, subgrid, items[index + 1 ..][0..count], parent, placed);
        }
        if (layout.has_subgrids) {
            layout.gapSubgrids(template, items);
            grid_lanes.markSizers(layout, items);
        }
        layout.lift(items);
    }

    /// Finds which subgrid each item is an item of, how deep it is, and
    /// which subgrid layout each subgrid takes, and returns how many
    /// subgrids there are.
    fn relate(layout: *Layout, gpa: Allocator, items: []const Item) Allocator.Error!u32 {
        // The open subgrids, each as its index and one past its last item.
        const open = &layout.group;
        open.clearRetainingCapacity();
        var children: u32 = 0;
        for (items, layout.view, 0..) |*item, *placed, index| {
            while (open.items.len > 0 and index >= open.items[open.items.len - 1]) open.items.len -= 2;
            placed.owner = if (open.items.len > 0) open.items[open.items.len - 2] else Placed.none;
            placed.depth = @intCast(open.items.len / 2);
            if (item.subgrid == null) continue;
            placed.child = children;
            children += 1;
            var end: u32 = @intCast(index + 1 + subgridCount(items, index));
            // A subgrid ends no later than the one it is in.
            if (open.items.len > 0) end = @min(end, open.items[open.items.len - 1]);
            try open.append(gpa, @intCast(index));
            try open.append(gpa, end);
        }
        return children;
    }

    /// Whether item `placed` is an item of this layout's grid, and not of a
    /// subgrid inside it.
    pub fn owns(layout: *const Layout, placed: *const Placed) bool {
        return placed.owner == layout.self;
    }

    /// Reads the template's areas and tracks into the explicit grid. Along
    /// an axis that `spans` gives, the grid is a subgrid's, as many tracks
    /// as its parent's that it spans, and its track list names its lines.
    fn prepareGrid(layout: *Layout, gpa: Allocator, template: *const Template, repeats: [2]u32, spans: [2]?u32) Allocator.Error!void {
        try layout.parseAreas(gpa, template.areas);
        if (template.are_areas_turned) layout.turnAreas();
        layout.names.clearRetainingCapacity();
        for ([2]Axis{ .horizontal, .vertical }) |axis| {
            const index = @backingInt(axis);
            if (spans[index]) |span| {
                const list = &layout.explicit[index];
                try list.resize(gpa, span);
                @memset(list.items, .{ .size = .auto });
                try layout.nameLines(gpa, axis, template.tracks(axis), span);
                layout.explicit_count[index] = span;
            } else {
                try layout.expand(gpa, axis, template.tracks(axis), repeats[index]);
                layout.explicit_count[index] = @intCast(@max(layout.explicit[index].items.len, layout.area_count[index]));
            }
        }
        if (layout.stack.axis) |axis| {
            @branchHint(.unlikely);
            try grid_lanes.dropTracks(layout, gpa, axis);
        }
    }

    /// Names the lines of a subgrid along `axis` from its `<line-name-list>`:
    /// each `names` part names the next line, and an `auto-fill` repeat
    /// repeats as often as the lines that are left take (§subgrid-listing).
    /// Names past the last line go.
    fn nameLines(layout: *Layout, gpa: Allocator, axis: Axis, parts: []const TrackPart, span: u32) Allocator.Error!void {
        var line: u32 = 0;
        for (parts, 0..) |part, position| switch (part) {
            .names => |names| {
                if (line <= span) for (names) |name| try layout.names.append(gpa, .{ .axis = axis, .line = @intCast(line), .name = name });
                line += 1;
            },
            .track => {},
            .repeat => |repeat| {
                const per = namedLines(repeat.parts);
                if (per == 0) continue;
                const times = switch (repeat.count) {
                    .times => |count| count,
                    .auto_fill, .auto_fit => (span + 1 -| line -| namedLines(parts[position + 1 ..])) / per,
                };
                for (0..@min(times, line_limit)) |_| {
                    for (repeat.parts) |inner| {
                        if (inner != .names) continue;
                        if (line <= span) for (inner.names) |name| try layout.names.append(gpa, .{ .axis = axis, .line = @intCast(line), .name = name });
                        line += 1;
                    }
                }
            },
        };
    }

    /// Resolves the placement of this grid's own items, places those that
    /// leave a position open, and builds the tracks. Along an axis that
    /// `spans` gives, a subgrid has no implicit tracks, so each area is
    /// clamped to the explicit grid (§subgrid-implicit).
    fn placeItems(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, spans: [2]?u32) Allocator.Error!void {
        if (layout.stack.axis != null) {
            @branchHint(.unlikely);
            return grid_lanes.place(layout, gpa, template, items, spans);
        }
        // Each item's lines, in the explicit grid's numbering, and how far
        // the definite ones reach before and after it.
        var least: [2]i32 = .{ 0, 0 };
        var most: [2]i32 = .{ @intCast(layout.explicit_count[0]), @intCast(layout.explicit_count[1]) };
        var is_simple = true;
        for (items, layout.view) |*item, *placed| {
            if (!layout.owns(placed)) continue;
            for ([2]Axis{ .horizontal, .vertical }) |axis| {
                const index = @backingInt(axis);
                var resolved = layout.resolve(axis, item.placement(axis));
                if (spans[index]) |span| resolved = resolved.within(span);
                placed.resolved[index] = resolved;
                switch (resolved) {
                    .definite => |lines| {
                        least[index] = @min(least[index], lines.start);
                        most[index] = @max(most[index], lines.end);
                        is_simple = false;
                    },
                    .auto => |count| if (count != 1) {
                        is_simple = false;
                    },
                }
            }
        }
        layout.offset = .{ @intCast(-least[0]), @intCast(-least[1]) };

        try layout.sortOrder(gpa, items);
        const counts = if (is_simple)
            layout.placeInOrder(template.flow, most)
        else
            try layout.autoPlace(gpa, template, most);
        try layout.buildTracks(gpa, template, counts);

        for ([2]Axis{ .horizontal, .vertical }) |axis| {
            const index = @backingInt(axis);
            const span = spans[index] orelse continue;
            const first = layout.offset[index];
            for (layout.view) |*placed| {
                if (!layout.owns(placed)) continue;
                const run = placed.run[index];
                const start = std.math.clamp(run.start, first, first + span - 1);
                const end = std.math.clamp(run.end, start + 1, first + span);
                placed.run[index] = .{ .start = start - first, .end = end - first };
            }
            layout.offset[index] = 0;
            const list = &layout.tracks[index];
            try list.resize(gpa, span);
            @memset(list.items, .{ .size = .auto });
        }
    }

    /// Places the items of a subgrid, whose own record is `placed`, in its
    /// grid: along the axes it takes from `parent`, as many tracks as it
    /// spans there, with the names of those lines and of the areas it
    /// overlaps (§subgrid-line-name-inheritance, §subgrid-area-inheritance).
    fn placeSubgrid(layout: *Layout, gpa: Allocator, subgrid: *const Subgrid, items: []const Item, parent: *const Layout, placed: *const Placed) Allocator.Error!void {
        const template = &subgrid.template;
        grid_lanes.enter(&layout.stack, template);
        var spans: [2]?u32 = .{ null, null };
        var repeats: [2]u32 = .{ 0, 0 };
        for ([2]Axis{ .horizontal, .vertical }) |axis| {
            const index = @backingInt(axis);
            if (subgrid.axis(axis)) {
                spans[index] = placed.run[index].count();
            } else {
                repeats[index] = autoRepeatCount(template.tracks(axis), Space.max_content, template.gap(axis));
            }
        }
        try layout.prepareGrid(gpa, template, repeats, spans);
        const inherited_from = layout.names.items.len;

        // The parent's explicit grid numbers the subgrid's first line so.
        var first: [2]i32 = undefined;
        for (0..2) |index| first[index] = @as(i32, @intCast(placed.run[index].start)) - @as(i32, @intCast(parent.offset[index]));
        for ([2]Axis{ .horizontal, .vertical }) |axis| {
            const index = @backingInt(axis);
            const span = spans[index] orelse continue;
            // One that finds its own lanes takes no names, which would tell
            // where it went (css-grid-3 §subgrids).
            if (parent.stack.axis == axis.other() and placed.resolved[index] == .auto) continue;
            for (parent.names.items) |entry| {
                if (entry.axis != axis) continue;
                const far = if (entry.suffix == .none) null else parent.farEdge(entry);
                if (far) |end| {
                    // An area the parent inherited: its edges, if it reaches
                    // into the span.
                    if (entry.suffix == .end) continue;
                    const start = entry.line - first[index];
                    const stop = end - first[index];
                    if (stop <= 0 or start >= span) continue;
                    try layout.names.append(gpa, .{ .axis = axis, .line = @intCast(start), .name = entry.name, .suffix = .start });
                    try layout.names.append(gpa, .{ .axis = axis, .line = @intCast(stop), .name = entry.name, .suffix = .end });
                    continue;
                }
                const line = entry.line - first[index];
                if (line < 0 or line > span) continue;
                var inherited = entry;
                inherited.line = @intCast(line);
                try layout.names.append(gpa, inherited);
            }
            const across = @backingInt(axis.other());
            for (parent.areas.items) |area| {
                const along = area.run[index];
                const other = area.run[across];
                const other_first = first[across];
                const other_end = other_first + @as(i32, @intCast(placed.run[across].count()));
                const start = @as(i32, @intCast(along.start)) - first[index];
                const stop = @as(i32, @intCast(along.end)) - first[index];
                if (other.end <= other_first or other.start >= other_end) {
                    // It overlaps no such area, whose edges still name the
                    // parent's lines (§implicit-named-lines).
                    if (start >= 0 and start <= span) try layout.names.append(gpa, .{ .axis = axis, .line = start, .name = area.name, .suffix = .start });
                    if (stop >= 0 and stop <= span) try layout.names.append(gpa, .{ .axis = axis, .line = stop, .name = area.name, .suffix = .end });
                    continue;
                }
                if (stop <= 0 or start >= span) continue;
                try layout.names.append(gpa, .{ .axis = axis, .line = start, .name = area.name, .suffix = .start });
                try layout.names.append(gpa, .{ .axis = axis, .line = stop, .name = area.name, .suffix = .end });
            }
        }
        for ([2]Axis{ .horizontal, .vertical }, spans) |axis, span| {
            if (layout.isTurned(axis) != parent.isTurned(axis)) if (span) |count| layout.turnNames(axis, inherited_from, @intCast(count));
        }
        try layout.placeItems(gpa, template, items, spans);
    }

    /// Resolves the gaps of every subgrid of the grid of `template`, from the
    /// outermost in.
    fn gapSubgrids(layout: *Layout, template: *const Template, items: []const Item) void {
        layout.has_share_gap = false;
        for (items, layout.view) |*item, *placed| {
            const subgrid = item.subgrid orelse continue;
            const parent: *const Layout = if (placed.owner == Placed.none) layout else &layout.subgrids.items[layout.view[placed.owner].child];
            const child = &layout.subgrids.items[placed.child];
            for ([2]Axis{ .horizontal, .vertical }) |axis| {
                const index = @backingInt(axis);
                const gap = subgrid.template.gap(axis);
                // A gap of normal is its parent's along an axis it takes
                // (§subgrid-gaps).
                child.gap[index] = if (subgrid.axis(axis) and gap == .auto) parent.gap[index] else resolveGap(gap, null);
                const around = if (placed.owner == Placed.none) template else &items[placed.owner].subgrid.?.template;
                if (subgrid.axis(axis) and (gap.isShare() or around.gap(axis).isShare())) layout.has_share_gap = true;
            }
        }
    }

    /// Finds, for every item, the layout that sizes its tracks along each
    /// axis, its tracks in that layout's numbering, and the margin its
    /// subgrids add at its edges, from the outermost item in.
    fn lift(layout: *Layout, items: []const Item) void {
        layout.liftRange(items, 0, items.len);
        if (layout.has_subgrids) layout.findBareEdges();
    }

    /// `lift` for the items from `first` up to `last`, once those before them
    /// are lifted.
    pub fn liftRange(layout: *Layout, items: []const Item, first: usize, last: usize) void {
        for (items[first..last], layout.view[first..last]) |*item, *placed| {
            for ([2]Axis{ .horizontal, .vertical }) |axis| {
                const index = @backingInt(axis);
                placed.is_empty[index] = if (item.subgrid) |subgrid| subgrid.axis(axis) else false;
                placed.has_edge[index] = .{ false, false };
                if (placed.owner == Placed.none) {
                    placed.sizer[index] = 0;
                    placed.outer[index] = placed.run[index];
                    placed.extra[index] = .{ 0, 0 };
                    continue;
                }
                const owner = &layout.view[placed.owner];
                const subgrid = items[placed.owner].subgrid.?;
                if (!subgrid.axis(axis)) {
                    placed.sizer[index] = owner.depth + 1;
                    placed.outer[index] = placed.run[index];
                    placed.extra[index] = .{ 0, 0 };
                    continue;
                }
                const run = placed.run[index];
                const span = owner.run[index].count();
                placed.sizer[index] = owner.sizer[index];
                // Where the run lies from the owner's left or top edge, which
                // its margin, border and padding are given for.
                var before = run.start;
                var after = span - run.end;
                if (item.is_in_reversed[index]) std.mem.swap(u32, &before, &after);
                placed.outer[index] = .{ .start = run.start + owner.outer[index].start, .end = run.end + owner.outer[index].start };
                if (layout.has_turned_subgrids and item.is_in_reversed[index] != layout.isSizerTurned(axis, items, placed.owner)) {
                    @branchHint(.unlikely);
                    placed.outer[index] = .{ .start = owner.outer[index].end - run.end, .end = owner.outer[index].end - run.start };
                }
                // An item at an edge takes the subgrid's margin, border and
                // padding there as margin, and one away from it half of what
                // the gap differs from that between the tracks.
                const half = (layout.subgrids.items[owner.child].gap[index] - layout.sizerGap(items, placed.owner, axis)) / 2;
                // Where that half and the item's own margins come to less than
                // nothing, the item may take less than the edge does alone.
                const own = (item.margin.start(axis).resolve(null) orelse 0) + (item.margin.end(axis).resolve(null) orelse 0);
                const holds_edge = own + (if (before == 0 and after == 0) 0 else half) >= 0;
                if (before == 0 and holds_edge) owner.has_edge[index][0] = true;
                if (after == 0 and holds_edge) owner.has_edge[index][1] = true;
                const margin = items[placed.owner].margin;
                placed.extra[index] = .{
                    if (before == 0) owner.extra[index][0] + (margin.start(axis).resolve(null) orelse 0) + subgrid.insets.start(axis) else half,
                    if (after == 0) owner.extra[index][1] + (margin.end(axis).resolve(null) orelse 0) + subgrid.insets.end(axis) else half,
                };
            }
        }
    }

    /// The gap along `axis` of the layout that sizes the tracks of the
    /// subgrid at `subgrid`, which takes them from its parent.
    pub fn sizerGap(layout: *const Layout, items: []const Item, subgrid: u32, axis: Axis) f32 {
        const index = @backingInt(axis);
        var at = layout.view[subgrid].owner;
        while (at != Placed.none) : (at = layout.view[at].owner) {
            if (!items[at].subgrid.?.axis(axis)) return layout.subgrids.items[layout.view[at].child].gap[index];
        }
        return layout.gap[index];
    }

    /// Notes whether any subgrid has an edge that no item of its own is at,
    /// once `lift` has met every item.
    fn findBareEdges(layout: *Layout) void {
        var has_bare_edges = false;
        for (layout.view) |*placed| {
            for (placed.is_empty, placed.has_edge) |is_subgridded, has_edge| {
                if (is_subgridded and !(has_edge[0] and has_edge[1])) has_bare_edges = true;
            }
        }
        layout.has_bare_edges = has_bare_edges;
        for (layout.subgrids.items) |*child| child.has_bare_edges = has_bare_edges;
    }

    /// Gives the track at each edge of a subgrid where no item of its own is
    /// the margin, border and padding that an item there would take
    /// (§subgrid-size-contribution).
    noinline fn holdBareEdges(layout: *Layout, axis: Axis, items: []const Item) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        for (items, layout.view) |*item, *placed| {
            if (!placed.is_empty[index] or placed.sizer[index] != layout.depth) continue;
            const insets = item.subgrid.?.insets;
            var edges: [2]f32 = .{
                placed.extra[index][0] + (item.margin.start(axis).resolve(null) orelse 0) + insets.start(axis),
                placed.extra[index][1] + (item.margin.end(axis).resolve(null) orelse 0) + insets.end(axis),
            };
            for (&edges, placed.has_edge[index]) |*edge, has_item| {
                if (has_item) edge.* = 0;
            }
            if (layout.isTurned(axis)) std.mem.swap(f32, &edges[0], &edges[1]);
            const run = placed.outer[index];
            if (run.count() == 1) edges = .{ edges[0] + edges[1], 0 };
            for ([2]u32{ run.start, run.end - 1 }, edges) |at, edge| {
                const track = &tracks[at];
                if (track.min.isIntrinsic()) track.base = @max(track.base, edge);
                if (track.max.isIntrinsic()) track.limit = raise(track.limit, edge);
            }
        }
    }

    /// Whether the tracks of `axis` of the layout that sizes those of the
    /// subgrid at `subgrid` run from its end.
    fn isSizerTurned(layout: *const Layout, axis: Axis, items: []const Item, subgrid: u32) bool {
        var at = subgrid;
        while (items[at].subgrid.?.axis(axis)) at = switch (layout.view[at].owner) {
            Placed.none => return layout.isTurned(axis),
            else => |owner| owner,
        };
        return items[at].is_reversed[@backingInt(axis)];
    }

    /// Fills `order` with the items in order-modified document order: by
    /// `order`, then by index.
    pub fn sortOrder(layout: *Layout, gpa: Allocator, items: []const Item) Allocator.Error!void {
        layout.order.clearRetainingCapacity();
        var is_sorted = true;
        var last: i32 = std.math.minInt(i32);
        for (items, layout.view, 0..) |*item, *placed, index| {
            if (!layout.owns(placed)) continue;
            try layout.order.append(gpa, @intCast(index));
            if (item.order < last) is_sorted = false;
            last = item.order;
        }
        if (is_sorted) return;
        const ByOrder = struct {
            fn lessThan(list: []const Item, a: u32, b: u32) bool {
                const left = list[a].order;
                const right = list[b].order;
                return if (left != right) left < right else a < b;
            }
        };
        std.mem.sortUnstable(u32, layout.order.items, items, ByOrder.lessThan);
    }

    /// Places items that all leave both positions open and span one track,
    /// one after another along the flow, which is what the auto-placement
    /// algorithm does with them, dense or not. Returns the track counts of
    /// the implicit grid.
    fn placeInOrder(layout: *Layout, flow: Flow, most: [2]i32) [2]u32 {
        // A grid of no items has its explicit tracks alone (§grid-model).
        if (layout.order.items.len == 0) return .{ @intCast(most[0]), @intCast(most[1]) };
        const major: Axis = if (flow == .row) .vertical else .horizontal;
        const minor = major.other();
        // Step 3: the explicit tracks across the flow, and at least one.
        const across: u32 = @intCast(@max(most[@backingInt(minor)], 1));
        for (layout.order.items, 0..) |item, position| {
            const placed = &layout.view[item];
            const along: u32 = @intCast(position / across);
            const at: u32 = @intCast(position % across);
            placed.run[@backingInt(major)] = .{ .start = along, .end = along + 1 };
            placed.run[@backingInt(minor)] = .{ .start = at, .end = at + 1 };
        }
        const filled: u32 = @intCast((layout.order.items.len + across - 1) / across);
        var counts: [2]u32 = undefined;
        counts[@backingInt(major)] = @max(@as(u32, @intCast(most[@backingInt(major)])), filled);
        counts[@backingInt(minor)] = across;
        return counts;
    }

    /// The grid item placement algorithm, in the coordinates of the implicit
    /// grid, where `offset` tracks come before the explicit grid. Returns
    /// the track counts of the implicit grid.
    fn autoPlace(layout: *Layout, gpa: Allocator, template: *const Template, most: [2]i32) Allocator.Error![2]u32 {
        const major: Axis = if (template.flow == .row) .vertical else .horizontal;
        const minor = major.other();
        const j = @backingInt(major);
        const n = @backingInt(minor);
        const offset = layout.offset;

        var counts: [2]u32 = .{
            offset[0] + @as(u32, @intCast(most[0])),
            offset[1] + @as(u32, @intCast(most[1])),
        };
        // Tracks past these are dropped, which leaves room for every line a
        // placement reaches and for more items than span many tracks.
        const room: u32 = line_limit + items_room * @as(u32, @intCast(layout.order.items.len));
        const limits: [2]u32 = .{ offset[0] + room, offset[1] + room };
        layout.occupied.clearRetainingCapacity();
        layout.stride = 0;
        try layout.growMinor(gpa, counts[n], counts[j]);

        // Step 1: the items with a definite position along both axes.
        for (layout.view) |*placed| {
            if (!layout.owns(placed)) continue;
            for ([2]usize{ 0, 1 }) |index| {
                if (placed.resolved[index] == .definite) {
                    const lines = placed.resolved[index].definite;
                    placed.run[index] = .{
                        .start = @intCast(lines.start + @as(i32, @intCast(offset[index]))),
                        .end = @intCast(lines.end + @as(i32, @intCast(offset[index]))),
                    };
                }
            }
            if (placed.resolved[0].isDefinite() and placed.resolved[1].isDefinite()) {
                try layout.occupy(gpa, placed.run[j], placed.run[n]);
            }
        }

        // Step 2: the items locked to a track of the flow's axis, each past
        // the last one placed in its track when packing is sparse.
        try layout.cursors.resize(gpa, counts[j]);
        @memset(layout.cursors.items, 0);
        for (layout.order.items) |item| {
            const placed = &layout.view[item];
            if (!placed.resolved[j].isDefinite() or placed.resolved[n].isDefinite()) continue;
            const along = placed.run[j];
            const count = placed.resolved[n].count();
            var at: u32 = if (template.is_dense) 0 else layout.cursors.items[along.start];
            while (!layout.isFree(along, .{ .start = at, .end = at + count })) at = layout.nextFree(along.start, at + 1);
            const across: Run = .clamped(at, count, limits[n]);
            placed.run[n] = across;
            try layout.growMinor(gpa, across.end, counts[j]);
            try layout.occupy(gpa, along, across);
            layout.cursors.items[along.start] = across.end;
            counts[n] = @max(counts[n], across.end);
        }

        // Step 3: the tracks across the flow hold the widest item still to
        // place.
        for (layout.view) |*placed| {
            if (layout.owns(placed) and !placed.resolved[n].isDefinite()) counts[n] = @max(counts[n], placed.resolved[n].count());
        }
        try layout.growMinor(gpa, counts[n], counts[j]);

        // Step 4: the rest, from a cursor that only moves forward unless
        // packing is dense.
        var cursor_major: u32 = 0;
        var cursor_minor: u32 = 0;
        // Dense packing starts each item at the first track along the flow,
        // and the tracks before the first that has a free cell hold none.
        var open: u32 = 0;
        for (layout.order.items) |item| {
            const placed = &layout.view[item];
            if (placed.resolved[j].isDefinite()) continue;
            const span_major = placed.resolved[j].count();
            if (template.is_dense) {
                while (layout.isFull(open, counts[n])) open += 1;
            }
            if (placed.resolved[n].isDefinite()) {
                const across = placed.run[n];
                if (template.is_dense) {
                    cursor_major = open;
                } else if (across.start < cursor_minor) {
                    cursor_major += 1;
                }
                cursor_minor = across.start;
                while (!layout.isFree(.{ .start = cursor_major, .end = cursor_major + span_major }, across)) cursor_major += 1;
            } else {
                const span_minor = placed.resolved[n].count();
                if (template.is_dense) {
                    cursor_major = open;
                    cursor_minor = 0;
                }
                while (true) {
                    if (cursor_minor + span_minor > counts[n]) {
                        cursor_major += 1;
                        cursor_minor = 0;
                        continue;
                    }
                    const across: Run = .{ .start = cursor_minor, .end = cursor_minor + span_minor };
                    if (layout.isFree(.{ .start = cursor_major, .end = cursor_major + span_major }, across)) break;
                    cursor_minor = layout.nextFree(cursor_major, cursor_minor + 1);
                }
                placed.run[n] = .{ .start = cursor_minor, .end = cursor_minor + span_minor };
            }
            const along: Run = .clamped(cursor_major, span_major, limits[j]);
            placed.run[j] = along;
            try layout.occupy(gpa, along, placed.run[n]);
            counts[j] = @max(counts[j], along.end);
        }
        return counts;
    }

    /// Whether items cover every cell of track `major` along the flow, out
    /// of the first `minor` tracks across it.
    fn isFull(layout: *const Layout, major: u32, minor: u32) bool {
        const stride = layout.stride;
        if ((major + 1) * stride > layout.occupied.items.len) return false;
        const row = layout.occupied.items[major * stride ..][0..stride];
        const whole = minor / 64;
        for (row[0..whole]) |word| {
            if (word != ~@as(u64, 0)) return false;
        }
        const rest: u6 = @intCast(minor % 64);
        if (rest == 0) return true;
        const mask = (@as(u64, 1) << rest) - 1;
        return (row[whole] & mask) == mask;
    }

    /// Whether no item covers a cell of the tracks `major` along the flow
    /// and `minor` across it.
    fn isFree(layout: *const Layout, major: Run, minor: Run) bool {
        const stride = layout.stride;
        const rows = layout.occupied.items.len / @max(stride, 1);
        var along = major.start;
        while (along < @min(major.end, rows)) : (along += 1) {
            const row = layout.occupied.items[along * stride ..][0..stride];
            var at = minor.start;
            while (at < minor.end) {
                const word = at / 64;
                if (word >= stride) break;
                const bit: u6 = @intCast(at % 64);
                const last = @min(minor.end - word * 64, 64);
                const width: u7 = @intCast(last - bit);
                const mask: u64 = if (width == 64) ~@as(u64, 0) else ((@as(u64, 1) << @intCast(width)) - 1) << bit;
                if ((row[word] & mask) != 0) return false;
                at = (word + 1) * 64;
            }
        }
        return true;
    }

    /// The first track across the flow from `minor` on whose cell in track
    /// `major` along the flow no item covers.
    fn nextFree(layout: *const Layout, major: u32, minor: u32) u32 {
        const stride = layout.stride;
        if ((major + 1) * stride > layout.occupied.items.len) return minor;
        const row = layout.occupied.items[major * stride ..][0..stride];
        var word = minor / 64;
        if (word >= stride) return minor;
        var free = ~row[word] & (~@as(u64, 0) << @intCast(minor % 64));
        while (free == 0) {
            word += 1;
            if (word == stride) return stride * 64;
            free = ~row[word];
        }
        return word * 64 + @ctz(free);
    }

    /// Marks the cells of the tracks `major` along the flow and `minor`
    /// across it as covered.
    fn occupy(layout: *Layout, gpa: Allocator, major: Run, minor: Run) Allocator.Error!void {
        const stride = layout.stride;
        const needed = major.end * stride;
        if (layout.occupied.items.len < needed) {
            const old = layout.occupied.items.len;
            try layout.occupied.resize(gpa, needed);
            @memset(layout.occupied.items[old..], 0);
        }
        var along = major.start;
        while (along < major.end) : (along += 1) {
            const row = layout.occupied.items[along * stride ..][0..stride];
            var at = minor.start;
            while (at < minor.end) {
                if (minor.end - at >= 64 and at % 64 == 0) {
                    row[at / 64] = ~@as(u64, 0);
                    at += 64;
                } else {
                    row[at / 64] |= @as(u64, 1) << @intCast(at % 64);
                    at += 1;
                }
            }
        }
    }

    /// Makes each row of `occupied` hold at least `minor` bits, and makes
    /// room for `major` rows.
    fn growMinor(layout: *Layout, gpa: Allocator, minor: u32, major: u32) Allocator.Error!void {
        const stride: u32 = @max((minor + 63) / 64, 1);
        if (stride <= layout.stride) return;
        const old_stride = layout.stride;
        const rows: u32 = if (old_stride == 0) 0 else @intCast(layout.occupied.items.len / old_stride);
        const total = @max(rows, major) * stride;
        try layout.occupied.resize(gpa, total);
        // Rows move to their new place from the last, which never overwrites
        // a row still to move.
        var row = rows;
        while (row > 0) {
            row -= 1;
            const source = layout.occupied.items[row * old_stride ..][0..old_stride];
            const target = layout.occupied.items[row * stride ..][0..stride];
            std.mem.copyBackwards(u64, target[0..old_stride], source);
            @memset(target[old_stride..], 0);
        }
        @memset(layout.occupied.items[rows * stride ..], 0);
        layout.stride = stride;
    }

    /// Builds the tracks of the implicit grid, `counts` of them, from the
    /// templates and the sizes of implicit tracks (§auto-tracks), and
    /// collapses the empty `auto-fit` tracks.
    pub fn buildTracks(layout: *Layout, gpa: Allocator, template: *const Template, counts: [2]u32) Allocator.Error!void {
        for ([2]Axis{ .horizontal, .vertical }) |axis| {
            const index = @backingInt(axis);
            const list = &layout.tracks[index];
            try list.resize(gpa, counts[index]);
            const explicit = layout.explicit[index].items;
            const automatic = template.autoTracks(axis);
            const offset: i64 = layout.offset[index];
            for (list.items, 0..) |*track, position| {
                const k = @as(i64, @intCast(position)) - offset;
                if (k >= 0 and k < explicit.len) {
                    track.* = explicit[@intCast(k)];
                } else {
                    // After the explicitly sized tracks the pattern runs
                    // forwards from its first size, and before the explicit
                    // grid backwards from its last.
                    const len: i64 = @intCast(automatic.len);
                    const pick = if (k >= 0) @mod(k - @as(i64, @intCast(explicit.len)), len) else len - 1 - @mod(-k - 1, len);
                    track.* = .{ .size = automatic[@intCast(pick)] };
                }
            }
            for (list.items) |*track| track.is_collapsed = track.is_auto_fit;
            for (layout.view) |*placed| {
                if (!layout.owns(placed)) continue;
                for (list.items[placed.run[index].start..placed.run[index].end]) |*track| track.is_collapsed = false;
            }
        }
    }

    /// The edges a placement gives along one axis: a line of the explicit
    /// grid, or a span from the other edge.
    const Edges = struct {
        start: ?i32 = null,
        end: ?i32 = null,
        start_span: ?Line.Span = null,
        end_span: ?Line.Span = null,
    };

    /// Reads the edges of `placement` along `axis` (§line-placement), with
    /// the fixes of §grid-placement-errors.
    fn edgesOf(layout: *const Layout, axis: Axis, placement: Placement) Edges {
        var edges: Edges = .{};
        switch (placement.start) {
            .auto => {},
            .nth => |nth| edges.start = layout.nthLine(axis, nth),
            .ident => |name| edges.start = layout.identLine(axis, name, "-start"),
            .span => |span| edges.start_span = span,
        }
        switch (placement.end) {
            .auto => {},
            .nth => |nth| edges.end = layout.nthLine(axis, nth),
            .ident => |name| edges.end = layout.identLine(axis, name, "-end"),
            .span => |span| edges.end_span = span,
        }
        if (edges.start != null and edges.end != null) {
            if (edges.start.? > edges.end.?) std.mem.swap(?i32, &edges.start, &edges.end);
            if (edges.start.? == edges.end.?) edges.end = null;
        }
        if (edges.start_span != null and edges.end_span != null) edges.end_span = null;
        return edges;
    }

    /// Resolves an item's placement along `axis` to lines of the explicit
    /// grid, or to a span still to place.
    pub fn resolve(layout: *const Layout, axis: Axis, placement: Placement) Resolved {
        const edges = layout.edgesOf(axis, placement);
        if (edges.start) |first| {
            const last = edges.end orelse if (edges.end_span) |span| layout.spanEnd(axis, first, span) else first + 1;
            return clampLines(first, last);
        }
        if (edges.end) |last| {
            const first = if (edges.start_span) |span| layout.spanStart(axis, last, span) else last - 1;
            return clampLines(first, last);
        }
        const span = edges.start_span orelse edges.end_span orelse return .{ .auto = 1 };
        // A span of a name with no line to count from is a span of 1.
        if (span.name != null) return .{ .auto = 1 };
        return .{ .auto = @min(@max(span.count, 1), line_limit) };
    }

    /// Where the area that `placement` gives a box out of flow starts and
    /// ends along `axis`, from the start of its container's content box,
    /// once `arrange` placed the tracks there. An edge that is `auto`, or a
    /// line the grid does not have, is null (§abspos-items). The container
    /// is item `subgrid`, or null for the one that this layout lays out.
    pub fn edgesOut(root: *const Layout, items: []const Item, subgrid: ?usize, axis: Axis, placement: Placement) [2]?f32 {
        const index = @backingInt(axis);
        const layout = if (subgrid) |item| &root.subgrids.items[root.placed.items[item].child] else root;
        var edges = layout.edgesOf(axis, placement);
        if (edges.start) |first| {
            if (edges.end_span) |span| {
                edges.end = layout.spanEnd(axis, first, span);
            } else if (edges.end == null and placement.end != .auto) {
                // Two lines that are one leave the first with a span of 1.
                edges.end = first + 1;
            }
        } else if (edges.end) |last| {
            if (edges.start_span) |span| edges.start = layout.spanStart(axis, last, span);
        }

        // A subgrid's lines are those of the layout that sizes them, with
        // half of what its gutters differ at each side of a line, and at its
        // edges its content box.
        var sizer = layout;
        var first: u32 = 0;
        var count: u32 = @intCast(layout.tracks[index].items.len);
        var base: f32 = 0;
        var gap: f32 = 0;
        var length: ?f32 = null;
        if (subgrid) |item| {
            const placed = &root.placed.items[item];
            const declared = items[item].subgrid.?;
            if (declared.axis(axis)) {
                var owner = placed.owner;
                sizer = root;
                while (owner != Placed.none) : (owner = root.placed.items[owner].owner) {
                    const above = &root.placed.items[owner];
                    if (items[owner].subgrid.?.axis(axis)) continue;
                    sizer = &root.subgrids.items[above.child];
                    base = above.offset[index] + items[owner].subgrid.?.insets.start(axis);
                    break;
                }
                first = placed.outer[index].start;
                count = placed.outer[index].count();
                gap = (layout.gap[index] - sizer.gap[index]) / 2;
                const insets = declared.insets.start(axis) + declared.insets.end(axis);
                length = @max(placed.size[index] - insets, 0);
                base -= placed.offset[index] + declared.insets.start(axis);
            }
        }
        const tracks = sizer.tracks[index].items[first..][0..count];
        const is_turned = sizer.isTurned(axis);

        var result: [2]?f32 = .{ null, null };
        for ([2]?i32{ edges.start, edges.end }, 0..) |explicit, end| {
            const line = (explicit orelse continue) + @as(i32, @intCast(layout.offset[index]));
            if (line < 0 or line > count) continue;
            // The side of the area the line is, and its place among the
            // tracks, both from the left or from the top.
            const side = if (layout.isTurned(axis)) 1 - end else end;
            const at: usize = if (layout.isTurned(axis)) count - @as(u32, @intCast(line)) else @intCast(line);
            if (length) |whole| if (at == 0 or at == count) {
                result[side] = if (at == 0) 0 else whole;
                continue;
            };
            if (count == 0) {
                // The one line of a grid with no tracks is at its start.
                result[side] = base + if (is_turned) sizer.size[index] else 0;
                continue;
            }
            var pick = if (side == 0)
                (if (is_turned) count - 1 - @min(at, count - 1) else @min(at, count - 1))
            else
                (if (is_turned) count - @max(at, 1) else @max(at, 1) - 1);
            // The gutter before a track that collapsed is the one after it, so an
            // area that ends there ends with the last track that shows.
            if ((side == 1) != is_turned) {
                while (pick > 0 and tracks[pick].is_collapsed) pick -= 1;
            }
            const track = &tracks[pick];
            result[side] = base + if (side == 0)
                (if (at < count) track.offset + gap else track.offset + track.base)
            else
                (if (at > 0) track.offset + track.base - gap else track.offset);
        }
        return result;
    }

    /// Numbers the names of `axis` from `from`, which a subgrid inherited from a
    /// grid whose tracks run the other way, from its own first track of `span`.
    fn turnNames(layout: *Layout, axis: Axis, from: usize, span: i32) void {
        for (layout.names.items[from..]) |*entry| {
            if (entry.axis != axis) continue;
            entry.line = span - entry.line;
            entry.suffix = switch (entry.suffix) {
                .none => .none,
                .start => .end,
                .end => .start,
            };
        }
    }

    /// The line `nth` names, or null for the invalid number 0.
    fn nthLine(layout: *const Layout, axis: Axis, nth: Line.Nth) ?i32 {
        if (nth.index == 0) return null;
        const explicit: i32 = @intCast(layout.explicit_count[@backingInt(axis)]);
        const name = nth.name orelse {
            return if (nth.index > 0) nth.index - 1 else explicit + 1 + nth.index;
        };
        var found: i32 = 0;
        const wanted: i32 = @intCast(@abs(nth.index));
        if (nth.index > 0) {
            var line: i32 = 0;
            while (line <= explicit) : (line += 1) {
                if (layout.hasName(axis, line, name)) {
                    found += 1;
                    if (found == wanted) return line;
                }
            }
            // Every line after the explicit grid has the name.
            return explicit + (wanted - found);
        }
        var line = explicit;
        while (line >= 0) : (line -= 1) {
            if (layout.hasName(axis, line, name)) {
                found += 1;
                if (found == wanted) return line;
            }
        }
        return -(wanted - found);
    }

    /// The line a `<custom-ident>` names for an edge: the first line named
    /// with it and `suffix`, else the first line named with it.
    fn identLine(layout: *const Layout, axis: Axis, name: []const u8, suffix: []const u8) i32 {
        const explicit: i32 = @intCast(layout.explicit_count[@backingInt(axis)]);
        var line: i32 = 0;
        while (line <= explicit) : (line += 1) {
            if (layout.hasSuffixedName(axis, line, name, suffix)) return line;
        }
        return layout.nthLine(axis, .{ .index = 1, .name = name }).?;
    }

    /// The line `span` lines of its name past `start`, where every line
    /// after the explicit grid has every name.
    fn spanEnd(layout: *const Layout, axis: Axis, start: i32, span: Line.Span) i32 {
        const count: i32 = @intCast(@min(@max(span.count, 1), line_limit));
        const name = span.name orelse return start + count;
        const explicit: i32 = @intCast(layout.explicit_count[@backingInt(axis)]);
        var found: i32 = 0;
        var line = start + 1;
        while (line <= explicit) : (line += 1) {
            if (layout.hasName(axis, line, name)) {
                found += 1;
                if (found == count) return line;
            }
        }
        return @max(start, explicit) + (count - found);
    }

    /// The line `span` lines of its name before `end`, where every line
    /// before the explicit grid has every name.
    fn spanStart(layout: *const Layout, axis: Axis, end: i32, span: Line.Span) i32 {
        const count: i32 = @intCast(@min(@max(span.count, 1), line_limit));
        const name = span.name orelse return end - count;
        var found: i32 = 0;
        var line = end - 1;
        const explicit: i32 = @intCast(layout.explicit_count[@backingInt(axis)]);
        if (line > explicit) line = explicit;
        while (line >= 0) : (line -= 1) {
            if (layout.hasName(axis, line, name)) {
                found += 1;
                if (found == count) return line;
            }
        }
        return @min(end, 0) - (count - found);
    }

    /// Whether line `line` of the explicit grid has the name `name`, given
    /// by a template or implied by an area (§implicit-named-lines).
    fn hasName(layout: *const Layout, axis: Axis, line: i32, name: []const u8) bool {
        if (line < 0) return false;
        for (layout.names.items) |entry| {
            if (entry.axis == axis and layout.lineOf(entry) == line and entry.isNamed(name)) return true;
        }
        // An area of a subgrid that reaches past its lines names the last.
        const last = layout.explicit_count[@backingInt(axis)];
        for (layout.areas.items) |area| {
            const run = area.run[@backingInt(axis)];
            if (@min(run.start, last) == line and isSuffixed(name, area.name, "-start")) return true;
            if (@min(run.end, last) == line and isSuffixed(name, area.name, "-end")) return true;
        }
        return false;
    }

    /// The other edge of the inherited area whose edge `near` names, or null
    /// where the grid inherited only the line.
    fn farEdge(layout: *const Layout, near: Name) ?i32 {
        for (layout.names.items) |entry| {
            if (entry.suffix != .none and entry.suffix != near.suffix and entry.axis == near.axis and std.mem.eql(u8, entry.name, near.name)) return entry.line;
        }
        return null;
    }

    /// The line `entry` names: its own, or for a name inherited from an
    /// area, the nearest line of this grid to the area's edge
    /// (§subgrid-area-inheritance).
    fn lineOf(layout: *const Layout, entry: Name) i32 {
        if (entry.suffix == .none) return entry.line;
        return std.math.clamp(entry.line, 0, @as(i32, @intCast(layout.explicit_count[@backingInt(entry.axis)])));
    }

    /// Whether line `line` has the name `base` followed by `suffix`.
    fn hasSuffixedName(layout: *const Layout, axis: Axis, line: i32, base: []const u8, suffix: []const u8) bool {
        for (layout.names.items) |entry| {
            if (entry.axis == axis and layout.lineOf(entry) == line and entry.isSuffixedName(base, suffix)) return true;
        }
        for (layout.areas.items) |area| {
            if (!std.mem.eql(u8, area.name, base)) continue;
            const run = area.run[@backingInt(axis)];
            const edge = if (std.mem.eql(u8, suffix, "-start")) run.start else run.end;
            if (@min(edge, layout.explicit_count[@backingInt(axis)]) == line) return true;
        }
        return false;
    }

    /// Expands a track list into `explicit` and `names`, with `repeats`
    /// repetitions of an automatic repeat. A list with no track names the
    /// lines of a subgrid, and a grid that is none has the initial value,
    /// `none`, in its place (§subgrid-listing). A list of more tracks than
    /// `line_limit` keeps the first of them (§overlarge-grids).
    fn expand(layout: *Layout, gpa: Allocator, axis: Axis, parts: []const TrackPart, repeats: u32) Allocator.Error!void {
        const list = &layout.explicit[@backingInt(axis)];
        const names_before = layout.names.items.len;
        defer if (list.items.len == 0) layout.names.shrinkRetainingCapacity(names_before);
        list.clearRetainingCapacity();
        for (parts) |part| switch (part) {
            .names => |names| try layout.addNames(gpa, axis, names),
            .track => |size| {
                if (list.items.len == line_limit) return;
                try list.append(gpa, .{ .size = size });
            },
            .repeat => |repeat| {
                const times = switch (repeat.count) {
                    .times => |count| @min(@max(count, 1), line_limit),
                    .auto_fill, .auto_fit => repeats,
                };
                for (0..times) |_| {
                    for (repeat.parts) |inner| switch (inner) {
                        .names => |names| try layout.addNames(gpa, axis, names),
                        .track => |size| {
                            if (list.items.len == line_limit) return;
                            try list.append(gpa, .{ .size = size, .is_auto_fit = repeat.count == .auto_fit });
                        },
                        .repeat => {},
                    };
                }
            },
        };
    }

    fn addNames(layout: *Layout, gpa: Allocator, axis: Axis, names: []const []const u8) Allocator.Error!void {
        const line: i32 = @intCast(layout.explicit[@backingInt(axis)].items.len);
        for (names) |name| try layout.names.append(gpa, .{ .axis = axis, .line = line, .name = name });
    }

    /// Reads `grid-template-areas` into `areas` and `area_count`, or leaves
    /// none when the strings are not valid (§grid-template-areas-property).
    fn parseAreas(layout: *Layout, gpa: Allocator, strings: []const []const u8) Allocator.Error!void {
        layout.areas.clearRetainingCapacity();
        layout.area_count = .{ 0, 0 };
        if (strings.len == 0) return;
        var columns: ?u32 = null;
        for (strings, 0..) |string, row| {
            var tokens: Tokens = .{ .string = string };
            var column: u32 = 0;
            while (tokens.next()) |token| : (column += 1) {
                switch (token) {
                    .trash => return layout.dropAreas(),
                    .null_cell => {},
                    .named => |name| try layout.addCell(gpa, name, @intCast(row), column),
                }
            }
            if (column == 0 or (columns != null and columns.? != column)) return layout.dropAreas();
            columns = column;
        }
        for (layout.areas.items) |area| {
            if (area.run[0].count() * area.run[1].count() != area.cells) return layout.dropAreas();
        }
        layout.area_count = .{ columns.?, @intCast(strings.len) };
    }

    /// Makes the rows of the areas columns, and their columns rows.
    noinline fn turnAreas(layout: *Layout) void {
        for (layout.areas.items) |*area| std.mem.swap(Run, &area.run[0], &area.run[1]);
        std.mem.swap(u32, &layout.area_count[0], &layout.area_count[1]);
    }

    fn dropAreas(layout: *Layout) void {
        layout.areas.clearRetainingCapacity();
        layout.area_count = .{ 0, 0 };
    }

    fn addCell(layout: *Layout, gpa: Allocator, name: []const u8, row: u32, column: u32) Allocator.Error!void {
        for (layout.areas.items) |*area| {
            if (!std.mem.eql(u8, area.name, name)) continue;
            area.run[0] = .{ .start = @min(area.run[0].start, column), .end = @max(area.run[0].end, column + 1) };
            area.run[1] = .{ .start = @min(area.run[1].start, row), .end = @max(area.run[1].end, row + 1) };
            area.cells += 1;
            return;
        }
        try layout.areas.append(gpa, .{
            .name = name,
            .run = .{ .{ .start = column, .end = column + 1 }, .{ .start = row, .end = row + 1 } },
            .cells = 1,
        });
    }

    // §layout-algorithm: sizing.

    /// Asks `context` for the content sizes of every item along `axis`. The
    /// widths come before the columns are sized, and the heights after the
    /// columns are arranged, at the widths the items then have. A width is
    /// asked with the height the rows will give the item when they all have
    /// a fixed upper bound, as §algo-grid-sizing step 1 assumes.
    pub fn measure(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, context: anytype) !void {
        if (layout.has_subgrids) try layout.measureSubgrids(gpa, axis, items, 0, items.len, context);
        try layout.measureOwn(gpa, layout, axis, template, items, context);
        if (axis == .vertical) {
            if (layout.stack.is_moved) try grid_lanes.realign(layout, gpa, template, items, context);
            return;
        }
        if (!layout.has_subgrids) return;
        for (layout.subgrids.items) |child| layout.has_height_dependent = layout.has_height_dependent or child.has_height_dependent;
    }

    /// `measure` for the subgrids among the items from `first` up to `last`: one
    /// that sizes its own tracks along `axis` is as large as its grid there with
    /// its insets, and the innermost go first.
    pub fn measureSubgrids(layout: *Layout, gpa: Allocator, axis: Axis, items: []const Item, first: usize, last: usize, context: anytype) !void {
        var position = last;
        while (position > first) {
            position -= 1;
            const subgrid = items[position].subgrid orelse continue;
            if (subgrid.axis(axis)) continue;
            const placed = &layout.view[position];
            const child = &layout.subgrids.items[placed.child];
            const own = items[position + 1 ..][0..subgridCount(items, position)];
            try child.measureOwn(gpa, layout, axis, &subgrid.template, own, context);
            placed.content[@backingInt(axis)] = try layout.subgridContent(gpa, child, axis, subgrid, own);
        }
    }

    /// The least and the largest size along `axis` of `subgrid`, whose tracks
    /// there its layout `child` sizes from its `items`, with its insets.
    fn subgridContent(layout: *Layout, gpa: Allocator, child: *Layout, axis: Axis, subgrid: *const Subgrid, items: []const Item) Allocator.Error![2]f32 {
        const insets = subgrid.insets.start(axis) + subgrid.insets.end(axis);
        const largest = try layout.sizeSubgrid(gpa, child, axis, &subgrid.template, items, .max_content) + insets;
        const least = if (axis == .horizontal) try layout.sizeSubgrid(gpa, child, axis, &subgrid.template, items, .min_content) + insets else largest;
        return .{ least, largest };
    }

    /// Asks `context` for the content sizes of the items whose tracks along
    /// `axis` this layout sizes, other than subgrids, and down the rows for
    /// the baselines of those that align by one. `items` are this layout's
    /// own, which `template` lays out. `whole` is the layout of the grid that
    /// this one is in, itself for a grid of its own.
    fn measureOwn(layout: *Layout, gpa: Allocator, whole: *Layout, axis: Axis, template: *const Template, items: []const Item, context: anytype) !void {
        if (axis == .vertical and layout.stack.axis == .vertical) {
            @branchHint(.unlikely);
            return grid_lanes.stackDown(whole, layout, gpa, template, items, context);
        }
        if (axis == .horizontal) layout.has_height_dependent = false;
        layout.sharers[@backingInt(axis)].clearRetainingCapacity();
        for (layout.view, layout.base..) |*placed, number| {
            if (!layout.isSizing(placed, axis)) continue;
            if (placed.child != Placed.none) {
                // Its layout has measured what it holds, and it shares a
                // baseline as any item does.
                const item = &items[number - layout.base];
                if (axis == .vertical or item.may_share_columns) try layout.noteSharer(gpa, axis, layout.ownerTemplate(template, items, placed), item, placed, number, context);
                continue;
            }
            switch (axis) {
                .horizontal => {
                    const item = &items[number - layout.base];
                    var height = layout.fixedArea(placed) orelse whole.fixedArea(placed);
                    if (item.has_ratio) {
                        const is_dependent = item.isHeightDependent(layout.ownerTemplate(template, items, placed));
                        if (is_dependent) layout.has_height_dependent = true;
                        height = if (height == null or !is_dependent) null else item.heightIn(height.?);
                    }
                    placed.content[0] = .{
                        try context.width(number, .min_content, height),
                        try context.width(number, .max_content, height),
                    };
                    if (item.may_share_columns) try layout.noteSharer(gpa, .horizontal, layout.ownerTemplate(template, items, placed), item, placed, number, context);
                },
                .vertical => {
                    const height = (if (items[number - layout.base].has_ratio) try layout.stretchedHeight(whole, template, items, number, context) else null) orelse
                        try context.height(number, placed.size[0]);
                    placed.content[1] = .{ height, height };
                    if (comptime std.meta.hasMethod(@TypeOf(context), "leastHeight")) if (context.leastHeight(number)) |least| {
                        placed.content[1][0] = @min(least, height);
                    };
                    const item = &items[number - layout.base];
                    const owner = layout.ownerTemplate(template, items, placed);
                    if (item.alignment(.vertical, owner).isBaseline()) try layout.noteSharer(gpa, .vertical, owner, item, placed, number, context);
                },
            }
        }
    }

    /// The height that its aspect ratio gives item `number` where its own is a
    /// share of rows not known yet: it counts as `auto`, with which `normal`
    /// stretches the item across (§algo-content, css-sizing-3 §5.2.1). Null
    /// for any other item, and for a context that makes no height of a width.
    noinline fn stretchedHeight(layout: *const Layout, whole: *const Layout, template: *const Template, items: []const Item, number: usize, context: anytype) !?f32 {
        if (comptime !std.meta.hasMethod(@TypeOf(context), "ratioHeight")) return null;
        const index = number - layout.base;
        var item = items[index];
        var placed = layout.view[index];
        if (!item.height.isShare() or item.is_replaced or (layout.fixedArea(&placed) orelse whole.fixedArea(&placed)) != null) return null;
        item.height = .auto;
        const width = placed.size[0];
        // The grid around a subgrid may size the columns, and the area is of those.
        layout.alignItem(.horizontal, layout.ownerTemplate(template, items, &placed), &item, &placed, 0, placed.area[0]);
        return if (placed.size[0] == width) null else try context.ratioHeight(number, placed.size[0]);
    }

    /// Notes that item `number`, in the grid of `template`, aligns by a
    /// baseline along `axis`, where it does: the one that `context` tells, or
    /// its bottom edge for a context that tells none. An `auto` margin along
    /// the axis aligns the item in its place. Out of line, as few items do.
    noinline fn noteSharer(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, item: *const Item, placed: *Placed, number: usize, context: anytype) Allocator.Error!void {
        if (item.margin.start(axis) == .auto or item.margin.end(axis) == .auto) return;
        const is_first = switch (item.alignment(axis, template)) {
            .baseline => true,
            .last_baseline => false,
            else => return,
        };
        const index = @backingInt(axis);
        placed.sharer[index] = @intCast(layout.sharers[index].items.len);
        const content = placed.content[index];
        const is_sized_late = content[0] != content[1] or item.size(axis).isShare() or item.minimum(axis).isShare() or item.maximum(axis).isShare();
        try layout.sharers[index].append(gpa, .{
            .number = @intCast(number - layout.base),
            .shift = if (comptime std.meta.hasMethod(@TypeOf(context), "baselineShift"))
                (if (is_sized_late) context.baselineShift(number, axis, is_first) else null)
            else
                null,
            .baseline = if (comptime std.meta.hasMethod(@TypeOf(context), "baseline"))
                context.baseline(number, axis, is_first)
            else
                .{ .is_high = !is_first, .reach = if (is_first) placed.content[index][0] else 0 },
        });
    }

    /// What `placed` shares along `axis` as this layout last measured it, or
    /// null where it aligns by no baseline.
    pub fn sharerOf(layout: *const Layout, axis: Axis, placed: *const Placed) ?*Sharer {
        const index = @backingInt(axis);
        const at = placed.sharer[index];
        const sharers = layout.sharers[index].items;
        return if (at < sharers.len and &layout.view[sharers[at].number] == placed) &sharers[at] else null;
    }

    /// The template of the grid `placed` is an item of: this layout's, or a
    /// subgrid's whose items take their tracks from it.
    pub fn ownerTemplate(layout: *const Layout, template: *const Template, items: []const Item, placed: *const Placed) *const Template {
        if (placed.owner == layout.self) return template;
        return &items[placed.owner - layout.base].subgrid.?.template;
    }

    /// Whether this layout sizes the tracks `placed` is in along `axis`,
    /// and `placed` contributes to them.
    pub fn isSizing(layout: *const Layout, placed: *const Placed, axis: Axis) bool {
        const index = @backingInt(axis);
        return placed.sizer[index] == layout.depth and !placed.is_empty[index];
    }

    /// The height of the area of `placed` where this layout sizes its rows
    /// and each of them has a fixed upper bound, or null.
    fn fixedArea(layout: *const Layout, placed: *const Placed) ?f32 {
        if (placed.sizer[1] != layout.depth) return null;
        return (layout.fixedRows(placed.outer[1]) orelse return null) - placed.extra[1][0] - placed.extra[1][1];
    }

    /// The height of the rows `run` with their gutters when every one has a
    /// fixed upper bound, or null.
    fn fixedRows(layout: *const Layout, run: Run) ?f32 {
        var total: f32 = layout.gap[1] * @as(f32, @floatFromInt(layout.gutters(.vertical, run)));
        for (layout.tracks[1].items[run.start..run.end]) |track| {
            switch (maxFunction(track.size, null)) {
                .fixed => |length| total += length,
                else => return null,
            }
        }
        return total;
    }

    /// §algo-grid-sizing steps 3 and 4: asks for every item's min-content
    /// width again at the height its rows gave it, and returns whether one
    /// changed, after taking the new widths.
    fn remeasureWidths(layout: *Layout, context: anytype) !bool {
        var is_changed = false;
        for (layout.view, 0..) |*placed, index| {
            if (!layout.isSizing(placed, .horizontal) or placed.child != Placed.none) continue;
            const least = try context.width(index, .min_content, placed.size[1]);
            if (@abs(least - placed.content[0][0]) > 1e-3) is_changed = true;
        }
        if (!is_changed) return false;
        for (layout.view, 0..) |*placed, index| {
            if (!layout.isSizing(placed, .horizontal) or placed.child != Placed.none) continue;
            placed.content[0] = .{
                try context.width(index, .min_content, placed.size[1]),
                try context.width(index, .max_content, placed.size[1]),
            };
        }
        return true;
    }

    /// §algo-grid-sizing step 3 for a caller that sizes the columns before it
    /// knows any height: once the rows are arranged, asks each item that
    /// `isHeightDependent` for its widths at the height its rows gave it, and
    /// returns whether one changed. The caller then sizes the columns and the
    /// rows again, as `layOut` does.
    pub fn remeasureDependent(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, context: anytype) !bool {
        if (!layout.has_height_dependent) return false;
        var is_changed = false;
        // As `measure`, the innermost subgrid first.
        var position = if (layout.has_subgrids) items.len else 0;
        while (position > 0) {
            position -= 1;
            const subgrid = items[position].subgrid orelse continue;
            if (subgrid.columns) continue;
            const placed = &layout.view[position];
            const child = &layout.subgrids.items[placed.child];
            const own = items[position + 1 ..][0..subgridCount(items, position)];
            is_changed = try child.remeasureOwn(&subgrid.template, own, context) or is_changed;
            if (is_changed) placed.content[0] = try layout.subgridContent(gpa, child, .horizontal, subgrid, own);
        }
        return try layout.remeasureOwn(template, items, context) or is_changed;
    }

    /// `remeasureDependent` for the items whose columns this layout sizes.
    fn remeasureOwn(layout: *Layout, template: *const Template, items: []const Item, context: anytype) !bool {
        var is_changed = false;
        for (layout.view, items, layout.base..) |*placed, *item, index| {
            if (!item.isHeightDependent(layout.ownerTemplate(template, items, placed)) or !layout.isSizing(placed, .horizontal) or placed.child != Placed.none) continue;
            const least = try context.width(index, .min_content, placed.size[1]);
            if (@abs(least - placed.content[0][0]) <= 1e-3) continue;
            placed.content[0] = .{ least, try context.width(index, .max_content, placed.size[1]) };
            is_changed = true;
        }
        return is_changed;
    }

    /// Sizes the tracks of `axis` in `space` with the track sizing
    /// algorithm, from the content sizes `measure` left, and returns the
    /// size of the grid along it: the tracks and their gutters.
    pub fn sizeTracks(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, space: Space) Allocator.Error!f32 {
        if (layout.stack.is_sizing) {
            @branchHint(.unlikely);
            return grid_lanes.sizeTracks(layout, layout, gpa, axis, template, items, space);
        }
        layout.initTracks(axis, template, space);
        try layout.prepareContributions(gpa, axis, template, items);
        if (layout.sharers[@backingInt(axis)].items.len != 0) {
            @branchHint(.unlikely);
            layout.is_open[@backingInt(axis)] = space.is_open or space.size() == null;
            try layout.shimBaselines(gpa, axis, template, items, false);
        }
        if (layout.has_bare_edges) layout.holdBareEdges(axis, items);
        layout.resolveIntrinsic(axis, space);
        layout.maximize(axis, space);
        layout.expandFlexible(axis, space);
        layout.stretchAuto(axis, template.content(axis), space);
        if (layout.has_late_sharer) {
            @branchHint(.unlikely);
            try layout.shimBaselines(gpa, axis, template, items, true);
        }
        return layout.sum(axis);
    }

    /// `sizeTracks` for `child`, the layout of a subgrid in this one.
    fn sizeSubgrid(layout: *Layout, gpa: Allocator, child: *Layout, axis: Axis, template: *const Template, items: []const Item, space: Space) Allocator.Error!f32 {
        if (child.stack.is_sizing) {
            @branchHint(.unlikely);
            return grid_lanes.sizeTracks(layout, child, gpa, axis, template, items, space);
        }
        return child.sizeTracks(gpa, axis, template, items, space);
    }

    /// §algo-init, and the gap between the tracks.
    pub inline fn initTracks(layout: *Layout, axis: Axis, template: *const Template, space: Space) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        const basis = space.size();
        // §gutters, and css-align-3: a percent gap is of nothing while the
        // content box is not known.
        layout.gap[index] = resolveGap(template.gap(axis), basis);

        for (tracks) |*track| {
            if (track.is_collapsed) {
                track.min = .{ .fixed = 0 };
                track.max = .{ .fixed = 0 };
            } else {
                track.min = minFunction(track.size, basis);
                track.max = maxFunction(track.size, basis);
            }
            track.base = if (track.min == .fixed) track.min.fixed else 0;
            track.limit = if (track.max == .fixed) track.max.fixed else inf;
            if (track.limit < track.base) track.limit = track.base;
            track.is_growable = false;
            track.is_touched = false;
        }
    }

    /// The size of the tracks of `axis` and their gutters.
    pub fn sum(layout: *const Layout, axis: Axis) f32 {
        const index = @backingInt(axis);
        var total: f32 = 0;
        for (layout.tracks[index].items) |track| total += track.base;
        return total + layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, null)));
    }

    /// The gutters between the tracks of `run`, or of the whole axis: one
    /// between two tracks that do not collapse (§gutters).
    fn gutters(layout: *const Layout, axis: Axis, run: ?Run) u32 {
        const tracks = layout.tracks[@backingInt(axis)].items;
        const span = run orelse Run{ .start = 0, .end = @intCast(tracks.len) };
        var open: u32 = 0;
        for (tracks[span.start..span.end]) |track| {
            if (!track.is_collapsed) open += 1;
        }
        return if (open > 0) open - 1 else 0;
    }

    /// The least and the most that `item` takes along `axis` while its area
    /// is still being found, where a limit of `fit-content` is of `room`: its
    /// min-content size under a min-content constraint and its max-content
    /// size under the other (css-sizing-3 §5.1).
    fn contentLimits(axis: Axis, item: *const Item, content: [2]f32, room: f32) [2]f32 {
        const minimum = item.minimum(axis);
        const maximum = item.maximum(axis);
        return .{
            @max(minimum.resolve(0) orelse minimum.ofContent(content, null, room) orelse 0, item.padding[@backingInt(axis)]),
            maximum.resolve(null) orelse maximum.ofContent(content, null, room) orelse inf,
        };
    }

    /// What item `index` contributes to the tracks of `axis`. A percent of
    /// the item's area is of a size still being found, so as a size it is
    /// `auto`, as a minimum 0 and as a maximum none, and a margin's percent
    /// is of the area's width once the columns are arranged.
    pub fn contributions(axis: Axis, item: *const Item, placed: *const Placed, automatic: f32) Contribution {
        const index = @backingInt(axis);
        if (item.size(axis) == .calculated or item.minimum(axis) == .calculated) {
            @branchHint(.unlikely);
            return calculatedContributions(axis, item, placed, automatic);
        }
        const margins = marginSum(axis, item, placed, true) + placed.extra[index][0] + placed.extra[index][1];
        const content = placed.content[index];
        // A size of content contributes as such under either constraint,
        // and `fit-content` as `auto` does.
        // A limit of its own makes `fit-content` a size too.
        const preferred = item.size(axis).resolve(null) orelse switch (item.size(axis)) {
            .min_content => content[0],
            .max_content => content[1],
            .fit_content => |limit| if (std.math.isFinite(limit.px) and limit.percent == 0) @min(content[1], @max(content[0], limit.px)) else null,
            else => null,
        };
        const least, const most = contentLimits(axis, item, content, content[0]);
        const least_wide, const most_wide = contentLimits(axis, item, content, content[1]);
        const min_content = margins + if (axis == .horizontal and item.is_replaced)
            // A share of an area not known yet is of zero for a picture
            // (css-sizing-3 §5.2.2).
            clampSize(item.size(axis).resolve(0) orelse preferred orelse content[0], least, item.maximum(axis).resolve(0) orelse most)
        else
            clampSize(preferred orelse content[0], least, most);
        const max_content = clampSize(preferred orelse content[1], least_wide, most_wide) + margins;
        // `fit-content` is neither `auto` nor a share of the area, so its
        // minimum contribution is its min-content one
        // (§min-size-contribution).
        const is_fitted = switch (item.size(axis)) {
            .fit_content => |limit| limit.percent == 0,
            else => false,
        };
        const minimum = if (preferred != null or is_fitted)
            min_content
        else switch (item.minimum(axis)) {
            .fixed, .percent, .mixed, .min_content, .max_content, .fit_content, .calculated => least + margins,
            .auto => automatic + margins,
        };
        return .{ .minimum = minimum, .min_content = min_content, .max_content = max_content };
    }

    /// `contributions` of an item whose size or minimum is a `calc-size()`:
    /// those of one whose content is what the calculation of its size makes of
    /// it, and whose minimum is a length. Out of line, as few items have one.
    noinline fn calculatedContributions(axis: Axis, item: *const Item, placed: *const Placed, automatic: f32) Contribution {
        const index = @backingInt(axis);
        const content = placed.content[index];
        var plain = item.*;
        var taken = placed.*;
        var least = automatic;
        const size, const minimum, const maximum = plain.lengths(axis);
        if (size.* == .calculated) {
            const calculated = size.calculated;
            for (&taken.content[index]) |*extent| extent.* = calculated.resolve(null, extent.*);
            size.* = calculated.keyword();
            least = @min(least, taken.content[index][0]);
        }
        minimum.* = switch (minimum.*) {
            .auto => .auto,
            .calculated => |calculated| .{ .fixed = calculated.resolve(null, calculated.keyword().ofContent(content, null, content[0]) orelse if (calculated.over == .auto) automatic else calculated.extra) },
            else => .{ .fixed = minimum.resolve(0) orelse minimum.ofContent(content, null, content[0]).? },
        };
        if (maximum.ofContent(content, null, content[1])) |most| maximum.* = .{ .fixed = most };
        return contributions(axis, &plain, &taken, least);
    }

    /// Finds what every item contributes to the tracks of `axis`, once the
    /// tracks know their sizing functions.
    fn prepareContributions(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item) Allocator.Error!void {
        const index = @backingInt(axis);
        layout.group.clearRetainingCapacity();
        layout.flexible.clearRetainingCapacity();
        for (items, layout.view, 0..) |*item, *placed, number| {
            if (!layout.isSizing(placed, axis)) continue;
            const run = placed.outer[index];
            const is_flexible = layout.spansFlexible(axis, run);
            placed.is_flexible[index] = is_flexible;
            if (is_flexible) {
                try layout.flexible.append(gpa, @intCast(number));
            } else if (run.count() > 1) {
                try layout.group.append(gpa, @intCast(number));
            }
            placed.is_plain[index] = isPlain(item, axis, layout.ownerTemplate(template, items, placed));
            const automatic = @max(layout.automaticMinimum(axis, item, placed, null), item.padding[index]);
            placed.automatic[index] = automatic;
            const extra = placed.extra[index][0] + placed.extra[index][1];
            placed.contribution[index] = if (placed.is_plain[index]) .{
                .minimum = automatic + extra,
                .min_content = placed.content[index][0] + extra,
                .max_content = placed.content[index][1] + extra,
            } else contributions(axis, item, placed, automatic);
        }
    }

    /// §algo-baseline-shims: gives each item that aligns by a baseline along
    /// `axis` the space that lines that baseline up with the rest of its
    /// baseline-sharing group, and counts it in what the item contributes to the
    /// tracks. An item in several tracks shares the baseline of the one at the
    /// end that its group stands at (css-align-3 §9.2). Its baseline is where
    /// its size in its area puts it, once its tracks have theirs, as all do when
    /// they are `are_sized`.
    pub fn shimBaselines(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, are_sized: bool) Allocator.Error!void {
        const index = @backingInt(axis);
        layout.has_late_sharer = false;
        const tracks = layout.tracks[index].items;
        const reaches = &layout.baseline_reaches;
        try reaches.resize(gpa, tracks.len);
        @memset(reaches.items, .{ -inf, -inf });
        for (layout.sharers[index].items) |*sharer| {
            const item = &items[sharer.number];
            const placed = &layout.view[sharer.number];
            sharer.shim = null;
            if (Sharer.isCyclic(axis, item, placed.outer[index], tracks, layout.is_open[index])) continue;
            if (sharer.shift) |shift| {
                const size = layout.sizeInTracks(axis, layout.ownerTemplate(template, items, placed), item, placed, are_sized);
                sharer.grown = ((size orelse shift.size) - shift.size) * shift.slope;
                layout.has_late_sharer = layout.has_late_sharer or size == null;
            }
            const reach = &reaches.items[layout.sharedTrack(axis, sharer)][@intFromBool(sharer.baseline.is_high)];
            reach.* = @max(reach.*, sharer.reach(axis, item, placed));
            sharer.shim = 0;
        }
        for (layout.sharers[index].items) |*sharer| {
            if (sharer.shim == null) continue;
            const item = &items[sharer.number];
            const placed = &layout.view[sharer.number];
            const shim = reaches.items[layout.sharedTrack(axis, sharer)][@intFromBool(sharer.baseline.is_high)] - sharer.reach(axis, item, placed);
            sharer.shim = shim;
            const contribution = &placed.contribution[index];
            if (item.minimum(axis) == .auto) {
                // The space is a margin of the item's, which leaves less of
                // fixed tracks to its automatic minimum.
                placed.automatic[index] = @max(layout.automaticMinimum(axis, item, placed, null), item.padding[index]);
                contribution.* = contributions(axis, item, placed, placed.automatic[index]);
            }
            contribution.minimum += shim;
            contribution.min_content += shim;
            contribution.max_content += shim;
        }
    }

    /// The size along `axis` that `item` takes in its tracks where they
    /// `are_sized` or each is of one fixed size, or null.
    noinline fn sizeInTracks(layout: *const Layout, axis: Axis, template: *const Template, item: *const Item, placed: *const Placed, are_sized: bool) ?f32 {
        const index = @backingInt(axis);
        const run = placed.outer[index];
        var area = layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, run))) - placed.extra[index][0] - placed.extra[index][1];
        for (layout.tracks[index].items[run.start..run.end]) |*track| {
            if (!are_sized and !(track.min == .fixed and track.base == track.limit)) return null;
            area += track.base;
        }
        area = @max(area, 0);
        var taken = placed.*;
        if (axis == .horizontal) taken.area[0] = area;
        layout.alignItem(axis, template, item, &taken, 0, area);
        return taken.size[index];
    }

    /// The track along `axis` whose baseline `sharer` shares.
    fn sharedTrack(layout: *const Layout, axis: Axis, sharer: *const Sharer) u32 {
        return layout.sharedTrackIn(axis, sharer, layout.view[sharer.number].outer[@backingInt(axis)]);
    }

    /// The track whose baseline `sharer` shares in the tracks `run` of `axis`.
    pub fn sharedTrackIn(layout: *const Layout, axis: Axis, sharer: *const Sharer, run: Run) u32 {
        return if (sharer.baseline.is_high != layout.isTurned(axis)) run.end - 1 else run.start;
    }

    /// The space that `placed` leaves along `axis` for the baseline it shares.
    pub fn shimOf(layout: *const Layout, axis: Axis, placed: *const Placed) f32 {
        const sharer = layout.sharerOf(axis, placed) orelse return 0;
        return sharer.shim orelse 0;
    }

    /// How far `placed` goes along `axis` from the start of the `free` room it
    /// has, by the baseline it shares, whose group stands at one end of the
    /// tracks (css-align-3 §9.3), or null where it shares none.
    fn baselineOffset(layout: *const Layout, axis: Axis, placed: *const Placed, free: f32) ?f32 {
        const sharer = layout.sharerOf(axis, placed) orelse return null;
        const shim = sharer.shim orelse return null;
        return if (sharer.baseline.is_high) free - shim else shim;
    }

    /// Which baseline `item` of the grid of `template` gives the row it is
    /// aligned in: 0 for its first, 1 for its last, or null when it gives none.
    /// An auto margin moves the item and leaves that baseline, as in a flex line.
    fn sharedSide(item: *const Item, template: *const Template) ?u1 {
        return switch (item.alignment(.vertical, template)) {
            .baseline => 0,
            .last_baseline => 1,
            else => null,
        };
    }

    /// Sizes and places the rows of the grid container that is item `subgrid`,
    /// or that this layout lays out for null, in a content box `height` high,
    /// for `baselineItem` to be asked before the grid has its place. Returns
    /// how far down the offsets of its items start. A subgrid that takes its
    /// rows from the grid around it keeps where that one put them.
    pub fn settleRows(layout: *Layout, gpa: Allocator, template: *const Template, items: []const Item, subgrid: ?usize, space: Space, height: f32) Allocator.Error!f32 {
        const index = subgrid orelse {
            _ = try layout.sizeTracks(gpa, .vertical, template, items, space);
            try layout.arrange(gpa, .vertical, template, items, height);
            return 0;
        };
        const declared = items[index].subgrid.?;
        const placed = &layout.placed.items[index];
        if (declared.rows) return placed.offset[1] + declared.insets.top;
        const child = &layout.subgrids.items[placed.child];
        const own = items[index + 1 ..][0..subgridCount(items, index)];
        _ = try layout.sizeSubgrid(gpa, child, .vertical, &declared.template, own, .definite(height));
        child.arrangeOwn(.vertical, &declared.template, own, height, 0);
        return 0;
    }

    /// An item that gives its grid a baseline, and whether it is the item's
    /// first baseline, or its last.
    pub const BaselineItem = struct { index: usize, takes_first: bool };

    /// The item that gives the grid container that is item `subgrid`, or that
    /// this layout lays out for null, its first baseline, or its last where
    /// `is_first` is false (css-grid-2 §10.7): of the first or the last row
    /// that holds one of its items, an item that shares that baseline down the
    /// row, or the other one, or else the first or the last item of the row.
    /// Null for a grid with no item.
    pub fn baselineItem(layout: *const Layout, template: *const Template, items: []const Item, subgrid: ?usize, is_first: bool) ?BaselineItem {
        const owner: u32 = if (subgrid) |index| @intCast(index) else Placed.none;
        const own = if (subgrid) |index| &layout.subgrids.items[layout.placed.items[index].child] else layout;
        var edge: ?usize = null;
        if (own.stack.axis != null) {
            @branchHint(.unlikely);
            edge = own.base + (grid_lanes.edgeItem(own, is_first) orelse return null);
            if (own.stack.axis == .vertical) return .{ .index = edge.?, .takes_first = is_first };
        } else for (layout.placed.items, 0..) |*placed, index| {
            if (placed.owner != owner) continue;
            if (edge) |other| if (!layout.placed.items[other].isPassedBy(placed, is_first)) continue;
            edge = index;
        }
        const found = edge orelse return null;
        const row = layout.placed.items[found].edgeRow(is_first);
        const wanted: u1 = @intFromBool(!is_first);
        var shared: ?BaselineItem = null;
        for (items, layout.placed.items, 0..) |*item, *placed, index| {
            if (placed.is_empty[1] or !layout.isInRowsOf(placed, owner)) continue;
            const side = sharedSide(item, layout.ownerTemplate(template, items, placed)) orelse continue;
            if (placed.edgeRow(side == 0) != row) continue;
            if (shared != null and side != wanted) continue;
            shared = .{ .index = index, .takes_first = side == 0 };
            if (side == wanted) break;
        }
        return shared orelse .{ .index = found, .takes_first = is_first };
    }

    /// The place of item `index` among the items of the grid container that is
    /// item `subgrid`, or that this layout lays out for null, or for an item
    /// of a subgrid in it, that of the subgrid.
    pub fn placeOf(layout: *const Layout, index: usize, subgrid: ?usize) u32 {
        const owner: u32 = if (subgrid) |item| @intCast(item) else Placed.none;
        const placed = layout.placed.items;
        var at = index;
        while (placed[at].owner != owner) at = placed[at].owner;
        var count: u32 = 0;
        for (placed[0..at]) |*other| {
            if (other.owner == owner) count += 1;
        }
        return count;
    }

    /// Whether `placed` stands in the rows of the grid container `owner`: as
    /// an item of it, or of a subgrid in it that takes its rows from it.
    fn isInRowsOf(layout: *const Layout, placed: *const Placed, owner: u32) bool {
        var at = placed;
        while (at.owner != owner) {
            if (at.owner == Placed.none) return false;
            at = &layout.placed.items[at.owner];
            if (!at.is_empty[1]) return false;
        }
        return true;
    }

    /// The sum of an item's margins along `axis` that sizing counts: an
    /// `auto` side counts nothing (§auto-margins), and a percent is of the
    /// width of its area once the columns are arranged, else of nothing.
    pub fn marginSum(axis: Axis, item: *const Item, placed: *const Placed, is_sizing: bool) f32 {
        const basis: ?f32 = if (is_sizing and axis == .horizontal) 0 else placed.area[0];
        return (item.margin.start(axis).resolve(basis) orelse 0) + (item.margin.end(axis).resolve(basis) orelse 0);
    }

    /// An item's automatic minimum size along `axis` (§min-size-auto): its
    /// content-based minimum when it does not scroll, it is in a track whose
    /// lower bound is `auto`, and it spans no flexible track when it spans
    /// more than one, else 0. `area` is its area's size once known, against
    /// which a percent size suggests a size.
    pub fn automaticMinimum(layout: *const Layout, axis: Axis, item: *const Item, placed: *const Placed, area: ?f32) f32 {
        if (item.is_scroll_container) return 0;
        const index = @backingInt(axis);
        const run = placed.outer[index];
        if (run.count() == 1) {
            const track = &layout.tracks[index].items[run.start];
            if (track.min != .auto) return 0;
            // Most items declare no size and no maximum, and suggest their
            // content.
            if (track.max != .fixed and item.size(axis) == .auto and item.maximum(axis) == .auto) return @max(placed.content[index][0], 0);
            const fixed: ?f32 = if (track.max == .fixed) track.max.fixed else null;
            return suggestedMinimum(axis, item, placed, area, fixed, layout.shimOf(axis, placed));
        }
        const tracks = layout.tracks[index].items[run.start..run.end];
        var is_auto = false;
        var is_flexible = false;
        var is_fixed = true;
        var fixed: f32 = 0;
        for (tracks) |track| {
            if (track.min == .auto) is_auto = true;
            if (track.max.isFlexible()) is_flexible = true;
            switch (track.max) {
                .fixed => |length| fixed += length,
                else => is_fixed = false,
            }
        }
        if (!is_auto or is_flexible) return 0;
        if (is_fixed) fixed += layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, run)));
        return suggestedMinimum(axis, item, placed, area, if (is_fixed) fixed else null, layout.shimOf(axis, placed));
    }

    /// The content-based minimum of §min-size-auto: the specified size
    /// suggestion, else the content size suggestion, no more than fits in
    /// `fixed`, with `shim`, when the tracks all have a fixed upper bound that
    /// adds up to it, and no more than the item's maximum, a size of content among them,
    /// which is as definite as the content by then.
    fn suggestedMinimum(axis: Axis, item: *const Item, placed: *const Placed, area: ?f32, fixed: ?f32, shim: f32) f32 {
        const index = @backingInt(axis);
        // A share that nothing resolves yet is of zero for a picture, which it
        // may then make as small as its track.
        const basis: ?f32 = area orelse if (item.is_replaced) 0 else null;
        var suggestion = item.size(axis).resolve(basis) orelse placed.content[index][0];
        const margins = marginSum(axis, item, placed, area == null) + placed.extra[index][0] + placed.extra[index][1];
        if (fixed) |room| suggestion = @min(suggestion, @max(room - margins - shim, 0));
        const maximum = item.maximum(axis);
        if (maximum != .auto) {
            const content = placed.content[index];
            const room = if (area) |known| known - margins else content[0];
            suggestion = @min(suggestion, maximum.resolve(basis) orelse maximum.ofContent(content, area, room) orelse inf);
        }
        return @max(suggestion, 0);
    }

    /// `contribution` limited by the fixed upper bounds of the tracks `run`
    /// when they all have one, and floored by `minimum`: the limited
    /// min-content or max-content contribution of §algo-single-span-items.
    fn limited(layout: *const Layout, axis: Axis, run: Run, contribution: f32, minimum: f32) f32 {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items[run.start..run.end];
        var limit: f32 = if (tracks.len > 1) layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, run))) else 0;
        for (tracks) |track| {
            switch (track.max) {
                .fixed => |length| limit += length,
                // A lone track limits by its `fit-content()` argument too.
                .fit_content => |length| if (tracks.len == 1) {
                    limit += length;
                } else return @max(contribution, minimum),
                else => return @max(contribution, minimum),
            }
        }
        return @max(@min(contribution, limit), minimum);
    }

    /// §algo-content: resolves the intrinsic sizing functions of `axis`.
    pub fn resolveIntrinsic(layout: *Layout, axis: Axis, space: Space) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        const constraint = space.constraint();

        // §algo-single-span-items.
        for (layout.view) |*placed| {
            if (!layout.isSizing(placed, axis)) continue;
            const run = placed.outer[index];
            if (run.count() != 1) continue;
            const track = &tracks[run.start];
            if (track.max.isFlexible()) continue;
            if (!track.min.isIntrinsic() and !track.max.isIntrinsic()) continue;
            const c = placed.contribution[index];
            switch (track.min) {
                .min_content => track.base = @max(track.base, c.min_content),
                .max_content => track.base = @max(track.base, c.max_content),
                .auto => track.base = @max(track.base, if (constraint != null)
                    layout.limited(axis, run, c.min_content, c.minimum)
                else
                    c.minimum),
                .fixed, .fr, .fit_content => {},
            }
            switch (track.max) {
                .min_content => track.limit = raise(track.limit, c.min_content),
                .max_content, .auto => track.limit = raise(track.limit, c.max_content),
                .fit_content => |limit| track.limit = raise(track.limit, @min(c.max_content, limit)),
                .fixed, .fr => {},
            }
        }
        for (tracks) |*track| {
            if (track.limit < track.base) track.limit = track.base;
        }

        // §algo-spanning-items: the items that span more than one track and
        // no flexible one, by how many they span.
        std.mem.sortUnstable(u32, layout.group.items, SpanOrder{ .placed = layout.view, .index = index }, SpanOrder.lessThan);
        var first: usize = 0;
        while (first < layout.group.items.len) {
            const count = layout.view[layout.group.items[first]].outer[index].count();
            var last = first;
            while (last < layout.group.items.len and layout.view[layout.group.items[last]].outer[index].count() == count) last += 1;
            layout.accommodate(axis, layout.group.items[first..last], constraint, false);
            first = last;
        }

        // §algo-spanning-flex-items: the items that span a flexible track,
        // all together.
        if (layout.flexible.items.len > 0) layout.accommodate(axis, layout.flexible.items, constraint, true);

        // §algo-finite-growth.
        for (tracks) |*track| {
            if (track.limit == inf) track.limit = track.base;
        }
    }

    /// Items by how many tracks they span along one axis, then as declared.
    const SpanOrder = struct {
        placed: []const Placed,
        index: usize,

        fn lessThan(order: SpanOrder, a: u32, b: u32) bool {
            const left = order.placed[a].outer[order.index].count();
            const right = order.placed[b].outer[order.index].count();
            return if (left != right) left < right else a < b;
        }
    };

    pub fn spansFlexible(layout: *const Layout, axis: Axis, run: Run) bool {
        const tracks = layout.tracks[@backingInt(axis)].items;
        if (run.count() == 1) return tracks[run.start].max.isFlexible();
        for (tracks[run.start..run.end]) |track| {
            if (track.max.isFlexible()) return true;
        }
        return false;
    }

    /// The steps of §algo-spanning-items for one group of items, which
    /// accommodate their contributions in turn.
    const Step = enum {
        intrinsic_minimums,
        content_minimums,
        limited_max_content_minimums,
        max_content_minimums,
        intrinsic_maximums,
        max_content_maximums,

        fn isLimit(step: Step) bool {
            return step == .intrinsic_maximums or step == .max_content_maximums;
        }

        /// Whether `track` is one of the affected tracks of the step.
        fn affects(step: Step, track: *const Track, is_flex: bool) bool {
            if (track.is_collapsed) return false;
            // §algo-spanning-flex-items: only flexible tracks take space.
            if (is_flex and !track.max.isFlexible()) return false;
            return switch (step) {
                .intrinsic_minimums => track.min.isIntrinsic(),
                .content_minimums => track.min == .min_content or track.min == .max_content,
                .limited_max_content_minimums => track.min == .auto or track.min == .max_content,
                .max_content_minimums => track.min == .max_content,
                .intrinsic_maximums => track.max.isIntrinsic(),
                .max_content_maximums => track.max.isMaxContent(),
            };
        }

        /// The size of `track` that the step grows, with an infinite growth
        /// limit read as the base size.
        fn sizeOf(step: Step, track: *const Track) f32 {
            if (!step.isLimit()) return track.base;
            return if (track.limit == inf) track.base else track.limit;
        }

        /// How far the step may grow `track` before it goes beyond limits.
        fn limitOf(step: Step, track: *const Track) f32 {
            const fit: f32 = if (track.max == .fit_content) track.max.fit_content else inf;
            if (!step.isLimit()) return @min(track.limit, fit);
            if (track.limit != inf and !track.is_growable) return track.limit;
            return fit;
        }

        /// Whether `track` takes the space left beyond limits in this step,
        /// before every affected track does.
        fn growsBeyond(step: Step, track: *const Track) bool {
            return switch (step) {
                .intrinsic_minimums, .content_minimums => track.max.isIntrinsic(),
                .limited_max_content_minimums, .max_content_minimums => track.max.isMaxContent(),
                .intrinsic_maximums, .max_content_maximums => track.max.isIntrinsic(),
            };
        }
    };

    /// Runs the steps of §algo-spanning-items over `group`, or of
    /// §algo-spanning-flex-items when `is_flex`.
    fn accommodate(layout: *Layout, axis: Axis, group: []const u32, constraint: ?Intrinsic, is_flex: bool) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        // A step that affects no track of the axis changes nothing.
        var steps: std.EnumSet(Step) = .empty;
        for (tracks) |*track| {
            for (std.enums.values(Step)) |step| {
                if (step.affects(track, is_flex)) steps.insert(step);
            }
        }
        if (constraint != .max_content) steps.remove(.limited_max_content_minimums);
        // A flexible track's upper bound is not intrinsic, so the two steps
        // for maximums find no track to grow among flexible ones.
        assert(!is_flex or (!steps.contains(.intrinsic_maximums) and !steps.contains(.max_content_maximums)));
        for ([_]Step{ .intrinsic_minimums, .content_minimums, .limited_max_content_minimums, .max_content_minimums }) |step| {
            if (steps.contains(step)) layout.distribute(axis, group, step, constraint, is_flex);
        }
        for (tracks) |*track| {
            if (track.limit < track.base) track.limit = track.base;
        }
        for ([_]Step{ .intrinsic_maximums, .max_content_maximums }) |step| {
            if (steps.contains(step)) layout.distribute(axis, group, step, constraint, is_flex);
        }
        for (tracks) |*track| track.is_growable = false;
    }

    /// §extra-space: distributes extra space to the affected tracks of
    /// `step` to accommodate the contributions of the items of `group`.
    fn distribute(layout: *Layout, axis: Axis, group: []const u32, step: Step, constraint: ?Intrinsic, is_flex: bool) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        for (group) |item| {
            const placed = &layout.view[item];
            const run = placed.outer[index];
            const c = placed.contribution[index];
            const contribution = switch (step) {
                .intrinsic_minimums => if (constraint != null) layout.limited(axis, run, c.min_content, c.minimum) else c.minimum,
                .content_minimums, .intrinsic_maximums => c.min_content,
                .limited_max_content_minimums => layout.limited(axis, run, c.max_content, c.minimum),
                .max_content_minimums, .max_content_maximums => c.max_content,
            };
            if (run.count() == 1) {
                // An item in one flexible track gives it all its space, since a
                // flexible track has no growth limit yet.
                assert(is_flex);
                const track = &tracks[run.start];
                if (!step.affects(track, is_flex)) continue;
                if (!track.is_touched) {
                    track.is_touched = true;
                    track.planned = 0;
                }
                track.planned = @max(track.planned, contribution - step.sizeOf(track));
                continue;
            }
            var is_affecting = false;
            var sizes: f32 = layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, run)));
            for (tracks[run.start..run.end]) |*track| {
                sizes += step.sizeOf(track);
                if (step.affects(track, is_flex)) {
                    if (!track.is_touched) {
                        track.is_touched = true;
                        track.planned = 0;
                    }
                    is_affecting = true;
                }
                track.incurred = 0;
            }
            if (!is_affecting) continue;
            const space = @max(contribution - sizes, 0);
            const span = tracks[run.start..run.end];
            if (space > 0) {
                if (is_flex) shareByFlex(span, step, space) else shareUpToLimits(span, step, space);
            }
            for (span) |*track| {
                if (step.affects(track, is_flex)) track.planned = @max(track.planned, track.incurred);
            }
        }
        // Update the affected sizes of the tracks the group spans.
        for (tracks) |*track| {
            if (!track.is_touched) continue;
            track.is_touched = false;
            if (!step.isLimit()) {
                track.base += track.planned;
            } else if (track.limit == inf) {
                track.limit = track.base + track.planned;
                if (step == .intrinsic_maximums) track.is_growable = true;
            } else {
                track.limit += track.planned;
            }
        }
    }

    /// Steps 2.2 to 2.4 of §extra-space for one item: `space` goes to the
    /// affected tracks of `span` up to their limits and then beyond them.
    fn shareUpToLimits(span: []Track, step: Step, space: f32) void {
        for (span) |*track| track.is_frozen = !step.affects(track, false);
        var left = fill(span, step, space, .up_to_limits);
        if (left <= 0) return;
        // Browsers give a track that the step does not affect no space, against
        // css-grid-2 §12.5.1, which has it take what these leave.
        for (span) |*track| track.is_frozen = !(step.affects(track, false) and step.growsBeyond(track));
        left = fill(span, step, left, .beyond);
        if (left <= 0 or step.isLimit()) return;
        // With no track left to grow beyond its limits, every affected track
        // does, in equal shares.
        var count: f32 = 0;
        for (span) |*track| {
            track.is_frozen = !step.affects(track, false);
            if (!track.is_frozen) count += 1;
        }
        if (count == 0) return;
        for (span) |*track| {
            if (!track.is_frozen) track.incurred += left / count;
        }
    }

    const Fill = enum { up_to_limits, beyond };

    /// Gives `space` to the tracks of `span` that are not frozen in equal
    /// shares, freezing each as it reaches its room, and returns what is
    /// left.
    fn fill(span: []Track, step: Step, space: f32, mode: Fill) f32 {
        var left = space;
        while (left > 1e-6) {
            var count: f32 = 0;
            for (span) |*track| {
                if (!track.is_frozen) count += 1;
            }
            if (count == 0) break;
            const share = left / count;
            var is_any_frozen = false;
            for (span) |*track| {
                if (track.is_frozen) continue;
                const room = switch (mode) {
                    .up_to_limits => step.limitOf(track) - (step.sizeOf(track) + track.incurred),
                    // Beyond limits, a `fit-content()` track grows only to its
                    // argument, past which it counts as fixed.
                    .beyond => if (track.max == .fit_content) track.max.fit_content - (step.sizeOf(track) + track.incurred) else inf,
                };
                if (room <= share) {
                    const taken = @max(room, 0);
                    track.incurred += taken;
                    left -= taken;
                    track.is_frozen = true;
                    is_any_frozen = true;
                }
            }
            if (is_any_frozen) continue;
            for (span) |*track| {
                if (track.is_frozen) continue;
                track.incurred += share;
            }
            left = 0;
        }
        return @max(left, 0);
    }

    /// §algo-spanning-flex-items for one item: `space` goes to the affected
    /// flexible tracks of `span` by their flex factors when those add up to
    /// 1 or more, and else that much of it by flex factor and the rest in
    /// equal shares.
    fn shareByFlex(span: []Track, step: Step, space: f32) void {
        var factors: f32 = 0;
        var count: f32 = 0;
        for (span) |*track| {
            if (!step.affects(track, true)) continue;
            factors += track.max.fr;
            count += 1;
        }
        if (count == 0) return;
        const by_factor = if (factors >= 1) space else space * factors;
        const equal = space - by_factor;
        for (span) |*track| {
            if (!step.affects(track, true)) continue;
            const ratio = if (factors > 0) track.max.fr / factors else 0;
            track.incurred += by_factor * ratio + equal / count;
        }
    }

    /// The base sizes and gutters of the tracks of `axis`.
    fn baseSum(layout: *const Layout, axis: Axis) f32 {
        return layout.sum(axis);
    }

    /// §algo-grow-tracks: gives the free space to every track in equal
    /// shares, up to its growth limit.
    pub fn maximize(layout: *Layout, axis: Axis, space: Space) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        const used = layout.baseSum(axis);
        const free: f32 = switch (space.available) {
            .definite => if (space.is_cut) inf else space.size().? - used,
            // Under a max-content constraint the free space is infinite, up
            // to what the container's maximum allows.
            .max_content => space.max - used,
            .min_content => 0,
        };
        if (!(free > 0)) return;
        for (tracks) |*track| track.is_frozen = track.base >= track.limit;
        var left = free;
        while (left > 1e-6) {
            var count: f32 = 0;
            for (tracks) |*track| {
                if (!track.is_frozen) count += 1;
            }
            if (count == 0) break;
            const share = left / count;
            var is_any_frozen = false;
            for (tracks) |*track| {
                if (track.is_frozen) continue;
                const room = track.limit - track.base;
                if (room <= share) {
                    track.base = track.limit;
                    left -= room;
                    track.is_frozen = true;
                    is_any_frozen = true;
                }
            }
            if (is_any_frozen) continue;
            for (tracks) |*track| {
                if (!track.is_frozen) track.base += share;
            }
            left = 0;
        }
    }

    /// §algo-flex-tracks: sizes the flexible tracks with the largest `fr`
    /// that keeps the grid in its space.
    pub fn expandFlexible(layout: *Layout, axis: Axis, space: Space) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        var is_any = false;
        for (tracks) |track| {
            if (track.max.isFlexible()) is_any = true;
        }
        if (!is_any) return;
        const all: Run = .{ .start = 0, .end = @intCast(tracks.len) };
        var fraction: f32 = switch (space.available) {
            .min_content => 0,
            .definite => if (space.size().? - layout.baseSum(axis) <= 0) 0 else layout.frSize(axis, all, space.size().?),
            .max_content => fraction: {
                var largest: f32 = 0;
                for (tracks) |track| {
                    if (!track.max.isFlexible()) continue;
                    const factor = track.max.fr;
                    largest = @max(largest, if (factor > 1) track.base / factor else track.base);
                }
                for (layout.view) |*placed| {
                    if (!layout.isSizing(placed, axis) or !placed.is_flexible[index]) continue;
                    const run = placed.outer[index];
                    largest = @max(largest, layout.frSize(axis, run, placed.contribution[index].max_content));
                }
                break :fraction largest;
            },
        };
        if (space.available == .max_content) {
            // Within the container's minimum and maximum.
            const grid = layout.sumWith(axis, fraction);
            if (grid < space.min) fraction = layout.frSize(axis, all, space.min);
            if (grid > space.max) fraction = layout.frSize(axis, all, space.max);
        }
        for (tracks) |*track| {
            if (!track.max.isFlexible()) continue;
            track.base = @max(track.base, fraction * track.max.fr);
        }
    }

    /// The size of the grid along `axis` if each flexible track took
    /// `fraction` times its factor or kept its base size.
    fn sumWith(layout: *const Layout, axis: Axis, fraction: f32) f32 {
        const index = @backingInt(axis);
        var total: f32 = layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, null)));
        for (layout.tracks[index].items) |track| {
            total += if (track.max.isFlexible()) @max(track.base, fraction * track.max.fr) else track.base;
        }
        return total;
    }

    /// §algo-find-fr-size: the largest `fr` that keeps the tracks `run` and
    /// their gutters within `fill`.
    fn frSize(layout: *Layout, axis: Axis, run: Run, target: f32) f32 {
        const index = @backingInt(axis);
        const span = layout.tracks[index].items[run.start..run.end];
        for (span) |*track| track.is_inflexible = !track.max.isFlexible();
        const between = layout.gap[index] * @as(f32, @floatFromInt(layout.gutters(axis, run)));
        while (true) {
            var leftover = target - between;
            var factors: f32 = 0;
            for (span) |*track| {
                if (track.is_inflexible) leftover -= track.base else factors += track.max.fr;
            }
            const hypothetical = leftover / @max(factors, 1);
            var is_restarted = false;
            for (span) |*track| {
                if (track.is_inflexible) continue;
                if (hypothetical * track.max.fr < track.base) {
                    track.is_inflexible = true;
                    is_restarted = true;
                }
            }
            if (!is_restarted) return @max(hypothetical, 0);
        }
    }

    /// §algo-stretch: gives what free space is left to the tracks whose
    /// upper bound is `auto`, in equal shares, when the content alignment
    /// stretches.
    pub fn stretchAuto(layout: *Layout, axis: Axis, alignment: ContentAlignment, space: Space) void {
        if (alignment != .normal and alignment != .stretch) return;
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        const target = space.size() orelse if (space.min > 0) space.min else return;
        const free = target - layout.baseSum(axis);
        if (!(free > 0)) return;
        var count: f32 = 0;
        for (tracks) |track| {
            if (track.max == .auto and !track.is_collapsed) count += 1;
        }
        if (count == 0) return;
        for (tracks) |*track| {
            if (track.max == .auto and !track.is_collapsed) track.base += free / count;
        }
    }

    // §alignment.

    /// Places the tracks of `axis` in a content box of `size` by the
    /// container's content alignment (§grid-align), then each item in its
    /// area by its self-alignment (§row-align, §column-align), with its
    /// size by §grid-item-sizing.
    pub fn arrange(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, size: f32) Allocator.Error!void {
        layout.arrangeOwn(axis, template, items, size, 0);
        if (!layout.has_subgrids) return;
        try layout.arrangeSubgrids(gpa, axis, items, 0, items.len);
        if (layout.has_share_gap) try layout.arrangeShares(gpa, axis, template, items, size);
    }

    /// `arrange` for a grid where a percent gap has a say in how far the items
    /// of a subgrid reach. It is of a content box that has its size by now, and
    /// counts nothing before (css-align-3 §gaps).
    noinline fn arrangeShares(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, size: f32) Allocator.Error!void {
        if (template.gap(axis).isShare()) try layout.arrangeAgain(gpa, axis, template, items, size);
        for (items, 0..) |*item, number| {
            const subgrid = item.subgrid orelse continue;
            const is_changed = if (subgrid.axis(axis)) layout.regap(axis, items, number) else subgrid.template.gap(axis).isShare();
            if (is_changed) try layout.arrangeAgain(gpa, axis, template, items, size);
        }
    }

    /// Resolves the gap of the subgrid at `number` along `axis`, which it takes
    /// from its parent, in the content box that it has now, and returns whether
    /// it is another than before.
    pub fn regap(layout: *Layout, axis: Axis, items: []const Item, number: usize) bool {
        const index = @backingInt(axis);
        const placed = &layout.view[number];
        const subgrid = items[number].subgrid.?;
        const gap = subgrid.template.gap(axis);
        const parent: *const Layout = if (placed.owner == Placed.none) layout else &layout.subgrids.items[layout.view[placed.owner].child];
        const own = if (gap == .auto) parent.gap[index] else resolveGap(gap, subgrid.content(axis, placed));
        const child = &layout.subgrids.items[placed.child];
        defer child.gap[index] = own;
        return own != child.gap[index];
    }

    fn arrangeAgain(layout: *Layout, gpa: Allocator, axis: Axis, template: *const Template, items: []const Item, size: f32) Allocator.Error!void {
        layout.lift(items);
        if (layout.sharers[@backingInt(axis)].items.len != 0) try layout.shimBaselines(gpa, axis, template, items, true);
        layout.arrangeOwn(axis, template, items, size, 0);
        try layout.arrangeSubgrids(gpa, axis, items, 0, items.len);
    }

    /// `arrange` for the subgrids among the items from `first` up to `last`,
    /// once their parents have placed them.
    pub fn arrangeSubgrids(layout: *Layout, gpa: Allocator, axis: Axis, items: []const Item, first: usize, last: usize) Allocator.Error!void {
        // Then each subgrid that sizes its own tracks along the axis, in its
        // content box, once the grid it is in has placed it.
        const index = @backingInt(axis);
        for (items[first..last], layout.view[first..last], first..) |*item, *placed, position| {
            const subgrid = item.subgrid orelse continue;
            if (subgrid.axis(axis)) continue;
            const child = &layout.subgrids.items[placed.child];
            const own = items[position + 1 ..][0..subgridCount(items, position)];
            const content = subgrid.content(axis, placed);
            _ = try layout.sizeSubgrid(gpa, child, axis, &subgrid.template, own, .definite(content));
            child.arrangeOwn(axis, &subgrid.template, own, content, placed.offset[index] + subgrid.insets.start(axis));
        }
    }

    /// Places this layout's tracks of `axis` in a content box of `size`,
    /// then the items in them, `base` from the start of the root's content
    /// box.
    fn arrangeOwn(layout: *Layout, axis: Axis, template: *const Template, items: []const Item, size: f32, base: f32) void {
        if (layout.stack.axis == axis) {
            @branchHint(.unlikely);
            return grid_lanes.arrange(layout, template, items, size, base);
        }
        if (layout.isTurned(axis)) {
            @branchHint(.unlikely);
            return layout.arrangeTracks(true, axis, template, items, size, base);
        }
        layout.arrangeTracks(false, axis, template, items, size, base);
    }

    /// `arrangeOwn` for tracks that run from the end of `axis` when `turned`,
    /// each of which lands where it would from the start, seen in a mirror.
    fn arrangeTracks(layout: *Layout, comptime turned: bool, axis: Axis, template: *const Template, items: []const Item, size: f32, base: f32) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        const gap = layout.gap[index];
        var open: u32 = 0;
        for (tracks) |track| {
            if (!track.is_collapsed) open += 1;
        }
        const spread = distributeContent(template.content(axis), size - layout.sum(axis), open, .{
            .is_leftward = if (axis == .horizontal) turned else null,
            .is_flow_reversed = layout.stack.isTurned(axis),
        });
        var position = spread.offset;
        var seen: u32 = 0;
        for (tracks) |*track| {
            track.offset = position;
            if (track.is_collapsed) continue;
            position += track.base;
            seen += 1;
            if (seen < open) position += gap + spread.between;
        }
        layout.size[index] = size;
        if (turned) for (tracks) |*track| {
            track.offset = size - track.offset - track.base;
        };

        for (items, layout.view) |*item, *placed| {
            if (placed.sizer[index] != layout.depth) continue;
            layout.placeItem(turned, axis, template, items, item, placed);
            placed.offset[index] += base;
        }
    }

    /// Places an item in its tracks of `axis`, once `arrangeTracks` has
    /// placed them.
    inline fn placeItem(layout: *const Layout, comptime turned: bool, axis: Axis, template: *const Template, items: []const Item, item: *const Item, placed: *Placed) void {
        const index = @backingInt(axis);
        const tracks = layout.tracks[index].items;
        const run = placed.outer[index];
        // Placement puts every item across at least one track of the grid.
        assert(run.start < run.end);
        assert(run.end <= tracks.len);
        const first = &tracks[if (turned) run.end - 1 else run.start];
        const last = &tracks[if (turned) run.start else run.end - 1];
        // What the subgrids around the item keep clear is none of its
        // area, which a percent is of (§subgrid-margins).
        const start = first.offset + placed.extra[index][0];
        const area = @max(last.offset + last.base - placed.extra[index][1] - start, 0);
        placed.area[index] = area;
        if (placed.is_empty[index]) {
            // §subgrid-box-alignment: a subgrid always stretches along an
            // axis it takes from its parent.
            const width = placed.area[0];
            const before = item.margin.start(axis).resolve(width) orelse 0;
            const after = item.margin.end(axis).resolve(width) orelse 0;
            placed.offset[index] = start + before;
            placed.size[index] = @max(area - before - after, 0);
        } else {
            layout.alignItem(axis, layout.ownerTemplate(template, items, placed), item, placed, start, area);
        }
    }

    /// `placeItem` for an item that stacking gave other tracks.
    pub noinline fn placeInTracks(layout: *const Layout, axis: Axis, template: *const Template, items: []const Item, item: *const Item, placed: *Placed) void {
        if (layout.isTurned(axis)) layout.placeItem(true, axis, template, items, item, placed) else layout.placeItem(false, axis, template, items, item, placed);
    }

    /// Sizes and places item `index` along `axis` again in the area that it
    /// has, now that its content with its padding is `grown` larger. Along the
    /// axis that lanes stack their items on it stays where they put it.
    pub noinline fn placeGrown(layout: *const Layout, axis: Axis, template: *const Template, items: []const Item, index: usize, grown: f32) void {
        const placed = &layout.view[index];
        if (layout.stack.axis == axis) {
            if (items[index].isContentSized(axis, template)) placed.size[@backingInt(axis)] += grown;
            return;
        }
        for (&placed.content[@backingInt(axis)]) |*size| size.* += grown;
        placed.automatic[@backingInt(axis)] = @max(layout.automaticMinimum(axis, &items[index], placed, null), items[index].padding[@backingInt(axis)]);
        layout.placeInTracks(axis, template, items, &items[index], placed);
    }

    /// Sizes and places again along `axis` each item that `arrange` left smaller
    /// than `context.leastSize` says it is at the least. The tracks keep their
    /// sizes.
    pub noinline fn holdItems(layout: *const Layout, axis: Axis, template: *const Template, items: []const Item, context: anytype) void {
        const index = @backingInt(axis);
        for (items, layout.view, 0..) |*item, *placed, number| {
            const least = context.leastSize(number, axis) orelse continue;
            if (placed.size[index] >= least) continue;
            var held = item.*;
            held.padding[index] = least;
            placed.automatic[index] = @max(placed.automatic[index], least);
            layout.placeInTracks(axis, template, items, &held, placed);
        }
    }

    /// Sizes and places one item along `axis` in an area that starts at
    /// `start` and is `area` long.
    fn alignItem(layout: *const Layout, axis: Axis, template: *const Template, item: *const Item, placed: *Placed, start: f32, area: f32) void {
        const index = @backingInt(axis);
        if (placed.is_plain[index]) {
            placed.offset[index] = start;
            placed.size[index] = @max(area, placed.automatic[index]);
            return;
        }
        const width = placed.area[0];
        const margin_start = item.margin.start(axis);
        const margin_end = item.margin.end(axis);
        const before = margin_start.resolve(width) orelse 0;
        const after = margin_end.resolve(width) orelse 0;
        const is_auto_margin = margin_start == .auto or margin_end == .auto;
        const alignment = item.alignment(axis, template);
        const room = area - before - after;

        const content = placed.content[index];
        const least = switch (item.minimum(axis)) {
            .fixed, .percent, .mixed => item.minimum(axis).resolve(area).?,
            .min_content, .max_content, .fit_content => item.minimum(axis).ofContent(content, area, room).?,
            // Only a percent size or maximum, or a percent margin inside
            // fixed tracks, make it depend on the area.
            .auto => if (item.size(axis).isShare() or item.maximum(axis).isShare() or hasPercentMargin(item, axis))
                layout.automaticMinimum(axis, item, placed, area)
            else
                placed.automatic[index],
            .calculated => |calculated| calculated.resolve(area, calculated.keyword().ofContent(content, area, room) orelse layout.automaticMinimum(axis, item, placed, area)),
        };
        const most = item.maximum(axis).resolve(area) orelse item.maximum(axis).ofContent(content, area, room) orelse inf;
        const preferred = item.size(axis).resolve(area) orelse item.size(axis).ofContent(content, area, room) orelse
            if (alignment == .stretch and !is_auto_margin)
                room
            else
                // Any other alignment fits the item to its content.
                @min(placed.content[index][1], @max(placed.content[index][0], room));
        const own = if (item.size(axis) == .calculated) calculatedSize(axis, item, preferred, least, most, area) else clampSize(preferred, least, most);
        const size = @max(own, item.padding[index]);

        const free = room - size;
        var offset = before;
        if (is_auto_margin) {
            // §auto-margins: auto margins take the free space first, and an
            // item that does not fit runs past the end of its area.
            if (free <= 0) {
                if (item.is_in_reversed[index]) offset += free;
            } else if (margin_start == .auto and margin_end == .auto) {
                offset += free / 2;
            } else if (margin_start == .auto) {
                offset += free;
            }
        } else if (item.is_in_reversed[index]) {
            @branchHint(.unlikely);
            offset += layout.baselineOffset(axis, placed, free) orelse css_alignment.ofItem(alignment, .{
                .is_reversed = true,
                .is_leftward = if (axis == .horizontal) false else null,
                .is_self_reversed = item.is_reversed[index],
                .is_flow_reversed = layout.stack.isTurned(axis),
            }).offset(free);
        } else switch (alignment) {
            .auto, .normal, .stretch, .start => {},
            .end => offset += free,
            .center => offset += free / 2,
            else => offset += layout.baselineOffset(axis, placed, free) orelse css_alignment.ofItem(alignment, .{
                .is_leftward = if (axis == .horizontal) false else null,
                .is_self_reversed = item.is_reversed[index],
                .is_flow_reversed = layout.stack.isTurned(axis),
            }).offset(free),
        }
        placed.offset[index] = start + offset;
        placed.size[index] = size;
    }

    /// The size along `axis` of `item`, which is a `calc-size()`, in an area
    /// `area` long, held between `least` and `most`: `preferred`, or for one
    /// over `auto` what it makes of that. As a length it caps an automatic
    /// minimum. Out of line, as few items have one.
    noinline fn calculatedSize(axis: Axis, item: *const Item, preferred: f32, least: f32, most: f32, area: f32) f32 {
        const calculated = item.size(axis).calculated;
        const size = if (calculated.over == .auto) calculated.resolve(area, preferred) else preferred;
        return clampSize(size, if (item.minimum(axis) == .auto) @min(least, size) else least, most);
    }
};

/// Whether a track size, a `fit-content()` limit or the gap along `axis`
/// is a percent, which resolves only once the container's size is known.
fn hasPercent(template: *const Template, axis: Axis) bool {
    if (template.gap(axis).isShare()) return true;
    for (template.autoTracks(axis)) |size| {
        if (isPercent(size)) return true;
    }
    for (template.tracks(axis)) |part| switch (part) {
        .names => {},
        .track => |size| if (isPercent(size)) return true,
        .repeat => |repeat| for (repeat.parts) |inner| {
            if (inner == .track and isPercent(inner.track)) return true;
        },
    };
    return false;
}

fn isPercent(size: TrackSize) bool {
    return switch (size) {
        .breadth => |breadth| breadth == .percent or breadth == .mixed,
        .range => |range| range.min == .percent or range.max == .percent or range.min == .mixed or range.max == .mixed,
        .fit_content => |limit| limit.isShare(),
    };
}

/// Whether `item` declares nothing along `axis` that sizes or places it
/// in its area other than as the area, and its alignment stretches it.
pub fn isPlain(item: *const Item, axis: Axis, template: *const Template) bool {
    return item.size(axis) == .auto and item.minimum(axis) == .auto and item.maximum(axis) == .auto and
        isZero(item.margin.start(axis)) and isZero(item.margin.end(axis)) and
        item.alignment(axis, template) == .stretch;
}

fn isZero(length: Length) bool {
    return switch (length) {
        .fixed, .percent => |value| value == 0,
        .mixed => |mixed| mixed.percent == 0 and mixed.px == 0 and mixed.calculation == null,
        .auto, .min_content, .max_content, .fit_content, .calculated => false,
    };
}

fn hasPercentMargin(item: *const Item, axis: Axis) bool {
    return item.margin.start(axis).isShare() or item.margin.end(axis).isShare();
}

/// How many items after item `index`, a subgrid, are its own and theirs.
pub fn subgridCount(items: []const Item, index: usize) u32 {
    return @intCast(@min(items[index].subgrid.?.count, items.len - index - 1));
}

/// Where the first track starts and what space goes between two tracks.
const Spread = struct { offset: f32 = 0, between: f32 = 0 };

/// The offset of the first of `count` tracks and the space between two that
/// `alignment` gives with `free` space on an axis that runs by `way`
/// (css-align-3 §distribution-values). With no room to spread,
/// `space-between` falls back to `start`, and `space-around` and
/// `space-evenly` to a center that never starts before 0.
fn distributeContent(alignment: ContentAlignment, free: f32, count: u32, way: css_alignment.Way) Spread {
    const tracks: f32 = @floatFromInt(count);
    return switch (alignment) {
        .normal, .stretch, .start => .{},
        .end => .{ .offset = free },
        .center => .{ .offset = free / 2 },
        .space_between => if (free > 0 and count > 1) .{ .between = free / (tracks - 1) } else .{},
        .space_around => if (free > 0 and count > 0) .{ .offset = free / tracks / 2, .between = free / tracks } else .{ .offset = @max(free / 2, 0) },
        .space_evenly => if (free > 0 and count > 0) .{ .offset = free / (tracks + 1), .between = free / (tracks + 1) } else .{ .offset = @max(free / 2, 0) },
        else => .{ .offset = css_alignment.ofTracks(alignment, way).offset(free) },
    };
}

/// A gutter's size (§gutters): a percent of the content box, which is of
/// nothing while the content box is not known (css-align-3 §gaps).
pub fn resolveGap(gap: Length, basis: ?f32) f32 {
    return @max(gap.resolve(basis orelse 0) orelse 0, 0);
}

/// `limit` raised to `value`, where an infinite limit is one no item set
/// yet.
fn raise(limit: f32, value: f32) f32 {
    return if (limit == inf) value else @max(limit, value);
}

/// Whether `name` is `base` followed by `suffix`.
fn isSuffixed(name: []const u8, base: []const u8, suffix: []const u8) bool {
    return name.len == base.len + suffix.len and std.mem.startsWith(u8, name, base) and std.mem.endsWith(u8, name, suffix);
}

/// Lines clamped to the limit of §overlarge-grids, keeping at least one
/// track between them.
fn clampLines(first: i32, last: i32) Resolved {
    const start = std.math.clamp(first, -line_limit, line_limit - 1);
    const end = std.math.clamp(last, start + 1, line_limit);
    return .{ .definite = .{ .start = start, .end = end } };
}

/// Whether `parts`, a track list or the content of a `repeat()`, holds a
/// track, where a list of names alone names the lines of a subgrid
/// (§subgrid-listing).
pub fn hasTracks(parts: []const TrackPart) bool {
    for (parts) |part| switch (part) {
        .names => {},
        .track => return true,
        .repeat => |repeat| if (hasTracks(repeat.parts)) return true,
    };
    return false;
}

/// Whether every track of the list `parts` outside its automatic repeat is one
/// that CSS allows there (§auto-repeat).
pub fn isFixedAround(parts: []const TrackPart) bool {
    for (parts) |part| switch (part) {
        .names => {},
        .track => |size| if (!size.isFixed()) return false,
        .repeat => |repeat| if (repeat.count == .times and !isFixedAround(repeat.parts)) return false,
    };
    return true;
}

/// How many lines `parts`, part of a `<line-name-list>`, name, an automatic
/// repeat left out.
fn namedLines(parts: []const TrackPart) u32 {
    var count: u32 = 0;
    for (parts) |part| switch (part) {
        .names => count +|= 1,
        .track => {},
        .repeat => |repeat| switch (repeat.count) {
            .times => |times| count +|= times *| namedLines(repeat.parts),
            .auto_fill, .auto_fit => {},
        },
    };
    return count;
}

/// How often the automatic repeat of `parts` repeats (§auto-repeat): as
/// often as fits in the container's size or maximum, else as often as
/// fills its minimum, else once. Each track counts as its upper bound when
/// that is fixed, else its lower bound, at no less than 1 pixel.
fn autoRepeatCount(parts: []const TrackPart, space: Space, gap_length: Length) u32 {
    var repeat: ?Repeat = null;
    for (parts) |part| {
        if (part == .repeat and part.repeat.count != .times) {
            repeat = part.repeat;
            break;
        }
    }
    const automatic = repeat orelse return 0;
    var room: RepeatRoom = RepeatRoom.of(space, gap_length) orelse return 1;
    const target = room.target;
    for (parts) |part| switch (part) {
        .names => {},
        .track => |track| {
            room.fixed += definiteSize(track, target) orelse 0;
            room.fixed_count += 1;
        },
        .repeat => |inner| if (inner.count == .times) {
            const times: f32 = @floatFromInt(@max(inner.count.times, 1));
            for (inner.parts) |sub| {
                if (sub != .track) continue;
                room.fixed += times * (definiteSize(sub.track, target) orelse 0);
                room.fixed_count += times;
            }
        },
    };
    for (automatic.parts) |part| {
        if (part != .track) continue;
        room.each += definiteSize(part.track, target) orelse return 1;
        room.each_count += 1;
    }
    return room.count();
}

/// The length that an automatic repeat fills, and what its tracks and those
/// around it take of that (§auto-repeat).
pub const RepeatRoom = struct {
    target: f32,
    /// Whether the tracks are to reach `target`, not to stay in it.
    is_filling: bool,
    gap: f32,
    /// The sizes and the number of the tracks around the repeat.
    fixed: f32 = 0,
    fixed_count: f32 = 0,
    /// Those of the tracks of one repetition.
    each: f32 = 0,
    each_count: f32 = 0,

    /// Null where `space` gives no length to fill, so that a repeat repeats
    /// once.
    pub fn of(space: Space, gap: Length) ?RepeatRoom {
        const size = space.size();
        const target = size orelse if (space.max != inf) space.max else if (space.min > 0) space.min else return null;
        return .{ .target = target, .is_filling = size == null and space.max == inf, .gap = @max(gap.resolve(target) orelse 0, 0) };
    }

    /// How often the repeat repeats, with a gutter between every two tracks.
    pub fn count(room: *const RepeatRoom) u32 {
        if (room.each_count == 0) return 0;
        const before = room.fixed + (room.fixed_count - 1) * room.gap;
        const times = (room.target - before) / (@max(room.each, 1) + room.each_count * room.gap);
        return @intFromFloat(std.math.clamp(if (room.is_filling) @ceil(times - 1e-4) else @floor(times + 1e-4), 1, line_limit));
    }
};

/// The size a track counts as when an automatic repeat is counted: its
/// upper bound when that is definite, floored by its lower bound when that
/// is too, else its lower bound, else null.
pub fn definiteSize(size: TrackSize, basis: f32) ?f32 {
    const min = minFunction(size, basis);
    const max = maxFunction(size, basis);
    const low: ?f32 = if (min == .fixed) min.fixed else null;
    const high: ?f32 = switch (max) {
        .fixed => |length| length,
        else => null,
    };
    if (high) |upper| return if (low) |lower| @max(upper, lower) else upper;
    return low;
}

/// A hash of everything placement reads.
fn placementKey(template: *const Template, items: []const Item, repeats: [2]u32) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    hashParts(&hasher, template.columns);
    hashParts(&hasher, template.rows);
    hasher.update(std.mem.asBytes(&template.areas.len));
    for (template.areas) |string| hashBytes(&hasher, string);
    for (template.autoTracks(.horizontal)) |size| hashSize(&hasher, size);
    hasher.update("|");
    for (template.autoTracks(.vertical)) |size| hashSize(&hasher, size);
    hasher.update(&.{ @backingInt(template.flow), @intFromBool(template.is_dense) });
    hasher.update(std.mem.asBytes(&repeats));
    hasher.update(std.mem.asBytes(&items.len));
    for (items, 0..) |*item, index| {
        // Most items place themselves, and those need no more than the count.
        if (item.order == 0 and isAuto(item.column) and isAuto(item.row) and item.subgrid == null) continue;
        hasher.update(std.mem.asBytes(&index));
        hashPlacement(&hasher, item.column);
        hashPlacement(&hasher, item.row);
        hasher.update(std.mem.asBytes(&item.order));
        if (item.subgrid) |subgrid| {
            hasher.update(&.{ @intFromBool(subgrid.columns), @intFromBool(subgrid.rows), @intFromBool(item.is_reversed[0]), @intFromBool(item.is_reversed[1]) });
            hasher.update(std.mem.asBytes(&subgrid.count));
            const own = &subgrid.template;
            hashParts(&hasher, own.columns);
            hashParts(&hasher, own.rows);
            for (own.areas) |string| hashBytes(&hasher, string);
            for (own.autoTracks(.horizontal)) |size| hashSize(&hasher, size);
            hasher.update("|");
            for (own.autoTracks(.vertical)) |size| hashSize(&hasher, size);
            hasher.update(&.{ @backingInt(own.flow), @intFromBool(own.is_dense) });
            if (own.lanes) |lanes| hasher.update(&.{ @backingInt(lanes.direction), @intFromBool(lanes.is_track_reversed), @intFromBool(lanes.is_dense) });
        }
    }
    return hasher.final();
}

fn isAuto(placement: Placement) bool {
    return placement.start == .auto and placement.end == .auto;
}

fn hashBytes(hasher: *std.hash.Wyhash, bytes: []const u8) void {
    hasher.update(std.mem.asBytes(&bytes.len));
    hasher.update(bytes);
}

fn hashParts(hasher: *std.hash.Wyhash, parts: []const TrackPart) void {
    hasher.update(std.mem.asBytes(&parts.len));
    for (parts) |part| switch (part) {
        .names => |names| {
            hasher.update("n");
            hasher.update(std.mem.asBytes(&names.len));
            for (names) |name| hashBytes(hasher, name);
        },
        .track => |size| {
            hasher.update("t");
            hashSize(hasher, size);
        },
        .repeat => |repeat| {
            hasher.update("r");
            switch (repeat.count) {
                .times => |times| hasher.update(std.mem.asBytes(&times)),
                .auto_fill => hasher.update("fill"),
                .auto_fit => hasher.update("fit"),
            }
            hashParts(hasher, repeat.parts);
        },
    };
}

fn hashSize(hasher: *std.hash.Wyhash, size: TrackSize) void {
    switch (size) {
        .breadth => |breadth| hashBreadth(hasher, breadth),
        .range => |range| {
            hasher.update("m");
            hashBreadth(hasher, range.min);
            hashBreadth(hasher, range.max);
        },
        .fit_content => |limit| {
            hasher.update("f");
            hashLength(hasher, limit);
        },
    }
}

fn hashBreadth(hasher: *std.hash.Wyhash, breadth: Breadth) void {
    hasher.update(&.{@backingInt(breadth)});
    switch (breadth) {
        .fixed, .percent, .fr => |value| hasher.update(std.mem.asBytes(&value)),
        .mixed => |mixed| hashMixed(hasher, mixed),
        .min_content, .max_content, .auto => {},
    }
}

fn hashLength(hasher: *std.hash.Wyhash, length: Length) void {
    hasher.update(&.{@backingInt(length)});
    switch (length) {
        .fixed, .percent => |value| hasher.update(std.mem.asBytes(&value)),
        .mixed, .fit_content => |mixed| hashMixed(hasher, mixed),
        // No track and no gap has one.
        .calculated => unreachable,
        .auto, .min_content, .max_content => {},
    }
}

fn hashMixed(hasher: *std.hash.Wyhash, mixed: Length.Mixed) void {
    hasher.update(std.mem.asBytes(&[2]f32{ mixed.percent, mixed.px }));
    if (mixed.calculation) |calculation| hasher.update(std.mem.asBytes(&@intFromPtr(calculation)));
}

fn hashPlacement(hasher: *std.hash.Wyhash, placement: Placement) void {
    for ([2]Line{ placement.start, placement.end }) |line| {
        hasher.update(&.{@backingInt(line)});
        switch (line) {
            .auto => {},
            .nth => |nth| {
                hasher.update(std.mem.asBytes(&nth.index));
                hashBytes(hasher, nth.name orelse "");
            },
            .ident => |name| hashBytes(hasher, name),
            .span => |span| {
                hasher.update(std.mem.asBytes(&span.count));
                hashBytes(hasher, span.name orelse "");
            },
        }
    }
}

/// The tokens of one string of `grid-template-areas`.
const Tokens = struct {
    string: []const u8,
    index: usize = 0,

    const Token = union(enum) {
        named: []const u8,
        null_cell,
        trash,
    };

    fn next(tokens: *Tokens) ?Token {
        const string = tokens.string;
        while (tokens.index < string.len and isWhitespace(string[tokens.index])) tokens.index += 1;
        if (tokens.index == string.len) return null;
        const first = tokens.index;
        const byte = string[first];
        if (byte == '.') {
            while (tokens.index < string.len and string[tokens.index] == '.') tokens.index += 1;
            return .null_cell;
        }
        if (isIdent(byte)) {
            while (tokens.index < string.len and isIdent(string[tokens.index])) tokens.index += 1;
            return .{ .named = string[first..tokens.index] };
        }
        while (tokens.index < string.len and !isWhitespace(string[tokens.index]) and string[tokens.index] != '.' and !isIdent(string[tokens.index])) tokens.index += 1;
        return .trash;
    }

    fn isWhitespace(byte: u8) bool {
        return byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or byte == 0x0c;
    }

    /// CSS's ident code points: letters, digits, `-`, `_`, and every code
    /// point outside ASCII.
    fn isIdent(byte: u8) bool {
        return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte >= 0x80;
    }
};

const testing = std.testing;

/// Items whose content is a box: a min-content and a max-content width, and
/// a height that does not depend on the width.
const Boxes = struct {
    contents: []const Content,

    const Content = struct { min: f32 = 0, max: f32 = 0, height: f32 = 0 };

    pub fn width(boxes: Boxes, item: usize, size: Intrinsic, known: ?f32) error{}!f32 {
        _ = known;
        const content = boxes.contents[item];
        return switch (size) {
            .min_content => content.min,
            .max_content => content.max,
        };
    }

    pub fn height(boxes: Boxes, item: usize, known: f32) error{}!f32 {
        _ = known;
        return boxes.contents[item].height;
    }
};

/// Items of words 10 wide on lines 20 high, which wrap at the width they get.
const Words = struct {
    counts: []const u32,

    const word = 10;
    const line = 20;

    pub fn width(words: Words, item: usize, size: Intrinsic, known: ?f32) error{}!f32 {
        _ = known;
        const count: f32 = @floatFromInt(words.counts[item]);
        return switch (size) {
            .min_content => word,
            .max_content => count * word,
        };
    }

    pub fn height(words: Words, item: usize, available: f32) error{}!f32 {
        const count: f32 = @floatFromInt(words.counts[item]);
        const per_line = @max(@floor(available / word), 1);
        return @ceil(count / per_line) * line;
    }
};

/// A track list of `sizes`, with no names.
fn trackList(comptime sizes: []const TrackSize) []const TrackPart {
    comptime var parts: [sizes.len]TrackPart = undefined;
    inline for (sizes, 0..) |size, index| parts[index] = .{ .track = size };
    const final = parts;
    return &final;
}

/// Items with no content at all.
const no_content: [64]Boxes.Content = @splat(.{});

/// A content box that fits its content along both axes.
const fitting: [2]Space = .{ .max_content, .max_content };

fn expectTracks(layout: *const Layout, axis: Axis, expected: []const f32) !void {
    try testing.expectEqual(expected.len, layout.trackCount(axis));
    for (expected, 0..) |size, index| try testing.expectApproxEqAbs(size, layout.trackSize(axis, index), 1e-3);
}

fn expectOffsets(layout: *const Layout, axis: Axis, expected: []const f32) !void {
    for (expected, 0..) |offset, index| try testing.expectApproxEqAbs(offset, layout.trackOffset(axis, index), 1e-3);
}

fn expectRect(layout: *const Layout, index: usize, expected: Rect) !void {
    const actual = layout.itemRect(index);
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-3);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-3);
    try testing.expectApproxEqAbs(expected.w, actual.w, 1e-3);
    try testing.expectApproxEqAbs(expected.h, actual.h, 1e-3);
}

fn expectRun(layout: *const Layout, axis: Axis, index: usize, start: u32, end: u32) !void {
    const run = layout.itemTracks(axis, index);
    try testing.expectEqual(start, run.start);
    try testing.expectEqual(end, run.end);
}

test "§line-placement: the nine named lines of the specification's example" {
    // 1  2  3  4  5  6  7  8  9, named A B C A B C A B C.
    const names = [_][]const u8{ "A", "B", "C" };
    var parts: [17]TrackPart = undefined;
    for (0..9) |line| {
        parts[line * 2] = .{ .names = names[line % 3 ..][0..1] };
        if (line < 8) parts[line * 2 + 1] = .{ .track = .auto };
    }
    const template: Template = .{ .columns = &parts };
    const cases = [_]struct { placement: Placement, start: u32, end: u32 }{
        .{ .placement = .{ .start = .{ .nth = .{ .index = 4 } } }, .start = 3, .end = 4 },
        .{ .placement = .{ .end = .{ .nth = .{ .index = 6 } } }, .start = 4, .end = 5 },
        .{ .placement = .{ .start = .{ .ident = "C" }, .end = .{ .nth = .{ .index = -1, .name = "C" } } }, .start = 2, .end = 8 },
        .{ .placement = .{ .start = .{ .ident = "C" }, .end = .{ .span = .{ .name = "C" } } }, .start = 2, .end = 5 },
        .{ .placement = .{ .start = .{ .span = .{ .name = "C" } }, .end = .{ .nth = .{ .index = -1, .name = "C" } } }, .start = 5, .end = 8 },
        // Two spans: the end's goes, and a span of a name alone is a span of
        // 1, placed by the algorithm into the first column.
        .{ .placement = .{ .start = .{ .span = .{ .name = "C" } }, .end = .{ .span = .{ .name = "C" } } }, .start = 0, .end = 1 },
        .{ .placement = .{ .start = .{ .nth = .{ .index = 5 } }, .end = .{ .nth = .{ .index = -1, .name = "C" } } }, .start = 4, .end = 8 },
        .{ .placement = .{ .start = .{ .nth = .{ .index = 5 } }, .end = .{ .span = .{ .name = "C" } } }, .start = 4, .end = 5 },
        .{ .placement = .{ .start = .{ .nth = .{ .index = 8 } }, .end = .{ .nth = .{ .index = 8 } } }, .start = 7, .end = 8 },
        .{ .placement = .{ .start = .{ .nth = .{ .index = 2, .name = "B" } }, .end = .{ .span = .{ .count = 1 } } }, .start = 4, .end = 5 },
    };
    for (cases) |case| {
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        _ = try layout.place(testing.allocator, &template, &.{.{ .column = case.placement }}, fitting);
        try expectRun(&layout, .horizontal, 0, case.start, case.end);
        try testing.expectEqual(8, layout.trackCount(.horizontal));
    }
}

test "§line-placement: a span of a missing name finds a line before the explicit grid" {
    // `grid-template-columns: 100px; grid-column: span foo / 4`
    const template: Template = .{ .columns = trackList(&.{.fixed(100)}) };
    const items = [_]Item{.{ .column = .{ .start = .{ .span = .{ .name = "foo" } }, .end = .{ .nth = .{ .index = 4 } } } }};
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
    // One implicit column before the explicit one, and two after it.
    try expectRun(&layout, .horizontal, 0, 0, 4);
    try expectTracks(&layout, .horizontal, &.{ 100, 100, 100, 100 });
}

test "§grid-placement-errors: lines that cross, meet, or are only spans" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto, .auto }) };
    const items = [_]Item{
        .{ .column = .lines(3, 1), .row = .at(1) },
        .{ .column = .lines(2, 2), .row = .at(2) },
        .{ .column = .{ .start = .{ .span = .{ .count = 2 } }, .end = .{ .span = .{ .count = 3 } } }, .row = .at(3) },
        .{ .column = .{ .start = .{ .nth = .{ .index = 0 } } }, .row = .at(4) },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try expectRun(&layout, .horizontal, 0, 0, 2);
    try expectRun(&layout, .horizontal, 1, 1, 2);
    // The end's span goes, and the start's places two columns.
    try expectRun(&layout, .horizontal, 2, 0, 2);
    // Line 0 is invalid, so the column is auto.
    try expectRun(&layout, .horizontal, 3, 0, 1);
}

test "§grid-template-areas-property: the specification's page of four areas" {
    const template: Template = .{ .areas = &.{ "head head", "nav  main", "foot ...." } };
    const items = [_]Item{
        .{ .column = .named("head"), .row = .named("head") },
        .{ .column = .named("nav"), .row = .named("nav") },
        .{ .column = .named("main"), .row = .named("main") },
        .{ .column = .named("foot"), .row = .named("foot") },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try testing.expectEqual(2, layout.trackCount(.horizontal));
    try testing.expectEqual(3, layout.trackCount(.vertical));
    const expected = [_][4]u32{ .{ 0, 2, 0, 1 }, .{ 0, 1, 1, 2 }, .{ 1, 2, 1, 2 }, .{ 0, 1, 2, 3 } };
    for (expected, 0..) |runs, index| {
        try expectRun(&layout, .horizontal, index, runs[0], runs[1]);
        try expectRun(&layout, .vertical, index, runs[2], runs[3]);
    }
}

test "§grid-template-areas-property: templates that are not valid are none" {
    const invalid = [_][]const []const u8{
        // Not a rectangle.
        &.{ "a a", "a b" },
        // A trash token.
        &.{"a # b"},
        // Rows of different lengths.
        &.{ "a b", "c" },
        // A row with no cell.
        &.{""},
    };
    for (invalid) |areas| {
        const template: Template = .{ .areas = areas };
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        _ = try layout.place(testing.allocator, &template, &.{.{ .column = .named("a"), .row = .named("a") }}, fitting);
        // With no area and no line named `a`, both edges are the first line
        // past the explicit grid, which is empty.
        try expectRun(&layout, .horizontal, 0, 1, 2);
        try expectRun(&layout, .vertical, 0, 1, 2);
    }
}

test "§implicit-named-lines and §implicit-named-areas: names from areas and from lines" {
    const parts = [_]TrackPart{
        .{ .names = &.{"side-start"} },               .{ .track = .fixed(100) },
        .{ .names = &.{ "side-end", "main-start" } }, .{ .track = .fr(1) },
        .{ .names = &.{"main-end"} },
    };
    const template: Template = .{ .columns = &parts, .areas = &.{". b"} };
    const items = [_]Item{
        // `grid-column: main` finds the lines main-start and main-end.
        .{ .column = .named("main") },
        // The area b gives lines named b-start and b-end.
        .{ .column = .{ .start = .{ .nth = .{ .index = 1, .name = "b-start" } }, .end = .{ .ident = "b" } } },
        .{ .column = .named("side") },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try expectRun(&layout, .horizontal, 0, 1, 2);
    try expectRun(&layout, .horizontal, 1, 1, 2);
    try expectRun(&layout, .horizontal, 2, 0, 1);
}

test "§repeat-notation: names repeat with the tracks" {
    // `repeat(2, [a] 50px [b]) [c] 10px` is `[a] 50px [b a] 50px [b c] 10px`.
    const inner = [_]TrackPart{ .{ .names = &.{"a"} }, .{ .track = .fixed(50) }, .{ .names = &.{"b"} } };
    const parts = [_]TrackPart{
        .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &inner } },
        .{ .names = &.{"c"} },
        .{ .track = .fixed(10) },
    };
    const template: Template = .{ .columns = &parts };
    const items = [_]Item{
        .{ .column = .{ .start = .{ .nth = .{ .index = 2, .name = "a" } }, .end = .{ .ident = "c" } } },
        .{ .column = .{ .start = .{ .nth = .{ .index = 1, .name = "b" } }, .end = .{ .nth = .{ .index = -1 } } } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, fitting, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 50, 50, 10 });
    try expectRun(&layout, .horizontal, 0, 1, 2);
    try expectRun(&layout, .horizontal, 1, 1, 3);
}

test "§auto-tracks: the specification's grid of one explicit cell and three implicit ones" {
    const template: Template = .{
        .columns = trackList(&.{.fixed(20)}),
        .auto_columns = &.{.fixed(40)},
        .rows = trackList(&.{.fixed(20)}),
        .auto_rows = &.{.fixed(40)},
    };
    const items = [_]Item{
        .{ .column = .at(1), .row = .at(1) },
        .{ .column = .at(2), .row = .at(1) },
        .{ .column = .at(1), .row = .at(2) },
        .{ .column = .at(2), .row = .at(2) },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const size = try layout.layOut(testing.allocator, &template, &items, fitting, Boxes{ .contents = &no_content });
    try testing.expectEqual(60, size.w);
    try testing.expectEqual(60, size.h);
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 20, .h = 20 });
    try expectRect(&layout, 1, .{ .x = 20, .y = 0, .w = 40, .h = 20 });
    try expectRect(&layout, 2, .{ .x = 0, .y = 20, .w = 20, .h = 40 });
    try expectRect(&layout, 3, .{ .x = 20, .y = 20, .w = 40, .h = 40 });
}

test "§grid-model: a grid of no items has its explicit tracks and no implicit one" {
    const templates = [_]Template{
        .{ .auto_columns = &.{.fixed(40)}, .auto_rows = &.{.fixed(40)} },
        .{ .columns = trackList(&.{.fixed(20)}), .auto_columns = &.{.fixed(40)}, .auto_rows = &.{.fixed(40)} },
    };
    for (templates, [_]f32{ 0, 20 }) |template, width| {
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        const size = try layout.layOut(testing.allocator, &template, &.{}, fitting, Boxes{ .contents = &no_content });
        try testing.expectEqual(width, size.w);
        try testing.expectEqual(0, size.h);
        try testing.expectEqual(template.columns.len, layout.trackCount(.horizontal));
        try testing.expectEqual(0, layout.trackCount(.vertical));
    }
}

test "§auto-placement-algo: an item past the explicit columns adds columns" {
    // `grid-template-columns: repeat(5, 100px); grid-column: 4 / span 3`
    const parts = [_]TrackPart{.{ .repeat = .{ .count = .{ .times = 5 }, .parts = trackList(&.{.fixed(100)}) } }};
    const template: Template = .{ .columns = &parts };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &.{.{ .column = .from(4, 3) }}, fitting);
    try testing.expectEqual(6, layout.trackCount(.horizontal));
    try expectRun(&layout, .horizontal, 0, 3, 6);
}

/// The form of the specification's example of auto-placement: labels and
/// controls in their columns, a block of three rows in the third column,
/// and buttons across the grid.
fn formItems() [16]Item {
    var items: [16]Item = undefined;
    for (0..14) |index| {
        items[index] = .{ .column = .named(if (index % 2 == 0) "labels" else "controls") };
    }
    items[14] = .{ .column = .named("oversized"), .row = .span(3) };
    items[15] = .{ .column = .lines(1, -1) };
    return items;
}

const form_columns = [_]TrackPart{
    .{ .names = &.{"labels"} },    .{ .track = .auto },
    .{ .names = &.{"controls"} },  .{ .track = .auto },
    .{ .names = &.{"oversized"} }, .{ .track = .auto },
};

test "§grid-auto-flow-property: the specification's form, packed densely" {
    const template: Template = .{ .columns = &form_columns, .is_dense = true };
    const items = formItems();
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    for (0..14) |index| {
        try expectRun(&layout, .horizontal, index, @intCast(index % 2), @intCast(index % 2 + 1));
        try expectRun(&layout, .vertical, index, @intCast(index / 2), @intCast(index / 2 + 1));
    }
    // The block goes to the first rows with room in its column, and the
    // buttons below the last label.
    try expectRun(&layout, .vertical, 14, 0, 3);
    try expectRun(&layout, .horizontal, 15, 0, 3);
    try expectRun(&layout, .vertical, 15, 7, 8);
}

test "§auto-placement-algo: sparse packing never goes back" {
    const template: Template = .{ .columns = &form_columns };
    const items = formItems();
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try expectRun(&layout, .vertical, 13, 6, 7);
    // The block starts at the row of the control before it, and the buttons
    // after the block.
    try expectRun(&layout, .vertical, 14, 6, 9);
    try expectRun(&layout, .vertical, 15, 9, 10);
}

test "§auto-placement-algo: dense packing fills the hole that sparse packing leaves" {
    const items = [_]Item{ .{ .column = .span(2) }, .{ .column = .span(2) }, .{} };
    for ([_]bool{ false, true }) |is_dense| {
        const template: Template = .{ .columns = trackList(&.{ .auto, .auto, .auto }), .is_dense = is_dense };
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        _ = try layout.place(testing.allocator, &template, &items, fitting);
        try expectRun(&layout, .vertical, 0, 0, 1);
        try expectRun(&layout, .vertical, 1, 1, 2);
        try expectRun(&layout, .horizontal, 2, 2, 3);
        try expectRun(&layout, .vertical, 2, if (is_dense) 0 else 1, if (is_dense) 1 else 2);
    }
}

test "§auto-placement-algo: items locked to a row go past the ones placed before them" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto, .auto }) };
    const items = [_]Item{
        .{ .column = .at(2), .row = .at(1) },
        .{ .row = .at(1) },
        .{ .row = .at(1) },
        .{ .row = .at(2), .column = .span(2) },
        .{},
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    // Step 2 puts the first free item of row 1 at column 1, and the next
    // past it, at column 3.
    try expectRun(&layout, .horizontal, 1, 0, 1);
    try expectRun(&layout, .horizontal, 2, 2, 3);
    try expectRun(&layout, .horizontal, 3, 0, 2);
    // Step 4 starts at the first row and finds the free cell of row 2.
    try expectRun(&layout, .horizontal, 4, 2, 3);
    try expectRun(&layout, .vertical, 4, 1, 2);
}

test "§auto-placement-algo: sparse packing moves to the next row for an earlier column" {
    // The second item asks for the first column, before the cursor, so
    // sparse packing takes it to the next row although the cell beside the
    // first item is free, and dense packing does not.
    const items = [_]Item{ .{ .column = .at(2) }, .{ .column = .at(1) } };
    for ([_]bool{ false, true }) |is_dense| {
        const template: Template = .{ .columns = trackList(&.{ .auto, .auto }), .is_dense = is_dense };
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        _ = try layout.place(testing.allocator, &template, &items, fitting);
        try expectRun(&layout, .vertical, 0, 0, 1);
        try expectRun(&layout, .vertical, 1, if (is_dense) 0 else 1, if (is_dense) 1 else 2);
    }
}

test "§grid-auto-flow-property: column flow fills each column in turn" {
    const template: Template = .{ .rows = trackList(&.{ .fixed(50), .fixed(50) }), .flow = .column };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &(.{Item{}} ++ .{Item{}} ++ .{Item{}} ++ .{Item{}} ++ .{Item{}}), fitting);
    try testing.expectEqual(3, layout.trackCount(.horizontal));
    const expected = [_][2]u32{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 0 }, .{ 1, 1 }, .{ 2, 0 } };
    for (expected, 0..) |cell, index| {
        try expectRun(&layout, .horizontal, index, cell[0], cell[0] + 1);
        try expectRun(&layout, .vertical, index, cell[1], cell[1] + 1);
    }

    // An item two rows high takes a column of its own.
    _ = try layout.place(testing.allocator, &template, &.{ .{}, .{ .row = .span(2) }, .{} }, fitting);
    try expectRun(&layout, .horizontal, 1, 1, 2);
    try expectRun(&layout, .vertical, 1, 0, 2);
    try expectRun(&layout, .horizontal, 2, 2, 3);
}

test "§order-property: auto-placement takes items by order, then by index" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto, .auto }) };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &.{ .{ .order = 1 }, .{}, .{ .order = -1 }, .{} }, fitting);
    try expectRun(&layout, .horizontal, 2, 0, 1);
    try expectRun(&layout, .horizontal, 1, 1, 2);
    try expectRun(&layout, .horizontal, 3, 2, 3);
    try expectRun(&layout, .vertical, 0, 1, 2);
}

test "§auto-tracks: implicit tracks before the explicit grid take the sizes backwards" {
    const template: Template = .{ .columns = trackList(&.{.fixed(100)}), .auto_columns = &.{ .fixed(10), .fixed(20) } };
    const items = [_]Item{ .{ .column = .at(-3) }, .{ .column = .at(-4) }, .{ .column = .at(3) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, fitting, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 10, 20, 100, 10, 20 });
    try expectRun(&layout, .horizontal, 0, 1, 2);
    try expectRun(&layout, .horizontal, 1, 0, 1);
    try expectRun(&layout, .horizontal, 2, 4, 5);
}

test "§overlarge-grids: lines past the limit are clamped" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &.{}, &.{ .{ .column = .lines(1, 30000) }, .{ .column = .at(20000) } }, fitting);
    try expectRun(&layout, .horizontal, 0, 0, line_limit);
    try expectRun(&layout, .horizontal, 1, line_limit - 1, line_limit);
}

test "§overlarge-grids: a list of more tracks than the limit keeps the first of them" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const parts: [40]TrackPart = @splat(.{ .repeat = .{ .count = .{ .times = 1_000_000 }, .parts = &.{ .{ .track = .fixed(1) }, .{ .track = .fixed(2) } } } });
    _ = try layout.place(testing.allocator, &.{ .columns = &parts }, &.{.{ .column = .at(-1) }}, fitting);
    try testing.expectEqual(line_limit, layout.explicit_count[0]);
    try testing.expectEqual(line_limit, layout.explicit[0].items.len);
}

test "§overlarge-grids: auto-placement adds no more tracks than the limit, and an item past them is in the last" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const wide: [40]Item = @splat(.{ .column = .span(line_limit), .row = .span(line_limit) });
    const locked: [40]Item = @splat(.{ .column = .span(line_limit), .row = .lines(1, line_limit) });
    const limit = line_limit + items_room * wide.len;
    for ([_][]const Item{ &wide, &locked }, [_]Axis{ .vertical, .horizontal }) |items, axis| {
        for ([_]bool{ false, true }) |is_dense| {
            _ = try layout.place(testing.allocator, &.{ .is_dense = is_dense }, items, fitting);
            try expectRun(&layout, axis, 0, 0, line_limit);
            try expectRun(&layout, axis, 1, line_limit, limit);
            try expectRun(&layout, axis, 2, limit - 1, limit);
            try expectRun(&layout, axis, 39, limit - 1, limit);
            try testing.expect(layout.occupied.items.len <= limit * limit / 64);
        }
    }
}

test "§auto-placement-algo: an item across many tracks keeps the others out of all of them" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const template: Template = .{ .columns = &.{.{ .repeat = .{ .count = .{ .times = 210 }, .parts = &.{.{ .track = .auto }} } }} };
    _ = try layout.place(testing.allocator, &template, &.{ .{ .column = .lines(4, 204), .row = .at(1) }, .{ .column = .span(3) }, .{ .column = .span(7) }, .{} }, fitting);
    try expectRun(&layout, .horizontal, 1, 0, 3);
    try expectRun(&layout, .horizontal, 2, 203, 210);
    try expectRun(&layout, .horizontal, 3, 0, 1);
    try expectRun(&layout, .vertical, 3, 1, 2);
}

test "§track-sizes: the specification's columns of a length, flexible and content sizes" {
    // `grid-template-columns: 100px 1fr max-content minmax(min-content, 1fr)`
    const template: Template = .{ .columns = trackList(&.{ .fixed(100), .fr(1), .max_content, .minmax(.min_content, .{ .fr = 1 }) }) };
    const items = [_]Item{ .{ .column = .at(3) }, .{ .column = .at(4) } };
    const boxes: Boxes = .{ .contents = &.{ .{ .min = 50, .max = 80 }, .{ .min = 30, .max = 200 } } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(600), .max_content }, boxes);
    // The flexible tracks share what the others leave, half each.
    try expectTracks(&layout, .horizontal, &.{ 100, 210, 80, 210 });

    // When the others take more than the container, a fr is nothing.
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(150), .max_content }, boxes);
    try expectTracks(&layout, .horizontal, &.{ 100, 0, 80, 30 });
}

test "§algo-spanning-items: Peter Salas's two auto tracks and a spanning item" {
    // Item 1 is in track 1, 10 at both sizes. Item 2 spans both, 30 at its
    // min-content size and 100 at its max-content size. Growing only the
    // second track keeps the first exactly as large as item 1.
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto }) };
    const items = [_]Item{ .{ .column = .at(1) }, .{ .column = .lines(1, 3), .row = .at(2) } };
    const boxes: Boxes = .{ .contents = &.{ .{ .min = 10, .max = 10 }, .{ .min = 30, .max = 100 } } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const size = try layout.layOut(testing.allocator, &template, &items, fitting, boxes);
    try testing.expectEqual(100, size.w);
    try expectTracks(&layout, .horizontal, &.{ 10, 90 });

    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(100), .max_content }, boxes);
    try expectTracks(&layout, .horizontal, &.{ 10, 90 });
    // With room for both items at their min-content sizes only, the growth
    // limits keep the same proportion.
    try layout.measure(testing.allocator, .horizontal, &template, &items, boxes);
    try testing.expectApproxEqAbs(30, try layout.sizeTracks(testing.allocator, .horizontal, &template, &items, .min_content), 1e-3);
    try expectTracks(&layout, .horizontal, &.{ 10, 20 });
}

test "§extra-space: a track that a step does not affect takes no space from those it grows" {
    // An item 100 wide at both sizes spans both tracks, and its minimum width
    // is that or nothing.
    const Case = struct { columns: []const TrackPart, tracks: [2]f32, scrolling: [2]f32 };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    for ([_]Case{
        .{ .columns = trackList(&.{ .minmax(.min_content, .{ .fixed = 20 }), .minmax(.{ .fixed = 10 }, .auto) }), .tracks = .{ 90, 10 }, .scrolling = .{ 90, 10 } },
        .{ .columns = trackList(&.{ .minmax(.min_content, .{ .fixed = 20 }), .minmax(.{ .fixed = 10 }, .{ .fixed = 50 }) }), .tracks = .{ 90, 50 }, .scrolling = .{ 90, 50 } },
        .{ .columns = trackList(&.{ .minmax(.min_content, .{ .fixed = 20 }), .fitContent(.{ .fixed = 200 }) }), .tracks = .{ 20, 80 }, .scrolling = .{ 100, 0 } },
        .{ .columns = trackList(&.{ .minmax(.auto, .{ .fixed = 20 }), .minmax(.{ .fixed = 10 }, .auto) }), .tracks = .{ 90, 10 }, .scrolling = .{ 20, 80 } },
    }) |case| {
        for ([_]Item{ .{ .column = .lines(1, 3) }, .{ .column = .lines(1, 3), .min_width = .{ .fixed = 0 } } }, [_][2]f32{ case.tracks, case.scrolling }) |item, tracks| {
            const template: Template = .{ .columns = case.columns, .justify_content = .start };
            _ = try layout.layOut(testing.allocator, &template, &.{item}, .{ .definite(300), .max_content }, Boxes{ .contents = &.{.{ .min = 100, .max = 100 }} });
            try expectTracks(&layout, .horizontal, &tracks);
        }
    }
}

test "§fr-unit: flexible tracks share the leftover space by factor" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const pair: Template = .{ .columns = trackList(&.{ .fr(1), .fr(2) }) };
    _ = try layout.layOut(testing.allocator, &pair, &.{}, .{ .definite(300), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 100, 200 });

    // Factors that add up to less than 1 take only that much of the space.
    const quarters: Template = .{ .columns = trackList(&.{ .fr(0.25), .fr(0.25), .fr(0.25) }) };
    _ = try layout.layOut(testing.allocator, &quarters, &.{}, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 100, 100, 100 });

    // A track whose content needs more than its share keeps its content,
    // and the others share the rest (§algo-find-fr-size).
    const halves: Template = .{ .columns = trackList(&.{ .fr(1), .fr(1) }) };
    const wide: Boxes = .{ .contents = &.{.{ .min = 200, .max = 250 }} };
    _ = try layout.layOut(testing.allocator, &halves, &.{.{ .column = .at(1) }}, .{ .definite(300), .max_content }, wide);
    try expectTracks(&layout, .horizontal, &.{ 200, 100 });
}

test "§algo-flex-tracks: with no size to fill, a fr is the largest the items need" {
    const template: Template = .{ .columns = trackList(&.{ .fr(1), .fr(2) }) };
    const items = [_]Item{ .{ .column = .at(1) }, .{ .column = .at(2) } };
    const boxes: Boxes = .{ .contents = &.{ .{ .min = 50, .max = 100 }, .{ .min = 50, .max = 100 } } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const size = try layout.layOut(testing.allocator, &template, &items, fitting, boxes);
    try testing.expectEqual(300, size.w);
    try expectTracks(&layout, .horizontal, &.{ 100, 200 });

    // A container with a minimum fills it.
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .{ .available = .max_content, .min = 600 }, .max_content }, boxes);
    try expectTracks(&layout, .horizontal, &.{ 200, 400 });
}

test "§track-sizes: min-content, max-content and fit-content tracks" {
    const template: Template = .{
        .columns = trackList(&.{ .min_content, .max_content, .fitContent(.{ .fixed = 100 }), .fitContent(.{ .fixed = 100 }), .fitContent(.{ .fixed = 100 }) }),
        .justify_content = .start,
    };
    const items = [_]Item{ .{ .column = .at(1) }, .{ .column = .at(2) }, .{ .column = .at(3) }, .{ .column = .at(4) }, .{ .column = .at(5) } };
    const boxes: Boxes = .{ .contents = &.{
        .{ .min = 30, .max = 90 },
        .{ .min = 30, .max = 90 },
        .{ .min = 20, .max = 150 },
        .{ .min = 20, .max = 80 },
        .{ .min = 120, .max = 200 },
    } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(1000), .max_content }, boxes);
    // fit-content(100px) stops at 100, takes less content as it is, and no
    // less than its item's minimum.
    try expectTracks(&layout, .horizontal, &.{ 30, 90, 100, 80, 120 });

    // A limit of a percent of a size not known limits nothing.
    const open: Template = .{ .columns = trackList(&.{.fitContent(.{ .percent = 0.1 })}) };
    const size = try layout.layOut(testing.allocator, &open, items[0..1], fitting, Boxes{ .contents = boxes.contents[2..] });
    try testing.expectEqual(150, size.w);
}

test "§track-sizes: a percent is of the container, or auto while the container fits its tracks" {
    const template: Template = .{ .columns = trackList(&.{ .percent(0.25), .percent(0.5) }) };
    const items = [_]Item{ .{ .column = .at(1) }, .{ .column = .at(2) } };
    const boxes: Boxes = .{ .contents = &.{ .{ .min = 60, .max = 60 }, .{ .min = 80, .max = 80 } } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(400), .max_content }, boxes);
    try expectTracks(&layout, .horizontal, &.{ 100, 200 });

    // As auto the tracks give the container 140, and then they are a
    // quarter and a half of that.
    const size = try layout.layOut(testing.allocator, &template, &items, fitting, boxes);
    try testing.expectEqual(140, size.w);
    try expectTracks(&layout, .horizontal, &.{ 35, 70 });
}

test "§auto-repeat: auto-fill repeats as often as fits, and auto-fit collapses the empty tracks" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const fill = [_]TrackPart{.{ .repeat = .{ .count = .auto_fill, .parts = trackList(&.{.fixed(100)}) } }};
    _ = try layout.place(testing.allocator, &.{ .columns = &fill }, &.{}, .{ .definite(350), .max_content });
    try testing.expectEqual(3, layout.trackCount(.horizontal));
    _ = try layout.place(testing.allocator, &.{ .columns = &fill, .column_gap = .{ .fixed = 10 } }, &.{}, .{ .definite(350), .max_content });
    try testing.expectEqual(3, layout.trackCount(.horizontal));
    _ = try layout.place(testing.allocator, &.{ .columns = &fill, .column_gap = .{ .fixed = 30 } }, &.{}, .{ .definite(350), .max_content });
    try testing.expectEqual(2, layout.trackCount(.horizontal));
    // With no size or maximum, a minimum is filled, and with neither the
    // tracks repeat once.
    _ = try layout.place(testing.allocator, &.{ .columns = &fill }, &.{}, .{ .{ .available = .max_content, .min = 250 }, .max_content });
    try testing.expectEqual(3, layout.trackCount(.horizontal));
    _ = try layout.place(testing.allocator, &.{ .columns = &fill }, &.{}, fitting);
    try testing.expectEqual(1, layout.trackCount(.horizontal));

    // minmax(100px, 1fr) counts as 100 and then shares the space.
    const flexible = [_]TrackPart{.{ .repeat = .{ .count = .auto_fill, .parts = trackList(&.{.minmax(.{ .fixed = 100 }, .{ .fr = 1 })}) } }};
    _ = try layout.layOut(testing.allocator, &.{ .columns = &flexible }, &.{}, .{ .definite(350), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 350.0 / 3.0, 350.0 / 3.0, 350.0 / 3.0 });

    // Two items in three auto-fit columns: the third collapses, so centering
    // centers the two.
    const fit = [_]TrackPart{.{ .repeat = .{ .count = .auto_fit, .parts = trackList(&.{.fixed(100)}) } }};
    const centered: Template = .{ .columns = &fit, .justify_content = .center, .column_gap = .{ .fixed = 10 } };
    _ = try layout.layOut(testing.allocator, &centered, &.{ .{}, .{} }, .{ .definite(350), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 100, 100, 0 });
    try expectRect(&layout, 0, .{ .x = 70, .y = 0, .w = 100, .h = 0 });
    try expectRect(&layout, 1, .{ .x = 180, .y = 0, .w = 100, .h = 0 });
}

test "§gutters: gaps between tracks, and a percent gap" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const three: Template = .{ .columns = trackList(&.{ .fixed(100), .fixed(100), .fixed(100) }), .column_gap = .{ .fixed = 10 } };
    const size = try layout.layOut(testing.allocator, &three, &.{}, fitting, Boxes{ .contents = &no_content });
    try testing.expectEqual(320, size.w);
    try expectOffsets(&layout, .horizontal, &.{ 0, 110, 220 });

    // A percent gap is of nothing while the container fits its tracks, and
    // of the container once it has a size.
    const percent: Template = .{ .columns = trackList(&.{ .fixed(100), .fixed(100) }), .column_gap = .{ .percent = 0.1 } };
    const fitted = try layout.layOut(testing.allocator, &percent, &.{}, fitting, Boxes{ .contents = &no_content });
    try testing.expectEqual(200, fitted.w);
    try expectOffsets(&layout, .horizontal, &.{ 0, 120 });
    _ = try layout.layOut(testing.allocator, &percent, &.{}, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
    try expectOffsets(&layout, .horizontal, &.{ 0, 140 });
}

test "§grid-align: justify-content places the tracks in the free space" {
    const cases = [_]struct { alignment: ContentAlignment, offsets: [4]f32 }{
        .{ .alignment = .start, .offsets = .{ 0, 50, 100, 150 } },
        .{ .alignment = .end, .offsets = .{ 200, 250, 300, 350 } },
        .{ .alignment = .center, .offsets = .{ 100, 150, 200, 250 } },
        // Fixed tracks do not stretch, so stretch is start.
        .{ .alignment = .stretch, .offsets = .{ 0, 50, 100, 150 } },
        .{ .alignment = .space_between, .offsets = .{ 0, 50 + 200.0 / 3.0, 100 + 400.0 / 3.0, 350 } },
        .{ .alignment = .space_around, .offsets = .{ 25, 125, 225, 325 } },
        .{ .alignment = .space_evenly, .offsets = .{ 40, 130, 220, 310 } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    for (cases) |case| {
        const template: Template = .{ .columns = trackList(&.{ .fixed(50), .fixed(50), .fixed(50), .fixed(50) }), .justify_content = case.alignment };
        _ = try layout.layOut(testing.allocator, &template, &.{}, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
        try expectOffsets(&layout, .horizontal, &case.offsets);
    }
}

test "§grid-align: tracks that overflow, and an item across a widened gap" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const overflow = [_]struct { alignment: ContentAlignment, first: f32 }{
        .{ .alignment = .center, .first = -100 },
        .{ .alignment = .end, .first = -200 },
        .{ .alignment = .space_between, .first = 0 },
        .{ .alignment = .space_around, .first = 0 },
        .{ .alignment = .space_evenly, .first = 0 },
    };
    for (overflow) |case| {
        const template: Template = .{ .columns = trackList(&.{ .fixed(150), .fixed(150), .fixed(150), .fixed(150) }), .justify_content = case.alignment };
        _ = try layout.layOut(testing.allocator, &template, &.{}, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
        try testing.expectApproxEqAbs(case.first, layout.trackOffset(.horizontal, 0), 1e-3);
    }

    // The specification's spanning item grows with the space that alignment
    // gives the gap it crosses.
    const template: Template = .{ .columns = trackList(&.{ .fixed(50), .fixed(50), .fixed(50), .fixed(50) }), .justify_content = .space_between };
    _ = try layout.layOut(testing.allocator, &template, &.{.{ .column = .lines(1, 3) }}, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 100 + 200.0 / 3.0, .h = 0 });
}

test "§algo-stretch: normal content alignment gives the free space to auto tracks" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .fixed(100), .auto, .max_content }) };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &.{}, .{ .definite(400), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 150, 100, 150, 0 });

    // Rows of an auto height have no free space, unless a minimum gives it.
    const rows: Template = .{ .rows = trackList(&.{ .auto, .auto }) };
    _ = try layout.layOut(testing.allocator, &rows, &.{}, .{ .definite(100), .{ .available = .max_content, .min = 80 } }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .vertical, &.{ 40, 40 });
}

test "§row-align and §column-align: an item in its area" {
    const template: Template = .{ .columns = trackList(&.{.fixed(100)}), .rows = trackList(&.{.fixed(100)}) };
    const boxes: Boxes = .{ .contents = &.{.{ .min = 20, .max = 40, .height = 30 }} };
    const cases = [_]struct { item: Item, rect: Rect }{
        // Normal stretches an item whose size is auto.
        .{ .item = .{}, .rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 } },
        // Any other alignment fits it to its content.
        .{ .item = .{ .justify_self = .start }, .rect = .{ .x = 0, .y = 0, .w = 40, .h = 100 } },
        .{ .item = .{ .justify_self = .end }, .rect = .{ .x = 60, .y = 0, .w = 40, .h = 100 } },
        .{ .item = .{ .justify_self = .center, .align_self = .center }, .rect = .{ .x = 30, .y = 35, .w = 40, .h = 30 } },
        .{ .item = .{ .align_self = .end }, .rect = .{ .x = 0, .y = 70, .w = 100, .h = 30 } },
        // A size of its own is not stretched, and a maximum stops a stretch.
        .{ .item = .{ .width = .{ .fixed = 50 } }, .rect = .{ .x = 0, .y = 0, .w = 50, .h = 100 } },
        .{ .item = .{ .max_width = .{ .fixed = 60 }, .height = .{ .percent = 0.25 } }, .rect = .{ .x = 0, .y = 0, .w = 60, .h = 25 } },
        // Margins come out of the area, and a percent one is of its width.
        .{ .item = .{ .margin = .all(10) }, .rect = .{ .x = 10, .y = 10, .w = 80, .h = 80 } },
        .{ .item = .{ .margin = .{ .top = .{ .percent = 0.2 } } }, .rect = .{ .x = 0, .y = 20, .w = 100, .h = 80 } },
        // §auto-margins: auto margins take the free space and stop the
        // stretch.
        .{ .item = .{ .margin = .{ .left = .auto } }, .rect = .{ .x = 60, .y = 0, .w = 40, .h = 100 } },
        .{ .item = .{ .margin = .{ .left = .auto, .right = .auto, .top = .auto } }, .rect = .{ .x = 30, .y = 70, .w = 40, .h = 30 } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    for (cases) |case| {
        _ = try layout.layOut(testing.allocator, &template, &.{case.item}, fitting, boxes);
        try expectRect(&layout, 0, case.rect);
    }

    // justify-items and align-items on the container align items that say
    // auto.
    const centered: Template = .{ .columns = template.columns, .rows = template.rows, .justify_items = .center, .align_items = .start };
    _ = try layout.layOut(testing.allocator, &centered, &.{ .{ .column = .at(1), .row = .at(1) }, .{ .column = .at(1), .row = .at(1), .justify_self = .stretch } }, fitting, Boxes{ .contents = &.{ boxes.contents[0], boxes.contents[0] } });
    try expectRect(&layout, 0, .{ .x = 30, .y = 0, .w = 40, .h = 30 });
    try expectRect(&layout, 1, .{ .x = 0, .y = 0, .w = 100, .h = 30 });
}

/// Items 10 wide, as high as `heights` says, whose baselines lie where
/// `baselines` says.
const Lettered = struct {
    heights: []const f32,
    /// How far the first lies below the top, and the last above the bottom.
    baselines: []const struct { first: f32 = 0, last: f32 = 0 },

    pub fn width(_: Lettered, _: usize, _: Intrinsic, _: ?f32) error{}!f32 {
        return 10;
    }

    pub fn height(lettered: Lettered, item: usize, _: f32) error{}!f32 {
        return lettered.heights[item];
    }

    pub fn baseline(lettered: Lettered, item: usize, _: Axis, is_first: bool) Baseline {
        const own = lettered.baselines[item];
        return .{ .is_high = !is_first, .reach = if (is_first) own.first else own.last };
    }
};

test "§algo-baseline-shims: the items of a row line up their first baselines, and their shims size the row" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto, .auto }), .align_items = .baseline };
    const items = [_]Item{ .{}, .{}, .{ .margin = .{ .top = .{ .fixed = 5 } } } };
    const lettered: Lettered = .{
        .heights = &.{ 20, 40, 30 },
        .baselines = &.{ .{ .first = 15 }, .{ .first = 10 }, .{ .first = 25 } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const size = try layout.layOut(testing.allocator, &template, &items, fitting, lettered);
    // The third item's baseline is 5 + 25 below the row's top, the most,
    // so the first moves down 15 and the second 20, which makes the row 60.
    try testing.expectEqual(60, size.h);
    try expectRect(&layout, 0, .{ .x = 0, .y = 15, .w = 10, .h = 20 });
    try expectRect(&layout, 1, .{ .x = 10, .y = 20, .w = 10, .h = 40 });
    try expectRect(&layout, 2, .{ .x = 20, .y = 5, .w = 10, .h = 30 });
}

test "§algo-baseline-shims: a baseline that is alone in its row leaves the item where its margin has it" {
    const template: Template = .{ .align_items = .baseline };
    const items = [_]Item{.{ .margin = .{ .top = .{ .fixed = -8 } } }};
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, fitting, Lettered{ .heights = &.{20}, .baselines = &.{.{ .first = 5 }} });
    try expectRect(&layout, 0, .{ .x = 0, .y = -8, .w = 10, .h = 20 });
}

test "§algo-baseline-shims: the items that end in a row line up their last baselines at its end" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto }), .rows = trackList(&.{.fixed(50)}), .align_items = .last_baseline };
    const items = [_]Item{ .{}, .{} };
    const lettered: Lettered = .{
        .heights = &.{ 20, 30 },
        .baselines = &.{ .{ .last = 5 }, .{ .last = 10 } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, fitting, lettered);
    // Both last baselines stand 10 above the row's end, at 40.
    try expectRect(&layout, 0, .{ .x = 0, .y = 25, .w = 10, .h = 20 });
    try expectRect(&layout, 1, .{ .x = 10, .y = 20, .w = 10, .h = 30 });
}

test "§row-align: an item whose height is a share of rows that their content sizes aligns by no baseline" {
    const items = [_]Item{ .{ .height = .{ .percent = 1 } }, .{} };
    const lettered: Lettered = .{
        .heights = &.{ 10, 40 },
        .baselines = &.{ .{ .first = 10 }, .{ .first = 30 } },
    };
    inline for (comptime .{ trackList(&.{.auto}), trackList(&.{.fixed(40)}) }, [_]f32{ 0, 20 }) |rows, y| {
        const template: Template = .{ .columns = trackList(&.{ .auto, .auto }), .rows = rows, .align_items = .baseline };
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        _ = try layout.layOut(testing.allocator, &template, &items, fitting, lettered);
        try expectRect(&layout, 0, .{ .x = 0, .y = y, .w = 10, .h = 40 });
        try expectRect(&layout, 1, .{ .x = 10, .y = 0, .w = 10, .h = 40 });
    }
}

test "§grid-item-sizing: an item that fits its content in a narrow area" {
    const boxes: Boxes = .{ .contents = &.{.{ .min = 20, .max = 40, .height = 10 }} };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const narrow: Template = .{ .columns = trackList(&.{.fixed(30)}) };
    _ = try layout.layOut(testing.allocator, &narrow, &.{.{ .justify_self = .start }}, fitting, boxes);
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 30, .h = 10 });

    // Narrower than its min-content size, it overflows, and center keeps it
    // centered on its area.
    const tiny: Template = .{ .columns = trackList(&.{.fixed(10)}) };
    _ = try layout.layOut(testing.allocator, &tiny, &.{.{ .justify_self = .center }}, fitting, boxes);
    try expectRect(&layout, 0, .{ .x = -5, .y = 0, .w = 20, .h = 10 });
    // Stretched, it takes the area, since a fixed track gives it no
    // automatic minimum.
    _ = try layout.layOut(testing.allocator, &tiny, &.{.{}}, fitting, boxes);
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 10, .h = 10 });
}

test "§algo-grid-sizing: rows take the heights of items at the widths of their columns" {
    const template: Template = .{ .columns = trackList(&.{ .fixed(100), .fixed(50) }) };
    const words: Words = .{ .counts = &.{ 20, 20 } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const size = try layout.layOut(testing.allocator, &template, &.{ .{}, .{} }, fitting, words);
    // Twenty words wrap to two lines in 100 and to four in 50.
    try testing.expectEqual(80, size.h);
    try expectTracks(&layout, .vertical, &.{80});
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 100, .h = 80 });
    try expectRect(&layout, 1, .{ .x = 100, .y = 0, .w = 50, .h = 80 });
}

test "§intrinsic-sizes: the min-content and max-content widths of a grid" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto }), .column_gap = .{ .fixed = 5 } };
    const words: Words = .{ .counts = &.{ 3, 5 } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const items = [_]Item{ .{}, .{} };
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try layout.measure(testing.allocator, .horizontal, &template, &items, words);
    try testing.expectApproxEqAbs(25, try layout.sizeTracks(testing.allocator, .horizontal, &template, &items, .min_content), 1e-3);
    try testing.expectApproxEqAbs(85, try layout.sizeTracks(testing.allocator, .horizontal, &template, &items, .max_content), 1e-3);
}

/// An item that keeps an aspect ratio of 2 to 1 when its height is known,
/// and others of a fixed height.
const Aspect = struct {
    ratio: usize = 0,

    pub fn width(aspect: Aspect, item: usize, _: Intrinsic, known: ?f32) error{}!f32 {
        if (item == aspect.ratio) {
            if (known) |tall| return tall * 2;
        }
        return 10;
    }

    pub fn height(aspect: Aspect, item: usize, known: f32) error{}!f32 {
        return if (item == aspect.ratio) known / 2 else 100;
    }
};

test "§algo-grid-sizing: columns sized again once the rows change a min-content width" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto }) };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &.{ .{}, .{} }, .{ .definite(300), .max_content }, Aspect{});
    // The first round sees two items 10 wide and stretches both columns to
    // 150. The row is 100 high for the second item, which makes the first
    // 200 wide, and the columns are sized again with it.
    try expectTracks(&layout, .horizontal, &.{ 245, 55 });
    try testing.expectApproxEqAbs(245, layout.itemRect(0).w, 1e-3);

    // A row of a fixed height gives the first round the height to ask with.
    const fixed: Template = .{ .columns = trackList(&.{.auto}), .rows = trackList(&.{.fixed(100)}) };
    _ = try layout.layOut(testing.allocator, &fixed, &.{.{}}, fitting, Aspect{});
    try expectTracks(&layout, .horizontal, &.{200});
}

test "§min-size-auto: the automatic minimum size of an item" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const wide: Boxes = .{ .contents = &.{.{ .min = 100, .max = 150 }} };
    // Inside tracks with a fixed upper bound, no more than fits in them.
    const capped: Template = .{ .columns = trackList(&.{.minmax(.auto, .{ .fixed = 50 })}) };
    _ = try layout.layOut(testing.allocator, &capped, &.{.{}}, .{ .definite(10), .max_content }, wide);
    try expectTracks(&layout, .horizontal, &.{50});
    // An auto track keeps the content, and overflows the container.
    const open: Template = .{ .columns = trackList(&.{.auto}) };
    _ = try layout.layOut(testing.allocator, &open, &.{.{}}, .{ .definite(10), .max_content }, wide);
    try expectTracks(&layout, .horizontal, &.{100});
    // A picture whose size or maximum is a share of its area gives way.
    for ([_]Item{ .{ .is_replaced = true, .width = .{ .percent = 1 } }, .{ .is_replaced = true, .max_width = .{ .percent = 1 } } }) |picture| {
        _ = try layout.layOut(testing.allocator, &open, &.{picture}, .{ .definite(10), .max_content }, wide);
        try expectTracks(&layout, .horizontal, &.{10});
    }

    const flexible: Template = .{ .columns = trackList(&.{.fr(1)}) };
    const huge: Boxes = .{ .contents = &.{.{ .min = 200, .max = 250 }} };
    _ = try layout.layOut(testing.allocator, &flexible, &.{.{}}, .{ .definite(100), .max_content }, huge);
    try expectTracks(&layout, .horizontal, &.{200});
    // A scroll container has none, and a minimum of its own replaces it.
    _ = try layout.layOut(testing.allocator, &flexible, &.{.{ .is_scroll_container = true }}, .{ .definite(100), .max_content }, huge);
    try expectTracks(&layout, .horizontal, &.{100});
    _ = try layout.layOut(testing.allocator, &flexible, &.{.{ .min_width = .{ .fixed = 80 } }}, .{ .definite(50), .max_content }, huge);
    try expectTracks(&layout, .horizontal, &.{80});

    // An item across more than one track, one of them flexible, has none.
    const pair: Template = .{ .columns = trackList(&.{ .fr(1), .fr(1) }) };
    _ = try layout.layOut(testing.allocator, &pair, &.{.{ .column = .span(2) }}, .{ .definite(100), .max_content }, huge);
    try expectTracks(&layout, .horizontal, &.{ 50, 50 });
}

test "§algo-spanning-flex-items: space goes to flexible tracks by their factors" {
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const items = [_]Item{.{ .column = .span(2), .min_width = .{ .fixed = 200 } }};
    const ratio: Template = .{ .columns = trackList(&.{ .fr(1), .fr(3) }) };
    _ = try layout.layOut(testing.allocator, &ratio, &items, .{ .definite(100), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 50, 150 });
    // Factors that add up to less than 1 take that much by factor, and the
    // rest in equal shares.
    const small: Template = .{ .columns = trackList(&.{ .fr(0.1), .fr(0.4) }) };
    _ = try layout.layOut(testing.allocator, &small, &items, .{ .definite(100), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 70, 130 });
}

test "§algo-single-span-items: under a min-content constraint an auto minimum is limited" {
    const template: Template = .{ .columns = trackList(&.{.minmax(.auto, .{ .fixed = 30 })}) };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    const items = [_]Item{.{}};
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try layout.measure(testing.allocator, .horizontal, &template, &items, Boxes{ .contents = &.{.{ .min = 100, .max = 120 }} });
    try testing.expectApproxEqAbs(30, try layout.sizeTracks(testing.allocator, .horizontal, &template, &items, .min_content), 1e-3);
}

test "a grid laid out again allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    const parts = [_]TrackPart{
        .{ .names = &.{"first"} },
        .{ .repeat = .{ .count = .auto_fill, .parts = trackList(&.{.minmax(.{ .fixed = 40 }, .{ .fr = 1 })}) } },
        .{ .track = .fitContent(.{ .fixed = 80 }) },
    };
    const template: Template = .{ .columns = &parts, .areas = &.{ "a a b", "c . b" }, .is_dense = true, .row_gap = .{ .fixed = 4 } };
    var items: [40]Item = @splat(.{});
    items[0] = .{ .column = .named("a"), .row = .named("a") };
    items[1] = .{ .column = .span(3), .order = 2 };
    items[2] = .{ .row = .span(2), .justify_self = .center };
    var counts: [40]u32 = undefined;
    for (&counts, 0..) |*count, index| count.* = @intCast(index % 7 + 1);

    var layout: Layout = .empty;
    defer layout.deinit(gpa);
    _ = try layout.layOut(gpa, &template, &items, .{ .definite(400), .max_content }, Words{ .counts = &counts });
    const before = failing;
    _ = try layout.layOut(gpa, &template, &items, .{ .definite(400), .max_content }, Words{ .counts = &counts });
    // Other content in the same grid needs no more room either.
    for (&counts) |*count| count.* += 3;
    _ = try layout.layOut(gpa, &template, &items, .{ .definite(400), .max_content }, Words{ .counts = &counts });
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    try testing.expectEqual(before.deallocations, failing.deallocations);
}

test "placement keeps its result until what it reads changes" {
    const template: Template = .{ .columns = trackList(&.{ .auto, .auto }) };
    var items = [_]Item{ .{ .column = .at(2) }, .{} };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try expectRun(&layout, .horizontal, 1, 0, 1);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try expectRun(&layout, .horizontal, 1, 0, 1);
    items[0].column = .at(1);
    _ = try layout.place(testing.allocator, &template, &items, fitting);
    try expectRun(&layout, .horizontal, 1, 1, 2);
}

test "§subgrid-gaps: the specification's subgrid with gaps of its own" {
    // A 300 wide grid with 50px gaps and columns `100px 1fr`, and a subgrid
    // across both columns with an item in each.
    const parent: Template = .{ .columns = trackList(&.{ .fixed(100), .fr(1) }), .column_gap = .{ .fixed = 50 } };
    const cases = [_]struct { gap: Length, left: f32, right: f32 }{
        .{ .gap = .auto, .left = 100, .right = 150 },
        .{ .gap = .{ .fixed = 0 }, .left = 125, .right = 175 },
        .{ .gap = .{ .fixed = 25 }, .left = 112.5, .right = 162.5 },
        .{ .gap = .{ .fixed = 75 }, .left = 87.5, .right = 137.5 },
        // A percent is of the 300px of the subgrid.
        .{ .gap = .{ .percent = 0.25 }, .left = 87.5, .right = 137.5 },
    };
    for (cases) |case| {
        var layout: Layout = .empty;
        defer layout.deinit(testing.allocator);
        const subgrid: Subgrid = .{ .columns = true, .template = .{ .column_gap = case.gap }, .count = 2 };
        const items = [_]Item{ .{ .column = .lines(1, 3), .subgrid = &subgrid }, .{ .column = .at(1) }, .{ .column = .at(2) } };
        _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(300), .max_content }, Boxes{ .contents = &no_content });
        try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 300, .h = 0 });
        try expectRect(&layout, 1, .{ .x = 0, .y = 0, .w = case.left, .h = 0 });
        try expectRect(&layout, 2, .{ .x = 300 - case.right, .y = 0, .w = case.right, .h = 0 });
    }
}

test "§subgrid-gaps: the items of a subgrid reach half of a percent gap of the grid around it" {
    const parent: Template = .{ .columns = trackList(&.{ .fixed(100), .fixed(100) }), .column_gap = .{ .percent = 0.1 } };
    const subgrid: Subgrid = .{ .columns = true, .template = .{ .column_gap = .zero }, .count = 2 };
    const items = [_]Item{ .{ .column = .lines(1, 3), .subgrid = &subgrid }, .{ .column = .at(1) }, .{ .column = .at(2) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, fitting, Boxes{ .contents = &no_content });
    try expectRect(&layout, 1, .{ .x = 0, .y = 0, .w = 110, .h = 0 });
    try expectRect(&layout, 2, .{ .x = 110, .y = 0, .w = 110, .h = 0 });
}

test "css-grid-3 §intrinsic-repeat: a subgrid takes as many of the tracks that are counted as it spans" {
    const columns = [_]TrackPart{.{ .repeat = .{ .count = .auto_fill, .parts = trackList(&.{.auto}) } }};
    const template: Template = .{ .columns = &columns, .lanes = .{} };
    var subgrid: Subgrid = .{ .columns = true, .count = 1 };
    _ = grid_lanes.join(&subgrid, template.stackingAxis(.{}));
    const items = [_]Item{ .{ .column = .span(4), .subgrid = &subgrid }, .{ .column = .at(2) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(300), .max_content }, Boxes{ .contents = &.{ .{}, .{ .min = 50, .max = 50 } } });
    try testing.expectEqual(6, layout.trackCount(.horizontal));
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 200, .h = 0 });
    try expectRect(&layout, 1, .{ .x = 50, .y = 0, .w = 50, .h = 0 });
}

test "§subgrid-margins: a subgrid's padding counts as margin of the items at its edges" {
    // `#parent-grid { grid-template-columns: 300px auto 300px }` and a
    // subgrid across the last two tracks with 100px of padding.
    const parent: Template = .{ .columns = trackList(&.{ .fixed(300), .auto, .fixed(300) }), .justify_content = .start };
    const subgrid: Subgrid = .{ .columns = true, .insets = .{ .left = 100, .right = 100 }, .count = 1 };
    const items = [_]Item{ .{ .column = .from(2, 2), .subgrid = &subgrid }, .{ .column = .at(1) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(1000), .max_content }, Boxes{ .contents = &.{ .{}, .{ .min = 50, .max = 50 } } });
    // The item in the subgrid's first track sizes the parent's middle track
    // with the padding before it.
    try expectTracks(&layout, .horizontal, &.{ 300, 150, 300 });
    try expectRect(&layout, 1, .{ .x = 400, .y = 0, .w = 50, .h = 0 });
}

test "§subgrid-margins: a percent of an item of a subgrid is of the area that the subgrid's padding and gap leave" {
    const parent: Template = .{ .rows = trackList(&.{ .fixed(100), .fixed(100) }), .row_gap = .{ .fixed = 60 } };
    const subgrid: Subgrid = .{ .rows = true, .template = .{ .row_gap = .{ .fixed = 40 } }, .insets = .{ .top = 5, .bottom = 10 }, .count = 2 };
    const items = [_]Item{
        .{ .row = .lines(1, 3), .subgrid = &subgrid },
        .{ .row = .at(1), .height = .{ .percent = 1 }, .align_self = .start },
        .{ .row = .at(2), .height = .{ .percent = 0.5 }, .align_self = .start },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(50), .definite(260) }, Boxes{ .contents = &no_content });
    try testing.expectEqual(105, layout.areaHeight(1));
    try expectRect(&layout, 1, .{ .x = 0, .y = 5, .w = 50, .h = 105 });
    try expectRect(&layout, 2, .{ .x = 0, .y = 150, .w = 50, .h = 50 });
}

test "§subgrid-line-name-inheritance: the specification's three grids of named lines" {
    const outer_columns = [_]TrackPart{
        .{ .names = &.{"outer-edge"} }, .{ .track = .fixed(20) },
        .{ .names = &.{"main-start"} }, .{ .track = .fr(1) },
        .{ .names = &.{"center"} },     .{ .track = .fr(1) },
        .{ .track = .max_content },     .{ .names = &.{"main-end"} },
    };
    const outer: Template = .{ .columns = &outer_columns, .areas = &.{"gutter info info photos"} };
    const inner: Subgrid = .{ .columns = true, .rows = true, .count = 3 };
    const middle: Subgrid = .{ .columns = true, .rows = true, .count = 5 };
    const items = [_]Item{
        .{ .column = .{ .start = .{ .ident = "main-start" }, .end = .{ .ident = "main-end" } }, .subgrid = &middle },
        .{ .column = .named("info") },
        .{ .column = .{ .start = .{ .ident = "center" }, .end = .{ .nth = .{ .index = -1 } } }, .subgrid = &inner },
        .{ .column = .named("info") },
        .{ .column = .named("photos") },
        .{ .column = .{ .start = .{ .ident = "center" }, .end = .{ .ident = "main-end" } } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &outer, &items, fitting);
    try expectRun(&layout, .horizontal, 0, 1, 4);
    // .middle = [info-start main-start] [center] [info-end photos-start] [main-end photos-end]
    try expectRun(&layout, .horizontal, 1, 0, 2);
    try expectRun(&layout, .horizontal, 2, 1, 3);
    // .inner = [center info-start] [info-end photos-start] [main-end photos-end]
    try expectRun(&layout, .horizontal, 3, 0, 1);
    try expectRun(&layout, .horizontal, 4, 1, 2);
    try expectRun(&layout, .horizontal, 5, 0, 2);
}

test "§subgrid-listing: repeat() names the lines of a subgrid, and auto-fill repeats for the lines that the other names leave" {
    const parent: Template = .{ .columns = trackList(&.{ .fixed(10), .fixed(10), .fixed(10), .fixed(10), .fixed(10) }) };
    // Of six lines, `a` takes one and `z` two, and the three between hold the
    // names of the automatic repeat once.
    const listed = [_]TrackPart{
        .{ .names = &.{"a"} },
        .{ .repeat = .{ .count = .auto_fill, .parts = &.{ .{ .names = &.{"b"} }, .{ .names = &.{"c"} } } } },
        .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .names = &.{"z"} }} } },
    };
    const subgrid: Subgrid = .{ .columns = true, .count = 3, .template = .{ .columns = &listed } };
    const items = [_]Item{
        .{ .column = .lines(1, 6), .subgrid = &subgrid },
        .{ .column = .{ .start = .{ .ident = "a" }, .end = .{ .ident = "b" } } },
        .{ .column = .{ .start = .{ .ident = "c" }, .end = .{ .ident = "z" } } },
        .{ .column = .{ .start = .{ .nth = .{ .index = 2, .name = "z" } } } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &parent, &items, fitting);
    try expectRun(&layout, .horizontal, 1, 0, 1);
    try expectRun(&layout, .horizontal, 2, 2, 3);
    try expectRun(&layout, .horizontal, 3, 4, 5);
}

test "§subgrid-listing: the names of a subgrid's lines name none in a grid that is no subgrid" {
    const listed = [_]TrackPart{
        .{ .names = &.{"a"} },
        .{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .names = &.{"b"} }} } },
        .{ .names = &.{"d"} },
    };
    const items = [_]Item{.{ .column = .{ .start = .{ .ident = "a" }, .end = .{ .ident = "d" } } }};
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &.{ .columns = &listed }, &items, fitting);
    // Each name stands for the first line after the grid's only one.
    try expectRun(&layout, .horizontal, 0, 1, 2);
}

test "§subgrid-implicit: a subgrid has no implicit tracks along the axis it takes" {
    // A subgrid one column wide forces `grid-column: 2 / span 3` into its
    // one track.
    const parent: Template = .{ .columns = trackList(&.{ .fixed(10), .fixed(20), .fixed(30) }) };
    const subgrid: Subgrid = .{ .columns = true, .count = 1 };
    const items = [_]Item{ .{ .column = .at(2), .subgrid = &subgrid }, .{ .column = .from(2, 3) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, fitting, Boxes{ .contents = &no_content });
    try expectRun(&layout, .horizontal, 1, 0, 1);
    try expectRect(&layout, 1, .{ .x = 10, .y = 0, .w = 20, .h = 0 });
}

test "§subgrid-implicit: an item past the end of a subgrid takes its last track before the automatic placement" {
    const parent: Template = .{ .columns = trackList(&.{ .fixed(10), .fixed(20) }) };
    const subgrid: Subgrid = .{ .columns = true, .count = 3 };
    const items = [_]Item{ .{ .column = .lines(1, 3), .subgrid = &subgrid }, .{ .column = .at(3), .row = .at(1) }, .{}, .{} };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &parent, &items, fitting);
    // `grid-column: 3` takes the second of two columns, so the items after
    // it find one free cell in its row.
    try expectRun(&layout, .horizontal, 1, 1, 2);
    try expectRun(&layout, .horizontal, 2, 0, 1);
    try expectRun(&layout, .vertical, 2, 0, 1);
    try expectRun(&layout, .horizontal, 3, 0, 1);
    try expectRun(&layout, .vertical, 3, 1, 2);
}

test "§implicit-named-lines: a subgrid that overlaps no part of an area inherits the lines of its edges" {
    const parent: Template = .{ .columns = trackList(&.{ .fixed(10), .fixed(20), .fixed(30) }), .rows = trackList(&.{ .auto, .auto }), .areas = &.{ "a b c", ". . ." } };
    const subgrid: Subgrid = .{ .columns = true, .count = 2 };
    const items = [_]Item{
        .{ .column = .lines(1, 4), .row = .at(2), .subgrid = &subgrid },
        .{ .column = .{ .start = .{ .ident = "b-start" } } },
        .{ .column = .{ .start = .{ .ident = "a-start" }, .end = .{ .ident = "a-end" } } },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.place(testing.allocator, &parent, &items, fitting);
    try expectRun(&layout, .horizontal, 1, 1, 2);
    try expectRun(&layout, .horizontal, 2, 0, 1);
}

test "§subgrid-size-contribution: a subgrid's items size its parent's tracks, and it sizes its own rows" {
    const parent: Template = .{ .columns = trackList(&.{ .auto, .auto }) };
    const subgrid: Subgrid = .{ .columns = true, .template = .{ .rows = trackList(&.{ .auto, .auto }) }, .insets = .{ .top = 5, .bottom = 5 }, .count = 2 };
    const items = [_]Item{
        .{ .column = .lines(1, 3), .subgrid = &subgrid },
        .{ .column = .at(1), .row = .at(1) },
        .{ .column = .at(2), .row = .at(2) },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    // The columns fit the items in the subgrid: 30 and 50 at their
    // max-content widths. The subgrid's rows are one line each at those
    // widths, and the subgrid is as high as them and its padding.
    const size = try layout.layOut(testing.allocator, &parent, &items, fitting, Words{ .counts = &.{ 0, 3, 5 } });
    try testing.expectEqual(80, size.w);
    try testing.expectEqual(50, size.h);
    try expectTracks(&layout, .horizontal, &.{ 30, 50 });
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 80, .h = 50 });
    try expectRect(&layout, 1, .{ .x = 0, .y = 5, .w = 30, .h = 20 });
    try expectRect(&layout, 2, .{ .x = 30, .y = 25, .w = 50, .h = 20 });
}

test "§algo-grid-sizing: an item of a subgrid takes its width from the rows of the grid around it" {
    const subgrid: Subgrid = .{ .rows = true, .insets = .{ .top = 10, .bottom = 10 }, .count = 1 };
    const items = [_]Item{ .{ .subgrid = &subgrid }, .{} };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    // A row of a fixed height is known before the columns are sized, less
    // the subgrid's padding.
    const fixed: Template = .{ .columns = trackList(&.{.auto}), .rows = trackList(&.{.fixed(100)}) };
    _ = try layout.layOut(testing.allocator, &fixed, &items, fitting, Aspect{ .ratio = 1 });
    try expectTracks(&layout, .horizontal, &.{160});
}

test "§subgrids: a subgrid inside a subgrid sizes the outermost grid's tracks" {
    const parent: Template = .{ .columns = trackList(&.{ .auto, .auto, .auto }), .justify_content = .start };
    const inner: Subgrid = .{ .columns = true, .count = 1 };
    const outer: Subgrid = .{ .columns = true, .count = 2 };
    const items = [_]Item{
        .{ .column = .lines(1, 4), .subgrid = &outer },
        .{ .column = .lines(2, 4), .subgrid = &inner },
        .{ .column = .at(1) },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(300), .max_content }, Boxes{ .contents = &.{ .{}, .{}, .{ .min = 70, .max = 70 } } });
    try expectTracks(&layout, .horizontal, &.{ 0, 70, 0 });
    try expectRect(&layout, 2, .{ .x = 0, .y = 0, .w = 70, .h = 0 });
}

test "§subgrid-gaps: the gap of a subgrid inside a subgrid differs from that of the grid that sizes the tracks" {
    const parent: Template = .{ .columns = trackList(&.{ .fixed(100), .fixed(100) }), .column_gap = .{ .fixed = 20 } };
    const wide: Subgrid = .{ .columns = true, .template = .{ .column_gap = .{ .fixed = 40 } }, .count = 3 };
    const inner: Subgrid = .{ .columns = true, .template = .{ .column_gap = .{ .fixed = 40 } }, .count = 2 };
    const items = [_]Item{
        .{ .column = .lines(1, 3), .subgrid = &wide },
        .{ .column = .lines(1, 3), .subgrid = &inner },
        .{ .column = .at(1) },
        .{ .column = .at(2) },
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(220), .max_content }, Boxes{ .contents = &.{ .{}, .{}, .{}, .{} } });
    try expectRect(&layout, 2, .{ .x = 0, .y = 0, .w = 90, .h = 0 });
    try expectRect(&layout, 3, .{ .x = 130, .y = 0, .w = 90, .h = 0 });
}

test "§subgrid-size-contribution: a subgrid sizes the tracks at its edges where it has no item" {
    const parent: Template = .{ .columns = trackList(&.{ .auto, .auto }), .justify_content = .start };
    const subgrid: Subgrid = .{ .columns = true, .insets = .{ .left = 30, .right = 10 }, .count = 1 };
    const items = [_]Item{ .{ .column = .lines(1, 3), .margin = .{ .right = .{ .fixed = 5 } }, .subgrid = &subgrid }, .{ .column = .at(1) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(300), .max_content }, Boxes{ .contents = &.{ .{}, .{ .min = 50, .max = 50 } } });
    // The first track holds the item past the padding before it, and the
    // last one the padding and the margin after it.
    try expectTracks(&layout, .horizontal, &.{ 80, 15 });
}

test "§subgrid-size-contribution: an item that a smaller gap reaches past its track leaves the padding at its edge to the subgrid" {
    const parent: Template = .{ .columns = trackList(&.{ .auto, .auto }), .column_gap = .{ .fixed = 60 }, .justify_content = .start };
    const subgrid: Subgrid = .{ .columns = true, .template = .{ .column_gap = .{ .fixed = 40 } }, .insets = .{ .left = 5, .right = 10 }, .count = 2 };
    const items = [_]Item{ .{ .column = .lines(1, 3), .subgrid = &subgrid }, .{ .column = .at(1) }, .{ .column = .at(2) } };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, .{ .definite(300), .max_content }, Boxes{ .contents = &.{ .{}, .{}, .{ .min = 100, .max = 100 } } });
    // Each item reaches 10 into the gap between the tracks. The first is
    // empty, and its padding alone keeps the first track 5 wide.
    try expectTracks(&layout, .horizontal, &.{ 5, 100 });
}

test "§min-size-auto: an item is no smaller than its border and padding, which size the tracks it spans" {
    const template: Template = .{ .columns = trackList(&.{ .fr(1), .fr(1) }), .justify_content = .start };
    const items = [_]Item{.{ .column = .lines(1, 3), .padding = .{ 60, 0 }, .is_scroll_container = true }};
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(20), .max_content }, Boxes{ .contents = &no_content });
    try expectTracks(&layout, .horizontal, &.{ 30, 30 });
    try expectRect(&layout, 0, .{ .x = 0, .y = 0, .w = 60, .h = 0 });
}

test "§algo-grow-tracks: tracks whose sum a maximum cuts keep the size they grew to" {
    const template: Template = .{ .rows = trackList(&.{ .minmax(.{ .fixed = 10 }, .{ .fixed = 60 }), .minmax(.{ .fixed = 10 }, .{ .fixed = 60 }) }) };
    const items = [_]Item{.{ .row = .at(1) }};
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    for ([_]bool{ false, true }, [_]f32{ 40, 60 }) |is_cut, height| {
        var down: Space = .definite(80);
        down.is_cut = is_cut;
        _ = try layout.layOut(testing.allocator, &template, &items, .{ .definite(100), down }, Boxes{ .contents = &no_content });
        try expectTracks(&layout, .vertical, &.{ height, height });
    }
}

test "§subgrids: cards whose sections line up across the row" {
    // Two cards, each a subgrid of the parent's two rows, with a header and
    // a body of different heights: the headers share the first row.
    const parent: Template = .{ .columns = trackList(&.{ .fixed(100), .fixed(100) }), .rows = trackList(&.{ .auto, .auto }) };
    const card: Subgrid = .{ .rows = true, .count = 2 };
    const items = [_]Item{
        .{ .row = .span(2), .subgrid = &card },
        .{},
        .{},
        .{ .row = .span(2), .subgrid = &card },
        .{},
        .{},
    };
    var layout: Layout = .empty;
    defer layout.deinit(testing.allocator);
    _ = try layout.layOut(testing.allocator, &parent, &items, fitting, Words{ .counts = &.{ 0, 30, 10, 0, 10, 50 } });
    // Headers of three lines and one line, bodies of one line and five.
    try expectTracks(&layout, .vertical, &.{ 60, 100 });
    try expectRect(&layout, 1, .{ .x = 0, .y = 0, .w = 100, .h = 60 });
    try expectRect(&layout, 2, .{ .x = 0, .y = 60, .w = 100, .h = 100 });
    try expectRect(&layout, 4, .{ .x = 100, .y = 0, .w = 100, .h = 60 });
    try expectRect(&layout, 5, .{ .x = 100, .y = 60, .w = 100, .h = 100 });
}
