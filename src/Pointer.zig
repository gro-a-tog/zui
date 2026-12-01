//! Where the pointer is and which elements it is on.
//!
//! The pointer is over the element on top at its position and over every
//! target around that element, out to the window. Each of them shows its
//! hover look, so a row stays lit while the pointer is on a button inside
//! it. A press of the left button lands on the innermost of them that is
//! clickable, which shows its active look while the pointer stays on it. A
//! release on that same element is a click, which runs an event pass.
//!
//! A look runs no body. A body that asked `Ui.isHovered` or `Ui.isPressed`
//! the last time it rendered runs again when an element of its view gains
//! or loses that state.
//!
//! The elements are kept by key, because a key outlives a render and an
//! index into a tape does not. Whatever changes them calls `refresh`: an
//! event that moves the pointer, and a frame that laid elements out, since
//! an element can move out from under a pointer that stands still.
//!
//! The state is a struct of unmanaged lists with `empty` and `deinit(gpa)`,
//! as std/zig/Ast.zig keeps its lists. The next list of hovered elements is
//! built beside the current one and the two are swapped, so that running out
//! of memory leaves the current one whole.

const std = @import("std");
const Allocator = std.mem.Allocator;
const event_pass = @import("event_pass.zig");
const focus = @import("focus.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const view = @import("view.zig");
const looks = @import("looks.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Point = geometry.Point;
const Pointer = @This();

/// Where the pointer is, in the window's logical pixels. Null while it is
/// outside the window.
position: ?Point = null,
/// The elements the pointer is over, innermost first.
hovered: std.ArrayList(Over) = .empty,
/// Where the next `hovered` is built. After a `refresh` it holds the
/// elements the pointer was over before.
spare: std.ArrayList(Over) = .empty,
/// The element a press of the left button landed on, until the release.
pressed: ?Over = null,

pub const empty: Pointer = .{};

/// An element by what outlives a render: its key, and the key of the view
/// that declares it.
pub const Ref = struct {
    view: Tape.Key,
    element: Tape.Key,
};

/// An element the pointer is over, and what it declared when it was found.
pub const Over = struct {
    ref: Ref,
    flags: Tape.Target.Flags,
};

pub fn deinit(pointer: *Pointer, gpa: Allocator) void {
    pointer.hovered.deinit(gpa);
    pointer.spare.deinit(gpa);
    pointer.* = undefined;
}

/// Whether the pointer is on the element with `key` or on an element
/// declared inside it.
pub fn isOver(pointer: *const Pointer, key: Tape.Key) bool {
    for (pointer.hovered.items) |over| {
        if (over.ref.element == key) return true;
    }
    return false;
}

/// Whether the left button went down on the element with `key`, is still
/// down, and the pointer is still on the element.
pub fn isPressing(pointer: *const Pointer, key: Tape.Key) bool {
    const pressed = pointer.pressed orelse return false;
    return pressed.ref.element == key and pointer.isOver(key);
}

/// Where the element `ref` names is now. Null when its view is gone or the
/// view's last render left the element out.
pub fn locate(core: *const Core, ref: Ref) ?hit.Hit {
    const index = core.by_key.get(ref.view) orelse return null;
    const tape = &core.views.items(.tape)[index];
    const keys = tape.nodes.items(.key);
    for (tape.targets.items, 0..) |target, i| {
        if (keys[target.node] == ref.element) return .{ .view = index, .target = @intCast(i) };
    }
    return null;
}

/// The pointer moved to `to`, or left the window when `to` is null.
pub fn move(core: *Core, to: ?Point) Allocator.Error!void {
    core.pointer.position = to;
    try refresh(core);
}

/// The left button went down at `at`.
pub fn press(core: *Core, at: Point) Allocator.Error!void {
    try move(core, at);
    const pointer = &core.pointer;
    const before = pointer.pressed;
    pointer.pressed = pointer.innermostClickable();
    if (before) |over| updateElement(core, over, .{ .press = true });
    if (pointer.pressed) |over| updateElement(core, over, .{ .press = true });
    focus.pointerPressed(core);
}

/// A wheel or a touchpad scrolled by `delta` with the pointer at `at`. The
/// element on top there that is scrollable gets it in an event pass.
pub fn scroll(core: *Core, at: Point, delta: Point) Allocator.Error!void {
    try move(core, at);
    const target = hit.find(core, at, .{ .scrollable = true }) orelse return;
    try event_pass.run(core, target.view, .{ .scroll = .{ .target = hit.keyOf(core, target), .delta = delta } });
}

/// The left button went up at `at`. When it went down on the element that
/// is the innermost clickable one under the pointer now, that is a click,
/// and the bodies on the way to the element's view run for it.
pub fn release(core: *Core, at: Point) Allocator.Error!void {
    try move(core, at);
    const pointer = &core.pointer;
    const pressed = pointer.pressed orelse return;
    pointer.pressed = null;
    updateElement(core, pressed, .{ .press = true });

    const now = pointer.innermostClickable() orelse return;
    if (!std.meta.eql(now.ref, pressed.ref)) return;
    const target = locate(core, pressed.ref) orelse return;
    try event_pass.run(core, target.view, .{ .click = pressed.ref.element });
}

/// The pointer left the window. A press that was held is over: the release
/// that would end it goes to whatever took the pointer away.
pub fn leave(core: *Core) Allocator.Error!void {
    try move(core, null);
    const pressed = core.pointer.pressed orelse return;
    core.pointer.pressed = null;
    updateElement(core, pressed, .{ .press = true });
}

/// The innermost clickable element the pointer is over, which is the one a
/// press lands on.
fn innermostClickable(pointer: *const Pointer) ?Over {
    for (pointer.hovered.items) |over| {
        if (over.flags.clickable) return over;
    }
    return null;
}

/// Finds again which elements the pointer is over, and rewrites the record
/// of every element whose look that changes. When memory runs out, the
/// pointer is over what it was over before.
pub fn refresh(core: *Core) Allocator.Error!void {
    const pointer = &core.pointer;
    if (pointer.position == null and pointer.hovered.items.len == 0) return;

    pointer.spare.clearRetainingCapacity();
    if (pointer.position) |point| {
        if (hit.find(core, point, .pointer)) |top| {
            const keys = core.views.items(.key);
            var ancestors: hit.Ancestors = .init(core, top);
            while (ancestors.next()) |at| {
                try pointer.spare.append(core.gpa, .{
                    .ref = .{ .view = keys[at.view], .element = hit.keyOf(core, at) },
                    .flags = core.views.items(.tape)[at.view].targets.items[at.target].flags,
                });
            }
        }
    }
    // The list that is about to be the spare gets as much room, so that
    // going back to elements this deep allocates nothing.
    try pointer.hovered.ensureTotalCapacity(core.gpa, pointer.spare.items.len);
    std.mem.swap(std.ArrayList(Over), &pointer.hovered, &pointer.spare);

    // An element the pointer left goes back to rest, and one it is on shows
    // its look, which a paint since the last refresh may have undone.
    for (pointer.spare.items) |over| {
        restyle(core, over);
        if (!pointer.isOver(over.ref.element)) wake(core, over, .{ .hover = true });
    }
    for (pointer.hovered.items) |over| {
        restyle(core, over);
        if (!contains(pointer.spare.items, over.ref.element)) wake(core, over, .{ .hover = true });
    }
    if (pointer.pressed) |over| updateElement(core, over, .{ .press = true });
}

fn contains(list: []const Over, key: Tape.Key) bool {
    for (list) |over| {
        if (over.ref.element == key) return true;
    }
    return false;
}

/// The state `what` of `over`'s element may have changed: rewrites its
/// record, and runs its view's body if the body asked about that state.
fn updateElement(core: *Core, over: Over, what: view.Watches) void {
    restyle(core, over);
    wake(core, over, what);
}

fn wake(core: *Core, over: Over, what: view.Watches) void {
    core.wakeWatching(over.ref.view, what);
}

/// Rewrites the record of `over`'s element to what the element shows now.
fn restyle(core: *Core, over: Over) void {
    if (over.flags.hasAny(.looks)) looks.refresh(core, over.ref);
}

const testing = std.testing;
const Ui = @import("Ui.zig");
const TestWindow = @import("testing.zig").Window;
const Record = @import("scene.zig").Record;
const Color = geometry.Color;
const FrameStats = Core.FrameStats;

const paint = struct {
    const bar: Color = .rgb(0x101010);
    const rest: Color = .rgb(0x202020);
    const rest_edge: Color = .rgb(0x303030);
    const hover: Color = .rgb(0x404040);
    const active: Color = .rgb(0x505050);
    const active_edge: Color = .rgb(0x606060);
    const plain: Color = .rgb(0x707070);
};

/// A bar with four boxes in a row, each 30 by 20 and 10 apart from x = 10:
/// a button with a hover and an active look, a ghost that paints nothing at
/// rest, a box with both looks that is not clickable, and a plain one.
const Toolbar = struct {
    pub const Props = struct {
        runs: *u32,
        /// Puts a spacer this wide before the boxes.
        shift: *const f32,
    };

    pub fn render(_: *Toolbar, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const bar = ui.open(.{ .direction = .row, .width = .fill, .height = .{ .fixed = 40 }, .padding = .all(10), .gap = 10, .background = paint.bar });
        defer ui.close(bar);
        if (props.shift.* > 0) ui.close(ui.open(.{ .width = .{ .fixed = props.shift.* - 10 }, .height = .{ .fixed = 20 } }));
        ui.close(ui.open(.{
            .id = .named("save"),
            .width = .{ .fixed = 30 },
            .height = .{ .fixed = 20 },
            .background = paint.rest,
            .border = .{ .widths = .all(1), .color = paint.rest_edge },
            .hover = .{ .background = paint.hover },
            .active = .{ .background = paint.active, .border_color = paint.active_edge },
            .clickable = true,
        }));
        ui.close(ui.open(.{ .id = .named("ghost"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .hover = .{ .background = paint.hover } }));
        ui.close(ui.open(.{ .id = .named("inert"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = paint.rest, .hover = .{ .background = paint.hover }, .active = .{ .background = paint.active } }));
        ui.close(ui.open(.{ .id = .named("plain"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = paint.plain }));
    }
};

/// A window on a toolbar, with what its tests read.
const Bench = struct {
    window: TestWindow,
    runs: u32 = 0,
    shift: f32 = 0,

    /// The records of the bar, the button, the ghost, the inert box and the
    /// plain one, in that order.
    const Records = [5]Record;

    fn init(bench: *Bench, gpa: Allocator) !void {
        bench.* = .{ .window = undefined };
        bench.window = try .init(gpa, testing.io, Toolbar, .{ .runs = &bench.runs, .shift = &bench.shift }, .{ .size = .{ .w = 200, .h = 40 } });
    }

    fn records(bench: *Bench) !Records {
        const all = try bench.window.renderer.records(testing.allocator);
        defer testing.allocator.free(all);
        try testing.expectEqual(5, all.len);
        return all[0..5].*;
    }

    fn moveTo(bench: *Bench, x: f32, y: f32) !void {
        try bench.window.dispatch(.{ .pointer_move = .{ .x = x, .y = y } });
    }

    fn button(bench: *Bench, x: f32, y: f32, pressed: bool) !void {
        try bench.window.dispatch(.{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .left, .pressed = pressed } });
    }
};

/// The indices at which two lists of records differ.
fn expectChanged(expected: []const usize, before: Bench.Records, after: Bench.Records) !void {
    var changed: [before.len]usize = undefined;
    var count: usize = 0;
    for (before, after, 0..) |was, is, i| {
        if (std.meta.eql(was, is)) continue;
        changed[count] = i;
        count += 1;
    }
    try testing.expectEqualSlices(usize, expected, changed[0..count]);
}

test "the pointer on an element rewrites that element's record, and runs no body and no layout" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();
    try testing.expectEqual(paint.rest, rest[1].color);

    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, window.core.stats);
    try testing.expectEqual(1, bench.runs);
    try testing.expectEqual(2, window.renderer.draws);
    const hovered = try bench.records();
    try expectChanged(&.{1}, rest, hovered);
    try testing.expectEqual(paint.hover, hovered[1].color);
    // Everything but the color the look names is as the element declared.
    try testing.expectEqual(rest[1].rect, hovered[1].rect);
    try testing.expectEqual(paint.rest_edge, hovered[1].border_color);
    try testing.expectEqual(rest[1].b, hovered[1].b);

    // The bar around the button has no look, and it is not painted again.
    try bench.moveTo(5, 5);
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, window.core.stats);
    try testing.expectEqual(1, bench.runs);
    try testing.expectEqual(rest, try bench.records());
}

test "a move that changes no look leaves nothing to draw" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    try testing.expect(!window.needsFrame());

    // From the bar to the plain box and back: neither has a look.
    try bench.moveTo(5, 5);
    try bench.moveTo(140, 20);
    try testing.expect(!window.needsFrame());
    try window.frame();
    try testing.expectEqual(FrameStats{}, window.core.stats);
    try testing.expectEqual(1, window.renderer.draws);

    try bench.moveTo(20, 20);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expect(!window.needsFrame());
    // A move inside the element it is on already changes nothing.
    try bench.moveTo(25, 15);
    try testing.expect(!window.needsFrame());
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
}

test "an element that paints nothing at rest has a record for its hover look to fill" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();
    try testing.expectEqual(Color.transparent, rest[2].color);
    try testing.expectEqual(geometry.Rect{ .x = 50, .y = 10, .w = 30, .h = 20 }, rest[2].rect);

    try bench.moveTo(60, 20);
    try window.frame();
    const hovered = try bench.records();
    try expectChanged(&.{2}, rest, hovered);
    try testing.expectEqual(paint.hover, hovered[2].color);
}

test "an element with no look paints only what it shows, clickable or not" {
    const Areas = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const column = ui.open(.{ .width = .fill, .height = .fill, .clickable = true });
            defer ui.close(column);
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .clickable = true }));
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = paint.plain, .clickable = true }));
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .hover = .{ .background = paint.hover } }));
        }
    };

    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Areas, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    // The box with a background, and the one with a look to fill.
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(paint.plain, records[0].color);
    try testing.expectEqual(Color.transparent, records[1].color);

    // A press on a clickable element with no look rewrites nothing.
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 10, .y = 10 }, .button = .left, .pressed = true } });
    try testing.expect(!window.needsFrame());
}

test "a press shows the active look while the pointer stays on the element" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();

    // The press comes from outside the button, so the button's record is
    // written twice: the pointer is on it, and then the button is down.
    try bench.button(20, 20, true);
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 2 }, window.core.stats);
    const pressed = try bench.records();
    try expectChanged(&.{1}, rest, pressed);
    try testing.expectEqual(paint.active, pressed[1].color);
    try testing.expectEqual(paint.active_edge, pressed[1].border_color);

    // Held and dragged onto the ghost: the button is at rest again, and the
    // ghost is hovered and not pressed.
    try bench.moveTo(60, 20);
    try window.frame();
    const dragged = try bench.records();
    try expectChanged(&.{2}, rest, dragged);
    try testing.expectEqual(paint.hover, dragged[2].color);

    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expectEqual(pressed, try bench.records());

    // Released on the button: the pointer is still on it. The release is a
    // click, which runs the body once to react and once to render.
    try bench.button(20, 20, false);
    try window.frame();
    const released = try bench.records();
    try expectChanged(&.{1}, rest, released);
    try testing.expectEqual(paint.hover, released[1].color);
    try testing.expectEqual(3, bench.runs);
}

test "a press on an element that is not clickable presses nothing" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();

    // The pointer is on the box, which shows its hover look and never its
    // active one.
    try bench.button(100, 20, true);
    try window.frame();
    const down = try bench.records();
    try expectChanged(&.{3}, rest, down);
    try testing.expectEqual(paint.hover, down[3].color);
    try testing.expectEqual(null, window.core.pointer.pressed);
}

test "the pointer leaving the window puts every look back, and ends a press" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();

    try bench.button(20, 20, true);
    try window.dispatch(.pointer_leave);
    try window.frame();
    try testing.expectEqual(rest, try bench.records());

    // The pointer comes back with the button up: nothing is pressed.
    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expectEqual(paint.hover, (try bench.records())[1].color);
}

test "a view that renders again keeps the look of the element under the pointer" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    try bench.button(20, 20, true);
    try window.frame();
    const pressed = try bench.records();

    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, bench.runs);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .segments_painted = 1, .placements = 1, .records_patched = 1 }, window.core.stats);
    try testing.expectEqual(pressed, try bench.records());
}

test "an element that moves out from under a still pointer loses its look, and the one that moves in gains its own" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    try bench.moveTo(60, 20);
    try window.frame();
    try testing.expectEqual(paint.hover, (try bench.records())[2].color);

    // Everything moves 40 to the right, which puts the button where the
    // ghost was.
    bench.shift = 40;
    window.invalidate();
    try window.frame();
    const shifted = try bench.records();
    try testing.expectEqual(geometry.Rect{ .x = 50, .y = 10, .w = 30, .h = 20 }, shifted[1].rect);
    try testing.expectEqual(paint.hover, shifted[1].color);
    try testing.expectEqual(Color.transparent, shifted[2].color);
}

/// Rows that are views. Each slot has a hover look, and each row holds a
/// button with one of its own.
const List = struct {
    pub const Props = struct { rows: *const u32 };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(list);
        for (0..props.rows.*) |row| {
            _ = ui.mount(Row, .{}, .{ .id = .index(row), .width = .fill, .padding = .all(5), .background = paint.bar, .hover = .{ .background = paint.plain } });
        }
    }

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = paint.rest, .hover = .{ .background = paint.hover } }));
        }
    };
};

test "every element around the pointer shows its hover look, through the slot of its view" {
    const gpa = testing.allocator;
    var rows: u32 = 2;
    var window: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    // Each row is 20 tall: a slot, and a button 5 in from its corner.
    const rest = try window.renderer.records(gpa);
    defer gpa.free(rest);
    try testing.expectEqual(4, rest.len);
    const generations = .{ window.core.scene.segments.items[1].generation, window.core.scene.segments.items[2].generation };

    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 30 } });
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 2 }, window.core.stats);
    const hovered = try window.renderer.records(gpa);
    defer gpa.free(hovered);
    try testing.expectEqual(rest[0], hovered[0]);
    try testing.expectEqual(rest[1], hovered[1]);
    try testing.expectEqual(paint.plain, hovered[2].color);
    try testing.expectEqual(paint.hover, hovered[3].color);
    // The first row's segment is as it was, so a renderer uploads nothing
    // for it.
    try testing.expectEqual(generations[0], window.core.scene.segments.items[1].generation);
    try testing.expect(generations[1] != window.core.scene.segments.items[2].generation);

    // In the slot's padding, the slot alone is hovered.
    try window.dispatch(.{ .pointer_move = .{ .x = 2, .y = 22 } });
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, window.core.stats);
    const beside = try window.renderer.records(gpa);
    defer gpa.free(beside);
    try testing.expectEqual(paint.plain, beside[2].color);
    try testing.expectEqual(paint.rest, beside[3].color);
}

test "a view that goes away under the pointer takes its hover with it" {
    const gpa = testing.allocator;
    var rows: u32 = 2;
    var window: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 30 } });
    try window.frame();
    try testing.expectEqual(2, window.core.pointer.hovered.items.len);

    rows = 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, window.core.pointer.hovered.items.len);
    try testing.expectEqual(2, window.renderer.count());

    // The row that comes back is a new view, under the pointer from its
    // first frame.
    rows = 2;
    window.invalidate();
    try window.frame();
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(paint.plain, records[2].color);
    try testing.expectEqual(paint.hover, records[3].color);
}

test "a warm frame after a hover allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var bench: Bench = undefined;
    try bench.init(failing.allocator());
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const cold = failing;
    try bench.moveTo(20, 20);
    try window.frame();
    // The first hover has a list to allocate, which shows that the counts
    // below would see an allocation.
    try testing.expect(failing.allocations > cold.allocations);
    // So has the first click, which needs a scratch tape.
    try bench.button(20, 20, true);
    try bench.button(20, 20, false);
    try window.frame();

    const before = failing;
    for ([_][2]f32{ .{ 60, 20 }, .{ 20, 20 }, .{ 5, 5 }, .{ 20, 20 } }) |to| {
        try bench.moveTo(to[0], to[1]);
        try window.frame();
        try testing.expect(window.core.stats.records_patched > 0);
    }
    try bench.button(20, 20, true);
    try window.frame();
    try bench.button(20, 20, false);
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
}
