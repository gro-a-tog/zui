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
//! its level is odd. A boundary where the level changes has two places on
//! screen, after the cluster before it and before the cluster after it, and
//! the caret stands at the one of the cluster whose level is lower, as
//! WebKit's text input puts it. The start and the end of the text stand
//! with the paragraph, whose level is the base level: at the line's start
//! and end edges when the text there has a higher level. So the caret has a
//! place at each edge of a run of the other direction, and Home and End,
//! which go to the start and the end of the text, put it at the ends of the
//! line. `.audit/probes/edit-finish/README.md` has the walks of WebKitGTK
//! 2.54 that show it.
//!
//! `visualNeighbor` finds the place an arrow key moves a caret to on
//! screen, as a browser's field moves it: to the nearest place to its left
//! or right, whichever way the text there reads. `spans` finds the
//! stretches of the line that a part of the text covers, which a selection
//! paints: one in text that reads one way, and one for each piece where
//! the part crosses a change of direction.
//!
//! The caller owns the lists, and each function that grows one takes the
//! allocator, as std's unmanaged containers do (std/array_list.zig). A
//! lookup by offset is `std.sort.lowerBound` over the edges in text order,
//! and the spans come in order by `std.sort.insertion` (std/sort.zig).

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
/// starts in the text, how far its glyphs reach to either side, and the
/// embedding level it reads at, which is odd where it reads right to left.
pub const Cluster = struct {
    start: u32,
    left: f32,
    right: f32,
    level: u8,

    fn isRightToLeft(cluster: Cluster) bool {
        return cluster.level & 1 == 1;
    }

    /// Where a caret stands that is before the cluster in text order.
    fn leading(cluster: Cluster) f32 {
        return if (cluster.isRightToLeft()) cluster.right else cluster.left;
    }

    /// Where a caret stands that is after the cluster in text order.
    fn trailing(cluster: Cluster) f32 {
        return if (cluster.isRightToLeft()) cluster.left else cluster.right;
    }
};

/// The two ends of a line on screen, in the units of the glyphs' positions.
const Ends = struct {
    left: f32,
    right: f32,

    fn of(sorted: []const Cluster) Ends {
        var ends: Ends = .{ .left = std.math.inf(f32), .right = -std.math.inf(f32) };
        for (sorted) |cluster| {
            ends.left = @min(ends.left, cluster.left);
            ends.right = @max(ends.right, cluster.right);
        }
        return ends;
    }

    /// Where a line of paragraph level `base_level` starts.
    fn start(ends: Ends, base_level: u8) f32 {
        return if (base_level & 1 == 1) ends.right else ends.left;
    }

    /// Where a line of paragraph level `base_level` ends.
    fn end(ends: Ends, base_level: u8) f32 {
        return if (base_level & 1 == 1) ends.left else ends.right;
    }
};

/// Fills `out` with one edge for each grapheme cluster boundary of `bytes`,
/// the start and the end included, in text order. `glyphs` are the glyphs
/// `bytes` shaped to, where they stand on screen, each with the offset of
/// its cluster. `levels` is the embedding level of each glyph, or empty
/// for glyphs in visual order whose direction their neighbours tell.
/// `base_level` is the level of the paragraph, odd when it reads right to
/// left. `clusters` is room to work in, which keeps its capacity between
/// calls as `out` does, and holds the shaped clusters in text order after.
pub fn edges(
    gpa: Allocator,
    glyphs: []const text.ShapedGlyph,
    levels: []const u8,
    base_level: u8,
    bytes: []const u8,
    clusters: *std.ArrayList(Cluster),
    out: *std.ArrayList(Edge),
) Allocator.Error!void {
    try merge(gpa, glyphs, levels, clusters);
    out.clearRetainingCapacity();
    const sorted = clusters.items;
    const line: Line = .{ .sorted = sorted, .ends = .of(sorted), .base_level = base_level };
    // The cluster that holds the boundary: the last one that starts at it or
    // before it.
    var holder: usize = 0;
    var offset: usize = 0;
    while (true) {
        while (holder + 1 < sorted.len and sorted[holder + 1].start <= offset) holder += 1;
        try out.append(gpa, .{ .offset = @intCast(offset), .x = line.position(bytes, holder, offset) });
        if (offset >= bytes.len) return;
        offset = grapheme.nextBoundary(bytes, offset);
    }
}

/// A stretch of a line on screen, from `left` to `right`, in the units of
/// the glyphs' positions.
pub const Span = struct {
    left: f32,
    right: f32,
};

/// Fills `out` with the stretches of the line that the part of `bytes`
/// from `start` to `end` covers on screen, left to right, each as wide as
/// it reaches: one where the part reads one way, and one for each piece of
/// it that a change of direction puts elsewhere on the line. `clusters`
/// are the shaped clusters in text order, as `edges` leaves them, and
/// `start` and `end` are grapheme cluster boundaries. A boundary inside a
/// shaped cluster, such as one between the letters of a ligature, cuts it
/// by a share of its width for each grapheme cluster, as `edges` places a
/// caret there.
pub fn spans(
    gpa: Allocator,
    clusters: []const Cluster,
    bytes: []const u8,
    start: usize,
    end: usize,
    out: *std.ArrayList(Span),
) Allocator.Error!void {
    out.clearRetainingCapacity();
    if (start >= end) return;
    for (clusters, 0..) |cluster, i| {
        const cluster_end = if (i + 1 < clusters.len) clusters[i + 1].start else bytes.len;
        const from = @max(start, cluster.start);
        const to = @min(end, cluster_end);
        if (from >= to) continue;
        var piece: Span = .{ .left = cluster.left, .right = cluster.right };
        if (from > cluster.start or to < cluster_end) {
            const all: f32 = @floatFromInt(countClusters(bytes, cluster.start, cluster_end));
            const before: f32 = @floatFromInt(countClusters(bytes, cluster.start, from));
            const upto: f32 = @floatFromInt(countClusters(bytes, cluster.start, to));
            const width = cluster.right - cluster.left;
            piece = if (cluster.isRightToLeft())
                .{ .left = cluster.right - width * (upto / all), .right = cluster.right - width * (before / all) }
            else
                .{ .left = cluster.left + width * (before / all), .right = cluster.left + width * (upto / all) };
        }
        // Neighbours in the text that read one way are neighbours on
        // screen too, so most pieces join the last one.
        if (out.items.len > 0 and join(&out.items[out.items.len - 1], piece)) continue;
        try out.append(gpa, piece);
    }
    std.sort.insertion(Span, out.items, {}, leftOf);
    var len: usize = 0;
    for (out.items) |piece| {
        if (len > 0 and join(&out.items[len - 1], piece)) continue;
        out.items[len] = piece;
        len += 1;
    }
    out.shrinkRetainingCapacity(len);
}

/// How far apart two pieces may be and still touch: the positions of
/// glyphs side by side come from sums of advances in either order.
const touching = 1.0 / 64.0;

/// Widens `span` over `piece` when the two touch or overlap, and returns
/// whether it did.
fn join(span: *Span, piece: Span) bool {
    if (piece.left > span.right + touching or piece.right < span.left - touching) return false;
    span.left = @min(span.left, piece.left);
    span.right = @max(span.right, piece.right);
    return true;
}

fn leftOf(_: void, a: Span, b: Span) bool {
    return a.left < b.left;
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

/// Fills `clusters` with the shaped clusters of the glyphs of one row, in
/// text order, as `edges` leaves them for a whole line. `glyphs` stand
/// where they do on screen, and `levels` holds the level of each, or is
/// empty, as `edges` takes them. A selection that runs over rows asks each
/// row for its own, since a place on screen means a row and a place in it.
pub fn rowClusters(gpa: Allocator, glyphs: []const text.ShapedGlyph, levels: []const u8, clusters: *std.ArrayList(Cluster)) Allocator.Error!void {
    return merge(gpa, glyphs, levels, clusters);
}

/// Returns the grapheme cluster boundary of one row nearest to `x`.
/// `clusters` are the row's, in text order, and `bytes` is the text up to
/// where the row ends, which is where its last cluster ends. A point past
/// either end of the row gives the boundary at that end, and a point in a
/// shaped cluster that holds several grapheme clusters, such as a ligature,
/// gives each a share of its width, as `edges` places a caret there. A row
/// with no cluster gives the length of `bytes`.
pub fn offsetAt(clusters: []const Cluster, bytes: []const u8, x: f32) u32 {
    var best: usize = bytes.len;
    var best_distance = std.math.inf(f32);
    for (clusters, 0..) |cluster, i| {
        const end = if (i + 1 < clusters.len) clusters[i + 1].start else bytes.len;
        const distance = if (x < cluster.left) cluster.left - x else if (x > cluster.right) x - cluster.right else 0;
        if (distance >= best_distance) continue;
        best_distance = distance;
        const width = cluster.right - cluster.left;
        const along = if (width > 0) std.math.clamp((x - cluster.left) / width, 0, 1) else 0;
        const all: f32 = @floatFromInt(countClusters(bytes, cluster.start, end));
        // How many grapheme clusters stand before the point in text order.
        const before: usize = @round((if (cluster.isRightToLeft()) 1 - along else along) * all);
        var at: usize = cluster.start;
        for (0..before) |_| at = grapheme.nextBoundary(bytes, at);
        best = @min(at, end);
    }
    return @intCast(best);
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
        const level = if (levels.len != 0) levels[index] else 0;
        try clusters.append(gpa, .{ .start = glyph.cluster, .left = glyph.x, .right = glyph.x + glyph.advance, .level = level });
    }
    // Without levels, a cluster reads right to left where its neighbours on
    // screen come later in the text on its left or earlier on its right.
    const visual = clusters.items;
    if (levels.len == 0) for (visual, 0..) |*cluster, i| {
        const is_rtl = (i + 1 < visual.len and visual[i + 1].start < cluster.start) or
            (i > 0 and visual[i - 1].start > cluster.start);
        cluster.level = @intFromBool(is_rtl);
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

/// The shaped clusters of a line in text order, where the line's ends are,
/// and the level of its paragraph.
const Line = struct {
    sorted: []const Cluster,
    ends: Ends,
    base_level: u8,

    /// Where a caret at `offset` stands, when cluster `holder` holds the
    /// boundary. At a boundary between two clusters, it stands with the
    /// one whose level is lower, and with the one after when the levels
    /// are equal, where both have it at one place. The start and the end
    /// of the text are boundaries with the paragraph, at the base level.
    fn position(line: Line, bytes: []const u8, holder: usize, offset: usize) f32 {
        const sorted = line.sorted;
        if (sorted.len == 0) return 0;
        if (offset >= bytes.len) {
            const last = sorted[sorted.len - 1];
            return if (last.level > line.base_level) line.ends.end(line.base_level) else last.trailing();
        }
        const cluster = sorted[holder];
        if (offset <= cluster.start) {
            if (holder == 0) return if (cluster.level > line.base_level) line.ends.start(line.base_level) else cluster.leading();
            const before = sorted[holder - 1];
            return if (before.level < cluster.level) before.trailing() else cluster.leading();
        }
        const end = if (holder + 1 < sorted.len) sorted[holder + 1].start else bytes.len;
        const before: f32 = @floatFromInt(countClusters(bytes, cluster.start, offset));
        const all: f32 = @floatFromInt(countClusters(bytes, cluster.start, end));
        const share = (cluster.right - cluster.left) * (before / all);
        return if (cluster.isRightToLeft()) cluster.right - share else cluster.left + share;
    }
};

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
    try expectLevelEdges(expected, glyphs, &.{}, 0, bytes);
}

fn expectLevelEdges(expected: []const Edge, glyphs: []const text.ShapedGlyph, levels: []const u8, base_level: u8, bytes: []const u8) !void {
    var clusters: std.ArrayList(Cluster) = .empty;
    defer clusters.deinit(testing.allocator);
    var out: std.ArrayList(Edge) = .empty;
    defer out.deinit(testing.allocator);
    try edges(testing.allocator, glyphs, levels, base_level, bytes, &clusters, &out);
    try testing.expectEqualSlices(Edge, expected, out.items);
}

/// One glyph `advance` wide for each code point of `bytes`, at the place
/// `slots` gives it from the left in units of `advance`, as a stack puts a
/// line in visual order.
fn placed(bytes: []const u8, slots: []const u8, advance: f32, out: []text.ShapedGlyph) []text.ShapedGlyph {
    var view = std.unicode.Utf8View.initUnchecked(bytes).iterator();
    var len: usize = 0;
    while (true) {
        const at = view.i;
        _ = view.nextCodepoint() orelse break;
        out[len] = .{ .glyph = 0, .font = @fromBackingInt(0), .x = advance * @as(f32, @floatFromInt(slots[len])), .y = 0, .advance = advance, .cluster = @intCast(at) };
        len += 1;
    }
    return out[0..len];
}

/// "ab", a space, three Hebrew letters, a space and "cd", each 7 wide,
/// with the Hebrew reversed on screen, and their levels.
const mixed = struct {
    const bytes = "ab \u{5d0}\u{5d1}\u{5d2} cd";
    const slots = [_]u8{ 0, 1, 2, 5, 4, 3, 6, 7, 8 };
    const levels = [_]u8{ 0, 0, 0, 1, 1, 1, 0, 0, 0 };
};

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
    // Two Hebrew letters, which a shaper puts on screen in reverse order,
    // in a paragraph that reads right to left.
    const bytes = "\u{5d0}\u{5d1}";
    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 2, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 7, .cluster = 2 },
        .{ .glyph = 1, .font = @fromBackingInt(0), .x = 7, .y = 0, .advance = 7, .cluster = 0 },
    };
    try expectLevelEdges(&.{
        .{ .offset = 0, .x = 14 },
        .{ .offset = 2, .x = 7 },
        .{ .offset = 4, .x = 0 },
    }, &glyphs, &.{}, 1, bytes);
}

test "at a change of direction a caret stands with the character of the lower level, so each edge of the Hebrew is a place" {
    // As WebKit's text input walks it: the boundary before the Hebrew
    // stands after the space, at the Hebrew's left edge, and the boundary
    // after it stands before the next space, at its right edge.
    var buffer: [16]text.ShapedGlyph = undefined;
    try expectLevelEdges(&.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 1, .x = 7 },
        .{ .offset = 2, .x = 14 },
        .{ .offset = 3, .x = 21 },
        .{ .offset = 5, .x = 35 },
        .{ .offset = 7, .x = 28 },
        .{ .offset = 9, .x = 42 },
        .{ .offset = 10, .x = 49 },
        .{ .offset = 11, .x = 56 },
        .{ .offset = 12, .x = 63 },
    }, placed(mixed.bytes, &mixed.slots, 7, &buffer), &mixed.levels, 0, mixed.bytes);
}

test "the start and the end of the text stand at the ends of the line when the text there reads the other way" {
    var buffer: [8]text.ShapedGlyph = undefined;
    // Hebrew alone in a paragraph that reads left to right: the start of
    // the text at the left end and its end at the right end.
    const hebrew = "\u{5d0}\u{5d1}\u{5d2}";
    try expectLevelEdges(&.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 2, .x = 14 },
        .{ .offset = 4, .x = 7 },
        .{ .offset = 6, .x = 21 },
    }, placed(hebrew, &.{ 2, 1, 0 }, 7, &buffer), &.{ 1, 1, 1 }, 0, hebrew);
    // "abc" in a paragraph that reads right to left: the start at the right
    // end and the end at the left end.
    try expectLevelEdges(&.{
        .{ .offset = 0, .x = 21 },
        .{ .offset = 1, .x = 7 },
        .{ .offset = 2, .x = 14 },
        .{ .offset = 3, .x = 0 },
    }, placed("abc", &.{ 0, 1, 2 }, 7, &buffer), &.{ 2, 2, 2 }, 1, "abc");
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
    // right-to-left cluster, and a caret on either side of it stands with
    // the Latin letter there, whose level is lower.
    const bytes = "a\u{5d0}b";
    var buffer: [8]text.ShapedGlyph = undefined;
    try expectLevelEdges(&.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 1, .x = 7 },
        .{ .offset = 3, .x = 14 },
        .{ .offset = 4, .x = 21 },
    }, monospace(bytes, 7, &buffer), &.{ 0, 1, 0 }, 0, bytes);
}

test visualNeighbor {
    // "a" then three Hebrew letters, which stand reversed: the start of
    // the Hebrew stands after the "a", and the end of the text at the
    // right end of the line.
    const list = [_]Edge{ .{ .offset = 0, .x = 0 }, .{ .offset = 1, .x = 7 }, .{ .offset = 3, .x = 21 }, .{ .offset = 5, .x = 14 }, .{ .offset = 7, .x = 28 } };
    // Rightward on screen from offset 1: 14, 21, then 28, the end, and
    // nothing past.
    try testing.expectEqual(5, visualNeighbor(&list, 1, .right));
    try testing.expectEqual(3, visualNeighbor(&list, 5, .right));
    try testing.expectEqual(7, visualNeighbor(&list, 3, .right));
    try testing.expectEqual(null, visualNeighbor(&list, 7, .right));
    try testing.expectEqual(3, visualNeighbor(&list, 7, .left));
    try testing.expectEqual(null, visualNeighbor(&list, 0, .left));
    try testing.expect(!isLeftToRight(&list));
    try testing.expect(isLeftToRight(list[0..3]));
    // Of two places at one spot, the one nearer in the text wins.
    const tied = [_]Edge{ .{ .offset = 0, .x = 0 }, .{ .offset = 1, .x = 7 }, .{ .offset = 3, .x = 7 }, .{ .offset = 4, .x = 14 } };
    try testing.expectEqual(1, visualNeighbor(&tied, 0, .right));
    try testing.expectEqual(3, visualNeighbor(&tied, 4, .left));
}

fn expectSpans(expected: []const Span, glyphs: []const text.ShapedGlyph, levels: []const u8, bytes: []const u8, start: usize, end: usize) !void {
    var clusters: std.ArrayList(Cluster) = .empty;
    defer clusters.deinit(testing.allocator);
    var out: std.ArrayList(Edge) = .empty;
    defer out.deinit(testing.allocator);
    try edges(testing.allocator, glyphs, levels, 0, bytes, &clusters, &out);
    var found: std.ArrayList(Span) = .empty;
    defer found.deinit(testing.allocator);
    try spans(testing.allocator, clusters.items, bytes, start, end, &found);
    try testing.expectEqualSlices(Span, expected, found.items);
}

test "a part of text that reads one way covers one stretch of the line" {
    var buffer: [8]text.ShapedGlyph = undefined;
    try expectSpans(&.{.{ .left = 7, .right = 21 }}, monospace("abcd", 7, &buffer), &.{}, "abcd", 1, 3);
    try expectSpans(&.{}, monospace("abcd", 7, &buffer), &.{}, "abcd", 2, 2);
}

test "a part of mixed text covers a stretch for each piece a change of direction moves" {
    var buffer: [16]text.ShapedGlyph = undefined;
    const glyphs = placed(mixed.bytes, &mixed.slots, 7, &buffer);
    // "b", the space and alef: alef stands at the right end of the Hebrew,
    // apart from the rest, as WebKit paints that selection.
    try expectSpans(&.{ .{ .left = 7, .right = 21 }, .{ .left = 35, .right = 42 } }, glyphs, &mixed.levels, mixed.bytes, 1, 5);
    // Alef and bet stand side by side, right to left.
    try expectSpans(&.{.{ .left = 28, .right = 42 }}, glyphs, &mixed.levels, mixed.bytes, 3, 7);
    // Gimel to "c": the left end of the Hebrew, and the space and "c".
    try expectSpans(&.{ .{ .left = 21, .right = 28 }, .{ .left = 42, .right = 56 } }, glyphs, &mixed.levels, mixed.bytes, 7, 11);
    // All of it is one stretch.
    try expectSpans(&.{.{ .left = 0, .right = 63 }}, glyphs, &mixed.levels, mixed.bytes, 0, mixed.bytes.len);
}

test "a point in a row finds the boundary nearest to it, in either direction" {
    var buffer: [8]text.ShapedGlyph = undefined;
    var clusters: std.ArrayList(Cluster) = .empty;
    defer clusters.deinit(testing.allocator);
    try rowClusters(testing.allocator, monospace("abcd", 7, &buffer), &.{}, &clusters);
    try testing.expectEqual(0, offsetAt(clusters.items, "abcd", -20));
    try testing.expectEqual(0, offsetAt(clusters.items, "abcd", 3));
    try testing.expectEqual(1, offsetAt(clusters.items, "abcd", 4));
    try testing.expectEqual(2, offsetAt(clusters.items, "abcd", 15));
    try testing.expectEqual(4, offsetAt(clusters.items, "abcd", 400));
    // Hebrew reads right to left: the first letter stands at the right.
    var wide: [16]text.ShapedGlyph = undefined;
    const glyphs = placed(mixed.bytes, &mixed.slots, 7, &wide);
    try rowClusters(testing.allocator, glyphs, &mixed.levels, &clusters);
    // Alef, at bytes 3 and 4, stands from 35 to 42, and reads leftward.
    try testing.expectEqual(3, offsetAt(clusters.items, mixed.bytes, 41));
    try testing.expectEqual(5, offsetAt(clusters.items, mixed.bytes, 36));
    try testing.expectEqual(0, offsetAt(&.{}, "", 5));
}

test "a part that ends inside a ligature covers a share of it" {
    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 21, .cluster = 0 },
        .{ .glyph = 2, .font = @fromBackingInt(0), .x = 21, .y = 0, .advance = 7, .cluster = 3 },
    };
    try expectSpans(&.{.{ .left = 7, .right = 28 }}, &glyphs, &.{}, "ffix", 1, 4);
}
