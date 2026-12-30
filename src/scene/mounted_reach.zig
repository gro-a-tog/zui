//! What each mounted view draws past its slot, and the level of the stacking context
//! that its first element makes, which `covering` and `position.plan` order among the
//! elements of the view around it. A view paints after the view around it, so that
//! one paints once more where that gives it another order than it painted in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../Window.zig");
const covering = @import("covering.zig");
const scene = @import("../scene.zig");
const Rect = @import("../geometry.zig").Rect;
const position = @import("../layout/position.zig");
const Slot = covering.Slot;
const Tape = @import("../Tape.zig");

/// What `settle` keeps from one frame to the next.
pub const Kept = struct {
    /// Whether the order of some view ever went by what the views in it draw, or a
    /// view had a first element that makes a stacking context.
    is_used: bool = false,
    /// Whether some view ever had a `level`.
    has_levels: bool = false,
    /// By the index of its segment.
    views: std.ArrayList(View) = .empty,
    /// The rows of the views to look at again.
    asked: std.ArrayList(u32) = .empty,

    const View = struct {
        /// What it draws, where that is `past` its slot.
        extent: Slot.Extent = undefined,
        /// Where it draws, which is known only while the order of a view around it
        /// goes by that.
        reach: enum { unknown, inside, past } = .unknown,
        /// The level of the stacking context that its first element makes.
        level: ?i32 = null,
        /// Whether its first element is positioned with no `z-index`.
        is_positioned: bool = false,
        /// Whether `asked` has it.
        is_asked: bool = false,
        /// What of the slots noted in its tape is otherwise than when it was last
        /// ordered.
        news: enum { none, extents, levels } = .none,
        /// Whether each view in it was found to draw inside of its slot and has no
        /// `level`, and none has painted since.
        is_tight: bool = false,
    };

    /// Whether the views around that of segment `index` know that it may draw in
    /// `rect`, or need not know.
    pub fn holds(kept: *const Kept, index: u32, rect: Rect) bool {
        if (index >= kept.views.items.len) return true;
        const view = &kept.views.items[index];
        return switch (view.reach) {
            .unknown => true,
            .inside => false,
            .past => view.extent.holds(rect),
        };
    }

    pub fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.views.deinit(gpa);
        kept.asked.deinit(gpa);
        kept.* = undefined;
    }
};

/// Which of the views in a view `noteSlots` looks at.
const Wanted = union(enum) {
    /// Those that its own elements go by.
    own,
    /// Those too that show past the view itself.
    whole,
    /// Those too that this element would go by if it made a stacking context.
    with: u32,
};

/// Looks at what the views of `core.repaint`, which have just painted, draw past
/// their slots, and lists in `Scene.hiding` each view around one to paint again. A
/// text draws `overhang` past its box at most, which the bounds of its view hold.
pub noinline fn settle(core: *Core, overhang: f32) Allocator.Error!void {
    const kept = &core.scene.mounted;
    try ready(core);
    const views = core.columns;
    for (core.repaint.items) |row| try askAround(core, &views, row);
    while (kept.asked.pop()) |row| {
        const segment = core.columns.items(.segment)[row];
        kept.views.items[segment].is_asked = false;
        try noteSlots(core, row, .own, overhang);
        const view = &kept.views.items[segment];
        const news = view.news;
        view.news = .none;
        const tape = &core.columns.items(.tape)[row];
        const is_due = if (isPlanned(tape))
            news == .levels
        else if (kept.has_levels and covering.slotsCoverLater(&core.scene, tape)) due: {
            try tape.markStepped(core.gpa);
            break :due true;
        } else news != .none and tape.layout_scratch.?.awaits_views and try covering.isAnyOver(&core.scene, core.gpa, tape, segment);
        if (is_due) try core.scene.hiding.changed.append(core.gpa, row);
    }
}

/// Whether the last paint of `tape` followed the levels of its stacking contexts, or the
/// next one will. `is_planned` leaves out one that the hit test does not follow.
fn isPlanned(tape: *const Tape) bool {
    const positions = tape.positionScratch() orelse return false;
    return positions.records.items.len != 0 or positions.is_planned or tape.isStepped();
}

/// Has the next `settle` look at view `row`, which has painted, and at each view
/// around it whose order goes by what it draws.
pub noinline fn ask(core: *Core, row: u32) Allocator.Error!void {
    try ready(core);
    return askAround(core, &core.columns, row);
}

inline fn askAround(core: *Core, views: *const @FieldType(Core, "columns"), row: u32) Allocator.Error!void {
    const painted = &views.items(.tape)[row];
    if (painted.layout_scratch) |scratch| covering.forgetContexts(scratch);
    if (row != Core.root) {
        const around = views.items(.parent)[row];
        const view = &core.scene.mounted.views.items[views.items(.segment)[row]];
        const level = position.rootLevel(painted);
        const is_positioned = position.isRootPositioned(painted);
        const is_same = std.meta.eql(view.level, level) and view.is_positioned == is_positioned;
        // What it draws matters only while no level orders it.
        if (!is_same or (level != null and !isPlanned(&views.items(.tape)[around]))) try list(core, around);
        view.level = level;
        view.is_positioned = is_positioned;
        if (level != null) core.scene.mounted.has_levels = true;
    }
    if (views.items(.children)[row].items.len != 0 and goesByViews(painted) and !core.scene.mounted.views.items[views.items(.segment)[row]].is_tight) try list(core, row);
    var at = row;
    while (at != Core.root) {
        core.scene.mounted.views.items[views.items(.segment)[at]].reach = .unknown;
        const slot = views.items(.slot)[at];
        at = views.items(.parent)[at];
        const tape = &views.items(.tape)[at];
        const around = &core.scene.mounted.views.items[views.items(.segment)[at]];
        around.is_tight = false;
        if (slot >= tape.nodes.len) return;
        const is_asked = around.is_asked;
        if (is_asked and at == Core.root) return;
        const clip = clipAround(tape, slot);
        if (!is_asked and goesByViews(tape) and covering.isAfterContext(tape, clip, slot, null)) try list(core, at);
        // Past a clip it shows nowhere.
        if (clip != 0) return;
    }
}

fn list(core: *Core, row: u32) Allocator.Error!void {
    const kept = &core.scene.mounted;
    const view = &kept.views.items[core.columns.items(.segment)[row]];
    if (view.is_asked) return;
    try kept.asked.append(core.gpa, row);
    view.is_asked = true;
}

/// Whether the order that `tape` was painted in went by what the views in it draw.
fn goesByViews(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.awaits_views or scratch.has_lost_slots or scratch.passed_slots.items.len != 0;
}

/// `covering.mayReorder` for element `node` of view `row`, also over what the views
/// in it draw.
pub noinline fn mayReorder(core: *Core, row: u32, node: u32) bool {
    if (node == 0 and row != Core.root) return mayReorderFirst(core, row);
    return mayReorderIn(core, row, node);
}

noinline fn mayReorderFirst(core: *Core, row: u32) bool {
    return mayReorderView(core, row) or mayReorderIn(core, row, 0);
}

inline fn mayReorderIn(core: *Core, row: u32, node: u32) bool {
    const views = core.columns;
    const tape = &views.items(.tape)[row];
    const segment = views.items(.segment)[row];
    if (views.items(.children)[row].items.len != 0) return mayReorderAmong(core, row, tape, segment, node);
    return covering.mayReorder(&core.scene, tape, segment, node);
}

noinline fn mayReorderAmong(core: *Core, row: u32, tape: *Tape, segment: u32, node: u32) bool {
    // A paint asks again, so one is right where memory ran out.
    ready(core) catch return true;
    tape.ensureLayoutScratch(core.gpa) catch return true;
    const scratch = tape.layout_scratch.?;
    if (!core.scene.mounted.views.items[segment].is_tight) {
        covering.forgetContexts(scratch);
        defer covering.forgetContexts(scratch);
        noteSlots(core, row, .{ .with = node }, 0) catch return true;
    }
    if (covering.mayReorder(&core.scene, tape, segment, node)) return true;
    core.scene.mounted.is_used = true;
    scratch.awaits_views = true;
    return false;
}

/// Whether view `row` goes over or under something in the view around it now that its
/// first element makes a stacking context or no longer does.
noinline fn mayReorderView(core: *Core, row: u32) bool {
    ready(core) catch return true;
    const views = core.columns;
    const view = &core.scene.mounted.views.items[views.items(.segment)[row]];
    const level = position.rootLevel(&views.items(.tape)[row]);
    if (std.meta.eql(view.level, level)) return false;
    const around = views.items(.parent)[row];
    const tape = &views.items(.tape)[around];
    const slot = views.items(.slot)[row];
    if (isPlanned(tape) or slot >= tape.nodes.len or mayReorderAmong(core, around, tape, views.items(.segment)[around], slot)) return true;
    view.level = level;
    core.scene.mounted.has_levels = true;
    noteSlots(core, around, .own, 0) catch return true;
    return false;
}

/// Makes room for every view of the window.
inline fn ready(core: *Core) Allocator.Error!void {
    if (core.scene.segments.items.len != core.scene.mounted.views.items.len) return grow(core);
}

noinline fn grow(core: *Core) Allocator.Error!void {
    const views = &core.scene.mounted.views;
    return views.appendNTimes(core.gpa, .{}, core.scene.segments.items.len - views.items.len);
}

/// What view `row`, whose segment is `segment` and whose slot is `room` in its own
/// pixels, draws in those, or null where that is inside `room`.
noinline fn measure(core: *Core, row: u32, segment: u32, room: Rect, overhang: f32) Allocator.Error!?Slot.Extent {
    const views = core.columns;
    const tape = &views.items(.tape)[row];
    // One that waits for its layout paints in this frame.
    if (views.items(.dirty)[row].layout or tape.nodes.len == 0) return null;
    if (views.items(.children)[row].items.len != 0) {
        try noteSlots(core, row, .whole, overhang);
        if (isAlone(core, tape, segment)) {
            const bounds = core.scene.segments.items[segment].bounds;
            if (covering.isNear(withoutInk(tape, bounds, overhang), room)) return null;
            if (isPlain(core, tape, segment)) return .ofRect(bounds);
        }
    }
    const extent = covering.extentOf(&core.scene, tape, segment);
    return if (extent.isInside(room)) null else extent;
}

/// Whether nothing of what `tape`, whose segment is `segment`, draws is apart from its
/// records, whose bounds then hold it: no plane of it and no view in it.
fn isAlone(core: *const Core, tape: *const Tape, segment: u32) bool {
    const spatial = core.scene.spatial.items;
    if (segment < spatial.len and spatial[segment].gpa != null) return false;
    return if (tape.layout_scratch) |scratch| scratch.passed_slots.items.len == 0 else true;
}

/// Whether `tape`, which `isAlone`, draws all that its bounds hold, which more than its
/// texts do, and in no stacking context.
fn isPlain(core: *const Core, tape: *const Tape, segment: u32) bool {
    return tape.texts.items.len == 0 and covering.isPlain(&core.scene, tape, segment);
}

/// `bounds`, those of `tape`, without the `overhang` that they leave around texts.
fn withoutInk(tape: *const Tape, bounds: Rect, overhang: f32) Rect {
    if (tape.texts.items.len == 0) return bounds;
    return .{ .x = bounds.x + overhang, .y = bounds.y + overhang, .w = bounds.w - 2 * overhang, .h = bounds.h - 2 * overhang };
}

/// Notes in the tape of view `row` the `wanted` slots whose views draw past them, and
/// says so in `View.news` where those are others than before.
fn noteSlots(core: *Core, row: u32, wanted: Wanted, overhang: f32) Allocator.Error!void {
    const views = core.columns;
    const tape = &views.items(.tape)[row];
    try tape.ensureLayoutScratch(core.gpa);
    const scratch = tape.layout_scratch.?;
    std.mem.swap(std.ArrayList(Slot), &scratch.passed_slots, &scratch.last_passed_slots);
    const noted = &scratch.passed_slots;
    noted.clearRetainingCapacity();
    scratch.has_lost_slots = false;
    const with = if (wanted == .with) wanted.with else null;
    const segments = views.items(.segment);
    const slots = views.items(.slot);
    const tapes = views.items(.tape);
    const dirty = views.items(.dirty);
    const mounted = views.items(.children);
    const nodes = tape.nodes.slice();
    const clips = tape.clips.items;
    const kept = &core.scene.mounted;
    // A view with a level is a context too, and `isAfterContext` knows none of them
    // before all are noted.
    var first_level: u32 = std.math.maxInt(u32);
    if (kept.has_levels) {
        covering.forgetContexts(scratch);
        for (mounted[row].items) |child| if (kept.views.items[segments[child]].level != null) {
            first_level = @min(first_level, slots[child]);
        };
    }
    defer if (kept.has_levels) covering.forgetContexts(scratch);
    // Most views are declared in order and beside each other, in one clip.
    var is_ordered = true;
    var last: u32 = 0;
    var next_clip: usize = 0;
    var around: u32 = 0;
    var clip_around: u32 = 0;
    var is_tight = true;
    for (mounted[row].items) |child| {
        const segment = segments[child];
        const view = &kept.views.items[segment];
        // The next `askAround` knows it from this, for one that painted before a view
        // had a level.
        if (first_level != std.math.maxInt(u32)) view.is_positioned = position.isRootPositioned(&tapes[child]);
        const is_stacked = view.level != null or (first_level != std.math.maxInt(u32) and view.is_positioned);
        if (view.reach == .inside and !is_stacked) continue;
        defer is_tight = is_tight and view.reach == .inside and !is_stacked;
        const slot = slots[child];
        if (slot >= nodes.len) continue;
        const rect = nodes.items(.rect)[slot];
        const origin = scene.originIn(nodes, slot);
        const room: Rect = .{ .x = rect.x - origin.x, .y = rect.y - origin.y, .w = rect.w, .h = rect.h };
        const inner = &tapes[child];
        const bounds = core.scene.segments.items[segment].bounds;
        const is_alone = view.reach == .unknown and mounted[child].items.len == 0 and !dirty[child].layout and isAlone(core, inner, segment);
        if (is_alone and covering.isNear(withoutInk(inner, bounds, overhang), room)) {
            view.reach = .inside;
            if (!is_stacked) continue;
        }
        if (slot < last) {
            is_ordered = false;
            next_clip = std.sort.lowerBound(Tape.Clip, clips, slot, covering.orderNode(Tape.Clip));
        }
        last = slot;
        while (next_clip < clips.len and clips[next_clip].node < slot) next_clip += 1;
        const cuts_itself = slot != 0 and next_clip < clips.len and clips[next_clip].node == slot and clips[next_clip].edge.isPlain();
        if (nodes.items(.parent)[slot] != around) {
            around = nodes.items(.parent)[slot];
            clip_around = clipAround(tape, around);
        }
        const clip = if (cuts_itself) slot else clip_around;
        if (!is_stacked) {
            // A clip cuts its own view, and leaves nothing of one for the elements past it.
            if (cuts_itself) continue;
            if ((wanted != .whole or clip != 0) and slot < first_level and !covering.isAfterContext(tape, clip, slot, with)) continue;
        }
        if (view.reach == .unknown) {
            const extent = if (is_alone and isPlain(core, inner, segment)) Slot.Extent.ofRect(bounds) else try measure(core, child, segment, room, overhang);
            view.reach = if (extent == null) .inside else .past;
            if (extent) |past| view.extent = past else if (!is_stacked) continue;
        }
        try noted.append(scratch.gpa, .{
            .node = slot,
            .clip = clip,
            .extent = if (view.reach == .past) view.extent.from(origin) else .nothing,
            .level = view.level,
            .is_positioned = is_stacked and view.level == null,
        });
    }
    kept.views.items[segments[row]].is_tight = is_tight;
    // The children of a view may be in any order.
    if (!is_ordered) std.mem.sort(Slot, noted.items, {}, isBefore);
    const before = scratch.last_passed_slots.items;
    if (noted.items.len == before.len) {
        for (noted.items, before) |now, was| {
            if (was.node != now.node or was.clip != now.clip or !std.meta.eql(was.level, now.level) or was.is_positioned != now.is_positioned or !was.extent.eql(now.extent)) break;
        } else return;
    }
    const news = &kept.views.items[segments[row]].news;
    if (kept.has_levels and !haveSameLevels(noted.items, before)) news.* = .levels else if (news.* == .none) news.* = .extents;
}

/// Whether the same slots of `a` and `b` are stacked, and each at the same level.
fn haveSameLevels(a: []const Slot, b: []const Slot) bool {
    var at: usize = 0;
    for (a) |*slot| {
        if (!slot.isStacked()) continue;
        while (at < b.len and !b[at].isStacked()) at += 1;
        if (at == b.len or b[at].node != slot.node or !std.meta.eql(b[at].level, slot.level)) return false;
        at += 1;
    }
    return for (b[at..]) |*slot| {
        if (slot.isStacked()) break false;
    } else true;
}

/// The innermost element that cuts what is in it, of element `node` of `tape` and
/// those around it, or 0 where none does.
fn clipAround(tape: *const Tape, node: u32) u32 {
    if (tape.clips.items.len == 0) return 0;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (at != 0 and !cuts(tape, at)) at = parents[at];
    return at;
}

/// Whether element `node` of `tape` cuts what is in it.
fn cuts(tape: *const Tape, node: u32) bool {
    const clip = tape.clipOf(node) orelse return false;
    return tape.clips.items[clip].edge.isPlain();
}

fn isBefore(_: void, a: Slot, b: Slot) bool {
    return a.node < b.node;
}
