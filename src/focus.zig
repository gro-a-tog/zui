//! The keyboard's focus, and how keys and text reach a view.
//!
//! A window has at most one focused element. A press of the pointer's left
//! button focuses the innermost focusable element under the pointer, or
//! clears the focus when there is none. The actions `focus_next` and
//! `focus_prev` move it through the focusable elements in declaration order,
//! which is paint order: a view's elements stand at its slot among its
//! parent's. The focus is kept by key, as the pointer keeps what it is over,
//! and it is cleared when its element is no longer declared.
//!
//! An open anchored element keeps the focus that is inside it: `focus_next`
//! and `focus_prev` go through its focusable elements alone and wrap at
//! its ends. One declared with `autofocus` gives its first focusable
//! element the focus when it opens, through `firstInside`, and src/overlay/
//! Layer.zig gives the focus back to where it was when it closes. The
//! action `dismiss` dismisses the innermost open one around the focus.
//!
//! A key press goes through `input.match` with the window's keymap and the
//! key contexts on the way out from the focused element. zui handles
//! `focus_next` and `focus_prev` itself. `activate` on a focused clickable
//! element is a click. Any other action runs an event pass on the way to the
//! focused element's view, or to the root when nothing is focused, where
//! `Ui.wasAction` reports it. A key that no binding takes, and committed
//! text, run an event pass for the focused element alone. Pastes and what
//! an input method sends take the same way, through TextInput.zig.
//!
//! Finding the next element walks every tape in declaration order and keeps
//! what it has seen, as std/mem.zig's `TokenIterator` walks its buffer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const event_pass = @import("event_pass.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const looks = @import("looks.zig");
const Layer = @import("overlay/Layer.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const TextInput = @import("TextInput.zig");
const Core = @import("Window.zig");
const Ref = Pointer.Ref;

/// Which way `move` goes.
pub const Direction = enum { next, prev };

/// Gives the focus to the element `to` names, or to none, and rewrites the
/// looks of the element that had it and of the one that has it.
pub fn set(core: *Core, to: ?Ref) void {
    const before = core.focused;
    if (std.meta.eql(before, to)) return;
    core.focused = to;
    TextInput.focusChanged(core);
    for ([_]?Ref{ before, to }) |changed| {
        const ref = changed orelse continue;
        looks.refresh(core, ref);
        core.wakeWatching(ref.view, .{ .focus = true });
    }
}

/// Moves the focus to the next or the previous focusable element in
/// declaration order, and wraps at either end. With nothing focused, the
/// first or the last element takes it. Inside an open anchored element,
/// only that element's focusable elements take it.
pub fn move(core: *Core, direction: Direction) void {
    var walk: Walk = .{ .views = core.views.slice(), .current = if (core.focused) |ref| ref.element else null };
    const focused: ?hit.Hit = if (core.focused) |ref| Pointer.locate(core, ref) else null;
    const holder: ?Layer.Holder = if (focused) |found| Layer.holding(core, found) else null;
    if (holder) |inside| walk.visitInside(inside.view, inside.node) else walk.visit(Core.root);
    const to = switch (direction) {
        .next => if (walk.found) walk.after orelse walk.first else walk.first,
        .prev => if (walk.found) walk.before orelse walk.last else walk.last,
    };
    const ref = to orelse return;
    set(core, ref);
    if (Pointer.locate(core, ref)) |at| reveal(core, at);
}

/// The first focusable element in declaration order inside element `node`
/// of view `index`, the views mounted inside it included, or null when
/// none is.
pub fn firstInside(core: *const Core, index: u32, node: u32) ?Ref {
    var walk: Walk = .{ .views = core.views.slice(), .current = null };
    walk.visitInside(index, node);
    return walk.first;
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

/// The focusable elements of every tape in declaration order, and where the
/// focused one stands among them.
const Walk = struct {
    views: std.MultiArrayList(@import("view.zig").Record).Slice,
    current: ?Tape.Key,
    first: ?Ref = null,
    last: ?Ref = null,
    /// The last element before the focused one.
    before: ?Ref = null,
    /// The first element after the focused one.
    after: ?Ref = null,
    found: bool = false,

    fn visit(walk: *Walk, index: u32) void {
        walk.visitRange(index, 0, @intCast(walk.views.items(.tape)[index].nodes.len));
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
        for (first..end) |n| {
            if (next_target < targets.len and targets[next_target].node == n) {
                if (targets[next_target].flags.focusable) walk.see(.{ .view = views.items(.key)[index], .element = keys[n] });
                next_target += 1;
            }
            if (kinds[n] != .slot) continue;
            const child = payloads[n];
            // A body that failed in a mount leaves a slot that names no view.
            if (child == Core.root or child >= views.len or views.items(.parent)[child] != index) continue;
            walk.visit(child);
        }
    }

    fn see(walk: *Walk, ref: Ref) void {
        if (walk.first == null) walk.first = ref;
        walk.last = ref;
        if (walk.current == ref.element) {
            walk.found = true;
        } else if (!walk.found) {
            walk.before = ref;
        } else if (walk.after == null) {
            walk.after = ref;
        }
    }
};

/// What a frame does once it has painted: forgets a focused element that is
/// no longer declared, and gives the focused one its look again, since paint
/// left every element at rest.
pub fn afterPaint(core: *Core) void {
    defer TextInput.afterPaint(core);
    const ref = core.focused orelse return;
    if (Pointer.locate(core, ref) == null) return set(core, null);
    looks.refresh(core, ref);
}

/// A press of the pointer's left button: focuses the innermost focusable
/// element the pointer is over, or nothing.
pub fn pointerPressed(core: *Core) void {
    for (core.pointer.hovered.items) |over| {
        if (over.flags.focusable) return set(core, over.ref);
    }
    set(core, null);
}

/// A key went down, or repeats.
///
/// Returns whether a binding took the key, as `std.process.Args.Iterator.skip`
/// returns whether it consumed an argument. The window then keeps the text
/// the same press types from the focused element.
pub fn keyDown(core: *Core, keystroke: input.Keystroke) Allocator.Error!bool {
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
