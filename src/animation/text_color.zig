//! The color that a motion gives what is inside its element: the texts of the
//! views mounted there, since a text holds the color that its view's slot hands
//! it, and what a sheet draws in `currentcolor`. It goes where no element
//! between sets a color or moves its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../animation.zig");
const geometry = @import("../geometry.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const ink = @import("../css/cascade/ink.zig");
const Styles = @import("../css/cascade/Styles.zig");
const tree = @import("../css/tree.zig");
const Color = geometry.Color;

/// A view whose texts hold the color of a motion around its slot, or an element
/// that a sheet draws in it.
pub const Colored = struct {
    row: u32,
    /// The element, or 0 for a view.
    node: u32 = 0,
    /// What it draws in the color.
    parts: ink.Parts = .empty,
    /// The take-in that last found the motion.
    pass: u32,
    /// The element whose motion it is.
    by: Tape.Key,

    /// What tells them apart. The key of a view may be that of its slot.
    pub const Key = struct { key: Tape.Key, is_view: bool };
};

/// A color on its way inside.
const Handed = struct {
    color: Color,
    giver: Giver,
    /// The element that moves it.
    by: Tape.Key,
    /// What draws in it, or null where it goes to texts alone.
    styles: ?*Styles,
};

/// What hands a color on, which says how the views come to show it.
pub const Giver = enum {
    /// A take-in of the element that moves it. A paint shows it.
    take_in,
    /// Another take-in, for the views that changed since they had it.
    refresh,
    /// A step in which keyframes begin, before which nothing had it.
    begin,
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

/// Whether the color of element `node` of the view at row `row` shows in more
/// than the texts of that view: in a view mounted inside it, or in what a sheet
/// draws in `currentcolor` of it or inside it.
pub fn reachesPast(core: *const Core, row: u32, node: u32) bool {
    if (hasViews(core, row, node)) return true;
    const styles = inking(core) orelse return false;
    return ink.hasReader(styles, core, row, node) or animation.ownInk(core, row, node).count() != 0;
}

/// Gives `color`, which a motion shows on element `node` of the view at row
/// `view`, to the texts and icons of the views mounted inside it that inherit
/// it, and to what a sheet draws in it there.
pub noinline fn hand(core: *Core, view: u32, node: u32, color: Color, giver: Giver) Allocator.Error!void {
    // The color of a look is not that of the element's style.
    const styles = if (giver == .look) null else inking(core);
    const by = core.views.items(.tape)[view].nodes.items(.key)[node];
    const handed: Handed = .{ .color = color, .giver = giver, .by = by, .styles = styles };
    if (styles) |inked| {
        ink.begin(inked, core);
        try inkElement(core, view, node, inked, if (giver == .step) .empty else animation.ownInk(core, view, node), .{ .own = color }, handed);
    }
    return handInside(core, view, node, node + 1, handed);
}

/// The window's styles where a rule of theirs may draw in `currentcolor`.
fn inking(core: *const Core) ?*Styles {
    const styles = core.styles orelse return null;
    return if (styles.rules.inkOf() == .none) null else styles;
}

/// `hand` for what is inside element `node`, from element `first` of its view on.
fn handInside(core: *Core, view: u32, node: u32, first: u32, handed: Handed) Allocator.Error!void {
    const table = &core.scene.animations;
    const views = core.views.slice();
    const color = handed.color;
    const giver = handed.giver;
    if (handed.styles) |styles| try inkInside(core, view, node, first, styles, handed);
    const end = views.items(.tape)[view].nodes.items(.end)[node];
    for (views.items(.children)[view].items) |child| {
        const slot = views.items(.slot)[child];
        if (slot < node or slot >= end or !isReached(core, view, slot, node)) continue;
        const tape = &views.items(.tape)[child];
        if (tape.nodes.len == 0 or setsColor(core, child, 0) or moves(table, tape.nodes.items(.key)[0])) continue;
        if (giver != .look) try table.colored.put(core.gpa, .{ .key = views.items(.key)[child], .is_view = true }, .{ .row = child, .pass = table.pass, .by = handed.by });
        const marks = views.items(.dirty)[child];
        if (giver != .refresh or marks.layout or marks.paint) {
            const is_changed = animation.writeTextColor(table, tape, 0, 0, color);
            switch (giver) {
                .take_in, .refresh, .begin => if (is_changed) try animation.repaint(core, child),
                .step => if (is_changed and !animation.recolorInside(core, child, 0, 0)) try animation.repaint(core, child),
                // The look gave the records its own color before.
                .look => _ = animation.recolorTexts(core, child, 0, 0),
            }
        }
        try handInside(core, child, 0, 0, handed);
    }
}

/// Draws what `styles` draws in the color that `handed` holds, of the elements
/// from `first` to the end of element `node` of the view at row `view`.
fn inkInside(core: *Core, view: u32, node: u32, first: u32, styles: *Styles, handed: Handed) Allocator.Error!void {
    const table = &core.scene.animations;
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[node];
    var n = first;
    while (n < end) {
        const element = n;
        n += 1;
        switch (nodes.items(.kind)[element]) {
            .text, .icon => continue,
            .box, .slot => {},
        }
        // The last take-in found those that a step draws.
        if (handed.giver != .step and (moves(table, nodes.items(.key)[element]) or setsColor(core, view, element))) {
            n = nodes.items(.end)[element];
            continue;
        }
        const parts: ink.Parts = if (handed.giver == .step) .empty else ink.partsOf(styles, .{ .view = view, .node = element });
        try inkElement(core, view, element, styles, parts, .{ .inherited = handed.color }, handed);
    }
}

/// Draws what element `node` of the view at row `view` draws of `source`, the
/// color that `handed` holds: in a step what the last take-in kept in
/// `Table.colored`, and in a take-in `parts`, which it keeps there.
fn inkElement(core: *Core, view: u32, node: u32, styles: *Styles, parts: ink.Parts, source: ink.Source, handed: Handed) Allocator.Error!void {
    const table = &core.scene.animations;
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    const key: Colored.Key = .{ .key = tape.nodes.items(.key)[node], .is_view = false };
    if (handed.giver == .step) {
        const colored = table.colored.getPtr(key) orelse return;
        // Keyframes between the two began or ended since.
        if (colored.by != handed.by) {
            if (!reaches(core, handed.by, view, node)) return;
            colored.by = handed.by;
            colored.parts = if (source == .own) animation.ownInk(core, view, node) else ink.partsOf(styles, .{ .view = view, .node = node });
        }
        const change = try ink.draw(styles, core, .{ .view = view, .node = node }, colored.parts, source, .step);
        if (change != .none) try animation.noteInked(core, view, node, change == .reshaped);
        return;
    }
    if (parts.count() == 0) return;
    try table.colored.put(core.gpa, key, .{ .row = view, .node = node, .parts = parts, .pass = table.pass, .by = handed.by });
    if (tape.targetOf(node) == null) try animation.keepRecord(core, view, node);
    // Only what changed since it was drawn last is drawn again.
    const marks = views.items(.dirty)[view];
    if (handed.giver == .refresh and !marks.layout and !marks.paint) return;
    if (try ink.draw(styles, core, .{ .view = view, .node = node }, parts, source, if (handed.giver == .begin) .step else .take_in) != .none) try animation.repaint(core, view);
}

/// Whether no element from element `node` of the view at row `row` out to the one
/// with key `by`, which is around it or is it, sets or moves a color of its own.
fn reaches(core: *const Core, by: Tape.Key, row: u32, node: u32) bool {
    const views = core.views.slice();
    var view = row;
    var at = node;
    while (true) {
        const nodes = views.items(.tape)[view].nodes.slice();
        const key = nodes.items(.key)[at];
        if (key == by) return true;
        if (moves(&core.scene.animations, key) or setsColor(core, view, at)) return false;
        const parent = nodes.items(.parent)[at];
        if (parent != at) {
            at = parent;
            continue;
        }
        if (view == Core.root) return false;
        at = views.items(.slot)[view];
        view = views.items(.parent)[view];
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
/// views and the elements that none reaches any more what they inherit.
pub noinline fn takeDeclared(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    var hands_color = false;
    // A `hand` ends each transition that the color alone started, and the last
    // of the list takes its place. That one was visited, or moves down to where
    // this walk back from the end still comes.
    var i = table.active.items.len;
    while (true) {
        i = @min(i, table.active.items.len);
        if (i == 0) break;
        i -= 1;
        const at = table.active.items[i];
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
    const styles = inking(core);
    if (styles) |inked| ink.begin(inked, core);
    i = table.colored.count();
    while (i != 0) {
        i -= 1;
        const key = table.colored.keys()[i];
        const colored = table.colored.values()[i];
        const is_there = if (key.is_view) core.by_key.get(key.key) == colored.row else isElement(core, key.key, colored);
        if (is_there and colored.pass == table.pass) continue;
        table.colored.swapRemoveAt(i);
        if (!is_there) continue;
        if (!key.is_view) {
            const element: tree.Element = .{ .view = colored.row, .node = colored.node };
            const inked = styles orelse continue;
            if (try ink.draw(inked, core, element, colored.parts, .declared, .take_in) != .none) try animation.repaint(core, colored.row);
            continue;
        }
        if (setsColor(core, colored.row, 0)) continue;
        const tape = &core.views.items(.tape)[colored.row];
        if (tape.nodes.len == 0 or moves(table, tape.nodes.items(.key)[0])) continue;
        if (animation.writeTextColor(table, tape, 0, 0, handedTo(core, colored.row))) try animation.repaint(core, colored.row);
    }
}

/// Whether the element with `key` is where `colored` has it.
fn isElement(core: *const Core, key: Tape.Key, colored: Colored) bool {
    if (colored.row >= core.views.len) return false;
    const keys = core.views.items(.tape)[colored.row].nodes.items(.key);
    return colored.node < keys.len and keys[colored.node] == key;
}
