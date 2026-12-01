//! One context for every test of the renderer in a process, as
//! std/testing.zig keeps one `io_instance` for every test of a binary. A
//! process that makes a context for each test runs out of static TLS after
//! about 30, as `Context.zig` explains, so the tests make it once and leave
//! it to the end of the process.

const std = @import("std");
const testing = std.testing;
const Context = @import("Context.zig");

var instance: ?Context = null;

/// The context, made by the first test that asks for it.
pub fn get() !*Context {
    if (instance == null) instance = try .init(testing.allocator, testing.io);
    return &instance.?;
}
