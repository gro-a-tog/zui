//! One view's elements in declaration order, as struct-of-arrays columns.
//!
//! An element stores the index one past its last descendant in `end`. The
//! children of element `n` start at `n + 1`, the next sibling of child `c` is
//! `end[c]`, and the walk stops at `end[n]`. Layout writes each element's
//! rectangle into the same rows.
//!
//! Modelled on std/zig/Ast.zig: `nodes` is a `MultiArrayList`, and a node
//! refers to anything of variable size by index. A text element names its
//! text as a node of std/zig/Zir.zig names a string: by where it starts in
//! one list of bytes. What few elements have past layout and paint lives in
//! a list beside `nodes`, as `extra_data` does in Ast.zig, so that an
//! element which lacks it pays nothing for it: `targets` for input,
//! `selectables` for what selectors read, `clips` for clipping and
//! scrolling, `decors` for shadows, gradients, opacity, pictures and
//! what `style/paint.zig` holds,
//! `transforms` for 3D transforms, `accessibles` for what a tool that reads
//! the window sees, `rare_layouts` and `grids` for flexbox, `display` and CSS
//! grid, and `inherited` for what an element hands down to its descendants,
//! the direction its texts read in among it, and `customs` for the custom
//! properties its body gives it at run time.
//! What elements declare of positioning and `z-index` lives in the layout
//! scratch, as `LayoutScratch.position`.
//!
//! A tape that an event pass reached may keep what it held in a spare tape
//! as its body runs again, as a segment of the scene keeps what it was
//! drawn with: `keepInto` empties it into the spare, `eqlKept` then tells
//! whether the render declared the same, and `restore` gives back the tape
//! that was laid out and painted, so that the window lays out, paints and
//! draws nothing for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.lang.assert;
const accessibility = @import("accessibility.zig");
const geometry = @import("geometry.zig");
const icon = @import("icon.zig");
const space = @import("space.zig");
const style = @import("style.zig");
const grid = @import("layout/grid.zig");
const block = @import("layout/block.zig");
const float = @import("layout/float.zig");
const image_fit = @import("image/fit.zig");
const inline_layout = @import("layout/inline.zig");
const css_table = @import("layout/table.zig");
const Paths = @import("path/Declared.zig");
const Decorations = @import("scene/text_decoration.zig").Declared;
const TextShadows = @import("scene/text_shadow.zig").Declared;
pub const CustomValues = @import("CustomValues.zig");
const position = @import("layout/position.zig");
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
/// classes, as an atom of a seed of its own that no class selector gives:
/// `.classes = &.{ .named("card"), Tape.custom_state.named("loading") }`.
/// The tape, the index and the invalidation sets then treat it as they
/// treat a class.
pub const custom_state = struct {
    pub fn named(comptime name: []const u8) Class {
        return comptime fromName(name);
    }

    pub fn fromName(name: []const u8) Class {
        // The lowest bit keeps every name off `none`, as `Atom` does.
        return @fromBackingInt(std.hash.Wyhash.hash(5, name) | 1);
    }
};

/// A name that selectors match, as a hash of the name, as `Id` names an
/// element. `named` takes the hash in the compiler from a literal, and
/// `fromName` at run time from bytes, so a body's literal, a string the app
/// builds, a sheet compiled at build time and a sheet read at run time all
/// give one value for one name, with no table of names shared between them.
/// Each kind of name hashes with its own seed, so a tag and a class of the
/// same name differ, and neither equals an `Id`.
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
/// view's first element takes the key of the slot that mounts the view as
/// its parent's.
pub fn hashKey(parent: Key, id: Id, ordinal: u32) Key {
    // An id has its lowest bit set, so a place shifted left never equals one.
    const salt = if (id != .none) @backingInt(id) else @as(u64, ordinal) << 1;
    // The constant keeps 0 from hashing to itself, which would give a first
    // child its parent's key.
    return @fromBackingInt(std.hash.int((@backingInt(parent) +% 0x9e3779b97f4a7c15) ^ salt));
}

/// A box that a sheet's `::before`, `::after` or `::marker` makes. `Ui`
/// declares it as the first or the last child of its element, as
/// css-pseudo-4 §generated-content places them, for an element that the
/// sheet may give one, and the cascade styles it from the rules of its
/// pseudo-element. A list item's marker comes first, before its `::before`
/// box (css-pseudo-4 §3).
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

/// The boxes generated for the element at `node` of the columns `nodes`,
/// as indices into them and by the tags of `Generated`: its `::before`
/// box, its first child or the child after a paragraph's anchor, or after
/// its marker, its `::after` box, its last child, and its marker, the
/// first child or the child after the anchor.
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
    /// Written by layout: whether the element lays out a grid of its own,
    /// is a subgrid of the grid it is in, or is only an item, and for a grid
    /// of its own, its layout among the `grid_layouts` of `LayoutScratch`
    /// and its items in `grid_items`.
    role: Role = .item,
    layout: u32 = 0,
    first: u32 = 0,
    last: u32 = 0,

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

/// What an element declares of its layout past the rows and columns that
/// `Layout` holds: flexbox, CSS's box sizing, its `display`, floats,
/// tables and `vertical-align`. Few elements declare any of it, so it
/// lives in `rare_layouts`, and an element that lacks it pays nothing for
/// it. One with every field at its default lays out as one without.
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
    aspect_ratio: f32 = 0,
    box_sizing: style.BoxSizing = .border_box,
    /// The axes along which its size does not depend on its content, which
    /// a style sheet's `contain` and `container-type` give it.
    contain: Contain = .none,
    float: style.Float = .none,
    clear: style.Clear = .none,
    /// What its lengths hold past their fields, as `style.Box.lengths`
    /// says, as an index into the `lengths` of `LayoutScratch`, or `none`
    /// for a record that holds none. Few records hold any, and in line
    /// they made every record 80 bytes larger, which every restyle copied
    /// and compared.
    lengths: u32 = none,
    /// Whether its padding has a share of its containing block's width in
    /// its lengths, which layout asks of every record.
    has_padding_share: bool = false,
    /// Whether it clips its children, as `style.Box.clip` and a sheet's
    /// `overflow` other than `visible` say, which makes it a scroll
    /// container to flexbox's automatic minimum, as CSS's `overflow:
    /// hidden` does (css-flexbox-1 §4.5). zui's `clip` stands for `hidden`
    /// and `clip` alike, and takes the first, which sheets mostly mean.
    is_clipping: bool = false,
    /// Written by layout: what the shares of its padding added to the
    /// padding in its `Layout`, which layout takes away before it resolves
    /// them again, and which the cascade takes away to read what the body
    /// declared. In the record, not beside its lengths, since a copy of a
    /// tape that layout makes shares its `LayoutScratch` and keeps what
    /// the shares added in its own records.
    padding_added: geometry.Edges = .{},
    /// The fractions of its content box that its gaps add, as
    /// `style.Box.gap_percent` and `line_gap_percent` say.
    gap_percent: f32 = 0,
    line_gap_percent: f32 = 0,
    /// What a table, a part of one or a caption declares, as the fields of
    /// `style.Box` of the same names say.
    table_layout: style.TableLayout = .auto,
    border_collapse: style.BorderCollapse = .separate,
    border_spacing: style.BorderSpacing = .{},
    caption_side: ?style.CaptionSide = null,
    empty_cells: ?style.EmptyCells = null,
    column_span: u16 = 1,
    row_span: u16 = 1,
    vertical_align: style.VerticalAlign = .baseline,

    /// The `flexbox` of an element that declared none of it, and the
    /// `lengths` of a record that holds none.
    pub const none = std.math.maxInt(u32);

    /// Size containment, of css-contain-3 §containment-size and
    /// §containment-inline-size: along a contained axis, the element is
    /// sized as if it had no content.
    pub const Contain = enum(u2) {
        none,
        /// Along the inline axis, which is the horizontal one.
        inline_size,
        size,
    };

    /// What `box` declares for the element at `node`, past its lengths,
    /// which `Tape.appendRareLayout` keeps. Inline, so that `Ui.open` hands
    /// over these fields alone and the box can stay in registers.
    pub inline fn init(node: u32, box: style.Box) RareLayout {
        return .{
            .node = node,
            .display = box.display,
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
            .aspect_ratio = box.aspect_ratio,
            .box_sizing = box.box_sizing,
            .float = box.float,
            .clear = box.clear,
            .has_padding_share = if (box.lengths) |lengths| lengths.hasPaddingShare() else false,
            .is_clipping = box.clip,
            .gap_percent = box.gap_percent,
            .line_gap_percent = box.line_gap_percent,
            .table_layout = box.table_layout,
            .border_collapse = box.border_collapse,
            .border_spacing = box.border_spacing,
            .caption_side = box.caption_side,
            .empty_cells = box.empty_cells,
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
    /// Where `color` comes from, which says which looks reach the text: the
    /// innermost element around it that set a text color, with
    /// `Ui.styleText` or by a sheet, as an index into `nodes`, or the root
    /// when none did, since the root stands for the slot of the view and
    /// what the slot hands down. `own_color` when the text set its color
    /// itself. A look's `color` on this element, or on one inside it and
    /// around the text, colors it.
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
    /// text rewrites.
    first_record: u32 = 0,
    end_record: u32 = 0,
    /// What the text declared of `wrap`, `overflow` and `max_lines`, kept
    /// while the wrapping of its spacing puts its own over them. It sits
    /// in what was padding, so a text is no larger for it.
    declared: DeclaredCut = .{},

    /// Puts what `wrapping`, the wrapping of the text's spacing, says of
    /// how its rows are cut over what the text declared: whether they
    /// wrap, as `Wrapping.isWrapping` ranks a mode against the text's own
    /// `wrap`, whether one shows an ellipsis, and how many show where the
    /// text declared no number of its own, which ranks over a sheet's as a
    /// text's own font does. What it declared stays in `declared`, so
    /// that another wrapping, or none, starts from it again. Not for the
    /// anchor of a paragraph, whose lines the paragraph cuts.
    ///
    /// The text takes the value of `text-overflow` at the end edge of its
    /// line, by its `direction`. An ellipsis there keeps the side of the
    /// row the text declared one on, since no value of CSS names a side,
    /// and `clip` puts it away.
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
            .ellipsis_left, .ellipsis_right => unreachable,
        }
        if (declared.is_clamped) {
            run.max_lines = wrapping.clamp.lines;
            if (wrapping.clamp.has_ellipsis and run.overflow == .visible) run.overflow = .ellipsis;
        }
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
        /// the wrapping.
        is_clamped: bool = false,
        _: u2 = 0,
    };
};

/// A `::marker` text that a counter style of a bullet shows, which paint
/// draws as a shape in the place of its glyph, as css-counter-styles-3
/// §6.1 lets a user agent draw disc, circle and square, and the triangles
/// of `disclosure-open` and `disclosure-closed`.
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

/// What an element that lays its children out as a paragraph declared:
/// runs of text, inline boxes, icons and views on lines, as an inline
/// formatting context of css-inline-3 holds them. Its first child is its
/// anchor, a text of no bytes in the paragraph's own style, which is the
/// strut of each line, and through which layout asks the text system for
/// the paragraph's size. Every other text inside it is a run.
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
};

/// What an element inside a paragraph declared of its place on the line.
/// An element that declares none sits on the baseline.
pub const InlineAlign = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    vertical_align: inline_layout.VerticalAlign = .baseline,
    /// The embedding or isolate an inline box opens, as CSS's
    /// `unicode-bidi` does on an inline box.
    unicode_bidi: text.bidi.UnicodeBidi = .normal,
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

/// What an element declared of the properties its descendants inherit,
/// with `Ui.styleText`, which is how a restyle with no body finds what the
/// element hands down. Most elements declare none of it and have no
/// record. A text and an icon keep what they set themselves in their own
/// row, as `Own`.
pub const Inherited = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    declared: style.Inherited,
    /// The direction it declared with `Ui.styleDirection`, or null. It is
    /// kept apart from `declared`, which the cascade compares for every
    /// element, and which it made 2% dearer in the benchmark's sheet scenes.
    direction: ?text.bidi.Direction = null,
    /// The fields it put over its box with `style.Box.with`, which a sheet
    /// read at run time takes as its own declarations even where they hold
    /// zui's default. A list of its own cost every view that keeps its
    /// tape, sheet or none, which the benchmark's text scene showed.
    attached: style.Box.Attached = .empty,
    /// The visibility it declared with `Ui.styleVisibility` or a sheet gave
    /// it, or null for what the elements around it hand down. It sits where
    /// the record had padding.
    visibility: ?style.Visibility = null,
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
    /// element around it.
    alpha: f32 = 1,
    /// Where the element stands in the order the keys move the focus
    /// through, as `Ui.tabIndex` gave it. It stands in the padding after
    /// `flags`, so a target keeps the room it had.
    tab_index: i16 = 0,

    /// The `record` of an element that paint has not reached or that has no
    /// look. It is past the end of every segment.
    pub const no_record = std.math.maxInt(u32);

    /// What a target keeps of a `style.Look`: the value of each field the
    /// look sets, and in `set` which those are. Kept so, the three looks of
    /// a target take the room they took before a look could set a color,
    /// which every walk over the targets pays for in a frame. `init` fails
    /// to compile when `style.Look` gains a field that this lacks.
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
    };

    /// Sixteen bits, since the eight that fit a byte ran out. A target
    /// keeps the room it had, as its flags stand in the padding after
    /// `node`.
    pub const Flags = bitpack struct(u16) {
        clickable: bool = false,
        /// The element has a hover look.
        hover: bool = false,
        /// The element has an active look.
        active: bool = false,
        /// The element has a focus look.
        focus: bool = false,
        focusable: bool = false,
        scrollable: bool = false,
        /// The element is a scroll container, which zui moves.
        scrolls: bool = false,
        /// A look of the element sets a color.
        tints: bool = false,
        /// The element is a box that declares a pointer shape or that it can
        /// be dragged, which its `payload` holds as a `hit.Handle`. The flag
        /// lets a hit test pass over every other element without reading
        /// its payload.
        handle: bool = false,
        /// The element declares a transition or an animation, which moves
        /// its record with no paint, as a look rewrites it.
        animates: bool = false,
        /// The element keeps the focus inside it, as `Ui.tabGroup` says.
        tab_group: bool = false,
        /// A drag drops its payload on the element, as `Ui.acceptDrops`
        /// says.
        droppable: bool = false,
        _: u4 = 0,

        /// What makes an element take the pointer.
        pub const pointer: Flags = .{ .clickable = true, .hover = true, .focusable = true, .handle = true, .droppable = true };

        /// The looks an element may have, and its motion, which rewrites
        /// its record as a look does.
        pub const looks: Flags = .{ .hover = true, .active = true, .focus = true, .animates = true };

        /// Whether any flag of `wanted` is set.
        pub fn hasAny(flags: Flags, wanted: Flags) bool {
            return (@backingInt(flags) & @backingInt(wanted)) != 0;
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
                .handle = box.cursor != .default or box.draggable,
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
    /// product of its opacity and the opacity of every element around it.
    alpha: f32 = 1,
    /// Written by paint, for a decor whose opacity is under one, that is a
    /// group or that decorates text: the innermost element around this one
    /// that is one of those too, as an index into `decors`, or `none`.
    parent: u32 = none,
    /// Written by paint, for a decor that is a group: the group, as an
    /// index into its segment's `scene.Effects.groups`, or `none`.
    group: u32 = none,
    /// What it paints of `style/paint.zig`, which `style.Box.hasEffect`
    /// says it has.
    effect: Effect = .{},

    pub const none = std.math.maxInt(u32);

    /// What `box` declares for the element at `node`.
    pub fn init(node: u32, box: style.Box) Decor {
        return .{ .node = node, .shadow = box.shadow, .gradient = box.gradient, .opacity = box.opacity, .effect = .init(box) };
    }

    /// Whether what the element and its descendants paint goes into a
    /// texture first, as `style.Box.isGroup` says.
    pub fn isGroup(decor: *const Decor) bool {
        return decor.effect.isGroup();
    }
};

/// What an element paints of `style/paint.zig`, its fields as `style.Box`
/// names them.
pub const Effect = struct {
    border_styles: style.BorderStyles = .solid,
    border_colors: ?style.BorderColors = null,
    outline: ?style.Outline = null,
    backgrounds: []const style.Background = &.{},
    /// The shadows past the first, as `style.Box.more_shadows` lists them,
    /// as a pointer and a count, which sits where the struct had padding,
    /// so that every decor grows by eight bytes and not by a slice's
    /// sixteen. `moreShadows` gives them as a slice.
    more_shadows_ptr: [*]const style.Shadow = &[_]style.Shadow{},
    more_shadows_len: u32 = 0,
    clip_path: ?*const style.ClipPath = null,
    filter: []const style.Filter = &.{},
    backdrop_filter: []const style.Filter = &.{},
    images: ?*const style.Images = null,
    blend: style.Blend = .normal,
    /// The lines the element draws across the text inside it, which
    /// `Ui.decorateText` or a sheet's `text-decoration` gives it, as one
    /// past its index into the tape's `decorations`, or 0 for none. Paint
    /// draws them once the element's descendants have painted, as
    /// `scene/text_decoration.zig` says. No field of `style.Box` holds
    /// them, and an index sits where the struct had padding, which a
    /// decoration itself would not: a decor larger by 40 bytes made a frame
    /// of the benchmark's `sheet apply` cost 0.09% more instructions.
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
        return effect.clip_path != null or effect.filter.len != 0 or effect.backdrop_filter.len != 0 or (effect.images != null and effect.images.?.hasMask()) or effect.blend != .normal;
    }
};

/// What an element declares of positioning and stacking: how it is placed,
/// its insets and its `z-index`. Few elements declare any, so it lives in
/// `LayoutScratch.position`, and an element that lacks it pays nothing for
/// it.
pub const Position = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    position: style.Position,
    inset: style.Inset,
    z_index: ?i32,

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
    origin: style.Origin,
    /// The style it is drawn with, which is `flat` for an element that clips
    /// or whose opacity is under one, whatever it declared, as CSS's
    /// grouping properties make it.
    style: style.TransformStyle,
    perspective: ?f32,
    perspective_origin: style.Origin,
    backface: style.BackfaceVisibility,
    /// How the element moves to new values of what it declares, which
    /// `animation` reads when the body that declares it ends.
    transition: ?*const style.Transition,
    /// The animations it runs through keyframes, which `animation` reads as
    /// it reads `transition`.
    animation: ?*const style.Animation,
    /// What a sheet's individual transform properties give it, which
    /// css-transforms-2 §ctm applies before `matrix`.
    individual: style.Individual = .none,
    /// Written by paint: how the element's plane meets the planes around
    /// it, or `none` when the element draws in the plane around it.
    role: Role = .none,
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
        /// A transformed element, or one that starts a context, inside a
        /// plane whose context it is not part of. It is drawn flat into that
        /// plane, as a painting effect, and the planes of a context it
        /// starts are drawn there in paint order.
        flattened,
    };

    /// What `box` declares for the element at `node`.
    pub fn init(node: u32, box: style.Box) Transform {
        const groups = box.isClip() or box.opacity != 1;
        return .{
            .node = node,
            .matrix = box.transform,
            .origin = box.transform_origin,
            .style = if (groups) .flat else box.transform_style,
            .perspective = box.perspective,
            .perspective_origin = box.perspective_origin,
            .backface = box.backface_visibility,
            .transition = box.transition,
            .animation = box.animation,
        };
    }

    /// Whether its transition or its animation moves `transform` or an
    /// individual transform, which gives the element a plane of its own, at
    /// rest too.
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
    /// pseudo-class reads it: `:disabled` and `:enabled`, `:checked`,
    /// `:open` and `:closed`, `:invalid` and `:valid`, `:read-only` and
    /// `:read-write`, `:placeholder-shown`, `:required` and `:optional`,
    /// `:indeterminate`, `:default`, `:autofill`, `:in-range`,
    /// `:out-of-range`, `:blank`, `:link` and `:any-link`, `:target`,
    /// `:modal`, `:fullscreen` and `:popover-open`. Hover, press and focus
    /// are no declared states: the pointer and the focus know them by the
    /// element's key.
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
        /// `:visited` matches no element, as browsers keep it for privacy.
        link,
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
/// window, such as a screen reader. A text and a slot are seen too, and need
/// no record: the tool finds them by their kind. Records are written only
/// while a tool listens, so a tape has none otherwise.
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
/// declared `clip`. A scroll container's offset is state that zui keeps for
/// the element: a render that declares the element again under the same key
/// takes it over, and a render that leaves the element out drops it.
pub const Clip = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    key: Key,
    /// The innermost clip around this one, as an index into `clips`, or
    /// `none`.
    parent: u32,
    scroll: style.Scroll,
    /// What css-scrollbars-1's `scrollbar-width` asks of the bars the
    /// window draws over the clip, which `Ui.styleScrollbar` sets. It sits
    /// in the padding after `scroll`, so a clip keeps its size: at 96 bytes
    /// with the colors too, a frame of the benchmark's table that scrolls
    /// cost 2% more, in hit tests that walk the clips. A scroll reads it
    /// with the clip, so a container that asks for no bar costs a scroll
    /// one test.
    scrollbar: style.ScrollbarWidth = .auto,
    /// Written by paint: whether the element's padding edge has a curve,
    /// which then cuts what the clip holds, as css-backgrounds-3
    /// §corner-clipping asks, and keeps the pointer from what it holds
    /// outside the curve. The radii are the element's, so the clip keeps a
    /// byte and its size: a clip is walked by every hit test inside it.
    is_round: bool = false,
    /// How far the children are moved up and to the left, in logical
    /// pixels. Paint keeps it between zero and what `content` allows.
    offset: geometry.Point = .{},
    /// Written by paint: the element's box less its border, which nothing
    /// inside draws outside of, in the view's coordinates.
    rect: geometry.Rect = .{},
    /// Written by paint: the size of a box at the corner of `rect` that
    /// holds the children unmoved and the padding after them. It is never
    /// smaller than `rect`, and the offset reaches at most the difference.
    content: geometry.Size = .{},
    /// The rows of the virtual list this clip belongs to, or null for any
    /// other clip.
    list: ?List = null,

    pub const none = std.math.maxInt(u32);

    comptime {
        // `is_round` took a byte of padding: every hit test inside a clip
        // walks it, and a larger clip costs a scroll of the table.
        std.lang.assert(@sizeOf(Clip) == 88);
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
        return !clip.is_round or isInPaddingCurveOf(tape, clip.node, point);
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

    /// The offset nearest to this clip's that shows `rect` whole, along
    /// the axes the clip scrolls, or its top and its left edge where it is
    /// larger than the clip. `rect` is in the coordinates of the clip's own
    /// `rect`, before the offset moves anything. The content may not reach
    /// that far, which `clamp` settles.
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

/// The rows of a virtual list: a scroll container whose children are rows
/// of one height, of which its body declares only a run. It is kept with
/// the container's clip.
///
/// The body declares the rows that show, one more on each side, which is
/// the row the keyboard's focus moves to next, and `overscan` more. A
/// scroll runs the body again only once the rows declared stop holding the
/// rows that show and the one on each side, so a scroll of up to `overscan`
/// rows either way runs no body.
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
/// The texts and the bytes of the render before this one. A body mostly
/// declares the texts it declared before. A text that stands at the same
/// place with the same bytes, font, size and line height takes over the
/// line and the size that were found for it then, so that a view which runs
/// again hashes and measures only the texts that changed.
last_texts: std.ArrayList(Text) = .empty,
last_bytes: std.ArrayList(u8) = .empty,
/// The elements that input can reach, in declaration order.
targets: std.ArrayList(Target) = .empty,
/// The elements that declare anything selectors read, in declaration order.
selectables: std.ArrayList(Selectable) = .empty,
/// The classes and the attributes of those elements, each element's in one
/// run, and the attributes' values end to end. The body may free or change
/// what it declared them from as soon as it returns. Only a record reaches
/// into them, and they empty at a render's first record, so a render that
/// declares none leaves those of an earlier one.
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
/// What layout keeps for the rare layouts and the grids, which a tape that
/// has either always has, or null for a tape that never had one. Few tapes
/// have any, and behind a pointer its 160 bytes cost every other tape 8. A
/// tape larger by as much changed the instructions of no frame of the
/// benchmark.
layout_scratch: ?*LayoutScratch = null,
/// The window's spacings, which the `spacing` of a text names, or null
/// while no text of the tape names one. The window keeps the table where
/// it is for as long as the tape lives.
spacings: ?*const style.text_spacing.Table = null,
/// The elements that paint a shadow, a gradient or an opacity, in
/// declaration order.
decors: std.ArrayList(Decor) = .empty,
/// The elements that declare a transform, a transform style or a
/// perspective, in declaration order, or null for a tape that never had
/// one. The list is behind a pointer because a tape 24 bytes larger made
/// the frame cost more where no element declares one: 12 instructions of
/// the 1,841 a scroll of the benchmark costs, measured with `zig build
/// bench-check`, where a pointer costs none.
transforms: ?*std.ArrayList(Transform) = null,
/// The paths the elements draw, in declaration order, or null for a tape
/// that never had one, behind a pointer as `transforms` is. `Ui.path`
/// empties it at a render's first path, since a line here cost the
/// benchmark's `table past` 0.11%.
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
/// The custom properties the elements declared with `Ui.setCustom`, or
/// null for a tape that never had one. A tape that has them has a list of
/// transforms too, empty or not, as `putCustom` says, so that
/// `clearRetainingCapacity` empties them behind the test it makes for the
/// transforms.
customs: ?*CustomValues = null,
/// The `::marker` texts of the tape that paint draws as shapes, which the
/// counters walk writes with their texts and keeps across runs of the body
/// that declare the same markers, or null for a tape that never had one.
/// It gives the tape a list of transforms too, empty or not, so that only
/// the walk of a tape that has one paints its bullets.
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

/// Empties the tape for the next run of its view's body to render, as
/// `clearRetainingCapacity` does, and keeps what it held for `eqlKept` and
/// `restore`: the texts, the bytes and the clips in its lists of the render
/// before, and every other list in `spare`, whose lists it takes, emptied,
/// to declare into, as `keepDrawn` in Window.zig swaps the records of a
/// segment with those it was drawn with. Returns false when the spare had
/// no room for what the elements declared of positioning, which
/// `reserveSpare` makes, and the render cannot be compared.
pub fn keepInto(tape: *Tape, spare: *Tape) bool {
    const is_whole = swapSpared(tape, spare);
    // Those records stayed, with no room in the spare for them, and go now.
    // The lengths go with the first rare layout record of the render.
    if (!is_whole) if (tape.positionScratch()) |positions| positions.records.clearRetainingCapacity();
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

/// Swaps `a` and `b` as wholes. `std.mem.swap` swaps them byte by byte,
/// which LLVM turns into moves where it inlines it, as
/// `clearRetainingCapacity` does. Calls of it here, on the same types, made
/// it outline the swap, and each render of the benchmark's table then
/// swapped its lists of the render before a byte at a time, which cost a
/// frame of table past 427 instructions.
inline fn swapValues(comptime T: type, a: *T, b: *T) void {
    const held = a.*;
    a.* = b.*;
    b.* = held;
}

/// Gives `spare` room for every list the tape holds that `keepInto` keeps
/// there, as `notePainted` in Window.zig gives the records a paint swaps in
/// the capacity this one needed, so that a render that declares into the
/// spare's lists allocates nothing when it declares no more than the tape
/// holds now.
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
    // What the rare layout records name of their lengths, and what the elements
    // declare of positioning, which live with what layout keeps, as
    // `swapSpared` says.
    if (tape.layout_scratch) |scratch| if (scratch.lengths.capacity != 0) {
        try spare.ensureLayoutScratch(gpa);
        try spare.layout_scratch.?.lengths.ensureTotalCapacityPrecise(gpa, scratch.lengths.capacity);
    };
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

/// Whether the tape declares what it declared before `keepInto` kept it in
/// `spare`: the same elements in the same order, with every field their
/// bodies declared, and the same records in every list beside them. What
/// layout and paint write into them, which `writtenBy` names, does not
/// count. The lengths come first, and then the colors and the text, which
/// a render that changes something changes most often.
pub fn eqlKept(tape: *const Tape, spare: *const Tape) bool {
    const info = @typeInfo(Tape).@"struct";
    if (tape.nodes.len != spare.nodes.len) return false;
    const nodes = tape.nodes.slice();
    const kept = spare.nodes.slice();
    if (!eqlItems(Paint, nodes.items(.paint), kept.items(.paint))) return false;
    if (!eqlItems(u8, tape.bytes.items, tape.last_bytes.items)) return false;
    if (!eqlItems(Text, tape.texts.items, tape.last_texts.items)) return false;
    if (!eqlItems(Clip, tape.clips.items, tape.last_clips.items)) return false;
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

/// Whether `layouts`, which a render declared, are `kept`, into which the
/// layout before wrote what the shares of padding of `records` added, as
/// `resolvePadding` of layout.zig adds them to what a body declared, so
/// that a tape with a share is kept as any other is. The records go in the
/// order of their elements.
fn eqlSharedLayouts(layouts: []const Layout, kept: []const Layout, records: []const RareLayout) bool {
    if (layouts.len != kept.len) return false;
    var next: usize = 0;
    for (layouts, kept, 0..) |layout, held, n| {
        var declared = layout;
        while (next < records.len and records[next].node < n) next += 1;
        if (next < records.len and records[next].node == n and records[next].has_padding_share) {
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
/// What the elements declare of positioning, and what the rare layout records
/// name of their lengths, live with what layout keeps, which stays with its
/// tape, so those swap on their own. Returns whether they did: false when
/// `a` holds some, and `b` has no room for them.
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
    }
    const a_positions = a.positionScratch() orelse return true;
    const b_positions = b.positionScratch() orelse return false;
    swapValues(std.ArrayList(Position), &a_positions.records, &b_positions.records);
    return true;
}

/// Whether `keepInto` keeps field `name` in the spare. The texts, the bytes
/// and the clips it keeps in the tape's own lists of the render before, as
/// every render does, and what layout and the cascade keep stays with the
/// tape, as does the window's table of spacings.
fn isSpared(comptime name: []const u8) bool {
    const stays = [_][]const u8{ "texts", "bytes", "clips", "last_texts", "last_bytes", "last_clips", "layout_scratch", "spacings", "text_shadows", "bullets" };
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
/// a render takes over from the render before for them, which no body
/// declares. A field a body declares and that is not here counts in
/// `eqlKept`, so a field added to a record counts until it is named here.
fn writtenBy(comptime T: type) []const []const u8 {
    return switch (T) {
        Element => &.{"rect"},
        Text => &.{ "has_content", "line", "used", "content", "first_record", "end_record", "bidi" },
        Icon => &.{"record"},
        Target => &.{ "record", "alpha" },
        Decor => &.{ "alpha", "parent" },
        Transform => &.{ "role", "outer", "plane" },
        Grid => &.{ "role", "layout", "first", "last" },
        RareLayout => &.{"padding_added"},
        Clip => &.{ "rect", "content", "is_round" },
        else => &.{},
    };
}

/// `Clip.isInCurve` for a clip whose element at `n` rounds its padding
/// edge. Out of line, as most clips have square corners.
noinline fn isInPaddingCurveOf(tape: *const Tape, n: u32, point: geometry.Point) bool {
    const nodes = tape.nodes.slice();
    const look = &nodes.items(.paint)[n];
    return @import("scene.zig").PaddingCurve.ofBox(nodes.items(.rect)[n], look.radius, look.border_widths).holds(point);
}

fn isWritten(comptime T: type, comptime name: []const u8) bool {
    for (writtenBy(T)) |written| {
        if (std.mem.eql(u8, written, name)) return true;
    }
    return false;
}

/// Whether `a` and `b` hold the same records, compared as `eqlBits` does
/// with the fields `writtenBy` names left out. Records whose bytes are
/// their value go through `std.mem.eql` on the bytes, as `std.mem.eql`
/// itself does for a type with a unique representation.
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
/// compares them (std/meta.zig), except that a float is compared by its
/// bits. A body that declares the same declares the same bits, and two
/// floats that compare equal, as 0 and -0 do, may still draw apart.
fn eqlBits(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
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

/// What layout keeps for the rare layouts and the grids of a tape.
///
/// Modelled on std/heap/arena_allocator.zig, which keeps the allocator it
/// grows with and frees with it in `deinit`.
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
    /// What the lengths of the rare layout records hold past their fields, as
    /// `style.Box.lengths` says, which a record names by its `lengths`, as
    /// a node of std/zig/Ast.zig names the rare data it has in
    /// `extra_data`. The first record of a render empties it, so a list
    /// whose tape holds no record holds what nothing names. Here, with what
    /// layout keeps, since a tape that lays out by flexbox has this scratch
    /// already, and a list on every tape made every tape larger.
    lengths: std.ArrayList(style.Lengths) = .empty,
    /// What layout keeps for each grid container, by the order the tape
    /// declares them in, across renders, so that a grid laid out again
    /// finds its placement and its lists as it left them. Never shorter
    /// than it was.
    grid_layouts: std.ArrayList(grid.Layout) = .empty,
    /// Scratch of layout: the items of every grid container, the elements
    /// they are, and the subgrids among them.
    grid_items: std.ArrayList(grid.Item) = .empty,
    grid_nodes: std.ArrayList(u32) = .empty,
    grid_subgrids: std.ArrayList(grid.Subgrid) = .empty,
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
    /// Written by layout: the largest main size of each flex item whose
    /// maximum along its container's direction is a size of content, which
    /// only a measure finds, so that the sharing of free space, which
    /// measures nothing, can read it. A container takes away what its
    /// items noted once it has shared out its lines, as a stack.
    content_maxima: std.ArrayList(ContentMaximum) = .empty,
    /// Written by layout: whether an element measured in this layout has a
    /// limit that is a size of content, so that a flex container looks
    /// for maxima to note only on a tape that has one.
    has_content_limit: bool = false,
    /// Written by layout: whether an element measured in this layout
    /// takes a size from its aspect ratio, so that a flex container looks
    /// for the sizes a ratio gives its items only on a tape that has one.
    has_ratio: bool = false,
    /// Written by layout: whether `parents` holds the parents of the tape
    /// being laid out, which it does once the tape has a block container.
    has_parents: bool = false,
    /// Written by layout: each element's parent, where `has_parents` says
    /// so, through which layout finds the row that an item with an aspect
    /// ratio stretches in. Past the layout that wrote it, it names memory
    /// the tape may have moved.
    parents: []const u32 = &.{},
    /// Written by the positioned layout: the width a share of the root's
    /// padding is of while it lays out an element out of flow, which lays
    /// out in the room its insets leave though its padding is of its
    /// containing block (CSS 2.2 §8.4), or null where it is the space's
    /// width. Kept here rather than in `layout.Space`, whose field every
    /// view's layout paid to fill.
    padding_basis: ?f32 = null,
    /// Written by layout: whether a flex or a grid container of the last
    /// layout has items that their `order` moves, which paint follows too.
    is_ordered: bool = false,
    /// Written by paint: whether a clip of the tape rounded its padding
    /// edge in a paint, which from then on takes every paint of the tape
    /// and its hit test in the order of its stacking contexts, as
    /// `markRoundClip` says.
    has_round_clip: bool = false,
    /// Written by layout: whether an element of the tape it laid out last
    /// has a share of its containing block's width in its padding, which a
    /// copy of a tape then hands back with its rectangles.
    has_padding_share: bool = false,
    /// Written by layout: how far the corner of each leaf stood from the
    /// device pixel its `rect` went on, by the leaf's node, of which paint
    /// reads a text's and places its rows from it. A
    /// paragraph's anchor holds the paragraph's. It is not a column of
    /// `nodes`, so that an element of a tape with no text stores nothing
    /// for it, as `flexbox_index` is none. Empty for a tape that has not
    /// been laid out with a text.
    corners: std.ArrayList(text.LineCache.Corner) = .empty,

    /// A flex item and its largest main size.
    pub const ContentMaximum = struct { node: u32, size: f32 };

    pub fn deinit(scratch: *LayoutScratch) void {
        const gpa = scratch.gpa;
        scratch.content_maxima.deinit(gpa);
        scratch.corners.deinit(gpa);
        scratch.flexbox_index.deinit(gpa);
        scratch.grid_index.deinit(gpa);
        scratch.lengths.deinit(gpa);
        for (scratch.grid_layouts.items) |*layout| layout.deinit(gpa);
        scratch.grid_layouts.deinit(gpa);
        scratch.grid_items.deinit(gpa);
        scratch.grid_nodes.deinit(gpa);
        scratch.grid_subgrids.deinit(gpa);
        scratch.block.deinit(gpa);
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
        scratch.* = undefined;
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

/// Makes the tape's `layout_scratch` with `gpa` when it has none.
fn ensureLayoutScratch(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    if (tape.layout_scratch != null) return;
    const scratch = try gpa.create(LayoutScratch);
    scratch.* = .{ .gpa = gpa };
    tape.layout_scratch = scratch;
}

/// Gives the tape a corner for each of its nodes, as
/// `LayoutScratch.corners` keeps them, before a layout that writes them,
/// and makes its `layout_scratch` with `gpa` when it has none. A node the
/// tape did not have starts with none.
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

/// Keeps an element's rare layout record, with what its lengths hold
/// past their fields, or null for none, and the allocator that layout grows
/// its scratch with. The first record of a render empties the lengths that
/// the records of the render before named.
pub fn appendRareLayout(tape: *Tape, gpa: Allocator, flexbox: RareLayout, lengths: ?*const style.Lengths) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    if (flexbox.display.isTable()) try tape.markTable(gpa);
    const scratch = tape.layout_scratch.?;
    if (tape.rare_layouts.items.len == 0) scratch.lengths.clearRetainingCapacity();
    // Room first, so that the record is written once, into the list, as
    // `append` of std/array_list.zig writes its item.
    try tape.rare_layouts.ensureUnusedCapacity(gpa, 1);
    var index: u32 = RareLayout.none;
    if (lengths) |found| {
        // A copy, since `found` may point into the list that the append
        // moves.
        const value = found.*;
        index = @intCast(scratch.lengths.items.len);
        try scratch.lengths.append(gpa, value);
    }
    const record = tape.rare_layouts.addOneAssumeCapacity();
    record.* = flexbox;
    record.lengths = index;
}

/// Writes `lengths` as what rare layout record `i` holds past its fields:
/// over what it held, or as new. No lengths over some write an empty one,
/// which lays out as none, so that a record keeps what it names and putting
/// the records a body declared back allocates nothing.
pub fn putLengths(tape: *Tape, gpa: Allocator, i: usize, lengths: ?*const style.Lengths) Allocator.Error!void {
    const record = &tape.rare_layouts.items[i];
    const list = &tape.layout_scratch.?.lengths;
    if (record.lengths != RareLayout.none) {
        list.items[record.lengths] = if (lengths) |found| found.* else .{};
    } else if (lengths) |found| {
        const value = found.*;
        record.lengths = @intCast(list.items.len);
        try list.append(gpa, value);
    }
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

/// Gives a tape that declares a table a list of transforms, empty or not,
/// as `appendPosition` gives it one, so that paint takes the tape out of
/// the walk that every other tape takes, where the cells of a collapsing
/// table paint their collapsed borders, at no cost to the others.
pub fn markTable(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    if (tape.transforms != null) return;
    const made = try gpa.create(std.ArrayList(Transform));
    made.* = .empty;
    tape.transforms = made;
}

/// Gives a tape one of whose clips rounds its padding edge a list of
/// transforms, empty or not, as `markTable` gives a table's tape one, and
/// sets `LayoutScratch.has_round_clip`, so that this paint and every one
/// after it follows the tape's stacking contexts and cuts by the curve, and
/// the hit test takes the tape out of the walk that every other tape
/// takes, where a clip is its rectangle alone, at no cost to the others.
/// Out of line, as it runs once for a tape, so that the search for a clip
/// that curves saves no register for it.
pub noinline fn markRoundClip(tape: *Tape, gpa: Allocator) Allocator.Error!void {
    try tape.ensureLayoutScratch(gpa);
    try tape.markTable(gpa);
    tape.layout_scratch.?.has_round_clip = true;
}

/// Whether a clip of `tape` rounded its padding edge in a paint, as
/// `markRoundClip` says.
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
/// tape's `layout_scratch`. The tape gets a list of transforms too, empty or
/// not, so that the tests on the path of every frame that pass over a tape
/// with no transform, in `clearRetainingCapacity` and in a hit test, pass
/// over a tape with no positioned element as well. A field of its own made
/// every tape 8 bytes larger, which cost a frame of the benchmark's text
/// scene 2,014 instructions, as `zig build bench-check` counted them.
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

/// Keeps what a paragraph declared, in the tape's `layout_scratch`. The tape
/// gets a list of transforms too, empty or not, as `appendPosition` gives
/// it one, so that paint takes a tape with a paragraph out of the walk that
/// every other tape takes, at no cost to them.
pub fn appendParagraph(tape: *Tape, gpa: Allocator, record: Paragraph) Allocator.Error!void {
    const paragraphs = try tape.ensureParagraphScratch(gpa);
    try paragraphs.declared.append(gpa, record);
    // What layout keeps for a paragraph outlives the render, and a render
    // that declares more paragraphs than any before makes room once.
    if (paragraphs.kept.items.len < paragraphs.declared.items.len) try paragraphs.kept.append(gpa, .{});
}

/// Keeps the vertical alignment an element inside a paragraph declared.
pub fn appendInlineAlign(tape: *Tape, gpa: Allocator, record: InlineAlign) Allocator.Error!void {
    const paragraphs = try tape.ensureParagraphScratch(gpa);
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

/// Writes `bytes` over the bytes of text `index` and drops its shaped line,
/// with no body run, and returns whether it did: a text of another length
/// is left as it is, since the texts after it name their bytes by where
/// they start. The caller marks the view to lay out again. A paragraph
/// builds its content again, as `forgetLines` has it do. Follows
/// `replaceRangeAssumeCapacity` of std/array_list.zig, for a range that
/// keeps its length.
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

/// Whether an element of the tape draws a picture or a path, whose texels
/// are in the atlas.
pub fn hasImages(tape: *const Tape) bool {
    for (tape.decors.items) |decor| {
        if (decor.image != null or decor.path != Decor.none) return true;
    }
    return false;
}

/// Whether an element of the tape declares a `lang` attribute, which gives
/// the texts inside it their language. The attributes are those of this
/// render only while it declared a selectable, as `appendSelectable` empties
/// them at the first. Out of line, as most tapes hold no attributes and its
/// caller tests that first: inlined into `Styles.restyleView`, the loop
/// changed the code the restyle gives each element, and cost a sheet that
/// no `lang` touches about 0.04% of a frame.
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
/// appended, as an element that learns them only once it is open declares
/// them. An element that declared nothing else for selectors gets a record
/// of its own, with no classes and no attributes. It appends that record
/// itself and leaves `appendSelectable` one caller, which inlines it into
/// `Ui.appendSelectable`, where every element that declares a class goes.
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
/// window. A second description of the same element replaces the first.
/// The name goes into `bytes`, so the caller's bytes need not outlive the
/// call.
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
/// over the value it gave it before in this render. The tape gets a list of
/// transforms too, empty or not, as `appendPosition` gives it one, so that
/// `clearRetainingCapacity` empties the custom properties behind the test
/// it makes for the transforms, at no cost to a tape with neither.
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

/// Keeps `declared` as what the element at `node` hands down to its
/// descendants, in place of what it declared before in this render.
/// Keeps the direction element `node` declared with `Ui.styleDirection`,
/// in its record of what it hands down. A second declaration for the same
/// element goes over the first.
pub fn declareDirection(tape: *Tape, gpa: Allocator, node: u32, direction: text.bidi.Direction) Allocator.Error!void {
    const record = try tape.inheritedRecord(gpa, node);
    record.direction = direction;
}

/// Keeps the visibility element `node` declared, in its record of what it
/// hands down, as `declareDirection` keeps a direction. A tape that declares
/// one has a list of transforms, as one with custom properties has, so that
/// what tests for a hidden element tests behind the test for transforms.
pub fn declareVisibility(tape: *Tape, gpa: Allocator, node: u32, visibility: ?style.Visibility) Allocator.Error!void {
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    const record = try tape.inheritedRecord(gpa, node);
    record.visibility = visibility;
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
    return tape.inherited.items[index].direction;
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

    // What layout and paint write does not count.
    for (tape.nodes.items(.rect)) |*rect| rect.* = .{ .w = 5 };
    tape.texts.items[0].first_record = 3;
    tape.texts.items[0].has_content = true;
    tape.targets.items[0].record = 4;
    try std.testing.expect(tape.eqlKept(&kept.spare));

    // Each kind of field a body declares does: layout, paint, text and a
    // look, and a float by its bits, so that -0 is not 0.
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
    try tape.decors.append(gpa, .init(0, .{ .opacity = 0.5 }));
    try std.testing.expect(!tape.eqlKept(&kept.spare));
}

test restore {
    const gpa = std.testing.allocator;
    var kept: Kept = undefined;
    try kept.init(gpa);
    defer kept.deinit(gpa);
    // The tape takes back what was laid out, with its rectangles, and the
    // next render carries the texts over from it.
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
    // With no room in the spare, the positions cannot be kept.
    try std.testing.expect(!tape.keepInto(&spare));
    try std.testing.expectEqual(0, tape.declaredPositions().len);

    try declareSample(&tape, gpa);
    try tape.appendPosition(gpa, .{ .node = 0, .position = .relative, .inset = .{ .top = .{ .fixed = 10 } }, .z_index = 1 });
    try tape.reserveSpare(&spare, gpa);
    try std.testing.expect(tape.keepInto(&spare));
    try std.testing.expectEqual(0, tape.declaredPositions().len);

    // The render moves the element down by one more pixel and declares
    // nothing else that differs.
    try declareSample(&tape, gpa);
    try tape.appendPosition(gpa, .{ .node = 0, .position = .relative, .inset = .{ .top = .{ .fixed = 11 } }, .z_index = 1 });
    try std.testing.expect(!tape.eqlKept(&spare));
    tape.positionScratch().?.records.items[0].inset.top = .{ .fixed = 10 };
    try std.testing.expect(tape.eqlKept(&spare));

    // Taken back, the tape has the declaration it was laid out with.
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
    // A named element keeps its key wherever it stands among its siblings.
    try std.testing.expectEqual(hashKey(root, .named("save"), 0), hashKey(root, .named("save"), 7));
    try std.testing.expectEqual(hashKey(root, .index(3), 0), hashKey(root, .index(3), 1));
}

test "a clip reveals a rectangle by the least scroll, and shows the top of one taller than itself" {
    const clip: Clip = .{ .node = 0, .key = @fromBackingInt(1), .parent = Clip.none, .scroll = .vertical, .offset = .{ .y = 50 }, .rect = .{ .x = 0, .y = 10, .w = 100, .h = 100 } };
    // From 60 to 160 shows already.
    try std.testing.expectEqual(geometry.Point{ .y = 50 }, clip.reveal(.{ .y = 70, .w = 10, .h = 20 }));
    try std.testing.expectEqual(geometry.Point{ .y = 30 }, clip.reveal(.{ .y = 40, .w = 10, .h = 20 }));
    try std.testing.expectEqual(geometry.Point{ .y = 90 }, clip.reveal(.{ .y = 180, .w = 10, .h = 20 }));
    try std.testing.expectEqual(geometry.Point{ .y = 190 }, clip.reveal(.{ .y = 200, .w = 10, .h = 300 }));
    // It moves nothing to the side, which this clip does not scroll.
    try std.testing.expectEqual(geometry.Point{ .y = 50 }, clip.reveal(.{ .x = 500, .y = 70, .w = 10, .h = 20 }));
}

test List {
    // Rows 20 high from 4 below the top of a clip 100 high.
    var list: List = .{ .count = 1000, .row_height = 20, .overscan = 2, .lead = 4 };
    try std.testing.expectEqual(List.Rows{ .first = 0, .end = 5 }, list.shown(0, 100));
    try std.testing.expectEqual(List.Rows{ .first = 0, .end = 8 }, list.window(0, 100));
    // Scrolled by 30, the clip shows from 26 into the second row to 6 into
    // the seventh.
    try std.testing.expectEqual(List.Rows{ .first = 1, .end = 7 }, list.shown(30, 100));
    try std.testing.expectEqual(List.Rows{ .first = 0, .end = 10 }, list.window(30, 100));
    try std.testing.expectEqual(List.Rows{ .first = 995, .end = 1000 }, list.shown(1e6, 100));
    try std.testing.expectEqual(List.Rows{ .first = 992, .end = 1000 }, list.window(1e6, 100));

    list.rows = list.window(0, 100);
    try std.testing.expect(list.covers(0, 100));
    // Scrolled by 44, the seventh row ends at the clip's bottom, and the
    // eighth, the last declared, is the one past the edge.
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
    // A name read at run time reaches the atom its literal has.
    var name: [4]u8 = "card".*;
    _ = &name;
    try std.testing.expectEqual(Class.named("card"), Class.fromName(&name));
    try std.testing.expect(Class.named("card") != Class.named("cards"));
    try std.testing.expect(Class.fromName("") != .none);
    // One name is a different atom for each kind of name, and no id.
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
/// type as `std.meta.eql` does in std/meta.zig.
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
// predicate says so, and each predicate is a list of fields kept by hand
// beside the record's `init`. A field that `init` reads and the predicate
// leaves out is dropped: on 2026-12-02 a cell whose display a sheet set
// lost the spans its body declared, since its predicate, then named
// `isFlexbox`, named no span. Each field of `Box` here is changed from its
// default alone, and a record that comes out different must be one its
// predicate keeps.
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

test "a wrapping goes over what a text declared and comes off again" {
    var run: Text = .{ .start = 0, .len = 0, .font = .{}, .size = 16, .line_height = 0, .color = .rgb(0), .wrap = .auto, .overflow = .visible };
    run.wrapAs(.{ .mode = .wrap, .clamp = .of(3, true) });
    try std.testing.expectEqual(style.Wrap.words, run.wrap);
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    try std.testing.expectEqual(3, run.max_lines);
    // Another wrapping starts from what the text declared.
    run.wrapAs(.{ .mode = .nowrap });
    try std.testing.expectEqual(style.Wrap.none, run.wrap);
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    try std.testing.expectEqual(null, run.max_lines);
    run.unwrap();
    try std.testing.expectEqual(Text.DeclaredCut{}, run.declared);
    // A number of rows the text declared ranks over a clamp.
    run.max_lines = 2;
    run.wrap = .words;
    run.wrapAs(.{ .overflow = .ellipsis, .clamp = .of(5, false) });
    try std.testing.expectEqual(2, run.max_lines);
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    run.unwrap();
    try std.testing.expectEqual(style.Wrap.words, run.wrap);
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    try std.testing.expectEqual(2, run.max_lines);
    // A wrap the text set itself ranks over a normal mode, and under an
    // important one of the element that holds it.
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
    // `clip ellipsis` ends a line that reads left to right in one, and
    // `ellipsis clip` one that reads right to left.
    run.wrapAs(.{ .overflow = .ellipsis_right });
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    run.wrapAs(.{ .overflow = .ellipsis_left });
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    run.bidi.direction = .right_to_left;
    run.wrapAs(.{ .overflow = .ellipsis_left });
    try std.testing.expectEqual(style.Text.Overflow.ellipsis, run.overflow);
    run.wrapAs(.{ .overflow = .ellipsis_right });
    try std.testing.expectEqual(style.Text.Overflow.visible, run.overflow);
    // An ellipsis of a sheet keeps the side the text declared, a clamp's
    // too, and `clip` puts it away.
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
