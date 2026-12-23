//! The corners and edges of css-borders-4 that `Box.radius` cannot hold, as
//! tests of the tape of a window styled by a sheet read at run time.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const examples = @import("examples.zig");
const classes = examples.classes;
const TestWindow = @import("../../testing.zig").Window;
const Contour = style.paint.Contour;

/// The contour of the elements of the first view, in the order of its tape.
fn contourAt(window: *TestWindow, n: u32) ?Contour {
    const tape: *const Tape = &window.core.views.items(.tape)[0];
    return tape.contourOf(n);
}

test "an element inherits the corner shapes and the border shape of its parent where it asks for them" {
    const root: examples.Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"asks"}) } },
        .{ .box = .{ .classes = classes(&.{"other"}) } },
    } };
    var window = try examples.open(&root,
        \\.outer { corner-shape: bevel notch; border-shape: circle(50%) }
        \\.asks { corner-shape: inherit; border-shape: inherit }
        \\.other { width: 10px }
    );
    defer window.deinit();
    const outer = contourAt(&window, 0).?;
    try testing.expectEqual([4]f32{ Contour.bevel, Contour.notch, Contour.bevel, Contour.notch }, outer.shapes);
    const asks = contourAt(&window, 1).?;
    try testing.expectEqual(outer.shapes, asks.shapes);
    try testing.expectEqual(outer.border_shape, asks.border_shape);
    try testing.expectEqual(null, contourAt(&window, 2));
}

test "a clip of one axis leaves the corners of what it clips (css-overflow-3 §corner-clipping)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{ "corner", "one" }) } },
        .{ .box = .{ .classes = classes(&.{ "corner", "both" }) } },
        .{ .box = .{ .classes = classes(&.{ "corner", "scroller" }) } },
    } };
    var window = try examples.open(&root,
        \\.corner { width: 40px; height: 20px; border-radius: 50% }
        \\.one { overflow-x: clip }
        \\.both { overflow: clip }
        \\.scroller { overflow-y: hidden }
    );
    defer window.deinit();
    const clips = window.core.views.items(.tape)[0].clips.items;
    for (clips, [3]bool{ false, true, true }) |clip, is_round| try testing.expectEqual(is_round, clip.is_round);
}
