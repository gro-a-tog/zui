//! The writing modes of css-writing-modes-4 as computed-style tests, through
//! a window styled by a sheet read at run time: how the three properties
//! inherit, and which side, corner and size of the screen each flow-relative
//! property sets in each mode and direction.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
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
    try testing.expectEqual(0.25, paragraphs.kept.items[0].corner.offset().y);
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
