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
//! `:focus-within`. The focus is `:focus-visible` when the keyboard moved
//! it, or when it is in a text field, as browsers ring a field that a
//! click focused and no other element.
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

/// Nothing hovered, active or focused.
pub const none: Input = .{};

/// A user action pseudo-class.
pub const State = enum(u8) { hover, active, focus, focus_visible, focus_within };

/// The user action pseudo-classes an element matches, one bit each.
pub const States = std.EnumSet(State);

/// What last moved the focus, as `noteFocus` hears it.
pub const Cause = enum { keyboard, pointer, other };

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

/// Learns whether the focus is visible, after an event that `cause`
/// describes. A focus that moved since the last call is visible when the
/// keyboard moved it, or when a click moved it into a text field.
pub fn noteFocus(input: *Input, core: *const Core, cause: Cause) void {
    const now = core.focused;
    defer input.focus_seen = now;
    if (std.meta.eql(now, input.focus_seen)) return;
    const ref = now orelse {
        input.is_focus_visible = false;
        return;
    };
    input.is_focus_visible = switch (cause) {
        .keyboard => true,
        .pointer => isField(core, ref),
        .other => input.is_focus_visible,
    };
}

fn isField(core: *const Core, ref: Pointer.Ref) bool {
    const at = Pointer.locate(core, ref) orelse return false;
    return core.views.items(.tape)[at.view].targets.items[at.target].key_context == field.context;
}

const testing = std.testing;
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
    input.noteFocus(core, .pointer);
    try input.refresh(testing.allocator, core);
    try testing.expectEqual(States.initMany(&.{ .hover, .active, .focus, .focus_within }), input.of(save));
    try testing.expectEqual(States.initMany(&.{ .hover, .active, .focus_within }), input.of(page));

    // The pointer leaves the button with the button down: nothing is active.
    try window.dispatch(.{ .pointer_move = .{ .x = 200, .y = 200 } });
    try input.refresh(testing.allocator, core);
    try testing.expectEqual(States.initMany(&.{ .focus, .focus_within }), input.of(save));
    try testing.expectEqual(0, input.active.items.len);
}

test "the focus is visible when the keyboard moved it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{}, .{});
    defer window.deinit();
    try window.frame();
    var input: Input = .{};
    defer input.deinit(testing.allocator);
    const core = &window.core;
    const save: tree.Element = .{ .view = 0, .node = 2 };

    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 20, .y = 20 }, .button = .left, .pressed = true } });
    input.noteFocus(core, .pointer);
    try input.refresh(testing.allocator, core);
    try testing.expect(input.has(save, .focus));
    try testing.expect(!input.has(save, .focus_visible));

    // A click elsewhere takes the focus away, and Tab brings it back.
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 300, .y = 300 }, .button = .left, .pressed = true } });
    input.noteFocus(core, .pointer);
    try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } });
    input.noteFocus(core, .keyboard);
    try input.refresh(testing.allocator, core);
    try testing.expect(input.has(save, .focus_visible));
}
