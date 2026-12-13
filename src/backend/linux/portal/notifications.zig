//! `org.freedesktop.portal.Notification`, version 2 of the interface: a
//! notification shown with `AddNotification`, replaced by another under
//! the same id, and taken down with `RemoveNotification`, and the signal
//! `ActionInvoked`, which says what a person did with one.
//!
//! A notification goes as a dictionary: `title`, `body` and `priority` as
//! strings, `icon` as the pair `("themed", <as>)` of an icon's names,
//! `default-action` as the name of the action a click on it takes, and
//! `buttons` as an array of dictionaries with a `label` and an `action`.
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

/// Writes the call that shows `notification`, and returns its serial.
pub fn writeAdd(connection: *Connection, notification: *const desktop.Notification) Allocator.Error!u32 {
    const out = &connection.out;
    const serial = try connection.beginCall(requests.portal_name, requests.portal_path, interface, "AddNotification", "sa{sv}");
    try out.writeString(notification.id);
    const entries = try out.beginArray(.dict_entry_begin);
    try writeString(out, "title", notification.title);
    if (notification.body.len != 0) try writeString(out, "body", notification.body);
    if (notification.icon.len != 0) {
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
    _ = try writeAdd(connection, &notification);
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
