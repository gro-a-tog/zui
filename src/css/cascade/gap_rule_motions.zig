//! The transitions and the animations of the lines in the gaps of a container
//! (css-gaps-1 §4.7). Two lists repeat until both are as long, so a motion
//! runs between values and not between numbers. `apply` gives the element what
//! lies between them in each frame that `CustomMotions.isMoving` asks for, as
//! `float_shape_motions.zig` does the shape of a float.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const motion = @import("../../motion.zig");
const css = motion.css;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const state_looks = @import("../invalidate/looks.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const CustomMotions = @import("CustomMotions.zig");
const font_sizes = @import("font_sizes.zig");
const line_snap = @import("line_snap.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");
const Color = geometry.Color;
const Group = Style.GapRules;
const Stepped = Motions.Stepped;
const Value = Style.Value;

/// The lines of a container that a transition may move.
pub const Moving = struct {
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// What the element's declarations made last, with its lists in `arena`.
    last: Group = .{},
    arena: std.heap.ArenaAllocator.State = .init,
    /// The transitions under way, one for each property that moves.
    runs: std.ArrayList(Run) = .empty,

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

    /// Holds a copy of `group`.
    fn keep(moving: *Moving, gpa: Allocator, group: *const Group) Allocator.Error!void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const copy = try deep.dupe(arena.allocator(), group.*);
        moving.arena.promote(gpa).deinit();
        moving.last = copy;
        moving.arena = arena.state;
    }

    /// What `property` shows at `now` on its way to `end`, which the
    /// element's declarations make of it now, or null where nothing moves it.
    /// A list goes to `arena`, or stays in a run.
    fn step(moving: *Moving, gpa: Allocator, arena: Allocator, property: Stepped, end: Value, change: Change, ink: Color, now: Io.Timestamp) Allocator.Error!?Value {
        var at: ?usize = for (moving.runs.items, 0..) |*run, i| {
            if (run.property == property) break i;
        } else null;
        if (at) |i| if (change == .jumps or moving.runs.items[i].transition.isDone(now)) {
            moving.drop(gpa, i);
            at = null;
        };
        const before = valueOf(&moving.last, property);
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
    property: Stepped,
    /// The two values it runs between, and which of them it goes to.
    ends: [2]Held,
    end: u1 = 1,
    /// From 0, where the element shows the first of `ends`, to 1.
    transition: css.Transition,

    /// A value with its lists in `arena`.
    const Held = struct {
        value: Value,
        arena: std.heap.ArenaAllocator.State,

        fn init(gpa: Allocator, value: Value) Allocator.Error!Held {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const copy = switch (value) {
                inline .rule_widths, .rule_styles, .rule_colors, .rule_inset => |held, tag| @unionInit(Value, @tagName(tag), try deep.dupe(arena.allocator(), held)),
                else => value,
            };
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
    fn start(gpa: Allocator, property: Stepped, from: Value, to: Value, timed: Motions.StepTransition, now: Io.Timestamp) Allocator.Error!?Run {
        if (eql(from, to) or !(timed.allows_discrete or isMovable(from, to))) return null;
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
    fn turn(run: *Run, gpa: Allocator, shown: Value, end: Value, timed: Motions.StepTransition, now: Io.Timestamp) Allocator.Error!bool {
        const other = 1 - run.end;
        if (eql(shown, end) or !eql(run.ends[other].value, end)) {
            const next = try Run.start(gpa, run.property, shown, end, timed, now) orelse return false;
            run.deinit(gpa);
            run.* = next;
            return true;
        }
        run.transition = run.transition.change(vectorOf(other), now, timed.timing, timed.delay) orelse return false;
        // Half way to `end` is half of the way that is left.
        if (!isMovable(shown, end)) run.transition.from = vectorOf(run.end);
        run.end = other;
        return true;
    }

    fn shownAt(run: *const Run, arena: Allocator, ink: Color, now: Io.Timestamp) Allocator.Error!Value {
        const from = run.ends[0].value;
        const to = run.ends[1].value;
        if (isMovable(from, to)) return between(arena, ink, from, to, run.transition.at(now)[0]);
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
    moves: Motions.StepTransition,
};

/// Steps by `step` what moves the lines in the gaps of the element of `up`,
/// whose style `styled` the cascade just made of the entries `entries`, and
/// gives the style what it shows now. Out of line, as few sheets move them.
pub noinline fn apply(styles: *Styles, core: *const Core, entries: []const u32, up: *Styles.Parent, styled: *state_looks.Styled, step: *const CustomMotions.Step) Allocator.Error!void {
    // The font size may have failed to compute.
    if (up.failure != null) return;
    const element = step.place.element;
    const own = styled.computed.rare(.gap_rules);
    var shown = own.*;
    var animated: Stepped.Set = .empty;
    if (step.animations.len != 0) {
        var each = Stepped.gap_rules.iterator();
        while (each.next()) |property| {
            if (try animate(styles, core, entries, up, element, step.animations, property, own, step.now, &shown)) animated.insert(property);
        }
    }
    var transitions = Stepped.gap_rules.iterator();
    const has_transition = while (transitions.next()) |property| {
        if (step.transitions.get(property) != null) break true;
    } else false;
    if (has_transition) {
        // Neither does an element that is not drawn start a transition
        // (css-transitions-1 §3).
        if (styled.computed.display == .none) animated = Stepped.gap_rules;
        try transit(styles, core, up, step, own, animated, &shown);
    } else styles.custom_motions.dropGapRules(core.gpa, element);
    if (Style.eqlDeep(shown, own.*)) return;
    inline for (.{ "column_rule_width", "row_rule_width" }) |name| {
        @field(shown, name) = try line_snap.snappedList(up.arena, @field(shown, name), core.scene.scale);
    }
    try styled.computed.setRare(up.arena, .gap_rules, shown);
}

/// Gives `shown` each property that the transitions of `step` move, as it is
/// now on its way to that of `own`, but for those of `held`, which start none.
fn transit(styles: *Styles, core: *const Core, up: *Styles.Parent, step: *const CustomMotions.Step, own: *const Group, held: Stepped.Set, shown: *Group) Allocator.Error!void {
    const place = &step.place;
    const now = step.now;
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const moving = motions.gap_rules.getPtr(place.element) orelse started: {
        const before = groupBefore(styles, core, up.element, place.element) orelse own.*;
        // An element with no lines has nothing to move.
        if (isInitial(before) and isInitial(own.*)) return;
        var started: Moving = .{ .view = place.view, .node = place.node, .stamp = place.stamp };
        errdefer started.deinit(gpa);
        try started.keep(gpa, &before);
        try motions.gap_rules.put(gpa, place.element, started);
        break :started motions.gap_rules.getPtr(place.element).?;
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
    var each = Stepped.gap_rules.iterator();
    while (each.next()) |property| {
        const change: Change = if (held.contains(property))
            .jumps
        else if (step.transitions.get(property)) |timed|
            if (is_carried) .follows else .{ .moves = timed }
        else
            .jumps;
        if (try moving.step(gpa, up.arena, property, valueOf(own, property), change, own.gap_ink, now)) |value| setValue(shown, property, value);
    }
    if (!Style.eqlDeep(moving.last, own.*)) try moving.keep(gpa, own);
}

/// The lines in the gaps of the element, whose key is `key`, before this
/// restyle, which its first transition starts from, or null where it made no
/// box or nothing kept it. A tape keeps only lines that show.
fn groupBefore(styles: *const Styles, core: *const Core, element: tree.Element, key: Tape.Key) ?Group {
    const kept = animation.keptTape(core, element.view);
    const tape = kept orelse &core.views.items(.tape)[element.view];
    const node = if (kept != null) animation.nodeOf(tape, key) orelse return null else element.node;
    if (styles.views.items[element.view].groups.items.len != tape.nodes.len or animation.isHidden(tape, node)) return null;
    const lengths = for (tape.rare_layouts.items) |*record| {
        if (record.node == node) break tape.lengthsOf(record);
    } else null;
    return .of((lengths orelse return .{}).gap_rules orelse return .{});
}

/// Gives `shown` the value of `property` that `animations`, those of the
/// element of `up` whose key is `key`, show at `now` over that of `own`, and
/// returns whether one applies.
fn animate(styles: *Styles, core: *const Core, entries: []const u32, up: *Styles.Parent, key: Tape.Key, animations: []const Motions.CustomAnimation, property: Stepped, own: *const Group, now: Io.Timestamp, shown: *Group) Allocator.Error!bool {
    var applies = false;
    const own_value = valueOf(own, property);
    for (animations) |*item| {
        const at = styles.custom_motions.progressOf(key, item, now) orelse continue;
        // The first goes over the element's own, and each over those before it.
        var stops: CustomMotions.Stops(Value) = .{ .own = valueOf(shown, property), .easing = item.easing };
        for (item.steps) |frame| {
            if (property != frame.property) continue;
            const value = try keyframeValue(styles, core, up, property, frame.value, own_value) orelse continue;
            // A keyframe gives the text's color, which the element may have
            // left out as it draws no line of its own.
            if (property == .gap_ink) stops.own = value;
            stops.add(&frame, value);
        }
        const interval = stops.between(at) orelse continue;
        if (font_sizes.isImportant(&styles.rules, entries, property.asProperty())) return false;
        applies = true;
        const from = interval.from;
        const to = interval.to;
        const value = if (isMovable(from, to))
            try between(up.arena, shown.gap_ink, from, to, interval.fraction)
        else if (interval.fraction < 0.5) from else to;
        setValue(shown, property, value);
    }
    return applies;
}

/// What `value`, which a keyframe declares, gives `property` of the element of
/// `up`, whose own is `own`, or null where it is not valid.
fn keyframeValue(styles: *Styles, core: *const Core, up: *Styles.Parent, property: Stepped, value: u32, own: Value) Allocator.Error!?Value {
    const read = Styles.valueAt(&styles.rules, value, up) orelse return null;
    const named = property.asProperty();
    var frame: Style = .{};
    switch (read) {
        .initial, .unset, .revert => {},
        .revert_layer, .revert_rule => return own,
        .inherit => try frame.set(up.arena, named, Styles.inheritedByName(&styles.rules, named, up)),
        else => try frame.set(up.arena, named, read),
    }
    if (styles.rules.has_zoom) try zooming.scaleStyle(up, &frame, zooming.insideOf(styles, core, up.element));
    return valueOf(frame.rare(.gap_rules), property);
}

/// Whether a motion between `a` and `b`, two values of one property, goes
/// through values of their kind, and not from one to the other half way.
fn isMovable(a: Value, b: Value) bool {
    return switch (a) {
        inline .rule_widths, .rule_colors => |from, tag| from.isMovable(&@field(b, @tagName(tag))),
        .rule_inset => |from| from == .distance and b.rule_inset == .distance,
        .color => true,
        else => false,
    };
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

/// The value `t` of the way from `a` to `b`, which `isMovable` says move into
/// each other, with its list or its function in `arena`. A line of no color is drawn in `ink`.
fn between(arena: Allocator, ink: Color, a: Value, b: Value, t: f32) Allocator.Error!Value {
    return switch (a) {
        .rule_widths => |from| .{ .rule_widths = try .between(arena, &from, &b.rule_widths, t, style.gap_rules.Widths{}) },
        .rule_colors => |from| .{ .rule_colors = try .between(arena, &from, &b.rule_colors, t, Colors{ .ink = ink }) },
        .rule_inset => |from| .{ .rule_inset = .{ .distance = try style.Calculation.between(arena, from.distance, b.rule_inset.distance, t) } },
        .color => |from| .{ .color = animation.mixColors(from, b.color, t) },
        else => unreachable,
    };
}

fn eql(a: Value, b: Value) bool {
    return switch (a) {
        inline .rule_widths, .rule_styles, .rule_colors, .rule_break, .rule_visibility, .rule_inset, .rule_overlap, .color => |value, tag| Style.eqlDeep(value, @field(b, @tagName(tag))),
        else => unreachable,
    };
}

/// Whether `group` has no line and says nothing of any.
fn isInitial(group: Group) bool {
    var plain = group;
    plain.gap_ink = (Group{}).gap_ink;
    return Style.eqlDeep(plain, Group{});
}

fn valueOf(group: *const Group, property: Stepped) Value {
    return switch (property) {
        inline else => |tag| if (comptime @hasField(Group, @tagName(tag))) .of(@FieldType(Group, @tagName(tag)), @field(group, @tagName(tag))) else unreachable,
    };
}

fn setValue(group: *Group, property: Stepped, value: Value) void {
    switch (property) {
        inline else => |tag| if (comptime @hasField(Group, @tagName(tag))) {
            @field(group, @tagName(tag)) = value.as(@FieldType(Group, @tagName(tag)));
        } else unreachable,
    }
}

/// Adds to `styles.stated` each element whose transition moves the lines in
/// its gaps, for `Styles.settle` to compute again. An element that went ends
/// its transitions.
pub noinline fn reach(styles: *Styles, core: *const Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    var i = motions.gap_rules.count();
    while (i > 0) {
        i -= 1;
        const moving = &motions.gap_rules.values()[i];
        if (!moving.isMoving()) continue;
        const key = motions.gap_rules.keys()[i];
        const element = Styles.movingElement(core, key, moving.view, moving.node) orelse {
            motions.dropGapRules(core.gpa, key);
            continue;
        };
        try font_sizes.state(styles, core, element);
    }
}
