//! What `clip` cuts an element to (css-masking-1 §clip-property), as tests
//! of the decor that a sheet read at run time leaves it.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const hit = @import("../../hit.zig");
const Point = @import("../../geometry.zig").Point;
const Rect = @import("../../geometry.zig").Rect;
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const open = examples.open;

/// A root with one child of each class of `names`, whose id is its name.
fn boxes(comptime names: []const []const u8) Element {
    comptime var children: [names.len]Element = undefined;
    inline for (&children, names) |*child, name| child.* = .{ .box = .{ .id = .named(name), .classes = classes(&.{ "box", name }) } };
    const all = children;
    return .{ .children = &all };
}

/// The shape that cuts the element named `id`, or null for none.
fn shapeOf(window: *const TestWindow, id: Tape.Id) ?style.Shape {
    const tape = &window.core.views.items(.tape)[Core.root];
    const decor = tape.decors.items[tape.decorOf(examples.find(window, id)) orelse return null];
    return (decor.effect.clip_path orelse return null).shape;
}

test "clip cuts an absolutely positioned element to the rectangle from its top left corner (css-masking-1 §clip-property)" {
    const root = comptime boxes(&.{ "commas", "spaces", "auto", "fixed", "static", "relative", "path", "none" });
    var window = try open(&root,
        \\.box { position: absolute; width: 100px; height: 50px }
        \\.commas { clip: rect(1px, 20px, 30px, -4px) }
        \\.spaces { clip: RECT(1px 20px 30px auto) }
        \\.auto { clip: rect(auto, auto, 10px, 2px) }
        \\.fixed { position: fixed; clip: rect(0, 1in, 0, 0) }
        \\.static { position: static; clip: rect(0, 0, 0, 0) }
        \\.relative { position: relative; clip: rect(0, 0, 0, 0) }
        \\.path { clip: rect(0, 0, 0, 0); clip-path: circle(4px) }
        \\.none { clip: rect(0, 0, 0, 0); clip: auto }
    );
    defer window.deinit();
    const commas = shapeOf(&window, .named("commas")).?.inset;
    try testing.expectEqual(1, commas.top.resolve(50));
    try testing.expectEqual(80, commas.right.resolve(100));
    try testing.expectEqual(20, commas.bottom.resolve(50));
    try testing.expectEqual(-4, commas.left.resolve(100));
    try testing.expectEqual(0, shapeOf(&window, .named("spaces")).?.inset.left.resolve(100));
    const auto = shapeOf(&window, .named("auto")).?.inset;
    try testing.expectEqual(0, auto.top.resolve(50));
    try testing.expectEqual(0, auto.right.resolve(100));
    try testing.expectEqual(40, auto.bottom.resolve(50));
    try testing.expectEqual(4, shapeOf(&window, .named("fixed")).?.inset.right.resolve(100));
    try testing.expectEqual(null, shapeOf(&window, .named("static")));
    try testing.expectEqual(null, shapeOf(&window, .named("relative")));
    try testing.expect(shapeOf(&window, .named("path")).? == .circle);
    try testing.expectEqual(null, shapeOf(&window, .named("none")));
}

test "a value of clip that CSS drops leaves the rule below it (css-masking-1 §clip-property)" {
    const root = comptime boxes(&.{ "mixed", "three", "five", "percent", "bare" });
    var window = try open(&root,
        \\.box { position: absolute; width: 100px; height: 50px; clip: rect(7px, auto, auto, auto) }
        \\.mixed { clip: rect(0, 0 0, 0) }
        \\.three { clip: rect(0, 0, 0) }
        \\.five { clip: rect(0, 0, 0, 0, 0) }
        \\.percent { clip: rect(10%, 0, 0, 0) }
        \\.bare { clip: 0 }
    );
    defer window.deinit();
    inline for (.{ "mixed", "three", "five", "percent", "bare" }) |name| {
        try testing.expectEqual(7, shapeOf(&window, .named(name)).?.inset.top.resolve(50));
    }
}

test "clip inherits from an element that it cuts nothing of, and no clip path does (css-cascade-5 §inherit)" {
    const inner: Element = .{ .box = .{ .id = .named("inner"), .classes = classes(&.{ "box", "inner" }) } };
    const path: Element = .{ .box = .{ .id = .named("path"), .classes = classes(&.{ "box", "path" }) } };
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"static"}) }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"inherits"}) }, .children = &.{inner} },
        } },
        .{ .box = .{ .classes = classes(&.{ "box", "static" }) }, .children = &.{path} },
    } };
    var window = try open(&root,
        \\.box { position: absolute; width: 100px; height: 50px }
        \\.static { font-size: 10px; clip: rect(1em, auto, auto, 3px) }
        \\.inherits { clip: inherit }
        \\.inner { font-size: 20px; clip: inherit }
        \\.path { clip-path: inherit }
    );
    defer window.deinit();
    const inherited = shapeOf(&window, .named("inner")).?.inset;
    try testing.expectEqual(10, inherited.top.resolve(50));
    try testing.expectEqual(3, inherited.left.resolve(100));
    try testing.expectEqual(null, shapeOf(&window, .named("path")));
}

/// The boxes that a test of what `clip` cuts puts over each other: `cut`
/// with `held` inside it, then `over`.
const pile: Element = .{ .children = &.{
    .{ .box = .{ .id = .named("cut"), .clickable = true, .classes = classes(&.{ "box", "cut" }) }, .children = &.{
        .{ .box = .{ .id = .named("held"), .clickable = true, .classes = classes(&.{ "box", "held" }) } },
    } },
    .{ .box = .{ .id = .named("over"), .clickable = true, .classes = classes(&.{ "box", "over" }) } },
} };

/// Expects the pile to draw `cut`, `held` and `over` in the order of
/// `names`, the first two cut to `shown`.
fn expectPile(window: *const TestWindow, comptime names: []const []const u8, shown: Rect) !void {
    const drawn = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(drawn);
    try testing.expectEqual(names.len, drawn.len);
    inline for (names, 0..) |name, i| {
        errdefer std.debug.print("drawn at {d}, not {s}\n", .{ i, name });
        const whole = drawn[i].record.rect;
        try testing.expectEqual(examples.rect(window, .named(name)), whole);
        try testing.expectEqual(if (comptime std.mem.eql(u8, name, "over")) whole else shown, drawn[i].shown());
    }
}

test "clip cuts what an element holds and makes no stacking context (css-masking-1 §clip-property)" {
    var window = try open(&pile,
        \\.box { position: absolute; top: 0; left: 0; width: 100px; height: 100px; background: #112233 }
        \\.cut { clip: rect(10px, 50px, 60px, 20px) }
        \\.held { z-index: 1 }
    );
    defer window.deinit();
    try expectPile(&window, &.{ "cut", "over", "held" }, .{ .x = 20, .y = 10, .w = 30, .h = 50 });
    const targets = window.core.views.items(.tape)[Core.root].targets.items;
    const inside = hit.find(&window.core, .{ .x = 30, .y = 30 }, .{ .clickable = true }).?;
    try testing.expectEqual(examples.find(&window, .named("held")), targets[inside.target].node);
    const outside = hit.find(&window.core, .{ .x = 70, .y = 70 }, .{ .clickable = true }).?;
    try testing.expectEqual(examples.find(&window, .named("over")), targets[outside.target].node);
}

test "clip cuts an element that a level makes a stacking context, and a fixed one inside it (css-masking-1 §clip-property)" {
    inline for (.{ ".cut { z-index: 0 }", ".held { position: fixed }", ".held { position: static }" }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var window = try open(&pile, ".box { position: absolute; top: 0; left: 0; width: 100px; height: 100px; background: #112233 }" ++
            " .cut { clip: rect(auto, 50px, auto, auto) } " ++ sheet);
        defer window.deinit();
        try expectPile(&window, &.{ "cut", "held", "over" }, .{ .w = 50, .h = 100 });
    }
}

/// Two boxes over each other, the second with a box inside it.
const covered: Element = .{ .children = &.{
    .{ .box = .{ .id = .named("under"), .clickable = true, .classes = classes(&.{"under"}) } },
    .{ .box = .{ .id = .named("cut"), .clickable = true, .classes = classes(&.{"cut"}) }, .children = &.{
        .{ .box = .{ .id = .named("held"), .clickable = true, .classes = classes(&.{"held"}) } },
    } },
} };

test "a clip path lets the pointer through where it cuts an element and what is inside it (css-masking-1 §the-clip-path)" {
    const Case = struct { []const u8, Tape.Id, Point };
    const cases = [_]Case{
        .{ "", .named("held"), .{ .x = 15, .y = 15 } },
        .{ ".cut { clip-path: circle(40px) }", .named("under"), .{ .x = 15, .y = 15 } },
        .{ ".cut { clip-path: circle(40px) }", .named("held"), .{ .x = 35, .y = 35 } },
        .{ ".cut { clip-path: circle(40px) }", .named("cut"), .{ .x = 75, .y = 75 } },
        .{ ".cut { clip-path: polygon(evenodd, 0 0, 100% 0, 100% 100%, 0 100%, 0 0, 30px 30px, 70px 30px, 70px 70px, 30px 70px, 30px 30px) }", .named("under"), .{ .x = 40, .y = 40 } },
        .{ ".cut { border: 10px solid; box-sizing: border-box; border-radius: 40px; clip-path: padding-box }", .named("under"), .{ .x = 5, .y = 50 } },
        .{ ".held { clip-path: inset(20px) }", .named("cut"), .{ .x = 15, .y = 15 } },
        .{ ".cut { transform: translate(20px, 0); clip-path: inset(10px) }", .named("under"), .{ .x = 25, .y = 50 } },
        .{ ".cut { transform: translate(20px, 0); clip-path: inset(10px) }", .named("held"), .{ .x = 35, .y = 50 } },
        .{ ".cut { clip-path: inset(10px) } .held { transform: translate(-9px, 0) }", .named("under"), .{ .x = 5, .y = 50 } },
    };
    for (cases) |case| for ([_][]const u8{ "", " .cut { position: relative }" }) |position| {
        const sheet, const id, const point = case;
        errdefer std.debug.print("{s}{s}\n", .{ sheet, position });
        var buffer: [600]u8 = undefined;
        var window = try open(&covered, try std.fmt.bufPrint(&buffer, ".under, .cut {{ width: 100px; height: 100px }} .cut {{ margin-top: -100px }} .held {{ width: 60px; height: 60px }} {s}{s}", .{ sheet, position }));
        defer window.deinit();
        const targets = window.core.views.items(.tape)[Core.root].targets.items;
        const found = hit.find(&window.core, point, .{ .clickable = true }).?;
        try testing.expectEqual(examples.find(&window, id), targets[found.target].node);
    };
}
