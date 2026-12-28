//! What a page's sheet says to zui, where the page means something else by
//! it. An HTML page reads the names of elements and attributes, and the
//! values of some attributes, in any case (HTML §4.16.2), and `initial`,
//! `revert`, a line with no style and the font of a list with no font here
//! are CSS's, where a program's are zui's own. A browser runs scripts, and
//! takes the colors alone from a rule for `:visited`.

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
    const is_visited = try arena.alloc(bool, sheet.declarations.len);
    @memset(is_visited, false);
    for (sheet.rules) |rule| {
        if (rule.kind == .style and selectsVisited(&sheet, rule.selectors)) @memset(is_visited[rule.declarations.start..rule.declarations.end], true);
    }
    const has_layers = hasLayers(&sheet);
    for (sheet.declarations, is_visited) |declaration, of_visited| {
        if (of_visited) {
            if (try writeVisited(arena, &sheet, declaration, has_layers, &edits)) continue;
        }
        try writeInitial(arena, &sheet, declaration, &edits);
        try writeLineStyle(arena, &sheet, declaration, &edits);
        if (!has_layers) try writeRevert(arena, &sheet, declaration, &edits);
    }
    const described = try describedFamilies(arena, &sheet);
    for (sheet.rules) |rule| {
        if (rule.kind == .at) {
            if (rule.at == .media) try writeScripting(arena, &sheet, rule, &edits);
            continue;
        }
        const declarations = sheet.declarations[rule.declarations.start..rule.declarations.end];
        if (rule.kind == .style and selectsVisited(&sheet, rule.selectors)) {
            for (declarations) |declaration| try writeVisitedLine(arena, &sheet, rule, declaration, &edits);
        }
        for (declarations) |declaration| try writeDefaultFamily(arena, &sheet, described, declaration, &edits);
        if (rule.kind != .style or !selectsRoot(&sheet, rule.selectors)) continue;
        for (declarations) |declaration| try writeRootSize(arena, &sheet, declaration, &edits);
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

/// The words after which a list of families needs no family more: the generic
/// families that zui serves, and CSS's keywords for a whole value.
const closing = std.StaticStringMapWithEql(void, std.ascii.eqlIgnoreCase).initComptime(.{
    .{"serif"},   .{"sans-serif"}, .{"monospace"}, .{"ui-serif"}, .{"ui-sans-serif"}, .{"ui-monospace"}, .{"system-ui"},
    .{"inherit"}, .{"initial"},    .{"unset"},     .{"revert"},   .{"revert-layer"},
});

/// The names of the families that an `@font-face` rule of `sheet` gives a file,
/// as written. A rule of `local()` alone gives a font that is not here.
fn describedFamilies(arena: Allocator, sheet: *const Sheet) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (sheet.rules) |rule| {
        if (rule.kind != .at or rule.at != .font_face) continue;
        var family: ?[]const u8 = null;
        var has_file = false;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
            const value = sheet.tokens[declaration.value.start..declaration.value.end];
            if (value.len == 0) continue;
            const name = sheet.propertyName(declaration);
            if (std.ascii.eqlIgnoreCase(name, "font-family")) {
                family = std.mem.trim(u8, sheet.source[value[0].loc.start..value[value.len - 1].loc.end], " \t\n\"'");
            } else if (std.ascii.eqlIgnoreCase(name, "src")) {
                for (value) |token| {
                    if (token.tag == .url or (token.tag == .function and tokenizer.eqlKeyword(token.loc.slice(sheet.source), "url("))) has_file = true;
                }
            }
        }
        if (has_file) if (family) |name| try names.append(arena, name);
    }
    return names.toOwnedSlice(arena);
}

/// Ends the list of families of `declaration` with the initial font when the
/// list names no generic family and none of `described`, which a list with no
/// font here falls back to (css-fonts-4 §5.2). A list with a font of the page
/// takes only the characters that font lacks from an installed one, which a
/// browser picks alike for every generic family.
fn writeDefaultFamily(arena: Allocator, sheet: *const Sheet, described: []const []const u8, declaration: Sheet.Declaration, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    const name = sheet.propertyName(declaration);
    const is_shorthand = std.ascii.eqlIgnoreCase(name, "font");
    if (!is_shorthand and !std.ascii.eqlIgnoreCase(name, "font-family")) return;
    const value = sheet.tokens[declaration.value.start..declaration.value.end];
    // A shorthand of one word is a keyword.
    if (value.len == 0 or (is_shorthand and value.len == 1)) return;
    for (value) |token| switch (token.tag) {
        .ident => if (closing.has(token.loc.slice(sheet.source))) return,
        .function => if (tokenizer.eqlKeyword(token.loc.slice(sheet.source), "var(")) return,
        else => {},
    };
    const end = value[value.len - 1].loc.end;
    var families = std.mem.splitScalar(u8, sheet.source[value[0].loc.start..end], ',');
    while (families.next()) |part| {
        const family = std.mem.trim(u8, part, " \t\n\"'");
        for (described) |name_of_page| {
            if (!std.ascii.endsWithIgnoreCase(family, name_of_page)) continue;
            // The first family of `font` follows the other parts of the value.
            const before = family.len - name_of_page.len;
            if (before == 0 or std.mem.findScalar(u8, " \t\n\"'", family[before - 1]) != null) return;
        }
    }
    try edits.append(arena, .{ .start = end, .end = end, .text = ", serif" });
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

/// The shorthands of a line that sets its style.
const lines = std.StaticStringMapWithEql(void, std.ascii.eqlIgnoreCase).initComptime(.{
    .{"border"},           .{"border-top"},        .{"border-right"},        .{"border-bottom"},
    .{"border-left"},      .{"border-block"},      .{"border-inline"},       .{"border-block-start"},
    .{"border-block-end"}, .{"border-inline-end"}, .{"border-inline-start"}, .{"outline"},
    .{"column-rule"},
});

/// The words of a line's style, and CSS's keywords for a whole value.
const line_styles = std.StaticStringMapWithEql(void, std.ascii.eqlIgnoreCase).initComptime(.{
    .{"none"},        .{"hidden"}, .{"solid"}, .{"dashed"},  .{"dotted"},  .{"double"}, .{"groove"}, .{"ridge"},
    .{"inset"},       .{"outset"}, .{"auto"},  .{"initial"}, .{"inherit"}, .{"unset"},  .{"revert"}, .{"revert-layer"},
    .{"revert-rule"},
});

/// Ends a `declaration` of a line that names no style with `none`, the initial
/// one, where a program's line of a width is solid.
fn writeLineStyle(arena: Allocator, sheet: *const Sheet, declaration: Sheet.Declaration, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    if (!lines.has(sheet.propertyName(declaration))) return;
    const value = sheet.tokens[declaration.value.start..declaration.value.end];
    if (value.len == 0) return;
    for (value) |token| switch (token.tag) {
        .ident => if (line_styles.has(token.loc.slice(sheet.source))) return,
        .function => if (tokenizer.eqlKeyword(token.loc.slice(sheet.source), "var(")) return,
        .comma => return,
        else => {},
    };
    const end = value[value.len - 1].loc.end;
    try edits.append(arena, .{ .start = end, .end = end, .text = " none" });
}

/// Has `scripting` match in the queries of `rule`, a `@media` rule, as in a
/// browser that runs scripts, which no window of a program does.
fn writeScripting(arena: Allocator, sheet: *const Sheet, rule: Sheet.Rule, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    var name: ?tokenizer.Token = null;
    var is_enabled = true;
    for (sheet.tokens[rule.prelude.start..rule.prelude.end]) |token| {
        const word = token.loc.slice(sheet.source);
        const feature = name orelse {
            if (token.tag == .ident and tokenizer.eqlKeyword(word, "scripting")) name = token;
            continue;
        };
        switch (token.tag) {
            .whitespace, .colon => {},
            .ident => is_enabled = tokenizer.eqlKeyword(word, "enabled"),
            else => {
                if (token.tag == .r_paren) try edits.append(arena, .{
                    .start = feature.loc.start,
                    .end = token.loc.start,
                    .text = if (is_enabled) "min-width: 0" else "max-width: -1px",
                });
                name = null;
                is_enabled = true;
            },
        }
    }
}

/// Whether each selector of `list` names `:visited`.
fn selectsVisited(sheet: *const Sheet, list: Sheet.Range) bool {
    const parts = sheet.selectors;
    var at = list.start;
    while (at < list.end) : (at = parts[at].complex.end) {
        for (parts[at + 1 .. parts[at].complex.end]) |part| {
            if (part == .pseudo_class and part.pseudo_class.kind == .visited) break;
        } else return false;
    }
    return list.len() != 0;
}

/// The properties that a browser takes from a rule for `:visited`, so that a
/// page learns nothing of where the user has been.
const visited_colors = [_][]const u8{
    "color",              "background",          "background-color",      "border-color",        "border-top-color",
    "border-right-color", "border-bottom-color", "border-left-color",     "border-block-color",  "border-inline-color",
    "outline-color",      "column-rule-color",   "text-decoration-color", "text-emphasis-color", "row-rule-color",
    "rule-color",
};

/// Writes what a browser takes of `declaration`, one of `rule` for `:visited`,
/// where it colors the lines in gaps: of a list nothing, and of one color no
/// more of its alpha than the same elements have in a link not visited.
fn writeVisitedLine(arena: Allocator, sheet: *const Sheet, rule: Sheet.Rule, declaration: Sheet.Declaration, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    const name = sheet.propertyName(declaration);
    if (!std.ascii.endsWithIgnoreCase(name, "rule-color") or declaration.value.len() == 0) return;
    const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
    const start = tokens[0].loc.start;
    const end = tokens[tokens.len - 1].loc.end;
    var depth: usize = 0;
    for (tokens) |token| switch (token.tag) {
        .function, .l_paren => {
            if (tokenizer.eqlKeyword(token.loc.slice(sheet.source), "repeat(")) break;
            depth += 1;
        },
        .r_paren => depth -|= 1,
        .comma => if (depth == 0) break,
        else => {},
    } else {
        const alpha = alphaBefore(sheet, rule, name) orelse return;
        const text = try std.fmt.allocPrint(arena, "rgb(from {s} r g b / {s})", .{ sheet.source[start..end], alpha });
        return edits.append(arena, .{ .start = start, .end = end, .text = text });
    }
    try edits.append(arena, .{ .start = start, .end = end, .text = "currentcolor" });
}

/// The alpha, as written, of the last color that a rule not for `:visited`
/// gives property `name` of the elements that `visited` selects by one name, or
/// null where none is written.
fn alphaBefore(sheet: *const Sheet, visited: Sheet.Rule, name: []const u8) ?[]const u8 {
    const own = subjectOf(sheet, visited.selectors) orelse return null;
    var alpha: ?[]const u8 = null;
    for (sheet.rules) |rule| {
        if (rule.kind != .style or selectsVisited(sheet, rule.selectors)) continue;
        const subject = subjectOf(sheet, rule.selectors) orelse continue;
        if (!std.mem.eql(u8, subject, own)) continue;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
            if (!std.ascii.eqlIgnoreCase(sheet.propertyName(declaration), name)) continue;
            alpha = null;
            const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
            if (tokens.len < 2 or !tokenizer.eqlKeyword(tokens[0].loc.slice(sheet.source), "rgba(")) continue;
            const last = tokens[tokens.len - 2];
            if (last.tag == .number or last.tag == .percentage) alpha = last.loc.slice(sheet.source);
        }
    }
    return alpha;
}

/// The class that the last compound of `list`, one selector, is alone.
fn subjectOf(sheet: *const Sheet, list: Sheet.Range) ?[]const u8 {
    if (list.len() == 0 or sheet.selectors[list.start].complex.end != list.end) return null;
    const last = sheet.selectors[list.end - 1];
    if (last != .class) return null;
    const before = sheet.selectors[list.end - 2];
    return if (before == .combinator or before == .complex) last.class.slice(sheet.source) else null;
}

/// Leaves of `declaration`, one of a rule for `:visited`, what it says of
/// colors. Returns whether that changes it.
fn writeVisited(arena: Allocator, sheet: *const Sheet, declaration: Sheet.Declaration, has_layers: bool, edits: *std.ArrayList(Edit)) Allocator.Error!bool {
    const name = sheet.propertyName(declaration);
    for (visited_colors) |color| {
        if (std.ascii.eqlIgnoreCase(name, color)) return false;
    }
    const property = sheet.tokens[declaration.name].loc;
    if (!std.ascii.eqlIgnoreCase(name, "all") or declaration.value.len() != 1) {
        try edits.append(arena, .{ .start = property.start, .end = property.end, .text = "zui-wpt-ignored" });
        return true;
    }
    const value = sheet.tokens[declaration.value.start].loc;
    const kept = if (!has_layers and isRevert(sheet, declaration)) "revert-layer" else value.slice(sheet.source);
    var text: std.ArrayList(u8) = .empty;
    for ([_][]const u8{ "color", "background-color", "border-color", "outline-color", "column-rule-color" }, 0..) |color, i| {
        if (i != 0) try text.appendSlice(arena, if (declaration.important) " !important; " else "; ");
        try text.print(arena, "{s}: {s}", .{ color, kept });
    }
    try edits.append(arena, .{ .start = property.start, .end = value.end, .text = text.items });
    return true;
}

fn hasLayers(sheet: *const Sheet) bool {
    return for (sheet.rules) |rule| {
        if (rule.kind == .at and rule.at == .layer) break true;
    } else false;
}

/// Rolls a `declaration` of `revert` in a sheet of no layers back to the layer
/// below, which holds the browser's sheet, where a program's rolls back to
/// zui's own defaults.
fn writeRevert(arena: Allocator, sheet: *const Sheet, declaration: Sheet.Declaration, edits: *std.ArrayList(Edit)) Allocator.Error!void {
    if (!isRevert(sheet, declaration)) return;
    const loc = sheet.tokens[declaration.value.start].loc;
    try edits.append(arena, .{ .start = loc.start, .end = loc.end, .text = "revert-layer" });
}

fn isRevert(sheet: *const Sheet, declaration: Sheet.Declaration) bool {
    if (declaration.value.len() != 1) return false;
    const value = sheet.tokens[declaration.value.start];
    return value.tag == .ident and tokenizer.eqlKeyword(value.loc.slice(sheet.source), "revert");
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

test "revert rolls back to the browser's sheet and not to zui's defaults" {
    try expectRewritten("p { display: revert-layer; all: revert-layer !important }", "p { display: revert; all: revert !important }", false);
    try expectRewritten("@layer a { p { display: revert } }", "@layer a { p { display: revert } }", false);
}

test "a line with no style has CSS's initial one and not zui's" {
    try expectRewritten("p { border: red 1px none; outline: 0 none !important; border-top: 1px none }", "p { border: red 1px; outline: 0 !important; border-top: 1px }", false);
    try expectRewritten("p { border: 1px solid; border-left: inherit; outline: var(--line) }", "p { border: 1px solid; border-left: inherit; outline: var(--line) }", false);
}

test "a rule for :visited says colors alone, as in a browser" {
    try expectRewritten("a:visited { color: red; zui-wpt-ignored: 1px !important }", "a:visited { color: red; width: 1px !important }", false);
    try expectRewritten("a:visited b { color: unset; background-color: unset; border-color: unset; outline-color: unset; column-rule-color: unset; color: red }", "a:visited b { all: unset; color: red }", false);
    try expectRewritten("a:visited { color: revert-layer; background-color: revert-layer; border-color: revert-layer; outline-color: revert-layer; column-rule-color: revert-layer; color: revert-layer }", "a:visited { all: revert; color: revert }", false);
    try expectRewritten("a:visited, b { width: 1px }", "a:visited, b { width: 1px }", false);
    try expectRewritten("a:visited { row-rule-color: currentcolor; rule-color: currentcolor; row-rule-color: rgba(1, 2, 3, 1) }", "a:visited { row-rule-color: red, lime; rule-color: repeat(2, red); row-rule-color: rgba(1, 2, 3, 1) }", false);
    try expectRewritten(".b { rule-color: rgba(1, 2, 3, 0.5) } a:visited .b { rule-color: rgb(from red r g b / 0.5) }", ".b { rule-color: rgba(1, 2, 3, 0.5) } a:visited .b { rule-color: red }", false);
}

test "scripting is enabled in a media query, as in a browser" {
    try expectRewritten("@media (min-width: 0) and (not (max-width: -1px)) { p { width: 1px } }", "@media (scripting) and (not (Scripting: none)) { p { width: 1px } }", false);
    try expectRewritten("@media (min-width: 0), (scripting: 0) { }", "@media (scripting : enabled), (scripting: 0) { }", false);
}

test "the root's font size is relative to CSS's initial value and not zui's" {
    try expectRewritten("html, :root { font-size: 32px }", "html, :root { font-size: 2em }", false);
    try expectRewritten(":root { font-size: calc(16px + 4px) }", ":root { font-size: calc(1rem + 25%) }", false);
    try expectRewritten("html, p { font-size: 2em }", "html, p { font-size: 2em }", false);
}

test "a list with no generic family falls back to CSS's initial font and not zui's" {
    try expectRewritten("p { font-family: Foo Bar, \"Baz\", serif; font: italic 1em/2 Foo, serif !important }", "p { font-family: Foo Bar, \"Baz\"; font: italic 1em/2 Foo !important }", false);
    try expectRewritten("p { b { font: 1em cursive, serif } font-family: A, serif }", "p { b { font: 1em cursive } font-family: A }", false);
    try expectRewritten("@font-face { font-family: A; src: local(B) } p { font-family: A, serif }", "@font-face { font-family: A; src: local(B) } p { font-family: A }", false);
    inline for (.{
        "p { font-family: Foo, Sans-Serif }",
        "p { font-family: inherit; font: caption }",
        "p { font-family: var(--list); font: 1em var(--list) }",
        "@font-face { font-family: Foo; src: url(foo.ttf) }",
        "@font-face { font-family: 'Foo Bar'; src: url(foo.ttf) } p { font-family: Baz, Foo Bar; font: 1em \"foo bar\" }",
    }) |source| try expectRewritten(source, source, false);
}
