//! zui's screen reader provider on Linux: AT-SPI2, spoken over zui's own
//! D-Bus client, so that a screen reader such as Orca can read a zui window
//! and press its buttons. `docs/research/accessibility.md` says what a
//! provider must answer and why the owner chose to write one in Zig.
//!
//! A namespace of its parts, as std/http.zig is of HTTP's.

const std = @import("std");

pub const accessibility = @import("stand_in.zig");
pub const Application = @import("Application.zig");
pub const constants = @import("constants.zig");
pub const events = @import("events.zig");
pub const Provider = @import("Provider.zig");

test {
    std.testing.refAllDecls(@This());
}
