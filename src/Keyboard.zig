//! The keyboard as a window sees it: how a key press reaches an action or
//! the focused element, the chord a press may be part of, the bodies that
//! watch every keystroke, what the keyboard's layout types, and the pointer
//! that hides while the user types.
//!
//! A key press goes through `input.resolve` with the window's keymap and
//! the key contexts on the focus path, outermost first. A binding that
//! takes the keystrokes runs its action: zui handles `focus_next`,
//! `focus_prev` and `dismiss` itself, `activate` on a focused clickable
//! element is a click, and any other action runs an event pass on the way
//! to the focused element's view, or to the root when nothing is focused,
//! where `Ui.wasAction` and `Ui.action` report it. A key that no binding
//! takes runs an event pass for the focused element alone, and the text it
//! types follows it there. A press that no key of this layout makes is
//! tried again as the key the US layout has in its place, as
//! input/Layout.zig says.
//!
//! A press that a longer binding could still take waits: it reaches no body
//! and runs no app code, and a timer of the window's, one second unless the
//! app sets another, wakes the loop once for it. The next press goes on
//! with the chord. When the chord breaks off, or the timer fires, the
//! longest start of it that a binding takes runs, and what is left goes on
//! as typed, each key with the text it typed, as gpui replays pending
//! input. A chord whose focus moved is dropped.
//!
//! A body that asks `Ui.interceptedKeystroke` sees each keystroke before
//! the keymap does and may stop it with `Ui.stopKeystroke`, and one that
//! asks `Ui.observedKeystroke` sees each one once the keymap is done with
//! it, with the action it ran, as gpui's `intercept_keystrokes` and
//! `observe_keystrokes` do. Each runs in an event pass of its own, and a
//! body that stops asking stops being run.
//!
//! A body starts an action from code with `Ui.dispatchAction`, which waits
//! here until the event pass under way ends and then runs as a binding's
//! action runs, as gpui's `Window::dispatch_action` defers one.
//!
//! While a modal dialog shows, the keys stay inside it, as an HTML page's
//! do around a modal dialog: the focus path ends at the dialog, so that the
//! bindings of the contexts around it do not apply, a binding that applies
//! everywhere applies only when it names one of zui's own actions that
//! work inside the dialog, and no body that watches every keystroke sees
//! one.
//!
//! The state is a struct of unmanaged lists with `deinit(gpa)`, as
//! std/zig/Ast.zig keeps its lists and TextInput.zig keeps the window's
//! text, and the functions that change it take the window, as those of
//! Pointer.zig do.

const Keyboard = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const event_pass = @import("event_pass.zig");
const focus = @import("focus.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Layer = @import("overlay/Layer.zig");
const Pointer = @import("Pointer.zig");
const scroll = @import("scroll.zig");
const selection = @import("selection.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Ref = Pointer.Ref;
const Text = input.Event.Text;

/// The keystrokes of a chord typed so far, which wait for the next, each
/// with the text it typed.
waiting: [input.max_keystrokes - 1]Typed = undefined,
waiting_len: u8 = 0,
/// The element that had the focus when the chord started.
waiting_focus: ?Ref = null,
/// When the waiting keystrokes go on, on the window's clock.
deadline: ?Io.Timestamp align(8) = null,
/// How long a chord waits for its next keystroke.
timeout: Io.Duration align(8) = default_timeout,
/// What the last key press came to, which says where the text it typed
/// goes.
press: Press = .none,
/// The data of the action that the event pass under way delivers.
data: []const u8 = &.{},
/// The actions the window knows, which a command palette lists.
known: []const input.Known = &input.actions.known,
/// The key contexts of more than one name or value that bodies declared,
/// by id.
contexts: input.Context.Map = .empty,
/// The key contexts on the focus path, outermost first, as they stood when
/// the tapes were last whole: at the last key press, or as the last frame
/// began to run bodies.
path: std.ArrayList(Tape.Id) = .empty,
/// Whether the focused element took clicks then.
is_focus_clickable: bool = false,
/// The actions that each view's body asked about, with the view's
/// `renders` when it last asked.
asked: std.hash_map.Auto(Asked, u32) = .empty,
/// The size of `asked` at which the next sweep forgets the views that are
/// gone.
asked_limit: u32 = 64,
/// The views whose bodies asked what the focus can do, with `isAvailable`
/// or `shortcutOf`, as they rendered, each with its `renders` then. A move
/// of the focus runs them again.
focus_askers: std.ArrayList(Asker) = .empty,
/// The views whose bodies watch every keystroke.
watchers: std.ArrayList(Watcher) = .empty,
/// The views that a watch runs, kept for their memory.
targets: std.ArrayList(u32) = .empty,
/// A body stopped the keystroke that the event pass under way shows.
is_stopped: bool = false,
/// The keyboard's layout as the platform last reported it, which points
/// into the two lists after it.
layout: input.Layout = .empty,
layout_name: std.ArrayList(u8) = .empty,
layout_keycaps: std.ArrayList(input.Layout.Keycap) = .empty,
/// Typing into a text field hid the pointer, which shows again when it
/// moves.
is_pointer_hidden: bool = false,
/// Whether the window shows where the focus is, as the heuristics of
/// Selectors 4 for `:focus-visible` decide it from how the user last acted
/// (§9.4): a keystroke turns it on, a press of the pointer that moves the
/// focus turns it off, and a move that neither made, by a body or by the
/// top layer, leaves it as it is. It is on before any input, as WebKit
/// shows a focus that a page's script gives before any. src/focus.zig sets
/// and clears it, as std/Progress.zig sets and clears `need_clear`, and
/// src/css/match/Input.zig reads it.
is_focus_shown: bool = true,
/// The actions that bodies started with `Ui.dispatchAction` and that have
/// not run, in the order they were started, each with its own copy of its
/// data.
dispatched: std.ArrayList(Dispatched) = .empty,
/// Whether `runDispatched` is running them, which leaves the actions that
/// their passes start to its loop.
is_dispatching: bool = false,

pub const default_timeout: Io.Duration = .fromSeconds(1);

/// What a key press came to.
pub const Press = enum {
    /// No key was pressed since the last event.
    none,
    /// It went on to the focused element, and so does its text.
    passed,
    /// A binding took it, and its text did its work.
    took,
    /// It waits in a chord, and its text waits with it.
    waiting,
};

const Typed = struct {
    keystroke: input.Keystroke,
    text: ?Text = null,
};

const Asked = struct { view: Tape.Key, action: input.Action };

/// An action that a body started from code, and its data.
const Dispatched = struct { action: input.Action, data: []const u8 };

const Asker = struct { view: Tape.Key, renders: u32 };

const Watcher = struct {
    view: Tape.Key,
    /// The stages its body watches.
    stages: Stages,
    /// The stages its body asked about in the event pass under way.
    asked: Stages = .{},
};

const Stages = bitpack struct(u8) {
    before: bool = false,
    after: bool = false,
    _: u6 = 0,

    fn of(stage: input.Watched.Stage) Stages {
        return switch (stage) {
            .before => .{ .before = true },
            .after => .{ .after = true },
        };
    }

    fn has(stages: Stages, stage: input.Watched.Stage) bool {
        return (@backingInt(stages) & @backingInt(of(stage))) != 0;
    }
};

pub fn deinit(keyboard: *Keyboard, gpa: Allocator) void {
    keyboard.contexts.deinit(gpa);
    keyboard.path.deinit(gpa);
    keyboard.asked.deinit(gpa);
    keyboard.focus_askers.deinit(gpa);
    keyboard.watchers.deinit(gpa);
    keyboard.targets.deinit(gpa);
    keyboard.layout_name.deinit(gpa);
    keyboard.layout_keycaps.deinit(gpa);
    for (keyboard.dispatched.items) |dispatched| gpa.free(dispatched.data);
    keyboard.dispatched.deinit(gpa);
    keyboard.* = undefined;
}

/// What the last key press came to, which only the event right after it
/// reads: a platform reports the text a press types right after the press.
pub fn takePress(keyboard: *Keyboard) Press {
    defer keyboard.press = .none;
    return keyboard.press;
}

/// A key went down, or repeats.
pub fn keyDown(core: *Core, keystroke: input.Keystroke, is_repeat: bool) Allocator.Error!void {
    focus.setModifiers(core, keystroke.mods);
    const keyboard = &core.keyboard;
    // Tested here and done out of line, as std/Io/Writer.zig's `writeByte`
    // tests its buffer and drains it only when it is full.
    if (!keyboard.is_focus_shown and isInteraction(keystroke)) focus.showFocus(core);
    keyboard.press = .passed;
    if (keyboard.waiting_len != 0) {
        if (!std.meta.eql(keyboard.waiting_focus, core.focused)) {
            keyboard.dropWaiting();
        } else if (keystroke.key == input.Key.unidentified or is_repeat) {
            // A modifier on its way to the next keystroke, or a key held
            // down, keeps the chord waiting.
            keyboard.press = .took;
            return;
        }
    }
    // A modifier on its way to a keystroke is no keystroke to watch, as
    // gpui reports it as a change of the modifiers.
    const is_watched = keystroke.key != input.Key.unidentified;
    if (is_watched and try show(core, .{ .keystroke = keystroke, .stage = .before })) {
        keyboard.press = .took;
        return focus.settle(core);
    }
    var typed: [input.max_keystrokes]Typed = undefined;
    const count = keyboard.waiting_len + 1;
    @memcpy(typed[0 .. count - 1], keyboard.waiting[0..keyboard.waiting_len]);
    typed[count - 1] = .{ .keystroke = .{ .key = keystroke.key, .mods = keystroke.mods.withoutLocks() } };
    keyboard.dropWaiting();
    try take(core, typed[0..count], true);
    try focus.settle(core);
}

/// Whether `keystroke` is one by which the user interacts with the window,
/// which shows where the focus is: a key that is no modifier, held with no
/// modifier but Shift and the locks. WebKit leaves out a modifier alone and
/// a key held with Ctrl, Alt or Super in the same way.
fn isInteraction(keystroke: input.Keystroke) bool {
    const mods = keystroke.mods;
    return keystroke.key != input.Key.unidentified and !mods.ctrl and !mods.alt and !mods.super;
}

/// Text that a key committed, which follows the key it came with: to the
/// focused element, into the chord the key waits in, or nowhere when a
/// binding took the key.
pub fn commitText(core: *Core, text: Text, press: Press) Allocator.Error!void {
    const keyboard = &core.keyboard;
    switch (press) {
        .took => {},
        .waiting => keyboard.waiting[keyboard.waiting_len - 1].text = text,
        .none, .passed => {
            try focus.commitText(core, text);
            noteTyping(core);
        },
    }
}

/// Hides the pointer when the focused element takes text, as GTK hides it
/// while its user types.
pub fn noteTyping(core: *Core) void {
    if (core.text_input.textInput() != null) core.keyboard.is_pointer_hidden = true;
}

/// When the waiting keystrokes of a chord go on, or null.
pub fn nextDeadline(keyboard: *const Keyboard) ?Io.Timestamp {
    return keyboard.deadline;
}

/// Sends the waiting keystrokes of a chord on when their time has come by
/// `now`: the longest start of them that a binding takes runs, and the rest
/// go on as typed.
pub fn runDue(core: *Core, now: Io.Timestamp) Allocator.Error!void {
    const keyboard = &core.keyboard;
    const deadline = keyboard.deadline orelse return;
    if (now.nanoseconds < deadline.nanoseconds) return;
    var typed: [input.max_keystrokes]Typed = undefined;
    const count = keyboard.waiting_len;
    @memcpy(typed[0..count], keyboard.waiting[0..count]);
    const was_focused = keyboard.waiting_focus;
    keyboard.dropWaiting();
    if (!std.meta.eql(was_focused, core.focused)) return;
    try take(core, typed[0..count], false);
    try focus.settle(core);
}

/// Forgets the keystrokes of a chord that wait, which then go nowhere.
pub fn dropWaiting(keyboard: *Keyboard) void {
    keyboard.waiting_len = 0;
    keyboard.waiting_focus = null;
    keyboard.deadline = null;
}

/// Takes keystrokes pressed one after another: what a binding takes runs
/// its action, what none takes goes on as typed, and, when `may_wait`
/// holds, what a longer binding could still take waits. The text of the
/// last keystroke has yet to come when `may_wait` holds, and `press` says
/// where it goes.
fn take(core: *Core, all: []Typed, may_wait: bool) Allocator.Error!void {
    var rest = all;
    while (rest.len != 0) {
        var keystrokes: [input.max_keystrokes]input.Keystroke = undefined;
        for (rest, keystrokes[0..rest.len]) |typed, *keystroke| keystroke.* = typed.keystroke;
        const path = try focusPath(core);
        const resolution = resolveHere(core, keystrokes[0..rest.len], path);
        rest[rest.len - 1].keystroke = keystrokes[rest.len - 1];
        if (may_wait and resolution.is_pending) return wait(core, rest);
        if (resolution.binding) |binding| {
            if (may_wait) core.keyboard.press = .took;
            return perform(core, binding, rest[rest.len - 1].keystroke);
        }
        if (rest.len == 1) return sendOn(core, rest[0]);
        // The keystrokes break off: the longest start of them that a
        // binding takes runs, else the first goes on as typed.
        var count = rest.len - 1;
        while (count != 0) : (count -= 1) {
            const start = resolveIn(core, keystrokes[0..count], path);
            const binding = start.binding orelse continue;
            try perform(core, binding, rest[count - 1].keystroke);
            break;
        } else {
            try sendOn(core, rest[0]);
            count = 1;
        }
        rest = rest[count..];
    }
}

/// `input.resolve` over the window's keymap, which tries a last keystroke
/// that no key of this layout makes as the key the US layout has in its
/// place, and leaves that key in `keystrokes` when it is what resolves.
fn resolveHere(core: *Core, keystrokes: []input.Keystroke, path: input.predicate.Path) input.Resolution {
    const resolution = resolveIn(core, keystrokes, path);
    if (resolution.binding != null or resolution.is_pending) return resolution;
    const last = &keystrokes[keystrokes.len - 1];
    const key = core.keyboard.layout.standsFor(last.key) orelse return resolution;
    const pressed = last.key;
    last.key = key;
    const instead = resolveIn(core, keystrokes, path);
    if (instead.binding == null and !instead.is_pending) last.key = pressed;
    return instead;
}

/// `input.resolve` over the window's keymap, where, while a modal dialog
/// shows, a binding that applies everywhere takes no key unless it names
/// one of zui's own actions that work inside the dialog.
fn resolveIn(core: *Core, keystrokes: []const input.Keystroke, path: input.predicate.Path) input.Resolution {
    var resolution = input.resolve(core.keymap, keystrokes, path);
    const binding = resolution.binding orelse return resolution;
    if (core.overlays.open.items.len == 0 or Layer.modalOf(core) == null) return resolution;
    if (binding.levelIn(path) != 0) return resolution;
    switch (binding.action) {
        input.actions.focus_next, input.actions.focus_prev, input.actions.activate, input.actions.dismiss, input.actions.copy => {},
        else => resolution.binding = null,
    }
    return resolution;
}

fn wait(core: *Core, typed: []const Typed) void {
    const keyboard = &core.keyboard;
    @memcpy(keyboard.waiting[0..typed.len], typed);
    keyboard.waiting_len = @intCast(typed.len);
    keyboard.waiting_focus = core.focused;
    keyboard.deadline = core.now.addDuration(keyboard.timeout);
    keyboard.press = .waiting;
}

/// Runs the action of `binding`, which `keystroke` completed.
fn perform(core: *Core, binding: *const input.Binding, keystroke: input.Keystroke) Allocator.Error!void {
    try runAction(core, binding.action, binding.data);
    _ = try show(core, .{ .keystroke = keystroke, .stage = .after, .action = binding.action });
}

/// Runs `action`, whose data is `data`, as a binding of it runs: zui's own
/// actions do what they do, and any other runs an event pass on the way to
/// the focused element's view, or to the root when nothing has the focus.
fn runAction(core: *Core, action: input.Action, data: []const u8) Allocator.Error!void {
    const focused: ?hit.Hit = if (core.focused) |ref| Pointer.locate(core, ref) else null;
    const is_done = switch (action) {
        input.actions.focus_next => done: {
            focus.move(core, .next);
            break :done true;
        },
        input.actions.focus_prev => done: {
            focus.move(core, .prev);
            break :done true;
        },
        input.actions.dismiss => try Layer.dismissFocused(core, focused),
        // A text field that has the focus copies its own selection.
        input.actions.copy => (if (core.focused) |ref| !core.text_fields.states.contains(ref.element) else true) and selection.copy(core),
        input.actions.activate => done: {
            const at = focused orelse break :done false;
            const target = core.views.items(.tape)[at.view].targets.items[at.target];
            if (!target.flags.clickable) break :done false;
            try event_pass.run(core, at.view, .{ .click = core.focused.?.element });
            break :done true;
        },
        // A page key with nothing to scroll does nothing, as in a browser.
        input.actions.scroll_page_up, input.actions.scroll_page_down => done: {
            _ = scroll.pageFocused(core, if (action == input.actions.scroll_page_up) .up else .down);
            break :done true;
        },
        else => false,
    };
    if (is_done) return;
    const keyboard = &core.keyboard;
    keyboard.data = data;
    defer keyboard.data = &.{};
    try event_pass.run(core, if (focused) |at| at.view else Core.root, .{ .action = action });
}

/// Keeps `action`, with a copy of `data`, to run once the event pass under
/// way ends. `Ui.dispatchAction` calls this.
pub fn dispatch(core: *Core, action: input.Action, data: []const u8) Allocator.Error!void {
    const gpa = core.gpa;
    const keyboard = &core.keyboard;
    try keyboard.dispatched.ensureUnusedCapacity(gpa, 1);
    keyboard.dispatched.appendAssumeCapacity(.{ .action = action, .data = try gpa.dupe(u8, data) });
}

/// Runs the actions that bodies started from code, in the order they were
/// started, each as `runAction` runs a binding's, and those that their
/// passes start after them. src/event_pass.zig calls this after a pass
/// that started one.
pub fn runDispatched(core: *Core) Allocator.Error!void {
    const keyboard = &core.keyboard;
    if (keyboard.is_dispatching) return;
    keyboard.is_dispatching = true;
    defer keyboard.is_dispatching = false;
    const gpa = core.gpa;
    while (keyboard.dispatched.items.len != 0) {
        const dispatched = keyboard.dispatched.orderedRemove(0);
        defer gpa.free(dispatched.data);
        try runAction(core, dispatched.action, dispatched.data);
    }
}

/// Sends a keystroke that no binding takes on to the focused element, with
/// the text it typed.
fn sendOn(core: *Core, typed: Typed) Allocator.Error!void {
    if (core.focused) |ref| if (Pointer.locate(core, ref)) |at| {
        try event_pass.run(core, at.view, .{ .key = .{ .target = ref.element, .keystroke = typed.keystroke } });
        if (typed.text) |text| {
            try focus.commitText(core, text);
            noteTyping(core);
        }
    };
    if (typed.keystroke.key != input.Key.unidentified) _ = try show(core, .{ .keystroke = typed.keystroke, .stage = .after });
}

/// The key contexts on the way out from the focused element, outermost
/// first. It reads the tapes, which only a body under way leaves half
/// built.
fn focusPath(core: *Core) Allocator.Error!input.predicate.Path {
    const keyboard = &core.keyboard;
    keyboard.path.clearRetainingCapacity();
    keyboard.is_focus_clickable = false;
    if (core.focused) |ref| if (Pointer.locate(core, ref)) |at| {
        const tapes = core.views.items(.tape);
        keyboard.is_focus_clickable = tapes[at.view].targets.items[at.target].flags.clickable;
        // The path of a focus inside a modal dialog ends at the dialog.
        const modal = if (core.overlays.open.items.len != 0) Layer.modalOf(core) else null;
        var ancestors: hit.Ancestors = .init(core, at);
        while (ancestors.next()) |around| {
            const context = tapes[around.view].targets.items[around.target].key_context;
            if (context != .none) try keyboard.path.append(core.gpa, context);
            if (modal) |entry| if (around.view == entry.view and hit.keyOf(core, around) == entry.key) break;
        }
        std.mem.reverse(Tape.Id, keyboard.path.items);
    };
    return keyboard.lastPath();
}

/// The focus path as `focusPath` last found it.
fn lastPath(keyboard: *const Keyboard) input.predicate.Path {
    return .{ .ids = keyboard.path.items, .sets = &keyboard.contexts };
}

/// Finds the focus path before a frame runs bodies, for the queries of the
/// bodies, as gpui answers them from the frame it rendered last. A window
/// with nothing focused, before and now, has nothing to find.
pub fn notePath(core: *Core) Allocator.Error!void {
    if (core.focused == null and core.keyboard.path.items.len == 0) return;
    _ = try focusPath(core);
}

/// Shows `watched` to the bodies that watch its stage, each on its path in
/// one event pass, and returns whether one stopped it. A body that does not
/// ask again stops watching that stage.
fn show(core: *Core, watched: input.Watched) Allocator.Error!bool {
    const keyboard = &core.keyboard;
    if (keyboard.watchers.items.len == 0) return false;
    // The keys typed into a modal dialog are the dialog's.
    if (core.overlays.open.items.len != 0 and Layer.modalOf(core) != null) return false;
    keyboard.targets.clearRetainingCapacity();
    for (keyboard.watchers.items) |*watcher| {
        watcher.asked = .{};
        if (!watcher.stages.has(watched.stage)) continue;
        const index = core.by_key.get(watcher.view) orelse continue;
        try keyboard.targets.append(core.gpa, index);
    }
    keyboard.is_stopped = false;
    if (keyboard.targets.items.len != 0) {
        try event_pass.runPaths(core, keyboard.targets.items, .{ .keystroke = watched });
    }
    const stage: Stages = .of(watched.stage);
    var i: usize = 0;
    while (i < keyboard.watchers.items.len) {
        const watcher = &keyboard.watchers.items[i];
        if (!watcher.asked.has(watched.stage)) watcher.stages = @fromBackingInt(@backingInt(watcher.stages) & ~@backingInt(stage));
        if (@backingInt(watcher.stages) == 0 or !core.by_key.contains(watcher.view)) {
            _ = keyboard.watchers.swapRemove(i);
        } else i += 1;
    }
    return keyboard.is_stopped;
}

/// Notes that the body of view `index` watches the keystrokes of `stage`:
/// to render, so that the next keystroke runs it, and in an event pass, so
/// that it goes on watching.
pub fn watch(core: *Core, index: u32, stage: input.Watched.Stage, is_render: bool) Allocator.Error!void {
    const keyboard = &core.keyboard;
    const view = core.views.items(.key)[index];
    const watcher = for (keyboard.watchers.items) |*watcher| {
        if (watcher.view == view) break watcher;
    } else found: {
        if (!is_render) return;
        try keyboard.watchers.append(core.gpa, .{ .view = view, .stages = .{} });
        break :found &keyboard.watchers.items[keyboard.watchers.items.len - 1];
    };
    const stages: Stages = .of(stage);
    if (is_render) watcher.stages = @fromBackingInt(@backingInt(watcher.stages) | @backingInt(stages));
    watcher.asked = @fromBackingInt(@backingInt(watcher.asked) | @backingInt(stages));
}

/// Notes that the body of view `index` asked about `action` as it rendered,
/// which makes the action available while the focus is in that view or
/// below it.
pub fn noteAsked(core: *Core, index: u32, action: input.Action) Allocator.Error!void {
    const keyboard = &core.keyboard;
    const views = core.views.slice();
    const entry = try keyboard.asked.getOrPut(core.gpa, .{ .view = views.items(.key)[index], .action = action });
    entry.value_ptr.* = views.items(.renders)[index];
    if (keyboard.asked.count() < keyboard.asked_limit) return;
    // Forget the views that are gone, at a size that doubles, so that the
    // sweeps cost in proportion to what was noted.
    var entries = keyboard.asked.iterator();
    while (entries.next()) |each| {
        if (!core.by_key.contains(each.key_ptr.view)) keyboard.asked.removeByPtr(each.key_ptr);
    }
    keyboard.asked_limit = @max(64, 2 * keyboard.asked.count());
}

/// Notes that the body of view `index` asked what the focus can do as it
/// rendered, so that a move of the focus runs it again.
pub fn noteFocusAsked(core: *Core, index: u32) Allocator.Error!void {
    const views = core.views.slice();
    const view = views.items(.key)[index];
    const renders = views.items(.renders)[index];
    for (core.keyboard.focus_askers.items) |*asker| {
        if (asker.view == view) {
            asker.renders = renders;
            return;
        }
    }
    try core.keyboard.focus_askers.append(core.gpa, .{ .view = view, .renders = renders });
}

/// Runs again the bodies that asked what the focus can do as they last
/// rendered, since the focus moved, and forgets the views that are gone and
/// those whose last render did not ask.
pub fn wakeFocusAskers(core: *Core) void {
    const askers = &core.keyboard.focus_askers;
    if (askers.items.len == 0) return;
    const renders = core.views.items(.renders);
    var i: usize = 0;
    while (i < askers.items.len) {
        const asker = askers.items[i];
        const index = core.by_key.get(asker.view) orelse {
            _ = askers.swapRemove(i);
            continue;
        };
        if (renders[index] != asker.renders) {
            _ = askers.swapRemove(i);
            continue;
        }
        core.invalidate(index);
        i += 1;
    }
}

/// Whether `action` does something from the focus now: zui handles it, a
/// binding of it applies in a key context on the focus path, or a body on
/// the way from the root to the focused element's view asked about it in
/// its last render. A body that asks as it renders, `is_render`, reads the
/// focus path as the frame began, since its own tape is half built.
pub fn isAvailable(core: *Core, action: input.Action, is_render: bool) Allocator.Error!bool {
    const keyboard = &core.keyboard;
    const path = if (is_render) keyboard.lastPath() else try focusPath(core);
    switch (action) {
        input.actions.focus_next, input.actions.focus_prev => return true,
        input.actions.dismiss => if (core.overlays.open.items.len != 0) return true,
        input.actions.activate => if (keyboard.is_focus_clickable) return true,
        else => {},
    }
    for (core.keymap) |*binding| {
        if (binding.action != action) continue;
        const level = binding.levelIn(path) orelse continue;
        if (level != 0) return true;
    }
    const views = core.views.slice();
    var index: u32 = if (core.focused) |ref| core.by_key.get(ref.view) orelse Core.root else Core.root;
    while (true) : (index = views.items(.parent)[index]) {
        if (keyboard.asked.get(.{ .view = views.items(.key)[index], .action = action })) |renders| {
            if (renders == views.items(.renders)[index]) return true;
        }
        if (index == Core.root) return false;
    }
}

/// The binding that sends `action` from the focus now, and the layout to
/// show its keys on: of the bindings of the action that apply, the one of
/// the deepest level, and of those the latest, when no other binding takes
/// its keystrokes from it. `is_render` is as `isAvailable` has it.
pub fn shortcutOf(core: *Core, action: input.Action, is_render: bool) Allocator.Error!?input.Shortcut {
    const path = if (is_render) core.keyboard.lastPath() else try focusPath(core);
    var best: ?*const input.Binding = null;
    var best_level: u32 = 0;
    for (core.keymap) |*binding| {
        if (binding.action != action) continue;
        const level = binding.levelIn(path) orelse continue;
        if (best == null or level >= best_level) {
            best = binding;
            best_level = level;
        }
    }
    const found = best orelse return null;
    var keystrokes: [input.max_keystrokes]input.Keystroke = undefined;
    for (keystrokes[0..found.len()], 0..) |*keystroke, i| keystroke.* = found.at(i);
    const resolution = input.resolve(core.keymap, keystrokes[0..found.len()], path);
    if (resolution.binding != found or resolution.is_pending) return null;
    return .{ .binding = found, .layout = &core.keyboard.layout };
}

/// Keeps a context of more than one name or value, by the id it returns.
pub fn declareContext(core: *Core, context: input.Context) Allocator.Error!Tape.Id {
    const id = context.id();
    if (context.len > 1) {
        const entry = try core.keyboard.contexts.getOrPut(core.gpa, id);
        if (!entry.found_existing) entry.value_ptr.* = context;
    }
    return id;
}

/// Keeps a copy of the keyboard's layout, and runs the bodies that asked
/// about the window's state when it changed, so that the text of their
/// shortcuts follows it.
pub fn setLayout(core: *Core, layout: input.Layout) Allocator.Error!void {
    const keyboard = &core.keyboard;
    if (keyboard.layout.eql(&layout)) return;
    keyboard.layout = .empty;
    keyboard.layout_name.clearRetainingCapacity();
    keyboard.layout_keycaps.clearRetainingCapacity();
    try keyboard.layout_name.appendSlice(core.gpa, layout.name);
    try keyboard.layout_keycaps.appendSlice(core.gpa, layout.keycaps);
    keyboard.layout = .{ .name = keyboard.layout_name.items, .keycaps = keyboard.layout_keycaps.items };
    focus.wakeEvery(core, .{ .window = true });
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");
const edit = @import("edit.zig");

const comment: input.Action = .named("test.comment");
const duplicate: input.Action = .named("test.duplicate");
const rename: input.Action = .named("test.rename");

const GoToLine = struct {
    pub const action_name = "test.go_to_line";
    line: u32 = 1,
};

const test_keymap = input.default_keymap ++ input.keymap(.{
    .{ "ctrl+k ctrl+c", comment },
    .{ "g g", GoToLine },
    .{ "ctrl+g", GoToLine{ .line = 12 } },
    .{ "ctrl+d", duplicate, "panel" },
    .{ "ctrl+[", rename },
});

/// What the bodies of these tests saw.
const Log = struct {
    runs: u32 = 0,
    panel_runs: u32 = 0,
    comments: u32 = 0,
    renames: u32 = 0,
    line: ?u32 = null,
    /// The last key that reached field a or b.
    key: ?input.Key = null,
    text: Bounded = .{},
    /// Whether the root's body watches keystrokes, and the key it stops.
    is_watching: bool = false,
    stops: ?input.Key = null,
    intercepted: u32 = 0,
    observed: [8]input.Watched = undefined,
    observed_len: usize = 0,
    /// Whether the root's body shows the shortcut of `rename`, which runs
    /// it again when the modifiers change, as `Ui.shortcut` says.
    asks_shortcut: bool = false,
    shortcut: Bounded = .{},
    /// Whether the root's body asks if `duplicate` is available, and what
    /// it heard.
    asks_available: bool = false,
    is_duplicate_available: ?bool = null,
};

const Bounded = struct {
    buffer: [32]u8 = undefined,
    len: usize = 0,

    fn slice(bounded: *const Bounded) []const u8 {
        return bounded.buffer[0..bounded.len];
    }

    fn append(bounded: *Bounded, text: []const u8) void {
        @memcpy(bounded.buffer[bounded.len..][0..text.len], text);
        bounded.len += text.len;
    }
};

/// A focusable, clickable box that notes the keys and the text it is sent.
fn box(ui: *Ui, log: *Log, id: Tape.Id) void {
    const node = ui.open(.{ .id = id, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .focusable = true, .clickable = true });
    defer ui.close(node);
    if (ui.pressedKey(node)) |keystroke| log.key = keystroke.key;
    if (ui.typedText(node)) |text| log.text.append(text);
}

/// Box a, and a view in the key context "panel" that holds box b.
const Page = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const log = props.log;
        log.runs += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        box(ui, log, .named("a"));
        _ = ui.mount(Panel, .{ .log = log }, .{ .id = .named("panel"), .key_context = .named("panel") });
        if (ui.wasAction(comment)) log.comments += 1;
        if (ui.actionData(GoToLine)) |go| log.line = go.line;
        if (log.is_watching) {
            if (ui.interceptedKeystroke()) |keystroke| {
                log.intercepted += 1;
                if (keystroke.key == log.stops) ui.stopKeystroke();
            }
            if (ui.observedKeystroke()) |watched| {
                log.observed[log.observed_len] = watched;
                log.observed_len += 1;
            }
        }
        if (log.asks_shortcut) if (ui.shortcut(rename)) |found| {
            log.shortcut.len = (std.mem.print(&log.shortcut.buffer, "{f}", .{found}) catch unreachable).len;
        };
        if (log.asks_available) log.is_duplicate_available = ui.isActionAvailable(duplicate);
    }

    const Panel = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Panel, ui: *Ui, props: Panel.Props) !void {
            props.log.panel_runs += 1;
            box(ui, props.log, .named("b"));
            if (ui.wasAction(rename)) props.log.renames += 1;
        }
    };
};

const box_a: Harness.Target = .{ .id = .named("a") };
const box_b: Harness.Target = .{ .id = .named("b") };

fn openPage(harness: *Harness, log: *Log, options: Core.Options) !*Harness.Driver {
    var with_keymap = options;
    with_keymap.keymap = &test_keymap;
    return harness.openWindow(Page, .{ .log = log }, with_keymap);
}

test "a chord runs its action at its last keystroke, and its wait runs no app code" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    try window.focus(box_a);
    const runs = log.runs;

    try window.key("ctrl+k");
    try testing.expectEqual(0, window.lastFrame().frames);
    try testing.expectEqual(runs, log.runs);
    try testing.expectEqual(null, log.key);
    // The window wakes once, when the chord's time is up.
    try testing.expectEqual(harness.now.addDuration(default_timeout), window.window.nextDeadline().?);

    try window.key("ctrl+c");
    try testing.expectEqual(1, log.comments);
    try testing.expectEqual(null, log.key);
    try testing.expectEqual(null, window.window.nextDeadline());
}

test "a chord whose time runs out sends its keys on as typed" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    try window.focus(box_a);

    try window.key("g");
    try testing.expectEqualStrings("", log.text.slice());
    try harness.advance(.fromMilliseconds(999));
    try testing.expectEqualStrings("", log.text.slice());
    try testing.expectEqual(null, log.key);
    try harness.advance(.fromMilliseconds(1));
    try testing.expectEqualStrings("g", log.text.slice());
    try testing.expectEqual(input.Key.char('g'), log.key);
    try testing.expectEqual(null, window.window.nextDeadline());
}

test "a chord that breaks off sends on what no binding takes, and one that ends runs" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    try window.focus(box_a);

    try window.key("g");
    try window.key("x");
    try testing.expectEqualStrings("gx", log.text.slice());
    try testing.expectEqual(null, log.line);

    try window.key("g");
    try window.key("g");
    try testing.expectEqualStrings("gx", log.text.slice());
    try testing.expectEqual(1, log.line);

    // A binding's data reaches the body.
    try window.key("ctrl+g");
    try testing.expectEqual(12, log.line);
}

test "an app sets how long a chord waits" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{ .chord_timeout = .fromMilliseconds(300) });
    try window.focus(box_a);

    try window.key("g");
    try harness.advance(.fromMilliseconds(299));
    try testing.expectEqualStrings("", log.text.slice());
    try harness.advance(.fromMilliseconds(1));
    try testing.expectEqualStrings("g", log.text.slice());
}

test "caps lock and num lock leave a binding matching" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    try window.focus(box_a);

    const locked: input.Mods = .{ .ctrl = true, .caps_lock = true, .num_lock = true };
    try window.act(&.{
        .{ .modifiers = locked },
        .{ .key = .{ .keystroke = .{ .key = .char('k'), .mods = locked }, .pressed = true, .repeat = false } },
        .{ .key = .{ .keystroke = .{ .key = .char('c'), .mods = locked }, .pressed = true, .repeat = false } },
    });
    try testing.expectEqual(1, log.comments);
}

test "a body sees each keystroke before the keymap and after it, and may stop one" {
    var log: Log = .{ .is_watching = true, .stops = .char('x') };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    try window.focus(box_a);

    try window.key("ctrl+k");
    try window.key("ctrl+c");
    try testing.expectEqual(2, log.intercepted);
    try testing.expectEqual(1, log.observed_len);
    try testing.expectEqual(input.Watched{ .keystroke = .{ .key = .char('c'), .mods = .{ .ctrl = true } }, .stage = .after, .action = comment }, log.observed[0]);

    // A stopped keystroke reaches neither the keymap nor the box.
    try window.key("x");
    try testing.expectEqual(3, log.intercepted);
    try testing.expectEqual(1, log.observed_len);
    try testing.expectEqual(null, log.key);
    try testing.expectEqualStrings("", log.text.slice());

    try window.key("y");
    try testing.expectEqual(2, log.observed_len);
    try testing.expectEqual(input.Watched{ .keystroke = .{ .key = .char('y') }, .stage = .after, .action = null }, log.observed[1]);
    try testing.expectEqualStrings("y", log.text.slice());

    // A modifier's own press, on its way to a keystroke, is none to watch.
    const intercepted = log.intercepted;
    try window.act(&.{.{ .key = .{ .keystroke = .{ .key = input.Key.unidentified, .mods = .{ .ctrl = true } }, .pressed = true, .repeat = false } }});
    try testing.expectEqual(intercepted, log.intercepted);
    try testing.expectEqual(2, log.observed_len);

    // A body that stops asking is no longer run for a keystroke.
    log.is_watching = false;
    try window.key("z");
    try testing.expectEqual(0, window.window.core.keyboard.watchers.items.len);
}

test "an action is available from the focus where a binding or a body takes it" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    const core = &window.window.core;

    try window.focus(box_a);
    try testing.expect(!try isAvailable(core, duplicate, false));
    try testing.expect(!try isAvailable(core, rename, false));
    // The root's body asks about the comment, so it is available anywhere.
    try testing.expect(try isAvailable(core, comment, false));
    try testing.expect(try isAvailable(core, input.actions.activate, false));
    try testing.expect(!try isAvailable(core, input.actions.dismiss, false));

    try window.focus(box_b);
    try testing.expect(try isAvailable(core, duplicate, false));
    try testing.expect(try isAvailable(core, rename, false));
    try testing.expect(try isAvailable(core, comment, false));
}

test "a body that asks what the focus can do runs again when the focus moves, until it stops asking" {
    var log: Log = .{ .asks_available = true };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});

    try window.focus(box_a);
    try testing.expectEqual(false, log.is_duplicate_available);
    // Ctrl+D is bound in the panel, which holds box b.
    try window.focus(box_b);
    try testing.expectEqual(true, log.is_duplicate_available);
    try window.focus(box_a);
    try testing.expectEqual(false, log.is_duplicate_available);

    // A body whose last render did not ask runs no more for a move.
    log.asks_available = false;
    window.window.invalidate();
    try window.settle();
    const runs = log.runs;
    try window.focus(box_b);
    try window.focus(box_a);
    try testing.expectEqual(runs, log.runs);
    try testing.expectEqual(0, window.window.core.keyboard.focus_askers.items.len);
}

test "a shortcut shows the keys of the keyboard's layout, and a key the layout lacks binds at its place" {
    var log: Log = .{ .asks_shortcut = true };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    try testing.expectEqualStrings("Ctrl+[", log.shortcut.slice());

    const runs = log.runs;
    try window.act(&.{.{ .keyboard_layout = input.Layout.german_sample }});
    try testing.expectEqualStrings("Ctrl+Ü", log.shortcut.slice());
    try testing.expectEqual(runs + 1, log.runs);
    try testing.expectEqualStrings("German", window.window.core.keyboard.layout.name);

    // The German layout types no [, so Ctrl+Ü, at its place, sends what
    // Ctrl+[ is bound to.
    try window.focus(box_b);
    try window.key("ctrl+ü");
    try testing.expectEqual(1, log.renames);
    try testing.expectEqual(null, log.key);

    // The same layout again changes nothing and runs no body.
    const after = log.runs;
    try window.act(&.{.{ .keyboard_layout = input.Layout.german_sample }});
    try testing.expectEqual(after, log.runs);
}

test "a keymap read from JSON drives a window" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try openPage(&harness, &log, .{});
    const known = input.actions.known ++ input.Known.list(.{GoToLine});
    var keymap: input.Keymap = try .parse(testing.allocator,
        \\[ { "bindings": { "ctrl+g": ["test.go_to_line", { "line": 40 }] } } ]
    , &known, null);
    defer keymap.deinit();
    window.window.setKeymap(keymap.bindings);

    try window.key("ctrl+g");
    try testing.expectEqual(40, log.line);
}

/// A text field, for the pointer that typing hides.
const Typing = struct {
    pub const Props = struct { text: *std.ArrayList(u8), model: *edit.Field };

    pub fn render(_: *Typing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        _ = ui.textField(.named("name"), props.model, .{ .text = props.text, .gpa = testing.allocator, .width = .{ .fixed = 200 } });
    }
};

test "typing into a text field hides the pointer until it moves" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var model: edit.Field = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &(input.default_keymap ++ @import("field.zig").keymap) });
    defer harness.deinit();
    const window = try harness.openWindow(Typing, .{ .text = &text, .model = &model }, .{ .size = .{ .w = 400, .h = 200 } });

    try window.click(.{ .id = .named("name") });
    try testing.expect(!window.window.isPointerHidden());
    try window.key("h");
    try testing.expectEqualStrings("h", text.items);
    try testing.expect(window.window.isPointerHidden());
    try window.moveTo(.{ .x = 30, .y = 30 });
    try testing.expect(!window.window.isPointerHidden());
    try window.typeText("i");
    try testing.expect(window.window.isPointerHidden());
}
