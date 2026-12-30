//! The cascade of `::first-line` and `::first-letter` (css-pseudo-4 §2),
//! which are no elements of the tape: the rules that match a paragraph or
//! block container are cascaded into a `Style` of their own, the first line's
//! inheriting from its block and the first letter's from the first line, and
//! go into the paragraph's `layout.inline.Firsts`. A paragraph that `text-fit`
//! scales has one too, since its lines show its runs in other sizes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Input = @import("../match/Input.zig");
const Typographic = @import("../match/Typographic.zig");
const tree = @import("../tree.zig");
const Customs = @import("Customs.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const geometry = @import("../../geometry.zig");
const inherit = @import("../../inherit.zig");
const inline_layout = @import("../../layout/inline.zig");
const layers = @import("../../scene/layers.zig");
const text_decoration = @import("../../scene/text_decoration.zig");
const ruby = @import("../../layout/ruby.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const text = @import("../../text.zig");
const Core = @import("../../Window.zig");

/// What restyling keeps between the elements of a view: the blocks whose
/// first line or first letter may reach a paragraph inside them, and room
/// for the entries of one pseudo-element.
pub const Scratch = struct {
    /// The blocks restyled so far that style their first line or first
    /// letter, innermost last, while the walk is inside them.
    open: std.ArrayList(Block) = .empty,
    entries: std.ArrayList(u32) = .empty,
    /// What the paragraphs of the view held before the restyle, which tells
    /// what changed.
    last: std.ArrayList(inline_layout.Firsts) = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.open.deinit(gpa);
        scratch.entries.deinit(gpa);
        scratch.last.deinit(gpa);
        scratch.* = undefined;
    }
};

/// A block that styles its first line or its first letter, which reaches
/// the first paragraph inside it.
const Block = struct {
    node: u32,
    /// One past its last element.
    end: u32,
    styled: Styled,
};

/// What the sheet gives the first line and the first letter of one block.
pub const Styled = struct {
    line: ?inline_layout.FirstLine = null,
    letter: ?inline_layout.FirstLetter = null,
    /// The user action states the rules of either read of the block, which
    /// the block follows.
    follows: Input.States = .empty,

    fn isEmpty(styled: Styled) bool {
        return styled.line == null and styled.letter == null;
    }
};

/// Whether the sheet styles a first line or a first letter, or scales lines.
pub fn isStyling(styles: *const Styles) bool {
    return styles.rules.features.intersectWith(comptime .initMany(&.{ .firsts, .text_fit })).count() != 0;
}

/// Starts the restyle of view `tape`: keeps what its paragraphs held, and
/// empties their list for the restyle to fill.
pub fn begin(styles: *Styles, gpa: Allocator, tape: *Tape) Allocator.Error!void {
    const scratch = &styles.firsts;
    scratch.open.clearRetainingCapacity();
    scratch.last.clearRetainingCapacity();
    const paragraphs = tape.paragraphScratch() orelse return;
    try scratch.last.appendSlice(gpa, paragraphs.firsts.items);
    paragraphs.firsts.clearRetainingCapacity();
}

/// Ends the restyle of view `tape`, and returns what it must do again:
/// lay out when a first line or a first letter changed a size, and paint
/// when it changed a color.
pub fn finish(styles: *Styles, tape: *const Tape) inherit.Change {
    const last = styles.firsts.last.items;
    const now: []const inline_layout.Firsts = if (tape.paragraphScratch()) |paragraphs| paragraphs.firsts.items else &.{};
    if (last.len != now.len) return .layout;
    var change: inherit.Change = .none;
    for (last, now) |a, b| change = change.max(changeOf(a, b));
    return change;
}

/// What a change from `a` to `b` asks of the view.
fn changeOf(a: inline_layout.Firsts, b: inline_layout.Firsts) inherit.Change {
    if (std.meta.eql(a, b)) return .none;
    if (a.node != b.node or (a.letter == null) != (b.letter == null)) return .layout;
    const a_line: inline_layout.FirstLine = a.line orelse .{};
    var b_look = (b.line orelse inline_layout.FirstLine{}).look;
    b_look.color = a_line.look.color;
    if (!std.meta.eql(a_line.look, b_look)) return .layout;
    if (a.letter) |letter| {
        var other = b.letter.?;
        // The layout keeps a rectangle for a box alone.
        if (letter.hasBox() != other.hasBox()) return .layout;
        other.look.color = letter.look.color;
        other.background = letter.background;
        other.backgrounds = letter.backgrounds;
        other.decoration = letter.decoration;
        other.border_color = letter.border_color;
        other.opacity = letter.opacity;
        if (!std.meta.eql(letter, other)) return .layout;
    }
    return .paint;
}

/// Styles the first line and the first letter of `element`, a paragraph or
/// a block container that view `tape` restyles, once the element has its
/// own style: `groups[node]` is the group it hands down and `customs` its
/// custom properties. Writes what a paragraph's first line and first
/// letter take into the tape's list, also where they take nothing and
/// `text-fit` scales its lines, and notes a block's for the paragraphs inside
/// it. Returns the user action states its rules read, which the element
/// follows.
pub fn styleElement(
    styles: *Styles,
    core: *const Core,
    tape: *Tape,
    element: tree.Element,
    groups: []const inherit.Group,
    customs: Customs.Map,
) Allocator.Error!Input.States {
    const node = element.node;
    const scratch = &styles.firsts;
    const ends = tape.nodes.items(.end);
    while (scratch.open.items.len != 0 and scratch.open.items[scratch.open.items.len - 1].end <= node) scratch.open.items.len -= 1;
    const paragraphs = tape.paragraphScratch();
    const is_paragraph = if (paragraphs) |found| found.paragraphOfNode(node) != null else false;
    // An annotation is no block container, and has neither.
    if (if (is_paragraph) ruby.isAnnotation(tape, node) else !isBlockContainer(tape, node)) return .empty;
    const around = core.groups.get(groups[node]);
    const own = try styleOf(styles, core, element, around, customs);
    if (!is_paragraph) {
        if (!own.isEmpty()) try scratch.open.append(core.gpa, .{ .node = node, .end = ends[node], .styled = own });
        return own.follows;
    }
    var line: ?inline_layout.FirstLine = null;
    var letter: ?inline_layout.FirstLetter = null;
    // The blocks around, outermost first, whose first line is the
    // paragraph's.
    for (scratch.open.items) |block| {
        if (!reachesFirst(tape, block.node, node)) continue;
        if (block.styled.line) |handed| line = over(line, handed);
        if (block.styled.letter) |handed| letter = handed;
    }
    if (own.line) |mine| line = over(line, mine);
    if (own.letter) |mine| {
        // The paragraph's own is inside those of the blocks around
        // (css-pseudo-4 §2.2.3).
        const outer = if (letter) |handed| handed.look else inline_layout.FirstLook{};
        letter = mine;
        letter.?.look = outer.with(mine.look);
    }
    const is_plain = line == null and letter == null;
    if (is_plain and core.groups.spacingOf(around.spacing).fit.kind == .none) return own.follows;
    const list = &paragraphs.?.firsts;
    try list.append(paragraphs.?.gpa, .{ .node = node, .line = line, .letter = letter });
    if (!is_plain) paragraphs.?.paints_anchors = true;
    if (list.items[list.items.len - 1].isAligning()) paragraphs.?.has_baselines = true;
    return own.follows;
}

/// Whether `element` of `tape`, a paragraph or a block, may have a first
/// line or a first letter the sheet styles, which a restyle of it alone
/// cannot reach, since the blocks around it hand theirs down.
pub fn isReached(styles: *Styles, core: *const Core, tape: *const Tape, element: tree.Element) Allocator.Error!bool {
    if (tape.paragraphScratch()) |paragraphs| {
        if (paragraphs.firstsOf(element.node) != null) return true;
    }
    const scratch = &styles.firsts;
    const index = &styles.rules.index;
    for ([_]Typographic.Which{ .first_line, .first_letter }) |which| {
        scratch.entries.clearRetainingCapacity();
        try styles.matched.matchPseudo(core.gpa, core, index, element, which, &scratch.entries);
        if (scratch.entries.items.len != 0) return true;
    }
    return false;
}

/// Leaves in `styles.firsts.entries` the entries that style the first line
/// and the first letter of `element` and whose gates are open, which hold
/// until the next cascade of either. Returns whether a gate around one
/// asked for a query container.
pub noinline fn openFirsts(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!bool {
    const scratch = &styles.firsts;
    scratch.entries.clearRetainingCapacity();
    for ([_]Typographic.Which{ .first_line, .first_letter }) |which| {
        try styles.matched.matchPseudo(core.gpa, core, &styles.rules.index, element, which, &scratch.entries);
    }
    return styles.keepOpen(core, element, &scratch.entries);
}

/// `inner` over `outer`: the font and color it sets, and its background
/// where it paints one.
fn over(outer: ?inline_layout.FirstLine, inner: inline_layout.FirstLine) inline_layout.FirstLine {
    const base = outer orelse return inner;
    return .{
        .look = base.look.with(inner.look),
        .background = if (inner.hasBackground()) inner.background else base.background,
        .backgrounds = if (inner.hasBackground()) inner.backgrounds else base.backgrounds,
        .decoration = inner.decoration orelse base.decoration,
    };
}

/// Whether the first formatted line of block `block` of `tape` is that of
/// paragraph `paragraph` inside it: each element from the block down to
/// the paragraph is the first child in the flow of the one around it, and
/// each between them is a block container in its flow (css-pseudo-4 §2.1.1).
/// A block that a line holds is one of its own, and stands in a paragraph.
fn reachesFirst(tape: *const Tape, block: u32, paragraph: u32) bool {
    const parents = tape.nodes.items(.parent);
    var at = paragraph;
    while (at != block) {
        const parent = parents[at];
        if (parent == at or !isFirstInFlow(tape, parent, at)) return false;
        if (parent != block and !isBlockContainer(tape, parent)) return false;
        at = parent;
    }
    return true;
}

/// Whether `child` is in the flow of `parent`, and every child before it
/// makes no box, is out of the flow or is the marker.
fn isFirstInFlow(tape: *const Tape, parent: u32, child: u32) bool {
    if (isPassed(tape, child)) return false;
    const nodes = tape.nodes.slice();
    var at = parent + 1;
    while (at < child) : (at = nodes.items(.end)[at]) {
        if (!isPassed(tape, at) and Tape.generatedOf(nodes, at) != .marker) return false;
    }
    return true;
}

/// Whether element `n` of `tape` makes no box or is out of the flow of its
/// parent.
fn isPassed(tape: *const Tape, n: u32) bool {
    if (inline_layout.isOutOfFlow(tape, n)) return true;
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return false;
    return tape.rare_layouts.items[found].display == .none or tape.rare_layouts.items[found].float != .none;
}

/// Whether element `n` of `tape` lays its children out as blocks.
fn isBlockContainer(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.kind)[n] != .box) return false;
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return false;
    return tape.rare_layouts.items[found].display.isBlockContainer();
}

fn orderRareLayout(n: u32, flexbox: Tape.RareLayout) std.math.Order {
    return std.math.order(n, flexbox.node);
}

/// What the sheet gives the first line and the first letter of `element`,
/// which hands down `around`.
fn styleOf(styles: *Styles, core: *const Core, element: tree.Element, around: style.Inherited.Resolved, customs: Customs.Map) Allocator.Error!Styled {
    var styled: Styled = .{};
    const scratch = &styles.firsts;
    const index = &styles.rules.index;
    scratch.entries.clearRetainingCapacity();
    try styles.matched.matchPseudo(core.gpa, core, index, element, .first_line, &scratch.entries);
    _ = styles.keepOpen(core, element, &scratch.entries);
    var line_around = around;
    var variant = core.groups.spacingOf(around.spacing).variant;
    if (scratch.entries.items.len != 0) {
        const computed = try cascadeOf(styles, core, element, around, customs, &styled.follows);
        const line: inline_layout.FirstLine = .{
            .look = lookOf(core, element, &computed, variant, around),
            .background = computed.background,
            .backgrounds = try layersOf(styles, core, &computed),
            .decoration = computed.rare(.layers).decoration(),
        };
        styled.line = line;
        line_around = withLook(around, line.look);
        variant = line.look.variant orelse variant;
    }
    scratch.entries.clearRetainingCapacity();
    try styles.matched.matchPseudo(core.gpa, core, index, element, .first_letter, &scratch.entries);
    _ = styles.keepOpen(core, element, &scratch.entries);
    if (scratch.entries.items.len != 0) {
        const computed = try cascadeOf(styles, core, element, line_around, customs, &styled.follows);
        styled.letter = .{
            .look = lookOf(core, element, &computed, variant, line_around),
            .background = computed.background,
            .backgrounds = try layersOf(styles, core, &computed),
            .decoration = computed.rare(.layers).decoration(),
            .border_color = computed.border_color,
            .border_widths = computed.border_widths,
            .radius = computed.radius,
            .padding = computed.padding,
            .margin = .{
                .top = fixedOf(computed.margin_top),
                .right = fixedOf(computed.margin_right),
                .bottom = fixedOf(computed.margin_bottom),
                .left = fixedOf(computed.margin_left),
            },
            .float = computed.float,
            .vertical_align = computed.vertical_align,
            .opacity = computed.opacity,
            .has_digraph = Style.Spacing.languageOf(core, element) == .dutch,
        };
    }
    return styled;
}

/// The pictures and gradients behind the pseudo-element `computed`, which the
/// sheet keeps, as it does those of an element.
fn layersOf(styles: *Styles, core: *const Core, computed: *const Style) Allocator.Error![]const style.Background {
    var made: [16]style.Background = undefined;
    var placed: [made.len]style.paint.ComposedImage = undefined;
    const rules = &styles.rules;
    return rules.moving.intern(core.gpa, rules, &.{}, Style.backgroundLayers(computed, &made, &placed));
}

/// Readies view `row` to paint what the first line and the first letter of
/// paragraph `node` have: it paints again when a picture that one names arrives,
/// and looks for lines that one draws.
pub noinline fn readyPaint(core: *Core, row: u32, node: u32) Allocator.Error!void {
    const tape = &core.views.items(.tape)[row];
    const paragraphs = tape.paragraphScratch() orelse return;
    const firsts = paragraphs.firstsOf(node) orelse return;
    const line: inline_layout.FirstLine = firsts.line orelse .{};
    const letter: inline_layout.FirstLetter = firsts.letter orelse .{};
    for ([_][]const style.Background{ line.backgrounds, letter.backgrounds }) |list| {
        if (list.len == 0) continue;
        try layers.waitForPictures(&core.scene, core.gpa, core.io, core.wake, tape, .{ .backgrounds = list }, core.views.items(.key)[row]);
    }
    if (line.decoration == null and letter.decoration == null) return;
    _ = try text_decoration.Declared.of(core.gpa, &tape.decorations);
    try core.groups.noteLinedText(core.gpa);
    tape.spacings = core.groups.spacings;
}

/// The cascade of the entries in `styles.firsts.entries`, which style
/// a pseudo-element of `element`, over nothing it declared, inheriting
/// `around`. The states the entries read go into `follows`, and of the
/// entries those stay whose states hold on `element` now.
fn cascadeOf(
    styles: *Styles,
    core: *const Core,
    element: tree.Element,
    around: style.Inherited.Resolved,
    customs: Customs.Map,
    follows: *Input.States,
) Allocator.Error!Style {
    const index = &styles.rules.index;
    const entries = styles.firsts.entries.items;
    var conditional: Input.States = .empty;
    for (entries) |entry| conditional = conditional.unionWith(index.entries[entry].requires);
    follows.* = follows.unionWith(conditional);
    const now: Input.States = if (conditional.count() == 0) .empty else styles.matched.input.of(element);
    var applicable: usize = 0;
    for (entries) |entry| {
        if (!index.entries[entry].requires.subsetOf(now)) continue;
        entries[applicable] = entry;
        applicable += 1;
    }
    styles.firsts.entries.shrinkRetainingCapacity(applicable);
    const declared: Style = .{};
    var up: Styles.Parent = .init(styles, core, element, around, customs);
    // `inherit` takes what the element computed, as it is the parent of its
    // pseudo-elements.
    up.style = try .declared(up.arena, &core.views.items(.tape)[element.view], element.node);
    var computed: Style = undefined;
    try Styles.cascade(&styles.rules, entries[0..applicable], &declared, &up, &computed);
    if (up.failure) |err| return err;
    return computed;
}

/// The font, the color, and the spacing and the case of text that
/// `computed`, a pseudo-element of `element`, sets where it inherits `around`
/// with the font variant `variant`. A transform follows the case rules of the
/// element's language.
fn lookOf(core: *const Core, element: tree.Element, computed: *const Style, variant: text.Variant, around: style.Inherited.Resolved) inline_layout.FirstLook {
    const text_group = computed.rare(.text_spacing);
    var transform = text_group.text_transform;
    if (transform) |*found| {
        if (found.case != .none) found.language = Style.Spacing.languageOf(core, element);
    }
    const own_variant = text_group.variantOver(variant);
    return .{
        .size = computed.font_size,
        .weight = computed.font_weight,
        .line_height = computed.line_height,
        .color = colorOf(core, computed, around),
        .family = text_group.font_family,
        .italic = if (text_group.font_style) |slant| slant.italic else null,
        .variant = if (std.meta.eql(own_variant, variant)) null else own_variant,
        .letter_spacing = text_group.letter_spacing,
        .word_spacing = text_group.word_spacing,
        .text_transform = transform,
        .ruby_position = text_group.ruby_position,
        .dominant_baseline = text_group.dominant_baseline,
    };
}

/// The color of the text of the pseudo-element `computed`, which inherits
/// `around`, or null for the one its text has: that of
/// `-webkit-text-fill-color` ranks over that of `color`.
fn colorOf(core: *const Core, computed: *const Style, around: style.Inherited.Resolved) ?geometry.Color {
    const color = computed.color;
    if (computed.rare(.emphasis).text_fill_color) |tint| return tint.color orelse color orelse around.color;
    const inherited = core.groups.spacingOf(around.spacing).emphasis orelse return color;
    return if (inherited.fill == null) color else null;
}

/// What `around` hands down with the font and the color of `look` put over
/// it. The first letter takes the first line's spacing over its own at
/// layout, so the spacing stays.
fn withLook(around: style.Inherited.Resolved, look: inline_layout.FirstLook) style.Inherited.Resolved {
    var font = around.font;
    if (look.family) |family| font.family = family;
    if (look.italic) |italic| font.italic = italic;
    return around.with(.{ .font = font, .size = look.size, .weight = look.weight, .line_height = look.line_height, .color = look.color });
}

fn fixedOf(length: style.Length) f32 {
    return switch (length) {
        .fixed => |value| value,
        else => 0,
    };
}

/// The color that the sheet's `::placeholder` rules give the placeholder of
/// the text field whose box is `element` (css-pseudo-4 §4.1), or null where
/// none does.
pub fn placeholderColorOf(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!?geometry.Color {
    if (!try matchHighlight(styles, core, element, .placeholder)) return null;
    const computed = try cascadeHighlight(styles, core, element);
    return computed.color;
}

/// What the sheet's `::selection` rules give the selected text of an element
/// (css-pseudo-4 §3.1).
pub const SelectionLook = struct {
    color: Ink = .unset,
    background: Ink = .unset,

    /// Where a color of a highlight comes from.
    pub const Ink = union(enum) {
        /// No rule says.
        unset,
        /// A rule hands down what the element around has, which has none.
        inherit,
        /// `currentcolor`, the color the text has without the highlight.
        current,
        color: geometry.Color,

        /// `ink`, or where it takes what the element around has, `outer`.
        fn orOuter(ink: Ink, outer: Ink) Ink {
            return switch (ink) {
                .unset => outer,
                .inherit => if (outer == .unset) .inherit else outer,
                .current, .color => ink,
            };
        }

        fn isFound(ink: Ink) bool {
            return ink == .current or ink == .color;
        }
    };

    /// Whether no rule says anything, so that a default stands for both colors
    /// together (css-pseudo-4 §3.3.1).
    pub fn isUnset(look: SelectionLook) bool {
        return look.color == .unset and look.background == .unset;
    }
};

/// What the rules that match each element by itself give its selection, kept
/// while no element changes.
pub const SelectionLooks = std.hash_map.Auto(tree.Element, SelectionLook);

/// What `::selection` gives the text of `element`: each color from the
/// innermost element around it whose rules give one, through the views it is
/// in (css-pseudo-4 §3.5). `kept` spares texts inside one element the same
/// matching.
pub fn selectionLookOf(styles: *Styles, core: *const Core, element: tree.Element, kept: ?*SelectionLooks) Allocator.Error!SelectionLook {
    var look: SelectionLook = .{};
    if (!styles.rules.index.typographic.has(.selection)) return look;
    var next: ?tree.Element = element;
    while (next) |at| : (next = tree.parent(core, at)) {
        const own = if (kept) |looks| own: {
            const entry = try looks.getOrPut(core.gpa, at);
            errdefer looks.removeByPtr(entry.key_ptr);
            if (!entry.found_existing) entry.value_ptr.* = try ownSelectionLookOf(styles, core, at);
            break :own entry.value_ptr.*;
        } else try ownSelectionLookOf(styles, core, at);
        look.color = look.color.orOuter(own.color);
        look.background = look.background.orOuter(own.background);
        if (look.color.isFound() and look.background.isFound()) break;
    }
    return look;
}

/// What the `::selection` rules that match `element` give, and nothing of what
/// it inherits.
fn ownSelectionLookOf(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!SelectionLook {
    if (!try matchHighlight(styles, core, element, .selection)) return .{};
    const computed = try cascadeHighlight(styles, core, element);
    return .{
        .color = inkOf(styles, core, element, .color, computed.color),
        .background = inkOf(styles, core, element, .background, computed.background),
    };
}

/// Where the entries in `styles.firsts.entries`, which style a highlight of
/// `element`, take `property` from, whose computed value is `computed`.
fn inkOf(styles: *const Styles, core: *const Core, element: tree.Element, property: Style.Property, computed: ?geometry.Color) SelectionLook.Ink {
    const rules = &styles.rules;
    var winner: ?struct { rank: Rules.Rank, value: u32 } = null;
    for (styles.firsts.entries.items) |entry| {
        const ranks = rules.ranksAt(entry, &.{ .core = core, .element = element });
        for (rules.applicationsOf(entry)) |application| {
            if (application.property != property) continue;
            const rank = ranks.of(application);
            if (winner) |best| if (rank.isBelow(best.rank)) continue;
            winner = .{ .rank = rank, .value = application.value };
        }
    }
    const found = winner orelse return .unset;
    if (found.value & (Rules.contextual_value | Rules.scaled_value) == 0) switch (rules.values[found.value]) {
        // The user agent has no rule to go back to.
        .revert => return .unset,
        .inherit, .unset => return if (property == .color and rules.isCurrentBackground(found.rank, found.value)) .current else .inherit,
        else => {},
    };
    return if (computed) |color| .{ .color = color } else .inherit;
}

/// Fills `styles.firsts.entries` with the entries that style the
/// pseudo-element `which` of `element`, which its view has restyled. Returns
/// whether there are any.
fn matchHighlight(styles: *Styles, core: *const Core, element: tree.Element, which: Typographic.Which) Allocator.Error!bool {
    const index = &styles.rules.index;
    if (!index.typographic.has(which)) return false;
    const entries = &styles.firsts.entries;
    entries.clearRetainingCapacity();
    try styles.matched.matchPseudo(core.gpa, core, index, element, which, entries);
    _ = styles.keepOpen(core, element, entries);
    return entries.items.len != 0;
}

/// The cascade of the entries that `matchHighlight` found, which inherit from
/// `element`.
fn cascadeHighlight(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!Style {
    const group = styles.groupAt(element.view, element.node) orelse .defaults;
    const customs = if (element.view < styles.views.items.len) styles.views.items[element.view].customs.items else &.{};
    var follows: Input.States = .empty;
    return cascadeOf(styles, core, element, core.groups.get(group), if (element.node < customs.len) customs[element.node] else .empty, &follows);
}
