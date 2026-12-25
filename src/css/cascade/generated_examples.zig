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

test "a `var()` in `content` gives each box the text of its own custom properties, and no box where it is invalid (css-variables-1 §invalid-variables)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("own"), .classes = examples.classes(&.{"mark"}) } },
        .{ .box = .{ .id = .named("around"), .classes = examples.classes(&.{ "mark", "long" }) } },
        .{ .box = .{ .id = .named("empty"), .classes = examples.classes(&.{ "mark", "empty" }) } },
        .{ .box = .{ .id = .named("off"), .classes = examples.classes(&.{ "mark", "off" }) } },
        .{ .box = .{ .id = .named("bad"), .classes = examples.classes(&.{ "mark", "bad" }) } },
        .{ .box = .{ .id = .named("tip"), .classes = examples.classes(&.{"tip"}), .attributes = &.{.{ .name = .named("data-label"), .value = "Save" }} } },
    } };
    var window = try examples.open(&root,
        \\.mark::before { content: var(--mark, "x") "." }
        \\.long { --mark: "a text " var(--more); --more: "as long as this" }
        \\.empty::before { --mark: ""; content: var(--mark); display: block }
        \\.off::before { --mark: none; content: var(--mark) }
        \\.bad::before { --mark: 12px }
        \\.tip::before { --label: attr(data-label); content: "[" var(--label) "]" }
    );
    defer window.deinit();
    const core = &window.core;
    try testing.expectEqualStrings("x.", textOf(core, boxesOf(&window, .named("own"))[0].?));
    try testing.expectEqualStrings("a text as long as this.", textOf(core, boxesOf(&window, .named("around"))[0].?));
    try testing.expectEqualStrings("[Save]", textOf(core, boxesOf(&window, .named("tip"))[0].?));
    for ([_]Tape.Id{ .named("off"), .named("bad") }) |id| {
        try testing.expectEqual(.none, styleOf(core, boxesOf(&window, id)[0].?).display);
    }
    // An empty string makes a box with no line.
    const empty = boxesOf(&window, .named("empty"))[0].?;
    try testing.expectEqual(.block, styleOf(core, empty).display);
    try testing.expectEqual(0, rectOf(core, empty).h);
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
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqualStrings(texts[step], textOf(&window.core, boxesOf(&window, .named("page"))[1].?));
    }
    // One that holds all the values it may forgets them and reads the next.
    const styles = window.core.styles.?;
    styles.generated.limit = 1;
    styles.counters.limit = 1;
    for (0..4) |next| {
        step = @intCast(next);
        window.invalidate();
        try window.frame();
        try testing.expect(styles.generated.substituted.count() <= 2 and styles.counters.substituted.count() <= 2);
        try testing.expectEqualStrings(texts[next], textOf(&window.core, boxesOf(&window, .named("page"))[1].?));
    }
}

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
