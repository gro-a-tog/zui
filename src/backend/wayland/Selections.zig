//! The two selections of the seat: the clipboard, through `wl_data_device`,
//! and the primary selection, through `zwp_primary_selection_device_v1` where
//! the compositor offers it.
//!
//! Copying makes a source that offers the text as UTF-8, and sets it as the
//! selection with the serial of the last input event, as the compositor
//! asks. The source writes the text into each pipe a paster hands it until
//! another client takes the selection. Pasting asks the offer that is on
//! the selection now for its text through a new pipe. Both pipes go to
//! `Transfers`, so that neither blocks the loop, and a paste becomes a
//! `paste` event when its pipe closes.
//!
//! A selection also holds a picture or files, the kinds of
//! `zui.desktop.Content` beside text. A copy of one offers it under its
//! one MIME type. A paste names the kinds it takes, and asks the offer for
//! the best of them that it has: files come as a `text/uri-list` and reach
//! the window as paths, and a picture comes as the bytes of its file.
//!
//! The two protocols differ only in names for what a selection needs, so one
//! type serves both, chosen at compile time, as `std.hash_map` makes one map
//! type for many keys.
//!
//! The clipboard's device also carries drag and drop, which `Drags` does:
//! the device hands it each drag's offer and the drag's events.

const Selections = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const log = std.log.scoped(.wayland);

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const zwp = protocols.client.zwp;
const zui = @import("zui");
const Content = zui.desktop.Content;
const Contents = zui.desktop.Contents;
const input = zui.input;

const Connection = @import("Connection.zig");
const Drags = @import("Drags.zig");
const listen = @import("listen.zig").listen;
const Transfers = @import("Transfers.zig");

clipboard: Selection(clipboard_protocol),
primary: Selection(primary_protocol),
/// Drag and drop on the clipboard's device.
drags: Drags = .empty,

/// An offer of the clipboard's device, which `Drags` takes for a drag. The
/// annotation is for the linter, which cannot tell that a call returns a
/// type.
pub const ClipboardOffer: type = Selection(clipboard_protocol).Offer;

/// The objects that one selection protocol has.
const Protocol = struct {
    manager: type,
    device: type,
    source: type,
    offer: type,
};

const clipboard_protocol: Protocol = .{
    .manager = wl.DataDeviceManager,
    .device = wl.DataDevice,
    .source = wl.DataSource,
    .offer = wl.DataOffer,
};

const primary_protocol: Protocol = .{
    .manager = zwp.PrimarySelectionDeviceManagerV1,
    .device = zwp.PrimarySelectionDeviceV1,
    .source = zwp.PrimarySelectionSourceV1,
    .offer = zwp.PrimarySelectionOfferV1,
};

/// The kinds of text this platform reads and writes, the best first. Each
/// is UTF-8.
pub const Mime = enum {
    plain_utf8,
    utf8_string,
    plain,
    text,

    pub fn name(mime: Mime) [:0]const u8 {
        return switch (mime) {
            .plain_utf8 => "text/plain;charset=utf-8",
            .utf8_string => "UTF8_STRING",
            .plain => "text/plain",
            .text => "TEXT",
        };
    }

    /// The kind that `wanted` names, or null for one this platform does
    /// not read.
    pub fn of(wanted: []const u8) ?Mime {
        for (std.enums.values(Mime)) |mime| {
            if (std.mem.eql(u8, wanted, mime.name())) return mime;
        }
        return null;
    }
};

pub fn init(connection: *Connection) Selections {
    return .{ .clipboard = .{ .connection = connection }, .primary = .{ .connection = connection } };
}

pub fn deinit(selections: *Selections, gpa: Allocator) void {
    selections.drags.deinit(gpa);
    selections.clipboard.deinit(gpa);
    selections.primary.deinit(gpa);
    selections.* = undefined;
}

/// Makes each selection's device for `seat`, where the compositor offers
/// its manager.
pub fn attach(selections: *Selections, seat: *wl.Seat) Allocator.Error!void {
    try selections.clipboard.attach(seat);
    try selections.primary.attach(seat);
}

/// Lets go of the devices of the seat, which is going away.
pub fn detach(selections: *Selections, gpa: Allocator) void {
    selections.drags.detach(gpa);
    selections.clipboard.detach(gpa);
    selections.primary.detach(gpa);
}

/// Puts a copy of `bytes`, which are data of the kind `content`, on
/// `selection`, with the serial of the input event that asked for it.
/// Files are paths, as `zui.desktop.Paths` holds them, and go out as a
/// `text/uri-list`. Nothing happens where the compositor lacks the
/// selection.
pub fn copy(selections: *Selections, selection: input.Selection, content: Content, bytes: []const u8, serial: u32) Allocator.Error!void {
    switch (selection) {
        .clipboard => try selections.clipboard.copy(content, bytes, serial),
        .primary => try selections.primary.copy(content, bytes, serial),
    }
}

/// Asks for what is on `selection` for `window`, of the kind among
/// `accepted` that it has and `order` takes. A paste event of that kind
/// follows, or one of empty text when the selection holds none of them.
pub fn requestPaste(selections: *Selections, window: input.WindowId, selection: input.Selection, accepted: Contents, order: zui.desktop.PasteOrder) void {
    switch (selection) {
        .clipboard => selections.clipboard.requestPaste(window, accepted, order),
        .primary => selections.primary.requestPaste(window, accepted, order),
    }
}

/// Queues the paste of a picture or of files that a pipe brought `window`.
/// A picture's bytes go on as they came. Files came as a `text/uri-list`,
/// and go on as the paths of those on this host, as a drop's do.
pub fn arrive(connection: *Connection, window: input.WindowId, wanted: Transfers.Purpose.Content, bytes: []const u8) void {
    const event: input.Event = .{ .paste = .{ .selection = wanted.selection, .text = "", .content = wanted.content } };
    if (wanted.content != .files) return connection.pushText(window, event, bytes);
    var paths: std.ArrayList(u8) = .empty;
    defer paths.deinit(connection.gpa);
    _ = Drags.appendPaths(&paths, connection.gpa, bytes) catch |err| return connection.fail(err);
    connection.pushText(window, event, paths.items);
}

/// One selection, over the objects of `protocol`. It lives in its
/// connection, at a fixed address, because its listeners point at it.
fn Selection(comptime protocol: Protocol) type {
    return struct {
        const Self = @This();
        const kind: input.Selection = if (protocol.manager == wl.DataDeviceManager) .clipboard else .primary;

        connection: *Connection,
        manager: ?*protocol.manager = null,
        device: ?*protocol.device = null,
        /// What this client has on the selection, while it does.
        source: ?*protocol.source = null,
        /// What `source` hands out, and what kind of data it is.
        text: std.ArrayList(u8) = .empty,
        content: Content = .text,
        /// The offers the compositor made that are still alive. Each lives
        /// on the heap, because its listener points at it.
        offers: std.ArrayList(*Offer) = .empty,
        /// The offer of what is on the selection now, which may be this
        /// client's own text.
        current: ?*Offer = null,

        pub const Offer = struct {
            proxy: *protocol.offer,
            /// The best kind of text it has, or null when it has none.
            mime: ?Mime = null,
            /// Whether it has files, as a `text/uri-list`.
            has_files: bool = false,
            /// The kinds it has beside text.
            contents: Contents = .empty,
            /// The action of the drag it offers, as the compositor last
            /// chose it.
            action: wl.DataDeviceManager.DndAction = .{},
        };

        fn deinit(selection: *Self, gpa: Allocator) void {
            selection.detach(gpa);
            selection.offers.deinit(gpa);
            selection.text.deinit(gpa);
            if (selection.manager) |manager| manager.destroy();
        }

        /// Binds the manager the registry numbers `name`, unless one is
        /// bound already.
        pub fn bind(selection: *Self, registry: *wl.Registry, name: u32, version: u32) Allocator.Error!void {
            if (selection.manager == null) selection.manager = try registry.bind(name, protocol.manager, version);
        }

        fn attach(selection: *Self, seat: *wl.Seat) Allocator.Error!void {
            if (selection.device != null) return;
            const manager = selection.manager orelse return;
            const device = if (protocol.manager == wl.DataDeviceManager) try manager.getDataDevice(seat) else try manager.getDevice(seat);
            listen(device, selection, onDevice);
            selection.device = device;
        }

        fn detach(selection: *Self, gpa: Allocator) void {
            for (selection.offers.items) |offer| {
                offer.proxy.destroy();
                gpa.destroy(offer);
            }
            selection.offers.clearRetainingCapacity();
            selection.current = null;
            if (selection.source) |source| source.destroy();
            selection.source = null;
            const device = selection.device orelse return;
            if (@hasDecl(protocol.device, "release") and device.getVersion() >= 2) device.release() else device.destroy();
            selection.device = null;
        }

        fn copy(selection: *Self, content: Content, bytes: []const u8, serial: u32) Allocator.Error!void {
            const manager = selection.manager orelse return;
            const device = selection.device orelse return;
            const source = if (protocol.manager == wl.DataDeviceManager) try manager.createDataSource() else try manager.createSource();
            errdefer source.destroy();
            selection.text.clearRetainingCapacity();
            if (content == .files) {
                try Drags.appendUriList(&selection.text, selection.connection.gpa, .{ .bytes = bytes });
            } else {
                try selection.text.appendSlice(selection.connection.gpa, bytes);
            }
            selection.content = content;
            if (content == .text) {
                for (std.enums.values(Mime)) |mime| source.offer(mime.name());
            } else {
                source.offer(content.mime());
            }
            listen(source, selection, onSource);
            device.setSelection(source, serial);
            // After the new source, so that the selection is never empty.
            if (selection.source) |old| old.destroy();
            selection.source = source;
        }

        fn requestPaste(selection: *Self, window: input.WindowId, accepted: Contents, order: zui.desktop.PasteOrder) void {
            const owner = selection.connection;
            const nothing: Transfers.Arrival = .{ .window = window, .purpose = .{ .paste = kind }, .text = "" };
            const offer = selection.current orelse return owner.arrive(nothing);
            var offered = offer.contents;
            if (offer.mime != null) offered.insert(.text);
            const content = zui.desktop.bestContent(accepted, offered, order) orelse return owner.arrive(nothing);
            const purpose: Transfers.Purpose = if (content == .text)
                .{ .paste = kind }
            else
                .{ .content = .{ .selection = kind, .content = content } };
            const write_end = owner.transfers.receive(window, purpose) catch |err| {
                log.warn("no pipe for a paste ({t}), so it brings nothing", .{err});
                return owner.arrive(nothing);
            };
            // libwayland sends a duplicate of the descriptor, so this end
            // closes at once and the other client's close ends the pipe.
            offer.proxy.receive(if (content == .text) offer.mime.?.name() else content.mime(), write_end.handle);
            write_end.close(owner.io);
        }

        // The events of the two protocols differ, and a switch with an
        // `else` that one of them leaves empty does not compile. So each
        // handler takes every event in one `inline else` and tells them
        // apart by their names, which are known at compile time.

        fn onDevice(selection: *Self, event: protocol.device.Event) void {
            switch (event) {
                inline else => |payload, tag| {
                    if (comptime isNamed(tag, "data_offer")) {
                        // The two protocols name the new offer apart.
                        selection.addOffer(if (@hasField(@TypeOf(payload), "id")) payload.id else payload.offer);
                    } else if (comptime isNamed(tag, "selection")) {
                        const before = selection.current;
                        selection.current = if (payload.id) |proxy| selection.find(proxy) else null;
                        if (before) |offer| {
                            if (offer != selection.current) selection.drop(offer);
                        }
                    } else if (comptime isNamed(tag, "enter")) {
                        // The drag takes its offer from the list.
                        const offer = if (payload.id) |proxy| selection.find(proxy) else null;
                        if (offer) |taken| selection.take(taken);
                        selection.drags().enter(payload.serial, payload.surface, payload.x, payload.y, offer);
                    } else if (comptime isNamed(tag, "motion")) {
                        selection.drags().motion(payload.x, payload.y);
                    } else if (comptime isNamed(tag, "leave")) {
                        selection.drags().leave();
                    } else if (comptime isNamed(tag, "drop")) {
                        selection.drags().drop();
                    }
                },
            }
        }

        fn addOffer(selection: *Self, proxy: *protocol.offer) void {
            const owner = selection.connection;
            selection.offers.ensureUnusedCapacity(owner.gpa, 1) catch |err| {
                proxy.destroy();
                return owner.fail(err);
            };
            const offer = owner.gpa.create(Offer) catch |err| {
                proxy.destroy();
                return owner.fail(err);
            };
            offer.* = .{ .proxy = proxy };
            listen(proxy, offer, onOffer);
            selection.offers.appendAssumeCapacity(offer);
        }

        fn find(selection: *const Self, proxy: *protocol.offer) ?*Offer {
            for (selection.offers.items) |offer| {
                if (offer.proxy == proxy) return offer;
            }
            return null;
        }

        fn drop(selection: *Self, offer: *Offer) void {
            selection.take(offer);
            offer.proxy.destroy();
            selection.connection.gpa.destroy(offer);
        }

        /// Takes `offer` out of the list, for a drag that owns it from now.
        fn take(selection: *Self, offer: *Offer) void {
            const index = std.mem.findScalar(*Offer, selection.offers.items, offer).?;
            _ = selection.offers.swapRemove(index);
        }

        /// The drags of the device, which only the clipboard's has.
        fn drags(selection: *Self) *Drags {
            comptime std.lang.assert(kind == .clipboard);
            const selections: *Selections = @fieldParentPtr("clipboard", selection);
            return &selections.drags;
        }

        fn onOffer(offer: *Offer, event: protocol.offer.Event) void {
            switch (event) {
                inline else => |payload, tag| if (comptime isNamed(tag, "offer")) {
                    const name = std.mem.span(payload.mime_type);
                    if (std.mem.eql(u8, name, Drags.uri_list)) offer.has_files = true;
                    if (Content.ofMime(name)) |content| offer.contents.insert(content);
                    const mime = Mime.of(name) orelse return;
                    if (offer.mime == null or @backingInt(mime) < @backingInt(offer.mime.?)) offer.mime = mime;
                } else if (comptime isNamed(tag, "action")) {
                    offer.action = payload.dnd_action;
                },
            }
        }

        fn onSource(selection: *Self, event: protocol.source.Event) void {
            const owner = selection.connection;
            switch (event) {
                inline else => |payload, tag| if (comptime isNamed(tag, "send")) {
                    const file: Io.File = .{ .handle = payload.fd, .flags = .{ .nonblocking = false } };
                    const wanted = std.mem.span(payload.mime_type);
                    const has = if (selection.content == .text) Mime.of(wanted) != null else std.mem.eql(u8, wanted, selection.content.mime());
                    if (!has) return file.close(owner.io);
                    owner.transfers.send(file, selection.text.items) catch |err| {
                        log.warn("a copy cannot go out ({t})", .{err});
                    };
                } else if (comptime isNamed(tag, "cancelled")) {
                    // Another client took the selection.
                    if (selection.source) |source| source.destroy();
                    selection.source = null;
                    selection.text.clearRetainingCapacity();
                },
            }
        }
    };
}

/// Whether the tag of an event, known at compile time, is named `name`.
fn isNamed(comptime tag: anytype, comptime name: []const u8) bool {
    return std.mem.eql(u8, @tagName(tag), name);
}

test Mime {
    try std.testing.expectEqual(.plain_utf8, Mime.of("text/plain;charset=utf-8"));
    try std.testing.expectEqual(.utf8_string, Mime.of("UTF8_STRING"));
    try std.testing.expectEqual(null, Mime.of("image/png"));
    try std.testing.expectEqual(null, Mime.of("text/plain;charset=iso-8859-1"));
}

const testing = std.testing;
const display_test = @import("test.zig");

test "a copy pastes back into the same client whole, however long" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "copy" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);

    // Longer than a pipe holds, so that the client writes and reads it in
    // turns through its one loop.
    const long = try display_test.longText(1 << 20);
    defer testing.allocator.free(long);
    try window.copy(.clipboard, long);
    // The compositor takes the selection and offers it back.
    try display_test.roundtrip(&platform);
    window.requestPaste(.clipboard);
    const pasted = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.clipboard, pasted.selection);
    try testing.expectEqualSlices(u8, long, pasted.text);
    try testing.expectEqual(0, platform.connection.transfers.pipes.items.len);
}

test "the primary selection is a selection of its own" {
    var platform = try display_test.connect();
    defer platform.deinit();
    if (platform.connection.selections.primary.manager == null) return error.SkipZigTest;
    const window = try platform.openWindow(.{ .title = "primary" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);

    try window.copy(.primary, "selected");
    try window.copy(.clipboard, "copied");
    try display_test.roundtrip(&platform);
    window.requestPaste(.primary);
    window.requestPaste(.clipboard);
    // The two pipes end in either order, and not always in the same wait.
    // The next wait takes a paste's text away, so each is checked as it
    // comes.
    var pasted: std.EnumSet(input.Selection) = .empty;
    while (!pasted.eql(.full)) {
        const paste = try display_test.expectEvent(&platform, window, .paste);
        try testing.expect(!pasted.contains(paste.selection));
        pasted.insert(paste.selection);
        try testing.expectEqualStrings(switch (paste.selection) {
            .clipboard => "copied",
            .primary => "selected",
        }, paste.text);
    }
}

test "a paste reads what another client copied, while both run" {
    var source = try display_test.connect();
    defer source.deinit();
    const copier = try source.openWindow(.{ .title = "source" });
    defer source.closeWindow(copier);
    try display_test.showFocused(&source, copier);
    const long = try display_test.longText(3 << 20);
    defer testing.allocator.free(long);
    try copier.copy(.clipboard, long);
    try display_test.roundtrip(&source);

    // The newer window takes the keyboard, and with it the selection.
    var paster = try display_test.connect();
    defer paster.deinit();
    const window = try paster.openWindow(.{ .title = "paster" });
    defer paster.closeWindow(window);
    try display_test.showFocused(&paster, window);
    try display_test.roundtrip(&paster);
    window.requestPaste(.clipboard);

    // One thread runs both loops in turns, and neither may block.
    var envelopes: [8]input.Envelope = undefined;
    for (0..2000) |_| {
        _ = try source.wait(display_test.milliseconds(1), &envelopes);
        const count = try paster.wait(display_test.milliseconds(1), &envelopes);
        for (envelopes[0..count]) |envelope| switch (envelope.event) {
            .paste => |pasted| {
                try testing.expectEqualSlices(u8, long, pasted.text);
                return;
            },
            else => {},
        };
    }
    return error.TestExpectedEvent;
}

test "a reader that goes away early ends the copy and not the process" {
    var source = try display_test.connect();
    defer source.deinit();
    const copier = try source.openWindow(.{ .title = "source" });
    defer source.closeWindow(copier);
    try display_test.showFocused(&source, copier);
    const long = try display_test.longText(1 << 20);
    defer testing.allocator.free(long);
    try copier.copy(.clipboard, long);
    try display_test.roundtrip(&source);

    {
        var paster = try display_test.connect();
        defer paster.deinit();
        const window = try paster.openWindow(.{ .title = "leaver" });
        defer paster.closeWindow(window);
        try display_test.showFocused(&paster, window);
        try display_test.roundtrip(&paster);
        window.requestPaste(.clipboard);
        try display_test.roundtrip(&paster);
        // The read end closes with the connection, unread.
    }
    var envelopes: [8]input.Envelope = undefined;
    for (0..200) |_| {
        _ = try source.wait(display_test.milliseconds(5), &envelopes);
        if (source.connection.transfers.pipes.items.len == 0 and source.connection.selections.clipboard.source != null) break;
    }
    try testing.expectEqual(0, source.connection.transfers.pipes.items.len);
}

test "a paste of a selection that holds nothing brings empty text" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "empty" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);
    try display_test.roundtrip(&platform);
    // The tests before let go of what they copied when they ended.
    platform.connection.selections.clipboard.current = null;
    window.requestPaste(.clipboard);
    const pasted = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqualStrings("", pasted.text);
}

test "a picture pastes back as its bytes and its kind, to a paste that takes pictures" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "picture" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);

    // Bytes that are no UTF-8, and more than a pipe holds.
    const long = try display_test.longText(1 << 20);
    defer testing.allocator.free(long);
    const picture = try std.mem.concat(testing.allocator, u8, &.{ "\x89PNG\r\n\x1a\n\x00\xff\xfe", long });
    defer testing.allocator.free(picture);
    try window.copyContent(.clipboard, .png, picture);
    try display_test.roundtrip(&platform);

    window.requestPasteOf(.clipboard, .full, .best);
    const pasted = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.png, pasted.content);
    try testing.expectEqualSlices(u8, picture, pasted.text);
    // A paste that takes text first takes the picture of a selection that
    // holds no text, as Ctrl+Shift+V does.
    window.requestPasteOf(.clipboard, .full, .text_first);
    const first = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.png, first.content);
    try testing.expectEqualSlices(u8, picture, first.text);

    // A paste of text finds none, and one of another format finds none.
    window.requestPaste(.clipboard);
    const text = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.text, text.content);
    try testing.expectEqualStrings("", text.text);
    window.requestPasteOf(.clipboard, .initMany(&.{ .jpeg, .files }), .best);
    const other = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqualStrings("", other.text);
    try testing.expectEqual(0, platform.connection.transfers.pipes.items.len);
}

test "a paste that takes pictures takes text where the selection holds only text" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "text" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);

    try window.copy(.clipboard, "only words");
    try display_test.roundtrip(&platform);
    window.requestPasteOf(.clipboard, .full, .best);
    const pasted = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.text, pasted.content);
    try testing.expectEqualStrings("only words", pasted.text);

    window.requestPasteOf(.clipboard, .full, .text_first);
    const first = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.text, first.content);
    try testing.expectEqualStrings("only words", first.text);

    // A paste that takes no text gets none of it.
    window.requestPasteOf(.clipboard, zui.desktop.pictures, .best);
    const nothing = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqualStrings("", nothing.text);
}

test "files paste as their paths, from a list of URIs" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "files" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);

    const paths = "/tmp/a b.png\x00/tmp/caf\xc3\xa9\x00";
    try window.copyContent(.clipboard, .files, paths);
    try testing.expectEqualStrings("file:///tmp/a%20b.png\r\nfile:///tmp/caf%C3%A9\r\n", platform.connection.selections.clipboard.text.items);
    try display_test.roundtrip(&platform);
    window.requestPasteOf(.clipboard, .full, .best);
    const pasted = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.files, pasted.content);
    try testing.expectEqualStrings(paths, pasted.text);

    // A list as another program writes it: a comment, a file of another
    // host and a link are no files here.
    const list = "# copied\r\nfile:///home/me/one.jpg\r\nfile://elsewhere/two.jpg\r\nhttps://example.org/three.jpg\r\n";
    platform.connection.arrive(.{ .window = window.id(), .purpose = .{ .content = .{ .selection = .primary, .content = .files } }, .text = list });
    const listed = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.primary, listed.selection);
    try testing.expectEqualStrings("/home/me/one.jpg\x00", listed.text);

    // A pipe that failed brings a paste of nothing.
    platform.connection.arrive(.{ .window = window.id(), .purpose = .{ .content = .{ .selection = .clipboard, .content = .png } }, .text = null });
    const failed = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.png, failed.content);
    try testing.expectEqualStrings("", failed.text);
}

test "a paste that is not UTF-8 arrives as UTF-8" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "repair" });
    defer platform.closeWindow(window);
    platform.connection.arrive(.{ .window = window.id(), .purpose = .{ .paste = .clipboard }, .text = "caf\xe9!" });
    platform.connection.arrive(.{ .window = window.id(), .purpose = .{ .paste = .primary }, .text = null });
    const repaired = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqualStrings("caf\u{FFFD}!", repaired.text);
    const failed = try display_test.expectEvent(&platform, window, .paste);
    try testing.expectEqual(.primary, failed.selection);
    try testing.expectEqualStrings("", failed.text);
}

test "a window that closes gets no paste" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "stays" });
    defer platform.closeWindow(window);
    try display_test.showFocused(&platform, window);
    const long = try display_test.longText(1 << 20);
    defer testing.allocator.free(long);
    try window.copy(.clipboard, long);
    try display_test.roundtrip(&platform);

    const closing = try platform.openWindow(.{ .title = "closes" });
    const closed = closing.id();
    closing.requestPaste(.clipboard);
    platform.closeWindow(closing);
    var envelopes: [8]input.Envelope = undefined;
    for (0..100) |_| {
        const count = try platform.wait(display_test.milliseconds(5), &envelopes);
        for (envelopes[0..count]) |envelope| try testing.expect(envelope.window != closed);
        if (platform.connection.transfers.pipes.items.len == 0) break;
    }
    try testing.expectEqual(0, platform.connection.transfers.pipes.items.len);
}
