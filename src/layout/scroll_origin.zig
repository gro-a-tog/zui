//! Where the content of a scroll container starts, for one whose content does
//! not start at the left and the top or reaches past them. The blocks, the
//! lines or the items of such a container follow each other leftward or upward
//! (css-overflow-3 §scroll-origin-position), or its content alignment moves
//! them before its start (css-align-3 §5.3). An offset of zero shows the left
//! and the top of what it can scroll to. So layout moves what it holds right
//! and down until that stands there, and the offset with it, which leaves the
//! container scrolled as far from its start as it was.

const std = @import("std");
const Allocator = std.mem.Allocator;
const alignment = @import("alignment.zig");
const anchoring = @import("../scroll/anchoring.zig");
const css_grid = @import("grid.zig");
const flows = @import("flows.zig");
const fragments = @import("fragments.zig");
const geometry = @import("../geometry.zig");
const hidden = @import("../scroll/hidden.zig");
const position = @import("position.zig");
const scrollable_overflow = @import("../scene/scrollable_overflow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Corner = scrollable_overflow.Corner;

/// A scroll container of the last layout whose content may start elsewhere, or
/// one whose content did in the layout before.
pub const Origin = struct {
    node: u32,
    key: Tape.Key,
    mode: style.WritingMode,
    /// Where its content starts, in its own flow.
    corner: Corner,
    /// How far past each edge of its padding box it scrolls, on screen.
    past: geometry.Edges = .{},
    /// The size of its scrollable overflow.
    content: geometry.Size = .{},
    /// How far what it holds moved right and down.
    shift: geometry.Point = .{},
    /// How far its offset moved from the last layout to keep its place.
    moved: geometry.Point = .{},
    /// The size of its padding box, and which of the scratch's places are of
    /// what it holds, where `anchoring` noted them.
    port: geometry.Size = .{},
    places: anchoring.Range = .{},
    /// What stays where it shows, or null for one that shows its start.
    held: ?anchoring.Held = null,
};

pub const Scratch = struct {
    /// Those of the last layout, by their nodes, and of the one before it.
    origins: std.ArrayList(Origin) = .empty,
    before: std.ArrayList(Origin) = .empty,
    places: std.ArrayList(anchoring.Place) = .empty,
    /// The boxes of `overflow: hidden` that programs moved.
    opened: std.ArrayList(hidden.Opened) = .empty,
    /// The frame of the window that last laid the tape out.
    frame: u32 = 0,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.origins.deinit(gpa);
        scratch.before.deinit(gpa);
        scratch.places.deinit(gpa);
        scratch.opened.deinit(gpa);
        scratch.* = undefined;
    }

    /// Forgets the containers and what programs did to them.
    pub fn clearRetainingCapacity(scratch: *Scratch) void {
        scratch.origins.clearRetainingCapacity();
        scratch.before.clearRetainingCapacity();
        scratch.places.clearRetainingCapacity();
        scratch.opened.clearRetainingCapacity();
    }

    /// The size on screen of what scroll container `node` holds, or null for
    /// one whose content starts at the left and the top.
    pub fn contentOf(scratch: *const Scratch, node: u32) ?geometry.Size {
        const found = std.sort.binarySearch(Origin, scratch.origins.items, node, orderOrigin) orelse return null;
        return scratch.origins.items[found].content;
    }

    /// Moves the offset of `clip`, whose content starts at the left and the top
    /// again, back to where it is from the start that they give it.
    pub fn forget(scratch: *Scratch, clip: *Tape.Clip) void {
        const index = for (scratch.origins.items, 0..) |*origin, i| {
            if (origin.key == clip.key) break i;
        } else return;
        const shift = scratch.origins.orderedRemove(index).shift;
        clip.offset.x -= shift.x;
        clip.offset.y -= shift.y;
    }

    fn orderOrigin(node: u32, origin: Origin) std.math.Order {
        return std.math.order(node, origin.node);
    }

    /// The container of `key` as the layout before left it, or null for one
    /// that it did not list.
    pub fn lastOf(scratch: *const Scratch, key: Tape.Key) ?*const Origin {
        return for (scratch.before.items) |*origin| {
            if (origin.key == key) break origin;
        } else null;
    }

    fn shiftBefore(scratch: *const Scratch, key: Tape.Key) geometry.Point {
        return if (scratch.lastOf(key)) |origin| origin.shift else .{};
    }

    fn shiftIn(origins: []const Origin, key: Tape.Key) geometry.Point {
        return for (origins) |*origin| {
            if (origin.key == key) break origin.shift;
        } else .{};
    }
};

/// The offset at which the scroll container of element `key` of `tape` shows
/// the start of what it holds, in the last layout until the next one settles.
pub fn startOf(tape: *const Tape, key: Tape.Key) geometry.Point {
    const scratch = tape.layout_scratch orelse return .{};
    return Scratch.shiftIn((scratch.scrolls() orelse return .{}).origins.items, key);
}

/// Notes whether a clip of `tape` scrolls, and whether a scroll container of
/// it may start elsewhere than at the left and the top, did in the last layout,
/// is a grid, whose tracks scroll, or waits for this layout to scroll. Returns
/// whether the tape `stands_in` or lays out by passes of its own.
pub noinline fn mark(tape: *Tape, stands_in: bool) bool {
    const apart = &tape.layout_scratch.?.apart;
    if (apart.has_scrollers) markScrollers(tape);
    var asked = apart.*;
    asked.has_scrollers = false;
    return stands_in or asked != Tape.LayoutScratch.Apart.none;
}

fn markScrollers(tape: *Tape) void {
    const scratch = tape.layout_scratch.?;
    const is_held = if (scratch.scrolls()) |own| hidden.open(tape) or own.origins.items.len != 0 else false;
    const clips = tape.clips.items;
    scratch.apart.has_scrollers = scratch.scrolls() != null or for (clips) |*clip| {
        if (clip.scroll != .none) break true;
    } else false;
    scratch.apart.has_origins = is_held or for (clips) |*clip| {
        if (clip.scroll != .none and standsApart(tape, clip.node, .horizontal_tb)) break true;
    } else false;
}

/// Lists the containers that `mark` looks for before a layout of `tape`, whose
/// writing modes are known.
pub fn gather(tape: *Tape) Allocator.Error!void {
    const scratch = tape.layout_scratch.?;
    const own = try tape.ensureScrolls(scratch.gpa);
    std.mem.swap(std.ArrayList(Origin), &own.origins, &own.before);
    own.origins.clearRetainingCapacity();
    for (tape.clips.items) |*clip| {
        if (clip.scroll == .none) continue;
        const mode = if (scratch.apart.has_modes) scratch.flows.?.modes.items[clip.node] else .horizontal_tb;
        const last = own.shiftBefore(clip.key);
        if (last.x == 0 and last.y == 0 and !standsApart(tape, clip.node, mode)) continue;
        // Layout notes the tracks of its grids where it notes their baselines.
        if (Layout.of(tape, clip.node) == .grid) scratch.grid_edges.is_asked = true;
        try own.origins.append(scratch.gpa, .{ .node = clip.node, .key = clip.key, .mode = mode, .corner = cornerOf(tape, clip.node), .shift = last });
    }
    scratch.apart.has_origins = own.origins.items.len != 0;
}

/// Whether scroll container `n` of `tape` may start elsewhere than at the left
/// and the top, or scroll to more than the boxes it holds.
fn standsApart(tape: *const Tape, n: u32, mode: style.WritingMode) bool {
    const corner = cornerOf(tape, n);
    if (mode.isVertical() or corner.is_right or corner.is_bottom) return true;
    if (Layout.of(tape, n) == .grid) return true;
    const reaches = Reaching.of(tape, n, mode, corner);
    return reaches.across > 0 or reaches.down > 0;
}

/// How element `n` of a tape lays out what it holds.
const Layout = union(enum) {
    /// The template of its grid.
    grid: *const css_grid.Template,
    /// The record of a flex container.
    flexbox: Tape.RareLayout,
    other,

    fn of(tape: *const Tape, n: u32) Layout {
        if (gridOf(tape, n)) |found| if (found.template) |template| return .{ .grid = template };
        const record = position.rareLayoutOf(tape, n);
        return switch (record.display) {
            .flex, .inline_flex => .{ .flexbox = record },
            else => .other,
        };
    }
};

fn gridOf(tape: *const Tape, n: u32) ?*const Tape.Grid {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return null;
    return &tape.grids.items[found];
}

fn orderGrid(node: u32, grid: Tape.Grid) std.math.Order {
    return std.math.order(node, grid.node);
}

/// Where the content of scroll container `n` starts in its own flow
/// (css-overflow-3 §scroll-origin-position): where its lines and blocks do, and
/// for a flex container at its main-start and its cross-start edge.
pub fn cornerOf(tape: *const Tape, n: u32) Corner {
    const is_rtl = tape.isRightToLeft(n);
    const record = switch (Layout.of(tape, n)) {
        .flexbox => |record| record,
        .grid, .other => return .{ .is_right = is_rtl },
    };
    const is_row = tape.nodes.items(.layout)[n].direction == .row;
    const is_cross_reversed = record.wrap == .wrap_reverse;
    return .{
        .is_right = is_rtl != if (is_row) record.reverse else is_cross_reversed,
        .is_bottom = if (is_row) is_cross_reversed else record.reverse,
    };
}

/// Where on screen the content of scroll container `n` starts.
pub fn screenCornerOf(tape: *const Tape, n: u32) Corner {
    return cornerIn(tape, n, .horizontal_tb);
}

/// Where the content of scroll container `n` starts in a flow of `mode`.
pub fn cornerIn(tape: *const Tape, n: u32, mode: style.WritingMode) Corner {
    return turnedCorner(cornerOf(tape, n), tape.modeOf(n), mode);
}

/// The share of what does not fit that the content alignment of a container
/// moves before its start, along each axis of its flow.
const Reaching = struct {
    across: f32 = 0,
    down: f32 = 0,

    fn of(tape: *const Tape, n: u32, mode: style.WritingMode, corner: Corner) Reaching {
        const layout = &tape.nodes.items(.layout)[n];
        switch (Layout.of(tape, n)) {
            .grid => |template| return .{
                .across = alignment.ofTracks(template.justify_content, .{ .is_leftward = corner.is_right }).over,
                .down = alignment.ofTracks(template.align_content, .{}).over,
            },
            .flexbox => |record| {
                const is_row = layout.direction == .row;
                const is_upward = mode == .vertical_rl or mode == .sideways_rl;
                const main = alignment.ofMain(layout.align_main, .{
                    .is_reversed = record.reverse,
                    .is_leftward = if (is_row) corner.is_right else if (mode.isVertical()) record.reverse != is_upward else null,
                }).over;
                const lines = if (record.wrap == .nowrap) 0 else alignment.ofLines(record.align_content, .{ .is_reversed = record.wrap == .wrap_reverse }).over;
                return .{ .across = if (is_row) main else lines, .down = if (is_row) lines else main };
            },
            .other => return .{ .down = alignment.ofScrolledBlocks(position.rareLayoutOf(tape, n).align_content).over },
        }
    }
};

/// Measures how far past its edges each container of `gather` scrolls in its
/// own flow, once `tape` is laid out. `scale` is how many device pixels make
/// one pixel of layout.
pub fn measure(tape: *Tape, scale: f32) void {
    const scratch = tape.layout_scratch.?;
    const frame = flows.frameIn(scratch);
    for (scratch.scrolls().?.origins.items) |*origin| {
        if (scratch.apart.has_modes) flows.turnTo(tape, origin.mode, scratch.flows.?.screen);
        const n = origin.node;
        const corner = origin.corner;
        var far = scrollable_overflow.flowPast(tape, n, corner, scale);
        var near: geometry.Point = .{};
        const reaches: Reaching = .of(tape, n, origin.mode, corner);
        if (Layout.of(tape, n) == .grid) {
            const tracks = corner.edges(scratch.grid_edges.edges.items[gridOf(tape, n).?.edges].tracks);
            near = .{ .x = tracks.left, .y = tracks.top };
            // A track scrolls into view though no item reaches its end.
            far = .{ .x = @max(far.x, pastPixel(tracks.right)), .y = @max(far.y, pastPixel(tracks.bottom)) };
        } else if (scrollable_overflow.linesPast(tape, n)) |past| {
            near.y = reaches.down * past;
        } else if (reaches.across > 0 or reaches.down > 0) {
            const before = scrollable_overflow.flowBefore(tape, n, corner, scale);
            near = .{ .x = if (reaches.across > 0) before.x else 0, .y = if (reaches.down > 0) before.y else 0 };
        }
        const own: geometry.Edges = .{
            .left = pastPixel(near.x),
            .top = pastPixel(near.y),
            .right = far.x,
            .bottom = far.y,
        };
        origin.past = flows.turned(geometry.Edges, corner.edges(own), origin.mode, .horizontal_tb);
    }
    if (scratch.apart.has_modes) flows.turnTo(tape, frame, scratch.flows.?.screen);
}

/// `length`, or zero for one under a pixel: every edge stands on a device pixel,
/// so content that fits may seem to end that far past its container.
fn pastPixel(length: f32) f32 {
    return if (length >= 1) length else 0;
}

/// How far the tracks of `grid`, which is laid out, reach past its content box.
pub fn tracksPast(grid: *const css_grid.Layout) geometry.Edges {
    var near: [2]f32 = @splat(0);
    var far: [2]f32 = @splat(0);
    for (grid.tracks, grid.size, &near, &far) |tracks, size, *least, *most| {
        for (tracks.items) |track| {
            if (track.is_collapsed) continue;
            least.* = @max(least.*, -track.offset);
            most.* = @max(most.*, track.offset + track.base - size);
        }
    }
    return .{ .left = near[0], .top = near[1], .right = far[0], .bottom = far[1] };
}

/// Moves what the containers of `measure` hold, once `tape` is on screen.
pub fn settle(tape: *Tape, scale: f32) void {
    const own = tape.layout_scratch.?.scrolls().?;
    for (own.origins.items) |*origin| {
        const index = tape.clipOf(origin.node).?;
        const clip = &tape.clips.items[index];
        const port = position.paddingBoxOf(tape, origin.node);
        const past = &origin.past;
        const corner = onScreen(origin.corner, origin.mode);
        const near_x, const far_x = if (corner.is_right) .{ &past.right, &past.left } else .{ &past.left, &past.right };
        const near_y, const far_y = if (corner.is_bottom) .{ &past.bottom, &past.top } else .{ &past.top, &past.bottom };
        const inside = scrollable_overflow.insidePast(tape, index, corner, .{ .x = near_x.*, .y = near_y.* });
        far_x.* = @max(far_x.*, inside.x);
        far_y.* = @max(far_y.*, inside.y);
        // The rows of a virtual list that stack upward stay at its bottom.
        if (clip.list) |list| if (list.row_height != 0 and corner.is_bottom) {
            past.top = 0;
        };
        const shift: geometry.Point = .{ .x = onPixel(past.left, scale), .y = onPixel(past.top, scale) };
        origin.content = .{ .w = port.w + shift.x + past.right, .h = port.h + shift.y + past.bottom };
        origin.shift = .{ .x = if (clip.scroll.isHorizontal()) shift.x else 0, .y = if (clip.scroll.isVertical()) shift.y else 0 };
        moveInside(tape, origin.node, origin.shift);
        if (clip.list) |list| if (list.row_height != 0 or !corner.is_bottom) {
            // A virtual list counts its rows from the top, wherever they stand.
            origin.shift.y = 0;
            origin.content.h = @max(port.h, scrollable_overflow.rowsBottom(list, port, tape.nodes.items(.layout)[origin.node].padding, tape.nodes.items(.paint)[origin.node].border_widths) - port.y);
        };
        const last = own.shiftBefore(origin.key);
        origin.moved = .{ .x = origin.shift.x - last.x, .y = origin.shift.y - last.y };
        clip.offset.x += origin.moved.x;
        clip.offset.y += origin.moved.y;
    }
}

/// `corner` of an element of `mode`, as the screen has it.
fn onScreen(corner: Corner, mode: style.WritingMode) Corner {
    return turnedCorner(corner, mode, .horizontal_tb);
}

fn turnedCorner(corner: Corner, from: style.WritingMode, to: style.WritingMode) Corner {
    const Sides = struct { left: bool, right: bool, top: bool, bottom: bool };
    const own: Sides = .{ .left = !corner.is_right, .right = corner.is_right, .top = !corner.is_bottom, .bottom = corner.is_bottom };
    const turned = flows.turned(Sides, own, from, to);
    return .{ .is_right = turned.right, .is_bottom = turned.bottom };
}

/// `length` in whole device pixels, so that what moves by it stays on them.
fn onPixel(length: f32, scale: f32) f32 {
    const slack = 0.01;
    return @max(@ceil(length * scale - slack), 0) / scale;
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
