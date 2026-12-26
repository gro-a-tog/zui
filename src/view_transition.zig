//! View transitions (css-view-transitions-1) for one window. A body marks a
//! change of its view with `Ui.startViewTransition`, and zui shows it as the
//! specification's tree of pseudo-elements, with its cross-fade and move or
//! what the sheet's rules give. A transition takes three frames to start, and
//! after that a frame of it runs no body and lays out and paints nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("animation.zig");
const contour = @import("scene/contour.zig");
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
const Tape = @import("Tape.zig");
const timer = @import("timer.zig");
const tree = @import("css/tree.zig");
const Ui = @import("Ui.zig");
const view = @import("view.zig");

pub const names = @import("view_transition/names.zig");
pub const Rules = @import("view_transition/Rules.zig");

const none = std.math.maxInt(u32);

/// The name of the group that holds everything no named element holds
/// (css-view-transitions-1 §view-transition-name, the root's name in the
/// specification's own sheet).
pub const root_name = "root";

/// The duration that the specification's own sheet gives a group.
pub const default_duration: Io.Duration = .fromMilliseconds(250);

/// The window's own frame timer that runs `step`.
pub const timer_id: Tape.Id = .named("view transition");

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
    /// The segment of the scene that holds the records of both states and
    /// the marks of every picture. No view paints it. While a transition
    /// shows, it is the last child of the root view's segment.
    segment: u32,
    /// What the transition under way keeps, freed when the next starts.
    arena: std.heap.ArenaAllocator,
    /// The records of the new state, freed whenever they are copied again.
    fresh: std.heap.ArenaAllocator,
    /// The function that renders the window's root view, while `holdRoot`
    /// stands in its place.
    renderRootFn: ?*const RenderRoot = null,
    /// What the sheet gives the pseudo-elements.
    rules: Rules = .{},
    /// When the pictures started to move, on the clock `runTimers` reads.
    started: Io.Timestamp = .zero,
    /// The size of the window when the old state was kept. A window that
    /// changes its size ends the transition (§skip-the-view-transition).
    viewport: geometry.Size = .{},
    /// What `stampOf` made of the scene when the new state was last
    /// copied.
    stamp: u64 = 0,
    /// The elements with a name: those of the old state while it is
    /// captured, and then those of the new state.
    marks: std.ArrayList(Mark) = .empty,
    /// The root's group first, then the old state's names in the order
    /// they painted, then the names only the new state has.
    groups: std.ArrayList(Group) = .empty,
    /// The old state's records, by group.
    old: []Captured = &.{},
    /// The new state's records: the root's first, and then those of each
    /// mark, by its index.
    new: []Captured = &.{},
    /// The effect groups that the copied records name.
    old_groups: std.ArrayList(Kept) = .empty,
    new_groups: std.ArrayList(Kept) = .empty,

    // Lists that a walk fills, which keep their capacity from one
    // transition to the next.
    bounds: std.ArrayList(Boundary) = .empty,
    stack: std.ArrayList(u32) = .empty,

    pub const Phase = enum {
        idle,
        /// A body asked for a transition. No body renders, and the next
        /// paint marks the named elements.
        requested,
        /// The marks are painted, and the next render keeps the old state
        /// before it runs the bodies.
        marking,
        /// The old state is kept and the bodies ran. The paint that
        /// follows marks the named elements of the new state.
        captured,
        /// The window shows the pictures of the old state over the new
        /// one, and the next `step` starts them.
        held,
        playing,
    };

    fn create(core: *Core) Allocator.Error!*Transition {
        const gpa = core.gpa;
        const scene = &core.scene;
        const transition = try gpa.create(Transition);
        errdefer gpa.destroy(transition);
        try scene.segments.ensureUnusedCapacity(gpa, 1);
        try scene.drawn.ensureUnusedCapacity(gpa, 1);
        transition.* = .{ .segment = @intCast(scene.segments.items.len), .arena = .init(gpa), .fresh = .init(gpa) };
        scene.segments.appendAssumeCapacity(.{});
        if (scene.drawn.items.len + 1 == scene.segments.items.len) scene.drawn.appendAssumeCapacity(.{});
        return transition;
    }

    /// Frees what the transition keeps. Its segment is the scene's.
    pub fn destroy(transition: *Transition, gpa: Allocator) void {
        transition.arena.deinit();
        transition.fresh.deinit();
        transition.bounds.deinit(gpa);
        transition.stack.deinit(gpa);
        gpa.destroy(transition);
    }
};

const RenderRoot = fn (header: *align(view.max_align) view.Header, ui: *Ui) Allocator.Error!void;

/// An element with a name, and the marks that paint put around it.
const Mark = struct {
    element: tree.Element,
    name: []const u8,
    classes: []const []const u8,
    /// The filters of the element's decor while it is marked: one that
    /// changes nothing, or one that hides the element, and then the
    /// element's own. Paint opens an effect group for an element with a
    /// filter, and the group it opens for this one has these very filters,
    /// which is how `locate` knows it.
    marker: []const style.Filter,
    /// The filters the decor had, which `unmark` gives it back.
    original: []const style.Filter,
    /// Whether the element is an effect group but for its marker.
    is_group: bool = false,
    /// Whether a copy leaves the marks out: the element is no effect group
    /// but for them, and does not fade.
    strips: bool = true,
    /// Whether it is an element at the top of the root view that has no
    /// name, marked so that the root's own records hide while a picture
    /// shows them.
    is_root: bool = false,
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
    /// Where the new state's records are in `Transition.new`, or `none`
    /// while none are copied.
    new_slot: u32 = none,
    /// The animations of the group itself.
    motion: ?*const style.Animation = null,
    /// Whether the group moves from the old box to the new one, as the
    /// specification's sheet has it, with `motion` saying how far.
    moves_between: bool = false,
    /// The box of the group that isolates the two pictures, when the
    /// group shows both: as large as they reach while they play.
    reach: ?Rect = null,
};

/// One picture of a group.
const Side = struct {
    /// The element's border box and what it drew, in the window.
    box: Rect,
    ink: Rect,
    picture: *Picture,
    motion: ?*const style.Animation = null,
    opacity: f32 = 1,
    is_hidden: bool = false,
    blend: Picture.Blend = .over,
    /// Whether a rule of the sheet sets `mix-blend-mode`.
    has_blend: bool = false,
    /// Whether a rule of the sheet names its animations.
    is_animated: bool = false,
    /// For the root's new side: whether the window's own records draw as
    /// they are, with no picture, under the old picture as it fades out.
    is_direct: bool = false,
};

/// The records of one picture, each run with the placement it was drawn
/// with.
const Captured = struct {
    chunks: std.ArrayList(Chunk) = .empty,
    /// How many records the chunks hold, and how many chunks fade.
    records: u32 = 0,
    faded: u32 = 0,
    /// How many curves cut the chunks, each counted once for each chunk.
    curves: u32 = 0,
};

const Chunk = struct {
    records: []const Record,
    placement: Placement,
    /// The curves that cut the records, the innermost one first.
    curves: []const Curve = &.{},
    /// The opacity of the placement as a filter, for a run that the
    /// elements around its view fade, and nothing for any other.
    fade: []const style.Filter = &.{},
};

/// A curve that cuts copied records, in window coordinates, with the edge it
/// cuts by when that is no padding edge.
const Curve = struct {
    record: Record,
    shape: contour.Shape = undefined,
    points: []const [2]f32 = &.{},
    is_traced: bool = false,
};

/// An effect group that copied records name. In a type of its own, so
/// that a list of them is no list the scene's paint grows.
const Kept = struct {
    group: scenes.Group,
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

/// Asks that the next change of the window's views show as a transition.
/// One that plays ends at once, showing its new state, as
/// css-view-transitions-1 §4.2 skips a transition when another starts. One
/// that still waits for its old state takes this change in with its own.
///
/// A user who asked for less motion sees the new state at once, unless the
/// sheet says under `prefers-reduced-motion` what a transition does then.
pub fn request(core: *Core) Allocator.Error!void {
    const transition = core.transition orelse made: {
        const made = try Transition.create(core);
        core.transition = made;
        break :made made;
    };
    switch (transition.phase) {
        .idle => {},
        .requested, .marking => return,
        .captured, .held, .playing => try finish(core, transition),
    }
    _ = transition.arena.reset(.retain_capacity);
    transition.marks = .empty;
    transition.groups = .empty;
    transition.old_groups = .empty;
    transition.old = &.{};
    transition.rules = try Rules.collect(transition.arena.allocator(), core);
    if (core.preferences.is_motion_reduced and !transition.rules.has_reduced_motion) return;
    transition.renderRootFn = core.renderRootFn;
    core.renderRootFn = holdRoot;
    core.after_paint.has_transition = true;
    transition.phase = .requested;
    core.is_stale = true;
}

/// Stands in for the function that renders the window's root view from
/// `request` on: runs no body to render until the marks of the old state
/// are painted, then keeps the old state, gives the window its function
/// back and runs it. A body that runs for an event runs as ever.
fn holdRoot(header: *align(view.max_align) view.Header, ui: *Ui) Allocator.Error!void {
    const core = ui.core;
    const transition = core.transition.?;
    const render_root = transition.renderRootFn.?;
    if (ui.mode == .event) return render_root(header, ui);
    if (transition.phase != .marking) return;
    try captureOld(core, transition);
    release(core, transition);
    return render_root(header, ui);
}

/// Gives the window the function that renders its root view back.
fn release(core: *Core, transition: *Transition) void {
    const render_root = transition.renderRootFn orelse return;
    core.renderRootFn = render_root;
    transition.renderRootFn = null;
}

/// After each paint of a window whose transition is under way, before the
/// scene is composed: marks the named elements of the state that was just
/// painted, asks for the frame timer that runs `step`, and puts the marks
/// again where a body or a restyle took them away. Returns whether a mark
/// changed, which asks `Window.finishPaint` to paint once more.
pub fn afterPaint(core: *Core) Allocator.Error!bool {
    const transition = core.transition.?;
    switch (transition.phase) {
        .idle => {
            core.after_paint.has_transition = false;
            return false;
        },
        .requested => {
            try putMarks(core, transition, .old);
            transition.phase = .marking;
            return true;
        },
        .marking => return false,
        .captured => {
            try styleGroup(core, transition, &transition.groups.items[0], true);
            try putMarks(core, transition, .new);
            transition.phase = .held;
            try timer.declareOwn(core, timer_id);
            return true;
        },
        .held, .playing => {
            try timer.declareOwn(core, timer_id);
            return remark(core, transition);
        },
    }
}

/// After the last paint of a frame: hangs the transition's segment under
/// the root view's as its last child, over everything the view drew. A
/// paint of the root view empties its children, so each frame asks.
pub fn attach(core: *Core) Allocator.Error!void {
    const transition = core.transition.?;
    const scene = &core.scene;
    if (scene.segments.items[transition.segment].records.items.len == 0) return;
    const top = &scene.segments.items[core.views.items(.segment)[Core.root]];
    const children = &top.children;
    const before: u32 = @intCast(top.records.items.len);
    if (children.items.len != 0 and children.items[children.items.len - 1].segment == transition.segment) {
        children.items[children.items.len - 1].before = before;
        return;
    }
    // By hand, as `refill` does and for its reason.
    if (children.capacity == children.items.len) {
        const room = try core.gpa.alloc(scenes.Segment.Child, children.capacity + 4);
        @memcpy(room[0..children.items.len], children.items);
        core.gpa.free(children.items.ptr[0..children.capacity]);
        children.items = room[0..children.items.len];
        children.capacity = room.len;
    }
    push(scenes.Segment.Child, children, .{ .segment = transition.segment, .before = before, .origin = .{} });
}

/// Takes the transition's segment out of the root view's children.
fn detach(core: *Core, transition: *const Transition) void {
    const children = &core.scene.segments.items[core.views.items(.segment)[Core.root]].children;
    var kept: usize = 0;
    for (children.items) |child| {
        if (child.segment == transition.segment) continue;
        children.items[kept] = child;
        kept += 1;
    }
    children.items.len = kept;
}

/// The window's frame timer of a transition: starts the pictures once the
/// new state is composed with its marks, moves them to where they are on
/// the window's clock, copies the new state again when it changed, and
/// ends the transition once every animation of it has ended. Runs no body.
pub fn step(core: *Core) Allocator.Error!void {
    const transition = core.transition orelse return;
    const scene = &core.scene;
    switch (transition.phase) {
        .idle, .requested, .marking, .captured => return,
        .held => try begin(core, transition),
        .playing => {
            if (scene.viewport.w != transition.viewport.w or scene.viewport.h != transition.viewport.h) return finish(core, transition);
            if (stampOf(scene, transition.segment) != transition.stamp) try snapshot(core, transition);
            const elapsed = transition.started.durationTo(scene.animations.now);
            var is_done = true;
            for (transition.groups.items) |*group| {
                if (!place(group, elapsed)) is_done = false;
            }
            if (is_done) return finish(core, transition);
        },
    }
    if (transition.phase == .idle) return;
    core.scene.damageAll();
    core.is_stale = true;
}

/// Which state `putMarks` marks: the one the bodies are about to change,
/// the one they made, or that one again after a body ran while the
/// pictures play.
const State = enum { old, new, again };

/// Finds the named elements and puts a mark around each, which asks for
/// its view to paint. The marks of the new state hide their elements,
/// which the pictures show, and so do marks around the elements at the top
/// of the root view when a picture shows the root's new state.
fn putMarks(core: *Core, transition: *Transition, state: State) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const named = try names.collect(arena, core);
    const top = &core.views.items(.tape)[Core.root];
    const ends = top.nodes.items(.end);
    const groups = transition.groups.items;
    const hides_root = state != .old and !groups[0].new.?.is_direct;
    var count = named.len;
    if (hides_root) {
        var node: u32 = 0;
        while (node < ends.len) : (node = ends[node]) count += 1;
    }
    transition.marks = .empty;
    try transition.marks.ensureTotalCapacity(arena, count);
    try transition.stack.ensureTotalCapacity(core.gpa, count);
    try transition.bounds.ensureTotalCapacity(core.gpa, 2 * count);
    for (named) |found| {
        // After a body ran while the pictures play, an element keeps its
        // group by its name, and a name that came shows with the root.
        const group: u32 = if (state != .again) none else for (groups[1..], 1..) |each, g| {
            if (each.new != null and std.mem.eql(u8, each.name, found.name)) break @intCast(g);
        } else continue;
        try addMark(core, transition, .{ .element = found.element, .name = found.name, .classes = found.classes, .marker = &.{}, .original = &.{}, .group = group }, state != .old);
    }
    if (!hides_root) return;
    var node: u32 = 0;
    while (node < ends.len) : (node = ends[node]) {
        const element: tree.Element = .{ .view = Core.root, .node = node };
        const is_named = for (transition.marks.items) |made| {
            if (std.meta.eql(made.element, element)) break true;
        } else false;
        if (is_named) continue;
        try addMark(core, transition, .{ .element = element, .name = root_name, .classes = &.{}, .marker = &.{}, .original = &.{}, .is_root = true }, true);
    }
}

/// Adds `mark` to the marks and gives its element's decor a marker.
fn addMark(core: *Core, transition: *Transition, mark: Mark, hides: bool) Allocator.Error!void {
    const made = transition.marks.addOneAssumeCapacity();
    made.* = mark;
    try putMark(core, made);
    const marker = try transition.arena.allocator().alloc(style.Filter, made.original.len + 1);
    marker[0] = .{ .opacity = if (hides) 0 else 1 };
    @memcpy(marker[1..], made.original);
    made.marker = marker;
    try putMark(core, made);
}

/// Gives the decor of the element of `found` its marker, keeping the
/// filters the decor had, and asks for its view to paint.
fn putMark(core: *Core, found: *Mark) Allocator.Error!void {
    const tape = &core.views.items(.tape)[found.element.view];
    try animation.ensureDecor(tape, core.gpa, found.element.node);
    const decor = &tape.decors.items[tape.decorOf(found.element.node).?];
    found.is_group = decor.isGroup();
    found.original = decor.effect.filter;
    found.is_located = false;
    if (found.marker.len == 0) return;
    decor.effect.filter = found.marker;
    try animation.repaint(core, found.element.view);
}

/// Puts the marks again where a frame took them away, and returns whether
/// it put any. After a body ran, the elements may stand at other places of
/// their tapes, so every mark is found again. A restyle alone may have
/// given a decor its own filters back.
fn remark(core: *Core, transition: *Transition) Allocator.Error!bool {
    if (core.stats.views_rendered != 0) {
        try unmark(core, transition);
        try putMarks(core, transition, if (transition.phase == .held) .new else .again);
        return true;
    }
    var is_put = false;
    const tapes = core.views.items(.tape);
    for (transition.marks.items) |*found| {
        const tape = &tapes[found.element.view];
        const decor = tape.decorOf(found.element.node);
        if (decor != null and tape.decors.items[decor.?].effect.filter.ptr == found.marker.ptr) continue;
        try putMark(core, found);
        is_put = true;
    }
    return is_put;
}

/// Gives each marked decor its own filters back, and asks for its view to
/// paint without the marks.
fn unmark(core: *Core, transition: *Transition) Allocator.Error!void {
    const tapes = core.views.items(.tape);
    for (transition.marks.items) |found| {
        if (found.element.view >= tapes.len) continue;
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
fn locate(core: *Core, transition: *Transition) void {
    const scene = &core.scene;
    const segments = core.views.items(.segment);
    for (transition.marks.items) |*found| {
        if (found.element.view >= segments.len) {
            found.is_located = false;
            continue;
        }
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

/// Walks the scene's draw list, as the last compose left it, and hands
/// `copier` each run of records with the mark of the innermost marked
/// element that drew it, or `none` for what no marked element drew. A run
/// that a mark stands in is cut there, and the marks themselves are left
/// out for an element that `Mark.strips` says so of. The transition's own
/// segment is passed over.
fn walk(transition: *Transition, scene: *const scenes.Scene, copier: *Copier) Allocator.Error!void {
    const bounds = transition.bounds.items;
    const marks = transition.marks.items;
    const stack = &transition.stack;
    stack.clearRetainingCapacity();
    for (marks) |*found| found.placement = none;
    for (scene.items.items) |item| {
        if (item.segment == transition.segment) continue;
        var cursor = item.first;
        const end = item.first + item.len;
        var b = std.sort.lowerBound(Boundary, bounds, [2]u32{ item.segment, cursor }, Boundary.order);
        while (b < bounds.len and bounds[b].segment == item.segment and bounds[b].record < end) : (b += 1) {
            const bound = bounds[b];
            const found = &marks[bound.mark];
            const owner = if (stack.items.len == 0) none else stack.items[stack.items.len - 1];
            if (bound.is_open) {
                const opened = scene.segments.items[item.segment].records.items[bound.record].groupOf().?;
                found.strips = !found.is_group and scene.effects.items[item.segment].groups.items[opened.index].alpha == 1;
                if (bound.record > cursor) try copier.add(owner, .{ .segment = item.segment, .first = cursor, .len = bound.record - cursor, .placement = item.placement });
                // Each mark opens once, so the stack holds no more than
                // there are marks.
                stack.appendAssumeCapacity(bound.mark);
                found.placement = item.placement;
                try copier.open(bound.mark);
                cursor = bound.record + @intFromBool(found.strips);
            } else {
                // A closing mark with no opening one is an element whose
                // start the window cut away.
                const depth = std.mem.findScalarLast(u32, stack.items, bound.mark) orelse {
                    cursor = bound.record + 1;
                    continue;
                };
                const stop = bound.record + @intFromBool(!found.strips);
                if (stop > cursor) try copier.add(stack.items[stack.items.len - 1], .{ .segment = item.segment, .first = cursor, .len = stop - cursor, .placement = item.placement });
                stack.shrinkRetainingCapacity(depth);
                cursor = bound.record + 1;
            }
        }
        const owner = if (stack.items.len == 0) none else stack.items[stack.items.len - 1];
        if (end > cursor) try copier.add(owner, .{ .segment = item.segment, .first = cursor, .len = end - cursor, .placement = item.placement });
    }
}

/// Copies the records of one state as `walk` hands them over.
const Copier = struct {
    transition: *Transition,
    scene: *const scenes.Scene,
    arena: Allocator,
    /// The root's records first, and then those of each mark, by its
    /// index.
    into: []Captured,
    /// The effect groups the copies name, which the transition's segment
    /// holds from `base` on.
    kept: *std.ArrayList(Kept),
    base: u32,
    /// Whether what no named element drew is left out, as it is while the
    /// window's own records show the root's new state.
    skips_root: bool = false,
    /// The named marks in the order their elements painted.
    seen: std.ArrayList(u32) = .empty,
    /// The effect groups open in the records being copied: each one's
    /// segment and index there, and the index of its copy.
    opened: std.ArrayList([3]u32) = .empty,

    fn open(copier: *Copier, found: u32) Allocator.Error!void {
        if (copier.transition.marks.items[found].is_root) return;
        try copier.seen.append(copier.arena, found);
    }

    fn add(copier: *Copier, owner: u32, item: DrawItem) Allocator.Error!void {
        const arena = copier.arena;
        const marks = copier.transition.marks.items;
        const slot = if (owner == none or marks[owner].is_root) 0 else owner + 1;
        if (slot == 0 and copier.skips_root) return;
        const captured = &copier.into[slot];
        const records = copier.scene.segments.items[item.segment].records.items[item.first..][0..item.len];
        const copies = try arena.alloc(Record, records.len);
        var len: u32 = 0;
        for (records) |record| {
            // A 3D rendering context draws from the planes of its view,
            // which the transition does not keep.
            if (record.contextIndex() != null) continue;
            var copy = record;
            if (record.groupOf()) |part| {
                if (part.part == .open) {
                    var group = copier.scene.effects.items[item.segment].groups.items[part.index];
                    // An element that is a group on its own account keeps
                    // its marks, with its own filters.
                    if (owner != none and group.filter.ptr == marks[owner].marker.ptr) group.filter = marks[owner].original;
                    group.filter = try arena.dupe(style.Filter, group.filter);
                    group.backdrop_filter = try arena.dupe(style.Filter, group.backdrop_filter);
                    if (group.clip_path) |*figure| figure.* = try figure.dupe(arena);
                    try copier.opened.append(arena, .{ item.segment, part.index, copier.base + @as(u32, @intCast(copier.kept.items.len)) });
                    try copier.kept.append(arena, .{ .group = group });
                }
                // The group's later marks name the copy its opening made.
                const at = for (copier.opened.items, 0..) |entry, at| {
                    if (entry[0] == item.segment and entry[1] == part.index) break at;
                } else continue;
                const renamed = copier.opened.items[at][2];
                copy.a[0] = @truncate(renamed);
                copy.a[1] = @truncate(renamed >> 16);
                if (part.part == .close) _ = copier.opened.swapRemove(at);
            }
            copies[len] = copy;
            len += 1;
        }
        if (len == 0) return;
        const placement = copier.scene.placements.items[item.placement];
        var fade: []style.Filter = &.{};
        if (placement.opacity != 1) {
            fade = try arena.alloc(style.Filter, 1);
            fade[0] = .{ .opacity = placement.opacity };
            captured.faded += 1;
        }
        const curves = if (copier.scene.extras.curves) try copier.curvesOf(item.placement) else &.{};
        try captured.chunks.append(arena, .{ .records = copies[0..len], .placement = placement, .curves = curves, .fade = fade });
        captured.records += len;
        captured.curves += @intCast(curves.len);
    }

    /// The curves that cut `placement`, the innermost one first, with a copy
    /// of each traced edge, which the next paint of its segment replaces.
    fn curvesOf(copier: *Copier, placement: u32) Allocator.Error![]const Curve {
        const scene = copier.scene;
        const arena = copier.arena;
        var curves: std.ArrayList(Curve) = .empty;
        var at = scene.placement_curves.items[placement];
        while (at != scenes.Curve.none) {
            const curve = scene.curves.items[at];
            at = curve.parent;
            if (curve.traced == scenes.Curve.none) {
                var record = curve.quad();
                record.end_color = Record.curve_mark;
                try curves.append(arena, .{ .record = record });
                continue;
            }
            const traces = &scene.contours.items[curve.traced];
            var shape = traces.shapes.items[curve.edge];
            var points: std.ArrayList([2]f32) = .empty;
            for (&shape.cuts) |*cut| {
                const line = traces.points.items[cut.first..][0..cut.len];
                cut.first = @intCast(points.items.len);
                try points.appendSlice(arena, line);
            }
            if (shape.outline) |*outline| {
                const lines = traces.points.items[outline.first..][0 .. 2 * @as(usize, outline.len)];
                outline.first = @intCast(points.items.len);
                try points.appendSlice(arena, lines);
            }
            try curves.append(arena, .{
                .record = .contour(curve.rect, 0, curve.stamp, curve.is_outside != 0),
                .shape = shape,
                .points = points.items,
                .is_traced = true,
            });
        }
        return curves.items;
    }
};

/// Where the element of `found` stands in the window and what it drew
/// there, from the marks the last walk met, or null when it met none.
/// `picture` is the picture that shows it.
fn sideOf(core: *const Core, found: *const Mark, picture: *Picture) ?Side {
    if (!found.is_located or found.placement == none) return null;
    const scene = &core.scene;
    const placement = scene.placements.items[found.placement];
    const row = found.element.view;
    var box = core.views.items(.tape)[row].nodes.items(.rect)[found.element.node];
    box.x += placement.offset.x;
    box.y += placement.offset.y;
    var ink = scene.segments.items[core.views.items(.segment)[row]].records.items[found.open].rect;
    ink.x += placement.offset.x;
    ink.y += placement.offset.y;
    ink = scenes.intersect(ink, placement.clip);
    if (box.w <= 0 or box.h <= 0 or ink.w <= 0 or ink.h <= 0) return null;
    picture.* = .{ .from = ink, .to = ink };
    return .{ .box = box, .ink = ink, .picture = picture };
}

/// Keeps what the window draws now as the old state of the transition,
/// before the bodies change it: the records of each named element, and for
/// the root every record that no named element drew. Then it takes the
/// marks away and writes the pictures of the old state, which show until
/// the new state has its own.
fn captureOld(core: *Core, transition: *Transition) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const scene = &core.scene;
    const whole: Rect = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    locate(core, transition);
    const taken = try arena.alloc(Captured, transition.marks.items.len + 1);
    @memset(taken, .{});
    var copier: Copier = .{ .transition = transition, .scene = scene, .arena = arena, .into = taken, .kept = &transition.old_groups, .base = 0 };
    try walk(transition, scene, &copier);

    // The root's group comes first, and then each name in the order its
    // element painted.
    const pictures = try arena.alloc(Picture, 2);
    pictures[0] = .{ .from = whole, .to = whole };
    pictures[1] = .{ .from = whole, .to = whole };
    try transition.groups.append(arena, .{
        .name = root_name,
        .old = .{ .box = whole, .ink = whole, .picture = &pictures[0] },
        .new = .{ .box = whole, .ink = whole, .picture = &pictures[1] },
    });
    const old = try arena.alloc(Captured, transition.marks.items.len + 1);
    old[0] = taken[0];
    for (copier.seen.items) |index| {
        const found = &transition.marks.items[index];
        for (transition.groups.items) |group| {
            // Two elements with one name: the transition is skipped
            // (§captured-elements), and the change shows at once.
            if (std.mem.eql(u8, group.name, found.name)) return finish(core, transition);
        }
        const side = sideOf(core, found, try arena.create(Picture)) orelse continue;
        old[transition.groups.items.len] = taken[index + 1];
        try transition.groups.append(arena, .{ .name = found.name, .classes = found.classes, .old = side });
    }
    transition.old = old[0..transition.groups.items.len];
    try unmark(core, transition);
    transition.marks = .empty;
    transition.new = &.{};
    transition.new_groups = .empty;
    transition.viewport = scene.viewport;
    transition.phase = .captured;
    try write(core, transition);
    // The frame goes on to its paint even when the bodies declare what
    // they declared before.
    core.is_stale = true;
}

/// Starts the pictures, once the new state is composed with its marks:
/// copies its records, gives each group its new side, reads what the sheet
/// gives each pseudo-element, and writes the transition's segment.
fn begin(core: *Core, transition: *Transition) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const scene = &core.scene;
    const seen = try copyNew(core, transition);
    for (seen) |index| {
        const found = &transition.marks.items[index];
        const side = sideOf(core, found, try arena.create(Picture)) orelse continue;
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
        group.new_slot = index + 1;
        group.classes = found.classes;
    }
    transition.groups.items[0].new_slot = 0;

    for (transition.groups.items[1..]) |*group| try styleGroup(core, transition, group, false);
    reachPairs(core, transition);
    transition.started = scene.animations.now;
    transition.phase = .playing;
    for (transition.groups.items) |*group| _ = place(group, .zero);
    try write(core, transition);
    transition.stamp = stampOf(scene, transition.segment);
}

/// Finds how large the box that isolates the pictures of each pair is.
fn reachPairs(core: *const Core, transition: *Transition) void {
    const whole: Rect = .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h };
    for (transition.groups.items) |*group| {
        group.reach = null;
        if (group.old == null or group.new == null or group.old.?.is_hidden or group.new.?.is_hidden or group.new.?.is_direct) continue;
        // The group that isolates the pair is as large as the pictures
        // reach while they play, which sixteen samples find closely.
        const end = longer(endOf(group.motion), longer(endOf(group.old.?.motion), endOf(group.new.?.motion)));
        var hull: ?Rect = null;
        for (0..17) |sample| {
            _ = place(group, .fromNanoseconds(@divTrunc(end.toNanoseconds() * @as(i96, @intCast(sample)), 16)));
            const reach = union2(group.old.?.picture.to, group.new.?.picture.to);
            hull = if (hull) |so_far| union2(so_far, reach) else reach;
        }
        group.reach = scenes.intersect(grown(hull.?), whole);
    }
}

/// Reads again what the sheet gives the pseudo-elements, once the window
/// took another one. A transition ends where the root's new state would now
/// show as a picture that was not taken, or no longer as one.
pub fn restyle(core: *Core) Allocator.Error!void {
    const transition = core.transition orelse return;
    if (transition.phase == .idle) return;
    transition.rules = try Rules.collect(transition.arena.allocator(), core);
    if (transition.phase != .held and transition.phase != .playing) return;
    const groups = transition.groups.items;
    const was_direct = groups[0].new.?.is_direct;
    try styleGroup(core, transition, &groups[0], true);
    if (groups[0].new.?.is_direct != was_direct) return finish(core, transition);
    if (transition.phase == .held) return;
    for (groups[1..]) |*group| try styleGroup(core, transition, group, false);
    reachPairs(core, transition);
    // The next step then writes the segment again.
    transition.stamp +%= 1;
}

/// Copies the records of the new state again, after a paint, a look or a
/// scroll changed what the window draws, finds where each named element
/// stands now, and writes the transition's segment.
fn snapshot(core: *Core, transition: *Transition) Allocator.Error!void {
    _ = try copyNew(core, transition);
    var unused: Picture = undefined;
    for (transition.groups.items[1..]) |*group| group.new_slot = none;
    for (transition.marks.items, 0..) |*found, m| {
        if (found.is_root or found.group == none) continue;
        const group = &transition.groups.items[found.group];
        group.new_slot = @intCast(m + 1);
        const side = sideOf(core, found, &unused) orelse continue;
        group.new.?.box = side.box;
        group.new.?.ink = side.ink;
    }
    try write(core, transition);
    transition.stamp = stampOf(&core.scene, transition.segment);
}

/// Copies the records between the marks of the new state from the scene's
/// draw list, and returns the named marks in the order their elements
/// painted. What a copy before held is freed.
fn copyNew(core: *Core, transition: *Transition) Allocator.Error![]const u32 {
    _ = transition.fresh.reset(.retain_capacity);
    const fresh = transition.fresh.allocator();
    transition.new = &.{};
    transition.new_groups = .empty;
    locate(core, transition);
    const new = try fresh.alloc(Captured, transition.marks.items.len + 1);
    @memset(new, .{});
    var copier: Copier = .{
        .transition = transition,
        .scene = &core.scene,
        .arena = fresh,
        .into = new,
        .kept = &transition.new_groups,
        .base = @intCast(transition.old_groups.items.len),
        .skips_root = transition.groups.items[0].new.?.is_direct,
    };
    try walk(transition, &core.scene, &copier);
    transition.new = new;
    return copier.seen.items;
}

/// Reads what the sheet gives the pseudo-elements of `group`: the
/// animations of the group and of each picture, and how each picture
/// shows. `is_root` says that the group is the root's.
fn styleGroup(core: *Core, transition: *Transition, group: *Group, is_root: bool) Allocator.Error!void {
    const arena = transition.arena.allocator();
    const rules = &transition.rules;
    const motions: ?*const Motions = if (core.styles) |styles| &styles.motions else null;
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
        side.is_direct = false;
        side.is_animated = styled.winners[@backingInt(Motions.Longhand.animation_name)] != Motions.none;
    }
    if (!has_both or group.old.?.is_hidden or group.new.?.is_hidden) return;
    const old = &group.old.?;
    const new = &group.new.?;
    // The root's pictures are as large as the window. Where the sheet leaves
    // their cross-fade, the new state draws as it is under the old picture as it
    // fades out, which keeps one texture of the window's size and not three.
    if (is_root and group.moves_between and !old.is_animated and !new.is_animated and !old.has_blend and !new.has_blend and old.opacity == 1 and new.opacity == 1) {
        new.is_direct = true;
        return;
    }
    // The pictures of a pair add up, so that a cross-fade of two opaque
    // pictures stays opaque (`mix-blend-mode: plus-lighter` of the
    // specification's sheet).
    if (!old.has_blend) old.blend = .add;
    if (!new.has_blend) new.blend = .add;
}

/// The records that each side of group `g` shows, or null for a side that
/// shows none: the old state's first, then the new state's.
fn shownOf(transition: *const Transition, group: *const Group, g: usize) [2]?*const Captured {
    var shown: [2]?*const Captured = .{ null, null };
    if (group.old) |old| {
        if (!old.is_hidden and g < transition.old.len) shown[0] = &transition.old[g];
    }
    if (group.new) |new| {
        if (!new.is_hidden and !new.is_direct and group.new_slot < transition.new.len) shown[1] = &transition.new[group.new_slot];
    }
    return shown;
}

/// Writes the transition's segment from what it keeps of both states, in
/// the order of the pseudo-elements: for each group the mark that
/// isolates its pair, and inside it the picture of the old state and then
/// the picture of the new one, each a group around the records it holds.
/// Each run of records draws where it was copied from, as a run of the
/// segment with that placement.
fn write(core: *Core, transition: *Transition) Allocator.Error!void {
    const gpa = core.gpa;
    const scene = &core.scene;
    const groups = transition.groups.items;
    var record_count: usize = 0;
    var run_count: usize = 0;
    var effect_count: usize = transition.old_groups.items.len + transition.new_groups.items.len;
    for (groups, 0..) |*group, g| {
        if (group.reach != null) {
            record_count += 2;
            effect_count += 1;
        }
        for (shownOf(transition, group, g)) |shown| {
            const captured = shown orelse continue;
            record_count += 2 + captured.records + captured.curves + 2 * captured.faded;
            run_count += captured.chunks.items.len + captured.curves;
            effect_count += 1 + captured.faded;
        }
    }
    if (scene.effects.items.len <= transition.segment) try scene.effects.appendNTimes(gpa, .{}, transition.segment + 1 - scene.effects.items.len);
    const segment = &scene.segments.items[transition.segment];
    const records = &segment.records;
    const runs = &segment.clips;
    const effects = &scene.effects.items[transition.segment].groups;
    try refill(Record, records, gpa, record_count);
    try refill(scenes.Segment.Clip, runs, gpa, run_count);
    try refill(scenes.Group, effects, gpa, effect_count);
    if (scene.contours.items.len > transition.segment) scene.contours.items[transition.segment].clearRetainingCapacity();
    for (transition.old_groups.items) |kept| push(scenes.Group, effects, kept.group);
    for (transition.new_groups.items) |kept| push(scenes.Group, effects, kept.group);
    for (groups, 0..) |*group, g| {
        const pair: u32 = @intCast(effects.items.len);
        if (group.reach) |reach| {
            push(scenes.Group, effects, .{ .box = reach, .radii = .{} });
            push(Record, records, .group(pair, reach, .open));
        }
        const sides = [2]?*const Side{ if (group.old) |*old| old else null, if (group.new) |*new| new else null };
        for (sides, shownOf(transition, group, g)) |side, shown| {
            const captured = shown orelse continue;
            const ink = side.?.ink;
            const picture: u32 = @intCast(effects.items.len);
            push(scenes.Group, effects, .{ .box = ink, .radii = .{}, .picture = side.?.picture });
            push(Record, records, .group(picture, ink, .open));
            for (captured.chunks.items) |chunk| {
                const placement = chunk.placement;
                const first_run = runs.items.len;
                var c = chunk.curves.len;
                while (c > 0) {
                    c -= 1;
                    push(scenes.Segment.Clip, runs, .{
                        .first = @intCast(records.items.len),
                        .end = undefined,
                        .first_child = 0,
                        .end_child = 0,
                        .end_clip = undefined,
                        .origin = .{},
                        .rect = .{ .w = scene.viewport.w, .h = scene.viewport.h },
                    });
                    push(Record, records, try placeCurve(scene, gpa, transition.segment, &chunk.curves[c]));
                }
                const first: u32 = @intCast(records.items.len);
                const faded: u32 = @intCast(effects.items.len);
                const box: Rect = .{ .x = placement.clip.x - placement.offset.x, .y = placement.clip.y - placement.offset.y, .w = placement.clip.w, .h = placement.clip.h };
                if (chunk.fade.len != 0) {
                    push(scenes.Group, effects, .{ .box = box, .radii = .{}, .filter = chunk.fade });
                    push(Record, records, .group(faded, box, .open));
                }
                const at = records.items.len;
                records.items.len += chunk.records.len;
                @memcpy(records.items[at..], chunk.records);
                if (chunk.fade.len != 0) push(Record, records, .group(faded, box, .close));
                push(scenes.Segment.Clip, runs, .{
                    .first = first,
                    .end = @intCast(records.items.len),
                    .first_child = 0,
                    .end_child = 0,
                    .end_clip = @intCast(runs.items.len + 1),
                    .origin = placement.offset,
                    .rect = placement.clip,
                });
                for (runs.items[first_run..][0..chunk.curves.len]) |*run| {
                    run.end = @intCast(records.items.len);
                    run.end_clip = @intCast(runs.items.len);
                }
            }
            push(Record, records, .group(picture, ink, .close));
        }
        if (group.reach) |reach| push(Record, records, .group(pair, reach, .close));
    }
    segment.bounds = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    segment.generation +%= 1;
}

/// The record that starts a run of segment `index` cut by `curve`, whose
/// traced edge the segment then keeps.
fn placeCurve(scene: *scenes.Scene, gpa: Allocator, index: u32, curve: *const Curve) Allocator.Error!Record {
    if (!curve.is_traced) return curve.record;
    if (scene.contours.items.len <= index) try scene.contours.appendNTimes(gpa, .{}, index + 1 - scene.contours.items.len);
    const traces = &scene.contours.items[index];
    var shape = curve.shape;
    for (&shape.cuts) |*cut| cut.first += @intCast(traces.points.items.len);
    if (shape.outline) |*outline| outline.first += @intCast(traces.points.items.len);
    try traces.points.appendSlice(gpa, curve.points);
    try traces.shapes.append(gpa, shape);
    var record = curve.record;
    const edge: u32 = @intCast(traces.shapes.items.len - 1);
    record.a[0] = @truncate(edge);
    record.a[1] = @truncate(edge >> 16);
    return record;
}

/// Empties `list` and gives it room for `count` items, by hand as
/// `ensureTotalCapacityPrecise` does: the scene's paint grows these lists,
/// and one more caller of its growing function would move it out of line
/// for every frame of every window.
fn refill(comptime T: type, list: *std.ArrayList(T), gpa: Allocator, count: usize) Allocator.Error!void {
    if (list.capacity < count) {
        const room = try gpa.alloc(T, count + count / 2);
        gpa.free(list.items.ptr[0..list.capacity]);
        list.items = room[0..0];
        list.capacity = room.len;
    }
    list.items.len = 0;
}

/// Adds `item` to `list`, which has room for it.
fn push(comptime T: type, list: *std.ArrayList(T), item: T) void {
    list.items.len += 1;
    list.items[list.items.len - 1] = item;
}

/// A number that changes when a paint, a look or a scroll changes what
/// the window draws: from the generation of every segment but the
/// transition's own, and from where each of their runs is moved to.
fn stampOf(scene: *const scenes.Scene, own: u32) u64 {
    var stamp: u64 = 0;
    for (scene.segments.items, 0..) |*segment, index| {
        if (index == own) continue;
        stamp = stamp *% 31 +% segment.generation;
        for (segment.clips.items) |run| stamp = stamp *% 31 +% @as(u64, @bitCast([2]f32{ run.origin.x, run.origin.y }));
    }
    return stamp;
}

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

/// Ends the transition: takes the marks away, empties its segment and
/// takes it from under the root view's, gives the window the function
/// that renders its root view back, and asks for a frame, which draws the
/// window as it is.
fn finish(core: *Core, transition: *Transition) Allocator.Error!void {
    try unmark(core, transition);
    release(core, transition);
    core.after_paint.has_transition = false;
    const scene = &core.scene;
    const segment = &scene.segments.items[transition.segment];
    segment.records.items.len = 0;
    segment.clips.items.len = 0;
    segment.generation +%= 1;
    if (transition.segment < scene.effects.items.len) scene.effects.items[transition.segment].groups.items.len = 0;
    detach(core, transition);
    transition.marks = .empty;
    transition.groups = .empty;
    transition.old = &.{};
    transition.new = &.{};
    transition.old_groups = .empty;
    transition.new_groups = .empty;
    transition.phase = .idle;
    scene.damageAll();
    core.is_stale = true;
}

test {
    _ = @import("view_transition/window_test.zig");
}
