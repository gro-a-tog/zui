//! Tests of which elements a transform moves and where it turns them, read
//! from the pixels of the software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);

/// A box at (20, 20) around another, each in blue.
const Nested = struct {
    pub const Props = struct { outer: *const style.Box, inner: *const style.Box };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20) });
        defer ui.close(root);
        const outer = ui.open(props.outer.*);
        defer ui.close(outer);
        ui.close(ui.open(props.inner.*));
    }
};

fn at(window: anytype, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

fn open(comptime View: type, props: View.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, View, props, .{ .size = .{ .w = 80, .h = 80 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

fn sized(box: style.Box) style.Box {
    var result = box;
    result.width = .{ .fixed = 20 };
    result.height = .{ .fixed = 20 };
    result.background = blue;
    return result;
}

test "an element whose transform has no inverse shows nothing, nor does what is inside it" {
    const flat: style.Box = sized(.{ .transform = .scaling(.{ .x = 1, .y = 1, .z = 0 }) });
    const lifted: style.Box = sized(.{ .transform = .translation(.{ .x = 0, .y = 0, .z = 1 }) });
    const plain: style.Box = sized(.{});
    for ([_][2]style.Box{ .{ flat, plain }, .{ flat, lifted }, .{ flat.with(.{ .transform_style = .preserve_3d }), lifted } }) |pair| {
        var window = try open(Nested, .{ .outer = &pair[0], .inner = &pair[1] });
        defer window.deinit();
        try testing.expectEqual(white, at(&window, 30, 30));
    }
    var window = try open(Nested, .{ .outer = &lifted, .inner = &flat.with(.{ .background = red }) });
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 30, 30));
}

test "an element that an effect draws as a group flattens what is inside it, whatever its transform-style" {
    // The turn of the inner box undoes that of the outer one only in one 3D
    // space, and flat, the outer box is seen from its edge.
    const inner = sized(.{ .transform = .rotationX(-std.math.pi / 2.0) });
    const outer: style.Box = .{ .transform = .rotationX(std.math.pi / 2.0), .transform_style = .preserve_3d };
    for ([_]style.Box{ outer, outer.with(.{ .filter = &.{.{ .brightness = 1 }} }), outer.with(.{ .blend = .isolate }) }, [_]Color{ blue, white, white }) |box, color| {
        var window = try open(Nested, .{ .outer = &box, .inner = &inner });
        defer window.deinit();
        try testing.expectEqual(color, at(&window, 30, 30));
    }
}

/// A blue box in a 3D space, which stands in a box that a transform moves.
const Spaced = struct {
    pub const Props = struct { around: *const style.Box, inner: *const style.Box };

    pub fn render(_: *Spaced, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20) });
        defer ui.close(root);
        const around = ui.open(props.around.*);
        defer ui.close(around);
        const space = ui.open(.{ .transform = .rotationX(std.math.pi / 2.0), .transform_style = .preserve_3d });
        defer ui.close(space);
        ui.close(ui.open(props.inner.*));
    }
};

test "a plane turns in the 3D space around it where that space is drawn flat into another plane" {
    // The turn of the box undoes that of its space, which alone is seen from
    // its edge.
    const inner = sized(.{ .transform = .rotationX(-std.math.pi / 2.0) });
    for ([_]style.Box{ .{}, .{ .transform = .rotationZ(std.math.pi) } }) |around| {
        var window = try open(Spaced, .{ .around = &around, .inner = &inner });
        defer window.deinit();
        try testing.expectEqual(blue, at(&window, 30, 30));
    }
}

test "a transform turns about an origin of a share of the box and a length" {
    // A half turn about (40, 20), which is 50% and 10px across the box and
    // its top edge.
    const lengths: style.Lengths = .{ .transform_origin = &.{ .x = .{ .distance = .{ .px = 10, .percent = 0.5 } }, .y = .{} } };
    const outer: style.Box = sized(.{ .transform = .rotationZ(std.math.pi), .transform_origin = .{ .x = 0.5, .y = 0 }, .lengths = &lengths });
    var window = try open(Nested, .{ .outer = &outer, .inner = &.{} });
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 42, 18));
    try testing.expectEqual(blue, at(&window, 58, 2));
    try testing.expectEqual(white, at(&window, 38, 18));
    try testing.expectEqual(white, at(&window, 42, 22));
}

test "a perspective is seen from an origin of a length" {
    // Twice as far from the viewer as the plane it is seen through, so half
    // as large, about (30, 20).
    const lengths: style.Lengths = .{ .perspective_origin = &.{ .x = .pixels(10), .y = .{} } };
    const outer: style.Box = .{ .width = .fill, .height = .fill, .perspective = 100, .perspective_origin = .{ .x = 0, .y = 0 }, .lengths = &lengths };
    const inner: style.Box = sized(.{ .transform = .translation(.{ .x = 0, .y = 0, .z = -100 }) });
    var window = try open(Nested, .{ .outer = &outer, .inner = &inner });
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 26, 22));
    try testing.expectEqual(blue, at(&window, 34, 28));
    try testing.expectEqual(white, at(&window, 24, 22));
    try testing.expectEqual(white, at(&window, 26, 31));
}

/// A line of letters 10 wide, all but the first and the last in a box that
/// turns by a quarter.
const Turned = struct {
    pub const Props = struct { display: style.Display };

    pub fn render(_: *Turned, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20) });
        defer ui.close(root);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        const line: style.Text = .{ .size = 20, .line_height = 20, .color = .transparent };
        ui.write("a", line);
        {
            const box = ui.open(.{ .display = props.display, .background = blue, .transform = .rotationZ(std.math.pi / 2.0) });
            defer ui.close(box);
            ui.write("bbb", line);
        }
        ui.write("a", line);
    }
};

test "no transform applies to an inline box, and one does to an atomic inline" {
    // The box is 30 by 20 around (45, 30).
    for ([_]style.Display{ .@"inline", .inline_block }, [_][2]Color{ .{ blue, white }, .{ white, blue } }) |display, ends| {
        var window = try open(Turned, .{ .display = display });
        defer window.deinit();
        try testing.expectEqual(ends[0], at(&window, 32, 30));
        try testing.expectEqual(ends[1], at(&window, 45, 17));
    }
}

/// A blue box moved 20 to the right, in an element of a paragraph that
/// would share its 3D space and turn it if it could be transformed.
const Held = struct {
    pub const Props = struct { display: style.Display };

    pub fn render(_: *Held, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20) });
        defer ui.close(root);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        const holder = ui.open(.{ .display = props.display, .transform_style = .preserve_3d, .transform = .rotationX(std.math.pi / 2.0), .perspective = 10 });
        defer ui.close(holder);
        ui.close(ui.open(sized(.{ .display = .inline_block, .transform = .translation(.{ .x = 20, .y = 0, .z = -10 }) })));
    }
};

test "an inline box and an element that makes no box share no 3D space and no perspective with what they hold" {
    for ([_]style.Display{ .@"inline", .contents }) |display| {
        var window = try open(Held, .{ .display = display });
        defer window.deinit();
        try testing.expectEqual(white, at(&window, 30, 30));
        try testing.expectEqual(blue, at(&window, 41, 30));
        try testing.expectEqual(blue, at(&window, 59, 30));
    }
}

/// Two boxes in flow at one place beside a box with a plane, which share a
/// 3D space: the blue one paints on top by the order of CSS 2.2 Appendix E,
/// though it comes first.
const Reordered = struct {
    pub const Props = struct { how: enum { layers, float, order } };

    pub fn render(_: *Reordered, ui: *Ui, props: Props) !void {
        const is_items = props.how == .order;
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20), .display = if (is_items) .flex else .block, .direction = .column, .transform_style = .preserve_3d });
        defer ui.close(root);
        const pulled: style.Margin = .{ .top = .{ .fixed = if (is_items) -40 else -20 } };
        if (props.how == .layers) {
            const line = ui.openParagraph(sized(.{ .display = .block }).with(.{ .background = red }), .{});
            defer ui.closeParagraph(line);
            ui.close(ui.open(sized(.{ .display = .inline_block })));
        } else {
            ui.close(ui.open(sized(.{ .display = .block, .order = if (is_items) 1 else 0, .margin = if (is_items) pulled else .{}, .float = if (props.how == .float) .left else .none })));
        }
        ui.close(ui.open(sized(.{ .display = .block, .margin = if (props.how == .layers) pulled else .{} }).with(.{ .background = red })));
        ui.close(ui.open(sized(.{ .display = .block, .transform = .translation(.{ .x = 40, .y = 0, .z = -10 }) })));
    }
};

test "a view with a plane paints what is in flow in the order that it has with none" {
    for ([_]@FieldType(Reordered.Props, "how"){ .layers, .float, .order }) |how| {
        var window = try open(Reordered, .{ .how = how });
        defer window.deinit();
        errdefer std.log.err("{t}", .{how});
        try testing.expectEqual(blue, at(&window, 30, 30));
    }
}

/// Boxes of one size at one place in one 3D space, the last on top.
const Stacked = struct {
    pub const Props = struct { boxes: []const style.Box };

    pub fn render(_: *Stacked, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20) });
        defer ui.close(root);
        const space = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .position = .relative, .transform_style = .preserve_3d });
        defer ui.close(space);
        for (props.boxes) |box| ui.close(ui.open(sized(box).with(.{ .position = .absolute, .inset = &style.Inset.zero, .background = box.background })));
    }
};

test "a 3D element with no transform goes over the planes painted before it at the same depth" {
    const plain: style.Box = .{ .background = red };
    const flat: style.Box = .{ .background = red, .transform = .translation(.{ .x = 0, .y = 0, .z = 0 }) };
    const turned: style.Box = .{ .background = red, .transform = .rotationZ(std.math.pi) };
    const spatial: style.Box = .{ .background = red, .transform_style = .preserve_3d };
    const cases = [_][]const style.Box{
        &.{ flat, spatial.with(.{ .background = blue }) },
        &.{ spatial, flat, spatial.with(.{ .background = blue }) },
        &.{ spatial, flat, spatial, flat.with(.{ .background = blue }) },
        &.{ turned, flat.with(.{ .background = blue }) },
        // Without a plane before it, it stays in the plane around it, where
        // an element of no 3D space goes over it.
        &.{ spatial, plain.with(.{ .background = blue }) },
    };
    for (cases) |boxes| {
        var window = try open(Stacked, .{ .boxes = boxes });
        defer window.deinit();
        try testing.expectEqual(blue, at(&window, 30, 30));
    }
    // One further from the viewer stays behind.
    var window = try open(Stacked, .{ .boxes = &.{ flat.with(.{ .background = blue, .transform = .translation(.{ .x = 0, .y = 0, .z = 5 }) }), spatial } });
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 30, 30));
}

/// A blue box in one or two others, by the classes `outer`, `middle` and
/// `inner`.
const Classed = struct {
    pub const Props = struct { middle: ?style.Display };

    pub fn render(_: *Classed, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(20) });
        defer ui.close(root);
        const outer = ui.open(.{ .classes = &.{.named("outer")} });
        defer ui.close(outer);
        const middle = if (props.middle) |display| ui.open(.{ .display = display }) else null;
        defer if (middle) |holder| ui.close(holder);
        ui.close(ui.open(sized(.{ .classes = &.{.named("inner")} })));
    }
};

test "an element that makes no box leaves the 3D space of its parent to what it holds (css-display-3 §2.5)" {
    for ([_]?style.Display{ null, .contents, .flex }, [_]Color{ blue, blue, white }) |middle, color| {
        var window = try open(Classed, .{ .middle = middle });
        defer window.deinit();
        try window.setSheet(".outer { transform: rotateX(90deg); transform-style: preserve-3d } .inner { transform: rotateX(-90deg) }", null);
        try window.frame();
        try testing.expectEqual(color, at(&window, 30, 30));
    }
}

test "an element that will take a transform has a side of its own in a 3D space (css-will-change-1 §3)" {
    for ([_][:0]const u8{
        ".outer { transform: rotateY(180deg); transform-style: preserve-3d; backface-visibility: hidden } .inner { will-change: transform }",
        ".outer { transform: rotateY(180deg); transform-style: preserve-3d; backface-visibility: hidden } .inner { will-change: opacity }",
    }, [_]Color{ blue, white }) |sheet, color| {
        var window = try open(Classed, .{ .middle = null });
        defer window.deinit();
        try window.setSheet(sheet, null);
        try window.frame();
        try testing.expectEqual(color, at(&window, 30, 30));
    }
}
