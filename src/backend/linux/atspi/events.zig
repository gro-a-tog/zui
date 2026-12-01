//! What an update changes in a window's tree, as AT-SPI tells a tool: the
//! signals of `org.a11y.atspi.Event.Object` in at-spi2-core's
//! `xml/Event.xml`, each with the body `siiva{sv}`. A name that changed is
//! `PropertyChange` with `accessible-name`, a state that changed is
//! `StateChanged`, a child that joined or left is `ChildrenChanged`, and
//! the focus that moved is `StateChanged` with `focused` on the node that
//! lost it and on the one that took it. A window that takes or loses the
//! keyboard's focus is `StateChanged` with `active` on its frame, and
//! `Activate` or `Deactivate` of `org.a11y.atspi.Event.Window`, which Orca
//! listens for to know where the user works.
//!
//! A signal goes out only when a tool registered for its event, as the
//! registry's `GetRegisteredEvents` and its two signals say, which
//! at-spi2-core's `xml/Registry.xml` allows a provider to honor. With no
//! tool registered, an update sends nothing.
//!
//! `diff` compares an update with the tree before it is applied, and
//! `send` writes the signals after, when the tree names what they refer
//! to. The events of one update collect in a list that keeps its capacity,
//! as the scratch of std/zig/Ast.zig's parser does.

const std = @import("std");
const Allocator = std.mem.Allocator;

const dbus = @import("dbus");
const Connection = dbus.Connection;

const zui = @import("zui");
const accessibility = zui.accessibility;
const Application = @import("Application.zig");
const constants = @import("constants.zig");

pub const object_interface = "org.a11y.atspi.Event.Object";
pub const window_interface = "org.a11y.atspi.Event.Window";

/// One change a tool hears of.
pub const Event = union(enum) {
    /// The node's name changed.
    name: accessibility.Id,
    /// State `index` of `constants.States` turned on or off.
    state: struct { id: accessibility.Id, index: u6, on: bool },
    /// `child` joined `parent` at `index`.
    child_added: Child,
    /// `child` left `parent`, where it was at `index`.
    child_removed: Child,
    /// The window whose node is `id` took the keyboard's focus, or lost it.
    window: struct { id: accessibility.Id, is_active: bool },

    pub const Child = struct {
        /// The parent, which is the window's node, any other node, or for
        /// the window itself, null, which stands for the application.
        parent: ?accessibility.Id,
        /// Where the child is among the parent's. Under the application it
        /// is where the window's frame stands, which `send` works out.
        index: u32,
        child: accessibility.Id,
    };

    /// The name of the event as a tool registers for it, such as
    /// `object:state-changed:focused`.
    pub fn typeName(event: Event, buffer: *[64]u8) []const u8 {
        return switch (event) {
            .name => "object:property-change:accessible-name",
            .state => |state| std.mem.print(buffer, "object:state-changed:{s}", .{constants.States.nameOf(state.index)}) catch unreachable,
            .child_added => "object:children-changed:add",
            .child_removed => "object:children-changed:remove",
            .window => |window| if (window.is_active) "window:activate" else "window:deactivate",
        };
    }
};

/// Appends to `events` what `update` changes in `tree`, which it has not
/// been applied to yet.
pub fn diff(gpa: Allocator, tree: *const accessibility.Tree, update: *const accessibility.Update, events: *std.ArrayList(Event)) Allocator.Error!void {
    // A tree that is empty learns of the window as the application's new
    // child, which says whether it is active, and a tool that has seen
    // nothing needs nothing more.
    if (tree.root == null) {
        try events.append(gpa, .{ .child_added = .{ .parent = null, .index = 0, .child = update.root } });
        for (update.nodes) |*node| {
            if (node.id != update.root or !node.states.contains(.active)) continue;
            try events.append(gpa, .{ .window = .{ .id = node.id, .is_active = true } });
        }
        return;
    }
    for (update.nodes) |*node| {
        const old = tree.get(node.id) orelse continue;
        if (!std.mem.eql(u8, old.name, node.name)) try events.append(gpa, .{ .name = node.id });

        // The focus is no state of a node's own, and moves below.
        const before = constants.statesOf(&old, false).bits();
        const after = constants.statesOf(node, false).bits();
        var changed = before ^ after;
        while (changed != 0) : (changed &= changed - 1) {
            const index: u6 = @intCast(@ctz(changed));
            try events.append(gpa, .{ .state = .{ .id = node.id, .index = index, .on = (after >> index) & 1 == 1 } });
        }
        const is_active = node.states.contains(.active);
        if (old.states.contains(.active) != is_active) try events.append(gpa, .{ .window = .{ .id = node.id, .is_active = is_active } });

        if (std.mem.eql(accessibility.Id, old.children, node.children)) continue;
        for (old.children, 0..) |child, index| {
            if (std.mem.findScalar(accessibility.Id, node.children, child) != null) continue;
            try events.append(gpa, .{ .child_removed = .{ .parent = node.id, .index = @intCast(index), .child = child } });
        }
        for (node.children, 0..) |child, index| {
            if (std.mem.findScalar(accessibility.Id, old.children, child) != null) continue;
            try events.append(gpa, .{ .child_added = .{ .parent = node.id, .index = @intCast(index), .child = child } });
        }
    }
    if (update.focus != tree.focus) {
        const focused: u6 = @intCast(@bitOffsetOf(constants.States, "focused"));
        if (tree.focus) |id| try events.append(gpa, .{ .state = .{ .id = id, .index = focused, .on = false } });
        if (update.focus) |id| try events.append(gpa, .{ .state = .{ .id = id, .index = focused, .on = true } });
    }
}

/// The events that tools registered for, by their names, as the registry
/// keeps them. A name such as `object:state-changed` takes every event
/// whose name starts with it and a colon. The registry of at-spi2-core 2.58
/// spells a name as `Object:StateChanged:Focused` where a tool writes
/// `object:state-changed:focused`, so names compare in `canonical` form.
pub const Listeners = struct {
    names: std.ArrayList([]u8) = .empty,
    /// Whether the registry could not say, so that every event goes out.
    is_unknown: bool = false,

    pub fn deinit(listeners: *Listeners, gpa: Allocator) void {
        listeners.clear(gpa);
        listeners.names.deinit(gpa);
        listeners.* = undefined;
    }

    pub fn clear(listeners: *Listeners, gpa: Allocator) void {
        for (listeners.names.items) |name| gpa.free(name);
        listeners.names.clearRetainingCapacity();
        listeners.is_unknown = false;
    }

    pub fn add(listeners: *Listeners, gpa: Allocator, name: []const u8) Allocator.Error!void {
        var buffer: [max_name_len]u8 = undefined;
        try listeners.names.ensureUnusedCapacity(gpa, 1);
        listeners.names.appendAssumeCapacity(try gpa.dupe(u8, canonical(&buffer, name)));
    }

    /// Takes out one registration of `name`, as a tool that stops
    /// listening for it takes it out of the registry.
    pub fn remove(listeners: *Listeners, gpa: Allocator, name: []const u8) void {
        var buffer: [max_name_len]u8 = undefined;
        const form = canonical(&buffer, name);
        for (listeners.names.items, 0..) |known, index| {
            if (!std.mem.eql(u8, known, form)) continue;
            gpa.free(listeners.names.swapRemove(index));
            return;
        }
    }

    /// Whether a tool listens for the event named `type_name`.
    pub fn wants(listeners: *const Listeners, type_name: []const u8) bool {
        if (listeners.is_unknown) return true;
        var buffer: [max_name_len]u8 = undefined;
        const form = canonical(&buffer, type_name);
        for (listeners.names.items) |name| {
            const prefix = std.mem.trimEnd(u8, name, ":");
            if (!std.mem.startsWith(u8, form, prefix)) continue;
            if (form.len == prefix.len or form[prefix.len] == ':') return true;
        }
        return false;
    }

    /// The longest event name compared. The longest that AT-SPI defines,
    /// `object:property-change:accessible-table-column-description`, is 58.
    const max_name_len = 128;

    /// The spelling in which two names of one event compare equal: lower
    /// case, with no hyphens. `object:property-change:accessible-name` and
    /// `Object:PropertyChange:AccessibleName` are both
    /// `object:propertychange:accessiblename`.
    fn canonical(buffer: *[max_name_len]u8, name: []const u8) []const u8 {
        var len: usize = 0;
        for (name) |byte| {
            if (byte == '-') continue;
            if (len == buffer.len) break;
            buffer[len] = std.ascii.toLower(byte);
            len += 1;
        }
        return buffer[0..len];
    }
};

/// Sends the signal of each event a tool listens for, from the objects of
/// `frame`, the window of `app` whose tree the update has been applied to.
pub fn send(connection: *Connection, app: *const Application, frame: *const Application.Frame, listeners: *const Listeners, events: []const Event) Connection.WriteError!void {
    for (events) |event| {
        var name_buffer: [64]u8 = undefined;
        if (!listeners.wants(event.typeName(&name_buffer))) continue;
        try sendOne(connection, app, frame, event);
    }
}

fn sendOne(connection: *Connection, app: *const Application, frame: *const Application.Frame, event: Event) Connection.WriteError!void {
    var path_buffer: [64]u8 = undefined;
    const out = &connection.out;
    switch (event) {
        .name => |id| {
            const node = frame.tree.get(id) orelse return;
            try connection.beginSignal(Application.nodePath(&path_buffer, frame.number, id), object_interface, "PropertyChange", "siiva{sv}");
            try out.writeString("accessible-name");
            try out.writeInt(i32, 0);
            try out.writeInt(i32, 0);
            try out.beginVariant("s");
            try out.writeString(node.name);
        },
        .state => |state| {
            try connection.beginSignal(Application.nodePath(&path_buffer, frame.number, state.id), object_interface, "StateChanged", "siiva{sv}");
            try out.writeString(constants.States.nameOf(state.index));
            try out.writeInt(i32, @intFromBool(state.on));
            try out.writeInt(i32, 0);
            try out.beginVariant("i");
            try out.writeInt(i32, 0);
        },
        .child_added, .child_removed => |change| {
            const path = if (change.parent) |parent| Application.nodePath(&path_buffer, frame.number, parent) else Application.root_path;
            const index = if (change.parent == null) app.childIndexOf(frame) orelse return else change.index;
            try beginChildrenChanged(connection, path, if (event == .child_added) "add" else "remove", index);
            try writeReference(out, app, frame.number, change.child);
        },
        .window => |window| {
            // As AccessKit sends it: the event's kind is the member, and
            // what the tool may show is the window's name.
            const name = if (frame.tree.get(window.id)) |node| node.name else "";
            try connection.beginSignal(Application.nodePath(&path_buffer, frame.number, window.id), window_interface, if (window.is_active) "Activate" else "Deactivate", "siiva{sv}");
            try out.writeString("");
            try out.writeInt(i32, 0);
            try out.writeInt(i32, 0);
            try out.beginVariant("s");
            try out.writeString(name);
        },
    }
    try endSignal(connection);
}

/// Sends that the frame of window `number`, which `Application.removeFrame`
/// took out, left the application, when a tool listens for it.
pub fn sendFrameRemoved(connection: *Connection, app: *const Application, listeners: *const Listeners, number: u32, removed: Application.Removed) Connection.WriteError!void {
    if (!listeners.wants("object:children-changed:remove")) return;
    try beginChildrenChanged(connection, Application.root_path, "remove", removed.index);
    try writeReference(&connection.out, app, number, removed.root);
    try endSignal(connection);
}

fn beginChildrenChanged(connection: *Connection, path: []const u8, detail: []const u8, index: usize) Connection.WriteError!void {
    try connection.beginSignal(path, object_interface, "ChildrenChanged", "siiva{sv}");
    try connection.out.writeString(detail);
    try connection.out.writeInt(i32, @intCast(index));
    try connection.out.writeInt(i32, 0);
    try connection.out.beginVariant("(so)");
}

/// A reference to the object of node `id` of window `number`, `(so)`.
fn writeReference(out: *dbus.Encoder, app: *const Application, number: u32, id: accessibility.Id) Connection.WriteError!void {
    var buffer: [64]u8 = undefined;
    try out.beginStruct();
    try out.writeString(app.bus_name.items);
    try out.writeObjectPath(Application.nodePath(&buffer, number, id));
}

/// Writes the last argument, which carries nothing a tool reads from zui,
/// and sends the signal.
fn endSignal(connection: *Connection) Connection.WriteError!void {
    connection.out.endArray(try connection.out.beginArray(.dict_entry_begin));
    try connection.send();
}

const testing = std.testing;

fn testId(n: u64) accessibility.Id {
    return @fromBackingInt(n);
}

const counter = [_]accessibility.Node{
    .{ .id = accessibility.window_id, .role = .window, .origin = .{}, .children = &.{ testId(2), testId(3) } },
    .{ .id = testId(2), .role = .label, .name = "Clicked 0 times" },
    .{ .id = testId(3), .role = .button, .name = "Increment", .states = .initOne(.focusable) },
};

test "the first update tells of the window and nothing else" {
    var tree: accessibility.Tree = .empty;
    defer tree.deinit(testing.allocator);
    var events: std.ArrayList(Event) = .empty;
    defer events.deinit(testing.allocator);
    try diff(testing.allocator, &tree, &.{ .nodes = &counter, .focus = null }, &events);
    try testing.expectEqualSlices(Event, &.{.{ .child_added = .{ .parent = null, .index = 0, .child = accessibility.window_id } }}, events.items);
}

test "a new name, a new state, a child that left and the focus that moved" {
    var tree: accessibility.Tree = .empty;
    defer tree.deinit(testing.allocator);
    try tree.apply(testing.allocator, &.{ .nodes = &counter, .focus = null });

    var events: std.ArrayList(Event) = .empty;
    defer events.deinit(testing.allocator);
    var disabled: accessibility.States = .initOne(.focusable);
    disabled.insert(.disabled);
    try diff(testing.allocator, &tree, &.{ .nodes = &.{
        .{ .id = accessibility.window_id, .role = .window, .origin = .{}, .children = &.{testId(3)} },
        .{ .id = testId(3), .role = .button, .name = "Increment", .states = disabled },
    }, .focus = testId(3) }, &events);

    const focused: u6 = @intCast(@bitOffsetOf(constants.States, "focused"));
    const enabled: u6 = @intCast(@bitOffsetOf(constants.States, "enabled"));
    const sensitive: u6 = @intCast(@bitOffsetOf(constants.States, "sensitive"));
    try testing.expectEqualSlices(Event, &.{
        .{ .child_removed = .{ .parent = accessibility.window_id, .index = 0, .child = testId(2) } },
        .{ .state = .{ .id = testId(3), .index = enabled, .on = false } },
        .{ .state = .{ .id = testId(3), .index = sensitive, .on = false } },
        .{ .state = .{ .id = testId(3), .index = focused, .on = true } },
    }, events.items);

    events.clearRetainingCapacity();
    try diff(testing.allocator, &tree, &.{ .nodes = &.{.{ .id = testId(2), .role = .label, .name = "Clicked 1 times" }}, .focus = null }, &events);
    try testing.expectEqualSlices(Event, &.{.{ .name = testId(2) }}, events.items);
}

test "a window that takes or loses the keyboard's focus is activated or deactivated" {
    var tree: accessibility.Tree = .empty;
    defer tree.deinit(testing.allocator);
    var events: std.ArrayList(Event) = .empty;
    defer events.deinit(testing.allocator);
    var active = counter;
    active[0].states = .initOne(.active);
    try diff(testing.allocator, &tree, &.{ .nodes = &active, .focus = testId(3) }, &events);
    try testing.expectEqualSlices(Event, &.{
        .{ .child_added = .{ .parent = null, .index = 0, .child = accessibility.window_id } },
        .{ .window = .{ .id = accessibility.window_id, .is_active = true } },
    }, events.items);
    try tree.apply(testing.allocator, &.{ .nodes = &active, .focus = testId(3) });

    // The window loses the focus. Its node comes alone, and no node is
    // focused any more.
    events.clearRetainingCapacity();
    try diff(testing.allocator, &tree, &.{ .nodes = counter[0..1], .focus = null }, &events);
    const active_state: u6 = @intCast(@bitOffsetOf(constants.States, "active"));
    const focused: u6 = @intCast(@bitOffsetOf(constants.States, "focused"));
    try testing.expectEqualSlices(Event, &.{
        .{ .state = .{ .id = accessibility.window_id, .index = active_state, .on = false } },
        .{ .window = .{ .id = accessibility.window_id, .is_active = false } },
        .{ .state = .{ .id = testId(3), .index = focused, .on = false } },
    }, events.items);
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("object:state-changed:active", events.items[0].typeName(&buffer));
    try testing.expectEqualStrings("window:deactivate", events.items[1].typeName(&buffer));
}

test "a listener takes the events whose names start with what it registered" {
    var listeners: Listeners = .{};
    defer listeners.deinit(testing.allocator);
    var buffer: [64]u8 = undefined;
    const focus_event: Event = .{ .state = .{ .id = testId(3), .index = @intCast(@bitOffsetOf(constants.States, "focused")), .on = true } };
    try testing.expect(!listeners.wants(focus_event.typeName(&buffer)));

    try listeners.add(testing.allocator, "object:state-changed:");
    try testing.expect(listeners.wants(focus_event.typeName(&buffer)));
    try testing.expect(!listeners.wants((Event{ .name = testId(2) }).typeName(&buffer)));

    try listeners.add(testing.allocator, "object:property-change:accessible-name");
    try testing.expect(listeners.wants((Event{ .name = testId(2) }).typeName(&buffer)));
    // A registration names a whole part, not the start of one.
    try testing.expect(!listeners.wants("object:property-change:accessible-name-extra"));

    listeners.remove(testing.allocator, "object:state-changed:");
    try testing.expect(!listeners.wants(focus_event.typeName(&buffer)));
}

test "the registry's spelling of an event takes the events a tool spells another way" {
    var listeners: Listeners = .{};
    defer listeners.deinit(testing.allocator);
    var buffer: [64]u8 = undefined;
    try listeners.add(testing.allocator, "Object:PropertyChange:AccessibleName");
    try testing.expect(listeners.wants((Event{ .name = testId(2) }).typeName(&buffer)));
    try listeners.add(testing.allocator, "Object:ChildrenChanged");
    try testing.expect(listeners.wants("object:children-changed:remove"));
    listeners.remove(testing.allocator, "Object:PropertyChange:AccessibleName");
    try testing.expect(!listeners.wants((Event{ .name = testId(2) }).typeName(&buffer)));
}
