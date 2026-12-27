//! Ruby (css-ruby-1) on the testing backend, whose characters are half as wide
//! as the font size, and whose lines are as high as it.

const std = @import("std");
const testing = std.testing;
const clamp_test = @import("../text/clamp_test.zig");
const Item = clamp_test.Item;
const Color = @import("../geometry.zig").Color;
const Point = @import("../geometry.zig").Point;
const Rect = @import("../geometry.zig").Rect;
const Record = @import("../scene.zig").Record;
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const Harness = @import("../testing.zig").Harness;
const Window = @import("../testing.zig").Window;

const sheet = ".c { white-space: normal; ruby-overhang: spaces } .t { font-size: 8px; white-space: nowrap }";

/// The base `base`, an anonymous one, under the annotation `annotation`.
fn over(comptime base: []const u8, comptime annotation: []const u8) []const Item {
    return inside(.ruby, [_]Item{.{ .text = base }} ++ text(annotation));
}

/// An inline box of `display` around `items`.
fn inside(comptime display: style.Display, comptime items: []const Item) []const Item {
    return [_]Item{.{ .inline_kind = .{ "b", display } }} ++ items ++ [_]Item{.close};
}

/// An annotation that holds `bytes`.
fn text(comptime bytes: []const u8) []const Item {
    return &.{ .{ .paragraph_kind = .{ "t", .ruby_text } }, .{ .text = bytes }, .close };
}

/// White space beside a part of a ruby.
const blank: []const Item = &.{.{ .text = " " }};

/// A page of one paragraph of class `c` that holds `items`.
fn open(comptime items: []const Item, comptime rules: []const u8) !Window {
    return clamp_test.open([_]Item{.{ .paragraph = "c" }} ++ items ++ [_]Item{.close}, sheet ++ rules);
}

/// Checks the corner of each glyph the window painted, from the left of each
/// line to its right and down the lines.
fn expectGlyphs(window: *const Window, expected: []const [2]f32) !void {
    var buffer: [32]Record = undefined;
    const glyphs = try clamp_test.glyphsOf(window, &buffer);
    var corners: [32][2]f32 = undefined;
    for (glyphs, corners[0..glyphs.len]) |glyph, *corner| corner.* = .{ glyph.rect.x, glyph.rect.y };
    std.mem.sort([2]f32, corners[0..glyphs.len], {}, isBefore);
    try testing.expectEqualSlices([2]f32, expected, corners[0..glyphs.len]);
}

/// Checks where the glyphs at height `y` start, from the left.
fn expectRow(window: *const Window, y: f32, expected: []const f32) !void {
    var buffer: [32]Record = undefined;
    var xs: [32]f32 = undefined;
    var count: usize = 0;
    for (try clamp_test.glyphsOf(window, &buffer)) |glyph| {
        if (glyph.rect.y != y) continue;
        xs[count] = glyph.rect.x;
        count += 1;
    }
    std.mem.sort(f32, xs[0..count], {}, std.sort.asc(f32));
    try testing.expectEqualSlices(f32, expected, xs[0..count]);
}

fn isBefore(_: void, a: [2]f32, b: [2]f32) bool {
    return if (a[1] != b[1]) a[1] < b[1] else a[0] < b[0];
}

test "an annotation stands over its base, and the narrower of the two is spread over the other (css-ruby-1 §4.3)" {
    // 12 pixels over 8.
    var broad = try open(over("\u{6f22}", "\u{304b}\u{3093}\u{3058}") ++ [_]Item{.{ .text = "x" }}, "");
    defer broad.deinit();
    try expectGlyphs(&broad, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 8, 0 }, .{ 2, 8 }, .{ 12, 8 } });
    // 8 over 16, and 4 over 16.
    var narrow = try open(over("\u{6f22}\u{5b57}", "\u{304b}\u{306a}") ++ over("\u{6f22}\u{5b57}", "\u{304b}"), "");
    defer narrow.deinit();
    try expectGlyphs(&narrow, &.{ .{ 2, 0 }, .{ 10, 0 }, .{ 22, 0 }, .{ 0, 8 }, .{ 8, 8 }, .{ 16, 8 }, .{ 24, 8 } });
}

test "ruby-align puts the room at the end, at both ends, between the characters or around them (css-ruby-1 §4.3)" {
    const page = comptime over("\u{6f22}\u{5b57}", "\u{304b}\u{306a}") ++ over("\u{6f22}\u{5b57}", "\u{304b}\u{304b}\u{304b}\u{304b}\u{304b}\u{304b}");
    inline for (.{
        .{ ".c { ruby-align: start }", .{ 0, 4 }, .{ 16, 24 } },
        .{ ".c { ruby-align: center }", .{ 4, 8 }, .{ 20, 28 } },
        .{ ".c { ruby-align: space-between }", .{ 0, 12 }, .{ 16, 32 } },
        .{ ".c { ruby-align: space-around }", .{ 2, 10 }, .{ 18, 30 } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try open(page, case[0]);
        defer window.deinit();
        const above, const below = .{ case[1], case[2] };
        try expectGlyphs(&window, &.{ .{ above[0], 0 }, .{ above[1], 0 }, .{ 16, 0 }, .{ 20, 0 }, .{ 24, 0 }, .{ 28, 0 }, .{ 32, 0 }, .{ 36, 0 }, .{ 0, 8 }, .{ 8, 8 }, .{ below[0], 8 }, .{ below[1], 8 } });
    }
}

/// A base of 8 pixels under an annotation of 24.
const wide = over("\u{6f22}", "\u{304b}\u{304b}\u{304b}\u{304b}\u{304b}\u{304b}");

test "an annotation hangs over the text beside its base by half an em of its own, and by half of that text at most (css-ruby-1 §5.1)" {
    const page = comptime [_]Item{.{ .text = "aa" }} ++ wide ++ [_]Item{.{ .text = "bb" }};
    inline for (.{
        .{ ".c { ruby-overhang: auto }", .{ 0, 8, 20, 32, 40 } },
        .{ ".c { ruby-overhang: auto; ruby-align: start }", .{ 0, 8, 16, 36, 44 } },
        .{ ".c { ruby-overhang: auto; ruby-align: space-between }", .{ 0, 8, 24, 40, 48 } },
        .{ ".c { ruby-overhang: spaces }", .{ 0, 8, 24, 40, 48 } },
        .{ ".c { ruby-overhang: none }", .{ 0, 8, 24, 40, 48 } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try open(page, case[0]);
        defer window.deinit();
        try expectRow(&window, 8, &case[1]);
    }
    // An em of the annotation is 16 here, and half of an a is 4.
    var narrow = try open(comptime [_]Item{.{ .text = "a" }} ++ over("\u{6f22}", "\u{304b}\u{304b}\u{304b}") ++ [_]Item{.{ .text = "b" }}, ".c { ruby-overhang: auto } .t { font-size: 16px }");
    defer narrow.deinit();
    try expectRow(&narrow, 16, &.{ 0, 12, 24 });
    // A base that shows no character hangs over nothing.
    var bare = try open(comptime [_]Item{.{ .text = "aa" }} ++ over("\u{a0}", "\u{304b}\u{304b}\u{304b}\u{304b}\u{304b}\u{304b}") ++ [_]Item{.{ .text = "bb" }}, ".c { ruby-overhang: auto }");
    defer bare.deinit();
    try expectRow(&bare, 8, &.{ 0, 8, 24, 40, 48 });
}

test "a line that ends beside a base keeps the room of its annotation, and one that holds both counts what hangs" {
    const page = comptime [_]Item{.{ .text = "aa" }} ++ wide ++ [_]Item{.{ .text = "\u{6f22}" }};
    var broken = try open(page, ".c { width: 24px; ruby-overhang: auto }");
    defer broken.deinit();
    try expectRow(&broken, 0, &.{ 0, 8 });
    try expectRow(&broken, 24, &.{8});
    try expectRow(&broken, 40, &.{0});
    var held = try open(page, ".c { width: 36px; ruby-overhang: auto }");
    defer held.deinit();
    try expectRow(&held, 8, &.{ 0, 8, 20 });
    try expectRow(&held, 24, &.{0});
    // The room after the base counts in the width of the line that ends there.
    var aligned = try open(comptime wide ++ [_]Item{.{ .text = "\u{6f22}\u{6f22}\u{6f22}" }}, ".c { width: 26px; text-align: right; ruby-overhang: auto }");
    defer aligned.deinit();
    try expectRow(&aligned, 8, &.{10});
    try expectRow(&aligned, 24, &.{ 2, 10, 18 });
}

test "an annotation of a right-to-left line hangs over the texts on both sides of its base" {
    const page = comptime [_]Item{.{ .text = "\u{5d0}\u{5d0}" }} ++ wide ++ [_]Item{.{ .text = "\u{5d1}\u{5d1}" }};
    var window = try open(page, ".c { direction: rtl; width: 60px; ruby-overhang: auto }");
    defer window.deinit();
    try expectRow(&window, 8, &.{ 12, 20, 32, 44, 52 });
}

test "under ruby-overhang: spaces an annotation hangs over the spaces beside its base (css-ruby-1 §5.1)" {
    inline for (.{
        .{ "a ", " b", "", .{ 0, 16, 32 } },
        .{ "a\u{a0}", "\u{2003}b", "", .{ 0, 8, 16, 24, 32 } },
        .{ "a\t", "\tb", ".c { white-space: pre; tab-size: 8px }", .{ 0, 16, 32 } },
        .{ "a\u{a0}", "\u{a0}b", ".c { ruby-align: start }", .{ 0, 8, 16, 32, 40 } },
        // A middle dot is blank for a quarter em at each side.
        .{ "a\u{b7}", "\u{b7}b", "", .{ 0, 8, 20, 32, 40 } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try open(comptime [_]Item{.{ .text = case[0] }} ++ wide ++ [_]Item{.{ .text = case[1] }}, case[2]);
        defer window.deinit();
        try expectRow(&window, 8, &case[3]);
    }
    // The first of two annotations takes the space between their bases.
    var beside = try open(comptime wide ++ [_]Item{.{ .text = "\u{a0}" }} ++ wide, "");
    defer beside.deinit();
    try expectRow(&beside, 8, &.{ 8, 16, 32 });
    // A dot narrower than half an em has less for the second.
    var dot = try open(comptime wide ++ [_]Item{.{ .text = "\u{b7}" }} ++ wide, ".c { letter-spacing: -2px } .t { letter-spacing: 0px }");
    defer dot.deinit();
    try expectRow(&dot, 8, &.{ 9, 20, 33 });
}

test "no line ends inside a base, whose annotation goes to the next line with it" {
    var window = try open([_]Item{.{ .text = "aaa " }} ++ over("\u{6f22}\u{5b57}", "\u{304b}\u{3093}\u{3058}") ++ [_]Item{.{ .text = "\u{6f22}" }}, ".c { width: 40px }");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 0, 0 }, .{ 8, 0 }, .{ 16, 0 }, .{ 0, 16 }, .{ 6, 16 }, .{ 11, 16 }, .{ 0, 24 }, .{ 8, 24 }, .{ 16, 24 } });
}

test "a line takes the free room of the line before for its annotations (css-ruby-1 §3.4)" {
    const page = comptime over("\u{6f22}", "\u{304b}") ++ over("\u{6f22}", "\u{304b}") ++ over("\u{6f22}", "\u{304b}");
    var window = try open(page, ".c { width: 8px; line-height: 20px } .t { line-height: 8px }");
    defer window.deinit();
    // The half leading is 2, so the first line grows by 6 and each other by 4.
    try expectGlyphs(&window, &.{ .{ 2, 0 }, .{ 0, 8 }, .{ 2, 24 }, .{ 0, 32 }, .{ 2, 48 }, .{ 0, 56 } });
    var under = try open(page, ".c { width: 8px; line-height: 20px; ruby-position: under } .t { line-height: 8px }");
    defer under.deinit();
    try expectGlyphs(&under, &.{ .{ 0, 2 }, .{ 2, 18 }, .{ 0, 26 }, .{ 2, 42 }, .{ 0, 50 }, .{ 2, 66 } });
}

test "in vertical-lr, whose lines read from their under side, an annotation takes the room of the line after (css-writing-modes-4 §6.3)" {
    const page = comptime over("\u{6f22}", "\u{304b}") ++ over("\u{6f22}", "\u{304b}") ++ over("\u{6f22}", "\u{304b}");
    const rules = ".c { writing-mode: vertical-lr; height: 16px; line-height: 20px } .t { line-height: 8px }";
    var window = try open(page, rules);
    defer window.deinit();
    // Its over side is the right one, past which the next line grows by 4.
    try expectGlyphs(&window, &.{ .{ 6, 0 }, .{ 30, 0 }, .{ 54, 0 }, .{ 20, 4 }, .{ 44, 4 }, .{ 68, 4 } });
    var under = try open(page, rules ++ ".c { ruby-position: under }");
    defer under.deinit();
    try expectGlyphs(&under, &.{ .{ 12, 0 }, .{ 36, 0 }, .{ 60, 0 }, .{ 2, 4 }, .{ 26, 4 }, .{ 50, 4 } });
}

test "each container of annotations is a level further out over the bases before it, and one past them stands on an empty base (css-ruby-1 §2.3)" {
    var window = try open(comptime inside(.ruby, inside(.ruby_base_container, inside(.ruby_base, &.{.{ .text = "a" }}) ++ inside(.ruby_base, &.{.{ .text = "b" }})) ++
        inside(.ruby_text_container, text("1") ++ text("2") ++ text("3")) ++ inside(.ruby_text_container, text("4"))) ++ [_]Item{.{ .text = "c" }}, "");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 2, 0 }, .{ 2, 8 }, .{ 10, 8 }, .{ 16, 8 }, .{ 0, 16 }, .{ 8, 16 }, .{ 20, 16 } });
}

test "what a container of annotations holds that is no annotation is a base" {
    const page = comptime inside(.ruby, inside(.ruby_base, &.{.{ .text = "a" }}) ++ inside(.ruby_text_container, inside(.@"inline", &.{.{ .text = "b" }}) ++ text("1")));
    var window = try open(page, "");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 10, 0 }, .{ 0, 8 }, .{ 8, 8 } });
}

test "an annotation in no ruby stands on an empty base of its own (css-ruby-1 §2.2)" {
    var window = try open([_]Item{.{ .text = "a" }} ++ comptime text("1") ++ [_]Item{.{ .text = "b" }}, "");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 8, 0 }, .{ 0, 8 }, .{ 12, 8 } });
}

test "white space beside the parts of a ruby shows nowhere, and between two bases it shows (css-ruby-1 §2.2)" {
    var window = try open(comptime inside(.ruby, blank ++ inside(.ruby_base, &.{.{ .text = "a" }}) ++ blank ++ inside(.ruby_base, &.{.{ .text = "b" }}) ++ blank ++ text("1") ++ blank ++ text("2") ++ blank) ++ [_]Item{.{ .text = "c" }}, "");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 2, 0 }, .{ 18, 0 }, .{ 0, 8 }, .{ 16, 8 }, .{ 24, 8 } });
}

test "a forced break in a base is a space, and no line ends in a base without an annotation" {
    var forced = try open(comptime over("a\nb", "1"), ".c { white-space: pre }");
    defer forced.deinit();
    try clamp_test.expectLines(&forced, 0, &.{"a b"}, .none);
    var bare = try open(comptime inside(.ruby, inside(.ruby_base, &.{.{ .text = "aa bb" }}) ++ blank ++ inside(.ruby_base, &.{.{ .text = "cc" }})), ".c { width: 24px }");
    defer bare.deinit();
    try clamp_test.expectLines(&bare, 0, &.{ "aa bb", "cc" }, .none);
}

test "an annotation that repeats its base hides and takes no room (css-ruby-1 §2.5)" {
    var window = try open(comptime over("a", "a") ++ over("b", "1"), "");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 10, 0 }, .{ 0, 8 }, .{ 8, 8 } });
    var alone = try open(comptime over("a", "a"), "");
    defer alone.deinit();
    try expectGlyphs(&alone, &.{.{ 0, 0 }});
}

test "the annotation of a ruby around another stands past that of the inner one" {
    var window = try open(comptime inside(.ruby, over("a", "1") ++ over("b", "2") ++ text("3")), "");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 6, 0 }, .{ 2, 8 }, .{ 10, 8 }, .{ 0, 16 }, .{ 8, 16 } });
}

test "emphasis marks stand past an annotation at their side, and the line has room for both (css-text-decor-4 §3.4)" {
    var window = try open(comptime over("a", "1") ++ [_]Item{.{ .text = "b" }}, ".c { text-emphasis: '*' } .t { text-emphasis: none }");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 2, 0 }, .{ 2, 8 }, .{ 10, 8 }, .{ 0, 16 }, .{ 8, 16 } });
    var under = try open(comptime over("a", "1") ++ [_]Item{.{ .text = "b" }}, ".c { text-emphasis: '*'; text-emphasis-position: under } .t { text-emphasis: none }");
    defer under.deinit();
    try expectGlyphs(&under, &.{ .{ 2, 0 }, .{ 0, 8 }, .{ 8, 8 }, .{ 2, 24 }, .{ 10, 24 } });
}

test "a first line hands its look to the annotations on it, which have none of their own (css-pseudo-4 §2.1)" {
    var window = try open(comptime over("a", "1") ++ [_]Item{.{ .text = "\n" }} ++ over("b", "2"), ".c { white-space: pre } .c::first-line { ruby-position: under; color: #ff0000 } .t::first-line { color: #00ff00 }");
    defer window.deinit();
    var buffer: [32]Record = undefined;
    for (try clamp_test.glyphsOf(&window, &buffer), [_]struct { [2]f32, u24 }{ .{ .{ 0, 0 }, 0xff0000 }, .{ .{ 2, 16 }, 0xff0000 }, .{ .{ 0, 32 }, 0 }, .{ .{ 2, 24 }, 0 } }) |glyph, expected| {
        try testing.expectEqual(expected[0], [2]f32{ glyph.rect.x, glyph.rect.y });
        try testing.expectEqual(Color.rgb(expected[1]), glyph.color);
    }
}

test "a float inside an annotation stands beside the lines of the paragraph around the ruby (CSS 2.2 §9.5)" {
    const annotation = [_]Item{ .{ .paragraph_kind = .{ "t", .ruby_text } }, .{ .text = "1" }, .{ .block = "f" }, .close, .{ .text = "2" }, .close };
    const page = comptime [_]Item{ .{ .block = "r" }, .{ .paragraph = "c" } } ++ inside(.ruby, &([_]Item{.{ .text = "aa" }} ++ annotation)) ++ [_]Item{ .{ .text = "b" }, .close, .{ .paragraph = "c" }, .{ .text = "d" }, .close, .close };
    var window = try clamp_test.open(page, sheet ++ ".f { float: left; width: 10px; height: 40px }");
    defer window.deinit();
    for (0..2) |_| {
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 10, .h = 40 }, clamp_test.rectOf(&window, 8));
        try expectGlyphs(&window, &.{ .{ 14, 0 }, .{ 18, 0 }, .{ 10, 8 }, .{ 18, 8 }, .{ 26, 8 }, .{ 10, 24 } });
        try window.frame();
    }
    // A share of the width is of that paragraph's.
    var share = try clamp_test.open(page, sheet ++ ".f { float: right; width: 25%; height: 40px }");
    defer share.deinit();
    try testing.expectEqual(Rect{ .x = 150, .y = 0, .w = 50, .h = 40 }, clamp_test.rectOf(&share, 8));
    try expectGlyphs(&share, &.{ .{ 4, 0 }, .{ 8, 0 }, .{ 0, 8 }, .{ 8, 8 }, .{ 16, 8 }, .{ 0, 24 } });
    // One that grows moves the lines, though their paragraph is as wide as it
    // was.
    var growing = try clamp_test.open(page, sheet ++ ".f { float: left; width: 10px; height: 40px } .f:hover { width: 20px }");
    defer growing.deinit();
    try growing.dispatch(.{ .pointer_move = .{ .x = 5, .y = 20 } });
    try growing.frame();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 40 }, clamp_test.rectOf(&growing, 8));
    try expectGlyphs(&growing, &.{ .{ 24, 0 }, .{ 28, 0 }, .{ 20, 8 }, .{ 28, 8 }, .{ 36, 8 }, .{ 20, 24 } });
}

test "no transform applies to a ruby, a base or an annotation (css-transforms-1 §terminology)" {
    const items = comptime [_]Item{ .{ .paragraph = "c" }, .{ .inline_kind = .{ "m", .ruby } }, .{ .inline_kind = .{ "m", .ruby_base } }, .{ .text = "a" }, .close, .{ .paragraph_kind = .{ "m", .ruby_text } }, .{ .text = "1" }, .close, .close, .close };
    var window = try clamp_test.open(&items, sheet ++ ".m { transform: translateX(50px) }");
    defer window.deinit();
    const transforms = window.core.views.items(.tape)[Core.root].declaredTransforms();
    try testing.expectEqual(3, transforms.len);
    for (transforms) |transform| try testing.expectEqual(.none, transform.role);
}

test "text that ::after generates is an annotation too" {
    var window = try open(comptime &[_]Item{ .{ .inline_kind = .{ "r", .ruby } }, .{ .text = "aa" }, .close }, ".r::after { display: ruby-text; content: '12'; font-size: 8px }");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 4, 0 }, .{ 8, 0 }, .{ 0, 8 }, .{ 8, 8 } });
    // It is about 21.76 pixels wide, and the text after it is where it ends.
    var part = try open(comptime &[_]Item{ .{ .inline_kind = .{ "r", .ruby } }, .{ .text = "aa" }, .close, .{ .text = "x" } }, ".r::after { display: ruby-text; content: '12345'; font-size: 8.7px }");
    defer part.deinit();
    var buffer: [32]Record = undefined;
    const glyphs = try clamp_test.glyphsOf(&part, &buffer);
    try testing.expectEqual(21, glyphs[glyphs.len - 1].rect.x);
}

test "an annotation that ::after generates starts between two device pixels, where its place over the base leaves it" {
    var window = try open(comptime &[_]Item{ .{ .inline_kind = .{ "r", .ruby } }, .{ .text = "aa" }, .close }, ".r::after { display: ruby-text; content: '12'; font-size: 7px }");
    defer window.deinit();
    // Its 7 pixels start at 4.5, and its second letter at 8.
    try expectGlyphs(&window, &.{ .{ 4, 0 }, .{ 8, 0 }, .{ 0, 7 }, .{ 8, 7 } });
}

test "an annotation under the last line is part of the height of its block, as one over the first is" {
    inline for (.{ "", ".c { ruby-position: under }", ".c { ruby-position: under; line-clamp: 1 }" }) |rules| {
        var window = try open(comptime over("a", "1"), rules);
        defer window.deinit();
        try testing.expectEqual(24, clamp_test.rectOf(&window, 1).h);
    }
}

test "containment leaves an annotation as it is (css-contain-2 §3)" {
    // The box out of flow stands in the corner of the page.
    const out = [_]Item{ .{ .paragraph_kind = .{ "o", .block } }, .{ .text = "x" }, .close };
    const annotation = [_]Item{ .{ .paragraph_kind = .{ "t", .ruby_text } }, .{ .text = "1" } } ++ out ++ [_]Item{.close};
    var window = try open(comptime [_]Item{.{ .text = "aa" }} ++ inside(.ruby, &([_]Item{.{ .text = "a" }} ++ annotation)), ".t { contain: size layout paint } .o { position: absolute; left: 0; top: 0 }");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 0, 0 }, .{ 18, 0 }, .{ 0, 8 }, .{ 8, 8 }, .{ 16, 8 } });
}

test "a line after the last forced break holds an inline box that takes room, and none holds an empty one (css-inline-3 §2.1)" {
    const page = comptime &[_]Item{ .{ .text = "a\n" }, .{ .inside = "i" }, .close };
    var padded = try open(page, ".c { white-space: pre } .i { padding-left: 8px }");
    defer padded.deinit();
    try testing.expectEqual(32, clamp_test.rectOf(&padded, 1).h);
    var empty = try open(page, ".c { white-space: pre }");
    defer empty.deinit();
    try testing.expectEqual(16, clamp_test.rectOf(&empty, 1).h);
    var leftover = try open([_]Item{.{ .text = "a\n" }} ++ comptime text("1"), ".c { white-space: pre }");
    defer leftover.deinit();
    try expectGlyphs(&leftover, &.{ .{ 0, 0 }, .{ 0, 16 } });
}

test "an annotation past the bases stands in the direction of the line, and before a forced break it stays on its line" {
    var window = try open([_]Item{.{ .text = "\u{5d0}" }} ++ comptime text("1") ++ [_]Item{.{ .text = "\u{5d1}" }}, ".c { direction: rtl; width: 40px }");
    defer window.deinit();
    try expectGlyphs(&window, &.{ .{ 28, 0 }, .{ 20, 8 }, .{ 32, 8 } });
    // The second is twice as large, and further to the left.
    const tall = [_]Item{ .{ .paragraph_kind = .{ "s", .ruby_text } }, .{ .text = "2" }, .close };
    var ends = try open([_]Item{.{ .text = "\u{5d0}" }} ++ comptime text("1") ++ tall, ".c { direction: rtl; width: 40px }");
    defer ends.deinit();
    try expectGlyphs(&ends, &.{ .{ 20, 0 }, .{ 28, 8 }, .{ 32, 16 } });
    var broken = try open([_]Item{.{ .text = "a" }} ++ comptime text("1") ++ [_]Item{.{ .text = "\nb" }}, ".c { white-space: pre }");
    defer broken.deinit();
    try expectGlyphs(&broken, &.{ .{ 8, 0 }, .{ 0, 8 }, .{ 0, 24 } });
}

test "the annotations under a line reach the floats beside it" {
    const page = comptime [_]Item{ .{ .paragraph_kind = .{ "f", .block } }, .close, .{ .paragraph_kind = .{ "g", .block } }, .close } ++ over("\u{6f22}", "\u{304b}");
    const floats = ".c { width: 40px } .f { float: left; width: 8px; height: 18px } .g { float: left; clear: left; width: 24px; height: 20px }";
    var under = try open(page, floats ++ ".c { ruby-position: under }");
    defer under.deinit();
    try expectGlyphs(&under, &.{ .{ 24, 0 }, .{ 26, 16 } });
}

/// Bases "aa" and "bb" with an annotation that spans both.
const Spanned = struct {
    pub const Props = struct {};

    pub fn render(_: *Spanned, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const words = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(words);
        ui.styleText(.{ .size = 16 });
        const ruby = ui.open(.{ .display = .ruby });
        defer ui.close(ruby);
        for ([_][]const u8{ "aa", "bb" }) |base| {
            const node = ui.open(.{ .display = .ruby_base });
            defer ui.close(node);
            ui.write(base, .{});
        }
        for ([_]struct { []const u8, u16 }{ .{ "1", 1 }, .{ "2", 2 } }) |level| {
            const container = ui.open(.{ .display = .ruby_text_container });
            defer ui.close(container);
            const annotation = ui.openParagraph(.{ .display = .ruby_text, .column_span = level[1] }, .{});
            defer ui.closeParagraph(annotation);
            ui.styleText(.{ .size = 8 });
            ui.write(level[0], .{});
        }
    }
};

test "an annotation that spans bases is spread over them all" {
    var window: Window = try .init(testing.allocator, testing.io, Spanned, .{}, .{});
    defer window.deinit();
    try window.frame();
    try expectGlyphs(&window, &.{ .{ 14, 0 }, .{ 6, 8 }, .{ 0, 16 }, .{ 8, 16 }, .{ 16, 16 }, .{ 24, 16 } });
}

/// A page of one paragraph whose annotation is of a class that `Props` names.
const Shown = struct {
    pub const Props = struct { is_ruby: *const bool };

    const rules = ".c { font-size: 16px } .c, .r, .n { display: block } .r { display: ruby } .t { font-size: 8px; display: ruby-text } .n { display: none }";

    pub fn render(_: *Shown, ui: *Ui, props: Props) !void {
        const words = ui.openParagraph(.{ .classes = comptime &.{.fromName("c")} }, .{});
        defer ui.closeParagraph(words);
        ui.write("a", .{});
        const ruby = ui.open(.{ .classes = comptime &.{.fromName("r")} });
        defer ui.close(ruby);
        ui.write("b", .{});
        const annotation = ui.openParagraph(.{ .classes = if (props.is_ruby.*) comptime &.{.fromName("t")} else comptime &.{.fromName("n")} }, .{});
        defer ui.closeParagraph(annotation);
        ui.write("123", .{});
    }
};

test "an annotation comes and goes with its display, and a frame that changes nothing allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_ruby = true;
    var window: Window = try .init(failing.allocator(), testing.io, Shown, .{ .is_ruby = &is_ruby }, .{ .sheet = Shown.rules });
    defer window.deinit();
    for ([_]bool{ true, false, true }) |step| {
        is_ruby = step;
        window.invalidate();
        try window.frame();
        if (step) {
            try expectGlyphs(&window, &.{ .{ 6, 0 }, .{ 10, 0 }, .{ 14, 0 }, .{ 0, 8 }, .{ 8, 8 } });
        } else {
            try expectGlyphs(&window, &.{ .{ 0, 0 }, .{ 8, 0 } });
        }
    }
    window.invalidate();
    try window.frame();
    for (0..5) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

/// A base and its annotation before an inline block 40 high, whose text `drop`
/// moves down.
const Dropped = struct {
    pub const Props = struct { drop: *const f32 };

    pub fn render(_: *Dropped, ui: *Ui, props: Props) !void {
        const words = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(words);
        {
            const ruby = ui.open(.{ .display = .ruby });
            defer ui.close(ruby);
            ui.write("a", .{ .size = 16 });
            const reading = ui.openParagraph(.{ .display = .ruby_text }, .{});
            defer ui.closeParagraph(reading);
            ui.write("b", .{ .size = 8 });
        }
        const block = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 40 } });
        defer ui.close(block);
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = props.drop.* } }));
        ui.write("c", .{ .size = 16 });
    }
};

test "an inline block after an annotation moves its line when its baseline moves alone" {
    var drop: f32 = 10;
    var window: Window = try .init(testing.allocator, testing.io, Dropped, .{ .drop = &drop }, .{});
    defer window.deinit();
    try window.frame();
    for ([_]f32{ 10, 20, 0 }) |step| {
        drop = step;
        window.invalidate();
        try window.frame();
        var buffer: [3]Record = undefined;
        const glyphs = try clamp_test.glyphsOf(&window, &buffer);
        // The base and the text of the block share a baseline.
        try testing.expectEqual(glyphs[2].rect.y, glyphs[0].rect.y);
    }
}

/// Four characters 10 wide on a line of 20 under readings of 20, two of 5 over
/// the second and one over the third, and a text below.
const Read = struct {
    pub const Props = struct {};

    pub fn render(_: *Read, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.styleText(.{ .size = 20, .line_height = 20 });
        {
            const words = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(words);
            ui.write("\u{524d}", .{});
            {
                const ruby = ui.open(.{ .display = .ruby });
                defer ui.close(ruby);
                for ([_][2][]const u8{ .{ "\u{6f22}", "\u{304b}\u{3093}" }, .{ "\u{5b57}", "\u{3058}" } }) |pair| {
                    ui.write(pair[0], .{});
                    const reading = ui.openParagraph(.{ .display = .ruby_text }, .{});
                    defer ui.closeParagraph(reading);
                    ui.write(pair[1], .{ .size = 10, .line_height = 10 });
                }
            }
            ui.write("\u{5f8c}", .{});
        }
        ui.write("below", .{});
    }
};

/// Drags from `from` to `to`, and returns what is on the primary selection then.
fn dragged(driver: *Harness.Driver, from: Point, to: Point) ![]const u8 {
    try driver.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        .{ .pointer_move = to },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
    });
    return driver.takeCopy(.primary) orelse error.TestExpectedCopy;
}

test "a selection holds an annotation where it holds the text on both sides, and a copy has it after its base" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Read, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    for ([_]struct { Point, Point, []const u8 }{
        .{ .{ .x = 1, .y = 30 }, .{ .x = 39, .y = 30 }, "\u{524d}\u{6f22}\u{304b}\u{3093}\u{5b57}\u{3058}\u{5f8c}" },
        .{ .{ .x = 1, .y = 30 }, .{ .x = 21, .y = 30 }, "\u{524d}\u{6f22}" },
        .{ .{ .x = 21, .y = 30 }, .{ .x = 39, .y = 30 }, "\u{5b57}\u{3058}\u{5f8c}" },
        .{ .{ .x = 16, .y = 5 }, .{ .x = 19, .y = 5 }, "\u{3093}" },
        .{ .{ .x = 39, .y = 30 }, .{ .x = 16, .y = 5 }, "\u{3093}\u{5b57}\u{3058}\u{5f8c}" },
        .{ .{ .x = 16, .y = 5 }, .{ .x = 39, .y = 30 }, "\u{3093}\u{5b57}\u{3058}\u{5f8c}" },
        .{ .{ .x = 11, .y = 30 }, .{ .x = 21, .y = 50 }, "\u{6f22}\u{304b}\u{3093}\u{5b57}\u{3058}\u{5f8c}\nbe" },
    }) |case| {
        errdefer std.debug.print("{any} to {any}\n", .{ case[0], case[1] });
        try testing.expectEqualStrings(case[2], try dragged(driver, case[0], case[1]));
    }
}

test "a screen reader reads an annotation after its base" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Read, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try driver.enableAccessibility();
    try driver.expectAccessible(
        \\window '' [active] at 0,0 200x100
        \\  label '' [] at 0,0 40x40
        \\  label '前' [] at 0,20 10x20
        \\  label '漢' [] at 10,20 10x20
        \\  label '' [] at 10,0 10x20
        \\  label 'かん' [] at 10,7 10x11
        \\  label '字' [] at 20,20 10x20
        \\  label '' [] at 20,0 10x20
        \\  label 'じ' [] at 23,7 5x11
        \\  label '後' [] at 30,20 10x20
        \\  label 'below' [] at 0,40 50x20
        \\
    );
}

test "a block in a ruby is an atomic inline, in a base, in an annotation and in an inline box of one (css-ruby-1 §2.2)" {
    const Case = struct { base: style.Display, table: style.Display };
    var expected: [32]Rect = undefined;
    inline for ([_]Case{ .{ .base = .inline_block, .table = .inline_table }, .{ .base = .block, .table = .table }, .{ .base = .flow_root, .table = .table } }, 0..) |case, index| {
        const base = comptime inside(.ruby_base, only("b") ++ boxed(case.base, "c c"));
        const annotation = comptime [_]Item{.{ .paragraph_kind = .{ "t", .ruby_text } }} ++ only("1") ++ boxed(case.base, "2") ++ [_]Item{.close};
        const nested = comptime inside(.ruby, inside(.@"inline", only("d") ++ boxed(case.table, "e")));
        const items = comptime only("a") ++ inside(.ruby, base ++ annotation) ++ nested ++ only("f");
        var window = try open(items, ".i { padding: 2px; width: 12px }");
        defer window.deinit();
        const rects = window.core.tapeOf(Core.root).nodes.items(.rect);
        if (index == 0) @memcpy(expected[0..rects.len], rects) else try testing.expectEqualSlices(Rect, expected[0..rects.len], rects);
    }
}

fn only(comptime bytes: []const u8) []const Item {
    return &.{.{ .text = bytes }};
}

fn boxed(comptime display: style.Display, comptime bytes: []const u8) []const Item {
    return &.{ .{ .paragraph_kind = .{ "i", display } }, .{ .text = bytes }, .close };
}
