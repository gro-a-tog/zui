//! Element state: a value that a body keeps by an element, or by a key it
//! names, across the renders of its view, as gpui's `use_state`,
//! `use_keyed_state` and `with_element_state` keep one by an element's id.
//!
//! `Ui.elementState` makes a value on first use from what the body hands it, and
//! the renders after hand back the same value. A value kept by an element
//! stays while a render of its view declares that element, and one kept by
//! a key the body names stays while each render asks for it. Either goes
//! when its view goes. Writing it through `Handle.set` marks the view that
//! owns it to run on the next frame, as a wake does, and runs no other
//! body.
//!
//! The window keeps every value in one map, by key, as `measured_list`
//! keeps its lists and `field.Store` its fields, so a steady frame that
//! asks for values it has allocates nothing. A value of any type sits
//! behind a `Header` that knows how to free it, and is recovered with
//! `@fieldParentPtr`, as `view.Instance` recovers a view's state, which is
//! how std/Io/Writer.zig recovers each implementation from its interface.
//! The function pointer of `free` also names the type, as `view.Instance`
//! tells its types apart, so a key that a body asks for as another type
//! starts over from the value the body hands it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Tape = @import("Tape.zig");
const type_tag = @import("type_tag.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");

/// The most alignment a kept value may need.
pub const max_align = view.max_align;

/// The start of every kept value: all that the window knows of a value whose
/// type it cannot name.
pub const Header = struct {
    freeFn: *const fn (header: *align(max_align) Header, gpa: Allocator) void,
    /// The tag of the `Instance` type the header starts. A release build
    /// folds the `free` of two types of one size into one function, so
    /// `freeFn` names no type.
    type_tag: type_tag.Tag,

    /// Runs the value's `deinit`, if its type has one, and frees it.
    pub fn free(header: *align(max_align) Header, gpa: Allocator) void {
        header.freeFn(header, gpa);
    }
};

/// One kept value of type `T`: its header, then the value.
pub fn Instance(comptime T: type) type {
    return struct {
        header: Header align(max_align),
        value: T,

        const Self = @This();

        comptime {
            if (@alignOf(T) > max_align) @compileError(@typeName(T) ++ " needs more alignment than a kept value may have");
        }

        pub fn create(gpa: Allocator, initial: T) Allocator.Error!*align(max_align) Header {
            const self = try gpa.create(Self);
            self.* = .{ .header = .{ .freeFn = free, .type_tag = type_tag.of(Self) }, .value = initial };
            return &self.header;
        }

        /// Whether `header` starts a value of this type.
        pub fn owns(header: *align(max_align) const Header) bool {
            return header.type_tag == type_tag.of(Self);
        }

        /// The value. `header` must start a value of this type.
        pub fn valueOf(header: *align(max_align) Header) *T {
            std.debug.assert(owns(header));
            const self: *Self = @fieldParentPtr("header", header);
            return &self.value;
        }

        fn free(header: *align(max_align) Header, gpa: Allocator) void {
            const self: *Self = @fieldParentPtr("header", header);
            if (comptime std.meta.hasFn(T, "deinit")) self.value.deinit();
            gpa.destroy(self);
        }
    };
}

/// What the window keeps of one value.
pub const Entry = struct {
    header: *align(max_align) Header,
    /// The view whose body keeps it, and that view's key, which tells it
    /// from a view that took the same row since.
    view: u32,
    view_key: Tape.Key,
    /// For a value kept by an element, where the element stood when the
    /// body last asked for it, which a render that declares the element in
    /// the same place finds at once. `by_name` for a value kept by a key
    /// the body named.
    node: u32,
    /// The view's `renders` when the value was last found kept: when its
    /// body last asked for it, or the sweep last found its element
    /// declared. A view whose `renders` is still this rendered nothing
    /// since, so the sweep passes over it.
    renders: u32,

    pub const by_name = std.math.maxInt(u32);
};

/// Every value the window keeps, by the key of its element or the key the
/// body named.
pub const Store = struct {
    entries: std.array_hash_map.Auto(Tape.Key, Entry) = .empty,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        for (store.entries.values()) |entry| entry.header.free(gpa);
        store.entries.deinit(gpa);
        store.* = undefined;
    }
};

/// A value that a body keeps, as `Ui.elementState` and `Ui.keyedState` hand it
/// over. It points into the window, so a body uses it while it runs, or
/// from the thread that runs the window until the view next renders.
pub fn Handle(comptime T: type) type {
    return struct {
        /// The value, or null when keeping it failed for want of memory, in
        /// which case the frame fails too.
        value: ?*T,
        /// What the body handed for a value it had not kept, which `get`
        /// returns when keeping failed.
        initial: T,
        core: *Core,
        view: u32,
        view_key: Tape.Key,

        const Self = @This();

        /// The value as it is now.
        pub fn get(handle: Self) T {
            const value = handle.value orelse return handle.initial;
            return value.*;
        }

        /// Writes `value` and runs the body of the view that keeps it on the
        /// next frame, as a wake does.
        pub fn set(handle: Self, value: T) void {
            const kept = handle.value orelse return;
            kept.* = value;
            handle.notify();
        }

        /// Marks the view that keeps the value to run on the next frame, for
        /// a change made through `value` in place. The views above it run as
        /// the way to it, and no other body runs. A view that is gone is
        /// left alone.
        pub fn notify(handle: Self) void {
            if (handle.core.by_key.get(handle.view_key) != handle.view) return;
            handle.core.invalidate(handle.view);
        }
    };
}

/// The value of type `T` that view `index`, whose key is `view_key`, keeps
/// under `key`, made from `initial` when it keeps none. `node` is the
/// element that keeps it, or `Entry.by_name`. It marks the value as asked
/// for in the view's last render, so that the sweep keeps it, which an
/// event pass may ask too.
pub fn keep(core: *Core, comptime T: type, key: Tape.Key, index: u32, view_key: Tape.Key, node: u32, initial: T) Allocator.Error!*T {
    const gpa = core.gpa;
    const result = try core.element_states.entries.getOrPut(gpa, key);
    const entry = result.value_ptr;
    var is_new = !result.found_existing;
    if (!is_new and !Instance(T).owns(entry.header)) {
        entry.header.free(gpa);
        is_new = true;
    }
    if (is_new) {
        entry.header = Instance(T).create(gpa, initial) catch |err| {
            core.element_states.entries.swapRemoveAt(result.index);
            return err;
        };
    }
    entry.view = index;
    entry.view_key = view_key;
    entry.node = node;
    entry.renders = core.views.items(.renders)[index];
    return Instance(T).valueOf(entry.header);
}

/// The key under which a body keeps a value by `id`, a key it names, in
/// the view whose key is `view_key`. It mixes in a constant, so that it is
/// no element's key, though `Tape.hashKey` makes those from the same
/// parts.
pub fn namedKey(view_key: Tape.Key, id: Tape.Id) Tape.Key {
    return @fromBackingInt(@backingInt(Tape.hashKey(view_key, id, 0)) ^ 0x6a09e667f3bcc909);
}

/// Frees each value whose view rendered since the value was last found
/// kept and did not keep it: one kept by an element its view's tape no
/// longer declares, or one kept by a name that the last render did not ask
/// for. Frees those of views that are gone too. `Window` calls it once at
/// the end of each `render` of a window that keeps any value, and not at
/// the end of each body, so that a frame pays one test for it however many
/// bodies run. Out of line, as `measured_list.sweep` is.
pub noinline fn sweep(core: *Core) void {
    const entries = &core.element_states.entries;
    const views = core.views.slice();
    var i = entries.count();
    while (i > 0) {
        i -= 1;
        const entry = &entries.values()[i];
        const is_gone = entry.view >= views.len or views.items(.key)[entry.view] != entry.view_key or core.by_key.get(entry.view_key) != entry.view;
        if (!is_gone) {
            const renders = views.items(.renders)[entry.view];
            if (entry.renders == renders) continue;
            if (entry.node != Entry.by_name and isDeclared(&views.items(.tape)[entry.view], entries.keys()[i], &entry.node)) {
                entry.renders = renders;
                continue;
            }
        }
        entry.header.free(core.gpa);
        entries.swapRemoveAt(i);
    }
}

/// Whether `tape` declares the element whose key is `key`, looking first
/// where it stood, `node`, which it moves to where it stands now.
fn isDeclared(tape: *const Tape, key: Tape.Key, node: *u32) bool {
    const keys = tape.nodes.items(.key);
    if (node.* < keys.len and keys[node.*] == key) return true;
    const found = std.mem.findScalar(Tape.Key, keys, key) orelse return false;
    node.* = @intCast(found);
    return true;
}

test "a header names its value's type where a release build folds the types' functions into one" {
    // A release build folds the `free` of two types of one size with no
    // `deinit` into one function, so a `u32` and an `f32` kept under one key
    // would otherwise each pass for the other.
    const gpa = std.testing.allocator;
    const whole = try Instance(u32).create(gpa, 3);
    defer whole.free(gpa);
    const ratio = try Instance(f32).create(gpa, 0.5);
    defer ratio.free(gpa);
    try std.testing.expect(Instance(u32).owns(whole) and !Instance(f32).owns(whole));
    try std.testing.expect(Instance(f32).owns(ratio) and !Instance(u32).owns(ratio));
}

test "a value is recovered as its own type and freed through its header" {
    const gpa = std.testing.allocator;
    const Counted = struct {
        count: u32,
        dropped: *u32,

        pub fn deinit(self: *@This()) void {
            self.dropped.* += 1;
        }
    };
    var dropped: u32 = 0;
    const counted = try Instance(Counted).create(gpa, .{ .count = 3, .dropped = &dropped });
    const plain = try Instance(u64).create(gpa, 7);
    try std.testing.expect(Instance(Counted).owns(counted));
    try std.testing.expect(!Instance(u64).owns(counted));
    try std.testing.expectEqual(3, Instance(Counted).valueOf(counted).count);
    try std.testing.expectEqual(7, Instance(u64).valueOf(plain).*);
    counted.free(gpa);
    plain.free(gpa);
    try std.testing.expectEqual(1, dropped);
}

test "a named key is no element's key" {
    const view_key: Tape.Key = @fromBackingInt(1);
    const id: Tape.Id = .named("open");
    try std.testing.expect(namedKey(view_key, id) != Tape.hashKey(view_key, id, 0));
    try std.testing.expectEqual(namedKey(view_key, id), namedKey(view_key, id));
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// Two disclosures, each a view that keeps by its header whether it is open,
/// and a counter the root keeps by a name while `keeps_count` holds.
const Panel = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        /// Which disclosures the root mounts.
        shown: [2]bool = .{ true, true },
        keeps_count: bool = true,
        /// The handles of the last render of each disclosure, which a test
        /// writes through as a worker or a later event would.
        handles: [2]?Handle(bool) = .{ null, null },
        runs: [2]u32 = .{ 0, 0 },
        open: [2]bool = .{ false, false },
        count: u32 = 0,
    };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .gap = 4 });
        defer ui.close(root);
        if (props.log.keeps_count) {
            const count = ui.keyedState(u32, .named("count"), 10);
            props.log.count = count.get();
        }
        for (props.log.shown, 0..) |is_shown, i| {
            if (is_shown) _ = ui.mount(Disclosure, .{ .log = props.log, .index = @intCast(i) }, .{ .id = .index(i), .width = .fill });
        }
    }

    const Disclosure = struct {
        pub const Props = struct { log: *Log, index: u32 };

        pub fn render(_: *Disclosure, ui: *Ui, props: Disclosure.Props) !void {
            const log = props.log;
            const box = ui.open(.{ .width = .fill });
            defer ui.close(box);
            const header = ui.open(.{ .id = .named("header"), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true });
            ui.close(header);
            const open = ui.elementState(bool, header, false);
            if (ui.wasClicked(header)) open.set(!open.get());
            if (ui.mode == .render) {
                log.runs[props.index] += 1;
                log.open[props.index] = open.get();
                log.handles[props.index] = open;
            }
            if (open.get()) ui.close(ui.open(.{ .height = .{ .fixed = 40 } }));
        }
    };
};

test "a value is made on first use and kept across renders" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try harness.openWindow(Panel, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try testing.expectEqual(3, driver.window.core.element_states.entries.count());
    try testing.expectEqual([2]bool{ false, false }, log.open);
    try testing.expectEqual(10, log.count);

    // A click opens the first, and the state stands through renders that
    // other reasons cause.
    try driver.click(.{ .id = .named("header"), .in = .index(0) });
    try testing.expectEqual([2]bool{ true, false }, log.open);
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual([2]bool{ true, false }, log.open);
    try testing.expectEqual(3, driver.window.core.element_states.entries.count());
    try testing.expectEqual(0, driver.lastFrame().allocations);
}

test "writing a value runs the view that keeps it and the views above it, and no other" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try harness.openWindow(Panel, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    const runs = log.runs;
    log.handles[1].?.set(true);
    try driver.settle();
    try testing.expectEqual(true, log.open[1]);
    try testing.expectEqual(runs[0], log.runs[0]);
    try testing.expectEqual(runs[1] + 1, log.runs[1]);
    // The root, as the way to the view, and the view.
    try testing.expectEqual(2, driver.lastFrame().stats.views_rendered);
}

test "a value goes with its element, with its view, and when its name is not asked for" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try harness.openWindow(Panel, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.click(.{ .id = .named("header"), .in = .index(1) });
    try testing.expectEqual(true, log.open[1]);

    // The second disclosure goes, and its state with it.
    log.shown[1] = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(2, driver.window.core.element_states.entries.count());

    // A render that does not ask for the count drops it.
    log.keeps_count = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(1, driver.window.core.element_states.entries.count());

    // Back, each starts over from what the body hands it.
    log.shown[1] = true;
    log.keeps_count = true;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(false, log.open[1]);
    try testing.expectEqual(10, log.count);
    try testing.expectEqual(3, driver.window.core.element_states.entries.count());
}
