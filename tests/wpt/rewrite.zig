//! What a page's sheet says to zui, where the page means something else by
//! it. An HTML page reads the names of elements and attributes, and the
//! values of some attributes, in any case (HTML §4.16.2), and `initial` is
//! CSS's initial value, where a program's is zui's own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const tokenizer = zui.css.tokenizer;
const Sheet = zui.css.Sheet;

/// The attributes whose values a selector compares in any ASCII case.
const folded = std.StaticStringMap(void).initComptime(.{
    .{"accept"},   .{"accept-charset"}, .{"align"},     .{"alink"},    .{"axis"},     .{"bgcolor"}, .{"charset"},
    .{"checked"},  .{"clear"},          .{"codetype"},  .{"color"},    .{"compact"},  .{"declare"}, .{"defer"},
    .{"dir"},      .{"direction"},      .{"disabled"},  .{"enctype"},  .{"face"},     .{"frame"},   .{"hreflang"},
    .{"language"}, .{"http-equiv"},     .{"lang"},      .{"link"},     .{"media"},    .{"method"},  .{"multiple"},
    .{"nohref"},   .{"noresize"},       .{"noshade"},   .{"nowrap"},   .{"readonly"}, .{"rel"},     .{"rev"},
    .{"rules"},    .{"scope"},          .{"scrolling"}, .{"selected"}, .{"shape"},    .{"target"},  .{"text"},
    .{"type"},     .{"valign"},         .{"valuetype"}, .{"vlink"},
});

/// Text to put in the place of the bytes of a sheet from `start` to `end`.
const Edit = struct {
    start: usize,
    end: usize,
    text: []const u8,

    fn isBefore(_: void, a: Edit, b: Edit) bool {
        return a.start < b.start;
    }
};

/// `source`, the sheet of a page, as zui is to read it, with the names in
/// lowercase where the page `is_html`. `arena` holds the text.
pub fn rewrite(arena: Allocator, source: [:0]const u8, is_html: bool) Allocator.Error![:0]const u8 {
    const text = try arena.dupeSentinel(u8, source, 0);
    const sheet: Sheet = try .parseRecovering(arena, source);
    var edits: std.ArrayList(Edit) = .empty;
    if (is_html) try foldNames(arena, &sheet, text, &edits);
    for (sheet.declarations) |declaration| try writeInitial(arena, &sheet, declaration, &edits);
    for (sheet.rules) |rule| {
        if (rule.kind != .style or !selectsRoot(&sheet, rule.selectors)) continue;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| try writeRootSize(arena, &sheet, declaration, &edits);
    }
    if (edits.items.len == 0) return text;
    std.mem.sort(Edit, edits.items, {}, Edit.isBefore);
    var out: std.ArrayList(u8) = .empty;
    var from: usize = 0;
    for (edits.items) |edit| {
        try out.appendSlice(arena, text[from..edit.start]);
        try out.appendSlice(arena, edit.text);
        from = edit.end;
    }
    try out.appendSlice(arena, text[from..]);
    return out.toOwnedSliceSentinel(arena, 0);
}

/// Puts the names of the type and attribute selectors of `sheet` and of its
/// `attr()` in lowercase in `text`, and adds an `i` after each value that
/// compares in any case.
fn foldNames(arena: Allocator, sheet: *const Sheet, text: []u8, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    for (sheet.selectors) |part| switch (part) {
        .type => |named| lower(text, named.name),
        .attribute => |attribute| {
            lower(text, attribute.name);
            if (attribute.matcher == .exists or attribute.case != .default) continue;
            if (!folded.has(text[attribute.name.start..attribute.name.end])) continue;
            const at = attribute.value.end;
            try edits.append(arena, .{ .start = at, .end = at, .text = " i" });
        },
        else => {},
    };
    for (sheet.tokens, 0..) |token, i| {
        if (token.tag != .function or !tokenizer.eqlKeyword(text[token.loc.start .. token.loc.end - 1], "attr")) continue;
        for (sheet.tokens[i + 1 ..]) |after| switch (after.tag) {
            .whitespace => {},
            .ident => break lower(text, after.loc),
            else => break,
        };
    }
}

fn lower(text: []u8, name: tokenizer.Token.Loc) void {
    for (text[name.start..name.end]) |*byte| byte.* = std.ascii.toLower(byte.*);
}

/// Whether each selector of `list` is `html` or `:root` alone.
fn selectsRoot(sheet: *const Sheet, list: Sheet.Range) bool {
    const parts = sheet.selectors;
    var at = list.start;
    while (at < list.end) : (at = parts[at].complex.end) {
        if (parts[at].complex.end != at + 2) return false;
        const is_root = switch (parts[at + 1]) {
            .type => |named| std.ascii.eqlIgnoreCase(named.name.slice(sheet.source), "html"),
            .pseudo_class => |pseudo| pseudo.kind == .root,
            else => false,
        };
        if (!is_root) return false;
    }
    return true;
}

/// Writes in pixels what `declaration`, one of the root's, takes of the
/// initial font size when it sets the font size.
fn writeRootSize(arena: Allocator, sheet: *const Sheet, declaration: Sheet.Declaration, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    if (!std.ascii.eqlIgnoreCase(sheet.propertyName(declaration), "font-size")) return;
    for (sheet.tokens[declaration.value.start..declaration.value.end]) |token| {
        const word = token.loc.slice(sheet.source);
        const share: f64 = switch (token.tag) {
            .percentage => 0.01,
            .dimension => if (tokenizer.eqlKeyword(tokenizer.unit(word), "em") or tokenizer.eqlKeyword(tokenizer.unit(word), "rem")) 1 else continue,
            else => continue,
        };
        const text = try arena.print("{d}px", .{tokenizer.numberValue(word) * share * medium});
        try edits.append(arena, .{ .start = token.loc.start, .end = token.loc.end, .text = text });
    }
}

/// The size of `font-size: medium` in pixels, CSS's initial value.
const medium = 16;

/// Writes out CSS's initial value of `display`, `font-family` and
/// `font-size` where `declaration` asks for it, by a shorthand too.
fn writeInitial(arena: Allocator, sheet: *const Sheet, declaration: Sheet.Declaration, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    if (declaration.value.len() != 1) return;
    const value = sheet.tokens[declaration.value.start];
    const word = value.loc.slice(sheet.source);
    const is_initial = tokenizer.eqlKeyword(word, "initial");
    if (value.tag != .ident or !(is_initial or tokenizer.eqlKeyword(word, "unset"))) return;
    const name = sheet.propertyName(declaration);
    if (std.ascii.eqlIgnoreCase(name, "display")) {
        try edits.append(arena, .{ .start = value.loc.start, .end = value.loc.end, .text = "inline" });
    } else if (std.ascii.eqlIgnoreCase(name, "font-family") and is_initial) {
        try edits.append(arena, .{ .start = value.loc.start, .end = value.loc.end, .text = "serif" });
    } else if (std.ascii.eqlIgnoreCase(name, "font-size") and is_initial) {
        try edits.append(arena, .{ .start = value.loc.start, .end = value.loc.end, .text = "medium" });
    } else if (std.ascii.eqlIgnoreCase(name, "font") and is_initial) {
        const rest = if (declaration.important) " !important; font-family: serif !important; font-size: medium" else "; font-family: serif; font-size: medium";
        try edits.append(arena, .{ .start = value.loc.end, .end = value.loc.end, .text = rest });
    } else if (std.ascii.eqlIgnoreCase(name, "all")) {
        // `unset` leaves the font as it inherits.
        const rest = if (declaration.important)
            if (is_initial) " !important; display: inline !important; font-family: serif !important; font-size: medium" else " !important; display: inline"
        else if (is_initial) "; display: inline; font-family: serif; font-size: medium" else "; display: inline";
        try edits.append(arena, .{ .start = value.loc.end, .end = value.loc.end, .text = rest });
    }
}

fn expectRewritten(expected: []const u8, source: [:0]const u8, is_html: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(expected, try rewrite(arena.allocator(), source, is_html));
}

test "an HTML page compares the names of a sheet, and some values, in any case" {
    const source = "DIV[Lang=es] > P:is([TYPE=\"a\"], [ID=X]), [lang=en s] { width: ATTR(Data-W PX); content: \"DIV\" }";
    try expectRewritten("div[lang=es i] > p:is([type=\"a\" i], [id=X]), [lang=en s] { width: ATTR(data-w PX); content: \"DIV\" }", source, true);
    try expectRewritten(source, source, false);
}

test "initial is CSS's initial value and not zui's" {
    try expectRewritten("p { display: inline; color: initial }", "p { display: initial; color: initial }", false);
    try expectRewritten("p { all: initial; display: inline; font-family: serif; font-size: medium; width: 1px }", "p { all: initial; width: 1px }", false);
    try expectRewritten("p { all: unset !important; display: inline !important }", "p { all: unset !important }", false);
    try expectRewritten("p { font: initial; font-family: serif; font-size: medium; width: 1px }", "p { font: initial; width: 1px }", false);
    try expectRewritten("p { font: initial !important; font-family: serif !important; font-size: medium !important }", "p { font: initial !important }", false);
    try expectRewritten("p { font: unset }", "p { font: unset }", false);
}

test "the root's font size is relative to CSS's initial value and not zui's" {
    try expectRewritten("html, :root { font-size: 32px }", "html, :root { font-size: 2em }", false);
    try expectRewritten(":root { font-size: calc(16px + 4px) }", ":root { font-size: calc(1rem + 25%) }", false);
    try expectRewritten("html, p { font-size: 2em }", "html, p { font-size: 2em }", false);
}
