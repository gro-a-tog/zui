//! Tests of sizes that move to and from `auto`, `min-content`, `max-content`,
//! `fit-content` and `calc-size()` (css-values-5 §interpolate-size), which
//! layout works out in each frame over the size of the content.

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const style = @import("../../style.zig");
const stepTo = @import("font_size_examples.zig").stepTo;
const Element = examples.Element;
const classes = examples.classes;

/// An element that holds two words, each 40 pixels wide and 50 high, which
/// break after the first where there is no room.
const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"words"}) }, .children = &.{ .{ .box = .{ .classes = classes(&.{"word"}) } }, .{ .box = .{ .classes = classes(&.{"word"}) } } } },
    } },
} };

const page_sheet =
    \\.page { display: block; width: 400px; height: 200px }
    \\.box { display: block }
    \\.words { display: flex; flex-flow: wrap }
    \\.word { width: 40px; height: 50px }
    \\
;

/// The height of an easing's two points, which give an animation half way
/// three quarters of it and an eighth.
const eases = [_]f32{ -0.3, 0.3, 1.5 };

/// A property, what else the element declares, the value at both ends of the
/// keyframes, how each goes with the element's, and the size of the element at
/// each of `eases`.
const Case = struct { []const u8, []const u8, []const u8, []const u8, []const u8, [eases.len]f32 };

const cases = [_]Case{
    .{ "height", "height: 150px", "auto", "90px", "replace", .{ 38, 62, 110 } },
    .{ "height", "height: 150px", "0px", "auto", "replace", .{ 0, 15, 75 } },
    .{ "height", "height: 150px", "min-content", "100%", "replace", .{ 5, 95, 275 } },
    .{ "height", "height: 150px", "min(100%, 100px)", "fit-content", "replace", .{ 115, 85, 25 } },
    .{ "height", "height: auto", "100px", "200px", "add", .{ 120, 180, 300 } },
    .{ "height", "height: 10px", "auto", "100px", "add", .{ 45, 75, 135 } },
    .{ "height", "height: fit-content", "min-content", "200px", "add", .{ 50, 50, 250 } },
    .{ "height", "height: 10px", "calc-size(auto, size + 10px)", "auto", "replace", .{ 63, 57, 45 } },
    .{ "height", "height: 10px", "stretch", "100px", "replace", .{ 230, 170, 50 } },
    .{ "height", "height: 10px", "calc-size(any, 100px)", "calc-size(stretch, size / 2 + 20px)", "replace", .{ 94, 106, 130 } },
    .{ "height", "height: 10px", "max-content", "stretch", "replace", .{ 50, 50, 200 } },
    .{ "height", "height: 10px", "calc-size(auto, size)", "calc-size(50%, size)", "replace", .{ 50, 50, 100 } },
    .{ "height", "height: 10px", "fit-content(20px)", "100px", "replace", .{ 50, 50, 100 } },
    .{ "min-height", "height: 0", "min-content", "100px", "replace", .{ 35, 65, 125 } },
    .{ "min-height", "height: 0", "100px", "stretch", "replace", .{ 70, 130, 250 } },
    .{ "max-height", "height: 300px", "max-content", "10px", "replace", .{ 62, 38, 0 } },
    .{ "max-height", "height: 300px", "none", "10px", "replace", .{ 300, 300, 10 } },
    .{ "width", "width: 10px", "min-content", "200px", "replace", .{ 0, 88, 280 } },
    .{ "width", "width: 10px", "max-content", "50%", "replace", .{ 44, 116, 260 } },
    .{ "width", "width: 10px", "fit-content", "0px", "replace", .{ 104, 56, 0 } },
    .{ "width", "width: 10px", "auto", "100px", "replace", .{ 490, 310, 0 } },
    .{ "width", "width: 10px", "auto", "min-content", "replace", .{ 400, 400, 40 } },
    .{ "min-width", "width: 0", "fit-content", "200px", "replace", .{ 44, 116, 260 } },
    .{ "min-width", "width: 0", "min-content", "max-content", "replace", .{ 40, 40, 80 } },
    .{ "max-width", "width: 400px", "min-content", "200px", "replace", .{ 0, 88, 280 } },
};

fn sizeIn(window: *const TestWindow, property: []const u8) f32 {
    const rect = examples.rect(window, .named("box"));
    return if (std.mem.endsWith(u8, property, "width")) rect.w else rect.h;
}

test "keyframes move a size over the size of its content where interpolate-size allows keywords (css-values-5 §interpolate-size)" {
    for (&cases) |*case| for (eases, case[5]) |ease, size| {
        const property, const own, const from, const to, const composition, _ = case.*;
        errdefer std.debug.print("{s}: {s} to {s} at {d}\n", .{ property, from, to, ease });
        const sheet = try testing.allocator.print("{s}" ++
            \\.page {{ interpolate-size: allow-keywords }}
            \\.box {{ {s}; animation: move 1s cubic-bezier(0, {d}, 1, {d}) -0.5s paused; animation-composition: {s} }}
            \\@keyframes move {{ from {{ {s}: {s} }} to {{ {s}: {s} }} }}
        , .{ page_sheet, own, (ease - 0.125) / 0.75, (ease - 0.125) / 0.75, composition, property, from, property, to });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectApproxEqAbs(size, sizeIn(&window, property), 0.02);
    };
}

test "a keyword moves to no length where nothing allows it, and moves one that calc-size() gives (css-values-5 §interp-calc-size)" {
    for ([_][]const u8{ "auto", "calc-size(auto, size)" }, [_]f32{ 50, 65 }) |from, height| {
        const sheet = try testing.allocator.print("{s}" ++
            \\.box {{ animation: move 1s linear -0.3s paused }}
            \\@keyframes move {{ from {{ height: {s} }} to {{ height: 100px }} }}
        , .{ page_sheet, from });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectApproxEqAbs(height, sizeIn(&window, "height"), 0.02);
    }
}

const flex_sheet =
    \\.page { display: flex; flex-direction: row; width: 200px }
    \\.box { display: block; width: 30px; height: 10px; flex: 0 0 20px; min-width: 0; min-height: 0 }
    \\.words { width: 40px; height: 10px }
    \\
;

/// The value at both ends of keyframes of `flex-basis`, how each goes with the
/// 20 pixels of the element, and the width of the element, in a row of 200
/// pixels, at each of `eases`.
const basis_cases = [_]struct { []const u8, []const u8, []const u8, [eases.len]f32 }{
    .{ "0px", "100px", "replace", .{ 0, 30, 150 } },
    .{ "10%", "50%", "replace", .{ 0, 44, 140 } },
    .{ "50px", "50%", "replace", .{ 35, 65, 125 } },
    .{ "calc(10px + 10%)", "min(100%, 100px)", "replace", .{ 9, 51, 135 } },
    .{ "auto", "100px", "replace", .{ 30, 30, 100 } },
    .{ "content", "50%", "replace", .{ 40, 40, 100 } },
    .{ "max-content", "min-content", "replace", .{ 40, 40, 40 } },
    .{ "0px", "50%", "add", .{ 0, 50, 170 } },
};

test "keyframes move a flex-basis as a length and a percentage, and flip a keyword (css-flexbox-1 §flex-basis-property)" {
    for (&basis_cases) |*case| for (eases, case[3]) |ease, width| {
        const from, const to, const composition, _ = case.*;
        errdefer std.debug.print("{s} to {s} at {d}\n", .{ from, to, ease });
        const sheet = try testing.allocator.print("{s}" ++
            \\.box {{ animation: move 1s cubic-bezier(0, {d}, 1, {d}) -0.5s paused; animation-composition: {s} }}
            \\@keyframes move {{ from {{ flex-basis: {s} }} to {{ flex-basis: {s} }} }}
        , .{ flex_sheet, (ease - 0.125) / 0.75, (ease - 0.125) / 0.75, composition, from, to });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectApproxEqAbs(width, sizeIn(&window, "width"), 0.02);
    };
}

test "a share of a flex-basis is never below zero, however far an easing overshoots (css-values-4 §combining-range)" {
    const sheet = flex_sheet ++
        \\.box { animation: move 1s cubic-bezier(0, -2, 1, -2) -0.5s paused }
        \\@keyframes move { from { flex-basis: 0% } to { flex-basis: 100% } }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    const box = examples.find(&window, .named("box"));
    const basis = for (window.core.views.items(.tape)[0].rare_layouts.items) |*record| {
        if (record.node == box) break record.flex.basis;
    } else return error.NoRecord;
    try testing.expectEqual(style.Basis{ .percent = 0 }, basis);
}

test "a percentage of a flex-basis stays one while it moves, which no definite height makes the content (css-flexbox-1 §7.2.3)" {
    for ([_][2][]const u8{ .{ "0%", "100%" }, .{ "0px", "100px" } }, [_]f32{ 10, 0 }) |ends, height| {
        const sheet = try testing.allocator.print("{s}" ++
            \\.page {{ flex-direction: column; align-self: flex-start }} .box {{ height: 50px; animation: move 1s linear paused }}
            \\@keyframes move {{ from {{ flex-basis: {s} }} to {{ flex-basis: {s} }} }}
        , .{ flex_sheet, ends[0], ends[1] });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectApproxEqAbs(height, sizeIn(&window, "height"), 0.02);
    }
}

test "a transition of flex moves its basis, and jumps to a keyword" {
    const names = [_][]const u8{ "flex", "flex-basis", "all" };
    for (names) |name| for ([_][]const u8{ "120px", "60%", "min(100%, 120px)", "auto" }, [_]f32{ 50, 50, 50, 30 }) |to, width| {
        errdefer std.debug.print("{s} to {s}\n", .{ name, to });
        const sheet = try testing.allocator.print("{s}" ++
            \\.box {{ transition: {s} 1s linear }} .moved {{ flex-basis: {s} }}
        , .{ flex_sheet, name, to });
        defer testing.allocator.free(sheet);
        var given: ?Tape.Class = null;
        var window: TestWindow = try .init(testing.allocator, testing.io, Named, .{ .class = &given }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectApproxEqAbs(20, sizeIn(&window, "width"), 0.02);
        given = .named("moved");
        window.invalidate();
        try window.frame();
        try stepTo(&window, 300);
        try testing.expectApproxEqAbs(width, sizeIn(&window, "width"), 0.02);
        try stepTo(&window, 1500);
        try testing.expectApproxEqAbs(if (width == 30) width else 120, sizeIn(&window, "width"), 0.02);
    };
}

/// A `calc-size()` over `auto` that `depth` of them nest, each of which gives
/// its basis.
fn nested(depth: usize) ![]const u8 {
    const opening = "calc-size(";
    const closing = ", size / 2 + size / 2)";
    const text = try testing.allocator.alloc(u8, (opening.len + closing.len) * depth + "auto".len);
    var writer: std.Io.Writer = .fixed(text);
    writer.splatBytesAll(opening, depth) catch unreachable;
    writer.writeAll("auto") catch unreachable;
    writer.splatBytesAll(closing, depth) catch unreachable;
    return text;
}

test "a calc-size() nested deeper than sixteen is as large as its keyword and jumps, and one of sixteen moves (css-values-5 §interp-calc-size)" {
    for ([_]usize{ 16, 17, 20_000 }, [_][2]f32{ .{ 65, 65 }, .{ 50, 100 }, .{ 50, 100 } }) |depth, heights| {
        errdefer std.debug.print("{d} deep\n", .{depth});
        const from = try nested(depth);
        defer testing.allocator.free(from);
        const sheet = try testing.allocator.print("{s}" ++
            \\.keyed {{ animation: move 1s linear -0.3s paused }}
            \\.box {{ height: {s}; transition: height 1s linear }}
            \\.moved {{ height: calc-size(auto, size * 2) }}
            \\@keyframes move {{ from {{ height: {s} }} to {{ height: calc-size(auto, size * 2) }} }}
        , .{ page_sheet, from, from });
        defer testing.allocator.free(sheet);
        for ([_]Tape.Class{ .named("keyed"), .named("moved") }, heights, [_]i96{ 0, 300 }) |class, height, ms| {
            var given: ?Tape.Class = null;
            var window: TestWindow = try .init(testing.allocator, testing.io, Named, .{ .class = &given }, .{ .sheet = sheet });
            defer window.deinit();
            try window.frame();
            try testing.expectApproxEqAbs(50, sizeIn(&window, "height"), 0.02);
            given = class;
            window.invalidate();
            try window.frame();
            try stepTo(&window, ms);
            try testing.expectApproxEqAbs(height, sizeIn(&window, "height"), 0.02);
        }
    }
}

/// The element of `root`, with `class` beside its own.
const Named = struct {
    pub const Props = struct { class: *const ?Tape.Class };

    pub fn render(_: *Named, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const both: []const Tape.Class = &.{ .named("box"), props.class.* orelse undefined };
        const box = ui.open(.{ .id = .named("box"), .classes = both[0..if (props.class.* == null) 1 else 2] });
        defer ui.close(box);
        const words = ui.open(.{ .classes = classes(&.{"words"}) });
        defer ui.close(words);
        for (0..2) |_| ui.close(ui.open(.{ .classes = classes(&.{"word"}) }));
    }
};

/// An element in each kind of container, which `on` gives another size.
const Contexts = struct {
    pub const Props = struct { is_on: *const bool, extra: *const f32 };

    const names = .{ "block", "row", "column", "grid", "placed", "float" };

    pub fn render(_: *Contexts, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        inline for (names) |name| {
            const around = ui.open(.{ .classes = classes(&.{ "around", name }) });
            defer ui.close(around);
            const both: []const Tape.Class = &.{ .named("box"), .named("on") };
            const box = ui.open(.{ .id = .named(name), .classes = both[0..if (props.is_on.*) 2 else 1] });
            defer ui.close(box);
            const held = ui.open(.{ .classes = classes(&.{"words"}) });
            defer ui.close(held);
            for (0..2) |_| ui.close(ui.open(.{ .classes = classes(&.{"word"}) }));
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = props.extra.* } }));
        }
    }
};

const contexts_sheet =
    \\.page { display: block; width: 400px; height: 1200px; interpolate-size: allow-keywords }
    \\.around { height: 150px; position: relative }
    \\.block { display: block }
    \\.row { display: flex; flex-flow: row }
    \\.column { display: flex; flex-flow: column }
    \\.grid { display: grid; grid-template-columns: 300px; grid-template-rows: 120px }
    \\.placed { display: block }
    \\.placed > * { position: absolute; left: 0; top: 0 }
    \\.float { display: block }
    \\.float > * { float: left }
    \\.words { display: flex; flex-flow: wrap }
    \\.word { width: 40px; height: 50px }
    \\
;

test "a size goes to and from each keyword with no jump in every kind of container, and its frames run no body (css-values-5 §interpolate-size)" {
    for ([_][]const u8{ "width", "height" }) |property| for ([_][]const u8{ "auto", "min-content", "max-content", "fit-content" }) |keyword| for ([_]bool{ false, true }) |is_back| {
        errdefer std.debug.print("{s}: {s}, back: {}\n", .{ property, keyword, is_back });
        const sheet = try testing.allocator.print("{s}" ++
            \\.box {{ {s}: {s}; transition: {s} 1s linear }}
            \\.on {{ {s}: {s} }}
        , .{ contexts_sheet, property, if (is_back) keyword else "10px", property, property, if (is_back) "10px" else keyword });
        defer testing.allocator.free(sheet);
        var is_on = false;
        var extra: f32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Contexts, .{ .is_on = &is_on, .extra = &extra }, .{ .sheet = sheet });
        defer window.deinit();
        var sizes: [4][Contexts.names.len]f32 = undefined;
        try window.frame();
        inline for (Contexts.names, &sizes[0]) |name, *size| size.* = extentOf(&window, name, property);
        is_on = true;
        window.invalidate();
        for (sizes[1..], [_]i96{ 0, 500, 1000 }) |*row, ms| {
            try stepTo(&window, ms);
            if (ms != 0) try testing.expectEqual(0, window.core.stats.views_rendered);
            inline for (Contexts.names, row) |name, *size| size.* = extentOf(&window, name, property);
        }
        inline for (Contexts.names, 0..) |name, i| {
            errdefer std.debug.print("{s}: {d}, {d}, {d}, {d}\n", .{ name, sizes[0][i], sizes[1][i], sizes[2][i], sizes[3][i] });
            try testing.expectApproxEqAbs(sizes[0][i], sizes[1][i], 0.02);
            try testing.expectApproxEqAbs((sizes[0][i] + sizes[3][i]) / 2, sizes[2][i], 0.02);
        }
    };
}

fn extentOf(window: *const TestWindow, comptime name: []const u8, property: []const u8) f32 {
    const rect = examples.rect(window, .named(name));
    return if (std.mem.eql(u8, property, "width")) rect.w else rect.h;
}

test "a size on its way to auto follows content that grows, and goes back from where it is (css-transitions-1 §reversing, css-values-5 §interpolate-size)" {
    const sheet = contexts_sheet ++
        \\.box { display: block; height: 0; transition: height 1s linear }
        \\.on { height: auto }
        \\
    ;
    var is_on = false;
    var extra: f32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Contexts, .{ .is_on = &is_on, .extra = &extra }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try stepTo(&window, 0);
    try stepTo(&window, 500);
    try testing.expectApproxEqAbs(25, extentOf(&window, "block", "height"), 0.02);
    extra = 100;
    window.invalidate();
    try stepTo(&window, 500);
    try testing.expectApproxEqAbs(50, extentOf(&window, "block", "height"), 0.02);
    is_on = false;
    window.invalidate();
    try stepTo(&window, 500);
    try testing.expectApproxEqAbs(50, extentOf(&window, "block", "height"), 0.02);
    try stepTo(&window, 750);
    try testing.expectApproxEqAbs(25, extentOf(&window, "block", "height"), 0.02);
    try stepTo(&window, 1000);
    try testing.expectEqual(0, extentOf(&window, "block", "height"));
    try testing.expect(!window.hasFrameTimers());
}

test "a transition that names a size by an axis of the flow moves the width or the height that it is there (css-logical-1 §2)" {
    for ([_][]const u8{ "horizontal-tb", "vertical-rl" }) |mode| for ([_][]const u8{ "BLOCK-SIZE", "inline-size" }, 0..) |property, axis| {
        errdefer std.debug.print("{s} in {s}\n", .{ property, mode });
        const sheet = try testing.allocator.print("{s}" ++
            \\.box {{ display: block; writing-mode: {s}; width: 20px; height: 20px; transition: {s} 1s linear }}
            \\.on {{ width: 100px; height: 100px }}
            \\
        , .{ contexts_sheet, mode, property });
        defer testing.allocator.free(sheet);
        var is_on = false;
        var extra: f32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Contexts, .{ .is_on = &is_on, .extra = &extra }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        is_on = true;
        window.invalidate();
        try stepTo(&window, 0);
        try stepTo(&window, 500);
        const moves_width = (axis == 1) != std.mem.eql(u8, mode, "vertical-rl");
        try testing.expectApproxEqAbs(@as(f32, if (moves_width) 60 else 100), extentOf(&window, "block", "width"), 0.02);
        try testing.expectApproxEqAbs(@as(f32, if (moves_width) 100 else 60), extentOf(&window, "block", "height"), 0.02);
    };
}

test "calc-size() makes a part of what each keyword gives in every kind of container (css-sizing-4 §7)" {
    for ([_][]const u8{ "width", "height" }) |property| for ([_][]const u8{ "auto", "min-content", "max-content", "fit-content" }) |keyword| {
        var whole: [Contexts.names.len]f32 = undefined;
        try sizesIn(property, keyword, &whole);
        const is_width = std.mem.eql(u8, property, "width");
        for ([_][]const u8{ "5px", "10%" }) |added| {
            const value = try testing.allocator.print("calc-size({s}, size / 2 + {s})", .{ keyword, added });
            defer testing.allocator.free(value);
            var sizes: [Contexts.names.len]f32 = undefined;
            try sizesIn(property, value, &sizes);
            inline for (Contexts.names, whole, sizes) |name, all, size| {
                errdefer std.debug.print("{s}: {s} in {s}\n", .{ property, value, name });
                // A percentage is of the containing block, which is the area
                // of a grid's item.
                const basis: f32 = if (std.mem.eql(u8, name, "grid")) (if (is_width) 300 else 120) else if (is_width) 400 else 150;
                try testing.expectApproxEqAbs(all / 2 + if (added[1] == 'p') 5 else basis / 10, size, 0.02);
            }
        }
    };
}

/// The size of each element of `Contexts` whose `property` is `value`.
fn sizesIn(property: []const u8, value: []const u8, sizes: *[Contexts.names.len]f32) !void {
    const sheet = try testing.allocator.print("{s}.box {{ {s}: {s} }}", .{ contexts_sheet, property, value });
    defer testing.allocator.free(sheet);
    const is_on = false;
    const extra: f32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Contexts, .{ .is_on = &is_on, .extra = &extra }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    inline for (Contexts.names, sizes) |name, *size| size.* = extentOf(&window, name, property);
}

test "a limit takes calc-size() over a size of content, and auto between two insets fills them first (css-sizing-4 §7, css-position-3 §4.1)" {
    const Limit = struct { []const u8, []const u8, []const u8, f32 };
    for ([_]Limit{
        .{ "height: 0", "min-height", "calc-size(min-content, size / 2 + 10px)", 35 },
        .{ "height: 100px", "max-height", "calc-size(max-content, size / 2 + 10px)", 35 },
        .{ "width: 0", "min-width", "calc-size(min-content, size * 2)", 80 },
        .{ "width: 100px", "max-width", "calc-size(max-content, size / 2 + 10px)", 55 },
    }) |limit| {
        const rest, const property, const value, const expected = limit;
        const sheet = try testing.allocator.print("{s}.box {{ {s}; {s}: {s} }}", .{ contexts_sheet, rest, property, value });
        defer testing.allocator.free(sheet);
        const is_on = false;
        const extra: f32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Contexts, .{ .is_on = &is_on, .extra = &extra }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        inline for (Contexts.names) |name| {
            errdefer std.debug.print("{s}: {s} in {s}\n", .{ property, value, name });
            try testing.expectApproxEqAbs(expected, extentOf(&window, name, property[4..]), 0.02);
        }
    }
    var window = try examples.open(&root, page_sheet ++
        \\.page { position: relative }
        \\.box { position: absolute; inset: 10px 20px; width: calc-size(auto, size / 2); height: calc-size(auto, size - 25%) }
    );
    defer window.deinit();
    try testing.expectApproxEqAbs(180, sizeIn(&window, "width"), 0.02);
    try testing.expectApproxEqAbs(130, sizeIn(&window, "height"), 0.02);
}

test "a frame that moves sizes to and from keywords allocates nothing" {
    const sheet = contexts_sheet ++
        \\@keyframes grow { from { width: 10px; min-height: min-content } to { width: auto; min-height: 120px } }
        \\.box { height: 0; transition: height 1s linear; animation: grow 300ms linear infinite alternate }
        \\.on { height: fit-content }
        \\
    ;
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    const extra: f32 = 20;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Contexts, .{ .is_on = &is_on, .extra = &extra }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    for (1..9) |tenth| {
        const before = failing;
        try stepTo(&window, @as(i96, tenth) * 100);
        if (tenth < 3) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
