//! Reads SVG path data, as `path()` holds it (SVG 2 §9.3), into the
//! commands of a shape.

const std = @import("std");
const svg2tvg = @import("svg2tvg");
const style = @import("../style.zig");
const Allocator = std.mem.Allocator;
const Shape = style.Shape;
const Command = Shape.Command;
const Position = style.paint.Position;

/// The path of `data` with its commands allocated with `arena`, or null for data
/// that is no path or an empty one (css-shapes-1 §funcdef-basic-shape-path).
pub fn read(arena: Allocator, data: []const u8) Allocator.Error!?Shape.Path {
    // The reader takes no data without a command first.
    const first = std.mem.trimStart(u8, data, " \t\n\r\x0c");
    if (first.len == 0 or std.ascii.toLower(first[0]) != 'm') return null;
    const steps = svg2tvg.svg_ut.parse_path_data(arena, first) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
    var most: usize = 0;
    for (steps) |step| most += @max(step.values.len, 1);
    var pen: Pen = .{ .commands = try .initCapacity(arena, most) };
    for (steps) |step| if (!add(&pen, step.node_type, step.rel, step.values)) return null;
    return .{ .commands = pen.commands.items, .forms = pen.forms(true) };
}

const Pen = PenOf(Shape);

/// Puts down the commands of `Kind`, `Shape` or `Shape.Calculated`, with every
/// point measured from the corner of the box, in a list that has room for them.
pub fn PenOf(comptime Kind: type) type {
    return struct {
        const Self = @This();

        commands: std.ArrayList(Kind.Command),
        at: Kind.Place = .top_left,
        start: Kind.Place = .top_left,
        names: std.hash.Fnv1a_32 = .init(),
        origins: std.hash.Fnv1a_32 = .init(),

        /// Notes how the next command is written, by which name and from where
        /// it counts its end, after `noteOrigin` for its control points.
        pub fn note(pen: *Self, name: Name, origin: Origin) void {
            pen.names.update(&.{@backingInt(name)});
            pen.noteOrigin(origin);
        }

        /// How the commands so far are written, in SVG's path data or not.
        pub fn forms(pen: *Self, is_data: bool) style.shape.Forms {
            return .{ .names = pen.names.final(), .origins = pen.origins.final(), .is_data = is_data };
        }

        /// Notes from where a control point of the command counts.
        pub fn noteOrigin(pen: *Self, origin: Origin) void {
            pen.origins.update(&.{@backingInt(origin)});
        }

        pub fn move(pen: *Self, to: Kind.Place) void {
            pen.commands.appendAssumeCapacity(.{ .move = to });
            pen.at = to;
            pen.start = to;
        }

        pub fn line(pen: *Self, to: Kind.Place) void {
            pen.commands.appendAssumeCapacity(.{ .line = to });
            pen.at = to;
        }

        pub fn quad(pen: *Self, control: Kind.Place, to: Kind.Place) void {
            pen.commands.appendAssumeCapacity(.{ .quad = .{ control, to } });
            pen.at = to;
        }

        pub fn cubic(pen: *Self, first: Kind.Place, second: Kind.Place, to: Kind.Place) void {
            pen.commands.appendAssumeCapacity(.{ .cubic = .{ first, second, to } });
            pen.at = to;
        }

        pub fn arc(pen: *Self, drawn: Kind.Command.Arc) void {
            pen.commands.appendAssumeCapacity(.{ .arc = drawn });
            pen.at = drawn.to;
        }

        pub fn close(pen: *Self) void {
            pen.commands.appendAssumeCapacity(.close);
            pen.at = pen.start;
        }

        /// The control point that a smooth curve of `kind` mirrors about the pen
        /// for its first: the last one of the curve before it, of the same kind,
        /// or null.
        pub fn lastControl(pen: *const Self, comptime kind: Bend) ?Kind.Place {
            const before = pen.commands.getLastOrNull() orelse return null;
            return switch (kind) {
                .quad => if (before == .quad) before.quad[0] else null,
                .cubic => if (before == .cubic) before.cubic[1] else null,
            };
        }
    };
}

pub const Bend = enum { quad, cubic };

/// The commands of a path as SVG and `shape()` tell them apart.
pub const Name = enum(u8) { move, line, hline, vline, quad, smooth_quad, cubic, smooth_cubic, arc, close };

/// What a point of a command counts from: the corner of the box, or an end of
/// the command.
pub const Origin = enum(u8) { origin, start, end };

fn add(pen: *Pen, kind: svg2tvg.svg_ut.NodeType, is_relative: bool, values: []const f32) bool {
    const width: usize = switch (kind) {
        .move_to, .line_to, .smooth_quadratic_bezier_curve_to => 2,
        .horizontal_line_to, .vertical_line_to => 1,
        .smooth_curve_to, .quadratic_bezier_curve_to => 4,
        .curve_to => 6,
        .elliptical_arc => 7,
        .close_path => {
            if (values.len != 0) return false;
            pen.note(.close, .origin);
            pen.close();
            return true;
        },
    };
    if (values.len == 0 or values.len % width != 0) return false;
    var windows = std.mem.window(f32, values, width, width);
    var is_first = true;
    while (windows.next()) |v| : (is_first = false) {
        const from: Position = if (is_relative) pen.at else .top_left;
        const to = if (width == 1) pen.at else moved(from, v[width - 2 ..][0..2].*);
        const origin: Origin = if (is_relative) .start else .origin;
        const controls: usize = switch (kind) {
            .quadratic_bezier_curve_to, .smooth_curve_to => 1,
            .curve_to => 2,
            else => 0,
        };
        for (0..controls) |_| pen.noteOrigin(origin);
        pen.note(switch (kind) {
            .move_to => if (is_first) .move else .line,
            .line_to => .line,
            .horizontal_line_to => .hline,
            .vertical_line_to => .vline,
            .quadratic_bezier_curve_to => .quad,
            .smooth_quadratic_bezier_curve_to => .smooth_quad,
            .curve_to => .cubic,
            .smooth_curve_to => .smooth_cubic,
            .elliptical_arc => .arc,
            .close_path => unreachable,
        }, if (pen.commands.items.len == 0) .origin else origin);
        switch (kind) {
            // A pair after the first of a move is a line.
            .move_to => if (is_first) pen.move(to) else pen.line(to),
            .line_to => pen.line(to),
            .horizontal_line_to => pen.line(.{ .x = .pixels(from.x.px + v[0]), .y = pen.at.y }),
            .vertical_line_to => pen.line(.{ .x = pen.at.x, .y = .pixels(from.y.px + v[0]) }),
            .quadratic_bezier_curve_to => pen.quad(moved(from, v[0..2].*), to),
            .smooth_quadratic_bezier_curve_to => pen.quad(reflected(pen, .quad), to),
            .curve_to => pen.cubic(moved(from, v[0..2].*), moved(from, v[2..4].*), to),
            .smooth_curve_to => pen.cubic(reflected(pen, .cubic), moved(from, v[0..2].*), to),
            .elliptical_arc => {
                for (v[3..5]) |flag| if (flag != 0 and flag != 1) return false;
                pen.arc(.{
                    .to = to,
                    .radii = .{ .x = .pixels(v[0]), .y = .pixels(v[1]) },
                    .degrees = v[2],
                    .is_large = v[3] == 1,
                    .is_clockwise = v[4] == 1,
                });
            },
            .close_path => unreachable,
        }
    }
    return true;
}

fn moved(from: Position, by: [2]f32) Position {
    return .{ .x = .pixels(from.x.px + by[0]), .y = .pixels(from.y.px + by[1]) };
}

/// The first control point of a smooth curve: `lastControl` mirrored about the
/// pen, or else the pen (SVG 2 §9.3.6 and §9.3.7).
fn reflected(pen: *const Pen, comptime kind: Bend) Position {
    const control = pen.lastControl(kind) orelse return pen.at;
    return .{ .x = .pixels(2 * pen.at.x.px - control.x.px), .y = .pixels(2 * pen.at.y.px - control.y.px) };
}

const testing = std.testing;

fn expectCommands(expected: []const Command, data: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualDeep(expected, (try read(arena.allocator(), data)).?.commands);
}

fn pixels(x: f32, y: f32) Position {
    return .{ .x = .pixels(x), .y = .pixels(y) };
}

test "a relative command computes to the absolute one, so two spellings of a path are one shape (css-shapes-1 §funcdef-basic-shape-path)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const relative: Shape = .{ .path = (try read(gpa, "m50 60 h20")).? };
    try testing.expect(relative.eql(.{ .path = (try read(gpa, "M50 60 H70")).? }));
    try testing.expect(!relative.eql(.{ .path = (try read(gpa, "M50 60 L70 60")).? }));
}

test read {
    try expectCommands(&.{
        .{ .move = pixels(10, 20) },
        .{ .line = pixels(15, 20) },
        .{ .line = pixels(15, 4) },
        .{ .line = pixels(16, 6) },
        .close,
        .{ .line = pixels(11, 21) },
    }, "m10 20 h5 V4 l1,2 z l1 1");
    // More pairs after a move are lines, and a relative one goes on from
    // the last.
    try expectCommands(&.{ .{ .move = pixels(1, 2) }, .{ .line = pixels(4, 6) } }, " m1 2 3 4");
    try expectCommands(&.{
        .{ .move = pixels(0, 0) },
        .{ .cubic = .{ pixels(1, 1), pixels(2, 3), pixels(4, 4) } },
        .{ .cubic = .{ pixels(6, 5), pixels(5, 5), pixels(8, 8) } },
        .{ .quad = .{ pixels(9, 9), pixels(10, 8) } },
        .{ .quad = .{ pixels(11, 7), pixels(12, 8) } },
        .{ .arc = .{ .to = pixels(20, 8), .radii = .{ .x = .pixels(4), .y = .pixels(5) }, .degrees = 30, .is_clockwise = true } },
    }, "M0 0C1 1 2 3 4 4S5 5 8 8Q9 9 10 8T12 8a4 5 30 0 1 8 0");
    // A flag of an arc is one character, and a number needs nothing before
    // it but the end of the last (SVG 2 §9.3.9).
    try expectCommands(&.{
        .{ .move = pixels(1e-40, 0) },
        .{ .arc = .{ .to = pixels(8, 0.5), .radii = .{ .x = .pixels(4), .y = .pixels(5) }, .degrees = 30, .is_clockwise = true } },
        .{ .line = pixels(10, -3) },
    }, "M1e-40 0A4 5 30 018.0.5L1e+1-3");
    for ([_][]const u8{ "", "  ", "10 20", "L1 1", "M1", "M1 2 L3", "M0 0 A1 1 0 2 0 3 3", "M0 0 X", "M1e40 0" }) |bad| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        try testing.expectEqual(null, try read(arena.allocator(), bad));
    }
}
