//! The keyframes of the elements that run a `@keyframes` rule whose values
//! need the element: `var()`, `em`, `vh` or `currentcolor`, and the functions
//! of a `transform` that do. The rule is
//! written out with what the element knows in place, and read as the
//! sheet's own are. A memo keyed by what was written keeps each, so that a
//! steady frame allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Color = @import("../../geometry.zig").Color;
const style = @import("../../style.zig");
const figure = @import("../../style/figure.zig");
const animations = @import("../../animation.zig");
const logical = @import("../logical.zig");
const Motions = @import("../Motions.zig");
const css_values = @import("../values.zig");
const Core = @import("../../Window.zig");
const keyframe_words = @import("keyframe_words.zig");
const Resolver = @import("Resolver.zig");
const starting_styles = @import("starting.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const Rules = @import("Rules.zig");
const OwnKeyframes = @This();

memo: std.hash_map.Auto(Key, Made) = .empty,
/// What `memo` holds.
arena: std.heap.ArenaAllocator.State = .init,
/// What `forget` took from `arena`, which running animations point into
/// until the restyle that follows it.
forgotten: std.heap.ArenaAllocator.State = .init,
/// Room for the rules written out for one element.
text: std.ArrayList(u8) = .empty,
/// How many animations `memo` holds before `isFull`.
limit: u32 = 256,

/// What the sheet gives elements, or what one of them makes of it.
const Made = union(enum) { animation: *const style.Animation, starting: *const animations.Starting, transform: ?*const style.TransformList };

/// What tells the animation, the starting style or the transform of one element
/// from another's.
const Key = struct {
    /// What the sheet gives them.
    given: Made,
    /// A hash of its keyframes' rules, as written out, of what its CSS-wide
    /// keywords give, and of the element's zoom, flow and color.
    digest: u64,
};

pub fn deinit(kept: *OwnKeyframes, gpa: Allocator) void {
    kept.reset(gpa);
    kept.memo.deinit(gpa);
    kept.text.deinit(gpa);
    kept.* = undefined;
}

/// Forgets every animation, whose keyframes belong to a sheet that went.
pub fn reset(kept: *OwnKeyframes, gpa: Allocator) void {
    kept.memo.clearRetainingCapacity();
    kept.arena.promote(gpa).deinit();
    kept.arena = .init;
    kept.forgotten.promote(gpa).deinit();
    kept.forgotten = .init;
}

/// Whether values that changed from frame to frame filled the memo, after
/// which the cascade forgets it and restyles every view.
pub fn isFull(kept: *const OwnKeyframes) bool {
    return kept.memo.count() > kept.limit;
}

/// Forgets every animation while the sheet stays. What the last call forgot
/// is freed.
pub fn forget(kept: *OwnKeyframes, gpa: Allocator) void {
    kept.memo.clearRetainingCapacity();
    kept.forgotten.promote(gpa).deinit();
    kept.forgotten = kept.arena;
    kept.arena = .init;
}

/// Frees what `forget` forgot, once no element runs through it.
pub fn freeForgotten(kept: *OwnKeyframes, gpa: Allocator) void {
    kept.forgotten.promote(gpa).deinit();
    kept.forgotten = .init;
}

/// `animation`, a list that `styles.motions` built, or where some of its
/// keyframes need the element, a list whose keyframes hold what they compute
/// to for the element of `parent`, whose zoom is `zoom` and whose flow is `flow`.
/// `element` is that element. The list lives until `reset` or the second
/// `forget`.
pub fn resolve(kept: *OwnKeyframes, gpa: Allocator, styles: *Styles, parent: *Styles.Parent, animation: *const style.Animation, zoom: f32, flow: logical.Flow, element: *const keyframe_words.Element) Allocator.Error!*const style.Animation {
    const motions = &styles.motions;
    kept.text.clearRetainingCapacity();
    var out: std.Io.Writer.Allocating = .fromArrayList(gpa, &kept.text);
    defer kept.text = out.toArrayList();
    var hasher: std.hash.Wyhash = .init((@as(u64, @as(u8, @bitCast(flow))) << 32) | @as(u32, @bitCast(zoom)));
    var at: ?*const style.Animation = animation;
    while (at) |item| : (at = item.next) {
        const waiting = motions.waiting.get(item) orelse continue;
        try writeRule(gpa, &out, styles, parent, waiting.rule, flow, &hasher, element);
        out.writer.writeByte(0) catch return error.OutOfMemory;
    }
    if (out.written().len == 0) return animation;
    const color = if (styles.rules.keyframe_needs.contains(.color)) parent.own_color else null;
    if (color) |own| hasher.update(&.{ own.r, own.g, own.b, own.a });
    hasher.update(out.written());
    const key: Key = .{ .given = .{ .animation = animation }, .digest = hasher.final() };
    if (kept.memo.get(key)) |found| return found.animation;
    try kept.memo.ensureUnusedCapacity(gpa, 1);
    var arena = kept.arena.promote(gpa);
    defer kept.arena = arena.state;
    const made = try read(gpa, &arena, styles, animation, color, zoom, flow, element, out.written());
    kept.memo.putAssumeCapacity(key, .{ .animation = made });
    return made;
}

/// `starting`, which `styles.motions` built, or where some of its values need the
/// element, what they compute to for `resting`, that of `around`. It lives as long
/// as what `resolve` gives.
pub fn resolveStarting(kept: *OwnKeyframes, core: *Core, around: *const Styles.Parent, resting: *const keyframe_words.Element, starting: *const animations.Starting) Allocator.Error!*const animations.Starting {
    const place = starting.place orelse return starting;
    const styles = resting.styles;
    const gpa = core.gpa;
    var parent = around.*;
    var up = resting.up.*;
    var element = resting.*;
    element.up = &up;
    try enterStarting(core, &parent, &element);
    // `revert-layer` rolls back to what these rules declare too.
    const outside = styles.rules.enterStarting();
    defer styles.rules.leaveStarting(outside);
    const motions = &styles.motions;
    kept.text.clearRetainingCapacity();
    var out: std.Io.Writer.Allocating = .fromArrayList(gpa, &kept.text);
    defer kept.text = out.toArrayList();
    var hasher: std.hash.Wyhash = .init((@as(u64, place) << 32) | @as(u32, @bitCast(element.zoom)));
    var waiting = motions.waitingStarts(place);
    while (waiting.next()) |winner| {
        const read_start = &motions.startings[winner];
        out.writer.writeAll("own { ") catch return error.OutOfMemory;
        try writeValue(gpa, &out, &parent, read_start.declaration, styles.rules.starting_needs, read_start.layer, motions.rares.keys()[place].flow, &hasher, &element);
        out.writer.writeAll("} ") catch return error.OutOfMemory;
    }
    out.writer.writeByte(0) catch return error.OutOfMemory;
    if (styles.rules.starting_needs.contains(.color)) {
        const ink = element.ink();
        hasher.update(&.{ ink.r, ink.g, ink.b, ink.a });
    }
    hasher.update(out.written());
    const key: Key = .{ .given = .{ .starting = starting }, .digest = hasher.final() };
    if (kept.memo.get(key)) |found| return found.starting;
    try kept.memo.ensureUnusedCapacity(gpa, 1);
    var arena = kept.arena.promote(gpa);
    defer kept.arena = arena.state;
    const made = try motions.readStartingOf(gpa, &arena, place, &element, out.written()[0 .. out.written().len - 1 :0]);
    kept.memo.putAssumeCapacity(key, .{ .starting = made });
    return made;
}

/// The functions that `list`, one of `Motions.waiting_transforms`, has for the
/// element of `parent`, whose zoom is `zoom`, or null where a motion moves what
/// they need, since each frame would make others. They live as long as what
/// `resolve` gives.
pub fn resolveTransform(kept: *OwnKeyframes, gpa: Allocator, styles: *Styles, parent: *Styles.Parent, list: *const style.TransformList, zoom: f32) Allocator.Error!?*const style.TransformList {
    const motions = &styles.motions;
    const d = motions.waiting_transforms.get(list) orelse return list;
    const sheet = &styles.rules.sheet;
    const value = sheet.declarations[d].value;
    var tokens = sheet.tokens[value.start..value.end];
    var contextual: Rules.Contextual = .{ .declaration = d, .property = .background, .needs = Rules.needsOf(tokens, sheet.source, .background) };
    var context = parent.contextOf(styles, contextual);
    if (contextual.needs.contains(.customs)) {
        tokens = try styles.resolver.substitute(gpa, sheet, &styles.customs, context.customs, contextual.needs, tokens) orelse return null;
        if (styles.customs.isMoving(tokens)) return null;
        contextual.needs = Rules.needsOf(tokens, styles.customs.sourceOf(sheet.source), .background);
        context = parent.contextOf(styles, contextual);
    }
    kept.text.clearRetainingCapacity();
    var out: std.Io.Writer.Allocating = .fromArrayList(gpa, &kept.text);
    defer kept.text = out.toArrayList();
    out.writer.writeAll("own { transform: ") catch return error.OutOfMemory;
    if (!(Resolver.writeValue(&out.writer, styles.customs.sourceOf(sheet.source), .background, tokens, context, &styles.resolver.place, .regular) catch return error.OutOfMemory)) return null;
    out.writer.writeAll(" }\x00") catch return error.OutOfMemory;
    var hasher: std.hash.Wyhash = .init(@as(u32, @bitCast(zoom)));
    hasher.update(out.written());
    const key: Key = .{ .given = .{ .transform = list }, .digest = hasher.final() };
    if (kept.memo.get(key)) |found| return found.transform;
    try kept.memo.ensureUnusedCapacity(gpa, 1);
    var arena = kept.arena.promote(gpa);
    defer kept.arena = arena.state;
    const made = try Motions.readTransformOf(gpa, &arena, out.written()[0 .. out.written().len - 1 :0], zoom);
    kept.memo.putAssumeCapacity(key, .{ .transform = made });
    return made;
}

/// Gives `parent`, that of `element`, and `element.up` what the element knows where
/// the rules inside `@starting-style` apply as well, and inherits from the
/// after-change style of the element around it (css-transitions-2
/// §defining-before-change-style).
fn enterStarting(core: *Core, parent: *Styles.Parent, element: *const keyframe_words.Element) Allocator.Error!void {
    const styles = element.styles;
    const rules = &styles.rules;
    const up = element.up;
    const settled = try starting_styles.settledAround(styles, core, up.element);
    if (settled) |found| {
        try starting_styles.settle(styles, core, up, found);
        parent.around = core.groups.get(found.group);
        parent.color = parent.around.color;
    }
    if (settled != null or starting_styles.startsCustoms(rules, element.entries)) up.customs = try starting_styles.customsOf(styles, core, up.element, element.entries);
    const outside = rules.enterStarting();
    defer rules.leaveStarting(outside);
    for ([_]Style.Property{ .font_size, .line_height, .color }) |property| {
        const winner = Styles.winnerBelow(rules, element.entries, property, .highest, null, up);
        const is_starting = if (winner) |found| rules.starting_rules.isSet(Styles.ruleOf(rules, element.entries, property, found.rank, up).?) else false;
        // The rest is as the element shows it.
        if (!is_starting and (settled == null or (winner == null and element.own.get(property) != .inherit))) continue;
        const value = if (winner) |found| Styles.resolveFrom(rules, element.entries, property, found.rank, found.value, &Style.agent, up, element.ink()) orelse .inherit else .inherit;
        switch (property) {
            .font_size => up.font_size = if (value == .inherit) up.around.size else value.length,
            .line_height => up.line_height = if (value == .inherit) up.around.line_height else value.length,
            else => up.own_color = if (value == .inherit) up.around.color else value.color,
        }
    }
    if (up.failure) |err| return err;
    parent.customs = up.customs;
    parent.font_size = up.font_size;
    parent.line_height = up.line_height;
    parent.own_color = up.own_color;
}

/// Writes the `@keyframes` rule `rule` of the sheet with what `parent`'s
/// element knows in the place of what its values need, as `writeValue` does.
fn writeRule(gpa: Allocator, out: *std.Io.Writer.Allocating, styles: *Styles, parent: *Styles.Parent, rule: u32, flow: logical.Flow, hasher: *std.hash.Wyhash, element: *const keyframe_words.Element) Allocator.Error!void {
    const sheet = &styles.rules.sheet;
    out.writer.writeAll("@keyframes own { ") catch return error.OutOfMemory;
    var inside = sheet.children(rule);
    while (inside.next()) |k| {
        const keyframe = sheet.rules[k];
        if (keyframe.kind != .keyframe) continue;
        out.writer.print("{s} {{ ", .{sheet.rangeText(keyframe.prelude)}) catch return error.OutOfMemory;
        for (sheet.declarations[keyframe.declarations.start..keyframe.declarations.end], keyframe.declarations.start..) |declaration, d| {
            if (declaration.important or declaration.property == .custom) continue;
            try writeValue(gpa, out, parent, @intCast(d), styles.rules.keyframe_needs, null, flow, hasher, element);
        }
        out.writer.writeAll("} ") catch return error.OutOfMemory;
    }
    out.writer.writeAll("}") catch return error.OutOfMemory;
}

/// Writes the declaration `d` of the sheet, which has one of `needs`, with what
/// `parent`'s element knows in place, after an `unset` that stands where a `var()`
/// makes it no value of its property (css-variables-1
/// §invalid-at-computed-value-time). It adds to `hasher` what a CSS-wide keyword
/// gives `element`, in the layer at `layer` for a starting style.
fn writeValue(gpa: Allocator, out: *std.Io.Writer.Allocating, parent: *Styles.Parent, d: u32, needs: Rules.Needs, layer: ?u32, flow: logical.Flow, hasher: *std.hash.Wyhash, element: *const keyframe_words.Element) Allocator.Error!void {
    const styles = element.styles;
    const sheet = &styles.rules.sheet;
    const declaration = sheet.declarations[d];
    const name = sheet.propertyName(declaration);
    const known = declaration.property.text() orelse return;
    // `currentcolor` in `color` is the parent's color.
    const contextual: Rules.Contextual = .{ .declaration = d, .property = if (std.ascii.eqlIgnoreCase(name, "color")) .color else .background, .needs = needs };
    const may_be_unset = css_values.hasVar(sheet.tokens[declaration.value.start..declaration.value.end], sheet.source);
    if (may_be_unset) out.writer.print("{s}: unset; ", .{name}) catch return error.OutOfMemory;
    const start = out.written().len;
    try styles.resolver.writeDeclaration(gpa, out, sheet, &styles.customs, contextual, parent.contextOf(styles, contextual), parent.around.font.weight);
    const written = std.mem.trim(u8, out.written()[@min(start + name.len + 1, out.written().len)..], " ;");
    // No property that moves takes a block, and what follows one would declare.
    if (std.mem.findScalar(u8, written, '{') != null) out.shrinkRetainingCapacity(start);
    const word = Style.Value.keyword(written) orelse if (may_be_unset and isInherited(known)) .unset else return;
    figure.hashValue(hasher, try element.read(.{ .name = known, .value = word, .layer = layer }, flow));
}

/// Whether `unset` gives a property that `name` sets what the parent has.
fn isInherited(name: []const u8) bool {
    if (std.mem.eql(u8, name, "all")) return true;
    return for (Style.propertiesOf(name)) |property| {
        if (property.isInherited()) break true;
    } else false;
}

/// A copy of `animation` whose items that wait run through the keyframes of
/// `written`, a rule and a NUL for each.
fn read(gpa: Allocator, arena: *std.heap.ArenaAllocator, styles: *const Styles, animation: *const style.Animation, color: ?Color, zoom: f32, flow: logical.Flow, element: *const keyframe_words.Element, written: []const u8) Allocator.Error!*const style.Animation {
    var rest = written;
    var first: ?*style.Animation = null;
    var last: ?*style.Animation = null;
    var at: ?*const style.Animation = animation;
    while (at) |item| : (at = item.next) {
        const copy = try arena.allocator().create(style.Animation);
        copy.* = item.*;
        copy.next = null;
        if (styles.motions.waiting.get(item)) |waiting| {
            const len = std.mem.findScalar(u8, rest, 0).?;
            copy.keyframes = try styles.motions.readKeyframesOf(gpa, arena, &styles.rules, rest[0..len :0], item, color, zoom, flow, waiting.fixed, element);
            rest = rest[len + 1 ..];
        }
        if (last) |previous| previous.next = copy else first = copy;
        last = copy;
    }
    return first.?;
}

const testing = std.testing;
const examples = @import("examples.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;

const pair: examples.Element = .{ .children = &.{
    .{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{ "box", "a" }) } },
    .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{ "box", "b" }) } },
} };

/// The background that the element named `id` shows.
fn background(window: *const TestWindow, id: Tape.Id) ?Color {
    const nodes = window.core.views.items(.tape)[0].nodes.slice();
    return nodes.items(.paint)[examples.find(window, id)].background;
}

test "var(), em, currentcolor and calc() of a keyframe are those of each element that runs it (css-animations-1 §keyframes)" {
    var window = try examples.open(&pair,
        \\@keyframes grow {
        \\  from { width: 0px; height: 0px; background-color: currentcolor; transform: none }
        \\  to { width: var(--to); height: calc(4em + 2px); background-color: currentcolor; transform: translateX(2em) }
        \\}
        \\.box { animation: grow 4s linear -2s paused }
        \\.a { --to: 100px; font-size: 10px; color: #ff0000 }
        \\.b { --to: calc(3em); font-size: 20px; color: #0000ff }
    );
    defer window.deinit();
    const a = examples.rect(&window, .named("a"));
    const b = examples.rect(&window, .named("b"));
    try testing.expectEqual(@as([2]f32, .{ 50, 21 }), .{ a.w, a.h });
    try testing.expectEqual(@as([2]f32, .{ 30, 41 }), .{ b.w, b.h });
    try testing.expectEqual(@as(Color, .rgb(0xff0000)), background(&window, .named("a")));
    try testing.expectEqual(@as(Color, .rgb(0x0000ff)), background(&window, .named("b")));
}

test "a later declaration at the same offset wins, an invalid var() is unset, and an important declaration holds" {
    var window = try examples.open(&pair,
        \\@keyframes grow {
        \\  from { width: 0px; height: 10px; padding-top: 10px }
        \\  to { width: var(--to); height: var(--none); padding-top: var(--none); min-width: 8em }
        \\  100% { width: 40px }
        \\}
        \\.box { height: 30px; padding-top: 30px; font-size: 10px; --to: 100px; animation: grow 4s linear -2s paused }
        \\.b { min-width: 0px !important }
        \\.a { min-width: 0px }
    );
    defer window.deinit();
    const a = examples.rect(&window, .named("a"));
    const b = examples.rect(&window, .named("b"));
    // The height is `auto` from half way on, and the padding is half way to 0.
    try testing.expectEqual(@as([2]f32, .{ 40, 5 }), .{ a.w, a.h });
    try testing.expectEqual(@as([2]f32, .{ 20, 5 }), .{ b.w, b.h });
}

test "a keyframe in vw follows the window, and a memo that filled up is made again" {
    var window = try examples.open(&pair,
        \\@keyframes grow { from { width: 0px } to { width: 50vw } }
        \\.box { height: 10px; animation: grow 4s linear -2s paused }
    );
    defer window.deinit();
    const kept = &window.core.styles.?.own_keyframes;
    const width = window.core.scene.viewport.w;
    try testing.expectEqual(width / 4, examples.rect(&window, .named("a")).w);
    // Two elements that read the same share what was read.
    try testing.expectEqual(@as(u32, 1), kept.memo.count());
    kept.limit = 1;
    for ([_]f32{ 400, 200, 600, 200 }) |next| {
        try window.dispatch(.{ .resize = .{ .size = .{ .w = next, .h = 200 }, .scale = 1 } });
        try window.frame();
        try testing.expectEqual(next / 4, examples.rect(&window, .named("a")).w);
        try testing.expectEqual(next / 4, examples.rect(&window, .named("b")).w);
        window.core.invalidate(@import("../../Window.zig").root);
        try window.frame();
        try testing.expectEqual(next / 4, examples.rect(&window, .named("a")).w);
        try testing.expect(kept.memo.count() <= 2);
    }
}

test "zoom multiplies the lengths of a keyframe and what calc() and matrix() move by, and no percentage (css-viewport-1 §zoom-property)" {
    var window = try examples.open(&pair,
        \\@keyframes grow {
        \\  from { width: 0px; height: 0%; transform: translate(calc(50% + 2px), 4px) }
        \\  to { width: calc(4px + 1em); height: 100%; transform: matrix(0, 2, -2, 0, 10, 20) }
        \\}
        \\.box { height: 30px; font-size: 10px; animation: grow 4s linear -2s paused }
        \\.b { zoom: 2 }
    );
    defer window.deinit();
    try testing.expectEqual(@as(f32, 7), examples.rect(&window, .named("a")).w);
    try testing.expectEqual(@as(f32, 14), examples.rect(&window, .named("b")).w);
    const list = window.core.styles.?.views.items[0].motions.items;
    for (list, [_]f32{ 1, 2 }) |declared, zoom| {
        const frames = declared.animation.?.keyframes.frames;
        const from = frames[0].transform.?;
        try testing.expectEqual([4]f32{ 2 * zoom, 4 * zoom, 0.5, 0 }, .{ from.translate.x, from.translate.y, from.translate_fraction.x, from.translate_fraction.y });
        const to = frames[1].functions.?[0].matrix;
        try testing.expectEqual([6]f32{ 10 * zoom, 20 * zoom, 0, -2, 2, 0 }, .{ to.r0.w, to.r1.w, to.r0.x, to.r0.y, to.r1.x, to.r1.y });
    }
}
