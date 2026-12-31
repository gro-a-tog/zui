//! The portal's calls that show something to the user, each ended by the
//! `Response` of `org.freedesktop.portal.Request`: `FileChooser` version 4,
//! `OpenURI` version 5, and `Inhibit`, which holds until `Request.Close`.
//! Since portal 0.9 a request's path comes from the caller's unique name and
//! `handle_token`, so a caller listens for the answer before it calls.

const std = @import("std");
const Allocator = std.mem.Allocator;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Decoder = dbus.Decoder;
const Encoder = dbus.Encoder;
const zui = @import("zui");
const desktop = zui.desktop;

/// The portal's bus name and the object every interface of it is on.
pub const portal_name = "org.freedesktop.portal.Desktop";
pub const portal_path = "/org/freedesktop/portal/desktop";
pub const file_chooser_interface = "org.freedesktop.portal.FileChooser";
pub const open_uri_interface = "org.freedesktop.portal.OpenURI";
pub const inhibit_interface = "org.freedesktop.portal.Inhibit";
pub const registry_interface = "org.freedesktop.host.portal.Registry";
pub const request_interface = "org.freedesktop.portal.Request";

/// Where the paths of a connection's requests start, before its sender.
pub const request_prefix = portal_path ++ "/request/";

/// The longest path of a request that `requestPath` writes.
pub const max_path_len = request_prefix.len + 255 + 1 + max_token_len;

/// The longest handle token that `tokenOf` writes.
pub const max_token_len = "zui".len + 10;

/// The token of the request numbered `number`, which must be an element
/// of an object path.
pub fn tokenOf(buffer: *[max_token_len]u8, number: u32) []const u8 {
    return std.mem.print(buffer, "zui{d}", .{number}) catch unreachable;
}

/// The path of the request whose call gives `token`, made by `sender`, a
/// unique name such as `:1.42`: its `:` dropped and each `.` turned into
/// `_`, after `request_prefix`.
pub fn requestPath(buffer: *[max_path_len]u8, sender: []const u8, token: []const u8) []const u8 {
    std.safety.assert(sender.len > 1);
    std.safety.assert(sender[0] == ':');
    var at: usize = 0;
    for ([_][]const u8{ request_prefix, sender[1..], "/", token }) |part| {
        @memcpy(buffer[at..][0..part.len], part);
        at += part.len;
    }
    const escaped = buffer[request_prefix.len..][0 .. sender.len - 1];
    std.mem.replaceScalar(u8, escaped, '.', '_');
    return buffer[0..at];
}

/// The rule that routes to a connection the `Response` of every request
/// that `sender` makes, whose paths share one start.
pub fn responseRule(buffer: *[max_path_len + 128]u8, sender: []const u8) []const u8 {
    var path_buffer: [max_path_len]u8 = undefined;
    const path = requestPath(&path_buffer, sender, "x");
    const namespace = path[0 .. path.len - "/x".len];
    return std.mem.print(buffer, "type='signal',interface='" ++ request_interface ++ "',member='Response',path_namespace='{s}'", .{namespace}) catch unreachable;
}

/// The rule that routes to a connection the `Response` from one path, for
/// a portal older than 0.9 whose request took another path than the one
/// the caller made.
pub fn pathRule(buffer: *[max_path_len + 128]u8, path: []const u8) []const u8 {
    return std.mem.print(buffer, "type='signal',interface='" ++ request_interface ++ "',member='Response',path='{s}'", .{path}) catch unreachable;
}

/// Writes the call that `asked` asks for into `connection`'s encoder,
/// with the dialog above the window `parent` identifies, and returns its
/// serial. Send it with `connection.send`.
pub fn writeCall(connection: *Connection, asked: *const desktop.Asked, parent: []const u8, token: []const u8) Allocator.Error!u32 {
    const out = &connection.out;
    switch (asked.request) {
        .link => |uri| {
            const serial = try connection.beginCall(portal_name, portal_path, open_uri_interface, "OpenURI", "ssa{sv}");
            try out.writeString(parent);
            try out.writeString(uri);
            const options = try out.beginArray(.dict_entry_begin);
            try writeStringOption(out, "handle_token", token);
            // Version 4 brought it, and an older portal skips it.
            if (asked.activation_token.len != 0) try writeStringOption(out, "activation_token", asked.activation_token);
            out.endArray(options);
            return serial;
        },
        .file => |dialog| {
            const member = switch (dialog.kind) {
                .open, .folder => "OpenFile",
                .save => "SaveFile",
            };
            const serial = try connection.beginCall(portal_name, portal_path, file_chooser_interface, member, "ssa{sv}");
            try out.writeString(parent);
            try out.writeString(dialog.title);
            const options = try out.beginArray(.dict_entry_begin);
            try writeStringOption(out, "handle_token", token);
            if (dialog.accept_label.len != 0) try writeStringOption(out, "accept_label", dialog.accept_label);
            switch (dialog.kind) {
                .open => if (dialog.is_multiple) try writeBooleanOption(out, "multiple", true),
                .folder => try writeBooleanOption(out, "directory", true),
                .save => if (dialog.suggested_name.len != 0) try writeStringOption(out, "current_name", dialog.suggested_name),
            }
            if (dialog.filters.len != 0) {
                try out.beginStruct();
                try out.writeString("filters");
                try out.beginVariant("a(sa(us))");
                const filters = try out.beginArray(.struct_begin);
                for (dialog.filters) |*filter| try writeFilter(out, filter);
                out.endArray(filters);
                // The first filter is the one the dialog shows at first.
                try out.beginStruct();
                try out.writeString("current_filter");
                try out.beginVariant("(sa(us))");
                try writeFilter(out, &dialog.filters[0]);
            }
            if (dialog.folder.len != 0) {
                try out.beginStruct();
                try out.writeString("current_folder");
                try out.beginVariant("ay");
                // A path in the file system's bytes, ended by a NUL.
                const bytes = try out.beginArray(.byte);
                for (dialog.folder) |byte| try out.writeByte(byte);
                try out.writeByte(0);
                out.endArray(bytes);
            }
            out.endArray(options);
            return serial;
        },
        // What the app asks has calls of its own, in `application.zig`,
        // `notifications.zig` and `secrets.zig`, and a hold of the screen
        // has `writeInhibit` and `writeClose`.
        .quit, .claim, .release, .notify, .withdraw, .store, .lookup, .delete, .awake => unreachable,
    }
}

/// The flag of `Inhibit` that keeps the session from going idle, which is
/// what blanks the screen and locks it.
pub const inhibit_idle = 8;

/// What a person reads of an inhibition where the desktop lists them.
pub const inhibit_reason = "Keeping the screen awake";

/// Writes the call of `Inhibit` that keeps the session from going idle for
/// the window `parent` identifies, and returns its serial. The inhibition
/// holds until `writeClose` ends its request, or the connection closes.
pub fn writeInhibit(connection: *Connection, parent: []const u8, token: []const u8) Allocator.Error!u32 {
    const out = &connection.out;
    const serial = try connection.beginCall(portal_name, portal_path, inhibit_interface, "Inhibit", "sua{sv}");
    try out.writeString(parent);
    try out.writeInt(u32, inhibit_idle);
    const options = try out.beginArray(.dict_entry_begin);
    try writeStringOption(out, "handle_token", token);
    try writeStringOption(out, "reason", inhibit_reason);
    out.endArray(options);
    return serial;
}

/// Writes the call of `Register` that tells the portal the application id
/// of a program outside a sandbox, and returns its serial. The portal takes
/// it as the first call of a connection only, and refuses an id that no
/// desktop file is named after.
pub fn writeRegister(connection: *Connection, app_id: []const u8) Allocator.Error!u32 {
    const out = &connection.out;
    const serial = try connection.beginCall(portal_name, portal_path, registry_interface, "Register", "sa{sv}");
    try out.writeString(app_id);
    out.endArray(try out.beginArray(.dict_entry_begin));
    return serial;
}

/// Writes the call of `Close` on the request at `path`, which wants no
/// reply: a dialog's request then shows no more, and an inhibition's ends.
pub fn writeClose(connection: *Connection, path: []const u8) Allocator.Error!void {
    _ = try connection.begin(.{
        .kind = .method_call,
        .flags = .{ .no_reply_expected = true },
        .serial = undefined,
        .destination = portal_name,
        .path = path,
        .interface = request_interface,
        .member = "Close",
    });
}

fn writeStringOption(out: *Encoder, key: []const u8, value: []const u8) Allocator.Error!void {
    try out.beginStruct();
    try out.writeString(key);
    try out.beginVariant("s");
    try out.writeString(value);
}

fn writeBooleanOption(out: *Encoder, key: []const u8, value: bool) Allocator.Error!void {
    try out.beginStruct();
    try out.writeString(key);
    try out.beginVariant("b");
    try out.writeBoolean(value);
}

/// Writes one filter as `(sa(us))`, a name and its patterns, each a glob
/// numbered 0 or a MIME type numbered 1.
fn writeFilter(out: *Encoder, filter: *const desktop.Filter) Allocator.Error!void {
    try out.beginStruct();
    try out.writeString(filter.name);
    const patterns = try out.beginArray(.struct_begin);
    for (filter.patterns) |pattern| {
        try out.beginStruct();
        switch (pattern) {
            .glob => |glob| {
                try out.writeInt(u32, 0);
                try out.writeString(glob);
            },
            .mime => |mime| {
                try out.writeInt(u32, 1);
                try out.writeString(mime);
            },
        }
    }
    out.endArray(patterns);
}

/// Why `reply` is no answer, or null when it is a method return. An error
/// that says nothing serves the name, the object or the method reads as
/// `ServiceUnknown`: a portal that has no backend for an interface leaves
/// the interface out.
pub fn errorOf(reply: *const dbus.Message) ?desktop.ServiceError {
    if (reply.kind != .@"error") return null;
    const name = reply.error_name orelse return error.Refused;
    inline for (.{ "ServiceUnknown", "NameHasNoOwner", "UnknownMethod", "UnknownInterface", "UnknownObject" }) |absent| {
        if (std.mem.eql(u8, name, "org.freedesktop.DBus.Error." ++ absent)) return error.ServiceUnknown;
    }
    return error.Refused;
}

pub const ResponseError = Decoder.Error || Allocator.Error;

/// Reads the body of a file dialog's `Response`, `ua{sv}`: the code of how
/// it ended, 0 for success, 1 for cancelled and 2 for any other end, and
/// the results, of which `uris` holds what the user chose. The paths of
/// the URIs are allocated with `gpa`. A success that names no path a
/// program can open, such as a URI of another scheme than `file`, reads as
/// failed.
pub fn readResponse(gpa: Allocator, body: *Decoder) ResponseError!desktop.Answer {
    const code = try body.readInt(u32);
    switch (code) {
        0 => {},
        1 => return .cancelled,
        else => return .failed,
    }
    var paths: std.Io.Writer.Allocating = .init(gpa);
    defer paths.deinit();
    const results = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(results)) {
        try body.beginStruct();
        const key = try body.readString();
        const contents = try body.readVariant();
        if (!std.mem.eql(u8, key, "uris") or !std.mem.eql(u8, contents, "as")) {
            try body.skip(contents);
            continue;
        }
        const uris = try body.beginArray(.string);
        while (body.hasNext(uris)) {
            const text = try body.readString();
            appendPath(&paths.writer, text) catch |err| switch (err) {
                error.WriteFailed => return error.OutOfMemory,
                // The portal says every URI is of `file`. One that is not
                // is left out.
                error.NotAFile => {},
            };
        }
        try body.endArray(uris);
    }
    try body.endArray(results);
    if (paths.written().len == 0) return .failed;
    return .{ .chosen = .{ .bytes = try paths.toOwnedSlice() } };
}

/// Writes the path of a `file` URI with no host, or the host `localhost`,
/// decoded, and a NUL after it.
fn appendPath(w: *std.Io.Writer, text: []const u8) (std.Io.Writer.Error || error{NotAFile})!void {
    const uri = std.Uri.parse(text) catch return error.NotAFile;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "file")) return error.NotAFile;
    if (uri.host) |host| {
        var buffer: [16]u8 = undefined;
        const name = host.toRaw(&buffer) catch return error.NotAFile;
        if (name.len != 0 and !std.mem.eql(u8, name, "localhost")) return error.NotAFile;
    }
    if (uri.path.isEmpty()) return error.NotAFile;
    try uri.path.formatRaw(w);
    try w.writeByte(0);
}

const testing = std.testing;

test errorOf {
    var reply: dbus.Message = .{ .kind = .method_return, .flags = .{}, .serial = 2, .reply_serial = 1, .endian = .little, .body = "" };
    try testing.expectEqual(null, errorOf(&reply));
    reply.kind = .@"error";
    reply.error_name = "org.freedesktop.DBus.Error.ServiceUnknown";
    try testing.expectEqual(error.ServiceUnknown, errorOf(&reply).?);
    reply.error_name = "org.freedesktop.DBus.Error.UnknownMethod";
    try testing.expectEqual(error.ServiceUnknown, errorOf(&reply).?);
    reply.error_name = "org.freedesktop.portal.Error.NotAllowed";
    try testing.expectEqual(error.Refused, errorOf(&reply).?);
}

test "a request's path drops the colon of the sender's name and turns its dots into underscores" {
    var buffer: [max_path_len]u8 = undefined;
    var token_buffer: [max_token_len]u8 = undefined;
    const token = tokenOf(&token_buffer, 7);
    try testing.expectEqualStrings("zui7", token);
    try testing.expectEqualStrings("/org/freedesktop/portal/desktop/request/1_42/zui7", requestPath(&buffer, ":1.42", token));
    try testing.expect(dbus.names.isObjectPath(requestPath(&buffer, ":1.42", token)));
    var rule_buffer: [max_path_len + 128]u8 = undefined;
    try testing.expectStringEndsWith(responseRule(&rule_buffer, ":1.42"), "path_namespace='/org/freedesktop/portal/desktop/request/1_42'");
}

test "a dialog to save writes its title, a suggested name, its filters and a folder" {
    var pair: dbus.testing.Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const connection = &pair.connections[0];
    const patterns = [_]desktop.Filter.Pattern{ .{ .glob = "*.txt" }, .{ .mime = "text/plain" } };
    const filters = [_]desktop.Filter{.{ .name = "Notes", .patterns = &patterns }};
    const request: desktop.Request = .{ .file = .{ .kind = .save, .title = "Save the note", .suggested_name = "note.txt", .filters = &filters, .folder = "/home/me" } };
    _ = try writeCall(connection, &.{ .view = @fromBackingInt(1), .id = .none, .request = request }, "wayland:abc", "zui1");
    const message = try dbus.Message.parse(dbus.Message.finish(&connection.out));
    try testing.expect(message.isCall(file_chooser_interface, "SaveFile"));
    try testing.expectEqualStrings(portal_name, message.destination.?);
    var body = message.decoder();
    try testing.expectEqualStrings("wayland:abc", try body.readString());
    try testing.expectEqualStrings("Save the note", try body.readString());
    var seen: [4][]const u8 = undefined;
    var count: usize = 0;
    const options = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(options)) : (count += 1) {
        try body.beginStruct();
        seen[count] = try body.readString();
        const contents = try body.readVariant();
        if (std.mem.eql(u8, seen[count], "current_name")) try testing.expectEqualStrings("note.txt", try body.readString());
        if (std.mem.eql(u8, seen[count], "filters")) {
            try testing.expectEqualStrings("a(sa(us))", contents);
            const list = try body.beginArray(.struct_begin);
            try body.beginStruct();
            try testing.expectEqualStrings("Notes", try body.readString());
            const each = try body.beginArray(.struct_begin);
            try body.beginStruct();
            try testing.expectEqual(0, try body.readInt(u32));
            try testing.expectEqualStrings("*.txt", try body.readString());
            try body.beginStruct();
            try testing.expectEqual(1, try body.readInt(u32));
            try testing.expectEqualStrings("text/plain", try body.readString());
            try body.endArray(each);
            try body.endArray(list);
        } else if (!std.mem.eql(u8, seen[count], "current_name")) try body.skip(contents);
        if (count == 3) break;
    }
    try testing.expectEqualStrings("handle_token", seen[0]);
    try testing.expectEqualStrings("current_name", seen[1]);
    try testing.expectEqualStrings("filters", seen[2]);
    try testing.expectEqualStrings("current_filter", seen[3]);
}

/// The body of a `Response` with code `code` and the URIs `uris`.
fn response(encoder: *Encoder, code: u32, uris: []const []const u8) !Decoder {
    try encoder.writeInt(u32, code);
    const results = try encoder.beginArray(.dict_entry_begin);
    try encoder.beginStruct();
    try encoder.writeString("current_filter");
    try encoder.beginVariant("(sa(us))");
    try encoder.beginStruct();
    try encoder.writeString("Notes");
    encoder.endArray(try encoder.beginArray(.struct_begin));
    try encoder.beginStruct();
    try encoder.writeString("uris");
    try encoder.beginVariant("as");
    const list = try encoder.beginArray(.string);
    for (uris) |uri| try encoder.writeString(uri);
    encoder.endArray(list);
    encoder.endArray(results);
    return .init(encoder.bytes.items, .little);
}

test "a response of success gives the decoded paths of its file URIs" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    var body = try response(&encoder, 0, &.{ "file:///home/me/a%20note.txt", "file://localhost/tmp/b", "https://example.com/c", "file://elsewhere/d" });
    var answer = try readResponse(testing.allocator, &body);
    try testing.expect(body.isDone());
    var answered: desktop.Answered = .{ .view = @fromBackingInt(1), .id = .none, .answer = answer };
    defer answered.deinit(testing.allocator);
    try testing.expectEqual(.chosen, std.meta.activeTag(answer));
    try testing.expectEqualStrings("/home/me/a note.txt\x00/tmp/b\x00", answer.chosen.bytes);
    answer = undefined;
}

test "a cancelled response, one that ended otherwise, and a success with no file are no paths" {
    for ([_]struct { u32, std.meta.Tag(desktop.Answer) }{ .{ 1, .cancelled }, .{ 2, .failed }, .{ 9, .failed }, .{ 0, .failed } }) |case| {
        var encoder: Encoder = .init(testing.allocator);
        defer encoder.deinit();
        var body = try response(&encoder, case[0], &.{"https://example.com/"});
        try testing.expectEqual(case[1], std.meta.activeTag(try readResponse(testing.allocator, &body)));
    }
}
