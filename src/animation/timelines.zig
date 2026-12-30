//! Timelines of progress, which an animation follows in place of the clock:
//! how far the pointer is across an element's box (pointer-animations-1), how
//! far a scroll container is scrolled, and how far an element has come through
//! one (scroll-animations-1). An animation on a timeline is held where that
//! stands, as a paused one is, so it asks for no frame. `sample` reads the
//! timelines before a frame, and `place` after a layout.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../animation.zig");
const geometry = @import("../geometry.zig");
const element_rect = @import("../element_rect.zig");
const inherit = @import("../inherit.zig");
const motion = @import("../motion.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const scrollable_overflow = @import("../scene/scrollable_overflow.zig");
const scroll = @import("../scroll.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const tree = @import("../css/tree.zig");
const Core = @import("../Window.zig");
const ranges = @import("timeline_ranges.zig");
const placed_keyframes = @import("placed_keyframes.zig");
const Point = geometry.Point;

pub const Range = ranges.Range;
pub const RangeName = ranges.Name;
pub const RangePoint = ranges.Point;
pub const Length = ranges.Length;
pub const Units = ranges.Units;
pub const Inset = ranges.Inset;
pub const Placement = placed_keyframes.Placement;

/// What an animation follows: CSS's `animation-timeline`, but for `auto`,
/// which is the clock.
pub const Attachment = struct {
    timeline: Timeline,
    range: Range = .{},
    /// Whether `animation-duration` is `auto`, so that the iterations fill the
    /// timeline and no delay comes before them. Otherwise the duration and
    /// the delay keep their share of the timeline (web-animations-2 §2.3).
    is_duration_auto: bool = true,
};

pub const Timeline = union(enum) {
    /// No timeline, so that the animation gives no value: `none`.
    none,
    /// The pointer over the box of an element: `pointer()`.
    pointer: Pointer,
    /// How far a scroll container is scrolled: `scroll()`.
    scroll: Scroll,
    /// The element through the scroll container around it: `view()`.
    view: View,
    /// The timeline that an element gives this name.
    named: Name,
};

/// The arguments of `pointer()`, at their defaults (pointer-animations-1
/// §2.3.1).
pub const Pointer = struct {
    source: Source = .self,
    axis: Axis = .@"inline",
};

/// The arguments of `scroll()`, at their defaults (scroll-animations-1 §2.2.1).
pub const Scroll = struct {
    scroller: Source = .nearest,
    axis: Axis = .block,
};

/// The arguments of `view()`, at their defaults (scroll-animations-1 §3.3.1).
pub const View = struct {
    axis: Axis = .block,
    inset: Inset = .{},
};

/// Whose box or scroll a timeline measures: the element's own, that of the
/// nearest element around it that has one, or that of the root.
pub const Source = enum(u2) { self, nearest, root };

/// The axis a timeline measures along. zui lays out horizontal text alone,
/// where `inline` is `x` and `block` is `y`.
pub const Axis = enum(u2) {
    block,
    @"inline",
    x,
    y,

    pub fn isHorizontal(axis: Axis) bool {
        return axis == .x or axis == .@"inline";
    }

    /// Whether an element whose clip is `clip` is a scroll container along the
    /// axis, as one with hidden overflow is.
    fn isScrolledBy(axis: Axis, clip: *const Tape.Clip) bool {
        const edge = clip.edge;
        return if (axis.isHorizontal()) !edge.is_open_across and !edge.is_fixed_across else !edge.is_open_down and !edge.is_fixed_down;
    }
};

/// The name of a timeline, `--card`, as a hash of it.
pub const Name = enum(u64) {
    _,

    /// The name `name`, written with its two dashes.
    pub fn named(comptime name: []const u8) Name {
        return comptime fromName(name);
    }

    pub fn fromName(name: []const u8) Name {
        return @fromBackingInt(std.hash.Wyhash.hash(0, name));
    }
};

/// A timeline that an element gives a name (scroll-animations-1 §4.2).
pub const Definition = struct {
    name: Name,
    /// What it is seen from the element, where the source of a pointer or a
    /// scroll is `self`.
    timeline: Timeline,
};

/// What an element says of the names of timelines.
pub const Names = struct {
    /// The timelines it names. The first of a name is the one it names.
    definitions: []const Definition = &.{},
    scope: Scope = .none,

    fn find(names: *const Names, name: Name) ?*const Definition {
        for (names.definitions) |*definition| {
            if (definition.name == name) return definition;
        }
        return null;
    }
};

/// The names that an element scopes, CSS's `timeline-scope`: a timeline of one
/// inside the element is found only from inside it, and one outside it never
/// from there (scroll-animations-1 §4.2).
pub const Scope = union(enum) {
    none,
    all,
    names: []const Name,

    fn holds(scope: Scope, name: Name) bool {
        return switch (scope) {
            .none => false,
            .all => true,
            .names => |names| std.mem.findScalar(Name, names, name) != null,
        };
    }
};

/// What a window keeps of its timelines.
pub const Store = struct {
    /// The elements that name a timeline or scope a name, by key.
    named: std.array_hash_map.Auto(Tape.Key, Named) = .empty,
    /// How many elements `named` holds before `noteNamed` next forgets those
    /// that are gone.
    sweep_at: u32 = 64,
    /// Where the pointer was when an animation last read it, which stands
    /// while the pointer is outside the window.
    pointer: ?Point = null,
    /// The scroll container that `place` last measured since the layout.
    measured: ?scroll.Container = null,
    /// The keyframes that a layout put where the ranges they name are.
    placed: placed_keyframes.Store = .empty,
    /// How each animation on a timeline follows it.
    followers: std.heap.MemoryPool(Follower) = .empty,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        store.named.deinit(gpa);
        store.placed.deinit(gpa);
        store.followers.deinit(gpa);
        store.* = undefined;
    }
};

/// An element that names a timeline or scopes a name.
const Named = struct {
    /// They live as long as the sheet.
    names: *const Names,
    view: u32,
    node: u32,
    /// The view's `renders` when the cascade last styled the element.
    renders: u32,

    /// Whether the last render of its view declared the element, which has
    /// `key`.
    fn isCurrent(named: Named, core: *const Core, key: Tape.Key) bool {
        const views = core.views.slice();
        if (named.view >= views.len or named.renders != views.items(.renders)[named.view]) return false;
        const keys = views.items(.tape)[named.view].nodes.items(.key);
        return named.node < keys.len and keys[named.node] == key;
    }
};

/// How an animation follows its timeline.
pub const Follower = struct {
    attachment: Attachment,
    /// The fill the animation declares, which it has while the timeline is
    /// active.
    fill: motion.css.Fill,
    /// Whether the animation is paused, so that it stays where it is.
    is_paused: bool,
    /// What the last layout found, or null for a timeline that measures
    /// nothing.
    measured: ?Measured = null,
    /// The part of the timeline that the animation runs over there.
    extent: ranges.Extent = undefined,
    /// How far the timeline is through the range of the animation, from 0 at
    /// its start to 1 at its end and past them outside it, or null while it is
    /// inactive.
    progress: ?f64 = null,
    /// Whether the timeline moved the animation since its last step.
    has_moved: bool = false,
};

/// What a timeline measures.
const Measured = union(enum) {
    /// The pointer across a box.
    box: Box,
    /// The offset of a scroll container.
    port: Port,
    /// The window, which nothing scrolls.
    window,
};

/// The box of an element, and the axis along it.
const Box = struct {
    view: u32,
    view_key: Tape.Key,
    key: Tape.Key,
    /// Where the element was last found in its view's tape.
    node: u32,
    axis: Axis,

    fn of(core: *const Core, element: tree.Element, axis: Axis) Box {
        return .{
            .view = element.view,
            .view_key = core.views.items(.key)[element.view],
            .key = keyOf(core, element),
            .node = element.node,
            .axis = axis,
        };
    }

    /// The start and the length of the padding box along the axis, or null for
    /// an element that is gone or has no length. No transform moves the box
    /// (pointer-animations-1 §2.1).
    fn along(box: *Box, core: *const Core) ?struct { f32, f32 } {
        const keys = core.views.items(.key);
        if (box.view >= keys.len or keys[box.view] != box.view_key) return null;
        const border_box = element_rect.placedRect(core, box.view, box.key, &box.node) orelse return null;
        const tape = &core.views.items(.tape)[box.view];
        const styles: style.BorderStyles = if (tape.decorOf(box.node)) |at| tape.decors.items[at].effect.border_styles else .solid;
        const widths = scene.borderWidthsOf(tape.nodes.items(.paint)[box.node].border_widths, styles);
        const start, const length = if (box.axis.isHorizontal())
            .{ border_box.x + widths.left, border_box.w - widths.left - widths.right }
        else
            .{ border_box.y + widths.top, border_box.h - widths.top - widths.bottom };
        return if (length > 0) .{ start, length } else null;
    }

    /// How far `point` is from the start side of the padding box in the
    /// element's own direction.
    fn offsetOf(box: *Box, core: *const Core, point: Point) ?f64 {
        const start, const length = box.along(core) orelse return null;
        const is_horizontal = box.axis.isHorizontal();
        const from_edge = @as(f64, if (is_horizontal) point.x else point.y) - start;
        const is_reversed = is_horizontal and core.views.items(.tape)[box.view].isRightToLeft(box.node);
        return if (is_reversed) length - from_edge else from_edge;
    }
};

/// A scroll container, and the axis along it.
const Port = struct {
    view_key: Tape.Key,
    key: Tape.Key,
    /// Where it was last found.
    at: scroll.Container,
    is_horizontal: bool,
    /// The largest offset, from which the timeline is measured back, or null
    /// for a timeline that starts where zui's offset is zero.
    back_from: ?f64,

    /// How far the container is scrolled from the start of its timeline, or
    /// null for one that is gone.
    fn offsetOf(port: *Port, core: *const Core) ?f64 {
        port.at = scroll.locate(core, port.view_key, port.key, port.at.view, port.at.clip) orelse return null;
        const clip = &core.views.items(.tape)[port.at.view].clips.items[port.at.clip];
        const offset = clip.clamp(clip.offset);
        const along: f64 = if (port.is_horizontal) offset.x else offset.y;
        return if (port.back_from) |limit| limit - along else along;
    }
};

fn keyOf(core: *const Core, element: tree.Element) Tape.Key {
    return core.views.items(.tape)[element.view].nodes.items(.key)[element.node];
}

/// How long an animation runs on its timeline, on the clock that
/// `motion.css.sample` reads: so long that a nanosecond is no step that shows.
const run_seconds = 1e6;

/// The timing `declared` with its delay and its iterations together as long
/// as its timeline (web-animations-2 §2.3). Iterations without end, and those
/// that take no time, are over at once.
pub fn timingOf(declared: motion.css.Iterations, attachment: *const Attachment) motion.css.Iterations {
    var timing = declared;
    timing.duration = .zero;
    timing.delay = .zero;
    if (std.math.isInf(declared.count)) {
        timing.count = 1;
        return timing;
    }
    if (attachment.is_duration_auto) {
        if (declared.count > 0) timing.duration = secondsToDuration(run_seconds / @as(f64, declared.count));
        return timing;
    }
    const duration: f64 = @floatFromInt(declared.duration.nanoseconds);
    const delay: f64 = @floatFromInt(declared.delay.nanoseconds);
    const total = delay + duration * declared.count;
    if (total <= 0) return timing;
    timing.duration = secondsToDuration(duration / total * run_seconds);
    timing.delay = secondsToDuration(delay / total * run_seconds);
    return timing;
}

fn secondsOf(duration: std.Io.Duration) f64 {
    return @as(f64, @floatFromInt(duration.nanoseconds)) / std.time.ns_per_s;
}

fn secondsToDuration(seconds: f64) std.Io.Duration {
    return .fromNanoseconds(std.math.lossyCast(i96, @round(seconds * std.time.ns_per_s)));
}

/// What `follow` changed of an animation.
pub const Followed = enum {
    nothing,
    /// It shows another value where its timeline stands.
    timing,
    /// It follows another timeline, or its own again after a pause, which
    /// the next layout places.
    timeline,
};

/// Has `keyframed`, whose element declares it with `declared` and
/// `play_state`, follow the timeline of `attachment`, from where it stands
/// when it follows it already.
pub fn follow(store: *Store, gpa: Allocator, keyframed: *animation.Keyframed, declared: motion.css.Iterations, play_state: style.Animation.PlayState, attachment: *const Attachment) Allocator.Error!Followed {
    const is_same = if (keyframed.timeline) |found| std.meta.eql(found.attachment, attachment.*) else false;
    const was = keyframed.timing;
    const follower = keyframed.timeline orelse try store.followers.create(gpa);
    if (!is_same) follower.* = .{ .attachment = attachment.*, .fill = undefined, .is_paused = false };
    const runs_on = follower.is_paused and play_state == .running;
    follower.fill = declared.fill;
    follower.is_paused = play_state == .paused;
    keyframed.timeline = follower;
    keyframed.timing = timingOf(declared, attachment);
    _ = hold(&keyframed.timing, &keyframed.paused, follower.fill, follower.progress);
    if (!is_same or runs_on) return .timeline;
    return if (std.meta.eql(was, keyframed.timing)) .nothing else .timing;
}

/// Has `keyframed` follow no timeline any more.
pub fn leave(store: *Store, keyframed: *animation.Keyframed) void {
    const follower = keyframed.timeline orelse return;
    store.followers.destroy(follower);
    keyframed.timeline = null;
}

/// Holds an animation that declares the fill `fill` where its timeline is at
/// `progress`: writes to `paused` how far it has run there, on the `timing`
/// that `timingOf` made. Returns whether it shows another value there than
/// where it was, or came to another phase.
pub fn hold(timing: *motion.css.Iterations, paused: *?std.Io.Duration, fill: motion.css.Fill, progress: ?f64) bool {
    const was_timing = timing.*;
    const was = paused.*;
    // Before its start with no fill, an animation gives no value.
    timing.fill = if (progress == null) .none else fill;
    const elapsed: std.Io.Duration = if (progress) |at| secondsToDuration(at * run_seconds) else .fromNanoseconds(-1);
    paused.* = elapsed;
    const before = was orelse return true;
    return was_timing.phaseOf(before) != timing.phaseOf(elapsed) or
        !std.meta.eql(motion.css.sample(was_timing, before), motion.css.sample(timing.*, elapsed));
}

/// Has the animation `key`, which `follow` gave its timeline, run through the
/// keyframes it declares where the last layout put them. Returns whether they
/// wait for the next one, and until then the animation gives no value.
pub fn awaitsPlaces(store: *const Store, key: animation.Key, keyframed: *animation.Keyframed) bool {
    if (!placed_keyframes.isRanged(keyframed.keyframes)) return false;
    if (store.placed.keyframesOf(key, keyframed.keyframes)) |keyframes| {
        keyframed.runThrough(keyframes);
        return false;
    }
    const follower = keyframed.timeline.?;
    follower.progress = null;
    _ = hold(&keyframed.timing, &keyframed.paused, follower.fill, null);
    return true;
}

/// Reads the timeline of `keyframed` before a frame. The step that follows
/// shows the animation where that moved it.
pub fn sample(core: *Core, keyframed: *animation.Keyframed) void {
    if (read(core, keyframed)) keyframed.timeline.?.has_moved = true;
}

/// Finds what the timeline of `keyframed` measures, the animation `key` of an
/// element that a layout just placed, and reads the timeline. Returns whether
/// it moved the animation or its keyframes.
pub fn place(core: *Core, key: animation.Key, keyframed: *animation.Keyframed) Allocator.Error!bool {
    const follower = keyframed.timeline.?;
    const target: tree.Element = .{ .view = keyframed.view, .node = keyframed.node };
    const found = switch (follower.attachment.timeline) {
        .named => |name| named: {
            const source, const definition = find(core, target, name) orelse break :named null;
            break :named measure(core, source, &definition.timeline);
        },
        else => measure(core, target, &follower.attachment.timeline),
    };
    follower.measured = null;
    var is_placed = false;
    if (found) |*pair| {
        const measured, const spans = pair.*;
        follower.measured = measured;
        follower.extent = .of(&follower.attachment.range, .{ .core = core, .element = target }, &spans);
        is_placed = try core.scene.animations.timelines.placed.place(core.gpa, key, keyframed, &spans, &follower.extent, secondsOf(keyframed.timing.delay) / run_seconds);
    }
    return read(core, keyframed) or is_placed;
}

fn read(core: *Core, keyframed: *animation.Keyframed) bool {
    const follower = keyframed.timeline.?;
    const at: ?f64 = if (follower.measured) |*measured| switch (measured.*) {
        .box => |*box| across: {
            const store = &core.scene.animations.timelines;
            if (core.pointer.position) |point| {
                store.pointer = point;
            } else if (follower.progress != null) return false;
            break :across box.offsetOf(core, store.pointer orelse break :across null);
        },
        .port => |*port| port.offsetOf(core),
        .window => 0,
    } else null;
    const progress = if (at) |along| follower.extent.progressAt(along) else null;
    if (follower.is_paused and follower.progress != null) return false;
    if (std.meta.eql(progress, follower.progress)) return false;
    follower.progress = progress;
    return hold(&keyframed.timing, &keyframed.paused, follower.fill, progress);
}

/// What `timeline` measures as seen from `source`, and where its ranges are,
/// or null while it is inactive.
fn measure(core: *Core, source: tree.Element, timeline: *const Timeline) ?struct { Measured, ranges.Spans } {
    switch (timeline.*) {
        .none, .named => return null,
        .pointer => |pointer| {
            var box: Box = .of(core, switch (pointer.source) {
                .self => source,
                .nearest => parentWithBox(core, source) orelse return null,
                .root => rootOf(core),
            }, pointer.axis);
            _, const length = box.along(core) orelse return null;
            return .{ .{ .box = box }, .{ .whole = .{ .start = 0, .end = length }, .limit = length, .named = .pointer } };
        },
        .scroll => |scrolled| {
            const container = containerOf(core, source, scrolled.scroller, scrolled.axis) orelse return null;
            const limit = limitOf(core, container, scrolled.axis);
            if (limit <= 0) return null;
            return .{ .{ .port = portOf(core, container, scrolled.axis, limit) }, .{ .whole = .{ .start = 0, .end = limit }, .limit = limit, .named = .scroll } };
        },
        .view => |*view| {
            if (!hasBox(core, source)) return null;
            const container = containerOf(core, source, .nearest, view.axis);
            const subject = subjectOf(core, source, container, view);
            const spans = subject.spans();
            if (spans.whole.end - spans.whole.start <= 0) return null;
            return .{ if (container) |port| .{ .port = portOf(core, port, view.axis, subject.limit) } else .window, spans };
        },
    }
}

/// `container`, whose largest offset along `axis` is `limit`.
fn portOf(core: *const Core, container: scroll.Container, axis: Axis, limit: f64) Port {
    const views = core.views.slice();
    return .{
        .view_key = views.items(.key)[container.view],
        .key = views.items(.tape)[container.view].clips.items[container.clip].key,
        .at = container,
        .is_horizontal = axis.isHorizontal(),
        .back_from = if (startsAtEnd(core, container, axis)) limit else null,
    };
}

/// Whether a timeline along `axis` of `container`, or of the window, starts at
/// the right or at the bottom, where the content of the container does
/// (scroll-animations-1 §2.1).
fn startsAtEnd(core: *const Core, container: ?scroll.Container, axis: Axis) bool {
    const tapes = core.views.items(.tape);
    if (container) |found| {
        const corner = scroll.cornerOf(&tapes[found.view], tapes[found.view].clips.items[found.clip].node);
        return if (axis.isHorizontal()) corner.is_right else corner.is_bottom;
    }
    const root = rootOf(core);
    return axis.isHorizontal() and tapes[root.view].isRightToLeft(root.node);
}

/// The container that `scroller` is for `element`, which scrolls along `axis`:
/// its own, or the nearest whose scroll moves it, or that of the root element,
/// past which a browser finds the viewport's.
fn containerOf(core: *const Core, element: tree.Element, scroller: Source, axis: Axis) ?scroll.Container {
    if (scroller == .nearest) {
        var at = element;
        while (true) {
            if (clipThatMoves(&core.views.items(.tape)[at.view], at.node, axis)) |clip| return .{ .view = at.view, .clip = clip };
            if (at.view == Core.root) break;
            at = slotOf(core, at.view);
        }
    }
    const owner = if (scroller == .self) element else rootOf(core);
    const tape = &core.views.items(.tape)[owner.view];
    const clip = tape.clipOf(owner.node) orelse return null;
    return if (axis.isScrolledBy(&tape.clips.items[clip])) .{ .view = owner.view, .clip = clip } else null;
}

/// The innermost clip of `tape` that moves the element at `node` along
/// `axis`, as an index into its clips. An element out of flow is moved by
/// those around its containing block.
fn clipThatMoves(tape: *const Tape, node: u32, axis: Axis) ?u32 {
    const clips = tape.clips.items;
    if (clips.len == 0) return null;
    if (tape.positionScratch()) |scratch| if (scratch.records.items.len != 0) {
        var walk: position.Applying = .init(scratch, tape, node);
        while (walk.next()) |outer| {
            const clip = if (outer.applies) tape.clipOf(outer.node) orelse continue else continue;
            if (axis.isScrolledBy(&clips[clip])) return clip;
        }
        return null;
    };
    var at = tape.clipAround(node);
    while (at != Tape.Clip.none) : (at = clips[at].parent) {
        if (axis.isScrolledBy(&clips[at])) return at;
    }
    return null;
}

/// How far what is in `container` reaches past it along `axis`. Paint has not
/// measured the container since the layout, so this does.
fn limitOf(core: *Core, container: scroll.Container, axis: Axis) f64 {
    const store = &core.scene.animations.timelines;
    const tape = &core.views.items(.tape)[container.view];
    const clip = &tape.clips.items[container.clip];
    if (!std.meta.eql(store.measured, container)) {
        _ = scene.measureClip(&core.scene, tape, container.clip);
        // Paint measures the content only where a person can scroll it.
        if (clip.scroll == .none) {
            clip.scroll = .both;
            defer clip.scroll = .none;
            clip.content = scrollable_overflow.contentOf(tape, container.clip, clip.rect, core.scene.scale);
        }
        store.measured = container;
    }
    return @max(if (axis.isHorizontal()) clip.content.w - clip.rect.w else clip.content.h - clip.rect.h, 0);
}

/// `element` as the subject of `view` in `container`, or in the window where
/// no container is around it.
fn subjectOf(core: *Core, element: tree.Element, container: ?scroll.Container, view: *const View) ranges.Subject {
    const tapes = core.views.items(.tape);
    const port_view = if (container) |found| found.view else Core.root;
    var rect = tapes[element.view].nodes.items(.rect)[element.node];
    var at = element;
    while (at.view != port_view) {
        at = slotOf(core, at.view);
        const nodes = tapes[at.view].nodes.slice();
        const padding = nodes.items(.layout)[at.node].padding;
        rect.x += nodes.items(.rect)[at.node].x + padding.left;
        rect.y += nodes.items(.rect)[at.node].y + padding.top;
    }
    // This measures the clip.
    const limit = if (container) |found| limitOf(core, found, view.axis) else 0;
    const port: geometry.Rect, const key = if (container) |found| of: {
        const clip = &tapes[found.view].clips.items[found.clip];
        break :of .{ clip.rect, clip.key };
    } else .{ .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h }, keyOf(core, rootOf(core)) };
    const is_horizontal = view.axis.isHorizontal();
    const is_reversed = startsAtEnd(core, container, view.axis);
    const near, const length, const port_length = if (is_horizontal)
        .{ rect.x - port.x, rect.w, port.w }
    else
        .{ rect.y - port.y, rect.h, port.h };
    const start = if (is_reversed) port_length + limit - near - length else near;
    const initial: scroll.Properties = .{};
    const padding = scroll.styleOf(core, key) orelse &initial;
    const near_padding, const far_padding = if (is_horizontal)
        .{ padding.scroll_padding_left, padding.scroll_padding_right }
    else
        .{ padding.scroll_padding_top, padding.scroll_padding_bottom };
    const before, const after = if (is_reversed) .{ far_padding, near_padding } else .{ near_padding, far_padding };
    const units: Units = .{ .core = core, .element = element };
    return .{
        .tape = &tapes[port_view],
        .clip = if (container) |found| found.clip else null,
        .node = at.node,
        .is_horizontal = is_horizontal,
        .is_reversed = is_reversed,
        .scale = core.scene.scale,
        .start = start,
        .end = start + length,
        .seen = .{
            .start = if (view.inset.start) |inset| units.resolve(inset, port_length) else scroll.resolve(before, port_length),
            .end = port_length - (if (view.inset.end) |inset| units.resolve(inset, port_length) else scroll.resolve(after, port_length)),
        },
        .limit = limit,
    };
}

/// Whether `element` has a box: it is not `display: contents`, and neither it
/// nor an element around it is `display: none`.
fn hasBox(core: *const Core, element: tree.Element) bool {
    var at = element;
    while (true) {
        const tape = &core.views.items(.tape)[at.view];
        const ends = tape.nodes.items(.end);
        if (tape.layout_scratch) |scratch| if (scratch.lacks_boxes) for (tape.rare_layouts.items) |record| switch (record.display) {
            .none => if (record.node <= at.node and at.node < ends[record.node]) return false,
            .contents => if (record.node == element.node and at.view == element.view) return false,
            else => {},
        };
        if (at.view == Core.root) return true;
        at = slotOf(core, at.view);
    }
}

/// The root element.
fn rootOf(core: *const Core) tree.Element {
    const tape = &core.views.items(.tape)[Core.root];
    var node: u32 = 0;
    while (node + 1 < tape.nodes.len and tree.isAnonymous(tape, node)) node += 1;
    return .{ .view = Core.root, .node = node };
}

/// The nearest element around `element` that has a box.
fn parentWithBox(core: *const Core, element: tree.Element) ?tree.Element {
    var ancestors: tree.Ancestors = .init(core, element);
    while (ancestors.next()) |found| {
        const tape = &core.views.items(.tape)[found.view];
        const is_boxless = for (tape.rare_layouts.items) |record| {
            if (record.node == found.node) break record.display == .contents;
        } else false;
        if (!is_boxless) return found;
    }
    return null;
}

/// The element whose timeline `name` is for `element`: its own, or the
/// nearest one's around it that names it, or else the last one's in tree
/// order inside the nearest that scopes the name (scroll-animations-1 §4.2).
fn find(core: *const Core, element: tree.Element, name: Name) ?struct { tree.Element, *const Definition } {
    var around: ?tree.Element = element;
    const scope = while (around) |at| : (around = tree.parent(core, at)) {
        const names = namesOf(core, at) orelse continue;
        if (names.find(name)) |definition| return .{ at, definition };
        if (names.scope.holds(name)) break at;
    } else null;
    const named = &core.scene.animations.timelines.named;
    var last: ?struct { tree.Element, *const Definition } = null;
    for (named.keys(), named.values()) |key, found| {
        if (!found.isCurrent(core, key)) continue;
        const definition = found.names.find(name) orelse continue;
        const source: tree.Element = .{ .view = found.view, .node = found.node };
        if (last != null and !isBefore(core, last.?[0], source)) continue;
        if (std.meta.eql(scopeAround(core, source, name), scope)) last = .{ source, definition };
    }
    return last;
}

/// The nearest element that scopes `name`, `element` itself or one around it,
/// or null where none does.
fn scopeAround(core: *const Core, element: tree.Element, name: Name) ?tree.Element {
    var around: ?tree.Element = element;
    return while (around) |at| : (around = tree.parent(core, at)) {
        const names = namesOf(core, at) orelse continue;
        if (names.scope.holds(name)) break at;
    } else null;
}

/// What the sheet has `element` say of names, or null for nothing.
fn namesOf(core: *const Core, element: tree.Element) ?*const Names {
    const key = keyOf(core, element);
    const found = core.scene.animations.timelines.named.get(key) orelse return null;
    return if (found.isCurrent(core, key)) found.names else null;
}

/// Whether `a` comes before `b`, another element, in tree order.
fn isBefore(core: *const Core, a: tree.Element, b: tree.Element) bool {
    var first = a;
    var second = b;
    var first_depth = depthOf(core, a.view);
    var second_depth = depthOf(core, b.view);
    while (first.view != second.view) {
        if (first_depth >= second_depth) {
            first = slotOf(core, first.view);
            first_depth -= 1;
        } else {
            second = slotOf(core, second.view);
            second_depth -= 1;
        }
    }
    if (first.node != second.node) return first.node < second.node;
    // One is in a view that the other mounts.
    return depthOf(core, a.view) < depthOf(core, b.view);
}

/// How many views the view at row `row` is mounted in.
fn depthOf(core: *const Core, row: u32) u32 {
    const parents = core.views.items(.parent);
    var depth: u32 = 0;
    var at = row;
    while (at != Core.root) : (at = parents[at]) depth += 1;
    return depth;
}

/// The slot that mounts the view at row `row`.
fn slotOf(core: *const Core, row: u32) tree.Element {
    return .{ .view = core.views.items(.parent)[row], .node = core.views.items(.slot)[row] };
}

/// Keeps `declared`, what a sheet has element `node` of the view at row `row`
/// say of names, for as long as the sheet lives. The cascade calls it for each
/// element it restyles while the sheet names a timeline.
pub fn noteNamed(core: *Core, row: u32, node: u32, declared: ?*const Names) Allocator.Error!void {
    const store = &core.scene.animations.timelines;
    const key = keyOf(core, .{ .view = row, .node = node });
    const names = declared orelse {
        if (store.named.count() != 0 and store.named.swapRemove(key)) inherit.markLayout(core, row);
        return;
    };
    if (store.named.count() >= store.sweep_at) {
        sweep(core);
        store.sweep_at = @max(64, 2 * @as(u32, @intCast(store.named.count())));
    }
    const found = try store.named.getOrPut(core.gpa, key);
    // An animation finds what its timeline measures after a layout.
    if (!found.found_existing or found.value_ptr.names != names) inherit.markLayout(core, row);
    found.value_ptr.* = .{ .names = names, .view = row, .node = node, .renders = core.views.items(.renders)[row] };
}

/// Forgets the timelines of elements that the last render of their view did
/// not declare.
fn sweep(core: *Core) void {
    const named = &core.scene.animations.timelines.named;
    var i = named.count();
    while (i > 0) {
        i -= 1;
        if (!named.values()[i].isCurrent(core, named.keys()[i])) named.swapRemoveAt(i);
    }
}

/// Forgets every name, whose definitions go with their sheet, and which
/// keyframes of it the animations declared.
pub fn forgetNamed(core: *Core) void {
    const named = &core.scene.animations.timelines.named;
    core.scene.animations.timelines.placed.forgetDeclared();
    if (named.count() == 0) return;
    named.clearRetainingCapacity();
    inherit.markLayout(core, Core.root);
}

const testing = std.testing;
const Io = std.Io;
const examples = @import("../css/cascade/examples.zig");
const Harness = @import("../testing.zig").Harness;
const TestWindow = @import("../testing.zig").Window;

/// From an opacity of 0 to one of 0.8, so that an element which shows one of
/// 1, its own, has an animation that gives no value.
const fade: style.Keyframes = .{ .name = "fade", .frames = &.{
    .{ .offset = 0, .opacity = 0 },
    .{ .offset = 1, .opacity = 0.8 },
} };

/// An animation through `fade` that follows `timeline`.
fn fading(comptime timeline: Timeline) *const style.Animation {
    return &struct {
        const attachment: Attachment = .{ .timeline = timeline };
        const item: style.Animation = .{ .keyframes = &fade, .duration = .zero, .easing = .linear, .timeline = &attachment };
    }.item;
}

/// How far along `fade` the element `id` of the root view is, or null while
/// the animation gives no value.
fn progressOf(window: anytype, id: Tape.Id) ?f32 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const opacity = if (tape.decorOf(examples.find(window, id))) |at| tape.decors.items[at].opacity else 1;
    return if (opacity == 1) null else opacity / 0.8;
}

fn expectProgress(expected: ?f32, window: anytype, id: Tape.Id) !void {
    const progress = progressOf(window, id);
    errdefer std.debug.print("expected {?d}, found {?d}\n", .{ expected, progress });
    if (expected == null or progress == null) return testing.expect(expected == null and progress == null);
    try testing.expectApproxEqAbs(expected.?, progress.?, 0.0001);
}

/// Moves the pointer to `at` and draws the frame that follows, if any.
/// Returns whether one did.
fn movePointer(window: *TestWindow, at: Point) !bool {
    try window.dispatch(.{ .pointer_move = at });
    try window.runFrameTimers();
    if (!window.needsFrame()) return false;
    try window.frame();
    return true;
}

test "the pointer's place across the padding box is how far an animation on it goes, along each axis (pointer-animations-1 §2.1)" {
    const root: examples.Element = .{ .box = .{ .direction = .column }, .children = &.{
        .{ .box = .{ .id = .named("inline"), .width = .{ .fixed = 120 }, .height = .{ .fixed = 60 }, .border = .{ .widths = .all(10) }, .animation = fading(.{ .pointer = .{} }) } },
        .{ .box = .{ .id = .named("block"), .width = .{ .fixed = 120 }, .height = .{ .fixed = 60 }, .border = .{ .widths = .all(10) }, .animation = fading(.{ .pointer = .{ .axis = .block } }) } },
        .{ .box = .{ .id = .named("x"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .animation = fading(.{ .pointer = .{ .axis = .x } }) } },
        .{ .box = .{ .id = .named("y"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .animation = fading(.{ .pointer = .{ .axis = .y } }) } },
    } };
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{});
    defer window.deinit();
    try window.frame();
    // No pointer has entered the window, so no timeline is active.
    for ([_]Tape.Id{ .named("inline"), .named("block"), .named("x"), .named("y") }) |id| try expectProgress(null, &window, id);
    try testing.expect(!window.hasFrameTimers());

    for ([_]struct { Point, ?f32, ?f32, ?f32, ?f32 }{
        // The start and the end of each padding box are in it, and past them
        // an animation that fills neither way gives no value.
        .{ .{ .x = 10, .y = 70 }, 0, 0, 0.1, null },
        .{ .{ .x = 9, .y = 69 }, null, null, 0.09, null },
        .{ .{ .x = 110, .y = 110 }, 1, 1, null, null },
        .{ .{ .x = 111, .y = 111 }, null, null, null, null },
        .{ .{ .x = 35, .y = 80 }, 0.25, 0.25, 0.35, null },
        // The other axis is not read, so a timeline runs on outside the box.
        .{ .{ .x = 60, .y = 195 }, 0.5, null, 0.6, 0.25 },
    }) |case| {
        errdefer std.debug.print("at {any}\n", .{case[0]});
        try testing.expect(try movePointer(&window, case[0]));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
        try expectProgress(case[1], &window, .named("inline"));
        try expectProgress(case[2], &window, .named("block"));
        try expectProgress(case[3], &window, .named("x"));
        try expectProgress(case[4], &window, .named("y"));
        try testing.expect(!window.hasFrameTimers());
    }
    // A pointer that comes back to where it was moves nothing.
    try testing.expect(!try movePointer(&window, .{ .x = 60, .y = 195 }));
}

/// A window of `root`, styled by `sheet` after rules that fade an element of
/// class `card` along a timeline of the pointer.
fn openCard(root: *const examples.Element, sheet: []const u8) !TestWindow {
    var buffer: [2048]u8 = undefined;
    return examples.open(root, try std.mem.print(&buffer,
        \\@keyframes fade {{ from {{ opacity: 0 }} to {{ opacity: 0.8 }} }}
        \\.card {{ width: 100px; height: 100px; animation: fade linear; animation-timeline: pointer(x) }} {s}
    , .{sheet}));
}

const card: examples.Element = .{ .box = .{ .id = .named("card"), .classes = examples.classes(&.{"card"}) } };
const framed: examples.Element = .{ .box = .{ .id = .named("frame"), .classes = examples.classes(&.{"frame"}) }, .children = &.{card} };
const nested: examples.Element = .{ .box = .{ .id = .named("page"), .classes = examples.classes(&.{"page"}) }, .children = &.{framed} };

test "pointer() measures the element itself, the nearest box around it or the root element (pointer-animations-1 §2.3.1)" {
    const sheet = ".page { width: 800px; height: 400px; padding: 100px } .frame { width: 200px; height: 200px; padding: 50px } ";
    for ([_]struct { []const u8, ?f32 }{
        .{ ".card { animation-timeline: pointer(self x) }", 0.1 },
        .{ ".card { animation-timeline: pointer(nearest x) }", 0.3 },
        .{ ".card { animation-timeline: pointer(root x) }", 0.2 },
        // An element without a box is no box to measure.
        .{ ".frame { display: contents } .card { animation-timeline: pointer(nearest x) }", 0.2 },
        // A box with no length has no range.
        .{ ".card { width: 0px }", null },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var window = try openCard(&nested, try std.mem.print(&buffer, "{s}{s}", .{ sheet, case[0] }));
        defer window.deinit();
        _ = try movePointer(&window, .{ .x = 160, .y = 160 });
        try expectProgress(case[1], &window, .named("card"));
    }
}

test "a timeline along the inline axis starts at the right in a box that runs right to left" {
    for ([_]struct { []const u8, f32 }{
        .{ ".card { animation-timeline: pointer() }", 0.7 },
        .{ ".card { animation-timeline: pointer(x) }", 0.7 },
        .{ ".card { animation-timeline: pointer(y) }", 0.6 },
    }) |case| {
        var buffer: [256]u8 = undefined;
        var window = try openCard(&card, try std.mem.print(&buffer, ".card {{ direction: rtl }} {s}", .{case[0]}));
        defer window.deinit();
        const rect = examples.rect(&window, .named("card"));
        _ = try movePointer(&window, .{ .x = rect.x + 30, .y = rect.y + 60 });
        try expectProgress(case[1], &window, .named("card"));
    }
}

test "a timeline starts at the bottom or the right of a container whose content does" {
    for ([_]struct { []const u8, []const u8, Point, f32 }{
        // The frame of 300 scrolls 200, and the card shows for its last 200.
        .{ "flex-direction: column-reverse", "scroll(y)", .{ .y = -50 }, 0.25 },
        .{ "flex-flow: row wrap-reverse", "scroll(y)", .{ .y = -50 }, 0.25 },
        .{ "flex-direction: row-reverse", "scroll(x)", .{ .x = -50 }, 0.25 },
        .{ "flex-direction: row; direction: rtl", "scroll(inline)", .{ .x = -50 }, 0.25 },
        .{ "flex-direction: row-reverse; direction: rtl", "scroll(x)", .{ .x = 50 }, 0.25 },
        .{ "flex-direction: column-reverse", "view(y)", .{ .y = -150 }, 0.25 },
        .{ "flex-direction: row-reverse", "view(x)", .{ .x = -150 }, 0.25 },
    }) |case| {
        const css, const timeline, const by, const progress = case;
        errdefer std.debug.print("{s}, {s}\n", .{ css, timeline });
        var buffer: [512]u8 = undefined;
        var window = try openCard(&nested, try std.mem.print(&buffer,
            \\.page {{ display: flex; {s}; overflow: auto; width: 100px; height: 100px }}
            \\.frame {{ flex: none; width: 300px; height: 300px }} .card {{ animation-timeline: {s} }}
        , .{ css, timeline }));
        defer window.deinit();
        try window.dispatch(.{ .scroll = .{ .position = .{ .x = 50, .y = 50 }, .delta = by } });
        try window.runFrameTimers();
        try window.frame();
        try expectProgress(progress, &window, .named("card"));
    }
}

test "no transform moves the box a timeline measures, neither the element's own nor one around it (pointer-animations-1 §2.1)" {
    var window = try openCard(&framed, ".frame { width: 100px; transform: translateX(500px) } .card { transform: scale(0.5) rotate(20deg) }");
    defer window.deinit();
    _ = try movePointer(&window, .{ .x = 25, .y = 50 });
    try expectProgress(0.25, &window, .named("card"));
    _ = try movePointer(&window, .{ .x = 100, .y = 50 });
    try expectProgress(1, &window, .named("card"));
    _ = try movePointer(&window, .{ .x = 525, .y = 50 });
    try expectProgress(null, &window, .named("card"));
}

test "a scroll under a pointer at rest moves the timeline of an element it scrolls, and runs no body" {
    const Page = struct {
        pub const Props = struct { renders: *u32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            props.renders.* += 1;
            const page = ui.scroll(.{ .id = .named("page"), .width = .fill, .height = .fill });
            defer ui.close(page);
            ui.close(ui.open(.{ .id = .named("card"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 200 }, .animation = fading(.{ .pointer = .{ .axis = .y } }) }));
            ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 1000 } }));
        }
    };
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Page, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    try driver.moveTo(.{ .x = 50, .y = 50 });
    try harness.advance(.zero);
    try expectProgress(0.25, &driver.window, .named("card"));
    const at: Point = .{ .x = 50, .y = 50 };
    try driver.act(&.{.{ .scroll = .{ .position = at, .delta = .{ .x = 0, .y = 100 } } }});
    // The glide of the wheel, which the timeline follows frame by frame.
    var last: f32 = 0.25;
    for (0..60) |_| {
        try harness.advance(.fromMilliseconds(16));
        const offset = (try driver.scrollOffset(.{ .id = .named("page") })).y;
        try expectProgress((50 + offset) / 200, &driver.window, .named("card"));
        const progress = progressOf(&driver.window, .named("card")).?;
        try testing.expect(progress >= last);
        last = progress;
    }
    try testing.expectApproxEqAbs(@as(f32, 0.75), last, 0.001);
    try testing.expectEqual(1, renders);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a pointer that leaves the window leaves the timeline where it was, and one held outside of it goes on" {
    var window = try openCard(&card, ".card { animation-fill-mode: both }");
    defer window.deinit();
    try expectProgress(null, &window, .named("card"));
    _ = try movePointer(&window, .{ .x = 40, .y = 50 });
    try window.dispatch(.pointer_leave);
    try window.runFrameTimers();
    if (window.needsFrame()) try window.frame();
    try expectProgress(0.4, &window, .named("card"));
    try testing.expect(!window.hasFrameTimers());
    // A body that runs meanwhile, and lays out, finds it there.
    window.invalidate();
    try window.frame();
    try expectProgress(0.4, &window, .named("card"));
    _ = try movePointer(&window, .{ .x = 70, .y = 50 });
    try expectProgress(0.7, &window, .named("card"));
    // A button that is held keeps the pointer past the edges of the window,
    // and the fill holds the animation at its ends.
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 70, .y = 50 }, .button = .left, .pressed = true } });
    _ = try movePointer(&window, .{ .x = -50, .y = 50 });
    try expectProgress(0, &window, .named("card"));
    _ = try movePointer(&window, .{ .x = 5000, .y = 50 });
    try expectProgress(1, &window, .named("card"));
}

test "an animation that is paused stays where it is while its timeline moves, and running again goes to where that is" {
    const Page = struct {
        pub const Props = struct { is_paused: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            ui.close(ui.open(.{ .id = .named("card"), .classes = &.{.named("card")}, .states = .init(.{ .open = props.is_paused.* }) }));
        }
    };
    var is_paused = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_paused = &is_paused }, .{ .sheet =
        \\@keyframes fade { from { opacity: 0 } to { opacity: 0.8 } }
        \\.card { width: 100px; height: 100px; animation: fade linear; animation-timeline: pointer(x) }
        \\.card:open { animation-play-state: paused }
    });
    defer window.deinit();
    try window.frame();
    // Paused from its start, it takes the first place the timeline has.
    _ = try movePointer(&window, .{ .x = 20, .y = 50 });
    try expectProgress(0.2, &window, .named("card"));
    try testing.expect(!try movePointer(&window, .{ .x = 60, .y = 50 }));
    try expectProgress(0.2, &window, .named("card"));
    is_paused = false;
    window.invalidate();
    try window.frame();
    try expectProgress(0.6, &window, .named("card"));
    _ = try movePointer(&window, .{ .x = 80, .y = 50 });
    is_paused = true;
    window.invalidate();
    try window.frame();
    _ = try movePointer(&window, .{ .x = 10, .y = 50 });
    try expectProgress(0.8, &window, .named("card"));
}

/// A card that a sheet lights and tilts by the pointer, each along its own
/// axis, whose body counts its runs.
const Tilted = struct {
    pub const Props = struct { renders: *u32 };

    const sheet =
        \\@keyframes light { from { background-color: #000000 } to { background-color: #ff0000 } }
        \\@keyframes tilt { from { rotate: x 10deg } to { rotate: x -10deg } }
        \\.card { width: 200px; height: 100px; transform: perspective(600px); background-color: #0000ff;
        \\  animation: light linear, tilt linear; animation-timeline: pointer(x), pointer(y) }
    ;

    pub fn render(_: *Tilted, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("card"), .classes = &.{.named("card")} }));
    }
};

/// The color and the matrix the card of `Tilted` is drawn with, on the plane
/// that its transform gives it.
fn drawnCard(window: *const TestWindow) !struct { geometry.Color, space.Mat4 } {
    const drawn = &window.core.scene;
    const spatial = &drawn.spatial.items[window.core.views.items(.segment)[Core.root]];
    const rect = examples.rect(window, .named("card"));
    for (drawn.segments.items[spatial.segment].records.items) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, rect)) return .{ record.color, spatial.planes.items[0].transform };
    }
    return error.TestUnexpectedResult;
}

test "two animations of one element follow the pointer along an axis each, and their colors reach a plane that is drawn tilted" {
    var renders: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Tilted, .{ .renders = &renders }, .{ .sheet = Tilted.sheet });
    defer window.deinit();
    try window.frame();
    const rest = try drawnCard(&window);
    try testing.expectEqual(geometry.Color.rgb(0x0000ff), rest[0]);
    try testing.expect(try movePointer(&window, .{ .x = 100, .y = 25 }));
    const first = try drawnCard(&window);
    try testing.expectEqual(geometry.Color.rgb(0x800000), first[0]);
    // Only the light moves, and then only the tilt.
    try testing.expect(try movePointer(&window, .{ .x = 200, .y = 25 }));
    const second = try drawnCard(&window);
    try testing.expectEqual(geometry.Color.rgb(0xff0000), second[0]);
    try testing.expectEqual(first[1], second[1]);
    try testing.expect(try movePointer(&window, .{ .x = 200, .y = 75 }));
    const third = try drawnCard(&window);
    try testing.expectEqual(geometry.Color.rgb(0xff0000), third[0]);
    try testing.expect(!std.meta.eql(second[1], third[1]));
    try testing.expectEqual(1, renders);
    try testing.expectEqual(0, window.core.stats.layouts);
}

test "keyframes whose transform has a perspective() lean a card toward the pointer as a still one at that angle leans" {
    const base = ".card { width: 200px; height: 100px; background-color: #0000ff }";
    var renders: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Tilted, .{ .renders = &renders }, .{ .sheet = base ++
        \\@keyframes lean { from { transform: perspective(600px) rotateY(-12deg) } to { transform: perspective(600px) rotateY(12deg) } }
        \\.card { animation: lean linear both; animation-timeline: pointer(x) }
    });
    defer window.deinit();
    try window.frame();
    for ([_][2]f32{ .{ 50, -6 }, .{ 0, -12 }, .{ 150, 6 }, .{ 260, 12 } }) |case| {
        errdefer std.debug.print("at {d}\n", .{case[0]});
        try testing.expect(try movePointer(&window, .{ .x = case[0], .y = 50 }));
        var buffer: [256]u8 = undefined;
        var still: TestWindow = try .init(testing.allocator, testing.io, Tilted, .{ .renders = &renders }, .{
            .sheet = try std.mem.print(&buffer, "{s} .card {{ transform: perspective(600px) rotateY({d}deg) }}", .{ base, case[1] }),
        });
        defer still.deinit();
        try still.frame();
        const leaning = std.mem.toBytes((try drawnCard(&window))[1]);
        const expected = std.mem.toBytes((try drawnCard(&still))[1]);
        for (std.mem.bytesToValue([16]f32, &expected), std.mem.bytesToValue([16]f32, &leaning)) |a, b| try testing.expectApproxEqAbs(a, b, 0.0001);
    }
}

test "a pointer that moves many times between two frames is read once, and one that rests asks for no frame" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Tilted, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = Tilted.sheet });
    try harness.advance(.zero);
    var moves: [16]@import("../input.zig").Event = undefined;
    for (&moves, 0..) |*move, i| move.* = .{ .pointer_move = .{ .x = @floatFromInt(10 * i), .y = 20 } };
    for (moves) |move| try driver.window.dispatch(move);
    try testing.expect(!driver.window.needsFrame());
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().frames);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    for (0..3) |_| {
        try harness.advance(.fromSeconds(1));
        try testing.expectEqual(0, driver.lastFrame().frames);
        try testing.expect(!driver.window.hasFrameTimers());
    }
    try testing.expectEqual(1, renders);
}

test "a frame in which the pointer lights and tilts a card allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var renders: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Tilted, .{ .renders = &renders }, .{ .sheet = Tilted.sheet });
    defer window.deinit();
    try window.frame();
    for (0..24) |i| {
        const before = failing;
        try testing.expect(try movePointer(&window, .{ .x = @floatFromInt(20 + 7 * i), .y = @floatFromInt(10 + 3 * i) }));
        if (i < 4) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(1, renders);
}

test "an animation that moves a size lays its element out at each place of the pointer" {
    var window = try openCard(&nested,
        \\@keyframes grow { from { width: 100px } to { width: 300px } }
        \\.frame { width: 400px; height: 200px; pointer-timeline: --frame x }
        \\.card { animation: grow linear; animation-timeline: --frame }
    );
    defer window.deinit();
    for ([_]f32{ 0, 100, 300, 400, 200 }) |x| {
        _ = try movePointer(&window, .{ .x = x, .y = 10 });
        try testing.expectApproxEqAbs(100 + x / 2, examples.rect(&window, .named("card")).w, 0.001);
        try testing.expectEqual(0, window.core.stats.views_rendered);
    }
    try testing.expect(!window.hasFrameTimers());
}

/// A page whose card follows the timeline that a panel names, a view of its
/// own that goes and comes back.
const Panels = struct {
    pub const Props = struct { has_panel: *const bool, width: *const f32 };

    pub fn render(_: *Panels, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .column });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("card"), .classes = &.{.named("card")} }));
        if (props.has_panel.*) _ = ui.mount(Panel, .{ .width = props.width.* }, .{ .id = .named("panel") });
    }

    const Panel = struct {
        pub const Props = struct { width: f32 };

        pub fn render(_: *Panel, ui: *Ui, props: Panel.Props) !void {
            ui.close(ui.open(.{ .classes = &.{.named("panel")}, .width = .{ .fixed = props.width }, .height = .{ .fixed = 50 } }));
        }
    };
};

test "a timeline follows the element that names it as that element is laid out again, goes and comes back" {
    var has_panel = true;
    var width: f32 = 200;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panels, .{ .has_panel = &has_panel, .width = &width }, .{ .sheet =
        \\@keyframes fade { from { opacity: 0 } to { opacity: 0.8 } }
        \\.card { width: 100px; height: 100px; animation: fade linear; animation-timeline: --panel }
        \\.panel { pointer-timeline: --panel x }
    });
    defer window.deinit();
    try window.frame();
    _ = try movePointer(&window, .{ .x = 100, .y = 10 });
    try expectProgress(0.5, &window, .named("card"));
    width = 400;
    window.invalidate();
    try window.frame();
    try expectProgress(0.25, &window, .named("card"));
    // While the pointer is outside the window, nothing moves the timeline.
    try window.dispatch(.pointer_leave);
    width = 200;
    window.invalidate();
    try window.frame();
    try expectProgress(0.25, &window, .named("card"));
    has_panel = false;
    window.invalidate();
    try window.frame();
    try expectProgress(null, &window, .named("card"));
    try testing.expect(!try movePointer(&window, .{ .x = 120, .y = 10 }));
    has_panel = true;
    window.invalidate();
    try window.frame();
    try expectProgress(0.6, &window, .named("card"));
    // A sheet that names none leaves the animation without one.
    try window.setSheet("@keyframes fade { from { opacity: 0 } to { opacity: 0.8 } } .card { width: 100px; height: 100px; animation: fade linear; animation-timeline: --panel }", null);
    try window.frame();
    try expectProgress(null, &window, .named("card"));
    try window.setSheet(null, null);
    try window.frame();
    try testing.expect(!window.hasFrameTimers());
}

test "a program with no sheet has an animation follow a scroll and an element through it, with keyframes at points of its ranges" {
    const Page = struct {
        pub const Props = struct {};

        const attachment: Attachment = .{ .timeline = .{ .view = .{ .inset = .{ .end = .pixels(40) } } } };
        const passing: style.Animation = .{
            .keyframes = &.{ .name = "pass", .frames = &.{
                .{ .offset = 0, .range = .entry, .opacity = 0 },
                .{ .offset = 1, .range = .exit, .opacity = 0 },
                .{ .offset = 1, .range = .entry, .opacity = 0.8 },
                .{ .offset = 0, .range = .exit, .opacity = 0.8 },
            } },
            .duration = .zero,
            .easing = .linear,
            .fill = .both,
            .timeline = &attachment,
        };

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const port = ui.scroll(.{ .id = .named("port"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 200 } });
            defer ui.close(port);
            ui.close(ui.open(.{ .id = .named("bar"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 400 }, .animation = fading(.{ .scroll = .{} }) }));
            ui.close(ui.open(.{ .id = .named("card"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .animation = &passing }));
            ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 700 } }));
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{});
    defer window.deinit();
    try window.frame();
    const clip = window.core.views.items(.tape)[Core.root].clipOf(examples.find(&window, .named("port"))).?;
    // The card comes in from 240 to 340 over an edge 40 above the port's, and
    // leaves from 400 to 500 of a scroll of 1000.
    for ([_][3]f32{ .{ 100, 0.1, 0 }, .{ 290, 0.29, 0.5 }, .{ 340, 0.34, 1 }, .{ 390, 0.39, 1 }, .{ 450, 0.45, 0.5 }, .{ 600, 0.6, 0 } }) |step| {
        try testing.expect(window.core.scrollTo(Core.root, clip, .{ .y = step[0] }));
        try window.runFrameTimers();
        try window.frame();
        try testing.expectEqual(0, window.core.stats.layouts);
        try expectProgress(step[1], &window, .named("bar"));
        try expectProgress(step[2], &window, .named("card"));
    }
}
