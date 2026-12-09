//! Autoscroll: while a drag holds the pointer near or past the edge of a
//! scroll container around the element it drags, the container scrolls
//! toward that edge at each frame, the faster the farther the pointer is,
//! as GTK 4 scrolls a scrolled window under a drag that leaves it.
//!
//! Each axis goes to the innermost container around the dragged element
//! that can still move along it toward the pointer, as a wheel's scroll
//! goes. A step scrolls as a wheel does, through `Window.scrollTo`, so it
//! lays out nothing, and the bars of the container show.
//!
//! A step that scrolls is a step of the drag too: the content moved under a
//! pointer that stayed, so the dragged element's body hears a move with the
//! pointer where it is and its point in the element where the scroll put
//! it, as `Pointer` tells it of a move of the pointer. A selection that a
//! drag extends grows while the container scrolls, and only the bodies on
//! the way to the dragged element's view run for it, as for any move.
//!
//! The clock is the window's, which `Window.runTimers` sets and calls
//! `step` after, as the caret of `field` blinks on it. The window asks the
//! platform for frames while a drag is under way, so the first step comes
//! at the next frame.

const std = @import("std");
const Allocator = std.mem.Allocator;
const event_pass = @import("event_pass.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Point = geometry.Point;

/// How far inside a container's edge, in logical pixels, a drag starts to
/// scroll it.
pub const zone: f32 = 24;

/// How fast a container scrolls for each logical pixel the pointer is into
/// its zone or past its edge, in logical pixels a second, and the fastest.
pub const gain: f32 = 20;
pub const max_speed: f32 = 2400;

/// The longest time one step scrolls for, in nanoseconds, so that a frame
/// that comes late after a stall does not throw the content far.
pub const max_step_ns: i64 = 100 * std.time.ns_per_ms;

/// What the window keeps of an autoscroll.
pub const State = struct {
    /// When the last step scrolled, on the window's clock, in nanoseconds,
    /// or null when none did.
    last: ?i64 = null,
};

/// How fast a container scrolls with the pointer `distance` logical pixels
/// into its zone or past its edge, in logical pixels a second.
pub fn speedAt(distance: f32) f32 {
    return @min(max_speed, @max(distance, 0) * gain);
}

/// Whether a drag is under way, which may scroll at the next frame.
pub fn isPending(core: *const Core) bool {
    const held = core.pointer.held orelse return false;
    return held.dragged != null;
}

/// Scrolls each container whose edge the drag holds the pointer near or
/// past, by its speed for the time since the step before, and tells the
/// dragged element's body of the move when the content moved by a device
/// pixel or more. The first step of a drag that reaches a zone scrolls
/// nothing and starts the clock.
pub fn step(core: *Core) Allocator.Error!void {
    const state = &core.autoscrolling;
    const held = core.pointer.held orelse {
        state.last = null;
        return;
    };
    const at = held.dragged orelse {
        state.last = null;
        return;
    };
    const now: i64 = @intCast(core.now.nanoseconds);
    const elapsed: f32 = if (state.last) |last|
        @as(f32, @floatFromInt(std.math.clamp(now - last, 0, max_step_ns))) / std.time.ns_per_s
    else
        0;
    var is_scrolling = false;
    var has_moved = false;
    var has_x = false;
    var has_y = false;
    const target = Pointer.locate(core, held.over.ref) orelse {
        state.last = null;
        return;
    };
    const dragged = core.views.items(.tape)[target.view].targets.items[target.target].node;
    const before = hit.pointInElement(core, target.view, dragged, at);
    var ancestors: hit.Ancestors = .init(core, target);
    while (ancestors.next()) |each| {
        const tape = &core.views.items(.tape)[each.view];
        const found = tape.targets.items[each.target];
        if (!found.flags.scrolls) continue;
        const clip = tape.clipOf(found.node) orelse continue;
        const entry = tape.clips.items[clip];
        const inside = hit.pointInElement(core, each.view, found.node, at) orelse continue;
        const rect = tape.nodes.items(.rect)[found.node];
        var velocity = velocityOf(entry, .{ .x = inside.x - (entry.rect.x - rect.x), .y = inside.y - (entry.rect.y - rect.y) });
        if (has_x) velocity.x = 0;
        if (has_y) velocity.y = 0;
        if (velocity.x == 0 and velocity.y == 0) continue;
        has_x = has_x or velocity.x != 0;
        has_y = has_y or velocity.y != 0;
        is_scrolling = true;
        _ = core.scrollTo(each.view, clip, .{ .x = entry.offset.x + (velocity.x * elapsed), .y = entry.offset.y + (velocity.y * elapsed) });
        // A step that moves the content by less than a device pixel draws
        // nothing new, as `Window.scrollTo` says, and tells the body nothing.
        const scale = core.scene.scale;
        if (!std.meta.eql(tape.clips.items[clip].placed(scale), entry.placed(scale))) has_moved = true;
    }
    state.last = if (is_scrolling) now else null;
    if (has_moved) try deliverMove(core, held, target, dragged, before);
}

/// Tells the body of the element that `held` drags, at `target` with
/// element `node`, that a scroll moved it under the pointer, which stays
/// where the drag's last step left it. `before` is where the pointer was in
/// the element before the scroll. As `Pointer` delivers a move.
fn deliverMove(core: *Core, held: Pointer.Held, target: hit.Hit, node: u32, before: ?Point) Allocator.Error!void {
    const at = held.dragged.?;
    var drag: Pointer.Drag = .{ .button = held.button, .phase = .move, .start = held.start, .position = at, .previous = at };
    drag.local.start = hit.pointInElement(core, target.view, node, drag.start) orelse drag.local.start;
    drag.local.previous = before orelse drag.local.start;
    drag.local.position = hit.pointInElement(core, target.view, node, at) orelse drag.local.previous;
    try event_pass.run(core, target.view, .{ .pointer = .{
        .target = held.over.ref.element,
        .event = .{ .drag = drag },
    } });
}

/// How fast `clip` scrolls along each axis with the pointer at `at`, from
/// the top-left corner of its rectangle, in logical pixels a second: toward
/// the edge whose zone holds the pointer or that it is past, along an axis
/// the clip scrolls and can still move along that way.
fn velocityOf(clip: Tape.Clip, at: Point) Point {
    const limit = clip.limit();
    return .{
        .x = if (limit.x > 0) along(at.x, clip.rect.w, clip.offset.x, limit.x) else 0,
        .y = if (limit.y > 0) along(at.y, clip.rect.h, clip.offset.y, limit.y) else 0,
    };
}

/// The velocity along one axis of a container `length` long, moved by
/// `offset` of `limit`, with the pointer at `at` along it.
fn along(at: f32, length: f32, offset: f32, limit: f32) f32 {
    // A container shorter than both zones scrolls from its middle.
    const width = @min(zone, length / 2);
    if (at < width and offset > 0) return -speedAt(width - at);
    if (at > length - width and offset < limit) return speedAt(at - (length - width));
    return 0;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const scene = @import("scene.zig");
const Ui = @import("Ui.zig");
const Color = geometry.Color;

test "the speed grows with how far the pointer is into the zone or past the edge, up to the fastest" {
    try testing.expectEqual(0, speedAt(0));
    try testing.expectEqual(160, speedAt(8));
    try testing.expectEqual(480, speedAt(24));
    try testing.expectEqual(1280, speedAt(64));
    try testing.expectEqual(max_speed, speedAt(1000));
}

/// Twenty rows of 30 that a drag can take, in a container 100 high at the
/// top of a window 120 wide, which scrolls them by 500 at most.
const Dragged = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Dragged, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..20) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x336699), .draggable = true }));
    }
};

test "a drag past the bottom edge scrolls the container faster the farther it goes, and lays out nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(Dragged, .{ .runs = &runs }, .{ .size = .{ .w = 120, .h = 200 } });
    const list: Harness.Target = .{ .id = .named("list") };
    const from: Point = .{ .x = 60, .y = 40 };
    try driver.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
    });
    // The pointer 8 into the zone, at the edge, and 40 past it, for a tenth
    // of a second each.
    var offset: f32 = 0;
    for ([_]f32{ 84, 100, 140 }, [_]f32{ 160, 480, 1280 }) |y, speed| {
        try driver.moveTo(.{ .x = 60, .y = y });
        const before = runs;
        // The first frame starts the clock, and the next scrolls.
        try harness.advance(.fromMilliseconds(16));
        try harness.advance(.fromMilliseconds(100));
        offset += speed / 10;
        try testing.expectApproxEqAbs(offset, (try driver.scrollOffset(list)).y, 0.01);
        // The dragged element's body hears the step, in an event pass and
        // in the render after it, and declares what it declared.
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(1, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(before + 2, runs);
        try testing.expect(isPending(&driver.window.core));
        // The pointer leaves the zone for a frame, which stops the clock.
        try driver.moveTo(from);
        try harness.advance(.fromMilliseconds(16));
        try testing.expectEqual(null, driver.window.core.autoscrolling.last);
    }
    // Back near the top, it scrolls up.
    try driver.moveTo(.{ .x = 60, .y = 0 });
    try harness.advance(.fromMilliseconds(16));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectApproxEqAbs(offset - 48, (try driver.scrollOffset(list)).y, 0.01);
    // A release ends it.
    try driver.release();
    try testing.expect(!isPending(&driver.window.core));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectApproxEqAbs(offset - 48, (try driver.scrollOffset(list)).y, 0.01);
}

/// Twenty rows of 30 in a container 100 high, as in `Dragged`, which a drag
/// selects from the row it starts on to the row under the pointer, as the
/// list of `examples/component.zig` does, and a view under the container
/// that counts its runs.
const Selecting = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        selection: ?struct { start: u32, end: u32 } = null,
        runs: u32 = 0,
        sibling_runs: u32 = 0,
    };

    const row: Color = .rgb(0x336699);
    const selected: Color = .rgb(0xbfdbfe);

    pub fn render(_: *Selecting, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 } });
            defer ui.close(list);
            for (0..20) |i| {
                const index: u32 = @intCast(i);
                const is_selected = if (props.log.selection) |range| index >= range.start and index <= range.end else false;
                const node = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = if (is_selected) selected else row, .draggable = true });
                defer ui.close(node);
                if (ui.dragged(node)) |drag| {
                    const reached = @as(f32, @floatFromInt(index)) + @floor(drag.local.position.y / 30);
                    props.log.selection = .{ .start = index, .end = @intFromFloat(std.math.clamp(reached, 0, 19)) };
                }
            }
        }
        _ = ui.mount(Sibling, .{ .log = props.log }, .{ .id = .named("sibling"), .width = .fill, .height = .{ .fixed = 20 } });
    }

    const Sibling = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Sibling, ui: *Ui, props: Sibling.Props) !void {
            props.log.sibling_runs += 1;
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x999999) }));
        }
    };
};

fn countSelected(records: []const scene.Record) usize {
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, Selecting.selected)) count += 1;
    }
    return count;
}

test "each step of an autoscroll extends a drag's selection to the row under the pointer, and runs no body but the selection's" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Selecting.Log = .{};
    const driver = try harness.openWindow(Selecting, .{ .log = &log }, .{ .size = .{ .w = 120, .h = 200 } });
    const from: Point = .{ .x = 60, .y = 40 };
    try driver.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
    });
    // The pointer 40 past the bottom edge, over row 4 of the list as it
    // stands: the drag selects rows 1 to 4.
    try driver.moveTo(.{ .x = 60, .y = 140 });
    try testing.expectEqual(1, log.selection.?.start);
    try testing.expectEqual(4, log.selection.?.end);
    // The first frame starts the clock, and each next one scrolls the list
    // by 128 under a pointer that stays, which the selection follows.
    try harness.advance(.fromMilliseconds(16));
    // A step that moves the list by less than a pixel runs no body, as the
    // app's second step of a frame, right after the first, does.
    try harness.advance(.fromMicroseconds(100));
    try testing.expectEqual(0, driver.lastFrame().stats.event_passes);
    try testing.expectEqual(4, log.selection.?.end);
    for ([_]u32{ 8, 13 }, 1..) |end, step_count| {
        const runs = log.runs;
        const sibling_runs = log.sibling_runs;
        try harness.advance(.fromMilliseconds(100));
        try testing.expectApproxEqAbs(0.128 + @as(f32, @floatFromInt(128 * step_count)), (try driver.scrollOffset(.{ .id = .named("list") })).y, 0.01);
        try testing.expectEqual(1, log.selection.?.start);
        try testing.expectEqual(end, log.selection.?.end);
        // One event pass, which runs the body that holds the selection, and
        // the render after it, and no body of the view beside it.
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(1, frame.stats.event_passes);
        try testing.expectEqual(1, frame.stats.event_views);
        try testing.expectEqual(1, frame.stats.views_rendered);
        try testing.expectEqual(runs + 2, log.runs);
        try testing.expectEqual(sibling_runs, log.sibling_runs);
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(end, countSelected(records));
    }
    // A frame with the pointer out of the zone scrolls nothing and runs no
    // body.
    try driver.moveTo(.{ .x = 60, .y = 50 });
    const runs = log.runs;
    try harness.advance(.fromMilliseconds(16));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.lastFrame().stats.event_passes);
    try testing.expectEqual(runs, log.runs);
    try driver.release();
}
