//! A hardware counter of the instructions the calling thread retires in
//! user space. The benchmark reads it before and after each frame it times.
//!
//! A count of instructions moves by far less than a percent between runs,
//! however loaded the machine is, where the time of the same frame moves
//! by tens of percent. That makes it something a check can hold a change
//! to.
//!
//! The type owns the counter's file descriptor the way
//! `std/os/linux/IoUring.zig` owns its ring's: `init` opens it and returns
//! std's errors for the system call, which `std.posix.perf_event_open`
//! decodes, and `deinit` closes it.

const Counter = @This();

const std = @import("std");
const assert = std.debug.assert;
const linux = std.os.linux;
const posix = std.posix;

fd: linux.fd_t = -1,

pub const InitError = posix.PerfEventOpenError;

/// Opens a counter of this thread's user-space instructions, counting from
/// now. A `perf_event_paranoid` of 2, the kernel's default, allows a
/// process to count itself in user space, and nothing more.
pub fn init() InitError!Counter {
    var attr: linux.perf_event_attr = .{
        .type = .HARDWARE,
        .config = @backingInt(linux.PERF.COUNT.HW.INSTRUCTIONS),
        .flags = .{ .exclude_kernel = true, .exclude_hv = true },
    };
    const fd = try posix.perf_event_open(&attr, 0, -1, -1, linux.PERF.FLAG.FD_CLOEXEC);
    assert(fd >= 0);
    return .{ .fd = fd };
}

pub fn deinit(counter: *Counter) void {
    assert(counter.fd >= 0);
    _ = linux.close(counter.fd);
    counter.fd = -1;
}

pub const ReadError = posix.ReadError;

/// The instructions counted since `init`.
pub fn read(counter: Counter) ReadError!u64 {
    var count: u64 = undefined;
    const n = try posix.read(counter.fd, std.mem.asBytes(&count));
    assert(n == @sizeOf(u64));
    return count;
}

test "a counter counts more instructions for more work, and the same within two for the same work" {
    var counter = init() catch |err| switch (err) {
        // A paranoid level of 3, a virtual machine without a counter, or a
        // CPU without one.
        error.PermissionDenied, error.EventRequiresUnsupportedCpuFeature, error.EventNotSupported => return error.SkipZigTest,
        else => return err,
    };
    defer counter.deinit();

    var counts: [3]u64 = undefined;
    for (&counts, [_]usize{ 1000, 1000, 2000 }) |*count, work| {
        const before = try counter.read();
        var sum: usize = 0;
        for (0..work) |i| {
            sum +%= i;
            std.mem.doNotOptimizeAway(sum);
        }
        count.* = try counter.read() - before;
    }
    try std.testing.expect(counts[0] >= 1000);
    try std.testing.expect(counts[2] > counts[1]);
    // Debug code takes the same path through the same loop each time, and
    // the counter leaves out what the kernel does. On a loaded machine the
    // two counts were still one instruction apart in 2 of 33 runs, an
    // instruction counted on the far side of a context switch, so they may
    // differ by two. A change to the loop's own work moves them by hundreds.
    const apart = @max(counts[0], counts[1]) - @min(counts[0], counts[1]);
    try std.testing.expect(apart <= 2);
}
