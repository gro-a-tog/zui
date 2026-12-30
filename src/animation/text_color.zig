//! The color that a motion gives the texts of the views mounted inside its
//! element. A text holds the color that its view's slot hands it, so what a
//! motion shows goes there too, where no element between sets a color or
//! moves its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../animation.zig");
const geometry = @import("../geometry.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const Color = geometry.Color;

/// A view whose texts hold the color of a motion around its slot.
pub const Colored = struct {
    row: u32,
    /// The take-in that last found the motion.
    pass: u32,
};

/// What hands a color on, which says how the views come to show it.
pub const Giver = enum {
    /// A take-in of the element that moves it. A paint shows it.
    take_in,
    /// Another take-in, for the views that changed since they had it.
    refresh,
    /// A step, which rewrites their records, or paints them where it cannot.
    step,
    /// A look, which rewrites their records and allocates nothing.
    look,
};

/// The color that a motion of element `key` of `tape` shows, or null where
/// none moves it.
pub fn movedOf(table: *const animation.Table, tape: *const Tape, key: Tape.Key) ?Color {
    if (animation.isHeld(table, key, .initOne(.color))) return colorIn(animation.heldColor(table, tape, key));
    const entry = table.entries.getPtr(.{ .element = key, .property = .color }) orelse return null;
    const moving = entry.value.property;
    return if (moving.running == null) null else colorIn(moving.at(table.now));
}

/// The color that a transition or keyframes show on element `key` of `tape`, at
/// rest too, or null where neither has its color.
pub noinline fn shownOf(table: *const animation.Table, tape: *const Tape, key: Tape.Key) ?Color {
    if (animation.isHeld(table, key, .initOne(.color))) return colorIn(animation.heldColor(table, tape, key));
    const entry = table.entries.getPtr(.{ .element = key, .property = .color }) orelse return null;
    return colorIn(entry.value.property.at(table.now));
}

/// The color `shown` holds, or null for the value of an element that has no
/// text to color.
pub fn colorIn(shown: animation.Shown) ?Color {
    return if (shown.class == .discrete) null else animation.colorOf(shown.vector, 0);
}

/// Whether a motion of element `key` gives what is inside it a color, which
/// keeps that of a motion around it out.
pub fn moves(table: *const animation.Table, key: Tape.Key) bool {
    if (animation.isHeld(table, key, .initOne(.color))) return true;
    const entry = table.entries.getPtr(.{ .element = key, .property = .color }) orelse return false;
    return entry.value.property.running != null;
}

/// Whether element `node` of the view at row `row` has a text color that it
/// does not inherit, by its body or by a rule that applies to it.
pub fn setsColor(core: *const Core, row: u32, node: u32) bool {
    if (core.views.items(.tape)[row].inheritedOf(node)) |declared| {
        if (declared.color != null) return true;
    }
    const styles = core.styles orelse return false;
    return styles.setsColor(core, .{ .view = row, .node = node });
}

/// The color that a motion of an element around element `node` of the view at
/// row `row` gives it, or null where none reaches it.
pub noinline fn around(core: *const Core, row: u32, node: u32) ?Color {
    const views = core.views.slice();
    var view = row;
    var at = node;
    while (!setsColor(core, view, at)) {
        const tape = &views.items(.tape)[view];
        const parent = tape.nodes.items(.parent)[at];
        if (parent == at) {
            if (view == Core.root) return null;
            at = views.items(.slot)[view];
            view = views.items(.parent)[view];
            continue;
        }
        at = parent;
        if (movedOf(&core.scene.animations, tape, tape.nodes.items(.key)[at])) |color| return color;
    }
    return null;
}

/// The color that element `node` of the view at row `row` gives the texts
/// inside it where nothing moves it.
pub fn declaredIn(core: *const Core, row: u32, node: u32) Color {
    if (core.styles) |styles| if (styles.groupOf(row, node)) |group| return core.groups.get(group).color;
    const tape = &core.views.items(.tape)[row];
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (true) : (at = parents[at]) {
        if (tape.inheritedOf(at)) |declared| if (declared.color) |color| return color;
        if (parents[at] == at) return handedTo(core, row);
    }
}

/// The color that the slot of the view at row `row` hands it.
fn handedTo(core: *const Core, row: u32) Color {
    return core.groups.get(core.handed.items[row].group).color;
}

/// Whether a view is mounted inside element `node` of the view at row `row`.
pub fn hasViews(core: *const Core, row: u32, node: u32) bool {
    const views = core.views.slice();
    if (views.items(.children)[row].items.len == 0) return false;
    const nodes = views.items(.tape)[row].nodes.slice();
    return std.mem.findScalar(Tape.Kind, nodes.items(.kind)[node..nodes.items(.end)[node]], .slot) != null;
}

/// Gives `color`, which a motion shows on element `node` of the view at row
/// `view`, to the texts and icons of the views mounted inside it that inherit
/// it.
pub noinline fn hand(core: *Core, view: u32, node: u32, color: Color, giver: Giver) Allocator.Error!void {
    const table = &core.scene.animations;
    const views = core.views.slice();
    const end = views.items(.tape)[view].nodes.items(.end)[node];
    for (views.items(.children)[view].items) |child| {
        const slot = views.items(.slot)[child];
        if (slot < node or slot >= end or !isReached(core, view, slot, node)) continue;
        const tape = &views.items(.tape)[child];
        if (tape.nodes.len == 0 or setsColor(core, child, 0) or moves(table, tape.nodes.items(.key)[0])) continue;
        if (giver != .look) try table.colored.put(core.gpa, views.items(.key)[child], .{ .row = child, .pass = table.pass });
        const marks = views.items(.dirty)[child];
        if (giver != .refresh or marks.layout or marks.paint) {
            const is_changed = animation.writeTextColor(table, tape, 0, 0, color);
            switch (giver) {
                .take_in, .refresh => if (is_changed) try animation.repaint(core, child),
                .step => if (is_changed and !animation.recolorInside(core, child, 0, 0)) try animation.repaint(core, child),
                // The look gave the records its own color before.
                .look => _ = animation.recolorTexts(core, child, 0, 0),
            }
        }
        try hand(core, child, 0, color, giver);
    }
}

/// Whether no element from slot `slot` of the view at row `view` out to
/// element `node`, which holds it, sets or moves a color of its own.
fn isReached(core: *const Core, view: u32, slot: u32, node: u32) bool {
    const nodes = core.views.items(.tape)[view].nodes.slice();
    var at = slot;
    while (at != node) : (at = nodes.items(.parent)[at]) {
        if (moves(&core.scene.animations, nodes.items(.key)[at]) or setsColor(core, view, at)) return false;
    }
    return true;
}

/// Hands on each color that moves, at the end of a take-in, and gives the
/// views that none reaches any more what their slots hand them.
pub noinline fn takeDeclared(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    var hands_color = false;
    for (table.active.items) |at| {
        const entry = &table.entries.values()[at];
        const has_views = switch (entry.value) {
            .transform, .unmoved => false,
            .property => |moving| moving.has_views,
            .keyframes => |keyframed| keyframed.has_views,
        };
        if (!has_views) continue;
        const found = entry.value.place().?;
        const key = table.entries.keys()[at].element;
        const tape = animation.tapeTakenIn(core, key, found.view, found.node, found.renders) orelse continue;
        const color = movedOf(table, tape, key) orelse continue;
        hands_color = true;
        try hand(core, found.view, found.node, color, if (entry.seen == table.pass) .take_in else .refresh);
    }
    table.hands_color = hands_color;
    var i = table.colored.count();
    while (i != 0) {
        i -= 1;
        const key = table.colored.keys()[i];
        const colored = table.colored.values()[i];
        const is_mounted = core.by_key.get(key) == colored.row;
        if (is_mounted and colored.pass == table.pass) continue;
        table.colored.swapRemoveAt(i);
        if (!is_mounted or setsColor(core, colored.row, 0)) continue;
        const tape = &core.views.items(.tape)[colored.row];
        if (tape.nodes.len == 0 or moves(table, tape.nodes.items(.key)[0])) continue;
        if (animation.writeTextColor(table, tape, 0, 0, handedTo(core, colored.row))) try animation.repaint(core, colored.row);
    }
}
