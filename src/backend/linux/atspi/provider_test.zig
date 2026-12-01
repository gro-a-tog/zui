//! The providers of two windows of one app against real buses, which the
//! test starts: one in the place of the session bus and one in the place of
//! the accessibility bus. The test plays the launcher on the first, the
//! registry and a screen reader on the second, and the two windows that hand
//! their providers their trees, in the order the context calls them. The
//! build runs it with `zig build test-atspi`, since it needs `dbus-daemon`.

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
const object_events = "org.a11y.atspi.Event.Object";
const window_events = "org.a11y.atspi.Event.Window";

fn id(n: u64) accessibility.Id {
    return @fromBackingInt(n);
}

const counter_children = [_]accessibility.Id{ @fromBackingInt(2), @fromBackingInt(3) };

/// The counter of `docs/design.md` in a window named `title`, which has the
/// keyboard's focus when `is_active` says so.
fn counterNodes(title: []const u8, count: []const u8, is_active: bool) [3]accessibility.Node {
    return .{
        .{ .id = accessibility.window_id, .role = .window, .name = title, .states = if (is_active) .initOne(.active) else .empty, .bounds = .{ .w = 320, .h = 120 }, .origin = .{}, .children = &counter_children },
        .{ .id = id(2), .role = .label, .name = count, .bounds = .{ .x = 16, .y = 16, .w = 288, .h = 24 } },
        .{ .id = id(3), .role = .button, .name = "Increment", .bounds = .{ .x = 16, .y = 56, .w = 120, .h = 44 }, .states = .initOne(.focusable), .actions = .initMany(&.{ .click, .focus }) },
    };
}

/// A window's side of its wake queue: it counts the posts.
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

/// Waits for the signal `member` of `interface`, past every other message.
fn receiveSignal(connection: *Connection, interface: []const u8, member: []const u8) !Message {
    while (true) {
        const message = try connection.receive();
        if (message.isSignal(interface, member)) return message;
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

/// The name of the object at `path` of the application `provider_name`.
fn readName(reader: *Connection, provider_name: []const u8, path: []const u8, buffer: []u8) ![]const u8 {
    const serial = try reader.beginCall(provider_name, path, properties_interface, "Get", "ss");
    try reader.out.writeString(Application.accessible_interface);
    try reader.out.writeString("Name");
    var body = (try call(reader, serial)).decoder();
    _ = try body.readVariant();
    const name = try body.readString();
    @memcpy(buffer[0..name.len], name);
    return buffer[0..name.len];
}

/// The reference that `GetChildAtIndex` answers for child `index` of the
/// object at `path`, as the path of the child.
fn childPath(reader: *Connection, provider_name: []const u8, path: []const u8, index: i32, buffer: []u8) ![]const u8 {
    const serial = try reader.beginCall(provider_name, path, Application.accessible_interface, "GetChildAtIndex", "i");
    try reader.out.writeInt(i32, index);
    var body = (try call(reader, serial)).decoder();
    try body.beginStruct();
    try testing.expectEqualStrings(provider_name, try body.readString());
    const child = try body.readObjectPath();
    @memcpy(buffer[0..child.len], child);
    return buffer[0..child.len];
}

test "a reader finds one application with a frame for each window, clicks in one, and hears a window lose the focus and close" {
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
    try reader.addMatch("type='signal',interface='" ++ object_events ++ "'");
    try reader.addMatch("type='signal',interface='" ++ window_events ++ "'");

    var context: atspi.Context = try .initWith(gpa, io, .{ .session_bus_address = session.address(), .name = "counter" });
    defer context.deinit();
    var first_window: Window = .{};
    var first: atspi.Provider = try .init(gpa, io, &context, &first_window.wake);
    defer first.deinit();
    var second_window: Window = .{};
    var second: atspi.Provider = try .init(gpa, io, &context, &second_window.wake);
    var second_open = true;
    defer if (second_open) second.deinit();

    // The context reads the status, which says that no tool listens.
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
    // While no tool listens, the app is not on the accessibility bus.
    try io.sleep(.fromMilliseconds(50), .awake);
    try testing.expect(!first.isActive());
    try testing.expect(!second.isActive());
    try testing.expectEqual(2, try countUniqueNames(&reader));

    // A tool starts listening. The context asks for the bus and embeds.
    try sendStatus(&launcher, true);
    {
        const get_address = try receiveCall(&launcher);
        try testing.expect(get_address.isCall("org.a11y.Bus", "GetAddress"));
        try launcher.beginReply(&get_address, "s");
        try launcher.out.writeString(a11y.address());
        try launcher.send();
    }
    // Every window hears that a tool listens before the app embeds, and
    // sends its whole tree. The first window has the keyboard's focus.
    try waitUntil(&first, isActive);
    try testing.expect(second.isActive());
    try testing.expect(first_window.posts.load(.monotonic) >= 1);
    try testing.expect(second_window.posts.load(.monotonic) >= 1);
    try first.update(&.{ .nodes = &counterNodes("Counter 1", "Clicked 0 times", true), .focus = id(3) });
    try second.update(&.{ .nodes = &counterNodes("Counter 2", "Clicked 5 times", false), .focus = null });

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
        // answers, and the context answers that while it waits.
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
        for ([_][]const u8{ "Object:ChildrenChanged", "Window:Deactivate", "Object:StateChanged:Active" }) |event| {
            try registry.out.beginStruct();
            try registry.out.writeString(reader.uniqueName());
            try registry.out.writeString(event);
        }
        registry.out.endArray(list);
        try registry.send();
    }

    // One application, whose children are the two frames, named by the
    // windows' titles. Each frame's label is its own window's.
    var path_buffer: [64]u8 = undefined;
    var name_buffer: [64]u8 = undefined;
    var serial = try reader.beginCall(provider_name, Application.root_path, properties_interface, "Get", "ss");
    try reader.out.writeString(Application.accessible_interface);
    try reader.out.writeString("ChildCount");
    var body = (try call(&reader, serial)).decoder();
    _ = try body.readVariant();
    try testing.expectEqual(2, try body.readInt(i32));
    try testing.expectEqualStrings("counter", try readName(&reader, provider_name, Application.root_path, &name_buffer));

    var frame_buffer: [64]u8 = undefined;
    var frame = try childPath(&reader, provider_name, Application.root_path, 0, &frame_buffer);
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, first.window.number, accessibility.window_id), frame);
    try testing.expectEqualStrings("Counter 1", try readName(&reader, provider_name, frame, &name_buffer));
    frame = try childPath(&reader, provider_name, Application.root_path, 1, &frame_buffer);
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, second.window.number, accessibility.window_id), frame);
    try testing.expectEqualStrings("Counter 2", try readName(&reader, provider_name, frame, &name_buffer));
    var label_buffer: [64]u8 = undefined;
    const label = try childPath(&reader, provider_name, frame, 0, &label_buffer);
    try testing.expectEqualStrings("Clicked 5 times", try readName(&reader, provider_name, label, &name_buffer));

    serial = try reader.beginCall(provider_name, Application.root_path, properties_interface, "Get", "ss");
    try reader.out.writeString(Application.application_interface);
    try reader.out.writeString("Id");
    body = (try call(&reader, serial)).decoder();
    _ = try body.readVariant();
    try testing.expectEqual(7, try body.readInt(i32));

    // The frame of the window with the focus is active, and the other not.
    for ([_]struct { *const atspi.Provider, bool }{ .{ &first, true }, .{ &second, false } }) |pair| {
        serial = try reader.beginCall(provider_name, Application.nodePath(&path_buffer, pair[0].window.number, accessibility.window_id), Application.accessible_interface, "GetState", "");
        body = (try call(&reader, serial)).decoder();
        const states = try body.beginArray(.uint32);
        const low = try body.readInt(u32);
        _ = try body.readInt(u32);
        try body.endArray(states);
        try testing.expectEqual(pair[1], low & (1 << 1) != 0);
    }

    // The reader clicks the second window's button, and only that window
    // takes the click.
    serial = try reader.beginCall(provider_name, Application.nodePath(&path_buffer, second.window.number, id(3)), Application.action_interface, "DoAction", "i");
    try reader.out.writeInt(i32, 0);
    body = (try call(&reader, serial)).decoder();
    try testing.expect(try body.readBoolean());
    try waitUntil(&second, hasRequest);
    try testing.expectEqual(accessibility.Request{ .target = id(3), .action = .click }, second.takeRequest().?);
    try testing.expectEqual(null, second.takeRequest());
    try testing.expect(!first.hasRequest());

    // The reader starts listening for names. The registry tells everyone,
    // and once the reader hears it, so has the context, which reads its
    // socket in order: the ping returns after the context took the signal.
    try reader.addMatch("type='signal',interface='org.a11y.atspi.Registry'");
    try registry.beginSignal("/org/a11y/atspi/registry", "org.a11y.atspi.Registry", "EventListenerRegistered", "ssas");
    try registry.out.writeString(reader.uniqueName());
    try registry.out.writeString("Object:PropertyChange:AccessibleName");
    registry.out.endArray(try registry.out.beginArray(.string));
    try registry.send();
    _ = try receiveSignal(&reader, "org.a11y.atspi.Registry", "EventListenerRegistered");
    serial = try reader.beginCall(provider_name, Application.root_path, "org.freedesktop.DBus.Peer", "Ping", "");
    _ = try call(&reader, serial);

    // The second window renders the new count, and the reader hears the
    // new name from that window's label.
    const counted = counterNodes("Counter 2", "Clicked 6 times", false);
    try second.update(&.{ .nodes = counted[1..2], .focus = null });
    var message = try receiveSignal(&reader, object_events, "PropertyChange");
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, second.window.number, id(2)), message.path.?);
    body = message.decoder();
    try testing.expectEqualStrings("accessible-name", try body.readString());
    _ = try body.readInt(i32);
    _ = try body.readInt(i32);
    try testing.expectEqualStrings("s", try body.readVariant());
    try testing.expectEqualStrings("Clicked 6 times", try body.readString());

    // The first window loses the keyboard's focus, which the reader hears
    // as its frame no longer active, and as the window deactivated.
    const unfocused = counterNodes("Counter 1", "Clicked 0 times", false);
    try first.update(&.{ .nodes = unfocused[0..1], .focus = null });
    message = try receiveSignal(&reader, object_events, "StateChanged");
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, first.window.number, accessibility.window_id), message.path.?);
    body = message.decoder();
    try testing.expectEqualStrings("active", try body.readString());
    try testing.expectEqual(0, try body.readInt(i32));
    message = try receiveSignal(&reader, window_events, "Deactivate");
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, first.window.number, accessibility.window_id), message.path.?);
    body = message.decoder();
    _ = try body.readString();
    _ = try body.readInt(i32);
    _ = try body.readInt(i32);
    try testing.expectEqualStrings("s", try body.readVariant());
    try testing.expectEqualStrings("Counter 1", try body.readString());

    // The second window closes, and the reader hears its frame leave the
    // application, from where it stood.
    const second_number = second.window.number;
    second.deinit();
    second_open = false;
    message = try receiveSignal(&reader, object_events, "ChildrenChanged");
    try testing.expectEqualStrings(Application.root_path, message.path.?);
    body = message.decoder();
    try testing.expectEqualStrings("remove", try body.readString());
    try testing.expectEqual(1, try body.readInt(i32));
    _ = try body.readInt(i32);
    try testing.expectEqualStrings("(so)", try body.readVariant());
    try body.beginStruct();
    try testing.expectEqualStrings(provider_name, try body.readString());
    try testing.expectEqualStrings(Application.nodePath(&path_buffer, second_number, accessibility.window_id), try body.readObjectPath());
    serial = try reader.beginCall(provider_name, Application.root_path, properties_interface, "Get", "ss");
    try reader.out.writeString(Application.accessible_interface);
    try reader.out.writeString("ChildCount");
    body = (try call(&reader, serial)).decoder();
    _ = try body.readVariant();
    try testing.expectEqual(1, try body.readInt(i32));

    // The tool stops listening, and the app leaves the bus.
    try sendStatus(&launcher, false);
    try waitUntil(&first, isInactive);
    var remaining: usize = 3;
    var waited: u32 = 0;
    while (remaining != 2) : (waited += 5) {
        if (waited >= 5000) return error.TimedOut;
        try io.sleep(.fromMilliseconds(5), .awake);
        remaining = try countUniqueNames(&reader);
    }
}
