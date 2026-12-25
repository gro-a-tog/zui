//! What a box does with what overflows it (css-overflow-3 and
//! css-overflow-4), as tests of what a user of zui sees. Each declares
//! elements in a window on the testing backend, styles it with a sheet read
//! at run time as `examples.zig` does, and reads back where its clips cut
//! and how far they scroll.

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const geometry = @import("../../geometry.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element named `name` with the class of that name, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

fn tapeOf(window: *const TestWindow) *const Tape {
    return &window.core.views.items(.tape)[Core.root];
}

/// The clip of the element named `name`.
fn clipOf(window: *const TestWindow, comptime name: []const u8) *const Tape.Clip {
    const tape = tapeOf(window);
    return &tape.clips.items[tape.clipOf(examples.find(window, .named(name))).?];
}

/// How far inside its element's border edge each side of the clip of the
/// element named `name` cuts.
fn insetsOf(window: *const TestWindow, comptime name: []const u8) geometry.Edges {
    const outer = examples.rect(window, .named(name));
    const inner = clipOf(window, name).rect;
    return .{
        .top = inner.y - outer.y,
        .right = outer.x + outer.w - inner.x - inner.w,
        .bottom = outer.y + outer.h - inner.y - inner.h,
        .left = inner.x - outer.x,
    };
}

test "`overflow-clip-margin` moves the edge that a clip cuts at, and of a scroll container none (css-overflow-4 §overflow-clip-margin)" {
    const names = [_][]const u8{ "plain", "past", "border", "content", "inside", "contained", "hidden" };
    const root = box("root", &.{ box("plain", &.{}), box("past", &.{}), box("border", &.{}), box("content", &.{}), box("inside", &.{}), box("contained", &.{}), box("hidden", &.{}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; box-sizing: border-box; width: 60px; height: 60px; padding: 3px; border: 5px solid black; border-radius: 12px; overflow: clip }
        \\.past { overflow-clip-margin: 10px }
        \\.border { overflow-clip-margin: border-box }
        \\.content { overflow-clip-margin: 1px content-box }
        \\.inside { overflow-clip-margin: -4px }
        \\.contained { overflow: visible; contain: paint; overflow-clip-margin: 2px }
        \\.hidden { overflow: hidden; overflow-clip-margin: 10px }
    );
    defer window.deinit();
    // How far each clip cuts inside the border edge, and how far along the
    // top its curve reaches.
    const insets = [_]f32{ 5, -5, 0, 7, 9, 3, 5 };
    const curves = [_]f32{ 7, 17, 12, 5, 3, 9, 7 };
    inline for (names, insets, curves) |name, inset, reach| {
        try testing.expectEqual(geometry.Edges.all(inset), insetsOf(&window, name));
        const clip = clipOf(&window, name);
        try testing.expect(clip.is_round);
        try testing.expect(clip.isInCurve(tapeOf(&window), .{ .x = clip.rect.x + reach + 0.5, .y = clip.rect.y + 0.01 }));
        try testing.expect(!clip.isInCurve(tapeOf(&window), .{ .x = clip.rect.x + (reach / 2), .y = clip.rect.y + 0.01 }));
    }
}

test "each side of `overflow-clip-margin` has its own edge, an inline one follows the direction, and a child may inherit it" {
    const root = box("root", &.{ box("sides", &.{}), box("axes", &.{}), box("rtl", &.{}), box("giver", &.{box("taker", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > *, .taker { display: block; width: 60px; height: 60px; overflow: clip }
        \\.sides { overflow-clip-margin: 1px; overflow-clip-margin-top: 2px; overflow-clip-margin-inline-end: 3px }
        \\.axes { overflow-clip-margin-block: 4px; overflow-clip-margin-inline: -5px }
        \\.rtl { direction: rtl; overflow-clip-margin-inline-start: 6px; overflow-clip-margin-block-end: 7px }
        \\.root > .giver { overflow: visible; overflow-clip-margin: 8px }
        \\.taker { overflow-clip-margin: inherit }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Edges{ .top = -2, .right = -3, .bottom = -1, .left = -1 }, insetsOf(&window, "sides"));
    try testing.expectEqual(geometry.Edges{ .top = -4, .right = 5, .bottom = -4, .left = 5 }, insetsOf(&window, "axes"));
    try testing.expectEqual(geometry.Edges{ .top = 0, .right = -6, .bottom = -7, .left = 0 }, insetsOf(&window, "rtl"));
    try testing.expectEqual(null, tapeOf(&window).clipOf(examples.find(&window, .named("giver"))));
    try testing.expectEqual(geometry.Edges.all(-8), insetsOf(&window, "taker"));
}

test "a table and its rows scroll nowhere, and a table clips where its rows do not (css-tables-3 §global-style-overrides)" {
    const table = struct {
        fn of(comptime name: []const u8, comptime rows: []const u8) Element {
            return box(name, &.{box(rows, &.{.{ .box = .{ .classes = examples.classes(&.{"cell"}) } }})});
        }
    }.of;
    const root = box("root", &.{ table("auto", "plain"), table("scroll", "row"), table("hidden", "last") });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: table }
        \\.root > * > * { display: table-row }
        \\.cell { display: table-cell; width: 10px; height: 10px }
        \\.auto { overflow: auto }
        \\.scroll, .row { overflow: scroll }
        \\.hidden, .last { overflow: hidden }
    );
    defer window.deinit();
    inline for (.{ "auto", "scroll", "row", "last" }) |name| {
        try testing.expectEqual(null, tapeOf(&window).clipOf(examples.find(&window, .named(name))));
    }
    try testing.expectEqual(geometry.Edges{}, insetsOf(&window, "hidden"));
}

test "`overflow: clip` on one axis leaves the other whole, with no corners, and paint containment closes it (css-overflow-3 §overflow-control)" {
    const root = box("root", &.{ box("across", &.{}), box("down", &.{}), box("contained", &.{}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 60px; height: 60px; border-radius: 12px }
        \\.across { overflow-x: clip }
        \\.down { overflow-y: clip; overflow-clip-margin: 2px }
        \\.contained { overflow-x: clip; contain: paint }
    );
    defer window.deinit();
    const across = clipOf(&window, "across");
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = across.rect.y, .w = 60, .h = across.rect.h }, across.rect);
    try testing.expect(across.rect.y < -1e6 and across.rect.y + across.rect.h > 1e6);
    const down = clipOf(&window, "down");
    try testing.expectEqual(geometry.Rect{ .x = down.rect.x, .y = 58, .w = down.rect.w, .h = 64 }, down.rect);
    try testing.expect(down.rect.x < -1e6 and down.rect.x + down.rect.w > 1e6);
    try testing.expect(!across.is_round and !down.is_round);
    try testing.expectEqual(geometry.Edges{}, insetsOf(&window, "contained"));
    try testing.expect(clipOf(&window, "contained").is_round);
}

test "a scroll container scrolls to what a clip inside it leaves past its box, and no farther (css-overflow-3 §scrollable)" {
    const inside = comptime box("content", &.{});
    const root = box("root", &.{
        box("cut", &.{box("clip", &.{inside})}),
        box("moved", &.{box("clip-margin", &.{inside})}),
        box("open", &.{box("clip-down", &.{inside})}),
    });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 100px; height: 100px; overflow: auto }
        \\.clip, .clip-margin, .clip-down { display: block; width: 80px; height: 80px }
        \\.clip { overflow: clip }
        \\.clip-margin { overflow: clip; overflow-clip-margin: 40px }
        \\.clip-down { overflow-y: clip }
        \\.content { display: block; width: 300px; height: 300px }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Size{ .w = 100, .h = 100 }, clipOf(&window, "cut").content);
    try testing.expectEqual(geometry.Size{ .w = 120, .h = 120 }, clipOf(&window, "moved").content);
    try testing.expectEqual(geometry.Size{ .w = 300, .h = 100 }, clipOf(&window, "open").content);
}

test "a vertical scroll container scrolls to what stands past a box inside it (css-overflow-3 §scrollable)" {
    const inside = comptime box("content", &.{});
    const root = box("root", &.{
        box("past", &.{box("short", &.{inside})}),
        box("cut", &.{box("clip", &.{inside})}),
        box("held", &.{box("contained", &.{inside})}),
        box("wide", &.{box("short", &.{inside})}),
        box("above", &.{ box("short", &.{inside}), box("tall", &.{}) }),
    });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 100px; height: 100px; padding-bottom: 7px; overflow-x: hidden; overflow-y: auto }
        \\.root > .wide { overflow-x: auto; overflow-y: hidden }
        \\.short, .clip, .contained { display: block; height: 50% }
        \\.clip { overflow: hidden }
        \\.contained { contain: layout }
        \\.content { display: block; width: 150px; height: 300px }
        \\.tall { display: block; height: 400px }
    );
    defer window.deinit();
    inline for ([_]struct { []const u8, geometry.Size }{
        .{ "past", .{ .w = 150, .h = 300 } },
        .{ "cut", .{ .w = 100, .h = 100 } },
        .{ "held", .{ .w = 100, .h = 100 } },
        .{ "wide", .{ .w = 150, .h = 300 } },
        // The padding after the last box counts, and none after what stands
        // past one.
        .{ "above", .{ .w = 150, .h = 454 } },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        try testing.expectEqual(case[1], clipOf(&window, case[0]).content);
    }
}

test "the text of a paragraph makes a scroll container as wide as its lines and as high (css-overflow-3 §scrollable)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            inline for (.{ "fits", "across", "down" }) |name| {
                const outer = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{name}) });
                defer ui.close(outer);
                const p = ui.openParagraph(.{ .classes = examples.classes(&.{"p"}) }, .{});
                defer ui.closeParagraph(p);
                ui.write("aa bb cc dd", .{});
            }
        }
    };
    // The area of a glyph is taller than the lines, which are 10 high.
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet =
        \\.fits, .across, .down { display: block; width: 50px; font-size: 10px; line-height: 10px; overflow: auto }
        \\.p { display: block }
        \\.across .p { white-space: nowrap }
        \\.down { width: 10px; height: 20px }
        \\.down .p { height: 10px }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(geometry.Size{ .w = 50, .h = 20 }, clipOf(&window, "fits").content);
    try testing.expectEqual(geometry.Size{ .w = 55, .h = 10 }, clipOf(&window, "across").content);
    try testing.expectEqual(geometry.Size{ .w = 10, .h = 40 }, clipOf(&window, "down").content);
}

test "a sharp corner that a clip margin moves out stays one, and a circle stays a circle (css-borders-4 §corner-shaping)" {
    const ClipShape = @import("../../scene.zig").ClipShape;
    const root = box("root", &.{ box("round", &.{}), box("sharp", &.{}), box("square", &.{}), box("circle", &.{}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 60px; height: 60px; overflow: clip; overflow-clip-margin: 16px }
        \\.round { border-radius: 20px }
        \\.sharp { border-radius: 8px }
        \\.circle { border-radius: 30px; overflow-clip-margin: 100px }
    );
    defer window.deinit();
    const tape = tapeOf(&window);
    try testing.expectEqual(36, ClipShape.of(tape, clipOf(&window, "round")).radii.top_left);
    // 8 + 16 × (1 - (1 - 8 ÷ 16)³ × (1 - (2 × 8 ÷ 60)³)).
    try testing.expectApproxEqAbs(22.038, ClipShape.of(tape, clipOf(&window, "sharp")).radii.top_left, 0.001);
    try testing.expectEqual(130, ClipShape.of(tape, clipOf(&window, "circle")).radii.top_left);
    try testing.expectEqual(0, ClipShape.of(tape, clipOf(&window, "square")).radii.top_left);
}

test "`-webkit-line-clamp` clamps a vertical `-webkit-box` alone, which is then a block (css-overflow-4 §webkit-line-clamp)" {
    const words: Element = comptime .{ .box = .{ .id = .named("words"), .classes = examples.classes(&.{"words"}) }, .text = "aa bb cc dd" };
    const after = comptime box("after", &.{});
    const root = box("root", &.{ .{ .box = .{ .id = .named("clamp"), .classes = examples.classes(&.{"clamp"}) }, .children = &.{ words, after } }, box("last", &.{}) });
    const plain =
        \\.root { display: block; font-size: 16px; line-height: 16px; white-space: normal }
        \\.clamp { width: 24px }
        \\.words { display: block; width: 24px }
        \\.after { display: block; width: 24px; height: 5px }
        \\
    ;
    var window = try examples.open(&root, plain);
    defer window.deinit();
    // `after` has no place where the clamp hides it.
    const Case = struct { sheet: []const u8, height: f32, after: ?geometry.Point };
    for ([_]Case{
        .{ .sheet = "display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2", .height = 32, .after = null },
        .{ .sheet = "display: -webkit-inline-box; -webkit-box-orient: block-axis; line-clamp: 3", .height = 48, .after = null },
        .{ .sheet = "display: block; line-clamp: 2", .height = 32, .after = null },
        // It asks for the box, and this is another.
        .{ .sheet = "display: block; -webkit-line-clamp: 2", .height = 69, .after = .{ .x = 0, .y = 64 } },
        .{ .sheet = "display: block; line-clamp: 2 -webkit-legacy", .height = 69, .after = .{ .x = 0, .y = 64 } },
        // With no clamp, or none that applies, the box is a flex container.
        .{ .sheet = "display: -webkit-box; -webkit-box-orient: vertical", .height = 69, .after = .{ .x = 0, .y = 64 } },
        .{ .sheet = "display: -webkit-box; line-clamp: 2", .height = 64, .after = .{ .x = 24, .y = 0 } },
    }) |case| {
        const sheet = try testing.allocator.print("{s}.clamp {{ {s} }}", .{ plain, case.sheet });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case.sheet});
        try testing.expectEqual(case.height, examples.rect(&window, .named("clamp")).h);
        const stands = examples.rect(&window, .named("after"));
        const around = examples.rect(&window, .named("clamp"));
        const at: ?geometry.Point = if (stands.h == 0) null else .{ .x = stands.x - around.x, .y = stands.y - around.y };
        try testing.expectEqual(case.after, at);
    }
}

test "a clamp counts the lines of its own formatting context, keeps the margins inside, and its floats make it no taller (css-overflow-4 §max-lines)" {
    const Case = struct { sheet: []const u8, inside: f32, last: f32 };
    const root = comptime box("root", &.{
        .{ .box = .{ .id = .named("clamp"), .classes = examples.classes(&.{"clamp"}) }, .children = &.{
            box("float", &.{}),
            .{ .box = .{ .id = .named("first"), .classes = examples.classes(&.{ "words", "first" }) }, .text = "aa bb" },
            .{ .box = .{ .id = .named("inside"), .classes = examples.classes(&.{ "words", "inside" }) }, .text = "aa bb cc" },
            .{ .box = .{ .id = .named("last"), .classes = examples.classes(&.{"words"}) }, .text = "aa bb cc" },
        } },
    });
    const plain =
        \\.root { display: block; font-size: 16px; line-height: 16px; white-space: normal }
        \\.clamp { display: block; width: 24px; line-clamp: 3 }
        \\.words { display: block }
        \\.first { margin-top: 5px }
        \\.float { float: left; width: 0; height: 500px }
        \\
    ;
    var window = try examples.open(&root, plain);
    defer window.deinit();
    for ([_]Case{
        // A block's lines count, so the last has none left.
        .{ .sheet = ".inside { display: block }", .inside = 16, .last = 0 },
        .{ .sheet = ".inside { display: flow-root }", .inside = 48, .last = 16 },
        .{ .sheet = ".clamp, .inside { overflow: hidden }", .inside = 48, .last = 16 },
        .{ .sheet = ".inside { display: flex; flex-direction: row }", .inside = 48, .last = 16 },
        .{ .sheet = ".inside { display: grid }", .inside = 48, .last = 16 },
        // One that starts another clamp counts its own.
        .{ .sheet = ".inside { line-clamp: 2 }", .inside = 32, .last = 16 },
        .{ .sheet = ".clamp { display: grid }", .inside = 48, .last = 48 },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case.sheet });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case.sheet});
        try testing.expectEqual(case.inside, examples.rect(&window, .named("inside")).h);
        try testing.expectEqual(case.last, examples.rect(&window, .named("last")).h);
        if (case.last < 48) try testing.expectEqual(5 + 32 + case.inside + case.last, examples.rect(&window, .named("clamp")).h);
    }
}
