//! Finds whether the pointer is over a text, for the shape it takes there. An
//! app asks after each move and each frame, so this looks only at what is
//! under the pointer, where a press looks at every text of the window
//! (`nearest.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const css_flows = @import("../layout/flows.zig");
const css_fragments = @import("../layout/fragments.zig");
const css_position = @import("../layout/position.zig");
const geometry = @import("../geometry.zig");
const hit = @import("../hit.zig");
const inline_layout = @import("../layout/inline.zig");
const ruby = @import("../layout/ruby.zig");
const scene = @import("../scene.zig");
const selection = @import("../selection.zig");
const Tape = @import("../Tape.zig");
const text_element = @import("../text/element.zig");
const user_select = @import("user_select.zig");
const visibility = @import("../visibility.zig");
const Core = @import("../Window.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const UserSelect = user_select.UserSelect;

/// Whether `point`, in window coordinates, is on a line of the text that a
/// press there would select from.
pub fn isOnLine(core: *Core, system: anytype, point: Point) @TypeOf(system.*).Error!bool {
    return isOnLineOf(core, system, try find(core, point) orelse return false, point);
}

/// The text under `point` that a press there would select from, or null.
fn find(core: *Core, point: Point) Allocator.Error!?hit.Element {
    const layer = selection.layerAt(core, point);
    // HTML §6.3.1: what a modal dialog makes inert acts as `none`.
    if (layer < selection.liveLayer(core)) return null;
    const from: ?hit.Element = if (layer == 0) null else .{ .view = core.overlays.open.items[layer - 1].view, .node = core.overlays.open.items[layer - 1].node };
    const under = &core.selection.under;
    under.clearRetainingCapacity();
    try hit.findAll(core, core.gpa, point, from, under);
    const search: Search = .{ .core = core, .under = under.items, .outermost = if (from) |element| element.view else Core.root };
    return search.topText();
}

/// Whether `point`, in window coordinates, is on a letter of a line of `found`.
pub fn isOnLineOf(core: *Core, system: anytype, found: hit.Element, point: Point) @TypeOf(system.*).Error!bool {
    const state = &core.selection;
    const tape = &core.columns.items(.tape)[found.view];
    const scale = core.scene.scale;
    const bytes = try text_element.selectionRows(system, core.gpa, tape, found.node, scale, core.frame, &state.rows);
    const rect = tape.nodes.items(.rect)[found.node];
    const local = hit.pointInElement(core, found.view, found.node, point) orelse return false;
    const mode = css_flows.Lines.of(tape, found.node).mode;
    const at = mode.flowRect(.{ .x = local.x, .y = local.y, .w = 0, .h = 0 }, mode.sizeOf(.{ .w = rect.w, .h = rect.h }));
    for (state.rows.list.items) |row| {
        const by: Point = if (css_fragments.pieceAround(tape, found.node, (row.top + row.bottom) / 2, scale)) |piece| piece.by else .{};
        if (at.y - by.y < row.top or at.y - by.y >= row.bottom) continue;
        for (state.rows.clustersOf(row)) |cluster| {
            if (at.x - by.x < cluster.left or at.x - by.x >= cluster.right) continue;
            // A box in the line, such as a picture, is no text.
            return !std.mem.startsWith(u8, bytes[cluster.start..], inline_layout.object_replacement) and showsByte(core, found, cluster.start);
        }
    }
    return false;
}

/// Whether the element that byte `offset` of the text of `found` is from shows.
fn showsByte(core: *const Core, found: hit.Element, offset: u32) bool {
    const tape = &core.columns.items(.tape)[found.view];
    if (!visibility.hasHidden(tape)) return true;
    const scratch = tape.paragraphScratch() orelse return true;
    const p = scratch.paragraphOfNode(found.node) orelse return true;
    for (scratch.kept.items[p].shaped.units.items) |unit| {
        if (offset < unit.text_end) return !visibility.isHiddenIn(core, found.view, found.node + unit.element);
    }
    return true;
}

/// A search for the text that a press takes, among the elements under the
/// pointer.
const Search = struct {
    core: *const Core,
    under: []const hit.Element,
    /// The outermost view that the pointer finds something of.
    outermost: u32,

    /// The last text under the pointer in the element on top of those that
    /// `isAroundText` finds, or null where that has none there.
    fn topText(search: *const Search) ?hit.Element {
        const under = search.under;
        var top: ?hit.Element = null;
        var i = under.len;
        while (i != 0) {
            i -= 1;
            if (top) |found| if (!under[i].isOver(search.core, found)) continue;
            if (search.isAroundText(under[i])) top = under[i];
        }
        const found = top orelse return null;
        i = under.len;
        while (i != 0) {
            i -= 1;
            if (found.holds(search.core, under[i]) and isText(search.core, under[i])) return under[i];
        }
        return null;
    }

    /// Whether `element` is the innermost element under the pointer around a
    /// text that a press could take.
    fn isAroundText(search: *const Search, element: hit.Element) bool {
        const ends = search.core.columns.items(.tape)[element.view].nodes.items(.end);
        return search.showsText(element) or search.showsTextIn(element.view, element.node + 1, ends[element.node]);
    }

    /// Whether an element of view `index` from `first` up to `end` shows a
    /// text that no other element under the pointer holds.
    fn showsTextIn(search: *const Search, index: u32, first: u32, end: u32) bool {
        const ends = search.core.columns.items(.tape)[index].nodes.items(.end);
        var next: usize = 0;
        var n = first;
        while (n < end) {
            while (next < search.under.len and (search.under[next].view != index or search.under[next].node < n)) next += 1;
            const is_held = next < search.under.len and search.under[next].node == n;
            // What an open element shows is in a layer of its own.
            if (is_held or selection.layerOf(search.core, index, n) != null) {
                n = ends[n];
                continue;
            }
            if (search.showsText(.{ .view = index, .node = n })) return true;
            n += 1;
        }
        return false;
    }

    /// Whether `element` is a text that a press could take, or a slot whose
    /// view shows one that no other element under the pointer holds.
    fn showsText(search: *const Search, element: hit.Element) bool {
        const tapes = search.core.columns.items(.tape);
        const nodes = tapes[element.view].nodes.slice();
        if (nodes.items(.kind)[element.node] != .slot) return isText(search.core, element) and search.isInSight(element);
        const child = nodes.items(.payload)[element.node];
        return child < tapes.len and search.showsTextIn(child, 0, @intCast(tapes[child].nodes.len));
    }

    /// Whether the clips around `element` show any part of what is inside
    /// them, or a plane draws it.
    fn isInSight(search: *const Search, element: hit.Element) bool {
        const views = search.core.columns;
        const scale = search.core.scene.scale;
        var at = element;
        var shown: ?Rect = null;
        while (true) {
            const tape = &views.items(.tape)[at.view];
            if (css_position.planeAround(tape.declaredTransforms(), tape.nodes.items(.end), at.node) != Tape.Transform.none) return true;
            const placed: selection.Placed = .of(tape, at.node, scale);
            if (at.view != element.view) if (shown) |*part| {
                // From the view that the slot mounts to the view around it.
                const rect = tape.nodes.items(.rect)[at.node];
                const padding = tape.nodes.items(.layout)[at.node].padding;
                part.x += rect.x + padding.left - placed.shift.x;
                part.y += rect.y + padding.top - placed.shift.y;
            };
            if (placed.cut) |cut| shown = if (shown) |part| scene.intersect(part, cut) else cut;
            if (shown) |part| if (!(part.w > 0 and part.h > 0)) return false;
            const mounted = at.view;
            if (mounted == Core.root) {
                const window: Rect = .{ .w = search.core.scene.viewport.w, .h = search.core.scene.viewport.h };
                const seen = scene.intersect(shown orelse window, window);
                return seen.w > 0 and seen.h > 0;
            }
            if (mounted == search.outermost) return true;
            at = .{ .view = views.items(.parent)[mounted], .node = views.items(.slot)[mounted] };
        }
    }
};

/// Whether `element` is a text, or a paragraph with the texts on its lines,
/// that a person can select.
fn isText(core: *const Core, element: hit.Element) bool {
    const tape = &core.columns.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    const kind = nodes.items(.kind)[element.node];
    const paragraphs = tape.paragraphScratch();
    switch (kind) {
        .slot, .icon => return false,
        .box => if (paragraphs == null or paragraphs.?.paragraphOfNode(element.node) == null) return false,
        .text => if (paragraphs) |scratch| {
            var outermost: ?u32 = null;
            var at = element.node;
            while (parents[at] != at) {
                at = parents[at];
                outermost = scratch.paragraphOfNode(at) orelse outermost;
            }
            // A text on the lines of a paragraph is the paragraph's.
            if (outermost) |p| if (scratch.holderOf(tape, p, element.node) != null) return false;
        },
    }
    if (paragraphs) |scratch| if (scratch.has_rubies) {
        if (ruby.placeOf(tape, if (kind == .text) parents[element.node] else element.node)) |place| if (!place.is_shown) return false;
    };
    const is_shown = !visibility.isHiddenIn(core, element.view, element.node) or
        (kind == .box and selection.showsPart(tape, element.node, visibility.inheritedBy(core, element.view)));
    return is_shown and isSelectable(core, element);
}

/// Whether the innermost element at or around `element` that has a
/// `user-select` other than `auto` lets a person select what is inside it.
fn isSelectable(core: *const Core, element: hit.Element) bool {
    const views = core.columns;
    var at = element;
    while (true) {
        const parents = views.items(.tape)[at.view].nodes.items(.parent);
        const parent = parents[at.node];
        const outer: ?hit.Element = if (parent != at.node)
            .{ .view = at.view, .node = parent }
        else if (at.view != Core.root)
            .{ .view = views.items(.parent)[at.view], .node = views.items(.slot)[at.view] }
        else
            null;
        switch (valueOf(core, at, outer)) {
            .auto => {},
            .none => return false,
            .text, .all, .contain => return true,
        }
        at = outer orelse return true;
    }
}

/// The value that `at`, which is in `outer`, has of its own.
fn valueOf(core: *const Core, at: hit.Element, outer: ?hit.Element) UserSelect {
    const tape = &core.columns.items(.tape)[at.view];
    if (core.selection.declared.get(tape.nodes.items(.key)[at.node])) |declared| if (declared.isLive(core)) return declared.value;
    if (core.styles) |sheet| {
        const is_shared = if (outer) |around| around.view == at.view and user_select.isShared(sheet, at.view, at.node, around.node) else false;
        if (!is_shared) {
            const given = user_select.sheetValue(sheet, at.view, at.node);
            const inherited: UserSelect = if (outer) |around| user_select.sheetValue(sheet, around.view, around.node) else .auto;
            if (given != inherited and given != .auto) return given;
        }
    }
    // The look zui gives an element that takes a click keeps its label out of
    // a selection, unless a sheet or its body says more.
    const target = tape.targetOf(at.node) orelse return .auto;
    return if (tape.targets.items[target].flags.clickable) .none else .auto;
}
