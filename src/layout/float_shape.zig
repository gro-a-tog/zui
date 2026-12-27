//! The shapes that lines wrap around beside floats (css-shapes-1). A `Shape`
//! is a `style.FloatShape` placed in the margin box of its float, whose
//! `reach` says how far it goes across beside a line. `Shapes` holds those of
//! a tape from one layout to the next, so that a float that did not change
//! keeps its shape, and the lines beside it, and a steady layout allocates
//! nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Figure = style.shape.Figure;
const hashValue = style.shape.hashValue;
const float_image = @import("float_image.zig");
const Point = geometry.Point;
const Size = geometry.Size;

pub const Shape = struct {
    /// The size of the margin box, from whose corner every length of it is
    /// measured, and which cuts it (css-shapes-1
    /// §relation-to-box-model-and-float-behavior).
    size: Size,
    /// How far around its lines it goes, as `shape-margin` grows it.
    margin: f32 = 0,
    /// Its edge.
    lines: std.ArrayList([2]Point) = .empty,
    /// The hash of all it was made of.
    hash: u64,
    /// The layout that last asked for it, as `Shapes.layout` counts them.
    used: u32,

    /// A shape as what is kept from one layout to the next has it. The hash
    /// tells it from another shape that has taken its room since.
    pub const Ref = struct {
        at: ?*const Shape = null,
        hash: u64 = 0,

        pub const none: Ref = .{};
    };

    /// How far a line may stray from a curve of the edge, in pixels.
    const tolerance = 0.01;
    /// How far a line of the edge comes into a stretch to count beside it.
    const slack = 1.0 / 128.0;

    /// The leftmost and the rightmost place of the shape beside the stretch
    /// from `top` down to `bottom`, or null where it has none there. They are
    /// one place where the shape is a line down, which encloses nothing and
    /// still holds lines off (css-shapes-1
    /// §relation-to-box-model-and-float-behavior). O(n) in the lines of its
    /// edge.
    pub fn reach(shape: *const Shape, top: f32, bottom: f32) ?[2]f32 {
        var beside: Beside = .{ .top = @max(top, 0), .bottom = @min(@max(bottom, top + 2 * slack), shape.size.h) };
        if (!(beside.bottom > beside.top)) return null;
        for (shape.lines.items) |line| {
            const from, const to = line;
            if (shape.margin == 0) {
                beside.addLine(from, to);
                continue;
            }
            // Everything within the margin of a line is a disk around each end
            // and what lies between the two disks.
            beside.addDisk(from, shape.margin);
            beside.addDisk(to, shape.margin);
            const across = to.x - from.x;
            const down = to.y - from.y;
            const length = std.math.hypot(across, down);
            if (!(length > 0)) continue;
            const off: Point = .{ .x = -down / length * shape.margin, .y = across / length * shape.margin };
            beside.addLine(.{ .x = from.x + off.x, .y = from.y + off.y }, .{ .x = to.x + off.x, .y = to.y + off.y });
            beside.addLine(.{ .x = from.x - off.x, .y = from.y - off.y }, .{ .x = to.x - off.x, .y = to.y - off.y });
        }
        if (!(beside.left <= shape.size.w and beside.right >= 0)) return null;
        return .{ @max(beside.left, 0), @min(beside.right, shape.size.w) };
    }

    /// The places of a shape beside a stretch of height.
    const Beside = struct {
        top: f32,
        bottom: f32,
        left: f32 = std.math.inf(f32),
        right: f32 = -std.math.inf(f32),

        fn has(beside: *const Beside, top: f32, bottom: f32) bool {
            return bottom > beside.top + slack and top < beside.bottom - slack;
        }

        fn add(beside: *Beside, left: f32, right: f32) void {
            beside.left = @min(beside.left, left);
            beside.right = @max(beside.right, right);
        }

        /// A line straight across adds nothing, since those that it joins
        /// say where it ends.
        fn addLine(beside: *Beside, from: Point, to: Point) void {
            const high, const low = if (from.y <= to.y) .{ from, to } else .{ to, from };
            if (high.y == low.y or !beside.has(high.y, low.y)) return;
            const first = xAt(high, low, beside.top, high.x);
            const last = xAt(high, low, beside.bottom, low.x);
            beside.add(@min(first, last), @max(first, last));
        }

        /// Where the line from `high` down to `low` is at `y`, or `end` where
        /// it does not get there.
        fn xAt(high: Point, low: Point, y: f32, end: f32) f32 {
            if (y <= high.y or y >= low.y) return end;
            return high.x + (low.x - high.x) * ((y - high.y) / (low.y - high.y));
        }

        fn addDisk(beside: *Beside, center: Point, radius: f32) void {
            if (!beside.has(center.y - radius, center.y + radius)) return;
            const off = std.math.clamp(center.y, beside.top, beside.bottom) - center.y;
            const half = @sqrt(@max(radius * radius - off * off, 0));
            beside.add(center.x - half, center.x + half);
        }
    };
};

/// The shapes of the floats of a tape.
pub const Shapes = struct {
    all: std.ArrayList(*Shape) = .empty,
    /// How many layouts of the tape have started.
    layout: u32 = 0,
    /// The pictures that shapes are made of.
    pictures: float_image.Pictures = .empty,
    /// The flow that the boxes of the floats are in, and so their shapes, whose
    /// lengths are those of the screen (css-shapes-1 §basic-shapes).
    mode: style.WritingMode = .horizontal_tb,

    pub const empty: Shapes = .{};

    pub fn deinit(shapes: *Shapes, gpa: Allocator) void {
        for (shapes.all.items) |shape| {
            shape.lines.deinit(gpa);
            gpa.destroy(shape);
        }
        shapes.all.deinit(gpa);
        shapes.pictures.deinit(gpa);
        shapes.* = undefined;
    }

    /// Notes that a layout of the tape starts. A shape that neither it nor the
    /// one before asks for gives its room to the next one made.
    pub fn start(shapes: *Shapes) void {
        shapes.layout +%= 1;
    }

    /// What lines wrap around beside a float that declares `declared`, whose
    /// boxes stand in `edges` with the corner of the margin box at the origin,
    /// but for their corners, and whose containing block is `width` wide. None
    /// where that is the margin box itself. The shape stands for as long as
    /// each layout asks for it, at one address. Out of line, as few floats
    /// have a shape.
    pub noinline fn of(shapes: *Shapes, gpa: Allocator, declared: *const style.FloatShape, edges: style.shape.Boxes, width: f32) Allocator.Error!Shape.Ref {
        const box = edges.rectOf(.margin_box);
        const size: Size = .{ .w = box.w, .h = box.h };
        if (!(size.w > 0 and size.h > 0)) return .none;
        const mode = shapes.mode;
        var boxes = if (mode.isVertical()) onScreen(edges, mode, size) else edges;
        boxes.radius = declared.corners.radius;
        boxes.contour = declared.corners.contour;
        const whole = boxes.rectOf(.margin_box);
        var hasher: std.hash.Wyhash = .init(0);
        const figure: ?Figure = switch (declared.outside) {
            .shape => |clip| figure: {
                const figure = clip.figureIn(boxes);
                if (figure.plain()) |plain| {
                    const rect, const radius = plain;
                    if (std.meta.eql(rect, whole) and std.meta.eql(radius, .{})) return .none;
                }
                figure.hash(&hasher);
                break :figure figure;
            },
            // One that draws nothing is no shape (css-shapes-1
            // §shapes-from-image).
            .image => |image| none: {
                if (!shapes.pictures.draws(image)) return .none;
                hashValue(&hasher, .{ image, declared.threshold, boxes.rectOf(.content_box) });
                shapes.pictures.hash(&hasher, image);
                break :none null;
            },
        };
        const margin = @max(declared.margin.resolve(width), 0);
        hashValue(&hasher, .{ size, margin });
        if (mode.isVertical()) hashValue(&hasher, mode);
        const found = try shapes.getOrPut(gpa, hasher.final());
        const shape = found.shape;
        if (found.found_existing) return .{ .at = shape, .hash = shape.hash };
        shape.size = size;
        shape.margin = margin;
        errdefer shape.hash = 0;
        if (figure) |placed| {
            var walk = placed.lines(.closed, Shape.tolerance);
            while (walk.next()) |line| try shape.lines.append(gpa, line);
            // A circle of no radius draws no line, and its margin still grows it.
            if (shape.lines.items.len == 0) try shape.lines.append(gpa, @splat(placed.start()));
        } else try float_image.appendEdges(gpa, &shape.lines, &shapes.pictures, declared.outside.image, boxes.rectOf(.content_box), declared.threshold, if (mode.isVertical()) .down else .across);
        if (mode.isVertical()) for (shape.lines.items) |*line| for (line) |*point| {
            point.* = mode.flowPoint(point.*, size);
        };
        return .{ .at = shape, .hash = shape.hash };
    }

    /// `boxes`, whose margin box is `size` in the flow of `mode`, on screen.
    fn onScreen(boxes: style.shape.Boxes, mode: style.WritingMode, size: Size) style.shape.Boxes {
        return .{
            .border = mode.rectOf(boxes.border, size),
            .widths = mode.edgesOf(boxes.widths),
            .insets = mode.edgesOf(boxes.insets),
            .margin = mode.edgesOf(boxes.margin),
        };
    }

    const GetOrPutResult = struct { shape: *Shape, found_existing: bool };

    /// The shape made of what `hash` is the hash of, or room for it with no
    /// lines, which the caller fills.
    fn getOrPut(shapes: *Shapes, gpa: Allocator, hash: u64) Allocator.Error!GetOrPutResult {
        var unused: ?*Shape = null;
        for (shapes.all.items) |shape| {
            if (shape.hash == hash) {
                shape.used = shapes.layout;
                return .{ .shape = shape, .found_existing = true };
            }
            if (shapes.layout -% shape.used > 1) unused = shape;
        }
        const shape = unused orelse made: {
            try shapes.all.ensureUnusedCapacity(gpa, 1);
            const made = try gpa.create(Shape);
            made.lines = .empty;
            shapes.all.appendAssumeCapacity(made);
            break :made made;
        };
        shape.* = .{ .size = .{}, .lines = shape.lines, .hash = hash, .used = shapes.layout };
        shape.lines.clearRetainingCapacity();
        return .{ .shape = shape, .found_existing = false };
    }
};

test {
    _ = float_image;
}

const testing = std.testing;
const FloatShape = style.FloatShape;

/// A float of 100 by 100 pixels with no margin.
const plain_boxes: style.shape.Boxes = .{ .border = .{ .w = 100, .h = 100 } };

fn expectReach(expected: ?[2]f32, shape: *const Shape, top: f32, bottom: f32) !void {
    const wants = expected orelse return testing.expectEqual(null, shape.reach(top, bottom));
    const reach = shape.reach(top, bottom) orelse return error.TestExpectedReach;
    for (wants, reach) |want, got| try testing.expectApproxEqAbs(want, got, 0.02);
}

test "a line keeps clear of the widest part of a circle beside it (css-shapes-1 §shape-outside-property)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const circle: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .circle = .{} } } } };
    const shape = (try shapes.of(testing.allocator, &circle, plain_boxes, 500)).at.?;
    try expectReach(.{ 0, 100 }, shape, 40, 60);
    // 20 above the middle, the half width is 45.826.
    try expectReach(.{ 50 - 45.826, 50 + 45.826 }, shape, 10, 30);
    try expectReach(.{ 50 - 45.826, 50 + 45.826 }, shape, 70, 90);
    try expectReach(.{ 0, 100 }, shape, -20, 200);
}

test "a shape stands beside no stretch that it only touches, and none past the margin box" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const inset: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .inset = .{ .top = .pixels(40), .left = .pixels(-30), .right = .pixels(20), .bottom = .pixels(-50) } } } } };
    const shape = (try shapes.of(testing.allocator, &inset, plain_boxes, 500)).at.?;
    try expectReach(null, shape, 20, 40);
    try expectReach(.{ 0, 80 }, shape, 20, 41);
    try expectReach(.{ 0, 80 }, shape, 90, 120);
    try expectReach(null, shape, 100, 120);
    const beside: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .inset = .{ .left = .pixels(110), .right = .pixels(-30) } } } } };
    try expectReach(null, (try shapes.of(testing.allocator, &beside, plain_boxes, 500)).at.?, 0, 100);
}

test "a line is beside the slanted side of a polygon where the side is farthest out" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const points = [_]style.paint.Position{ .top_left, .{ .x = .share(1), .y = .share(1) }, .{ .x = .{}, .y = .share(1) } };
    const triangle: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .polygon = .{ .points = &points } } } } };
    const shape = (try shapes.of(testing.allocator, &triangle, plain_boxes, 500)).at.?;
    try expectReach(.{ 0, 20 }, shape, 0, 20);
    try expectReach(.{ 0, 100 }, shape, 80, 100);
}

test "a shape grows by its margin, round its corners, and no farther than the margin box (css-shapes-1 §shape-margin-property)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    var inset: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .inset = .{ .top = .pixels(40), .right = .pixels(40), .bottom = .pixels(40), .left = .pixels(40) } } } }, .margin = .share(0.02) };
    const grown = (try shapes.of(testing.allocator, &inset, plain_boxes, 500)).at.?;
    try expectReach(.{ 30, 70 }, grown, 45, 55);
    // 6 above the box, the disk around its corner is 8 wide.
    try expectReach(.{ 32, 68 }, grown, 20, 34);
    try expectReach(null, grown, 0, 30);
    inset.margin = .pixels(60);
    try expectReach(.{ 0, 100 }, (try shapes.of(testing.allocator, &inset, plain_boxes, 500)).at.?, 0, 100);
}

test "the edge of a shape that encloses nothing still holds lines off, and grows by its margin (css-shapes-1 §relation-to-box-model-and-float-behavior)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const line_down: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .inset = .{ .left = .share(0.5), .right = .share(0.5) } } } } };
    try expectReach(.{ 50, 50 }, (try shapes.of(testing.allocator, &line_down, plain_boxes, 500)).at.?, 20, 40);
    var across: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .inset = .{ .top = .share(0.5), .bottom = .share(0.5), .right = .pixels(30) } } } } };
    try expectReach(null, (try shapes.of(testing.allocator, &across, plain_boxes, 500)).at.?, 0, 100);
    across.margin = .pixels(10);
    try expectReach(.{ 0, 80 }, (try shapes.of(testing.allocator, &across, plain_boxes, 500)).at.?, 0, 100);
    var point: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .circle = .{ .radius = .{ .length = .{} } } } } } };
    try expectReach(null, (try shapes.of(testing.allocator, &point, plain_boxes, 500)).at.?, 0, 100);
    point.margin = .pixels(20);
    try expectReach(.{ 30, 70 }, (try shapes.of(testing.allocator, &point, plain_boxes, 500)).at.?, 0, 100);
}

test "the edge of the margin box is no shape, unless its corners are round or something grows it" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const boxes: style.shape.Boxes = .{ .border = .{ .x = 20, .y = 10, .w = 60, .h = 80 }, .margin = .{ .left = 20, .right = 20, .top = 10, .bottom = 10 } };
    const edge: FloatShape = .{ .outside = .{ .shape = .{ .box = .margin_box } } };
    try testing.expectEqual(null, (try shapes.of(testing.allocator, &edge, boxes, 500)).at);
    try testing.expectEqual(0, shapes.all.items.len);
    const border: FloatShape = .{ .outside = .{ .shape = .{ .box = .border_box } } };
    const shape = (try shapes.of(testing.allocator, &border, boxes, 500)).at.?;
    try expectReach(.{ 20, 80 }, shape, 0, 100);
    try expectReach(null, shape, 0, 10);
}

test "a float that did not change keeps its shape, and one that two layouts left out gives its room away" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const circle: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .circle = .{} } } } };
    var boxes = plain_boxes;
    shapes.start();
    const first = try shapes.of(testing.allocator, &circle, boxes, 500);
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    shapes.start();
    try testing.expectEqual(first, try shapes.of(failing.allocator(), &circle, boxes, 500));
    boxes.border.w = 60;
    shapes.start();
    const second = (try shapes.of(testing.allocator, &circle, boxes, 500)).at.?;
    try testing.expect(second != first.at.?);
    shapes.start();
    boxes.border.w = 40;
    // In the room of the one that the layout before left out too, and still
    // another than it.
    const third = try shapes.of(failing.allocator(), &circle, boxes, 500);
    try testing.expectEqual(first.at, third.at);
    try testing.expect(!std.meta.eql(first, third));
    try testing.expectEqual(2, shapes.all.items.len);
}

test "a float whose image has no pixel past the threshold leaves lines all of the room, and one that draws nothing has no shape (css-shapes-1 §shapes-from-image)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const boxes: style.shape.Boxes = .{ .border = .{ .x = 5, .w = 60, .h = 40 }, .insets = .all(10), .margin = .{ .left = 5 } };
    const stops = [_]style.Stop{ .{ .color = .rgb(0), .at = .share(0.5) }, .{ .color = .transparent, .at = .share(0.5) } };
    var drawn: FloatShape = .{ .outside = .{ .image = .{ .linear = .{ .angle = 90, .stops = &stops } } }, .threshold = 0.5 };
    // The left half of the content box.
    const half = (try shapes.of(testing.allocator, &drawn, boxes, 500)).at.?;
    try expectReach(.{ 15, 35 }, half, 0, 40);
    try expectReach(null, half, 0, 10);
    drawn.threshold = 1;
    try expectReach(null, (try shapes.of(testing.allocator, &drawn, boxes, 500)).at.?, 0, 40);
    drawn.outside.image = .{ .url = "gone.png" };
    try testing.expectEqual(null, (try shapes.of(testing.allocator, &drawn, boxes, 500)).at);
}

test "a shape on screen turns into the flow of its float (css-shapes-1 §basic-shapes)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    // The box is 60 across and 80 down on screen, with a margin of 10 at its
    // left, and the triangle fills its top left corner.
    const points = [_]style.paint.Position{ .top_left, .{ .x = .share(1), .y = .{} }, .{ .x = .{}, .y = .share(1) } };
    const triangle: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .polygon = .{ .points = &points } }, .box = .border_box } } };
    const stops = [_]style.Stop{ .{ .color = .rgb(0), .at = .share(0.25) }, .{ .color = .transparent, .at = .share(0.25) } };
    const drawn: FloatShape = .{ .outside = .{ .image = .{ .linear = .{ .angle = 180, .stops = &stops } } } };
    const size: Size = .{ .w = 80, .h = 70 };
    const cases = [_]struct { style.WritingMode, [2]f32, [2]f32, [2]f32 }{
        .{ .vertical_lr, .{ 10, 40 }, .{ 0, 80 }, .{ 0, 20 } },
        .{ .vertical_rl, .{ 30, 60 }, .{ 0, 80 }, .{ 0, 20 } },
        .{ .sideways_lr, .{ 10, 40 }, .{ 0, 80 }, .{ 60, 80 } },
    };
    for (cases) |case| {
        const mode, const near, const reach, const top = case;
        errdefer std.debug.print("{t}\n", .{mode});
        shapes.mode = mode;
        const boxes: style.shape.Boxes = .{
            .border = mode.flowRect(.{ .x = 10, .w = 60, .h = 80 }, size),
            .margin = mode.flowEdges(.{ .left = 10 }),
        };
        const shape = (try shapes.of(testing.allocator, &triangle, boxes, 500)).at.?;
        try testing.expectEqual(size, shape.size);
        try expectReach(reach, shape, near[0], near[1]);
        const pixels = (try shapes.of(testing.allocator, &drawn, boxes, 500)).at.?;
        try expectReach(top, pixels, near[0], near[1]);
        try expectReach(null, pixels, if (mode == .vertical_rl) 60 else 0, if (mode == .vertical_rl) 70 else 10);
    }
}
