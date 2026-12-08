//! `if()` of css-values-5 §if as computed-style tests, through a window
//! styled by a sheet read at run time: a `style()` test reads the
//! element's own custom properties, a `supports()` test what zui reads, and
//! a `media()` test the window, whose change restyles the value with no
//! body run, where a property declares it and where a custom property
//! does.
//!
//! Modelled on `scheme_examples.zig`, with `examples.zig`'s page.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;

fn fixed(value: f32) style.Sizing {
    return .{ .fixed = value };
}

test "a style() test of if() reads the element's own custom properties" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("compact"), .classes = classes(&.{ "compact", "box" }) } },
        .{ .box = .{ .id = .named("roomy"), .classes = classes(&.{"box"}) } },
        .{ .box = .{ .classes = classes(&.{"compact"}) }, .children = &.{
            .{ .box = .{ .id = .named("inside"), .classes = classes(&.{"box"}) } },
        } },
    } };
    var window = try open(&root,
        \\.compact { --density: compact }
        \\.box { width: if(style(--density: compact): 10px; else: 40px); height: if(style(--density): 5px; else: 7px) }
    );
    defer window.deinit();
    try testing.expectEqual(fixed(10), computed(&window, .named("compact")).width.sizing);
    try testing.expectEqual(fixed(5), computed(&window, .named("compact")).height.sizing);
    try testing.expectEqual(fixed(40), computed(&window, .named("roomy")).width.sizing);
    try testing.expectEqual(fixed(7), computed(&window, .named("roomy")).height.sizing);
    // A custom property inherits, and the test reads the inherited value.
    try testing.expectEqual(fixed(10), computed(&window, .named("inside")).width.sizing);
}

test "a supports() test of if() holds where zui reads the declaration" {
    const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) } }} };
    var window = try open(&root,
        \\.box { width: if(supports(display: grid): 30px; else: 5px); height: if(supports(display: no-such-display): 30px; else: 5px) }
    );
    defer window.deinit();
    try testing.expectEqual(fixed(30), computed(&window, .named("box")).width.sizing);
    try testing.expectEqual(fixed(5), computed(&window, .named("box")).height.sizing);
}

test "a media() test of if() follows the window with no body run" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("direct"), .classes = classes(&.{"direct"}) } },
        .{ .box = .{ .id = .named("custom"), .classes = classes(&.{"custom"}) } },
    } };
    var window = try open(&root,
        \\.root { --side: if(media(width > 600px): 100px; else: 50px) }
        \\.direct { width: if(media(width > 600px): 100px; else: 50px); height: if(media(prefers-color-scheme: dark): 9px; else: 3px) }
        \\.custom { width: var(--side) }
    );
    defer window.deinit();
    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(fixed(50), computed(&window, .named("direct")).width.sizing);
    try testing.expectEqual(fixed(50), computed(&window, .named("custom")).width.sizing);
    try testing.expectEqual(fixed(3), computed(&window, .named("direct")).height.sizing);

    try window.resize(.{ .w = 800, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(fixed(100), computed(&window, .named("direct")).width.sizing);
    try testing.expectEqual(fixed(100), computed(&window, .named("custom")).width.sizing);

    window.setDesktopPreferences(.{ .color_scheme = .dark });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(fixed(9), computed(&window, .named("direct")).height.sizing);
}

test "a sheet with no if() finds no test" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"plain"}) } }} };
    var window = try open(&root, ".plain { width: var(--w, 4px) }");
    defer window.deinit();
    try testing.expectEqual(0, window.core.styles.?.rules.tests.len);
}
