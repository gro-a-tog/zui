//! The keyboard's focus: at most one focused element in a window, kept by
//! key. `focus_next` and `focus_prev` move it in `tabindex` order, then
//! declaration order, and a tab group, an open anchored element and a modal
//! dialog keep it inside them. A body moves it with `Ui.focus`, `Ui.focusId`
//! and `Ui.blur`, which `settle` carries out once the event pass ends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const accessibility = @import("accessibility.zig");
const event_pass = @import("event_pass.zig");
const hit = @import("hit.zig");
const position = @import("layout/position.zig");
const scroll = @import("scroll.zig");
const input = @import("input.zig");
const Keyboard = @import("Keyboard.zig");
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

/// Where a body asked the focus to go, with `Ui.focus`, `Ui.focusId` or
/// `Ui.blur`.
pub const Request = union(enum) {
    /// To the element, when it takes the focus.
    focus: Ref,
    /// To the element that `findId` finds.
    id: Tape.Id,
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
    Keyboard.wakeFocusAskers(core);
    for ([_]?Ref{ before, to }) |changed| {
        const ref = changed orelse continue;
        looks.refresh(core, ref, 0);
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
/// renders. Out of line, so that a frame that moved no focus pays one test.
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

/// Carries out the request a body left. Its element may be new, or take the
/// focus only from the body's next render on, and then the request waits for
/// the next paint, where `finishRequest` carries it out. A new element has the
/// focus until then too, unless a modal dialog may keep it. Out of line for the
/// reason `settle` is.
noinline fn takeRequest(core: *Core) void {
    const request = core.focus_request orelse return;
    if (isCarriedOut(core, request)) {
        core.focus_request = null;
        return;
    }
    core.after_paint.has_focus_request = true;
    // The key of an element known by its id comes with its declaration.
    const ref = switch (request) {
        .focus => |ref| ref,
        .id, .blur => return,
    };
    const is_modal = core.overlays.open.items.len != 0 and Layer.modalOf(core) != null;
    if (!is_modal and !isDeclared(core, ref)) set(core, ref);
}

/// Carries out the request that waited for the paint, or drops it when its
/// element takes no focus. `Window` calls this once the paint is done.
pub fn finishRequest(core: *Core) void {
    core.after_paint.has_focus_request = false;
    const request = core.focus_request orelse return;
    core.focus_request = null;
    _ = isCarriedOut(core, request);
}

/// Moves the focus as `request` asks. Returns false when the last render
/// declared no element for it that takes the focus.
fn isCarriedOut(core: *Core, request: Request) bool {
    const modal = if (core.overlays.open.items.len != 0) Layer.modalOf(core) else null;
    const ref = switch (request) {
        // A modal dialog keeps the focus.
        .blur => {
            if (modal == null) set(core, null);
            return true;
        },
        .focus => |ref| delegateOf(core, ref) orelse ref,
        .id => |id| findId(core, Core.root, id) orelse return false,
    };
    const at = Pointer.locate(core, ref) orelse return false;
    if (!targetAt(core, at).flags.focusable) return false;
    // Nothing outside a modal dialog takes the focus.
    if (modal) |entry| if (!Layer.holds(core, entry, at)) return true;
    set(core, ref);
    reveal(core, at);
    return true;
}

/// Whether the last render of the view of `ref` declared its element.
fn isDeclared(core: *const Core, ref: Ref) bool {
    return locateNode(core, ref) != null;
}

/// The element `ref` names, as the last render of its view declared it, or
/// null when that render left it out.
fn locateNode(core: *const Core, ref: Ref) ?Layer.Holder {
    const index = core.by_key.get(ref.view) orelse return null;
    const node = std.mem.findScalar(Tape.Key, core.views.items(.tape)[index].nodes.items(.key), ref.element) orelse return null;
    return .{ .view = index, .node = @intCast(node) };
}

/// The element that takes the focus for `ref`, the slot of a view, as HTML's
/// `delegatesFocus` says: the focused element when the view holds it, else
/// the first focusable element in the view. Null when `ref` names no slot, a
/// slot that takes the focus itself, or a view with no such element.
fn delegateOf(core: *const Core, ref: Ref) ?Ref {
    const slot = locateNode(core, ref) orelse return null;
    const tape = &core.views.items(.tape)[slot.view];
    if (tape.nodes.items(.kind)[slot.node] != .slot) return null;
    if (tape.targetOf(slot.node)) |target| if (tape.targets.items[target].flags.focusable) return null;
    if (core.focused) |focused| if (isInside(core, focused, slot)) return focused;
    return firstInside(core, slot.view, slot.node);
}

/// The first element declared with `id` that takes the focus or passes it on,
/// in declaration order through view `index` and the views mounted in it, or
/// null when none does. A hidden element takes none.
fn findId(core: *const Core, index: u32, id: Tape.Id) ?Ref {
    const views = core.views.slice();
    const view_key = views.items(.key)[index];
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    for (nodes.items(.key), nodes.items(.kind), nodes.items(.payload), 0..) |key, kind, child, n| {
        if (tape.hasId(view_key, @intCast(n), id)) {
            const asked: Ref = .{ .view = view_key, .element = key };
            const ref = delegateOf(core, asked) orelse asked;
            if (Pointer.locate(core, ref)) |at| {
                if (targetAt(core, at).flags.focusable and !isHiddenAt(core, at)) return ref;
            }
        }
        if (kind != .slot) continue;
        // A body that failed in a mount leaves a slot that names no view.
        if (child == Core.root or child >= views.len or views.items(.parent)[child] != index) continue;
        if (findId(core, child, id)) |ref| return ref;
    }
    return null;
}

/// Whether the element `ref` names is in the view that `slot` holds, or in a
/// view mounted inside that one.
fn isInside(core: *const Core, ref: Ref, slot: Layer.Holder) bool {
    var index = core.by_key.get(ref.view) orelse return false;
    while (index != Core.root) {
        const parent = core.views.items(.parent)[index];
        if (parent == slot.view and core.views.items(.slot)[index] == slot.node) return true;
        index = parent;
    }
    return false;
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
    core.focus_request = null;
    const focused: ?hit.Hit = if (core.focused) |ref| Pointer.locate(core, ref) else null;
    const current: ?Tape.Key = if (focused != null) core.focused.?.element else null;
    var scope: ?Layer.Holder = if (focused) |found| scopeOf(core, found) else null;
    // A focus outside a modal dialog, or none, moves into it.
    if (core.overlays.open.items.len != 0) if (Layer.modalOf(core)) |modal| {
        const is_inside = if (focused) |found| Layer.holds(core, modal, found) else false;
        if (!is_inside) scope = .{ .view = modal.view, .node = modal.node };
    };
    // The first walk finds where the focused element stands, and the second
    // the elements around it.
    var find: Walk = .{ .views = core.views.slice(), .hiding = &core.scene.hiding, .current = current };
    find.visitScope(scope);
    var walk: Walk = .{ .views = core.views.slice(), .hiding = &core.scene.hiding, .current = current, .place = find.place };
    walk.visitScope(scope);
    const to = switch (direction) {
        .next => if (walk.place != null) walk.after orelse walk.first else walk.first,
        .prev => if (walk.place != null) walk.before orelse walk.last else walk.last,
    };
    const ref = (to orelse return).ref;
    // The keyboard's walk shows the focus, whatever modifiers its binding
    // names.
    if (!core.keyboard.is_focus_shown) showFocus(core);
    set(core, ref);
    if (Pointer.locate(core, ref)) |at| reveal(core, at);
}

/// Shows where the focus is from now on, as a keystroke does, and gives the
/// focused element its look again, which a sheet's `:focus-visible` may
/// change. Out of line, so that a key press in a window that shows the
/// focus already pays one test for it.
pub noinline fn showFocus(core: *Core) void {
    core.keyboard.is_focus_shown = true;
    if (core.focused) |ref| looks.refresh(core, ref, 0);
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
    var walk: Walk = .{ .views = core.views.slice(), .hiding = &core.scene.hiding, .current = null, .by_declaration = true };
    walk.visitInside(index, node);
    return if (walk.first) |first| first.ref else null;
}

/// Scrolls each scroll container around the element at `at`, from the
/// innermost out, the least distance that shows the element whole. A
/// container with `scroll-behavior: smooth` glides there. A virtual list
/// moved past the rows it declared runs its view, which declares the rows
/// around the element.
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
            // The program moves one that no person scrolls.
            var moved = entry;
            moved.scroll = entry.scroll.with(scroll.hidden.closedAxes(&entry));
            // A container that glides there is seen where it comes to rest.
            const placed = if (moved.scroll != .none) scroll.to(core, index, clip, moved.reveal(rect), .auto) else entry.placed(core.scene.scale);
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
    /// What the last paint found that each view inherits of `visibility`.
    hiding: *const visibility.Scratch,
    current: ?Tape.Key,
    /// Where the focused element stands, once a walk has found it.
    place: ?u64 = null,
    /// Takes the elements in declaration order, whatever their tab index, for
    /// an anchored element's `autofocus`.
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
        const inherited = walk.hiding.inheritedOf(views.items(.segment)[index]);
        const hides = !inherited.isShown() or visibility.hasHidden(tape);
        var displayed: Tape.DisplayedWalk = .init(tape);
        var n = displayed.from(first);
        while (n < end) : (n = displayed.from(n + 1)) {
            while (next_target < targets.len and targets[next_target].node < n) next_target += 1;
            if (next_target < targets.len and targets[next_target].node == n) {
                const target = targets[next_target];
                const is_hidden = hides and visibility.isHiddenUnder(tape, n, inherited);
                if (target.flags.focusable and !is_hidden) walk.see(.{ .view = views.items(.key)[index], .element = keys[n] }, target.tab_index);
            }
            // A view in a hidden slot takes the focus where its elements
            // show.
            if (kinds[n] != .slot) continue;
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

/// What a frame does once it has painted: moves the focus of an element that
/// went or no longer takes it to the open modal dialog, or to nothing, and
/// gives the focused element its look again, since paint left every element at
/// rest. The bodies that asked to hear of the move hear of it before the next
/// frame renders.
pub fn afterPaint(core: *Core) void {
    defer TextInput.afterPaint(core);
    const ref = core.focused orelse return;
    const at = Pointer.locate(core, ref);
    if (at == null or !targetAt(core, at.?).flags.focusable or isHiddenAt(core, at.?)) return set(core, Layer.heirOf(core));
    looks.refresh(core, ref, at.?.target);
}

/// Whether the element at `at` is out of the focus: it is hidden, by its tape
/// or by the slot of its view, as `visibility` says, or makes no box.
fn isHiddenAt(core: *const Core, at: hit.Hit) bool {
    const node = targetAt(core, at).node;
    return visibility.isHiddenIn(core, at.view, node) or isUndisplayed(core, .{ .view = at.view, .node = node });
}

/// Whether an element at or around `element`, in its view or in one around
/// that, has a `display` of `none`.
fn isUndisplayed(core: *const Core, element: Layer.Holder) bool {
    const views = core.views.slice();
    var index = element.view;
    var node = element.node;
    while (!views.items(.tape)[index].isUndisplayed(node)) {
        if (index == Core.root) return false;
        node = views.items(.slot)[index];
        index = views.items(.parent)[index];
    }
    return true;
}

/// A press of the pointer's left button: focuses the innermost focusable
/// element the pointer is over, or nothing, and runs the bodies that asked
/// to hear of the move.
pub fn pointerPressed(core: *Core) Allocator.Error!void {
    core.focus_request = null;
    const to: ?Ref = for (core.pointer.hovered.items) |over| {
        if (!over.flags.focusable) continue;
        const at = Pointer.locate(core, over.ref) orelse continue;
        if (!isHiddenAt(core, at)) break over.ref;
    } else null;
    // A modal dialog keeps the focus inside it.
    if (to == null and core.overlays.open.items.len != 0 and Layer.modalOf(core) != null) return settle(core);
    // A press that moves the focus stops showing it, and a press on the
    // focused element leaves it shown, as in WebKit.
    if (!std.meta.eql(core.focused, to)) core.keyboard.is_focus_shown = false;
    set(core, to);
    try settle(core);
}

/// A key went up. The release reaches the focused element, in an event pass
/// where `Ui.wasKeyReleased` reports it, when the body of its view asked to
/// hear of one. No binding takes a release. Out of line, so that
/// `Window.dispatch` stays small where it is inlined.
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
pub fn wakeEvery(core: *Core, what: view.Watches) void {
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

    try bench.key("ctrl+d");
    try bench.key("ctrl+s");
    try testing.expectEqual([3]u32{ 1, 0, 0 }, .{ bench.log.actions['f'], bench.log.actions['F'], bench.log.actions['p'] });
    try testing.expectEqual(1, bench.log.runs['p']);

    try bench.window.frame();
    try bench.key("tab");
    try bench.key("tab");
    try bench.key("ctrl+d");
    try testing.expectEqual([3]u32{ 1, 1, 1 }, .{ bench.log.actions['f'], bench.log.actions['F'], bench.log.actions['p'] });
    try bench.window.frame();
    try testing.expectEqual(2, bench.window.core.stats.event_views);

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

    try bench.key("tab");
    try bench.key("space");
    try window.dispatch(.{ .text = .init(" ") });
    try testing.expectEqual(1, bench.log.clicks['a']);
    try testing.expectEqual(0, bench.log.text_len);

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
    const view: input.Action = .named("test.focus_view");
    const last: input.Action = .named("test.focus_last");
};
const moving_keymap = input.default_keymap ++ input.keymap(.{
    .{ "ctrl+f", go.field },
    .{ "ctrl+p", go.plain },
    .{ "ctrl+b", go.away },
    .{ "ctrl+w", go.view },
    .{ "ctrl+l", go.last },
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
    try page.key("ctrl+p");
    try testing.expect(try page.isFocused(field_target));
    try page.key("ctrl+b");
    try testing.expectEqual(null, page.window.core.focused);
    try testing.expectEqual(0, try ringed(page));
    try page.key("ctrl+f");
    try testing.expect(try page.isFocused(field_target));
    try testing.expectEqual(1, try ringed(page));
}

/// A page with a button that gives its place to a view of two fields and asks
/// for the focus to go to the view's slot, and a view with no field. An action
/// asks for either later.
const Delegating = struct {
    is_open: bool = false,

    pub const Props = struct {};

    pub fn render(page: *Delegating, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        var was_opened = false;
        if (!page.is_open) {
            const button = ui.open(spot(.named("open"), .{ .clickable = true, .focusable = true }));
            ui.close(button);
            was_opened = ui.wasClicked(button);
            if (was_opened) page.is_open = true;
        }
        if (page.is_open) {
            const outer = ui.mount(Outer, .{}, .{ .id = .named("outer") });
            if (was_opened or ui.wasAction(go.field)) ui.focus(outer);
        }
        const bare = ui.mount(Bare, .{}, .{ .id = .named("bare") });
        if (ui.wasAction(go.plain)) ui.focus(bare);
        if (ui.wasAction(go.away)) ui.blur();
    }

    const Outer = struct {
        pub const Props = struct {};

        pub fn render(_: *Outer, ui: *Ui, _: Outer.Props) !void {
            const row = ui.open(.{ .id = .named("row"), .clickable = true });
            defer ui.close(row);
            _ = ui.mount(Fields, .{}, .{ .id = .named("fields") });
        }
    };

    const Fields = struct {
        pub const Props = struct {};

        pub fn render(_: *Fields, ui: *Ui, _: Fields.Props) !void {
            const row = ui.open(.{});
            defer ui.close(row);
            ui.close(ui.open(spot(.named("first"), .{ .focusable = true })));
            ui.close(ui.open(spot(.named("second"), .{ .focusable = true })));
        }
    };

    const Bare = struct {
        pub const Props = struct {};

        pub fn render(_: *Bare, ui: *Ui, _: Bare.Props) !void {
            ui.write("Bare", .{});
        }
    };
};

test "a slot passes the focus to the first field of its view, also as the view first appears, and leaves a field in it focused" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    const page = try harness.openWindow(Delegating, .{}, .{});
    const first: Harness.Target = .{ .id = .named("first") };
    const second: Harness.Target = .{ .id = .named("second") };

    try page.click(.{ .id = .named("open") });
    try testing.expect(try page.isFocused(first));

    try page.focus(second);
    try page.key("ctrl+f");
    try testing.expect(try page.isFocused(second));
    // A view with no field takes no focus and leaves it where it is.
    try page.key("ctrl+p");
    try testing.expect(try page.isFocused(second));

    try page.key("ctrl+b");
    try testing.expectEqual(null, page.window.core.focused);
    try page.key("ctrl+p");
    try testing.expectEqual(null, page.window.core.focused);
    try page.key("ctrl+f");
    try testing.expect(try page.isFocused(first));
}

/// A page whose actions change what stands in place of a box with no id and
/// ask for the focus to go there. One puts a field there, one a view with
/// fields, and one leaves the box. Under it a scroll container holds a tall
/// box and then the field that an action adds.
const Changing = struct {
    place: enum { plain, field, view } = .plain,
    has_last: bool = false,

    pub const Props = struct {};

    pub fn render(page: *Changing, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(spot(.named("other"), .{ .focusable = true })));

        const is_asked = ui.wasAction(go.field) or ui.wasAction(go.view);
        if (ui.wasAction(go.field)) page.place = .field;
        if (ui.wasAction(go.view)) page.place = .view;
        const node = switch (page.place) {
            .plain, .field => ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .focusable = page.place == .field }),
            .view => ui.mount(Delegating.Fields, .{}, .{}),
        };
        if (page.place != .view) ui.close(node);
        if (is_asked or ui.wasAction(go.plain)) ui.focus(node);

        const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } });
        defer ui.close(list);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 200 } }));
        if (ui.wasAction(go.last)) page.has_last = true;
        if (!page.has_last) return;
        const last = ui.open(spot(.named("last"), .{ .focusable = true }));
        ui.close(last);
        if (ui.wasAction(go.last)) ui.focus(last);
    }

    /// The page, with the focus on the field `other`.
    fn open(harness: *Harness) !*Harness.Driver {
        const driver = try harness.openWindow(Changing, .{}, .{ .size = .{ .w = 200, .h = 200 } });
        try driver.key("tab");
        try testing.expect(try driver.isFocused(.{ .id = .named("other") }));
        return driver;
    }
};

/// A page whose actions ask for the focus to go to elements that other views
/// declare: the field `draft` of a view after two with that id, one hidden and
/// one that makes no box, the field `late` of a view the action mounts, and an
/// id that no element has. An action takes the boxes of the third view too.
const Naming = struct {
    has_late: bool = false,
    is_folded: bool = false,

    /// Takes the first byte that the page's fields hear typed.
    pub const Props = struct { typed: *u8 };

    pub fn render(page: *Naming, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(spot(.named("other"), .{ .focusable = true })));
        if (ui.wasAction(go.away)) page.is_folded = true;
        for (0..3) |i| {
            const part = ui.open(.{ .id = .index(i), .display = if (i == 1 or (i == 2 and page.is_folded)) .none else .flex });
            defer ui.close(part);
            if (i == 0) ui.styleVisibility(.hidden);
            _ = ui.mount(Part, .{ .id = .named("draft"), .typed = props.typed }, .{});
        }
        if (ui.wasAction(go.field)) ui.focusId(.named("draft"));
        if (ui.wasAction(go.plain)) ui.focusId(.named("missing"));
        if (ui.wasAction(go.last)) {
            page.has_late = true;
            ui.focusId(.named("late"));
        }
        if (page.has_late) _ = ui.mount(Part, .{ .id = .named("late"), .typed = props.typed }, .{});
        if (ui.mode == .render) ui.focusId(.named("other"));
    }

    const Part = struct {
        pub const Props = struct { id: Tape.Id, typed: *u8 };

        pub fn render(_: *Part, ui: *Ui, props: Part.Props) !void {
            const row = ui.open(.{});
            defer ui.close(row);
            const node = ui.open(spot(props.id, .{ .focusable = true }));
            ui.close(node);
            ui.describe(node, .{ .role = .button, .name = "Draft" });
            if (ui.typedText(node)) |text| props.typed.* = text[0];
        }
    };
};

test "a body gives the focus by id to an element of another view, which takes the text typed next" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    var typed: u8 = 0;
    const page = try harness.openWindow(Naming, .{ .typed = &typed }, .{});
    const other: Harness.Target = .{ .id = .named("other") };
    const shown: Harness.Target = .{ .id = .named("draft"), .in = .index(2) };
    try page.key("tab");
    try testing.expect(try page.isFocused(other));

    // An id that no element has moves nothing, and nor does the body's render.
    try page.key("ctrl+p");
    try testing.expect(try page.isFocused(other));
    try testing.expectEqual(null, page.window.core.focus_request);

    // A letter typed before the next frame goes where the action put the focus.
    const ask = input.keymap(.{.{ "ctrl+f", go.field }})[0].keystroke;
    const letter = input.keymap(.{.{ "a", go.field }})[0].keystroke;
    try page.act(&.{
        .{ .key = .{ .keystroke = ask, .pressed = true, .repeat = false } },
        .{ .key = .{ .keystroke = letter, .pressed = true, .repeat = false } },
        .{ .text = .init("a") },
    });
    try testing.expect(try page.isFocused(shown));
    try testing.expectEqual('a', typed);

    // The next frame declares the element.
    try page.key("ctrl+l");
    try testing.expect(try page.isFocused(.{ .id = .named("late") }));
}

test "an element that makes no box leaves the focus, the order of the keys and what a screen reader reads" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    var typed: u8 = 0;
    const page = try harness.openWindow(Naming, .{ .typed = &typed }, .{ .size = .{ .w = 100, .h = 100 } });
    try page.enableAccessibility();
    const other: Harness.Target = .{ .id = .named("other") };
    try page.key("tab");
    try testing.expect(try page.isFocused(other));
    try page.key("tab");
    try testing.expect(try page.isFocused(.{ .id = .named("draft"), .in = .index(2) }));
    try page.expectAccessible(
        \\window '' [active] at 0,0 100x100
        \\  generic '' [] at 0,40 40x20
        \\    button 'Draft' [focusable,focused] at 0,40 40x20 actions=focus
        \\
    );

    try page.key("ctrl+b");
    try testing.expectEqual(null, page.window.core.focused);
    try page.expectAccessible(
        \\window '' [active] at 0,0 100x100
        \\
    );
    try page.key("tab");
    try page.key("tab");
    try testing.expect(try page.isFocused(other));
}

test "an element that stands where one that takes no focus stood takes the focus in the pass that declares it" {
    inline for (.{ "ctrl+f", "ctrl+w" }) |keystroke| {
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
        defer harness.deinit();
        const page = try Changing.open(&harness);
        try page.key(keystroke);
        try testing.expect(!try page.isFocused(.{ .id = .named("other") }));
        const at = Pointer.locate(&page.window.core, page.window.core.focused.?).?;
        try testing.expect(targetAt(&page.window.core, at).flags.focusable);
    }
}

test "a request for an element that takes no focus moves nothing, also once the element takes it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    const page = try Changing.open(&harness);
    const other: Harness.Target = .{ .id = .named("other") };
    try page.key("ctrl+p");
    try testing.expect(try page.isFocused(other));
    try testing.expectEqual(null, page.window.core.focus_request);
    page.window.core.invalidate(Core.root);
    try page.settle();
    try testing.expect(try page.isFocused(other));
}

test "a move by the keyboard or the pointer takes the place of a request that waits for the frame" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    const page = try Changing.open(&harness);
    const change = input.keymap(.{.{ "ctrl+f", go.field }})[0].keystroke;
    const tab = input.keymap(.{.{ "tab", go.field }})[0].keystroke;
    try page.act(&.{
        .{ .key = .{ .keystroke = change, .pressed = true, .repeat = false } },
        .{ .key = .{ .keystroke = tab, .pressed = true, .repeat = false } },
    });
    try testing.expect(try page.isFocused(.{ .id = .named("other") }));
}

test "a new element that asks for the focus is scrolled into view" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &moving_keymap });
    defer harness.deinit();
    const page = try Changing.open(&harness);
    try testing.expectEqual(0, (try page.scrollOffset(.{ .id = .named("list") })).y);
    try page.key("ctrl+l");
    try testing.expect(try page.isFocused(.{ .id = .named("last") }));
    try testing.expectEqual(180, (try page.scrollOffset(.{ .id = .named("list") })).y);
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
    try page.key("tab");
    try testing.expectEqual([3]u32{ 1, 1, 0 }, .{ heard.blurred['l'], heard.focused['m'], heard.blurred['m'] });
    try testing.expectEqual(2, heard.event_runs['l']);
    try page.key("tab");
    try testing.expectEqual(1, heard.blurred['m']);
    try page.key("tab");
    try testing.expectEqual(2, heard.focused['l']);
    try page.click(.{ .id = .named("empty") });
    try testing.expectEqual(2, heard.blurred['l']);
    try testing.expectEqual(5, heard.event_runs['l']);
    try page.key("ctrl+x");
    try testing.expectEqual(5, heard.event_runs['l']);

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
    try page.setWindowFocused(false);
    try testing.expectEqual(0, page.lastFrame().frames);
    try page.setWindowFocused(true);
    try testing.expectEqual(true, heard.is_window_focused);
    try testing.expectEqual(3, heard.runs['w']);
    try testing.expectEqual(1, heard.runs['q']);
    try testing.expectEqual(0, page.lastFrame().allocated_bytes);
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

    try page.click(.{ .id = .named("h") });
    try page.key("tab");
    try testing.expectEqual('d', try focusedField(page));
    try page.key("shift+tab");
    try testing.expectEqual('h', try focusedField(page));
    try page.key("shift+tab");
    try testing.expectEqual('g', try focusedField(page));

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
