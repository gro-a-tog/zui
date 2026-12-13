//! zui's desktop on Linux: the XDG desktop portal on the session bus,
//! spoken over zui's own D-Bus client. It tells a window the user's color
//! scheme, accent color, contrast and wish for less motion, shows a file
//! dialog, and opens a link. For the app itself it owns the program's name
//! on the bus, so that a later launch hands the first its links, shows
//! notifications, and keeps secrets in the Secret Service. `Desktop` is
//! what the native backend declares, `testing` serves a fake portal and a
//! fake secret service on a private bus, and `settings`, `requests`,
//! `application`, `notifications` and `secrets` read and write what each
//! interface carries.
//!
//! A namespace of its parts, as std/http.zig is of HTTP's.

const std = @import("std");

pub const application = @import("application.zig");
pub const Desktop = @import("Desktop.zig");
pub const notifications = @import("notifications.zig");
pub const requests = @import("requests.zig");
pub const secrets = @import("secrets.zig");
pub const settings = @import("settings.zig");
pub const testing = @import("testing.zig");

test {
    std.testing.refAllDecls(@This());
}
