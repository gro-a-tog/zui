//! What stays where it shows while the content of a scroll container changes
//! (css-scroll-anchoring-1), for a container whose blocks start at its right or
//! its bottom. Such a container keeps its distance from there, so content that
//! comes in at its start would move what a reader has scrolled to.

const std = @import("std");
const Allocator = std.mem.Allocator;
const flows = @import("../layout/flows.zig");
const geometry = @import("../geometry.zig");
const position = @import("../layout/position.zig");
const scroll = @import("../scroll.zig");
const scroll_origin = @import("../layout/scroll_origin.zig");
const Core = @import("../Window.zig");
const Tape = @import("../Tape.zig");
const Origin = scroll_origin.Origin;

/// Where the last layout put an element inside a container, along the axis of
/// the container's blocks.
pub const Place = struct {
    /// The key of its view.
    view: Tape.Key,
    key: Tape.Key,
    /// From the left or the top of what the container holds.
    start: f32,
    length: f32,
    /// How many of the places after this one are of what the element holds.
    inside: u32 = 0,
};

/// Which places are of what one container holds.
pub const Range = struct { start: u32 = 0, end: u32 = 0 };

/// The element that stays, and how far the start of its blocks shows from that
/// of its container.
pub const Held = struct { key: Tape.Key, at: f32 };

/// The stretch of what a container holds that shows along its blocks.
const Port = struct {
    offset: f32,
    length: f32,
    /// Whether its blocks follow each other leftward.
    is_leftward: bool,

    fn of(origin: *const Origin, clip: *const Tape.Clip, size: geometry.Size) Port {
        const is_across = origin.mode.isVertical();
        return .{
            .offset = if (is_across) clip.offset.x else clip.offset.y,
            .length = if (is_across) size.w else size.h,
            .is_leftward = is_across and flows.isReversed(origin.mode, false, .horizontal_tb)[0],
        };
    }

    fn shows(port: Port, place: *const Place) bool {
        return place.start < port.offset + port.length and place.start + place.length > port.offset;
    }

    fn holds(port: Port, place: *const Place) bool {
        return place.start >= port.offset and place.start + place.length <= port.offset + port.length;
    }

    fn placeOf(port: Port, place: *const Place) f32 {
        return if (port.is_leftward) place.start + place.length - port.offset - port.length else place.start - port.offset;
    }
};

/// Chooses what stays in each container of `tape` that is scrolled away from
/// its start, before the first layout of a frame, by the places of the last.
pub fn hold(core: *const Core, tape: *const Tape) void {
    const own = tape.layout_scratch.?.scrolls().?;
    const is_again = own.frame == core.frame;
    own.frame = core.frame;
    for (own.origins.items) |*origin| {
        const last = own.lastOf(origin.key) orelse continue;
        if (is_again) {
            origin.held = last.held;
            continue;
        }
        const port: Port = .of(origin, &tape.clips.items[tape.clipOf(origin.node).?], last.port);
        const start = alongBlocks(origin, last.shift);
        if (start == 0 or @abs(port.offset - start) < 0.5) continue;
        const place = choose(core, own.places.items[last.places.start..last.places.end], port) orelse continue;
        origin.held = .{ .key = place.key, .at = port.placeOf(place) };
    }
}

/// Moves the offset of each container of view `index` to where what `hold`
/// chose shows as before, and notes the places of this layout for the next.
/// The views inside are laid out.
pub fn keep(core: *Core, index: u32) Allocator.Error!void {
    const tape = &core.views.items(.tape)[index];
    const own = tape.layout_scratch.?.scrolls().?;
    own.places.clearRetainingCapacity();
    for (own.origins.items) |*origin| {
        const clip = &tape.clips.items[tape.clipOf(origin.node).?];
        if (alongBlocks(origin, origin.shift) != 0 and clip.list == null) {
            const box = position.paddingBoxOf(tape, origin.node);
            const is_across = origin.mode.isVertical();
            var notes: Notes = .init(core, index, &own.places, is_across);
            const first: u32 = @intCast(own.places.items.len);
            try notes.inside(origin.node, if (is_across) -box.x else -box.y);
            origin.places = .{ .start = first, .end = @intCast(own.places.items.len) };
            origin.port = .{ .w = box.w, .h = box.h };
            if (origin.held) |held| for (own.places.items[first..]) |*place| {
                if (place.key != held.key) continue;
                const by = Port.of(origin, clip, origin.port).placeOf(place) - held.at;
                const moved = if (is_across) &origin.moved.x else &origin.moved.y;
                const offset = if (is_across) &clip.offset.x else &clip.offset.y;
                moved.* += by;
                offset.* += by;
                break;
            };
        }
        if (origin.moved.x != 0 or origin.moved.y != 0) scroll.shift(core, origin.key, origin.moved);
    }
    if (own.opened.items.len != 0) scroll.hidden.arrive(core, index);
}

fn alongBlocks(origin: *const Origin, point: geometry.Point) f32 {
    return if (origin.mode.isVertical()) point.x else point.y;
}

/// The first of `places` that shows whole in `port`, or shows in part and
/// holds none that shows, of the elements that the next layout has too.
fn choose(core: *const Core, places: []const Place, port: Port) ?*const Place {
    var found: ?*const Place = null;
    var rest = places;
    while (rest.len != 0) {
        const place = &rest[0];
        if (!port.shows(place)) {
            rest = rest[1 + place.inside ..];
            continue;
        }
        rest = rest[1..];
        if (!isDeclared(core, place)) continue;
        found = place;
        if (port.holds(place)) break;
        rest = rest[0..place.inside];
    }
    return found;
}

fn isDeclared(core: *const Core, place: *const Place) bool {
    const index = core.by_key.get(place.view) orelse return false;
    return std.mem.findScalar(Tape.Key, core.views.items(.tape)[index].nodes.items(.key), place.key) != null;
}

/// Notes the places of the elements of one view, and of the views inside it.
const Notes = struct {
    core: *const Core,
    places: *std.ArrayList(Place),
    is_across: bool,
    index: u32,
    tape: *const Tape,
    displayed: Tape.DisplayedWalk,

    fn init(core: *const Core, index: u32, places: *std.ArrayList(Place), is_across: bool) Notes {
        const tape = &core.views.items(.tape)[index];
        return .{ .core = core, .places = places, .is_across = is_across, .index = index, .tape = tape, .displayed = .init(tape) };
    }

    /// Notes what element `n` holds. `from` is where the view starts in what
    /// the container holds.
    fn inside(notes: *Notes, n: u32, from: f32) Allocator.Error!void {
        const ends = notes.tape.nodes.items(.end);
        var child = notes.displayed.from(n + 1);
        while (child < ends[n]) : (child = notes.displayed.from(ends[child])) try notes.element(child, from);
    }

    fn element(notes: *Notes, n: u32, from: f32) Allocator.Error!void {
        const nodes = notes.tape.nodes.slice();
        // One out of flow, or one that sticks, does not stand for the content.
        // A view that declares no position is laid out without notes of any.
        if (notes.tape.declaredPositions().len != 0) switch (notes.tape.positionScratch().?.positionOf(n)) {
            .static, .relative => {},
            .absolute, .fixed, .sticky, .anchored => return,
        };
        const views = notes.core.views.slice();
        const rect = nodes.items(.rect)[n];
        const start = from + if (notes.is_across) rect.x else rect.y;
        const at = notes.places.items.len;
        try notes.places.append(notes.core.gpa, .{
            .view = views.items(.key)[notes.index],
            .key = nodes.items(.key)[n],
            .start = start,
            .length = if (notes.is_across) rect.w else rect.h,
        });
        try notes.inside(n, from);
        if (nodes.items(.kind)[n] == .slot) {
            const child = nodes.items(.payload)[n];
            // A body that failed in a mount leaves a slot that names no view.
            if (child != Core.root and child < views.len and views.items(.parent)[child] == notes.index and views.items(.tape)[child].nodes.len != 0) {
                const padding = nodes.items(.layout)[n].padding;
                var held: Notes = .init(notes.core, child, notes.places, notes.is_across);
                try held.element(held.displayed.from(0), start + if (notes.is_across) padding.left else padding.top);
            }
        }
        notes.places.items[at].inside = @intCast(notes.places.items.len - at - 1);
    }
};
