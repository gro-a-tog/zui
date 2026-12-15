//! A window's icon, through `xdg_toplevel_icon_manager_v1` of the
//! xdg-toplevel-icon protocol: an `xdg_toplevel_icon_v1` with a name of the
//! desktop's icon theme, or with a square buffer of `wl_shm` memory for each
//! size the compositor asks for, which `set_icon` gives the window's
//! toplevel. A compositor without the global shows the icon of the
//! program's desktop file, and the window sends nothing.
//!
//! The manager says the sizes it wants in `icon_size` events that `done`
//! ends, once it is bound and again whenever they change. The connection
//! keeps the last list, and a window keeps a copy of its icon, so that a
//! picture goes again at the sizes of a new list, and at a new scale of the
//! window. With no size asked for, a picture goes at its own larger side,
//! `max_unasked` at most.
//!
//! A picture is fitted into each square with its sides in proportion and
//! centred, and each pixel of the square takes the average of the pixels of
//! the picture it covers, weighed by how much of each it covers, with the
//! colours multiplied by their alpha first, as Wayland's formats with alpha
//! take them. std has no scaler of pictures, and neither has zigimg, the
//! forge's codecs, so this one is zui's.
//!
//! `set_icon` is state of the surface, which its next commit applies: the
//! commit that asks for the first configure of a window that opens with an
//! icon, and the next frame's of a later one.
//!
//! A window's part with a copy of what it asked for and an `apply` that
//! sends it, as `Backdrop.zig` is, and a global bound with a listener on the
//! connection, as `Presentation.zig` binds `wp_presentation`. The copy is
//! an `std.ArrayList` of bytes, the allocator handed to each call that
//! needs one (std/array_list.zig).

const Icon = @This();

const std = @import("std");
const assert = std.lang.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;
const log = std.log.scoped(.wayland);

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const xdg = protocols.client.xdg;
const zui = @import("zui");
const windowing = zui.windowing;

const Connection = @import("Connection.zig");
const listen = @import("listen.zig").listen;

/// What the window asked for. A name keeps a zero byte after it, as the
/// protocol takes a string.
kind: Kind = .none,
width: u32 = 0,
height: u32 = 0,
bytes: std.ArrayList(u8) = .empty,
/// The scale the window's buffers were last sent at, or 0 before any were.
sent_scale: u31 = 0,

const Kind = enum { none, name, picture };

/// The edge of the square a picture goes at when the compositor asks for
/// no size.
pub const max_unasked = 256;

/// Binds the manager the registry offers, unless one is bound, and listens
/// for the sizes it asks for.
pub fn bind(connection: *Connection, name: u32, version: u32) Allocator.Error!void {
    if (connection.icon_manager != null) return;
    const manager = try connection.registry.bind(name, xdg.ToplevelIconManagerV1, version);
    listen(manager, connection, onManager);
    connection.icon_manager = manager;
}

/// The manager names a size in each `icon_size`, and `done` ends the list,
/// which then takes the place of the last one. A window whose picture went
/// at the sizes of the last list sends it again.
fn onManager(connection: *Connection, event: xdg.ToplevelIconManagerV1.Event) void {
    switch (event) {
        .icon_size => |asked| {
            const size = std.math.cast(u31, asked.size) orelse return;
            if (size == 0) return;
            connection.icon_sizes_next.append(connection.gpa, size) catch |err| connection.fail(err);
        },
        .done => {
            std.mem.swap(std.ArrayList(u31), &connection.icon_sizes, &connection.icon_sizes_next);
            connection.icon_sizes_next.clearRetainingCapacity();
            for (connection.windows.items) |window| {
                if (window.icon.kind != .picture) continue;
                window.icon.apply(connection, window.toplevel, window.icon.sent_scale) catch |err| connection.fail(err);
            }
        },
    }
}

/// Takes a copy of `icon`, or of no icon, and sends it for `toplevel`,
/// whose window shows at `scale`, a whole number.
pub fn set(icon: *Icon, connection: *Connection, toplevel: *xdg.Toplevel, given: ?windowing.Icon, scale: u31) Allocator.Error!void {
    try icon.copy(connection.gpa, given);
    try icon.apply(connection, toplevel, scale);
}

/// Takes a copy of `given`, or of no icon. A copy that fails holds none.
pub fn copy(icon: *Icon, gpa: Allocator, given: ?windowing.Icon) Allocator.Error!void {
    icon.bytes.clearRetainingCapacity();
    icon.kind = .none;
    const wanted = given orelse return;
    switch (wanted) {
        .name => |name| {
            try icon.bytes.ensureTotalCapacity(gpa, name.len + 1);
            icon.bytes.appendSliceAssumeCapacity(name);
            icon.bytes.appendAssumeCapacity(0);
            icon.width = 0;
            icon.height = 0;
            icon.kind = .name;
        },
        .picture => |picture| {
            assert(picture.pixels.len == @as(usize, picture.width) * picture.height * 4);
            try icon.bytes.appendSlice(gpa, picture.pixels);
            icon.width = picture.width;
            icon.height = picture.height;
            icon.kind = .picture;
        },
    }
}

/// Sends the icon again where the window's scale changed to `scale`, a
/// whole number, and it is a picture, whose buffers follow the scale.
pub fn rescale(icon: *Icon, connection: *Connection, toplevel: *xdg.Toplevel, scale: u31) Allocator.Error!void {
    if (icon.kind != .picture or scale == icon.sent_scale) return;
    try icon.apply(connection, toplevel, scale);
}

/// Sends what the copy holds for `toplevel`: no icon, which gives back the
/// desktop file's, a name, or a picture at each size the compositor asked
/// for, at scale 1 and at `scale` when that is more. A picture whose memory
/// cannot be shared goes as no icon, and the log says why.
pub fn apply(icon: *Icon, connection: *Connection, toplevel: *xdg.Toplevel, scale: u31) Allocator.Error!void {
    const manager = connection.icon_manager orelse return;
    icon.sent_scale = scale;
    if (icon.kind == .none) return manager.setIcon(toplevel, null);
    // The buffers live as long as the icon that holds them, as the
    // protocol asks, and the icon goes once `set_icon` has given the
    // toplevel what it holds.
    var buffers: Buffers = .{};
    defer buffers.deinit();
    if (icon.kind == .picture) {
        var sizes_buffer: [1]u31 = .{@intCast(@min(max_unasked, @max(icon.width, icon.height, 1)))};
        const sizes = if (connection.icon_sizes.items.len != 0) connection.icon_sizes.items else &sizes_buffer;
        buffers.make(connection, icon, sizes, scale) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => |e| {
                log.info("the window's icon cannot be shared with the compositor: {t}", .{e});
                return manager.setIcon(toplevel, null);
            },
        };
    }
    const object = try manager.createIcon();
    defer object.destroy();
    switch (icon.kind) {
        .none => unreachable,
        .name => object.setName(icon.bytes.items[0 .. icon.bytes.items.len - 1 :0]),
        .picture => for (buffers.slice()) |made| object.addBuffer(made.buffer, made.scale),
    }
    manager.setIcon(toplevel, object);
}

/// Frees the copy. The icon goes with the toplevel.
pub fn deinit(icon: *Icon, gpa: Allocator) void {
    icon.bytes.deinit(gpa);
    icon.* = undefined;
}

/// The buffers of one icon, in one pool of memory shared with the
/// compositor.
const Buffers = struct {
    made: [capacity]Made = undefined,
    len: usize = 0,

    /// A window sends at most this many buffers: two scales of each of
    /// the sizes it keeps, the rest of a longer list dropped.
    const capacity = 16;

    const Made = struct { buffer: *wl.Buffer, scale: u31 };

    const Error = Allocator.Error || posix.MemFdCreateError || Io.File.SetLengthError || posix.MMapError || error{
        /// The compositor has no `wl_shm`.
        ShmUnsupported,
        /// The buffers take more bytes than `wl_shm` counts.
        FileTooBig,
    };

    fn slice(buffers: *const Buffers) []const Made {
        return buffers.made[0..buffers.len];
    }

    /// A square of `edge` device pixels for each of `sizes` at scale 1, and
    /// at `scale` when that is more, each with the picture fitted in.
    fn make(buffers: *Buffers, connection: *const Connection, icon: *const Icon, sizes: []const u31, scale: u31) Error!void {
        const shm = connection.shm orelse return error.ShmUnsupported;
        var squares: [capacity]Square = undefined;
        var count: usize = 0;
        var len: u31 = 0;
        for (sizes) |size| {
            for ([2]u31{ 1, scale }, 0..) |each, i| {
                if (i == 1 and each <= 1) continue;
                if (count == capacity) break;
                const edge = std.math.mul(u31, size, each) catch return error.FileTooBig;
                const bytes = std.math.mul(u31, std.math.mul(u31, edge, edge) catch return error.FileTooBig, 4) catch return error.FileTooBig;
                squares[count] = .{ .edge = edge, .scale = each, .offset = len };
                len = std.math.add(u31, len, bytes) catch return error.FileTooBig;
                count += 1;
            }
        }

        const io = connection.io;
        const fd = try posix.memfd_create("zui-icon", std.os.linux.MFD.CLOEXEC);
        const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
        defer file.close(io);
        try file.setLength(io, len);
        {
            const bytes = try posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
            defer posix.munmap(bytes);
            for (squares[0..count]) |square| {
                const pixels = std.mem.bytesAsSlice([4]u8, bytes[square.offset..][0 .. @as(usize, square.edge) * square.edge * 4]);
                fit(icon.bytes.items, icon.width, icon.height, pixels, square.edge);
            }
        }
        const pool = try shm.createPool(fd, len);
        defer pool.destroy();
        for (squares[0..count]) |square| {
            const buffer = try pool.createBuffer(square.offset, square.edge, square.edge, square.edge * 4, .argb8888);
            buffers.made[buffers.len] = .{ .buffer = buffer, .scale = square.scale };
            buffers.len += 1;
        }
    }

    fn deinit(buffers: *Buffers) void {
        for (buffers.slice()) |made| made.buffer.destroy();
        buffers.* = undefined;
    }

    const Square = struct { edge: u31, scale: u31, offset: u31 };
};

/// Fills `square`, `edge` by `edge` pixels, with `rgba`, a picture of
/// `width` by `height` pixels whose alpha is straight, fitted in with its
/// sides in proportion and centred, and clear around it. Each pixel of the
/// square is blue, green, red and alpha, the colours multiplied by the
/// alpha, as `argb8888` lies in memory: the average of the picture's
/// pixels under it, each weighed by the part of it that the square's pixel
/// covers.
pub fn fit(rgba: []const u8, width: u32, height: u32, square: [][4]u8, edge: u31) void {
    assert(square.len == @as(usize, edge) * edge);
    @memset(square, .{ 0, 0, 0, 0 });
    if (width == 0 or height == 0) return;
    const longer: f32 = @floatFromInt(@max(width, height));
    const ratio = @as(f32, @floatFromInt(edge)) / longer;
    // The picture's size in the square, a pixel at least, and its corner.
    const inner_w: u31 = @intCast(std.math.clamp(@as(i64, @intFromFloat(@round(@as(f32, @floatFromInt(width)) * ratio))), 1, edge));
    const inner_h: u31 = @intCast(std.math.clamp(@as(i64, @intFromFloat(@round(@as(f32, @floatFromInt(height)) * ratio))), 1, edge));
    const left = (edge - inner_w) / 2;
    const top = (edge - inner_h) / 2;
    // How many of the picture's pixels one of the square's spans.
    const step_x = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(inner_w));
    const step_y = @as(f32, @floatFromInt(height)) / @as(f32, @floatFromInt(inner_h));
    const pixels = std.mem.bytesAsSlice([4]u8, rgba);
    for (0..inner_h) |y| {
        const y0 = @as(f32, @floatFromInt(y)) * step_y;
        const y1 = @min(@as(f32, @floatFromInt(height)), y0 + step_y);
        for (0..inner_w) |x| {
            const x0 = @as(f32, @floatFromInt(x)) * step_x;
            const x1 = @min(@as(f32, @floatFromInt(width)), x0 + step_x);
            var sum: [4]f32 = @splat(0);
            var row: usize = @intFromFloat(@floor(y0));
            while (@as(f32, @floatFromInt(row)) < y1) : (row += 1) {
                const top_edge = @max(y0, @as(f32, @floatFromInt(row)));
                const bottom_edge = @min(y1, @as(f32, @floatFromInt(row + 1)));
                const weight_y = bottom_edge - top_edge;
                var column: usize = @intFromFloat(@floor(x0));
                while (@as(f32, @floatFromInt(column)) < x1) : (column += 1) {
                    const left_edge = @max(x0, @as(f32, @floatFromInt(column)));
                    const right_edge = @min(x1, @as(f32, @floatFromInt(column + 1)));
                    const weight = weight_y * (right_edge - left_edge);
                    const source = pixels[row * width + column];
                    const alpha = @as(f32, @floatFromInt(source[3])) * weight;
                    sum[0] += @as(f32, @floatFromInt(source[2])) * alpha;
                    sum[1] += @as(f32, @floatFromInt(source[1])) * alpha;
                    sum[2] += @as(f32, @floatFromInt(source[0])) * alpha;
                    sum[3] += alpha;
                }
            }
            const area = (x1 - x0) * (y1 - y0);
            square[(top + y) * edge + left + x] = .{
                channel(sum[0] / (255 * area)),
                channel(sum[1] / (255 * area)),
                channel(sum[2] / (255 * area)),
                channel(sum[3] / area),
            };
        }
    }
}

/// `value`, out of 255, rounded and kept in a byte.
fn channel(value: f32) u8 {
    return @intFromFloat(std.math.clamp(@round(value), 0, 255));
}

test fit {
    // An opaque picture at its own size comes out as it went in, its
    // channels in the order `argb8888` lies in memory.
    const two = [_]u8{ 0x10, 0x20, 0x30, 0xff, 0xf0, 0xe0, 0xd0, 0xff, 0x01, 0x02, 0x03, 0xff, 0x40, 0x50, 0x60, 0xff };
    var square: [4][4]u8 = undefined;
    fit(&two, 2, 2, &square, 2);
    try std.testing.expectEqual([4]u8{ 0x30, 0x20, 0x10, 0xff }, square[0]);
    try std.testing.expectEqual([4]u8{ 0xd0, 0xe0, 0xf0, 0xff }, square[1]);

    // Halved, it is the average of the four.
    var one: [1][4]u8 = undefined;
    fit(&two, 2, 2, &one, 1);
    const blue = (0x30 + 0xd0 + 0x03 + 0x60 + 2) / 4;
    try std.testing.expectEqual(blue, one[0][0]);
    try std.testing.expectEqual(0xff, one[0][3]);

    // A clear pixel takes nothing of the colour of the one beside it, and
    // halves the alpha.
    const half = [_]u8{ 0xff, 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0x00 };
    fit(&half, 2, 1, &one, 1);
    try std.testing.expectEqual([4]u8{ 0, 0, 0x80, 0x80 }, one[0]);

    // A picture wider than high is centred in its square, with clear rows
    // above and below.
    const wide: [4 * 2 * 4]u8 = @splat(0xff);
    fit(&wide, 4, 2, &square, 2);
    try std.testing.expectEqual([4]u8{ 0xff, 0xff, 0xff, 0xff }, square[0]);
    try std.testing.expectEqual([4]u8{ 0xff, 0xff, 0xff, 0xff }, square[1]);
    var big: [16][4]u8 = undefined;
    fit(&wide, 4, 2, &big, 4);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, big[0]);
    try std.testing.expectEqual([4]u8{ 0xff, 0xff, 0xff, 0xff }, big[4]);
    try std.testing.expectEqual([4]u8{ 0xff, 0xff, 0xff, 0xff }, big[11]);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, big[12]);
}

const display_test = @import("test.zig");

test "a window's icon by name goes with the commit that opens the window, and none gives back the desktop file's" {
    var session: display_test.Session = undefined;
    try session.start(.{ .icon_sizes = &.{ 32, 64 } });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "named", .size = .{ .w = 320, .h = 200 }, .icon = .{ .name = "media-playback-start" } });
    defer session.platform.closeWindow(window);
    const sent = try session.logged();
    defer std.testing.allocator.free(sent);
    try display_test.expectInOrder(sent, &.{
        "wl_registry.bind xdg_toplevel_icon_manager_v1 1",
        "xdg_toplevel_icon_manager_v1.create_icon",
        "xdg_toplevel_icon_v1.set_name media-playback-start",
        "xdg_toplevel_icon_manager_v1.set_icon toplevel icon",
        "xdg_toplevel_icon_v1.destroy",
    });
    // The icon is set before the first commit, which applies it.
    try std.testing.expect(std.mem.indexOf(u8, sent, "xdg_toplevel_icon_manager_v1.set_icon").? < std.mem.indexOf(u8, sent, "wl_surface.commit").?);
    try display_test.expectNoLine(sent, "xdg_toplevel_icon_v1.add_buffer");

    try window.control(.{ .icon = null });
    const after = try session.logged();
    defer std.testing.allocator.free(after);
    try display_test.expectInOrder(after[sent.len..], &.{"xdg_toplevel_icon_manager_v1.set_icon toplevel null"});
    try display_test.expectNoLine(after[sent.len..], "xdg_toplevel_icon_manager_v1.create_icon");
}

test "a window's icon by picture goes in a buffer for each size the compositor asks for, at the window's scale too, and the buffers outlive the icon" {
    var session: display_test.Session = undefined;
    try session.start(.{ .icon_sizes = &.{ 16, 48 } });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    // A picture wider than high, which each square fits in.
    const pixels: [4 * 2 * 4]u8 = @splat(0xff);
    const window = try session.platform.openWindow(.{ .title = "pictured", .size = .{ .w = 320, .h = 200 }, .icon = .{ .picture = .{ .width = 4, .height = 2, .pixels = &pixels } } });
    defer session.platform.closeWindow(window);
    const sent = try session.logged();
    defer std.testing.allocator.free(sent);
    try display_test.expectInOrder(sent, &.{"wl_registry.bind wl_shm 1"});
    // The fake refuses a buffer destroyed while its icon lives, as a
    // compositor does.
    try display_test.expectInOrder(sent, &.{
        "xdg_toplevel_icon_manager_v1.create_icon",
        "xdg_toplevel_icon_v1.add_buffer 16x16 scale 1",
        "xdg_toplevel_icon_v1.add_buffer 48x48 scale 1",
        "xdg_toplevel_icon_manager_v1.set_icon toplevel icon",
        "xdg_toplevel_icon_v1.destroy",
        "wl_buffer.destroy",
        "wl_buffer.destroy",
    });
    try std.testing.expect(std.mem.indexOf(u8, sent, "xdg_toplevel_icon_manager_v1.set_icon").? < std.mem.indexOf(u8, sent, "wl_surface.commit").?);

    // At a scale of 2 it goes again, with a buffer of twice the pixels for
    // each size beside the one of scale 1; at the same scale, not at all.
    try window.icon.rescale(session.platform.connection, window.toplevel, 2);
    try window.icon.rescale(session.platform.connection, window.toplevel, 2);
    const scaled = try session.logged();
    defer std.testing.allocator.free(scaled);
    try display_test.expectInOrder(scaled[sent.len..], &.{
        "xdg_toplevel_icon_manager_v1.create_icon",
        "xdg_toplevel_icon_v1.add_buffer 16x16 scale 1",
        "xdg_toplevel_icon_v1.add_buffer 32x32 scale 2",
        "xdg_toplevel_icon_v1.add_buffer 48x48 scale 1",
        "xdg_toplevel_icon_v1.add_buffer 96x96 scale 2",
        "xdg_toplevel_icon_manager_v1.set_icon toplevel icon",
    });
    try std.testing.expectEqual(1, display_test.countLines(scaled[sent.len..], "xdg_toplevel_icon_manager_v1.create_icon"));
}

test "a picture goes at its own larger side when the compositor asks for no size" {
    var session: display_test.Session = undefined;
    try session.start(.{ .icon_sizes = &.{} });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "pictured", .size = .{ .w = 320, .h = 200 } });
    defer session.platform.closeWindow(window);
    const pixels: [3 * 5 * 4]u8 = @splat(0xff);
    try window.control(.{ .icon = .{ .picture = .{ .width = 3, .height = 5, .pixels = &pixels } } });
    const sent = try session.logged();
    defer std.testing.allocator.free(sent);
    try display_test.expectInOrder(sent, &.{ "xdg_toplevel_icon_v1.add_buffer 5x5 scale 1", "xdg_toplevel_icon_manager_v1.set_icon toplevel icon" });
}
