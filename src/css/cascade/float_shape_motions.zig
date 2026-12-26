//! The transitions and the animations of `shape-outside`, `shape-margin` and
//! `shape-image-threshold` (css-transitions-1 §3, css-animations-1 §4). The
//! lines beside a float wrap around the shape it shows, so `apply` gives the
//! element the one of now in each frame that `CustomMotions.isMoving` asks
//! for, as `font_sizes.zig` does a font size.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("../../animation.zig");
const css = @import("../../motion.zig").css;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const state_looks = @import("../invalidate/looks.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const CustomMotions = @import("CustomMotions.zig");
const font_sizes = @import("font_sizes.zig");
const Holes = @import("Holes.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");
const Outside = style.FloatShape.Outside;
const Shape = style.shape.Shape;

/// Those of `Motions.Stepped` that this file steps.
const properties = [_]Style.Property{ .shape_outside, .shape_margin, .shape_image_threshold };

/// The shape of a float whose transition moves it.
pub const Moving = struct {
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// The two values of `shape-outside` that its transition runs between,
    /// and which of them the element's declarations made last.
    ends: [2]Held = .{ .{}, .{} },
    end: u1 = 0,
    /// From 0, where the element shows the first of `ends`, to 1.
    outside: ?css.Transition = null,
    margin: Number,
    threshold: Number,

    /// A value of `shape-outside`, null for `none`, with its lists in `arena`.
    const Held = struct {
        value: ?Outside = null,
        arena: std.heap.ArenaAllocator.State = .init,

        /// Holds a copy of `value`, which may point into the value it held.
        fn set(held: *Held, gpa: Allocator, value: ?Outside) Allocator.Error!void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const copy = try Holes.copy(.float_shape, arena.allocator(), value);
            held.arena.promote(gpa).deinit();
            held.* = .{ .value = copy, .arena = arena.state };
        }
    };

    /// A length or a number that a transition moves.
    const Number = struct {
        /// What the element's declarations made of it last.
        end: css.Vector,
        transition: ?css.Transition = null,

        /// What it shows at `now` on its way to `end`.
        fn step(number: *Number, end: css.Vector, change: Change, now: Io.Timestamp) css.Vector {
            const before = number.end;
            number.end = end;
            number.transition = change.running(number.transition, now);
            if (!css.eql(before, end)) switch (change) {
                .jumps => {},
                .follows => if (number.transition) |*running| {
                    running.to = end;
                },
                .moves => |timed| number.transition = if (number.transition) |running|
                    running.change(end, now, timed.timing, timed.delay)
                else
                    .init(before, end, now, timed.timing, timed.delay),
            };
            return if (number.transition) |running| running.at(now) else end;
        }
    };

    pub fn deinit(moving: *Moving, gpa: Allocator) void {
        for (&moving.ends) |*held| held.arena.promote(gpa).deinit();
        moving.* = undefined;
    }

    /// Whether a transition moves it.
    pub fn isMoving(moving: *const Moving) bool {
        return moving.outside != null or moving.margin.transition != null or moving.threshold.transition != null;
    }

    /// The `shape-outside` that the element shows at `now` on its way to
    /// `end`, with its lists in `arena` or in `ends`.
    fn stepOutside(moving: *Moving, gpa: Allocator, arena: Allocator, end: ?Outside, change: Change, now: Io.Timestamp) Allocator.Error!?Outside {
        moving.outside = change.running(moving.outside, now);
        if (!Style.eqlDeep(moving.ends[moving.end].value, end)) {
            if (change == .moves)
                try moving.turn(gpa, try moving.shownAt(arena, now), end, change.moves, now)
            else
                try moving.ends[moving.end].set(gpa, end);
        }
        return moving.shownAt(arena, now);
    }

    /// Starts the transition from `shown` to `end`, or turns back the one
    /// that runs from it (css-transitions-1 §3).
    fn turn(moving: *Moving, gpa: Allocator, shown: ?Outside, end: ?Outside, timed: Motions.StepTransition, now: Io.Timestamp) Allocator.Error!void {
        const other = 1 - moving.end;
        if (moving.outside) |running| if (!Style.eqlDeep(shown, end) and Style.eqlDeep(moving.ends[other].value, end)) {
            moving.outside = running.change(vectorOf(other), now, timed.timing, timed.delay);
            // Half way to `end` is half of the way that is left.
            if (!isMovable(shown, end)) if (moving.outside) |*back| {
                back.from = vectorOf(moving.end);
            };
            moving.end = other;
            return;
        };
        const moves = !Style.eqlDeep(shown, end) and (timed.allows_discrete or isMovable(shown, end));
        // `shown` may be in either of the two.
        try moving.ends[other].set(gpa, shown);
        try moving.ends[moving.end].set(gpa, end);
        moving.outside = if (moves) .init(vectorOf(other), vectorOf(moving.end), now, timed.timing, timed.delay) else null;
    }

    fn shownAt(moving: *const Moving, arena: Allocator, now: Io.Timestamp) Allocator.Error!?Outside {
        const to = moving.ends[moving.end].value;
        const running = moving.outside orelse return to;
        if (isMovable(moving.ends[0].value, moving.ends[1].value)) return try between(arena, moving.ends[0].value.?, moving.ends[1].value.?, running.at(now)[0]);
        return if (running.run.output(now) < 0.5) moving.ends[1 - moving.end].value else to;
    }

    fn vectorOf(end: u1) css.Vector {
        return @splat(@as(f32, end));
    }
};

/// What a change of a property does.
const Change = union(enum) {
    /// The element shows its new value at once, and what ran ends.
    jumps,
    /// It goes along what carries it, and what runs goes to the new value.
    follows,
    moves: Motions.StepTransition,

    /// `transition` where it still runs at `now`.
    fn running(change: Change, transition: ?css.Transition, now: Io.Timestamp) ?css.Transition {
        const started = transition orelse return null;
        return if (change == .jumps or started.isDone(now)) null else started;
    }
};

/// Steps what moves the shape of the element of `up`, whose style `styled` the
/// cascade just made of the entries `entries`, and gives the style what it
/// shows now. Out of line, as few sheets move a shape.
pub noinline fn apply(styles: *Styles, core: *const Core, entries: []const u32, up: *Styles.Parent, styled: *state_looks.Styled) Allocator.Error!void {
    if (up.failure != null) return;
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const now = core.scene.animations.now;
    const place = styles.placeOf(core, up.element);
    const subject: Rules.Subject = .{ .core = core, .element = up.element };
    const built = try styles.motions.resolve(gpa, &styles.rules, entries, &subject);
    const is_stepped = (styles.steps_customs and styles.moves_customs) or styles.rules.features.contains(.font_sizes);
    const animations = try motions.placed(gpa, place, built.custom_animations);
    if (!is_stepped) try motions.stepAnimations(gpa, &styles.customs, place, animations, now);
    const own = styled.computed.rare(.float_shape);
    var shown = own.*;
    var animated: Motions.Stepped.Set = .empty;
    if (animations.len != 0) for (properties) |property| {
        if (font_sizes.isImportant(&styles.rules, entries, property)) continue;
        if (try animate(styles, core, up, place.element, animations, property, own, now, &shown)) animated.insert(Motions.Stepped.of(property).?);
    };
    const transitions = styles.motions.stepTransitionsOf(built);
    const has_transition = for (properties) |property| {
        if (transitions.get(Motions.Stepped.of(property).?) != null) break true;
    } else false;
    if (has_transition) {
        // Neither does an element that is not drawn start a transition
        // (css-transitions-1 §3).
        if (styled.computed.display == .none) animated = Motions.Stepped.float_shape;
        try transit(styles, core, up, place, own, transitions, animated, &shown, now);
    } else motions.dropShape(gpa, place.element);
    if (!Style.eqlDeep(shown, own.*)) try styled.computed.setRare(up.arena, .float_shape, shown);
}

/// Gives `shown` each property that the transitions of the element at `place`
/// move, as it is at `now` on its way to that of `own`, but for those of
/// `held`, which start none.
fn transit(styles: *Styles, core: *const Core, up: *Styles.Parent, place: CustomMotions.Place, own: *const Style.FloatShape, transitions: Motions.StepTransitions, held: Motions.Stepped.Set, shown: *Style.FloatShape, now: Io.Timestamp) Allocator.Error!void {
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const moving = motions.shapes.getPtr(place.element) orelse started: {
        const before = shapeBefore(styles, core, up.element, place.element) orelse own.*;
        // An element with no shape has nothing to move.
        if (Style.eqlDeep(before, Style.FloatShape{}) and Style.eqlDeep(own.*, Style.FloatShape{})) return;
        var started: Moving = .{
            .view = place.view,
            .node = place.node,
            .stamp = place.stamp,
            .margin = .{ .end = marginVector(before.shape_margin) },
            .threshold = .{ .end = @splat(before.shape_image_threshold) },
        };
        errdefer started.deinit(gpa);
        try started.ends[0].set(gpa, valueOf(before.shape_outside));
        try motions.shapes.put(gpa, place.element, started);
        break :started motions.shapes.getPtr(place.element).?;
    };
    moving.view = place.view;
    moving.node = place.node;
    moving.stamp = place.stamp;
    const was_moving = moving.isMoving();
    defer {
        motions.under_way += @intFromBool(moving.isMoving());
        motions.under_way -= @intFromBool(was_moving);
    }
    const is_carried = font_sizes.isCarried(core, motions, up.element, true, now);
    for (properties) |property| {
        const stepped = Motions.Stepped.of(property).?;
        const change: Change = if (held.contains(stepped))
            .jumps
        else if (transitions.get(stepped)) |timed|
            if (is_carried) .follows else .{ .moves = timed }
        else
            .jumps;
        switch (property) {
            .shape_outside => {
                const outside = try moving.stepOutside(gpa, up.arena, valueOf(own.shape_outside), change, now);
                if (moving.outside == null) continue;
                shown.shape_outside = try pointerTo(up.arena, outside);
            },
            .shape_margin => {
                const margin = moving.margin.step(marginVector(own.shape_margin), change, now);
                if (moving.margin.transition != null) shown.shape_margin = marginOf(margin);
            },
            .shape_image_threshold => {
                const threshold = moving.threshold.step(@splat(own.shape_image_threshold), change, now);
                if (moving.threshold.transition != null) shown.shape_image_threshold = std.math.clamp(threshold[0], 0, 1);
            },
            else => unreachable,
        }
    }
}

/// What the element, whose key is `key`, had of css-shapes-1 before this
/// restyle, which its first transition starts from, or null where it made no
/// box or nothing kept it. A tape keeps only what an element shows of it.
fn shapeBefore(styles: *const Styles, core: *const Core, element: tree.Element, key: Tape.Key) ?Style.FloatShape {
    const kept = animation.keptTape(core, element.view);
    const tape = kept orelse &core.views.items(.tape)[element.view];
    const node = if (kept != null) animation.nodeOf(tape, key) orelse return null else element.node;
    if (styles.views.items[element.view].groups.items.len != tape.nodes.len or animation.isHidden(tape, node)) return null;
    const lengths = for (tape.rare_layouts.items) |*record| {
        if (record.node == node) break tape.lengthsOf(record);
    } else null;
    const shape = (lengths orelse return .{}).float_shape orelse return .{};
    return .{ .shape_outside = &shape.outside, .shape_margin = shape.margin, .shape_image_threshold = shape.threshold };
}

/// Gives `shown` the value of `property` that `animations`, those of the
/// element of `up` whose key is `key`, show at `now` over that of `own`, and
/// returns whether one applies.
fn animate(styles: *Styles, core: *const Core, up: *Styles.Parent, key: Tape.Key, animations: []const Motions.CustomAnimation, property: Style.Property, own: *const Style.FloatShape, now: Io.Timestamp, shown: *Style.FloatShape) Allocator.Error!bool {
    var applies = false;
    for (animations) |*item| {
        const at = styles.custom_motions.progressOf(key, item, now) orelse continue;
        var stops: CustomMotions.Stops(*const Style.FloatShape) = .{ .own = own, .easing = item.easing };
        for (item.steps) |frame| {
            if (Motions.Stepped.of(property) != frame.property) continue;
            stops.add(&frame, try keyframeShape(styles, core, up, property, frame.value, own) orelse continue);
        }
        const interval = stops.between(at) orelse continue;
        const from = interval.from;
        const to = interval.to;
        const t = interval.fraction;
        applies = true;
        switch (property) {
            .shape_outside => shown.shape_outside = if (isMovable(valueOf(from.shape_outside), valueOf(to.shape_outside)))
                try pointerTo(up.arena, try between(up.arena, from.shape_outside.?.*, to.shape_outside.?.*, t))
            else if (t < 0.5) from.shape_outside else to.shape_outside,
            .shape_margin => shown.shape_margin = marginOf(css.lerp(marginVector(from.shape_margin), marginVector(to.shape_margin), t)),
            // An easing may overshoot.
            .shape_image_threshold => shown.shape_image_threshold = std.math.clamp(std.math.lerp(from.shape_image_threshold, to.shape_image_threshold, t), 0, 1),
            else => unreachable,
        }
    }
    return applies;
}

/// A group that holds what `value`, which a keyframe declares, gives
/// `property` of the element of `up`, whose own is `own`, or null where it is
/// not valid.
fn keyframeShape(styles: *Styles, core: *const Core, up: *Styles.Parent, property: Style.Property, value: u32, own: *const Style.FloatShape) Allocator.Error!?*const Style.FloatShape {
    const read = Styles.valueAt(&styles.rules, value, up) orelse return null;
    var frame: Style = .{};
    switch (read) {
        .initial, .unset, .revert => {},
        .revert_layer, .revert_rule => return own,
        .inherit => try frame.set(up.arena, property, Styles.inheritedByName(&styles.rules, property, up)),
        else => try frame.set(up.arena, property, read),
    }
    if (styles.rules.has_zoom) try zooming.scaleStyle(up, &frame, zooming.insideOf(styles, core, up.element));
    return frame.rare(.float_shape);
}

/// Whether a motion between two values of `shape-outside` goes through shapes
/// of their kind (css-shapes-1 §basic-shape-interpolation), and not from one
/// to the other half way.
fn isMovable(a: ?Outside, b: ?Outside) bool {
    const from = a orelse return false;
    const to = b orelse return false;
    return from == .shape and to == .shape and from.shape.isMovable(&to.shape);
}

/// The value `t` of the way from `a` to `b`, which `isMovable` says move into
/// each other, with its lists in `arena`.
fn between(arena: Allocator, a: Outside, b: Outside, t: f32) Allocator.Error!Outside {
    const to = b.shape.shape.?;
    var lists: Shape.Lists = .{};
    try lists.ensureRoom(arena, to);
    var mixed = a;
    mixed.shape.shape = a.shape.shape.?.mix(to, t, &lists);
    return mixed;
}

fn valueOf(outside: ?*const Outside) ?Outside {
    return if (outside) |value| value.* else null;
}

fn pointerTo(arena: Allocator, outside: ?Outside) Allocator.Error!?*const Outside {
    const made = try arena.create(Outside);
    made.* = outside orelse return null;
    return made;
}

fn marginVector(margin: style.Distance) css.Vector {
    var vector: css.Vector = @splat(0);
    vector[0] = margin.px;
    vector[1] = margin.percent;
    return vector;
}

fn marginOf(vector: css.Vector) style.Distance {
    return .{ .px = vector[0], .percent = vector[1] };
}

/// Adds to `styles.stated` each element whose transition moves its shape, for
/// `Styles.settle` to compute again. An element that went ends its transition.
pub noinline fn reach(styles: *Styles, core: *const Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    var i = motions.shapes.count();
    while (i > 0) {
        i -= 1;
        const moving = &motions.shapes.values()[i];
        if (!moving.isMoving()) continue;
        const key = motions.shapes.keys()[i];
        const element = Styles.movingElement(core, key, moving.view, moving.node) orelse {
            motions.dropShape(core.gpa, key);
            continue;
        };
        try font_sizes.state(styles, core, element);
    }
}
