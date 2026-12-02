//! zui's desktop on Linux: the XDG desktop portal on the session bus,
//! spoken over zui's own D-Bus client. It tells a window the user's color
//! scheme, accent color, contrast and wish for less motion, shows a file
//! dialog, and opens a link. `Desktop` is what the native backend declares,
//! `testing` serves a fake portal on a private bus, and `settings` and
//! `requests` read and write what the portal's interfaces carry.
//!
//! A namespace of its parts, as std/http.zig is of HTTP's.

const std = @import("std");

pub const Desktop = @import("Desktop.zig");
pub const requests = @import("requests.zig");
pub const settings = @import("settings.zig");
pub const testing = @import("testing.zig");

test {
    std.testing.refAllDecls(@This());
}
