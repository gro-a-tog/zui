//! Which element is under a point.
//!
//! The answer comes from what the last frame left behind: the rectangle
//! layout gave each element, and the slot each view is mounted in. Paint
//! order decides who is on top. An element declared later paints later, and
//! what a view paints stands at its slot among its parent's elements: over
//! every element up to the slot and under every one after it.
//!
//! Only the elements that have a `Tape.Target` are looked at, so a test
//! costs in proportion to the mounted views and the targets in them, and not
//! to the elements. An element takes the pointer anywhere in its rectangle,
//! round corners included. A box that declares a pointer shape or that it
//! can be dragged keeps that in its element's `payload`, as a `Handle`, and
//! takes the pointer as a clickable element does.
//!
//! Inside a scroll container, an element is where the container's offset
//! moves it, and a point outside the clip of a container or a box that
//! clips reaches nothing inside it. The offsets and clips are those of the
//! last paint, as the scene shows them.
//!
//! `find` walks each list back from its end and stops at the first match, as
//! `findScalarLast` does in std/mem.zig. `Ancestors` is an iterator with a
//! `next`, as `TokenIterator` is there.

const std = @import("std");
const geometry = @import("geometry.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");
const Segment = @import("scene.zig").Segment;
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

/// What a box declares for the pointer beyond its target's flags. A box has
/// no other use for its element's `payload`, and the flags have no room for
/// it, so the payload holds it, packed as `Tape.Target.Flags` packs flags.
pub const Handle = bitpack struct(u32) {
    cursor: style.Cursor = .default,
    draggable: bool = false,
    _: u23 = 0,

    /// What `box` declares.
    pub inline fn init(box: style.Box) Handle {
        return .{ .cursor = box.cursor, .draggable = box.draggable };
    }

    /// Whether it makes its element take the pointer.
    pub fn takesPointer(handle: Handle) bool {
        return handle.cursor != .default or handle.draggable;
    }
};

/// What the element at `node` of `tape` declares for the pointer. Only a box
/// declares anything.
pub fn handleOf(tape: *const Tape, node: u32) Handle {
    const nodes = tape.nodes.slice();
    if (nodes.items(.kind)[node] != .box) return .{};
    return @fromBackingInt(nodes.items(.payload)[node]);
}

/// The element on top at `point`, in window coordinates, among those that
/// have a flag of `wanted`. Null when no such element is there. When
/// `wanted` has a flag of `Tape.Target.Flags.pointer`, a box whose `Handle`
/// takes the pointer counts as having it.
pub fn find(core: *const Core, point: Point, wanted: Tape.Target.Flags) ?Hit {
    return findIn(core.views.slice(), core.scene.segments.items, Core.root, point, wanted, core.scene.scale);
}

/// The element on top at `point` in view `index` and the views under it.
/// `point` is in the view's own coordinates.
fn findIn(views: Rows.Slice, segments: []const Segment, index: u32, point: Point, wanted: Tape.Target.Flags, scale: f32) ?Hit {
    // A tape that changed since its layout has no rectangles yet.
    if (views.items(.dirty)[index].layout) return null;
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const targets = tape.targets.items;
    var reacher: Reacher = .{ .tape = tape, .point = point, .scale = scale };
    const wants_handle = wanted.hasAny(.pointer);

    var own: ?u32 = null;
    var i = targets.len;
    while (i != 0) {
        i -= 1;
        if (!targets[i].flags.hasAny(wanted) and !(wants_handle and handleOf(tape, targets[i].node).takesPointer())) continue;
        const at = reacher.reach(targets[i].node) orelse continue;
        if (contains(rects[targets[i].node], at)) {
            own = @intCast(i);
            break;
        }
    }

    // A view under a slot that stands before the view's own hit is covered
    // by that hit, and one under an earlier slot than the best so far is
    // covered by the best. The views a body mounted are in no order.
    var lowest_slot = if (own) |target| targets[target].node else 0;
    var under: ?Hit = null;
    const slots = views.items(.slot);
    const layouts = nodes.items(.layout);
    for (views.items(.children)[index].items) |child| {
        const slot = slots[child];
        if (slot < lowest_slot) continue;
        const at = reacher.reach(slot) orelse continue;
        if (tape.clipOf(slot)) |clip| {
            if (!contains(tape.clips.items[clip].rect, at)) continue;
        }
        const padding = layouts[slot].padding;
        const inside: Point = .{
            .x = at.x - rects[slot].x - padding.left,
            .y = at.y - rects[slot].y - padding.top,
        };
        // A view that mounts none has every element it can be hit on inside
        // the bounds of what it painted.
        if (views.items(.children)[child].items.len == 0 and !contains(segments[views.items(.segment)[child]].bounds, inside)) continue;
        if (findIn(views, segments, child, inside, wanted, scale)) |hit| {
            under = hit;
            lowest_slot = slot;
        }
    }
    if (under) |hit| return hit;
    return if (own) |target| .{ .view = index, .target = target } else null;
}

/// Where `point`, in the coordinates of a view, falls among the rectangles
/// layout gave its tape, as seen by the element at `node`: moved by the
/// offsets of the scroll containers around the element. Null when the clip
/// of one of them, or of a box around the element that clips, leaves the
/// point out. `scale` is the window's, which places every offset.
pub fn reach(tape: *const Tape, node: u32, point: Point, scale: f32) ?Point {
    if (tape.clips.items.len == 0) return point;
    return reachInside(tape, tape.clipAround(node), point, scale);
}

/// `reach` for an element whose innermost clip around it is `innermost`,
/// which is all that the answer depends on.
fn reachInside(tape: *const Tape, innermost: u32, point: Point, scale: f32) ?Point {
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
        if (!contains(clips[at].rect, seen)) return null;
    }
    return .{ .x = point.x + total.x, .y = point.y + total.y };
}

/// `reach` for the elements of one tape, which keeps its last answer.
/// Siblings mostly stand in the same clips, as the rows of a list do, and
/// finding the clips around each of them again cost most of a frame that
/// scrolled a list of 64 rows.
const Reacher = struct {
    tape: *const Tape,
    point: Point,
    scale: f32,
    /// The innermost clip of the last answer, or null before the first.
    innermost: ?u32 = null,
    at: ?Point = null,

    fn reach(reacher: *Reacher, node: u32) ?Point {
        const tape = reacher.tape;
        if (tape.clips.items.len == 0) return reacher.point;
        const innermost = tape.clipAround(node);
        if (reacher.innermost != innermost) {
            reacher.innermost = innermost;
            reacher.at = reachInside(tape, innermost, reacher.point, reacher.scale);
        }
        return reacher.at;
    }
};

/// How far the scroll containers around the element at `node` move it up
/// and to the left, all together, as the scene places them at `scale`.
pub fn shift(tape: *const Tape, node: u32, scale: f32) Point {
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

/// Whether `point` is in `rect`. The right and bottom edges belong to
/// whatever starts there, so two elements side by side share no point.
fn contains(rect: Rect, point: Point) bool {
    return point.x >= rect.x and point.x < rect.x + rect.w and
        point.y >= rect.y and point.y < rect.y + rect.h;
}

/// The key of the element `hit` names.
pub fn keyOf(core: *const Core, hit: Hit) Tape.Key {
    const tape = &core.views.items(.tape)[hit.view];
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
        const views = core.views.slice();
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

test "the element under a point is the innermost one that takes the pointer" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const panel = named(top, "panel");

    try testing.expectEqual(named(panel, "button"), keyAt(core, 20, 15));
    // The padding around the button is the panel's.
    try testing.expectEqual(panel, keyAt(core, 5, 5));
    try testing.expectEqual(panel, keyAt(core, 60, 15));
    // A label is neither clickable nor has a hover look, so the panel under
    // it takes the pointer.
    try testing.expectEqual(panel, keyAt(core, 20, 50));
    // A hover look alone takes the pointer.
    try testing.expectEqual(named(top, "strip"), keyAt(core, 110, 50));
    // The row itself takes nothing.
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

    // The body declares more than the tape holds, and the tape cannot grow.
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
    const inner = named(Tape.hashKey(slot, .none, 0), "inner");

    // The slot is at 10, 20 and the view's content starts 5 further in.
    try testing.expectEqual(named(top, "before"), keyAt(core, 12, 12));
    try testing.expectEqual(slot, keyAt(core, 12, 22));
    try testing.expectEqual(inner, keyAt(core, 20, 30));
    // The inner element is 20 wide from x = 15, past the slot's padding.
    try testing.expectEqual(slot, keyAt(core, 14, 30));
    try testing.expectEqual(inner, keyAt(core, 15, 30));
    try testing.expectEqual(inner, keyAt(core, 34, 30));
    try testing.expectEqual(slot, keyAt(core, 35, 30));
    try testing.expectEqual(slot, keyAt(core, 20, 24));
    try testing.expectEqual(inner, keyAt(core, 20, 25));
    // Beside the inner element the view takes nothing, and the slot does.
    try testing.expectEqual(slot, keyAt(core, 50, 30));
    // The view runs past its slot and under the element declared after it.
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
    const column = Tape.hashKey(inner, .none, 0);
    try testing.expectEqual(named(column, "ghost"), keyAt(core, 5, 15));
    try testing.expectEqual(null, keyAt(core, 25, 15));
    try testing.expectEqual(null, keyAt(core, 5, 35));
}

test "the ancestors of a hit are its own target and those around it, through the slots of its views" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Host, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const slot = named(top, "slot");

    var ancestors: Ancestors = .init(core, find(core, .{ .x = 20, .y = 30 }, pointer).?);
    try testing.expectEqual(named(Tape.hashKey(slot, .none, 0), "inner"), keyOf(core, ancestors.next().?));
    // The frame around the inner element and the column around the slot
    // have no target, so the walk passes over them.
    try testing.expectEqual(slot, keyOf(core, ancestors.next().?));
    try testing.expectEqual(null, ancestors.next());
    try testing.expectEqual(null, ancestors.next());

    ancestors = .init(core, find(core, .{ .x = 12, .y = 12 }, pointer).?);
    try testing.expectEqual(named(top, "before"), keyOf(core, ancestors.next().?));
    try testing.expectEqual(null, ancestors.next());
}
