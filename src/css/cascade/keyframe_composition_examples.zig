//! Keyframes that say how their own values go with those under them
//! (css-animations-2 §animation-composition).

const std = @import("std");
const testing = std.testing;
const TestWindow = @import("../../testing.zig").Window;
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
};

test "a keyframe adds, accumulates or replaces as it says itself, and one that says nothing as its animation does (css-animations-2 §keyframes)" {
    try origins.expectShown(&cases);
}

/// How far right the first plane of `window` is drawn.
fn drawnAt(window: *const TestWindow) f32 {
    return window.core.scene.spatial.items[window.core.views.items(.segment)[0]].planes.items[0].transform.r0.w;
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
