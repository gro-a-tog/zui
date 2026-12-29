//! `ex`, `cap`, `ch`, `ic` and `lh` measure each element's own font (css-values-4
//! §font-relative-lengths): the cascade notes a font it has not measured, and
//! the window measures it before layout and restyles with no body. The
//! testing stack gives every font the same proportions, so these tests read
//! what was noted and measured, and reference pages compare real fonts.

const std = @import("std");
const testing = std.testing;
const text = @import("../../text.zig");
const Tape = @import("../../Tape.zig");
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

test "an element's ch is the advance of an upright 0 down a vertical line where its text stands upright (css-values-4 6.1.4)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("upright"), .classes = classes(&.{ "text", "upright" }) } },
        .{ .box = .{ .id = .named("mixed"), .classes = classes(&.{"text"}) } },
        .{ .box = .{ .id = .named("sideways"), .classes = classes(&.{ "text", "upright", "sideways" }) } },
    } };
    var window = try open(&root,
        \\.text { font-size: 20px; writing-mode: vertical-rl; height: 2ch }
        \\.upright { text-orientation: upright }
        \\.sideways { writing-mode: sideways-rl }
    );
    defer window.deinit();
    try testing.expectEqual(40, examples.rect(&window, .named("upright")).h);
    try testing.expectEqual(20, examples.rect(&window, .named("mixed")).h);
    try testing.expectEqual(20, examples.rect(&window, .named("sideways")).h);
}

test "an element's ic is the advance of 水 along its line (css-values-4 6.1.1)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("mixed"), .classes = classes(&.{"text"}) } },
        .{ .box = .{ .id = .named("upright"), .classes = classes(&.{ "text", "upright" }) } },
        .{ .box = .{ .id = .named("turned"), .classes = classes(&.{ "text", "turned" }) } },
        .{ .box = .{ .id = .named("sideways"), .classes = classes(&.{ "text", "sideways" }) } },
    } };
    var window = try open(&root,
        \\.text { font-size: 20px; writing-mode: vertical-lr; height: 2ic }
        \\.upright { text-orientation: upright }
        \\.turned { text-orientation: sideways }
        \\.sideways { writing-mode: sideways-lr }
    );
    defer window.deinit();
    try testing.expectEqual(40, examples.rect(&window, .named("mixed")).h);
    try testing.expectEqual(40, examples.rect(&window, .named("upright")).h);
    try testing.expectEqual(20, examples.rect(&window, .named("turned")).h);
    try testing.expectEqual(20, examples.rect(&window, .named("sideways")).h);
}

test "rcap and rlh measure the font that the root's rule gives it" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"plain"}) } }} };
    for ([_][:0]const u8{
        ":root { font-family: monospace } .plain { width: 2rcap }",
        ":root { font-family: monospace } .plain { width: 2rlh }",
    }) |sheet| {
        var window = try open(&root, sheet);
        defer window.deinit();
        const measured = window.core.styles.?.fonts.list.items;
        try testing.expectEqual(1, measured.len);
        try testing.expectEqual(text.Font{ .family = .mono }, measured[0].font);
        try testing.expect(measured[0].is_measured);
    }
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

test "an ic in a custom property that only keyframes declare has the window measure a 水" {
    const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("mono"), .classes = classes(&.{"mono"}) } }} };
    var window = try open(&root,
        \\@keyframes widen { from, to { --w: 4ic } }
        \\.mono { font: 20px monospace; width: var(--w); animation: widen 1s }
    );
    defer window.deinit();
    try testing.expectEqual(40, examples.rect(&window, .named("mono")).w);
}

test "an ic that only a starting style declares has the window measure a 水" {
    const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("mono"), .classes = classes(&.{"mono"}) } }} };
    var window = try open(&root,
        \\.mono { font: 20px monospace; width: 200px; transition: width 4000s linear -1000s }
        \\@starting-style { .mono { width: 4ic } }
    );
    defer window.deinit();
    // A quarter of the way from 40 px.
    try testing.expectEqual(80, examples.rect(&window, .named("mono")).w);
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

test "a ch in keyframes measures the face that the element's variant chooses" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"moving"}) } }} };
    var window = try open(&root,
        \\.moving { font-family: monospace; font-stretch: condensed; animation: go 1s infinite }
        \\@keyframes go { from { transform: translateX(2ch) } }
    );
    defer window.deinit();
    const measured = window.core.styles.?.fonts.list.items;
    try testing.expectEqual(1, measured.len);
    try testing.expectEqual(text.Font{ .family = .mono }, measured[0].font);
    try testing.expectEqual(.condensed, measured[0].variant.stretch);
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

test "font-size-adjust takes the aspect of the metric it names, and from-font that of the element's own font" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("number"), .classes = classes(&.{"number"}) }, .text = "a" },
        .{ .box = .{ .id = .named("ch"), .classes = classes(&.{"ch"}) }, .text = "a" },
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{"own"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
        } },
        .{ .box = .{ .id = .named("invalid"), .classes = classes(&.{"invalid"}) }, .text = "a" },
    } };
    var window = try open(&root,
        \\.root { font-size-adjust: none }
        \\.number { font-size-adjust: calc(3 / 4) }
        \\.ch { font-size-adjust: ch-width 0.4 }
        \\.own { font-family: monospace; font-size-adjust: cap-height from-font; width: 2ex }
        \\.inner { font-family: serif }
        \\.invalid { font-size-adjust: 0.5 ex-height; font-size-adjust: -1; font-size-adjust: from-font 2 }
    );
    defer window.deinit();
    const cap_height = window.core.font_proportions.?.cap_height;
    try testing.expect(cap_height != 0.5);
    for ([_]struct { Tape.Id, text.SizeAdjust }{
        .{ .named("number"), .of(.ex_height, 0.75) },
        .{ .named("ch"), .of(.ch_width, 0.4) },
        // The number inherits, not the keyword.
        .{ .named("inner"), .of(.cap_height, @floatCast(cap_height)) },
        .{ .named("invalid"), .none },
    }) |expected| try testing.expectEqual(expected[1], window.core.groups.spacingOf(examples.inherited(&window, expected[0]).spacing).variant.size_adjust);
    // What `from-font` measured is the face at its own size, and what `ex`
    // did is the adjusted one.
    const measured = window.core.styles.?.fonts.list.items;
    try testing.expectEqual(2, measured.len);
    try testing.expect(measured[0].variant.size_adjust.isNone());
    try testing.expectEqual(text.SizeAdjust.Metric.cap_height, measured[1].variant.size_adjust.metric);
}

test "a sheet that measures no font with cap or lh resolves no font early" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"em"}) } }} };
    var window = try open(&root, ".em { width: 2em; font-family: monospace }");
    defer window.deinit();
    try testing.expect(!window.core.styles.?.rules.has_font_metrics);
    try testing.expectEqual(0, window.core.styles.?.fonts.list.items.len);
}
