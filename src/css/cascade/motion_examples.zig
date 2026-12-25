//! Tests of the transitions and the animations that the cascade gives an
//! element.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");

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
