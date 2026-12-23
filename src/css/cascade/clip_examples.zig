//! What `clip` cuts an element to (css-masking-1 §clip-property), as tests
//! of the decor that a sheet read at run time leaves it.

const testing = @import("std").testing;
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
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
fn shapeOf(window: *const TestWindow, id: Tape.Id) ?style.ClipPath {
    const tape = &window.core.views.items(.tape)[Core.root];
    const decor = tape.decors.items[tape.decorOf(examples.find(window, id)) orelse return null];
    return (decor.effect.clip_path orelse return null).*;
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
