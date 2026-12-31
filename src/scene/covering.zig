//! Finds the views in which an element with a transform or an effect draws over
//! what comes after it. Such an element is a stacking context (css-transforms-1
//! §transform-rendering, css-color-4 §transparency), which goes over what is in
//! flow around it (CSS 2.2 Appendix E). A walk in tree order draws the same
//! picture only where nothing after the element reaches into what it draws.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../animation.zig");
const geometry = @import("../geometry.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const scrollable_overflow = @import("scrollable_overflow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;

/// Whether an element of `tape`, that of view `index`, that a transform makes a
/// stacking context may draw over one after it. The paint has given each
/// transform its role. Makes the tape's layout scratch with `gpa` when it has
/// none, to keep there what it finds.
pub noinline fn coversLater(target: *scene.Scene, gpa: Allocator, tape: *Tape, index: u32) Allocator.Error!bool {
    if (tape.declaredPositions().len != 0) return false;
    // One that lies over an element after it stays there until it has moved
    // back, though it rests clear of it.
    if (index < target.spatial.items.len and target.spatial.items[index].is_covering) return true;
    // An origin on its way may take what turns or is seen about it anywhere,
    // and a shadow or an outline on its way may grow.
    if (animation.movesOrigins(&target.animations, index) or animation.movesInk(&target.animations, index)) return true;
    const ends = tape.nodes.items(.end);
    const transforms = tape.transforms orelse return false;
    var contexts: usize = 0;
    var moved: usize = 0;
    for (transforms.items) |*declared| {
        declared.makes_context = position.makesContext(tape, declared);
        if (!mayCover(ends, declared)) continue;
        // Keyframes may take it anywhere.
        if (declared.animation) |list| if (list.setsPlane()) return true;
        contexts += 1;
        moved += @intFromBool(declared.role != .none);
    }
    if (contexts == 0) return false;
    try tape.ensureLayoutScratch(gpa);
    const scratch = tape.layout_scratch.?;
    var view: View = .init(tape, target.layouts);
    if (scratch.has_slots) awaitViews(target, scratch);
    var buffer: [4]Ink = undefined;
    const strays = view.findStrays(&buffer);
    if (moved == 0) if (strays) |found| if (found.len == 0) return false;
    // A few that move cost less one by one than a look at every element.
    if ((strays == null or moved > 4) and !Walk.findsMeeting(&view)) return false;
    for (transforms.items, 0..) |*declared, i| {
        if (!mayCover(ends, declared)) continue;
        if (declared.role == .none) if (strays) |found| if (!view.isMet(declared.node, found)) continue;
        if (Reach.of(tape, @intCast(i), view.inkOf(declared.node))) |reach| if (!view.isReached(declared.node, reach)) continue;
        scratch.awaits_views = false;
        return true;
    }
    return false;
}

/// Notes that the order of the tape of `scratch` goes by what the views in it draw,
/// which have yet to paint.
fn awaitViews(target: *scene.Scene, scratch: *Tape.LayoutScratch) void {
    scratch.awaits_views = true;
    target.mounted.is_used = true;
}

/// Whether the element whose 3D record is `declared` makes a stacking context
/// with an element after it that it may go over.
fn mayCover(ends: []const u32, declared: *const Tape.Transform) bool {
    return declared.makes_context and declared.role != .participant and ends[declared.node] != ends.len;
}

/// Whether an element of `tape`, that of view `index`, that an effect makes a
/// stacking context may draw over one after it, by the decors from `first` on.
/// Makes the tape's layout scratch as `coversLater` does.
pub noinline fn groupsCoverLater(target: *scene.Scene, gpa: Allocator, tape: *Tape, index: u32, first: usize) Allocator.Error!bool {
    if (animation.movesInk(&target.animations, index)) return true;
    try tape.ensureLayoutScratch(gpa);
    const scratch = tape.layout_scratch.?;
    var view: View = .init(tape, target.layouts);
    if (scratch.has_slots) {
        for (tape.decors.items[first..]) |*decor| {
            if (decor.isShownInGroup() and view.ends[decor.node] != view.ends.len) break;
        } else return false;
        awaitViews(target, scratch);
    }
    if (view.isApart()) return false;
    noteContexts(tape);
    if (!Walk.findsMeeting(&view)) return false;
    for (tape.decors.items[first..]) |*decor| {
        if (!decor.isShownInGroup() or !view.isReached(decor.node, .ofRect(view.inkOf(decor.node)))) continue;
        scratch.awaits_views = false;
        return true;
    }
    return false;
}

/// Whether the stacking context of a view in a slot of `tape` goes over an element
/// after it, or has a level that may order it otherwise than the tree does.
pub noinline fn slotsCoverLater(target: *const scene.Scene, tape: *const Tape) bool {
    var view: View = .init(tape, target.layouts);
    noteContexts(tape);
    return for (view.passedSlots()) |*slot| {
        const level = slot.level orelse continue;
        if (level != 0) break true;
        if (view.ends[slot.node] != view.ends.len and view.isReached(slot.node, .ofRect(view.inkOf(slot.node)))) break true;
    } else false;
}

/// Whether an element of `tape`, that of view `index`, that makes a stacking context
/// may draw over one after it, which its last paint did not know of.
pub fn isAnyOver(target: *scene.Scene, gpa: Allocator, tape: *Tape, index: u32) Allocator.Error!bool {
    return try coversLater(target, gpa, tape, index) or try groupsCoverLater(target, gpa, tape, index, 0);
}

/// Whether the order of an element of `tape` that makes a stacking context, or of
/// element `with`, goes by what the view in the slot at `slot` draws past it: the
/// element is before the slot or around it, with something after it. Past the
/// element at `clip`, or 0 for none, the view shows nothing.
pub fn isAfterContext(tape: *const Tape, clip: u32, slot: u32, with: ?u32) bool {
    if (with) |node| if (node > clip and node <= slot and tape.nodes.items(.end)[node] != tape.nodes.len) return true;
    // The slots of a long view cost one look at its effects.
    const kept = &tape.layout_scratch.?.context_past;
    if (kept.clip > clip or clip >= kept.node) kept.* = .{ .clip = clip, .node = contextPast(tape, clip) };
    return kept.node <= slot;
}

/// The first element of `tape` past the one at `clip` that makes a stacking context
/// with something after it, or past every element where none does.
noinline fn contextPast(tape: *const Tape, clip: u32) u32 {
    const ends = tape.nodes.items(.end);
    const transforms = tape.declaredTransforms();
    const decors = tape.decors.items;
    var first: u32 = @intCast(ends.len);
    for (transforms[if (clip == 0) 0 else std.sort.lowerBound(Tape.Transform, transforms, clip + 1, orderNode(Tape.Transform))..]) |*declared| {
        if (ends[declared.node] == ends.len or !position.makesContext(tape, declared)) continue;
        first = declared.node;
        break;
    }
    for (decors[if (clip == 0) 0 else std.sort.lowerBound(Tape.Decor, decors, clip + 1, orderNode(Tape.Decor))..]) |*decor| {
        if (decor.node >= first) break;
        if (ends[decor.node] == ends.len or !decor.isShownInGroup()) continue;
        first = decor.node;
        break;
    }
    for (keptSlots(tape)) |*slot| {
        if (slot.node >= first) break;
        if (slot.node > clip and slot.level != null and ends[slot.node] != ends.len) first = slot.node;
    }
    return first;
}

/// Forgets which element of the tape of `scratch` makes a stacking context first,
/// after a paint of it and once one starts to fade.
pub fn forgetContexts(scratch: *Tape.LayoutScratch) void {
    scratch.context_past = .{};
}

/// Whether no element of `tape`, that of view `index`, makes a stacking context and no
/// shadow or outline of it may grow with no paint, so that it draws what its bounds hold.
pub fn isPlain(target: *const scene.Scene, tape: *const Tape, index: u32) bool {
    if (tape.declaredTransforms().len != 0 or animation.movesInk(&target.animations, index)) return false;
    return for (tape.decors.items) |*decor| {
        if (decor.isShownInGroup()) break false;
    } else true;
}

/// What the view of `tape`, whose index is `index`, draws, by its last layout.
pub noinline fn extentOf(target: *const scene.Scene, tape: *const Tape, index: u32) Slot.Extent {
    // A shadow or an outline on its way may grow with no paint.
    if (animation.movesInk(&target.animations, index)) return .everywhere;
    noteContexts(tape);
    const view: View = .init(tape, target.layouts);
    const part = Walk.partOf(&view) orelse return .everywhere;
    return .{ .low = part.low, .contexts = part.contexts };
}

/// Whether element `node` of `tape`, that of view `index`, goes over or under
/// another one once an effect makes it a stacking context or no longer does.
pub noinline fn mayReorder(target: *const scene.Scene, tape: *const Tape, index: u32, node: u32) bool {
    if (animation.movesInk(&target.animations, index)) return true;
    var view: View = .init(tape, target.layouts);
    const records = tape.declaredPositions();
    if (records.len == 0 and view.isApart()) return false;
    noteContexts(tape);
    const reach: Reach = .ofRect(view.inkOf(node));
    const end = view.ends[node];
    var is_in_flow = true;
    for (records) |*record| {
        if (record.node >= end) break;
        if (record.node > node) {
            // Its level counts among those inside of a context alone.
            if (record.z_index != null) return true;
        } else if (record.node == node) {
            is_in_flow = record.position == .static;
        } else if (reach.isOver(view.rects[record.node])) {
            // It goes over what is in flow, and under a later context.
            return true;
        }
    }
    return is_in_flow and view.isReached(node, reach);
}

/// Notes in each 3D record of `tape` whether its element makes a stacking context
/// by what it declares of 3D space.
fn noteContexts(tape: *const Tape) void {
    const transforms = tape.transforms orelse return;
    for (transforms.items) |*declared| declared.makes_context = position.makesContext(tape, declared);
}

/// A slot whose view draws past it or makes a stacking context, as `mounted_reach`
/// keeps one.
pub const Slot = struct {
    /// The element that holds the view.
    node: u32,
    /// The innermost element around that which cuts what is in it, or 0.
    clip: u32,
    /// What the view draws, in the pixels of the view around it, or nothing where
    /// that is inside the slot.
    extent: Slot.Extent,
    /// The level of the stacking context that the first element of the view makes.
    level: ?i32,
    /// Whether that element makes none but is positioned, in a view around it with a
    /// slot that has a level.
    is_positioned: bool,

    /// Whether the view goes among the stacked elements around it, not in the flow.
    pub fn isStacked(slot: *const Slot) bool {
        return slot.level != null or slot.is_positioned;
    }

    /// What a view draws, the edges as `edgesOf` has them.
    pub const Extent = struct {
        /// What is in no stacking context of the view.
        low: Edges,
        /// What the stacking contexts in the view draw.
        contexts: Edges,

        pub const nothing: Slot.Extent = .{ .low = Walk.nowhere, .contexts = Walk.nowhere };
        /// That of a view which may draw anywhere.
        pub const everywhere: Slot.Extent = .{ .low = edgesOf(scene.everywhere), .contexts = edgesOf(scene.everywhere) };

        /// That of a view which draws `rect` and makes no stacking context.
        pub fn ofRect(rect: Rect) Slot.Extent {
            return .{ .low = edgesOf(rect), .contexts = Walk.nowhere };
        }

        pub fn eql(a: Slot.Extent, b: Slot.Extent) bool {
            return @reduce(.And, a.low == b.low) and @reduce(.And, a.contexts == b.contexts);
        }

        /// It in the pixels of a view in which the origin of its own is at `origin`.
        pub fn from(extent: Slot.Extent, origin: geometry.Point) Slot.Extent {
            const move: Edges = .{ origin.x, origin.y, -origin.x, -origin.y };
            return .{ .low = extent.low + move, .contexts = extent.contexts + move };
        }

        /// Whether `rect` is inside of what is in no stacking context.
        pub fn holds(extent: Slot.Extent, rect: Rect) bool {
            return @reduce(.And, edgesOf(rect) <= extent.low);
        }

        /// Whether it goes less than a pixel past `rect`.
        pub fn isInside(extent: Slot.Extent, rect: Rect) bool {
            return areNear(Walk.around(extent.low, extent.contexts), rect);
        }
    };
};

/// The slots kept for `tape`, in declaration order. Forgets them where its body has
/// run since and they name other elements.
pub noinline fn keptSlots(tape: *const Tape) []const Slot {
    @branchHint(.unlikely);
    const scratch = tape.layout_scratch orelse return &.{};
    const kinds = tape.nodes.items(.kind);
    for (scratch.passed_slots.items) |*slot| {
        if (slot.node < kinds.len and kinds[slot.node] == .slot) continue;
        scratch.passed_slots.clearRetainingCapacity();
        scratch.has_lost_slots = true;
        break;
    }
    return scratch.passed_slots.items;
}

/// What the elements of a tape draw past their boxes, by the last layout.
const View = struct {
    tape: *const Tape,
    parents: []const u32,
    ends: []const u32,
    rects: []const Rect,
    /// Whether an element casts a shadow outward or has an outline.
    has_decors: bool,
    /// Whether an element gives the texts in it a shadow.
    has_text_shadows: bool,
    /// Whether the scratch of the tape keeps a slot.
    has_passed: bool,
    overlaps: Tape.Overlaps,
    /// How many more elements it looks at before it takes one to be reached,
    /// which is right in any view and spares a long one the square of its length.
    left: usize,

    /// Finds what lies over what once for each of the `layouts` of the window.
    fn init(tape: *const Tape, layouts: u32) View {
        const nodes = tape.nodes.slice();
        var view: View = .{
            .tape = tape,
            .parents = nodes.items(.parent),
            .ends = nodes.items(.end),
            .rects = nodes.items(.rect),
            .has_decors = for (tape.decors.items) |*decor| {
                if (castsInk(decor)) break true;
            } else false,
            .has_text_shadows = if (tape.text_shadows) |declared| declared.entries.items.len != 0 else false,
            .has_passed = false,
            .overlaps = undefined,
            .left = 8 * (nodes.len + 16),
        };
        view.overlaps = if (tape.layout_scratch) |scratch| kept: {
            if (scratch.overlaps == .unknown or scratch.overlaps_layout != layouts) {
                scratch.overlaps = view.findOverlaps();
                scratch.overlaps_layout = layouts;
                scratch.has_slots = std.mem.findScalar(Tape.Kind, nodes.items(.kind), .slot) != null;
                if (scratch.passed_slots.items.len != 0) _ = keptSlots(tape);
            }
            view.has_passed = scratch.passed_slots.items.len != 0;
            break :kept scratch.overlaps;
        } else view.findOverlaps();
        return view;
    }

    /// The slots kept for the tape, in declaration order.
    fn passedSlots(view: *const View) []const Slot {
        return if (view.has_passed) view.tape.layout_scratch.?.passed_slots.items else &.{};
    }

    noinline fn findOverlaps(view: *const View) Tape.Overlaps {
        var spills: Spills = .init(view, 1, @intCast(view.ends.len));
        if (spills.next() != null) return .spills;
        for (view.ends, 0..) |end, n| if (end - n > 2 and view.hasMeeting(@intCast(n))) return .boxes;
        return .none;
    }

    /// Whether a box in element `n` may lie over one before it: each is right of
    /// the line so far or below it, as in rows and in lines of them, unless one is.
    fn hasMeeting(view: *const View, n: u32) bool {
        const nowhere: @Vector(4, f32) = @splat(-std.math.inf(f32));
        var above = nowhere;
        var line = nowhere;
        var next = n + 1;
        while (next < view.ends[n]) : (next = view.ends[next]) {
            const rect = view.rects[next];
            const edges = edgesOf(rect);
            // Below the line it starts one.
            if (rect.y >= line[1]) {
                above = @max(above, line);
                line = edges;
            } else {
                if (Reach.ofEdges(line).isOver(rect)) return true;
                line = @max(line, edges);
            }
            if (Reach.ofEdges(above).isOver(rect)) return true;
        }
        return false;
    }

    /// Whether no element draws where another one outside of it does.
    fn isApart(view: *const View) bool {
        return view.overlaps == .none and !view.has_decors and !view.has_text_shadows and !view.has_passed;
    }

    /// What of the shadows, the outlines and the views in slots draws past the
    /// stacking context at rest that is the innermost around it, which `buffer` holds.
    /// Null where that has no room for all, or where the boxes themselves may lie over
    /// each other.
    fn findStrays(view: *const View, buffer: []Ink) ?[]const Ink {
        if (view.overlaps != .none) return null;
        const declared = view.tape.declaredTransforms();
        var found: std.ArrayList(Ink) = .initBuffer(buffer);
        var inks: Inks = .init(view, 0, @intCast(view.ends.len));
        var at: usize = 0;
        while (inks.next()) |ink| if (view.isStray(declared, &at, ink)) found.appendBounded(ink) catch return null;
        if (view.has_passed) {
            @branchHint(.unlikely);
            view.findSlotStrays(declared, &found) catch return null;
        }
        return found.items;
    }

    noinline fn findSlotStrays(view: *const View, declared: []const Tape.Transform, found: *std.ArrayList(Ink)) error{OutOfMemory}!void {
        var inks: SlotInks = .init(view, 0, @intCast(view.ends.len), null, .whole);
        var at: usize = 0;
        while (inks.next()) |ink| if (view.isStray(declared, &at, ink)) try found.appendBounded(ink);
    }

    /// Whether `ink` shows past the stacking context at rest that is the innermost
    /// around it. `at` is the 3D record of the last element before the ink that was
    /// asked about before this one.
    inline fn isStray(view: *const View, declared: []const Tape.Transform, at: *usize, ink: Ink) bool {
        // Each kind of ink starts from the first element on.
        if (declared[at.*].node > ink.node) at.* = 0;
        while (at.* + 1 < declared.len and declared[at.* + 1].node <= ink.node) at.* += 1;
        const around = &declared[at.*];
        return !(around.makes_context and around.role == .none and around.node <= ink.node and ink.node < view.ends[around.node] and
            Reach.ofRect(ink.rect).isInside(view.rects[around.node]));
    }

    /// Whether one of `strays` is in the stacking context at rest of `node`, or
    /// comes after it and draws where its box is.
    fn isMet(view: *const View, node: u32, strays: []const Ink) bool {
        const reach: Reach = .ofRect(view.rects[node]);
        return for (strays) |ink| {
            if (ink.node >= node and (ink.node < view.ends[node] or reach.isOver(ink.rect))) break true;
        } else false;
    }

    /// Whether something after `node`, in no stacking context of its own, draws
    /// in `first_reach`, where the element draws, or may in a view too long to say.
    fn isReached(view: *View, node: u32, first_reach: Reach) bool {
        if (view.isApart() and first_reach.isInside(view.rects[node])) return false;
        const tape = view.tape;
        var reach = first_reach;
        var at = node;
        while (view.parents[at] != at) {
            const first = view.ends[at];
            at = view.parents[at];
            const end = view.ends[at];
            var next = first;
            while (next < end) : (next = view.ends[next]) {
                if (view.isSpent(1)) return true;
                if (reach.isOver(view.rects[next]) and !view.isStacked(next, node)) return true;
            }
            if (first != end) {
                var inks: Inks = .init(view, first, end);
                if (view.isSpent(inks.length(first))) return true;
                while (inks.next()) |ink| if (reach.isOver(ink.rect) and !view.isStacked(ink.node, node)) return true;
                if (view.has_passed and view.isReachedBySlot(node, reach, first, at)) return true;
            }
            // Past a clip it shows nowhere else, wherever a scroll moves it.
            if (tape.clips.items.len != 0) if (tape.clipOf(at)) |clip| {
                if (tape.clips.items[clip].edge.isPlain()) reach = .ofRect(view.rects[at]);
            };
        }
        return false;
    }

    /// `isReached` for what the views in the slots from element `first` on draw, inside
    /// of `around`.
    noinline fn isReachedBySlot(view: *View, node: u32, reach: Reach, first: u32, around: u32) bool {
        @branchHint(.unlikely);
        var inks: SlotInks = .init(view, first, view.ends[around], around, .low);
        if (view.isSpent(inks.slots.len)) return true;
        return while (inks.next()) |ink| {
            if (reach.isOver(ink.rect) and !view.isStacked(ink.node, node)) break true;
        } else false;
    }

    /// Counts `len` more, and returns whether it has looked at as many as it may.
    fn isSpent(view: *View, len: usize) bool {
        view.left -|= len;
        return view.left == 0;
    }

    /// Whether `node`, which comes after `earlier` and is outside of it, is in a
    /// stacking context of its own, that a transform or an effect makes, but in
    /// none around both. Such a one goes over `earlier` in either order.
    fn isStacked(view: *const View, node: u32, earlier: u32) bool {
        const declared = view.tape.declaredTransforms();
        var at = node;
        while (at > earlier) : (at = view.parents[at]) {
            if (view.tape.transformOf(at)) |found| if (declared[found].makes_context) return true;
            if (view.tape.decorOf(at)) |found| if (view.tape.decors.items[found].isShownInGroup()) return true;
            if (view.slotOf(at)) |slot| if (slot.level != null) return true;
        }
        return false;
    }

    fn slotOf(view: *const View, node: u32) ?*const Slot {
        const slots = view.passedSlots();
        if (slots.len == 0) return null;
        const at = std.sort.lowerBound(Slot, slots, node, orderNode(Slot));
        return if (at != slots.len and slots[at].node == node) &slots[at] else null;
    }

    /// A rectangle that holds what element `node` and those inside it draw,
    /// where layout put them.
    fn inkOf(view: *const View, node: u32) Rect {
        var ink = view.rects[node];
        const clip = if (view.tape.clips.items.len != 0) view.tape.clipOf(node) else null;
        const cuts = if (clip) |at| view.tape.clips.items[at].edge.isPlain() else false;
        const end = if (cuts) node + 1 else view.ends[node];
        var inks: Inks = .init(view, node, end);
        while (inks.next()) |inner| ink = scene.hull(ink, inner.rect);
        return if (view.has_passed) view.withSlots(ink, node, end) else ink;
    }

    /// `ink` with what the views in the slots from element `node` up to `end` draw,
    /// inside of `node`.
    noinline fn withSlots(view: *const View, ink: Rect, node: u32, end: u32) Rect {
        @branchHint(.unlikely);
        var whole = ink;
        var inks: SlotInks = .init(view, node, end, node, .whole);
        while (inks.next()) |inner| whole = scene.hull(whole, inner.rect);
        return whole;
    }
};

/// A walk of a view in tree order, as `std.Io.Dir.SelectiveWalker` walks a
/// directory, that compares each element once with all that the stacking contexts
/// before it draw in the element around both.
const Walk = struct {
    view: *const View,
    decors: []const Tape.Decor,
    shadows: []const Tape.TextShadows.Entry,
    clips: []const Tape.Clip,
    transforms: []const Tape.Transform,
    slots: []const Slot,

    /// What an element draws, the edges as `edgesOf` has them.
    const Part = struct {
        /// All that it and what is inside it draws.
        ink: Edges,
        /// What of that is in no stacking context of its own.
        low: Edges,
        /// What the stacking contexts in it draw.
        contexts: Edges = nowhere,
    };

    /// An element whose children the walk looks at.
    const Level = struct {
        node: u32,
        /// Whether it is a stacking context, by its transform or by an effect.
        is_context: bool,
        /// The index of its 3D record where that makes it one.
        transform: ?usize,
        /// Whether a clip cuts what is inside it at its edges.
        cuts: bool,
        ink: Edges,
        low: Edges,
        /// The boxes of the line that the last child stands in.
        line: Edges = nowhere,
        /// What the stacking contexts in that line draw.
        beside: Edges = nowhere,
        /// What those in the lines before it draw.
        above: Edges = nowhere,

        /// Adds a child whose box is `rect` and that draws `part`. Returns whether it
        /// may lie over a stacking context before it, where `stops` asks for that.
        fn add(level: *Level, rect: Rect, part: Part, comptime stops: bool) bool {
            // Below the line it starts one.
            if (rect.y >= level.line[1]) {
                level.above = around(level.above, level.beside);
                level.beside = nowhere;
                level.line = nowhere;
            }
            level.line = around(level.line, edgesOf(rect));
            if (stops and (areOver(level.above, part.low) or areOver(level.beside, part.low))) return true;
            level.beside = around(level.beside, part.contexts);
            if (level.cuts) return false;
            level.ink = around(level.ink, around(part.ink, part.contexts));
            level.low = around(level.low, part.low);
            return false;
        }
    };

    /// Whether an element may lie over a stacking context before it, which the
    /// walk also says of a view too deep for it.
    fn findsMeeting(view: *const View) bool {
        return run(view, true) == null;
    }

    /// What the whole view draws, or null for one too deep for the walk or with
    /// something behind the eye.
    fn partOf(view: *const View) ?Part {
        return run(view, false);
    }

    /// Walks the whole view and returns what it draws. Null where the walk cannot
    /// tell, and with `stops` where an element may lie over a stacking context.
    inline fn run(view: *const View, comptime stops: bool) ?Part {
        const tape = view.tape;
        var walk: Walk = .{
            .view = view,
            .decors = tape.decors.items,
            .shadows = if (view.has_text_shadows) tape.text_shadows.?.entries.items else &.{},
            .clips = tape.clips.items,
            .transforms = tape.declaredTransforms(),
            .slots = view.passedSlots(),
        };
        var buffer: [64]Level = undefined;
        var levels: std.ArrayList(Level) = .initBuffer(&buffer);
        levels.appendAssumeCapacity(walk.open(0));
        var n: u32 = 1;
        while (true) {
            const level = &levels.items[levels.items.len - 1];
            const node, const part = if (n == view.ends[level.node]) closed: {
                const ended = levels.pop().?;
                const part = walk.close(&ended) orelse return null;
                if (levels.items.len == 0) return part;
                break :closed .{ ended.node, part };
            } else opened: {
                const next = walk.open(n);
                if (walk.holdsMore(n)) {
                    levels.appendBounded(next) catch return null;
                    n += 1;
                    continue;
                }
                n = view.ends[n];
                break :opened .{ next.node, walk.close(&next) orelse return null };
            };
            if (levels.items[levels.items.len - 1].add(view.rects[node], part, stops)) return null;
        }
    }

    /// Comes to element `n`, with nothing of what is inside it yet.
    fn open(walk: *Walk, n: u32) Level {
        const view = walk.view;
        const rect = view.rects[n];
        walk.passTo(n);
        var own = edgesOf(rect);
        var is_context = false;
        if (walk.decors.len != 0 and walk.decors[0].node == n) {
            is_context = walk.decors[0].isShownInGroup();
            own = around(own, edgesOf(decorInk(&walk.decors[0], rect)));
        }
        if (walk.shadows.len != 0 and walk.shadows[0].node == n) own = around(own, edgesOf(textShadowInk(&walk.shadows[0], rect)));
        if (view.overlaps == .spills and view.tape.nodes.items(.kind)[n] == .text) own = around(own, edgesOf(textInk(view.tape, n)));
        const cuts = walk.clips.len != 0 and walk.clips[0].node == n and walk.clips[0].edge.isPlain();
        const transform = if (walk.transforms.len != 0 and walk.transforms[0].node == n) view.tape.declaredTransforms().len - walk.transforms.len else null;
        var level: Level = .{ .node = n, .is_context = is_context or transform != null, .transform = transform, .cuts = cuts, .ink = own, .low = own };
        if (walk.slots.len != 0 and walk.slots[0].node == n) {
            @branchHint(.unlikely);
            const extent = &walk.slots[0].extent;
            level.is_context = level.is_context or walk.slots[0].level != null;
            level.low = around(own, extent.low);
            level.ink = around(level.low, extent.contexts);
            level.beside = extent.contexts;
        }
        walk.passTo(n + 1);
        return level;
    }

    /// Passes over what is before element `n`, and over records that draw nothing
    /// and make nothing.
    fn passTo(walk: *Walk, n: u32) void {
        while (walk.decors.len != 0 and (walk.decors[0].node < n or !(castsInk(&walk.decors[0]) or walk.decors[0].isShownInGroup()))) walk.decors = walk.decors[1..];
        while (walk.shadows.len != 0 and walk.shadows[0].node < n) walk.shadows = walk.shadows[1..];
        while (walk.clips.len != 0 and walk.clips[0].node < n) walk.clips = walk.clips[1..];
        while (walk.transforms.len != 0 and (walk.transforms[0].node < n or !walk.transforms[0].makes_context)) walk.transforms = walk.transforms[1..];
        while (walk.slots.len != 0 and walk.slots[0].node < n) walk.slots = walk.slots[1..];
    }

    /// Whether something inside element `n`, which the walk has just opened, draws
    /// past its box or makes a stacking context.
    fn holdsMore(walk: *const Walk, n: u32) bool {
        const end = walk.view.ends[n];
        if (end == n + 1) return false;
        return walk.view.overlaps == .spills or (walk.decors.len != 0 and walk.decors[0].node < end) or
            (walk.shadows.len != 0 and walk.shadows[0].node < end) or (walk.transforms.len != 0 and walk.transforms[0].node < end) or
            (walk.slots.len != 0 and walk.slots[0].node < end);
    }

    /// What the element of `level` draws with all that is inside it, or null for
    /// one that `Reach.of` finds behind the eye.
    fn close(walk: *const Walk, level: *const Level) ?Part {
        const tape = walk.view.tape;
        if (!level.is_context) {
            const inside = around(level.above, level.beside);
            // Past a clip they show nowhere else, wherever a scroll moves them.
            const is_cut = level.cuts and inside[0] != nowhere[0];
            return .{ .ink = level.ink, .low = level.low, .contexts = if (is_cut) edgesOf(walk.view.rects[level.node]) else inside };
        }
        const index = level.transform orelse return .{ .ink = level.ink, .low = nowhere, .contexts = level.ink };
        if (tape.declaredTransforms()[index].role == .participant) return .{ .ink = level.ink, .low = nowhere };
        const reach = Reach.of(tape, @intCast(index), rectOf(level.ink)) orelse return null;
        return .{ .ink = level.ink, .low = nowhere, .contexts = reach.edges };
    }

    const nowhere: Edges = @splat(-std.math.inf(f32));

    fn around(a: Edges, b: Edges) Edges {
        return @select(f32, a > b, a, b);
    }

    /// Whether two rectangles share a part.
    fn areOver(a: Edges, b: Edges) bool {
        return @reduce(.And, a > -@shuffle(f32, b, undefined, @Vector(4, i32){ 2, 3, 0, 1 }));
    }
};

/// What an element draws, which may reach past its box or the one around it.
const Ink = struct {
    node: u32,
    rect: Rect,
};

/// The ink of the elements of a view from one up to another, without that of the
/// views in slots.
const Inks = struct {
    view: *const View,
    end: u32,
    decors: []const Tape.Decor,
    shadows: []const Tape.TextShadows.Entry,
    spills: ?Spills,

    fn init(view: *const View, first: u32, end: u32) Inks {
        const tape = view.tape;
        const decors = tape.decors.items;
        const shadows = if (view.has_text_shadows) tape.text_shadows.?.entries.items else &.{};
        return .{
            .view = view,
            .end = end,
            .decors = if (view.has_decors) decors[std.sort.lowerBound(Tape.Decor, decors, first, orderNode(Tape.Decor))..] else &.{},
            .shadows = shadows[std.sort.lowerBound(Tape.TextShadows.Entry, shadows, first, orderNode(Tape.TextShadows.Entry))..],
            .spills = if (view.overlaps == .spills) .init(view, @max(first, 1), end) else null,
        };
    }

    /// How many elements it looks at, the first of which is `first`.
    fn length(inks: *const Inks, first: u32) usize {
        return inks.decors.len + inks.shadows.len + if (inks.spills != null) inks.end - first else 0;
    }

    fn next(inks: *Inks) ?Ink {
        while (inks.decors.len != 0 and inks.decors[0].node < inks.end) {
            const decor = &inks.decors[0];
            inks.decors = inks.decors[1..];
            if (!castsInk(decor)) continue;
            return .{ .node = decor.node, .rect = decorInk(decor, inks.view.rects[decor.node]) };
        }
        while (inks.shadows.len != 0 and inks.shadows[0].node < inks.end) {
            const entry = &inks.shadows[0];
            inks.shadows = inks.shadows[1..];
            return .{ .node = entry.node, .rect = textShadowInk(entry, inks.view.rects[entry.node]) };
        }
        return if (inks.spills) |*spills| spills.next() else null;
    }
};

/// The ink of the views in the slots of a view from one element up to another, which
/// are inside `around`. What one draws past a slot in a clip of that shows inside of
/// the clip.
const SlotInks = struct {
    end: u32,
    slots: []const Slot,
    around: ?u32,
    /// Whether it takes in what the stacking contexts of the views draw.
    of: Of,

    const Of = enum { low, whole };

    fn init(view: *const View, first: u32, end: u32, around: ?u32, of: Of) SlotInks {
        const slots = view.passedSlots();
        return .{ .end = end, .slots = slots[std.sort.lowerBound(Slot, slots, first, orderNode(Slot))..], .around = around, .of = of };
    }

    fn next(inks: *SlotInks) ?Ink {
        while (inks.slots.len != 0 and inks.slots[0].node < inks.end) {
            const slot = &inks.slots[0];
            inks.slots = inks.slots[1..];
            if (inks.around) |around| if (slot.clip > around) continue;
            const low = if (slot.isStacked()) Walk.nowhere else slot.extent.low;
            const edges = if (inks.of == .low) low else Walk.around(slot.extent.low, slot.extent.contexts);
            if (edges[0] != Walk.nowhere[0]) return .{ .node = slot.node, .rect = rectOf(edges) };
        }
        return null;
    }
};

/// Orders the records of a tape by the elements they are of.
pub fn orderNode(comptime T: type) fn (u32, T) std.math.Order {
    return struct {
        fn order(node: u32, item: T) std.math.Order {
            return std.math.order(node, item.node);
        }
    }.order;
}

/// Whether `decor` may draw past the box of its element.
fn castsInk(decor: *const Tape.Decor) bool {
    return decor.shadow != null or decor.effect.outline != null;
}

/// What `decor` draws of the element whose border box is `rect`, with its outer
/// shadows and its outline.
fn decorInk(decor: *const Tape.Decor, rect: Rect) Rect {
    var ink = rect;
    if (decor.shadow) |cast| ink = scene.hull(ink, castInk(rect, cast));
    for (decor.effect.moreShadows()) |cast| ink = scene.hull(ink, castInk(rect, cast));
    if (decor.effect.outline) |outline| if (scene.showsOutline(outline)) {
        const reach = outline.reach(.{ .w = rect.w, .h = rect.h });
        ink = scene.hull(ink, .{ .x = rect.x - reach.w, .y = rect.y - reach.h, .w = rect.w + 2 * reach.w, .h = rect.h + 2 * reach.h });
    };
    return ink;
}

/// `rect` with the shadows of `entry` that the texts in it cast.
fn textShadowInk(entry: *const Tape.TextShadows.Entry, rect: Rect) Rect {
    var ink = rect;
    for (entry.list()) |cast| ink = scene.hull(ink, shadowInk(rect, cast.offset, 1.5 * @max(cast.blur, 0)));
    return ink;
}

/// As far as the renderers draw the box shadow `cast` of the border box `rect`.
fn castInk(rect: Rect, cast: style.Shadow) Rect {
    if (cast.inset) return rect;
    return shadowInk(rect, cast.offset, @as(f32, cast.spread) + 1.5 * @max(cast.blur, 0));
}

fn shadowInk(rect: Rect, offset: geometry.Point, reach: f32) Rect {
    return .{ .x = rect.x + offset.x - reach, .y = rect.y + offset.y - reach, .w = @max(rect.w + 2 * reach, 0), .h = @max(rect.h + 2 * reach, 0) };
}

/// The elements from one up to another that stand past the box around them, and
/// the texts that show past it, but for what a clip of that box cuts.
const Spills = struct {
    view: *const View,
    at: u32,
    end: u32,

    fn init(view: *const View, first: u32, end: u32) Spills {
        return .{ .view = view, .at = first, .end = end };
    }

    fn next(spills: *Spills) ?Ink {
        const view = spills.view;
        const kinds = view.tape.nodes.items(.kind);
        while (spills.at < spills.end) {
            const n = spills.at;
            spills.at = n + 1;
            const around = view.parents[n];
            const is_text = kinds[n] == .text;
            // Past the first element is nothing but the boxes beside this one.
            if (around == 0 and !is_text) continue;
            const rect = if (is_text) textInk(view.tape, n) else view.rects[n];
            if (isNear(rect, view.rects[around])) continue;
            // A clip cuts at its own edge, and leaves what stands past a box in it.
            if (view.tape.clips.items.len != 0) if (view.tape.clipOf(around)) |clip| if (view.tape.clips.items[clip].edge.isPlain()) continue;
            return .{ .node = n, .rect = rect };
        }
        return null;
    }
};

/// Whether `rect` reaches less than a pixel past `around`, which is what edges that
/// stand on device pixels leave.
pub fn isNear(rect: Rect, around: Rect) bool {
    return areNear(edgesOf(rect), around);
}

fn areNear(edges: Edges, around: Rect) bool {
    const slack: Edges = @splat(1);
    return @reduce(.And, edges < edgesOf(around) + slack);
}

/// A rectangle that holds the letters of the text at element `n` of `tape`: its
/// box, as long as its line where it does not wrap, and as high as the letters
/// where its lines are lower than they are.
fn textInk(tape: *const Tape, n: u32) Rect {
    const nodes = tape.nodes.slice();
    const run = &tape.texts.items[nodes.items(.payload)[n]];
    var rect = nodes.items(.rect)[n];
    if (run.max_lines == Tape.paragraph_lines) return scrollable_overflow.linesRect(tape, nodes.items(.parent)[n], rect);
    if (run.has_content and run.wrap == .none and run.overflow == .visible) {
        const is_turned = if (tape.layout_scratch) |scratch| scratch.apart.has_modes else false;
        const past = @max(run.content.w - if (is_turned) @max(rect.w, rect.h) else rect.w, 0);
        rect.x -= past;
        rect.w += 2 * past;
        if (is_turned) {
            rect.y -= past;
            rect.h += 2 * past;
        }
    }
    if (run.line_height != 0 and run.line_height < run.size) {
        const past = run.size - run.line_height;
        rect.y -= past;
        rect.h += 2 * past;
    }
    return rect;
}

/// The right and the bottom edge of `rect`, and the left and the top one
/// negated, so that one comparison of all four says whether it is inside or
/// over another.
fn edgesOf(rect: Rect) Edges {
    return .{ rect.x + rect.w, rect.y + rect.h, -rect.x, -rect.y };
}

fn rectOf(edges: Edges) Rect {
    return .{ .x = -edges[2], .y = -edges[3], .w = edges[0] + edges[2], .h = edges[1] + edges[3] };
}

const Edges = @Vector(4, f32);

/// The least rectangle around what an element draws and where its transform
/// puts that.
const Reach = struct {
    /// Its edges, as `edgesOf` has them.
    edges: @Vector(4, f32),

    /// That of the element of 3D record `index` of `tape`, which draws `ink`,
    /// once no transition moves it, or null when a part of it lands behind the
    /// eye.
    fn of(tape: *const Tape, index: u32, ink: Rect) ?Reach {
        const declared = &tape.declaredTransforms()[index];
        if (declared.role == .none) return .ofRect(ink);
        const pivot = declared.origin.in(animation.referenceBox(tape, declared));
        const rest = animation.restOf(tape, declared);
        const start: @Vector(2, f32) = .{ ink.x, ink.y };
        const size: @Vector(2, f32) = .{ ink.w, ink.h };
        var low = start;
        var high = start + size;
        if (rest.isPlanar()) {
            // A perspective leaves what stays in the plane where it is.
            const half = size * @as(@Vector(2, f32), @splat(0.5));
            const about: @Vector(2, f32) = .{ pivot.x, pivot.y };
            const middle = start + half - about;
            const x: @Vector(2, f32) = .{ rest.r0.x, rest.r1.x };
            const y: @Vector(2, f32) = .{ rest.r0.y, rest.r1.y };
            const z: @Vector(2, f32) = .{ rest.r0.z, rest.r1.z };
            const moved: @Vector(2, f32) = .{ rest.r0.w, rest.r1.w };
            const place = about + moved + (x * @as(@Vector(2, f32), @splat(middle[0]))) + (y * @as(@Vector(2, f32), @splat(middle[1]))) - (z * @as(@Vector(2, f32), @splat(pivot.z)));
            const extent = (@abs(x) * @as(@Vector(2, f32), @splat(half[0]))) + (@abs(y) * @as(@Vector(2, f32), @splat(half[1])));
            low = @min(low, place - extent);
            high = @max(high, place + extent);
        } else {
            const seen = scene.perspectiveOf(false, tape, index);
            // The perspective of an element that scrolls stays where it is as
            // the content moves, which may show the element anywhere.
            if (seen.r3.z != 0 and tape.clipOf(tape.nodes.items(.parent)[declared.node]) != null) return null;
            const matrix = seen.times(rest.about(pivot));
            for ([_]f32{ low[0], high[0], low[0], high[0] }, [_]f32{ low[1], low[1], high[1], high[1] }) |x, y| {
                const corner = matrix.timesVec4(.{ .x = x, .y = y, .z = 0, .w = 1 });
                if (corner.w <= 0) return null;
                const place: @Vector(2, f32) = .{ corner.x / corner.w, corner.y / corner.w };
                low = @min(low, place);
                high = @max(high, place);
            }
        }
        return .ofEdges(.{ high[0], high[1], -low[0], -low[1] });
    }

    fn ofRect(rect: Rect) Reach {
        return .ofEdges(edgesOf(rect));
    }

    fn ofEdges(edges: @Vector(4, f32)) Reach {
        // More than a rounding of an edge lies over a box.
        const slack: @Vector(4, f32) = @splat(0.01);
        return .{ .edges = edges - slack };
    }

    /// Whether it reaches no further than `rect`.
    fn isInside(reach: Reach, rect: Rect) bool {
        return @reduce(.And, reach.edges <= edgesOf(rect));
    }

    /// Whether some of `rect` is in it.
    fn isOver(reach: Reach, rect: Rect) bool {
        return @reduce(.And, reach.edges > @Vector(4, f32){ rect.x, rect.y, -(rect.x + rect.w), -(rect.y + rect.h) });
    }
};
