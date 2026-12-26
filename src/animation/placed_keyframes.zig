//! The keyframes that stand at a point of a named range of their animation's
//! timeline, as `entry 0%` of CSS's `@keyframes` does (scroll-animations-1,
//! appendix A), put where the range is once a layout found it.
//! `std.sort.insertion` keeps the order of keyframes at one offset.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../animation.zig");
const ranges = @import("timeline_ranges.zig");
const style = @import("../style.zig");

/// The placed keyframes of a window's animations, by the key of each.
pub const Store = struct {
    map: std.array_hash_map.Auto(animation.Key, *Placed) = .empty,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        for (store.map.values()) |placed| placed.destroy(gpa);
        store.map.deinit(gpa);
        store.* = undefined;
    }

    /// Whether the animation `key`, which runs through `keyframes`, declares
    /// `declared` and has its keyframes in place.
    pub noinline fn isPlacing(store: *const Store, key: animation.Key, keyframes: *const style.Keyframes, declared: *const style.Keyframes) bool {
        const placed = store.map.get(key) orelse return false;
        return keyframes == &placed.keyframes and placed.declared == declared;
    }

    /// The keyframes of the animation `key`, which declares `declared`, where
    /// the last layout put them, or null when it put none of these there.
    pub fn keyframesOf(store: *const Store, key: animation.Key, declared: *const style.Keyframes) ?*const style.Keyframes {
        const placed = store.map.get(key) orelse return null;
        return if (placed.declared == declared) &placed.keyframes else null;
    }

    /// Where the ranges of the timeline of the animation `key` are, or null
    /// when none of its keyframes names one.
    pub fn placementOf(store: *const Store, key: animation.Key) ?*const Placement {
        const placed = store.map.get(key) orelse return null;
        return &placed.placement;
    }

    /// Puts the keyframes of `keyframed`, the animation `key`, where the
    /// ranges `spans` of its timeline are beside its `extent`, of which a delay
    /// takes the share `delay`. Returns whether they stand elsewhere than they
    /// did.
    pub fn place(store: *Store, gpa: Allocator, key: animation.Key, keyframed: *animation.Keyframed, spans: *const ranges.Spans, extent: *const ranges.Extent, delay: f64) Allocator.Error!bool {
        const found = store.map.get(key);
        const was_placed = if (found) |placed| keyframed.keyframes == &placed.keyframes else false;
        const declared = if (was_placed) found.?.declared orelse return false else keyframed.keyframes;
        if (!isRanged(declared)) return false;
        const placed = found orelse added: {
            try store.map.ensureUnusedCapacity(gpa, 1);
            const added = try gpa.create(Placed);
            added.* = .{ .declared = null, .placement = undefined };
            store.map.putAssumeCapacityNoClobber(key, added);
            break :added added;
        };
        placed.is_seen = true;
        const is_same = placed.declared == declared and std.meta.eql(placed.placement.spans, spans.*) and
            std.meta.eql(placed.placement.extent, extent.*) and placed.placement.delay == delay;
        if (!is_same) {
            try placed.frames.ensureTotalCapacity(gpa, declared.frames.len);
            placed.placement = .{ .spans = spans.*, .extent = extent.*, .delay = delay, .count = if (placed.declared == null) 1 else placed.placement.count +% 1 };
            placed.declared = declared;
            placed.frames.clearRetainingCapacity();
            for (declared.frames) |*frame| {
                const offset = placed.placement.offsetOf(frame.range, frame.offset) orelse continue;
                const copy = placed.frames.addOneAssumeCapacity();
                copy.* = frame.*;
                copy.offset = offset;
            }
            std.sort.insertion(style.Keyframe, placed.frames.items, {}, isBefore);
            placed.keyframes = .{ .name = declared.name, .frames = placed.frames.items };
        }
        if (is_same and was_placed) return false;
        keyframed.runThrough(&placed.keyframes);
        return true;
    }

    /// Frees the keyframes of every animation that `place` did not reach since
    /// the last call.
    pub fn sweep(store: *Store, gpa: Allocator) void {
        var i = store.map.count();
        while (i > 0) {
            i -= 1;
            const placed = store.map.values()[i];
            if (placed.is_seen) {
                placed.is_seen = false;
                continue;
            }
            store.map.swapRemoveAt(i);
            placed.destroy(gpa);
        }
    }

    /// Forgets which keyframes the animations declared, whose sheet goes.
    pub fn forgetDeclared(store: *Store) void {
        for (store.map.values()) |placed| placed.declared = null;
    }
};

const Placed = struct {
    /// What the animation declares, or null where that is gone.
    declared: ?*const style.Keyframes,
    keyframes: style.Keyframes = .{ .frames = &.{} },
    /// The frames of `keyframes`.
    frames: std.ArrayList(style.Keyframe) = .empty,
    placement: Placement,
    is_seen: bool = false,

    fn destroy(placed: *Placed, gpa: Allocator) void {
        placed.frames.deinit(gpa);
        gpa.destroy(placed);
    }
};

/// Where the ranges of a timeline are beside the animation that follows it.
pub const Placement = struct {
    spans: ranges.Spans,
    extent: ranges.Extent,
    /// The share of the extent that a delay takes.
    delay: f64,
    /// How often the ranges moved, which tells one placement from the next.
    count: u32,

    /// How far through the iterations of the animation a keyframe is that
    /// stands at `offset` of `range`, below 0 or above 1 for one outside
    /// them. Null where the timeline has no such range, whose keyframes an
    /// animation ignores.
    pub fn offsetOf(placement: *const Placement, range: ?ranges.Name, offset: f32) ?f32 {
        const span = placement.spans.of(range orelse return offset) orelse return null;
        const length = placement.extent.end - placement.extent.start;
        if (length < ranges.Extent.epsilon or placement.delay >= 1) return null;
        const at = std.math.lerp(span.start, span.end, @as(f64, offset));
        const share = (at - placement.extent.start) / length;
        return @floatCast((share - placement.delay) / (1 - placement.delay));
    }
};

/// Whether one of `keyframes` stands at a point of a named range.
pub fn isRanged(keyframes: *const style.Keyframes) bool {
    return for (keyframes.frames) |*frame| {
        if (frame.range != null) break true;
    } else false;
}

fn isBefore(_: void, a: style.Keyframe, b: style.Keyframe) bool {
    return a.offset < b.offset;
}
