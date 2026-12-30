//! What the text of a value is, by its tokens alone. Modelled on
//! std/zig/primitives.zig, which answers by a name alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css = @import("zui").css;
const Token = css.tokenizer.Token;
const Tokenizer = css.tokenizer.Tokenizer;
const Reader = @typeInfo(@typeInfo(@TypeOf(css.color.parseColor)).@"fn".param_types[0].?).pointer.child;

/// Whether `text` can be the value of a declaration: no bracket closes that
/// none opens, and no `;` or `!` stands outside brackets (CSS Syntax Level 3
/// §parse-list-of-declarations).
pub fn isValue(arena: Allocator, text: []const u8) Allocator.Error!bool {
    var tokenizer: Tokenizer = .init(try arena.dupeSentinel(u8, text, 0));
    var open: std.ArrayList(Token.Tag) = .empty;
    var is_empty = true;
    while (true) {
        const token = tokenizer.next();
        switch (token.tag) {
            .eof => return !is_empty,
            .whitespace => continue,
            .bad_string, .bad_url => return false,
            .function, .l_paren => try open.append(arena, .r_paren),
            .l_bracket => try open.append(arena, .r_bracket),
            .l_brace => try open.append(arena, .r_brace),
            .r_paren, .r_bracket, .r_brace => if (open.pop() != token.tag) return false,
            .semicolon => if (open.items.len == 0) return false,
            .delim => if (open.items.len == 0 and text[token.loc.start] == '!') return false,
            else => {},
        }
        is_empty = false;
    }
}

/// Whether `text` is made of keywords alone.
pub fn isWords(text: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, text, whitespace);
    var count: usize = 0;
    while (it.next()) |word| : (count += 1) {
        for (word, 0..) |c, i| if (!std.ascii.isAlphabetic(c) and c != '-' and c != '_' and (i == 0 or !std.ascii.isDigit(c))) return false;
    }
    return count != 0;
}

/// Whether two texts of keywords hold the same ones.
pub fn isSameWords(a: []const u8, b: []const u8) bool {
    var x = std.mem.tokenizeAny(u8, a, whitespace);
    var y = std.mem.tokenizeAny(u8, b, whitespace);
    while (true) {
        const word = x.next() orelse return y.next() == null;
        if (!std.ascii.eqlIgnoreCase(word, y.next() orelse return false)) return false;
    }
}

/// Whether `text` is a keyword that names a color, of which two may name one.
pub fn isColor(text: []const u8) bool {
    var buffer: [64:0]u8 = undefined;
    if (text.len > buffer.len) return false;
    @memcpy(buffer[0..text.len], text);
    buffer[text.len] = 0;
    var tokenizer: Tokenizer = .init(buffer[0..text.len :0]);
    const tokens = [_]Token{tokenizer.next()};
    var reader: Reader = .{ .tokens = &tokens, .source = buffer[0..text.len :0] };
    if (css.color.parseColor(&reader, .{ .current = .fromColor(.rgb(0)) }) != null) return true;
    return for (@typeInfo(css.color.SystemColor).@"enum".field_names) |name| {
        // A system color is a word without the `_`.
        var letters: [64]u8 = undefined;
        const len = name.len - std.mem.replace(u8, name, "_", "", &letters);
        if (std.ascii.eqlIgnoreCase(letters[0..len], text)) break true;
    } else false;
}

/// The text that every name of what `text`, keywords of `property`, says has in
/// common, by the property's specification, in what a page is shown as here:
/// lines that run to the right and down, and boxes of CSS. Any two colors have
/// one, since two keywords may name one color.
pub fn meaningOf(arena: Allocator, property: []const u8, text: []const u8) Allocator.Error![]const u8 {
    if (isColor(text)) return "a color";
    if (std.mem.eql(u8, property, "position-area")) if (areaOf(text)) |area| return arena.print("{t} {t}", .{ area[0], area[1] });
    const words = try std.mem.join(arena, " ", try canonical(arena, property, text));
    for (words) |*c| c.* = std.ascii.toLower(c.*);
    return words;
}

/// A keyword that has the meaning of another in the properties whose names
/// start with one of `properties`.
const Alias = struct {
    properties: []const []const u8,
    word: []const u8,
    meant: []const u8,

    fn isOf(alias: Alias, property: []const u8) bool {
        return for (alias.properties) |prefix| {
            if (std.mem.startsWith(u8, property, prefix)) break true;
        } else false;
    }
};

const aliases = [_]Alias{
    // css-box-4 §float and css-page-floats-3 §float-property.
    .{ .properties = &.{ "float", "clear" }, .word = "inline-start", .meant = "left" },
    .{ .properties = &.{ "float", "clear" }, .word = "inline-end", .meant = "right" },
    // css-values-5 §position.
    .{ .properties = &.{"background-position-"}, .word = "x-start", .meant = "left" },
    .{ .properties = &.{"background-position-"}, .word = "x-end", .meant = "right" },
    .{ .properties = &.{"background-position-"}, .word = "y-start", .meant = "top" },
    .{ .properties = &.{"background-position-"}, .word = "y-end", .meant = "bottom" },
    // css-masking-1 §typedef-geometry-box: of an element with a box of CSS.
    .{ .properties = &.{ "clip-path", "mask", "offset-path" }, .word = "stroke-box", .meant = "border-box" },
    .{ .properties = &.{ "clip-path", "mask", "offset-path" }, .word = "view-box", .meant = "border-box" },
    .{ .properties = &.{ "clip-path", "mask", "offset-path" }, .word = "fill-box", .meant = "content-box" },
    // css-images-3 §image-rendering, which only a lack of time tells apart.
    .{ .properties = &.{"image-rendering"}, .word = "high-quality", .meant = "smooth" },
    // css-align-3 §justify-items-property: with none to inherit.
    .{ .properties = &.{ "justify-items", "place-items" }, .word = "legacy", .meant = "normal" },
    // css-ui-4 §outline-style lets `auto` be any style.
    .{ .properties = &.{"outline"}, .word = "auto", .meant = "solid" },
};

/// The keywords of `text` with each that is another's name written as that,
/// and those whose order says nothing in the order of the alphabet.
fn canonical(arena: Allocator, property: []const u8, text: []const u8) Allocator.Error![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    const is_alignment = for ([_][]const u8{ "align-", "justify-", "place-" }) |prefix| {
        if (std.mem.startsWith(u8, property, prefix)) break true;
    } else false;
    var it = std.mem.tokenizeAny(u8, text, whitespace);
    while (it.next()) |written| {
        // css-align-3 §overflow-values: `unsafe` is what a box that does not
        // scroll does of itself, and what starts where its container does
        // never runs over that side.
        if (is_alignment and std.ascii.eqlIgnoreCase(written, "unsafe")) continue;
        if (is_alignment and std.ascii.eqlIgnoreCase(written, "safe")) {
            const next = it.peek() orelse "";
            if (std.ascii.endsWithIgnoreCase(next, "start") or std.ascii.eqlIgnoreCase(next, "normal")) continue;
        }
        try words.append(arena, for (aliases) |alias| {
            if (std.ascii.eqlIgnoreCase(alias.word, written) and alias.isOf(property)) break alias.meant;
        } else written);
    }
    if (is_alignment and words.items.len % 2 == 0) {
        // One value stands for both axes of a `place-` shorthand.
        const half = words.items.len / 2;
        if (for (words.items[0..half], words.items[half..]) |x, y| {
            if (!std.ascii.eqlIgnoreCase(x, y)) break false;
        } else true) words.items.len = half;
    }
    if (std.mem.eql(u8, property, "display")) for (words.items) |*word| {
        // css-display-4 §the-display-properties.
        const prefix = "inline-";
        if (word.len > prefix.len and std.ascii.startsWithIgnoreCase(word.*, prefix)) {
            word.* = word.*[prefix.len..];
            try words.append(arena, "inline");
            break;
        }
    };
    for ([_][]const u8{ "display", "hanging-punctuation", "grid-lanes-direction" }) |name| {
        if (std.mem.eql(u8, property, name)) std.mem.sort([]const u8, words.items, {}, isBefore);
    }
    return words.items;
}

fn isBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.ascii.lessThanIgnoreCase(a, b);
}

/// Where a `position-area` stands across and down, as the keywords of one
/// axis (css-anchor-position-1 §typedef-position-area).
fn areaOf(text: []const u8) ?[2]Span {
    var found: [2]?Part = @splat(null);
    var it = std.mem.tokenizeAny(u8, text, whitespace);
    for (&found) |*part| part.* = Part.of(it.next() orelse break) orelse return null;
    if (it.next() != null) return null;
    const first = found[0] orelse return null;
    const second = found[1] orelse return switch (first.axis) {
        .across => .{ first.span, .all },
        .down => .{ .all, first.span },
        // `center` and `span-all` stand on either axis, and so does a word with none.
        .either => if (first.span == .all) .{ .all, .all } else .{ first.span, first.span },
    };
    if (first.axis == .across or second.axis == .down) return .{ first.span, second.span };
    return .{ second.span, first.span };
}

const Span = enum { start, center, end, to_start, to_end, all };

const Part = struct {
    axis: enum { across, down, either },
    span: Span,

    fn of(written: []const u8) ?Part {
        var buffer: [32]u8 = undefined;
        if (written.len > buffer.len) return null;
        std.ascii.lowerString(buffer[0..written.len], written);
        var word: []const u8 = buffer[0..written.len];
        if (std.mem.eql(u8, word, "center")) return .{ .axis = .either, .span = .center };
        if (std.mem.eql(u8, word, "span-all")) return .{ .axis = .either, .span = .all };
        const is_span = std.mem.startsWith(u8, word, "span-");
        if (is_span) word = word["span-".len..];
        if (std.mem.startsWith(u8, word, "self-")) word = word["self-".len..];
        const sides = [_]struct { []const u8, @FieldType(Part, "axis"), bool }{
            .{ "left", .across, false },         .{ "right", .across, true },      .{ "top", .down, false },          .{ "bottom", .down, true },
            .{ "x-start", .across, false },      .{ "x-end", .across, true },      .{ "y-start", .down, false },      .{ "y-end", .down, true },
            .{ "x-self-start", .across, false }, .{ "x-self-end", .across, true }, .{ "y-self-start", .down, false }, .{ "y-self-end", .down, true },
            .{ "inline-start", .across, false }, .{ "inline-end", .across, true }, .{ "block-start", .down, false },  .{ "block-end", .down, true },
            .{ "start", .either, false },        .{ "end", .either, true },
        };
        return for (sides) |side| {
            if (!std.mem.eql(u8, side[0], word)) continue;
            break .{ .axis = side[1], .span = if (is_span) (if (side[2]) .to_end else .to_start) else if (side[2]) .end else .start };
        } else null;
    }
};

/// Two values of the longhand `name` that differ from each other, or null
/// where none are known.
pub fn samplesOf(name: []const u8) ?[2][]const u8 {
    if (samples.get(name)) |found| return found;
    for (suffixes) |suffix| if (std.mem.endsWith(u8, name, suffix[0])) return suffix[1];
    return null;
}

const lengths: [2][]const u8 = .{ "3px", "5px" };
const numbers: [2][]const u8 = .{ "3", "5" };
const pictures: [2][]const u8 = .{ "linear-gradient(red, red)", "linear-gradient(blue, blue)" };
const places: [2][]const u8 = .{ "3px 4px", "5px 6px" };

const samples = std.StaticStringMap([2][]const u8).initComptime(.{
    .{ "animation-name", .{ "sample-a", "sample-b" } },
    .{ "animation-timeline", .{ "--a", "--b" } },
    .{ "background-attachment", .{ "fixed", "local" } },
    .{ "border-image-repeat", .{ "round", "space" } },
    .{ "border-image-width", numbers },
    .{ "flex-basis", lengths },
    .{ "flex-direction", .{ "column", "row-reverse" } },
    .{ "flex-grow", numbers },
    .{ "flex-shrink", numbers },
    .{ "flex-wrap", .{ "wrap", "wrap-reverse" } },
    .{ "grid-auto-flow", .{ "column", "row dense" } },
    .{ "grid-column-end", numbers },
    .{ "grid-column-start", numbers },
    .{ "grid-row-end", numbers },
    .{ "grid-row-start", numbers },
    .{ "grid-template-areas", .{ "\"a\"", "\"b\"" } },
    .{ "list-style-position", .{ "inside", "outside" } },
    .{ "list-style-type", .{ "square", "decimal" } },
    .{ "mask-border-mode", .{ "luminance", "alpha" } },
    .{ "mask-border-repeat", .{ "round", "space" } },
    .{ "mask-border-width", numbers },
    .{ "mask-composite", .{ "subtract", "exclude" } },
    .{ "mask-mode", .{ "luminance", "alpha" } },
    .{ "offset-path", .{ "path(\"M0 0H3\")", "path(\"M0 0H5\")" } },
    .{ "offset-rotate", .{ "3deg", "5deg" } },
    .{ "position-try-fallbacks", .{ "flip-block", "flip-inline" } },
    .{ "position-try-order", .{ "most-width", "most-height" } },
    .{ "text-box-edge", .{ "cap alphabetic", "ex text" } },
    .{ "text-box-trim", .{ "trim-start", "trim-end" } },
    .{ "text-decoration-line", .{ "underline", "overline" } },
    .{ "transition-property", .{ "width", "height" } },
});

/// `samples` by the end of a name.
const suffixes = [_]struct { []const u8, [2][]const u8 }{
    .{ "-color", .{ "rgb(1, 2, 3)", "rgb(4, 5, 6)" } },
    .{ "-style", .{ "dashed", "dotted" } },
    .{ "-image", pictures },
    .{ "-source", pictures },
    .{ "-outset", numbers },
    .{ "-slice", numbers },
    .{ "-shape", .{ "bevel", "notch" } },
    .{ "-repeat", .{ "repeat-x", "repeat-y" } },
    .{ "-clip", .{ "content-box", "padding-box" } },
    .{ "-origin", .{ "content-box", "border-box" } },
    .{ "-position", places },
    .{ "-size", places },
    .{ "-anchor", places },
    .{ "align-content", .{ "center", "end" } },
    .{ "align-items", .{ "center", "end" } },
    .{ "align-self", .{ "center", "end" } },
    .{ "justify-content", .{ "center", "end" } },
    .{ "justify-items", .{ "center", "end" } },
    .{ "justify-self", .{ "center", "end" } },
    .{ "-delay", .{ "3s", "5s" } },
    .{ "-duration", .{ "3s", "5s" } },
    .{ "-timing-function", .{ "linear", "ease-in" } },
    .{ "-behavior", .{ "allow-discrete", "normal" } },
    .{ "-iteration-count", numbers },
    .{ "-fill-mode", .{ "both", "forwards" } },
    .{ "-play-state", .{ "paused", "running" } },
    .{ "animation-direction", .{ "reverse", "alternate" } },
    .{ "-range-start", .{ "10%", "20%" } },
    .{ "-range-end", .{ "10%", "20%" } },
    .{ "-width", lengths },
    .{ "-height", lengths },
    .{ "-radius", lengths },
    .{ "-gap", lengths },
    .{ "-start", lengths },
    .{ "-end", lengths },
    .{ "-left", lengths },
    .{ "-right", lengths },
    .{ "-top", lengths },
    .{ "-bottom", lengths },
    .{ "-columns", lengths },
    .{ "-rows", lengths },
    .{ "-thickness", lengths },
    .{ "-distance", lengths },
    .{ "left", lengths },
    .{ "right", lengths },
    .{ "top", lengths },
    .{ "bottom", lengths },
    .{ "width", lengths },
    .{ "height", lengths },
};

const whitespace = " \t\n\r\x0c";

/// Adds to `found` each name and string that `text` holds outside brackets, as
/// written.
pub fn names(arena: Allocator, text: []const u8, found: *std.array_hash_map.String(void)) Allocator.Error!void {
    var tokenizer: Tokenizer = .init(try arena.dupeSentinel(u8, text, 0));
    var depth: usize = 0;
    while (true) {
        const token = tokenizer.next();
        switch (token.tag) {
            .eof => return,
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => depth -|= 1,
            .ident, .string => if (depth == 0) try found.put(arena, try arena.dupe(u8, token.loc.slice(text)), {}),
            else => {},
        }
    }
}

test isValue {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ "red", "calc(1px + 2px", "a [b;c]", "\"!\"" }) |text| try std.testing.expect(try isValue(arena, text));
    for ([_][]const u8{ "", " ", "red;", "red !important", "1px)", "url(a b)" }) |text| try std.testing.expect(!try isValue(arena, text));
}

test isWords {
    try std.testing.expect(isWords("inline flow-root"));
    try std.testing.expect(!isWords("1px"));
    try std.testing.expect(!isWords("\"a\""));
    try std.testing.expect(!isWords(""));
}

test isSameWords {
    try std.testing.expect(isSameWords("Inline  Flow", "inline flow"));
    try std.testing.expect(!isSameWords("inline", "inline flow"));
}

test isColor {
    try std.testing.expect(isColor("red"));
    try std.testing.expect(!isColor("auto"));
}

test meaningOf {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { []const u8, []const u8, []const u8, bool }{
        .{ "color", "red", "blue", true },
        .{ "float", "inline-start", "left", true },
        .{ "float", "inline-start", "right", false },
        .{ "background-position-x", "x-end", "right", true },
        .{ "background-position-y", "y-end", "top", false },
        .{ "text-align", "inline-start", "left", false },
        .{ "align-self", "unsafe center", "Center", true },
        .{ "align-self", "safe center", "center", false },
        .{ "place-self", "center center", "center", true },
        .{ "justify-items", "legacy", "normal", true },
        .{ "justify-items", "legacy center", "center", false },
        .{ "justify-self", "legacy", "normal", false },
        .{ "display", "inline grid-lanes", "inline-grid-lanes", true },
        .{ "hanging-punctuation", "last first", "first last", true },
        .{ "position-area", "inline-start", "span-all start", true },
        .{ "position-area", "top left", "start start", true },
        .{ "position-area", "start end", "end start", false },
    };
    for (cases) |case| {
        const property, const a, const b, const is_same = case;
        try std.testing.expectEqual(is_same, std.mem.eql(u8, try meaningOf(arena, property, a), try meaningOf(arena, property, b)));
    }
}

test samplesOf {
    try std.testing.expectEqualStrings("3px", samplesOf("margin-left").?[0]);
    try std.testing.expectEqualStrings("dashed", samplesOf("border-top-style").?[0]);
    try std.testing.expectEqual(null, samplesOf("quotes"));
}
