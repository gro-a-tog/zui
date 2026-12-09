//! `cap` and `lh` measure each element's own font (css-values-4
//! §font-relative-lengths), which only the text stack can measure: the
//! cascade notes a font it has not measured, and the window measures it
//! before layout and restyles with no body. The testing stack gives every
//! font the same proportions, so these tests read what the cascade noted
//! and measured, and `tests/reftest/units-cap-lh` compares the lengths
//! with WebKit's in two real fonts.
//!
//! Modelled on `scheme_examples.zig`, with `examples.zig`'s page.

const std = @import("std");
const testing = std.testing;
const text = @import("../../text.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const open = examples.open;

test "an element's cap measures its own font, which the window measures once" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"mono"}) } },
        .{ .box = .{ .classes = classes(&.{"mono"}) } },
        .{ .box = .{ .classes = classes(&.{"plain"}) } },
    } };
    var window = try open(&root,
        \\.mono { font-family: monospace; width: 2cap }
        \\.plain { width: 2cap }
    );
    defer window.deinit();
    const styles = window.core.styles.?;
    try testing.expect(styles.rules.has_font_metrics);
    // The window's own font needs no measure of its own.
    try testing.expectEqual(1, styles.fonts.list.items.len);
    try testing.expectEqual(text.Font{ .family = .mono }, styles.fonts.list.items[0].font);
    try testing.expect(styles.fonts.list.items[0].is_measured);
    try testing.expect(!styles.fonts.is_wanting);
    // A later frame measures nothing again and runs no body.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, styles.fonts.list.items.len);
}

test "a sheet that measures no font with cap or lh resolves no font early" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"em"}) } }} };
    var window = try open(&root, ".em { width: 2em; font-family: monospace }");
    defer window.deinit();
    try testing.expect(!window.core.styles.?.rules.has_font_metrics);
    try testing.expectEqual(0, window.core.styles.?.fonts.list.items.len);
}
