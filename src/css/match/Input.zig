//! What the pointer and the keyboard are doing to the elements of a window,
//! as the user action pseudo-classes of Selectors Level 4 read it
//! (§useraction-pseudos): `:hover`, `:active`, `:focus`, `:focus-visible`
//! and `:focus-within`.
//!
//! An element is hovered when the pointer is over it or over an element
//! inside it. zui's hit test looks only at targets, so the pointer is on
//! the innermost target under it, and it and every element around it, out
//! to the root, are hovered. `cascade.Styles` gives a target to each
//! element whose `:hover` a rule reads, so that the pointer finds it.
//!
//! An element is active while the left button that went down on it is
//! down and the pointer stays on it, as `Pointer.isPressing` says, and so
//! is every element around it. A press lands only on an element that is
//! clickable or draggable, so nothing else is active on its own.
//!
//! The focused element is `:focus`, and it and every element around it are
//! `:focus-within`. The focus is `:focus-visible` while the window shows
//! where it is, which a keystroke turns on and a press of the pointer that
//! moves the focus turns off (`Keyboard.is_focus_shown`), and in a text
//! field always, as browsers ring a field however it took the focus.
//!
//! `refresh` finds the elements again from the keys the pointer and the
//! focus keep, into lists that keep their capacity, as `Matched` keeps its
//! lists, so a steady frame allocates nothing here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const field = @import("../../field.zig");
const Pointer = @import("../../Pointer.zig");
const tree = @import("../tree.zig");
const Core = @import("../../Window.zig");
const Input = @This();

/// The elements the pointer is over, innermost first.
hovered: std.ArrayList(tree.Element) = .empty,
/// The elements being activated, innermost first.
active: std.ArrayList(tree.Element) = .empty,
/// The focused element, then every element around it.
focused: std.ArrayList(tree.Element) = .empty,
is_focus_visible: bool = false,
/// The focus when `noteFocus` last looked, which tells it the focus moved.
focus_seen: ?Pointer.Ref = null,
/// Whether the window showed where the focus is when `noteFocus` last
/// looked.
was_shown: bool = false,

/// Nothing hovered, active or focused.
pub const none: Input = .{};

/// A user action pseudo-class.
pub const State = enum(u8) { hover, active, focus, focus_visible, focus_within };

/// The user action pseudo-classes an element matches, one bit each.
pub const States = std.EnumSet(State);

pub fn deinit(input: *Input, gpa: Allocator) void {
    input.hovered.deinit(gpa);
    input.active.deinit(gpa);
    input.focused.deinit(gpa);
    input.* = undefined;
}

/// The user action pseudo-classes of `selector.PseudoClass` that `kind`
/// is, or null for another.
pub fn stateOf(kind: anytype) ?State {
    return switch (kind) {
        .hover => .hover,
        .active => .active,
        .focus => .focus,
        .focus_visible => .focus_visible,
        .focus_within => .focus_within,
        else => null,
    };
}

/// Whether `element` matches `state`.
pub fn has(input: *const Input, element: tree.Element, state: State) bool {
    return switch (state) {
        .hover => contains(input.hovered.items, element),
        .active => contains(input.active.items, element),
        .focus => input.focused.items.len != 0 and std.meta.eql(input.focused.items[0], element),
        .focus_visible => input.is_focus_visible and input.focused.items.len != 0 and std.meta.eql(input.focused.items[0], element),
        .focus_within => contains(input.focused.items, element),
    };
}

/// The user action pseudo-classes `element` matches.
pub fn of(input: *const Input, element: tree.Element) States {
    var states: States = .empty;
    inline for (comptime std.enums.values(State)) |state| states.setPresent(state, input.has(element, state));
    return states;
}

fn contains(chain: []const tree.Element, element: tree.Element) bool {
    for (chain) |each| {
        if (std.meta.eql(each, element)) return true;
    }
    return false;
}

/// Finds again which elements of `core` are hovered, active and focused.
pub fn refresh(input: *Input, gpa: Allocator, core: *const Core) Allocator.Error!void {
    const pointer = &core.pointer;
    const hovered: ?Pointer.Ref = if (pointer.hovered.items.len != 0) pointer.hovered.items[0].ref else null;
    try fill(gpa, &input.hovered, core, hovered);
    const pressed: ?Pointer.Ref = if (pointer.held) |held| (if (pointer.isPressing(held.over.ref.element)) held.over.ref else null) else null;
    try fill(gpa, &input.active, core, pressed);
    try fill(gpa, &input.focused, core, core.focused);
}

/// Fills `chain` with the element `ref` names and every element around it,
/// or empties it when `ref` is null or names nothing now.
fn fill(gpa: Allocator, chain: *std.ArrayList(tree.Element), core: *const Core, ref: ?Pointer.Ref) Allocator.Error!void {
    chain.clearRetainingCapacity();
    const at = Pointer.locate(core, ref orelse return) orelse return;
    var element: tree.Element = .{ .view = at.view, .node = core.views.items(.tape)[at.view].targets.items[at.target].node };
    try chain.append(gpa, element);
    var ancestors: tree.Ancestors = .init(core, element);
    while (ancestors.next()) |up| {
        element = up;
        try chain.append(gpa, element);
    }
}

/// Learns whether the focus is visible: in a text field it is, and
/// anywhere else it is while the window shows where the focus is, as
/// `Keyboard.is_focus_shown` says. It looks again only when the focus or
/// that flag changed since it last looked.
pub fn noteFocus(input: *Input, core: *const Core) void {
    const now = core.focused;
    const is_shown = core.keyboard.is_focus_shown;
    if (std.meta.eql(now, input.focus_seen) and is_shown == input.was_shown) return;
    input.focus_seen = now;
    input.was_shown = is_shown;
    const ref = now orelse {
        input.is_focus_visible = false;
        return;
    };
    input.is_focus_visible = is_shown or isField(core, ref);
}

fn isField(core: *const Core, ref: Pointer.Ref) bool {
    const at = Pointer.locate(core, ref) orelse return false;
    return field.isContext(core.views.items(.tape)[at.view].targets.items[at.target].key_context);
}

const testing = std.testing;
const edit = @import("../../edit.zig");
const Harness = @import("../../testing/Harness.zig");
const input_module = @import("../../input.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A column with a clickable, focusable button inside a plain card, and a
/// text field below.
const Form = struct {
    pub const Props = struct {};

    pub fn render(_: *Form, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const card = ui.open(.{ .padding = .all(10) });
        defer ui.close(card);
        ui.close(ui.open(.{ .id = .named("save"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true }));
    }
};

test "the pointer, a press and the focus give their elements and the elements around them" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{}, .{});
    defer window.deinit();
    try window.frame();
    var input: Input = .{};
    defer input.deinit(testing.allocator);
    const core = &window.core;
    const page: tree.Element = .{ .view = 0, .node = 0 };
    const card: tree.Element = .{ .view = 0, .node = 1 };
    const save: tree.Element = .{ .view = 0, .node = 2 };

    try input.refresh(testing.allocator, core);
    try testing.expectEqual(States.empty, input.of(save));

    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try input.refresh(testing.allocator, core);
    try testing.expectEqualSlices(tree.Element, &.{ save, card, page }, input.hovered.items);
    try testing.expectEqual(States.initOne(.hover), input.of(card));

    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 20, .y = 20 }, .button = .left, .pressed = true } });
    input.noteFocus(core);
    try input.refresh(testing.allocator, core);
    try testing.expectEqual(States.initMany(&.{ .hover, .active, .focus, .focus_within }), input.of(save));
    try testing.expectEqual(States.initMany(&.{ .hover, .active, .focus_within }), input.of(page));

    // The pointer leaves the button with the button down: nothing is active.
    try window.dispatch(.{ .pointer_move = .{ .x = 200, .y = 200 } });
    try input.refresh(testing.allocator, core);
    try testing.expectEqual(States.initMany(&.{ .focus, .focus_within }), input.of(save));
    try testing.expectEqual(0, input.active.items.len);
}

test "the focus is visible after a keystroke and not after a press that moved it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{}, .{});
    defer window.deinit();
    try window.frame();
    var input: Input = .{};
    defer input.deinit(testing.allocator);
    const core = &window.core;
    const save: tree.Element = .{ .view = 0, .node = 2 };

    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 20, .y = 20 }, .button = .left, .pressed = true } });
    input.noteFocus(core);
    try input.refresh(testing.allocator, core);
    try testing.expect(input.has(save, .focus));
    try testing.expect(!input.has(save, .focus_visible));

    // A click elsewhere takes the focus away, and Tab brings it back.
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 300, .y = 300 }, .button = .left, .pressed = true } });
    input.noteFocus(core);
    try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } });
    input.noteFocus(core);
    try input.refresh(testing.allocator, core);
    try testing.expect(input.has(save, .focus_visible));
}

/// A trigger that opens a menu of two items, two buttons that open a modal
/// dialog, one of a button and one of a text field, a button that gives
/// `target` the focus from code, a plain button and a text field. Every one
/// of them takes the class `ring`, which `ring_sheet` moves 10 to the right
/// of where it stands while it is `:focus-visible`.
const Board = struct {
    is_menu_open: bool = false,
    dialog: Dialog = .none,
    has_rendered: bool = false,

    const Dialog = enum { none, ask, ask_name };

    pub const Props = struct {
        model: *edit.Field,
        text: *std.ArrayList(u8),
        /// Whether the dialog of a button shows from the first render.
        opens_asking: bool = false,
    };

    pub fn render(board: *Board, ui: *Ui, props: Props) !void {
        if (!board.has_rendered and props.opens_asking) board.dialog = .ask;
        board.has_rendered = true;
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill });
        defer ui.close(page);
        const trigger = button(ui, .named("trigger"), "Menu");
        if (ui.wasClicked(trigger)) board.is_menu_open = !board.is_menu_open;
        if (board.is_menu_open) {
            const menu = ui.open(.{
                .id = .named("menu"),
                .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .start } },
                .dismiss = .outside_press,
                .key_context = .named("menu"),
                .autofocus = true,
            });
            defer ui.close(menu);
            var is_picked = ui.wasDismissed(menu);
            if (ui.wasClicked(button(ui, .named("copy"), "Copy"))) is_picked = true;
            if (ui.wasClicked(button(ui, .named("reply"), "Reply"))) is_picked = true;
            if (is_picked) board.is_menu_open = false;
        }
        if (ui.wasClicked(button(ui, .named("ask"), "Ask"))) board.dialog = .ask;
        if (ui.wasClicked(button(ui, .named("ask-name"), "Name"))) board.dialog = .ask_name;
        switch (board.dialog) {
            .none => {},
            .ask => {
                const dialog = ui.openModal(.{ .id = .named("dialog") }, .{ .name = "Ask" });
                defer ui.close(dialog.node);
                if (ui.wasClicked(button(ui, .named("ok"), "OK")) or dialog.was_cancelled) board.dialog = .none;
            },
            .ask_name => {
                const dialog = ui.openModal(.{ .id = .named("dialog") }, .{ .name = "Name" });
                defer ui.close(dialog.node);
                _ = ui.textField(.named("name"), props.model, .{ .text = props.text, .gpa = testing.allocator, .width = .{ .fixed = 80 }, .classes = comptime &.{.named("ring")} });
                if (dialog.was_cancelled) board.dialog = .none;
            },
        }
        const mover = button(ui, .named("mover"), "Move");
        const target = button(ui, .named("target"), "Target");
        if (ui.wasClicked(mover)) ui.focus(target);
        _ = button(ui, .named("plain"), "Plain");
        _ = ui.textField(.named("field"), props.model, .{ .text = props.text, .gpa = testing.allocator, .width = .{ .fixed = 80 }, .classes = comptime &.{.named("ring")} });
    }

    fn button(ui: *Ui, id: Tape.Id, label: []const u8) Ui.Node {
        const node = ui.open(.{ .id = id, .clickable = true, .focusable = true, .classes = comptime &.{.named("ring")} });
        ui.write(label, .{});
        ui.close(node);
        return node;
    }
};

const ring_sheet = ".ring:focus-visible { margin-left: 10px; }";

const board_keymap = input_module.default_keymap ++ input_module.keymap(.{
    .{ "escape", input_module.actions.dismiss, "menu" },
    .{ "down", input_module.actions.focus_next, "menu" },
    .{ "up", input_module.actions.focus_prev, "menu" },
});

/// The fields of a board's text fields, which a test owns.
const Fields = struct {
    model: edit.Field = .{},
    text: std.ArrayList(u8) = .empty,

    fn deinit(fields: *Fields) void {
        fields.text.deinit(testing.allocator);
    }
};

fn openBoard(harness: *Harness, fields: *Fields, opens_asking: bool) !*Harness.Driver {
    return harness.openWindow(Board, .{ .model = &fields.model, .text = &fields.text, .opens_asking = opens_asking }, .{
        .size = .{ .w = 300, .h = 300 },
        .keymap = &board_keymap,
        .sheet = ring_sheet,
    });
}

/// Whether the element with `id` stands 10 right of the element `around`
/// it, where `ring_sheet` moves it while it is `:focus-visible`.
fn isRinged(driver: *const Harness.Driver, comptime id: []const u8, comptime around: []const u8) !bool {
    const at = (try driver.find(.{ .id = .named(id) })).rect.x - (try driver.find(.{ .id = .named(around) })).rect.x;
    try testing.expect(at == 0 or at == 10);
    return at == 10;
}

test "a menu opened and used with the pointer alone rings neither its first item nor its trigger" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.click(.{ .id = .named("trigger") });
    try testing.expect(try driver.isFocused(.{ .id = .named("copy") }));
    try testing.expect(!try isRinged(driver, "copy", "menu"));
    try driver.click(.{ .id = .named("reply") });
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(!try isRinged(driver, "trigger", "page"));

    // A click on the item that has the focus closes the menu as well.
    try driver.click(.{ .id = .named("trigger") });
    try driver.click(.{ .id = .named("copy") });
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(!try isRinged(driver, "trigger", "page"));
}

test "Tab rings a menu's trigger, Enter opens the menu with its first item ringed, and Escape gives the ring back to the trigger" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(try isRinged(driver, "trigger", "page"));
    try driver.key("enter");
    try testing.expect(try driver.isFocused(.{ .id = .named("copy") }));
    try testing.expect(try isRinged(driver, "copy", "menu"));
    try driver.key("escape");
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(try isRinged(driver, "trigger", "page"));

    // A press on the ringed item that has the focus moves no focus, so the
    // trigger takes the ring back when the menu closes.
    try driver.key("enter");
    try driver.click(.{ .id = .named("copy") });
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(try isRinged(driver, "trigger", "page"));
}

test "a press on another item of a menu that Enter opened takes the ring away, and the trigger takes none back" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.key("tab");
    try driver.key("enter");
    try testing.expect(try isRinged(driver, "copy", "menu"));
    try driver.press(.{ .id = .named("reply") });
    try testing.expect(try driver.isFocused(.{ .id = .named("reply") }));
    try testing.expect(!try isRinged(driver, "reply", "menu"));
    try driver.release();
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(!try isRinged(driver, "trigger", "page"));
}

test "a menu a click opened rings no item until an arrow key moves the focus, and Escape then rings its trigger" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.click(.{ .id = .named("trigger") });
    try testing.expect(!try isRinged(driver, "copy", "menu"));
    try driver.key("down");
    try testing.expect(try driver.isFocused(.{ .id = .named("reply") }));
    try testing.expect(try isRinged(driver, "reply", "menu"));
    try driver.key("escape");
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try testing.expect(try isRinged(driver, "trigger", "page"));
}

test "a dialog a click opened rings neither its button nor the one it gives the focus back to, and one a key opened rings both" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.click(.{ .id = .named("ask") });
    try testing.expect(try driver.isFocused(.{ .id = .named("ok") }));
    try testing.expect(!try isRinged(driver, "ok", "dialog"));
    try driver.click(.{ .id = .named("ok") });
    try testing.expect(try driver.isFocused(.{ .id = .named("ask") }));
    try testing.expect(!try isRinged(driver, "ask", "page"));

    try driver.key("enter");
    try testing.expect(try driver.isFocused(.{ .id = .named("ok") }));
    try testing.expect(try isRinged(driver, "ok", "dialog"));
    try driver.key("escape");
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("dialog") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("ask") }));
    try testing.expect(try isRinged(driver, "ask", "page"));
}

test "a text field rings when a click focuses it and when a dialog a click opened focuses it" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.click(.{ .id = .named("field") });
    try testing.expect(try driver.isFocused(.{ .id = .named("field") }));
    try testing.expect(try isRinged(driver, "field", "page"));
    try driver.click(.{ .id = .named("ask-name") });
    try testing.expect(try driver.isFocused(.{ .id = .named("name") }));
    try testing.expect(try isRinged(driver, "name", "dialog"));
}

test "a body's own move of the focus rings after a key and not after a click" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.click(.{ .id = .named("mover") });
    try testing.expect(try driver.isFocused(.{ .id = .named("target") }));
    try testing.expect(!try isRinged(driver, "target", "page"));
    try driver.key("shift+tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("mover") }));
    try driver.key("enter");
    try testing.expect(try driver.isFocused(.{ .id = .named("target") }));
    try testing.expect(try isRinged(driver, "target", "page"));
}

test "a keystroke rings the element a click focused, and a lone modifier or a keystroke with Ctrl does not" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, false);

    try driver.click(.{ .id = .named("plain") });
    try testing.expect(!try isRinged(driver, "plain", "page"));
    try driver.act(&.{.{ .key = .{ .keystroke = .{ .key = .unidentified, .mods = .{ .ctrl = true } }, .pressed = true, .repeat = false } }});
    try testing.expect(!try isRinged(driver, "plain", "page"));
    try driver.key("ctrl+b");
    try testing.expect(!try isRinged(driver, "plain", "page"));
    try driver.key("shift+b");
    try testing.expect(try driver.isFocused(.{ .id = .named("plain") }));
    try testing.expect(try isRinged(driver, "plain", "page"));
}

test "a dialog that a body declares before any input rings what it focuses" {
    var fields: Fields = .{};
    defer fields.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openBoard(&harness, &fields, true);

    try testing.expect(try driver.isFocused(.{ .id = .named("ok") }));
    try testing.expect(try isRinged(driver, "ok", "dialog"));
}
