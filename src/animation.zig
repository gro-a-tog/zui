//! Animations: values of an element that move from frame to frame while no
//! body runs. One kind exists so far, the transition of `transform` that
//! `Box.transition` declares. Lane css-motion of `docs/research/css-engine.md`
//! adds the other properties and `@keyframes` to the same table, which keys
//! each entry by element and property and holds a value of the property's
//! kind.
//!
//! A body declares a transition as it declares its element, and keeps it as
//! long as its renders declare it: the first paint of the view that finds
//! the element no longer declaring it drops it, and a view that goes takes
//! its animations with it, as `timer` keeps a view's timers. When a render
//! declares a transform other than the one the element was going to, the
//! paint after it draws the element's plane at the transform it shows and
//! sets it off from there. Each frame after, `step` samples every running
//! transition at the window's clock, moves its plane with `scene.setPlane`,
//! and sorts each view it moved once. No body runs, nothing is laid out or
//! painted, and no record changes, so a renderer uploads nothing. A finished
//! transition leaves its plane at its target and asks for no more frames.
//!
//! An element that declares a transition is a plane of its own, at rest or
//! not, so that each frame moves a plane and paints nothing. Its tape keeps
//! what its body declared: `shownOf` gives paint the transform it shows.
//!
//! A window whose bodies declare no transition does no work for them. The
//! table is read only by the paint of a tape that declares a 3D record,
//! which `scene.paint` already tells from one with none, and `step` returns
//! at once when nothing runs.
//!
//! The table is a `std.array_hash_map.Auto` (std/array_hash_map.zig), whose
//! entries are one list that `step` walks in order and that keeps its
//! capacity when an entry goes, so a steady frame allocates nothing. The
//! scene holds it, beside what it holds of CSS's 3D space, so that paint
//! reads it. The functions that run each frame take the window's core, as
//! those of `timer` do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const motion = @import("motion.zig");
const scene = @import("scene.zig");
const space = @import("space.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Mat4 = space.Mat4;

/// What an animation moves.
pub const Property = enum(u8) {
    /// The element's `Box.transform`, which moves its plane.
    transform,
};

/// An element's property that a body declared a transition for.
pub const Key = struct {
    element: Tape.Key,
    property: Property,
};

/// One animated property of one element.
pub const Entry = struct {
    /// The segment of the element's view.
    segment: u32,
    /// The `generation` of that segment after the paint that last found the
    /// element declaring the transition.
    seen: u32,
    value: Value,
};

/// What an entry keeps, by the property it animates.
pub const Value = union(Property) {
    transform: Transform,
};

/// A transition of an element's transform.
pub const Transform = struct {
    /// The element's plane, as the last paint of its view numbered them.
    plane: u32,
    /// The transform the body declared last, where the element comes to
    /// rest.
    target: Mat4,
    /// The transition under way, or null when the element rests at
    /// `target`.
    running: ?motion.matrix.Transition = null,
};

/// The animations of one window.
pub const Table = struct {
    entries: std.array_hash_map.Auto(Key, Entry) = .empty,
    /// How many entries have a transition under way.
    running: u32 = 0,
    /// The window's clock, as `Window.runTimers` last set it, which paint
    /// samples a running transition at.
    now: Io.Timestamp align(8) = .zero,

    pub const empty: Table = .{};

    pub fn deinit(table: *Table, gpa: Allocator) void {
        table.entries.deinit(gpa);
        table.* = undefined;
    }
};

/// The transform that the element whose 3D record of `tape` is `declared`
/// shows: where its transition has it at the table's clock, where it rests
/// when its body has just declared another, and what its body declared
/// otherwise. Paint draws its plane there.
pub fn shownOf(table: *const Table, tape: *const Tape, declared: Tape.Transform) Mat4 {
    const own = declared.matrix orelse Mat4.identity;
    if (declared.transition == null) return own;
    const entry = table.entries.getPtr(.{ .element = tape.nodes.items(.key)[declared.node], .property = .transform }) orelse return own;
    const transform = entry.value.transform;
    if (transform.running) |running| return running.at(table.now);
    return transform.target;
}

/// Takes in what the paint of the tape of the view whose segment is `index`
/// found it declaring, after the paint numbered its planes: keeps each
/// transition it declares, starts or retargets the one of each element
/// whose transform changed, from the transform the paint drew it at, and
/// drops the view's entries that the tape no longer declares. A paint with
/// no render before it finds what the paint before found, and changes
/// nothing. `scene.paint` calls it for a tape that declares a 3D record,
/// before it sorts the view's contexts.
pub fn takeIn(drawn: *scene.Scene, gpa: Allocator, tape: *const Tape, index: u32) Allocator.Error!void {
    const table = &drawn.animations;
    const stamp = drawn.segments.items[index].generation;
    const keys = tape.nodes.items(.key);
    for (tape.declaredTransforms()) |declared| {
        const declared_transition = declared.transition orelse continue;
        const target = declared.matrix orelse Mat4.identity;
        const found = try table.entries.getOrPut(gpa, .{ .element = keys[declared.node], .property = .transform });
        if (!found.found_existing) {
            // An element's first transform is where it starts, not where it
            // goes.
            found.value_ptr.* = .{ .segment = index, .seen = stamp, .value = .{ .transform = .{ .plane = declared.plane, .target = target } } };
            continue;
        }
        const entry = found.value_ptr;
        entry.segment = index;
        entry.seen = stamp;
        const transform = &entry.value.transform;
        transform.plane = declared.plane;
        if (std.meta.eql(target, transform.target)) continue;
        change(table, transform, target, declared_transition.*);
        // A change that starts no transition jumps, and the paint drew the
        // plane where it was.
        if (transform.running == null) _ = scene.setPlane(drawn, index, declared.plane, target);
    }
    sweep(table, index, stamp);
}

/// Sends `transform` toward `target`, which its body declared at the
/// table's clock: from where it shows and how fast it moves when it is
/// running, and from rest otherwise. A transition with a delay waits where
/// the element shows, at rest. A transform that cannot be decomposed, or a
/// transition with no time, jumps, as CSS starts no transition between
/// values it cannot interpolate.
fn change(table: *Table, transform: *Transform, target: Mat4, declared: style.Transition) void {
    const now = table.now;
    const was_running = transform.running != null;
    const next: ?motion.matrix.Transition = if (transform.running) |running|
        (if (declared.delay.nanoseconds == 0) running.retarget(target, now, declared.timing) else .init(running.at(now), target, now.addDuration(declared.delay), declared.timing))
    else
        .init(transform.target, target, now.addDuration(declared.delay), declared.timing);
    transform.target = target;
    transform.running = if (next) |moving| (if (moving.isDone(now)) null else moving) else null;
    const is_running = transform.running != null;
    if (is_running and !was_running) table.running += 1;
    if (was_running and !is_running) table.running -= 1;
}

/// Drops the entries of the view whose segment is `index` that its paint
/// `stamp` did not find.
fn sweep(table: *Table, index: u32, stamp: u32) void {
    var at = table.entries.count();
    while (at != 0) {
        at -= 1;
        const entry = table.entries.values()[at];
        if (entry.segment != index or entry.seen == stamp) continue;
        if (entry.value.transform.running != null) table.running -= 1;
        table.entries.swapRemoveAt(at);
    }
}

/// Drops every entry of the view whose segment is `index`, which is going.
/// Out of line, as `timer.drop` is, so that a window with no animation pays
/// for the test before the call alone.
pub noinline fn drop(table: *Table, index: u32) void {
    var at = table.entries.count();
    while (at != 0) {
        at -= 1;
        const entry = table.entries.values()[at];
        if (entry.segment != index) continue;
        if (entry.value.transform.running != null) table.running -= 1;
        table.entries.swapRemoveAt(at);
    }
}

/// Moves the plane of every running transition to where it is at the
/// window's clock, sorts each view it moved once, and marks the scene to
/// compose again. A transition that is done leaves its plane at its target
/// and stops. `Window` calls it when the platform takes a frame, before the
/// frame, as it runs the frame timers. While a transition runs, each call
/// marks the scene, so the window draws a frame and asks for the next one,
/// even in a delay or between two steps of an easing, when nothing moves.
pub fn step(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    if (table.running == 0) return;
    const none = std.math.maxInt(u32);
    var moved: u32 = none;
    for (table.entries.values()) |*entry| {
        const transform = &entry.value.transform;
        const running = transform.running orelse continue;
        const is_done = running.isDone(core.now);
        const value = if (is_done) transform.target else running.at(core.now);
        if (is_done) {
            transform.running = null;
            table.running -= 1;
        }
        // A paint that failed may have left the plane out, and the next
        // paint draws it where it shows.
        if (!scene.setPlane(&core.scene, entry.segment, transform.plane, value)) continue;
        if (moved != entry.segment) {
            if (moved != none) try scene.sortPlanes(&core.scene, moved);
            moved = entry.segment;
        }
    }
    if (moved != none) try scene.sortPlanes(&core.scene, moved);
    core.is_stale = true;
}

/// Whether a transition is under way, so that the window needs the next
/// frame.
pub fn isRunning(table: *const Table) bool {
    return table.running != 0;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");
const pi = std.math.pi;

const linear_second: style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

/// A card seen through a perspective, which turns over in a second when
/// `flipped` says, with a face on each side.
const Card = struct {
    pub const Props = struct {
        flipped: *const bool,
        renders: *u32,
        /// Changes with `flipped` where a parent mounts the card.
        revision: u32 = 0,
    };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600 });
        defer ui.close(page);
        const card = ui.open(.{
            .id = .named("card"),
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 80 },
            .transform_style = .preserve_3d,
            .transform = if (props.flipped.*) .rotationY(pi) else null,
            .transition = &linear_second,
        });
        defer ui.close(card);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 80 }, .background = .rgb(0x2050c0), .backface_visibility = .hidden, .transform = .rotationY(pi) }));
        // Laid out under the back face, and moved up onto it.
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 80 }, .background = .rgb(0xc03020), .backface_visibility = .hidden, .transform = .translation(.{ .x = 0, .y = -80, .z = 0 }) }));
    }
};

fn expectNear(expected: Mat4, actual: Mat4) !void {
    const rows = [_][2]space.Vec4{ .{ expected.r0, actual.r0 }, .{ expected.r1, actual.r1 }, .{ expected.r2, actual.r2 }, .{ expected.r3, actual.r3 } };
    for (rows) |pair| {
        try testing.expectApproxEqAbs(pair[0].x, pair[1].x, 1e-5);
        try testing.expectApproxEqAbs(pair[0].y, pair[1].y, 1e-5);
        try testing.expectApproxEqAbs(pair[0].z, pair[1].z, 1e-5);
        try testing.expectApproxEqAbs(pair[0].w, pair[1].w, 1e-5);
    }
}

/// The card's transform where CSS's interpolation puts it `fraction` of
/// the way from facing the viewer to turned over.
fn cssFlip(fraction: f32) Mat4 {
    const matrix = motion.matrix;
    return matrix.recompose(matrix.interpolate(matrix.decompose(.identity).?, matrix.decompose(.rotationY(pi)).?, fraction));
}

test "the frames of a transition move its plane as CSS interpolates it, and run no body, no layout and no paint" {
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{ .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    try testing.expect(!driver.window.hasFrameTimers());

    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    // The frame that starts it runs the body, and paints the card where it
    // was.
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expect(driver.window.hasFrameTimers());
    const segment = core.views.items(.segment)[0];
    const spatial = &core.scene.spatial.items[segment];
    try expectNear(.identity, spatial.planes.items[0].transform);
    const generation = core.scene.segments.items[segment].generation;
    const held = core.scene.segments.items[spatial.segment].generation;

    for (1..10) |tenth| {
        try harness.advance(.fromMilliseconds(100));
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(0, frame.stats.segments_painted);
        // No record changed, so a renderer has nothing to upload.
        try testing.expectEqual(generation, core.scene.segments.items[segment].generation);
        try testing.expectEqual(held, core.scene.segments.items[spatial.segment].generation);
        try expectNear(cssFlip(@as(f32, @floatFromInt(tenth)) / 10), spatial.planes.items[0].transform);
        try testing.expect(driver.window.hasFrameTimers());
    }
    try harness.advance(.fromMilliseconds(100));
    // Done, at its target as the body declared it, and asking for nothing.
    try testing.expectEqual(Mat4.rotationY(pi), spatial.planes.items[0].transform);
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.lastFrame().frames);
    try testing.expectEqual(2, renders);
}

test "a body that declares the same transform mid-way leaves the transition alone" {
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{ .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(400));
    driver.window.invalidate();
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    const spatial = &core.scene.spatial.items[core.views.items(.segment)[0]];
    try expectNear(cssFlip(0.5), spatial.planes.items[0].transform);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(cssFlip(0.75), spatial.planes.items[0].transform);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Mat4.rotationY(pi), spatial.planes.items[0].transform);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a new transform mid-way turns the card back from where it is" {
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{ .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(400));
    const spatial = &core.scene.spatial.items[core.views.items(.segment)[0]];
    const shown = spatial.planes.items[0].transform;

    flipped = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    // The body ran and the card stays where it was.
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try expectNear(shown, spatial.planes.items[0].transform);
    // A few milliseconds on, it has moved a little and jumped nowhere.
    const angle = struct {
        fn of(m: Mat4) f32 {
            return std.math.atan2(@abs(m.r0.z), m.r0.x);
        }
    }.of;
    try harness.advance(.fromMilliseconds(5));
    try testing.expectApproxEqAbs(angle(shown), angle(spatial.planes.items[0].transform), 0.05);
    try testing.expect(driver.window.hasFrameTimers());
    // And it comes to rest facing the viewer.
    try harness.advance(.fromMilliseconds(1000));
    try testing.expectEqual(Mat4.identity, spatial.planes.items[0].transform);
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(3, renders);
}

test "a view that goes takes its transitions with it" {
    const Host = struct {
        pub const Props = struct { shows: *const bool, flipped: *const bool, renders: *u32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(page);
            if (props.shows.*) _ = ui.mount(Card, .{ .flipped = props.flipped, .renders = props.renders, .revision = @intFromBool(props.flipped.*) }, .{ .id = .named("card"), .width = .fill, .height = .fill });
        }
    };
    var shows = true;
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Host, .{ .shows = &shows, .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.window.core.scene.animations.running);
    shows = false;
    driver.window.invalidate();
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.window.core.scene.animations.entries.count());
    try testing.expect(!driver.window.hasFrameTimers());
}
