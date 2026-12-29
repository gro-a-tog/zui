//! The cascade of the declarations straight inside `@scope`, many layers,
//! `@import`, `@custom-media` and the importance of an element's own
//! `cursor`, each checked by the style an element computes, with the
//! section of the specification it follows.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const examples = @import("examples.zig");
const imports = @import("../imports.zig");
const tree = @import("../tree.zig");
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

/// Four elements side by side, for the sheet of many layers.
const flat: Element = .{ .children = &.{
    .{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"a"}) } },
    .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{"b"}) } },
    .{ .box = .{ .id = .named("c"), .classes = examples.classes(&.{"c"}) } },
    .{ .box = .{ .id = .named("d"), .classes = examples.classes(&.{"d"}) } },
} };

/// How many layers the sheet of many layers names, past the 1024 places
/// that the field `layer` of a rank holds.
const many_layers = 1100;

test "every layer of a sheet of more than 1024 keeps its place in the layer order (css-cascade-5 §layer-ordering)" {
    var source: std.Io.Writer.Allocating = .init(testing.allocator);
    defer source.deinit();
    // The layers are named last first, so that `l0` is the latest, and
    // their rules come in the other order.
    try source.writer.writeAll("@layer ");
    for (0..many_layers) |i| try source.writer.print("{s}l{d}", .{ if (i == 0) "" else ", ", many_layers - 1 - i });
    try source.writer.writeAll(";\n");
    for (0..many_layers) |i| try source.writer.print("@layer l{d} {{ .a {{ padding: {d}px }} }}\n", .{ i, i + 1 });
    try source.writer.writeAll(
        \\@layer l0 { .b { padding: revert-layer } .c { --size: revert-layer } }
        \\@layer l1 { .b { padding: 5px } .c { --size: 6px } .d { margin-top: 8px !important } }
        \\@layer l0 { .d { margin-top: 9px !important } }
        \\.c { margin-top: var(--size) }
    );
    var window = try examples.open(&flat, source.written());
    defer window.deinit();
    // The latest layer wins, where the layers past the 1024th once shared
    // the last place and the later rule among them won.
    try testing.expectEqual(Edges.all(1), examples.computed(&window, .named("a")).padding);
    // `revert-layer` rolls back to the layer below, for a property and a
    // custom property alike (css-cascade-5 §revert-layer).
    try testing.expectEqual(Edges.all(5), examples.computed(&window, .named("b")).padding);
    try testing.expectEqual(style.Length{ .fixed = 6 }, examples.computed(&window, .named("c")).margin_top);
    // Of two important declarations, the earlier layer's wins
    // (css-cascade-5 §cascade-layering).
    try testing.expectEqual(style.Length{ .fixed = 8 }, examples.computed(&window, .named("d")).margin_top);
}

test "the rules of an imported sheet apply in its layer and under its conditions, at the place of the import (css-cascade-5 §at-import)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "theme");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app.css", .data =
        \\@import "theme/base.css" layer(base);
        \\@import "theme/narrow.css" (max-width: 1px);
        \\.a { padding: 1px }
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "theme/base.css", .data =
        \\@import "sizes.css";
        \\.a { padding: 9px; margin-top: 2px }
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "theme/sizes.css", .data = ".b { padding: 3px }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "theme/narrow.css", .data = ".b { padding: 4px }" });
    const text = try imports.load(testing.allocator, testing.io, tmp.dir, "app.css", null);
    defer testing.allocator.free(text);
    var window = try examples.open(&flat, text);
    defer window.deinit();
    // The rule in no layer wins over the layered one it follows.
    try testing.expectEqual(Edges.all(1), examples.computed(&window, .named("a")).padding);
    try testing.expectEqual(style.Length{ .fixed = 2 }, examples.computed(&window, .named("a")).margin_top);
    // The sheet that the layered sheet imports, relative to it, and not the
    // one whose media condition fails.
    try testing.expectEqual(Edges.all(3), examples.computed(&window, .named("b")).padding);
}

test "no selector sees an anonymous box, whose children stand in its place (CSS 2.2 §9.2.1.1, selectors-4 §structural-pseudos)" {
    const leaf = struct {
        fn of(comptime name: []const u8) Element {
            return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{ "leaf", name }) } };
        }
    }.of;
    const wrapper: Element = .{ .box = .{ .tag = tree.anonymous }, .children = &.{ leaf("b"), leaf("c") } };
    const root: Element = .{ .box = .{ .id = .named("root"), .classes = examples.classes(&.{"root"}) }, .children = &.{ leaf("a"), wrapper, leaf("d"), .{ .box = .{ .tag = tree.anonymous }, .children = &.{leaf("e")} } } };
    var window = try examples.open(&root,
        \\.root > .leaf { gap: 1px }
        \\.leaf:nth-child(3) { padding: 3px }
        \\.leaf:nth-last-child(2) { padding: 2px }
        \\.leaf:nth-child(2 of .c, .e) { padding: 5px }
        \\.a + .b { margin-top: 1px }
        \\.c + .d { margin-top: 2px }
        \\.a:first-child, .e:last-child { margin-left: 7px }
        \\.a:last-child, .b:first-child, .d:last-child, .e:first-child { margin-left: 9px }
        \\.root:has(> .c) { padding: 8px }
        \\.a:has(+ .b + .c ~ .e) { margin-right: 4px }
    );
    defer window.deinit();
    inline for (.{ "a", "b", "c", "d", "e" }) |name| try testing.expectEqual(1, examples.computed(&window, .named(name)).row_gap.px);
    inline for (.{ "a", "b", "c", "d", "e", "root" }, .{ 0, 0, 3, 2, 5, 8 }) |name, padding| {
        try testing.expectEqual(Edges.all(padding), examples.computed(&window, .named(name)).padding);
    }
    inline for (.{ "a", "b", "c", "d", "e" }, .{ 0, 1, 0, 2, 0 }, .{ 7, 0, 0, 0, 7 }) |name, top, left| {
        const computed = examples.computed(&window, .named(name));
        try testing.expectEqual(style.Length{ .fixed = top }, computed.margin_top);
        try testing.expectEqual(style.Length{ .fixed = left }, computed.margin_left);
    }
    try testing.expectEqual(style.Length{ .fixed = 4 }, examples.computed(&window, .named("a")).margin_right);
}

test "a selector that names nothing of its element styles no anonymous box (CSS 2.2 §9.2.1.1)" {
    const inside: Element = .{ .box = .{ .id = .named("inside") } };
    const root: Element = .{ .children = &.{ .{ .box = .{ .id = .named("before") } }, .{ .box = .{ .id = .named("around"), .tag = tree.anonymous }, .children = &.{inside} } } };
    var window = try examples.open(&root,
        \\* { padding: 1px }
        \\:nth-child(2) { gap: 2px }
        \\* + :not(.x) { margin-top: 3px }
    );
    defer window.deinit();
    const around = examples.computed(&window, .named("around"));
    try testing.expectEqual(Edges.all(0), around.padding);
    try testing.expectEqual(style.Length{ .fixed = 0 }, around.margin_top);
    const inner = examples.computed(&window, .named("inside"));
    try testing.expectEqual(Edges.all(1), inner.padding);
    try testing.expectEqual(2, inner.row_gap.px);
    try testing.expectEqual(style.Length{ .fixed = 3 }, inner.margin_top);
}

test "the pointer over an element reaches its siblings into and out of an anonymous box (CSS 2.2 §9.2.1.1)" {
    const leaf = struct {
        fn of(comptime name: []const u8) Element {
            return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{ "leaf", name }) } };
        }
    }.of;
    const root: Element = .{ .children = &.{ leaf("a"), .{ .box = .{ .tag = tree.anonymous, .display = .block }, .children = &.{leaf("b")} }, leaf("c") } };
    var window = try examples.open(&root,
        \\.leaf { display: block; width: 40px; height: 20px }
        \\.a:hover ~ .leaf { padding: 1px }
        \\.b:hover + .c { padding: 2px }
    );
    defer window.deinit();
    inline for (.{ "a", "b", "c" }, .{ .{ 0, 1, 1 }, .{ 0, 0, 2 }, .{ 0, 0, 0 } }) |over, paddings| {
        const at = examples.rect(&window, .named(over));
        try window.dispatch(.{ .pointer_move = .{ .x = at.x + 20, .y = at.y + 15 } });
        try window.frame();
        inline for (.{ "a", "b", "c" }, paddings) |name, padding| try testing.expectEqual(Edges.all(padding), examples.computed(&window, .named(name)).padding);
    }
}

test "the root is the element inside an anonymous box around it (CSS 2.2 §10.1, selectors-4 §the-root-pseudo)" {
    const child: Element = .{ .box = .{ .id = .named("child"), .classes = examples.classes(&.{"child"}) } };
    const page: Element = .{ .box = .{ .id = .named("page"), .classes = examples.classes(&.{"page"}) }, .children = &.{child} };
    const around: Element = .{ .box = .{ .id = .named("around"), .tag = tree.anonymous }, .children = &.{page} };
    var window = try examples.open(&around,
        \\:root { gap: 1px }
        \\:scope { padding: 2px }
        \\:root > .child { gap: 3px }
        \\* > .page { margin-left: 4px }
        \\@scope { :scope > .child { padding: 5px } }
    );
    defer window.deinit();
    inline for (.{ "around", "page", "child" }, .{ 0, 1, 3 }, .{ 0, 2, 5 }) |name, gap, padding| {
        const computed = examples.computed(&window, .named(name));
        try testing.expectEqual(gap, computed.row_gap.px);
        try testing.expectEqual(Edges.all(padding), computed.padding);
    }
    // No element is around the root.
    try testing.expectEqual(style.Length{ .fixed = 0 }, examples.computed(&window, .named("page")).margin_left);
}
