//! The event pass: how an event reaches the code that reacts to it.
//!
//! A view's body declares its elements and handles their input in the same
//! code. So an event runs the bodies on the path from the root view to the
//! view the event is for, with the `Ui` in event mode. Their declarations go
//! to scratch tapes, the views beside the path do not run, and a query such
//! as `Ui.wasClicked` answers for the element the event names. The path is
//! then marked, so that the next frame runs the same bodies to render and
//! shows whatever they changed. A body that changed nothing declares what it
//! declared before, and that frame then lays out, paints and draws nothing
//! for its view, as `allowKeep` in Window.zig says.
//!
//! A `Delivery` says what happened in one tagged union with a payload for
//! each case, as `Term` in std/process/Child.zig says how a child ended.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("animation.zig");
const dialog = @import("dialog.zig");
const geometry = @import("geometry.zig");
const focus = @import("focus.zig");
const input = @import("input.zig");
const Keyboard = @import("Keyboard.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const timer = @import("timer.zig");
const trace = @import("trace.zig");
const Ui = @import("Ui.zig");
const Core = @import("Window.zig");

/// What one event pass brings to the bodies it runs.
pub const Delivery = union(enum) {
    /// A click on the element with this key, or `activate` while it has the
    /// focus.
    click: Tape.Key,
    /// A key binding that matched.
    action: input.Action,
    /// A key press that no binding took, for the focused element.
    key: struct { target: Tape.Key, keystroke: input.Keystroke },
    /// A key release, for the focused element, whose view asked to hear
    /// of one.
    release: struct { target: Tape.Key, keystroke: input.Keystroke },
    /// The focus moved off the element with key `from` and onto the one
    /// with key `to`, for the views that declare them and asked to hear of
    /// it. Null is no element.
    focus: struct { from: ?Tape.Key, to: ?Tape.Key },
    /// Committed text, for the focused element.
    text: struct { target: Tape.Key, text: input.Event.Text },
    /// A wheel or a touchpad scrolled over the element, by `delta` logical
    /// pixels.
    scroll: struct { target: Tape.Key, delta: geometry.Point },
    /// A click or a step of a drag of the pointer on an element.
    pointer: Pointer.Delivered,
    /// A worker posted the `Invalidator` of the view with this index, or,
    /// when null, the window's queue overflowed and every view is woken.
    wake: ?u32,
    /// A timer that a view declared came due.
    timer: timer.Fired,
    /// A keystroke, for the views whose bodies watch every keystroke, as
    /// Keyboard.zig shows them.
    keystroke: input.Watched,
    /// A transition or an animation of an element started, ended or was
    /// cancelled, for the view that asked to hear of it.
    motion: *const animation.Event,
};

/// Runs the bodies on the path from the root to view `target` in event
/// mode, with `delivery` to answer their queries from, and marks the path
/// to render. A body that fails leaves the path marked all the same: it may
/// have changed state before it failed. Then moves the focus where a body
/// asked it to, and runs the bodies that asked to hear of that, and then
/// what the pass left to run: the answers to questions of src/dialog.zig,
/// and the actions that bodies started with `Ui.dispatchAction`.
pub fn run(core: *Core, target: u32, delivery: Delivery) Allocator.Error!void {
    try runPath(core, target, delivery);
    try focus.settle(core);
    try runLeft(core);
}

/// Runs what an event pass left to run, which most leave nothing of.
inline fn runLeft(core: *Core) Allocator.Error!void {
    if (core.overlays.dialogs.answered.items.len != 0) try dialog.deliver(core);
    if (core.keyboard.dispatched.items.len != 0) try Keyboard.runDispatched(core);
}

/// Runs the bodies on the path to view `target` as `run` does, and leaves
/// a move of the focus that a body asked for to the caller.
pub fn runPath(core: *Core, target: u32, delivery: Delivery) Allocator.Error!void {
    allowKeepPath(core, target);
    markPath(core, target, true);
    defer markPath(core, target, false);
    defer core.invalidate(target);
    try runMarked(core, delivery);
}

/// Runs the bodies on the paths from the root to each view of `targets` in
/// one event pass, so that a body on more than one path runs once, and
/// leaves a move of the focus to the caller as `runPath` does.
pub fn runPaths(core: *Core, targets: []const u32, delivery: Delivery) Allocator.Error!void {
    for (targets) |target| {
        allowKeepPath(core, target);
        markPath(core, target, true);
    }
    defer for (targets) |target| {
        markPath(core, target, false);
        core.invalidate(target);
    };
    try runMarked(core, delivery);
}

/// Runs every body in event mode with `delivery`, and marks every view to
/// render. Then moves the focus as `run` does.
pub fn runAll(core: *Core, delivery: Delivery) Allocator.Error!void {
    try runEvery(core, delivery);
    try focus.settle(core);
    try runLeft(core);
}

fn runEvery(core: *Core, delivery: Delivery) Allocator.Error!void {
    const dirty = core.views.items(.dirty);
    for (dirty) |*marks| marks.event = true;
    defer for (core.views.items(.dirty)) |*marks| {
        marks.event = false;
    };
    defer {
        var live = core.by_key.valueIterator();
        while (live.next()) |index| core.invalidate(index.*);
    }
    try runMarked(core, delivery);
}

fn runMarked(core: *Core, delivery: Delivery) Allocator.Error!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "event pass" });
    defer zone.end();
    core.delivery = delivery;
    defer core.delivery = null;
    // A pass that fails moves no focus.
    errdefer core.focus_request = null;
    core.pending.event_passes += 1;
    core.open.clearRetainingCapacity();
    var ui: Ui = .{ .core = core, .mode = .event, .current = Core.root, .key = Core.root_key, .tape = core.tapeOf(Core.root), .base = 0 };
    try core.renderRootFn(core.views.items(.header)[Core.root], &ui);
}

/// Lets the render that follows keep the tape of view `target` and of every
/// view above it: those bodies run because of the event, and when it
/// changed nothing they declare what they declared before.
fn allowKeepPath(core: *Core, target: u32) void {
    const parents = core.views.items(.parent);
    var at = target;
    while (true) : (at = parents[at]) {
        core.allowKeep(at);
        if (at == Core.root) break;
    }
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
const Io = std.Io;
const TestWindow = @import("testing.zig").Window;
const scene = @import("scene.zig");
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
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 3, .segments_painted = 1, .placements = 1, .records_patched = 2, .event_passes = 1, .event_views = 1 }, window.core.stats);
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
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 3, .segments_painted = 1, .placements = 1, .records_patched = 1, .event_passes = 2, .event_views = 2 }, window.core.stats);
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
    try testing.expectEqual(FrameStats{ .views_rendered = 2, .layouts = 2, .elements_laid_out = 6, .segments_painted = 2, .placements = 2, .records_patched = 2, .event_passes = 1, .event_views = 2 }, window.core.stats);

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

/// A scrollable pane with a scrollable list inside its lower half and a
/// clickable button over the list's top.
const Panes = struct {
    pub const Props = struct { log: *Log, deltas: *[2]f32 };

    pub fn render(_: *Panes, ui: *Ui, props: Props) !void {
        props.log.runs['p'] += 1;
        const pane = ui.open(.{ .id = .named("pane"), .width = .fill, .height = .fill, .gap = 10, .scrollable = true });
        defer ui.close(pane);
        if (ui.scrollDelta(pane)) |delta| props.deltas[0] += delta.y;
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 40 } }));
        const list = ui.open(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 40 }, .scrollable = true });
        defer ui.close(list);
        if (ui.scrollDelta(list)) |delta| props.deltas[1] += delta.y;
        _ = button(ui, .named("over"));
    }
};

fn scrollAt(window: *TestWindow, x: f32, y: f32, dy: f32) !void {
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = x, .y = y }, .delta = .{ .y = dy } } });
}

test "a scroll goes to the innermost scrollable element under the pointer, which reads its delta" {
    var log: Log = .{};
    var deltas: [2]f32 = @splat(0);
    var window: TestWindow = try .init(testing.allocator, testing.io, Panes, .{ .log = &log, .deltas = &deltas }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    try scrollAt(&window, 10, 10, 3);
    try testing.expectEqual([2]f32{ 3, 0 }, deltas);
    try scrollAt(&window, 80, 60, -2);
    try testing.expectEqual([2]f32{ 3, -2 }, deltas);
    // The button over the list does not ask for scrolling.
    try scrollAt(&window, 10, 60, 5);
    try testing.expectEqual([2]f32{ 3, 3 }, deltas);
    try window.frame();
    try testing.expectEqual(3, window.core.stats.event_passes);

    // Outside the window nothing scrolls.
    try scrollAt(&window, 10, 200, 7);
    try testing.expectEqual([2]f32{ 3, 3 }, deltas);
}

/// A view that a worker wakes: it counts the wakes it sees.
const Sleeper = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Sleeper, ui: *Ui, props: Props) !void {
        props.log.runs['s'] += 1;
        ui.close(ui.open(.{}));
        props.log.clicks['s'] = @intCast(@backingInt(ui.invalidator().token) & 0xff);
        if (ui.wasWoken()) props.log.clicks['w'] += 1;
    }
};

const Sleepers = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Sleepers, ui: *Ui, props: Props) !void {
        props.log.runs['r'] += 1;
        const column = ui.open(.{});
        defer ui.close(column);
        _ = ui.mount(Sleeper, .{ .log = props.log }, .{ .id = .named("a") });
        if (ui.wasWoken()) props.log.clicks['W'] += 1;
    }
};

const Inbox = struct {
    wake: input.Wake = .init(notify),
    notified: u32 = 0,

    fn notify(wake: *input.Wake, _: std.Io) void {
        const inbox: *Inbox = @fieldParentPtr("wake", wake);
        inbox.notified += 1;
    }
};

test "a wake that a worker posts runs its view in an event pass, and the next frame renders it" {
    var log: Log = .{};
    var inbox: Inbox = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Sleepers, .{ .log = &log }, .{ .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();

    // What a worker does with the handle the view gave it.
    const child = window.core.by_key.get(Tape.hashKey(Tape.hashKey(Core.root_key, .none, 0), .named("a"), 0)).?;
    const invalidator: input.Invalidator = .{ .wake = &inbox.wake, .token = @fromBackingInt(@backingInt(window.core.views.items(.key)[child])) };
    try testing.expectEqual(@backingInt(invalidator.token) & 0xff, log.clicks['s']);
    invalidator.post(testing.io);
    try testing.expectEqual(1, inbox.notified);

    var buffer: [input.Wake.capacity]input.Wake.Token = undefined;
    try window.wake(inbox.wake.drain(testing.io, &buffer));
    try testing.expectEqual(1, log.clicks['w']);
    try testing.expectEqual(0, log.clicks['W']);
    try window.frame();
    try testing.expectEqual([2]u32{ 3, 3 }, .{ log.runs['r'], log.runs['s'] });

    // A queue that overflowed wakes every view.
    try window.wake(.everything);
    try testing.expectEqual([2]u32{ 2, 1 }, .{ log.clicks['w'], log.clicks['W'] });
    try window.frame();
    try testing.expectEqual(2, window.core.stats.views_rendered);

    // A wake for a view that is gone does nothing.
    const gone: input.Wake.Token = @fromBackingInt(12345);
    try window.wake(.{ .tokens = &.{gone} });
    try testing.expect(!window.needsFrame());
}

/// A view that shows the number at `source`, which it takes when a worker's
/// post wakes it, as a view takes the progress of its work.
const Reader = struct {
    shown: u32 = 0,

    pub const Props = struct { source: *const u32 };

    pub fn render(self: *Reader, ui: *Ui, props: Props) !void {
        if (ui.wasWoken()) self.shown = props.source.*;
        const box = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x101010) });
        defer ui.close(box);
        ui.print("{d}", .{self.shown}, .{});
    }
};

/// Posts the `Invalidator` of the root view of `window`, as a worker does,
/// and hands the window what its queue drains.
fn postRoot(window: *TestWindow, inbox: *Inbox) !void {
    const invalidator: input.Invalidator = .{ .wake = &inbox.wake, .token = @fromBackingInt(@backingInt(Core.root_key)) };
    invalidator.post(testing.io);
    var buffer: [input.Wake.capacity]input.Wake.Token = undefined;
    try window.wake(inbox.wake.drain(testing.io, &buffer));
}

test "a wake whose body declares what it declared before draws no frame, and one that changes a text draws one" {
    var source: u32 = 7;
    var inbox: Inbox = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Reader, .{ .source = &source }, .{ .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, window.renderer.draws);

    // The post brings 7 where 0 showed.
    try postRoot(&window, &inbox);
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 2, .segments_painted = 1, .placements = 1, .event_passes = 1, .event_views = 1 }, window.core.stats);
    try testing.expectEqualStrings("7", window.core.tapeOf(Core.root).bytes.items);

    // Nothing changed since: the body runs, declares what it declared, and
    // the frame lays out, paints and draws nothing.
    try postRoot(&window, &inbox);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(1, window.undrawn_frames);
    try testing.expectEqual(2, window.renderer.draws);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .event_passes = 1, .event_views = 1 }, window.core.stats);
    try testing.expect(!window.needsFrame());

    // The tape it kept is the one laid out and painted, and the next change
    // draws in its place.
    source = 8;
    try postRoot(&window, &inbox);
    try window.frame();
    try testing.expectEqual(1, window.undrawn_frames);
    try testing.expectEqual(3, window.renderer.draws);
    try testing.expectEqualStrings("8", window.core.tapeOf(Core.root).bytes.items);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 800, .h = 600 }, records[0].rect);
    try testing.expectEqual(2, records.len);
}

/// A view whose timer comes due every 10 ms and counts, and which shows a
/// bar 10 wide for each two counts.
const Ticker = struct {
    ticks: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Ticker, ui: *Ui, _: Props) !void {
        ui.runEvery(tick, .fromMilliseconds(10));
        if (ui.isDue(tick)) self.ticks += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .{ .fixed = 10 * @as(f32, @floatFromInt(self.ticks / 2)) }, .height = .{ .fixed = 10 }, .background = .rgb(0xaaaaaa) }));
    }

    const tick: Tape.Id = .named("tick");
};

test "a timer whose body changes nothing that shows draws no frame" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Ticker, .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, window.renderer.draws);

    // The first count shows no bar more.
    try window.runTimers(Io.Timestamp.zero.addDuration(.fromMilliseconds(10)));
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(1, window.renderer.draws);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .event_passes = 1, .event_views = 1 }, window.core.stats);

    // The second does.
    try window.runTimers(Io.Timestamp.zero.addDuration(.fromMilliseconds(20)));
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(10, records[0].rect.w);
}

/// A view whose every kind of field a test changes, one at a time: the
/// width of a bar, which is its layout, its background, which is its
/// paint, a text, the hover look of a button, and the props of the view a
/// slot mounts and the slot's own padding.
const Fields = struct {
    pub const Props = struct { values: *const Values };

    const Values = struct {
        width: f32 = 40,
        background: geometry.Color = .rgb(0x111111),
        label: []const u8 = "a",
        hover: geometry.Color = .rgb(0x222222),
        swatch: geometry.Color = .rgb(0x333333),
        slot_padding: f32 = 0,
    };

    const button_color: geometry.Color = .rgb(0x444444);

    pub fn render(_: *Fields, ui: *Ui, props: Props) !void {
        const values = props.values;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .{ .fixed = values.width }, .height = .{ .fixed = 10 }, .background = values.background }));
        ui.write(values.label, .{});
        ui.close(ui.open(.{ .id = .named("button"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = button_color, .hover = .{ .background = values.hover }, .clickable = true }));
        _ = ui.mount(Swatch, .{ .color = values.swatch }, .{ .padding = .all(values.slot_padding) });
    }

    const Swatch = struct {
        pub const Props = struct { color: geometry.Color };

        pub fn render(_: *Swatch, ui: *Ui, props: Swatch.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = props.color }));
        }
    };
};

/// Posts the root view of `window` and draws a frame, then does it again
/// and expects that frame to draw nothing, since nothing changed. Returns
/// the records.
fn postTwice(window: *TestWindow, inbox: *Inbox) ![]scene.Record {
    try postRoot(window, inbox);
    try window.frame();
    const draws = window.renderer.draws;
    try postRoot(window, inbox);
    try window.frame();
    try testing.expectEqual(draws, window.renderer.draws);
    return window.renderer.records(testing.allocator);
}

test "a change of one field of one element lays out, paints and draws, whatever kind of field it is" {
    const gpa = testing.allocator;
    var values: Fields.Values = .{};
    var inbox: Inbox = .{};
    var window: TestWindow = try .init(gpa, testing.io, Fields, .{ .values = &values }, .{ .size = .{ .w = 100, .h = 100 }, .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();
    {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        // The event pass made the spare, so even the first post keeps the
        // tape and draws nothing.
        try testing.expectEqual(1, window.renderer.draws);
        // A bar, a glyph, the button and the swatch.
        try testing.expectEqual(4, records.len);
    }

    values.width = 41;
    {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        try testing.expectEqual(2, window.renderer.draws);
        try testing.expectEqual(41, records[0].rect.w);
    }

    values.background = .rgb(0x111112);
    {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        try testing.expectEqual(3, window.renderer.draws);
        try testing.expectEqual(geometry.Color.rgb(0x111112), records[0].color);
    }

    values.label = "ab";
    const button_rect = blk: {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        try testing.expectEqual(4, window.renderer.draws);
        try testing.expectEqual(5, records.len);
        try testing.expectEqual(Fields.button_color, records[3].color);
        break :blk records[3].rect;
    };

    // The pointer on the button shows its hover look, and a new look shows
    // in place of it.
    try window.dispatch(.{ .pointer_move = .{ .x = button_rect.x + 5, .y = button_rect.y + 5 } });
    try window.frame();
    values.hover = .rgb(0x222223);
    {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        try testing.expectEqual(6, window.renderer.draws);
        try testing.expectEqual(geometry.Color.rgb(0x222223), records[3].color);
    }

    values.swatch = .rgb(0x333334);
    {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        try testing.expectEqual(7, window.renderer.draws);
        try testing.expectEqual(geometry.Color.rgb(0x333334), records[4].color);
        try testing.expectEqual(0, records[4].rect.x);
    }

    values.slot_padding = 2;
    {
        const records = try postTwice(&window, &inbox);
        defer gpa.free(records);
        try testing.expectEqual(8, window.renderer.draws);
        try testing.expectEqual(2, records[4].rect.x);
    }
}

test "a render that invalidate asks for, or that new props start, lays out as it did" {
    var source: u32 = 7;
    var inbox: Inbox = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Reader, .{ .source = &source }, .{ .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 2, .segments_painted = 1, .placements = 1 }, window.core.stats);
    // No view that no event pass reached has a spare tape.
    try testing.expectEqual(null, window.core.spares.items[Core.root].tape);
}
