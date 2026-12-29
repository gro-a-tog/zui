//! Tests of how a `clip-path` and a `shape-outside` move between shapes, and of
//! what a keyframe's shape does with the one under it.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const examples = @import("examples.zig");
const shapeOf = @import("float_shape_examples.zig").shapeOf;
const Dial = @import("font_size_examples.zig").Dial;
const Shape = style.shape.Shape;

/// A property and what the element gives it, its values at both ends of the
/// keyframes with how each goes with the element's, and what a browser shows at
/// each of `eases`.
const Case = struct { []const u8, []const u8, []const u8, []const u8, []const u8, [eases.len][]const u8 };

/// The height of an easing's two points, which give an animation half way
/// three quarters of it and an eighth.
const eases = [_]f32{ -0.3, 0.3, 1.5 };

const page_sheet =
    \\@keyframes move {{ from {{ {s}: {s}; animation-composition: {s} }} to {{ {s}: {s}; animation-composition: {s} }} }}
    \\.card {{ float: left; width: 300px; height: 200px; {s}: {s}; animation: move 1s cubic-bezier(0, {d}, 1, {d}) -0.5s paused }}
;

const cases = [_]Case{
    .{ "clip-path", "circle(1px)", "none", "inset(20px)", "replace", .{ "none", "none", "inset(20px)" } },
    .{ "clip-path", "circle(1px)", "inset(20px)", "none", "replace", .{ "inset(20px)", "inset(20px)", "none" } },
    .{ "clip-path", "circle(1px)", "none", "xywh(10px 10px 100px 100px)", "replace", .{ "none", "none", "inset(10px calc(100% - 110px) calc(100% - 110px) 10px)" } },
    .{ "clip-path", "none", "inset(10px)", "inset(20px)", "add", .{ "inset(9px)", "inset(13.5px)", "inset(22.5px)" } },
    .{ "clip-path", "circle(1px)", "inset(0px)", "rect(10px 100px 100px 10px)", "replace", .{ "inset(-1px calc(-10% + 10px) calc(-10% + 10px) -1px)", "inset(3.5px calc(35% - 35px) calc(35% - 35px) 3.5px)", "inset(12.5px calc(125% - 125px) calc(125% - 125px) 12.5px)" } },
    .{ "clip-path", "circle(1px)", "inset(1px round 40px)", "inset(1px round 1px)", "replace", .{ "inset(1px round 43.900002px)", "inset(1px round 26.35px)", "inset(1px)" } },
    .{ "clip-path", "circle(1px)", "ellipse(1px 20px at 25px 75px)", "ellipse(50px 100px at 50px 50px)", "replace", .{ "ellipse(0px 12px at 22.5px 77.5px)", "ellipse(18.15px 48px at 33.75px 66.25px)", "ellipse(62.25px 120px at 56.25px 43.75px)" } },
    .{ "clip-path", "circle(1px)", "circle(20px at 25px 75px)", "circle(10% at 50px 50px)", "replace", .{ "circle(calc(-1% + 22px) at 22.5px 77.5px)", "circle(calc(3.5% + 13px) at 33.75px 66.25px)", "circle(calc(12.5% - 5px) at 56.25px 43.75px)" } },
    .{ "clip-path", "circle(1px)", "path('M 10 10 L 20 20')", "path('M 10 10 H 20')", "replace", .{ "path('M 10 10 L 20 20')", "path('M 10 10 L 20 20')", "path('M 10 10 H 20')" } },
    .{ "clip-path", "circle(1px)", "path('M 10 10 L 20 20')", "path('M 10 10 l 30 30')", "replace", .{ "path('M 10 10 L 18 18')", "path('M 10 10 L 27 27')", "path('M 10 10 l 35 35')" } },
    .{ "clip-path", "circle(1px)", "path('M 10 10 Q 20 20 30 0')", "path('M 10 10 T 30 0')", "replace", .{ "path('M 10 10 Q 20 20 30 0')", "path('M 10 10 Q 20 20 30 0')", "path('M 10 10 T 30 0')" } },
    .{ "clip-path", "circle(1px)", "path('M 0 0 A 10 20 0 0 0 40 40')", "path('M 0 0 A 20 20 0 1 1 80 80')", "replace", .{ "path('M 0 0 A 9 20 0 0 0 36 36')", "path('M 0 0 A 13.5 20 0 1 1 54 54')", "path('M 0 0 A 22.5 20 0 1 1 90 90')" } },
    .{ "clip-path", "circle(1px)", "path('M 0 0 A 20 20 0 1 1 80 80')", "path('M 0 0 A 10 20 0 0 0 40 40')", "replace", .{ "path('M 0 0 A 21 20 0 1 1 84 84')", "path('M 0 0 A 16.5 20 0 1 1 66 66')", "path('M 0 0 A 7.5 20 0 0 0 30 30')" } },
    .{ "clip-path", "circle(1px)", "path('M 10 10 h 5')", "shape(from 10px 10px, hline to 5px)", "replace", .{ "path('M 10 10 h 5')", "path('M 10 10 h 5')", "shape(from 10px 10px, hline to 5px)" } },
    .{ "clip-path", "circle(1px)", "path('M 10 10 h 5')", "shape(from 10px 10px, hline by 15px)", "replace", .{ "shape(from 10px 10px, hline by 4px)", "shape(from 10px 10px, hline by 8.5px)", "shape(from 10px 10px, hline by 17.5px)" } },
    .{ "clip-path", "circle(1px)", "shape(from 5px 5px, line to 10px 10px)", "shape(from 5px 5px, line by 10px 10px)", "replace", .{ "shape(from 5px 5px, line to 10px 10px)", "shape(from 5px 5px, line to 10px 10px)", "shape(from 5px 5px, line by 10px 10px)" } },
    .{ "clip-path", "circle(1px)", "shape(from 5px 5px, move to 9px 9px, line to 10px 10px)", "shape(from 5px 5px, move to 1px 9px, line to 20px 30px)", "replace", .{ "shape(from 5px 5px, move to 9.8px 9px, line to 9px 8px)", "shape(from 5px 5px, move to 6.2px 9px, line to 13.5px 17px)", "shape(from 5px 5px, move to -1px 9px, line to 22.5px 35px)" } },
    .{ "clip-path", "circle(1px)", "shape(from top left, curve to 100% 50% with 20px 30px from start / 40px 50px)", "shape(from top left, curve to 100% 50% with 20px 30px / 40px 150px)", "replace", .{ "shape(from 0% 0%, curve to 100% 50% with 20px 30px from start / 40px 50px)", "shape(from 0% 0%, curve to 100% 50% with 20px 30px from start / 40px 50px)", "shape(from 0% 0%, curve to 100% 50% with 20px 30px / 40px 150px)" } },
    .{ "clip-path", "circle(1px)", "shape(from top left, curve to 100% 50% with 20px 30px from origin / 40px 50px)", "shape(from top left, curve to 100% 50% with 20px 30px / 40px 150px from origin)", "replace", .{ "shape(from 0% 0%, curve to 100% 50% with 20px 30px / 40px 40px)", "shape(from 0% 0%, curve to 100% 50% with 20px 30px / 40px 85px)", "shape(from 0% 0%, curve to 100% 50% with 20px 30px / 40px 175px)" } },
    .{ "clip-path", "circle(1px)", "shape(from top left, smooth by 100% 50% with 20px 50px from start)", "shape(from top left, smooth by 100% 50% with 20px 150px)", "replace", .{ "shape(from 0% 0%, smooth by 100% 50% with 20px 40px)", "shape(from 0% 0%, smooth by 100% 50% with 20px 85px)", "shape(from 0% 0%, smooth by 100% 50% with 20px 175px)" } },
    .{ "clip-path", "circle(1px)", "shape(from top left, smooth by 100% 50% with 20px 50px from end)", "shape(from top left, smooth by 100% 50% with 20px 150px)", "replace", .{ "shape(from 0% 0%, smooth by 100% 50% with 20px 50px from end)", "shape(from 0% 0%, smooth by 100% 50% with 20px 50px from end)", "shape(from 0% 0%, smooth by 100% 50% with 20px 150px)" } },
    .{ "clip-path", "circle(100px at 20px 20%)", "circle(50px at 50px 50%)", "circle(50% at 150px 150%)", "add replace", .{ "circle(calc(-5% + 165px) at 62px 62%)", "circle(calc(17.5% + 97.5px) at 98px 98%)", "circle(calc(62.5% - 37.5px) at 170px 170%)" } },
    .{ "clip-path", "circle(farthest-side at 10px 10px)", "circle(10px at 10px 10px)", "circle(20px at 10px 10px)", "add", .{ "circle(9px at 10px 10px)", "circle(13.5px at 10px 10px)", "circle(22.5px at 10px 10px)" } },
    .{ "clip-path", "ellipse(10px 20px at 30px 40px)", "ellipse(40px 30px at 20px 10px)", "ellipse(140px 130px at 120px 110px)", "add", .{ "ellipse(40px 40px at 40px 40px)", "ellipse(85px 85px at 85px 85px)", "ellipse(175px 175px at 175px 175px)" } },
    .{ "clip-path", "ellipse(10px 20px at 30px 40px)", "ellipse(40px 30px at 20px 10px)", "ellipse(40px 30px at 20px 10px)", "replace accumulate", .{ "ellipse(39px 28px at 17px 6px)", "ellipse(43.5px 37px at 30.5px 24px)", "ellipse(52.5px 55px at 57.5px 60px)" } },
    .{ "clip-path", "inset(1px 2px round 100px 200px)", "inset(1px 2px round 100px 200px)", "inset(101px 102px 101px 102px)", "add", .{ "inset(-8px -6px round 210px 420px)", "inset(37px 39px round 165px 330px)", "inset(127px 129px round 75px 150px)" } },
    .{ "clip-path", "inset(1px 2px)", "inset(1px 2px round 10px)", "inset(101px 102px 101px 102px)", "add", .{ "inset(-8px -6px round 11px)", "inset(37px 39px round 6.5px)", "inset(127px 129px)" } },
    .{ "clip-path", "inset(10px) content-box", "inset(10px)", "inset(20px)", "add", .{ "inset(9px)", "inset(13.5px)", "inset(22.5px)" } },
    .{ "clip-path", "polygon(10px 20%, 30px 40%)", "polygon(10px 20%, 30px 40%)", "polygon(110px 120%, 130px 140%)", "add", .{ "polygon(10px 30%, 50px 70%)", "polygon(55px 75%, 95px 115%)", "polygon(145px 165%, 185px 205%)" } },
    .{ "clip-path", "polygon(10px 20px, 30px 40px)", "polygon(10px 20px, 30px 40px)", "polygon(30px 40px)", "add", .{ "polygon(20px 40px, 60px 80px)", "polygon(20px 40px, 60px 80px)", "polygon(30px 40px)" } },
    .{ "clip-path", "polygon(10px 20px, 30px 40px)", "polygon(1px 2px)", "polygon(10px 20px, 30px 40px)", "add", .{ "polygon(1px 2px)", "polygon(1px 2px)", "polygon(20px 40px, 60px 80px)" } },
    .{ "clip-path", "polygon(min(50%, 40px) 0px, 30px 40px)", "polygon(10px 20px, 30px 40px)", "polygon(20px 60px, 30px 40px)", "add", .{ "polygon(calc((1.1 * (10px + min(50%, 40px))) + (-0.1 * (20px + min(50%, 40px)))) 16px, 60px 80px)", "polygon(calc((0.65 * (10px + min(50%, 40px))) + (0.35 * (20px + min(50%, 40px)))) 34px, 60px 80px)", "polygon(calc((-0.25 * (10px + min(50%, 40px))) + (1.25 * (20px + min(50%, 40px)))) 70px, 60px 80px)" } },
    .{ "shape-outside", "circle(100px at 20px 20%)", "circle(50px at 50px 50%)", "circle(50% at 150px 150%)", "add replace", .{ "circle(calc(-5% + 165px) at 62px 62%)", "circle(calc(17.5% + 97.5px) at 98px 98%)", "circle(calc(62.5% - 37.5px) at 170px 170%)" } },
    .{ "shape-outside", "ellipse(10px 20px at 30px 40px)", "ellipse(40px 30px at 20px 10px)", "ellipse(140px 130px at 120px 110px)", "add", .{ "ellipse(40px 40px at 40px 40px)", "ellipse(85px 85px at 85px 85px)", "ellipse(175px 175px at 175px 175px)" } },
    .{ "shape-outside", "inset(20px)", "inset(20px)", "inset(40%)", "accumulate", .{ "inset(calc(-4% + 42px))", "inset(calc(14% + 33px))", "inset(calc(50% + 15px))" } },
    .{ "shape-outside", "polygon(10px 20px, 30px 40px)", "polygon(10px 20px, 30px 40px)", "polygon(30px 40px)", "add", .{ "polygon(20px 40px, 60px 80px)", "polygon(20px 40px, 60px 80px)", "polygon(30px 40px)" } },
};

/// What `property` of the card of `dial` shows, or null for `none`.
fn shownIn(dial: *const Dial, property: []const u8) ?Shape {
    if (std.mem.eql(u8, property, "shape-outside")) return (shapeOf(&dial.window, "card") orelse return null).outside.shape.shape;
    const tape = &dial.window.core.views.items(.tape)[0];
    const decor = tape.decorOf(examples.find(&dial.window, .named("card"))) orelse return null;
    return (tape.decors.items[decor].effect.clip_path orelse return null).shape;
}

/// Checks that each number of `actual` is that of `expected`, but for what an
/// easing leaves out. The form of a command that both have is the browser's to
/// name.
fn expectNear(expected: anytype, actual: @TypeOf(expected)) !void {
    const T = @TypeOf(expected);
    if (T == style.shape.Forms) return;
    if (T == style.paint.AnyDistance) {
        for ([_]f32{ 100, 260 }) |basis| try testing.expectApproxEqAbs(expected.resolve(basis), actual.resolve(basis), 0.02);
        return;
    }
    switch (@typeInfo(T)) {
        .float => try testing.expectApproxEqAbs(expected, actual, 0.02),
        .@"struct" => |info| inline for (info.field_names) |name| try expectNear(@field(expected, name), @field(actual, name)),
        .@"union" => {
            try testing.expectEqual(std.meta.activeTag(expected), std.meta.activeTag(actual));
            switch (expected) {
                inline else => |value, tag| try expectNear(value, @field(actual, @tagName(tag))),
            }
        },
        .optional => {
            try testing.expectEqual(expected == null, actual == null);
            if (expected) |value| try expectNear(value, actual.?);
        },
        .array => for (expected, actual) |one, other| try expectNear(one, other),
        .pointer => |pointer| if (pointer.size == .one) try expectNear(expected.*, actual.*) else {
            try testing.expectEqual(expected.len, actual.len);
            for (expected, actual) |one, other| try expectNear(one, other);
        },
        else => try testing.expectEqual(expected, actual),
    }
}

test "a keyframe's shape moves to one of its kind and form, jumps to any other and adds to the one under it, as WebKitGTK shows it (css-shapes-2 §interpolating-shape)" {
    for (&cases) |*case| for (eases, case[5]) |ease, shows| {
        const property, const own, const from, const to, const compositions, _ = case.*;
        errdefer std.debug.print("{s}: {s} to {s} at {d} over {s}\n", .{ property, from, to, ease, own });
        var words = std.mem.tokenizeScalar(u8, compositions, ' ');
        const first = words.next().?;
        var buffer: [1024]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, page_sheet, .{ property, from, first, property, to, words.next() orelse first, property, own, ease, ease }));
        defer dial.window.deinit();
        var still: Dial = .{};
        try still.init(try std.mem.print(&buffer, ".card {{ float: left; width: 300px; height: 200px; {s}: {s} }}", .{ property, shows }));
        defer still.window.deinit();
        errdefer std.debug.print("shown {any}\n", .{shownIn(&dial, property)});
        try testing.expectEqual(std.mem.eql(u8, shows, "none"), shownIn(&still, property) == null);
        try expectNear(shownIn(&still, property), shownIn(&dial, property));
    };
}

test "a keyframe's margin and threshold of a shape add to those under them, as WebKitGTK shows it (web-animations-1 §the-effect-value-of-a-keyframe-animation-effect)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes move { from { shape-margin: 20px; shape-image-threshold: 0.2 } to { shape-margin: 40px; shape-image-threshold: 0.4 } }
        \\.card { float: left; shape-outside: linear-gradient(red, transparent); shape-margin: 10px; shape-image-threshold: 0.1; animation: move 1s linear -0.35s paused; animation-composition: add }
    );
    defer dial.window.deinit();
    const shape = shapeOf(&dial.window, "card").?;
    try testing.expectApproxEqAbs(37, shape.margin.distance.px, 0.01);
    try testing.expectApproxEqAbs(0.37, shape.threshold, 0.001);
}

test "an animation of a shape starts from and adds to what those before it show (web-animations-1 §the-effect-stack)" {
    for ([_][]const u8{ "clip-path", "shape-outside" }) |property| for ([_]struct { []const u8, []const u8, f32 }{
        .{ "to { *: circle(50px) }", "replace", 40 },
        .{ "from, to { *: circle(5px) }", "add", 35 },
        .{ "from, to { *: circle(5px) }", "replace", 5 },
    }) |case| {
        const frames, const composition, const radius = case;
        errdefer std.debug.print("{s}: {s} {s}\n", .{ property, frames, composition });
        var values: [128]u8 = undefined;
        const moved = values[0..std.mem.replacementSize(u8, frames, "*", property)];
        _ = std.mem.replace(u8, frames, "*", property, moved);
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes under {{ from, to {{ {s}: circle(30px) }} }}
            \\@keyframes over {{ {s} }}
            \\.card {{ float: left; {s}: circle(10px); animation: under 1s linear -0.5s paused, over 1s linear -0.5s paused; animation-composition: replace, {s} }}
        , .{ property, moved, property, composition }));
        defer dial.window.deinit();
        try testing.expectApproxEqAbs(radius, shownIn(&dial, property).?.circle.radius.length.px, 0.01);
    };
}

// WebKitGTK lets a path replace the one under it, so the table has none.
test "a keyframe's path adds to one of the same commands under it (css-shapes-1 §interpolating-shape)" {
    for ([_]struct { []const u8, f32 }{ .{ "path('M 10 0 L 20 20')", 20 }, .{ "path('M 10 0 H 20')", 10 }, .{ "shape(from 10px 0, line to 9px 9px)", 20 } }) |case| {
        const own, const x = case;
        errdefer std.debug.print("{s}\n", .{own});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes move {{ from, to {{ clip-path: path('M 10 0 L 9 9') }} }}
            \\.card {{ clip-path: {s}; animation: move 1s linear -0.5s paused; animation-composition: add }}
        , .{own}));
        defer dial.window.deinit();
        try testing.expectApproxEqAbs(x, shownIn(&dial, "clip-path").?.path.commands[0].move.x.px, 0.01);
    }
}
