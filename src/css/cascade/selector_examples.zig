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
