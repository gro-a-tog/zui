//! CSS counters (css-lists-3 §4), list items and their markers (§3), and
//! `attr()` in `content` (css-values-5 §7.7), as tests of what a user of
//! zui sees. Each declares elements in a window on the testing backend,
//! styles it with a sheet read at run time as `examples.zig` does, and
//! reads back the text of the boxes the cascade generated.

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Ui = @import("../../Ui.zig");
const geometry = @import("../../geometry.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const style = @import("../../style.zig");
const Element = examples.Element;
const Color = geometry.Color;

test {
    _ = @import("../lists.zig");
}

/// The box `which` generated for element `node` of view `row`, as an index
/// into its tape.
fn boxOf(core: *const Core, row: u32, node: u32, which: Tape.Generated) ?u32 {
    const tape = &core.views.items(.tape)[row];
    return Tape.generatedBoxes(tape.nodes.slice(), node)[@backingInt(which)];
}

/// The text the box `which` of the element named `id` of the root view
/// shows.
fn shown(window: *const TestWindow, id: Tape.Id, which: Tape.Generated) []const u8 {
    return textAt(&window.core, Core.root, boxOf(&window.core, Core.root, examples.find(window, id), which).?);
}

fn textAt(core: *const Core, row: u32, box: u32) []const u8 {
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    std.safety.assert(nodes.items(.kind)[box + 1] == .text);
    return tape.textBytes(tape.texts.items[nodes.items(.payload)[box + 1]]);
}

fn styleAt(core: *const Core, row: u32, node: u32) Style {
    return core.styles.?.declaredOf(&core.views.items(.tape)[row], node) catch @panic("out of memory");
}

/// An element named `name` with the class `class` and the text `text`.
fn item(comptime name: []const u8, comptime class: []const []const u8) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(class) }, .text = name };
}

test "a list item counts list-item and its marker shows the count in its list-style-type (css-lists-3 §3.1, §4.6)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{"list"}) }, .children = &.{
            item("d1", &.{"li"}), item("d2", &.{"li"}), item("d3", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "roman" }) }, .children = &.{
            item("r1", &.{"li"}), item("r2", &.{"li"}), item("r3", &.{"li"}), item("r4", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "alpha" }) }, .children = &.{
            item("a1", &.{"li"}), item("a2", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "bullets" }) }, .children = &.{
            item("b1", &.{"li"}), item("b2", &.{ "li", "circle" }), item("b3", &.{ "li", "square" }), item("b4", &.{ "li", "plain" }),
        } },
    } };
    var window = try examples.open(&root,
        \\.list { counter-reset: list-item }
        \\.li { display: list-item }
        \\.list { list-style-type: decimal }
        \\.roman { list-style: lower-roman inside }
        \\.alpha { list-style-type: upper-alpha }
        \\.bullets { list-style-type: disc }
        \\.circle { list-style-type: circle }
        \\.square { list-style-type: square }
        \\.plain { list-style-type: none }
    );
    defer window.deinit();
    try testing.expectEqualStrings("1. ", shown(&window, .named("d1"), .marker));
    try testing.expectEqualStrings("2. ", shown(&window, .named("d2"), .marker));
    try testing.expectEqualStrings("3. ", shown(&window, .named("d3"), .marker));
    try testing.expectEqualStrings("i. ", shown(&window, .named("r1"), .marker));
    try testing.expectEqualStrings("iii. ", shown(&window, .named("r3"), .marker));
    try testing.expectEqualStrings("iv. ", shown(&window, .named("r4"), .marker));
    try testing.expectEqualStrings("A. ", shown(&window, .named("a1"), .marker));
    try testing.expectEqualStrings("B. ", shown(&window, .named("a2"), .marker));
    try testing.expectEqualStrings("\u{2022} ", shown(&window, .named("b1"), .marker));
    try testing.expectEqualStrings("\u{25E6} ", shown(&window, .named("b2"), .marker));
    try testing.expectEqualStrings("\u{25AA} ", shown(&window, .named("b3"), .marker));
    // A marker of `none` makes no box, and its item still counts.
    const core = &window.core;
    const plain = boxOf(core, Core.root, examples.find(&window, .named("b4")), .marker).?;
    try testing.expectEqual(.none, styleAt(core, Core.root, plain).display);
    // The outside marker of an item that is no paragraph is a block out of
    // flow beside the content, and an inside one runs in its line (§3.4).
    const outside = boxOf(core, Core.root, examples.find(&window, .named("d1")), .marker).?;
    const inside = boxOf(core, Core.root, examples.find(&window, .named("r1")), .marker).?;
    try testing.expectEqual(.block, styleAt(core, Core.root, outside).display);
    try testing.expectEqual(.absolute, styleAt(core, Core.root, outside).rare(.placement).position);
    try testing.expectEqual(.@"inline", styleAt(core, Core.root, inside).display);
}

test "a bullet is the same shape in a view that transforms an element, and inside the element" {
    const items: []const Element = &.{ item("b1", &.{"li"}), item("b2", &.{ "li", "circle" }) };
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{"list"}) }, .children = items },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "moved" }) }, .children = items },
    } };
    // The second sheet positions the items, whose view then paints the steps
    // of its positions.
    for ([_][:0]const u8{ "", ".li { position: relative }" }) |more| {
        var counts: [2]usize = undefined;
        for (&counts, [_][]const u8{ "none", "translate(30px, 0)" }) |*count, transform| {
            const sheet = try testing.allocator.printSentinel(".list {{ margin-left: 30px }} .li {{ display: list-item; list-style-type: disc }} .circle {{ list-style-type: circle }} .moved {{ transform: {s} }} {s}", .{ transform, more }, 0);
            defer testing.allocator.free(sheet);
            var window = try examples.open(&root, sheet);
            defer window.deinit();
            count.* = 0;
            for (window.core.scene.segments.items) |segment| {
                for (segment.records.items) |record| {
                    if (record.kind == .quad and record.rect.w > 0 and record.rect.w == record.rect.h) count.* += 1;
                }
            }
        }
        try testing.expectEqual([2]usize{ 4, 4 }, counts);
    }
}

test "an element that is no list item has no marker box, and one whose display is list-item lays out as a block" {
    const root: Element = .{ .children = &.{
        item("item", &.{"li"}),
        item("off", &.{ "li", "off" }),
        item("never", &.{"plain"}),
    } };
    var window = try examples.open(&root,
        \\.li { display: list-item }
        \\.off { display: block }
    );
    defer window.deinit();
    const core = &window.core;
    // Both may be list items as far as `Ui` can tell, so both declare a
    // marker, and the cascade hides the one of the element that is none.
    const off = boxOf(core, Core.root, examples.find(&window, .named("off")), .marker).?;
    try testing.expectEqual(.none, styleAt(core, Core.root, off).display);
    try testing.expectEqual(.block, examples.computed(&window, .named("off")).display);
    // No rule may make the third a list item, so it declares no marker.
    try testing.expectEqual(null, boxOf(core, Core.root, examples.find(&window, .named("never")), .marker));
    try testing.expect(core.styles.?.counters.isItem(Core.root, examples.find(&window, .named("item"))));
    try testing.expect(!core.styles.?.counters.isItem(Core.root, examples.find(&window, .named("off"))));
    try testing.expectEqualStrings("\u{2022} ", shown(&window, .named("item"), .marker));
}

test "`start`, `reversed` and `value` as a sheet writes them: counter-reset and counter-set of list-item (css-lists-3 §4.4, §4.6)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{ "list", "start" }) }, .children = &.{
            item("s1", &.{"li"}), item("s2", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "reversed" }) }, .children = &.{
            item("v1", &.{"li"}), item("v2", &.{"li"}), item("v3", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "down" }) }, .children = &.{
            item("w1", &.{"li"}), item("w2", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{"list"}) }, .children = &.{
            item("x1", &.{"li"}), item("x2", &.{ "li", "value" }), item("x3", &.{"li"}),
        } },
    } };
    var window = try examples.open(&root,
        \\.list { counter-reset: list-item; list-style-type: decimal }
        \\.li { display: list-item }
        \\.start { counter-reset: list-item 4 }
        \\.reversed { counter-reset: reversed(list-item) }
        \\.down { counter-reset: reversed(list-item) 10 }
        \\.value { counter-set: list-item 20 }
    );
    defer window.deinit();
    try testing.expectEqualStrings("5. ", shown(&window, .named("s1"), .marker));
    try testing.expectEqualStrings("6. ", shown(&window, .named("s2"), .marker));
    // A reversed counter with no integer starts at the number of items.
    try testing.expectEqualStrings("3. ", shown(&window, .named("v1"), .marker));
    try testing.expectEqualStrings("2. ", shown(&window, .named("v2"), .marker));
    try testing.expectEqualStrings("1. ", shown(&window, .named("v3"), .marker));
    try testing.expectEqualStrings("9. ", shown(&window, .named("w1"), .marker));
    try testing.expectEqualStrings("8. ", shown(&window, .named("w2"), .marker));
    try testing.expectEqualStrings("1. ", shown(&window, .named("x1"), .marker));
    try testing.expectEqualStrings("20. ", shown(&window, .named("x2"), .marker));
    try testing.expectEqualStrings("21. ", shown(&window, .named("x3"), .marker));
}

test "a reversed counter with no integer starts at what its elements count down, up to the first that sets it (css-lists-3 §4.4.2)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{"reversed"}) }, .children = &.{
            item("a1", &.{"li"}), item("a2", &.{ "li", "six" }), item("a3", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{"reversed"}) }, .children = &.{
            item("b1", &.{ "li", "one" }), item("b2", &.{ "li", "three" }),
        } },
    } };
    var window = try examples.open(&root,
        \\.reversed { counter-reset: reversed(list-item); list-style-type: decimal }
        \\.li { display: list-item }
        \\.six { counter-set: list-item 6 }
        \\.one { counter-increment: list-item -1 }
        \\.three { counter-increment: list-item -3 }
    );
    defer window.deinit();
    try testing.expectEqualStrings("7. ", shown(&window, .named("a1"), .marker));
    try testing.expectEqualStrings("6. ", shown(&window, .named("a2"), .marker));
    try testing.expectEqualStrings("5. ", shown(&window, .named("a3"), .marker));
    // The last increment counts twice, so that the last item shows it.
    try testing.expectEqualStrings("6. ", shown(&window, .named("b1"), .marker));
    try testing.expectEqualStrings("3. ", shown(&window, .named("b2"), .marker));
}

test "nested counters: counters() joins every instance in scope, and a counter-set in the middle sets the innermost (css-lists-3 §4.4, css-content-3 §2)" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"outline"}) }, .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"sec"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"outline"}) }, .children = &.{
                .{ .box = .{ .id = .named("a1"), .classes = examples.classes(&.{"sec"}) } },
                .{ .box = .{ .id = .named("a2"), .classes = examples.classes(&.{ "sec", "jump" }) } },
                .{ .box = .{ .id = .named("a3"), .classes = examples.classes(&.{"sec"}) } },
            } },
        } },
        .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{"sec"}) } },
    } };
    var window = try examples.open(&root,
        \\.outline { counter-reset: s }
        \\.sec { counter-increment: s }
        \\.sec::before { content: counters(s, ".") " / " counter(s, lower-roman) }
        \\.jump { counter-set: s 7 }
    );
    defer window.deinit();
    try testing.expectEqualStrings("1 / i", shown(&window, .named("a"), .before));
    try testing.expectEqualStrings("1.1 / i", shown(&window, .named("a1"), .before));
    try testing.expectEqualStrings("1.7 / vii", shown(&window, .named("a2"), .before));
    try testing.expectEqualStrings("1.8 / viii", shown(&window, .named("a3"), .before));
    // The inner list's counter ended with it.
    try testing.expectEqualStrings("2 / ii", shown(&window, .named("b"), .before));
}

test "a sibling's counter-reset starts a new counter for the siblings after it, and one inside an element ends with the element (css-lists-3 §4.4)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("h1"), .classes = examples.classes(&.{"head"}) } },
        .{ .box = .{ .id = .named("p1"), .classes = examples.classes(&.{"par"}) } },
        .{ .box = .{ .id = .named("p2"), .classes = examples.classes(&.{"par"}) } },
        .{ .box = .{ .id = .named("h2"), .classes = examples.classes(&.{"head"}) } },
        .{ .box = .{ .id = .named("p3"), .classes = examples.classes(&.{"par"}) } },
        .{ .box = .{ .id = .named("box") }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"deep"}) } },
        } },
        .{ .box = .{ .id = .named("p4"), .classes = examples.classes(&.{"par"}) } },
    } };
    var window = try examples.open(&root,
        \\.head { counter-reset: c }
        \\.par { counter-increment: c }
        \\.par::before { content: counter(c) }
        \\.par::after { content: counters(c, ".") }
        \\.deep { counter-reset: c 50 }
    );
    defer window.deinit();
    try testing.expectEqualStrings("1", shown(&window, .named("p1"), .before));
    try testing.expectEqualStrings("2", shown(&window, .named("p2"), .before));
    try testing.expectEqualStrings("1", shown(&window, .named("p3"), .before));
    // The second reset took the place of the first, so one counter of the
    // name is in scope, not two nested.
    try testing.expectEqualStrings("1", shown(&window, .named("p3"), .after));
    // The reset inside `box` reaches no element after it.
    try testing.expectEqualStrings("2", shown(&window, .named("p4"), .before));
    try testing.expectEqualStrings("2", shown(&window, .named("p4"), .after));
}

test "an element that makes no box, and every element inside it, changes no counter (css-lists-3 §4.5)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("p1"), .classes = examples.classes(&.{"par"}) } },
        .{ .box = .{ .classes = examples.classes(&.{ "par", "gone" }) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"par"}) } },
        } },
        .{ .box = .{ .id = .named("p2"), .classes = examples.classes(&.{"par"}) } },
    } };
    var window = try examples.open(&root,
        \\.par { counter-increment: c }
        \\.par::before { content: counter(c) }
        \\.gone { display: none }
    );
    defer window.deinit();
    try testing.expectEqualStrings("1", shown(&window, .named("p1"), .before));
    try testing.expectEqualStrings("2", shown(&window, .named("p2"), .before));
}

test "an increment that passes the range of a counter leaves it as it was (css-lists-3 §4.2)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("high"), .classes = examples.classes(&.{"high"}) } },
        .{ .box = .{ .id = .named("low"), .classes = examples.classes(&.{"low"}) } },
    } };
    var window = try examples.open(&root,
        \\.high { counter-set: c 2147483600; counter-increment: d -2147483600 }
        \\.high::before { counter-increment: c 47; content: counter(c) }
        \\.low::before { counter-increment: c 1; content: counter(c) }
        \\.high::after { counter-increment: d -49; content: counter(d) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("2147483647", shown(&window, .named("high"), .before));
    try testing.expectEqualStrings("2147483647", shown(&window, .named("low"), .before));
    try testing.expectEqualStrings("-2147483600", shown(&window, .named("high"), .after));
}

test "an element whose display is contents changes no counter, and the elements inside it count beside those around it (css-lists-3 §4.5)" {
    const root: Element = .{
        .children = &.{
            .{ .box = .{ .id = .named("p1"), .classes = examples.classes(&.{"par"}) } },
            .{ .box = .{ .id = .named("around"), .classes = examples.classes(&.{ "par", "out" }) }, .children = &.{
                .{ .box = .{ .id = .named("p2"), .classes = examples.classes(&.{"par"}) } },
            } },
            .{ .box = .{ .classes = examples.classes(&.{"out"}) }, .children = &.{
                .{ .box = .{ .id = .named("p3"), .classes = examples.classes(&.{"par"}) } },
            } },
            .{ .box = .{ .id = .named("p4"), .classes = examples.classes(&.{"par"}) } },
            // The first `d` stands inside an element with no box, and reaches the
            // elements after that one.
            .{ .box = .{ .classes = examples.classes(&.{"out"}) }, .children = &.{
                .{ .box = .{ .id = .named("d1"), .classes = examples.classes(&.{"d"}) } },
            } },
            .{ .box = .{ .id = .named("d2"), .classes = examples.classes(&.{"d"}) } },
        },
    };
    var window = try examples.open(&root,
        \\.par { counter-increment: c }
        \\.par::before { content: counter(c) }
        \\.out { display: contents; counter-reset: c 9; counter-set: c 7 }
        \\.d { counter-increment: d }
        \\.d::before { content: counter(d) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("1", shown(&window, .named("p1"), .before));
    try testing.expectEqualStrings("2", shown(&window, .named("p2"), .before));
    try testing.expectEqualStrings("3", shown(&window, .named("p3"), .before));
    try testing.expectEqualStrings("4", shown(&window, .named("p4"), .before));
    try testing.expectEqualStrings("1", shown(&window, .named("d1"), .before));
    try testing.expectEqualStrings("2", shown(&window, .named("d2"), .before));
}

test "attr() shows each element's own attribute, and its fallback where the element has none (css-values-5 §7.7)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("named"), .classes = examples.classes(&.{"tip"}), .attributes = &.{.{ .name = .named("data-label"), .value = "Save" }} } },
        .{ .box = .{ .id = .named("other"), .classes = examples.classes(&.{"tip"}), .attributes = &.{.{ .name = .named("data-label"), .value = "Open file" }} } },
        .{ .box = .{ .id = .named("bare"), .classes = examples.classes(&.{"tip"}) } },
    } };
    var window = try examples.open(&root,
        \\.tip::before { content: "[" attr(data-label, "none") "]" }
    );
    defer window.deinit();
    try testing.expectEqualStrings("[Save]", shown(&window, .named("named"), .before));
    try testing.expectEqualStrings("[Open file]", shown(&window, .named("other"), .before));
    try testing.expectEqualStrings("[none]", shown(&window, .named("bare"), .before));
}

test "`::marker` takes its own content, color and font size, over what its list item gives it (css-lists-3 §3.3)" {
    const root: Element = .{ .children = &.{
        item("one", &.{ "li", "loud" }),
        item("two", &.{ "li", "said" }),
    } };
    var window = try examples.open(&root,
        \\.li { display: list-item; color: #000000; font-size: 14px; list-style-type: decimal }
        \\.li::marker { color: #ff0000; font-size: 22px }
        \\.said::marker { content: "-> " counter(list-item) " " }
    );
    defer window.deinit();
    const core = &window.core;
    try testing.expectEqualStrings("1. ", shown(&window, .named("one"), .marker));
    try testing.expectEqualStrings("-> 2 ", shown(&window, .named("two"), .marker));
    const marker = boxOf(core, Core.root, examples.find(&window, .named("one")), .marker).?;
    const tape = &core.views.items(.tape)[Core.root];
    const text = tape.texts.items[tape.nodes.items(.payload)[marker + 1]];
    try testing.expectEqual(Color.rgb(0xff0000), text.color);
    try testing.expectEqual(22, text.size);
    try testing.expectEqual(Color.rgb(0x000000), examples.textColor(&window, .named("one")));
}

test "a marker takes the properties of its text alone, and stands where its item's list-style-position says (css-lists-3 §3.1.1)" {
    const root: Element = .{ .children = &.{item("one", &.{"li"})} };
    var window = try examples.open(&root,
        \\.li { display: list-item; list-style: decimal inside }
        \\.li::marker { padding: 4px; margin-left: 9px; opacity: 0.5; letter-spacing: 2px; text-shadow: 1px 1px #000000; list-style: square outside }
    );
    defer window.deinit();
    const core = &window.core;
    const marker = boxOf(core, Core.root, examples.find(&window, .named("one")), .marker).?;
    const made = styleAt(core, Core.root, marker);
    try testing.expectEqual(.@"inline", made.display);
    try testing.expectEqual(0, made.padding.left);
    try testing.expectEqual(1, made.opacity);
    const tape = &core.views.items(.tape)[Core.root];
    try testing.expectEqual(1, tape.text_shadows.?.around(tape, marker).list().len);
    try testing.expectEqualStrings("1. ", shown(&window, .named("one"), .marker));
    // Two characters and a space of 7 each, with 2 after each of them.
    try testing.expectEqual(3 * (7 + 2), tape.nodes.items(.rect)[marker].w);
}

test "an inline box, an inline block and a flow root are list items too, and the marker of an inline box is inside it (css-display-3 §2.3, css-lists-3 §3.4)" {
    const root: Element = .{ .children = &.{ item("box", &.{ "li", "box" }), item("block", &.{ "li", "block" }), item("root", &.{ "li", "root" }) } };
    var window = try examples.open(&root,
        \\.li { list-style-type: decimal }
        \\.box { display: inline list-item }
        \\.block { display: inline flow-root list-item }
        \\.root { display: flow-root list-item }
    );
    defer window.deinit();
    const core = &window.core;
    const Expected = struct { []const u8, style.Display, style.Position };
    inline for (.{ "box", "block", "root" }, [_]Expected{ .{ "1. ", .@"inline", .static }, .{ "2. ", .block, .absolute }, .{ "3. ", .block, .absolute } }) |name, expected| {
        const id: Tape.Id = .named(name);
        try testing.expectEqualStrings(expected[0], shown(&window, id, .marker));
        const made = styleAt(core, Core.root, boxOf(core, Core.root, examples.find(&window, id), .marker).?);
        try testing.expectEqual(expected[1], made.display.box());
        try testing.expectEqual(expected[2], made.rare(.placement).position);
    }
}

/// A list in two views: the first holds `count` items and a button that
/// adds one, the second three, and each counts its renders.
const Lists = struct {
    pub const Props = struct { count: u32, renders: *[2]u32 };

    pub fn render(_: *Lists, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")}, .width = .fill });
        defer ui.close(page);
        _ = ui.mount(Part, .{ .count = props.count, .renders = &props.renders[0], .has_button = true }, .{ .id = .named("first") });
        _ = ui.mount(Part, .{ .count = 3, .renders = &props.renders[1], .has_button = false }, .{ .id = .named("second") });
    }

    const Part = struct {
        added: u32 = 0,

        pub const Props = struct { count: u32, renders: *u32, has_button: bool };

        pub fn render(part: *Part, ui: *Ui, props: Part.Props) !void {
            props.renders.* += 1;
            const list = ui.open(.{ .classes = &.{.named("list")} });
            defer ui.close(list);
            if (props.has_button) {
                const add = ui.open(.{ .id = .named("add"), .width = .{ .fixed = 80 }, .height = .{ .fixed = 20 }, .clickable = true });
                defer ui.close(add);
                if (ui.wasClicked(add)) part.added += 1;
            }
            for (0..props.count + part.added) |i| {
                const li = ui.open(.{ .id = .index(i), .classes = &.{.named("li")} });
                defer ui.close(li);
                ui.write("item", .{});
            }
        }
    };
};

/// The texts of the markers of view `row`, in order, into `out`.
fn markersOf(core: *const Core, row: u32, out: [][]const u8) [][]const u8 {
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    var len: usize = 0;
    for (0..nodes.len) |n| {
        if (Tape.generatedOf(nodes, @intCast(n)) != .marker) continue;
        out[len] = textAt(core, row, @intCast(n));
        len += 1;
    }
    return out[0..len];
}

/// The views that the root view mounts, in the order of their slots.
fn viewsOf(core: *const Core) [2]u32 {
    const children = core.views.items(.children)[Core.root].items;
    return .{ children[0], children[1] };
}

const lists_sheet =
    \\.page { counter-reset: list-item }
    \\.li { display: list-item; list-style-type: decimal }
;

test "a counter crosses views, and an item added to the first view renumbers the second with no run of its body" {
    var renders: [2]u32 = @splat(0);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Lists, .{ .count = 2, .renders = &renders }, .{ .size = .{ .w = 320, .h = 400 }, .sheet = lists_sheet });
    const core = &driver.window.core;
    const first, const second = viewsOf(core);
    var texts: [8][]const u8 = undefined;
    const before = markersOf(core, second, &texts);
    try testing.expectEqual(3, before.len);
    try testing.expectEqualStrings("3. ", before[0]);
    try testing.expectEqualStrings("5. ", before[2]);
    const walks = core.styles.?.counters.walks;
    const second_renders = renders[1];

    try driver.click(.{ .id = .named("add") });
    try harness.advance(.zero);
    try testing.expectEqual(second_renders, renders[1]);
    const after = markersOf(core, second, &texts);
    try testing.expectEqualStrings("4. ", after[0]);
    try testing.expectEqualStrings("6. ", after[2]);
    try testing.expectEqualStrings("3. ", markersOf(core, first, &texts)[2]);
    try testing.expectEqual(walks + 1, core.styles.?.counters.walks);
}

test "a frame where no counter changed walks none, though a body ran" {
    var renders: [2]u32 = @splat(0);
    var window: TestWindow = try .init(testing.allocator, testing.io, Lists, .{ .count = 2, .renders = &renders }, .{ .sheet = lists_sheet });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const walks = core.styles.?.counters.walks;
    const second_renders = renders[1];
    window.invalidate();
    for (core.views.items(.dirty)[1..]) |*marks| marks.render = true;
    try window.frame();
    try testing.expectEqual(second_renders + 1, renders[1]);
    try testing.expectEqual(walks, core.styles.?.counters.walks);
    var texts: [8][]const u8 = undefined;
    try testing.expectEqualStrings("5. ", markersOf(core, viewsOf(core)[1], &texts)[2]);
}

test "a warm frame allocates nothing while a sheet numbers every item of two views" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var renders: [2]u32 = @splat(0);
    var window: TestWindow = try .init(failing.allocator(), testing.io, Lists, .{ .count = 4, .renders = &renders }, .{
        .sheet = lists_sheet ++ ".li::before { content: counters(list-item, \".\") }",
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
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

/// A list item that can be hovered, whose body counts its runs.
const Hovered = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Hovered, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const li = ui.open(.{ .id = .named("li"), .classes = &.{.named("li")}, .clickable = true });
        defer ui.close(li);
        ui.write("Hover me", .{});
    }
};

test "a hover that changes a marker restyles it, renumbers nothing, and runs no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.li { display: list-item; list-style-type: decimal; width: 200px; height: 40px; margin-left: 40px; color: #000000 }
        \\.li:hover::marker { color: #ff0000 }
        \\.li:hover { list-style-type: upper-roman }
    });
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const keys = tape.nodes.items(.key);
    const li: u32 = @intCast(std.mem.findScalar(Tape.Key, keys, (try driver.find(.{ .id = .named("li") })).key).?);
    const marker = boxOf(core, Core.root, li, .marker).?;
    try testing.expectEqualStrings("1. ", textAt(core, Core.root, marker));

    try driver.moveTo(.{ .x = 60, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(Color.rgb(0xff0000), tape.texts.items[tape.nodes.items(.payload)[marker + 1]].color);
    try testing.expectEqualStrings("I. ", textAt(core, Core.root, marker));

    try driver.moveTo(.{ .x = 300, .y = 200 });
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0x000000), tape.texts.items[tape.nodes.items(.payload)[marker + 1]].color);
    try testing.expectEqualStrings("1. ", textAt(core, Core.root, marker));
    try testing.expectEqual(1, renders);
}

/// Three list items: a paragraph whose marker is outside, a paragraph
/// whose marker is inside, and a box that is no paragraph.
const Items = struct {
    pub const Props = struct {};

    pub fn render(_: *Items, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .classes = &.{.named("list")}, .width = .fill });
        defer ui.close(list);
        {
            const p = ui.openParagraph(.{ .id = .named("outside"), .classes = &.{.named("li")}, .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.write("first item", .{});
        }
        {
            const p = ui.openParagraph(.{ .id = .named("inside"), .classes = &.{ .named("li"), .named("in") }, .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.write("second item", .{});
        }
        {
            const box = ui.open(.{ .id = .named("block"), .classes = &.{.named("li")}, .width = .fill });
            defer ui.close(box);
            ui.write("third item", .{});
        }
    }
};

test "an outside marker hangs before its item's first line and takes no room on it, and an inside one starts the line (css-lists-3 §3.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Items, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.list { padding-left: 40px }
        \\.li { display: list-item; list-style-type: decimal; font-size: 14px }
        \\.in { list-style-position: inside }
    });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const nodes = core.views.items(.tape)[Core.root].nodes.slice();
    const rects = nodes.items(.rect);
    const outside = examples.find(&window, .named("outside"));
    const inside = examples.find(&window, .named("inside"));
    const block = examples.find(&window, .named("block"));
    const outside_marker = rects[boxOf(core, Core.root, outside, .marker).?];
    const inside_marker = rects[boxOf(core, Core.root, inside, .marker).?];
    const block_marker = rects[boxOf(core, Core.root, block, .marker).?];
    try testing.expectEqual(40, rects[outside].x);
    try testing.expect(outside_marker.w > 0);
    try testing.expectApproxEqAbs(rects[outside].x, outside_marker.x + outside_marker.w, 1);
    try testing.expect(outside_marker.y >= rects[outside].y and outside_marker.y < rects[outside].y + rects[outside].h);
    // The marker takes no room, so the item is one line as high as the
    // item whose marker is in its line.
    try testing.expectApproxEqAbs(rects[inside].h, rects[outside].h, 1);
    try testing.expectApproxEqAbs(rects[inside].x, inside_marker.x, 1);
    try testing.expect(inside_marker.w > 0);
    // The marker of an item that is no paragraph leaves the flow and stands
    // before the item's content, which starts at the item's top.
    try testing.expectApproxEqAbs(rects[block].x, block_marker.x + block_marker.w, 1);
    try testing.expectApproxEqAbs(rects[block].y, block_marker.y, 1);
    const words = boxOf(core, Core.root, block, .marker).? + 2;
    try testing.expectEqual(.text, nodes.items(.kind)[words]);
    try testing.expectApproxEqAbs(rects[block].y, rects[words].y, 1);
}

/// An item of one long word, and a formatting context that holds a float.
const Crowded = struct {
    pub const Props = struct {};

    pub fn render(_: *Crowded, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .classes = &.{.named("list")}, .width = .fill });
        defer ui.close(list);
        {
            const p = ui.openParagraph(.{ .id = .named("word"), .classes = examples.classes(&.{ "li", "narrow" }) }, .{});
            defer ui.closeParagraph(p);
            ui.write("incomprehensibilities", .{});
        }
        {
            const p = ui.openParagraph(.{ .id = .named("context"), .classes = examples.classes(&.{ "li", "context" }) }, .{});
            defer ui.closeParagraph(p);
            ui.close(ui.open(.{ .classes = examples.classes(&.{"float"}) }));
            ui.write("x", .{});
        }
    }
};

test "an outside marker stays on the line of a word that is wider than its item, and before a formatting context that holds a float (css-lists-3 §3.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Crowded, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.list { padding-left: 40px }
        \\.li { display: list-item; list-style-type: decimal; font-size: 16px; line-height: 20px }
        \\.narrow { width: 20px }
        \\.context { overflow: hidden }
        \\.float { float: left; width: 15px; height: 15px }
    });
    defer window.deinit();
    try window.frame();
    const rects = window.core.views.items(.tape)[Core.root].nodes.items(.rect);
    try testing.expectEqual(20, rects[examples.find(&window, .named("word"))].h);
    for ([_]Tape.Id{ .named("word"), .named("context") }) |id| {
        const marker = rects[boxOf(&window.core, Core.root, examples.find(&window, id), .marker).?];
        try testing.expectEqual(40, marker.x + marker.w);
    }
}

/// An item beside a float, and one under it.
const Pushed = struct {
    pub const Props = struct {};

    pub fn render(_: *Pushed, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .classes = &.{.named("list")}, .width = .fill });
        defer ui.close(list);
        ui.close(ui.open(.{ .classes = examples.classes(&.{"float"}) }));
        for ([_]Tape.Id{ .named("beside"), .named("under") }) |id| {
            const p = ui.openParagraph(.{ .id = id, .classes = examples.classes(&.{"li"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("x", .{});
        }
    }
};

test "the bullet of an outside marker that a float pushes into its item is as far before the text as any other (css-lists-3 §3.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Pushed, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.list { display: block; padding-left: 40px }
        \\.li { display: list-item; list-style-type: disc; font-size: 16px; line-height: 20px }
        \\.float { float: left; width: 60px; height: 20px }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var bullets: [2]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .quad or record.rect.w == 0 or record.rect.w != record.rect.h) continue;
        bullets[count] = record.rect.x;
        count += 1;
    }
    try testing.expectEqual(2, count);
    try testing.expectApproxEqAbs(60, bullets[0] - bullets[1], 0.01);
}

/// An empty item in the only cell of a table that stands on a line.
const Celled = struct {
    pub const Props = struct {};

    pub fn render(_: *Celled, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        const table = ui.open(.{ .id = .named("table"), .display = .inline_table });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        const cell = ui.open(.{ .display = .table_cell });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = examples.classes(&.{"li"}) }));
    }
};

test "an empty list item gives its table the baseline of its outside marker (css-lists-3 §3.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Celled, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet = ".li { display: list-item; list-style-type: disc }" });
    defer window.deinit();
    try window.frame();
    const rects = window.core.views.items(.tape)[Core.root].nodes.items(.rect);
    try testing.expectEqual(0, rects[examples.find(&window, .named("table"))].y);
}

test "an outside marker starts between two device pixels, as far before an item that is a paragraph as before one that is a box (css-lists-3 §3.4)" {
    // The marker "1. " is 22.5 wide, so its pens stand at 17.5 and 25. From a
    // whole pixel they would stand at 17 and 24.5 or at 18 and 25.5.
    var window: TestWindow = try .init(testing.allocator, testing.io, Items, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.list { padding-left: 40px }
        \\.li { display: list-item; list-style-type: decimal; font-size: 15px }
        \\
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // Only the three markers draw left of the items' content at 40.
    var pens: [6]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph or record.rect.x >= 40) continue;
        pens[count] = record.rect.x;
        count += 1;
    }
    try testing.expectEqual([6]f32{ 17, 25, 17, 25, 17, 25 }, pens);
}

/// A list item that is no paragraph, whose content a negative margin pulls
/// over its marker.
const Covered = struct {
    pub const Props = struct {};

    pub fn render(_: *Covered, ui: *Ui, _: Props) !void {
        const item_box = ui.open(.{ .classes = &.{.named("li")}, .width = .fill });
        defer ui.close(item_box);
        const line = ui.openParagraph(.{ .display = .block, .width = .fill }, .{});
        defer ui.closeParagraph(line);
        ui.close(ui.open(.{ .id = .named("cover"), .display = .inline_block, .margin = .{ .left = .{ .fixed = -40 } }, .width = .{ .fixed = 80 }, .height = .{ .fixed = 20 }, .background = .rgb(0x102030) }));
    }
};

test "an outside marker paints with its item's content, under what comes after it there (css-lists-3 §3.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Covered, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.li { display: list-item; list-style-type: decimal; margin-left: 40px }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var marker: ?usize = null;
    var cover: ?usize = null;
    for (records, 0..) |record, i| {
        if (record.kind == .glyph and marker == null) marker = i;
        if (record.kind == .quad and std.meta.eql(record.rect, examples.rect(&window, .named("cover")))) cover = i;
    }
    try testing.expect(marker.? < cover.?);
}

/// A paragraph with an inline block of text in it, beside an element out
/// of flow.
const Beside = struct {
    pub const Props = struct {};

    pub fn render(_: *Beside, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        {
            const p = ui.openParagraph(.{ .id = .named("p"), .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.write("before ", .{});
            {
                const chip = ui.open(.{ .id = .named("chip"), .display = .inline_block });
                defer ui.close(chip);
                ui.write("chip", .{});
            }
            ui.write(" after", .{});
        }
        const out = ui.open(.{ .position = .absolute, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } });
        ui.close(out);
    }
};

test "a paragraph's inline block of text lays out beside an element out of flow" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Beside, .{}, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    try testing.expect(examples.rect(&window, .named("chip")).w > 0);
}

test "the integer of a counter is a number or a math function, which rounds (css-values-4 §calc-type-checking)" {
    const root: Element = .{ .children = &.{ item("a", &.{"a"}), item("b", &.{"b"}), item("c", &.{"c"}) } };
    var window = try examples.open(&root,
        \\.a { counter-reset: a calc(3 + 5) }
        \\.a::before { content: counter(a) }
        \\.b { counter-reset: b 0; counter-increment: b calc(4 + 6) c max(1, 2) }
        \\.b::before { content: counter(b) "," counter(c) }
        \\.c { counter-set: b calc(7 / 2) }
        \\.c::before { content: counter(b) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("8", shown(&window, .named("a"), .before));
    try testing.expectEqualStrings("10,2", shown(&window, .named("b"), .before));
    try testing.expectEqualStrings("4", shown(&window, .named("c"), .before));
}

test "a var() gives a counter its name and integer, a list its style and a box its quotes (css-variables-1 §using-variables)" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"root"}) }, .children = &.{
        item("one", &.{"step"}),
        item("two", &.{ "step", "big" }),
        .{ .box = .{ .classes = examples.classes(&.{"roman"}) }, .children = &.{ item("r1", &.{"li"}), item("r2", &.{ "li", "dash" }) } },
        .{ .box = .{ .classes = examples.classes(&.{"short"}) }, .children = &.{item("s1", &.{"li"})} },
        item("quoted", &.{"quoted"}),
        item("unset", &.{"unset"}),
    } };
    var window = try examples.open(&root,
        \\.root { --by: 2; --style: upper-roman; --quotes: "<" ">"; counter-reset: n }
        \\.step { counter-increment: n var(--by) }
        \\.big { --by: calc(2 * 5) }
        \\.step::before { content: counter(n) }
        \\.li { display: list-item }
        \\.roman { counter-reset: list-item; list-style-type: var(--style) }
        \\.dash { --mark: "- "; list-style-type: var(--mark) }
        \\.short { counter-reset: list-item 4; list-style: inside var(--style) }
        \\.quoted { quotes: var(--quotes) }
        \\.quoted::before { content: open-quote "q" close-quote }
        \\.unset { counter-increment: n 100; list-style-type: square }
        \\.unset { counter-increment: n var(--missing) }
        \\.unset::before { content: counter(n) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("2", shown(&window, .named("one"), .before));
    try testing.expectEqualStrings("12", shown(&window, .named("two"), .before));
    try testing.expectEqualStrings("I. ", shown(&window, .named("r1"), .marker));
    try testing.expectEqualStrings("- ", shown(&window, .named("r2"), .marker));
    try testing.expectEqualStrings("V. ", shown(&window, .named("s1"), .marker));
    try testing.expectEqualStrings("<q>", shown(&window, .named("quoted"), .before));
    // Invalid at computed-value time, it takes no declaration below it.
    try testing.expectEqualStrings("12", shown(&window, .named("unset"), .before));
}

/// An element whose class the props turn on.
const Dial = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Dial, ui: *Ui, props: Props) !void {
        const dial = ui.open(.{ .id = .named("dial"), .classes = if (props.is_on.*) examples.classes(&.{ "dial", "on" }) else examples.classes(&.{"dial"}) });
        defer ui.close(dial);
        ui.write("dial", .{});
    }
};

test "a counter runs from one number to another with a transition of a registered integer" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Dial, .{ .is_on = &is_on }, .{ .sheet =
        \\@property --n { syntax: "<integer>"; inherits: false; initial-value: 0 }
        \\.dial { --n: 0; counter-reset: n var(--n); transition: --n 10s linear }
        \\.on { --n: 100 }
        \\.dial::before { content: counter(n) "%" }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqualStrings("0%", shown(&window, .named("dial"), .before));
    is_on = true;
    window.invalidate();
    try window.frame();
    for ([_]struct { u32, []const u8 }{ .{ 1, "10%" }, .{ 2, "20%" }, .{ 5, "50%" }, .{ 11, "100%" } }) |step| {
        try window.runTimers(.fromNanoseconds(@as(i96, step[0]) * std.time.ns_per_s));
        try window.runFrameTimers();
        try window.frame();
        try testing.expectEqualStrings(step[1], shown(&window, .named("dial"), .before));
    }
}

test "a counter behind a media query counts from when the window opens it, with no body run" {
    const root: Element = .{ .children = &.{ item("a", &.{"a"}), item("b", &.{"a"}) } };
    var window = try examples.open(&root,
        \\@media (width > 600px) { .a { counter-increment: n } }
        \\.a::before { content: counter(n) }
    );
    defer window.deinit();
    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqualStrings("0", shown(&window, .named("b"), .before));
    try window.resize(.{ .w = 800, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqualStrings("2", shown(&window, .named("b"), .before));
}

test "a counter of a style that extends a disclosure triangle turns with its element's flow, and again when a media query changes it" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("plain"), .classes = examples.classes(&.{"c"}) } },
        .{ .box = .{ .id = .named("leftward"), .classes = examples.classes(&.{ "c", "rtl" }) } },
        .{ .box = .{ .id = .named("down"), .classes = examples.classes(&.{ "c", "vertical" }) } },
        .{ .box = .{ .id = .named("turning"), .classes = examples.classes(&.{ "c", "turning" }) } },
    } };
    var window = try examples.open(&root,
        \\@counter-style closed { system: extends disclosure-closed }
        \\.c::before { content: counter(x, closed) }
        \\.rtl { direction: rtl }
        \\.vertical { writing-mode: vertical-rl }
        \\@media (width < 400px) { .turning { writing-mode: vertical-lr; direction: rtl } }
    );
    defer window.deinit();
    try testing.expectEqualStrings("\u{25B8}", shown(&window, .named("plain"), .before));
    try testing.expectEqualStrings("\u{25C2}", shown(&window, .named("leftward"), .before));
    try testing.expectEqualStrings("\u{25BE}", shown(&window, .named("down"), .before));
    try testing.expectEqualStrings("\u{25B8}", shown(&window, .named("turning"), .before));
    try window.resize(.{ .w = 300, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqualStrings("\u{25B4}", shown(&window, .named("turning"), .before));
    try testing.expectEqualStrings("\u{25B8}", shown(&window, .named("plain"), .before));
}

test "a marker takes the counter style of the sheet that replaced the one before it, after the frame that took it too" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var renders: u32 = 0;
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = ".li { display: list-item }" });
    const core = &driver.window.core;
    try driver.window.setSheet(
        \\@counter-style stars { system: cyclic; symbols: "*"; suffix: " " }
        \\@counter-style pluses { system: cyclic; symbols: "+"; suffix: " " }
        \\.li { display: list-item; width: 200px; height: 40px; list-style-type: stars }
        \\.li:hover { list-style-type: pluses }
    , null);
    try harness.advance(.zero);
    const tape = &core.views.items(.tape)[Core.root];
    const li: u32 = @intCast(std.mem.findScalar(Tape.Key, tape.nodes.items(.key), (try driver.find(.{ .id = .named("li") })).key).?);
    try testing.expectEqualStrings("* ", textAt(core, Core.root, boxOf(core, Core.root, li, .marker).?));
    try driver.moveTo(.{ .x = 60, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqualStrings("+ ", textAt(core, Core.root, boxOf(core, Core.root, li, .marker).?));
}

test "the properties that number and mark take a `var()`, and what it makes invalid leaves them unset (css-variables-1 §invalid-variables)" {
    const list = examples.classes(&.{"list"});
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = list }, .children = &.{
            item("s1", &.{ "li", "dash" }), item("s2", &.{ "li", "roman" }), item("s3", &.{"li"}), item("s4", &.{ "li", "bad" }), item("s5", &.{ "li", "back" }), item("s6", &.{ "li", "again" }),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "short" }) }, .children = &.{item("t1", &.{"li"})} },
        item("n", &.{"number"}),
    } };
    var window = try examples.open(&root,
        \\.list { counter-reset: list-item var(--from, 4); --type: square; list-style-type: var(--type) }
        \\.short { --all: inside "+ "; list-style: var(--all) }
        \\.li { display: list-item }
        \\.dash { --mark: "- "; list-style-type: var(--mark) }
        \\.roman { --mark: lower-roman; list-style-type: var(--mark) }
        \\.bad { --mark: 3px; list-style-type: var(--mark) }
        \\.back { list-style-type: disc }
        \\.li.back { list-style-type: unset }
        \\.again::marker { content: "x" }
        \\.li.again::marker { content: initial }
        \\.number { --step: 7; counter-set: n var(--step) }
        \\.number::after { content: counter(n) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("- ", shown(&window, .named("s1"), .marker));
    try testing.expectEqualStrings("vi. ", shown(&window, .named("s2"), .marker));
    // Each of the rest takes the square of the list around it.
    for ([_]Tape.Id{ .named("s3"), .named("s4"), .named("s5"), .named("s6") }) |id| try testing.expectEqualStrings("\u{25AA} ", shown(&window, id, .marker));
    try testing.expectEqualStrings("+ ", shown(&window, .named("t1"), .marker));
    const core = &window.core;
    try testing.expectEqual(.@"inline", styleAt(core, Core.root, boxOf(core, Core.root, examples.find(&window, .named("t1")), .marker).?).display);
    try testing.expectEqualStrings("7", shown(&window, .named("n"), .after));
}

test "a generated box that is a list item has a marker of its own, which counts it and takes no rule of ::marker (css-lists-3 §3.1)" {
    const root: examples.Element = .{ .box = .{ .classes = examples.classes(&.{"list"}) }, .children = &.{
        .{ .box = .{ .id = .named("li"), .classes = examples.classes(&.{"li"}) }, .text = "x" },
        .{ .box = .{ .id = .named("inside"), .classes = examples.classes(&.{ "li", "inside" }) }, .text = "x" },
    } };
    var window = try examples.open(&root,
        \\.list { padding-left: 40px; white-space: normal }
        \\.li { display: list-item; list-style-type: decimal; font-size: 16px; line-height: 20px; color: #000000 }
        \\::marker { color: #ff0000 }
        \\.li::before, .li::after { display: list-item; content: "y" }
        \\.inside::before, .inside::after { list-style-position: inside }
    );
    defer window.deinit();
    const core = &window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    const li = examples.find(&window, .named("li"));
    try testing.expectEqualStrings("1. ", textAt(core, Core.root, boxOf(core, Core.root, li, .marker).?));
    for ([_]Tape.Generated{ .before, .after }, [_][]const u8{ "2. ", "3. " }) |which, text| {
        const box = boxOf(core, Core.root, li, which).?;
        const marker = boxOf(core, Core.root, box, .marker).?;
        try testing.expectEqualStrings(text, textAt(core, Core.root, marker));
        try testing.expectEqual(Color.rgb(0x000000), tape.texts.items[nodes.items(.payload)[marker + 1]].color);
        const rects = nodes.items(.rect);
        // The space at the end of the marker's text is a part of it.
        try testing.expectEqual(24, rects[marker].w);
        try testing.expectEqual(20, rects[box].h);
        try testing.expectEqual(rects[box].y, rects[marker].y);
        try testing.expectApproxEqAbs(40, rects[marker].x + rects[marker].w, 1);
    }
    // A marker inside a generated box is not drawn, and counts.
    const inside = examples.find(&window, .named("inside"));
    try testing.expectEqualStrings("4. ", textAt(core, Core.root, boxOf(core, Core.root, inside, .marker).?));
    const box = boxOf(core, Core.root, inside, .before).?;
    try testing.expectEqual(0, nodes.items(.rect)[boxOf(core, Core.root, box, .marker).?].w);
}

test "the marker of a generated box takes the rules that name both pseudo-elements, matched against the element that has the box (css-pseudo-4 §4.2)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("one"), .classes = examples.classes(&.{"li"}), .attributes = &.{.{ .name = .named("data-mark"), .value = "=> " }}, .clickable = true } },
        .{ .box = .{ .id = .named("two"), .classes = examples.classes(&.{ "li", "plain" }) } },
    } };
    var window = try examples.open(&root,
        \\.li { display: block; color: #000000 }
        \\.li::before, .li::after { display: list-item; list-style-type: decimal; content: "y" }
        \\.li::before::marker { content: attr(data-mark, "none "); color: #0000ff }
        \\.li:hover::before::marker { color: #ff0000 }
        \\.plain::after::marker { content: "a marker with more text than a counter takes " }
        \\.li::marker, ::marker::before, .li::before::before { content: "never"; color: #00ff00 }
    );
    defer window.deinit();
    const core = &window.core;
    const Marker = struct {
        fn of(target: *TestWindow, id: Tape.Id, which: Tape.Generated) struct { []const u8, Color } {
            const tape = target.core.tapeOf(Core.root);
            const box = boxOf(&target.core, Core.root, examples.find(target, id), which).?;
            const marker = boxOf(&target.core, Core.root, box, .marker).?;
            return .{ textAt(&target.core, Core.root, marker), tape.texts.items[tape.nodes.items(.payload)[marker + 1]].color };
        }
    };
    const black: Color = .rgb(0x000000);
    try testing.expectEqualDeep(.{ "=> ", Color.rgb(0x0000ff) }, Marker.of(&window, .named("one"), .before));
    try testing.expectEqualDeep(.{ "2. ", black }, Marker.of(&window, .named("one"), .after));
    try testing.expectEqualDeep(.{ "none ", Color.rgb(0x0000ff) }, Marker.of(&window, .named("two"), .before));
    try testing.expectEqualDeep(.{ "a marker with more text than a counter takes ", black }, Marker.of(&window, .named("two"), .after));
    const rect = core.tapeOf(Core.root).nodes.items(.rect)[examples.find(&window, .named("one"))];
    try window.dispatch(.{ .pointer_move = .{ .x = rect.x + 1, .y = rect.y + 1 } });
    try window.frame();
    try testing.expectEqualDeep(.{ "=> ", Color.rgb(0xff0000) }, Marker.of(&window, .named("one"), .before));
}

test "a counter property that is `inherit` takes the counters of the element around (css-cascade-4 §inherit)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{ "outer", "count" }) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{ "inner", "count" }) }, .children = &.{
                .{ .box = .{ .id = .named("last"), .classes = examples.classes(&.{ "inner", "count" }) } },
                .{ .box = .{ .id = .named("unset"), .classes = examples.classes(&.{ "unset", "count" }) } },
            } },
        } },
    } };
    var window = try examples.open(&root,
        \\.outer { counter-increment: n 5 }
        \\.inner { counter-increment: inherit }
        \\.unset { counter-increment: unset }
        \\.count::before { content: counter(n) }
    );
    defer window.deinit();
    for ([_]Tape.Id{ .named("outer"), .named("inner"), .named("last"), .named("unset") }, [_][]const u8{ "5", "10", "15", "15" }) |id, text| {
        try testing.expectEqualStrings(text, shown(&window, id, .before));
    }
}
