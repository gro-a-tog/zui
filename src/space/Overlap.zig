//! The planes of one 3D rendering context in depth order with no tree:
//! only planes that overlap on screen are compared, only a pair that passes
//! through each other inside that overlap is split, and a topological sort
//! of "is behind" gives the order. css-transforms-2 names Newell's algorithm
//! for the intersection of planes. This is its pairwise form, ported from
//! the probe's `.audit/probes/css-3d/Overlap.zig`, which section 4 of
//! `docs/research/css-3d.md` measured.
//!
//! A BSP tree splits a plane by every plane above it in the tree that its
//! corners straddle, however far apart on screen the two are. Tiles that
//! each turn about a middle in one wall all straddle any wall-like plane,
//! so a tree cuts thousands of pieces a frame where only neighbors meet.
//!
//! Two convex planes that do not pass through each other inside their
//! overlap on screen keep one order over all of it: after the divide, the
//! depth of each is an affine function of the screen position, so their
//! difference has one sign over a convex region unless it crosses zero
//! there, which is where they meet. The order of two planes that do not
//! overlap does not matter.
//!
//! A ring of planes each partly over the next has no order. Tarjan's
//! algorithm finds each ring as a strongly connected component of "is
//! behind", and a BSP tree of the ring's planes alone orders it, splitting
//! what it must. Components themselves are in order, so a ring changes
//! nothing outside it.
//!
//! It keeps its polygons in a `Bsp`, whose `addPlane` puts them on screen
//! and whose `split` cuts them, and it is unmanaged as `std.ArrayList` is.
//! WebKit also looks for overlapping boxes before it builds a tree, by a
//! sweep along x (`TextureMapperLayer3DRenderingContext::sweepAndPrune`).
//! A grid takes its place here, because a sweep along x meets every tile
//! of a column, where a grid meets the neighbors.

const Overlap = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Bsp = @import("Bsp.zig");
const space = @import("../space.zig");
const Polygon = Bsp.Polygon;
const Vec3 = space.Vec3;
const none = Bsp.none;

/// The box on screen of each polygon `addPlane` made, by its index.
boxes: std.ArrayList(Box) = .empty,
/// The polygons whose boxes reach into each cell of the grid: those of
/// cell `i` are `cell_items[cell_starts[i]..cell_starts[i + 1]]`.
cell_starts: std.ArrayList(u32) = .empty,
cell_items: std.ArrayList(u32) = .empty,
pairs: std.ArrayList(Pair) = .empty,
/// For each polygon, its two halves once split, or `none`.
halves: std.ArrayList([2]u32) = .empty,
/// Each pair of pieces as behind, then in front.
edges: std.ArrayList([2]u32) = .empty,
/// The edges by the piece behind: those of piece `i` are
/// `targets[starts[i]..starts[i + 1]]`.
starts: std.ArrayList(u32) = .empty,
targets: std.ArrayList(u32) = .empty,
/// Tarjan's numbers for each piece: the order it was reached in, the
/// least such number it reaches back to, and whether it waits on `stack`.
reached: std.ArrayList(u32) = .empty,
low: std.ArrayList(u32) = .empty,
is_waiting: std.ArrayList(bool) = .empty,
stack: std.ArrayList(u32) = .empty,
calls: std.ArrayList(Call) = .empty,
/// The components, one after another, in the order Tarjan's algorithm
/// finishes them, which puts every piece after the pieces in front of it.
components: std.ArrayList(u32) = .empty,
/// Where each component ends in `components`.
ends: std.ArrayList(u32) = .empty,
leaves_a: std.ArrayList(u32) = .empty,
leaves_b: std.ArrayList(u32) = .empty,
/// The pieces to draw, back to front, after `sort`.
order: std.ArrayList(u32) = .empty,
stats: Stats = .{},

pub const empty: Overlap = .{};

/// Depths nearer than this, in device pixels, are the same depth, as
/// points nearer a plane than this are on it in `Bsp`.
const epsilon = Bsp.epsilon;

/// An overlap smaller than this, in square device pixels, covers no pixel
/// center that matters: planes that share an edge overlap this much.
const min_area = 0.01;

const Box = struct { left: f32, top: f32, right: f32, bottom: f32 };

/// The most cells along one side of the grid.
const max_cells = 256;

/// A piece Tarjan's algorithm is inside, and the next of its edges to
/// follow.
const Call = struct { piece: u32, edge: u32 };

const Pair = struct {
    a: u32,
    b: u32,
    /// What the first comparison found while both were whole.
    relation: Relation = .apart,
};

const Relation = enum {
    /// They do not overlap on screen.
    apart,
    a_behind,
    b_behind,
    /// One plane, as far as the overlap shows: paint order decides.
    coplanar,
    /// They pass through each other inside the overlap.
    crossing,
};

pub const Stats = struct {
    /// Pairs whose boxes overlap.
    pairs: u32 = 0,
    /// Pairs of pieces compared.
    tests: u32 = 0,
    /// Comparisons that needed the overlap of the outlines.
    overlaps: u32 = 0,
    splits: u32 = 0,
    edges: u32 = 0,
    /// Components of more than one piece, and the pieces in them.
    rings: u32 = 0,
    ring_pieces: u32 = 0,
};

pub fn deinit(overlap: *Overlap, gpa: Allocator) void {
    inline for (@typeInfo(Overlap).@"struct".field_names) |name| {
        if (comptime !std.mem.eql(u8, name, "stats")) @field(overlap, name).deinit(gpa);
    }
    overlap.* = undefined;
}

/// Orders the polygons that `bsp` holds, which `addPlane` made this frame
/// and nothing has split yet. Splits what crosses inside `bsp`.
pub fn sort(overlap: *Overlap, gpa: Allocator, bsp: *Bsp) Allocator.Error!void {
    overlap.stats = .{};
    const count: u32 = @intCast(bsp.polygons.items.len);
    try overlap.findPairs(gpa, bsp, count);

    // First split every pair that crosses. A piece of a plane overlaps less
    // than the plane did, so a pair found apart or in order stays so when
    // either is split later, and only the pieces of a split need comparing.
    try overlap.halves.resize(gpa, count);
    @memset(overlap.halves.items, .{ none, none });
    for (overlap.pairs.items) |*pair| {
        while (true) {
            try overlap.leavesOf(gpa, &overlap.leaves_a, pair.a);
            try overlap.leavesOf(gpa, &overlap.leaves_b, pair.b);
            const is_whole = overlap.leaves_a.items.len == 1 and overlap.leaves_b.items.len == 1 and
                overlap.leaves_a.items[0] == pair.a and overlap.leaves_b.items[0] == pair.b;
            const crossing: ?[2]u32 = find: {
                for (overlap.leaves_a.items) |x| {
                    for (overlap.leaves_b.items) |y| {
                        const relation = overlap.compare(bsp, x, y);
                        if (is_whole) pair.relation = relation;
                        if (relation == .crossing) break :find .{ x, y };
                    }
                }
                break :find null;
            };
            const pieces = crossing orelse break;
            if (!try overlap.splitPiece(gpa, bsp, pieces[0], pieces[1])) {
                pair.relation = .coplanar;
                break;
            }
        }
    }

    // Then the order of each pair of pieces that overlap.
    overlap.edges.clearRetainingCapacity();
    for (overlap.pairs.items) |pair| {
        if (overlap.isWhole(pair.a) and overlap.isWhole(pair.b)) {
            try overlap.addEdge(gpa, bsp, pair.a, pair.b, pair.relation);
            continue;
        }
        try overlap.leavesOf(gpa, &overlap.leaves_a, pair.a);
        try overlap.leavesOf(gpa, &overlap.leaves_b, pair.b);
        for (overlap.leaves_a.items) |x| {
            for (overlap.leaves_b.items) |y| try overlap.addEdge(gpa, bsp, x, y, overlap.compare(bsp, x, y));
        }
    }
    overlap.stats.edges = @intCast(overlap.edges.items.len);
    try overlap.orderComponents(gpa, bsp);
}

/// Fills `boxes`, and `pairs` with every pair of polygons whose boxes
/// overlap, by way of a grid whose cells are as large as an average box.
/// A pair that shares several cells is kept in the first of them, the one
/// that holds the top left corner of where their boxes overlap.
fn findPairs(overlap: *Overlap, gpa: Allocator, bsp: *const Bsp, count: u32) Allocator.Error!void {
    overlap.pairs.clearRetainingCapacity();
    try overlap.boxes.resize(gpa, count);
    if (count < 2) return;
    var all: Box = .{ .left = std.math.inf(f32), .top = std.math.inf(f32), .right = -std.math.inf(f32), .bottom = -std.math.inf(f32) };
    var sizes: f32 = 0;
    for (overlap.boxes.items, bsp.polygons.items[0..count]) |*box, polygon| {
        box.* = .{ .left = std.math.inf(f32), .top = std.math.inf(f32), .right = -std.math.inf(f32), .bottom = -std.math.inf(f32) };
        for (bsp.cornersOf(polygon)) |v| {
            box.left = @min(box.left, v.x);
            box.top = @min(box.top, v.y);
            box.right = @max(box.right, v.x);
            box.bottom = @max(box.bottom, v.y);
        }
        all = .{ .left = @min(all.left, box.left), .top = @min(all.top, box.top), .right = @max(all.right, box.right), .bottom = @max(all.bottom, box.bottom) };
        sizes += @max(box.right - box.left, box.bottom - box.top);
    }
    const cell = @max(sizes / @as(f32, @floatFromInt(count)), 1);
    const grid: Grid = .init(all, cell);

    try overlap.cell_starts.resize(gpa, grid.columns * grid.rows + 1);
    const starts = overlap.cell_starts.items;
    @memset(starts, 0);
    for (overlap.boxes.items) |box| {
        const span = grid.spanOf(box);
        for (span.top..span.bottom + 1) |row| {
            for (span.left..span.right + 1) |column| starts[row * grid.columns + column + 1] += 1;
        }
    }
    for (1..starts.len) |i| starts[i] += starts[i - 1];
    try overlap.cell_items.resize(gpa, starts[starts.len - 1]);
    for (overlap.boxes.items, 0..) |box, index| {
        const span = grid.spanOf(box);
        for (span.top..span.bottom + 1) |row| {
            for (span.left..span.right + 1) |column| {
                const at = &starts[row * grid.columns + column];
                overlap.cell_items.items[at.*] = @intCast(index);
                at.* += 1;
            }
        }
    }
    // `starts[i]` ends where `i + 1` starts, so it is walked back.
    var i = starts.len - 1;
    while (i > 0) : (i -= 1) starts[i] = starts[i - 1];
    starts[0] = 0;

    const boxes = overlap.boxes.items;
    for (0..grid.rows) |row| {
        for (0..grid.columns) |column| {
            const cell_index = row * grid.columns + column;
            const items = overlap.cell_items.items[starts[cell_index]..starts[cell_index + 1]];
            for (items, 0..) |a, k| {
                for (items[k + 1 ..]) |b| {
                    const ba = boxes[a];
                    const bb = boxes[b];
                    if (bb.left >= ba.right or ba.left >= bb.right or bb.top >= ba.bottom or ba.top >= bb.bottom) continue;
                    const first = grid.cellOf(@max(ba.left, bb.left), @max(ba.top, bb.top));
                    if (first[0] != column or first[1] != row) continue;
                    try overlap.pairs.append(gpa, .{ .a = @min(a, b), .b = @max(a, b) });
                }
            }
        }
    }
    overlap.stats.pairs = @intCast(overlap.pairs.items.len);
}

/// Cells over the boxes of a frame.
const Grid = struct {
    origin: [2]f32,
    /// The size of a cell along each axis.
    cell: [2]f32,
    columns: usize,
    rows: usize,

    fn init(all: Box, cell: f32) Grid {
        const width = @max(all.right - all.left, 1);
        const height = @max(all.bottom - all.top, 1);
        const columns: usize = @trunc(std.math.clamp(@ceil(width / cell), 1, max_cells));
        const rows: usize = @trunc(std.math.clamp(@ceil(height / cell), 1, max_cells));
        return .{
            .origin = .{ all.left, all.top },
            .cell = .{ width / @as(f32, @floatFromInt(columns)), height / @as(f32, @floatFromInt(rows)) },
            .columns = columns,
            .rows = rows,
        };
    }

    /// The column and row of the cell that holds a point.
    fn cellOf(grid: Grid, x: f32, y: f32) [2]usize {
        const column = std.math.clamp(@floor((x - grid.origin[0]) / grid.cell[0]), 0, @as(f32, @floatFromInt(grid.columns - 1)));
        const row = std.math.clamp(@floor((y - grid.origin[1]) / grid.cell[1]), 0, @as(f32, @floatFromInt(grid.rows - 1)));
        return .{ @trunc(column), @trunc(row) };
    }

    const Span = struct { left: usize, top: usize, right: usize, bottom: usize };

    /// The cells a box reaches into.
    fn spanOf(grid: Grid, box: Box) Span {
        const low = grid.cellOf(box.left, box.top);
        const high = grid.cellOf(box.right, box.bottom);
        return .{ .left = low[0], .top = low[1], .right = high[0], .bottom = high[1] };
    }
};

fn isWhole(overlap: *const Overlap, polygon: u32) bool {
    return overlap.halves.items[polygon][0] == none;
}

/// The pieces that `polygon` is now, itself if no one split it.
fn leavesOf(overlap: *const Overlap, gpa: Allocator, leaves: *std.ArrayList(u32), polygon: u32) Allocator.Error!void {
    leaves.clearRetainingCapacity();
    try leaves.append(gpa, polygon);
    var i: usize = 0;
    while (i < leaves.items.len) {
        const halves = overlap.halves.items[leaves.items[i]];
        if (halves[0] == none) {
            i += 1;
            continue;
        }
        leaves.items[i] = halves[0];
        try leaves.append(gpa, halves[1]);
    }
}

/// Cuts `y` by the plane of `x`. Returns false when `y` turns out to lie on
/// one side after all, within the distance `Bsp` takes for on the plane.
fn splitPiece(overlap: *Overlap, gpa: Allocator, bsp: *Bsp, x: u32, y: u32) Allocator.Error!bool {
    switch (try bsp.split(gpa, bsp.polygons.items[x], y)) {
        .split => |halves| {
            overlap.stats.splits += 1;
            try overlap.halves.appendNTimes(gpa, .{ none, none }, 2);
            overlap.halves.items[y] = .{ halves.front, halves.back };
            return true;
        },
        .coplanar, .front, .back => return false,
    }
}

fn addEdge(overlap: *Overlap, gpa: Allocator, bsp: *const Bsp, a: u32, b: u32, relation: Relation) Allocator.Error!void {
    const polygons = bsp.polygons.items;
    const edge: [2]u32 = switch (relation) {
        .apart => return,
        .a_behind => .{ a, b },
        .b_behind => .{ b, a },
        // A crossing left after the split is within the thickness of a
        // plane, so it is as good as coplanar.
        .coplanar, .crossing => if (polygons[a].paint <= polygons[b].paint) .{ a, b } else .{ b, a },
    };
    try overlap.edges.append(gpa, edge);
}

/// How two pieces lie, by Newell's tests: a piece wholly on the viewer's
/// side of the other's plane is in front of it wherever they overlap, and
/// one wholly on the far side is behind it.
fn compare(overlap: *Overlap, bsp: *const Bsp, a: u32, b: u32) Relation {
    overlap.stats.tests += 1;
    const pa = bsp.polygons.items[a];
    const pb = bsp.polygons.items[b];
    // A plane seen edge on covers no pixel.
    if (@abs(pa.normal.z) < 1e-6 or @abs(pb.normal.z) < 1e-6) return .apart;
    // The viewer is on the front of a plane that faces +z. Pieces of one
    // plane take paint order, which is one order for all of them, so it
    // closes no ring and needs no look at their outlines.
    const relation: Relation = switch (bsp.sideOf(pa, pb)) {
        .coplanar => return .coplanar,
        .front => if (pa.normal.z > 0) .a_behind else .b_behind,
        .back => if (pa.normal.z > 0) .b_behind else .a_behind,
        .spanning => switch (bsp.sideOf(pb, pa)) {
            .coplanar => return .coplanar,
            .front => if (pb.normal.z > 0) .b_behind else .a_behind,
            .back => if (pb.normal.z > 0) .a_behind else .b_behind,
            .spanning => return overlap.compareDepths(bsp, pa, pb),
        },
    };
    // An order between pieces whose outlines do not overlap is true but
    // needless, and enough of them close rings that only a tree breaks.
    return if (areSeparate(bsp.cornersOf(pa), bsp.cornersOf(pb))) .apart else relation;
}

/// How two pieces lie when each lies across the other's plane: the overlap
/// of their outlines on screen, and the sign of the difference of their
/// depths at its corners.
fn compareDepths(overlap: *Overlap, bsp: *const Bsp, pa: Polygon, pb: Polygon) Relation {
    overlap.stats.overlaps += 1;

    var first: Outline = .{};
    var second: Outline = .{};
    for (bsp.cornersOf(pa)) |v| first.append(.{ v.x, v.y });
    const outline_b = bsp.cornersOf(pb);
    // Which side of each of b's edges is inside depends on how it winds.
    const turn: f32 = if (pb.normal.z > 0) 1 else -1;
    var from = &first;
    var to = &second;
    for (outline_b, 0..) |p, i| {
        const q = outline_b[(i + 1) % outline_b.len];
        from.clipTo(to, .{ p.x, p.y }, .{ q.x, q.y }, turn);
        if (to.len < 3) return .apart;
        std.mem.swap(*Outline, &from, &to);
    }
    if (@abs(from.area()) < min_area) return .apart;

    var is_ahead = false;
    var is_behind = false;
    for (from.points[0..from.len]) |point| {
        const difference = depthAt(pa, point) - depthAt(pb, point);
        if (difference > epsilon) is_ahead = true;
        if (difference < -epsilon) is_behind = true;
    }
    if (is_ahead and is_behind) return .crossing;
    if (is_ahead) return .b_behind;
    if (is_behind) return .a_behind;
    return .coplanar;
}

/// Whether a line on screen has the two convex outlines on either side, by
/// the separating axis theorem: one of their edges is such a line if any
/// is. Outlines that touch are not separate, since a pixel center on the
/// edge they share is in both.
fn areSeparate(a: []const Vec3, b: []const Vec3) bool {
    if (a.len == 4 and b.len == 4) return areQuadsSeparate(a[0..4], b[0..4]);
    return hasSeparatingEdge(a, b) or hasSeparatingEdge(b, a);
}

/// `areSeparate` for two quads, the shape nearly every piece has, with the
/// four corners of each projected at once.
fn areQuadsSeparate(a: *const [4]Vec3, b: *const [4]Vec3) bool {
    const V = @Vector(4, f32);
    const ax: V = .{ a[0].x, a[1].x, a[2].x, a[3].x };
    const ay: V = .{ a[0].y, a[1].y, a[2].y, a[3].y };
    const bx: V = .{ b[0].x, b[1].x, b[2].x, b[3].x };
    const by: V = .{ b[0].y, b[1].y, b[2].y, b[3].y };
    // The normals of the edges of each, from each corner to the next.
    const rotate: @Vector(4, i32) = .{ 1, 2, 3, 0 };
    const normals = [2][2]V{
        .{ ay - @shuffle(f32, ay, undefined, rotate), @shuffle(f32, ax, undefined, rotate) - ax },
        .{ by - @shuffle(f32, by, undefined, rotate), @shuffle(f32, bx, undefined, rotate) - bx },
    };
    for (normals) |normal| {
        inline for (0..4) |i| {
            const nx: V = @splat(normal[0][i]);
            const ny: V = @splat(normal[1][i]);
            const pa = nx * ax + ny * ay;
            const pb = nx * bx + ny * by;
            if (@reduce(.Max, pa) < @reduce(.Min, pb) or @reduce(.Max, pb) < @reduce(.Min, pa)) return true;
        }
    }
    return false;
}

fn hasSeparatingEdge(edges: []const Vec3, other: []const Vec3) bool {
    for (edges, 0..) |p, i| {
        const q = edges[(i + 1) % edges.len];
        const axis = [2]f32{ p.y - q.y, q.x - p.x };
        var low_a: f32 = std.math.inf(f32);
        var high_a: f32 = -std.math.inf(f32);
        for (edges) |v| {
            const d = axis[0] * v.x + axis[1] * v.y;
            low_a = @min(low_a, d);
            high_a = @max(high_a, d);
        }
        var low_b: f32 = std.math.inf(f32);
        var high_b: f32 = -std.math.inf(f32);
        for (other) |v| {
            const d = axis[0] * v.x + axis[1] * v.y;
            low_b = @min(low_b, d);
            high_b = @max(high_b, d);
        }
        if (high_a < low_b or high_b < low_a) return true;
    }
    return false;
}

/// The depth after the divide of a piece's plane under a point on screen.
pub fn depthAt(polygon: Polygon, point: [2]f32) f32 {
    const n = polygon.normal;
    return (polygon.w - n.x * point[0] - n.y * point[1]) / n.z;
}

/// A convex outline on screen, small enough to live on the stack. Two
/// convex outlines of at most `Bsp.max_corners` corners each overlap in one
/// of at most twice as many.
const Outline = struct {
    points: [2 * Bsp.max_corners][2]f32 = undefined,
    len: usize = 0,

    fn append(outline: *Outline, point: [2]f32) void {
        if (outline.len == outline.points.len) return;
        outline.points[outline.len] = point;
        outline.len += 1;
    }

    /// Writes into `out` the part of this outline on the inside of the
    /// line from `p` to `q`, by one step of Sutherland and Hodgman's
    /// algorithm. `turn` is 1 when the inside is to the left of the line in
    /// screen coordinates, and -1 when it is to the right.
    fn clipTo(outline: *const Outline, out: *Outline, p: [2]f32, q: [2]f32, turn: f32) void {
        out.len = 0;
        const along = [2]f32{ q[0] - p[0], q[1] - p[1] };
        for (0..outline.len) |i| {
            const a = outline.points[i];
            const b = outline.points[(i + 1) % outline.len];
            const da = turn * (along[0] * (a[1] - p[1]) - along[1] * (a[0] - p[0]));
            const db = turn * (along[0] * (b[1] - p[1]) - along[1] * (b[0] - p[0]));
            if (da >= 0) out.append(a);
            if ((da >= 0) != (db >= 0)) {
                const t = da / (da - db);
                out.append(.{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t });
            }
        }
    }

    /// The signed area, by the shoelace formula.
    fn area(outline: *const Outline) f32 {
        var sum: f32 = 0;
        for (0..outline.len) |i| {
            const a = outline.points[i];
            const b = outline.points[(i + 1) % outline.len];
            sum += a[0] * b[1] - b[0] * a[1];
        }
        return sum / 2;
    }
};

/// Fills `order`: the components in the reverse of the order Tarjan's
/// algorithm finishes them, which is back to front, each ring ordered by a
/// BSP tree of its own pieces.
fn orderComponents(overlap: *Overlap, gpa: Allocator, bsp: *Bsp) Allocator.Error!void {
    const count = bsp.polygons.items.len;
    try overlap.starts.resize(gpa, count + 1);
    try overlap.targets.resize(gpa, overlap.edges.items.len);
    const starts = overlap.starts.items;
    @memset(starts, 0);
    for (overlap.edges.items) |edge| starts[edge[0] + 1] += 1;
    for (1..starts.len) |i| starts[i] += starts[i - 1];
    // `starts[i]` walks forward while filling and ends where `i + 1`
    // starts, so it is walked back after.
    for (overlap.edges.items) |edge| {
        overlap.targets.items[starts[edge[0]]] = edge[1];
        starts[edge[0]] += 1;
    }
    var i = count;
    while (i > 0) : (i -= 1) starts[i] = starts[i - 1];
    starts[0] = 0;

    try overlap.reached.resize(gpa, count);
    try overlap.low.resize(gpa, count);
    try overlap.is_waiting.resize(gpa, count);
    @memset(overlap.reached.items, none);
    @memset(overlap.is_waiting.items, false);
    overlap.stack.clearRetainingCapacity();
    overlap.calls.clearRetainingCapacity();
    overlap.components.clearRetainingCapacity();
    overlap.ends.clearRetainingCapacity();
    var next: u32 = 0;
    for (0..count) |root| {
        if (!overlap.isWhole(@intCast(root)) or overlap.reached.items[root] != none) continue;
        try overlap.reach(gpa, @intCast(root), &next);
        while (overlap.calls.items.len > 0) {
            const call = &overlap.calls.items[overlap.calls.items.len - 1];
            if (call.edge < starts[call.piece + 1]) {
                const target = overlap.targets.items[call.edge];
                call.edge += 1;
                if (overlap.reached.items[target] == none) {
                    try overlap.reach(gpa, target, &next);
                } else if (overlap.is_waiting.items[target]) {
                    overlap.low.items[call.piece] = @min(overlap.low.items[call.piece], overlap.reached.items[target]);
                }
                continue;
            }
            const piece = call.piece;
            _ = overlap.calls.pop();
            if (overlap.calls.items.len > 0) {
                const parent = overlap.calls.items[overlap.calls.items.len - 1].piece;
                overlap.low.items[parent] = @min(overlap.low.items[parent], overlap.low.items[piece]);
            }
            if (overlap.low.items[piece] != overlap.reached.items[piece]) continue;
            while (overlap.stack.pop()) |member| {
                overlap.is_waiting.items[member] = false;
                try overlap.components.append(gpa, member);
                if (member == piece) break;
            }
            try overlap.ends.append(gpa, @intCast(overlap.components.items.len));
        }
    }

    overlap.order.clearRetainingCapacity();
    try overlap.order.ensureTotalCapacity(gpa, overlap.components.items.len);
    var end = overlap.ends.items.len;
    while (end > 0) : (end -= 1) {
        const first = if (end >= 2) overlap.ends.items[end - 2] else 0;
        const members = overlap.components.items[first..overlap.ends.items[end - 1]];
        if (members.len == 1) {
            overlap.order.appendAssumeCapacity(members[0]);
            continue;
        }
        overlap.stats.rings += 1;
        overlap.stats.ring_pieces += @intCast(members.len);
        bsp.clearTree();
        try bsp.build(gpa, members);
        try bsp.walk(gpa);
        try overlap.order.appendSlice(gpa, bsp.order.items);
    }
}

/// Numbers a piece Tarjan's algorithm reaches for the first time, and goes
/// into it.
fn reach(overlap: *Overlap, gpa: Allocator, piece: u32, next: *u32) Allocator.Error!void {
    overlap.reached.items[piece] = next.*;
    overlap.low.items[piece] = next.*;
    next.* += 1;
    try overlap.stack.append(gpa, piece);
    overlap.is_waiting.items[piece] = true;
    try overlap.calls.append(gpa, .{ .piece = piece, .edge = overlap.starts.items[piece] });
}

const testing = std.testing;
const Mat4 = space.Mat4;
const square: @import("../geometry.zig").Rect = .{ .x = -100, .y = -100, .w = 200, .h = 200 };

test "two planes that cross are split once, and each half takes its side" {
    const gpa = testing.allocator;
    var bsp: Bsp = .empty;
    defer bsp.deinit(gpa);
    var overlap: Overlap = .empty;
    defer overlap.deinit(gpa);
    const view = Mat4.translation(.{ .x = 400, .y = 300, .z = 0 }).times(Mat4.perspective(800));
    _ = try bsp.addPlane(gpa, view.times(Mat4.rotationY(0.7)), square, 0);
    _ = try bsp.addPlane(gpa, view.times(Mat4.rotationY(-0.7)), square, 1);
    try overlap.sort(gpa, &bsp);
    try testing.expectEqual(1, overlap.stats.splits);
    try testing.expectEqual(3, overlap.order.items.len);
    // The plane that was not split sits between the halves of the other.
    try testing.expectEqual(0, overlap.order.items[1]);
}

test "planes far apart on screen are not compared, and none is split" {
    const gpa = testing.allocator;
    var bsp: Bsp = .empty;
    defer bsp.deinit(gpa);
    var overlap: Overlap = .empty;
    defer overlap.deinit(gpa);
    const view = Mat4.translation(.{ .x = 400, .y = 300, .z = 0 }).times(Mat4.perspective(800));
    for (0..10) |i| {
        const x: f32 = @floatFromInt(i);
        const placed = view.times(Mat4.translation(.{ .x = x * 80 - 360, .y = 0, .z = 0 })).times(Mat4.rotationY(0.3 * x));
        _ = try bsp.addPlane(gpa, placed, .{ .x = -30, .y = -30, .w = 60, .h = 60 }, @intCast(i));
    }
    try overlap.sort(gpa, &bsp);
    try testing.expectEqual(0, overlap.stats.splits);
    try testing.expectEqual(10, overlap.order.items.len);
}

test "a plane in front of another is drawn after it" {
    const gpa = testing.allocator;
    var bsp: Bsp = .empty;
    defer bsp.deinit(gpa);
    var overlap: Overlap = .empty;
    defer overlap.deinit(gpa);
    const view = Mat4.translation(.{ .x = 400, .y = 300, .z = 0 }).times(Mat4.perspective(800));
    const quad: @import("../geometry.zig").Rect = .{ .x = -50, .y = -50, .w = 100, .h = 100 };
    _ = try bsp.addPlane(gpa, view.times(Mat4.translation(.{ .x = 0, .y = 0, .z = 100 })), quad, 0);
    _ = try bsp.addPlane(gpa, view, quad, 1);
    try overlap.sort(gpa, &bsp);
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, overlap.order.items);
}
