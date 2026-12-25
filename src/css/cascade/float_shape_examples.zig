//! `shape-outside`, `shape-margin` and `shape-image-threshold`, as tests of
//! the tape of a window styled by a sheet read at run time.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const examples = @import("examples.zig");
const classes = examples.classes;
const Style = @import("Style.zig");
const TestWindow = @import("../../testing.zig").Window;
const FloatShape = style.FloatShape;

fn box(comptime name: []const u8, comptime children: []const examples.Element) examples.Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

/// The shape that the tape keeps for the element named `name`, or null.
fn shapeOf(window: *const TestWindow, comptime name: []const u8) ?*const FloatShape {
    const tape = &window.core.views.items(.tape)[Core.root];
    const node = examples.find(window, .named(name));
    for (tape.rare_layouts.items) |*record| {
        if (record.node == node) return (tape.lengthsOf(record) orelse return null).float_shape;
    }
    return null;
}

test "a float's shape is a basic shape, a box or both, or an image (css-shapes-1 §shape-outside-property)" {
    var window = try examples.open(&.{ .children = &.{
        box("circle", &.{}), box("edge", &.{}), box("both", &.{}), box("image", &.{}), box("none", &.{}), box("svg", &.{}), box("two", &.{}), box("negative", &.{}),
    } },
        \\.circle { float: left; shape-outside: circle(40%); shape-margin: calc(10% + 2px) }
        \\.edge { float: left; shape-outside: padding-box; border-radius: 8px 50% }
        \\.both { float: left; shape-outside: content-box inset(1px 2px); shape-image-threshold: 0.5 }
        \\.image { float: left; shape-outside: linear-gradient(red, transparent); shape-image-threshold: 150% }
        \\.none { float: left; shape-outside: none; shape-margin: 4px }
        \\.svg { float: left; shape-outside: fill-box }
        \\.two { float: left; shape-outside: circle() linear-gradient(red, blue) }
        \\.negative { float: left; shape-outside: circle(); shape-margin: 3px; shape-margin: -3px }
    );
    defer window.deinit();
    const circle = shapeOf(&window, "circle").?;
    try testing.expectEqual(style.shape.Box.margin_box, circle.outside.shape.box);
    try testing.expectEqual(style.Distance.share(0.4), circle.outside.shape.shape.?.circle.radius.length);
    try testing.expectEqual(style.Distance{ .px = 2, .percent = 0.1 }, circle.margin);
    try testing.expectEqual(FloatShape.Corners{}, circle.corners);

    const edge = shapeOf(&window, "edge").?;
    try testing.expectEqual(.padding_box, edge.outside.shape.box);
    try testing.expectEqual(8, edge.corners.radius.top_left);
    try testing.expectEqual(style.Distance.share(0.5), edge.corners.contour.radii[1].?.x);

    const both = shapeOf(&window, "both").?;
    try testing.expectEqual(.content_box, both.outside.shape.box);
    try testing.expectEqual(2, both.outside.shape.shape.?.inset.left.px);
    // Only an image has a threshold.
    try testing.expectEqual(0, both.threshold);

    const image = shapeOf(&window, "image").?;
    try testing.expectEqual(2, image.outside.image.linear.stops.len);
    try testing.expectEqual(1, image.threshold);

    inline for (.{ "none", "svg", "two" }) |name| try testing.expectEqual(null, shapeOf(&window, name));
    try testing.expectEqual(3, shapeOf(&window, "negative").?.margin.px);
}

test "a float takes the shape of its parent where it asks for it, and a restyle keeps it" {
    var window = try examples.open(&box("outer", &.{ box("asks", &.{}), box("own", &.{}) }),
        \\.outer { float: left; shape-outside: polygon(0 0, 10px 0, 0 50%); shape-margin: 5px }
        \\.asks { float: left; shape-outside: inherit; shape-margin: inherit; width: 10px }
        \\.own { float: left; shape-margin: 5px }
        \\.asks:hover { width: 20px }
        \\.outer:hover .own { shape-outside: circle() }
    );
    defer window.deinit();
    const outer = shapeOf(&window, "outer").?;
    try testing.expectEqual(3, outer.outside.shape.shape.?.polygon.points.len);
    try testing.expectEqual(outer, shapeOf(&window, "asks").?);
    try testing.expectEqual(null, shapeOf(&window, "own"));
    const asks = examples.rect(&window, .named("asks"));
    try window.dispatch(.{ .pointer_move = .{ .x = asks.x + 1, .y = asks.y } });
    try window.frame();
    try testing.expectEqual(outer, shapeOf(&window, "asks").?);
}

test "the shape that a body declares wins over the sheet's" {
    const own: FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .circle = .{} }, .box = .content_box } }, .margin = .pixels(3) };
    var window = try examples.open(&.{ .children = &.{
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{"own"}), .float = .left, .lengths = &.{ .float_shape = &own } } },
    } }, ".own { shape-outside: inset(5px); width: 10px; height: 10px }");
    defer window.deinit();
    try testing.expectEqual(&own, shapeOf(&window, "own").?);
}

test "zoom multiplies the lengths of a float's shape, and no share of a box nor the threshold" {
    var window = try examples.open(&.{ .children = &.{ box("twice", &.{}), box("plain", &.{}), box("image", &.{}) } },
        \\.twice { zoom: 2; float: left; shape-outside: circle(10px at 25% 5px); shape-margin: calc(10% + 3px) }
        \\.plain { float: left; shape-outside: circle(20px at 25% 10px); shape-margin: calc(10% + 6px) }
        \\.image { zoom: 2; float: left; shape-outside: linear-gradient(red 4px, blue); shape-image-threshold: 0.25 }
    );
    defer window.deinit();
    try testing.expect(Style.eqlDeep(shapeOf(&window, "plain").?.*, shapeOf(&window, "twice").?.*));
    const image = shapeOf(&window, "image").?;
    try testing.expectEqual(8, image.outside.image.linear.stops[0].at.?.px);
    try testing.expectEqual(0.25, image.threshold);
}
