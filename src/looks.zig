//! Looks: what an element paints differently while the pointer is on it.
//!
//! A look is data. Paint leaves every element as it is at rest and tells
//! each target where its record is. When the pointer comes, presses or goes,
//! `apply` rewrites that one record in the segment of the element's view. No
//! body runs and nothing is laid out, and every other record stays where it
//! is.
//!
//! A `style.Look` is a set of optional overrides over what the element
//! declared, resolved with `orelse` as `resolveTargetQuery` in
//! std/zig/system.zig resolves a `Target.Query` over the native target.

const std = @import("std");
const field = @import("field.zig");
const hit = @import("hit.zig");
const Pointer = @import("Pointer.zig");
const scene = @import("scene.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");

/// What the pointer and the keyboard are doing to one element.
pub const State = struct {
    hovered: bool = false,
    pressed: bool = false,
    focused: bool = false,
};

/// What an element that declared `base` and the looks of `target` paints in
/// `state`. A later look wins where two set the same field: focus, then
/// hover, then active.
pub fn resolve(base: Tape.Paint, target: Tape.Target, state: State) Tape.Paint {
    var paint = base;
    if (state.focused) override(&paint, target.focus);
    if (state.hovered) override(&paint, target.hover);
    if (state.pressed) override(&paint, target.active);
    return paint;
}

/// Rewrites the record of the element `ref` names to what it paints now,
/// and counts the rewrite. Nothing happens to an element that is gone or
/// has no look.
pub fn refresh(core: *Core, ref: Pointer.Ref) void {
    const at = Pointer.locate(core, ref) orelse return;
    const target = core.views.items(.tape)[at.view].targets.items[at.target];
    if (!target.flags.hasAny(.looks)) return;
    // A text field's caret and selection show with its focus, which paint
    // left at rest as it left the field's own look. A field's box always
    // has a focus look.
    if (target.key_context == field.context) field.showFocus(core, ref.element);
    const pointer = &core.pointer;
    const state: State = .{
        .hovered = pointer.isOver(ref.element),
        .pressed = pointer.isPressing(ref.element),
        .focused = if (core.focused) |focused| focused.element == ref.element else false,
    };
    if (apply(core, at, state)) core.pending.records_patched += 1;
}

fn override(paint: *Tape.Paint, look: style.Look) void {
    paint.background = look.background orelse paint.background;
    paint.border_color = look.border_color orelse paint.border_color;
}

/// The shadow and the gradient of an element that declared `base` and the
/// looks of `target`, in `state`, with the looks taken in the order
/// `resolve` takes them. A look colors a shadow the element declared and
/// gives none to an element that declared none, so that the element keeps
/// its number of records.
pub fn resolveDecor(base: Tape.Decor, target: Tape.Target, state: State) Tape.Decor {
    var decor = base;
    if (state.focused) overrideDecor(&decor, target.focus);
    if (state.hovered) overrideDecor(&decor, target.hover);
    if (state.pressed) overrideDecor(&decor, target.active);
    return decor;
}

fn overrideDecor(decor: *Tape.Decor, look: style.Look) void {
    if (decor.shadow) |*shadow| shadow.color = look.shadow_color orelse shadow.color;
    decor.gradient = look.gradient orelse decor.gradient;
}

/// Rewrites the record of the element `at` names to what the element paints
/// in `state`, and returns whether that changed the record. An element that
/// paint has not reached since its view last rendered has no record yet, and
/// the paint to come leaves it at rest for the next `apply`.
pub fn apply(core: *Core, at: hit.Hit, state: State) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[at.view];
    const target = tape.targets.items[at.target];
    const segment = &core.scene.segments.items[views.items(.segment)[at.view]];
    // This holds for `no_record`, which an element with no look keeps, and
    // for the record of a paint that failed before it reached the element
    // again.
    if (target.record >= segment.records.items.len) return false;

    const nodes = tape.nodes.slice();
    const paint = resolve(nodes.items(.paint)[target.node], target, state);
    const none: Tape.Decor = .{ .node = target.node, .shadow = null, .gradient = null, .opacity = 1 };
    const base = if (tape.decorOf(target.node)) |index| tape.decors.items[index] else none;
    const decor = resolveDecor(base, target, state);
    return scene.repaint(segment, target.record, nodes.items(.rect)[target.node], paint, decor.shadow, decor.gradient, target.alpha);
}

const testing = std.testing;
const Color = @import("geometry.zig").Color;

test resolve {
    const base: Tape.Paint = .{ .background = .rgb(0x111111), .border_color = .rgb(0x222222), .border_widths = .all(1), .radius = .all(2) };
    const target: Tape.Target = .{
        .node = 0,
        .flags = .{ .hover = true, .active = true, .focus = true },
        .hover = .{ .background = .rgb(0x333333), .border_color = .rgb(0x444444) },
        .active = .{ .background = .rgb(0x555555) },
        .focus = .{ .background = .rgb(0x666666), .border_color = .rgb(0x777777) },
        .key_context = .none,
    };

    try testing.expectEqual(base, resolve(base, target, .{}));

    const hovered = resolve(base, target, .{ .hovered = true });
    try testing.expectEqual(Color.rgb(0x333333), hovered.background);
    try testing.expectEqual(Color.rgb(0x444444), hovered.border_color);
    // A look changes colors and nothing layout or the shape reads.
    try testing.expectEqual(base.border_widths, hovered.border_widths);
    try testing.expectEqual(base.radius, hovered.radius);

    // The active look wins where both set a field, and hover keeps the rest.
    const pressed = resolve(base, target, .{ .hovered = true, .pressed = true });
    try testing.expectEqual(Color.rgb(0x555555), pressed.background);
    try testing.expectEqual(Color.rgb(0x444444), pressed.border_color);

    // Focus is under the pointer's looks.
    const focused = resolve(base, target, .{ .focused = true });
    try testing.expectEqual(Color.rgb(0x666666), focused.background);
    try testing.expectEqual(Color.rgb(0x777777), focused.border_color);
    const both = resolve(base, target, .{ .focused = true, .hovered = true });
    try testing.expectEqual(Color.rgb(0x333333), both.background);
}
