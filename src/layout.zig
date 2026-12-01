//! Box layout over one view's tape: rows and columns whose children size
//! with fit, grow, fixed and percent, with padding, gap and alignment.
//!
//! `run` makes four linear passes over the tape's columns, in the order Clay
//! uses, so that a leaf which wraps has its width before anything needs its
//! height:
//!
//!   1. widths from content, children before parents
//!   2. widths and horizontal positions from parents, parents before children
//!   3. heights from content, children before parents
//!   4. heights and vertical positions from parents, parents before children
//!
//! A pass going up leaves each element's content size in its `rect`, and the
//! pass going down that follows turns it into the final edge, so layout keeps
//! no memory of its own. A parent finds its children through `end`, and
//! nothing recurses.
//!
//! What `style.Sizing` leaves open is settled here:
//!
//! - The free space along a direction is the parent's content box less the
//!   gaps and the children that do not grow. Growing children share it by
//!   weight. A growing child is never smaller than its content, so one whose
//!   share would be keeps its content and the others share what is left.
//! - Free space is never negative. Children that do not fit start at the
//!   start and run past the far edge, on both axes, whatever the alignment.
//! - A `percent` child adds nothing to a parent that fits its content, since
//!   the fraction is of a size that is not known yet.
//! - Across the direction, `grow` and `stretch` never make a child smaller
//!   than its content, and `stretch` stops at the child's `max`.
//! - A slot's padding goes around its view, as a box's goes around its
//!   children.
//! - A text is a leaf as a slot is. It wraps to the width it is given, so
//!   one that fits its content stays on one row unless a `max` stops it.
//! - Along an axis it scrolls, a scroll container takes no size from its
//!   children unless it fits its content. One that grows is then as large
//!   as its share and its padding, its children are laid out as they would
//!   be anywhere and run past its far edge, and paint measures how far.
//! - Every edge moves to the nearest device pixel by itself, and a size is
//!   the distance between two snapped edges. Children are placed from their
//!   parent's edges as they were before snapping, so edges that coincide
//!   stay together and an error never adds up along a row.
//!
//! Modelled on std/sort.zig for the comptime callback and its context, which
//! `insertion` takes as `lessThanFn` after the type it sorts, as `run` takes
//! `leafSize` after the errors it may fail with, and on
//! std/multi_array_list.zig for choosing a field with a comptime enum, as
//! `Slice.items` does. std has no layout code.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");

/// What a tape is laid out in.
pub const Space = struct {
    /// What a root that grows takes, and what a root's percent is a fraction
    /// of, in logical pixels. An infinite length is an axis with no bound,
    /// where such a root fits its content.
    width: f32,
    height: f32,
    /// Device pixels for each logical pixel. Every edge lands on one.
    scale: f32 = 1,
};

/// Writes the `rect` of every element of `tape` and returns the root's size.
///
/// `leafSize` sizes a leaf, which is a slot or a text. A leaf whose width is
/// `fit` is asked for its content size, with a null `width`. Every leaf is
/// then asked once more, when its width is final, with the width of its
/// content box, and only the height of that answer is read. Leaves are asked
/// from the last to the first. When `leafSize` fails with one of `Error`,
/// the rectangles are left half written.
pub fn run(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    assert(space.scale > 0);
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return .{};
    const columns: Columns = .{
        .kind = nodes.items(.kind),
        .end = nodes.items(.end),
        .layout = nodes.items(.layout),
        .rect = nodes.items(.rect),
    };
    const root = &columns.rect[0];
    const root_layout = &columns.layout[0];

    var content = try measure(Error, .horizontal, columns, context, leafSize);
    root.x = 0;
    root.w = rootExtent(root_layout.width, space.width, root.w, content);
    arrange(.horizontal, columns, space.scale);

    content = try measure(Error, .vertical, columns, context, leafSize);
    root.y = 0;
    root.h = rootExtent(root_layout.height, space.height, root.h, content);
    arrange(.vertical, columns, space.scale);

    return .{ .w = root.w, .h = root.h };
}

/// The columns that layout touches.
const Columns = struct {
    kind: []const Tape.Kind,
    end: []const u32,
    layout: []const Tape.Layout,
    rect: []geometry.Rect,
};

/// The four passes are two functions, each run once along each axis.
const Axis = enum {
    horizontal,
    vertical,

    /// The direction whose children follow this axis.
    fn direction(comptime axis: Axis) style.Direction {
        return switch (axis) {
            .horizontal => .row,
            .vertical => .column,
        };
    }

    /// Whether a scroll container that scrolls along `scroll` moves its
    /// children along this axis.
    fn scrolls(comptime axis: Axis, scroll: style.Scroll) bool {
        return switch (axis) {
            .horizontal => scroll.isHorizontal(),
            .vertical => scroll.isVertical(),
        };
    }

    fn sizing(comptime axis: Axis, layout: *const Tape.Layout) style.Sizing {
        return switch (axis) {
            .horizontal => layout.width,
            .vertical => layout.height,
        };
    }

    /// The padding before the content.
    fn leading(comptime axis: Axis, padding: geometry.Edges) f32 {
        return switch (axis) {
            .horizontal => padding.left,
            .vertical => padding.top,
        };
    }

    /// The padding after the content.
    fn trailing(comptime axis: Axis, padding: geometry.Edges) f32 {
        return switch (axis) {
            .horizontal => padding.right,
            .vertical => padding.bottom,
        };
    }

    fn position(comptime axis: Axis, rect: *geometry.Rect) *f32 {
        return switch (axis) {
            .horizontal => &rect.x,
            .vertical => &rect.y,
        };
    }

    fn extent(comptime axis: Axis, rect: *geometry.Rect) *f32 {
        return switch (axis) {
            .horizontal => &rect.w,
            .vertical => &rect.h,
        };
    }
};

/// The pass going up. It leaves in each `rect` the extent the element's own
/// rule gives it before its parent has a say: the whole of it for `fit` and
/// `fixed`, the least it can be for `grow`, and nothing for `percent`.
/// Returns the root's content and padding.
fn measure(
    comptime Error: type,
    comptime axis: Axis,
    columns: Columns,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!f32 {
    var padded: f32 = 0;
    var i = columns.rect.len;
    while (i > 0) {
        i -= 1;
        // Every walk over children steps through `end`, and one that did not
        // move forward would never finish.
        assert(columns.end[i] > i);
        assert(columns.end[i] <= columns.end.len);
        const layout = &columns.layout[i];
        const rect = &columns.rect[i];
        const content = switch (columns.kind[i]) {
            .box, .icon => contentExtent(axis, columns, i),
            .slot, .text => switch (axis) {
                .horizontal => switch (layout.width) {
                    .fit => (try leafSize(context, @fromBackingInt(@intCast(i)), null)).w,
                    .grow, .fixed, .percent => 0,
                },
                .vertical => (try leafSize(
                    context,
                    @fromBackingInt(@intCast(i)),
                    @max(rect.w - layout.padding.left - layout.padding.right, 0),
                )).h,
            },
        };
        const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
        padded = content + padding;
        axis.extent(rect).* = switch (axis.sizing(layout)) {
            .fit => |fit| @max(@min(padded, fit.max), fit.min),
            // Only here does a scroll container's content count, since a
            // percent adds nothing and the other two ignore the content.
            .grow => if (axis.scrolls(layout.scroll)) padding else padded,
            .fixed => |length| @max(length, 0),
            .percent => 0,
        };
    }
    // What a root that grows or is a percent takes where the space has no
    // bound.
    const root = &columns.layout[0];
    if (axis.scrolls(root.scroll) and axis.sizing(root) != .fit) return axis.leading(root.padding) + axis.trailing(root.padding);
    return padded;
}

/// What the children of `n` need along `axis`: their sum and the gaps along
/// the direction, and the largest of them across it.
fn contentExtent(comptime axis: Axis, columns: Columns, n: usize) f32 {
    const layout = &columns.layout[n];
    const end = columns.end[n];
    var result: f32 = 0;
    var c = n + 1;
    if (layout.direction == axis.direction()) {
        while (c < end) : (c = columns.end[c]) {
            if (c != n + 1) result += layout.gap;
            result += axis.extent(&columns.rect[c]).*;
        }
    } else {
        while (c < end) : (c = columns.end[c]) {
            result = @max(result, axis.extent(&columns.rect[c]).*);
        }
    }
    return result;
}

/// The root has no parent, so `available` stands in for a parent's content
/// box.
fn rootExtent(sizing: style.Sizing, available: f32, measured: f32, content: f32) f32 {
    const is_bounded = std.math.isFinite(available);
    return switch (sizing) {
        .fit, .fixed => measured,
        .grow => if (is_bounded) @max(available, 0) else content,
        .percent => |fraction| if (is_bounded) @max(fraction * available, 0) else content,
    };
}

/// The pass going down. An element's extent and position are final when the
/// pass reaches it, and it hands its children theirs.
fn arrange(comptime axis: Axis, columns: Columns, scale: f32) void {
    // Multiplying by the length of a device pixel measured 7% faster on the
    // benchmark's grid than dividing each edge by the scale.
    const pixel = 1 / scale;
    for (columns.rect, columns.layout, columns.end, 0..) |*rect, *layout, end, n| {
        if (end > n + 1) {
            const leading = axis.leading(layout.padding);
            const inner = @max(axis.extent(rect).* - leading - axis.trailing(layout.padding), 0);
            const start = axis.position(rect).* + leading;
            if (layout.direction == axis.direction()) {
                arrangeAlong(axis, columns, n, start, inner);
            } else {
                arrangeAcross(axis, columns, n, start, inner);
            }
        }
        // The children were placed from the edges as computed, so two edges
        // that met there meet on the same device pixel. Snapping a size
        // would let them drift apart.
        const low = @round(axis.position(rect).* * scale) * pixel;
        const high = @round((axis.position(rect).* + axis.extent(rect).*) * scale) * pixel;
        axis.position(rect).* = low;
        axis.extent(rect).* = high - low;
    }
}

/// Sizes and places the children of `n` along its direction, in a content
/// box that starts at `start` and is `inner` long.
fn arrangeAlong(comptime axis: Axis, columns: Columns, n: usize, start: f32, inner: f32) void {
    const layout = &columns.layout[n];
    const end = columns.end[n];

    var count: u32 = 0;
    // What the gaps and the children that do not grow take.
    var taken: f32 = 0;
    var weight: f32 = 0;
    var largest_minimum: f32 = 0;
    var c = n + 1;
    while (c < end) : (c = columns.end[c]) {
        const extent = axis.extent(&columns.rect[c]);
        if (count > 0) taken += layout.gap;
        count += 1;
        switch (axis.sizing(&columns.layout[c])) {
            .fit, .fixed => taken += extent.*,
            .percent => |fraction| {
                extent.* = @max(fraction * inner, 0);
                taken += extent.*;
            },
            .grow => |w| if (w > 0) {
                weight += w;
                largest_minimum = @max(largest_minimum, extent.*);
            } else {
                taken += extent.*;
            },
        }
    }
    const free = @max(inner - taken, 0);

    // The length one unit of weight is worth.
    var unit: f32 = 0;
    var offset: f32 = 0;
    var between = layout.gap;
    if (weight > 0) {
        unit = free / weight;
        if (largest_minimum > 0) unit = shareUnit(axis, columns, n, free, unit);
    } else switch (layout.align_main) {
        .start => {},
        .center => offset = free / 2,
        .end => offset = free,
        .space_between => if (count > 1) {
            between += free / @as(f32, @floatFromInt(count - 1));
        },
    }

    var cursor = start + offset;
    c = n + 1;
    while (c < end) : (c = columns.end[c]) {
        const rect = &columns.rect[c];
        const extent = axis.extent(rect);
        switch (axis.sizing(&columns.layout[c])) {
            .grow => |w| if (w > 0) {
                extent.* = @max(extent.*, unit * w);
            },
            .fit, .fixed, .percent => {},
        }
        axis.position(rect).* = cursor;
        cursor += extent.* + between;
    }
}

/// The length one unit of weight is worth once the growing children of `n`
/// whose share would be smaller than their content have kept their content
/// and left `free` to the others. `unit` is the length before any has.
///
/// A child that keeps its content makes the unit smaller, so it never comes
/// back, and each round but the last takes at least one child out.
fn shareUnit(comptime axis: Axis, columns: Columns, n: usize, free: f32, unit: f32) f32 {
    const end = columns.end[n];
    var result = unit;
    var kept: u32 = 0;
    while (true) {
        var rest = free;
        var rest_weight: f32 = 0;
        var keeping: u32 = 0;
        var c = n + 1;
        while (c < end) : (c = columns.end[c]) {
            switch (axis.sizing(&columns.layout[c])) {
                .grow => |w| if (w > 0) {
                    const minimum = axis.extent(&columns.rect[c]).*;
                    if (minimum > result * w) {
                        rest -= minimum;
                        keeping += 1;
                    } else {
                        rest_weight += w;
                    }
                },
                .fit, .fixed, .percent => {},
            }
        }
        if (keeping <= kept) return result;
        kept = keeping;
        result = if (rest_weight > 0) @max(rest, 0) / rest_weight else 0;
    }
}

/// Sizes and places the children of `n` across its direction, in a content
/// box that starts at `start` and is `inner` long.
fn arrangeAcross(comptime axis: Axis, columns: Columns, n: usize, start: f32, inner: f32) void {
    const layout = &columns.layout[n];
    const end = columns.end[n];
    var c = n + 1;
    while (c < end) : (c = columns.end[c]) {
        const rect = &columns.rect[c];
        const extent = axis.extent(rect);
        switch (axis.sizing(&columns.layout[c])) {
            .fixed => {},
            .fit => |fit| if (layout.align_cross == .stretch) {
                extent.* = @max(extent.*, @min(inner, fit.max));
            },
            .grow => extent.* = @max(extent.*, inner),
            .percent => |fraction| extent.* = @max(fraction * inner, 0),
        }
        const free = @max(inner - extent.*, 0);
        axis.position(rect).* = start + switch (layout.align_cross) {
            .start, .stretch => 0,
            .center => free / 2,
            .end => free,
        };
    }
}

/// Appends an element to a tape built by hand, in declaration order, and
/// returns it. A null `parent` makes the root.
fn append(tape: *Tape, kind: Tape.Kind, parent: ?Tape.Node, box: style.Box) !Tape.Node {
    const index: u32 = @intCast(tape.nodes.len);
    const parent_index = if (parent) |p| @backingInt(p) else index;
    assert((parent == null) == (index == 0));
    try tape.nodes.append(std.testing.allocator, .{
        .kind = kind,
        .parent = parent_index,
        .end = index + 1,
        .key = @fromBackingInt(index),
        .layout = .{
            .direction = box.direction,
            .align_main = box.align_main,
            .align_cross = box.align_cross,
            .width = box.width,
            .height = box.height,
            .padding = box.padding,
            .gap = box.gap,
            .scroll = box.scroll,
        },
        .paint = .{
            .background = box.background,
            .border_color = box.border.color,
            .border_widths = box.border.widths,
            .radius = box.radius,
        },
        .payload = 0,
        .rect = stale,
    });
    const ends = tape.nodes.items(.end);
    const parents = tape.nodes.items(.parent);
    var ancestor = parent_index;
    while (true) : (ancestor = parents[ancestor]) {
        // Declaration order: the new element comes right after the last
        // descendant of each of its ancestors.
        assert(ancestor == index or ends[ancestor] == index);
        ends[ancestor] = index + 1;
        if (ancestor == 0) break;
    }
    return @fromBackingInt(index);
}

/// A rectangle that no test expects, so that one layout forgot shows.
const stale: geometry.Rect = .{
    .x = std.math.nan(f32),
    .y = std.math.nan(f32),
    .w = std.math.nan(f32),
    .h = std.math.nan(f32),
};

/// For a tape with no slot.
fn noLeaf(_: void, _: Tape.Node, _: ?f32) Allocator.Error!geometry.Size {
    unreachable;
}

/// Lays out a tape that has no slot, and then its mirror image across the
/// diagonal, which must come out as the mirror image of its rectangles.
/// Only a slot tells one axis from the other, so every rule a test checks
/// this way holds along both.
fn runBothWays(tape: *Tape, space: Space) !geometry.Size {
    const size = try run(Allocator.Error, tape, space, {}, noLeaf);

    var mirror: Tape = .{ .nodes = try tape.nodes.clone(std.testing.allocator) };
    defer mirror.deinit(std.testing.allocator);
    @memset(mirror.nodes.items(.rect), stale);
    for (mirror.nodes.items(.layout)) |*layout| {
        layout.direction = switch (layout.direction) {
            .row => .column,
            .column => .row,
        };
        std.mem.swap(style.Sizing, &layout.width, &layout.height);
        layout.scroll = switch (layout.scroll) {
            .vertical => .horizontal,
            .horizontal => .vertical,
            .none, .both => layout.scroll,
        };
        const padding = layout.padding;
        layout.padding = .{ .top = padding.left, .right = padding.bottom, .bottom = padding.right, .left = padding.top };
    }
    const mirror_size = try run(Allocator.Error, &mirror, .{ .width = space.height, .height = space.width, .scale = space.scale }, {}, noLeaf);

    try std.testing.expectEqual(geometry.Size{ .w = size.h, .h = size.w }, mirror_size);
    for (tape.nodes.items(.rect), mirror.nodes.items(.rect)) |rect, mirrored| {
        try std.testing.expectEqual(geometry.Rect{ .x = rect.y, .y = rect.x, .w = rect.h, .h = rect.w }, mirrored);
    }
    return size;
}

fn fixed(width: f32, height: f32) style.Box {
    return .{ .width = .{ .fixed = width }, .height = .{ .fixed = height } };
}

fn expectRects(expected: []const geometry.Rect, tape: Tape) !void {
    try std.testing.expectEqualSlices(geometry.Rect, expected, tape.nodes.items(.rect));
}

test "a column of fixed boxes with padding and gap" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .padding = .{ .top = 10, .right = 20, .bottom = 30, .left = 40 }, .gap = 5 });
    _ = try append(&tape, .box, root, fixed(100, 20));
    _ = try append(&tape, .box, root, fixed(60, 30));
    _ = try append(&tape, .box, root, fixed(80, 10));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The root fits: 40 + 100 + 20 wide, and 10 + 20 + 5 + 30 + 5 + 10 + 30 high.
    try std.testing.expectEqual(geometry.Size{ .w = 160, .h = 110 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 160, .h = 110 },
        .{ .x = 40, .y = 10, .w = 100, .h = 20 },
        .{ .x = 40, .y = 35, .w = 60, .h = 30 },
        .{ .x = 40, .y = 70, .w = 80, .h = 10 },
    }, tape);
}

test "grow shares the free space by weight" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
    _ = try append(&tape, .box, root, .{ .width = .{ .grow = 1 }, .height = .fill });
    _ = try append(&tape, .box, root, fixed(50, 20));
    _ = try append(&tape, .box, root, .{ .width = .{ .grow = 3 }, .height = .{ .fixed = 20 } });

    const size = try runBothWays(&tape, .{ .width = 400, .height = 100 });

    // The content box is 380 wide. The fixed box and two gaps leave 310,
    // which is 77.5 for each unit of weight. The edge at 87.5 snaps to 88.
    try std.testing.expectEqual(geometry.Size{ .w = 400, .h = 100 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 400, .h = 100 },
        .{ .x = 10, .y = 10, .w = 78, .h = 80 },
        .{ .x = 98, .y = 10, .w = 50, .h = 20 },
        .{ .x = 158, .y = 10, .w = 232, .h = 20 },
    }, tape);
}

test "a growing child keeps at least its content" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 300 }, .height = .{ .fixed = 40 } });
    const wide = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, wide, fixed(200, 10));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // A third of 300 is less than the first child's content, so it keeps
    // 200 and the other two share the 100 that is left.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 40 },
        .{ .x = 0, .y = 0, .w = 200, .h = 40 },
        .{ .x = 0, .y = 0, .w = 200, .h = 10 },
        .{ .x = 200, .y = 0, .w = 50, .h = 40 },
        .{ .x = 250, .y = 0, .w = 50, .h = 40 },
    }, tape);
}

test "growing children leave the sharing one at a time" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(300, 10);
    box.direction = .row;
    const root = try append(&tape, .box, null, box);
    const first = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, first, fixed(150, 10));
    const second = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, second, fixed(80, 10));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // A third of 300 is 100, which only the first child's content exceeds.
    // Without it the other two would get 75 each, and now the second
    // child's content exceeds that. The third takes the 70 that is left.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 10 },
        .{ .x = 0, .y = 0, .w = 150, .h = 10 },
        .{ .x = 0, .y = 0, .w = 150, .h = 10 },
        .{ .x = 150, .y = 0, .w = 80, .h = 10 },
        .{ .x = 150, .y = 0, .w = 80, .h = 10 },
        .{ .x = 230, .y = 0, .w = 70, .h = 10 },
    }, tape);
}

test "a weight of zero takes no share" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 20);
    box.direction = .row;
    box.align_main = .end;
    const root = try append(&tape, .box, null, box);
    const child = try append(&tape, .box, root, .{ .width = .{ .grow = 0 } });
    _ = try append(&tape, .box, child, fixed(30, 20));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The child keeps its content, and since nothing grows, the alignment
    // places it.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 70, .y = 0, .w = 30, .h = 20 },
        .{ .x = 70, .y = 0, .w = 30, .h = 20 },
    }, tape);
}

test "percent and grow share a row" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(200, 10);
    box.direction = .row;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.25 }, .height = .fill });
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 10 },
        .{ .x = 0, .y = 0, .w = 50, .h = 10 },
        .{ .x = 50, .y = 0, .w = 150, .h = 10 },
    }, tape);
}

test "a percent child adds nothing to a parent that fits" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .gap = 10 });
    _ = try append(&tape, .box, root, fixed(100, 20));
    const half = try append(&tape, .box, root, .{ .width = .{ .percent = 0.5 }, .height = .{ .fixed = 10 } });
    _ = try append(&tape, .box, half, fixed(40, 5));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The root fits the fixed child and the gap, and not the 40 inside the
    // percent child. Half of the root's content box is 55, and the percent
    // child overflows by it.
    try std.testing.expectEqual(geometry.Size{ .w = 110, .h = 20 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 110, .h = 20 },
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 110, .y = 0, .w = 55, .h = 10 },
        .{ .x = 110, .y = 0, .w = 40, .h = 5 },
    }, tape);
}

test "percent is a fraction of the parent's content box" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .percent = 0.5 }, .height = .{ .percent = 1 }, .padding = .all(20) });
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.25 }, .height = .{ .percent = 0.5 } });
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.75 }, .height = .{ .percent = 1 } });

    const size = try runBothWays(&tape, .{ .width = 880, .height = 240 });

    // The root is half of 880 wide, and its content box is 400 by 200.
    try std.testing.expectEqual(geometry.Size{ .w = 440, .h = 240 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 440, .h = 240 },
        .{ .x = 20, .y = 20, .w = 100, .h = 100 },
        .{ .x = 120, .y = 20, .w = 300, .h = 200 },
    }, tape);
}

test "fit wraps its children and their padding" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .padding = .all(4), .gap = 6 });
    const column = try append(&tape, .box, root, .{ .padding = .symmetric(3, 2), .gap = 1 });
    _ = try append(&tape, .box, column, fixed(30, 10));
    _ = try append(&tape, .box, column, fixed(50, 20));
    _ = try append(&tape, .box, root, fixed(20, 60));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The column is 3 + 50 + 3 wide and 2 + 10 + 1 + 20 + 2 high. The root
    // is 4 + 56 + 6 + 20 + 4 wide, and as high as its taller child and
    // padding.
    try std.testing.expectEqual(geometry.Size{ .w = 90, .h = 68 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 90, .h = 68 },
        .{ .x = 4, .y = 4, .w = 56, .h = 35 },
        .{ .x = 7, .y = 6, .w = 30, .h = 10 },
        .{ .x = 7, .y = 17, .w = 50, .h = 20 },
        .{ .x = 66, .y = 4, .w = 20, .h = 60 },
    }, tape);
}

test "fit stays between its min and max" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .gap = 10 });
    const small = try append(&tape, .box, root, .{
        .width = .{ .fit = .{ .min = 100 } },
        .height = .{ .fit = .{ .min = 50 } },
    });
    _ = try append(&tape, .box, small, fixed(30, 20));
    const large = try append(&tape, .box, root, .{
        .width = .{ .fit = .{ .max = 40 } },
        .height = .{ .fit = .{ .max = 15 } },
    });
    _ = try append(&tape, .box, large, fixed(70, 30));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The child of the second box is larger than the box may be, and
    // overflows it.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 75 },
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 0, .w = 30, .h = 20 },
        .{ .x = 0, .y = 60, .w = 40, .h = 15 },
        .{ .x = 0, .y = 60, .w = 70, .h = 30 },
    }, tape);
}

test "align_main places children in the free space" {
    const Case = struct { align_main: style.AlignMain, positions: [3]f32 };
    // Three children of 20 with gaps of 5 take 70 of the 100.
    const cases = [_]Case{
        .{ .align_main = .start, .positions = .{ 0, 25, 50 } },
        .{ .align_main = .center, .positions = .{ 15, 40, 65 } },
        .{ .align_main = .end, .positions = .{ 30, 55, 80 } },
        .{ .align_main = .space_between, .positions = .{ 0, 40, 80 } },
    };
    for (cases) |case| {
        for ([_]style.Direction{ .row, .column }) |direction| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            var box = fixed(100, 100);
            box.direction = direction;
            box.align_main = case.align_main;
            box.gap = 5;
            const root = try append(&tape, .box, null, box);
            for (0..3) |_| _ = try append(&tape, .box, root, fixed(20, 20));

            _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

            for (case.positions, tape.nodes.items(.rect)[1..]) |position, rect| {
                const expected: geometry.Rect = switch (direction) {
                    .row => .{ .x = position, .y = 0, .w = 20, .h = 20 },
                    .column => .{ .x = 0, .y = position, .w = 20, .h = 20 },
                };
                try std.testing.expectEqual(expected, rect);
            }
        }
    }
}

test "space_between with one child starts at the start" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 100);
    box.direction = .row;
    box.align_main = .space_between;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(20, 20));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 20, .h = 20 },
    }, tape);
}

test "align_main does nothing when a child grows" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 20);
    box.direction = .row;
    box.align_main = .end;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(20, 20));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 0, .w = 20, .h = 20 },
        .{ .x = 20, .y = 0, .w = 80, .h = 20 },
    }, tape);
}

test "align_cross places a child across the direction" {
    const Case = struct { align_cross: style.AlignCross, position: f32, extent: f32 };
    // A child that fits 20 of content, in a content box of 100.
    const cases = [_]Case{
        .{ .align_cross = .start, .position = 0, .extent = 20 },
        .{ .align_cross = .center, .position = 40, .extent = 20 },
        .{ .align_cross = .end, .position = 80, .extent = 20 },
        .{ .align_cross = .stretch, .position = 0, .extent = 100 },
    };
    for (cases) |case| {
        for ([_]style.Direction{ .row, .column }) |direction| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            var box = fixed(100, 100);
            box.direction = direction;
            box.align_cross = case.align_cross;
            const root = try append(&tape, .box, null, box);
            const child = try append(&tape, .box, root, .{});
            _ = try append(&tape, .box, child, fixed(20, 20));

            _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

            const expected: geometry.Rect = switch (direction) {
                .row => .{ .x = 0, .y = case.position, .w = 20, .h = case.extent },
                .column => .{ .x = case.position, .y = 0, .w = case.extent, .h = 20 },
            };
            try std.testing.expectEqual(expected, tape.nodes.items(.rect)[1]);
        }
    }
}

test "stretch leaves a fixed child alone and stops at a max" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 100);
    box.direction = .row;
    box.align_cross = .stretch;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(10, 30));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 10 }, .height = .{ .fit = .{ .max = 60 } } });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 10, .h = 30 },
        .{ .x = 10, .y = 0, .w = 10, .h = 60 },
    }, tape);
}

test "growing and stretching across keep at least the content" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 20);
    box.direction = .row;
    box.align_cross = .stretch;
    const root = try append(&tape, .box, null, box);
    const growing = try append(&tape, .box, root, .{ .height = .fill });
    _ = try append(&tape, .box, growing, fixed(30, 50));
    const stretched = try append(&tape, .box, root, .{});
    _ = try append(&tape, .box, stretched, fixed(30, 40));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 0, .w = 30, .h = 50 },
        .{ .x = 0, .y = 0, .w = 30, .h = 50 },
        .{ .x = 30, .y = 0, .w = 30, .h = 40 },
        .{ .x = 30, .y = 0, .w = 30, .h = 40 },
    }, tape);
}

test "children that do not fit overflow" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 30);
    box.direction = .row;
    box.align_main = .center;
    box.align_cross = .center;
    box.gap = 10;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(60, 50));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .{ .fixed = 10 } });
    _ = try append(&tape, .box, root, fixed(60, 10));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // Free space is never negative: the children start at the start on both
    // axes and run past the far edges, and the growing child gets nothing.
    try std.testing.expectEqual(geometry.Size{ .w = 100, .h = 30 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 30 },
        .{ .x = 0, .y = 0, .w = 60, .h = 50 },
        .{ .x = 70, .y = 10, .w = 0, .h = 10 },
        .{ .x = 80, .y = 10, .w = 60, .h = 10 },
    }, tape);
}

test "children that overflow start at the start under every alignment" {
    for ([_]style.AlignMain{ .start, .center, .end, .space_between }) |align_main| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        var box = fixed(100, 20);
        box.direction = .row;
        box.align_main = align_main;
        const root = try append(&tape, .box, null, box);
        _ = try append(&tape, .box, root, fixed(80, 20));
        _ = try append(&tape, .box, root, fixed(80, 20));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 100, .h = 20 },
            .{ .x = 0, .y = 0, .w = 80, .h = 20 },
            .{ .x = 80, .y = 0, .w = 80, .h = 20 },
        }, tape);
    }
}

test "nested rows and columns" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
    const header = try append(&tape, .box, root, .{ .direction = .row, .width = .fill, .padding = .all(5), .gap = 5, .align_cross = .center });
    _ = try append(&tape, .box, header, fixed(40, 20));
    _ = try append(&tape, .box, header, .{ .width = .fill, .height = .{ .fixed = 10 } });
    _ = try append(&tape, .box, header, fixed(40, 30));
    const body = try append(&tape, .box, root, .{ .direction = .row, .width = .fill, .height = .fill, .gap = 10 });
    const sidebar = try append(&tape, .box, body, .{ .width = .{ .fixed = 100 }, .height = .fill, .gap = 4 });
    _ = try append(&tape, .box, sidebar, .{ .width = .fill, .height = .{ .fixed = 20 } });
    _ = try append(&tape, .box, sidebar, .{ .width = .fill, .height = .{ .fixed = 20 } });
    const main = try append(&tape, .box, body, .{ .width = .fill, .height = .fill, .align_main = .end, .align_cross = .end });
    _ = try append(&tape, .box, main, fixed(50, 25));

    const size = try runBothWays(&tape, .{ .width = 500, .height = 300 });

    try std.testing.expectEqual(geometry.Size{ .w = 500, .h = 300 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 500, .h = 300 },
        // The header is as high as its tallest child and its padding.
        .{ .x = 10, .y = 10, .w = 480, .h = 40 },
        .{ .x = 15, .y = 20, .w = 40, .h = 20 },
        .{ .x = 60, .y = 25, .w = 380, .h = 10 },
        .{ .x = 445, .y = 15, .w = 40, .h = 30 },
        // The body takes what the header and the gap leave of 280.
        .{ .x = 10, .y = 60, .w = 480, .h = 230 },
        .{ .x = 10, .y = 60, .w = 100, .h = 230 },
        .{ .x = 10, .y = 60, .w = 100, .h = 20 },
        .{ .x = 10, .y = 84, .w = 100, .h = 20 },
        .{ .x = 120, .y = 60, .w = 370, .h = 230 },
        .{ .x = 440, .y = 265, .w = 50, .h = 25 },
    }, tape);
}

test "boxes nested a hundred deep" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var innermost = try append(&tape, .box, null, .{ .padding = .all(1) });
    for (1..100) |_| innermost = try append(&tape, .box, innermost, .{ .padding = .all(1) });
    _ = try append(&tape, .box, innermost, fixed(10, 10));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try std.testing.expectEqual(geometry.Size{ .w = 210, .h = 210 }, size);
    const rects = tape.nodes.items(.rect);
    for (rects[0..100], 0..) |rect, depth| {
        const inset: f32 = @floatFromInt(depth);
        try std.testing.expectEqual(geometry.Rect{ .x = inset, .y = inset, .w = 210 - (2 * inset), .h = 210 - (2 * inset) }, rect);
    }
    try std.testing.expectEqual(geometry.Rect{ .x = 100, .y = 100, .w = 10, .h = 10 }, rects[100]);
}

test "laying out again reads nothing from the time before" {
    const gpa = std.testing.allocator;
    var tape: Tape = .empty;
    defer tape.deinit(gpa);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(7), .gap = 3, .align_cross = .center });
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .{ .percent = 0.5 } });
    const middle = try append(&tape, .box, root, .{ .padding = .all(2) });
    _ = try append(&tape, .box, middle, fixed(33, 21));
    _ = try append(&tape, .box, root, .{ .width = .{ .grow = 2 }, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 500, .height = 300 });
    const first = try gpa.dupe(geometry.Rect, tape.nodes.items(.rect));
    defer gpa.free(first);
    _ = try runBothWays(&tape, .{ .width = 641, .height = 479, .scale = 1.25 });
    _ = try runBothWays(&tape, .{ .width = 500, .height = 300 });

    try expectRects(first, tape);
}

test "a border takes no layout space" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .padding = .all(2), .border = .{ .widths = .all(8), .color = .rgb(0xffffff) } });
    _ = try append(&tape, .box, root, fixed(10, 10));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 14, .h = 14 },
        .{ .x = 2, .y = 2, .w = 10, .h = 10 },
    }, tape);
}

test "an empty tape has no size" {
    var tape: Tape = .empty;
    try std.testing.expectEqual(geometry.Size{}, try runBothWays(&tape, .{ .width = 800, .height = 600 }));
}

test "a root that grows fits its content where the space has no bound" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .fill, .height = .{ .percent = 0.5 }, .padding = .all(5) });
    _ = try append(&tape, .box, root, fixed(30, 40));

    const size = try runBothWays(&tape, .{ .width = std.math.inf(f32), .height = std.math.inf(f32) });

    try std.testing.expectEqual(geometry.Size{ .w = 40, .h = 50 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 40, .h = 50 },
        .{ .x = 5, .y = 5, .w = 30, .h = 40 },
    }, tape);
}

/// A leaf like a paragraph: it is `line` on one line, and in a narrower
/// width it breaks into as many lines as it needs.
const Paragraph = struct {
    line: geometry.Size,
    calls: std.ArrayList(Call),

    const Call = struct { node: Tape.Node, width: ?f32 };

    fn leafSize(paragraph: *Paragraph, node: Tape.Node, width: ?f32) Allocator.Error!geometry.Size {
        try paragraph.calls.appendBounded(.{ .node = node, .width = width });
        const available = width orelse return paragraph.line;
        return .{
            .w = @min(paragraph.line.w, available),
            .h = @ceil(paragraph.line.w / available) * paragraph.line.h,
        };
    }
};

test "a scroll container that grows takes its share, and its children run past its far edge" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, fixed(100, 100));
    _ = try append(&tape, .box, root, fixed(100, 20));
    const list = try append(&tape, .box, root, .{ .width = .fill, .height = .fill, .padding = .all(4), .gap = 2, .scroll = .vertical });
    for (0..4) |_| _ = try append(&tape, .box, list, fixed(30, 25));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The list's content is 4 + 4 * 25 + 3 * 2 + 4 = 114 high. It takes
    // the 80 below the bar, and its last child ends at 20 + 4 + 106 = 130,
    // past the list's bottom edge at 100. Across, it still fits nothing
    // larger than the root gives it.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 20, .w = 100, .h = 80 },
        .{ .x = 4, .y = 24, .w = 30, .h = 25 },
        .{ .x = 4, .y = 51, .w = 30, .h = 25 },
        .{ .x = 4, .y = 78, .w = 30, .h = 25 },
        .{ .x = 4, .y = 105, .w = 30, .h = 25 },
    }, tape);
}

test "a scroll container that fits its content is as large as it, up to its max" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .gap = 10 });
    const short = try append(&tape, .box, root, .{ .scroll = .vertical });
    _ = try append(&tape, .box, short, fixed(20, 30));
    const capped = try append(&tape, .box, root, .{ .height = .{ .fit = .{ .max = 40 } }, .scroll = .vertical });
    for (0..3) |_| _ = try append(&tape, .box, capped, fixed(20, 30));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 50, .h = 40 },
        .{ .x = 0, .y = 0, .w = 20, .h = 30 },
        .{ .x = 0, .y = 0, .w = 20, .h = 30 },
        .{ .x = 30, .y = 0, .w = 20, .h = 40 },
        .{ .x = 30, .y = 0, .w = 20, .h = 30 },
        .{ .x = 30, .y = 30, .w = 20, .h = 30 },
        .{ .x = 30, .y = 60, .w = 20, .h = 30 },
    }, tape);
}

test "a scroll container at the root of a space with no bound is as large as its padding along its axis" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .fill, .height = .fill, .padding = .all(6), .scroll = .vertical });
    _ = try append(&tape, .box, root, fixed(40, 500));

    // This is how a view whose root scrolls is measured for its slot: it
    // asks for no more than its padding, so the slot decides its height.
    const size = try runBothWays(&tape, .{ .width = std.math.inf(f32), .height = std.math.inf(f32) });

    try std.testing.expectEqual(geometry.Size{ .w = 52, .h = 12 }, size);
}

test "a slot that fits is asked for its content, then for its height" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .padding = .all(10) });
    const slot = try append(&tape, .slot, root, .{});
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try std.testing.expectEqual(geometry.Size{ .w = 140, .h = 36 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 140, .h = 36 },
        .{ .x = 10, .y = 10, .w = 120, .h = 16 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 120 },
    }, paragraph.calls.items);
}

test "a slot given a width is asked only for its height" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 200 }, .gap = 10 });
    _ = try append(&tape, .box, root, fixed(110, 20));
    const slot = try append(&tape, .slot, root, .{ .width = .fill, .padding = .symmetric(10, 2) });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    // The slot is 80 wide and its content box 60, so 120 of content takes
    // two lines, and the root is as high as the slot.
    try std.testing.expectEqual(geometry.Size{ .w = 200, .h = 36 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 36 },
        .{ .x = 0, .y = 0, .w = 110, .h = 20 },
        .{ .x = 120, .y = 0, .w = 80, .h = 36 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = 60 },
    }, paragraph.calls.items);
}

test "a slot's max makes its content wrap" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{});
    const slot = try append(&tape, .slot, root, .{ .width = .{ .fit = .{ .max = 60 } } });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try std.testing.expectEqual(geometry.Size{ .w = 60, .h = 32 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 60, .h = 32 },
        .{ .x = 0, .y = 0, .w = 60, .h = 32 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 60 },
    }, paragraph.calls.items);
}

test "a slot that is stretched is asked for its height at the stretched width" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 200 }, .align_cross = .stretch });
    const slot = try append(&tape, .slot, root, .{});
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 16 },
        .{ .x = 0, .y = 0, .w = 200, .h = 16 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 200 },
    }, paragraph.calls.items);
}

test "a slot with a height of its own is still told its width" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 100 } });
    const first = try append(&tape, .slot, root, .{ .width = .fill, .height = .{ .fixed = 50 } });
    const second = try append(&tape, .slot, root, .{ .width = .{ .percent = 0.5 }, .height = .{ .fixed = 5 } });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 55 },
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 50, .w = 50, .h = 5 },
    }, tape);
    // Heights go up, so the later slot is asked first.
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = second, .width = 50 },
        .{ .node = first, .width = 100 },
    }, paragraph.calls.items);
}

test "a tape that is one slot" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const slot = try append(&tape, .slot, null, .{ .padding = .all(4) });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try std.testing.expectEqual(geometry.Size{ .w = 128, .h = 24 }, size);
    try expectRects(&.{.{ .x = 0, .y = 0, .w = 128, .h = 24 }}, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 120 },
    }, paragraph.calls.items);
}

test "a failure to size a slot fails the layout" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{});
    _ = try append(&tape, .slot, root, .{});
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&.{}) };

    try std.testing.expectError(error.OutOfMemory, run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize));
}

test "edges snap to device pixels at scale 1.5" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .fill, .height = .fill, .align_cross = .center });
    for (0..5) |_| _ = try append(&tape, .box, root, fixed(10.3, 7.7));

    const scale = 1.5;
    const size = try runBothWays(&tape, .{ .width = 200, .height = 100, .scale = scale });

    try std.testing.expectEqual(geometry.Size{ .w = 200, .h = 100 }, size);
    // A child is 15.45 device pixels wide. Its size snapped alone is 15,
    // which would put the fifth child's far edge at 75. The edges are at 0,
    // 15.45, 30.9, 46.35, 61.8 and 77.25, and each snaps by itself, so the
    // children are 15 and 16 wide in turn and each starts where the one
    // before it ends.
    const edges = [_]f32{ 0, 15, 31, 46, 62, 77 };
    // Dividing by the scale and multiplying again can be off by one bit.
    const tolerance = 1e-4;
    for (tape.nodes.items(.rect)[1..], edges[0..5], edges[1..6]) |rect, low, high| {
        try std.testing.expectApproxEqAbs(low, rect.x * scale, tolerance);
        try std.testing.expectApproxEqAbs(high, (rect.x + rect.w) * scale, tolerance);
        // Centered in 100, a child of 7.7 has its edges at 46.15 and 53.85,
        // which are 69.225 and 80.775 device pixels.
        try std.testing.expectApproxEqAbs(69, rect.y * scale, tolerance);
        try std.testing.expectApproxEqAbs(81, (rect.y + rect.h) * scale, tolerance);
    }
}

/// The grid of `bench/scenes.md`.
const Grid = struct {
    rows: u32,
    cells: u32,
    cell_h: f32,
    row_pad: f32,
    gap: f32,
    fixed_w: f32,
    root_pad: f32,

    const small: Grid = .{ .rows = 50, .cells = 20, .cell_h = 12, .row_pad = 2, .gap = 2, .fixed_w = 48, .root_pad = 8 };
    const large: Grid = .{ .rows = 100, .cells = 100, .cell_h = 6, .row_pad = 1, .gap = 2, .fixed_w = 8, .root_pad = 8 };

    fn build(grid: Grid, tape: *Tape) !void {
        const root = try append(tape, .box, null, .{ .width = .fill, .height = .fill, .padding = .all(grid.root_pad), .gap = grid.gap });
        for (0..grid.rows) |_| {
            const row = try append(tape, .box, root, .{ .direction = .row, .width = .fill, .padding = .all(grid.row_pad), .gap = grid.gap });
            for (0..grid.cells) |c| _ = try append(tape, .box, row, .{
                .width = if (c % 2 == 0) .fill else .{ .fixed = grid.fixed_w },
                .height = .{ .fixed = grid.cell_h },
            });
        }
    }

    fn rowRect(grid: Grid, tape: Tape, r: u32) geometry.Rect {
        return tape.nodes.items(.rect)[1 + (r * (grid.cells + 1))];
    }

    fn cellRect(grid: Grid, tape: Tape, r: u32, c: u32) geometry.Rect {
        return tape.nodes.items(.rect)[1 + (r * (grid.cells + 1)) + 1 + c];
    }

    /// What holds for every cell, whatever the sizes are.
    fn expectRows(grid: Grid, tape: Tape) !void {
        for (0..grid.rows) |r| {
            const row_rect = grid.rowRect(tape, @intCast(r));
            var edge = row_rect.x + grid.row_pad;
            for (0..grid.cells) |c| {
                const rect = grid.cellRect(tape, @intCast(r), @intCast(c));
                try std.testing.expectEqual(edge, rect.x);
                try std.testing.expectEqual(row_rect.y + grid.row_pad, rect.y);
                try std.testing.expectEqual(grid.cell_h, rect.h);
                if (c % 2 == 1) try std.testing.expectEqual(grid.fixed_w, rect.w);
                edge = rect.x + rect.w + grid.gap;
            }
            try std.testing.expectEqual(row_rect.x + row_rect.w - grid.row_pad, edge - grid.gap);
        }
    }
};

test "the small grid of the benchmark" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const grid: Grid = .small;
    try grid.build(&tape);
    try std.testing.expectEqual(1051, tape.nodes.len);

    const size = try runBothWays(&tape, .{ .width = 1920, .height = 1080 });

    try std.testing.expectEqual(geometry.Size{ .w = 1920, .h = 1080 }, size);
    // A row is 1920 - 16 wide and 12 + 4 high, and rows are 18 apart.
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 8, .w = 1904, .h = 16 }, grid.rowRect(tape, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 890, .w = 1904, .h = 16 }, grid.rowRect(tape, 49));
    // A row's content box is 1900 wide. Ten fixed cells take 480 and
    // nineteen gaps 38, so each growing cell gets 138.2, and a pair of
    // cells with its gaps is 190.2 long. Edges: 10, 148.2, 150.2, 198.2,
    // 200.2, 338.4, 340.4, 388.4, 390.4, 528.6.
    try std.testing.expectEqual(geometry.Rect{ .x = 10, .y = 10, .w = 138, .h = 12 }, grid.cellRect(tape, 0, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 150, .y = 10, .w = 48, .h = 12 }, grid.cellRect(tape, 0, 1));
    try std.testing.expectEqual(geometry.Rect{ .x = 200, .y = 10, .w = 138, .h = 12 }, grid.cellRect(tape, 0, 2));
    try std.testing.expectEqual(geometry.Rect{ .x = 390, .y = 10, .w = 139, .h = 12 }, grid.cellRect(tape, 0, 4));
    // The last cell starts at 10 + 9 * 190.2 + 140.2 and ends on the
    // content box's far edge, 1910.
    try std.testing.expectEqual(geometry.Rect{ .x = 1862, .y = 892, .w = 48, .h = 12 }, grid.cellRect(tape, 49, 19));
    try grid.expectRows(tape);
}

test "the large grid of the benchmark" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const grid: Grid = .large;
    try grid.build(&tape);
    try std.testing.expectEqual(10101, tape.nodes.len);

    const size = try runBothWays(&tape, .{ .width = 1920, .height = 1080 });

    try std.testing.expectEqual(geometry.Size{ .w = 1920, .h = 1080 }, size);
    // A row is 6 + 2 high, and rows are 10 apart.
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 8, .w = 1904, .h = 8 }, grid.rowRect(tape, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 998, .w = 1904, .h = 8 }, grid.rowRect(tape, 99));
    // A row's content box is 1902 wide. Fifty fixed cells take 400 and
    // ninety-nine gaps 198, so each growing cell gets 26.08, and a pair of
    // cells with its gaps is 38.08 long. Edges: 9, 35.08, 37.08, 45.08.
    try std.testing.expectEqual(geometry.Rect{ .x = 9, .y = 9, .w = 26, .h = 6 }, grid.cellRect(tape, 0, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 37, .y = 9, .w = 8, .h = 6 }, grid.cellRect(tape, 0, 1));
    // The seventh pair starts at 9 + 6 * 38.08 = 237.48. Its edges are
    // 237.48, 263.56, 265.56 and 273.56, so its growing cell is 27 wide.
    try std.testing.expectEqual(geometry.Rect{ .x = 237, .y = 9, .w = 27, .h = 6 }, grid.cellRect(tape, 0, 12));
    try std.testing.expectEqual(geometry.Rect{ .x = 266, .y = 9, .w = 8, .h = 6 }, grid.cellRect(tape, 0, 13));
    // The last cell ends on the content box's far edge, 1911.
    try std.testing.expectEqual(geometry.Rect{ .x = 1903, .y = 999, .w = 8, .h = 6 }, grid.cellRect(tape, 99, 99));
    try grid.expectRows(tape);
}
