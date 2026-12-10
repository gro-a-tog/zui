//! The transitions of custom properties (css-properties-values-api-1
//! §animation-behavior-of-custom-properties, css-transitions-1 §3,
//! css-transitions-2 §transition-behavior-property): what moves the custom
//! properties of an element from one computed value to the next while no
//! body runs.
//!
//! A registered property of a typed syntax, such as `<length>` or
//! `<color>`, moves by its computed value, as `registered.Typed.vector`
//! lays it out. The values of every other custom property interpolate only
//! discretely: such a property moves only by an item of the transition that
//! allows discrete motion, and shows its start value until the output of
//! the timing function reaches one half, then its end value (Web
//! Animations §animating-properties).
//!
//! The cascade calls `follow` for each element whose transition moves
//! custom properties, with the map its declarations make, which is its
//! after-change style. An element that showed a map before, its
//! before-change style, starts a transition of each property whose value
//! changed and that an item of its transition moves. One under way changes,
//! reverses or ends as `motion.css.Transition` says, and one whose element
//! no longer moves it ends at once. `follow` hands back the value each
//! property under way shows, which the cascade puts in the place of the
//! element's own declaration of it, so that a `var()` of it, in another
//! custom property or in any property, reads the value under way. At each
//! frame after, the window restyles each element that `running` holds,
//! with no body, until its transitions end.
//!
//! An element with no map before, in its first style, starts nothing:
//! `@starting-style` gives no custom property a value to start from.
//!
//! The keyframes of an animation move custom properties too (css-animations-1
//! §3): `animated` holds each item of an element's animation whose
//! keyframes declare one, from the moment the element first declares it, as
//! `animation.Keyframed` holds those of zui's own properties. At each step,
//! each property its keyframes declare takes the value between the two
//! keyframes on either side of the animation's progress, along the easing
//! of the first, with the element's own value at 0 and at 1 where no
//! keyframe declares it. A registered property of a typed syntax moves by
//! its computed value, and any other changes half way, as CSS animates a
//! discrete value. An animated value wins over the element's normal
//! declarations and loses to its important ones, and a property an
//! animation applies starts no transition, since its after-change style
//! holds the animated value.
//!
//! A typed property under way shows its value through a live value of
//! `Customs`, which `show` writes over at each frame, so that the element's
//! map stays the same and nothing is kept for a value it shows once.
//!
//! Modelled on `animation.Table`, whose entries are keyed by element and
//! property: `running` and `animated` are `std.ArrayList`s that a frame
//! walks in order and that keep their capacity when a motion ends, and
//! `showed` an `std.array_hash_map.Auto` (std/array_hash_map.zig), whose
//! entries a sweep removes by index.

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
const CustomTransition = Motions.CustomTransition;
const Token = tokenizer.Token;
const CustomMotions = @This();

/// The transitions under way, in the order their elements first started
/// one, and those of each element together, in the order they started.
running: std.ArrayList(Running) = .empty,
/// Where in `running` the transitions of the element after the last that
/// `follow` reached begin, as they do when the cascade reaches the elements
/// in the order of `running`, as `Styles.stepCustomMotions` does, so that
/// `spanOf` finds them with no search.
cursor: usize = 0,
/// The animations through keyframes that declare custom properties, of
/// each element that declares one.
animated: std.ArrayList(Animated) = .empty,
/// What each element whose transition moves custom properties showed the
/// last time the cascade reached it, by the element's key.
showed: std.array_hash_map.Auto(Tape.Key, Showed) = .empty,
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
/// properties, as `animation.Keyframed` is one of zui's own properties.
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

    /// How far it has run at `now`, its pauses left out.
    pub fn elapsed(animated: *const Animated, now: Io.Timestamp) Io.Duration {
        return animated.paused orelse animated.start.durationTo(now);
    }

    /// Whether frames move it: it runs and has not ended, or it ended since
    /// the last step and its element still shows its values.
    pub fn isMoving(animated: *const Animated, now: Io.Timestamp) bool {
        if (animated.paused != null) return false;
        const elapsed_now = animated.elapsed(now);
        if (animated.timing.phaseOf(elapsed_now) != .after) return true;
        return animated.applied and motion.css.sample(animated.timing, elapsed_now) == null;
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
    motions.shown.deinit(gpa);
    motions.text.deinit(gpa);
    motions.* = undefined;
}

/// Ends every transition and forgets what every element showed, when the
/// sheet that gave them changes.
pub fn reset(motions: *CustomMotions, gpa: Allocator) void {
    for (motions.running.items) |running| gpa.free(running.text);
    motions.running.clearRetainingCapacity();
    motions.animated.clearRetainingCapacity();
    motions.showed.clearRetainingCapacity();
}

/// Forgets what every element showed, whose maps `Customs.forget` forgot.
/// The transitions under way keep running, since they own what they read.
pub fn forgetMaps(motions: *CustomMotions) void {
    motions.showed.clearRetainingCapacity();
}

/// Whether a transition is under way or an animation moves, at `now`,
/// which the window moves at each frame.
pub fn isMoving(motions: *const CustomMotions, now: Io.Timestamp) bool {
    if (motions.running.items.len != 0) return true;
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

/// Moves the live value of each transition of element `element` to where
/// it is at `now`, with `Customs.moveLive`, which writes no text, for a
/// frame in which only the window's clock moved for the element: `follow`
/// would then change, start and end nothing, and show what this shows.
/// Returns false when that does not hold of its transitions, and then the
/// cascade follows the element whole, which shows each value again: one
/// has ended, moves discretely, shows no live value yet, shows one of a
/// property that inherits, whose map changes with it, or now shows a value
/// of another form, or an animation moves the element's custom properties.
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
}

/// Keeps `map` as what the element at `place` showed.
pub fn noteShowed(motions: *CustomMotions, gpa: Allocator, place: Place, map: Customs.Map) Allocator.Error!void {
    try motions.showed.put(gpa, place.element, .{ .map = map, .view = place.view, .node = place.node, .stamp = place.stamp });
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

/// Follows the custom properties of the element at `place` from what it
/// showed to `target`, the map its declarations make, with the items of its
/// transition that move custom properties, `list`, and those of its
/// animation whose keyframes declare them, `animations`, at `now`: starts,
/// changes and ends its transitions, steps its animations, and returns the
/// value each property they move shows, which holds until the next call,
/// those of animations first, so that a transition's value of the same
/// property comes later and wins. `sheet_source` is the sheet's text,
/// which `Customs.sourceOf` reads tokens from.
pub fn follow(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    list: []const CustomTransition,
    animations: []const Motions.CustomAnimation,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error![]const Shown {
    motions.shown.clearRetainingCapacity();
    try motions.animate(gpa, customs, sheet_source, place, animations, target, now);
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
}

/// Steps each item of `animations`, the animation of the element at `place`
/// whose keyframes declare custom properties, at `now`, and adds to `shown`
/// the value each property its keyframes declare shows over `target`, the
/// map the element's declarations make. An item the element no longer
/// declares goes, and one it declares again starts again.
fn animate(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    animations: []const Motions.CustomAnimation,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error!void {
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
        const name = std.hash.Wyhash.hash(0, item.name);
        const animated = for (motions.animated.items) |*animated| {
            if (animated.element == place.element and animated.place == item.place and animated.name == name) break animated;
        } else added: {
            try motions.animated.append(gpa, .{
                .element = place.element,
                .view = place.view,
                .node = place.node,
                .place = item.place,
                .name = name,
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
        const at = motion.css.sample(item.timing, animated.elapsed(now)) orelse {
            animated.applied = false;
            continue;
        };
        animated.applied = true;
        for (item.frames, 0..) |frame, f| {
            const is_first = for (item.frames[0..f]) |earlier| {
                if (Customs.eqlName(earlier.name, frame.name)) break false;
            } else true;
            if (!is_first) continue;
            const run = try motions.animatedValue(gpa, customs, sheet_source, item, frame.name, target, at);
            try motions.shown.append(gpa, .{ .name = frame.name, .run = run, .is_animated = true });
        }
    }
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

/// The value of the property `name` that the animation `item` shows at
/// `at`, a progress through its iteration, kept in `customs`, or null for
/// the guaranteed-invalid value: between the two keyframes that declare it
/// on either side, along the easing of the first, with its value in
/// `target` at 0 and at 1 where no keyframe declares it (css-animations-1
/// §3). A registered property of a typed syntax moves by its computed
/// value, and any other, or one of a value its syntax does not take,
/// changes half way.
fn animatedValue(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    item: *const Motions.CustomAnimation,
    name: []const u8,
    target: Customs.Map,
    at: f32,
) Allocator.Error!?Sheet.Range {
    var stops: [max_stops]motion.css.Stop = undefined;
    var tokens: [max_stops]?[]const Token = undefined;
    var len: usize = 0;
    const base = valueOf(customs, target, name);
    for (item.frames) |frame| {
        if (!Customs.eqlName(frame.name, name)) continue;
        if (len == 0 and frame.offset > 0) {
            stops[0] = .{ .offset = 0, .easing = item.easing };
            tokens[0] = base;
            len = 1;
        }
        // A later declaration at the same offset wins.
        if (len != 0 and stops[len - 1].offset == frame.offset) {
            stops[len - 1].easing = frame.easing orelse item.easing;
            tokens[len - 1] = frame.value;
            continue;
        }
        if (len == max_stops - 1) break;
        stops[len] = .{ .offset = frame.offset, .easing = frame.easing orelse item.easing };
        tokens[len] = frame.value;
        len += 1;
    }
    if (len == 0) return null;
    if (stops[len - 1].offset < 1) {
        stops[len] = .{ .offset = 1, .easing = item.easing };
        tokens[len] = base;
        len += 1;
    }
    const interval: motion.css.Interval = if (len == 1) .{ .first = 0, .second = 0, .fraction = 0 } else motion.css.between(stops[0..len], at);
    const from = tokens[interval.first];
    const to = tokens[interval.second];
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
