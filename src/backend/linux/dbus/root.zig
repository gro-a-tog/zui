//! A D-Bus client with no C library under it: the type system and its wire
//! format, messages, authentication, server addresses, and a connection to a
//! bus over a Unix socket. It follows the D-Bus Specification 0.43 and
//! passes no file descriptors.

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
