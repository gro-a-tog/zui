//! The XDG desktop portal on the session bus, over zui's own D-Bus client:
//! the color scheme, accent color, contrast and reduced motion, file dialogs,
//! opening links, the program's name on the bus, notifications, and secrets in
//! the Secret Service. `Desktop` is what the native backend declares, and
//! `testing` serves a fake portal and secret service on a private bus.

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
