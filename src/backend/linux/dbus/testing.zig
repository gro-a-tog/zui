//! Runs the client against a `dbus-daemon` of the test's own, which offers no
//! service to start, so a test reaches no bus of the desktop it runs on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const linux = std.os.linux;

const Connection = @import("Connection.zig");

/// A message bus that `dbus-daemon` runs for one test.
pub const Bus = struct {
    child: std.process.Child,
    dir: std.testing.TmpDir,
    address_buffer: [256]u8,
    address_len: usize,

    /// Where the bus listens: on a path in a directory of the test's own,
    /// or on a name in Linux's abstract namespace.
    pub const Listen = enum { path, abstract };

    /// `dbus-daemon` 1.16.2 refuses a socket path of 100 bytes as too long,
    /// though `sockaddr_un` holds 108.
    const max_socket_path = 99;

    /// Starts a bus and waits until it prints its address. Skips the test on a
    /// machine without `dbus-daemon`, or where the socket's path would be too
    /// long.
    pub fn start(io: Io, listen: Listen) !Bus {
        var dir = std.testing.tmpDir(.{});
        errdefer dir.cleanup();
        var dir_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const dir_path = dir_buffer[0..try dir.dir.realPath(io, &dir_buffer)];
        if (listen == .path and dir_path.len + "/bus".len > max_socket_path) return error.SkipZigTest;

        var listen_buffer: [Io.Dir.max_path_bytes + 32]u8 = undefined;
        const listen_address = switch (listen) {
            .path => try std.mem.print(&listen_buffer, "unix:path={s}/bus", .{dir_path}),
            .abstract => try std.mem.print(&listen_buffer, "unix:abstract=zui-test-{s}", .{&dir.sub_path}),
        };
        var config_buffer: [1024 + Io.Dir.max_path_bytes]u8 = undefined;
        const config = try std.mem.print(&config_buffer,
            \\<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
            \\ "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
            \\<busconfig>
            \\  <type>session</type>
            \\  <listen>{s}</listen>
            \\  <auth>EXTERNAL</auth>
            \\  <policy context="default">
            \\    <allow send_destination="*" eavesdrop="true"/>
            \\    <allow eavesdrop="true"/>
            \\    <allow own="*"/>
            \\  </policy>
            \\</busconfig>
            \\
        , .{listen_address});
        try dir.dir.writeFile(io, .{ .sub_path = "bus.conf", .data = config });

        var config_path_buffer: [Io.Dir.max_path_bytes + 16]u8 = undefined;
        const config_path = try std.mem.print(&config_path_buffer, "{s}/bus.conf", .{dir_path});
        var child = std.process.spawn(io, .{
            .argv = &.{ "dbus-daemon", "--nofork", "--print-address", "--config-file", config_path },
            .stdin = .ignore,
            .stdout = .pipe,
        }) catch |err| switch (err) {
            error.FileNotFound => return error.SkipZigTest,
            else => |e| return e,
        };
        errdefer child.kill(io);

        var read_buffer: [256]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(io, &read_buffer);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        var bus: Bus = .{ .child = child, .dir = dir, .address_buffer = undefined, .address_len = line.len };
        @memcpy(bus.address_buffer[0..line.len], line);
        return bus;
    }

    /// Ends the bus and removes its directory.
    pub fn stop(bus: *Bus, io: Io) void {
        bus.child.kill(io);
        bus.dir.cleanup();
        bus.* = undefined;
    }

    /// The address the bus printed, with its GUID.
    pub fn address(bus: *const Bus) []const u8 {
        return bus.address_buffer[0..bus.address_len];
    }
};

/// Two connections joined by a socket pair, with no bus and no
/// authentication between them, which pass file descriptors.
pub const Pair = struct {
    connections: [2]Connection,

    pub fn init(gpa: Allocator, io: Io) !Pair {
        var fds: [2]linux.fd_t = undefined;
        switch (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds))) {
            .SUCCESS => {},
            else => |err| return std.posix.unexpectedErrno(err),
        }
        var pair: Pair = undefined;
        for (&pair.connections, fds) |*connection, fd| connection.* = .{
            .gpa = gpa,
            .io = io,
            .stream = .{ .socket = .{ .handle = fd, .address = .{ .ip4 = .loopback(0) } } },
            .guid = @splat('0'),
            .out = .init(gpa),
            .is_passing_fds = true,
        };
        return pair;
    }

    pub fn deinit(pair: *Pair) void {
        for (&pair.connections) |*connection| connection.deinit();
        pair.* = undefined;
    }
};
