//! Where the content of a scroll container starts in a vertical writing mode
//! (css-overflow-3 §scroll-origin-position). Its blocks may follow each other
//! leftward and its lines run upward, away from the corner that an offset of
//! zero shows. So layout moves what such a container holds until the far end
//! of it stands at that corner, and the offset with it, which leaves the
//! container scrolled as far from the start as it was.

const std = @import("std");
const Allocator = std.mem.Allocator;
const flows = @import("flows.zig");
const fragments = @import("fragments.zig");
const geometry = @import("../geometry.zig");
const position = @import("position.zig");
const scrollable_overflow = @import("../scene/scrollable_overflow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");

/// A scroll container of a vertical mode in the last layout, or one that had
/// such a mode in the layout before.
pub const Origin = struct {
    node: u32,
    key: Tape.Key,
    mode: style.WritingMode,
    /// The size on screen of its scrollable overflow.
    content: geometry.Size,
    /// How far what it holds moved right and down.
    shift: geometry.Point = .{},
    /// How far its offset moved from the last layout to keep its place.
    moved: geometry.Point = .{},
};

pub const Scratch = struct {
    /// Those of the last layout, by their nodes, and of the one before it.
    origins: std.ArrayList(Origin) = .empty,
    before: std.ArrayList(Origin) = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.origins.deinit(gpa);
        scratch.before.deinit(gpa);
        scratch.* = undefined;
    }

    /// The size on screen of what scroll container `node` holds, or null for
    /// one that is horizontal.
    pub fn contentOf(scratch: *const Scratch, node: u32) ?geometry.Size {
        const found = std.sort.binarySearch(Origin, scratch.origins.items, node, orderOrigin) orelse return null;
        const origin = &scratch.origins.items[found];
        return if (origin.mode.isVertical()) origin.content else null;
    }

    fn orderOrigin(node: u32, origin: Origin) std.math.Order {
        return std.math.order(node, origin.node);
    }

    /// The offset at which the scroll container of element `key` shows the
    /// start of what it holds, in the last layout until the next one settles.
    pub fn startOf(scratch: *const Scratch, key: Tape.Key) geometry.Point {
        return shiftIn(scratch.origins.items, key);
    }

    fn shiftBefore(scratch: *const Scratch, key: Tape.Key) geometry.Point {
        return shiftIn(scratch.before.items, key);
    }

    fn shiftIn(origins: []const Origin, key: Tape.Key) geometry.Point {
        return for (origins) |*origin| {
            if (origin.key == key) break origin.shift;
        } else .{};
    }
};

/// Measures what each scroll container of `tape` holds, each in its own flow,
/// before the tape leaves the flow it is laid out in. `scale` is how many
/// device pixels make one pixel of layout.
pub fn measure(tape: *Tape, scale: f32) Allocator.Error!void {
    const scratch = tape.layout_scratch.?;
    const held = scratch.flows.?;
    const own = &held.scrolls;
    std.mem.swap(std.ArrayList(Origin), &own.origins, &own.before);
    own.origins.clearRetainingCapacity();
    const frame = held.frame;
    for (tape.clips.items, 0..) |clip, index| {
        if (clip.scroll == .none) continue;
        const mode = held.modes.items[clip.node];
        const last = own.shiftBefore(clip.key);
        if (!mode.isVertical() and last.x == 0 and last.y == 0) continue;
        flows.turnTo(tape, mode, held.screen);
        // The longest margin at an end is that of the flow.
        scratch.end_margin = null;
        const content = scrollable_overflow.flowContentOf(tape, @intCast(index), scale);
        try own.origins.append(scratch.gpa, .{ .node = clip.node, .key = clip.key, .mode = mode, .content = mode.sizeOf(content), .shift = last });
    }
    flows.turnTo(tape, frame, held.screen);
    scratch.end_margin = null;
    scratch.apart.has_origins = own.origins.items.len != 0;
}

/// Moves the offset of each container of the last layout back to where it is
/// from the start that the screen gives it, for a layout of `tape` in which no
/// element has a vertical mode.
pub fn forget(tape: *Tape) void {
    const scratch = tape.layout_scratch.?;
    for (scratch.flows.?.scrolls.origins.items) |*origin| {
        origin.moved = .{};
        for (tape.clips.items) |*clip| if (clip.key == origin.key) {
            origin.moved = .{ .x = -origin.shift.x, .y = -origin.shift.y };
            clip.offset.x += origin.moved.x;
            clip.offset.y += origin.moved.y;
        };
        origin.shift = .{};
    }
    scratch.apart.has_origins = false;
}

/// Moves what the containers of `measure` hold, once `tape` is on screen.
pub fn settle(tape: *Tape, scale: f32) void {
    const own = &tape.layout_scratch.?.flows.?.scrolls;
    for (own.origins.items) |*origin| {
        const clip = &tape.clips.items[tape.clipOf(origin.node).?];
        const port = position.paddingBoxOf(tape, origin.node);
        const is_reversed = flows.isReversed(origin.mode, false, .horizontal_tb);
        origin.shift = .{};
        if (is_reversed[0] and clip.scroll.isHorizontal()) origin.shift.x = past(origin.content.w, port.w, scale);
        if (is_reversed[1] and clip.scroll.isVertical()) origin.shift.y = past(origin.content.h, port.h, scale);
        origin.content.w = @max(origin.content.w, port.w + origin.shift.x);
        origin.content.h = @max(origin.content.h, port.h + origin.shift.y);
        moveInside(tape, origin.node, origin.shift);
        const last = own.shiftBefore(origin.key);
        origin.moved = .{ .x = origin.shift.x - last.x, .y = origin.shift.y - last.y };
        clip.offset.x += origin.moved.x;
        clip.offset.y += origin.moved.y;
    }
}

/// How far `content` reaches past `port`, in whole device pixels, so that what
/// moves by it stays on them.
fn past(content: f32, port: f32, scale: f32) f32 {
    const slack = 0.01;
    return @max(@ceil((content - port) * scale - slack), 0) / scale;
}

/// Moves what element `n` holds by `by`, except a box out of flow that stands
/// in an element around `n`, which does not scroll with it.
fn moveInside(tape: *Tape, n: u32, by: geometry.Point) void {
    if (by.x == 0 and by.y == 0) return;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    move(tape, n + 1, ends[n], by);
    const positions = tape.positionScratch() orelse return;
    var next = n + 1;
    for (positions.outs.items) |out| {
        if (out < next or out >= ends[n]) continue;
        const around = position.containerAround(positions, tape, out, positions.positionOf(out));
        if (around != null and around.? >= n) continue;
        move(tape, out, ends[out], .{ .x = -by.x, .y = -by.y });
        next = ends[out];
    }
}

/// Moves the elements of `tape` from `begin` up to `end`.
fn move(tape: *Tape, begin: u32, end: u32, by: geometry.Point) void {
    for (tape.nodes.items(.rect)[begin..end]) |*rect| {
        rect.x += by.x;
        rect.y += by.y;
    }
    fragments.move(tape, begin, end, by);
}
