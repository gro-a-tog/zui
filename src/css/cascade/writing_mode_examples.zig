//! The writing modes of css-writing-modes-4 as computed-style tests, through
//! a window styled by a sheet read at run time: how the three properties
//! inherit, and which side, corner and size of the screen each flow-relative
//! property sets in each mode and direction.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const scene = @import("../../scene.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const layout_position = @import("../../layout/position.zig");
const logical = @import("../logical.zig");
const Style = @import("Style.zig");
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;
const Writing = style.writing_mode.Writing;
const WritingMode = style.WritingMode;

fn px(value: f32) style.Length {
    return .{ .fixed = value };
}

/// The value of `property`, which a rare group of the style may hold.
fn valueOf(window: *const TestWindow, id: Tape.Id, property: Style.Property) Style.Value {
    return computed(window, id).get(property);
}

fn modeOf(window: *TestWindow, id: Tape.Id) WritingMode {
    const tape = window.core.tapeOf(0);
    return tape.modeOf(examples.find(window, id));
}

/// What the first text of the window's root view takes.
fn writingOf(window: *TestWindow) Writing {
    const tape = window.core.tapeOf(0);
    const id = tape.texts.items[0].spacing;
    return if (id == .none) .{} else tape.spacings.?.get(id).writing;
}

test "the three properties of a writing mode inherit (css-writing-modes-4 §3.2, §5.1, §9.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("child") }, .text = "a" },
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{"own"}) }, .children = &.{
            .{ .box = .{ .id = .named("under") } },
        } },
    } };
    var window = try open(&root,
        \\.page { writing-mode: vertical-rl; text-orientation: upright; text-combine-upright: digits 3 }
        \\.own { writing-mode: horizontal-tb }
    );
    defer window.deinit();
    try testing.expectEqual(Writing{ .mode = .vertical_rl, .orientation = .upright, .combine = .digits_3 }, writingOf(&window));
    try testing.expectEqual(.vertical_rl, modeOf(&window, .named("child")));
    try testing.expectEqual(.horizontal_tb, modeOf(&window, .named("own")));
    try testing.expectEqual(.horizontal_tb, modeOf(&window, .named("under")));
}

test "each value of the three properties computes, and one that is none of them sets nothing" {
    const Case = struct { []const u8, Writing };
    for ([_]Case{
        .{ "writing-mode: vertical-lr", .{ .mode = .vertical_lr } },
        .{ "writing-mode: sideways-rl", .{ .mode = .sideways_rl } },
        .{ "writing-mode: sideways-lr", .{ .mode = .sideways_lr } },
        // The values of SVG 1.1 (css-writing-modes-4 §3.2.1).
        .{ "writing-mode: tb-rl", .{ .mode = .vertical_rl } },
        .{ "writing-mode: tb", .{ .mode = .vertical_rl } },
        .{ "writing-mode: lr", .{} },
        .{ "writing-mode: rl-tb", .{} },
        .{ "writing-mode: vertical", .{} },
        .{ "text-orientation: sideways", .{ .orientation = .sideways } },
        .{ "text-orientation: sideways-right", .{ .orientation = .sideways } },
        .{ "text-combine-upright: all", .{ .combine = .all } },
        .{ "text-combine-upright: digits", .{ .combine = .digits_2 } },
        .{ "text-combine-upright: digits 5", .{} },
    }) |case| {
        const declaration, const expected = case;
        const root: Element = .{ .box = .{ .classes = classes(&.{"a"}) }, .text = "a" };
        const css = try testing.allocator.printSentinel(".a {{ {s} }}", .{declaration}, 0);
        defer testing.allocator.free(css);
        var window = try open(&root, css);
        defer window.deinit();
        errdefer std.debug.print("{s}\n", .{declaration});
        try testing.expectEqual(expected, writingOf(&window));
    }
}

/// A mode and a direction, and the sides that the start of the block, the end
/// of the line, the end of the block and the start of the line name in them.
const Sides = struct { []const u8, [4]logical.Side };

const flows = [_]Sides{
    .{ "", .{ .top, .right, .bottom, .left } },
    .{ "direction: rtl", .{ .top, .left, .bottom, .right } },
    .{ "writing-mode: vertical-rl", .{ .right, .bottom, .left, .top } },
    .{ "writing-mode: vertical-rl; direction: rtl", .{ .right, .top, .left, .bottom } },
    .{ "writing-mode: vertical-lr", .{ .left, .bottom, .right, .top } },
    .{ "writing-mode: vertical-lr; direction: rtl", .{ .left, .top, .right, .bottom } },
    .{ "writing-mode: sideways-rl", .{ .right, .bottom, .left, .top } },
    .{ "writing-mode: sideways-rl; direction: rtl", .{ .right, .top, .left, .bottom } },
    .{ "writing-mode: sideways-lr", .{ .left, .top, .right, .bottom } },
    .{ "writing-mode: sideways-lr; direction: rtl", .{ .left, .bottom, .right, .top } },
};

fn edge(edges: geometry.Edges, side: logical.Side) f32 {
    return switch (side) {
        inline else => |tag| @field(edges, @tagName(tag)),
    };
}

fn marginOf(of: Style, side: logical.Side) style.Length {
    return switch (side) {
        .top => of.margin_top,
        .right => of.margin_right,
        .bottom => of.margin_bottom,
        .left => of.margin_left,
    };
}

test "each flow-relative side is the one the element's own mode and direction put it on (css-writing-modes-4 §6.4)" {
    for (flows) |flow| {
        const own, const sides = flow;
        const root: Element = .{ .box = .{ .id = .named("a"), .classes = classes(&.{ "a", "b" }) } };
        const css = try testing.allocator.printSentinel(
            \\.a {{ {s} }}
            \\.b {{ position: relative; margin-block: 1px 3px; margin-inline: 4px 2px;
            \\  padding-block-start: 1px; padding-inline-end: 2px; padding-block-end: 3px; padding-inline-start: 4px;
            \\  inset-block-start: 1px; inset-inline-end: 2px; inset-block-end: 3px; inset-inline-start: 4px;
            \\  border-block-width: 1px 3px; border-inline-width: 4px 2px; border-style: solid; border-block-start-style: dotted;
            \\  scroll-margin-block: 1px 3px; scroll-margin-inline: 4px 2px;
            \\  inline-size: 40px; block-size: 20px; min-inline-size: 10px; max-block-size: 30px;
            \\  border-start-start-radius: 5px; border-end-start-radius: 6px }}
        , .{own}, 0);
        defer testing.allocator.free(css);
        var window = try open(&root, css);
        defer window.deinit();
        errdefer std.debug.print("{s}\n", .{own});
        const a = computed(&window, .named("a"));
        for (sides, 1..) |side, i| {
            const length: f32 = @floatFromInt(i);
            try testing.expectEqual(px(length), marginOf(a, side));
            try testing.expectEqual(length, edge(a.padding, side));
            try testing.expectEqual(length, edge(a.border_widths, side));
            const inset: Style.Property = switch (side) {
                inline else => |tag| @field(Style.Property, "inset_" ++ @tagName(tag)),
            };
            try testing.expectEqual(Style.Value.of(style.Mixed(style.Length), .{ .length = px(length) }), valueOf(&window, .named("a"), inset));
        }
        try testing.expectEqual(style.BorderStyle.dotted, switch (sides[0]) {
            .top => a.border_top_style,
            .right => a.border_right_style,
            .bottom => a.border_bottom_style,
            .left => a.border_left_style,
        });
        const is_vertical = std.mem.find(u8, own, "writing-mode") != null;
        const across: style.Sizing, const down: style.Sizing = .{ .{ .fixed = 40 }, .{ .fixed = 20 } };
        try testing.expectEqual(if (is_vertical) down else across, a.width);
        try testing.expectEqual(if (is_vertical) across else down, a.height);
        try testing.expectEqual(px(10), if (is_vertical) a.min_height else a.min_width);
        try testing.expectEqual(px(30), if (is_vertical) a.max_width else a.max_height);
        // The corner where the block and the line start, and where the block
        // ends and the line starts.
        var corners: geometry.Corners = .{};
        for ([_]struct { logical.Side, f32 }{ .{ sides[0], 5 }, .{ sides[2], 6 } }) |corner| {
            const block_side, const radius = corner;
            const is_top = block_side == .top or sides[3] == .top;
            const is_left = block_side == .left or sides[3] == .left;
            if (is_top and is_left) corners.top_left = radius;
            if (is_top and !is_left) corners.top_right = radius;
            if (!is_top and is_left) corners.bottom_left = radius;
            if (!is_top and !is_left) corners.bottom_right = radius;
        }
        try testing.expectEqual(corners, a.radius);
    }
}

test "a flow-relative side and the physical one it names in a vertical mode share a value, and the later wins (css-logical-1 §box)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("logical-last"), .classes = classes(&.{"logical-last"}) } },
        .{ .box = .{ .id = .named("physical-last"), .classes = classes(&.{"physical-last"}) } },
    } };
    var window = try open(&root,
        \\.page { writing-mode: vertical-rl }
        \\.logical-last { margin-right: 5px; margin-top: 6px; margin-block-start: 10px }
        \\.physical-last { margin-block-start: 10px; margin-right: 2px; margin-inline-start: 7px }
    );
    defer window.deinit();
    const logical_last = computed(&window, .named("logical-last"));
    try testing.expectEqual(px(10), logical_last.margin_right);
    try testing.expectEqual(px(6), logical_last.margin_top);
    const physical_last = computed(&window, .named("physical-last"));
    try testing.expectEqual(px(2), physical_last.margin_right);
    try testing.expectEqual(px(7), physical_last.margin_top);
}

/// A row whose first element declares its writing mode in Zig, and a view
/// inside it that declares none.
const Declared = struct {
    pub const Props = struct {};

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            const box = ui.open(.{ .id = .named("inner") });
            ui.close(box);
        }
    };

    pub fn render(_: *Declared, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        const declared = ui.open(.{ .id = .named("declared"), .classes = &.{.named("start")} });
        ui.styleText(.{ .spacing = &.{ .writing = .{ .mode = .sideways_lr } } });
        const child = ui.open(.{ .id = .named("child"), .classes = &.{.named("start")} });
        ui.close(child);
        _ = ui.mount(Inner, .{}, .{});
        ui.close(declared);
        const beside = ui.open(.{ .id = .named("beside"), .classes = &.{.named("start")} });
        ui.close(beside);
    }
};

test "a side follows a writing mode declared in Zig, which goes down into the elements and views inside" {
    for ([_]?[]const u8{ null, ".start { margin-inline-start: 8px; inline-size: 30px }" }) |sheet| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Declared, .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(.sideways_lr, modeOf(&window, .named("declared")));
        try testing.expectEqual(.sideways_lr, modeOf(&window, .named("child")));
        try testing.expectEqual(.horizontal_tb, modeOf(&window, .named("beside")));
        const mounted = window.core.views.items(.tape)[1];
        try testing.expectEqual(.sideways_lr, mounted.modeOf(0));
        try testing.expectEqual(.sideways_lr, mounted.layout_scratch.?.mode);
        if (sheet == null) continue;
        for ([_]Tape.Id{ .named("declared"), .named("child") }) |id| {
            const own = computed(&window, id);
            try testing.expectEqual(px(8), own.margin_bottom);
            try testing.expectEqual(style.Length.zero, own.margin_left);
            try testing.expectEqual(style.Sizing{ .fixed = 30 }, own.height);
        }
        try testing.expectEqual(px(8), computed(&window, .named("beside")).margin_left);
    }
}

test "a sheet that gives no element a vertical mode turns no block side" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"plain"}) } }} };
    var window = try open(&root, ".plain { margin-block: 4px; block-size: 10px; writing-mode: horizontal-tb }");
    defer window.deinit();
    const rules = &window.core.styles.?.rules;
    try testing.expect(!rules.has_flow_relative);
    try testing.expect(!rules.features.contains(.flow));
}

test "a direction shrinks an item of a row as it shrinks without one, however the row comes to be" {
    const root: Element = .{ .children = &.{.{
        .box = .{ .id = .named("row"), .classes = classes(&.{"row"}) },
        .children = &.{
            .{ .box = .{ .id = .named("fixed"), .classes = classes(&.{ "turned", "fixed" }) } },
            .{ .box = .{ .id = .named("fit"), .classes = classes(&.{ "turned", "fit" }) }, .children = &.{
                .{ .box = .{ .classes = classes(&.{"inner"}) } },
                .{ .box = .{ .classes = classes(&.{"inner"}) } },
            } },
        },
    }} };
    const sheet = ".row { width: 60px; height: 40px } .fixed { width: 50px; height: 10px } .fit { flex-flow: row wrap } .inner { width: 20px; height: 10px }";
    for ([_][]const u8{ ".row { flex-direction: row }", ".row:hover { flex-direction: row }" }) |row| {
        var expected: [2][2]f32 = undefined;
        for ([_][]const u8{ "", ".turned { direction: rtl }" }, 0..) |turn, i| {
            errdefer std.debug.print("{s} {s}\n", .{ row, turn });
            const text = try testing.allocator.printSentinel("{s} {s} {s}", .{ sheet, row, turn }, 0);
            defer testing.allocator.free(text);
            var harness: Harness = .init(testing.allocator, testing.io, .{});
            defer harness.deinit();
            const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = text });
            for ([_]geometry.Point{ .{ .x = 10, .y = 30 }, .{ .x = 300, .y = 200 } }, 0..) |pointer, k| {
                try driver.moveTo(pointer);
                try harness.advance(.zero);
                const widths = [2]f32{ examples.rect(driver.window, .named("fixed")).w, examples.rect(driver.window, .named("fit")).w };
                if (i == 0) expected[k] = widths;
                try testing.expectEqual(expected[k], widths);
            }
        }
    }
}

test "an edge halfway between two device pixels goes to the right one of them whichever side the lines follow each other from (css-writing-modes-4 §7)" {
    const part: Element = .{ .box = .{ .classes = classes(&.{"part"}) } };
    const item: Element = .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) }, .children = &.{ part, part } };
    const around: Element = .{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{item} };
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{around} };
    inline for (.{
        .{ "width: 101px; writing-mode: vertical-rl", .{ 41, 101 }, .{ 81, 101 }, .{ 60, 81 } },
        .{ "width: 100.5px; writing-mode: vertical-rl", .{ 40, 101 }, .{ 80, 101 }, .{ 60, 80 } },
        .{ "width: 101px; writing-mode: vertical-lr", .{ 0, 61 }, .{ 40, 61 }, .{ 20, 40 } },
        .{ "width: 101px", .{ 0, 61 }, .{ 40, 61 }, .{ 20, 40 } },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try open(&root,
            \\.root, .around, .item, .part { display: block }
            \\.around { height: 60px }
            \\.item { width: 60.5px; writing-mode: vertical-rl }
            \\.part { width: 20.5px }
            \\
        ++ ".around { " ++ case[0] ++ " }");
        defer window.deinit();
        const first = examples.find(&window, .named("item"));
        const rects = window.core.tapeOf(0).nodes.items(.rect)[first..][0..3];
        inline for (rects, 1..) |rect, i| {
            try testing.expectEqual(case[i][0], rect.x);
            try testing.expectEqual(case[i][1], rect.x + rect.w);
        }
    }
}

test "the text of a box in lines from the right starts as far past its device pixel as the box does (css-writing-modes-4 §7)" {
    const part: Element = .{ .box = .{ .classes = classes(&.{"part"}) } };
    const text: Element = .{ .box = .{ .classes = classes(&.{"text"}) }, .is_paragraph = true, .text = "a" };
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{ part, text } };
    var window = try open(&root,
        \\.root, .text { display: block }
        \\.root { height: 60px; writing-mode: vertical-rl }
        \\.part { width: 20.25px }
    );
    defer window.deinit();
    const paragraphs = window.core.tapeOf(0).paragraphScratch().?;
    // Less the lean that sends an edge halfway between two pixels to the right.
    try testing.expectApproxEqAbs(0.25, paragraphs.kept.items[0].corner.offset().y, 1.0 / 64.0);
}

test "a box that its insets put halfway between two device pixels stands with its text where one in flow does (css-writing-modes-4 §7)" {
    const box: Element = .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) } };
    const paragraph: Element = .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) }, .is_paragraph = true, .text = "a" };
    inline for (.{ box, paragraph }) |child| {
        const around: Element = .{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{child} };
        const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{around} };
        // A page of one mode, and a box of another than its page's.
        inline for (.{ ".root", ".around" }) |turned| inline for (.{ .{ "vertical-rl", 61, 91 }, .{ "vertical-lr", 11, 41 } }) |case| {
            errdefer std.log.err("{s} {s}", .{ turned, case[0] });
            const sheet = ".root, .around, .box { display: block } .around { position: relative; width: 101px; height: 60px } .box { width: 30px; height: 20px } " ++
                turned ++ " { writing-mode: " ++ case[0] ++ " } ";
            var placed = try open(&root, sheet ++ ".box { position: absolute; inset-block-start: 10.5px; inset-inline-start: 0 }");
            defer placed.deinit();
            // The padding keeps the margin inside its box.
            var flowing = try open(&root, sheet ++ ".around { box-sizing: border-box; padding-block-start: 0.5px } .box { margin-block-start: 10px }");
            defer flowing.deinit();
            const corner = placed.core.tapeOf(0).nodes.items(.rect)[1].x;
            const rect = placed.core.tapeOf(0).nodes.items(.rect)[examples.find(&placed, .named("box"))];
            try testing.expectEqual(case[1], rect.x - corner);
            try testing.expectEqual(case[2], rect.x + rect.w - corner);
            const expected = try flowing.renderer.records(testing.allocator);
            defer testing.allocator.free(expected);
            const found = try placed.renderer.records(testing.allocator);
            defer testing.allocator.free(found);
            try testing.expectEqualDeep(expected, found);
        };
    }
}

/// Where the box `box` starts and ends along each axis of the screen, from the
/// corner of the 100 by 60 box of `mode` around it, with `css`.
fn endsOf(root: *const Element, css: []const u8, box: Tape.Id, mode: []const u8) ![2][2]f32 {
    const sheet = try testing.allocator.printSentinel(
        ".root, .around, .box, .after {{ display: block }} .around {{ position: relative; width: 100px; height: 60px; writing-mode: {s} }} .box {{ block-size: 20px; inline-size: 20px }} {s}",
        .{ mode, css },
        0,
    );
    defer testing.allocator.free(sheet);
    var window = try open(root, sheet);
    defer window.deinit();
    const around = examples.rect(&window, .named("around"));
    const rect = examples.rect(&window, box);
    return .{ .{ rect.x - around.x, rect.x + rect.w - around.x }, .{ rect.y - around.y, rect.y + rect.h - around.y } };
}

/// Expects the box `box` to start and end where `starts` says of each mode along the
/// screen's x, as `endsOf` finds it.
fn expectAcross(root: *const Element, css: []const u8, box: Tape.Id, starts: []const struct { []const u8, f32, f32 }) !void {
    for (starts) |case| {
        const mode, const from, const to = case;
        errdefer std.debug.print("{s} in {s}\n", .{ css, mode });
        try testing.expectEqual([2]f32{ from, to }, (try endsOf(root, css, box, mode))[0]);
    }
}

/// A page with the box that `expectAcross` measures from, around `children`.
fn framed(comptime children: []const Element) Element {
    return comptime .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("around"), .classes = classes(&.{"around"}) }, .children = children },
    } };
}

const plain_box: Element = .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) } };

test "an inset that moves a box half a pixel puts it where a margin would (css-position-3 §3.1)" {
    const root = framed(&.{plain_box});
    try expectAcross(&root, ".box { position: relative; inset-block-start: 0.5px }", .named("box"), &.{ .{ "vertical-rl", 80, 100 }, .{ "sideways-rl", 80, 100 }, .{ "vertical-lr", 1, 21 } });
    // On a page that is vertical itself, which moves the box in its own flow.
    try expectAcross(&root, ".root { writing-mode: vertical-rl } .box { position: relative; inset-block-start: 0.5px }", .named("box"), &.{ .{ "vertical-rl", 80, 100 }, .{ "sideways-rl", 80, 100 } });
    try expectAcross(&root, ".box { position: relative; inset-block-start: 10px; inset-inline-start: 0.5px }", .named("box"), &.{ .{ "vertical-rl", 70, 90 }, .{ "vertical-lr", 10, 30 } });
    for ([_][]const u8{ "inset-block-start: -0.5px", "inset-block-end: 0.5px" }) |inset| {
        const css = try testing.allocator.print(".around {{ padding-block-start: 10px }} .box {{ position: relative; {s} }}", .{inset});
        defer testing.allocator.free(css);
        try expectAcross(&root, css, .named("box"), &.{ .{ "vertical-rl", 71, 91 }, .{ "sideways-rl", 71, 91 }, .{ "vertical-lr", 10, 30 }, .{ "sideways-lr", 10, 30 } });
    }
}

test "a sticky box that its inset moves half a pixel goes to the right one of two device pixels, or the lower (css-position-3 §3.4)" {
    const space: Element = comptime .{ .box = .{ .classes = classes(&.{"space"}) } };
    const root = framed(&.{ space, plain_box });
    const Case = struct { []const u8, []const u8, geometry.Point };
    for ([_]Case{
        .{ "horizontal-tb", "inset-block-start: 5.5px", .{ .x = 0, .y = 6 } },
        .{ "horizontal-tb", "inset-block-end: 5.5px } .space { block-size: 40px", .{ .x = 0, .y = -5 } },
        .{ "vertical-rl", "inset-block-start: 5.5px", .{ .x = -5, .y = 0 } },
        .{ "vertical-rl", "inset-block-end: 5.5px } .space { block-size: 80px", .{ .x = 6, .y = 0 } },
        .{ "vertical-lr", "inset-block-start: 5.5px", .{ .x = 6, .y = 0 } },
        .{ "vertical-lr", "inset-inline-start: 5.5px", .{ .x = 0, .y = 6 } },
        .{ "sideways-lr", "inset-inline-start: 5.5px", .{ .x = 0, .y = -5 } },
    }) |case| {
        const mode, const css, const expected = case;
        errdefer std.debug.print("{s} in {s}\n", .{ css, mode });
        const sheet = try testing.allocator.printSentinel(
            ".root, .around, .space, .box {{ display: block }} .around {{ overflow: hidden; width: 100px; height: 60px; writing-mode: {s} }} .box {{ position: sticky; block-size: 20px; inline-size: 20px; {s} }}",
            .{ mode, css },
            0,
        );
        defer testing.allocator.free(sheet);
        var window = try open(&root, sheet);
        defer window.deinit();
        const tape = window.core.tapeOf(0);
        try testing.expectEqual(expected, layout_position.stickyOffset(tape, examples.find(&window, .named("box")), 1));
    }
}

test "a box out of flow in an area of a grid that starts on half a pixel meets the items beside it (css-grid-2 §9)" {
    const root = framed(&.{plain_box});
    const css = ".around { display: grid; grid-template-rows: 10.5px 20px } .box { grid-row: 2 / 3; block-size: auto; ";
    inline for (.{ "", "position: absolute; inset-block: 0" }) |position| {
        try expectAcross(&root, css ++ position ++ " }", .named("box"), &.{ .{ "vertical-rl", 70, 90 }, .{ "sideways-rl", 70, 90 }, .{ "vertical-lr", 11, 31 } });
    }
    // On a page that also has columns, whose passes keep the parts of a pixel.
    const grid: Element = comptime .{ .box = .{ .classes = classes(&.{"grid"}) }, .children = &.{plain_box} };
    const in_columns = framed(&.{.{ .box = .{ .classes = classes(&.{"columns"}) }, .children = &.{grid} }});
    try expectAcross(
        &in_columns,
        ".columns { display: block; columns: 1 } .grid { display: grid; position: relative; grid-template-rows: 10.5px 20px } .box { grid-row: 2 / 3; block-size: auto; position: absolute; inset-block: 0 }",
        .named("box"),
        &.{ .{ "vertical-rl", 70, 90 }, .{ "sideways-rl", 70, 90 }, .{ "vertical-lr", 11, 31 } },
    );
}

test "a box on a line that starts on half a pixel stands where a block does (css-writing-modes-4 §7)" {
    const line: Element = comptime .{ .box = .{ .classes = classes(&.{"line"}) }, .is_paragraph = true, .children = &.{plain_box} };
    const alone = framed(&.{line});
    const in_columns = framed(&.{.{ .box = .{ .classes = classes(&.{"columns"}) }, .children = &.{line} }});
    const after_columns = framed(&.{ .{ .box = .{ .classes = classes(&.{"columns"}) } }, line });
    const css = ".columns { display: block; columns: 1; border-block-start: 5px solid } .line { display: block; margin-block-start: 5.5px; line-height: 0 } .box { display: inline-block; vertical-align: top }";
    for ([_]struct { *const Element, f32 }{ .{ &alone, 5 }, .{ &in_columns, 10 }, .{ &after_columns, 10 } }) |case| {
        const root, const start = case;
        try expectAcross(root, css, .named("box"), &.{
            .{ "vertical-rl", 80 - start, 100 - start }, .{ "sideways-rl", 80 - start, 100 - start },
            .{ "vertical-lr", start + 1, start + 21 },   .{ "sideways-lr", start + 1, start + 21 },
        });
    }
}

test "the boxes in columns, and those of a page that has columns, round as any other (css-multicol-1 §3)" {
    const root = framed(&.{
        .{ .box = .{ .classes = classes(&.{"columns"}) }, .children = &.{ .{ .box = .{ .id = .named("first"), .classes = classes(&.{"first"}) } }, plain_box } },
        .{ .box = .{ .id = .named("after"), .classes = classes(&.{"after"}) } },
    });
    const css = ".columns { display: block; columns: 2; column-gap: 0; column-fill: auto; block-size: 40px } .first { display: block } .first, .after { block-size: 10.5px }";
    try expectAcross(&root, css, .named("first"), &.{ .{ "vertical-rl", 90, 100 }, .{ "sideways-rl", 90, 100 }, .{ "vertical-lr", 0, 11 } });
    try expectAcross(&root, css, .named("box"), &.{ .{ "vertical-rl", 70, 90 }, .{ "sideways-rl", 70, 90 }, .{ "vertical-lr", 11, 31 } });
    try expectAcross(&root, css, .named("after"), &.{ .{ "vertical-rl", 50, 60 }, .{ "sideways-rl", 50, 60 }, .{ "vertical-lr", 40, 51 } });
    // One that both columns hold a part of.
    try expectAcross(&root, ".columns { display: block; columns: 2; column-gap: 0; column-fill: auto; block-size: 20.5px } .first { display: block; block-size: 10px } .box { block-size: 30px }", .named("box"), &.{ .{ "vertical-rl", 80, 100 }, .{ "vertical-lr", 0, 21 } });
}

test "an edge halfway between two pixels along lines that run up the screen goes on the lower one (css-writing-modes-4 §3.1)" {
    const alone = framed(&.{plain_box});
    const pair = framed(&.{.{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{plain_box} }});
    const line = framed(&.{.{ .box = .{ .classes = classes(&.{"line"}) }, .is_paragraph = true, .children = &.{plain_box} }});
    const deep = framed(&.{.{ .box = .{ .classes = classes(&.{"line"}) }, .is_paragraph = true, .children = &.{
        .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{plain_box} },
    } }});
    const Case = struct { *const Element, []const u8, [2]f32 };
    for ([_]Case{
        .{ &alone, ".box { margin-inline-start: 10.5px }", .{ 30, 50 } },
        .{ &alone, ".box { inline-size: 20.5px }", .{ 40, 60 } },
        .{ &alone, ".around { direction: rtl } .box { margin-inline-start: 10.5px }", .{ 11, 31 } },
        .{ &alone, ".box { float: left; margin-inline-start: 10.5px }", .{ 30, 50 } },
        .{ &alone, ".box { position: relative; inset-inline-start: 0.5px }", .{ 40, 60 } },
        .{ &alone, ".box { position: absolute; inset-inline-start: 10.5px }", .{ 30, 50 } },
        .{ &alone, ".box { position: absolute; inset-inline-end: 10.5px }", .{ 11, 31 } },
        .{ &alone, ".around { display: grid; grid-template-columns: 10.5px 20px } .box { grid-column: 2 }", .{ 30, 50 } },
        .{ &alone, ".around { display: grid; grid-template-columns: 10.5px 20px } .box { grid-column: 2; position: absolute }", .{ 30, 50 } },
        .{ &pair, ".outer { display: block; columns: 2; column-gap: 0; column-fill: auto; block-size: 40px } .box { margin-inline-start: 10.5px }", .{ 30, 50 } },
        .{ &line, ".line { display: block; line-height: 0 } .box { display: inline-block; margin-inline-start: 2.5px }", .{ 38, 58 } },
        .{ &deep, ".line { display: block; line-height: 0 } .outer { display: inline-block; margin-inline-start: 2.5px }", .{ 38, 58 } },
    }) |case| {
        const root, const css, const expected = case;
        errdefer std.debug.print("{s}\n", .{css});
        try testing.expectEqual(expected, (try endsOf(root, css, .named("box"), "sideways-lr"))[1]);
    }
    // In a box whose lines run down.
    const css = ".line { display: block; writing-mode: sideways-lr; line-height: 0 } .box { display: inline; margin-inline-start: 2.5px; padding-inline-start: 20px }";
    try testing.expectEqual([2]f32{ 38, 58 }, (try endsOf(&line, css, .named("box"), "vertical-rl"))[1]);
}

test "a box and the text in it have the same pixels whichever way the box around them runs (css-writing-modes-4 §7)" {
    const text: Element = comptime .{ .box = .{ .classes = classes(&.{"text"}) }, .is_paragraph = true, .text = "a a" };
    const root = framed(&.{.{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        plain_box,
        .{ .box = .{ .classes = classes(&.{"inner"}) }, .children = &.{ .{ .box = .{ .classes = classes(&.{"part"}) } }, text } },
    } }});
    const sheet = ".root, .around, .inner, .part, .text { display: block } .outer { display: flow-root } .around { width: 100px; height: 60px } .box, .part { background: #f00; inline-size: 20px; block-size: 10px } ";
    const modes = [_][]const u8{ "vertical-rl", "vertical-lr", "sideways-rl", "sideways-lr" };
    for ([_][]const u8{
        // Between two pixels on every side, and with edges halfway in it.
        ".outer { width: 40.4px; height: 40.4px; margin: 0.4px 0.4px 19.2px 59.2px } .box { margin-inline-start: 10.2px; margin-block-start: 5.2px }",
        ".outer { width: 40px; height: 40px; margin: 0 0 20px 60px } .box { inline-size: 20.5px; block-size: 10.5px } .text { line-height: 11px }",
        ".outer { width: 40.4px; height: 40.4px; margin: 0.4px 0.4px 19.2px 59.2px; display: flex; align-items: center } .part { inline-size: 10.3px }",
        ".outer { width: 40.4px; height: 40.4px; margin: 0.4px 0.4px 19.2px 59.2px; display: grid; grid: 10.7px 20.4px / 30.3px } .part { block-size: 6.3px }",
        ".outer { width: 40.4px; height: 40.4px; margin: 0.4px 0.4px 19.2px 59.2px } .inner { writing-mode: vertical-rl; margin: 1.3px } .text { writing-mode: vertical-lr; margin: 1.4px }",
    }) |css| {
        for (modes) |own| {
            var expected: ?[]const scene.Record = null;
            defer if (expected) |records| testing.allocator.free(records);
            for ([_][]const u8{own} ++ modes) |around| {
                errdefer std.debug.print("{s} in {s}: {s}\n", .{ own, around, css });
                const whole = try testing.allocator.print("{s} .around {{ writing-mode: {s} }} .outer {{ writing-mode: {s} }} {s}", .{ sheet, around, own, css });
                defer testing.allocator.free(whole);
                var window = try open(&root, whole);
                defer window.deinit();
                const found = try window.renderer.records(testing.allocator);
                if (expected) |records| {
                    defer testing.allocator.free(found);
                    try testing.expectEqualDeep(records, found);
                } else {
                    expected = found;
                    try testing.expect(found.len >= 4);
                }
            }
        }
    }
}

test "the lines of a paragraph that a column breaks stand on the lower pixel where their column starts between two along lines that run up (css-multicol-1 §3)" {
    const lines: Element = comptime .{ .box = .{ .classes = classes(&.{"lines"}) }, .is_paragraph = true, .text = "a a a a" };
    const root = framed(&.{.{ .box = .{ .classes = classes(&.{"columns"}) }, .children = &.{lines} }});
    const sheet = ".root, .around, .columns, .lines { display: block } .around { writing-mode: sideways-lr; width: 100px; height: 60px } " ++
        ".columns { columns: 2; column-fill: auto; inline-size: 41px; block-size: 40px } .lines { inline-size: 10px; line-height: 20px } ";
    // The second column starts 22 pixels up in one and 22.5 in the other.
    var whole = try open(&root, sheet ++ ".columns { column-gap: 3px }");
    defer whole.deinit();
    var between = try open(&root, sheet ++ ".columns { column-gap: 4px }");
    defer between.deinit();
    const expected = try whole.renderer.records(testing.allocator);
    defer testing.allocator.free(expected);
    const found = try between.renderer.records(testing.allocator);
    defer testing.allocator.free(found);
    try testing.expectEqual(4, expected.len);
    try testing.expectEqualDeep(expected, found);
}

test "the rows and the columns of a table that breaks at half a pixel paint what they do at a whole one (css-break-3 §5.4)" {
    const cell: Element = comptime .{ .box = .{ .classes = classes(&.{"cell"}) } };
    const row: Element = comptime .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{cell} };
    const column: Element = comptime .{ .box = .{ .classes = classes(&.{"column"}) } };
    const table: Element = comptime .{ .box = .{ .classes = classes(&.{"table"}) }, .children = &.{ column, row } };
    const root = framed(&.{.{ .box = .{ .classes = classes(&.{"columns"}) }, .children = &.{ plain_box, table } }});
    // What the box before the table and the columns take, and what that comes to.
    inline for (.{ .{ "vertical-rl", "10px", "20px" }, .{ "sideways-rl", "10px", "20px" }, .{ "vertical-lr", "11px", "21px" } }) |case| {
        errdefer std.debug.print("in {s}\n", .{case[0]});
        const sheet = ".root, .around, .columns, .box { display: block } .around { width: 100px; height: 60px; writing-mode: " ++ case[0] ++ " } .columns { columns: 2; column-fill: auto } " ++
            ".table { display: table; border-spacing: 0 } .row { display: table-row; background: #f00 } .cell { display: table-cell; padding: 0; inline-size: 10px; block-size: 20px } " ++
            ".column { display: table-column; background: linear-gradient(#0f0, #0f0) right / 4px 100% no-repeat #00f } ";
        var whole = try open(&root, sheet ++ ".box { block-size: " ++ case[1] ++ " } .columns { block-size: " ++ case[2] ++ " }");
        defer whole.deinit();
        var between = try open(&root, sheet ++ ".box { block-size: 10.5px } .columns { block-size: 20.5px }");
        defer between.deinit();
        const expected = try whole.renderer.records(testing.allocator);
        defer testing.allocator.free(expected);
        const found = try between.renderer.records(testing.allocator);
        defer testing.allocator.free(found);
        try testing.expect(expected.len >= 5);
        try testing.expectEqualDeep(expected, found);
    }
}

test "each collapsing table of a page paints its borders, whichever modes the tables have (CSS 2.2 §17.6.2)" {
    const cell: Element = .{ .box = .{ .classes = classes(&.{"cell"}) } };
    const wide: Element = .{ .box = .{ .classes = classes(&.{ "cell", "wide" }) } };
    const row: Element = .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{ cell, wide } };
    const down: Element = .{ .box = .{ .classes = classes(&.{"table"}) }, .children = &.{ row, row } };
    const turned: Element = .{ .box = .{ .classes = classes(&.{ "table", "turned" }) }, .children = &.{ row, row } };
    const css =
        \\.root { display: block }
        \\.table { display: table; float: left; border-collapse: collapse }
        \\.turned { writing-mode: vertical-lr }
        \\.row { display: table-row }
        \\.cell { display: table-cell; padding: 0; width: 10px; height: 10px; border: 1px solid #f00 }
        \\.wide { border-width: 3px }
    ;
    const count = struct {
        fn of(tables: []const Element) !usize {
            const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = tables };
            var window = try open(&root, css);
            defer window.deinit();
            const records = try window.renderer.records(testing.allocator);
            defer testing.allocator.free(records);
            var red: usize = 0;
            for (records) |record| red += @intFromBool(std.meta.eql(record.color, geometry.Color{ .r = 255, .g = 0, .b = 0, .a = 255 }));
            return red;
        }
    }.of;
    const each = .{ try count(&.{down}), try count(&.{turned}) };
    try testing.expect(each[0] != 0 and each[1] != 0);
    try testing.expectEqual(2 * each[0] + 3 * each[1], try count(&.{ turned, down, turned, down, turned }));
}

test "a cell that runs against its table stands where one does whose row and row group are declared (CSS 2.2 §17.2.1)" {
    const cells: []const Element = comptime &.{
        .{ .box = .{ .classes = classes(&.{"cell"}) }, .children = &.{plain_box} },
        .{ .box = .{ .classes = classes(&.{"cell"}) }, .is_paragraph = true, .text = "a" },
    };
    const row: Element = comptime .{ .box = .{ .classes = classes(&.{"row"}) }, .children = cells };
    const group: Element = comptime .{ .box = .{ .classes = classes(&.{"group"}) }, .children = &.{row} };
    const pages = [_]Element{
        framed(&.{.{ .box = .{ .classes = classes(&.{"table"}) }, .children = &.{group} }}),
        framed(&.{.{ .box = .{ .classes = classes(&.{"table"}) }, .children = &.{row} }}),
        framed(&.{.{ .box = .{ .classes = classes(&.{"table"}) }, .children = cells }}),
        framed(cells),
    };
    const sheet = ".root, .around, .box { display: block } .table { display: table } .group { display: table-row-group } .row { display: table-row } .cell { display: table-cell; padding: 1.3px; border: 1px solid #f00 } .box { background: #f00; inline-size: 20px; block-size: 10px }";
    for ([_][2][]const u8{ .{ "vertical-rl", "vertical-lr" }, .{ "vertical-lr", "vertical-rl" }, .{ "sideways-lr", "vertical-rl" } }) |modes| {
        const css = try testing.allocator.print("{s} .around {{ writing-mode: {s} }} .cell {{ writing-mode: {s} }}", .{ sheet, modes[0], modes[1] });
        defer testing.allocator.free(css);
        var declared = try open(&pages[0], css);
        defer declared.deinit();
        const expected = try declared.renderer.records(testing.allocator);
        defer testing.allocator.free(expected);
        try testing.expect(expected.len >= 3);
        for (pages[1..], 1..) |*page, left_out| {
            errdefer std.debug.print("{s} in {s}, {d} parts left out\n", .{ modes[1], modes[0], left_out });
            var window = try open(page, css);
            defer window.deinit();
            const found = try window.renderer.records(testing.allocator);
            defer testing.allocator.free(found);
            try testing.expectEqualDeep(expected, found);
        }
    }
}
