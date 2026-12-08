//! The spacing and the case of text, as tests of what a user of zui sees:
//! elements declared in a window on the testing backend, styled by a sheet
//! read at run time, and where layout put their texts. A unitless
//! `line-height` (CSS 2.2 §10.8.1), `letter-spacing` and `word-spacing`
//! (css-text-3 §8), `text-indent` (§8.1), `tab-size` (§4.2) and
//! `text-transform` (§2.1).

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const classes = examples.classes;
const Element = examples.Element;

test "a unitless line height inherits as the number and multiplies each text's own font size" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("small"), .classes = classes(&.{"small"}) }, .text = "a" },
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "b" },
    } };
    var window = try examples.open(&root, ".outer { font-size: 10px; line-height: 2 } .small { font-size: 12px } .large { font-size: 30px }");
    defer window.deinit();
    // Each text is one row as tall as its line height: twice its own size,
    // and not twice the outer element's 10 pixels.
    try testing.expectEqual(24, examples.rect(&window, .named("small")).h);
    try testing.expectEqual(60, examples.rect(&window, .named("large")).h);
}

test "a percentage line height computes to a length on its element, which the texts inside inherit" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "b" },
    } };
    var window = try examples.open(&root, ".outer { font-size: 10px; line-height: 200% } .large { font-size: 30px }");
    defer window.deinit();
    try testing.expectEqual(20, examples.rect(&window, .named("large")).h);
}
