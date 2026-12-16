//! `org.freedesktop.portal.Notification`, version 2 of the interface: a
//! notification shown with `AddNotification`, replaced by another under
//! the same id, and taken down with `RemoveNotification`, and the signal
//! `ActionInvoked`, which says what a person did with one.
//!
//! A notification goes as a dictionary: `title`, `body` and `priority` as
//! strings, `icon` as the pair `("themed", <as>)` of an icon's names,
//! `default-action` as the name of the action a click on it takes, and
//! `buttons` as an array of dictionaries with a `label` and an `action`.
//!
//! A picture goes as `icon` too, in the form the portal's version takes,
//! as the interface's description in
//! `/usr/share/dbus-1/interfaces/org.freedesktop.portal.Notification.xml`
//! gives them: to version 2, `("file-descriptor", <h>)`, a memfd that
//! holds a PNG and is sealed, and to version 1, `("bytes", <ay>)` with
//! the PNG, which version 2 deprecates. Version 2 also takes `category`
//! and `display-hint`, which go to no portal of version 1. The `version`
//! property says which, and `writeGetVersion` asks for it.
//! An action whose name starts with `app.` the portal takes for one the
//! program exports, and activates through `org.freedesktop.Application`
//! in place of the signal, so zui's programs name theirs otherwise.
//!
//! `ActionInvoked` carries the notification's id, the action, and an
//! array of variants, of which the one that holds platform data, `a{sv}`,
//! may hold `activation-token`.
//!
//! `writeAdd` and `writeRemove` write whole calls into a connection's
//! encoder, as `requests.writeCall` does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const linux = std.os.linux;
const posix = std.posix;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Decoder = dbus.Decoder;
const Encoder = dbus.Encoder;
const Message = dbus.Message;
const zui = @import("zui");
const desktop = zui.desktop;

const application = @import("application.zig");
const requests = @import("requests.zig");

pub const interface = "org.freedesktop.portal.Notification";

/// The rule that routes to a connection what a person does with its
/// notifications.
pub const action_rule = "type='signal',interface='" ++ interface ++ "',member='ActionInvoked'";

/// The interface whose `Get` reads a property.
pub const properties_interface = "org.freedesktop.DBus.Properties";

/// The first version of the interface that takes a picture as a file
/// descriptor, a category and display hints.
pub const first_version_with_fds = 2;

/// What goes with a notification beside what the program set, as the
/// portal's version takes it.
pub const Form = struct {
    /// The portal's version of the interface, or 1 when it could not be
    /// read.
    version: u32 = 1,
    /// The picture, or null for the theme icon the notification names.
    picture: ?Picture = null,

    pub const Picture = union(enum) {
        /// A PNG's bytes, in the message.
        bytes: []const u8,
        /// A sealed file that holds a PNG, which goes with the message as
        /// its file descriptor 0.
        fd: linux.fd_t,
    };
};

/// Writes the call that reads the interface's `version`, and returns its
/// serial. `readVersion` reads the reply.
pub fn writeGetVersion(connection: *Connection) Allocator.Error!u32 {
    const serial = try connection.beginCall(requests.portal_name, requests.portal_path, properties_interface, "Get", "ss");
    try connection.out.writeString(interface);
    try connection.out.writeString("version");
    return serial;
}

/// The version that `reply`, a reply to `writeGetVersion`'s call, says, or
/// null when it is an error or not a version.
pub fn readVersion(reply: *const Message) ?u32 {
    if (reply.kind != .method_return or !std.mem.eql(u8, reply.signature, "v")) return null;
    var body = reply.decoder();
    const contents = body.readVariant() catch return null;
    if (!std.mem.eql(u8, contents, "u")) return null;
    return body.readInt(u32) catch null;
}

pub const SealError = posix.MemFdCreateError || Io.File.WritePositionalError || error{
    /// The kernel would not seal the file.
    SealFailed,
};

/// A memfd that holds `bytes` and is sealed against writing, growing and
/// shrinking, as version 2 of the portal takes a picture. The seal that
/// stops more seals is left off, so that the portal may add the same ones
/// again. The caller closes it once the message that carries it is sent.
pub fn sealedFile(io: Io, bytes: []const u8) SealError!linux.fd_t {
    const fd = try posix.memfd_create("zui-notification-picture", linux.MFD.CLOEXEC | linux.MFD.ALLOW_SEALING);
    errdefer _ = linux.close(fd);
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    try file.writePositionalAll(io, bytes, 0);
    const seals = linux.F.SEAL_SHRINK | linux.F.SEAL_GROW | linux.F.SEAL_WRITE;
    if (linux.errno(linux.fcntl(fd, linux.F.ADD_SEALS, seals)) != .SUCCESS) return error.SealFailed;
    return fd;
}

/// Writes the call that shows `notification` with what `form` adds, and
/// returns its serial. A picture of `form` replaces the theme icon. Send
/// the call with `Connection.sendFds` and the file of a picture that goes
/// as one, and with `Connection.send` otherwise.
pub fn writeAdd(connection: *Connection, notification: *const desktop.Notification, form: Form) Allocator.Error!u32 {
    const out = &connection.out;
    const serial = try connection.begin(.{
        .kind = .method_call,
        .serial = undefined,
        .destination = requests.portal_name,
        .path = requests.portal_path,
        .interface = interface,
        .member = "AddNotification",
        .signature = "sa{sv}",
        .unix_fds = if (form.picture != null and form.picture.? == .fd) 1 else 0,
    });
    try out.writeString(notification.id);
    const entries = try out.beginArray(.dict_entry_begin);
    try writeString(out, "title", notification.title);
    if (notification.body.len != 0) try writeString(out, "body", notification.body);
    if (form.picture) |picture| {
        try out.beginStruct();
        try out.writeString("icon");
        try out.beginVariant("(sv)");
        try out.beginStruct();
        switch (picture) {
            .bytes => |bytes| {
                try out.writeString("bytes");
                try out.beginVariant("ay");
                try out.writeBytes(bytes);
            },
            .fd => {
                try out.writeString("file-descriptor");
                try out.beginVariant("h");
                try out.writeInt(u32, 0);
            },
        }
    } else if (notification.icon.len != 0) {
        try out.beginStruct();
        try out.writeString("icon");
        try out.beginVariant("(sv)");
        try out.beginStruct();
        try out.writeString("themed");
        try out.beginVariant("as");
        const names = try out.beginArray(.string);
        try out.writeString(notification.icon);
        out.endArray(names);
    }
    try writeString(out, "priority", @tagName(notification.priority));
    try writeString(out, "default-action", notification.default_action);
    if (notification.buttons.len != 0) {
        try out.beginStruct();
        try out.writeString("buttons");
        try out.beginVariant("aa{sv}");
        const buttons = try out.beginArray(.array);
        for (notification.buttons) |button| {
            const fields = try out.beginArray(.dict_entry_begin);
            try writeString(out, "label", button.label);
            try writeString(out, "action", button.action);
            out.endArray(fields);
        }
        out.endArray(buttons);
    }
    if (form.version >= first_version_with_fds) {
        if (notification.category) |category| try writeString(out, "category", category.name());
        if (notification.display.isSet()) {
            const display = notification.display;
            try out.beginStruct();
            try out.writeString("display-hint");
            try out.beginVariant("as");
            const hints = try out.beginArray(.string);
            switch (display.place) {
                .any => {},
                .banner => try out.writeString("transient"),
                .tray => try out.writeString("tray"),
            }
            if (display.is_persistent) try out.writeString("persistent");
            if (display.is_hidden_when_locked) try out.writeString("hide-on-lockscreen");
            if (display.is_content_hidden_when_locked) try out.writeString("hide-content-on-lockscreen");
            if (display.is_shown_as_new) try out.writeString("show-as-new");
            out.endArray(hints);
        }
    }
    out.endArray(entries);
    return serial;
}

/// Writes the call that takes down the notification `id`, which asks for
/// no reply.
pub fn writeRemove(connection: *Connection, id: []const u8) Allocator.Error!void {
    _ = try connection.begin(.{
        .kind = .method_call,
        .flags = .{ .no_reply_expected = true },
        .serial = undefined,
        .destination = requests.portal_name,
        .path = requests.portal_path,
        .interface = interface,
        .member = "RemoveNotification",
        .signature = "s",
    });
    try connection.out.writeString(id);
}

fn writeString(out: *Encoder, key: []const u8, value: []const u8) Allocator.Error!void {
    try out.beginStruct();
    try out.writeString(key);
    try out.beginVariant("s");
    try out.writeString(value);
}

pub const ReadError = Decoder.Error || Allocator.Error;

/// Reads `signal`, an `ActionInvoked` of the signature `ssav`, into what
/// the person did, which `gpa` allocates.
pub fn readAction(gpa: Allocator, signal: *const Message) ReadError!desktop.Acted {
    var body = signal.decoder();
    const id = try body.readString();
    const action = try body.readString();
    var token: []const u8 = "";
    const parameters = try body.beginArray(.variant);
    while (body.hasNext(parameters)) {
        const contents = try body.readVariant();
        if (std.mem.eql(u8, contents, "a{sv}")) {
            const found = try application.readToken(&body);
            if (found.len != 0) token = found;
        } else {
            try body.skip(contents);
        }
    }
    try body.endArray(parameters);
    return .init(gpa, id, action, token);
}

const testing = std.testing;

test "a notification writes its title, body, icon, priority, default action and buttons" {
    var pair: dbus.testing.Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const connection = &pair.connections[0];
    const notification: desktop.Notification = .{
        .id = "message-1",
        .title = "A message",
        .body = "from a room",
        .icon = "mail-unread",
        .priority = .high,
        .buttons = &.{ .{ .label = "Open", .action = "open" }, .{ .label = "Mark read", .action = "read" } },
    };
    _ = try writeAdd(connection, &notification, .{});
    const call = try Message.parse(Message.finish(&connection.out));
    try testing.expect(call.isCall(interface, "AddNotification"));
    try testing.expectEqualStrings(requests.portal_name, call.destination.?);
    var body = call.decoder();
    try testing.expectEqualStrings("message-1", try body.readString());
    var keys: [6][]const u8 = undefined;
    var count: usize = 0;
    const entries = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(entries)) : (count += 1) {
        try body.beginStruct();
        keys[count] = try body.readString();
        const contents = try body.readVariant();
        if (std.mem.eql(u8, keys[count], "priority")) {
            try testing.expectEqualStrings("high", try body.readString());
        } else if (std.mem.eql(u8, keys[count], "default-action")) {
            try testing.expectEqualStrings("default", try body.readString());
        } else if (std.mem.eql(u8, keys[count], "icon")) {
            try testing.expectEqualStrings("(sv)", contents);
            try body.beginStruct();
            try testing.expectEqualStrings("themed", try body.readString());
            try testing.expectEqualStrings("as", try body.readVariant());
            const names = try body.beginArray(.string);
            try testing.expectEqualStrings("mail-unread", try body.readString());
            try body.endArray(names);
        } else if (std.mem.eql(u8, keys[count], "buttons")) {
            try testing.expectEqualStrings("aa{sv}", contents);
            const buttons = try body.beginArray(.array);
            var labels: [2][]const u8 = undefined;
            var seen: usize = 0;
            while (body.hasNext(buttons)) : (seen += 1) {
                const fields = try body.beginArray(.dict_entry_begin);
                try body.beginStruct();
                try testing.expectEqualStrings("label", try body.readString());
                _ = try body.readVariant();
                labels[seen] = try body.readString();
                try body.beginStruct();
                try testing.expectEqualStrings("action", try body.readString());
                _ = try body.readVariant();
                _ = try body.readString();
                try body.endArray(fields);
            }
            try body.endArray(buttons);
            try testing.expectEqualStrings("Mark read", labels[1]);
        } else try body.skip(contents);
    }
    try body.endArray(entries);
    try testing.expect(body.isDone());
    try testing.expectEqualStrings("title", keys[0]);
    try testing.expectEqualStrings("body", keys[1]);
    try testing.expectEqualStrings("icon", keys[2]);
    try testing.expectEqualStrings("buttons", keys[5]);
}

test "an action reads with the token of its platform data, after a target and before a response" {
    var pair: dbus.testing.Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const connection = &pair.connections[0];
    try connection.beginSignal(requests.portal_path, interface, "ActionInvoked", "ssav");
    const out = &connection.out;
    try out.writeString("message-1");
    try out.writeString("open");
    const parameters = try out.beginArray(.variant);
    try out.beginVariant("s");
    try out.writeString("a target");
    try out.beginVariant("a{sv}");
    const data = try out.beginArray(.dict_entry_begin);
    try out.beginStruct();
    try out.writeString("activation-token");
    try out.beginVariant("s");
    try out.writeString("token-9");
    out.endArray(data);
    try out.beginVariant("s");
    try out.writeString("a response");
    out.endArray(parameters);
    const signal = try Message.parse(Message.finish(out));
    const acted = try readAction(testing.allocator, &signal);
    defer testing.allocator.free(acted.buffer);
    try testing.expectEqualStrings("message-1", acted.id);
    try testing.expectEqualStrings("open", acted.action);
    try testing.expectEqualStrings("token-9", acted.token);
}

test "a picture goes as a file descriptor to version 2 and as bytes to version 1, and the category and display hints to version 2 alone" {
    var pair: dbus.testing.Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const connection = &pair.connections[0];
    const notification: desktop.Notification = .{
        .id = "message-2",
        .title = "Ada",
        .icon = "avatar-default",
        .picture = .{ .encoded = "unused here" },
        .category = .im_received,
        .display = .{ .place = .banner, .is_shown_as_new = true },
    };
    const Seen = struct {
        unix_fds: u32 = 0,
        icon_kind: []const u8 = "",
        bytes: []const u8 = "",
        index: ?u32 = null,
        category: []const u8 = "",
        hints: [2][]const u8 = .{ "", "" },

        fn read(message: *const Message) !@This() {
            var seen: @This() = .{ .unix_fds = message.unix_fds };
            var body = message.decoder();
            _ = try body.readString();
            const entries = try body.beginArray(.dict_entry_begin);
            while (body.hasNext(entries)) {
                try body.beginStruct();
                const key = try body.readString();
                const contents = try body.readVariant();
                if (std.mem.eql(u8, key, "icon")) {
                    try body.beginStruct();
                    seen.icon_kind = try body.readString();
                    const held = try body.readVariant();
                    if (std.mem.eql(u8, held, "ay")) seen.bytes = try body.readBytes() else if (std.mem.eql(u8, held, "h")) seen.index = try body.readInt(u32) else try body.skip(held);
                } else if (std.mem.eql(u8, key, "category")) {
                    seen.category = try body.readString();
                } else if (std.mem.eql(u8, key, "display-hint")) {
                    const hints = try body.beginArray(.string);
                    var count: usize = 0;
                    while (body.hasNext(hints)) : (count += 1) seen.hints[count] = try body.readString();
                    try body.endArray(hints);
                } else try body.skip(contents);
            }
            try body.endArray(entries);
            return seen;
        }
    };

    _ = try writeAdd(connection, &notification, .{ .version = 2, .picture = .{ .fd = 7 } });
    const second = try Seen.read(&try Message.parse(Message.finish(&connection.out)));
    try testing.expectEqual(1, second.unix_fds);
    try testing.expectEqualStrings("file-descriptor", second.icon_kind);
    try testing.expectEqual(0, second.index.?);
    try testing.expectEqualStrings("im.received", second.category);
    try testing.expectEqualStrings("transient", second.hints[0]);
    try testing.expectEqualStrings("show-as-new", second.hints[1]);

    _ = try writeAdd(connection, &notification, .{ .version = 1, .picture = .{ .bytes = "\x89PNG" } });
    const first = try Seen.read(&try Message.parse(Message.finish(&connection.out)));
    try testing.expectEqual(0, first.unix_fds);
    try testing.expectEqualStrings("bytes", first.icon_kind);
    try testing.expectEqualStrings("\x89PNG", first.bytes);
    try testing.expectEqualStrings("", first.category);
    try testing.expectEqualStrings("", first.hints[0]);

    // With no picture, the theme icon goes as it always has.
    _ = try writeAdd(connection, &notification, .{ .version = 2 });
    const themed = try Seen.read(&try Message.parse(Message.finish(&connection.out)));
    try testing.expectEqualStrings("themed", themed.icon_kind);
    try testing.expectEqual(0, themed.unix_fds);
}

test "a version reads from the reply to Get, and an error or another type reads as none" {
    var pair: dbus.testing.Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const connection = &pair.connections[0];
    const get: Message = .{ .kind = .method_call, .flags = .{}, .serial = 3, .sender = ":1.4", .endian = .little, .body = "" };

    try connection.beginReply(&get, "v");
    try connection.out.beginVariant("u");
    try connection.out.writeInt(u32, 2);
    try testing.expectEqual(2, readVersion(&try Message.parse(Message.finish(&connection.out))).?);

    try connection.beginReply(&get, "v");
    try connection.out.beginVariant("s");
    try connection.out.writeString("2");
    try testing.expectEqual(null, readVersion(&try Message.parse(Message.finish(&connection.out))));

    _ = try connection.begin(.{ .kind = .@"error", .serial = undefined, .reply_serial = get.serial, .error_name = "org.freedesktop.DBus.Error.UnknownProperty" });
    try testing.expectEqual(null, readVersion(&try Message.parse(Message.finish(&connection.out))));
}
