//! The transitions and the animations of `font-size` (css-transitions-1 §3,
//! css-animations-1 §4). Every `em` of an element and every text inside it
//! follow its font size, so no value of the tape moves: `apply` finds the size
//! the element shows now and computes the element again from it, in each frame
//! that `CustomMotions.isMoving` asks for.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("../../animation.zig");
const motion = @import("../../motion.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const state_looks = @import("../invalidate/looks.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const CustomMotions = @import("CustomMotions.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");

/// Steps by `step` what moves the font size of the element of `up`, whose
/// style `styled` the cascade just made of the entries `entries` over
/// `declared`, and computes the style again from the size it shows, where that
/// is another than its declarations make.
pub fn apply(styles: *Styles, core: *const Core, entries: []const u32, declared: *const Style, up: *Styles.Parent, styled: *state_looks.Styled, step: *const CustomMotions.Step) Allocator.Error!void {
    const element = step.place.element;
    const end = up.font_size.?;
    const animated = if (step.animations.len == 0 or isImportant(&styles.rules, entries, .font_size)) null else try animatedSize(styles, up, element, step.animations, end, step.now);
    const transition = step.transitions.get(.font_size) orelse {
        styles.custom_motions.dropSize(element);
        return compute(styles, entries, declared, up, styled, animated orelse end, null);
    };
    // Neither does an element that is not drawn start a transition
    // (css-transitions-1 §3).
    const is_held = animated != null or styled.computed.display == .none;
    const moved = try transit(styles, core, up.element, step, end, transition, is_held);
    try compute(styles, entries, declared, up, styled, animated orelse moved, if (animated == null) step else null);
}

/// Computes `styled` again with `size` as the element's font size, where it
/// is another than the cascade gave it. A motion that goes past its ends stops
/// at no size (css-values-4 §combining-range). What the transitions of `step` move
/// beside the font size keeps its value, since it goes to what the end of the
/// font size makes it (css-transitions-1 §3, the after-change style).
fn compute(styles: *Styles, entries: []const u32, declared: *const Style, up: *Styles.Parent, styled: *state_looks.Styled, moved_size: f32, step: ?*const CustomMotions.Step) Allocator.Error!void {
    const size = @max(moved_size, 0);
    if (size == up.font_size.?) return;
    // A frame of the size writes more than what reads a live value.
    styles.live_readers.is_noting = false;
    const around = up.own;
    defer up.own = around;
    var own: Styles.Own = if (around) |known| known.* else .{};
    own.attached.insert(.font_size);
    own.shows_size = true;
    up.own = &own;
    var sized = declared.*;
    sized.font_size = size;
    // The looks go over the style of the element in no state.
    const resting = if (styled.looks == null) entries else resting: {
        styles.scratch.clearRetainingCapacity();
        for (entries) |entry| {
            if (styles.rules.index.entries[entry].requires.count() == 0) try styles.scratch.append(up.core.gpa, entry);
        }
        break :resting styles.scratch.items;
    };
    const settled = styled.computed;
    try Styles.cascade(&styles.rules, resting, &sized, up, &styled.computed);
    const moving = step orelse return;
    if (styles.rules.features.intersectWith(comptime .initMany(&.{ .float_shape_motions, .value_motions })).count() != 0) try keepStepped(&styled.computed, up.arena, &settled, moving.transitions);
    var moved: style.Animatable.Set = .empty;
    var at = moving.transition;
    while (at) |item| : (at = item.next) moved.setUnion(item.properties);
    if (moved.count() == 0) return;
    for (std.enums.values(Style.Property)) |property| {
        const animatable = Motions.animatableOf(property) orelse if (property == .background_position) .background_position_x else continue;
        if (moved.contains(animatable)) try keep(&styled.computed, up.arena, &settled, property);
    }
}

/// Gives `computed` what `settled` has of each property but the size that
/// `transitions` move. Out of line, as few sheets move another.
noinline fn keepStepped(computed: *Style, arena: Allocator, settled: *const Style, transitions: *const Motions.StepTransitions) Allocator.Error!void {
    var steps = transitions.moves.differenceWith(.initOne(.font_size)).iterator();
    while (steps.next()) |property| try keep(computed, arena, settled, property);
}

/// Gives `computed` the value that `settled` has of `property`.
fn keep(computed: *Style, arena: Allocator, settled: *const Style, property: Style.Property) Allocator.Error!void {
    if (!settled.eqlProperty(computed, property)) try computed.set(arena, property, settled.get(property));
}

/// Whether an important declaration among `entries` gives `property`, which
/// holds it against an animation (css-cascade-5 §cascade-sort).
pub fn isImportant(rules: *const Rules, entries: []const u32, property: Style.Property) bool {
    for (entries) |entry| {
        for (rules.applicationsOf(entry)) |application| {
            if (application.property == property and application.is_important) return true;
        }
    }
    return false;
}

/// The size in pixels that `element` shows in `step` on its way to `end`, which
/// its declarations make. A change of that starts or changes a transition along
/// `timing`, and none while `is_held`.
fn transit(styles: *Styles, core: *const Core, element: tree.Element, step: *const CustomMotions.Step, end: f32, timing: *const Motions.StepTransition, is_held: bool) Allocator.Error!f32 {
    const motions = &styles.custom_motions;
    const place = &step.place;
    const now = step.now;
    const found = try motions.sizes.getOrPut(core.gpa, place.element);
    const size = found.value_ptr;
    const before: CustomMotions.Size = if (found.found_existing) size.* else .{
        .view = place.view,
        .node = place.node,
        .stamp = place.stamp,
        .end = if (step.start) |start| start.up.font_size.? else (if (step.comes) null else sizeBefore(styles, core, element, place.element)) orelse end,
    };
    var next = before.transition;
    if (next) |running| if (is_held or running.isDone(now)) {
        next = null;
    };
    if (!is_held and before.end != end) {
        const to: motion.css.Vector = @splat(end);
        if (!step.comes and isCarried(core, motions, element, false, now)) {
            if (next) |*running| running.to = to;
        } else {
            next = if (next) |running| running.change(to, now, timing.timing, timing.delay) else .init(@splat(before.end), to, now, timing.timing, timing.delay);
        }
    }
    motions.under_way += @intFromBool(next != null);
    motions.under_way -= @intFromBool(before.transition != null);
    size.* = .{
        .view = place.view,
        .node = place.node,
        .stamp = place.stamp,
        .end = end,
        .transition = next,
        .moved = if (before.transition != null) now else before.moved,
    };
    return if (next) |running| running.at(now)[0] else end;
}

/// The size in pixels that `element`, whose key is `key`, had before this
/// restyle, which its first transition starts from, or null where it made no
/// box or nothing kept it.
fn sizeBefore(styles: *const Styles, core: *const Core, element: tree.Element, key: Tape.Key) ?f32 {
    const kept = animation.keptTape(core, element.view);
    const tape = kept orelse &core.views.items(.tape)[element.view];
    const node = if (kept != null) animation.nodeOf(tape, key) orelse return null else element.node;
    const view = &styles.views.items[element.view];
    const groups = view.groups.items;
    if (groups.len != tape.nodes.len or animation.isHidden(tape, node)) return null;
    const size = core.groups.get(groups[node]).size;
    // The groups hold sizes that the zoom of that restyle multiplied.
    return if (node < view.zooms.items.len) size / view.zooms.items[node] else size;
}

/// Forgets the groups of view `row`, whose body ran since its restyle, where
/// the window kept no tape that says which elements they were of. Out of
/// line, as few sheets move a property of `Motions.Stepped`.
pub noinline fn forgetUnkept(styles: *Styles, core: *const Core, row: u32) void {
    if (animation.keptTape(core, row) == null) styles.views.items[row].groups.clearRetainingCapacity();
}

/// Whether something moved at `now` that a property of `element` may follow: a
/// custom property of its own, a custom property, the font size or another value
/// that CSS inherits of an element around it, or, where `follows_size`, its own font size in an
/// animation. Such a change goes along what carries it and starts no
/// transition of its own, as the after-change style holds none
/// (css-transitions-1 §3).
pub fn isCarried(core: *const Core, motions: *const CustomMotions, element: tree.Element, follows_size: bool, now: Io.Timestamp) bool {
    var at: ?tree.Element = element;
    var is_around = false;
    while (at) |carrier| : (at = tree.parent(core, carrier)) {
        const key = core.views.items(.tape)[carrier.view].nodes.items(.key)[carrier.node];
        if (motions.showed.get(key)) |showed| if (isAt(showed.moved, now)) return true;
        var own = motions.animationsOf(key);
        while (own.next()) |animated| {
            if ((is_around or animated.moves_customs or (follows_size and animated.moves_size)) and isAt(animated.moved, now)) return true;
        }
        if (is_around) {
            if (motions.sizes.get(key)) |size| if (isAt(size.moved, now)) return true;
            if (motions.values.getPtr(key)) |moving| if (isAt(moving.moved, now)) return true;
        }
        is_around = true;
    }
    return false;
}

fn isAt(moved: ?Io.Timestamp, now: Io.Timestamp) bool {
    return if (moved) |time| time.nanoseconds == now.nanoseconds else false;
}

/// The size in pixels that `animations`, those of the element of `up` whose
/// key is `key`, show at `now`, each over those before it and the first over its
/// own `size`, or null while none applies one.
fn animatedSize(styles: *Styles, up: *Styles.Parent, key: Tape.Key, animations: []const Motions.CustomAnimation, size: f32, now: Io.Timestamp) Allocator.Error!?f32 {
    var shown: ?f32 = null;
    for (animations) |*item| {
        const at = styles.custom_motions.progressOf(key, item, now) orelse continue;
        const under = shown orelse size;
        var stops: CustomMotions.Stops(f32) = .{ .own = under, .easing = item.easing };
        for (item.steps) |frame| {
            if (frame.property != .font_size) continue;
            const value = try sizeOf(styles, up, frame.value, size) orelse continue;
            stops.add(&frame, if ((frame.composition orelse item.composition) == .replace) value else under + value);
        }
        const interval = stops.between(at) orelse continue;
        // An easing may overshoot, and a size is not negative (css-fonts-4
        // §font-size-prop).
        shown = @max(std.math.lerp(interval.from, interval.to, interval.fraction), 0);
    }
    return shown;
}

/// The size in pixels that `value`, which a keyframe declares, gives the
/// element of `up`, whose own is `size`, or null where it is not valid.
fn sizeOf(styles: *Styles, up: *Styles.Parent, value: u32, size: f32) Allocator.Error!?f32 {
    const read = Styles.valueAt(&styles.rules, value, up) orelse return null;
    return switch (read) {
        .initial => Style.initial.font_size.?,
        .inherit, .unset, .revert => up.around.size,
        .revert_layer, .revert_rule => size,
        else => {
            var computed: Style = .{};
            try computed.set(up.arena, .font_size, read);
            return computed.font_size;
        },
    };
}

/// Adds to `styles.stated` each element whose transition moves its font size,
/// for `Styles.settle` to compute again. An element that went ends its
/// transition.
pub noinline fn reach(styles: *Styles, core: *const Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    var i = motions.sizes.count();
    while (i > 0) {
        i -= 1;
        const size = motions.sizes.values()[i];
        if (size.transition == null) continue;
        const key = motions.sizes.keys()[i];
        const element = Styles.movingElement(core, key, size.view, size.node) orelse {
            motions.dropSize(key);
            continue;
        };
        try state(styles, core, element);
    }
}

/// Adds `element` to `styles.stated` once.
pub fn state(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!void {
    for (styles.stated.items) |stated| if (std.meta.eql(stated, element)) return;
    try styles.stated.append(core.gpa, element);
}
