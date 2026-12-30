//! Keyframes that say how their own values go with those under them
//! (css-animations-2 §animation-composition).

const std = @import("std");
const testing = std.testing;
const Color = @import("../../geometry.zig").Color;
const space = @import("../../space.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;
const origins = @import("origin_motion_examples.zig");
const Case = origins.Case;

const cases = [_]Case{
    .{ .frames = "from { width: 20px; animation-composition: add } to { width: 40px }", .shows = .{ .{ 100, 50, 85, 40 }, .{ 100, 50, 70, 40 }, .{ 100, 50, 55, 40 } } },
    .{ .frames = "from { width: 20px } to { width: 40px; animation-composition: accumulate }", .shows = .{ .{ 100, 50, 45, 40 }, .{ 100, 50, 70, 40 }, .{ 100, 50, 95, 40 } } },
    .{ .frames = "from { width: 20px; animation-composition: replace } to { width: 40px }", .own = "animation-composition: add", .shows = .{ .{ 100, 50, 45, 40 }, .{ 100, 50, 70, 40 }, .{ 100, 50, 95, 40 } } },
    .{ .frames = "from { width: 20px; animation-composition: add } to { width: 40px; animation-composition: foo }", .own = "animation-composition: accumulate", .shows = .{ .{ 100, 50, 105, 40 }, .{ 100, 50, 110, 40 }, .{ 100, 50, 115, 40 } } },
    .{ .frames = "50% { width: 20px; animation-composition: add }", .shows = .{ .{ 100, 50, 90, 40 }, .{ 100, 50, 100, 40 }, .{ 100, 50, 90, 40 } } },
    .{ .frames = "from { margin-left: 100px; animation-composition: add } to { margin-left: 20%; animation-composition: add }", .own = "margin-left: 10%", .shows = .{ .{ 235, 50, 80, 40 }, .{ 230, 50, 80, 40 }, .{ 225, 50, 80, 40 } } },
    .{ .frames = "from { padding-left: max(10px, 5%); animation-composition: add } to { padding-left: 10px }", .own = "padding: 5px 6px", .shows = .{ .{ 122, 55, 52, 30 }, .{ 118, 55, 56, 30 }, .{ 114, 55, 60, 30 } } },
    .{ .frames = "from { left: 10px; animation-composition: add } from { top: 20px } to { left: 30px; top: 40px }", .shows = .{ .{ 90, 25, 80, 40 }, .{ 70, 30, 80, 40 }, .{ 50, 35, 80, 40 } } },
    .{ .frames = "from { left: 10px; animation-composition: add } from { left: 20px } to { left: 40px }", .shows = .{ .{ 25, 50, 80, 40 }, .{ 30, 50, 80, 40 }, .{ 35, 50, 80, 40 } } },
    .{ .frames = "from { left: 8px } to { left: 40px } to { left: 20px; animation-composition: add }", .shows = .{ .{ 16, 50, 80, 40 }, .{ 24, 50, 80, 40 }, .{ 32, 50, 80, 40 } } },
    .{ .frames = "from { left: 20px; top: 10px } to { left: 40px } to { top: 20px; animation-composition: add } to { left: 60px }", .shows = .{ .{ 30, 25, 80, 40 }, .{ 40, 40, 80, 40 }, .{ 50, 55, 80, 40 } } },
    .{ .frames = "from { translate: 50% 10px; animation-composition: add } to { translate: 20px 50% }", .own = "translate: 10px 20px", .shows = .{ .{ 142.5, 77.5, 80, 40 }, .{ 135, 75, 80, 40 }, .{ 127.5, 72.5, 80, 40 } } },
    .{ .frames = "from { scale: 3 1; animation-composition: add } to { scale: 4 1; animation-composition: accumulate }", .own = "scale: 2 1", .shows = .{ .{ -90, 50, 460, 40 }, .{ -80, 50, 440, 40 }, .{ -70, 50, 420, 40 } } },
    .{ .frames = "from { rotate: 90deg; animation-composition: add } to { rotate: 90deg }", .own = "rotate: 90deg", .shows = .{ .{ 95.39, 36.21, 89.22, 67.57 }, .{ 97.57, 27.57, 84.85, 84.85 }, .{ 106.22, 25.39, 67.57, 89.22 } } },
    .{ .frames = "from { transform: translateX(20px); animation-composition: add } to { transform: translateX(40px) }", .own = "transform: translateX(10px)", .shows = .{ .{ 132.5, 50, 80, 40 }, .{ 135, 50, 80, 40 }, .{ 137.5, 50, 80, 40 } } },
    .{ .frames = "from { transform: translateX(20px) } to { transform: translateX(50%); animation-composition: add }", .own = "transform: translateX(10px)", .shows = .{ .{ 127.5, 50, 80, 40 }, .{ 135, 50, 80, 40 }, .{ 142.5, 50, 80, 40 } } },
    .{ .frames = "from { transform-origin: 10px 10px; animation-composition: add } to { transform-origin: 40px 10px }", .own = "transform: rotate(180deg); transform-origin: 20px 5px", .shows = .{ .{ 85, 37.5, 80, 40 }, .{ 90, 35, 80, 40 }, .{ 95, 32.5, 80, 40 } } },
    .{ .frames = "from, to { left: 20px }", .second = "from { left: 20px; animation-composition: add } to { left: 60px }", .shows = .{ .{ 45, 50, 80, 40 }, .{ 50, 50, 80, 40 }, .{ 55, 50, 80, 40 } } },
    .{ .frames = "from, to { left: 20px }", .second = "from { left: 20px; animation-composition: replace } to { left: 60px }", .own = "animation-composition: replace, add", .shows = .{ .{ 35, 50, 80, 40 }, .{ 50, 50, 80, 40 }, .{ 65, 50, 80, 40 } } },
    .{ .frames = "from { left: 20px; animation-timing-function: step-start } from { top: 20px } to { left: 40px; top: 60px }", .shows = .{ .{ 40, 30, 80, 40 }, .{ 40, 40, 80, 40 }, .{ 40, 50, 80, 40 } } },
    .{ .frames = "from { transform: translateX(20px); animation-composition: add } to { transform: translateX(40px); animation-composition: add }", .own = "transform: translateX(10px) rotate(90deg)", .shows = .{ .{ 130, 55, 40, 80 }, .{ 130, 60, 40, 80 }, .{ 130, 65, 40, 80 } } },
    .{ .frames = "from { transform: none; animation-composition: add } to { transform: rotate(360deg); animation-composition: add }", .own = "transform: rotate(45deg)", .shows = .{ .{ 97.57, 27.57, 84.85, 84.85 }, .{ 97.57, 27.57, 84.85, 84.85 }, .{ 97.57, 27.57, 84.85, 84.85 } } },
    .{ .frames = "from { transform: translate(10px, 20px); animation-composition: add } to { transform: rotate(200deg) translate(110px, 20px) }", .own = "transform: rotate(100deg)", .shows = .{ .{ 64.22, 42.96, 78.65, 88.48 }, .{ 33.4, 45.36, 89.28, 74.64 }, .{ 11.99, 34.07, 83.18, 46.82 } } },
    .{ .frames = "from { transform: translateX(20px) rotate(30deg) } to { transform: translateX(40px) rotate(120deg) }", .own = "transform: translateX(10px) rotate(30deg); animation-composition: accumulate", .shows = .{ .{ 149.95, 27.73, 50.1, 84.54 }, .{ 150.33, 26.19, 59.34, 87.63 }, .{ 144.78, 26.09, 80.44, 87.82 } } },
    .{ .frames = "from { transform: scale(3) } to { transform: scale(2) translateX(10px) }", .own = "transform: scale(2); animation-composition: accumulate", .shows = .{ .{ -0.62, -5, 300, 150 }, .{ 17.5, 0, 280, 140 }, .{ 34.38, 5, 260, 130 } } },
    .{ .frames = "from { transform: matrix(1, 0, 0, 1, 20, 0) } to { transform: matrix(1, 0, 0, 1, 60, 0) }", .own = "transform: matrix(0, 1, -1, 0, 20, 0); animation-composition: accumulate", .shows = .{ .{ 170, 30, 40, 80 }, .{ 180, 30, 40, 80 }, .{ 190, 30, 40, 80 } } },
    .{ .frames = "from { transform: matrix(1, 0, 0, 1, 20, 0) } to { transform: matrix(1, 0, 0, 1, 60, 0) }", .own = "transform: matrix(0, 1, -1, 0, 20, 0); animation-composition: add", .shows = .{ .{ 140, 60, 40, 80 }, .{ 140, 70, 40, 80 }, .{ 140, 80, 40, 80 } } },
    .{ .frames = "from { transform: skewX(20deg); animation-composition: accumulate } to { transform: skewX(40deg) }", .own = "transform: skewX(10deg)", .shows = .{ .{ 87.26, 50, 105.48, 40 }, .{ 86, 50, 108.01, 40 }, .{ 84.65, 50, 110.69, 40 } } },
    .{ .frames = "from { transform: rotate(90deg) } to { transform: rotate(180deg) }", .second = "from { transform: translateX(20px); animation-composition: add } to { transform: translateX(60px); animation-composition: add }", .own = "transform: scale(2)", .shows = .{ .{ 94.73, 53.11, 67.57, 89.22 }, .{ 69.29, 55.86, 84.85, 84.85 }, .{ 49.2, 55.35, 89.22, 67.57 } } },
    .{ .frames = "from { transform: translateX(1em); animation-composition: add } to { transform: rotate(90deg) }", .own = "font-size: 10px; transform: rotate(90deg)", .shows = .{ .{ 120, 37.5, 40, 80 }, .{ 120, 35, 40, 80 }, .{ 120, 32.5, 40, 80 } } },
};

/// An end that no keyframe gives is the element's own list of functions
/// (css-transforms-2 §interpolation-of-transforms). WebKitGTK moves between the
/// two matrices there.
const open_ends = [_]Case{
    .{ .frames = "to { transform: translateX(50px) rotate(270deg) }", .own = "transform: translateX(10px) rotate(30deg)", .shows = .{ .{ 140, 30, 40, 80 }, .{ 125.36, 32.68, 89.28, 74.64 }, .{ 135.36, 32.68, 89.28, 74.64 } } },
    .{ .frames = "from { transform: rotate(400deg) }", .own = "transform: rotate(0deg)", .shows = .{ .{ 102.68, 25.36, 74.64, 89.28 }, .{ 95.57, 37.53, 88.86, 64.95 }, .{ 113.36, 27.13, 53.28, 85.73 } } },
    .{ .frames = "to { transform: translateX(-50%) rotate(180deg) }", .own = "transform: translateX(50%)", .shows = .{ .{ 117.57, 27.57, 84.85, 84.85 }, .{ 120, 30, 40, 80 }, .{ 77.57, 27.57, 84.85, 84.85 } } },
};

test "a keyframe adds, accumulates or replaces as it says itself, and one that says nothing as its animation does (css-animations-2 §keyframes)" {
    try origins.expectShown(&cases);
}

test "a transform moves function by function from an element's own to the one keyframe there is" {
    try origins.expectShown(&open_ends);
}

/// The transform that the first plane of `window` draws with.
fn drawnBy(window: *const TestWindow) space.Mat4 {
    return window.core.scene.spatial.items[window.core.views.items(.segment)[0]].planes.items[0].transform;
}

/// How far right the first plane of `window` is drawn.
fn drawnAt(window: *const TestWindow) f32 {
    return drawnBy(window).r0.w;
}

test "an element that declares no transition moves from its own functions too, whether its sheet has one or not" {
    inline for (.{ "", ".other { transition: opacity 1s }" }) |other| {
        var dial: Dial = .{};
        try dial.init(
            \\@keyframes turn { to { transform: translateX(50px) rotate(270deg) } }
            \\.card { width: 80px; height: 40px; transform: translateX(10px) rotate(30deg); animation: turn 1s linear -0.5s paused }
            \\
        ++ other);
        defer dial.window.deinit();
        try testing.expectApproxEqAbs(@cos(std.math.degreesToRadians(150.0)), drawnBy(&dial.window).r0.x, 1e-4);
    }
}

test "a paint leaves a transform where its animation has it, though a transition of it has another value (css-cascade-5 §cascade-sort)" {
    for ([_][]const u8{ "translateX(50%)", "translateX(30px)" }) |own| {
        errdefer std.debug.print("{s}\n", .{own});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes slide {{ from {{ transform: translateX(100px) }} to {{ transform: translateX(200px) }} }}
            \\.card {{ width: 80px; height: 40px; transform: {s}; animation: slide 1s linear -0.5s paused; transition: transform 0s }}
            \\.on {{ transform: translateX(20px) }}
        , .{own}));
        defer dial.window.deinit();
        try testing.expectEqual(150, drawnAt(&dial.window));
        dial.window.invalidate();
        try dial.window.frame();
        try testing.expectEqual(150, drawnAt(&dial.window));
        try dial.turn(true);
        try testing.expectEqual(150, drawnAt(&dial.window));
    }
}

test "a list with a matrix that cannot be decomposed flips whole, with the functions before it (css-transforms-2 §interpolation-of-transforms)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes flip { from { transform: matrix(1, 1, 0, 0, 0, 20); animation-composition: add } to { transform: translateX(300px) matrix(1, 0, 0, 1, 5, 0) } }
        \\.card { width: 80px; height: 40px; transform: translateX(100px); animation: flip 1s linear -0.75s paused }
    );
    defer dial.window.deinit();
    try testing.expectEqual(305, drawnAt(&dial.window));
}

test "a color that adds is opaque at most, and moves on from what both give (web-animations-1 §the-effect-value-of-a-keyframe-animation-effect)" {
    for ([_][]const u8{ "add", "accumulate" }) |way| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        // The easing gives six fifths half way.
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes move {{ from {{ background-color: #0a0a0a; border-color: #0a0a0a; animation-composition: {s} }} to {{ background-color: #1e1e1e; border-color: #1e1e1e }} }}
            \\.card {{ background-color: #323232; border: 1px solid #323232; animation: move 1s cubic-bezier(0, 1.4333, 1, 1.4333) -0.5s paused }}
        , .{way}));
        defer dial.window.deinit();
        const paint = dial.window.core.views.items(.tape)[0].nodes.items(.paint)[examples.find(&dial.window, .named("card"))];
        try testing.expectEqual(@as(?Color, .rgb(0x181818)), paint.background);
        try testing.expectEqual(@as(Color, .rgb(0x181818)), paint.border_color);
    }
}
