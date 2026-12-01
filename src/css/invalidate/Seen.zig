//! What the pointer and the keyboard were doing when a window's sheet last
//! followed them, kept by key, so that the next time it follows them it
//! finds the elements whose user action states changed, however the views'
//! tapes moved between.
//!
//! An element whose state changed is one in a chain of `match.Input` now
//! and not before, or before and not now: the hovered elements, the active
//! elements and the focused element with every element around it. Moving
//! the pointer from one button to its neighbour changes the two buttons
//! and nothing around them.
//!
//! Modelled on `Pointer`, which keeps the elements it is over by key in a
//! list beside the one it builds, and compares the two.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Input = @import("../match/Input.zig");
const tree = @import("../tree.zig");
const Pointer = @import("../../Pointer.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Seen = @This();

hovered: std.ArrayList(Kept) = .empty,
active: std.ArrayList(Kept) = .empty,
focused: std.ArrayList(Kept) = .empty,
is_focus_visible: bool = false,
/// The innermost element of each chain, by key, which `isSame` compares
/// with what the pointer and the focus hold now.
hover_ref: ?Pointer.Ref = null,
active_ref: ?Pointer.Ref = null,
focus_ref: ?Pointer.Ref = null,

/// An element by its keys, and where it was, which finds it again at once
/// while its view has not rendered.
pub const Kept = struct {
    ref: Pointer.Ref,
    element: tree.Element,
};

/// An element whose user action states changed, and those that did.
pub const Change = struct {
    element: tree.Element,
    states: Input.States,
};

pub fn deinit(seen: *Seen, gpa: Allocator) void {
    seen.hovered.deinit(gpa);
    seen.active.deinit(gpa);
    seen.focused.deinit(gpa);
    seen.* = undefined;
}

/// Whether the pointer and the focus stand where they stood when `seen`
/// last took them, by the innermost element of each chain. `input` gives
/// whether the focus shows.
pub fn isSame(seen: *const Seen, core: *const Core, input: *const Input) bool {
    const pointer = &core.pointer;
    const hovered: ?Pointer.Ref = if (pointer.hovered.items.len != 0) pointer.hovered.items[0].ref else null;
    const pressed: ?Pointer.Ref = if (pointer.held) |held| (if (pointer.isPressing(held.over.ref.element)) held.over.ref else null) else null;
    return std.meta.eql(hovered, seen.hover_ref) and std.meta.eql(pressed, seen.active_ref) and
        std.meta.eql(core.focused, seen.focus_ref) and input.is_focus_visible == seen.is_focus_visible;
}

/// Appends to `out` each element whose state changed between what `seen`
/// kept and `input`, once for each state, and keeps `input`.
pub fn take(seen: *Seen, gpa: Allocator, core: *const Core, input: *const Input, out: *std.ArrayList(Change)) Allocator.Error!void {
    try diffChain(gpa, core, &seen.hovered, input.hovered.items, .hover, out);
    try diffChain(gpa, core, &seen.active, input.active.items, .active, out);
    try diffChain(gpa, core, &seen.focused, input.focused.items, .focus_within, out);
    // The focused element is the first of its chain.
    const was: ?tree.Element = if (seen.focused.items.len != 0) find(core, seen.focused.items[0]) else null;
    const now: ?tree.Element = if (input.focused.items.len != 0) input.focused.items[0] else null;
    if (!std.meta.eql(was, now)) {
        if (was) |element| try out.append(gpa, .{ .element = element, .states = .initOne(.focus) });
        if (now) |element| try out.append(gpa, .{ .element = element, .states = .initOne(.focus) });
    }
    const was_visible: ?tree.Element = if (seen.is_focus_visible) was else null;
    const now_visible: ?tree.Element = if (input.is_focus_visible) now else null;
    if (!std.meta.eql(was_visible, now_visible)) {
        if (was_visible) |element| try out.append(gpa, .{ .element = element, .states = .initOne(.focus_visible) });
        if (now_visible) |element| try out.append(gpa, .{ .element = element, .states = .initOne(.focus_visible) });
    }
    try keep(gpa, core, &seen.hovered, input.hovered.items);
    try keep(gpa, core, &seen.active, input.active.items);
    try keep(gpa, core, &seen.focused, input.focused.items);
    seen.is_focus_visible = input.is_focus_visible;
    seen.hover_ref = if (seen.hovered.items.len != 0) seen.hovered.items[0].ref else null;
    seen.active_ref = if (seen.active.items.len != 0) seen.active.items[0].ref else null;
    seen.focus_ref = if (seen.focused.items.len != 0) seen.focused.items[0].ref else null;
}

/// Forgets every chain, so that the next `take` finds every element of the
/// chains it is given, as a new sheet must.
pub fn reset(seen: *Seen) void {
    seen.hovered.clearRetainingCapacity();
    seen.active.clearRetainingCapacity();
    seen.focused.clearRetainingCapacity();
    seen.is_focus_visible = false;
    seen.hover_ref = null;
    seen.active_ref = null;
    seen.focus_ref = null;
}

fn diffChain(gpa: Allocator, core: *const Core, kept: *const std.ArrayList(Kept), chain: []const tree.Element, state: Input.State, out: *std.ArrayList(Change)) Allocator.Error!void {
    for (chain) |element| {
        const ref = refOf(core, element);
        if (!holds(kept.items, ref)) try out.append(gpa, .{ .element = element, .states = .initOne(state) });
    }
    for (kept.items) |was| {
        const element = find(core, was) orelse continue;
        if (!contains(chain, element)) try out.append(gpa, .{ .element = element, .states = .initOne(state) });
    }
}

fn keep(gpa: Allocator, core: *const Core, kept: *std.ArrayList(Kept), chain: []const tree.Element) Allocator.Error!void {
    kept.clearRetainingCapacity();
    try kept.ensureTotalCapacity(gpa, chain.len);
    for (chain) |element| kept.appendAssumeCapacity(.{ .ref = refOf(core, element), .element = element });
}

fn contains(chain: []const tree.Element, element: tree.Element) bool {
    for (chain) |each| {
        if (std.meta.eql(each, element)) return true;
    }
    return false;
}

fn holds(kept: []const Kept, ref: Pointer.Ref) bool {
    for (kept) |each| {
        if (std.meta.eql(each.ref, ref)) return true;
    }
    return false;
}

/// The keys of `element`.
pub fn refOf(core: *const Core, element: tree.Element) Pointer.Ref {
    return .{
        .view = core.views.items(.key)[element.view],
        .element = core.views.items(.tape)[element.view].nodes.items(.key)[element.node],
    };
}

/// Where the element `kept` names is now, or null when it is gone.
pub fn find(core: *const Core, kept: Kept) ?tree.Element {
    const view = core.by_key.get(kept.ref.view) orelse return null;
    const keys = core.views.items(.tape)[view].nodes.items(.key);
    if (view == kept.element.view and kept.element.node < keys.len and keys[kept.element.node] == kept.ref.element) return kept.element;
    const node = std.mem.findScalar(Tape.Key, keys, kept.ref.element) orelse return null;
    return .{ .view = view, .node = @intCast(node) };
}
