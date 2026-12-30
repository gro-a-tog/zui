//! Tests that a window whose page changed shows what a new window of the page
//! as it then is shows, where a change reaches elements that declare what they
//! declared before.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const geometry = @import("../../geometry.zig");
const Rect = geometry.Rect;
const scene = @import("../../scene.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

const Page = struct {
    pub const Props = struct { declare: *const fn (ui: *Ui, is_changed: bool) void, is_changed: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        props.declare(ui, props.is_changed.*);
    }
};

/// Fails unless a window that `sheet` styles draws what `declare` declares
/// after the change as a new window of it does, and so once it is undone.
fn expectRenewed(sheet: []const u8, declare: *const fn (ui: *Ui, is_changed: bool) void) !void {
    const gpa = testing.allocator;
    var is_changed = false;
    const props: Page.Props = .{ .declare = declare, .is_changed = &is_changed };
    var window: TestWindow = try .init(gpa, testing.io, Page, props, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for ([_]bool{ true, false }) |change| {
        errdefer std.debug.print("{s}\n", .{if (change) "changed" else "undone"});
        is_changed = change;
        window.invalidate();
        try window.frame();
        var renewed: TestWindow = try .init(gpa, testing.io, Page, props, .{ .sheet = sheet });
        defer renewed.deinit();
        try renewed.frame();
        try expectSameRecords(&renewed, &window);
    }
}

pub fn expectSameRecords(renewed: *TestWindow, window: *TestWindow) !void {
    const gpa = testing.allocator;
    const expected = try renewed.renderer.records(gpa);
    defer gpa.free(expected);
    const found = try window.renderer.records(gpa);
    defer gpa.free(found);
    try expectSame(expected, found);
    // What the planes of the first view hold.
    try expectSame(heldBy(&renewed.core), heldBy(&window.core));
    try expectSameTexts(&renewed.core, &window.core, Core.root, Core.root);
    const tapes = [_]*const Tape{ &renewed.core.views.items(.tape)[0], &window.core.views.items(.tape)[0] };
    for (0..tapes[0].declaredParagraphs().len) |i| {
        const places = [_]geometry.Point{ placeOf(tapes[0], i), placeOf(tapes[1], i) };
        try testing.expectApproxEqAbs(places[0].x, places[1].x, 1e-3);
        try testing.expectApproxEqAbs(places[0].y, places[1].y, 1e-3);
    }
}

fn expectSame(expected: []const scene.Record, found: []const scene.Record) !void {
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |a, b| switch (a.kind) {
        // A window that drew other glyphs before keeps them in its atlas, and
        // these elsewhere.
        .glyph, .image => {
            try testing.expectEqual(a.kind, b.kind);
            try testing.expectEqual(a.rect, b.rect);
            try testing.expectEqual(a.color, b.color);
        },
        .quad, .shadow, .gradient => if (a.contextIndex() == null) try testing.expectEqual(a, b) else {
            // Its stamp counts what the window has drawn.
            try testing.expectEqual(a.contextIndex(), b.contextIndex());
            try testing.expectEqual(a.rect, b.rect);
        },
    };
}

/// The records that the planes of the first view of `core` hold.
fn heldBy(core: *const Core) []const scene.Record {
    const index = core.views.items(.segment)[Core.root];
    if (index >= core.scene.spatial.items.len) return &.{};
    const held = core.scene.spatial.items[index].segment;
    return if (held == scene.Plane.none) &.{} else core.scene.segments.items[held].records.items;
}

/// Where the content of paragraph `i` of `tape` stands. Its corner counts from
/// a device pixel on either side of it, and its anchor stands on the nearest.
fn placeOf(tape: *const Tape, i: usize) geometry.Point {
    const anchor = tape.nodes.items(.rect)[tape.declaredParagraphs()[i].node + 1];
    const kept = &tape.paragraphScratch().?.kept.items[i];
    const corner = kept.corner.offset();
    const rounded = kept.placed.items[0];
    return .{ .x = anchor.x - rounded.x + corner.x, .y = anchor.y - rounded.y + corner.y };
}

/// Fails unless view `row` of `core` and the views inside it show the texts
/// that view `expected_row` of `expected` and those inside it show.
fn expectSameTexts(expected: *const Core, core: *const Core, expected_row: u32, row: u32) !void {
    const tapes = [_]*const Tape{ &expected.views.items(.tape)[expected_row], &core.views.items(.tape)[row] };
    try testing.expectEqual(tapes[0].texts.items.len, tapes[1].texts.items.len);
    for (tapes[0].texts.items, tapes[1].texts.items) |a, b| try testing.expectEqualStrings(tapes[0].textBytes(a), tapes[1].textBytes(b));
    const inside = core.views.items(.children)[row].items;
    for (expected.views.items(.children)[expected_row].items) |mounted| {
        const slot = expected.views.items(.slot)[mounted];
        const same = for (inside) |child| {
            if (core.views.items(.slot)[child] == slot) break child;
        } else return error.TestExpectedView;
        try expectSameTexts(expected, core, mounted, same);
    }
}

fn quoted(ui: *Ui, box: style.Box) void {
    const around = ui.open(box);
    defer ui.close(around);
    const quote = ui.open(.{ .classes = classesOf(&.{"quoted"}) });
    defer ui.close(quote);
    ui.write("a", .{});
}

test "a change of quotes reaches the quotes inside (css-content-3 §quotes)" {
    try expectRenewed(
        \\.quoted::before { content: open-quote }
        \\.quoted::after { content: close-quote }
        \\.page { quotes: "<" ">" }
        \\.other { quotes: "[[" "]]" }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            quoted(ui, .{ .classes = if (is_changed) classesOf(&.{"other"}) else classesOf(&.{"page"}) });
        }
    }.declare);
}

test "a change of language reaches the quotes inside (css-content-3 §quotes)" {
    try expectRenewed(
        \\.quoted::before { content: open-quote }
        \\.quoted::after { content: close-quote }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            quoted(ui, .{ .attributes = &.{.{ .name = .named("lang"), .value = if (is_changed) "fr" else "en" }} });
        }
    }.declare);
}

test "a paragraph stands on its pixel where one of a box on a line stood before it" {
    try expectRenewed(
        \\.start { padding-left: 0.25px }
        \\.inside { display: inline-block }
        \\.beside { position: absolute }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            {
                const around = ui.openParagraph(.{ .width = .fill }, .{});
                defer ui.closeParagraph(around);
                const start = ui.open(.{ .classes = classesOf(&.{"start"}) });
                defer ui.close(start);
                ui.write("a", .{});
                if (!is_changed) {
                    const inside = ui.openParagraph(.{ .classes = classesOf(&.{"inside"}) }, .{});
                    defer ui.closeParagraph(inside);
                    ui.write("b", .{});
                }
            }
            const beside = ui.openParagraph(.{ .classes = classesOf(&.{"beside"}) }, .{});
            defer ui.closeParagraph(beside);
            ui.write("c", .{});
        }
    }.declare);
}

test "a word stands on the baseline of a cell beside it wherever its paragraph moves (CSS 2.2 §17.5.3)" {
    const Declare = struct {
        fn beside(ui: *Ui, is_changed: bool) void {
            const page = ui.open(.{ .display = .block, .width = .fill });
            defer ui.close(page);
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{"above"}) else classesOf(&.{ "above", "gone" }) }));
            const paragraph = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("a", .{});
            const table = ui.open(.{ .classes = classesOf(&.{"table"}) });
            defer ui.close(table);
            const cell = ui.openParagraph(.{ .classes = classesOf(&.{"cell"}) }, .{});
            defer ui.closeParagraph(cell);
            ui.write("b", .{});
        }
    };
    // The room over the line of the cell is whole at one height and half a
    // pixel more at the other.
    for ([_][]const u8{ "31px", "32px" }) |height| {
        var buffer: [256]u8 = undefined;
        try expectRenewed(try std.mem.print(&buffer,
            \\.above {{ display: block; height: 20.6px }}
            \\.gone {{ display: none }}
            \\.table {{ display: inline-table; height: {s} }}
            \\.cell {{ display: table-cell; vertical-align: middle }}
        , .{height}), Declare.beside);
    }
}

/// A list in a view of its own, which declares the same after a change around
/// it.
const List = struct {
    pub const Props = struct {};

    pub fn render(_: *List, ui: *Ui, _: Props) !void {
        const item = ui.openParagraph(.{ .classes = classesOf(&.{"item"}), .width = .fill }, .{});
        defer ui.closeParagraph(item);
        ui.write("a", .{});
    }
};

test "a change of the list style reaches the markers of a view mounted inside (css-lists-3 §2)" {
    const Declare = struct {
        fn around(ui: *Ui, is_changed: bool) void {
            const page = ui.open(.{ .classes = if (is_changed) classesOf(&.{"numbered"}) else &.{} });
            defer ui.close(page);
            _ = ui.mount(List, .{}, .{});
        }

        fn slot(ui: *Ui, is_changed: bool) void {
            _ = ui.mount(List, .{}, .{ .classes = if (is_changed) classesOf(&.{"numbered"}) else &.{} });
        }

        fn takenAway(ui: *Ui, is_changed: bool) void {
            around(ui, !is_changed);
        }
    };
    for ([_][]const u8{
        ".item { display: list-item } .numbered { list-style-type: decimal }",
        ".item { display: list-item } .numbered { list-style-position: inside }",
    }) |sheet| {
        try expectRenewed(sheet, Declare.around);
        try expectRenewed(sheet, Declare.slot);
        try expectRenewed(sheet, Declare.takenAway);
    }
}

test "the items of a list that are views count in their order after one leaves, comes or moves (css-lists-3 §4)" {
    const Declare = struct {
        fn items(ui: *Ui, ids: []const u32) void {
            const list = ui.open(.{ .classes = classesOf(&.{"list"}) });
            defer ui.close(list);
            for (ids) |id| _ = ui.mount(List, .{}, .{ .id = .index(id) });
        }

        fn shorter(ui: *Ui, is_changed: bool) void {
            items(ui, if (is_changed) &.{ 1, 2 } else &.{ 0, 1, 2 });
        }

        fn longer(ui: *Ui, is_changed: bool) void {
            items(ui, if (is_changed) &.{ 0, 1, 2 } else &.{ 1, 2 });
        }

        fn swapped(ui: *Ui, is_changed: bool) void {
            items(ui, if (is_changed) &.{ 1, 0 } else &.{ 0, 1 });
        }

        fn around(ui: *Ui, is_changed: bool) void {
            const list = ui.open(.{ .classes = classesOf(&.{"list"}) });
            defer ui.close(list);
            if (is_changed) _ = ui.mount(List, .{}, .{ .id = .named("first") }) else ui.close(ui.open(.{}));
            {
                const item = ui.openParagraph(.{ .classes = classesOf(&.{"item"}) }, .{});
                defer ui.closeParagraph(item);
                ui.write("b", .{});
            }
            if (!is_changed) _ = ui.mount(List, .{}, .{ .id = .named("first") });
        }
    };
    const sheet = ".list { counter-reset: list-item } .item { display: list-item; list-style-type: decimal }";
    try expectRenewed(sheet, Declare.shorter);
    try expectRenewed(sheet, Declare.longer);
    try expectRenewed(sheet, Declare.swapped);
    try expectRenewed(sheet, Declare.around);
}

/// A view of the item of a list, of none or of a text, by `stage`.
const Following = struct {
    pub const Props = struct { stage: *const u32 };

    pub fn render(_: *Following, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        switch (props.stage.*) {
            0 => _ = ui.mount(List, .{}, .{ .id = .named("list") }),
            1 => {},
            else => _ = ui.mount(Text, .{}, .{ .id = .named("text") }),
        }
    }

    const Text = struct {
        pub const Props = struct {};

        pub fn render(_: *Text, ui: *Ui, _: Text.Props) !void {
            const box = ui.open(.{});
            defer ui.close(box);
            // As many elements before the text as before the marker's.
            ui.close(ui.open(.{}));
            const inner = ui.open(.{});
            defer ui.close(inner);
            ui.write("words", .{});
        }
    };
};

test "a view shows its text where a view with a marker stood before (css-lists-3 §3.1)" {
    var stage: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Following, .{ .stage = &stage }, .{ .sheet = ".item { display: list-item; list-style-type: disc }" });
    defer window.deinit();
    for (0..3) |at| {
        stage = @intCast(at);
        window.invalidate();
        try window.frame();
    }
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(5, records.len);
    for (records) |record| try testing.expectEqual(.glyph, record.kind);
}

test "a text shows once its item is none by a new sheet or by no sheet (css-lists-3 §2.1)" {
    const Item = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: @This().Props) !void {
            const item = ui.openParagraph(.{ .classes = classesOf(&.{"item"}), .width = .fill }, .{});
            defer ui.closeParagraph(item);
            for (0..3) |_| ui.write("a", .{});
        }
    };
    for ([_]?[]const u8{ ".item { color: red }", null }) |sheet| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Item, .{}, .{ .sheet = ".item { display: list-item; list-style-type: disc }" });
        defer window.deinit();
        try window.frame();
        try window.setSheet(sheet, null);
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(3, records.len);
        for (records) |record| try testing.expectEqual(.glyph, record.kind);
    }
}

test "a reversed list starts at the number of its items after any change (css-lists-3 §4.4.2)" {
    const Declare = struct {
        fn items(ui: *Ui, count: usize) void {
            for (0..count) |_| ui.close(ui.open(.{ .classes = classesOf(&.{"item"}) }));
        }

        fn shorter(ui: *Ui, is_changed: bool) void {
            const list = ui.open(.{ .classes = classesOf(&.{"list"}) });
            defer ui.close(list);
            items(ui, if (is_changed) 2 else 3);
        }

        fn later(ui: *Ui, is_changed: bool) void {
            if (is_changed) ui.close(ui.open(.{}));
            const list = ui.open(.{ .classes = classesOf(&.{"list"}) });
            defer ui.close(list);
            items(ui, if (is_changed) 4 else 3);
        }
    };
    const sheet = ".list { counter-reset: reversed(list-item) } .item { display: list-item; list-style-type: decimal }";
    try expectRenewed(sheet, Declare.shorter);
    try expectRenewed(sheet, Declare.later);
}

/// A line with a box of the display `before`, and `after` once it changed.
fn Boxed(comptime before: []const u8, comptime after: []const u8) type {
    return struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("a", .{});
            const box = ui.open(.{ .classes = if (is_changed) classesOf(&.{after}) else classesOf(&.{before}) });
            ui.write("bcd", .{});
            ui.close(box);
            ui.write("e", .{});
        }
    };
}

test "a box of a line that a change gives another display takes that display's place (css-display-3 §2)" {
    const displays = [_][]const u8{ "inline", "none", "contents", "atomic", "block", "float", "out" };
    inline for (displays) |before| inline for (displays) |after| try expectRenewed(
        \\.inline { display: inline }
        \\.none { display: none }
        \\.contents { display: contents }
        \\.atomic { display: inline-block }
        \\.block { display: block }
        \\.float { float: left }
        \\.out { position: absolute }
    , Boxed(before, after).declare);
}

test "a line makes no room for a float that has no box (css-display-3 §2.5)" {
    const Declare = struct {
        fn page(ui: *Ui, is_changed: bool) void {
            const lines = ui.openParagraph(.{ .width = .{ .fit = .{} } }, .{});
            defer ui.closeParagraph(lines);
            ui.write("a", .{});
            const float = ui.open(.{ .classes = if (is_changed) classesOf(&.{ "float", "none" }) else classesOf(&.{"float"}) });
            ui.write("bcd", .{});
            ui.close(float);
        }

        fn bare(ui: *Ui, _: bool) void {
            const lines = ui.openParagraph(.{ .width = .{ .fit = .{} } }, .{});
            defer ui.closeParagraph(lines);
            ui.write("a", .{});
        }

        fn width(declare: *const fn (_: *Ui, _: bool) void) !f32 {
            var is_changed = true;
            var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .declare = declare, .is_changed = &is_changed }, .{ .sheet = sheet });
            defer window.deinit();
            try window.frame();
            return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[1].w;
        }

        const sheet = ".float { float: left } .none { display: none }";
    };
    try testing.expectEqual(try Declare.width(Declare.bare), try Declare.width(Declare.page));
    try expectRenewed(Declare.sheet, Declare.page);
}

/// A line in a query container 300 wide, in which a rule for a wide one shows
/// a box.
const Queried = struct {
    pub const Props = struct {};

    pub fn render(_: *Queried, ui: *Ui, _: Props) !void {
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(paragraph);
        const outer = ui.open(.{});
        defer ui.close(outer);
        const shown = ui.open(.{ .classes = classesOf(&.{"shown"}) });
        defer ui.close(shown);
        ui.write("abc", .{});
    }
};

test "a box that a container query shows takes its place in its line (css-conditional-5 §container-rule)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Queried, .{}, .{ .sheet =
        \\.around { container-type: inline-size; width: 300px }
        \\.shown { display: none }
        \\@container (min-width: 200px) { .shown { display: inline } }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(3, records.len);
}

test "a box of a line takes its share of the width that its paragraph shrinks to, whatever width that had (CSS 2.2 §10.3.5)" {
    const Declare = struct {
        fn page(ui: *Ui, is_changed: bool) void {
            const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
            defer ui.close(around);
            const lines = ui.openParagraph(.{ .classes = if (is_changed) &.{} else classesOf(&.{"wide"}) }, .{});
            defer ui.closeParagraph(lines);
            const part = ui.open(.{ .classes = classesOf(&.{"part"}) });
            defer ui.close(part);
            const inside = ui.open(.{ .classes = classesOf(&.{"inside"}) });
            ui.close(inside);
        }
    };
    const plain =
        \\.wide { width: 100px }
        \\.part { display: inline-block; height: 10px; background: green }
        \\.inside { width: 20px; height: 5px; background: blue }
        \\
    ;
    inline for (.{ "float: left", "display: flex", "position: absolute", "display: inline-block", "width: max-content" }) |around| {
        inline for (.{ "width: 50%", "width: calc(50% + 4px)", "min-width: 60%", "max-width: 60%", "margin-left: 10%", "padding-right: 10%", "width: 60%; float: left" }) |share| {
            errdefer std.debug.print("{s} around {s}\n", .{ around, share });
            try expectRenewed(plain ++ ".around { " ++ around ++ " } .part { " ++ share ++ " }", Declare.page);
        }
    }
}

test "a box out of flow on a line of spaces alone stands past no float after any change (CSS 2.2 §9.4.2, §10.6.4)" {
    try expectRenewed(
        \\.page, .lines { display: block; white-space: normal }
        \\.around { display: inline }
        \\.out { display: block; position: absolute; width: 10px; height: 10px; background: green }
        \\.float { float: left; width: 5px; height: 20px }
        \\.tall { display: block; height: 30px }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const page = ui.open(.{ .classes = classesOf(&.{"page"}) });
            defer ui.close(page);
            {
                const lines = ui.openParagraph(.{ .classes = classesOf(&.{"lines"}) }, .{});
                defer ui.closeParagraph(lines);
                ui.close(ui.open(.{ .classes = classesOf(&.{"out"}) }));
                ui.write(" ", .{});
                const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
                defer ui.close(around);
                ui.close(ui.open(.{ .classes = classesOf(&.{"float"}) }));
            }
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{"tall"}) else &.{} }));
        }
    }.declare);
}

test "a box that stood beside its anchor goes into the flow (css-anchor-position-1 §3.1)" {
    try expectRenewed(
        \\.out { position: absolute }
        \\.beside { position-area: bottom; width: 10px; height: 10px; background: green }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{"beside"}) else classesOf(&.{ "beside", "out" }) }));
        }
    }.declare);
}

test "a box follows its anchor in a scroll container after one that did goes (css-anchor-position-1 §3.3)" {
    try expectRenewed(
        \\.page { position: relative }
        \\.scroller { overflow: scroll; width: 50px; height: 50px }
        \\.anchor { anchor-name: --a; width: 10px; height: 100px }
        \\.beside { position: absolute; position-anchor: --a; position-area: right; width: 10px; height: 10px; background: green }
        \\.gone { display: none }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const page = ui.open(.{ .classes = classesOf(&.{"page"}) });
            defer ui.close(page);
            {
                const scroller = ui.open(.{ .classes = classesOf(&.{"scroller"}) });
                defer ui.close(scroller);
                ui.close(ui.open(.{ .classes = classesOf(&.{"anchor"}) }));
            }
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{ "beside", "gone" }) else classesOf(&.{"beside"}) }));
            ui.close(ui.open(.{ .classes = classesOf(&.{"beside"}) }));
        }
    }.declare);
}

test "the lines of an orthogonal box in a view fill the window after it changes size (css-writing-modes-4 §7.3.1)" {
    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = classesOf(&.{"block"}) });
            defer ui.close(root);
            const down = ui.openParagraph(.{ .classes = classesOf(&.{ "block", "down" }) }, .{});
            defer ui.closeParagraph(down);
            ui.write("a a a a a a a a a a a a a a a a a a a a a a a a a a a a a a", .{});
        }
    };
    const Outer = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = classesOf(&.{"block"}) });
            defer ui.close(root);
            _ = ui.mount(Inner, .{}, .{ .classes = classesOf(&.{"block"}) });
        }
    };
    const gpa = testing.allocator;
    const sheet = ".block { display: block } .down { writing-mode: vertical-rl }";
    var window: TestWindow = try .init(gpa, testing.io, Outer, .{}, .{ .sheet = sheet, .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    for ([_]geometry.Size{ .{ .w = 400, .h = 100 }, .{ .w = 400, .h = 200 } }) |size| {
        try window.dispatch(.{ .resize = .{ .size = size, .scale = 1 } });
        try window.frame();
        var renewed: TestWindow = try .init(gpa, testing.io, Outer, .{}, .{ .sheet = sheet, .size = size });
        defer renewed.deinit();
        try renewed.frame();
        // The box of the text is the second element of the view inside.
        const down = renewed.core.tapeOf(1).nodes.items(.rect)[1];
        try testing.expect(down.h > size.h / 2 and down.h <= size.h);
        for ([_]u32{ 0, 1 }) |row| try testing.expectEqualSlices(Rect, renewed.core.tapeOf(row).nodes.items(.rect), window.core.tapeOf(row).nodes.items(.rect));
    }
}

/// A scroll container and what it holds, `before` and `after` a change.
fn Scrolled(comptime before: []const []const u8, comptime after: []const []const u8) type {
    return struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const container = ui.open(.{ .classes = if (is_changed) classesOf(after) else classesOf(before) });
            defer ui.close(container);
            ui.close(ui.open(.{ .classes = classesOf(&.{"inside"}) }));
        }
    };
}

test "a scroll container shows its start after its writing mode changes or it scrolls again (css-overflow-3 §scroll-origin-position)" {
    const vertical: []const []const u8 = &.{ "scroller", "vertical" };
    const horizontal: []const []const u8 = &.{"scroller"};
    const sheet =
        \\.scroller, .plain { display: block; width: 100px; height: 100px }
        \\.scroller { overflow: auto }
        \\.vertical { writing-mode: vertical-rl }
        \\.inside { display: block; width: 300px; height: 40px; background: green }
    ;
    const states = [_][]const []const u8{ vertical, horizontal, &.{"plain"}, &.{ "plain", "vertical" } };
    inline for (states, 0..) |before, i| inline for (states[i + 1 ..]) |after| {
        errdefer std.debug.print("{s} and {s}\n", .{ before[before.len - 1], after[after.len - 1] });
        try expectRenewed(sheet, Scrolled(before, after).declare);
        try expectRenewed(sheet, Scrolled(after, before).declare);
    };
}

test "a paragraph shows its text where one with a floating first letter stood before it (css-pseudo-4 §2.2)" {
    const Declare = struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            for (0..if (is_changed) 2 else 1) |_| {
                const plain = ui.openParagraph(.{ .width = .fill }, .{});
                defer ui.closeParagraph(plain);
                ui.write("words", .{});
            }
            const lettered = ui.openParagraph(.{ .classes = classesOf(&.{"lettered"}), .width = .fill }, .{});
            defer ui.closeParagraph(lettered);
            ui.write("a", .{});
        }
    };
    try expectRenewed(".lettered { font-size: 50px } .lettered::first-letter { float: left }", Declare.declare);
}

test "a vertical scroll container in a view shows its start after the view went and came back (css-overflow-3 §scroll-origin-position)" {
    const Scroller = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: @This().Props) !void {
            Scrolled(&.{"scroller"}, &.{}).declare(ui, false);
        }
    };
    const Declare = struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            if (!is_changed) _ = ui.mount(Scroller, .{}, .{ .id = .named("view") });
        }
    };
    try expectRenewed(
        \\.scroller { display: block; width: 100px; height: 100px; overflow: auto; writing-mode: vertical-rl }
        \\.inside { display: block; width: 300px; height: 40px; background: green }
    , Declare.declare);
}

test "the columns of a cell with a height take what their content needs, whatever they held before (css-multicol-1 §7, CSS 2.2 §17.5.3)" {
    try expectRenewed(
        \\.cell { display: table-cell; column-count: 2; column-gap: 0; width: 50px; height: 10px }
        \\.content { display: block; height: 200px; background-color: green }
        \\.gone { display: none }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const table = ui.open(.{ .display = .table });
            defer ui.close(table);
            const cell = ui.open(.{ .classes = classesOf(&.{"cell"}) });
            defer ui.close(cell);
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{ "content", "gone" }) else classesOf(&.{"content"}) }));
        }
    }.declare);
}

test "the gap of columns that an element inherits follows its font size (css-align-3 §8.1)" {
    try expectRenewed(
        \\.around { display: block; width: 300px; columns: 1; font-size: 10px }
        \\.larger { font-size: 20px }
        \\.inside { display: block; columns: 50px 2; font-size: 2em }
        \\.two { display: block; columns: inherit; width: 300px }
        \\.content { display: block; height: 20px; background-color: green }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const around = ui.open(.{ .classes = if (is_changed) classesOf(&.{ "around", "larger" }) else classesOf(&.{"around"}) });
            defer ui.close(around);
            const inside = ui.open(.{ .classes = classesOf(&.{"inside"}) });
            defer ui.close(inside);
            const two = ui.open(.{ .classes = classesOf(&.{"two"}) });
            defer ui.close(two);
            for (0..2) |_| ui.close(ui.open(.{ .classes = classesOf(&.{"content"}) }));
        }
    }.declare);
}

test "columns inside columns take what their content needs, whatever they held before (css-multicol-1 §7)" {
    try expectRenewed(
        \\.around { display: block; width: 200px; height: 200px; columns: 2; column-gap: 0; column-fill: auto }
        \\.first { display: block; height: 200px }
        \\.inside { display: block; float: left; width: 100%; columns: 2; column-gap: 0 }
        \\.content { display: block; height: 200px; background-color: green }
        \\.empty { height: 0 }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classesOf(&.{"first"}) }));
            const inside = ui.open(.{ .classes = classesOf(&.{"inside"}) });
            defer ui.close(inside);
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{ "content", "empty" }) else classesOf(&.{"content"}) }));
        }
    }.declare);
}

test "columns that lose their content keep the rules that the gaps of empty ones show (css-gaps-1 §visibility)" {
    try expectRenewed(
        \\.columns { display: block; width: 320px; height: 100px; columns: 3; column-fill: auto; column-gap: 20px; column-rule: 6px solid blue; column-rule-visibility-items: all }
        \\.item { display: block; height: 80px; background-color: green }
        \\.gone { display: none }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const columns = ui.open(.{ .classes = classesOf(&.{"columns"}) });
            defer ui.close(columns);
            ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{ "item", "gone" }) else classesOf(&.{"item"}) }));
        }
    }.declare);
}

/// A view of one box of the class `inner`.
const InnerView = struct {
    pub const Props = struct {};

    pub fn render(_: *InnerView, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = classesOf(&.{"inner"}) }));
    }
};

test "a change of zoom reaches a view inside whose font size stays (css-viewport-1 §zoom-property)" {
    try expectRenewed(
        \\.around { font-size: 0 }
        \\.zoomed { zoom: 2 }
        \\.inner { width: 20px; height: 10px; background-color: red }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const around = ui.open(.{ .classes = if (is_changed) classesOf(&.{ "around", "zoomed" }) else classesOf(&.{"around"}) });
            defer ui.close(around);
            _ = ui.mount(InnerView, .{}, .{ .id = .named("inner") });
        }
    }.declare);
}

/// A paragraph with a word, and after it a box of class "held" around a box of
/// class "wide", or "narrow" once it is changed, which holds a word.
fn heldInLine(ui: *Ui, is_changed: bool) void {
    const around = ui.openParagraph(.{ .width = .fill }, .{});
    defer ui.closeParagraph(around);
    ui.write("a", .{});
    const held = ui.open(.{ .classes = classesOf(&.{"held"}) });
    defer ui.close(held);
    const inside = ui.openParagraph(.{ .classes = if (is_changed) classesOf(&.{"narrow"}) else classesOf(&.{"wide"}) }, .{});
    defer ui.closeParagraph(inside);
    ui.write("b", .{});
}

test "what an inline block of one size holds goes where a change puts it, and the line keeps to its baseline (css-inline-3 §3.4)" {
    inline for (.{
        "width: 60px; height: 20px",
        "width: 100px; height: 20px; margin-left: 20px",
        "width: 100px; height: 20px; margin-top: 15px",
        "width: 100px; height: 20px; text-align: right",
    }) |narrow| try expectRenewed(
        \\.held { display: inline-block; width: 200px; height: 50px; background: silver }
        \\.wide, .narrow { display: block; background: green }
        \\.wide { width: 100px; height: 20px }
        \\.narrow {
    ++ narrow ++ "}", heldInLine);
}

test "a block inside an inline box is as wide as a change makes it, and as far from its edges" {
    inline for (.{ "width: 60px", "width: 100px; margin-left: 20px", "width: 100px; padding-left: 20px" }) |narrow| try expectRenewed(
        \\.held { display: inline }
        \\.wide, .narrow { display: block; height: 20px; background: green }
        \\.wide { width: 100px }
        \\.narrow {
    ++ narrow ++ "}", heldInLine);
}

test "lanes that their items size repeat as often as they fit once a change makes one item wider, and as before without it (css-grid-3 §intrinsic-repeat)" {
    try expectRenewed(
        \\.lanes { display: grid-lanes; grid-template-columns: repeat(auto-fill, max-content); width: 300px; height: 300px }
        \\.lane { display: block; height: 100px; background: silver }
        \\.wide { grid-column: span 2 }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const lanes = ui.open(.{ .classes = classesOf(&.{"lanes"}) });
            defer ui.close(lanes);
            for (0..4) |i| {
                const lane = ui.open(.{ .id = .index(i), .classes = if (i == 3) classesOf(&.{ "lane", "wide" }) else classesOf(&.{"lane"}) });
                defer ui.close(lane);
                ui.write(if (is_changed and i == 1) "a much wider item in a lane" else "an item", .{});
            }
        }
    }.declare);
}

/// A view whose first element is of the class `columns`, and once it is changed
/// of `half` too, around two boxes of the class `block`.
const ColumnsView = struct {
    pub const Props = struct { is_changed: bool };

    pub fn render(_: *ColumnsView, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .classes = if (props.is_changed) classesOf(&.{ "columns", "half" }) else classesOf(&.{"columns"}) });
        defer ui.close(box);
        for (0..2) |_| ui.close(ui.open(.{ .classes = classesOf(&.{"block"}) }));
    }
};

test "a view that is columns with a percent height asks a slot that follows its content for what they need, and not for one column (css-multicol-1 §7)" {
    inline for (.{ "", "padding: 4px" }) |padding| try expectRenewed(
        \\.half { height: 50% }
        \\.block { display: block; height: 20px; background: green }
        \\.columns { display: block; columns: 2; width: 200px; background: silver;
    ++ padding ++ "}", struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            const around = ui.open(.{ .display = .block });
            defer ui.close(around);
            _ = ui.mount(ColumnsView, .{ .is_changed = is_changed }, .{ .id = .named("inner"), .display = .block });
        }
    }.declare);
}

/// A box of class "beside", or "changed" once it is changed, before a column
/// that holds a word.
fn besideColumn(ui: *Ui, is_changed: bool) void {
    const around = ui.open(.{ .display = .block, .width = .fill });
    defer ui.close(around);
    ui.close(ui.open(.{ .classes = if (is_changed) classesOf(&.{"changed"}) else classesOf(&.{"beside"}) }));
    const column = ui.openParagraph(.{ .classes = classesOf(&.{"column"}) }, .{});
    defer ui.closeParagraph(column);
    ui.write("a", .{});
}

test "a column keeps its text from sight where an element beside it is positioned or has a writing mode of its own, and after (css-tables-3 §2.1)" {
    for ([_][]const u8{ "position: relative", "position: absolute", "writing-mode: vertical-rl" }) |css| {
        errdefer std.debug.print("{s}\n", .{css});
        const sheet = try testing.allocator.print(".beside, .changed {{ width: 10px; height: 10px }} .changed {{ {s} }} .column {{ display: table-column }}", .{css});
        defer testing.allocator.free(sheet);
        var is_changed = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .declare = besideColumn, .is_changed = &is_changed }, .{ .sheet = sheet });
        defer window.deinit();
        for ([_]bool{ false, true, false }) |change| {
            is_changed = change;
            window.invalidate();
            try window.frame();
            const records = try window.renderer.records(testing.allocator);
            defer testing.allocator.free(records);
            for (records) |record| try testing.expect(record.kind != .glyph);
        }
    }
}

/// A box of class "room", and of "low" too once it is changed, around two
/// items, the first of which holds a part.
fn partInRoom(ui: *Ui, is_changed: bool) void {
    const table = ui.open(.{ .classes = classesOf(&.{"table"}) });
    defer ui.close(table);
    const row = ui.open(.{ .classes = classesOf(&.{"row"}) });
    defer ui.close(row);
    const room = ui.open(.{ .classes = if (is_changed) classesOf(&.{ "room", "low" }) else classesOf(&.{"room"}) });
    defer ui.close(room);
    for (0..2) |i| {
        const item = ui.openParagraph(.{ .id = .index(i), .classes = classesOf(&.{"item"}) }, .{});
        defer ui.closeParagraph(item);
        if (i == 0) ui.close(ui.open(.{ .classes = classesOf(&.{"part"}) }));
        ui.write("a", .{});
    }
}

test "a part of a line as high as its item takes the height that the item has after a change, where what is in the item may leave it another than it declares (css-grid-2 §12.5, css-flexbox-1 §4.5, css-tables-3 §3.10)" {
    for ([_][]const u8{
        ".room { display: grid } .item { height: 100% }",
        ".room { display: flex; flex-direction: column } .item { height: 100% }",
        ".room { display: flex; flex-direction: column } .item { height: 150px }",
        ".table { display: table } .row { display: table-row } .room { display: table-cell } .item { height: 100% }",
    }) |css| {
        for ([_][]const u8{ "display: inline-block", "float: left" }) |part| {
            errdefer std.debug.print("{s} {s}\n", .{ css, part });
            const sheet = try testing.allocator.print(
                \\.table, .row, .item {{ display: block }}
                \\{s}
                \\.room {{ width: 100px; height: 200px }}
                \\.low {{ height: 30px }}
                \\.part {{ {s}; width: 20px; height: 100%; background: green }}
            , .{ css, part });
            defer testing.allocator.free(sheet);
            try expectRenewed(sheet, partInRoom);
        }
    }
}

test "an animation that a hover gives with a transform lays out what its keyframes move" {
    const declare = struct {
        fn declare(ui: *Ui, _: bool) void {
            const port = ui.open(.{ .classes = classesOf(&.{"port"}) });
            defer ui.close(port);
            const box = ui.open(.{ .classes = classesOf(&.{"box"}) });
            defer ui.close(box);
            ui.write("in it", .{});
            ui.close(ui.open(.{ .classes = classesOf(&.{"inside"}) }));
        }
    }.declare;
    const is_changed = false;
    const props: Page.Props = .{ .declare = declare, .is_changed = &is_changed };
    for ([_][]const u8{
        "width: 10px",
        "padding: 3px",
        "margin-left: 10%",
        "font-size: 30px",
        "border-left: 4px solid green",
        "transform: translateX(9px)",
        "opacity: 0.5",
    }) |moved| {
        errdefer std.debug.print("{s}\n", .{moved});
        const base = ".port { width: 90px; height: 60px; flex-direction: row } .box { width: 40px; height: 40px; background: red } .inside { width: 5px; height: 5px; background: blue } ";
        var sheets: [2][512]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = try std.mem.print(&sheets[0], "{s} @keyframes moved {{ from, to {{ {s} }} }} .box:hover {{ transform: translate(4px, 4px); animation: moved 1s paused }}", .{ base, moved }) });
        defer window.deinit();
        try window.frame();
        try window.dispatch(.{ .pointer_move = .{ .x = 12, .y = 12 } });
        try window.frame();
        var still: TestWindow = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = try std.mem.print(&sheets[1], "{s} .box {{ transform: translate(4px, 4px); {s} }}", .{ base, moved }) });
        defer still.deinit();
        try still.frame();
        const rects = [_][]const geometry.Rect{ still.core.views.items(.tape)[0].nodes.items(.rect), window.core.views.items(.tape)[0].nodes.items(.rect) };
        for (rects[0], rects[1]) |a, b| try testing.expectEqual(a, b);
    }
}

test "a transform that a hover gives shows as one that stood there before, and lays out only what stands by it (css-transforms-1 §2)" {
    const declare = struct {
        fn declare(ui: *Ui, _: bool) void {
            const port = ui.open(.{ .classes = classesOf(&.{"port"}) });
            defer ui.close(port);
            const box = ui.open(.{ .classes = classesOf(&.{"box"}) });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = classesOf(&.{"inside"}) }));
        }
    }.declare;
    const is_changed = false;
    const props: Page.Props = .{ .declare = declare, .is_changed = &is_changed };
    const Case = struct { []const u8, u32 };
    for ([_]Case{
        .{ "", 0 },
        // Paint measures what this one scrolls, and layout what the next does.
        .{ ".port { overflow: auto }", 0 },
        .{ ".port { overflow: auto; flex-direction: row-reverse }", 1 },
        .{ ".inside { position: absolute; left: 4px }", 1 },
        .{ ".port { display: block; columns: 1 }", 1 },
        .{ "@keyframes grow { from { width: 10px } } .box:hover { animation: grow 1s paused }", 1 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var sheets: [2][512]u8 = undefined;
        const base =
            \\.port {{ width: 22px; height: 22px }} .box {{ width: 20px; height: 20px; background: red }} .inside {{ width: 5px; height: 5px; background: blue }}
            \\{s} .box{s} {{ transform: translate(4px, 4px) }}
        ;
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = try std.mem.print(&sheets[0], base, .{ case[0], ":hover" }) });
        defer window.deinit();
        try window.frame();
        for ([_][]const u8{ "", ":active" }, [_]geometry.Point{ .{ .x = 12, .y = 12 }, .{ .x = 80, .y = 80 } }) |state, place| {
            errdefer std.debug.print("the pointer at {any}\n", .{place});
            try window.dispatch(.{ .pointer_move = place });
            try window.frame();
            try testing.expectEqual(case[1], window.core.stats.layouts);
            // A new window would have no animation to compare with.
            if (std.mem.startsWith(u8, case[0], "@")) continue;
            var renewed: TestWindow = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = try std.mem.print(&sheets[1], base, .{ case[0], state }) });
            defer renewed.deinit();
            try renewed.frame();
            try expectSameRecords(&renewed, &window);
            const tapes = [_]*const Tape{ &renewed.core.views.items(.tape)[0], &window.core.views.items(.tape)[0] };
            for (tapes[0].clips.items, tapes[1].clips.items) |a, b| try testing.expectEqual(a.content, b.content);
        }
    }
}
