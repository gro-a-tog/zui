//! The walk down a block formatting context that holds floats, by CSS 2.2
//! §8.3.1 and §9.5. Margins collapse through the top edges of boxes, so a box
//! has no place until something ends the margins above it: a line, a border, a
//! padding, a height or clearance. `Walk` keeps those margins, the boxes they
//! still move, and the floats inside those boxes, which wait with them.

const std = @import("std");
const style = @import("../style.zig");
const block = @import("block.zig");
const Strut = block.Strut;

/// A float whose container has no place yet.
pub const Waiting = struct {
    node: u32,
    side: style.Float,
    /// The content box of its container across, in the view's coordinates.
    left: f32,
    width: f32,
    /// Where the flow puts the top of its margin box, and where its
    /// container's content box starts, from the top of the root's content
    /// box, by the last `Walk.probe`.
    top: f32 = 0,
    content: f32 = 0,
    /// Where its left border edge goes once it has a place, and whether that
    /// is between the device pixels of the place it was laid out in.
    x: f32 = 0,
    is_between: bool = false,
};

/// Where the `clear` of a box puts its top border edge (CSS 2.2 §9.5.2).
pub const Clearance = union(enum) {
    none,
    /// No higher than the bottom of floats that have a place.
    least: f32,
    /// At the bottom of floats that waited beside the box. The margins of
    /// the box would have moved them with it, so its edge was never past
    /// them, however large those margins.
    exact: f32,
};

/// A box the walk is inside, in the frame of the function that walks it. The
/// walk points at it from `begin` to `end`.
pub const Frame = struct {
    outer: ?*Frame = null,
    /// Where the top of its content box is, from the top of the root's, or
    /// null while the margins above it are open.
    content: ?f32 = null,
    /// Where `Walk.probe` put its top border edge.
    top: f32 = 0,
    /// Its top border and padding.
    above: f32 = 0,
    clearance: Clearance = .none,
    /// Whether `Walk.probe` gave it clearance.
    is_cleared: bool = false,
    /// The margins before a box that may have clearance, which would keep
    /// them apart from its own.
    before: Strut = .empty,
    /// How many floats waited as the box began.
    waiting: usize = 0,
    /// `Walk.is_after_clearance` as the box began.
    was_after_clearance: bool = false,
};

/// Begins and ends each box in declaration order, as `std.json.Stringify`
/// begins and ends objects.
pub const Walk = struct {
    /// The innermost box the walk is inside.
    frame: *Frame,
    /// The floats that wait, from `first` on. Those before it belong to the
    /// walk around this one.
    waiting: *std.ArrayList(Waiting),
    first: usize,
    /// The bottom border edge of the last box with a place, or the top of the
    /// content box around it, from the top of the root's.
    edge: f32 = 0,
    /// The margins below `edge` that adjoin, but for those in `Frame.before`.
    margins: Strut = .empty,
    /// Whether the margins that wait passed through a box with clearance,
    /// and so collapse with no bottom margin of the box around it (§8.3.1).
    is_after_clearance: bool = false,

    /// A walk down the box of `frame`, whose content box starts at 0.
    pub fn init(frame: *Frame, waiting: *std.ArrayList(Waiting)) Walk {
        frame.* = .{ .content = 0, .waiting = waiting.items.len };
        return .{ .frame = frame, .waiting = waiting, .first = waiting.items.len };
    }

    /// Whether the margins above the innermost box are open, so that it and
    /// the floats that wait have no place.
    pub fn isOpen(walk: *const Walk) bool {
        return walk.frame.content == null;
    }

    /// Whether a float that `clear` names waits.
    pub fn isWaitingFor(walk: *const Walk, clear: style.Clear) bool {
        for (walk.waiting.items[walk.first..]) |float| {
            if (clear.isClearing(float.side)) return true;
        }
        return false;
    }

    /// Where the next border edge goes if it ends the margins above it. Puts
    /// each open box and each float that waits where that would, and leaves
    /// them open.
    pub fn probe(walk: *Walk) f32 {
        const at = walk.probeBoxes();
        for (walk.waiting.items[walk.first..], walk.first..) |*float, i| {
            var frame = walk.frame;
            if (frame.content) |content_top| {
                float.top = at;
                float.content = content_top;
                continue;
            }
            while (frame.waiting > i) frame = frame.outer.?;
            float.top = frame.top;
            float.content = frame.top;
        }
        return at;
    }

    /// `probe` for the boxes alone.
    fn probeBoxes(walk: *const Walk) f32 {
        var at = walk.edge + joined(walk.frame, walk.margins).collapsed();
        // Whether clearance took the margins that `at` was made of apart.
        var is_apart = false;
        var frame = walk.frame;
        while (frame.content == null) : (frame = frame.outer.?) {
            frame.is_cleared = frame.clearance == .exact;
            if (frame.is_cleared) {
                is_apart = true;
                at = frame.clearance.exact;
            }
        }
        frame = walk.frame;
        while (frame.content == null) : (frame = frame.outer.?) frame.top = at;
        // From the outermost in, a box beside a float that it clears goes
        // below it with every box inside it.
        while (walk.outermostBeside()) |cleared| {
            if (!is_apart) {
                // The boxes around it stay where the margins before it put
                // them.
                const around = walk.edge + joined(cleared.outer.?, cleared.before).collapsed();
                frame = cleared.outer.?;
                while (frame.content == null) : (frame = frame.outer.?) frame.top = around;
            }
            is_apart = true;
            cleared.is_cleared = true;
            at = cleared.clearance.least;
            frame = walk.frame;
            while (true) : (frame = frame.outer.?) {
                frame.top = at;
                if (frame == cleared) break;
            }
        }
        return at;
    }

    /// `margins` with those before each open box from `innermost` out.
    fn joined(innermost: *const Frame, margins: Strut) Strut {
        var result = margins;
        var frame = innermost;
        while (frame.content == null) : (frame = frame.outer.?) result.join(frame.before);
        return result;
    }

    /// The outermost open box that `probeBoxes` put beside a float it clears.
    fn outermostBeside(walk: *const Walk) ?*Frame {
        var result: ?*Frame = null;
        var frame = walk.frame;
        while (frame.content == null) : (frame = frame.outer.?) {
            if (frame.clearance == .least and !frame.is_cleared and frame.clearance.least > frame.top) result = frame;
        }
        return result;
    }

    /// Ends the margins above the innermost box, which gives each open box
    /// and each float that waits its place, and returns where the next
    /// border edge goes.
    pub fn settle(walk: *Walk) f32 {
        const at = walk.probe();
        place(walk.frame);
        walk.edge = at;
        walk.margins = .empty;
        return at;
    }

    /// Gives each open box from `innermost` out the place `probe` gave it.
    fn place(innermost: *Frame) void {
        var frame = innermost;
        while (frame.content == null) : (frame = frame.outer.?) {
            frame.content = frame.top + frame.above;
            frame.before = .empty;
        }
    }

    /// Begins the next box, whose top margin is `margin` and whose top border
    /// and padding are `above` high. `has_line` says that a line is the first
    /// thing in it. Either gives it its place.
    pub fn begin(walk: *Walk, frame: *Frame, margin: f32, clearance: Clearance, above: f32, has_line: bool) void {
        frame.* = .{
            .outer = walk.frame,
            .above = above,
            .clearance = clearance,
            .waiting = walk.waiting.items.len,
            .was_after_clearance = walk.is_after_clearance,
        };
        if (clearance != .none) {
            frame.before = walk.margins;
            walk.margins = .empty;
        }
        walk.margins.add(margin);
        walk.frame = frame;
        walk.is_after_clearance = false;
        if (above == 0 and !has_line) return;
        _ = walk.settle();
        walk.edge += above;
    }

    /// Adds the margins `inside` of the first blocks among the lines of the
    /// innermost box, and gives the box its place unless they collapse through
    /// it.
    pub fn beginLines(walk: *Walk, inside: block.Margins) void {
        walk.margins.join(inside.top);
        if (!inside.is_through) _ = walk.settle();
    }

    /// The height of what the innermost box holds, whose bottom border and
    /// padding are `below` high, once each child has ended. The margins at
    /// its end count where a border or padding keeps them in, or where they
    /// passed through a box with clearance.
    pub fn content(walk: *Walk, below: f32) f32 {
        const frame = walk.frame;
        if (below != 0 or walk.is_after_clearance) {
            if (frame.content == null) _ = walk.settle();
            walk.edge += walk.margins.collapsed();
            walk.margins = .empty;
        }
        return if (frame.content) |start| @max(walk.edge - start, 0) else 0;
    }

    /// Ends the innermost box, `height` high with the bottom margin `margin`,
    /// and returns where its top border edge is from the top of the content box
    /// around it. `is_fitted` says that its content alone gives its height, so
    /// that the margins at its end collapse with its own.
    pub fn end(walk: *Walk, height: f32, is_fitted: bool, margin: f32) f32 {
        const frame = walk.frame;
        const outer = frame.outer.?;
        defer {
            walk.frame = outer;
            walk.margins.add(margin);
        }
        if (frame.content == null and height > 0) _ = walk.settle();
        if (frame.content) |start| {
            const top = start - frame.above;
            walk.edge = top + height;
            if (!is_fitted) walk.margins = .empty;
            walk.is_after_clearance = false;
            return top - outer.content.?;
        }
        const top = walk.probe();
        if (frame.is_cleared) {
            // What follows starts from where its own margins do.
            place(outer);
            walk.edge = top - walk.margins.collapsed();
        } else walk.margins.join(frame.before);
        walk.is_after_clearance = frame.is_cleared or frame.was_after_clearance;
        return if (outer.content) |start| top - start else 0;
    }

    /// Ends a box that no walk goes into, which stands at `top`, from the top
    /// of the root's content box, and is `height` high, with the bottom
    /// margin `margin`. Returns where it is from the top of the content box
    /// around it, which has a place.
    pub fn pass(walk: *Walk, top: f32, height: f32, margin: f32) f32 {
        walk.edge = top + height;
        walk.margins = .of(margin);
        walk.is_after_clearance = false;
        return top - walk.frame.content.?;
    }
};

const testing = std.testing;

/// A walk down a box, with a float 20 high that waits inside another.
const TestWalk = struct {
    root: Frame = .{},
    box: Frame = .{},
    waiting: std.ArrayList(Waiting) = .empty,

    fn begin(t: *TestWalk, margin: f32, clearance: Clearance) !Walk {
        var walk: Walk = .init(&t.root, &t.waiting);
        walk.begin(&t.box, margin, clearance, 0, false);
        try t.waiting.append(testing.allocator, .{ .node = 0, .side = .left, .left = 0, .width = 100 });
        return walk;
    }

    fn deinit(t: *TestWalk) void {
        t.waiting.deinit(testing.allocator);
    }
};

test "a box and the float in it wait for the margins above them to end (CSS 2.2 8.3.1, 9.5.1 rule 4)" {
    var t: TestWalk = .{};
    defer t.deinit();
    var walk = try t.begin(10, .none);
    try testing.expect(walk.isOpen());
    try testing.expectEqual(10, walk.probe());
    try testing.expectEqual(10, t.waiting.items[0].top);

    var child: Frame = undefined;
    walk.begin(&child, 30, .none, 5, false);
    try testing.expect(!walk.isOpen());
    try testing.expectEqual(30, t.waiting.items[0].top);
    try testing.expectEqual(30, t.waiting.items[0].content);
    // The edge is under the border and padding that ended them.
    try testing.expectEqual(35, walk.edge);
    try testing.expectEqual(0, walk.content(0));
    try testing.expectEqual(0, walk.end(15, false, 7));
    try testing.expectEqual(15, walk.content(0));
    try testing.expectEqual(30, walk.end(15, true, 3));
    try testing.expectEqual(45 + 7, walk.settle());
}

test "a box with nothing in it lets the margins around it through (CSS 2.2 8.3.1)" {
    var t: TestWalk = .{};
    defer t.deinit();
    var walk = try t.begin(10, .none);
    try testing.expectEqual(0, walk.content(0));
    try testing.expectEqual(10, walk.end(0, true, 25));
    try testing.expectEqual(25, walk.settle());
}

test "a box beside a float with a place that it clears goes below it, and one below it stays (CSS 2.2 9.5.2)" {
    var t: TestWalk = .{};
    defer t.deinit();
    var walk = try t.begin(10, .{ .least = 50 });
    try testing.expectEqual(50, walk.settle());
    try testing.expectEqual(50, t.waiting.items[0].top);

    var other: TestWalk = .{};
    defer other.deinit();
    walk = try other.begin(60, .{ .least = 50 });
    try testing.expectEqual(60, walk.settle());
}

test "a box that clears a float which waited goes to its bottom, whatever its margin (CSS 2.2 9.5.2)" {
    var t: TestWalk = .{};
    defer t.deinit();
    var walk = try t.begin(60, .{ .exact = 50 });
    try testing.expectEqual(50, walk.settle());
}

test "the margins through a box with clearance stay inside the box around it (CSS 2.2 8.3.1)" {
    var t: TestWalk = .{};
    defer t.deinit();
    var walk = try t.begin(0, .none);
    var line: Frame = undefined;
    walk.begin(&line, 0, .none, 0, true);
    walk.edge += 10;
    try testing.expectEqual(10, walk.content(0));
    _ = walk.end(10, true, 0);
    var cleared: Frame = undefined;
    walk.begin(&cleared, 20, .{ .least = 40 }, 0, false);
    try testing.expectEqual(40, walk.end(0, true, 0));
    try testing.expectEqual(40, walk.content(0));
    try testing.expectEqual(0, walk.end(40, true, 40));
    try testing.expectEqual(80, walk.settle());
}
