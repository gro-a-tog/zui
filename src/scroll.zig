//! Scrolls that move by themselves: a touchpad flick that coasts to rest, a
//! scroll a program asks for that glides there, and a scroll container that
//! rests where its sheet says it snaps. Each is a distance along each axis
//! and a `Curve`, which `step` follows on the window's clock, so a motion
//! runs no body and rests at the same place at any frame rate.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const flows = @import("layout/flows.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Pointer = @import("Pointer.zig");
const scroll_origin = @import("layout/scroll_origin.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const timer = @import("timer.zig");
const Core = @import("Window.zig");
const Point = geometry.Point;

pub const cornerOf = scroll_origin.screenCornerOf;
pub const startOf = scroll_origin.startOf;
pub const anchoring = @import("scroll/anchoring.zig");
pub const Curve = @import("scroll/Curve.zig");
pub const hidden = @import("scroll/hidden.zig");
pub const snap = @import("scroll/snap.zig");
pub const Velocity = @import("scroll/Velocity.zig");

/// How a scroll that a program asks for goes there, as `behavior` says in
/// CSSOM View's `ScrollOptions`, and as css-overflow-3's `scroll-behavior`
/// says for a container, which has the first two.
pub const Behavior = enum(u2) {
    /// As the container's `scroll-behavior` says: a glide for `smooth`,
    /// and else a jump.
    auto,
    /// It glides, unless the person asked for less motion.
    smooth,
    /// It jumps.
    instant,
};

/// What a container does with a scroll that reaches its end, as
/// css-overscroll-behavior-1's `overscroll-behavior` says on one axis.
pub const Overscroll = enum(u2) {
    /// The scroll goes on to the container around it.
    auto,
    /// The scroll ends here.
    contain,
    /// The scroll ends here, and the container shows no effect of its own
    /// at its end. zui draws none, so it is `contain`.
    none,
    /// The scroll goes on, and the container shows no effect of its own at
    /// its end. zui draws none, so it is `auto`.
    chain,

    /// Whether a scroll goes on to the container around it.
    pub fn isChained(overscroll: Overscroll) bool {
        return switch (overscroll) {
            .auto, .chain => true,
            .contain, .none => false,
        };
    }
};

/// The axes a container snaps along, and how strictly: css-scroll-snap-1's
/// `scroll-snap-type` (§3.1).
pub const SnapType = struct {
    axis: Axis = .none,
    strictness: snap.Strictness = .proximity,

    pub const Axis = enum(u3) {
        none,
        x,
        y,
        both,
        /// The axis along which blocks follow each other in the container.
        block,
        /// The axis along which its lines run.
        in_line,
    };

    /// Whether a container of `mode` snaps along x and along y.
    pub fn axesIn(snap_type: SnapType, mode: style.WritingMode) struct { x: bool, y: bool } {
        return switch (snap_type.axis) {
            .none => .{ .x = false, .y = false },
            .x => .{ .x = true, .y = false },
            .y => .{ .x = false, .y = true },
            .both => .{ .x = true, .y = true },
            .block => .{ .x = mode.isVertical(), .y = !mode.isVertical() },
            .in_line => .{ .x = !mode.isVertical(), .y = mode.isVertical() },
        };
    }
};

/// Where an element aligns with the snapport of the container around it, along
/// the lines of the container and along its blocks: css-scroll-snap-1's
/// `scroll-snap-align` (§5.1), whose first word is the block axis's.
pub const SnapAlign = struct {
    in_line: snap.Align = .none,
    block: snap.Align = .none,
};

/// What a sheet gives one element of the properties of scrolling, each
/// under its longhand's name, at its initial value where the sheet says
/// nothing. The cascade keeps it as a rare group, and the window by the
/// element's key.
pub const Properties = struct {
    scroll_behavior: Behavior = .auto,
    overscroll_behavior_x: Overscroll = .auto,
    overscroll_behavior_y: Overscroll = .auto,
    scroll_snap_type: SnapType = .{},
    scroll_snap_align: SnapAlign = .{},
    scroll_snap_stop: snap.Stop = .normal,
    /// css-scroll-snap-1's `scroll-padding` (§4.2): `auto`, a length, or a
    /// share of the container's padding box along the side's axis with
    /// the length a calculation adds to it.
    scroll_padding_top: style.Mixed(style.Length) = .{ .length = .auto },
    scroll_padding_right: style.Mixed(style.Length) = .{ .length = .auto },
    scroll_padding_bottom: style.Mixed(style.Length) = .{ .length = .auto },
    scroll_padding_left: style.Mixed(style.Length) = .{ .length = .auto },
    /// css-scroll-snap-1's `scroll-margin` (§5.2), in logical pixels.
    scroll_margin_top: f32 = 0,
    scroll_margin_right: f32 = 0,
    scroll_margin_bottom: f32 = 0,
    scroll_margin_left: f32 = 0,

    /// Whether these are the initial values, which the window keeps
    /// nothing for.
    pub fn isInitial(properties: *const Properties) bool {
        return std.meta.eql(properties.*, Properties{});
    }
};

/// The properties a sheet gave one element.
pub const Styled = struct {
    properties: Properties,
    /// The view of the element and where it stood in that view's tape when
    /// the cascade last styled it, and the view's `renders` then, which
    /// tells whether the element is still declared there.
    view: u32,
    node: u32,
    renders: u32,
};

/// A scroll container, as a row of the window's views and a clip of that
/// view's tape.
pub const Container = struct {
    view: u32,
    clip: u32,
};

/// The containers that a scroll went to, one for each axis, and whether
/// the walk only asks where a scroll would go. `Pointer.scrollChained`
/// fills it.
pub const Chain = struct {
    x: ?Container = null,
    y: ?Container = null,
    /// The walk scrolls nothing and tells no body.
    is_probe: bool = false,
};

/// The axes along which a container keeps a scroll that reached its end.
pub const Kept = struct { x: bool, y: bool };

/// A container that moves by itself.
pub const Motion = struct {
    /// The container's view and the container, by key, which a render
    /// leaves standing, and where they were found last.
    view_key: Tape.Key,
    key: Tape.Key,
    view: u32,
    clip: u32,
    kind: Kind,
    curve: Curve,
    started: Io.Timestamp,
    /// The offset the motion started from, and how far it goes from there.
    origin: Point,
    distance: Point,
    /// The offset the last step left the container at. One that differs
    /// was moved by something else, such as a list that keeps its anchor,
    /// and moves the origin with it.
    written: Point,

    pub const Kind = enum {
        /// A flick that slows, which a press or a scroll stops.
        coast,
        /// A scroll that a program asked for.
        glide,
        /// A container that comes to rest on a snap position.
        settle,
    };

    /// Where the motion rests, should nothing stop it.
    pub fn target(motion: *const Motion) Point {
        return .{ .x = motion.origin.x + motion.distance.x, .y = motion.origin.y + motion.distance.y };
    }
};

/// The snap areas a container rests on, by key, or null on an axis where
/// it rests on none.
pub const Rested = struct {
    x: ?Tape.Key = null,
    y: ?Tape.Key = null,
    /// The offset it rests on them at. A container found anywhere else was
    /// moved by something that knows no snap position, such as a body that
    /// scrolls while it renders, and rests on nothing.
    offset: Point = .{},
};

/// What a window keeps of its scrolling.
pub const Store = struct {
    /// The containers that move by themselves. Empty in a window at rest.
    motions: std.ArrayList(Motion) = .empty,
    /// The properties a sheet gives, by the key of each element whose
    /// rules set one, which `noteStyled` keeps.
    styled: std.array_hash_map.Auto(Tape.Key, Styled) = .empty,
    /// How many elements `styled` holds before `noteStyled` next forgets
    /// those that are gone.
    sweep_at: u32 = 64,
    /// The area each container that snaps rests on, by the container's
    /// key, which a layout that moves the area keeps it on.
    rested: std.array_hash_map.Auto(Tape.Key, Rested) = .empty,
    /// The snap areas of the container that `snapped` last looked at.
    areas: std.ArrayList(Box) = .empty,
    /// The scroll of the fingers on the touchpad now, for its speed when
    /// they lift.
    flick: Velocity = .{},
    /// The containers that those fingers scrolled, by the keys of their
    /// views and their own, which rest free until the fingers lift.
    panned: [2]?Panned = @splat(null),
    /// When a scroll last moved something under a sheet with anchors, on the
    /// window's clock, in nanoseconds, or null where the last such scroll has
    /// ended.
    moved: ?i64 = null,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        store.motions.deinit(gpa);
        store.styled.deinit(gpa);
        store.rested.deinit(gpa);
        store.areas.deinit(gpa);
        store.* = undefined;
    }

    /// Whether a scroll that tells no more than its delta finds nothing here to
    /// read: no motion to stop and no property to follow.
    pub inline fn isPlain(store: *const Store) bool {
        return store.motions.items.len == 0 and store.styled.count() == 0;
    }
};

const Panned = struct { view_key: Tape.Key, key: Tape.Key };

/// A snap area on both axes: its box with its margin, from the corner of
/// its container's padding box with the container unscrolled.
const Box = struct {
    key: Tape.Key,
    rect: geometry.Rect,
    alignment: Alignment,
    stop: snap.Stop,

    /// Where the area aligns with the left and right edges of the snapport, and
    /// with its top and bottom.
    const Alignment = struct {
        x: snap.Align,
        y: snap.Align,

        /// `alignment` in a container of `mode` that reads right to left where
        /// `is_rtl`.
        fn of(alignment: SnapAlign, mode: style.WritingMode, is_rtl: bool) Alignment {
            const is_reversed = flows.isReversed(mode, is_rtl, .horizontal_tb);
            const x, const y = if (mode.isVertical()) .{ alignment.block, alignment.in_line } else .{ alignment.in_line, alignment.block };
            return .{ .x = if (is_reversed[0]) x.reversed() else x, .y = if (is_reversed[1]) y.reversed() else y };
        }
    };
};

/// The share of a container's height that a page key scrolls: Chromium's
/// `kMinFractionToStepWhenPaging`.
pub const page_share: f32 = 0.875;

/// The window's own timer that `endStill` runs for.
pub const timer_id: Tape.Id = .named("scroll at rest");

/// How long nothing scrolls before a scroll that tells no end, such as one of a
/// wheel or of a drag past an edge, has ended: as long as `Velocity` looks back.
const pause: i64 = Velocity.window * std.time.ns_per_ms;

/// Two offsets nearer than this are one, in logical pixels.
const epsilon: f32 = 0.01;

/// Keeps `properties`, what a sheet gives element `node` of view `index`
/// of the properties of scrolling, or forgets what it gave when they are
/// null or the initial values. The cascade calls it for each element it
/// restyles while the sheet sets one of the properties, so a sheet that
/// sets none pays nothing for it.
pub fn noteStyled(core: *Core, index: u32, node: u32, properties: ?*const Properties) Allocator.Error!void {
    const store = &core.scrolling;
    const key = core.views.items(.tape)[index].nodes.items(.key)[node];
    const found = properties orelse {
        if (store.styled.count() != 0) _ = store.styled.swapRemove(key);
        return;
    };
    if (found.isInitial()) {
        if (store.styled.count() != 0) _ = store.styled.swapRemove(key);
        return;
    }
    if (store.styled.count() >= store.sweep_at) {
        sweep(core);
        store.sweep_at = @max(64, 2 * @as(u32, @intCast(store.styled.count())));
    }
    try store.styled.put(core.gpa, key, .{ .properties = found.*, .view = index, .node = node, .renders = core.views.items(.renders)[index] });
    if (found.scroll_snap_type.axis != .none) core.after_paint.has_snaps = true;
}

/// Forgets the properties of elements that the last render of their view
/// did not declare, which `styleOf` already reads as none.
fn sweep(core: *Core) void {
    const styled = &core.scrolling.styled;
    var i = styled.count();
    while (i > 0) {
        i -= 1;
        if (!isCurrent(core, styled.values()[i])) styled.swapRemoveAt(i);
    }
    const rested = &core.scrolling.rested;
    i = rested.count();
    while (i > 0) {
        i -= 1;
        if (!styled.contains(rested.keys()[i])) rested.swapRemoveAt(i);
    }
}

/// Whether the last render of the view of `styled` declared its element.
fn isCurrent(core: *const Core, styled: Styled) bool {
    const renders = core.views.items(.renders);
    return styled.view < renders.len and styled.renders == renders[styled.view];
}

/// What a sheet gives the element whose key is `key`, or null when it
/// gives nothing.
pub fn styleOf(core: *const Core, key: Tape.Key) ?*const Properties {
    const styled = &core.scrolling.styled;
    if (styled.count() == 0) return null;
    const found = styled.getPtr(key) orelse return null;
    return if (isCurrent(core, found.*)) &found.properties else null;
}

/// Whether the container whose key is `key` ends a scroll that reached
/// its end, along each axis, as its `overscroll-behavior` says.
pub fn contains(core: *const Core, key: Tape.Key) Kept {
    const properties = styleOf(core, key) orelse return .{ .x = false, .y = false };
    return .{ .x = !properties.overscroll_behavior_x.isChained(), .y = !properties.overscroll_behavior_y.isChained() };
}

/// As `contains`, for the container that a walk of the elements under the
/// pointer reached at `at`. Out of line and cold, since `Pointer.scroll`
/// asks only for a container that a scroll found at its end.
pub noinline fn keptBy(core: *const Core, at: hit.Hit) Kept {
    @branchHint(.cold);
    const tape = &core.views.items(.tape)[at.view];
    const clip = tape.clipOf(tape.targets.items[at.target].node) orelse return .{ .x = false, .y = false };
    return contains(core, tape.clips.items[clip].key);
}

/// Whether a container moves by itself, which the next frame moves on.
pub fn isMoving(core: *const Core) bool {
    return core.scrolling.motions.items.len != 0;
}

/// Takes a scroll that tells what scrolled. One with a delta ends every
/// coast and goes where `Pointer.scroll` sends it. Fingers that lift while
/// they move leave their container coasting, a notch of a wheel takes a
/// container that snaps on to the next snap position, and any scroll that
/// ends leaves such a container on its way to one.
pub noinline fn hear(core: *Core, event: input.Event.Scroll) Allocator.Error!void {
    const store = &core.scrolling;
    const time = event.time orelse clockOf(core);
    const is_finger = event.source == .finger;
    const over = Pointer.scrolledAt(core, event.position);
    if (event.delta.x != 0 or event.delta.y != 0) {
        endCoasts(core, false);
        var chain: Chain = .{};
        try Pointer.scrollChained(core, over, event.position, event.delta, &chain);
        if (is_finger) {
            store.flick.push(time, event.delta);
            for ([_]?Container{ chain.x, chain.y }) |taken| {
                const container = taken orelse continue;
                forget(core, container);
                notePanned(core, container);
            }
        } else {
            // A wheel has notches and no end: each scroll of it rests.
            store.flick.clear();
            if (chain.x) |container| rest(core, container, .{ .x = event.delta.x, .y = if (sameContainer(chain.x, chain.y)) event.delta.y else 0 });
            if (chain.y) |container| if (!sameContainer(chain.x, chain.y)) rest(core, container, .{ .y = event.delta.y });
        }
    }
    if (!event.has_ended) return;
    var speed: Point = if (is_finger) store.flick.finish(time) else .{};
    store.flick.clear();
    if (@abs(speed.x) < Curve.min_speed) speed.x = 0;
    if (@abs(speed.y) < Curve.min_speed) speed.y = 0;
    var coasting: Chain = .{ .is_probe = true };
    if (speed.x != 0 or speed.y != 0) try Pointer.scrollChained(core, over, event.position, speed, &coasting);
    if (coasting.x) |container| coast(core, container, .{ .x = speed.x, .y = if (sameContainer(coasting.x, coasting.y)) speed.y else 0 });
    if (coasting.y) |container| if (!sameContainer(coasting.x, coasting.y)) coast(core, container, .{ .y = speed.y });
    endPan(core);
}

/// The fingers that scrolled are gone: each container they scrolled that
/// does not coast comes to rest. `hear` calls it when they lift, and the
/// window when the pointer leaves it with a scroll of fingers under way.
pub fn endPan(core: *Core) void {
    const store = &core.scrolling;
    store.flick.clear();
    for (&store.panned) |*slot| {
        const panned = slot.* orelse continue;
        slot.* = null;
        const container = locate(core, panned.view_key, panned.key, 0, 0) orelse continue;
        if (motionOf(core, panned.key) != null) continue;
        rest(core, container, .{});
    }
    noteEnd(core);
}

/// Whether a scroll of the container whose key is `key`, or of any where that is
/// null, is under way: a motion, fingers or the thumb of its bar move it, or one
/// that tells no end just moved something.
pub fn isUnderWay(core: *const Core, key: ?Tape.Key) bool {
    if (core.scrolling.moved) |at| if (nanosOf(core.now) - at < pause) return true;
    if (core.scrollbars.drag) |drag| if (key == null or drag.key == key.?) return true;
    const named = key orelse return isMoving(core) or isPanning(core);
    return motionOf(core, named) != null or isPanned(core, named);
}

/// A scroll that `Core.scrollTo` told of is over: what the sheet has stand
/// against an anchor that it moved lays out where that is now. It runs no body.
pub noinline fn noteEnd(core: *Core) void {
    core.scrolling.moved = null;
    if (core.styles) |styles| styles.noteScrollEnd(core);
}

/// A scroll under a sheet with anchors moved something now.
pub fn noteMoved(core: *Core) void {
    core.scrolling.moved = nanosOf(core.now);
}

fn nanosOf(at: Io.Timestamp) i64 {
    return @intCast(at.nanoseconds);
}

/// Has `endStill` run once the scroll that is under way may have ended.
pub fn awaitEnd(core: *Core) Allocator.Error!void {
    if (core.scrolling.moved != null) try timer.declareOwnAfter(core, timer_id, .fromNanoseconds(pause));
}

/// Ends a scroll that moved nothing for `pause`, and looks again later where one
/// did.
pub fn endStill(core: *Core) Allocator.Error!void {
    const at = core.scrolling.moved orelse return;
    const still = nanosOf(core.now) - at;
    if (still < pause) return timer.declareOwnAfter(core, timer_id, .fromNanoseconds(pause - still));
    noteEnd(core);
}

/// Whether fingers scroll a container now, which rests free until they
/// lift.
pub fn isPanning(core: *const Core) bool {
    return core.scrolling.panned[0] != null or core.scrolling.panned[1] != null;
}

fn notePanned(core: *Core, container: Container) void {
    const views = core.views.slice();
    const panned: Panned = .{ .view_key = views.items(.key)[container.view], .key = views.items(.tape)[container.view].clips.items[container.clip].key };
    for (&core.scrolling.panned) |*slot| {
        if (slot.*) |held| if (held.key == panned.key) return;
    }
    for (&core.scrolling.panned) |*slot| {
        if (slot.* == null) {
            slot.* = panned;
            return;
        }
    }
}

fn sameContainer(a: ?Container, b: ?Container) bool {
    const first = a orelse return false;
    const second = b orelse return false;
    return first.view == second.view and first.clip == second.clip;
}

/// The window's clock in milliseconds, wrapped, for a scroll whose
/// platform gave no time.
fn clockOf(core: *const Core) u32 {
    const milliseconds: u96 = @bitCast(@divFloor(core.now.nanoseconds, std.time.ns_per_ms));
    return @truncate(milliseconds);
}

/// A button went down: every coast ends where it is, and a container that
/// snaps goes on to a snap position from there.
pub fn pressed(core: *Core) void {
    endCoasts(core, true);
}

/// Ends every coast where it is. With `rests`, a container that snaps
/// then goes to a snap position, and else it waits for the scroll that
/// stopped it.
fn endCoasts(core: *Core, rests: bool) void {
    const motions = &core.scrolling.motions;
    var i = motions.items.len;
    var has_ended = false;
    defer if (has_ended) noteEnd(core);
    while (i > 0) {
        i -= 1;
        if (i >= motions.items.len) continue;
        const motion = motions.items[i];
        if (motion.kind != .coast) continue;
        _ = motions.orderedRemove(i);
        has_ended = true;
        if (!rests) continue;
        const container = locate(core, motion.view_key, motion.key, motion.view, motion.clip) orelse continue;
        rest(core, container, .{});
    }
}

/// Scrolls container `clip` of view `index` to `offset`, as far as its
/// content reaches and where it snaps, and returns the offset it rests at,
/// as it is drawn. It glides there when `behavior` or the container's
/// `scroll-behavior` asks and the person did not ask for less motion, and
/// else it is there when this returns.
pub fn to(core: *Core, index: u32, clip: u32, offset: Point, behavior: Behavior) Point {
    const store = &core.scrolling;
    const scale = core.scene.scale;
    const container: Container = .{ .view = index, .clip = clip };
    const entry = core.views.items(.tape)[index].clips.items[clip];
    if (hidden.isClosedTo(&entry, offset)) return hidden.later(core, index, clip, offset, behavior);
    if (behavior == .auto and store.styled.count() == 0) {
        if (store.motions.items.len != 0) forget(core, container);
        _ = core.scrollTo(index, clip, offset);
        noteEnd(core);
        return core.views.items(.tape)[index].clips.items[clip].placed(scale);
    }
    // A virtual list snaps among the rows it declares once it is there.
    const wanted = if (entry.list != null) entry.clamp(offset) else snapped(core, container, entry.offset, entry.clamp(offset), false);
    if (!glides(core, entry.key, behavior) or !start(core, container, .glide, .glide(farther(entry.offset, wanted)), wanted)) {
        forget(core, container);
        _ = core.scrollTo(index, clip, wanted);
        noteEnd(core);
        return core.views.items(.tape)[index].clips.items[clip].placed(scale);
    }
    return .{ .x = @round(wanted.x * scale) / scale, .y = @round(wanted.y * scale) / scale };
}

/// Whether a scroll that the program asks of the container whose key is
/// `key` glides: `behavior` or the container's `scroll-behavior` asks for
/// it, and the person did not ask for less motion.
pub fn glides(core: *const Core, key: Tape.Key, behavior: Behavior) bool {
    if (core.preferences.is_motion_reduced) return false;
    return switch (behavior) {
        .smooth => true,
        .instant => false,
        .auto => if (styleOf(core, key)) |found| found.scroll_behavior == .smooth else false,
    };
}

/// As `glides`, for a body that asks while it renders: what the sheet
/// gives the container is then what the cascade gave it after the render
/// before this one, since it runs again only once the body is done.
pub fn glidesInRender(core: *const Core, key: Tape.Key, behavior: Behavior) bool {
    if (core.preferences.is_motion_reduced) return false;
    switch (behavior) {
        .smooth => return true,
        .instant => return false,
        .auto => {
            const found = core.scrolling.styled.getPtr(key) orelse return false;
            const renders = core.views.items(.renders);
            return found.view < renders.len and found.renders +% 1 == renders[found.view] and found.properties.scroll_behavior == .smooth;
        },
    }
}

/// Starts the glide of the container `key` of view `index`, which stands
/// at `from` in the tape its body is declaring, to `offset`. The frames
/// after this one move it. A body that asks for the same offset in each
/// render keeps the glide it started.
pub fn glideFromRender(core: *Core, index: u32, key: Tape.Key, from: Point, offset: Point) void {
    const store = &core.scrolling;
    const view_key = core.views.items(.key)[index];
    if (motionOf(core, key)) |at| {
        const motion = &store.motions.items[at];
        if (motion.kind == .glide and near(motion.target(), offset)) return;
        _ = store.motions.orderedRemove(at);
    }
    if (near(from, offset)) return;
    const distance: Point = .{ .x = offset.x - from.x, .y = offset.y - from.y };
    store.motions.append(core.gpa, .{
        .view_key = view_key,
        .key = key,
        .view = index,
        .clip = 0,
        .kind = .glide,
        .curve = .glide(farther(from, offset)),
        .started = core.now,
        .origin = from,
        .distance = distance,
        .written = from,
    }) catch return;
    core.is_stale = true;
}

/// Ends the motion of `container`, which stays where it is.
pub fn forget(core: *Core, container: Container) void {
    if (core.scrolling.motions.items.len == 0) return;
    const key = core.views.items(.tape)[container.view].clips.items[container.clip].key;
    forgetKey(core, key);
}

/// Ends the motion of the container whose key is `key`.
pub fn forgetKey(core: *Core, key: Tape.Key) void {
    if (motionOf(core, key)) |at| _ = core.scrolling.motions.orderedRemove(at);
}

fn motionOf(core: *const Core, key: Tape.Key) ?usize {
    for (core.scrolling.motions.items, 0..) |motion, at| {
        if (motion.key == key) return at;
    }
    return null;
}

fn near(a: Point, b: Point) bool {
    return @abs(a.x - b.x) < epsilon and @abs(a.y - b.y) < epsilon;
}

/// The longer of the two distances from `from` to `target` along the
/// axes, which times a motion.
fn farther(from: Point, target: Point) f32 {
    return @max(@abs(target.x - from.x), @abs(target.y - from.y));
}

/// Leaves `container` coasting at `speed` logical pixels a second, toward
/// where the speed carries it or the snap position that takes that place.
fn coast(core: *Core, container: Container, speed: Point) void {
    const entry = core.views.items(.tape)[container.view].clips.items[container.clip];
    const reach: Point = .{ .x = entry.offset.x + Curve.reach(speed.x), .y = entry.offset.y + Curve.reach(speed.y) };
    // A snap position lies where the container can scroll. A free coast
    // runs on toward where the speed carries it, and stops at the end. A
    // virtual list declares only the rows near where it is, so it coasts
    // free and snaps among the rows it declares once it rests.
    const target = if (entry.list != null) reach else snapped(core, container, entry.offset, reach, false);
    if (!start(core, container, .coast, .coast(farther(entry.offset, target)), target)) rest(core, container, .{});
}

/// Leaves `container`, which a scroll just left where it is, on its way
/// to a snap position, if it snaps. `delta` is the scroll, for one with a
/// direction such as a wheel's, and zero for any other.
fn rest(core: *Core, container: Container, delta: Point) void {
    const entry = core.views.items(.tape)[container.view].clips.items[container.clip];
    const properties = styleOf(core, entry.key);
    if (properties == null or properties.?.scroll_snap_type.axis == .none) {
        forget(core, container);
        return;
    }
    const is_directional = delta.x != 0 or delta.y != 0;
    // A notch that comes while the container still goes to the position
    // of the notch before starts from that position, so that each notch
    // moves it one position on.
    var from: Point = .{ .x = entry.offset.x - delta.x, .y = entry.offset.y - delta.y };
    if (is_directional) if (motionOf(core, entry.key)) |at| {
        const motion = &core.scrolling.motions.items[at];
        if (motion.kind == .settle) {
            const target = motion.target();
            if ((target.x - from.x) * delta.x > 0) from.x = target.x;
            if ((target.y - from.y) * delta.y > 0) from.y = target.y;
        }
    };
    const meant: Point = if (is_directional) .{ .x = from.x + delta.x, .y = from.y + delta.y } else entry.offset;
    const target = snapped(core, container, from, entry.clamp(meant), is_directional);
    if (core.preferences.is_motion_reduced or !start(core, container, .settle, .glide(farther(entry.offset, target)), target)) {
        forget(core, container);
        _ = core.scrollTo(container.view, container.clip, target);
    }
}

/// Starts the motion of `container` from where it is to `target`, in
/// place of the one it had, and returns whether it moves: a container
/// already there starts nothing, and neither does one whose motion found
/// no memory.
fn start(core: *Core, container: Container, kind: Motion.Kind, curve: Curve, target: Point) bool {
    const store = &core.scrolling;
    const views = core.views.slice();
    const entry = views.items(.tape)[container.view].clips.items[container.clip];
    forgetKey(core, entry.key);
    if (near(entry.offset, target)) return false;
    store.motions.append(core.gpa, .{
        .view_key = views.items(.key)[container.view],
        .key = entry.key,
        .view = container.view,
        .clip = container.clip,
        .kind = kind,
        .curve = curve,
        .started = core.now,
        .origin = entry.offset,
        .distance = .{ .x = target.x - entry.offset.x, .y = target.y - entry.offset.y },
        .written = entry.offset,
    }) catch return false;
    // The next frame takes the first step.
    core.is_stale = true;
    return true;
}

/// The container that `view_key` and `key` name, looked for first at
/// `view` and `clip`, or null when a render left it out.
pub fn locate(core: *const Core, view_key: Tape.Key, key: Tape.Key, view: u32, clip: u32) ?Container {
    const views = core.views.slice();
    const index = if (view < views.len and views.items(.key)[view] == view_key and core.by_key.get(view_key) == view) view else core.by_key.get(view_key) orelse return null;
    const tape = &views.items(.tape)[index];
    const clips = tape.clips.items;
    if (clip < clips.len and clips[clip].key == key) return .{ .view = index, .clip = clip };
    return .{ .view = index, .clip = tape.clipByKey(key) orelse return null };
}

/// Puts each container that moves by itself where its curve has it on the
/// window's clock, and ends the motions that rest. While any moves, each
/// call marks the scene, so the window draws a frame and asks for the next
/// one. `Window.runFrameTimers` calls it while a motion is under way.
pub noinline fn step(core: *Core) void {
    const motions = &core.scrolling.motions;
    var i = motions.items.len;
    var has_ended = false;
    while (i > 0) {
        i -= 1;
        const motion = &motions.items[i];
        const container = locate(core, motion.view_key, motion.key, motion.view, motion.clip) orelse {
            _ = motions.orderedRemove(i);
            continue;
        };
        motion.view = container.view;
        motion.clip = container.clip;
        const clip = &core.views.items(.tape)[container.view].clips.items[container.clip];
        // Something that told nothing moved the content: a wheel whose
        // platform names no source, a drag of the scrollbar, a body. The
        // motion ends where that left the container, which then rests.
        if (!near(clip.offset, motion.written)) {
            _ = motions.orderedRemove(i);
            has_ended = true;
            if (core.scrolling.styled.count() != 0) rest(core, container, .{});
            continue;
        }
        const progress = motion.curve.progress(motion.started.durationTo(core.now));
        const wanted: Point = .{
            .x = motion.origin.x + (motion.distance.x * progress),
            .y = motion.origin.y + (motion.distance.y * progress),
        };
        _ = core.scrollTo(container.view, container.clip, wanted);
        const reached = clip.offset;
        // A container that could not go where the curve has it is at its
        // end, and stops there.
        if (reached.x != wanted.x) {
            motion.origin.x = reached.x;
            motion.distance.x = 0;
        }
        if (reached.y != wanted.y) {
            motion.origin.y = reached.y;
            motion.distance.y = 0;
        }
        motion.written = reached;
        if (progress < 1 and (motion.distance.x != 0 or motion.distance.y != 0)) continue;
        _ = motions.orderedRemove(i);
        has_ended = true;
        // A glide that a body asked for while it rendered knew no snap
        // position, and a coast may have stopped at an end.
        if (core.scrolling.styled.count() != 0) rest(core, container, .{});
    }
    if (has_ended) noteEnd(core);
    core.is_stale = true;
}

/// Tells the motion of the container whose key is `key` that its content
/// moved by `by` under it and shows where it showed, as a list does that
/// keeps the row at its top in place while the rows over it are measured.
/// The motion goes on from there, and a container that rests on a snap area
/// rests on it still.
pub fn shift(core: *Core, key: Tape.Key, by: Point) void {
    if (core.scrolling.rested.getPtr(key)) |rested| {
        rested.offset.x += by.x;
        rested.offset.y += by.y;
    }
    const motion = &core.scrolling.motions.items[motionOf(core, key) orelse return];
    motion.origin.x += by.x;
    motion.origin.y += by.y;
    motion.written.x += by.x;
    motion.written.y += by.y;
}

/// Where `container` rests after a scroll from `from` that means to leave
/// it at `meant`: `meant` itself, or the snap position that takes its
/// place along each axis the container snaps on, which the container
/// then rests on until another scroll. `is_directional` says that the
/// scroll must go on past `from`, as a notch of a wheel or a key does.
fn snapped(core: *Core, container: Container, from: Point, meant: Point, is_directional: bool) Point {
    const store = &core.scrolling;
    const tape = &core.views.items(.tape)[container.view];
    const clip = tape.clips.items[container.clip];
    const properties = styleOf(core, clip.key) orelse return meant;
    const snap_type = properties.scroll_snap_type;
    if (snap_type.axis == .none) return meant;
    const snaps = snap_type.axesIn(tape.modeOf(clip.node));
    gather(core, container) catch return meant;
    const limit = clip.limit();
    var result = meant;
    var rested: Rested = .{};
    if (snaps.x and limit.x > 0) {
        const port: snap.Port = .{
            .length = clip.rect.w,
            .padding_start = resolve(properties.scroll_padding_left, clip.rect.w),
            .padding_end = resolve(properties.scroll_padding_right, clip.rect.w),
            .limit = limit.x,
        };
        const found = chooseAlong(store.areas.items, .x, port, snap_type.strictness, .{ .from = from.x, .to = meant.x, .is_directional = is_directional });
        result.x = found.offset;
        if (found.area) |area| rested.x = store.areas.items[area].key;
    }
    if (snaps.y and limit.y > 0) {
        const port: snap.Port = .{
            .length = clip.rect.h,
            .padding_start = resolve(properties.scroll_padding_top, clip.rect.h),
            .padding_end = resolve(properties.scroll_padding_bottom, clip.rect.h),
            .limit = limit.y,
        };
        const found = chooseAlong(store.areas.items, .y, port, snap_type.strictness, .{ .from = from.y, .to = meant.y, .is_directional = is_directional });
        result.y = found.offset;
        if (found.area) |area| rested.y = store.areas.items[area].key;
    }
    // A container that rests on no area is still known to rest there, so
    // that `resnap` can tell when something moves it.
    rested.offset = result;
    store.rested.put(core.gpa, clip.key, rested) catch {};
    return result;
}

const AxisName = enum { x, y };

/// `snap.choose` over the boxes along one axis. It looks at each box once,
/// with no list of its own, as `snap.choose` does over its areas.
fn chooseAlong(boxes: []const Box, comptime axis: AxisName, port: snap.Port, strictness: snap.Strictness, scroll: snap.Scroll) snap.Rest {
    var chooser: snap.Chooser = .init(port, strictness, scroll);
    for (boxes, 0..) |box, index| {
        chooser.add(@intCast(index), switch (axis) {
            .x => .{ .start = box.rect.x, .end = box.rect.x + box.rect.w, .alignment = box.alignment.x, .stop = box.stop },
            .y => .{ .start = box.rect.y, .end = box.rect.y + box.rect.h, .alignment = box.alignment.y, .stop = box.stop },
        });
    }
    return chooser.finish();
}

/// A length of `scroll-padding` in logical pixels, for a container
/// `length` long along the side's axis.
pub fn resolve(padding: style.Mixed(style.Length), along: f32) f32 {
    if (padding.calculation) |calculation| return @max(calculation.resolve(along, 0), 0);
    return switch (padding.length) {
        .fixed => |pixels| @max(pixels, 0),
        .percent => |share| @max(share * along + padding.offset, 0),
        else => 0,
    };
}

/// Fills `areas` with the snap areas of `container`: the elements a sheet
/// gives a `scroll-snap-align` whose nearest scroll container it is, in
/// its own view or in a view mounted inside it.
fn gather(core: *Core, container: Container) Allocator.Error!void {
    const store = &core.scrolling;
    store.areas.clearRetainingCapacity();
    const views = core.views.slice();
    const own = &views.items(.tape)[container.view];
    const mode = own.modeOf(own.clips.items[container.clip].node);
    const is_rtl = own.isRightToLeft(own.clips.items[container.clip].node);
    for (store.styled.keys(), store.styled.values()) |key, styled| {
        const alignment = styled.properties.scroll_snap_align;
        if (alignment.in_line == .none and alignment.block == .none) continue;
        if (!isCurrent(core, styled)) continue;
        const tape = &views.items(.tape)[styled.view];
        if (styled.node >= tape.nodes.len or tape.nodes.items(.key)[styled.node] != key) continue;
        var rect = boxIn(core, styled.view, styled.node, container) orelse continue;
        const properties = &styled.properties;
        rect.x -= properties.scroll_margin_left;
        rect.y -= properties.scroll_margin_top;
        rect.w += properties.scroll_margin_left + properties.scroll_margin_right;
        rect.h += properties.scroll_margin_top + properties.scroll_margin_bottom;
        try store.areas.append(core.gpa, .{ .key = key, .rect = rect, .alignment = .of(alignment, mode, is_rtl), .stop = properties.scroll_snap_stop });
    }
}

/// The box of element `node` of view `index` from the corner of the
/// padding box of `container`, with the container unscrolled, when that
/// is the nearest scroll container around the element. Null when another
/// is, or none.
fn boxIn(core: *const Core, index: u32, node: u32, container: Container) ?geometry.Rect {
    const views = core.views.slice();
    var view = index;
    var at = node;
    var rect = views.items(.tape)[view].nodes.items(.rect)[at];
    while (true) {
        const tape = &views.items(.tape)[view];
        var clip = tape.clipAround(at);
        while (clip != Tape.Clip.none) : (clip = tape.clips.items[clip].parent) {
            const entry = tape.clips.items[clip];
            if (entry.scroll == .none) continue;
            if (view != container.view or clip != container.clip) return null;
            return .{ .x = rect.x - entry.rect.x, .y = rect.y - entry.rect.y, .w = rect.w, .h = rect.h };
        }
        if (view == Core.root) return null;
        // A view is laid out in the content box of its slot.
        const parent = views.items(.parent)[view];
        const slot = views.items(.slot)[view];
        const nodes = views.items(.tape)[parent].nodes.slice();
        const padding = nodes.items(.layout)[slot].padding;
        rect.x += nodes.items(.rect)[slot].x + padding.left;
        rect.y += nodes.items(.rect)[slot].y + padding.top;
        view = parent;
        at = slot;
    }
}

/// Looks after each container that snaps and stands still. One that a
/// layout may have moved the areas of, as `was_laid_out` says, goes back
/// at once on the area it rested on, or, when it rests on none, on the
/// position that a scroll to where it stands would rest on
/// (css-scroll-snap-1 §6.2). One that something moved without telling,
/// such as a wheel whose platform names no source, goes on to the next
/// position that way, as after a notch of a wheel. `Window` calls it after
/// each frame while a sheet makes a container snap. It runs no body.
pub noinline fn resnap(core: *Core, was_laid_out: bool) void {
    const store = &core.scrolling;
    // A drag of a scrollbar or of an element near an edge moves a
    // container freely until it ends, as fingers do.
    if (core.scrollbars.drag != null or core.pointer.held != null) return;
    var has_snaps = false;
    var i: usize = 0;
    while (i < store.styled.count()) : (i += 1) {
        const key = store.styled.keys()[i];
        const styled = store.styled.values()[i];
        const snap_type = styled.properties.scroll_snap_type;
        if (snap_type.axis == .none or !isCurrent(core, styled)) continue;
        has_snaps = true;
        const tape = &core.views.items(.tape)[styled.view];
        if (styled.node >= tape.nodes.len or tape.nodes.items(.key)[styled.node] != key) continue;
        const container: Container = .{ .view = styled.view, .clip = tape.clipOf(styled.node) orelse continue };
        if (motionOf(core, key) != null or isPanned(core, key)) continue;
        const clip = tape.clips.items[container.clip];
        const known = store.rested.get(key);
        const before = if (known) |rested| (if (near(rested.offset, clip.offset)) rested else null) else null;
        if (!was_laid_out) {
            // It stands where it came to rest, or it moved untold.
            if (before != null) continue;
            const from = if (known) |rested| rested.offset else clip.offset;
            rest(core, container, .{ .x = clip.offset.x - from.x, .y = clip.offset.y - from.y });
            continue;
        }
        var target = snapped(core, container, clip.offset, clip.offset, false);
        if (before) |rested| {
            // The areas are gathered: the one it rested on says where.
            const at = positionsOf(core, container, &styled.properties, rested);
            var now = store.rested.get(key) orelse Rested{};
            if (at.x) |x| {
                target.x = x;
                now.x = rested.x;
            }
            if (at.y) |y| {
                target.y = y;
                now.y = rested.y;
            }
            now.offset = target;
            store.rested.put(core.gpa, key, now) catch {};
        }
        if (!near(target, clip.offset) and core.scrollTo(container.view, container.clip, target)) core.after_paint.has_moved = true;
    }
    if (!has_snaps) core.after_paint.has_snaps = false;
}

fn isPanned(core: *const Core, key: Tape.Key) bool {
    for (core.scrolling.panned) |slot| {
        if (slot) |panned| if (panned.key == key) return true;
    }
    return false;
}

/// The snap positions of the areas `rested` names among those `gather`
/// last found for `container`, or null on an axis whose area is gone.
fn positionsOf(core: *const Core, container: Container, properties: *const Properties, rested: Rested) struct { x: ?f32, y: ?f32 } {
    const clip = core.views.items(.tape)[container.view].clips.items[container.clip];
    const limit = clip.limit();
    var x: ?f32 = null;
    var y: ?f32 = null;
    for (core.scrolling.areas.items) |box| {
        if (rested.x == box.key) x = (snap.Area{ .start = box.rect.x, .end = box.rect.x + box.rect.w, .alignment = box.alignment.x }).position(.{
            .length = clip.rect.w,
            .padding_start = resolve(properties.scroll_padding_left, clip.rect.w),
            .padding_end = resolve(properties.scroll_padding_right, clip.rect.w),
            .limit = limit.x,
        });
        if (rested.y == box.key) y = (snap.Area{ .start = box.rect.y, .end = box.rect.y + box.rect.h, .alignment = box.alignment.y }).position(.{
            .length = clip.rect.h,
            .padding_start = resolve(properties.scroll_padding_top, clip.rect.h),
            .padding_end = resolve(properties.scroll_padding_bottom, clip.rect.h),
            .limit = limit.y,
        });
    }
    return .{ .x = x, .y = y };
}

/// Where a page key scrolls.
pub const Page = enum { up, down };

/// Scrolls by a page the innermost container that scrolls up and down
/// around `around`, an element of view `index`, and can still move that
/// way, and returns whether one did. It glides where the container's
/// `scroll-behavior` is `smooth`.
pub fn page(core: *Core, index: u32, around: u32, direction: Page) bool {
    const views = core.views.slice();
    var view = index;
    var node = around;
    while (true) {
        const tape = &views.items(.tape)[view];
        var clip: u32 = tape.clipOf(node) orelse tape.clipAround(node);
        while (clip != Tape.Clip.none) : (clip = tape.clips.items[clip].parent) {
            const entry = tape.clips.items[clip];
            // One of `overflow: hidden` that snaps scrolls for no person.
            if (!tape.nodes.items(.layout)[entry.node].scroll.isVertical()) continue;
            const limit = entry.limit().y;
            // A container that glides somewhere pages on from there, and
            // one that coasts from where it is.
            const from = from: {
                const motion = core.scrolling.motions.items[motionOf(core, entry.key) orelse break :from entry.offset.y];
                break :from if (motion.kind == .coast) entry.offset.y else motion.target().y;
            };
            const step_by = entry.rect.h * page_share;
            const wanted = std.math.clamp(if (direction == .down) from + step_by else from - step_by, 0, limit);
            if (@abs(wanted - from) < epsilon) continue;
            _ = to(core, view, clip, .{ .x = entry.offset.x, .y = wanted }, .auto);
            return true;
        }
        if (view == Core.root) return false;
        node = views.items(.slot)[view];
        view = views.items(.parent)[view];
    }
}

/// Scrolls by a page the container around the focused element, or else
/// the one under the pointer, or else the first of the window's root view
/// that can move, as `page` does, and returns whether one did.
pub fn pageFocused(core: *Core, direction: Page) bool {
    const views = core.views.slice();
    if (core.focused) |ref| if (Pointer.locate(core, ref)) |at| {
        if (page(core, at.view, views.items(.tape)[at.view].targets.items[at.target].node, direction)) return true;
    };
    if (core.pointer.position) |position| if (hit.find(core, position, .{ .scrolls = true })) |at| {
        if (page(core, at.view, views.items(.tape)[at.view].targets.items[at.target].node, direction)) return true;
    };
    for (views.items(.tape)[Core.root].clips.items) |clip| {
        if (clip.scroll.isVertical() and page(core, Core.root, clip.node, direction)) return true;
    }
    return false;
}

test {
    _ = Curve;
    _ = snap;
    _ = Velocity;
    _ = @import("scroll/test.zig");
    _ = @import("scroll/hidden_test.zig");
    _ = @import("scroll/sides_test.zig");
}
