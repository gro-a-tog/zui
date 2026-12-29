//! The text of a `style` attribute as a script edits it through the `style`
//! of an element (CSSOM §elementcssinlinestyle). An edit whose effect rests
//! on what the parts of a shorthand are is unread, unless it is plain.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{Unread};

/// `text` with `property` set to `value`. An earlier declaration of the
/// property stays before it, which then holds where CSS drops the new one as
/// invalid, as CSSOM ignores a value that does not parse.
pub fn set(arena: Allocator, text: []const u8, property: []const u8, value: []const u8, is_important: bool) Error![]const u8 {
    const trimmed = std.mem.trim(u8, value, whitespace);
    if (trimmed.len == 0) return remove(arena, text, property);
    if (std.mem.findAny(u8, trimmed, ";{}!") != null) return error.Unread;
    var declarations = try Declaration.list(arena, text);
    var len: usize = 0;
    for (declarations.items) |declaration| {
        if (declaration.isRelated(property) and !is_important and std.ascii.endsWithIgnoreCase(declaration.value, "important")) return error.Unread;
        // The same declaration again only moves to the end.
        if (declaration.is(property) and std.mem.eql(u8, declaration.value, trimmed)) continue;
        declarations.items[len] = declaration;
        len += 1;
    }
    declarations.shrinkRetainingCapacity(len);
    try declarations.append(arena, .{ .property = property, .value = if (is_important) try arena.print("{s} !important", .{trimmed}) else trimmed });
    return Declaration.join(arena, declarations.items);
}

/// `text` without the declarations of `property`, and of the parts of a
/// shorthand.
pub fn remove(arena: Allocator, text: []const u8, property: []const u8) Error![]const u8 {
    var declarations = try Declaration.list(arena, text);
    var len: usize = 0;
    for (declarations.items) |declaration| {
        if (declaration.is(property)) continue;
        if (declaration.isRelated(property)) {
            if (plain_shorthands.has(property) and isPartOf(declaration.property, property)) continue;
            return error.Unread;
        }
        declarations.items[len] = declaration;
        len += 1;
    }
    return Declaration.join(arena, declarations.items[0..len]);
}

/// The CSS property that a script names `name`, such as `background-color`
/// for `backgroundColor` (CSSOM §idl-attribute-to-css-property).
pub fn propertyOf(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    if (std.mem.eql(u8, name, "cssFloat")) return "float";
    if (std.mem.findScalar(u8, name, '-') != null) return std.ascii.allocLowerString(arena, name);
    var out: std.ArrayList(u8) = .empty;
    if (std.mem.startsWith(u8, name, "webkit")) try out.append(arena, '-');
    for (name) |c| {
        if (std.ascii.isUpper(c)) try out.append(arena, '-');
        try out.append(arena, std.ascii.toLower(c));
    }
    return out.items;
}

const whitespace = " \t\n\r\x0c";

/// The shorthands whose parts are every property whose name starts with
/// theirs.
const plain_shorthands = std.StaticStringMap(void).initComptime(.{
    .{"animation"}, .{"background"},     .{"border-bottom"}, .{"border-left"},   .{"border-right"},    .{"border-top"}, .{"list-style"},
    .{"margin"},    .{"mask"},           .{"outline"},       .{"padding"},       .{"text-decoration"}, .{"transition"}, .{"text-emphasis"},
    .{"grid-row"},  .{"scroll-padding"}, .{"grid-column"},   .{"scroll-margin"},
});

/// The words that the shorthands beside those stand for, each with the
/// names of its parts that do not start with its own.
const other_parts = std.StaticStringMap([]const []const u8).initComptime(.{
    .{ "columns", &.{ "column-width", "column-count" } },
    .{ "flex-flow", &.{ "flex-direction", "flex-wrap" } },
    .{ "font", &.{"line-height"} },
    .{ "gap", &.{ "row-gap", "column-gap" } },
    .{ "grid-area", &.{ "grid-row", "grid-column", "grid-row-start", "grid-row-end", "grid-column-start", "grid-column-end" } },
    .{ "grid", &.{} },
    .{ "inset", &.{ "top", "right", "bottom", "left" } },
    .{ "place-content", &.{ "align-content", "justify-content" } },
    .{ "place-items", &.{ "align-items", "justify-items" } },
    .{ "place-self", &.{ "align-self", "justify-self" } },
    .{ "white-space", &.{ "text-wrap", "text-wrap-mode", "text-wrap-style" } },
});

fn isPartOf(property: []const u8, shorthand: []const u8) bool {
    if (property.len > shorthand.len and std.mem.startsWith(u8, property, shorthand) and property[shorthand.len] == '-') return true;
    for (other_parts.get(shorthand) orelse return false) |part| if (std.mem.eql(u8, part, property)) return true;
    return false;
}

const Declaration = struct {
    property: []const u8,
    value: []const u8,

    fn is(declaration: Declaration, property: []const u8) bool {
        return std.mem.eql(u8, declaration.property, property);
    }

    /// Whether it may set what `property` sets.
    fn isRelated(declaration: Declaration, property: []const u8) bool {
        const own = declaration.property;
        if (declaration.is(property) or std.mem.eql(u8, own, "all") or std.mem.eql(u8, property, "all")) return true;
        if (std.mem.startsWith(u8, own, "border-") and std.mem.startsWith(u8, property, "border-")) return !isWholeBorder(own) and !isWholeBorder(property);
        return isPartOf(own, property) or isPartOf(property, own);
    }

    /// Whether `property` is one of the borders' that no other sets.
    fn isWholeBorder(property: []const u8) bool {
        for ([_][]const u8{ "border-collapse", "border-spacing", "border-shape" }) |name| if (std.mem.eql(u8, property, name)) return true;
        return false;
    }

    /// Splits `text` where a semicolon stands in no string and no parentheses.
    fn list(arena: Allocator, text: []const u8) Error!std.ArrayList(Declaration) {
        if (std.mem.find(u8, text, "/*") != null or std.mem.findAny(u8, text, "{}\\") != null) return error.Unread;
        var found: std.ArrayList(Declaration) = .empty;
        var start: usize = 0;
        var depth: usize = 0;
        var quote: u8 = 0;
        for (text, 0..) |c, i| {
            if (quote != 0) {
                if (c == quote) quote = 0;
            } else switch (c) {
                '"', '\'' => quote = c,
                '(' => depth += 1,
                ')' => depth -|= 1,
                ';' => if (depth == 0) {
                    try append(arena, &found, text[start..i]);
                    start = i + 1;
                },
                else => {},
            }
        }
        if (quote != 0 or depth != 0) return error.Unread;
        try append(arena, &found, text[start..]);
        return found;
    }

    fn append(arena: Allocator, found: *std.ArrayList(Declaration), text: []const u8) Allocator.Error!void {
        const property, const value = std.mem.cutScalar(u8, text, ':') orelse return;
        const name = std.mem.trim(u8, property, whitespace);
        try found.append(arena, .{
            // The name of a custom property keeps its case.
            .property = if (std.mem.startsWith(u8, name, "--")) name else try std.ascii.allocLowerString(arena, name),
            .value = std.mem.trim(u8, value, whitespace),
        });
    }

    fn join(arena: Allocator, declarations: []const Declaration) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (declarations, 0..) |declaration, i| try out.print(arena, "{s}{s}: {s};", .{ if (i == 0) "" else " ", declaration.property, declaration.value });
        return out.items;
    }
};

const testing = std.testing;

test set {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("width: 1px;", try set(arena, "", "width", "1px", false));
    try testing.expectEqualStrings("content: \"a;b\"; width: 1px; width: 2px;", try set(arena, "content:\"a;b\";width:1px", "width", " 2px ", false));
    try testing.expectEqualStrings("width: 2px; width: 1px;", try set(arena, "width: 1px; width: 2px", "width", "1px", false));
    try testing.expectEqualStrings("height: 1px;", try set(arena, "height: 1px; width: 2px", "width", "", false));
    try testing.expectEqualStrings("width: 1px !important;", try set(arena, "", "width", "1px", true));
    try testing.expectError(error.Unread, set(arena, "width: 1px !important", "width", "2px", false));
    try testing.expectError(error.Unread, set(arena, "", "width", "1px; height: 2px", false));
    try testing.expectError(error.Unread, set(arena, "width: 1px /* a */", "width", "2px", false));
}

test remove {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("color: red;", try remove(arena, "margin: 1px; margin-top: 2px; color: red", "margin"));
    try testing.expectEqualStrings("flex: 1;", try remove(arena, "flex: 1; top: 0", "top"));
    // What is left of a shorthand without one of its parts has no text here.
    try testing.expectError(error.Unread, remove(arena, "margin: 1px", "margin-top"));
    try testing.expectError(error.Unread, remove(arena, "inset: 0", "top"));
    try testing.expectError(error.Unread, remove(arena, "font: 1px a", "line-height"));
    try testing.expectError(error.Unread, remove(arena, "border-width: 1px", "border-top-width"));
}

test propertyOf {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("background-color", try propertyOf(arena, "backgroundColor"));
    try testing.expectEqualStrings("float", try propertyOf(arena, "cssFloat"));
    try testing.expectEqualStrings("-webkit-line-clamp", try propertyOf(arena, "webkitLineClamp"));
    try testing.expectEqualStrings("-webkit-line-clamp", try propertyOf(arena, "WebkitLineClamp"));
    try testing.expectEqualStrings("align-items", try propertyOf(arena, "align-items"));
}
