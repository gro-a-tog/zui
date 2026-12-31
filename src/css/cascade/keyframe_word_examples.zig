//! The CSS-wide keywords in keyframes and in starting styles, and the values there
//! that need the element, such as `2em` and `var()`. A keyframe is of
//! the animation origin and a starting style of the author's, so the two differ
//! in what `revert-layer` rolls back to (css-cascade-5 §revert-layer).

const std = @import("std");
const testing = std.testing;
const figure = @import("../../style/figure.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const Element = examples.Element;
const classes = examples.classes;

/// A property that a keyframe moves, with a value for each place that a keyword
/// takes one from. WebKitGTK takes the same.
const Row = struct {
    name: []const u8,
    /// What a rule gives the element.
    own: []const u8,
    /// What a rule gives the element around it.
    around: []const u8,
    /// Its initial value, written out.
    initial: []const u8,
    /// What zui's own origin gives it, where that is another (css-cascade-5
    /// §cascade-origin).
    agent: ?[]const u8 = null,
    /// What the other keyframe gives it.
    to: []const u8,
    /// What both elements declare beside it.
    beside: []const u8 = "",
    is_inherited: bool = false,
};

const rows = [_]Row{
    .{ .name = "transform", .own = "translateX(8px)", .around = "translateX(40px)", .initial = "none", .to = "translateX(100px)" },
    .{ .name = "background-color", .own = "#0a141e", .around = "#c86432", .initial = "transparent", .to = "#64c8fa" },
    .{ .name = "border-color", .own = "#0a141e", .around = "#c86432", .initial = "currentcolor", .to = "#64c8fa", .beside = "border-width: 1px" },
    .{ .name = "border-radius", .own = "8px", .around = "40px", .initial = "0px", .to = "100px" },
    .{ .name = "box-shadow", .own = "#0a141e 1px 2px 3px 4px", .around = "#c86432 10px 20px 30px 40px, #0a141e 1px 2px 3px 4px", .initial = "none", .to = "#64c8fa 50px 50px 50px 50px" },
    .{ .name = "opacity", .own = "0.2", .around = "0.6", .initial = "1", .to = "0.9" },
    .{ .name = "width", .own = "80px", .around = "min(400px, 50%)", .initial = "auto", .to = "200px" },
    .{ .name = "height", .own = "80px", .around = "400px", .initial = "auto", .to = "200px" },
    .{ .name = "padding", .own = "8px", .around = "40px 10%", .initial = "0px", .to = "100px" },
    .{ .name = "border-width", .own = "8px", .around = "40px", .initial = "medium", .to = "100px", .beside = "border-style: solid" },
    .{ .name = "color", .own = "#0a141e", .around = "#c86432", .initial = "canvastext", .to = "#64c8fa", .is_inherited = true },
    .{ .name = "translate", .own = "8px 4px", .around = "10% 20px", .initial = "none", .to = "100px 60px" },
    .{ .name = "rotate", .own = "8deg", .around = "40deg", .initial = "none", .to = "100deg" },
    .{ .name = "scale", .own = "2", .around = "4", .initial = "none", .to = "10" },
    .{ .name = "margin", .own = "8px", .around = "40px auto", .initial = "0px", .to = "100px" },
    .{ .name = "inset", .own = "8px", .around = "40px 10%", .initial = "auto", .to = "100px", .beside = "position: relative" },
    .{ .name = "min-width", .own = "8px", .around = "10%", .initial = "auto", .to = "100px" },
    .{ .name = "max-width", .own = "80px", .around = "400px", .initial = "none", .to = "1000px" },
    .{ .name = "min-height", .own = "8px", .around = "40px", .initial = "auto", .to = "100px" },
    .{ .name = "max-height", .own = "80px", .around = "400px", .initial = "none", .to = "1000px" },
    .{ .name = "filter", .own = "blur(8px)", .around = "blur(40px)", .initial = "none", .to = "blur(100px)" },
    .{ .name = "backdrop-filter", .own = "blur(8px)", .around = "blur(40px)", .initial = "none", .to = "blur(100px)" },
    .{ .name = "clip-path", .own = "inset(8px)", .around = "inset(40px)", .initial = "none", .to = "inset(100px)" },
    .{ .name = "border-shape", .own = "inset(8px)", .around = "inset(40px)", .initial = "none", .to = "inset(100px)" },
    .{ .name = "offset-distance", .own = "8px", .around = "10%", .initial = "0px", .to = "100px", .beside = "offset-path: path('M0 0H400')" },
    .{ .name = "offset-rotate", .own = "8deg", .around = "40deg", .initial = "auto", .to = "100deg", .beside = "offset-path: path('M0 0H400')" },
    .{ .name = "text-decoration-color", .own = "#0a141e", .around = "#c86432", .initial = "currentcolor", .to = "#64c8fa", .beside = "text-decoration-line: underline" },
    .{ .name = "text-shadow", .own = "#0a141e 1px 2px 3px", .around = "#c86432 10px 20px 30px", .initial = "none", .to = "#64c8fa 50px 50px 50px", .is_inherited = true },
    .{ .name = "visibility", .own = "visible", .around = "hidden", .initial = "visible", .to = "hidden", .is_inherited = true },
    .{ .name = "outline-color", .own = "#0a141e", .around = "#c86432", .initial = "currentcolor", .to = "#64c8fa", .beside = "outline-style: solid" },
    .{ .name = "outline-width", .own = "8px", .around = "40px", .initial = "medium", .to = "100px", .beside = "outline-style: solid" },
    .{ .name = "outline-offset", .own = "8px", .around = "40px", .initial = "0px", .to = "100px", .beside = "outline-style: solid" },
    .{ .name = "outline-style", .own = "dashed", .around = "dotted", .initial = "none", .to = "solid" },
    .{ .name = "pointer-events", .own = "auto", .around = "none", .initial = "auto", .to = "none", .is_inherited = true },
    .{ .name = "padding-left", .own = "8px", .around = "40px", .initial = "0px", .to = "100px" },
    .{ .name = "margin-top", .own = "8px", .around = "40px", .initial = "0px", .to = "100px" },
    .{ .name = "top", .own = "8px", .around = "40px", .initial = "auto", .to = "100px", .beside = "position: relative" },
    .{ .name = "border-left-width", .own = "8px", .around = "40px", .initial = "medium", .to = "100px", .beside = "border-style: solid" },
    .{ .name = "border-top-left-radius", .own = "8px", .around = "40px", .initial = "0px", .to = "100px" },
    .{ .name = "gap", .own = "8px", .around = "calc(10% + 1px)", .initial = "normal", .to = "100px" },
    .{ .name = "row-gap", .own = "8px", .around = "40px", .initial = "normal", .to = "100px" },
    .{ .name = "column-gap", .own = "8px", .around = "min(40px, 10%)", .initial = "normal", .to = "100px" },
    .{ .name = "transform-origin", .own = "8px 4px 2px", .around = "10% 20px", .initial = "50% 50%", .to = "100px 60px 9px", .beside = "transform: scale(2)" },
    .{ .name = "perspective-origin", .own = "8px 4px", .around = "min(40px, 10%) 20px", .initial = "50% 50%", .to = "100px 60px" },
    .{ .name = "background-position", .own = "8px 4px", .around = "40px 10%, 20px", .initial = "0% 0%", .to = "100px 60px", .beside = "background-image: linear-gradient(red, blue)" },
    .{ .name = "background-position-x", .own = "8px", .around = "min(40px, 10%), 20px", .initial = "0%", .to = "100px", .beside = "background-image: linear-gradient(red, blue)" },
    .{ .name = "background-position-y", .own = "8px", .around = "40px", .initial = "0%", .to = "100px", .beside = "background-image: linear-gradient(red, blue)" },
    .{ .name = "background-size", .own = "8px 4px", .around = "min(40px, 10%) auto, cover", .initial = "auto", .to = "100px 60px", .beside = "background-image: linear-gradient(red, blue)" },
    .{ .name = "object-position", .own = "8px 4px", .around = "40px 10%", .initial = "50% 50%", .to = "100px 60px" },
    .{ .name = "border", .own = "8px solid #0a141e", .around = "40px solid #c86432", .initial = "medium none currentcolor", .agent = "0 solid currentcolor", .to = "100px solid #64c8fa" },
    .{ .name = "outline", .own = "8px solid #0a141e", .around = "40px dotted #c86432", .initial = "medium none currentcolor", .to = "100px solid #64c8fa" },
    .{ .name = "background", .own = "#0a141e", .around = "#c86432", .initial = "none", .to = "#64c8fa" },
    .{ .name = "border-inline-width", .own = "8px", .around = "40px", .initial = "medium", .to = "100px", .beside = "border-style: solid" },
    .{ .name = "border-end-start-radius", .own = "8px", .around = "10%", .initial = "0px", .to = "100px" },
    .{ .name = "padding-inline-start", .own = "8px", .around = "40px", .initial = "0px", .to = "100px" },
    .{ .name = "font-size", .own = "8px", .around = "40px", .initial = "medium", .to = "100px", .is_inherited = true },
    .{ .name = "shape-outside", .own = "inset(8px)", .around = "inset(40px)", .initial = "none", .to = "inset(100px)", .beside = "float: left" },
    .{ .name = "shape-margin", .own = "8px", .around = "40px", .initial = "0px", .to = "100px", .beside = "float: left" },
    .{ .name = "shape-image-threshold", .own = "0.2", .around = "0.6", .initial = "0", .to = "1", .beside = "float: left" },
    .{ .name = "column-rule-width", .own = "8px", .around = "40px", .initial = "medium", .to = "100px", .beside = "column-rule-style: solid" },
    .{ .name = "column-rule-color", .own = "#0a141e", .around = "#c86432", .initial = "currentcolor", .to = "#64c8fa", .beside = "column-rule-style: solid" },
    .{ .name = "--plain", .own = "8px", .around = "40px", .initial = "initial", .to = "100px", .beside = "width: var(--plain, 1px)", .is_inherited = true },
    .{ .name = "--length", .own = "8px", .around = "40px", .initial = "3px", .to = "100px", .beside = "width: var(--length)" },
    .{ .name = "--handed", .own = "8px", .around = "40px", .initial = "3px", .to = "100px", .beside = "width: var(--handed)", .is_inherited = true },
};

const Word = enum {
    initial,
    inherit,
    unset,
    revert,
    @"revert-layer",
    @"revert-rule",

    /// The value of `row` that it stands for in a keyframe, or in a starting
    /// style, neither of which is in a layer.
    fn valueOf(word: Word, row: *const Row, is_start: bool) []const u8 {
        return switch (word) {
            .initial => row.initial,
            .inherit => row.around,
            .unset => if (row.is_inherited) row.around else row.initial,
            .revert => if (row.is_inherited) row.around else if (is_start) row.agent orelse row.initial else row.initial,
            .@"revert-layer" => if (is_start) Word.valueOf(.revert, row, true) else row.own,
            .@"revert-rule" => row.own,
        };
    }
};

const page_sheet =
    \\@property --length { syntax: "<length>"; inherits: false; initial-value: 3px }
    \\@property --handed { syntax: "<length>"; inherits: true; initial-value: 3px }
    \\.around { color: #102030 }
    \\
;

/// What the element named `shown` of `window` shows, and the first keyframe or
/// the starting style that it runs from, by what they hold and not where.
fn momentOf(window: *const TestWindow) !u64 {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var hasher: std.hash.Wyhash = .init(0);
    figure.hashValue(&hasher, try Style.declared(arena.allocator(), &window.core.views.items(.tape)[0], examples.find(window, .named("shown"))));
    for (window.core.styles.?.views.items[0].motions.items) |motion| {
        var from: style.Keyframe = if (motion.animation) |animated| animated.keyframes.frames[0] else if (motion.starting) |starting| starting.values else continue;
        // A keyword gives a transform as a matrix, so what shows is compared.
        from.transform = null;
        from.functions = null;
        from.is_listed = false;
        figure.hashValue(&hasher, from);
    }
    for (window.core.scene.spatial.items) |spatial| for (spatial.planes.items) |plane| {
        for (std.mem.bytesAsSlice(f32, std.mem.asBytes(&plane.transform))) |cell| figure.hashValue(&hasher, @as(i32, @round(cell * 100)));
    };
    return hasher.final();
}

/// Fails where a keyword of `words` gives a property of `rows` something else
/// than the value it stands for.
fn expectWords(words: []const Word, is_start: bool) !void {
    var failed: usize = 0;
    for (&rows) |*row| for (words) |word| {
        if (try startOf(row, @tagName(word), is_start) == try startOf(row, word.valueOf(row, is_start), is_start)) continue;
        std.debug.print("{s}: {t} is not {s}\n", .{ row.name, word, word.valueOf(row, is_start) });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

/// `momentOf` an element whose motion of the property of `row` starts from `from`.
fn startOf(row: *const Row, from: []const u8, is_start: bool) !u64 {
    const sheet = try sheetOf(row, from, is_start);
    defer testing.allocator.free(sheet);
    var window = try examples.open(&page, sheet);
    defer window.deinit();
    return momentOf(&window);
}

test "a CSS-wide keyword in a keyframe gives each property what it stands for (css-cascade-5 §defaulting-keywords)" {
    try expectWords(std.enums.values(Word), false);
}

test "a CSS-wide keyword in @starting-style gives each property what it stands for (css-cascade-5 §defaulting-keywords)" {
    try expectWords(std.enums.values(Word), true);
}

test "a value that needs the element gives a keyframe and @starting-style what it computes to (css-transitions-2 §defining-before-change-style)" {
    const beside = "color: #102030; font-size: 20px; --length: 40px; --color: #0a141e; --bare: 4px solid; --fill: stretch";
    for (reads) |read| for (std.enums.values(Place)) |place| {
        if (read.only) |only| if (only != place) continue;
        const is_start = place == .starting_style;
        errdefer std.debug.print("{s}: {s}, in a {t}\n", .{ read.name, read.value, place });
        const row: Row = .{ .name = read.name, .own = "initial", .around = read.around, .initial = "", .to = "initial", .beside = beside };
        try testing.expectEqual(try startOf(&row, read.written, is_start), try startOf(&row, read.value, is_start));
        try testing.expect(try startOf(&row, "initial", is_start) != try startOf(&row, read.value, is_start));
    };
}

/// A value that needs the element, and one written out that is the same there.
/// WebKitGTK takes the two for the same.
const Read = struct { name: []const u8, value: []const u8, written: []const u8, around: []const u8 = "initial", only: ?Place = null };

const Place = enum { keyframe, starting_style };

const reads = [_]Read{
    .{ .name = "transform", .value = "translateX(2em)", .written = "translateX(40px)" },
    .{ .name = "transform", .value = "translateX(8px); transform: translateX(var(--length))", .written = "translateX(40px)" },
    .{ .name = "transform", .value = "translateX(8px); transform: translateX(2em) 2em", .written = "translateX(8px)" },
    .{ .name = "background-color", .value = "light-dark(var(--color), red)", .written = "#0a141e" },
    .{ .name = "background-color", .value = "currentcolor", .written = "#102030" },
    .{ .name = "border-color", .value = "var(--color)", .written = "#0a141e" },
    .{ .name = "border-inline-width", .value = "thin medium", .written = "1px 3px" },
    .{ .name = "box-shadow", .value = "1px 2px", .written = "#102030 1px 2px" },
    .{ .name = "text-shadow", .value = "1px 2px 1em currentcolor", .written = "#102030 1px 2px 20px" },
    .{ .name = "outline", .value = "1em solid", .written = "20px solid #102030" },
    .{ .name = "width", .value = "calc(100% - 1em)", .written = "calc(100% - 20px)" },
    .{ .name = "width", .value = "var(--fill)", .written = "stretch", .only = .keyframe },
    .{ .name = "clip-path", .value = "inset(1em)", .written = "inset(20px)" },
    .{ .name = "border", .value = "4px solid", .written = "4px solid #102030" },
    .{ .name = "border", .value = "var(--bare)", .written = "4px solid #102030" },
    .{ .name = "border", .value = "var(--bare) var(--color)", .written = "4px solid #0a141e" },
    .{ .name = "border", .value = "4px solid #0a141e; border: 8px nothing", .written = "4px solid #0a141e" },
    .{ .name = "outline", .value = "8px none", .written = "8px none #102030" },
    .{ .name = "box-shadow", .value = "1px var(--length)", .written = "#102030 1px 40px" },
    .{ .name = "color", .value = "#0a141e; color: var(--length)", .written = "inherit", .around = "#c86432" },
    .{ .name = "transform", .value = "translateX(8px); transform: var(--color) translateX(4px); rotate: 8deg", .written = "none; rotate: 8deg" },
    .{ .name = "transform", .value = "inherit; transform: 2em", .written = "inherit", .around = "translateX(40px)" },
    .{ .name = "border-color", .value = "currentcolor; color: #0000ff", .written = "#0000ff; color: #0000ff", .only = .starting_style },
    .{ .name = "border", .value = "4px solid; color: #0000ff", .written = "4px solid #0000ff; color: #0000ff", .only = .starting_style },
    .{ .name = "box-shadow", .value = "1px 2px; color: var(--color)", .written = "#0a141e 1px 2px; color: #0a141e", .only = .starting_style },
    .{ .name = "outline", .value = "1em solid currentcolor; font: 40px serif; color: #0000ff", .written = "40px solid #0000ff; font: 40px serif; color: #0000ff", .only = .starting_style },
};

const page: Element = .{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{.{ .box = .{ .id = .named("shown"), .classes = classes(&.{"shown"}) }, .text = "a" }} };

/// A sheet whose motion of the property of `row` starts from `from`, in a
/// keyframe or in a starting style.
fn sheetOf(row: *const Row, from: []const u8, is_start: bool) ![]u8 {
    var sheet: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer sheet.deinit();
    const out = &sheet.writer;
    try out.writeAll(page_sheet);
    try out.print(".around {{ {s}; {s}: {s} }} .shown {{ {s}; {s}: {s} }}\n", .{ row.beside, row.name, row.around, row.beside, row.name, row.own });
    if (is_start) {
        try out.print(".shown {{ {s}: {s}; transition: all 4s linear -1s allow-discrete }} @starting-style {{ .shown {{ {s}: {s} }} }}", .{ row.name, row.own, row.name, from });
    } else {
        try out.print(".shown {{ animation: move 4s linear -1s paused }} @keyframes move {{ from {{ {s}: {s} }} to {{ {s}: {s} }} }}", .{ row.name, from, row.name, row.to });
    }
    return sheet.toOwnedSlice();
}

/// A motion of the padding of an element inside one that has 40 px of it, and
/// the padding that WebKitGTK shows at the top and at the left a quarter of the
/// way to 100 px.
const Case = struct { []const u8, [2]f32 };

const keyframe_cases = [_]Case{
    .{ "@keyframes move { from { padding: 12px; padding-left: inherit; padding-top: revert-layer } to { padding: 100px } }", .{ 31, 55 } },
    .{ "@keyframes move { from { padding-left: inherit; padding: 12px } to { padding: 100px } }", .{ 34, 34 } },
    .{ "@keyframes move { from { padding: var(--none, inherit) } to { padding: 100px } }", .{ 55, 55 } },
    .{ "@keyframes move { from { padding: 12px; padding: var(--none) } to { padding: 100px } }", .{ 25, 25 } },
    .{ "@keyframes move { from { padding: 12px; padding: var(--p) } to { padding: 100px } } .shown { --p: red }", .{ 25, 25 } },
    .{ "@keyframes move { from { padding: 40px; padding-left: var(--p) } to { padding: 100px } } .shown { --p: red }", .{ 55, 25 } },
    .{ "@keyframes move { from { padding: var(--p); padding-left: 40px } to { padding: 100px } } .shown { --p: red }", .{ 25, 55 } },
    .{ "@keyframes move { from { padding: var(--p); padding: 2em foo } to { padding: 100px } } .shown { --p: 40px }", .{ 55, 55 } },
    .{ "@keyframes move { from { padding: 12px; padding-top: var(--p) } to { padding: 100px } } .shown { --p: {a{b:c}} }", .{ 25, 34 } },
    .{ "@keyframes move { from { padding-top: var(--p) } to { padding: 100px } } .shown { --p: a {b:c} padding-left: 40px }", .{ 25, 31 } },
    .{ "@keyframes move { from { padding: 40px; animation-timing-function: var(--none) } to { padding: 100px } }", .{ 55, 55 } },
    .{ "@keyframes move { from { all: inherit; padding-top: 0 } to { padding: 100px } }", .{ 25, 55 } },
    .{ "@keyframes move { from { padding: 12px; all: initial } to { padding: 100px } }", .{ 25, 25 } },
    .{ "@keyframes move { from { padding: inherit !important } to { padding: 100px } }", .{ 31, 31 } },
    .{ "@keyframes move { from { padding-inline-end: inherit } to { padding: 100px } } .shown { direction: rtl }", .{ 31, 55 } },
    .{ "@keyframes move { from { padding: inherit } to { padding: 100px } } .shown { zoom: 2 }", .{ 110, 110 } },
    .{ "@keyframes move { from { padding: revert-layer } to { padding: 100px } } .shown { zoom: 2 }", .{ 62, 62 } },
    .{ "@keyframes move { from { padding: initial } 50% { padding: revert-rule } to { padding: 100px } }", .{ 4, 4 } },
    .{ "@keyframes move { from { padding: inherit } to { padding: 100px } } .shown { padding-left: 8px !important }", .{ 55, 8 } },
    .{ "@keyframes move { from { padding: revert-layer } to { padding: 100px } } @keyframes over { from, to { padding: inherit } } .shown { animation: move 4s linear -1s paused, over 4s linear -1s paused; animation-composition: replace, add }", .{ 71, 71 } },
    .{ "@keyframes move { from, to { padding: 100px } } @keyframes over { from { padding: revert-layer } to { padding: 20px } } .shown { animation: move 4s linear -1s paused, over 4s linear -1s paused }", .{ 11, 11 } },
};

const starting_cases = [_]Case{
    .{ "@starting-style { .shown { padding: inherit } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: inherit !important } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding-left: inherit; padding-top: 12px } }", .{ 34, 55 } },
    .{ "@starting-style { .shown { all: initial } }", .{ 25, 25 } },
    .{ "@starting-style { .shown { padding: revert-layer } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding-inline-end: inherit; padding-inline-start: 0 } } .shown { direction: rtl }", .{ 100, 55 } },
    .{ "@starting-style { .shown { padding: inherit } } .shown { zoom: 2 }", .{ 110, 110 } },
    .{ ".shown { @starting-style { padding: unset } }", .{ 25, 25 } },
    .{ "@starting-style { .shown { padding: 2em } } .shown { font-size: 20px }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: 12px; padding-left: calc(1em + 20px) } } .shown { font-size: 20px }", .{ 34, 55 } },
    .{ "@starting-style { .shown { padding: 40px; padding: 2em foo } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: calc(40px * sibling-index()) } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: var(--p) } } .around { --p: 40px }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: var(--p) } } .shown { --p: 2em; font-size: 20px }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: var(--p) !important; padding: 12px } } .shown { --p: 40px }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: 12px; padding-inline-end: var(--p) } } .shown { direction: rtl; --p: 40px }", .{ 34, 55 } },
    .{ "@starting-style { .shown { padding: 12px; padding: var(--none) } }", .{ 25, 25 } },
    .{ "@starting-style { .shown { padding: 12px; padding: var(--p) } } .shown { --p: red }", .{ 25, 25 } },
    .{ "@starting-style { .shown { padding: 12px; padding-top: var(--p); padding-left: 40px } } .shown { --p: }", .{ 25, 55 } },
    .{ "@starting-style { .shown { padding: var(--p); padding-left: var(--q) } } .shown { --p: {a{b:c}}; --q: 40px }", .{ 25, 55 } },
    .{ "@starting-style { .shown { padding: var(--none, inherit) } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { padding: 40px } } .shown { zoom: 2 }", .{ 110, 110 } },
    .{ "@starting-style { .shown { padding: 12px; padding-left: 2em } } .shown { zoom: 2; font-size: 20px }", .{ 68, 110 } },
    .{ "@starting-style { .shown { padding: var(--p) } } .shown { zoom: 2; --p: 40px }", .{ 110, 110 } },
    .{ ".shown { --p: 80px } @starting-style { .shown { padding: var(--p); --p: 40px } }", .{ 55, 55 } },
    .{ ".shown.shown { --p: 80px } @starting-style { .shown { --p: 40px; padding: var(--p) } }", .{ 85, 85 } },
    .{ ".shown.shown { --p: 80px } @starting-style { .shown { --p: 40px !important; padding: var(--p) } }", .{ 55, 55 } },
    .{ ".shown { --p: 80px } @starting-style { .shown { --p: initial; padding: var(--p, 40px) } }", .{ 55, 55 } },
    .{ ".shown { --p: 80px } .around { --p: 40px } @starting-style { .shown { --p: inherit; padding: var(--p) } }", .{ 55, 55 } },
    .{ ".shown { --p: 80px; --q: var(--p) } @starting-style { .shown { --p: 40px; padding: var(--q) } }", .{ 55, 55 } },
    .{ ".shown { --p: 80px } @layer below { .shown { --p: 40px } } @starting-style { .shown { --p: revert-layer; padding: var(--p) } }", .{ 55, 55 } },
    .{ ".shown { font-size: 30px } .around { font-size: 10px } @starting-style { .shown { font-size: 2em; padding: 2em } }", .{ 55, 55 } },
    .{ ".shown.shown { font-size: 20px } @starting-style { .shown { font-size: 10px; padding: 2em } }", .{ 55, 55 } },
    .{ ".shown { font-size: 20px } @starting-style { .shown { font-size: 10px; --p: 4em; padding: var(--p) } }", .{ 55, 55 } },
    .{ "@starting-style { .shown { --f: 20px; font-size: var(--f); padding: 2em } }", .{ 55, 55 } },
    .{ ".shown { font-size: 30px } .around { font-size: 20px } @starting-style { .shown { font-size: inherit; padding: 2em } }", .{ 55, 55 } },
    .{ ".shown { font-size: 30px } @starting-style { .shown { font: 20px sans-serif; padding: 2em } }", .{ 55, 55 } },
    .{ ".shown { font-size: 20px } @starting-style { .shown { padding: 2em } } @starting-style { .shown { font-size: 10px } }", .{ 40, 40 } },
    .{ ".shown { zoom: 2; font-size: 30px } @starting-style { .shown { font-size: 20px; padding: 2em } }", .{ 110, 110 } },
    .{ ".around { zoom: 2; font-size: 10px } @starting-style { .shown { font-size: 2em; padding: 2em } }", .{ 110, 110 } },
    .{ "@starting-style { .shown { --p: 40px; font-size: 10px; padding: calc(var(--p) + 2em) } } .shown { --p: 20px; font-size: 20px }", .{ 70, 70 } },
};

test "a CSS-wide keyword in a keyframe and in @starting-style takes the sides, the layer, the flow and the zoom of a declaration (css-cascade-5 §defaulting-keywords)" {
    var failed: usize = 0;
    inline for (.{ keyframe_cases, starting_cases }, .{
        ".shown { padding: 8px; animation: move 4s linear -1s paused }",
        "@layer below { .shown { padding: 40px } } .shown { padding: 100px; transition: padding 4000s linear -1000s }",
    }) |cases, motion| for (cases) |case| {
        const sheet = try testing.allocator.print(".around {{ padding: 40px }} {s} {s}", .{ motion, case[0] });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&page, sheet);
        defer window.deinit();
        const padding = paddingOf(&window, .named("shown"));
        if (std.meta.eql(padding, case[1])) continue;
        std.debug.print("{s}: {any} is not {any}\n", .{ case[0], padding, case[1] });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

/// The padding of the element named `id` at the top and at the left.
fn paddingOf(window: *const TestWindow, id: Tape.Id) [2]f32 {
    const padding = window.core.views.items(.tape)[0].nodes.items(.layout)[examples.find(window, id)].padding;
    return .{ padding.top, padding.left };
}

/// The element `shown` inside an element that no rule names.
const deep: Element = .{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{.{ .box = .{}, .children = page.children }} };

test "a keyword, a var() and a color left out in a keyframe follow a state that changes a color, a shadow or a visibility alone, of the element and of one far around it" {
    const Followed = struct {
        root: *const Element,
        /// What the state changes.
        name: []const u8,
        word: []const u8,
        on: []const u8,
        off: []const u8,
        rule: []const u8,
        /// The shorthand that the keyframe declares, and what it says beside the
        /// color, where that is not `name`.
        shorthand: ?struct { []const u8, []const u8 } = null,
    };
    for ([_]Followed{
        .{ .root = &page, .name = "color", .word = "inherit", .on = "#c86432", .off = "#102030", .rule = ".around:hover" },
        .{ .root = &deep, .name = "color", .word = "unset", .on = "#c86432", .off = "#102030", .rule = ".around:hover" },
        .{ .root = &page, .name = "background-color", .word = "inherit", .on = "#c86432", .off = "transparent", .rule = ".around:hover" },
        .{ .root = &page, .name = "border-top-color", .word = "inherit", .on = "#c86432", .off = "#102030", .rule = ".around:hover" },
        .{ .root = &page, .name = "background-color", .word = "revert-layer", .on = "#c86432", .off = "transparent", .rule = ".shown:hover" },
        .{ .root = &deep, .name = "text-shadow", .word = "inherit", .on = "#c86432 1px 2px 3px", .off = "none", .rule = ".around:hover" },
        .{ .root = &deep, .name = "visibility", .word = "inherit", .on = "hidden", .off = "visible", .rule = ".around:has(.shown:hover)" },
        .{ .root = &deep, .name = "color", .word = "var(--none)", .on = "#c86432", .off = "#102030", .rule = ".around:hover" },
        .{ .root = &deep, .name = "text-shadow", .word = "var(--none)", .on = "#c86432 1px 2px 3px", .off = "none", .rule = ".around:hover" },
        .{ .root = &deep, .name = "visibility", .word = "var(--none)", .on = "hidden", .off = "visible", .rule = ".around:has(.shown:hover)" },
        .{ .root = &page, .name = "color", .word = "currentcolor", .on = "#c86432", .off = "#102030", .rule = ".shown:hover", .shorthand = .{ "background-color", "" } },
        .{ .root = &page, .name = "color", .word = "", .on = "#c86432", .off = "#102030", .rule = ".shown:hover", .shorthand = .{ "border", "4px solid" } },
        .{ .root = &deep, .name = "color", .word = "", .on = "#c86432", .off = "#102030", .rule = ".around:hover", .shorthand = .{ "border", "4px solid" } },
    }) |case| {
        const name, const beside = case.shorthand orelse .{ case.name, "" };
        var wanted: [2]u64 = undefined;
        for (&wanted, [_][]const u8{ case.off, case.on }) |*moment, from| moment.* = try followedBy(case.root, name, beside, from, "", null);
        const rule = try testing.allocator.print("{s} {{ {s}: {s} }}", .{ case.rule, case.name, case.on });
        defer testing.allocator.free(rule);
        errdefer std.debug.print("{s}: {s} of {s}\n", .{ case.name, case.word, case.rule });
        for ([_]usize{ 0, 1 }) |i| try testing.expectEqual(wanted[i], try followedBy(case.root, name, beside, case.word, rule, i == 1));
    }
}

/// What the first keyframe of `shown`, which gives `name` the value `from` after
/// `beside`, holds by a hash, once the pointer went where `is_over` says.
fn followedBy(root: *const Element, name: []const u8, beside: []const u8, from: []const u8, rule: []const u8, is_over: ?bool) !u64 {
    const sheet = try testing.allocator.print(
        \\{s} .around, .shown {{ width: 300px; height: 300px; border-width: 1px }} {s}
        \\.shown {{ visibility: visible; animation: move 4s linear -1s paused }} @keyframes move {{ from {{ {s}: {s} {s} }} }}
    , .{ page_sheet, rule, name, beside, from });
    defer testing.allocator.free(sheet);
    var window = try examples.open(root, sheet);
    defer window.deinit();
    if (is_over) |over| for ([_]bool{ !over, over }) |is_in| {
        try window.dispatch(.{ .pointer_move = .{ .x = if (is_in) 50 else 1500, .y = 50 } });
        try window.frame();
    };
    var hasher: std.hash.Wyhash = .init(0);
    figure.hashValue(&hasher, window.core.styles.?.views.items[0].motions.items[0].animation.?.keyframes.frames[0]);
    return hasher.final();
}

test "inherit in a keyframe, and inherit, var() and what a starting style makes of one in @starting-style follow a parent that changes alone (css-cascade-5 §inheriting)" {
    var window = try examples.open(&page,
        \\.around { padding: 40px; width: 300px; height: 300px } .around:hover { padding: 80px }
        \\.shown { animation: move 4s linear -1s paused }
        \\@keyframes move { from { padding: inherit } to { padding: 100px } }
    );
    defer window.deinit();
    var starting = try examples.open(&page,
        \\.around { padding: 40px; width: 300px; height: 300px } .around:hover { padding: 80px }
        \\.shown { display: none; padding: 100px; transition: padding 4000s linear -1000s } .around:hover .shown { display: flex }
        \\@starting-style { .shown { padding: inherit } }
    );
    defer starting.deinit();
    var custom = try examples.open(&page,
        \\.around { --p: 40px; width: 300px; height: 300px } .around:hover { --p: 80px }
        \\.shown { display: none; padding: 100px; transition: padding 4000s linear -1000s } .around:hover .shown { display: flex }
        \\@starting-style { .shown { padding: var(--p) } }
    );
    defer custom.deinit();
    var own = try examples.open(&page,
        \\.around { --p: 40px; width: 300px; height: 300px } .around:hover { --p: 80px }
        \\.shown { display: none; padding: 100px; transition: padding 4000s linear -1000s } .around:hover .shown { display: flex }
        \\@starting-style { .shown { --q: var(--p); font-size: calc(var(--q) / 4); padding: 4em } }
    );
    defer own.deinit();
    for ([_]f32{ 1500, 50, 1500, 50 }, [_]f32{ 55, 85, 55, 85 }, 0..) |x, wanted, i| {
        for ([_]*TestWindow{ &window, &starting, &custom, &own }) |each| {
            try each.dispatch(.{ .pointer_move = .{ .x = x, .y = 50 } });
            try each.frame();
        }
        try testing.expectEqual([2]f32{ wanted, wanted }, paddingOf(&window, .named("shown")));
        if (i % 2 == 1) for ([_]*const TestWindow{ &starting, &custom, &own }) |each| try testing.expectEqual([2]f32{ wanted, wanted }, paddingOf(each, .named("shown")));
    }
}

test "a frame of an animation whose keyframes hold CSS-wide keywords allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, examples.Page, .{ .root = &page }, .{ .sheet =
        \\.around { padding: 40px }
        \\.shown { padding: 8px; animation: move 1s linear infinite }
        \\@keyframes move { from { padding: inherit; transform: inherit; box-shadow: unset } 50% { padding: revert-layer } to { padding: 100px; margin: initial } }
    });
    defer window.deinit();
    try window.frame();
    for (1..12) |step| {
        const before = failing;
        try window.runTimers(.fromNanoseconds(@as(i96, step) * 110 * std.time.ns_per_ms));
        try window.runFrameTimers();
        try window.frame();
        if (step < 3) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
