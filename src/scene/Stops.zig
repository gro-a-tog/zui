//! The records of an item at which a renderer that plans the scene's effect
//! groups stops, in order. Only a segment that has groups holds their marks,
//! so in any other the walk goes to the records of the 3D contexts that draw
//! something into a group around the item, and reads no other.

const Stops = @This();

const std = @import("std");
const PlaneGroups = @import("PlaneGroups.zig");
const scenes = @import("../scene.zig");
const Context = scenes.Context;

/// The next record, where the walk stops at each, and the item's end.
at: u32,
end: u32,
/// The contexts left, by their records, where the walk stops at those alone.
contexts: []const Context,
is_every: bool,

/// The stops of `item`, which is drawn into a group with `is_inside`. A
/// scene with a video stops at every record inside a group, since nothing
/// but its record tells where a video is drawn.
pub fn init(scene: *const scenes.Scene, item: scenes.DrawItem, is_inside: bool) Stops {
    const has_marks = PlaneGroups.hasGroups(scene, item.segment);
    var stops: Stops = .{ .at = item.first, .end = item.first + item.len, .contexts = &.{}, .is_every = has_marks };
    if (has_marks or !is_inside) return stops;
    stops.is_every = scene.videos.entries.items.len != 0;
    if (item.segment < scene.spatial.items.len) {
        // Paint adds a context as it writes its record, so they are sorted.
        const contexts = scene.spatial.items[item.segment].contexts.items;
        stops.contexts = contexts[std.sort.lowerBound(Context, contexts, item.first, orderRecord)..];
    }
    return stops;
}

/// The segment's index of the next record to stop at, or null at the end.
pub fn next(stops: *Stops) ?u32 {
    if (stops.is_every) {
        if (stops.at == stops.end) return null;
        defer stops.at += 1;
        return stops.at;
    }
    for (stops.contexts, 1..) |context, seen| {
        if (context.record >= stops.end) break;
        if (!(context.box.w > 0)) continue;
        stops.contexts = stops.contexts[seen..];
        return context.record;
    }
    stops.contexts = &.{};
    return null;
}

fn orderRecord(record: u32, context: Context) std.math.Order {
    return std.math.order(record, context.record);
}
