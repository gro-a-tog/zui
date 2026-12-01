//! Opens one window that counts the primes under a bound on another thread
//! and shows how far the count has got. A click on "Count" starts the work
//! through `std.Io`, which runs it apart from the window's loop, and a click
//! on "Cancel" while it runs cancels it. With a number as its argument, as
//! in `example-worker 1000000`, it counts under that bound in place of
//! 10000000.
//!
//! The work posts the view's `Invalidator` each time the share it has done
//! moves by a whole percent, and once more with the result. It posts
//! nothing at the steps in between, which change nothing the window shows.
//! Each post wakes the loop, which runs the view's body in an event pass
//! where `Ui.wasWoken` is true, and the body takes the progress and draws
//! one frame. Between posts the loop sleeps.
//!
//! The view keeps its task as std/Progress.zig keeps its update worker: an
//! optional `Io.Future` that `Io.concurrent` fills, with
//! `error.ConcurrencyUnavailable` shown and not returned, and that `cancel`
//! empties when the view goes. The work checks for a cancel between steps
//! with `Io.checkCancel`, as std/Io.zig asks of a long task that does no
//! other I/O.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, how many times a view's body ran, how many steps the work took, how
//! many posts it made, and how many bodies those posts ran.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

/// The bound to count the primes under when the command line names none.
/// A debug build takes about five seconds for it on an idle machine.
const default_bound = 10_000_000;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const bound: u64 = if (args.len < 2) default_bound else std.fmt.parseInt(u64, args[1], 10) catch 0;
    if (args.len > 2 or bound < 2) std.process.fatal("usage: example-worker [bound], with a bound of 2 or more", .{});
    // The work counts here until the window's view has canceled it, so the
    // tally outlives the app.
    var tally: Tally = .{};
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.worker" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} steps, {d} posts, {d} bodies woken", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        tally.steps.load(.monotonic),
        tally.posts.load(.monotonic),
        tally.woken,
    });
    _ = try app.openWindow(Worker, .{ .io = init.io, .bound = bound, .tally = &tally }, .{ .title = "Worker" });
    try app.run();
}

/// What the close line counts beside the app's own stats.
const Tally = struct {
    /// The steps the work took, counted on its thread.
    steps: std.atomic.Value(u64) = .init(0),
    /// The posts of the view's `Invalidator`, counted on the work's thread.
    posts: std.atomic.Value(u64) = .init(0),
    /// The runs of the view's body that a post asked for, counted on the
    /// loop's thread.
    woken: u64 = 0,
};

/// How far the work has got, which the work writes and the view reads when
/// a post wakes it. The queue's lock orders each write before the read that
/// the post wakes, so the loads and stores need no order of their own, as
/// the counts of std/Progress.zig need none.
const Progress = struct {
    /// The numbers under this one have been tested.
    checked: std.atomic.Value(u64) = .init(0),
    /// How many of them are prime.
    found: std.atomic.Value(u64) = .init(0),
    /// The work has returned its result, or is about to.
    is_done: std.atomic.Value(bool) = .init(false),
};

/// How many numbers the work tests between two checks for a cancel. A step
/// takes a few milliseconds, which is as long as a cancel waits.
const step_len = 1 << 14;

/// Counts the primes under `bound` by trial division, a step at a time, and
/// returns how many there are. After each step it writes how far it got to
/// `progress` and posts `invalidator` when the whole percent it has done
/// moved. It returns `error.Canceled` from the first step after a cancel.
fn countPrimes(io: Io, bound: u64, progress: *Progress, invalidator: zui.input.Invalidator, tally: *Tally) Io.Cancelable!u64 {
    var found: u64 = 0;
    var posted: u64 = 0;
    var n: u64 = 0;
    while (n < bound) {
        try io.checkCancel();
        const end = @min(bound, n +| step_len);
        while (n < end) : (n += 1) {
            if (isPrime(n)) found += 1;
        }
        _ = tally.steps.fetchAdd(1, .monotonic);
        progress.checked.store(n, .monotonic);
        progress.found.store(found, .monotonic);
        const percent = percentOf(n, bound);
        // The post that follows the loop says that the work is done.
        if (percent != posted and n < bound) {
            posted = percent;
            post(io, invalidator, tally);
        }
    }
    progress.is_done.store(true, .monotonic);
    post(io, invalidator, tally);
    return found;
}

fn post(io: Io, invalidator: zui.input.Invalidator, tally: *Tally) void {
    _ = tally.posts.fetchAdd(1, .monotonic);
    invalidator.post(io);
}

fn isPrime(n: u64) bool {
    if (n < 4) return n >= 2;
    if (n % 2 == 0) return false;
    var divisor: u64 = 3;
    while (divisor <= n / divisor) : (divisor += 2) {
        if (n % divisor == 0) return false;
    }
    return true;
}

/// The whole percent that `part` is of `whole`, rounded down.
fn percentOf(part: u64, whole: u64) u64 {
    return @intCast(@as(u128, part) * 100 / whole);
}

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);
const muted: Color = .rgb(0x9ba1ab);

/// The colors of the bar: its track, and its fill while the work runs,
/// once it is done, and after a cancel.
const bar_look = struct {
    const track: Color = .rgb(0x2b2f36);
    const running: Color = .rgb(0x3e63dd);
    const done: Color = .rgb(0x30a46c);
    const canceled: Color = .rgb(0xf5a524);
};

/// The colors of a button: at rest, under the pointer, pressed, and the edge
/// it shows while it has the focus.
const button_look = struct {
    const fill: Color = .rgb(0x3e63dd);
    const hover: Color = .rgb(0x30a46c);
    const pressed: Color = .rgb(0xe5484d);
    const focus_edge: Color = .rgb(0xf5a524);
};

const bar_width = 480;

/// The window: what the work counts, a bar of how far it got, a line of
/// detail, and the button that starts and cancels it.
const Worker = struct {
    /// The work, from the click that starts it until the body takes its
    /// result or cancels it.
    task: ?Io.Future(Io.Cancelable!u64) = null,
    /// What the work writes as it goes. The view keeps one address, so the
    /// work may point at it until the view cancels it.
    progress: Progress = .{},
    shown: Shown = .ready,
    /// When the work started, on the window's clock.
    started: Io.Timestamp = .zero,

    pub const Props = struct {
        io: Io,
        bound: u64,
        tally: *Tally,
    };

    /// What the window shows.
    const Shown = union(enum) {
        /// Nothing has been counted.
        ready,
        /// The work runs, and had got this far at its last post.
        running: Count,
        /// The work returned.
        done: struct { found: u64, elapsed: Io.Duration },
        /// A click canceled the work when it had got this far.
        canceled: Count,
        /// The `Io` runs no task apart from the loop.
        unavailable,
    };

    const Count = struct { percent: u64, found: u64 };

    pub fn render(self: *Worker, ui: *zui.Ui, props: Props) !void {
        if (ui.wasWoken()) {
            props.tally.woken += 1;
            self.takeProgress(ui, props);
        }
        const root = ui.open(.{
            .width = .fill,
            .height = .fill,
            .align_main = .center,
            .align_cross = .center,
            .gap = 16,
            .background = page,
        });
        defer ui.close(root);
        const heading: zui.style.Text = .{ .size = 22, .color = ink };
        const detail: zui.style.Text = .{ .size = 16, .color = muted };
        switch (self.shown) {
            .ready => {
                ui.print("The primes under {d}", .{props.bound}, heading);
                bar(ui, 0, bar_look.running);
                ui.write("Count starts the work on another thread", detail);
            },
            .running => |count| {
                ui.print("Counting the primes under {d}", .{props.bound}, heading);
                bar(ui, count.percent, bar_look.running);
                ui.print("{d}% done, {d} primes so far", .{ count.percent, count.found }, detail);
            },
            .done => |done| {
                const ms: u64 = @intCast(done.elapsed.toMilliseconds());
                ui.print("{d} primes under {d}", .{ done.found, props.bound }, heading);
                bar(ui, 100, bar_look.done);
                ui.print("Counted in {d}.{d} s", .{ ms / 1000, (ms % 1000) / 100 }, detail);
            },
            .canceled => |count| {
                ui.print("Canceled the count of the primes under {d}", .{props.bound}, heading);
                bar(ui, count.percent, bar_look.canceled);
                ui.print("Stopped at {d}%, with {d} primes found", .{ count.percent, count.found }, detail);
            },
            .unavailable => {
                ui.print("The primes under {d}", .{props.bound}, heading);
                bar(ui, 0, bar_look.canceled);
                ui.write("This Io cannot run the work apart from the window", detail);
            },
        }
        const label = if (self.task == null) "Count" else "Cancel";
        if (button(ui, label, .{ .id = .named("count") })) {
            if (self.task) |*task| {
                // The cancel waits no longer than one step of the work.
                self.finish(ui, task.cancel(props.io), props.bound);
            } else {
                self.start(ui, props);
            }
        }
    }

    /// Cancels the work, which points at the view's progress and the
    /// window's queue, and waits for it to return.
    pub fn deinit(self: *Worker, io: Io) void {
        if (self.task) |*task| _ = task.cancel(io) catch 0;
    }

    /// Starts the work on the `Io`, apart from the loop.
    fn start(self: *Worker, ui: *zui.Ui, props: Props) void {
        self.progress = .{};
        self.started = ui.now();
        const args = .{ props.io, props.bound, &self.progress, ui.invalidator(), props.tally };
        self.task = props.io.concurrent(countPrimes, args) catch |err| switch (err) {
            error.ConcurrencyUnavailable => {
                self.shown = .unavailable;
                return;
            },
        };
        self.shown = .{ .running = .{ .percent = 0, .found = 0 } };
    }

    /// Takes what the work wrote since the last post, and its result once
    /// it is done.
    fn takeProgress(self: *Worker, ui: *zui.Ui, props: Props) void {
        const task = if (self.task) |*task| task else return;
        if (self.progress.is_done.load(.monotonic)) {
            self.finish(ui, task.await(props.io), props.bound);
        } else {
            self.shown = .{ .running = self.readCount(props.bound) };
        }
    }

    /// Shows what the work returned, from an await or a cancel. Work that
    /// returned before a cancel reached it shows its result.
    fn finish(self: *Worker, ui: *zui.Ui, result: Io.Cancelable!u64, bound: u64) void {
        self.task = null;
        self.shown = if (result) |found| .{ .done = .{
            .found = found,
            .elapsed = self.started.durationTo(ui.now()),
        } } else |err| switch (err) {
            error.Canceled => .{ .canceled = self.readCount(bound) },
        };
    }

    fn readCount(self: *const Worker, bound: u64) Count {
        return .{
            .percent = percentOf(self.progress.checked.load(.monotonic), bound),
            .found = self.progress.found.load(.monotonic),
        };
    }
};

/// Declares a bar `bar_width` wide whose first `percent` hundredths are
/// `fill`. A screen reader finds it as a progress bar.
fn bar(ui: *zui.Ui, percent: u64, fill: Color) void {
    const track = ui.open(.{
        .width = .{ .fixed = bar_width },
        .height = .{ .fixed = 12 },
        .radius = .all(6),
        .background = bar_look.track,
    });
    defer ui.close(track);
    ui.describe(track, .{ .role = .progress_bar, .name = "Progress" });
    const share: f32 = @floatFromInt(percent);
    ui.close(ui.open(.{
        .width = .{ .fixed = bar_width * share / 100 },
        .height = .{ .fixed = 12 },
        .radius = .all(6),
        .background = fill,
    }));
}

/// What a button takes beside its label.
const ButtonOptions = struct {
    /// Tells the button from its siblings across frames, which a button
    /// needs because it is clickable.
    id: zui.Tape.Id,
};

/// Declares a button that reads `label`, and returns whether this run of
/// the body is for a click on it, from the pointer, the keyboard or a
/// screen reader.
fn button(ui: *zui.Ui, label: []const u8, options: ButtonOptions) bool {
    const node = ui.open(.{
        .id = options.id,
        .padding = .symmetric(16, 8),
        .background = button_look.fill,
        .border = .{ .widths = .all(3), .color = button_look.fill },
        .radius = .all(6),
        .hover = .{ .background = button_look.hover, .border_color = button_look.hover },
        .active = .{ .background = button_look.pressed, .border_color = button_look.pressed },
        .focus = .{ .border_color = button_look.focus_edge },
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    ui.describe(node, .{ .role = .button });
    ui.write(label, .{ .size = 16, .color = ink });
    return ui.wasClicked(node);
}
