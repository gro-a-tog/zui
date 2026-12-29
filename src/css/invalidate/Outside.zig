//! Where a change that a body made reaches outside its view: inside the views
//! below that the pass did not restyle, and, for a `:has()`, around the view.
//! The restyle of the view itself matched each of its elements again, so this
//! looks at none of them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sets = @import("Sets.zig");
const tree = @import("../tree.zig");
const Styles = @import("../cascade/Styles.zig");
const Core = @import("../../Window.zig");
const Outside = @This();

/// The views below the one whose changes `collect` is at that the pass did not
/// restyle, but for those inside another, in the order of their slots.
below: std.ArrayList(Below) = .empty,
/// The last child with each change, or null once another has it too.
families: std.hash_map.Auto(Family, ?u32) = .empty,

const Below = struct {
    /// The slot of the outer view that it is in, at any depth.
    slot: u32,
    view: u32,

    fn order(slot: u32, below: Below) std.math.Order {
        return std.math.order(slot, below.slot);
    }

    fn lessThan(_: void, a: Below, b: Below) bool {
        return a.slot < b.slot;
    }
};

/// The children of one element that have one change.
const Family = struct { feature: Sets.Feature, view: u32, parent: u32 };

pub fn deinit(outside: *Outside, gpa: Allocator) void {
    outside.below.deinit(gpa);
    outside.families.deinit(gpa);
    outside.* = undefined;
}

/// Appends to `styles.pending` the elements that `styles.declared_changes`
/// reach outside the views they are of. An element may come more than once.
pub noinline fn collect(styles: *Styles, core: *const Core) Allocator.Error!void {
    const gpa = core.gpa;
    const outside = &styles.outside;
    const sets = &styles.sets;
    const out = &styles.pending;
    outside.families.clearRetainingCapacity();
    var row: ?u32 = null;
    // The changes of a view lie side by side in the order of its elements, so
    // that this meets the last child of each family first.
    var i = styles.declared_changes.items.len;
    while (i != 0) {
        i -= 1;
        const change = styles.declared_changes.items[i];
        const element = change.element;
        const set = sets.get(change.feature).?;
        if (row != element.view and !(set.descendants.isEmpty() and set.sibling_descendants.isEmpty())) {
            row = element.view;
            outside.below.clearRetainingCapacity();
            try outside.findBelow(styles, core, element.view, null);
            std.mem.sort(Below, outside.below.items, {}, Below.lessThan);
        }
        const has_below = row == element.view and outside.below.items.len != 0;
        const tape = &core.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        if (has_below) try outside.collectBetween(sets, gpa, core, set.descendants, element.node, ends[element.node], out);
        if (!set.is_wide and (!has_below or set.sibling_descendants.isEmpty())) continue;
        // A family reaches the same around each child, but for what the child
        // holds itself. The last child has the most siblings before it.
        const up = tree.parentNode(tape, nodes.items(.parent), element.node);
        const family = try outside.families.getOrPutValue(gpa, .{ .feature = change.feature, .view = element.view, .parent = up }, element.node);
        if (!family.found_existing) {
            // The first element of a view is the only child of its slot.
            if (has_below and up != element.node) {
                try outside.collectBetween(sets, gpa, core, set.sibling_descendants, up + 1, element.node, out);
                try outside.collectBetween(sets, gpa, core, set.sibling_descendants, ends[element.node], ends[up], out);
            }
            if (set.is_wide) try sets.collectWide(gpa, core, set, element, out);
        } else if (family.value_ptr.*) |last| {
            if (last == element.node) continue;
            family.value_ptr.* = null;
            if (has_below) try outside.collectBetween(sets, gpa, core, set.sibling_descendants, last, ends[last], out);
        }
    }
}

/// Appends to `below` the views under view `row` that the pass did not
/// restyle, with `slot`, or else with the slot of `row` that each is in.
fn findBelow(outside: *Outside, styles: *const Styles, core: *const Core, row: u32, slot: ?u32) Allocator.Error!void {
    const views = core.views.slice();
    for (views.items(.children)[row].items) |child| {
        const at = slot orelse views.items(.slot)[child];
        if (styles.isRestyled(child)) try outside.findBelow(styles, core, child, at) else try outside.below.append(core.gpa, .{ .slot = at, .view = child });
    }
}

/// Appends the elements that `targets` names inside the views of `below` whose
/// slots are from `start` to `end`.
fn collectBetween(outside: *const Outside, sets: *const Sets, gpa: Allocator, core: *const Core, targets: Sets.Targets, start: u32, end: u32, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    if (targets.isEmpty()) return;
    const below = outside.below.items;
    for (below[std.sort.lowerBound(Below, below, start, Below.order)..]) |each| {
        if (each.slot >= end) break;
        try sets.collectView(gpa, core, targets, each.view, out);
    }
}
