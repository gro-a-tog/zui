//! The cascade of what lane css-selectors adds: the declarations straight
//! inside `@scope`, layers past the old limit, `@import`, `@custom-media`
//! and the importance of an element's own `cursor`, each checked by the
//! style an element computes, with the section of the specification it
//! follows.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const Edges = geometry.Edges;

/// A card that holds a title and a content element with a title of its
/// own, and a title outside the card.
const scoped: Element = .{ .children = &.{
    .{ .box = .{ .id = .named("card"), .classes = examples.classes(&.{"card"}) }, .children = &.{
        .{ .box = .{ .id = .named("title"), .classes = examples.classes(&.{"title"}) } },
        .{ .box = .{ .id = .named("content"), .classes = examples.classes(&.{"content"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{ "card", "title" }) } },
        } },
    } },
    .{ .box = .{ .id = .named("outside"), .classes = examples.classes(&.{"title"}) } },
} };

test "the declarations straight inside @scope apply to each scoping root as :where(:scope) (css-cascade-6 §scoped-declarations)" {
    var window = try examples.open(&scoped,
        \\@scope (.card) to (.content) {
        \\  padding: 5px;
        \\  .title { margin: 1px }
        \\  gap: 3px;
        \\}
        \\.card { padding: 2px }
    );
    defer window.deinit();
    // Their specificity is zero, and their scope proximity is the root's
    // own, so a later rule of no scope loses to them and one of any
    // specificity wins.
    try testing.expectEqual(Edges.all(2), examples.computed(&window, .named("card")).padding);
    try testing.expectEqual(3, examples.computed(&window, .named("card")).row_gap.px);
    // A scoping root inside a limit is a root still.
    try testing.expectEqual(3, examples.computed(&window, .named("inner")).row_gap.px);
    try testing.expectEqual(0, examples.computed(&window, .named("title")).row_gap.px);
    try testing.expectEqual(0, examples.computed(&window, .named("outside")).row_gap.px);
    try testing.expectEqual(style.Length{ .fixed = 1 }, examples.computed(&window, .named("title")).margin_top);
}

test "the declarations straight inside @scope win over a rule of no scope of the same specificity" {
    var window = try examples.open(&scoped,
        \\@scope (.card) { padding: 5px }
        \\:where(.card) { padding: 2px }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(5), examples.computed(&window, .named("card")).padding);
    try testing.expectEqual(Edges.all(5), examples.computed(&window, .named("inner")).padding);
}

/// A dark theme inside a light one, each holding a leaf with an item in
/// it, so that the dark root stands nearer the first leaf than the light
/// one, and the second leaf has the light root alone.
const themes: Element = .{ .children = &.{
    .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"light"}) }, .children = &.{
        .{ .box = .{ .id = .named("middle"), .classes = examples.classes(&.{"dark"}) }, .children = &.{
            .{ .box = .{ .id = .named("near"), .classes = examples.classes(&.{"leaf"}) }, .children = &.{
                .{ .box = .{ .id = .named("near item"), .classes = examples.classes(&.{"item"}) } },
            } },
        } },
        .{ .box = .{ .id = .named("far"), .classes = examples.classes(&.{"leaf"}) }, .children = &.{
            .{ .box = .{ .id = .named("far item"), .classes = examples.classes(&.{"item"}) } },
        } },
    } },
} };

test "the nearer scoping root decides a custom property, though its rule comes first (css-cascade-6 §cascade-proximity)" {
    var window = try examples.open(&themes,
        \\@scope (.dark) { .leaf { --size: 7px } }
        \\@scope (.light) { .leaf { --size: 4px } }
        \\.leaf { padding: var(--size) }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(7), examples.computed(&window, .named("near")).padding);
    try testing.expectEqual(Edges.all(4), examples.computed(&window, .named("far")).padding);
}

test "the nearer scoping root decides whether an element is a query container" {
    var window = try examples.open(&themes,
        \\@scope (.dark) { .leaf { container-type: inline-size } }
        \\@scope (.light) { .leaf { container-type: normal } }
        \\@container (min-width: 1px) { .item { margin: 3px } }
        \\.leaf { width: 40px }
    );
    defer window.deinit();
    try testing.expectEqual(style.Length{ .fixed = 3 }, examples.computed(&window, .named("near item")).margin_top);
    try testing.expectEqual(style.Length{ .fixed = 0 }, examples.computed(&window, .named("far item")).margin_top);
}

test "the nearer scoping root decides an element's animation" {
    var window = try examples.open(&themes,
        \\@keyframes grow { from { width: 10px } to { width: 30px } }
        \\@scope (.dark) { .leaf { animation: grow 4s linear } }
        \\@scope (.light) { .leaf { animation: none } }
        \\.leaf { width: 50px; height: 2px }
    );
    defer window.deinit();
    try testing.expectEqual(10, examples.rect(&window, .named("near")).w);
    try testing.expectEqual(50, examples.rect(&window, .named("far")).w);
}
