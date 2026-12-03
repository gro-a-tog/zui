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
//! Modelled on `animation.Table`, whose entries are keyed by element and
//! property: `running` is an `std.ArrayList` that a frame walks in order
//! and that keeps its capacity when a transition ends, and `showed` an
//! `std.array_hash_map.Auto` (std/array_hash_map.zig), whose entries a
//! sweep removes by index.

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

/// The transitions under way, by element and in the order they started.
running: std.ArrayList(Running) = .empty,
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

/// An element the cascade reaches.
pub const Place = struct {
    element: Tape.Key,
    view: Tape.Key,
    node: u32,
};

/// The value a property under way shows, as a run of the tokens that
/// `Customs` keeps.
pub const Shown = struct {
    name: []const u8,
    run: Sheet.Range,
};

pub fn deinit(motions: *CustomMotions, gpa: Allocator) void {
    for (motions.running.items) |running| gpa.free(running.text);
    motions.running.deinit(gpa);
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
    motions.showed.clearRetainingCapacity();
}

/// Forgets what every element showed, whose maps `Customs.forget` forgot.
/// The transitions under way keep running, since they own what they read.
pub fn forgetMaps(motions: *CustomMotions) void {
    motions.showed.clearRetainingCapacity();
}

/// Whether a transition is under way, which the window moves at each frame.
pub fn isMoving(motions: *const CustomMotions) bool {
    return motions.running.items.len != 0;
}

/// Whether a transition of element `element` is under way.
pub fn isMovingElement(motions: *const CustomMotions, element: Tape.Key) bool {
    for (motions.running.items) |running| {
        if (running.element == element) return true;
    }
    return false;
}

/// Ends every transition of element `element`, which is gone.
pub fn dropElement(motions: *CustomMotions, gpa: Allocator, element: Tape.Key) void {
    var i = motions.running.items.len;
    while (i > 0) {
        i -= 1;
        if (motions.running.items[i].element != element) continue;
        gpa.free(motions.running.items[i].text);
        _ = motions.running.orderedRemove(i);
    }
    _ = motions.showed.swapRemove(element);
}

/// Keeps `map` as what the element at `place` showed in pass `stamp`.
pub fn noteShowed(motions: *CustomMotions, gpa: Allocator, place: Place, map: Customs.Map, stamp: u32) Allocator.Error!void {
    try motions.showed.put(gpa, place.element, .{ .map = map, .view = place.view, .node = place.node, .stamp = stamp });
}

/// Forgets what each element of view `view` showed that pass `stamp`, which
/// restyled every element of the view, did not reach: the elements that
/// went, and those whose transitions no longer move custom properties.
pub fn sweep(motions: *CustomMotions, view: Tape.Key, stamp: u32) void {
    const showed = motions.showed.values();
    var i = showed.len;
    while (i > 0) {
        i -= 1;
        if (showed[i].view == view and showed[i].stamp != stamp) motions.showed.swapRemoveAt(i);
    }
}

/// Follows the custom properties of the element at `place` from what it
/// showed to `target`, the map its declarations make, with the items of its
/// transition that move custom properties, `list`, at `now`: starts,
/// changes and ends its transitions, and returns the value each one under
/// way shows, which holds until the next call. `sheet_source` is the
/// sheet's text, which `Customs.sourceOf` reads tokens from.
pub fn follow(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    list: []const CustomTransition,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error![]const Shown {
    motions.shown.clearRetainingCapacity();
    const source = customs.sourceOf(sheet_source);
    var i: usize = 0;
    while (i < motions.running.items.len) {
        const running = &motions.running.items[i];
        if (running.element == place.element and !try change(gpa, customs, source, running, list, target, now)) {
            gpa.free(running.text);
            _ = motions.running.orderedRemove(i);
            continue;
        }
        i += 1;
    }
    if (list.len != 0) if (motions.showed.get(place.element)) |before| {
        for (list) |item| {
            if (item.name) |name| {
                try motions.start(gpa, customs, source, place, list, name, before.map, target, now);
                continue;
            }
            // `all` moves each property whose values interpolate, and with
            // discrete motion allowed, every one.
            for (customs.registrations) |registration| {
                try motions.start(gpa, customs, source, place, list, registration.name, before.map, target, now);
            }
            if (!item.allows_discrete) continue;
            for ([_]Customs.Map{ before.map, target }) |map| {
                for (customs.get(map)) |property| try motions.start(gpa, customs, source, place, list, property.name, before.map, target, now);
            }
        }
    };
    return motions.show(gpa, customs, sheet_source, place.element, now);
}

/// Changes the transition `running` of an element whose declarations now
/// make `target`, as css-transitions-1 §3 says, and returns whether it
/// still runs: not once no item of `list` moves it, nor once the property
/// takes a value it cannot move to.
fn change(
    gpa: Allocator,
    customs: *const Customs,
    source: []const u8,
    running: *Running,
    list: []const CustomTransition,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error!bool {
    const name = running.nameOf();
    const after = valueOf(customs, target, name) orelse return false;
    switch (running.way) {
        .typed => |*typed| {
            const item = CustomTransition.of(list, name, true) orelse return false;
            const next = switch (registered.compute(typed.syntax, after, source)) {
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
    customs: *const Customs,
    source: []const u8,
    place: Place,
    list: []const CustomTransition,
    name: []const u8,
    before: Customs.Map,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error!void {
    for (motions.running.items) |running| {
        if (running.element == place.element and values.eqlCustomName(running.nameOf(), name)) return;
    }
    // A property in neither map, or with a guaranteed-invalid value on
    // either side, has nothing to move between.
    const from = valueOf(customs, before, name) orelse return;
    const to = valueOf(customs, target, name) orelse return;
    if (Customs.eqlTokens(source, from, to)) return;
    const registration = customs.registrationOf(name);
    const syntax: registered.Syntax = if (registration) |found| found.syntax else .universal;
    const is_typed = syntax != .universal;
    const item = CustomTransition.of(list, name, is_typed) orelse return;
    try motions.running.ensureUnusedCapacity(gpa, 1);
    if (is_typed) {
        const start_value = switch (registered.compute(syntax, from, source)) {
            .typed => |value| value.vector(),
            .kept, .invalid => return,
        };
        const end_value = switch (registered.compute(syntax, to, source)) {
            .typed => |value| value.vector(),
            .kept, .invalid => return,
        };
        const transition = motion.css.Transition.init(start_value, end_value, now, item.timing, item.delay) orelse return;
        motions.running.appendAssumeCapacity(.{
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
    motions.running.appendAssumeCapacity(.{
        .element = place.element,
        .view = place.view,
        .text = text,
        .name_len = @intCast(name.len),
        .from_len = @intCast(from_text.len),
        .way = .{ .discrete = run },
    });
}

/// Ends each transition of `element` that is done by `now`, and returns the
/// value each other one shows, kept in `customs`.
fn show(motions: *CustomMotions, gpa: Allocator, customs: *Customs, sheet_source: []const u8, element: Tape.Key, now: Io.Timestamp) Allocator.Error![]const Shown {
    var i: usize = 0;
    while (i < motions.running.items.len) {
        const running = &motions.running.items[i];
        if (running.element != element) {
            i += 1;
            continue;
        }
        if (running.isDone(now)) {
            gpa.free(running.text);
            _ = motions.running.orderedRemove(i);
            continue;
        }
        motions.text.clearRetainingCapacity();
        const value: []const u8 = switch (running.way) {
            .typed => |typed| written: {
                var out: Io.Writer.Allocating = .fromArrayList(gpa, &motions.text);
                defer motions.text = out.toArrayList();
                const shown_value = registered.Typed.fromVector(typed.syntax, typed.transition.at(now));
                shown_value.format(&out.writer) catch return error.OutOfMemory;
                break :written out.written();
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
        if (values.eqlCustomName(property.name, name)) return property.value;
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
