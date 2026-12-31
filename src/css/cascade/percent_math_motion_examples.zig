//! A function of a length and a percentage, such as `min(50%, 40px)`, moves to
//! and from any other length of its property (css-values-4 §combine-math). Each
//! example runs a page with the functions beside the same page with the lengths
//! that they come to, which move by numbers alone.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const Corners = @import("../../scene/contour.zig").Corners;
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const Dial = font_size_examples.Dial;

/// The values of one property at rest, turned on and under the pointer, each
/// as a function and as what it comes to: a card is 400 by 200, and the box
/// inside it, which moves, 100 by 50, with a box of 20 by 9 before its text.
const Case = struct {
    []const u8,
    [3][2][]const u8,
};

const cases = [_]Case{
    .{ "width", .{ .{ "min(50%, 120px)", "120px" }, .{ "max(10%, 90px)", "90px" }, .{ "300px", "300px" } } },
    .{ "width", .{ .{ "40px", "40px" }, .{ "clamp(10px, 50%, 160px)", "160px" }, .{ "min(20%, 30em)", "80px" } } },
    .{ "height", .{ .{ "calc(10px + min(100%, 80px))", "90px" }, .{ "calc(10% + 5px)", "25px" }, .{ "round(up, 11%, 8px)", "24px" } } },
    .{ "min-width", .{ .{ "min(90%, 150px)", "150px" }, .{ "max(90%, 150px)", "360px" }, .{ "min(50%, 900px)", "200px" } } },
    .{ "max-height", .{ .{ "min(5%, 9px)", "9px" }, .{ "40px", "40px" }, .{ "max(5%, 9px)", "10px" } } },
    .{ "translate", .{ .{ "none", "none" }, .{ "min(50%, 30px) max(10%, 12px)", "30px 12px" }, .{ "10% round(10%, 4px)", "10px 4px" } } },
    .{ "translate", .{ .{ "min(50%, 30px) 8px 5px", "30px 8px 5px" }, .{ "7px 10%", "7px 5px" }, .{ "4px max(1em, 50%)", "4px 25px" } } },
    .{ "transform", .{ .{ "translateX(min(50%, 30px))", "translateX(30px)" }, .{ "translateX(max(50%, 30px)) scale(2)", "translateX(50px) scale(2)" }, .{ "translateX(12px)", "translateX(12px)" } } },
    .{ "offset-distance", .{ .{ "min(50%, 30px)", "30px" }, .{ "max(10%, 2em)", "28px" }, .{ "calc(10% + 4px)", "24px" } } },
    .{ "transform", .{ .{ "none", "none" }, .{ "rotate(30deg) translate(min(50%, 30px), 10%)", "rotate(30deg) translate(30px, 5px)" }, .{ "rotate(60deg) translate(8px, max(10%, 9px))", "rotate(60deg) translate(8px, 9px)" } } },
    .{ "margin", .{ .{ "min(50%, 30px) 0 0 10%", "30px 0 0 40px" }, .{ "max(5%, 4px) 7px", "20px 7px" }, .{ "calc(1em + min(10%, 9px)) 5% 3px 12px", "23px 20px 3px 12px" } } },
    .{ "display: flex; margin", .{ .{ "min(5%, 30px) auto 0 0", "20px auto 0 0" }, .{ "4px 7px 0 min(10%, 90px)", "4px 7px 0 40px" }, .{ "max(5%, 4px) auto", "20px auto" } } },
    .{ "position: relative; inset", .{ .{ "min(50%, 30px) auto auto 10%", "30px auto auto 40px" }, .{ "max(5%, 4px) 7px auto min(2em, 50%)", "10px 7px auto 28px" }, .{ "4px 0", "4px 0" } } },
    .{ "position: absolute; inset", .{ .{ "min(50%, 30px) 0 0 round(10%, 7px)", "30px 0 0 42px" }, .{ "10% 7px auto auto", "20px 7px auto auto" }, .{ "auto max(5%, 4px) min(5%, 4px) 0", "auto 20px 4px 0" } } },
    .{ "padding", .{ .{ "min(50%, 30px) 0 0 10%", "30px 0 0 40px" }, .{ "max(5%, 4px) 7px", "20px 7px" }, .{ "calc(1em + min(10%, 9px)) 5% 3px 12px", "23px 20px 3px 12px" } } },
    .{ "padding", .{ .{ "0", "0" }, .{ "10% 5px", "40px 5px" }, .{ "calc(5% + 3px)", "23px" } } },
    .{ "border: 2px solid; padding", .{ .{ "min(10%, 12px)", "12px" }, .{ "calc(10% - 32px) 3px", "8px 3px" }, .{ "4px", "4px" } } },
    .{ "display: flex; gap", .{ .{ "min(50%, 30px)", "30px" }, .{ "max(10%, 1em)", "14px" }, .{ "7px", "7px" } } },
    .{ "display: flex; gap", .{ .{ "0", "0" }, .{ "30%", "30px" }, .{ "calc(5% + 3px)", "8px" } } },
    .{ "border-radius", .{ .{ "min(50%, 12px)", "12px" }, .{ "max(10%, 4px)", "10px / 5px" }, .{ "6px", "6px" } } },
    .{ "border-radius", .{ .{ "0", "0" }, .{ "min(90%, 8px) 4px round(up, 3px, 5px)", "8px 4px 5px" }, .{ "calc(1em + min(10%, 3px)) 2px", "17px 2px" } } },
    .{ "border-radius", .{ .{ "20%", "20px / 10px" }, .{ "3px / min(20%, 6px)", "3px / 6px" }, .{ "9px", "9px" } } },
    .{ "corner-shape: bevel; border-top-left-radius", .{ .{ "2px", "2px" }, .{ "min(50%, 12px)", "12px" }, .{ "max(10%, 1em) 5px", "14px 5px" } } },
    .{ "display: flex; flex-direction: column; gap", .{ .{ "5px", "5px" }, .{ "min(40%, 90px)", "20px" }, .{ "round(24%, 5px)", "10px" } } },
};

/// The same of shapes, which no animation adds to one another.
const shape_cases = [_]Case{
    .{ "clip-path", .{ .{ "none", "none" }, .{ "inset(min(20%, 9px) 0 round max(10%, 4px))", "inset(9px 0 round 10px / 5px)" }, .{ "inset(4px max(10%, 4px))", "inset(4px 10px)" } } },
    .{ "clip-path", .{ .{ "circle(min(40%, 12px))", "circle(12px)" }, .{ "circle(20px at min(50%, 30px) 10%)", "circle(20px at 30px 5px)" }, .{ "circle(10%)", "circle(10%)" } } },
    .{ "clip-path", .{ .{ "ellipse(min(40%, 30px) 10px)", "ellipse(30px 10px)" }, .{ "ellipse(20px max(10%, 9px) at 0 max(2em, 5%))", "ellipse(20px 9px at 0 28px)" }, .{ "circle(max(10%, 9px))", "circle(9px)" } } },
    .{ "clip-path", .{ .{ "polygon(0 0, min(90%, 60px) 0, 0 100%)", "polygon(0 0, 60px 0, 0 100%)" }, .{ "polygon(5px 0, 100% max(10%, 3px), 0 100%)", "polygon(5px 0, 100% 5px, 0 100%)" }, .{ "polygon(9px 0, 80px 0, 10% 90%)", "polygon(9px 0, 80px 0, 10% 90%)" } } },
    .{ "clip-path", .{ .{ "shape(from 0 0, hline to min(90%, 60px), arc to 0 100% of max(80%, 60px), close)", "shape(from 0 0, hline to 60px, arc to 0 100% of 63.2456px, close)" }, .{ "shape(from 0 0, hline to 80px, arc to 0 90% of min(80%, 60px), close)", "shape(from 0 0, hline to 80px, arc to 0 90% of 60px, close)" }, .{ "shape(from 9px 0, hline to 80px, arc to 0 90% of 70px, close)", "shape(from 9px 0, hline to 80px, arc to 0 90% of 70px, close)" } } },
    .{ "border-radius: min(50%, 9px); border-shape", .{ .{ "none", "none" }, .{ "circle(min(40%, 12px))", "circle(12px)" }, .{ "circle(10px)", "circle(10px)" } } },
    .{ "border: 2px solid; border-shape", .{ .{ "circle(min(40%, 12px))", "circle(12px)" }, .{ "circle(20px) inset(max(10%, 6px))", "circle(20px) inset(6px 10px)" }, .{ "circle(10px)", "circle(10px)" } } },
};

/// Two windows of one page, one with the functions and one with the lengths.
const Pair = struct {
    dials: [2]Dial = @splat(.{}),

    /// Opens both with `sheet`, a format string of the property and of its
    /// three values.
    fn init(pair: *Pair, comptime sheet: []const u8, case: *const Case) !void {
        const name, const values = case.*;
        for (&pair.dials, 0..) |*dial, i| {
            var buffer: [2048]u8 = undefined;
            errdefer for (pair.dials[0..i]) |*open| open.window.deinit();
            try dial.init(try std.mem.print(&buffer, sheet, .{ .name = name, .rest = values[0][i], .on = values[1][i], .hover = values[2][i] }));
            // Layout rounds an edge to the pixels of the window, here an eighth.
            try dial.window.resize(.{ .w = 600, .h = 300 }, 8);
            try dial.window.frame();
        }
    }

    fn deinit(pair: *Pair) void {
        for (&pair.dials) |*dial| dial.window.deinit();
    }

    fn turn(pair: *Pair, is_on: bool) !void {
        for (&pair.dials) |*dial| try dial.turn(is_on);
        try pair.expectSame();
    }

    fn step(pair: *Pair, milliseconds: i96) !void {
        for (&pair.dials) |*dial| try dial.step(milliseconds);
        try pair.expectSame();
    }

    fn point(pair: *Pair, x: f32) !void {
        for (&pair.dials) |*dial| {
            try dial.window.dispatch(.{ .pointer_move = .{ .x = x, .y = 5 } });
            try dial.window.frame();
        }
        try pair.expectSame();
    }

    /// Checks that the box of both is as large and stands in the same place, to
    /// the nearest pixel of the window.
    fn expectSame(pair: *Pair) !void {
        for (shownIn(&pair.dials[1].window), shownIn(&pair.dials[0].window)) |expected, actual| try testing.expectApproxEqAbs(expected, actual, 0.13);
    }
};

/// The size and the place of the box inside the card and of the text in it, the
/// first two rows of the matrix that moves the box, the radii of its corners, and
/// four points along each outline that cuts it.
fn shownIn(window: *const TestWindow) [24 + (3 * 9)]f32 {
    const tape = &window.core.views.items(.tape)[0];
    const node = examples.find(window, .named("inner"));
    const rect = tape.nodes.items(.rect)[node];
    const words = tape.nodes.items(.rect)[node + 1];
    const m: space.Mat4 = if (tape.transformOf(node)) |at| animation.shownOf(&window.core.scene.animations, tape, &tape.declaredTransforms()[at]) else .identity;
    const corners: Corners = .init(rect, tape.contourOf(node) orelse .{}, tape.nodes.items(.paint)[node].radius);
    var clips: [3]?style.ClipPath = @splat(null);
    if (tape.decorOf(node)) |at| if (tape.decors.items[at].effect.clip_path) |clip| {
        clips[0] = clip.*;
    };
    if (tape.contourOf(node)) |contour| if (contour.border_shape) |border| {
        clips[1..].* = .{ border.outer, border.inner };
    };
    var outlines: [3][9]f32 = @splat(@splat(0));
    for (&outlines, clips) |*outline, clip| {
        const figure = (clip orelse continue).figureIn(.{ .border = rect });
        outline[8] = figure.length();
        for (0..4) |i| {
            const place = figure.at(outline[8] * @as(f32, @floatFromInt(i)) / 4);
            outline[2 * i ..][0..2].* = .{ place.point.x, place.point.y };
        }
    }
    return [_]f32{ rect.w, rect.h, rect.x, rect.y, words.w, words.h, words.x, words.y, m.r0.x, m.r0.y, m.r0.z, m.r0.w, m.r1.x, m.r1.y, m.r1.z, m.r1.w } ++ @as([8]f32, @bitCast(corners.radii)) ++ @as([3 * 9]f32, @bitCast(outlines));
}

/// The box follows a path that no animation moves, for its place on it, and has
/// a color, since an endless animation rests while its element shows nothing.
const page = ".card {{ position: relative; width: 400px; height: 200px }} .inner {{ width: 100px; height: 50px; offset-path: path('M 0 0 L 200 0'); background-color: #00c; {[name]s}: {[rest]s} }} .inner::before {{ content: ''; display: block; width: 20px; height: 9px }} ";

test "a transition moves between functions and lengths as between the lengths they come to, and turns back and aside on its way" {
    for (&(cases ++ shape_cases)) |*case| {
        errdefer std.debug.print("{s}: {s}\n", .{ case[0], case[1][1][0] });
        var pair: Pair = .{};
        try pair.init(page ++ ".inner {{ transition: all 1s linear }} .on .inner {{ {[name]s}: {[on]s} }} .card:hover .inner {{ {[name]s}: {[hover]s} }}", case);
        defer pair.deinit();
        try pair.turn(true);
        try pair.step(250);
        try pair.step(600);
        // Back, and on again before it arrives.
        try pair.turn(false);
        try pair.step(800);
        try pair.turn(true);
        try pair.step(900);
        // To a third value and back from there.
        try pair.point(5);
        try pair.step(1200);
        try pair.point(-5);
        try pair.step(1300);
        try pair.point(5);
        try pair.step(1500);
        try pair.step(2600);
        for (&pair.dials) |*dial| try testing.expect(!animation.isRunning(&dial.window.core.scene.animations));
    }
}

test "keyframes move and add functions as the lengths they come to" {
    inline for (.{ &cases, &shape_cases }, .{ "add", "replace" }) |list, composition| for (list) |*case| {
        errdefer std.debug.print("{s}: {s}\n", .{ case[0], case[1][1][0] });
        var pair: Pair = .{};
        try pair.init(page ++
            \\@keyframes swing {{ from {{ {[name]s}: {[hover]s} }} 50% {{ {[name]s}: {[on]s} }} }}
            \\@keyframes more {{ to {{ {[name]s}: {[on]s} }} }}
            \\.card:hover .inner {{ {[name]s}: {[hover]s} }}
            \\.on .inner {{ animation: swing 1s linear infinite alternate, more 3s linear infinite; animation-composition: replace, 
        ++ composition ++ " }}", case);
        defer pair.deinit();
        try pair.turn(true);
        for ([_]i96{ 100, 500, 750, 1000, 1600 }) |milliseconds| try pair.step(milliseconds);
        // The value under the animations changes.
        try pair.point(5);
        for ([_]i96{ 1700, 2500, 2999, 3300 }) |milliseconds| try pair.step(milliseconds);
        try pair.turn(false);
    };
}

test "a step of lengths that functions give runs no body and allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, font_size_examples.Card, .{ .is_on = &is_on }, .{ .sheet =
        \\@keyframes sway { to { translate: max(20%, 9px) 0; height: min(90%, 60px); margin: min(5%, 9px) 0; padding: max(1%, 5px) 1%; gap: min(10%, 3px); clip-path: inset(min(10%, 4px) 0 round max(10%, 3px)); border-top-left-radius: 20% } }
        \\.card { width: 400px; height: 200px }
        \\.inner { display: flex; width: min(50%, 120px); height: 50px; translate: min(50%, 30px) 5px; border-shape: polygon(0 0, min(90%, 60px) 0, 0 100%); clip-path: inset(0); transition: width 1s linear, border-shape 1s linear; animation: sway 300ms linear infinite alternate }
        \\.card::after { content: ''; display: block; height: 20px; border-radius: 4px; transition: border-radius 1s linear }
        \\.on .inner { width: max(10%, 90px); border-shape: polygon(4px 0, max(90%, 60px) 0, 0 100%) }
        \\.on.card::after { border-radius: min(10%, 9px) 3px }
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    for (1..9) |i| {
        const allocations = failing.allocations;
        try font_size_examples.stepTo(&window, @as(i96, i) * 100);
        try testing.expectEqual(0, window.core.stats.views_rendered);
        if (i > 2) try testing.expectEqual(allocations, failing.allocations);
    }
    try testing.expect(shownIn(&window)[0] < 100);
}

test "a function that a transition kept lays its element out once a hover takes the transition away" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 50%; height: 200px }
        \\.inner { width: min(50%, 120px); height: 50px; translate: min(50%, 30px) 5px; margin-left: min(10%, 40px); padding-left: min(4%, 11px); border-radius: min(20%, 9px); transition: all 1s linear }
        \\.card:hover .inner { transition: none }
        \\.on .inner { width: 90px; translate: none; margin-left: 0; padding-left: 0; border-radius: 0 }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try dial.turn(false);
    for ([_]f32{ 600, 100 }, [_][5]f32{ .{ 120, 30, 30, 41, 9 }, .{ 25, 12.5, 5, 7, 5 } }) |width, expected| {
        try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
        try dial.step(2000);
        try dial.window.resize(.{ .w = width, .h = 300 }, 1);
        try dial.window.frame();
        const shown = shownIn(&dial.window);
        try testing.expectEqual(expected, [5]f32{ shown[0], shown[11], shown[2], shown[6], shown[16] });
    }
}

test "a radius moves between a share of each side, two lengths and a function, and rests as declared (css-backgrounds-3 §border-radius)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 400px }
        \\.inner { width: 100px; height: 50px; border-radius: 50%; transition: border-radius 1s linear }
        \\.on .inner { border-radius: 10px }
        \\.card:hover .inner { border-radius: min(8%, 7px) / 9px }
    );
    defer dial.window.deinit();
    // At rest its numbers say all, and nothing more is kept.
    try testing.expectEqual(0, dial.window.core.scene.animations.stored.count());
    const Step = struct { is_on: bool, x: f32, milliseconds: i96, radii: [2]f32 };
    for ([_]Step{
        .{ .is_on = false, .x = -5, .milliseconds = 0, .radii = .{ 50, 25 } },
        .{ .is_on = true, .x = -5, .milliseconds = 500, .radii = .{ 30, 17.5 } },
        .{ .is_on = true, .x = -5, .milliseconds = 1600, .radii = .{ 10, 10 } },
        .{ .is_on = true, .x = 5, .milliseconds = 2100, .radii = .{ 8.5, 9.5 } },
        .{ .is_on = true, .x = 5, .milliseconds = 3000, .radii = .{ 7, 9 } },
        .{ .is_on = false, .x = -5, .milliseconds = 3500, .radii = .{ 28.5, 17 } },
        .{ .is_on = false, .x = -5, .milliseconds = 4600, .radii = .{ 50, 25 } },
    }) |step| {
        try dial.turn(step.is_on);
        try dial.window.dispatch(.{ .pointer_move = .{ .x = step.x, .y = 5 } });
        try dial.window.frame();
        try dial.step(step.milliseconds);
        for (step.radii, shownIn(&dial.window)[16..18]) |expected, actual| try testing.expectApproxEqAbs(expected, actual, 0.01);
    }
}

test "a size that turns to a keyword on its way shows what it showed until half way" {
    inline for (.{ "all", "width" }) |moved| {
        var pair: Pair = .{};
        try pair.init(page ++ ".inner {{ transition: " ++ moved ++ " 1s linear allow-discrete }} .on .inner {{ {[name]s}: {[on]s} }} .card:hover .inner {{ {[name]s}: {[hover]s} }}", &.{ "width", .{ .{ "min(50%, 120px)", "120px" }, .{ "max(10%, 90px)", "90px" }, .{ "auto", "auto" } } });
        defer pair.deinit();
        try pair.turn(true);
        try pair.step(500);
        try pair.point(5);
        for ([_]i96{ 600, 700, 800, 900, 990, 1100, 1600 }) |milliseconds| try pair.step(milliseconds);
    }
}

test "keyframes multiply the lengths in their functions by the zoom of the element that runs them (css-viewport-1 §zoom-property)" {
    const zoomed = [_]Case{
        .{ "margin", .{ .{ "min(50%, 30px) 0 0 5px", "30px 0 0 5px" }, .{ "min(90%, 4px) 7px", "4px 7px" }, .{ "0", "0" } } },
        .{ "position: relative; inset", .{ .{ "min(50%, 30px) auto auto 5px", "30px auto auto 5px" }, .{ "min(90%, 4px) 7px", "4px 7px" }, .{ "0", "0" } } },
        .{ "padding", .{ .{ "min(50%, 9px)", "9px" }, .{ "min(90%, 4px) 7px", "4px 7px" }, .{ "0", "0" } } },
        .{ "display: flex; gap", .{ .{ "min(50%, 9px)", "9px" }, .{ "min(90%, 4px)", "4px" }, .{ "0", "0" } } },
        .{ "width", .{ .{ "min(50%, 90px)", "90px" }, .{ "min(90%, 40px)", "40px" }, .{ "0", "0" } } },
        .{ "border-radius", .{ .{ "min(50%, 9px)", "9px" }, .{ "min(90%, 4px) 7px", "4px 7px" }, .{ "0", "0" } } },
    };
    for (&zoomed) |*case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var pair: Pair = .{};
        try pair.init(page ++ "@keyframes swing {{ 50% {{ {[name]s}: {[on]s} }} to {{ {[name]s}: {[hover]s} }} }} .inner {{ zoom: 2 }} .on .inner {{ animation: swing 1s linear infinite }}", case);
        defer pair.deinit();
        try pair.turn(true);
        for ([_]i96{ 100, 500, 750, 1000 }) |milliseconds| try pair.step(milliseconds);
    }
}
