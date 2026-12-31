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
const css_values = @import("../values.zig");
const animation = @import("../../animation.zig");
const Turn = @import("../../image.zig").Store.Turn;
const motion = @import("../../motion.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Customs = @import("Customs.zig");
const float_shape_motions = @import("float_shape_motions.zig");
const font_mixes = @import("font_mixes.zig");
const Interned = @import("interned.zig").Interned;
const starting = @import("starting.zig");
const Style = @import("Style.zig");
const value_motions = @import("value_motions.zig");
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
/// and the elements among `shapes` and `values` that one moves.
under_way: usize = 0,
/// The animations through keyframes that declare custom properties or a
/// property of `Motions.Stepped`, of each element that declares one.
animated: std.ArrayList(Animated) = .empty,
/// Where in `animated` those of each element that has one begin, by its key.
chains: std.array_hash_map.Auto(Tape.Key, Chain) = .empty,
/// The typed properties that those animations show now.
animating: std.ArrayList(Animating) = .empty,
/// What each element whose transition moves custom properties showed the
/// last time the cascade reached it, by the element's key.
showed: std.array_hash_map.Auto(Tape.Key, Showed) = .empty,
/// The maps that the elements of the view being restyled whole had before, in a
/// sheet whose transitions may move custom properties, and null otherwise.
maps_before: ?[]const Customs.Map = null,
/// Where those are.
kept_maps: std.ArrayList(Customs.Map) = .empty,
/// Whether the view under restyle has the elements of `kept_maps` and nothing
/// moves a custom property, so that an element with the map it had needs no look.
is_still: bool = false,
/// The font size of each element whose transition moves it, by the
/// element's key, which `font_sizes.zig` steps.
sizes: std.array_hash_map.Auto(Tape.Key, Size) = .empty,
/// The shape of each float whose transition moves it, by the element's key,
/// which `float_shape_motions.zig` steps.
shapes: std.array_hash_map.Auto(Tape.Key, float_shape_motions.Moving) = .empty,
/// The other values of each element whose transition may move them, by the
/// element's key, which `value_motions.zig` steps.
values: std.array_hash_map.Auto(Tape.Key, value_motions.Moving) = .empty,
/// How the pictures inside each element look that shows another look than its
/// rules give it, by the element's key.
looks: std.array_hash_map.Auto(Tape.Key, Look) = .empty,
/// Whether one of `looks` changed in the restyle under way, after which what is
/// inside its element is restyled too.
has_new_look: bool = false,
/// What `value_motions.zig` gave elements for `clip`.
clips: Interned(style.ClipPath) = .{},
/// What it gave them for their anchors, whose names the tapes point to. None
/// goes, since a value that flips is one that the sheet has.
anchorings: Interned(Style.Anchoring) = .{},
/// The lists of axes that `font_mixes.zig` looked at.
axes: font_mixes.Axes = .{},
/// Room for the values of the element that `value_motions.zig` steps.
scratch: std.heap.ArenaAllocator.State = .init,
/// Room for `follow`: the values it hands back, and their text.
shown: std.ArrayList(Shown) = .empty,
text: std.ArrayList(u8) = .empty,
/// Room for `placed`.
placed_items: PlacedItems = .{},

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
    /// Where the next of its element's is in `animated`, which is the first
    /// again after the last.
    next: u32,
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
    /// Whether `animating` holds every custom property it shows, and its
    /// keyframes declare no property of `Motions.Stepped`.
    is_live: bool = false,
    /// Whether it had ended at the last step, after which it moves nothing.
    is_over: bool = false,
    /// How far through its keyframes the last step without a restyle found it,
    /// while it applied.
    progress: f32 = undefined,
    /// How far it may go and still show what the last step gave.
    still: Still = .none,
    /// When a step last gave its values or ended them, if one did.
    moved: ?Io.Timestamp = null,
    /// The timeline it follows in place of the clock, which holds it as a
    /// pause does.
    timeline: ?Follower = null,

    /// The progresses, from one on and before another, over which an animation
    /// shows the same.
    pub const Still = struct {
        from: f32,
        to: f32,

        pub const none: Still = .{ .from = 0, .to = 0 };
        /// Of one that applies nothing.
        pub const all: Still = .{ .from = -std.math.inf(f32), .to = std.math.inf(f32) };

        pub fn both(a: Still, b: Still) Still {
            return .{ .from = @max(a.from, b.from), .to = @min(a.to, b.to) };
        }
    };

    /// Whether it shows at `now` what the last step gave, which leaves it to the
    /// frames after.
    pub fn isStill(animated: *Animated, now: Io.Timestamp) bool {
        const still = animated.still;
        if (still.from >= still.to) return false;
        if (animated.progressAt(now)) |at| {
            if (!animated.applied or at < still.from or at >= still.to) return false;
        } else if (animated.applied or animated.isPast(now)) return false;
        if (animated.timeline) |*timeline| timeline.has_moved = false;
        return true;
    }

    /// How an animation follows its timeline: by the one of zui's own
    /// properties that the same item of the element's list makes, which reads
    /// the timeline for both.
    pub const Follower = struct {
        /// The animation of `animation.Table.progressOn`.
        index: u8,
        /// The fill the item declares.
        fill: motion.css.Fill,
        progress: ?f64,
        /// The `Placement.count` of the ranges that its keyframes stood in at
        /// the last restyle, or 0 for keyframes that name none.
        placement: u32,
        /// Whether the timeline moved since the last step.
        has_moved: bool = false,
    };

    /// Whether it runs `item`.
    fn isOf(animated: *const Animated, item: *const Motions.CustomAnimation) bool {
        return animated.place == item.place and animated.name == std.hash.Wyhash.hash(0, item.name);
    }

    /// How far it has run at `now`, its pauses left out.
    pub fn elapsed(animated: *const Animated, now: Io.Timestamp) Io.Duration {
        return animated.paused orelse animated.start.durationTo(now);
    }

    /// Whether the next step moves it: it runs and has not ended, or it ended
    /// since the last step, or its timeline moved.
    pub fn isMoving(animated: *const Animated) bool {
        if (animated.timeline) |*timeline| return timeline.has_moved;
        return animated.paused == null and !animated.is_over;
    }

    /// How far through its keyframes it is at `now`, or null while it
    /// applies nothing.
    fn progressAt(animated: *const Animated, now: Io.Timestamp) ?f32 {
        return motion.css.sample(animated.timing, animated.elapsed(now));
    }

    inline fn isPast(animated: *const Animated, now: Io.Timestamp) bool {
        return animated.timing.phaseOf(animated.elapsed(now)) == .after;
    }
};

/// The animations of one element in `animated`.
pub const Chain = struct {
    /// Where one of them is, from which the others follow.
    first: u32,
    /// The pass of the cascade that last took the element in to be restyled.
    noted: ?u32 = null,
};

/// Goes through the animations of one element.
pub const Own = struct {
    items: []Animated,
    first: u32,
    at: ?u32,

    pub const none: Own = .{ .items = &.{}, .first = 0, .at = null };

    pub fn next(own: *Own) ?*Animated {
        const animated = &own.items[own.at orelse return null];
        own.at = if (animated.next == own.first) null else animated.next;
        return animated;
    }
};

/// A typed custom property of one element that an animation shows.
pub const Animating = struct {
    element: Tape.Key,
    /// The place in the element's `animation` list of the item that gives
    /// the value: the last that sets the property.
    place: u32,
    /// The property's name, which the table owns, as a transition's.
    name: []u8,
    syntax: registered.Syntax,
    /// The live value of `Customs` that shows it, once shown.
    slot: ?Customs.Slot = null,
    /// The keyframes that set it, as the last restyle of the element read
    /// them, from one at 0 to one at 1.
    stops: std.MultiArrayList(Stop) = .empty,
    /// Whether the step under way reached it.
    is_seen: bool = true,

    const Stop = struct { at: motion.css.Stop, value: motion.css.Vector };

    /// The value it shows at progress `at`.
    fn valueAt(animating: *const Animating, at: f32) registered.Typed {
        const interval = motion.css.between(animating.stops.items(.at), at);
        const stop_values = animating.stops.items(.value);
        return .fromVector(animating.syntax, motion.css.lerp(stop_values[interval.first], stop_values[interval.second], interval.fraction));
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

/// What a motion shows of how a picture looks, which the pictures inside its element
/// inherit, or null for what its rules say.
pub const Look = struct {
    view: Tape.Key,
    /// The pass of the cascade that reached the element last.
    stamp: u32,
    image_rendering: ?style.paint.Rendering = null,
    image_orientation: ?Turn = null,
};

/// Where the transitions of one element lie in `running`.
const Span = struct { start: usize, end: usize };

/// An element the cascade reaches, and the pass that reaches it.
pub const Place = struct {
    element: Tape.Key,
    view: Tape.Key,
    node: u32,
    stamp: u32,
    /// The motions of the window's own properties.
    table: *const animation.Table,
};

/// What moves the properties of `Motions.Stepped` of an element at `now`, which
/// `font_sizes.zig`, `float_shape_motions.zig` and `value_motions.zig` step.
pub const Step = struct {
    place: Place,
    now: Io.Timestamp,
    animations: []const Motions.CustomAnimation,
    transitions: *const Motions.StepTransitions,
    /// The transition of every other property.
    transition: ?*const style.Transition,
    /// Whether the element had no style before, as `starting.comes` says, and the
    /// style that its transitions start from.
    comes: bool = false,
    start: ?*const starting.Start = null,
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
    motions.kept_maps.deinit(gpa);
    motions.clips.deinit(gpa);
    motions.anchorings.deinit(gpa);
    motions.axes.deinit(gpa);
    motions.scratch.promote(gpa).deinit();
    motions.animated.deinit(gpa);
    motions.chains.deinit(gpa);
    for (motions.animating.items) |*animating| freeAnimating(gpa, animating);
    motions.animating.deinit(gpa);
    motions.showed.deinit(gpa);
    motions.sizes.deinit(gpa);
    for (motions.shapes.values()) |*shape| shape.deinit(gpa);
    motions.shapes.deinit(gpa);
    for (motions.values.values()) |*moving| moving.deinit(gpa);
    motions.values.deinit(gpa);
    motions.looks.deinit(gpa);
    motions.shown.deinit(gpa);
    motions.placed_items.deinit(gpa);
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
    motions.chains.clearRetainingCapacity();
    for (motions.animating.items) |*animating| freeAnimating(gpa, animating);
    motions.animating.clearRetainingCapacity();
    motions.showed.clearRetainingCapacity();
    motions.sizes.clearRetainingCapacity();
    for (motions.shapes.values()) |*shape| shape.deinit(gpa);
    motions.shapes.clearRetainingCapacity();
    for (motions.values.values()) |*moving| moving.deinit(gpa);
    motions.values.clearRetainingCapacity();
    motions.looks.clearRetainingCapacity();
    motions.axes.deinit(gpa);
    motions.axes = .{};
}

/// `scratch`, empty and with the room it had, whose state the caller puts back.
pub fn takeScratch(motions: *CustomMotions, gpa: Allocator) std.heap.ArenaAllocator {
    var scratch = motions.scratch.promote(gpa);
    _ = scratch.reset(.retain_capacity);
    return scratch;
}

/// Forgets what every element showed, whose maps `Customs.forget` forgot.
/// The transitions under way keep running, since they own what they read.
pub fn forgetMaps(motions: *CustomMotions) void {
    motions.showed.clearRetainingCapacity();
}

/// Lets go of what a restyle kept of the view it was of.
pub fn forgetKept(motions: *CustomMotions) void {
    motions.maps_before = null;
    motions.is_still = false;
}

/// Whether a transition is under way or an animation moves, which the
/// window moves at each frame.
pub fn isMoving(motions: *const CustomMotions) bool {
    if (motions.under_way != 0) return true;
    for (motions.animated.items) |*animated| {
        if (animated.isMoving()) return true;
    }
    return false;
}

/// Whether a frame may have a motion to step or a timeline to read. In
/// line, so that a frame of a window with none tests two counts.
pub inline fn isStepped(motions: *const CustomMotions) bool {
    return motions.under_way != 0 or motions.animated.items.len != 0;
}

/// Whether `hasElement` holds for some element. In line, so that a restyle
/// in a window with no such motion tests two counts.
pub inline fn hasElements(motions: *const CustomMotions) bool {
    return motions.running.items.len != 0 or motions.animated.items.len != 0;
}

/// Whether the table holds a transition under way or an animation of
/// element `element`.
pub fn hasElement(motions: *const CustomMotions, element: Tape.Key) bool {
    for (motions.running.items) |running| {
        if (running.element == element) return true;
    }
    return motions.chains.contains(element);
}

/// The animations of element `element`.
pub fn animationsOf(motions: *const CustomMotions, element: Tape.Key) Own {
    const chain = motions.chains.get(element) orelse return .none;
    return .{ .items = motions.animated.items, .first = chain.first, .at = chain.first };
}

/// The transitions under way of element `element`, which lie together in
/// `running`.
pub fn transitionsOf(motions: *const CustomMotions, element: Tape.Key) []const Running {
    const span = motions.spanOf(element);
    return motions.running.items[span.start..span.end];
}

/// Where the transitions of element `element` begin in `running`, or its
/// length when it has none.
pub fn firstOf(motions: *const CustomMotions, element: Tape.Key) usize {
    return motions.spanOf(element).start;
}

/// Reads the timelines that animations follow from `table`, and returns
/// whether one moved since the last step of its animation.
pub fn readTimelines(motions: *CustomMotions, table: *const animation.Table) bool {
    var has_moved = false;
    for (motions.animated.items) |*animated| {
        const timeline = if (animated.timeline) |*found| found else continue;
        const progress = table.progressOn(animated.element, timeline.index, animated.name);
        if (placementCount(table, animated.element, timeline.index) != timeline.placement) {
            // The restyle of the element reads its keyframes again.
            timeline.has_moved = true;
            animated.is_live = false;
        }
        if (!std.meta.eql(progress, timeline.progress)) {
            timeline.progress = progress;
            if (animation.timelines.hold(&animated.timing, &animated.paused, timeline.fill, progress)) timeline.has_moved = true;
        }
        has_moved = has_moved or timeline.has_moved;
    }
    return has_moved;
}

/// The `Placement.count` of the keyframes of animation `index` of `element`, or
/// 0 when none of them names a range.
fn placementCount(table: *const animation.Table, element: Tape.Key, index: u8) u32 {
    const placement = table.timelines.placed.placementOf(.{ .element = element, .property = .transform, .animation = index }) orelse return 0;
    return placement.count;
}

/// `animations`, those of the element at `place`, or where a keyframe names a
/// range of its timeline, a copy whose keyframes stand where the last layout
/// put that, without those of a range that the timeline does not have. Valid
/// until the next call.
pub fn placed(motions: *CustomMotions, gpa: Allocator, place: Place, animations: []const Motions.CustomAnimation) Allocator.Error![]const Motions.CustomAnimation {
    const is_ranged = for (animations) |*item| {
        if (isRanged(item.frames) or isRanged(item.steps)) break true;
    } else false;
    if (!is_ranged) return animations;
    const room = &motions.placed_items;
    room.clear();
    var frame_count: usize = 0;
    var step_count: usize = 0;
    for (animations) |*item| {
        frame_count += item.frames.len;
        step_count += item.steps.len;
    }
    try room.items.ensureTotalCapacity(gpa, animations.len);
    try room.frames.ensureTotalCapacity(gpa, frame_count);
    try room.steps.ensureTotalCapacity(gpa, step_count);
    for (animations) |*item| {
        const placement = place.table.timelines.placed.placementOf(.{ .element = place.element, .property = .transform, .animation = item.index });
        const copy = room.items.addOneAssumeCapacity();
        copy.* = item.*;
        copy.frames = placeFrames(Motions.CustomFrame, &room.frames, item.frames, placement);
        copy.steps = placeFrames(Motions.StepFrame, &room.steps, item.steps, placement);
    }
    return room.items.items;
}

/// Room for what `placed` returns.
const PlacedItems = struct {
    items: std.ArrayList(Motions.CustomAnimation) = .empty,
    frames: std.ArrayList(Motions.CustomFrame) = .empty,
    steps: std.ArrayList(Motions.StepFrame) = .empty,

    fn clear(room: *PlacedItems) void {
        room.items.clearRetainingCapacity();
        room.frames.clearRetainingCapacity();
        room.steps.clearRetainingCapacity();
    }

    fn deinit(room: *PlacedItems, gpa: Allocator) void {
        room.items.deinit(gpa);
        room.frames.deinit(gpa);
        room.steps.deinit(gpa);
    }
};

/// Whether one of `frames` names a range, which stands after those that do
/// not.
fn isRanged(frames: anytype) bool {
    return frames.len != 0 and frames[frames.len - 1].range != null;
}

/// `frames`, each a `Frame`, where `placement` puts them, appended to `room`,
/// which has room for them.
fn placeFrames(comptime Frame: type, room: *std.ArrayList(Frame), frames: []const Frame, placement: ?*const animation.timelines.Placement) []const Frame {
    if (!isRanged(frames)) return frames;
    const first = room.items.len;
    for (frames) |frame| {
        var copy = frame;
        if (frame.range != null) copy.offset = (placement orelse continue).offsetOf(frame.range, frame.offset) orelse continue;
        room.appendAssumeCapacity(copy);
    }
    std.sort.insertion(Frame, room.items[first..], {}, struct {
        fn isBefore(_: void, a: Frame, b: Frame) bool {
            return a.offset < b.offset;
        }
    }.isBefore);
    return room.items[first..];
}

/// The live value that shows the custom property `name` of `element`, or
/// null when no motion shows it in one.
pub fn slotOf(motions: *const CustomMotions, element: Tape.Key, name: []const u8) ?Customs.Slot {
    // A transition wins over an animation, as `follow` has it.
    for (motions.transitionsOf(element)) |*running| {
        if (Customs.eqlName(running.nameOf(), name)) return running.slot;
    }
    for (motions.animating.items) |*animating| {
        if (animating.element == element and Customs.eqlName(animating.name, name)) return animating.slot;
    }
    return null;
}

/// Whether element `element` has a motion that moves its custom properties,
/// and every one shows a live value that `stepLive` may move.
pub fn isLive(motions: *const CustomMotions, customs: *const Customs, element: Tape.Key) bool {
    const transitions = motions.transitionsOf(element);
    for (transitions) |*running| {
        if (running.way != .typed or !hasOneRegion(customs, running.slot)) return false;
    }
    var is_any = transitions.len != 0;
    var own = motions.animationsOf(element);
    while (own.next()) |animated| {
        if (!animated.is_live) return false;
        is_any = true;
    }
    for (motions.animating.items) |*animating| {
        if (animating.element == element and !hasOneRegion(customs, animating.slot)) return false;
    }
    return is_any;
}

/// Whether `slot` is a live value of a property that no child inherits.
fn hasOneRegion(customs: *const Customs, slot: ?Customs.Slot) bool {
    return customs.live.items[@backingInt(slot orelse return false)].count == 1;
}

/// Moves the live values of element `element`, whose transitions begin at
/// `first`, to where they are at `now`, and returns where the next element's
/// begin, or null when one takes a restyle, as the end of a motion does.
/// `animated` is where one of its animations is, where the caller knows it.
pub inline fn stepLive(motions: *CustomMotions, customs: *Customs, element: Tape.Key, first: usize, animated: ?u32, now: Io.Timestamp, stamp: u32) ?usize {
    if (animated) |i| {
        if (!motions.stepLiveAnimations(customs, i, now, stamp)) return null;
    } else if (motions.animated.items.len != 0 and !motions.stepLiveAnimationsOf(customs, element, now, stamp)) return null;
    const items = motions.running.items;
    var at = first;
    while (at < items.len and items[at].element == element) : (at += 1) {
        // The live value of one that moves discretely, inherits or changed
        // form is not the element's own to move.
        const typed = switch (items[at].way) {
            .typed => |*typed| typed,
            .discrete => return null,
        };
        const slot = items[at].slot orelse return null;
        const transition = &typed.transition;
        if (transition.isDone(now) or !hasOneRegion(customs, slot)) return null;
        const syntax = typed.syntax;
        // The color of a control inherits, so its live value has two regions.
        std.safety.assert(syntax != .control_color);
        const shown: registered.Typed = .fromVector(syntax, motion.css.lerp(transition.from, transition.to, transition.run.output(now)));
        if (!customs.isLiveFor(slot, shown)) return null;
        customs.moveLive(slot, shown, stamp);
    }
    return at;
}

/// `stepLive` for the animations of element `element`, if it has any.
noinline fn stepLiveAnimationsOf(motions: *CustomMotions, customs: *Customs, element: Tape.Key, now: Io.Timestamp, stamp: u32) bool {
    const chain = motions.chains.get(element) orelse return true;
    return motions.stepLiveAnimations(customs, chain.first, now, stamp);
}

/// `stepLive` for the animations of an element, of which one is at `first`.
/// False too for an entry of `animating` that has none of `animated`.
noinline fn stepLiveAnimations(motions: *CustomMotions, customs: *Customs, first: u32, now: Io.Timestamp, stamp: u32) bool {
    const items = motions.animated.items;
    const element = items[first].element;
    var animated = &items[first];
    while (true) {
        const progress = animated.progressAt(now);
        if (!animated.is_live or animated.applied != (progress != null)) return false;
        if (progress) |share| animated.progress = share;
        animated.stamp = stamp;
        animated.is_over = animated.isPast(now);
        if (animated.timeline) |*timeline| timeline.has_moved = false;
        if (animated.next == first) break;
        animated = &items[animated.next];
    }
    for (motions.animating.items) |*animating| {
        if (animating.element != element) continue;
        if (!hasOneRegion(customs, animating.slot)) return false;
        const last = animated;
        while (animated.place != animating.place) {
            animated = &items[animated.next];
            if (animated == last) return false;
        }
        if (!animated.applied) return false;
        const shown = animating.valueAt(animated.progress);
        if (!customs.isLiveFor(animating.slot.?, shown)) return false;
        customs.moveLive(animating.slot.?, shown, stamp);
    }
    return true;
}

/// Ends every transition of element `element`, which is gone.
pub fn dropElement(motions: *CustomMotions, gpa: Allocator, customs: *Customs, element: Tape.Key) void {
    motions.dropCustoms(gpa, customs, element);
    while (motions.chains.get(element)) |chain| motions.removeAnimated(gpa, customs, chain.first);
    motions.dropSize(element);
    motions.dropShape(gpa, element);
    motions.dropValues(gpa, element);
}

/// Ends the transitions of the custom properties of element `element` and forgets
/// what it showed of them.
pub fn dropCustoms(motions: *CustomMotions, gpa: Allocator, customs: *Customs, element: Tape.Key) void {
    var i = motions.running.items.len;
    while (i > 0) {
        i -= 1;
        if (motions.running.items[i].element == element) motions.remove(gpa, customs, i);
    }
    _ = motions.showed.swapRemove(element);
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

/// `dropSize` for the values of `value_motions.zig`.
pub fn dropValues(motions: *CustomMotions, gpa: Allocator, element: Tape.Key) void {
    if (motions.values.count() == 0) return;
    var dropped = motions.values.fetchSwapRemove(element) orelse return;
    if (dropped.value.isMoving()) motions.under_way -= 1;
    dropped.value.deinit(gpa);
}

/// Ends every motion of the elements of view `view`, which is gone, and
/// forgets what they showed.
pub fn dropView(motions: *CustomMotions, gpa: Allocator, customs: *Customs, view: Tape.Key) void {
    var i = motions.running.items.len;
    while (i > 0) {
        i -= 1;
        if (motions.running.items[i].view == view) motions.remove(gpa, customs, i);
    }
    motions.sweep(gpa, customs, view, null);
    motions.sweepStepped(gpa, view, null);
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
/// move custom properties. With no `stamp`, every element of the view.
pub fn sweep(motions: *CustomMotions, gpa: Allocator, customs: *Customs, view: Tape.Key, stamp: ?u32) void {
    // No element went, and the restyle forgot each whose motions no longer move
    // one.
    if (motions.is_still) return;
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
        if (animated.view == view and animated.stamp != stamp) motions.removeAnimated(gpa, customs, i);
    }
}

/// Forgets the font size, the shape and the values of each element of view
/// `view` that pass `stamp`, which restyled every element of the view, did not
/// reach. With no `stamp`, every element of the view.
pub fn sweepStepped(motions: *CustomMotions, gpa: Allocator, view: Tape.Key, stamp: ?u32) void {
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
    i = motions.values.count();
    while (i > 0) {
        i -= 1;
        const moving = &motions.values.values()[i];
        if (moving.view == view and moving.stamp != stamp) motions.dropValues(gpa, motions.values.keys()[i]);
    }
    i = motions.looks.count();
    while (i > 0) {
        i -= 1;
        const look = motions.looks.values()[i];
        if (look.view != view or look.stamp == stamp) continue;
        motions.looks.swapRemoveAt(i);
        if (stamp != null) motions.has_new_look = true;
    }
}

/// Follows the custom properties of the element at `place` from what it
/// showed to `target`, the map its declarations make over its parent's
/// `outer`, at `now`: starts, changes and ends the transitions of `list`,
/// steps the animations of `declared_animations`, and returns the value each moving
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
    declared_animations: []const Motions.CustomAnimation,
    outer: Customs.Map,
    target: Customs.Map,
    now: Io.Timestamp,
) Allocator.Error![]const Shown {
    const animations = try motions.placed(gpa, place, declared_animations);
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
    // Two values of one map are the same.
    if (list.len != 0) if (motions.showed.get(place.element)) |before| if (before.map != target) {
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
    const first = if (at < items.len and items[at].element == element and (at == 0 or items[at - 1].element != element)) at else for (items, 0..) |*running, i| {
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

/// Ends the animation at `i` of `animated`, and leaves the live values it
/// shows.
fn removeAnimated(motions: *CustomMotions, gpa: Allocator, customs: *Customs, i: usize) void {
    motions.unlink(@intCast(i));
    const animated = motions.animated.orderedRemove(i);
    var at = motions.animating.items.len;
    while (at > 0) {
        at -= 1;
        const animating = &motions.animating.items[at];
        if (animating.element == animated.element and animating.place == animated.place) motions.removeAnimating(gpa, customs, at);
    }
}

/// Takes the animation at `i` of `animated` out of the chain of its element, and
/// has each link follow those that move down when it goes.
fn unlink(motions: *CustomMotions, i: u32) void {
    const items = motions.animated.items;
    const at = motions.chains.getIndex(items[i].element).?;
    if (items[i].next == i) motions.chains.swapRemoveAt(at) else {
        var before = i;
        while (items[before].next != i) before = items[before].next;
        items[before].next = items[i].next;
        motions.chains.values()[at].first = before;
    }
    for (motions.chains.values()) |*chain| chain.first -= @intFromBool(chain.first > i);
    for (items) |*animated| animated.next -= @intFromBool(animated.next > i);
}

fn removeAnimating(motions: *CustomMotions, gpa: Allocator, customs: *Customs, i: usize) void {
    const animating = &motions.animating.items[i];
    if (animating.slot) |slot| customs.closeLive(slot);
    freeAnimating(gpa, animating);
    _ = motions.animating.orderedRemove(i);
}

fn freeAnimating(gpa: Allocator, animating: *Animating) void {
    gpa.free(animating.name);
    animating.stops.deinit(gpa);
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
            const next = try vectorOf(customs, gpa, sheet_source, typed.syntax, after) orelse return false;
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
    const ends: ?[2]motion.css.Vector = if (is_typed) found: {
        const start_value = try vectorOf(customs, gpa, sheet_source, syntax, from) orelse break :found null;
        break :found .{ start_value, try vectorOf(customs, gpa, sheet_source, syntax, to) orelse break :found null };
    } else null;
    // `auto` moves into no color, and flips half way where a transition lets it.
    if (is_typed and ends == null and syntax != .control_color) return;
    const item = CustomTransition.of(list, name, ends != null) orelse return;
    try motions.running.ensureUnusedCapacity(gpa, 1);
    if (ends) |between| {
        const transition = motion.css.Transition.init(between[0], between[1], now, item.timing, item.delay) orelse return;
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
    try motions.stepAnimations(gpa, customs, place, animations, now);
    for (motions.animating.items) |*animating| {
        if (animating.element == place.element) animating.is_seen = false;
    }
    for (animations, 0..) |*item, i| {
        motions.animatedOf(place.element, item).?.is_live = item.steps.len == 0;
        const at = motions.progressOf(place.element, item, now) orelse continue;
        for (item.frames, 0..) |frame, f| {
            if (hasFrameOf(item.frames[0..f], frame.name)) continue;
            // The last item that gives the property a value wins.
            const is_last = for (animations[i + 1 ..]) |*later| {
                if (hasFrameOf(later.frames, frame.name) and motions.progressOf(place.element, later, now) != null) break false;
            } else true;
            if (!is_last) continue;
            const run = try motions.animatedValue(gpa, customs, sheet_source, place, item, frame.name, outer, target, at);
            try motions.shown.append(gpa, .{ .name = frame.name, .run = run, .is_animated = true });
        }
    }
    var i = motions.animating.items.len;
    while (i > 0) {
        i -= 1;
        const animating = &motions.animating.items[i];
        if (animating.element == place.element and !animating.is_seen) motions.removeAnimating(gpa, customs, i);
    }
}

/// Whether one of `frames` declares the property `name`.
fn hasFrameOf(frames: []const Motions.CustomFrame, name: []const u8) bool {
    return for (frames) |frame| {
        if (Customs.eqlName(frame.name, name)) break true;
    } else false;
}

/// Steps each item of `animations`, the animation of the element at `place`,
/// to `now`. An item the element no longer declares goes, and one it
/// declares again starts again.
pub fn stepAnimations(motions: *CustomMotions, gpa: Allocator, customs: *Customs, place: Place, animations: []const Motions.CustomAnimation, now: Io.Timestamp) Allocator.Error!void {
    while (motions.staleOf(place.element, animations)) |i| motions.removeAnimated(gpa, customs, i);
    for (animations) |*item| {
        const animated = motions.animatedOf(place.element, item) orelse added: {
            try motions.animated.ensureUnusedCapacity(gpa, 1);
            const i: u32 = @intCast(motions.animated.items.len);
            const chain = try motions.chains.getOrPutValue(gpa, place.element, .{ .first = i });
            motions.animated.appendAssumeCapacity(.{
                .next = i,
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
            const items = motions.animated.items;
            const first = &items[chain.value_ptr.first];
            items[i].next = first.next;
            first.next = i;
            break :added &items[i];
        };
        animated.view = place.view;
        animated.node = place.node;
        animated.stamp = place.stamp;
        animated.still = .none;
        animated.moves_customs = item.frames.len != 0;
        animated.moves_size = for (item.steps) |frame| {
            if (frame.property == .font_size) break true;
        } else false;
        if (item.timeline) |attachment| {
            const progress = place.table.progressOn(place.element, item.index, animated.name);
            animated.timeline = .{ .index = item.index, .fill = item.timing.fill, .progress = progress, .placement = placementCount(place.table, place.element, item.index) };
            animated.timing = animation.timelines.timingOf(item.timing, attachment);
            _ = animation.timelines.hold(&animated.timing, &animated.paused, item.timing.fill, progress);
        } else {
            if (animated.timeline != null) {
                animated.timeline = null;
                animated.start = now;
                animated.paused = null;
            }
            animated.timing = item.timing;
            // A pause holds the time it has run, and running again goes on
            // from there (css-animations-1 §4.8, `animation-play-state`).
            switch (item.play_state) {
                .paused => if (animated.paused == null) {
                    animated.paused = animated.start.durationTo(now);
                },
                .running => if (animated.paused) |held| {
                    animated.start = now.subDuration(held);
                    animated.paused = null;
                },
            }
        }
        animated.applied_before = animated.applied;
        const phase = animated.timing.phaseOf(animated.elapsed(now));
        animated.applied = animated.timing.applies(phase);
        animated.is_over = phase == .after;
        if (animated.applied or animated.applied_before) animated.moved = now;
    }
}

/// Where in `animated` one of `element` is that `animations`, those that its
/// style declares, lack.
fn staleOf(motions: *const CustomMotions, element: Tape.Key, animations: []const Motions.CustomAnimation) ?u32 {
    var own = motions.animationsOf(element);
    while (own.at) |i| {
        const animated = own.next().?;
        for (animations) |*item| {
            if (animated.isOf(item)) break;
        } else return i;
    }
    return null;
}

/// How far through its keyframes `item`, an animation of element `element`
/// that `stepAnimations` stepped, is at `now`, or null while it applies
/// nothing.
pub fn progressOf(motions: *const CustomMotions, element: Tape.Key, item: *const Motions.CustomAnimation, now: Io.Timestamp) ?f32 {
    const animated = motions.animatedOf(element, item) orelse return null;
    return animated.progressAt(now);
}

/// The animation of `animated` that runs `item` for element `element`.
pub fn animatedOf(motions: *const CustomMotions, element: Tape.Key, item: *const Motions.CustomAnimation) ?*Animated {
    var own = motions.animationsOf(element);
    return while (own.next()) |animated| {
        if (animated.isOf(item)) break animated;
    } else null;
}

/// Whether an item of `animations`, those of element `element`, applies a
/// value of the property `name` or stopped applying one at the last step,
/// so that what it changes starts no transition: the element's after-change
/// style holds the value the animation gives (css-transitions-1 §3).
fn animates(motions: *const CustomMotions, element: Tape.Key, animations: []const Motions.CustomAnimation, name: []const u8) bool {
    if (animations.len == 0) return false;
    var own = motions.animationsOf(element);
    while (own.next()) |animated| {
        if (!(animated.applied or animated.applied_before)) continue;
        for (animations) |item| {
            if (item.place != animated.place) continue;
            if (hasFrameOf(item.frames, name)) return true;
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

        /// Adds the value that `frame`, a `Motions.CustomFrame` or a
        /// `Motions.StepFrame`, gives, which stands before none that was
        /// added. A later one at the same offset wins, except at a point of
        /// a range, where the property jumps from the one to the other.
        pub fn add(s: *Self, frame: anytype, value: T) void {
            if (s.len == 0 and frame.offset > 0) s.append(0, null, s.own);
            if (s.len != 0 and s.stops[s.len - 1].offset == frame.offset and frame.range == null) s.len -= 1;
            if (s.len == max_stops - 1) return;
            s.append(frame.offset, frame.easing, value);
        }

        /// Adds the element's own value at 1 where no keyframe stands there.
        fn end(s: *Self) void {
            if (s.stops[s.len - 1].offset < 1) s.append(1, null, s.own);
        }

        /// The values on either side of the progress `at`, or null where no
        /// keyframe gave one.
        pub fn between(s: *Self, at: f32) ?Interval {
            if (s.len == 0) return null;
            s.end();
            if (s.len == 1) return .{ .from = s.values[0], .to = s.values[0], .fraction = 0 };
            const interval = motion.css.between(s.stops[0..s.len], at);
            return .{ .from = s.values[interval.first], .to = s.values[interval.second], .fraction = interval.fraction };
        }

        /// The stop before the progress `at`, which `between` found an interval
        /// for, and the offset of the one after it.
        pub fn around(s: *const Self, at: f32) struct { motion.css.Stop, f32 } {
            if (s.len == 1) return .{ s.stops[0], s.stops[0].offset };
            const interval = motion.css.between(s.stops[0..s.len], at);
            return .{ s.stops[interval.first], s.stops[interval.second].offset };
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
/// it (css-animations-1 §3). Where every keyframe gives a typed value it is
/// in a live value. A value that is not typed changes half way.
fn animatedValue(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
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
        stops.add(&frame, keyframeValue(customs, customs.sourceOf(sheet_source), outer, base, name, frame.value));
    }
    if (stops.len == 0) return null;
    stops.end();
    const registration = customs.registrationOf(name);
    if (registration) |found| if (found.syntax != .universal) {
        if (try motions.showLive(gpa, customs, sheet_source, place, item.place, found, target, stops.stops[0..stops.len], stops.values[0..stops.len], at)) |run| return run;
    };
    motions.animatedOf(place.element, item).?.is_live = false;
    const interval = stops.between(at).?;
    const from = interval.from;
    const to = interval.to;
    motions.text.clearRetainingCapacity();
    if (registration) |found| if (found.syntax != .universal) moved: {
        const start_value = try typedOf(customs, gpa, sheet_source, found.syntax, target, from orelse break :moved) orelse break :moved;
        const end_value = try typedOf(customs, gpa, sheet_source, found.syntax, target, to orelse break :moved) orelse break :moved;
        var out: Io.Writer.Allocating = .fromArrayList(gpa, &motions.text);
        defer motions.text = out.toArrayList();
        const shown_value = registered.Typed.fromVector(found.syntax, motion.css.lerp(start_value, end_value, interval.fraction));
        shown_value.format(&out.writer) catch return error.OutOfMemory;
        return customs.declare(gpa, sheet_source, out.written());
    };
    const shown = (if (interval.fraction < 0.5) from else to) orelse return null;
    // `declare` may move the text the tokens point into, so the value is
    // read from a copy.
    try motions.text.appendSlice(gpa, textOf(shown, customs.sourceOf(sheet_source)));
    return customs.declare(gpa, sheet_source, motions.text.items);
}

/// Shows at progress `at` the property that `registration` registers, of the
/// element at `place`, in a live value, between the keyframes `stops`, whose
/// values are `tokens`. Returns its run, or null when a keyframe gives no
/// typed value.
fn showLive(
    motions: *CustomMotions,
    gpa: Allocator,
    customs: *Customs,
    sheet_source: []const u8,
    place: Place,
    item: u32,
    registration: *const Customs.Registration,
    target: Customs.Map,
    stops: []const motion.css.Stop,
    tokens: []const ?[]const Token,
    at: f32,
) Allocator.Error!?Sheet.Range {
    var vectors: [max_stops]motion.css.Vector = undefined;
    for (tokens, vectors[0..tokens.len]) |value, *vector| {
        vector.* = try typedOf(customs, gpa, sheet_source, registration.syntax, target, value orelse return null) orelse return null;
    }
    const animating = for (motions.animating.items) |*found| {
        if (found.element == place.element and Customs.eqlName(found.name, registration.name)) break found;
    } else added: {
        try motions.animating.ensureUnusedCapacity(gpa, 1);
        motions.animating.appendAssumeCapacity(.{ .element = place.element, .place = item, .name = try gpa.dupe(u8, registration.name), .syntax = registration.syntax });
        break :added &motions.animating.items[motions.animating.items.len - 1];
    };
    animating.place = item;
    animating.is_seen = true;
    try animating.stops.resize(gpa, stops.len);
    @memcpy(animating.stops.items(.at), stops);
    @memcpy(animating.stops.items(.value), vectors[0..stops.len]);
    const shown = animating.valueAt(at);
    if (animating.slot) |slot| if (!customs.isLiveFor(slot, shown)) {
        customs.closeLive(slot);
        animating.slot = null;
    };
    if (animating.slot) |slot| {
        customs.setLive(slot, shown, place.stamp);
    } else {
        // As a transition's, by `show`.
        animating.slot = try customs.openLive(gpa, sheet_source, shown, registration.inherits, place.stamp);
    }
    return customs.liveRun(animating.slot.?);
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
    const value = if (!css_values.hasVar(tokens, source)) tokens else try customs.substitute(gpa, sheet_source, map, tokens) orelse return null;
    return vectorOf(customs, gpa, sheet_source, syntax, value);
}

/// `typedOf` for tokens with no `var()`.
fn vectorOf(customs: *Customs, gpa: Allocator, sheet_source: []const u8, syntax: registered.Syntax, tokens: []const Token) Allocator.Error!?motion.css.Vector {
    if (syntax == .control_color) {
        if (customs.typedOf(tokens)) |live| return live.vector();
        if (tokens.len == 1 and tokenizer.eqlKeyword(tokens[0].loc.slice(customs.sourceOf(sheet_source)), "currentcolor")) return registered.Typed.current_color;
    }
    return switch (try customs.computedOf(gpa, sheet_source, syntax, tokens)) {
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
