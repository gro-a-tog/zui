//! The boxes of `::before` and `::after` (css-pseudo-4 §4.1) and the
//! `content` that makes them (css-content-3 §2), as tests of what a user of
//! zui sees. Each declares elements in a window on the testing backend,
//! styles it with a sheet read at run time as `examples.zig` does, and reads
//! back the boxes the cascade gave each element.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Ui = @import("../../Ui.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const Element = examples.Element;
const Color = geometry.Color;
const Edges = geometry.Edges;

/// The boxes generated for the element named `id` of the window's root
/// view, as indices into its tape: its `::before` box and its `::after`.
fn boxesOf(window: *const TestWindow, id: Tape.Id) [2]?u32 {
    const tape = &window.core.views.items(.tape)[Core.root];
    return Tape.generatedBoxes(tape.nodes.slice(), examples.find(window, id))[0..2].*;
}

/// The text the generated box at `node` of the root view shows.
fn textOf(core: *const Core, node: u32) []const u8 {
    const tape = &core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    assert(nodes.items(.kind)[node + 1] == .text);
    return tape.textBytes(tape.texts.items[nodes.items(.payload)[node + 1]]);
}

/// What the cascade computed for the element at `node` of the root view.
fn styleOf(core: *const Core, node: u32) Style {
    return core.styles.?.declaredOf(&core.views.items(.tape)[Core.root], node) catch @panic("out of memory");
}

/// The element of the root view that `found` names.
fn nodeOf(core: *const Core, found: Harness.Found) u32 {
    const keys = core.views.items(.tape)[Core.root].nodes.items(.key);
    return @intCast(std.mem.findScalar(Tape.Key, keys, found.key).?);
}

fn rectOf(core: *const Core, node: u32) geometry.Rect {
    return core.views.items(.tape)[Core.root].nodes.items(.rect)[node];
}

const assert = std.safety.assert;

test "a string in `content` makes a box first and last among the element's children, which shows it (css-content-3 §2)" {
    const root: Element = .{ .box = .{ .direction = .row }, .children = &.{
        .{ .box = .{ .id = .named("quote"), .classes = examples.classes(&.{"quote"}), .direction = .row }, .text = "middle" },
    } };
    var window = try examples.open(&root,
        \\.quote::before { content: "<" " " }
        \\.quote::after { content: "\3E" }
    );
    defer window.deinit();
    const core = &window.core;
    const boxes = boxesOf(&window, .named("quote"));
    const quote = examples.find(&window, .named("quote"));
    try testing.expectEqual(quote + 1, boxes[0].?);
    try testing.expectEqual(core.views.items(.tape)[Core.root].nodes.items(.end)[quote] - 2, boxes[1].?);
    try testing.expectEqualStrings("< ", textOf(core, boxes[0].?));
    try testing.expectEqualStrings(">", textOf(core, boxes[1].?));
    // Each lays out beside the element's own text, in the order of the tape.
    const before = rectOf(core, boxes[0].?);
    const after = rectOf(core, boxes[1].?);
    const words = rectOf(core, boxes[0].? + 2);
    try testing.expect(before.w > 0 and after.w > 0);
    try testing.expect(before.x + before.w <= words.x);
    try testing.expect(words.x + words.w <= after.x);
}

test "an element that no rule may give a box has none, and its tape is as long as without a sheet" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("plain"), .classes = examples.classes(&.{"plain"}) }, .text = "a" },
        .{ .box = .{ .id = .named("bare") }, .text = "b" },
    } };
    var window = try examples.open(&root,
        \\.quote::before { content: "x" }
    );
    defer window.deinit();
    try testing.expectEqual([2]?u32{ null, null }, boxesOf(&window, .named("plain")));
    try testing.expectEqual([2]?u32{ null, null }, boxesOf(&window, .named("bare")));
    try testing.expectEqual(5, window.core.views.items(.tape)[Core.root].nodes.len);
}

test "a rule that sets no `content` for every box, as a reset does, gives no element one" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("plain"), .classes = examples.classes(&.{"plain"}) }, .text = "a" },
        .{ .box = .{ .id = .named("empty"), .classes = examples.classes(&.{"empty"}) } },
    } };
    var window = try examples.open(&root,
        \\*, ::before, ::after { box-sizing: border-box }
        \\.empty::after { content: "" }
    );
    defer window.deinit();
    try testing.expectEqual([2]?u32{ null, null }, boxesOf(&window, .named("plain")));
    try testing.expectEqual(null, boxesOf(&window, .named("empty"))[0]);
    try testing.expect(boxesOf(&window, .named("empty"))[1] != null);
}

test "`none` and `normal` make no box, and neither does `display: none` (css-content-3 §2, css-display-3 §2.5)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("off"), .classes = examples.classes(&.{ "mark", "off" }) } },
        .{ .box = .{ .id = .named("normal"), .classes = examples.classes(&.{ "mark", "normal" }) } },
        .{ .box = .{ .id = .named("hidden"), .classes = examples.classes(&.{ "mark", "hidden" }) } },
        .{ .box = .{ .id = .named("empty"), .classes = examples.classes(&.{ "mark", "empty" }) } },
    } };
    var window = try examples.open(&root,
        \\.mark::before { content: "x"; width: 10px; height: 10px }
        \\.off::before { content: none }
        \\.normal::before { content: normal }
        \\.hidden::before { display: none }
        \\.empty::before { content: "" }
    );
    defer window.deinit();
    const core = &window.core;
    for ([_]Tape.Id{ .named("off"), .named("normal"), .named("hidden") }) |id| {
        const box = boxesOf(&window, id)[0].?;
        try testing.expectEqual(.none, styleOf(core, box).display);
        try testing.expectEqual(0, rectOf(core, box).w);
    }
    // An empty string makes a box with no text, which lays out.
    const empty = boxesOf(&window, .named("empty"))[0].?;
    try testing.expect(styleOf(core, empty).display != .none);
    try testing.expectEqualStrings("", textOf(core, empty));
    try testing.expectEqual(10, rectOf(core, empty).w);
}

test "a generated box inherits from its element, and its own rules go over what it inherits (css-pseudo-4 §4.1)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("red"), .classes = examples.classes(&.{"red"}) } },
        .{ .box = .{ .id = .named("green"), .classes = examples.classes(&.{ "red", "green" }) } },
    } };
    var window = try examples.open(&root,
        \\.red { color: #ff0000 }
        \\.red::after { content: "x" }
        \\.green::after { color: #00ff00 }
    );
    defer window.deinit();
    const core = &window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const red = boxesOf(&window, .named("red"))[1].?;
    const green = boxesOf(&window, .named("green"))[1].?;
    try testing.expectEqual(Color.rgb(0xff0000), tape.texts.items[tape.nodes.items(.payload)[red + 1]].color);
    try testing.expectEqual(Color.rgb(0x00ff00), tape.texts.items[tape.nodes.items(.payload)[green + 1]].color);
}

test "a generated box is no element: `:first-child`, `:last-child`, `:nth-child()` and `:empty` pass over it (css-pseudo-4 §4.1)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("list"), .classes = examples.classes(&.{"list"}) }, .children = &.{
            .{ .box = .{ .id = .named("first"), .classes = examples.classes(&.{"item"}) } },
            .{ .box = .{ .id = .named("second"), .classes = examples.classes(&.{"item"}) } },
        } },
        .{ .box = .{ .id = .named("hollow"), .classes = examples.classes(&.{"list"}) } },
    } };
    var window = try examples.open(&root,
        \\.list::before { content: "a" }
        \\.list::after { content: "b" }
        \\.item:first-child { padding: 1px }
        \\.item:last-child { padding: 2px }
        \\.item:nth-child(2) { background-color: #ff0000 }
        \\.list:empty { padding: 3px }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(1), examples.computed(&window, .named("first")).padding);
    try testing.expectEqual(Edges.all(2), examples.computed(&window, .named("second")).padding);
    try testing.expectEqual(Color.rgb(0xff0000), examples.computed(&window, .named("second")).background);
    try testing.expectEqual(Edges.all(3), examples.computed(&window, .named("hollow")).padding);
    try testing.expect(boxesOf(&window, .named("hollow"))[0] != null);
}

test "a paragraph's `::before` box comes after its anchor and stands on its first line" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Quoted, .{}, .{ .size = .{ .w = 400, .h = 200 }, .sheet =
        \\.said::before { content: "\201C" }
        \\.said::after { content: "\201D" }
    });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    const said = examples.find(&window, .named("said"));
    const boxes = Tape.generatedBoxes(nodes, said);
    try testing.expectEqual(.text, nodes.items(.kind)[said + 1]);
    try testing.expectEqual(said + 2, boxes[0].?);
    try testing.expectEqualStrings("\u{201C}", textOf(core, boxes[0].?));
    try testing.expectEqualStrings("\u{201D}", textOf(core, boxes[1].?));
    // The paragraph holds one line, whose first box is the opening mark.
    const before = rectOf(core, boxes[0].?);
    const after = rectOf(core, boxes[1].?);
    try testing.expectEqual(before.y, after.y);
    try testing.expect(before.x < after.x);
    try testing.expect(rectOf(core, said).h < 2 * before.h + 1);
}

const Quoted = struct {
    pub const Props = struct {};

    pub fn render(_: *Quoted, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .id = .named("said"), .classes = &.{.named("said")}, .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.write("Read the guide", .{});
    }
};

/// A button whose body counts its runs.
const Button = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Button, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const button = ui.open(.{ .id = .named("button"), .classes = &.{.named("button")}, .clickable = true });
        defer ui.close(button);
        ui.write("Apply", .{});
    }
};

test "a hover that gives an element an `::after` box restyles it alone, and runs no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Button, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.button { width: 100px; height: 40px }
        \\.button::before { content: "go" }
        \\.button:hover::before { content: "go on" }
        \\.button:hover::after { content: "!" }
    });
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const boxes = Tape.generatedBoxes(tape.nodes.slice(), nodeOf(core, try driver.find(.{ .id = .named("button") })));
    try testing.expectEqual(.none, styleOf(core, boxes[1].?).display);
    try testing.expectEqualStrings("go", textOf(core, boxes[0].?));

    try driver.moveTo(.{ .x = 10, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expect(styleOf(core, boxes[1].?).display != .none);
    try testing.expectEqualStrings("!", textOf(core, boxes[1].?));
    try testing.expectEqualStrings("go on", textOf(core, boxes[0].?));
    try testing.expect(rectOf(core, boxes[1].?).w > 0);

    try driver.moveTo(.{ .x = 300, .y = 200 });
    try harness.advance(.zero);
    try testing.expectEqual(.none, styleOf(core, boxes[1].?).display);
    try testing.expectEqualStrings("go", textOf(core, boxes[0].?));
    try testing.expectEqual(1, renders);
}

test "the pointer on a generated box is on its element" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Button, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.button { width: 100px; height: 40px; position: relative }
        \\.button::before { content: ""; position: absolute; left: 60px; top: 10px; width: 20px; height: 20px }
    });
    const core = &driver.window.core;
    const button = nodeOf(core, try driver.find(.{ .id = .named("button") }));
    const tape = &core.views.items(.tape)[Core.root];
    const before = Tape.generatedBoxes(tape.nodes.slice(), button)[0].?;
    const rect = rectOf(core, before);
    try testing.expectEqual(20, rect.w);
    const found = hit.find(core, .{ .x = rect.x + 10, .y = rect.y + 10 }, .{ .clickable = true }).?;
    try testing.expectEqual(button, tape.targets.items[found.target].node);
}

/// A row of views, each a card with a generated box.
const Board = struct {
    pub const Props = struct { cards: u32 };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .classes = &.{.named("board")} });
        defer ui.close(row);
        for (0..props.cards) |i| _ = ui.mount(Card, .{}, .{ .id = .index(i) });
    }

    const Card = struct {
        pub const Props = struct {};

        pub fn render(_: *Card, ui: *Ui, _: Card.Props) !void {
            const card = ui.open(.{ .classes = &.{.named("card")} });
            defer ui.close(card);
            ui.write("card", .{});
        }
    };
};

test "a warm frame allocates nothing while a sheet gives every card a `::before` and an `::after` box" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Board, .{ .cards = 4 }, .{
        .sheet = ".card::before { content: \"<\"; color: #ff0000 } .card::after { content: \">\" } .board > :nth-child(2n) .card::after { content: \"!!\" }",
    });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        try testing.expectEqual(5, window.core.stats.views_rendered);
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

test "a new sheet that gives boxes runs the bodies that declare them, and one that takes them away runs them again" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("quote"), .classes = examples.classes(&.{"quote"}) }, .text = "middle" },
    } };
    var window = try examples.open(&root, ".quote { padding: 1px }");
    defer window.deinit();
    try testing.expectEqual([2]?u32{ null, null }, boxesOf(&window, .named("quote")));
    try window.setSheet(".quote::before { content: \"a\" }", null);
    try window.frame();
    try testing.expectEqualStrings("a", textOf(&window.core, boxesOf(&window, .named("quote"))[0].?));
    try window.setSheet(".quote { padding: 1px }", null);
    try window.frame();
    try testing.expectEqual([2]?u32{ null, null }, boxesOf(&window, .named("quote")));
}

/// The text of the box `which` of the element named `id`, or null for a box
/// that makes none.
fn shownOf(window: *const TestWindow, id: Tape.Id, which: u1) ?[]const u8 {
    const box = boxesOf(window, id)[which].?;
    if (styleOf(&window.core, box).display == .none) return null;
    // A box with no text has no text child.
    const ends = window.core.views.items(.tape)[Core.root].nodes.items(.end);
    return if (ends[box] == box + 1) "" else textOf(&window.core, box);
}

fn plain(comptime name: []const u8, comptime class: []const []const u8) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(class) } };
}

test "a var() in `content` gives a string, a keyword or a whole value, and none makes the value invalid (css-variables-1 §using-variables)" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"root"}) }, .children = &.{
        plain("two", &.{"two"}),
        plain("own", &.{"own"}),
        plain("back", &.{"back"}),
        plain("missing", &.{"missing"}),
        plain("keyword", &.{"keyword"}),
        plain("quoted", &.{"quoted"}),
        plain("wrong", &.{"wrong"}),
    } };
    var window = try examples.open(&root,
        \\.root { --a: "hello"; --b: "there"; --none: none; --quotes: open-quote "x" close-quote; quotes: "<" ">" }
        \\.two::before { content: var(--a) " " var(--b) }
        \\.own::before { --a: "own"; content: var(--a) }
        \\.back::before { content: var(--missing, "back") }
        \\.missing::before { content: "first" }
        \\.missing::before { content: var(--missing) }
        \\.keyword::before { content: var(--none) }
        \\.quoted::before { content: var(--quotes) }
        \\.wrong::before { content: var(--a) 3px }
    );
    defer window.deinit();
    try testing.expectEqualStrings("hello there", shownOf(&window, .named("two"), 0).?);
    try testing.expectEqualStrings("own", shownOf(&window, .named("own"), 0).?);
    try testing.expectEqualStrings("back", shownOf(&window, .named("back"), 0).?);
    // Invalid at computed-value time, it takes no declaration below it.
    try testing.expectEqual(null, shownOf(&window, .named("missing"), 0));
    try testing.expectEqual(null, shownOf(&window, .named("keyword"), 0));
    try testing.expectEqualStrings("<x>", shownOf(&window, .named("quoted"), 0).?);
    try testing.expectEqual(null, shownOf(&window, .named("wrong"), 0));
}

test "an attr() in `content` takes any fallback, reads a namespace, and is invalid with neither (css-values-5 §attr-notation)" {
    const x = @import("../match/namespaces.zig").attributeName("urn:x", "word");
    const attributes: []const @import("../../style.zig").Attribute = &.{ .{ .name = .named("word"), .value = "plain" }, .{ .name = x, .value = "spaced" } };
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("has"), .classes = examples.classes(&.{"box"}), .attributes = attributes } },
        plain("bare", &.{"box"}),
        .{ .box = .{ .id = .named("space"), .classes = examples.classes(&.{"space"}), .attributes = attributes } },
        plain("empty", &.{"space"}),
        .{ .box = .{ .id = .named("typed"), .classes = examples.classes(&.{"typed"}), .attributes = attributes } },
        plain("raw", &.{"typed"}),
    } };
    var window = try examples.open(&root,
        \\@namespace x "urn:x";
        \\.root { --back: "from a var" }
        \\.box::before { content: attr(word, var(--back)) }
        \\.box::after { content: attr(word, no-string) }
        \\.space::before { content: attr(x|word) attr(|word) }
        \\.space::after { content: attr(y|word, "undeclared") }
        \\.typed::before { content: attr(word raw-string) }
        \\.typed::after { content: attr(word px) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("plain", shownOf(&window, .named("has"), 0).?);
    try testing.expectEqualStrings("from a var", shownOf(&window, .named("bare"), 0).?);
    try testing.expectEqualStrings("plain", shownOf(&window, .named("has"), 1).?);
    try testing.expectEqual(null, shownOf(&window, .named("bare"), 1));
    try testing.expectEqualStrings("spacedplain", shownOf(&window, .named("space"), 0).?);
    try testing.expectEqualStrings("undeclared", shownOf(&window, .named("space"), 1).?);
    // With no type, a missing attribute is an empty string.
    try testing.expectEqualStrings("", shownOf(&window, .named("empty"), 0).?);
    try testing.expectEqualStrings("plain", shownOf(&window, .named("typed"), 0).?);
    try testing.expectEqual(null, shownOf(&window, .named("raw"), 0));
    try testing.expectEqual(null, shownOf(&window, .named("typed"), 1));
}

test "a hover that changes a custom property writes the text of a box that reads it, and runs no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Button, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.button { width: 100px; height: 40px; --label: "go" }
        \\.button:hover { --label: "go on, and further than before" }
        \\.button::before { content: "[" var(--label) "]" }
    });
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const box = Tape.generatedBoxes(tape.nodes.slice(), nodeOf(core, try driver.find(.{ .id = .named("button") })))[0].?;
    try testing.expectEqualStrings("[go]", textOf(core, box));
    try driver.moveTo(.{ .x = 10, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqualStrings("[go on, and further than before]", textOf(core, box));
    try driver.moveTo(.{ .x = 300, .y = 200 });
    try harness.advance(.zero);
    try testing.expectEqualStrings("[go]", textOf(core, box));
    try testing.expectEqual(1, renders);
}

test "a media() test of if() in `content` follows the window with no body run" {
    const root: Element = .{ .children = &.{plain("box", &.{"box"})} };
    var window = try examples.open(&root, ".box::before { content: if(media(width > 600px): \"wide\"; else: \"narrow\") }");
    defer window.deinit();
    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqualStrings("narrow", shownOf(&window, .named("box"), 0).?);
    try window.resize(.{ .w = 800, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqualStrings("wide", shownOf(&window, .named("box"), 0).?);
}

/// An element whose body sets the custom property `--n` to `value`, a
/// number, and whose counters and texts read it.
const Told = struct {
    pub const Props = struct { value: *const u32 };

    pub fn render(_: *Told, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = &.{.named("page")} });
        defer ui.close(page);
        ui.printCustom(page, "--n", "{d}", .{props.value.*});
        ui.printCustom(page, "--text", "\"{d}\"", .{props.value.*});
    }
};

const told_sheet =
    \\.page { counter-reset: n var(--n) }
    \\.page::before { content: var(--text) }
    \\.page::after { content: counter(n) var(--text) }
;

test "a warm frame allocates nothing while a body sets the properties that `content` and a counter read" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var value: u32 = 7;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Told, .{ .value = &value }, .{ .sheet = told_sheet });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqualStrings("77", shownOf(&window, .named("page"), 1).?);
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

test "values that change without end keep the room of `content` and of the counters bounded" {
    var value: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Told, .{ .value = &value }, .{ .sheet = told_sheet });
    defer window.deinit();
    const styles = window.core.styles.?;
    styles.generated.limit = 8;
    styles.counters.limit = 8;
    for (0..64) |i| {
        value = @intCast(100 + i);
        window.invalidate();
        try window.frame();
        var buffer: [16]u8 = undefined;
        try testing.expectEqualStrings(try std.mem.print(&buffer, "{d}", .{value}), shownOf(&window, .named("page"), 0).?);
        try testing.expectEqualStrings(try std.mem.print(&buffer, "{d}{d}", .{ value, value }), shownOf(&window, .named("page"), 1).?);
        try testing.expect(styles.generated.computed.count() <= 8 + 2);
        try testing.expect(styles.counters.substituted.count() <= 8 + 2);
        try testing.expect(styles.generated.bytes.items.len < 128);
        try testing.expect(styles.counters.ops.items.len < 16);
    }
}

test "a custom property hands `content` the properties and the attributes that it reads itself (css-variables-1 §using-variables)" {
    const root: Element = .{ .children = &.{
        plain("around", &.{ "mark", "long" }),
        .{ .box = .{ .id = .named("tip"), .classes = examples.classes(&.{"tip"}), .attributes = &.{.{ .name = .named("data-label"), .value = "Save" }} } },
    } };
    var window = try examples.open(&root,
        \\.mark::before { content: var(--mark) "." }
        \\.long { --mark: "a text " var(--more); --more: "as long as this" }
        \\.tip::before { --label: attr(data-label); content: "[" var(--label) "]" }
    );
    defer window.deinit();
    try testing.expectEqualStrings("a text as long as this.", shownOf(&window, .named("around"), 0).?);
    try testing.expectEqualStrings("[Save]", shownOf(&window, .named("tip"), 0).?);
}

test "a box whose `content` is an empty string has no line (css-inline-3 §2.1)" {
    const root: Element = .{ .children = &.{ plain("empty", &.{"empty"}), plain("filled", &.{ "empty", "filled" }) } };
    var window = try examples.open(&root,
        \\.empty::before { content: var(--mark, ""); display: block }
        \\.empty::after { content: ""; display: block }
        \\.filled { --mark: "x" }
    );
    defer window.deinit();
    const core = &window.core;
    for (boxesOf(&window, .named("empty"))) |box| {
        try testing.expectEqual(.block, styleOf(core, box.?).display);
        try testing.expectEqual(0, rectOf(core, box.?).h);
    }
    try testing.expect(rectOf(core, boxesOf(&window, .named("filled"))[0].?).h > 0);
}

test "a box whose `content` is white space that all collapses has no line (css-inline-3 §2.1)" {
    const root: Element = .{ .children = &.{ plain("clear", &.{ "page", "clear" }), plain("kept", &.{ "page", "clear", "kept" }) } };
    var window = try examples.open(&root,
        \\.page { white-space: normal }
        \\.clear::before { content: " "; display: table }
        \\.clear::after { content: var(--text, " "); display: block; clear: both }
        \\.kept::before { white-space: pre }
        \\.kept { --text: " x" }
    );
    defer window.deinit();
    const core = &window.core;
    for (0..2) |_| {
        for (boxesOf(&window, .named("clear"))) |box| try testing.expectEqual(0, rectOf(core, box.?).h);
        for (boxesOf(&window, .named("kept"))) |box| try testing.expect(rectOf(core, box.?).h > 0);
        window.invalidate();
        try window.frame();
    }
}

/// A page whose element sets `--label` to a text of its own at each step.
const Labels = struct {
    pub const Props = struct { step: *const u32 };

    pub fn render(_: *Labels, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        ui.setCustom(page, "--label", ([_][]const u8{ "\"a\"", "\"a longer label\"", "counter(n)", "\"b\"" })[props.step.* % 4]);
        ui.setCustom(page, "--n", ([_][]const u8{ "1", "20", "300", "4000" })[props.step.* % 4]);
    }
};

/// Twenty boxes of class `a`, one below another.
const Twenty = struct {
    pub const Props = struct {};

    pub fn render(_: *Twenty, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        for (0..20) |i| ui.close(ui.open(.{ .id = .index(i), .classes = examples.classes(&.{"a"}) }));
    }
};

test "a text that a `var()` gives takes little room, and once it was longer the room it needs" {
    const long = "a label of more than the sixty-four bytes that a text of its kind has at first";
    for ([_]struct { sheet: []const u8, shown: []const u8, first: usize, next: usize }{
        .{ .sheet = ".a { --x: \"ab\" } .a::before { content: var(--x) }", .shown = "ab", .first = 64, .next = 64 },
        .{ .sheet = ".a { --t: \"ab\"; display: list-item; list-style-type: var(--t) }", .shown = "ab", .first = 64, .next = 64 },
        .{ .sheet = ".a { --q: \"<<\" \">>\"; quotes: var(--q) } .a::before { content: open-quote \"b\" }", .shown = "<<b", .first = 5, .next = 5 },
        .{ .sheet = ".a { --x: \"" ++ long ++ "\" } .a::before { content: var(--x) }", .shown = long, .first = 64 + 128, .next = long.len },
        .{ .sheet = ".a { --q: \"" ++ long ++ "\" \">>\"; quotes: var(--q) } .a::before { content: open-quote }", .shown = long, .first = 4 + long.len, .next = long.len },
    }) |case| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Twenty, .{}, .{ .sheet = case.sheet });
        defer window.deinit();
        const tape = &window.core.views.items(.tape)[0];
        for (0..4) |render| {
            window.invalidate();
            try window.frame();
            try testing.expectEqual(20 * if (render == 0) case.first else case.next, tape.bytes.items.len);
            // The render before is kept beside it.
            if (render == 3) try testing.expectEqual(20 * case.next, tape.last_bytes.items.len);
            const nodes = tape.nodes.slice();
            var count: usize = 0;
            for (nodes.items(.kind), nodes.items(.payload)) |kind, payload| {
                if (kind != .text) continue;
                try testing.expectEqualStrings(case.shown, tape.textBytes(tape.texts.items[payload]));
                count += 1;
            }
            try testing.expectEqual(20, count);
        }
    }
}

test "a warm frame allocates nothing while a body changes the custom properties that `content` and `counter-reset` read" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var step: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Labels, .{ .step = &step }, .{
        .sheet = ".page { counter-reset: n var(--n) } .page::after { content: var(--label) }",
    });
    defer window.deinit();
    const texts = [_][]const u8{ "a", "a longer label", "300", "b" };
    for (0..4) |next| {
        step = @intCast(next);
        window.invalidate();
        try window.frame();
        try testing.expectEqualStrings(texts[next], textOf(&window.core, boxesOf(&window, .named("page"))[1].?));
    }
    for (0..8) |next| {
        step = @intCast(next % 4);
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqualStrings(texts[step], textOf(&window.core, boxesOf(&window, .named("page"))[1].?));
    }
}

test "a box whose content is `inherit` shows that of the nearest element with another (css-content-3 §content-property)" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("near"), .classes = examples.classes(&.{ "near", "box" }) } },
        .{ .box = .{ .id = .named("far"), .classes = examples.classes(&.{ "far", "box" }) } },
        .{ .box = .{ .id = .named("plain"), .classes = examples.classes(&.{"box"}) } },
    } };
    var window = try examples.open(&root,
        \\.outer { content: "a longer text than the others" }
        \\.near { --near: "near"; content: var(--near) }
        \\.far { content: inherit }
        \\.box::before { content: inherit }
    );
    defer window.deinit();
    const core = &window.core;
    try testing.expectEqualStrings("near", textOf(core, boxesOf(&window, .named("near"))[0].?));
    try testing.expectEqualStrings("a longer text than the others", textOf(core, boxesOf(&window, .named("far"))[0].?));
    try testing.expectEqual(.none, styleOf(core, boxesOf(&window, .named("plain"))[0].?).display);
}
