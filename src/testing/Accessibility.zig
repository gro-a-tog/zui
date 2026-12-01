//! An accessibility provider that a test drives in place of a screen
//! reader: the test says when a tool starts or stops listening and which
//! actions it asks for, and the provider keeps the tree its window sent.
//! The harness's windows have one.
//!
//! It keeps the tree in an `accessibility.Tree`, which a provider of a real
//! platform keeps too, so a test reads what such a provider would answer.
//! It hears nothing on a thread of its own, so it never posts to the
//! window's wake queue. The actions wait in a fixed array, so that asking
//! for one never allocates, as input/Wake.zig keeps its tokens.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const accessibility = @import("../accessibility.zig");
const input = @import("../input.zig");
const Accessibility = @This();

gpa: Allocator,
/// The tree as the updates left it.
tree: accessibility.Tree = .empty,
/// Whether a tool listens, as the test last said.
is_listening: bool = false,
/// The actions asked for and not yet taken, oldest first. The first
/// `requests_len` hold.
requests: [capacity]accessibility.Request = undefined,
requests_len: usize = 0,
/// How many updates the window handed over.
updates: u32 = 0,
/// How many nodes those updates held, all together.
nodes: usize = 0,
/// How many of the next updates to refuse with `error.OutOfMemory`, as a
/// provider that runs out of memory does, for a test of what the window
/// does then.
refusals: u32 = 0,

/// How many actions can wait at once.
pub const capacity = 8;

pub fn init(gpa: Allocator, io: Io, wake: ?*input.Wake) Allocator.Error!Accessibility {
    _ = io;
    _ = wake;
    return .{ .gpa = gpa };
}

pub fn deinit(provider: *Accessibility) void {
    provider.tree.deinit(provider.gpa);
    provider.* = undefined;
}

pub fn isActive(provider: *const Accessibility) bool {
    return provider.is_listening;
}

pub fn hasRequest(provider: *const Accessibility) bool {
    return provider.requests_len != 0;
}

pub fn takeRequest(provider: *Accessibility) ?accessibility.Request {
    if (provider.requests_len == 0) return null;
    const first = provider.requests[0];
    provider.requests_len -= 1;
    @memmove(provider.requests[0..provider.requests_len], provider.requests[1..][0..provider.requests_len]);
    return first;
}

pub fn update(provider: *Accessibility, changes: *const accessibility.Update) Allocator.Error!void {
    if (provider.refusals != 0) {
        provider.refusals -= 1;
        // What `Tree.apply` leaves when it fails.
        provider.tree.clear();
        return error.OutOfMemory;
    }
    provider.updates += 1;
    provider.nodes += changes.nodes.len;
    try provider.tree.apply(provider.gpa, changes);
}

/// Says that a tool starts or stops listening. One that stops forgets the
/// tree, as a screen reader that quits does, and the actions it asked for.
pub fn listen(provider: *Accessibility, on: bool) void {
    provider.is_listening = on;
    if (on) return;
    provider.tree.clear();
    provider.requests_len = 0;
}

/// Asks the window for `request`, as a tool does. The window runs it in its
/// next frame.
pub fn ask(provider: *Accessibility, request: accessibility.Request) error{TooManyRequests}!void {
    if (provider.requests_len == capacity) return error.TooManyRequests;
    provider.requests[provider.requests_len] = request;
    provider.requests_len += 1;
}

test Accessibility {
    comptime @import("../backend.zig").checkAccessibility(Accessibility);
    var provider: Accessibility = try .init(std.testing.allocator, std.testing.io, null);
    defer provider.deinit();
    try std.testing.expect(!provider.isActive());
    provider.listen(true);
    try std.testing.expect(provider.isActive());

    const first: accessibility.Request = .{ .target = @fromBackingInt(7), .action = .click };
    const second: accessibility.Request = .{ .target = @fromBackingInt(9), .action = .focus };
    try provider.ask(first);
    try provider.ask(second);
    try std.testing.expect(provider.hasRequest());
    try std.testing.expectEqual(first, provider.takeRequest());
    try std.testing.expectEqual(second, provider.takeRequest());
    try std.testing.expectEqual(null, provider.takeRequest());
    for (0..capacity) |_| try provider.ask(first);
    try std.testing.expectError(error.TooManyRequests, provider.ask(first));

    try provider.update(&.{ .focus = null, .nodes = &.{.{ .id = accessibility.window_id, .role = .window, .origin = .{} }} });
    try std.testing.expectEqual(1, provider.tree.count());
    provider.listen(false);
    try std.testing.expectEqual(0, provider.tree.count());
    try std.testing.expect(!provider.hasRequest());
}
