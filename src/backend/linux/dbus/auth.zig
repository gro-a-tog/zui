//! The client's side of the authentication protocol, with the one mechanism
//! a Unix socket needs. The D-Bus Specification 0.43, "Authentication
//! Protocol": the client sends a NUL byte, then lines that end in `\r\n`.
//! With `EXTERNAL` it sends its user id as decimal digits in hex, the
//! server checks it against the credentials the kernel gives it for the
//! socket and answers `OK` with its GUID, and the client's `BEGIN` ends the
//! exchange. The message stream starts with the next byte. Between `OK` and
//! `BEGIN` a client that will pass file descriptors sends
//! `NEGOTIATE_UNIX_FD`, which the server answers with `AGREE_UNIX_FD` or an
//! `ERROR`.
//!
//! It reads and writes through `std.Io.Reader` and `std.Io.Writer`
//! (std/Io/Reader.zig, std/Io/Writer.zig), so a test can drive it with
//! fixed buffers and a connection with its socket.

const std = @import("std");
const Io = std.Io;

/// The server's UUID in hex, which its `OK` carries.
pub const Guid = [32]u8;

pub const Error = error{
    /// The server refused the user id, or `EXTERNAL` altogether.
    Rejected,
    /// The server answered with something the protocol does not allow
    /// here.
    ProtocolViolation,
} || Io.Reader.DelimiterError || Io.Writer.Error;

pub const Options = struct {
    /// Whether to ask the server to pass file descriptors.
    is_negotiating_fds: bool = false,
};

/// What the server said.
pub const Authenticated = struct {
    guid: Guid,
    /// Whether the server agreed to pass file descriptors, which only a
    /// client that asked hears.
    is_passing_fds: bool = false,
};

/// Authenticates as the user `uid` and returns the server's GUID, and
/// whether it passes file descriptors when `options` asks. Leaves `reader`
/// at the first byte of the message stream.
pub fn authenticate(reader: *Io.Reader, writer: *Io.Writer, uid: u32, options: Options) Error!Authenticated {
    // "Special credentials-passing nul byte".
    try writer.writeByte(0);
    var digits: [10]u8 = undefined;
    const decimal = std.mem.print(&digits, "{d}", .{uid}) catch unreachable;
    try writer.writeAll("AUTH EXTERNAL ");
    try writer.printHex(decimal, .lower);
    try writer.writeAll("\r\n");
    try writer.flush();

    const line = try readLine(reader);
    if (std.mem.startsWith(u8, line, "OK ")) {
        const guid = line["OK ".len..];
        if (guid.len != 32) return error.ProtocolViolation;
        for (guid) |byte| if (!std.ascii.isHex(byte)) return error.ProtocolViolation;
        var authenticated: Authenticated = .{ .guid = guid[0..32].* };
        if (options.is_negotiating_fds) {
            try writer.writeAll("NEGOTIATE_UNIX_FD\r\n");
            try writer.flush();
            const answer = try readLine(reader);
            if (std.mem.eql(u8, answer, "AGREE_UNIX_FD")) {
                authenticated.is_passing_fds = true;
            } else if (!std.mem.startsWith(u8, answer, "ERROR")) {
                return error.ProtocolViolation;
            }
        }
        try writer.writeAll("BEGIN\r\n");
        try writer.flush();
        return authenticated;
    }
    if (std.mem.startsWith(u8, line, "REJECTED")) return error.Rejected;
    // "ERROR" or "DATA" in answer to an initial response that EXTERNAL
    // needs no more than. Either way this client has nothing else to try,
    // and it ends the exchange the way the state diagram says.
    try writer.writeAll("CANCEL\r\n");
    try writer.flush();
    return error.ProtocolViolation;
}

/// Reads one line and returns it without its `\r\n`.
fn readLine(reader: *Io.Reader) Error![]const u8 {
    const line = try reader.takeDelimiterInclusive('\n');
    if (line.len < 2 or line[line.len - 2] != '\r') return error.ProtocolViolation;
    return line[0 .. line.len - 2];
}

const testing = std.testing;

test "the specification's successful EXTERNAL authentication as uid 1000" {
    var reader: Io.Reader = .fixed("OK 1234deadbeef1234deadbeef1234dead\r\n");
    var sent: [64]u8 = undefined;
    var writer: Io.Writer = .fixed(&sent);
    const authenticated = try authenticate(&reader, &writer, 1000, .{});
    try testing.expectEqualStrings("1234deadbeef1234deadbeef1234dead", &authenticated.guid);
    try testing.expect(!authenticated.is_passing_fds);
    try testing.expectEqualStrings("\x00AUTH EXTERNAL 31303030\r\nBEGIN\r\n", writer.buffered());
}

test "bytes after OK belong to the message stream" {
    var reader: Io.Reader = .fixed("OK 0123456789abcdef0123456789abcdef\r\nl\x02");
    var sent: [64]u8 = undefined;
    var writer: Io.Writer = .fixed(&sent);
    _ = try authenticate(&reader, &writer, 0, .{});
    try testing.expectEqualStrings("\x00AUTH EXTERNAL 30\r\nBEGIN\r\n", writer.buffered());
    try testing.expectEqualStrings("l\x02", reader.buffered());
}

test "a client that asks to pass file descriptors hears whether the server agrees, before BEGIN" {
    var sent: [96]u8 = undefined;

    var agreeing: Io.Reader = .fixed("OK 1234deadbeef1234deadbeef1234dead\r\nAGREE_UNIX_FD\r\n");
    var writer: Io.Writer = .fixed(&sent);
    const agreed = try authenticate(&agreeing, &writer, 1000, .{ .is_negotiating_fds = true });
    try testing.expect(agreed.is_passing_fds);
    try testing.expectEqualStrings("\x00AUTH EXTERNAL 31303030\r\nNEGOTIATE_UNIX_FD\r\nBEGIN\r\n", writer.buffered());

    var refusing: Io.Reader = .fixed("OK 1234deadbeef1234deadbeef1234dead\r\nERROR not on this transport\r\n");
    writer = .fixed(&sent);
    const refused = try authenticate(&refusing, &writer, 1000, .{ .is_negotiating_fds = true });
    try testing.expect(!refused.is_passing_fds);
    try testing.expectStringEndsWith(writer.buffered(), "BEGIN\r\n");

    var wrong: Io.Reader = .fixed("OK 1234deadbeef1234deadbeef1234dead\r\nOK again\r\n");
    writer = .fixed(&sent);
    try testing.expectError(error.ProtocolViolation, authenticate(&wrong, &writer, 1000, .{ .is_negotiating_fds = true }));
}

test "a rejection, and an answer the protocol does not allow" {
    var sent: [64]u8 = undefined;

    var rejected: Io.Reader = .fixed("REJECTED KERBEROS_V4 SKEY\r\n");
    var writer: Io.Writer = .fixed(&sent);
    try testing.expectError(error.Rejected, authenticate(&rejected, &writer, 1000, .{}));

    var data: Io.Reader = .fixed("DATA 8799cabb2ea93e\r\n");
    writer = .fixed(&sent);
    try testing.expectError(error.ProtocolViolation, authenticate(&data, &writer, 1000, .{}));
    try testing.expectStringEndsWith(writer.buffered(), "CANCEL\r\n");

    var bare_newline: Io.Reader = .fixed("OK 1234\n");
    writer = .fixed(&sent);
    try testing.expectError(error.ProtocolViolation, authenticate(&bare_newline, &writer, 1000, .{}));
}
