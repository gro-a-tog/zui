//! Rectangles a body read: where the last layout put an element, in window
//! coordinates, as gpui's `on_children_prepainted` hands a parent where
//! its children landed.
//!
//! `Ui.elementRect` reads one while a body renders, and the window keeps the read
//! by the element's key with the rectangle it answered. Once a frame has
//! painted, `check` finds where each element stands now, and a view whose
//! element moved, grew or went runs again, in the same frame where it can.
//! A view whose elements stayed where it read them runs no body for them,
//! as a view that read `Ui.inherited` runs again only when what it read
//! changed. A read stays while each render of its view asks for it.
//!
//! The reads live in one map by key, as `element_state` keeps its values,
//! so a steady frame that reads what it read before allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const Tape = @import("Tape.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");

/// What the window keeps of one read.
pub const Read = struct {
    /// The view whose body read it, and that view's key, which tells it
    /// from a view that took the same row since.
    view: u32,
    view_key: Tape.Key,
    /// Where the element stood in its view's tape when the body read it,
    /// which `check` looks at first.
    node: u32,
    /// The view's `renders` when its body last read it.
    renders: u32,
    /// What the read answers: the element's rectangle in window coordinates
    /// as the last check found it, or null before a frame laid the element
    /// out, and for an element that is gone.
    rect: ?geometry.Rect,
};

/// Every read of the window's bodies, by the key of the element read.
pub const Store = struct {
    reads: std.array_hash_map.Auto(Tape.Key, Read) = .empty,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        store.reads.deinit(gpa);
        store.* = undefined;
    }
};

/// The rectangle of the element whose key is `key`, at `node` of view
/// `index`, as the last check found it. A body that renders keeps the read,
/// which the next check compares.
pub fn read(core: *Core, key: Tape.Key, index: u32, node: u32, is_render: bool) Allocator.Error!?geometry.Rect {
    if (!is_render) {
        const found = core.element_rects.reads.get(key) orelse return null;
        return found.rect;
    }
    const views = core.views.slice();
    const result = try core.element_rects.reads.getOrPut(core.gpa, key);
    if (!result.found_existing) result.value_ptr.rect = null;
    const entry = result.value_ptr;
    entry.view = index;
    entry.view_key = views.items(.key)[index];
    entry.node = node;
    entry.renders = views.items(.renders)[index];
    return entry.rect;
}

/// Finds where each element a body read stands now, and marks to run each
/// view whose element stands elsewhere. Returns whether it marked one.
/// Inline, with the work out of line, as `field.place` is, so that a frame
/// of a window whose bodies read none pays one test of a length.
pub inline fn check(core: *Core) bool {
    if (core.element_rects.reads.count() == 0) return false;
    return checkAll(core);
}

noinline fn checkAll(core: *Core) bool {
    var is_marked = false;
    const views = core.views.slice();
    for (core.element_rects.reads.keys(), core.element_rects.reads.values()) |key, *entry| {
        if (!isMounted(core, views, entry.view, entry.view_key)) continue;
        const now = placedRect(core, entry.view, key, &entry.node);
        if (eql(now, entry.rect)) continue;
        entry.rect = now;
        core.invalidate(entry.view);
        is_marked = true;
    }
    return is_marked;
}

fn eql(a: ?geometry.Rect, b: ?geometry.Rect) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return x.x == y.x and x.y == y.y and x.w == y.w and x.h == y.h;
}

/// Forgets the reads of view `index` that the render ending now did not
/// make, and those of views that are gone. `Window` calls it at the end of
/// each render of a window whose bodies read any. Out of line, as
/// `measured_list.sweep` is.
pub noinline fn sweep(core: *Core, index: u32) void {
    const reads = &core.element_rects.reads;
    const views = core.views.slice();
    var i = reads.count();
    while (i > 0) {
        i -= 1;
        const entry = reads.values()[i];
        const is_gone = !isMounted(core, views, entry.view, entry.view_key);
        if (!is_gone and (entry.view != index or entry.renders == views.items(.renders)[index])) continue;
        reads.swapRemoveAt(i);
    }
}

fn isMounted(core: *const Core, views: std.MultiArrayList(view.Record).Slice, index: u32, key: Tape.Key) bool {
    return index < views.len and views.items(.key)[index] == key and core.by_key.get(key) == index;
}

/// Where the element whose key is `key` in view `index` stands in the
/// window, as the last frame laid it out and the scroll containers around
/// it and around the slots of its views moved it, or null when the view's
/// tape no longer declares it. `node` is where to look first, and where
/// the element was found.
fn placedRect(core: *const Core, index: u32, key: Tape.Key, node: *u32) ?geometry.Rect {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    const keys = tape.nodes.items(.key);
    if (node.* >= keys.len or keys[node.*] != key) {
        node.* = @intCast(std.mem.findScalar(Tape.Key, keys, key) orelse return null);
    }
    const scale = core.scene.scale;
    var rect = tape.nodes.items(.rect)[node.*];
    var moved = hit.shift(tape, node.*, scale);
    var at = index;
    while (at != Core.root) {
        rect.x -= moved.x;
        rect.y -= moved.y;
        const parent = views.items(.parent)[at];
        const slot = views.items(.slot)[at];
        const outer = &views.items(.tape)[parent];
        const nodes = outer.nodes.slice();
        const padding = nodes.items(.layout)[slot].padding;
        rect.x += nodes.items(.rect)[slot].x + padding.left;
        rect.y += nodes.items(.rect)[slot].y + padding.top;
        moved = hit.shift(outer, slot, scale);
        at = parent;
    }
    rect.x -= moved.x;
    rect.y -= moved.y;
    return rect;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// A row whose root puts a spacer of `offset` before a view that reads where
/// its own element stands.
const Row = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        offset: f32 = 30,
        /// Whether the reader reads.
        reads: bool = true,
        /// How many times the reader rendered, and what it last read.
        runs: u32 = 0,
        read: ?geometry.Rect = null,
    };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .width = .{ .fixed = props.log.offset }, .height = .{ .fixed = 10 } }));
        _ = ui.mount(Reader, .{ .log = props.log, .reads = props.log.reads }, .{ .id = .named("reader") });
    }

    const Reader = struct {
        pub const Props = struct { log: *Log, reads: bool };

        pub fn render(_: *Reader, ui: *Ui, props: Reader.Props) !void {
            const box = ui.open(.{ .padding = .all(5) });
            defer ui.close(box);
            const target = ui.open(.{ .id = .named("target"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 } });
            ui.close(target);
            props.log.runs += 1;
            if (props.reads) props.log.read = ui.elementRect(target);
        }
    };
};

test "a body reads where an element stands, in the frame that first lays it out" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Row.Log = .{};
    const driver = try harness.openWindow(Row, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 100 } });
    // The first render read nothing yet, and the second, in the same frame,
    // read where layout put the element.
    try testing.expectEqual(2, log.runs);
    try testing.expectEqual(1, driver.lastFrame().frames);
    try testing.expectEqual(geometry.Rect{ .x = 35, .y = 5, .w = 40, .h = 20 }, log.read.?);
    try testing.expectEqual((try driver.find(.{ .id = .named("target") })).rect, log.read.?);
}

test "a view that read a rectangle runs again only when the rectangle moves" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Row.Log = .{};
    const driver = try harness.openWindow(Row, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 100 } });
    const runs = log.runs;

    // The root runs, and the reader's element stays where it was.
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(runs, log.runs);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().allocations);

    // So it does when the window grows.
    try driver.window.resize(.{ .w = 320, .h = 120 }, 1);
    try driver.settle();
    try testing.expectEqual(runs, log.runs);

    // The spacer moves it, and the reader runs once, in the same frame.
    log.offset = 50;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(runs + 1, log.runs);
    try testing.expectEqual(1, driver.lastFrame().frames);
    try testing.expectEqual(55, log.read.?.x);
    try testing.expectEqual(0, driver.lastFrame().allocations);
}

test "a read that a render of its view does not make again is forgotten" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Row.Log = .{};
    const driver = try harness.openWindow(Row, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 100 } });
    try testing.expectEqual(1, driver.window.core.element_rects.reads.count());
    log.reads = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(0, driver.window.core.element_rects.reads.count());
    // Nothing reads it, so a move runs no body.
    const runs = log.runs;
    log.offset = 80;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(runs, log.runs);
}
