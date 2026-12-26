//! The transitions and animations of custom properties
//! (css-properties-values-api-1 §animation-behavior-of-custom-properties): a
//! registered property of a typed syntax moves by its computed value, and any
//! other switches half way. `follow` gives the value each shows, which the
//! cascade puts in place of the element's own declaration.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Motions = @import("../Motions.zig");
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const values = @import("../values.zig");
const motion = @import("../../motion.zig");
const Tape = @import("../../Tape.zig");
const Customs = @import("Customs.zig");
const float_shape_motions = @import("float_shape_motions.zig");
const CustomTransition = Motions.CustomTransition;
const Token = tokenizer.Token;
const CustomMotions = @This();

/// The transitions under way, in the order their elements first started
/// one, and those of each element together, in the order they started.
running: std.ArrayList(Running) = .empty,
/// Where in `running` the transitions of the element after the last that
/// `follow` reached begin, so that `spanOf` finds them with no search when
/// the cascade reaches elements in the order of `running`.
cursor: usize = 0,
/// How many transitions are under way: those of `running`, those of `sizes`
/// and the elements among `shapes` that one moves.
under_way: usize = 0,
/// The animations through keyframes that declare custom properties or a
/// property of `Motions.Stepped`, of each element that declares one.
animated: std.ArrayList(Animated) = .empty,
/// What each element whose transition moves custom properties showed the
/// last time the cascade reached it, by the element's key.
showed: std.array_hash_map.Auto(Tape.Key, Showed) = .empty,
/// The font size of each element whose transition moves it, by the
/// element's key, which `font_sizes.zig` steps.
sizes: std.array_hash_map.Auto(Tape.Key, Size) = .empty,
/// The shape of each float whose transition moves it, by the element's key,
/// which `float_shape_motions.zig` steps.
shapes: std.array_hash_map.Auto(Tape.Key, float_shape_motions.Moving) = .empty,
/// Room for `follow`: the values it hands back, and their text.
shown: std.ArrayList(Shown) = .empty,
text: std.ArrayList(u8) = .empty,

/// A transition of one custom property of one element.
pub const Running = struct {
    element: Tape.Key,
    /// The key of the view that declares the element.
    view: Tape.Key,
    /// The property's name, then, for one that moves discretely, its start
    /// value and its end value, end to end. The table owns it, since the
    /// maps it was read from may be forgotten while it runs.
    text: []u8,
    name_len: u32,
    from_len: u32 = 0,
    way: Way,
    /// The live value of `Customs` that a typed one shows, once shown.
    slot: ?Customs.Slot = null,

    pub const Way = union(enum) {
        typed: Typed,
        discrete: motion.css.Run,
    };

    pub const Typed = struct {
        syntax: registered.Syntax,
        transition: motion.css.Transition,
    };

    pub fn nameOf(running: *const Running) []const u8 {
        return running.text[0..running.name_len];
    }

    /// The start value of a discrete transition.
    pub fn fromOf(running: *const Running) []const u8 {
        return running.text[running.name_len..][0..running.from_len];
    }

    /// The end value of a discrete transition.
    pub fn toOf(running: *const Running) []const u8 {
        return running.text[running.name_len + running.from_len ..];
    }

    /// Whether it has ended by `now`, after which the element shows what
    /// its declarations make.
    pub fn isDone(running: *const Running, now: Io.Timestamp) bool {
        return switch (running.way) {
            .typed => |typed| typed.transition.isDone(now),
            .discrete => |run| run.isDone(now),
        };
    }
};

/// An item of an element's animation whose keyframes declare custom
/// properties or a property of `Motions.Stepped`, as `animation.Keyframed` is
/// one of zui's own properties.
pub const Animated = struct {
    element: Tape.Key,
    /// The key of the view that declares the element.
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// Its place in the element's `animation` list, and a hash of its
    /// keyframes' name, which tell it from another item.
    place: u32,
    name: u64,
    timing: motion.css.Iterations,
    /// When it was first declared, moved on by the time it spent paused.
    start: Io.Timestamp,
    /// How far it had run when it paused, or null while it runs.
    paused: ?Io.Duration = null,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// Whether it applied at the last step, so that the step after it ends
    /// puts the element's own values back, and whether it applied at the
    /// step before, so that the step after it ends starts no transition.
    applied: bool = false,
    applied_before: bool = false,
    /// Whether its keyframes declare custom properties, and a font size.
    moves_customs: bool = false,
    moves_size: bool = false,
    /// When a step last gave its values or ended them, if one did.
    moved: ?Io.Timestamp = null,

    /// How far it has run at `now`, its pauses left out.
    pub fn elapsed(animated: *const Animated, now: Io.Timestamp) Io.Duration {
        return animated.paused orelse animated.start.durationTo(now);
    }

    /// Whether frames move it: it runs and has not ended, or it ended since
    /// the last step and its element still shows its values.
    pub fn isMoving(animated: *const Animated, now: Io.Timestamp) bool {
        if (animated.paused != null) return false;
        const elapsed_now = animated.elapsed(now);
        const phase = animated.timing.phaseOf(elapsed_now);
        return phase != .after or (animated.applied and !animated.timing.applies(phase));
    }
};

/// What an element showed, and where it was.
pub const Showed = struct {
    map: Customs.Map,
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// When a transition last moved what it showed, or ended, if one did.
    moved: ?Io.Timestamp = null,
};

/// The font size of an element whose transition moves it.
pub const Size = struct {
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// What its declarations made of it last, in pixels.
    end: f32,
    transition: ?motion.css.Transition = null,
    /// When a transition last moved it, or ended, if one did.
    moved: ?Io.Timestamp = null,
};

/// Where the transitions of one element lie in `running`.
const Span = struct { start: usize, end: usize };

/// An element the cascade reaches, and the pass that reaches it.
pub const Place = struct {
    element: Tape.Key,
    view: Tape.Key,
    node: u32,
    stamp: u32,
};

/// The value a property under way shows, as a run of the tokens that
/// `Customs` keeps, or null for the guaranteed-invalid value.
pub const Shown = struct {
    name: []const u8,
    run: ?Sheet.Range,
    /// Whether an animation gives it, which an important declaration of the
    /// property beats, as one of a transition it does not.
    is_animated: bool = false,
};

pub fn deinit(motions: *CustomMotions, gpa: Allocator) void {
    for (motions.running.items) |running| gpa.free(running.text);
    motions.running.deinit(gpa);
    motions.animated.deinit(gpa);
    motions.showed.deinit(gpa);
    motions.sizes.deinit(gpa);
    for (motions.shapes.values()) |*shape| shape.deinit(gpa);
    motions.shapes.deinit(gpa);
    motions.shown.deinit(gpa);
    motions.text.deinit(gpa);
    motions.* = undefined;
}

/// Ends every transition and forgets what every element showed, when the
/// sheet that gave them changes.
pub fn reset(motions: *CustomMotions, gpa: Allocator) void {
    for (motions.running.items) |running| gpa.free(running.text);
    motions.running.clearRetainingCapacity();
    motions.under_way = 0;
    motions.animated.clearRetainingCapacity();
    motions.showed.clearRetainingCapacity();
    motions.sizes.clearRetainingCapacity();
    for (motions.shapes.values()) |*shape| shape.deinit(gpa);
    motions.shapes.clearRetainingCapacity();
}

/// Forgets what every element showed, whose maps `Customs.forget` forgot.
/// The transitions under way keep running, since they own what they read.
pub fn forgetMaps(motions: *CustomMotions) void {
    motions.showed.clearRetainingCapacity();
}

/// Whether a transition is under way or an animation moves, at `now`,
/// which the window moves at each frame.
pub fn isMoving(motions: *const CustomMotions, now: Io.Timestamp) bool {
    if (motions.under_way != 0) return true;
    for (motions.animated.items) |*animated| {
        if (animated.isMoving(now)) return true;
    }
    return false;
}

/// Whether the table holds a transition under way or an animation of
/// element `element`.
pub fn hasElement(motions: *const CustomMotions, element: Tape.Key) bool {
    for (motions.running.items) |running| {
        if (running.element == element) return true;
    }
    for (motions.animated.items) |animated| {
        if (animated.element == element) return true;
    }
    return false;
}

/// The transitions under way of element `element`, which lie together in
/// `running`.
pub fn transitionsOf(motions: *const CustomMotions, element: Tape.Key) []const Running {
    const span = motions.spanOf(element);
    return motions.running.items[span.start..span.end];
}

/// Moves the live value of each transition of element `element` to where it
/// is at `now`, writing no text, for a frame in which only the clock moved
/// for the element. Returns false when a transition has ended, moves
/// discretely, shows no live value, inherits or changed form, or when an
/// animation moves the element's custom properties. The cascade then
/// follows the element whole.
pub fn stepLive(motions: *CustomMotions, customs: *Customs, element: Tape.Key, now: Io.Timestamp, stamp: u32) bool {
    for (motions.animated.items) |animated| {
        if (animated.element == element) return false;
    }
    const span = motions.spanOf(element);
    for (motions.running.items[span.start..span.end]) |running| {
        const typed = switch (running.way) {
            .typed => |typed| typed,
            .discrete => return false,
        };
        const slot = running.slot orelse return false;
        if (typed.transition.isDone(now) or customs.live.items[@backingInt(slot)].count != 1) return false;
        const shown: registered.Typed = .fromVector(typed.syntax, typed.transition.at(now));
        if (!customs.isLiveFor(slot, shown)) return false;
        customs.moveLive(slot, shown, stamp);
    }
    motions.cursor = span.end;
    return true;
}

/// Ends every transition of element `element`, which is gone.
pub fn dropElement(motions: *CustomMotions, gpa: Allocator, customs: *Customs, element: Tape.Key) void {
    var i = motions.running.items.len;
    while (i > 0) {
        i -= 1;
        if (motions.running.items[i].element != element) continue;
        motions.remove(gpa, customs, i);
    }
    i = motions.animated.items.len;
    while (i > 0) {
        i -= 1;
        if (motions.animated.items[i].element == element) _ = motions.animated.orderedRemove(i);
    }
    _ = motions.showed.swapRemove(element);
    motions.dropSize(element);
    motions.dropShape(gpa, element);
}

/// Ends the transition of the font size of element `element` and forgets
/// the size.
pub fn dropSize(motions: *CustomMotions, element: Tape.Key) void {
    const dropped = motions.sizes.fetchSwapRemove(element) orelse return;
    if (dropped.value.transition != null) motions.under_way -= 1;
}

/// `dropSize` for the shape of a float.
pub fn dropShape(motions: *CustomMotions, gpa: Allocator, element: Tape.Key) void {
    var dropped = motions.shapes.fetchSwapRemove(element) orelse return;
    if (dropped.value.isMoving()) motions.under_way -= 1;
    dropped.value.deinit(gpa);
}

/// Keeps `map` as what the element at `place` showed, which a transition
/// moved at `moved`, or null where none did since the element was last
/// followed.
pub fn noteShowed(motions: *CustomMotions, gpa: Allocator, place: Place, map: Customs.Map, moved: ?Io.Timestamp) Allocator.Error!void {
    const found = try motions.showed.getOrPut(gpa, place.element);
    const before = if (found.found_existing) found.value_ptr.moved else null;
    found.value_ptr.* = .{ .map = map, .view = place.view, .node = place.node, .stamp = place.stamp, .moved = moved orelse before };
}

/// Whether the table holds anything of an element that a restyle of its
/// whole view must reach, for `sweep` to forget what it did not.
pub fn hasPlaces(motions: *const CustomMotions) bool {
    return motions.showed.count() != 0 or motions.animated.items.len != 0;
}

/// Forgets what each element of view `view` showed that pass `stamp`, which
/// restyled every element of the view, did not reach, and ends its
/// animations: the elements that went, and those whose motions no longer
/// move custom properties.
pub fn sweep(motions: *CustomMotions, view: Tape.Key, stamp: u32) void {
    const showed = motions.showed.values();
    var i = showed.len;
    while (i > 0) {
        i -= 1;
        if (showed[i].view == view and showed[i].stamp != stamp) motions.showed.swapRemoveAt(i);
    }
    i = motions.animated.items.len;
    while (i > 0) {
        i -= 1;
        const animated = motions.animated.items[i];
        if (animated.view == view and animated.stamp != stamp) _ = motions.animated.orderedRemove(i);
    }
}

/// Forgets the font size and the shape of each element of view `view` that
/// pass `stamp`, which restyled every element of the view, did not reach.
pub fn sweepStepped(motions: *CustomMotions, gpa: Allocator, view: Tape.Key, stamp: u32) void {
    var i = motions.sizes.count();
    while (i > 0) {
        i -= 1;
        const size = motions.sizes.values()[i];
        if (size.view == view and size.stamp != stamp) motions.dropSize(motions.sizes.keys()[i]);
    }
    i = motions.shapes.count();
    while (i > 0) {
        i -= 1;
        const shape = &motions.shapes.values()[i];
        if (shape.view == view and shape.stamp != stamp) motions.dropShape(gpa, motions.shapes.keys()[i]);
    }
}

/// Follows the custom properties of the element at `place` from what it
/// showed to `target`, the map its declarations make over its parent's
/// `outer`, at `now`: starts, changes and ends the transitions of `list`,
/// steps the animations of `animations`, and returns the value each moving
/// property shows, valid until the next call. The animations' values come
/// first, so that a transition of the same property wins. `sheet_source` is
/// the sheet's text.
pub fn follow(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    list: []const CustomTransition,
    animations: []const Motions.CustomAnimation,
    outer: Customs.Map,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error![]const Shown {
    motions.shown.clearRetainingCapacity();
    try motions.animate(gpa, customs, sheet_source, place, animations, outer, target, now);
    var span = motions.spanOf(place.element);
    // `start` and `show` find the element's transitions here again.
    motions.cursor = span.start;
    var i = span.start;
    while (i < span.end) {
        if (!try change(gpa, customs, sheet_source, &motions.running.items[i], list, target, now)) {
            motions.remove(gpa, customs, i);
            span.end -= 1;
            continue;
        }
        i += 1;
    }
    if (list.len != 0) if (motions.showed.get(place.element)) |before| {
        for (list) |item| {
            if (item.name) |name| {
                if (!motions.animates(place.element, animations, name)) try motions.start(gpa, customs, sheet_source, place, list, name, before.map, target, now);
                continue;
            }
            // `all` moves each property whose values interpolate, and with
            // discrete motion allowed, every one.
            for (customs.registrations) |registration| {
                if (motions.animates(place.element, animations, registration.name)) continue;
                try motions.start(gpa, customs, sheet_source, place, list, registration.name, before.map, target, now);
            }
            if (!item.allows_discrete) continue;
            for ([_]Customs.Map{ before.map, target }) |map| {
                for (customs.get(map)) |property| {
                    if (motions.animates(place.element, animations, property.name)) continue;
                    try motions.start(gpa, customs, sheet_source, place, list, property.name, before.map, target, now);
                }
            }
        }
    };
    return motions.show(gpa, customs, sheet_source, place, now);
}

/// Where the transitions of `element` lie in `running`: at `cursor` when
/// they begin there, or where a search finds them, or an empty span at the
/// end when it has none.
fn spanOf(motions: *const CustomMotions, element: Tape.Key) Span {
    const items = motions.running.items;
    const at = motions.cursor;
    const first = if (at < items.len and items[at].element == element and (at == 0 or items[at - 1].element != element)) at else for (items, 0..) |running, i| {
        if (running.element == element) break i;
    } else return .{ .start = items.len, .end = items.len };
    var end = first + 1;
    while (end < items.len and items[end].element == element) end += 1;
    return .{ .start = first, .end = end };
}

/// Ends the transition at `i` of `running`, and leaves its live value.
fn remove(motions: *CustomMotions, gpa: Allocator, customs: *Customs, i: usize) void {
    const running = motions.running.items[i];
    gpa.free(running.text);
    if (running.slot) |slot| customs.closeLive(slot);
    _ = motions.running.orderedRemove(i);
    motions.under_way -= 1;
}

/// Changes the transition `running` of an element whose declarations now
/// make `target`, as css-transitions-1 §3 says, and returns whether it
/// still runs: not once no item of `list` moves it, nor once the property
/// takes a value it cannot move to.
fn change(
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    running: *Running,
    list: []const CustomTransition,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error!bool {
    const name = running.nameOf();
    const after = valueOf(customs, target, name) orelse return false;
    const source = customs.sourceOf(sheet_source);
    switch (running.way) {
        .typed => |*typed| {
            const item = CustomTransition.of(list, name, true) orelse return false;
            const next = switch (try customs.computedOf(gpa, sheet_source, typed.syntax, after)) {
                .typed => |value| value.vector(),
                .kept, .invalid => return false,
            };
            if (motion.css.eql(next, typed.transition.to)) return true;
            typed.transition = typed.transition.change(next, now, item.timing, item.delay) orelse return false;
            return true;
        },
        .discrete => |*run| {
            const item = CustomTransition.of(list, name, false) orelse return false;
            const next = textOf(after, source);
            if (std.mem.eql(u8, next, running.toOf())) return true;
            // A change while it runs starts again from what it shows, and
            // one to what it shows ends it.
            const current = if (run.output(now) >= 0.5) running.toOf() else running.fromOf();
            if (std.mem.eql(u8, current, next)) return false;
            const again = motion.css.Run.init(now, item.timing, item.delay) orelse return false;
            const text = try gpa.alloc(u8, name.len + current.len + next.len);
            @memcpy(text[0..name.len], name);
            @memcpy(text[name.len..][0..current.len], current);
            @memcpy(text[name.len + current.len ..], next);
            gpa.free(running.text);
            running.text = text;
            running.from_len = @intCast(current.len);
            run.* = again;
            return true;
        },
    }
}

/// Starts a transition of the property `name` of the element at `place`,
/// when no transition of it is under way, its value in `before` differs
/// from its value in `target`, and an item of `list` moves it.
fn start(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    list: []const CustomTransition,
    name: []const u8,
    before: Customs.Map,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error!void {
    const span = motions.spanOf(place.element);
    for (motions.running.items[span.start..span.end]) |running| {
        if (Customs.eqlName(running.nameOf(), name)) return;
    }
    // A property in neither map, or with a guaranteed-invalid value on
    // either side, has nothing to move between.
    const from = valueOf(customs, before, name) orelse return;
    const to = valueOf(customs, target, name) orelse return;
    const source = customs.sourceOf(sheet_source);
    if (Customs.eqlTokens(source, from, to)) return;
    const registration = customs.registrationOf(name);
    const syntax: registered.Syntax = if (registration) |found| found.syntax else .universal;
    const is_typed = syntax != .universal;
    const item = CustomTransition.of(list, name, is_typed) orelse return;
    try motions.running.ensureUnusedCapacity(gpa, 1);
    if (is_typed) {
        const start_value = switch (try customs.computedOf(gpa, sheet_source, syntax, from)) {
            .typed => |value| value.vector(),
            .kept, .invalid => return,
        };
        const end_value = switch (try customs.computedOf(gpa, sheet_source, syntax, to)) {
            .typed => |value| value.vector(),
            .kept, .invalid => return,
        };
        const transition = motion.css.Transition.init(start_value, end_value, now, item.timing, item.delay) orelse return;
        motions.running.insertAssumeCapacity(span.end, .{
            .element = place.element,
            .view = place.view,
            .text = try gpa.dupe(u8, name),
            .name_len = @intCast(name.len),
            .way = .{ .typed = .{ .syntax = syntax, .transition = transition } },
        });
        motions.under_way += 1;
        return;
    }
    const run = motion.css.Run.init(now, item.timing, item.delay) orelse return;
    const from_text = textOf(from, source);
    const to_text = textOf(to, source);
    const text = try gpa.alloc(u8, name.len + from_text.len + to_text.len);
    @memcpy(text[0..name.len], name);
    @memcpy(text[name.len..][0..from_text.len], from_text);
    @memcpy(text[name.len + from_text.len ..], to_text);
    motions.running.insertAssumeCapacity(span.end, .{
        .element = place.element,
        .view = place.view,
        .text = text,
        .name_len = @intCast(name.len),
        .from_len = @intCast(from_text.len),
        .way = .{ .discrete = run },
    });
    motions.under_way += 1;
}

/// Adds to `shown` the value that each custom property of the keyframes of
/// `animations`, those of the element at `place`, shows at `now` over
/// `target`, the map the element's declarations make.
fn animate(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    animations: []const Motions.CustomAnimation,
    outer: Customs.Map,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error!void {
    try motions.stepAnimations(gpa, place, animations, now);
    for (animations) |*item| {
        const at = motions.progressOf(place.element, item, now) orelse continue;
        for (item.frames, 0..) |frame, f| {
            const is_first = for (item.frames[0..f]) |earlier| {
                if (Customs.eqlName(earlier.name, frame.name)) break false;
            } else true;
            if (!is_first) continue;
            const run = try motions.animatedValue(gpa, customs, sheet_source, item, frame.name, outer, target, at);
            try motions.shown.append(gpa, .{ .name = frame.name, .run = run, .is_animated = true });
        }
    }
}

/// Steps each item of `animations`, the animation of the element at `place`,
/// to `now`. An item the element no longer declares goes, and one it
/// declares again starts again.
pub fn stepAnimations(motions: *CustomMotions, gpa: Allocator, place: Place, animations: []const Motions.CustomAnimation, now: Io.Timestamp) Allocator.Error!void {
    var i = motions.animated.items.len;
    while (i > 0) {
        i -= 1;
        const animated = motions.animated.items[i];
        if (animated.element != place.element) continue;
        const is_declared = for (animations) |item| {
            if (item.place == animated.place and std.hash.Wyhash.hash(0, item.name) == animated.name) break true;
        } else false;
        if (!is_declared) _ = motions.animated.orderedRemove(i);
    }
    for (animations) |*item| {
        const animated = motions.animatedOf(place.element, item) orelse added: {
            try motions.animated.append(gpa, .{
                .element = place.element,
                .view = place.view,
                .node = place.node,
                .place = item.place,
                .name = std.hash.Wyhash.hash(0, item.name),
                .timing = item.timing,
                .start = now,
                .paused = if (item.play_state == .paused) .zero else null,
                .stamp = place.stamp,
            });
            break :added &motions.animated.items[motions.animated.items.len - 1];
        };
        animated.view = place.view;
        animated.node = place.node;
        animated.stamp = place.stamp;
        animated.timing = item.timing;
        animated.moves_customs = item.frames.len != 0;
        animated.moves_size = for (item.steps) |frame| {
            if (frame.property == .font_size) break true;
        } else false;
        // A pause holds the time it has run, and running again goes on from
        // there (css-animations-1 §4.8, `animation-play-state`).
        switch (item.play_state) {
            .paused => if (animated.paused == null) {
                animated.paused = animated.start.durationTo(now);
            },
            .running => if (animated.paused) |held| {
                animated.start = now.subDuration(held);
                animated.paused = null;
            },
        }
        animated.applied_before = animated.applied;
        animated.applied = item.timing.appliesAt(animated.elapsed(now));
        if (animated.applied or animated.applied_before) animated.moved = now;
    }
}

/// How far through its keyframes `item`, an animation of element `element`
/// that `stepAnimations` stepped, is at `now`, or null while it applies
/// nothing.
pub fn progressOf(motions: *const CustomMotions, element: Tape.Key, item: *const Motions.CustomAnimation, now: Io.Timestamp) ?f32 {
    const animated = motions.animatedOf(element, item) orelse return null;
    return motion.css.sample(item.timing, animated.elapsed(now));
}

/// The animation of `animated` that runs `item` for element `element`.
fn animatedOf(motions: *const CustomMotions, element: Tape.Key, item: *const Motions.CustomAnimation) ?*Animated {
    const name = std.hash.Wyhash.hash(0, item.name);
    return for (motions.animated.items) |*animated| {
        if (animated.element == element and animated.place == item.place and animated.name == name) break animated;
    } else null;
}

/// Whether an item of `animations`, those of element `element`, applies a
/// value of the property `name` or stopped applying one at the last step,
/// so that what it changes starts no transition: the element's after-change
/// style holds the value the animation gives (css-transitions-1 §3).
fn animates(motions: *const CustomMotions, element: Tape.Key, animations: []const Motions.CustomAnimation, name: []const u8) bool {
    if (animations.len == 0) return false;
    for (motions.animated.items) |animated| {
        if (animated.element != element or !(animated.applied or animated.applied_before)) continue;
        for (animations) |item| {
            if (item.place != animated.place) continue;
            for (item.frames) |frame| {
                if (Customs.eqlName(frame.name, name)) return true;
            }
        }
    }
    return false;
}

/// The most keyframes of one property that an animation reads, with the
/// two it adds at 0 and at 1, as `animation.zig` reads those of zui's own.
const max_stops = 32;

/// The values that the keyframes of an animation give one property, with the
/// element's own at 0 and at 1 where none gives one there
/// (css-animations-1 §3).
pub fn Stops(comptime T: type) type {
    return struct {
        const Self = @This();

        /// The element's own value.
        own: T,
        /// The easing of each keyframe that names none.
        easing: motion.Easing,
        stops: [max_stops]motion.css.Stop = undefined,
        values: [max_stops]T = undefined,
        len: usize = 0,

        /// The values on either side of a progress, and how far it is from
        /// the first to the second.
        pub const Interval = struct { from: T, to: T, fraction: f32 };

        /// Adds the value of a keyframe at `offset`, which stands before none
        /// that was added. A later one at the same offset wins.
        pub fn add(s: *Self, offset: f32, easing: ?motion.Easing, value: T) void {
            if (s.len == 0 and offset > 0) s.append(0, null, s.own);
            if (s.len != 0 and s.stops[s.len - 1].offset == offset) s.len -= 1;
            if (s.len == max_stops - 1) return;
            s.append(offset, easing, value);
        }

        /// The values on either side of the progress `at`, or null where no
        /// keyframe gave one.
        pub fn between(s: *Self, at: f32) ?Interval {
            if (s.len == 0) return null;
            if (s.stops[s.len - 1].offset < 1) s.append(1, null, s.own);
            if (s.len == 1) return .{ .from = s.values[0], .to = s.values[0], .fraction = 0 };
            const interval = motion.css.between(s.stops[0..s.len], at);
            return .{ .from = s.values[interval.first], .to = s.values[interval.second], .fraction = interval.fraction };
        }

        fn append(s: *Self, offset: f32, easing: ?motion.Easing, value: T) void {
            s.stops[s.len] = .{ .offset = offset, .easing = easing orelse s.easing };
            s.values[s.len] = value;
            s.len += 1;
        }
    };
}

/// The value of the property `name` that the animation `item` shows at
/// progress `at`, kept in `customs`, or null for the guaranteed-invalid
/// value: between the keyframes on either side, along the easing of the
/// first, with its value in `target` at 0 and 1 where no keyframe declares
/// it (css-animations-1 §3). A value that is not typed changes half way.
fn animatedValue(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    item: *const Motions.CustomAnimation,
    name: []const u8,
    outer: Customs.Map,
    target: Customs.Map,
    at: f32,
) Allocator.Error!?Sheet.Range {
    const base = valueOf(customs, target, name);
    var stops: Stops(?[]const Token) = .{ .own = base, .easing = item.easing };
    for (item.frames) |frame| {
        if (!Customs.eqlName(frame.name, name)) continue;
        stops.add(frame.offset, frame.easing, keyframeValue(customs, customs.sourceOf(sheet_source), outer, base, name, frame.value));
    }
    const interval = stops.between(at) orelse return null;
    const from = interval.from;
    const to = interval.to;
    motions.text.clearRetainingCapacity();
    if (customs.registrationOf(name)) |registration| if (registration.syntax != .universal) moved: {
        const start_value = try typedOf(customs, gpa, sheet_source, registration.syntax, target, from orelse break :moved) orelse break :moved;
        const end_value = try typedOf(customs, gpa, sheet_source, registration.syntax, target, to orelse break :moved) orelse break :moved;
        var out: Io.Writer.Allocating = .fromArrayList(gpa, &motions.text);
        defer motions.text = out.toArrayList();
        const shown_value = registered.Typed.fromVector(registration.syntax, motion.css.lerp(start_value, end_value, interval.fraction));
        shown_value.format(&out.writer) catch return error.OutOfMemory;
        return customs.declare(gpa, sheet_source, out.written());
    };
    const shown = (if (interval.fraction < 0.5) from else to) orelse return null;
    // `declare` may move the text the tokens point into, so the value is
    // read from a copy.
    try motions.text.appendSlice(gpa, textOf(shown, customs.sourceOf(sheet_source)));
    return customs.declare(gpa, sheet_source, motions.text.items);
}

/// The value that a keyframe's `tokens` give the property `name`, or null for
/// the guaranteed-invalid value. `outer` holds the properties of the
/// element's parent, and `base` is the element's own value, to which
/// `revert-layer` rolls back from a keyframe (css-cascade-5 §revert-layer).
fn keyframeValue(customs: *const Customs, source: []const u8, outer: Customs.Map, base: ?[]const Token, name: []const u8, tokens: []const Token) ?[]const Token {
    const is_inherited = if (customs.registrationOf(name)) |registration| registration.inherits else true;
    const from: Customs.Map = switch (Customs.keywordOf(tokens, source) orelse return tokens) {
        .initial => .empty,
        .inherit => outer,
        .unset, .revert => if (is_inherited) outer else .empty,
        .revert_layer, .revert_rule => return base,
        else => return tokens,
    };
    return valueOf(customs, from, name);
}

/// The computed value of `tokens`, which point into `Customs.sourceOf`,
/// for a registered property of `syntax`, laid out as
/// `registered.Typed.vector` does, with each `var()` read from `map`, or
/// null when the syntax does not take it.
fn typedOf(customs: *Customs, gpa: Allocator, sheet_source: []const u8, syntax: registered.Syntax, map: Customs.Map, tokens: []const Token) Allocator.Error!?motion.css.Vector {
    const source = customs.sourceOf(sheet_source);
    const value = if (!values.hasVar(tokens, source)) tokens else switch (try customs.substitute(gpa, sheet_source, map, tokens)) {
        .tokens => |substituted| substituted,
        .invalid, .context => return null,
    };
    return switch (try customs.computedOf(gpa, sheet_source, syntax, value)) {
        .typed => |typed| typed.vector(),
        .kept, .invalid => null,
    };
}

/// Ends each transition of the element at `place` that is done by `now`,
/// and returns the value each other one shows, kept in `customs`: a typed
/// one's in its live value, written over in each frame.
fn show(motions: *CustomMotions, gpa: Allocator, customs: *Customs, sheet_source: []const u8, place: Place, now: Io.Timestamp) Allocator.Error![]const Shown {
    var span = motions.spanOf(place.element);
    defer motions.cursor = span.end;
    var i = span.start;
    while (i < span.end) {
        const running = &motions.running.items[i];
        if (running.isDone(now)) {
            motions.remove(gpa, customs, i);
            span.end -= 1;
            continue;
        }
        const value: []const u8 = switch (running.way) {
            .typed => |typed| {
                const shown_value = registered.Typed.fromVector(typed.syntax, typed.transition.at(now));
                if (running.slot) |slot| if (!customs.isLiveFor(slot, shown_value)) {
                    // A value of another form takes a live value whose text
                    // writes it so, as `Customs.Form` says.
                    customs.closeLive(slot);
                    running.slot = null;
                };
                if (running.slot) |slot| {
                    customs.setLive(slot, shown_value, place.stamp);
                } else {
                    // A property that inherits hands its value on, so its
                    // map changes with it, as `Customs.openLive` says.
                    const inherits = if (customs.registrationOf(running.nameOf())) |registration| registration.inherits else true;
                    running.slot = try customs.openLive(gpa, sheet_source, shown_value, inherits, place.stamp);
                }
                try motions.shown.append(gpa, .{ .name = running.nameOf(), .run = customs.liveRun(running.slot.?) });
                i += 1;
                continue;
            },
            .discrete => |run| if (run.output(now) >= 0.5) running.toOf() else running.fromOf(),
        };
        if (try customs.declare(gpa, sheet_source, value)) |run| {
            try motions.shown.append(gpa, .{ .name = running.nameOf(), .run = run });
        }
        i += 1;
    }
    return motions.shown.items;
}

/// The value of the property `name` in `map`: its tokens, the initial
/// value of a registered property the map lacks, or null for the
/// guaranteed-invalid value.
fn valueOf(customs: *const Customs, map: Customs.Map, name: []const u8) ?[]const Token {
    for (customs.get(map)) |property| {
        if (Customs.eqlName(property.name, name)) return property.value;
    }
    const registration = customs.registrationOf(name) orelse return null;
    return customs.tokensOf(registration.initial orelse return null);
}

/// The text of `tokens`, which point into `source`, from the first to the
/// last.
fn textOf(tokens: []const Token, source: []const u8) []const u8 {
    if (tokens.len == 0) return "";
    return source[tokens[0].loc.start..tokens[tokens.len - 1].loc.end];
}
