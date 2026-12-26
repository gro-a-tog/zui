//! The Wayland platform: windows, a surface for a renderer, frames, the
//! pointer and the keyboard, over zig-wayland's bindings and libxkbcommon.
//! A platform is a handle and may be moved: what the compositor's listeners
//! point at lives on the heap, in a `Connection` and in each `Window`.

const Platform = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const zui = @import("zui");
const input = zui.input;

const Connection = @import("Connection.zig");
pub const Popup = @import("Popup.zig");
pub const SharedImage = @import("SharedImage.zig");
pub const Window = @import("Window.zig");
/// The fake compositor and the waits for events, for the tests of a module
/// that shows something on a window.
pub const testing = if (builtin.is_test) @import("test.zig") else @compileError("not testing");

connection: *Connection,

pub const Options = Connection.Options;
pub const InitError = Connection.CreateError;
pub const WaitError = Connection.WaitError;

/// Connects to the compositor and binds what it offers.
pub fn init(gpa: Allocator, io: Io, options: Options) InitError!Platform {
    return .{ .connection = try .create(gpa, io, options) };
}

/// Closes the connection, and every window that is still open.
pub fn deinit(platform: *Platform) void {
    platform.connection.destroy();
    platform.* = undefined;
}

/// Opens a window. It appears on screen once it has something to show,
/// and its first `resize` event says the size the compositor gave it.
pub fn openWindow(platform: *Platform, options: zui.backend.WindowOptions) Allocator.Error!*Window {
    return .create(platform.connection, options);
}

pub fn closeWindow(platform: *Platform, window: *Window) void {
    std.safety.assert(window.connection == platform.connection);
    window.destroy();
}

/// Opens a pop-up window of `parent`, which the compositor places as
/// `placement` says. Its first `resize` event says it is placed, and
/// `position` then says where.
pub fn openPopup(platform: *Platform, parent: *Window, placement: zui.backend.PopupPlacement) Allocator.Error!*Popup {
    std.safety.assert(parent.connection == platform.connection);
    return .create(parent, placement);
}

pub fn closePopup(platform: *Platform, popup: *Popup) void {
    std.safety.assert(popup.connection == platform.connection);
    popup.destroy();
}

/// The displays the compositor offers. The list holds until a `wait`
/// changes its generation.
pub fn displays(platform: *const Platform) zui.windowing.Displays {
    return platform.connection.outputs.displays();
}

/// Blocks until an event arrives, a window is woken, or `timeout` passes.
/// Writes the events to `out`, oldest first, and returns how many. Events
/// that do not fit stay for the next call.
pub fn wait(platform: *Platform, timeout: Io.Timeout, out: []input.Envelope) WaitError!usize {
    return platform.connection.wait(timeout, out);
}

/// Makes `wait` return, with or without a window open. Any thread may
/// call this.
pub fn wake(platform: *Platform) void {
    platform.connection.wake.set();
}

comptime {
    zui.backend.checkPlatform(Platform);
}

test {
    _ = @import("Backdrop.zig");
    _ = @import("Connection.zig");
    _ = @import("Drags.zig");
    _ = @import("Icon.zig");
    _ = @import("InputMethod.zig");
    _ = @import("Outputs.zig");
    _ = @import("Popup.zig");
    _ = @import("Presentation.zig");
    _ = @import("Region.zig");
    _ = @import("Seat.zig");
    _ = @import("Selections.zig");
    _ = @import("SharedImage.zig");
    _ = @import("Transfers.zig");
    _ = @import("Wake.zig");
    _ = @import("Window.zig");
    _ = @import("ffi/libwayland.zig");
    _ = @import("test.zig");
}
