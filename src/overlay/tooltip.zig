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
    /// Nothing: the pointer is elsewhere.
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
            if (ui.isDue(showId(key))) tip.phase = .shown;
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
/// just took: by where the pointer is now, and on a press or Escape.
/// `Window.dispatch` calls this after each pointer and key event, which no
/// scroll is, so that a scroll pays nothing for it.
///
/// Inline, and the work out of line, as `hashLong` is in
/// std/hash/xxhash.zig, so that a window with no tooltip pays one test of a
/// count for it.
pub inline fn follow(core: *Core, event: input.Event) Allocator.Error!void {
    if (core.overlays.tooltips.tips.count() != 0) try followAll(core, event);
}

noinline fn followAll(core: *Core, event: input.Event) Allocator.Error!void {
    sweep(core);
    const is_press = switch (event) {
        .pointer_button => |button| button.pressed,
        else => false,
    };
    const is_escape = switch (event) {
        .key => |key| key.pressed and key.keystroke.key == .escape,
        else => false,
    };
    const tips = core.overlays.tooltips.tips.values();
    for (core.overlays.tooltips.tips.keys(), tips) |key, *tip| {
        const is_on_trigger = core.pointer.isOver(key);
        const is_on_box = tip.is_hoverable and tip.box != null and core.pointer.isOver(tip.box.?);
        // A press on a hoverable tooltip is a press on what it holds.
        if (is_escape or (is_press and !is_on_box)) {
            try change(core, key, tip, if (is_on_trigger) .held_off else .idle);
            continue;
        }
        const is_on = is_on_trigger or is_on_box;
        const next: Phase = switch (tip.phase) {
            .idle => if (is_on_trigger) .waiting else .idle,
            .waiting => if (is_on_trigger) .waiting else .idle,
            .shown, .leaving => if (is_on) .shown else if (tip.is_hoverable) .leaving else .idle,
            .held_off => if (is_on_trigger) .held_off else .idle,
        };
        try change(core, key, tip, next);
    }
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
/// it, and a button `other` further down, in a window 200 by 100.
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
        const save = ui.open(.{ .id = .named("save"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true });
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
