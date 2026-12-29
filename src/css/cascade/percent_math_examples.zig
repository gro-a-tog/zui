//! Every property that takes a length and a percentage takes a function of
//! both, such as `min(50%, 40px)` (css-values-4 §10.9). Each example draws a
//! page with the function, and beside it the page written with the argument
//! that the function comes to, on both sides of where that turns.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const image = @import("../../image.zig");
const Software = @import("../../software/Renderer.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;
const compiled_classes = @import("../classes.zig");
const Element = examples.Element;
const classes = examples.classes;

const narrow: geometry.Size = .{ .w = 120, .h = 90 };
const wide: geometry.Size = .{ .w = 480, .h = 260 };

/// A window of a page beside the picture of its last frame.
const Drawn = struct {
    window: TestWindow,
    software: Software,

    fn init(drawn: *Drawn, root: *const Element, sheet: []const u8, size: geometry.Size) !void {
        drawn.window = try .init(testing.allocator, testing.io, examples.Page, .{ .root = root }, .{ .sheet = sheet, .size = size, .background = .rgb(0xffffff) });
        errdefer drawn.window.deinit();
        drawn.software = try .init(testing.allocator, testing.io, .headless, drawn.window.core.scene.pixelSize());
        errdefer drawn.software.deinit();
        try drawn.draw();
    }

    fn deinit(drawn: *Drawn) void {
        drawn.software.deinit();
        drawn.window.deinit();
    }

    fn draw(drawn: *Drawn) !void {
        const core = &drawn.window.core;
        _ = try core.update(&drawn.window.text);
        try drawn.software.draw(&core.scene);
        core.scene.damage.clear();
        core.scene.uploads.clearRetainingCapacity();
        core.scene.upload_bytes.clearRetainingCapacity();
    }

    fn resize(drawn: *Drawn, size: geometry.Size) !void {
        try drawn.window.resize(size, 1);
        try drawn.software.resize(drawn.window.core.scene.pixelSize());
        try drawn.draw();
    }
};

/// A declaration of an element whose `*` stands for a value.
const Case = struct {
    []const u8,
    /// The function, and what it comes to in the narrow window and in the
    /// wide one.
    [3][]const u8,
};

/// Fails unless each of `cases`, put for `*` in `sheet`, draws `root` as the
/// argument does that its function comes to, in a window that starts narrow
/// and grows, with no element styled again, and also in one that is zoomed.
fn expectTurns(root: *const Element, sheet: []const u8, cases: []const Case) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for (cases) |case| for ([_][]const u8{ "1", "1.5" }) |zoom| {
        defer _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        errdefer std.debug.print("{s} with {s} at zoom {s}\n", .{ case[0], case[1][0], zoom });
        var sheets: [3][]const u8 = undefined;
        for (&sheets, case[1]) |*written, value| {
            const declaration = try std.mem.replaceOwned(u8, arena, case[0], "*", value);
            written.* = try std.mem.replaceOwned(u8, arena, sheet, "*", try std.mem.concat(arena, u8, &.{ declaration, "; zoom: ", zoom }));
        }
        var tested: Drawn = undefined;
        try tested.init(root, sheets[0], narrow);
        defer tested.deinit();
        // The rules leave `content` to what makes the boxes for it.
        for (tested.window.core.styles.?.rules.skipped) |skipped| try testing.expectEqual(.property, skipped.reason);
        try expectPicture(&tested, root, sheets[1], sheets[2], narrow);
        tested.window.core.styles.?.stats = .{};
        try tested.resize(wide);
        const stats = &tested.window.core.styles.?.stats;
        try testing.expectEqual(0, stats.elements + stats.rematched + stats.alone + stats.conditioned);
        try expectPicture(&tested, root, sheets[2], sheets[1], wide);
    };
}

/// Fails unless `tested` shows what `sheet` draws, and not what `other` does.
fn expectPicture(tested: *const Drawn, root: *const Element, sheet: []const u8, other: []const u8, size: geometry.Size) !void {
    errdefer std.debug.print("at {d} by {d}\n", .{ size.w, size.h });
    for ([_][]const u8{ sheet, other }, [_]bool{ true, false }) |expected_sheet, is_same| {
        var expected: Drawn = undefined;
        try expected.init(root, expected_sheet, size);
        defer expected.deinit();
        try testing.expectEqual(is_same, std.mem.eql(u8, expected.software.pixels(), tested.software.pixels()));
    }
}

/// An element of the classes `list` around `children`.
fn box(comptime list: []const []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .classes = classes(list) }, .children = children };
}

const items = [_]Element{ box(&.{ "item", "red" }, &.{}), box(&.{ "item", "blue" }, &.{}), box(&.{ "item", "red" }, &.{}), box(&.{ "item", "blue" }, &.{}) };
const page_sheet =
    \\.page { width: 100%; height: 100%; font-size: 10px }
    \\.red { background-color: #c00 }
    \\.blue { background-color: #00c }
    \\
;

test "the tracks of a grid" {
    const root = comptime box(&.{ "page", "grid" }, &items);
    try expectTurns(&root, page_sheet ++
        \\.grid { display: grid; width: 80%; grid-auto-rows: 8px; gap: 2px; * }
        \\.item { min-width: 5px }
    , &.{
        .{ "grid-template-columns: repeat(auto-fill, minmax(*, 1fr))", .{ "min(100%, 120px)", "100%", "120px" } },
        .{ "grid-template-columns: minmax(10px, *) 1fr", .{ "max(20%, 40px)", "40px", "20%" } },
        .{ "grid-template-columns: * auto", .{ "clamp(10px, 25%, 60px)", "25%", "60px" } },
        .{ "grid-template-columns: * auto", .{ "min(50%, 10em)", "50%", "100px" } },
        .{ "grid-template-columns: [a] * [b] auto", .{ "calc(2px + min(50%, 100px))", "calc(50% + 2px)", "102px" } },
        .{ "grid-template-columns: 20px; grid-auto-flow: column; grid-auto-columns: *", .{ "min(20%, 40px)", "20%", "40px" } },
        .{ "grid-template-columns: 20px; grid-auto-rows: *", .{ "min(20%, 30px)", "20%", "30px" } },
        .{ "grid-template-rows: * 10px; grid-template-columns: 1fr 1fr", .{ "min(20%, 30px)", "20%", "30px" } },
    });
}

test "the limit of a fit-content() track" {
    const root = comptime box(&.{ "page", "grid" }, &.{ box(&.{ "item", "red" }, &.{box(&.{"wide"}, &.{})}), box(&.{ "item", "blue" }, &.{}) });
    try expectTurns(&root, page_sheet ++
        \\.grid { display: grid; grid-auto-rows: 8px; * }
        \\.item { min-width: 0 }
        \\.wide { width: 300px }
    , &.{
        .{ "grid-template-columns: fit-content(*) 1fr", .{ "min(50%, 100px)", "50%", "100px" } },
        .{ "grid-template-columns: fit-content(*) 1fr", .{ "max(50%, 7em)", "70px", "50%" } },
    });
}

test "the limit of a fit-content() width" {
    // Two words of 30 pixels, which stand below each other in no more than 59.
    const inside = comptime box(&.{ "fit", "blue" }, &.{box(&.{"words"}, &.{ box(&.{ "word", "red" }, &.{}), box(&.{ "word", "red" }, &.{}), box(&.{ "word", "red" }, &.{}) })});
    const sheet = page_sheet ++
        \\.fit { display: block; padding: 2px; * }
        \\.words { display: flex; flex-flow: wrap }
        \\.word { width: 30px; height: 10px; box-sizing: border-box }
    ;
    const cases = [_]Case{
        .{ "width: fit-content(*)", .{ "min(30%, 7em)", "30%", "70px" } },
        .{ "width: fit-content(*)", .{ "clamp(10px, 60% - 40px, 65px)", "calc(60% - 40px)", "65px" } },
    };
    inline for (.{ "block", "row", "column", "grid", "placed" }) |parent| {
        errdefer std.debug.print("in {s}\n", .{parent});
        const root = comptime box(&.{ "page", parent }, &.{inside});
        try expectTurns(&root, sheet ++
            \\.block { display: block }
            \\.row { display: flex; flex-direction: row; align-items: flex-start }
            \\.column { display: flex; flex-direction: column; align-items: flex-start }
            \\.grid { display: grid; grid-template-columns: 100%; justify-items: start; align-items: start }
            \\.placed { position: relative }
            \\.placed > .fit { position: absolute; left: 0; top: 0 }
        , &cases);
    }
}

test "the gaps of a grid, a flex container and columns" {
    const root = comptime box(&.{ "page", "container" }, &items);
    try expectTurns(&root, page_sheet ++
        \\.container { width: 80%; height: 80%; align-items: start; * }
        \\.item { width: 10px; height: 8px }
    , &.{
        .{ "display: grid; grid-template-columns: auto auto; justify-content: start; column-gap: *", .{ "min(25%, 5em)", "25%", "50px" } },
        .{ "display: grid; grid-template-columns: auto auto; row-gap: *", .{ "max(10%, 10px)", "10px", "10%" } },
        .{ "display: grid; grid-template-columns: repeat(auto-fill, 10px); gap: *", .{ "min(15%, 25px)", "15%", "25px" } },
        .{ "display: flex; flex-direction: row; column-gap: *", .{ "min(10%, 2em)", "10%", "20px" } },
        .{ "display: flex; flex-direction: row; gap: *", .{ "clamp(3px, 10%, 20px)", "10%", "20px" } },
        .{ "display: flex; flex-direction: column; row-gap: *", .{ "min(15%, 20px)", "15%", "20px" } },
        .{ "display: flex; flex-flow: row wrap; align-content: start; gap: * 45%", .{ "min(20%, 25px)", "20%", "25px" } },
        .{ "display: flex; flex-flow: column wrap; align-content: start; gap: 45% *", .{ "min(20%, 25px)", "20%", "25px" } },
        .{ "display: flex; flex-direction: row-reverse; writing-mode: vertical-lr; gap: *", .{ "min(10%, 8px)", "10%", "8px" } },
        .{ "display: block; columns: 2; column-gap: *", .{ "min(20%, 30px)", "20%", "30px" } },
    });
}

test "a gap in a container of no definite height is what the function gives for a percentage of nothing" {
    const root = comptime box(&.{ "page", "outer" }, &.{box(&.{ "column", "blue" }, &.{ box(&.{ "item", "red" }, &.{}), box(&.{ "item", "red" }, &.{}) })});
    var drawn: [2]Drawn = undefined;
    inline for (&drawn, .{ "max(50%, 7px)", "7px" }) |*one, gap| {
        try one.init(&root, page_sheet ++
            \\.outer { display: block }
            \\.item { width: 10px; height: 8px }
            \\.column { display: flex; flex-direction: column; width: 50px; gap:
        ++ gap ++ "}", narrow);
    }
    defer for (&drawn) |*one| one.deinit();
    try testing.expectEqualSlices(u8, drawn[1].software.pixels(), drawn[0].software.pixels());
}

test "a class holds the function of a gap, and one over it takes it away" {
    const app = comptime compiled_classes.sheet(
        \\.row { flex-direction: row; column-gap: min(50%, 20px); row-gap: 3px }
        \\.over { display: flex; gap: 100% }
        \\.turned { flex-direction: column }
        \\.grid { display: grid; gap: min(50%, 20px) }
    );
    const calculations = app.class("row").box.lengths.?.?.calculations;
    try testing.expect(calculations.column_gap != null and calculations.row_gap == null);
    try testing.expectEqual(null, app.class("row").with(app.class("over")).box.lengths.?);
    const turned = comptime app.class("row").with(app.class("turned"));
    try testing.expect(turned.box.lengths.?.?.calculations.row_gap != null);
    try testing.expect(app.class("grid").box.grid.?.?.column_gap.mixed.calculation != null);
}

test "the radii, the center and the stops of a gradient" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{"shown"}, &.{})});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 80%; height: 80%; * }
    , &.{
        .{ "background-image: linear-gradient(90deg, #c00 *, #00c 0)", .{ "min(50%, 9em)", "50%", "90px" } },
        .{ "background-image: linear-gradient(to top left, #c00, #0c0 *, #00c)", .{ "max(20%, 40px)", "40px", "20%" } },
        .{ "background-image: linear-gradient(90deg, #c00, *, #00c)", .{ "clamp(10px, 70%, 120px)", "70%", "120px" } },
        .{ "background-image: linear-gradient(in lch, #c00 *, #00c)", .{ "min(50%, 60px)", "50%", "60px" } },
        .{ "background-image: repeating-linear-gradient(90deg, #c00 0 4px, #00c 0 *)", .{ "min(20%, 40px)", "20%", "40px" } },
        .{ "background-image: radial-gradient(* 20px, #c00, #00c)", .{ "min(50%, 80px)", "50%", "80px" } },
        .{ "background-image: radial-gradient(20px *, #c00, #00c)", .{ "min(50%, 50px)", "50%", "50px" } },
        .{ "background-image: radial-gradient(circle at * 30%, #c00, #00c 60px)", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "background-image: radial-gradient(closest-side at right * top 10px, #c00, #00c)", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "background-image: radial-gradient(circle closest-side at 50% *, #c00 10%, #00c)", .{ "min(40%, 45px)", "40%", "45px" } },
        .{ "background-image: conic-gradient(from 20deg at *, #c00, #00c)", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "background: linear-gradient(#c00 *, #00c) 0 0 / 7px 100%", .{ "min(50%, 60px)", "50%", "60px" } },
        .{ "background-image: image-set(linear-gradient(90deg, #c00 *, #00c 0) 1x)", .{ "min(50%, 90px)", "50%", "90px" } },
        .{ "background-image: cross-fade(linear-gradient(90deg, #c00 *, #00c 0) 50%, #0c0)", .{ "min(50%, 90px)", "50%", "90px" } },
        .{ "background-color: #c00; mask-image: linear-gradient(90deg, #000 *, #0000 0)", .{ "min(50%, 90px)", "50%", "90px" } },
        .{ "box-sizing: border-box; border: 6px solid #0000; border-image: linear-gradient(90deg, #c00 *, #00c 0) 6", .{ "min(50%, 90px)", "50%", "90px" } },
    });
}

test "a gradient that math functions place gives a float its shape" {
    const beside: Element = .{ .box = .{ .classes = classes(&.{ "page", "ground" }) }, .children = &.{box(&.{"float"}, &.{})}, .text = "beside" };
    try expectTurns(&beside, page_sheet ++
        \\.ground { display: block }
        \\.float { float: left; width: 50%; height: 40px; * }
    , &.{
        .{ "shape-outside: linear-gradient(90deg, #000 *, #0000 0)", .{ "min(50%, 50px)", "50%", "50px" } },
    });
}

test "the radii of a border's corners" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{ "shown", "red" }, &.{})});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 80%; height: 80%; * }
    , &.{
        .{ "border-radius: *", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "border-radius: * 10px / 5px 20%", .{ "min(40%, 5em)", "40%", "50px" } },
        .{ "border-radius: 10px 50% / *", .{ "clamp(5px, 40%, 50px)", "40%", "50px" } },
        .{ "border-top-left-radius: *", .{ "max(40%, 40px)", "40px", "40%" } },
        .{ "border-end-start-radius: 20px *", .{ "min(50%, 60px)", "50%", "60px" } },
        .{ "border-radius: *; corner-shape: bevel", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "corner-top: * bevel", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "box-sizing: border-box; border: 6px solid #0c0; border-radius: *", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "overflow: hidden; background: linear-gradient(#c00, #00c); border-radius: *", .{ "min(30%, 40px)", "30%", "40px" } },
    });
}

test "the lengths of a basic shape" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{ "shown", "red" }, &.{})});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 80%; height: 80%; * }
    , &.{
        .{ "clip-path: inset(* 10px)", .{ "min(20%, 2em)", "20%", "20px" } },
        .{ "clip-path: inset(5px * 0 0 round 10px)", .{ "max(20%, 40px)", "40px", "20%" } },
        .{ "clip-path: inset(0 round *)", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "clip-path: rect(5px * 90% 3px)", .{ "min(50%, 100px)", "50%", "100px" } },
        .{ "clip-path: xywh(* 5px 50% 50%)", .{ "min(20%, 40px)", "20%", "40px" } },
        .{ "clip-path: xywh(10px 5px * 50%)", .{ "min(50% - 50px, 60px)", "0px", "60px" } },
        .{ "clip-path: circle(*)", .{ "min(40%, 60px)", "40%", "60px" } },
        .{ "clip-path: circle(30px at right * top 40%) padding-box", .{ "min(40%, 60px)", "40%", "60px" } },
        .{ "clip-path: ellipse(* 20px)", .{ "min(40%, 60px)", "40%", "60px" } },
        .{ "clip-path: polygon(round 4px, 0 0, * 10%, 50% 90%)", .{ "min(90%, 120px)", "90%", "120px" } },
        .{ "clip-path: shape(from * 5px, line to 90% 20%, line to 40% 90%, close)", .{ "min(20%, 40px)", "20%", "40px" } },
        .{ "clip-path: shape(from 10px 10px, hline by *, vline to 80%, close)", .{ "min(50%, 100px)", "50%", "100px" } },
        .{ "clip-path: shape(from 10% 10%, curve by * 40% with 10px 30%, smooth to 20% 90%, close)", .{ "min(60%, 90px)", "60%", "90px" } },
        .{ "clip-path: shape(from 10% 50%, arc to 40% 50% of *, close)", .{ "min(45%, 60px)", "45%", "60px" } },
        .{ "border: 6px solid #0c0; border-shape: circle(*) inset(20%)", .{ "min(40%, 60px)", "40%", "60px" } },
        .{ "width: 20px; height: 10px; offset-distance: 30%; offset-path: inset(*)", .{ "min(20%, 30px)", "20%", "30px" } },
        .{ "width: 20px; height: 10px; offset-distance: 30%; offset-position: 50% 40%; offset-path: circle(*)", .{ "min(20%, 30px)", "20%", "30px" } },
        .{ "width: 20px; height: 10px; offset-distance: 60%; offset-path: shape(from * 10px, line to 90% 90%)", .{ "min(20%, 30px)", "20%", "30px" } },
    });
}

test "a shape that math functions measure gives a float its shape, and a picture its view" {
    const beside: Element = .{ .box = .{ .classes = classes(&.{ "page", "ground" }) }, .children = &.{box(&.{"float"}, &.{})}, .text = "beside" };
    try expectTurns(&beside, page_sheet ++
        \\.ground { display: block }
        \\.float { float: left; width: 50%; height: 40px; * }
    , &.{
        .{ "shape-outside: inset(0 * 0 0)", .{ "min(40%, 60px)", "40%", "60px" } },
        .{ "shape-outside: polygon(0 0, * 0, * 100%, 0 100%) border-box", .{ "min(50%, 5em)", "50%", "50px" } },
        .{ "shape-outside: inset(0 50% 0 0); shape-margin: *", .{ "min(10%, 2em)", "10%", "20px" } },
    });

    const app = comptime compiled_classes.sheet(".part { object-view-box: inset(0 min(50%, 20px) 0 0) }");
    const view = app.classes[0].longhands.object_view_box.?.?;
    try testing.expectEqual(geometry.Rect{ .w = 15, .h = 10 }, view.viewOf(.{ .w = 30, .h = 10 }));
    try testing.expectEqual(geometry.Rect{ .w = 80, .h = 10 }, view.viewOf(.{ .w = 100, .h = 10 }));
}

test "the widths of a border image, and those of a mask's border" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{ "shown", "red" }, &.{})});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 80%; height: 80%; * }
    , &.{
        .{ "border: 4px solid; border-image: linear-gradient(45deg, #c00, #00c) 10 / *", .{ "min(20%, 20px)", "20%", "20px" } },
        .{ "border: 4px solid; border-image: linear-gradient(45deg, #c00, #00c) 10; border-image-width: 5px * auto 2", .{ "max(10%, 2em)", "20px", "10%" } },
        .{ "mask-border: linear-gradient(45deg, #000, transparent) 10 / *", .{ "min(20%, 20px)", "20%", "20px" } },
    });
}

test "the insets of the lines in gaps" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{"lines"}, &.{ box(&.{"cell"}, &.{}), box(&.{"cell"}, &.{}), box(&.{"cell"}, &.{}), box(&.{"cell"}, &.{}) })});
    // A share of the inset is of the gap, which grows with the window.
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.lines { display: grid; width: 80%; height: 80%; grid-template: 1fr 1fr / 1fr 1fr; gap: 20%; rule: 6px solid #c00; rule-break: intersection; * }
    , &.{
        .{ "rule-inset-junction: *", .{ "min(40%, 1em)", "40%", "10px" } },
        .{ "column-rule-inset-junction: * 2px; row-rule-inset-cap: 3px max(100%, 5px)", .{ "max(-50%, -8px)", "-50%", "-8px" } },
    });
}

test "a translation, and the point that a transform and a perspective turn about" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{ "shown", "red" }, &.{})});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 80%; height: 80%; * }
    , &.{
        .{ "translate: *", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "translate: 10px *", .{ "max(20%, 2em)", "20px", "20%" } },
        .{ "transform: translateX(*)", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "transform: scale(0.5) translate(10px, *) rotate(10deg)", .{ "min(50%, 40px)", "50%", "40px" } },
        .{ "transform: translate3d(*, calc(10px + *), 0) translateY(*)", .{ "min(10%, 1em)", "10%", "10px" } },
        .{ "rotate: 20deg; transform-origin: *", .{ "min(50%, 60px)", "50%", "60px" } },
        .{ "scale: 0.5; transform-origin: * bottom 5px", .{ "min(30%, 40px)", "30%", "40px" } },
        .{ "scale: 0.5; padding: 10px; transform-box: content-box; transform-origin: * 5px", .{ "min(30%, 3em)", "30%", "30px" } },
    });
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block; perspective: 100px; * }
        \\.shown { width: 80%; height: 80%; transform: translateZ(-50px) }
    , &.{
        .{ "perspective-origin: *", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "perspective-origin: left 10px bottom *", .{ "min(30%, 40px)", "30%", "40px" } },
    });
}

test "the path that an element follows, and where it starts and is held" {
    const root = comptime box(&.{ "page", "ground" }, &.{box(&.{ "shown", "red" }, &.{})});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 20%; height: 10px; * }
    , &.{
        .{ "offset-path: border-box; offset-distance: *", .{ "min(10%, 5em)", "10%", "50px" } },
        .{ "offset: ray(90deg sides at 5px 20px) * 0deg", .{ "max(20%, 40px)", "40px", "20%" } },
        .{ "offset-path: ray(90deg); offset-position: * 20px", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "offset: right * bottom 20px ray(90deg)", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "offset-path: ray(90deg at * 10px)", .{ "min(30%, 60px)", "30%", "60px" } },
        .{ "offset-path: circle(20px); offset-position: 40px *", .{ "min(50%, 6em)", "50%", "60px" } },
        .{ "offset: border-box 30px / * 0", .{ "min(50%, 20px)", "50%", "20px" } },
        .{ "offset-path: border-box; offset-distance: 30px; offset-anchor: * top", .{ "min(50%, 2em)", "50%", "20px" } },
    });
}

test "the place of a picture in its box" {
    const colors = [_]geometry.Color{ .rgb(0xcc0000), .rgb(0x0000cc), .rgb(0x00cc00), .rgb(0x222222) };
    var texels: [10 * 10][4]u8 = undefined;
    for (&texels, 0..) |*texel, i| {
        const color = colors[(i / 50) * 2 + (i % 10) / 5];
        texel.* = .{ color.r, color.g, color.b, 255 };
    }
    const bytes = try image.encodePng(testing.allocator, 10, 10, std.mem.sliceAsBytes(&texels));
    defer testing.allocator.free(bytes);
    const root: Element = .{ .box = .{ .classes = classes(&.{ "page", "ground" }) }, .children = &.{.{ .box = .{ .classes = classes(&.{"shown"}) }, .picture = bytes }} };
    const cases = [_]Case{
        .{ "object-position: * 0", .{ "min(30%, 6em)", "30%", "60px" } },
        .{ "object-position: right * bottom 5px", .{ "max(10%, 2em)", "20px", "10%" } },
        .{ "object-view-box: inset(0 50% 0 0); object-position: 10px *", .{ "min(50%, 50px)", "50%", "50px" } },
    };
    const sheet = page_sheet ++
        \\.ground { display: block }
        \\.shown { display: block; width: 80%; height: 80%; object-fit: none; * }
    ;
    try expectTurns(&root, sheet, &cases);
    // An image that stands in for what an element holds is placed the same.
    const encoded = try testing.allocator.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len));
    defer testing.allocator.free(encoded);
    const replacing = try std.mem.concat(testing.allocator, u8, &.{ sheet, ".shown { content: url(data:image/png;base64,", std.base64.standard.Encoder.encode(encoded, bytes), ") }" });
    defer testing.allocator.free(replacing);
    try expectTurns(&comptime box(&.{ "page", "ground" }, &.{box(&.{"shown"}, &.{})}), replacing, cases[0..2]);
}

test "the indent of a paragraph" {
    const root = comptime box(&.{ "page", "ground" }, &.{Element{ .box = .{ .classes = classes(&.{"text"}) }, .text = "ab cd ef gh ij kl mn op qr st uv\nab cd", .is_paragraph = true }});
    try expectTurns(&root, page_sheet ++
        \\.ground { display: block }
        \\.text { width: 80%; white-space: pre-line; * }
    , &.{
        .{ "text-indent: *", .{ "min(20%, 4em)", "20%", "40px" } },
        .{ "text-indent: * each-line", .{ "max(10%, 1.5em)", "15px", "10%" } },
    });
}

test "the spacing and the lines of texts, each of its own font size" {
    const Text = struct {
        fn of(comptime name: []const u8) Element {
            return .{ .box = .{ .classes = classes(&.{ "text", name }) }, .text = "ab cd ef" };
        }
    };
    const root = comptime box(&.{ "page", "ground" }, &.{ Text.of("small"), Text.of("large") });
    // The value, and what it comes to at a font size of 10 and of 30 pixels.
    for ([_]Case{
        .{ "letter-spacing: *", .{ "min(50%, 7px)", "5px", "7px" } },
        .{ "letter-spacing: *", .{ "round(up, 20%, 5px)", "5px", "10px" } },
        .{ "word-spacing: *", .{ "max(50%, 9px)", "9px", "15px" } },
        .{ "text-decoration: underline solid #c00 *", .{ "min(50%, 7px)", "5px", "7px" } },
        .{ "text-decoration: line-through; text-decoration-thickness: *", .{ "max(20%, 3px)", "3px", "6px" } },
        .{ "text-decoration: underline; text-underline-offset: *", .{ "clamp(4px, 30%, 8px)", "4px", "8px" } },
        .{ "text-decoration: underline; text-decoration-inset: * 2px", .{ "min(25%, 30px)", "25%", "30px" } },
        .{ "text-decoration: underline; box-decoration-break: clone; text-decoration-inset: 1px *", .{ "min(25%, 30px)", "25%", "30px" } },
    }) |case| for ([_][]const u8{ "1", "1.5" }) |zoom| {
        errdefer std.debug.print("{s} with {s} at zoom {s}\n", .{ case[0], case[1][0], zoom });
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var declared: [3][]const u8 = undefined;
        for (&declared, case[1]) |*written, value| written.* = try std.mem.replaceOwned(u8, arena, case[0], "*", value);
        const start = try std.mem.concat(arena, u8, &.{ page_sheet, ".page { zoom: ", zoom, " } .ground { display: block } .small { font-size: 10px } .large { font-size: 30px }" });
        var tested: Drawn = undefined;
        try tested.init(&root, try std.mem.concat(arena, u8, &.{ start, ".text {", declared[0], "}" }), wide);
        defer tested.deinit();
        try testing.expectEqual(0, tested.window.core.styles.?.rules.skipped.len);
        const small, const large = declared[1..3].*;
        try expectPicture(
            &tested,
            &root,
            try std.mem.concat(arena, u8, &.{ start, ".small {", small, "} .large {", large, "}" }),
            try std.mem.concat(arena, u8, &.{ start, ".small {", large, "} .large {", small, "}" }),
            wide,
        );
    };
}

test "the functions of a text outlast the restyle that scaled them or read their em" {
    const spaced = "letter-spacing: min(5%, *); word-spacing: min(50%, *); text-indent: min(10%, *); text-decoration: underline min(20%, *); text-underline-offset: min(30%, *); text-decoration-inset: min(5%, *) } ";
    const sheet = comptime replaced(".zoomed { zoom: 2; " ++ spaced, "2px") ++ replaced(".font { font-size: 20px; " ++ spaced, "0.1em");
    const root: Element = .{ .children = &.{ box(&.{"zoomed"}, &.{}), box(&.{"font"}, &.{}) } };
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    const resolver = &window.core.styles.?.resolver;
    try testing.expectEqual(.{ 6, 6 }, .{ resolver.zoomed.values.items.len, resolver.kept.items.len });
}

test "a group of images outlasts the values that the cascade forgets" {
    const root = comptime box(&.{ "page", "ground" }, &.{ box(&.{ "shown", "red", "framed" }, &.{}), box(&.{ "shown", "red", "masked" }, &.{}), box(&.{ "shown", "red", "round" }, &.{}) });
    var drawn: Drawn = undefined;
    try drawn.init(&root, page_sheet ++
        \\.ground { display: block }
        \\.shown { width: 80%; height: 30% }
        \\.framed { border: 4px solid; border-image: linear-gradient(45deg, #c00, #00c) 10 / min(20%, 2em) }
        \\.masked { mask-border: linear-gradient(45deg, #000, transparent) 10 / min(20%, 2em) }
        \\.round { border-shape: circle(min(40%, 3em)) }
    , narrow);
    defer drawn.deinit();
    const before = try testing.allocator.dupe(u8, drawn.software.pixels());
    defer testing.allocator.free(before);
    drawn.window.core.styles.?.resolver.kept_limit = 0;
    drawn.window.invalidate();
    try drawn.draw();
    try drawn.resize(wide);
    try drawn.resize(narrow);
    try testing.expectEqualSlices(u8, before, drawn.software.pixels());
}

/// `sheet` with `length` in place of each `*`.
fn replaced(comptime sheet: []const u8, comptime length: []const u8) []const u8 {
    var parts = std.mem.splitScalar(u8, sheet, '*');
    var whole: []const u8 = parts.first();
    while (parts.next()) |part| whole = whole ++ length ++ part;
    return whole;
}

test "a container that snaps rests as far from its edge as a function of its scroll padding gives, in a window that grows" {
    const root = comptime box(&.{"row"}, &.{ box(&.{"space"}, &.{}), box(&.{"part"}, &.{}), box(&.{"space"}, &.{}) });
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .size = narrow, .sheet =
        \\.row { display: flex; flex-direction: row; width: 100%; height: 40px; overflow: auto; scrollbar-width: none; scroll-snap-type: x mandatory; scroll-padding: 0 min(20%, 30px) }
        \\.space { flex: none; width: 500px } .part { flex: none; width: 50px; scroll-snap-align: start }
    });
    defer window.deinit();
    for ([_]geometry.Size{ narrow, wide, narrow }, [_]f32{ 24, 30, 24 }) |size, padding| {
        try window.resize(size, 1);
        for (0..2) |_| try window.frame();
        try testing.expectEqual(500 - padding, window.core.views.items(.tape)[0].clips.items[0].offset.x);
    }
}

test "a letter spacing that a function gives inherits as the function" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{.{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "b" }} };
    var window = try examples.open(&root, ".outer { font-size: 10px; letter-spacing: min(50%, 0.7em); text-indent: min(5%, 3px) } .inner { font-size: 30px; word-spacing: max(10%, 2px) }");
    defer window.deinit();
    const spacing = window.core.groups.spacingOf(examples.inherited(&window, .named("inner")).spacing);
    try testing.expectEqual(7, spacing.letterSpacing().resolve(30));
    try testing.expectEqual(5, spacing.letterSpacing().resolve(10));
    try testing.expectEqual(3, spacing.word_spacing.resolve(30));
    try testing.expectEqual(3, spacing.text_indent.of(100, true, false));
    try testing.expectEqual(1, spacing.text_indent.of(20, true, false));
}

test "a hover that alone gives a size or a padding a function lays it out, and takes it away again" {
    for ([_][3][]const u8{
        .{ "width: 300px", "width: calc(100% - 20px)", "width: 380px" },
        .{ "width: 300px", "width: min(50%, 60px)", "width: 60px" },
        .{ "width: min(50%, 60px)", "width: max(50%, 60px)", "width: 200px" },
        .{ "height: 30px", "height: min(50%, 3em)", "height: 42px" },
        .{ "width: 30px", "width: max-content", "width: max-content; min-width: 0" },
        .{ "padding: 3px", "padding: min(5%, 11px)", "padding: 11px" },
        .{ "padding-left: 3px", "padding-left: calc(5% + 1px)", "padding-left: 21px" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[1]});
        var rects: [2][3]geometry.Rect = undefined;
        for (&rects, case[1..3]) |*shown, value| {
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer, ".card {{ width: 400px; height: 200px }} .inner {{ {s} }} .card:hover .inner {{ {s} }}", .{ case[0], value }));
            defer dial.window.deinit();
            for (shown, [_]f32{ 5, -5, 5 }) |*rect, x| {
                try dial.window.dispatch(.{ .pointer_move = .{ .x = x, .y = 5 } });
                try dial.window.frame();
                rect.* = examples.rect(&dial.window, .named("inner"));
            }
        }
        try testing.expectEqual(rects[1], rects[0]);
        try testing.expect(!std.meta.eql(rects[0][0], rects[0][1]));
    }
}

test "every property that holds a length and a percentage takes a function of the two, and one that also holds an em" {
    const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("tested"), .classes = classes(&.{"tested"}) } }} };
    const start = ".tested { font: 10px/20px serif; position: relative }";
    const outline = "clamp(9px, *, 100% - 9px)";
    for ([_][2][]const u8{
        .{ "width", "*" },
        .{ "width", "fit-content(*)" },
        .{ "min-width", "*" },
        .{ "max-width", "*" },
        .{ "height", "*" },
        .{ "min-height", "*" },
        .{ "max-height", "*" },
        .{ "flex", "1 1 *" },
        .{ "margin-left", "*" },
        .{ "padding-left", "*" },
        .{ "left", "*" },
        .{ "row-gap", "*" },
        .{ "column-gap", "*" },
        .{ "grid-template-columns", "* 1fr" },
        .{ "grid-template-columns", "minmax(*, 1fr)" },
        .{ "grid-template-columns", "repeat(auto-fill, minmax(*, 1fr))" },
        .{ "grid-template-rows", "fit-content(*)" },
        .{ "grid-auto-rows", "*" },
        .{ "grid-auto-columns", "*" },
        .{ "background-image", "linear-gradient(red *, blue)" },
        .{ "background-image", "radial-gradient(circle at * 0, red, blue)" },
        .{ "background-image", "radial-gradient(* 20px, red, blue)" },
        .{ "background-image", "conic-gradient(from 0deg at * 0, red, blue)" },
        .{ "background-position", "* 0" },
        .{ "background-size", "* auto" },
        .{ "mask-image", "linear-gradient(red *, transparent)" },
        .{ "mask-position", "* 0" },
        .{ "mask-size", "* auto" },
        .{ "border-radius", "*" },
        .{ "border-top-left-radius", "* 5px" },
        .{ "border-image-width", "*" },
        .{ "mask-border-width", "*" },
        .{ "border-shape", "polygon(0 0, " ++ outline ++ " 0, 0 100%) border-box" },
        .{ "border-shape", "shape(from 0 0, hline to " ++ outline ++ ", vline to 100%, close) border-box" },
        .{ "clip-path", "inset(*)" },
        .{ "clip-path", "inset(0 round *)" },
        .{ "clip-path", "circle(*)" },
        .{ "clip-path", "ellipse(* 30% at * 0)" },
        .{ "clip-path", "polygon(0 0, " ++ outline ++ " 0, 0 100%)" },
        .{ "clip-path", "shape(from 0 0, hline by *, vline to 100%, close)" },
        .{ "clip-path", "rect(* auto auto 0)" },
        .{ "clip-path", "xywh(* 0 50% 50%)" },
        .{ "shape-outside", "circle(*)" },
        .{ "shape-margin", "*" },
        .{ "object-position", "* 0" },
        .{ "object-view-box", "inset(*)" },
        .{ "translate", "* 0" },
        .{ "transform", "translateX(*)" },
        .{ "transform-origin", "* 0" },
        .{ "perspective-origin", "* 0" },
        .{ "offset-path", "circle(*)" },
        .{ "offset-distance", "*" },
        .{ "offset-position", "* 0" },
        .{ "offset-anchor", "* 0" },
        .{ "font-size", "*" },
        .{ "line-height", "*" },
        .{ "letter-spacing", "*" },
        .{ "word-spacing", "*" },
        .{ "text-indent", "*" },
        .{ "text-decoration-thickness", "*" },
        .{ "text-decoration-inset", "*" },
        .{ "text-underline-offset", "*" },
        .{ "vertical-align", "*" },
        .{ "rule-inset", "*" },
        .{ "scroll-padding", "*" },
        .{ "margin", "* 5px" },
        .{ "padding", "0 *" },
        .{ "inset", "auto *" },
        .{ "gap", "* 5px" },
        .{ "grid-template", "* / minmax(*, 1fr)" },
        .{ "background", "linear-gradient(red *, blue) * 0 / * 5px no-repeat" },
        .{ "mask", "linear-gradient(red *, transparent) * 0 / * 5px no-repeat" },
        .{ "border-image", "linear-gradient(red *, blue) 10 / *" },
        .{ "offset", "* 0 circle(*) * 0deg / * 0" },
        .{ "font", "*/* serif" },
        .{ "text-decoration", "underline *" },
    }) |case| for ([_][]const u8{ "min(50%, 27px)", "max(50%, 2em)", "clamp(1px, 50%, 2em)", "round(50%, 0.3em)" }) |function| {
        const name, const value = case;
        errdefer std.debug.print("{s}: {s} with {s}\n", .{ name, value, function });
        var buffer: [512]u8 = undefined;
        var written: std.Io.Writer = .fixed(&buffer);
        try written.print("{s} .tested {{ {s}: ", .{ start, name });
        var parts = std.mem.splitScalar(u8, value, '*');
        try written.writeAll(parts.first());
        while (parts.next()) |part| try written.print("{s}{s}", .{ function, part });
        try written.writeAll(" }");
        var window = try examples.open(&root, written.buffered());
        defer window.deinit();
        try testing.expectEqual(0, window.core.styles.?.rules.skipped.len);
        const memo = &window.core.styles.?.resolver.memo;
        if (std.mem.find(u8, function, "em") != null) try testing.expect(memo.count() != 0);
        var outcomes = memo.valueIterator();
        while (outcomes.next()) |outcome| try testing.expect(outcome.* == .value);
    };
}
