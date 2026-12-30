//! Overlay scrollbars, as GTK 4 draws them over a scroll container: a thin
//! bar along the far edge that shows while the container scrolls or the
//! pointer moves over it, widens near the edge, and fades once both stop. A
//! press on the track pages, and a drag of the thumb scrolls. Bars are the
//! window's: no body declares one, and none runs or lays out for them.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Pointer = @import("Pointer.zig");
const scene = @import("scene.zig");
const scroll = @import("scroll.zig");
const Tape = @import("Tape.zig");
const visibility = @import("visibility.zig");
const Core = @import("Window.zig");
const tree = @import("css/tree.zig");
const Color = geometry.Color;
const Point = geometry.Point;
const Rect = geometry.Rect;

/// How long a bar stays whole after the last scroll of its container or
/// the last move of the pointer over it, and how long it then takes to
/// fade out, in nanoseconds.
pub const hold_ns: i64 = 1000 * std.time.ns_per_ms;
pub const fade_ns: i64 = 250 * std.time.ns_per_ms;

/// How near the pointer comes to the edge of a container, in logical
/// pixels, to widen its bar and take presses there.
pub const near: f32 = 12;

/// css-scrollbars-1's `scrollbar-width` (§2): a bar of the platform's
/// width, a thinner one, or none at all, though the container still
/// scrolls.
pub const Width = enum(u2) {
    auto,
    thin,
    none,
};

/// What a container asks of its bars: css-scrollbars-1's `scrollbar-width`
/// and `scrollbar-color` (§3), whose `auto` is null. Its clip keeps the
/// width, in `Tape.Clip.scrollbar`, and the window the colors.
pub const Look = struct {
    width: Width = .auto,
    thumb: ?Color = null,
    track: ?Color = null,
};

/// css-scrollbars-1's `scrollbar-color`: the thumb's and the track's, each
/// null for the platform's.
pub const Colors = struct {
    thumb: ?Color = null,
    track: ?Color = null,
};

/// css-overflow-4's `scrollbar-gutter` (§3.1): no room kept for a bar, or
/// the room of the vertical bar kept at the right edge, or at both edges.
pub const Gutter = enum(u2) {
    auto,
    stable,
    stable_both_edges,
};

/// The room a stable gutter keeps for a bar of `width`, in logical pixels:
/// the bar as the pointer widens it, with its gap to the edge on each side,
/// so that the content stops where the bar starts to take presses. A bar
/// of `none` takes no room (css-overflow-4 §3.1).
pub fn gutterOf(width: Width) f32 {
    if (width == .none) return 0;
    const sizes: Sizes = .of(width);
    return sizes.wide + 2 * sizes.margin;
}

/// The axis a bar runs along, which is the axis its container scrolls.
pub const Axis = enum(u1) {
    vertical,
    horizontal,
};

/// How a bar of each width is drawn, in logical pixels: as an indicator,
/// widened, its gap to the container's edge, and its thumb's least length.
const Sizes = struct {
    indicator: f32,
    wide: f32,
    margin: f32,
    min_thumb: f32,

    fn of(width: Width) Sizes {
        return switch (width) {
            .auto, .none => .{ .indicator = 4, .wide = 8, .margin = 2, .min_thumb = 40 },
            .thin => .{ .indicator = 3, .wide = 6, .margin = 2, .min_thumb = 32 },
        };
    }
};

/// The colors GTK 4's Adwaita gives an overlay bar on a window of each color
/// scheme, for a container whose `scrollbar-color` is `auto`.
const Platform = struct {
    thumb: Color,
    track: Color,

    const light: Platform = .{ .thumb = .rgba(0x0000005c), .track = .rgba(0x00000014) };
    const dark: Platform = .{ .thumb = .rgba(0xffffff73), .track = .rgba(0xffffff1a) };

    /// Those of the used color scheme of element `node` of view `index`
    /// (css-color-adjust-1 §2.1).
    fn of(core: *const Core, index: u32, node: u32) Platform {
        const styles = core.styles orelse return light;
        return switch (styles.schemeOf(core, index, node)) {
            .light => light,
            .dark => dark,
        };
    }
};

/// A bar that shows: the container it is drawn over and where it stands
/// in its fade.
pub const Bar = struct {
    /// The view of the container, and that view's key, which tells it
    /// from a view that took the same row since.
    view: u32,
    view_key: Tape.Key,
    /// Where the container's clip stood in its view's tape, which `place`
    /// looks at first.
    clip: u32,
    /// When it last showed, on the window's clock, in nanoseconds.
    shown_at: i64,
    /// Whether the pointer is near the container's edge, which widens the
    /// bar and shows its track.
    is_hovered: bool = false,
    /// How much of it shows, from 0 to 1, as `place` last found.
    opacity: f32 = 1,
};

/// The drag of a thumb that is under way.
pub const Drag = struct {
    /// The container, by key.
    key: Tape.Key,
    axis: Axis,
    /// Where along the axis the pointer pressed, in window coordinates, and
    /// the container's offset then.
    start: f32,
    offset: f32,
};

/// The bars of a window.
pub const Store = struct {
    /// Each bar that shows, by the key of its container.
    bars: std.array_hash_map.Auto(Tape.Key, Bar) = .empty,
    /// The thumb that the pointer drags, or null.
    drag: ?Drag = null,
    /// The colors the containers ask for, by key, which `Ui.styleScrollbar`
    /// gives, each with its view's `renders` when it was last given. A
    /// container that asks for the platform's has none here.
    colors: std.array_hash_map.Auto(Tape.Key, Asked) = .empty,
    /// The colors a sheet's `scrollbar-color` gives, by the key of each
    /// element whose rules set it, which `noteStyled` keeps. The property
    /// inherits, so `colorsOf` walks up from a container to the innermost
    /// element here.
    styled: std.array_hash_map.Auto(Tape.Key, Asked) = .empty,
    /// What `place` writes the bars' records into, which takes the place of
    /// those of the scene's segment when they differ.
    records: std.ArrayList(scene.Record) = .empty,
    /// What `place` hands `scene.Bars.shown`, which it swaps in.
    shown: std.ArrayList(scene.Bars.Shown) = .empty,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        store.bars.deinit(gpa);
        store.colors.deinit(gpa);
        store.styled.deinit(gpa);
        store.records.deinit(gpa);
        store.shown.deinit(gpa);
        store.* = undefined;
    }
};

/// The colors a container asked for.
pub const Asked = struct {
    colors: Colors,
    view: u32,
    renders: u32,
};

fn nanosOf(timestamp: Io.Timestamp) i64 {
    return @intCast(timestamp.nanoseconds);
}

/// Shows the bars of clip `clip` of view `index` from now, as a scroll of
/// it does. A container that asks for no bar shows none, and a bar that
/// finds no memory to be kept in shows from the next scroll that does.
pub fn show(core: *Core, index: u32, clip: u32) void {
    const entry = &core.views.items(.tape)[index].clips.items[clip];
    if (entry.scrollbar == .none) return;
    const result = core.scrollbars.bars.getOrPut(core.gpa, entry.key) catch return;
    if (!result.found_existing) result.value_ptr.* = .{ .view = index, .view_key = core.views.items(.key)[index], .clip = clip, .shown_at = 0 };
    const bar = result.value_ptr;
    bar.view = index;
    bar.clip = clip;
    bar.shown_at = nanosOf(core.now);
    core.after_paint.has_bars = true;
    core.is_stale = true;
}

/// The colors the container at `node` of view `index`, whose key is
/// `key`, asks of its bars: those the last render of its view asked for,
/// or else what a sheet gives it or the innermost element around it, or
/// the platform's when neither gives any.
fn colorsOf(core: *const Core, index: u32, node: u32, key: Tape.Key) Colors {
    if (core.scrollbars.colors.count() != 0) if (core.scrollbars.colors.get(key)) |asked| if (isCurrent(core, asked)) return asked.colors;
    return styledOf(core, .{ .view = index, .node = node }) orelse .{};
}

/// What a sheet's `scrollbar-color` gives `element`: the value of the
/// innermost element from it outward whose rules set one, or null.
fn styledOf(core: *const Core, element: tree.Element) ?Colors {
    const styled = &core.scrollbars.styled;
    if (styled.count() == 0) return null;
    const styles = core.styles orelse return null;
    if (!styles.rules.sets.contains(.scrollbar_color)) return null;
    var at: ?tree.Element = element;
    while (at) |each| : (at = tree.parent(core, each)) {
        const key = core.views.items(.tape)[each.view].nodes.items(.key)[each.node];
        const asked = styled.get(key) orelse continue;
        if (asked.view == each.view and isCurrent(core, asked)) return asked.colors;
    }
    return null;
}

/// Keeps `colors`, what a sheet gives element `node` of view `index` of
/// `scrollbar-color`, or forgets what it gave when `colors` is null, which
/// is what the elements around hand down. The cascade calls it for each
/// element it restyles while the sheet sets the property, so a sheet that
/// sets none pays nothing for it.
pub fn noteStyled(core: *Core, index: u32, node: u32, colors: ?Colors) Allocator.Error!void {
    const key = core.views.items(.tape)[index].nodes.items(.key)[node];
    const found = colors orelse {
        _ = core.scrollbars.styled.swapRemove(key);
        return;
    };
    try core.scrollbars.styled.put(core.gpa, key, .{ .colors = found, .view = index, .renders = core.views.items(.renders)[index] });
}

/// Whether the last render of the view that asked for `asked` asked for it.
fn isCurrent(core: *const Core, asked: Asked) bool {
    const renders = core.views.items(.renders);
    return asked.view < renders.len and asked.renders == renders[asked.view];
}

/// Keeps `colors` as what the container whose key is `key`, of view
/// `index`, asks of its bars, until a render of the view asks for none.
/// The platform's colors need no call.
pub fn ask(core: *Core, key: Tape.Key, index: u32, colors: Colors) Allocator.Error!void {
    try core.scrollbars.colors.put(core.gpa, key, .{ .colors = colors, .view = index, .renders = core.views.items(.renders)[index] });
}

/// Forgets the colors that the last render of their view did not ask for,
/// nor a restyle since gave, which `colorsOf` already reads as none.
/// `place` calls it once the last bar is gone, so no frame that renders
/// pays for it.
fn sweep(core: *Core) void {
    for ([_]*std.array_hash_map.Auto(Tape.Key, Asked){ &core.scrollbars.colors, &core.scrollbars.styled }) |colors| {
        var i = colors.count();
        while (i > 0) {
            i -= 1;
            if (!isCurrent(core, colors.values()[i])) colors.swapRemoveAt(i);
        }
    }
}

/// How much of a bar shown at `shown_at` shows at `now`.
fn opacityAt(bar: *const Bar, is_dragged: bool, now: i64) f32 {
    if (bar.is_hovered or is_dragged) return 1;
    const idle = now - bar.shown_at;
    if (idle <= hold_ns) return 1;
    if (idle >= hold_ns + fade_ns) return 0;
    return 1 - @as(f32, @floatFromInt(idle - hold_ns)) / @as(f32, @floatFromInt(fade_ns));
}

/// Marks the scene to compose again when a bar's opacity moved on the
/// window's clock. `Window.runTimers` calls it after it sets the clock.
pub fn tick(core: *Core) void {
    if (core.scrollbars.bars.count() == 0) return;
    const now = nanosOf(core.now);
    for (core.scrollbars.bars.keys(), core.scrollbars.bars.values()) |key, *bar| {
        if (opacityAt(bar, isDragged(core, key), now) != bar.opacity) core.is_stale = true;
    }
}

/// Whether a bar fades now, which needs every frame until it is gone.
pub fn isFading(core: *const Core) bool {
    const now = nanosOf(core.now);
    for (core.scrollbars.bars.keys(), core.scrollbars.bars.values()) |key, *bar| {
        const opacity = opacityAt(bar, isDragged(core, key), now);
        if (opacity > 0 and opacity < 1) return true;
    }
    return false;
}

/// When the first bar that shows whole starts to fade, on the window's
/// clock, or null when none waits to.
pub fn nextFade(core: *const Core) ?Io.Timestamp {
    var first: ?i64 = null;
    const now = nanosOf(core.now);
    for (core.scrollbars.bars.keys(), core.scrollbars.bars.values()) |key, *bar| {
        if (bar.is_hovered or isDragged(core, key)) continue;
        const starts = bar.shown_at + hold_ns;
        if (starts <= now) continue;
        first = if (first) |so_far| @min(so_far, starts) else starts;
    }
    return if (first) |at| .{ .nanoseconds = at } else null;
}

fn isDragged(core: *const Core, key: Tape.Key) bool {
    const drag = core.scrollbars.drag orelse return false;
    return drag.key == key;
}

/// Where a bar's track and thumb stand, in the coordinates of its view's
/// segment.
const Placed = struct {
    track: Rect,
    thumb: Rect,
};

/// Clip `clip` of `tape`, with no scroll along an axis that a program alone
/// scrolls, which shows no bar.
inline fn barredOf(tape: *const Tape, clip: u32) Tape.Clip {
    var barred = tape.clips.items[clip];
    const declared = tape.nodes.items(.layout)[barred.node].scroll;
    if (declared != .none and declared != .both) barred.scroll = declared;
    return barred;
}

/// Where the bar of `clip` along `axis` stands, as wide as `is_wide` says,
/// or null when the clip does not scroll along that axis or its content
/// fits.
fn placedOf(clip: Tape.Clip, axis: Axis, sizes: Sizes, is_wide: bool) ?Placed {
    const limit = clip.limit();
    const has_vertical = clip.scroll.isVertical() and limit.y > 0;
    const has_horizontal = clip.scroll.isHorizontal() and limit.x > 0;
    const thickness = if (is_wide) sizes.wide else sizes.indicator;
    const rect = clip.rect;
    // Each bar leaves the corner to the other one.
    const corner = sizes.wide + sizes.margin;
    switch (axis) {
        .vertical => {
            if (!has_vertical) return null;
            const length = rect.h - (2 * sizes.margin) - (if (has_horizontal) corner else 0);
            if (length <= 0) return null;
            const track: Rect = .{ .x = rect.x + rect.w - sizes.margin - thickness, .y = rect.y + sizes.margin, .w = thickness, .h = length };
            const thumb_length = @min(length, @max(sizes.min_thumb, length * rect.h / clip.content.h));
            const at = (length - thumb_length) * (clip.offset.y / limit.y);
            return .{ .track = track, .thumb = .{ .x = track.x, .y = track.y + at, .w = thickness, .h = thumb_length } };
        },
        .horizontal => {
            if (!has_horizontal) return null;
            const length = rect.w - (2 * sizes.margin) - (if (has_vertical) corner else 0);
            if (length <= 0) return null;
            const track: Rect = .{ .x = rect.x + sizes.margin, .y = rect.y + rect.h - sizes.margin - thickness, .w = length, .h = thickness };
            const thumb_length = @min(length, @max(sizes.min_thumb, length * rect.w / clip.content.w));
            const at = (length - thumb_length) * (clip.offset.x / limit.x);
            return .{ .track = track, .thumb = .{ .x = track.x + at, .y = track.y, .w = thumb_length, .h = thickness } };
        },
    }
}

/// Writes the records of every bar that shows into the scene's segment
/// for them, and tells `scene.compose` where to draw each, once paint has
/// placed every view. Forgets a bar that faded out or whose container is
/// gone. `Window.update` calls it after paint while a bar shows.
pub fn place(core: *Core) Allocator.Error!void {
    const store = &core.scrollbars;
    const gpa = core.gpa;
    const views = core.views.slice();
    const now = nanosOf(core.now);
    store.records.clearRetainingCapacity();
    store.shown.clearRetainingCapacity();
    try store.records.ensureTotalCapacity(gpa, 4 * store.bars.count());
    try store.shown.ensureTotalCapacity(gpa, store.bars.count());
    var i = store.bars.count();
    while (i > 0) {
        i -= 1;
        const key = store.bars.keys()[i];
        const bar = &store.bars.values()[i];
        const is_dragged = isDragged(core, key);
        bar.opacity = opacityAt(bar, is_dragged, now);
        const is_mounted = bar.view < views.len and views.items(.key)[bar.view] == bar.view_key and core.by_key.get(bar.view_key) == bar.view;
        const clip = if (is_mounted) clipOf(&views.items(.tape)[bar.view], key, &bar.clip) else null;
        if (bar.opacity == 0 or clip == null) {
            store.bars.swapRemoveAt(i);
            continue;
        }
        const tape = &views.items(.tape)[bar.view];
        const entry = barredOf(tape, clip.?);
        if (visibility.isHiddenIn(core, bar.view, entry.node)) continue;
        const segment_index = views.items(.segment)[bar.view];
        const run = runOf(&core.scene.segments.items[segment_index], entry) orelse continue;
        // A render since may have asked for none.
        if (entry.scrollbar == .none) continue;
        const sizes: Sizes = .of(entry.scrollbar);
        const colors = colorsOf(core, bar.view, entry.node, key);
        const platform: Platform = .of(core, bar.view, entry.node);
        const thumb_color = colors.thumb orelse platform.thumb;
        const track_color = colors.track orelse platform.track;
        const first: u32 = @intCast(store.records.items.len);
        for ([_]Axis{ .vertical, .horizontal }) |axis| {
            const placed = placedOf(entry, axis, sizes, bar.is_hovered or is_dragged) orelse continue;
            const radius = @min(placed.track.w, placed.track.h) / 2;
            if (bar.is_hovered or is_dragged) store.records.appendAssumeCapacity(.quad(.{ .rect = placed.track, .background = track_color, .corner_radii = .all(radius) }));
            store.records.appendAssumeCapacity(.quad(.{ .rect = placed.thumb, .background = thumb_color, .corner_radii = .all(radius) }));
        }
        const len: u32 = @as(u32, @intCast(store.records.items.len)) - first;
        if (len == 0) continue;
        store.shown.appendAssumeCapacity(.{ .segment = segment_index, .run = run, .first = first, .len = len, .opacity = bar.opacity });
    }
    if (store.bars.count() == 0) {
        core.after_paint.has_bars = false;
        sweep(core);
    }
    try scene.setBars(&core.scene, gpa, &store.records, &store.shown);
}

/// The index in `tape.clips` of the clip whose key is `key`, looking first
/// at `hint`, which it moves to where the clip stands now, or null when
/// the tape no longer has it.
fn clipOf(tape: *const Tape, key: Tape.Key, hint: *u32) ?u32 {
    const clips = tape.clips.items;
    if (hint.* < clips.len and clips[hint.*].key == key) return hint.*;
    for (clips, 0..) |clip, i| {
        if (clip.key != key) continue;
        hint.* = @intCast(i);
        return hint.*;
    }
    return null;
}

/// The run of `segment` that paint made for `clip`: the one cut by the
/// clip's rectangle and moved by its offset.
fn runOf(segment: *const scene.Segment, clip: Tape.Clip) ?u32 {
    for (segment.clips.items, 0..) |run, i| {
        if (std.meta.eql(run.rect, clip.rect)) return @intCast(i);
    }
    return null;
}

/// The scroll container the pointer is over, innermost first, with where
/// the pointer falls in its padding box.
const Over = struct {
    view: u32,
    clip: u32,
    /// The pointer, from the top-left corner of the clip's rectangle.
    at: Point,
};

/// The innermost scroll container under the pointer at `point`. It hit
/// tests for scroll containers alone, as `Pointer.scroll` does, since the
/// elements `Pointer.refresh` finds start at one that takes the pointer,
/// and what a container holds may take none.
fn overAt(core: *const Core, point: Point) ?Over {
    const top = hit.find(core, point, .{ .scrolls = true }) orelse return null;
    const tape = &core.views.items(.tape)[top.view];
    const node = tape.targets.items[top.target].node;
    const clip = tape.clipOf(node) orelse return null;
    const inside = hit.pointInElement(core, top.view, node, point) orelse return null;
    const rect = tape.nodes.items(.rect)[node];
    const entry = tape.clips.items[clip];
    return .{ .view = top.view, .clip = clip, .at = .{ .x = inside.x - (entry.rect.x - rect.x), .y = inside.y - (entry.rect.y - rect.y) } };
}

/// The axis whose edge the pointer at `at`, inside `clip`, is near, of an
/// axis along which the clip scrolls and its content overflows.
fn nearAxis(clip: Tape.Clip, at: Point) ?Axis {
    const limit = clip.limit();
    if (at.x < 0 or at.y < 0 or at.x > clip.rect.w or at.y > clip.rect.h) return null;
    if (clip.scroll.isVertical() and limit.y > 0 and at.x >= clip.rect.w - near) return .vertical;
    if (clip.scroll.isHorizontal() and limit.x > 0 and at.y >= clip.rect.h - near) return .horizontal;
    return null;
}

/// The pointer moved to `to`, or left the window when `to` is null, in a
/// window that has a scroll container. A move while a thumb is dragged
/// moves its container and reaches no element. Any other reaches the
/// elements as `Pointer.move` has it, and then shows the bars of the
/// container it moves over, and widens the bar whose edge it is near.
pub fn move(core: *Core, to: ?Point) Allocator.Error!void {
    const store = &core.scrollbars;
    if (store.drag) |drag| {
        if (to) |point| dragTo(core, drag, point);
        return;
    }
    try Pointer.move(core, to);
    const over = if (to) |point| overAt(core, point) else null;
    if (over == null and to != null and hit.isBlind(core)) return;
    unhover(core, if (over) |found| core.views.items(.tape)[found.view].clips.items[found.clip].key else null);
    const found = over orelse return;
    const entry = barredOf(&core.views.items(.tape)[found.view], found.clip);
    if (entry.limit().x == 0 and entry.limit().y == 0) return;
    show(core, found.view, found.clip);
    const bar = store.bars.getPtr(entry.key) orelse return;
    const is_near = nearAxis(entry, found.at) != null;
    if (bar.is_hovered != is_near) core.is_stale = true;
    bar.is_hovered = is_near;
}

/// The pointer left the window, which reaches the elements as
/// `Pointer.leave` has it, and narrows the bar it was near, which fades
/// from now. A thumb that is dragged stays held.
pub fn leave(core: *Core) Allocator.Error!void {
    try Pointer.leave(core);
    if (core.scrollbars.drag == null) unhover(core, null);
}

/// Narrows each bar the pointer was near but that of the container whose
/// key is `kept`, which then fades from now.
fn unhover(core: *Core, kept: ?Tape.Key) void {
    const now = nanosOf(core.now);
    for (core.scrollbars.bars.keys(), core.scrollbars.bars.values()) |key, *bar| {
        if (!bar.is_hovered or key == kept) continue;
        bar.is_hovered = false;
        bar.shown_at = now;
        core.is_stale = true;
    }
}

/// Button `button` went down at `at`. A press of the left button near the
/// edge of a container whose bar the pointer widened pages it toward the
/// pointer when it misses the thumb, and starts a drag of the thumb when it
/// lands on it. Returns whether the bar took the press, which then reaches
/// no element.
pub fn press(core: *Core, at: Point, button: input.Event.Button) bool {
    if (button != .left) return false;
    const found = overAt(core, at) orelse return false;
    const tape = &core.views.items(.tape)[found.view];
    const entry = barredOf(tape, found.clip);
    const bar = core.scrollbars.bars.getPtr(entry.key) orelse return false;
    if (!bar.is_hovered) return false;
    const axis = nearAxis(entry, found.at) orelse return false;
    const placed = placedOf(entry, axis, .of(entry.scrollbar), true) orelse return false;
    const local: Point = .{ .x = entry.rect.x + found.at.x, .y = entry.rect.y + found.at.y };
    const along = if (axis == .vertical) local.y else local.x;
    const thumb_start = if (axis == .vertical) placed.thumb.y else placed.thumb.x;
    const thumb_end = thumb_start + (if (axis == .vertical) placed.thumb.h else placed.thumb.w);
    if (along >= thumb_start and along <= thumb_end) {
        core.scrollbars.drag = .{
            .key = entry.key,
            .axis = axis,
            .start = if (axis == .vertical) at.y else at.x,
            .offset = if (axis == .vertical) entry.offset.y else entry.offset.x,
        };
        core.is_stale = true;
        return true;
    }
    // A page is what the container shows, as GTK's page increment is.
    var offset = entry.offset;
    const page = if (axis == .vertical) entry.rect.h else entry.rect.w;
    const sign: f32 = if (along < thumb_start) -1 else 1;
    if (axis == .vertical) offset.y += sign * page else offset.x += sign * page;
    _ = core.scrollTo(found.view, found.clip, offset);
    return true;
}

/// Moves the container of the thumb that `drag` holds as far as the pointer
/// at `point` moved the thumb along its track.
fn dragTo(core: *Core, drag: Drag, point: Point) void {
    const index = indexOf(core, drag.key) orelse return;
    const tape = &core.views.items(.tape)[index.view];
    const entry = barredOf(tape, index.clip);
    const placed = placedOf(entry, drag.axis, .of(entry.scrollbar), true) orelse return;
    const limit = entry.limit();
    const room = if (drag.axis == .vertical) placed.track.h - placed.thumb.h else placed.track.w - placed.thumb.w;
    if (room <= 0) return;
    const moved = (if (drag.axis == .vertical) point.y else point.x) - drag.start;
    var offset = entry.offset;
    if (drag.axis == .vertical) offset.y = drag.offset + (moved * limit.y / room) else offset.x = drag.offset + (moved * limit.x / room);
    _ = core.scrollTo(index.view, index.clip, offset);
}

/// Where the container whose key is `key` stands, by the bar the window
/// keeps for it.
fn indexOf(core: *Core, key: Tape.Key) ?struct { view: u32, clip: u32 } {
    const bar = core.scrollbars.bars.getPtr(key) orelse return null;
    const views = core.views.slice();
    if (bar.view >= views.len or views.items(.key)[bar.view] != bar.view_key) return null;
    const clip = clipOf(&views.items(.tape)[bar.view], key, &bar.clip) orelse return null;
    return .{ .view = bar.view, .clip = clip };
}

/// Button `button` went up at `at`. Ends the drag of a thumb, and returns
/// whether there was one, which then took the release. The elements under
/// the pointer then hear where it is, which they did not while it dragged.
pub fn release(core: *Core, at: Point, button: input.Event.Button) Allocator.Error!bool {
    if (button != .left) return false;
    const drag = core.scrollbars.drag orelse return false;
    core.scrollbars.drag = null;
    if (core.scrollbars.bars.getPtr(drag.key)) |bar| bar.shown_at = nanosOf(core.now);
    core.is_stale = true;
    scroll.noteEnd(core);
    try move(core, at);
    return true;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// Ten rows of 30 in a container 100 high at the top of a window 120 wide,
/// which scrolls them by 200 at most.
const Listed = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        runs: u32 = 0,
        look: Look = .{},
        /// An offset the body scrolls the container to at each render.
        pinned: ?f32 = null,
    };

    pub fn render(_: *Listed, ui: *Ui, props: Props) !void {
        props.state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        ui.styleScrollbar(props.state.look);
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x336699), .classes = comptime &.{.named("row")} }));
        if (props.state.pinned) |y| ui.scrollTo(list, .{ .y = y });
    }
};

const listed: Harness.Target = .{ .id = .named("list") };

fn openListed(harness: *Harness, state: *Listed.State) !*Harness.Driver {
    return harness.openWindow(Listed, .{ .state = state }, .{ .size = .{ .w = 120, .h = 120 } });
}

/// A record of a bar as a test expects it.
const Expected = struct {
    rect: Rect,
    opacity: f32 = 1,
    color: ?Color = null,
};

fn expectBars(driver: *const Harness.Driver, expected: []const Expected) !void {
    const bars = try driver.window.renderer.bars(testing.allocator);
    defer testing.allocator.free(bars);
    try testing.expectEqual(expected.len, bars.len);
    for (expected, bars) |wanted, bar| {
        try testing.expectEqual(wanted.rect, bar.record.rect);
        try testing.expectApproxEqAbs(wanted.opacity, bar.opacity, 0.001);
        if (wanted.color) |color| try testing.expectEqual(color, bar.record.color);
    }
}

/// That the last action ran no body, laid nothing out, painted no segment
/// and allocated nothing.
fn expectNoWork(driver: *const Harness.Driver) !void {
    const frame = driver.lastFrame();
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.stats.layouts);
    try testing.expectEqual(0, frame.stats.segments_painted);
    try testing.expectEqual(0, frame.allocated_bytes);
}

test "a scroll shows a bar over its container, which fades out a second later, and runs no body and allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Listed.State = .{};
    const driver = try openListed(&harness, &state);
    try expectBars(driver, &.{});

    try driver.scroll(listed, .{ .y = 50 });
    // The thumb is 40 long, its least, on a track of 96, and a quarter of
    // the way down it, by 14, as the container is a quarter of the way.
    const thumb: Rect = .{ .x = 114, .y = 16, .w = 4, .h = 40 };
    try expectBars(driver, &.{.{ .rect = thumb, .color = Platform.light.thumb }});
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try driver.scroll(listed, .{ .y = 50 });
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 30, .w = 4, .h = 40 } }});
    try expectNoWork(driver);

    // It shows whole for a second, which draws nothing.
    try harness.advance(.fromMilliseconds(900));
    try testing.expectEqual(0, driver.lastFrame().frames);
    // Then it fades over a quarter of a second, a frame at a time.
    for ([_]f32{ 0.6, 0.2 }, [_]i64{ 200, 100 }) |opacity, step| {
        try harness.advance(.fromMilliseconds(step));
        try testing.expectEqual(1, driver.lastFrame().frames);
        try expectNoWork(driver);
        try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 30, .w = 4, .h = 40 }, .opacity = opacity }});
    }
    try harness.advance(.fromMilliseconds(100));
    try expectNoWork(driver);
    try expectBars(driver, &.{});
    try testing.expectEqual(1, state.runs);

    try driver.scroll(listed, .{ .y = -100 });
    try expectNoWork(driver);
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 2, .w = 4, .h = 40 } }});
}

test "a body that moves its container shows the bar, and one that leaves it where it stands shows none" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Listed.State = .{ .pinned = 50 };
    const driver = try openListed(&harness, &state);
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 16, .w = 4, .h = 40 } }});
    try harness.advance(.fromMilliseconds(1300));
    try expectBars(driver, &.{});
    driver.window.core.invalidate(Core.root);
    try driver.settle();
    try testing.expectEqual(2, state.runs);
    try expectBars(driver, &.{});
    state.pinned = 100;
    driver.window.core.invalidate(Core.root);
    try driver.settle();
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 30, .w = 4, .h = 40 } }});
}

test "the pointer near the edge widens the bar and shows its track, and a press on the track pages" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Listed.State = .{};
    const driver = try openListed(&harness, &state);
    try driver.moveTo(.{ .x = 60, .y = 80 });
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 2, .w = 4, .h = 40 } }});
    try driver.moveTo(.{ .x = 116, .y = 80 });
    try expectBars(driver, &.{
        .{ .rect = .{ .x = 110, .y = 2, .w = 8, .h = 96 }, .color = Platform.light.track },
        .{ .rect = .{ .x = 110, .y = 2, .w = 8, .h = 40 }, .color = Platform.light.thumb },
    });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);

    const at: Point = .{ .x = 116, .y = 80 };
    try driver.act(&.{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(Point{ .y = 100 }, try driver.scrollOffset(listed));
    try expectBars(driver, &.{
        .{ .rect = .{ .x = 110, .y = 2, .w = 8, .h = 96 } },
        .{ .rect = .{ .x = 110, .y = 30, .w = 8, .h = 40 } },
    });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(1, state.runs);

    try driver.leave();
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 30, .w = 4, .h = 40 } }});
    try harness.advance(.fromMilliseconds(1300));
    try expectBars(driver, &.{});
}

test "a bar stays wide while the pointer moves along it over rows whose hover asks for a layout" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Listed.State = .{};
    const driver = try harness.openWindow(Listed, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 120 }, .sheet = ".row:hover { padding-left: 1px }" });
    // The first move onto a row asks for the layout, and the next finds the bar.
    for ([_]f32{ 10, 12, 50, 80 }, 0..) |y, turn| {
        try driver.moveTo(.{ .x = 116, .y = y });
        if (turn == 0) continue;
        try expectBars(driver, &.{
            .{ .rect = .{ .x = 110, .y = 2, .w = 8, .h = 96 } },
            .{ .rect = .{ .x = 110, .y = 2, .w = 8, .h = 40 } },
        });
    }
}

test "a drag of the thumb scrolls its container, keeps the bar while it holds, and runs no body and lays out nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Listed.State = .{};
    const driver = try openListed(&harness, &state);
    const on_thumb: Point = .{ .x = 116, .y = 20 };
    try driver.act(&.{
        .{ .pointer_move = on_thumb },
        .{ .pointer_button = .{ .position = on_thumb, .button = .left, .pressed = true } },
    });
    // The thumb has 56 to move along, and the container 200, so 28 is half.
    try driver.moveTo(.{ .x = 100, .y = 48 });
    try testing.expectEqual(Point{ .y = 100 }, try driver.scrollOffset(listed));
    try expectNoWork(driver);
    try harness.advance(.fromSeconds(2));
    try expectBars(driver, &.{
        .{ .rect = .{ .x = 110, .y = 2, .w = 8, .h = 96 } },
        .{ .rect = .{ .x = 110, .y = 30, .w = 8, .h = 40 } },
    });
    try driver.moveTo(.{ .x = 100, .y = 400 });
    try testing.expectEqual(Point{ .y = 200 }, try driver.scrollOffset(listed));
    try driver.release();
    try testing.expectEqual(1, state.runs);
    try expectBars(driver, &.{.{ .rect = .{ .x = 114, .y = 58, .w = 4, .h = 40 } }});
    try harness.advance(.fromMilliseconds(1300));
    try expectBars(driver, &.{});
}

test "scrollbar-width none shows no bar though the container scrolls, and thin and scrollbar-color draw as they ask" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Listed.State = .{ .look = .{ .width = .none } };
    const driver = try openListed(&harness, &state);
    try driver.scroll(listed, .{ .y = 50 });
    try testing.expectEqual(Point{ .y = 50 }, try driver.scrollOffset(listed));
    try driver.moveTo(.{ .x = 116, .y = 80 });
    try expectBars(driver, &.{});

    const red: Color = .rgb(0xff0000);
    const green: Color = .rgb(0x00ff00);
    state.look = .{ .width = .thin, .thumb = red, .track = green };
    driver.window.invalidate();
    try driver.settle();
    try driver.moveTo(.{ .x = 117, .y = 80 });
    // A thin bar is 6 wide near the edge, or 3 away from it, with a thumb
    // of 32 at least, a quarter of the way down its track of 96.
    try expectBars(driver, &.{
        .{ .rect = .{ .x = 112, .y = 2, .w = 6, .h = 96 }, .color = green },
        .{ .rect = .{ .x = 112, .y = 18, .w = 6, .h = 32 }, .color = red },
    });
    try driver.moveTo(.{ .x = 60, .y = 80 });
    try expectBars(driver, &.{.{ .rect = .{ .x = 115, .y = 18, .w = 3, .h = 32 }, .color = red }});

    state.look = .{};
    driver.window.invalidate();
    try driver.settle();
    try driver.scroll(listed, .{ .y = 1 });
    const bars = try driver.window.renderer.bars(testing.allocator);
    defer testing.allocator.free(bars);
    try testing.expectEqual(1, bars.len);
    try testing.expectEqual(Platform.light.thumb, bars[0].record.color);
    try testing.expectEqual(4, bars[0].record.rect.w);
}

/// Ten rows of 30 in a container 100 high, as `Listed` declares them, with
/// classes that a sheet styles, inside an element that a sheet styles too.
const Classed = struct {
    pub const Props = struct {};

    pub fn render(_: *Classed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = &.{.named("outer")}, .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scroll(.{ .id = .named("list"), .classes = &.{.named("list")}, .width = .fill, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x336699) }));
    }
};

test "a sheet sets a container's scrollbar-width and its gutter, and its scrollbar-color, which the container inherits" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Classed, .{}, .{ .size = .{ .w = 120, .h = 120 }, .sheet =
        \\.outer { scrollbar-color: #ff0000 #00ff00 }
        \\.list { scrollbar-width: thin; scrollbar-gutter: stable }
    });
    // A stable gutter keeps the room of a thin bar, 6 wide and 2 from each
    // edge, at the container's right edge, where the rows stop.
    try testing.expectEqual(120 - gutterOf(.thin), (try driver.find(.{ .id = .index(0) })).rect.w);
    try driver.scroll(listed, .{ .y = 50 });
    try driver.moveTo(.{ .x = 117, .y = 80 });
    // The thin bar draws as `Ui.styleScrollbar` would draw it, in the colors
    // the element around the container gives.
    try expectBars(driver, &.{
        .{ .rect = .{ .x = 112, .y = 2, .w = 6, .h = 96 }, .color = .rgb(0x00ff00) },
        .{ .rect = .{ .x = 112, .y = 18, .w = 6, .h = 32 }, .color = .rgb(0xff0000) },
    });

    // A sheet whose bar is none keeps no gutter and shows no bar.
    try driver.window.setSheet(".list { scrollbar-width: none; scrollbar-gutter: stable both-edges }", null);
    try driver.settle();
    try testing.expectEqual(120, (try driver.find(.{ .id = .index(0) })).rect.w);
    try driver.scroll(listed, .{ .y = 10 });
    try expectBars(driver, &.{});

    // `both-edges` keeps the room at the left too, and with no color set the
    // bar takes zui's.
    try driver.window.setSheet(".list { scrollbar-gutter: both-edges stable }", null);
    try driver.settle();
    const row = try driver.find(.{ .id = .index(0) });
    try testing.expectEqual(gutterOf(.auto), row.rect.x);
    try testing.expectEqual(120 - 2 * gutterOf(.auto), row.rect.w);
    try driver.moveTo(.{ .x = 60, .y = 80 });
    try driver.scroll(listed, .{ .y = 10 });
    const bars = try driver.window.renderer.bars(testing.allocator);
    defer testing.allocator.free(bars);
    try testing.expectEqual(1, bars.len);
    try testing.expectEqual(Platform.light.thumb, bars[0].record.color);
}

/// A box named `list` of the class of that name, with a child as wide as its
/// content box.
const Sized = struct {
    pub const Props = struct {};

    pub fn render(_: *Sized, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .id = .named("list"), .classes = &.{.named("list")} });
        defer ui.close(list);
        ui.close(ui.open(.{ .id = .index(0), .width = .fill, .height = .{ .fixed = 30 } }));
    }
};

test "a stable gutter takes its room from the content of a box as wide as its content box (css-overflow-3 §3.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sized, .{}, .{ .size = .{ .w = 200, .h = 120 }, .sheet =
        \\.list { box-sizing: content-box; width: 80px; padding: 5px; overflow: auto; scrollbar-gutter: stable }
    });
    try testing.expectEqual(90, (try driver.find(listed)).rect.w);
    try testing.expectEqual(80 - gutterOf(.auto), (try driver.find(.{ .id = .index(0) })).rect.w);
}

test "a bar of scrollbar-color auto takes the platform's colors by the color scheme of its container" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Classed, .{}, .{ .size = .{ .w = 120, .h = 120 }, .sheet = ".outer { color-scheme: light dark }" });
    try driver.moveTo(.{ .x = 116, .y = 80 });
    const track: Rect = .{ .x = 110, .y = 2, .w = 8, .h = 96 };
    const thumb: Rect = .{ .x = 110, .y = 2, .w = 8, .h = 40 };
    const light = [_]Expected{ .{ .rect = track, .color = Platform.light.track }, .{ .rect = thumb, .color = Platform.light.thumb } };
    const dark = [_]Expected{ .{ .rect = track, .color = Platform.dark.track }, .{ .rect = thumb, .color = Platform.dark.thumb } };
    try expectBars(driver, &light);

    // A bar that shows follows the desktop's scheme, and runs no body.
    driver.window.setDesktopPreferences(.{ .color_scheme = .dark });
    try driver.settle();
    try expectBars(driver, &dark);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);

    // The container's own scheme wins over the one around it, and a sheet
    // that names none is light whatever the desktop's is.
    try driver.window.setSheet(".outer { color-scheme: dark } .list { color-scheme: light }", null);
    try driver.settle();
    try expectBars(driver, &light);
    try driver.window.setSheet(".outer { color-scheme: dark }", null);
    try driver.settle();
    try expectBars(driver, &dark);
    try driver.window.setSheet(".outer { color: white }", null);
    try driver.settle();
    try expectBars(driver, &light);
}
