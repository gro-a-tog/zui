//! A compositor that a test serves on a socket of its own: it offers
//! `wl_compositor`, `xdg_wm_base`, and whichever of
//! `ext_background_effect_manager_v1`, `org_kde_kwin_blur_manager`,
//! `zwp_idle_inhibit_manager_v1`, `xdg_system_bell_v1` and
//! `xdg_toplevel_icon_manager_v1` the test asks for, with `wl_shm` beside
//! the last, and writes a line for each request of a window's backdrop,
//! inhibitor, bell and icon that a client sends. A test of the platform
//! sees what it asks of a compositor that offers what no compositor on the
//! machine need offer, and no window reaches any screen.
//!
//! It speaks the protocol's wire format itself, as "Wire Format" in the
//! protocol's documentation gives it: each message a header of two words,
//! the object's id and then the message's size and opcode, and its
//! arguments in words in the host's byte order. It knows the requests a
//! window of the platform makes, answers `wl_display.sync`, configures
//! each toplevel once after its first commit, with no size and the states
//! of `Offers`, answers a request for a frame at the next commit when
//! `Offers.answers_frames` says so, and serves one client. A file that a
//! message carries, as `wl_shm.create_pool` does, goes with the socket's
//! ancillary data, which the fake does not read, so it sees the size of a
//! buffer and none of its pixels. It ends the connection, as a compositor
//! does with a protocol error, when the client destroys a buffer that an
//! icon still holds.
//!
//! A value that a test makes, serves from a task of its own with
//! `io.concurrent`, and reads the log of, as the fake portal of
//! `src/backend/linux/portal/testing.zig` is.

const FakeCompositor = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

gpa: Allocator,
io: Io,
server: Io.net.Server,
offers: Offers,
/// What each object the client made is, by its id.
objects: std.hash_map.Auto(u32, Kind) = .empty,
/// Each surface that has an `xdg_surface`, and its toplevel.
roles: std.ArrayList(Role) = .empty,
/// The size of each buffer, by its id.
buffers: std.hash_map.Auto(u32, [2]i32) = .empty,
/// Each buffer that an icon holds, as the icon and the buffer, which must
/// live while the icon does.
icon_buffers: std.ArrayList([2]u32) = .empty,
/// The requests for a frame that the next commit of their surface answers,
/// while `Offers.answers_frames` holds.
frames: std.ArrayList(Frame) = .empty,
serial: u32 = 0,
/// Guards `log`, which a test reads while `serve` writes it.
lock: Io.Mutex = .init,
/// A line for each request of a backdrop.
log: std.ArrayList(u8) = .empty,

/// What the compositor offers beyond a surface and a toplevel.
pub const Offers = struct {
    /// What `ext_background_effect_manager_v1.capabilities` says, or null
    /// for a compositor without the global.
    background_effect: ?Capability = null,
    /// Whether it offers `org_kde_kwin_blur_manager`.
    kde_blur: bool = false,
    /// Whether the configure of each toplevel maximizes it.
    is_maximized: bool = false,
    /// Whether it offers `zwp_idle_inhibit_manager_v1`.
    idle_inhibit: bool = false,
    /// Whether it offers `xdg_system_bell_v1`.
    system_bell: bool = false,
    /// The sizes `xdg_toplevel_icon_manager_v1` asks for, or null for a
    /// compositor without the global. With it, it offers `wl_shm`, which
    /// an icon's buffers need.
    icon_sizes: ?[]const i32 = null,
    /// Whether it answers each request for a frame at the next commit of
    /// its surface, as a compositor that shows the surface does.
    answers_frames: bool = false,

    pub const Capability = struct { blur: bool = false };
};

const Frame = struct { surface: u32, callback: u32 };

const Kind = enum {
    display,
    registry,
    callback,
    compositor,
    wm_base,
    surface,
    region,
    xdg_surface,
    toplevel,
    background_effect_manager,
    background_effect,
    blur_manager,
    blur,
    idle_inhibit_manager,
    idle_inhibitor,
    system_bell,
    icon_manager,
    icon,
    shm,
    shm_pool,
    buffer,
};

const Role = struct {
    surface: u32,
    xdg_surface: u32,
    toplevel: ?u32 = null,
    is_configured: bool = false,
};

/// The globals, by the name the registry gives each.
const globals = [_]struct { kind: Kind, interface: []const u8, version: u32 }{
    .{ .kind = .compositor, .interface = "wl_compositor", .version = 6 },
    .{ .kind = .wm_base, .interface = "xdg_wm_base", .version = 6 },
    .{ .kind = .background_effect_manager, .interface = "ext_background_effect_manager_v1", .version = 1 },
    .{ .kind = .blur_manager, .interface = "org_kde_kwin_blur_manager", .version = 1 },
    .{ .kind = .idle_inhibit_manager, .interface = "zwp_idle_inhibit_manager_v1", .version = 1 },
    .{ .kind = .system_bell, .interface = "xdg_system_bell_v1", .version = 1 },
    .{ .kind = .icon_manager, .interface = "xdg_toplevel_icon_manager_v1", .version = 1 },
    .{ .kind = .shm, .interface = "wl_shm", .version = 1 },
};

const endian = builtin.cpu.arch.endian();

pub const ListenError = Io.net.UnixAddress.InitError || Io.net.UnixAddress.ListenError;

/// Listens on a socket at the absolute path `path`, which a client of the
/// platform names as its display.
pub fn listen(gpa: Allocator, io: Io, path: []const u8, offers: Offers) ListenError!FakeCompositor {
    const address: Io.net.UnixAddress = try .init(path);
    return .{ .gpa = gpa, .io = io, .server = try address.listen(io, .{}), .offers = offers };
}

pub fn deinit(fake: *FakeCompositor) void {
    fake.server.deinit(fake.io);
    fake.objects.deinit(fake.gpa);
    fake.roles.deinit(fake.gpa);
    fake.buffers.deinit(fake.gpa);
    fake.icon_buffers.deinit(fake.gpa);
    fake.frames.deinit(fake.gpa);
    fake.log.deinit(fake.gpa);
    fake.* = undefined;
}

pub const ServeError = Allocator.Error || Io.net.Server.AcceptError || Io.Reader.Error || Io.Writer.Error || error{
    /// The client sent a message that the fake cannot read.
    BadMessage,
    /// The client broke a rule of a protocol, which a compositor answers
    /// with a protocol error that ends the connection. The log names it.
    ProtocolError,
};

/// Takes one client and answers it until it disconnects.
pub fn serve(fake: *FakeCompositor) ServeError!void {
    const io = fake.io;
    const stream = try fake.server.accept(io);
    defer stream.close(io);
    var in_buffer: [4096]u8 = undefined;
    var out_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &in_buffer);
    var writer = stream.writer(io, &out_buffer);
    try fake.objects.put(fake.gpa, 1, .display);
    while (true) {
        const header = reader.interface.takeArray(8) catch |err| switch (err) {
            error.EndOfStream => return,
            error.ReadFailed => return error.ReadFailed,
        };
        const id = std.mem.readInt(u32, header[0..4], endian);
        const word = std.mem.readInt(u32, header[4..8], endian);
        const size = word >> 16;
        if (size < 8) return error.BadMessage;
        const body = try reader.interface.take(size - 8);
        try fake.answer(&writer.interface, id, @truncate(word), .{ .bytes = body });
        try writer.interface.flush();
    }
}

/// A copy of what it logged so far, which `gpa` allocated.
pub fn logged(fake: *FakeCompositor, gpa: Allocator) Allocator.Error![]u8 {
    fake.lock.lockUncancelable(fake.io);
    defer fake.lock.unlock(fake.io);
    return gpa.dupe(u8, fake.log.items);
}

/// The arguments of one message, read in order.
const Args = struct {
    bytes: []const u8,

    fn uint(args: *Args) error{BadMessage}!u32 {
        if (args.bytes.len < 4) return error.BadMessage;
        defer args.bytes = args.bytes[4..];
        return std.mem.readInt(u32, args.bytes[0..4], endian);
    }

    fn int(args: *Args) error{BadMessage}!i32 {
        return @bitCast(try args.uint());
    }

    /// A string, without its terminating zero.
    fn string(args: *Args) error{BadMessage}![]const u8 {
        const len = try args.uint();
        const padded = std.mem.alignForward(usize, len, 4);
        if (len == 0 or args.bytes.len < padded) return error.BadMessage;
        defer args.bytes = args.bytes[padded..];
        return args.bytes[0 .. len - 1];
    }
};

fn answer(fake: *FakeCompositor, out: *Io.Writer, id: u32, opcode: u16, args_given: Args) ServeError!void {
    var args = args_given;
    const kind = fake.objects.get(id) orelse return error.BadMessage;
    switch (kind) {
        .display => switch (opcode) {
            // sync
            0 => {
                const callback = try args.uint();
                fake.serial += 1;
                try send(out, callback, 0, &.{fake.serial});
                try fake.deleteId(out, callback);
            },
            // get_registry
            1 => {
                const registry = try args.uint();
                try fake.objects.put(fake.gpa, registry, .registry);
                for (globals, 1..) |global, name| {
                    if (!fake.isOffered(global.kind)) continue;
                    try sendGlobal(out, registry, @intCast(name), global.interface, global.version);
                }
            },
            else => return error.BadMessage,
        },
        .registry => {
            const name = try args.uint();
            const interface = try args.string();
            const version = try args.uint();
            const new = try args.uint();
            if (name == 0 or name > globals.len) return error.BadMessage;
            const global = globals[name - 1];
            try fake.objects.put(fake.gpa, new, global.kind);
            try fake.print("wl_registry.bind {s} {d}", .{ interface, version });
            if (global.kind == .background_effect_manager) {
                const capability = fake.offers.background_effect orelse return error.BadMessage;
                try send(out, new, 0, &.{@intFromBool(capability.blur)});
            }
            if (global.kind == .icon_manager) {
                // icon_size for each size, then done.
                for (fake.offers.icon_sizes orelse return error.BadMessage) |size| try send(out, new, 0, &.{@bitCast(size)});
                try send(out, new, 1, &.{});
            }
        },
        .compositor => {
            const new = try args.uint();
            try fake.objects.put(fake.gpa, new, if (opcode == 0) .surface else .region);
            if (opcode == 1) try fake.print("wl_compositor.create_region", .{});
        },
        .region => switch (opcode) {
            0 => try fake.destroy(out, id, "wl_region.destroy"),
            1, 2 => {
                const x = try args.int();
                const y = try args.int();
                const w = try args.int();
                const h = try args.int();
                try fake.print("wl_region.{s} {d} {d} {d} {d}", .{ if (opcode == 1) "add" else "subtract", x, y, w, h });
            },
            else => return error.BadMessage,
        },
        .surface => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            // frame, which the next commit answers when the test asks
            3 => {
                const callback = try args.uint();
                try fake.objects.put(fake.gpa, callback, .callback);
                if (fake.offers.answers_frames) try fake.frames.append(fake.gpa, .{ .surface = id, .callback = callback });
            },
            4 => try fake.print("wl_surface.set_opaque_region {s}", .{fake.objectName(try args.uint())}),
            6 => try fake.commit(out, id),
            else => {},
        },
        .wm_base => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            2 => {
                const new = try args.uint();
                try fake.objects.put(fake.gpa, new, .xdg_surface);
                try fake.roles.append(fake.gpa, .{ .surface = try args.uint(), .xdg_surface = new });
            },
            else => {},
        },
        .xdg_surface => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            1 => {
                const new = try args.uint();
                try fake.objects.put(fake.gpa, new, .toplevel);
                for (fake.roles.items) |*role| {
                    if (role.xdg_surface == id) role.toplevel = new;
                }
            },
            else => {},
        },
        .toplevel => if (opcode == 0) try fake.destroy(out, id, null),
        .background_effect_manager => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            1 => {
                try fake.objects.put(fake.gpa, try args.uint(), .background_effect);
                try fake.print("ext_background_effect_manager_v1.get_background_effect", .{});
            },
            else => return error.BadMessage,
        },
        .background_effect => switch (opcode) {
            0 => try fake.destroy(out, id, "ext_background_effect_surface_v1.destroy"),
            1 => try fake.print("ext_background_effect_surface_v1.set_blur_region {s}", .{fake.objectName(try args.uint())}),
            else => return error.BadMessage,
        },
        .blur_manager => switch (opcode) {
            0 => {
                try fake.objects.put(fake.gpa, try args.uint(), .blur);
                try fake.print("org_kde_kwin_blur_manager.create", .{});
            },
            1 => try fake.print("org_kde_kwin_blur_manager.unset", .{}),
            else => return error.BadMessage,
        },
        .blur => switch (opcode) {
            0 => try fake.print("org_kde_kwin_blur.commit", .{}),
            1 => try fake.print("org_kde_kwin_blur.set_region {s}", .{fake.objectName(try args.uint())}),
            2 => try fake.destroy(out, id, "org_kde_kwin_blur.release"),
            else => return error.BadMessage,
        },
        .idle_inhibit_manager => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            1 => {
                try fake.objects.put(fake.gpa, try args.uint(), .idle_inhibitor);
                try fake.print("zwp_idle_inhibit_manager_v1.create_inhibitor {s}", .{fake.objectName(try args.uint())});
            },
            else => return error.BadMessage,
        },
        .idle_inhibitor => switch (opcode) {
            0 => try fake.destroy(out, id, "zwp_idle_inhibitor_v1.destroy"),
            else => return error.BadMessage,
        },
        .system_bell => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            1 => try fake.print("xdg_system_bell_v1.ring {s}", .{fake.objectName(try args.uint())}),
            else => return error.BadMessage,
        },
        .icon_manager => switch (opcode) {
            0 => try fake.destroy(out, id, null),
            1 => {
                try fake.objects.put(fake.gpa, try args.uint(), .icon);
                try fake.print("xdg_toplevel_icon_manager_v1.create_icon", .{});
            },
            2 => {
                const toplevel = try args.uint();
                const icon = try args.uint();
                try fake.print("xdg_toplevel_icon_manager_v1.set_icon {s} {s}", .{ fake.objectName(toplevel), fake.objectName(icon) });
            },
            else => return error.BadMessage,
        },
        .icon => switch (opcode) {
            0 => {
                var i: usize = 0;
                while (i < fake.icon_buffers.items.len) {
                    if (fake.icon_buffers.items[i][0] == id) _ = fake.icon_buffers.swapRemove(i) else i += 1;
                }
                try fake.destroy(out, id, "xdg_toplevel_icon_v1.destroy");
            },
            1 => try fake.print("xdg_toplevel_icon_v1.set_name {s}", .{try args.string()}),
            2 => {
                const buffer = try args.uint();
                const scale = try args.int();
                const size = fake.buffers.get(buffer) orelse return error.BadMessage;
                try fake.icon_buffers.append(fake.gpa, .{ id, buffer });
                try fake.print("xdg_toplevel_icon_v1.add_buffer {d}x{d} scale {d}", .{ size[0], size[1], scale });
            },
            else => return error.BadMessage,
        },
        .shm => switch (opcode) {
            // create_pool, whose file went with the ancillary data
            0 => {
                try fake.objects.put(fake.gpa, try args.uint(), .shm_pool);
                _ = try args.int();
            },
            else => {},
        },
        .shm_pool => switch (opcode) {
            0 => {
                const new = try args.uint();
                _ = try args.int();
                const width = try args.int();
                const height = try args.int();
                try fake.objects.put(fake.gpa, new, .buffer);
                try fake.buffers.put(fake.gpa, new, .{ width, height });
            },
            1 => try fake.destroy(out, id, null),
            else => {},
        },
        .buffer => if (opcode == 0) {
            for (fake.icon_buffers.items) |held| {
                if (held[1] != id) continue;
                try fake.print("protocol error xdg_toplevel_icon_v1.no_buffer", .{});
                return error.ProtocolError;
            }
            _ = fake.buffers.remove(id);
            try fake.destroy(out, id, "wl_buffer.destroy");
        },
        .callback => return error.BadMessage,
    }
}

fn isOffered(fake: *const FakeCompositor, kind: Kind) bool {
    return switch (kind) {
        .background_effect_manager => fake.offers.background_effect != null,
        .blur_manager => fake.offers.kde_blur,
        .idle_inhibit_manager => fake.offers.idle_inhibit,
        .system_bell => fake.offers.system_bell,
        .icon_manager, .shm => fake.offers.icon_sizes != null,
        else => true,
    };
}

/// What a log line calls the object `id` that a request names.
fn objectName(fake: *const FakeCompositor, id: u32) []const u8 {
    if (id == 0) return "null";
    return @tagName(fake.objects.get(id) orelse return "unknown");
}

/// Logs the commit of `surface`, and configures its toplevel the first
/// time.
fn commit(fake: *FakeCompositor, out: *Io.Writer, surface: u32) ServeError!void {
    try fake.print("wl_surface.commit", .{});
    // wl_callback.done for each frame the surface asked for, which ends the
    // callback.
    var i: usize = 0;
    while (i < fake.frames.items.len) {
        const frame = fake.frames.items[i];
        if (frame.surface != surface) {
            i += 1;
            continue;
        }
        _ = fake.frames.swapRemove(i);
        fake.serial += 1;
        try send(out, frame.callback, 0, &.{fake.serial});
        _ = fake.objects.remove(frame.callback);
        try fake.deleteId(out, frame.callback);
    }
    for (fake.roles.items) |*role| {
        if (role.surface != surface or role.is_configured) continue;
        const toplevel = role.toplevel orelse continue;
        role.is_configured = true;
        // xdg_toplevel.configure: no size, which leaves it to the window,
        // and the states, 1 for maximized.
        const states: []const u32 = if (fake.offers.is_maximized) &.{ 0, 0, 4, 1 } else &.{ 0, 0, 0 };
        try send(out, toplevel, 0, states);
        fake.serial += 1;
        try send(out, role.xdg_surface, 0, &.{fake.serial});
    }
}

/// Forgets the object `id`, which a destructor named, logs `line` when
/// there is one, and tells the client the id is free.
fn destroy(fake: *FakeCompositor, out: *Io.Writer, id: u32, line: ?[]const u8) ServeError!void {
    _ = fake.objects.remove(id);
    if (line) |text| try fake.print("{s}", .{text});
    try fake.deleteId(out, id);
}

fn deleteId(fake: *FakeCompositor, out: *Io.Writer, id: u32) Io.Writer.Error!void {
    _ = fake;
    try send(out, 1, 1, &.{id});
}

fn print(fake: *FakeCompositor, comptime format: []const u8, args: anytype) Allocator.Error!void {
    fake.lock.lockUncancelable(fake.io);
    defer fake.lock.unlock(fake.io);
    try fake.log.print(fake.gpa, format ++ "\n", args);
}

/// Sends event `opcode` of object `id` with arguments that are words.
fn send(out: *Io.Writer, id: u32, opcode: u16, words: []const u32) Io.Writer.Error!void {
    try out.writeInt(u32, id, endian);
    try out.writeInt(u32, (@as(u32, @intCast(8 + 4 * words.len)) << 16) | opcode, endian);
    for (words) |each| try out.writeInt(u32, each, endian);
}

/// Sends `wl_registry.global` of `registry`.
fn sendGlobal(out: *Io.Writer, registry: u32, name: u32, interface: []const u8, version: u32) Io.Writer.Error!void {
    const padded = std.mem.alignForward(usize, interface.len + 1, 4);
    try out.writeInt(u32, registry, endian);
    try out.writeInt(u32, (@as(u32, @intCast(8 + 4 + 4 + padded + 4)) << 16) | 0, endian);
    try out.writeInt(u32, name, endian);
    try out.writeInt(u32, @intCast(interface.len + 1), endian);
    try out.writeAll(interface);
    try out.splatByteAll(0, padded - interface.len);
    try out.writeInt(u32, version, endian);
}
