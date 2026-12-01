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
//!
//! The look of a disabled element is the one look that a body changes, so
//! `resolveDeclared` puts it over the element as the body declares it, and
//! paint draws it at rest.

const std = @import("std");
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

/// The box that an element declared as `box` paints and takes input with,
/// given its `states`. A disabled element paints its `disabled` look over
/// what it declared, with `orelse` as `resolve` puts a look over an
/// element's paint, has no other look, and takes no click, no drag and not
/// the focus. Any other element keeps `box` as it is. The result declares
/// no state, since it holds what the states do, so resolving it again
/// changes nothing.
///
/// A declared state changes only when a body runs, which paints the view
/// again, so the look resolves here, as the body declares the element, and
/// paint draws it at rest. A target keeps no fourth look for it, and no
/// record is patched for it.
pub inline fn resolveDeclared(box: style.Box) style.Box {
    var resolved = box;
    // One return, and fields set in place, so that a box known to be enabled
    // costs nothing where this is inlined.
    if (box.states.disabled) {
        const look = box.disabled;
        resolved.background = look.background orelse box.background;
        resolved.border.color = look.border_color orelse box.border.color;
        if (resolved.shadow) |*shadow| shadow.color = look.shadow_color orelse shadow.color;
        resolved.gradient = look.gradient orelse box.gradient;
        resolved.hover = .{};
        resolved.active = .{};
        resolved.focus = .{};
        resolved.clickable = false;
        resolved.draggable = false;
        resolved.focusable = false;
        resolved.states = .{};
    }
    return resolved;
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

test resolveDeclared {
    const button: style.Box = .{
        .background = .rgb(0x111111),
        .border = .{ .widths = .all(2), .color = .rgb(0x222222) },
        .shadow = .{ .blur = 4 },
        .hover = .{ .background = .rgb(0x333333) },
        .disabled = .{ .background = .rgb(0x444444), .shadow_color = .rgb(0x555555) },
        .clickable = true,
        .focusable = true,
        .draggable = true,
        .cursor = .pointer,
    };
    try testing.expectEqual(button, resolveDeclared(button));

    var declared = button;
    declared.states.disabled = true;
    const disabled = resolveDeclared(declared);
    try testing.expectEqual(Color.rgb(0x444444), disabled.background);
    // What the look leaves alone stays as declared, and so does every field
    // that layout reads.
    try testing.expectEqual(button.border, disabled.border);
    try testing.expectEqual(button.padding, disabled.padding);
    try testing.expectEqual(Color.rgb(0x555555), disabled.shadow.?.color);
    try testing.expectEqual(button.shadow.?.blur, disabled.shadow.?.blur);
    try testing.expect(!disabled.hover.isSet());
    try testing.expect(!disabled.clickable and !disabled.focusable and !disabled.draggable);
    try testing.expectEqual(style.Cursor.pointer, disabled.cursor);
    try testing.expectEqual(disabled, resolveDeclared(disabled));
}

const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// The colors of a button that a render may disable.
const button_paint = struct {
    const rest: Color = .rgb(0x2563eb);
    const hover: Color = .rgb(0x1d4ed8);
    const ring: Color = .rgb(0xf59e0b);
    const grey: Color = .rgb(0x9ca3af);
};

/// A clickable card with two buttons in a row inside it: `save`, which the
/// props may disable and give a pointer shape, and `next`. Each counts its
/// clicks in `clicks`, in that order after the card's.
const Form = struct {
    pub const Props = struct { runs: *u32, clicks: *[3]u32, disabled: *const bool, cursor: style.Cursor = .default };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const card = ui.open(.{ .id = .named("card"), .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10, .clickable = true });
        defer ui.close(card);
        if (ui.wasClicked(card)) props.clicks[0] += 1;
        const looks: style.Box = .{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 20 },
            .background = button_paint.rest,
            .border = .{ .widths = .all(1), .color = button_paint.rest },
            .hover = .{ .background = button_paint.hover },
            .focus = .{ .border_color = button_paint.ring },
            .disabled = .{ .background = button_paint.grey, .border_color = button_paint.grey },
            .clickable = true,
            .focusable = true,
        };
        const save = ui.open(looks.with(.{ .id = .named("save"), .cursor = props.cursor, .states = .{ .disabled = props.disabled.* } }));
        if (ui.wasClicked(save)) props.clicks[1] += 1;
        ui.close(save);
        const next = ui.open(looks.with(.{ .id = .named("next") }));
        if (ui.wasClicked(next)) props.clicks[2] += 1;
        ui.close(next);
    }
};

/// The record of the element `target` names, which paints a quad.
fn recordOf(driver: *const Harness.Driver, target: Harness.Target) !scene.Record {
    const rect = (try driver.find(target)).rect;
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, rect)) return record;
    }
    return error.TestUnexpectedResult;
}

test "a disabled element paints its disabled look and lets clicks and the focus pass it by" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    var clicks: [3]u32 = @splat(0);
    var disabled = true;
    const driver = try harness.openWindow(Form, .{ .runs = &runs, .clicks = &clicks, .disabled = &disabled }, .{ .size = .{ .w = 120, .h = 40 } });

    const at_rest = try recordOf(driver, .{ .id = .named("save") });
    try testing.expectEqual(button_paint.grey, at_rest.color);
    try testing.expectEqual(button_paint.grey, at_rest.border_color);

    // The pointer passes through it to the card, which takes the click.
    try driver.click(.{ .id = .named("save") });
    try testing.expectEqual([3]u32{ 1, 0, 0 }, clicks);
    try testing.expectEqual(at_rest, try recordOf(driver, .{ .id = .named("save") }));

    // Hovering it patches nothing and runs no body.
    const before = runs;
    try driver.hover(.{ .id = .named("save") });
    try testing.expectEqual(before, runs);
    try testing.expectEqual(0, driver.lastFrame().stats.records_patched);
    try testing.expectEqual(at_rest, try recordOf(driver, .{ .id = .named("save") }));

    // The focus goes from nothing to `next`, past it.
    try driver.leave();
    try driver.key("tab");
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("next") })).border_color);
    try testing.expectEqual(button_paint.grey, (try recordOf(driver, .{ .id = .named("save") })).border_color);
    try driver.key("tab");
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("next") })).border_color);
}

test "an element a render enables again takes clicks and shows its looks, and one it disables loses the focus" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    var clicks: [3]u32 = @splat(0);
    var disabled = true;
    const driver = try harness.openWindow(Form, .{ .runs = &runs, .clicks = &clicks, .disabled = &disabled }, .{ .size = .{ .w = 120, .h = 40 } });

    disabled = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(button_paint.rest, (try recordOf(driver, .{ .id = .named("save") })).color);
    try driver.hover(.{ .id = .named("save") });
    try testing.expectEqual(button_paint.hover, (try recordOf(driver, .{ .id = .named("save") })).color);
    try driver.click(.{ .id = .named("save") });
    try testing.expectEqual([3]u32{ 0, 1, 0 }, clicks);
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("save") })).border_color);

    // Disabled while it has the focus, it gives the focus up and shows its
    // disabled look under the pointer.
    disabled = true;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(null, driver.window.core.focused);
    const record = try recordOf(driver, .{ .id = .named("save") });
    try testing.expectEqual(button_paint.grey, record.color);
    try testing.expectEqual(button_paint.grey, record.border_color);
}

test "a disabled element with a pointer shape shows the shape and still takes no click, look or focus" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    var clicks: [3]u32 = @splat(0);
    const disabled = true;
    const driver = try harness.openWindow(Form, .{ .runs = &runs, .clicks = &clicks, .disabled = &disabled, .cursor = .not_allowed }, .{ .size = .{ .w = 120, .h = 40 } });

    try driver.hover(.{ .id = .named("save") });
    try testing.expectEqual(style.Cursor.not_allowed, driver.cursor());
    try testing.expectEqual(0, driver.lastFrame().stats.records_patched);
    // A press on it lands on the clickable card around it, as on any
    // element that takes no click.
    try driver.click(.{ .id = .named("save") });
    try testing.expectEqual([3]u32{ 1, 0, 0 }, clicks);
    try testing.expectEqual(null, driver.window.core.focused);
    try testing.expectEqual(button_paint.grey, (try recordOf(driver, .{ .id = .named("save") })).color);
    try driver.key("tab");
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("next") })).border_color);
}
