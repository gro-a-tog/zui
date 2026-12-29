//! The examples of css-cascade-5 as computed-style tests, each styling a
//! window on the testing backend with a sheet read at run time and reading
//! what the cascade computed back from the tape. Where an example names a
//! property zui does not map, the test takes one it does, in the same
//! arrangement of rules, and says which.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const visibility = @import("../../visibility.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Style = @import("Style.zig");
const Color = geometry.Color;
const Edges = geometry.Edges;

/// One element of a test page, and what is declared inside it.
pub const Element = struct {
    box: style.Box = .{},
    children: []const Element = &.{},
    /// A text declared inside it, after its children.
    text: ?[]const u8 = null,
    /// The bytes of the picture that it is, if any.
    picture: ?[]const u8 = null,
    /// Whether its text and its children flow in lines.
    is_paragraph: bool = false,
    /// The color the text sets itself, if any.
    text_color: ?Color = null,
    /// The color the element hands down with `Ui.styleText`, if any.
    text_style: ?Color = null,
};

pub const Page = struct {
    pub const Props = struct { root: *const Element };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        declare(ui, props.root);
    }
};

fn declare(ui: *Ui, element: *const Element) void {
    if (element.picture) |bytes| {
        _ = ui.image(.{ .bytes = bytes }, element.box, .{});
        return;
    }
    if (element.is_paragraph) {
        const paragraph = ui.openParagraph(element.box, .{});
        defer ui.closeParagraph(paragraph);
        return declareInside(ui, element);
    }
    const node = ui.open(element.box);
    defer ui.close(node);
    declareInside(ui, element);
}

fn declareInside(ui: *Ui, element: *const Element) void {
    if (element.text_style) |color| ui.styleText(.{ .color = color });
    for (element.children) |*child| declare(ui, child);
    if (element.text) |words| ui.write(words, .{ .color = element.text_color });
}

/// A window of `root`, styled by `sheet`, after its first frame.
pub fn open(root: *const Element, sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .root = root }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// Counts the sweeps of values that come and go, and checks that each leaves
/// only a few of them.
pub const Sweeps = struct {
    /// How many values the last frame held.
    held: usize = 0,
    count: u32 = 0,

    /// Takes how many values a frame held. Far fewer than the last one held
    /// means that a sweep came.
    pub fn see(sweeps: *Sweeps, held: usize) !void {
        defer sweeps.held = held;
        if (held + 64 > sweeps.held) return;
        sweeps.count += 1;
        errdefer std.debug.print("sweep {d} left {d} values\n", .{ sweeps.count, held });
        try testing.expect(held <= 8);
    }
};

/// The element named `id` in the root view of `window`, a `*const
/// Core.Window` of any backend.
pub fn find(window: anytype, id: Tape.Id) u32 {
    const core = &window.core;
    const nodes = core.views.items(.tape)[Core.root].nodes.slice();
    for (nodes.items(.key), nodes.items(.parent), 0..) |key, parent, n| {
        const parent_key = if (parent != n) nodes.items(.key)[parent] else core.views.items(.key)[Core.root];
        if (key == Tape.hashKey(parent_key, id, 0)) return @intCast(n);
    }
    @panic("no element has the id");
}

/// What the cascade computed for the element named `id`.
pub fn computed(window: anytype, id: Tape.Id) Style {
    return window.core.styles.?.declaredOf(&window.core.views.items(.tape)[Core.root], find(window, id)) catch @panic("out of memory");
}

/// The inherited values the element named `id` computed and hands down.
pub fn inherited(window: *const TestWindow, id: Tape.Id) style.Inherited.Resolved {
    const group = window.core.styles.?.views.items[Core.root].groups.items[find(window, id)];
    return window.core.groups.get(group);
}

/// Where layout put the element named `id`, in the window's root view.
pub fn rect(window: anytype, id: Tape.Id) geometry.Rect {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[find(window, id)];
}

/// The color of the text declared inside the element named `id`.
pub fn textColor(window: *const TestWindow, id: Tape.Id) Color {
    const tape = &window.core.views.items(.tape)[Core.root];
    const node = find(window, id);
    const nodes = tape.nodes.slice();
    var child = node + 1;
    while (child < nodes.items(.end)[node]) : (child = nodes.items(.end)[child]) {
        if (nodes.items(.kind)[child] == .text) return tape.texts.items[nodes.items(.payload)[child]].color;
    }
    @panic("the element holds no text");
}

pub fn classes(comptime names: []const []const u8) []const Tape.Class {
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
    try testing.expectEqual(4, own.row_gap.px);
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
    try testing.expectEqual(3, audio.row_gap.px);
    try testing.expectEqual(Edges.all(1), audio.padding);
}

test "specificity and order of appearance decide within a layer" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("x"), .tag = .named("div"), .classes = classes(&.{ "a", "b" }) } },
        .{ .box = .{ .id = .named("tie"), .classes = classes(&.{ "c", "d" }) } },
    } };
    var window = try open(&root,
        \\#x { gap: 9px }
        \\.a.b { gap: 2px; padding: 2px; background-color: #000002 }
        \\div.a { padding: 1px }
        \\.b { background-color: #000003 }
        \\.a { background-color: #000004 }
        \\.d { padding: 1px; background-color: #000005 }
        \\.c { padding: 3px }
        \\.d { background-color: #000006 }
    );
    defer window.deinit();
    const x = computed(&window, .named("x"));
    try testing.expectEqual(9, x.row_gap.px);
    try testing.expectEqual(Edges.all(2), x.padding);
    // Two classes beat one, whatever comes later.
    try testing.expectEqual(Color.rgb(0x000002), x.background);
    // Of one specificity, the later declaration wins, across rules and
    // within a rule's own.
    const tie = computed(&window, .named("tie"));
    try testing.expectEqual(Edges.all(3), tie.padding);
    try testing.expectEqual(Color.rgb(0x000006), tie.background);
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
    try testing.expectEqual(style.AlignCross.fill, initial.align_cross);
    const reverted = computed(&window, .named("revert"));
    try testing.expectEqual(style.Direction.column, reverted.direction);
    // Reverting the author origin reverts the element's own fields too.
    try testing.expectEqual(Edges.all(0), reverted.padding);
    const unset = computed(&window, .named("unset"));
    try testing.expectEqual(style.Direction.row, unset.direction);
    try testing.expectEqual(style.AlignCross.fill, unset.align_cross);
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
    try testing.expectEqual(0, div.row_gap.px);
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
    try testing.expectEqual(1, computed(&window, .named("y")).row_gap.px);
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

test "a rule inside @starting-style applies nothing to the computed style, and one inside @scope applies in its scope" {
    const root: Element = .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } };
    var window = try open(&root, "@scope (.a) { .a { gap: 3px } } @starting-style { .a { padding: 4px } } .a { padding: 1px }");
    defer window.deinit();
    const a = computed(&window, .named("a"));
    // The scoping root is in its own scope.
    try testing.expectEqual(3, a.row_gap.px);
    try testing.expectEqual(Edges.all(1), a.padding);
}

/// The color and the font size of each glyph `window` painted, in order.
/// The testing text stack makes a glyph half as wide as its size.
pub fn glyphs(window: *const TestWindow, out: [][2]u32) ![]const [2]u32 {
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

test "a shorthand sets each of its longhands, and gives those it does not name their initial values (css-cascade-5 example 8)" {
    // §shorthand's example is `font`, which zui does not map: `margin`
    // and `border` stand in.
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("long"), .classes = classes(&.{"long"}) } },
        .{ .box = .{ .id = .named("short"), .classes = classes(&.{"short"}) } },
        .{ .box = .{ .id = .named("reset"), .classes = classes(&.{"reset"}) } },
    } };
    var window = try open(&root,
        \\.long { margin-top: 1px; margin-right: 2px; margin-bottom: 3px; margin-left: 4px; border-width: 5px; border-color: #ff0000 }
        \\.short { margin: 1px 2px 3px 4px; border: 5px solid #ff0000 }
        \\.reset { color: #0000ff; border-color: #ff0000; margin-top: 9px; margin: 1px; border: 5px solid }
    );
    defer window.deinit();
    const long = computed(&window, .named("long"));
    const short = computed(&window, .named("short"));
    inline for (.{ "margin_top", "margin_right", "margin_bottom", "margin_left", "border_widths", "border_color" }) |field| {
        try testing.expectEqual(@field(long, field), @field(short, field));
    }
    const reset = computed(&window, .named("reset"));
    try testing.expectEqual(style.Length{ .fixed = 1 }, reset.margin_top);
    // `border` names no color, so its `border-color` is the initial
    // `currentcolor`.
    try testing.expectEqual(Color.rgb(0x0000ff), reset.border_color);
}

test "all resets every property but direction, unicode-bidi and custom ones, and blocks inheritance (css-cascade-5 example 11)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("widget"), .classes = classes(&.{ "row", "widget" }), .padding = .all(4) }, .text = "widget" },
        .{ .box = .{ .id = .named("kept"), .classes = classes(&.{"row"}) }, .text = "kept" },
        .{ .box = .{ .id = .named("turned"), .classes = classes(&.{"turned"}) } },
    } };
    var window = try open(&root,
        \\.turned { direction: rtl; unicode-bidi: isolate; padding: 3px; all: initial }
        \\.page { color: #ff0000; font-size: 20px; --tone: #00ff00 }
        \\.row { flex-direction: row-reverse; padding: 3px; background-color: #123456; gap: 2px }
        \\.widget { all: initial; border-color: var(--tone); border-width: 1px }
    );
    defer window.deinit();
    const widget = computed(&window, .named("widget"));
    try testing.expectEqual(style.Direction.row, widget.direction);
    try testing.expect(!widget.reverse);
    // The element's own padding goes with the rest, as an author rule over
    // its style attribute.
    try testing.expectEqual(Edges.all(4), widget.padding);
    try testing.expectEqual(Color.transparent, widget.background);
    try testing.expectEqual(0, widget.row_gap.px);
    // The custom property still inherits.
    try testing.expectEqual(Color.rgb(0x00ff00), widget.border_color);
    try testing.expectEqual(Color.rgb(0x000000), textColor(&window, .named("widget")));
    try testing.expectEqual(16, inherited(&window, .named("widget")).size);
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("kept")));
    const turned = computed(&window, .named("turned"));
    try testing.expectEqual(Edges.all(0), turned.padding);
    try testing.expectEqual(.right_to_left, turned.text_direction.?);
    try testing.expectEqual(.isolate, turned.unicode_bidi);
}

test "an important declaration in the author origin wins over every normal one, whatever the selector (css-cascade-5 example 19)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("hidden"), .attributes = &.{.{ .name = .named("hidden") }}, .classes = classes(&.{"shown"}) } },
        .{ .box = .{ .id = .named("shown"), .classes = classes(&.{"shown"}) } },
    } };
    var window = try open(&root,
        \\[hidden] { display: none !important; }
        \\#hidden.shown.shown { display: block }
        \\.shown { display: grid }
    );
    defer window.deinit();
    try testing.expectEqual(@import("../classes.zig").Display.none, computed(&window, .named("hidden")).display);
    try testing.expectEqual(@import("../classes.zig").Display.grid, computed(&window, .named("shown")).display);
}

test "layers of one name are one layer, and a nested layer is its own (css-cascade-5 examples 23 to 26 and 31)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("p"), .tag = .named("p"), .classes = classes(&.{ "a", "b", "c", "d" }) } },
    } };
    var window = try open(&root,
        \\@layer default, theme, components;
        \\@layer default { .a { padding: 1px } }
        \\@layer theme { .a { padding: 2px } }
        \\@layer default { .a { padding: 3px } }
        \\@layer base { p { gap: 1px } }
        \\@layer framework {
        \\  @layer base { p { gap: 2px; margin-top: 2px } }
        \\  @layer theme { p { margin-top: 3px } }
        \\}
        \\@layer framework.base { p { margin-top: 4px } }
        \\@layer { .b { margin-left: 1px } }
        \\@layer { .b { margin-left: 2px } }
        \\@layer { @layer foo { .c { margin-right: 1px } } @layer bar { .c { margin-right: 2px } } @layer foo { .c { margin-right: 3px } } }
        \\@layer { @layer foo { .d { margin-bottom: 1px } } }
        \\@layer { @layer bar { .d { margin-bottom: 2px } } @layer foo { .d { margin-bottom: 3px } } }
    );
    defer window.deinit();
    const p = computed(&window, .named("p"));
    // The statement put `theme` after `default`, and the second `default`
    // block joins the first (examples 23 and 31).
    try testing.expectEqual(Edges.all(2), p.padding);
    // `framework.base` comes after the top-level `base`, and a later
    // `framework.base` block joins it, before `framework.theme` (examples
    // 24 and 25).
    try testing.expectEqual(2, p.row_gap.px);
    try testing.expectEqual(style.Length{ .fixed = 3 }, p.margin_top);
    // Each anonymous layer is its own (example 26): the later wins, two
    // `foo` inside one anonymous layer are one, and two inside two are two.
    try testing.expectEqual(style.Length{ .fixed = 2 }, p.margin_left);
    try testing.expectEqual(style.Length{ .fixed = 2 }, p.margin_right);
    try testing.expectEqual(style.Length{ .fixed = 3 }, p.margin_bottom);
}

test "@layer and @media mix, the rules inside each applying in its layer (css-cascade-5 example 30)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("h1"), .tag = .named("h1") }, .text = "Title" },
    } };
    const sheet =
        \\@layer framework {
        \\  h1, h2 { color: maroon; background: white;}
        \\  @media (prefers-color-scheme: dark) {
        \\    h1, h2 { color: red; background: black; }
        \\  }
        \\}
    ;
    var window = try open(&root, sheet);
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x800000), textColor(&window, .named("h1")));
    try testing.expectEqual(Color.rgb(0xffffff), computed(&window, .named("h1")).background);
    window.setPreferences(.{ .color_scheme = .dark });
    try window.frame();
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("h1")));
    try testing.expectEqual(Color.rgb(0x000000), computed(&window, .named("h1")).background);
}

test "revert-rule rolls back as if its style rule were not there (css-cascade-5 example 33)" {
    // zui has no `if()`, so the example's `else` branch is written alone.
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("div"), .tag = .named("div"), .classes = classes(&.{"apply-sharp"}) } },
        .{ .box = .{ .id = .named("same"), .tag = .named("div"), .classes = classes(&.{"same"}) } },
        .{ .box = .{ .id = .named("custom"), .tag = .named("div"), .classes = classes(&.{"custom"}) } },
    } };
    var window = try open(&root,
        \\div { border-radius: 5px; --mode: round; }
        \\.apply-sharp { border-radius: revert-rule; }
        \\.same { border-radius: 2px; border-radius: revert-rule; padding: revert-rule }
        \\.custom { --mode: sharp; --mode: revert-rule; padding: 2px }
        \\.custom { padding: var(--mode, 9px) }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Corners.all(5), computed(&window, .named("div")).radius);
    // The rule's own earlier declaration goes with it, and with no other
    // rule `padding` is zui's default.
    try testing.expectEqual(geometry.Corners.all(5), computed(&window, .named("same")).radius);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("same")).padding);
    // A custom property rolls back to `div`'s `round`, which no padding
    // takes, so the padding is unset.
    try testing.expectEqual(Edges.all(0), computed(&window, .named("custom")).padding);
}

test "border-width: inherit takes the parent's computed widths, and an unset width is the initial one (css-cascade-5 stages (b) and (c))" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
        .{ .box = .{ .id = .named("c"), .classes = classes(&.{"c"}) } },
    } };
    var window = try open(&root, ".outer { border-width: 4.2px } .b { border-width: inherit } .c { padding: 1px }");
    defer window.deinit();
    try testing.expectEqual(Edges.all(4), computed(&window, .named("b")).border_widths);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("c")).border_widths);
    try testing.expectEqual(style.Sizing.auto, computed(&window, .named("c")).width);
}

test "inherit takes nothing from a rule that does not apply to the parent now" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) } },
        .{ .box = .{ .id = .named("after"), .classes = classes(&.{"after"}) } },
    } };
    // A rule of a state that the parent is not in, and one behind a gate
    // that is shut.
    for ([_][]const u8{ ".outer:hover { margin-bottom: 7px }", "@media (width > 4000px) { .outer { margin-bottom: 7px } }" }) |rule| {
        var buffer: [256]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".outer {{ display: block }} .inner {{ height: 10px; margin-bottom: inherit }} .after {{ height: 10px }} {s}", .{rule});
        var window = try open(&root, sheet);
        defer window.deinit();
        errdefer std.debug.print("{s}\n", .{rule});
        try testing.expectEqual(10, rect(&window, .named("after")).y);
    }
}

test "an inherited property takes the parent's computed value, not its specified one (css-cascade-4 §inheriting)" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
    } };
    var window = try open(&root, ".outer { font-size: 10px; line-height: 2em } .inner { font-size: 30px }");
    defer window.deinit();
    // `2em` computes to 20 pixels on the outer element, and the inner one
    // inherits 20 pixels, not twice its own 30.
    try testing.expectEqual(20, inherited(&window, .named("outer")).line_height);
    try testing.expectEqual(20, inherited(&window, .named("inner")).line_height);
}

test "a line height of no length leaves a line no height, as the number 0 does (CSS 2.2 §10.8.1)" {
    for ([_][]const u8{ ".p { line-height: 0px }", ".p { line-height: 0 }", ".p { font-size: 0; font: 20px/0% Ahem }" }) |sheet| {
        const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) }, .text = "a" }} };
        var window = try open(&root, sheet);
        defer window.deinit();
        errdefer std.debug.print("{s}\n", .{sheet});
        try testing.expectEqual(0, rect(&window, .named("p")).h);
    }
}

test "the root inherits the initial values (css-cascade-4 §inheriting)" {
    const root: Element = .{ .box = .{ .id = .named("root"), .classes = classes(&.{"root"}) }, .text = "a" };
    var window = try open(&root, ".root { font-size: inherit; color: unset; padding: inherit }");
    defer window.deinit();
    try testing.expectEqual(16, inherited(&window, .named("root")).size);
    try testing.expectEqual(Color.rgb(0x000000), textColor(&window, .named("root")));
    try testing.expectEqual(Edges.all(0), computed(&window, .named("root")).padding);
}

test "the specificity of :is(), :where(), :nth-child(of) and :not() orders rules as Selectors 4 §specificity-rules says" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("em"), .tag = .named("em"), .classes = classes(&.{ "a", "b", "c", "qux" }) } },
        .{ .box = .{ .tag = .named("li"), .classes = classes(&.{"item"}) } },
        .{ .box = .{ .id = .named("li"), .tag = .named("li"), .classes = classes(&.{"item"}) } },
        .{ .box = .{ .id = .named("p"), .tag = .named("p"), .classes = classes(&.{ "a", "b", "c", "d" }) } },
    } };
    var window = try open(&root,
        \\:is(em, #foo) { padding: 1px }
        \\.a.b.c { padding: 2px }
        \\em.qux { gap: 1px }
        \\.qux:where(em, #foo#bar#baz) { gap: 2px }
        \\:nth-child(even of li, .item) { margin-top: 1px }
        \\li.item { margin-top: 2px }
        \\:not(em, strong#foo) { margin-left: 1px }
        \\.a.b.c.d { margin-left: 2px }
    );
    defer window.deinit();
    const em = computed(&window, .named("em"));
    // (1,0,0) over (0,3,0), though `#foo` is not what matched.
    try testing.expectEqual(Edges.all(1), em.padding);
    // (0,1,1) over (0,1,0), though the second comes later.
    try testing.expectEqual(1, em.row_gap.px);
    // (0,2,0) over (0,1,1).
    try testing.expectEqual(style.Length{ .fixed = 1 }, computed(&window, .named("li")).margin_top);
    // (1,0,1) over (0,4,0).
    try testing.expectEqual(style.Length{ .fixed = 1 }, computed(&window, .named("p")).margin_left);
}

test "& counts the selectors of its rule that name no pseudo-element (CSS Nesting §nest-selector)" {
    const root: Element = .{ .box = .{ .tag = .named("main") }, .children = &.{
        .{ .box = .{ .id = .named("div"), .tag = .named("div") } },
    } };
    // `:is()` drops `::before`, so `& *` is as specific as `* *`.
    var window = try open(&root,
        \\div { padding: 1px }
        \\*, ::before { & * { padding: 2px } }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(1), computed(&window, .named("div")).padding);
}

test "the selectors of Selectors 4 §specificity-rules rank in the order of their specificities" {
    const Rules = @import("Rules.zig");
    const selectors = [_][]const u8{ "*", "LI", "UL LI", "UL OL+LI", "H1 + *[REL=up]", "UL OL LI.red", "LI.red.level", "#x34y", "#s12:not(FOO)", ".foo :is(.bar, #baz)" };
    const expected = [_][3]u8{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 0, 2 }, .{ 0, 0, 3 }, .{ 0, 1, 1 }, .{ 0, 1, 3 }, .{ 0, 2, 1 }, .{ 1, 0, 0 }, .{ 1, 0, 1 }, .{ 1, 1, 0 } };
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    // Written from the most specific down, so that order of appearance
    // would put them the other way.
    var i = selectors.len;
    while (i > 0) {
        i -= 1;
        try source.print(testing.allocator, "{s} {{ padding: {d}px }}\n", .{ selectors[i], i });
    }
    var rules: Rules = undefined;
    try rules.init(testing.allocator, source.items, null);
    defer rules.deinit(testing.allocator);
    for (rules.ranks, 0..) |ranks, entry| {
        const at = selectors.len - 1 - rules.index.entries[entry].rule;
        const abc = expected[at];
        try testing.expectEqual(Rules.packSpecificity(.{ .a = abc[0], .b = abc[1], .c = abc[2] }), ranks.normal.specificity);
        if (entry == 0) continue;
        // Every rank is above that of each less specific selector.
        const before = selectors.len - 1 - rules.index.entries[entry - 1].rule;
        try testing.expect(rules.ranks[entry - 1].of(rules.applicationsOf(@intCast(entry - 1))[0]).isBelow(ranks.of(rules.applicationsOf(@intCast(entry))[0])) == (before < at));
    }
}

/// `len` boxes, each inside the one before it and with a class of its own.
const Nest = struct {
    pub const Props = struct {};

    const len = 4;

    pub fn render(_: *Nest, ui: *Ui, _: Props) !void {
        const a = ui.open(.{ .id = .named("a"), .classes = classes(&.{"a"}) });
        defer ui.close(a);
        const b = ui.open(.{ .id = .named("b"), .classes = classes(&.{"b"}) });
        defer ui.close(b);
        const c = ui.open(.{ .id = .named("c"), .classes = classes(&.{"c"}) });
        defer ui.close(c);
        ui.close(ui.open(.{ .id = .named("d"), .classes = classes(&.{"d"}) }));
    }
};

/// A box whose class the props turn on, around a `Nest` in a view of its own.
const Around = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Around, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .classes = if (props.is_on.*) classes(&.{"on"}) else &.{} });
        defer ui.close(box);
        _ = ui.mount(Nest, .{}, .{});
    }
};

test "an element that a body around its view reaches in the frame that forgets the groups takes what its parent hands down" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{ .is_on = &is_on }, .{ .sheet =
        \\.a { font-size: 10px } .b { font-size: 2em } .c { font-size: 2em }
        \\.d { width: 1em; height: 1em } .on .d { width: 2em }
    });
    defer window.deinit();
    window.core.groups.limit = 2;
    try window.frame();
    const nest = window.core.views.items(.children)[Core.root].items[0];
    const last = Nest.len - 1;
    try testing.expectEqual(style.Sizing{ .fixed = 40 }, window.core.tapeOf(nest).nodes.items(.layout)[last].width);
    try testing.expect(window.core.groups.count() > window.core.groups.limit);
    is_on = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(style.Sizing{ .fixed = 80 }, window.core.tapeOf(nest).nodes.items(.layout)[last].width);
}

test "an element whose last rule that sets a margin, a transform or a visibility stops matching as the pointer leaves one around it has them no more" {
    const outer: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"card"}) } }} };
    // A view with a transform reads the records of each element it restyles.
    for ([_][]const u8{ "", ".card { width: 50px; height: 20px }" }) |own| for ([_][]const u8{ "", "transform: scale(2)" }) |transform| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ ".outer { width: 200px; height: 100px } .outer:hover .card { margin-left: 30px; visibility: hidden; ", transform, " }", own });
        defer testing.allocator.free(sheet);
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .root = &outer }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const tape = &window.core.views.items(.tape)[0];
        for (0..2) |_| {
            try testing.expectEqual(0, tape.nodes.items(.rect)[1].x);
            try testing.expect(!visibility.isHidden(tape, 1));
            try testing.expectEqual(null, tape.transformOf(1));
            try window.dispatch(.{ .pointer_move = .{ .x = 150, .y = 50 } });
            try window.frame();
            try testing.expectEqual(30, tape.nodes.items(.rect)[1].x);
            try testing.expect(visibility.isHidden(tape, 1));
            try testing.expectEqual(transform.len != 0, tape.transformOf(1) != null);
            try window.dispatch(.{ .pointer_move = .{ .x = 350, .y = 250 } });
            try window.frame();
            try testing.expectEqual(0, window.core.stats.views_rendered);
        }
        try window.setSheet(null, null);
        try window.frame();
        try testing.expectEqual(0, tape.nodes.items(.rect)[1].x);
    };
}
