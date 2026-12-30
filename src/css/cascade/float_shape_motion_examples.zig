//! Tests of the motions of `shape-outside`, `shape-margin` and
//! `shape-image-threshold`.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const examples = @import("examples.zig");
const shapeOf = @import("float_shape_examples.zig").shapeOf;
const Dial = @import("font_size_examples.zig").Dial;
const Distance = style.Distance;
const Shape = style.shape.Shape;

/// The shape that the card of `dial` shows.
fn cardOf(dial: *const Dial) !Shape {
    return (shapeOf(&dial.window, "card") orelse return error.TestExpectedShape).outside.shape.shape orelse error.TestExpectedShape;
}

fn radiusOf(dial: *const Dial) !f32 {
    return (try cardOf(dial)).circle.radius.length.px;
}

fn isMoving(dial: *const Dial) bool {
    return dial.window.core.styles.?.isMovingCustoms();
}

fn at(x: f32, y: f32) style.paint.Position {
    return .{ .x = .pixels(x), .y = .pixels(y) };
}

test "a transition moves each kind of basic shape through shapes of its kind with no body run (css-shapes-1 §basic-shape-interpolation)" {
    for ([_]struct { []const u8, []const u8, Shape }{
        .{ "circle(10px at 0 0)", "circle(30px at 40px 100%)", .{ .circle = .{ .radius = .{ .length = .pixels(15) }, .center = .{ .x = .pixels(10), .y = .share(0.25) } } } },
        .{ "ellipse(10px 20%)", "ellipse(30px 40px)", .{ .ellipse = .{ .x = .{ .length = .pixels(15) }, .y = .{ .length = .{ .px = 10, .percent = 0.15 } } } } },
        .{ "polygon(0 0, 40px 0, 0 40px)", "polygon(0 0, 80px 0, 40px 40px)", .{ .polygon = .{ .points = &.{ at(0, 0), at(50, 0), at(10, 40) } } } },
        .{ "inset(0)", "inset(4px 8px)", .{ .inset = .{ .top = .pixels(1), .right = .pixels(2), .bottom = .pixels(1), .left = .pixels(2) } } },
    }) |case| {
        const from, const to, const shown = case;
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ float: left; shape-outside: {s}; transition: shape-outside 1s linear }}
            \\.on {{ shape-outside: {s} }}
        , .{ from, to }));
        defer dial.window.deinit();
        const start = try cardOf(&dial);
        try dial.turn(true);
        try testing.expect(start.eql(try cardOf(&dial)));
        try dial.step(250);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        errdefer std.debug.print("{s}: {any}\n", .{ to, cardOf(&dial) });
        try testing.expect(shown.eql(try cardOf(&dial)));
        try dial.step(1001);
        try testing.expect(!isMoving(&dial));
        var ended: Dial = .{};
        try ended.init(try std.mem.print(&buffer, ".card {{ float: left; shape-outside: {s} }}", .{to}));
        defer ended.window.deinit();
        try testing.expect((try cardOf(&ended)).eql(try cardOf(&dial)));
    }
}

test "a change of a shape under way turns it back or goes on from where it shows (css-transitions-1 §reversing)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { float: left; shape-outside: circle(10px); transition: all 1s linear }
        \\.on { shape-outside: circle(50px) }
        \\.card:hover { shape-outside: circle(110px) }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try testing.expectApproxEqAbs(30, try radiusOf(&dial), 0.01);
    try dial.turn(false);
    try testing.expectApproxEqAbs(30, try radiusOf(&dial), 0.01);
    try dial.step(750);
    try testing.expectApproxEqAbs(20, try radiusOf(&dial), 0.01);
    try dial.turn(true);
    try dial.step(1000);
    try testing.expectApproxEqAbs(30, try radiusOf(&dial), 0.01);
    const card = examples.rect(&dial.window, .named("card"));
    try dial.window.dispatch(.{ .pointer_move = .{ .x = card.x + 1, .y = card.y + 1 } });
    try dial.window.frame();
    try dial.step(1500);
    try testing.expectApproxEqAbs(70, try radiusOf(&dial), 0.01);
    try dial.step(2001);
    try testing.expectEqual(110, try radiusOf(&dial));
    try testing.expect(!isMoving(&dial));
}

/// Whether the card of `dial` shows a polygon.
fn isPolygon(dial: *const Dial) bool {
    const shown = shapeOf(&dial.window, "card") orelse return false;
    return shown.outside == .shape and shown.outside.shape.shape.? == .polygon;
}

test "shapes of two kinds change half way where the transition allows it, and else at once (css-transitions-2 §transition-behavior-property)" {
    for ([_][]const u8{ "circle(20px)", "none", "linear-gradient(red, blue)", "content-box polygon(0 0, 9px 0)" }) |other| {
        errdefer std.debug.print("{s}\n", .{other});
        const is_other_polygon = std.mem.find(u8, other, "polygon") != null;
        for ([_][]const u8{ "", "allow-discrete" }) |behavior| {
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer,
                \\.card {{ float: left; shape-outside: polygon(0 0, 9px 0, 0 9px); transition: shape-outside 1s linear {s} }}
                \\.on {{ shape-outside: {s} }}
            , .{ behavior, other }));
            defer dial.window.deinit();
            try dial.turn(true);
            if (behavior.len == 0) {
                try testing.expectEqual(is_other_polygon, isPolygon(&dial));
                try testing.expect(!isMoving(&dial));
                continue;
            }
            if (is_other_polygon) continue;
            try dial.step(400);
            try testing.expect(isPolygon(&dial));
            try dial.step(600);
            try testing.expect(!isPolygon(&dial));
            // It ran for 0.6 of its second, so the way back takes as long.
            try dial.turn(false);
            try dial.step(850);
            try testing.expect(!isPolygon(&dial));
            try dial.step(950);
            try testing.expect(isPolygon(&dial) and isMoving(&dial));
            // Back at what it shows, it has nowhere to go.
            try dial.step(1300);
            try dial.turn(true);
            try dial.step(1400);
            try testing.expect(isPolygon(&dial) and isMoving(&dial));
            try dial.turn(false);
            try testing.expect(isPolygon(&dial) and !isMoving(&dial));
        }
    }
}

test "a transition moves the margin of a shape and the threshold of an image" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { float: left; shape-outside: linear-gradient(red, transparent); shape-margin: 10px; shape-image-threshold: 0.2; transition: shape-margin 1s linear, shape-image-threshold 2s linear }
        \\.on { shape-margin: calc(10% + 30px); shape-image-threshold: 1 }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    const shown = shapeOf(&dial.window, "card").?;
    try testing.expectApproxEqAbs(20, shown.margin.distance.px, 0.001);
    try testing.expectApproxEqAbs(0.05, shown.margin.distance.percent, 0.001);
    try testing.expectApproxEqAbs(0.4, shown.threshold, 0.001);
    try dial.step(1500);
    try testing.expectEqual(Distance{ .px = 30, .percent = 0.1 }, shapeOf(&dial.window, "card").?.margin.distance);
    try testing.expectApproxEqAbs(0.8, shapeOf(&dial.window, "card").?.threshold, 0.001);
    try dial.step(2001);
    try testing.expectEqual(1, shapeOf(&dial.window, "card").?.threshold);
    try testing.expect(!isMoving(&dial));
}

test "a margin of a shape is never below zero, however far an easing overshoots (css-values-4 §combining-range)" {
    for ([_][]const u8{
        ".card { transition: shape-margin 1s cubic-bezier(0.5, -2, 0.5, 1) } .on { shape-margin: 20px }",
        "@keyframes grow { to { shape-margin: 20px } } .on { animation: grow 1s cubic-bezier(0.5, -2, 0.5, 1) infinite }",
    }) |motion| {
        errdefer std.debug.print("in {s}\n", .{motion});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ float: left; shape-outside: circle(10px) }} {s}", .{motion}));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(200);
        try testing.expect(isMoving(&dial));
        try testing.expectEqual(Distance{}, shapeOf(&dial.window, "card").?.margin.distance);
        try dial.step(900);
        try testing.expect(shapeOf(&dial.window, "card").?.margin.distance.px > 0);
    }
}

test "a margin of a shape moves between functions as between what they come to (css-values-4 §combine-math)" {
    for ([_][]const u8{
        ".card { transition: shape-margin 1s linear } .on { shape-margin: max(10%, 1em) }",
        "@keyframes grow { to { shape-margin: max(10%, 1em) } } .on { animation: grow 1s linear infinite alternate }",
    }) |moves| {
        errdefer std.debug.print("{s}\n", .{moves});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ font-size: 20px; float: left; shape-outside: circle(20px); shape-margin: min(50%, 30px) }} {s}", .{moves}));
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 0, 250, 750 }, [_]f32{ 0, 0.25, 0.75 }) |milliseconds, t| {
            try dial.step(milliseconds);
            try testing.expectEqual(0, dial.window.core.stats.views_rendered);
            const margin = shapeOf(&dial.window, "card").?.margin;
            for ([_][3]f32{ .{ 40, 20, 20 }, .{ 400, 30, 40 } }) |against| {
                try testing.expectApproxEqAbs(std.math.lerp(against[1], against[2], t), margin.resolve(against[0]), 0.01);
            }
        }
        try dial.turn(false);
        try dial.step(1500);
        try testing.expectApproxEqAbs(30, shapeOf(&dial.window, "card").?.margin.resolve(400), 0.01);
        try testing.expect(!isMoving(&dial));
    }
}

test "a shape moves between functions as between what they come to (css-values-4 §combine-math)" {
    for ([_][3][2][]const u8{
        .{ .{ "circle(min(50%, 10px))", "circle(10px)" }, .{ "circle(max(10%, 30px) at 20% 0)", "circle(30px at 20% 0)" }, .{ "circle(20px)", "circle(20px)" } },
        .{ .{ "polygon(0 0, 90px 0, 0 90px)", "polygon(0 0, 90px 0, 0 90px)" }, .{ "polygon(0 0, min(50%, 80px) 0, 0 max(10%, 20px))", "polygon(0 0, 50px 0, 0 20px)" }, .{ "polygon(0 min(1em, 10%), 100% 0, 0 100%)", "polygon(0 5px, 100% 0, 0 100%)" } },
    }) |values| {
        var dials: [2]Dial = @splat(.{});
        for (&dials, 0..) |*dial, i| {
            var buffer: [512]u8 = undefined;
            errdefer for (dials[0..i]) |*open| open.window.deinit();
            try dial.init(try std.mem.print(&buffer,
                \\.card {{ float: left; shape-outside: {s}; transition: shape-outside 1s linear }}
                \\.on {{ shape-outside: {s} }}
                \\.card:hover {{ shape-outside: {s} }}
            , .{ values[0][i], values[1][i], values[2][i] }));
        }
        defer for (&dials) |*dial| dial.window.deinit();
        for ([_]bool{ true, true, false, true, true }, [_]f32{ -9, -9, -9, -9, 1 }, [_]i96{ 250, 600, 700, 1100, 1300 }) |is_on, x, milliseconds| {
            var places: [2][5]style.shape.Figure.Place = undefined;
            for (&dials, &places) |*dial, *along| {
                try dial.turn(is_on);
                const card = examples.rect(&dial.window, .named("card"));
                try dial.window.dispatch(.{ .pointer_move = .{ .x = card.x + x, .y = card.y + 1 } });
                try dial.window.frame();
                try dial.step(milliseconds);
                try testing.expect(isMoving(dial));
                const figure: style.shape.Figure = .of(try cardOf(dial), .{ .w = 100, .h = 50 });
                for (along, 0..) |*place, i| place.* = figure.at(figure.length() * @as(f32, @floatFromInt(i)) / 5);
            }
            for (places[1], places[0]) |expected, actual| {
                try testing.expectApproxEqAbs(expected.point.x, actual.point.x, 0.01);
                try testing.expectApproxEqAbs(expected.point.y, actual.point.y, 0.01);
            }
        }
    }
}

test "keyframes move a shape through what each needs, over the element's own (css-animations-1 §3)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow {
        \\  25% { shape-outside: circle(2em); shape-image-threshold: 1 }
        \\  50% { shape-outside: circle(calc(var(--to) * 1px)); shape-margin: 8px }
        \\  75% { shape-outside: inset(1px) }
        \\}
        \\.card { --to: 60; float: left; font-size: 10px; shape-outside: circle(40px) }
        \\.on { animation: grow 4s linear }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try testing.expectEqual(40, try radiusOf(&dial));
    for ([_]struct { i96, f32, f32 }{ .{ 500, 30, 2 }, .{ 1000, 20, 4 }, .{ 1500, 40, 6 }, .{ 2400, 60, 6.4 }, .{ 3600, 40, 1.6 } }) |moment| {
        try dial.step(moment[0]);
        try testing.expectApproxEqAbs(moment[1], try radiusOf(&dial), 0.01);
        try testing.expectApproxEqAbs(moment[2], shapeOf(&dial.window, "card").?.margin.distance.px, 0.01);
    }
    try dial.step(4001);
    try testing.expectEqual(40, try radiusOf(&dial));
    try testing.expectEqual(Distance{}, shapeOf(&dial.window, "card").?.margin.distance);
    try testing.expect(!isMoving(&dial));
}

test "an important shape holds against an animation, and the other properties of it do not (css-cascade-5 §cascade-sort)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow { from, to { shape-outside: circle(90px); shape-margin: 7px } }
        \\.card { float: left; shape-outside: circle(10px) !important; animation: grow 4s; transition: shape-outside 1s linear }
        \\.card.on { shape-outside: circle(30px) !important }
    );
    defer dial.window.deinit();
    try testing.expectEqual(10, try radiusOf(&dial));
    try testing.expectEqual(7, shapeOf(&dial.window, "card").?.margin.distance.px);
    try dial.turn(true);
    try dial.step(500);
    try testing.expectApproxEqAbs(20, try radiusOf(&dial), 0.01);
}

test "a shape in em goes to what the end of the font size makes it, and one that an animated size carries goes along" {
    for ([_]struct { []const u8, [3]f32 }{
        .{ ".card { transition: all 1s linear } .on { font-size: 20px }", .{ 20, 30, 40 } },
        .{ ".card { transition: font-size 1s linear } .on { font-size: 20px }", .{ 20, 30, 40 } },
        .{ "@keyframes grow { from { font-size: 10px } to { font-size: 20px } } .card { transition: shape-outside 9s linear } .on { animation: grow 1s linear }", .{ 20, 30, 20 } },
    }) |case| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ font-size: 10px; float: left; shape-outside: circle(2em) }} {s}", .{case[0]}));
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 0, 500, 1001 }, case[1]) |ms, radius| {
            try dial.step(ms);
            try testing.expectApproxEqAbs(radius, try radiusOf(&dial), 0.01);
        }
        try testing.expect(!isMoving(&dial));
    }
}

test "a shape that moves in a zoomed float shows the lengths that the zoom multiplies" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow { to { shape-margin: 10px } }
        \\.card { zoom: 2; float: left; shape-outside: circle(10px); transition: shape-outside 1s linear }
        \\.on { shape-outside: circle(20px); animation: grow 1s linear }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try testing.expectApproxEqAbs(30, try radiusOf(&dial), 0.01);
    try testing.expectApproxEqAbs(10, shapeOf(&dial.window, "card").?.margin.distance.px, 0.01);
}

test "an element that asks for the shape of a float under way follows it, and what no element shows any more is freed" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { float: left; shape-outside: polygon(0 0, 10px 0, 0 10px); transition: shape-outside 1s linear }
        \\.on { shape-outside: polygon(0 0, 90px 0, 0 90px) }
        \\.inner { shape-outside: inherit; shape-margin: 3px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    var ms: i96 = 0;
    while (ms <= 1010) : (ms += 2) {
        try dial.step(ms);
        const outer = (try cardOf(&dial)).polygon.points;
        try testing.expectApproxEqAbs(10 + 80 * @min(@as(f32, @floatFromInt(ms)) / 1000, 1), outer[1].x.px, 0.05);
        try testing.expect((try cardOf(&dial)).eql(shapeOf(&dial.window, "inner").?.outside.shape.shape.?));
    }
    try testing.expect(dial.window.core.styles.?.rules.float_shapes.held.items.len <= 300);
}

test "a float that is not drawn, one that goes and a sheet that moves none end the motion" {
    const sheet =
        \\.card { float: left; shape-outside: circle(10px); transition: shape-outside 1s linear }
        \\.on { shape-outside: circle(50px) }
    ;
    var dial: Dial = .{};
    try dial.init(sheet);
    defer dial.window.deinit();
    const motions = &dial.window.core.styles.?.custom_motions;
    try testing.expectEqual(1, motions.shapes.count());
    try dial.turn(true);
    try dial.step(500);
    try testing.expectEqual(1, motions.under_way);
    try dial.window.setSheet(sheet ++ ".on { display: none }", null);
    try dial.window.frame();
    try testing.expectEqual(0, motions.under_way);
    try dial.window.setSheet(sheet, null);
    try dial.window.frame();
    try dial.turn(false);
    try dial.step(700);
    try testing.expectEqual(1, motions.under_way);
    try dial.window.setSheet(".card { float: left; shape-outside: circle(10px) }", null);
    try dial.window.frame();
    try testing.expectEqual(10, try radiusOf(&dial));
    try testing.expectEqual(0, motions.shapes.count());
    try testing.expectEqual(0, motions.under_way);
}

test "a sheet that moves no shape asks nothing of an element, and one that moves every property does where it sets one" {
    for ([_]struct { []const u8, bool }{
        .{ ".card { transition: width 1s; shape-outside: circle() }", false },
        .{ ".card { transition: all 1s; width: 10px }", false },
        .{ ".card { transition: all 1s; font-size: 10px }", false },
        .{ ".card { transition: all 1s; shape-margin: 10px }", true },
        .{ ".card { transition: shape-image-threshold 1s }", true },
        .{ "@keyframes grow { to { width: 10px } } .card { animation: grow 1s; shape-outside: circle() }", false },
        .{ "@keyframes grow { to { shape-outside: circle() } } .card { animation: grow 1s }", true },
    }) |case| {
        var dial: Dial = .{};
        try dial.init(case[0]);
        defer dial.window.deinit();
        try testing.expectEqual(case[1], dial.window.core.styles.?.rules.features.contains(.float_shape_motions));
    }
}
