//! View transitions (css-view-transitions-1) for one window: a body marks a
//! change of its view as one to transition with `Ui.startViewTransition`,
//! and zui shows the change as the tree of pseudo-elements the
//! specification lays over the page, with its cross-fade and its move, or
//! with what the sheet's rules for those pseudo-elements give instead.
//!
//! A transition goes through three steps, each at a hook of
//! `Window.updateScene`:
//!
//! - Before the bodies run, `markOld` and `captureOld` keep the state they
//!   are about to change. Each named element is painted between the marks
//!   of an effect group, and the records between the marks, with every
//!   record outside them for the root, are copied into the transition's own
//!   segment of the scene.
//! - After the bodies ran and layout placed what they declared, `mark`
//!   puts the same marks around the elements that have names now.
//! - After each compose while the transition plays, `arrange` writes the
//!   scene's draw list again in the order of the pseudo-elements: for each
//!   name the old records, then the live items of the element that has the
//!   name now, each inside a group that shows as a `scene.Picture`.
//!
//! `step` moves the pictures on the window's clock. It changes nothing but
//! the pictures, which no record holds, so a frame of a transition runs no
//! body, lays out and paints nothing, and a renderer draws no record of
//! either state again: it stretches and fades two textures it keeps.
//!
//! A window that starts no transition pays a null test at each hook and
//! keeps a null pointer. `.audit/probes/view-transitions/README.md` has
//! the shape and what is left out.
//!
//! Modelled on `animation.zig`, which moves what a sheet animates on the
//! same clock with no body, and on `std.heap.ArenaAllocator` for what one
//! transition keeps: everything of a transition is freed at once when the
//! next starts.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("animation.zig");
const Core = @import("Window.zig");
const geometry = @import("geometry.zig");
const Rect = geometry.Rect;
const Motions = @import("css/Motions.zig");
const scenes = @import("scene.zig");
const DrawItem = scenes.DrawItem;
const Picture = scenes.Picture;
const Placement = scenes.Placement;
const Record = scenes.Record;
const style = @import("style.zig");
const tree = @import("css/tree.zig");

pub const names = @import("view_transition/names.zig");
pub const Rules = @import("view_transition/Rules.zig");

const none = std.math.maxInt(u32);

/// The name of the group that holds everything no named element holds
/// (css-view-transitions-1 §view-transition-name, the root's name in the
/// specification's own sheet).
pub const root_name = "root";

/// The duration that the specification's own sheet gives a group.
pub const default_duration: Io.Duration = .fromMilliseconds(250);

const agent_durations = [1]Motions.Item{.{ .time = default_duration }};
const agent_fills = [1]Motions.Item{.{ .fill = .both }};

/// `-ua-view-transition-fade-out` and `-ua-view-transition-fade-in` of the
/// specification's sheet.
const fade_out: style.Keyframes = .{ .name = "-ua-view-transition-fade-out", .frames = &.{.{ .offset = 1, .opacity = 0 }} };
const fade_in: style.Keyframes = .{ .name = "-ua-view-transition-fade-in", .frames = &.{.{ .offset = 0, .opacity = 0 }} };
/// The keyframes of a group, `-ua-view-transition-group-anim-` and its
/// name: from the old element's box to the new one's. Its opacity is how
/// far the group has come, which `place` reads, since the boxes are known
/// only once layout placed the new state.
const between: style.Keyframes = .{ .name = "-ua-view-transition-group-anim", .frames = &.{ .{ .offset = 0, .opacity = 0 }, .{ .offset = 1, .opacity = 1 } } };

/// The view transition of one window. A window makes it at its first
/// `Ui.startViewTransition` and keeps it, idle between two transitions.
pub const Transition = struct {
    phase: Phase = .idle,
    /// The segment of the scene that holds the old state's records and
    /// the marks of every picture. No view paints it and `compose` places
    /// it nowhere: only `arrange` names it.
    segment: u32,
    /// What the transition under way keeps, freed when the next starts.
    arena: std.heap.ArenaAllocator,
    /// When the pictures started to move, on the clock `runTimers` reads.
    started: Io.Timestamp = .zero,
    /// The elements with a name: those of the old state while it is
    /// captured, and then those of the new state.
    marks: std.ArrayList(Mark) = .empty,
    /// The root's group first, then the old state's names in the order
    /// they painted, then the names only the new state has.
    groups: std.ArrayList(Group) = .empty,
    /// The old state's records and the placements they were drawn with.
    captured: []Captured = &.{},
    old_groups: std.ArrayList(scenes.Group) = .empty,
    old_placements: std.ArrayList(Placement) = .empty,
    /// Whether the new state's elements have their marks.
    is_marked: bool = false,

    // Lists that `arrange` fills at each frame, which keep their capacity
    // from one frame and one transition to the next.
    bounds: std.ArrayList(Boundary) = .empty,
    stack: std.ArrayList(u32) = .empty,
    owned: std.ArrayList(Owned) = .empty,
    starts: std.ArrayList(u32) = .empty,
    sorted: std.ArrayList(DrawItem) = .empty,
    arranged: std.ArrayList(DrawItem) = .empty,

    pub const Phase = enum {
        idle,
        /// A body asked for a transition, and the next update captures
        /// the state before it runs any body.
        requested,
        /// The old state is kept, and the transition waits for a frame
        /// to lay out and compose the new one.
        captured,
        playing,
    };

    fn create(core: *Core) Allocator.Error!*Transition {
        const gpa = core.gpa;
        const scene = &core.scene;
        const transition = try gpa.create(Transition);
        errdefer gpa.destroy(transition);
        try scene.segments.ensureUnusedCapacity(gpa, 1);
        try scene.drawn.ensureUnusedCapacity(gpa, 1);
        transition.* = .{ .segment = @intCast(scene.segments.items.len), .arena = .init(gpa) };
        scene.segments.appendAssumeCapacity(.{});
        if (scene.drawn.items.len + 1 == scene.segments.items.len) scene.drawn.appendAssumeCapacity(.{});
        return transition;
    }

    /// Frees what the transition keeps. Its segment is the scene's.
    pub fn destroy(transition: *Transition, gpa: Allocator) void {
        transition.arena.deinit();
        transition.bounds.deinit(gpa);
        transition.stack.deinit(gpa);
        transition.owned.deinit(gpa);
        transition.starts.deinit(gpa);
        transition.sorted.deinit(gpa);
        transition.arranged.deinit(gpa);
        gpa.destroy(transition);
    }
};

/// An element with a name, and the marks that paint put around it.
const Mark = struct {
    element: tree.Element,
    name: []const u8,
    classes: []const []const u8,
    /// The filters of the element's decor while it is marked: one that
    /// changes nothing, and then the element's own. Paint opens an effect
    /// group for an element with a filter, and the group it opens for this
    /// one has these very filters, which is how `locate` knows it.
    marker: []const style.Filter,
    /// The filters the decor had, which `unmark` gives it back.
    original: []const style.Filter,
    /// Whether the marks are left out of the draw list, as they are for
    /// an element that is no effect group but for them.
    strips: bool,
    /// Its group, as an index into `Transition.groups`, or `none`.
    group: u32 = none,
    /// Where paint put the marks in the element's segment, and the
    /// generation of the segment then.
    is_located: bool = false,
    generation: u32 = 0,
    open: u32 = 0,
    close: u32 = 0,
    /// The placement of the item that held its opening mark at the last
    /// walk of the draw list, or `none` when the walk met none.
    placement: u32 = none,
};

/// The pseudo-elements of one name: `::view-transition-group()` with its
/// image pair and the pictures of the old and the new state.
const Group = struct {
    name: []const u8,
    classes: []const []const u8 = &.{},
    old: ?Side = null,
    new: ?Side = null,
    /// The animations of the group itself.
    motion: ?*const style.Animation = null,
    /// Whether the group moves from the old box to the new one, as the
    /// specification's sheet has it, with `motion` saying how far.
    moves_between: bool = false,
    /// The marks of the group that isolates the two pictures, as records
    /// of the transition's segment, when it shows both.
    pair: ?[2]u32 = null,
};

/// One picture of a group.
const Side = struct {
    /// The element's border box and what it drew, in the window.
    box: Rect,
    ink: Rect,
    picture: *Picture = undefined,
    /// The record of the transition's segment that opens the picture's
    /// group. The next one closes it.
    open: u32 = 0,
    motion: ?*const style.Animation = null,
    opacity: f32 = 1,
    is_hidden: bool = false,
    blend: Picture.Blend = .over,
    /// Whether a rule of the sheet sets `mix-blend-mode`.
    has_blend: bool = false,
    /// Whether a rule of the sheet names its animations.
    is_animated: bool = false,
    /// For the root's new side: whether its live items draw as they are,
    /// with no picture, under the old picture as it fades out.
    is_direct: bool = false,
};

/// The old records of one group, each run with the placement it was
/// drawn with.
const Captured = struct {
    records: std.ArrayList(Record) = .empty,
    chunks: std.ArrayList(Chunk) = .empty,
    /// Where the records start in the transition's segment.
    first: u32 = 0,
};

const Chunk = struct {
    first: u32,
    len: u32,
    /// An index into `Transition.old_placements`.
    placement: u32,
};

/// Where a mark stands in a segment.
const Boundary = struct {
    segment: u32,
    record: u32,
    mark: u32,
    is_open: bool,

    fn lessThan(_: void, a: Boundary, b: Boundary) bool {
        if (a.segment != b.segment) return a.segment < b.segment;
        return a.record < b.record;
    }

    fn order(key: [2]u32, bound: Boundary) std.math.Order {
        if (key[0] != bound.segment) return std.math.order(key[0], bound.segment);
        return std.math.order(key[1], bound.record);
    }
};

/// A run of records and the group that draws it.
const Owned = struct {
    group: u32,
    item: DrawItem,
};

/// Asks that the next change of the window's views show as a transition.
/// One that plays or waits ends at once, showing its new state, as
/// css-view-transitions-1 §4.2 skips a transition when another starts.
pub fn request(core: *Core) Allocator.Error!void {
    const transition = core.transition orelse made: {
        const made = try Transition.create(core);
        core.transition = made;
        break :made made;
    };
    switch (transition.phase) {
        .idle => {},
        .requested => return,
        .captured, .playing => try finish(core, transition),
    }
    transition.phase = .requested;
    core.is_stale = true;
}

/// Whether a transition waits or plays, which asks for frames.
pub fn isRunning(core: *const Core) bool {
    const transition = core.transition orelse return false;
    return transition.phase != .idle;
}

/// Moves the pictures of a transition that plays to where they are on the
/// window's clock, and ends it once every animation of it has ended. Runs
/// no body.
pub fn step(core: *Core) Allocator.Error!void {
    const transition = core.transition orelse return;
    switch (transition.phase) {
        .idle => {},
        // The update that follows goes on with it.
        .requested, .captured => core.is_stale = true,
        .playing => {
            const elapsed = transition.started.durationTo(core.scene.animations.now);
            var is_done = true;
            for (transition.groups.items) |*group| {
                if (!place(group, elapsed)) is_done = false;
            }
            if (is_done) return finish(core, transition);
            core.scene.damageAll();
            core.is_stale = true;
        },
    }
}

/// Puts marks around the named elements of the state the bodies are about
/// to change, and asks for their views to paint. `Window.updateScene`
/// paints and composes after it, and then calls `captureOld`.
pub fn markOld(core: *Core, transition: *Transition) Allocator.Error!void {
    _ = transition.arena.reset(.retain_capacity);
    transition.marks = .empty;
    transition.groups = .empty;
    transition.old_groups = .empty;
    transition.old_placements = .empty;
    transition.captured = &.{};
    transition.is_marked = false;
    try putMarks(core, transition);
}

/// Keeps what the window draws now as the old state of the transition:
/// the records of each named element, and for the root every record that
/// no named element drew.
pub fn captureOld(core: *Core, transition: *Transition) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const scene = &core.scene;
    const whole: Rect = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    try locate(core, transition);
    transition.captured = try arena.alloc(Captured, transition.marks.items.len + 1);
    @memset(transition.captured, .{});
    var sink: Copier = .{ .transition = transition, .scene = scene, .arena = arena };
    try walk(transition, scene, &sink);

    // The root's group comes first, and then each name in the order its
    // element painted.
    try transition.groups.append(arena, .{ .name = root_name, .old = .{ .box = whole, .ink = whole } });
    const captured = try arena.alloc(Captured, transition.marks.items.len + 1);
    captured[0] = transition.captured[0];
    for (sink.seen.items) |index| {
        const found = &transition.marks.items[index];
        for (transition.groups.items) |group| {
            // Two elements with one name: the transition is skipped
            // (§captured-elements), and the change shows at once.
            if (std.mem.eql(u8, group.name, found.name)) return finish(core, transition);
        }
        const side = sideOf(core, found) orelse continue;
        captured[transition.groups.items.len] = transition.captured[index + 1];
        try transition.groups.append(arena, .{ .name = found.name, .classes = found.classes, .old = side });
    }
    transition.captured = captured[0..transition.groups.items.len];
    try unmark(core, transition);
    transition.marks = .empty;
    transition.phase = .captured;
    core.is_stale = true;
}

/// Before each paint while a transition waits or plays: puts the marks
/// around the elements that have names in the new state, once the bodies
/// ran and layout placed them, and puts them again where a body or a
/// restyle since took them away.
pub fn mark(core: *Core, transition: *Transition) Allocator.Error!void {
    switch (transition.phase) {
        .idle, .requested => {},
        .captured => if (!transition.is_marked) {
            try putMarks(core, transition);
            transition.is_marked = true;
        },
        .playing => {
            if (core.stats.views_rendered != 0) return remark(core, transition);
            const tapes = core.views.items(.tape);
            for (transition.marks.items) |*found| {
                const tape = &tapes[found.element.view];
                const decor = tape.decorOf(found.element.node);
                if (decor != null and tape.decors.items[decor.?].effect.filter.ptr == found.marker.ptr) continue;
                try putMark(core, found);
            }
        },
    }
}

/// After each compose while a transition waits or plays: starts the
/// pictures once the new state is composed, and writes the scene's draw
/// list again in the order of the pseudo-elements.
pub fn arrange(core: *Core, transition: *Transition) Allocator.Error!void {
    if (transition.phase == .captured and transition.is_marked) try begin(core, transition);
    if (transition.phase != .playing) return;
    const gpa = core.gpa;
    const scene = &core.scene;
    try locate(core, transition);
    try transition.owned.ensureTotalCapacity(gpa, scene.items.items.len + 2 * transition.marks.items.len + 1);
    transition.owned.clearRetainingCapacity();
    var sink: Sorter = .{ .transition = transition };
    try walk(transition, scene, &sink);

    // The live items of each group together, in the order they were met:
    // a counting sort, after which `starts` holds where each group ends.
    const groups = transition.groups.items;
    try transition.starts.resize(gpa, groups.len);
    try transition.sorted.resize(gpa, transition.owned.items.len);
    const starts = transition.starts.items;
    const sorted = transition.sorted.items;
    @memset(starts, 0);
    for (transition.owned.items) |owned| starts[owned.group] += 1;
    var total: u32 = 0;
    for (starts) |*start| {
        const count = start.*;
        start.* = total;
        total += count;
    }
    for (transition.owned.items) |owned| {
        sorted[starts[owned.group]] = owned.item;
        starts[owned.group] += 1;
    }

    var chunks: usize = 0;
    for (transition.captured) |captured| chunks += captured.chunks.items.len;
    const arranged = &transition.arranged;
    arranged.clearRetainingCapacity();
    try arranged.ensureTotalCapacity(gpa, transition.owned.items.len + chunks + 6 * groups.len);
    try scene.placements.ensureUnusedCapacity(gpa, transition.old_placements.items.len + 1);
    const whole: u32 = @intCast(scene.placements.items.len);
    scene.placements.appendAssumeCapacity(.{ .offset = .{}, .clip = .{ .w = scene.viewport.w, .h = scene.viewport.h }, .opacity = 1 });
    const first_placement: u32 = @intCast(scene.placements.items.len);
    scene.placements.appendSliceAssumeCapacity(transition.old_placements.items);

    const segment = transition.segment;
    for (groups, 0..) |group, g| {
        const live = sorted[if (g == 0) 0 else starts[g - 1]..starts[g]];
        const is_direct = if (group.new) |new| new.is_direct else false;
        if (is_direct) arranged.appendSliceAssumeCapacity(live);
        if (group.pair) |pair| arranged.appendAssumeCapacity(.{ .segment = segment, .first = pair[0], .len = 1, .placement = whole });
        if (group.old) |old| if (!old.is_hidden) {
            arranged.appendAssumeCapacity(.{ .segment = segment, .first = old.open, .len = 1, .placement = whole });
            const captured = transition.captured[g];
            for (captured.chunks.items) |chunk| {
                arranged.appendAssumeCapacity(.{ .segment = segment, .first = captured.first + chunk.first, .len = chunk.len, .placement = first_placement + chunk.placement });
            }
            arranged.appendAssumeCapacity(.{ .segment = segment, .first = old.open + 1, .len = 1, .placement = whole });
        };
        if (group.new) |new| if (!new.is_hidden and !is_direct) {
            arranged.appendAssumeCapacity(.{ .segment = segment, .first = new.open, .len = 1, .placement = whole });
            arranged.appendSliceAssumeCapacity(live);
            arranged.appendAssumeCapacity(.{ .segment = segment, .first = new.open + 1, .len = 1, .placement = whole });
        };
        if (group.pair) |pair| arranged.appendAssumeCapacity(.{ .segment = segment, .first = pair[1], .len = 1, .placement = whole });
    }
    std.mem.swap(std.ArrayList(DrawItem), &scene.items, arranged);
    scene.damageAll();
}

/// Finds the named elements and puts a mark around each.
fn putMarks(core: *Core, transition: *Transition) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const named = try names.collect(arena, core);
    transition.marks = .empty;
    try transition.marks.ensureTotalCapacity(arena, named.len);
    try transition.stack.ensureTotalCapacity(core.gpa, named.len);
    try transition.bounds.ensureTotalCapacity(core.gpa, 2 * named.len);
    for (named) |found| {
        const made = transition.marks.addOneAssumeCapacity();
        made.* = .{ .element = found.element, .name = found.name, .classes = found.classes, .marker = &.{}, .original = &.{}, .strips = true };
        try putMark(core, made);
        const marker = try arena.alloc(style.Filter, made.original.len + 1);
        marker[0] = .{ .opacity = 1 };
        @memcpy(marker[1..], made.original);
        made.marker = marker;
        try putMark(core, made);
    }
}

/// Gives the decor of the element of `found` its marker, keeping the
/// filters the decor had, and asks for its view to paint.
fn putMark(core: *Core, found: *Mark) Allocator.Error!void {
    const tape = &core.views.items(.tape)[found.element.view];
    try animation.ensureDecor(tape, core.gpa, found.element.node);
    const decor = &tape.decors.items[tape.decorOf(found.element.node).?];
    found.strips = !decor.isGroup();
    found.original = decor.effect.filter;
    found.is_located = false;
    if (found.marker.len == 0) return;
    decor.effect.filter = found.marker;
    try animation.repaint(core, found.element.view);
}

/// Puts the marks again after a body ran while the transition plays: the
/// elements may stand at other places of their tapes. An element keeps its
/// group by its name, a name that is gone shows nothing new, and a name
/// that came shows in the root's picture.
fn remark(core: *Core, transition: *Transition) Allocator.Error!void {
    try unmark(core, transition);
    try putMarks(core, transition);
    for (transition.marks.items) |*found| {
        for (transition.groups.items[1..], 1..) |group, g| {
            if (group.new != null and std.mem.eql(u8, group.name, found.name)) found.group = @intCast(g);
        }
    }
}

/// Gives each marked decor its own filters back, and asks for its view to
/// paint without the marks.
fn unmark(core: *Core, transition: *Transition) Allocator.Error!void {
    const tapes = core.views.items(.tape);
    for (transition.marks.items) |found| {
        const tape = &tapes[found.element.view];
        const decor = tape.decorOf(found.element.node) orelse continue;
        const effect = &tape.decors.items[decor].effect;
        if (effect.filter.ptr != found.marker.ptr) continue;
        effect.filter = found.original;
        try animation.repaint(core, found.element.view);
    }
}

/// Finds where paint put the marks of each element whose segment was
/// painted since they were last found.
fn locate(core: *Core, transition: *Transition) Allocator.Error!void {
    const scene = &core.scene;
    const segments = core.views.items(.segment);
    for (transition.marks.items) |*found| {
        const index = segments[found.element.view];
        const segment = &scene.segments.items[index];
        if (found.is_located and found.generation == segment.generation) continue;
        found.generation = segment.generation;
        found.is_located = false;
        if (index >= scene.effects.items.len) continue;
        const group: u32 = for (scene.effects.items[index].groups.items, 0..) |group, g| {
            if (group.filter.ptr == found.marker.ptr) break @intCast(g);
        } else continue;
        var has_open = false;
        for (segment.records.items, 0..) |record, r| {
            const part = record.groupOf() orelse continue;
            if (part.index != group) continue;
            switch (part.part) {
                .open => {
                    found.open = @intCast(r);
                    has_open = true;
                },
                .mask => {},
                .close => {
                    found.close = @intCast(r);
                    found.is_located = has_open;
                    break;
                },
            }
        }
    }

    transition.bounds.clearRetainingCapacity();
    for (transition.marks.items, 0..) |found, m| {
        if (!found.is_located) continue;
        const segment = segments[found.element.view];
        transition.bounds.appendAssumeCapacity(.{ .segment = segment, .record = found.open, .mark = @intCast(m), .is_open = true });
        transition.bounds.appendAssumeCapacity(.{ .segment = segment, .record = found.close, .mark = @intCast(m), .is_open = false });
    }
    std.mem.sort(Boundary, transition.bounds.items, {}, Boundary.lessThan);
}

/// Walks the scene's draw list and hands `sink` each run of records with
/// the mark of the innermost named element that drew it, or `none` for the
/// root. A run that a mark stands in is cut there, and the marks
/// themselves are left out for an element that `Mark.strips` says so of.
fn walk(transition: *Transition, scene: *const scenes.Scene, sink: anytype) Allocator.Error!void {
    const bounds = transition.bounds.items;
    const marks = transition.marks.items;
    const stack = &transition.stack;
    stack.clearRetainingCapacity();
    for (marks) |*found| found.placement = none;
    for (scene.items.items) |item| {
        var cursor = item.first;
        const end = item.first + item.len;
        var b = std.sort.lowerBound(Boundary, bounds, [2]u32{ item.segment, cursor }, Boundary.order);
        while (b < bounds.len and bounds[b].segment == item.segment and bounds[b].record < end) : (b += 1) {
            const bound = bounds[b];
            const found = &marks[bound.mark];
            const owner = if (stack.items.len == 0) none else stack.items[stack.items.len - 1];
            if (bound.is_open) {
                if (bound.record > cursor) try sink.add(owner, .{ .segment = item.segment, .first = cursor, .len = bound.record - cursor, .placement = item.placement });
                // Each mark opens once, so the stack holds no more than
                // there are marks.
                stack.appendAssumeCapacity(bound.mark);
                found.placement = item.placement;
                try sink.open(bound.mark);
                cursor = bound.record + @intFromBool(found.strips);
            } else {
                // A closing mark with no opening one is an element whose
                // start the window cut away.
                const depth = std.mem.findScalarLast(u32, stack.items, bound.mark) orelse {
                    cursor = bound.record + 1;
                    continue;
                };
                const stop = bound.record + @intFromBool(!found.strips);
                if (stop > cursor) try sink.add(stack.items[stack.items.len - 1], .{ .segment = item.segment, .first = cursor, .len = stop - cursor, .placement = item.placement });
                stack.shrinkRetainingCapacity(depth);
                cursor = bound.record + 1;
            }
        }
        const owner = if (stack.items.len == 0) none else stack.items[stack.items.len - 1];
        if (end > cursor) try sink.add(owner, .{ .segment = item.segment, .first = cursor, .len = end - cursor, .placement = item.placement });
    }
}

/// The sink of `walk` that copies the old state's records.
const Copier = struct {
    transition: *Transition,
    scene: *const scenes.Scene,
    arena: Allocator,
    /// The marks in the order their elements painted.
    seen: std.ArrayList(u32) = .empty,
    /// The effect groups open in the segment being copied: each one's
    /// index there and the index of its copy.
    opened: std.ArrayList([2]u32) = .empty,

    fn open(copier: *Copier, found: u32) Allocator.Error!void {
        try copier.seen.append(copier.arena, found);
    }

    fn add(copier: *Copier, owner: u32, item: DrawItem) Allocator.Error!void {
        const transition = copier.transition;
        const arena = copier.arena;
        const captured = &transition.captured[if (owner == none) 0 else owner + 1];
        const records = copier.scene.segments.items[item.segment].records.items[item.first..][0..item.len];
        const first: u32 = @intCast(captured.records.items.len);
        try captured.records.ensureUnusedCapacity(arena, records.len);
        for (records) |record| {
            // A 3D rendering context draws from the planes of its view,
            // which the transition does not keep.
            if (record.contextIndex() != null) continue;
            var copy = record;
            if (record.groupOf()) |part| {
                const groups = copier.scene.effects.items[item.segment].groups.items;
                const index: u32 = @intCast(transition.old_groups.items.len);
                if (part.part == .open) {
                    var group = groups[part.index];
                    group.filter = try arena.dupe(style.Filter, group.filter);
                    group.backdrop_filter = try arena.dupe(style.Filter, group.backdrop_filter);
                    if (group.clip_path) |path| {
                        const kept = try arena.create(style.ClipPath);
                        kept.* = path.*;
                        if (kept.* == .polygon) kept.polygon = try arena.dupe(style.ClipPath.Point, kept.polygon);
                        group.clip_path = kept;
                    }
                    try transition.old_groups.append(arena, group);
                    try copier.opened.append(arena, .{ part.index, index });
                }
                // The group's later marks name the copy its opening made.
                const renamed = for (copier.opened.items) |pair| {
                    if (pair[0] == part.index) break pair[1];
                } else continue;
                copy.a[0] = @truncate(renamed);
                copy.a[1] = @truncate(renamed >> 16);
                if (part.part == .close) {
                    for (copier.opened.items, 0..) |pair, at| {
                        if (pair[0] == part.index) {
                            _ = copier.opened.swapRemove(at);
                            break;
                        }
                    }
                }
            }
            captured.records.appendAssumeCapacity(copy);
        }
        const len: u32 = @intCast(captured.records.items.len - first);
        if (len == 0) return;
        const placement = copier.scene.placements.items[item.placement];
        const placements = &transition.old_placements;
        if (placements.items.len == 0 or !std.meta.eql(placements.items[placements.items.len - 1], placement)) try placements.append(arena, placement);
        try captured.chunks.append(arena, .{ .first = first, .len = len, .placement = @intCast(placements.items.len - 1) });
    }
};

/// The sink of `walk` that lists the live items with their groups.
const Sorter = struct {
    transition: *Transition,

    fn open(_: *Sorter, _: u32) Allocator.Error!void {}

    fn add(sorter: *Sorter, owner: u32, item: DrawItem) Allocator.Error!void {
        const transition = sorter.transition;
        const group = if (owner == none) none else transition.marks.items[owner].group;
        transition.owned.appendAssumeCapacity(.{ .group = if (group == none) 0 else group, .item = item });
    }
};

/// Where the element of `found` stands in the window and what it drew
/// there, from the marks the last walk met, or null when it met none.
fn sideOf(core: *const Core, found: *const Mark) ?Side {
    if (!found.is_located or found.placement == none) return null;
    const scene = &core.scene;
    const placement = scene.placements.items[found.placement];
    const view = found.element.view;
    var box = core.views.items(.tape)[view].nodes.items(.rect)[found.element.node];
    box.x += placement.offset.x;
    box.y += placement.offset.y;
    var ink = scene.segments.items[core.views.items(.segment)[view]].records.items[found.open].rect;
    ink.x += placement.offset.x;
    ink.y += placement.offset.y;
    ink = scenes.intersect(ink, placement.clip);
    if (box.w <= 0 or box.h <= 0 or ink.w <= 0 or ink.h <= 0) return null;
    return .{ .box = box, .ink = ink };
}

/// Starts the pictures, once the new state is composed with its marks:
/// gives each group its new side, reads what the sheet gives each
/// pseudo-element, and writes the transition's segment.
fn begin(core: *Core, transition: *Transition) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const gpa = core.gpa;
    const scene = &core.scene;
    try locate(core, transition);
    var order: Order = .{ .arena = arena };
    try walk(transition, scene, &order);

    const whole: Rect = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    transition.groups.items[0].new = .{ .box = whole, .ink = whole };
    for (order.seen.items) |index| {
        const found = &transition.marks.items[index];
        const side = sideOf(core, found) orelse continue;
        const group = for (transition.groups.items[1..], 1..) |*group, g| {
            if (!std.mem.eql(u8, group.name, found.name)) continue;
            if (group.new != null) return finish(core, transition);
            found.group = @intCast(g);
            break group;
        } else entered: {
            found.group = @intCast(transition.groups.items.len);
            try transition.groups.append(arena, .{ .name = found.name });
            break :entered &transition.groups.items[transition.groups.items.len - 1];
        };
        group.new = side;
        group.classes = found.classes;
    }

    const rules = try Rules.collect(arena, core);
    // A user who asked for less motion sees the new state at once, unless
    // the sheet says under `prefers-reduced-motion` what a transition does
    // then.
    if (core.preferences.is_motion_reduced and !rules.has_reduced_motion) return finish(core, transition);
    const motions: ?*const Motions = if (core.styles) |styles| &styles.motions else null;
    for (transition.groups.items) |*group| {
        const has_both = group.old != null and group.new != null;
        const of_group = try rules.styleOf(arena, core, .group, group.name, group.classes, false);
        var handed: Motions.PseudoTiming = undefined;
        group.motion = try Motions.pseudoAnimations(motions, arena, of_group.winners, if (has_both) &between else null, .{ .durations = &agent_durations, .fills = &agent_fills }, &handed);
        group.moves_between = has_both and of_group.winners[@backingInt(Motions.Longhand.animation_name)] == Motions.none;
        const of_pair = try rules.styleOf(arena, core, .image_pair, group.name, group.classes, false);
        var inherited: Motions.PseudoTiming = undefined;
        _ = try Motions.pseudoAnimations(motions, arena, of_pair.winners, null, handed, &inherited);
        const sides = [_]struct { ?*Side, Rules.Which, *const style.Keyframes }{
            .{ if (group.old) |*old| old else null, .old, &fade_out },
            .{ if (group.new) |*new| new else null, .new, &fade_in },
        };
        for (sides) |each| {
            const side = each[0] orelse continue;
            const styled = try rules.styleOf(arena, core, each[1], group.name, group.classes, !has_both);
            var unused: Motions.PseudoTiming = undefined;
            side.motion = try Motions.pseudoAnimations(motions, arena, styled.winners, each[2], inherited, &unused);
            side.opacity = styled.opacity;
            side.is_hidden = styled.is_hidden or of_pair.is_hidden or of_group.is_hidden;
            side.blend = styled.blend orelse .over;
            side.has_blend = styled.blend != null;
            side.is_animated = styled.winners[@backingInt(Motions.Longhand.animation_name)] != Motions.none;
            side.picture = try arena.create(Picture);
        }
        // The pictures of a pair add up, so that a cross-fade of two
        // opaque pictures stays opaque (`mix-blend-mode: plus-lighter` of
        // the specification's sheet).
        if (has_both and !group.old.?.is_hidden and !group.new.?.is_hidden) {
            const old = &group.old.?;
            const new = &group.new.?;
            // The root's pictures are as large as the window. Where the
            // sheet leaves them their cross-fade, the new state draws as
            // it is and the old picture fades out over it, which shows
            // the same pixels wherever the window is opaque and keeps one
            // texture of the window's size and not three.
            if (group == &transition.groups.items[0] and group.moves_between and !old.is_animated and !new.is_animated and !old.has_blend and !new.has_blend and old.opacity == 1 and new.opacity == 1) {
                new.is_direct = true;
                continue;
            }
            if (!old.has_blend) old.blend = .add;
            if (!new.has_blend) new.blend = .add;
        }
    }

    // The segment: the old state's effect groups under their old indices,
    // then for each group its pictures and its old records.
    if (scene.effects.items.len <= transition.segment) try scene.effects.appendNTimes(gpa, .{}, transition.segment + 1 - scene.effects.items.len);
    const effects = &scene.effects.items[transition.segment].groups;
    const records = &scene.segments.items[transition.segment].records;
    effects.clearRetainingCapacity();
    records.clearRetainingCapacity();
    try effects.appendSlice(gpa, transition.old_groups.items);
    var total: Io.Duration = .zero;
    for (transition.groups.items, 0..) |*group, g| {
        if (g < transition.captured.len) {
            const captured = &transition.captured[g];
            captured.first = @intCast(records.items.len);
            try records.appendSlice(gpa, captured.records.items);
        }
        var hull: ?Rect = null;
        const sides = [_]?*Side{ if (group.old) |*old| old else null, if (group.new) |*new| new else null };
        for (sides) |maybe| {
            const side = maybe orelse continue;
            side.picture.* = .{ .from = side.ink, .to = side.ink };
            side.open = try scenes.appendPicture(scene, gpa, transition.segment, side.picture);
            total = longer(total, endOf(side.motion));
        }
        total = longer(total, endOf(group.motion));
        if (group.old == null or group.new == null or group.old.?.is_hidden or group.new.?.is_hidden or group.new.?.is_direct) continue;
        // The group that isolates the pair is as large as the pictures
        // reach while they play, which sixteen samples find closely.
        const end = longer(endOf(group.motion), longer(endOf(group.old.?.motion), endOf(group.new.?.motion)));
        for (0..17) |sample| {
            _ = place(group, .fromNanoseconds(@divTrunc(end.toNanoseconds() * @as(i96, @intCast(sample)), 16)));
            for (sides) |side| hull = if (hull) |reach| union2(reach, side.?.picture.to) else side.?.picture.to;
        }
        const reach = scenes.intersect(grown(hull.?), whole);
        try effects.append(gpa, .{ .box = reach, .radii = .{} });
        try records.ensureUnusedCapacity(gpa, 2);
        group.pair = .{ @intCast(records.items.len), @intCast(records.items.len + 1) };
        records.appendAssumeCapacity(.group(@intCast(effects.items.len - 1), reach, .open));
        records.appendAssumeCapacity(.group(@intCast(effects.items.len - 1), reach, .close));
    }
    scene.segments.items[transition.segment].generation +%= 1;
    transition.started = scene.animations.now;
    transition.phase = .playing;
    for (transition.groups.items) |*group| _ = place(group, .zero);
}

/// The sink of `walk` that only lists the marks in the order their
/// elements painted.
const Order = struct {
    arena: Allocator,
    seen: std.ArrayList(u32) = .empty,

    fn open(order: *Order, found: u32) Allocator.Error!void {
        try order.seen.append(order.arena, found);
    }

    fn add(_: *Order, _: u32, _: DrawItem) Allocator.Error!void {}
};

/// When the last animation from `list` on ends, for one that ends.
fn endOf(list: ?*const style.Animation) Io.Duration {
    var end: Io.Duration = .zero;
    var at: ?*const style.Animation = list;
    while (at) |item| : (at = item.next) {
        const count: f64 = if (std.math.isFinite(item.iterations)) item.iterations else 1;
        const active: i96 = @intFromFloat(@as(f64, @floatFromInt(item.duration.toNanoseconds())) * count);
        end = longer(end, .fromNanoseconds(item.delay.toNanoseconds() + active));
    }
    return end;
}

fn longer(a: Io.Duration, b: Io.Duration) Io.Duration {
    return if (a.toNanoseconds() < b.toNanoseconds()) b else a;
}

fn union2(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

/// `rect` with a pixel more on every side, for the half pixels that a
/// stretched picture reaches past its edge.
fn grown(rect: Rect) Rect {
    return .{ .x = rect.x - 1, .y = rect.y - 1, .w = rect.w + 2, .h = rect.h + 2 };
}

/// Puts the pictures of `group` where they are `elapsed` after the
/// transition started, and returns whether every animation of the group
/// has ended by then.
///
/// The group's box goes from the old element's border box to the new
/// one's, or stands at the one it has. Each picture is as wide as the
/// group and keeps its own shape, as the specification's sheet sizes it
/// (`inline-size: 100%; block-size: auto`), and shows what its element
/// drew, which may reach past the border box.
fn place(group: *Group, elapsed: Io.Duration) bool {
    const old_box: Rect = if (group.old) |old| old.box else group.new.?.box;
    const new_box: Rect = if (group.new) |new| new.box else old_box;
    const moved = animation.samplePseudo(group.motion, elapsed, .{}, .{ .w = new_box.w, .h = new_box.h });
    var box = new_box;
    if (group.moves_between) {
        const t = moved.opacity;
        box = .{
            .x = old_box.x + (new_box.x - old_box.x) * t,
            .y = old_box.y + (new_box.y - old_box.y) * t,
            .w = old_box.w + (new_box.w - old_box.w) * t,
            .h = old_box.h + (new_box.h - old_box.h) * t,
        };
    } else {
        box = transformed(box, moved);
    }
    var is_done = animation.isPseudoDone(group.motion, elapsed);
    const sides = [_]?*Side{ if (group.old) |*old| old else null, if (group.new) |*new| new else null };
    for (sides) |maybe| {
        const side = maybe orelse continue;
        const natural = side.box;
        const fitted: Rect = .{ .x = box.x, .y = box.y, .w = box.w, .h = box.w * natural.h / natural.w };
        const values = animation.samplePseudo(side.motion, elapsed, .{ .opacity = side.opacity }, .{ .w = fitted.w, .h = fitted.h });
        const shown = transformed(fitted, values);
        const sx = shown.w / natural.w;
        const sy = shown.h / natural.h;
        side.picture.* = .{
            .from = side.ink,
            .to = .{
                .x = shown.x + (side.ink.x - natural.x) * sx,
                .y = shown.y + (side.ink.y - natural.y) * sy,
                .w = side.ink.w * sx,
                .h = side.ink.h * sy,
            },
            .opacity = std.math.clamp(values.opacity, 0, 1),
            .blend = side.blend,
        };
        if (!animation.isPseudoDone(side.motion, elapsed)) is_done = false;
    }
    return is_done;
}

/// `box` with the size, the scale about its center and the translation
/// that `values` give a pseudo-element.
fn transformed(box: Rect, values: animation.PseudoValues) Rect {
    const w = (values.width orelse box.w) * values.scale.x;
    const h = (values.height orelse box.h) * values.scale.y;
    return .{
        .x = box.x + (box.w - w) / 2 + values.translate.x,
        .y = box.y + (box.h - h) / 2 + values.translate.y,
        .w = w,
        .h = h,
    };
}

/// Ends the transition: takes the marks away, empties its segment, and
/// asks for a frame, which draws the window's own draw list again.
fn finish(core: *Core, transition: *Transition) Allocator.Error!void {
    try unmark(core, transition);
    const scene = &core.scene;
    const segment = &scene.segments.items[transition.segment];
    segment.records.clearRetainingCapacity();
    segment.generation +%= 1;
    if (transition.segment < scene.effects.items.len) scene.effects.items[transition.segment].groups.clearRetainingCapacity();
    transition.marks = .empty;
    transition.groups = .empty;
    transition.captured = &.{};
    transition.phase = .idle;
    scene.damageAll();
    core.is_stale = true;
}

test {
    _ = @import("view_transition/window_test.zig");
}
