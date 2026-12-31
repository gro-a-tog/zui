//! One view's elements in declaration order, as struct-of-arrays columns.
//! An element stores in `end` the index one past its last descendant, so the
//! children of `n` start at `n + 1` and the next sibling of `c` is `end[c]`.
//! What few elements have lives in a list beside `nodes`, so that an element
//! which lacks it pays nothing for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const accessibility = @import("accessibility.zig");
const geometry = @import("geometry.zig");
const icon = @import("icon.zig");
const space = @import("space.zig");
const style = @import("style.zig");
const grid = @import("layout/grid.zig");
const grid_area = @import("layout/grid_area.zig");
const css_baseline = @import("layout/baseline.zig");
const block = @import("layout/block.zig");
const float = @import("layout/float.zig");
const css_columns = @import("layout/columns.zig");
const css_gaps = @import("layout/gaps.zig");
const line_balance = @import("layout/line_balance.zig");
const image_fit = @import("image/fit.zig");
const inline_layout = @import("layout/inline.zig");
const css_table = @import("layout/table.zig");
const css_clamp = @import("layout/clamp.zig");
const css_flows = @import("layout/flows.zig");
const hidden = @import("scroll/hidden.zig");
const scroll_origin = @import("layout/scroll_origin.zig");
const Paths = @import("path/Declared.zig");
const contour = @import("scene/contour.zig");
const covering = @import("scene/covering.zig");
const Decorations = @import("scene/text_decoration.zig").Declared;
pub const TextShadows = @import("scene/text_shadow.zig").Declared;
pub const CustomValues = @import("CustomValues.zig");
const position = @import("layout/position.zig");
const css_anchor = @import("layout/anchor.zig");
const text = @import("text.zig");
const Tape = @This();

/// A name the app gives an element or a mounted view. It is stable across
/// renders, and `none` means the element has no name.
pub const Id = enum(u64) {
    none = 0,
    _,

    /// An id from a name known at compile time.
    pub fn named(comptime name: []const u8) Id {
        return comptime @fromBackingInt(std.hash.Wyhash.hash(0, name) | 1);
    }

    /// An id from a number, for elements declared in a loop.
    pub fn index(i: u64) Id {
        return @fromBackingInt(std.hash.Wyhash.hash(1, std.mem.asBytes(&i)) | 1);
    }
};

/// The type of an element, as a type selector names it: `button` in
/// `button:hover`. `none` means the element declares no type.
pub const Tag = Atom(2);

/// A class of an element, as `.card` names it in a selector.
pub const Class = Atom(3);

/// A custom state of an element, as `:state(loading)` names it
/// (css-custom-state §state-pseudo). An element declares one among its
/// classes, as an atom that no class selector gives:
/// `.classes = &.{ .named("card"), Tape.custom_state.named("loading") }`.
pub const custom_state = struct {
    pub fn named(comptime name: []const u8) Class {
        return comptime fromName(name);
    }

    pub fn fromName(name: []const u8) Class {
        // The lowest bit keeps every name off `none`, as `Atom` does.
        return @fromBackingInt(std.hash.Wyhash.hash(5, name) | 1);
    }
};

/// A name that selectors match, as a hash of the name. `named` hashes a
/// literal at compile time and `fromName` bytes at run time to the same value,
/// so no table of names is shared. Each kind of name has its own seed, so a
/// tag and a class of the same name differ, and neither equals an `Id`.
fn Atom(comptime seed: u64) type {
    return enum(u64) {
        none = 0,
        _,

        const Self = @This();

        /// The atom of a name known at compile time.
        pub fn named(comptime name: []const u8) Self {
            return comptime fromName(name);
        }

        /// The atom of a name known only at run time.
        pub fn fromName(name: []const u8) Self {
            // The lowest bit keeps every name off `none`.
            return @fromBackingInt(std.hash.Wyhash.hash(seed, name) | 1);
        }
    };
}

/// An element's identity in its window: a hash of the owning view's key, the
/// parent element's key, and the element's `Id`, or its place among its
/// siblings when it has none.
pub const Key = enum(u64) { _ };

/// The key of an element whose parent has the key `parent`: named by `id`,
/// or by `ordinal`, its place among its siblings, when `id` is `none`. A
/// view's first element takes the view's key, `viewKey`, as its parent's.
pub fn hashKey(parent: Key, id: Id, ordinal: u32) Key {
    // An id has its lowest bit set, so a place shifted left never equals one.
    const salt = if (id != .none) @backingInt(id) else @as(u64, ordinal) << 1;
    // The constant keeps 0 from hashing to itself, which would give a first
    // child its parent's key.
    return @fromBackingInt(std.hash.int((@backingInt(parent) +% 0x9e3779b97f4a7c15) ^ salt));
}

/// The key of the view that the slot with `slot_key` mounts. It is not the
/// slot's own, which a box in the slot's place would hand its children.
pub fn viewKey(slot_key: Key) Key {
    return @fromBackingInt(~@backingInt(slot_key));
}

/// A box that a sheet's `::before`, `::after` or `::marker` makes. `Ui`
/// declares it as the first or the last child of its element
/// (css-pseudo-4 §generated-content), and a marker comes before `::before`.
pub const Generated = enum(u2) {
    before,
    after,
    marker,

    /// What its key mixes in where an element mixes in its id or its place:
    /// an even number past every place, which no id and no place gives, so
    /// that the box takes no place among its siblings and changes no key.
    fn salt(generated: Generated) u64 {
        return switch (generated) {
            .before => 0xffff_ffff_ffff_fffe,
            .after => 0xffff_ffff_ffff_fffc,
            .marker => 0xffff_ffff_ffff_fffa,
        };
    }
};

/// The key of the box that `generated` makes for the element whose key is
/// `element`.
pub fn generatedKey(element: Key, generated: Generated) Key {
    return @fromBackingInt(std.hash.int((@backingInt(element) +% 0x9e3779b97f4a7c15) ^ generated.salt()));
}

/// Which generated box the element at `node` of the columns `nodes` is, or
/// null for an element that a body declared. A generated box is a box
/// whose key is the one `generatedKey` gives for its parent's.
pub fn generatedOf(nodes: std.MultiArrayList(Element).Slice, node: u32) ?Generated {
    if (nodes.items(.kind)[node] != .box) return null;
    const up = nodes.items(.parent)[node];
    if (up == node) return null;
    const keys = nodes.items(.key);
    if (keys[node] == generatedKey(keys[up], .before)) return .before;
    if (keys[node] == generatedKey(keys[up], .after)) return .after;
    if (keys[node] == generatedKey(keys[up], .marker)) return .marker;
    return null;
}

/// The element that has the generated box at `node` of `nodes`, which for the
/// marker of a generated box is the one that has that box.
pub fn originOf(nodes: std.MultiArrayList(Element).Slice, node: u32) u32 {
    const parents = nodes.items(.parent);
    const up = parents[node];
    return if (generatedOf(nodes, up) == null) up else parents[up];
}

/// The boxes generated for the element at `node`, as indices into `nodes`,
/// by the tags of `Generated`.
pub fn generatedBoxes(nodes: std.MultiArrayList(Element).Slice, node: u32) [3]?u32 {
    var boxes: [3]?u32 = @splat(null);
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    if (kinds[node] != .box) return boxes;
    var at = node + 1;
    if (at < ends[node] and kinds[at] == .text) at += 1;
    if (at < ends[node] and generatedOf(nodes, at) == .marker) {
        boxes[@backingInt(Generated.marker)] = at;
        at = ends[at];
    }
    if (at < ends[node] and nodes.items(.parent)[at] == node and generatedOf(nodes, at) == .before) boxes[0] = at;
    var last: ?u32 = null;
    at = node + 1;
    while (at < ends[node]) : (at = ends[at]) last = at;
    if (last) |child| if (generatedOf(nodes, child) == .after) {
        boxes[1] = child;
    };
    return boxes;
}

/// An element of one tape. It is valid until the view renders again.
pub const Node = enum(u32) { root = 0, _ };

/// The `color_source` of a text or an icon that set its color itself, which
/// no look changes. It is past every element.
pub const own_color = std.math.maxInt(u32);

pub const Kind = enum(u8) {
    /// A container that arranges its children. `payload` is its
    /// `hit.Handle`: the pointer shape it declares, and whether it can be
    /// dragged.
    box,
    /// An icon. It is a leaf as large as it declared, and `payload` is its
    /// index in `icons`. It follows `box`, so that layout, which sizes both
    /// by their own rules, tells them from the other kinds in one compare.
    icon,
    /// A mounted child view. It is a leaf here, and `payload` is the index
    /// of the view.
    slot,
    /// A text. It is a leaf, and `payload` is its index in `texts`.
    text,
};

/// The columns layout reads, kept together so that its passes touch nothing
/// else.
pub const Layout = struct {
    direction: style.Direction,
    align_main: style.AlignMain,
    align_cross: style.AlignCross,
    width: style.Sizing,
    height: style.Sizing,
    /// The border and the padding on each side, which is how far the
    /// content box is inside the element's edge.
    padding: geometry.Edges,
    gap: f32,
    scroll: style.Scroll,

    /// The size along the lines of `mode`.
    pub fn along(layout: *const Layout, mode: style.WritingMode) style.Sizing {
        return if (mode.isVertical()) layout.height else layout.width;
    }
};

/// What an element declares of CSS grid: a template as a grid container,
/// the axes it takes from its parent as a subgrid, and its place in its
/// parent's grid. Few elements declare any, so it lives in `grids`.
pub const Grid = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    template: ?*const grid.Template = null,
    subgrid: grid.Axes = .{},
    column: grid.Placement = .{},
    row: grid.Placement = .{},
    justify_self: grid.SelfAlignment = .auto,
    /// The `justify-items` of a block container, which a child out of flow
    /// takes at its static position, or `auto` for `normal`.
    justify_items: grid.SelfAlignment = .auto,
    /// Written by layout: whether the element lays out a grid of its own, is a
    /// subgrid, or is only an item.
    role: Role = .item,
    /// Written by layout: whether a subgrid whose lines run across those of the
    /// grid it is in has its columns there as rows, and whether its rows run
    /// from the bottom of that up.
    is_turned: bool = false,
    is_upward: bool = false,
    /// Written by layout: whether the text of a turned one reads right to left.
    is_right_to_left: bool = false,
    layout: u32 = 0,
    first: u32 = 0,
    last: u32 = 0,
    /// Written by layout: the first of the boxes out of flow with an area in
    /// its grid, as an index into the `areas` of its scratch, or `none`.
    outs: u32 = none,
    /// Written by layout: the items that give its grid its baselines, as an
    /// index into the `edges` of `LayoutScratch.grid_edges`, or `none`.
    edges: u32 = none,

    pub const Role = enum(u2) { item, root, subgrid };

    /// The `grid` of an element that declared none of it.
    pub const none = std.math.maxInt(u32);

    /// What `box` declares for the element at `node`.
    pub inline fn init(node: u32, box: style.Box) Grid {
        return .{
            .node = node,
            .template = box.grid,
            .subgrid = box.subgrid,
            .column = if (box.grid_column) |placement| placement.* else .{},
            .row = if (box.grid_row) |placement| placement.* else .{},
            .justify_self = box.justify_self,
        };
    }
};

/// How many bytes a `RareLayout` holds on a 64-bit target. Every block,
/// flex item and part of a table under a sheet keeps one, which each restyle
/// copies and compares, so a field kept inline costs each of them whether it
/// sets the field or not. A group that most elements leave unset goes out of
/// line, as `lengths` does. A commit that changes the size sets this number
/// and says why.
const rare_layout_size = 152;

comptime {
    if (@sizeOf(usize) == 8 and @sizeOf(RareLayout) != rare_layout_size) @compileError(std.fmt.comptimePrint(
        "Tape.RareLayout is {d} bytes, and rare_layout_size in src/Tape.zig records {d}. Keep a group that most elements leave unset out of line, as RareLayout.lengths is, since a feature costs nothing where it is not used (AGENTS.md, \"Speed is the point\"). If the size must change, set rare_layout_size to {d} in the commit that changes it, and say why in its message.",
        .{ @sizeOf(RareLayout), rare_layout_size, @sizeOf(RareLayout) },
    ));
}

/// What an element declares of its layout past `Layout`: flexbox, box sizing,
/// `display`, floats, tables and `vertical-align`. Few elements declare any,
/// so it lives in `rare_layouts`. One with every field at its default lays
/// out as one without.
pub const RareLayout = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    display: style.Display = .flex,
    reverse: bool = false,
    wrap: style.FlexWrap = .nowrap,
    line_gap: f32 = 0,
    align_content: style.AlignContent = .stretch,
    align_self: style.AlignSelf = .auto,
    flex: style.Flex = .{},
    order: i32 = 0,
    margin: style.Margin = .{},
    min_width: style.Length = .auto,
    max_width: style.Length = .auto,
    min_height: style.Length = .auto,
    max_height: style.Length = .auto,
    /// As `style.Box.aspect_ratio` has it, or `calculated_ratio`.
    aspect_ratio: f32 = 0,
    box_sizing: style.BoxSizing = .border_box,
    /// The axes along which its size does not depend on its content, which
    /// a style sheet's `contain` and `container-type` give it.
    contain: Contain = .none,
    float: style.Float = .none,
    clear: style.Clear = .none,
    /// Whether its lines, its row and its columns run from right to left,
    /// which a style sheet's `direction` says.
    is_rtl: bool = false,
    /// What its lengths hold past their fields, as an index into the `lengths`
    /// of `LayoutScratch`, or `none`. In line they made every record 80 bytes
    /// larger, which every restyle copied and compared.
    lengths: u32 = none,
    /// Whether layout adds to its padding: the share of its containing
    /// block's width in its lengths, or what `align_content` moves the
    /// lines of a text by, which may be one where `alignsLines` says so.
    has_padding_share: bool = false,
    marks: Marks = .{},
    /// The formatting context its children lay out in by what it declares
    /// beside its `display` and its `scroll`.
    context: Context = .around,
    /// Written by layout: what the shares of its padding, and the borders of a
    /// table that collapse, added to the padding in its `Layout`, which layout
    /// and the cascade take away to read what the body declared. It lives in the
    /// record since a copy of a tape shares its `LayoutScratch`.
    padding_added: geometry.Edges = .{},
    /// The fractions of its content box that its gaps add, as
    /// `style.Box.gap_percent` and `line_gap_percent` say.
    gap_percent: f32 = 0,
    line_gap_percent: f32 = 0,
    /// What a table, a part of one or a caption declares, as the fields of
    /// `style.Box` of the same names say.
    table: Table = .{},
    border_spacing: style.BorderSpacing = .{},
    column_span: u16 = 1,
    row_span: u16 = 1,
    vertical_align: style.VerticalAlign = .baseline,

    /// The `flexbox` of an element that declared none of it, and the
    /// `lengths` of a record that holds none.
    pub const none = std.math.maxInt(u32);

    /// The record of element `node`, which declared none, that lays it out as
    /// it is without one, where `along` is its size along the lines around it.
    pub fn bare(nodes: std.MultiArrayList(Element).Slice, node: u32, along: style.Sizing) RareLayout {
        // A row shrinks an item without a record that fits its content.
        const is_shrinking = nodes.items(.layout)[nodes.items(.parent)[node]].direction == .row and along == .fit;
        return .{ .node = node, .flex = .{ .shrink = if (is_shrinking) 1 else 0 } };
    }

    /// Whether layout may have added to the padding of the element.
    pub fn hasAddedPadding(record: *const RareLayout) bool {
        return record.has_padding_share or !std.meta.eql(record.padding_added, .{});
    }

    /// `padding`, which the `Layout` of the element holds, as the body
    /// declared it.
    pub fn declaredPadding(record: *const RareLayout, padding: geometry.Edges) geometry.Edges {
        var declared = padding;
        inline for (@typeInfo(geometry.Edges).@"struct".field_names) |side| @field(declared, side) -= @field(record.padding_added, side);
        return declared;
    }

    /// Makes `used` of the padding in `layout`, of which the body declared
    /// `declared`, and notes what that adds.
    pub fn addPadding(record: *RareLayout, layout: *Layout, used: geometry.Edges, declared: geometry.Edges) void {
        inline for (@typeInfo(geometry.Edges).@"struct".field_names) |side| {
            @field(record.padding_added, side) = @field(used, side) - @field(declared, side);
            @field(layout.padding, side) = @field(declared, side) + @field(record.padding_added, side);
        }
    }

    /// What an element declares of the tables in it, with a bit for each
    /// property that CSS inherits which tells whether the element sets it. It
    /// is one byte, since every restyle copies and compares the record.
    pub const Table = bitpack struct(u8) {
        layout: style.TableLayout = .auto,
        has_border_collapse: bool = false,
        border_collapse: style.BorderCollapse = .separate,
        /// Whether `border_spacing` of the record is the element's own.
        has_border_spacing: bool = false,
        has_caption_side: bool = false,
        caption_side: style.CaptionSide = .top,
        has_empty_cells: bool = false,
        empty_cells: style.EmptyCells = .show,

        /// What `source` declares, a `style.Box` or a `Table` of the cascade.
        pub inline fn init(source: anytype) Table {
            return .{
                .layout = source.table_layout,
                .has_border_collapse = source.border_collapse != null,
                .border_collapse = source.border_collapse orelse .separate,
                .has_border_spacing = source.border_spacing != null,
                .has_caption_side = source.caption_side != null,
                .caption_side = source.caption_side orelse .top,
                .has_empty_cells = source.empty_cells != null,
                .empty_cells = source.empty_cells orelse .show,
            };
        }
    };

    pub const Context = enum(u2) {
        /// The one around it.
        around,
        /// One of its own.
        own,
        /// One of its own, as a scroll container has (css-overflow-3 §3.1),
        /// which has no automatic minimum either (css-flexbox-1 §4.5). A
        /// body's `clip` stands for `hidden`, so a box that sets it is one.
        scroll_container,
    };

    /// What few elements are, in one byte, since the next one would make every
    /// record four larger.
    pub const Marks = bitpack struct(u8) {
        /// Whether a `line-clamp` cuts its content, so that its floats make it
        /// no taller (css-overflow-4 §5.3.1). `InlineAlign.clamp` holds it.
        is_clamped: bool = false,
        /// Written by layout: whether the element is a paragraph with a float
        /// among its runs.
        holds_float: bool = false,
        /// Written by layout: whether a `margin-trim` around the paragraph cuts
        /// the margins at its start and at its end that collapse with its own.
        trims_lines_start: bool = false,
        trims_lines_end: bool = false,
        /// How its lines run. An element without a record is horizontal.
        lines: Lines = .horizontal_tb,
        /// Whether `setMode` gave it another `display` than the declared one.
        is_apart: bool = false,

        /// A writing mode, and for the two that set glyphs upright whether
        /// `text-orientation` lays them on their side, by which their lines have
        /// another baseline (css-writing-modes-4 §4.2).
        pub const Lines = enum(u3) {
            horizontal_tb,
            vertical_rl,
            vertical_lr,
            sideways_rl,
            sideways_lr,
            vertical_rl_sideways,
            vertical_lr_sideways,

            pub fn of(way: style.WritingMode, is_sideways: bool) Lines {
                return switch (way) {
                    .vertical_rl => if (is_sideways) .vertical_rl_sideways else .vertical_rl,
                    .vertical_lr => if (is_sideways) .vertical_lr_sideways else .vertical_lr,
                    inline else => |other| @field(Lines, @tagName(other)),
                };
            }

            pub fn isSideways(lines: Lines) bool {
                return lines == .vertical_rl_sideways or lines == .vertical_lr_sideways;
            }

            pub fn mode(lines: Lines) style.WritingMode {
                return switch (lines) {
                    .vertical_rl_sideways => .vertical_rl,
                    .vertical_lr_sideways => .vertical_lr,
                    inline else => |other| @field(style.WritingMode, @tagName(other)),
                };
            }

            /// Whether the baseline they stand on is the central one.
            pub fn isCentral(lines: Lines) bool {
                return lines == .vertical_rl or lines == .vertical_lr;
            }
        };
    };

    /// Its own `writing-mode`, or the one it inherits.
    pub inline fn writingMode(record: *const RareLayout) style.WritingMode {
        return record.marks.lines.mode();
    }

    /// Gives the element the writing mode `mode`, and one inside an element of
    /// another, `around`, a formatting context of its own
    /// (css-writing-modes-4 §3.2).
    pub fn setMode(record: *RareLayout, mode: style.WritingMode, around: style.WritingMode) void {
        const declared: style.Display = if (!record.marks.is_apart) record.display else switch (record.display) {
            .flow_root => .block,
            .inline_block => .@"inline",
            else => |display| display,
        };
        record.display = if (mode == around) declared else switch (declared) {
            .block => .flow_root,
            .@"inline" => .inline_block,
            else => declared,
        };
        record.marks.is_apart = record.display != declared;
        record.marks.lines = .of(mode, false);
    }

    /// The aspect ratio of an element that has none and a `calc-size()`
    /// over a size of content. Less than zero, it is no ratio, and layout
    /// finds either with one test.
    pub const calculated_ratio: f32 = -1;

    /// Whether an aspect ratio or a calculation makes a size of the
    /// element from another. It tests the bits, which costs layout less
    /// for each element than a comparison of floats.
    pub fn isDerived(record: *const RareLayout) bool {
        return !std.math.isPositiveZero(record.aspect_ratio);
    }

    /// Whether a calculation makes a size of an element that has no aspect
    /// ratio.
    pub fn isCalculated(record: *const RareLayout) bool {
        return std.math.signbit(record.aspect_ratio);
    }

    /// Whether every field but `node` has its default, as `std.meta.eql`
    /// compares them, but for a gap between lines that a sheet writes as
    /// zero (`style.columns.isNormal`), which is no default.
    pub fn isPlain(record: *const RareLayout) bool {
        const plain: RareLayout = comptime .{ .node = none };
        inline for (@typeInfo(RareLayout).@"struct".field_names) |name| {
            if (comptime std.mem.eql(u8, name, "node")) continue;
            if (comptime std.mem.eql(u8, name, "line_gap")) {
                if (!std.math.isPositiveZero(record.line_gap)) return false;
                continue;
            }
            if (!isDefault(&@field(record, name), @field(plain, name))) return false;
        }
        return true;
    }

    /// Whether `value` equals `default`. Known at compile time, a default
    /// makes each field one test against a constant, where `std.meta.eql`
    /// first puts both sides in memory.
    inline fn isDefault(value: anytype, comptime default: @TypeOf(value.*)) bool {
        switch (@typeInfo(@TypeOf(default))) {
            .@"struct" => |info| if (info.layout != .@"bitpack") {
                inline for (info.field_names) |name| {
                    if (!isDefault(&@field(value, name), @field(default, name))) return false;
                }
                return true;
            },
            else => {},
        }
        return std.meta.eql(value.*, default);
    }

    /// Whether an element whose `align_content` is `alignment` may be a text
    /// or a paragraph whose lines it moves, and no container that wraps.
    pub inline fn alignsLines(alignment: style.AlignContent, display: style.Display, wrap: style.FlexWrap) bool {
        return alignment != .stretch and (wrap == .nowrap or display.isBlock());
    }

    /// What `contain` keeps inside an element (css-contain-2 §3), and which
    /// margins of its children `margin-trim` cuts at its own edges (css-box-4
    /// §margin-trim).
    pub const Contain = bitpack struct(u16) {
        size: Size = .none,
        layout: bool = false,
        paint: bool = false,
        style: bool = false,
        /// Whether it starts a formatting context of its own and contains no
        /// layout, as a query container does (css-conditional-5
        /// §container-type).
        context: bool = false,
        /// Whether what is inside it is neither drawn nor reached, as under
        /// `content-visibility: hidden` (css-contain-2 §using-cv-hidden).
        skips_contents: bool = false,
        trims_start: bool = false,
        trims_end: bool = false,
        /// Not contained: the element is a picture that a sheet sizes, whose
        /// natural size `Lengths.contained` holds.
        is_replaced: bool = false,
        _: u6 = 0,

        pub const none: Contain = .{};

        /// Size containment, of css-contain-3 §containment-size and
        /// §containment-inline-size: along a contained axis, the element is
        /// sized as if it had no content.
        pub const Size = enum(u2) {
            none,
            /// The horizontal axis, which text runs along here.
            inline_size,
            size,
        };

        /// Whether it gives the element a formatting context of its own,
        /// which size containment alone does not.
        pub fn isIndependent(contain: Contain) bool {
            return contain.layout or contain.paint or contain.context;
        }
    };

    /// Whether the element is a picture that layout sizes, whose record then
    /// has lengths.
    pub fn isReplaced(record: *const RareLayout) bool {
        return record.contain.is_replaced;
    }

    /// Whether the children of a block container with this record, which
    /// scrolls as `scroll` says, lay out in the block formatting context
    /// around it and not in one of their own (CSS 2.2 §9.4.1).
    pub inline fn isInContext(record: *const RareLayout, scroll: style.Scroll) bool {
        return record.display.isPlainBlock() and scroll == .none and record.context == .around;
    }

    /// What `box` declares for the element at `node`, past its lengths,
    /// which `Tape.appendRareLayout` keeps. Inline, so that `Ui.open` hands
    /// over these fields alone and the box can stay in registers.
    pub inline fn init(node: u32, box: style.Box) RareLayout {
        return .{
            .node = node,
            .display = box.display.aligned(box.align_content),
            .reverse = box.reverse,
            .wrap = box.wrap,
            .line_gap = box.line_gap,
            .align_content = box.align_content,
            .align_self = box.align_self,
            .flex = box.flex,
            .order = box.order,
            .margin = box.margin,
            .min_width = box.min_width,
            .max_width = box.max_width,
            .min_height = box.min_height,
            .max_height = box.max_height,
            .aspect_ratio = if (box.lengths) |lengths| lengths.markRatio(box.aspect_ratio) else box.aspect_ratio,
            .box_sizing = box.box_sizing,
            .float = box.float,
            .clear = box.clear,
            .has_padding_share = (if (box.lengths) |lengths| lengths.hasPaddingShare() else false) or alignsLines(box.align_content, box.display, box.wrap),
            .context = if (box.clip) .scroll_container else .around,
            .gap_percent = box.gap_percent,
            .line_gap_percent = box.line_gap_percent,
            .table = .init(box),
            .border_spacing = box.border_spacing orelse .{},
            .column_span = box.column_span,
            .row_span = box.row_span,
            .vertical_align = box.vertical_align,
        };
    }
};

/// The columns paint reads.
pub const Paint = struct {
    background: geometry.Color,
    border_color: geometry.Color,
    border_widths: geometry.Edges,
    radius: geometry.Corners,
};

pub const Element = struct {
    kind: Kind,
    /// The parent's index. The root is its own parent.
    parent: u32,
    /// One past the last descendant.
    end: u32,
    key: Key,
    layout: Layout,
    paint: Paint,
    /// By kind: for a box, its `hit.Handle`. For a slot, the index of the
    /// mounted view. For a text, its index in `texts`, and for an icon, its
    /// index in `icons`. Read it only after checking `kind`.
    payload: u32,
    /// Written by layout: the element's box in the view's coordinates, in
    /// logical pixels, with its edges on device pixels.
    rect: geometry.Rect,
};

/// What an element of kind `text` shows, and how.
pub const Text = struct {
    /// Where the text starts in `bytes`, and how many bytes it has.
    start: u32,
    len: u32,
    font: text.Font,
    /// The font size in logical pixels.
    size: f32,
    /// The distance from one baseline to the next in logical pixels, or 0
    /// for what the font's metrics give.
    line_height: f32,
    color: geometry.Color,
    /// Where `color` comes from: the innermost element around the text that set
    /// a text color, as an index into `nodes`, or the root when none did, or
    /// `own_color` when the text set it itself. A look's `color` on that element,
    /// or on one between it and the text, colors it.
    color_source: u32 = 0,
    /// Which of `font`, `size`, `line_height` and `color` the text set
    /// itself. A restyle keeps those and takes the rest from the elements
    /// around it again.
    own: Own = .{},
    /// The spacing and the case the elements around it hand down, as the
    /// window's table of spacings names it, which `spacings` of the tape
    /// points at. A text sets none of its own.
    spacing: style.text_spacing.Id = .none,
    /// How UAX #9 reads the text: its resolved direction and the
    /// `unicode-bidi` it declared as a block.
    bidi: text.bidi.Properties = .{},
    wrap: style.Wrap,
    overflow: style.Text.Overflow = .visible,
    max_lines: ?u32 = null,
    /// Whether `content` holds the size of this text.
    has_content: bool = false,
    /// The shaped line of this text, as the last layout or paint found it.
    /// The next one hands it back and so finds the line without reading the
    /// bytes. It is for one scale, and `forgetLines` drops it.
    line: text.LineRef = .none,
    /// The frame in which the line was last marked as used. Once in a frame
    /// is enough, and later lookups in that frame only check that the line
    /// is still there.
    used: u32 = 0,
    /// The size of the text with only its hard line breaks, in logical
    /// pixels.
    content: geometry.Size = .{},
    /// Written by paint: the text's glyph records in its view's segment,
    /// from `first_record` up to `end_record`, which a look that colors the
    /// text rewrites. Both have `held_flag` set where the records are in the
    /// segment of a plane or of what the view hands to the view around it.
    first_record: u32 = 0,
    end_record: u32 = 0,
    /// What the text declared of `wrap`, `overflow` and `max_lines`, kept while
    /// the wrapping of its spacing puts its own over them. It fits in padding.
    declared: DeclaredCut = .{},

    /// Puts what `wrapping`, the wrapping of the text's spacing, says of how its
    /// rows are cut over what the text declared, which stays in `declared`. An
    /// ellipsis keeps the side the text declared, since no CSS value names one.
    /// Not for the anchor of a paragraph, whose lines the paragraph cuts.
    /// Asserts that `wrapping` leaves no strings of `text-overflow` to choose
    /// from, as `TextSpacing.wrappingAtEnd` gives it.
    pub fn wrapAs(run: *Text, wrapping: style.text_wrap.Wrapping) void {
        run.unwrap();
        if (wrapping.mode == .auto and wrapping.overflow == .unset and !wrapping.clamp.is_set) return;
        const declared: DeclaredCut = .{
            .is_wrapped = true,
            .wrap = run.wrap,
            .overflow = run.overflow,
            .is_clamped = run.max_lines == null and wrapping.clamp.lines != 0,
        };
        run.declared = declared;
        if (wrapping.mode != .auto) run.wrap = if (wrapping.isWrapping(declared.wrap)) .words else .none;
        switch (wrapping.overflow.atEnd(run.bidi.direction == .right_to_left)) {
            .unset => {},
            .clip => run.overflow = .visible,
            .ellipsis => if (run.overflow == .visible) {
                run.overflow = .ellipsis;
            },
            .ellipsis_left, .ellipsis_right, .strings => unreachable,
        }
        if (declared.is_clamped) {
            run.max_lines = wrapping.clamp.lines;
            if (wrapping.clamp.has_ellipsis and run.overflow == .visible) run.overflow = .ellipsis;
        }
    }

    /// Leaves the text no row until `unwrap`, as white space that all
    /// collapses makes no line (css-inline-3 §2.1). A text that declares
    /// `max_lines` keeps its rows. After `wrapAs`.
    pub fn dropRows(run: *Text) void {
        if (run.max_lines != null and !run.declared.is_clamped) return;
        if (!run.declared.is_wrapped) run.declared = .{ .is_wrapped = true, .wrap = run.wrap, .overflow = run.overflow };
        run.declared.is_clamped = true;
        run.max_lines = 0;
    }

    /// Gives the text back what it declared, where `wrapAs` put a
    /// wrapping over it.
    pub fn unwrap(run: *Text) void {
        const declared = run.declared;
        if (!declared.is_wrapped) return;
        run.wrap = declared.wrap;
        run.overflow = declared.overflow;
        if (declared.is_clamped) run.max_lines = null;
        run.declared = .{};
    }

    /// What `first_record` and `end_record` say of records that are not in the
    /// view's segment. No segment holds as many, so that every reader of that
    /// segment passes over the range.
    pub const held_flag: u32 = 1 << 31;

    /// What a text declared of how its rows are cut, as `wrapAs` keeps it.
    pub const DeclaredCut = bitpack struct(u8) {
        /// Whether `wrapAs` put a wrapping over the text's fields, so that
        /// the rest of these hold what it declared.
        is_wrapped: bool = false,
        /// Its `wrap`.
        wrap: style.Wrap = .auto,
        /// Its `overflow`.
        overflow: style.Text.Overflow = .visible,
        /// It declared no `max_lines`, and `max_lines` holds the clamp of
        /// the wrapping, or 0 after `dropRows`.
        is_clamped: bool = false,
        _: u2 = 0,
    };
};

/// A `::marker` text that paint draws as a shape in place of its glyph, as
/// css-counter-styles-3 §6.1 lets a user agent draw disc, circle, square and
/// the disclosure triangles.
pub const Bullet = struct {
    /// The text, as an index into `nodes`.
    node: u32,
    shape: Shape,

    pub const Shape = enum(u8) { disc, circle, square, disclosure_open, disclosure_closed };
};

/// What an element of kind `icon` draws, and in what color.
pub const Icon = struct {
    /// The picture, whose document outlives every frame that draws it.
    drawn: icon.Icon,
    color: geometry.Color,
    /// Where `color` comes from, as for a `Text`.
    color_source: u32 = 0,
    /// Whether the icon set its size and its color itself. Its size is the
    /// height of its element, which a restyle sets again when the icon takes
    /// the font size from around it.
    own: Own = .{},
    /// Written by paint: the icon's record in its view's segment, or
    /// `Target.no_record` when it draws nothing.
    record: u32 = Target.no_record,
};

/// What an element that lays its children out as a paragraph declared, an
/// inline formatting context of css-inline-3. Its first child is its anchor,
/// a text of no bytes in the paragraph's style, which is the strut of each
/// line and through which layout sizes the paragraph. Other texts are runs.
pub const Paragraph = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    key: Key,
    /// The anchor, as an index into `texts`.
    anchor: u32,
    text_align: inline_layout.TextAlign,
    /// The `unicode-bidi` of the paragraph as a block: `plaintext` or an
    /// override, or `normal`.
    unicode_bidi: text.bidi.UnicodeBidi = .normal,
    /// `inline_layout.Look.is_anonymous`.
    is_anonymous: bool = false,
};

/// What an element inside a paragraph declared of its place on the line, or
/// a block of its lines. An element that declares none sits on the baseline.
pub const InlineAlign = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    vertical_align: inline_layout.VerticalAlign = .baseline,
    /// The embedding or isolate an inline box opens, as CSS's
    /// `unicode-bidi` does on an inline box.
    unicode_bidi: text.bidi.UnicodeBidi = .normal,
    /// The `white-space-trim` of an inline box, an atomic inline or a
    /// paragraph.
    white_space_trim: text.white_space_trim.Trim = .none,
    /// The `wrap-inside` of an inline box.
    wrap_inside: style.text_wrap.Inside = .auto,
    /// The `box-decoration-break` of an inline box or of a block's lines.
    decoration_break: style.columns.Decoration = .slice,
    /// The `line-clamp` of a block whose `RareLayout.Marks.is_clamped` is set.
    clamp: style.text_wrap.Clamp = .unset,
};

/// The `max_lines` of a paragraph's anchor. No text asks for that many
/// rows, and an anchor's size goes the way of a text whose rows are cut,
/// so that a text of one run never tests for a paragraph.
pub const paragraph_lines = std.math.maxInt(u32);

/// Which of the inherited properties a text or an icon set itself, one bit
/// for each field of `style.Inherited`.
pub const Own = bitpack struct(u8) {
    font: bool = false,
    weight: bool = false,
    size: bool = false,
    line_height: bool = false,
    color: bool = false,
    _: u3 = 0,

    /// The properties `declared` sets. Inline, so that a text whose look the
    /// compiler knows stores a constant.
    pub inline fn of(declared: style.Inherited) Own {
        return .{
            .font = declared.font != null,
            .weight = declared.weight != null,
            .size = declared.size != null,
            .line_height = declared.line_height != null,
            .color = declared.color != null,
        };
    }
};

/// What an element declared with `Ui.styleText` of the properties its
/// descendants inherit, which a restyle with no body reads. A text and an
/// icon keep what they set themselves in their own row, as `Own`.
pub const Inherited = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    declared: style.Inherited,
    /// The direction it declared with `Ui.styleDirection` or a sheet gave it, or
    /// null. It is kept apart from `declared`, which the cascade compares for
    /// every element: in it, it made the sheet scenes 2% dearer.
    direction: ?text.bidi.Direction = null,
    /// The one of the two that it declared.
    declared_direction: ?text.bidi.Direction = null,
    /// The fields it put over its box with `style.Box.with`, which a sheet read
    /// at run time takes as its own declarations even where they hold zui's
    /// default. A list of its own cost every view that keeps its tape.
    attached: style.Box.Attached = .empty,
    /// The visibility it declared with `Ui.styleVisibility` or a sheet gave it,
    /// or null for what the elements around it hand down.
    visibility: ?style.Visibility = null,
    /// The visibility that a transition or an animation shows in its place, or
    /// null when none moves it.
    moved_visibility: ?style.Visibility = null,
    /// The one of the two that shows, or null for the one around the element. A
    /// hit test reads it of each record.
    shown_visibility: ?style.Visibility = null,
    /// Whether a sheet hides everything inside it, whatever visibility that
    /// declares, as `content-visibility: hidden` does.
    skips_contents: bool = false,
    /// The `pointer-events` a sheet gave it, or that it takes what the
    /// elements around it hand down.
    pointer_events: style.PointerEvents.Declared = .inherit,
    /// The `pointer-events` that a transition or an animation gives it in
    /// their place, or `inherit` when none moves them.
    moved_pointer_events: style.PointerEvents.Declared = .inherit,

    /// Has the element show `moved`, or what it declares where that is null.
    pub fn moveVisibility(record: *Inherited, moved: ?style.Visibility) void {
        record.moved_visibility = moved;
        record.shown_visibility = moved orelse record.visibility;
    }

    /// The `pointer-events` that hold for the element, or null for those of
    /// the one around it.
    pub fn shownPointerEvents(record: *const Inherited) ?style.PointerEvents {
        return record.moved_pointer_events.unwrap() orelse record.pointer_events.unwrap();
    }
};

/// An element that input can reach: what it declared past layout and paint.
/// Most elements declare none of it and have no target.
pub const Target = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    flags: Flags,
    hover: Look,
    active: Look,
    focus: Look,
    key_context: Id,
    /// Written by paint: the element's record in its view's segment. An
    /// element with a look always has one, so that the look has a record to
    /// rewrite and never has to move another.
    record: u32 = no_record,
    /// Written by paint, with `record`: what multiplies the alpha of the
    /// element's records, from its own opacity and the opacity of every
    /// element around it up to the innermost group.
    alpha: f32 = 1,
    /// Where the element stands in the order the keys move the focus
    /// through, as `Ui.tabIndex` gave it. It stands in the padding after
    /// `flags`, so a target keeps the room it had.
    tab_index: i16 = 0,

    /// The `record` of an element that paint has not reached or that has no
    /// look. It is past the end of every segment.
    pub const no_record = std.math.maxInt(u32);

    /// What a target keeps of a `style.Look`: the value of each field the look
    /// sets, and in `set` which those are, so that three looks stay small for
    /// every walk over the targets. `init` fails to compile when `style.Look`
    /// gains a field that this lacks.
    pub const Look = struct {
        background: geometry.Color = undefined,
        border_color: geometry.Color = undefined,
        shadow_color: geometry.Color = undefined,
        color: geometry.Color = undefined,
        gradient: style.Gradient = undefined,
        set: Set = .{},

        /// One flag for each field of `style.Look`, which says whether the
        /// look sets it.
        pub const Set = bitpack struct(u8) {
            background: bool = false,
            border_color: bool = false,
            shadow_color: bool = false,
            color: bool = false,
            gradient: bool = false,
            _: u3 = 0,
        };

        /// What a target keeps of `look`.
        pub inline fn init(look: style.Look) Look {
            var kept: Look = .{};
            inline for (@typeInfo(style.Look).@"struct".field_names) |name| {
                if (@field(look, name)) |value| {
                    @field(kept, name) = value;
                    @field(kept.set, name) = true;
                }
            }
            return kept;
        }

        /// The field `name` of the look this keeps, or null when the look
        /// does not set it.
        pub inline fn get(look: Look, comptime name: []const u8) @FieldType(style.Look, name) {
            return if (@field(look.set, name)) @field(look, name) else null;
        }

        /// Whether `a` and `b` set the same fields to the same values, as
        /// `eqlBits` compares them. A field that neither sets is undefined.
        fn eql(a: Look, b: Look) bool {
            if (a.set != b.set) return false;
            inline for (@typeInfo(style.Look).@"struct".field_names) |name| {
                if (@field(a.set, name) and !eqlBits(@field(a, name), @field(b, name))) return false;
            }
            return true;
        }
    };

    /// Sixteen bits that stand in the padding after `node`, so a target keeps
    /// its size.
    pub const Flags = bitpack struct(u16) {
        clickable: bool = false,
        /// The element has a hover look.
        hover: bool = false,
        /// The element has an active look, or a rule of the sheet reads `:active`
        /// on it.
        active: bool = false,
        /// The element has a focus look.
        focus: bool = false,
        focusable: bool = false,
        scrollable: bool = false,
        /// The element is a scroll container, which zui moves.
        scrolls: bool = false,
        /// A look of the element sets a color.
        tints: bool = false,
        /// The element is a box that declares a pointer shape or that it can be
        /// dragged, which its `payload` holds as a `hit.Handle`, so a hit test
        /// reads no other element's payload.
        handle: bool = false,
        /// The element declares a transition or an animation, which moves
        /// its record with no paint, as a look rewrites it.
        animates: bool = false,
        /// The element keeps the focus inside it, as `Ui.tabGroup` says.
        tab_group: bool = false,
        /// A drag drops its payload on the element, as `Ui.acceptDrops`
        /// says.
        droppable: bool = false,
        /// A sheet gives the element `pointer-events: auto`, so that the
        /// pointer on it reaches the elements around it that `none` passes
        /// over.
        restores: bool = false,
        /// A body asks whether a menu was asked for on the element, as
        /// `Ui.askedForMenu` does.
        menu: bool = false,
        _: u2 = 0,

        /// What makes an element take the pointer.
        pub const pointer: Flags = .{ .clickable = true, .hover = true, .active = true, .focusable = true, .handle = true, .droppable = true, .menu = true };

        /// The looks an element may have, and its motion, which rewrites
        /// its record as a look does.
        pub const looks: Flags = .{ .hover = true, .active = true, .focus = true, .animates = true };

        /// `looks`, and what says that one colors what is inside its element.
        pub const shown: Flags = .{ .hover = true, .active = true, .focus = true, .animates = true, .tints = true };

        /// Whether any flag of `wanted` is set.
        pub fn hasAny(flags: Flags, wanted: Flags) bool {
            return (@backingInt(flags) & @backingInt(wanted)) != 0;
        }

        /// The flags that both `flags` and `other` set.
        pub fn intersectWith(flags: Flags, other: Flags) Flags {
            return @fromBackingInt(@backingInt(flags) & @backingInt(other));
        }
    };

    /// What `box` declares for the element at `node`. Only a box holds a
    /// `hit.Handle`, so `Ui` clears the flag `handle` for any other kind.
    pub inline fn init(node: u32, box: style.Box) Target {
        return .{
            .node = node,
            .flags = .{
                .clickable = box.clickable,
                .hover = box.hover.isSet(),
                .active = box.active.isSet(),
                .focus = box.focus.isSet(),
                .focusable = box.focusable,
                .scrollable = box.scrollable,
                .scrolls = box.scroll != .none,
                .tints = box.hover.color != null or box.active.color != null or box.focus.color != null,
                .handle = box.cursor != .auto or box.draggable,
            },
            .hover = .init(box.hover),
            .active = .init(box.active),
            .focus = .init(box.focus),
            .key_context = box.key_context,
        };
    }
};

/// What an element paints past a background and a border: a shadow, a
/// gradient, an opacity under one, and a picture. Most elements have none
/// of it and no decor.
pub const Decor = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    opacity: f32,
    /// The picture the element draws over its background, which `Ui.image`
    /// gives it. An element that draws one always has a decor, so that it
    /// costs a tape that draws none nothing.
    image: ?Image = null,
    /// The path the element draws in its content box, as an index into
    /// `paths`, which `Ui.path` gives it, or `none`.
    path: u32 = none,
    /// Written by paint, for a decor whose opacity is under one: the
    /// product of its opacity and the opacity of every element around it up to
    /// the innermost group, which is 1 for one that opens a group.
    alpha: f32 = 1,
    /// Written by paint, for a decor whose opacity is under one, that is a
    /// group or that decorates text: the innermost element around this one
    /// that is one of those too, as an index into `decors`, or `none`.
    parent: u32 = none,
    /// Written by paint, for a decor that is a group or whose opacity is under
    /// one: the record that opens its group, `apart` where each part fades
    /// alone, or `none` where no paint decided since a fade started.
    opened: u32 = none,
    /// What it paints of `style/paint.zig`, which `style.Box.hasEffect`
    /// says it has.
    effect: Effect = .{},

    pub const none = std.math.maxInt(u32);
    pub const apart = none - 1;

    /// What `box` declares for the element at `node`.
    pub fn init(node: u32, box: style.Box) Decor {
        return .{ .node = node, .shadow = box.shadow, .gradient = box.gradient, .opacity = box.opacity, .effect = .init(box) };
    }

    /// Whether what the element and its descendants paint goes into a
    /// texture first, as `style.Box.isGroup` says.
    pub fn isGroup(decor: *const Decor) bool {
        return decor.effect.isGroup();
    }

    /// Whether the element shows something and fades or goes into a texture,
    /// each of which makes it a stacking context.
    pub fn isShownInGroup(decor: *const Decor) bool {
        return (decor.opacity != 1 and decor.opacity != 0) or decor.isGroup();
    }

    /// Whether the paint that reaches the end of the element opened a group
    /// for it.
    pub fn hasOpened(decor: *const Decor) bool {
        return decor.opened < apart and (decor.opacity != 1 or decor.isGroup());
    }
};

/// What lies over what comes before it in a tape, by its last layout: nothing,
/// boxes alone, or what an element or a text shows past the box around it.
pub const Overlaps = enum(u8) { unknown, none, boxes, spills };

/// What an element paints of `style/paint.zig`, its fields as `style.Box`
/// names them.
pub const Effect = struct {
    border_styles: style.BorderStyles = .solid,
    border_colors: ?style.BorderColors = null,
    outline: ?style.Outline = null,
    backgrounds: []const style.Background = &.{},
    /// The shadows past the first, as a pointer and a count that fit in
    /// padding, so a decor grows by eight bytes and not by a slice's sixteen.
    /// `moreShadows` gives them as a slice.
    more_shadows_ptr: [*]const style.Shadow = &[_]style.Shadow{},
    more_shadows_len: u32 = 0,
    clip_path: ?*const style.ClipPath = null,
    filter: []const style.Filter = &.{},
    backdrop_filter: []const style.Filter = &.{},
    images: ?*const style.Images = null,
    blend: style.Blend = .normal,
    /// The lines the element draws across the text inside it, as one past its
    /// index into the tape's `decorations`, or 0 for none. An index fits in
    /// padding: a decor 40 bytes larger cost `sheet apply` 0.09%.
    text_decoration: u16 = 0,

    pub fn init(box: style.Box) Effect {
        const more: []const style.Shadow = if (box.more_shadows) |shadows| shadows.list else &.{};
        return .{
            .border_styles = box.border.styles,
            .border_colors = box.border.colors,
            .outline = if (box.outline) |outline| outline.* else null,
            .backgrounds = box.backgrounds,
            .more_shadows_ptr = more.ptr,
            .more_shadows_len = @intCast(more.len),
            .clip_path = box.clip_path,
            .filter = box.filter,
            .backdrop_filter = box.backdrop_filter,
            .images = box.images,
            .blend = box.blend,
        };
    }

    /// The shadows past the first.
    pub fn moreShadows(effect: Effect) []const style.Shadow {
        return effect.more_shadows_ptr[0..effect.more_shadows_len];
    }

    pub fn isGroup(effect: Effect) bool {
        return (effect.clip_path != null and !effect.clip_path.?.is_clip) or effect.filter.len != 0 or effect.backdrop_filter.len != 0 or (effect.images != null and effect.images.?.hasMask()) or effect.blend.mixes();
    }

    /// Whether it filters the element or what is behind it.
    pub fn isFilter(effect: *const Effect) bool {
        return effect.filter.len != 0 or effect.backdrop_filter.len != 0;
    }

    /// Whether it makes the element a stacking context, as an effect that
    /// is a group does and `isolation` too (compositing-1 §isolation).
    pub fn isContext(effect: Effect) bool {
        return effect.isGroup() or effect.blend == .isolate;
    }
};

/// What an element declares of positioning and stacking: how it is placed,
/// its insets and its `z-index`. Few elements declare any, so it lives in
/// `LayoutScratch.position`.
pub const Position = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    position: style.Position,
    inset: style.Inset,
    z_index: ?i32,
    /// The alignment of the lines around it, which its static position
    /// follows where it is inline-level in a block container.
    text_align: inline_layout.TextAlign = .start,

    /// What `box` declares for the element at `node`.
    pub inline fn init(node: u32, box: style.Box) Position {
        return .{ .node = node, .position = box.position, .inset = if (box.inset) |inset| inset.* else .{}, .z_index = box.z_index };
    }
};

/// What an element that draws a picture draws, and how.
pub const Image = struct {
    /// The picture, as a slot of the window's `image.Store`, which keeps it
    /// while a tape names it.
    picture: u32,
    fit: image_fit.Fit,
    position: image_fit.Position,
    /// Multiplies every texel.
    tint: geometry.Color,
    /// Whether a pixel takes the nearest texel, as a sheet's
    /// `image-rendering` says.
    rendering: style.paint.Rendering = .auto,
    /// The sides the body left to the picture's size, which the cascade
    /// sizes again where a sheet sets the other side (`Styles.sizePicture`).
    left: Sides = .{},

    pub const Sides = bitpack struct(u8) {
        width: bool = false,
        height: bool = false,
        _: u6 = 0,
    };
};

/// What an element declares of CSS's shared 3D space: a transform, a
/// transform style or a perspective. Most elements declare none of it and
/// have no record.
pub const Transform = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    /// The element's transform, about `origin`, or null for none.
    matrix: ?space.Mat4,
    /// The whole transform where it takes shares of the element's box, of
    /// which `matrix` holds the functions before the first.
    sized: ?*const style.SizedTransform = null,
    origin: style.Pivot,
    /// The style it is drawn with, which is `flat` for an element that clips
    /// or whose opacity is under one, whatever it declared, as CSS's
    /// grouping properties make it.
    style: style.TransformStyle,
    perspective: ?f32,
    perspective_origin: style.Pivot,
    backface: style.BackfaceVisibility,
    /// Whether layout or paint containment makes it a stacking context and the
    /// containing block of what is placed inside it (css-contain-2
    /// §containment-layout).
    is_contained: bool = false,
    /// How the element moves to new values of what it declares, which
    /// `animation` reads when the body that declares it ends.
    transition: ?*const style.Transition,
    /// The animations it runs through keyframes, which `animation` reads as
    /// it reads `transition`.
    animation: ?*const style.Animation,
    /// Written by the take-in of the motions: the functions of the transform,
    /// where a transition of the sheet may start from them.
    functions: ?*const style.TransformList = null,
    /// What a sheet's individual transform properties give it, which
    /// css-transforms-2 §ctm applies before `matrix`.
    individual: style.Individual = .none,
    /// Written by paint: how the element's plane meets the planes around
    /// it, or `none` when the element draws in the plane around it.
    role: Role = .none,
    /// Written by paint: whether the element draws in the plane around it only
    /// while it rests, and has a plane of its own while it moves.
    rests: bool = false,
    /// Written by `scene.covering`: whether the element is a stacking context by
    /// what it declares of 3D space.
    makes_context: bool = false,
    /// Written by paint, for an element with a plane: the record of the
    /// innermost element around it with a plane, as an index into
    /// `transforms`, or `none`.
    outer: u32 = none,
    /// Written by paint, for an element with a plane: the plane's index
    /// among the planes of its view's segment.
    plane: u32 = none,

    pub const none = std.math.maxInt(u32);

    /// How a plane meets the planes around it, as css-transforms-2's 3D
    /// rendering contexts say.
    pub const Role = enum(u8) {
        /// No plane of its own.
        none,
        /// Starts a 3D rendering context with no plane around it.
        root,
        /// A 3D transformed element in the context of the plane around it,
        /// which is drawn back to front with the context's other planes.
        participant,
        /// A transformed element, or one that starts a context, inside a plane
        /// whose context it is not part of. It is drawn flat into that plane, and
        /// the planes of a context it starts are drawn there in paint order.
        flattened,
    };

    /// What `box` declares for the element at `node`.
    pub fn init(node: u32, box: style.Box) Transform {
        const groups = box.isClip() or box.opacity != 1;
        const lengths = box.lengths orelse &style.Lengths{};
        return .{
            .node = node,
            .matrix = box.transform,
            .origin = .init(box.transform_origin, lengths.transform_origin),
            .style = if (groups) .flat else box.transform_style,
            .perspective = box.perspective,
            .perspective_origin = .init(box.perspective_origin, lengths.perspective_origin),
            .backface = box.backface_visibility,
            .transition = box.transition,
            .animation = box.animation,
        };
    }

    /// Whether its transition or its animation moves `transform` or an
    /// individual transform, which gives the element a plane of its own while
    /// it does.
    pub fn movesTransform(transform: *const Transform) bool {
        if (transform.transition) |transition| if (transition.movesPlane()) return true;
        if (transform.animation) |animation| if (animation.setsPlane()) return true;
        return false;
    }
};

/// What an element declares for selectors to read past its id: its tag, its
/// classes, its attributes and its states. zui itself reads none of it. Most
/// elements declare none of it and have no record.
pub const Selectable = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    tag: Tag,
    states: States,
    /// Its classes in `classes`.
    classes: Run,
    /// Its attributes in `attributes`.
    attributes: Run,

    /// A state an element declares, as an input, a display or a location
    /// pseudo-class reads it. Hover, press and focus are not declared: the
    /// pointer and the focus know them by the element's key.
    pub const State = enum {
        disabled,
        checked,
        open,
        invalid,
        read_only,
        placeholder_shown,
        required,
        indeterminate,
        default,
        autofill,
        /// It has a range its value must lie in, and its value does.
        in_range,
        /// It has a range its value must lie in, and its value does not.
        out_of_range,
        /// It takes input, and its value is empty, as `:blank` of
        /// Selectors Level 5 reads it.
        blank,
        /// The user has changed its value and moved on, or the app asked
        /// to show its validity, as HTML's user validity says: `:user-valid`
        /// and `:user-invalid` match only an element in this state.
        interacted,
        /// It is a hyperlink, which `:link` and `:any-link` match.
        link,
        /// It is a hyperlink to a place the user has been, which `:visited`
        /// and `:any-link` match: the body declares it in place of `link`.
        visited,
        /// It is the target of the link the app last followed.
        target,
        modal,
        fullscreen,
        /// It is open in the top layer: an anchored element declares it
        /// with no word from its body, as `declarePopoverOpen` does.
        popover_open,
    };

    /// The states an element declares, one bit each.
    pub const States = std.EnumSet(State);

    /// A run of a list from `start` up to `end`, as `Ast.Node.SubRange` in
    /// std/zig/Ast.zig names a run of `extra_data`.
    pub const Run = struct {
        start: u32,
        end: u32,
    };
};

/// What an element declared with `Ui.describe` for a tool that reads the
/// window. A text and a slot need no record, as the tool finds them by
/// kind. While no tool listens, only what a copy of selected text reads has one.
pub const Accessible = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    role: accessibility.Role,
    states: accessibility.States,
    /// Where the name it declared is in `bytes`, or null when it declared
    /// none.
    name: ?Name,

    pub const Name = struct {
        start: u32,
        len: u32,
    };
};

/// An attribute an element declares, as the tape keeps it.
pub const Attribute = struct {
    name: Name,
    /// Where the value starts in `values`, and how many bytes it has.
    start: u32,
    len: u32,

    /// The name of an attribute, as `[type]` names it in a selector.
    pub const Name = Atom(4);
};

/// What an element declares for selectors, as `declaredBy` reads it back
/// from the tape. An element with no record declares nothing.
pub const Declared = struct {
    tag: Tag = .none,
    classes: []const Class = &.{},
    attributes: []const Attribute = &.{},
    states: Selectable.States = .empty,
    /// The bytes that the values of `attributes` are in.
    values: []const u8 = "",

    /// Whether the element has `class`.
    pub fn hasClass(declared: Declared, class: Class) bool {
        return std.mem.findScalar(Class, declared.classes, class) != null;
    }

    /// The value of the first attribute named `name`, or null when the
    /// element declares none by that name.
    pub fn attribute(declared: Declared, name: Attribute.Name) ?[]const u8 {
        for (declared.attributes) |declared_attribute| {
            if (declared_attribute.name == name) return declared.values[declared_attribute.start..][0..declared_attribute.len];
        }
        return null;
    }
};

/// An element that clips its children: a scroll container, or a box that
/// declared `clip`. A render that declares the element again under the same
/// key takes over its scroll offset.
pub const Clip = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    key: Key,
    /// The innermost clip around this one, as an index into `clips`, or
    /// `none`.
    parent: u32,
    scroll: style.Scroll,
    /// What css-scrollbars-1's `scrollbar-width` asks of the bars the window
    /// draws over the clip. It fits in the padding after `scroll`: at 96 bytes
    /// a clip made a scroll of the benchmark's table 2% dearer.
    scrollbar: style.ScrollbarWidth = .auto,
    /// Written by paint: whether the element's padding edge has a curve, which
    /// cuts what the clip holds and keeps the pointer from it outside the curve
    /// (css-backgrounds-3 §corner-clipping). The radii are the element's.
    is_round: bool = false,
    edge: Edge = .{},
    /// How far the children are moved up and to the left, in logical
    /// pixels. Paint keeps it between zero and what `content` allows.
    offset: geometry.Point = .{},
    /// Written by paint: the element's box less its border, or what `edge`
    /// says, which nothing inside draws outside of, in the view's coordinates.
    rect: geometry.Rect = .{},
    /// Written by paint: the size of a box at the corner of `rect` that
    /// holds the children unmoved and the padding after them. It is never
    /// smaller than `rect`, and the offset reaches at most the difference.
    content: geometry.Size = .{},
    /// The rows of the virtual list this clip belongs to, or null for any
    /// other clip.
    list: ?List = null,

    /// Where a clip that does not scroll cuts.
    pub const Edge = bitpack struct(u8) {
        kind: enum(u2) {
            /// Its element's padding edge.
            padding,
            /// The box around its table and the captions of the table.
            table,
            /// Where its element's `style.Lengths.clip_margin` says.
            margin,
            /// It cuts everything inside it away.
            nothing,
        } = .padding,
        /// Whether it leaves whole what reaches past its left and right edges.
        is_open_across: bool = false,
        /// Whether it leaves whole what reaches past its top and bottom edges.
        is_open_down: bool = false,
        /// Whether it is no scroll container along x. `overflow: clip` makes
        /// none, and `overflow: hidden` one that no person can scroll
        /// (css-overflow-3 §3.1). Both cut the same.
        is_fixed_across: bool = false,
        /// Whether it is no scroll container along y.
        is_fixed_down: bool = false,
        /// The room that its element's padding holds for the vertical bar
        /// (css-overflow-3 §5.2).
        gutter: style.ScrollbarGutter = .auto,

        pub fn isOpen(edge: Edge) bool {
            return edge.is_open_across or edge.is_open_down;
        }

        /// Whether it is the whole of its element's padding edge.
        pub fn isPlain(edge: Edge) bool {
            var cut = edge;
            cut.is_fixed_across = false;
            cut.is_fixed_down = false;
            cut.gutter = .auto;
            return cut == Edge{};
        }
    };

    pub const none = std.math.maxInt(u32);

    comptime {
        // Every hit test inside a clip walks it, so a larger clip costs a scroll.
        std.safety.assert(@sizeOf(Clip) == 88);
    }

    /// The offset as it is drawn: on the nearest device pixel at `scale`,
    /// so that moved edges stay sharp.
    pub fn placed(clip: Clip, scale: f32) geometry.Point {
        return .{ .x = @round(clip.offset.x * scale) / scale, .y = @round(clip.offset.y * scale) / scale };
    }

    /// Whether `point`, in the coordinates of `rect`, is inside the curve
    /// of the padding edge of the clip's element, which holds every point
    /// of a clip with square corners. With `rect`, it is what the clip
    /// lets the pointer through. `tape` is the clip's.
    pub fn isInCurve(clip: *const Clip, tape: *const Tape, point: geometry.Point) bool {
        return !clip.is_round or isInCurveOf(tape, clip, point);
    }

    /// The largest offset the content allows.
    pub fn limit(clip: Clip) geometry.Point {
        return .{
            .x = if (clip.scroll.isHorizontal()) @max(clip.content.w - clip.rect.w, 0) else 0,
            .y = if (clip.scroll.isVertical()) @max(clip.content.h - clip.rect.h, 0) else 0,
        };
    }

    /// `offset` as far as the content allows.
    pub fn clamp(clip: Clip, offset: geometry.Point) geometry.Point {
        const most = clip.limit();
        return .{ .x = std.math.clamp(offset.x, 0, most.x), .y = std.math.clamp(offset.y, 0, most.y) };
    }

    /// The offset nearest to this clip's that shows `rect` whole along the axes
    /// the clip scrolls, or its top and left edge where it is larger than the
    /// clip. `rect` is in the coordinates of the clip's own `rect`, before the
    /// offset moves anything, and `clamp` keeps the result within the content.
    pub fn reveal(clip: Clip, rect: geometry.Rect) geometry.Point {
        var offset = clip.offset;
        if (clip.scroll.isHorizontal()) offset.x = nearest(offset.x, rect.x - clip.rect.x, (rect.x + rect.w) - (clip.rect.x + clip.rect.w));
        if (clip.scroll.isVertical()) offset.y = nearest(offset.y, rect.y - clip.rect.y, (rect.y + rect.h) - (clip.rect.y + clip.rect.h));
        return offset;
    }

    /// The length nearest to `offset` between `least` and `most`, or `most`
    /// where `least` passes it.
    fn nearest(offset: f32, most: f32, least: f32) f32 {
        if (offset > most) return most;
        if (offset < least) return @min(least, most);
        return offset;
    }
};

/// The rows of a virtual list: a scroll container whose children are rows,
/// of which its body declares only a run: those that show, one more on each
/// side, and `overscan` more. A scroll of up to `overscan` rows either way
/// runs no body.
pub const List = struct {
    /// How many rows the list has.
    count: u32,
    /// The height of every row, in logical pixels, or zero for a list of
    /// rows of different heights, which src/measured_list.zig measures.
    row_height: f32,
    /// How many rows the body declares on each side past those that show and
    /// the one beyond them.
    overscan: u32,
    /// How far below the top of the clip, in its content, the first row
    /// starts: the container's padding, since the clip is inside its border.
    lead: f32,
    /// The rows the body declared.
    rows: Rows = .{},
    /// For rows of different heights: the least and the most offset at
    /// which the rows declared hold those that show and the one past each
    /// edge, in the clip's content, as the paint that measured them found.
    reach_top: f32 = 0,
    reach_bottom: f32 = 0,

    /// A run of rows by index: from `first` up to `end`, as
    /// `Ast.SubRange` in std/zig/Ast.zig names a run of `extra_data`.
    pub const Rows = struct {
        first: u32 = 0,
        end: u32 = 0,
    };

    /// The rows that show, whole or in part, in a clip `extent` high whose
    /// content is scrolled down by `offset`.
    pub fn shown(list: List, offset: f32, extent: f32) Rows {
        const count: f32 = @floatFromInt(list.count);
        // An offset kept from before the list had fewer rows may pass the
        // last row. The padding after the rows is left out, which shows a
        // row more at the top and never one less.
        const most = @max(list.lead + (count * list.row_height) - extent, 0);
        const from = std.math.clamp(offset, 0, most);
        const top = std.math.clamp(@floor((from - list.lead) / list.row_height), 0, count);
        const bottom = std.math.clamp(@ceil((from + extent - list.lead) / list.row_height), top, count);
        return .{ .first = @trunc(top), .end = @trunc(bottom) };
    }

    /// The rows a body declares for a clip `extent` high whose content is
    /// scrolled down by `offset`.
    pub fn window(list: List, offset: f32, extent: f32) Rows {
        const rows = list.shown(offset, extent);
        const margin = list.overscan +| 1;
        return .{ .first = rows.first -| margin, .end = @min(rows.end +| margin, list.count) };
    }

    /// Whether the rows the body declared hold the rows that show in a clip
    /// `extent` high whose content is scrolled down by `offset`, and the row
    /// past each edge.
    pub fn covers(list: List, offset: f32, extent: f32) bool {
        if (list.row_height == 0) return offset >= list.reach_top and offset + extent <= list.reach_bottom;
        const rows = list.shown(offset, extent);
        return list.rows.first <= rows.first -| 1 and @min(rows.end +| 1, list.count) <= list.rows.end;
    }

    /// The index of the row whose box holds `y`, a height in the clip's
    /// content, or null when no row does.
    pub fn rowAt(list: List, y: f32) ?u32 {
        const row = @floor((y - list.lead) / list.row_height);
        if (row < 0 or row >= @as(f32, @floatFromInt(list.count))) return null;
        return @trunc(row);
    }
};

nodes: std.MultiArrayList(Element) = .empty,
/// One for each element of kind `text`, in declaration order.
texts: std.ArrayList(Text) = .empty,
/// The text of every text element, end to end. The view's body may free or
/// change what it declared a text from as soon as it returns.
bytes: std.ArrayList(u8) = .empty,
/// One for each element of kind `icon`, in declaration order.
icons: std.ArrayList(Icon) = .empty,
/// The texts and the bytes of the render before this one. A text that
/// stands at the same place with the same bytes, font, size and line height
/// takes over the line and the size found for it then.
last_texts: std.ArrayList(Text) = .empty,
last_bytes: std.ArrayList(u8) = .empty,
/// The elements that input can reach, in declaration order.
targets: std.ArrayList(Target) = .empty,
/// The elements that declare anything selectors read, in declaration order.
selectables: std.ArrayList(Selectable) = .empty,
/// The classes and the attributes of those elements, each element's in one
/// run, and the attributes' values end to end. They empty at a render's
/// first record, so a render that declares none leaves an earlier one's.
classes: std.ArrayList(Class) = .empty,
attributes: std.ArrayList(Attribute) = .empty,
values: std.ArrayList(u8) = .empty,
/// The elements that clip their children, in declaration order, and those
/// of the render before, whose offsets a render takes over.
clips: std.ArrayList(Clip) = .empty,
last_clips: std.ArrayList(Clip) = .empty,
/// What elements declared of their layout past `Layout`.
rare_layouts: std.ArrayList(RareLayout) = .empty,
/// What elements declared of CSS grid.
grids: std.ArrayList(Grid) = .empty,
/// What layout keeps for the rare layouts and the grids, or null for a tape
/// that never had one. Behind a pointer, its 160 bytes cost other tapes 8.
layout_scratch: ?*LayoutScratch = null,
/// One past the last element that was ever a picture that layout sizes, or 0
/// for a tape that had none and for a copy of one.
pictures_end: u32 = 0,
/// What stays true of the tape from one render to the next.
lasting: Lasting = .{},
/// The window's spacings, which the `spacing` of a text names, or null
/// while no text of the tape names one. The window keeps the table where
/// it is for as long as the tape lives.
spacings: ?*const style.text_spacing.Table = null,
/// The elements that paint a shadow, a gradient or an opacity, in
/// declaration order.
decors: std.ArrayList(Decor) = .empty,
/// The elements that declare a transform, a transform style or a
/// perspective, or null for a tape that never had one. Behind a pointer,
/// since a tape 24 bytes larger cost a scroll 12 instructions of 1,841.
transforms: ?*std.ArrayList(Transform) = null,
/// The paths the elements draw, or null for a tape that never had one,
/// behind a pointer as `transforms` is. `Ui.path` empties it at a render's
/// first path, since emptying it with the tape cost `table past` 0.11%.
paths: ?*Paths = null,
/// The decorations the elements draw across their text, in declaration
/// order, or null for a tape that never had one, behind a pointer as
/// `paths` is, and emptied at a render's first decoration as they are.
decorations: ?*Decorations = null,
/// The shadows a sheet gives the texts inside the elements, or null for a
/// tape that never had one, behind a pointer as `decorations` is. The
/// cascade writes them, so they stay with the tape while a body declares.
text_shadows: ?*TextShadows = null,
/// The elements that described themselves for a tool that reads the window,
/// in declaration order.
accessibles: std.ArrayList(Accessible) = .empty,
/// The elements that declared what their descendants inherit, in
/// declaration order.
inherited: std.ArrayList(Inherited) = .empty,
/// The custom properties the elements declared with `Ui.setCustom`, or null
/// for a tape that never had one. A tape that has them has a list of
/// transforms too, so `clearRetainingCapacity` empties them behind its
/// test for transforms.
customs: ?*CustomValues = null,
/// The `::marker` texts of the tape that paint draws as shapes, or null for
/// a tape that never had one. It gives the tape a list of transforms too,
/// so that only the walk of a tape that has one paints its bullets.
bullets: ?*std.ArrayList(Bullet) = null,

pub const empty: Tape = .{};

pub fn deinit(tape: *Tape, gpa: Allocator) void {
    tape.nodes.deinit(gpa);
    tape.texts.deinit(gpa);
    tape.bytes.deinit(gpa);
    tape.icons.deinit(gpa);
    tape.last_texts.deinit(gpa);
    tape.last_bytes.deinit(gpa);
    tape.targets.deinit(gpa);
    tape.selectables.deinit(gpa);
    tape.classes.deinit(gpa);
    tape.attributes.deinit(gpa);
    tape.values.deinit(gpa);
    tape.clips.deinit(gpa);
    tape.last_clips.deinit(gpa);
    tape.rare_layouts.deinit(gpa);
    tape.grids.deinit(gpa);
    if (tape.layout_scratch) |scratch| {
        scratch.deinit();
        gpa.destroy(scratch);
    }
    tape.decors.deinit(gpa);
    if (tape.transforms) |transforms| {
        transforms.deinit(gpa);
        gpa.destroy(transforms);
    }
    tape.accessibles.deinit(gpa);
    tape.inherited.deinit(gpa);
    if (tape.paths) |paths| {
        paths.deinit(gpa);
        gpa.destroy(paths);
    }
    if (tape.decorations) |decorations| {
        decorations.deinit(gpa);
        gpa.destroy(decorations);
    }
    if (tape.text_shadows) |shadows| {
        shadows.deinit(gpa);
        gpa.destroy(shadows);
    }
    if (tape.customs) |customs| {
        customs.deinit(gpa);
        gpa.destroy(customs);
    }
    if (tape.bullets) |bullets| {
        bullets.deinit(gpa);
        gpa.destroy(bullets);
    }
    tape.* = undefined;
}

/// Empties the tape for the next run of its view's body. The texts and the
/// clips it held become those of the render before.
pub fn clearRetainingCapacity(tape: *Tape) void {
    std.mem.swap(std.ArrayList(Text), &tape.texts, &tape.last_texts);
    std.mem.swap(std.ArrayList(u8), &tape.bytes, &tape.last_bytes);
    std.mem.swap(std.ArrayList(Clip), &tape.clips, &tape.last_clips);
    tape.clips.clearRetainingCapacity();
    tape.nodes.clearRetainingCapacity();
    tape.texts.clearRetainingCapacity();
    tape.bytes.clearRetainingCapacity();
    tape.icons.clearRetainingCapacity();
    tape.selectables.clearRetainingCapacity();
    tape.targets.clearRetainingCapacity();
    tape.decors.clearRetainingCapacity();
    if (tape.transforms) |transforms| {
        transforms.clearRetainingCapacity();
        if (tape.positionScratch()) |positions| positions.records.clearRetainingCapacity();
        if (tape.paragraphScratch()) |paragraphs| {
            paragraphs.declared.clearRetainingCapacity();
            paragraphs.alignments.clearRetainingCapacity();
        }
        if (tape.customs) |customs| customs.clearRetainingCapacity();
    }
    tape.accessibles.clearRetainingCapacity();
    tape.inherited.clearRetainingCapacity();
    tape.rare_layouts.clearRetainingCapacity();
    tape.grids.clearRetainingCapacity();
}

/// Empties the tape as `clearRetainingCapacity` does, and keeps what it held
/// in `spare` for `eqlKept` and `restore`, taking the spare's emptied lists.
/// Returns false when the spare had no room for the positions or the
/// paragraphs, which `reserveSpare` makes, and the render cannot be compared.
pub fn keepInto(tape: *Tape, spare: *Tape) bool {
    const is_whole = swapSpared(tape, spare);
    spare.lasting = tape.lasting;
    // Those records stayed, with no room in the spare for them, and go now.
    // The lengths go with the first rare layout record of the render.
    if (!is_whole) {
        if (tape.positionScratch()) |positions| positions.records.clearRetainingCapacity();
        if (tape.paragraphScratch()) |paragraphs| {
            paragraphs.declared.clearRetainingCapacity();
            paragraphs.alignments.clearRetainingCapacity();
        }
    }
    tape.clearRetainingCapacity();
    return is_whole;
}

/// Takes back what `keepInto` kept, which the render that just ran
/// declared again, with what layout and paint wrote into it. What the
/// render declared goes to `spare` and to the lists of the render before.
pub fn restore(tape: *Tape, spare: *Tape) void {
    const is_whole = swapSpared(tape, spare);
    assert(is_whole);
    swapValues(std.ArrayList(Text), &tape.texts, &tape.last_texts);
    swapValues(std.ArrayList(u8), &tape.bytes, &tape.last_bytes);
    swapValues(std.ArrayList(Clip), &tape.clips, &tape.last_clips);
}

/// Swaps `a` and `b` as wholes. `std.mem.swap`, outlined here, swapped the
/// lists a byte at a time, which cost a frame of `table past` 427
/// instructions.
inline fn swapValues(comptime T: type, a: *T, b: *T) void {
    const held = a.*;
    a.* = b.*;
    b.* = held;
}

/// Gives `spare` room for every list that `keepInto` keeps there, so that a
/// render that declares no more than the tape holds now allocates nothing.
pub fn reserveSpare(tape: *const Tape, spare: *Tape, gpa: Allocator) Allocator.Error!void {
    const info = @typeInfo(Tape).@"struct";
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime !isSpared(name)) continue;
        const kept = &@field(spare, name);
        const held = &@field(tape, name);
        if (comptime isList(Field)) {
            if (kept.capacity < held.capacity) try kept.ensureTotalCapacityPrecise(gpa, held.capacity);
        } else if (comptime std.mem.eql(u8, name, "nodes")) {
            // Exactly, as `ensureTotalCapacityPrecise` does for a list: room
            // to grow on would make the two tapes outgrow each other in turn.
            if (kept.capacity < held.capacity) try kept.setCapacity(gpa, held.capacity);
        } else if (comptime std.mem.eql(u8, name, "transforms")) {
            if (held.*) |transforms| {
                if (kept.* == null) {
                    const made = try gpa.create(std.ArrayList(Transform));
                    made.* = .empty;
                    kept.* = made;
                }
                try kept.*.?.ensureTotalCapacityPrecise(gpa, transforms.capacity);
            }
        } else if (comptime std.mem.eql(u8, name, "paths")) {
            if (held.*) |paths| {
                const room = try Paths.of(gpa, kept);
                try room.entries.ensureTotalCapacityPrecise(gpa, paths.entries.capacity);
                try room.verbs.ensureTotalCapacityPrecise(gpa, paths.verbs.capacity);
                try room.points.ensureTotalCapacityPrecise(gpa, paths.points.capacity);
                try room.dashes.ensureTotalCapacityPrecise(gpa, paths.dashes.capacity);
            }
        } else if (comptime std.mem.eql(u8, name, "decorations")) {
            if (held.*) |decorations| {
                const room = try Decorations.of(gpa, kept);
                try room.entries.ensureTotalCapacityPrecise(gpa, decorations.entries.capacity);
            }
        } else if (comptime std.mem.eql(u8, name, "customs")) {
            if (held.*) |customs| try customs.reserve(gpa, kept);
        } else {
            @compileError("reserveSpare does not know the field " ++ name);
        }
    }
    // What the rare layout records name of their lengths, the paragraphs and
    // what is inside them, and what the elements declare of positioning, which
    // live with what layout keeps, as `swapSpared` says.
    if (tape.layout_scratch) |scratch| if (scratch.lengths.capacity != 0) {
        try spare.ensureLayoutScratch(gpa);
        try spare.layout_scratch.?.lengths.ensureTotalCapacityPrecise(gpa, scratch.lengths.capacity);
    };
    if (tape.paragraphScratch()) |paragraphs| {
        const room = try spare.ensureParagraphScratch(gpa);
        try room.declared.ensureTotalCapacityPrecise(gpa, paragraphs.declared.capacity);
        try room.alignments.ensureTotalCapacityPrecise(gpa, paragraphs.alignments.capacity);
    }
    const positions = tape.positionScratch() orelse return;
    try spare.ensureLayoutScratch(gpa);
    const scratch = spare.layout_scratch.?;
    const room = scratch.position orelse made: {
        const made = try gpa.create(position.Scratch);
        made.* = .{ .gpa = gpa };
        scratch.position = made;
        break :made made;
    };
    try room.records.ensureTotalCapacityPrecise(gpa, positions.records.capacity);
}

/// How many bytes a tape that `keepInto` keeps into takes, its rarest records left
/// out.
pub fn queryCapacity(spare: *const Tape) usize {
    const info = @typeInfo(Tape).@"struct";
    var size: usize = @sizeOf(Tape) + std.MultiArrayList(Element).capacityInBytes(spare.nodes.capacity);
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime !isSpared(name) or !isList(Field)) continue;
        size += @field(spare, name).capacity * @sizeOf(@typeInfo(@FieldType(Field, "items")).pointer.child);
    }
    if (spare.layout_scratch) |scratch| size += @sizeOf(@TypeOf(scratch.*)) + scratch.lengths.capacity * @sizeOf(style.Lengths);
    return if (spare.transforms) |transforms| size + transforms.capacity * @sizeOf(Transform) else size;
}

/// Whether the tape declares what it declared before `keepInto` kept it in
/// `spare`: the same elements and records, leaving out what layout and paint
/// write, which `writtenBy` names.
pub fn eqlKept(tape: *const Tape, spare: *const Tape) bool {
    const info = @typeInfo(Tape).@"struct";
    if (tape.nodes.len != spare.nodes.len) return false;
    const nodes = tape.nodes.slice();
    const kept = spare.nodes.slice();
    if (!eqlItems(Paint, nodes.items(.paint), kept.items(.paint))) return false;
    if (!eqlItems(u8, tape.bytes.items, tape.last_bytes.items)) return false;
    if (!eqlItems(Text, tape.texts.items, tape.last_texts.items)) return false;
    if (!eqlItems(Clip, tape.clips.items, tape.last_clips.items) and !eqlOpened(tape)) return false;
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime isList(Field) and isSpared(name) and !isLazy(name)) {
            if (@field(tape, name).items.len != @field(spare, name).items.len) return false;
        }
    }
    // Layout wrote the shares of padding into what it laid out last.
    const is_shared = if (tape.layout_scratch) |scratch| scratch.has_padding_share else false;
    inline for (@typeInfo(Element).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "paint") or isWritten(Element, name)) continue;
        const column = @field(std.MultiArrayList(Element).Field, name);
        const is_same = if (comptime std.mem.eql(u8, name, "layout")) (if (is_shared)
            eqlSharedLayouts(nodes.items(.layout), kept.items(.layout), spare.rare_layouts.items)
        else
            eqlItems(Layout, nodes.items(.layout), kept.items(.layout))) else eqlItems(@FieldType(Element, name), nodes.items(column), kept.items(column));
        if (!is_same) return false;
    }
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime !isSpared(name) or isLazy(name)) continue;
        if (comptime isList(Field)) {
            if (!eqlItems(@typeInfo(@FieldType(Field, "items")).pointer.child, @field(tape, name).items, @field(spare, name).items)) return false;
        } else if (comptime std.mem.eql(u8, name, "transforms")) {
            if (!eqlItems(Transform, tape.declaredTransforms(), spare.declaredTransforms())) return false;
        } else if (comptime std.mem.eql(u8, name, "customs")) {
            if (!CustomValues.eql(tape.customs, spare.customs)) return false;
        } else if (comptime !std.mem.eql(u8, name, "nodes") and !std.mem.eql(u8, name, "paths") and !std.mem.eql(u8, name, "decorations")) {
            @compileError("eqlKept does not know the field " ++ name);
        }
    }
    if (!eqlItems(Position, tape.declaredPositions(), spare.declaredPositions())) return false;
    if (tape.paragraphScratch()) |paragraphs| {
        const kept_paragraphs = spare.paragraphScratch() orelse return false;
        if (!eqlItems(Paragraph, paragraphs.declared.items, kept_paragraphs.declared.items)) return false;
        if (!eqlItems(InlineAlign, paragraphs.alignments.items, kept_paragraphs.alignments.items)) return false;
    }
    // A render that declares no rare layout record leaves the lengths that an
    // earlier one named.
    if (tape.rare_layouts.items.len != 0 and !eqlItems(style.Lengths, tape.declaredLengths(), spare.declaredLengths())) return false;
    // A render that declares nothing for selectors leaves the classes, the
    // attributes and the values of an earlier one.
    if (tape.selectables.items.len != 0) {
        if (!eqlItems(Class, tape.classes.items, spare.classes.items)) return false;
        if (!eqlItems(Attribute, tape.attributes.items, spare.attributes.items)) return false;
        if (!eqlItems(u8, tape.values.items, spare.values.items)) return false;
    }
    return eqlPaths(tape, spare) and Decorations.eqlDrawn(tape.decorations, spare.decorations, tape.decors.items);
}

/// Whether the clips that a render declared are those of the one before once
/// those that a program scrolled are open again.
noinline fn eqlOpened(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    const own = scratch.scrolls() orelse return false;
    if (own.opened.items.len == 0) return false;
    _ = hidden.open(tape);
    return eqlItems(Clip, tape.clips.items, tape.last_clips.items);
}

/// Whether `layouts`, which a render declared, are `kept`, into which the
/// layout before added the shares of padding of `records`, as
/// `resolvePadding` of layout.zig does. The records go in element order.
fn eqlSharedLayouts(layouts: []const Layout, kept: []const Layout, records: []const RareLayout) bool {
    if (layouts.len != kept.len) return false;
    var next: usize = 0;
    for (layouts, kept, 0..) |layout, held, n| {
        var declared = layout;
        while (next < records.len and records[next].node < n) next += 1;
        if (next < records.len and records[next].node == n and records[next].hasAddedPadding()) {
            const added = records[next].padding_added;
            declared.padding = .{
                .top = declared.padding.top + added.top,
                .right = declared.padding.right + added.right,
                .bottom = declared.padding.bottom + added.bottom,
                .left = declared.padding.left + added.left,
            };
        }
        if (!eqlItems(Layout, &.{declared}, &.{held})) return false;
    }
    return true;
}

/// Whether the paths that the decors of `a` and `b` draw are the same. The
/// decors are the same already. A render that draws no path leaves the
/// paths of an earlier one, as `Paths` says.
fn eqlPaths(a: *const Tape, b: *const Tape) bool {
    for (a.decors.items) |decor| {
        if (decor.path != Decor.none) break;
    } else return true;
    const a_paths = a.paths.?;
    const b_paths = b.paths.?;
    if (a_paths.entries.items.len != b_paths.entries.items.len) return false;
    for (a_paths.entries.items, b_paths.entries.items) |x, y| {
        var x_kept = x;
        var y_kept = y;
        // The dashes are in their own list, which comes next.
        if (x_kept.look.stroke) |*stroke| stroke.dashes = no_dashes;
        if (y_kept.look.stroke) |*stroke| stroke.dashes = no_dashes;
        if (!eqlBits(x_kept, y_kept)) return false;
    }
    return eqlItems(@typeInfo(@FieldType(@FieldType(Paths, "verbs"), "items")).pointer.child, a_paths.verbs.items, b_paths.verbs.items) and
        eqlItems(geometry.Point, a_paths.points.items, b_paths.points.items) and
        eqlItems(f32, a_paths.dashes.items, b_paths.dashes.items);
}

const no_dashes: []const f32 = &.{};

/// Swaps every list that `keepInto` keeps in the spare between `a` and `b`.
/// The positions, the paragraphs and the lengths live with what layout keeps
/// and swap on their own: returns false when `a` holds some and `b` has no room
/// for them.
fn swapSpared(a: *Tape, b: *Tape) bool {
    inline for (@typeInfo(Tape).@"struct".field_names) |name| {
        if (comptime !isSpared(name)) continue;
        swapValues(@FieldType(Tape, name), &@field(a, name), &@field(b, name));
    }
    // What the rare layout records name of their lengths lives with what layout
    // keeps too, and goes with the records.
    if (a.layout_scratch) |a_scratch| {
        if (b.layout_scratch) |b_scratch| {
            swapValues(std.ArrayList(style.Lengths), &a_scratch.lengths, &b_scratch.lengths);
        } else if (a_scratch.lengths.items.len != 0) return false;
        if (a_scratch.paragraphs) |a_paragraphs| {
            const b_paragraphs = b.paragraphScratch() orelse return false;
            swapValues(std.ArrayList(Paragraph), &a_paragraphs.declared, &b_paragraphs.declared);
            swapValues(std.ArrayList(InlineAlign), &a_paragraphs.alignments, &b_paragraphs.alignments);
        }
    }
    const a_positions = a.positionScratch() orelse return true;
    const b_positions = b.positionScratch() orelse return false;
    swapValues(std.ArrayList(Position), &a_positions.records, &b_positions.records);
    return true;
}

/// What stays true of a tape from one render to the next.
pub const Lasting = bitpack struct(u8) {
    /// Whether a text of it, now or in a render before, was given the direction right
    /// to left.
    has_turned_text: bool = false,
    /// Whether an element of it, now or in a render before, had a `display` of `none`.
    may_hide: bool = false,
    /// Whether the slot that mounts the view makes no box, as the sheet of the window
    /// found it.
    is_boxless: bool = false,
    _: u5 = 0,
};

/// Whether `keepInto` keeps field `name` in the spare. The texts, the bytes
/// and the clips go to the tape's own lists of the render before, and what
/// layout and the cascade keep stays with the tape.
fn isSpared(comptime name: []const u8) bool {
    const stays = [_][]const u8{ "texts", "bytes", "clips", "last_texts", "last_bytes", "last_clips", "layout_scratch", "pictures_end", "lasting", "spacings", "text_shadows", "bullets" };
    // Every field of the tape asks, and each compares its name with each
    // that stays, byte by byte, as `StaticStringMap.initComptime` scales
    // its quota by the work it does.
    @setEvalBranchQuota(@typeInfo(Tape).@"struct".field_names.len * stays.len * 32);
    for (stays) |stay| {
        if (std.mem.eql(u8, stay, name)) return false;
    }
    return true;
}

/// Whether list `name` holds an earlier render's records when this render
/// declared none, so that its length says nothing alone.
fn isLazy(comptime name: []const u8) bool {
    return std.mem.eql(u8, name, "classes") or std.mem.eql(u8, name, "attributes") or std.mem.eql(u8, name, "values");
}

/// Whether `Field` is a `std.ArrayList`.
fn isList(comptime Field: type) bool {
    return @typeInfo(Field) == .@"struct" and @hasField(Field, "items") and @hasField(Field, "capacity");
}

/// The fields of a record of type `T` that layout and paint write, or that
/// a render takes over from the render before. A field not named here
/// counts in `eqlKept`.
fn writtenBy(comptime T: type) []const []const u8 {
    return switch (T) {
        Element => &.{"rect"},
        Text => &.{ "has_content", "line", "used", "content", "first_record", "end_record", "bidi" },
        Icon => &.{"record"},
        Target => &.{ "record", "alpha" },
        Decor => &.{ "alpha", "parent" },
        Transform => &.{ "role", "rests", "makes_context", "outer", "plane" },
        Grid => &.{ "role", "layout", "first", "last" },
        RareLayout => &.{"padding_added"},
        Clip => &.{ "rect", "content", "is_round" },
        else => &.{},
    };
}

/// `Clip.isInCurve` for a clip that cuts along a curve. Out of line, as most
/// clips have square corners.
noinline fn isInCurveOf(tape: *const Tape, clip: *const Clip, point: geometry.Point) bool {
    if (@import("scene/fragments.zig").isInCurve(tape, clip, point)) |is_inside| return is_inside;
    return @import("scene.zig").ClipShape.of(tape, clip).holds(point);
}

/// The corners that element `n` declares past its radii, or null.
pub fn contourOf(tape: *const Tape, n: u32) ?style.paint.Contour {
    const found = tape.decorOf(n) orelse return null;
    const images = tape.decors.items[found].effect.images orelse return null;
    return images.contour;
}

/// The contour that paint draws the element of `decor` by: its own, or an
/// empty one where a dashed outline runs along round corners, or null.
/// `paints` is the paint of every element. Inlined, as paint asks it of
/// every element with a decor.
pub inline fn paintedContourOf(paints: []const Paint, decor: *const Decor) ?style.paint.Contour {
    if (decor.effect.images) |images| if (images.contour) |declared| return declared;
    const outline = decor.effect.outline orelse return null;
    if (!outline.isDashed()) return null;
    return if (std.meta.eql(paints[decor.node].radius, .{})) null else .{};
}

fn isWritten(comptime T: type, comptime name: []const u8) bool {
    for (writtenBy(T)) |written| {
        if (std.mem.eql(u8, written, name)) return true;
    }
    return false;
}

/// Whether `a` and `b` hold the same records, compared as `eqlBits` does,
/// leaving out the fields `writtenBy` names. Records whose bytes are their
/// value are compared as bytes, as `std.mem.eql` does.
fn eqlItems(comptime T: type, a: []const T, b: []const T) bool {
    if (a.len != b.len) return false;
    if (comptime writtenBy(T).len == 0 and isBitwise(T)) return std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
    for (a, b) |x, y| {
        if (@typeInfo(T) != .@"struct") {
            if (!eqlBits(x, y)) return false;
            continue;
        }
        inline for (@typeInfo(T).@"struct".field_names) |name| {
            if (comptime isWritten(T, name)) continue;
            if (!eqlBits(@field(x, name), @field(y, name))) return false;
        }
    }
    return true;
}

/// Whether every value of `T` is its bytes, with no padding and no unused
/// bits, as `std.meta.hasUniqueRepresentation` asks, except that a float
/// counts too: `eqlBits` compares a float by its bits.
fn isBitwise(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .float => @sizeOf(T) * 8 == @bitSizeOf(T),
        .array => |array| isBitwise(array.child),
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return @sizeOf(T) * 8 == @bitSizeOf(T);
            var size: usize = 0;
            inline for (info.field_attrs, info.field_types) |attrs, Field| {
                if (attrs.@"comptime") continue;
                if (!isBitwise(Field)) return false;
                size += @sizeOf(Field);
            }
            return @sizeOf(T) == size;
        },
        else => std.meta.hasUniqueRepresentation(T),
    };
}

/// Whether `a` and `b` are the same, field by field, as `std.meta.eql`
/// compares them, except that a float is compared by its bits: 0 and -0
/// compare equal and may still draw apart, and that a look compares what it
/// sets.
fn eqlBits(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    if (T == Target.Look) return a.eql(b);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            inline for (info.field_names) |name| {
                if (!eqlBits(@field(a, name), @field(b, name))) return false;
            }
            return true;
        },
        .@"union" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            if (info.tag_type == null) @compileError("cannot compare untagged union type " ++ @typeName(T));
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                inline else => |value, tag| eqlBits(value, @field(b, @tagName(tag))),
            };
        },
        .array => {
            for (a, b) |x, y| {
                if (!eqlBits(x, y)) return false;
            }
            return true;
        },
        .vector => |info| {
            if (@typeInfo(info.child) != .float) return @reduce(.And, a == b);
            const Bits = @Vector(info.len, @Int(.unsigned, @bitSizeOf(info.child)));
            return @reduce(.And, @as(Bits, @bitCast(a)) == @as(Bits, @bitCast(b)));
        },
        .pointer => |info| return switch (info.size) {
            .one, .many, .c => a == b,
            .slice => a.ptr == b.ptr and a.len == b.len,
        },
        .optional => {
            const some_a = a orelse return b == null;
            const some_b = b orelse return false;
            return eqlBits(some_a, some_b);
        },
        .float => {
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            return @as(Bits, @bitCast(a)) == @as(Bits, @bitCast(b));
        },
        else => return a == b,
    }
}

/// What layout keeps for the rare layouts and the grids of a tape. It keeps
/// the allocator it grows with, as std/heap/arena_allocator.zig does.
pub const LayoutScratch = struct {
    /// The allocator the rare layouts and grids were declared with. Layout
    /// takes none, and it grows these lists while it lays out.
    gpa: Allocator,
    /// Each element's index in `rare_layouts` on a tape that has any, or
    /// `RareLayout.none`. It is not a column of `nodes`, so that an element of
    /// a tape with no flexbox stores nothing for it.
    flexbox_index: std.ArrayList(u32) = .empty,
    /// The same for `grids`, with `Grid.none`.
    grid_index: std.ArrayList(u32) = .empty,
    /// What the lengths of the rare layout records hold past their fields,
    /// which a record names by its `lengths`, as a node of std/zig/Ast.zig
    /// names its `extra_data`. The first record of a render empties it.
    lengths: std.ArrayList(style.Lengths) = .empty,
    /// What layout keeps for each grid container, in declaration order, across
    /// renders, so that a grid laid out again finds its placement and lists as
    /// it left them. Never shorter than it was.
    grid_layouts: std.ArrayList(grid.Layout) = .empty,
    /// Scratch of layout: the items of every grid container, the elements
    /// they are, and the subgrids among them.
    grid_items: std.ArrayList(grid.Item) = .empty,
    grid_nodes: std.ArrayList(u32) = .empty,
    grid_subgrids: std.ArrayList(grid.Subgrid) = .empty,
    /// Written by layout: the areas of the boxes out of flow whose containing
    /// block a grid container makes.
    grid_areas: grid_area.Scratch = .{},
    /// The items that give the grids of the tape their baselines.
    grid_edges: css_baseline.GridEdges = .{},
    /// Scratch of layout: a grid with no items, which sizes the tracks of a
    /// container whose size is contained.
    bare_grid: grid.Layout = .empty,
    /// What layout keeps for block flow and for the elements whose
    /// `display` makes no box.
    block: block.Scratch = .{},
    /// What the elements that position themselves or declare a `z-index`
    /// declared, with what layout and paint keep for them, or null for a
    /// tape that never had one.
    position: ?*position.Scratch = null,
    /// What the tape's paragraphs declared, with what layout and paint keep
    /// for them, or null for a tape that never had one.
    paragraphs: ?*inline_layout.Scratch = null,
    /// What layout keeps for the floats, or null for a tape that never laid
    /// one out.
    floats: ?*float.Scratch = null,
    /// What layout and paint keep for the tables, or null for a tape that
    /// never laid one out.
    tables: ?*css_table.Scratch = null,
    /// What layout keeps for the blocks whose lines a `line-clamp` cuts, or
    /// null for a tape that never had one.
    clamp: ?*css_clamp.Scratch = null,
    /// What layout keeps for the writing modes and for the scroll containers
    /// whose content starts elsewhere than at the left and the top, or null for
    /// a tape that never had a vertical mode or such a container.
    flows: ?*css_flows.Scratch = null,
    /// What has `Window.layoutStandingIn` lay the tape out. A clip may scroll
    /// before the tape has a layout scratch, so the first layout looks.
    apart: Apart = .{ .has_scrollers = true },
    /// What layout and paint keep for the containers of columns, or null for a
    /// tape that never laid one out.
    columns: ?*css_columns.Scratch = null,
    /// What layout and paint keep for the lines in the gaps of the containers
    /// of the tape, once one of them has declared some.
    gaps: ?*css_gaps.Scratch = null,
    /// What layout keeps for the flex containers whose lines balance, or null
    /// for a tape that never laid one out.
    line_balance: ?*line_balance.Scratch = null,
    /// Whether what holds the tape's view reads from right to left, which the
    /// view's elements do until one declares a direction.
    is_right_to_left: bool = false,
    /// The writing mode of what holds the tape's view, in whose flow the view
    /// has its space and its size.
    mode: style.WritingMode = .horizontal_tb,
    /// Written by layout: the largest main size of each flex item whose maximum
    /// along its container's direction is a size of content, which only a
    /// measure finds. A container takes away what its items noted, as a stack.
    content_maxima: std.ArrayList(ContentMaximum) = .empty,
    /// Written by layout: whether an element measured in this layout has a
    /// limit that is a size of content, so that a flex container looks
    /// for maxima to note only on a tape that has one.
    has_content_limit: bool = false,
    /// Written by layout: `has_content_limit` or `has_height_share`, which a
    /// flex container asks in one test.
    has_late_limit: bool = false,
    /// Written by layout: whether the root is a table or has a limit that is a
    /// size of content, so that only the pass going up knows what holds it.
    has_late_root: bool = false,
    /// Written by layout: whether an element measured in this layout has a
    /// minimum or a maximum height that is a share of its containing block's,
    /// which a block container holds its children to only on a tape that has one.
    has_height_share: bool = false,
    /// Written by layout: whether `block.entries` holds an entry for each
    /// element of the tape being laid out, which it does once the tape has a
    /// block container.
    has_block_entries: bool = false,
    /// Written by layout: whether an element of the tape aligns itself by a
    /// baseline, for which a column looks only on a tape that has one.
    has_baseline_item: bool = false,
    /// Written by layout: which flex container has an item whose main size
    /// its aspect ratio has a say in, so that no other looks for the sizes a
    /// ratio gives its items.
    ratio_container: OneOrSeveral = .none,
    /// Scratch of layout: whether what asks for a least width wants that of
    /// the slots in it, whose views lay out to answer.
    asks_slots: bool = false,
    /// Written by layout: whether a slot held its content as its least width
    /// while a row prepared its items.
    has_held_slot: bool = false,
    /// Whether a rare layout record is of a picture whose `Lengths` sets
    /// `is_width_natural` or `is_height_share`, for which `runHeld` of
    /// layout.zig looks only on a tape that has one.
    has_natural_width: bool = false,
    /// Whether an element of the tape ever had a size that is a calculation,
    /// which layout resolves only on a tape that has had one.
    has_calculation: bool = false,
    /// Written by layout: a copy of `lengths` in which each calculation of an
    /// item's size stands resolved, and empty for a tape that never had one.
    resolved_lengths: std.ArrayList(style.Lengths) = .empty,
    /// Whether a rare layout record lays its content out in columns, and
    /// whether the passes lay the tape out now, which layout writes.
    columns_use: ColumnsUse = .none,
    /// Scratch of layout: what those pictures declared, while it lays them
    /// out in sizes of its own.
    natural_widths: std.ArrayList(NaturalWidth) = .empty,
    /// Written by layout: whether the passes met a box whose ratio had to wait
    /// for the rows of a grid to give it a width.
    waits_for_rows: bool = false,
    /// The heights of the content boxes around those pictures and boxes that
    /// the first of two layouts made definite, by element, for the second to
    /// size widths by. NaN for one that is not definite, and empty outside
    /// the second.
    held_heights: std.ArrayList(f32) = .empty,
    /// Written by layout: what each column that wraps and each of its items
    /// has across before its edges move to device pixels, by its element.
    wrapped: std.ArrayList(Wrapped) = .empty,
    /// Written by layout: each element's parent. Past the layout that wrote
    /// it, it names memory the tape may have moved.
    parents: []const u32 = &.{},
    /// Written by layout: the floats outside the part being laid out that stand
    /// beside its root, from the corner of the root's content box.
    given_floats: []const float.Area = &.{},
    /// Written by layout: the height of the space being laid out in, which a
    /// share of the first element's containing block is of.
    room_height: f32 = std.math.inf(f32),
    /// `room_height` for the width, which a limit of a grid that repeats its
    /// tracks may be a share of.
    room_width: f32 = std.math.inf(f32),
    /// Written by the positioned layout: what the shares of the root are of while
    /// it is an element out of flow (CSS 2.2 §10.1), or null where that is the
    /// space. Not in `layout.Space`, which every view's layout fills.
    containing: ?Containing = null,
    /// Written by layout: the width of the root of the tape that it laid out
    /// last, before the root's edges moved to device pixels, where the root
    /// has a record.
    root_width: f32 = 0,
    /// `root_width` for the height, in a layout of a part.
    root_height: f32 = 0,
    /// Written by layout: how much of `root_height` the captions over and under
    /// a root that is a table take, where it is one.
    root_captions: [2]f32 = .{ 0, 0 },
    /// Written by layout: whether the space it laid a root out in left the root
    /// narrower than its content.
    is_root_held: bool = false,
    /// Whether an element of the tape was ever a table or a part of one, for
    /// which layout and paint look only on a tape that has had one.
    has_tables: bool = false,
    /// Whether an element of the tape ever had a negative margin above or below,
    /// or a `has_spill`, for which `position.isLayered` looks only on a tape that
    /// has had one.
    may_overlap: bool = false,
    /// Written by layout: whether an element of the tape ever made no box, as
    /// one whose `display` is `contents` or `none`, for which paint looks only
    /// on a tape that has had one.
    lacks_boxes: bool = false,
    /// Written by paint: the longest margin that an element of the tape has to
    /// its right or below it, as `scene/scrollable_overflow.zig` finds it when
    /// a scroll container first asks. Null since the last layout.
    end_margin: ?f32 = null,
    /// Written by layout: whether an element of the last layout has an
    /// `order`, which paint follows too.
    is_ordered: bool = false,
    /// Whether the last layout met a container that is no flex container, such
    /// as a block container, or a `has_spill`. Only then does an element stand
    /// over one that it is not in.
    has_block: bool = false,
    /// Whether in the last layout an element that clips nothing had content past
    /// the height it declares, which paints over the background of a block after
    /// it, or for the first element, over what comes after the view.
    has_spill: bool = false,
    /// Written by paint: what of the tape lies over what comes before it, as
    /// `scene/covering.zig` finds when it first asks, and `Scene.layouts` then.
    overlaps: Overlaps = .unknown,
    overlaps_layout: u32 = 0,
    /// Whether an element of the tape is a slot, found with `overlaps`.
    has_slots: bool = false,
    /// The slots whose views draw past them or make a stacking context, in
    /// declaration order, as `scene/mounted_reach.zig` finds them once every view has
    /// painted.
    passed_slots: std.ArrayList(covering.Slot) = .empty,
    /// Those that it found the last time, for it to compare.
    last_passed_slots: std.ArrayList(covering.Slot) = .empty,
    /// Whether `passed_slots` was emptied since its slots named other elements, and
    /// those of the tape have yet to be found.
    has_lost_slots: bool = false,
    /// Written by paint: whether the tape was painted in the order of its elements
    /// though one makes a stacking context, which a view in it may draw over.
    awaits_views: bool = false,
    /// The first element past the one at `clip` that makes a stacking context, as
    /// `scene/covering.zig` last found it. It is `node` for each clip before that.
    context_past: struct { clip: u32 = 0, node: u32 = 0 } = .{},
    /// Whether the sheet of the tape's window sets a `margin-trim`, for which
    /// layout looks only then.
    trims_margins: bool = false,
    /// Written by paint: whether a clip of the tape rounded its padding edge,
    /// which from then on paints and hit tests the tape in the order of its
    /// stacking contexts, as `markRoundClip` says.
    has_round_clip: bool = false,
    /// Whether paint takes the tape through the steps of `position.plan`
    /// whatever it positions, as `markStepped` says.
    is_stepped: bool = false,
    /// Whether an element of the tape ever had a filter or a backdrop filter,
    /// for which `position.containerAround` looks only on a tape that has had
    /// one.
    has_filter: bool = false,
    /// Whether an element of the tape ever declared `pointer-events`, for
    /// which a hit test looks only on a tape that has had one.
    has_pointer_events: bool = false,
    /// Whether an element of the tape ever had an outline, which paint looks
    /// for only on a tape that has had one.
    has_outline: bool = false,
    /// Written by layout: whether an element of the tape it laid out last
    /// has a share of its containing block's width in its padding, which a
    /// copy of a tape then hands back with its rectangles.
    has_padding_share: bool = false,
    /// Written by layout: how far the corner of each leaf stood from the device
    /// pixel its `rect` went on, by node, from which paint places a text's rows.
    /// Empty for a tape not laid out with a text.
    corners: std.ArrayList(text.LineCache.Corner) = .empty,

    /// A flex item and its largest main size.
    pub const ContentMaximum = struct { node: u32, size: f32 };

    /// What a view lays out by passes of its own, for which it asks in one test.
    pub const Apart = bitpack struct(u8) {
        /// Whether an element of the tape ever had a `line-clamp` or a
        /// `max-lines`, which `clamp.Rounds` then settles in each layout.
        has_clamp: bool = false,
        /// Whether an image gives a float of the tape its shape, whose pictures
        /// the window finds before it lays the tape out.
        has_shape_image: bool = false,
        /// Whether `mode` or that of an element of the tape is vertical.
        has_modes: bool = false,
        /// Whether a scroll container of the tape may start elsewhere than at
        /// the left and the top, as `scroll_origin` says.
        has_origins: bool = false,
        /// Whether a clip of the tape ever kept room for a bar beside its
        /// content.
        has_gutters: bool = false,
        /// Whether a clip of the tape may scroll, for `scroll_origin.mark` to
        /// look at. That alone gives a view no pass of its own.
        has_scrollers: bool = false,
        _: u2 = 0,

        pub const none: Apart = .{};
    };

    /// Which element of a tape something holds for: none, one, or several,
    /// which it does not tell apart from all of them.
    pub const OneOrSeveral = enum(u32) {
        none = std.math.maxInt(u32),
        several = std.math.maxInt(u32) - 1,
        _,

        /// Adds element `n`.
        pub fn add(held: *OneOrSeveral, n: u32) void {
            const added: OneOrSeveral = @fromBackingInt(@intCast(n));
            if (held.* != added) held.* = if (held.* == .none) added else .several;
        }

        /// Whether it may hold for element `n`, as it does for one added.
        pub fn includes(held: OneOrSeveral, n: usize) bool {
            return held == .several or @backingInt(held) == n;
        }
    };

    /// What a tape does with columns. A number, so that layout asks for grids
    /// and columns in one test.
    pub const ColumnsUse = enum(u32) { none, declared, running };

    /// The rare layout record of a picture, and what it and its element
    /// declared.
    pub const NaturalWidth = struct { record: u32, width: style.Sizing, height: style.Sizing, min_height: style.Length, max_height: style.Length };

    /// What an element has across before its edges move to device pixels: its
    /// width as an item of a column that wraps, and where its content box
    /// starts and how wide it is as such a column.
    pub const Wrapped = struct { width: f32, start: f32, inner: f32 };

    /// A containing block, and how long its lines are, which a share of a margin
    /// or of padding is of.
    pub const Containing = struct { size: geometry.Size, edges: f32 };

    /// What layout keeps for the scroll containers of the tape, or null where
    /// it keeps nothing.
    pub fn scrolls(scratch: *const LayoutScratch) ?*scroll_origin.Scratch {
        return if (scratch.flows) |flows| &flows.scrolls else null;
    }

    pub fn deinit(scratch: *LayoutScratch) void {
        const gpa = scratch.gpa;
        scratch.content_maxima.deinit(gpa);
        scratch.natural_widths.deinit(gpa);
        scratch.held_heights.deinit(gpa);
        scratch.wrapped.deinit(gpa);
        scratch.corners.deinit(gpa);
        scratch.flexbox_index.deinit(gpa);
        scratch.grid_index.deinit(gpa);
        scratch.lengths.deinit(gpa);
        scratch.resolved_lengths.deinit(gpa);
        for (scratch.grid_layouts.items) |*layout| layout.deinit(gpa);
        scratch.grid_layouts.deinit(gpa);
        scratch.grid_items.deinit(gpa);
        scratch.grid_nodes.deinit(gpa);
        scratch.grid_subgrids.deinit(gpa);
        scratch.grid_areas.deinit(gpa);
        scratch.grid_edges.deinit(gpa);
        scratch.bare_grid.deinit(gpa);
        scratch.block.deinit(gpa);
        scratch.passed_slots.deinit(gpa);
        scratch.last_passed_slots.deinit(gpa);
        if (scratch.position) |positions| {
            positions.deinit();
            gpa.destroy(positions);
        }
        if (scratch.paragraphs) |paragraphs| {
            paragraphs.deinit();
            gpa.destroy(paragraphs);
        }
        if (scratch.floats) |floats| {
            floats.deinit(gpa);
            gpa.destroy(floats);
        }
        if (scratch.tables) |tables| {
            tables.deinit();
            gpa.destroy(tables);
        }
        if (scratch.clamp) |clamp| {
            clamp.deinit(gpa);
            gpa.destroy(clamp);
        }
        if (scratch.columns) |columns| {
            columns.deinit();
            gpa.destroy(columns);
        }
        if (scratch.flows) |flows| {
            flows.deinit(gpa);
            gpa.destroy(flows);
        }
        if (scratch.gaps) |gaps| {
            gaps.deinit(gpa);
            gpa.destroy(gaps);
        }
        if (scratch.line_balance) |balance| {
            balance.deinit(gpa);
            gpa.destroy(balance);
        }
        scratch.* = undefined;
    }

    /// Writes `lengths` into `resolved_lengths` and returns that. Out of line,
    /// as few tapes have a calculation.
    pub noinline fn copyLengths(scratch: *LayoutScratch) Allocator.Error![]style.Lengths {
        const list = &scratch.resolved_lengths;
        list.clearRetainingCapacity();
        try list.appendSlice(scratch.gpa, scratch.lengths.items);
        return list.items;
    }
};

/// The tape's list of bullets, which it makes with `gpa` when it has none,
/// with a list of transforms beside it, as `markTable` makes one.
pub fn bulletsOf(tape: *Tape, gpa: Allocator) Allocator.Error!*std.ArrayList(Bullet) {
    try tape.markTable(gpa);
    if (tape.bullets) |bullets| return bullets;
    const made = try gpa.create(std.ArrayList(Bullet));
    made.* = .empty;
    tape.bullets = made;
    return made;
}

/// Makes the tape's `layout_scratch` with `gpa` when it has none. Inlined, as
/// every rare layout record asks.
pub inline fn ensureLayoutScratch(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    if (tape.layout_scratch == null) try tape.makeLayoutScratch(gpa);
}

noinline fn makeLayoutScratch(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    const scratch = try gpa.create(LayoutScratch);
    scratch.* = .{ .gpa = gpa };
    tape.layout_scratch = scratch;
}

/// What layout keeps for the scroll containers of the tape, which it makes
/// with `gpa` when it has none.
pub fn ensureScrolls(tape: *Tape, gpa: Allocator) Allocator.Error!*scroll_origin.Scratch {
    const flows = try tape.ensureFlows(gpa);
    tape.layout_scratch.?.apart.has_scrollers = true;
    return &flows.scrolls;
}

/// What layout keeps for the writing modes of the tape, which it makes with
/// `gpa` when it has none.
pub fn ensureFlows(tape: *Tape, gpa: Allocator) Allocator.Error!*css_flows.Scratch {
    try tape.ensureLayoutScratch(gpa);
    const scratch = tape.layout_scratch.?;
    if (scratch.flows) |flows| return flows;
    const made = try scratch.gpa.create(css_flows.Scratch);
    made.* = .{};
    scratch.flows = made;
    return made;
}

/// Gives the tape a corner for each of its nodes before a layout that
/// writes them, and makes its `layout_scratch` with `gpa` when it has none.
/// A node the tape did not have starts with none.
pub fn ensureCorners(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    const scratch = tape.layout_scratch.?;
    const corners = &scratch.corners;
    const len = tape.nodes.len;
    if (corners.items.len == len) return;
    try corners.resize(scratch.gpa, len);
    @memset(corners.items, .{});
}

/// How far the corner of node `n` stood from the device pixel the last
/// layout put its `rect` on, or nowhere for a tape that keeps no corners.
pub fn cornerOf(tape: *const Tape, n: usize) text.LineCache.Corner {
    const scratch = tape.layout_scratch orelse return .{};
    const corners = scratch.corners.items;
    return if (n < corners.len) corners[n] else .{};
}

/// Keeps an element's rare layout record, with what its lengths hold past
/// their fields, or null. The first record of a render empties the lengths
/// that the records of the render before named.
pub fn appendRareLayout(tape: *Tape, gpa: Allocator, flexbox: RareLayout, lengths: ?*const style.Lengths) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    if (flexbox.display.mayNeedCopy()) {
        if (flexbox.display.isTableKind()) {
            const display = flexbox.display.floated(flexbox.float);
            if (display != flexbox.display) {
                var floating = flexbox;
                floating.display = display;
                return tape.appendRareLayout(gpa, floating, lengths);
            }
            try tape.noteTable(gpa);
        } else if (flexbox.display == .none) tape.lasting.may_hide = true;
    }
    const scratch = tape.layout_scratch.?;
    if (tape.rare_layouts.items.len == 0) {
        scratch.lengths.clearRetainingCapacity();
        scratch.has_natural_width = false;
        scratch.apart.has_shape_image = false;
        scratch.columns_use = .none;
    }
    // Room first, so that the record is written once, into the list.
    try tape.rare_layouts.ensureUnusedCapacity(gpa, 1);
    var index: u32 = RareLayout.none;
    var is_marked = false;
    if (lengths) |found| {
        // A copy, since `found` may point into the list that the append
        // moves.
        const value = found.*;
        index = @intCast(scratch.lengths.items.len);
        try scratch.lengths.append(gpa, value);
        if (value.is_width_natural or value.is_replaced) tape.notePicture(flexbox.node, &scratch.lengths.items[index]);
        if (value.float_shape) |shape| if (shape.outside == .image) {
            scratch.apart.has_shape_image = true;
        };
        if (value.calculations.isAny()) {
            scratch.has_calculation = true;
            if (value.calculations.margin.isAny()) scratch.may_overlap = true;
        }
        is_marked = value.columns.isContainer() or value.gap_rules != null;
    }
    if (flexbox.margin.mayOverlap()) scratch.may_overlap = true;
    const record = tape.rare_layouts.addOneAssumeCapacity();
    record.* = flexbox;
    record.lengths = index;
    if (is_marked) {
        @branchHint(.unlikely);
        try tape.markGaps(gpa, record);
    }
}

/// Notes what `lengths`, those of the picture at `node`, ask of layout. Out of
/// line, as few elements are pictures.
noinline fn notePicture(tape: *Tape, node: u32, lengths: *const style.Lengths) void {
    if (lengths.is_width_natural or lengths.is_height_share) tape.layout_scratch.?.has_natural_width = true;
    if (lengths.is_replaced) tape.pictures_end = @max(tape.pictures_end, node + 1);
}

/// Notes that `record` lays its content out in columns, or draws lines in its
/// gaps, which paint draws in a step of their own.
noinline fn markGaps(tape: *Tape, gpa: Allocator, record: *RareLayout) Allocator.Error!void {
    const lengths = tape.lengthsOf(record).?;
    if (lengths.columns.isContainer()) try tape.markColumns(gpa, record);
    if (lengths.gap_rules == null) return;
    try tape.markStepped(gpa);
    const scratch = tape.layout_scratch.?;
    // Layout notes the tracks of its grids where it notes their baselines.
    scratch.grid_edges.is_asked = true;
    if (scratch.gaps != null) return;
    const made = try scratch.gpa.create(css_gaps.Scratch);
    made.* = .{};
    scratch.gaps = made;
}

/// Notes that `record` lays its content out in columns, which start a block
/// formatting context (css-multicol-1 §3), and gives the tape a list of
/// transforms, as `markTable` does, so that paint takes it out of the common
/// walk into one that cuts boxes.
noinline fn markColumns(tape: *Tape, gpa: Allocator, record: *RareLayout) Allocator.Error!void {
    if (record.display == .block) record.display = .flow_root;
    try tape.markTable(gpa);
    tape.layout_scratch.?.columns_use = .declared;
}

/// What layout and paint keep for the columns of the tape, or null for a
/// tape that has none.
pub fn columnScratch(tape: *const Tape) ?*css_columns.Scratch {
    const scratch = tape.layout_scratch orelse return null;
    if (scratch.columns_use == .none or tape.rare_layouts.items.len == 0) return null;
    return scratch.columns;
}

/// Writes `lengths` as what rare layout record `i` holds past its fields.
/// Null writes an empty one, which lays out as none, so that putting back
/// the records a body declared allocates nothing.
pub fn putLengths(tape: *Tape, gpa: Allocator, i: usize, lengths: ?*const style.Lengths) Allocator.Error!void {
    const record = &tape.rare_layouts.items[i];
    const list = &tape.layout_scratch.?.lengths;
    if (lengths) |found| {
        if (found.is_width_natural or found.is_replaced) tape.notePicture(record.node, found);
        if (found.float_shape) |shape| if (shape.outside == .image) {
            tape.layout_scratch.?.apart.has_shape_image = true;
        };
        if (found.calculations.isAny()) tape.layout_scratch.?.has_calculation = true;
    }
    if (record.lengths != RareLayout.none) {
        list.items[record.lengths] = if (lengths) |found| found.* else .{};
    } else if (lengths) |found| {
        const value = found.*;
        record.lengths = @intCast(list.items.len);
        try list.append(gpa, value);
    }
    const declared = tape.lengthsOf(record) orelse return;
    if (declared.columns.isContainer() or declared.gap_rules != null) try tape.markGaps(gpa, record);
}

/// What rare layout record `record` of the tape holds past its fields, or
/// null for none.
pub fn lengthsOf(tape: *const Tape, record: *const RareLayout) ?*const style.Lengths {
    if (record.lengths == RareLayout.none) return null;
    return &tape.layout_scratch.?.lengths.items[record.lengths];
}

/// The lengths the tape's rare layout records name, as
/// `LayoutScratch.lengths` says, empty for a tape that never had a record.
pub fn declaredLengths(tape: *const Tape) []style.Lengths {
    const scratch = tape.layout_scratch orelse return &.{};
    return scratch.lengths.items;
}

/// Notes on a tape with a rare layout record that an element of it is a table
/// or a part of one, and marks the tape as `markTable` does.
pub noinline fn noteTable(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    tape.layout_scratch.?.has_tables = true;
    try tape.markTable(gpa);
}

/// Notes that a clip of the tape has a `Clip.Edge.gutter`. Out of line, as only a sheet
/// that sets one asks.
pub noinline fn noteGutters(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    tape.layout_scratch.?.apart.has_gutters = true;
}

/// Notes that a clip of the tape scrolls. A tape that makes its layout scratch
/// later has noted it.
pub fn noteScroller(tape: *const Tape) void {
    if (tape.layout_scratch) |scratch| scratch.apart.has_scrollers = true;
}

/// Notes that an element of the tape has a `line-clamp` or a `max-lines`. Out
/// of line, as only a sheet that sets one asks.
pub noinline fn noteClamp(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    tape.layout_scratch.?.apart.has_clamp = true;
}

/// Gives a tape that declares a table or a part of one a list of transforms, as
/// `appendPosition` does, so that paint takes it out of the common walk
/// into one where collapsed borders paint, at no cost to other tapes.
pub fn markTable(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    if (tape.transforms != null) return;
    const made = try gpa.create(std.ArrayList(Transform));
    made.* = .empty;
    tape.transforms = made;
}

/// Gives a tape one of whose clips rounds its padding edge a list of
/// transforms, as `markTable` does, and sets `LayoutScratch.has_round_clip`,
/// so that paint and the hit test take the tape out of the common walk. Out
/// of line, as it runs once for a tape.
pub noinline fn markRoundClip(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    try tape.markTable(gpa);
    tape.layout_scratch.?.has_round_clip = true;
}

/// `markRoundClip` for a tape that paints an element in the steps of
/// `position.plan` whether or not it positions one: one with an element that
/// has a `style.paint.Contour`, that lines cut or that has a layer attached
/// to something else or a filter that spreads, which takes runs of its own,
/// with one that blends, isolates or has a clip path, whose stacking context
/// draws into a texture, or with an outline, which goes over the elements in
/// flow.
pub noinline fn markStepped(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.markRoundClip(gpa);
    tape.layout_scratch.?.is_stepped = true;
}

/// Notes that an element of `tape` has the filters of `effect`, which make
/// it the containing block of what is positioned inside it, and marks a tape
/// with one that spreads. Out of line, as few elements have any.
pub noinline fn markFilter(tape: *Tape, gpa: Allocator, effect: Effect) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    tape.layout_scratch.?.has_filter = true;
    if (style.Filter.spreads(effect.filter)) try tape.markStepped(gpa);
}

/// Notes that an element of `tape` has an outline, which paint draws in a
/// step of its own over the elements in flow. Out of line, as few elements
/// have one.
pub noinline fn markOutline(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.markStepped(gpa);
    tape.layout_scratch.?.has_outline = true;
}

/// Whether `markOutline` marked the tape.
pub fn hasOutline(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.has_outline;
}

/// Whether `markFilter` marked the tape.
pub fn hasFilter(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.has_filter;
}

/// Whether a filter that comes or goes can move an element of the tape: it
/// makes its element a containing block (filter-effects-1 §5), against which
/// what is positioned inside stands and which no column reaches into.
pub fn isPlacedByFilters(tape: *const Tape) bool {
    return tape.positionScratch() != null or tape.columnScratch() != null;
}

/// Whether a layout of the tape reads its transforms: it places elements in the
/// containing blocks they make, or measures a scroll container that starts
/// elsewhere than at the left and the top. Paint measures every other one.
pub fn isPlacedByTransforms(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return tape.isPlacedByFilters() or scratch.apart.has_origins or scratch.apart.has_modes;
}

/// Whether an element of the tape ever declared `pointer-events`.
pub fn hasPointerEvents(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.has_pointer_events;
}

/// Whether `markStepped` marked the tape.
pub fn isStepped(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.is_stepped;
}

/// Whether a clip of `tape` rounded its padding edge in a paint, or
/// `markStepped` marked the tape.
pub fn hasRoundClip(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.has_round_clip;
}

/// Keeps what an element declared of CSS grid, and the allocator that
/// layout grows its scratch with.
pub fn appendGrid(tape: *Tape, gpa: Allocator, record: Grid) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    try tape.grids.append(gpa, record);
}

/// Keeps what an element declared of positioning and stacking, in the
/// tape's `layout_scratch`. The tape gets a list of transforms too, so that
/// the tests that pass over a tape with no transform pass over it as well.
/// A field of its own cost the text scene 2,014 instructions a frame.
pub fn appendPosition(tape: *Tape, gpa: Allocator, record: Position) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    const scratch = tape.layout_scratch.?;
    const positions = scratch.position orelse made: {
        const made = try gpa.create(position.Scratch);
        made.* = .{ .gpa = gpa };
        scratch.position = made;
        break :made made;
    };
    try positions.records.append(gpa, record);
}

/// What layout and paint keep for the positioned elements of the tape, or
/// null for a tape that never declared one.
pub fn positionScratch(tape: *const Tape) ?*position.Scratch {
    const scratch = tape.layout_scratch orelse return null;
    return scratch.position;
}

/// What a sheet declares of the anchors of the tape's elements, or null.
pub fn anchors(tape: *const Tape) ?*css_anchor.Declared {
    const scratch = tape.positionScratch() orelse return null;
    return scratch.anchors;
}

/// The anchors of the tape's elements, which it makes with `gpa` when it has
/// none.
pub fn ensureAnchors(tape: *Tape, gpa: Allocator) Allocator.Error!*css_anchor.Declared {
    try tape.ensureLayoutScratch(gpa);
    const scratch = tape.layout_scratch.?;
    if (scratch.position == null) {
        const made = try gpa.create(position.Scratch);
        made.* = .{ .gpa = gpa };
        scratch.position = made;
    }
    const positions = scratch.position.?;
    if (positions.anchors) |declared| return declared;
    const made = try gpa.create(css_anchor.Declared);
    made.* = .{ .gpa = gpa };
    positions.anchors = made;
    return made;
}

/// Keeps what a paragraph declared, in the tape's `layout_scratch`. The
/// tape gets a list of transforms too, as `appendPosition` says, so that
/// paint takes it out of the common walk. `parents` are those of the
/// elements declared so far.
pub fn appendParagraph(tape: *Tape, gpa: Allocator, parents: []const u32, record: Paragraph) Allocator.Error!void {
    const paragraphs = try tape.ensureParagraphScratch(gpa);
    try paragraphs.declared.append(gpa, record);
    // What layout keeps for a paragraph outlives the render, and a render
    // that declares more paragraphs than any before makes room once.
    if (paragraphs.kept.items.len < paragraphs.declared.items.len) try paragraphs.kept.append(gpa, .{});
    // The paragraph that had its place in the render before may have stood
    // in a box on a line, which moved it off its device pixel.
    const kept = &paragraphs.kept.items[paragraphs.declared.items.len - 1];
    if (!kept.shift.eql(.{}) and !tape.isInParagraph(parents, record.node)) kept.shift = .{};
}

/// Whether element `n` is inside a paragraph declared before it.
noinline fn isInParagraph(tape: *const Tape, parents: []const u32, n: u32) bool {
    var at = n;
    while (parents[at] != at) {
        at = parents[at];
        if (std.sort.binarySearch(Paragraph, tape.declaredParagraphs(), at, orderParagraph) != null) return true;
    }
    return false;
}

fn orderParagraph(node: u32, paragraph: Paragraph) std.math.Order {
    return std.math.order(node, paragraph.node);
}

/// Keeps the vertical alignment an element inside a paragraph declared.
pub fn appendInlineAlign(tape: *Tape, gpa: Allocator, record: InlineAlign) Allocator.Error!void {
    const paragraphs = try tape.ensureParagraphScratch(gpa);
    paragraphs.noteAlignment(record);
    const alignments = &paragraphs.alignments;
    // A second alignment for the same element goes over the first.
    if (alignments.items.len != 0 and alignments.items[alignments.items.len - 1].node == record.node) {
        alignments.items[alignments.items.len - 1] = record;
        return;
    }
    try alignments.append(gpa, record);
}

fn ensureParagraphScratch(tape: *Tape, gpa: Allocator) Allocator.Error!*inline_layout.Scratch {
    try tape.ensureLayoutScratch(gpa);
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    const scratch = tape.layout_scratch.?;
    return scratch.paragraphs orelse made: {
        const made = try gpa.create(inline_layout.Scratch);
        made.* = .{ .gpa = gpa };
        scratch.paragraphs = made;
        break :made made;
    };
}

/// What the tape keeps for its paragraphs, or null when it never declared
/// one.
pub fn paragraphScratch(tape: *const Tape) ?*inline_layout.Scratch {
    const scratch = tape.layout_scratch orelse return null;
    return scratch.paragraphs;
}

/// The paragraphs the tape declares, in declaration order.
pub fn declaredParagraphs(tape: *const Tape) []const Paragraph {
    const paragraphs = tape.paragraphScratch() orelse return &.{};
    return paragraphs.declared.items;
}

/// What the elements of the tape declare of positioning and stacking, in
/// declaration order.
pub fn declaredPositions(tape: *const Tape) []const Position {
    const positions = tape.positionScratch() orelse return &.{};
    return positions.records.items;
}

/// How element `n` is placed, by the last layout, which is `static` where the
/// tape positions nothing.
pub fn positionOf(tape: *const Tape, n: u32) style.Position {
    const positions = tape.positionScratch() orelse return .static;
    // `position.run` does not lay out a tape that positions nothing, whose index is
    // then as an earlier layout left it.
    if (positions.records.items.len == 0) return .static;
    const at = positions.index.items[n];
    return if (at == position.none) .static else positions.records.items[at].position;
}

/// Whether `position.run` lays the tape out: an element of it is positioned, or
/// one was in the last layout, whose notes that takes away.
pub fn hasPositions(tape: *const Tape) bool {
    const positions = tape.positionScratch() orelse return false;
    return (positions.records.items.len | positions.noted.count) != 0;
}

/// Appends a text and returns its index. `run` names bytes that are in
/// `bytes` already, and holds no line yet. Asserts that `texts` has room.
pub fn appendTextAssumeCapacity(tape: *Tape, run: Text) u32 {
    const index = tape.texts.items.len;
    const added = tape.texts.addOneAssumeCapacity();
    added.* = run;
    if (index < tape.last_texts.items.len) {
        const last = &tape.last_texts.items[index];
        // The spacing last, so that a text whose bytes changed, as most
        // that are declared again did, never reads it.
        if (last.len == run.len and last.size == run.size and last.line_height == run.line_height and
            std.meta.eql(last.font, run.font) and
            std.mem.eql(u8, tape.last_bytes.items[last.start..][0..last.len], tape.textBytes(run)) and
            last.spacing == run.spacing)
        {
            added.line = last.line;
            added.used = last.used;
            added.has_content = last.has_content;
            added.content = last.content;
        }
    }
    return @intCast(index);
}

/// The bytes of a text of this tape.
pub fn textBytes(tape: *const Tape, run: Text) []const u8 {
    return tape.bytes.items[run.start..][0..run.len];
}

/// Writes `bytes` over the bytes of text `index`, drops its shaped line,
/// and returns whether it did: a text of another length is left as it is,
/// since later texts name their bytes by where they start. The caller marks
/// the view to lay out again.
pub fn rewriteText(tape: *Tape, index: u32, bytes: []const u8) bool {
    const run = &tape.texts.items[index];
    if (run.len != bytes.len) return false;
    @memcpy(tape.bytes.items[run.start..][0..run.len], bytes);
    run.line = .none;
    run.has_content = false;
    if (tape.paragraphScratch()) |paragraphs| {
        for (paragraphs.kept.items) |*kept| kept.is_shaped = false;
    }
    return true;
}

/// Drops the shaped line every text holds on to. A line is shaped for one
/// size in device pixels, so a new scale needs this.
pub fn forgetLines(tape: *Tape) void {
    for (tape.texts.items) |*run| {
        run.line = .none;
        run.has_content = false;
    }
    // A paragraph builds its content again from the lines shaped anew.
    if (tape.paragraphScratch()) |paragraphs| {
        for (paragraphs.kept.items) |*kept| kept.is_shaped = false;
    }
    tape.last_texts.clearRetainingCapacity();
    tape.last_bytes.clearRetainingCapacity();
}

/// Appends a clip for the element at `node`, which has the key `key` and
/// whose innermost clipping ancestor is clip `parent`. A clip of the render
/// before with the same key gives it its offset and content. Asserts that
/// `clips` has room.
pub fn appendClipAssumeCapacity(tape: *Tape, node: u32, key: Key, parent: u32, scroll: style.Scroll) void {
    const index = tape.clips.items.len;
    const added = tape.clips.addOneAssumeCapacity();
    added.* = .{ .node = node, .key = key, .parent = parent, .scroll = scroll };
    if (scroll == .none) return;
    tape.noteScroller();
    // A body mostly declares its clips where it declared them before.
    const last = tape.last_clips.items;
    const found = if (index < last.len and last[index].key == key) index else for (last, 0..) |clip, i| {
        if (clip.key == key) break i;
    } else return;
    added.offset = last[found].offset;
    added.content = last[found].content;
    // A virtual list sizes its window of rows from the last paint's.
    added.rect = last[found].rect;
}

/// The clip of the element at `node`, as an index into `clips`, or null
/// when the element does not clip.
pub fn clipOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Clip, tape.clips.items, node, orderClip) orelse return null;
    return @intCast(index);
}

/// The decor of the element at `node`, as an index into `decors`, or null
/// when the element has none.
pub fn decorOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Decor, tape.decors.items, node, orderDecor) orelse return null;
    return @intCast(index);
}

fn orderDecor(node: u32, decor: Decor) std.math.Order {
    return std.math.order(node, decor.node);
}

/// What the elements of the tape declare of CSS's 3D space, in declaration
/// order.
pub fn declaredTransforms(tape: *const Tape) []Transform {
    const transforms = tape.transforms orelse return &.{};
    return transforms.items;
}

/// Keeps what the element at `transform.node` declares of CSS's 3D space,
/// after every element declared before it.
pub fn appendTransform(tape: *Tape, gpa: Allocator, transform: Transform) Allocator.Error!void {
    const transforms = tape.transforms orelse made: {
        const made = try gpa.create(std.ArrayList(Transform));
        made.* = .empty;
        tape.transforms = made;
        break :made made;
    };
    try transforms.append(gpa, transform);
}

/// `appendTransform` for an element that others may follow, as a restyle
/// declares it. Each record keeps the one around it, whose place moves.
pub fn insertTransform(tape: *Tape, gpa: Allocator, transform: Transform) Allocator.Error!void {
    try tape.appendTransform(gpa, transform);
    const records = tape.declaredTransforms();
    const at = std.sort.lowerBound(Transform, records[0 .. records.len - 1], transform.node, orderTransform);
    std.mem.rotate(Transform, records[at..], records.len - 1 - at);
    for (records[at + 1 ..]) |*record| {
        if (record.outer != Transform.none and record.outer >= at) record.outer += 1;
    }
}

/// Takes away what the element at `node` declares of CSS's 3D space, which it
/// does. The records inside it have the one around it around them.
pub fn removeTransform(tape: *Tape, node: u32) void {
    const at = tape.transformOf(node).?;
    const around = tape.transforms.?.orderedRemove(at).outer;
    for (tape.declaredTransforms()[at..]) |*record| {
        if (record.outer == Transform.none or record.outer < at) continue;
        record.outer = if (record.outer == at) around else record.outer - 1;
    }
}

/// Whether an element of the tape draws a picture or a path, whose texels
/// are in the atlas.
pub fn hasImages(tape: *const Tape) bool {
    for (tape.decors.items) |decor| {
        if (decor.image != null or decor.path != Decor.none) return true;
    }
    return false;
}

/// Whether an element of the tape declares a `lang` attribute. The
/// attributes are an earlier render's when this one declared no selectable.
/// Out of line: inlined into `Styles.restyleView`, it cost a sheet with no
/// `lang` about 0.04% a frame.
pub noinline fn hasLanguage(tape: *const Tape) bool {
    if (tape.attributes.items.len == 0 or tape.selectables.items.len == 0) return false;
    for (tape.attributes.items) |attribute| {
        if (attribute.name == lang) return true;
    }
    return false;
}

const lang: Attribute.Name = .named("lang");

/// The 3D record of the element at `node`, as an index into
/// `declaredTransforms`, or null when the element declares none.
pub fn transformOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Transform, tape.declaredTransforms(), node, orderTransform) orelse return null;
    return @intCast(index);
}

fn orderTransform(node: u32, transform: Transform) std.math.Order {
    return std.math.order(node, transform.node);
}

/// The clip of the element with `key`, as an index into `clips`, or null
/// when no element of the tape with that key clips.
pub fn clipByKey(tape: *const Tape, key: Key) ?u32 {
    for (tape.clips.items, 0..) |clip, i| {
        if (clip.key == key) return @intCast(i);
    }
    return null;
}

/// The innermost clip around the element at `node`, not counting the
/// element's own, as an index into `clips`, or `Clip.none`.
pub fn clipAround(tape: *const Tape, node: u32) u32 {
    const clips = tape.clips.items;
    // The last clip declared before the element is the innermost around it,
    // or lies inside that one.
    const before = std.sort.lowerBound(Clip, clips, node, orderClip);
    if (before == 0) return Clip.none;
    const ends = tape.nodes.items(.end);
    var at: u32 = @intCast(before - 1);
    while (at != Clip.none) : (at = clips[at].parent) {
        if (ends[clips[at].node] > node) return at;
    }
    return Clip.none;
}

fn orderClip(node: u32, clip: Clip) std.math.Order {
    return std.math.order(node, clip.node);
}

/// Whether the element at `node`, or one around it, has a `display` of
/// `none`, so that it makes no box. Each such element has a clip.
pub fn isUndisplayed(tape: *const Tape, node: u32) bool {
    if (tape.clips.items.len == 0) return false;
    if (tape.hasNoDisplay(node)) return true;
    var at = tape.clipAround(node);
    while (at != Clip.none) : (at = tape.clips.items[at].parent) {
        if (tape.hasNoDisplay(tape.clips.items[at].node)) return true;
    }
    return false;
}

/// Whether an element of the tape may make no box for a `display` of `none`, its own
/// or one around it.
pub inline fn mayHide(tape: *const Tape) bool {
    return tape.lasting.may_hide or tape.lasting.is_boxless;
}

/// Whether the element at `node` itself has a `display` of `none`.
pub fn hasNoDisplay(tape: *const Tape, node: u32) bool {
    const found = std.sort.binarySearch(RareLayout, tape.rare_layouts.items, node, orderRareLayout) orelse return false;
    return tape.rare_layouts.items[found].display == .none;
}

fn orderRareLayout(node: u32, record: RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

/// Passes over the elements that make no box in a walk of a tape from first
/// to last.
pub const DisplayedWalk = struct {
    /// Those that no call has passed yet.
    records: []const RareLayout,
    ends: []const u32,

    pub fn init(tape: *const Tape) DisplayedWalk {
        return .{ .records = tape.rare_layouts.items, .ends = tape.nodes.items(.end) };
    }

    /// `node`, or the first element after it that is outside each element
    /// with a `display` of `none`, which may be the end of the tape. A later
    /// call names a later element.
    pub fn from(walk: *DisplayedWalk, node: u32) u32 {
        var at = node;
        while (walk.records.len != 0 and walk.records[0].node <= at) {
            const record = walk.records[0];
            walk.records = walk.records[1..];
            if (record.node == at and record.display == .none) at = walk.ends[at];
        }
        return at;
    }
};

/// Whether the element at `node`, of a view whose key is `view_key`, was
/// declared with `id`.
pub fn hasId(tape: *const Tape, view_key: Key, node: u32, id: Id) bool {
    const keys = tape.nodes.items(.key);
    const parent = tape.nodes.items(.parent)[node];
    return keys[node] == hashKey(if (parent == node) view_key else keys[parent], id, 0);
}

/// The target of the element at `node`, as an index into `targets`, or null
/// when the element has none.
pub fn targetOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Target, tape.targets.items, node, orderNode) orelse return null;
    return @intCast(index);
}

fn orderNode(node: u32, target: Target) std.math.Order {
    return std.math.order(node, target.node);
}

/// Appends what the element at `node` declares for selectors, which is at
/// least one of `tag`, `classes`, `attributes` and `states`. The classes and
/// the attributes go into the tape, values and all.
pub fn appendSelectable(
    tape: *Tape,
    gpa: Allocator,
    node: u32,
    tag: Tag,
    classes: []const Class,
    attributes: []const style.Attribute,
    states: Selectable.States,
) Allocator.Error!void {
    // Emptied here and not with the rest of the tape, so that a view whose
    // elements declare nothing pays for one list in each render and not
    // four.
    if (tape.selectables.items.len == 0) {
        tape.classes.clearRetainingCapacity();
        tape.attributes.clearRetainingCapacity();
        tape.values.clearRetainingCapacity();
    }
    var bytes: usize = 0;
    for (attributes) |attribute| bytes += attribute.value.len;
    try tape.selectables.ensureUnusedCapacity(gpa, 1);
    try tape.classes.ensureUnusedCapacity(gpa, classes.len);
    try tape.attributes.ensureUnusedCapacity(gpa, attributes.len);
    try tape.values.ensureUnusedCapacity(gpa, bytes);

    const first_class: u32 = @intCast(tape.classes.items.len);
    tape.classes.appendSliceAssumeCapacity(classes);
    const first_attribute: u32 = @intCast(tape.attributes.items.len);
    for (attributes) |attribute| {
        tape.attributes.appendAssumeCapacity(.{ .name = attribute.name, .start = @intCast(tape.values.items.len), .len = @intCast(attribute.value.len) });
        tape.values.appendSliceAssumeCapacity(attribute.value);
    }
    tape.selectables.appendAssumeCapacity(.{
        .node = node,
        .tag = tag,
        .states = states,
        .classes = .{ .start = first_class, .end = @intCast(tape.classes.items.len) },
        .attributes = .{ .start = first_attribute, .end = @intCast(tape.attributes.items.len) },
    });
}

/// Adds `popover_open` to the states of the element at `node`, the last
/// element appended, which is anchored and so open in the top layer, as
/// `:popover-open` reads it (HTML §popover).
pub fn declarePopoverOpen(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    try tape.declareStates(gpa, node, .initOne(.popover_open));
}

/// Adds `states` to the states of the element at `node`, the last element
/// appended. An element with no record gets one with no classes and no
/// attributes, appended here so that `appendSelectable` keeps one caller
/// and inlines into it.
pub fn declareStates(tape: *Tape, gpa: Allocator, node: u32, states: Selectable.States) Allocator.Error!void {
    if (states.count() == 0) return;
    const records = tape.selectables.items;
    if (records.len != 0 and records[records.len - 1].node == node) {
        records[records.len - 1].states.setUnion(states);
        return;
    }
    if (records.len == 0) {
        tape.classes.clearRetainingCapacity();
        tape.attributes.clearRetainingCapacity();
        tape.values.clearRetainingCapacity();
    }
    const classes: u32 = @intCast(tape.classes.items.len);
    const attributes: u32 = @intCast(tape.attributes.items.len);
    try tape.selectables.append(gpa, .{
        .node = node,
        .tag = .none,
        .states = states,
        .classes = .{ .start = classes, .end = classes },
        .attributes = .{ .start = attributes, .end = attributes },
    });
}

/// The record of the element at `node`, as an index into `selectables`, or
/// null when the element declares nothing that selectors read.
pub fn selectableOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Selectable, tape.selectables.items, node, orderSelectable) orelse return null;
    return @intCast(index);
}

fn orderSelectable(node: u32, selectable: Selectable) std.math.Order {
    return std.math.order(node, selectable.node);
}

/// What the element at `node` declares for selectors. The slices are good
/// until the view renders again.
pub fn declaredBy(tape: *const Tape, node: u32) Declared {
    const index = tape.selectableOf(node) orelse return .{};
    const selectable = tape.selectables.items[index];
    return .{
        .tag = selectable.tag,
        .classes = tape.classes.items[selectable.classes.start..selectable.classes.end],
        .attributes = tape.attributes.items[selectable.attributes.start..selectable.attributes.end],
        .states = selectable.states,
        .values = tape.values.items,
    };
}

/// Keeps what the element at `node` declared for a tool that reads the
/// window, over any earlier description of it. The name is copied.
pub fn describe(tape: *Tape, gpa: Allocator, node: u32, description: accessibility.Description) Allocator.Error!void {
    try tape.accessibles.ensureUnusedCapacity(gpa, 1);
    var name: ?Accessible.Name = null;
    if (description.name) |given| {
        name = .{ .start = @intCast(tape.bytes.items.len), .len = @intCast(given.len) };
        try tape.bytes.appendSlice(gpa, given);
    }
    const record: Accessible = .{ .node = node, .role = description.role, .states = description.states(), .name = name };
    const records = &tape.accessibles;
    // A body mostly describes an element as soon as it opens it, after every
    // element it described before.
    if (records.items.len == 0 or records.items[records.items.len - 1].node < node) {
        return records.appendAssumeCapacity(record);
    }
    const at = std.sort.lowerBound(Accessible, records.items, node, orderAccessible);
    if (at < records.items.len and records.items[at].node == node) {
        records.items[at] = record;
    } else {
        records.insertAssumeCapacity(at, record);
    }
}

/// Keeps `value` as the custom property `name` of the element at `node`,
/// over its earlier value in this render. The tape gets a list of
/// transforms too, as `customs` says.
pub fn putCustom(tape: *Tape, gpa: Allocator, node: u32, name: []const u8, value: []const u8) Allocator.Error!void {
    const customs = try tape.ensureCustoms(gpa);
    try customs.put(gpa, node, name, value);
}

/// `putCustom` for the value `args` formatted by `fmt`.
pub fn printCustom(tape: *Tape, gpa: Allocator, node: u32, name: []const u8, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
    const customs = try tape.ensureCustoms(gpa);
    try customs.print(gpa, node, name, fmt, args);
}

fn ensureCustoms(tape: *Tape, gpa: Allocator) Allocator.Error!*CustomValues {
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    return CustomValues.of(gpa, &tape.customs);
}

/// The custom properties that element `node` declared, in the order it
/// declared them.
pub fn customsOf(tape: *const Tape, node: u32) []const CustomValues.Entry {
    const customs = tape.customs orelse return &.{};
    return customs.ofNode(node);
}

/// Keeps the direction element `node` declared with `Ui.styleDirection`,
/// in its record of what it hands down, over an earlier declaration.
pub fn declareDirection(tape: *Tape, gpa: Allocator, node: u32, direction: text.bidi.Direction) Allocator.Error!void {
    const record = try tape.inheritedRecord(gpa, node);
    record.direction = direction;
    record.declared_direction = direction;
}

/// Gives element `node` the direction that a sheet says, or null for that of
/// the element around it, over what it declared.
pub fn giveDirection(tape: *Tape, gpa: Allocator, node: u32, direction: ?text.bidi.Direction) Allocator.Error!void {
    const record = try tape.inheritedRecord(gpa, node);
    record.direction = direction;
}

/// Whether element `node` reads from right to left: the innermost element
/// around it that declared a direction, itself among them, says which way,
/// and where none did, what holds the tape's view does.
pub inline fn isRightToLeft(tape: *const Tape, node: u32) bool {
    if (tape.inherited.items.len == 0) return tape.isBaseRightToLeft();
    return tape.isHandedRightToLeft(node);
}

/// The writing mode of element `node`: its own, or the one it inherits.
pub fn modeOf(tape: *const Tape, node: u32) style.WritingMode {
    return tape.linesOf(node).mode();
}

/// How the lines of element `node` run.
pub fn linesOf(tape: *const Tape, node: u32) RareLayout.Marks.Lines {
    const found = std.sort.binarySearch(RareLayout, tape.rare_layouts.items, node, orderRareLayout) orelse return .horizontal_tb;
    return tape.rare_layouts.items[found].marks.lines;
}

/// Whether an element of the tape has a vertical writing mode.
pub fn hasModes(tape: *const Tape) bool {
    for (tape.rare_layouts.items) |*record| {
        if (record.marks.lines != .horizontal_tb) return true;
    }
    return false;
}

fn isBaseRightToLeft(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.is_right_to_left;
}

noinline fn isHandedRightToLeft(tape: *const Tape, node: u32) bool {
    const direction = tape.directionAround(node) orelse return tape.isBaseRightToLeft();
    return direction == .right_to_left;
}

/// The direction that the nearest element of the tape from `node` out gives
/// its text, or null where `node` has the one that the slot hands the view.
pub fn directionAround(tape: *const Tape, node: u32) ?text.bidi.Direction {
    const parents = tape.nodes.items(.parent);
    const records = tape.inherited.items;
    var at = node;
    while (true) : (at = parents[at]) {
        if (std.sort.binarySearch(Inherited, records, at, orderInherited)) |found| {
            if (records[found].direction) |direction| return direction;
        }
        if (at == 0) return null;
    }
}

/// Whether some element of the tape may read from right to left, which
/// layout asks once before it asks of each block.
pub fn hasRightToLeft(tape: *const Tape) bool {
    if (tape.isBaseRightToLeft()) return true;
    for (tape.inherited.items) |record| {
        if (record.direction == .right_to_left) return true;
    }
    return false;
}

/// Which element of a tape each element of a copy of it was made from.
pub const Sources = union(enum) {
    /// Element `i` from the `i`th after this one.
    first: u32,
    /// Element `i` from element `nodes[i]`.
    nodes: []const u32,
    /// The root from element `root`, and element `i` from the `i`th after
    /// `first`.
    under: struct { root: u32, first: u32 },

    fn of(sources: Sources, i: usize) u32 {
        return switch (sources) {
            .first => |first| first + @as(u32, @intCast(i)),
            .nodes => |nodes| nodes[i],
            .under => |under| if (i == 0) under.root else under.first + @as(u32, @intCast(i)),
        };
    }
};

/// Gives each element of `copy`, which layout runs in the place of `tape`
/// or of a part of it, the direction its source reads in, and the parts of
/// a table what else a table reads of them.
pub inline fn copyDirections(copy: *Tape, gpa: Allocator, tape: *const Tape, sources: Sources) Allocator.Error!void {
    copy.inherited.clearRetainingCapacity();
    if (tape.hasRightToLeft()) try copy.gatherDirections(gpa, tape, sources);
    if (tape.layout_scratch) |scratch| if (scratch.has_tables) try copy.gatherTableParts(gpa, tape, sources);
}

/// Gives the parts of a table in `copy` the visibility their sources have,
/// where one is `collapse`, and the borders of theirs that do not draw.
noinline fn gatherTableParts(copy: *Tape, gpa: Allocator, tape: *const Tape, sources: Sources) Allocator.Error!void {
    const visibilityOf = @import("visibility.zig").visibilityOf;
    copy.decors.clearRetainingCapacity();
    const has_collapse = for (tape.inherited.items) |record| {
        if (record.shown_visibility == .collapse) break true;
    } else false;
    if (!has_collapse and tape.decors.items.len == 0) return;
    for (copy.rare_layouts.items) |record| {
        if (!record.display.isTableKind()) continue;
        const source = sources.of(record.node);
        if (has_collapse) try copy.declareVisibility(gpa, record.node, visibilityOf(tape, source));
        const decor = tape.decors.items[tape.decorOf(source) orelse continue];
        const styles = decor.effect.border_styles;
        if (!styles.top.isNone() and !styles.right.isNone() and !styles.bottom.isNone() and !styles.left.isNone()) continue;
        // The copy may be copied in turn.
        try copy.markTable(gpa);
        const at = std.sort.lowerBound(Decor, copy.decors.items, record.node, orderDecor);
        try copy.decors.insert(gpa, at, .{ .node = record.node, .shadow = null, .gradient = null, .opacity = 1, .effect = .{ .border_styles = styles } });
    }
}

noinline fn gatherDirections(copy: *Tape, gpa: Allocator, tape: *const Tape, sources: Sources) Allocator.Error!void {
    for (copy.nodes.items(.parent), 0..) |parent, i| {
        const is_reversed = tape.isRightToLeft(sources.of(i));
        if (i != 0 and is_reversed == tape.isRightToLeft(sources.of(parent))) continue;
        try copy.declareDirection(gpa, @intCast(i), if (is_reversed) .right_to_left else .left_to_right);
    }
}

/// Keeps the visibility element `node` declared, as `declareDirection`
/// keeps a direction. The tape gets a list of transforms too, so that the
/// tests for a hidden element stand behind the test for transforms.
pub fn declareVisibility(tape: *Tape, gpa: Allocator, node: u32, visibility: ?style.Visibility) Allocator.Error!void {
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    const record = try tape.inheritedRecord(gpa, node);
    record.visibility = visibility;
    record.moveVisibility(record.moved_visibility);
}

/// Keeps whether element `node` hides everything inside it, as
/// `declareVisibility` keeps a visibility.
pub fn declareSkipped(tape: *Tape, gpa: Allocator, node: u32, skips_contents: bool) Allocator.Error!void {
    const record = try tape.inheritedRecord(gpa, node);
    try tape.declareVisibility(gpa, node, record.visibility);
    (try tape.inheritedRecord(gpa, node)).skips_contents = skips_contents;
}

/// The `pointer-events` that a sheet gave element `node` itself, or null
/// where it inherits.
pub fn pointerEventsOf(tape: *const Tape, node: u32) ?style.PointerEvents {
    const index = std.sort.binarySearch(Inherited, tape.inherited.items, node, orderInherited) orelse return null;
    return tape.inherited.items[index].pointer_events.unwrap();
}

/// The `pointer-events` that hold for element `node`, what a motion gives it
/// among them, or null for those of the one around it.
pub fn shownPointerEventsOf(tape: *const Tape, node: u32) ?style.PointerEvents {
    const index = std.sort.binarySearch(Inherited, tape.inherited.items, node, orderInherited) orelse return null;
    return tape.inherited.items[index].shownPointerEvents();
}

/// Keeps the `pointer-events` of element `node`, as `declareVisibility`
/// keeps a visibility.
pub fn declarePointerEvents(tape: *Tape, gpa: Allocator, node: u32, pointer_events: ?style.PointerEvents) Allocator.Error!void {
    const record = try tape.inheritedRecord(gpa, node);
    try tape.declareVisibility(gpa, node, record.visibility);
    (try tape.inheritedRecord(gpa, node)).pointer_events = .fromOptional(pointer_events);
    try tape.ensureLayoutScratch(gpa);
    tape.layout_scratch.?.has_pointer_events = true;
}

/// The record of element `node` in `inherited`, made empty when it has
/// none.
fn inheritedRecord(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!*Inherited {
    const records = &tape.inherited;
    if (records.items.len == 0 or records.items[records.items.len - 1].node < node) {
        try records.append(gpa, .{ .node = node, .declared = .{} });
        return &records.items[records.items.len - 1];
    }
    const at = std.sort.lowerBound(Inherited, records.items, node, orderInherited);
    if (at == records.items.len or records.items[at].node != node) try records.insert(gpa, at, .{ .node = node, .declared = .{} });
    return &records.items[at];
}

pub fn declareInherited(tape: *Tape, gpa: Allocator, node: u32, declared: style.Inherited) Allocator.Error!void {
    const records = &tape.inherited;
    // An element mostly declares it as soon as it opens, after every
    // element that declared it before.
    if (records.items.len == 0 or records.items[records.items.len - 1].node < node) {
        return records.append(gpa, .{ .node = node, .declared = declared });
    }
    const at = std.sort.lowerBound(Inherited, records.items, node, orderInherited);
    if (at < records.items.len and records.items[at].node == node) {
        records.items[at].declared = declared;
    } else {
        try records.insert(gpa, at, .{ .node = node, .declared = declared });
    }
}

/// What the element at `node` declared of what its descendants inherit, or
/// null when it declared none.
pub fn inheritedOf(tape: *const Tape, node: u32) ?style.Inherited {
    const index = std.sort.binarySearch(Inherited, tape.inherited.items, node, orderInherited) orelse return null;
    return tape.inherited.items[index].declared;
}

fn orderInherited(node: u32, record: Inherited) std.math.Order {
    return std.math.order(node, record.node);
}

/// The direction that element `node` declared with `Ui.styleDirection`, or
/// null when it declared none, as `:dir()` reads it.
pub fn declaredDirection(tape: *const Tape, node: u32) ?text.bidi.Direction {
    const index = std.sort.binarySearch(Inherited, tape.inherited.items, node, orderInherited) orelse return null;
    return tape.inherited.items[index].declared_direction;
}

/// Keeps the fields that element `node` put over its box with
/// `style.Box.with`, in its record of what it hands down.
pub fn declareAttached(tape: *Tape, gpa: Allocator, node: u32, fields: style.Box.Attached) Allocator.Error!void {
    const record = try tape.inheritedRecord(gpa, node);
    record.attached = fields;
}

/// The record of the element at `node`, as an index into `accessibles`, or
/// null when the element described nothing.
pub fn accessibleOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Accessible, tape.accessibles.items, node, orderAccessible) orelse return null;
    return @intCast(index);
}

fn orderAccessible(node: u32, record: Accessible) std.math.Order {
    return std.math.order(node, record.node);
}

/// The name that record `record` declared, or null when it declared none.
pub fn accessibleName(tape: *const Tape, record: Accessible) ?[]const u8 {
    const name = record.name orelse return null;
    return tape.bytes.items[name.start..][0..name.len];
}

/// A tape with a box, a text and a target in it, as a body declares them,
/// for the tests of `keepInto` and `eqlKept`.
fn declareSample(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.nodes.append(gpa, .{
        .kind = .box,
        .parent = 0,
        .end = 2,
        .key = @fromBackingInt(1),
        .layout = .{ .direction = .row, .align_main = .start, .align_cross = .start, .width = .{ .fixed = 40 }, .height = .{ .fit = .{} }, .padding = .all(2), .gap = 0, .scroll = .none },
        .paint = .{ .background = .rgb(0x112233), .border_color = .transparent, .border_widths = .{}, .radius = .{} },
        .payload = 0,
        .rect = undefined,
    });
    try tape.nodes.append(gpa, .{
        .kind = .text,
        .parent = 0,
        .end = 2,
        .key = @fromBackingInt(2),
        .layout = .{ .direction = .column, .align_main = .start, .align_cross = .start, .width = .{ .fit = .{} }, .height = .{ .fit = .{} }, .padding = .{}, .gap = 0, .scroll = .none },
        .paint = .{ .background = .transparent, .border_color = .transparent, .border_widths = .{}, .radius = .{} },
        .payload = 0,
        .rect = undefined,
    });
    try tape.bytes.appendSlice(gpa, "hi");
    try tape.texts.append(gpa, .{ .start = 0, .len = 2, .font = .{}, .size = 16, .line_height = 0, .color = .rgb(0xffffff), .wrap = .words });
    try tape.targets.append(gpa, .init(0, .{ .clickable = true, .hover = .{ .background = .rgb(0x445566) } }));
}

/// A tape that declared the sample, was laid out, and was kept in a spare
/// as its body ran again and declared the sample once more.
const Kept = struct {
    tape: Tape = .empty,
    spare: Tape = .empty,

    fn init(kept: *Kept, gpa: Allocator) !void {
        kept.* = .{};
        try declareSample(&kept.tape, gpa);
        for (kept.tape.nodes.items(.rect)) |*rect| rect.* = .{ .w = 40, .h = 20 };
        try kept.tape.reserveSpare(&kept.spare, gpa);
        try std.testing.expect(kept.tape.keepInto(&kept.spare));
        try std.testing.expectEqual(0, kept.tape.nodes.len);
        try declareSample(&kept.tape, gpa);
    }

    fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.tape.deinit(gpa);
        kept.spare.deinit(gpa);
    }
};

test eqlKept {
    const gpa = std.testing.allocator;
    var kept: Kept = undefined;
    try kept.init(gpa);
    defer kept.deinit(gpa);
    const tape = &kept.tape;
    try std.testing.expect(tape.eqlKept(&kept.spare));

    for (tape.nodes.items(.rect)) |*rect| rect.* = .{ .w = 5 };
    tape.texts.items[0].first_record = 3;
    tape.texts.items[0].has_content = true;
    tape.targets.items[0].record = 4;
    try std.testing.expect(tape.eqlKept(&kept.spare));

    const layouts = tape.nodes.items(.layout);
    layouts[0].gap = -0.0;
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    layouts[0].gap = 0;
    layouts[0].width = .{ .fixed = 41 };
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    layouts[0].width = .{ .fixed = 40 };
    tape.nodes.items(.paint)[0].background = .rgb(0x112234);
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    tape.nodes.items(.paint)[0].background = .rgb(0x112233);
    tape.bytes.items[1] = 'o';
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    tape.bytes.items[1] = 'i';
    tape.texts.items[0].color = .rgb(0xfffffe);
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    tape.texts.items[0].color = .rgb(0xffffff);
    tape.targets.items[0].hover.background = .rgb(0x445567);
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    tape.targets.items[0].hover.background = .rgb(0x445566);
    try std.testing.expect(tape.eqlKept(&kept.spare));
    // The hover look sets no border color, so the tape holds whatever was there.
    tape.targets.items[0].hover.border_color = .rgb(0x112233);
    try std.testing.expect(tape.eqlKept(&kept.spare));
    tape.targets.items[0].hover.set.border_color = true;
    try std.testing.expect(!tape.eqlKept(&kept.spare));
    tape.targets.items[0].hover.set.border_color = false;
    try tape.decors.append(gpa, .init(0, .{ .opacity = 0.5 }));
    try std.testing.expect(!tape.eqlKept(&kept.spare));
}

test restore {
    const gpa = std.testing.allocator;
    var kept: Kept = undefined;
    try kept.init(gpa);
    defer kept.deinit(gpa);
    kept.tape.restore(&kept.spare);
    try std.testing.expectEqual(geometry.Rect{ .w = 40, .h = 20 }, kept.tape.nodes.items(.rect)[0]);
    try std.testing.expectEqualStrings("hi", kept.tape.textBytes(kept.tape.texts.items[0]));
    try std.testing.expectEqual(2, kept.spare.nodes.len);
}

test "a change of what an element declares of positioning alone is caught, and the declarations swap with the tape" {
    const gpa = std.testing.allocator;
    var tape: Tape = .empty;
    defer tape.deinit(gpa);
    var spare: Tape = .empty;
    defer spare.deinit(gpa);
    try declareSample(&tape, gpa);
    try tape.appendPosition(gpa, .{ .node = 0, .position = .relative, .inset = .{ .top = .{ .fixed = 10 } }, .z_index = 1 });
    try std.testing.expect(!tape.keepInto(&spare));
    try std.testing.expectEqual(0, tape.declaredPositions().len);

    try declareSample(&tape, gpa);
    try tape.appendPosition(gpa, .{ .node = 0, .position = .relative, .inset = .{ .top = .{ .fixed = 10 } }, .z_index = 1 });
    try tape.reserveSpare(&spare, gpa);
    try std.testing.expect(tape.keepInto(&spare));
    try std.testing.expectEqual(0, tape.declaredPositions().len);

    try declareSample(&tape, gpa);
    try tape.appendPosition(gpa, .{ .node = 0, .position = .relative, .inset = .{ .top = .{ .fixed = 11 } }, .z_index = 1 });
    try std.testing.expect(!tape.eqlKept(&spare));
    tape.positionScratch().?.records.items[0].inset.top = .{ .fixed = 10 };
    try std.testing.expect(tape.eqlKept(&spare));

    tape.positionScratch().?.records.items[0].z_index = 2;
    tape.restore(&spare);
    try std.testing.expectEqual(1, tape.declaredPositions()[0].z_index);
}

test hashKey {
    const root: Key = @fromBackingInt(0);
    const first = hashKey(root, .none, 0);
    try std.testing.expect(first != root);
    try std.testing.expect(first != hashKey(root, .none, 1));
    try std.testing.expect(hashKey(first, .none, 0) != first);
    try std.testing.expect(hashKey(root, .named("save"), 0) != first);
    try std.testing.expectEqual(hashKey(root, .named("save"), 0), hashKey(root, .named("save"), 7));
    try std.testing.expectEqual(hashKey(root, .index(3), 0), hashKey(root, .index(3), 1));
}

test viewKey {
    const slot = hashKey(@fromBackingInt(0), .none, 0);
    for ([_]Id{ .none, .named("save") }) |id| {
        try std.testing.expect(hashKey(viewKey(slot), id, 0) != hashKey(slot, id, 0));
    }
}

test "a clip reveals a rectangle by the least scroll, and shows the top of one taller than itself" {
    const clip: Clip = .{ .node = 0, .key = @fromBackingInt(1), .parent = Clip.none, .scroll = .vertical, .offset = .{ .y = 50 }, .rect = .{ .x = 0, .y = 10, .w = 100, .h = 100 } };
    try std.testing.expectEqual(geometry.Point{ .y = 50 }, clip.reveal(.{ .y = 70, .w = 10, .h = 20 }));
    try std.testing.expectEqual(geometry.Point{ .y = 30 }, clip.reveal(.{ .y = 40, .w = 10, .h = 20 }));
    try std.testing.expectEqual(geometry.Point{ .y = 90 }, clip.reveal(.{ .y = 180, .w = 10, .h = 20 }));
    try std.testing.expectEqual(geometry.Point{ .y = 190 }, clip.reveal(.{ .y = 200, .w = 10, .h = 300 }));
    try std.testing.expectEqual(geometry.Point{ .y = 50 }, clip.reveal(.{ .x = 500, .y = 70, .w = 10, .h = 20 }));
}

test List {
    var list: List = .{ .count = 1000, .row_height = 20, .overscan = 2, .lead = 4 };
    try std.testing.expectEqual(List.Rows{ .first = 0, .end = 5 }, list.shown(0, 100));
    try std.testing.expectEqual(List.Rows{ .first = 0, .end = 8 }, list.window(0, 100));
    try std.testing.expectEqual(List.Rows{ .first = 1, .end = 7 }, list.shown(30, 100));
    try std.testing.expectEqual(List.Rows{ .first = 0, .end = 10 }, list.window(30, 100));
    try std.testing.expectEqual(List.Rows{ .first = 995, .end = 1000 }, list.shown(1e6, 100));
    try std.testing.expectEqual(List.Rows{ .first = 992, .end = 1000 }, list.window(1e6, 100));

    list.rows = list.window(0, 100);
    try std.testing.expect(list.covers(0, 100));
    try std.testing.expect(list.covers(44, 100));
    try std.testing.expect(!list.covers(45, 100));
    list.rows = list.window(1e6, 100);
    try std.testing.expect(list.covers(1e6, 100));
    try std.testing.expect(!list.covers(0, 100));

    try std.testing.expectEqual(null, list.rowAt(3));
    try std.testing.expectEqual(0, list.rowAt(4));
    try std.testing.expectEqual(1, list.rowAt(24));
    try std.testing.expectEqual(999, list.rowAt(20003.5));
    try std.testing.expectEqual(null, list.rowAt(20004));

    const none: List = .{ .count = 0, .row_height = 20, .overscan = 2, .lead = 0 };
    try std.testing.expectEqual(List.Rows{}, none.window(500, 100));
    try std.testing.expect(none.covers(500, 100));
}

test Id {
    try std.testing.expect(Id.named("save") != Id.named("load"));
    try std.testing.expectEqual(Id.named("save"), Id.named("save"));
    try std.testing.expect(Id.index(1) != Id.index(2));
    try std.testing.expect(Id.index(0) != .none);
}

test Class {
    var name: [4]u8 = "card".*;
    _ = &name;
    try std.testing.expectEqual(Class.named("card"), Class.fromName(&name));
    try std.testing.expect(Class.named("card") != Class.named("cards"));
    try std.testing.expect(Class.fromName("") != .none);
    try std.testing.expect(@backingInt(Tag.named("card")) != @backingInt(Class.named("card")));
    try std.testing.expect(@backingInt(Attribute.Name.named("card")) != @backingInt(Class.named("card")));
    try std.testing.expect(@backingInt(Id.named("card")) != @backingInt(Class.named("card")));
}

// The walks that read the side list of `Selectable` records live with the
// rest of the style engine, whose `css/root.zig` does not reach them yet.
test {
    _ = @import("css/tree.zig");
}

/// A value of `T` that differs from `value`, or null for a type that the
/// test below does not change, such as a slice or a union. It walks the
/// type as `std.meta.eql` does.
fn otherValue(comptime T: type, comptime value: T) ?T {
    return switch (@typeInfo(T)) {
        .bool => !value,
        .int, .float => if (value == 0) 1 else 0,
        .@"enum" => |info| inline for (info.field_names) |name| {
            if (@field(T, name) != value) break @field(T, name);
        } else null,
        .optional => |info| if (value == null) someValue(info.child) else null,
        .@"struct" => |info| inline for (info.field_names, info.field_types) |name, Field| {
            if (comptime otherValue(Field, @field(value, name))) |other| {
                var changed = value;
                @field(changed, name) = other;
                break changed;
            }
        } else null,
        else => null,
    };
}

/// Some value of `T`, for an optional that holds none: a struct whose
/// fields all have defaults, as `FieldAttributes.defaultValue` in
/// std/lang.zig reads them, and a pointer to one.
fn someValue(comptime T: type) ?T {
    return switch (@typeInfo(T)) {
        .bool => true,
        .int, .float => 1,
        .@"enum" => |info| @field(T, info.field_names[0]),
        .@"struct" => |info| for (info.field_attrs) |attrs| {
            if (attrs.default_value_ptr == null) break null;
        } else @as(T, .{}),
        .pointer => |info| if (info.size == .one and info.attrs.@"const") pointer: {
            const pointee = comptime someValue(info.child) orelse break :pointer null;
            break :pointer &struct {
                const held = pointee;
            }.held;
        } else null,
        else => null,
    };
}

// `Ui.append` keeps a record beside an element only when the box's
// predicate says so. Each field of `Box` is changed from its default
// alone, and a record that comes out different must be one its predicate
// keeps.
test "a field that changes a box's record is one whose predicate keeps the record" {
    const Box = style.Box;
    const default: Box = .{};
    const checks = .{
        .{ "isTarget", Box.isTarget, Target, "Target" },
        .{ "hasDecor", Box.hasDecor, Decor, "Decor" },
        .{ "hasRareLayout", Box.hasRareLayout, RareLayout, "RareLayout" },
        .{ "isGrid", Box.isGrid, Grid, "Grid" },
        .{ "hasTransform", Box.hasTransform, Transform, "Transform" },
        .{ "isPositioned", Box.isPositioned, Position, "Position" },
    };
    var misses: usize = 0;
    const info = @typeInfo(Box).@"struct";
    @setEvalBranchQuota(100_000);
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime otherValue(Field, @field(default, name))) |value| {
            var changed = default;
            @field(changed, name) = value;
            inline for (checks) |check| {
                if (!std.meta.eql(check[2].init(0, changed), check[2].init(0, default)) and !check[1](changed)) {
                    std.debug.print("Box.{s} changes Tape.{s}, and Box.{s} leaves the record out\n", .{ name, check[3], check[0] });
                    misses += 1;
                }
            }
        }
    }
    try std.testing.expectEqual(0, misses);
}

test "RareLayout.isPlain: a record is plain until a field but its node changes" {
    const plain: RareLayout = .{ .node = 3 };
    try std.testing.expect(plain.isPlain());
    const info = @typeInfo(RareLayout).@"struct";
    @setEvalBranchQuota(100_000);
    inline for (info.field_names, info.field_types) |name, Field| {
        if (comptime std.mem.eql(u8, name, "node")) continue;
        if (comptime otherValue(Field, @field(plain, name))) |value| {
            var changed = plain;
            @field(changed, name) = value;
            try std.testing.expect(!changed.isPlain());
        }
    }
    try std.testing.expect(!(RareLayout{ .node = 3, .max_width = .{ .fixed = 40 } }).isPlain());
    try std.testing.expect(!(RareLayout{ .node = 3, .margin = .{ .left = .auto } }).isPlain());
}

test "a wrapping goes over what a text declared and comes off again" {
    var run: Text = .{ .start = 0, .len = 0, .font = .{}, .size = 16, .line_height = 0, .color = .rgb(0), .wrap = .auto, .overflow = .visible };
    run.wrapAs(.{ .mode = .wrap, .clamp = .of(3, true) });
    try std.testing.expectEqual(style.Wrap.words, run.wrap);
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    try std.testing.expectEqual(3, run.max_lines);
    run.wrapAs(.{ .mode = .nowrap });
    try std.testing.expectEqual(style.Wrap.none, run.wrap);
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    try std.testing.expectEqual(null, run.max_lines);
    run.unwrap();
    try std.testing.expectEqual(Text.DeclaredCut{}, run.declared);
    run.max_lines = 2;
    run.wrap = .words;
    run.wrapAs(.{ .overflow = .ellipsis, .clamp = .of(5, false) });
    try std.testing.expectEqual(2, run.max_lines);
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    run.unwrap();
    try std.testing.expectEqual(style.Wrap.words, run.wrap);
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    try std.testing.expectEqual(2, run.max_lines);
    run.wrap = .none;
    run.wrapAs(.{ .mode = .wrap });
    try std.testing.expectEqual(style.Wrap.none, run.wrap);
    run.wrapAs(.{ .mode = .wrap, .is_mode_important = true });
    try std.testing.expectEqual(style.Wrap.words, run.wrap);
    run.unwrap();
    try std.testing.expectEqual(style.Wrap.none, run.wrap);
}

test "a text takes the value of text-overflow at its end edge, and keeps the side it declared" {
    var run: Text = .{ .start = 0, .len = 0, .font = .{}, .size = 16, .line_height = 0, .color = .rgb(0), .wrap = .none, .overflow = .visible };
    run.wrapAs(.{ .overflow = .ellipsis_right });
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    run.wrapAs(.{ .overflow = .ellipsis_left });
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    run.bidi.direction = .right_to_left;
    run.wrapAs(.{ .overflow = .ellipsis_left });
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    run.wrapAs(.{ .overflow = .ellipsis_right });
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    run.unwrap();
    run.overflow = .ellipsis_middle;
    run.wrapAs(.{ .overflow = .ellipsis });
    try std.testing.expectEqual(style.Text.Overflow.ellipsis_middle, run.overflow);
    run.wrapAs(.{ .clamp = .of(2, true) });
    try std.testing.expectEqual(style.Text.Overflow.ellipsis_middle, run.overflow);
    run.wrapAs(.{ .overflow = .clip });
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    run.unwrap();
    try std.testing.expectEqual(style.Text.Overflow.ellipsis_middle, run.overflow);
}
