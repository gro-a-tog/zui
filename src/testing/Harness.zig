//! Drives windows on the testing backend as a user does, with no display.
//!
//! A test opens a window, finds an element by its id, and clicks it, hovers
//! it, presses keys over it or types into it. Each action sends real
//! `input.Event` values through `Window.dispatch` and then runs `frame`
//! until the window has nothing left to draw, so what the test reads next is
//! what a user would see.
//!
//! The harness counts what the windows allocate, through the counting that
//! `std.testing.FailingAllocator` does, so a test can check that an action
//! allocated nothing. The windows keep a pointer to that counter, so the
//! harness stays where it is once it has opened a window, as an allocator
//! such as `std.heap.ArenaAllocator` does.
//!
//! The windows run on a clock that only `advance` moves, so a test of a
//! timer says how much time passes and waits for none of it. A press of the
//! pointer counts one more than the press before only while that press is
//! as recent on this clock as `Pointer.MultiClick` says.
//!
//! The windows draw on the testing backend with a provider that keeps the
//! tree a screen reader would read, so a test can turn a reader on, read the
//! tree back, and invoke a node's action as a reader does.
//!
//! Modelled on std/testing.zig for the `expect` style of failing with an
//! error after printing what was wanted and what was found, as
//! `expectStringStartsWith` does, and on std/heap/arena_allocator.zig for a
//! struct that wraps the allocator it is given.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const accessibility = @import("../accessibility.zig");
const backend = @import("../backend.zig");
const geometry = @import("../geometry.zig");
const hit = @import("../hit.zig");
const keyboard_focus = @import("../focus.zig");
const position = @import("../layout/position.zig");
const input = @import("../input.zig");
const Record = @import("../scene.zig").Record;
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const Harness = @This();

/// The testing backend with a provider that keeps the tree its window sent,
/// which the harness's windows draw on.
pub const Backend = struct {
    pub const Platform = Plain.Platform;
    pub const Renderer = Plain.Renderer;
    pub const Text = Plain.Text;
    pub const Accessibility = @import("Accessibility.zig");

    const Plain = @import("../testing.zig").Backend;
};

/// A window on the harness's backend.
pub const Window = Core.Window(Backend);

gpa: Allocator,
io: Io,
/// Counts what the windows allocate. It never fails.
counter: std.testing.FailingAllocator,
options: Options,
windows: std.ArrayList(*Driver) = .empty,
/// The windows' clock, which only `advance` moves, so that a test of a
/// timer takes no real time.
now: Io.Timestamp = .zero,

pub const Options = struct {
    /// The keymap of every window the harness opens.
    keymap: []const input.Binding = &input.default_keymap,
};

/// The most frames one action may take before the harness gives up: a body
/// that marks itself in every frame never lets a window settle.
pub const max_frames = 64;

/// Why `Driver.find` found no element. An action fails for these reasons
/// too, and for any reason `Window.dispatch` and `Window.frame` fail.
pub const FindError = error{
    /// No element has the id the target names.
    TargetNotFound,
    /// More than one element has it. Name an element around it with `in`.
    AmbiguousTarget,
};

pub fn init(gpa: Allocator, io: Io, options: Options) Harness {
    return .{ .gpa = gpa, .io = io, .counter = .init(gpa, .{}), .options = options };
}

/// Closes every window the harness opened.
pub fn deinit(harness: *Harness) void {
    for (harness.windows.items) |driver| {
        driver.window.deinit();
        harness.gpa.destroy(driver);
    }
    harness.windows.deinit(harness.gpa);
    harness.* = undefined;
}

/// Opens a window whose root view is a `Root`, and draws its first frame.
/// The window's keymap is the harness's unless `options` gives one.
pub fn openWindow(harness: *Harness, comptime Root: type, props: Root.Props, options: Core.Options) !*Driver {
    try harness.windows.ensureUnusedCapacity(harness.gpa, 1);
    const driver = try harness.gpa.create(Driver);
    errdefer harness.gpa.destroy(driver);
    var window_options = options;
    if (options.keymap.ptr == &input.default_keymap) window_options.keymap = harness.options.keymap;
    driver.* = .{ .harness = harness, .window = try .init(harness.counter.allocator(), harness.io, Root, props, window_options) };
    errdefer driver.window.deinit();
    try driver.window.runTimers(harness.now);
    try driver.settle();
    harness.windows.appendAssumeCapacity(driver);
    return driver;
}

/// Moves the clock on by `duration`. Then, in each window, runs the views
/// whose timers came due and those that asked for the next frame, and runs
/// frames until the window settles. Each call stands for one frame the
/// platform takes, so a frame timer comes due once in each.
pub fn advance(harness: *Harness, duration: Io.Duration) !void {
    harness.now = harness.now.addDuration(duration);
    for (harness.windows.items) |driver| {
        const start = harness.counter.allocations;
        try driver.window.runTimers(harness.now);
        try driver.window.runFrameTimers();
        try driver.settleFrom(start);
    }
}

/// An element, by the `id` it was declared with. When several elements have
/// that id, `in` names one around it, or around the slot of its view.
pub const Target = struct {
    id: Tape.Id,
    in: Tape.Id = .none,
};

/// A node of a window's accessibility tree, by its role and its name, as a
/// screen reader finds it.
pub const Accessible = struct {
    role: accessibility.Role,
    name: []const u8,
};

/// An element that `find` found.
pub const Found = struct {
    key: Tape.Key,
    /// The key of the view that declares it.
    view: Tape.Key,
    /// Where it is in the window, in logical pixels, from the last layout,
    /// moved by the scroll containers around it as the last paint left them.
    rect: geometry.Rect,

    pub fn center(found: Found) geometry.Point {
        return .{ .x = found.rect.x + (found.rect.w / 2), .y = found.rect.y + (found.rect.h / 2) };
    }
};

/// What the frames of the last action did.
pub const Frame = struct {
    /// The counters of the last frame the action ran. An event pass shows in
    /// the first frame after it.
    stats: Core.FrameStats = .{},
    /// How many frames drew something.
    frames: u32 = 0,
    /// How many allocations the action made, in its events and its frames.
    allocations: usize = 0,
    /// How many nodes its frames told the window's accessibility provider
    /// about.
    accessibility_nodes: usize = 0,
};

/// One open window, and the actions a user takes in it.
pub const Driver = struct {
    harness: *Harness,
    window: Window,
    last: Frame = .{},
    /// Where the pointer is, which is where the last action left it.
    pointer: geometry.Point = .{},

    /// Finds the element `target` names in the last frame's layout.
    pub fn find(driver: *const Driver, target: Target) FindError!Found {
        const core = &driver.window.core;
        const views = core.views.slice();
        var found: ?Found = null;
        for (views.items(.tape), views.items(.key), 0..) |*tape, view_key, index| {
            // A row whose view was destroyed waits on the free list.
            if (core.by_key.get(view_key) != @as(u32, @intCast(index))) continue;
            const keys = tape.nodes.items(.key);
            for (keys, 0..) |element_key, n| {
                if (element_key != Tape.hashKey(parentKey(core, @intCast(index), @intCast(n)), target.id, 0)) continue;
                if (target.in != .none and !isInside(core, @intCast(index), @intCast(n), target.in)) continue;
                if (found != null) return error.AmbiguousTarget;
                var rect = tape.nodes.items(.rect)[n];
                const origin = originAround(core, @intCast(index), @intCast(n));
                const moved = hit.shift(tape, @intCast(n), core.scene.scale);
                rect.x += origin.x - moved.x;
                rect.y += origin.y - moved.y;
                found = .{ .key = element_key, .view = view_key, .rect = rect };
            }
        }
        return found orelse error.TargetNotFound;
    }

    /// Moves the pointer to the middle of the element, then presses and
    /// releases the left button there.
    pub fn click(driver: *Driver, target: Target) !void {
        const found = try driver.find(target);
        try driver.clickAt(target, .{ .x = found.rect.w / 2, .y = found.rect.h / 2 });
    }

    /// Moves the pointer to the point `offset` from the top-left corner of
    /// the element, then presses and releases the left button there. Two
    /// clicks at one point count as a double click, unless the harness
    /// clock moves on between them.
    pub fn clickAt(driver: *Driver, target: Target, offset: geometry.Point) !void {
        const corner = (try driver.find(target)).rect;
        const at: geometry.Point = .{ .x = corner.x + offset.x, .y = corner.y + offset.y };
        try driver.act(&.{
            .{ .pointer_move = at },
            .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
            .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
        });
    }

    /// Moves the pointer to the middle of the element, then presses and
    /// releases button `which` there. Presses that follow soon enough on the same
    /// element count up to a double and a triple click.
    pub fn clickWith(driver: *Driver, target: Target, which: input.Event.Button) !void {
        const at = (try driver.find(target)).center();
        try driver.act(&.{
            .{ .pointer_move = at },
            .{ .pointer_button = .{ .position = at, .button = which, .pressed = true } },
            .{ .pointer_button = .{ .position = at, .button = which, .pressed = false } },
        });
    }

    /// Presses the left button in the middle of the element, moves the
    /// pointer by `by` in `steps` equal moves, and releases it there. The
    /// end may lie outside the window.
    pub fn drag(driver: *Driver, target: Target, by: geometry.Point, steps: u32) !void {
        const found = try driver.find(target);
        try driver.dragAt(target, .{ .x = found.rect.w / 2, .y = found.rect.h / 2 }, by, steps);
    }

    /// Presses the left button at the point `offset` from the top-left
    /// corner of the element, moves the pointer by `by` in `steps` equal
    /// moves, and releases it there. The end may lie outside the window.
    pub fn dragAt(driver: *Driver, target: Target, offset: geometry.Point, by: geometry.Point, steps: u32) !void {
        const corner = (try driver.find(target)).rect;
        const from: geometry.Point = .{ .x = corner.x + offset.x, .y = corner.y + offset.y };
        try driver.act(&.{
            .{ .pointer_move = from },
            .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        });
        var step: u32 = 1;
        while (step <= steps) : (step += 1) {
            const part = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(steps));
            try driver.moveTo(.{ .x = from.x + (by.x * part), .y = from.y + (by.y * part) });
        }
        try driver.release();
    }

    /// Moves the pointer to `at`, in the window's logical pixels, which may
    /// lie outside the window while a button is held.
    pub fn moveTo(driver: *Driver, at: geometry.Point) !void {
        try driver.act(&.{.{ .pointer_move = at }});
    }

    /// The shape the window has the platform give the pointer now.
    pub fn cursor(driver: *const Driver) backend.Cursor {
        return driver.window.core.pointer.shape;
    }

    /// Moves the pointer to the middle of the element.
    pub fn hover(driver: *Driver, target: Target) !void {
        const at = (try driver.find(target)).center();
        try driver.act(&.{.{ .pointer_move = at }});
    }

    /// Moves the pointer to the middle of the element and presses the left
    /// button there, and holds it until `release`.
    pub fn press(driver: *Driver, target: Target) !void {
        const at = (try driver.find(target)).center();
        try driver.act(&.{
            .{ .pointer_move = at },
            .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        });
    }

    /// Releases the left button where the pointer is.
    pub fn release(driver: *Driver) !void {
        try driver.act(&.{.{ .pointer_button = .{ .position = driver.pointer, .button = .left, .pressed = false } }});
    }

    /// Moves the pointer out of the window.
    pub fn leave(driver: *Driver) !void {
        try driver.act(&.{.pointer_leave});
    }

    /// Scrolls by `delta` with the pointer in the middle of the element.
    pub fn scroll(driver: *Driver, target: Target, delta: geometry.Point) !void {
        const at = (try driver.find(target)).center();
        try driver.act(&.{.{ .scroll = .{ .position = at, .delta = delta } }});
    }

    /// Presses and releases a key, written as a keymap writes it:
    /// `"ctrl+shift+tab"`. With no modifier held, a key that types a
    /// character types it right after the press, as a platform reports the
    /// text of a press: `"space"` types a space. With a modifier held it
    /// types nothing, since what it would type depends on the layout.
    ///
    /// With a modifier held, the platform first reports the modifiers held
    /// and, after the release, none, as a compositor does when the
    /// modifier keys go down before the key and up after it.
    pub fn key(driver: *Driver, comptime spec: []const u8) !void {
        const keystroke = comptime keystrokeOf(spec);
        const down: input.Event = .{ .key = .{ .keystroke = keystroke, .pressed = true, .repeat = false } };
        const up: input.Event = .{ .key = .{ .keystroke = keystroke, .pressed = false, .repeat = false } };
        const held: input.Event = .{ .modifiers = keystroke.mods };
        const none: input.Event = .{ .modifiers = .{} };
        if (comptime typedBy(keystroke)) |typed| {
            try driver.act(&.{ down, .{ .text = .init(typed) }, up });
        } else if (comptime keystroke.mods == input.Mods{}) {
            try driver.act(&.{ down, up });
        } else {
            try driver.act(&.{ held, down, up, none });
        }
    }

    /// Presses a key, written as `key` writes it, and holds it until
    /// `keyUp`. The platform reports the modifiers first, and no text.
    pub fn keyDown(driver: *Driver, comptime spec: []const u8) !void {
        const keystroke = comptime keystrokeOf(spec);
        try driver.act(&.{
            .{ .modifiers = keystroke.mods },
            .{ .key = .{ .keystroke = keystroke, .pressed = true, .repeat = false } },
        });
    }

    /// Releases a key that `keyDown` pressed, written the same way. The
    /// modifiers it names stay held until `setModifiers` lets them go.
    pub fn keyUp(driver: *Driver, comptime spec: []const u8) !void {
        const keystroke = comptime keystrokeOf(spec);
        try driver.act(&.{.{ .key = .{ .keystroke = keystroke, .pressed = false, .repeat = false } }});
    }

    /// Reports `mods` as the modifier keys held, as a platform does when
    /// one goes down or up.
    pub fn setModifiers(driver: *Driver, mods: input.Mods) !void {
        try driver.act(&.{.{ .modifiers = mods }});
    }

    /// Gives the keyboard's focus to the element, as a tool that reads the
    /// window does, and runs the bodies that asked to hear of it. Fails with
    /// `error.NotFocusable` when the element does not take the focus.
    pub fn focus(driver: *Driver, target: Target) !void {
        const found = try driver.find(target);
        const start = driver.harness.counter.allocations;
        const core = &driver.window.core;
        core.focus_request = .{ .focus = .{ .view = found.view, .element = found.key } };
        try keyboard_focus.settle(core);
        if (!try driver.isFocused(target)) return error.NotFocusable;
        try driver.settleFrom(start);
    }

    /// Reports that the window took the keyboard's focus, or lost it to
    /// another window, as a platform does.
    pub fn setWindowFocused(driver: *Driver, is_focused: bool) !void {
        try driver.act(&.{.{ .focus = is_focused }});
    }

    /// Commits `text` as an input method would, in pieces that each fit an
    /// event and never split a character.
    pub fn typeText(driver: *Driver, text: []const u8) !void {
        const start = driver.harness.counter.allocations;
        var rest = text;
        while (rest.len > 0) {
            var len = @min(rest.len, @typeInfo(@FieldType(input.Event.Text, "bytes")).array.len);
            while (len < rest.len and (rest[len] & 0xc0) == 0x80) len -= 1;
            try driver.window.dispatch(.{ .text = .init(rest[0..len]) });
            rest = rest[len..];
        }
        try driver.settleFrom(start);
    }

    /// Hands the events to the window, then runs frames until it settles.
    pub fn act(driver: *Driver, events: []const input.Event) !void {
        const start = driver.harness.counter.allocations;
        for (events) |event| {
            switch (event) {
                .pointer_move => |at| driver.pointer = at,
                .pointer_button => |pressed| driver.pointer = pressed.position,
                .scroll => |scroll_event| driver.pointer = scroll_event.position,
                .scroll_from => |scroll_event| driver.pointer = scroll_event.position,
                else => {},
            }
            try driver.window.dispatch(event);
        }
        try driver.settleFrom(start);
    }

    /// Runs frames until the window has nothing left to draw.
    /// Fails with `error.FrameLoop` when the window still has something to
    /// draw after `max_frames` frames.
    pub fn settle(driver: *Driver) !void {
        try driver.settleFrom(driver.harness.counter.allocations);
    }

    fn settleFrom(driver: *Driver, start: usize) !void {
        driver.last = .{};
        const told = driver.window.accessibility.nodes;
        defer driver.last.accessibility_nodes = driver.window.accessibility.nodes - told;
        while (driver.window.needsFrame()) {
            if (driver.last.frames == max_frames) return error.FrameLoop;
            try driver.window.frame();
            driver.last.frames += 1;
            driver.last.stats = driver.window.core.stats;
        }
        driver.last.allocations = driver.harness.counter.allocations - start;
    }

    /// What the frames of the last action did.
    pub fn lastFrame(driver: *const Driver) Frame {
        return driver.last;
    }

    /// Every record the window draws, in order, in window coordinates. The
    /// caller frees the result.
    pub fn records(driver: *const Driver, gpa: Allocator) Allocator.Error![]Record {
        return driver.window.renderer.records(gpa);
    }

    /// How far the scroll container `target` names has moved its children
    /// up and to the left, as the last frame left it. Zero for an element
    /// that does not scroll.
    pub fn scrollOffset(driver: *const Driver, target: Target) FindError!geometry.Point {
        const wanted = (try driver.find(target)).key;
        for (driver.window.core.views.items(.tape)) |*tape| {
            const clip = tape.clipByKey(wanted) orelse continue;
            return tape.clips.items[clip].offset;
        }
        return .{};
    }

    /// Whether the element `target` names has the keyboard's focus.
    pub fn isFocused(driver: *const Driver, target: Target) FindError!bool {
        const focused = driver.window.core.focused orelse return false;
        return focused.element == (try driver.find(target)).key;
    }

    /// The text the window's bodies last put on `selection`, when they put
    /// any there since the last call, which is what the app hands the
    /// platform after an event.
    pub fn takeCopy(driver: *Driver, selection: input.Selection) ?[]const u8 {
        return driver.window.core.text_input.takeCopy(selection);
    }

    /// Answers the paste of `selection` that a body asked for, with `text`,
    /// as a platform does once the text has arrived, then runs frames until
    /// the window settles. Fails with `error.PasteNotRequested` when no body
    /// asked for one since the last.
    pub fn paste(driver: *Driver, selection: input.Selection, text: []const u8) !void {
        if (!driver.window.core.text_input.takePasteRequest(selection)) return error.PasteNotRequested;
        try driver.act(&.{.{ .paste = .{ .selection = selection, .text = text } }});
    }

    /// Passes when a view the window shows declares a text whose bytes are
    /// `wanted`, as its last render left it, whether or not the text is
    /// scrolled into view. Otherwise prints every text the window declares
    /// and fails with `error.TestExpectedText`.
    pub fn expectText(driver: *const Driver, wanted: []const u8) error{TestExpectedText}!void {
        if (driver.isShowing(wanted)) return;
        std.testing.failPrint("\n====== expected a text that reads: =====\n", .{});
        std.testing.failPrintWithVisibleNewlines(wanted);
        std.testing.failPrint("\n====== the window declares: ============\n", .{});
        var texts: Texts = .{ .core = &driver.window.core };
        while (texts.next()) |bytes| {
            std.testing.failPrintWithVisibleNewlines(bytes);
            std.testing.failPrint("\n", .{});
        }
        std.testing.failPrint("========================================\n", .{});
        return error.TestExpectedText;
    }

    /// Passes when no view the window shows declares a text whose bytes are
    /// `unwanted`. Otherwise prints it and fails with
    /// `error.TestUnexpectedText`.
    pub fn expectNoText(driver: *const Driver, unwanted: []const u8) error{TestUnexpectedText}!void {
        if (!driver.isShowing(unwanted)) return;
        std.testing.failPrint("\n====== expected no text that reads: ====\n", .{});
        std.testing.failPrintWithVisibleNewlines(unwanted);
        std.testing.failPrint("\n========================================\n", .{});
        return error.TestUnexpectedText;
    }

    fn isShowing(driver: *const Driver, wanted: []const u8) bool {
        var texts: Texts = .{ .core = &driver.window.core };
        while (texts.next()) |bytes| {
            if (std.mem.eql(u8, bytes, wanted)) return true;
        }
        return false;
    }

    /// Says that a tool such as a screen reader starts listening to the
    /// window, then runs frames until it settles. Every view renders once
    /// for it, and the window's provider then holds the whole tree.
    pub fn enableAccessibility(driver: *Driver) !void {
        driver.window.accessibility.listen(true);
        try driver.settle();
    }

    /// Says that the tool stops listening, then runs frames until the window
    /// settles. The provider forgets the tree.
    pub fn disableAccessibility(driver: *Driver) !void {
        driver.window.accessibility.listen(false);
        try driver.settle();
    }

    /// Asks the node `target` names to do `action`, as a screen reader does,
    /// then runs frames until the window settles. Fails as `find` does when
    /// no node of the tree, or more than one, has that role and name.
    pub fn invoke(driver: *Driver, target: Accessible, action: accessibility.Action) !void {
        const start = driver.harness.counter.allocations;
        try driver.window.accessibility.ask(.{ .target = try driver.findAccessible(target), .action = action });
        try driver.settleFrom(start);
    }

    /// The node `target` names in the tree the window's provider holds.
    pub fn findAccessible(driver: *const Driver, target: Accessible) FindError!accessibility.Id {
        const tree = &driver.window.accessibility.tree;
        var found: ?accessibility.Id = null;
        try findIn(tree, tree.root orelse return error.TargetNotFound, target, &found);
        return found orelse error.TargetNotFound;
    }

    /// Fails unless the tree the window's provider holds prints as
    /// `expected`, as `accessibility.Tree.format` prints it: a node to a
    /// line with its role, its name, its states, its box in the window and
    /// its actions.
    pub fn expectAccessible(driver: *const Driver, expected: []const u8) !void {
        var printed: Io.Writer.Allocating = .init(driver.harness.gpa);
        defer printed.deinit();
        try printed.writer.print("{f}", .{&driver.window.accessibility.tree});
        try std.testing.expectEqualStrings(expected, printed.written());
    }
};

fn findIn(tree: *const accessibility.Tree, id: accessibility.Id, target: Accessible, found: *?accessibility.Id) FindError!void {
    const node = tree.get(id) orelse return;
    if (node.role == target.role and std.mem.eql(u8, node.name, target.name)) {
        if (found.* != null) return error.AmbiguousTarget;
        found.* = id;
    }
    for (node.children) |child| try findIn(tree, child, target, found);
}

/// The bytes of every text that a mounted view declared when it last
/// rendered, view by view in the order of their rows. An iterator with a
/// `next`, as `std.mem.TokenIterator` is.
const Texts = struct {
    core: *const Core,
    view: usize = 0,
    text: usize = 0,

    fn next(texts: *Texts) ?[]const u8 {
        const views = texts.core.views.slice();
        while (texts.view < views.len) : ({
            texts.view += 1;
            texts.text = 0;
        }) {
            // A row whose view was destroyed waits on the free list.
            if (texts.core.by_key.get(views.items(.key)[texts.view]) != @as(u32, @intCast(texts.view))) continue;
            const tape = &views.items(.tape)[texts.view];
            if (texts.text < tape.texts.items.len) {
                texts.text += 1;
                return tape.textBytes(tape.texts.items[texts.text - 1]);
            }
        }
        return null;
    }
};

/// The text a press of `keystroke` types: the key's character when no
/// modifier is held, and nothing for a key with a name or with a modifier.
/// The keystroke that `spec` writes as a keymap writes one.
fn keystrokeOf(comptime spec: []const u8) input.Keystroke {
    return input.keymap(.{.{ spec, input.actions.activate }})[0].keystroke;
}

fn typedBy(comptime keystroke: input.Keystroke) ?[]const u8 {
    if (@backingInt(keystroke.mods) != 0) return null;
    const code_point = @backingInt(keystroke.key);
    if (code_point == 0 or code_point > 0x10ffff) return null;
    var buffer: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(@intCast(code_point), &buffer) catch return null;
    const typed = buffer[0..len].*;
    return &typed;
}

/// The key that element `node` of view `index` hashed its own key from.
fn parentKey(core: *const Core, index: u32, node: u32) Tape.Key {
    const tape = &core.views.items(.tape)[index];
    const parent = tape.nodes.items(.parent)[node];
    if (parent != node) return tape.nodes.items(.key)[parent];
    return core.views.items(.key)[index];
}

/// Whether an element around element `node` of view `index`, or around the
/// slots of its view and the views above, was declared with `id`.
fn isInside(core: *const Core, index: u32, node: u32, id: Tape.Id) bool {
    var view = index;
    var at = node;
    while (true) {
        const parents = core.views.items(.tape)[view].nodes.items(.parent);
        if (parents[at] != at) {
            at = parents[at];
        } else if (view == Core.root) {
            return false;
        } else {
            at = core.views.items(.slot)[view];
            view = core.views.items(.parent)[view];
        }
        if (core.views.items(.tape)[view].nodes.items(.key)[at] == Tape.hashKey(parentKey(core, view, at), id, 0)) return true;
    }
}

/// Where view `index` draws in the window: the content box of its slot,
/// where the scroll containers around the slot move it.
/// Where the coordinates of element `n` of view `index` start in the
/// window: its view's origin, but along an axis where the window places a
/// `fixed` element around it, the window's own. A view mounted in another
/// hands such an element out to the root, which draws it against the
/// window there, as `scene.placeProxy` places it and hit testing finds it.
fn originAround(core: *const Core, index: u32, n: u32) geometry.Point {
    var origin = originOf(core, index);
    const tape = &core.views.items(.tape)[index];
    const scratch = tape.positionScratch() orelse return origin;
    const ends = tape.nodes.items(.end);
    for (scratch.lifts.items) |lift| {
        if (lift.node > n) break;
        if (lift.proxy != position.none or !lift.is_fixed or n >= ends[lift.node]) continue;
        if (!lift.is_static[0]) origin.x = 0;
        if (!lift.is_static[1]) origin.y = 0;
    }
    return origin;
}

fn originOf(core: *const Core, index: u32) geometry.Point {
    if (index == Core.root) return .{};
    const views = core.views.slice();
    const parent = views.items(.parent)[index];
    const slot = views.items(.slot)[index];
    const tape = &views.items(.tape)[parent];
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[slot];
    const padding = nodes.items(.layout)[slot].padding;
    const moved = hit.shift(tape, slot, core.scene.scale);
    const above = originOf(core, parent);
    return .{ .x = above.x + rect.x + padding.left - moved.x, .y = above.y + rect.y + padding.top - moved.y };
}

const testing = std.testing;
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const look = struct {
    const fill: Color = .rgb(0x2563eb);
    const hover: Color = .rgb(0x1d4ed8);
    const pressed: Color = .rgb(0x1e40af);
    const ring: Color = .rgb(0x93c5fd);
};

/// The button of the design's usage, drawn as a box until text lands.
fn button(ui: *Ui, id: Tape.Id) bool {
    const node = ui.open(.{
        .id = id,
        .width = .{ .fixed = 60 },
        .height = .{ .fixed = 24 },
        .radius = .all(6),
        .background = look.fill,
        .hover = .{ .background = look.hover },
        .active = .{ .background = look.pressed },
        .focus = .{ .border_color = look.ring },
        .border = .{ .widths = .all(1), .color = look.fill },
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    return ui.wasClicked(node);
}

/// A counter for each row, and a total above them, kept by the app.
const Counts = struct {
    rows: [3]u32 = @splat(0),
    renders: [4]u32 = @splat(0),
    typed: [64]u8 = undefined,
    typed_len: usize = 0,
    /// Pieces of typed text that were not whole UTF-8.
    broken: u32 = 0,
};

/// A bar as wide as the total, and three rows that are views, each with an
/// increment button and a bar as wide as its count.
const Board = struct {
    pub const Props = struct { counts: *Counts };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const counts = props.counts;
        counts.renders[3] += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(8), .gap = 4 });
        defer ui.close(page);
        var total: u32 = 0;
        for (counts.rows) |count| total += count;
        ui.close(ui.open(.{ .id = .named("total"), .width = .{ .fixed = @floatFromInt(10 * total) }, .height = .{ .fixed = 8 }, .background = .rgb(0x111111) }));
        for (0..counts.rows.len) |row| {
            _ = ui.mount(Row, .{ .counts = counts, .row = @intCast(row), .count = counts.rows[row] }, .{ .id = .index(row), .width = .fill });
        }
    }

    const Row = struct {
        pub const Props = struct { counts: *Counts, row: u8, count: u32 };

        pub fn render(_: *Row, ui: *Ui, props: Row.Props) !void {
            props.counts.renders[props.row] += 1;
            const line = ui.open(.{ .direction = .row, .gap = 4 });
            defer ui.close(line);
            if (button(ui, .named("increment"))) props.counts.rows[props.row] += 1;
            const entry = ui.open(.{ .id = .named("field"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 24 }, .focusable = true });
            defer ui.close(entry);
            if (ui.typedText(entry)) |text| {
                if (!std.unicode.utf8ValidateSlice(text)) props.counts.broken += 1;
                @memcpy(props.counts.typed[props.counts.typed_len..][0..text.len], text);
                props.counts.typed_len += text.len;
            }
            ui.close(ui.open(.{ .width = .{ .fixed = @floatFromInt(10 * props.count) }, .height = .{ .fixed = 24 }, .background = .rgb(0x222222) }));
        }
    };
};

test "a click on a row's button counts, shows in the next frame, and runs only the path and what reads the count" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var counts: Counts = .{};
    const w = try harness.openWindow(Board, .{ .counts = &counts }, .{ .size = .{ .w = 300, .h = 200 } });

    try w.click(.{ .id = .named("increment"), .in = .index(1) });
    try testing.expectEqual([3]u32{ 0, 1, 0 }, counts.rows);
    try testing.expectEqual(10, (try w.find(.{ .id = .named("total") })).rect.w);
    // The event pass ran the board and the second row. The render ran the
    // board, which mounts the rows, and only the second row's props changed.
    const frame = w.lastFrame();
    try testing.expectEqual(1, frame.frames);
    try testing.expectEqual(2, frame.stats.event_views);
    try testing.expectEqual(2, frame.stats.views_rendered);
    try testing.expectEqual([4]u32{ 1, 3, 1, 3 }, counts.renders);
}

test "the harness finds an element by id, inside another, and says when an id is missing or names several" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var counts: Counts = .{};
    const w = try harness.openWindow(Board, .{ .counts = &counts }, .{ .size = .{ .w = 300, .h = 200 } });

    // Each row is 24 tall and 4 apart, under the total, from y = 8.
    try testing.expectEqual(geometry.Rect{ .x = 8, .y = 48, .w = 60, .h = 24 }, (try w.find(.{ .id = .named("increment"), .in = .index(1) })).rect);
    try testing.expectEqual(geometry.Rect{ .x = 72, .y = 76, .w = 40, .h = 24 }, (try w.find(.{ .id = .named("field"), .in = .index(2) })).rect);
    try testing.expectError(error.AmbiguousTarget, w.find(.{ .id = .named("increment") }));
    try testing.expectError(error.TargetNotFound, w.find(.{ .id = .named("decrement") }));
    try testing.expectError(error.TargetNotFound, w.find(.{ .id = .named("increment"), .in = .index(7) }));
}

/// A view that holds a box fixed at the window's corner, as large as the
/// window, which counts the clicks it takes.
const Pinned = struct {
    pub const Props = struct { clicks: *u32 };

    pub fn render(_: *Pinned, ui: *Ui, props: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        const box = ui.open(.{
            .id = .named("pinned"),
            .position = .fixed,
            .inset = &.{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 } },
            .width = .{ .percent = 1 },
            .height = .{ .percent = 1 },
            .clickable = true,
            .background = .rgb(0xff8000),
        });
        ui.close(box);
        if (ui.wasClicked(box)) props.clicks.* += 1;
    }
};

/// A column whose first box is 60 high, then the slot of a `Pinned`.
const Below = struct {
    pub const Props = struct { clicks: *u32 };

    pub fn render(_: *Below, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 60 } }));
        _ = ui.mount(Pinned, .{ .clicks = props.clicks }, .{ .id = .named("slot") });
    }
};

test "the harness finds a fixed element of a nested view where it paints and takes the pointer" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var clicks: u32 = 0;
    const driver = try harness.openWindow(Below, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 100 } });
    const window: geometry.Rect = .{ .w = 200, .h = 100 };
    try testing.expectEqual(window, (try driver.find(.{ .id = .named("pinned") })).rect);
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var painted: ?geometry.Rect = null;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, Color.rgb(0xff8000))) painted = record.rect;
    }
    try testing.expectEqual(window, painted.?);
    try driver.clickAt(.{ .id = .named("pinned") }, .{ .x = 10, .y = 10 });
    try testing.expectEqual(1, clicks);
}

test "hover and press change the records of one element and run no body and no layout" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var counts: Counts = .{};
    const w = try harness.openWindow(Board, .{ .counts = &counts }, .{ .size = .{ .w = 300, .h = 200 } });
    const gpa = testing.allocator;
    const rest = try w.records(gpa);
    defer gpa.free(rest);

    try w.hover(.{ .id = .named("increment"), .in = .index(0) });
    try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, w.lastFrame().stats);
    const hovered = try w.records(gpa);
    defer gpa.free(hovered);
    try w.press(.{ .id = .named("increment"), .in = .index(0) });
    // The press wrote the active look and gave the button the focus, which
    // is two writes of one record.
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, w.lastFrame().stats);
    const pressed = try w.records(gpa);
    defer gpa.free(pressed);

    var changed: usize = 0;
    for (rest, hovered, pressed) |a, b, c| {
        if (std.meta.eql(a, b) and std.meta.eql(b, c)) continue;
        changed += 1;
        try testing.expectEqual(look.hover, b.color);
        try testing.expectEqual(look.pressed, c.color);
        try testing.expectEqual(look.ring, c.border_color);
    }
    try testing.expectEqual(1, changed);
    try testing.expectEqual([4]u32{ 1, 1, 1, 1 }, counts.renders);

    // Released off the button: no click, and the look goes back to rest
    // except for the focus.
    try w.leave();
    try w.release();
    try testing.expectEqual([3]u32{ 0, 0, 0 }, counts.rows);
    try testing.expect(try w.isFocused(.{ .id = .named("increment"), .in = .index(0) }));
}

test "keys walk the focus and activate a button, and typed text reaches the focused field" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var counts: Counts = .{};
    const w = try harness.openWindow(Board, .{ .counts = &counts }, .{ .size = .{ .w = 300, .h = 200 } });

    try w.key("tab");
    try testing.expect(try w.isFocused(.{ .id = .named("increment"), .in = .index(0) }));
    try w.key("enter");
    try testing.expectEqual([3]u32{ 1, 0, 0 }, counts.rows);
    try w.key("tab");
    try testing.expect(try w.isFocused(.{ .id = .named("field"), .in = .index(0) }));
    try w.key("shift+tab");
    try w.key("shift+tab");
    try testing.expect(try w.isFocused(.{ .id = .named("field"), .in = .index(2) }));

    // The é takes the 32nd and 33rd bytes, so it would straddle two events.
    const text = "a line longer than one event,  é!";
    try testing.expectEqual(0xc3, text[31]);
    try w.typeText(text);
    try testing.expectEqualStrings(text, counts.typed[0..counts.typed_len]);
    try testing.expectEqual(0, counts.broken);
}

test "a warm action allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var counts: Counts = .{};
    const w = try harness.openWindow(Board, .{ .counts = &counts }, .{ .size = .{ .w = 300, .h = 200 } });

    // The first of each has lists to grow.
    try w.click(.{ .id = .named("increment"), .in = .index(0) });
    try testing.expect(w.lastFrame().allocations > 0);
    try w.key("tab");
    try w.click(.{ .id = .named("increment"), .in = .index(0) });

    try w.hover(.{ .id = .named("increment"), .in = .index(2) });
    try testing.expectEqual(0, w.lastFrame().allocations);
    try w.hover(.{ .id = .named("field"), .in = .index(1) });
    try testing.expectEqual(0, w.lastFrame().allocations);
    try w.click(.{ .id = .named("increment"), .in = .index(0) });
    try testing.expectEqual(0, w.lastFrame().allocations);
    try testing.expectEqual(1, w.lastFrame().frames);
    try w.key("tab");
    try testing.expectEqual(0, w.lastFrame().allocations);
    try testing.expectEqual(3, counts.rows[0]);
}

/// Two buttons 60 by 24 side by side, 4 apart inside a row with a padding
/// of 8, that count their clicks, and a text that reads both counts.
const Pair = struct {
    pub const Props = struct { heard: *Heard };

    const Heard = struct {
        clicks: [2]u32 = @splat(0),
        /// The count of the last click on each, which a double click makes 2.
        counts: [2]u32 = @splat(0),
    };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const heard = props.heard;
        const page = ui.open(.{ .width = .fill, .height = .fill, .gap = 4 });
        defer ui.close(page);
        const row = ui.open(.{ .id = .named("row"), .direction = .row, .padding = .all(8), .gap = 4 });
        for ([_]Tape.Id{ .named("left"), .named("right") }, 0..) |id, i| {
            const node = ui.open(.{ .id = id, .width = .{ .fixed = 60 }, .height = .{ .fixed = 24 }, .clickable = true });
            ui.close(node);
            if (ui.clicked(node)) |click| {
                heard.clicks[i] += 1;
                heard.counts[i] = click.count;
            }
        }
        ui.close(row);
        ui.print("{d} and {d}", .{ heard.clicks[0], heard.clicks[1] }, .{});
    }
};

test "a click at an offset inside an element lands on what is there, and the text that shows it can be expected" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Pair.Heard = .{};
    const w = try harness.openWindow(Pair, .{ .heard = &heard }, .{ .size = .{ .w = 300, .h = 200 } });
    try w.expectText("0 and 0");

    // 10 into the second button, past the padding, the first and the gap.
    try w.clickAt(.{ .id = .named("row") }, .{ .x = 8 + 60 + 4 + 10, .y = 12 });
    try testing.expectEqual([2]u32{ 0, 1 }, heard.clicks);
    try w.expectText("0 and 1");
    try w.expectNoText("0 and 0");
    try testing.expect(!w.isShowing("1 and 1"));
    try testing.expect(!w.isShowing("0 and"));
    // Into the padding, which takes no click.
    try w.clickAt(.{ .id = .named("row") }, .{ .x = 4, .y = 12 });
    try testing.expectEqual([2]u32{ 0, 1 }, heard.clicks);
}

test "presses farther apart on the harness clock than the double-click time count from one again" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Pair.Heard = .{};
    const w = try harness.openWindow(Pair, .{ .heard = &heard }, .{ .size = .{ .w = 300, .h = 200 } });
    const left: Target = .{ .id = .named("left") };
    const time = w.window.core.pointer.multi_click.milliseconds;

    try w.click(left);
    try w.click(left);
    try testing.expectEqual(2, heard.counts[0]);
    try harness.advance(.fromMilliseconds(time - 1));
    try w.click(left);
    try testing.expectEqual(3, heard.counts[0]);
    try harness.advance(.fromMilliseconds(time + 1));
    try w.click(left);
    try testing.expectEqual(1, heard.counts[0]);
    try w.click(left);
    try testing.expectEqual(2, heard.counts[0]);
}
