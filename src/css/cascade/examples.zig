//! The examples of css-cascade-5 as computed-style tests. Each declares
//! elements in a window on the testing backend, styles the window with a
//! sheet read at run time, runs a frame, and reads what the cascade
//! computed for an element back from its tape. Where an example of the
//! specification names a property zui does not map, the test takes a
//! property it does, in the same arrangement of rules, and says which.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Style = @import("Style.zig");
const Color = geometry.Color;
const Edges = geometry.Edges;

/// One element of a test page, and what is declared inside it.
const Element = struct {
    box: style.Box = .{},
    children: []const Element = &.{},
    /// A text declared inside it, after its children.
    text: ?[]const u8 = null,
    /// The color the text sets itself, if any.
    text_color: ?Color = null,
    /// The color the element hands down with `Ui.styleText`, if any.
    text_style: ?Color = null,
};

const Page = struct {
    pub const Props = struct { root: *const Element };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        declare(ui, props.root);
    }
};

fn declare(ui: *Ui, element: *const Element) void {
    const node = ui.open(element.box);
    defer ui.close(node);
    if (element.text_style) |color| ui.styleText(.{ .color = color });
    for (element.children) |*child| declare(ui, child);
    if (element.text) |words| ui.write(words, .{ .color = element.text_color });
}

/// A window of `root`, styled by `sheet`, after its first frame.
fn open(root: *const Element, sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .root = root }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// The element named `id` in the window's root view.
fn find(window: *const TestWindow, id: Tape.Id) u32 {
    const core = &window.core;
    const nodes = core.views.items(.tape)[Core.root].nodes.slice();
    for (nodes.items(.key), nodes.items(.parent), 0..) |key, parent, n| {
        const parent_key = if (parent != n) nodes.items(.key)[parent] else core.views.items(.key)[Core.root];
        if (key == Tape.hashKey(parent_key, id, 0)) return @intCast(n);
    }
    @panic("no element has the id");
}

/// What the cascade computed for the element named `id`.
fn computed(window: *const TestWindow, id: Tape.Id) Style {
    return Style.declared(&window.core.views.items(.tape)[Core.root], find(window, id));
}

/// The color of the text declared inside the element named `id`.
fn textColor(window: *const TestWindow, id: Tape.Id) Color {
    const tape = &window.core.views.items(.tape)[Core.root];
    const node = find(window, id);
    const nodes = tape.nodes.slice();
    var child = node + 1;
    while (child < nodes.items(.end)[node]) : (child = nodes.items(.end)[child]) {
        if (nodes.items(.kind)[child] == .text) return tape.texts.items[nodes.items(.payload)[child]].color;
    }
    @panic("the element holds no text");
}

fn classes(comptime names: []const []const u8) []const Tape.Class {
    return comptime list: {
        var atoms: [names.len]Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

test "origins and importance: an author rule over zui's defaults, and important over normal" {
    // §importance's example: the author's third rule loses to the second,
    // whose shorthand is important. zui maps no `font`, so `border` is the
    // shorthand and `border-width` the longhand.
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) } },
        .{ .box = .{ .id = .named("plain") } },
    } };
    var window = try open(&root,
        \\.p { padding: 3px !important }
        \\.p { border: 2px solid red !important }
        \\.p { border-width: 6px; padding: 9px; flex-direction: row }
    );
    defer window.deinit();
    const p = computed(&window, .named("p"));
    try testing.expectEqual(Edges.all(2), p.border_widths);
    try testing.expectEqual(Edges.all(3), p.padding);
    // A normal author declaration wins over the user agent origin, zui's
    // default of `column`.
    try testing.expectEqual(style.Direction.row, p.direction);
    // An element no rule names keeps zui's defaults.
    try testing.expectEqual(Style.agent.direction, computed(&window, .named("plain")).direction);
}

test "element-attached declarations: an element's own fields win over every normal rule" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{"card"}), .padding = .all(5), .background = .rgb(0x00ff00) } },
        .{ .box = .{ .id = .named("left"), .classes = classes(&.{"card"}) } },
    } };
    var window = try open(&root,
        \\#own.card.card.card { padding: 1px }
        \\.card { padding: 2px; background-color: #ff0000 !important; gap: 4px }
    );
    defer window.deinit();
    const own = computed(&window, .named("own"));
    // The id and three classes are of no help against the style attribute.
    try testing.expectEqual(Edges.all(5), own.padding);
    // An important declaration wins over it.
    try testing.expectEqual(Color.rgb(0xff0000), own.background);
    // A field the element left at its default is the rule's to set.
    try testing.expectEqual(4, own.row_gap);
    try testing.expectEqual(Edges.all(2), computed(&window, .named("left")).padding);
}

test "layers: unlayered wins for normal declarations, the earliest layer for important ones" {
    // §layering's example with `audio` and `audio[controls]`: the unlayered
    // declaration wins over the layered one of higher specificity. zui maps
    // no `display`, so `flex-direction` stands in.
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("audio"), .tag = .named("audio"), .attributes = &.{.{ .name = .named("controls") }}, .classes = classes(&.{"a"}) } },
    } };
    var window = try open(&root,
        \\audio { flex-direction: row }
        \\@layer reset { audio[controls] { flex-direction: column } }
        \\@layer one, two;
        \\@layer two { .a { padding: 2px !important; gap: 2px } }
        \\@layer one { .a { padding: 1px !important; gap: 1px } }
        \\.a { padding: 3px !important; gap: 3px }
    );
    defer window.deinit();
    const audio = computed(&window, .named("audio"));
    try testing.expectEqual(style.Direction.row, audio.direction);
    try testing.expectEqual(3, audio.row_gap);
    try testing.expectEqual(Edges.all(1), audio.padding);
}

test "specificity and order of appearance decide within a layer" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("x"), .tag = .named("div"), .classes = classes(&.{ "a", "b" }) } },
    } };
    var window = try open(&root,
        \\#x { gap: 9px }
        \\.a.b { gap: 2px; padding: 2px; background-color: #000002 }
        \\div.a { padding: 1px }
        \\.b { background-color: #000003 }
        \\.a { background-color: #000004 }
    );
    defer window.deinit();
    const x = computed(&window, .named("x"));
    try testing.expectEqual(9, x.row_gap);
    try testing.expectEqual(Edges.all(2), x.padding);
    // Two classes beat one, whatever comes later.
    try testing.expectEqual(Color.rgb(0x000002), x.background);
}

test "initial is CSS's initial value and revert is zui's default" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("initial"), .classes = classes(&.{ "row", "initial" }) } },
        .{ .box = .{ .id = .named("revert"), .classes = classes(&.{ "row", "revert" }), .padding = .all(7) } },
        .{ .box = .{ .id = .named("unset"), .classes = classes(&.{ "row", "unset" }) } },
    } };
    var window = try open(&root,
        \\.row { flex-direction: column-reverse; flex-direction: row; align-items: center; padding: 4px }
        \\.initial { flex-direction: initial; align-items: initial }
        \\.revert { flex-direction: revert; padding: revert !important }
        \\.unset { flex-direction: unset; align-items: unset }
    );
    defer window.deinit();
    const initial = computed(&window, .named("initial"));
    try testing.expectEqual(style.Direction.row, initial.direction);
    try testing.expectEqual(style.AlignCross.stretch, initial.align_cross);
    const reverted = computed(&window, .named("revert"));
    try testing.expectEqual(style.Direction.column, reverted.direction);
    // Reverting the author origin reverts the element's own fields too.
    try testing.expectEqual(Edges.all(0), reverted.padding);
    const unset = computed(&window, .named("unset"));
    try testing.expectEqual(style.Direction.row, unset.direction);
    try testing.expectEqual(style.AlignCross.stretch, unset.align_cross);
}

test "inherit takes the parent's computed value" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}), .padding = .all(1) } },
    } };
    var window = try open(&root,
        \\.outer { padding: 6px; background-color: #123456 }
        \\.inner { padding: inherit !important; background-color: inherit }
    );
    defer window.deinit();
    const inner = computed(&window, .named("inner"));
    try testing.expectEqual(Edges.all(6), inner.padding);
    try testing.expectEqual(Color.rgb(0x123456), inner.background);
}

test "revert-layer rolls back to the layers before, and past them to zui's default" {
    // §revert-layer's example, with `width` for `height`.
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("div"), .tag = .named("div"), .classes = classes(&.{"x"}) } },
    } };
    var window = try open(&root,
        \\@layer one { div { width: 100px } }
        \\@layer two { div { width: 200px } div { width: revert-layer } }
        \\@layer two { .x { gap: revert-layer; padding: 5px } }
        \\@layer one { .x { padding: 3px } }
        \\.x { padding: revert-layer }
    );
    defer window.deinit();
    const div = computed(&window, .named("div"));
    try testing.expectEqual(style.Sizing{ .fixed = 100 }, div.width);
    // No layer below sets `gap`, so it falls to the user agent origin.
    try testing.expectEqual(0, div.row_gap);
    // From the outer layer, every explicit layer is below: two's wins.
    try testing.expectEqual(Edges.all(5), div.padding);
}

test "revert-layer from an important declaration reverts every layer from its own normal level up" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("y"), .classes = classes(&.{"y"}), .gap = 8 } },
    } };
    var window = try open(&root,
        \\@layer base { .y { gap: 1px } }
        \\@layer top { .y { gap: revert-layer !important } }
        \\.y { gap: 3px }
    );
    defer window.deinit();
    // The element's own 8, the unlayered 3 and top's own level all go, and
    // base's normal declaration is left.
    try testing.expectEqual(1, computed(&window, .named("y")).row_gap);
}

test "color reaches the texts inside the element, and loses to what is nearer to them" {
    const root: Element = .{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("plain") }, .text = "inherits" },
        .{ .box = .{ .id = .named("own") }, .text = "own", .text_color = .rgb(0x0000ff) },
        .{ .box = .{ .id = .named("scoped") }, .text_style = .rgb(0x00ff00), .text = "scoped" },
        .{ .box = .{ .id = .named("ruled"), .classes = classes(&.{"ruled"}) }, .text_style = .rgb(0x00ff00), .text = "ruled" },
        .{ .box = .{ .id = .named("forced"), .classes = classes(&.{"forced"}) }, .text_style = .rgb(0x00ff00), .text = "forced" },
    } };
    var window = try open(&root,
        \\.page { color: #ff0000 }
        \\.ruled { color: #010101 }
        \\.forced { color: #020202 !important }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("plain")));
    try testing.expectEqual(Color.rgb(0x0000ff), textColor(&window, .named("own")));
    // An element nearer the text that sets a color with `styleText` wins
    // over the page's rule by inheritance, and over its own normal rule as
    // its element-attached declaration.
    try testing.expectEqual(Color.rgb(0x00ff00), textColor(&window, .named("scoped")));
    try testing.expectEqual(Color.rgb(0x00ff00), textColor(&window, .named("ruled")));
    try testing.expectEqual(Color.rgb(0x020202), textColor(&window, .named("forced")));
}

test "rules inside a condition no lane decides apply nothing" {
    const root: Element = .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } };
    var window = try open(&root, "@media (width > 1px) { .a { gap: 3px } } @supports (display: grid) { .a { gap: 4px } } .a { padding: 1px }");
    defer window.deinit();
    const a = computed(&window, .named("a"));
    try testing.expectEqual(0, a.row_gap);
    try testing.expectEqual(Edges.all(1), a.padding);
}

/// The color and the font size of each glyph `window` painted, in order.
/// The testing text stack makes a glyph half as wide as its size.
fn glyphs(window: *const TestWindow, out: [][2]u32) ![]const [2]u32 {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var len: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        const color = record.color;
        out[len] = .{ (@as(u32, color.r) << 16) | (@as(u32, color.g) << 8) | color.b, @intFromFloat(record.rect.w * 2) };
        len += 1;
    }
    return out[0..len];
}

/// A page whose element of class `class` mounts a view that declares a
/// text, and the times that view's body ran.
const Handing = struct {
    pub const Props = struct { class: *const Tape.Class, runs: *u32 };

    pub fn render(_: *Handing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = (props.class)[0..1] });
        defer ui.close(page);
        ui.write("a", .{});
        _ = ui.mount(Inner, .{ .runs = props.runs }, .{});
    }

    const Inner = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            props.runs.* += 1;
            const box = ui.open(.{});
            defer ui.close(box);
            ui.write("b", .{});
        }
    };
};

test "a sheet's color and font size on an element reach the texts of a view it mounts, which a change restyles with no body" {
    var class: Tape.Class = .named("red");
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Handing, .{ .class = &class, .runs = &runs }, .{
        .sheet = ".red { color: #ff0000; font-size: 20px } .blue { color: #0000ff; font-size: 10px; line-height: 30px }",
    });
    defer window.deinit();
    try window.frame();
    var buffer: [2][2]u32 = undefined;
    try testing.expectEqualSlices([2]u32, &.{ .{ 0xff0000, 20 }, .{ 0xff0000, 20 } }, try glyphs(&window, &buffer));
    try testing.expectEqual(1, runs);

    // The page's body runs, and the view it mounts takes the new values
    // with no body.
    class = .named("blue");
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x0000ff, 10 }, .{ 0x0000ff, 10 } }, try glyphs(&window, &buffer));
    // Its text is as tall as the line height the sheet hands down.
    try testing.expectEqual(30, window.core.views.items(.size)[1].h);

    // A sheet that hands down nothing leaves the defaults, with no body.
    try window.setSheet(".red { gap: 1px }", null);
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x000000, 14 }, .{ 0x000000, 14 } }, try glyphs(&window, &buffer));
}

test "inherit and unset of an inherited property take the parent's, and initial takes CSS's initial value" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inherit"), .classes = classes(&.{ "a", "inherit" }) }, .text_style = .rgb(0x00ff00), .text = "inherit" },
        .{ .box = .{ .id = .named("unset"), .classes = classes(&.{ "a", "unset" }) }, .text = "unset" },
        .{ .box = .{ .id = .named("initial"), .classes = classes(&.{ "a", "initial" }) }, .text = "initial" },
    } };
    var window = try open(&root,
        \\.outer { color: #ff0000; font-size: 20px }
        \\.a { color: #0000ff; font-size: 12px }
        \\.inherit { color: inherit !important; font-size: inherit }
        \\.unset { color: unset; font-size: unset }
        \\.initial { color: initial; font-size: initial }
    );
    defer window.deinit();
    // An important `inherit` wins over the color the element declares
    // itself, and takes the outer element's.
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("inherit")));
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("unset")));
    // CSS starts `color` at black and `font-size` at `medium`, 16 pixels.
    try testing.expectEqual(Color.rgb(0x000000), textColor(&window, .named("initial")));
    var buffer: [20][2]u32 = undefined;
    const painted = try glyphs(&window, &buffer);
    try testing.expectEqual(20, painted[0][1]);
    try testing.expectEqual(20, painted["inherit".len][1]);
    try testing.expectEqual(16, painted["inheritunset".len][1]);
}

/// A view that reads what it inherits and writes its color as hex.
const Reading = struct {
    pub const Props = struct {};

    pub fn render(_: *Reading, ui: *Ui, _: Props) !void {
        const box = ui.open(.{});
        defer ui.close(box);
        const around = ui.inherited();
        ui.print("{x:0>2}{x:0>2}{x:0>2}", .{ around.color.r, around.color.g, around.color.b }, .{});
    }
};

/// A page whose element of class `page` mounts a `Reading`.
const ReadingPage = struct {
    pub const Props = struct {};

    pub fn render(_: *ReadingPage, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        _ = ui.mount(Reading, .{}, .{});
    }
};

test "a view that reads what it inherits sees a sheet's value, in the frame the sheet comes" {
    var window: TestWindow = try .init(testing.allocator, testing.io, ReadingPage, .{}, .{ .sheet = ".page { color: #123456 }" });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[1];
    try testing.expectEqualStrings("123456", tape.textBytes(tape.texts.items[0]));

    try window.setSheet(".page { color: #abcdef }", null);
    try window.frame();
    const after = &window.core.views.items(.tape)[1];
    try testing.expectEqualStrings("abcdef", after.textBytes(after.texts.items[0]));
}
