//! A fake Secret Service, which a test serves on a bus that
//! `dbus.testing.Bus` starts and which `fake.zig` serves on a private bus
//! for a proof, so that neither reaches the keyring of the desktop it runs
//! on. The same kind of helper as the fake portal in `testing.zig`.
//!
//! It owns `org.freedesktop.secrets` and keeps one collection, the default
//! one, in memory, which holds while it runs. It answers the service's
//! side of what `secrets.zig` calls: `Service.OpenSession` for the
//! algorithm `dh-ietf1024-sha256-aes128-cbc-pkcs7` and no other,
//! `Service.SearchItems` and `Service.Unlock`, `Collection.CreateItem` on
//! the default collection, `Item.GetSecret` and `Item.Delete`, and
//! `Prompt.Prompt`, which ends at once with `Completed`.
//!
//! On the interface `control_interface` a test or a person with
//! `dbus-send` changes how it behaves: `Lock` locks the collection, so
//! that storing and reading need a prompt, `SetDismisses` with a `b` says
//! whether a prompt ends as dismissed, and `Quit` ends `serve`. It writes
//! a line for each call it answers to `log`, and to `out` when it has one,
//! and no line holds a secret's bytes.

const FakeSecrets = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;
const zui = @import("zui");
const Attribute = zui.desktop.Secret.Attribute;

const secrets = @import("secrets.zig");

gpa: Allocator,
io: Io,
connection: Connection,
/// The sessions it opened, each with the key it shares with its client.
sessions: std.ArrayList(Session) = .empty,
/// What the default collection holds, oldest first.
items: std.ArrayList(Item) = .empty,
/// The number the next session, item or prompt takes.
next_number: u32 = 1,
/// Whether the collection is locked, which a prompt that completes ends.
is_locked: bool = false,
/// Whether a prompt ends as dismissed.
dismisses: bool = false,
/// Guards `log`, which a test reads while `serve` writes it.
lock: Io.Mutex = .init,
/// A line for each call it answered.
log: std.ArrayList(u8) = .empty,
/// Where it also writes each line, as the program does, after `prefix`.
out: ?*Io.Writer = null,
prefix: []const u8 = "",

/// The interface of the calls that change how the fake behaves.
pub const control_interface = "dev.zui.FakeSecrets";

const session_prefix = secrets.service_path ++ "/session/s";
const item_prefix = secrets.service_path ++ "/collection/default/";
const prompt_prefix = secrets.service_path ++ "/prompt/p";

const Session = struct {
    number: u32,
    key: [secrets.key_length]u8,
};

const Item = struct {
    number: u32,
    /// The label, the attributes' strings and the bytes, which the arena
    /// holds.
    arena: std.heap.ArenaAllocator,
    label: []const u8,
    attributes: []const Attribute,
    bytes: []const u8,

    fn has(item: *const Item, wanted: []const Attribute) bool {
        for (wanted) |want| {
            for (item.attributes) |attribute| {
                if (std.mem.eql(u8, attribute.name, want.name) and std.mem.eql(u8, attribute.value, want.value)) break;
            } else return false;
        }
        return true;
    }
};

pub const ConnectError = error{NameTaken} || Connection.ConnectError || Connection.CallError;

/// Connects to the bus at `address` and takes the service's name.
pub fn connect(gpa: Allocator, io: Io, address: []const u8) ConnectError!FakeSecrets {
    var connection: Connection = try .connect(gpa, io, address);
    errdefer connection.deinit();
    try connection.hello();
    const serial = try connection.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "RequestName", "su");
    try connection.out.writeString(secrets.service_name);
    // DBUS_NAME_FLAG_DO_NOT_QUEUE.
    try connection.out.writeInt(u32, 4);
    try connection.send();
    const reply = try connection.waitReply(serial, Connection.Refuse{});
    if (reply.kind != .method_return or !std.mem.eql(u8, reply.signature, "u")) return error.BadReply;
    var body = reply.decoder();
    // DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER.
    if ((body.readInt(u32) catch return error.BadReply) != 1) return error.NameTaken;
    return .{ .gpa = gpa, .io = io, .connection = connection };
}

pub fn deinit(fake: *FakeSecrets) void {
    for (fake.items.items) |*item| item.arena.deinit();
    fake.items.deinit(fake.gpa);
    fake.sessions.deinit(fake.gpa);
    fake.log.deinit(fake.gpa);
    fake.connection.deinit();
    fake.* = undefined;
}

/// Answers calls until `Quit` or until the bus closes the connection.
pub fn serve(fake: *FakeSecrets) !void {
    while (true) {
        const message = fake.connection.receive() catch |err| switch (err) {
            error.EndOfStream => return,
            else => |e| return e,
        };
        if (message.kind != .method_call) continue;
        if (message.isCall(control_interface, "Quit")) {
            try fake.replyEmpty(&message);
            return;
        }
        fake.answer(&message) catch |err| switch (err) {
            error.EndOfMessage, error.InvalidValue => try fake.connection.sendError(&message, "org.freedesktop.DBus.Error.InvalidArgs", "the fake secret service cannot read these values"),
            else => |e| return e,
        };
    }
}

/// A copy of what it logged so far, which `gpa` allocated.
pub fn logged(fake: *FakeSecrets, gpa: Allocator) Allocator.Error![]u8 {
    fake.lock.lockUncancelable(fake.io);
    defer fake.lock.unlock(fake.io);
    return gpa.dupe(u8, fake.log.items);
}

/// Logs a line.
pub fn note(fake: *FakeSecrets, comptime format: []const u8, args: anytype) !void {
    {
        fake.lock.lockUncancelable(fake.io);
        defer fake.lock.unlock(fake.io);
        try fake.log.print(fake.gpa, format ++ "\n", args);
    }
    if (fake.out) |out| {
        try out.writeAll(fake.prefix);
        try out.print(format ++ "\n", args);
        try out.flush();
    }
}

fn replyEmpty(fake: *FakeSecrets, call: *const Message) !void {
    try fake.connection.beginReply(call, "");
    try fake.connection.send();
}

/// The number at the end of `path`, which starts with `prefix`.
fn numberOf(path: []const u8, prefix: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, path, prefix)) return null;
    return std.fmt.parseInt(u32, path[prefix.len..], 10) catch null;
}

fn answer(fake: *FakeSecrets, call: *const Message) !void {
    const connection = &fake.connection;
    const out = &connection.out;
    const path = call.path.?;
    if (call.isCall(secrets.service_interface, "OpenSession")) {
        var body = call.decoder();
        const algorithm = try body.readString();
        if (!std.mem.eql(u8, algorithm, secrets.algorithm)) {
            try fake.note("OpenSession {s} refused", .{algorithm});
            return connection.sendError(call, "org.freedesktop.DBus.Error.NotSupported", "the fake secret service opens encrypted sessions only");
        }
        if (!std.mem.eql(u8, try body.readVariant(), "ay")) return error.InvalidValue;
        const pair: secrets.KeyPair = .generate(fake.io);
        const key = pair.sharedKey(try body.readBytes()) catch return error.InvalidValue;
        try fake.sessions.append(fake.gpa, .{ .number = fake.next_number, .key = key });
        var path_buffer: [session_prefix.len + 10]u8 = undefined;
        const session_path = try std.mem.print(&path_buffer, session_prefix ++ "{d}", .{fake.next_number});
        fake.next_number += 1;
        try connection.beginReply(call, "vo");
        try out.beginVariant("ay");
        // Without its leading zeros, as a service that prints a number does.
        try out.writeBytes(std.mem.trimStart(u8, &pair.public_key, &.{0}));
        try out.writeObjectPath(session_path);
        try connection.send();
        try fake.note("OpenSession {s}", .{algorithm});
    } else if (call.isCall(secrets.service_interface, "SearchItems")) {
        var arena: std.heap.ArenaAllocator = .init(fake.gpa);
        defer arena.deinit();
        var body = call.decoder();
        const wanted = try readAttributes(arena.allocator(), &body);
        try connection.beginReply(call, "aoao");
        var found: u32 = 0;
        for ([_]bool{ false, true }) |locked| {
            const paths = try out.beginArray(.object_path);
            for (fake.items.items) |*item| {
                if (fake.is_locked != locked or !item.has(wanted)) continue;
                try fake.writeItemPath(item.number);
                found += 1;
            }
            out.endArray(paths);
        }
        try connection.send();
        try fake.note("SearchItems found={d}{s}", .{ found, if (fake.is_locked) " locked" else "" });
    } else if (call.isCall(secrets.service_interface, "Unlock")) {
        try connection.beginReply(call, "aoo");
        if (fake.is_locked) {
            out.endArray(try out.beginArray(.object_path));
            var path_buffer: [prompt_prefix.len + 10]u8 = undefined;
            try out.writeObjectPath(try std.mem.print(&path_buffer, prompt_prefix ++ "{d}", .{fake.next_number}));
            fake.next_number += 1;
        } else {
            var body = call.decoder();
            const asked = try body.beginArray(.object_path);
            const paths = try out.beginArray(.object_path);
            while (body.hasNext(asked)) try out.writeObjectPath(try body.readObjectPath());
            out.endArray(paths);
            try out.writeObjectPath(secrets.no_prompt);
        }
        try connection.send();
        try fake.note("Unlock{s}", .{if (fake.is_locked) " prompt" else ""});
    } else if (call.isCall(secrets.collection_interface, "CreateItem") and std.mem.eql(u8, path, secrets.default_collection)) {
        if (fake.is_locked) {
            try fake.note("CreateItem locked", .{});
            return connection.sendError(call, secrets.is_locked_error, "the collection is locked");
        }
        try fake.createItem(call);
    } else if (call.isCall(secrets.item_interface, "GetSecret")) {
        const item = fake.itemAt(path) orelse return connection.sendError(call, "org.freedesktop.Secret.Error.NoSuchObject", "no such item");
        if (fake.is_locked) return connection.sendError(call, secrets.is_locked_error, "the item is locked");
        var body = call.decoder();
        const session_path = try body.readObjectPath();
        const session = fake.sessionAt(session_path) orelse return connection.sendError(call, "org.freedesktop.Secret.Error.NoSession", "no such session");
        var iv: [secrets.block_length]u8 = undefined;
        fake.io.random(&iv);
        const sealed = try secrets.encrypt(fake.gpa, session.key, iv, item.bytes);
        defer fake.gpa.free(sealed);
        try connection.beginReply(call, "(oayays)");
        try out.beginStruct();
        try out.writeObjectPath(session_path);
        try out.writeBytes(&iv);
        try out.writeBytes(sealed);
        try out.writeString(secrets.content_type);
        try connection.send();
        try fake.note("GetSecret {d}", .{item.number});
    } else if (call.isCall(secrets.item_interface, "Delete")) {
        const number = numberOf(path, item_prefix) orelse return error.InvalidValue;
        for (fake.items.items, 0..) |*item, index| {
            if (item.number != number) continue;
            item.arena.deinit();
            _ = fake.items.orderedRemove(index);
            break;
        } else return connection.sendError(call, "org.freedesktop.Secret.Error.NoSuchObject", "no such item");
        try connection.beginReply(call, "o");
        try out.writeObjectPath(secrets.no_prompt);
        try connection.send();
        try fake.note("Delete {d}", .{number});
    } else if (call.isCall(secrets.prompt_interface, "Prompt") and numberOf(path, prompt_prefix) != null) {
        try fake.replyEmpty(call);
        if (!fake.dismisses) fake.is_locked = false;
        _ = try connection.begin(.{
            .kind = .signal,
            .serial = undefined,
            .path = path,
            .interface = secrets.prompt_interface,
            .member = "Completed",
            .signature = "bv",
        });
        try out.writeBoolean(fake.dismisses);
        try out.beginVariant("ao");
        const unlocked = try out.beginArray(.object_path);
        if (!fake.dismisses) try out.writeObjectPath(secrets.default_collection);
        out.endArray(unlocked);
        try connection.send();
        try fake.note("Prompt {s}", .{if (fake.dismisses) "dismissed" else "completed"});
    } else if (call.isCall(control_interface, "Lock")) {
        fake.is_locked = true;
        try fake.replyEmpty(call);
    } else if (call.isCall(control_interface, "SetDismisses")) {
        var body = call.decoder();
        fake.dismisses = try body.readBoolean();
        try fake.replyEmpty(call);
    } else {
        try Connection.Refuse.handle(.{}, connection, call);
    }
}

fn writeItemPath(fake: *FakeSecrets, number: u32) !void {
    var buffer: [item_prefix.len + 10]u8 = undefined;
    try fake.connection.out.writeObjectPath(try std.mem.print(&buffer, item_prefix ++ "{d}", .{number}));
}

fn itemAt(fake: *FakeSecrets, path: []const u8) ?*Item {
    const number = numberOf(path, item_prefix) orelse return null;
    for (fake.items.items) |*item| {
        if (item.number == number) return item;
    }
    return null;
}

fn sessionAt(fake: *FakeSecrets, path: []const u8) ?*Session {
    const number = numberOf(path, session_prefix) orelse return null;
    for (fake.sessions.items) |*session| {
        if (session.number == number) return session;
    }
    return null;
}

/// Reads attributes, `a{ss}`, whose strings `arena` holds.
fn readAttributes(arena: Allocator, body: *dbus.Decoder) ![]const Attribute {
    var list: std.ArrayList(Attribute) = .empty;
    const entries = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(entries)) {
        try body.beginStruct();
        const name = try arena.dupe(u8, try body.readString());
        try list.append(arena, .{ .name = name, .value = try arena.dupe(u8, try body.readString()) });
    }
    try body.endArray(entries);
    return list.items;
}

fn createItem(fake: *FakeSecrets, call: *const Message) !void {
    const connection = &fake.connection;
    var arena: std.heap.ArenaAllocator = .init(fake.gpa);
    errdefer arena.deinit();
    var label: []const u8 = "";
    var attributes: []const Attribute = &.{};
    var body = call.decoder();
    const properties = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(properties)) {
        try body.beginStruct();
        const key = try body.readString();
        const contents = try body.readVariant();
        if (std.mem.eql(u8, key, secrets.label_property) and std.mem.eql(u8, contents, "s")) {
            label = try arena.allocator().dupe(u8, try body.readString());
        } else if (std.mem.eql(u8, key, secrets.attributes_property) and std.mem.eql(u8, contents, "a{ss}")) {
            attributes = try readAttributes(arena.allocator(), &body);
        } else try body.skip(contents);
    }
    try body.endArray(properties);
    try body.beginStruct();
    const session = fake.sessionAt(try body.readObjectPath()) orelse {
        arena.deinit();
        return connection.sendError(call, "org.freedesktop.Secret.Error.NoSession", "no such session");
    };
    const iv = try body.readBytes();
    const sealed = try body.readBytes();
    _ = try body.readString();
    const replace = try body.readBoolean();
    if (iv.len != secrets.block_length) return error.InvalidValue;
    const bytes = secrets.decrypt(arena.allocator(), session.key, iv[0..secrets.block_length].*, sealed) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidCiphertext => return error.InvalidValue,
    };

    var number = fake.next_number;
    const replaced = for (fake.items.items) |*item| {
        if (replace and item.attributes.len == attributes.len and item.has(attributes)) break item;
    } else null;
    if (replaced) |item| {
        number = item.number;
        item.arena.deinit();
        item.* = .{ .number = number, .arena = arena, .label = label, .attributes = attributes, .bytes = bytes };
    } else {
        try fake.items.append(fake.gpa, .{ .number = number, .arena = arena, .label = label, .attributes = attributes, .bytes = bytes });
        fake.next_number += 1;
    }
    try connection.beginReply(call, "oo");
    try fake.writeItemPath(number);
    try connection.out.writeObjectPath(secrets.no_prompt);
    try connection.send();
    try fake.note("CreateItem {d} label='{s}' attributes={d} bytes={d}{s}", .{ number, label, attributes.len, bytes.len, if (replaced != null) " replaced" else "" });
}

/// What a test calls on the fake, over a connection of its own, as a
/// person does with `dbus-send`.
pub const Control = struct {
    connection: Connection,

    pub fn connect(gpa: Allocator, io: Io, address: []const u8) !Control {
        var connection: Connection = try .connect(gpa, io, address);
        errdefer connection.deinit();
        try connection.hello();
        return .{ .connection = connection };
    }

    pub fn deinit(control: *Control) void {
        control.connection.deinit();
        control.* = undefined;
    }

    fn finish(control: *Control, serial: u32) !void {
        try control.connection.send();
        const reply = try control.connection.waitReply(serial, Connection.Refuse{});
        if (reply.kind != .method_return) return error.BadReply;
    }

    /// Locks the collection.
    pub fn lock(control: *Control) !void {
        try control.finish(try control.connection.beginCall(secrets.service_name, secrets.service_path, control_interface, "Lock", ""));
    }

    /// Says whether the prompts from now on end as dismissed.
    pub fn setDismisses(control: *Control, dismisses: bool) !void {
        const serial = try control.connection.beginCall(secrets.service_name, secrets.service_path, control_interface, "SetDismisses", "b");
        try control.connection.out.writeBoolean(dismisses);
        try control.finish(serial);
    }

    pub fn quit(control: *Control) !void {
        try control.finish(try control.connection.beginCall(secrets.service_name, secrets.service_path, control_interface, "Quit", ""));
    }
};
