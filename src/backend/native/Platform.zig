//! The Wayland platform as an app sees it, with one thing added: when the
//! compositor goes away, every open window is asked to close.
//!
//! A compositor that ends a session closes its socket and asks no window
//! for anything. The Wayland platform reports that as the error
//! `ConnectionLost`, which would end an app's run with a failure although
//! nothing failed. The windows are gone, so this says of each that it was
//! asked to close, and an app ends the way it does when the user closes its
//! last window.
//!
//! A wrapper that forwards to the value it holds and changes the outcome of
//! one call, as `std.testing.FailingAllocator` wraps its
//! `internal_allocator` (std/testing/FailingAllocator.zig).

const Platform = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const zui = @import("zui");
const input = zui.input;

// The annotation is for the linter, which cannot follow a named import from
// a module that is not a program's root and would take this for a value.
const Wayland: type = @import("wayland");

gpa: Allocator,
wayland: Wayland,
/// The windows that are open, which are the ones a lost connection closes.
open: std.ArrayList(input.WindowId) = .empty,

pub const Options = Wayland.Options;
pub const Window = Wayland.Window;
pub const Popup = Wayland.Popup;
pub const InitError = Wayland.InitError;
pub const WaitError = Wayland.WaitError;

/// Connects to the compositor.
pub fn init(gpa: Allocator, io: Io, options: Options) InitError!Platform {
    return .{ .gpa = gpa, .wayland = try .init(gpa, io, options) };
}

/// Closes the connection, and every window that is still open.
pub fn deinit(platform: *Platform) void {
    platform.open.deinit(platform.gpa);
    platform.wayland.deinit();
    platform.* = undefined;
}

/// Opens a window. Its first `resize` event says the size the compositor
/// gave it, and nothing may be drawn in it before that.
pub fn openWindow(platform: *Platform, options: zui.backend.WindowOptions) Allocator.Error!*Window {
    try platform.open.ensureUnusedCapacity(platform.gpa, 1);
    const window = try platform.wayland.openWindow(options);
    platform.open.appendAssumeCapacity(window.id());
    return window;
}

/// The displays the compositor offers.
pub fn displays(platform: *const Platform) zui.windowing.Displays {
    return platform.wayland.displays();
}

/// Opens a pop-up window of `parent`. The compositor's going away closes
/// it with its window.
pub fn openPopup(platform: *Platform, parent: *Window, placement: zui.backend.PopupPlacement) Allocator.Error!*Popup {
    return platform.wayland.openPopup(parent, placement);
}

pub fn closePopup(platform: *Platform, popup: *Popup) void {
    platform.wayland.closePopup(popup);
}

pub fn closeWindow(platform: *Platform, window: *Window) void {
    const index = std.mem.findScalar(input.WindowId, platform.open.items, window.id()).?;
    _ = platform.open.swapRemove(index);
    platform.wayland.closeWindow(window);
}

/// Makes `wait` return, with or without a window open. Any thread may
/// call this.
pub fn wake(platform: *Platform) void {
    platform.wayland.wake();
}

/// Blocks until an event arrives, a window is woken, or `timeout` passes.
/// Writes the events to `out`, oldest first, and returns how many.
///
/// Once the compositor is gone, every call reports `close_requested` for
/// the windows that are still open, as many as fit in `out`. With no window
/// open it returns `error.ConnectionLost`.
pub fn wait(platform: *Platform, timeout: Io.Timeout, out: []input.Envelope) WaitError!usize {
    return platform.wayland.wait(timeout, out) catch |err| switch (err) {
        error.ConnectionLost => {
            const count = @min(platform.open.items.len, out.len);
            if (count == 0) return err;
            for (out[0..count], platform.open.items[0..count]) |*envelope, id| {
                envelope.* = .{ .window = id, .event = .close_requested };
            }
            return count;
        },
        else => |e| return e,
    };
}
