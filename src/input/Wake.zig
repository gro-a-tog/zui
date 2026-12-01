//! A window's inbox for wakes from other threads.
//!
//! A worker holds an `Invalidator` and posts it when its work is done. The
//! post puts a token in the queue and wakes the window's platform loop, and
//! the window's thread drains the queue and runs what each token names. The
//! queue is bounded, so a post never allocates and never waits for room.
//! When it is full it forgets the tokens and remembers that everything must
//! wake.
//!
//! Modelled on `TypeErasedQueue` in std/Io.zig: a buffer and a length behind
//! an `Io.Mutex` that is locked without a cancelation point. That queue
//! blocks a producer when it is full, which a worker must never do to wake
//! a window, so this one overflows into a flag.

const std = @import("std");
const Io = std.Io;
const Wake = @This();

mutex: Io.Mutex,
tokens: [capacity]Token,
len: usize,
/// More distinct tokens were posted than the queue holds, so every token
/// counts as pending.
overflowed: bool,
/// Wakes the window's platform loop, from any thread. It runs on the posting
/// thread after the lock is released, so it may take as long as a system
/// call, and it recovers the window with `@fieldParentPtr`.
notifyFn: *const fn (wake: *Wake, io: Io) void,

/// The number of distinct tokens that can be pending at once.
pub const capacity = 256;

/// What a post names, which is the window's to choose. The queue only
/// compares tokens.
pub const Token = enum(u64) { _ };

pub fn init(notifyFn: *const fn (wake: *Wake, io: Io) void) Wake {
    return .{
        .mutex = .init,
        .tokens = undefined,
        .len = 0,
        .overflowed = false,
        .notifyFn = notifyFn,
    };
}

/// Makes `token` pending and wakes the window's platform loop.
///
/// A post of a token that is already pending does nothing, because the wake
/// it asks for is already on its way.
///
/// Threadsafe. It does not allocate, cannot fail, and is not a cancelation
/// point, so a worker may call it from a `defer`.
pub fn post(wake: *Wake, io: Io, token: Token) void {
    {
        wake.mutex.lockUncancelable(io);
        defer wake.mutex.unlock(io);
        if (wake.overflowed) return;
        if (std.mem.findScalar(Token, wake.tokens[0..wake.len], token) != null) return;
        if (wake.len == capacity) {
            wake.overflowed = true;
        } else {
            wake.tokens[wake.len] = token;
            wake.len += 1;
        }
    }
    wake.notifyFn(wake, io);
}

pub const Drained = union(enum) {
    /// The tokens posted since the last drain, each once, in the order they
    /// were first posted. The slice is of the caller's buffer.
    tokens: []const Token,
    /// More distinct tokens were posted than the queue holds, and which
    /// ones is lost. Wake everything a token could name.
    everything,
};

/// Takes what is pending and leaves the queue empty.
///
/// Threadsafe, though only the window's thread has a use for it.
pub fn drain(wake: *Wake, io: Io, buffer: *[capacity]Token) Drained {
    wake.mutex.lockUncancelable(io);
    defer wake.mutex.unlock(io);
    const len = wake.len;
    wake.len = 0;
    if (wake.overflowed) {
        wake.overflowed = false;
        return .everything;
    }
    @memcpy(buffer[0..len], wake.tokens[0..len]);
    return .{ .tokens = buffer[0..len] };
}

/// A copyable handle that posts one token to one queue.
///
/// The queue must outlive every call to `post`, so whoever owns the queue
/// awaits or cancels its workers before the queue goes away.
pub const Invalidator = struct {
    wake: *Wake,
    token: Token,

    /// Threadsafe. See `Wake.post`.
    pub fn post(invalidator: Invalidator, io: Io) void {
        invalidator.wake.post(io, invalidator.token);
    }
};

/// A stand-in for a window: it owns a queue, and its platform loop is an
/// event that a thread waits on.
const TestWindow = struct {
    wake: Wake = .init(notify),
    woken: Io.Event = .unset,
    notifications: std.atomic.Value(usize) = .init(0),

    fn notify(wake: *Wake, io: Io) void {
        const window: *TestWindow = @fieldParentPtr("wake", wake);
        _ = window.notifications.fetchAdd(1, .monotonic);
        window.woken.set(io);
    }

    fn expectDrained(window: *TestWindow, io: Io, expected: []const u64) !void {
        var buffer: [capacity]Token = undefined;
        switch (window.wake.drain(io, &buffer)) {
            .tokens => |tokens| {
                try std.testing.expectEqual(expected.len, tokens.len);
                for (expected, tokens) |want, token| try std.testing.expectEqual(want, @backingInt(token));
            },
            .everything => return error.TestUnexpectedResult,
        }
    }
};

fn tokenAt(n: u64) Token {
    return @fromBackingInt(n);
}

/// What a worker does: posts `count` tokens from `first` up, each through a
/// handle of its own.
fn postEach(io: Io, wake: *Wake, first: u64, count: u64) void {
    for (first..first + count) |n| {
        const invalidator: Invalidator = .{ .wake = wake, .token = tokenAt(n) };
        invalidator.post(io);
    }
}

test "a post is drained once, in order, and wakes the window" {
    const io = std.testing.io;
    var window: TestWindow = .{};

    try window.expectDrained(io, &.{});
    try std.testing.expect(!window.woken.isSet());

    window.wake.post(io, tokenAt(7));
    window.wake.post(io, tokenAt(3));
    try std.testing.expect(window.woken.isSet());
    try std.testing.expectEqual(2, window.notifications.load(.monotonic));

    try window.expectDrained(io, &.{ 7, 3 });
    try window.expectDrained(io, &.{});
}

test "a second post of a pending token adds nothing" {
    const io = std.testing.io;
    var window: TestWindow = .{};
    const first: Invalidator = .{ .wake = &window.wake, .token = tokenAt(1) };
    const copy = first;

    first.post(io);
    copy.post(io);
    window.wake.post(io, tokenAt(1));
    try std.testing.expectEqual(1, window.notifications.load(.monotonic));
    try window.expectDrained(io, &.{1});

    // Once drained, the token is no longer pending, and a post counts again.
    copy.post(io);
    try std.testing.expectEqual(2, window.notifications.load(.monotonic));
    try window.expectDrained(io, &.{1});
}

test "overflow sets the flag and loses no wake" {
    const io = std.testing.io;
    var window: TestWindow = .{};

    for (0..capacity) |n| window.wake.post(io, tokenAt(n));
    try std.testing.expectEqual(capacity, window.notifications.load(.monotonic));

    // The token that does not fit still wakes the window.
    window.woken.reset();
    window.wake.post(io, tokenAt(capacity));
    try std.testing.expect(window.woken.isSet());
    try std.testing.expectEqual(capacity + 1, window.notifications.load(.monotonic));

    // Everything is pending now, so further posts have nothing to add.
    window.wake.post(io, tokenAt(capacity + 1));
    window.wake.post(io, tokenAt(0));
    try std.testing.expectEqual(capacity + 1, window.notifications.load(.monotonic));

    var buffer: [capacity]Token = undefined;
    try std.testing.expectEqual(.everything, std.meta.activeTag(window.wake.drain(io, &buffer)));

    // The drain clears the flag, and the queue holds tokens again.
    try window.expectDrained(io, &.{});
    window.wake.post(io, tokenAt(capacity + 1));
    try window.expectDrained(io, &.{capacity + 1});
}

test "a full queue that does not overflow keeps every token" {
    const io = std.testing.io;
    var window: TestWindow = .{};

    for (0..capacity) |n| window.wake.post(io, tokenAt(n));
    window.wake.post(io, tokenAt(capacity - 1));

    var buffer: [capacity]Token = undefined;
    const tokens = window.wake.drain(io, &buffer).tokens;
    try std.testing.expectEqual(capacity, tokens.len);
    for (tokens, 0..) |drained, n| try std.testing.expectEqual(n, @backingInt(drained));
}

test "posts from several tasks are each drained once" {
    const io = std.testing.io;
    const tasks = 8;
    const posts_per_task = capacity / tasks;

    var window: TestWindow = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..tasks) |task| {
        group.concurrent(io, postEach, .{ io, &window.wake, task * posts_per_task, posts_per_task }) catch |err| switch (err) {
            error.ConcurrencyUnavailable => {
                try std.testing.expect(@import("builtin").single_threaded);
                return;
            },
        };
    }

    // The window's thread sleeps until a post wakes it, as a platform loop
    // does, and drains while the workers are still posting.
    var seen: [capacity]u8 = @splat(0);
    var total: usize = 0;
    var buffer: [capacity]Token = undefined;
    while (total < capacity) {
        try window.woken.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } });
        window.woken.reset();
        const tokens = window.wake.drain(io, &buffer).tokens;
        for (tokens) |drained| seen[@backingInt(drained)] += 1;
        total += tokens.len;
    }
    try group.await(io);

    const once: [capacity]u8 = @splat(1);
    try std.testing.expectEqualSlices(u8, &once, &seen);
    try window.expectDrained(io, &.{});
}
