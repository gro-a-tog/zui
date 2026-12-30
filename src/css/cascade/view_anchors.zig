//! Anchors that stand in another view than the element that names them: a
//! tooltip of one view beside a button of another. Layout sees one tape at a
//! time, so it notes each name that its tape has no anchor for, and after it
//! `find` looks through the other views and has the view lay out again where an
//! anchor turned up or stands elsewhere.

const std = @import("std");
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const Core = @import("../../Window.zig");
const anchor = @import("../../layout/anchor.zig");
const position = @import("../../layout/position.zig");
const scene = @import("../../scene.zig");
const style = @import("../../style.zig");
const visibility = @import("../../visibility.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

/// Writes what the window has now for each anchor of another view that view
/// `row` asks for, and for the window where that holds one of its elements.
/// Returns whether the last layout of the view went by something else.
pub fn find(core: *const Core, row: u32) bool {
    const declared = core.views.items(.tape)[row].anchors().?;
    var has_moved = false;
    if (declared.window == null and declared.outside.items.len == 0) return false;
    const origin: Origin = .of(core, row);
    if (declared.window) |*window| {
        const now: Rect = .{
            .x = -origin.at.x - origin.by.x,
            .y = -origin.at.y - origin.by.y,
            .w = core.scene.viewport.w,
            .h = core.scene.viewport.h,
        };
        has_moved = !std.meta.eql(window.*, now);
        window.* = now;
        if (has_moved and declared.is_window_guessed) declared.forgetChoice(null);
        declared.is_window_guessed = false;
    }
    for (declared.outside.items) |*one| {
        if (!one.is_used) continue;
        const was = one.anchor;
        one.anchor = anchorOf(core, row, origin, one);
        const before = was orelse {
            if (one.anchor == null) continue;
            declared.forgetChoice(one.box);
            has_moved = true;
            continue;
        };
        const now = one.anchor orelse {
            has_moved = true;
            continue;
        };
        // A scroll moves the element with no layout.
        if (before.key != now.key or before.is_hidden != now.is_hidden or !std.meta.eql(before.rect, now.rect)) has_moved = true;
    }
    return has_moved;
}

/// Where the corner of a view stands in the window before anything scrolls,
/// and how far what scrolls has moved it.
const Origin = struct {
    at: Point = .{},
    by: Point = .{},

    fn of(core: *const Core, row: u32) Origin {
        const views = core.views.slice();
        var origin: Origin = .{};
        var view = row;
        while (view != Core.root) : (view = views.items(.parent)[view]) {
            const tape = &views.items(.tape)[views.items(.parent)[view]];
            const slot = views.items(.slot)[view];
            const rect = tape.nodes.items(.rect)[slot];
            const padding = tape.nodes.items(.layout)[slot].padding;
            const moved = hit.shift(tape, slot, core.scene.scale);
            origin.at = .{ .x = origin.at.x + rect.x + padding.left, .y = origin.at.y + rect.y + padding.top };
            origin.by = .{ .x = origin.by.x - moved.x, .y = origin.by.y - moved.y };
        }
        return origin;
    }
};

/// An element of the window: its view, and its index in the tape of that.
const Place = struct {
    view: u32,
    node: u32,

    /// The slot that mounts the view of `place`, or null for the root view.
    fn around(place: Place, core: *const Core) ?Place {
        if (place.view == Core.root) return null;
        return .{ .view = core.views.items(.parent)[place.view], .node = core.views.items(.slot)[place.view] };
    }

    /// Whether the element has a box for others to stand against, by the last
    /// layout of its view and of those around it.
    fn hasBox(place: Place, core: *const Core) bool {
        const tapes = core.views.items(.tape);
        const own = &tapes[place.view];
        if (!anchor.hasBox(scene.hiddenOf(own), own, place.node)) return false;
        var at = place;
        while (at.around(core)) |outer| : (at = outer) {
            const tape = &tapes[outer.view];
            if (position.isAmongHidden(scene.hiddenOf(tape), tape.nodes.items(.end), outer.node)) return false;
        }
        return true;
    }

    fn depth(place: Place, core: *const Core) u32 {
        var count: u32 = 0;
        var at = place;
        while (at.around(core)) |outer| : (at = outer) count += 1;
        return count;
    }

    /// `place` and `other` as the innermost view that holds both sees them.
    fn meet(place: Place, other: Place, core: *const Core) [2]Place {
        var a = place;
        var b = other;
        var a_depth = a.depth(core);
        var b_depth = b.depth(core);
        while (a.view != b.view) {
            if (a_depth >= b_depth) {
                a = a.around(core).?;
                a_depth -= 1;
            } else {
                b = b.around(core).?;
                b_depth -= 1;
            }
        }
        return .{ a, b };
    }

    /// The innermost element around `place`, or that itself where
    /// `is_inclusive`, whose `anchor-scope` holds `name` (§2.2).
    fn scope(place: Place, core: *const Core, name: []const u8, is_inclusive: bool) ?Place {
        var at = place;
        var is_asked = is_inclusive;
        while (true) {
            const tape = &core.views.items(.tape)[at.view];
            const parents = tape.nodes.items(.parent);
            if (tape.anchors()) |declared| while (true) {
                if (is_asked) if (declared.find(at.node)) |entry| if (entry.properties.anchor_scope.holds(name)) return at;
                is_asked = true;
                if (at.node == 0) break;
                at.node = parents[at.node];
            };
            is_asked = true;
            at = at.around(core) orelse return null;
        }
    }
};

/// The anchor that the name of `one` means to its element, in view `row` whose
/// corner is at `origin`: of those that other views have, one in the innermost
/// view that holds it and the element, and the last of these.
fn anchorOf(core: *const Core, row: u32, origin: Origin, one: *const anchor.Outside) ?anchor.Outside.Anchor {
    const views = core.views.slice();
    const own = &views.items(.tape)[row];
    const box: Place = .{ .view = row, .node = for (own.anchors().?.entries.items) |*entry| {
        if (entry.key == one.box) break entry.node;
    } else return null };
    const scope = box.scope(core, one.name, false);
    var best: ?Place = null;
    var best_depth: u32 = 0;
    for (views.items(.tape), views.items(.key), 0..) |*tape, key, i| {
        const view: u32 = @intCast(i);
        const declared = tape.anchors() orelse continue;
        if (view == row or core.by_key.get(key) != view) continue;
        for (declared.entries.items) |*entry| {
            if (!style.anchor.isAmong(entry.properties.anchor_name, one.name)) continue;
            const place: Place = .{ .view = view, .node = entry.node };
            if (!place.hasBox(core)) continue;
            if (!std.meta.eql(place.scope(core, one.name, true), scope)) continue;
            const seen, const from = place.meet(box, core);
            // One inside the element is laid out after it.
            if (seen.node >= from.node and from.view == row and seen.node < own.nodes.items(.end)[from.node]) continue;
            const depth = seen.depth(core);
            if (best) |other| {
                if (depth < best_depth) continue;
                if (depth == best_depth) {
                    const first, const second = other.meet(place, core);
                    if (first.node > second.node) continue;
                }
            }
            best = place;
            best_depth = depth;
        }
    }
    return describe(core, best orelse return null, box, origin);
}

/// What element `place` is to `box`, in the coordinates of the view of that,
/// whose corner is at `origin`.
fn describe(core: *const Core, place: Place, box: Place, origin: Origin) anchor.Outside.Anchor {
    const scale = core.scene.scale;
    const tape = &core.views.items(.tape)[place.view];
    const rect = anchor.drawnBoxOf(tape.positionScratch().?, tape, place.node, scale);
    const moved = hit.shift(tape, place.node, scale);
    const around: Origin = .of(core, place.view);
    return .{
        .key = tape.nodes.items(.key)[place.node],
        .rect = .{ .x = rect.x + around.at.x - origin.at.x, .y = rect.y + around.at.y - origin.at.y, .w = rect.w, .h = rect.h },
        .by = .{ .x = around.by.x - moved.x - origin.by.x, .y = around.by.y - moved.y - origin.by.y },
        .is_hidden = isHidden(core, place, box),
    };
}

/// Whether nothing of `place` shows: it is hidden, or the clips around it that
/// are not around `box` cut it away (§6.6).
fn isHidden(core: *const Core, place: Place, box: Place) bool {
    const views = core.views.slice();
    const scale = core.scene.scale;
    const seen, const from = place.meet(box, core);
    var at = place;
    var rect: ?Rect = null;
    while (true) {
        const tape = &views.items(.tape)[at.view];
        if (visibility.isHidden(tape, at.node)) return true;
        const scratch = tape.positionScratch() orelse return false;
        const all = rect orelse anchor.drawnBoxOf(scratch, tape, at.node, scale);
        const container: ?u32 = if (at.view != seen.view) null else innermost: {
            // Where both are in one element, what is around that cuts both.
            const nodes = tape.nodes.slice();
            var outer = nodes.items(.parent)[at.node];
            while (outer > from.node or from.node >= nodes.items(.end)[outer]) outer = nodes.items(.parent)[outer];
            break :innermost outer;
        };
        const shown = anchor.shownOf(scratch, tape, at.node, all, container, scale) orelse return true;
        if (at.view == seen.view) return false;
        const outer = at.around(core).?;
        const nodes = views.items(.tape)[outer.view].nodes.slice();
        const slot = nodes.items(.rect)[outer.node];
        const padding = nodes.items(.layout)[outer.node].padding;
        rect = .{ .x = shown.x + slot.x + padding.left, .y = shown.y + slot.y + padding.top, .w = shown.w, .h = shown.h };
        at = outer;
    }
}
