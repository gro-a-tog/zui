//! Where a caret can stand in a shaped line, and which of those places is
//! nearest to a point.
//!
//! A caret stands on a grapheme cluster boundary, as `edit.Field` keeps it.
//! On screen it stands at the leading edge of the shaped cluster that starts
//! there: the left edge in left-to-right text and the right edge in
//! right-to-left text. A boundary inside a shaped cluster, such as one
//! between the letters of a ligature, gets a share of the cluster's width
//! for each grapheme cluster before it. The end of the text stands at the
//! trailing edge of the last cluster in text order.
//!
//! The caller owns the lists, and each function that grows one takes the
//! allocator, as std's unmanaged containers do (std/array_list.zig). A
//! lookup by offset is `std.sort.lowerBound` over the edges in text order
//! (std/sort.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const grapheme = @import("../edit/grapheme.zig");
const text = @import("../text.zig");

/// A place a caret can stand: a boundary in the text, and how far the caret
/// is from the line's origin, in the units of the glyphs' positions.
pub const Edge = struct {
    offset: u32,
    x: f32,
};

/// The glyphs of one shaped cluster taken together: where the cluster
/// starts in the text, how far its glyphs reach to either side, and which
/// way it reads.
pub const Cluster = struct {
    start: u32,
    left: f32,
    right: f32,
    is_rtl: bool,

    /// Where a caret stands that is before the cluster in text order.
    fn leading(cluster: Cluster) f32 {
        return if (cluster.is_rtl) cluster.right else cluster.left;
    }

    /// Where a caret stands that is after the cluster in text order.
    fn trailing(cluster: Cluster) f32 {
        return if (cluster.is_rtl) cluster.left else cluster.right;
    }
};

/// Fills `out` with one edge for each grapheme cluster boundary of `bytes`,
/// the start and the end included, in text order. `glyphs` are the glyphs
/// `bytes` shaped to, in visual order, each with the offset of its cluster.
/// `clusters` is room to work in, which keeps its capacity between calls as
/// `out` does.
pub fn edges(
    gpa: Allocator,
    glyphs: []const text.ShapedGlyph,
    bytes: []const u8,
    clusters: *std.ArrayList(Cluster),
    out: *std.ArrayList(Edge),
) Allocator.Error!void {
    try merge(gpa, glyphs, clusters);
    out.clearRetainingCapacity();
    const sorted = clusters.items;
    // The cluster that holds the boundary: the last one that starts at it or
    // before it.
    var holder: usize = 0;
    var offset: usize = 0;
    while (true) {
        while (holder + 1 < sorted.len and sorted[holder + 1].start <= offset) holder += 1;
        try out.append(gpa, .{ .offset = @intCast(offset), .x = position(bytes, sorted, holder, offset) });
        if (offset >= bytes.len) return;
        offset = grapheme.nextBoundary(bytes, offset);
    }
}

/// Returns where a caret at `offset` stands. `edges` must be in text order,
/// as `edges` fills them. An offset past the last edge stands at the last.
pub fn xOf(list: []const Edge, offset: usize) f32 {
    if (list.len == 0) return 0;
    const index = std.sort.lowerBound(Edge, list, offset, orderByOffset);
    return list[@min(index, list.len - 1)].x;
}

/// Returns the offset of the edge nearest to `x`. Of two edges as near, the
/// one first in text order wins. An empty list gives 0.
pub fn nearest(list: []const Edge, x: f32) u32 {
    var best: u32 = 0;
    var best_distance = std.math.inf(f32);
    for (list) |edge| {
        const distance = @abs(edge.x - x);
        if (distance < best_distance) {
            best = edge.offset;
            best_distance = distance;
        }
    }
    return best;
}

/// Returns the offset where the grapheme cluster under `x` starts: the
/// cluster whose edges hold `x` between them, in either reading direction.
/// Past either end of the line, the cluster at the nearer end. A list with
/// no cluster in it gives 0.
pub fn clusterAt(list: []const Edge, x: f32) u32 {
    if (list.len < 2) return 0;
    for (list[0 .. list.len - 1], list[1..]) |edge, after| {
        if (x >= @min(edge.x, after.x) and x < @max(edge.x, after.x)) return edge.offset;
    }
    const end = nearest(list, x);
    // The end of the text starts no cluster, and the last one ends there.
    return if (end == list[list.len - 1].offset) list[list.len - 2].offset else end;
}

fn orderByOffset(offset: usize, edge: Edge) std.math.Order {
    return std.math.order(offset, edge.offset);
}

/// Fills `clusters` with the shaped clusters of `glyphs`, in text order.
fn merge(gpa: Allocator, glyphs: []const text.ShapedGlyph, clusters: *std.ArrayList(Cluster)) Allocator.Error!void {
    clusters.clearRetainingCapacity();
    for (glyphs) |glyph| {
        if (clusters.items.len > 0) {
            const last = &clusters.items[clusters.items.len - 1];
            if (last.start == glyph.cluster) {
                last.left = @min(last.left, glyph.x);
                last.right = @max(last.right, glyph.x + glyph.advance);
                continue;
            }
        }
        try clusters.append(gpa, .{ .start = glyph.cluster, .left = glyph.x, .right = glyph.x + glyph.advance, .is_rtl = false });
    }
    // A cluster reads right to left where its neighbours on screen come
    // later in the text on its left or earlier on its right.
    const visual = clusters.items;
    for (visual, 0..) |*cluster, i| {
        cluster.is_rtl = (i + 1 < visual.len and visual[i + 1].start < cluster.start) or
            (i > 0 and visual[i - 1].start > cluster.start);
    }
    // Text that reads one way is in order already, and each run of the other
    // way is one reversal, which insertion sort undoes in place and costs
    // nothing for the rest.
    std.sort.insertion(Cluster, visual, {}, startsBefore);
    // A cluster whose glyphs a shaper reordered apart is one cluster.
    var len: usize = 0;
    for (visual) |cluster| {
        if (len > 0 and visual[len - 1].start == cluster.start) {
            visual[len - 1].left = @min(visual[len - 1].left, cluster.left);
            visual[len - 1].right = @max(visual[len - 1].right, cluster.right);
            continue;
        }
        visual[len] = cluster;
        len += 1;
    }
    clusters.shrinkRetainingCapacity(len);
}

fn startsBefore(_: void, a: Cluster, b: Cluster) bool {
    return a.start < b.start;
}

/// Where a caret at `offset` stands, when cluster `holder` of `sorted` holds
/// the boundary.
fn position(bytes: []const u8, sorted: []const Cluster, holder: usize, offset: usize) f32 {
    if (sorted.len == 0) return 0;
    if (offset >= bytes.len) return sorted[sorted.len - 1].trailing();
    const cluster = sorted[holder];
    if (offset <= cluster.start) return cluster.leading();
    const end = if (holder + 1 < sorted.len) sorted[holder + 1].start else bytes.len;
    const before: f32 = @floatFromInt(countClusters(bytes, cluster.start, offset));
    const all: f32 = @floatFromInt(countClusters(bytes, cluster.start, end));
    const share = (cluster.right - cluster.left) * (before / all);
    return if (cluster.is_rtl) cluster.right - share else cluster.left + share;
}

/// How many grapheme clusters lie between the boundary `start` and `end`.
/// The boundaries are those of the whole text, which a cluster's
/// neighbours decide.
fn countClusters(bytes: []const u8, start: usize, end: usize) usize {
    var count: usize = 0;
    var at = start;
    while (at < end) : (count += 1) at = grapheme.nextBoundary(bytes, at);
    return count;
}

const testing = std.testing;

/// The glyphs of a stack that gives each code point one glyph `advance`
/// wide, left to right, as `testing/Text.zig` does.
fn monospace(bytes: []const u8, advance: f32, out: []text.ShapedGlyph) []text.ShapedGlyph {
    var view = std.unicode.Utf8View.initUnchecked(bytes).iterator();
    var len: usize = 0;
    while (true) {
        const at = view.i;
        _ = view.nextCodepoint() orelse break;
        out[len] = .{ .glyph = 0, .font = @fromBackingInt(0), .x = advance * @as(f32, @floatFromInt(len)), .y = 0, .advance = advance, .cluster = @intCast(at) };
        len += 1;
    }
    return out[0..len];
}

fn expectEdges(expected: []const Edge, glyphs: []const text.ShapedGlyph, bytes: []const u8) !void {
    var clusters: std.ArrayList(Cluster) = .empty;
    defer clusters.deinit(testing.allocator);
    var out: std.ArrayList(Edge) = .empty;
    defer out.deinit(testing.allocator);
    try edges(testing.allocator, glyphs, bytes, &clusters, &out);
    try testing.expectEqualSlices(Edge, expected, out.items);
}

test "a caret stands at the left edge of each character of left-to-right text, and after the last" {
    var buffer: [8]text.ShapedGlyph = undefined;
    try expectEdges(&.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 1, .x = 7 },
        .{ .offset = 2, .x = 14 },
        .{ .offset = 3, .x = 21 },
    }, monospace("abc", 7, &buffer), "abc");
}

test "an empty text has one place for a caret, at the origin" {
    try expectEdges(&.{.{ .offset = 0, .x = 0 }}, &.{}, "");
}

test "a caret never stands between a letter and the mark that combines with it" {
    var buffer: [8]text.ShapedGlyph = undefined;
    const bytes = "e\u{301}x";
    // The stack gave the mark a glyph of its own, which is a cluster that
    // starts inside the grapheme cluster.
    try expectEdges(&.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 3, .x = 14 },
        .{ .offset = 4, .x = 21 },
    }, monospace(bytes, 7, &buffer), bytes);
}

test "a caret inside a ligature gets a share of its width for each letter before it" {
    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 21, .cluster = 0 },
        .{ .glyph = 2, .font = @fromBackingInt(0), .x = 21, .y = 0, .advance = 7, .cluster = 3 },
    };
    try expectEdges(&.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 1, .x = 7 },
        .{ .offset = 2, .x = 14 },
        .{ .offset = 3, .x = 21 },
        .{ .offset = 4, .x = 28 },
    }, &glyphs, "ffix");
}

test "in right-to-left text a caret stands at the right edge of the character after it" {
    // Two Hebrew letters, which a shaper puts on screen in reverse order.
    const bytes = "\u{5d0}\u{5d1}";
    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 2, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 7, .cluster = 2 },
        .{ .glyph = 1, .font = @fromBackingInt(0), .x = 7, .y = 0, .advance = 7, .cluster = 0 },
    };
    try expectEdges(&.{
        .{ .offset = 0, .x = 14 },
        .{ .offset = 2, .x = 7 },
        .{ .offset = 4, .x = 0 },
    }, &glyphs, bytes);
}

test xOf {
    const list = [_]Edge{ .{ .offset = 0, .x = 0 }, .{ .offset = 3, .x = 14 }, .{ .offset = 4, .x = 21 } };
    try testing.expectEqual(0, xOf(&list, 0));
    try testing.expectEqual(14, xOf(&list, 3));
    try testing.expectEqual(21, xOf(&list, 4));
    try testing.expectEqual(21, xOf(&list, 9));
    try testing.expectEqual(0, xOf(&.{}, 2));
}

test nearest {
    const list = [_]Edge{ .{ .offset = 0, .x = 0 }, .{ .offset = 1, .x = 7 }, .{ .offset = 2, .x = 14 } };
    try testing.expectEqual(1, nearest(&list, 8));
    try testing.expectEqual(1, nearest(&list, 10));
    try testing.expectEqual(2, nearest(&list, 11));
    try testing.expectEqual(2, nearest(&list, 100));
    try testing.expectEqual(0, nearest(&list, -5));
    // Halfway between two edges, the first in text order wins.
    try testing.expectEqual(0, nearest(&list, 3.5));
}

test clusterAt {
    // "abc", 7 wide each, left to right.
    const ltr = [_]Edge{ .{ .offset = 0, .x = 0 }, .{ .offset = 1, .x = 7 }, .{ .offset = 2, .x = 14 }, .{ .offset = 3, .x = 21 } };
    try testing.expectEqual(0, clusterAt(&ltr, 0));
    try testing.expectEqual(0, clusterAt(&ltr, 6.9));
    try testing.expectEqual(1, clusterAt(&ltr, 7));
    // On the right half of the last letter, where `nearest` finds the end.
    try testing.expectEqual(2, clusterAt(&ltr, 20));
    try testing.expectEqual(3, nearest(&ltr, 20));
    try testing.expectEqual(0, clusterAt(&ltr, -5));
    try testing.expectEqual(2, clusterAt(&ltr, 100));

    // Two Hebrew letters, which stand right to left.
    const rtl = [_]Edge{ .{ .offset = 0, .x = 14 }, .{ .offset = 2, .x = 7 }, .{ .offset = 4, .x = 0 } };
    try testing.expectEqual(0, clusterAt(&rtl, 10));
    try testing.expectEqual(2, clusterAt(&rtl, 3));
    try testing.expectEqual(0, clusterAt(&rtl, 20));
    try testing.expectEqual(2, clusterAt(&rtl, -3));

    try testing.expectEqual(0, clusterAt(&.{.{ .offset = 0, .x = 0 }}, 5));
    try testing.expectEqual(0, clusterAt(&.{}, 5));
}
