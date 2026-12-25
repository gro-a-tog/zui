//! XHTML and XML pages read into a `Document` by the namespace-aware XML
//! reader `gro/xml`. It reads no DTD, so `prepare` blanks the doctype and
//! writes each HTML entity of `entities.zig` as a numeric reference first.
//! An `xml-stylesheet` instruction becomes a `link` element, and `xml:lang`
//! a `lang` attribute, which is what zui's matcher reads.

const std = @import("std");
const Allocator = std.mem.Allocator;
const xml = @import("xml");
const Document = @import("Document.zig");
const Encoding = @import("encoding.zig").Encoding;
const entities = @import("entities.zig");

pub const ParseError = Allocator.Error || error{MalformedXml};

/// Reads `source`, an XHTML or XML page, into a document. On
/// `error.MalformedXml`, `failure` says why, when it is not null.
pub fn parse(gpa: Allocator, source: []const u8, failure: ?*Failure) ParseError!Document {
    const prepared = try prepare(gpa, source);
    defer gpa.free(prepared);

    var static_reader: xml.Reader.Static = .init(gpa, prepared, .{});
    defer static_reader.deinit();
    const reader = &static_reader.interface;

    var b: Document.Builder = .init(gpa);
    defer b.deinit();
    var sheets: std.ArrayList([]u8) = .empty;
    defer {
        for (sheets.items) |href| gpa.free(href);
        sheets.deinit(gpa);
    }
    var raw: std.ArrayList(Document.Raw) = .empty;
    defer raw.deinit(gpa);
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(gpa);
    var values: std.ArrayList(u8) = .empty;
    defer values.deinit(gpa);
    var bounds: std.ArrayList([5]usize) = .empty;
    defer bounds.deinit(gpa);

    while (true) {
        const node = reader.read() catch |err| switch (err) {
            error.MalformedXml => {
                if (failure) |out| out.* = .{ .code = reader.errorCode(), .line = reader.errorLocation().line };
                return error.MalformedXml;
            },
            error.ReadFailed => unreachable,
            error.OutOfMemory => return error.OutOfMemory,
        };
        switch (node) {
            .eof => break,
            .element_start => {
                const qname = reader.elementNameNs();
                const ns: Document.Namespace = .of(qname.ns);
                names.clearRetainingCapacity();
                values.clearRetainingCapacity();
                bounds.clearRetainingCapacity();
                var lang: ?[2]usize = null;
                var has_lang = false;
                for (0..reader.attributeCount()) |i| {
                    const attribute = reader.attributeNameNs(i);
                    if (std.mem.eql(u8, attribute.prefix, "xmlns") or (attribute.prefix.len == 0 and std.mem.eql(u8, attribute.local, "xmlns"))) continue;
                    const name_start = names.items.len;
                    if (attribute.prefix.len != 0) {
                        try names.appendSlice(gpa, attribute.prefix);
                        try names.append(gpa, ':');
                    }
                    try names.appendSlice(gpa, attribute.local);
                    const value_start = values.items.len;
                    try values.appendSlice(gpa, try reader.attributeValue(i));
                    const value_end = values.items.len;
                    // One with no prefix is in no namespace, not in the
                    // default that the reader gives it (xml-names §6.2).
                    if (attribute.prefix.len != 0) try values.appendSlice(gpa, attribute.ns);
                    try bounds.append(gpa, .{ name_start, names.items.len, value_start, value_end, values.items.len });
                    if (std.mem.eql(u8, attribute.prefix, "xml") and std.mem.eql(u8, attribute.local, "lang")) lang = .{ value_start, value_end };
                    if (attribute.prefix.len == 0 and std.mem.eql(u8, attribute.local, "lang")) has_lang = true;
                }
                raw.clearRetainingCapacity();
                for (bounds.items) |at| try raw.append(gpa, .{ .name = names.items[at[0]..at[1]], .value = values.items[at[2]..at[3]], .uri = values.items[at[3]..at[4]] });
                if (lang) |at| if (!has_lang) try raw.append(gpa, .{ .name = "lang", .value = values.items[at[0]..at[1]] });
                const is_root = b.nodes.len == 0;
                const opened = try b.open(qname.local, ns, raw.items);
                if (ns == .other) try b.setUri(opened, qname.ns);
                if (is_root) for (sheets.items) |href| {
                    _ = try b.open("link", .html, &.{ .{ .name = "rel", .value = "stylesheet" }, .{ .name = "href", .value = href } });
                    b.close();
                };
            },
            .element_end => b.close(),
            .text => try b.appendText(try reader.text()),
            .cdata => try b.appendText(try reader.cdata()),
            .character_reference => {
                var buffer: [4]u8 = undefined;
                const length = std.unicode.utf8Encode(reader.characterReferenceChar(), &buffer) catch 0;
                try b.appendText(buffer[0..length]);
            },
            .entity_reference => {
                const name = reader.entityReferenceName();
                const char: u8 = if (std.mem.eql(u8, name, "amp")) '&' else if (std.mem.eql(u8, name, "lt")) '<' else if (std.mem.eql(u8, name, "gt")) '>' else if (std.mem.eql(u8, name, "quot")) '"' else '\'';
                try b.appendText(&.{char});
            },
            .pi => if (std.mem.eql(u8, reader.piTarget(), "xml-stylesheet")) {
                if (pseudoAttribute(try reader.piData(), "href")) |href| try sheets.append(gpa, try gpa.dupe(u8, href));
            },
            .xml_declaration, .comment => {},
        }
    }
    var document = try b.finish(true);
    if (declaredEncoding(source)) |label| document.encoding = Encoding.of(source[label.start..label.end]) orelse .utf_8;
    return document;
}

/// Why the reader refused a page: its code and the line it was on.
pub const Failure = struct {
    code: xml.Reader.ErrorCode,
    line: usize,
};

/// The value of the pseudo-attribute `name` in the data of an
/// `xml-stylesheet` processing instruction, as `name="value"`.
fn pseudoAttribute(data: []const u8, name: []const u8) ?[]const u8 {
    var at: usize = 0;
    while (std.mem.findPos(u8, data, at, name)) |found| {
        at = found + name.len;
        var i = at;
        while (i < data.len and data[i] == ' ') i += 1;
        if (i >= data.len or data[i] != '=') continue;
        i += 1;
        while (i < data.len and data[i] == ' ') i += 1;
        if (i >= data.len or (data[i] != '"' and data[i] != '\'')) continue;
        const close_at = std.mem.findScalarPos(u8, data, i + 1, data[i]) orelse return null;
        return data[i + 1 .. close_at];
    }
    return null;
}

/// Where the XML declaration of `source` names an encoding: the start of the
/// word `encoding`, and the bounds of the label.
fn declaredEncoding(source: []const u8) ?struct { name: usize, start: usize, end: usize } {
    if (!std.mem.startsWith(u8, source, "<?xml")) return null;
    const declaration = source[0 .. std.mem.find(u8, source, "?>") orelse return null];
    const name = std.mem.find(u8, declaration, "encoding") orelse return null;
    const open = std.mem.findAnyPos(u8, declaration, name, "\"'") orelse return null;
    const close = std.mem.findScalarPos(u8, declaration, open + 1, declaration[open]) orelse return null;
    return .{ .name = name, .start = open + 1, .end = close };
}

/// `source` with its doctype blanked and each HTML name of `entities.zig`
/// outside a comment or a CDATA section written as a numeric reference,
/// every other byte where it was.
fn prepare(gpa: Allocator, source: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = try .initCapacity(gpa, source.len + source.len / 8);
    errdefer out.deinit(gpa);
    var i: usize = 0;
    // The reader takes UTF-8 alone. A page that declares another encoding
    // and holds only UTF-8, as one in ASCII does, reads the same in it.
    if (declaredEncoding(source)) |label| if (std.unicode.utf8ValidateSlice(source)) {
        try out.appendSlice(gpa, source[0..label.name]);
        try out.appendNTimes(gpa, ' ', label.end + 1 - label.name);
        i = label.end + 1;
    };
    while (i < source.len) {
        const c = source[i];
        if (c == '<') {
            const rest = source[i..];
            const skipped: ?[]const u8 = if (std.mem.startsWith(u8, rest, "<!--"))
                "-->"
            else if (std.mem.startsWith(u8, rest, "<![CDATA["))
                "]]>"
            else
                null;
            if (skipped) |closing| {
                const end = if (std.mem.findPos(u8, source, i + 4, closing)) |found| found + closing.len else source.len;
                try out.appendSlice(gpa, source[i..end]);
                i = end;
                continue;
            }
            if (std.mem.startsWith(u8, rest, "<!DOCTYPE")) {
                const end = doctypeEnd(source, i);
                try out.appendNTimes(gpa, ' ', end - i);
                i = end;
                continue;
            }
        }
        if (c == '&' and i + 1 < source.len and source[i + 1] != '#') {
            const semicolon = std.mem.findScalarPos(u8, source, i + 1, ';');
            if (semicolon) |at| {
                const name = source[i + 1 .. at];
                const is_predefined = for ([_][]const u8{ "amp", "lt", "gt", "quot", "apos" }) |predefined| {
                    if (std.mem.eql(u8, name, predefined)) break true;
                } else false;
                if (!is_predefined) if (entities.table.get(source[i + 1 .. at + 1])) |char| {
                    try out.print(gpa, "&#{d};", .{char});
                    i = at + 1;
                    continue;
                };
            }
        }
        try out.append(gpa, c);
        i += 1;
    }
    return out.toOwnedSlice(gpa);
}

/// One past the `>` that ends the doctype at `start`, past an internal
/// subset in brackets.
fn doctypeEnd(source: []const u8, start: usize) usize {
    var depth: usize = 0;
    var quote: ?u8 = null;
    var i = start;
    while (i < source.len) : (i += 1) {
        const c = source[i];
        if (quote) |q| {
            if (c == q) quote = null;
            continue;
        }
        switch (c) {
            '"', '\'' => quote = c,
            '[' => depth += 1,
            ']' => depth -|= 1,
            '>' => if (depth == 0) return i + 1,
            else => {},
        }
    }
    return source.len;
}

const testing = std.testing;

test "an XHTML page with a doctype and HTML's names" {
    var document = try parse(testing.allocator,
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
        \\<?xml-stylesheet href="a.css" type="text/css"?>
        \\<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en"><head><link rel="match" href="ref.xht"/></head>
        \\<body><div class="x">a&nbsp;b &amp; <![CDATA[&nbsp;]]>&#65;</div><svg xmlns="http://www.w3.org/2000/svg"><rect/></svg></body></html>
    , null);
    defer document.deinit(testing.allocator);
    try testing.expect(document.is_xml);
    try testing.expectEqual(.utf_8, document.encoding);
    try testing.expectEqualStrings("html", document.name(0));
    try testing.expectEqualStrings("en", document.attribute(0, "lang").?);
    try testing.expectEqualStrings("stylesheet", document.attribute(1, "rel").?);
    try testing.expectEqualStrings("a.css", document.attribute(1, "href").?);
    const div = document.find("div").?;
    try testing.expectEqualStrings("x", document.attribute(div, "class").?);
    try testing.expectEqualStrings("a\u{a0}b & &nbsp;A", document.text(div + 1));
    const svg = document.end(div);
    try testing.expectEqual(.svg, document.namespace(svg));
    // The stylesheet link is the first element under the root, so the
    // page's own link is the first inside its head.
    try testing.expectEqualStrings("match", document.attribute(document.find("head").? + 1, "rel").?);
}

test "a page that is not well formed is refused, with why" {
    var failure: Failure = undefined;
    try testing.expectError(error.MalformedXml, parse(testing.allocator, "<html xmlns=\"http://www.w3.org/1999/xhtml\"><p></html>", &failure));
    try testing.expectEqual(.element_end_mismatched, failure.code);
}
