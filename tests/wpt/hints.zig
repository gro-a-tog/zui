//! The rules that the presentational attributes of tables, pictures and the
//! body stand for (HTML §15.3.8, §15.4.3 and §15.3.1). The page puts them
//! after the user agent's own, whose layer they share, so that any rule of
//! the author's ranks over them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");

const Kind = enum {
    /// A length in pixels or a percentage, which `0` sets too.
    dimension,
    /// A dimension that `0` does not set.
    nonzero_dimension,
    /// A count of pixels.
    pixels,
    color,
    alignment,
    vertical_alignment,
};

const Hint = struct {
    elements: []const []const u8,
    attribute: []const u8,
    kind: Kind,
    property: []const u8,
    /// Whether the declaration applies to the cells of the table and not to
    /// the table.
    is_of_cells: bool = false,
};

const cells = &[_][]const u8{ "td", "th" };
const parts = &[_][]const u8{ "thead", "tbody", "tfoot", "tr" };
const pictures = &[_][]const u8{ "img", "object", "embed" };

const hints = [_]Hint{
    .{ .elements = &.{"table"}, .attribute = "width", .kind = .nonzero_dimension, .property = "width" },
    .{ .elements = &.{"table"}, .attribute = "height", .kind = .dimension, .property = "height" },
    .{ .elements = cells, .attribute = "width", .kind = .nonzero_dimension, .property = "width" },
    .{ .elements = cells, .attribute = "height", .kind = .nonzero_dimension, .property = "height" },
    .{ .elements = &.{ "colgroup", "col" }, .attribute = "width", .kind = .dimension, .property = "width" },
    .{ .elements = pictures ++ &[_][]const u8{"video"}, .attribute = "width", .kind = .dimension, .property = "width" },
    .{ .elements = pictures ++ &[_][]const u8{"video"}, .attribute = "height", .kind = .dimension, .property = "height" },
    .{ .elements = pictures, .attribute = "hspace", .kind = .dimension, .property = "margin-inline" },
    .{ .elements = pictures, .attribute = "vspace", .kind = .dimension, .property = "margin-block" },
    .{ .elements = parts, .attribute = "height", .kind = .dimension, .property = "height" },
    .{ .elements = &.{"table"}, .attribute = "cellspacing", .kind = .pixels, .property = "border-spacing" },
    .{ .elements = &.{"table"}, .attribute = "cellpadding", .kind = .pixels, .property = "padding", .is_of_cells = true },
    .{ .elements = &[_][]const u8{ "body", "table" } ++ parts ++ cells, .attribute = "bgcolor", .kind = .color, .property = "background-color" },
    .{ .elements = &.{"body"}, .attribute = "text", .kind = .color, .property = "color" },
    .{ .elements = parts ++ cells, .attribute = "align", .kind = .alignment, .property = "text-align" },
    .{ .elements = parts ++ cells, .attribute = "valign", .kind = .vertical_alignment, .property = "vertical-align" },
};

/// Appends to `out` the rules that the attributes of the element at `node`
/// stand for.
pub fn append(arena: Allocator, out: *std.ArrayList(u8), document: *const Document, node: Document.Index) Allocator.Error!void {
    const name = document.name(node);
    for (hints) |hint| {
        for (hint.elements) |element| {
            if (std.mem.eql(u8, element, name)) break;
        } else continue;
        const written = document.attribute(node, hint.attribute) orelse continue;
        if (std.mem.findAny(u8, written, "\"\\\n") != null) continue;
        const value = std.mem.trim(u8, written, " \t\r\x0c");
        var buffer: [64]u8 = undefined;
        const declared = valueOf(&buffer, hint.kind, value) orelse continue;
        if (hint.is_of_cells) {
            try appendCells(arena, out, hint.attribute, written, hint.property, declared);
        } else {
            try out.print(arena, "{s}[{s}=\"{s}\"] {{ {s}: {s}; }}\n", .{ name, hint.attribute, written, hint.property, declared });
        }
    }
    if (std.mem.eql(u8, name, "table")) {
        try appendBorder(arena, out, document, node);
        try appendRules(arena, out, document, node);
    }
    if (oneOf(name, &.{ "img", "canvas", "video" }) != null) try appendRatio(arena, out, document, node);
    const is_cell = std.mem.eql(u8, name, "td") or std.mem.eql(u8, name, "th");
    if (is_cell and document.attribute(node, "nowrap") != null) try out.print(arena, "{s}[nowrap] {{ white-space: nowrap; }}\n", .{name});
}

/// Appends the ratio that the `width` and the `height` of a picture give it
/// where its file gives none (HTML §15.4.3).
fn appendRatio(arena: Allocator, out: *std.ArrayList(u8), document: *const Document, node: Document.Index) Allocator.Error!void {
    const width = document.attribute(node, "width") orelse return;
    const height = document.attribute(node, "height") orelse return;
    for ([_][]const u8{ width, height }) |side| {
        const number = leadingNumber(side);
        if (number.len == 0 or std.mem.findAny(u8, side, "\"\\\n%") != null) return;
    }
    try out.print(arena, "{s}[width=\"{s}\"][height=\"{s}\"] {{ aspect-ratio: auto {s} / {s}; }}\n", .{ document.name(node), width, height, leadingNumber(width), leadingNumber(height) });
}

/// Appends the border that a table's `border` gives it, and the thin one
/// that any but `0` gives its cells.
fn appendBorder(arena: Allocator, out: *std.ArrayList(u8), document: *const Document, node: Document.Index) Allocator.Error!void {
    const written = document.attribute(node, "border") orelse return;
    if (std.mem.findAny(u8, written, "\"\\\n") != null) return;
    const width = std.fmt.parseInt(u16, leadingNumber(written), 10) catch 1;
    if (width == 0) return;
    try out.print(arena, "table[border=\"{s}\"] {{ border: {d}px outset gray; }}\n", .{ written, width });
    try appendCells(arena, out, "border", written, "border", "1px inset gray");
}

/// Appends the borders that a table's `rules` draws between its groups, its
/// rows or its columns, which collapse.
fn appendRules(arena: Allocator, out: *std.ArrayList(u8), document: *const Document, node: Document.Index) Allocator.Error!void {
    const written = document.attribute(node, "rules") orelse return;
    const rules = oneOf(written, &.{ "none", "groups", "rows", "cols", "all" }) orelse return;
    try out.print(arena, "table[rules=\"{s}\"] {{ border-style: hidden; border-collapse: collapse; }}\n", .{written});
    if (std.mem.eql(u8, rules, "groups")) {
        try out.print(arena, "table[rules=\"{s}\"] > colgroup {{ border-inline-width: 1px; border-inline-style: solid; }}\n", .{written});
        try out.print(arena, "table[rules=\"{s}\"] > :is(thead, tbody, tfoot) {{ border-block-width: 1px; border-block-style: solid; }}\n", .{written});
    } else if (std.mem.eql(u8, rules, "rows")) {
        for ([_][]const u8{ "", ":is(thead, tbody, tfoot) > " }) |group| {
            try out.print(arena, "table[rules=\"{s}\"] > {s}tr {{ border-block-width: 1px; border-block-style: solid; }}\n", .{ written, group });
        }
    } else {
        const line = if (std.mem.eql(u8, rules, "all")) "solid" else if (std.mem.eql(u8, rules, "cols")) "none solid" else "none";
        try appendCells(arena, out, "rules", written, "border-width", "1px");
        try appendCells(arena, out, "rules", written, "border-style", line);
    }
}

/// Appends a declaration for the cells of a table whose `attribute` is
/// `written`, and for none of a table inside one of them.
fn appendCells(arena: Allocator, out: *std.ArrayList(u8), attribute: []const u8, written: []const u8, property: []const u8, value: []const u8) Allocator.Error!void {
    for ([_][]const u8{ "> tr ", "> :is(thead, tbody, tfoot) > tr " }) |rows| {
        try out.print(arena, "table[{s}=\"{s}\"] {s}> :is(td, th) {{ {s}: {s}; }}\n", .{ attribute, written, rows, property, value });
    }
}

/// What a declaration of `kind` says for an attribute of `value`, or null
/// where the attribute says nothing.
fn valueOf(buffer: []u8, kind: Kind, value: []const u8) ?[]const u8 {
    switch (kind) {
        .dimension, .nonzero_dimension => {
            const number = leadingNumber(value);
            const size = std.fmt.parseFloat(f32, number) catch return null;
            if (size == 0 and kind == .nonzero_dimension) return null;
            const unit = if (number.len < value.len and value[number.len] == '%') "%" else "px";
            return std.mem.print(buffer, "{d}{s}", .{ size, unit }) catch null;
        },
        .pixels => {
            const size = std.fmt.parseInt(u16, leadingNumber(value), 10) catch return null;
            return std.mem.print(buffer, "{d}px", .{size}) catch null;
        },
        .color => return if (value.len == 0 or value.len > buffer.len or std.mem.findAny(u8, value, ";{}") != null) null else value,
        .alignment => return oneOf(value, &.{ "left", "right", "center", "justify" }),
        .vertical_alignment => return oneOf(value, &.{ "top", "middle", "bottom", "baseline" }),
    }
}

/// The part of `text` that writes a number with no sign and no exponent, as
/// HTML's rules for parsing dimension values read it.
fn leadingNumber(text: []const u8) []const u8 {
    var end: usize = 0;
    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
    if (end == 0 or end == text.len or text[end] != '.') return text[0..end];
    end += 1;
    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
    return text[0..end];
}

fn oneOf(value: []const u8, comptime words: []const []const u8) ?[]const u8 {
    for (words) |word| if (std.ascii.eqlIgnoreCase(value, word)) return word;
    return null;
}

const testing = std.testing;

test append {
    const html = @import("html.zig");
    var document = try html.parse(testing.allocator, "<!DOCTYPE html><body><img width=30 height='50%' hspace=4><img width=30 height=20><table width=300 height='50%' cellpadding=4 border bgcolor=lime rules=cols><tr valign=top><td width=0 align=char nowrap>");
    defer document.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.ArrayList(u8) = .empty;
    for (0..document.len()) |i| {
        const node: Document.Index = @intCast(i);
        if (document.kind(node) == .element) try append(arena.allocator(), &out, &document, node);
    }
    try testing.expectEqualStrings(
        \\img[width="30"] { width: 30px; }
        \\img[height="50%"] { height: 50%; }
        \\img[hspace="4"] { margin-inline: 4px; }
        \\img[width="30"] { width: 30px; }
        \\img[height="20"] { height: 20px; }
        \\img[width="30"][height="20"] { aspect-ratio: auto 30 / 20; }
        \\table[width="300"] { width: 300px; }
        \\table[height="50%"] { height: 50%; }
        \\table[cellpadding="4"] > tr > :is(td, th) { padding: 4px; }
        \\table[cellpadding="4"] > :is(thead, tbody, tfoot) > tr > :is(td, th) { padding: 4px; }
        \\table[bgcolor="lime"] { background-color: lime; }
        \\table[border=""] { border: 1px outset gray; }
        \\table[border=""] > tr > :is(td, th) { border: 1px inset gray; }
        \\table[border=""] > :is(thead, tbody, tfoot) > tr > :is(td, th) { border: 1px inset gray; }
        \\table[rules="cols"] { border-style: hidden; border-collapse: collapse; }
        \\table[rules="cols"] > tr > :is(td, th) { border-width: 1px; }
        \\table[rules="cols"] > :is(thead, tbody, tfoot) > tr > :is(td, th) { border-width: 1px; }
        \\table[rules="cols"] > tr > :is(td, th) { border-style: none solid; }
        \\table[rules="cols"] > :is(thead, tbody, tfoot) > tr > :is(td, th) { border-style: none solid; }
        \\tr[valign="top"] { vertical-align: top; }
        \\td[nowrap] { white-space: nowrap; }
        \\
    , out.items);
}
