//! Tests of the transitions and the animations that the cascade gives an
//! element.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;

/// What the sheet gives the element named `id` of the first view, or null
/// for no motion.
fn declared(window: *const TestWindow, id: Tape.Id) ?animation.Declared {
    const node = examples.find(window, id);
    return for (window.core.styles.?.motionsOf(0)) |found| {
        if (found.node == node) break found;
    } else null;
}

test "a longhand of motion that inherits takes the parent's, and its initial value where none sets it (css-cascade-5 §inheriting)" {
    var window = try examples.open(&.{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"a"}) }, .children = &.{
        .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{"b"}) }, .children = &.{
            .{ .box = .{ .id = .named("c"), .classes = examples.classes(&.{"c"}) } },
        } },
    } },
        \\@keyframes grow { to { width: 100px } }
        \\.a { animation-delay: 2s; transition: width 3s }
        \\.b { animation: grow 1s 5s; animation-delay: inherit; animation-direction: inherit; transition: inherit }
        \\.c { animation: inherit; transition-duration: inherit }
    );
    defer window.deinit();
    const b = declared(&window, .named("b")).?;
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), b.animation.?.delay);
    try testing.expectEqual(.normal, b.animation.?.direction);
    try testing.expectEqual(std.Io.Duration.fromSeconds(3), b.transition.?.timing.eased.duration);
    try testing.expect(b.transition.?.properties.eql(.initOne(.width)));
    const c = declared(&window, .named("c")).?;
    try testing.expectEqualStrings("grow", c.animation.?.keyframes.name);
    try testing.expectEqual(std.Io.Duration.fromSeconds(1), c.animation.?.duration);
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), c.animation.?.delay);
    // `transition-property` does not inherit, and its initial value is `all`.
    try testing.expectEqual(std.Io.Duration.fromSeconds(3), c.transition.?.timing.eased.duration);
    try testing.expect(c.transition.?.properties.eql(.full));
    try testing.expectEqual(null, declared(&window, .named("a")).?.animation);
}

/// Checks the width and the height that the box inside the card shows, on
/// whole pixels.
fn expectInner(dial: *const Dial, width: f32, height: f32) !void {
    const rect = examples.rect(&dial.window, .named("inner"));
    try testing.expectEqual(.{ width, height }, .{ rect.w, rect.h });
}

test "a transition moves a size between pixels, a share and their sum (css-values-4 §combine-mixed)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: 50%; transition: all 1s linear }
        \\.on .inner { width: 50%; height: calc(100% - 20px) }
    );
    defer dial.window.deinit();
    try expectInner(&dial, 100, 100);
    try dial.turn(true);
    try expectInner(&dial, 100, 100);
    try dial.step(500);
    try expectInner(&dial, 150, 140);
    // A body that runs meanwhile declares the end again.
    try dial.turn(true);
    try expectInner(&dial, 150, 140);
    try dial.step(1000);
    try expectInner(&dial, 200, 180);
    try dial.turn(false);
    try dial.step(1500);
    try expectInner(&dial, 150, 140);
    // On the way back it turns around from where it shows, for as long as
    // it was under way (css-transitions-1 §reversing).
    try dial.turn(true);
    try expectInner(&dial, 150, 140);
    try dial.step(1750);
    try expectInner(&dial, 175, 160);
    try dial.step(2000);
    try expectInner(&dial, 200, 180);
}

test "a frame of a size in pixels and a share runs no body and allocates nothing" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: 10px; transition: width 1s linear }
        \\.on .inner { width: 50% }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    for (1..5) |frame| {
        try dial.step(@intCast(frame * 100));
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectInner(&dial, @floatFromInt(100 + (frame * 10)), 10);
    }
}

test "keyframes move a size from pixels to a share, and what a share adds beside it" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes fill {
        \\  from { width: 0; height: 10px; margin-left: 0 }
        \\  to { width: calc(100% - 40px); height: 50%; margin-left: calc(10% - 20px) }
        \\}
        \\@keyframes widen { to { width: 50% } }
        \\@keyframes more { from, to { width: calc(25% + 10px) } }
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: 20px; animation: fill 1s linear both }
        \\.on .inner { animation: widen 1s linear both, more 2s; animation-composition: replace, add }
    );
    defer dial.window.deinit();
    try expectInner(&dial, 0, 10);
    try dial.step(500);
    try expectInner(&dial, 180, 55);
    try testing.expectEqual(10, examples.rect(&dial.window, .named("inner")).x);
    try dial.step(1000);
    try expectInner(&dial, 360, 100);
    // The element's own 100px stands at 0, and the second adds to the first.
    try dial.turn(true);
    try dial.step(1500);
    try expectInner(&dial, 150 + 110, 20);
}

test "zoom multiplies what a share adds in a keyframe, and a starting style may hold both" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes sum { from, to { width: calc(50% - 10px); max-width: calc(100% + 5px) } }
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 50px; height: 10px; zoom: 2; animation: sum 1s }
        \\.on .inner { zoom: 1; animation: none; width: 300px; transition: width 1s linear }
        \\@starting-style { .inner { width: calc(50% - 100px) } }
    );
    defer dial.window.deinit();
    try expectInner(&dial, 180, 20);
}
