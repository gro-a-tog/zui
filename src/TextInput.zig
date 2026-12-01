//! Text that reaches a window without a key, and what the window asks of
//! the platform in return: the clipboard both ways, and an input method.
//!
//! A body puts text on a selection with `Ui.copy` and asks for a paste with
//! `Ui.requestPaste`. The window keeps both requests until its owner hands
//! them to the platform, which answers a paste later with an event. The
//! pasted text, and text an input method commits, run an event pass for the
//! focused element, as typed text does in focus.zig. A paste reaches the
//! element that asked for it, and nothing when the focus has moved on.
//!
//! What an input method composes is kept here, owned, so that `Ui.preedit`
//! shows it in every render until it changes. A change runs the view of the
//! element it belongs to, and no other. A focusable element that takes text
//! reports its caret with `Ui.reportCaret` each time its view renders, and
//! the input method is on while that element has the focus.
//!
//! The state is a struct of unmanaged lists with `empty` and `deinit(gpa)`,
//! as std/zig/Ast.zig keeps its lists, and the functions that change it take
//! the window, as those of Pointer.zig do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const event_pass = @import("event_pass.zig");
const focus = @import("focus.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Ref = Pointer.Ref;
const Rect = geometry.Rect;
const TextInput = @This();

/// The text bodies last put on each selection.
copied: std.EnumArray(input.Selection, std.ArrayList(u8)) = .initFill(.empty),
/// The selections whose text the owner has not handed the platform yet.
copies: std.EnumSet(input.Selection) = .empty,
/// The element that asked for a paste of each selection, until the text
/// arrives.
paste_targets: std.EnumArray(input.Selection, ?Ref) = .initFill(null),
/// The pastes the owner has not asked the platform for yet.
pastes: std.EnumSet(input.Selection) = .empty,
/// What an input method composes, in the element `composing`.
preedit: std.ArrayList(u8) = .empty,
preedit_cursor: ?input.Preedit.Span = null,
composing: ?Ref = null,
/// The caret the focused element reported the last time its view
/// rendered.
caret: ?Caret = null,
/// Text that the event pass under way delivers.
delivering: ?Received = null,

pub const empty: TextInput = .{};

pub fn deinit(text_input: *TextInput, gpa: Allocator) void {
    for (&text_input.copied.values) |*text| text.deinit(gpa);
    text_input.preedit.deinit(gpa);
    text_input.* = undefined;
}

/// Keeps a copy of `text` for `selection`, for the owner to hand the
/// platform.
pub fn copy(text_input: *TextInput, gpa: Allocator, selection: input.Selection, text: []const u8) Allocator.Error!void {
    const kept = text_input.copied.getPtr(selection);
    kept.clearRetainingCapacity();
    try kept.appendSlice(gpa, text);
    text_input.copies.insert(selection);
}

/// The text a body put on `selection` since the last call, or null. It
/// is good until the next `copy`.
pub fn takeCopy(text_input: *TextInput, selection: input.Selection) ?[]const u8 {
    if (!text_input.copies.contains(selection)) return null;
    text_input.copies.remove(selection);
    return text_input.copied.getPtrConst(selection).items;
}

/// Whether a body asked for a paste of `selection` since the last call.
pub fn takePasteRequest(text_input: *TextInput, selection: input.Selection) bool {
    defer text_input.pastes.remove(selection);
    return text_input.pastes.contains(selection);
}

/// What the input method needs to know now: the caret of the focused
/// element, as the last frame placed it. Null turns it off.
pub fn textInput(text_input: *const TextInput) ?input.TextInput {
    const caret = text_input.caret orelse return null;
    return .{ .element = caret.ref.element, .caret = caret.placed orelse return null };
}

/// A caret that a body reported.
pub const Caret = struct {
    ref: Ref,
    /// The `renders` count of the element's view when the body reported it.
    /// A view that rendered again without reporting it no longer has it.
    renders: u32,
    /// In logical pixels from the element's top-left corner.
    rect: Rect,
    /// In logical pixels of the window, as the last frame placed it.
    placed: ?Rect = null,
};

/// Text that an event pass delivers, longer than a `Delivery` holds.
pub const Received = struct {
    kind: Kind,
    target: Tape.Key,
    bytes: []const u8,

    pub const Kind = enum { commit, paste };
};

/// The action whose event pass carries `delivering`. No keymap binds
/// it. It stands in for a `Delivery` that holds a slice, which
/// event_pass.zig does not have yet.
const carrier: input.Action = .named("zui.text_input.carrier");

/// The text of `kind` that the event pass under way delivers to the element
/// with key `key`, or null.
pub fn received(core: *const Core, kind: Received.Kind, key: Tape.Key) ?[]const u8 {
    const delivery = core.delivery orelse return null;
    if (delivery != .action or delivery.action != carrier) return null;
    const text = core.text_input.delivering orelse return null;
    if (text.kind != kind or text.target != key) return null;
    return text.bytes;
}

/// Asks for a paste of `selection` for the focused element. Nothing happens
/// while no element has the focus.
pub fn requestPaste(core: *Core, selection: input.Selection) void {
    const focused = core.focused orelse return;
    core.text_input.paste_targets.set(selection, focused);
    core.text_input.pastes.insert(selection);
}

/// The text of a selection arrived. It reaches the element that asked for
/// it, if that element still has the focus.
pub fn paste(core: *Core, pasted: input.Event.Paste) Allocator.Error!void {
    const targets = &core.text_input.paste_targets;
    const target = targets.get(pasted.selection) orelse return;
    targets.set(pasted.selection, null);
    if (!std.meta.eql(core.focused, target) or pasted.text.len == 0) return;
    try deliver(core, target, .paste, pasted.text);
}

/// An input method committed `text`. It ends the composition, and reaches
/// the focused element as typed text does.
pub fn commit(core: *Core, text: []const u8) Allocator.Error!void {
    endComposition(core);
    if (text.len == 0) return;
    if (text.len <= @typeInfo(@FieldType(input.Event.Text, "bytes")).array.len) return focus.commitText(core, .init(text));
    const target = core.focused orelse return;
    try deliver(core, target, .commit, text);
}

/// Runs an event pass for the element `target` that brings it `bytes`.
fn deliver(core: *Core, target: Ref, kind: Received.Kind, bytes: []const u8) Allocator.Error!void {
    const at = Pointer.locate(core, target) orelse return;
    core.text_input.delivering = .{ .kind = kind, .target = target.element, .bytes = bytes };
    defer core.text_input.delivering = null;
    try event_pass.run(core, at.view, .{ .action = carrier });
}

/// What an input method composes changed. The text belongs to the focused
/// element, and its view runs to show it, as does the view of the element
/// that had the text before. Empty text ends the composition.
pub fn setPreedit(core: *Core, preedit: input.Preedit) Allocator.Error!void {
    const state = &core.text_input;
    const owner = if (preedit.text.len == 0) null else core.focused;
    const ref = owner orelse return endComposition(core);
    if (std.meta.eql(owner, state.composing) and std.meta.eql(preedit.cursor, state.preedit_cursor) and
        std.mem.eql(u8, preedit.text, state.preedit.items)) return;
    state.preedit.clearRetainingCapacity();
    try state.preedit.appendSlice(core.gpa, preedit.text);
    if (state.composing) |before| {
        if (!std.meta.eql(before, ref)) runViewOf(core, before);
    }
    state.composing = ref;
    state.preedit_cursor = preedit.cursor;
    runViewOf(core, ref);
}

/// Forgets what the input method composes, and runs the view of the element
/// that showed it.
fn endComposition(core: *Core) void {
    const state = &core.text_input;
    const before = state.composing orelse return;
    state.composing = null;
    state.preedit.clearRetainingCapacity();
    state.preedit_cursor = null;
    runViewOf(core, before);
}

/// Marks the view of the element `ref` to render, if it is still there.
fn runViewOf(core: *Core, ref: Ref) void {
    const index = core.by_key.get(ref.view) orelse return;
    core.invalidate(index);
}

/// What the input method composes in the element with key `key`, or null.
/// The text is good until the composition changes.
pub fn preeditOf(core: *const Core, key: Tape.Key) ?input.Preedit {
    const state = &core.text_input;
    const owner = state.composing orelse return null;
    if (owner.element != key) return null;
    return .{ .text = state.preedit.items, .cursor = state.preedit_cursor };
}

/// The element `key` of view `index` reported its caret at `rect`, from its
/// top-left corner. Only the focused element's caret counts.
pub fn reportCaret(core: *Core, index: u32, key: Tape.Key, rect: Rect) void {
    const focused = core.focused orelse return;
    const view_key = core.views.items(.key)[index];
    if (focused.element != key or focused.view != view_key) return;
    core.text_input.caret = .{ .ref = focused, .renders = core.views.items(.renders)[index], .rect = rect };
}

/// What the focus moving does: a composition ends with its element, and the
/// caret goes until the element that has the focus now reports its own.
pub fn focusChanged(core: *Core) void {
    core.text_input.caret = null;
    endComposition(core);
}

/// What a frame does once it has painted: places the caret in the window,
/// or forgets it when its element lost the focus or its view stopped
/// reporting it.
pub fn afterPaint(core: *Core) void {
    const state = &core.text_input;
    const caret = if (state.caret) |*caret| caret else return;
    const index = core.by_key.get(caret.ref.view);
    const at = if (index != null and core.views.items(.renders)[index.?] == caret.renders and std.meta.eql(core.focused, caret.ref))
        Pointer.locate(core, caret.ref)
    else
        null;
    const found = at orelse {
        state.caret = null;
        return;
    };
    const element = placedRect(core, found);
    caret.placed = .{ .x = element.x + caret.rect.x, .y = element.y + caret.rect.y, .w = caret.rect.w, .h = caret.rect.h };
}

/// Where the element at `at` is in the window, as the last frame laid it out
/// and the scroll containers around it moved it.
fn placedRect(core: *const Core, at: hit.Hit) Rect {
    const views = core.views.slice();
    const tape = &views.items(.tape)[at.view];
    const node = tape.targets.items[at.target].node;
    var rect = tape.nodes.items(.rect)[node];
    var moved = hit.shift(tape, node, core.scene.scale);
    var index = at.view;
    while (index != Core.root) {
        rect.x -= moved.x;
        rect.y -= moved.y;
        const parent = views.items(.parent)[index];
        const slot = views.items(.slot)[index];
        const outer = &views.items(.tape)[parent];
        const nodes = outer.nodes.slice();
        const padding = nodes.items(.layout)[slot].padding;
        rect.x += nodes.items(.rect)[slot].x + padding.left;
        rect.y += nodes.items(.rect)[slot].y + padding.top;
        moved = hit.shift(outer, slot, core.scene.scale);
        index = parent;
    }
    rect.x -= moved.x;
    rect.y -= moved.y;
    return rect;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// What the views of these tests saw.
const Log = struct {
    runs: [256]u32 = @splat(0),
    /// What a copy puts on the clipboard.
    selected: []const u8 = "",
    pasted: std.ArrayList(u8) = .empty,
    pastes: u32 = 0,
    typed: std.ArrayList(u8) = .empty,
    /// The preedit field b showed the last time its view rendered.
    preedit: std.ArrayList(u8) = .empty,
    preedit_cursor: ?input.Preedit.Span = null,
    /// Whether field a reports a caret.
    a_takes_text: bool = true,

    fn deinit(log: *Log) void {
        log.pasted.deinit(testing.allocator);
        log.typed.deinit(testing.allocator);
        log.preedit.deinit(testing.allocator);
    }
};

/// A field 80 by 20 that takes text, with its caret 10 in and 2 down. It
/// copies what the log calls selected, and pastes on the keys bound to
/// those actions, while it has the focus.
fn field(ui: *Ui, log: *Log, id: Tape.Id, takes_text: bool) void {
    const node = ui.open(.{ .id = id, .width = .{ .fixed = 80 }, .height = .{ .fixed = 20 }, .focusable = true, .clickable = true });
    defer ui.close(node);
    if (takes_text) ui.reportCaret(node, .{ .x = 10, .y = 2, .w = 1, .h = 16 });
    if (ui.isFocused(node)) {
        if (ui.wasAction(input.actions.copy)) ui.copy(.clipboard, log.selected);
        if (ui.wasAction(input.actions.paste)) ui.requestPaste(.clipboard);
    }
    if (ui.pastedText(node)) |text| {
        log.pastes += 1;
        log.pasted.appendSlice(testing.allocator, text) catch unreachable;
    }
    if (ui.typedText(node)) |text| log.typed.appendSlice(testing.allocator, text) catch unreachable;
}

/// Field a, then a view that holds field b and shows its preedit, then a
/// view that only counts its runs. The page is padded by 10.
const Page = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        props.log.runs['p'] += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 4 });
        defer ui.close(column);
        field(ui, props.log, .named("a"), props.log.a_takes_text);
        _ = ui.mount(Editor, .{ .log = props.log }, .{ .id = .named("editor"), .padding = .all(5) });
        _ = ui.mount(Other, .{ .log = props.log }, .{ .id = .named("other") });
    }

    const Editor = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Editor, ui: *Ui, props: Editor.Props) !void {
            props.log.runs['e'] += 1;
            const node = ui.open(.{ .id = .named("b"), .width = .{ .fixed = 80 }, .height = .{ .fixed = 20 }, .focusable = true, .clickable = true });
            defer ui.close(node);
            ui.reportCaret(node, .{ .x = 10, .y = 2, .w = 1, .h = 16 });
            if (ui.pastedText(node)) |text| props.log.pasted.appendSlice(testing.allocator, text) catch unreachable;
            if (ui.typedText(node)) |text| props.log.typed.appendSlice(testing.allocator, text) catch unreachable;
            if (ui.mode == .render) {
                props.log.preedit.clearRetainingCapacity();
                props.log.preedit_cursor = null;
                if (ui.preedit(node)) |preedit| {
                    props.log.preedit.appendSlice(testing.allocator, preedit.text) catch unreachable;
                    props.log.preedit_cursor = preedit.cursor;
                }
            }
        }
    };

    const Other = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Other, ui: *Ui, props: Other.Props) !void {
            props.log.runs['o'] += 1;
            ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 20 } }));
        }
    };
};

const a: Harness.Target = .{ .id = .named("a") };
const b: Harness.Target = .{ .id = .named("b") };

fn pasteEvent(text: []const u8) input.Event {
    return .{ .paste = .{ .selection = .clipboard, .text = text } };
}

test "a copy keeps the text for the platform, from an event and never from a render" {
    var log: Log = .{ .selected = "copied text" };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});
    const asked = &page.window.core.text_input;

    try page.click(a);
    try testing.expectEqual(null, asked.takeCopy(.clipboard));
    try page.key("ctrl+c");
    try testing.expectEqualStrings("copied text", asked.takeCopy(.clipboard).?);
    try testing.expectEqual(null, asked.takeCopy(.clipboard));
    try testing.expectEqual(null, asked.takeCopy(.primary));

    // The frames after the copy rendered the page and copied nothing more.
    page.window.invalidate();
    try page.settle();
    try testing.expectEqual(null, asked.takeCopy(.clipboard));
}

test "a paste reaches the element that asked for it whole, however long" {
    var log: Log = .{};
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});
    const asked = &page.window.core.text_input;

    try page.click(a);
    try page.key("ctrl+v");
    try testing.expect(asked.takePasteRequest(.clipboard));
    try testing.expect(!asked.takePasteRequest(.clipboard));
    try testing.expect(!asked.takePasteRequest(.primary));

    const long = try testing.allocator.alloc(u8, 300_000);
    defer testing.allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast(i % 26));
    try page.act(&.{pasteEvent(long)});
    try testing.expectEqual(1, log.pastes);
    try testing.expectEqualSlices(u8, long, log.pasted.items);
    // A paste is not typing.
    try testing.expectEqual(0, log.typed.items.len);

    // One request, one paste: a second answer has no one to go to.
    try page.act(&.{pasteEvent("again")});
    try testing.expectEqual(1, log.pastes);
}

test "a paste reaches nothing once the focus moved on, or when it brings nothing" {
    var log: Log = .{};
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});

    // No element has the focus, so nothing asks.
    try page.key("ctrl+v");
    try testing.expect(!page.window.core.text_input.takePasteRequest(.clipboard));

    try page.click(a);
    try page.key("ctrl+v");
    try page.click(b);
    try page.act(&.{pasteEvent("late")});
    try testing.expectEqual(0, log.pasted.items.len);

    try page.click(a);
    try page.key("ctrl+v");
    try page.act(&.{pasteEvent("")});
    try testing.expectEqual(0, log.pastes);
}

test "a commit reaches the focused element as typed text, short or long" {
    var log: Log = .{};
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});

    // With no focus a commit goes nowhere.
    try page.act(&.{.{ .commit = "lost" }});
    try page.click(b);
    try page.act(&.{.{ .commit = "日本" }});
    const long = "日本語の文章を入力すると三十二バイトを超えます";
    try page.act(&.{.{ .commit = long }});
    try testing.expectEqualStrings("日本" ++ long, log.typed.items);
    try testing.expectEqual(0, log.pastes);
}

test "a preedit shows in its element and runs that element's view and the views above it" {
    var log: Log = .{};
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});
    try page.click(b);
    const before = log.runs;

    try page.act(&.{.{ .preedit = .{ .text = "にほんご", .cursor = .{ .begin = 3, .end = 6 } } }});
    try testing.expectEqualStrings("にほんご", log.preedit.items);
    try testing.expectEqual(input.Preedit.Span{ .begin = 3, .end = 6 }, log.preedit_cursor.?);
    try testing.expectEqual(before['e'] + 1, log.runs['e']);
    try testing.expectEqual(before['p'] + 1, log.runs['p']);
    try testing.expectEqual(before['o'], log.runs['o']);

    // The same preedit again changes nothing and runs nothing.
    try page.act(&.{.{ .preedit = .{ .text = "にほんご", .cursor = .{ .begin = 3, .end = 6 } } }});
    try testing.expectEqual(before['e'] + 1, log.runs['e']);
    try testing.expectEqual(0, page.lastFrame().frames);

    // A preedit no longer than the last allocates nothing.
    try page.act(&.{.{ .preedit = .{ .text = "日本", .cursor = null } }});
    try testing.expectEqualStrings("日本", log.preedit.items);
    try testing.expectEqual(null, log.preedit_cursor);
    try testing.expectEqual(0, page.lastFrame().allocations);

    // The commit ends it.
    try page.act(&.{.{ .commit = "日本" }});
    try testing.expectEqualStrings("", log.preedit.items);
    try testing.expectEqualStrings("日本", log.typed.items);
}

test "a preedit ends when the focus moves, and needs a focused element" {
    var log: Log = .{};
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});

    try page.act(&.{.{ .preedit = .{ .text = "nobody" } }});
    try testing.expectEqual(null, page.window.core.text_input.composing);

    try page.click(b);
    try page.act(&.{.{ .preedit = .{ .text = "ka" } }});
    try testing.expectEqualStrings("ka", log.preedit.items);
    try page.click(a);
    try testing.expectEqualStrings("", log.preedit.items);
    try testing.expectEqual(null, page.window.core.text_input.composing);
}

test "the input method is on with the caret in the window while an element that takes text has the focus" {
    var log: Log = .{};
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const page = try harness.openWindow(Page, .{ .log = &log }, .{});
    const asked = &page.window.core.text_input;
    try testing.expectEqual(null, asked.textInput());

    try page.click(b);
    const field_b = try page.find(b);
    try testing.expectEqual(Rect{ .x = field_b.rect.x + 10, .y = field_b.rect.y + 2, .w = 1, .h = 16 }, asked.textInput().?.caret);
    // The editor view is padded inside the page, so b is not at a's place.
    try testing.expectEqual(Rect{ .x = 25, .y = 41, .w = 1, .h = 16 }, asked.textInput().?.caret);

    try page.click(a);
    try testing.expectEqual(Rect{ .x = 20, .y = 12, .w = 1, .h = 16 }, asked.textInput().?.caret);
    // A key moves the focus with no event pass for b's view, and the caret
    // follows all the same.
    try page.key("tab");
    try testing.expectEqual(Rect{ .x = 25, .y = 41, .w = 1, .h = 16 }, asked.textInput().?.caret);
    try page.key("shift+tab");
    try testing.expectEqual(Rect{ .x = 20, .y = 12, .w = 1, .h = 16 }, asked.textInput().?.caret);

    // The body stops saying that a takes text.
    log.a_takes_text = false;
    page.window.invalidate();
    try page.settle();
    try testing.expectEqual(null, asked.textInput());

    log.a_takes_text = true;
    page.window.invalidate();
    try page.settle();
    try testing.expect(asked.textInput() != null);
    // A press on nothing focusable clears the focus.
    try page.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = 500, .y = 500 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 500, .y = 500 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(null, page.window.core.focused);
    try testing.expectEqual(null, asked.textInput());
}
