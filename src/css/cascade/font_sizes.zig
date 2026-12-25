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

/// Steps what moves the font size of the element of `up`, whose style `styled`
/// the cascade just made of the entries `entries` over `declared`, and
/// computes the style again from the size it shows, where that is another
/// than its declarations make. Out of line, as few sheets move a font size.
pub noinline fn apply(styles: *Styles, core: *const Core, entries: []const u32, declared: *const Style, up: *Styles.Parent, styled: *state_looks.Styled) Allocator.Error!void {
    if (up.failure != null) return;
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const now = core.scene.animations.now;
    const place = styles.placeOf(core, up.element);
    const subject: Rules.Subject = .{ .core = core, .element = up.element };
    const built = try styles.motions.resolve(gpa, &styles.rules, entries, &subject);
    // `CustomMotions.follow` stepped them in a sheet whose custom properties
    // move.
    const animations = try motions.placed(gpa, place, built.custom_animations);
    if (!styles.steps_customs or !styles.moves_customs) try motions.stepAnimations(gpa, &styles.customs, place, animations, now);
    const end = up.font_size.?;
    const animated = if (animations.len == 0 or isImportant(&styles.rules, entries)) null else try animatedSize(styles, up, place.element, animations, end, now);
    const transition = styles.motions.sizeTransitionOf(built) orelse {
        motions.dropSize(place.element);
        return compute(styles, entries, declared, up, styled, animated orelse end, null);
    };
    // Neither does an element that is not drawn start a transition
    // (css-transitions-1 §3).
    const is_held = animated != null or styled.computed.display == .none;
    const moved = try transit(styles, core, up.element, place, end, transition, is_held, now);
    if (animated) |size| return compute(styles, entries, declared, up, styled, size, null);
    try compute(styles, entries, declared, up, styled, moved, built.transition);
}

/// Computes `styled` again with `size` as the element's font size, where it
/// is another than the cascade gave it. What `transition` moves beside the
/// font size keeps its value, since it goes to what the end of the font size
/// makes it (css-transitions-1 §3, the after-change style).
fn compute(styles: *Styles, entries: []const u32, declared: *const Style, up: *Styles.Parent, styled: *state_looks.Styled, size: f32, transition: ?*const style.Transition) Allocator.Error!void {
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
    var moved: style.Animatable.Set = .empty;
    var at = transition;
    while (at) |item| : (at = item.next) moved.setUnion(item.properties);
    if (moved.count() == 0) return;
    for (std.enums.values(Style.Property)) |property| {
        const animatable = Motions.animatableOf(property) orelse continue;
        if (moved.contains(animatable) and !settled.eqlProperty(&styled.computed, property)) try styled.computed.set(up.arena, property, settled.get(property));
    }
}

/// Whether an important declaration among `entries` gives the font size,
/// which holds it against an animation (css-cascade-5 §cascade-sort).
fn isImportant(rules: *const Rules, entries: []const u32) bool {
    for (entries) |entry| {
        for (rules.applicationsOf(entry)) |application| {
            if (application.property == .font_size and application.is_important) return true;
        }
    }
    return false;
}

/// The size in pixels that `element`, at `place`, shows at `now` on its way
/// to `end`, which its declarations make. A change of that starts or changes
/// a transition along `timing`, and none while `is_held`.
fn transit(styles: *Styles, core: *const Core, element: tree.Element, place: CustomMotions.Place, end: f32, timing: Motions.SizeTransition, is_held: bool, now: Io.Timestamp) Allocator.Error!f32 {
    const motions = &styles.custom_motions;
    const found = try motions.sizes.getOrPut(core.gpa, place.element);
    const size = found.value_ptr;
    const before: CustomMotions.Size = if (found.found_existing) size.* else .{
        .view = place.view,
        .node = place.node,
        .stamp = place.stamp,
        .end = sizeBefore(styles, core, element, place.element) orelse end,
    };
    var next = before.transition;
    if (next) |running| if (is_held or running.isDone(now)) {
        next = null;
    };
    if (!is_held and before.end != end) {
        const to: motion.css.Vector = @splat(end);
        if (isCarried(core, motions, element, now)) {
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
    const groups = styles.views.items[element.view].groups.items;
    if (groups.len != tape.nodes.len or animation.isHidden(tape, node)) return null;
    return core.groups.get(groups[node]).size;
}

/// Forgets the groups of view `row`, whose body ran since its restyle, where
/// the window kept no tape that says which elements they were of. Out of
/// line, as few sheets move a font size.
pub noinline fn forgetUnkept(styles: *Styles, core: *const Core, row: u32) void {
    if (animation.keptTape(core, row) == null) styles.views.items[row].groups.clearRetainingCapacity();
}

/// Whether something moved at `now` that the font size of `element` may
/// follow: a custom property of its own, or a custom property or the font
/// size of an element around it. Such a change goes along what carries it and
/// starts no transition of its own, as the after-change style holds none
/// (css-transitions-1 §3).
fn isCarried(core: *const Core, motions: *const CustomMotions, element: tree.Element, now: Io.Timestamp) bool {
    var at: ?tree.Element = element;
    var is_around = false;
    while (at) |carrier| : (at = tree.parent(core, carrier)) {
        const key = core.views.items(.tape)[carrier.view].nodes.items(.key)[carrier.node];
        if (motions.showed.get(key)) |showed| if (isAt(showed.moved, now)) return true;
        for (motions.animated.items) |animated| {
            if (animated.element == key and (is_around or animated.moves_customs) and isAt(animated.moved, now)) return true;
        }
        if (is_around) if (motions.sizes.get(key)) |size| if (isAt(size.moved, now)) return true;
        is_around = true;
    }
    return false;
}

fn isAt(moved: ?Io.Timestamp, now: Io.Timestamp) bool {
    return if (moved) |time| time.nanoseconds == now.nanoseconds else false;
}

/// The size in pixels that `animations`, those of the element of `up` whose
/// key is `key`, show at `now` over its own `size`, or null while none applies
/// one.
fn animatedSize(styles: *Styles, up: *Styles.Parent, key: Tape.Key, animations: []const Motions.CustomAnimation, size: f32, now: Io.Timestamp) Allocator.Error!?f32 {
    var shown: ?f32 = null;
    for (animations) |*item| {
        const at = styles.custom_motions.progressOf(key, item, now) orelse continue;
        var stops: [CustomMotions.max_stops]motion.css.Stop = undefined;
        var sizes: [CustomMotions.max_stops]f32 = undefined;
        var len: usize = 0;
        for (item.sizes) |frame| {
            const value = try sizeOf(styles, up, frame.value, size) orelse continue;
            // css-animations-1 §3: the element's own size stands at 0 and at 1
            // where no keyframe declares one.
            if (len == 0 and frame.offset > 0) {
                stops[0] = .{ .offset = 0, .easing = item.easing };
                sizes[0] = size;
                len = 1;
            }
            // A later declaration at the same offset wins. At a point of a
            // range the size jumps from the one to the other.
            if (len != 0 and stops[len - 1].offset == frame.offset and frame.range == null) len -= 1;
            if (len == stops.len - 1) break;
            stops[len] = .{ .offset = frame.offset, .easing = frame.easing orelse item.easing };
            sizes[len] = value;
            len += 1;
        }
        if (len == 0) continue;
        if (stops[len - 1].offset < 1) {
            stops[len] = .{ .offset = 1, .easing = item.easing };
            sizes[len] = size;
            len += 1;
        }
        const interval: motion.css.Interval = if (len == 1) .{ .first = 0, .second = 0, .fraction = 0 } else motion.css.between(stops[0..len], at);
        // An easing may overshoot, and a size is not negative (css-fonts-4
        // §font-size-prop).
        shown = @max(std.math.lerp(sizes[interval.first], sizes[interval.second], interval.fraction), 0);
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
        const is_reached = for (styles.stated.items) |stated| {
            if (std.meta.eql(stated, element)) break true;
        } else false;
        if (!is_reached) try styles.stated.append(core.gpa, element);
    }
}
