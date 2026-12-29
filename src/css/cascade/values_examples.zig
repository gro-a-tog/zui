//! The examples of css-values-4 on units, the math functions and computed
//! values as computed-style tests, at run time and in the compiler. An
//! example's number is its place among the `example` blocks of `Overview.bs`
//! in `w3c/csswg-drafts` at commit
//! `000c02cea947cebdde12450a7532e349636e75ae`.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const classes_compiled = @import("../classes.zig");
const examples = @import("examples.zig");
const Edges = geometry.Edges;
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const inherited = examples.inherited;
const open = examples.open;

/// The font size of the first glyph painted inside the element named `id`,
/// whose text the testing text stack makes half as wide as its size.
fn fontSize(window: *const TestWindow, id: Tape.Id) !f32 {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const box = examples.rect(window, id);
    for (records) |record| {
        if (record.kind != .glyph) continue;
        if (record.rect.x < box.x or record.rect.y < box.y or record.rect.x >= box.x + box.w or record.rect.y >= box.y + box.h) continue;
        return record.rect.w * 2;
    }
    return error.TestUnexpectedResult;
}

fn expectNear(expected: f32, actual: f32) !void {
    try testing.expectApproxEqAbs(expected, actual, 1e-3);
}

test "absolute lengths compute to pixels by the table of §absolute-lengths (css-values-4 example 26)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("h1"), .classes = classes(&.{"h1"}) } },
        .{ .box = .{ .id = .named("h2"), .classes = classes(&.{"h2"}) }, .text = "a" },
        .{ .box = .{ .id = .named("h3"), .classes = classes(&.{"h3"}) } },
        .{ .box = .{ .id = .named("h4"), .classes = classes(&.{"h4"}) }, .text = "a" },
        .{ .box = .{ .id = .named("pica"), .classes = classes(&.{"pica"}) }, .text = "a" },
        .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) }, .text = "a" },
    } };
    // zui maps no `word-spacing` or `letter-spacing`, so `padding` takes
    // their millimeters and quarter-millimeters.
    const sheet =
        \\.h1 { margin: 0.5in }
        \\.h2 { line-height: 3cm }
        \\.h3 { padding: 4mm 1Q }
        \\.h4 { font-size: 12pt }
        \\.pica { font-size: 1pc }
        \\.p { font-size: 12px }
    ;
    var window = try open(&root, sheet);
    defer window.deinit();
    try testing.expectEqual(style.Length{ .fixed = 48 }, computed(&window, .named("h1")).margin_top);
    try expectNear(3 * 96.0 / 2.54, inherited(&window, .named("h2")).line_height);
    try testing.expectEqual(Edges.symmetric(96.0 / 101.6, 4 * 96.0 / 25.4), computed(&window, .named("h3")).padding);
    try expectNear(16, try fontSize(&window, .named("h4")));
    try expectNear(16, try fontSize(&window, .named("pica")));
    try expectNear(12, try fontSize(&window, .named("p")));

    const app = comptime classes_compiled.sheet(sheet);
    try testing.expectEqual(style.Length{ .fixed = 48 }, app.class("h1").box.margin.?.top);
    try expectNear(16, app.class("h4").text.size.?);
    try expectNear(16, app.class("pica").text.size.?);
}

test "em is the element's font size, and the parent's in font-size (css-values-4 example 22, css-cascade-5 stage (f))" {
    const root: Element = .{ .box = .{ .id = .named("parent"), .classes = classes(&.{"parent"}) }, .children = &.{
        .{ .box = .{ .id = .named("h1"), .tag = .named("h1") }, .text = "a" },
        .{ .box = .{ .id = .named("stage"), .classes = classes(&.{"stage"}) }, .text = "a" },
    } };
    var window = try open(&root,
        \\.parent { font-size: 20px }
        \\h1 { line-height: 1.2em }
        \\h1 { font-size: 1.2em }
        \\.stage { font-size: 11.75px }
        \\.stage { font-size: 1.2em; padding: 1em }
    );
    defer window.deinit();
    const h1 = inherited(&window, .named("h1"));
    // The font size is 1.2 times the inherited 20, and the line height 1.2
    // times that.
    try expectNear(24, h1.size);
    try expectNear(28.8, h1.line_height);
    // The table of css-cascade-5 §stages-examples: 1.2em of the parent's
    // font size, whatever the rule before set.
    try expectNear(24, inherited(&window, .named("stage")).size);
    try testing.expectEqual(Edges.all(24), computed(&window, .named("stage")).padding);

    const app = comptime classes_compiled.sheet(".h1 { font-size: 20px; line-height: 1.2em; padding: 0.5em }");
    try expectNear(24, app.class("h1").text.line_height.?);
    try testing.expectEqual(Edges.all(10), app.class("h1").box.padding.?);
}

test "rem is the root's font size, and the initial font size in the root's font-size" {
    const root: Element = .{ .box = .{ .id = .named("root"), .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("p"), .tag = .named("p") }, .text = "a" },
    } };
    var window = try open(&root,
        \\.root { font-size: 2rem; padding: 1rem }
        \\p { font-size: 0.5rem; padding: calc(1rem + 1em) }
    );
    defer window.deinit();
    // On the root, `rem` in `font-size` is the initial 16 pixels, and the
    // root's own font size everywhere else.
    try expectNear(32, inherited(&window, .named("root")).size);
    try testing.expectEqual(Edges.all(32), computed(&window, .named("root")).padding);
    try expectNear(16, inherited(&window, .named("p")).size);
    try testing.expectEqual(Edges.all(48), computed(&window, .named("p")).padding);
}

/// A page of one element of class `vw` with a text, and the times its
/// body ran.
const Sized = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Sized, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const box = ui.open(.{ .id = .named("vw"), .classes = classes(&.{"vw"}) });
        defer ui.close(box);
        ui.write("a", .{});
    }
};

test "viewport lengths are of the window, and a resize computes them again with no body (css-values-4 examples 23 to 25, 33, 35 and 36)" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Sized, .{ .runs = &runs }, .{
        .size = .{ .w = 800, .h = 600 },
        .sheet =
        \\.vw { font-size: 8vw; height: 100svh; width: 10lvw; min-width: 10dvw; padding: max(10 * (1vw + 1vh) / 2, 12px) 1vmin; gap: clamp(12px, 10 * (1vw + 1vh) / 2, 100px); min-height: clamp(12px, 10 * (1vw + 1vh) / 2, none) }
        ,
    });
    defer window.deinit();
    try window.frame();
    const at = examples.find(&window, .named("vw"));
    const tape = &window.core.views.items(.tape)[0];
    var vw = try window.core.styles.?.declaredOf(tape, at);
    try expectNear(64, inherited(&window, .named("vw")).size);
    // zui's window shows and hides no interface, so the small, large and
    // dynamic viewports are one.
    try testing.expectEqual(style.Sizing{ .fixed = 600 }, vw.height);
    try testing.expectEqual(style.Sizing{ .fixed = 80 }, vw.width);
    try testing.expectEqual(style.Length{ .fixed = 80 }, vw.min_width);
    try testing.expectEqual(Edges.symmetric(6, 70), vw.padding);
    try expectNear(70, vw.row_gap.px);
    // `none` leaves the clamp no maximum.
    try testing.expectEqual(style.Length{ .fixed = 70 }, vw.min_height);
    try testing.expectEqual(1, runs);

    try window.resize(.{ .w = 100, .h = 100 }, 1);
    try window.frame();
    vw = try window.core.styles.?.declaredOf(&window.core.views.items(.tape)[0], at);
    try expectNear(8, inherited(&window, .named("vw")).size);
    // The responsive type of examples 35 and 36 stops at 12 pixels.
    try testing.expectEqual(Edges.symmetric(1, 12), vw.padding);
    try expectNear(12, vw.row_gap.px);
    try testing.expectEqual(1, runs);
    try testing.expect(window.core.styles.?.stats.requeried >= 1);

    try window.resize(.{ .w = 2000, .h = 1500 }, 1);
    try window.frame();
    vw = try window.core.styles.?.declaredOf(&window.core.views.items(.tape)[0], at);
    try expectNear(100, vw.row_gap.px);
}

test "the root's font size of 100vw / 35 fits 35em across the window (css-values-4 example 33)" {
    const root: Element = .{ .box = .{ .id = .named("root"), .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("line"), .classes = classes(&.{"line"}) } },
    } };
    var window = try open(&root, ".root { font-size: calc(100vw / 35) } .line { width: 35em; height: 35rem }");
    defer window.deinit();
    try expectNear(800.0 / 35.0, inherited(&window, .named("root")).size);
    const line = computed(&window, .named("line"));
    try expectNear(800, line.width.fixed);
    try expectNear(800, line.height.fixed);
}

test "a negative math function clamps to the range of where it is used, and a negative literal is invalid (css-values-4 example 30)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
        .{ .box = .{ .id = .named("c"), .classes = classes(&.{"c"}) } },
    } };
    const sheet =
        \\.a { width: calc(5px - 10px) }
        \\.b { width: calc(-5px) }
        \\.c { width: 7px; width: -5px }
    ;
    var window = try open(&root, sheet);
    defer window.deinit();
    try testing.expectEqual(style.Sizing{ .fixed = 0 }, computed(&window, .named("a")).width);
    try testing.expectEqual(style.Sizing{ .fixed = 0 }, computed(&window, .named("b")).width);
    // The literal drops its declaration, and the one before stands.
    try testing.expectEqual(style.Sizing{ .fixed = 7 }, computed(&window, .named("c")).width);

    const app = comptime classes_compiled.sheet(sheet);
    try testing.expectEqual(style.Sizing{ .fixed = 0 }, app.class("a").box.width.?);
    try testing.expectEqual(style.Sizing{ .fixed = 0 }, app.class("b").box.width.?);
}

test "calc() follows precedence, and custom properties build a calculation piece by piece (css-values-4 example 34)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("box"), .classes = classes(&.{"aspect-ratio-box"}) } },
        .{ .box = .{ .id = .named("math"), .classes = classes(&.{"math"}) } },
    } };
    var window = try open(&root,
        \\.aspect-ratio-box {
        \\  --ar: calc(16 / 9);
        \\  --w: calc(100% / 3);
        \\  --h: calc(var(--w) / var(--ar));
        \\  width: var(--w);
        \\  height: var(--h);
        \\}
        \\.math { flex-grow: calc(2 + 3 * 4); flex-shrink: calc((2 + 3) * 4); order: calc(calc(2 + 3) * 4) }
    );
    defer window.deinit();
    const box = computed(&window, .named("box"));
    try expectNear(1.0 / 3.0, box.width.percent);
    try expectNear(1.0 / 3.0 / (16.0 / 9.0), box.height.percent);
    const math = computed(&window, .named("math"));
    try testing.expectEqual(14, math.flex_grow);
    try testing.expectEqual(20, math.flex_shrink);
    try testing.expectEqual(20, math.order);

    const app = comptime classes_compiled.sheet(".math { flex-grow: calc(2 + 3 * 4); flex-shrink: calc((2 + 3) * 4) }");
    try testing.expectEqual(14, app.class("math").box.flex.?.grow);
    try testing.expectEqual(20, app.class("math").box.flex.?.shrink);
}

test "round(), mod(), rem(), pow(), hypot() and log() compute as their examples say (css-values-4 examples 37 to 42)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("round"), .classes = classes(&.{"round"}) } },
        .{ .box = .{ .id = .named("mod"), .classes = classes(&.{"mod"}) } },
        .{ .box = .{ .id = .named("h1"), .classes = classes(&.{"h1"}) }, .text = "a" },
        .{ .box = .{ .id = .named("hypot"), .classes = classes(&.{"hypot"}) } },
        .{ .box = .{ .id = .named("log"), .classes = classes(&.{"log"}) } },
    } };
    var window = try open(&root,
        \\:root {
        \\  font-size: 16px;
        \\  --width: 130px;
        \\  --h1: calc(1rem * pow(1.5, 4));
        \\}
        \\.round { width: round(var(--width), 50px) }
        \\.mod { margin: mod(18px, 5px) rem(-18px, 5px) mod(-18px, 5px) 0 }
        \\.h1 { font-size: var(--h1) }
        \\.hypot { font-size: 20px; padding: hypot(30px, 40px) hypot(-2em) }
        \\.log { flex-grow: log(1000, 10); flex-shrink: log(8, 2) }
    );
    defer window.deinit();
    try testing.expectEqual(style.Sizing{ .fixed = 150 }, computed(&window, .named("round")).width);
    const mod = computed(&window, .named("mod"));
    try testing.expectEqual(style.Length{ .fixed = 3 }, mod.margin_top);
    try testing.expectEqual(style.Length{ .fixed = -3 }, mod.margin_right);
    try testing.expectEqual(style.Length{ .fixed = 2 }, mod.margin_bottom);
    // 5.0625rem of a root of 16 pixels.
    try expectNear(81, inherited(&window, .named("h1")).size);
    try testing.expectEqual(Edges.symmetric(40, 50), computed(&window, .named("hypot")).padding);
    const log = computed(&window, .named("log"));
    try expectNear(3, log.flex_grow);
    try expectNear(3, log.flex_shrink);

    const app = comptime classes_compiled.sheet(".mod { margin: mod(18px, 5px) rem(-18px, 5px) 0 } .hypot { padding: hypot(30px, 40px) } .log { flex-grow: log(1000, 10) }");
    try testing.expectEqual(style.Length{ .fixed = 3 }, app.class("mod").box.margin.?.top);
    try testing.expectEqual(style.Length{ .fixed = -3 }, app.class("mod").box.margin.?.right);
    try testing.expectEqual(Edges.all(50), app.class("hypot").box.padding.?);
    try expectNear(3, app.class("log").box.flex.?.grow);
}

test "a font size's percentage and em compute to pixels, and so does calc() of em (css-values-4 examples 43, 46 and 47)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"parent"}) }, .children = &.{
        .{ .box = .{ .id = .named("percent"), .classes = classes(&.{"percent"}) }, .text = "a" },
        .{ .box = .{ .id = .named("width"), .classes = classes(&.{"width"}) } },
        .{ .box = .{ .id = .named("sum"), .classes = classes(&.{"sum"}) } },
    } };
    var window = try open(&root,
        \\.parent { font-size: 20px }
        \\.percent { font-size: calc(150% + 2px) }
        \\.width { font-size: 16px; width: calc(5px + 1em) }
        \\.sum { font-size: 16px; padding: calc(20px + 30px) calc(20px + 2em) }
    );
    defer window.deinit();
    try expectNear(32, inherited(&window, .named("percent")).size);
    try testing.expectEqual(style.Sizing{ .fixed = 21 }, computed(&window, .named("width")).width);
    try testing.expectEqual(Edges.symmetric(52, 50), computed(&window, .named("sum")).padding);
}

test "a value keeps more precision than CSS asks, so a nearly opaque element and a barely flexible one keep what they say (css-values-4 example 48)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
    } };
    var window = try open(&root, ".a { opacity: 0.9999; flex-grow: 0.001 }");
    defer window.deinit();
    const a = computed(&window, .named("a"));
    try expectNear(0.9999, a.opacity);
    try testing.expect(a.opacity < 1);
    try testing.expect(a.flex_grow > 0);
}

test "a keyword of a size is a font size under a medium of 16px (css-fonts-4 §2.5.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("medium"), .classes = classes(&.{"medium"}) }, .text = "a" },
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "a" },
    } };
    var window = try open(&root, ".root { font-size: 4px } .medium { font-size: medium } .large { font-size: XX-Large }");
    defer window.deinit();
    try testing.expectEqual(16, inherited(&window, .named("medium")).size);
    try testing.expectEqual(32, inherited(&window, .named("large")).size);
}

test "sibling-index() and sibling-count() count an element's siblings that are no text (css-values-5 §tree-counting)" {
    const item = comptime classes(&.{"item"});
    var window = try open(&.{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = item }, .text = "a" },
        .{ .box = .{ .id = .named("b"), .classes = item } },
        .{ .box = .{ .id = .named("c"), .classes = item }, .children = &.{.{ .box = .{ .id = .named("only"), .classes = item } }} },
    } },
        \\.item { --n: sibling-index(); width: calc(10px * sibling-index( )); height: calc(12px / sibling-count()); min-width: calc(1px * var(--n)) }
        \\@supports (width: calc(1px * sibling-count())) and (not (width: sibling-count())) { .item { max-width: 7px } }
        \\@supports (width: calc(1px * sibling-index(2))) { .item { max-width: 9px } }
    );
    defer window.deinit();
    inline for (.{ "a", "b", "c", "only" }, [_]f32{ 10, 20, 30, 10 }, [_]f32{ 4, 4, 4, 12 }, [_]f32{ 1, 2, 3, 1 }) |id, width, height, least| {
        const found = computed(&window, .named(id));
        try testing.expectEqual(style.Sizing{ .fixed = width }, found.width);
        try testing.expectEqual(style.Sizing{ .fixed = height }, found.height);
        try testing.expectEqual(style.Length{ .fixed = least }, found.min_width);
        try testing.expectEqual(style.Length{ .fixed = 7 }, found.max_width);
    }
}

test "a registered property holds a value that counts the element's siblings" {
    var window = try open(&.{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"item"}) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"item"}) } },
    } },
        \\@property --w { syntax: "<length>"; inherits: true; initial-value: 7px }
        \\@property --ink { syntax: "<color>"; inherits: true; initial-value: black }
        \\.item { --w: calc(10px * sibling-index()); --ink: rgb(0 calc(100 * sibling-index()) 0); width: var(--w); background-color: var(--ink) }
    );
    defer window.deinit();
    inline for (.{ "a", "b" }, [_]f32{ 10, 20 }, .{ 100, 200 }) |id, width, green| {
        const found = computed(&window, .named(id));
        try testing.expectEqual(style.Sizing{ .fixed = width }, found.width);
        try testing.expectEqual(@import("../../geometry.zig").Color.rgb(green << 8), found.background);
    }
}

test "smaller and larger step from the parent's font size, and bolder from its weight (css-cascade-5 §computed)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"parent"}) }, .children = &.{
        .{ .box = .{ .id = .named("smaller"), .classes = classes(&.{"smaller"}) }, .text = "a" },
        .{ .box = .{ .id = .named("larger"), .classes = classes(&.{"larger"}) }, .text = "a" },
    } };
    var window = try open(&root, ".parent { font-size: 24px } .smaller { font-size: smaller; font-weight: bolder } .larger { font-size: larger; font-weight: lighter }");
    defer window.deinit();
    const smaller = inherited(&window, .named("smaller"));
    try expectNear(20, smaller.size);
    try testing.expectEqual(@import("../../text.zig").Font.Weight.bold, smaller.font.weight);
    try expectNear(28.8, inherited(&window, .named("larger")).size);
}

test "a percentage and auto compute as themselves, and layout gives their used values (css-cascade-5 stages (c), (g), (h) and (i))" {
    const root: Element = .{ .box = .{ .id = .named("block"), .classes = classes(&.{"block"}) }, .children = &.{
        .{ .box = .{ .id = .named("percent"), .classes = classes(&.{"percent"}) } },
        .{ .box = .{ .id = .named("auto"), .classes = classes(&.{"auto"}) }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"inside"}) } },
        } },
        .{ .box = .{ .id = .named("none") } },
    } };
    var window = try open(&root,
        \\.block { width: 442.75px; align-items: flex-start }
        \\.percent { width: 80%; height: 10px }
        \\.auto { width: auto; height: auto }
        \\.inside { width: 134px; height: 176px }
    );
    defer window.deinit();
    try testing.expectEqual(style.Sizing{ .percent = 0.8 }, computed(&window, .named("percent")).width);
    // The rectangle holds the actual value, 354.2 snapped to a pixel.
    try expectNear(354, examples.rect(&window, .named("percent")).w);
    try testing.expectEqual(style.Sizing.auto, computed(&window, .named("auto")).width);
    try expectNear(134, examples.rect(&window, .named("auto")).w);
    try expectNear(176, examples.rect(&window, .named("auto")).h);
    try testing.expectEqual(style.Sizing.auto, computed(&window, .named("none")).width);
}

test "a percentage in top is of the containing block's height (css-values-4 example 44)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"block"}) }, .children = &.{
        .{ .box = .{ .id = .named("abs"), .classes = classes(&.{"abs"}) } },
    } };
    var window = try open(&root, ".block { position: relative; width: 300px; height: 200px } .abs { position: absolute; top: 10%; width: 10px; height: 10px }");
    defer window.deinit();
    try testing.expectEqual(style.Length{ .percent = 0.1 }, computed(&window, .named("abs")).rare(.placement).inset_top.length);
    try expectNear(20, examples.rect(&window, .named("abs")).y);
}

test "a length and a percentage of a box in one calculation are a size that layout resolves (css-values-4 examples 20, 29 and 32)" {
    const root: Element = .{ .box = .{ .width = .{ .fixed = 1000 } }, .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
        .{ .box = .{ .id = .named("c"), .classes = classes(&.{"c"}) } },
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{"a"}), .width = .{ .fixed = 9 } } },
    } };
    var window = try open(&root,
        \\.a { width: calc(500px + 50%) }
        \\.b { font-size: 16px; width: calc(50% - 2em) }
        \\.c { font-size: 10px; width: calc(100% / 3 - 2 * 1em - 2 * 1px) }
    );
    defer window.deinit();
    // `calc(500px + 50%)` in a block 1000 wide is 1000 wide.
    try testing.expectEqual(@import("Style.zig").Size{ .sizing = .{ .percent = 0.5 }, .offset = 500 }, computed(&window, .named("a")).get(.width).extent);
    try expectNear(1000, examples.rect(&window, .named("a")).w);
    // The element's font size makes the em pixels, and the sum keeps its
    // percentage for layout.
    try testing.expectEqual(@import("Style.zig").Size{ .sizing = .{ .percent = 0.5 }, .offset = -32 }, computed(&window, .named("b")).get(.width).extent);
    try expectNear(468, examples.rect(&window, .named("b")).w);
    // Layout puts edges on whole pixels.
    try testing.expectApproxEqAbs(1000.0 / 3.0 - 22, examples.rect(&window, .named("c")).w, 0.5);
    // The element's own width wins over a normal rule, as a style
    // attribute does.
    try testing.expectEqual(@import("Style.zig").Size{ .sizing = .{ .fixed = 9 } }, computed(&window, .named("own")).get(.width).extent);
}

test "a sum of a length and a percentage resolves along a row, across it, in a block, as a height and on an absolute box" {
    const root: Element = .{ .box = .{ .width = .{ .fixed = 400 }, .height = .{ .fixed = 300 }, .position = .relative }, .children = &.{
        .{ .box = .{ .id = .named("row"), .classes = classes(&.{"row"}) }, .children = &.{
            .{ .box = .{ .id = .named("along"), .classes = classes(&.{"sum"}) } },
        } },
        .{ .box = .{ .id = .named("block"), .classes = classes(&.{"block"}) }, .children = &.{
            .{ .box = .{ .id = .named("in-block"), .classes = classes(&.{"sum"}) } },
        } },
        .{ .box = .{ .id = .named("pinned"), .classes = classes(&.{ "sum", "pinned" }) } },
    } };
    var window = try open(&root,
        \\.row { flex-direction: row; width: 200px; height: 100px }
        \\.block { display: block; width: 300px; height: 50px }
        \\.sum { width: calc(50% - 10px); height: calc(20% + 4px); flex-shrink: 0 }
        \\.pinned { position: absolute; top: 0; left: 0 }
    );
    defer window.deinit();
    const rect = examples.rect;
    try expectNear(90, rect(&window, .named("along")).w);
    try expectNear(24, rect(&window, .named("along")).h);
    try expectNear(140, rect(&window, .named("in-block")).w);
    try expectNear(14, rect(&window, .named("in-block")).h);
    // An absolute box's containing block is the positioned root, 400 by 300.
    try expectNear(190, rect(&window, .named("pinned")).w);
    try expectNear(64, rect(&window, .named("pinned")).h);
}

test "vertical-align takes a length and a percentage of the element's line height in one calculation (CSS 2.2 §10.8.1)" {
    const names = [_][]const u8{ "sum", "own", "custom", "alone", "normal", "unit", "least", "most" };
    var children: [names.len]Element = undefined;
    inline for (names, &children) |name, *child| child.* = .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .text = "a" };
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"tall"}) }, .children = &children }} };
    var window = try open(&root,
        \\.tall { line-height: 100px; --length: 25px; --share: 50% }
        \\.sum { vertical-align: calc(25px + 50%) }
        \\.own { vertical-align: calc(25px + 50%); font-size: 10px; line-height: 3 }
        \\.custom { vertical-align: calc(var(--length) - var(--share)) }
        \\.alone { vertical-align: var(--share) }
        \\.normal { vertical-align: calc(5px + 100%); line-height: normal }
        \\.unit { vertical-align: calc(5px + 1lh); line-height: normal }
        \\.least { vertical-align: min(50%, 25px) }
        \\.most { vertical-align: max(50%, 2em); font-size: 10px; line-height: 3 }
    );
    defer window.deinit();
    const VerticalAlign = @FieldType(Tape.InlineAlign, "vertical_align");
    try testing.expectEqual(VerticalAlign.length(75), computed(&window, .named("sum")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(40), computed(&window, .named("own")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(-25), computed(&window, .named("custom")).vertical_align);
    try testing.expectEqual(VerticalAlign.percent(50), computed(&window, .named("alone")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(25), computed(&window, .named("least")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(20), computed(&window, .named("most")).vertical_align);
    try testing.expectEqual(computed(&window, .named("unit")).vertical_align, computed(&window, .named("normal")).vertical_align);
    try testing.expect(computed(&window, .named("normal")).vertical_align.amount > VerticalAlign.length(5).amount);
}
