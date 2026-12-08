//! A watch on a main loop that hangs: a task of its own that reports when
//! the loop has neither finished a frame nor gone back to waiting within a
//! set time, and names the stage the loop is in from the zones and the last
//! mark of `zui.trace`.
//!
//! Debug builds have it, and a release build that asks with
//! `-Dhang-monitor`, which `-Dhang-monitor=false` turns off in a debug
//! build. A build without it has no code of it and no bytes: `Watch` is
//! then an empty struct whose calls do nothing.
//!
//! The loop calls `busy` when it wakes and when it finishes a frame, and
//! `idle` before it waits. The task wakes four times in each limit, and
//! once the loop has been busy for longer than the limit since it last
//! called either, it logs a warning with how long, the zones the loop's
//! thread is inside, outermost first, and its last mark, such as
//! `frame > update > render > counter.Counter`. It reports each hang once.
//!
//! `zui.trace` calls `enter` and `leave` around each zone and `note` for
//! each mark. Its calls take no context, as Tracy's take none, so the zones
//! of each thread are in a stack of that thread's, and the task reads the
//! stack of the thread that last called `busy`. That stack is the only
//! state of zui's that no value owns, and only a build with the watch has
//! it.
//!
//! Modelled on src/backend/linux/portal/Desktop.zig: a task started with
//! `io.concurrent` and stopped with `cancel`, as std/Progress.zig runs its
//! updates, over state on the heap that the loop and the task share
//! through atomics.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const options = @import("debug_options");
const log = std.log.scoped(.hang);

/// Whether the build has the watch.
pub const is_compiled = options.hang_monitor orelse (builtin.mode == .debug);

/// How long the loop may stay busy before the watch reports it.
pub const default_limit: Io.Duration = .fromMilliseconds(1000);

/// The watch, or in a build without it a struct of no size whose calls do
/// nothing.
pub const Watch = if (is_compiled) Monitor else Off;

/// The zones a thread is inside, outermost first, and its last mark. The
/// names are those the code gives `zui.trace`, which live as long as the
/// program.
pub const Stages = struct {
    names: [capacity]std.atomic.Value([*:0]const u8) = @splat(.init("")),
    depth: std.atomic.Value(u32) = .init(0),
    last_mark: std.atomic.Value([*:0]const u8) = .init(""),

    /// The most zones it names. Deeper ones count.
    pub const capacity = 32;

    /// Writes the zones joined by " > ", and the last mark.
    pub fn format(stages: *const Stages, writer: *Io.Writer) Io.Writer.Error!void {
        const depth = stages.depth.load(.acquire);
        if (depth == 0) try writer.writeAll("no zone");
        for (0..@min(depth, capacity)) |i| {
            if (i != 0) try writer.writeAll(" > ");
            try writer.writeAll(std.mem.span(stages.names[i].load(.monotonic)));
        }
        if (depth > capacity) try writer.print(" and {d} more", .{depth - capacity});
        const mark = std.mem.span(stages.last_mark.load(.monotonic));
        if (mark.len != 0) try writer.print(", after the mark {s}", .{mark});
    }
};

threadlocal var thread_stages: Stages = .{};

/// Notes that the calling thread entered the zone `name`.
pub inline fn enter(name: [*:0]const u8) void {
    const depth = thread_stages.depth.load(.monotonic);
    if (depth < Stages.capacity) thread_stages.names[depth].store(name, .monotonic);
    thread_stages.depth.store(depth + 1, .release);
}

/// Notes that the calling thread left the zone it entered last.
pub inline fn leave() void {
    thread_stages.depth.store(thread_stages.depth.load(.monotonic) -| 1, .release);
}

/// Notes the calling thread's mark `name`.
pub inline fn note(name: [*:0]const u8) void {
    thread_stages.last_mark.store(name, .monotonic);
}

/// A task that watches a loop, and what the loop shares with it.
pub const Monitor = struct {
    shared: ?*Shared = null,

    pub const Options = struct {
        limit: Io.Duration = default_limit,
        /// Whether a report goes to the log as well as to `lastReport`.
        is_logged: bool = true,
    };

    const Shared = struct {
        gpa: Allocator,
        io: Io,
        limit: i64,
        is_logged: bool,
        /// When the loop last woke or finished a frame, in nanoseconds of
        /// the awake clock, or `waiting`.
        since: std.atomic.Value(i64) = .init(waiting),
        /// The zones of the loop's thread.
        stages: std.atomic.Value(*const Stages),
        /// How many hangs the task reported.
        reports: std.atomic.Value(u32) = .init(0),
        last: [400]u8 = undefined,
        last_len: std.atomic.Value(u32) = .init(0),
        task: ?Io.Future(Io.Cancelable!void) = null,
    };

    const waiting = std.math.minInt(i64);

    /// Starts the task. With no memory for it, or an io that runs nothing
    /// concurrently, the loop goes unwatched.
    pub fn start(gpa: Allocator, io: Io, watch_options: Options) Monitor {
        const shared = gpa.create(Shared) catch {
            log.info("the main loop goes unwatched: no memory for the watch", .{});
            return .{};
        };
        shared.* = .{
            .gpa = gpa,
            .io = io,
            .limit = @intCast(watch_options.limit.toNanoseconds()),
            .is_logged = watch_options.is_logged,
            .stages = .init(&thread_stages),
        };
        shared.task = io.concurrent(run, .{shared}) catch |err| switch (err) {
            error.ConcurrencyUnavailable => {
                log.info("the main loop goes unwatched: this io runs nothing concurrently", .{});
                gpa.destroy(shared);
                return .{};
            },
        };
        return .{ .shared = shared };
    }

    /// Stops the task.
    pub fn stop(monitor: *Monitor) void {
        const shared = monitor.shared orelse return;
        if (shared.task) |*task| task.cancel(shared.io) catch {};
        shared.gpa.destroy(shared);
        monitor.* = .{};
    }

    /// Call when the loop wakes and when it finishes a frame, on the loop's
    /// thread.
    pub fn busy(monitor: *const Monitor) void {
        const shared = monitor.shared orelse return;
        shared.stages.store(&thread_stages, .monotonic);
        shared.since.store(now(shared.io), .release);
    }

    /// Call before the loop waits.
    pub fn idle(monitor: *const Monitor) void {
        const shared = monitor.shared orelse return;
        shared.since.store(waiting, .release);
    }

    /// How many hangs the task reported.
    pub fn reports(monitor: *const Monitor) u32 {
        const shared = monitor.shared orelse return 0;
        return shared.reports.load(.acquire);
    }

    /// The last report, which the next one writes over.
    pub fn lastReport(monitor: *const Monitor) []const u8 {
        const shared = monitor.shared orelse return "";
        return shared.last[0..shared.last_len.load(.acquire)];
    }

    fn run(shared: *Shared) Io.Cancelable!void {
        var reported: i64 = waiting;
        const period: Io.Duration = .fromNanoseconds(@divTrunc(shared.limit, 4));
        while (true) {
            try shared.io.sleep(period, .awake);
            const since = shared.since.load(.acquire);
            if (since == waiting or since == reported) continue;
            const busy_for = now(shared.io) - since;
            if (busy_for < shared.limit) continue;
            reported = since;
            report(shared, busy_for);
        }
    }

    fn report(shared: *Shared, busy_for: i64) void {
        var writer: Io.Writer = .fixed(&shared.last);
        writer.print("the main loop has run for {d} ms without finishing a frame or going back to waiting, inside {f}", .{
            @divTrunc(busy_for, std.time.ns_per_ms),
            shared.stages.load(.monotonic),
        }) catch {};
        const text = writer.buffered();
        shared.last_len.store(@intCast(text.len), .release);
        _ = shared.reports.fetchAdd(1, .release);
        if (shared.is_logged) log.warn("{s}", .{text});
    }

    fn now(io: Io) i64 {
        return @intCast(Io.Clock.awake.now(io).toNanoseconds());
    }
};

/// The watch in a build without it.
const Off = struct {
    pub const Options = Monitor.Options;

    pub fn start(_: Allocator, _: Io, _: Options) Off {
        return .{};
    }

    pub inline fn stop(_: *Off) void {}

    pub inline fn busy(_: *const Off) void {}

    pub inline fn idle(_: *const Off) void {}
};

const testing = std.testing;

test "a loop that stays busy past the limit is reported once, inside the zones it is in" {
    var watch: Monitor = .start(testing.allocator, testing.io, .{ .limit = .fromMilliseconds(20), .is_logged = false });
    defer watch.stop();
    try testing.expect(watch.shared != null);
    const depth = thread_stages.depth.load(.monotonic);
    watch.busy();
    enter("frame");
    enter("update");
    enter("examples.Sleeper");
    note("frame-start");
    try testing.io.sleep(.fromMilliseconds(300), .awake);
    leave();
    leave();
    leave();
    watch.idle();
    try testing.expectEqual(depth, thread_stages.depth.load(.monotonic));
    try testing.expectEqual(1, watch.reports());
    try testing.expectStringStartsWith(watch.lastReport(), "the main loop has run for ");
    try testing.expectStringEndsWith(watch.lastReport(), "inside frame > update > examples.Sleeper, after the mark frame-start");

    // A loop that waits does not hang.
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    try testing.expectEqual(1, watch.reports());
}

test "a loop that finishes frames within the limit is not reported" {
    var watch: Monitor = .start(testing.allocator, testing.io, .{ .limit = .fromMilliseconds(500), .is_logged = false });
    defer watch.stop();
    for (0..6) |_| {
        watch.busy();
        try testing.io.sleep(.fromMilliseconds(10), .awake);
    }
    watch.idle();
    try testing.expectEqual(0, watch.reports());
}

test "a build without the watch has a watch of no size" {
    try testing.expectEqual(0, @sizeOf(Off));
    var off: Off = .start(testing.allocator, testing.io, .{});
    off.busy();
    off.idle();
    off.stop();
}
