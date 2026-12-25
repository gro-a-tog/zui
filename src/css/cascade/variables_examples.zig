//! The examples of css-variables-1 as computed-style tests, each at run
//! time through a window styled by a sheet, and in the compiler where a
//! class of a sheet compiled at build time takes it. An example's number is
//! its place among the `example` blocks of `Overview.bs` in
//! `w3c/csswg-drafts` at commit `000c02cea947cebdde12450a7532e349636e75ae`.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const text = @import("../../text.zig");
const Ui = @import("../../Ui.zig");
const Backend = @import("../../testing.zig").Backend;
const TestWindow = @import("../../testing.zig").Window;
const Core = @import("../../Window.zig");
const classes_compiled = @import("../classes.zig");
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const Color = geometry.Color;
const Edges = geometry.Edges;
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;
const textColor = examples.textColor;

test "custom properties of :root reach a var() in a rule for any element (css-variables-1 examples 1 and 4)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("foo") }, .children = &.{
            .{ .box = .{ .id = .named("h1"), .tag = .named("h1") }, .text = "Title" },
        } },
    } };
    var window = try open(&root,
        \\:root {
        \\  --main-color: #06c;
        \\  --accent-color: #006;
        \\  --header-color: #06c;
        \\}
        \\#foo h1 { color: var(--main-color); }
        \\h1 { background-color: var(--header-color); border-color: var(--accent-color) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x0066cc), textColor(&window, .named("h1")));
    const h1 = computed(&window, .named("h1"));
    try testing.expectEqual(Color.rgb(0x0066cc), h1.background);
    try testing.expectEqual(Color.rgb(0x000066), h1.border_color);
}

test "custom property names compare code point by code point (css-variables-1 examples 2 and 3)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("lower"), .classes = classes(&.{"lower"}) } },
        .{ .box = .{ .id = .named("upper"), .classes = classes(&.{"upper"}) } },
        .{ .box = .{ .id = .named("composed"), .classes = classes(&.{"composed"}) } },
        .{ .box = .{ .id = .named("combining"), .classes = classes(&.{"combining"}) } },
        .{ .box = .{ .id = .named("test"), .classes = classes(&.{"test"}) } },
    } };
    var window = try open(&root,
        \\:root { --foo: #000001; --FOO: #000002; --foó: #000003; --foó: #000004 }
        \\:root { --fijord: red; --fĳord: green; --ﬁjord: blue }
        \\.lower { background-color: var(--foo) }
        \\.upper { background-color: var(--FOO) }
        \\.composed { background-color: var(--foó) }
        \\.combining { background-color: var(--foó) }
        \\.test { background-color: var(--fijord) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x000001), computed(&window, .named("lower")).background);
    try testing.expectEqual(Color.rgb(0x000002), computed(&window, .named("upper")).background);
    try testing.expectEqual(Color.rgb(0x000003), computed(&window, .named("composed")).background);
    try testing.expectEqual(Color.rgb(0x000004), computed(&window, .named("combining")).background);
    // The ligatures make two other properties, and the test patch is red.
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("test")).background);
}

test "the cascade picks each element's custom property, and its descendants inherit it (css-variables-1 example 5)" {
    const root: Element = .{ .box = .{ .tag = .named("html") }, .children = &.{
        .{ .box = .{ .id = .named("p"), .tag = .named("p") }, .text = "I inherited blue from the root element!" },
        .{ .box = .{ .id = .named("div"), .tag = .named("div") }, .text = "I got green set directly on me!" },
        .{ .box = .{ .id = .named("alert"), .tag = .named("div") }, .text = "While I got red set directly on me!", .children = &.{
            .{ .box = .{ .id = .named("inner"), .tag = .named("p") }, .text = "I'm red too, because of inheritance!" },
        } },
    } };
    var window = try open(&root,
        \\:root { --color: blue; }
        \\div { --color: green; }
        \\#alert { --color: red; }
        \\* { color: var(--color); }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x0000ff), textColor(&window, .named("p")));
    try testing.expectEqual(Color.rgb(0x008000), textColor(&window, .named("div")));
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("alert")));
    try testing.expectEqual(Color.rgb(0xff0000), textColor(&window, .named("inner")));
}

test "a custom property takes any tokens, and a property whose var() makes a value it does not take is unset (css-variables-1 example 7)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
    } };
    var window = try open(&root,
        \\.a { --foo: if(x > 5) this.width = 10; padding: 3px; background-color: red }
        \\.a { padding: var(--foo); --not-a-color: 20px; background-color: var(--not-a-color) }
    );
    defer window.deinit();
    const a = computed(&window, .named("a"));
    // Invalid at computed-value time is `unset`, which is the initial value
    // of a property that does not inherit (css-values-5).
    try testing.expectEqual(Edges.all(0), a.padding);
    try testing.expectEqual(Color.transparent, a.background);
}

test "a var() takes its fallback where its custom property is not set (css-variables-1 example 8)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"component"}) }, .children = &.{
        .{ .box = .{ .id = .named("header"), .classes = classes(&.{"header"}) }, .text = "Header" },
        .{ .box = .{ .id = .named("text"), .classes = classes(&.{"text"}) }, .text = "Text" },
    } };
    var window = try open(&root,
        \\.component .header { color: var(--header-color, blue); }
        \\.component .text { color: var(--text-color, black); }
        \\.component { --text-color: #080; }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x0000ff), textColor(&window, .named("header")));
    try testing.expectEqual(Color.rgb(0x008800), textColor(&window, .named("text")));
}

test "custom properties in a cycle are guaranteed-invalid (css-variables-1 example 9)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
    } };
    var window = try open(&root,
        \\:root {
        \\  --one: calc(var(--two) + 20px);
        \\  --two: calc(var(--one) - 20px);
        \\  --three: var(--four, 1px);
        \\  --four: var(--three, 2px);
        \\}
        \\.a { padding: 5px; gap: 5px; width: 30px }
        \\.a { padding: var(--one); gap: var(--two, 7px); width: var(--one, var(--two)); margin-top: var(--three, 9px) }
    );
    defer window.deinit();
    const a = computed(&window, .named("a"));
    try testing.expectEqual(Edges.all(0), a.padding);
    // A fallback inside the cycle does not save it: both are
    // guaranteed-invalid, and the outer fallback stands in.
    try testing.expectEqual(style.Length{ .fixed = 9 }, a.margin_top);
    // A fallback stands in for a guaranteed-invalid custom property.
    try testing.expectEqual(7, a.row_gap.px);
    try testing.expectEqual(style.Sizing.auto, a.width);
}

test "a declaration whose var() holds a `;` or a `!` outside a block is dropped (css-variables-1 §using-variables)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("bang"), .classes = classes(&.{"bang"}) }, .text = "a" },
        .{ .box = .{ .id = .named("semicolon"), .classes = classes(&.{"semicolon"}) }, .text = "a" },
        .{ .box = .{ .id = .named("important"), .classes = classes(&.{"important"}) }, .text = "a" },
        .{ .box = .{ .id = .named("block"), .classes = classes(&.{"block"}) }, .text = "a" },
        .{ .box = .{ .id = .named("dashes"), .classes = classes(&.{"dashes"}) }, .text = "a" },
    } };
    var window = try open(&root,
        \\.bang { --a: #008000; --a: var(--b,!); color: var(--a) }
        \\.semicolon { --a: #008000; color: #008000; color: var(--a,;) }
        \\.important { --a: #008000; --a: var(--b, !important); color: var(--a) }
        \\.block { --a: #008000; color: #ff0000; color: var(--a, (!) [;]) }
        \\.dashes { --: #ff0000; color: var(--, #008000) }
    );
    defer window.deinit();
    inline for (.{ "bang", "semicolon", "important", "block", "dashes" }) |name| {
        errdefer std.debug.print("wrong color: {s}\n", .{name});
        try testing.expectEqual(Color.rgb(0x008000), textColor(&window, .named(name)));
    }
}

test "@supports takes a var() that a declaration may hold, and a custom property of any value (css-variables-1 §using-variables)" {
    const holds = [_][]const u8{
        "(color: var(--a,))",         "(color: var(--a, ))",  "(color: var(--a,/**/))", "(color: var(--a,/**/a))",
        "(color: var(--a,(;)))",      "(color: var(--a , ))", "(--a: )",                "(--a:)",
        "(--a: var(--b) !important)", "(--a: [!])",
    };
    const fails = [_][]const u8{
        "(color: var(--a);)", "(--a: var(--b,!))", "(--a: var(--b,!important))", "(--a: var(--b) !important !important)",
        "(--a: var(--b,;))",  "(--a: var(--b);)",  "(--: a)",                    "(color:)",
    };
    @setEvalBranchQuota(10_000);
    inline for (holds ++ fails, 0..) |condition, i| {
        const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) }, .text = "a" }} };
        var window = try open(&root, "@supports " ++ condition ++ " { .a { color: #008000 } }");
        defer window.deinit();
        errdefer std.debug.print("wrong truth: {s}\n", .{condition});
        try testing.expectEqual(i < holds.len, std.meta.eql(Color.rgb(0x008000), textColor(&window, .named("a"))));
    }
}

test "@supports asks of an at-rule, a font's format and technology, and one whole selector (css-conditional-5 §at-supports-ext)" {
    const holds = [_][]const u8{
        "at-rule(@media)",           "at-rule( @support\\73 )", "at-rule(@-webkit-keyframes)",
        "font-format(WOFF2)",        "font-tech(color-COLRv0)", "selector(a > b:is(.c, .d))",
        "not selector(::-webkit-x)", "not selector(a, b)",      "not selector(:is(:foo, .a))",
    };
    const fails = [_][]const u8{
        "at-rule(@page)",          "at-rule(@charset)",      "at-rule(media)", "at-rule(@media @layer)",
        "font-format(svg)",        "font-format(\"woff2\")", "font-format()",  "font-format(woff, woff2)",
        "font-tech(color-COLRv1)", "font-tech(incremental)",
    };
    @setEvalBranchQuota(10_000);
    inline for (holds ++ fails, 0..) |condition, i| {
        const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) }, .text = "a" }} };
        var window = try open(&root, "@supports " ++ condition ++ " { .a { color: #008000 } }");
        defer window.deinit();
        errdefer std.debug.print("wrong truth: {s}\n", .{condition});
        try testing.expectEqual(i < holds.len, std.meta.eql(Color.rgb(0x008000), textColor(&window, .named("a"))));
    }
}

test "the name a var() looks up may come from a var() (css-variables-1 example 10)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
    } };
    var window = try open(&root,
        \\:root {
        \\  --other: 10px;
        \\  --myvar: --other;
        \\  --result: var(var(--myvar));
        \\}
        \\.a { padding: var(--result) }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(10), computed(&window, .named("a")).padding);
}

/// A page whose element of class `class` sets a custom property that a
/// view it mounts reads, and the times that view's body ran.
const Handing = struct {
    pub const Props = struct { class: *const Tape.Class, runs: *u32 };

    pub fn render(_: *Handing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = (props.class)[0..1] });
        defer ui.close(page);
        _ = ui.mount(Inner, .{ .runs = props.runs }, .{});
    }

    const Inner = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            props.runs.* += 1;
            ui.close(ui.open(.{ .classes = classes(&.{"card"}) }));
        }
    };
};

/// The style the cascade computed for the first element of view `row`.
fn first(window: *const TestWindow, row: u32) Style {
    return window.core.styles.?.declaredOf(&window.core.views.items(.tape)[row], 0) catch @panic("out of memory");
}

test "a custom property reaches a view mounted inside, which a change restyles with no body" {
    var class: Tape.Class = .named("small");
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Handing, .{ .class = &class, .runs = &runs }, .{
        .sheet = ".small { --pad: 2px } .large { --pad: 9px } .card { padding: var(--pad) }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Edges.all(2), first(&window, 1).padding);
    try testing.expectEqual(1, runs);
    class = .named("large");
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Edges.all(9), first(&window, 1).padding);
    try testing.expectEqual(1, runs);
}

test "a warm frame allocates nothing while var() and em resolve" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var class: Tape.Class = .named("small");
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Handing, .{ .class = &class, .runs = &runs }, .{
        .sheet = ".small { --pad: 2px; font-size: 20px } .card { padding: var(--pad) 1em; width: 10vw; border-color: currentcolor; --own: var(--pad) }",
    });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
    }
    try testing.expectEqual(Edges.symmetric(20, 2), first(&window, 1).padding);
}

test "a class compiled in the compiler reads var() as css-variables-1's examples do where it can" {
    const app = comptime classes_compiled.sheet(
        \\:root { --main-color: #06c; --other: 10px; --myvar: --other; --result: var(var(--myvar)) }
        \\:root { --one: calc(var(--two) + 20px); --two: calc(var(--one) - 20px) }
        \\.h1 { color: var(--main-color) }
        \\.result { padding: var(--result) }
        \\.header { color: var(--header-color, blue) }
        \\.cyclic { gap: var(--two, 7px) }
    );
    try testing.expectEqual(Color.rgb(0x0066cc), app.class("h1").text.color.?);
    try testing.expectEqual(Edges.all(10), app.class("result").box.padding.?);
    try testing.expectEqual(Color.rgb(0x0000ff), app.class("header").text.color.?);
    try testing.expectEqual(7, app.class("cyclic").box.gap.?);
}

test "tokens that var() puts side by side stay apart, and an escaped name is a custom property (css-variables-1 §syntax)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("joined"), .classes = classes(&.{"joined"}) } },
        .{ .box = .{ .id = .named("escaped"), .classes = classes(&.{"escaped"}) } },
    } };
    var window = try open(&root,
        \\.joined { --a: orange; background-color: #000001; background-color: var(--a)red }
        \\.escaped { -\2d a: #000002; background-color: var(--a) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.transparent, computed(&window, .named("joined")).background);
    try testing.expectEqual(Color.rgb(0x000002), computed(&window, .named("escaped")).background);
}

test "a var() that gives only a CSS-wide keyword acts as the keyword (css-variables-1 §substitute-a-var)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inherit"), .classes = classes(&.{"inherit"}) } },
        .{ .box = .{ .id = .named("initial"), .classes = classes(&.{"initial"}) } },
        .{ .box = .{ .id = .named("custom"), .classes = classes(&.{"custom"}) } },
        .{ .box = .{ .id = .named("dropped"), .classes = classes(&.{"dropped"}) } },
    } };
    var window = try open(&root,
        \\.outer { --above: #000001; background-color: #000002 }
        \\.inherit { background-color: var(--unknown, inherit) }
        \\.initial { background-color: #000003; background-color: var(--unknown, initial) }
        \\.custom { --above: var(--unknown, unset); background-color: var(--above, #000004) }
        \\.dropped { --above: var(--unknown, initial); background-color: var(--above, #000005) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x000002), computed(&window, .named("inherit")).background);
    try testing.expectEqual(Color.transparent, computed(&window, .named("initial")).background);
    try testing.expectEqual(Color.rgb(0x000001), computed(&window, .named("custom")).background);
    try testing.expectEqual(Color.rgb(0x000005), computed(&window, .named("dropped")).background);
}

test "the window tells its text stack the families, features and palettes that a var() names" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"a"}) } },
        .{ .box = .{ .classes = classes(&.{"b"}) } },
    } };
    var window = try open(&root,
        \\:root { --family: Lato; --feature: "smcp"; --share: 30% }
        \\.a { font-family: var(--family), serif }
        \\.b { font: 10px var(--family); font-feature-settings: var(--feature); font-palette: palette-mix(light var(--share), dark) }
    );
    defer window.deinit();
    const resolver = &window.core.styles.?.resolver;
    try testing.expect(!resolver.has_new_names);
    const lists = resolver.named.?.lists.items;
    try testing.expectEqual(2, lists.len);
    try testing.expectEqualStrings("Lato", lists[0].entries[0].name);
    try testing.expectEqual(text.Family.serif, lists[0].entries[1].generic);
    try testing.expectEqual(1, lists[1].entries.len);
    try testing.expectEqual(1, resolver.named.?.feature_lists.items.len);
    try testing.expectEqual(1, resolver.named.?.mixes.items.len);
    try testing.expectEqual(30, resolver.named.?.mixes.items[0].parts[0].percentage);
}

/// The testing stack, which keeps the families it is told, as a stack of
/// fonts does.
const NamedText = struct {
    pub const Options = Backend.Text.Options;

    inner: Backend.Text,
    told: [4]text.Family = undefined,
    len: usize = 0,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, options: Options) !NamedText {
        return .{ .inner = try .init(gpa, io, options) };
    }

    pub fn deinit(stack: *NamedText) void {
        stack.inner.deinit();
    }

    pub fn matchFont(stack: *NamedText, font: text.Font) !text.FontId {
        return stack.inner.matchFont(font);
    }

    pub fn metrics(stack: *NamedText, font: text.FontId, px: f32) text.Metrics {
        return stack.inner.metrics(font, px);
    }

    pub fn shape(stack: *NamedText, gpa: std.mem.Allocator, bytes: []const u8, font: text.FontId, px: f32, direction: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) !void {
        return stack.inner.shape(gpa, bytes, font, px, direction, out);
    }

    pub fn rasterize(stack: *NamedText, gpa: std.mem.Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
        return stack.inner.rasterize(gpa, key, out);
    }

    pub fn addFamily(stack: *NamedText, family: text.Family, _: []const text.Family.Entry) !bool {
        if (std.mem.findScalar(text.Family, stack.told[0..stack.len], family) != null) return false;
        stack.told[stack.len] = family;
        stack.len += 1;
        return true;
    }
};

test "a list of families that a var() names costs the first frame no layout more than one written out" {
    const NamedBackend = struct {
        pub const Platform = Backend.Platform;
        pub const Renderer = Backend.Renderer;
        pub const Text = NamedText;
    };
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"a"}) }, .text = "a" },
        .{ .box = .{ .classes = classes(&.{"b"}) }, .text = "b" },
    } };
    for ([_][]const u8{
        ".a { font-family: Lato, serif } .b { font: 10px Lato }",
        ":root { --family: Lato } .a { font-family: var(--family), serif } .b { font: 10px var(--family) }",
    }) |sheet| {
        var window: Core.Window(NamedBackend) = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(2, window.text.stack.len);
        try testing.expectEqual(1, window.core.stats.layouts);
    }
}
