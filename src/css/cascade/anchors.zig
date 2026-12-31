//! The cascade's side of css-anchor-position-1: what a sheet gives each
//! element of its anchors goes into its tape's `anchor.Declared`, which layout
//! reads, and only an element whose rules set some of it has an entry. The
//! names point into the sheet, so `forgetAll` empties every list before the
//! sheet goes. Modelled on `text_shadows.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../../Window.zig");
const anchor = @import("../../layout/anchor.zig");
const inherit = @import("../../inherit.zig");
const scene = @import("../../scene.zig");
const scroll = @import("../../scroll.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const tree = @import("../tree.zig");
const view = @import("../../view.zig");
const css_anchor = @import("../anchor.zig");
const properties = @import("../properties.zig");
const Sheet = @import("../Sheet.zig");
const css_values = @import("../values.zig");
const Customs = @import("Customs.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const view_anchors = @import("view_anchors.zig");

/// Whether `d` sets a property of css-anchor-position-1 or takes a value of
/// it, for which the cascade then keeps the rest.
pub fn isAnchoring(sheet: *const Sheet, d: Sheet.Declaration) bool {
    const value = sheet.tokens[d.value.start..d.value.end];
    if (css_anchor.holdsValue(value, sheet.source)) return true;
    if (d.property == .custom) return false;
    const names = [_][]const u8{ "anchor-name", "anchor-scope", "position-anchor", "position-area", "position-try", "position-try-fallbacks", "position-try-order", "position-visibility" };
    const own = sheet.propertyName(d);
    for (names) |name| if (std.ascii.eqlIgnoreCase(own, name)) return true;
    return false;
}

/// Starts the restyle of view `row` of a sheet that names anchors: keeps what
/// its elements gave and empties their list for `note` to fill.
pub fn begin(gpa: Allocator, core: *Core, row: u32) Allocator.Error!void {
    (try core.views.items(.tape)[row].ensureAnchors(gpa)).begin();
}

/// Why a `@position-try` rule does not take declaration `d`, or null where it
/// does (§6.4).
pub fn skipOfPositionTry(d: Sheet.Declaration) ?Rules.Skipped.Reason {
    if (d.important) return .value;
    const mapping = properties.mapping(d.property) orelse return .property;
    return if (accepted.has(mapping.property)) null else .property;
}

/// The properties that `@position-try` accepts: the insets, the margins, the
/// sizes, how a box aligns itself, and its anchor and area.
const accepted = std.StaticStringMap(void).initComptime(list: {
    const names = [_][]const u8{
        "inset",       "inset-block",  "inset-block-start", "inset-block-end", "inset-inline",   "inset-inline-start",  "inset-inline-end",
        "top",         "right",        "bottom",            "left",            "margin",         "margin-block",        "margin-block-start",
        "margin-top",  "margin-left",  "margin-block-end",  "margin-inline",   "margin-right",   "margin-inline-start", "margin-inline-end",
        "width",       "height",       "min-width",         "max-width",       "min-height",     "max-height",          "margin-bottom",
        "inline-size", "block-size",   "min-inline-size",   "max-inline-size", "min-block-size", "max-block-size",      "align-self",
        "place-self",  "justify-self", "position-anchor",   "position-area",
    };
    var entries: [names.len]struct { []const u8 } = undefined;
    for (names, &entries) |name, *entry| entry.* = .{name};
    break :list entries;
});

/// What the cascade of an element's positions starts from, as that of its style
/// did.
pub const Source = struct {
    styles: *Styles,
    core: *const Core,
    element: tree.Element,
    /// The entries of `Rules.index` that apply to it, and what it declared
    /// itself.
    applicable: []const u32,
    declared: *const Style,
    outer: inherit.Group,
    customs: Customs.Map,
    own: Styles.Own,
};

/// Gives the element of `source` in `tape` what `computed`, its style, sets of
/// its anchors, after the elements before it in declaration order.
pub noinline fn note(source: *const Source, tape: *Tape, computed: *const Style) Allocator.Error!void {
    const options = try optionsOf(source, computed);
    const entry = try entryOf(source, tape, computed, options);
    if (!entry.isEmpty()) try tape.anchors().?.append(entry, options);
}

/// Ends the restyle of a view that `begin` started, and returns what it must
/// do again: lay out, when what its elements give changed.
pub fn finish(tape: *const Tape) inherit.Change {
    const declared = tape.anchors().?;
    declared.is_filling = false;
    return if (declared.isUnchanged()) .none else .layout;
}

/// What the element at `node` of `tape`, whose key is `key`, set of its anchors
/// before this restyle. An entry tells that, and what makes none is that of
/// `computed`, its style now.
pub fn before(tape: *const Tape, node: u32, key: Tape.Key, computed: *const Style) Style.Anchoring {
    if (tape.anchors()) |declared| if (declared.entryBefore(node, key)) |entry| return entry.properties;
    const own = computed.rare(.anchoring);
    var unset: Style.Anchoring = .{ .position_visibility = own.position_visibility };
    if (own.align_anchored.keyword != .anchor_center) unset.align_anchored = own.align_anchored;
    if (own.justify_anchored.keyword != .anchor_center) unset.justify_anchored = own.justify_anchored;
    return unset;
}

/// Gives the element of `source` in `tape`, restyled alone, what `computed`
/// sets of its anchors, and returns whether that changed what it gives.
pub noinline fn noteAlone(source: *const Source, tape: *Tape, computed: *const Style) Allocator.Error!bool {
    const options = try optionsOf(source, computed);
    const entry = try entryOf(source, tape, computed, options);
    return (try tape.ensureAnchors(source.core.gpa)).put(entry, options);
}

/// Follows a scroll, the end of one or a layout, with no body: moves each
/// element whose anchor that moved, and has a view lay out again in which one no
/// longer fits or shows, or went with its anchor in a scroll that has ended
/// (css-anchor-position-1 §3.3 and §6.5), or whose anchor in another view stands
/// elsewhere. Returns whether one has to.
pub noinline fn follow(core: *Core) bool {
    const views = core.views.slice();
    const scale = core.scene.scale;
    var has_marked = false;
    for (views.items(.tape), views.items(.dirty), views.items(.segment), views.items(.key), 0..) |*tape, *dirty, segment, key, i| {
        const declared = tape.anchors() orelse continue;
        const row: u32 = @intCast(i);
        // A row whose view was destroyed waits on the free list.
        if (core.by_key.get(key) != row) continue;
        // A program's scroll that the layout just made marked it.
        if (dirty.layout) {
            has_marked = true;
            continue;
        }
        const has_moved = view_anchors.find(core, row);
        // What the last paint moves goes by the layout before it, and a view
        // that paints again takes its place there.
        if (declared.followers.items.len != 0 and !dirty.paint) scene.moveFollowers(&core.scene, segment, tape);
        const settled = anchor.settle(declared, core, tape);
        // With no memory for the timer, the next layout or scroll settles it.
        if (settled == .waits) scroll.awaitEnd(core) catch {};
        if (!has_moved and settled != .settles and !anchor.isOutdated(declared, tape, scale)) continue;
        inherit.markLayout(core, row);
        has_marked = true;
    }
    return has_marked;
}

/// Empties the anchors of every tape, whose names point into a sheet that
/// goes.
pub fn forgetAll(core: *Core) void {
    for (core.views.items(.tape)) |*tape| {
        if (tape.anchors()) |declared| declared.forget();
    }
}

fn entryOf(source: *const Source, tape: *const Tape, computed: *const Style, options: []const anchor.Option) Allocator.Error!anchor.Entry {
    const own = computed.rare(.anchoring).*;
    const node = source.element.node;
    return .{
        .node = node,
        .key = tape.nodes.items(.key)[node],
        .takes = isTaking(computed, options.len),
        .properties = own,
        .hash = if (options.len == 0) 0 else hashOf(.{ computed.rare(.placement).position, own.position_try_order, own.position_area }, try placementOf(source, computed), options),
    };
}

/// Whether an element of the style `computed`, which tries as many positions
/// past its own as `count`, takes something of its anchors.
fn isTaking(computed: *const Style, count: usize) bool {
    const own = computed.rare(.anchoring);
    // One that only names its anchor takes the block it scrolls in.
    return own.position_area != null or (own.position_anchor != .normal and own.position_anchor != .none) or
        own.align_anchored.keyword == .anchor_center or own.justify_anchored.keyword == .anchor_center or takesLength(computed) or
        count != 0 or own.position_visibility.anchor_valid or own.position_visibility.no_overflow;
}

/// The positions that `computed`, the style of the element of `source`, tries
/// past its own, in the arena of the restyle. A fallback that names no rule of
/// the sheet is none (§6.1).
fn optionsOf(source: *const Source, computed: *const Style) Allocator.Error![]const anchor.Option {
    const own = computed.rare(.anchoring);
    const fallbacks = own.position_try_fallbacks;
    const placed = computed.rare(.placement).position;
    if (!placed.isOutOfFlow()) return &.{};
    if (fallbacks.len == 0) {
        // One that its body opens beside its anchor flips as that says, where
        // the sheet gives it no place of its own.
        if (placed != .anchored or placed.anchored.is_fixed) return &.{};
        if (own.position_try_order == .normal and !isTaking(computed, 0)) return &.{};
        if ((try placementOf(source, computed)).isPlaced()) return &.{};
        const flips = placed.anchored.fallbacks();
        const options = try source.styles.rare.allocator().alloc(anchor.Option, flips.len);
        for (flips, options) |turn, *option| option.* = .{ .flips = turn };
        return options;
    }
    const options = try source.styles.rare.allocator().alloc(anchor.Option, fallbacks.len);
    var count: usize = 0;
    for (fallbacks) |fallback| {
        options[count] = switch (fallback) {
            .area => |area| .{ .area = area },
            .option => |option| .{
                .placement = if (option.name) |name| try namedPlacement(source, name) orelse continue else null,
                .flips = option.flips,
            },
        };
        count += 1;
    }
    return options[0..count];
}

/// The position that the `@position-try` rule `name` gives the element of
/// `source`, or null where the sheet has none. Its declarations go over those
/// of the element in the cascade (§6.4), and of two rules of one name the later
/// in the cascade is the one (css-animations-1 §3).
fn namedPlacement(source: *const Source, name: []const u8) Allocator.Error!?anchor.Placement {
    const styles = source.styles;
    const rules = &styles.rules;
    var found: ?u32 = null;
    for (rules.index.positionTries(), rules.index.first_position_try..) |entry, i| {
        const rule = &rules.sheet.rules[entry.rule];
        if (!css_values.eqlCustomName(rules.sheet.rangeText(rule.prelude), name)) continue;
        if (!styles.isOpenFor(source.core, source.element, @intCast(i))) continue;
        if (found) |other| if (rules.layers[entry.rule] < rules.layers[rules.index.entries[other].rule]) continue;
        found = @intCast(i);
    }
    const arena = styles.rare.allocator();
    const entries = try std.mem.concat(arena, u32, &.{ source.applicable, &.{found orelse return null} });
    var up: Styles.Parent = .init(styles, source.core, source.element, source.core.groups.get(source.outer), source.customs);
    up.own = &source.own;
    var computed: Style = undefined;
    try Styles.cascade(rules, entries, source.declared, &up, &computed);
    if (up.failure) |failure| return failure;
    return try placementOf(source, &computed);
}

/// The position that an element of the style `computed` declares.
fn placementOf(source: *const Source, computed: *const Style) Allocator.Error!anchor.Placement {
    const own = computed.rare(.anchoring);
    const placed = computed.rare(.placement);
    return .{
        .inset = .{ .top = placed.inset_top.length, .right = placed.inset_right.length, .bottom = placed.inset_bottom.length, .left = placed.inset_left.length },
        .margin = .{ .top = computed.margin_top, .right = computed.margin_right, .bottom = computed.margin_bottom, .left = computed.margin_left },
        .width = computed.width,
        .height = computed.height,
        .min_width = computed.min_width,
        .max_width = computed.max_width,
        .min_height = computed.min_height,
        .max_height = computed.max_height,
        .lengths = if (try computed.recordLengths(source.styles.rare.allocator(), placed)) |lengths| lengths.* else .{},
        .position_anchor = own.position_anchor,
        .position_area = own.position_area,
        .alignments = .{ own.justify_anchored, own.align_anchored },
    };
}

/// A hash of `declared` and `own`, the position an element declares, and of
/// `options`, which says when it tries them anew (§6.5.1). It reads a
/// calculation by what is in it, since the arena of a restyle may hold it.
fn hashOf(declared: anytype, own: anchor.Placement, options: []const anchor.Option) u64 {
    var hash = hashPlacement(hashWith(0, declared), own);
    for (options) |*option| {
        hash = hashWith(hash, .{ option.area, option.flips });
        if (option.placement) |placement| hash = hashPlacement(hash, placement);
    }
    return hash;
}

fn hashPlacement(seed: u64, placement: anchor.Placement) u64 {
    var plain = placement;
    plain.lengths.calculations = .{};
    var hash = hashWith(seed, plain);
    inline for (@typeInfo(style.Calculations).@"struct".field_names, @typeInfo(style.Calculations).@"struct".field_types) |name, Field| {
        const field = @field(placement.lengths.calculations, name);
        if (Field == style.CalculatedSides) {
            inline for (@typeInfo(Field).@"struct".field_names) |side| hash = hashCalculation(hash, @field(field, side));
        } else hash = hashCalculation(hash, field);
    }
    return hash;
}

fn hashCalculation(seed: u64, calculation: ?*const style.Calculation) u64 {
    const found = calculation orelse return hashWith(seed, false);
    return switch (found.*) {
        .anchored => |anchored| hashWith(seed, .{ anchored.nodes, anchored.functions }),
        inline else => |payload, tag| hashWith(seed, .{ tag, payload }),
    };
}

fn hashWith(seed: u64, value: anytype) u64 {
    return view.hashProps(.{ seed, value });
}

fn takesLength(computed: *const Style) bool {
    const placement = computed.rare(.placement);
    inline for (.{ "inset_top", "inset_right", "inset_bottom", "inset_left" }) |name| {
        if (@field(placement, name).calculation) |calculation| if (calculation.* == .anchored) return true;
    }
    return if (computed.lengths) |lengths| anchor.takesLength(&lengths.calculations) else false;
}

/// Gives each length of `computed` that takes from an anchor and has no
/// fallback the initial value of its property, where the element is not
/// absolutely positioned and so finds no anchor (css-anchor-position-1
/// §3.2.1).
pub noinline fn settle(computed: *Style, arena: Allocator) Allocator.Error!void {
    if (computed.rare(.placement).position.isOutOfFlow()) return;
    for (sized) |property| {
        const calculation = computed.get(property).calculation() orelse continue;
        if (calculation.* != .anchored or calculation.anchored.without != null) continue;
        try computed.set(arena, property, Style.initial.get(property));
    }
}

const sized = [_]Style.Property{
    .width,        .height,       .min_width,     .max_width,   .min_height, .max_height,
    .margin_top,   .margin_right, .margin_bottom, .margin_left, .inset_top,  .inset_right,
    .inset_bottom, .inset_left,
};
