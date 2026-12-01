//! The provider against real buses, which the test starts: one in the place
//! of the session bus and one in the place of the accessibility bus. The
//! test plays the launcher on the first, the registry and a screen reader on
//! the second, and the window that hands the provider its tree, in the order
//! the provider calls them. The build runs it with `zig build test-atspi`,
//! since it needs `dbus-daemon`.

const std = @import("std");
const testing = std.testing;
const io = testing.io;
const gpa = testing.allocator;

const atspi = @import("atspi");
const accessibility = zui.accessibility;
const Application = atspi.Application;
const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;
const zui = @import("zui");

const status_path = "/org/a11y/bus";
const properties_interface = "org.freedesktop.DBus.Properties";

fn id(n: u64) accessibility.Id {
    return @fromBackingInt(n);
}

const counter_nodes = [_]accessibility.Node{
    .{ .id = accessibility.window_id, .role = .window, .bounds = .{ .w = 320, .h = 120 }, .origin = .{}, .children = &.{ id(2), id(3) } },
    .{ .id = id(2), .role = .label, .name = "Clicked 0 times", .bounds = .{ .x = 16, .y = 16, .w = 288, .h = 24 } },
    .{ .id = id(3), .role = .button, .name = "Increment", .bounds = .{ .x = 16, .y = 56, .w = 120, .h = 44 }, .states = .initOne(.focusable), .actions = .initMany(&.{ .click, .focus }) },
};

/// The window's side of the wake queue: it counts the posts.
const Window = struct {
    wake: zui.input.Wake = .init(notify),
    posts: std.atomic.Value(u32) = .init(0),

    fn notify(wake: *zui.input.Wake, _: std.Io) void {
        const window: *Window = @fieldParentPtr("wake", wake);
        _ = window.posts.fetchAdd(1, .monotonic);
    }
};

/// Polls `condition` until it holds, for at most five seconds.
fn waitUntil(context: anytype, comptime condition: fn (@TypeOf(context)) bool) !void {
    var waited: u32 = 0;
    while (!condition(context)) : (waited += 5) {
        if (waited >= 5000) return error.TimedOut;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
}

fn isActive(provider: *atspi.Provider) bool {
    return provider.isActive();
}

fn isInactive(provider: *atspi.Provider) bool {
    return !provider.isActive();
}

fn hasRequest(provider: *atspi.Provider) bool {
    return provider.hasRequest();
}

/// Waits for the next method call, past the signals the bus sends.
fn receiveCall(connection: *Connection) !Message {
    while (true) {
        const message = try connection.receive();
        if (message.kind == .method_call) return message;
    }
}

/// Calls a method and returns its reply, which must not be an error.
fn call(connection: *Connection, serial: u32) !Message {
    try connection.send();
    const reply = try connection.waitReply(serial, Connection.Refuse{});
    if (reply.kind != .method_return) {
        std.debug.print("error reply {s}\n", .{reply.error_name.?});
        return error.ErrorReply;
    }
    return reply;
}

fn requestName(connection: *Connection, name: []const u8) !void {
    const serial = try connection.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "RequestName", "su");
    try connection.out.writeString(name);
    try connection.out.writeInt(u32, 0);
    var body = (try call(connection, serial)).decoder();
    // DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER.
    try testing.expectEqual(1, try body.readInt(u32));
}

/// How many connections the bus has besides itself.
fn countUniqueNames(connection: *Connection) !usize {
    const serial = try connection.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "ListNames", "");
    var body = (try call(connection, serial)).decoder();
    const array = try body.beginArray(.string);
    var count: usize = 0;
    while (body.hasNext(array)) {
        if ((try body.readString())[0] == ':') count += 1;
    }
    return count;
}

fn sendStatus(launcher: *Connection, enabled: bool) !void {
    try launcher.beginSignal(status_path, properties_interface, "PropertiesChanged", "sa{sv}as");
    try launcher.out.writeString("org.a11y.Status");
    const changed = try launcher.out.beginArray(.dict_entry_begin);
    try launcher.out.beginStruct();
    try launcher.out.writeString("IsEnabled");
    try launcher.out.beginVariant("b");
    try launcher.out.writeBoolean(enabled);
    launcher.out.endArray(changed);
    launcher.out.endArray(try launcher.out.beginArray(.string));
    try launcher.send();
}

test "a reader finds the window, the label and the button, clicks, and hears the label change" {
    var session: dbus.testing.Bus = try .start(io, .abstract);
    defer session.stop(io);
    var a11y: dbus.testing.Bus = try .start(io, .abstract);
    defer a11y.stop(io);

    var launcher: Connection = try .connect(gpa, io, session.address());
    defer launcher.deinit();
    try launcher.hello();
    try requestName(&launcher, "org.a11y.Bus");
    var registry: Connection = try .connect(gpa, io, a11y.address());
    defer registry.deinit();
    try registry.hello();
    try requestName(&registry, "org.a11y.atspi.Registry");
    var reader: Connection = try .connect(gpa, io, a11y.address());
    defer reader.deinit();
    try reader.hello();
    try reader.addMatch("type='signal',interface='org.a11y.atspi.Event.Object'");

    var window: Window = .{};
    var provider: atspi.Provider = try .initWith(gpa, io, &window.wake, .{ .session_bus_address = session.address(), .name = "counter" });
    defer provider.deinit();

    // The provider reads the status, which says that no tool listens.
    {
        const get_all = try receiveCall(&launcher);
        try testing.expect(get_all.isCall(properties_interface, "GetAll"));
        try launcher.beginReply(&get_all, "a{sv}");
        const status = try launcher.out.beginArray(.dict_entry_begin);
        try launcher.out.beginStruct();
        try launcher.out.writeString("IsEnabled");
        try launcher.out.beginVariant("b");
        try launcher.out.writeBoolean(false);
        launcher.out.endArray(status);
        try launcher.send();
    }
    // While no tool listens, the provider is not on the accessibility bus.
    try io.sleep(.fromMilliseconds(50), .awake);
    try testing.expect(!provider.isActive());
    try testing.expectEqual(2, try countUniqueNames(&reader));

    // A tool starts listening. The provider asks for the bus and embeds.
    try sendStatus(&launcher, true);
    {
        const get_address = try receiveCall(&launcher);
        try testing.expect(get_address.isCall("org.a11y.Bus", "GetAddress"));
        try launcher.beginReply(&get_address, "s");
        try launcher.out.writeString(a11y.address());
        try launcher.send();
    }
    // The provider tells the window that a tool listens before it embeds,
    // and the window sends its whole tree.
    try waitUntil(&provider, isActive);
    try testing.expect(window.posts.load(.monotonic) >= 1);
    try provider.update(&.{ .nodes = &counter_nodes, .focus = id(3) });

    var provider_name_buffer: [64]u8 = undefined;
    const provider_name = embed: {
        const embed = try receiveCall(&registry);
        try testing.expect(embed.isCall("org.a11y.atspi.Socket", "Embed"));
        const serial = embed.serial;
        const name = provider_name_buffer[0..embed.sender.?.len];
        @memcpy(name, embed.sender.?);
        var plug = embed.decoder();
        try plug.beginStruct();
        try testing.expectEqualStrings(name, try plug.readString());
        try testing.expectEqualStrings(Application.root_path, try plug.readObjectPath());

        // As at-spi2-registryd does, the registry sets the id before it
        // answers, and the provider answers that while it waits.
        const set = try registry.beginCall(name, Application.root_path, properties_interface, "Set", "ssv");
        try registry.out.writeString(Application.application_interface);
        try registry.out.writeString("Id");
        try registry.out.beginVariant("i");
        try registry.out.writeInt(i32, 7);
        _ = try call(&registry, set);

        _ = try registry.begin(.{ .kind = .method_return, .serial = undefined, .reply_serial = serial, .destination = name, .signature = "(so)" });
        try registry.out.beginStruct();
        try registry.out.writeString(registry.uniqueName());
        try registry.out.writeObjectPath(Application.root_path);
        try registry.send();
        break :embed name;
    };
    {
        const asked = try receiveCall(&registry);
        try testing.expect(asked.isCall("org.a11y.atspi.Registry", "GetRegisteredEvents"));
        try registry.beginReply(&asked, "a(ss)");
        const list = try registry.out.beginArray(.struct_begin);
        // The registry spells the events as at-spi2-registryd 2.58 does.
        for ([_][]const u8{"Object:ChildrenChanged:Add"}) |event| {
            try registry.out.beginStruct();
            try registry.out.writeString(reader.uniqueName());
            try registry.out.writeString(event);
        }
        registry.out.endArray(list);
        try registry.send();
    }

    // The application's child is the window, with the label and the button.
    var path_buffer: [64]u8 = undefined;
    var serial = try reader.beginCall(provider_name, Application.root_path, Application.accessible_interface, "GetChildAtIndex", "i");
    try reader.out.writeInt(i32, 0);
    var body = (try call(&reader, serial)).decoder();
    try body.beginStruct();
    try testing.expectEqualStrings(provider_name, try body.readString());
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, accessibility.window_id), try body.readObjectPath());

    serial = try reader.beginCall(provider_name, Application.nodePath(&path_buffer, accessibility.window_id), Application.accessible_interface, "GetChildren", "");
    body = (try call(&reader, serial)).decoder();
    const children = try body.beginArray(.struct_begin);
    var count: usize = 0;
    while (body.hasNext(children)) : (count += 1) {
        try body.beginStruct();
        _ = try body.readString();
        _ = try body.readObjectPath();
    }
    try testing.expectEqual(2, count);

    serial = try reader.beginCall(provider_name, Application.nodePath(&path_buffer, id(2)), properties_interface, "Get", "ss");
    try reader.out.writeString(Application.accessible_interface);
    try reader.out.writeString("Name");
    body = (try call(&reader, serial)).decoder();
    _ = try body.readVariant();
    try testing.expectEqualStrings("Clicked 0 times", try body.readString());

    serial = try reader.beginCall(provider_name, Application.root_path, properties_interface, "Get", "ss");
    try reader.out.writeString(Application.application_interface);
    try reader.out.writeString("Id");
    body = (try call(&reader, serial)).decoder();
    _ = try body.readVariant();
    try testing.expectEqual(7, try body.readInt(i32));

    // The reader clicks the button, and the window takes the click.
    serial = try reader.beginCall(provider_name, Application.nodePath(&path_buffer, id(3)), Application.action_interface, "DoAction", "i");
    try reader.out.writeInt(i32, 0);
    body = (try call(&reader, serial)).decoder();
    try testing.expect(try body.readBoolean());
    try waitUntil(&provider, hasRequest);
    try testing.expectEqual(accessibility.Request{ .target = id(3), .action = .click }, provider.takeRequest().?);
    try testing.expectEqual(null, provider.takeRequest());

    // The reader starts listening for names. The registry tells everyone,
    // and once the reader hears it, so has the provider, which reads its
    // socket in order: the ping returns after the provider took the signal.
    try reader.addMatch("type='signal',interface='org.a11y.atspi.Registry'");
    try registry.beginSignal("/org/a11y/atspi/registry", "org.a11y.atspi.Registry", "EventListenerRegistered", "ssas");
    try registry.out.writeString(reader.uniqueName());
    try registry.out.writeString("Object:PropertyChange:AccessibleName");
    registry.out.endArray(try registry.out.beginArray(.string));
    try registry.send();
    while (!(try reader.receive()).isSignal("org.a11y.atspi.Registry", "EventListenerRegistered")) {}
    serial = try reader.beginCall(provider_name, Application.root_path, "org.freedesktop.DBus.Peer", "Ping", "");
    _ = try call(&reader, serial);

    // The window renders the new count, and the reader hears the new name.
    try provider.update(&.{ .nodes = &.{.{ .id = id(2), .role = .label, .name = "Clicked 1 times", .bounds = .{ .x = 16, .y = 16, .w = 288, .h = 24 } }}, .focus = id(3) });
    while (true) {
        const message = try reader.receive();
        if (!message.isSignal("org.a11y.atspi.Event.Object", "PropertyChange")) continue;
        try testing.expectEqualStrings(Application.nodePath(&path_buffer, id(2)), message.path.?);
        body = message.decoder();
        try testing.expectEqualStrings("accessible-name", try body.readString());
        _ = try body.readInt(i32);
        _ = try body.readInt(i32);
        try testing.expectEqualStrings("s", try body.readVariant());
        try testing.expectEqualStrings("Clicked 1 times", try body.readString());
        break;
    }

    // A third node joins the window, and the reader hears where.
    try provider.update(&.{ .nodes = &.{
        .{ .id = accessibility.window_id, .role = .window, .bounds = .{ .w = 320, .h = 120 }, .origin = .{}, .children = &.{ id(2), id(3), id(4) } },
        .{ .id = id(4), .role = .label, .name = "New", .bounds = .{ .x = 16, .y = 100, .w = 40, .h = 16 } },
    }, .focus = id(3) });
    while (true) {
        const message = try reader.receive();
        if (!message.isSignal("org.a11y.atspi.Event.Object", "ChildrenChanged")) continue;
        try testing.expectEqualStrings(provider_name, message.sender.?);
        try testing.expectEqualStrings(Application.nodePath(&path_buffer, accessibility.window_id), message.path.?);
        body = message.decoder();
        try testing.expectEqualStrings("add", try body.readString());
        try testing.expectEqual(2, try body.readInt(i32));
        _ = try body.readInt(i32);
        try testing.expectEqualStrings("(so)", try body.readVariant());
        try body.beginStruct();
        try testing.expectEqualStrings(provider_name, try body.readString());
        try testing.expectEqualStrings(Application.nodePath(&path_buffer, id(4)), try body.readObjectPath());
        break;
    }

    // The tool stops listening, and the provider leaves the bus.
    try sendStatus(&launcher, false);
    try waitUntil(&provider, isInactive);
    var remaining: usize = 3;
    var waited: u32 = 0;
    while (remaining != 2) : (waited += 5) {
        if (waited >= 5000) return error.TimedOut;
        try io.sleep(.fromMilliseconds(5), .awake);
        remaining = try countUniqueNames(&reader);
    }
}
