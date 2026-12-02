//! The gaps the lanes that built the cascade left, each as a test of what
//! a user of zui sees: an element's own fields against a sheet, importance,
//! inheritance across views, and the rules and queries that waited.
//!
//! Each test declares elements in a window on the testing backend, styles
//! it with a sheet read at run time as `examples.zig` does, and reads back
//! what the cascade computed.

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
    } };
    var window = try examples.open(&root,
        \\.scroller { overflow: scroll }
    );
    defer window.deinit();
    try testing.expectEqual(style.Cursor.pointer, cursorOf(&window, .named("own")));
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
