//! A D-Bus client written in Zig, with no C library under it: the type
//! system and its wire format, messages, the authentication, server
//! addresses, and a connection to a message bus over a Unix socket.
//!
//! It follows the D-Bus Specification 0.43, the version that dbus 1.16
//! installs as `dbus-specification.html`, and each file names the sections
//! it follows. It speaks what zui's screen reader provider needs: method
//! calls, replies, errors and signals, with no file descriptors passed.
//!
//! A namespace of its parts, as std/http.zig is of HTTP's.

const std = @import("std");

pub const Address = @import("Address.zig");
pub const auth = @import("auth.zig");
pub const Connection = @import("Connection.zig");
pub const Decoder = @import("Decoder.zig");
pub const Encoder = @import("Encoder.zig");
pub const Message = @import("Message.zig");
pub const names = @import("names.zig");
pub const signature = @import("signature.zig");
pub const testing = @import("testing.zig");

test {
    std.testing.refAllDecls(@This());
}
