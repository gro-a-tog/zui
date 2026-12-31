//! What one element declares: how it sizes and arranges its children, and
//! what it paints. An options struct with its defaults in place, as
//! `std.json.ParseOptions` is.

const std = @import("std");
const geometry = @import("geometry.zig");
const timelines = @import("animation/timelines.zig");
const motion = @import("motion.zig");
const space = @import("space.zig");
const Tape = @import("Tape.zig");
const text = @import("text.zig");
const grid = @import("layout/grid.zig");
pub const paint = @import("style/paint.zig");
const deep = @import("style/deep.zig");
const Color = geometry.Color;

pub const BorderStyle = paint.BorderStyle;
pub const BorderStyles = paint.BorderStyles;
pub const BorderColors = paint.BorderColors;
pub const Outline = paint.Outline;
pub const Distance = paint.Distance;
pub const Stop = paint.Stop;
pub const Linear = paint.Linear;
pub const Radial = paint.Radial;
pub const Conic = paint.Conic;
pub const Background = paint.Background;
pub const Images = paint.Images;
pub const BorderImage = paint.BorderImage;
/// The basic shapes that `clip-path`, `offset-path` and `border-shape` name.
pub const shape = @import("style/shape.zig");
pub const Shape = shape.Shape;
pub const ClipPath = shape.ClipPath;
pub const Filter = paint.Filter;
pub const DropShadow = paint.DropShadow;
pub const Blend = paint.Blend;
pub const text_decoration = @import("style/text_decoration.zig");
pub const TextDecoration = text_decoration.TextDecoration;
pub const Calculation = @import("style/calculation.zig").Calculation;
pub const Calculations = @import("style/calculation.zig").Calculations;
pub const CalculatedSides = @import("style/calculation.zig").Sides;
pub const line_height = @import("style/line_height.zig");
pub const text_spacing = @import("style/text_spacing.zig");
pub const writing_mode = @import("style/writing_mode.zig");
pub const WritingMode = writing_mode.WritingMode;
pub const Writing = writing_mode.Writing;
/// How the content of a box breaks into columns, and how the box breaks.
pub const columns = @import("style/columns.zig");
/// The lines in the gaps of a grid, a flex container or columns.
pub const gap_rules = @import("style/gap_rules.zig");
pub const anchor = @import("style/anchor.zig");
/// Whether an element shows, as CSS's `visibility` says.
pub const Visibility = @import("visibility.zig").Visibility;
/// Whether the pointer finds an element, as CSS's `pointer-events` says.
pub const PointerEvents = @import("hit.zig").PointerEvents;
/// What a scroll container asks of the bars over it, as CSS's
/// `scrollbar-width` and `scrollbar-color` say.
pub const Scrollbar = @import("scrollbar.zig").Look;
/// How wide the bars over a scroll container are, as CSS's
/// `scrollbar-width` says.
pub const ScrollbarWidth = @import("scrollbar.zig").Width;
/// The room a scroll container keeps for its vertical bar, as CSS's
/// `scrollbar-gutter` says.
pub const ScrollbarGutter = @import("scrollbar.zig").Gutter;
pub const TextSpacing = text_spacing.TextSpacing;
pub const Emphasis = text_spacing.Emphasis;

/// How an element sizes along one axis.
pub const Sizing = union(enum) {
    /// As large as its content and padding, between `min` and `max`.
    fit: struct { min: f32 = 0, max: f32 = std.math.inf(f32) },
    /// Along its parent's direction, a share of the parent's free space by
    /// weight. Across it, the whole of the parent's content box, which
    /// larger content runs past.
    grow: f32,
    /// A length in logical pixels.
    fixed: f32,
    /// A fraction of the parent's content box, from 0 to 1. It counts as
    /// the content's size in what the parent fits, and where a flexbox or
    /// a sheet lays the element out, a share of a height that nothing makes
    /// definite is that size too, as in CSS.
    percent: f32,
    /// Its min-content size: the least its content and padding can take
    /// without the content running out, as css-sizing-3 §2.1 defines it,
    /// and down the vertical axis what its content takes. Its parent
    /// neither grows nor stretches it.
    min_content,
    /// Its max-content size: what its content and padding take with no
    /// line broken that need not be, and down the vertical axis what its
    /// content takes. Its parent neither grows nor stretches it.
    max_content,
    /// CSS's `fit-content(limit)` (css-sizing-3 §3.2): its max-content
    /// size, no larger than `limit` and no smaller than its min-content
    /// size. The limit is a length and a share of the parent's content
    /// box. An infinite length stands for the keyword `fit-content` alone,
    /// whose limit is the room its parent leaves it, which CSS 2.2 §10.3.5
    /// calls shrink-to-fit.
    fit_content: Distance,

    pub const auto: Sizing = .{ .fit = .{} };
    pub const fill: Sizing = .{ .grow = 1 };

    /// Its tags, as `std.meta.Tag` gives them. The sizes of content come
    /// last, from 4 on, so that `Box.hasRareLayout` finds one in either of two
    /// sizes with one test of their tags together.
    pub const Kind = std.meta.Tag(Sizing);
    comptime {
        std.safety.assert(@backingInt(Kind.min_content) == 4);
        std.safety.assert(@backingInt(Kind.max_content) == 5);
        std.safety.assert(@backingInt(Kind.fit_content) == 6);
    }
    /// CSS's `fit-content` with no limit of its own.
    pub const fit_content_stretch: Sizing = .{ .fit_content = .{ .px = std.math.inf(f32) } };

    /// Whether its content alone gives it its size, as css-sizing-3 §3.2
    /// calls the sizes `min-content`, `max-content` and `fit-content`.
    pub inline fn isIntrinsic(sizing: Sizing) bool {
        return switch (sizing) {
            .min_content, .max_content, .fit_content => true,
            .fit, .grow, .fixed, .percent => false,
        };
    }
};

/// What box an element makes and how it lays out its children: CSS's
/// `display`, from css-display-3. A box that declares a `grid` template is a
/// grid container under `flex`, `inline_flex`, `block` and `flow_root`
/// alike, so `inline-grid` is `inline_flex` with a template. The values
/// from `table` on are CSS 2.2 section 17.2's, which `layout/table.zig`
/// lays out.
///
/// The inline kinds (css-display-3 §2.1) matter inside a paragraph: there
/// `inline` makes an inline box, and `inline_block`, `inline_flex` and
/// `inline_table` an atomic inline whose inside is a flow root, a flex
/// container or a table, on the line by its baseline. The kinds of ruby
/// (css-ruby-1 §2.1) are inline boxes too, but for `ruby_text`, which
/// `layout/ruby.zig` places over or under its base. Anywhere else zui
/// has no inline formatting context to put them in, and lays each out as
/// the block-level box of the same inside, as css-display-3 §2.7
/// blockifies the children of a flex or a grid container.
pub const Display = enum(u5) {
    /// zui's default, which is not CSS's: a flex container, whose children
    /// are flex items, as rows and columns are.
    flex,
    /// An atomic inline inside a paragraph whose inside is a flex
    /// container: CSS's `inline-flex`, and with a grid template,
    /// `inline-grid`. Anywhere else it is a `flex`.
    inline_flex,
    /// An inline box around bases and the annotations that read them.
    ruby,
    /// A base of its own.
    ruby_base,
    /// An annotation, whose inside is a flow root.
    ruby_text,
    /// A row of bases.
    ruby_base_container,
    /// A row of annotations, or one that spans every base.
    ruby_text_container,
    /// A block container, whose children stack down its content box with
    /// their vertical margins collapsed, as CSS 2.2 sections 9.4.1 and
    /// 8.3.1 lay out a block formatting context. In such a container it is
    /// a block-level box: a `fit` width fills the content box, and `auto`
    /// margins center a narrower one. Its children's margins collapse with
    /// its own unless something starts a formatting context between them.
    block,
    /// A block container that starts a block formatting context of its own,
    /// so that no margin of its children collapses with its own: CSS's
    /// `flow-root`.
    flow_root,
    /// An inline box inside a paragraph, around the runs and boxes inside
    /// it: CSS's `inline`. Anywhere else it is a `block`.
    @"inline",
    /// An atomic inline inside a paragraph whose inside is a flow root:
    /// CSS's `inline-block`. Anywhere else it is a `flow_root`.
    inline_block,
    /// A cell of a table row: a block container that starts a block
    /// formatting context of its own, and spans `column_span` columns and
    /// `row_span` rows. It and the caption stand between the other block
    /// containers and the other parts of a table, so that
    /// `isBlockContainer`, `isTablePart` and `isTableKind` are one compare
    /// each.
    table_cell,
    /// A block that goes above or below the table box, as `caption_side`
    /// says.
    table_caption,
    /// A group of rows: CSS's `table-row-group`.
    table_row_group,
    /// A group of rows that goes above the others, whichever place it has
    /// among them: CSS's `table-header-group`.
    table_header_group,
    /// A group of rows that goes below the others: CSS's
    /// `table-footer-group`.
    table_footer_group,
    /// A row of cells.
    table_row,
    /// A group of columns, which paints a background under them.
    table_column_group,
    /// A column, which gives its width and paints a background under its
    /// cells. Its children make no box.
    table_column,
    /// A block-level table: a table wrapper box around its captions and
    /// the table box, which holds the grid of its rows and columns.
    table,
    /// A table that is an atomic inline, which lays out as `table` does.
    inline_table,
    /// No box of its own: layout takes its children for its parent's, a
    /// flex or a grid container's included, and it paints no background,
    /// border, shadow or opacity and clips nothing. Selectors still see it.
    /// On the first element of a view it is `block`, as css-display-3
    /// makes it on the root. It and `none` come after the tables, so that
    /// `mayNeedCopy` is one compare.
    contents,
    /// No box for it or anything inside it: they take no space, paint
    /// nothing and take no pointer, and keep what they declared.
    none,

    /// Whether its children stack as blocks in a block formatting context
    /// that its parent's margins may reach.
    pub inline fn isBlock(display: Display) bool {
        return isBetween(display, .block, .inline_block);
    }

    /// Whether its children that are cells stand in one row: a row of a table,
    /// or a table or a group of rows, which CSS gives a row where it lacks one.
    pub fn holdsCells(display: Display) bool {
        return switch (display) {
            .table_row, .table_row_group, .table_header_group, .table_footer_group, .table, .inline_table => true,
            else => false,
        };
    }

    /// Whether it is a table or a part of one whose borders may collapse.
    pub fn mayCollapse(display: Display) bool {
        return display != .table_caption and isBetween(display, .table_cell, .inline_table);
    }

    /// Whether it is a block in flow whose margins may collapse with those
    /// of its parent and its children: a `block`, or an `inline` outside a
    /// paragraph, which lays out as one.
    pub inline fn isPlainBlock(display: Display) bool {
        return display == .block or display == .@"inline";
    }

    /// The `display` that a box whose content goes by `alignment` lays out
    /// as: a block container that aligns its content starts a block
    /// formatting context (css-align-3 §5.1.1).
    pub inline fn aligned(display: Display, alignment: AlignContent) Display {
        return if (alignment != .stretch and display == .block) .flow_root else display;
    }

    /// The `display` that a box which floats as `float` says lays out as: a
    /// part of a table is then a block (css-display-3 §2.7).
    pub inline fn floated(display: Display, float: Float) Display {
        return if (float != .none and display.isTablePart()) .block else display;
    }

    /// Whether it is a block container: its children stack as blocks,
    /// which a table cell's and a caption's do too (CSS 2.2 section 17.4),
    /// and an `inline` and an `inline_block` outside a paragraph.
    pub inline fn isBlockContainer(display: Display) bool {
        return isBetween(display, .block, .table_caption);
    }

    /// Whether inside a paragraph it is an atomic inline, which the line
    /// places whole by its baseline (css-display-3 §2.1, CSS 2.2 §10.8.1).
    pub inline fn isAtomicInline(display: Display) bool {
        return display == .inline_block or display == .inline_flex or display == .inline_table or display == .ruby_text;
    }

    /// Whether inside a paragraph it is an inline box, which its lines may
    /// split.
    pub inline fn isInlineBox(display: Display) bool {
        return switch (display) {
            .@"inline", .ruby, .ruby_base, .ruby_base_container, .ruby_text_container => true,
            else => false,
        };
    }

    /// Whether it is an inline kind that lays out as a block container
    /// outside a paragraph.
    pub inline fn isInlineContainer(display: Display) bool {
        return display.isInlineBox() or display == .inline_block or display == .ruby_text;
    }

    /// Whether layout stacks its children as blocks where no table places
    /// them: a block container, an `inline` and an `inline_block` outside a
    /// paragraph, or a part of a table, which css-display-3 §2.7 makes a
    /// block where its parent is a flex or a grid container.
    pub inline fn isBlockOrPart(display: Display) bool {
        // Not `isBetween`, which costs `flexMain` in `layout.zig` more.
        const set: std.EnumSet(Display) = comptime .initMany(&.{
            .block,           .flow_root,          .@"inline",          .inline_block, .table_cell,         .table_caption,
            .table_row_group, .table_header_group, .table_footer_group, .table_row,    .table_column_group, .table_column,
        });
        return set.contains(display);
    }

    /// Whether it makes a table: a box whose children `layout/table.zig`
    /// lays out.
    pub inline fn isTable(display: Display) bool {
        return display == .table or display == .inline_table;
    }

    /// Whether it is one of the boxes inside a table, which CSS 2.2 section
    /// 17.2.1 wraps in the boxes it lacks where its parent is not the box
    /// it belongs in.
    pub inline fn isTablePart(display: Display) bool {
        return isBetween(display, .table_cell, .table_column);
    }

    /// Whether it is a table or one of the boxes inside one.
    pub inline fn isTableKind(display: Display) bool {
        return isBetween(display, .table_cell, .inline_table);
    }

    /// Whether layout may run on a copy of a tape that declares it: it makes
    /// no box of its own, or it is of a table, around whose parts CSS may
    /// make a box.
    pub inline fn mayNeedCopy(display: Display) bool {
        return @backingInt(display) >= @backingInt(Display.table_cell);
    }

    /// Whether it is `first`, `last` or one declared between them.
    inline fn isBetween(display: Display, comptime first: Display, comptime last: Display) bool {
        return @backingInt(display) -% @backingInt(first) <= @backingInt(last) - @backingInt(first);
    }

    /// Whether it is a group of rows of one of the three kinds.
    pub inline fn isRowGroup(display: Display) bool {
        return display == .table_row_group or display == .table_header_group or display == .table_footer_group;
    }
};

/// Which algorithm sizes a table's columns: CSS's `table-layout`, from CSS
/// 2.2 section 17.5.2. `auto` reads every cell's content, and `fixed` reads
/// the columns and the first row alone, once the table has a width.
pub const TableLayout = enum(u1) { auto, fixed };

/// Which border model a table draws its cells' borders by: CSS's
/// `border-collapse`, from CSS 2.2 section 17.6. In `separate`, each cell
/// keeps its own border, `border_spacing` apart. In `collapse`, cells that
/// meet share one border, which the rules of section 17.6.2.1 choose.
pub const BorderCollapse = enum(u1) { separate, collapse };

/// The space between the borders of two cells that meet, and between the
/// outer cells and the table's padding edge, in the separated model: CSS's
/// `border-spacing`, in logical pixels.
pub const BorderSpacing = struct {
    horizontal: f32 = 0,
    vertical: f32 = 0,

    /// The same space both ways.
    pub fn all(length: f32) BorderSpacing {
        return .{ .horizontal = length, .vertical = length };
    }
};

/// Where a table cell's content sits in the rows the cell spans: CSS's
/// `vertical-align` on a cell (CSS 2.2 section 17.5.3). `baseline` lines the
/// baseline of its first line up with those of the other cells of its first
/// row that align so, and the others put the content at the top, the
/// middle or the bottom of the room it leaves.
pub const VerticalAlign = enum(u2) { baseline, top, middle, bottom };

/// Which side of the table box a caption goes: CSS's `caption-side`.
pub const CaptionSide = enum(u1) { top, bottom };

/// Whether a cell with no content paints its background and borders in the
/// separated model: CSS's `empty-cells`.
pub const EmptyCells = enum(u1) { show, hide };

/// Which side of its containing block an element moves to, out of the flow
/// of the blocks and lines around it: CSS's `float`, from CSS 2.2 section
/// 9.5. Only a child of a block container floats, and the paragraphs after
/// it in its block formatting context wrap their lines around it. A float
/// starts a block formatting context of its own.
pub const Float = enum(u2) { none, left, right };

/// Which floats before an element it goes below: CSS's `clear`, from CSS 2.2
/// section 9.5.2. On a block among blocks, its top border edge moves below
/// the bottom margin edge of each such float of its block formatting
/// context, and on a float, its top does.
pub const Clear = enum(u2) {
    none,
    left,
    right,
    both,

    /// Whether it clears floats on `side`.
    pub fn isClearing(clear: Clear, side: Float) bool {
        return switch (side) {
            .none => false,
            .left => clear == .left or clear == .both,
            .right => clear == .right or clear == .both,
        };
    }
};

/// The axis an element's children follow.
pub const Direction = enum(u1) { column, row };

/// Where children go along the direction when free space is left over:
/// CSS's `justify-content`. `start` is the start of the direction, which
/// `reverse` turns around, as CSS's `flex-start` is.
///
/// Children that do not fit go from where the text starts, as CSS's `safe`
/// keyword has it, so that a scroll reaches all of them. `start` keeps them
/// at its own start, and an alignment that ends in `unsafe` lets them run
/// past either edge, as CSS's `center` and `end` do.
pub const AlignMain = enum(u5) {
    start,
    center,
    end,
    /// The free space goes between children, and a lone child starts at
    /// the start.
    space_between,
    /// Each child gets the same space on both its sides, so the space at
    /// either end is half of that between two children.
    space_around,
    /// The space at either end and between any two children is the same.
    space_evenly,
    center_unsafe,
    end_unsafe,
    /// `start` for children that fit.
    start_safe,
    /// CSS's `start`: where the text or the blocks start, which `reverse`
    /// does not turn around.
    flow_start,
    flow_end,
    flow_end_unsafe,
    /// The left edge of a row, and `flow_start` in a column.
    left,
    left_unsafe,
    right,
    right_unsafe,

    /// Whether it takes more than the direction of its container to
    /// resolve, which only an element with a rare layout does.
    pub fn isRare(alignment: AlignMain) bool {
        return @backingInt(alignment) >= @backingInt(AlignMain.center_unsafe);
    }
};

/// Where a child goes across the direction: CSS's `align-items`. `stretch`
/// gives a child that fits its content the whole of its line, and never
/// makes it smaller than its content. `unsafe` is as `AlignMain` says. CSS's
/// own `stretch` is `fill`.
pub const AlignCross = enum(u5) {
    // Less than a byte wide, since LLVM extends a whole byte twice where
    // the loop over the children of a row switches on it.
    start,
    center,
    end,
    stretch,
    center_unsafe,
    end_unsafe,
    /// As `stretch`, and in a line smaller than the child's content the child
    /// is as small as the line.
    fill,
    /// The first baselines of the children that ask for it line up. Only a
    /// row has baselines across it, so in a column this is `self_start`.
    baseline,
    /// The last baselines line up, and the children go to the end of the
    /// line.
    last_baseline,
    /// `start` for a child that fits.
    start_safe,
    /// CSS's `start`: where the text or the blocks start, which
    /// `wrap_reverse` does not turn around.
    flow_start,
    flow_end,
    flow_end_unsafe,
    /// Where the child's own text starts.
    self_start,
    self_start_unsafe,
    self_end,
    self_end_unsafe,

    /// Whether only an element with a rare layout resolves it.
    pub fn isRare(alignment: AlignCross) bool {
        return @backingInt(alignment) >= @backingInt(AlignCross.center_unsafe);
    }

    /// Whether the child lines up with others by a baseline.
    pub inline fn isBaseline(alignment: AlignCross) bool {
        comptime std.safety.assert(@backingInt(AlignCross.last_baseline) == @backingInt(AlignCross.baseline) + 1);
        return @backingInt(alignment) -% @backingInt(AlignCross.baseline) <= 1;
    }

    /// Whether a child that fits its content takes the whole of its line.
    pub inline fn isStretch(alignment: AlignCross) bool {
        return alignment == .stretch or alignment == .fill;
    }
};

/// Where one child goes across the direction, over its parent's
/// `align_cross`: CSS's `align-self`.
pub const AlignSelf = enum(u5) {
    /// As its parent's `align_cross` says.
    auto,
    start,
    center,
    end,
    stretch,
    center_unsafe,
    end_unsafe,
    fill,
    baseline,
    last_baseline,
    start_safe,
    flow_start,
    flow_end,
    flow_end_unsafe,
    self_start,
    self_start_unsafe,
    self_end,
    self_end_unsafe,

    /// Whether the child takes the whole of its line whatever its parent says.
    pub inline fn isStretch(alignment: AlignSelf) bool {
        return alignment == .stretch or alignment == .fill;
    }

    /// The `align_cross` of a child of a container whose own is `outer`.
    pub inline fn over(alignment: AlignSelf, outer: AlignCross) AlignCross {
        comptime for (@typeInfo(AlignCross).@"enum".field_names) |name| {
            std.safety.assert(@backingInt(@field(AlignSelf, name)) == @backingInt(@field(AlignCross, name)) + 1);
        };
        return if (alignment == .auto) outer else @fromBackingInt(@backingInt(alignment) - 1);
    }

    /// The `align-self` that a child of a container whose own is `outer` says
    /// the same with, and none leaves to it.
    pub fn within(alignment: AlignSelf, outer: AlignCross) AlignSelf {
        return @fromBackingInt(@backingInt(alignment.over(outer)) + 1);
    }
};

/// Where the lines of a container that wraps go across the direction when
/// free space is left over: CSS's `align-content`. A container with one
/// line, or that does not wrap, gives the line the whole of its content box.
/// `unsafe` is as `AlignMain` says. It moves all of the content of a block
/// container down as one box, which any but `stretch` makes a `flow_root`,
/// and so the lines of a text and of a paragraph.
pub const AlignContent = enum(u5) {
    start,
    center,
    end,
    space_between,
    space_around,
    space_evenly,
    /// The free space goes to the lines in equal shares.
    stretch,
    center_unsafe,
    end_unsafe,
    /// `start` for lines that fit.
    start_safe,
    /// CSS's `start`, which `wrap_reverse` does not turn around.
    flow_start,
    flow_end,
    flow_end_unsafe,
    /// CSS's `center` with neither `safe` nor `unsafe`, which lines take as
    /// `unsafe` and a block container as `safe`.
    center_auto,
    end_auto,
    flow_end_auto,
};

/// Whether children that do not fit along the direction start a new line:
/// CSS's `flex-wrap`. The second bit says that the lines follow each other
/// from the end across the direction, and the third that the children are
/// spread over them, so that each leaves alike as much room (css-flexbox-2
/// §9.3.1).
pub const FlexWrap = enum(u3) {
    /// Every child stays on one line.
    nowrap = 0b000,
    /// Each line takes as many children as fit, and the lines follow each
    /// other from the start across the direction.
    wrap = 0b001,
    wrap_reverse = 0b011,
    balance = 0b101,
    balance_reverse = 0b111,

    /// Whether the lines follow each other from the end.
    pub inline fn isReversed(wrap: FlexWrap) bool {
        return @backingInt(wrap) & 0b010 != 0;
    }

    pub inline fn isBalanced(wrap: FlexWrap) bool {
        return @backingInt(wrap) & 0b100 != 0;
    }
};

/// What a fixed or percent size, a minimum and a maximum measure: CSS's
/// `box-sizing`.
pub const BoxSizing = enum(u1) {
    /// The border and the padding are inside the size.
    border_box,
    /// The border and the padding come on top of the size.
    content_box,
};

/// A length that may be a fraction of the parent's, or that layout settles.
pub const Length = union(enum) {
    /// What each field that takes a `Length` says.
    auto,
    /// In logical pixels.
    fixed: f32,
    /// A fraction of the parent's content box along the same axis, from 0
    /// to 1. A margin's is of the width, along both axes, as CSS has it.
    percent: f32,
    /// For a minimum or a maximum alone: the element's min-content size,
    /// as `Sizing.min_content` is. A margin or an inset never holds it.
    min_content,
    /// For a minimum or a maximum alone: its max-content size.
    max_content,
    /// For a minimum or a maximum alone: its size under `fit-content`,
    /// whose limit is the room its parent leaves it.
    fit_content,

    pub const zero: Length = .{ .fixed = 0 };

    /// Whether it is a length of zero, fixed or percent.
    pub inline fn isZero(length: Length) bool {
        return switch (length) {
            .auto, .min_content, .max_content, .fit_content => false,
            .fixed, .percent => |value| value == 0,
        };
    }

    /// Whether it is a length under zero, fixed or percent.
    pub inline fn isNegative(length: Length) bool {
        return switch (length) {
            .auto, .min_content, .max_content, .fit_content => false,
            .fixed, .percent => |value| value < 0,
        };
    }
};

/// A length of a field whose own type holds a length or a percentage, and
/// what a percentage adds, as css-values-4 §10.9 keeps a mixed
/// `calc(50% - 20px)` as both: a `percent` of `T` here, with an `offset`
/// of -20. A style sheet's value comes in as one, and its field and the
/// group `Lengths` take the two parts apart.
pub fn Mixed(comptime T: type) type {
    return struct {
        length: T,
        /// The logical pixels that a `percent` adds to its fraction. Any
        /// other length ignores it.
        offset: f32 = 0,
        /// What gives the length in place of the two, or null. The length
        /// is then 0 percent, and the offset `Calculation.placeholder`, or
        /// for a margin or an inset `Calculation.unresolved`.
        calculation: ?*const Calculation = null,

        const Self = @This();

        pub fn calculated(calculation: *const Calculation) Self {
            return .{ .length = .{ .percent = 0 }, .offset = Calculation.placeholder, .calculation = calculation };
        }

        /// A side of a margin or an inset that `calculation` gives.
        pub fn calculatedSide(calculation: *const Calculation) Self {
            return .{ .length = .{ .percent = 0 }, .offset = calculation.unresolved(), .calculation = calculation };
        }

        /// The size of content `length` as `calculation` makes it.
        pub fn calculatedOf(length: T, calculation: *const Calculation) Self {
            return .{ .length = length, .offset = Calculation.placeholder, .calculation = calculation };
        }
    };
}

/// What an element's lengths hold past their own fields: the length each
/// percentage adds, as css-values-4 §10.9 keeps `calc(50% - 20px)` as a
/// length and a percentage that layout adds once it knows the box, and the
/// share of the padding that is a percentage. Few elements declare any, so
/// a box holds it out of line, behind `Box.lengths`.
///
/// Each offset adds to a field that is a `percent` and to nothing else, and
/// a sum is never below zero where the field's own length cannot be.
pub const Lengths = struct {
    /// What a `percent` width and height add.
    width: f32 = 0,
    height: f32 = 0,
    /// What each side of a `percent` margin adds.
    margin: geometry.Edges = .{},
    /// What each `percent` inset adds.
    inset: geometry.Edges = .{},
    /// What a `percent` minimum or maximum adds.
    min_width: f32 = 0,
    max_width: f32 = 0,
    min_height: f32 = 0,
    max_height: f32 = 0,
    /// What a `percent` flex basis adds.
    basis: f32 = 0,
    /// What a calculation of the gap along the direction comes to, which
    /// layout writes into its own copy.
    gap: f32 = 0,
    /// The share of the containing block's width that each side of the
    /// padding adds to its length in `Box.padding`, along both axes, as CSS
    /// 2.2 §8.4 resolves a percentage of padding. Layout resolves it once
    /// its parent's width is final, and while it measures content, as
    /// WebKit does, it adds nothing. The share of a side with a calculation
    /// is `Calculation.placeholder`.
    padding: geometry.Edges = .{},
    /// What gives `transform_origin` and `perspective_origin` in place of
    /// their shares where a length or a function is part of it, or null.
    transform_origin: ?*const paint.AnyPosition = null,
    perspective_origin: ?*const paint.AnyPosition = null,
    /// Whether `aspect_ratio` came with `auto`, as `aspect-ratio: auto 2/1`
    /// declares it: the ratio is then of the content box, whatever
    /// `box_sizing` says, and a picture's own ratio wins over it
    /// (css-sizing-4 §5.1).
    is_ratio_auto: bool = false,
    /// Whether the width is a picture's natural one, which a height, or a
    /// limit of it, that layout resolves takes along by the aspect ratio
    /// (CSS 2.2 §10.3.2 and §10.4).
    is_width_natural: bool = false,
    /// Whether the height, or a limit of it, of a picture that a sheet sizes
    /// is a share of its containing block's, which is none where that block's
    /// is not definite (CSS 2.2 §10.5).
    is_height_share: bool = false,
    /// Whether the box is a picture that a sheet sizes, whose natural size
    /// `contained` holds.
    is_replaced: bool = false,
    /// Whether the width and the height were written as `calc-size()`,
    /// which moves between a size of content and a length whatever
    /// `interpolate-size` says (css-sizing-4 §7.2).
    is_width_calc_size: bool = false,
    is_height_calc_size: bool = false,
    /// Whether the width and the height of `contained` came with `auto`.
    is_contained_width_auto: bool = false,
    is_contained_height_auto: bool = false,
    /// What gives a size or a side in place of its percentage and what that
    /// adds.
    calculations: Calculations = .{},
    /// What the content of a box counts for along an axis whose size is
    /// contained.
    contained: IntrinsicSize = .{},
    /// The columns the box lays its content out in, and what it asks of the
    /// breaks around and inside it.
    columns: columns.Columns = .{},
    /// Where a clip of the element that does not scroll cuts.
    clip_margin: ClipMargin = .{},
    /// What the lines beside the box wrap around where it floats, or null for
    /// its margin box. What it points at outlives the element.
    float_shape: ?*const FloatShape = null,
    /// The lines in the gaps of a grid, a flex container or columns, or null
    /// where none shows. What it points at outlives the element.
    gap_rules: ?*const gap_rules.Rules = null,

    /// Whether any side of the padding has a share. Not inline, since
    /// `Tape.RareLayout.init` calls it from `Ui.open`, and each inline call
    /// there spends a branch of the compile-time quota of the body that
    /// opens the element.
    pub fn hasPaddingShare(lengths: *const Lengths) bool {
        return !std.meta.eql(lengths.padding, geometry.Edges{});
    }

    /// What each side of a `percent` margin adds in a containing block
    /// `width` wide.
    pub fn marginIn(lengths: *const Lengths, width: f32) geometry.Edges {
        const sides = &lengths.calculations.margin;
        return if (sides.isAny()) sides.resolve(lengths.margin, .{ .w = width, .h = width }) else lengths.margin;
    }

    /// What each `percent` inset adds in a containing block of `size`.
    pub fn insetIn(lengths: *const Lengths, size: geometry.Size) geometry.Edges {
        const sides = &lengths.calculations.inset;
        return if (sides.isAny()) sides.resolve(lengths.inset, size) else lengths.inset;
    }

    /// What the shares of the padding add to its lengths in a containing
    /// block `width` wide.
    pub fn paddingIn(lengths: *const Lengths, width: f32) geometry.Edges {
        const shares = lengths.padding;
        const added: geometry.Edges = .{ .top = shares.top * width, .right = shares.right * width, .bottom = shares.bottom * width, .left = shares.left * width };
        return if (lengths.calculations.padding.isAny()) lengths.calculatedPadding(added, width) else added;
    }

    /// `added` with each side of the padding that has a calculation at what
    /// it adds to the length that the padding holds for it, which it has
    /// where a percentage is of nothing.
    noinline fn calculatedPadding(lengths: *const Lengths, added: geometry.Edges, width: f32) geometry.Edges {
        var result = added;
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            if (@field(lengths.calculations.padding, side)) |calculation| {
                @field(result, side) = @max(calculation.resolve(width, 0), 0) - @max(calculation.resolve(0, 0), 0);
            }
        }
        return result;
    }

    /// `ratio`, the aspect ratio beside these lengths, as a rare layout
    /// record holds it: `Tape.RareLayout.calculated_ratio` where there is
    /// none and a calculation is over a size of content.
    pub fn markRatio(lengths: *const Lengths, ratio: f32) f32 {
        return if (ratio == 0 and lengths.calculations.areMeasured()) Tape.RareLayout.calculated_ratio else ratio;
    }

    /// Whether an origin of a transform or of a perspective is more than a share.
    pub fn hasOrigin(lengths: *const Lengths) bool {
        return lengths.transform_origin != null or lengths.perspective_origin != null;
    }

    /// Whether `partial`, a class whose fields hold no sum, leaves each
    /// sum of `lengths` in place: it sets no field whose sum `lengths`
    /// holds. A merge at run time keeps no new group, so a class that
    /// sets such a field takes the whole group away.
    pub fn isLeftBy(lengths: *const Lengths, partial: Partial(Box)) bool {
        const none: geometry.Edges = .{};
        if ((lengths.width != 0 or lengths.is_width_calc_size) and partial.width != null) return false;
        if ((lengths.height != 0 or lengths.is_height_calc_size) and partial.height != null) return false;
        // A side with a calculation adds a length too, never 0.
        if (!std.meta.eql(lengths.margin, none) and partial.margin != null) return false;
        if (!std.meta.eql(lengths.inset, none) and partial.inset != null) return false;
        if (!std.meta.eql(lengths.padding, none) and partial.padding != null) return false;
        if (lengths.min_width != 0 and partial.min_width != null) return false;
        if (lengths.max_width != 0 and partial.max_width != null) return false;
        if (lengths.min_height != 0 and partial.min_height != null) return false;
        if (lengths.max_height != 0 and partial.max_height != null) return false;
        if (lengths.basis != 0 and partial.flex != null) return false;
        if ((lengths.calculations.row_gap != null or lengths.calculations.column_gap != null) and (partial.gap != null or partial.line_gap != null)) return false;
        if (lengths.transform_origin != null and partial.transform_origin != null) return false;
        if (lengths.perspective_origin != null and partial.perspective_origin != null) return false;
        if (lengths.is_ratio_auto and partial.aspect_ratio != null) return false;
        return true;
    }
};

/// The explicit intrinsic inner size of a box, which `contain-intrinsic-size`
/// gives it, or null for none (css-sizing-4 §5).
pub const IntrinsicSize = struct {
    w: ?f32 = null,
    h: ?f32 = null,

    /// One of the two, as one declaration gives it.
    pub const Extent = union(enum) {
        none,
        length: f32,
        /// `none` or a length after `auto`, for the size remembered from when the
        /// content was not skipped, which zui never skips.
        auto_none,
        auto: f32,

        pub fn of(length: ?f32, is_auto: bool) Extent {
            const given = length orelse return if (is_auto) .auto_none else .none;
            return if (is_auto) .{ .auto = given } else .{ .length = given };
        }

        pub fn asLength(extent: Extent) ?f32 {
            return switch (extent) {
                .none, .auto_none => null,
                .length, .auto => |length| length,
            };
        }

        pub fn isAuto(extent: Extent) bool {
            return extent == .auto or extent == .auto_none;
        }
    };
};

/// Where each side of a box that clips and does not scroll cuts what is
/// inside it (css-overflow-4 §overflow-clip-margin).
pub const ClipMargin = struct {
    top: Side = .{},
    right: Side = .{},
    bottom: Side = .{},
    left: Side = .{},

    /// `length` out from the edge `box` of the element.
    pub const Side = struct {
        box: enum(u8) { padding, content, border } = .padding,
        length: f32 = 0,
    };

    /// Whether a side cuts elsewhere than at the padding edge.
    pub fn isSet(margin: *const ClipMargin) bool {
        return !std.meta.eql(margin.*, ClipMargin{});
    }
};

/// The space around an element's edge that its parent keeps clear of its
/// siblings: CSS's `margin`. A margin may be negative. An `auto` margin
/// takes what free space is left, in equal shares with the others.
pub const Margin = struct {
    top: Length = .zero,
    right: Length = .zero,
    bottom: Length = .zero,
    left: Length = .zero,

    /// The same length on every side.
    pub fn all(length: f32) Margin {
        return .{ .top = .{ .fixed = length }, .right = .{ .fixed = length }, .bottom = .{ .fixed = length }, .left = .{ .fixed = length } };
    }

    /// One length for the left and right sides, and one for the top and
    /// bottom.
    pub fn symmetric(horizontal: f32, vertical: f32) Margin {
        return .{ .top = .{ .fixed = vertical }, .right = .{ .fixed = horizontal }, .bottom = .{ .fixed = vertical }, .left = .{ .fixed = horizontal } };
    }

    /// Margins that take every bit of free space, which centers the element
    /// along both axes.
    pub const auto: Margin = .{ .top = .auto, .right = .auto, .bottom = .auto, .left = .auto };

    /// Whether every side is zero.
    pub inline fn isZero(margin: Margin) bool {
        return margin.top.isZero() and margin.right.isZero() and margin.bottom.isZero() and margin.left.isZero();
    }

    /// Whether the top or the bottom is negative, which puts the box over
    /// what is above it, or what is below over the box.
    pub inline fn mayOverlap(margin: Margin) bool {
        return margin.top.isNegative() or margin.bottom.isNegative();
    }
};

/// How an element is placed: CSS's `position`, from css-position-3. Every
/// kind but `static` makes the element positioned, which paints it over the
/// elements in flow around it and makes it the containing block of the
/// absolutely positioned elements inside it.
pub const Position = union(enum) {
    /// In flow, where its parent's layout puts it. Its insets do nothing.
    static,
    /// In flow, and then moved by its insets, which lay nothing else out
    /// again: css-position-3 section 3.1.
    relative,
    /// Out of flow, so its parent lays out as though it were not there, and
    /// placed by its insets against its containing block, the padding box
    /// of the nearest positioned element around it: section 3.2. Along an
    /// axis where both insets are `auto`, it stays where it would be in
    /// flow, its static position. Where nothing in its view is positioned
    /// around it, the containing block is the view's slot.
    absolute,
    /// As `absolute`, against the window, and no scroll moves it.
    fixed,
    /// In flow, and moved by a scroll no further than its insets let it
    /// leave the scroll container's edge, while it stays inside its
    /// parent's content box: section 3.4. A scroll moves it with no body
    /// run, no layout and no paint.
    sticky,
    /// Out of flow, and placed beside another element of the same body
    /// once layout has placed that one, as css-anchor-position-1 places an
    /// element against its anchor. It draws in the top layer: above every
    /// view, with what is inside it, in the order such elements were first
    /// declared, and the pointer reaches it before anything else. Its
    /// insets do nothing, and no clip around it cuts it.
    anchored: Anchor,

    /// Whether its parent lays out as though it were not there.
    pub inline fn isOutOfFlow(position: Position) bool {
        return position == .absolute or position == .fixed or position == .anchored;
    }
};

/// What an anchored element is placed against, and how: on `side` of the
/// element `to` names, `gap` away from it, lined up with it by `alignment`.
/// When it would leave the window there, it takes the first of its `fallbacks`
/// that keeps it inside, and when none does, it keeps the side it names. A sheet
/// that gives it an area, `anchor()` in an inset or another property of
/// css-anchor-position-1 places it instead, with `to` for its implicit anchor
/// and the window for its containing block.
pub const Anchor = struct {
    /// The element it is placed against, which the same body declared
    /// before it. Any other node places it against its parent.
    to: Tape.Node,
    side: Side = .bottom,
    alignment: Alignment = .start,
    /// The space between it and the anchor, in logical pixels.
    gap: f32 = 0,
    /// Whether it stands against the window as a `fixed` element does,
    /// sized and placed by its insets and margins and not beside its
    /// anchor, as an element of the top layer whose position is `fixed`
    /// stands (css-position-4 §2): a modal dialog and its `::backdrop`.
    /// Where it leaves its insets, margins and sizes as they come, it
    /// takes the user agent's look of a modal dialog (HTML §15.3.4), as
    /// `layout.position.topInset` and its kin give it.
    is_fixed: bool = false,

    /// What it tries in turn where it does not fit: the other side, the other
    /// alignment, then both.
    pub fn fallbacks(anchored: Anchor) [3]anchor.Flips {
        const over: anchor.Flip, const along: anchor.Flip = switch (anchored.side) {
            .top, .bottom => .{ .block, .@"inline" },
            .left, .right => .{ .@"inline", .block },
        };
        return .{ .of(&.{over}), .of(&.{along}), .of(&.{ over, along }) };
    }

    /// The part of the grid around the anchor that it stands in.
    pub fn area(anchored: Anchor) anchor.Area {
        const along: anchor.Area.Tracks = .{ .by = .physical, .span = switch (anchored.alignment) {
            .start => .to_end,
            .center => .all,
            .end => .to_start,
        } };
        const over: anchor.Area.Tracks = .{ .by = .physical, .span = switch (anchored.side) {
            .top, .left => .start,
            .bottom, .right => .end,
        } };
        return switch (anchored.side) {
            .top, .bottom => .{ .across = along, .down = over },
            .left, .right => .{ .across = over, .down = along },
        };
    }

    /// It turned by `flips`, each of `block` or `inline`.
    pub fn flipped(anchored: Anchor, flips: anchor.Flips) Anchor {
        var made = anchored;
        for (flips.items) |flip| {
            const is_down = (flip orelse break) == .block;
            const is_vertical = anchored.side == .top or anchored.side == .bottom;
            if (is_down == is_vertical) made.side = made.side.opposite() else made.alignment = made.alignment.opposite();
        }
        return made;
    }

    /// Which edge of the anchor it stands against.
    pub const Side = enum(u2) {
        top,
        right,
        bottom,
        left,

        /// The edge across from this one.
        pub fn opposite(side: Side) Side {
            return switch (side) {
                .top => .bottom,
                .right => .left,
                .bottom => .top,
                .left => .right,
            };
        }
    };

    /// How it lines up with the anchor along that edge: by their leading
    /// edges, their centers, or their trailing edges.
    pub const Alignment = enum(u2) {
        start,
        center,
        end,

        /// The alignment from the other end.
        pub fn opposite(alignment: Alignment) Alignment {
            return switch (alignment) {
                .start => .end,
                .center => .center,
                .end => .start,
            };
        }
    };
};

/// What ends an anchored element besides the action `dismiss` while the
/// focus is inside it, which `Ui.wasDismissed` reports.
pub const Dismiss = enum(u1) {
    /// Nothing else.
    none,
    /// A press of any pointer button that hits neither it nor anything
    /// inside it, as HTML's light dismiss asks of a popover. The press then
    /// reaches nothing under it, but one of the right button still asks for a
    /// menu there.
    outside_press,
};

/// How far a positioned element's edges stand inside its containing
/// block's: CSS's `top`, `right`, `bottom` and `left`. A percent is of the
/// containing block's height for `top` and `bottom` and of its width for the
/// other two. `auto` leaves the element where `Position` says.
pub const Inset = struct {
    top: Length = .auto,
    right: Length = .auto,
    bottom: Length = .auto,
    left: Length = .auto,

    /// The same length on every side.
    pub fn all(length: f32) Inset {
        return .{ .top = .{ .fixed = length }, .right = .{ .fixed = length }, .bottom = .{ .fixed = length }, .left = .{ .fixed = length } };
    }

    /// Every edge on its containing block's: CSS's `inset: 0`.
    pub const zero: Inset = .all(0);
};

/// What a child starts from along its parent's direction before it grows or
/// shrinks: CSS's `flex-basis`.
pub const Basis = union(enum) {
    /// The child's size along the direction, as `width` or `height` gives
    /// it, and its content where that is `fit`. A child that grows starts
    /// from nothing.
    auto,
    /// Its content, whatever its size says.
    content,
    /// In logical pixels.
    fixed: f32,
    /// A fraction of the parent's content box, from 0 to 1.
    percent: f32,
    /// Its min-content size, max-content size or fit-content size along
    /// the direction, as css-flexbox-1 §7.2 takes a `<'width'>` for a
    /// basis.
    min_content,
    max_content,
    fit_content,
};

/// How a child grows into free space along its parent's direction and
/// shrinks when there is too little: CSS's `flex` shorthand. A child grows
/// and shrinks by these weights from its `basis`, between its minimum and
/// its maximum.
pub const Flex = struct {
    /// Its share of the free space by weight.
    grow: f32 = 0,
    /// How much of the space that is missing it gives up, by weight times
    /// its basis.
    shrink: f32 = 0,
    basis: Basis = .auto,

    /// CSS's `flex: auto`: grows and shrinks from its size.
    pub const auto: Flex = .{ .grow = 1, .shrink = 1 };
    /// CSS's initial `flex`: shrinks from its size and does not grow.
    pub const initial: Flex = .{ .shrink = 1 };

    /// CSS's `flex: <weight>`: grows and shrinks from nothing, or from its
    /// content where its parent's size is what its children make it.
    pub fn weight(grow: f32) Flex {
        return .{ .grow = grow, .shrink = 1, .basis = .{ .percent = 0 } };
    }
};

/// The axes along which a scroll container moves its children.
pub const Scroll = enum(u2) {
    none,
    vertical,
    horizontal,
    both,

    /// Whether it moves its children up and down.
    pub inline fn isVertical(scroll: Scroll) bool {
        return (@backingInt(scroll) & @backingInt(Scroll.vertical)) != 0;
    }

    /// Whether it moves its children left and right.
    pub inline fn isHorizontal(scroll: Scroll) bool {
        return (@backingInt(scroll) & @backingInt(Scroll.horizontal)) != 0;
    }

    /// The axes of either.
    pub fn with(scroll: Scroll, other: Scroll) Scroll {
        return @fromBackingInt(@backingInt(scroll) | @backingInt(other));
    }

    /// The axes of `scroll` that `other` lacks.
    pub fn without(scroll: Scroll, other: Scroll) Scroll {
        return @fromBackingInt(@backingInt(scroll) & ~@backingInt(other));
    }
};

/// A border is painted inside the element's edge, and takes layout space
/// between that edge and the padding, as CSS lays a border out.
pub const Border = struct {
    widths: geometry.Edges = .{},
    color: Color = .transparent,
    /// How each side is drawn. A side whose style is `none` or `hidden`
    /// still takes its width in layout, unlike CSS's, which computes it to
    /// 0, so that a style alone never moves a box.
    styles: BorderStyles = .solid,
    /// A color for each side, in place of `color`, or null when every side
    /// takes `color`. A look that sets a border's color recolors the sides
    /// whose color is `color`.
    colors: ?BorderColors = null,
};

/// A shadow of an element, as one shadow of CSS's `box-shadow` is
/// (css-backgrounds-3 §box-shadow). An outer shadow is the element's
/// rounded border box, moved, grown and blurred, drawn under the element's
/// background and not cut away there, so a translucent background shows it.
/// An inset shadow is drawn inside the padding box, over the background and
/// under the border: everything of the padding box outside a hole, which is
/// the padding box moved, shrunk by the spread and blurred.
pub const Shadow = struct {
    /// How far the shadow is moved from the element, in logical pixels.
    offset: geometry.Point = .{},
    /// How far the shadow fades past its edge, in logical pixels. The blur is a
    /// Gaussian whose standard deviation is half of this, as in CSS. Half a
    /// float, as `spread` is, so that the shadow takes 20 bytes in every box and
    /// every style of the cascade. A half keeps a length to a thirty-second of a
    /// pixel up to 64 pixels.
    blur: f16 = 0,
    /// How far the shadow's rectangle reaches past the element's on every
    /// side before the blur, in logical pixels. A rounded corner grows by
    /// as much. A negative spread shrinks the rectangle. An inset shadow's
    /// hole shrinks by it instead, and its corners with it.
    spread: f16 = 0,
    color: Color = .rgba(0x00000040),
    /// Whether the shadow is drawn inside the padding box, as CSS's `inset`
    /// keyword draws one.
    inset: bool = false,
};

/// One shadow that a text casts, as css-text-decor-3 §4 has an item of
/// `text-shadow`: the text's glyphs again, under them, moved, blurred and
/// in another color. The cascade keeps a sheet's list of them, and
/// `scene/text_shadow.zig` paints them.
pub const TextShadow = struct {
    /// How far the shadow lies from the text, in logical pixels, to the
    /// right and down.
    offset: geometry.Point = .{},
    /// How far the shadow fades past the glyphs' edges, in logical pixels:
    /// twice the standard deviation of the Gaussian, as `Shadow.blur` is.
    blur: f32 = 0,
    /// The color, or null for `currentcolor`, which is the color of the
    /// text the shadow falls from.
    color: ?Color = null,
};

/// The shadows an element paints after its first, which a box holds behind
/// one pointer, as `Box.more_shadows`, so that the many elements with one
/// shadow or none carry eight bytes for them and not a slice's sixteen.
pub const Shadows = struct {
    /// Each is painted under the one before it. The list must live until the
    /// body runs again, as `Box.backgrounds` must, so a list whose shadows
    /// call a function, such as `Color.rgb`, is made `comptime`: built in
    /// the body, it would live on the body's stack.
    list: []const Shadow,
};

/// A background that changes from one color to another along a line, as
/// `linear-gradient` with two stops is in CSS. The line runs through the
/// element's center and is as long as it must be for the corners farthest
/// along it to take the two colors. Between them the colors mix with their
/// alpha multiplied in.
pub const Gradient = struct {
    /// Where the line points, in degrees clockwise from up: 0 runs from the
    /// bottom edge to the top, 90 from the left edge to the right, and 180
    /// from the top down.
    angle: f32 = 180,
    /// The color where the line starts.
    from: Color,
    /// The color where the line ends.
    to: Color,
};

/// How the transforms of an element's children meet its own, as CSS's
/// `transform-style` says.
pub const TransformStyle = enum(u1) {
    /// The children are drawn flat into the element's plane.
    flat,
    /// The children share the element's 3D space: their planes are drawn
    /// back to front by depth and split where they pass through each other,
    /// as CSS's `preserve-3d`.
    preserve_3d,
};

/// A point of an element's border box, as CSS's `transform-origin` and
/// `perspective-origin` name one: a fraction of the box's width from its
/// left edge, a fraction of its height from its top edge, and a distance
/// toward the viewer in logical pixels, which only `transform_origin` reads.
/// The default is the middle of the box.
pub const Origin = struct {
    x: f32 = 0.5,
    y: f32 = 0.5,
    z: f32 = 0,
};

/// An `Origin` with what `Lengths` keeps for it: where a transform turns, or
/// where the viewer of a perspective stands.
pub const Pivot = struct {
    at: paint.Position = .center,
    z: f32 = 0,
    /// What gives the point in place of `at`, where a function gives a side
    /// of it, or null.
    calculated: ?*const paint.AnyPosition = null,

    /// The pivot that `origin` gives, or `placed` in place of its shares.
    pub fn init(origin: Origin, placed: ?*const paint.AnyPosition) Pivot {
        const found = placed orelse return .{ .at = .{ .x = .share(origin.x), .y = .share(origin.y) }, .z = origin.z };
        return .{ .at = found.distances(), .z = origin.z, .calculated = if (found.isCalculated()) found else null };
    }

    /// The point in the coordinates that `box` is in.
    pub fn in(pivot: Pivot, box: geometry.Rect) space.Vec3 {
        const at = if (pivot.calculated) |calculated| calculated.in(.{ .w = box.w, .h = box.h }) else pivot.at;
        return .{ .x = box.x + at.x.resolve(box.w), .y = box.y + at.y.resolve(box.h), .z = pivot.z };
    }
};

/// Whether an element shows when its back faces the viewer, as CSS's
/// `backface-visibility` says.
pub const BackfaceVisibility = enum(u1) {
    visible,
    /// Hidden while its back faces the viewer, by the test of
    /// css-transforms-2: the element's accumulated 3D transformation matrix
    /// has a negative component in row 3, column 3. Neither drawn nor hit.
    hidden,
};

/// A property that zui moves from one value to another over time, which
/// css-transitions-1 calls animatable: what a transition names in its
/// `properties` and what a keyframe of `Keyframes` sets.
pub const Animatable = enum(u6) {
    /// `Box.transform`, which moves the element's plane.
    transform,
    background,
    border_color,
    radius,
    shadow,
    opacity,
    width,
    height,
    padding,
    /// The gaps between rows and between columns, which a flexbox has as
    /// `Box.gap` and `Box.line_gap` by its direction, a grid in its template
    /// and columns in `Lengths.columns`.
    row_gap,
    column_gap,
    border_widths,
    /// The color of the texts and icons that take their color from the
    /// element, which moves their glyphs' records.
    color,
    /// The individual transforms of `Individual`, which move the element's
    /// plane, each on its own.
    translate,
    rotate,
    scale,
    /// `Box.margin`, every side, each a length or a percentage, or `auto`,
    /// which does not move.
    margin,
    /// `Box.inset` of a positioned element, every side, as `margin` moves.
    inset,
    /// The limits of `Box.min_width` and the rest, each a length or a
    /// percentage, or `auto` or `none`, which do not move.
    min_width,
    max_width,
    min_height,
    max_height,
    /// `Box.filter` and `Box.backdrop_filter`, function by function, and
    /// `Box.clip_path`, an `inset()` or a `circle()` of a length, which move
    /// a repaint of the element's view, as a `border-shape` does whose
    /// shapes are of the same kinds at both ends.
    filter,
    backdrop_filter,
    clip_path,
    border_shape,
    /// `Individual.distance`, how far along its motion path the element
    /// stands, which moves its plane.
    offset_distance,
    /// `Offset.rotate`, how the element turns on its motion path, which
    /// moves its plane. An angle that follows the path and one that does
    /// not, do not interpolate.
    offset_rotate,
    /// The color of the lines the element draws across its text, which
    /// paints its view again.
    text_decoration_color,
    /// The shadows that the texts inside the element cast, which paint its
    /// view again.
    text_shadow,
    /// `Visibility`, which shows through the whole of a motion that has
    /// `visible` at either end, and paints the view again when it flips.
    visibility,
    /// The parts of `Box.outline`, which paint the element's view again. Its
    /// style does not interpolate.
    outline_color,
    outline_width,
    outline_offset,
    outline_style,
    /// `PointerEvents`, which has no value between two others: it flips half
    /// way through keyframes, and through a transition that allows discrete
    /// motion, and paints nothing.
    pointer_events,
    /// `Box.transform_origin` and `Box.perspective_origin`, a length or a
    /// percentage along each axis and the depth of the first, which move the
    /// planes that turn or are seen about them.
    transform_origin,
    perspective_origin,
    /// Where the images of `Box.backgrounds` lie along each axis and their
    /// sizes, layer by layer, which paint the element's view again. A size moves
    /// where each side is `auto` at both ends or a length at both, and else jumps
    /// with the sizes of every layer.
    background_position_x,
    background_position_y,
    background_size,
    /// Where a picture lies in its box (css-images-3 §the-object-position), which
    /// paints the element's view again. It moves by no math function.
    object_position,
    /// `Flex.basis`, a length or a percentage, or a keyword, which does not move.
    flex_basis,

    pub const Set = std.EnumSet(Animatable);

    /// A side or a corner of a property that has four, which CSS declares and
    /// animates by itself. Those of a property stand together, in the order of
    /// `geometry.Edges` or `geometry.Corners`.
    pub const Side = enum(u5) {
        padding_top,
        padding_right,
        padding_bottom,
        padding_left,
        margin_top,
        margin_right,
        margin_bottom,
        margin_left,
        inset_top,
        inset_right,
        inset_bottom,
        inset_left,
        border_top_width,
        border_right_width,
        border_bottom_width,
        border_left_width,
        radius_top_left,
        radius_top_right,
        radius_bottom_right,
        radius_bottom_left,
        border_top_color,
        border_right_color,
        border_bottom_color,
        border_left_color,

        pub const Set = std.EnumSet(Side);

        const groups = [_]Animatable{ .padding, .margin, .inset, .border_widths, .radius, .border_color };

        /// The property that it is a side or a corner of.
        pub fn whole(side: Side) Animatable {
            return groups[@backingInt(side) / 4];
        }

        /// The sides or the corners of `property`, or null for a property that has
        /// none.
        pub fn of(property: Animatable) ?[4]Side {
            const group = std.mem.findScalar(Animatable, &groups, property) orelse return null;
            var sides: [4]Side = undefined;
            for (&sides, 4 * group..) |*side, at| side.* = @fromBackingInt(@intCast(at));
            return sides;
        }
    };

    /// The properties that a transition moves with no leave to move
    /// discretely.
    pub const interpolated: Set = Set.initOne(.pointer_events).complement();

    /// Whether layout reads it, so that a frame that moves it lays the
    /// element's view out again. Paint alone reads every other.
    pub fn isLayout(property: Animatable) bool {
        return switch (property) {
            .width, .height, .padding, .row_gap, .column_gap, .border_widths, .margin, .inset, .min_width, .max_width, .min_height, .max_height, .flex_basis => true,
            else => false,
        };
    }

    /// Whether the element's rare layout record holds it, which a motion of it
    /// gives an element that has none.
    pub fn isRareLayout(property: Animatable) bool {
        return switch (property) {
            .margin, .min_width, .max_width, .min_height, .max_height, .flex_basis => true,
            else => false,
        };
    }

    /// Whether it moves the element's plane, so that a frame that moves it
    /// sets the plane's matrix and paints nothing.
    pub fn isPlane(property: Animatable) bool {
        return switch (property) {
            .transform, .translate, .rotate, .scale, .offset_distance, .offset_rotate => true,
            else => false,
        };
    }

    /// Whether it is a point that planes turn or are seen about.
    pub fn isOrigin(property: Animatable) bool {
        return property == .transform_origin or property == .perspective_origin;
    }

    /// The properties that are a color or hold one, but for the filters.
    pub const colored: Set = .initMany(&.{ .background, .border_color, .color, .outline_color, .text_decoration_color, .shadow, .text_shadow });

    /// The properties that move an element's plane.
    pub const planes: Set = .initMany(&.{ .transform, .translate, .rotate, .scale, .offset_distance, .offset_rotate });
};

/// How an element moves to new values of the properties it names instead
/// of jumping to them, as one item of CSS's `transition` list declares it
/// (css-transitions-1 §2). A body or a sheet that gives the element another
/// value starts it, from the value the element shows. Each frame after
/// moves the element with no body run: a `transform` moves its plane, a
/// property that paint alone reads rewrites its records, and one that
/// layout reads lays out its view.
///
/// A change while one runs follows §3 of css-transitions-1: back to where
/// it came from, it takes the time it has run so far, and to anywhere else
/// it starts again from where the element shows, a `transform` too.
pub const Transition = struct {
    /// The properties it moves, as CSS's `transition-property`: every one
    /// that interpolates, as `all` names them, unless it says.
    properties: Animatable.Set = Animatable.interpolated,
    /// For how long and along which easing, or as a spring: CSS's
    /// `transition-duration` and `transition-timing-function`.
    timing: motion.Timing,
    /// How long after the change it starts to move, as CSS's
    /// `transition-delay`. A negative delay starts it part of the way in.
    delay: std.Io.Duration = .zero,
    /// Whether it moves a property whose two values do not interpolate, as
    /// `allow-discrete` of CSS's `transition-behavior` says: the value then
    /// flips halfway through its time (css-transitions-2 §transition-behavior).
    allows_discrete: bool = false,
    /// Whether a size moves to and from a keyword such as `auto`, as CSS's
    /// `interpolate-size` says. A sheet's inherited `interpolate-size` goes
    /// over it.
    sizes: InterpolateSize = .numeric_only,
    /// In the first item of a list, the properties whose colors the element
    /// declares to mix with any other in Oklab, as CSS mixes one written in
    /// `oklch()` (css-color-4 §12.1). Those of any other mix in sRGB.
    oklab: Animatable.Set = .empty,
    /// The transition of other properties, as the next item of a `transition`
    /// list. Where two items name a property, the later one moves it.
    next: ?*const Transition = null,

    /// The item of this list that moves `property`, or null when none names
    /// it.
    pub fn of(transition: *const Transition, property: Animatable) ?*const Transition {
        var found: ?*const Transition = null;
        var at: ?*const Transition = transition;
        while (at) |item| : (at = item.next) {
            if (item.properties.contains(property)) found = item;
        }
        return found;
    }

    /// Whether an item of this list moves `property`.
    pub fn moves(transition: *const Transition, property: Animatable) bool {
        return transition.of(property) != null;
    }

    /// Whether an item of this list moves a property of `Animatable`. A
    /// sheet's transition of a font size or of a custom property names none.
    pub fn movesAny(transition: *const Transition) bool {
        var at: ?*const Transition = transition;
        while (at) |item| : (at = item.next) {
            if (item.properties.count() != 0) return true;
        }
        return false;
    }

    /// Whether an item of this list moves a property of `Animatable.planes`,
    /// which gives the element a plane of its own, at rest too.
    pub fn movesPlane(transition: *const Transition) bool {
        var at: ?*const Transition = transition;
        while (at) |item| : (at = item.next) {
            if (item.properties.intersectWith(Animatable.planes).count() != 0) return true;
        }
        return false;
    }
};

/// Lists of transform functions in any order.
pub const transform_function = @import("style/transform_function.zig");
pub const TransformFunction = transform_function.TransformFunction;

/// A transform as CSS's `translate3d()`, `rotateX()`, `rotateY()`,
/// `rotateZ()` and `scale3d()` in that order, which a keyframe holds instead
/// of a matrix so that its angles keep their turns. Two of them interpolate
/// function by function, as css-transforms-2 §interpolation-of-transforms
/// does for lists whose functions match, so from `rotate(0deg)` to
/// `rotate(360deg)` turns once, where two matrices would not move.
pub const Transforms = struct {
    /// In logical pixels.
    translate: space.Vec3 = .zero,
    /// More translation, in fractions of the element's border box, x of its
    /// width and y of its height, as a percentage in `translate()` gives
    /// it. `matrix` leaves it out, and the motion that knows the box adds it
    /// to `translate`.
    translate_fraction: geometry.Point = .{},
    /// In degrees about x, then y, then z.
    rotate: space.Vec3 = .zero,
    scale: space.Vec3 = .{ .x = 1, .y = 1, .z = 1 },

    pub const identity: Transforms = .{};

    /// The matrix of the functions, the first applied last, as a list of
    /// transform functions multiplies from the left.
    pub fn matrix(transforms: Transforms) space.Mat4 {
        const radians = std.math.pi / 180.0;
        return space.Mat4.translation(transforms.translate)
            .times(.rotationX(transforms.rotate.x * radians))
            .times(.rotationY(transforms.rotate.y * radians))
            .times(.rotationZ(transforms.rotate.z * radians))
            .times(.scaling(transforms.scale));
    }
};

/// A transform as a sheet declares it, a list of transform functions, which
/// `Box.transform` holds only as their matrix. A transition between two
/// lists moves the functions one by one (css-transforms-2
/// §interpolation-of-transforms), so that `rotate(0deg)` to `rotate(360deg)`
/// turns once. A sheet hands one only to an element whose transition moves
/// its transform, so no other element pays for it.
pub const TransformList = struct {
    functions: []const TransformFunction = &.{},

    /// `none`, a list of no function.
    pub const none: TransformList = .{};

    /// Whether the two lists name the same functions with the same values.
    pub fn eql(a: TransformList, b: TransformList) bool {
        return deep.eql(a.functions, b.functions);
    }
};

/// A translation as CSS's `translate` property gives one
/// (css-transforms-2 §individual-transforms): along x and y a length and a
/// share of the reference box that `TransformBox` names, and along z a
/// length, in logical pixels.
pub const Translate = struct {
    x: Distance = .{},
    y: Distance = .{},
    z: f32 = 0,
    /// What gives x and y in place of the two, where a function gives one, or
    /// null.
    calculated: ?*const paint.AnyPosition = null,

    /// The translation by `by`, which it points at where a function gives one of
    /// the two, and by `z` toward the viewer.
    pub fn init(by: *const paint.AnyPosition, z: f32) Translate {
        if (by.isCalculated()) return .{ .z = z, .calculated = by };
        const at = by.distances();
        return .{ .x = at.x, .y = at.y, .z = z };
    }

    /// Whether it takes a share of its reference box.
    pub fn hasShare(translate: Translate) bool {
        return translate.x.percent != 0 or translate.y.percent != 0 or translate.calculated != null;
    }

    /// The translation in a reference box of `size`.
    pub fn vector(translate: Translate, size: geometry.Size) space.Vec3 {
        if (translate.calculated) |calculated| {
            @branchHint(.cold);
            return calculatedVector(calculated, translate.z, size);
        }
        return .{ .x = translate.x.resolve(size.w), .y = translate.y.resolve(size.h), .z = translate.z };
    }

    /// Out of line, as few translations have a function.
    noinline fn calculatedVector(by: *const paint.AnyPosition, z: f32, size: geometry.Size) space.Vec3 {
        return .{ .x = by.x.resolve(size.w), .y = by.y.resolve(size.h), .z = z };
    }
};

/// A turn as CSS's `rotate` property gives one: about `axis`, by `angle`
/// degrees, which is clockwise on screen about z, as `rotate3d()` turns
/// (css-transforms-2 §Rotate3dDefined). An axis of no length turns nothing,
/// which is how a motion holds `none` (css-transforms-2
/// §interpolation-of-individual-transforms takes `none` as no turn about
/// the other value's axis).
pub const Rotate = struct {
    axis: space.Vec3 = .{ .x = 0, .y = 0, .z = 1 },
    angle: f32 = 0,

    /// The matrix of the turn.
    pub fn matrix(rotate: Rotate) space.Mat4 {
        return .rotation(rotate.axis, std.math.degreesToRadians(rotate.angle));
    }
};

/// A transform whose `translate()` takes a share of the element's reference
/// box, which only layout knows (css-transforms-1 §transform-property).
pub const SizedTransform = struct {
    /// The functions before the first share.
    first: space.Mat4,
    steps: []const Step,

    /// A translation by `by`, and the functions after it.
    pub const Step = struct { by: paint.AnyPosition, next: space.Mat4 };

    /// The matrix for a reference box of `size`.
    pub fn matrix(sized: SizedTransform, size: geometry.Size) space.Mat4 {
        var result = sized.first;
        for (sized.steps) |step| {
            result = result.times(.translation(.{ .x = step.by.x.resolve(size.w), .y = step.by.y.resolve(size.h), .z = 0 })).times(step.next);
        }
        return result;
    }
};

/// A scale as CSS's `scale` property gives one, a factor along each axis.
pub const Scale = struct {
    x: f32 = 1,
    y: f32 = 1,
    z: f32 = 1,
};

/// The box that an element's transform origin and the shares of its
/// translation are of, as CSS's `transform-box` names it. An element of no
/// SVG takes its content box for `fill-box` and its border box for
/// `stroke-box` and `view-box` (css-transforms-1 §transform-box).
pub const TransformBox = enum(u3) {
    content_box,
    border_box,
    fill_box,
    stroke_box,
    view_box,

    /// Whether the box is the content box, where every other is the border
    /// box.
    pub fn isContent(box: TransformBox) bool {
        return box == .content_box or box == .fill_box;
    }
};

/// What CSS's individual transform properties give an element, which
/// css-transforms-2 §ctm applies before its `transform`, in the order
/// `translate`, `rotate`, `scale`, each null for `none`, and the box their
/// origin and shares are of. A sheet sets them, and `Tape.Transform` keeps
/// them beside the matrix of `transform`, so that each moves on its own.
pub const Individual = struct {
    translate: ?Translate = null,
    rotate: ?Rotate = null,
    scale: ?Scale = null,
    box: TransformBox = .view_box,
    /// The motion path the element follows, applied after the scale, or
    /// null for none (css-motion-1).
    offset: ?*const Offset = null,
    /// How far along the path: CSS's `offset-distance`, a share of the
    /// path's length, which a motion moves.
    distance: paint.AnyDistance = .{},
    /// What `will-change` makes the element, which transforms nothing.
    will_change: WillChange = .none,

    pub const none: Individual = .{};

    /// Whether any of them transforms the element, which makes it a
    /// containing block and a stacking context as a transform does.
    pub fn isSet(individual: Individual) bool {
        return individual.translate != null or individual.rotate != null or individual.scale != null or individual.offset != null;
    }

    /// The matrix of the three in their order, the first applied last, for a
    /// reference box of `size`.
    pub fn matrix(individual: Individual, size: geometry.Size) space.Mat4 {
        var result: space.Mat4 = .identity;
        if (individual.translate) |translate| result = .translation(translate.vector(size));
        if (individual.rotate) |rotate| result = result.times(rotate.matrix());
        if (individual.scale) |scale| result = result.times(.scaling(.{ .x = scale.x, .y = scale.y, .z = scale.z }));
        return result;
    }
};

/// What the properties that CSS's `will-change` names make an element before
/// any of them changes: each what a value of the property other than its
/// initial one would (css-will-change-1 §will-change).
pub const WillChange = bitpack struct(u8) {
    /// A stacking context.
    makes_context: bool = false,
    /// A stacking context where the element's box takes a transform.
    transforms: bool = false,
    /// A stacking context where `z-index` applies to the element.
    levels: bool = false,
    /// The containing block of the `absolute` elements inside it.
    contains_absolute: bool = false,
    /// The containing block of the `absolute` and `fixed` elements inside it.
    contains_fixed: bool = false,
    /// The root of what a `backdrop-filter` inside it sees
    /// (filter-effects-2 §BackdropRoot).
    roots_backdrop: bool = false,
    _: u2 = 0,

    pub const none: WillChange = .{};

    /// What naming `property`, a name in any case, makes an element.
    pub fn of(property: []const u8) WillChange {
        return names.get(property) orelse .none;
    }

    /// What `will` and `other` make an element together.
    pub fn with(will: WillChange, other: WillChange) WillChange {
        return @bitCast(@as(u8, @bitCast(will)) | @as(u8, @bitCast(other)));
    }

    const context: WillChange = .{ .makes_context = true };
    const effect: WillChange = .{ .makes_context = true, .roots_backdrop = true };
    const filter: WillChange = .{ .makes_context = true, .contains_fixed = true, .roots_backdrop = true };
    const transform: WillChange = .{ .transforms = true };

    const names = std.StaticStringMapWithEql(WillChange, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
        .{ "opacity", effect },
        .{ "mix-blend-mode", effect },
        .{ "isolation", context },
        .{ "clip-path", effect },
        .{ "mask", effect },
        .{ "mask-image", effect },
        .{ "mask-border", effect },
        .{ "mask-border-source", effect },
        .{ "view-transition-name", effect },
        .{ "-webkit-mask", effect },
        .{ "-webkit-mask-image", effect },
        .{ "-webkit-mask-box-image", effect },
        .{ "-webkit-mask-box-image-source", effect },
        .{ "filter", filter },
        .{ "-webkit-filter", filter },
        .{ "backdrop-filter", filter },
        .{ "-webkit-backdrop-filter", filter },
        .{ "contain", transform },
        .{ "content-visibility", transform },
        .{ "transform", transform },
        .{ "-webkit-transform", transform },
        .{ "transform-style", transform },
        .{ "-webkit-transform-style", transform },
        .{ "perspective", transform },
        .{ "-webkit-perspective", transform },
        .{ "translate", transform },
        .{ "rotate", transform },
        .{ "scale", transform },
        .{ "offset", transform },
        .{ "offset-path", transform },
        .{ "position", WillChange{ .makes_context = true, .contains_absolute = true } },
        .{ "z-index", WillChange{ .levels = true } },
    });
};

pub const Offset = @import("style/Offset.zig");
pub const FloatShape = @import("style/FloatShape.zig");

/// One keyframe of `Keyframes`: where it stands in an iteration, the easing
/// that leads from it to the next keyframe, and the values it sets, null
/// where it sets none, as a block of CSS's `@keyframes` does
/// (css-animations-1 §3).
pub const Keyframe = struct {
    /// From 0 to 1, as the selector `50%` places a keyframe at 0.5.
    offset: f32,
    /// The range of its animation's timeline that `offset` is a share of, as
    /// in the selector `entry 50%`, or null for the animation itself. One
    /// that names a range comes after those that do not, and only an
    /// animation that has a `timeline` may have one (scroll-animations-1,
    /// appendix A).
    range: ?timelines.RangeName = null,
    /// The easing from here to the next keyframe that sets a property, as
    /// `animation-timing-function` inside a keyframe, or null for the
    /// animation's own.
    easing: ?motion.Easing = null,
    /// How its values go with those under them, as `animation-composition`
    /// inside a keyframe, or null for the animation's own.
    composition: ?Animation.Composition = null,
    /// The properties it sets whose colors mix with any other in Oklab, as
    /// `Transition.oklab` has them.
    oklab: Animatable.Set = .empty,
    transform: ?Transforms = null,
    /// The functions of the transform in their order, where a sheet gives them.
    functions: ?[]const TransformFunction = null,
    /// Whether it moves by those functions, since `transform` cannot hold them
    /// or those of another keyframe.
    is_listed: bool = false,
    background: ?Color = null,
    border_color: ?Color = null,
    radius: ?geometry.Corners = null,
    /// The shadows as `box-shadow` lists them, the first on top. An empty list
    /// is `none`.
    shadow: ?[]const Shadow = null,
    opacity: ?f32 = null,
    width: ?Sizing = null,
    height: ?Sizing = null,
    padding: ?geometry.Edges = null,
    /// A null inside is `normal`, which jumps.
    row_gap: ??paint.AnyDistance = null,
    column_gap: ??paint.AnyDistance = null,
    border_widths: ?geometry.Edges = null,
    color: ?Color = null,
    translate: ?Translate = null,
    rotate: ?Rotate = null,
    scale: ?Scale = null,
    margin: ?Margin = null,
    inset: ?Inset = null,
    min_width: ?Length = null,
    max_width: ?Length = null,
    min_height: ?Length = null,
    max_height: ?Length = null,
    filter: ?[]const Filter = null,
    backdrop_filter: ?[]const Filter = null,
    /// A null inside is `none`, which jumps, as in `border_shape`.
    clip_path: ??ClipPath = null,
    border_shape: ??*const paint.BorderShape = null,
    offset_distance: ?paint.AnyDistance = null,
    offset_rotate: ?Offset.Rotation = null,
    text_decoration_color: ?Color = null,
    /// The shadows as `text-shadow` lists them, as `shadow` holds a box's.
    text_shadow: ?[]const TextShadow = null,
    visibility: ?Visibility = null,
    outline_color: ?Color = null,
    outline_width: ?f32 = null,
    outline_offset: ?f32 = null,
    outline_style: ?paint.BorderStyle = null,
    pointer_events: ?PointerEvents = null,
    transform_origin: ?Pivot = null,
    perspective_origin: ?Pivot = null,
    /// One for each layer, over again for more of them.
    background_position_x: ?[]const paint.AnyDistance = null,
    background_position_y: ?[]const paint.AnyDistance = null,
    background_size: ?[]const paint.LayerSize = null,
    object_position: ?paint.AnyPosition = null,
    flex_basis: ?Basis = null,
    /// What its sizes and sides hold past their fields, or null for nothing.
    lengths: ?*const Keyframe.Lengths = null,
    /// The sides and the corners that it leaves to the element, of the
    /// properties that it sets, whatever their fields hold.
    unset: Animatable.Side.Set = .empty,

    /// The pixels that a percentage of each property adds, as `calc(100% -
    /// 20px)` holds both, or what a share adds to its pixels, and the
    /// calculations, as `style.Lengths` holds them for an element.
    pub const Lengths = struct {
        width: f32 = 0,
        height: f32 = 0,
        min_width: f32 = 0,
        max_width: f32 = 0,
        min_height: f32 = 0,
        max_height: f32 = 0,
        basis: f32 = 0,
        /// Whether the size is a `calc-size()`, as `style.Lengths` marks it.
        is_width_calc_size: bool = false,
        is_height_calc_size: bool = false,
        margin: geometry.Edges = .{},
        inset: geometry.Edges = .{},
        padding_share: geometry.Edges = .{},
        /// What gives a corner more than the one length of `radius`, or null.
        radii: ?*const [4]paint.Contour.AnyRadius = null,
        /// The colors of the sides of a border in more than one, in place of
        /// `border_color`.
        border_colors: ?paint.BorderColors = null,
        /// The gaps hold their own.
        calculations: Calculations = .{},
    };

    /// `lengths`, or those that hold nothing.
    pub fn lengthsOf(keyframe: *const Keyframe) *const Keyframe.Lengths {
        return keyframe.lengths orelse &.{};
    }

    /// Whether it sets `property`.
    pub fn sets(keyframe: *const Keyframe, property: Animatable) bool {
        return switch (property) {
            inline else => |tag| @field(keyframe, @tagName(tag)) != null,
        };
    }

    /// Whether it sets `side`.
    pub fn setsSide(keyframe: *const Keyframe, side: Animatable.Side) bool {
        return keyframe.sets(side.whole()) and !keyframe.unset.contains(side);
    }

    /// Whether it sets `property` on some of its sides or corners alone.
    pub fn isSplit(keyframe: *const Keyframe, property: Animatable) bool {
        const sides = Animatable.Side.of(property) orelse return false;
        return keyframe.sets(property) and keyframe.unset.intersectWith(.initMany(&sides)).count() != 0;
    }
};

/// What CSS's `@keyframes` rule names: the keyframes of an animation, in
/// order of their offsets. A property that no keyframe at 0 or 1 sets takes
/// the element's own value there (css-animations-1 §3).
pub const Keyframes = struct {
    /// The name `animation-name` finds it by.
    name: []const u8 = "",
    frames: []const Keyframe,

    /// The properties some keyframe sets.
    pub fn properties(keyframes: *const Keyframes) Animatable.Set {
        var set: Animatable.Set = .empty;
        for (keyframes.frames) |*frame| {
            inline for (comptime std.enums.values(Animatable)) |property| {
                if (frame.sets(property)) set.insert(property);
            }
        }
        return set;
    }

    /// The properties that some keyframe sets on some of their sides or corners
    /// alone, each of which then moves between the keyframes that set it.
    pub fn split(keyframes: *const Keyframes) Animatable.Set {
        var set: Animatable.Set = .empty;
        for (keyframes.frames) |*frame| {
            var sides = frame.unset.iterator();
            while (sides.next()) |side| if (frame.sets(side.whole())) set.insert(side.whole());
        }
        return set;
    }

    /// The properties whose colors some keyframe has mix in Oklab.
    pub fn oklab(keyframes: *const Keyframes) Animatable.Set {
        var set: Animatable.Set = .empty;
        for (keyframes.frames) |*frame| set.setUnion(frame.oklab);
        return set;
    }

    /// Whether the transform of some keyframe takes a share of its reference
    /// box.
    pub fn hasShare(keyframes: *const Keyframes) bool {
        for (keyframes.frames) |*frame| {
            const transforms = frame.transform orelse continue;
            if (transforms.translate_fraction.x != 0 or transforms.translate_fraction.y != 0) return true;
            for (frame.functions orelse continue) |*function| {
                if (function.* == .translate and function.translate.hasShare()) return true;
            }
        }
        return false;
    }

    /// Whether some keyframe sets `property`, which costs less than looking
    /// for it in `properties`.
    pub fn sets(keyframes: *const Keyframes, property: Animatable) bool {
        for (keyframes.frames) |*frame| {
            if (frame.sets(property)) return true;
        }
        return false;
    }
};

/// Whether a size interpolates with a keyword such as `auto`, `min-content`
/// or `fit-content`: CSS's `interpolate-size` (css-values-5
/// §interpolate-size). `allow_keywords` moves from a length to the size the
/// keyword lays out at, and back.
pub const InterpolateSize = enum(u1) { numeric_only, allow_keywords };

/// An animation through keyframes that runs from the moment an element
/// first declares it, with no body run for its frames, as one item of CSS's
/// `animation` list (css-animations-1 §4). Its values win over the
/// element's own while it applies.
pub const Animation = struct {
    /// What it moves through: CSS's `animation-name`.
    keyframes: *const Keyframes,
    /// One iteration: CSS's `animation-duration`.
    duration: std.Io.Duration,
    /// The easing of each keyframe that names none: CSS's
    /// `animation-timing-function`.
    easing: motion.Easing = .ease,
    /// How long after it is first declared it starts: CSS's
    /// `animation-delay`. A negative delay starts it part of the way in.
    delay: std.Io.Duration = .zero,
    /// How many iterations it runs, a fraction included, or
    /// `std.math.inf(f32)` for `infinite`: CSS's
    /// `animation-iteration-count`.
    iterations: f32 = 1,
    /// Which way each iteration runs: CSS's `animation-direction`.
    direction: motion.css.Direction = .normal,
    /// What it shows outside the time it runs: CSS's
    /// `animation-fill-mode`. `backwards` shows its first keyframe during
    /// its delay, and `forwards` its last after it ends.
    fill: motion.css.Fill = .none,
    /// Whether its time runs: CSS's `animation-play-state`. A paused
    /// animation holds where it is, and runs on from there when it runs
    /// again.
    play_state: PlayState = .running,
    /// How its value goes with what is under it: CSS's
    /// `animation-composition`.
    composition: Composition = .replace,
    /// The timeline it follows in place of the clock, or null for the clock:
    /// CSS's `animation-timeline`.
    timeline: ?*const timelines.Attachment = null,
    /// The colors of the element's own that mix in Oklab, as `Transition.oklab`
    /// has them.
    oklab: Animatable.Set = .empty,
    /// The next item of an `animation` list. Where two set a property, the
    /// later one wins.
    next: ?*const Animation = null,

    pub const PlayState = enum(u1) { running, paused };

    /// How an animation's value combines with the value under it, which is
    /// the element's own or what an animation before it in the list gives
    /// (css-animations-2 §animation-composition, web-animations-1
    /// §the-effect-value-of-a-keyframe-animation-effect). `add` adds the two
    /// as numbers, or as transform lists one after the other, and
    /// `accumulate` adds them as numbers, which for a transform adds each
    /// translation and angle and multiplies each scale.
    pub const Composition = enum(u2) { replace, add, accumulate };

    /// Whether an item of this list sets `property`.
    pub fn sets(animation: *const Animation, property: Animatable) bool {
        var at: ?*const Animation = animation;
        while (at) |item| : (at = item.next) {
            if (item.keyframes.sets(property)) return true;
        }
        return false;
    }

    /// Whether an item of this list sets a property of
    /// `Animatable.planes`, which gives the element a plane of its own.
    pub fn setsPlane(animation: *const Animation) bool {
        var at: ?*const Animation = animation;
        while (at) |item| : (at = item.next) {
            for (item.keyframes.frames) |*frame| {
                // Each paint of the element asks this.
                inline for (comptime std.enums.values(Animatable)) |property| {
                    if (comptime property.isPlane()) if (frame.sets(property)) return true;
                }
            }
        }
        return false;
    }
};

/// What an element paints differently while the pointer or the keyboard is
/// on it. A null field keeps what the element declared. zui applies a look
/// by rewriting the element's record, so a look runs no body and no layout,
/// and so it has no field that layout reads.
pub const Look = struct {
    background: ?Color = null,
    border_color: ?Color = null,
    /// The color of the element's shadow. An element that declared no
    /// shadow gets none.
    shadow_color: ?Color = null,
    /// A gradient in place of the element's own gradient or background.
    gradient: ?Gradient = null,
    /// The color of the texts and icons inside the element that take their
    /// color from it or from an element around it, as CSS's `color` under
    /// `:hover` colors what inherits it. A text or an icon that sets its own
    /// color keeps it, and so does one inside an element nearer to it that
    /// sets a text color. It reaches what the element's own view declares,
    /// and not a view mounted inside it.
    color: ?Color = null,

    /// Whether the look changes anything.
    pub inline fn isSet(look: Look) bool {
        return look.background != null or look.border_color != null or
            look.shadow_color != null or look.gradient != null or look.color != null;
    }
};

/// The shape of the pointer over an element. The names are those of CSS and
/// of the Wayland cursor shape protocol, which a platform maps them to. A
/// platform that has no image for a shape shows `default`.
pub const Cursor = enum(u8) {
    /// What the element around it declares, and where none declares a shape,
    /// `text` over text that a press would select from and `default` elsewhere
    /// (css-ui-4 §6.1.1). A platform is never given it.
    auto,
    /// What the platform shows over a window: an arrow.
    default,
    /// A hand that points: a link or a button.
    pointer,
    /// An I-beam: text that can be selected or typed into.
    text,
    /// An I-beam on its side, for text whose lines run down.
    vertical_text,
    /// No pointer at all.
    none,
    crosshair,
    /// A thick plus: a cell or a set of cells that can be selected.
    cell,
    /// An open hand: something that can be dragged.
    grab,
    /// A closed hand: something being dragged.
    grabbing,
    /// Something that moves in every direction.
    move,
    /// Something that scrolls in every direction.
    all_scroll,
    /// What is dragged can not be dropped here.
    no_drop,
    /// What the pointer is on does not take it now.
    not_allowed,
    wait,
    /// Busy, and still taking input.
    progress,
    help,
    context_menu,
    copy,
    alias,
    zoom_in,
    zoom_out,
    /// Resizes left and right, or up and down.
    ew_resize,
    ns_resize,
    /// Resizes along a diagonal: up and right with down and left, or up and
    /// left with down and right.
    nesw_resize,
    nwse_resize,
    /// Resizes a column or a row of a table or a split.
    col_resize,
    row_resize,
    /// Resizes from one edge or corner, named by its compass direction.
    n_resize,
    e_resize,
    s_resize,
    w_resize,
    ne_resize,
    nw_resize,
    se_resize,
    sw_resize,
};

/// An attribute an element declares for selectors to read, as
/// `[type="submit"]` reads it. An empty value still matches `[open]`.
pub const Attribute = struct {
    name: Tape.Attribute.Name,
    value: []const u8 = "",
};

/// One element. Layout fields first, then paint, then input, then what
/// selectors read, then `display`, then positioning.
pub const Box = struct {
    /// Tells this element from its siblings across frames. A stateful
    /// element, a mounted view, and an element declared in a loop need one.
    id: Tape.Id = .none,

    direction: Direction = .column,
    width: Sizing = .auto,
    height: Sizing = .auto,
    padding: geometry.Edges = .{},
    /// The space between two children, along the direction.
    gap: f32 = 0,
    align_main: AlignMain = .start,
    align_cross: AlignCross = .start,

    /// Children run from the end of the direction: CSS's `row-reverse` and
    /// `column-reverse`.
    reverse: bool = false,
    wrap: FlexWrap = .nowrap,
    /// The space between two lines of a container that wraps.
    line_gap: f32 = 0,
    align_content: AlignContent = .stretch,
    /// Where it goes across its parent's direction, over the parent's
    /// `align_cross`.
    align_self: AlignSelf = .auto,
    /// How it grows and shrinks along its parent's direction. A `grow`
    /// size along the direction is `.weight` of its weight with no shrink.
    flex: Flex = .{},
    /// Where it goes among its siblings, which go in ascending order and,
    /// within one, in declaration order: CSS's `order`. Paint and hit
    /// testing follow it among the items of a flex or a grid container.
    order: i32 = 0,
    margin: Margin = .{},
    /// Bounds on its size, which win over the size and, where they
    /// disagree, the minimum wins: CSS's `min-width` and its kin. `auto` is
    /// no maximum, and as a minimum, the content of a child that shrinks or
    /// grows from a basis below it, which across a row is its min-content
    /// width unless it scrolls, and nothing otherwise.
    min_width: Length = .auto,
    max_width: Length = .auto,
    min_height: Length = .auto,
    max_height: Length = .auto,
    /// Width over height, which gives a `fit` height from the width, or a
    /// `fit` width from a `fixed` height, never smaller than the content.
    /// Zero is none.
    aspect_ratio: f32 = 0,
    box_sizing: BoxSizing = .border_box,
    /// Lays the children out in a grid by CSS Grid Layout, with this
    /// template: CSS's `display: grid`. The template's lists, and the
    /// names in a child's placement, must live until the body runs again, as
    /// constants do. One that calls a function, such as `fr`, is made
    /// `comptime`.
    grid: ?*const grid.Template = null,
    /// Of a grid inside a grid, the axes whose tracks it takes from its
    /// parent: CSS's `subgrid`.
    subgrid: grid.Axes = .{},
    /// Where the element goes in the grid of its parent: CSS's
    /// `grid-column` and `grid-row`, or null for `auto` at both lines. Each
    /// points at its placement, so that an element in no grid does not
    /// carry two placements: `&.lines(1, 3)` points at a constant, and a
    /// placement known only at run time is a variable of the body's,
    /// `&placement`, which needs to live only until `Ui.open` returns, since
    /// the tape keeps a copy.
    grid_column: ?*const grid.Placement = null,
    grid_row: ?*const grid.Placement = null,
    /// Where the element goes across the width of its grid area: CSS's
    /// `justify-self`. `align_self` places it down the area's height.
    justify_self: grid.SelfAlignment = .auto,

    background: Color = .transparent,
    border: Border = .{},
    radius: geometry.Corners = .{},
    /// A shadow of it, or none: the first of CSS's `box-shadow` list,
    /// which paints over the others, and the one that a look recolors and
    /// a transition or an animation moves.
    shadow: ?Shadow = null,
    /// The shadows of CSS's `box-shadow` list after `shadow`, or null for
    /// none: `.more_shadows = comptime &.{ .list = &.{ ... } }`. Few
    /// elements have more than one shadow, so they are behind a pointer,
    /// which must live until `Ui.open` returns, as `inset` must.
    more_shadows: ?*const Shadows = null,
    /// A background that changes along a line, drawn in place of
    /// `background`.
    gradient: ?Gradient = null,
    /// Multiplies the alpha of everything it and its children paint, from 0
    /// to 1. Each record takes it on its own, so where two children overlap,
    /// the one below shows through the one above.
    opacity: f32 = 1,
    /// A line around its border box that takes no space: CSS's `outline`.
    /// A pointer, as `grid_column` is.
    outline: ?*const Outline = null,
    /// Layers of gradients and pictures over `background`, the first on
    /// top, as CSS's `background-image` lists them with their sizes,
    /// positions and tiling. The slice must live until the body runs again.
    backgrounds: []const Background = &.{},
    /// The shape that cuts it and everything inside it: CSS's `clip-path`.
    clip_path: ?*const ClipPath = null,
    /// What filters it and everything inside it, in order: CSS's `filter`.
    filter: []const Filter = &.{},
    /// What filters what is behind its border box before it paints, cut to
    /// its rounded corners: CSS's `backdrop-filter`.
    backdrop_filter: []const Filter = &.{},
    /// The images it paints past its background layers, which few
    /// elements have: CSS's `border-image`, and its mask, whose layers
    /// multiply the alpha of it and everything inside it, as CSS's `mask`
    /// and `mask-border`. A pointer, as `outline` is.
    images: ?*const Images = null,
    /// How it and everything inside it mix with what is under it: CSS's
    /// `mix-blend-mode`.
    blend: Blend = .normal,
    /// A 3D transform drawn about `transform_origin`, as CSS's `transform`:
    /// `.rotationY(0.5)`, or matrices multiplied with `space.Mat4.times`. It
    /// moves what the element paints and lays nothing out, so the element
    /// keeps its place and size. Inside an element whose `transform_style`
    /// is `preserve_3d`, the element is a plane of that element's 3D space.
    transform: ?space.Mat4 = null,
    transform_origin: Origin = .{},
    /// Whether the transforms of its children share its 3D space, as CSS's
    /// `transform-style`. An element that clips or whose opacity is under
    /// one is flat whatever it declares, as CSS makes it.
    transform_style: TransformStyle = .flat,
    /// The distance from the viewer to the plane z = 0 for the transforms of
    /// its children, in logical pixels, as CSS's `perspective`, or null for
    /// none. The viewer stands across from `perspective_origin`.
    perspective: ?f32 = null,
    perspective_origin: Origin = .{},
    /// Whether it shows while its back faces the viewer, as CSS's
    /// `backface-visibility`. An element that hides its back inside an
    /// element whose `transform_style` is `preserve_3d` is a plane of that
    /// element's 3D space, with a transform or not.
    backface_visibility: BackfaceVisibility = .visible,
    /// How it moves to new values of the properties the transition names,
    /// as CSS's `transition`, or null to jump. A pointer, so that the box
    /// does not grow by a transition's size, to a value that lives until the
    /// body runs again, as constants do. One whose transition moves
    /// `transform` is a plane of its own.
    transition: ?*const Transition = null,
    /// The animations it runs through keyframes, as CSS's `animation`, or
    /// null for none. A pointer to a value that lives until the body runs
    /// again, as for `transition`. One whose animation sets `transform` is a
    /// plane of its own.
    animation: ?*const Animation = null,
    /// What it paints while the pointer is over it or over an element
    /// inside it.
    hover: Look = .{},
    /// What it paints from a press of the left button on it until the
    /// release, while the pointer stays on it. Only a `clickable` or a
    /// `draggable` element is pressed. Where `hover` sets the same field,
    /// `active` wins.
    active: Look = .{},
    /// What it paints while it has the keyboard's focus. Where `hover` or
    /// `active` sets the same field, they win.
    focus: Look = .{},
    /// What it paints while `states` holds `disabled`, in place of its
    /// other looks, as CSS's `:disabled` styles an element. Its `color`
    /// reaches the texts and icons inside it that take their color from it
    /// or from around it, over the text style it sets itself.
    disabled: Look = .{},

    /// A press and a release of the pointer's left button on it are a click,
    /// which `Ui.wasClicked` reports.
    clickable: bool = false,
    /// A press of a pointer button on it and a move of more than a few
    /// pixels before the release is a drag, which `Ui.dragged` reports on
    /// each move until the release, wherever the pointer goes. A drag is no
    /// click. The pointer moving with a button held over an element that is
    /// not draggable runs no body.
    draggable: bool = false,
    /// The shape of the pointer while it is over the element, or over an
    /// element inside it that declares none, and while the element is being
    /// dragged. An element with a shape takes the pointer, as a clickable
    /// one does. On a slot, give the mounted view's first element the shape
    /// instead: a slot has none of its own.
    cursor: Cursor = .auto,
    /// It takes the keyboard's focus: from a press of the pointer's left
    /// button on it, and from the actions `focus_next` and `focus_prev`,
    /// which go through focusable elements in declaration order.
    focusable: bool = false,
    /// A wheel or a touchpad that scrolls over it reaches its body, which
    /// `Ui.scrollDelta` reports, and zui moves nothing. An element over it
    /// that asks for scrolling too, or a scroll container inside it that
    /// can move along an axis of the scroll, takes that part first.
    scrollable: bool = false,
    /// While the focused element is this one or is inside it, the bindings
    /// of the keymap that name this context apply.
    key_context: Tape.Id = .none,

    /// Nothing its children paint shows outside its border, and the pointer
    /// reaches none of them there. On a slot, this clips the mounted view. As
    /// under `overflow: hidden`, floats and margins inside it stay inside.
    clip: bool = false,
    /// Makes it a scroll container, which `Ui.scroll` opens: it clips its
    /// children, and a wheel or a touchpad that scrolls over it moves them
    /// along these axes. zui keeps how far, and no body runs for it. Along
    /// such an axis its content gives it no size unless it fits its content,
    /// so that `grow` makes it as large as its parent allows and no larger.
    /// A slot does not scroll.
    scroll: Scroll = .none,

    /// The element's type, as `button` names it in `button:hover`. This
    /// field and the three after it are for selectors, and zui itself reads
    /// none of them but the disabled state. An element that sets none of
    /// them costs nothing for them.
    tag: Tape.Tag = .none,
    /// Its classes, as `.card` names one: `&.{ .named("card") }`. The body
    /// may free what it declared them from as soon as it returns.
    classes: []const Tape.Class = &.{},
    /// Its attributes, as `[type="submit"]` reads them. The tape keeps a
    /// copy of each value.
    attributes: []const Attribute = &.{},
    /// The states it declares, as `:disabled` and `:checked` read them:
    /// `.init(.{ .checked = on })`. A disabled element takes no click, no
    /// drag and not the focus, and paints its `disabled` look in place of
    /// its others. The pointer passes through it to what is around it,
    /// unless it declares a `cursor`.
    states: Tape.Selectable.States = .empty,

    /// What box it makes and how its children lay out: CSS's `display`. It
    /// comes last, though layout reads it, since among the layout fields it
    /// moves the small fields beside it, which costs every frame.
    display: Display = .flex,

    /// How it is placed: in flow, moved from there, or out of flow against
    /// a containing block. The positioning fields come after `display`, so
    /// that the fields every element sets keep their places.
    position: Position = .static,
    /// How far its edges stand inside its containing block's, for a
    /// `position` other than `static`, or null for `auto` on every side:
    /// `&.zero`, or a pointer as `grid_column` is.
    inset: ?*const Inset = null,
    /// Its level among the elements of its stacking context, which paint in
    /// ascending order and, within one level, in declaration order: CSS's
    /// `z-index`, with null for `auto`. A level makes the element a
    /// stacking context of its own when it is positioned or is an item of a
    /// flex or a grid container, which every child of a `flex` box is. The
    /// pointer takes the element drawn on top.
    z_index: ?i32 = null,
    /// What ends an anchored element besides the action `dismiss`. Any
    /// other element ignores it.
    dismiss: Dismiss = .none,
    /// Gives the first focusable element inside an anchored element the
    /// focus when it is first declared, and the focus goes back to where it
    /// was once it is gone. Any other element ignores it.
    autofocus: bool = false,

    /// Moves it to a side of its parent's content box, out of the flow of
    /// the blocks around it, when its parent stacks its children as blocks:
    /// CSS's `float`. Its width fits its content within that box unless it
    /// declares one. The fields of floats come last, so that the fields
    /// before them keep their places.
    float: Float = .none,
    /// The floats before it that it goes below: CSS's `clear`.
    clear: Clear = .none,

    /// What its lengths hold past their own fields: what a percentage of
    /// its width, height, margins, insets, limits and basis adds, as CSS
    /// computes `calc(50% - 20px)`, and the shares of its padding, or null
    /// for none. A pointer to a constant, as `transition` is, which must
    /// outlive the frame's layout. It comes last, so that the fields
    /// before it keep their places.
    lengths: ?*const Lengths = null,
    /// The fraction of its content box along the direction that `gap`
    /// adds, and across it that `line_gap` adds, as css-align-3 §8.1
    /// resolves a percentage gap: `gap: 5%` is a `gap` of 0 and a
    /// `gap_percent` of 0.05. While the content box is not known, as when
    /// layout measures what the element's content needs, a percentage adds
    /// nothing, as that section has it. A grid takes its gaps from its
    /// template instead. Each is kept in 16 bits, close to a ten
    /// thousandth of the box, so that the box, which every element copies,
    /// does not grow for what few elements set.
    gap_percent: f16 = 0,
    line_gap_percent: f16 = 0,

    /// How the columns of a table are sized: CSS's `table-layout`. The
    /// fields of tables come last, so that the fields before them keep
    /// their places, and a table reads them from its own element.
    table_layout: TableLayout = .auto,
    /// Whether a table's cells share their borders: CSS's
    /// `border-collapse`, or null for what the element around it hands
    /// down, as CSS inherits it (CSS 2.2 §17.6). A table inside no element
    /// that sets it keeps them apart.
    border_collapse: ?BorderCollapse = null,
    /// The space between a table's cells, in the separated model: CSS's
    /// `border-spacing`, or null for what the element around it hands down,
    /// as CSS inherits it (CSS 2.2 §17.6.1), and none at the outermost.
    border_spacing: ?BorderSpacing = null,
    /// Which side of the table a caption goes: CSS's `caption-side`, or
    /// null for what the element around it hands down, as CSS inherits it
    /// (CSS 2.2 §17.4.1). A caption inside no element that sets it goes on
    /// top. Any element may set it for the captions inside it.
    caption_side: ?CaptionSide = null,
    /// Whether an empty cell paints its background and border in the
    /// separated model: CSS's `empty-cells`, or null for what the element
    /// around it hands down, as CSS inherits it (CSS 2.2 §17.6.1.1). A cell
    /// inside no element that sets it shows.
    empty_cells: ?EmptyCells = null,
    /// How many columns a cell spans, as HTML's `colspan`, or how many a
    /// column or a group of columns with no column inside stands for, as
    /// HTML's `span`, or how many bases a ruby annotation stands over. CSS
    /// has no property for any.
    column_span: u16 = 1,
    /// How many rows a cell spans, as HTML's `rowspan`, within its group
    /// of rows.
    row_span: u16 = 1,
    /// Where a cell's content sits in its rows: CSS's `vertical-align` on a
    /// cell. An element inside a paragraph takes `Ui.alignInline` instead.
    vertical_align: VerticalAlign = .baseline,
    /// The fields that `with` put over the box, which a sheet read at run
    /// time takes as the element's own declarations even where they hold
    /// zui's default, as CSS takes a style attribute (css-cascade-5
    /// §style-attr). A field outside it is the element's own where it
    /// differs from its default: a box literal fills every field it does
    /// not name with the default, so the value alone cannot tell a field
    /// written at its default from one left. `attachedBit` names the bits.
    ///
    /// Bytes, not one integer, so that the set fills the six bytes at the
    /// end of the box that its alignment would leave empty, and the box
    /// keeps its size.
    attached: Attached = .empty,

    /// One bit for each entry of `attachable`.
    pub const Attached = std.bit_set.Array(u8, attachable.len);

    /// The fields that a sheet read at run time sets, and the parts of the
    /// border, which it sets one by one, in the order of the bits of
    /// `Attached`. The fields of one entry share a bit, as `clip` and
    /// `scroll` hold parts of one property.
    ///
    /// A field that holds an optional, such as `shadow` or `grid`, has no
    /// entry: any value but null is one the element set, so it holds over a
    /// sheet's rule with no bit, and null leaves it to the sheet. Without
    /// them the set fits in the box's spare bytes.
    pub const attachable = [_][]const []const u8{
        &.{"direction"},           &.{"align_main"},       &.{"align_cross"},      &.{"width"},
        &.{"height"},              &.{"padding"},          &.{"gap"},              &.{"line_gap"},
        &.{"reverse"},             &.{"wrap"},             &.{"align_content"},    &.{"align_self"},
        &.{"flex"},                &.{"order"},            &.{"margin"},           &.{"min_width"},
        &.{"max_width"},           &.{"min_height"},       &.{"max_height"},       &.{"aspect_ratio"},
        &.{"box_sizing"},          &.{"justify_self"},     &.{"background"},       &.{"border.widths"},
        &.{"border.color"},        &.{"border.styles"},    &.{"border.colors"},    &.{"radius"},
        &.{"opacity"},             &.{"backgrounds"},      &.{"filter"},           &.{"backdrop_filter"},
        &.{"blend"},               &.{"transform_origin"}, &.{"transform_style"},  &.{"perspective_origin"},
        &.{"backface_visibility"}, &.{"cursor"},           &.{ "clip", "scroll" }, &.{"display"},
        &.{"position"},            &.{"float"},            &.{"clear"},            &.{"table_layout"},
        &.{"vertical_align"},
    };

    /// The bit of `attached` that stands for `path`, a field of the box or
    /// a part of its border as `border.color`, or null for a field that no
    /// sheet sets, such as `id` or `hover`, or that holds an optional.
    pub fn attachedBit(comptime path: []const u8) ?usize {
        return comptime bit: {
            @setEvalBranchQuota(walk_quota * 4);
            for (attachable, 0..) |entry, i| {
                for (entry) |name| if (std.mem.eql(u8, name, path)) break :bit i;
            }
            break :bit null;
        };
    }

    /// Whether the element declares a position or a level, which is whether
    /// the tape keeps a `Tape.Position` for it.
    pub inline fn isPositioned(box: Box) bool {
        return box.position != .static or box.z_index != null;
    }

    /// Whether the element asks for anything past layout and paint, which is
    /// whether the tape keeps a `Tape.Target` for it. A disabled element
    /// asks for no click, drag, focus or look.
    pub inline fn isTarget(box: Box) bool {
        const takes_input = box.clickable or box.draggable or box.focusable or
            box.hover.isSet() or box.active.isSet() or box.focus.isSet();
        return (takes_input and !box.states.contains(.disabled)) or box.cursor != .auto or box.scrollable or
            box.key_context != .none or (box.scroll != .none and box.display != .contents);
    }

    /// How far its content box is inside its edge on each side: its border
    /// and then its padding.
    pub inline fn insets(box: Box) geometry.Edges {
        const widths = box.border.widths;
        return .{
            .top = widths.top + box.padding.top,
            .right = widths.right + box.padding.right,
            .bottom = widths.bottom + box.padding.bottom,
            .left = widths.left + box.padding.left,
        };
    }

    /// Whether the element declares anything past rows and columns, which
    /// is whether the tape keeps a `Tape.RareLayout` for it: whether a
    /// field of `Box` that the record copies by its name differs from its
    /// default, so that a field the record gains is tested with no line
    /// here. The test "a field that changes a box's record is one whose
    /// predicate keeps the record" in Tape.zig fails when one is left out.
    ///
    /// Four more terms keep a record for what it holds under another name
    /// or not at all. `Tape.RareLayout.Table` packs what a table takes from
    /// its element. Baselines and the alignments that read more than the
    /// direction are part of flexbox, though `align_cross` and `align_main`
    /// are in every layout. A clip takes away an item's automatic minimum,
    /// as the record's `context` says. A size of content is laid out by
    /// flexbox's code, though the record holds no size.
    pub inline fn hasRareLayout(box: Box) bool {
        // `Ui.open` runs this at compile time for a box known then, where each
        // field the loop visits costs about a hundred backward branches of the
        // caller's quota.
        @setEvalBranchQuota(1_000_000);
        const default: Box = .{};
        inline for (@typeInfo(Tape.RareLayout).@"struct".field_names) |name| {
            if (comptime !@hasField(Box, name)) continue;
            if (!isSame(@field(box, name), @field(default, name))) return true;
        }
        return box.clip or
            // The fields that `Tape.RareLayout.Table` packs.
            box.table_layout != .auto or box.border_collapse != null or box.caption_side != null or box.empty_cells != null or
            // A size of content in either size: its tag is 4 to 6, as `Sizing.Kind`
            // says, and every other tag is below 4, so one test of the two tags
            // together finds it, for less than a test of each.
            (@backingInt(@as(Sizing.Kind, box.width)) | @backingInt(@as(Sizing.Kind, box.height))) >= @backingInt(Sizing.Kind.min_content) or
            box.align_cross.isRare() or box.align_main.isRare();
    }

    /// Whether the element declares any of CSS grid, which is whether the
    /// tape keeps a `Tape.Grid` for it.
    pub inline fn isGrid(box: Box) bool {
        return box.grid != null or box.subgrid.isAny() or box.justify_self != .auto or
            isPlaced(box.grid_column) or isPlaced(box.grid_row);
    }

    /// Whether a placement names a line other than `auto`.
    inline fn isPlaced(placement: ?*const grid.Placement) bool {
        const found = placement orelse return false;
        return found.start != .auto or found.end != .auto;
    }

    /// Whether the element paints a shadow, a gradient or an opacity, which
    /// is whether the tape keeps a `Tape.Decor` for it. A disabled element
    /// whose `disabled` look sets a gradient paints one, and one that makes
    /// no box of its own paints none.
    pub inline fn hasDecor(box: Box) bool {
        return (box.shadow != null or box.gradient != null or box.opacity != 1 or
            (box.states.contains(.disabled) and box.disabled.gradient != null) or box.hasEffect()) and box.display != .contents;
    }

    /// Whether the element paints anything of `style/paint.zig`, or more
    /// than one shadow: a border that is not solid, an outline, background
    /// layers, shadows past the first, or an effect.
    pub inline fn hasEffect(box: Box) bool {
        return !box.border.styles.isSolid() or box.border.colors != null or box.outline != null or box.backgrounds.len != 0 or box.more_shadows != null or box.images != null or box.isGroup();
    }

    /// Whether what the element and everything inside it paint draws into a
    /// texture of its own first, which an effect then composites: a clip
    /// path, a filter, a backdrop filter, a mask, or a blend mode, which
    /// `isolate` counts as, since a blend inside may need a texture.
    pub inline fn isGroup(box: Box) bool {
        return box.clip_path != null or box.filter.len != 0 or box.backdrop_filter.len != 0 or (box.images != null and box.images.?.hasMask()) or box.blend != .normal;
    }

    /// Whether the element declares a transform, a 3D transform style, a
    /// perspective, a hidden back, a transition, an animation, or an origin
    /// for a transform or a perspective that a sheet may give it, which is
    /// whether the tape keeps a `Tape.Transform` for it. One that makes no
    /// box of its own has nothing to transform or animate.
    pub inline fn hasTransform(box: Box) bool {
        return (box.transform != null or box.transform_style != .flat or box.perspective != null or
            box.backface_visibility != .visible or box.transition != null or box.animation != null or
            !std.meta.eql(box.transform_origin, Origin{}) or !std.meta.eql(box.perspective_origin, Origin{}) or
            (box.lengths != null and box.lengths.?.hasOrigin())) and box.display != .contents;
    }

    /// Whether the element clips its children, which is whether the tape
    /// keeps a `Tape.Clip` for it. One that makes no box of its own clips
    /// nothing and scrolls nothing. One whose `display` is `none` keeps a
    /// clip that paint never opens, whose empty rectangle keeps the pointer
    /// from everything inside it, a mounted view included.
    pub inline fn isClip(box: Box) bool {
        return (box.clip or box.scroll != .none or box.display == .none) and box.display != .contents;
    }

    /// Whether the element declares anything that selectors read past its
    /// id, which is whether the tape keeps a `Tape.Selectable` for it.
    pub inline fn isSelectable(box: Box) bool {
        return box.tag != .none or box.classes.len != 0 or box.attributes.len != 0 or !box.states.eql(.empty);
    }

    /// The box with every field that `partial` sets put over it, so that a
    /// class and the fields an element adds read as one value:
    /// `classes.button.with(classes.danger).with(.{ .padding = .all(4) })`.
    ///
    /// Inside a struct of styles, such as `border` or `hover`, only the
    /// fields the partial sets change: `.with(.{ .border = .{ .color = c } })`
    /// keeps the box's border widths. Every other field is replaced whole.
    ///
    /// The fields the partial sets join `attached`, so that each holds over
    /// a sheet's normal rule even at zui's default, as a style attribute
    /// does.
    ///
    /// A merge whose values are all known at compile time folds into one
    /// constant where the compiler evaluates it: in a container-level
    /// declaration, or behind `comptime` in a body. Inline, so that a merge
    /// in a body with a partial known only at run time writes only the
    /// fields it sets.
    pub inline fn with(box: Box, partial: Partial(Box)) Box {
        @setEvalBranchQuota(walk_quota * 4 * @typeInfo(Box).@"struct".field_names.len);
        var result = overlay(Box, box, partial);
        // A class with no sums keeps the element's where it sets none of
        // their fields.
        if (partial.lengths) |over| if (over == null) if (box.lengths) |own| if (own.isLeftBy(partial)) {
            result.lengths = own;
        };
        var attached = box.attached;
        inline for (@typeInfo(Box).@"struct".field_names, @typeInfo(Box).@"struct".field_types) |name, Field| {
            if (comptime Field == Border) {
                inline for (@typeInfo(Border).@"struct".field_names) |part| {
                    if (comptime attachedBit(name ++ "." ++ part)) |bit| if (@field(partial.border, part) != null) attached.set(bit);
                }
            } else if (comptime !isStyles(Field)) {
                if (comptime attachedBit(name)) |bit| if (@field(partial, name) != null) attached.set(bit);
            }
        }
        if (partial.attached) |more| attached = attached.unionWith(more);
        result.attached = attached;
        return result;
    }
};

/// How many bytes a `Box` holds on a 64-bit target. Every element's
/// declaration copies a whole box, so a field kept inline costs every
/// element whether it sets the field or not. A group that most elements
/// leave unset goes out of line, behind a pointer to a constant as
/// `transition` is. A change of the size sets this number in the commit that
/// makes it, and the commit says why.
const box_size = 768;

comptime {
    if (@sizeOf(usize) == 8 and @sizeOf(Box) != box_size) @compileError(std.fmt.comptimePrint(
        "style.Box is {d} bytes, and box_size in src/style.zig records {d}. Put a group that most elements leave unset behind a pointer to a constant, as Box.transition is, since a feature costs nothing where it is not used (AGENTS.md, \"Speed is the point\"). If the size must change, set box_size to {d} in the commit that changes it, and say why in its message.",
        .{ @sizeOf(Box), box_size, @sizeOf(Box) },
    ));
}

/// A struct with the fields of `T` in the same order, each unset unless the
/// partial sets it. A partial of `Box` is a class: the fields it sets go
/// over a box with `Box.with`, and over another partial with `merge`.
///
/// A field whose type is one of `structs_of_styles`, such as `Border` or
/// `Look`, is a partial of that struct, so that a class sets only the fields
/// it names inside it. Every other field is set whole, a value such as
/// `geometry.Edges` or `Color` included, and is optional here and null
/// unless set. A field of `T` that is itself optional is doubly optional,
/// and a partial sets it to null with `@as(?F, null)`.
///
/// A partial of a struct of styles is made here and has no declarations, so
/// a class writes its fields, `.border = .{ .widths = .all(1) }`, and not a
/// constructor of the struct.
///
/// Made as `std.enums.EnumFieldStruct` makes its struct, in std/enums.zig,
/// and nested by a field's type, as `std.meta.eql` in std/meta.zig walks
/// into a field by its type.
pub fn Partial(comptime T: type) type {
    const info = @typeInfo(T).@"struct";
    @setEvalBranchQuota(walk_quota * info.field_names.len);
    var field_types: [info.field_names.len]type = undefined;
    var field_attrs: [info.field_names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (info.field_types, &field_types, &field_attrs) |Field, *field_type, *attrs| {
        if (isStyles(Field)) {
            field_type.* = Partial(Field);
            attrs.* = .{ .default_value_ptr = &@as(Partial(Field), .{}) };
        } else {
            field_type.* = ?Field;
            attrs.* = .{ .default_value_ptr = &@as(?Field, null) };
        }
    }
    return @Struct(.auto, null, info.field_names, &field_types, &field_attrs);
}

/// The backward branches the compiler may take for each field of a struct
/// that `Partial`, `merge` or `Box.with` walks, the structs of styles in it
/// included, as std/enums.zig sizes the quota of its own walks.
const walk_quota = 500;

/// The structs whose fields CSS sets one property at a time, as
/// `border-color` sets a border's color alone, and which a partial sets
/// field by field. A struct with constructors, such as `std.EnumSet`, is a
/// value that a partial sets whole.
const structs_of_styles = [_]type{ Border, Look };

/// Whether a field of type `T` holds a struct of styles.
fn isStyles(comptime T: type) bool {
    return for (structs_of_styles) |Styles| {
        if (T == Styles) break true;
    } else false;
}

/// The partial that sets what `over` sets, and what `under` sets where `over`
/// leaves a field unset, inside each struct of styles too. Classes compose
/// with it before they meet a box.
pub inline fn merge(comptime T: type, under: Partial(T), over: Partial(T)) Partial(T) {
    var result = under;
    const info = @typeInfo(T).@"struct";
    @setEvalBranchQuota(walk_quota * info.field_names.len);
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime isStyles(Field)) {
            @field(result, name) = merge(Field, @field(under, name), @field(over, name));
        } else if (@field(over, name)) |value| @field(result, name) = value;
    }
    return result;
}

/// `value` with every field that `partial` sets put over it, and inside
/// each struct of styles, the fields that its partial sets.
inline fn overlay(comptime T: type, value: T, partial: Partial(T)) T {
    var result = value;
    const info = @typeInfo(T).@"struct";
    @setEvalBranchQuota(walk_quota * info.field_names.len);
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime isStyles(Field)) {
            @field(result, name) = overlay(Field, @field(value, name), @field(partial, name));
        } else if (@field(partial, name)) |set| @field(result, name) = set;
    }
    return result;
}

/// Where a text may start a new row besides its hard line breaks. A text
/// wraps by default, as CSS's `white-space: normal` wraps one. A text that
/// leaves this at `auto` takes the `text-wrap-mode` of the `TextSpacing`
/// around it, which a sheet sets. One that sets `none` or `words` itself
/// ranks over a sheet's normal declarations and under an important one on
/// its element, as `text_wrap.Wrapping`'s `is_mode_important` says.
///
/// An enum with a default of its own and not an optional, so that a text
/// whose look is known only at run time copies it with no unwrap.
pub const Wrap = enum(u2) {
    /// As `words`, unless a sheet's `text-wrap-mode` that the text inherits
    /// says otherwise. The default, which counts as unset: the program
    /// never wrote it.
    auto,
    /// Nowhere. A text wider than its element runs past the far edge.
    none,
    /// Where Unicode's line breaking algorithm allows, which in most scripts
    /// is between words. A word wider than the element runs past the edge.
    words,

    /// Whether the text may start a row where its line breaking allows.
    pub fn isWrapping(wrap: Wrap) bool {
        return wrap != .none;
    }
};

/// How a text wraps as a sheet says it, which a text takes through its
/// `TextSpacing`: `text_wrap.Wrapping` and the values of its properties.
pub const text_wrap = @import("text/wrapping.zig");

/// One text element: what `Ui.write` and `Ui.print` take beside the text.
pub const Text = struct {
    /// Tells this element from its siblings across frames.
    id: Tape.Id = .none,

    /// The font, or null for what the enclosing elements hand down. The
    /// fields from here to `color` are those that `Inherited` names, and
    /// each one left null takes what the innermost element that set it
    /// gave, as CSS inherits them.
    font: ?text.Font = null,
    /// The weight, over that of the font, or null to keep the font's.
    weight: ?text.Font.Weight = null,
    /// The font size in logical pixels.
    size: ?f32 = null,
    /// The distance from one baseline to the next in logical pixels, 0
    /// for what the font's metrics give, or a number times the font size,
    /// as `line_height.times` writes it. Whatever it has beyond the font's
    /// ascent and descent goes half above the text and half below.
    line_height: ?f32 = null,
    color: ?Color = null,
    /// Where the text may start a new row: by default where Unicode's line
    /// breaking allows, and with `none` only at its hard line breaks.
    wrap: Wrap = .auto,
    /// What a row wider than the element does.
    overflow: Overflow = .visible,
    /// The most rows the text shows, or null for as many as it has. The
    /// rows past it are dropped, and with an `overflow` other than
    /// `visible` the last row shown ends in an ellipsis, whatever side
    /// `overflow` names, since what was dropped follows it.
    max_lines: ?u32 = null,
    /// The element is as high as its rows, which wrap at the width this
    /// gives it. A text whose width fits its content, as `auto` does, takes
    /// what css-sizing-3 gives a fit-content box: its widest row, but no
    /// more than the room its parent leaves it and no less than its longest
    /// word, so that it wraps wherever it is laid out. A text that does not
    /// wrap keeps its widest row.
    width: Sizing = .auto,

    /// The fields this text sets of those it would otherwise inherit.
    pub inline fn inherited(look: Text) Inherited {
        return .{ .font = look.font, .weight = look.weight, .size = look.size, .line_height = look.line_height, .color = look.color };
    }

    /// What a row of text wider than its element does. A new width cuts the
    /// row again in layout, and runs no body. The ellipsis is from the
    /// text's own font, and a row loses whole grapheme clusters to it,
    /// with the white space beside it. The start and the end are the
    /// row's in the order it reads, so that the start of a row that reads
    /// right to left is at its right.
    pub const Overflow = enum(u2) {
        /// It runs past the far edge.
        visible,
        /// It keeps the glyphs of its start that fit with an ellipsis
        /// after them.
        ellipsis,
        /// It keeps the glyphs of its end that fit with an ellipsis
        /// before them: `…ideo-2026.mp4`.
        ellipsis_start,
        /// It keeps as much of its start and of its end as fits around
        /// one ellipsis, each in about half the room: `holiday-v…2026.mp4`.
        ellipsis_middle,
    };
};

/// One icon element: what `Ui.icon` takes beside the icon. An icon draws in
/// one color and is a leaf of its own size, so it has only these.
pub const Icon = struct {
    /// Tells this element from its siblings across frames.
    id: Tape.Id = .none,
    /// The height in logical pixels, or null for the font size that the
    /// enclosing elements hand down, as an inline SVG one `em` tall takes.
    /// The width follows from the icon's proportions.
    size: ?f32 = null,
    /// The color, or null for the text color that the enclosing elements
    /// hand down, as CSS gives an inline SVG `currentColor`.
    color: ?Color = null,
};

/// The text properties an element hands down to the texts inside it, which
/// `Ui.styleText` sets. A null field keeps what the element above handed
/// down. zui resolves them as the body declares each text, so they cost
/// nothing after the declaration.
pub const Inherited = struct {
    font: ?text.Font = null,
    /// The weight, over that of the font, or null to keep the font's.
    weight: ?text.Font.Weight = null,
    /// The font size in logical pixels.
    size: ?f32 = null,
    /// The distance from one baseline to the next in logical pixels, 0
    /// for what the font's metrics give, or a number that multiplies the
    /// font size of each text inside, as `line_height.times` writes it.
    line_height: ?f32 = null,
    color: ?Color = null,
    /// The spacing and the case of the texts inside, or null to keep what
    /// the element above hands down. A spacing replaces the one handed down
    /// whole, as a font does. A pointer, so that elements that set none
    /// carry no spacing, to a value that outlives the frames until the body
    /// declares it again, as a constant does: `&.{ .letter_spacing = 2 }`.
    /// A restyle with no body reads it again.
    spacing: ?*const TextSpacing = null,

    /// Every inherited property with its value. The default is what a text
    /// takes when no element above it sets anything.
    pub const Resolved = struct {
        font: text.Font = .{},
        size: f32 = 14,
        /// 0 for what the font's metrics give, and below 0 a number, as
        /// `line_height` says.
        line_height: f32 = 0,
        color: Color = .rgb(0x000000),
        /// The spacing, as the window's table of spacings names it.
        spacing: text_spacing.Id = .none,

        /// The properties with those that `over` sets put over them. A
        /// weight goes over the font, whether `over` sets one or not. The
        /// spacing stays: only the window's table can name a new one,
        /// which `inherit.Groups.step` puts over it.
        pub inline fn with(resolved: Resolved, over: Inherited) Resolved {
            var font = over.font orelse resolved.font;
            if (over.weight) |weight| font.weight = weight;
            return .{
                .font = font,
                .size = over.size orelse resolved.size,
                .line_height = over.line_height orelse resolved.line_height,
                .color = over.color orelse resolved.color,
                .spacing = resolved.spacing,
            };
        }
    };
};

test Sizing {
    const box: Box = .{ .width = .fill };
    try std.testing.expectEqual(Sizing{ .grow = 1 }, box.width);
    try std.testing.expectEqual(Sizing{ .fit = .{} }, box.height);
}

test Text {
    const label: Text = .{ .size = 18 };
    try std.testing.expectEqual(Wrap.auto, label.wrap);
    try std.testing.expect(label.wrap.isWrapping());
    try std.testing.expectEqual(null, label.font);
    try std.testing.expectEqual(null, label.color);
    try std.testing.expectEqual(Sizing{ .fit = .{} }, label.width);
    try std.testing.expectEqual(Text.Overflow.visible, label.overflow);
    try std.testing.expectEqual(null, label.max_lines);
}

test "a box takes the fields a partial sets and keeps the others" {
    const base: Box = .{ .padding = .all(2), .background = .rgb(0x111111), .clickable = true };
    try std.testing.expectEqual(base, base.with(.{}));

    const over = base.with(.{ .background = .rgb(0x222222), .border = .{ .widths = .all(1) } });
    try std.testing.expectEqual(Color.rgb(0x222222), over.background);
    try std.testing.expectEqual(Border{ .widths = .all(1) }, over.border);
    try std.testing.expectEqual(base.padding, over.padding);
    try std.testing.expect(over.clickable);
}

test "a merge at compile time equals the same merge at run time" {
    const base: Box = comptime .{ .padding = .all(2), .background = .rgb(0x111111) };
    const danger: Partial(Box) = comptime .{ .background = .rgb(0xdc2626), .hover = .{ .background = .rgb(0xb91c1c) } };
    const at_compile_time = comptime base.with(danger).with(.{ .padding = .all(4) });
    // The partial reaches the run-time merge through a variable, so that
    // nothing can fold it into a constant.
    var runtime_danger = danger;
    _ = &runtime_danger;
    try std.testing.expectEqual(at_compile_time, base.with(runtime_danger).with(.{ .padding = .all(4) }));
    try std.testing.expectEqual(geometry.Edges.all(4), at_compile_time.padding);
    try std.testing.expectEqual(Color.rgb(0xdc2626), at_compile_time.background);
}

test "a class built in a comptime block is a value the compiler knows" {
    const button = comptime (Box{ .clickable = true }).with(.{ .background = .rgb(0x2563eb) }).with(.{ .padding = .all(4) });
    // Each of these is evaluated by the compiler, so this test does not
    // build unless the merges folded into a constant.
    comptime std.safety.assert(button.clickable);
    comptime std.safety.assert(button.background.b == 0xeb);
    comptime std.safety.assert(button.padding.left == 4);
}

test "a partial merged over another sets what a box would take from one after the other" {
    const base: Box = .{ .gap = 3, .background = .rgb(0x111111) };
    const under: Partial(Box) = .{ .background = .rgb(0x222222), .gap = 5, .clip = true };
    const over: Partial(Box) = .{ .background = .rgb(0x333333), .radius = .all(2) };
    const merged = merge(Box, under, over);
    try std.testing.expectEqual(base.with(under).with(over), base.with(merged));
    try std.testing.expectEqual(Color.rgb(0x333333), merged.background.?);
    try std.testing.expectEqual(5, merged.gap.?);
    try std.testing.expectEqual(null, merged.width);
}

test "a partial sets only the fields it names inside a struct of styles" {
    const edged: Partial(Box) = .{ .border = .{ .widths = .all(3), .color = .rgb(0x111111) }, .hover = .{ .background = .rgb(0x222222) } };
    const recolored: Partial(Box) = .{ .border = .{ .color = .rgb(0x333333) }, .hover = .{ .border_color = .rgb(0x444444) } };
    const box = (Box{}).with(edged).with(recolored);
    try std.testing.expectEqual(Border{ .widths = .all(3), .color = .rgb(0x333333) }, box.border);
    try std.testing.expectEqual(Look{ .background = .rgb(0x222222), .border_color = .rgb(0x444444) }, box.hover);
    try std.testing.expectEqual(box, (Box{}).with(merge(Box, edged, recolored)));
    // A value with a layout of its own is set whole.
    const padded = (Box{ .padding = .{ .top = 1, .right = 2, .bottom = 3, .left = 4 } }).with(.{ .padding = .all(5) });
    try std.testing.expectEqual(geometry.Edges.all(5), padded.padding);
    // A look's field that a partial sets to null goes back to what the
    // element declared.
    try std.testing.expectEqual(Look{ .border_color = .rgb(0x444444) }, box.with(.{ .hover = .{ .background = @as(?Color, null) } }).hover);
}

test "a box points at its grid lines, its insets and its outline, which a partial sets whole" {
    const outline: Outline = .{ .width = 2, .color = .rgb(0x111111) };
    const base: Box = .{ .grid_column = &.lines(1, 3), .inset = &.{ .top = .{ .fixed = 4 } }, .outline = &outline };
    // A partial that sets none keeps what the box points at, and one that
    // sets a placement replaces it whole, as it replaced the value whole
    // when the box held it.
    var padded = base.with(.{ .padding = .all(2) }).with(.{ .padding = .all(0) });
    // The padding the partials set is the element's own, which `attached`
    // names.
    try std.testing.expect(padded.attached.isSet(Box.attachedBit("padding").?));
    padded.attached = .empty;
    try std.testing.expectEqual(base, padded);
    const moved = base.with(.{ .grid_column = &.lines(2, 4), .grid_row = &.span(2), .inset = &.{ .left = .{ .fixed = 1 } } });
    try std.testing.expectEqual(grid.Placement.lines(2, 4), moved.grid_column.?.*);
    try std.testing.expectEqual(grid.Placement.span(2), moved.grid_row.?.*);
    try std.testing.expectEqual(Inset{ .left = .{ .fixed = 1 } }, moved.inset.?.*);
    try std.testing.expectEqual(&outline, moved.outline.?);
    // A partial sets one back to none with null, and an element in no grid
    // and with placements at `auto` keeps no grid record.
    try std.testing.expectEqual(null, moved.with(.{ .grid_column = @as(?*const grid.Placement, null) }).grid_column);
    try std.testing.expect(base.isGrid());
    try std.testing.expect(!(Box{ .grid_column = &.{} }).isGrid());
    // A merge of classes known at compile time folds to one constant.
    const folded = comptime (Box{}).with(.{ .inset = &.zero }).with(merge(Box, .{ .grid_row = &.lines(1, 2) }, .{ .outline = &.{ .width = 2 } }));
    comptime std.safety.assert(folded.inset.?.top.fixed == 0);
    comptime std.safety.assert(folded.grid_row.?.end.nth.index == 2);
}

test "a disabled box asks for no input and no look, and keeps its shape" {
    const button: Box = .{ .clickable = true, .focusable = true, .hover = .{ .background = .rgb(0x111111) } };
    try std.testing.expect(button.isTarget());
    const disabled = button.with(.{ .states = .init(.{ .disabled = true }) });
    try std.testing.expect(!disabled.isTarget());
    try std.testing.expect(disabled.with(.{ .cursor = .not_allowed }).isTarget());
    try std.testing.expect(!disabled.hasDecor());
    const fading: Gradient = .{ .from = .rgb(0x000000), .to = .rgb(0xffffff) };
    try std.testing.expect(disabled.with(.{ .disabled = .{ .gradient = fading } }).hasDecor());
    try std.testing.expect(!button.with(.{ .disabled = .{ .gradient = fading } }).hasDecor());
}

test "a partial of a struct with an optional field can set it to null" {
    const Look2 = Partial(Look);
    const look: Look = .{ .background = .rgb(0x111111) };
    const cleared: Look2 = .{ .background = @as(?Color, null) };
    try std.testing.expectEqual(@as(?Color, null), cleared.background.?);
    try std.testing.expectEqual(@as(??Color, null), (Look2{}).background);
    try std.testing.expect(look.isSet());
}

test "keyframes are split in the properties of which one sets some sides alone" {
    const left: Animatable.Side.Set = .initOne(.inset_left);
    const frames = [_]Keyframe{
        .{ .offset = 0, .inset = .{}, .padding = .{}, .unset = left.complement() },
        .{ .offset = 1, .margin = .{}, .radius = .all(4) },
    };
    try std.testing.expect(frames[0].setsSide(.inset_left));
    try std.testing.expect(!frames[0].setsSide(.inset_top));
    try std.testing.expect(!frames[0].setsSide(.margin_left));
    try std.testing.expect(frames[0].isSplit(.inset));
    try std.testing.expect(!frames[0].isSplit(.margin));
    const keyframes: Keyframes = .{ .name = "move", .frames = &frames };
    try std.testing.expectEqual(Animatable.Set.initMany(&.{ .inset, .padding }), keyframes.split());
    try std.testing.expectEqual([4]Animatable.Side{ .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left }, Animatable.Side.of(.radius).?);
    for (std.enums.values(Animatable.Side)) |side| try std.testing.expect(std.mem.findScalar(Animatable.Side, &Animatable.Side.of(side.whole()).?, side) != null);
}

test "resolved text properties take what a text sets over what it inherits" {
    const outer: Inherited.Resolved = (Inherited.Resolved{}).with(.{ .font = .{ .family = .serif }, .size = 20, .color = .rgb(0x102030) });
    const label = outer.with((Text{ .weight = .bold, .line_height = 24 }).inherited());
    try std.testing.expectEqual(text.Font{ .family = .serif, .weight = .bold }, label.font);
    try std.testing.expectEqual(20, label.size);
    try std.testing.expectEqual(24, label.line_height);
    try std.testing.expectEqual(Color.rgb(0x102030), label.color);
    // A font of its own replaces the inherited one, family and all.
    try std.testing.expectEqual(text.Font{ .family = .mono }, outer.with(.{ .font = .{ .family = .mono } }).font);
}

test {
    _ = FloatShape;
    _ = gap_rules;
    _ = Offset;
    _ = paint;
    _ = line_height;
    _ = shape;
    _ = text_spacing;
    _ = transform_function;
    _ = writing_mode;
}

/// Whether `a` holds what `b` holds, as `std.meta.eql` of std/meta.zig says,
/// but inlined into its caller at every level, so that comparing a box the
/// compiler knows with a default folds to a constant. Where the optimizer
/// declines to inline `std.meta.eql`, each nested or union field is a call.
inline fn isSame(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            inline for (info.field_names) |name| {
                if (!isSame(@field(a, name), @field(b, name))) return false;
            }
            return true;
        },
        .@"union" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            // An untagged union has no tag to unwrap, and fails to compile
            // here, as it does in `std.meta.eql`.
            if (@as(info.tag_type.?, a) != @as(info.tag_type.?, b)) return false;
            // On `b`, which is mostly a default the compiler knows, so that
            // only its own field is compared.
            return switch (b) {
                inline else => |value, tag| isSame(@field(a, @tagName(tag)), value),
            };
        },
        .optional => {
            const some_b = b orelse return a == null;
            const some_a = a orelse return false;
            return isSame(some_a, some_b);
        },
        .array => {
            inline for (a, b) |x, y| {
                if (!isSame(x, y)) return false;
            }
            return true;
        },
        .pointer => |info| return switch (info.size) {
            .slice => a.ptr == b.ptr and a.len == b.len,
            .one, .many, .c => a == b,
        },
        else => return a == b,
    }
}
