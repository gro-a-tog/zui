//! A descriptor that any thread makes readable, to wake the thread that
//! polls it together with the display.
//!
//! The names follow `std.Io.Event`. The state lives in an eventfd and not in
//! a futex, because `poll` has to wait on it and on a socket at once.

const Wake = @This();

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

fd: posix.fd_t,

pub const InitError = error{
    ProcessFdQuotaExceeded,
    SystemFdQuotaExceeded,
    SystemResources,
} || posix.UnexpectedError;

pub fn init() InitError!Wake {
    const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    return switch (linux.errno(rc)) {
        .SUCCESS => .{ .fd = @intCast(rc) },
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .NODEV, .NOMEM => error.SystemResources,
        else => |err| posix.unexpectedErrno(err),
    };
}

pub fn deinit(wake: *Wake) void {
    _ = linux.close(wake.fd);
    wake.* = undefined;
}

/// Makes the descriptor readable until the next `reset`. Any thread may
/// call this, and it never blocks.
pub fn set(wake: *const Wake) void {
    const one: u64 = 1;
    // The write fails only when the counter is at its limit, and then the
    // descriptor is readable already.
    _ = linux.write(wake.fd, std.mem.asBytes(&one), @sizeOf(u64));
}

/// Makes the descriptor unreadable again.
pub fn reset(wake: *const Wake) void {
    var count: u64 = undefined;
    // The read fails only when nothing was set, which leaves nothing to do.
    _ = linux.read(wake.fd, std.mem.asBytes(&count), @sizeOf(u64));
}

/// Whether the descriptor is readable now.
pub fn isSet(wake: *const Wake) bool {
    var fds = [_]posix.pollfd{.{ .fd = wake.fd, .events = posix.POLL.IN, .revents = 0 }};
    const ready = posix.poll(&fds, 0) catch return false;
    return ready != 0;
}

test Wake {
    var wake: Wake = try .init();
    defer wake.deinit();
    try std.testing.expect(!wake.isSet());

    wake.set();
    wake.set();
    try std.testing.expect(wake.isSet());

    wake.reset();
    try std.testing.expect(!wake.isSet());
    wake.reset();
    try std.testing.expect(!wake.isSet());
}

test "a wake from another thread" {
    var wake: Wake = try .init();
    defer wake.deinit();

    const thread = try std.Thread.spawn(.{}, set, .{&wake});
    thread.join();
    try std.testing.expect(wake.isSet());
}
