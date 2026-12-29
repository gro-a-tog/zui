//! Containment (css-contain-2 §containment-types) and `content-visibility`
//! (§content-visibility), as tests of what a user of zui sees. Each declares
//! elements in a window on the testing backend, styles it with a sheet read
//! at run time as `examples.zig` does, and reads back where they stand, what
//! they show and what takes input.

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Ui = @import("../../Ui.zig");
const geometry = @import("../../geometry.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element named `name` with the class of that name, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

/// The text that the box `which` of the element named `name` shows.
fn shown(window: *const TestWindow, comptime name: []const u8, which: Tape.Generated) []const u8 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    const generated = Tape.generatedBoxes(nodes, examples.find(window, .named(name)))[@backingInt(which)].?;
    std.safety.assert(nodes.items(.kind)[generated + 1] == .text);
    return tape.textBytes(tape.texts.items[nodes.items(.payload)[generated + 1]]);
}

test "a box whose size is contained is as big as an empty one, and a grid as its tracks and gaps (css-contain-2 §containment-size)" {
    const root = box("root", &.{
        box("sized", &.{box("first", &.{})}),
        box("minimum", &.{box("second", &.{})}),
        box("grid", &.{box("cell", &.{})}),
        box("last", &.{}),
    });
    var window = try examples.open(&root,
        \\.root { display: block; width: 200px }
        \\.sized { display: block; contain: size }
        \\.first { display: block; height: 40px }
        \\.minimum { display: block; contain: size; min-height: 10px }
        \\.second { display: block; height: 10px; margin-bottom: 30px }
        \\.grid { display: grid; contain: size; grid-template: 20px 5px / 30px 30px; gap: 3px }
        \\.cell { height: 90px }
        \\.last { display: block; height: 1px }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Rect{ .w = 200 }, examples.rect(&window, .named("sized")));
    // The child overflows the box, which is no taller for it.
    try testing.expectEqual(40, examples.rect(&window, .named("first")).h);
    // The child's margin does not collapse through the end of a box whose
    // height it has no say in.
    try testing.expectEqual(10, examples.rect(&window, .named("minimum")).h);
    try testing.expectEqual(10, examples.rect(&window, .named("grid")).y);
    try testing.expectEqual(28, examples.rect(&window, .named("grid")).h);
    try testing.expectEqual(38, examples.rect(&window, .named("last")).y);
}

test "a box whose layout is contained starts a formatting context, holds positioned boxes, and has no baseline (css-contain-2 §containment-layout)" {
    const root = box("root", &.{
        box("contained", &.{ box("float", &.{}), box("fixed", &.{}) }),
        box("row", &.{
            .{ .box = .{ .id = .named("plain"), .classes = examples.classes(&.{"item"}) }, .text = "x" },
            .{ .box = .{ .id = .named("bare"), .classes = examples.classes(&.{ "item", "layout" }) }, .text = "x" },
        }),
    });
    var window = try examples.open(&root,
        \\.root { display: block; width: 200px; padding: 10px }
        \\.contained { display: block; contain: layout }
        \\.float { float: left; width: 20px; height: 30px; margin-top: 5px }
        \\.fixed { position: fixed; right: 0; bottom: 0; width: 4px; height: 4px }
        \\.row { display: flex; flex-direction: row; align-items: baseline }
        \\.item { padding-bottom: 12px; font-size: 16px; line-height: 20px }
        \\.layout { contain: layout }
    );
    defer window.deinit();
    const contained = examples.rect(&window, .named("contained"));
    try testing.expectEqual(35, contained.h);
    const fixed = examples.rect(&window, .named("fixed"));
    try testing.expectEqual(contained.x + contained.w, fixed.x + fixed.w);
    try testing.expectEqual(contained.y + contained.h, fixed.y + fixed.h);
    // Its bottom edge stands where the baseline of the other is.
    const plain = examples.rect(&window, .named("plain"));
    const bare = examples.rect(&window, .named("bare"));
    try testing.expect(bare.y < plain.y);
    try testing.expectEqual(plain.h, bare.h);
}

test "a box whose paint is contained cuts what is inside it at its padding edge, and holds positioned boxes (css-contain-2 §containment-paint)" {
    const root = box("root", &.{box("pane", &.{ box("wide", &.{}), box("badge", &.{}) })});
    var window = try examples.open(&root,
        \\.root { display: block; padding: 10px }
        \\.pane { display: block; contain: paint; width: 60px; height: 40px; border: 5px solid black }
        \\.wide { display: block; width: 90px; height: 90px }
        \\.badge { position: absolute; top: 0; right: 0; width: 4px; height: 4px }
    );
    defer window.deinit();
    const pane = examples.rect(&window, .named("pane"));
    const badge = examples.rect(&window, .named("badge"));
    try testing.expectEqual([2]f32{ pane.x + pane.w - 5, pane.y + 5 }, .{ badge.x + badge.w, badge.y });
    const tape = &window.core.views.items(.tape)[Core.root];
    const clip = tape.clips.items[tape.clipOf(examples.find(&window, .named("pane"))).?];
    try testing.expectEqual(geometry.Rect{ .x = pane.x + 5, .y = pane.y + 5, .w = pane.w - 10, .h = pane.h - 10 }, clip.rect);
}

test "a sheet's filter makes the element the containing block of what is positioned inside it, and a transform of an inline box makes none (filter-effects-1 §FilterProperty, css-transforms-1 §transformable-element)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = examples.classes(&.{"root"}) });
            defer ui.close(root);
            const line = ui.openParagraph(.{ .classes = examples.classes(&.{"line"}) }, .{});
            defer ui.closeParagraph(line);
            const holder = ui.open(.{ .classes = examples.classes(&.{"holder"}) });
            defer ui.close(holder);
            ui.close(ui.open(.{ .id = .named("part"), .classes = examples.classes(&.{"part"}) }));
            ui.close(ui.open(.{ .id = .named("badge"), .classes = examples.classes(&.{"badge"}) }));
        }
    };
    const plain =
        \\.root { display: block; position: relative; width: 100px; height: 80px; padding: 10px }
        \\.line { display: block }
        \\.holder { display: inline; margin-left: 30px }
        \\.part { display: inline-block; width: 40px; height: 20px }
        \\.badge { position: absolute; top: 0; left: 0; width: 4px; height: 4px }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    for ([_]struct { []const u8, bool }{
        .{ "", false },
        .{ ".holder { filter: brightness(0.5) }", true },
        .{ ".holder { backdrop-filter: brightness(0.5) }", true },
        .{ ".holder { transform: translate(3px); perspective: 9px; transform-style: preserve-3d }", false },
        .{ ".holder { display: inline-block; transform: translate(3px) }", true },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case[0]});
        const part = examples.rect(&window, .named("part"));
        try testing.expectEqual(40, part.x);
        try testing.expectEqual(if (case[1]) part.x else 0, examples.rect(&window, .named("badge")).x);
    }
}

test "a table whose paint is contained cuts at the box around it and its captions (css-contain-2 §containment-paint, CSS 2.2 §17.4)" {
    const root = box("root", &.{box("table", &.{ box("caption", &.{box("wide", &.{})}), box("cell", &.{}) })});
    var window = try examples.open(&root,
        \\.root { display: block; padding: 10px }
        \\.table { display: table; contain: paint; border: 5px solid black }
        \\.caption { display: table-caption; width: 40px }
        \\.wide { display: block; width: 90px; height: 20px }
        \\.cell { display: table-cell; width: 60px; height: 40px }
    );
    defer window.deinit();
    const table = examples.rect(&window, .named("table"));
    try testing.expectEqual(geometry.Rect{ .x = 10, .y = 30, .w = 70, .h = 50 }, table);
    const tape = &window.core.views.items(.tape)[Core.root];
    const clip = tape.clips.items[tape.clipOf(examples.find(&window, .named("table"))).?];
    try testing.expectEqual(geometry.Rect{ .x = 10, .y = 10, .w = 70, .h = 70 }, clip.rect);
}

test "a table whose paint is contained shows its captions and cuts what stands past the box around them both (css-contain-2 §containment-paint, CSS 2.2 §17.4)" {
    const root = box("root", &.{box("table", &.{ box("over", &.{box("wide", &.{})}), box("cell", &.{}), box("under", &.{}) })});
    var window = try examples.open(&root,
        \\.root { display: block; padding: 10px }
        \\.table { display: table; contain: paint; width: 60px; border: 5px solid black; border-radius: 9px }
        \\.over { display: table-caption; height: 12px; margin-bottom: 3px }
        \\.under { display: table-caption; caption-side: bottom; height: 7px; margin-bottom: 2px }
        \\.wide { display: block; width: 90px; height: 5px }
        \\.cell { display: table-cell; height: 20px }
    );
    defer window.deinit();
    const table = examples.rect(&window, .named("table"));
    const tape = &window.core.views.items(.tape)[Core.root];
    const clip = tape.clips.items[tape.clipOf(examples.find(&window, .named("table"))).?];
    try testing.expectEqual(geometry.Rect{ .x = table.x, .y = table.y - 15, .w = table.w, .h = table.h + 24 }, clip.rect);
    try testing.expect(!clip.is_round);
}

test "style containment keeps the counters and the quotes inside it from those outside (css-contain-2 §containment-style)" {
    const root = box("root", &.{
        .{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"item"}) } },
        box("scope", &.{
            box("wrap", &.{.{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{ "item", "open" }) } }}),
            .{ .box = .{ .id = .named("c"), .classes = examples.classes(&.{"item"}) } },
        }),
        .{ .box = .{ .id = .named("d"), .classes = examples.classes(&.{ "item", "open" }) } },
    });
    var window = try examples.open(&root,
        \\.root { counter-reset: n 10; quotes: "<" ">" "[" "]" }
        \\.scope { contain: style }
        \\.item { counter-increment: n }
        \\.item::before { content: counters(n, ".") }
        \\.open::after { content: open-quote }
    );
    defer window.deinit();
    try testing.expectEqualStrings("11", shown(&window, "a", .before));
    // The count inside starts at 0 at the contained element, so the element
    // after the one that began it goes on with it.
    try testing.expectEqualStrings("11.1", shown(&window, "b", .before));
    try testing.expectEqualStrings("11.2", shown(&window, "c", .before));
    try testing.expectEqualStrings("12", shown(&window, "d", .before));
    try testing.expectEqualStrings("<", shown(&window, "b", .after));
    try testing.expectEqualStrings("<", shown(&window, "d", .after));
}

/// A button in a panel of the class `panel`, and one after it. The first
/// declares that it is visible, whatever holds it.
const Panel = struct {
    pub const Props = struct { log: *Log };

    const Log = struct { inside: u32 = 0, after: u32 = 0 };

    const colors: struct { inside: geometry.Color, panel: geometry.Color } = .{ .inside = .rgb(0x0000ff), .panel = .rgb(0x008000) };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const panel = ui.open(.{ .id = .named("panel"), .classes = examples.classes(&.{"panel"}), .background = colors.panel });
            defer ui.close(panel);
            const inside = ui.open(.{ .id = .named("inside"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .background = colors.inside, .clickable = true, .focusable = true });
            defer ui.close(inside);
            ui.styleVisibility(.visible);
            if (ui.wasClicked(inside)) props.log.inside += 1;
            ui.write("inside", .{});
        }
        const after = ui.open(.{ .id = .named("after"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        defer ui.close(after);
        if (ui.wasClicked(after)) props.log.after += 1;
        ui.write("after", .{});
    }
};

test "`content-visibility: hidden` lays a box out as empty, and what is inside it shows nothing and takes no input (css-contain-2 §content-visibility)" {
    const gpa = testing.allocator;
    var harness: Harness = .init(gpa, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try harness.openWindow(Panel, .{ .log = &log }, .{
        .size = .{ .w = 200, .h = 200 },
        .sheet = ".panel { content-visibility: hidden; padding: 30px }",
    });
    try driver.enableAccessibility();
    try testing.expectEqual(60, (try driver.find(.{ .id = .named("panel") })).rect.h);
    const records = try driver.records(gpa);
    defer gpa.free(records);
    var panels: usize = 0;
    for (records) |record| {
        if (record.kind != .quad or record.rect.w == 0) continue;
        if (std.meta.eql(record.color, Panel.colors.panel)) panels += 1;
        try testing.expect(!std.meta.eql(record.color, Panel.colors.inside));
    }
    try testing.expectEqual(1, panels);
    try driver.click(.{ .id = .named("inside") });
    try testing.expectEqual(0, log.inside);
    // The focus passes over it, and a screen reader finds only the other.
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("after") }));
    try testing.expect(std.meta.isError(driver.findAccessible(.{ .role = .label, .name = "inside" })));
    _ = try driver.findAccessible(.{ .role = .label, .name = "after" });
}

test "`content-visibility: hidden` hides nothing in a table or a cell, whose size is that of what they hold (css-contain-2 §content-visibility)" {
    const gpa = testing.allocator;
    inline for (.{ "table", "table-cell", "table-caption" }) |display| {
        var harness: Harness = .init(gpa, testing.io, .{});
        defer harness.deinit();
        var log: Panel.Log = .{};
        const driver = try harness.openWindow(Panel, .{ .log = &log }, .{
            .size = .{ .w = 200, .h = 200 },
            .sheet = ".panel { display: " ++ display ++ "; content-visibility: hidden }",
        });
        const records = try driver.records(gpa);
        defer gpa.free(records);
        const is_shown = for (records) |record| {
            if (std.meta.eql(record.color, Panel.colors.inside)) break true;
        } else false;
        try testing.expectEqual(!std.mem.eql(u8, display, "table-caption"), is_shown);
    }
}

test "`content-visibility` adds its containment to that of `contain`, and `auto` shows what is inside" {
    const root = box("root", &.{ box("automatic", &.{box("tall", &.{})}), box("both", &.{box("late", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block; width: 100px }
        \\.automatic { display: block; content-visibility: auto }
        \\.tall { display: block; height: 20px; margin: 5px }
        \\.both { display: block; contain: size; content-visibility: auto }
        \\.late { display: block; height: 20px }
    );
    defer window.deinit();
    // The margins stay inside a box whose layout is contained.
    try testing.expectEqual(30, examples.rect(&window, .named("automatic")).h);
    try testing.expectEqual(0, examples.rect(&window, .named("both")).h);
}

/// A box that a pointer can hover, with a box inside it, whose body counts
/// its runs.
const Hovered = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Hovered, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const outer = ui.open(.{ .id = .named("outer"), .classes = &.{.named("outer")}, .clickable = true });
        defer ui.close(outer);
        const inner = ui.open(.{ .id = .named("inner"), .classes = &.{.named("inner")} });
        ui.close(inner);
    }
};

/// How tall the boxes of `Hovered` are.
const Heights = struct { outer: f32, inner: f32 };

/// Expects `Hovered` under `sheet` to stand as `rest` says while nothing
/// hovers it, as `hovered` says while the pointer is over it, and as `rest`
/// says once the pointer has left, with no run of its body.
fn expectHovered(sheet: []const u8, rest: Heights, hovered: Heights) !void {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
    try expectHeights(driver, rest);
    for (0..2) |_| {
        try driver.moveTo(.{ .x = 10, .y = 5 });
        try harness.advance(.zero);
        try expectHeights(driver, hovered);
        try driver.moveTo(.{ .x = 300, .y = 200 });
        try harness.advance(.zero);
        try expectHeights(driver, rest);
    }
    try testing.expectEqual(1, renders);
}

fn expectHeights(driver: anytype, expected: Heights) !void {
    const found: Heights = .{
        .outer = (try driver.find(.{ .id = .named("outer") })).rect.h,
        .inner = (try driver.find(.{ .id = .named("inner") })).rect.h,
    };
    try testing.expectEqual(expected, found);
}

test "`contain` in a rule of a state contains the element only while it is in the state (selectors-4 §the-hover-pseudo)" {
    try expectHovered(
        \\.outer { display: block; width: 100px; min-height: 10px }
        \\.inner { display: block; height: 40px }
        \\.outer:hover { contain: size }
    , .{ .outer = 40, .inner = 40 }, .{ .outer = 10, .inner = 40 });
}

test "`content-visibility` in a rule of a state skips what is inside only while the element is in the state" {
    try expectHovered(
        \\.outer { display: block; width: 100px; min-height: 10px }
        \\.inner { display: block; height: 40px }
        \\.outer:hover { content-visibility: hidden }
    , .{ .outer = 40, .inner = 40 }, .{ .outer = 10, .inner = 40 });
}

test "`margin-trim` in a rule of a state trims only while the element is in the state" {
    try expectHovered(
        \\.outer { display: flow-root; width: 100px }
        \\.inner { display: block; height: 40px; margin: 20px 0 5px }
        \\.outer:hover { margin-trim: block-start }
    , .{ .outer = 65, .inner = 40 }, .{ .outer = 45, .inner = 40 });
}

test "`container-type` in a rule of a state makes a query container only while the element is in the state" {
    try expectHovered(
        \\.outer { display: block; width: 100px }
        \\.inner { display: block; height: 40px }
        \\.outer:hover { container-type: inline-size }
        \\@container (width = 100px) { .inner { height: 70px } }
    , .{ .outer = 40, .inner = 40 }, .{ .outer = 70, .inner = 70 });
    // The name alone, on a container that every state has.
    try expectHovered(
        \\.outer { display: block; width: 100px; container-type: inline-size }
        \\.inner { display: block; height: 40px }
        \\.outer:hover { container-name: hovered }
        \\@container hovered (width = 100px) { .inner { height: 70px } }
    , .{ .outer = 40, .inner = 40 }, .{ .outer = 70, .inner = 70 });
}

test "a containment in a rule of a state goes with a change of look, and that of `::before` follows its element" {
    try expectHovered(
        \\.outer { display: block; width: 100px; min-height: 10px; background: red }
        \\.inner { display: block; height: 40px }
        \\.outer:hover { background: green; contain: size }
        \\.outer:hover { contain: none; content-visibility: hidden }
    , .{ .outer = 40, .inner = 40 }, .{ .outer = 10, .inner = 40 });
    try expectHovered(
        \\.outer { display: block; width: 100px }
        \\.outer::before { content: "x"; display: block; min-height: 10px; font-size: 16px; line-height: 30px }
        \\.outer:hover::before { contain: size }
        \\.inner { display: block; height: 40px }
    , .{ .outer = 70, .inner = 40 }, .{ .outer = 50, .inner = 40 });
}

test "a steady frame of contained boxes allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try harness.openWindow(Panel, .{ .log = &log }, .{
        .size = .{ .w = 200, .h = 200 },
        .sheet = ".panel { display: grid; grid-template: 20px / 30px; content-visibility: hidden; counter-increment: n } .panel::before { content: counter(n) }",
    });
    for (0..2) |_| {
        driver.window.invalidate();
        try driver.settle();
    }
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
}

test "a break before the first box or after the last one of a box whose layout is contained breaks no column around it (css-contain-2 §containment-layout)" {
    const root = box("columns", &.{ box("first", &.{}), box("contained", &.{ box("breaks", &.{}), box("second", &.{}), box("breaks_after", &.{}) }), box("last", &.{}) });
    var window = try examples.open(&root,
        \\.columns { display: block; columns: 2; column-gap: 0; column-fill: auto; width: 200px; height: 100px }
        \\.first, .breaks, .second, .breaks_after, .last { display: block; height: 10px }
        \\.contained { display: block; contain: layout }
        \\.breaks { break-before: column }
        \\.breaks_after { break-after: column }
    );
    defer window.deinit();
    inline for (.{ "first", "breaks", "second", "breaks_after", "last" }, 0..) |name, n| {
        const rect = examples.rect(&window, .named(name));
        try testing.expectEqual(0, rect.x);
        try testing.expectEqual(10 * n, rect.y);
    }
}
