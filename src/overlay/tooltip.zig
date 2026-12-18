//! Tooltips: a box anchored to an element that shows once the pointer has
//! rested on the element for a delay, as gpui's `tooltip`,
//! `hoverable_tooltip` and `tooltip_show_delay` give one.
//!
//! A body asks for one each time it renders, with `Ui.tooltip` or
//! `Ui.openTooltip`, beside the element it explains. zui keeps whether it
//! shows, by the element's key, and does the waiting itself: when the
//! pointer goes onto the element, it starts a timer of the window's for the
//! view, and no body runs until the timer comes due. Then the view runs in
//! an event pass, in which the tooltip starts to show, and renders it as an
//! anchored element of the top layer (src/overlay/Layer.zig). When the
//! pointer leaves, a button goes down or Escape is pressed, zui stops the
//! wait, or hides a tooltip that shows with one render of the view. A
//! tooltip that asks to be hoverable stays while the pointer is on it, and
//! goes a while after the pointer leaves both, so that the pointer can
//! cross the gap between them, as gpui's does.
//!
//! Only a move of the pointer onto the element starts the wait, as only a
//! mouse move schedules a show in gpui. The tooltip follows the elements
//! under the pointer as `Pointer.refresh` finds them after each frame too,
//! so that one whose element a modal dialog covered, or a frame moved
//! from under a still pointer, stops as it does when the pointer leaves.
//!
//! A tooltip takes its colors, its text size and its corners from the
//! theme of the window's color scheme, `theme.Schemes.default` unless the
//! body names another, and carries the tag `tooltip`, by which a sheet
//! adds what the theme does not set, or sets everything with `.look =
//! .sheet`.
//!
//! The store keeps its capacity, so a steady frame allocates nothing. It
//! starts `empty` and frees with `deinit(gpa)`, as the unmanaged list of
//! std/array_list.zig does. The functions take the window's core, as those
//! of src/timer.zig do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const hit = @import("../hit.zig");
const input = @import("../input.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const theme = @import("../theme.zig");
const timer = @import("../timer.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");

/// What `Ui.tooltip` and `Ui.openTooltip` take.
pub const Options = struct {
    /// How long the pointer rests on the element before the tooltip shows:
    /// gpui's default.
    delay: Io.Duration = .fromMilliseconds(500),
    /// Whether the tooltip stays while the pointer is on it, as gpui's
    /// `hoverable_tooltip` does, so that a person can select its text or
    /// press what is in it.
    is_hoverable: bool = false,
    /// Where it stands against the element.
    side: style.Anchor.Side = .bottom,
    alignment: style.Anchor.Alignment = .start,
    gap: f32 = 4,
    look: Look = .scheme,
};

/// Where a tooltip's colors, text size and corners come from.
pub const Look = union(enum) {
    /// The theme of the window's color scheme in `theme.Schemes.default`,
    /// which the tooltip follows when the scheme changes.
    scheme,
    /// This theme.
    theme: theme.Theme,
    /// Nothing but its tag, `tooltip`, so that the window's sheet styles
    /// it entirely.
    sheet,
};

/// The tag every tooltip carries, which a sheet names as `tooltip`.
pub const tag: Tape.Tag = .named("tooltip");

/// How long a hoverable tooltip stays after the pointer leaves it and its
/// element: gpui's.
pub const hide_delay: Io.Duration = .fromMilliseconds(500);

/// What a tooltip is doing.
pub const Phase = enum {
    /// Nothing: the pointer is elsewhere, or came to rest on the element
    /// with no move of its own, as when a dialog over it closed.
    idle,
    /// The pointer rests on the element, and the show timer runs.
    waiting,
    /// It shows.
    shown,
    /// It shows, the pointer has left a hoverable tooltip and its element,
    /// and the hide timer runs.
    leaving,
    /// A press or Escape hid it while the pointer stayed on the element,
    /// and it waits for the pointer to leave before it can show again.
    held_off,
};

/// A tooltip that a body asked for, by the key of its element.
pub const Tip = struct {
    /// The view that asks for it, its key, and its `renders` the last time
    /// it did.
    view: u32,
    view_key: Tape.Key,
    renders: u32,
    delay: Io.Duration,
    is_hoverable: bool,
    phase: Phase = .idle,
    /// The tooltip's own key at its last render while it showed.
    box: ?Tape.Key = null,
};

/// A window's tooltips.
pub const Store = struct {
    tips: std.array_hash_map.Auto(Tape.Key, Tip) = .empty,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        store.tips.deinit(gpa);
        store.* = undefined;
    }
};

/// The id of the timer that shows the tooltip of `trigger`, and of the one
/// that hides it, among the view's timers. An id has its lowest bit set.
fn showId(trigger: Tape.Key) Tape.Id {
    return @fromBackingInt(@backingInt(trigger) | 1);
}

fn hideId(trigger: Tape.Key) Tape.Id {
    return @fromBackingInt((@backingInt(trigger) ^ 0x7f4a7c159e3779b9) | 1);
}

/// Declares the tooltip of element `trigger`, which the running body
/// declared before it and which takes the pointer. Returns the tooltip, an
/// open anchored element, when it shows, and null when it does not. `Ui`
/// documents it as `openTooltip`.
pub fn open(ui: *Ui, trigger: Ui.Node, options: Options) ?Ui.Node {
    if (ui.err != null) return null;
    const core = ui.core;
    const key = ui.nodes.items(.key)[@backingInt(trigger)];
    const tip = switch (ui.mode) {
        .event => core.overlays.tooltips.tips.getPtr(key) orelse return null,
        .render => keep(ui, key, options) catch |err| {
            ui.err = err;
            return null;
        },
    };
    switch (ui.mode) {
        .event => {
            // The pointer may have left the element while the list of the
            // elements under it said nothing (`isLost`), so the tooltip
            // shows only over its element.
            if (ui.isDue(showId(key))) tip.phase = if (core.pointer.isOver(key) or isLost(core)) .shown else .idle;
            if (ui.isDue(hideId(key))) tip.phase = .idle;
        },
        // A timer lasts while each render declares it, and keeps the
        // deadline it got when the pointer went onto the element.
        .render => switch (tip.phase) {
            .waiting => timer.declare(core, ui.current, showId(key), .once, tip.delay) catch |err| {
                ui.err = err;
            },
            .leaving => timer.declare(core, ui.current, hideId(key), .once, hide_delay) catch |err| {
                ui.err = err;
            },
            else => {},
        },
    }
    if (tip.phase != .shown and tip.phase != .leaving) return null;
    var box: style.Box = .{
        .tag = tag,
        .position = .{ .anchored = .{ .to = trigger, .side = options.side, .alignment = options.alignment, .gap = options.gap } },
        .clickable = options.is_hoverable,
    };
    const colors: ?theme.Theme = switch (options.look) {
        .scheme => theme.Schemes.default.pick(ui.preferences()),
        .theme => |chosen| chosen,
        .sheet => null,
    };
    if (colors) |chosen| {
        box.padding = .symmetric(chosen.spacing.small, chosen.spacing.smallest);
        box.radius = .all(chosen.radii.small);
        box.background = chosen.surface.rest;
        box.border = .{ .widths = .all(1), .color = chosen.border.rest };
        box.shadow = .{ .offset = .{ .x = 0, .y = 2 }, .blur = 8, .color = .rgba(0x00000033) };
    }
    const node = ui.open(box);
    if (colors) |chosen| ui.styleText(.{ .color = chosen.text.primary, .size = chosen.type_scale.small });
    if (ui.mode == .render and ui.err == null) tip.box = ui.nodes.items(.key)[@backingInt(node)];
    return node;
}

/// Keeps what a render asked of the tooltip of `key`.
fn keep(ui: *Ui, key: Tape.Key, options: Options) Allocator.Error!*Tip {
    const core = ui.core;
    const entry = try core.overlays.tooltips.tips.getOrPut(core.gpa, key);
    const views = core.views.slice();
    const view_key = views.items(.key)[ui.current];
    if (!entry.found_existing or entry.value_ptr.view_key != view_key) entry.value_ptr.* = .{
        .view = ui.current,
        .view_key = view_key,
        .renders = 0,
        .delay = options.delay,
        .is_hoverable = options.is_hoverable,
    };
    const tip = entry.value_ptr;
    tip.view = ui.current;
    tip.renders = views.items(.renders)[ui.current];
    tip.delay = options.delay;
    tip.is_hoverable = options.is_hoverable;
    return tip;
}

/// Starts, stops, shows and hides tooltips for `event`, which the window
/// just took: by where the pointer is now, and on a press or Escape. Only
/// a move starts a wait. `Window.dispatch` calls this after each pointer
/// and key event, which no scroll is, so that a scroll pays nothing for it.
///
/// Inline, and the work out of line, as `hash` calls `hashLong` in
/// std/hash/xxhash.zig, so that a window with no tooltip pays one test of
/// a count for it.
pub inline fn follow(core: *Core, event: input.Event) Allocator.Error!void {
    if (core.overlays.tooltips.tips.count() != 0) try followAll(core, event);
}

/// Stops and hides tooltips by the elements under the pointer that
/// `Pointer.refresh` just found, which changed with no event for `follow`:
/// a frame moved elements under a still pointer, a scroll moved them, or a
/// modal dialog covered them. A tooltip whose element is no longer among
/// them stops waiting, hides, or holds off no more, as a move off the
/// element does. A refresh starts no wait.
///
/// Inline, and the work out of line, as `follow`: `Pointer.refresh` calls
/// this only when the elements under the pointer changed, so a window with
/// no tooltip pays one test of a count for it then, and a steady frame
/// nothing.
pub inline fn refresh(core: *Core) Allocator.Error!void {
    if (core.overlays.tooltips.tips.count() != 0) try followAll(core, null);
}

/// Follows `event`, or the elements under a still pointer when it is null.
noinline fn followAll(core: *Core, event: ?input.Event) Allocator.Error!void {
    sweep(core);
    var is_move = false;
    var is_press = false;
    var is_escape = false;
    if (event) |taken| switch (taken) {
        .pointer_move => is_move = true,
        .pointer_button => |button| is_press = button.pressed,
        .key => |key| is_escape = key.pressed and key.keystroke.key == .escape,
        else => {},
    };
    const is_lost = isLost(core);
    const tips = core.overlays.tooltips.tips.values();
    for (core.overlays.tooltips.tips.keys(), tips) |key, *tip| {
        const is_on_trigger = core.pointer.isOver(key);
        const is_on_box = tip.is_hoverable and tip.box != null and core.pointer.isOver(tip.box.?);
        // A press on a hoverable tooltip is a press on what it holds.
        if (is_escape or (is_press and !is_on_box)) {
            try change(core, key, tip, if (is_on_trigger) .held_off else .idle);
            continue;
        }
        // The frame that lays the view out finds the elements again and
        // follows them.
        if (is_lost) continue;
        const is_on = is_on_trigger or is_on_box;
        const next: Phase = switch (tip.phase) {
            // A key press, a release or a frame under a still pointer is
            // no move onto the element.
            .idle => if (is_on_trigger and is_move) .waiting else .idle,
            .waiting => if (is_on_trigger) .waiting else .idle,
            .shown, .leaving => if (is_on) .shown else if (tip.is_hoverable) .leaving else .idle,
            .held_off => if (is_on_trigger) .held_off else .idle,
        };
        try change(core, key, tip, next);
    }
}

/// Whether the elements under the pointer, as `Pointer.refresh` last found
/// them, say nothing of where it is: it is in the window, no element is
/// under it, and the root waits for its layout. Until a frame lays the
/// root out the hit test finds nothing in any view (`hit.isBlind`), as
/// after a press whose look while pressed lays its element out again, so
/// that the release finds nothing under a pointer that never left.
fn isLost(core: *const Core) bool {
    const pointer = &core.pointer;
    return pointer.position != null and pointer.hovered.items.len == 0 and hit.isBlind(core);
}

/// Moves the tooltip of `key` to `next`, with the timers each phase runs,
/// and renders its view when it stops showing.
fn change(core: *Core, key: Tape.Key, tip: *Tip, next: Phase) Allocator.Error!void {
    const was = tip.phase;
    if (next == was) return;
    tip.phase = next;
    if (was == .waiting) drop(core, tip.view, showId(key));
    if (was == .leaving) drop(core, tip.view, hideId(key));
    switch (next) {
        .waiting => try timer.declare(core, tip.view, showId(key), .once, tip.delay),
        .leaving => try timer.declare(core, tip.view, hideId(key), .once, hide_delay),
        .idle, .held_off => if (was == .shown or was == .leaving) {
            tip.box = null;
            core.invalidate(tip.view);
        },
        .shown => {},
    }
}

/// Drops timer `id` of view `index`, if it is waiting.
fn drop(core: *Core, index: u32, id: Tape.Id) void {
    for (core.timers.items, 0..) |pending, at| {
        if (pending.view != index or pending.id != id) continue;
        _ = core.timers.popIndex(at);
        return;
    }
}

/// Forgets the tooltips whose views rendered without asking for them, and
/// those of views that are gone, before `follow` looks at the pointer. A
/// render that leaves a tooltip out leaves out its element and drops its
/// timers, so what is left to forget waits for the next event with no
/// harm, and a render pays nothing for it.
fn sweep(core: *Core) void {
    const tips = &core.overlays.tooltips.tips;
    const views = core.views.slice();
    var i = tips.count();
    while (i > 0) {
        i -= 1;
        const tip = tips.values()[i];
        const is_gone = tip.view >= views.len or views.items(.key)[tip.view] != tip.view_key;
        if (!is_gone and tip.renders == views.items(.renders)[tip.view]) continue;
        tips.swapRemoveAt(i);
    }
}

const testing = std.testing;
const Harness = @import("../testing.zig").Harness;

/// A button `save` 60 by 20 at the window's corner with a tooltip under
/// it, and a button `other` further down, in a window 200 by 100. `save`
/// carries the class `tool`, which a sheet may give a look.
const Bar = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        is_hoverable: bool = false,
        /// Times the body ran, to render and for events.
        runs: u32 = 0,
        clicks: u32 = 0,
    };

    pub fn render(_: *Bar, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill, .gap = 40 });
        defer ui.close(root);
        const save = ui.open(.{ .id = .named("save"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true, .classes = &.{.named("tool")} });
        ui.close(save);
        if (ui.wasClicked(save)) state.clicks += 1;
        ui.tooltip(save, "Save the file", .{ .is_hoverable = state.is_hoverable });
        ui.close(ui.open(.{ .id = .named("other"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true }));
    }
};

fn openBar(harness: *Harness, state: *Bar.State) !*Harness.Driver {
    return harness.openWindow(Bar, .{ .state = state }, .{ .size = .{ .w = 200, .h = 100 } });
}

/// Rests the pointer on `save` until its tooltip shows.
fn show(harness: *Harness, bar: *Harness.Driver) !void {
    try bar.hover(.{ .id = .named("save") });
    try harness.advance(.fromMilliseconds(500));
    try bar.expectText("Save the file");
}

test "a tooltip shows once the pointer has rested on its element for the delay, and no body runs while it waits" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Bar.State = .{};
    const bar = try openBar(&harness, &state);
    try testing.expectEqual(1, state.runs);

    try bar.hover(.{ .id = .named("save") });
    try harness.advance(.fromMilliseconds(499));
    try bar.expectNoText("Save the file");
    try testing.expectEqual(1, state.runs);

    // The timer comes due: the bar runs in an event pass and renders.
    try harness.advance(.fromMilliseconds(1));
    try bar.expectText("Save the file");
    try testing.expectEqual(3, state.runs);
    // It stands 4 under the button, in the top layer.
    try testing.expectEqual(1, bar.window.core.overlays.open.items.len);
    // A pointer that moves on the button runs nothing.
    try bar.moveTo(.{ .x = 50, .y = 15 });
    try testing.expectEqual(3, state.runs);
    try bar.expectText("Save the file");
}

test "a tooltip hides when the pointer leaves, a button goes down or Escape is pressed" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Bar.State = .{};
    const bar = try openBar(&harness, &state);

    // A leave before the delay stops the wait.
    try bar.hover(.{ .id = .named("save") });
    try harness.advance(.fromMilliseconds(300));
    try bar.hover(.{ .id = .named("other") });
    try harness.advance(.fromMilliseconds(500));
    try bar.expectNoText("Save the file");
    try testing.expectEqual(1, state.runs);

    try show(&harness, bar);
    try bar.hover(.{ .id = .named("other") });
    try bar.expectNoText("Save the file");

    // A click hides it, and the click still reaches the button. It shows
    // again only once the pointer has left and come back.
    try show(&harness, bar);
    try bar.click(.{ .id = .named("save") });
    try bar.expectNoText("Save the file");
    try testing.expectEqual(1, state.clicks);
    try harness.advance(.fromMilliseconds(1000));
    try bar.expectNoText("Save the file");
    try bar.hover(.{ .id = .named("other") });
    try show(&harness, bar);

    try bar.key("escape");
    try bar.expectNoText("Save the file");
}

test "a hoverable tooltip stays while the pointer is on it, and goes a while after the pointer leaves both" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Bar.State = .{};
    const bar = try openBar(&harness, &state);

    // One that is not hoverable goes as the pointer moves onto it.
    try show(&harness, bar);
    try bar.moveTo(.{ .x = 10, .y = 30 });
    try bar.expectNoText("Save the file");

    state.is_hoverable = true;
    bar.window.invalidate();
    try bar.settle();
    try bar.moveTo(.{ .x = 150, .y = 90 });
    try show(&harness, bar);
    // Across the gap, and on the tooltip, it stays.
    try bar.moveTo(.{ .x = 10, .y = 22 });
    try harness.advance(.fromMilliseconds(100));
    try bar.moveTo(.{ .x = 10, .y = 30 });
    try harness.advance(.fromMilliseconds(1000));
    try bar.expectText("Save the file");
    // A press on it keeps it, and Escape hides it even there.
    try bar.act(&.{.{ .pointer_button = .{ .position = .{ .x = 10, .y = 30 }, .button = .left, .pressed = true } }});
    try bar.release();
    try bar.expectText("Save the file");
    try bar.key("escape");
    try bar.expectNoText("Save the file");
    try bar.moveTo(.{ .x = 150, .y = 90 });
    try show(&harness, bar);
    try bar.moveTo(.{ .x = 10, .y = 30 });

    // Off both, it stays for the hide delay, then goes.
    try bar.moveTo(.{ .x = 150, .y = 90 });
    try harness.advance(.fromMilliseconds(499));
    try bar.expectText("Save the file");
    try harness.advance(.fromMilliseconds(1));
    try bar.expectNoText("Save the file");
}

test "a tooltip that shows and hides again allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Bar.State = .{};
    const bar = try openBar(&harness, &state);
    // The first two rounds give the lists, and the spare tape the second
    // render takes, the room the rounds after them need.
    for (0..3) |round| {
        const is_warm = round == 2;
        try bar.hover(.{ .id = .named("save") });
        if (is_warm) try testing.expectEqual(0, bar.lastFrame().allocations);
        try harness.advance(.fromMilliseconds(500));
        if (is_warm) try testing.expectEqual(0, bar.lastFrame().allocations);
        bar.window.invalidate();
        try bar.settle();
        if (is_warm) try testing.expectEqual(0, bar.lastFrame().allocations);
        try bar.hover(.{ .id = .named("other") });
        if (is_warm) try testing.expectEqual(0, bar.lastFrame().allocations);
    }
    try bar.expectNoText("Save the file");
}

test "a click on an element whose look while pressed or hovered lays it out again holds its tooltip off" {
    // The client's tools recede while pressed, with a transform that lays
    // them out again: the release then hit tests before any frame has laid
    // the button out, and finds nothing under the pointer.
    const sheets = [_][:0]const u8{ ".tool:active { padding: 2px; }", ".tool:hover { padding: 2px; }" };
    for (sheets) |sheet| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Bar.State = .{};
        const bar = try harness.openWindow(Bar, .{ .state = &state }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = sheet });
        // The move, the press and the release in one batch, as a platform
        // reports a click.
        try bar.click(.{ .id = .named("save") });
        try testing.expectEqual(1, state.clicks);
        try bar.moveTo(.{ .x = 50, .y = 12 });
        try harness.advance(.fromMilliseconds(1000));
        try bar.expectNoText("Save the file");
        try bar.hover(.{ .id = .named("other") });
        try show(&harness, bar);
    }
}

test "a tooltip whose element the pointer left before any frame laid it out again does not show" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Bar.State = .{};
    const bar = try harness.openWindow(Bar, .{ .state = &state }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = ".tool:hover { padding: 2px; }" });
    // The hover lays `save` out again, so the second move finds nothing
    // under the pointer, which the frame after it finds again.
    try bar.act(&.{
        .{ .pointer_move = .{ .x = 30, .y = 10 } },
        .{ .pointer_move = .{ .x = 150, .y = 90 } },
    });
    try harness.advance(.fromMilliseconds(1000));
    try bar.expectNoText("Save the file");
}

/// A window 200 by 100 whose root mounts the view `Tools`, which holds
/// the button `save` with a tooltip, and holds the button `open` under it.
/// A click on `open`, or Enter while it has the focus, opens a modal
/// dialog over the window with the button `help` and its own tooltip, and
/// Escape closes it.
const Covered = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        is_open: bool = false,
        /// Times the body of `Tools` ran, to render and for events.
        tools_runs: u32 = 0,
    };

    pub fn render(_: *Covered, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{ .width = .fill, .height = .fill, .gap = 40 });
        defer ui.close(root);
        _ = ui.mount(Tools, .{ .state = state }, .{ .id = .named("tools") });
        const open_button = ui.open(.{ .id = .named("open"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        ui.close(open_button);
        if (ui.wasClicked(open_button)) state.is_open = true;
        if (!state.is_open) return;
        const dialog = ui.openModal(.{ .id = .named("dialog"), .padding = .all(8) }, .{});
        defer ui.close(dialog.node);
        if (dialog.was_cancelled) state.is_open = false;
        const help = ui.open(.{ .id = .named("help"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true });
        ui.close(help);
        ui.tooltip(help, "Get help", .{});
    }
};

const Tools = struct {
    pub const Props = struct { state: *Covered.State };

    pub fn render(_: *Tools, ui: *Ui, props: Props) !void {
        props.state.tools_runs += 1;
        const root = ui.open(.{});
        defer ui.close(root);
        const save = ui.open(.{ .id = .named("save"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true });
        ui.close(save);
        ui.tooltip(save, "Save the file", .{});
    }
};

fn openCovered(harness: *Harness, state: *Covered.State) !*Harness.Driver {
    const driver = try harness.openWindow(Covered, .{ .state = state }, .{ .size = .{ .w = 200, .h = 100 } });
    try driver.focus(.{ .id = .named("open") });
    return driver;
}

test "a tooltip that waits stops when a key opens a modal dialog over its element under a still pointer" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Covered.State = .{};
    const window = try openCovered(&harness, &state);
    const runs = state.tools_runs;
    try window.hover(.{ .id = .named("save") });
    try harness.advance(.fromMilliseconds(300));
    try window.key("enter");
    try testing.expect(state.is_open);
    try harness.advance(.fromMilliseconds(1000));
    try window.expectNoText("Save the file");
    // The wait stops with no body run.
    try testing.expectEqual(runs, state.tools_runs);
}

test "a tooltip that shows hides when a key opens a modal dialog over its element, with one render of its own view" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Covered.State = .{};
    const window = try openCovered(&harness, &state);
    try window.hover(.{ .id = .named("save") });
    try harness.advance(.fromMilliseconds(500));
    try window.expectText("Save the file");
    const runs = state.tools_runs;
    try window.key("enter");
    try testing.expect(state.is_open);
    try window.expectNoText("Save the file");
    try testing.expectEqual(runs + 1, state.tools_runs);
    try harness.advance(.fromMilliseconds(1000));
    try window.expectNoText("Save the file");
}

test "a tooltip of an element inside a modal dialog shows, and one of an element under it does not" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Covered.State = .{};
    const window = try openCovered(&harness, &state);
    try window.key("enter");
    try window.hover(.{ .id = .named("help") });
    try harness.advance(.fromMilliseconds(500));
    try window.expectText("Get help");
    try window.hover(.{ .id = .named("save") });
    try window.expectNoText("Get help");
    try harness.advance(.fromMilliseconds(1000));
    try window.expectNoText("Save the file");
}

test "a key press with the pointer resting on an element starts no wait for its tooltip, and a move does" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Covered.State = .{};
    const window = try openCovered(&harness, &state);
    // The dialog closes under the pointer, which rests where `save` is.
    try window.key("enter");
    try window.hover(.{ .id = .named("save") });
    try window.key("escape");
    try testing.expect(!state.is_open);
    try window.key("x");
    try harness.advance(.fromMilliseconds(1000));
    try window.expectNoText("Save the file");
    const save = try window.find(.{ .id = .named("save") });
    try window.moveTo(.{ .x = save.rect.x + 10, .y = save.rect.y + 10 });
    try harness.advance(.fromMilliseconds(500));
    try window.expectText("Save the file");
}
