//! What is left of raw C now that zig-wayland binds the protocols: the
//! functions of libwayland-client that it has no binding for, and the
//! untyped pointers that a renderer takes.
//!
//! The extern declaration keeps its C name and sits beside the function
//! that gives it a typed form, as a declaration of std/c.zig sits under
//! its wrapper in std/posix.zig.

const std = @import("std");

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const zui = @import("zui");

extern fn wl_display_get_protocol_error(display: *wl.Display, interface: *?*const wl.Interface, id: *u32) u32;

/// What the compositor objected to.
pub const ProtocolError = struct {
    /// The interface of the object the bad request was sent to, when
    /// libwayland knows it.
    interface: ?[:0]const u8,
    id: u32,
    /// The error's number in that interface's `error` enum.
    code: u32,
};

/// What the compositor objected to. Call it once the display has failed
/// with `EPROTO`.
pub fn protocolError(display: *wl.Display) ProtocolError {
    var interface: ?*const wl.Interface = null;
    var id: u32 = 0;
    const code = wl_display_get_protocol_error(display, &interface, &id);
    return .{
        .interface = if (interface) |known| std.mem.span(known.name) else null,
        .id = id,
        .code = code,
    };
}

/// The display and one of its surfaces, as a renderer takes them.
pub fn toBackend(display: *wl.Display, surface: *wl.Surface) zui.backend.Surface {
    return .{ .wayland = .{ .display = @ptrCast(display), .surface = @ptrCast(surface) } };
}

/// A display and one of its surfaces.
pub const DisplaySurface = struct { display: *wl.Display, surface: *wl.Surface };

/// The display and the surface that `toBackend` gave a renderer, or null
/// for a headless one.
pub fn fromBackend(surface: zui.backend.Surface) ?DisplaySurface {
    return switch (surface) {
        .headless => null,
        .wayland => |wayland| .{ .display = @ptrCast(wayland.display), .surface = @ptrCast(wayland.surface) },
    };
}

extern fn wl_proxy_create_wrapper(proxy: *wl.Display) ?*wl.Display;
extern fn wl_proxy_wrapper_destroy(wrapper: *wl.Display) void;

/// A stand-in for `display` whose requests make objects on `queue`, so
/// that their events go there from the first, as libwayland's own
/// `wl_display_roundtrip_queue` makes its callback. Only requests go
/// through it. `destroyWrapper` frees it.
pub fn wrapDisplay(display: *wl.Display, queue: *wl.EventQueue) error{OutOfMemory}!*wl.Display {
    const wrapper = wl_proxy_create_wrapper(display) orelse return error.OutOfMemory;
    wrapper.setQueue(queue);
    return wrapper;
}

pub fn destroyWrapper(wrapper: *wl.Display) void {
    wl_proxy_wrapper_destroy(wrapper);
}

const display_test = @import("../test.zig");
const linux = std.os.linux;

test protocolError {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "protocol error" });
    defer platform.closeWindow(window);
    const display = platform.connection.display;

    // The protocol forbids a scale of zero, and the compositor ends the
    // connection over it.
    window.wl_surface.setBufferScale(0);
    {
        // libwayland prints the error to stderr, and the build would show
        // that line of a passing test under "failed command".
        const stderr: Silenced = try .init();
        defer stderr.deinit();
        try std.testing.expect(display.roundtrip() != .SUCCESS);
    }
    try std.testing.expectEqual(@backingInt(linux.E.PROTO), display.getError());

    const protocol_error = protocolError(display);
    try std.testing.expectEqualStrings("wl_surface", protocol_error.interface.?);
    try std.testing.expectEqual(window.wl_surface.getId(), protocol_error.id);
    const code: wl.Surface.Error = @fromBackingInt(@intCast(protocol_error.code));
    try std.testing.expectEqual(.invalid_scale, code);
}

/// Standard error, which goes to /dev/null from `init` to `deinit`.
const Silenced = struct {
    saved: linux.fd_t,

    fn init() !Silenced {
        const saved = linux.dup(linux.STDERR_FILENO);
        try std.testing.expectEqual(.SUCCESS, linux.errno(saved));
        const sink = linux.open("/dev/null", .{ .ACCMODE = .WRONLY }, 0);
        try std.testing.expectEqual(.SUCCESS, linux.errno(sink));
        _ = linux.dup2(@intCast(sink), linux.STDERR_FILENO);
        _ = linux.close(@intCast(sink));
        return .{ .saved = @intCast(saved) };
    }

    fn deinit(silenced: Silenced) void {
        _ = linux.dup2(silenced.saved, linux.STDERR_FILENO);
        _ = linux.close(silenced.saved);
    }
};
