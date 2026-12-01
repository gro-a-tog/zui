//! The AT-SPI objects of one zui app, which a tool reads as one application:
//! the application at `/org/a11y/atspi/accessible/root`, a frame under it for
//! each window, which is the node of the window, and an object for each node
//! of each window's tree, answered from that tree. The path of a node's
//! object carries the window's number and the node's id, since two windows
//! may declare the same ids.
//!
//! The interfaces are those of at-spi2-core's `xml/` directory, version
//! 2.58: `Accessible` for every object, `Application` for the root,
//! `Component` for every node, `Action` for a node that takes an action,
//! and `Text` for a node whose role shows text, as far as a label needs it.
//! `org.freedesktop.DBus.Properties` reads their properties, as the D-Bus
//! Specification's "Standard Interfaces" says. An empty `Cache` answers on
//! `/org/a11y/atspi/cache`, which libatspi accepts and then asks each
//! object, as the research's probe measured.
//!
//! It holds no thread and no socket: `answer` reads a call and writes the
//! reply with a connection, so a test can drive it with messages it builds.
//! An action a tool asks for goes to the caller's `ask`, which says whether
//! it was taken. A struct with `init` and `deinit` that owns what it was
//! given, as std/heap/ArenaAllocator.zig is.

const Application = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;
const zui = @import("zui");
const word = zui.edit.word;
const grapheme = zui.edit.grapheme;

const accessibility = zui.accessibility;
const constants = @import("constants.zig");

gpa: Allocator,
/// A frame for each window that handed over a tree, in the order the
/// windows opened.
frames: std.ArrayList(Frame) = .empty,
/// What a tool reads as the application's name, which is the program's.
name: []u8,
/// The application's parent, the root that the registry answered `Embed`
/// with. Empty until then.
desktop_name: std.ArrayList(u8) = .empty,
desktop_path: std.ArrayList(u8) = .empty,
/// The id that the registry gives the application during `Embed`.
id: i32 = 0,
/// The name of this connection on the accessibility bus, which every
/// reference to one of these objects names.
bus_name: std.ArrayList(u8) = .empty,

pub const root_path = "/org/a11y/atspi/accessible/root";
pub const node_prefix = "/org/a11y/atspi/accessible/";
pub const null_path = "/org/a11y/atspi/null";
pub const cache_path = "/org/a11y/atspi/cache";

pub const accessible_interface = "org.a11y.atspi.Accessible";
pub const application_interface = "org.a11y.atspi.Application";
pub const component_interface = "org.a11y.atspi.Component";
pub const action_interface = "org.a11y.atspi.Action";
pub const text_interface = "org.a11y.atspi.Text";
pub const cache_interface = "org.a11y.atspi.Cache";
const properties_interface = "org.freedesktop.DBus.Properties";
const peer_interface = "org.freedesktop.DBus.Peer";

/// The toolkit a tool reads in `Application.ToolkitName`.
pub const toolkit_name = "zui";
/// The version of AT-SPI these interfaces follow, as GTK answers it.
pub const atspi_version = "2.1";

/// `AtspiLayer`: what `Component.GetLayer` answers.
const layer_widget = 3;
const layer_window = 7;

/// `AtspiCoordType`: the coordinates a `Component` call asks in.
const coord_screen = 0;
const coord_window = 1;
const coord_parent = 2;

pub fn init(gpa: Allocator, name: []const u8) Allocator.Error!Application {
    return .{ .gpa = gpa, .name = try gpa.dupe(u8, name) };
}

pub fn deinit(app: *Application) void {
    for (app.frames.items) |*frame| frame.tree.deinit(app.gpa);
    app.frames.deinit(app.gpa);
    app.gpa.free(app.name);
    app.desktop_name.deinit(app.gpa);
    app.desktop_path.deinit(app.gpa);
    app.bus_name.deinit(app.gpa);
    app.* = undefined;
}

/// Keeps what registering on a bus told the application: the name the bus
/// gave its connection, and the registry's root, which is its parent.
pub fn register(app: *Application, bus_name: []const u8, desktop_name: []const u8, desktop_path: []const u8) Allocator.Error!void {
    for ([_]struct { *std.ArrayList(u8), []const u8 }{
        .{ &app.bus_name, bus_name },
        .{ &app.desktop_name, desktop_name },
        .{ &app.desktop_path, desktop_path },
    }) |pair| {
        pair[0].clearRetainingCapacity();
        try pair[0].appendSlice(app.gpa, pair[1]);
    }
}

/// What the application keeps of one window: the tree its updates built.
pub const Frame = struct {
    /// The window's number, which the paths of its objects carry.
    number: u32,
    tree: accessibility.Tree = .empty,
    /// Whether an update reached the tree since a tool last started
    /// listening.
    is_fresh: bool = false,
};

/// The frame of window `number`, or null when it has handed over no tree.
/// The pointer is good until a frame is added or removed.
pub fn frameOf(app: *Application, number: u32) ?*Frame {
    return &app.frames.items[app.frameIndex(number) orelse return null];
}

fn frameIndex(app: *const Application, number: u32) ?usize {
    for (app.frames.items, 0..) |frame, index| {
        if (frame.number == number) return index;
    }
    return null;
}

/// Adds an empty frame for window `number`, which has none, in the order
/// of the windows' numbers.
pub fn addFrame(app: *Application, number: u32) Allocator.Error!*Frame {
    var index: usize = app.frames.items.len;
    while (index > 0 and app.frames.items[index - 1].number > number) index -= 1;
    try app.frames.insert(app.gpa, index, .{ .number = number });
    return &app.frames.items[index];
}

/// What `removeFrame` took out.
pub const Removed = struct {
    /// The node of the window.
    root: accessibility.Id,
    /// Where the frame was among the application's children.
    index: usize,
};

/// Takes out the frame of window `number`, which has closed, and forgets its
/// tree. Returns what it was to a tool, or null when no tool could see it.
pub fn removeFrame(app: *Application, number: u32) ?Removed {
    const index = app.frameIndex(number) orelse return null;
    const frame = &app.frames.items[index];
    const removed: ?Removed = if (frame.tree.root) |root| .{ .root = root, .index = app.childIndexOf(frame).? } else null;
    frame.tree.deinit(app.gpa);
    _ = app.frames.orderedRemove(index);
    return removed;
}

/// How many frames a tool sees under the application: those whose tree has
/// a window.
fn childCount(app: *const Application) usize {
    var count: usize = 0;
    for (app.frames.items) |*frame| count += @intFromBool(frame.tree.root != null);
    return count;
}

/// The frame a tool sees at `index` under the application.
fn childFrame(app: *Application, index: usize) ?*Frame {
    var remaining = index;
    for (app.frames.items) |*frame| {
        if (frame.tree.root == null) continue;
        if (remaining == 0) return frame;
        remaining -= 1;
    }
    return null;
}

/// Where a tool sees `frame` under the application, or null when it does
/// not see it.
pub fn childIndexOf(app: *const Application, frame: *const Frame) ?usize {
    if (frame.tree.root == null) return null;
    var index: usize = 0;
    for (app.frames.items) |*each| {
        if (each == frame) return index;
        index += @intFromBool(each.tree.root != null);
    }
    return null;
}

/// One of the objects a call names.
const Object = union(enum) {
    application,
    node: Node,

    const Node = struct { frame: *Frame, id: accessibility.Id };
};

/// The object at `path`, or null when none is there.
fn objectAt(app: *Application, path: []const u8) ?Object {
    if (std.mem.eql(u8, path, root_path)) return .application;
    if (!std.mem.startsWith(u8, path, node_prefix)) return null;
    var parts = std.mem.splitScalar(u8, path[node_prefix.len..], '/');
    const number = std.fmt.parseInt(u32, parts.next().?, 10) catch return null;
    const id: accessibility.Id = @fromBackingInt(std.fmt.parseInt(u64, parts.next() orelse return null, 10) catch return null);
    if (parts.next() != null) return null;
    const frame = app.frameOf(number) orelse return null;
    if (frame.tree.get(id) == null) return null;
    return .{ .node = .{ .frame = frame, .id = id } };
}

/// The path of the object of node `id` of window `number`, in `buffer`.
pub fn nodePath(buffer: *[64]u8, number: u32, id: accessibility.Id) []const u8 {
    return std.mem.print(buffer, node_prefix ++ "{d}/{d}", .{ number, @backingInt(id) }) catch unreachable;
}

/// The errors a call gets back, by the names of the D-Bus Specification's
/// `org.freedesktop.DBus.Error` and the AT-SPI convention.
const Refusal = error{
    UnknownMethod,
    UnknownProperty,
    PropertyReadOnly,
    InvalidArgs,
};

fn refusalName(refusal: Refusal) []const u8 {
    return switch (refusal) {
        error.UnknownMethod => Connection.unknown_method,
        error.UnknownProperty => "org.freedesktop.DBus.Error.UnknownProperty",
        error.PropertyReadOnly => "org.freedesktop.DBus.Error.PropertyReadOnly",
        error.InvalidArgs => "org.freedesktop.DBus.Error.InvalidArgs",
    };
}

pub const Error: type = Connection.WriteError;

/// Answers the method call `call` with `connection`, from the trees. An
/// action a tool asks for, with `DoAction` or `GrabFocus`, goes to
/// `asker.ask(number, request)`, with the number of the window whose node
/// it names, which returns whether it was taken, and the reply says that.
pub fn answer(app: *Application, connection: *Connection, call: *const Message, asker: anytype) Error!void {
    std.debug.assert(call.kind == .method_call);
    const path = call.path.?;
    if (std.mem.eql(u8, call.interface orelse "", peer_interface) and std.mem.eql(u8, call.member.?, "Ping")) {
        try connection.beginReply(call, "");
        return connection.send();
    }
    if (std.mem.eql(u8, path, cache_path)) {
        if (!call.isCall(cache_interface, "GetItems")) {
            return connection.sendError(call, Connection.unknown_method, "the cache answers only GetItems");
        }
        // An empty cache: libatspi then asks each object what it needs.
        try connection.beginReply(call, "a((so)(so)(so)iiassusau)");
        connection.out.endArray(try connection.out.beginArray(.struct_begin));
        return connection.send();
    }
    const object = app.objectAt(path) orelse {
        return connection.sendError(call, "org.freedesktop.DBus.Error.UnknownObject", "no accessible is at this path");
    };
    var context: Call = .{ .app = app, .connection = connection, .call = call, .object = object };
    context.dispatch(asker) catch |err| switch (err) {
        error.UnknownMethod, error.UnknownProperty, error.PropertyReadOnly, error.InvalidArgs => |refusal| {
            return connection.sendError(call, refusalName(refusal), "the accessible does not answer this");
        },
        else => |e| return e,
    };
}

/// One call being answered.
const Call = struct {
    app: *Application,
    connection: *Connection,
    call: *const Message,
    object: Object,

    fn dispatch(c: *Call, asker: anytype) (Error || Refusal)!void {
        const interface = c.call.interface orelse return error.UnknownMethod;
        const member = c.call.member.?;
        if (std.mem.eql(u8, interface, properties_interface)) return c.properties(member);
        if (std.mem.eql(u8, interface, accessible_interface)) return c.accessible(member);
        switch (c.object) {
            .application => {
                if (std.mem.eql(u8, interface, application_interface)) return c.application(member);
            },
            .node => |at| {
                const node = at.frame.tree.get(at.id).?;
                if (std.mem.eql(u8, interface, component_interface)) return c.component(member, &node, asker);
                if (std.mem.eql(u8, interface, action_interface) and node.actions.count() != 0) return c.action(member, &node, asker);
                if (std.mem.eql(u8, interface, text_interface) and constants.hasText(node.role)) return c.text(member, &node);
            },
        }
        return error.UnknownMethod;
    }

    /// Fails unless the call's arguments are of the types `expected`.
    fn expectArgs(c: *const Call, expected: []const u8) Refusal!dbus.Decoder {
        if (!std.mem.eql(u8, c.call.signature, expected)) return error.InvalidArgs;
        return c.call.decoder();
    }

    fn reply(c: *Call, signature: []const u8) Error!*dbus.Encoder {
        try c.connection.beginReply(c.call, signature);
        return &c.connection.out;
    }

    fn send(c: *Call) Error!void {
        return c.connection.send();
    }

    fn replyString(c: *Call, value: []const u8) Error!void {
        try (try c.reply("s")).writeString(value);
        return c.send();
    }

    fn replyInt(c: *Call, value: i32) Error!void {
        try (try c.reply("i")).writeInt(i32, value);
        return c.send();
    }

    fn replyBoolean(c: *Call, value: bool) Error!void {
        try (try c.reply("b")).writeBoolean(value);
        return c.send();
    }

    // org.freedesktop.DBus.Properties

    fn properties(c: *Call, member: []const u8) (Error || Refusal)!void {
        if (std.mem.eql(u8, member, "Get")) {
            var args = try c.expectArgs("ss");
            const interface = args.readString() catch return error.InvalidArgs;
            const name = args.readString() catch return error.InvalidArgs;
            // A property it does not have refuses before the reply starts.
            if (!c.hasProperty(interface, name)) return error.UnknownProperty;
            const out = try c.reply("v");
            try c.writeProperty(out, interface, name);
            return c.send();
        }
        if (std.mem.eql(u8, member, "GetAll")) {
            var args = try c.expectArgs("s");
            const interface = args.readString() catch return error.InvalidArgs;
            const out = try c.reply("a{sv}");
            const array = try out.beginArray(.dict_entry_begin);
            for (propertiesOf(interface)) |name| {
                if (!c.hasProperty(interface, name)) continue;
                try out.beginStruct();
                try out.writeString(name);
                try c.writeProperty(out, interface, name);
            }
            out.endArray(array);
            return c.send();
        }
        if (std.mem.eql(u8, member, "Set")) {
            var args = try c.expectArgs("ssv");
            const interface = args.readString() catch return error.InvalidArgs;
            const name = args.readString() catch return error.InvalidArgs;
            // The registry sets the application's id during `Embed`.
            if (c.object == .application and std.mem.eql(u8, interface, application_interface) and std.mem.eql(u8, name, "Id")) {
                const contents = args.readVariant() catch return error.InvalidArgs;
                if (!std.mem.eql(u8, contents, "i")) return error.InvalidArgs;
                c.app.id = args.readInt(i32) catch return error.InvalidArgs;
                _ = try c.reply("");
                return c.send();
            }
            if (c.hasProperty(interface, name)) return error.PropertyReadOnly;
            return error.UnknownProperty;
        }
        return error.UnknownMethod;
    }

    fn propertiesOf(interface: []const u8) []const []const u8 {
        if (std.mem.eql(u8, interface, accessible_interface)) return &.{ "Name", "Description", "Parent", "ChildCount", "Locale", "AccessibleId", "HelpText" };
        if (std.mem.eql(u8, interface, application_interface)) return &.{ "ToolkitName", "Version", "ToolkitVersion", "AtspiVersion", "Id" };
        if (std.mem.eql(u8, interface, action_interface)) return &.{"NActions"};
        if (std.mem.eql(u8, interface, text_interface)) return &.{ "CharacterCount", "CaretOffset" };
        return &.{};
    }

    fn hasInterface(c: *const Call, interface: []const u8) bool {
        if (std.mem.eql(u8, interface, accessible_interface)) return true;
        switch (c.object) {
            .application => return std.mem.eql(u8, interface, application_interface),
            .node => |at| {
                const node = at.frame.tree.get(at.id).?;
                if (std.mem.eql(u8, interface, component_interface)) return true;
                if (std.mem.eql(u8, interface, action_interface)) return node.actions.count() != 0;
                if (std.mem.eql(u8, interface, text_interface)) return constants.hasText(node.role);
                return false;
            },
        }
    }

    fn hasProperty(c: *const Call, interface: []const u8, name: []const u8) bool {
        if (!c.hasInterface(interface)) return false;
        for (propertiesOf(interface)) |known| {
            if (std.mem.eql(u8, known, name)) return true;
        }
        return false;
    }

    /// Writes property `name` of `interface` as a variant. The caller has
    /// checked that the object has it.
    fn writeProperty(c: *Call, out: *dbus.Encoder, interface: []const u8, name: []const u8) Error!void {
        const app = c.app;
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(interface, accessible_interface)) {
            if (is(name, "Name")) return writeVariantString(out, c.objectName());
            if (is(name, "Parent")) {
                try out.beginVariant("(so)");
                return c.writeParent(out);
            }
            if (is(name, "ChildCount")) {
                try out.beginVariant("i");
                return out.writeInt(i32, @intCast(c.childCount()));
            }
            if (is(name, "AccessibleId")) {
                var buffer: [20]u8 = undefined;
                const digits = switch (c.object) {
                    .application => "",
                    .node => |at| std.mem.print(&buffer, "{d}", .{@backingInt(at.id)}) catch unreachable,
                };
                return writeVariantString(out, digits);
            }
            // Description, Locale and HelpText: zui knows none of them.
            return writeVariantString(out, "");
        }
        if (is(interface, application_interface)) {
            if (is(name, "ToolkitName")) return writeVariantString(out, toolkit_name);
            if (is(name, "AtspiVersion")) return writeVariantString(out, atspi_version);
            if (is(name, "Id")) {
                try out.beginVariant("i");
                return out.writeInt(i32, app.id);
            }
            // Version and ToolkitVersion.
            return writeVariantString(out, "0.0.0");
        }
        const node = c.object.node.frame.tree.get(c.object.node.id).?;
        if (is(interface, action_interface)) {
            try out.beginVariant("i");
            return out.writeInt(i32, @intCast(node.actions.count()));
        }
        try out.beginVariant("i");
        if (is(name, "CharacterCount")) return out.writeInt(i32, @intCast(characterCount(node.name)));
        // A label has no caret.
        return out.writeInt(i32, -1);
    }

    fn writeVariantString(out: *dbus.Encoder, value: []const u8) Error!void {
        try out.beginVariant("s");
        try out.writeString(value);
    }

    fn objectName(c: *const Call) []const u8 {
        return switch (c.object) {
            .application => c.app.name,
            .node => |at| at.frame.tree.get(at.id).?.name,
        };
    }

    fn childCount(c: *const Call) usize {
        return switch (c.object) {
            .application => c.app.childCount(),
            .node => |at| at.frame.tree.get(at.id).?.children.len,
        };
    }

    /// The child at `index`, or null when there is none there.
    fn childAt(c: *const Call, index: i64) ?Object {
        if (index < 0 or index >= c.childCount()) return null;
        return switch (c.object) {
            .application => application: {
                const frame = c.app.childFrame(@intCast(index)).?;
                break :application .{ .node = .{ .frame = frame, .id = frame.tree.root.? } };
            },
            .node => |at| .{ .node = .{ .frame = at.frame, .id = at.frame.tree.get(at.id).?.children[@intCast(index)] } },
        };
    }

    fn writeParent(c: *Call, out: *dbus.Encoder) Error!void {
        switch (c.object) {
            .application => {
                try out.beginStruct();
                try out.writeString(c.app.desktop_name.items);
                try out.writeObjectPath(if (c.app.desktop_path.items.len != 0) c.app.desktop_path.items else null_path);
            },
            .node => |at| {
                if (at.id == at.frame.tree.root) return c.app.writeReference(out, .application);
                const parent = at.frame.tree.parentOf(at.id) orelse return writeNull(out);
                return c.app.writeReference(out, .{ .node = .{ .frame = at.frame, .id = parent } });
            },
        }
    }

    // org.a11y.atspi.Accessible

    fn accessible(c: *Call, member: []const u8) (Error || Refusal)!void {
        const app = c.app;
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(member, "GetChildAtIndex")) {
            var args = try c.expectArgs("i");
            const index = args.readInt(i32) catch return error.InvalidArgs;
            const out = try c.reply("(so)");
            if (c.childAt(index)) |child| try app.writeReference(out, child) else try writeNull(out);
            return c.send();
        }
        if (is(member, "GetChildren")) {
            _ = try c.expectArgs("");
            const out = try c.reply("a(so)");
            const array = try out.beginArray(.struct_begin);
            for (0..c.childCount()) |index| try app.writeReference(out, c.childAt(@intCast(index)).?);
            out.endArray(array);
            return c.send();
        }
        if (is(member, "GetIndexInParent")) {
            _ = try c.expectArgs("");
            const index: i32 = switch (c.object) {
                .application => -1,
                .node => |at| if (at.id == at.frame.tree.root)
                    if (app.childIndexOf(at.frame)) |frame_index| @intCast(frame_index) else -1
                else if (at.frame.tree.indexInParent(at.id)) |node_index| @intCast(node_index) else -1,
            };
            return c.replyInt(index);
        }
        if (is(member, "GetRole")) {
            _ = try c.expectArgs("");
            try (try c.reply("u")).writeInt(u32, @backingInt(c.role()));
            return c.send();
        }
        if (is(member, "GetRoleName") or is(member, "GetLocalizedRoleName")) {
            _ = try c.expectArgs("");
            return c.replyString(c.role().name());
        }
        if (is(member, "GetState")) {
            _ = try c.expectArgs("");
            const bits = c.states().bits();
            const out = try c.reply("au");
            const array = try out.beginArray(.uint32);
            try out.writeInt(u32, @truncate(bits));
            try out.writeInt(u32, @truncate(bits >> 32));
            out.endArray(array);
            return c.send();
        }
        if (is(member, "GetInterfaces")) {
            _ = try c.expectArgs("");
            const out = try c.reply("as");
            const array = try out.beginArray(.string);
            for ([_][]const u8{ accessible_interface, application_interface, component_interface, action_interface, text_interface }) |interface| {
                if (c.hasInterface(interface)) try out.writeString(interface);
            }
            out.endArray(array);
            return c.send();
        }
        if (is(member, "GetAttributes")) {
            _ = try c.expectArgs("");
            const out = try c.reply("a{ss}");
            const array = try out.beginArray(.dict_entry_begin);
            if (c.object == .application) {
                try out.beginStruct();
                try out.writeString("toolkit");
                try out.writeString(toolkit_name);
            }
            out.endArray(array);
            return c.send();
        }
        if (is(member, "GetRelationSet")) {
            _ = try c.expectArgs("");
            const out = try c.reply("a(ua(so))");
            out.endArray(try out.beginArray(.struct_begin));
            return c.send();
        }
        if (is(member, "GetApplication")) {
            _ = try c.expectArgs("");
            const out = try c.reply("(so)");
            try app.writeReference(out, .application);
            return c.send();
        }
        return error.UnknownMethod;
    }

    fn role(c: *const Call) constants.Role {
        return switch (c.object) {
            .application => .application,
            .node => |at| constants.roleOf(at.frame.tree.get(at.id).?.role),
        };
    }

    fn states(c: *const Call) constants.States {
        return switch (c.object) {
            .application => .{},
            .node => |at| constants.statesOf(&at.frame.tree.get(at.id).?, at.frame.tree.focus == at.id),
        };
    }

    // org.a11y.atspi.Application

    fn application(c: *Call, member: []const u8) (Error || Refusal)!void {
        if (std.mem.eql(u8, member, "GetLocale")) {
            _ = try c.expectArgs("u");
            return c.replyString("");
        }
        // GetApplicationBusAddress asks for a bus of the application's own,
        // which it does not have.
        return error.UnknownMethod;
    }

    // org.a11y.atspi.Component

    fn component(c: *Call, member: []const u8, node: *const accessibility.Node, asker: anytype) (Error || Refusal)!void {
        const app = c.app;
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(member, "GetExtents")) {
            var args = try c.expectArgs("u");
            const box = try c.extentsIn(node.id, args.readInt(u32) catch return error.InvalidArgs);
            const out = try c.reply("(iiii)");
            try out.beginStruct();
            for (box) |value| try out.writeInt(i32, value);
            return c.send();
        }
        if (is(member, "GetPosition")) {
            var args = try c.expectArgs("u");
            const box = try c.extentsIn(node.id, args.readInt(u32) catch return error.InvalidArgs);
            const out = try c.reply("ii");
            try out.writeInt(i32, box[0]);
            try out.writeInt(i32, box[1]);
            return c.send();
        }
        if (is(member, "GetSize")) {
            _ = try c.expectArgs("");
            const box = try c.extentsIn(node.id, coord_window);
            const out = try c.reply("ii");
            try out.writeInt(i32, box[2]);
            try out.writeInt(i32, box[3]);
            return c.send();
        }
        if (is(member, "Contains")) {
            var args = try c.expectArgs("iiu");
            const x = args.readInt(i32) catch return error.InvalidArgs;
            const y = args.readInt(i32) catch return error.InvalidArgs;
            const box = try c.extentsIn(node.id, args.readInt(u32) catch return error.InvalidArgs);
            return c.replyBoolean(contains(box, x, y));
        }
        if (is(member, "GetAccessibleAtPoint")) {
            var args = try c.expectArgs("iiu");
            const x = args.readInt(i32) catch return error.InvalidArgs;
            const y = args.readInt(i32) catch return error.InvalidArgs;
            const coords = args.readInt(u32) catch return error.InvalidArgs;
            // A point in this object's parent's coordinates or the screen's
            // is moved into the window's, where every box is compared.
            const origin = try c.extentsIn(node.id, coords);
            const own = try c.extentsIn(node.id, coord_window);
            const frame = c.object.node.frame;
            const hit = deepestAt(&frame.tree, node.id, x - origin[0] + own[0], y - origin[1] + own[1]);
            const out = try c.reply("(so)");
            if (hit) |id| try app.writeReference(out, .{ .node = .{ .frame = frame, .id = id } }) else try writeNull(out);
            return c.send();
        }
        if (is(member, "GetLayer")) {
            _ = try c.expectArgs("");
            try (try c.reply("u")).writeInt(u32, if (node.role == .window) layer_window else layer_widget);
            return c.send();
        }
        if (is(member, "GetMDIZOrder")) {
            _ = try c.expectArgs("");
            try (try c.reply("n")).writeInt(i16, 0);
            return c.send();
        }
        if (is(member, "GetAlpha")) {
            _ = try c.expectArgs("");
            try (try c.reply("d")).writeDouble(1);
            return c.send();
        }
        if (is(member, "GrabFocus")) {
            _ = try c.expectArgs("");
            if (!node.actions.contains(.focus)) return c.replyBoolean(false);
            return c.replyBoolean(asker.ask(c.object.node.frame.number, .{ .target = node.id, .action = .focus }));
        }
        if (is(member, "SetExtents") or is(member, "SetPosition") or is(member, "SetSize") or is(member, "ScrollTo") or is(member, "ScrollToPoint")) {
            // A zui window places its own elements.
            return c.replyBoolean(false);
        }
        return error.UnknownMethod;
    }

    /// The box of node `id` in the coordinates `coords` names, as x, y,
    /// width and height in whole pixels. A Wayland client cannot learn where
    /// its window is, so the screen's coordinates are the window's.
    fn extentsIn(c: *const Call, id: accessibility.Id, coords: u32) Refusal![4]i32 {
        const tree = &c.object.node.frame.tree;
        const box = pixels(tree.windowBounds(id).?);
        switch (coords) {
            coord_screen, coord_window => return box,
            coord_parent => {
                const parent = tree.parentOf(id) orelse return box;
                const outer = pixels(tree.windowBounds(parent).?);
                return .{ box[0] - outer[0], box[1] - outer[1], box[2], box[3] };
            },
            else => return error.InvalidArgs,
        }
    }

    // org.a11y.atspi.Action

    fn action(c: *Call, member: []const u8, node: *const accessibility.Node, asker: anytype) (Error || Refusal)!void {
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(member, "GetActions")) {
            _ = try c.expectArgs("");
            const out = try c.reply("a(sss)");
            const array = try out.beginArray(.struct_begin);
            var it = node.actions.iterator();
            while (it.next()) |each| {
                try out.beginStruct();
                try out.writeString(constants.actionName(each));
                try out.writeString("");
                try out.writeString("");
            }
            out.endArray(array);
            return c.send();
        }
        var args = try c.expectArgs("i");
        const index = args.readInt(i32) catch return error.InvalidArgs;
        const chosen = nthAction(node.actions, index) orelse return error.InvalidArgs;
        if (is(member, "GetName") or is(member, "GetLocalizedName")) return c.replyString(constants.actionName(chosen));
        if (is(member, "GetDescription") or is(member, "GetKeyBinding")) return c.replyString("");
        if (is(member, "DoAction")) return c.replyBoolean(asker.ask(c.object.node.frame.number, .{ .target = node.id, .action = chosen }));
        return error.UnknownMethod;
    }

    fn nthAction(actions: accessibility.Actions, index: i32) ?accessibility.Action {
        if (index < 0) return null;
        var it = actions.iterator();
        var remaining = index;
        while (it.next()) |each| : (remaining -= 1) {
            if (remaining == 0) return each;
        }
        return null;
    }

    // org.a11y.atspi.Text

    fn text(c: *Call, member: []const u8, node: *const accessibility.Node) (Error || Refusal)!void {
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        const content = node.name;
        const count: i32 = @intCast(characterCount(content));
        if (is(member, "GetText")) {
            var args = try c.expectArgs("ii");
            const start = args.readInt(i32) catch return error.InvalidArgs;
            const end = args.readInt(i32) catch return error.InvalidArgs;
            const range = clampRange(start, end, count);
            return c.replyString(content[byteOffset(content, range[0])..byteOffset(content, range[1])]);
        }
        if (is(member, "GetCharacterAtOffset")) {
            var args = try c.expectArgs("i");
            const offset = args.readInt(i32) catch return error.InvalidArgs;
            if (offset < 0 or offset >= count) return c.replyInt(0);
            // A name is UTF-8, as every text a body declares is.
            var it = std.unicode.Utf8View.initUnchecked(content[byteOffset(content, offset)..]).iterator();
            return c.replyInt(@intCast(it.nextCodepoint().?));
        }
        if (is(member, "GetStringAtOffset")) {
            var args = try c.expectArgs("iu");
            const offset = args.readInt(i32) catch return error.InvalidArgs;
            const granularity = args.readInt(u32) catch return error.InvalidArgs;
            // AtspiTextGranularity: char, word, sentence, line, paragraph.
            const range: [2]i32 = switch (granularity) {
                0 => characterAt(offset, count),
                1 => wordAt(content, offset, count),
                2, 3, 4 => lineAt(content, offset, count),
                else => return error.InvalidArgs,
            };
            return c.replyRange(content, range);
        }
        if (is(member, "GetTextAtOffset") or is(member, "GetTextBeforeOffset") or is(member, "GetTextAfterOffset")) {
            var args = try c.expectArgs("iu");
            const offset = args.readInt(i32) catch return error.InvalidArgs;
            const boundary = args.readInt(u32) catch return error.InvalidArgs;
            // AtspiTextBoundaryType: char, word start and end, sentence
            // start and end, line start and end.
            const unit: Unit = switch (boundary) {
                0 => .character,
                1, 2 => .word,
                3, 4, 5, 6 => .line,
                else => return error.InvalidArgs,
            };
            var range = unit.at(content, offset, count);
            if (is(member, "GetTextBeforeOffset")) {
                range = if (range[0] > 0) unit.at(content, range[0] - 1, count) else .{ 0, 0 };
            } else if (is(member, "GetTextAfterOffset")) {
                range = if (range[1] < count) unit.at(content, range[1], count) else .{ count, count };
            }
            return c.replyRange(content, range);
        }
        if (is(member, "GetAttributes") or is(member, "GetAttributeRun")) {
            _ = try c.expectArgs(if (is(member, "GetAttributes")) "i" else "ib");
            // No text of a label carries attributes, so one run spans it.
            const out = try c.reply("a{ss}ii");
            out.endArray(try out.beginArray(.dict_entry_begin));
            try out.writeInt(i32, 0);
            try out.writeInt(i32, count);
            return c.send();
        }
        if (is(member, "GetAttributeValue")) {
            _ = try c.expectArgs("is");
            return c.replyString("");
        }
        if (is(member, "GetDefaultAttributes") or is(member, "GetDefaultAttributeSet")) {
            _ = try c.expectArgs("");
            const out = try c.reply("a{ss}");
            out.endArray(try out.beginArray(.dict_entry_begin));
            return c.send();
        }
        if (is(member, "GetCharacterExtents") or is(member, "GetRangeExtents")) {
            const character = is(member, "GetCharacterExtents");
            var args = try c.expectArgs(if (character) "iu" else "iiu");
            const start = args.readInt(i32) catch return error.InvalidArgs;
            const end = if (character) start + 1 else args.readInt(i32) catch return error.InvalidArgs;
            const box = try c.extentsIn(node.id, args.readInt(u32) catch return error.InvalidArgs);
            // zui keeps no glyph positions here, so each character takes an
            // equal share of the node's width.
            const range = clampRange(start, end, count);
            const share = if (count == 0) 0 else @divTrunc(box[2], count);
            const out = try c.reply("iiii");
            try out.writeInt(i32, box[0] + range[0] * share);
            try out.writeInt(i32, box[1]);
            try out.writeInt(i32, (range[1] - range[0]) * share);
            try out.writeInt(i32, box[3]);
            return c.send();
        }
        if (is(member, "GetOffsetAtPoint")) {
            var args = try c.expectArgs("iiu");
            const x = args.readInt(i32) catch return error.InvalidArgs;
            const y = args.readInt(i32) catch return error.InvalidArgs;
            const box = try c.extentsIn(node.id, args.readInt(u32) catch return error.InvalidArgs);
            if (count == 0 or !contains(box, x, y)) return c.replyInt(-1);
            return c.replyInt(@min(count - 1, @divTrunc((x - box[0]) * count, @max(1, box[2]))));
        }
        if (is(member, "GetNSelections")) {
            _ = try c.expectArgs("");
            return c.replyInt(0);
        }
        if (is(member, "GetSelection")) {
            _ = try c.expectArgs("i");
            const out = try c.reply("ii");
            try out.writeInt(i32, 0);
            try out.writeInt(i32, 0);
            return c.send();
        }
        if (is(member, "GetBoundedRanges")) {
            _ = try c.expectArgs("iiiiuuu");
            const out = try c.reply("a(iisv)");
            out.endArray(try out.beginArray(.struct_begin));
            return c.send();
        }
        if (is(member, "SetCaretOffset") or is(member, "AddSelection") or is(member, "RemoveSelection") or
            is(member, "SetSelection") or is(member, "ScrollSubstringTo") or is(member, "ScrollSubstringToPoint"))
        {
            // A label has no caret and no selection, and does not scroll.
            return c.replyBoolean(false);
        }
        return error.UnknownMethod;
    }

    fn replyRange(c: *Call, content: []const u8, range: [2]i32) Error!void {
        const out = try c.reply("sii");
        try out.writeString(content[byteOffset(content, range[0])..byteOffset(content, range[1])]);
        try out.writeInt(i32, range[0]);
        try out.writeInt(i32, range[1]);
        return c.send();
    }
};

/// A reference to one of these objects, `(so)`.
fn writeReference(app: *const Application, out: *dbus.Encoder, object: Object) Error!void {
    try out.beginStruct();
    try out.writeString(app.bus_name.items);
    switch (object) {
        .application => try out.writeObjectPath(root_path),
        .node => |at| {
            var buffer: [64]u8 = undefined;
            try out.writeObjectPath(nodePath(&buffer, at.frame.number, at.id));
        },
    }
}

/// The reference that names no object, as AT-SPI writes it.
fn writeNull(out: *dbus.Encoder) Error!void {
    try out.beginStruct();
    try out.writeString("");
    try out.writeObjectPath(null_path);
}

/// The deepest node of `tree` at or under `id` whose box holds the point,
/// in the window's coordinates, or null when the point is outside `id`.
fn deepestAt(tree: *const accessibility.Tree, id: accessibility.Id, x: i32, y: i32) ?accessibility.Id {
    const box = pixels(tree.windowBounds(id) orelse return null);
    if (!contains(box, x, y)) return null;
    // The last child drawn is on top.
    const children = tree.get(id).?.children;
    var index = children.len;
    while (index > 0) {
        index -= 1;
        if (deepestAt(tree, children[index], x, y)) |hit| return hit;
    }
    return id;
}

fn pixels(rect: zui.geometry.Rect) [4]i32 {
    return .{
        @intFromFloat(@round(rect.x)),
        @intFromFloat(@round(rect.y)),
        @intFromFloat(@round(rect.w)),
        @intFromFloat(@round(rect.h)),
    };
}

fn contains(box: [4]i32, x: i32, y: i32) bool {
    return x >= box[0] and y >= box[1] and x < box[0] + box[2] and y < box[1] + box[3];
}

/// How many code points `text` holds. AT-SPI counts text in them.
fn characterCount(text: []const u8) usize {
    return std.unicode.utf8CountCodepoints(text) catch text.len;
}

/// The byte where code point `offset` of `text` starts, or the end.
fn byteOffset(text: []const u8, offset: i32) usize {
    var index: usize = 0;
    var remaining = offset;
    while (remaining > 0 and index < text.len) : (remaining -= 1) {
        index += std.unicode.utf8ByteSequenceLength(text[index]) catch 1;
    }
    return index;
}

/// The code point offset of byte `index` of `text`.
fn characterOffset(text: []const u8, index: usize) i32 {
    return @intCast(characterCount(text[0..index]));
}

/// `start` to `end` held within the text, where an end of -1 is the end.
fn clampRange(start: i32, end: i32, count: i32) [2]i32 {
    const to = if (end < 0 or end > count) count else end;
    const from = std.math.clamp(start, 0, to);
    return .{ from, to };
}

/// A part of a label's text that the `Text` calls ask for at an offset.
const Unit = enum {
    character,
    word,
    line,

    fn at(unit: Unit, text: []const u8, offset: i32, count: i32) [2]i32 {
        return switch (unit) {
            .character => characterAt(offset, count),
            .word => wordAt(text, offset, count),
            .line => lineAt(text, offset, count),
        };
    }
};

fn characterAt(offset: i32, count: i32) [2]i32 {
    if (offset < 0 or offset >= count) return .{ count, count };
    return .{ offset, offset + 1 };
}

/// The word around `offset`, from its start to the start of the next word,
/// as AT-SPI's word granularity takes it. Words are the runs that
/// `zui.edit.word` finds for moving by word.
fn wordAt(text: []const u8, offset: i32, count: i32) [2]i32 {
    if (offset < 0 or offset >= count) return .{ count, count };
    const at = byteOffset(text, offset);
    // The start of the run that holds `at`, or of the one before the space
    // that holds it.
    const start = word.previousStart(text, grapheme.nextBoundary(text, at));
    var next = word.nextEnd(text, start);
    while (next < text.len and word.kindOf(text[next..grapheme.nextBoundary(text, next)]) == .space) {
        next = grapheme.nextBoundary(text, next);
    }
    return .{ characterOffset(text, start), characterOffset(text, next) };
}

/// The line around `offset`, with the line feed that ends it.
fn lineAt(text: []const u8, offset: i32, count: i32) [2]i32 {
    if (offset < 0 or offset >= count) return .{ count, count };
    const at = byteOffset(text, offset);
    const start = if (std.mem.findScalarLast(u8, text[0..at], '\n')) |feed| feed + 1 else 0;
    const end = if (std.mem.findScalarPos(u8, text, at, '\n')) |feed| feed + 1 else text.len;
    return .{ characterOffset(text, start), characterOffset(text, end) };
}

const testing = std.testing;

/// The counter of `docs/design.md`: a window with a label and a button.
const counter_nodes = [_]accessibility.Node{
    .{ .id = accessibility.window_id, .role = .window, .bounds = .{ .w = 320, .h = 120 }, .origin = .{}, .children = &.{ @fromBackingInt(2), @fromBackingInt(3) } },
    .{ .id = @fromBackingInt(2), .role = .label, .name = "Clicked 0 times", .bounds = .{ .x = 16, .y = 16, .w = 288, .h = 24 } },
    .{ .id = @fromBackingInt(3), .role = .button, .name = "Increment", .bounds = .{ .x = 16, .y = 56, .w = 120, .h = 44 }, .states = .initOne(.focusable), .actions = .initMany(&.{ .click, .focus }) },
};

/// What a test's `ask` was handed: the number of the window, and what was
/// asked of it.
const Asked = struct {
    windows: [4]u32 = undefined,
    requests: [4]accessibility.Request = undefined,
    len: usize = 0,
    accept: bool = true,

    fn ask(asked: *Asked, number: u32, request: accessibility.Request) bool {
        if (!asked.accept) return false;
        asked.windows[asked.len] = number;
        asked.requests[asked.len] = request;
        asked.len += 1;
        return true;
    }
};

/// Builds a call to `path` from a tool, with `args` written by `writeArgs`.
fn buildCall(encoder: *dbus.Encoder, path: []const u8, interface: []const u8, member: []const u8, signature: []const u8) !void {
    encoder.reset();
    try Message.writeHeader(encoder, .{ .kind = .method_call, .serial = 5, .path = path, .interface = interface, .member = member, .signature = signature });
}

/// The counter's application, answering on one end of a socket pair, and
/// a call that the test builds in `request` and reads the reply to from the
/// other end.
const Fixture = struct {
    app: Application,
    pair: dbus.testing.Pair,
    request: dbus.Encoder,
    asked: Asked = .{},

    fn init() !Fixture {
        var app: Application = try .init(testing.allocator, "counter");
        errdefer app.deinit();
        const frame = try app.addFrame(1);
        try frame.tree.apply(testing.allocator, &.{ .nodes = &counter_nodes, .focus = @fromBackingInt(3) });
        try app.register(":1.9", ":1.1", root_path);
        return .{ .app = app, .pair = try .init(testing.allocator, testing.io), .request = .init(testing.allocator) };
    }

    fn deinit(f: *Fixture) void {
        f.app.deinit();
        f.pair.deinit();
        f.request.deinit();
    }

    /// Answers the call in `request` and returns the reply that was sent.
    fn answerCall(f: *Fixture) !Message {
        const message = try Message.parse(Message.finish(&f.request));
        try f.app.answer(&f.pair.connections[0], &message, &f.asked);
        return f.pair.connections[1].receive();
    }
};

test "the application's child is the window, whose children are the label and the button" {
    var f: Fixture = try .init();
    defer f.deinit();
    var buffer: [64]u8 = undefined;

    try buildCall(&f.request, root_path, accessible_interface, "GetChildAtIndex", "i");
    try f.request.writeInt(i32, 0);
    var reply = try f.answerCall();
    try testing.expectEqualStrings("(so)", reply.signature);
    var body = reply.decoder();
    try body.beginStruct();
    try testing.expectEqualStrings(":1.9", try body.readString());
    try testing.expectEqualStrings(nodePath(&buffer, 1, accessibility.window_id), try body.readObjectPath());

    try buildCall(&f.request, nodePath(&buffer, 1, accessibility.window_id), accessible_interface, "GetChildren", "");
    reply = try f.answerCall();
    body = reply.decoder();
    const array = try body.beginArray(.struct_begin);
    var paths: [2][]const u8 = undefined;
    var count: usize = 0;
    while (body.hasNext(array)) : (count += 1) {
        try body.beginStruct();
        _ = try body.readString();
        paths[count] = try body.readObjectPath();
    }
    try testing.expectEqual(2, count);
    try testing.expectEqualStrings(node_prefix ++ "1/2", paths[0]);
    try testing.expectEqualStrings(node_prefix ++ "1/3", paths[1]);
}

test "roles, names and states as libatspi reads them" {
    var f: Fixture = try .init();
    defer f.deinit();

    try buildCall(&f.request, node_prefix ++ "1/3", accessible_interface, "GetRole", "");
    var reply = try f.answerCall();
    var body = reply.decoder();
    try testing.expectEqual(43, try body.readInt(u32));

    try buildCall(&f.request, node_prefix ++ "1/2", properties_interface, "Get", "ss");
    try f.request.writeString(accessible_interface);
    try f.request.writeString("Name");
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqualStrings("s", try body.readVariant());
    try testing.expectEqualStrings("Clicked 0 times", try body.readString());

    try buildCall(&f.request, node_prefix ++ "1/3", accessible_interface, "GetState", "");
    reply = try f.answerCall();
    body = reply.decoder();
    const array = try body.beginArray(.uint32);
    const low = try body.readInt(u32);
    const high = try body.readInt(u32);
    try body.endArray(array);
    const expected: constants.States = .{ .enabled = true, .sensitive = true, .showing = true, .visible = true, .focusable = true, .focused = true };
    try testing.expectEqual(expected.bits(), (@as(u64, high) << 32) | low);

    try buildCall(&f.request, root_path, properties_interface, "Get", "ss");
    try f.request.writeString(accessible_interface);
    try f.request.writeString("Name");
    reply = try f.answerCall();
    body = reply.decoder();
    _ = try body.readVariant();
    try testing.expectEqualStrings("counter", try body.readString());
}

test "the button's click goes to ask, and the reply says whether it was taken" {
    var f: Fixture = try .init();
    defer f.deinit();

    try buildCall(&f.request, node_prefix ++ "1/3", action_interface, "GetName", "i");
    try f.request.writeInt(i32, 0);
    var reply = try f.answerCall();
    var body = reply.decoder();
    try testing.expectEqualStrings("click", try body.readString());

    try buildCall(&f.request, node_prefix ++ "1/3", action_interface, "DoAction", "i");
    try f.request.writeInt(i32, 0);
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expect(try body.readBoolean());
    try testing.expectEqual(1, f.asked.len);
    try testing.expectEqual(1, f.asked.windows[0]);
    try testing.expectEqual(accessibility.Request{ .target = @fromBackingInt(3), .action = .click }, f.asked.requests[0]);

    f.asked.accept = false;
    try buildCall(&f.request, node_prefix ++ "1/3", action_interface, "DoAction", "i");
    try f.request.writeInt(i32, 0);
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expect(!try body.readBoolean());
}

test "extents, and the accessible under a point" {
    var f: Fixture = try .init();
    defer f.deinit();
    var buffer: [64]u8 = undefined;

    try buildCall(&f.request, node_prefix ++ "1/3", component_interface, "GetExtents", "u");
    try f.request.writeInt(u32, coord_window);
    var reply = try f.answerCall();
    var body = reply.decoder();
    try body.beginStruct();
    for ([_]i32{ 16, 56, 120, 44 }) |value| try testing.expectEqual(value, try body.readInt(i32));

    try buildCall(&f.request, nodePath(&buffer, 1, accessibility.window_id), component_interface, "GetAccessibleAtPoint", "iiu");
    try f.request.writeInt(i32, 20);
    try f.request.writeInt(i32, 60);
    try f.request.writeInt(u32, coord_window);
    reply = try f.answerCall();
    body = reply.decoder();
    try body.beginStruct();
    _ = try body.readString();
    try testing.expectEqualStrings(node_prefix ++ "1/3", try body.readObjectPath());

    try buildCall(&f.request, nodePath(&buffer, 1, accessibility.window_id), component_interface, "GetAccessibleAtPoint", "iiu");
    try f.request.writeInt(i32, 400);
    try f.request.writeInt(i32, 60);
    try f.request.writeInt(u32, coord_window);
    reply = try f.answerCall();
    body = reply.decoder();
    try body.beginStruct();
    _ = try body.readString();
    try testing.expectEqualStrings(null_path, try body.readObjectPath());
}

test "a label's text, word by word" {
    var f: Fixture = try .init();
    defer f.deinit();

    try buildCall(&f.request, node_prefix ++ "1/2", text_interface, "GetText", "ii");
    try f.request.writeInt(i32, 0);
    try f.request.writeInt(i32, -1);
    var reply = try f.answerCall();
    var body = reply.decoder();
    try testing.expectEqualStrings("Clicked 0 times", try body.readString());

    try buildCall(&f.request, node_prefix ++ "1/2", text_interface, "GetTextAtOffset", "iu");
    try f.request.writeInt(i32, 10);
    try f.request.writeInt(u32, 1);
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqualStrings("times", try body.readString());
    try testing.expectEqual(10, try body.readInt(i32));
    try testing.expectEqual(15, try body.readInt(i32));

    // A space belongs to the word before it, which runs to the next start.
    try buildCall(&f.request, node_prefix ++ "1/2", text_interface, "GetTextAtOffset", "iu");
    try f.request.writeInt(i32, 9);
    try f.request.writeInt(u32, 1);
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqualStrings("0 ", try body.readString());
    try testing.expectEqual(8, try body.readInt(i32));
    try testing.expectEqual(10, try body.readInt(i32));

    try buildCall(&f.request, node_prefix ++ "1/2", text_interface, "GetTextBeforeOffset", "iu");
    try f.request.writeInt(i32, 10);
    try f.request.writeInt(u32, 1);
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqualStrings("0 ", try body.readString());

    try buildCall(&f.request, node_prefix ++ "1/2", text_interface, "GetStringAtOffset", "iu");
    try f.request.writeInt(i32, 2);
    try f.request.writeInt(u32, 1);
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqualStrings("Clicked ", try body.readString());

    // The button shows its name as no text a tool reads with `Text`.
    try buildCall(&f.request, node_prefix ++ "1/3", text_interface, "GetText", "ii");
    try f.request.writeInt(i32, 0);
    try f.request.writeInt(i32, -1);
    reply = try f.answerCall();
    try testing.expectEqual(.@"error", reply.kind);
}

test "what a tool asks wrongly is refused with the error D-Bus names" {
    var f: Fixture = try .init();
    defer f.deinit();

    try buildCall(&f.request, node_prefix ++ "1/99", accessible_interface, "GetRole", "");
    var reply = try f.answerCall();
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownObject", reply.error_name.?);

    try buildCall(&f.request, node_prefix ++ "1/3", accessible_interface, "GetChildAtIndex", "s");
    try f.request.writeString("zero");
    reply = try f.answerCall();
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", reply.error_name.?);

    try buildCall(&f.request, node_prefix ++ "1/3", accessible_interface, "Frobnicate", "");
    reply = try f.answerCall();
    try testing.expectEqualStrings(Connection.unknown_method, reply.error_name.?);

    try buildCall(&f.request, node_prefix ++ "1/3", properties_interface, "Get", "ss");
    try f.request.writeString(accessible_interface);
    try f.request.writeString("Colour");
    reply = try f.answerCall();
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownProperty", reply.error_name.?);
}

test "the registry sets the application's id" {
    var f: Fixture = try .init();
    defer f.deinit();
    try buildCall(&f.request, root_path, properties_interface, "Set", "ssv");
    try f.request.writeString(application_interface);
    try f.request.writeString("Id");
    try f.request.beginVariant("i");
    try f.request.writeInt(i32, 12);
    const reply = try f.answerCall();
    try testing.expectEqual(.method_return, reply.kind);
    try testing.expectEqual(12, f.app.id);
}

test "two windows are two frames of one application, and each node is its own window's" {
    var f: Fixture = try .init();
    defer f.deinit();
    var buffer: [64]u8 = undefined;
    // A second counter, whose nodes have the same ids as the first's.
    var second = counter_nodes;
    second[0].bounds = .{ .w = 200, .h = 100 };
    second[1].name = "Clicked 5 times";
    const frame = try f.app.addFrame(2);
    try frame.tree.apply(testing.allocator, &.{ .nodes = &second, .focus = null });

    try buildCall(&f.request, root_path, properties_interface, "Get", "ss");
    try f.request.writeString(accessible_interface);
    try f.request.writeString("ChildCount");
    var reply = try f.answerCall();
    var body = reply.decoder();
    _ = try body.readVariant();
    try testing.expectEqual(2, try body.readInt(i32));

    try buildCall(&f.request, root_path, accessible_interface, "GetChildAtIndex", "i");
    try f.request.writeInt(i32, 1);
    reply = try f.answerCall();
    body = reply.decoder();
    try body.beginStruct();
    _ = try body.readString();
    try testing.expectEqualStrings(nodePath(&buffer, 2, accessibility.window_id), try body.readObjectPath());

    // The frame's parent is the application, and it stands second there.
    try buildCall(&f.request, nodePath(&buffer, 2, accessibility.window_id), accessible_interface, "GetIndexInParent", "");
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqual(1, try body.readInt(i32));

    try buildCall(&f.request, node_prefix ++ "2/2", properties_interface, "Get", "ss");
    try f.request.writeString(accessible_interface);
    try f.request.writeString("Name");
    reply = try f.answerCall();
    body = reply.decoder();
    _ = try body.readVariant();
    try testing.expectEqualStrings("Clicked 5 times", try body.readString());

    try buildCall(&f.request, node_prefix ++ "2/3", action_interface, "DoAction", "i");
    try f.request.writeInt(i32, 0);
    reply = try f.answerCall();
    try testing.expectEqual(1, f.asked.len);
    try testing.expectEqual(2, f.asked.windows[0]);

    // The first window closes, and the second is the only child left.
    try testing.expectEqual(Removed{ .root = accessibility.window_id, .index = 0 }, f.app.removeFrame(1).?);
    try buildCall(&f.request, node_prefix ++ "1/2", accessible_interface, "GetRole", "");
    reply = try f.answerCall();
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownObject", reply.error_name.?);
    try buildCall(&f.request, nodePath(&buffer, 2, accessibility.window_id), accessible_interface, "GetIndexInParent", "");
    reply = try f.answerCall();
    body = reply.decoder();
    try testing.expectEqual(0, try body.readInt(i32));
}
