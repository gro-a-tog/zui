//! The event pass: how an event reaches the code that reacts to it.
//!
//! A view's body declares its elements and handles their input in the same
//! code. So an event runs the bodies on the path from the root view to the
//! view the event is for, with the `Ui` in event mode. Their declarations go
//! to scratch tapes, the views beside the path do not run, and a query such
//! as `Ui.wasClicked` answers for the element the event names. The path is
//! then marked, so that the next frame runs the same bodies to render and
//! shows whatever they changed.
//!
//! A `Delivery` says what happened in one tagged union with a payload for
//! each case, as `Term` in std/process/Child.zig says how a child ended.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Tape = @import("Tape.zig");
const Ui = @import("Ui.zig");
const Core = @import("Window.zig");

/// What one event pass brings to the bodies it runs.
pub const Delivery = union(enum) {
    /// A click on the element with this key.
    click: Tape.Key,
};

/// Runs the bodies on the path from the root to view `target` in event
/// mode, with `delivery` to answer their queries from, and marks the path
/// to render. A body that fails leaves the path marked all the same: it may
/// have changed state before it failed.
pub fn run(core: *Core, target: u32, delivery: Delivery) Allocator.Error!void {
    markPath(core, target, true);
    defer markPath(core, target, false);
    core.delivery = delivery;
    defer core.delivery = null;
    defer core.invalidate(target);

    core.pending.event_passes += 1;
    core.open.clearRetainingCapacity();
    var ui: Ui = .{ .core = core, .mode = .event, .current = Core.root, .key = Core.root_key, .tape = core.tapeOf(Core.root), .base = 0 };
    try core.renderRootFn(core.views.items(.header)[Core.root], &ui);
}

/// Sets or clears the mark that lets a body run in event mode, on view
/// `target` and every view above it.
fn markPath(core: *Core, target: u32, on: bool) void {
    const views = core.views.slice();
    const dirty = views.items(.dirty);
    const parents = views.items(.parent);
    var at = target;
    while (true) : (at = parents[at]) {
        dirty[at].event = on;
        if (at == Core.root) break;
    }
}

const testing = std.testing;
const TestWindow = @import("testing.zig").Window;
const FrameStats = Core.FrameStats;

/// What the views of these tests report.
const Log = struct {
    runs: [256]u32 = @splat(0),
    clicks: [256]u32 = @splat(0),
    hovered: bool = false,
    pressed: bool = false,
    hovered_in_event: bool = false,
};

fn press(window: *TestWindow, x: f32, y: f32, pressed: bool) !void {
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .left, .pressed = pressed } });
}

fn click(window: *TestWindow, x: f32, y: f32) !void {
    try press(window, x, y, true);
    try press(window, x, y, false);
}

/// A clickable box 40 by 20 that reports a click on it, as a component does.
fn button(ui: *Ui, id: Tape.Id) bool {
    const node = ui.open(.{ .id = id, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = .rgb(0x2563eb), .hover = .{ .background = .rgb(0x1d4ed8) }, .clickable = true });
    defer ui.close(node);
    return ui.wasClicked(node);
}

/// A bar 10 pixels wide for each count, above a button that adds one.
const Counter = struct {
    count: u32 = 0,

    pub const Props = struct { log: *Log };

    pub fn render(self: *Counter, ui: *Ui, props: Props) !void {
        props.log.runs['c'] += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill, .gap = 10 });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .{ .fixed = 10 * @as(f32, @floatFromInt(self.count)) }, .height = .{ .fixed = 10 }, .background = .rgb(0xaaaaaa) }));
        if (button(ui, .named("increment"))) self.count += 1;
    }
};

test "a click on a counter's button raises its count by one, and the next frame shows it" {
    const gpa = testing.allocator;
    var log: Log = .{};
    var window: TestWindow = try .init(gpa, testing.io, Counter, .{ .log = &log }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    // The button is 20 below the top, under the bar and the gap.
    try click(&window, 20, 30);
    try testing.expectEqual(2, log.runs['c']);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(3, log.runs['c']);
    // The button's hover look is written when the pointer comes, and again
    // after the paint that left it at rest.
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .segments_painted = 1, .placements = 1, .records_patched = 2, .event_passes = 1, .event_views = 1 }, window.core.stats);
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(10, records[0].rect.w);
    }

    // A body runs twice for a click, and the count goes up once: a query is
    // false whenever the body runs to render.
    try click(&window, 20, 30);
    try click(&window, 20, 30);
    try window.frame();
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .segments_painted = 1, .placements = 1, .records_patched = 1, .event_passes = 2, .event_views = 2 }, window.core.stats);
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(30, records[0].rect.w);

    // A click beside the button reaches no body.
    try window.dispatch(.{ .pointer_move = .{ .x = 60, .y = 30 } });
    try window.frame();
    try click(&window, 60, 30);
    try testing.expect(!window.needsFrame());
    try testing.expectEqual(6, log.runs['c']);
}

/// Two rows that are views, each with a button and a bar for its count.
const Rows = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        props.log.runs['r'] += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for ("ab") |name| _ = ui.mount(Row, .{ .log = props.log, .name = name }, .{ .id = .index(name), .width = .fill });
    }

    const Row = struct {
        count: u32 = 0,

        pub const Props = struct { log: *Log, name: u8 };

        pub fn render(self: *Row, ui: *Ui, props: Row.Props) !void {
            props.log.runs[props.name] += 1;
            const row = ui.open(.{ .direction = .row, .gap = 5 });
            defer ui.close(row);
            if (button(ui, .named("plus"))) {
                self.count += 1;
                props.log.clicks[props.name] += 1;
            }
            ui.close(ui.open(.{ .width = .{ .fixed = 10 * @as(f32, @floatFromInt(self.count)) }, .height = .{ .fixed = 20 }, .background = .rgb(0xbbbbbb) }));
        }
    };
};

test "a click in a child view runs only the bodies on the path to it" {
    const gpa = testing.allocator;
    var log: Log = .{};
    var window: TestWindow = try .init(gpa, testing.io, Rows, .{ .log = &log }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    try click(&window, 20, 30);
    try testing.expectEqual([3]u32{ 2, 1, 2 }, .{ log.runs['r'], log.runs['a'], log.runs['b'] });
    try testing.expectEqual(1, log.clicks['b']);
    try window.frame();
    // The root runs to mount the row again, and the first row's props are
    // as they were, so it does not.
    try testing.expectEqual([3]u32{ 3, 1, 3 }, .{ log.runs['r'], log.runs['a'], log.runs['b'] });
    // The root paints nothing, so only the rows are placed.
    try testing.expectEqual(FrameStats{ .views_rendered = 2, .layouts = 2, .segments_painted = 2, .placements = 2, .records_patched = 2, .event_passes = 1, .event_views = 2 }, window.core.stats);

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    // Each row paints its button and its bar.
    try testing.expectEqual(0, records[1].rect.w);
    try testing.expectEqual(10, records[3].rect.w);
    try testing.expectEqual(0, log.clicks['a']);
}

test "a press on one element and a release on another click nothing" {
    var log: Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Rows, .{ .log = &log }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    try press(&window, 20, 10, true);
    try press(&window, 20, 30, false);
    // Off the button it went down on, and back: that release is a click.
    try press(&window, 20, 10, true);
    try window.dispatch(.{ .pointer_move = .{ .x = 80, .y = 10 } });
    try press(&window, 80, 10, false);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.event_passes);
    try testing.expectEqual([2]u32{ 0, 0 }, .{ log.clicks['a'], log.clicks['b'] });
    try testing.expectEqual(1, log.runs['a']);

    try press(&window, 20, 10, true);
    try window.dispatch(.{ .pointer_move = .{ .x = 80, .y = 10 } });
    try window.dispatch(.{ .pointer_move = .{ .x = 25, .y = 15 } });
    try press(&window, 25, 15, false);
    try testing.expectEqual([2]u32{ 1, 0 }, .{ log.clicks['a'], log.clicks['b'] });
}

/// Two clickable boxes, the second over the bottom of the first.
const Stack = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Stack, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        {
            const short = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 } });
            defer ui.close(short);
            const under = ui.open(.{ .id = .named("under"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true });
            defer ui.close(under);
            if (ui.wasClicked(under)) props.log.clicks['u'] += 1;
        }
        const over = ui.open(.{ .id = .named("over"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .clickable = true });
        defer ui.close(over);
        if (ui.wasClicked(over)) props.log.clicks['o'] += 1;
    }
};

test "a click where two elements overlap goes to the one on top" {
    var log: Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Stack, .{ .log = &log }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    try click(&window, 10, 30);
    try testing.expectEqual([2]u32{ 0, 1 }, .{ log.clicks['u'], log.clicks['o'] });
    try click(&window, 10, 45);
    try testing.expectEqual([2]u32{ 1, 1 }, .{ log.clicks['u'], log.clicks['o'] });
}

/// A spot whose body asks whether it is hovered and pressed, when told to.
const Watcher = struct {
    pub const Props = struct { log: *Log, asks: *const bool };

    pub fn render(_: *Watcher, ui: *Ui, props: Props) !void {
        props.log.runs['w'] += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        const spot = ui.open(.{ .id = .named("spot"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true });
        defer ui.close(spot);
        if (!props.asks.*) return;
        props.log.hovered = ui.isHovered(spot);
        props.log.pressed = ui.isPressed(spot);
        if (ui.wasClicked(spot)) props.log.hovered_in_event = props.log.hovered;
    }
};

test "a body that asks whether an element is hovered or pressed runs again when the answer changes" {
    var log: Log = .{};
    const asks = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Watcher, .{ .log = &log, .asks = &asks }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expect(!log.hovered);

    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 10 } });
    try window.frame();
    try testing.expectEqual(2, log.runs['w']);
    try testing.expect(log.hovered);
    try testing.expect(!log.pressed);

    // A move inside the spot changes neither answer.
    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 10 } });
    try testing.expect(!window.needsFrame());

    try press(&window, 20, 10, true);
    try window.frame();
    try testing.expectEqual(3, log.runs['w']);
    try testing.expect(log.pressed);

    // The answers hold in the event pass of the click.
    try press(&window, 20, 10, false);
    try testing.expect(log.hovered_in_event);
    try window.frame();
    try testing.expect(!log.pressed);

    try window.dispatch(.{ .pointer_move = .{ .x = 80, .y = 80 } });
    try window.frame();
    try testing.expect(!log.hovered);
}

test "a body that asks nothing does not run for the pointer, even after it once asked" {
    var log: Log = .{};
    var asks = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Watcher, .{ .log = &log, .asks = &asks }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    asks = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, log.runs['w']);

    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 10 } });
    try press(&window, 10, 10, true);
    try window.dispatch(.{ .pointer_move = .{ .x = 80, .y = 80 } });
    try press(&window, 80, 80, false);
    try testing.expect(!window.needsFrame());
    try testing.expectEqual(2, log.runs['w']);
}

/// A clickable slot that a parent asks about, around a child view.
const Picker = struct {
    selected: ?u8 = null,

    pub const Props = struct { log: *Log };

    pub fn render(self: *Picker, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for ("xy") |name| {
            const slot = ui.mount(Rows.Row, .{ .log = props.log, .name = name }, .{ .id = .index(name), .width = .fill, .padding = .all(5), .clickable = true });
            if (ui.wasClicked(slot)) self.selected = name;
        }
        props.log.clicks['s'] = self.selected orelse 0;
    }
};

test "a click on a clickable slot reaches the body that mounts it, and not the view in it" {
    var log: Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Picker, .{ .log = &log }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    // Each slot is 30 tall: the second one's padding is at y = 31.
    try click(&window, 80, 31);
    try window.frame();
    try testing.expectEqual('y', log.clicks['s']);
    try testing.expectEqual(1, log.runs['y']);
    // On the button inside the slot, the button takes the click.
    try click(&window, 20, 40);
    try testing.expectEqual(1, log.clicks['y']);
}

test "an event pass that runs out of memory fails the dispatch, and the window renders the path all the same" {
    var log: Log = .{};
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Counter, .{ .log = &log }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 30 } });

    try press(&window, 20, 30, true);
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, press(&window, 20, 30, false));
    failing.fail_index = std.math.maxInt(usize);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expect(!window.core.views.items(.dirty)[Core.root].event);

    try click(&window, 20, 30);
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(10, records[0].rect.w);
}
