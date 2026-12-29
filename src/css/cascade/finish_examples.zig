//! Tests of what a user of zui sees of the cascade: an element's own fields
//! against a sheet, importance, inheritance across views, and rules and
//! queries.

const std = @import("std");
const testing = std.testing;
const classes_compiled = @import("../classes.zig");
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Ui = @import("../../Ui.zig");
const inline_layout = @import("../../layout/inline.zig");
const text = @import("../../text.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;
const Edges = geometry.Edges;

const flat = classes_compiled.sheet(
    \\.flat { padding: 0; flex-direction: column; background-color: transparent }
);

test "a field an element sets to its default with `with` holds over a sheet's normal rule (css-cascade-5 §style-attr)" {
    const root: Element = .{ .children = &.{
        .{ .box = (style.Box{ .id = .named("own"), .classes = examples.classes(&.{"card"}) }).with(.{ .padding = .all(0), .direction = .column }) },
        .{ .box = .{ .id = .named("left"), .classes = examples.classes(&.{"card"}), .padding = .all(0) } },
    } };
    var window = try examples.open(&root,
        \\.card { padding: 8px; flex-direction: row }
    );
    defer window.deinit();
    const own = examples.computed(&window, .named("own"));
    try testing.expectEqual(Edges.all(0), own.padding);
    try testing.expectEqual(style.Direction.column, own.direction);
    // A field written in a box literal at its default reads as one the
    // element left, since the literal fills every field it does not name.
    try testing.expectEqual(Edges.all(8), examples.computed(&window, .named("left")).padding);
}

test "a compiled class's field at zui's default holds over a sheet's rule, since a class merged with `with` is the element's own" {
    const root: Element = .{ .children = &.{
        .{ .box = (style.Box{ .id = .named("own"), .classes = examples.classes(&.{"card"}) }).with(comptime flat.class("flat").box) },
    } };
    var window = try examples.open(&root,
        \\.card { padding: 8px; flex-direction: row; background-color: #ff0000 }
    );
    defer window.deinit();
    const own = examples.computed(&window, .named("own"));
    try testing.expectEqual(Edges.all(0), own.padding);
    try testing.expectEqual(style.Direction.column, own.direction);
    try testing.expectEqual(geometry.Color.transparent, own.background);
}

/// The shape of the pointer over the element named `id`.
fn cursorOf(window: *const TestWindow, id: Tape.Id) style.Cursor {
    const tape = &window.core.views.items(.tape)[Core.root];
    return hit.handleOf(tape, examples.find(window, id)).cursor;
}

test "an important rule's cursor wins over the element's own, and the element's own over a normal rule (css-cascade-5 §cascade-sort)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("loud"), .classes = examples.classes(&.{"loud"}), .cursor = .pointer } },
        .{ .box = .{ .id = .named("quiet"), .classes = examples.classes(&.{"quiet"}), .cursor = .pointer } },
        .{ .box = (style.Box{ .id = .named("own"), .classes = examples.classes(&.{"quiet"}) }).with(.{ .cursor = .default }) },
    } };
    var window = try examples.open(&root,
        \\.loud { cursor: text !important }
        \\.quiet { cursor: text }
    );
    defer window.deinit();
    try testing.expectEqual(style.Cursor.text, cursorOf(&window, .named("loud")));
    try testing.expectEqual(style.Cursor.pointer, cursorOf(&window, .named("quiet")));
    try testing.expectEqual(style.Cursor.default, cursorOf(&window, .named("own")));
}

test "an element keeps its own cursor where a rule makes it scroll and no rule sets a cursor" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("own"), .classes = examples.classes(&.{"scroller"}), .cursor = .pointer } },
        .{ .box = .{ .id = .named("arrow"), .classes = examples.classes(&.{"scroller"}), .cursor = .default } },
    } };
    var window = try examples.open(&root,
        \\.scroller { overflow: scroll }
    );
    defer window.deinit();
    try testing.expectEqual(style.Cursor.pointer, cursorOf(&window, .named("own")));
    try testing.expectEqual(style.Cursor.default, cursorOf(&window, .named("arrow")));
}

/// A view whose own element a sheet colors, and which reads what a text
/// inside that element inherits and writes its color as hex.
const OwnReading = struct {
    pub const Props = struct {};

    pub fn render(_: *OwnReading, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .classes = examples.classes(&.{"tinted"}) });
        defer ui.close(box);
        const inner = ui.open(.{});
        defer ui.close(inner);
        const around = ui.inherited();
        ui.print("{x:0>2}{x:0>2}{x:0>2}", .{ around.color.r, around.color.g, around.color.b }, .{});
    }
};

test "`ui.inherited` holds what a sheet gives the running body's own elements, in the frame it gives it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, OwnReading, .{}, .{ .sheet = ".tinted { color: #123456 }" });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[Core.root];
    try testing.expectEqualStrings("123456", tape.textBytes(tape.texts.items[0]));

    try window.setSheet(".tinted { color: #abcdef }", null);
    try window.frame();
    const after = &window.core.views.items(.tape)[Core.root];
    try testing.expectEqualStrings("abcdef", after.textBytes(after.texts.items[0]));
}

/// A view of one paragraph, which declares no alignment and no direction.
const Para = struct {
    pub const Props = struct {};

    pub fn render(_: *Para, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .classes = examples.classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Words.", .{});
    }
};

/// A page of a paragraph inside an element of class `around`, a view of
/// one inside it too, and a paragraph of class `own` beside them.
const AlignPage = struct {
    pub const Props = struct {};

    pub fn render(_: *AlignPage, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        {
            const around = ui.open(.{ .classes = examples.classes(&.{"around"}) });
            defer ui.close(around);
            const deeper = ui.open(.{});
            defer ui.close(deeper);
            const p = ui.openParagraph(.{ .classes = examples.classes(&.{"para"}) }, .{});
            ui.write("Words.", .{});
            ui.closeParagraph(p);
            const own = ui.openParagraph(.{ .classes = examples.classes(&.{ "para", "own" }) }, .{});
            ui.write("Words.", .{});
            ui.closeParagraph(own);
            _ = ui.mount(Para, .{}, .{ .id = .named("inside") });
        }
        _ = ui.mount(Para, .{}, .{ .id = .named("outside") });
    }
};

test "text-align inherits through elements and into a mounted view, and a paragraph's own holds (css-text-3 §text-align-property)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, AlignPage, .{}, .{ .sheet = ".around { text-align: center } .own { text-align: right }" });
    defer window.deinit();
    try window.frame();
    const root = window.core.views.items(.tape)[Core.root].declaredParagraphs();
    try testing.expectEqual(inline_layout.TextAlign.center, root[0].text_align);
    try testing.expectEqual(inline_layout.TextAlign.right, root[1].text_align);
    try testing.expectEqual(inline_layout.TextAlign.center, window.core.views.items(.tape)[1].declaredParagraphs()[0].text_align);
    try testing.expectEqual(inline_layout.TextAlign.start, window.core.views.items(.tape)[2].declaredParagraphs()[0].text_align);
    // A new sheet hands the view its new alignment with no body.
    try window.setSheet(".around { text-align: right }", null);
    try window.frame();
    try testing.expectEqual(inline_layout.TextAlign.right, window.core.views.items(.tape)[1].declaredParagraphs()[0].text_align);
}

test "a view mounted inside an element that reads right to left reads right to left (css-writing-modes-4 §2.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, AlignPage, .{}, .{ .sheet = ".around { direction: rtl }" });
    defer window.deinit();
    try window.frame();
    const inside = &window.core.views.items(.tape)[1];
    for (inside.texts.items) |run| try testing.expectEqual(text.bidi.Direction.right_to_left, run.bidi.direction);
    const outside = &window.core.views.items(.tape)[2];
    for (outside.texts.items) |run| try testing.expectEqual(text.bidi.Direction.left_to_right, run.bidi.direction);
    try window.setSheet(".page { gap: 1px }", null);
    try window.frame();
    for (window.core.views.items(.tape)[1].texts.items) |run| try testing.expectEqual(text.bidi.Direction.left_to_right, run.bidi.direction);
}

test "a style() query compares a custom property's computed value, its var() substituted (css-conditional-5 §style-container)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"outer"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"inner"}) } },
        } },
    } };
    var window = try examples.open(&root,
        \\.outer { --base: dark; --theme: var(--base) }
        \\@container style(--theme: dark) { .inner { padding: 7px } }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(7), examples.computed(&window, .named("inner")).padding);
}

test "a style() query compares a registered property's value as its syntax computes it (css-conditional-5 §style-container)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"outer"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"inner"}) } },
        } },
    } };
    var window = try examples.open(&root,
        \\@property --ink { syntax: "<color>"; inherits: true; initial-value: white }
        \\@property --gap { syntax: "<length>"; inherits: true; initial-value: 4px }
        \\.outer { --ink: contrast-color(white); --gap: 4px; --word: 1 }
        \\@container style(--ink: #000) { .inner { padding-left: 1px } }
        \\@container style(--ink) { .inner { padding-top: 2px } }
        \\@container style(--ink: white) { .inner { padding-top: 9px } }
        \\@container style(--gap: calc(2px + 2px)) and style(--gap: initial) { .inner { padding-right: 3px } }
        \\@container style(--gap) { .inner { padding-right: 9px } }
        \\@container style(--word: 1) and style(--word) and (not style(--word: 1.0)) and style(--none: initial) { .inner { padding-bottom: 4px } }
        \\@container style(--none) { .inner { padding-bottom: 9px } }
    );
    defer window.deinit();
    try testing.expectEqual(Edges{ .left = 1, .top = 2, .right = 3, .bottom = 4 }, examples.computed(&window, .named("inner")).padding);
}

/// Two cards, the second holding a content element, each with a title
/// inside, and a title outside any card.
const scoped_root: Element = .{ .children = &.{
    .{ .box = .{ .id = .named("card"), .classes = examples.classes(&.{"card"}) }, .children = &.{
        .{ .box = .{ .id = .named("title"), .classes = examples.classes(&.{"title"}) } },
        .{ .box = .{ .id = .named("content"), .classes = examples.classes(&.{"content"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"title"}) } },
        } },
    } },
    .{ .box = .{ .id = .named("outside"), .classes = examples.classes(&.{"title"}) } },
} };

test "a rule inside @scope applies to the elements in its scope, its root among them, and not past a limit (css-cascade-6 §scope-atrule)" {
    var window = try examples.open(&scoped_root,
        \\@scope (.card) to (.content) {
        \\  .title { padding: 4px }
        \\  :scope { margin: 2px }
        \\  & .content { gap: 3px }
        \\}
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(4), examples.computed(&window, .named("title")).padding);
    // A limit and what is inside it are out of scope, and an element in
    // no scope matches nothing.
    try testing.expectEqual(Edges.all(0), examples.computed(&window, .named("inner")).padding);
    try testing.expectEqual(Edges.all(0), examples.computed(&window, .named("outside")).padding);
    try testing.expectEqual(style.Length{ .fixed = 2 }, examples.computed(&window, .named("card")).margin_top);
    try testing.expectEqual(style.Length.zero, examples.computed(&window, .named("title")).margin_top);
    // `&` stands for `:where(:scope)`, and the limit itself is out of
    // scope only as a subject.
    try testing.expectEqual(0, examples.computed(&window, .named("content")).row_gap.px);
}

test "the nearer scoping root wins over the order of appearance, and specificity over both (css-cascade-6 §cascade-proximity)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("light"), .classes = examples.classes(&.{"light"}) }, .children = &.{
            .{ .box = .{ .id = .named("dark"), .classes = examples.classes(&.{"dark"}) }, .children = &.{
                .{ .box = .{ .id = .named("near"), .classes = examples.classes(&.{"t"}) } },
                .{ .box = .{ .id = .named("strong"), .classes = examples.classes(&.{ "t", "strong" }) } },
            } },
        } },
        .{ .box = .{ .id = .named("bare"), .classes = examples.classes(&.{"t"}) } },
    } };
    var window = try examples.open(&root,
        \\@scope (.dark) { .t { padding: 1px } }
        \\@scope (.light) { .t { padding: 2px } .t.strong { padding: 3px } }
        \\.t { padding: 9px }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(1), examples.computed(&window, .named("near")).padding);
    try testing.expectEqual(Edges.all(3), examples.computed(&window, .named("strong")).padding);
    try testing.expectEqual(Edges.all(9), examples.computed(&window, .named("bare")).padding);
}

/// A page whose element is a card while `is_card` holds, with a view of a
/// title mounted inside it.
const ScopedPage = struct {
    pub const Props = struct { is_card: *const bool };

    pub fn render(_: *ScopedPage, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .classes = if (props.is_card.*) examples.classes(&.{"card"}) else &.{} });
        defer ui.close(box);
        _ = ui.mount(Titled, .{}, .{});
    }
};

const Titled = struct {
    pub const Props = struct {};

    pub fn render(_: *Titled, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = examples.classes(&.{"title"}) }));
    }
};

test "an element that becomes a scoping root restyles what its scope holds in the views mounted inside it" {
    var is_card = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, ScopedPage, .{ .is_card = &is_card }, .{ .sheet = "@scope (.card) { .title { padding: 4px } }" });
    defer window.deinit();
    try window.frame();
    const titled = window.core.views.items(.children)[Core.root].items[0];
    try testing.expectEqual(Edges.all(0), window.core.views.items(.tape)[titled].nodes.items(.layout)[0].padding);
    is_card = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Edges.all(4), window.core.views.items(.tape)[titled].nodes.items(.layout)[0].padding);
}

/// A page whose element is dark while `is_dark` holds, with a view of a
/// title mounted inside it, whose body the change does not run.
const ModedPage = struct {
    pub const Props = struct { is_dark: *const bool };

    pub fn render(_: *ModedPage, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .classes = if (props.is_dark.*) examples.classes(&.{"dark"}) else &.{} });
        defer ui.close(box);
        _ = ui.mount(Titled, .{}, .{});
    }
};

test "a style() query in a view whose body does not run is asked again when a custom property of a container in the view around it changes" {
    var is_dark = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, ModedPage, .{ .is_dark = &is_dark }, .{ .sheet =
        \\.dark { --mode: dark }
        \\@container style(--mode: dark) { .title { padding: 5px } }
    });
    defer window.deinit();
    try window.frame();
    const titled = window.core.views.items(.children)[Core.root].items[0];
    const renders = window.core.views.items(.renders)[titled];
    try testing.expectEqual(Edges.all(0), window.core.views.items(.tape)[titled].nodes.items(.layout)[0].padding);
    is_dark = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Edges.all(5), window.core.views.items(.tape)[titled].nodes.items(.layout)[0].padding);
    try testing.expectEqual(renders, window.core.views.items(.renders)[titled]);
}

test "a selector inside @scope that starts with a combinator relates to the scoping root (css-cascade-6 §scope-syntax)" {
    var window = try examples.open(&scoped_root,
        \\@scope (.card) { > .title { padding: 6px } > .content > .title { margin: 1px } }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(6), examples.computed(&window, .named("title")).padding);
    try testing.expectEqual(Edges.all(0), examples.computed(&window, .named("inner")).padding);
    try testing.expectEqual(style.Length{ .fixed = 1 }, examples.computed(&window, .named("inner")).margin_top);
    try testing.expectEqual(Edges.all(0), examples.computed(&window, .named("outside")).padding);
}
