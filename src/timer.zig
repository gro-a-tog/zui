//! Timers: how a view asks to run again later, or on the next frame.
//!
//! A body declares a timer while it renders, with `Ui.runAfter`,
//! `Ui.runEvery` or `Ui.runNextFrame`, as it declares an element: the
//! render that declares it keeps it, and the first render that does not
//! drops it. A timer the view already has keeps its deadline, so a view
//! that renders for another reason does not put its timer off. A view that
//! goes takes its timers with it.
//!
//! When a timer comes due, its view runs in an event pass where
//! `Ui.isDue` names the timer, and then renders. The views above it run as
//! the path to it, as they do for a click. Nothing else runs. A timer that
//! repeats comes due again a whole number of periods after it was first
//! due, so it keeps its beat, and a loop that woke late runs it once and
//! not once for each period it missed.
//!
//! Time is the window's clock, which whoever drives the window sets: the
//! app from `std.Io.Clock.awake`, and `zui.testing.Harness` from a clock a
//! test moves by hand. A frame timer comes due when the platform takes the
//! next frame, and the harness takes one in each `advance`.
//!
//! The queue is a `std.PriorityQueue` (std/priority_queue.zig) ordered by
//! deadline, so the app finds how long it may sleep from its first item.
//! The functions take the window's core, as those of `event_pass` and
//! `focus` do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Io = std.Io;
const animation = @import("animation.zig");
const event_pass = @import("event_pass.zig");
const Tape = @import("Tape.zig");
const view_transition = @import("view_transition.zig");
const Core = @import("Window.zig");

/// When a timer comes due.
pub const Kind = enum {
    /// Once, its delay after the render that declared it first.
    once,
    /// Every period, counted from the render that declared it first.
    every,
    /// At the next frame the platform takes.
    frame,
};

/// A timer that a view declared and that has not come due.
pub const Timer = struct {
    /// When it comes due on the window's clock. A frame timer has no time
    /// and sorts last.
    deadline: Io.Timestamp,
    /// How far apart a repeating timer comes due.
    period: Io.Duration,
    /// The view that declared it.
    view: u32,
    /// The id the view gave it.
    id: Tape.Id,
    /// The view's `renders` when its body last declared the timer.
    seen: u32,
    kind: Kind,

    fn order(_: void, a: Timer, b: Timer) std.math.Order {
        return std.math.order(a.deadline.nanoseconds, b.deadline.nanoseconds);
    }
};

/// A window's timers, the one that comes due first at the front.
pub const Queue = std.PriorityQueue(Timer, void, Timer.order);

/// A timer that came due: the view that declared it, and the id it gave
/// it. `event_pass.Delivery.timer` carries it to the bodies on the path.
pub const Fired = struct {
    view: u32,
    id: Tape.Id,
};

const frame_deadline: Io.Timestamp = .{ .nanoseconds = std.math.maxInt(i96) };

/// The `view` of a timer that no view declared: one of the window's own,
/// which no render sweeps and no view takes with it.
const own = std.math.maxInt(u32);

/// Asks that the window's own work `id` run at the next frame the platform
/// takes, with no view and no body: `view_transition.timer_id` for the
/// step of a view transition, and `animation.timer_id` for the telling of
/// motions. Asked again before that frame, it changes nothing. The work
/// must not ask from inside itself, since `runFrame` runs until no frame
/// timer is left: it asks after the paint of the frame it caused.
pub fn declareOwn(core: *Core, id: Tape.Id) Allocator.Error!void {
    if (find(core, own, id) != null) return;
    try core.timers.push(core.gpa, .{ .deadline = frame_deadline, .period = .zero, .view = own, .id = id, .seen = 0, .kind = .frame });
}

/// Declares timer `id` of view `index`, whose body is rendering. A timer the
/// view has already keeps its deadline. A new one comes due `delay` after
/// the window's clock, or at the next frame for `.frame`, where `delay` is
/// not read. A repeating timer needs a period above zero.
pub fn declare(core: *Core, index: u32, id: Tape.Id, kind: Kind, delay: Io.Duration) Allocator.Error!void {
    assert(kind != .every or delay.nanoseconds > 0);
    const renders = core.views.items(.renders)[index];
    if (find(core, index, id)) |at| {
        const pending = &core.timers.items[at];
        if (pending.kind == kind) {
            pending.seen = renders;
            pending.period = delay;
            return;
        }
        // A timer that changes its kind starts over.
        _ = core.timers.popIndex(at);
    }
    try core.timers.push(core.gpa, .{
        .deadline = if (kind == .frame) frame_deadline else core.now.addDuration(delay),
        .period = delay,
        .view = index,
        .id = id,
        .seen = renders,
        .kind = kind,
    });
}

/// Drops the timers of view `index` that the render ending now did not
/// declare. `Window` calls it at the end of each render of a window that
/// has a timer. Out of line, as `hashLong` is in std/hash/xxhash.zig, so
/// that the render of a window with none pays only for that test.
pub noinline fn sweep(core: *Core, index: u32) void {
    const renders = core.views.items(.renders)[index];
    // A removal reorders the heap, so each search starts again.
    search: while (true) {
        for (core.timers.items, 0..) |pending, at| {
            if (pending.view == index and pending.seen != renders) {
                _ = core.timers.popIndex(at);
                continue :search;
            }
        }
        return;
    }
}

/// Drops every timer of view `index`, which is going. Out of line for the
/// reason `sweep` is.
pub noinline fn drop(core: *Core, index: u32) void {
    search: while (true) {
        for (core.timers.items, 0..) |pending, at| {
            if (pending.view == index) {
                _ = core.timers.popIndex(at);
                continue :search;
            }
        }
        return;
    }
}

/// Sets the window's clock to `now`, then runs the view of each timer that
/// is due by then, in the order they came due, and marks it to render. A
/// view with two timers due runs once for each.
pub fn runDue(core: *Core, now: Io.Timestamp) Allocator.Error!void {
    core.now = now;
    while (core.timers.peek()) |next| {
        if (next.kind == .frame or next.deadline.nanoseconds > now.nanoseconds) return;
        var due = core.timers.pop().?;
        if (due.kind == .every) {
            due.deadline = nextBeat(due, now);
            // The pop left room for it.
            try core.timers.push(core.gpa, due);
        }
        try fire(core, due);
    }
}

/// Runs the view of each frame timer and marks it to render. A body that
/// declares its frame timer again while it renders runs at the frame after.
pub fn runFrame(core: *Core) Allocator.Error!void {
    while (findFrame(core)) |at| try fire(core, core.timers.popIndex(at));
}

/// When the first timer that has a time comes due, if one does.
pub fn nextDeadline(core: *const Core) ?Io.Timestamp {
    const next = core.timers.peek() orelse return null;
    return if (next.kind == .frame) null else next.deadline;
}

/// Whether a view waits for the next frame.
pub fn hasFrame(core: *Core) bool {
    return findFrame(core) != null;
}

fn fire(core: *Core, due: Timer) Allocator.Error!void {
    if (due.view == own) return fireOwn(core, due.id);
    try event_pass.run(core, due.view, .{ .timer = .{ .view = due.view, .id = due.id } });
}

/// Runs the window's own work `id`. Out of line, as `sweep` is, so that a
/// timer of a view fires as it did.
noinline fn fireOwn(core: *Core, id: Tape.Id) Allocator.Error!void {
    if (id == view_transition.timer_id) return view_transition.step(core);
    return animation.tell(core);
}

/// The first deadline of a repeating timer after `now`, a whole number of
/// periods after its last.
fn nextBeat(due: Timer, now: Io.Timestamp) Io.Timestamp {
    const late = now.nanoseconds - due.deadline.nanoseconds;
    const beats = @divFloor(late, due.period.nanoseconds) + 1;
    return .{ .nanoseconds = due.deadline.nanoseconds + (beats * due.period.nanoseconds) };
}

fn find(core: *const Core, index: u32, id: Tape.Id) ?usize {
    for (core.timers.items, 0..) |pending, at| {
        if (pending.view == index and pending.id == id) return at;
    }
    return null;
}

fn findFrame(core: *const Core) ?usize {
    for (core.timers.items, 0..) |pending, at| {
        if (pending.kind == .frame) return at;
    }
    return null;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

fn ms(n: i64) Io.Duration {
    return .fromMilliseconds(n);
}

/// What the views of these tests saw.
const Log = struct {
    /// Runs of each view's body, in either mode.
    runs: [4]u32 = @splat(0),
    /// Timers heard, by view, in the order they came due.
    heard: [16]struct { view: u8, id: Tape.Id } = undefined,
    heard_len: usize = 0,
    /// What `Ui.now` said in the last run of each view.
    seen_now: [4]Io.Timestamp = @splat(.zero),

    fn count(log: *const Log, view: u8, id: Tape.Id) u32 {
        var n: u32 = 0;
        for (log.heard[0..log.heard_len]) |entry| {
            if (entry.view == view and entry.id == id) n += 1;
        }
        return n;
    }

    fn hear(log: *Log, ui: *const Ui, view: u8, ids: []const Tape.Id) void {
        log.runs[view] += 1;
        log.seen_now[view] = ui.now();
        for (ids) |id| {
            if (!ui.isDue(id)) continue;
            log.heard[log.heard_len] = .{ .view = view, .id = id };
            log.heard_len += 1;
        }
    }
};

const blink: Tape.Id = .named("blink");
const tick: Tape.Id = .named("tick");
const later: Tape.Id = .named("later");

/// A root with two children. The first declares a timer while its props say
/// so, and the second declares none.
const Pair = struct {
    pub const Props = struct { log: *Log, arm: *const bool };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        props.log.hear(ui, 0, &.{blink});
        const page = ui.open(.{ .width = .fill, .height = .fill, .gap = 4 });
        defer ui.close(page);
        _ = ui.mount(Armed, .{ .log = props.log, .arm = props.arm.* }, .{ .id = .named("armed"), .width = .fill });
        _ = ui.mount(Idle, .{ .log = props.log }, .{ .id = .named("idle"), .width = .fill });
    }

    const Armed = struct {
        pub const Props = struct { log: *Log, arm: bool };

        pub fn render(_: *Armed, ui: *Ui, props: Armed.Props) !void {
            props.log.hear(ui, 1, &.{blink});
            if (props.arm) ui.runAfter(blink, ms(500));
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0x223344) }));
        }
    };

    const Idle = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Idle, ui: *Ui, props: Idle.Props) !void {
            props.log.hear(ui, 2, &.{blink});
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0x334455) }));
        }
    };
};

test "a timer runs only its view and the path to it, when it is due and not before" {
    var log: Log = .{};
    var arm = true;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pair, .{ .log = &log, .arm = &arm }, .{});
    try testing.expectEqual([4]u32{ 1, 1, 1, 0 }, log.runs);

    try harness.advance(ms(499));
    try testing.expectEqual([4]u32{ 1, 1, 1, 0 }, log.runs);
    try testing.expectEqual(0, driver.lastFrame().frames);

    try harness.advance(ms(1));
    // The root and the timer's view each ran in the event pass and again
    // to render. The other child ran in neither.
    try testing.expectEqual([4]u32{ 3, 3, 1, 0 }, log.runs);
    try testing.expectEqual(1, log.heard_len);
    try testing.expectEqual(1, log.count(1, blink));
    try testing.expectEqual(1, driver.lastFrame().frames);
    try testing.expectEqual(2, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(2, driver.lastFrame().stats.event_views);
    try testing.expectEqual(500_000_000, log.seen_now[1].nanoseconds);

    // The render after it declared the timer again, from then.
    try harness.advance(ms(499));
    try testing.expectEqual(1, log.heard_len);
    try harness.advance(ms(1));
    try testing.expectEqual(2, log.count(1, blink));
    try testing.expectEqual(1, log.runs[2]);
}

test "a render that declares the timer no more drops it" {
    var log: Log = .{};
    var arm = true;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pair, .{ .log = &log, .arm = &arm }, .{});
    try testing.expect(driver.window.nextDeadline() != null);

    arm = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(null, driver.window.nextDeadline());
    try harness.advance(ms(5000));
    try testing.expectEqual(0, log.heard_len);
}

/// A view that ticks every 100 milliseconds.
const Metronome = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Metronome, ui: *Ui, props: Props) !void {
        props.log.hear(ui, 0, &.{tick});
        ui.runEvery(tick, ms(100));
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x101010) }));
    }
};

test "a repeating timer runs once per period, keeps its beat when the loop is late, and is not put off by a render" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Metronome, .{ .log = &log }, .{});

    for (1..6) |beat| {
        try harness.advance(ms(100));
        try testing.expectEqual(beat, log.count(0, tick));
    }
    try harness.advance(ms(50));
    try testing.expectEqual(5, log.count(0, tick));
    try harness.advance(ms(50));
    try testing.expectEqual(6, log.count(0, tick));

    // At 950 the beat of 700 is 250 late. It runs once, and the next beat
    // is 1000, on the grid of the first.
    try harness.advance(ms(350));
    try testing.expectEqual(7, log.count(0, tick));
    try testing.expectEqual(1_000_000_000, driver.window.nextDeadline().?.nanoseconds);

    // A render for another reason keeps the deadline.
    try harness.advance(ms(30));
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(1_000_000_000, driver.window.nextDeadline().?.nanoseconds);
    try harness.advance(ms(19));
    try testing.expectEqual(7, log.count(0, tick));
    try harness.advance(ms(1));
    try testing.expectEqual(8, log.count(0, tick));
}

/// A view that declares two timers due at once and a third due later.
const Juggler = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Juggler, ui: *Ui, props: Props) !void {
        props.log.hear(ui, 0, &.{ blink, tick, later });
        ui.runAfter(blink, ms(100));
        ui.runAfter(tick, ms(100));
        ui.runAfter(later, ms(250));
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x101010) }));
    }
};

test "two timers of one view are both heard, each in a pass of its own" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Juggler, .{ .log = &log }, .{});

    try harness.advance(ms(100));
    try testing.expectEqual(1, log.count(0, blink));
    try testing.expectEqual(1, log.count(0, tick));
    try testing.expectEqual(0, log.count(0, later));
    try testing.expectEqual(2, driver.lastFrame().stats.event_passes);
    // One render shows what both passes did.
    try testing.expectEqual(1, driver.lastFrame().frames);

    // The two that came due declared themselves again at 100, so they
    // come due at 200, before the third.
    try harness.advance(ms(150));
    try testing.expectEqual(1, log.count(0, later));
    try testing.expectEqual(2, log.count(0, blink));
    try testing.expectEqual(2, log.count(0, tick));
}

/// A root that mounts a view with a timer while the app says so.
const Shelf = struct {
    pub const Props = struct { log: *Log, show: *const bool };

    pub fn render(_: *Shelf, ui: *Ui, props: Props) !void {
        props.log.hear(ui, 0, &.{blink});
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        if (props.show.*) _ = ui.mount(Pair.Armed, .{ .log = props.log, .arm = true }, .{ .id = .named("armed") });
    }
};

test "a timer of a view that went is dropped, and a view in its place starts its own" {
    var log: Log = .{};
    var show = true;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Shelf, .{ .log = &log, .show = &show }, .{});

    try harness.advance(ms(300));
    show = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(null, driver.window.nextDeadline());
    try harness.advance(ms(1000));
    try testing.expectEqual(0, log.heard_len);

    // The new view in the same slot counts from when it came, and the
    // deadline of the one that went is not heard.
    show = true;
    driver.window.invalidate();
    try driver.settle();
    try harness.advance(ms(499));
    try testing.expectEqual(0, log.heard_len);
    try harness.advance(ms(1));
    try testing.expectEqual(1, log.count(1, blink));
}

/// A view that runs at each frame for three frames.
const Fader = struct {
    frames: u32 = 0,

    pub const Props = struct { log: *Log };

    const fade: Tape.Id = .named("fade");

    pub fn render(self: *Fader, ui: *Ui, props: Props) !void {
        props.log.hear(ui, 0, &.{fade});
        if (ui.isDue(fade)) self.frames += 1;
        if (self.frames < 3) ui.runNextFrame(fade);
        ui.close(ui.open(.{ .width = .{ .fixed = @floatFromInt(10 * self.frames) }, .height = .{ .fixed = 10 }, .background = .rgb(0x101010) }));
    }
};

test "a view that asks for the next frame runs once a frame for as long as it asks" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Fader, .{ .log = &log }, .{});
    try testing.expect(driver.window.hasFrameTimers());
    // A frame timer has no deadline, so an app does not sleep on it.
    try testing.expectEqual(null, driver.window.nextDeadline());

    for (1..4) |frame| {
        try harness.advance(.zero);
        try testing.expectEqual(frame, log.count(0, Fader.fade));
        try testing.expectEqual(1, driver.lastFrame().frames);
    }
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.zero);
    try testing.expectEqual(3, log.count(0, Fader.fade));
    try testing.expectEqual(0, driver.lastFrame().frames);
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(30, records[0].rect.w);
}

test "a timer's warm turn allocates nothing" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Metronome, .{ .log = &log }, .{});
    try harness.advance(ms(100));
    for (0..5) |_| {
        try harness.advance(ms(100));
        try testing.expectEqual(1, driver.lastFrame().frames);
        try testing.expectEqual(0, driver.lastFrame().allocations);
    }
    try testing.expectEqual(6, log.count(0, tick));
}

/// A view that asks for the next frame twice, under two ids.
const Twins = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Twins, ui: *Ui, props: Props) !void {
        props.log.hear(ui, 0, &.{ blink, tick });
        ui.runNextFrame(blink);
        ui.runNextFrame(tick);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x101010) }));
    }
};

test "every timer that asked for the next frame is heard at it" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Twins, .{ .log = &log }, .{});
    for (1..3) |frame| {
        try harness.advance(.zero);
        try testing.expectEqual(frame, log.count(0, blink));
        try testing.expectEqual(frame, log.count(0, tick));
        try testing.expectEqual(1, driver.lastFrame().frames);
    }
}
