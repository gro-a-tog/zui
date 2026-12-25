//! `ex`, `cap`, `ch`, `ic` and `lh` measure each element's own font (css-values-4
//! §font-relative-lengths): the cascade notes a font it has not measured, and
//! the window measures it before layout and restyles with no body. The
//! testing stack gives every font the same proportions, so these tests read
//! what was noted and measured, and reference pages compare real fonts.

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

test "an element's ch measures the 0 of its own font, and rch the root's" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"mono"}) } },
        .{ .box = .{ .classes = classes(&.{"root"}) } },
    } };
    var window = try open(&root,
        \\.mono { font-family: monospace; width: 22ch }
        \\.root { font-family: monospace; width: 2rch }
    );
    defer window.deinit();
    const styles = window.core.styles.?;
    try testing.expect(styles.rules.has_font_metrics);
    // The root's font is the window's, which needs no measure of its own.
    try testing.expectEqual(1, styles.fonts.list.items.len);
    try testing.expectEqual(text.Font{ .family = .mono }, styles.fonts.list.items[0].font);
    try testing.expect(styles.fonts.list.items[0].is_measured);
    try testing.expectEqual(window.core.font_proportions.?.zero_advance, styles.fonts.list.items[0].proportions.?.zero_advance);
}

test "an element's ex and ic measure its own font, and only ic has the window measure a 水" {
    const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("mono"), .classes = classes(&.{"mono"}) } }} };
    var window = try open(&root, ".mono { font: 20px monospace; width: 2ex }");
    defer window.deinit();
    const measured = window.core.styles.?.fonts.list.items;
    try testing.expectEqual(1, measured.len);
    try testing.expectEqual(null, measured[0].proportions.?.water_advance);
    try testing.expectEqual(null, window.core.font_proportions.?.water_advance);

    // The testing stack draws every character half an em wide, and 1ic is
    // an em only where no face has the character.
    try window.setSheet(".mono { font: 20px monospace; width: 2ic }", null);
    try window.frame();
    try testing.expectEqual(0.5, window.core.styles.?.fonts.list.items[0].proportions.?.water_advance);
    try testing.expectEqual(0.5, window.core.font_proportions.?.water_advance);
    try testing.expectEqual(20, examples.rect(&window, .named("mono")).w);
}

test "an element's ex measures the face that its style and its axes choose" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{ "mono", "slanted" }) } },
        .{ .box = .{ .classes = classes(&.{ "mono", "narrow" }) }, .children = &.{.{ .box = .{ .classes = classes(&.{"inner"}) } }} },
    } };
    var window = try open(&root,
        \\.mono { font-family: monospace; width: 2ex; letter-spacing: 1px }
        \\.slanted { font-style: italic }
        \\.narrow { font-variation-settings: "wdth" 75 }
        \\.inner { width: 2ex }
    );
    defer window.deinit();
    const measured = window.core.styles.?.fonts.list.items;
    try testing.expectEqual(2, measured.len);
    try testing.expectEqual(text.Font{ .family = .mono, .italic = true }, measured[0].font);
    try testing.expect(measured[0].variant.isNone());
    // The inner element inherits the face with the axis.
    try testing.expectEqual(text.Font{ .family = .mono }, measured[1].font);
    try testing.expect(measured[1].variant.variations != .none);
    try testing.expectEqual(measured[1].variant, measured[1].variant.faceOnly());
}

test "an element's ex measures its own font, and rex the root's" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"mono"}) } },
        .{ .box = .{ .classes = classes(&.{"root"}) } },
    } };
    var window = try open(&root,
        \\.mono { font-family: monospace; border-left: 2ex solid }
        \\.root { font-family: monospace; width: 2rex }
    );
    defer window.deinit();
    const styles = window.core.styles.?;
    try testing.expect(styles.rules.has_font_metrics);
    try testing.expectEqual(1, styles.fonts.list.items.len);
    try testing.expectEqual(text.Font{ .family = .mono }, styles.fonts.list.items[0].font);
    try testing.expectEqual(0.5, styles.fonts.list.items[0].proportions.?.x_height);
}

test "a sheet that measures no font with cap or lh resolves no font early" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"em"}) } }} };
    var window = try open(&root, ".em { width: 2em; font-family: monospace }");
    defer window.deinit();
    try testing.expect(!window.core.styles.?.rules.has_font_metrics);
    try testing.expectEqual(0, window.core.styles.?.fonts.list.items.len);
}
