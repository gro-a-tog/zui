//! The AT-SPI2 screen reader provider, spoken over zui's own D-Bus client,
//! so that a screen reader such as Orca can read a zui window and press its
//! buttons. It is written in Zig to need no C library: AccessKit is built
//! from Rust and GDBus brings GLib.

const std = @import("std");

pub const Application = @import("Application.zig");
pub const constants = @import("constants.zig");
pub const Context = @import("Context.zig");
pub const events = @import("events.zig");
pub const Provider = @import("Provider.zig");
pub const testing = @import("testing.zig");

test {
    std.testing.refAllDecls(@This());
}
