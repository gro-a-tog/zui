//! The basic shapes of css-shapes-1, as `clip-path`, `offset-path` and
//! `border-shape` name them, and the boxes of an element that they are
//! measured in. A `Shape` is what a sheet says, in lengths and shares of a
//! box. `Figure` is one placed in a box, whose outline can be walked.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const deep = @import("deep.zig");
const Calculation = @import("calculation.zig").Calculation;
const paint = @import("paint.zig");
const Distance = paint.Distance;
const AnyDistance = paint.AnyDistance;
const Position = paint.Position;
const AnyPosition = paint.AnyPosition;
const Rect = geometry.Rect;

pub const Figure = @import("figure.zig").Figure;
pub const Lines = @import("figure.zig").Lines;
pub const hashValue = @import("figure.zig").hashValue;
pub const FillRule = @import("../path.zig").FillRule;

/// A basic shape, whose lengths are pixels and shares of its box.
pub const Shape = ShapeOf(Distance);

/// The basic shapes with lengths of the type `Length`, which is `Distance`, or
/// `AnyDistance` for one that a math function gives a length.
pub fn ShapeOf(comptime Length: type) type {
    return union(enum) {
        /// `inset()`, `rect()` and `xywh()`, all as insets.
        inset: Inset,
        circle: Circle,
        ellipse: Ellipse,
        polygon: Polygon,
        /// `path()` and `shape()`.
        path: Path,
        /// A shape with a length that a math function gives.
        calculated: if (Length == Distance) *const Calculated else noreturn,

        const Self = @This();

        pub const Calculated = ShapeOf(AnyDistance);
        pub const Place = if (Length == Distance) Position else AnyPosition;
        pub const CornerRadius = if (Length == Distance) paint.Contour.Radius else paint.Contour.CalculatedRadius;

        /// The box moved in by each side's distance, with rounded corners.
        pub const Inset = struct {
            top: Length = .{},
            right: Length = .{},
            bottom: Length = .{},
            left: Length = .{},
            /// From the top left clockwise.
            radii: [4]CornerRadius = @splat(.{}),

            /// The rectangle it leaves of `box`. Two insets longer than the box
            /// together shrink until they meet (css-shapes-1
            /// §funcdef-basic-shape-inset).
            pub fn within(inset: Inset, box: Rect) Rect {
                const x, const w = span(inset.left.resolve(box.w), inset.right.resolve(box.w), box.w);
                const y, const h = span(inset.top.resolve(box.h), inset.bottom.resolve(box.h), box.h);
                return .{ .x = box.x + x, .y = box.y + y, .w = w, .h = h };
            }

            /// Where a side of `length` starts between two insets, and what
            /// they leave of it.
            fn span(before: f32, after: f32, length: f32) struct { f32, f32 } {
                const left = length - before - after;
                if (left >= 0) return .{ before, left };
                return .{ before * length / (before + after), 0 };
            }
        };

        pub const Circle = struct {
            radius: RadiusOf(Length) = .closest_side,
            /// Null where the shape names none, which is the middle of its box
            /// but where `offset-position` says another place.
            center: ?Place = null,
        };

        pub const Ellipse = struct {
            x: RadiusOf(Length) = .closest_side,
            y: RadiusOf(Length) = .closest_side,
            /// As `Circle.center`.
            center: ?Place = null,
        };

        pub const Polygon = struct {
            points: []const Place,
            rule: FillRule = .nonzero,
            /// The radius that rounds each corner.
            round: Length = .{},
        };

        /// Contours of lines and curves, the first command a `move`.
        pub const Path = struct {
            commands: []const Command,
            rule: FillRule = .nonzero,
            forms: Forms = .{},
        };

        /// One step of a path, with every point measured from the corner of the
        /// box. A step after a `close` starts where the closed contour did.
        pub const Command = union(enum) {
            move: Place,
            line: Place,
            /// The control point and the end.
            quad: [2]Place,
            /// The control points and the end.
            cubic: [3]Place,
            arc: Arc,
            close,

            /// SVG's `A` command.
            pub const Arc = struct {
                to: Place,
                radii: CornerRadius,
                /// Whether a share of a radius is of `diagonalOf` the box, for
                /// one that `shape()` gives both axes.
                is_shared: bool = false,
                degrees: f32 = 0,
                is_large: bool = false,
                is_clockwise: bool = false,

                /// What a share of the radii is of in a box of `size`.
                pub fn basisOfRadii(arc: Arc, size: geometry.Size) geometry.Size {
                    if (!arc.is_shared) return size;
                    const diagonal = diagonalOf(size);
                    return .{ .w = diagonal, .h = diagonal };
                }
            };

            /// The command with each length worked out in a box of `size`.
            pub fn in(command: Command, size: geometry.Size) Shape.Command {
                switch (command) {
                    inline .move, .line => |to, tag| return @unionInit(Shape.Command, @tagName(tag), to.in(size)),
                    .quad => |points| return .{ .quad = .{ points[0].in(size), points[1].in(size) } },
                    .cubic => |points| return .{ .cubic = .{ points[0].in(size), points[1].in(size), points[2].in(size) } },
                    .arc => |arc| {
                        const basis = arc.basisOfRadii(size);
                        return .{ .arc = .{
                            .to = arc.to.in(size),
                            .radii = .{ .x = .pixels(arc.radii.x.resolve(basis.w)), .y = .pixels(arc.radii.y.resolve(basis.h)) },
                            .degrees = arc.degrees,
                            .is_large = arc.is_large,
                            .is_clockwise = arc.is_clockwise,
                        } };
                    },
                    .close => return .close,
                }
            }
        };

        /// The part of a picture of `size` that the shape shows as an
        /// `object-view-box`, in the picture's own pixels, which is all of it
        /// where the shape has no area (css-images-5 §object-view-box).
        pub fn viewOf(shape: Self, size: geometry.Size) Rect {
            const whole: Rect = .{ .w = size.w, .h = size.h };
            const figure: Figure = .of(shape, whole);
            const view = figure.bounds();
            return if (view.w > 0 and view.h > 0) view else whole;
        }

        /// `shape` with its lists copied into `arena`.
        pub fn dupe(shape: Self, arena: Allocator) Allocator.Error!Self {
            var copy = shape;
            switch (copy) {
                .polygon => |*polygon| polygon.points = try arena.dupe(Place, polygon.points),
                .path => |*path| path.commands = try arena.dupe(Command, path.commands),
                .inset, .circle, .ellipse => {},
                .calculated => |calculated| copy = .{ .calculated = try deep.dupe(arena, calculated) },
            }
            return copy;
        }

        /// Whether a motion between `a` and `b` goes through shapes of their
        /// kind (css-shapes-1 §basic-shape-interpolation).
        pub fn isMovable(a: Self, b: Self) bool {
            if (a == .calculated) return if (b == .calculated) areAlike(a.calculated.*, b.calculated.*) else areAlike(a.calculated.*, b);
            return if (b == .calculated) areAlike(a, b.calculated.*) else areAlike(a, b);
        }

        /// `isMovable` for two of either type, neither of them calculated.
        fn areAlike(a: anytype, b: anytype) bool {
            return switch (a) {
                .inset => b == .inset,
                .circle => |circle| b == .circle and circle.radius == .length and b.circle.radius == .length,
                .ellipse => |ellipse| b == .ellipse and ellipse.x == .length and ellipse.y == .length and b.ellipse.x == .length and b.ellipse.y == .length,
                .polygon => |polygon| b == .polygon and polygon.points.len == b.polygon.points.len and polygon.rule == b.polygon.rule,
                .path => |path| b == .path and path.commands.len == b.path.commands.len and path.rule == b.path.rule and path.forms.areAlike(b.path.forms) and
                    for (path.commands, b.path.commands) |from, to| {
                        if (@backingInt(from) != @backingInt(to)) break false;
                        if (from == .arc and from.arc.is_shared != to.arc.is_shared) break false;
                    } else true,
                .calculated => unreachable,
            };
        }

        /// How many trees the functions in it hold together.
        pub fn countParts(shape: Self) usize {
            return if (shape == .calculated) partsIn(shape.calculated.*) else 0;
        }

        /// Whether `a` and `b` are one shape, whatever lists they point at.
        pub fn eql(a: Self, b: Self) bool {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            switch (a) {
                .polygon => |polygon| {
                    const other = b.polygon;
                    if (polygon.rule != other.rule or !std.meta.eql(polygon.round, other.round) or polygon.points.len != other.points.len) return false;
                    return for (polygon.points, other.points) |one, two| {
                        if (!std.meta.eql(one, two)) break false;
                    } else true;
                },
                .path => |path| {
                    if (path.rule != b.path.rule or path.commands.len != b.path.commands.len or !path.forms.areAlike(b.path.forms)) return false;
                    return for (path.commands, b.path.commands) |one, two| {
                        if (!std.meta.eql(one, two)) break false;
                    } else true;
                },
                .inset, .circle, .ellipse => return std.meta.eql(a, b),
                .calculated => |calculated| return deep.eql(calculated, b.calculated),
            }
        }

        /// The lists of a shape that something holds, kept for their capacity.
        pub const Lists = struct {
            points: std.ArrayList(Place) = .empty,
            commands: std.ArrayList(Command) = .empty,
            /// What calculated shapes are made of, or null before the first.
            functions: if (Length == Distance) ?*Functions else void = if (Length == Distance) null else {},

            const Functions = struct {
                /// What a copy and all it points at are in.
                arena: std.heap.ArenaAllocator.State = .init,
                /// Shapes on their way, made in turn, as one may start from the
                /// other.
                moving: [2]struct {
                    shape: Calculated = .{ .inset = .{} },
                    lists: Calculated.Lists = .{},
                    sums: Calculation.Sums = .{},
                } = @splat(.{}),
                next: u1 = 0,
            };

            pub fn deinit(lists: *Lists, gpa: Allocator) void {
                lists.points.deinit(gpa);
                lists.commands.deinit(gpa);
                if (Length == Distance) if (lists.functions) |functions| {
                    functions.arena.promote(gpa).deinit();
                    for (&functions.moving) |*moving| {
                        moving.lists.deinit(gpa);
                        moving.sums.deinit(gpa);
                    }
                    gpa.destroy(functions);
                };
                lists.* = undefined;
            }

            /// Makes room for the lists of `shape`, or of one that moves to it.
            /// One that moves to a calculated shape needs `ensureParts` too.
            pub fn ensureRoom(lists: *Lists, gpa: Allocator, shape: Self) Allocator.Error!void {
                switch (shape) {
                    .polygon => |polygon| try lists.points.ensureTotalCapacity(gpa, polygon.points.len),
                    .path => |path| try lists.commands.ensureTotalCapacity(gpa, path.commands.len),
                    .inset, .circle, .ellipse => {},
                    .calculated => |calculated| for (&(try lists.functionsIn(gpa)).moving) |*moving| try moving.lists.ensureRoom(gpa, calculated.*),
                }
            }

            /// Makes room for shapes on their way whose functions hold `parts`
            /// trees together.
            pub fn ensureParts(lists: *Lists, gpa: Allocator, parts: usize) Allocator.Error!void {
                if (parts == 0) return;
                for (&(try lists.functionsIn(gpa)).moving) |*moving| try moving.sums.ensureRoom(gpa, parts, parts);
            }

            fn functionsIn(lists: *Lists, gpa: Allocator) Allocator.Error!*Functions {
                if (lists.functions) |functions| return functions;
                const functions = try gpa.create(Functions);
                functions.* = .{};
                lists.functions = functions;
                return functions;
            }

            /// `shape` with its lists copied over these.
            pub fn hold(lists: *Lists, gpa: Allocator, shape: Self) Allocator.Error!Self {
                try lists.ensureRoom(gpa, shape);
                var held = shape;
                switch (held) {
                    .polygon => |*polygon| {
                        lists.points.clearRetainingCapacity();
                        lists.points.appendSliceAssumeCapacity(polygon.points);
                        polygon.points = lists.points.items;
                    },
                    .path => |*path| {
                        lists.commands.clearRetainingCapacity();
                        lists.commands.appendSliceAssumeCapacity(path.commands);
                        path.commands = lists.commands.items;
                    },
                    .inset, .circle, .ellipse => {},
                    .calculated => |calculated| {
                        const functions = lists.functions.?;
                        var arena: std.heap.ArenaAllocator = .init(gpa);
                        errdefer arena.deinit();
                        held = .{ .calculated = try deep.dupe(arena.allocator(), calculated) };
                        // Only now, as one on its way may point into it.
                        functions.arena.promote(gpa).deinit();
                        functions.arena = arena.state;
                    },
                }
                return held;
            }
        };

        /// A shape and how much of it a sum takes.
        pub const Term = struct { shape: Self, weight: f32 };

        /// The numbers of `terms`, at most `most_terms`, each times its weight,
        /// together. Its lists are in `lists`, which has room for them, until two
        /// more are made, and a term may be the last one made. Asserts that
        /// `isMovable` says that each moves into the first.
        pub fn sum(terms: []const Term, lists: *Lists) Self {
            for (terms) |term| {
                if (term.shape == .calculated) break;
            } else return sumInto(Self, terms, lists, {});
            const functions = lists.functions.?;
            const moving = &functions.moving[functions.next];
            functions.next +%= 1;
            moving.sums.clear();
            moving.shape = sumInto(Calculated, terms, &moving.lists, &moving.sums);
            return .{ .calculated = &moving.shape };
        }

        /// `sum` with its lists in `arena`.
        pub fn sumIn(arena: Allocator, terms: []const Term) Allocator.Error!Self {
            var lists: Lists = .{};
            var parts: usize = 0;
            for (terms) |term| {
                try lists.ensureRoom(arena, term.shape);
                parts += term.shape.countParts();
            }
            try lists.ensureParts(arena, parts);
            return sum(terms, &lists);
        }
    };
}

/// The two that a motion is between, and the one they add to.
pub const most_terms = 3;

/// How the commands of a path were written, which they no longer show: an
/// `hline` is a line, and one `by` a distance ends where it goes `to`. Paths
/// move into each other by commands written alike (css-shapes-2
/// §interpolating-shape).
pub const Forms = struct {
    /// Of the name of each command.
    names: u32 = 0,
    /// Of what each command and each of its control points counts from.
    origins: u32 = 0,
    /// Whether SVG's path data gave them, of which a relative command moves
    /// into an absolute one.
    is_data: bool = false,

    /// Whether two paths are written alike. Of two in path data, `h 20` and
    /// `H 70` are, since `path()` computes to absolute commands.
    pub fn areAlike(a: Forms, b: Forms) bool {
        return a.names == b.names and (a.origins == b.origins or (a.is_data and b.is_data));
    }
};

/// `Shape.sum` into an `R`, a shape of either type. `sums` holds the lengths that
/// functions give, or is void where none does.
fn sumInto(comptime R: type, terms: []const Shape.Term, lists: *R.Lists, sums: anytype) R {
    const first = terms[0].shape;
    const tag: std.meta.Tag(R) = switch (first) {
        .calculated => |calculated| switch (calculated.*) {
            inline else => |_, tag| @field(std.meta.Tag(R), @tagName(tag)),
        },
        inline else => |_, tag| @field(std.meta.Tag(R), @tagName(tag)),
    };
    switch (tag) {
        .polygon => {
            const len, const rule = switch (first) {
                .polygon => |polygon| .{ polygon.points.len, polygon.rule },
                .calculated => |calculated| .{ calculated.polygon.points.len, calculated.polygon.rule },
                else => unreachable,
            };
            assert(lists.points.capacity >= len);
            lists.points.items.len = len;
            for (lists.points.items, 0..) |*point, i| point.* = sumOf(R.Place, terms, Parts.point, i, sums);
            return .{ .polygon = .{ .points = lists.points.items, .rule = rule, .round = notNegative(sumOf(@FieldType(R.Polygon, "round"), terms, Parts.round, 0, sums)) } };
        },
        .path => {
            const len, const rule, const forms = switch (first) {
                .path => |path| .{ path.commands.len, path.rule, path.forms },
                .calculated => |calculated| .{ calculated.path.commands.len, calculated.path.rule, calculated.path.forms },
                else => unreachable,
            };
            assert(lists.commands.capacity >= len);
            lists.commands.items.len = len;
            const is_data = for (terms) |term| {
                if (term.shape != .path or !term.shape.path.forms.is_data) break false;
            } else true;
            for (lists.commands.items, 0..) |*command, i| {
                command.* = sumOf(R.Command, terms, Parts.command, i, sums);
                if (is_data and command.* == .arc) command.arc.radii = lifted(@TypeOf(command.arc.radii), radiiOfData(terms, i));
            }
            var written = forms;
            written.is_data = is_data;
            return .{ .path = .{ .commands = lists.commands.items, .rule = rule, .forms = written } };
        },
        inline .inset, .circle, .ellipse => |kind| {
            const name = @tagName(kind);
            return @unionInit(R, name, sumOf(@FieldType(R, name), terms, @field(Parts, name), 0, sums));
        },
        .calculated => unreachable,
    }
}

/// The sum of the radii of an arc of SVG's path data, of which one below zero
/// counts without its sign (SVG 2 §ArcOutOfRangeParameters).
fn radiiOfData(terms: []const Shape.Term, at: usize) paint.Contour.Radius {
    var x: f32 = 0;
    var y: f32 = 0;
    for (terms) |term| {
        const radii = &term.shape.path.commands[at].arc.radii;
        x += term.weight * radii.x.px;
        y += term.weight * radii.y.px;
    }
    return .{ .x = .pixels(@abs(x)), .y = .pixels(@abs(y)) };
}

/// The parts of a shape that a sum adds one by one.
const Parts = struct {
    fn point(shape: anytype, at: usize) @TypeOf(shape).Place {
        return shape.polygon.points[at];
    }

    fn round(shape: anytype, _: usize) @FieldType(@TypeOf(shape).Polygon, "round") {
        return shape.polygon.round;
    }

    fn command(shape: anytype, at: usize) @TypeOf(shape).Command {
        return shape.path.commands[at];
    }

    fn inset(shape: anytype, _: usize) @TypeOf(shape).Inset {
        return shape.inset;
    }

    fn circle(shape: anytype, _: usize) @TypeOf(shape).Circle {
        return shape.circle;
    }

    fn ellipse(shape: anytype, _: usize) @TypeOf(shape).Ellipse {
        return shape.ellipse;
    }
};

/// The sum of what `part` gives of each of `terms` at `at`.
fn sumOf(comptime T: type, terms: []const Shape.Term, comptime part: anytype, at: usize, sums: anytype) T {
    var values: [most_terms]T = undefined;
    var weights: [most_terms]f32 = undefined;
    for (terms, values[0..terms.len], weights[0..terms.len]) |term, *value, *weight| {
        weight.* = term.weight;
        value.* = if (term.shape != .calculated)
            lifted(T, part(term.shape, at))
        else if (@TypeOf(sums) != void)
            part(term.shape.calculated.*, at)
        else
            unreachable;
    }
    return added(T, values[0..terms.len], weights[0..terms.len], sums);
}

/// `value` as a `T`, which holds each length as an `AnyDistance` or is its own
/// type.
fn lifted(comptime T: type, value: anytype) T {
    if (T == @TypeOf(value)) return value;
    if (T == AnyDistance) return .{ .distance = value };
    switch (@typeInfo(T)) {
        .optional => |optional| return if (value) |held| lifted(optional.child, held) else null,
        .@"struct" => |info| {
            var result: T = undefined;
            inline for (info.field_names, info.field_types) |name, Field| @field(result, name) = lifted(Field, @field(value, name));
            return result;
        },
        .@"union" => switch (value) {
            inline else => |held, tag| return @unionInit(T, @tagName(tag), lifted(@FieldType(T, @tagName(tag)), held)),
        },
        .array => |array| {
            var result: T = undefined;
            for (&result, value) |*to, from| to.* = lifted(array.child, from);
            return result;
        },
        else => comptime unreachable,
    }
}

/// Every number of `values`, each times its weight, together. An arc whose
/// flags differ is the clockwise and the large one on the way (css-shapes-1
/// §interpolating-shape), and no radius is below zero.
fn added(comptime T: type, values: []const T, weights: []const f32, sums: anytype) T {
    if (T == AnyDistance) {
        var terms: [most_terms]Calculation.Term = undefined;
        for (terms[0..values.len], values, weights) |*term, value, weight| term.* = .{ .of = value, .weight = weight };
        return sums.add(terms[0..values.len]);
    }
    switch (@typeInfo(T)) {
        .float => {
            var sum: T = 0;
            for (values, weights) |value, weight| sum += value * weight;
            return sum;
        },
        // An easing may take one end past the other, whose weight is then none.
        .bool => return for (values, weights) |value, weight| {
            if (value and weight > 0) break true;
        } else false,
        .void => return,
        .optional => |optional| {
            var held: [most_terms]optional.child = undefined;
            var is_null = true;
            for (held[0..values.len], values) |*to, from| {
                is_null = is_null and from == null;
                to.* = from orelse .center;
            }
            return if (is_null) null else added(optional.child, held[0..values.len], weights, sums);
        },
        .@"struct" => |info| {
            var result: T = undefined;
            inline for (info.field_names, info.field_types) |name, Field| {
                var held: [most_terms]Field = undefined;
                for (held[0..values.len], values) |*to, *from| to.* = @field(from, name);
                @field(result, name) = added(Field, held[0..values.len], weights, sums);
            }
            if (T == paint.Contour.Radius or T == paint.Contour.CalculatedRadius) return .{ .x = notNegative(result.x), .y = notNegative(result.y) };
            return result;
        },
        .@"union" => switch (values[0]) {
            inline else => |_, tag| {
                const name = @tagName(tag);
                const Held = @FieldType(T, name);
                var held: [most_terms]Held = undefined;
                for (held[0..values.len], values) |*to, *from| to.* = @field(from, name);
                const sum = added(Held, held[0..values.len], weights, sums);
                return @unionInit(T, name, if (Held != void and (T == RadiusOf(Distance) or T == RadiusOf(AnyDistance))) notNegative(sum) else sum);
            },
        },
        .array => |array| {
            var result: T = undefined;
            for (&result, 0..) |*to, i| {
                var held: [most_terms]array.child = undefined;
                for (held[0..values.len], values) |*one, *from| one.* = from[i];
                to.* = added(array.child, held[0..values.len], weights, sums);
            }
            return result;
        },
        else => comptime unreachable,
    }
}

/// `length`, or zero for pixels or a share alone that an easing took below it.
/// The drawing stops a sum of both at zero.
pub fn notNegative(length: anytype) @TypeOf(length) {
    const distance = if (@TypeOf(length) == AnyDistance) length.distance else length;
    if (@TypeOf(length) == AnyDistance and length.calculation != null) return length;
    if (distance.px != 0 and distance.percent != 0) return length;
    const kept: Distance = .{ .px = @max(distance.px, 0), .percent = @max(distance.percent, 0) };
    return if (@TypeOf(length) == AnyDistance) .{ .distance = kept } else kept;
}

/// How many trees the functions in `value`, a part of a calculated shape, hold.
fn partsIn(value: anytype) usize {
    const T = @TypeOf(value);
    if (T == AnyDistance) return if (value.calculation) |calculation| calculation.countParts() else 0;
    var parts: usize = 0;
    switch (@typeInfo(T)) {
        .optional => return if (value) |held| partsIn(held) else 0,
        .@"struct" => |info| inline for (info.field_names) |name| {
            parts += partsIn(@field(value, name));
        },
        .@"union" => switch (value) {
            inline else => |held| return partsIn(held),
        },
        .array, .pointer => for (value) |held| {
            parts += partsIn(held);
        },
        else => {},
    }
    return parts;
}

/// A radius of a circle or an ellipse, as css-shapes-1
/// §typedef-shape-radius gives one.
pub const Radius = RadiusOf(Distance);

pub fn RadiusOf(comptime Length: type) type {
    return union(enum) {
        const Self = @This();

        closest_side,
        farthest_side,
        closest_corner,
        farthest_corner,
        length: Length,

        /// The radius of a circle whose center is at `center` of a box of
        /// `size`.
        pub fn ofCircle(radius: Self, center: geometry.Point, size: geometry.Size) f32 {
            return switch (radius) {
                .closest_side => @min(near(center.x, size.w), near(center.y, size.h)),
                .farthest_side => @max(far(center.x, size.w), far(center.y, size.h)),
                .length => |length| length.resolve(diagonalOf(size)),
                .closest_corner, .farthest_corner => radius.toCorner(center, size),
            };
        }

        /// The radius across, or down when `is_down`, of an ellipse whose center
        /// is at `center` of a box of `size`.
        pub fn ofEllipse(radius: Self, is_down: bool, center: geometry.Point, size: geometry.Size) f32 {
            const at = if (is_down) center.y else center.x;
            const length = if (is_down) size.h else size.w;
            return switch (radius) {
                .closest_side => near(at, length),
                .farthest_side => far(at, length),
                .length => |given| given.resolve(length),
                .closest_corner, .farthest_corner => radius.toCorner(center, size),
            };
        }

        fn toCorner(radius: Self, center: geometry.Point, size: geometry.Size) f32 {
            if (radius == .closest_corner) return std.math.hypot(near(center.x, size.w), near(center.y, size.h));
            return std.math.hypot(far(center.x, size.w), far(center.y, size.h));
        }

        fn near(at: f32, length: f32) f32 {
            return @min(@abs(at), @abs(length - at));
        }

        fn far(at: f32, length: f32) f32 {
            return @max(@abs(at), @abs(length - at));
        }
    };
}

/// What a share of a length that belongs to neither axis of a box of `size`
/// is of: its diagonal over the square root of two (css-shapes-1
/// §funcdef-basic-shape-circle).
pub fn diagonalOf(size: geometry.Size) f32 {
    return @sqrt(size.w * size.w + size.h * size.h) / std.math.sqrt2;
}

/// A box of an element, as css-box-4 §typedef-shape-box and css-borders-4
/// name them.
pub const Box = enum { border_box, padding_box, content_box, margin_box, half_border_box };

/// Everything of an element that says where its boxes are.
pub const Boxes = struct {
    /// The border box.
    border: Rect,
    /// The widths of the border.
    widths: geometry.Edges = .{},
    /// The border and the padding.
    insets: geometry.Edges = .{},
    margin: geometry.Edges = .{},
    radius: geometry.Corners = .{},
    /// What its corners are past `radius`.
    contour: paint.Contour = .{},

    pub fn rectOf(boxes: Boxes, box: Box) Rect {
        const by = boxes.insetsOf(box);
        return .{
            .x = boxes.border.x + by.left,
            .y = boxes.border.y + by.top,
            .w = @max(boxes.border.w - by.left - by.right, 0),
            .h = @max(boxes.border.h - by.top - by.bottom, 0),
        };
    }

    /// The edge of `box` with the corners that the element gives it.
    pub fn figureOf(boxes: Boxes, box: Box) Figure {
        return .ofCorners(.init(boxes.border, boxes.contour, boxes.radius), boxes.insetsOf(box));
    }

    fn insetsOf(boxes: Boxes, box: Box) geometry.Edges {
        const w = boxes.widths;
        const m = boxes.margin;
        return switch (box) {
            .border_box => .{},
            .padding_box => w,
            .content_box => boxes.insets,
            .margin_box => .{ .top = -m.top, .right = -m.right, .bottom = -m.bottom, .left = -m.left },
            .half_border_box => .{ .top = w.top / 2, .right = w.right / 2, .bottom = w.bottom / 2, .left = w.left / 2 },
        };
    }
};

/// What cuts an element and everything it paints, as `clip-path` of
/// css-masking-1.
pub const ClipPath = struct {
    /// Null for the edge of the box itself, with its corners.
    shape: ?Shape = null,
    /// The box the shape is measured in.
    box: Box = .border_box,
    /// Whether `clip` gave it, which cuts an element and makes no stacking
    /// context of it (css-masking-1 §clip-property).
    is_clip: bool = false,
    /// Which of the edges that `clip` gave, from the top one around, are
    /// `auto`, which moves to no length.
    autos: [4]bool = @splat(false),

    /// `clip` with the lists of its shape copied into `arena`.
    pub fn dupe(clip: *const ClipPath, arena: Allocator) Allocator.Error!ClipPath {
        var copy = clip.*;
        if (clip.shape) |shape| copy.shape = try shape.dupe(arena);
        return copy;
    }

    pub fn eql(a: *const ClipPath, b: *const ClipPath) bool {
        if (a.box != b.box or a.is_clip != b.is_clip or !std.mem.eql(bool, &a.autos, &b.autos)) return false;
        const shape = a.shape orelse return b.shape == null;
        return shape.eql(b.shape orelse return false);
    }

    /// Whether a motion between `a` and `b` goes through clip paths of
    /// their kind.
    pub fn isMovable(a: *const ClipPath, b: *const ClipPath) bool {
        const from = a.shape orelse return false;
        const to = b.shape orelse return false;
        return a.box == b.box and a.is_clip == b.is_clip and std.mem.eql(bool, &a.autos, &b.autos) and from.isMovable(to);
    }

    /// Where it cuts an element of `boxes`.
    pub fn figureIn(clip: *const ClipPath, boxes: Boxes) Figure {
        const shape = clip.shape orelse return boxes.figureOf(clip.box);
        return .of(shape, boxes.rectOf(clip.box));
    }
};

test {
    _ = @import("deep.zig");
    _ = @import("figure.zig");
}

test "a shape's radius reaches a side or a corner of its box, in a circle and in an ellipse (css-shapes-1 §typedef-shape-radius)" {
    const size: geometry.Size = .{ .w = 300, .h = 400 };
    const center: geometry.Point = .{ .x = 60, .y = 80 };
    const cases = [_]struct { Radius, f32, f32, f32 }{
        .{ .closest_side, 60, 60, 80 },
        .{ .farthest_side, 320, 240, 320 },
        .{ .closest_corner, 100, 100, 100 },
        .{ .farthest_corner, 400, 400, 400 },
        .{ .{ .length = .pixels(7) }, 7, 7, 7 },
    };
    for (cases) |case| {
        const radius, const circle, const across, const down = case;
        try std.testing.expectEqual(circle, radius.ofCircle(center, size));
        try std.testing.expectEqual(across, radius.ofEllipse(false, center, size));
        try std.testing.expectEqual(down, radius.ofEllipse(true, center, size));
    }
    try std.testing.expectApproxEqAbs(25 * @sqrt(2.0), (Radius{ .length = .share(0.1) }).ofCircle(center, size), 0.001);
}

test "two insets longer than the box together shrink in proportion (css-shapes-1 §funcdef-basic-shape-inset)" {
    const inset: Shape.Inset = .{ .top = .share(0.75), .bottom = .share(0.5), .left = .pixels(10) };
    const left = inset.within(.{ .x = 5, .y = 20, .w = 100, .h = 200 });
    try std.testing.expectEqual(Rect{ .x = 15, .y = 20 + 120, .w = 90, .h = 0 }, left);
}

fn mixed(a: Shape, b: Shape, t: f32, lists: *Shape.Lists) Shape {
    return .sum(&.{ .{ .shape = a, .weight = 1 - t }, .{ .shape = b, .weight = t } }, lists);
}

test "two shapes of a kind move into each other number by number, and others do not (css-shapes-1 §basic-shape-interpolation)" {
    const gpa = std.testing.allocator;
    var lists: Shape.Lists = .{};
    defer lists.deinit(gpa);
    const small: Shape = .{ .circle = .{ .radius = .{ .length = .pixels(10) } } };
    const large: Shape = .{ .circle = .{ .radius = .{ .length = .share(1) }, .center = .top_left } };
    try std.testing.expect(small.isMovable(large) and !small.isMovable(.{ .circle = .{} }) and !small.isMovable(.{ .inset = .{} }));
    const half = mixed(small, large, 0.5, &lists).circle;
    try std.testing.expectEqual(Distance{ .px = 5, .percent = 0.5 }, half.radius.length);
    try std.testing.expectEqual(Position{ .x = .share(0.25), .y = .share(0.25) }, half.center.?);

    const line = [_]Position{ .top_left, .{ .x = .pixels(8), .y = .{} } };
    const lower = [_]Position{ .top_left, .{ .x = .pixels(8), .y = .pixels(4) } };
    const from: Shape = .{ .polygon = .{ .points = &line } };
    try std.testing.expect(!from.isMovable(.{ .polygon = .{ .points = &lower, .rule = .even_odd } }) and !from.isMovable(.{ .polygon = .{ .points = lower[0..1] } }));
    try lists.ensureRoom(gpa, from);
    const quarter = mixed(from, .{ .polygon = .{ .points = &lower } }, 0.25, &lists);
    try std.testing.expectEqual(Position{ .x = .pixels(8), .y = .pixels(1) }, quarter.polygon.points[1]);

    const arc: Shape.Command.Arc = .{ .to = .top_left, .radii = .{ .x = .pixels(4), .y = .pixels(4) } };
    var turned = arc;
    turned.degrees = 90;
    turned.is_clockwise = true;
    const a: Shape = .{ .path = .{ .commands = &.{ .{ .move = .top_left }, .{ .arc = arc } } } };
    const b: Shape = .{ .path = .{ .commands = &.{ .{ .move = .top_left }, .{ .arc = turned } } } };
    try std.testing.expect(a.isMovable(b) and !a.isMovable(.{ .path = .{ .commands = &.{ .{ .move = .top_left }, .close } } }));
    try std.testing.expect(!a.eql(b) and a.eql(try lists.hold(gpa, a)));
    const moved = mixed(a, b, 0.5, &lists).path.commands[1].arc;
    try std.testing.expect(moved.degrees == 45 and moved.is_clockwise and !moved.is_large);

    // Path data takes a radius below zero without its sign, and shape() has none.
    var wide = arc;
    wide.radii = .{ .x = .pixels(10), .y = .pixels(6) };
    for ([_]bool{ true, false }, [_]f32{ 2, 0 }) |is_data, expected| {
        const forms: Forms = .{ .is_data = is_data };
        const small_arc: Shape = .{ .path = .{ .commands = &.{ .{ .move = .top_left }, .{ .arc = arc } }, .forms = forms } };
        const wide_arc: Shape = .{ .path = .{ .commands = &.{ .{ .move = .top_left }, .{ .arc = wide } }, .forms = forms } };
        try std.testing.expectEqual(paint.Contour.Radius{ .x = .pixels(expected), .y = .pixels(2) }, mixed(small_arc, wide_arc, -1, &lists).path.commands[1].arc.radii);
    }
}
