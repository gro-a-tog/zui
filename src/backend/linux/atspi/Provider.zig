//! What speaks for one zui window to the screen readers of a Linux desktop,
//! by the seam that `zui.backend.checkAccessibility` describes: AT-SPI2
//! over zui's own D-Bus client.
//!
//! The provider of each window is a handle on what its app's `Context`
//! keeps of the window, as a `std.Progress.Node` (std/Progress.zig) is a
//! handle on what the one progress task keeps of a node. The context's
//! task does every D-Bus call, so the window's own calls do none: they read
//! a flag, take the actions a tool asked for, and copy an update into a
//! list that keeps its capacity. All the windows of an app are frames of
//! one application, as a tool reads it.

const Provider = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const zui = @import("zui");
const accessibility = zui.accessibility;
const input = zui.input;

/// What the providers of one app share: the task and the application.
pub const Context = @import("Context.zig");

/// What the context keeps of this window, which stays where it is while
/// the window moves its provider.
window: *Context.Window,

/// Starts the provider of a window that opens, whose loop `wake` wakes.
/// The window joins the application as a frame once it hands over a tree.
pub fn init(gpa: Allocator, io: Io, context: *Context, wake: ?*input.Wake) Allocator.Error!Provider {
    // The context allocates with what it was made with, and waits with its
    // own io.
    _ = gpa;
    _ = io;
    return .{ .window = try context.open(wake) };
}

/// Leaves the application, which a tool that listens hears.
pub fn deinit(provider: *Provider) void {
    provider.window.close();
    provider.* = undefined;
}

/// Whether a tool listens: the app is registered on the accessibility bus
/// of a desktop that says a tool reads it.
pub fn isActive(provider: *const Provider) bool {
    return provider.window.isActive();
}

pub fn hasRequest(provider: *const Provider) bool {
    return provider.window.hasRequest();
}

/// The oldest action a tool asked of this window that the window has not
/// taken.
pub fn takeRequest(provider: *Provider) ?accessibility.Request {
    return provider.window.takeRequest();
}

/// Hands the task what changed after a frame, which costs no D-Bus work.
pub fn update(provider: *Provider, changes: *const accessibility.Update) Allocator.Error!void {
    return provider.window.update(changes);
}

const testing = std.testing;

test "a provider whose session bus does not answer stays inactive" {
    var context: Context = try .initWith(testing.allocator, testing.io, .{ .session_bus_address = "unix:abstract=zui-nobody-listens-here", .name = "test" });
    defer context.deinit();
    var provider: Provider = try .init(testing.allocator, testing.io, &context, null);
    defer provider.deinit();
    try testing.expect(!provider.isActive());
    try testing.expect(!provider.hasRequest());
    try testing.expectEqual(null, provider.takeRequest());
}
