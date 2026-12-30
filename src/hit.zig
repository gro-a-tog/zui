//! Which element is under a point, from what the last frame left behind:
//! layout's rectangles, the slots, and the last paint's offsets, clips and 3D
//! planes. The element on top is the one the last paint drew last there, and
//! the top layer comes before every view. Only a `Tape.Target` is looked at,
//! and a view whose tape changed since its layout is passed over.

const std = @import("std");
const Allocator = std.mem.Allocator;
const contoured = @import("scene/contoured.zig");
const css_fragments = @import("layout/fragments.zig");
const geometry = @import("geometry.zig");
const Layer = @import("overlay/Layer.zig");
const modal = @import("modal.zig");
const position = @import("layout/position.zig");
const scene = @import("scene.zig");
const space = @import("space.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const view = @import("view.zig");
const visibility = @import("visibility.zig");
const Core = @import("Window.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Rows = std.MultiArrayList(view.Record);

/// An element that input can reach, named by where it is now. It is good
/// until its view renders again.
pub const Hit = struct {
    /// The view whose tape holds the element.
    view: u32,
    /// The element's place in that tape's `targets`.
    target: u32,
};

/// Whether the pointer finds an element, as css-ui-4's `pointer-events`
/// (§6.2) says outside SVG. An element inherits it.
pub const PointerEvents = enum(u1) {
    auto,
    /// The pointer passes over the element to what is under it.
    none,

    /// What an element declares, or that it inherits, in one byte, which a
    /// `Tape.Inherited` has room for.
    pub const Declared = enum(u8) {
        inherit,
        auto,
        none,

        pub fn unwrap(declared: Declared) ?PointerEvents {
            return switch (declared) {
                .inherit => null,
                .auto => .auto,
                .none => .none,
            };
        }

        pub fn fromOptional(value: ?PointerEvents) Declared {
            return switch (value orelse return .inherit) {
                .auto => .auto,
                .none => .none,
            };
        }
    };
};

/// What a box declares for the pointer beyond its target's flags, packed into
/// its element's `payload`, which a box has no other use for. The flag
/// `Tape.Target.Flags.handle` says whether it declares anything.
pub const Handle = bitpack struct(u32) {
    cursor: style.Cursor = .auto,
    draggable: bool = false,
    _: u23 = 0,

    /// What `box` declares.
    pub inline fn init(box: style.Box) Handle {
        return .{ .cursor = box.cursor, .draggable = box.draggable };
    }
};

/// What the element at `node` of `tape` declares for the pointer. Only a box
/// declares anything. A caller that holds the element's target reads it
/// only where the flag `handle` is set.
pub fn handleOf(tape: *const Tape, node: u32) Handle {
    const nodes = tape.nodes.slice();
    if (nodes.items(.kind)[node] != .box) return .{};
    return @fromBackingInt(nodes.items(.payload)[node]);
}

/// Whether a test finds nothing in any view: the root waits for its layout,
/// and only an open anchored element whose own view is laid out takes a
/// point. A restyle, a new size or a motion that asks for a layout marks
/// every view around it out to the root.
pub fn isBlind(core: *const Core) bool {
    return core.views.items(.dirty)[Core.root].layout;
}

/// The element on top at `point`, in window coordinates, among those that
/// have a flag of `wanted`. Null when no such element is there.
pub fn find(core: *const Core, point: Point, wanted: Tape.Target.Flags) ?Hit {
    if (core.overlays.open.items.len != 0) {
        @branchHint(.unlikely);
        return findOver(core, point, wanted);
    }
    return findBelow(core, point, wanted);
}

/// `find` while no anchored element is open.
pub inline fn findBelow(core: *const Core, point: Point, wanted: Tape.Target.Flags) ?Hit {
    const views: Views = .of(core);
    return findIn(false, false, false, false, &views, &core.scene, Core.root, point, wanted, core.scene.scale);
}

/// `find` while an anchored element is open: the top layer first, then the
/// views. Out of line, so that `find` pays only for a test of an empty list.
noinline fn findOver(core: *const Core, point: Point, wanted: Tape.Target.Flags) ?Hit {
    const views: Views = .of(core);
    switch (findTop(core, &views, point, wanted)) {
        .hit => |found| return found,
        .blocked => return null,
        .through => {},
    }
    return findIn(false, false, false, false, &views, &core.scene, Core.root, point, wanted, core.scene.scale);
}

/// What the top layer does with a point.
pub const Topped = union(enum) {
    /// An element inside an open anchored element takes it.
    hit: Hit,
    /// It is on an open anchored element where no element takes it, so it
    /// reaches nothing under it.
    blocked,
    /// It is on no open anchored element.
    through,
};

/// Where `point`, in window coordinates, falls in the top layer: the open
/// anchored elements are tried from the last opened back, each where its
/// view's origin was at the last frame. One whose view waits for its layout
/// is passed over. What is under a modal element and its `::backdrop` takes
/// nothing, also where the pointer passes over both.
fn findTop(core: *const Core, views: *const Views, point: Point, wanted: Tape.Target.Flags) Topped {
    const open = core.overlays.open.items;
    var is_inert = false;
    var i = open.len;
    while (i != 0) {
        i -= 1;
        const entry = open[i];
        if (!entry.isPlaced(core) or views.dirty[entry.view].layout or entry.isPreview(core)) continue;
        if (is_inert and !isBackdrop(&views.tape[entry.view], entry.node)) return .blocked;
        switch (findOpen(core, views, entry, point, wanted)) {
            .through => {},
            .blocked => return .blocked,
            .hit => |found| return takenFrom(core, found, wanted),
        }
        is_inert = is_inert or entry.modal != null;
    }
    return if (is_inert) .blocked else .through;
}

/// Whether the pointer at `point`, in window coordinates, finds the open
/// anchored element `entry` or something inside it, whatever lies over them.
pub fn isInOpen(core: *const Core, entry: Layer.Open, point: Point) bool {
    const views: Views = .of(core);
    return findOpen(core, &views, entry, point, .pointer) != .through;
}

/// The elements around the open anchored element that `point`, in window
/// coordinates, is on where `find` finds nothing of `Flags.pointer`, or null where
/// it is on none. HTML makes what is around a modal element inert.
pub noinline fn aroundOpen(core: *const Core, point: Point) ?Ancestors {
    const views: Views = .of(core);
    const open = core.overlays.open.items;
    var i = open.len;
    while (i != 0) {
        i -= 1;
        const entry = open[i];
        if (!entry.isPlaced(core) or views.dirty[entry.view].layout or entry.isPreview(core)) continue;
        if (entry.modal != null) return null;
        if (findOpen(core, &views, entry, point, .pointer) == .through) continue;
        return .{ .views = core.columns, .view = entry.view, .node = entry.node };
    }
    return null;
}

/// Where `point`, in window coordinates, falls in the open anchored element
/// `entry`.
fn findOpen(core: *const Core, views: *const Views, entry: Layer.Open, point: Point, wanted: Tape.Target.Flags) Topped {
    const local: Point = .{ .x = point.x - entry.origin.x, .y = point.y - entry.origin.y };
    const tape = &views.tape[entry.view];
    const inherited: PointerEvents = if (isPassedOverIn(core, entry.view, 0)) .none else .auto;
    if (inherited == .auto and !tape.hasPointerEvents()) return findAnchored(false, views, &core.scene, entry.view, entry.node, local, wanted, core.scene.scale);
    // An element of `auto` inside an anchored element that the pointer
    // passes over keeps it from what is under them, as the anchored element
    // does where it is `auto` itself.
    const passing: Passing = .{
        .tape = tape,
        .wanted = .{ .flags = wanted, .inherited = inherited, .is_awaited = isPassedOver(tape, entry.node, inherited) },
        .outermost = entry.node,
    };
    return findAnchored(true, views, &core.scene, entry.view, entry.node, local, &passing, core.scene.scale);
}

/// Whether element `node` of `tape` is the `::backdrop` of a modal dialog.
fn isBackdrop(tape: *const Tape, node: u32) bool {
    const index = tape.selectableOf(node) orelse return false;
    return tape.selectables.items[index].tag == modal.backdrop_tag;
}

/// What takes the pointer that an open anchored element found on `found`:
/// that element, where it has a flag of `wanted`, and else the nearest
/// around it that has one, where the pointer passes over that one.
fn takenFrom(core: *const Core, found: Hit, wanted: Tape.Target.Flags) Topped {
    const tapes = core.views.items(.tape);
    if (tapes[found.view].targets.items[found.target].flags.hasAny(wanted)) return .{ .hit = found };
    var ancestors: Ancestors = .init(core, found);
    while (ancestors.next()) |around| {
        const target = tapes[around.view].targets.items[around.target];
        if (!target.flags.hasAny(wanted)) continue;
        return if (isPassedOverIn(core, around.view, target.node)) .{ .hit = around } else .blocked;
    }
    return .blocked;
}

/// Anchored element `node` of view `index` and what is inside it at `point`,
/// in the view's coordinates: the element drawn on top there in the order of
/// the last paint, among its own elements, the views mounted inside it, and
/// what those views hand it. No clip around the anchored element cuts it.
fn findAnchored(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, node: u32, point: Point, sought: Sought(passes), scale: f32) Topped {
    const tape = &views.tape[index];
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const layouts = nodes.items(.layout);
    const end = nodes.items(.end)[node];
    // A tape painted in its planes has no order of stacking contexts, and
    // declaration order stands in for it.
    const ranks: ?[]const u32 = if (isStacked(tape)) tape.positionScratch().?.rank.items else null;
    const hiding: Hiding = .of(views, drawn, index);
    const flags = flagsOf(passes, sought);
    var own: ?u32 = null;
    var best: u32 = 0;
    for (tape.targets.items, 0..) |target, i| {
        if (target.node < node) continue;
        if (target.node >= end) break;
        if (!target.flags.hasAny(flags) or hiding.contains(target.node) or (passes and sought.leavesOut(target))) continue;
        const place = if (ranks) |rank| rank[target.node] else target.node;
        if (place == position.none or (own != null and place < best)) continue;
        const at = position.reach(tape, target.node, point, scale) orelse continue;
        if (isOn(true, tape, target.node, at, scale, null)) {
            own = @intCast(i);
            best = place;
        }
    }
    if (ranks) |rank| {
        var strays: position.Strays = .init(tape);
        while (strays.next()) |inner| {
            if (inner <= node or inner >= end) continue;
            const place = rank[inner];
            if (place == position.none or (own != null and place <= best)) continue;
            const at = position.reach(tape, inner, point, scale) orelse continue;
            if (!isOn(true, tape, inner, at, scale, null) or hiding.contains(inner)) continue;
            const taker = takerAround(passes, views, drawn, index, inner, node, sought) orelse continue;
            own = taker.target;
            best = place;
        }
    }
    var under: ?Hit = null;
    for (views.children[index].items) |child| {
        const slot = views.slot[child];
        if (slot < node or slot >= end) continue;
        const place = if (ranks) |rank| rank[slot] else slot;
        if (place == position.none or ((own != null or under != null) and place < best)) continue;
        const at = position.reach(tape, slot, point, scale) orelse continue;
        if (tape.clipOf(slot)) |clip| {
            if (!isInClip(true, tape, &tape.clips.items[clip], at)) continue;
        }
        const padding = layouts[slot].padding;
        const inside: Point = .{ .x = at.x - rects[slot].x - padding.left, .y = at.y - rects[slot].y - padding.top };
        if (findMounted(passes, &hiding, views, drawn, index, child, inside, sought, scale)) |found| {
            under = found;
            best = place;
        }
    }
    // A positioned element of a view inside it whose stacking context is the
    // view's paints where the view places it, after the slot's own view.
    if (tape.positionScratch()) |scratch| {
        for (scratch.proxies.items, 0..) |proxy, p| {
            if (proxy.node < node or proxy.node >= end) continue;
            const place = if (ranks != null) scratch.proxy_rank.items[p] else proxy.node;
            if (place == position.none or ((own != null or under != null) and place < best)) continue;
            if (findProxy(passes, views, drawn, index, @intCast(p), point, sought, scale)) |found| {
                under = found;
                best = place;
            }
        }
    }
    if (under) |found| return .{ .hit = found };
    if (own) |target| {
        const found: Hit = .{ .view = index, .target = target };
        return .{ .hit = if (passes) sought.takerOf(views, index, tape.targets.items[target].node, found) else found };
    }
    const at = position.reach(tape, node, point, scale) orelse return .through;
    return if (contains(rects[node], at) and !hiding.contains(node) and !(passes and sought.contains(node))) .blocked else .through;
}

/// The columns of the views that a hit test reads, taken once for each test
/// rather than handing every column of the rows down.
const Views = struct {
    dirty: []const view.Dirty,
    tape: []const Tape,
    children: []const std.ArrayList(u32),
    slot: []const u32,
    segment: []const u32,

    fn of(core: *const Core) Views {
        const rows = &core.columns;
        return .{
            .dirty = rows.items(.dirty),
            .tape = rows.items(.tape),
            .children = rows.items(.children),
            .slot = rows.items(.slot),
            .segment = rows.items(.segment),
        };
    }
};

/// What a test looks for in a view that `pointer-events` reaches.
const Wanted = bitpack struct(u32) {
    /// An element that has one of them takes the pointer.
    flags: Tape.Target.Flags,
    /// The `pointer-events` that the view's first element inherits.
    inherited: PointerEvents = .auto,
    /// Whether an element around the view that the pointer passes over has
    /// one of `flags`, and takes the pointer from an element of `auto`
    /// inside the view that has none.
    is_awaited: bool = false,
    _: u14 = 0,

    /// Whether nothing around the view has a say in it, so that its own tape
    /// tells how it is searched.
    fn isPlain(wanted: Wanted) bool {
        return wanted.inherited == .auto and !wanted.is_awaited;
    }
};

/// Whether the pointer passes over element `node` of `tape`, whose first
/// element inherits `inherited`: the nearest element at or above it that
/// has `pointer-events` of its own has `none`.
pub fn isPassedOver(tape: *const Tape, node: u32, inherited: PointerEvents) bool {
    if (!tape.hasPointerEvents()) return inherited == .none;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (true) : (at = parents[at]) {
        if (tape.shownPointerEventsOf(at)) |shown| return shown == .none;
        if (parents[at] == at) return inherited == .none;
    }
}

/// `isPassedOver` for element `node` of view `index`, through the slots that
/// the view and those around it are mounted in.
fn isPassedOverIn(core: *const Core, index: u32, node: u32) bool {
    return isPassedOver(&core.views.items(.tape)[index], node, inheritedBy(core, index));
}

/// The `pointer-events` that view `index` inherits from its slot.
pub fn inheritedBy(core: *const Core, index: u32) PointerEvents {
    if (index == Core.root) return .auto;
    return if (isPassedOverIn(core, core.views.items(.parent)[index], core.views.items(.slot)[index])) .none else .auto;
}

/// The `pointer-events` that element `node` of view `index` computes to, as
/// `visibility.declaredIn` finds a visibility.
pub fn declaredIn(core: *const Core, index: u32, node: u32) PointerEvents {
    const views = core.views.slice();
    var row = index;
    var at = node;
    while (true) {
        const tape = &views.items(.tape)[row];
        const parents = tape.nodes.items(.parent);
        if (tape.inherited.items.len != 0) while (true) : (at = parents[at]) {
            if (tape.pointerEventsOf(at)) |declared| return declared;
            if (parents[at] == at) break;
        };
        if (row == Core.root) return .auto;
        at = views.items(.slot)[row];
        row = views.items(.parent)[row];
    }
}

/// What a view hides from the pointer: the elements its tape hides and
/// those its slot does, as its last paint found it.
const Hiding = struct {
    tape: *const Tape,
    inherited: visibility.Visibility,
    hides: bool,

    fn of(views: *const Views, drawn: *const scene.Scene, index: u32) Hiding {
        const tape = &views.tape[index];
        const inherited = drawn.hiding.inheritedOf(views.segment[index]);
        return .{ .tape = tape, .inherited = inherited, .hides = !inherited.isShown() or visibility.hasHidden(tape) };
    }

    fn contains(hiding: *const Hiding, node: u32) bool {
        return hiding.hides and visibility.isHiddenUnder(hiding.tape, node, hiding.inherited);
    }
};

/// Which elements of a view the pointer passes over, and what a test looks
/// for there.
const Passing = struct {
    tape: *const Tape,
    wanted: Wanted,
    /// The outermost element the test is about.
    outermost: u32 = 0,

    /// Whether the pointer passes over element `node` itself.
    fn contains(passing: *const Passing, node: u32) bool {
        return isPassedOver(passing.tape, node, passing.wanted.inherited);
    }

    /// Whether the test leaves out `target`, which has a flag of `flagsOf`.
    fn leavesOut(passing: *const Passing, target: Tape.Target) bool {
        if (passing.contains(target.node)) return true;
        return !target.flags.hasAny(passing.wanted.flags) and !passing.isAwaited(target.node);
    }

    /// The nearest target from element `node` out that has a flag wanted.
    fn wantedFrom(passing: *const Passing, node: u32) ?u32 {
        return targetFrom(passing.tape, node, passing.outermost, passing.wanted.flags);
    }

    /// Whether the nearest element from `node` out that has a flag wanted
    /// is one the pointer passes over, which then takes it from `node`, as
    /// an event goes up from its target.
    fn isAwaited(passing: *const Passing, node: u32) bool {
        const target = passing.wantedFrom(node) orelse return passing.wanted.is_awaited;
        return passing.contains(passing.tape.targets.items[target].node);
    }

    /// What a test looks for in the view that the slot at `slot` mounts.
    fn into(passing: *const Passing, slot: u32) Wanted {
        return .{
            .flags = passing.wanted.flags,
            .inherited = if (passing.contains(slot)) .none else .auto,
            .is_awaited = passing.isAwaited(slot),
        };
    }

    /// The element that takes the pointer found on `found`, which is element
    /// `node` of view `index` or inside the view in that slot: `found`,
    /// where it has a flag wanted, and else the nearest around it that has
    /// one. `found` again where only the view around this one has it.
    fn takerOf(passing: *const Passing, views: *const Views, index: u32, node: u32, found: Hit) Hit {
        if (views.tape[found.view].targets.items[found.target].flags.hasAny(passing.wanted.flags)) return found;
        return .{ .view = index, .target = passing.wantedFrom(node) orelse return found };
    }
};

/// What a walk over the elements of one view looks for: those that have one
/// of the flags, or with `passes`, those that a `Passing` leaves.
fn Sought(comptime passes: bool) type {
    return if (passes) *const Passing else Tape.Target.Flags;
}

/// The nearest target from element `node` of `tape` out to `outermost` that has
/// one of `flags`.
fn targetFrom(tape: *const Tape, node: u32, outermost: u32, flags: Tape.Target.Flags) ?u32 {
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (true) : (at = parents[at]) {
        if (tape.targetOf(at)) |target| {
            if (tape.targets.items[target].flags.hasAny(flags)) return target;
        }
        if (at == outermost) return null;
    }
}

/// What takes the pointer where it is on `node`, an element of view `index` with
/// no flag looked for: the nearest element around it that has one, in its view or
/// in those around that, or with `anchored`, inside that element of the view.
/// Null when the pointer passes over the element or none has.
fn takerAround(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, node: u32, anchored: ?u32, sought: Sought(passes)) ?Hit {
    const tape = &views.tape[index];
    switch (tape.nodes.items(.kind)[node]) {
        // The elements of the view that a slot mounts stand for it.
        .slot => return null,
        // The rectangle of a run holds more than its lines, which the inline
        // box around it reaches.
        .text => if (tape.paragraphScratch()) |paragraphs| {
            if (paragraphs.fragmentsOf(tape, tape.nodes.items(.parent)[node]) != null) return null;
        },
        .box, .icon => {},
    }
    if (passes and sought.contains(node)) return null;
    const flags = if (passes) sought.wanted.flags else sought;
    if (targetFrom(tape, node, anchored orelse 0, flags)) |target| return .{ .view = index, .target = target };
    return if (anchored == null) takerAbove(views, drawn, index, flags) else null;
}

/// The nearest element around the slot of view `index` of the window that shows
/// `drawn`, in the view that mounts it or in one around that, that has one of
/// `flags`. An open anchored element keeps the pointer from what is around it.
noinline fn takerAbove(views: *const Views, drawn: *const scene.Scene, index: u32, flags: Tape.Target.Flags) ?Hit {
    // Read back from the scene here, since a field of `Views` would be a store in
    // every test.
    const core: *const Core = @fieldParentPtr("scene", drawn);
    const parents = core.columns.items(.parent);
    const open = core.overlays.open.items;
    var at = index;
    while (at != Core.root) {
        const slot = views.slot[at];
        at = parents[at];
        const tape = &views.tape[at];
        var anchored: ?u32 = null;
        for (open) |entry| {
            if (entry.view == at and entry.node <= slot and slot < tape.nodes.items(.end)[entry.node]) anchored = @max(anchored orelse 0, entry.node);
        }
        if (targetFrom(tape, slot, anchored orelse 0, flags)) |target| return .{ .view = at, .target = target };
        if (anchored != null) return null;
    }
    return null;
}

/// The flags of which a target needs one for a walk to look at it. With
/// `passes`, an element of `auto` may take the pointer for one around it.
fn flagsOf(comptime passes: bool, sought: Sought(passes)) Tape.Target.Flags {
    if (!passes) return sought;
    var flags = sought.wanted.flags;
    flags.restores = true;
    return flags;
}

/// The element on top at `point` in view `index` and the views under it,
/// with `point` in the view's own coordinates. `noalias` says nothing writes
/// the columns during the test, so the walk keeps them in registers across
/// the calls into the views it mounts.
///
/// With `inlined`, the tape declares a paragraph, and each inline box takes
/// the pointer on every line it reaches. With `hiding`, the tape hides
/// elements, or its slot hands it a hidden visibility, and the test passes
/// over them. With `curves`, a clip of the tape may round its padding edge,
/// and a point past the curve reaches nothing inside the clip. With `passes`,
/// the pointer passes over elements too, as `sought` says.
fn findIn(comptime inlined: bool, comptime hiding: bool, comptime curves: bool, comptime passes: bool, noalias views: *const Views, noalias drawn: *const scene.Scene, index: u32, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    // The walk that every view without the rest takes.
    const is_common = !inlined and !hiding and !curves and !passes;
    // A tape that changed since its layout has no rectangles yet.
    if (views.dirty[index].layout) return null;
    const tape = &views.tape[index];
    // A tape that positions an element has a list of transforms too, so a
    // tape with neither pays for one test. So does a tape with a paragraph.
    if (is_common and tape.transforms != null) {
        if (tape.hasPointerEvents()) return findPassing(views, drawn, index, point, .{ .flags = sought }, scale);
        if (hasPlanes(views, drawn, index)) return findSpatial(false, views, drawn, index, point, sought, scale);
        if (visibility.hasHidden(tape)) return findHidden(views, drawn, index, point, sought, scale);
        if (isStacked(tape)) return findStacked(views, drawn, index, point, sought, scale);
        if (tape.declaredParagraphs().len != 0 or tape.columnScratch() != null) return findInline(views, drawn, index, point, sought, scale);
    }
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const targets = tape.targets.items;
    var reacher: Reacher = .{ .tape = tape, .point = point, .scale = scale };
    const hidden: Hiding = if (hiding) .{ .tape = tape, .inherited = drawn.hiding.inheritedOf(views.segment[index]), .hides = true } else undefined;
    const flags = flagsOf(passes, sought);

    var own: ?u32 = null;
    var i = targets.len;
    while (i != 0) {
        i -= 1;
        if (!targets[i].flags.hasAny(flags)) continue;
        if (hiding and hidden.contains(targets[i].node)) continue;
        if (passes and sought.leavesOut(targets[i])) continue;
        const at = reacher.reach(curves, targets[i].node) orelse continue;
        if (if (is_common) contains(rects[targets[i].node], at) else isOn(inlined, tape, targets[i].node, at, scale, null)) {
            own = @intCast(i);
            break;
        }
    }

    // A view under a slot that stands before the view's own hit is covered
    // by that hit, and one under an earlier slot than the best so far is
    // covered by the best. The views a body mounted are in no order.
    var lowest_slot = if (own) |target| targets[target].node else 0;
    var under: ?Hit = null;
    const slots = views.slot;
    const children = views.children;
    const segment_of = views.segment;
    const segments = drawn.segments.items;
    const layouts = nodes.items(.layout);
    for (children[index].items) |child| {
        const slot = slots[child];
        if (slot < lowest_slot) continue;
        const at = reacher.reach(curves, slot) orelse continue;
        const padding = layouts[slot].padding;
        const inside: Point = .{
            .x = at.x - rects[slot].x - padding.left,
            .y = at.y - rects[slot].y - padding.top,
        };
        // A view that mounts none has every element it can be hit on inside
        // the bounds of what it painted. The test comes before the search
        // for the slot's clip, since it passes over most views of a list.
        if (children[child].items.len == 0 and !contains(segments[segment_of[child]].bounds, inside)) continue;
        if (tape.clipOf(slot)) |clip| {
            if (!isInClip(curves, tape, &tape.clips.items[clip], at)) continue;
        }
        const found = if (hiding)
            findMounted(passes, &hidden, views, drawn, index, child, inside, sought, scale)
        else
            findIn(false, false, false, false, views, drawn, child, inside, sought, scale);
        if (found) |hit| {
            under = hit;
            lowest_slot = slot;
        }
    }
    if (under) |hit| return hit;
    const found: Hit = .{ .view = index, .target = own orelse return null };
    return if (passes) sought.takerOf(views, index, targets[found.target].node, found) else found;
}

/// `findIn` for a view that declares a paragraph. Out of line, so that a view
/// with no paragraph pays for none of it.
noinline fn findInline(views: *const Views, drawn: *const scene.Scene, index: u32, point: Point, wanted: Tape.Target.Flags, scale: f32) ?Hit {
    if (views.tape[index].hasRoundClip()) return findIn(true, false, true, false, views, drawn, index, point, wanted, scale);
    return findIn(true, false, false, false, views, drawn, index, point, wanted, scale);
}

/// Whether `point`, in the coordinates of `tape`, is on element `n`, in each
/// column where the element is broken, or in that of `spot` alone, and with
/// `inlined`, on each line.
fn isOn(comptime inlined: bool, tape: *const Tape, n: u32, point: Point, scale: f32, spot: ?css_fragments.Spot) bool {
    if (contains(tape.nodes.items(.rect)[n], point)) {
        if (tape.columnScratch() != null and !css_fragments.isOn(tape, n, point, scale, spot)) return false;
        return !tape.isStepped() or isInBorderShape(tape, n, point);
    }
    if (!inlined) return false;
    return if (tape.columnScratch() == null) isOnFragment(tape, n, point, scale) else css_fragments.isOn(tape, n, point, scale, spot);
}

/// Whether `point` is inside the outer edge of the border of element `n`,
/// where a border shape gives it one, as the pointer finds a rounded box in
/// css-ui-4 §pointer-events-control. Out of line, as few elements have one.
noinline fn isInBorderShape(tape: *const Tape, n: u32, point: Point) bool {
    const declared = tape.contourOf(n) orelse return true;
    const shape = declared.border_shape orelse return true;
    return contoured.shapedEdgeOf(tape, n, shape, .{}).outer.contains(point);
}

/// Whether `point`, in the coordinates of `tape`, is on a line that element
/// `n` reaches past its first, where `n` is an inline box split across
/// lines: its rectangle is its first fragment, and css-break-3 section 5.4
/// gives it a fragment on each line.
fn isOnFragment(tape: *const Tape, n: u32, point: Point, scale: f32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    const fragments = paragraphs.fragmentsOf(tape, n) orelse return false;
    return fragments.holds(tape, position.lineOrigin(tape, fragments.paragraph, fragments.inset, n), scale, point);
}

/// `findIn` for a view that hides elements, or whose slot hands it a hidden
/// visibility. A hidden element takes no pointer, and a shown element inside
/// it does. Out of line, so that a view that hides nothing pays for none of
/// it.
noinline fn findHidden(views: *const Views, drawn: *const scene.Scene, index: u32, point: Point, wanted: Tape.Target.Flags, scale: f32) ?Hit {
    if (views.dirty[index].layout) return null;
    const tape = &views.tape[index];
    if (tape.hasPointerEvents()) return findPassing(views, drawn, index, point, .{ .flags = wanted }, scale);
    if (hasPlanes(views, drawn, index)) return findSpatial(false, views, drawn, index, point, wanted, scale);
    if (isStacked(tape) and !isRoundOnly(tape)) return findAmong(false, views, drawn, index, position.none, point, wanted, scale);
    return findIn(true, true, true, false, views, drawn, index, point, wanted, scale);
}

/// `findIn` for a view with an element that declares `pointer-events`, or
/// that stands inside one that the pointer passes over. Such an element
/// takes no pointer, and one inside it whose `pointer-events` is `auto` does.
/// Out of line, so that a view with none pays for none of it.
noinline fn findPassing(views: *const Views, drawn: *const scene.Scene, index: u32, point: Point, wanted: Wanted, scale: f32) ?Hit {
    if (views.dirty[index].layout) return null;
    const tape = &views.tape[index];
    const passing: Passing = .{ .tape = tape, .wanted = wanted };
    if (hasPlanes(views, drawn, index)) return findSpatial(true, views, drawn, index, point, &passing, scale);
    if (isStacked(tape) and !isRoundOnly(tape)) return findAmong(true, views, drawn, index, position.none, point, &passing, scale);
    return findIn(true, true, true, true, views, drawn, index, point, &passing, scale);
}

/// `findIn` for view `child` in its slot of view `index`, which `hiding` is
/// of. In a slot that hides, only what shows again takes the pointer, and in
/// one that the pointer passes over, only what is `auto` again.
fn findMounted(comptime passes: bool, hiding: *const Hiding, views: *const Views, drawn: *const scene.Scene, index: u32, child: u32, inside: Point, sought: Sought(passes), scale: f32) ?Hit {
    const slot = views.slot[child];
    if (passes) {
        const wanted = sought.into(slot);
        if (!wanted.isPlain()) {
            const found = findPassing(views, drawn, child, inside, wanted, scale) orelse return null;
            return sought.takerOf(views, index, slot, found);
        }
    }
    const wanted = if (passes) sought.wanted.flags else sought;
    if (hiding.contains(slot)) return findHidden(views, drawn, child, inside, wanted, scale);
    return findIn(false, false, false, false, views, drawn, child, inside, wanted, scale);
}

/// Whether the last paint drew elements of view `index` in planes.
inline fn hasPlanes(views: *const Views, drawn: *const scene.Scene, index: u32) bool {
    const segment = views.segment[index];
    return segment < drawn.spatial.items.len and drawn.spatial.items[segment].planes.items.len != 0;
}

/// `findIn` for a view whose last paint followed its stacking contexts: the
/// element hit is the one with the highest place in the order of that
/// paint, and a view mounted in a slot stands at the slot's place. Out of
/// line, so that a view with no positioned element pays for none of it.
noinline fn findStacked(views: *const Views, drawn: *const scene.Scene, index: u32, point: Point, wanted: Tape.Target.Flags, scale: f32) ?Hit {
    // That order is declaration order for a tape that only its curves took
    // here, which `findIn` hits, cut by the curves.
    if (isRoundOnly(&views.tape[index])) return findIn(false, false, true, false, views, drawn, index, point, wanted, scale);
    return findAmong(false, views, drawn, index, position.none, point, wanted, scale);
}

/// Whether `tape` paints in the order of its stacking contexts only since a
/// clip of it rounded its padding edge, as `Tape.markRoundClip` says: it
/// positions, floats and orders nothing, holds no stacking context, no view in
/// its slots hands it an element, and it hands its own view none, so that
/// `position.plan` walked it in declaration order.
fn isRoundOnly(tape: *const Tape) bool {
    if (!tape.hasRoundClip()) return false;
    const scratch = tape.positionScratch().?;
    return !scratch.cuts_pointer and !scratch.met.has_open_context and scratch.records.items.len == 0 and scratch.proxies.items.len == 0 and scratch.lifts.items.len == 0 and
        !position.isLayered(tape) and !position.isOrdered(tape);
}

/// `findStacked` among the elements of view `index` that paint in what it
/// hands as lift `lift`, by the order of its last paint, or with `lift` of
/// `none`, among those that paint in its own segment. What the views in its
/// slots hand it stands at the place that paint gave it, as a slot does.
fn findAmong(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, lift: u32, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    const tape = &views.tape[index];
    const scratch = tape.positionScratch().?;
    const rank = scratch.rank.items;
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const ends = nodes.items(.end);
    // What a view hands paints in the view around it, which hits it there.
    const has_lifts = scratch.lifts.items.len != 0;
    const hiding: Hiding = .of(views, drawn, index);
    const flags = flagsOf(passes, sought);

    var best: ?Hit = null;
    var best_place: u32 = 0;
    for (tape.targets.items, 0..) |target, i| {
        if (!target.flags.hasAny(flags)) continue;
        const place = rank[target.node];
        if (place == position.none or (best != null and place < best_place)) continue;
        if (has_lifts and scratch.liftOf(ends, target.node) != lift) continue;
        // The point is on few of the elements, and what hides one costs more
        // to find.
        const at = position.reach(tape, target.node, point, scale) orelse continue;
        if (!isOn(true, tape, target.node, at, scale, null) or hiding.contains(target.node) or (passes and sought.leavesOut(target))) continue;
        const found: Hit = .{ .view = index, .target = @intCast(i) };
        best = if (passes) sought.takerOf(views, index, target.node, found) else found;
        best_place = place;
    }
    var strays: position.Strays = .init(tape);
    while (strays.next()) |node| {
        const place = rank[node];
        if (place == position.none or (best != null and place <= best_place)) continue;
        if (has_lifts and scratch.liftOf(ends, node) != lift) continue;
        const at = position.reach(tape, node, point, scale) orelse continue;
        if (!isOn(true, tape, node, at, scale, null) or hiding.contains(node)) continue;
        best = takerAround(passes, views, drawn, index, node, null, sought) orelse continue;
        best_place = place;
    }

    const segments = drawn.segments.items;
    const layouts = nodes.items(.layout);
    for (views.children[index].items) |child| {
        const slot = views.slot[child];
        const place = rank[slot];
        if (place == position.none or (best != null and place < best_place)) continue;
        if (has_lifts and scratch.liftOf(ends, slot) != lift) continue;
        const at = position.reach(tape, slot, point, scale) orelse continue;
        if (tape.clipOf(slot)) |clip| {
            if (!isInClip(true, tape, &tape.clips.items[clip], at)) continue;
        }
        const padding = layouts[slot].padding;
        const inside: Point = .{
            .x = at.x - rects[slot].x - padding.left,
            .y = at.y - rects[slot].y - padding.top,
        };
        if (views.children[child].items.len == 0 and !contains(segments[views.segment[child]].bounds, inside)) continue;
        if (findMounted(passes, &hiding, views, drawn, index, child, inside, sought, scale)) |hit| {
            best = hit;
            best_place = place;
        }
    }
    for (scratch.proxy_rank.items, 0..) |place, p| {
        if (place == position.none or (best != null and place < best_place)) continue;
        if (has_lifts and (scratch.liftOf(ends, scratch.proxies.items[p].node) != lift or scratch.isHanded(@intCast(p)))) continue;
        if (findProxy(passes, views, drawn, index, @intCast(p), point, sought, scale)) |hit| {
            best = hit;
            best_place = place;
        }
    }
    return best;
}

/// The element on top at `point`, in the coordinates of view `index`, among
/// what proxy `p` of its tape places: what the view in the proxy's slot
/// hands it, which that view's segment hit as it is drawn there, moved by
/// the scroll containers around the slot, or for a `fixed` element, by
/// nothing along the axes where the window places it.
fn findProxy(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, p: u32, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    const tape = &views.tape[index];
    const proxy = &tape.positionScratch().?.proxies.items[p];
    if (proxy.is_fixed) {
        const nodes = tape.nodes.slice();
        const rect = nodes.items(.rect)[proxy.node];
        const padding = nodes.items(.layout)[proxy.node].padding;
        const inside: Point = .{
            .x = if (proxy.is_static[0]) point.x - rect.x - padding.left - proxy.origin.x else point.x,
            .y = if (proxy.is_static[1]) point.y - rect.y - padding.top - proxy.origin.y else point.y,
        };
        return findHanded(passes, views, drawn, index, proxy, inside, sought, scale);
    }
    const at = position.reach(tape, proxy.node, point, scale) orelse return null;
    const in_slot = slotPoint(tape, proxy.node, at) orelse return null;
    return findHanded(passes, views, drawn, index, proxy, .{ .x = in_slot.x - proxy.origin.x, .y = in_slot.y - proxy.origin.y }, sought, scale);
}

/// `findHand` for what the view in the slot of `proxy`, a proxy of view
/// `index`, hands it.
fn findHanded(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, proxy: *const position.Proxy, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    const child = views.tape[index].nodes.items(.payload)[proxy.node];
    if (passes) {
        const wanted = sought.into(proxy.node);
        if (!wanted.isPlain()) {
            const found = findHand(true, views, drawn, child, proxy.hand, point, wanted, scale) orelse return null;
            return sought.takerOf(views, index, proxy.node, found);
        }
    }
    return findHand(false, views, drawn, child, proxy.hand, point, if (passes) sought.wanted.flags else sought, scale);
}

/// The element on top at `point` among what view `index` hands as lift
/// `hand`, with `point` in the coordinates of the segment that holds it:
/// an element of its own, with what is inside it, a proxy that it orders in
/// a lift of its own, or a `fixed` element that it hands on as it was
/// handed, whose segment keeps its coordinates. With `passes`, the view is
/// one that `findPassing` tests.
fn findHand(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, hand: u32, point: Point, wanted: if (passes) Wanted else Tape.Target.Flags, scale: f32) ?Hit {
    if (views.dirty[index].layout) return null;
    const tape = &views.tape[index];
    if (!passes and tape.hasPointerEvents()) return findHand(true, views, drawn, index, hand, point, .{ .flags = wanted }, scale);
    const scratch = tape.positionScratch() orelse return null;
    if (hand >= scratch.lifts.items.len) return null;
    const lift = scratch.lifts.items[hand];
    const passing: Passing = if (passes) .{ .tape = tape, .wanted = wanted } else undefined;
    const sought = if (passes) &passing else wanted;
    if (lift.proxy == position.none) return findAmong(passes, views, drawn, index, hand, point, sought, scale);
    if (!lift.is_fixed) return findProxy(passes, views, drawn, index, lift.proxy, point, sought, scale);
    return findHanded(passes, views, drawn, index, &scratch.proxies.items[lift.proxy], point, sought, scale);
}

/// Whether the last paint of `tape` followed its stacking contexts, as it
/// does for a tape that positions an element or floats one.
fn isStacked(tape: *const Tape) bool {
    const positions = tape.positionScratch() orelse return false;
    return (positions.records.items.len != 0 or positions.is_planned) and positions.rank.items.len == tape.nodes.len;
}

/// `findIn` for a view whose last paint gave it planes. Its elements that
/// no plane holds are hit as `findIn` hits them, and each of its 3D
/// contexts stands where its root element does. Out of line, so that a view
/// with no plane pays for none of it.
noinline fn findSpatial(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    const tape = &views.tape[index];
    if (isStacked(tape)) return findStackedSpatial(passes, views, drawn, index, point, sought, scale);
    const spatial = &drawn.spatial.items[views.segment[index]];
    const declared = tape.declaredTransforms();
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const targets = tape.targets.items;
    var reacher: Reacher = .{ .tape = tape, .point = point, .scale = scale };
    const hiding: Hiding = .of(views, drawn, index);
    const flags = flagsOf(passes, sought);

    // The element on top that no plane holds.
    var best: ?Hit = null;
    var best_node: u32 = 0;
    var i = targets.len;
    while (i != 0) {
        i -= 1;
        const node = targets[i].node;
        if (!targets[i].flags.hasAny(flags) or position.planeAround(declared, ends, node) != Tape.Transform.none) continue;
        if (hiding.contains(node) or (passes and sought.leavesOut(targets[i]))) continue;
        const at = reacher.reach(true, node) orelse continue;
        if (isOn(true, tape, node, at, scale, null)) {
            const found: Hit = .{ .view = index, .target = @intCast(i) };
            best = if (passes) sought.takerOf(views, index, node, found) else found;
            best_node = node;
            break;
        }
    }

    // A context that draws above it, the last first. The contexts are in
    // the order of their roots.
    var context = spatial.contexts.items.len;
    while (context != 0) {
        context -= 1;
        const root = nodeOfPlane(spatial, declared, spatial.contexts.items[context].root) orelse continue;
        if (best != null and root < best_node) break;
        // The scroll containers around the root move what the context
        // draws, and their clips cut it.
        const moved = reach(tape, root, point, scale) orelse continue;
        if (findInContext(passes, &hiding, views, drawn, index, spatial, @intCast(context), moved, sought, scale)) |hit| {
            best = hit;
            best_node = root;
            break;
        }
    }

    // A view mounted where no plane holds it, above both.
    var lowest_slot = best_node;
    var under: ?Hit = null;
    for (views.children[index].items) |child| {
        const slot = views.slot[child];
        if (slot < lowest_slot or position.planeAround(declared, ends, slot) != Tape.Transform.none) continue;
        const inside = slotPoint(tape, slot, reach(tape, slot, point, scale) orelse continue) orelse continue;
        if (findMounted(passes, &hiding, views, drawn, index, child, inside, sought, scale)) |hit| {
            under = hit;
            lowest_slot = slot;
        }
    }
    return under orelse best;
}

/// `findSpatial` for a view whose last paint followed its stacking
/// contexts, as `findAmong` hits one with no plane: the element hit is the
/// one with the highest place in the order of that paint, among its
/// elements that no plane holds, the views mounted where no plane holds
/// them and what the views in its slots handed it there, and each 3D
/// context, which stands at its root's place. A plane makes a stacking
/// context, so what it draws takes up the places right after its root's,
/// and nothing outside it comes between.
fn findStackedSpatial(comptime passes: bool, views: *const Views, drawn: *const scene.Scene, index: u32, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    const tape = &views.tape[index];
    const spatial = &drawn.spatial.items[views.segment[index]];
    const scratch = tape.positionScratch().?;
    const rank = scratch.rank.items;
    const declared = tape.declaredTransforms();
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const has_lifts = scratch.lifts.items.len != 0;
    const none = Tape.Transform.none;
    const hiding: Hiding = .of(views, drawn, index);
    const flags = flagsOf(passes, sought);

    var best: ?Hit = null;
    var best_place: u32 = 0;
    for (tape.targets.items, 0..) |target, i| {
        if (!target.flags.hasAny(flags)) continue;
        const place = rank[target.node];
        if (place == position.none or (best != null and place < best_place)) continue;
        if (has_lifts and scratch.liftOf(ends, target.node) != position.none) continue;
        if (position.planeAround(declared, ends, target.node) != none) continue;
        if (hiding.contains(target.node) or (passes and sought.leavesOut(target))) continue;
        const at = position.reach(tape, target.node, point, scale) orelse continue;
        if (isOn(true, tape, target.node, at, scale, null)) {
            const found: Hit = .{ .view = index, .target = @intCast(i) };
            best = if (passes) sought.takerOf(views, index, target.node, found) else found;
            best_place = place;
        }
    }
    var strays: position.Strays = .init(tape);
    while (strays.next()) |node| {
        const place = rank[node];
        if (place == position.none or (best != null and place <= best_place)) continue;
        if (has_lifts and scratch.liftOf(ends, node) != position.none) continue;
        if (position.planeAround(declared, ends, node) != none) continue;
        const at = position.reach(tape, node, point, scale) orelse continue;
        if (!isOn(true, tape, node, at, scale, null) or hiding.contains(node)) continue;
        best = takerAround(passes, views, drawn, index, node, null, sought) orelse continue;
        best_place = place;
    }
    for (spatial.contexts.items, 0..) |context, c| {
        const root = nodeOfPlane(spatial, declared, context.root) orelse continue;
        const place = rank[root];
        if (place == position.none or (best != null and place < best_place)) continue;
        // The clips that apply to the root move what the context draws, and
        // cut it.
        const moved = position.reach(tape, root, point, scale) orelse continue;
        if (findInContext(passes, &hiding, views, drawn, index, spatial, @intCast(c), moved, sought, scale)) |found| {
            best = found;
            best_place = place;
        }
    }
    for (views.children[index].items) |child| {
        const slot = views.slot[child];
        const place = rank[slot];
        if (place == position.none or (best != null and place < best_place)) continue;
        if (has_lifts and scratch.liftOf(ends, slot) != position.none) continue;
        if (position.planeAround(declared, ends, slot) != none) continue;
        const inside = slotPoint(tape, slot, position.reach(tape, slot, point, scale) orelse continue) orelse continue;
        if (findMounted(passes, &hiding, views, drawn, index, child, inside, sought, scale)) |found| {
            best = found;
            best_place = place;
        }
    }
    for (scratch.proxy_rank.items, scratch.proxies.items, 0..) |place, proxy, p| {
        if (place == position.none or (best != null and place < best_place)) continue;
        if (has_lifts and (scratch.liftOf(ends, proxy.node) != position.none or scratch.isHanded(@intCast(p)))) continue;
        // A `fixed` element a view handed stands outside every plane.
        if (!proxy.is_fixed and position.planeAround(declared, ends, proxy.node) != none) continue;
        if (findProxy(passes, views, drawn, index, @intCast(p), point, sought, scale)) |found| {
            best = found;
            best_place = place;
        }
    }
    return best;
}

/// The element of view `index`, which `hiding` is of, drawn in front at
/// `point` in 3D context `context` of its view, which `spatial` holds, where `point` is moved by
/// the scroll containers around the context's root. The pieces of the context
/// are tried from the front, each where its half-planes hold the point, and
/// the first that holds an element there wins. A plane that draws nothing of
/// its own has no piece, and its elements take the point where they are
/// nearer the viewer than what a piece holds there.
fn findInContext(comptime passes: bool, hiding: *const Hiding, views: *const Views, drawn: *const scene.Scene, index: u32, spatial: *const scene.Spatial, context: u32, point: Point, sought: Sought(passes), scale: f32) ?Hit {
    const which = spatial.contexts.items[context];
    const planes = spatial.planes.items;
    const device: Point = .{ .x = point.x * scale, .y = point.y * scale };
    var front: ?Hit = null;
    var front_depth = -std.math.inf(f32);
    var at = which.end_piece;
    while (at > which.first_piece) {
        at -= 1;
        const piece = spatial.pieces.items[at];
        const plane = planes[piece.plane];
        const local = into(plane.placed, device) orelse continue;
        const halves = spatial.half_planes.items[piece.first_half_plane..][0..piece.half_plane_len];
        const is_inside = for (halves) |half| {
            if (!half.holds(local.x, local.y)) break false;
        } else true;
        if (!is_inside) continue;
        if (findInPlane(passes, hiding, views, drawn, index, spatial, piece.plane, device, local, sought, scale)) |hit| {
            front = hit;
            front_depth = depthAt(plane.placed, local);
            break;
        }
    }
    var p = planes.len;
    while (p != 0) {
        p -= 1;
        const plane = planes[p];
        if (plane.context != context or (plane.outline.w > 0 and plane.outline.h > 0) or plane.isHidden()) continue;
        const local = into(plane.placed, device) orelse continue;
        const hit = findInPlane(passes, hiding, views, drawn, index, spatial, @intCast(p), device, local, sought, scale) orelse continue;
        const depth = depthAt(plane.placed, local);
        if (front == null or depth > front_depth) {
            front = hit;
            front_depth = depth;
        }
    }
    return front;
}

/// The element on top among those that plane `plane` of view `index`
/// draws, at the point `device` of the screen, which is `local` in the
/// plane: its own elements, those of the planes drawn flat into it, and the
/// views mounted in it.
fn findInPlane(comptime passes: bool, hiding: *const Hiding, views: *const Views, drawn: *const scene.Scene, index: u32, spatial: *const scene.Spatial, plane: u32, device: Point, local: Point, sought: Sought(passes), scale: f32) ?Hit {
    const tape = &views.tape[index];
    if (isStacked(tape)) return findInStackedPlane(passes, hiding, views, drawn, index, spatial, plane, device, local, sought, scale);
    const declared = tape.declaredTransforms();
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const record = recordOfPlane(spatial, declared, plane) orelse return null;
    const element = declared[record].node;
    const targets = tape.targets.items;
    const flags = flagsOf(passes, sought);
    var own: ?u32 = null;
    var lowest_slot = element;
    var i = targets.len;
    const has_outer = while (i != 0) {
        i -= 1;
        const node = targets[i].node;
        if (node >= ends[element]) continue;
        if (node < element) break true;
        if (!targets[i].flags.hasAny(flags) or hiding.contains(node) or (passes and sought.leavesOut(targets[i]))) continue;
        const at = pointIn(spatial, tape, plane, node, device, local) orelse continue;
        const reached = reachWithin(tape, node, at.point, scale, at.element) orelse continue;
        if (isOn(true, tape, node, reached, scale, at.spot)) {
            own = @intCast(i);
            lowest_slot = node;
            break false;
        }
    } else false;
    var under: ?Hit = null;
    // An element that a transform moves takes the pointer for one around it. The
    // plane's own is looked at where one may be and the loop above did not look
    // at it, and those inside where any is.
    const is_own_open = own == null and (has_outer or index != Core.root) and !isWanted(targets, i + @intFromBool(has_outer), element, flags);
    if (is_own_open or (record + 1 != declared.len and declared[record + 1].node < ends[element])) {
        if (findMoved(passes, hiding, views, drawn, index, spatial, plane, declared[record..], if (own == null) null else lowest_slot, device, local, sought, scale)) |moved| {
            under = moved.hit;
            lowest_slot = moved.node;
        }
    }
    for (views.children[index].items) |child| {
        const slot = views.slot[child];
        if (slot < lowest_slot or slot >= ends[element]) continue;
        const at = pointIn(spatial, tape, plane, slot, device, local) orelse continue;
        const inside = slotPoint(tape, slot, reachWithin(tape, slot, at.point, scale, at.element) orelse continue) orelse continue;
        if (findMounted(passes, hiding, views, drawn, index, child, inside, sought, scale)) |hit| {
            under = hit;
            lowest_slot = slot;
        }
    }
    if (under) |hit| return hit;
    const found: Hit = .{ .view = index, .target = own orelse return null };
    return if (passes) sought.takerOf(views, index, targets[found.target].node, found) else found;
}

/// Whether element `node` has one of `flags`, where `targets[first]` is the first
/// target from the element on.
fn isWanted(targets: []const Tape.Target, first: usize, node: u32, flags: Tape.Target.Flags) bool {
    return first != targets.len and targets[first].node == node and targets[first].flags.hasAny(flags);
}

/// The last of the elements that `moved` places, from the plane's own on, that
/// plane `plane` of view `index` draws at the point, after element `after` where
/// it is not null, and the element around it that takes the pointer for it. Out of
/// line, since few planes hold an element that is no target and moves.
noinline fn findMoved(comptime passes: bool, hiding: *const Hiding, views: *const Views, drawn: *const scene.Scene, index: u32, spatial: *const scene.Spatial, plane: u32, moved: []const Tape.Transform, after: ?u32, device: Point, local: Point, sought: Sought(passes), scale: f32) ?struct { node: u32, hit: Hit } {
    const tape = &views.tape[index];
    const end = tape.nodes.items(.end)[moved[0].node];
    var last = moved.len;
    while (last != 0) {
        last -= 1;
        const node = moved[last].node;
        if (node >= end) continue;
        if (after != null and node <= after.?) return null;
        const at = pointIn(spatial, tape, plane, node, device, local) orelse continue;
        const reached = reachWithin(tape, node, at.point, scale, at.element) orelse continue;
        if (!isOn(true, tape, node, reached, scale, at.spot) or hiding.contains(node)) continue;
        return .{ .node = node, .hit = takerAround(passes, views, drawn, index, node, null, sought) orelse continue };
    }
    return null;
}

/// `findInPlane` for a view whose last paint followed its stacking
/// contexts: the element hit is the one with the highest place in the
/// order of that paint among those the plane draws, each moved and cut by
/// the clips and sticky offsets inside its plane that apply to it, and
/// what the views in the plane's slots handed it stands at the place that
/// paint gave it.
fn findInStackedPlane(comptime passes: bool, hiding: *const Hiding, views: *const Views, drawn: *const scene.Scene, index: u32, spatial: *const scene.Spatial, plane: u32, device: Point, local: Point, sought: Sought(passes), scale: f32) ?Hit {
    const tape = &views.tape[index];
    const scratch = tape.positionScratch().?;
    const rank = scratch.rank.items;
    const declared = tape.declaredTransforms();
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const record = recordOfPlane(spatial, declared, plane) orelse return null;
    const element = declared[record].node;
    const flags = flagsOf(passes, sought);
    var best: ?Hit = null;
    var best_place: u32 = 0;
    for (tape.targets.items, 0..) |target, i| {
        if (target.node < element) continue;
        if (target.node >= ends[element]) break;
        if (!target.flags.hasAny(flags)) continue;
        const place = rank[target.node];
        if (place == position.none or (best != null and place < best_place)) continue;
        if (hiding.contains(target.node) or (passes and sought.leavesOut(target))) continue;
        const at = pointIn(spatial, tape, plane, target.node, device, local) orelse continue;
        const reached = position.reachWithin(tape, target.node, at.point, scale, at.element) orelse continue;
        if (isOn(true, tape, target.node, reached, scale, at.spot)) {
            const found: Hit = .{ .view = index, .target = @intCast(i) };
            best = if (passes) sought.takerOf(views, index, target.node, found) else found;
            best_place = place;
        }
    }
    var strays: position.Strays = .init(tape);
    var moved = record;
    while (strays.next() orelse nextMoved(declared, &moved)) |node| {
        if (node < element or node >= ends[element]) continue;
        const place = rank[node];
        if (place == position.none or (best != null and place <= best_place)) continue;
        const at = pointIn(spatial, tape, plane, node, device, local) orelse continue;
        const reached = position.reachWithin(tape, node, at.point, scale, at.element) orelse continue;
        if (!isOn(true, tape, node, reached, scale, at.spot) or hiding.contains(node)) continue;
        best = takerAround(passes, views, drawn, index, node, null, sought) orelse continue;
        best_place = place;
    }
    for (views.children[index].items) |child| {
        const slot = views.slot[child];
        if (slot < element or slot >= ends[element]) continue;
        const place = rank[slot];
        if (place == position.none or (best != null and place < best_place)) continue;
        const at = pointIn(spatial, tape, plane, slot, device, local) orelse continue;
        const inside = slotPoint(tape, slot, position.reachWithin(tape, slot, at.point, scale, at.element) orelse continue) orelse continue;
        if (findMounted(passes, hiding, views, drawn, index, child, inside, sought, scale)) |found| {
            best = found;
            best_place = place;
        }
    }
    for (scratch.proxy_rank.items, scratch.proxies.items) |place, *proxy| {
        if (proxy.is_fixed or proxy.node < element or proxy.node >= ends[element]) continue;
        if (place == position.none or (best != null and place < best_place)) continue;
        const at = pointIn(spatial, tape, plane, proxy.node, device, local) orelse continue;
        const reached = position.reachWithin(tape, proxy.node, at.point, scale, at.element) orelse continue;
        const in_slot = slotPoint(tape, proxy.node, reached) orelse continue;
        if (findHanded(passes, views, drawn, index, proxy, .{ .x = in_slot.x - proxy.origin.x, .y = in_slot.y - proxy.origin.y }, sought, scale)) |found| {
            best = found;
            best_place = place;
        }
    }
    return best;
}

/// A point in the plane that draws an element, and that plane's element.
const InPlane = struct {
    point: Point,
    /// The element of the plane, from which the clips inward cut what the
    /// plane draws in its own coordinates.
    element: u32,
    /// The column that the plane draws, or null for all of them.
    spot: ?css_fragments.Spot = null,
};

/// Where the point `device` of the screen falls in the plane of the
/// element at `node`, when sorted plane `plane` draws that element: in
/// `plane` itself, whose point it is `local`, or in a plane drawn flat into
/// it that shows. Null when the element is drawn in a piece of its own, or
/// in a plane that hides its back while it shows it, or in none of the
/// columns that `plane` draws.
fn pointIn(spatial: *const scene.Spatial, tape: *const Tape, plane: u32, node: u32, device: Point, local: Point) ?InPlane {
    const planes = spatial.planes.items;
    const declared = tape.declaredTransforms();
    const inner = position.planeAround(declared, tape.nodes.items(.end), node);
    if (inner == Tape.Transform.none) return null;
    var record = inner;
    while (!isPlaneOf(spatial, declared[record], plane)) {
        var fragments = scene.PlaneFragment.of(spatial.fragments.items, declared[record].plane);
        const held = fragments.next() orelse return null;
        // A plane its context sorts draws in pieces of its own.
        if (planes[held].context != scene.Plane.none or showsHiddenBack(planes, held)) return null;
        record = declared[record].outer;
        if (record == Tape.Transform.none) return null;
    }
    const element = declared[inner].node;
    if (inner == record) {
        const spot = spotOf(spatial, plane);
        if (spot) |shown| if (!css_fragments.isIn(tape, node, shown)) return null;
        return .{ .point = local, .element = element, .spot = spot };
    }
    var fragments = scene.PlaneFragment.of(spatial.fragments.items, declared[inner].plane);
    while (fragments.next()) |at| {
        const spot = spotOf(spatial, at);
        const point = into(planes[at].placed, device) orelse continue;
        if (spot) |shown| {
            var around = at;
            while (around != plane and around != scene.Plane.none) around = planes[around].outer;
            if (around != plane or !css_fragments.isIn(tape, node, shown)) continue;
            const fragment = css_fragments.fragmentIn(tape, node, shown);
            if (fragment) |rect| if (!contains(rect, point)) continue;
        }
        return .{ .point = point, .element = element, .spot = spot };
    }
    return null;
}

/// `reach` for an element inside the plane whose element is at `outermost`:
/// the offsets and clips of the scroll containers and boxes that clip from
/// `outermost` inward, which the plane draws in its own coordinates. Those
/// around it moved and cut the point before it came into the plane.
fn reachWithin(tape: *const Tape, node: u32, point: Point, scale: f32, outermost: u32) ?Point {
    const clips = tape.clips.items;
    if (clips.len == 0) return point;
    const innermost = tape.clipAround(node);
    var total: Point = .{};
    var around = innermost;
    while (around != Tape.Clip.none and clips[around].node >= outermost) : (around = clips[around].parent) {
        const placed = clips[around].placed(scale);
        total = .{ .x = total.x + placed.x, .y = total.y + placed.y };
    }
    var inside: Point = .{};
    var at = innermost;
    while (at != Tape.Clip.none and clips[at].node >= outermost) : (at = clips[at].parent) {
        const placed = clips[at].placed(scale);
        inside = .{ .x = inside.x + placed.x, .y = inside.y + placed.y };
        const seen: Point = .{ .x = point.x + total.x - inside.x, .y = point.y + total.y - inside.y };
        if (!isInClip(true, tape, &clips[at], seen)) return null;
    }
    return .{ .x = point.x + total.x, .y = point.y + total.y };
}

/// Whether plane `plane`, which a plane around it draws in paint order,
/// hides because its back faces the viewer, as `scene.emitContext` judges
/// it: by its own matrix when no context of its parent's holds it, and by
/// its matrix accumulated from the root of its flattened context
/// otherwise.
fn showsHiddenBack(planes: []const scene.Plane, plane: u32) bool {
    if (planes[plane].backface != .hidden) return false;
    var accumulated = planes[plane].matrix();
    var at = plane;
    while (planes[at].role == .participant) {
        at = planes[at].outer;
        accumulated = planes[at].matrix().times(accumulated);
    }
    return accumulated.showsBack();
}

/// The element whose plane is `plane`, as its view's last paint numbered
/// the planes.
fn nodeOfPlane(spatial: *const scene.Spatial, declared: []const Tape.Transform, plane: u32) ?u32 {
    return declared[recordOfPlane(spatial, declared, plane) orelse return null].node;
}

/// `nodeOfPlane` as an index into `declared`.
fn recordOfPlane(spatial: *const scene.Spatial, declared: []const Tape.Transform, plane: u32) ?usize {
    for (declared, 0..) |record, i| {
        if (record.role != .none and isPlaneOf(spatial, record, plane)) return i;
    }
    return null;
}

/// The element of `declared[at.*]`, with `at` moved on to the next, or null past
/// the last.
fn nextMoved(declared: []const Tape.Transform, at: *usize) ?u32 {
    if (at.* == declared.len) return null;
    defer at.* += 1;
    return declared[at.*].node;
}

/// Whether `plane` is the plane of the element of `record`, or that of one of
/// its fragments.
fn isPlaneOf(spatial: *const scene.Spatial, record: Tape.Transform, plane: u32) bool {
    var planes = scene.PlaneFragment.of(spatial.fragments.items, record.plane);
    while (planes.next()) |at| if (at == plane) return true;
    return false;
}

/// The column that plane `plane` draws, or null for all of them.
fn spotOf(spatial: *const scene.Spatial, plane: u32) ?css_fragments.Spot {
    return if (plane < spatial.fragments.items.len) spatial.fragments.items[plane].spot else null;
}

/// Where the point `device`, in device pixels from the view's origin,
/// falls in the plane that `placed` takes to the screen, or null when it
/// would be behind the viewer.
fn into(placed: space.Mat4, device: Point) ?Point {
    const local = space.Homography.of(placed).inverse().apply(device.x, device.y);
    if (!(local[2] > 0)) return null;
    return .{ .x = local[0] / local[2], .y = local[1] / local[2] };
}

/// How near the viewer the point `local` of the plane that `placed` takes
/// to the screen is: larger nearer, as the sort measures it.
fn depthAt(placed: space.Mat4, local: Point) f32 {
    const at = placed.timesVec4(.{ .x = local.x, .y = local.y, .z = 0, .w = 1 });
    return at.z / at.w;
}

/// Where `at`, in the coordinates of a view as the scroll containers
/// around the slot at `slot` move it, falls in the view that the slot
/// mounts, or null when the slot's own clip leaves it out.
fn slotPoint(tape: *const Tape, slot: u32, at: Point) ?Point {
    if (tape.clipOf(slot)) |clip| {
        if (!isInClip(true, tape, &tape.clips.items[clip], at)) return null;
    }
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[slot];
    const padding = nodes.items(.layout)[slot].padding;
    return .{ .x = at.x - rect.x - padding.left, .y = at.y - rect.y - padding.top };
}

/// Where `point`, in the coordinates of a view, falls among the rectangles
/// layout gave its tape, as seen by the element at `node`: moved by the
/// offsets of the scroll containers around the element. Null when the clip
/// of one of them, or of a box around the element that clips, leaves the
/// point out. `scale` is the window's, which places every offset.
pub fn reach(tape: *const Tape, node: u32, point: Point, scale: f32) ?Point {
    if (tape.clips.items.len == 0) return point;
    return reachInside(true, tape, tape.clipAround(node), point, scale);
}

/// `reach` for an element whose innermost clip around it is `innermost`,
/// which is all that the answer depends on. With `curves`, a clip that
/// rounds its padding edge cuts the point by its curve too.
fn reachInside(comptime curves: bool, tape: *const Tape, innermost: u32, point: Point, scale: f32) ?Point {
    const clips = tape.clips.items;
    var total: Point = .{};
    var around = innermost;
    while (around != Tape.Clip.none) : (around = clips[around].parent) {
        const placed = clips[around].placed(scale);
        total = .{ .x = total.x + placed.x, .y = total.y + placed.y };
    }
    // A clip's own rectangle moves with the containers around it alone.
    var inside: Point = .{};
    var at = innermost;
    while (at != Tape.Clip.none) : (at = clips[at].parent) {
        const placed = clips[at].placed(scale);
        inside = .{ .x = inside.x + placed.x, .y = inside.y + placed.y };
        const seen: Point = .{ .x = point.x + total.x - inside.x, .y = point.y + total.y - inside.y };
        if (!isInClip(curves, tape, &clips[at], seen)) return null;
    }
    return .{ .x = point.x + total.x, .y = point.y + total.y };
}

/// `reach` for the elements of one tape, keeping its last answer. Siblings
/// mostly stand in the same clips, and finding the clips again for each cost
/// most of a frame that scrolled a list of 64 rows.
const Reacher = struct {
    tape: *const Tape,
    point: Point,
    scale: f32,
    /// The innermost clip of the last answer, or null before the first.
    innermost: ?u32 = null,
    at: ?Point = null,

    fn reach(reacher: *Reacher, comptime curves: bool, node: u32) ?Point {
        const tape = reacher.tape;
        if (tape.clips.items.len == 0) return reacher.point;
        const innermost = tape.clipAround(node);
        if (reacher.innermost != innermost) {
            reacher.innermost = innermost;
            reacher.at = reachInside(curves, tape, innermost, reacher.point, reacher.scale);
        }
        return reacher.at;
    }
};

/// Where view `index` has its origin in the window, through the slots it
/// and the views above it are mounted in.
pub fn viewOrigin(core: *const Core, index: u32) Point {
    const views = core.views.slice();
    var origin: Point = .{};
    var at = index;
    while (at != Core.root) {
        const parent = views.items(.parent)[at];
        const slot = views.items(.slot)[at];
        const tape = &views.items(.tape)[parent];
        const rect = tape.nodes.items(.rect)[slot];
        const padding = tape.nodes.items(.layout)[slot].padding;
        const moved = shift(tape, slot, core.scene.scale);
        origin.x += (rect.x + padding.left) - moved.x;
        origin.y += (rect.y + padding.top) - moved.y;
        at = parent;
    }
    return origin;
}

/// Where the coordinates of element `node` of `tape` start in the window,
/// when its view's start at `origin`: there, but along an axis where the
/// window places a `fixed` element around it, at the window's own origin.
pub fn pastFixed(tape: *const Tape, node: u32, origin: Point) Point {
    const is_fixed = position.isAgainstWindow(tape, node);
    return .{ .x = if (is_fixed[0]) 0 else origin.x, .y = if (is_fixed[1]) 0 else origin.y };
}

/// How far the scroll containers around the element at `node` move it up
/// and to the left, all together, as the scene places them at `scale`, less
/// the offsets of the sticky elements around it or that it is. In a tape
/// that positions an element, only the clips that apply to it move it, as
/// `position.reach` has them.
pub fn shift(tape: *const Tape, node: u32, scale: f32) Point {
    if (tape.positionScratch()) |positions| {
        if (positions.records.items.len != 0) return position.shiftOf(tape, node, scale);
    }
    const clips = tape.clips.items;
    if (clips.len == 0) return .{};
    var total: Point = .{};
    var at = tape.clipAround(node);
    while (at != Tape.Clip.none) : (at = clips[at].parent) {
        const placed = clips[at].placed(scale);
        total = .{ .x = total.x + placed.x, .y = total.y + placed.y };
    }
    return total;
}

/// Where `point`, in window coordinates, falls in the element at `node` of
/// view `index`: from the top-left corner of its border box as layout
/// placed it, through the slots of the views it is mounted in, the scroll
/// containers and sticky elements that move it and the planes that draw it,
/// as the last frame drew them, and whether or not the point is on it. Null
/// where a plane would take the point from behind the viewer.
pub fn pointInElement(core: *const Core, index: u32, node: u32, point: Point) ?Point {
    const inside: PointIn = .of(core, index, point);
    return inside.element(node);
}

/// A point of the window in the coordinates of one view, for a caller that
/// asks `pointInElement` of many of its elements.
pub const PointIn = struct {
    views: Views,
    drawn: *const scene.Scene,
    index: u32,
    at: ?Point,

    pub fn of(core: *const Core, index: u32, point: Point) PointIn {
        const views: Views = .of(core);
        return .{ .views = views, .drawn = &core.scene, .index = index, .at = pointInView(&views, core.views.items(.parent), &core.scene, index, point) };
    }

    /// `pointInElement` for the element at `node` of the view.
    pub fn element(inside: *const PointIn, node: u32) ?Point {
        const at = inside.at orelse return null;
        const seen = pointAmongRects(&inside.views, inside.drawn, inside.index, node, at) orelse return null;
        const rect = inside.views.tape[inside.index].nodes.items(.rect)[node];
        return .{ .x = seen.x - rect.x, .y = seen.y - rect.y };
    }

    /// Whether the point is on the box of the element at `node` of the view,
    /// where the clips around it in the view show it.
    pub fn isOnBox(inside: *const PointIn, node: u32) bool {
        const at = inside.at orelse return false;
        const seen = pointAmongRects(&inside.views, inside.drawn, inside.index, node, at) orelse return false;
        if (!contains(inside.views.tape[inside.index].nodes.items(.rect)[node], seen)) return false;
        return shownAmongRects(&inside.views, inside.drawn, inside.index, node, at) != null;
    }

    /// Whether the clips in the view let the point through to the view that
    /// the slot at `node` mounts.
    pub fn isInSlot(inside: *const PointIn, node: u32) bool {
        return shownInSlot(&inside.views, inside.drawn, inside.index, node, inside.at orelse return false) != null;
    }
};

/// An element of a view.
pub const Element = struct {
    view: u32,
    node: u32,

    /// Whether `other` is inside the element or is the element, through the
    /// slots that mount the views between them.
    pub fn holds(element: Element, core: *const Core, other: Element) bool {
        const views = core.columns;
        var at = other;
        while (at.view != element.view) {
            const mounted = at.view;
            if (mounted == Core.root) return false;
            at = .{ .view = views.items(.parent)[mounted], .node = views.items(.slot)[mounted] };
        }
        return at.node >= element.node and at.node < views.items(.tape)[at.view].nodes.items(.end)[element.node];
    }

    /// Whether the last paint drew the element after `other`, by the stacking
    /// contexts of the innermost view that holds both.
    pub fn isOver(element: Element, core: *const Core, other: Element) bool {
        const views = core.columns;
        const parents = views.items(.parent);
        const slots = views.items(.slot);
        var a = element;
        var b = other;
        var a_depth = depthOf(parents, a.view);
        var b_depth = depthOf(parents, b.view);
        while (a.view != b.view) {
            const inner, const depth = if (a_depth >= b_depth) .{ &a, &a_depth } else .{ &b, &b_depth };
            const mounted = inner.view;
            inner.* = .{ .view = parents[mounted], .node = slots[mounted] };
            depth.* -= 1;
        }
        const tape = &views.items(.tape)[a.view];
        if (isStacked(tape)) {
            const ranks = tape.positionScratch().?.rank.items;
            if (ranks[a.node] != position.none and ranks[b.node] != position.none) return ranks[a.node] > ranks[b.node];
        }
        return a.node > b.node;
    }

    fn depthOf(parents: []const u32, index: u32) u32 {
        var depth: u32 = 0;
        var at = index;
        while (at != Core.root) : (at = parents[at]) depth += 1;
        return depth;
    }
};

/// Adds to `out` each element whose box holds `point`, in window coordinates,
/// where the last paint put it and its clips show it: those inside `from`, or
/// of the whole window for null. A view that shows nothing at the point adds
/// none where its slot is elsewhere.
pub fn findAll(core: *const Core, gpa: Allocator, point: Point, from: ?Element, out: *std.ArrayList(Element)) Allocator.Error!void {
    const search: All = .{ .gpa = gpa, .views = .of(core), .drawn = &core.scene, .out = out };
    const start = from orelse return search.addNodes(Core.root, 0, @intCast(search.views.tape[Core.root].nodes.len), point);
    const at = pointInView(&search.views, core.columns.items(.parent), &core.scene, start.view, point) orelse return;
    try search.addNodes(start.view, start.node, core.columns.items(.tape)[start.view].nodes.items(.end)[start.node], at);
}

const All = struct {
    gpa: Allocator,
    views: Views,
    drawn: *const scene.Scene,
    out: *std.ArrayList(Element),

    /// Whether view `index` may show something of its own at `at`.
    fn shows(search: *const All, index: u32, at: Point) bool {
        const segment = search.views.segment[index];
        if (contains(search.drawn.segments.items[segment].bounds, at)) return true;
        // They hold the ink alone of a text that a plane draws.
        if (hasPlanes(&search.views, search.drawn, index)) return true;
        // The bounds leave out what it hands to a view around it.
        const lifted = search.drawn.lifted.items;
        return segment < lifted.len and lifted[segment].hands.items.len != 0;
    }

    /// Adds the elements of view `index` from `first` up to `end` at `at`, in
    /// the view's coordinates.
    fn addNodes(search: *const All, index: u32, first: u32, end: u32, at: Point) Allocator.Error!void {
        if (search.views.dirty[index].layout) return;
        const tape = &search.views.tape[index];
        const nodes = tape.nodes.slice();
        const kinds = std.mem.sliceAsBytes(nodes.items(.kind));
        const rects = nodes.items(.rect);
        const payloads = nodes.items(.payload);
        var runs: Runs = .init(tape, first, end);
        var n = first;
        while (runs.next()) |run_end| : (n = run_end) {
            const seen = pointAmongRects(&search.views, search.drawn, index, n, at) orelse continue;
            while (n < run_end) {
                // Most elements neither hold the point nor mount a view.
                const slot = std.mem.findScalarPos(u8, kinds[0..run_end], n, @backingInt(Tape.Kind.slot)) orelse run_end;
                const until = @min(slot + 1, run_end);
                for (rects[n..until], n..) |rect, i| {
                    const node: u32 = @intCast(i);
                    if (contains(rect, seen) and shownAmongRects(&search.views, search.drawn, index, node, at) != null) try search.out.append(search.gpa, .{ .view = index, .node = node });
                }
                n = @intCast(until);
                if (slot == run_end) break;
                const child = payloads[slot];
                if (child < search.views.tape.len) try search.addMounted(index, @intCast(slot), child, at, seen);
            }
        }
    }

    /// Adds the elements at `at` of view `child`, which element `slot` of view
    /// `index` mounts. `seen` is where `at` falls among the rectangles there.
    fn addMounted(search: *const All, index: u32, slot: u32, child: u32, at: Point, seen: Point) Allocator.Error!void {
        const nodes = search.views.tape[index].nodes.slice();
        const rect = nodes.items(.rect)[slot];
        const padding = nodes.items(.layout)[slot].padding;
        const inside: Point = .{ .x = seen.x - rect.x - padding.left, .y = seen.y - rect.y - padding.top };
        const is_seen = contains(rect, seen) or search.shows(child, inside);
        // This passes over most views of a list.
        if (!is_seen and search.views.children[child].items.len == 0) return;
        if (shownInSlot(&search.views, search.drawn, index, slot, at) == null) return;
        if (is_seen) return search.addNodes(child, 0, @intCast(search.views.tape[child].nodes.len), inside);
        // A view mounted in it may reach past what it painted.
        for (search.views.children[child].items) |inner| {
            const within = search.views.slot[inner];
            try search.addMounted(child, within, inner, inside, pointAmongRects(&search.views, search.drawn, child, within, inside) orelse continue);
        }
    }
};

/// The elements of a tape in runs that the same scroll containers, sticky
/// elements and planes move, so that a point falls in one place among the
/// rectangles of a run.
const Runs = struct {
    ends: []const u32,
    clips: []const Tape.Clip,
    positions: []const Tape.Position,
    transforms: []const Tape.Transform,
    /// The first element of the next run, and one past the last of all.
    at: u32,
    end: u32,
    /// Where the elements that move what is inside them end, from the
    /// outermost in.
    open: [16]u32 = undefined,
    depth: usize = 0,
    /// One past the last element of a run too deep for `open`, whose elements
    /// come one at a time.
    single_until: u32 = 0,

    fn init(tape: *const Tape, first: u32, end: u32) Runs {
        const clips = tape.clips.items;
        const positions = if (tape.positionScratch()) |scratch| scratch.records.items else &.{};
        const transforms = tape.declaredTransforms();
        return .{
            .ends = tape.nodes.items(.end),
            .clips = clips[std.sort.lowerBound(Tape.Clip, clips, first, orderBy(Tape.Clip))..],
            .positions = positions[std.sort.lowerBound(Tape.Position, positions, first, orderBy(Tape.Position))..],
            .transforms = transforms[std.sort.lowerBound(Tape.Transform, transforms, first, orderBy(Tape.Transform))..],
            .at = first,
            .end = end,
        };
    }

    fn orderBy(comptime T: type) fn (u32, T) std.math.Order {
        return struct {
            fn order(node: u32, record: T) std.math.Order {
                return std.math.order(node, record.node);
            }
        }.order;
    }

    /// One past the last element of the next run, or null after the last.
    fn next(runs: *Runs) ?u32 {
        const at = runs.at;
        if (at >= runs.end) return null;
        while (runs.depth != 0 and runs.open[runs.depth - 1] <= at) runs.depth -= 1;
        // A clip moves what is inside its element, and not the element.
        while (runs.clips.len != 0 and runs.clips[0].node < at) runs.enter(&runs.clips);
        while (runs.positions.len != 0 and (!moves(runs.positions[0]) or runs.positions[0].node <= at)) {
            if (moves(runs.positions[0])) runs.enter(&runs.positions) else runs.positions = runs.positions[1..];
        }
        while (runs.transforms.len != 0 and runs.transforms[0].node <= at) runs.enter(&runs.transforms);
        var end = runs.end;
        if (runs.depth != 0) end = @min(end, runs.open[runs.depth - 1]);
        if (runs.clips.len != 0) end = @min(end, runs.clips[0].node + 1);
        if (runs.positions.len != 0) end = @min(end, runs.positions[0].node);
        if (runs.transforms.len != 0) end = @min(end, runs.transforms[0].node);
        if (at < runs.single_until) end = at + 1;
        runs.at = end;
        return end;
    }

    /// Whether an element with `record` moves otherwise than what is around it.
    fn moves(record: Tape.Position) bool {
        return switch (record.position) {
            .static, .relative => false,
            .absolute, .fixed, .anchored, .sticky => true,
        };
    }

    /// Takes the first of `records`, whose element's inside starts here.
    fn enter(runs: *Runs, records: anytype) void {
        const end = runs.ends[records.*[0].node];
        records.* = records.*[1..];
        if (end <= runs.at) return;
        if (runs.depth == runs.open.len) {
            runs.single_until = @max(runs.single_until, end);
        } else {
            runs.open[runs.depth] = end;
            runs.depth += 1;
        }
    }
};

/// Where `point`, in window coordinates, falls in the coordinates of view
/// `index`, through the slots it and the views above it are mounted in.
fn pointInView(views: *const Views, parents: []const u32, drawn: *const scene.Scene, index: u32, point: Point) ?Point {
    if (index == Core.root) return point;
    const parent = parents[index];
    const slot = views.slot[index];
    const outer = pointInView(views, parents, drawn, parent, point) orelse return null;
    const seen = pointAmongRects(views, drawn, parent, slot, outer) orelse return null;
    const nodes = views.tape[parent].nodes.slice();
    const rect = nodes.items(.rect)[slot];
    const padding = nodes.items(.layout)[slot].padding;
    return .{ .x = seen.x - rect.x - padding.left, .y = seen.y - rect.y - padding.top };
}

/// Where `point`, in the coordinates of view `index`, falls among the
/// rectangles layout gave its tape, as the element at `node` sees it: moved
/// by what `shift` holds, and for an element inside a plane, taken into the
/// plane through the inverse of its matrix on screen, as `findSpatial` takes
/// a point there, with no clip to leave it out.
fn pointAmongRects(views: *const Views, drawn: *const scene.Scene, index: u32, node: u32, point: Point) ?Point {
    const tape = &views.tape[index];
    const scale = drawn.scale;
    const segment = views.segment[index];
    if (segment < drawn.spatial.items.len and drawn.spatial.items[segment].planes.items.len != 0) {
        const declared = tape.declaredTransforms();
        const ends = tape.nodes.items(.end);
        const record = position.planeAround(declared, ends, node);
        if (record != Tape.Transform.none) {
            const spatial = &drawn.spatial.items[segment];
            const planes = spatial.planes.items;
            // The last fragment stands for an element that is broken.
            var fragments = scene.PlaneFragment.of(spatial.fragments.items, declared[record].plane);
            const plane = fragments.next() orelse return null;
            if (plane >= planes.len) return null;
            var outermost = plane;
            while (planes[outermost].outer != scene.Plane.none) outermost = planes[outermost].outer;
            const root = nodeOfPlane(spatial, declared, outermost) orelse return null;
            const moved = shift(tape, root, scale);
            const device: Point = .{ .x = (point.x + moved.x) * scale, .y = (point.y + moved.y) * scale };
            const local = into(planes[plane].placed, device) orelse return null;
            const within = shiftWithin(tape, node, scale, declared[record].node);
            return .{ .x = local.x + within.x, .y = local.y + within.y };
        }
    }
    const moved = shift(tape, node, scale);
    return .{ .x = point.x + moved.x, .y = point.y + moved.y };
}

/// `pointAmongRects`, or null where a clip around the element at `node` of the
/// view leaves the point out. Each plane around the element cuts what it holds
/// in its own coordinates.
fn shownAmongRects(views: *const Views, drawn: *const scene.Scene, index: u32, node: u32, point: Point) ?Point {
    const tape = &views.tape[index];
    const scale = drawn.scale;
    const declared = tape.declaredTransforms();
    var record = if (hasPlanes(views, drawn, index)) position.planeAround(declared, tape.nodes.items(.end), node) else Tape.Transform.none;
    if (record == Tape.Transform.none) return reachFrom(tape, node, point, scale, position.none);
    const spatial = &drawn.spatial.items[views.segment[index]];
    var outermost = record;
    while (declared[outermost].outer != Tape.Transform.none) outermost = declared[outermost].outer;
    const root = reachFrom(tape, declared[outermost].node, point, scale, position.none) orelse return null;
    const device: Point = .{ .x = root.x * scale, .y = root.y * scale };
    var seen: ?Point = null;
    var at = node;
    while (record != Tape.Transform.none) : (record = declared[record].outer) {
        // The last fragment stands for an element that is broken.
        var fragments = scene.PlaneFragment.of(spatial.fragments.items, declared[record].plane);
        const plane = fragments.next() orelse return null;
        if (plane >= spatial.planes.items.len) return null;
        const local = into(spatial.planes.items[plane].placed, device) orelse return null;
        const reached = reachFrom(tape, at, local, scale, declared[record].node) orelse return null;
        seen = seen orelse reached;
        at = declared[record].node;
    }
    return seen;
}

/// `shownAmongRects` in the view that the slot at `node` mounts, or null where
/// the slot's own clip leaves the point out too.
fn shownInSlot(views: *const Views, drawn: *const scene.Scene, index: u32, node: u32, point: Point) ?Point {
    return slotPoint(&views.tape[index], node, shownAmongRects(views, drawn, index, node, point) orelse return null);
}

/// `reach` for a tape that may position an element, inside the plane of the
/// element at `outermost`, or with `outermost` of `none`, in the view.
fn reachFrom(tape: *const Tape, node: u32, point: Point, scale: f32, outermost: u32) ?Point {
    if (tape.positionScratch()) |positions| {
        if (positions.records.items.len != 0) return position.reachWithin(tape, node, point, scale, outermost);
    }
    return if (outermost == position.none) reach(tape, node, point, scale) else reachWithin(tape, node, point, scale, outermost);
}

/// How far the scroll containers from the element at `outermost` inward
/// move the element at `node`, all together, as `reachWithin` moves a point
/// with no clip to leave it out.
fn shiftWithin(tape: *const Tape, node: u32, scale: f32, outermost: u32) Point {
    if (tape.positionScratch()) |positions| {
        if (positions.records.items.len != 0) return position.shiftWithin(tape, node, scale, outermost);
    }
    const clips = tape.clips.items;
    if (clips.len == 0) return .{};
    var total: Point = .{};
    var around = tape.clipAround(node);
    while (around != Tape.Clip.none and clips[around].node >= outermost) : (around = clips[around].parent) {
        const placed = clips[around].placed(scale);
        total = .{ .x = total.x + placed.x, .y = total.y + placed.y };
    }
    return total;
}

/// Whether clip `clip` of `tape` lets `point` through: its rectangle holds
/// it, and with `curves`, where its element rounds its padding edge, the
/// curve does too, as css-backgrounds-3 §corner-clipping cuts the pointer
/// as it cuts what shows. A test of a tape that no rounded clip marked
/// passes `false`, and is the test of the rectangle alone.
fn isInClip(comptime curves: bool, tape: *const Tape, clip: *const Tape.Clip, point: Point) bool {
    return contains(clip.rect, point) and (!curves or clip.isInCurve(tape, point));
}

/// Whether `point` is in `rect`. The right and bottom edges belong to
/// whatever starts there, so two elements side by side share no point.
fn contains(rect: Rect, point: Point) bool {
    return point.x >= rect.x and point.x < rect.x + rect.w and
        point.y >= rect.y and point.y < rect.y + rect.h;
}

/// The key of the element `hit` names.
pub fn keyOf(core: *const Core, hit: Hit) Tape.Key {
    const tape = &core.columns.items(.tape)[hit.view];
    return tape.nodes.items(.key)[tape.targets.items[hit.target].node];
}

/// Walks from an element out to the window, through the elements it is
/// declared inside and the slots its view and the views above are mounted
/// in. It yields those that have a target, the element itself first.
pub const Ancestors = struct {
    views: Rows.Slice,
    view: u32,
    /// The element to look at next. Null when the walk is over.
    node: ?u32,

    pub fn init(core: *const Core, hit: Hit) Ancestors {
        const views = core.columns;
        return .{ .views = views, .view = hit.view, .node = views.items(.tape)[hit.view].targets.items[hit.target].node };
    }

    /// Returns the next target on the way out, or null past the outermost.
    pub fn next(ancestors: *Ancestors) ?Hit {
        const views = ancestors.views;
        while (ancestors.node) |node| {
            const index = ancestors.view;
            const tape = &views.items(.tape)[index];
            // A view whose body failed halfway has a slot its tape lacks.
            if (node >= tape.nodes.len) break;
            const parent = tape.nodes.items(.parent)[node];
            if (parent != node) {
                ancestors.node = parent;
            } else if (index == Core.root) {
                ancestors.node = null;
            } else {
                ancestors.node = views.items(.slot)[index];
                ancestors.view = views.items(.parent)[index];
            }
            if (tape.targetOf(node)) |target| return .{ .view = index, .target = target };
        }
        ancestors.node = null;
        return null;
    }
};

const testing = std.testing;
const Ui = @import("Ui.zig");
const classesOf = @import("css/cascade/examples.zig").classes;
const TestWindow = @import("testing.zig").Window;
const pointer = Tape.Target.Flags.pointer;

/// The key of the first element of the root view, which every test here
/// declares without an id.
const top = Tape.hashKey(Core.root_key, .none, 0);

fn keyAt(core: *const Core, x: f32, y: f32) ?Tape.Key {
    const hit = find(core, .{ .x = x, .y = y }, pointer) orelse return null;
    return keyOf(core, hit);
}

fn named(parent: Tape.Key, comptime name: []const u8) Tape.Key {
    return Tape.hashKey(parent, .named(name), 0);
}

/// A clickable panel with a clickable button and a plain label inside, and
/// a strip beside it that has a hover look.
const Panel = struct {
    pub const Props = struct {};

    pub fn render(_: *Panel, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        {
            const panel = ui.open(.{ .id = .named("panel"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .padding = .all(10), .gap = 10, .clickable = true });
            defer ui.close(panel);
            ui.close(ui.open(.{ .id = .named("button"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true }));
            ui.close(ui.open(.{ .id = .named("label"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = .rgb(0x333333) }));
        }
        ui.close(ui.open(.{ .id = .named("strip"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 100 }, .hover = .{ .background = .rgb(0x444444) } }));
    }
};

/// A box that takes clicks, 100 tall, in two columns 100 wide and 60 tall.
const Columned = struct {
    pub const Props = struct { transform: ?Mat4 = null };

    const lengths: style.Lengths = .{ .columns = .{ .column_count = 2, .column_fill = .auto } };

    pub fn render(_: *Columned, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &lengths });
        defer ui.close(page);
        const box = ui.open(.{ .id = .named("broken"), .display = .block, .height = .{ .fixed = 100 }, .clickable = true, .transform = props.transform });
        defer ui.close(box);
    }
};

test "a box that is broken across columns is hit on its fragments and not between them" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Columned, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const key = (try w.find(.{ .id = .named("broken") })).key;
    const core = &w.window.core;
    try testing.expectEqual(key, keyAt(core, 50, 50));
    try testing.expectEqual(key, keyAt(core, 150, 30));
    try testing.expectEqual(null, keyAt(core, 150, 50));
    try testing.expectEqual(null, keyAt(core, 50, 70));
}

/// An inline box in two columns 100 wide and 60 tall, which holds an absolute
/// box that takes clicks, 40 by 50.
const OutInColumns = struct {
    pub const Props = struct {};

    pub fn render(_: *OutInColumns, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Columned.lengths });
        defer ui.close(page);
        const paragraph = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(paragraph);
        const span = ui.open(.{ .display = .@"inline", .position = .relative });
        defer ui.close(span);
        ui.close(ui.open(.{ .id = .named("out"), .display = .block, .position = .absolute, .width = .{ .fixed = 40 }, .height = .{ .fixed = 50 }, .clickable = true }));
        ui.write("aa", .{ .size = 20, .line_height = 20 });
    }
};

test "a box out of flow in an inline box is hit on all of it in a tape with columns" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(OutInColumns, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const key = (try w.find(.{ .id = .named("out") })).key;
    const core = &w.window.core;
    try testing.expectEqual(key, keyAt(core, 35, 45));
    try testing.expectEqual(null, keyAt(core, 45, 45));
}

test "a turned box that is broken is hit where each of its fragments shows (css-break-3 §5.4.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Columned, .{ .transform = .rotationZ(std.math.pi / 2.0) }, .{ .size = .{ .w = 300, .h = 200 } });
    const key = (try w.find(.{ .id = .named("broken") })).key;
    const core = &w.window.core;
    // The first is 100 by 60 about (50, 30), the second 100 by 40 about
    // (150, 20).
    try testing.expectEqual(key, keyAt(core, 50, 75));
    try testing.expectEqual(null, keyAt(core, 10, 30));
    try testing.expectEqual(key, keyAt(core, 150, 65));
    try testing.expectEqual(null, keyAt(core, 110, 20));
}

test "the element under a point is the innermost one that takes the pointer" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const panel = named(top, "panel");

    try testing.expectEqual(named(panel, "button"), keyAt(core, 20, 15));
    try testing.expectEqual(panel, keyAt(core, 5, 5));
    try testing.expectEqual(panel, keyAt(core, 60, 15));
    try testing.expectEqual(panel, keyAt(core, 20, 50));
    try testing.expectEqual(named(top, "strip"), keyAt(core, 110, 50));
    try testing.expectEqual(null, keyAt(core, 150, 50));
}

test "an edge belongs to the element that starts there, and a point outside the window hits nothing" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;

    try testing.expectEqual(named(top, "panel"), keyAt(core, 99.5, 50));
    try testing.expectEqual(named(top, "strip"), keyAt(core, 100, 50));
    try testing.expectEqual(null, keyAt(core, 130, 50));
    try testing.expectEqual(named(top, "panel"), keyAt(core, 0, 0));
    try testing.expectEqual(null, keyAt(core, -1, 50));
    try testing.expectEqual(null, keyAt(core, 50, 100));
}

test "no element is hit before the first frame lays the window out" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{});
    defer window.deinit();
    try testing.expectEqual(null, keyAt(&window.core, 20, 15));
}

test "a tape that was rebuilt and not laid out yet is not hit, whatever its rectangles hold" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Panel, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const rects = try gpa.dupe(Rect, core.tapeOf(Core.root).nodes.items(.rect));
    defer gpa.free(rects);

    // A frame that fails after its bodies ran leaves the tape like this. A
    // release build leaves the old rectangles in place, as written here.
    window.invalidate();
    try core.render();
    @memcpy(core.tapeOf(Core.root).nodes.items(.rect), rects);
    try testing.expectEqual(null, keyAt(core, 20, 15));

    try window.frame();
    try testing.expectEqual(named(named(top, "panel"), "button"), keyAt(core, 20, 15));
}

test "a body that ran out of memory halfway leaves nothing to hit" {
    const Buttons = struct {
        pub const Props = struct { count: *const u32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const column = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(column);
            for (0..props.count.*) |i| {
                ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 40 }, .height = .{ .fixed = 2 }, .clickable = true }));
            }
        }
    };

    const gpa = testing.allocator;
    var failing: testing.FailingAllocator = .init(gpa, .{});
    var count: u32 = 2;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Buttons, .{ .count = &count }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const first = Tape.hashKey(top, .index(0), 0);
    try testing.expectEqual(first, keyAt(core, 10, 1));
    const rects = try gpa.dupe(Rect, core.tapeOf(Core.root).nodes.items(.rect));
    defer gpa.free(rects);

    count = 40;
    failing.fail_index = failing.alloc_index;
    window.invalidate();
    try testing.expectError(error.OutOfMemory, window.frame());
    // What a release build leaves: the first elements, where they were.
    const kept = core.tapeOf(Core.root).nodes.items(.rect);
    try testing.expect(kept.len >= rects.len);
    @memcpy(kept[0..rects.len], rects);
    try testing.expectEqual(null, keyAt(core, 10, 1));

    failing.fail_index = std.math.maxInt(usize);
    try window.frame();
    try testing.expectEqual(first, keyAt(core, 10, 1));
}

test "a hit test looks only at the flags it is asked for" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;

    try testing.expectEqual(null, find(core, .{ .x = 110, .y = 50 }, .{ .clickable = true }));
    const strip = find(core, .{ .x = 110, .y = 50 }, .{ .hover = true }).?;
    try testing.expectEqual(named(top, "strip"), keyOf(core, strip));
    try testing.expectEqual(null, find(core, .{ .x = 20, .y = 15 }, .{ .hover = true }));
}

/// A column whose first child is too tall for it, so that the child runs
/// over the element declared after the column.
const Overflow = struct {
    pub const Props = struct { later_takes_pointer: bool };

    pub fn render(_: *Overflow, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        {
            const short = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 } });
            defer ui.close(short);
            ui.close(ui.open(.{ .id = .named("tall"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true }));
        }
        ui.close(ui.open(.{ .id = .named("later"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .clickable = props.later_takes_pointer, .background = .rgb(0x555555) }));
    }
};

test "of two elements that overlap, the one declared later is on top" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Overflow, .{ .later_takes_pointer = true }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const tall = named(Tape.hashKey(top, .none, 0), "tall");

    try testing.expectEqual(tall, keyAt(core, 10, 10));
    try testing.expectEqual(named(top, "later"), keyAt(core, 10, 30));
    try testing.expectEqual(tall, keyAt(core, 10, 45));
}

test "an element that does not take the pointer leaves it to the one under it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Overflow, .{ .later_takes_pointer = false }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(named(Tape.hashKey(top, .none, 0), "tall"), keyAt(&window.core, 10, 30));
}

/// A clickable slot with padding, a view in it that is too tall for it, and
/// an element after the slot that the view runs over.
const Host = struct {
    pub const Props = struct {};

    pub fn render(_: *Host, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(column);
        ui.close(ui.open(.{ .id = .named("before"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 }, .clickable = true }));
        _ = ui.mount(Guest, .{}, .{ .id = .named("slot"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 30 }, .padding = .all(5), .clickable = true });
        ui.close(ui.open(.{ .id = .named("after"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 }, .clickable = true }));
    }

    const Guest = struct {
        pub const Props = struct {};

        pub fn render(_: *Guest, ui: *Ui, _: Guest.Props) !void {
            const frame = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 60 } });
            defer ui.close(frame);
            ui.close(ui.open(.{ .id = .named("inner"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 60 }, .hover = .{ .background = .rgb(0x666666) } }));
        }
    };
};

test "a view's elements are hit where its slot stands among its parent's" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Host, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const slot = named(top, "slot");
    const inner = named(Tape.hashKey(Tape.viewKey(slot), .none, 0), "inner");

    try testing.expectEqual(named(top, "before"), keyAt(core, 12, 12));
    try testing.expectEqual(slot, keyAt(core, 12, 22));
    try testing.expectEqual(inner, keyAt(core, 20, 30));
    try testing.expectEqual(slot, keyAt(core, 14, 30));
    try testing.expectEqual(inner, keyAt(core, 15, 30));
    try testing.expectEqual(inner, keyAt(core, 34, 30));
    try testing.expectEqual(slot, keyAt(core, 35, 30));
    try testing.expectEqual(slot, keyAt(core, 20, 24));
    try testing.expectEqual(inner, keyAt(core, 20, 25));
    try testing.expectEqual(slot, keyAt(core, 50, 30));
    try testing.expectEqual(named(top, "after"), keyAt(core, 20, 55));
    try testing.expectEqual(inner, keyAt(core, 20, 70));
    try testing.expectEqual(null, keyAt(core, 50, 70));
}

/// A slot 10 high whose view runs past it: a painted strip, then, below
/// the slot, a clickable box that paints nothing.
const Spill = struct {
    pub const Props = struct {};

    pub fn render(_: *Spill, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner"), .width = .fill, .height = .{ .fixed = 10 } });
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            const column = ui.open(.{ .width = .fill });
            defer ui.close(column);
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .background = .rgb(0x333333) }));
            ui.close(ui.open(.{ .id = .named("ghost"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true }));
        }
    };
};

test "an element that paints nothing, of a view that runs past its slot, is hit where it stands" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Spill, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const inner = named(top, "inner");
    const column = Tape.hashKey(Tape.viewKey(inner), .none, 0);
    try testing.expectEqual(named(column, "ghost"), keyAt(core, 5, 15));
    try testing.expectEqual(null, keyAt(core, 25, 15));
    try testing.expectEqual(null, keyAt(core, 5, 35));
}

/// A box that takes clicks around one that does not, of the class `inner`,
/// or around a view that is one, before another that takes clicks.
const Hanging = struct {
    pub const Props = struct { has_view: bool = false };

    pub fn render(_: *Hanging, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill, .classes = classesOf(&.{"root"}) });
        defer ui.close(root);
        {
            const box = ui.open(.{ .id = .named("box"), .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true, .classes = classesOf(&.{"box"}) });
            defer ui.close(box);
            if (props.has_view) _ = ui.mount(Inner, .{}, .{}) else ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .classes = classesOf(&.{"inner"}) }));
        }
        ui.close(ui.open(.{ .id = .named("after"), .display = .block, .width = .{ .fixed = 50 }, .height = .{ .fixed = 60 }, .clickable = true, .classes = classesOf(&.{"after"}) }));
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            const root = ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .classes = classesOf(&.{"port"}) });
            defer ui.close(root);
            ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .classes = classesOf(&.{"inner"}) }));
        }
    };
};

test "the pointer on what stands outside an element is on the element, where nothing is over it (selectors-4 §9.1)" {
    const box = named(top, "box");
    const after = named(top, "after");
    const Case = struct {
        sheet: []const u8,
        /// What is at each point, and there where a view holds the inner box,
        /// which paints it at its slot.
        keys: [4]?Tape.Key,
        in_view: ?[4]?Tape.Key = null,
    };
    for ([_]Case{
        // The next box is over what overflows.
        .{ .sheet = "", .keys = .{ box, after, box, null } },
        .{ .sheet = ".inner { position: relative }", .keys = .{ box, box, box, null } },
        .{ .sheet = ".inner { position: absolute; top: 0; left: 0 } .root { position: relative }", .keys = .{ box, box, box, null } },
        .{ .sheet = ".inner { position: absolute; top: 0; left: 0; z-index: -1 }", .keys = .{ box, after, box, null } },
        .{ .sheet = ".inner { position: fixed; top: 0; left: 0 }", .keys = .{ box, box, box, null } },
        .{ .sheet = ".inner { translate: 0px 0px }", .keys = .{ box, box, box, null }, .in_view = .{ box, after, box, null } },
        .{ .sheet = ".inner { translate: 0px 20px; background: teal }", .keys = .{ box, box, box, box }, .in_view = .{ box, after, box, box } },
        .{ .sheet = ".inner { position: relative; translate: 0px 20px; background: teal }", .keys = .{ box, box, box, box }, .in_view = .{ box, after, box, box } },
        .{ .sheet = ".box { translate: 0px 20px }", .keys = .{ null, box, box, box } },
        .{ .sheet = ".box { position: relative; translate: 0px 20px }", .keys = .{ null, box, box, box } },
        // The inner box moves inside the plane of the box that moves.
        .{ .sheet = ".box { translate: 0px 20px } .inner { translate: 0px 5px }", .keys = .{ null, box, box, box } },
        .{ .sheet = ".root { translate: 0px 0px } .inner { translate: 0px 20px; background: teal }", .keys = .{ box, box, box, box }, .in_view = .{ box, after, box, box } },
        .{ .sheet = ".inner { visibility: hidden }", .keys = .{ box, after, null, null } },
        .{ .sheet = ".inner { pointer-events: none }", .keys = .{ box, after, null, null } },
        .{ .sheet = ".inner { position: relative; pointer-events: none }", .keys = .{ box, after, null, null } },
        .{ .sheet = ".box { overflow: hidden }", .keys = .{ box, after, null, null } },
        .{ .sheet = ".box { overflow: hidden } .inner { position: absolute; top: 0; left: 0 }", .keys = .{ box, box, box, null }, .in_view = .{ box, after, null, null } },
    }) |case| for ([_]bool{ false, true }) |has_view| {
        errdefer std.debug.print("{s}{s}\n", .{ case.sheet, if (has_view) " in a view" else "" });
        var window: TestWindow = try .init(testing.allocator, testing.io, Hanging, .{ .has_view = has_view }, .{ .sheet = case.sheet });
        defer window.deinit();
        try window.frame();
        const points = [_]Point{ .{ .x = 30, .y = 10 }, .{ .x = 30, .y = 30 }, .{ .x = 55, .y = 30 }, .{ .x = 55, .y = 50 } };
        for (points, if (has_view) case.in_view orelse case.keys else case.keys) |at, key| {
            errdefer std.debug.print("at {d}, {d}\n", .{ at.x, at.y });
            try testing.expectEqual(key, keyAt(&window.core, at.x, at.y));
        }
    };
}

test "the pointer on what is higher than a row, a column, a grid or a block around it is on that element" {
    const box = named(top, "box");
    const layouts = [_][]const u8{
        "",
        ".root, .box, .port, .inner { display: flex !important; flex-direction: row }",
        ".root, .box, .port, .inner { display: flex !important; flex-direction: column }",
        ".root, .box, .port, .inner { display: grid !important }",
        ".root { display: flex !important; flex-direction: column }",
    };
    // Beside the box, under it, and past its corner.
    const points = [_]Point{ .{ .x = 55, .y = 5 }, .{ .x = 5, .y = 30 }, .{ .x = 55, .y = 30 } };
    for (layouts) |layout| for ([_][]const u8{ "", ".inner { width: 20px !important }", ".box { overflow: hidden }" }, [_][3]?Tape.Key{
        .{ box, box, box },
        .{ null, box, null },
        .{ null, null, null },
    }) |size, keys| for ([_]bool{ false, true }) |has_view| {
        errdefer std.debug.print("{s} {s}{s}\n", .{ layout, size, if (has_view) " in a view" else "" });
        const sheet = try testing.allocator.print("{s} {s} .inner {{ flex: none }} .after {{ display: none !important }}", .{ layout, size });
        defer testing.allocator.free(sheet);
        var window: TestWindow = try .init(testing.allocator, testing.io, Hanging, .{ .has_view = has_view }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for (points, keys) |at, key| {
            errdefer std.debug.print("at {d}, {d}\n", .{ at.x, at.y });
            try testing.expectEqual(key, keyAt(&window.core, at.x, at.y));
        }
    };
}

test "the ancestors of a hit are its own target and those around it, through the slots of its views" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Host, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const slot = named(top, "slot");

    var ancestors: Ancestors = .init(core, find(core, .{ .x = 20, .y = 30 }, pointer).?);
    try testing.expectEqual(named(Tape.hashKey(Tape.viewKey(slot), .none, 0), "inner"), keyOf(core, ancestors.next().?));
    try testing.expectEqual(slot, keyOf(core, ancestors.next().?));
    try testing.expectEqual(null, ancestors.next());
    try testing.expectEqual(null, ancestors.next());

    ancestors = .init(core, find(core, .{ .x = 12, .y = 12 }, pointer).?);
    try testing.expectEqual(named(top, "before"), keyOf(core, ancestors.next().?));
    try testing.expectEqual(null, ancestors.next());
}

const Harness = @import("testing.zig").Harness;
const Mat4 = space.Mat4;

/// Two clickable panels that pass through each other inside a stage seen
/// through a perspective, each counting its clicks.
const Crossing = struct {
    pub const Props = struct { clicks: *[2]u32 };

    pub fn render(_: *Crossing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600 });
        defer ui.close(page);
        const stage = ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 140 }, .transform_style = .preserve_3d, .transform = Mat4.rotationX(-0.3).times(.rotationY(0.25)) });
        defer ui.close(stage);
        // The second panel is laid out under the first, and its transform
        // moves it up onto the first.
        const turns = [2]Mat4{ .rotationY(0.75), Mat4.translation(.{ .x = 0, .y = -140, .z = 0 }).times(.rotationY(-0.75)) };
        for (turns, 0..) |turn, i| {
            const panel = ui.open(.{ .id = .index(i), .width = .{ .fixed = 200 }, .height = .{ .fixed = 140 }, .background = .rgb(0x3060c0), .transform = turn, .clickable = true });
            defer ui.close(panel);
            if (ui.wasClicked(panel)) props.clicks[i] += 1;
        }
    }
};

/// A point of the window where both panels of the root view's context lie
/// under it, at least 6 units inside each, and the panel `front` lies
/// nearer the viewer than the other by more than 2 pixels of depth.
fn whereInFront(core: *const Core, front: usize) ?Point {
    const spatial = &core.scene.spatial.items[core.views.items(.segment)[Core.root]];
    var panels: [2]scene.Plane = undefined;
    var count: usize = 0;
    for (spatial.planes.items) |plane| {
        if (plane.role != .participant) continue;
        panels[count] = plane;
        count += 1;
    }
    var y: f32 = 0;
    while (y < core.scene.viewport.h) : (y += 3) {
        var x: f32 = 0;
        while (x < core.scene.viewport.w) : (x += 3) {
            var depths: [2]f32 = undefined;
            // Measured here, apart from the hit test's own maps.
            const is_inside = for (panels, &depths) |plane, *depth| {
                const mapped = space.Homography.of(plane.placed).inverse().apply(x, y);
                if (!(mapped[2] > 0)) break false;
                const local: Point = .{ .x = mapped[0] / mapped[2], .y = mapped[1] / mapped[2] };
                const r = plane.outline;
                if (local.x < r.x + 6 or local.y < r.y + 6 or local.x > r.x + r.w - 6 or local.y > r.y + r.h - 6) break false;
                const at = plane.placed.timesVec4(.{ .x = local.x, .y = local.y, .z = 0, .w = 1 });
                depth.* = at.z / at.w;
            } else true;
            if (is_inside and depths[front] > depths[1 - front] + 2) return .{ .x = x, .y = y };
        }
    }
    return null;
}

fn clickAt(driver: *Harness.Driver, at: Point) !void {
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
}

test "a click where one crossing panel shows in front of the other hits that panel" {
    var clicks: [2]u32 = @splat(0);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Crossing, .{ .clicks = &clicks }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    // The sort splits one panel where the other passes through it, so each
    // shows in front of the other on one side of the line where they meet.
    try testing.expectEqual(3, core.scene.spatial.items[core.views.items(.segment)[Core.root]].pieces.items.len);
    try clickAt(driver, whereInFront(core, 0).?);
    try testing.expectEqual([2]u32{ 1, 0 }, clicks);
    try clickAt(driver, whereInFront(core, 1).?);
    try testing.expectEqual([2]u32{ 1, 1 }, clicks);
}

/// A card that turns over in a second when `flipped` says. Its back face
/// is declared before its front, so that paint order alone would put the
/// front on top on either side.
const Flip = struct {
    pub const Props = struct { flipped: *const bool, clicks: *[2]u32 };

    const turn: style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

    pub fn render(_: *Flip, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600 });
        defer ui.close(page);
        const card = ui.open(.{
            .id = .named("card"),
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 80 },
            .transform_style = .preserve_3d,
            .transform = if (props.flipped.*) .rotationY(std.math.pi) else null,
            .transition = &turn,
        });
        defer ui.close(card);
        const faces = [2]Mat4{ .rotationY(std.math.pi), .translation(.{ .x = 0, .y = -80, .z = 0 }) };
        for (faces, [2]usize{ 1, 0 }) |face_turn, side| {
            const face = ui.open(.{ .width = .fill, .height = .{ .fixed = 80 }, .background = .rgb(0x808080), .backface_visibility = .hidden, .transform = face_turn, .clickable = true });
            defer ui.close(face);
            if (ui.wasClicked(face)) props.clicks[side] += 1;
        }
    }
};

test "a click on a card turned past half way hits its back face, not its front" {
    var flipped = false;
    var clicks: [2]u32 = @splat(0);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Flip, .{ .flipped = &flipped, .clicks = &clicks }, .{ .size = .{ .w = 320, .h = 240 } });
    const middle = (try driver.find(.{ .id = .named("card") })).center();
    try clickAt(driver, middle);
    try testing.expectEqual([2]u32{ 1, 0 }, clicks);

    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(600));
    try clickAt(driver, middle);
    try testing.expectEqual([2]u32{ 1, 1 }, clicks);
}

/// A box 40 square at the window's top-left corner that clips, rounded by
/// 20 with a border `border` wide, whose clickable child fills it, placed
/// relative with `is_positioned`, or with `is_scrolled` a rounded scroll
/// container whose clickable rows, 20 high, it scrolls by 30. A clickable
/// view fills a slot that clips the same way beside it, from x = 50.
const Rounded = struct {
    pub const Props = struct { border: f32 = 0, is_scrolled: bool = false, is_positioned: bool = false };

    pub fn render(_: *Rounded, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 10 });
        defer ui.close(row);
        if (props.is_scrolled) {
            const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .radius = .all(20) });
            ui.styleScrollbar(.{ .width = .none });
            ui.scrollTo(list, .{ .y = 30 });
            for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true }));
            ui.close(list);
        } else {
            const box = ui.open(.{ .id = .named("box"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true, .radius = .all(20), .border = .{ .widths = .all(props.border) } });
            defer ui.close(box);
            ui.close(ui.open(.{ .id = .named("inside"), .width = .fill, .height = .fill, .clickable = true, .position = if (props.is_positioned) .relative else .static }));
        }
        _ = ui.mount(Guest, .{}, .{ .id = .named("slot"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true, .radius = .all(20) });
    }

    const Guest = struct {
        pub const Props = struct {};

        pub fn render(_: *Guest, ui: *Ui, _: Guest.Props) !void {
            ui.close(ui.open(.{ .id = .named("guest"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clickable = true }));
        }
    };
};

test "the pointer reaches what a rounded clip holds inside its curve and nothing outside it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Rounded, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const inside = named(named(top, "box"), "inside");
    try testing.expectEqual(inside, keyAt(core, 20, 20));
    try testing.expectEqual(inside, keyAt(core, 0.5, 20));
    try testing.expectEqual(inside, keyAt(core, 20, 39.5));
    try testing.expectEqual(null, keyAt(core, 2, 2));
    try testing.expectEqual(null, keyAt(core, 38, 2));
    try testing.expectEqual(null, keyAt(core, 38, 38));
    try testing.expectEqual(null, keyAt(core, 2, 38));
    try testing.expectEqual(inside, keyAt(core, 6, 6));
}

test "the pointer stays out of a rounded clip past its curve after its view paints again" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Rounded, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    try testing.expect(isStacked(&core.views.items(.tape)[Core.root]));
    try window.resize(.{ .w = 110, .h = 60 }, 1);
    try window.frame();
    try testing.expect(isStacked(&core.views.items(.tape)[Core.root]));
    const inside = named(named(top, "box"), "inside");
    try testing.expectEqual(inside, keyAt(core, 20, 20));
    try testing.expectEqual(inside, keyAt(core, 6, 6));
    try testing.expectEqual(null, keyAt(core, 2, 2));
    try testing.expectEqual(null, keyAt(core, 38, 38));
    const guest = named(Tape.viewKey(named(top, "slot")), "guest");
    try testing.expectEqual(guest, keyAt(core, 70, 20));
    try testing.expectEqual(null, keyAt(core, 52, 2));
}

test "a positioned element inside a rounded clip takes no pointer past its curve" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Rounded, .{ .is_positioned = true }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    try testing.expect(isStacked(&core.views.items(.tape)[Core.root]));
    const inside = named(named(top, "box"), "inside");
    try testing.expectEqual(inside, keyAt(core, 20, 20));
    try testing.expectEqual(inside, keyAt(core, 6, 6));
    try testing.expectEqual(null, keyAt(core, 2, 2));
    try testing.expectEqual(null, keyAt(core, 38, 38));
    const guest = named(Tape.viewKey(named(top, "slot")), "guest");
    try testing.expectEqual(guest, keyAt(core, 70, 20));
    try testing.expectEqual(null, keyAt(core, 52, 2));
}

test "a rounded clip keeps the pointer out past the curve of its padding edge, inside the border" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Rounded, .{ .border = 4 }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const inside = named(named(top, "box"), "inside");
    try testing.expectEqual(inside, keyAt(core, 20, 20));
    try testing.expectEqual(null, keyAt(core, 6, 6));
    try testing.expectEqual(inside, keyAt(core, 9, 9));
}

test "a scroll moves what a rounded container holds under the pointer and not its curve" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Rounded, .{ .is_scrolled = true }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    try window.frame();
    const core = &window.core;
    const list = named(top, "list");
    try testing.expectEqual(Tape.hashKey(list, .index(2), 0), keyAt(core, 20, 20));
    try testing.expectEqual(null, keyAt(core, 2, 2));
    try testing.expectEqual(null, keyAt(core, 38, 38));
}

test "a slot that clips with rounded corners lets the pointer into its view only inside its curve" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Rounded, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const guest = named(Tape.viewKey(named(top, "slot")), "guest");
    try testing.expectEqual(guest, keyAt(core, 70, 20));
    try testing.expectEqual(null, keyAt(core, 52, 2));
    try testing.expectEqual(null, keyAt(core, 88, 38));
}

/// A page that mounts a view whose top element, the frame, is positioned
/// relative and makes no stacking context. In the frame a view in a slot lays
/// a bar, positioned absolute, over the frame's foot, and after the slot a
/// corner, positioned absolute, holds a tool over the bar's end. With
/// `is_raised` the tool is a plane, `corner_level` and `bar_level` are the
/// z-index of the corner and of the bar, and with `is_faded` the bar has an
/// opacity under one.
const Covered = struct {
    pub const Props = struct {
        is_raised: bool,
        is_faded: bool = false,
        corner_level: ?i32 = null,
        bar_level: ?i32 = null,
    };

    const corner_inset: style.Inset = .{ .right = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } };
    const bar_inset: style.Inset = .{ .left = .{ .fixed = 0 }, .right = .{ .fixed = 0 }, .bottom = .{ .fixed = 0 } };
    const bar_color: geometry.Color = .rgb(0x204060);
    const tool_color: geometry.Color = .rgb(0xc08020);
    /// Toward the viewer, which gives the tool a plane.
    const raised: space.Mat4 = .translation(.{ .x = 0, .y = 0, .z = 1 });

    pub fn render(_: *Covered, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        _ = ui.mount(Frame, .{ .props = props }, .{ .id = .named("message") });
    }

    const Frame = struct {
        pub const Props = struct { props: Covered.Props };

        pub fn render(_: *Frame, ui: *Ui, outer: Frame.Props) !void {
            const props = outer.props;
            const frame = ui.open(.{ .id = .named("frame"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 }, .position = .relative });
            defer ui.close(frame);
            _ = ui.mount(Bar, .{ .props = props }, .{ .id = .named("player"), .width = .fill, .height = .fill });
            const corner = ui.open(.{ .id = .named("corner"), .position = .absolute, .inset = &corner_inset, .z_index = props.corner_level });
            defer ui.close(corner);
            ui.close(ui.open(.{ .id = .named("tool"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = tool_color, .clickable = true, .transform = if (props.is_raised) raised else null }));
        }
    };

    const Bar = struct {
        pub const Props = struct { props: Covered.Props };

        pub fn render(_: *Bar, ui: *Ui, outer: Bar.Props) !void {
            const props = outer.props;
            const cover = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(cover);
            ui.close(ui.open(.{
                .id = .named("bar"),
                .position = .absolute,
                .inset = &bar_inset,
                .z_index = props.bar_level,
                .height = .{ .fixed = 40 },
                .background = bar_color,
                .opacity = if (props.is_faded) 0.5 else 1,
                .clickable = true,
            }));
        }
    };
};

/// A window that the software renderer draws, so that a test reads what
/// paint drew where it reads what the pointer hits.
const DrawnWindow = Core.Window(struct {
    pub const Platform = @import("testing/Platform.zig");
    pub const Renderer = @import("software/Renderer.zig");
    pub const Text = @import("testing/Text.zig");
});

/// The color the last frame of `window` drew at `x`, `y`.
fn colorAt(window: *const DrawnWindow, x: usize, y: usize) geometry.Color {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    return .rgb((@as(u24, bytes[0]) << 16) | (@as(u24, bytes[1]) << 8) | bytes[2]);
}

test "a positioned element that a view declares after a slot takes the pointer over what the slot's view positions there, and paints over it, though it holds a plane" {
    // CSS 2.2 Appendix E: the bar and the corner belong to the stacking
    // context around the frame, which makes none, and paint by level, then
    // in tree order, at step 8 for a level of zero and step 9 above it.
    inline for (.{
        .{ Covered.Props{ .is_raised = false }, true },
        .{ Covered.Props{ .is_raised = true }, true },
        .{ Covered.Props{ .is_raised = true, .is_faded = true }, true },
        .{ Covered.Props{ .is_raised = true, .corner_level = 1 }, true },
        .{ Covered.Props{ .is_raised = true, .bar_level = 2 }, false },
    }) |case| {
        const props = case[0];
        const is_tool_on_top = case[1];
        var window: DrawnWindow = try .init(testing.allocator, testing.io, Covered, props, .{ .size = .{ .w = 240, .h = 140 }, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        const core = &window.core;
        const frame = named(Tape.viewKey(named(top, "message")), "frame");
        const tool = named(named(frame, "corner"), "tool");
        const bar = named(Tape.hashKey(Tape.viewKey(named(frame, "player")), .none, 0), "bar");
        try testing.expectEqual(if (is_tool_on_top) tool else bar, keyAt(core, 190, 90));
        try testing.expectEqual(bar, keyAt(core, 100, 90));
        if (!props.is_faded) {
            try testing.expectEqual(if (is_tool_on_top) Covered.tool_color else Covered.bar_color, colorAt(&window, 190, 90));
            try testing.expectEqual(Covered.bar_color, colorAt(&window, 100, 90));
        } else {
            try testing.expectEqual(Covered.tool_color, colorAt(&window, 190, 90));
        }
    }
}

/// A modal dialog over the whole window that mounts a player: a clickable
/// element as large as the dialog and a bar over its foot with a button. The
/// bar is `absolute` and the player makes no stacking context, so the
/// player's view hands the bar to the dialog's view. With `is_raised`, a tool
/// of the dialog's own beside the player is a plane.
const Theater = struct {
    pub const Props = struct { clicks: *[2]u32, is_raised: bool };

    const raised: space.Mat4 = .translation(.{ .x = 0, .y = 0, .z = 1 });
    const bar_inset: style.Inset = .{ .left = .{ .fixed = 24 }, .right = .{ .fixed = 24 }, .bottom = .{ .fixed = 24 } };

    pub fn render(_: *Theater, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const dialog = ui.openModal(.{ .id = .named("dialog"), .width = .{ .percent = 1 }, .height = .{ .percent = 1 }, .position = .relative }, .{ .name = "Video" });
        defer ui.close(dialog.node);
        _ = ui.mount(Player, .{ .clicks = props.clicks }, .{ .id = .named("player"), .width = .fill, .height = .fill });
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .transform = if (props.is_raised) raised else null }));
    }

    const Player = struct {
        pub const Props = struct { clicks: *[2]u32 };

        pub fn render(_: *Player, ui: *Ui, props: Player.Props) !void {
            const picture = ui.open(.{ .id = .named("picture"), .width = .fill, .height = .fill, .clickable = true });
            defer ui.close(picture);
            if (ui.wasClicked(picture)) props.clicks[0] += 1;
            const bar = ui.open(.{ .id = .named("bar"), .position = .absolute, .inset = &bar_inset, .height = .{ .fixed = 46 } });
            defer ui.close(bar);
            const button = ui.open(.{ .id = .named("button"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 28 }, .clickable = true });
            defer ui.close(button);
            if (ui.wasClicked(button)) props.clicks[1] += 1;
        }
    };
};

test "a positioned element that a view in a modal dialog hands to the dialog takes the pointer over what the view lays out under it" {
    inline for (.{ false, true }) |is_raised| {
        var clicks: [2]u32 = @splat(0);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Theater, .{ .clicks = &clicks, .is_raised = is_raised }, .{ .size = .{ .w = 600, .h = 400 } });
        try clickAt(driver, .{ .x = 39, .y = 324 });
        try testing.expectEqual([2]u32{ 0, 1 }, clicks);
        try clickAt(driver, .{ .x = 300, .y = 100 });
        try testing.expectEqual([2]u32{ 1, 1 }, clicks);
    }
}
