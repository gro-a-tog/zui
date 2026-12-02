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
//! In text that mixes directions, the glyphs come placed in visual order
//! with the level UAX #9 gave each, so a cluster reads right to left where
//! its level is odd. `visualNeighbor` finds the place an arrow key moves a
//! caret to on screen, as a browser's field moves it: to the nearest place
//! to its left or right, whichever way the text there reads.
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
/// `bytes` shaped to, where they stand on screen, each with the offset of
/// its cluster. `levels` is the embedding level of each glyph, or empty
/// for glyphs in visual order whose direction their neighbours tell.
/// `clusters` is room to work in, which keeps its capacity between calls as
/// `out` does.
pub fn edges(
    gpa: Allocator,
    glyphs: []const text.ShapedGlyph,
    levels: []const u8,
    bytes: []const u8,
    clusters: *std.ArrayList(Cluster),
    out: *std.ArrayList(Edge),
) Allocator.Error!void {
    try merge(gpa, glyphs, levels, clusters);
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

/// Which way an arrow key moves a caret on screen.
pub const Side = enum { left, right };

/// Returns the offset of the place a caret at `offset` moves to with the
/// arrow key toward `side`: the edge nearest to it on that side, on screen,
/// whatever order the text has there. Of two edges at one place, the one
/// nearer to `offset` in the text wins. Null when no edge is on that side.
pub fn visualNeighbor(list: []const Edge, offset: usize, side: Side) ?u32 {
    const x = xOf(list, offset);
    var best: ?Edge = null;
    for (list) |edge| {
        const is_beyond = switch (side) {
            .left => edge.x < x,
            .right => edge.x > x,
        };
        if (!is_beyond) continue;
        const current = best orelse {
            best = edge;
            continue;
        };
        const is_nearer = switch (side) {
            .left => edge.x > current.x,
            .right => edge.x < current.x,
        };
        const is_as_near = edge.x == current.x and textDistance(edge.offset, offset) < textDistance(current.offset, offset);
        if (is_nearer or is_as_near) best = edge;
    }
    return if (best) |edge| edge.offset else null;
}

fn textDistance(a: usize, b: usize) usize {
    return if (a > b) a - b else b - a;
}

/// Whether the places of `list` stand in text order from left to right,
/// as they do in text that reads one way, left to right.
pub fn isLeftToRight(list: []const Edge) bool {
    if (list.len < 2) return true;
    for (list[0 .. list.len - 1], list[1..]) |edge, after| {
        if (after.x < edge.x) return false;
    }
    return true;
}

/// Fills `clusters` with the shaped clusters of `glyphs`, in text order.
fn merge(gpa: Allocator, glyphs: []const text.ShapedGlyph, levels: []const u8, clusters: *std.ArrayList(Cluster)) Allocator.Error!void {
    clusters.clearRetainingCapacity();
    for (glyphs, 0..) |glyph, index| {
        if (clusters.items.len > 0) {
            const last = &clusters.items[clusters.items.len - 1];
            if (last.start == glyph.cluster) {
                last.left = @min(last.left, glyph.x);
                last.right = @max(last.right, glyph.x + glyph.advance);
                continue;
            }
        }
        const is_rtl = levels.len != 0 and levels[index] & 1 == 1;
        try clusters.append(gpa, .{ .start = glyph.cluster, .left = glyph.x, .right = glyph.x + glyph.advance, .is_rtl = is_rtl });
    }
    // Without levels, a cluster reads right to left where its neighbours on
    // screen come later in the text on its left or earlier on its right.
    const visual = clusters.items;
    if (levels.len == 0) for (visual, 0..) |*cluster, i| {
        cluster.is_rtl = (i + 1 < visual.len and visual[i + 1].start < cluster.start) or
            (i > 0 and visual[i - 1].start > cluster.start);
    };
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
    try edges(testing.allocator, glyphs, &.{}, bytes, &clusters, &out);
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

test "a Hebrew letter alone among Latin ones reads right to left by its level" {
    // "a", Hebrew alef and "b", each 7 wide: with its level the alef is a
    // right-to-left cluster, so a caret before it stands at its right edge.
    const bytes = "a\u{5d0}b";
    var buffer: [8]text.ShapedGlyph = undefined;
    const glyphs = monospace(bytes, 7, &buffer);
    var clusters: std.ArrayList(Cluster) = .empty;
    defer clusters.deinit(testing.allocator);
    var out: std.ArrayList(Edge) = .empty;
    defer out.deinit(testing.allocator);
    try edges(testing.allocator, glyphs, &.{ 0, 1, 0 }, bytes, &clusters, &out);
    try testing.expectEqualSlices(Edge, &.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 1, .x = 14 },
        .{ .offset = 3, .x = 14 },
        .{ .offset = 4, .x = 21 },
    }, out.items);
}

test visualNeighbor {
    // "ab" then two Hebrew letters, which stand reversed: the end of the
    // text stands at the left of the Hebrew, and the start of the Hebrew at
    // its right.
    const list = [_]Edge{ .{ .offset = 0, .x = 0 }, .{ .offset = 1, .x = 7 }, .{ .offset = 2, .x = 28 }, .{ .offset = 4, .x = 21 }, .{ .offset = 6, .x = 14 } };
    // Rightward on screen from offset 1: 14, which is the end, then 21,
    // then 28, and nothing past.
    try testing.expectEqual(6, visualNeighbor(&list, 1, .right));
    try testing.expectEqual(4, visualNeighbor(&list, 6, .right));
    try testing.expectEqual(2, visualNeighbor(&list, 4, .right));
    try testing.expectEqual(null, visualNeighbor(&list, 2, .right));
    try testing.expectEqual(4, visualNeighbor(&list, 2, .left));
    try testing.expectEqual(null, visualNeighbor(&list, 0, .left));
    try testing.expect(!isLeftToRight(&list));
    try testing.expect(isLeftToRight(list[0..2]));
}
