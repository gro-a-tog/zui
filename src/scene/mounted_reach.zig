//! What each mounted view draws past its slot, which `covering` orders among the
//! elements of the view around it. A view paints after the view around it, so that
//! one paints once more where a view in it now draws over an element with a transform
//! or an effect, or under one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../Window.zig");
const covering = @import("covering.zig");
const scene = @import("../scene.zig");
const Rect = @import("../geometry.zig").Rect;
const Slot = covering.Slot;
const Tape = @import("../Tape.zig");

/// What `settle` keeps from one frame to the next.
pub const Kept = struct {
    /// Whether the order of some view ever went by what the views in it draw.
    is_used: bool = false,
    /// By the index of its segment.
    views: std.ArrayList(View) = .empty,
    /// The rows of the views to look at again.
    asked: std.ArrayList(u32) = .empty,

    const View = struct {
        /// What it draws, where that is `past` its slot.
        extent: Slot.Extent = .nothing,
        /// Where it draws, which is known only while the order of a view around it
        /// goes by that.
        reach: enum { unknown, inside, past } = .unknown,
        /// Whether `asked` has it.
        is_asked: bool = false,
        /// Whether its tape has other slots noted than when it was last ordered.
        has_news: bool = false,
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
    for (core.repaint.items) |row| try ask(core, row);
    while (kept.asked.pop()) |row| {
        const segment = core.columns.items(.segment)[row];
        kept.views.items[segment].is_asked = false;
        try noteSlots(core, row, .own, overhang);
        const view = &kept.views.items[segment];
        if (!view.has_news) continue;
        view.has_news = false;
        const tape = &core.columns.items(.tape)[row];
        if (tape.layout_scratch.?.awaits_views and try covering.isAnyOver(&core.scene, core.gpa, tape, segment)) {
            try core.scene.hiding.changed.append(core.gpa, row);
        }
    }
}

/// Has the next `settle` look at view `row`, which has painted, and at each view
/// around it whose order goes by what it draws.
pub fn ask(core: *Core, row: u32) Allocator.Error!void {
    const views = core.columns;
    try ready(core);
    const painted = &views.items(.tape)[row];
    if (painted.layout_scratch) |scratch| covering.forgetContexts(scratch);
    if (views.items(.children)[row].items.len != 0 and goesByViews(painted)) try list(core, row);
    var at = row;
    while (at != Core.root) {
        core.scene.mounted.views.items[views.items(.segment)[at]].reach = .unknown;
        const slot = views.items(.slot)[at];
        at = views.items(.parent)[at];
        const tape = &views.items(.tape)[at];
        if (slot >= tape.nodes.len) return;
        const clip = clipAround(tape, slot);
        const is_asked = core.scene.mounted.views.items[views.items(.segment)[at]].is_asked;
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
    return scratch.awaits_views or scratch.passed_slots.items.len != 0;
}

/// `covering.mayReorder` for element `node` of view `row`, also over what the views
/// in it draw.
pub noinline fn mayReorder(core: *Core, row: u32, node: u32) bool {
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
    covering.forgetContexts(scratch);
    defer covering.forgetContexts(scratch);
    noteSlots(core, row, .{ .with = node }, 0) catch return true;
    if (covering.mayReorder(&core.scene, tape, segment, node)) return true;
    core.scene.mounted.is_used = true;
    scratch.awaits_views = true;
    return false;
}

/// Makes room for every view of the window.
fn ready(core: *Core) Allocator.Error!void {
    const kept = &core.scene.mounted;
    const missing = core.scene.segments.items.len - kept.views.items.len;
    if (missing != 0) try kept.views.appendNTimes(core.gpa, .{}, missing);
}

/// What view `row`, whose segment is `segment`, draws, in its own pixels, or null
/// where that is inside its slot.
fn extentOf(core: *Core, row: u32, segment: u32, overhang: f32) Allocator.Error!?Slot.Extent {
    const view = &core.scene.mounted.views.items[segment];
    if (view.reach == .unknown) {
        if (core.columns.items(.children)[row].items.len != 0) try noteSlots(core, row, .whole, overhang);
        view.extent = measure(core, row, segment, overhang);
        view.reach = if (view.extent.eql(.nothing)) .inside else .past;
    }
    return if (view.reach == .past) view.extent else null;
}

fn measure(core: *const Core, row: u32, segment: u32, overhang: f32) Slot.Extent {
    const views = core.columns;
    const tape = &views.items(.tape)[row];
    const around = &views.items(.tape)[views.items(.parent)[row]];
    const slot = views.items(.slot)[row];
    // One that waits for its layout paints in this frame.
    if (views.items(.dirty)[row].layout or tape.nodes.len == 0) return .nothing;
    var room = around.nodes.items(.rect)[slot];
    const origin = scene.slotOrigin(around, slot);
    room.x -= origin.x;
    room.y -= origin.y;
    // Its planes, and the views in it, draw apart from the bounds of its records.
    const spatial = core.scene.spatial.items;
    const has_planes = segment < spatial.len and spatial[segment].gpa != null;
    if (!has_planes and (tape.layout_scratch == null or tape.layout_scratch.?.passed_slots.items.len == 0)) {
        const past: f32 = if (tape.texts.items.len != 0) overhang else 0;
        const bounds = core.scene.segments.items[segment].bounds;
        const inner: Rect = .{ .x = bounds.x + past, .y = bounds.y + past, .w = bounds.w - 2 * past, .h = bounds.h - 2 * past };
        if (covering.isNear(inner, room)) return .nothing;
    }
    const extent = covering.extentOf(&core.scene, tape, segment);
    return if (extent.isInside(room)) .nothing else extent;
}

/// Notes in the tape of view `row` the `wanted` slots whose views draw past them, and
/// says so in `View.has_news` where those are others than before.
fn noteSlots(core: *Core, row: u32, wanted: Wanted, overhang: f32) Allocator.Error!void {
    const views = core.columns;
    const tape = &views.items(.tape)[row];
    try tape.ensureLayoutScratch(core.gpa);
    const scratch = tape.layout_scratch.?;
    std.mem.swap(std.ArrayList(Slot), &scratch.passed_slots, &scratch.last_passed_slots);
    const noted = &scratch.passed_slots;
    noted.clearRetainingCapacity();
    const with = if (wanted == .with) wanted.with else null;
    const first = covering.firstContext(tape, with);
    const segments = views.items(.segment);
    const slots = views.items(.slot);
    for (views.items(.children)[row].items) |child| {
        if (core.scene.mounted.views.items[segments[child]].reach == .inside) continue;
        const slot = slots[child];
        if (slot >= tape.nodes.len or (slot < first and wanted != .whole)) continue;
        const clip = clipAround(tape, slot);
        if (clip != 0) {
            // It cuts its own view, or leaves nothing of one for the elements past it.
            if (clip == slot or slot < first or !covering.isAfterContext(tape, clip, slot, with)) continue;
        }
        const extent = try extentOf(core, child, segments[child], overhang) orelse continue;
        try noted.append(scratch.gpa, .{ .node = slot, .clip = clip, .extent = extent.from(scene.slotOrigin(tape, slot)) });
    }
    // The children of a view are in no order.
    if (noted.items.len > 1) std.mem.sort(Slot, noted.items, {}, isBefore);
    if (noted.items.len == scratch.last_passed_slots.items.len) {
        for (noted.items, scratch.last_passed_slots.items) |now, before| {
            if (before.node != now.node or before.clip != now.clip or !before.extent.eql(now.extent)) break;
        } else return;
    }
    core.scene.mounted.views.items[views.items(.segment)[row]].has_news = true;
}

/// The innermost element that cuts what is in it, of element `node` of `tape` and
/// those around it, or 0 where none does.
fn clipAround(tape: *const Tape, node: u32) u32 {
    const clips = tape.clips.items;
    if (clips.len == 0) return 0;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (at != 0) : (at = parents[at]) {
        if (tape.clipOf(at)) |clip| if (clips[clip].edge.isPlain()) return at;
    }
    return 0;
}

fn isBefore(_: void, a: Slot, b: Slot) bool {
    return a.node < b.node;
}
