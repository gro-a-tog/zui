//! `justify-self` and `align-self` outside of a flexbox and a grid (css-align-3
//! §6), as tests of what a user of zui sees. Each declares elements in a
//! window on the testing backend, styles it with a sheet read at run time as
//! `examples.zig` does, and reads back where they stand.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element named `name` with the class of that name, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

fn expectRects(window: *const TestWindow, comptime expected: anytype) !void {
    inline for (@typeInfo(@TypeOf(expected)).@"struct".field_names) |name| {
        const at = @field(expected, name);
        testing.expectEqual(geometry.Rect{ .x = at[0], .y = at[1], .w = at[2], .h = at[3] }, examples.rect(window, .named(name))) catch |err| {
            std.debug.print("the element {s}\n", .{name});
            return err;
        };
    }
}

test "a block that justify-self moves fits its content, gives way to auto margins, and starts by its container's direction (css-align-3 §6.1)" {
    const root = box("root", &.{
        box("right", &.{box("a", &.{})}),
        box("half", &.{}),
        box("fill", &.{box("b", &.{})}),
        box("auto", &.{box("c", &.{})}),
        box("wide", &.{}),
        box("safe", &.{}),
        box("mirror", &.{ box("end", &.{}), box("left", &.{}), box("own", &.{}) }),
    });
    var window = try examples.open(&root,
        \\.root, .mirror { display: block; width: 200px }
        \\.root > *, .mirror > * { display: block; height: 10px }
        \\.a, .b, .c { display: block; width: 30px; height: 10px }
        \\.right { justify-self: right; margin: 0 5px }
        \\.half { justify-self: center; width: 50% }
        \\.fill { justify-self: stretch }
        \\.auto { justify-self: end; margin: 0 auto }
        \\.wide { justify-self: center; width: 220px }
        \\.safe { justify-self: safe center; width: 220px }
        \\.mirror { direction: rtl }
        \\.end { justify-self: end; width: 40px }
        \\.left { justify-self: left; width: 40px }
        \\.own { justify-self: self-start; direction: ltr; width: 40px; margin-right: 7px }
    );
    defer window.deinit();
    try expectRects(&window, .{
        .right = .{ 165, 0, 30, 10 },
        .half = .{ 50, 10, 100, 10 },
        .fill = .{ 0, 20, 200, 10 },
        .auto = .{ 85, 30, 30, 10 },
        .wide = .{ -10, 40, 220, 10 },
        .safe = .{ 0, 50, 220, 10 },
        .end = .{ 0, 60, 40, 10 },
        .left = .{ 0, 70, 40, 10 },
        .own = .{ 0, 80, 40, 10 },
    });
}

test "a box beside a float is aligned in the room the float leaves, and a block whose lines the float narrows in all of it (css-align-3 §6.1)" {
    const root = box("root", &.{
        box("floats", &.{ box("float", &.{}), box("room", &.{box("dot", &.{})}), box("through", &.{}) }),
    });
    var window = try examples.open(&root,
        \\.root, .floats { display: block; width: 200px }
        \\.floats > * { display: block; height: 10px }
        \\.floats > .float { float: left; width: 60px; height: 30px; justify-self: end }
        \\.room { display: flow-root; justify-self: center }
        \\.dot { display: block; width: 20px; height: 10px }
        \\.through { justify-self: center; width: 40px }
    );
    defer window.deinit();
    try expectRects(&window, .{
        .float = .{ 0, 0, 60, 30 },
        .room = .{ 120, 0, 20, 10 },
        .through = .{ 80, 10, 40, 10 },
    });
}

test "a box out of flow is aligned between two insets, in its containing block where it fits (css-align-3 §6.1, §4.4.1.2)" {
    const root = box("root", &.{
        box("middle", &.{box("a", &.{})}),
        box("low", &.{box("b", &.{})}),
        box("kept", &.{}),
        box("safe", &.{}),
        box("auto", &.{box("c", &.{})}),
        box("single", &.{box("d", &.{})}),
    });
    var window = try examples.open(&root,
        \\.root { position: relative; width: 200px; height: 100px }
        \\.root > * { position: absolute; inset: 0 }
        \\.a, .b, .c, .d { width: 30px; height: 10px }
        \\.middle { inset: 10px 0 0 20px; place-self: center }
        \\.low { place-self: end; margin: 0 5px 5px 0 }
        \\.kept { inset: 0 0 0 120px; justify-self: center; width: 100px; height: 10px }
        \\.safe { inset: 0 0 0 120px; justify-self: safe center; width: 100px; height: 10px }
        \\.auto { place-self: end; margin: auto }
        \\.single { inset: 10px auto auto 20px; place-self: end }
    );
    defer window.deinit();
    try expectRects(&window, .{
        .middle = .{ 95, 50, 30, 10 },
        .low = .{ 165, 85, 30, 10 },
        .kept = .{ 100, 0, 100, 10 },
        .safe = .{ 120, 0, 100, 10 },
        .auto = .{ 85, 45, 30, 10 },
        .single = .{ 20, 10, 30, 10 },
    });
}

test "justify-items aligns the blocks a block container holds, and no text or table that stands in an anonymous box (css-align-3 §6.1)" {
    const Page = struct {
        pub const Props = struct { has_paragraph: bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .classes = examples.classes(&.{"root"}) });
            defer ui.close(root);
            inline for (.{ "fitting", "sized", "own", "normal", "through", "part" }) |name| {
                const child = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{name}) });
                defer ui.close(child);
                ui.close(ui.open(.{ .id = .named(name ++ "-inside"), .classes = examples.classes(&.{"inside"}) }));
            }
            ui.write("bare", .{ .id = .named("bare") });
            if (!props.has_paragraph) return;
            const p = ui.openParagraph(.{ .id = .named("paragraph"), .classes = examples.classes(&.{"paragraph"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("one two", .{});
        }
    };
    inline for (.{ true, false }) |has_paragraph| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .has_paragraph = has_paragraph }, .{ .sheet =
            \\.root { display: block; width: 200px; justify-items: center; font-size: 16px }
            \\.root > *, .inside { display: block }
            \\.inside { width: 30px; height: 10px }
            \\.root > .sized { width: 50% }
            \\.root > .own { justify-self: end }
            \\.root > .normal { justify-self: normal }
            \\.root > .through { display: contents; justify-items: end }
            \\.root > .part { display: table-cell }
        });
        defer window.deinit();
        try window.frame();
        try expectRects(&window, .{
            .fitting = .{ 85, 0, 30, 10 },
            // What a container aligns, it does not align again inside.
            .sized = .{ 50, 10, 100, 10 },
            .@"sized-inside" = .{ 50, 10, 30, 10 },
            .own = .{ 170, 20, 30, 10 },
            .normal = .{ 0, 30, 200, 10 },
            // The box it is in is the container's.
            .@"through-inside" = .{ 85, 40, 30, 10 },
            .part = .{ 0, 50, 30, 10 },
        });
        try testing.expectEqual(0, examples.rect(&window, .named("bare")).x);
        if (!has_paragraph) continue;
        const paragraph = examples.rect(&window, .named("paragraph"));
        try testing.expectEqual(.{ 72, 56 }, .{ paragraph.x, paragraph.w });
    }
}

test "a paragraph's justify-items aligns a block among its text, and none in an inline box, which the property does not apply to (css-align-3 §6.1)" {
    const Page = struct {
        pub const Props = void;

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .id = .named("p"), .classes = examples.classes(&.{"p"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("one", .{});
            inline for (.{ "fitting", "own", "after", "normal" }) |name| {
                const child = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{ "block", name }) });
                defer ui.close(child);
                ui.close(ui.open(.{ .classes = examples.classes(&.{"inside"}) }));
            }
            const span = ui.open(.{ .classes = examples.classes(&.{"span"}) });
            defer ui.close(span);
            const child = ui.open(.{ .id = .named("deeper"), .classes = examples.classes(&.{"block"}) });
            defer ui.close(child);
            ui.close(ui.open(.{ .classes = examples.classes(&.{"inside"}) }));
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, {}, .{ .sheet =
        \\.p { display: block; width: 200px; justify-items: center; font-size: 16px }
        \\.block, .inside { display: block; height: 10px }
        \\.inside { width: 30px }
        \\.own { justify-self: end; direction: rtl }
        \\.after { justify-self: start }
        \\.normal { justify-self: normal }
        \\.span { justify-items: end }
    });
    defer window.deinit();
    try window.frame();
    inline for (.{ "fitting", "own", "after", "normal", "deeper" }, .{ .{ 85, 30 }, .{ 170, 30 }, .{ 0, 30 }, .{ 0, 200 }, .{ 0, 200 } }) |name, expected| {
        const rect = examples.rect(&window, .named(name));
        try testing.expectEqual(expected, .{ rect.x, rect.w });
    }
}

test "a box out of flow is aligned at its static position, across its parent and under what comes before it (css-position-3 §3.5.3)" {
    const root = box("root", &.{
        box("parent", &.{
            box("flow", &.{}),
            box("end", &.{}),
            .{ .box = .{ .id = .named("middle"), .classes = examples.classes(&.{"middle"}) }, .text = "words that need more room than this" },
            box("above", &.{}),
        }),
        box("mirror", &.{ box("start", &.{}), box("own", &.{}) }),
    });
    var window = try examples.open(&root,
        \\.root { display: block; position: relative; width: 200px; height: 100px }
        \\.parent, .mirror { display: block; margin: 0 100px 0 20px; height: 40px }
        \\.flow { display: block; height: 20px }
        \\.end, .middle, .above, .start { position: absolute; height: 10px }
        \\.end { justify-self: end; width: 30px }
        \\.middle { justify-self: center; font-size: 20px }
        \\.above { align-self: end; width: 30px }
        \\.mirror { direction: rtl; justify-items: center }
        \\.start { justify-self: start; width: 30px }
        \\.own { position: absolute; width: 30px; height: 10px }
    );
    defer window.deinit();
    try expectRects(&window, .{
        .end = .{ 70, 20, 30, 10 },
        // As wide as the containing block allows around the same middle.
        .middle = .{ 0, 20, 120, 10 },
        .above = .{ 20, 10, 30, 10 },
        .start = .{ 70, 40, 30, 10 },
        .own = .{ 45, 40, 30, 10 },
    });
}

test "the height of a paragraph as a grid item is of its lines in the width its padding leaves (css-grid-2 §6.2)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = examples.classes(&.{"root"}) });
            defer ui.close(root);
            inline for (.{ "plain", "padded", "tall", "held", "narrow" }) |name| {
                const p = ui.openParagraph(.{ .id = .named(name), .classes = examples.classes(&.{name}) }, .{});
                defer ui.closeParagraph(p);
                ui.write("one two", .{});
            }
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet =
        \\.root { display: grid; width: 200px; justify-items: start; font-size: 16px; line-height: 20px }
        \\.root > * { display: block }
        \\.padded { padding: 8px 1px }
        \\.tall { padding-top: 40px }
        \\.held { justify-self: center; padding-bottom: 6px }
        \\.narrow { justify-self: stretch; padding: 0 80px }
    });
    defer window.deinit();
    try window.frame();
    // A letter is 8px wide.
    try expectRects(&window, .{
        .plain = .{ 0, 0, 56, 20 },
        .padded = .{ 0, 20, 58, 36 },
        .tall = .{ 0, 56, 56, 60 },
        .held = .{ 72, 116, 56, 26 },
        .narrow = .{ 0, 142, 200, 40 },
    });
}

test "a box out of flow whose lines run across those of its container falls back from a baseline to the container's sides, and left is where its lines start (css-align-3 §4)" {
    const root = box("root", &.{
        box("level", &.{ box("first", &.{}), box("last", &.{}), box("left", &.{}), box("right", &.{}) }),
        box("down", &.{ box("down-first", &.{}), box("down-last", &.{}), box("down-left", &.{}), box("down-right", &.{}) }),
        box("up", &.{ box("up-left", &.{}), box("up-right", &.{}) }),
    });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; position: relative; width: 40px; height: 40px }
        \\.root > * > * { display: block; position: absolute; inset: 0; width: 10px; height: 10px }
        \\.level > * { writing-mode: vertical-lr; direction: rtl }
        \\.first, .down-first { align-self: baseline }
        \\.last, .down-last { align-self: last baseline }
        \\.left, .down-left, .up-left { justify-self: left }
        \\.right, .down-right, .up-right { justify-self: right }
        \\.down { writing-mode: vertical-rl; direction: rtl }
        \\.up { writing-mode: sideways-lr }
        \\.down > *, .up > * { writing-mode: horizontal-tb; direction: ltr }
    );
    defer window.deinit();
    try expectRects(&window, .{
        .first = .{ 0, 0, 10, 10 },
        .last = .{ 0, 30, 10, 10 },
        .left = .{ 0, 0, 10, 10 },
        .right = .{ 30, 0, 10, 10 },
        .@"down-first" = .{ 30, 70, 10, 10 },
        .@"down-last" = .{ 0, 70, 10, 10 },
        .@"down-left" = .{ 30, 40, 10, 10 },
        .@"down-right" = .{ 30, 70, 10, 10 },
        .@"up-left" = .{ 0, 110, 10, 10 },
        .@"up-right" = .{ 0, 80, 10, 10 },
    });
}

test "left and right are the sides of a column whose blocks follow each other across, for an item in flow and out of it (css-align-3 §5.1.1)" {
    const root = comptime box("page", &.{box("root", &.{ box("flowing", &.{}), box("placed", &.{}) })});
    inline for (.{ "vertical-rl", "vertical-lr" }) |mode| {
        inline for (.{ "column", "column-reverse" }) |direction| {
            inline for (.{ .{ "left", 0 }, .{ "right", 60 } }) |case| {
                errdefer std.log.err("{s} {s} {s}", .{ mode, direction, case[0] });
                var window = try examples.open(&root, ".page { display: block } .root { display: flex; position: relative; width: 100px; height: 50px; flex-direction: " ++ direction ++ "; writing-mode: " ++ mode ++ "; justify-content: " ++ case[0] ++ " } .flowing, .placed { width: 40px; height: 20px } .placed { position: absolute }");
                defer window.deinit();
                try expectRects(&window, .{ .flowing = .{ case[1], 0, 40, 20 }, .placed = .{ case[1], 0, 40, 20 } });
            }
        }
    }
}
