//! The transitions and the animations of `Motions.Stepped.plain`, the
//! properties that the layout and the paint read where the cascade puts them. A
//! motion runs between two values of the cascade (css-values-4 §combining).
//! `apply` gives the element what lies between them in each frame that
//! `CustomMotions.isMoving` asks for, as `float_shape_motions.zig` does the
//! shape of a float.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const motion = @import("../../motion.zig");
const css = motion.css;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const track_motion = @import("../../layout/track_motion.zig");
const text = @import("../../text.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const state_looks = @import("../invalidate/looks.zig");
const classes = @import("../classes.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const CustomMotions = @import("CustomMotions.zig");
const font_sizes = @import("font_sizes.zig");
const line_snap = @import("line_snap.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");
const Color = geometry.Color;
const Property = Style.Property;
const Stepped = Motions.Stepped;
const Value = Style.Value;

/// The values of an element that a transition may move.
pub const Moving = struct {
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// What the element's declarations made last of each of
    /// `Motions.value_steps`, in the order of the set, in `arena`.
    last: []const Value = &.{},
    arena: std.heap.ArenaAllocator.State = .init,
    /// The transitions under way, one for each property that moves.
    runs: std.ArrayList(Run) = .empty,
    /// When a transition last moved a value that CSS inherits, or ended, if one
    /// did.
    moved: ?Io.Timestamp = null,

    pub fn deinit(moving: *Moving, gpa: Allocator) void {
        for (moving.runs.items) |*run| run.deinit(gpa);
        moving.runs.deinit(gpa);
        moving.arena.promote(gpa).deinit();
        moving.* = undefined;
    }

    /// Whether a transition moves a property of it.
    pub fn isMoving(moving: *const Moving) bool {
        return moving.runs.items.len != 0;
    }

    /// Holds a copy of `values`, which may point into those it held.
    fn keep(moving: *Moving, gpa: Allocator, values: []const Value) Allocator.Error!void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const copy = try arena.allocator().alloc(Value, values.len);
        for (copy, values) |*to, from| to.* = try dupe(arena.allocator(), from);
        moving.arena.promote(gpa).deinit();
        moving.last = copy;
        moving.arena = arena.state;
    }

    fn runOf(moving: *const Moving, property: Property) ?usize {
        return for (moving.runs.items, 0..) |*run, i| {
            if (run.property == property) break i;
        } else null;
    }

    /// What `property` shows at `now` on its way from `before` to `end`, which
    /// the element's declarations make of it now, or null where nothing moves
    /// it. A value goes to `arena`, or stays in a run.
    fn step(moving: *Moving, gpa: Allocator, arena: Allocator, property: Property, before: Value, end: Value, change: Change, ink: Color, now: Io.Timestamp) Allocator.Error!?Value {
        var at = moving.runOf(property);
        if (at) |i| if (change == .jumps or moving.runs.items[i].transition.isDone(now)) {
            moving.drop(gpa, i);
            at = null;
        };
        if (!eql(before, end)) switch (change) {
            .jumps => {},
            .follows => if (at) |i| {
                const run = &moving.runs.items[i];
                try run.ends[run.end].set(gpa, end);
            },
            .moves => |timed| if (at) |i| {
                const run = &moving.runs.items[i];
                if (!try run.turn(gpa, try run.shownAt(arena, ink, now), end, timed, now)) {
                    moving.drop(gpa, i);
                    at = null;
                }
            } else if (try Run.start(gpa, property, before, end, timed, now)) |started| {
                var run = started;
                errdefer run.deinit(gpa);
                try moving.runs.append(gpa, run);
                at = moving.runs.items.len - 1;
            },
        };
        return if (at) |i| try moving.runs.items[i].shownAt(arena, ink, now) else null;
    }

    fn drop(moving: *Moving, gpa: Allocator, i: usize) void {
        var run = moving.runs.swapRemove(i);
        run.deinit(gpa);
    }
};

/// A transition of one property.
const Run = struct {
    property: Property,
    /// The two values it runs between, and which of them it goes to.
    ends: [2]Held,
    end: u1 = 1,
    /// From 0, where the element shows the first of `ends`, to 1.
    transition: css.Transition,

    /// A value with what it points at in `arena`.
    const Held = struct {
        value: Value,
        arena: std.heap.ArenaAllocator.State,

        fn init(gpa: Allocator, value: Value) Allocator.Error!Held {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const copy = try dupe(arena.allocator(), value);
            return .{ .value = copy, .arena = arena.state };
        }

        fn deinit(held: *Held, gpa: Allocator) void {
            held.arena.promote(gpa).deinit();
        }

        /// Holds a copy of `value`, which may point into the value it held.
        fn set(held: *Held, gpa: Allocator, value: Value) Allocator.Error!void {
            const next: Held = try .init(gpa, value);
            held.deinit(gpa);
            held.* = next;
        }
    };

    /// The transition of `property` from `from` to `to`, or null for a change
    /// that starts none (css-transitions-1 §3).
    fn start(gpa: Allocator, property: Property, from: Value, to: Value, timed: *const Motions.StepTransition, now: Io.Timestamp) Allocator.Error!?Run {
        if (eql(from, to) or !(timed.allows_discrete or isMovable(property, from, to))) return null;
        const transition = css.Transition.init(vectorOf(0), vectorOf(1), now, timed.timing, timed.delay) orelse return null;
        var first: Held = try .init(gpa, from);
        errdefer first.deinit(gpa);
        return .{ .property = property, .ends = .{ first, try .init(gpa, to) }, .transition = transition };
    }

    fn deinit(run: *Run, gpa: Allocator) void {
        for (&run.ends) |*held| held.deinit(gpa);
    }

    /// Goes from `shown`, what it shows at `now`, to `end`, or back where it
    /// came from there (css-transitions-1 §3). Returns whether it still runs.
    fn turn(run: *Run, gpa: Allocator, shown: Value, end: Value, timed: *const Motions.StepTransition, now: Io.Timestamp) Allocator.Error!bool {
        const other = 1 - run.end;
        if (eql(shown, end) or !eql(run.ends[other].value, end)) {
            const next = try Run.start(gpa, run.property, shown, end, timed, now) orelse return false;
            run.deinit(gpa);
            run.* = next;
            return true;
        }
        run.transition = run.transition.change(vectorOf(other), now, timed.timing, timed.delay) orelse return false;
        // Half way to `end` is half of the way that is left.
        if (!isMovable(run.property, shown, end)) run.transition.from = vectorOf(run.end);
        run.end = other;
        return true;
    }

    fn shownAt(run: *const Run, arena: Allocator, ink: Color, now: Io.Timestamp) Allocator.Error!Value {
        const from = run.ends[0].value;
        const to = run.ends[1].value;
        if (isMovable(run.property, from, to)) return between(arena, run.property, ink, from, to, run.transition.at(now)[0]);
        return run.ends[if (run.transition.run.output(now) < 0.5) 1 - run.end else run.end].value;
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
    moves: *const Motions.StepTransition,
};

/// What an element takes from the one around it of the values that CSS
/// inherits, which stand for one that its style leaves unset.
pub const Around = struct {
    line_height: f32,
    size_adjust: text.SizeAdjust,

    pub fn of(core: *const Core, group: *const style.Inherited.Resolved) Around {
        return .{ .line_height = group.line_height, .size_adjust = core.groups.spacingOf(group.spacing).variant.size_adjust };
    }

    fn ofParent(up: *const Styles.Parent) Around {
        var around: Around = .of(up.core, &up.around);
        // `zooming.enter` took the zoom out of the length.
        if (up.zoom != null) around.line_height = up.outer_line_height;
        return around;
    }
};

/// The value that `computed`, the style of an element inside `around`, has of
/// `property`.
fn valueOf(computed: *const Style, around: *const Around, property: Property) Value {
    const value = computed.get(property);
    if (value != .inherit) return value;
    return switch (property) {
        .line_height => .{ .length = around.line_height },
        .font_size_adjust => .{ .font_size_adjust = around.size_adjust },
        else => unreachable,
    };
}

/// The value of each of `properties`, in the order of the set, in `arena`.
fn valuesOf(arena: Allocator, properties: Stepped.Set, computed: *const Style, around: *const Around) Allocator.Error![]Value {
    const values = try arena.alloc(Value, properties.count());
    var each = properties.iterator();
    for (values) |*value| value.* = valueOf(computed, around, each.next().?);
    return values;
}

/// Whether `declared`, what a body declared of an element, sets one of
/// `properties`.
fn isDeclared(properties: Stepped.Set, declared: *const Style) bool {
    var each = properties.iterator();
    return while (each.next()) |property| {
        if (!declared.hasAgentValue(property)) break true;
    } else false;
}

/// What the rules of an element do to its values.
pub const Need = struct {
    stepping: Motions.Stepping,
    /// Whether a change that a transition moves may come.
    changes: bool,
};

/// Whether something moves a property of `Motions.Stepped` of the element of `up`,
/// whose style `computed` the cascade just made of the entries `entries` over
/// `declared`. Sets `need`. Out of line, as few sheets move a value.
pub noinline fn isMoved(styles: *Styles, entries: []const u32, declared: *const Style, up: *const Styles.Parent, computed: *const Style, need: *Need) Allocator.Error!bool {
    const motions = &styles.motions;
    const stepping = motions.steppingBy(&styles.rules, entries);
    need.* = .{ .stepping = stepping, .changes = stepping.changes_value or (stepping.values and isDeclared(motions.value_steps, declared)) };
    if (motions.asks_element) return true;
    if (!stepping.movesValuesAlone()) return stepping.moves();
    return !try isStill(styles, up, computed, need.changes);
}

/// Whether nothing moves a value of the element of `up`, and its declarations
/// make of each in `computed` what they made last, so that it shows them as
/// they are. Keeps them for its next change where `changes` says that one may
/// come.
fn isStill(styles: *Styles, up: *const Styles.Parent, computed: *const Style, changes: bool) Allocator.Error!bool {
    return isStillIn(styles, up.core, up.element, &.ofParent(up), computed, changes);
}

/// `isStill` for the element of a tape that takes the style `computed` of a
/// sibling, inside `group`.
pub noinline fn isStillBeside(styles: *Styles, core: *const Core, element: tree.Element, group: *const style.Inherited.Resolved, computed: *const Style, changes: bool) Allocator.Error!bool {
    return isStillIn(styles, core, element, &.of(core, group), computed, changes);
}

fn isStillIn(styles: *Styles, core: *const Core, element: tree.Element, around: *const Around, computed: *const Style, changes: bool) Allocator.Error!bool {
    const motions = &styles.custom_motions;
    const place = styles.placeOf(core, element);
    const moving = motions.values.getPtr(place.element) orelse begun: {
        if (!changes) return true;
        break :begun try begin(styles, core, element, &place, around, computed);
    };
    const properties = styles.motions.value_steps;
    if (moving.isMoving() or moving.last.len != properties.count()) return false;
    var each = properties.iterator();
    for (moving.last) |before| if (!eql(before, valueOf(computed, around, each.next().?))) return false;
    if (!changes) {
        motions.dropValues(core.gpa, place.element);
        return true;
    }
    moving.view = place.view;
    moving.node = place.node;
    moving.stamp = place.stamp;
    return true;
}

/// Keeps what the element at `place` had of the values before this restyle, or
/// of one that nothing kept, what `computed` gives it.
fn begin(styles: *Styles, core: *const Core, element: tree.Element, place: *const CustomMotions.Place, around: *const Around, computed: *const Style) Allocator.Error!*Moving {
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const last = try valuesBefore(styles, core, element, place.element) orelse
        try valuesOf(styles.rare.allocator(), styles.motions.value_steps, computed, around);
    var started: Moving = .{ .view = place.view, .node = place.node, .stamp = place.stamp };
    errdefer started.deinit(gpa);
    try started.keep(gpa, last);
    try motions.values.put(gpa, place.element, started);
    return motions.values.getPtr(place.element).?;
}

/// The values that `element`, whose key is `key`, had before this restyle, or
/// null where it made no box or nothing kept them. A tape keeps only lines
/// that show.
fn valuesBefore(styles: *Styles, core: *const Core, element: tree.Element, key: Tape.Key) Allocator.Error!?[]Value {
    const groups = styles.views.items[element.view].groups.items;
    const kept = animation.keptTape(core, element.view);
    const tape = kept orelse &core.views.items(.tape)[element.view];
    if (groups.len != tape.nodes.len) return null;
    const node = if (kept != null) animation.nodeOf(tape, key) orelse return null else element.node;
    if (animation.isHidden(tape, node)) return null;
    const arena = styles.rare.allocator();
    const group = core.groups.get(groups[node]);
    var before: Style = try .declared(arena, tape, node);
    if (tape.decorOf(node)) |decor| if (tape.decors.items[decor].effect.images) |images| try before.setBorderImages(arena, images);
    return try valuesOf(arena, styles.motions.value_steps, &before, &.of(core, &group));
}

/// Steps by `step` what moves the values of the element of `up`, whose style
/// `styled` the cascade just made of the entries `entries`, and gives the style
/// what it shows now, where `need` is what these do to the element. Out of line,
/// as few sheets move them.
pub noinline fn apply(styles: *Styles, core: *const Core, entries: []const u32, up: *Styles.Parent, styled: *state_looks.Styled, step: *const CustomMotions.Step, need: *const Need) Allocator.Error!void {
    // The font size may have failed to compute.
    if (up.failure != null) return;
    const computed = &styled.computed;
    // Most elements move another property here, and no value.
    if (!styles.motions.asks_element and !need.stepping.value_frames) {
        if (!need.stepping.values) return styles.custom_motions.dropValues(core.gpa, step.place.element);
        if (try isStill(styles, up, computed, need.changes)) return;
    }
    const properties = styles.motions.value_steps;
    const around: Around = .ofParent(up);
    const own = try valuesOf(up.arena, properties, computed, &around);
    const shown = try up.arena.dupe(Value, own);
    const ink = computed.rare(.gap_rules).gap_ink;
    var held: Stepped.Set = .empty;
    if (step.animations.len != 0) {
        const framed = framedBy(step.animations);
        var each = properties.iterator();
        for (own, shown) |value, *moved| {
            const property = each.next().?;
            if (framed.contains(property) and try animate(styles, core, entries, up, step, property, ink, value, moved)) held.insert(property);
        }
    }
    if (step.transitions.moves.intersectWith(Stepped.plain).count() != 0) {
        // Neither does an element that is not drawn start a transition
        // (css-transitions-1 §3).
        if (computed.display == .none) held = Stepped.plain;
        try transit(styles, core, up, step, own, &around, computed, held, shown, need.changes);
    } else styles.custom_motions.dropValues(core.gpa, step.place.element);
    var each = properties.iterator();
    for (own, shown) |value, moved| {
        const property = each.next().?;
        if (eql(value, moved)) continue;
        try computed.set(up.arena, property, switch (moved) {
            .rule_widths => |widths| .{ .rule_widths = try line_snap.snappedList(up.arena, widths, core.scene.scale) },
            .line => |line| .{ .line = try styles.rules.keepLine(core.gpa, line) },
            else => moved,
        });
        switch (moved) {
            .tracks, .track_sizes, .areas, .offset_path, .place, .offset_position => styles.rules.has_moved_lists = true,
            else => {},
        }
    }
}

/// Gives each of `shown` that the transitions of `step` move what it is now on
/// its way to that of `own`, but for those of `held`, which start none.
fn transit(styles: *Styles, core: *const Core, up: *Styles.Parent, step: *const CustomMotions.Step, own: []const Value, around: *const Around, computed: *const Style, held: Stepped.Set, shown: []Value, changes: bool) Allocator.Error!void {
    const place = &step.place;
    const now = step.now;
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const properties = styles.motions.value_steps;
    // A `var()` in a transition may name a property that none did before.
    if (motions.values.getPtr(place.element)) |known| if (known.last.len != own.len) motions.dropValues(gpa, place.element);
    const moving = motions.values.getPtr(place.element) orelse begun: {
        if (!changes) return;
        break :begun try begin(styles, core, up.element, place, around, computed);
    };
    moving.view = place.view;
    moving.node = place.node;
    moving.stamp = place.stamp;
    const was_moving = moving.isMoving();
    const ink = computed.rare(.gap_rules).gap_ink;
    var has_changed = false;
    var each = properties.iterator();
    for (moving.last, own, shown) |before, end, *value| {
        const property = each.next().?;
        const is_same = eql(before, end);
        const was_running = was_moving and moving.runOf(property) != null;
        if (is_same and !was_running) continue;
        if (!is_same) has_changed = true;
        if (was_running and property.isInherited()) moving.moved = now;
        const change: Change = if (held.contains(property))
            .jumps
        else if (step.transitions.get(property)) |timed|
            if (!is_same and font_sizes.isCarried(core, motions, up.element, true, now)) .follows else .{ .moves = timed }
        else
            .jumps;
        if (try moving.step(gpa, up.arena, property, before, end, change, ink, now)) |moved| value.* = moved;
    }
    const is_moving = moving.isMoving();
    motions.under_way += @intFromBool(is_moving);
    motions.under_way -= @intFromBool(was_moving);
    if (!is_moving and !changes) return motions.dropValues(gpa, place.element);
    if (has_changed) try moving.keep(gpa, own);
}

/// The properties that keyframes of `animations` declare.
fn framedBy(animations: []const Motions.CustomAnimation) Stepped.Set {
    var framed: Stepped.Set = .empty;
    for (animations) |*item| for (item.steps) |frame| framed.insert(frame.property);
    return framed;
}

/// Gives `shown` the value of `property` that the animations of `step` show over
/// `own`, that of the element of `up`, each over what the one before it does.
/// Returns whether one applies.
fn animate(styles: *Styles, core: *const Core, entries: []const u32, up: *Styles.Parent, step: *const CustomMotions.Step, property: Property, ink: Color, own: Value, shown: *Value) Allocator.Error!bool {
    var applies = false;
    for (step.animations) |*item| {
        const at = styles.custom_motions.progressOf(step.place.element, item, step.now) orelse continue;
        // The first goes over the element's own, and each over those before it.
        var stops: CustomMotions.Stops(Value) = .{ .own = shown.*, .easing = item.easing };
        for (item.steps) |frame| {
            if (property != frame.property) continue;
            const value = try keyframeValue(styles, core, up, property, frame.value, own) orelse continue;
            // A keyframe gives the text's color, which the element may have
            // left out as it draws no line of its own.
            if (property == .gap_ink) stops.own = value;
            const is_over = (frame.composition orelse item.composition) == .replace;
            stops.add(&frame, if (is_over) value else try sum(up.arena, property, shown.*, value));
        }
        const interval = stops.between(at) orelse continue;
        if (font_sizes.isImportant(&styles.rules, entries, property)) return false;
        applies = true;
        const from = interval.from;
        const to = interval.to;
        shown.* = if (isMovable(property, from, to))
            try between(up.arena, property, ink, from, to, interval.fraction)
        else if (interval.fraction < 0.5) from else to;
    }
    return applies;
}

/// What `value`, which a keyframe declares, gives `property` of the element of
/// `up`, whose own is `own`, or null where it is not valid.
fn keyframeValue(styles: *Styles, core: *const Core, up: *Styles.Parent, property: Property, value: u32, own: Value) Allocator.Error!?Value {
    const read = Styles.valueAt(&styles.rules, value, up) orelse return null;
    const inherits = switch (read) {
        .revert_layer, .revert_rule => return own,
        .inherit => true,
        .unset, .revert => property.isInherited(),
        else => false,
    };
    const around: Around = .of(core, &up.around);
    var frame: Style = .{};
    try frame.set(up.arena, property, if (inherits)
        (if (property.isInherited()) valueOf(&frame, &around, property) else Styles.inheritedByName(&styles.rules, property, up))
    else if (read.isKeyword())
        Style.initial.get(property)
    else
        read);
    if (styles.rules.has_zoom) try zooming.scaleStyle(up, &frame, zooming.insideOf(styles, core, up.element));
    return frame.get(property);
}

/// Whether a motion between `a` and `b`, two values of `property`, goes
/// through values of their kind, and not from one to the other half way.
fn isMovable(property: Property, a: Value, b: Value) bool {
    return switch (a) {
        inline .rule_widths, .rule_colors => |from, tag| from.isMovable(&@field(b, @tagName(tag))),
        .rule_inset => |from| from == .distance and b.rule_inset == .distance,
        .color, .integer => true,
        .length => |from| property != .line_height or isHeightMovable(from, b.length),
        .level => |from| from != null and b.level != null,
        .font_size_adjust => |from| !from.?.isNone() and from.?.metric == b.font_size_adjust.?.metric,
        .tracks => |from| !from.is_subgrid and !b.tracks.is_subgrid and track_motion.isMovable(from.parts, b.tracks.parts),
        .track_sizes => |from| track_motion.isListMovable(from, b.track_sizes),
        .fit_tolerance => |from| from == .distance and b.fit_tolerance == .distance,
        .offset_path => |from| from != null and b.offset_path != null and from.?.isMovable(b.offset_path.?),
        .place => |from| from != null and b.place != null and from.?.isMovable() and b.place.?.isMovable(),
        .offset_position => |from| from == .at and b.offset_position == .at and from.at.isMovable() and b.offset_position.at.isMovable(),
        .slice => |*from| from.isMovable(&b.slice),
        .image_widths => |from| for (from, b.image_widths) |x, y| {
            if (!x.isMovable(y)) break false;
        } else true,
        else => false,
    };
}

/// A line height of no height, which the cascade holds as a number since 0 is
/// `normal`.
const no_height: f32 = style.line_height.times(std.math.floatTrueMin(f32));

/// Whether the line heights `a` and `b` are both lengths or both numbers
/// (CSS 2.2 §10.8.1), as one of no height is either.
fn isHeightMovable(a: f32, b: f32) bool {
    if (a == style.line_height.normal or b == style.line_height.normal) return false;
    return a == no_height or b == no_height or style.line_height.isNumber(a) == style.line_height.isNumber(b);
}

/// `height`, a line height that `a` and `b`, two of one kind, gave. None is
/// below zero (css-values-4 §combining-range).
fn heightIn(height: f32, a: f32, b: f32) f32 {
    const is_number = style.line_height.isNumber(if (a == no_height) b else a);
    if (is_number) return @min(height, no_height);
    return if (height > 0) height else no_height;
}

/// Mixes two colors, for `style.gap_rules.List.between`, of which a null one
/// is `ink`.
const Colors = struct {
    ink: Color,

    pub fn mix(colors: Colors, a: ?Color, b: ?Color, t: f32) ?Color {
        if (a == null and b == null) return null;
        return animation.mixColors(a orelse colors.ink, b orelse colors.ink, t);
    }
};

/// The value of `property` `t` of the way from `a` to `b`, which `isMovable`
/// says move into each other, with its list or its function in `arena`. A line
/// of no color is drawn in `ink`. An easing may overshoot, and the value stays
/// in the range of its property (css-values-4 §combining-range).
fn between(arena: Allocator, property: Property, ink: Color, a: Value, b: Value, t: f32) Allocator.Error!Value {
    return switch (a) {
        .rule_widths => |from| .{ .rule_widths = try .between(arena, &from, &b.rule_widths, t, style.gap_rules.Widths{}) },
        .rule_colors => |from| .{ .rule_colors = try .between(arena, &from, &b.rule_colors, t, Colors{ .ink = ink }) },
        .rule_inset => |from| .{ .rule_inset = .{ .distance = try style.Calculation.between(arena, from.distance, b.rule_inset.distance, t) } },
        .color => |from| .{ .color = animation.mixColors(from, b.color, t) },
        .length => |from| length: {
            const mixed = std.math.lerp(from, b.length, t);
            break :length .{ .length = if (property == .line_height) heightIn(mixed, from, b.length) else @max(mixed, 0) };
        },
        .integer => |from| .{ .integer = integerBetween(from, b.integer, t) },
        .level => |from| .{ .level = integerBetween(from.?, b.level.?, t) },
        .font_size_adjust => |from| .{ .font_size_adjust = .of(from.?.metric, @max(std.math.lerp(from.?.aspect(), b.font_size_adjust.?.aspect(), t), 0)) },
        .tracks => |from| .{ .tracks = .{ .parts = try track_motion.sum(arena, from.parts, b.tracks.parts, .at(t)) } },
        .track_sizes => |from| .{ .track_sizes = try track_motion.sumOfList(arena, from, b.track_sizes, .at(t)) },
        .fit_tolerance => |from| .{ .fit_tolerance = sumOfTolerances(from.distance, 1 - t, b.fit_tolerance.distance, t) },
        .offset_path => |from| .{ .offset_path = try pathOf(arena, from.?, 1 - t, b.offset_path.?, t) },
        .place => |from| .{ .place = try .sum(arena, from.?, 1 - t, b.place.?, t) },
        .offset_position => |from| .{ .offset_position = .{ .at = try .sum(arena, from.at, 1 - t, b.offset_position.at, t) } },
        .slice => |*from| .{ .slice = from.sum(1 - t, &b.slice, t) },
        .image_widths => |from| .{ .image_widths = try sumOfWidths(arena, from, 1 - t, b.image_widths, t) },
        else => unreachable,
    };
}

fn sumOfTolerances(a: style.Distance, a_weight: f32, b: style.Distance, b_weight: f32) classes.FitTolerance {
    const length: style.Distance = .{ .px = a_weight * a.px + b_weight * b.px, .percent = a_weight * a.percent + b_weight * b.percent };
    // A sum of both is not below zero once it is laid out.
    return .{ .distance = if (length.percent == 0) .pixels(@max(length.px, 0)) else if (length.px == 0) .share(@max(length.percent, 0)) else length };
}

fn pathOf(arena: Allocator, a: *const style.Offset.Path, a_weight: f32, b: *const style.Offset.Path, b_weight: f32) Allocator.Error!*const style.Offset.Path {
    const path = try arena.create(style.Offset.Path);
    path.* = try .sum(arena, a, a_weight, b, b_weight);
    return path;
}

fn sumOfWidths(arena: Allocator, a: classes.ImageWidths, a_weight: f32, b: classes.ImageWidths, b_weight: f32) Allocator.Error!classes.ImageWidths {
    var widths: classes.ImageWidths = undefined;
    for (&widths, a, b) |*width, x, y| width.* = try .sum(arena, x, a_weight, y, b_weight);
    return widths;
}

/// The integer nearest to what is `t` of the way from `a` to `b`, the higher of
/// two that are as near (css-values-4 §combine-integers).
fn integerBetween(a: i32, b: i32, t: f32) i32 {
    const mixed = std.math.lerp(@as(f64, @floatFromInt(a)), @as(f64, @floatFromInt(b)), @as(f64, t));
    return @intFromFloat(std.math.clamp(@floor(mixed + 0.5), std.math.minInt(i32), std.math.maxInt(i32)));
}

/// `value` of `property` added to the one `under` it where both are numbers of
/// one kind, and `value` alone where not (css-values-4 §combining-values).
/// What it adds lies in `arena`.
fn sum(arena: Allocator, property: Property, under: Value, value: Value) Allocator.Error!Value {
    if (!isMovable(property, under, value)) return value;
    return switch (value) {
        .length => |length| .{ .length = if (property == .line_height) heightIn(under.length + length, under.length, length) else under.length + length },
        .integer => |integer| .{ .integer = under.integer +| integer },
        .level => |integer| .{ .level = under.level.? +| integer.? },
        .font_size_adjust => |adjust| .{ .font_size_adjust = .of(adjust.?.metric, under.font_size_adjust.?.aspect() + adjust.?.aspect()) },
        .tracks => |tracks| .{ .tracks = .{ .parts = try track_motion.sum(arena, under.tracks.parts, tracks.parts, .added) } },
        .track_sizes => |sizes| .{ .track_sizes = try track_motion.sumOfList(arena, under.track_sizes, sizes, .added) },
        .fit_tolerance => |tolerance| .{ .fit_tolerance = sumOfTolerances(under.fit_tolerance.distance, 1, tolerance.distance, 1) },
        .offset_path => |path| .{ .offset_path = try pathOf(arena, under.offset_path.?, 1, path.?, 1) },
        .place => |place| .{ .place = try .sum(arena, under.place.?, 1, place.?, 1) },
        .offset_position => |start| .{ .offset_position = .{ .at = try .sum(arena, under.offset_position.at, 1, start.at, 1) } },
        .slice => |*slice| .{ .slice = under.slice.sum(1, slice, 1) },
        .image_widths => |widths| .{ .image_widths = try sumOfWidths(arena, under.image_widths, 1, widths, 1) },
        else => value,
    };
}

/// The kinds of values that the properties of `Stepped.plain` take.
const kinds: std.EnumSet(std.meta.Tag(Value)) = found: {
    @setEvalBranchQuota(50_000);
    var set: std.EnumSet(std.meta.Tag(Value)) = .empty;
    var each = Stepped.plain.iterator();
    while (each.next()) |property| set.insert(Style.initial.get(property));
    break :found set;
};

/// `value` with what it points at copied into `arena`.
fn dupe(arena: Allocator, value: Value) Allocator.Error!Value {
    @setEvalBranchQuota(20_000);
    return switch (value) {
        inline else => |held, tag| if (comptime kinds.contains(tag)) @unionInit(Value, @tagName(tag), try deep.dupe(arena, held)) else unreachable,
    };
}

/// Whether `a` and `b`, two values of one property, hold the same.
fn eql(a: Value, b: Value) bool {
    @setEvalBranchQuota(20_000);
    return switch (a) {
        inline else => |held, tag| if (comptime kinds.contains(tag)) deep.eql(held, @field(b, @tagName(tag))) else unreachable,
    };
}

/// Adds to `styles.stated` each element whose transition moves a value, for
/// `Styles.settle` to compute again. An element that went ends its transitions.
pub noinline fn reach(styles: *Styles, core: *const Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    var i = motions.values.count();
    while (i > 0) {
        i -= 1;
        const moving = &motions.values.values()[i];
        if (!moving.isMoving()) continue;
        const key = motions.values.keys()[i];
        const element = Styles.movingElement(core, key, moving.view, moving.node) orelse {
            motions.dropValues(core.gpa, key);
            continue;
        };
        try font_sizes.state(styles, core, element);
    }
}

test "a line height moves among those of its kind, and shows none below zero as `normal`" {
    const number = style.line_height.times;
    for ([_]struct { f32, f32, f32, ?f32 }{
        .{ 10, 20, 0.5, 15 },
        .{ number(1), number(2), 0.5, number(1.5) },
        .{ no_height, 20, 0.5, 10 },
        .{ no_height, number(2), 0.5, number(1) },
        .{ 10, 20, -2, no_height },
        .{ number(1), number(2), -2, no_height },
        .{ 10, number(2), 0.5, null },
        .{ style.line_height.normal, 20, 0.5, null },
    }) |case| {
        const from, const to, const t, const expected = case;
        try std.testing.expectEqual(expected != null, isMovable(.line_height, .{ .length = from }, .{ .length = to }));
        if (expected) |height| try std.testing.expectEqual(height, (try between(std.testing.failing_allocator, .line_height, .rgb(0), .{ .length = from }, .{ .length = to }, t)).length);
    }
}

test integerBetween {
    try std.testing.expectEqual(2, integerBetween(1, 2, 0.5));
    try std.testing.expectEqual(-1, integerBetween(-2, -1, 0.5));
    try std.testing.expectEqual(1, integerBetween(1, 2, 0.49));
    try std.testing.expectEqual(std.math.maxInt(i32), integerBetween(0, std.math.maxInt(i32), 1.5));
}
