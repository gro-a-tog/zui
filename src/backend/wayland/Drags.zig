//! Drag and drop through the seat's `wl_data_device`, beside the clipboard
//! that `Selections` keeps on the same device.
//!
//! A drag that comes over a window is the offer that `wl_data_device.enter`
//! names, with the kinds of data that `wl_data_offer.offer` announced
//! before. A window takes files from `text/uri-list`, and text from the
//! kinds the clipboard reads, and says which with `wl_data_offer.accept`
//! and, from version 3, with `set_actions` of copy alone, so that no drag
//! moves a file away from the program it came from. The drag's `enter` and
//! each `motion` reach the core as `drag_over` events, and `leave` as
//! `drag_leave`. On `drop` the window asks the offer for its data through
//! a pipe of `Transfers`, so that the loop never blocks on the other
//! client, and once the other client has written all of it hands the core
//! a `drop` event with the paths, then sends `wl_data_offer.finish`.
//!
//! A drag of the core's that leaves its window goes out with
//! `wl_data_device.start_drag`, from a `wl_data_source` that offers files
//! as `text/uri-list` and text as UTF-8, with the serial of the press that
//! started it, and writes its bytes into each pipe that `send` hands it.
//!
//! It lives in its `Selections`, at a fixed address, because the source's
//! listener points at it, and finds the clipboard's device and the
//! connection from there with `@fieldParentPtr`, as an implementation of
//! `std.Io.Writer` finds itself from its interface.

const Drags = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const log = std.log.scoped(.wayland);

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

const Connection = @import("Connection.zig");
const listen = @import("listen.zig").listen;
const Selections = @import("Selections.zig");
const Window = @import("Window.zig");

/// The drag over a window now, or the one that dropped there and waits for
/// its data.
incoming: ?Incoming = null,
/// The source of the drag this client runs, while it does.
source: ?*wl.DataSource = null,
/// What `source` hands out: a list of URIs, or text.
outgoing: std.ArrayList(u8) = .empty,
outgoing_offer: input.Event.Offer = .text,
/// Where the paths of a drop are put together.
paths: std.ArrayList(u8) = .empty,

pub const empty: Drags = .{};

/// The kind of data that holds files, as RFC 2483 names it.
pub const uri_list = "text/uri-list";

const Incoming = struct {
    offer: *Selections.ClipboardOffer,
    window: *Window,
    kind: input.Event.Offer,
    position: geometry.Point,
    /// Whether it dropped, and the window waits for its data.
    is_dropped: bool = false,
};

pub fn deinit(drags: *Drags, gpa: Allocator) void {
    drags.detach(gpa);
    drags.outgoing.deinit(gpa);
    drags.paths.deinit(gpa);
    drags.* = undefined;
}

/// Lets go of the drag over a window and of the one this client runs,
/// because the device is going away.
pub fn detach(drags: *Drags, gpa: Allocator) void {
    if (drags.incoming) |incoming| destroyOffer(gpa, incoming.offer);
    drags.incoming = null;
    if (drags.source) |source| source.destroy();
    drags.source = null;
}

/// Drops what the drags know about `window`, which is closing. A drop on
/// its way to it brings nothing.
pub fn forget(drags: *Drags, window: *const Window) void {
    const incoming = drags.incoming orelse return;
    if (incoming.window != window) return;
    destroyOffer(drags.connection().gpa, incoming.offer);
    drags.incoming = null;
}

/// `wl_data_device.enter`: a drag came over `surface` at `x`, `y` with
/// `offer`, which the drags own from now on. A drag of nothing a window
/// takes, or over no window of this client, is refused.
pub fn enter(drags: *Drags, serial: u32, surface: ?*wl.Surface, x: wl.Fixed, y: wl.Fixed, offer: ?*Selections.ClipboardOffer) void {
    const owner = drags.connection();
    // A compositor sends `leave` first, but a drop that waits for its data
    // keeps its offer until the data has come.
    if (drags.incoming) |incoming| {
        if (!incoming.is_dropped) destroyOffer(owner.gpa, incoming.offer);
        drags.incoming = null;
    }
    const taken = offer orelse return;
    const window = owner.windowOf(surface);
    const kind: ?input.Event.Offer = if (taken.has_files) .files else if (taken.mime != null) .text else null;
    if (window == null or kind == null) {
        taken.proxy.accept(serial, null);
        return destroyOffer(owner.gpa, taken);
    }
    taken.proxy.accept(serial, mimeOf(taken, kind.?));
    if (taken.proxy.getVersion() >= since_actions) taken.proxy.setActions(.{ .copy = true }, .{ .copy = true });
    drags.incoming = .{ .offer = taken, .window = window.?, .kind = kind.?, .position = .{ .x = pixels(x), .y = pixels(y) } };
    drags.report();
}

/// `wl_data_device.motion`: the drag moved to `x`, `y` on its window.
pub fn motion(drags: *Drags, x: wl.Fixed, y: wl.Fixed) void {
    const incoming = if (drags.incoming) |*incoming| incoming else return;
    if (incoming.is_dropped) return;
    incoming.position = .{ .x = pixels(x), .y = pixels(y) };
    drags.report();
}

/// `wl_data_device.leave`: the drag left its window, or ended elsewhere.
/// A drop that waits for its data stays.
pub fn leave(drags: *Drags) void {
    const incoming = drags.incoming orelse return;
    if (incoming.is_dropped) return;
    const owner = drags.connection();
    owner.push(incoming.window, .drag_leave);
    destroyOffer(owner.gpa, incoming.offer);
    drags.incoming = null;
}

/// `wl_data_device.drop`: the drag ended over its window. Asks the offer
/// for its data through a pipe, whose end `arrive` hears.
pub fn drop(drags: *Drags) void {
    const incoming = if (drags.incoming) |*incoming| incoming else return;
    if (incoming.is_dropped) return;
    const owner = drags.connection();
    const write_end = owner.transfers.receive(incoming.window.id(), .drop) catch |err| {
        log.warn("no pipe for a drop ({t}), so it brings nothing", .{err});
        owner.push(incoming.window, .drag_leave);
        destroyOffer(owner.gpa, incoming.offer);
        drags.incoming = null;
        return;
    };
    // libwayland sends a duplicate of the descriptor, so this end closes at
    // once and the other client's close ends the pipe.
    incoming.offer.proxy.receive(mimeOf(incoming.offer, incoming.kind), write_end.handle);
    write_end.close(owner.io);
    incoming.is_dropped = true;
}

/// The data of the drop came, or null when its pipe failed: hands the
/// core the drop, tells the other client that the drop is done, and lets
/// the offer go.
pub fn arrive(drags: *Drags, data: ?[]const u8) void {
    const incoming = drags.incoming orelse return;
    if (!incoming.is_dropped) return;
    drags.incoming = null;
    const owner = drags.connection();
    defer destroyOffer(owner.gpa, incoming.offer);
    // `finish` is an error once the drop has no action, which a compositor
    // gives a drop that it runs at all.
    defer if (incoming.offer.proxy.getVersion() >= since_actions and incoming.offer.action.copy) incoming.offer.proxy.finish();
    const bytes = data orelse return owner.push(incoming.window, .drag_leave);
    const event: input.Event = .{ .drop = .{ .position = incoming.position, .offer = incoming.kind, .bytes = "" } };
    switch (incoming.kind) {
        .text => owner.pushRepaired(incoming.window.id(), event, bytes),
        .files => {
            drags.paths.clearRetainingCapacity();
            const count = appendPaths(&drags.paths, owner.gpa, bytes) catch |err| return owner.fail(err);
            if (count == 0) return owner.push(incoming.window, .drag_leave);
            owner.pushText(incoming.window.id(), event, drags.paths.items);
        },
    }
}

/// Starts a drag of `bytes`, files or text as `offer` says, from `window`,
/// which the press with `serial` started and still holds. The compositor
/// then takes the pointer from the window, and the drag goes where the
/// user takes it. Nothing happens where the compositor has no data device.
pub fn start(drags: *Drags, window: *Window, offer: input.Event.Offer, bytes: []const u8, serial: u32) Allocator.Error!void {
    const clipboard = &drags.selections().clipboard;
    const manager = clipboard.manager orelse return;
    const device = clipboard.device orelse return;
    const gpa = drags.connection().gpa;
    drags.outgoing.clearRetainingCapacity();
    switch (offer) {
        .files => try appendUriList(&drags.outgoing, gpa, .{ .bytes = bytes }),
        .text => try drags.outgoing.appendSlice(gpa, bytes),
    }
    const source = try manager.createDataSource();
    switch (offer) {
        .files => source.offer(uri_list),
        .text => for (std.enums.values(Selections.Mime)) |mime| source.offer(mime.name()),
    }
    if (source.getVersion() >= since_actions) source.setActions(.{ .copy = true });
    listen(source, drags, onSource);
    if (drags.source) |old| old.destroy();
    drags.source = source;
    drags.outgoing_offer = offer;
    device.startDrag(source, window.wl_surface, null, serial);
}

fn onSource(drags: *Drags, event: wl.DataSource.Event) void {
    const owner = drags.connection();
    switch (event) {
        .send => |send| {
            const file: Io.File = .{ .handle = send.fd, .flags = .{ .nonblocking = false } };
            if (!drags.isOffered(std.mem.span(send.mime_type))) return file.close(owner.io);
            owner.transfers.send(file, drags.outgoing.items) catch |err| {
                log.warn("a drag's data cannot go out ({t})", .{err});
            };
        },
        // The drag ended: dropped and read, or on nothing that took it.
        .cancelled, .dnd_finished => {
            if (drags.source) |source| source.destroy();
            drags.source = null;
        },
        .target, .action, .dnd_drop_performed => {},
    }
}

/// Whether the drag this client runs offers data of kind `mime`.
fn isOffered(drags: *const Drags, mime: []const u8) bool {
    return switch (drags.outgoing_offer) {
        .files => std.mem.eql(u8, mime, uri_list),
        .text => Selections.Mime.of(mime) != null,
    };
}

/// Hands the core where the drag over a window is.
fn report(drags: *Drags) void {
    const incoming = drags.incoming.?;
    drags.connection().push(incoming.window, .{ .drag_over = .{ .position = incoming.position, .offer = incoming.kind } });
}

/// The kind of data a window asks `offer` for, to take what `kind` says.
fn mimeOf(offer: *const Selections.ClipboardOffer, kind: input.Event.Offer) [*:0]const u8 {
    return switch (kind) {
        .files => uri_list,
        .text => offer.mime.?.name(),
    };
}

fn destroyOffer(gpa: Allocator, offer: *Selections.ClipboardOffer) void {
    offer.proxy.destroy();
    gpa.destroy(offer);
}

fn selections(drags: *Drags) *Selections {
    return @fieldParentPtr("drags", drags);
}

fn connection(drags: *Drags) *Connection {
    return drags.selections().clipboard.connection;
}

/// The version of `wl_data_device_manager` in which offers and sources
/// joined their actions.
const since_actions = 3;

/// A length the protocol counts in 256ths of a logical pixel, as a float.
fn pixels(fixed: wl.Fixed) f32 {
    return @floatCast(fixed.toDouble());
}

/// Appends to `paths` the path of each file URI in `list`, a
/// `text/uri-list` as RFC 2483 gives it, each followed by a NUL as
/// `zui.desktop.Paths` holds them, and returns how many. A line that is
/// empty, a comment, or no `file:` URI on this host adds nothing.
pub fn appendPaths(paths: *std.ArrayList(u8), gpa: Allocator, list: []const u8) Allocator.Error!usize {
    var count: usize = 0;
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const uri = std.Uri.parse(line) catch continue;
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "file")) continue;
        if (uri.host) |host| {
            if (!host.isEmpty() and !isLocalHost(host)) continue;
        }
        var writer: Io.Writer.Allocating = .fromArrayList(gpa, paths);
        defer paths.* = writer.toArrayList();
        writer.writer.print("{f}\x00", .{std.fmt.alt(uri.path, .formatRaw)}) catch return error.OutOfMemory;
        count += 1;
    }
    return count;
}

/// Appends `paths` to `list` as a `text/uri-list` of `file://` URIs, each
/// line ended with CRLF, as RFC 2483 asks.
pub fn appendUriList(list: *std.ArrayList(u8), gpa: Allocator, paths: zui.desktop.Paths) Allocator.Error!void {
    var writer: Io.Writer.Allocating = .fromArrayList(gpa, list);
    defer list.* = writer.toArrayList();
    var each = paths.iterator();
    while (each.next()) |path| {
        const uri: std.Uri = .{ .scheme = "file", .host = .{ .raw = "" }, .path = .{ .raw = path } };
        writer.writer.print("{f}\r\n", .{&uri}) catch return error.OutOfMemory;
    }
}

fn isLocalHost(host: std.Uri.Component) bool {
    var buffer: [16]u8 = undefined;
    const raw = host.toRaw(&buffer) catch return false;
    return std.ascii.eqlIgnoreCase(raw, "localhost");
}

const testing = std.testing;

test appendPaths {
    var paths: std.ArrayList(u8) = .empty;
    defer paths.deinit(testing.allocator);
    const list = "# from a file manager\r\nfile:///tmp/zui%20follow/a%20note.txt\r\nfile://localhost/etc/hostname\r\nhttps://ziglang.org/\r\nfile://elsewhere/x\r\n\r\nfile:///plain";
    try testing.expectEqual(3, try appendPaths(&paths, testing.allocator, list));
    const files: zui.desktop.Paths = .{ .bytes = paths.items };
    var each = files.iterator();
    try testing.expectEqualStrings("/tmp/zui follow/a note.txt", each.next().?);
    try testing.expectEqualStrings("/etc/hostname", each.next().?);
    try testing.expectEqualStrings("/plain", each.next().?);
    try testing.expectEqual(null, each.next());
}

test appendUriList {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    try appendUriList(&list, testing.allocator, .{ .bytes = "/tmp/zui follow/a note#1.txt\x00/etc/hostname\x00" });
    try testing.expectEqualStrings("file:///tmp/zui%20follow/a%20note%231.txt\r\nfile:///etc/hostname\r\n", list.items);

    // What goes out comes back as the same paths.
    var paths: std.ArrayList(u8) = .empty;
    defer paths.deinit(testing.allocator);
    try testing.expectEqual(2, try appendPaths(&paths, testing.allocator, list.items));
    try testing.expectEqualStrings("/tmp/zui follow/a note#1.txt\x00/etc/hostname\x00", paths.items);
}
