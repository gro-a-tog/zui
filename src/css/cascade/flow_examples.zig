//! Block flow and paint order under a style sheet (CSS 2.2 §8 to §10 and
//! Appendix E), as tests of what a user of zui sees. Each declares elements
//! in a window on the testing backend, styles it with a sheet read at run
//! time as `examples.zig` does, and reads back what the window draws.

const std = @import("std");
const testing = std.testing;
const Core = @import("../../Window.zig");
const position = @import("../../layout/position.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element named `name` with the class of that name, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

/// Whether the window's one view paints by the layers of Appendix E.
fn isLayered(window: *const TestWindow) bool {
    return position.isLayered(&window.core.views.items(.tape)[Core.root]);
}

test "a negative margin of a block takes its view to the layers of CSS 2.2 Appendix E, and one of a flex item does not" {
    const root = comptime box("root", &.{box("item", &.{})});
    const sheets = [_]struct { [:0]const u8, bool }{
        .{ ".root { display: block } .item { display: block; height: 20px; margin-top: 5px }", false },
        .{ ".root { display: block } .item { display: block; height: 20px; margin-top: -5px }", true },
        .{ ".root { display: block } .item { display: block; height: 20px; margin-block-end: calc(10% - 40px) }", true },
        .{ ".root { display: block; --pull: -5px } .item { display: block; height: 20px; margin-bottom: var(--pull) }", true },
        .{ ".root { display: flex } .item { display: block; height: 20px; margin-top: -5px }", false },
    };
    for (sheets) |sheet| {
        var window = try examples.open(&root, sheet[0]);
        defer window.deinit();
        try testing.expectEqual(sheet[1], isLayered(&window));
    }
}

test "a child inherits an inset of a static parent, on which it does nothing (CSS 2.2 §6.2.1, §9.3.2)" {
    const root = comptime box("root", &.{ box("parent", &.{box("child", &.{})}), box("share", &.{box("child", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block; width: 200px; height: 200px }
        \\.parent { display: block; top: 7px; left: 20px; height: 50px }
        \\.share { display: block; left: calc(10% + 4px); bottom: 3px; height: 50px }
        \\.child { display: block; position: relative; height: 10px; top: inherit; left: inherit; bottom: inherit }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[Core.root];
    const rects = tape.nodes.items(.rect);
    const parent = examples.find(&window, .named("parent"));
    const share = examples.find(&window, .named("share"));
    try testing.expectEqual(.{ 0, 0 }, .{ rects[parent].x, rects[parent].y });
    try testing.expectEqual(.{ 20, 7 }, .{ rects[parent + 1].x, rects[parent + 1].y });
    try testing.expectEqual(.{ 0, 50 }, .{ rects[share].x, rects[share].y });
    try testing.expectEqual(.{ 24, 47 }, .{ rects[share + 1].x, rects[share + 1].y });
}

test "a limit that is a size of content holds an absolute box that its insets stretch (css-sizing-3 §3.2, css-position-3 §4)" {
    const names = [_][]const u8{ "most", "least", "narrow", "share" };
    const root = comptime box("root", &.{ box("most", &.{box("content", &.{})}), box("least", &.{box("content", &.{})}), box("narrow", &.{box("content", &.{})}), box("share", &.{box("content", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block; position: relative; width: 200px; height: 200px }
        \\.root > * { display: block; box-sizing: content-box; position: absolute; inset: 0; padding: 3px }
        \\.most { max-height: fit-content }
        \\.root > .least { bottom: 180px; min-height: max-content }
        \\.narrow { max-width: max-content; max-height: min-content }
        \\.share { max-height: calc(50% + 1px) }
        \\.content { display: block; width: 40px; height: 60px }
    );
    defer window.deinit();
    const sizes = [_][2]f32{ .{ 200, 66 }, .{ 200, 66 }, .{ 46, 66 }, .{ 200, 107 } };
    inline for (names, sizes) |name, size| {
        const rect = examples.rect(&window, .named(name));
        try testing.expectEqual(size, .{ rect.w, rect.h });
    }
}
