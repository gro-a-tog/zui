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
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const css_anchor = @import("../anchor.zig");
const Sheet = @import("../Sheet.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");

/// Whether `d` sets a property of css-anchor-position-1 or takes a value of
/// it, for which the cascade then keeps the rest.
pub fn isAnchoring(sheet: *const Sheet, d: Sheet.Declaration) bool {
    const value = sheet.tokens[d.value.start..d.value.end];
    if (css_anchor.holdsValue(value, sheet.source)) return true;
    if (d.property == .custom) return false;
    const names = [_][]const u8{ "anchor-name", "anchor-scope", "position-anchor", "position-area" };
    const own = sheet.propertyName(d);
    for (names) |name| if (std.ascii.eqlIgnoreCase(own, name)) return true;
    return false;
}

/// Starts the restyle of view `row` of a sheet that names anchors: keeps what
/// its elements gave and empties their list for `note` to fill.
pub fn begin(gpa: Allocator, core: *Core, row: u32) Allocator.Error!void {
    (try core.views.items(.tape)[row].ensureAnchors(gpa)).begin();
}

/// Gives element `node` of `tape` what `computed`, its style, sets of its
/// anchors, after the elements before it in declaration order.
pub fn note(tape: *Tape, node: u32, computed: *const Style) Allocator.Error!void {
    const declared = tape.anchors().?;
    const entry = entryOf(node, computed);
    if (!entry.isEmpty()) try declared.entries.append(declared.gpa, entry);
}

/// Ends the restyle of a view that `begin` started, and returns what it must
/// do again: lay out, when what its elements give changed.
pub fn finish(tape: *const Tape) inherit.Change {
    return if (tape.anchors().?.isUnchanged()) .none else .layout;
}

/// Gives element `node` of `tape`, restyled alone, what `computed` sets of its
/// anchors, and returns whether that changed what it gives.
pub fn noteAlone(gpa: Allocator, tape: *Tape, node: u32, computed: *const Style) Allocator.Error!bool {
    const declared = try tape.ensureAnchors(gpa);
    return declared.put(entryOf(node, computed));
}

/// Empties the anchors of every tape, whose names point into a sheet that
/// goes.
pub fn forgetAll(core: *Core) void {
    for (core.views.items(.tape)) |*tape| {
        if (tape.anchors()) |declared| declared.forget();
    }
}

fn entryOf(node: u32, computed: *const Style) anchor.Entry {
    const properties = computed.rare(.anchoring).*;
    // One that only names its anchor takes the block it scrolls in.
    const takes = properties.position_area != null or (properties.position_anchor != .normal and properties.position_anchor != .none) or
        properties.align_anchored.keyword == .anchor_center or properties.justify_anchored.keyword == .anchor_center or takesLength(computed);
    return .{ .node = node, .takes = takes, .properties = properties };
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
