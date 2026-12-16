//! A fake XDG desktop portal, which a test serves on a bus that
//! `dbus.testing.Bus` starts and which `fake.zig` serves on a private bus
//! for a proof, so that neither reaches the portal of the desktop it runs
//! on. A namespace for tests, as std/testing.zig is, and the same kind of
//! helper as `dbus.testing.Bus`.
//!
//! It owns `org.freedesktop.portal.Desktop` and answers, on
//! `/org/freedesktop/portal/desktop`:
//!
//! - `Settings.ReadAll` and `ReadOne` with the values of
//!   `org.freedesktop.appearance` it holds, and the text scale of
//!   `org.gnome.desktop.interface` once one is set,
//! - `FileChooser.OpenFile` and `SaveFile` with the path of a request, then
//!   `Request.Response` from that path with the answer it holds,
//! - `OpenURI.OpenURI` the same way, with an answer of success,
//! - `Notification.AddNotification` and `RemoveNotification`, of which it
//!   logs what a person would see, unless `has_notifications` is unset,
//!   as for a portal whose desktop shows none, and `Properties.Get` of the
//!   interface's `version`,
//! - `Inhibit.Inhibit` with the path of a request, which holds until
//!   `Request.Close` on that path, unless `has_inhibit` is unset, as for a
//!   portal whose desktop has no backend for it,
//!
//! A notification's picture it reads in each form that the interface's
//! description gives, `bytes` and, from version 2, a `file-descriptor`
//! whose bytes it reads, and it refuses one as the portal's icon validator
//! does, `/usr/libexec/xdg-desktop-portal-validate-icon --ruleset
//! notification`: one that is not a PNG or a JPEG, not square, more than
//! 512 pixels a side or more than 4 MiB, or, with
//! `is_refusing_pictures`, any. At version 1 it refuses a file descriptor,
//! `category` and `display-hint`, which came with version 2, so that a
//! test sees what zui sends a portal of the first version. It keeps the
//! bytes of the last picture, which `lastPicture` copies.
//!
//! and, on the interface `control_interface`, the calls that a test or a
//! person with `dbus-send` makes to change what it holds: `InvokeAction`
//! with two `s`, the id of a notification and an action, which sends
//! `Notification.ActionInvoked` to the program that showed it, as a click
//! on it does, with an activation token; `SetNotificationVersion` with a
//! `u`, and `RefusePictures` with a `b`; `SetColorScheme`,
//! `SetContrast` and `SetReducedMotion` with a `u`, `SetAccentColor`
//! with three `d`, and `SetTextScale` with a `d`, each of which sends
//! `Settings.SettingChanged`;
//! `SetAnswer` with a `u` and an `as`, the code and the URIs of the next
//! dialogs' answers; and `Quit`, which ends `serve`. It writes a line for
//! each call it answers to `log`, and to `out` when it has one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;

const zui = @import("zui");

const notifications = @import("notifications.zig");
const requests = @import("requests.zig");
const settings = @import("settings.zig");

/// The fake Secret Service, which keeps secrets in memory.
pub const Secrets = @import("FakeSecrets.zig");

/// The interface of the calls that change what the fake portal holds.
pub const control_interface = "dev.zui.FakePortal";

pub const Portal = struct {
    gpa: Allocator,
    io: Io,
    connection: Connection,
    /// The values of `org.freedesktop.appearance` it says. A null one it
    /// leaves out, as a portal that has no such key does.
    color_scheme: u32 = 0,
    contrast: u32 = 0,
    reduced_motion: ?u32 = null,
    accent_color: ?[3]f64 = null,
    /// The `text-scaling-factor` of `org.gnome.desktop.interface` it says,
    /// or null to leave that namespace out, as a portal of another desktop
    /// does.
    text_scale: ?f64 = null,
    /// The code of the next dialogs' answers, 0 for success and 1 for
    /// cancelled, and the URIs a success gives.
    answer_code: u32 = 0,
    answer_uris: std.ArrayList([]u8) = .empty,
    /// Whether it answers `org.freedesktop.portal.Notification`.
    has_notifications: bool = true,
    /// The version of that interface it says it has.
    notification_version: u32 = 2,
    /// Whether it refuses every notification that has a picture.
    is_refusing_pictures: bool = false,
    /// The bytes of the last picture it took, under `lock`.
    picture: std.ArrayList(u8) = .empty,
    /// The notifications that are up, oldest first.
    shown: std.ArrayList(Shown) = .empty,
    /// Whether it answers `org.freedesktop.portal.Inhibit`.
    has_inhibit: bool = true,
    /// The paths of the inhibitions that hold, oldest first, allocated.
    inhibitions: std.ArrayList([]u8) = .empty,
    /// The number in the next activation token.
    next_token: u32 = 1,
    /// Guards `log`, which a test reads while `serve` writes it.
    lock: Io.Mutex = .init,
    /// A line for each call it answered.
    log: std.ArrayList(u8) = .empty,
    /// Where it also writes each line, as the program does, after
    /// `prefix`.
    out: ?*Io.Writer = null,
    prefix: []const u8 = "",

    /// A notification that is up.
    const Shown = struct {
        /// Its id, allocated.
        id: []u8,
        /// The unique name of the program that showed it, allocated.
        sender: []u8,
    };

    pub const ConnectError = error{NameTaken} || Connection.ConnectError || Connection.CallError;

    /// Connects to the bus at `address` and takes the portal's name.
    pub fn connect(gpa: Allocator, io: Io, address: []const u8) ConnectError!Portal {
        var connection: Connection = try .connectOptions(gpa, io, address, .{ .is_passing_fds = true });
        errdefer connection.deinit();
        try connection.hello();
        const serial = try connection.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "RequestName", "su");
        try connection.out.writeString(requests.portal_name);
        // DBUS_NAME_FLAG_DO_NOT_QUEUE.
        try connection.out.writeInt(u32, 4);
        try connection.send();
        const reply = try connection.waitReply(serial, Connection.Refuse{});
        if (reply.kind != .method_return or !std.mem.eql(u8, reply.signature, "u")) return error.BadReply;
        var body = reply.decoder();
        // DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER.
        const owner = body.readInt(u32) catch return error.BadReply;
        if (owner != 1) return error.NameTaken;
        return .{ .gpa = gpa, .io = io, .connection = connection };
    }

    pub fn deinit(portal: *Portal) void {
        for (portal.answer_uris.items) |uri| portal.gpa.free(uri);
        portal.answer_uris.deinit(portal.gpa);
        for (portal.shown.items) |shown| {
            portal.gpa.free(shown.id);
            portal.gpa.free(shown.sender);
        }
        portal.shown.deinit(portal.gpa);
        portal.picture.deinit(portal.gpa);
        for (portal.inhibitions.items) |path| portal.gpa.free(path);
        portal.inhibitions.deinit(portal.gpa);
        portal.log.deinit(portal.gpa);
        portal.connection.deinit();
        portal.* = undefined;
    }

    /// Answers calls until `Quit` or until the bus closes the connection.
    pub fn serve(portal: *Portal) !void {
        while (true) {
            const message = portal.connection.receive() catch |err| switch (err) {
                error.EndOfStream => return,
                else => |e| return e,
            };
            if (message.kind != .method_call) continue;
            if (message.isCall(control_interface, "Quit")) {
                try portal.replyEmpty(&message);
                return;
            }
            portal.answer(&message) catch |err| switch (err) {
                error.EndOfMessage, error.InvalidValue => try portal.connection.sendError(&message, "org.freedesktop.DBus.Error.InvalidArgs", "the fake portal cannot read these values"),
                else => |e| return e,
            };
        }
    }

    /// Makes `code` the code of the next dialogs' answers, and `uris` what a
    /// success gives.
    pub fn setAnswer(portal: *Portal, code: u32, uris: []const []const u8) Allocator.Error!void {
        for (portal.answer_uris.items) |uri| portal.gpa.free(uri);
        portal.answer_uris.clearRetainingCapacity();
        try portal.answer_uris.ensureTotalCapacity(portal.gpa, uris.len);
        for (uris) |uri| portal.answer_uris.appendAssumeCapacity(try portal.gpa.dupe(u8, uri));
        portal.answer_code = code;
    }

    /// A copy of the bytes of the last picture it took, which `gpa`
    /// allocated.
    pub fn lastPicture(portal: *Portal, gpa: Allocator) Allocator.Error![]u8 {
        portal.lock.lockUncancelable(portal.io);
        defer portal.lock.unlock(portal.io);
        return gpa.dupe(u8, portal.picture.items);
    }

    /// A copy of what it logged so far, which `gpa` allocated.
    pub fn logged(portal: *Portal, gpa: Allocator) Allocator.Error![]u8 {
        portal.lock.lockUncancelable(portal.io);
        defer portal.lock.unlock(portal.io);
        return gpa.dupe(u8, portal.log.items);
    }

    /// Logs a line.
    pub fn note(portal: *Portal, comptime format: []const u8, args: anytype) !void {
        {
            portal.lock.lockUncancelable(portal.io);
            defer portal.lock.unlock(portal.io);
            try portal.log.print(portal.gpa, format ++ "\n", args);
        }
        if (portal.out) |out| {
            try out.writeAll(portal.prefix);
            try out.print(format ++ "\n", args);
            try out.flush();
        }
    }

    fn replyEmpty(portal: *Portal, call: *const Message) !void {
        try portal.connection.beginReply(call, "");
        try portal.connection.send();
    }

    fn answer(portal: *Portal, call: *const Message) !void {
        const connection = &portal.connection;
        if (call.isCall(settings.interface, "ReadAll")) {
            try connection.beginReply(call, "a{sa{sv}}");
            const namespaces = try connection.out.beginArray(.dict_entry_begin);
            try connection.out.beginStruct();
            try connection.out.writeString(settings.namespace);
            try portal.writeAppearance();
            if (portal.text_scale) |scale| {
                try connection.out.beginStruct();
                try connection.out.writeString(settings.interface_namespace);
                const keys = try connection.out.beginArray(.dict_entry_begin);
                try connection.out.beginStruct();
                try connection.out.writeString("text-scaling-factor");
                try connection.out.beginVariant("d");
                try connection.out.writeDouble(scale);
                connection.out.endArray(keys);
            }
            connection.out.endArray(namespaces);
            try connection.send();
            try portal.note("ReadAll", .{});
        } else if (call.isCall(settings.interface, "ReadOne")) {
            var body = call.decoder();
            const name = try body.readString();
            const key = try body.readString();
            if (!std.mem.eql(u8, name, settings.namespace) or !try portal.writeValueReply(call, key)) {
                try connection.sendError(call, "org.freedesktop.portal.Error.NotFound", "no such setting");
            }
        } else if (call.isCall(requests.file_chooser_interface, "OpenFile") or call.isCall(requests.file_chooser_interface, "SaveFile")) {
            try portal.answerDialog(call);
        } else if (call.isCall(requests.open_uri_interface, "OpenURI")) {
            var body = call.decoder();
            const parent = try body.readString();
            const uri = try body.readString();
            const token = try readToken(&body);
            try portal.respond(call, token, 0, false);
            try portal.note("OpenURI {s} parent='{s}'", .{ uri, parent });
        } else if (portal.has_inhibit and call.isCall(requests.inhibit_interface, "Inhibit")) {
            var body = call.decoder();
            const parent = try body.readString();
            const flags = try body.readInt(u32);
            var token: []const u8 = "";
            var reason: []const u8 = "";
            const options = try body.beginArray(.dict_entry_begin);
            while (body.hasNext(options)) {
                try body.beginStruct();
                const key = try body.readString();
                const contents = try body.readVariant();
                if (!std.mem.eql(u8, contents, "s")) {
                    try body.skip(contents);
                } else if (std.mem.eql(u8, key, "handle_token")) {
                    token = try body.readString();
                } else if (std.mem.eql(u8, key, "reason")) {
                    reason = try body.readString();
                } else _ = try body.readString();
            }
            try body.endArray(options);
            var path_buffer: [requests.max_path_len]u8 = undefined;
            const path = requests.requestPath(&path_buffer, call.sender.?, token);
            try portal.inhibitions.ensureUnusedCapacity(portal.gpa, 1);
            portal.inhibitions.appendAssumeCapacity(try portal.gpa.dupe(u8, path));
            try connection.beginReply(call, "o");
            try connection.out.writeObjectPath(path);
            try connection.send();
            try portal.note("Inhibit parent='{s}' flags={d} reason='{s}' held {d}", .{ parent, flags, reason, portal.inhibitions.items.len });
        } else if (call.isCall(requests.request_interface, "Close") and portal.inhibitionAt(call.path.?) != null) {
            const path = portal.inhibitions.orderedRemove(portal.inhibitionAt(call.path.?).?);
            portal.gpa.free(path);
            if (!call.flags.no_reply_expected) try portal.replyEmpty(call);
            try portal.note("Close inhibition, held {d}", .{portal.inhibitions.items.len});
        } else if (portal.has_notifications and call.isCall(notifications.interface, "AddNotification")) {
            try portal.addNotification(call);
        } else if (portal.has_notifications and call.isCall(notifications.properties_interface, "Get")) {
            var body = call.decoder();
            const name = try body.readString();
            const property = try body.readString();
            if (!std.mem.eql(u8, name, notifications.interface) or !std.mem.eql(u8, property, "version")) {
                return connection.sendError(call, "org.freedesktop.DBus.Error.InvalidArgs", "no such property");
            }
            try connection.beginReply(call, "v");
            try connection.out.beginVariant("u");
            try connection.out.writeInt(u32, portal.notification_version);
            try connection.send();
            try portal.note("Get version {d}", .{portal.notification_version});
        } else if (portal.has_notifications and call.isCall(notifications.interface, "RemoveNotification")) {
            var body = call.decoder();
            const id = try body.readString();
            const index = portal.shownAt(id, call.sender.?);
            if (index) |at| {
                const shown = portal.shown.orderedRemove(at);
                portal.gpa.free(shown.id);
                portal.gpa.free(shown.sender);
            }
            if (!call.flags.no_reply_expected) try portal.replyEmpty(call);
            try portal.note("RemoveNotification {s}{s}", .{ id, if (index == null) " unknown" else "" });
        } else if (call.isCall(control_interface, "InvokeAction")) {
            var body = call.decoder();
            const id = try body.readString();
            const action = try body.readString();
            const sender = for (portal.shown.items) |shown| {
                if (std.mem.eql(u8, shown.id, id)) break shown.sender;
            } else return connection.sendError(call, "org.freedesktop.portal.Error.NotFound", "no such notification is up");
            var token_buffer: [32]u8 = undefined;
            const token = try std.mem.print(&token_buffer, "fake-token-{d}", .{portal.next_token});
            portal.next_token += 1;
            // To the program alone, as the portal sends it.
            _ = try connection.begin(.{
                .kind = .signal,
                .serial = undefined,
                .destination = sender,
                .path = requests.portal_path,
                .interface = notifications.interface,
                .member = "ActionInvoked",
                .signature = "ssav",
            });
            try connection.out.writeString(id);
            try connection.out.writeString(action);
            const parameters = try connection.out.beginArray(.variant);
            try connection.out.beginVariant("a{sv}");
            const data = try connection.out.beginArray(.dict_entry_begin);
            try connection.out.beginStruct();
            try connection.out.writeString("activation-token");
            try connection.out.beginVariant("s");
            try connection.out.writeString(token);
            connection.out.endArray(data);
            connection.out.endArray(parameters);
            try connection.send();
            try portal.note("ActionInvoked {s} {s} {s}", .{ id, action, token });
            try portal.replyEmpty(call);
        } else if (call.isCall(control_interface, "SetNotificationVersion")) {
            portal.notification_version = try readUint(call);
            try portal.replyEmpty(call);
        } else if (call.isCall(control_interface, "RefusePictures")) {
            var body = call.decoder();
            portal.is_refusing_pictures = try body.readBoolean();
            try portal.replyEmpty(call);
        } else if (call.isCall(control_interface, "SetColorScheme")) {
            portal.color_scheme = try readUint(call);
            try portal.replyEmpty(call);
            try portal.sendChanged("color-scheme");
        } else if (call.isCall(control_interface, "SetContrast")) {
            portal.contrast = try readUint(call);
            try portal.replyEmpty(call);
            try portal.sendChanged("contrast");
        } else if (call.isCall(control_interface, "SetReducedMotion")) {
            portal.reduced_motion = try readUint(call);
            try portal.replyEmpty(call);
            try portal.sendChanged("reduced-motion");
        } else if (call.isCall(control_interface, "SetAccentColor")) {
            var body = call.decoder();
            var channels: [3]f64 = undefined;
            for (&channels) |*channel| channel.* = try body.readDouble();
            portal.accent_color = channels;
            try portal.replyEmpty(call);
            try portal.sendChanged("accent-color");
        } else if (call.isCall(control_interface, "SetTextScale")) {
            var body = call.decoder();
            const scale = try body.readDouble();
            portal.text_scale = scale;
            try portal.replyEmpty(call);
            try portal.connection.beginSignal(requests.portal_path, settings.interface, "SettingChanged", "ssv");
            try portal.connection.out.writeString(settings.interface_namespace);
            try portal.connection.out.writeString("text-scaling-factor");
            try portal.connection.out.beginVariant("d");
            try portal.connection.out.writeDouble(scale);
            try portal.connection.send();
            try portal.note("SettingChanged text-scaling-factor", .{});
        } else if (call.isCall(control_interface, "SetAnswer")) {
            var body = call.decoder();
            const code = try body.readInt(u32);
            var uris: [8][]const u8 = undefined;
            var count: usize = 0;
            const list = try body.beginArray(.string);
            while (body.hasNext(list) and count < uris.len) : (count += 1) uris[count] = try body.readString();
            try body.endArray(list);
            try portal.setAnswer(code, uris[0..count]);
            try portal.replyEmpty(call);
        } else {
            try Connection.Refuse.handle(.{}, connection, call);
        }
    }

    /// The place in `inhibitions` of the inhibition whose request is at
    /// `path`.
    fn inhibitionAt(portal: *const Portal, path: []const u8) ?usize {
        for (portal.inhibitions.items, 0..) |held, index| {
            if (std.mem.eql(u8, held, path)) return index;
        }
        return null;
    }

    /// The place in `shown` of the notification `id` of `sender`.
    fn shownAt(portal: *const Portal, id: []const u8, sender: []const u8) ?usize {
        for (portal.shown.items, 0..) |shown, index| {
            if (std.mem.eql(u8, shown.id, id) and std.mem.eql(u8, shown.sender, sender)) return index;
        }
        return null;
    }

    /// Takes a notification, and logs what a person would see of it and
    /// whether it replaces one that is up, or why it refuses it.
    fn addNotification(portal: *Portal, call: *const Message) !void {
        const gpa = portal.gpa;
        var body = call.decoder();
        const id = try body.readString();
        var details: Io.Writer.Allocating = .init(gpa);
        defer details.deinit();
        var picture: std.ArrayList(u8) = .empty;
        defer picture.deinit(gpa);
        // Why it refuses the notification, as the portal says in its error.
        var refusal: ?[]const u8 = null;
        const is_first_version = portal.notification_version < notifications.first_version_with_fds;
        const entries = try body.beginArray(.dict_entry_begin);
        while (body.hasNext(entries)) {
            try body.beginStruct();
            const key = try body.readString();
            const contents = try body.readVariant();
            if (is_first_version and (std.mem.eql(u8, key, "category") or std.mem.eql(u8, key, "display-hint"))) {
                refusal = refusal orelse "a key of version 2";
                try body.skip(contents);
            } else if (std.mem.eql(u8, contents, "s")) {
                try details.writer.print(" {s}='{s}'", .{ key, try body.readString() });
            } else if (std.mem.eql(u8, key, "icon") and std.mem.eql(u8, contents, "(sv)")) {
                try body.beginStruct();
                const kind = try body.readString();
                const held = try body.readVariant();
                if (std.mem.eql(u8, kind, "themed") and std.mem.eql(u8, held, "as")) {
                    const names = try body.beginArray(.string);
                    while (body.hasNext(names)) try details.writer.print(" icon={s}", .{try body.readString()});
                    try body.endArray(names);
                } else if (std.mem.eql(u8, kind, "bytes") and std.mem.eql(u8, held, "ay")) {
                    try picture.appendSlice(gpa, try body.readBytes());
                    try details.writer.writeAll(" icon=bytes:");
                    refusal = refusal orelse try portal.checkPicture(picture.items, &details.writer);
                } else if (std.mem.eql(u8, kind, "file-descriptor") and std.mem.eql(u8, held, "h")) {
                    const index = try body.readInt(u32);
                    try details.writer.writeAll(" icon=file-descriptor:");
                    if (is_first_version) {
                        try details.writer.writeAll("unread");
                        refusal = refusal orelse "invalid icon: a file descriptor came with version 2";
                    } else if (index >= call.fds.len) {
                        try details.writer.writeAll("missing");
                        refusal = refusal orelse "invalid icon: no file descriptor came with the call";
                    } else {
                        const sealed = try readFile(gpa, portal.io, call.fds[index], &picture);
                        try details.writer.writeAll(if (sealed) "sealed," else "unsealed,");
                        refusal = refusal orelse try portal.checkPicture(picture.items, &details.writer);
                    }
                } else return error.InvalidValue;
            } else if (std.mem.eql(u8, key, "display-hint") and std.mem.eql(u8, contents, "as")) {
                try details.writer.writeAll(" display-hint=");
                const hints = try body.beginArray(.string);
                while (body.hasNext(hints)) try details.writer.print("{s},", .{try body.readString()});
                try body.endArray(hints);
            } else if (std.mem.eql(u8, key, "buttons") and std.mem.eql(u8, contents, "aa{sv}")) {
                try details.writer.writeAll(" buttons=");
                const buttons = try body.beginArray(.array);
                while (body.hasNext(buttons)) {
                    const fields = try body.beginArray(.dict_entry_begin);
                    while (body.hasNext(fields)) {
                        try body.beginStruct();
                        const field = try body.readString();
                        if (!std.mem.eql(u8, try body.readVariant(), "s")) return error.InvalidValue;
                        const value = try body.readString();
                        try details.writer.print("{s}{s}", .{ value, if (std.mem.eql(u8, field, "label")) ":" else "," });
                    }
                    try body.endArray(fields);
                }
                try body.endArray(buttons);
            } else {
                try body.skip(contents);
            }
        }
        try body.endArray(entries);
        if (picture.items.len != 0) {
            if (portal.is_refusing_pictures) refusal = refusal orelse "invalid icon: this portal takes no picture";
            portal.lock.lockUncancelable(portal.io);
            defer portal.lock.unlock(portal.io);
            portal.picture.clearRetainingCapacity();
            try portal.picture.appendSlice(gpa, picture.items);
        }
        if (refusal) |reason| {
            try portal.connection.sendError(call, "org.freedesktop.portal.Error.InvalidArgument", reason);
            return portal.note("AddNotification {s} refused: {s}:{s}", .{ id, reason, details.written() });
        }
        const is_replacing = portal.shownAt(id, call.sender.?) != null;
        if (!is_replacing) {
            try portal.shown.ensureUnusedCapacity(gpa, 1);
            const id_copy = try gpa.dupe(u8, id);
            errdefer gpa.free(id_copy);
            portal.shown.appendAssumeCapacity(.{ .id = id_copy, .sender = try gpa.dupe(u8, call.sender.?) });
        }
        if (!call.flags.no_reply_expected) try portal.replyEmpty(call);
        try portal.note("AddNotification {s}{s}{s}", .{ id, if (is_replacing) " replaced" else "", details.written() });
    }

    /// Writes what `bytes`, a picture, is to `details`, and returns why the
    /// portal refuses it, or null when it takes it, as its icon validator
    /// judges a notification's icon.
    fn checkPicture(portal: *Portal, bytes: []const u8, details: *Io.Writer) !?[]const u8 {
        const format: []const u8 = if (std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n"))
            "png"
        else if (std.mem.startsWith(u8, bytes, "\xff\xd8\xff"))
            "jpeg"
        else
            "other";
        var decoded = zui.image.decode(portal.gpa, bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported, error.InvalidData => {
                try details.print("{s},unreadable,{d} bytes", .{ format, bytes.len });
                return "invalid icon: unreadable";
            },
        };
        defer decoded.deinit(portal.gpa);
        try details.print("{s},{d}x{d},{d} bytes", .{ format, decoded.width, decoded.height, bytes.len });
        if (std.mem.eql(u8, format, "other")) return "invalid icon: neither a PNG nor a JPEG";
        if (decoded.width != decoded.height) return "invalid icon: not square";
        if (decoded.width > max_picture_side) return "invalid icon: larger than 512 a side";
        if (bytes.len > max_picture_len) return "invalid icon: larger than 4 MiB";
        return null;
    }

    /// Writes the appearance namespace's keys, an `a{sv}`.
    fn writeAppearance(portal: *Portal) !void {
        const out = &portal.connection.out;
        const keys = try out.beginArray(.dict_entry_begin);
        for ([_][]const u8{ "color-scheme", "contrast", "reduced-motion", "accent-color" }) |key| {
            if (!portal.has(key)) continue;
            try out.beginStruct();
            try out.writeString(key);
            try portal.writeValue(key);
        }
        out.endArray(keys);
    }

    fn has(portal: *const Portal, key: []const u8) bool {
        if (std.mem.eql(u8, key, "reduced-motion")) return portal.reduced_motion != null;
        if (std.mem.eql(u8, key, "accent-color")) return portal.accent_color != null;
        return std.mem.eql(u8, key, "color-scheme") or std.mem.eql(u8, key, "contrast");
    }

    /// Writes the value of `key` as a variant.
    fn writeValue(portal: *Portal, key: []const u8) !void {
        const out = &portal.connection.out;
        if (std.mem.eql(u8, key, "accent-color")) {
            try out.beginVariant("(ddd)");
            try out.beginStruct();
            for (portal.accent_color.?) |channel| try out.writeDouble(channel);
            return;
        }
        try out.beginVariant("u");
        const value = if (std.mem.eql(u8, key, "color-scheme"))
            portal.color_scheme
        else if (std.mem.eql(u8, key, "contrast"))
            portal.contrast
        else
            portal.reduced_motion.?;
        try out.writeInt(u32, value);
    }

    fn writeValueReply(portal: *Portal, call: *const Message, key: []const u8) !bool {
        if (!portal.has(key)) return false;
        try portal.connection.beginReply(call, "v");
        try portal.writeValue(key);
        try portal.connection.send();
        return true;
    }

    fn sendChanged(portal: *Portal, key: []const u8) !void {
        try portal.connection.beginSignal(requests.portal_path, settings.interface, "SettingChanged", "ssv");
        try portal.connection.out.writeString(settings.namespace);
        try portal.connection.out.writeString(key);
        try portal.writeValue(key);
        try portal.connection.send();
        try portal.note("SettingChanged {s}", .{key});
    }

    fn answerDialog(portal: *Portal, call: *const Message) !void {
        var body = call.decoder();
        const parent = try body.readString();
        const title = try body.readString();
        var token: []const u8 = "";
        var details: Io.Writer.Allocating = .init(portal.gpa);
        defer details.deinit();
        const options = try body.beginArray(.dict_entry_begin);
        while (body.hasNext(options)) {
            try body.beginStruct();
            const key = try body.readString();
            const contents = try body.readVariant();
            if (std.mem.eql(u8, key, "handle_token") and std.mem.eql(u8, contents, "s")) {
                token = try body.readString();
            } else if (std.mem.eql(u8, contents, "s")) {
                try details.writer.print(" {s}='{s}'", .{ key, try body.readString() });
            } else if (std.mem.eql(u8, contents, "b")) {
                try details.writer.print(" {s}={}", .{ key, try body.readBoolean() });
            } else if (std.mem.eql(u8, key, "filters") and std.mem.eql(u8, contents, "a(sa(us))")) {
                try details.writer.writeAll(" filters=");
                const filters = try body.beginArray(.struct_begin);
                while (body.hasNext(filters)) {
                    try body.beginStruct();
                    try details.writer.print("{s}:", .{try body.readString()});
                    const patterns = try body.beginArray(.struct_begin);
                    while (body.hasNext(patterns)) {
                        try body.beginStruct();
                        const kind = try body.readInt(u32);
                        try details.writer.print("{s}{s},", .{ if (kind == 1) "mime " else "", try body.readString() });
                    }
                    try body.endArray(patterns);
                }
                try body.endArray(filters);
            } else {
                try body.skip(contents);
            }
        }
        try body.endArray(options);
        try portal.respond(call, token, portal.answer_code, true);
        try portal.note("{s} parent='{s}' title='{s}'{s}", .{ call.member.?, parent, title, details.written() });
    }

    /// Replies with the path of the call's request, then sends `Response`
    /// from it with `code`, and with the URIs it holds when `has_uris`.
    fn respond(portal: *Portal, call: *const Message, token: []const u8, code: u32, has_uris: bool) !void {
        const connection = &portal.connection;
        var path_buffer: [requests.max_path_len]u8 = undefined;
        const path = requests.requestPath(&path_buffer, call.sender.?, token);
        try connection.beginReply(call, "o");
        try connection.out.writeObjectPath(path);
        try connection.send();
        try connection.beginSignal(path, requests.request_interface, "Response", "ua{sv}");
        try connection.out.writeInt(u32, code);
        const results = try connection.out.beginArray(.dict_entry_begin);
        if (has_uris and code == 0) {
            try connection.out.beginStruct();
            try connection.out.writeString("uris");
            try connection.out.beginVariant("as");
            const uris = try connection.out.beginArray(.string);
            for (portal.answer_uris.items) |uri| try connection.out.writeString(uri);
            connection.out.endArray(uris);
        }
        connection.out.endArray(results);
        try connection.send();
    }
};

/// The longest side of a picture that the portal's icon validator takes, and
/// the most bytes, which it said when it refused larger ones on this
/// machine's xdg-desktop-portal 1.20.4.
const max_picture_side = 512;
const max_picture_len = 4 * 1024 * 1024;

/// Reads the whole file `fd` into `bytes`, and returns whether it is sealed
/// against writing, growing and shrinking, as zui seals a picture.
fn readFile(gpa: Allocator, io: Io, fd: std.os.linux.fd_t, bytes: *std.ArrayList(u8)) !bool {
    const linux = std.os.linux;
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    const len = try file.length(io);
    if (len > max_picture_len + 1) return error.InvalidValue;
    try bytes.resize(gpa, @intCast(len));
    if (try file.readPositionalAll(io, bytes.items, 0) != len) return error.InvalidValue;
    const seals = linux.fcntl(fd, linux.F.GET_SEALS, 0);
    if (linux.errno(seals) != .SUCCESS) return false;
    const needed = linux.F.SEAL_SHRINK | linux.F.SEAL_GROW | linux.F.SEAL_WRITE;
    return (seals & needed) == needed;
}

fn readUint(call: *const Message) !u32 {
    var body = call.decoder();
    return body.readInt(u32);
}

/// Reads the options of a call, `a{sv}`, for the handle token.
fn readToken(body: *dbus.Decoder) ![]const u8 {
    var token: []const u8 = "";
    const options = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(options)) {
        try body.beginStruct();
        const key = try body.readString();
        const contents = try body.readVariant();
        if (std.mem.eql(u8, key, "handle_token") and std.mem.eql(u8, contents, "s")) {
            token = try body.readString();
        } else {
            try body.skip(contents);
        }
    }
    try body.endArray(options);
    return token;
}

/// What a test calls on the fake portal, over a connection of its own, as
/// a person does with `dbus-send`.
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

    fn call(control: *Control, member: []const u8, signature: []const u8) !u32 {
        return control.connection.beginCall(requests.portal_name, requests.portal_path, control_interface, member, signature);
    }

    fn finish(control: *Control, serial: u32) !void {
        try control.connection.send();
        const reply = try control.connection.waitReply(serial, Connection.Refuse{});
        if (reply.kind != .method_return) return error.BadReply;
    }

    /// Sets a key of `u`: `SetColorScheme`, `SetContrast` or
    /// `SetReducedMotion`.
    pub fn setUint(control: *Control, member: []const u8, value: u32) !void {
        const serial = try control.call(member, "u");
        try control.connection.out.writeInt(u32, value);
        try control.finish(serial);
    }

    pub fn setAccentColor(control: *Control, channels: [3]f64) !void {
        const serial = try control.call("SetAccentColor", "ddd");
        for (channels) |channel| try control.connection.out.writeDouble(channel);
        try control.finish(serial);
    }

    pub fn setAnswer(control: *Control, code: u32, uris: []const []const u8) !void {
        const serial = try control.call("SetAnswer", "uas");
        try control.connection.out.writeInt(u32, code);
        const list = try control.connection.out.beginArray(.string);
        for (uris) |uri| try control.connection.out.writeString(uri);
        control.connection.out.endArray(list);
        try control.finish(serial);
    }

    /// Acts on the notification `id` as a person does: `action` is its
    /// default action, or that of one of its buttons.
    pub fn invokeAction(control: *Control, id: []const u8, action: []const u8) !void {
        const serial = try control.call("InvokeAction", "ss");
        try control.connection.out.writeString(id);
        try control.connection.out.writeString(action);
        try control.finish(serial);
    }

    /// Makes the portal refuse every picture, or take each that its
    /// validator would.
    pub fn refusePictures(control: *Control, is_refusing: bool) !void {
        const serial = try control.call("RefusePictures", "b");
        try control.connection.out.writeBoolean(is_refusing);
        try control.finish(serial);
    }

    pub fn quit(control: *Control) !void {
        try control.finish(try control.call("Quit", ""));
    }
};
