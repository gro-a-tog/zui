//! One context for every test of the renderer in a process. Each load of
//! NVIDIA's driver takes static TLS that glibc never gives back, and a
//! process runs out of it after 14 to 30 loads. So the tests make the context
//! once and leave it to the end of the process. A test that makes contexts of
//! its own asks for this one first, which keeps the driver loaded.

const std = @import("std");
const testing = std.testing;
const Context = @import("Context.zig");

var instance: ?Context = null;

/// The context, made by the first test that asks for it.
pub fn get() !*Context {
    if (instance == null) instance = try .init(testing.allocator, testing.io);
    return &instance.?;
}
