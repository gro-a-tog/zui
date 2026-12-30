//! Block flow and paint order under a style sheet (CSS 2.2 §8 to §10 and
//! Appendix E), as tests of what a user of zui sees. Each declares elements
//! in a window on the testing backend, styles it with a sheet read at run
//! time as `examples.zig` does, and reads back what the window draws.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Core = @import("../../Window.zig");
const position = @import("../../layout/position.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element named `name` with the class of that name, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

/// Whether the window's one view paints by the layers of Appendix E.
fn isLayered(window: *const TestWindow) bool {
    return position.isLayered(&window.core.views.items(.tape)[Core.root]);
}

test "a negative margin of a block takes its view to the layers of CSS 2.2 Appendix E, and one of a flex item does not" {
    const root = comptime box("root", &.{box("item", &.{})});
    const sheets = [_]struct { [:0]const u8, bool }{
        .{ ".root { display: block } .item { display: block; height: 20px; margin-top: 5px }", false },
        .{ ".root { display: block } .item { display: block; height: 20px; margin-top: -5px }", true },
        .{ ".root { display: block } .item { display: block; height: 20px; margin-block-end: calc(10% - 40px) }", true },
        .{ ".root { display: block; --pull: -5px } .item { display: block; height: 20px; margin-bottom: var(--pull) }", true },
        .{ ".root { display: flex } .item { display: block; height: 20px; margin-top: -5px }", false },
    };
    for (sheets) |sheet| {
        var window = try examples.open(&root, sheet[0]);
        defer window.deinit();
        try testing.expectEqual(sheet[1], isLayered(&window));
    }
}

test "text taller than its lines takes its view to the layers of CSS 2.2 Appendix E" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = examples.classes(&.{"root"}) });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .classes = examples.classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("a ", .{});
            const span = ui.open(.{ .display = .@"inline", .classes = examples.classes(&.{"span"}) });
            defer ui.close(span);
            ui.write("b", .{});
        }
    };
    const plain = ".root, .lines { display: block; font-size: 10px; line-height: 14px } ";
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    for ([_]struct { []const u8, bool }{
        .{ "", false },
        .{ ".lines { line-height: 6px }", true },
        .{ ".span { padding: 0 4px }", false },
        .{ ".span { padding: 4px 0 }", true },
        .{ ".lines { height: 5px }", true },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case[0]});
        try testing.expectEqual(case[1], isLayered(&window));
    }
}

test "an element with many records that paints before those declared before it leaves them room (CSS 2.2 Appendix E)" {
    const row_count = 100;
    const line_count = 60;
    const Page = struct {
        pub const Props = struct {};
        const lines: [line_count][2]u8 = @splat("a\n".*);

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = examples.classes(&.{"root"}) });
            defer ui.close(root);
            for (0..row_count) |_| ui.close(ui.open(.{ .classes = examples.classes(&.{"row"}) }));
            const p = ui.openParagraph(.{ .classes = examples.classes(&.{"under"}) }, .{});
            defer ui.closeParagraph(p);
            const span = ui.open(.{ .display = .@"inline", .classes = examples.classes(&.{"span"}) });
            defer ui.close(span);
            ui.write(std.mem.sliceAsBytes(&lines), .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet =
        \\.root { display: block; font-size: 10px; line-height: 14px }
        \\.row { display: block; height: 1px; background-color: #ff0000 }
        \\.under { position: relative; z-index: -1; white-space: pre-line }
        \\.span { background-color: #0000ff }
    });
    defer window.deinit();
    try window.frame();
    var rows: usize = 0;
    var parts: usize = 0;
    const core = &window.core;
    for (core.scene.segments.items[core.views.items(.segment)[Core.root]].records.items) |record| {
        if (std.meta.eql(record.color, .rgb(0xff0000))) rows += 1;
        if (std.meta.eql(record.color, .rgb(0x0000ff))) parts += 1;
    }
    try testing.expectEqual([2]usize{ row_count, line_count }, .{ rows, parts });
}

test "a child inherits an inset of a static parent, on which it does nothing (CSS 2.2 §6.2.1, §9.3.2)" {
    const root = comptime box("root", &.{ box("parent", &.{box("child", &.{})}), box("share", &.{box("child", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block; width: 200px; height: 200px }
        \\.parent { display: block; top: 7px; left: 20px; height: 50px }
        \\.share { display: block; left: calc(10% + 4px); bottom: 3px; height: 50px }
        \\.child { display: block; position: relative; height: 10px; top: inherit; left: inherit; bottom: inherit }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[Core.root];
    const rects = tape.nodes.items(.rect);
    const parent = examples.find(&window, .named("parent"));
    const share = examples.find(&window, .named("share"));
    try testing.expectEqual(.{ 0, 0 }, .{ rects[parent].x, rects[parent].y });
    try testing.expectEqual(.{ 20, 7 }, .{ rects[parent + 1].x, rects[parent + 1].y });
    try testing.expectEqual(.{ 0, 50 }, .{ rects[share].x, rects[share].y });
    try testing.expectEqual(.{ 24, 47 }, .{ rects[share + 1].x, rects[share + 1].y });
}

test "a limit that is a size of content holds an absolute box that its insets stretch (css-sizing-3 §3.2, css-position-3 §4)" {
    const names = [_][]const u8{ "most", "least", "narrow", "share" };
    const root = comptime box("root", &.{ box("most", &.{box("content", &.{})}), box("least", &.{box("content", &.{})}), box("narrow", &.{box("content", &.{})}), box("share", &.{box("content", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block; position: relative; width: 200px; height: 200px }
        \\.root > * { display: block; box-sizing: content-box; position: absolute; inset: 0; padding: 3px }
        \\.most { max-height: fit-content }
        \\.root > .least { bottom: 180px; min-height: max-content }
        \\.narrow { max-width: max-content; max-height: min-content }
        \\.share { max-height: calc(50% + 1px) }
        \\.content { display: block; width: 40px; height: 60px }
    );
    defer window.deinit();
    const sizes = [_][2]f32{ .{ 200, 66 }, .{ 200, 66 }, .{ 46, 66 }, .{ 200, 107 } };
    inline for (names, sizes) |name, size| {
        const rect = examples.rect(&window, .named(name));
        try testing.expectEqual(size, .{ rect.w, rect.h });
    }
}

test "two auto margins of a box too large for its insets are never negative along the lines of its containing block, whichever way its own run (CSS 2.2 §10.3.7, css-writing-modes-4 §7.1)" {
    const root = comptime box("root", &.{ box("around", &.{box("down", &.{})}), box("turned", &.{box("level", &.{})}), box("mirrored", &.{box("far", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; position: relative; width: 40px; height: 40px }
        \\.root > * > * { position: absolute; inset: 10px; width: 30px; height: 30px; margin: auto }
        \\.down { writing-mode: vertical-lr }
        \\.turned { writing-mode: vertical-rl }
        \\.level { writing-mode: horizontal-tb }
        \\.mirrored { direction: rtl }
        \\.far { writing-mode: vertical-rl }
    );
    defer window.deinit();
    inline for (.{ "down", "level", "far" }, .{ "around", "turned", "mirrored" }, .{ .{ 10, 5 }, .{ 5, 10 }, .{ 0, 5 } }) |name, container, corner| {
        const rect = examples.rect(&window, .named(name));
        const around = examples.rect(&window, .named(container));
        try testing.expectEqual(corner, .{ rect.x - around.x, rect.y - around.y });
    }
}

test "an inline item of a flex or a grid container stacks the blocks in it (css-display-3 §2.7)" {
    const blocks = comptime [_]Element{ box("one", &.{}), box("two", &.{}) };
    const text: Element = comptime .{ .box = .{ .classes = examples.classes(&.{"text"}) }, .is_paragraph = true, .text = "a" };
    const own = comptime box("root", &.{ box("item", &blocks), text });
    const held = comptime box("root", &.{ box("none", &.{box("item", &.{box("within", &blocks)})}), text });
    const bare = comptime box("root", &.{box("item", &blocks)});
    inline for (.{ own, held, bare }) |root| for ([_][]const u8{ "flex", "inline-flex", "grid" }) |display| {
        errdefer std.log.err("in {s}", .{display});
        const sheet = try testing.allocator.print(".root {{ display: {s} }} .none {{ display: contents }} .item, .within {{ display: inline; flex-direction: row }} .one, .two, .text {{ display: block; width: 20px; height: 10px }}", .{display});
        defer testing.allocator.free(sheet);
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectEqual(20, examples.rect(&window, .named("item")).h);
        try testing.expectEqual(geometry.Rect{ .x = 0, .y = 10, .w = 20, .h = 10 }, examples.rect(&window, .named("two")));
    };
}

test "a percent height of a float and of an atomic inline is of the paragraph's height, where that is definite (CSS 2.2 §10.5)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = examples.classes(&.{"outer"}) });
            defer ui.close(outer);
            const p = ui.openParagraph(.{ .classes = examples.classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("a", .{});
            inline for (.{ "float", "atomic", "least", "most", "words" }) |name| {
                const node = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{ "part", name }) });
                defer ui.close(node);
                if (comptime std.mem.eql(u8, name, "words")) ui.write("aa bb cc dd ee ff gg hh", .{});
            }
        }
    };
    const plain =
        \\.outer { display: block; width: 100px; height: 280px }
        \\.lines { display: block; padding: 10px; font-size: 10px; line-height: 10px }
        \\.part { box-sizing: content-box; display: inline-block; width: 10px; height: 50%; padding: 1px }
        \\.float { float: left; height: calc(50% + 3px) }
        \\.least { height: auto; min-height: 25% }
        \\.most { height: 1000px; max-height: calc(100% - 7px) }
        \\.words { width: fit-content }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    for ([_]struct { []const u8, ?f32 }{
        .{ ".lines { height: 220px }", 200 },
        .{ ".lines { height: 50% }", 120 },
        .{ ".lines { height: 40% } .part { padding: 1px 2px }", 92 },
        .{ ".lines { min-height: 220px }", null },
        .{ ".outer { height: auto; min-height: 300px } .lines { height: 50% }", null },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case[0]});
        const names = [_][]const u8{ "float", "atomic", "least", "most" };
        const sizes: [names.len]f32 = if (case[1]) |of| .{ of / 2 + 3, of / 2, of / 4, of - 7 } else .{ 0, 0, 0, 1000 };
        inline for (names, sizes) |name, size| try testing.expectEqual(size + 2, examples.rect(&window, .named(name)).h);
        if (case[1]) |of| try testing.expectEqual(of / 2 + 2, examples.rect(&window, .named("words")).h);
    }
}

test "columns that an element inherits have a gap of its own font size, which zoom multiplies once (css-align-3 §8.1, css-viewport-1 §zoom-property)" {
    const root = comptime box("root", &.{box("item", &.{ box("one", &.{}), box("two", &.{}) })});
    const sheet = ".root { display: block; font-size: 16px; column-width: 100px; width: 100px } .item, .one, .two { display: block } .one, .two { height: 10px } .item { font-size: 8px; width: 208px; ";
    inline for (.{
        .{ "column-width: inherit }", 108 },
        .{ "--width: inherit; column-width: var(--width, inherit) }", 108 },
        .{ "column-count: 2; column-width: initial }", 108 },
        .{ "column-width: inherit; zoom: 2 }", 216 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, sheet ++ case[0]);
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("two")).x);
    }
}

test "a basis that is a length gives an item of a column a definite height, whatever the height of the column (css-flexbox-1 §9.8)" {
    const root = comptime box("root", &.{box("item", &.{box("share", &.{})})});
    const sheet = ".root { display: flex; flex-direction: column; width: 100px } .item, .share { display: block } .share { height: 50% } ";
    inline for (.{
        .{ ".item { flex: 0 0 90px }", 45 },
        .{ ".item { flex: 1 1 90px }", 45 },
        .{ ".item { flex: 1 1 90px; height: 30px }", 45 },
        .{ ".item { display: flex; flex-direction: row; flex: 1 1 90px }", 45 },
        .{ ".item { display: flex; flex-direction: column; flex: 0 1 90px }", 45 },
        .{ ".item { flex: 1 1 content }", 0 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, sheet ++ case[0]);
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("share")).h);
    }
}

test "a percent height of a float and of an atomic inline is of a height that only layout gives the box around it (CSS 2.2 §10.5, css-flexbox-1 §9.8)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = examples.classes(&.{"outer"}) });
            defer ui.close(outer);
            {
                const p = ui.openParagraph(.{ .id = .named("lines"), .classes = examples.classes(&.{"item"}) }, .{});
                defer ui.closeParagraph(p);
                leaf(ui, "float", "float");
                ui.write("a", .{});
                leaf(ui, "atomic", "atomic");
                leaf(ui, "tall atomic", "tall");
            }
            const item = ui.open(.{ .id = .named("box"), .classes = examples.classes(&.{"item"}) });
            defer ui.close(item);
            leaf(ui, "side", "float");
            const share = ui.open(.{ .classes = examples.classes(&.{"share"}) });
            leaf(ui, "deep", "float");
            ui.close(share);
            leaf(ui, "tall float", "tall");
        }

        fn leaf(ui: *Ui, comptime name: []const u8, comptime class: []const u8) void {
            ui.close(ui.open(.{ .id = .named(name), .classes = examples.classes(&.{class}) }));
        }
    };
    const plain =
        \\.outer { width: 400px; flex-direction: row; align-items: stretch }
        \\.item { display: block; width: 60px; font-size: 10px; line-height: 10px }
        \\.share { display: block; height: 50% }
        \\.float, .atomic { height: 100%; min-height: 10px }
        \\.tall { height: 60px }
        \\.float, .atomic, .tall { display: inline-block; vertical-align: top; width: 10px }
        \\.float, .item > .tall { float: left }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    // The sheet, the height it makes definite, and that of the paragraph.
    for ([_]struct { []const u8, ?f32, f32 }{
        .{ ".outer { display: flex; height: 200px }", 200, 200 },
        .{ ".outer { display: flex; flex-direction: column; height: 200px } .item { flex: 1 }", 100, 100 },
        // A basis that is a length, in a column with no height of its own.
        .{ ".outer { display: flex; flex-direction: column } .item { flex: 0 0 90px }", 90, 90 },
        .{ ".outer { display: flex; flex-direction: column } .item { flex: 1 1 90px }", 90, 90 },
        // A line that takes its height from its items, whose percents count
        // as `auto` until it has one.
        .{ ".outer { display: flex }", 60, 60 },
        // The lines that grow with it leave it as high as it was.
        .{ ".outer { display: flex } .item { width: 15px }", 80, 80 },
        .{ ".outer { display: block }", null, 10 },
        .{ ".outer { display: grid; grid-template: 80px / 1fr 1fr }", 80, 80 },
        .{ ".outer { display: grid; grid-template: 80px / 1fr 1fr; align-items: start }", null, 60 },
        .{ ".outer { display: block; position: relative; height: 200px } .item { position: absolute; inset: 20px 0 }", 160, 160 },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        for ([_]f32{ 800, 700 }) |width| {
            try window.resize(.{ .w = width, .h = 600 }, 1);
            try window.frame();
            errdefer std.log.err("{s} in a window {d} wide", .{ case[0], width });
            const height = case[1] orelse 10;
            inline for (.{ "float", "atomic", "side" }) |name| {
                errdefer std.log.err("{s} is {d} high", .{ name, examples.rect(&window, .named(name)).h });
                try testing.expectEqual(height, examples.rect(&window, .named(name)).h);
            }
            try testing.expectEqual(if (case[1]) |of| of / 2 else 10, examples.rect(&window, .named("deep")).h);
            try testing.expectEqual(case[2], examples.rect(&window, .named("lines")).h);
            if (case[1]) |of| try testing.expectEqual(of, examples.rect(&window, .named("box")).h);
        }
    }
}

test "the static position of a box among lines is before the forced break after it, and at the right where they read from right to left (CSS 2.2 §10.3.7, §10.6.4)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = examples.classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(p);
            part(ui, "first");
            ui.write("\n", .{});
            part(ui, "empty");
            ui.write("\naa", .{});
            part(ui, "after");
            ui.write("\n", .{});
            part(ui, "before");
            ui.write("bb\n", .{});
            part(ui, "last");
        }

        fn part(ui: *Ui, comptime name: []const u8) void {
            const node = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{"part"}) });
            defer ui.close(node);
            // Not a leaf, which another function places.
            ui.close(ui.open(.{}));
        }
    };
    const plain =
        \\.lines { display: block; width: 100px; padding: 5px; font-size: 10px; line-height: 20px }
        \\.part { display: inline-block; position: absolute; width: 8px; height: 8px; margin-left: 1px; margin-right: 2px }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    const names = [_][]const u8{ "first", "empty", "after", "before", "last" };
    for ([_]struct { []const u8, [names.len]f32, [names.len]f32 }{
        .{ "", .{ 6, 6, 16, 6, 6 }, .{ 5, 25, 45, 65, 85 } },
        .{ ".part { display: block }", .{ 6, 6, 6, 6, 6 }, .{ 5, 25, 65, 65, 85 } },
        .{ ".lines { direction: rtl }", .{ 85, 85, 75, 85, 85 }, .{ 5, 25, 45, 65, 85 } },
        .{ ".lines { direction: rtl } .part { display: block }", .{ 85, 85, 85, 85, 85 }, .{ 5, 25, 65, 65, 85 } },
        .{ ".lines { text-align: center }", .{ 51, 51, 56, 46, 51 }, .{ 5, 25, 45, 65, 85 } },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case[0]});
        inline for (names, case[1], case[2]) |name, x, y| {
            errdefer std.log.err("{s}", .{name});
            const rect = examples.rect(&window, .named(name));
            try testing.expectEqual(.{ x, y }, .{ rect.x, rect.y });
        }
    }
}

test "a box at inline level among blocks, out of flow, starts where the text-align of the block around it puts a box of no width (CSS 2.2 §10.3.7, css-text-3 §7.1)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const block = ui.open(.{ .classes = examples.classes(&.{"block"}) });
            defer ui.close(block);
            const node = ui.open(.{ .id = .named("part"), .classes = examples.classes(&.{"part"}), .clickable = true });
            defer ui.close(node);
            // Not a leaf, which another function places.
            ui.close(ui.open(.{}));
        }
    };
    const plain =
        \\.block { display: block; box-sizing: content-box; width: 100px; height: 20px; padding: 5px }
        \\.part { display: inline-block; position: absolute; width: 8px; height: 8px; text-align: end }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    for ([_]struct { []const u8, f32 }{
        .{ "", 5 },
        .{ ".block { text-align: center }", 55 },
        .{ ".block { text-align: end }", 105 },
        .{ ".block { text-align: justify }", 5 },
        .{ ".block { text-align: center } .part { display: block }", 5 },
        .{ ".block { direction: rtl }", 97 },
        .{ ".block { direction: rtl; text-align: center }", 47 },
        .{ ".block { direction: rtl; text-align: left }", -3 },
        .{ ".block { text-align: center } .part:hover { width: 10px }", 55 },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case[0]});
        try testing.expectEqual(case[1], examples.rect(&window, .named("part")).x);
        if (std.mem.find(u8, case[0], ":hover") == null) continue;
        try window.dispatch(.{ .pointer_move = .{ .x = 58, .y = 8 } });
        try window.frame();
        const rect = examples.rect(&window, .named("part"));
        try testing.expectEqual(.{ 55, 10 }, .{ rect.x, rect.w });
    }
}

test "an absolute box takes the inline blocks of its lines wherever it stands in its view (CSS 2.2 §9.2.4)" {
    const Page = struct {
        pub const Props = struct { before: usize };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .classes = examples.classes(&.{"root"}) });
            defer ui.close(root);
            for (0..props.before) |i| ui.close(ui.open(.{ .id = .index(i) }));
            const p = ui.openParagraph(.{ .id = .named("lines"), .classes = examples.classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(p);
            part(ui, "first", "part");
            part(ui, "out", "out");
            part(ui, "last", "part");
        }

        fn part(ui: *Ui, comptime name: []const u8, comptime class: []const u8) void {
            const node = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{class}) });
            defer ui.close(node);
            // Not a leaf, which another function places.
            ui.close(ui.open(.{}));
        }
    };
    const sheet =
        \\.root { display: block; position: relative; width: 100px; height: 100px }
        \\.lines { position: absolute; top: 10px; left: 10px; font-size: 10px; line-height: 20px }
        \\.part, .out { display: inline-block; width: 8px; height: 8px }
        \\.out { position: absolute; top: 4px; left: 40px }
        \\
    ;
    for (0..8) |before| {
        errdefer std.log.err("after {d} boxes", .{before});
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .before = before }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(16, examples.rect(&window, .named("lines")).w);
        inline for (.{ "first", "last", "out" }, .{ 10, 18, 50 }) |name, x| {
            const rect = examples.rect(&window, .named(name));
            try testing.expectEqual(.{ x, 8, 8 }, .{ rect.x, rect.w, rect.h });
        }
    }
}

test "`margin-trim` cuts the margins that adjoin the edges of a block container, and those that collapse with them (css-box-4 §margin-trim)" {
    const root = comptime box("root", &.{
        box("trims", &.{
            box("float", &.{}),
            box("first", &.{ box("empty", &.{}), box("content", &.{}) }),
            box("out", &.{}),
            box("last", &.{box("content", &.{})}),
            box("empty", &.{}),
            box("out", &.{}),
        }),
        box("after", &.{}),
    });
    const plain =
        \\.root, .trims, .first, .last, .empty { display: block }
        \\.root { width: 100px }
        \\.trims { margin: 3px 0 5px }
        \\.first { margin-top: 10px }
        \\.empty { margin: 30px 0 40px }
        \\.content { display: block; height: 20px; margin: 15px 0 16px }
        \\.last { margin-bottom: 20px }
        \\.float { float: left; width: 0; height: 0; margin-top: 7px }
        \\.out { display: block; position: absolute; width: 5px; height: 5px }
        \\.after { display: block; height: 10px }
        \\
    ;
    var window = try examples.open(&root, plain);
    defer window.deinit();
    const Case = struct { sheet: []const u8, content: f32, trims: [2]f32, after: f32, out: f32 };
    for ([_]Case{
        // The margins of 40 at both edges collapse with those outside.
        .{ .sheet = "", .content = 40, .trims = .{ 40, 56 }, .after = 136, .out = 136 },
        .{ .sheet = ".trims { margin-trim: block-start }", .content = 3, .trims = .{ 3, 56 }, .after = 99, .out = 99 },
        .{ .sheet = ".trims { margin-trim: block-end }", .content = 40, .trims = .{ 40, 56 }, .after = 101, .out = 96 },
        .{ .sheet = ".trims { margin-trim: block }", .content = 3, .trims = .{ 3, 56 }, .after = 64, .out = 59 },
        // A border or a height that keeps a child's margins in keeps them whole.
        .{ .sheet = ".trims { margin-trim: block } .first { padding-top: 1px }", .content = 44, .trims = .{ 3, 97 }, .after = 105, .out = 100 },
        .{ .sheet = ".trims { margin-trim: block } .last { padding-bottom: 1px }", .content = 3, .trims = .{ 3, 73 }, .after = 81, .out = 76 },
        .{ .sheet = ".trims { margin-trim: block; padding: 2px 0 }", .content = 5, .trims = .{ 3, 60 }, .after = 68, .out = 61 },
        .{ .sheet = ".trims { margin-trim: block; display: flex; flex-direction: column }", .content = 60, .trims = .{ 3, 234 }, .after = 242, .out = 3 },
        .{ .sheet = ".trims { margin-trim: none }", .content = 40, .trims = .{ 40, 56 }, .after = 136, .out = 136 },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case.sheet });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case.sheet});
        const trims = examples.rect(&window, .named("trims"));
        const rects = window.core.views.items(.tape)[Core.root].nodes.items(.rect);
        const first = examples.find(&window, .named("first"));
        errdefer std.log.err("content {d}, trims {d} {d}, after {d}, out {d}", .{ rects[first + 2].y, trims.y, trims.h, examples.rect(&window, .named("after")).y, rects[examples.find(&window, .named("after")) - 1].y });
        try testing.expectEqual(case.content, rects[first + 2].y);
        try testing.expectEqual(case.trims, .{ trims.y, trims.h });
        try testing.expectEqual(case.after, examples.rect(&window, .named("after")).y);
        try testing.expectEqual(case.out, rects[examples.find(&window, .named("after")) - 1].y);
    }
}

test "the captions of a table are part of the box that a line, a float and an inset place (CSS 2.2 §17.4)" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"p"}) }, .is_paragraph = true, .children = &.{
        .{ .box = .{ .id = .named("table"), .classes = examples.classes(&.{"table"}) }, .children = &.{
            .{ .box = .{ .id = .named("caption"), .classes = examples.classes(&.{"caption"}) } },
            .{ .box = .{ .classes = examples.classes(&.{"row"}) }, .children = &.{
                .{ .box = .{ .classes = examples.classes(&.{"cell"}) } },
            } },
        } },
        .{ .box = .{ .id = .named("after"), .classes = examples.classes(&.{"after"}) } },
    } };
    const sheet =
        \\.p { display: block; position: relative; width: 30px; font-size: 1px; line-height: 0 }
        \\.caption { display: table-caption; height: 8px } .row { display: table-row } .cell { display: table-cell; width: 30px; height: 20.5px }
        \\.after { display: inline-block; vertical-align: top; width: 30px; height: 5px }
    ;
    const Case = struct { sheet: []const u8, table: f32, caption: f32, after: f32 };
    for ([_]Case{
        .{ .sheet = sheet ++ ".table { display: inline-table; vertical-align: top }", .table = 8, .caption = 0, .after = 29 },
        .{ .sheet = sheet ++ ".table { display: inline-table; vertical-align: top; caption-side: bottom }", .table = 0, .caption = 21, .after = 29 },
        .{ .sheet = sheet ++ ".table { display: table; float: left }", .table = 8, .caption = 0, .after = 29 },
        .{ .sheet = sheet ++ ".table { display: table; position: absolute; top: 10px }", .table = 18, .caption = 10, .after = 0 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.sheet[sheet.len..]});
        var window = try examples.open(&root, case.sheet);
        defer window.deinit();
        const top = examples.rect(&window, .named("table"));
        try testing.expectEqual(case.table, top.y);
        try testing.expect(@abs(top.h - 20.5) <= 0.5);
        try testing.expectEqual(case.caption, examples.rect(&window, .named("caption")).y);
        try testing.expectEqual(case.after, examples.rect(&window, .named("after")).y);
    }
}

test "an element of `display: contents` paints no shadow and no outline, and its children keep their own (css-display-3 §2.5)" {
    const root = comptime box("root", &.{box("none", &.{box("child", &.{})})});
    var window = try examples.open(&root, ".none { display: contents; box-shadow: 0 0 0 4px #ff0000, 0 0 0 8px #ff0000; outline: 2px solid #ff0000 } .child { height: 20px; box-shadow: 0 0 0 4px #0000ff }");
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var shadows: usize = 0;
    for (records) |record| {
        for ([_]geometry.Color{ record.color, record.border_color }) |color| try testing.expect(!std.meta.eql(color, geometry.Color.rgb(0xff0000)));
        shadows += @intFromBool(record.kind == .shadow);
    }
    try testing.expectEqual(1, shadows);
}

test "a float around inline blocks takes the width that their content comes to, whatever width it had (CSS 2.2 §10.3.5)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .id = .named("outer"), .classes = examples.classes(&.{"outer"}) });
            defer ui.close(outer);
            const p = ui.openParagraph(.{ .id = .named("lines"), .classes = examples.classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(p);
            inline for (.{ "first", "second" }) |name| {
                const part = ui.open(.{ .id = .named(name), .classes = examples.classes(&.{ "part", name }) });
                defer ui.close(part);
                const inner = ui.openParagraph(.{ .classes = examples.classes(&.{"inner"}) }, .{});
                defer ui.closeParagraph(inner);
                ui.write("a", .{});
                inline for (0..2) |_| {
                    const chip = ui.open(.{ .classes = examples.classes(&.{"chip"}) });
                    ui.close(chip);
                    ui.write("b", .{});
                }
            }
        }
    };
    const plain =
        \\.outer { display: block; float: left }
        \\.lines, .inner { display: block; font-size: 10px; line-height: 10px }
        \\.part { display: inline-block }
        \\.chip { display: inline-block; width: 10px; height: 10px }
        \\
    ;
    const alone = plain ++ ".second { display: none } ";
    const floating = plain ++ ".first { display: none } .second { float: left } ";
    for ([_]struct { [:0]const u8, [:0]const u8, f32 }{
        .{ plain, plain ++ ".chip { width: 30px }", 150 },
        .{ alone, alone ++ ".chip { width: 30px }", 75 },
        .{ alone ++ ".outer { max-width: 20px }", alone, 35 },
        .{ floating, floating ++ ".chip { width: 30px }", 75 },
        .{ floating ++ ".outer { max-width: 20px }", floating, 35 },
    }) |case| {
        const before, const sheet, const width = case;
        errdefer std.debug.print("{s}\n-> {s}\n", .{ before[plain.len..], sheet[plain.len..] });
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = before });
        defer window.deinit();
        try window.frame();
        try testing.expect(examples.rect(&window, .named("outer")).w < width);
        try window.setSheet(sheet, null);
        try window.frame();
        try testing.expectEqual(width, examples.rect(&window, .named("outer")).w);
        // Each part is as high as one line.
        try testing.expectEqual(13, examples.rect(&window, .named("outer")).h);
    }
}

test "the line height of the box around an element of `display: contents` holds for its text (css-display-3 §2.5)" {
    const root: Element = .{ .box = .{ .id = .named("p"), .classes = examples.classes(&.{"p"}) }, .is_paragraph = true, .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{"span"}) }, .text = "a" },
        .{ .box = .{ .classes = examples.classes(&.{ "span", "tall" }) }, .text = "b" },
    }, .text = "c" };
    const p = ".p { display: block; font-size: 10px; line-height: 30px } ";
    const Case = struct { sheet: []const u8, height: f32 };
    for ([_]Case{
        .{ .sheet = p ++ ".span { display: contents } .tall { line-height: 80px; font-size: 20px }", .height = 30 },
        .{ .sheet = p ++ ".span { display: inline } .tall { line-height: 80px }", .height = 80 },
    }) |case| {
        var window = try examples.open(&root, case.sheet);
        defer window.deinit();
        try testing.expectEqual(case.height, examples.rect(&window, .named("p")).h);
    }
}

test "a box as wide as its content is as wide as an inline block without the share of it that its width becomes (css-sizing-3 §5.2.1)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .id = .named("outer"), .classes = examples.classes(&.{"outer"}) }, .{});
            defer ui.closeParagraph(p);
            const part = ui.open(.{ .id = .named("part"), .classes = examples.classes(&.{"part"}) });
            defer ui.close(part);
            const inner = ui.open(.{ .classes = examples.classes(&.{"inner"}) });
            ui.close(inner);
        }
    };
    const plain =
        \\.outer { display: block; width: max-content }
        \\.part { display: inline-block; width: 200px; height: 10px }
        \\.inner { display: block; width: 200px; height: 10px }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    try window.frame();
    try window.setSheet(plain ++ ".part { width: 50% }", null);
    try window.frame();
    try testing.expectEqual(200, examples.rect(&window, .named("outer")).w);
    try testing.expectEqual(100, examples.rect(&window, .named("part")).w);
}

test "a table in a grid is no smaller than its cells, and its column makes room for them unless its minimum says otherwise (css-tables-3 §computing-the-table-width)" {
    const table = comptime box("table", &.{box("row", &.{box("cell", &.{box("held", &.{})})})});
    const root = comptime box("root", &.{ table, box("after", &.{}) });
    const plain =
        \\.root { display: grid; width: 60px; grid-template: 10px / 30px 20px }
        \\.table { display: table; border-spacing: 0 }
        \\.row { display: table-row }
        \\.cell { display: table-cell }
        \\.held { width: 50px; height: 20px }
        \\
    ;
    const Case = struct { sheet: []const u8, x: f32 = 0, after: f32 = 30 };
    for ([_]Case{
        .{ .sheet = "" },
        .{ .sheet = ".table { width: 20px; height: 5px }" },
        .{ .sheet = ".table { justify-self: center }", .x = -10 },
        .{ .sheet = ".table { justify-self: end; max-width: 20px; max-height: 5px }", .x = -20 },
        .{ .sheet = ".root { grid-template-columns: 1fr 1fr }", .after = 50 },
        .{ .sheet = ".root { grid-template-columns: 1fr 1fr } .table { max-width: 20px }", .after = 50 },
        .{ .sheet = ".root { grid-template-columns: 1fr 1fr } .table { min-width: 0 }" },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case.sheet });
        defer testing.allocator.free(sheet);
        errdefer std.log.err("{s}", .{case.sheet});
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectEqual(geometry.Rect{ .x = case.x, .y = 0, .w = 50, .h = 20 }, examples.rect(&window, .named("table")));
        try testing.expectEqual(case.after, examples.rect(&window, .named("after")).x);
    }
}

test "a line that runs out of its cell takes its view to the layers of CSS 2.2 Appendix E, which put it over the next cell" {
    const words: Element = comptime .{ .box = .{ .classes = examples.classes(&.{"cell"}) }, .is_paragraph = true, .text = "aaaaaaaa" };
    const root = comptime box("root", &.{box("table", &.{box("row", &.{ words, words })})});
    const plain =
        \\.root { display: block; font-size: 10px; line-height: 14px }
        \\.table { display: table; width: 40px }
        \\.row { display: table-row }
        \\.cell { display: table-cell }
        \\
    ;
    for ([_]struct { []const u8, bool }{
        // The columns are as wide as the words in them.
        .{ "", false },
        .{ ".table { table-layout: fixed }", true },
        .{ ".table { table-layout: fixed; width: 200px }", false },
        .{ ".table { table-layout: fixed } .cell { overflow: hidden }", false },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try testing.expectEqual(case[1], isLayered(&window));
    }
}

test "a line that ends in an ellipsis is as wide at the least as all of it, since text-overflow changes no layout (css-overflow-4 §4.1)" {
    const line: Element = comptime .{ .box = .{ .id = .named("line"), .classes = examples.classes(&.{"line"}) }, .is_paragraph = true, .text = "aaaa bbbb cccc" };
    const root = comptime box("root", &.{ box("item", &.{line}), box("after", &.{}) });
    const plain =
        \\.root { display: flex; width: 80px; font-size: 10px; line-height: 14px }
        \\.item { display: block }
        \\.line { display: block; white-space: nowrap; overflow: hidden }
        \\.after { width: 10px; height: 10px; flex: none }
        \\
    ;
    const ellipsis = ".line { text-overflow: ellipsis }";
    for ([_][]const u8{ "", ".item { width: min-content; flex: none }", ".line { width: min-content }" }) |case| {
        var widths: [2]f32 = undefined;
        for (&widths, [_][]const u8{ "", ellipsis }) |*width, last| {
            const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case, last });
            defer testing.allocator.free(sheet);
            var window = try examples.open(&root, sheet);
            defer window.deinit();
            width.* = examples.rect(&window, .named("line")).w;
        }
        errdefer std.log.err("{s}", .{case});
        try testing.expectEqual(70, widths[0]);
        try testing.expectEqual(widths[0], widths[1]);
    }
    // A line that shrinks by itself still ends in one.
    var window = try examples.open(&root, plain ++ ellipsis ++ ".item { min-width: 0; flex: 1 }");
    defer window.deinit();
    try testing.expectEqual(70, examples.rect(&window, .named("line")).w);
}
