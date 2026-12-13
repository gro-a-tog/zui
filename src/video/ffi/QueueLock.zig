//! The lock on a device's queues that a renderer and FFmpeg share, in the
//! shape FFmpeg's bindings take one: a pointer and two functions, which
//! FFmpeg calls around each submission, from the threads it decodes on.
//!
//! The renderer keeps an `Io.Mutex` for its queue. FFmpeg takes that mutex
//! for every queue of the device, the one that decodes included, so that
//! two players on one device do not submit to it at once either.
//!
//! It hands out its own pointer with its functions as
//! `FixedBufferAllocator.allocator` does (std/heap/FixedBufferAllocator.zig).

const std = @import("std");
const Io = std.Io;
const ffmpeg = @import("ffmpeg");
const QueueLock = @This();

/// The renderer's lock on its queue, which outlives this.
mutex: *Io.Mutex,
io: Io,
/// How often FFmpeg took the lock. Written while the lock is held.
taken: u64 = 0,

/// The lock as `ffmpeg.vulkan.Device.Options` takes it. `lock` outlives
/// the device, and does not move.
pub fn shared(lock: *QueueLock) ffmpeg.vulkan.Device.QueueLock {
    return .{ .context = lock, .lock = take, .unlock = give };
}

/// How often FFmpeg has taken the lock. Threadsafe.
pub fn count(lock: *QueueLock) u64 {
    lock.mutex.lockUncancelable(lock.io);
    defer lock.mutex.unlock(lock.io);
    return lock.taken;
}

fn take(context: ?*anyopaque, queue_family: u32, index: u32) void {
    _ = queue_family;
    _ = index;
    const lock: *QueueLock = @ptrCast(@alignCast(context.?));
    // FFmpeg's threads are not `std.Io`'s, and a lock without a
    // cancelation point asks nothing of the thread it is taken on.
    lock.mutex.lockUncancelable(lock.io);
    lock.taken += 1;
}

fn give(context: ?*anyopaque, queue_family: u32, index: u32) void {
    _ = queue_family;
    _ = index;
    const lock: *QueueLock = @ptrCast(@alignCast(context.?));
    lock.mutex.unlock(lock.io);
}
