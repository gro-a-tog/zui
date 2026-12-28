//! Tests that a window whose page changed shows what a new window of the page
//! as it then is shows, where a change reaches elements that declare what they
//! declared before.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const style = @import("../../style.zig");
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
/// after the change as a new window of it does.
fn expectRenewed(sheet: []const u8, declare: *const fn (ui: *Ui, is_changed: bool) void) !void {
    const gpa = testing.allocator;
    var is_changed = false;
    const props: Page.Props = .{ .declare = declare, .is_changed = &is_changed };
    var window: TestWindow = try .init(gpa, testing.io, Page, props, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    is_changed = true;
    window.invalidate();
    try window.frame();
    var renewed: TestWindow = try .init(gpa, testing.io, Page, props, .{ .sheet = sheet });
    defer renewed.deinit();
    try renewed.frame();
    const expected = try renewed.renderer.records(gpa);
    defer gpa.free(expected);
    const found = try window.renderer.records(gpa);
    defer gpa.free(found);
    try testing.expectEqual(expected.len, found.len);
    // A window that drew other glyphs before keeps them in its atlas, and these
    // elsewhere.
    for (expected, found) |a, b| {
        try testing.expectEqual(a.kind, b.kind);
        try testing.expectEqual(a.rect, b.rect);
    }
    const tapes = [_]*const Tape{ &renewed.core.views.items(.tape)[0], &window.core.views.items(.tape)[0] };
    try testing.expectEqual(tapes[0].texts.items.len, tapes[1].texts.items.len);
    for (tapes[0].texts.items, tapes[1].texts.items) |a, b| try testing.expectEqualStrings(tapes[0].textBytes(a), tapes[1].textBytes(b));
    for (0..tapes[0].declaredParagraphs().len) |i| {
        try testing.expectEqual(tapes[0].paragraphScratch().?.kept.items[i].corner, tapes[1].paragraphScratch().?.kept.items[i].corner);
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
