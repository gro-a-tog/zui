//! The keyboard's focus, and how keys and text reach a view.
//!
//! A window has at most one focused element. A press of the pointer's left
//! button focuses the innermost focusable element under the pointer, or
//! clears the focus when there is none. The actions `focus_next` and
//! `focus_prev` move it through the focusable elements in the order their
//! tab indices give, as HTML's `tabindex` orders them, and in declaration
//! order where those are equal, which is paint order: a view's elements
//! stand at its slot among its parent's. The focus is kept by key, as the
//! pointer keeps what it is over, and it is cleared when its element is no
//! longer declared or no longer takes it.
//!
//! An element that a body made a tab group with `Ui.tabGroup`, and an open
//! anchored element, keep the focus that is inside them: `focus_next` and `focus_prev` go through
//! their focusable elements alone and wrap at their ends. An anchored
//! element declared with `autofocus` gives its first focusable element the
//! focus when it opens, through `firstInside`, and src/overlay/Layer.zig
//! gives the focus back to where it was when it closes. The action
//! `dismiss` dismisses the innermost open one around the focus.
//!
//! A body moves the focus with `Ui.focus` and `Ui.blur` in an event pass,
//! which leave a `Request` that `settle` carries out once the pass ends. A
//! body that asked `Ui.wasFocused` or `Ui.wasBlurred` hears of each move
//! onto or off an element of its view, in an event pass that `settle` runs,
//! and a body that asked nothing runs no more for a move than it did
//! before. A move that no event brought, as when a frame forgets a focused
//! element or an anchored element gives the focus back, is heard before
//! the next frame renders.
//!
//! A key press goes through `input.match` with the window's keymap and the
//! key contexts on the way out from the focused element. zui handles
//! `focus_next` and `focus_prev` itself. `activate` on a focused clickable
//! element is a click. Any other action runs an event pass on the way to the
//! focused element's view, or to the root when nothing is focused, where
//! `Ui.wasAction` reports it. A key that no binding takes, and committed
//! text, run an event pass for the focused element alone. Pastes and what
//! an input method sends take the same way, through TextInput.zig. A key
//! release reaches the focused element alone too, and only when its view's
//! body asked `Ui.wasKeyReleased`.
//!
//! Finding the next element walks every tape in declaration order and keeps
//! what it has seen, as std/mem.zig's `TokenIterator` walks its buffer. A
//! request and a move not yet heard of are each one optional value on the
//! window, as std/process/Child.zig keeps the `term` of a child that ended.

const std = @import("std");
const Allocator = std.mem.Allocator;
const accessibility = @import("accessibility.zig");
const event_pass = @import("event_pass.zig");
const hit = @import("hit.zig");
const position = @import("layout/position.zig");
const input = @import("input.zig");
const looks = @import("looks.zig");
const Layer = @import("overlay/Layer.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const TextInput = @import("TextInput.zig");
const view = @import("view.zig");
const visibility = @import("visibility.zig");
const Core = @import("Window.zig");
const Ref = Pointer.Ref;

/// Which way `move` goes.
pub const Direction = enum { next, prev };

/// Where a body asked the focus to go, with `Ui.focus` or `Ui.blur`.
pub const Request = union(enum) {
    /// To the element, when it takes the focus.
    focus: Ref,
    /// To no element.
    blur,
};

/// A move of the focus that the bodies which asked to hear of it have not
/// heard of yet: from the element that had the focus before the first move
/// to the one that has it after the last. Null is no element.
pub const Change = struct { from: ?Ref, to: ?Ref };

/// How many times `settle` runs the bodies that hear of a move before it
/// gives up, since a body that moves the focus each time it hears of a move
/// would never let it rest.
pub const max_rounds = 8;

/// Gives the focus to the element `to` names, or to none, and rewrites the
/// looks of the element that had it and of the one that has it. The bodies
/// that asked to hear of the move hear of it at the next `settle`. Out of
/// line, so that the frame that calls `afterPaint` does not carry it.
pub noinline fn set(core: *Core, to: ?Ref) void {
    const before = core.focused;
    if (std.meta.eql(before, to)) return;
    core.focused = to;
    TextInput.focusChanged(core);
    for ([_]?Ref{ before, to }) |changed| {
        const ref = changed orelse continue;
        looks.refresh(core, ref);
        core.wakeWatching(ref.view, .{ .focus = true, .focus_move = true });
    }
    if (core.focus_change) |*change| {
        change.to = to;
    } else if (watcherOf(core, before) != null or watcherOf(core, to) != null) {
        core.focus_change = .{ .from = before, .to = to };
    }
}

/// Moves the focus where a body asked it to, and runs the bodies that asked
/// to hear of each move of the focus since they last heard, until neither
/// is left or `max_rounds` have run. Called where no body runs: after an
/// event pass, after the events that move the focus, and before a frame
/// renders. Out of line, so that a frame that moved no focus pays one test
/// for it where it calls this.
pub noinline fn settle(core: *Core) Allocator.Error!void {
    for (0..max_rounds) |_| {
        if (core.focus_request != null) takeRequest(core);
        const change = core.focus_change orelse return;
        core.focus_change = null;
        try announce(core, change);
    }
    core.focus_request = null;
    core.focus_change = null;
}

/// Carries out the request a body left, if any. An element that its view
/// did not declare when it last rendered takes the focus, which
/// `afterPaint` takes back if the next render leaves the element out, so
/// that a body can focus an element it declares for the first time. Out of line for the reason `settle` is.
noinline fn takeRequest(core: *Core) void {
    const request = core.focus_request orelse return;
    core.focus_request = null;
    switch (request) {
        .blur => set(core, null),
        .focus => |ref| {
            const at = Pointer.locate(core, ref) orelse {
                if (!isDeclared(core, ref)) set(core, ref);
                return;
            };
            if (!targetAt(core, at).flags.focusable) return;
            set(core, ref);
            reveal(core, at);
        },
    }
}

/// Whether the last render of the view of `ref` declared its element.
fn isDeclared(core: *const Core, ref: Ref) bool {
    const index = core.by_key.get(ref.view) orelse return false;
    return std.mem.findScalar(Tape.Key, core.views.items(.tape)[index].nodes.items(.key), ref.element) != null;
}

/// Runs the bodies that asked to hear of `change`: those of the views that
/// declare the element it left and the one it reached, in one event pass,
/// so that a body on the way to both hears of it once.
fn announce(core: *Core, change: Change) Allocator.Error!void {
    if (std.meta.eql(change.from, change.to)) return;
    const from = watcherOf(core, change.from);
    const to = watcherOf(core, change.to);
    var targets: [2]u32 = undefined;
    var len: usize = 0;
    if (from) |index| {
        targets[len] = index;
        len += 1;
    }
    if (to) |index| {
        if (from == null or from.? != index) {
            targets[len] = index;
            len += 1;
        }
    }
    if (len == 0) return;
    try event_pass.runPaths(core, targets[0..len], .{ .focus = .{
        .from = if (change.from) |ref| ref.element else null,
        .to = if (change.to) |ref| ref.element else null,
    } });
}

/// The row of the view that declares the element `ref` names, when its
/// body asked to hear of a move of the focus.
fn watcherOf(core: *const Core, ref: ?Ref) ?u32 {
    const index = core.by_key.get((ref orelse return null).view) orelse return null;
    return if (core.views.items(.watches)[index].focus_move) index else null;
}

fn targetAt(core: *const Core, at: hit.Hit) Tape.Target {
    return core.views.items(.tape)[at.view].targets.items[at.target];
}

/// Moves the focus to the next or the previous focusable element in the
/// order of their tab indices, and wraps at either end. With nothing
/// focused, the first or the last element takes it. Inside a tab group or
/// an open anchored element, only the focusable elements inside the
/// innermost one take it.
pub fn move(core: *Core, direction: Direction) void {
    const focused: ?hit.Hit = if (core.focused) |ref| Pointer.locate(core, ref) else null;
    const current: ?Tape.Key = if (focused != null) core.focused.?.element else null;
    const scope: ?Layer.Holder = if (focused) |found| scopeOf(core, found) else null;
    // The first walk finds where the focused element stands, and the second
    // the elements around it.
    var find: Walk = .{ .views = core.views.slice(), .current = current };
    find.visitScope(scope);
    var walk: Walk = .{ .views = core.views.slice(), .current = current, .place = find.place };
    walk.visitScope(scope);
    const to = switch (direction) {
        .next => if (walk.place != null) walk.after orelse walk.first else walk.first,
        .prev => if (walk.place != null) walk.before orelse walk.last else walk.last,
    };
    const ref = (to orelse return).ref;
    set(core, ref);
    if (Pointer.locate(core, ref)) |at| reveal(core, at);
}

/// The innermost element around the element at `at`, itself included,
/// that keeps the focus inside it: a tab group, or an open anchored
/// element. Null when none does.
fn scopeOf(core: *const Core, at: hit.Hit) ?Layer.Holder {
    const holder = Layer.holding(core, at);
    var ancestors: hit.Ancestors = .init(core, at);
    while (ancestors.next()) |around| {
        const node = targetAt(core, around).node;
        if (targetAt(core, around).flags.tab_group) return .{ .view = around.view, .node = node };
        if (holder) |inside| if (inside.view == around.view and inside.node == node) return inside;
    }
    return null;
}

/// The first focusable element in declaration order inside element `node`
/// of view `index`, the views mounted inside it included, or null when
/// none is.
pub fn firstInside(core: *const Core, index: u32, node: u32) ?Ref {
    var walk: Walk = .{ .views = core.views.slice(), .current = null, .by_declaration = true };
    walk.visitInside(index, node);
    return if (walk.first) |first| first.ref else null;
}

/// Scrolls each scroll container around the element at `at`, from the
/// innermost out, the least distance that shows the element whole, as far
/// as each container can move. A virtual list that moves this way past the
/// rows it declared runs its view, which declares the rows around the
/// element.
fn reveal(core: *Core, at: hit.Hit) void {
    var index = at.view;
    var node = core.views.items(.tape)[index].targets.items[at.target].node;
    // The element as each container sees it: in the coordinates of the
    // container's clip, moved by the containers inside it.
    var rect = core.views.items(.tape)[index].nodes.items(.rect)[node];
    while (true) {
        const tape = core.tapeOf(index);
        // A sticky element shows where its offset moves it, as do the
        // elements inside it.
        const stuck = position.stickyShift(tape, node, core.scene.scale);
        rect.x += stuck.x;
        rect.y += stuck.y;
        var clip = tape.clipAround(node);
        while (clip != Tape.Clip.none) : (clip = tape.clips.items[clip].parent) {
            const entry = tape.clips.items[clip];
            if (entry.scroll != .none) _ = core.scrollTo(index, clip, entry.reveal(rect));
            const placed = tape.clips.items[clip].placed(core.scene.scale);
            rect.x -= placed.x;
            rect.y -= placed.y;
        }
        if (index == Core.root) return;
        const parent = core.views.items(.parent)[index];
        const slot = core.views.items(.slot)[index];
        const nodes = core.tapeOf(parent).nodes.slice();
        const padding = nodes.items(.layout)[slot].padding;
        rect.x += nodes.items(.rect)[slot].x + padding.left;
        rect.y += nodes.items(.rect)[slot].y + padding.top;
        index = parent;
        node = slot;
    }
}

/// The focusable elements of every tape in tab order, and where the focused
/// one stands among them.
///
/// An element's place in the order is its rank, then where it is declared:
/// a tab index above zero is its own rank, and zero ranks after every
/// index above it. The keys pass over an element with an index below zero,
/// but when it has the focus, it stands where an index of zero would put
/// it, so that the focus goes on from there.
const Walk = struct {
    views: std.MultiArrayList(view.Record).Slice,
    current: ?Tape.Key,
    /// Where the focused element stands, once a walk has found it.
    place: ?u64 = null,
    /// Takes the elements in declaration order, whatever their tab index,
    /// as an anchored element's `autofocus` does.
    by_declaration: bool = false,
    /// How many focusable elements the walk has met.
    seen: u32 = 0,
    first: ?Stop = null,
    last: ?Stop = null,
    /// The last element before the focused one.
    before: ?Stop = null,
    /// The first element after the focused one.
    after: ?Stop = null,

    /// An element the keys may move the focus to, and its place.
    const Stop = struct { ref: Ref, place: u64 };

    /// The rank of the elements whose tab index is zero, past every index
    /// above zero.
    const rank_of_zero: u64 = std.math.maxInt(i16) + 1;

    fn visit(walk: *Walk, index: u32) void {
        walk.visitRange(index, 0, @intCast(walk.views.items(.tape)[index].nodes.len));
    }

    /// Visits the elements inside `scope`, or every element when it is null.
    fn visitScope(walk: *Walk, scope: ?Layer.Holder) void {
        if (scope) |inside| walk.visitInside(inside.view, inside.node) else walk.visit(Core.root);
    }

    /// Visits element `node` of view `index` and everything inside it.
    fn visitInside(walk: *Walk, index: u32, node: u32) void {
        walk.visitRange(index, node, walk.views.items(.tape)[index].nodes.items(.end)[node]);
    }

    /// Visits the elements of view `index` from `first` up to `end`, and
    /// the views mounted in them.
    fn visitRange(walk: *Walk, index: u32, first: u32, end: u32) void {
        const views = walk.views;
        const tape = &views.items(.tape)[index];
        const nodes = tape.nodes.slice();
        const keys = nodes.items(.key);
        const kinds = nodes.items(.kind);
        const payloads = nodes.items(.payload);
        const targets = tape.targets.items;
        var next_target: usize = 0;
        while (next_target < targets.len and targets[next_target].node < first) next_target += 1;
        const hides = visibility.hasHidden(tape);
        for (first..end) |n| {
            const is_hidden = hides and visibility.isHidden(tape, @intCast(n));
            if (next_target < targets.len and targets[next_target].node == n) {
                const target = targets[next_target];
                if (target.flags.focusable and !is_hidden) walk.see(.{ .view = views.items(.key)[index], .element = keys[n] }, target.tab_index);
                next_target += 1;
            }
            if (kinds[n] != .slot or is_hidden) continue;
            const child = payloads[n];
            // A body that failed in a mount leaves a slot that names no view.
            if (child == Core.root or child >= views.len or views.items(.parent)[child] != index) continue;
            walk.visit(child);
        }
    }

    fn see(walk: *Walk, ref: Ref, tab_index: i16) void {
        const rank: u64 = if (tab_index > 0 and !walk.by_declaration) @intCast(tab_index) else rank_of_zero;
        const place = (rank << 32) | walk.seen;
        walk.seen += 1;
        if (walk.current == ref.element) walk.place = place;
        if (tab_index < 0 and !walk.by_declaration) return;
        const stop: Stop = .{ .ref = ref, .place = place };
        if (walk.first == null or place < walk.first.?.place) walk.first = stop;
        if (walk.last == null or place > walk.last.?.place) walk.last = stop;
        const at = walk.place orelse return;
        if (place < at and (walk.before == null or place > walk.before.?.place)) walk.before = stop;
        if (place > at and (walk.after == null or place < walk.after.?.place)) walk.after = stop;
    }
};

/// What a frame does once it has painted: forgets a focused element that
/// is no longer declared or no longer takes the focus, and gives the
/// focused one its look again, since paint left every element at rest. The
/// bodies that asked to hear of the move hear of it before the next frame
/// renders.
pub fn afterPaint(core: *Core) void {
    defer TextInput.afterPaint(core);
    const ref = core.focused orelse return;
    const at = Pointer.locate(core, ref);
    if (at == null or !targetAt(core, at.?).flags.focusable or isHiddenAt(core, at.?)) return set(core, null);
    looks.refresh(core, ref);
}

/// Whether the element at `at` is hidden, or inside a view mounted in a
/// hidden element, as `visibility` says, which takes it out of the focus.
fn isHiddenAt(core: *const Core, at: hit.Hit) bool {
    const tape = &core.views.items(.tape)[at.view];
    return visibility.isHidden(tape, tape.targets.items[at.target].node) or visibility.isViewHidden(core, at.view);
}

/// A press of the pointer's left button: focuses the innermost focusable
/// element the pointer is over, or nothing, and runs the bodies that asked
/// to hear of the move.
pub fn pointerPressed(core: *Core) Allocator.Error!void {
    const to: ?Ref = for (core.pointer.hovered.items) |over| {
        if (!over.flags.focusable) continue;
        const at = Pointer.locate(core, over.ref) orelse continue;
        if (!isHiddenAt(core, at)) break over.ref;
    } else null;
    set(core, to);
    try settle(core);
}

/// A key went down, or repeats.
///
/// Returns whether a binding took the key, as `std.process.Args.Iterator.skip`
/// returns whether it consumed an argument. The window then keeps the text
/// the same press types from the focused element.
pub fn keyDown(core: *Core, keystroke: input.Keystroke) Allocator.Error!bool {
    setModifiers(core, keystroke.mods);
    const took = try dispatchKey(core, keystroke);
    try settle(core);
    return took;
}

fn dispatchKey(core: *Core, keystroke: input.Keystroke) Allocator.Error!bool {
    const focused: ?hit.Hit = if (core.focused) |ref| Pointer.locate(core, ref) else null;
    try collectContexts(core, focused);
    const action = input.match(core.keymap, keystroke, core.contexts.items) orelse {
        const at = focused orelse return false;
        try event_pass.run(core, at.view, .{ .key = .{ .target = core.focused.?.element, .keystroke = keystroke } });
        return false;
    };
    switch (action) {
        input.actions.focus_next => {
            move(core, .next);
            return true;
        },
        input.actions.focus_prev => {
            move(core, .prev);
            return true;
        },
        input.actions.dismiss => if (try Layer.dismissFocused(core, focused)) return true,
        input.actions.activate => if (focused) |at| {
            const target = core.views.items(.tape)[at.view].targets.items[at.target];
            if (target.flags.clickable) {
                try event_pass.run(core, at.view, .{ .click = core.focused.?.element });
                return true;
            }
        },
        else => {},
    }
    try event_pass.run(core, if (focused) |at| at.view else Core.root, .{ .action = action });
    return true;
}

/// A key went up. The release reaches the focused element, in an event pass
/// where `Ui.wasKeyReleased` reports it, when the body of its view asked to
/// hear of one. No binding takes a release. Out of line, as the other
/// handlers of rare events here are, so that `Window.dispatch` stays small
/// where it is inlined.
pub noinline fn keyUp(core: *Core, keystroke: input.Keystroke) Allocator.Error!void {
    setModifiers(core, keystroke.mods);
    const ref = core.focused orelse return;
    const index = core.by_key.get(ref.view) orelse return;
    if (!core.views.items(.watches)[index].key_release) return;
    const at = Pointer.locate(core, ref) orelse return;
    try event_pass.run(core, at.view, .{ .release = .{ .target = ref.element, .keystroke = keystroke } });
}

/// The modifier keys held are `mods` now. A body that asked `Ui.modifiers`
/// runs again when they changed. Out of line for the reason `keyUp` is.
pub noinline fn setModifiers(core: *Core, mods: input.Mods) void {
    if (core.modifiers == mods) return;
    core.modifiers = mods;
    wakeEvery(core, .{ .window = true });
}

/// The window took the keyboard's focus, or lost it. A body that asked
/// `Ui.isWindowFocused` runs again when that changed, and so does a tool
/// that reads the window. Out of line for the reason `keyUp` is.
pub noinline fn setWindowFocused(core: *Core, is_focused: bool) void {
    if (core.accessible.is_window_focused == is_focused) return;
    accessibility.setWindowFocused(core, is_focused);
    wakeEvery(core, .{ .window = true });
}

/// Marks to run every view whose body asked about a state of `what`, a
/// state of the whole window, the last time it rendered. A window whose
/// bodies never asked looks at no view, and one whose bodies stopped asking
/// looks once more.
fn wakeEvery(core: *Core, what: view.Watches) void {
    if (!core.window_watches.hasAny(what)) return;
    const watches = core.views.items(.watches);
    var found = false;
    var live = core.by_key.valueIterator();
    while (live.next()) |index| {
        if (!watches[index.*].hasAny(what)) continue;
        core.invalidate(index.*);
        found = true;
    }
    if (!found) core.window_watches = @fromBackingInt(@backingInt(core.window_watches) & ~@backingInt(what));
}

/// Text that a key or an input method committed. It reaches the focused
/// element, and nothing when no element is focused.
pub fn commitText(core: *Core, text: input.Event.Text) Allocator.Error!void {
    const ref = core.focused orelse return;
    const at = Pointer.locate(core, ref) orelse return;
    try event_pass.run(core, at.view, .{ .text = .{ .target = ref.element, .text = text } });
}

/// Fills `core.contexts` with the key contexts on the way out from the
/// element at `focused`, innermost first.
fn collectContexts(core: *Core, focused: ?hit.Hit) Allocator.Error!void {
    core.contexts.clearRetainingCapacity();
    const at = focused orelse return;
    var ancestors: hit.Ancestors = .init(core, at);
    while (ancestors.next()) |around| {
        const context = core.views.items(.tape)[around.view].targets.items[around.target].key_context;
        if (context != .none) try core.contexts.append(core.gpa, context);
    }
}

const testing = std.testing;
const Ui = @import("Ui.zig");
const TestWindow = @import("testing.zig").Window;
const Color = @import("geometry.zig").Color;
const Record = @import("scene.zig").Record;

const ring: Color = .rgb(0x93c5fd);
const edge: Color = .rgb(0x444444);
const duplicate: input.Action = .named("test.duplicate");
const save: input.Action = .named("test.save");
const keymap = input.default_keymap ++ input.keymap(.{
    .{ "ctrl+d", duplicate, "panel" },
    .{ "ctrl+s", save },
});

const Log = struct {
    runs: [256]u32 = @splat(0),
    clicks: [256]u32 = @splat(0),
    actions: [256]u32 = @splat(0),
    keys: [256]?input.Key = @splat(null),
    text: [16]u8 = undefined,
    text_len: usize = 0,
    focused: bool = false,
};

/// A focusable, clickable box 40 by 20 whose focus look is a ring.
fn field(ui: *Ui, log: *Log, id: Tape.Id, name: u8) void {
    const node = ui.open(.{ .id = id, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .border = .{ .widths = .all(1), .color = edge }, .focus = .{ .border_color = ring }, .focusable = true, .clickable = true });
    defer ui.close(node);
    if (ui.wasClicked(node)) log.clicks[name] += 1;
    if (ui.pressedKey(node)) |keystroke| log.keys[name] = keystroke.key;
    if (ui.typedText(node)) |text| {
        @memcpy(log.text[log.text_len..][0..text.len], text);
        log.text_len += text.len;
    }
}

/// Field a, a panel view with fields b and c in the "panel" key context,
/// field d when it is shown, and a box that takes no focus. Each is 20 tall,
/// one under the other.
const Form = struct {
    pub const Props = struct { log: *Log, show_d: *const bool };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        props.log.runs['f'] += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        field(ui, props.log, .named("a"), 'a');
        _ = ui.mount(Panel, .{ .log = props.log }, .{ .id = .named("panel"), .key_context = .named("panel") });
        if (props.show_d.*) field(ui, props.log, .named("d"), 'd');
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = .rgb(0x999999) }));
        if (ui.wasAction(save)) props.log.actions['f'] += 1;
        if (ui.wasAction(duplicate)) props.log.actions['F'] += 1;
    }

    const Panel = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Panel, ui: *Ui, props: Panel.Props) !void {
            props.log.runs['p'] += 1;
            const column = ui.open(.{});
            defer ui.close(column);
            field(ui, props.log, .named("b"), 'b');
            field(ui, props.log, .named("c"), 'c');
            if (ui.wasAction(duplicate)) props.log.actions['p'] += 1;
        }
    };
};

const Bench = struct {
    window: TestWindow,
    log: Log = .{},
    show_d: bool = true,

    fn init(bench: *Bench) !void {
        bench.* = .{ .window = undefined };
        bench.window = try .init(testing.allocator, testing.io, Form, .{ .log = &bench.log, .show_d = &bench.show_d }, .{ .size = .{ .w = 100, .h = 120 }, .keymap = &keymap });
        try bench.window.frame();
    }

    fn key(bench: *Bench, comptime spec: []const u8) !void {
        const keystroke = input.keymap(.{.{ spec, save }})[0].keystroke;
        try bench.window.dispatch(.{ .key = .{ .keystroke = keystroke, .pressed = true, .repeat = false } });
    }

    fn click(bench: *Bench, x: f32, y: f32) !void {
        for ([_]bool{ true, false }) |pressed| {
            try bench.window.dispatch(.{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .left, .pressed = pressed } });
        }
    }

    /// Which record of the fields a, b, c and d wears the ring, after a
    /// frame. Null when none does.
    fn ringed(bench: *Bench) !?usize {
        try bench.window.frame();
        const records = try bench.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var found: ?usize = null;
        for (records, 0..) |record, i| {
            if (record.border_color.r != ring.r or record.border_color.b != ring.b) continue;
            try testing.expectEqual(null, found);
            found = i;
        }
        return found;
    }
};

test "focus_next walks the focusable elements in declaration order, through a child view, and wraps" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();

    try testing.expectEqual(null, try bench.ringed());
    for ([_]usize{ 0, 1, 2, 3, 0, 1 }) |expected| {
        try bench.key("tab");
        try testing.expectEqual(expected, try bench.ringed());
    }
    for ([_]usize{ 0, 3, 2 }) |expected| {
        try bench.key("shift+tab");
        try testing.expectEqual(expected, try bench.ringed());
    }
    // Moving the focus ran no body.
    try testing.expectEqual([2]u32{ 1, 1 }, .{ bench.log.runs['f'], bench.log.runs['p'] });
}

test "with nothing focused, focus_prev takes the last element" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();
    try bench.key("shift+tab");
    try testing.expectEqual(3, try bench.ringed());
}

test "a focus look rewrites one record and runs no body and no layout" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();
    try bench.key("tab");
    try bench.window.frame();
    try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, bench.window.core.stats);
    // From a to b: one record goes back to rest, and one gets the ring.
    try bench.key("tab");
    try bench.window.frame();
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, bench.window.core.stats);
}

test "a press on a focusable element focuses it, and a press on nothing focusable clears the focus" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();

    try bench.click(10, 50);
    try testing.expectEqual(2, try bench.ringed());
    try testing.expectEqual(1, bench.log.clicks['c']);
    // From c, the next one is d.
    try bench.key("tab");
    try testing.expectEqual(3, try bench.ringed());

    try bench.click(10, 90);
    try testing.expectEqual(null, try bench.ringed());
    try bench.click(80, 10);
    try testing.expectEqual(null, try bench.ringed());
}

test "a key bound in the keymap reaches the bodies on the way to the focused view as its action" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();

    // Nothing is focused, so the binding in the panel's context does not
    // apply, and the one for everywhere reaches the root alone.
    try bench.key("ctrl+d");
    try bench.key("ctrl+s");
    try testing.expectEqual([3]u32{ 1, 0, 0 }, .{ bench.log.actions['f'], bench.log.actions['F'], bench.log.actions['p'] });
    try testing.expectEqual(1, bench.log.runs['p']);

    // With b focused, the panel's context is on the focus path.
    try bench.window.frame();
    try bench.key("tab");
    try bench.key("tab");
    try bench.key("ctrl+d");
    try testing.expectEqual([3]u32{ 1, 1, 1 }, .{ bench.log.actions['f'], bench.log.actions['F'], bench.log.actions['p'] });
    try bench.window.frame();
    try testing.expectEqual(2, bench.window.core.stats.event_views);

    // With a focused, it is not.
    try bench.key("shift+tab");
    try bench.key("ctrl+d");
    try testing.expectEqual(1, bench.log.actions['p']);
}

test "activate on a focused clickable element is a click" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();
    try bench.key("enter");
    try testing.expectEqual(0, bench.log.clicks['a']);
    try bench.key("tab");
    try bench.key("enter");
    try bench.key("space");
    try testing.expectEqual(2, bench.log.clicks['a']);
}

test "the text a key types reaches no element when a binding took the key" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();
    const window = &bench.window;

    // Space activates the focused field, and the platform then reports the
    // space it typed.
    try bench.key("tab");
    try bench.key("space");
    try window.dispatch(.{ .text = .init(" ") });
    try testing.expectEqual(1, bench.log.clicks['a']);
    try testing.expectEqual(0, bench.log.text_len);

    // Tab typed nothing here, so the text after the next key is that key's.
    try bench.key("tab");
    try bench.key("x");
    try window.dispatch(.{ .text = .init("x") });
    try testing.expectEqualStrings("x", bench.log.text[0..bench.log.text_len]);
}

test "a key no binding takes, and committed text, reach the focused element alone" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();
    const window = &bench.window;

    try bench.key("x");
    try window.dispatch(.{ .text = .init("no") });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.event_passes);

    try bench.key("tab");
    try bench.key("tab");
    try bench.key("x");
    try window.dispatch(.{ .text = .init("né") });
    try window.dispatch(.{ .text = .init("!") });
    try testing.expectEqual(input.Key.char('x'), bench.log.keys['b']);
    try testing.expectEqual(null, bench.log.keys['a']);
    try testing.expectEqualStrings("né!", bench.log.text[0..bench.log.text_len]);
    // A release and a key that is not pressed reach nothing.
    try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .char('y') }, .pressed = false, .repeat = false } });
    try testing.expectEqual(input.Key.char('x'), bench.log.keys['b']);
}

test "the focus goes when its element is no longer declared" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.window.deinit();
    try bench.key("shift+tab");
    try testing.expectEqual(3, try bench.ringed());

    bench.show_d = false;
    bench.window.invalidate();
    try testing.expectEqual(null, try bench.ringed());
    try testing.expectEqual(null, bench.window.core.focused);
    bench.show_d = true;
    bench.window.invalidate();
    try testing.expectEqual(null, try bench.ringed());
}

test "a body that asks whether an element is focused runs again when it gains or loses the focus" {
    const Asker = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            props.log.runs['q'] += 1;
            const column = ui.open(.{});
            defer ui.close(column);
            const node = ui.open(.{ .id = .named("q"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .focusable = true });
            defer ui.close(node);
            props.log.focused = ui.isFocused(node);
        }
    };
    var log: Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Asker, .{ .log = &log }, .{});
    defer window.deinit();
    try window.frame();

    try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } });
    try window.frame();
    try testing.expectEqual(2, log.runs['q']);
    try testing.expect(log.focused);
    // Tab wraps to the same element, which changes nothing.
    try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = true } });
    try testing.expect(!window.needsFrame());
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 300, .y = 300 }, .button = .left, .pressed = true } });
    try window.frame();
    try testing.expectEqual(3, log.runs['q']);
    try testing.expect(!log.focused);
}

const Harness = @import("testing/Harness.zig");
const Box = @import("style.zig").Box;
const Inset = @import("style.zig").Inset;

/// What the views of the tests below report, by the name of an element.
const Heard = struct {
    runs: [256]u32 = @splat(0),
    event_runs: [256]u32 = @splat(0),
    focused: [256]u32 = @splat(0),
    blurred: [256]u32 = @splat(0),
    released: [256]?input.Keystroke = @splat(null),
    x_releases: u32 = 0,
    /// What happened, in order, as one letter each.
    order: [16]u8 = undefined,
    order_len: usize = 0,
    is_window_focused: ?bool = null,
    mods: input.Mods = .{},
    click: ?Pointer.Click = null,
    pointer: ?Pointer.Status = null,

    fn note(heard: *Heard, what: u8) void {
        heard.order[heard.order_len] = what;
        heard.order_len += 1;
    }
};

const go = struct {
    const field: input.Action = .named("test.focus_field");
    const plain: input.Action = .named("test.focus_plain");
    const away: input.Action = .named("test.blur");
};
const moving_keymap = input.default_keymap ++ input.keymap(.{
    .{ "ctrl+f", go.field },
    .{ "ctrl+p", go.plain },
    .{ "ctrl+b", go.away },
});

/// A box 40 by 20 with `id`, and whatever fields `extra` sets.
fn spot(id: Tape.Id, comptime extra: anytype) Box {
    var box: Box = .{ .id = id, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 } };
    inline for (@typeInfo(@TypeOf(extra)).@"struct".field_names) |name| @field(box, name) = @field(extra, name);
    return box;
}

/// A button that moves the focus to a field from code when it is clicked,
/// the field, with a ring for its focus look, and a box that takes no
/// focus. Actions move the focus from code too, and a body that asks as it
/// renders moves nothing, since it renders each frame it runs.
const Mover = struct {
    pub const Props = struct {};

    pub fn render(_: *Mover, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        const button = ui.open(spot(.named("to_field"), .{ .clickable = true }));
        ui.close(button);
        const target = ui.open(spot(.named("field"), .{ .focusable = true, .border = @FieldType(Box, "border"){ .widths = .all(1), .color = edge }, .focus = @FieldType(Box, "focus"){ .border_color = ring } }));
        ui.close(target);
        const plain = ui.open(spot(.named("plain"), .{}));
        ui.close(plain);
        if (ui.wasClicked(button) or ui.wasAction(go.field)) ui.focus(target);
        if (ui.wasAction(go.plain)) ui.focus(plain);
        if (ui.wasAction(go.away)) ui.blur();
        if (ui.mode == .render) ui.blur();
    }
};

/// How many records wear the ring.
fn ringed(page: *Harness.Driver) !usize {
    const records = try page.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (std.meta.eql(record.border_color, ring)) count += 1;
    }
    return count;
}

test "a body moves the focus to an element from code where a click answered, and takes it away" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    const page = try harness.openWindow(Mover, .{}, .{});
    const field_target: Harness.Target = .{ .id = .named("field") };

    try page.click(.{ .id = .named("to_field") });
    try testing.expect(try page.isFocused(field_target));
    try testing.expectEqual(1, try ringed(page));
    // A request for an element that takes no focus leaves it where it is.
    try page.key("ctrl+p");
    try testing.expect(try page.isFocused(field_target));
    try page.key("ctrl+b");
    try testing.expectEqual(null, page.window.core.focused);
    try testing.expectEqual(0, try ringed(page));
    try page.key("ctrl+f");
    try testing.expect(try page.isFocused(field_target));
    try testing.expectEqual(1, try ringed(page));
}

/// A view whose body asks to hear of the focus moving onto and off its two
/// fields, which it names `name` and `name` + 1.
const Listener = struct {
    pub const Props = struct { heard: *Heard, name: u8 };

    pub fn render(_: *Listener, ui: *Ui, props: Props) !void {
        const heard = props.heard;
        heard.runs[props.name] += 1;
        if (ui.mode == .event) heard.event_runs[props.name] += 1;
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        for (0..2) |i| {
            const name: u8 = props.name + @as(u8, @intCast(i));
            const node = ui.open(spot(.index(name), .{ .focusable = true, .clickable = true }));
            defer ui.close(node);
            if (ui.wasBlurred(node)) {
                heard.blurred[name] += 1;
                heard.note('b');
            }
            if (ui.wasFocused(node)) heard.focused[name] += 1;
            if (ui.wasClicked(node)) heard.note('c');
        }
    }
};

/// A view whose body asks nothing of the focus, with one field `name`.
const Quiet = struct {
    pub const Props = struct { heard: *Heard, name: u8 };

    pub fn render(_: *Quiet, ui: *Ui, props: Props) !void {
        props.heard.runs[props.name] += 1;
        if (ui.mode == .event) props.heard.event_runs[props.name] += 1;
        ui.close(ui.open(spot(.index(props.name), .{ .focusable = true })));
    }
};

/// A listener with fields l and m, then a quiet view with field q, and a
/// box under them that takes no focus.
const Listeners = struct {
    pub const Props = struct { heard: *Heard };

    pub fn render(_: *Listeners, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Listener, .{ .heard = props.heard, .name = 'l' }, .{ .id = .named("listener") });
        _ = ui.mount(Quiet, .{ .heard = props.heard, .name = 'q' }, .{ .id = .named("quiet") });
        ui.close(ui.open(spot(.named("empty"), .{})));
    }
};

test "a body that asks wasFocused or wasBlurred hears each move onto or off its elements once, and one that asks neither runs no more" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Listeners, .{ .heard = &heard }, .{});

    try page.key("tab");
    try testing.expectEqual([2]u32{ 1, 0 }, .{ heard.focused['l'], heard.blurred['l'] });
    try testing.expectEqual(1, heard.event_runs['l']);
    // From l to m, inside one view, is one event pass.
    try page.key("tab");
    try testing.expectEqual([3]u32{ 1, 1, 0 }, .{ heard.blurred['l'], heard.focused['m'], heard.blurred['m'] });
    try testing.expectEqual(2, heard.event_runs['l']);
    try page.key("tab");
    try testing.expectEqual(1, heard.blurred['m']);
    try page.key("tab");
    try testing.expectEqual(2, heard.focused['l']);
    // A press on nothing that takes the focus takes it from l.
    try page.click(.{ .id = .named("empty") });
    try testing.expectEqual(2, heard.blurred['l']);
    try testing.expectEqual(5, heard.event_runs['l']);
    try page.key("ctrl+x");
    try testing.expectEqual(5, heard.event_runs['l']);

    // The quiet view rendered once, and ran for no move of the focus.
    try testing.expectEqual(1, heard.runs['q']);
    try testing.expectEqual(0, heard.event_runs['q']);
}

test "the focus leaves an element before the click that took it away reaches the body" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Listeners, .{ .heard = &heard }, .{});
    try page.key("tab");
    try page.click(.{ .id = .index('m') });
    try testing.expectEqualStrings("bc", heard.order[0..heard.order_len]);
}

/// A view whose body asks whether the window has the keyboard's focus, and
/// a quiet view beside it.
const WindowWatcher = struct {
    pub const Props = struct { heard: *Heard };

    pub fn render(_: *WindowWatcher, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Asker, .{ .heard = props.heard }, .{ .id = .named("asker") });
        _ = ui.mount(Quiet, .{ .heard = props.heard, .name = 'q' }, .{ .id = .named("quiet") });
    }

    const Asker = struct {
        pub const Props = struct { heard: *Heard };

        pub fn render(_: *Asker, ui: *Ui, props: Asker.Props) !void {
            props.heard.runs['w'] += 1;
            props.heard.is_window_focused = ui.isWindowFocused();
            ui.close(ui.open(spot(.named("w"), .{})));
        }
    };
};

test "a body that asks isWindowFocused runs again when the window loses or takes the focus, and one that does not runs not" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(WindowWatcher, .{ .heard = &heard }, .{});
    try testing.expectEqual(true, heard.is_window_focused);

    try page.setWindowFocused(false);
    try testing.expectEqual(false, heard.is_window_focused);
    try testing.expectEqual(2, heard.runs['w']);
    // The same news again changes nothing.
    try page.setWindowFocused(false);
    try testing.expectEqual(0, page.lastFrame().frames);
    try page.setWindowFocused(true);
    try testing.expectEqual(true, heard.is_window_focused);
    try testing.expectEqual(3, heard.runs['w']);
    try testing.expectEqual(1, heard.runs['q']);
    try testing.expectEqual(0, page.lastFrame().allocations);
}

/// Fields a to h, in declaration order, with tab indices that order them d,
/// b, a, e, f, g, h, where c has an index below zero and f and g are in a
/// tab group.
const Ordered = struct {
    pub const Props = struct {};

    pub fn render(_: *Ordered, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(spot(.named("a"), .{ .focusable = true })));
        const b = ui.open(spot(.named("b"), .{ .focusable = true }));
        ui.tabIndex(b, 2);
        ui.close(b);
        const c = ui.open(spot(.named("c"), .{ .focusable = true }));
        ui.tabIndex(c, -1);
        ui.close(c);
        const d = ui.open(spot(.named("d"), .{ .focusable = true }));
        ui.tabIndex(d, 1);
        ui.close(d);
        ui.close(ui.open(spot(.named("e"), .{ .focusable = true })));
        {
            const group = ui.open(.{ .id = .named("group") });
            defer ui.close(group);
            ui.tabGroup(group);
            ui.close(ui.open(spot(.named("f"), .{ .focusable = true })));
            ui.close(ui.open(spot(.named("g"), .{ .focusable = true })));
        }
        ui.close(ui.open(spot(.named("h"), .{ .focusable = true })));
    }
};

/// The name of the field of `Ordered` that has the focus, or 0.
fn focusedField(page: *Harness.Driver) !u8 {
    inline for ("abcdefgh") |name| {
        if (try page.isFocused(.{ .id = .named(&.{name}) })) return name;
    }
    return 0;
}

test "focus_next follows the tab indices, passes over one below zero, and a tab group keeps the focus inside it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Ordered, .{}, .{});

    for ("dbaefgfg") |expected| {
        try page.key("tab");
        try testing.expectEqual(expected, try focusedField(page));
    }
    try page.key("shift+tab");
    try testing.expectEqual('f', try focusedField(page));
    try page.key("shift+tab");
    try testing.expectEqual('g', try focusedField(page));

    // From outside the group the keys go on past it.
    try page.click(.{ .id = .named("h") });
    try page.key("tab");
    try testing.expectEqual('d', try focusedField(page));
    try page.key("shift+tab");
    try testing.expectEqual('h', try focusedField(page));
    try page.key("shift+tab");
    try testing.expectEqual('g', try focusedField(page));

    // An element the keys pass over takes the focus from a press, and the
    // keys go on from where it is declared.
    try page.click(.{ .id = .named("c") });
    try testing.expectEqual('c', try focusedField(page));
    try page.key("tab");
    try testing.expectEqual('e', try focusedField(page));
    try page.click(.{ .id = .named("c") });
    try page.key("shift+tab");
    try testing.expectEqual('a', try focusedField(page));
}

/// A view whose body asks to hear of key releases on its field r, and a
/// quiet view with field q.
const Releases = struct {
    pub const Props = struct { heard: *Heard };

    pub fn render(_: *Releases, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Releaser, .{ .heard = props.heard }, .{ .id = .named("releaser") });
        _ = ui.mount(Quiet, .{ .heard = props.heard, .name = 'q' }, .{ .id = .named("quiet") });
    }

    const Releaser = struct {
        pub const Props = struct { heard: *Heard };

        pub fn render(_: *Releaser, ui: *Ui, props: Releaser.Props) !void {
            const heard = props.heard;
            if (ui.mode == .event) heard.event_runs['r'] += 1;
            const node = ui.open(spot(.named("r"), .{ .focusable = true }));
            defer ui.close(node);
            if (ui.releasedKey(node)) |keystroke| heard.released['r'] = keystroke;
            if (ui.wasKeyReleased(node, .char('x'))) heard.x_releases += 1;
        }
    };
};

test "a key's release reaches the focused element of a body that asked, and runs no body that did not" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Releases, .{ .heard = &heard }, .{});

    // The release of the Tab that moved the focus reaches the element it
    // moved to, as a browser sends its keyup.
    try page.key("tab");
    try testing.expectEqual(input.Keystroke{ .key = .tab }, heard.released['r']);
    heard.released['r'] = null;
    try page.keyDown("x");
    try testing.expectEqual(null, heard.released['r']);
    const pressed = heard.event_runs['r'];
    try page.keyUp("x");
    try testing.expectEqual(input.Keystroke{ .key = .char('x') }, heard.released['r']);
    try testing.expectEqual(1, heard.x_releases);
    try testing.expectEqual(pressed + 1, heard.event_runs['r']);
    try page.keyDown("shift+y");
    try page.keyUp("shift+y");
    try testing.expectEqual(input.Keystroke{ .key = .char('y'), .mods = .{ .shift = true } }, heard.released['r']);
    try testing.expectEqual(1, heard.x_releases);
    try page.setModifiers(.{});

    // On the quiet view's field, a press runs its body and a release not.
    try page.key("tab");
    try page.keyDown("x");
    try testing.expectEqual(1, heard.event_runs['q']);
    try page.keyUp("x");
    try testing.expectEqual(1, heard.event_runs['q']);
    try testing.expectEqual(0, page.lastFrame().frames);
}

/// A view whose body asks which modifiers are held, and one with a spot
/// whose click it reads with the pointer, and a quiet view.
const Modded = struct {
    pub const Props = struct { heard: *Heard };

    pub fn render(_: *Modded, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Asker, .{ .heard = props.heard }, .{ .id = .named("asker") });
        _ = ui.mount(Quiet, .{ .heard = props.heard, .name = 'q' }, .{ .id = .named("quiet") });
        const target = ui.open(spot(.named("spot"), .{ .clickable = true }));
        defer ui.close(target);
        if (ui.clicked(target)) |click| {
            props.heard.click = click;
            props.heard.pointer = ui.pointer();
        }
    }

    const Asker = struct {
        pub const Props = struct { heard: *Heard };

        pub fn render(_: *Asker, ui: *Ui, props: Asker.Props) !void {
            props.heard.runs['m'] += 1;
            props.heard.mods = ui.modifiers();
            ui.close(ui.open(spot(.named("m"), .{})));
        }
    };
};

test "a body that asks which modifiers are held runs again when they change, and one that does not runs not" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Modded, .{ .heard = &heard }, .{});

    try page.setModifiers(.{ .ctrl = true });
    try testing.expectEqual(input.Mods{ .ctrl = true }, heard.mods);
    try testing.expectEqual(2, heard.runs['m']);
    try page.setModifiers(.{ .ctrl = true });
    try testing.expectEqual(0, page.lastFrame().frames);
    try page.setModifiers(.{});
    try testing.expectEqual(3, heard.runs['m']);
    // A key with a modifier holds it from its press to its release.
    try page.key("alt+z");
    try testing.expectEqual(input.Mods{}, heard.mods);
    try testing.expectEqual(4, heard.runs['m']);
    try testing.expectEqual(1, heard.runs['q']);
}

test "a click carries the modifiers held, and the pointer says where it is" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Modded, .{ .heard = &heard }, .{});

    try page.setModifiers(.{ .shift = true });
    try page.click(.{ .id = .named("spot") });
    const at = (try page.find(.{ .id = .named("spot") })).center();
    try testing.expectEqual(input.Mods{ .shift = true }, heard.click.?.mods);
    try testing.expectEqual(Pointer.Status{ .position = at, .mods = .{ .shift = true } }, heard.pointer.?);
    try page.setModifiers(.{});
    try page.click(.{ .id = .named("spot") });
    try testing.expectEqual(input.Mods{}, heard.click.?.mods);
}

test "the harness gives the focus to an element as a tool does, and fails for one that does not take it" {
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Listeners, .{ .heard = &heard }, .{});
    try page.focus(.{ .id = .index('m') });
    try testing.expectEqual(1, heard.focused['m']);
    try testing.expectError(error.NotFocusable, page.focus(.{ .id = .named("empty") }));
    try testing.expect(try page.isFocused(.{ .id = .index('m') }));
}

/// A focusable sticky header and ten focusable rows in a list 40 high.
const StickyHeader = struct {
    pub const Props = struct {};

    pub fn render(_: *StickyHeader, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .id = .named("list"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .scroll = .vertical });
        defer ui.close(list);
        ui.close(ui.open(spot(.named("first"), .{ .focusable = true })));
        ui.close(ui.open(spot(.named("head"), .{ .focusable = true, .position = .sticky, .inset = @as(*const Inset, &.{ .top = .{ .fixed = 0 } }) })));
        for (0..10) |i| ui.close(ui.open(spot(.index(i), .{ .focusable = true })));
    }
};

test "focusing a sticky element that its inset holds in view scrolls nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(StickyHeader, .{}, .{});
    try page.scroll(.{ .id = .named("list") }, .{ .y = 100 });
    const scrolled = try page.scrollOffset(.{ .id = .named("list") });
    try page.focus(.{ .id = .named("head") });
    try testing.expectEqual(scrolled, try page.scrollOffset(.{ .id = .named("list") }));
    // A row above the scrollport still scrolls into view.
    try page.focus(.{ .id = .index(0) });
    try testing.expect((try page.scrollOffset(.{ .id = .named("list") })).y < scrolled.y);
}

/// A button that gives a field the focus from code, and the field, which a
/// sheet's class names and which says to a screen reader what it is.
const Described = struct {
    pub const Props = struct {};

    pub fn render(_: *Described, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        const button = ui.open(spot(.named("to_field"), .{ .clickable = true }));
        ui.close(button);
        const target = ui.open(spot(.named("field"), .{ .focusable = true, .classes = @as([]const Tape.Class, &.{.named("field")}) }));
        ui.describe(target, .{ .role = .button, .name = "Field" });
        ui.close(target);
        if (ui.wasClicked(button)) ui.focus(target);
    }
};

test "a focus moved from code shows in a sheet's :focus and in what a screen reader reads" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Described, .{}, .{ .size = .{ .w = 100, .h = 100 }, .sheet = ".field:focus { background-color: #ff0000 }" });
    try page.enableAccessibility();
    try page.click(.{ .id = .named("to_field") });
    const records = try page.records(testing.allocator);
    defer testing.allocator.free(records);
    var is_red = false;
    for (records) |record| is_red = is_red or std.meta.eql(record.color, Color.rgb(0xff0000));
    try testing.expect(is_red);
    try page.expectAccessible(
        \\window '' [active] at 0,0 100x100
        \\  button 'Field' [focusable,focused] at 0,20 40x20 actions=focus
        \\
    );
}
