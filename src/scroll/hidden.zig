//! The scroll of a box of `overflow: hidden`, which a program moves and no
//! person does (css-overflow-3 §3.1). Its clip scrolls nowhere, so that paint
//! need not measure what it holds, until a program first moves it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const inherit = @import("../inherit.zig");
const scene = @import("../scene.zig");
const scroll = @import("../scroll.zig");
const style = @import("../style.zig");
const Core = @import("../Window.zig");
const Tape = @import("../Tape.zig");
const Point = geometry.Point;

/// A box that a program moved.
pub const Opened = struct {
    key: Tape.Key,
    /// Where the program wants it once it is laid out.
    wanted: ?Wanted = null,
};

const Wanted = struct {
    /// From the start of what the box holds.
    distance: Point,
    behavior: scroll.Behavior,
    /// The frame that scrolls it, which may lay it out more than once.
    frame: ?u32 = null,
};

/// The axes along which only a program scrolls `clip`, and none has yet.
pub fn closedAxes(clip: *const Tape.Clip) style.Scroll {
    if (clip.scroll == .both or clip.edge.kind == .nothing or clip.edge.kind == .table) return .none;
    const across: style.Scroll = if (clip.edge.is_fixed_across or clip.edge.is_open_across) .none else .horizontal;
    const down: style.Scroll = if (clip.edge.is_fixed_down or clip.edge.is_open_down) .none else .vertical;
    return across.with(down).without(clip.scroll);
}

/// Whether a scroll of `clip` to `offset` has to `want` it.
pub fn isClosedTo(clip: *const Tape.Clip, offset: Point) bool {
    const axes = closedAxes(clip);
    return (axes.isHorizontal() and offset.x != clip.offset.x) or (axes.isVertical() and offset.y != clip.offset.y);
}

/// Has the next layout of `tape` scroll the box of element `key` to `offset`,
/// if it is a scroll container then.
pub fn want(gpa: Allocator, tape: *Tape, key: Tape.Key, offset: Point, behavior: scroll.Behavior) Allocator.Error!void {
    const own = try tape.ensureScrolls(gpa);
    const start = scroll.startOf(tape, key);
    const wanted: Wanted = .{ .distance = .{ .x = offset.x - start.x, .y = offset.y - start.y }, .behavior = behavior };
    for (own.opened.items) |*opened| {
        if (opened.key != key) continue;
        opened.wanted = wanted;
        return;
    }
    try own.opened.append(tape.layout_scratch.?.gpa, .{ .key = key, .wanted = wanted });
}

/// The offset of the box of element `key` of `tape`, or the one that the next
/// layout gives it. `clip` is its clip, or null before a sheet has given it one.
pub fn offsetOf(tape: *const Tape, key: Tape.Key, clip: ?*const Tape.Clip) Point {
    const scratch = tape.layout_scratch orelse return if (clip) |found| found.offset else .{};
    if (scratch.scrolls()) |own| for (own.opened.items) |*opened| {
        if (opened.key != key) continue;
        const wanted = opened.wanted orelse break;
        if (wanted.frame != null) break;
        const start = scroll.startOf(tape, key);
        return .{ .x = start.x + wanted.distance.x, .y = start.y + wanted.distance.y };
    };
    if (clip) |found| if (closedAxes(found) == .none) return found.offset;
    return lastOffset(tape, key) orelse if (clip) |found| found.offset else .{};
}

fn lastOffset(tape: *const Tape, key: Tape.Key) ?Point {
    return for (tape.last_clips.items) |*last| {
        if (last.key == key) break last.offset;
    } else null;
}

/// Lets the offsets of the boxes that programs moved move the boxes of `tape`,
/// before a layout, and returns whether one waits for it.
pub fn open(tape: *const Tape) bool {
    const own = tape.layout_scratch.?.scrolls().?;
    var is_wanted = false;
    var i: usize = 0;
    while (i < own.opened.items.len) {
        const opened = &own.opened.items[i];
        const index = tape.clipByKey(opened.key) orelse {
            _ = own.opened.swapRemove(i);
            continue;
        };
        i += 1;
        is_wanted = is_wanted or opened.wanted != null;
        const clip = &tape.clips.items[index];
        const axes = closedAxes(clip);
        if (axes == .none) continue;
        // A box that nobody scrolls shows no bar.
        if (clip.scroll == .none) clip.scrollbar = .none;
        clip.scroll = clip.scroll.with(axes);
        if (lastOffset(tape, clip.key)) |offset| {
            if (axes.isHorizontal()) clip.offset.x = offset.x;
            if (axes.isVertical()) clip.offset.y = offset.y;
        }
    }
    return is_wanted;
}

/// Scrolls each box of view `index` that waited for its layout.
pub fn arrive(core: *Core, index: u32) void {
    const tape = &core.views.items(.tape)[index];
    const own = tape.layout_scratch.?.scrolls().?;
    for (own.opened.items) |*opened| {
        const wanted = if (opened.wanted) |*found| found else continue;
        if (wanted.frame) |frame| if (frame != core.frame) {
            opened.wanted = null;
            continue;
        };
        wanted.frame = core.frame;
        const clip = tape.clipByKey(opened.key) orelse continue;
        const start = scroll.startOf(tape, opened.key);
        _ = scene.measureClip(&core.scene, tape, clip);
        _ = scroll.to(core, index, clip, .{ .x = start.x + wanted.distance.x, .y = start.y + wanted.distance.y }, wanted.behavior);
    }
}

/// Scrolls clip `clip` of view `index` in the next frame, and returns where,
/// as it is drawn.
pub fn later(core: *Core, index: u32, clip: u32, offset: Point, behavior: scroll.Behavior) Point {
    const tape = &core.views.items(.tape)[index];
    const entry = &tape.clips.items[clip];
    want(core.gpa, tape, entry.key, offset, behavior) catch return entry.placed(core.scene.scale);
    inherit.markLayout(core, index);
    const scale = core.scene.scale;
    return .{ .x = @round(offset.x * scale) / scale, .y = @round(offset.y * scale) / scale };
}
