//! The corners and edges of css-borders-4 that `Box.radius` cannot hold, as
//! tests of the tape of a window styled by a sheet read at run time.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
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

test "a property of one side sizes its two corners, and corner sizes and shapes them in either order (css-borders-4 §corner-sizing-shorthands, §corners)" {
    const root: examples.Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"sides"}) } },
        .{ .box = .{ .classes = classes(&.{"flow"}) } },
        .{ .box = .{ .classes = classes(&.{"all"}) } },
        .{ .box = .{ .classes = classes(&.{"shapes"}) } },
        .{ .box = .{ .classes = classes(&.{"reset"}) } },
        .{ .box = .{ .classes = classes(&.{"one"}) } },
        .{ .box = .{ .classes = classes(&.{"mixed"}) } },
        .{ .box = .{ .classes = classes(&.{"more"}) } },
    } };
    var window = try examples.open(&root,
        \\.root > * { width: 100px; height: 100px; flex-shrink: 0 }
        \\.sides { border-top-radius: 1px 2px / 3px 4px; border-bottom-radius: 5px }
        \\.flow { direction: rtl; border-block-start-radius: 1px 2px; border-inline-start-radius: 7px }
        \\.all { corner: 36px 18px 28px 20px round bevel scoop notch }
        \\.shapes { corner-left: bevel scoop 10px 20px / 5px }
        \\.reset { corner-shape: notch; border-radius: 9px; corner-top: bevel; corner-bottom: 4px }
        \\.one { direction: rtl; corner-start-start: 6px 8px scoop }
        \\.mixed { corner: 6px bevel 8px }
        \\.more { corner-shape: bevel 8px; border-radius: 4px 4px red }
    );
    defer window.deinit();
    const radii = struct {
        fn radii(w: *TestWindow, n: u32) [4][2]f32 {
            const tape: *const Tape = &w.core.views.items(.tape)[0];
            const lengths = tape.nodes.items(.paint)[n].radius;
            var found: [4][2]f32 = undefined;
            for (&found, contourAt(w, n).?.radii, [_]f32{ lengths.top_left, lengths.top_right, lengths.bottom_right, lengths.bottom_left }) |*held, radius, length| {
                held.* = if (radius == .radius) .{ radius.radius.x.px, radius.radius.y.px } else .{ length, length };
            }
            return found;
        }
    }.radii;
    try testing.expectEqual([4][2]f32{ .{ 1, 3 }, .{ 2, 4 }, .{ 5, 5 }, .{ 5, 5 } }, radii(&window, 1));
    try testing.expectEqual(geometry.Corners{ .top_left = 2, .top_right = 7, .bottom_right = 7 }, window.core.views.items(.tape)[0].nodes.items(.paint)[2].radius);
    const all = contourAt(&window, 3).?;
    try testing.expectEqual([4]f32{ Contour.round, Contour.bevel, Contour.scoop, Contour.notch }, all.shapes);
    try testing.expectEqual([4][2]f32{ .{ 36, 36 }, .{ 18, 18 }, .{ 28, 28 }, .{ 20, 20 } }, radii(&window, 3));
    const shapes = contourAt(&window, 4).?;
    try testing.expectEqual([4]f32{ Contour.bevel, Contour.round, Contour.round, Contour.scoop }, shapes.shapes);
    try testing.expectEqual([4][2]f32{ .{ 10, 5 }, .{ 0, 0 }, .{ 0, 0 }, .{ 20, 5 } }, radii(&window, 4));
    const reset = contourAt(&window, 5).?;
    try testing.expectEqual([4]f32{ Contour.bevel, Contour.bevel, Contour.round, Contour.round }, reset.shapes);
    try testing.expectEqual([4][2]f32{ .{ 0, 0 }, .{ 0, 0 }, .{ 4, 4 }, .{ 4, 4 } }, radii(&window, 5));
    const one = contourAt(&window, 6).?;
    try testing.expectEqual(Contour.scoop, one.shapes[1]);
    try testing.expectEqual([2]f32{ 6, 8 }, radii(&window, 6)[1]);
    for ([_]u32{ 7, 8 }) |n| try testing.expectEqual(null, contourAt(&window, n));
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
