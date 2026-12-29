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
const image = @import("../../image.zig");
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

test "`overflow` applies to no inline box, and to one that floats or is a block of its line (css-overflow-3 §3.1)" {
    const root: Element = .{ .box = .{ .id = .named("p"), .classes = examples.classes(&.{"p"}) }, .is_paragraph = true, .children = &.{
        .{ .box = .{ .id = .named("line"), .classes = examples.classes(&.{ "span", "line" }) }, .text = "a" },
        .{ .box = .{ .id = .named("block"), .classes = examples.classes(&.{ "span", "block" }) }, .text = "b" },
        .{ .box = .{ .id = .named("float"), .classes = examples.classes(&.{ "span", "float" }) }, .text = "c" },
    } };
    var window = try examples.open(&root,
        \\.p { display: block }
        \\.span { display: inline; overflow: hidden }
        \\.block { display: inline-block }
        \\.float { float: left }
    );
    defer window.deinit();
    const tape = tapeOf(&window);
    try testing.expectEqual(null, tape.clipOf(examples.find(&window, .named("line"))));
    try testing.expect(tape.clipOf(examples.find(&window, .named("block"))) != null);
    try testing.expect(tape.clipOf(examples.find(&window, .named("float"))) != null);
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
        // A side that follows the flow has the element cascaded again.
        .{ .sheet = "display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; direction: rtl; margin-inline-start: 4px", .height = 32, .after = null },
        .{ .sheet = "display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; writing-mode: vertical-rl; width: auto; height: 24px; margin-block-start: 4px", .height = 24, .after = null },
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

/// Opens `root` with `sheet`, and expects the scrollable overflow of each
/// element of `sizes`.
fn expectContents(comptime root: Element, sheet: []const u8, comptime sizes: []const struct { []const u8, geometry.Size }) !void {
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    @setEvalBranchQuota(10_000);
    inline for (sizes) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        const content = clipOf(&window, case[0]).content;
        try testing.expectApproxEqAbs(case[1].w, content.w, 1e-3);
        try testing.expectApproxEqAbs(case[1].h, content.h, 1e-3);
    }
}

test "the padding of a scroll container goes around the margins of its children, floats among them (css-overflow-3 §scrollable)" {
    @setEvalBranchQuota(10_000);
    try expectContents(box("root", &.{
        box("block", &.{box("child", &.{})}),
        box("float", &.{box("floated", &.{})}),
        box("flex", &.{box("child", &.{})}),
        box("grid", &.{box("child", &.{})}),
        box("share", &.{box("shared", &.{})}),
        box("held", &.{box("short", &.{box("child", &.{})})}),
        box("fits", &.{box("filled", &.{})}),
    }),
        \\.root { display: block }
        \\.root > * { display: block; width: 100px; height: 100px; padding: 3px 5px 7px 11px; overflow: auto }
        \\.root > .flex { display: flex }
        \\.root > .grid { display: grid }
        \\.child { display: block; flex: none; width: 200px; height: 200px; margin: 10px 20px 30px 1px }
        \\.floated { float: left; width: 200px; height: 200px; margin: 10px 20px 30px 1px }
        \\.shared { display: block; width: 200px; height: 200px; margin: 0 10% 20% 0 }
        \\.short { display: block; height: 50px }
        \\.root > .fits { height: auto }
        \\.filled { display: block; height: 100px; margin: 0.3px 10.2px 10.4px 0.3px }
    , &.{
        .{ "block", .{ .w = 237, .h = 250 } },
        .{ "float", .{ .w = 237, .h = 250 } },
        .{ "flex", .{ .w = 237, .h = 250 } },
        .{ "grid", .{ .w = 237, .h = 250 } },
        .{ "share", .{ .w = 224.4, .h = 226.8 } },
        // What stands past the child of the container has no margin that
        // the padding goes around.
        .{ "held", .{ .w = 212, .h = 213 } },
        .{ "fits", .{ .w = 100, .h = 121 } },
    });
}

test "a scroll container follows a margin that grows past what the last frame had (css-overflow-3 §scrollable)" {
    const root = box("root", &.{box("scroller", &.{box("child", &.{})})});
    const plain =
        \\.scroller { display: block; width: 100px; height: 100px; overflow: auto }
        \\.child { display: block; height: 80px }
    ;
    var window = try examples.open(&root, plain);
    defer window.deinit();
    inline for (.{ .{ "10px", 100 }, .{ "50px", 130 }, .{ "calc(30px + 40%)", 150 }, .{ "0", 100 }, .{ "25px", 105 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        try window.setSheet(plain ++ ".child { margin-bottom: " ++ case[0] ++ " }", null);
        try window.frame();
        try testing.expectApproxEqAbs(case[1], clipOf(&window, "scroller").content.h, 1e-3);
    }
}

test "the margins that meet below the last block of a scroll container collapse in its overflow (CSS 2.2 §8.3.1, css-overflow-3 §scrollable)" {
    @setEvalBranchQuota(10_000);
    try expectContents(box("root", &.{
        box("empty", &.{ box("tall", &.{}), box("none", &.{}) }),
        box("larger", &.{ box("tall", &.{}), box("below", &.{}) }),
        box("nested", &.{ box("tall", &.{}), box("through", &.{box("above", &.{})}) }),
        box("inside", &.{box("wrap", &.{box("tall", &.{})})}),
        box("padded", &.{box("pad", &.{box("tall", &.{})})}),
        box("trimmed", &.{box("tall", &.{})}),
    }),
        \\.root { display: block }
        \\.root > * { display: block; width: 100px; height: 100px; overflow: auto }
        \\.root > * * { display: block }
        \\.tall { height: 100px; margin-bottom: 30px }
        \\.below { margin-bottom: 50px }
        \\.through { margin-bottom: 100px }
        \\.above { margin-top: -20px }
        \\.wrap { margin-bottom: -10px }
        \\.pad { padding-bottom: 1px; margin-bottom: 2px }
        \\.trimmed { margin-trim: block }
    , &.{
        .{ "empty", .{ .w = 100, .h = 130 } },
        .{ "larger", .{ .w = 100, .h = 150 } },
        .{ "nested", .{ .w = 100, .h = 180 } },
        .{ "inside", .{ .w = 100, .h = 120 } },
        .{ "padded", .{ .w = 100, .h = 133 } },
        .{ "trimmed", .{ .w = 100, .h = 100 } },
    });
}

test "the padding of a scroll container goes around no box out of flow, and around a relative one where it would stand (css-overflow-3 §scrollable)" {
    @setEvalBranchQuota(10_000);
    try expectContents(box("root", &.{
        box("cover", &.{box("inset", &.{})}),
        box("far", &.{box("absolute", &.{})}),
        box("deep", &.{box("around", &.{box("absolute", &.{box("child", &.{})})})}),
        box("before", &.{box("left", &.{})}),
        box("after", &.{box("right", &.{})}),
        box("nothing", &.{box("point", &.{})}),
    }),
        \\.root { display: block }
        \\.root > * { display: block; position: relative; width: 100px; height: 100px; padding: 10px; overflow: auto }
        \\.inset { position: absolute; inset: 0 }
        \\.absolute { position: absolute; left: 90px; top: 80px; width: 50px; height: 60px }
        \\.around { display: block }
        \\.child { display: block; width: 70px; height: 80px }
        \\.left { display: block; position: relative; left: -1000px; width: 200px; height: 200px }
        \\.right { display: block; position: relative; left: 30px; top: 5px; width: 100px; height: 100px }
        \\.point { display: block; position: relative; left: 500px; top: 300px; width: 0; height: 0 }
    , &.{
        .{ "cover", .{ .w = 100, .h = 100 } },
        .{ "far", .{ .w = 140, .h = 140 } },
        .{ "deep", .{ .w = 160, .h = 160 } },
        .{ "before", .{ .w = 220, .h = 220 } },
        .{ "after", .{ .w = 140, .h = 120 } },
        .{ "nothing", .{ .w = 100, .h = 100 } },
    });
}

test "a scroll container scrolls to where the transforms inside it draw a box (css-overflow-3 §scrollable)" {
    @setEvalBranchQuota(10_000);
    try expectContents(box("root", &.{
        box("moved", &.{box("right", &.{})}),
        box("back", &.{box("left", &.{})}),
        box("turned", &.{box("turn", &.{})}),
        box("scaled", &.{box("half", &.{box("thrice", &.{})})}),
        box("cut", &.{box("scroller", &.{box("wide", &.{})})}),
        box("placed", &.{box("absolute", &.{})}),
        box("near", &.{box("eye", &.{box("closer", &.{})})}),
        box("space", &.{box("tilt", &.{box("behind", &.{})})}),
        box("flat", &.{box("flattened", &.{box("behind", &.{})})}),
        box("individual", &.{box("translated", &.{})}),
        box("shut", &.{box("nothing", &.{})}),
        box("above", &.{box("raised", &.{})}),
        box("before", &.{ box("raised", &.{}), box("lowered", &.{}) }),
    }),
        \\.root { display: block }
        \\.root > * { display: block; position: relative; width: 100px; height: 100px; overflow: auto }
        \\.root > * * { display: block; width: 50px; height: 50px }
        \\.right { transform: translate(200px, 300px) }
        \\.left { transform: translate(-200px, -200px) }
        \\.root .turn { width: 100px; height: 100px; transform: rotate(90deg); transform-origin: 100px 100px }
        \\.root .half { width: 200px; height: 200px; transform: scale(0.5) }
        \\.root .thrice { width: 200px; height: 200px; transform: scale(3) }
        \\.scroller { overflow: scroll; transform: translateX(200px) }
        \\.root .wide { width: 500px }
        \\.absolute { position: absolute; left: 60px; top: 0; transform: translateY(75%) scaleY(2) }
        \\.eye { perspective: 100px; perspective-origin: 0 0 }
        \\.root .closer { width: 100px; transform: translateZ(50px) }
        \\.tilt { transform-style: preserve-3d; transform: perspective(100px); transform-origin: 0 0 }
        \\.flattened { transform: perspective(100px); transform-origin: 0 0 }
        \\.root .behind { width: 100px; transform: translateZ(50px); transform-origin: 0 0 }
        \\.translated { translate: 80px 0 }
        \\.nothing { transform: translateX(500px) scale(0) }
        \\.raised { transform: translate(300px, -50px) }
        \\.root .lowered { width: 60px; position: absolute; left: -60px; top: 400px }
    , &.{
        .{ "moved", .{ .w = 250, .h = 350 } },
        .{ "back", .{ .w = 100, .h = 100 } },
        .{ "turned", .{ .w = 200, .h = 100 } },
        .{ "scaled", .{ .w = 250, .h = 250 } },
        .{ "cut", .{ .w = 250, .h = 100 } },
        .{ "placed", .{ .w = 110, .h = 112.5 } },
        .{ "near", .{ .w = 200, .h = 100 } },
        .{ "space", .{ .w = 200, .h = 100 } },
        .{ "flat", .{ .w = 100, .h = 100 } },
        .{ "individual", .{ .w = 130, .h = 100 } },
        .{ "shut", .{ .w = 100, .h = 100 } },
        // No scrolling reaches a box that ends at the top or the left edge.
        .{ "above", .{ .w = 100, .h = 100 } },
        .{ "before", .{ .w = 100, .h = 100 } },
    });
    // On a page where nothing else moves a box or keeps a margin.
    try expectContents(box("root", &.{box("moved", &.{box("right", &.{})})}),
        \\.root { display: block }
        \\.moved { display: block; width: 100px; height: 100px; overflow: auto }
        \\.right { display: block; width: 50px; height: 50px; transform: translate(200px, 300px) }
    , &.{.{ "moved", .{ .w = 250, .h = 350 } }});
}

test "a picture shows past its box and its corners only where a rule says `overflow: visible` (css-overflow-3 §overflow-properties)" {
    const gpa = testing.allocator;
    const texels: [40 * 40][4]u8 = @splat(.{ 200, 0, 0, 255 });
    const bytes = try image.encodePng(gpa, 40, 40, std.mem.sliceAsBytes(&texels));
    defer gpa.free(bytes);
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("shown"), .classes = examples.classes(&.{"shown"}) }, .picture = bytes },
    } };
    for ([_]struct { []const u8, f32, bool }{
        .{ "", 20, true },
        .{ "overflow: hidden", 20, true },
        .{ "overflow: clip", 20, true },
        .{ "overflow: visible", 40, false },
        .{ "overflow: visible; object-view-box: inset(0 10px 10px 0)", 30, false },
    }) |case| {
        const rule, const side, const is_round = case;
        errdefer std.debug.print("{s}\n", .{rule});
        const sheet = try std.mem.concat(gpa, u8, &.{ ".root { display: block; width: 100px; height: 100px } .shown { display: block; width: 20px; height: 20px; border-radius: 8px; object-fit: none; object-position: 0 0; ", rule, " }" });
        defer gpa.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        var pictures: usize = 0;
        for (records) |record| {
            if (record.kind != .image) continue;
            pictures += 1;
            try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = side, .h = side }, record.rect);
            try testing.expectEqual(is_round, record.b[0] != 0);
        }
        try testing.expectEqual(1, pictures);
    }
}
