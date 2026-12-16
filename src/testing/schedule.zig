//! Runs what reaches a window between its frames in an order that a seed
//! picks: the tasks of workers, the drains of the wakes they post, the
//! timers that come due, and the frames the platform takes.
//!
//! On a machine the threads and the clock choose that order. A worker may
//! post before a timer comes due or after it, posts drain in the order the
//! workers made them, and a frame may come between a post and its drain. A
//! test that runs them in one order meets one of those orders. `Schedule`
//! runs them in an order its seed picks, so a test that runs many seeds
//! meets the order a race needs, and a seed that failed runs the same order
//! again.
//!
//! A task stands for the work of a worker thread: a value whose method
//! `run` the schedule calls on the test's thread when the seed picks it,
//! and which posts what the worker would post. At each step the schedule
//! picks one of what can run, each as likely as another: a task that has
//! not run, a drain of the window's queue while a post waits in it, the
//! timers that come due first while that is before the end of the run, and
//! a frame while the window needs one. A drain hands the window its tokens
//! in an order the seed picks as well. Timers keep their order among
//! themselves, since one clock decides it.
//!
//! `checkSeeds` runs a test function under many seeds and prints the seed
//! and the steps of the first that fails, and the variable `ZUI_SEED` names
//! one seed for it to run alone.
//!
//! Modelled on std/priority_queue.zig for a type that a function of the
//! type it holds returns, and on `checkAllAllocationFailures` of
//! std/testing.zig for a check that runs a test function many times and
//! prints the run that failed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.lang.assert;
const Io = std.Io;
const input = @import("../input.zig");
const timer = @import("../timer.zig");

/// The variable of the environment that names the one seed `checkSeeds`
/// runs, in decimal or with a prefix such as `0x`.
pub const seed_variable = "ZUI_SEED";

/// The most steps one `run` takes. A window whose view asks for every frame,
/// or whose transition runs, needs frames that no run ends, since the
/// clock moves only with the timers.
pub const max_steps = 100_000;

/// The most steps a failure prints.
pub const max_printed = 200;

pub const Error = error{
    /// A run took `max_steps` steps and still had something to run.
    ScheduleLoop,
    /// `ZUI_SEED` names no number.
    InvalidSeed,
};

/// A step that a run took.
pub const Step = union(enum) {
    /// The task with this index, counted in the order `spawn` took them.
    task: u32,
    /// A drain of the window's queue, which handed it this many tokens, or
    /// null when the queue overflowed and woke every view.
    drain: ?u32,
    /// The timers due at this time on the window's clock.
    timers: Io.Timestamp,
    frame,

    pub fn format(step: Step, writer: *Io.Writer) Io.Writer.Error!void {
        switch (step) {
            .task => |index| try writer.print("task {d}", .{index}),
            .drain => |count| if (count) |n|
                try writer.print("drain of {d}", .{n})
            else
                try writer.writeAll("drain of everything"),
            .timers => |at| try writer.print("timers at {d} ms", .{at.toMilliseconds()}),
            .frame => try writer.writeAll("frame"),
        }
    }
};

/// A schedule whose tasks are values of `Task`, which has a method
/// `fn run(task: *Task, io: Io) void`.
pub fn Schedule(comptime Task: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        io: Io,
        seed: u64,
        prng: std.Random.DefaultPrng,
        /// The queue that the window under test takes as its `wake`
        /// option. The window points at it, so the schedule stays where it
        /// is once a window has it.
        queue: input.Wake = .init(notify),
        /// The tasks that have not run.
        tasks: std.ArrayList(Pending) = .empty,
        /// How many tasks `spawn` took, which numbers the next one.
        spawned: u32 = 0,
        /// Every step the runs took, oldest first.
        steps: std.ArrayList(Step) = .empty,

        const Pending = struct { index: u32, task: Task };

        pub fn init(gpa: Allocator, io: Io, seed: u64) Self {
            return .{ .gpa = gpa, .io = io, .seed = seed, .prng = .init(seed) };
        }

        pub fn deinit(schedule: *Self) void {
            schedule.tasks.deinit(schedule.gpa);
            schedule.steps.deinit(schedule.gpa);
            schedule.* = undefined;
        }

        /// Takes `task`, which runs at a step of the next `run`.
        pub fn spawn(schedule: *Self, task: Task) Allocator.Error!void {
            try schedule.tasks.append(schedule.gpa, .{ .index = schedule.spawned, .task = task });
            schedule.spawned += 1;
        }

        /// Runs a step at a time, in the order the seed picks, the tasks,
        /// the drains of the queue, the timers of `window` due by `until`
        /// on its clock and the frames it needs, until none is left. Then
        /// sets the window's clock to `until`. `window` is a window of
        /// `zui.testing` or of `zui.testing.Harness`.
        pub fn run(schedule: *Self, window: anytype, until: Io.Timestamp) !void {
            const random = schedule.prng.random();
            for (0..max_steps) |_| {
                const due = window.nextDeadline();
                const has_timers = if (due) |at| at.nanoseconds <= until.nanoseconds else false;
                const has_posts = schedule.hasPosts();
                const has_frame = window.needsFrame() or timer.hasFrame(&window.core);
                const tasks = schedule.tasks.items.len;
                const choices = tasks + @intFromBool(has_posts) + @intFromBool(has_timers) + @intFromBool(has_frame);
                if (choices == 0) return window.runTimers(until);
                var pick = random.uintLessThan(usize, choices);
                const step: Step = step: {
                    if (pick < tasks) {
                        var pending = schedule.tasks.swapRemove(pick);
                        pending.task.run(schedule.io);
                        break :step .{ .task = pending.index };
                    }
                    pick -= tasks;
                    if (has_posts) {
                        if (pick == 0) break :step try schedule.drain(window);
                        pick -= 1;
                    }
                    if (has_timers) {
                        if (pick == 0) {
                            try window.runTimers(due.?);
                            break :step .{ .timers = due.? };
                        }
                        pick -= 1;
                    }
                    assert(has_frame);
                    assert(pick == 0);
                    try window.runFrameTimers();
                    try window.frame();
                    break :step .frame;
                };
                try schedule.steps.append(schedule.gpa, step);
            }
            return error.ScheduleLoop;
        }

        /// Prints the steps of the runs, up to `max_printed` of them.
        pub fn format(schedule: *const Self, writer: *Io.Writer) Io.Writer.Error!void {
            const steps = schedule.steps.items;
            for (steps[0..@min(steps.len, max_printed)], 0..) |step, i| {
                if (i != 0) try writer.writeAll(", ");
                try writer.print("{f}", .{step});
            }
            if (steps.len > max_printed) try writer.print(", and {d} more", .{steps.len - max_printed});
        }

        fn hasPosts(schedule: *Self) bool {
            const queue = &schedule.queue;
            queue.mutex.lockUncancelable(schedule.io);
            defer queue.mutex.unlock(schedule.io);
            return queue.len != 0 or queue.overflowed;
        }

        /// Hands `window` what the queue holds, the tokens in an order the
        /// seed picks, since workers on other threads post in no order.
        fn drain(schedule: *Self, window: anytype) !Step {
            var buffer: [input.Wake.capacity]input.Wake.Token = undefined;
            switch (schedule.queue.drain(schedule.io, &buffer)) {
                .tokens => |tokens| {
                    assert(tokens.ptr == &buffer);
                    const order = buffer[0..tokens.len];
                    schedule.prng.random().shuffle(input.Wake.Token, order);
                    try window.wake(.{ .tokens = order });
                    return .{ .drain = @intCast(order.len) };
                },
                .everything => {
                    try window.wake(.everything);
                    return .{ .drain = null };
                },
            }
        }

        /// A post on the test's thread has no loop to wake: the schedule
        /// sees the post in the queue at its next step.
        fn notify(_: *input.Wake, _: Io) void {}
    };
}

/// The seed that `seed_variable` names in `environ`, or null when it names
/// none.
pub fn seedFrom(environ: std.process.Environ) Error!?u64 {
    const text = environ.getPosix(seed_variable) orelse return null;
    return std.fmt.parseUnsigned(u64, text, 0) catch error.InvalidSeed;
}

/// Runs `test_fn` once for each seed below `count`, or only for the seed
/// that `seed_variable` names in `environ`. `test_fn` takes a
/// `*Schedule(Task)` of that seed and then `extra_args`. It opens a window
/// whose `wake` option is the schedule's `queue`, spawns its tasks, runs
/// the schedule, checks what the window shows, and closes the window.
///
/// When a seed fails, prints the seed, how to run it alone, and the steps
/// its schedule took, and returns the error.
pub fn checkSeeds(
    comptime Task: type,
    gpa: Allocator,
    io: Io,
    environ: std.process.Environ,
    count: u64,
    comptime test_fn: anytype,
    extra_args: anytype,
) !void {
    const named = seedFrom(environ) catch |err| {
        std.testing.failPrint("\n{s} is {s}, which is no number\n", .{ seed_variable, environ.getPosix(seed_variable).? });
        return err;
    };
    const first: u64, const end: u64 = if (named) |seed| .{ seed, seed + 1 } else .{ 0, count };
    var seed = first;
    while (seed < end) : (seed += 1) {
        var schedule: Schedule(Task) = .init(gpa, io, seed);
        defer schedule.deinit();
        @call(.auto, test_fn, .{&schedule} ++ extra_args) catch |err| {
            std.testing.failPrint("\nthe schedule of seed {d} failed with {t}, which {s}={d} runs alone. Its steps:\n{f}\n", .{ seed, err, seed_variable, seed, &schedule });
            return err;
        };
    }
}

const testing = std.testing;
const Harness = @import("Harness.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const root_key = @import("../Window.zig").root_key;

/// How many results the workers have handed a view. A worker would count
/// under a lock and then post.
const Inbox = struct {
    arrived: u32 = 0,
};

/// The work of a worker: it hands the view one result and posts.
const Result = struct {
    inbox: *Inbox,
    invalidator: input.Invalidator,

    pub fn run(result: *Result, io: Io) void {
        result.inbox.arrived += 1;
        result.invalidator.post(io);
    }
};

/// A view that shows how many of the workers' results it took, and says
/// when its timeout came before any had arrived.
const Waiting = struct {
    taken: u32 = 0,
    has_timed_out: bool = false,
    is_late: bool = false,

    pub const Props = struct { inbox: *const Inbox, expected: u32 };

    const timeout: Tape.Id = .named("timeout");

    pub fn render(waiting: *Waiting, ui: *Ui, props: Props) !void {
        if (ui.isDue(timeout)) {
            waiting.has_timed_out = true;
            if (props.inbox.arrived == 0) waiting.is_late = true;
        }
        if (ui.wasWoken()) waiting.taken = props.inbox.arrived;
        if (!waiting.has_timed_out) ui.runAfter(timeout, .fromMilliseconds(100));
        const column = ui.open(.{});
        defer ui.close(column);
        ui.print("{d} of {d} results", .{ waiting.taken, props.expected }, .{});
        if (waiting.is_late) ui.write("late", .{});
    }
};

/// Opens a window of a `Waiting` view, spawns `workers` tasks that each
/// hand it a result, runs the schedule for a second, and expects the view
/// to show every result.
fn waitForWorkers(schedule: *Schedule(Result), workers: u32) !void {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var inbox: Inbox = .{};
    const driver = try harness.openWindow(Waiting, .{ .inbox = &inbox, .expected = workers }, .{ .wake = &schedule.queue });
    const invalidator: input.Invalidator = .{ .wake = &schedule.queue, .token = @fromBackingInt(@backingInt(root_key)) };
    for (0..workers) |_| try schedule.spawn(.{ .inbox = &inbox, .invalidator = invalidator });
    try schedule.run(&driver.window, Io.Timestamp.zero.addDuration(.fromSeconds(1)));
    var wanted: [32]u8 = undefined;
    try driver.expectText(try std.mem.print(&wanted, "{d} of {d} results", .{ workers, workers }));
}

test "a view takes every result of its workers, whether its timeout comes before them, among them or after" {
    try checkSeeds(Result, testing.allocator, testing.io, testing.environ, 500, waitForWorkers, .{99});
}

test "a seed runs the same steps each time, and other seeds run other steps" {
    var first: Schedule(Result) = .init(testing.allocator, testing.io, 7);
    defer first.deinit();
    try waitForWorkers(&first, 9);
    var again: Schedule(Result) = .init(testing.allocator, testing.io, 7);
    defer again.deinit();
    try waitForWorkers(&again, 9);
    try testing.expectEqualSlices(Step, first.steps.items, again.steps.items);

    var other: Schedule(Result) = .init(testing.allocator, testing.io, 8);
    defer other.deinit();
    try waitForWorkers(&other, 9);
    try testing.expect(!eqlSteps(first.steps.items, other.steps.items));
    // Every task ran once in each, and the timer once.
    for ([_]*const Schedule(Result){ &first, &other }) |schedule| {
        var tasks: u32 = 0;
        var timers: u32 = 0;
        for (schedule.steps.items) |step| switch (step) {
            .task => tasks += 1,
            .timers => timers += 1,
            .drain, .frame => {},
        };
        try testing.expectEqual(9, tasks);
        try testing.expectEqual(1, timers);
    }
}

fn eqlSteps(a: []const Step, b: []const Step) bool {
    if (a.len != b.len) return false;
    for (a, b) |one, two| {
        if (!std.meta.eql(one, two)) return false;
    }
    return true;
}

/// Two rows that log the order in which their wakes reached them.
const Pair = struct {
    pub const Props = struct { order: *std.ArrayList(u8) };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const column = ui.open(.{});
        defer ui.close(column);
        _ = ui.mount(Woken, .{ .name = 'a', .order = props.order }, .{ .id = .named("a") });
        _ = ui.mount(Woken, .{ .name = 'b', .order = props.order }, .{ .id = .named("b") });
    }
};

const Woken = struct {
    pub const Props = struct { name: u8, order: *std.ArrayList(u8) };

    pub fn render(_: *Woken, ui: *Ui, props: Props) !void {
        if (ui.wasWoken()) try props.order.append(testing.allocator, props.name);
        ui.close(ui.open(.{}));
    }
};

/// A worker that posts the invalidator it was given.
const Post = struct {
    invalidator: input.Invalidator,

    pub fn run(post: *Post, io: Io) void {
        post.invalidator.post(io);
    }
};

/// Posts a wake for each of the two rows of a `Pair` and returns the order
/// in which they ran.
fn wakeBoth(seed: u64) ![2]u8 {
    var schedule: Schedule(Post) = .init(testing.allocator, testing.io, seed);
    defer schedule.deinit();
    var order: std.ArrayList(u8) = .empty;
    defer order.deinit(testing.allocator);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pair, .{ .order = &order }, .{ .wake = &schedule.queue });
    const column = Tape.hashKey(root_key, .none, 0);
    for ([_]Tape.Id{ .named("a"), .named("b") }) |id| {
        const key = Tape.hashKey(column, id, 0);
        try schedule.spawn(.{ .invalidator = .{ .wake = &schedule.queue, .token = @fromBackingInt(@backingInt(key)) } });
    }
    try schedule.run(&driver.window, .zero);
    try testing.expectEqual(2, order.items.len);
    return order.items[0..2].*;
}

test "two wakes of one drain reach their views in an order the seed picks" {
    var seen: [2]bool = @splat(false);
    for (0..32) |seed| {
        const order = try wakeBoth(seed);
        seen[@intFromBool(order[0] == 'b')] = true;
        try testing.expectEqual(order, try wakeBoth(seed));
    }
    try testing.expectEqual([2]bool{ true, true }, seen);
}

test "a seed that names no number fails" {
    var block = [_:null]?[*:0]const u8{"ZUI_SEED=soon"};
    const environ: std.process.Environ = .{ .block = .{ .slice = &block } };
    try testing.expectError(error.InvalidSeed, seedFrom(environ));
    var named = [_:null]?[*:0]const u8{"ZUI_SEED=0x2a"};
    try testing.expectEqual(42, try seedFrom(.{ .block = .{ .slice = &named } }));
}
