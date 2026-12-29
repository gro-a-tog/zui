//! A page as the loader read it: its elements and texts in document order,
//! each with its parent and the end of its subtree, so a subtree is one
//! stretch of the list and a node's next sibling is the node at its `end`.
//! Comments, the doctype and processing instructions are not kept.
//! Modelled on std/zig/Ast.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const Document = @This();
const Encoding = @import("encoding.zig").Encoding;

nodes: std.MultiArrayList(Node).Slice,
attributes: []const Attribute,
bytes: []const u8,
/// Whether the page was read as XML, where names compare as written, or as
/// HTML, where the parser lowercased them.
is_xml: bool,
/// Whether an HTML page's doctype puts it in quirks mode (HTML §13.2.6.4.1).
/// The loader follows the quirks of percentage heights and of line heights
/// alone, and reports the count.
is_quirks: bool = false,
/// The encoding of the file the page came from, as its XML declaration
/// names it, which a sheet that names none is in (CSS Syntax Level 3
/// §environment-encoding).
encoding: Encoding = .utf_8,

pub const Index = u32;

pub const Node = struct {
    kind: Kind,
    /// The parent's index. The root element is its own parent.
    parent: Index,
    /// One past the last descendant.
    end: Index,
    /// An element's local name, or a text's bytes.
    span: Span,
    namespace: Namespace = .html,
    /// The name of an element's namespace, when it is `.other`.
    uri: Span = .{},
    /// An element's attributes in `attributes`.
    attributes: Span = .{},
    /// The node of the `Dom` that an element is, or `no_origin`.
    origin: Index = no_origin,
};

const no_origin = std.math.maxInt(Index);

pub const Kind = enum { element, text };

/// The namespaces whose elements the loader tells apart: HTML's, whose
/// elements it maps onto zui's, and the two foreign ones a page may hold.
pub const Namespace = enum {
    html,
    svg,
    mathml,
    other,

    /// The namespace named `wanted`.
    pub fn of(wanted: []const u8) Namespace {
        return for ([_]Namespace{ .html, .svg, .mathml }) |known| {
            if (std.mem.eql(u8, wanted, known.uri())) break known;
        } else .other;
    }

    /// The name of the namespace, or empty for `.other`.
    pub fn uri(ns: Namespace) []const u8 {
        return switch (ns) {
            .html => "http://www.w3.org/1999/xhtml",
            .svg => "http://www.w3.org/2000/svg",
            .mathml => "http://www.w3.org/1998/Math/MathML",
            .other => "",
        };
    }
};

/// A stretch of `bytes`, or of `attributes`.
pub const Span = struct {
    start: u32 = 0,
    len: u32 = 0,

    pub fn of(span: Span, bytes: []const u8) []const u8 {
        return bytes[span.start..][0..span.len];
    }
};

pub const Attribute = struct {
    /// Its qualified name, as written in XML and lowercased in HTML.
    name: Span,
    value: Span,
    /// The name of its namespace, or empty for none.
    uri: Span = .{},

    /// Its name without the prefix.
    pub fn local(item: Attribute, bytes: []const u8) []const u8 {
        const written = item.name.of(bytes);
        if (item.uri.len == 0) return written;
        return written[(std.mem.findScalar(u8, written, ':') orelse return written) + 1 ..];
    }
};

pub fn deinit(document: *Document, gpa: Allocator) void {
    document.nodes.deinit(gpa);
    gpa.free(document.attributes);
    gpa.free(document.bytes);
    document.* = undefined;
}

pub fn len(document: *const Document) Index {
    return @intCast(document.nodes.len);
}

pub fn kind(document: *const Document, node: Index) Kind {
    return document.nodes.items(.kind)[node];
}

pub fn parent(document: *const Document, node: Index) ?Index {
    const up = document.nodes.items(.parent)[node];
    return if (up == node) null else up;
}

pub fn end(document: *const Document, node: Index) Index {
    return document.nodes.items(.end)[node];
}

/// An element's local name.
pub fn name(document: *const Document, node: Index) []const u8 {
    assert(document.kind(node) == .element);
    return document.nodes.items(.span)[node].of(document.bytes);
}

/// A text's bytes.
pub fn text(document: *const Document, node: Index) []const u8 {
    assert(document.kind(node) == .text);
    return document.nodes.items(.span)[node].of(document.bytes);
}

pub fn namespace(document: *const Document, node: Index) Namespace {
    return document.nodes.items(.namespace)[node];
}

/// The name of element `node`'s namespace, or empty for none.
pub fn uri(document: *const Document, node: Index) []const u8 {
    const ns = document.namespace(node);
    return if (ns == .other) document.nodes.items(.uri)[node].of(document.bytes) else ns.uri();
}

/// Whether every element is in HTML's namespace.
pub fn isAllHtml(document: *const Document) bool {
    return for (document.nodes.items(.kind), document.nodes.items(.namespace)) |node_kind, ns| {
        if (node_kind == .element and ns != .html) break false;
    } else true;
}

/// Whether `node` is the HTML element named `wanted`.
pub fn isHtml(document: *const Document, node: Index, wanted: []const u8) bool {
    return document.kind(node) == .element and document.namespace(node) == .html and std.mem.eql(u8, document.name(node), wanted);
}

pub fn attributesOf(document: *const Document, node: Index) []const Attribute {
    const span = document.nodes.items(.attributes)[node];
    return document.attributes[span.start..][0..span.len];
}

/// The value of an element's attribute named `wanted`, or null.
pub fn attribute(document: *const Document, node: Index, wanted: []const u8) ?[]const u8 {
    if (document.kind(node) != .element) return null;
    for (document.attributesOf(node)) |item| {
        if (std.mem.eql(u8, item.name.of(document.bytes), wanted)) return item.value.of(document.bytes);
    }
    return null;
}

/// The node of the `Dom` that made the document which element `node` is, or
/// null in a document read from a file.
pub fn origin(document: *const Document, node: Index) ?Index {
    const found = document.nodes.items(.origin)[node];
    return if (found == no_origin) null else found;
}

/// Whether the two hold the same nodes of the same `Dom`.
pub fn eql(a: *const Document, b: *const Document) bool {
    if (a.len() != b.len() or !std.mem.eql(u8, a.bytes, b.bytes) or a.attributes.len != b.attributes.len) return false;
    for (a.attributes, b.attributes) |x, y| if (!std.meta.eql(x, y)) return false;
    for (0..a.nodes.len) |i| if (!std.meta.eql(a.nodes.get(i), b.nodes.get(i))) return false;
    return true;
}

/// The children of `node`, in order, as `next` walks them.
pub fn children(document: *const Document, node: Index) Children {
    return .{ .document = document, .next_index = node + 1, .end = document.end(node) };
}

/// A walk over the children of one node, which `next` ends with null, as
/// `ComponentIterator` in std/fs/path.zig ends its walk.
pub const Children = struct {
    document: *const Document,
    next_index: Index,
    end: Index,

    pub fn next(it: *Children) ?Index {
        if (it.next_index >= it.end) return null;
        const child = it.next_index;
        it.next_index = it.document.end(child);
        return child;
    }
};

/// The first element in document order that is the HTML element `wanted`,
/// or null.
pub fn find(document: *const Document, wanted: []const u8) ?Index {
    var node: Index = 0;
    while (node < document.len()) : (node += 1) {
        if (document.isHtml(node, wanted)) return node;
    }
    return null;
}

/// An attribute as a parser hands it to `Builder.open`.
pub const Raw = struct {
    name: []const u8,
    value: []const u8,
    /// The name of its namespace, or empty for none.
    uri: []const u8 = "",
};

/// Fills a document in document order: `open` appends an element as a child
/// of the current one and makes it current, `close` ends the current one,
/// and `appendText` adds a text to the current one, joined to a text just
/// before it.
pub const Builder = struct {
    gpa: Allocator,
    nodes: std.MultiArrayList(Node) = .empty,
    attributes: std.ArrayList(Attribute) = .empty,
    bytes: std.ArrayList(u8) = .empty,
    /// The open elements, the current one last.
    stack: std.ArrayList(Index) = .empty,

    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Builder) void {
        b.nodes.deinit(b.gpa);
        b.attributes.deinit(b.gpa);
        b.bytes.deinit(b.gpa);
        b.stack.deinit(b.gpa);
        b.* = undefined;
    }

    /// The current element, or null before the root opens.
    pub fn current(b: *const Builder) ?Index {
        return if (b.stack.items.len == 0) null else b.stack.items[b.stack.items.len - 1];
    }

    pub fn nameOf(b: *const Builder, node: Index) []const u8 {
        return b.nodes.items(.span)[node].of(b.bytes.items);
    }

    pub fn namespaceOf(b: *const Builder, node: Index) Namespace {
        return b.nodes.items(.namespace)[node];
    }

    /// Opens an element named `element_name` with `raw` attributes, of which
    /// the first of each name counts, as the HTML tokenizer drops a
    /// repeated one (HTML §13.2.5.33).
    pub fn open(b: *Builder, element_name: []const u8, ns: Namespace, raw: []const Raw) Allocator.Error!Index {
        // A second root cannot exist: whatever follows the root's end goes
        // inside it, as the HTML parser's "after body" mode puts it back.
        if (b.stack.items.len == 0 and b.nodes.len != 0) {
            try b.stack.append(b.gpa, 0);
        }
        const index: Index = @intCast(b.nodes.len);
        const span = try b.copy(element_name);
        const first: u32 = @intCast(b.attributes.items.len);
        outer: for (raw, 0..) |item, i| {
            for (raw[0..i]) |before| if (std.mem.eql(u8, before.name, item.name)) continue :outer;
            try b.attributes.append(b.gpa, .{ .name = try b.copy(item.name), .value = try b.copy(item.value), .uri = try b.copy(item.uri) });
        }
        try b.nodes.append(b.gpa, .{
            .kind = .element,
            .parent = b.current() orelse index,
            .end = index + 1,
            .span = span,
            .namespace = ns,
            .attributes = .{ .start = first, .len = @intCast(b.attributes.items.len - first) },
        });
        try b.stack.append(b.gpa, index);
        return index;
    }

    /// Gives element `node` each of `raw` whose name it has no attribute of.
    pub fn addAttributes(b: *Builder, node: Index, raw: []const Raw) Allocator.Error!void {
        const span = &b.nodes.items(.attributes)[node];
        const first: u32 = @intCast(b.attributes.items.len);
        try b.attributes.ensureUnusedCapacity(b.gpa, span.len + raw.len);
        b.attributes.appendSliceAssumeCapacity(b.attributes.items[span.start..][0..span.len]);
        outer: for (raw) |item| {
            for (b.attributes.items[first..]) |own| if (std.mem.eql(u8, own.name.of(b.bytes.items), item.name)) continue :outer;
            b.attributes.appendAssumeCapacity(.{ .name = try b.copy(item.name), .value = try b.copy(item.value), .uri = try b.copy(item.uri) });
        }
        span.* = .{ .start = first, .len = @intCast(b.attributes.items.len - first) };
    }

    /// Names the namespace of element `node`, which is `.other`.
    pub fn setUri(b: *Builder, node: Index, name_of_namespace: []const u8) Allocator.Error!void {
        b.nodes.items(.uri)[node] = try b.copy(name_of_namespace);
    }

    /// Names the node of a `Dom` that element `node` is.
    pub fn setOrigin(b: *Builder, node: Index, from: Index) void {
        b.nodes.items(.origin)[node] = from;
    }

    /// Closes the current element.
    pub fn close(b: *Builder) void {
        const index = b.stack.pop() orelse return;
        b.nodes.items(.end)[index] = @intCast(b.nodes.len);
    }

    /// Closes elements until `node` is closed.
    pub fn closeThrough(b: *Builder, node: Index) void {
        while (b.stack.items.len != 0) {
            const top = b.stack.items[b.stack.items.len - 1];
            b.close();
            if (top == node) return;
        }
    }

    /// Adds `bytes` as a text of the current element. Text outside the root
    /// is dropped, as HTML drops it before `html` and XML forbids it.
    pub fn appendText(b: *Builder, bytes: []const u8) Allocator.Error!void {
        if (bytes.len == 0) return;
        const owner = b.current() orelse return;
        const last: Index = @intCast(b.nodes.len - 1);
        if (last != owner and b.nodes.items(.kind)[last] == .text and b.nodes.items(.parent)[last] == owner) {
            const span = &b.nodes.items(.span)[last];
            try b.bytes.ensureUnusedCapacity(b.gpa, span.len + bytes.len);
            // The attributes of a later tag may stand after the text before.
            if (span.start + span.len != b.bytes.items.len) {
                const start: u32 = @intCast(b.bytes.items.len);
                b.bytes.appendSliceAssumeCapacity(b.bytes.items[span.start..][0..span.len]);
                span.start = start;
            }
            b.bytes.appendSliceAssumeCapacity(bytes);
            span.len += @intCast(bytes.len);
            return;
        }
        const index: Index = @intCast(b.nodes.len);
        try b.nodes.append(b.gpa, .{
            .kind = .text,
            .parent = owner,
            .end = index + 1,
            .span = try b.copy(bytes),
        });
    }

    fn copy(b: *Builder, bytes: []const u8) Allocator.Error!Span {
        const start: u32 = @intCast(b.bytes.items.len);
        try b.bytes.appendSlice(b.gpa, bytes);
        return .{ .start = start, .len = @intCast(bytes.len) };
    }

    /// Closes every open element and hands over what was built. The builder
    /// is empty afterwards.
    pub fn finish(b: *Builder, is_xml: bool) Allocator.Error!Document {
        while (b.stack.items.len != 0) b.close();
        if (b.nodes.len == 0) _ = try b.open("html", .html, &.{});
        while (b.stack.items.len != 0) b.close();
        const attributes = try b.attributes.toOwnedSlice(b.gpa);
        errdefer b.gpa.free(attributes);
        const bytes = try b.bytes.toOwnedSlice(b.gpa);
        return .{ .nodes = b.nodes.toOwnedSlice(), .attributes = attributes, .bytes = bytes, .is_xml = is_xml };
    }
};

const testing = std.testing;

test "a subtree is one stretch, and a text joins the text before it" {
    var b: Builder = .init(testing.allocator);
    defer b.deinit();
    _ = try b.open("html", .html, &.{});
    _ = try b.open("body", .html, &.{.{ .name = "class", .value = "a" }});
    try b.appendText("one ");
    try b.appendText("two");
    _ = try b.open("p", .html, &.{ .{ .name = "id", .value = "x" }, .{ .name = "id", .value = "y" } });
    b.close();
    try b.appendText("three");
    var document = try b.finish(false);
    defer document.deinit(testing.allocator);

    try testing.expectEqual(5, document.len());
    try testing.expectEqualStrings("body", document.name(1));
    try testing.expectEqualStrings("a", document.attribute(1, "class").?);
    try testing.expectEqualStrings("one two", document.text(2));
    try testing.expectEqualStrings("x", document.attribute(3, "id").?);
    try testing.expectEqual(1, document.attributesOf(3).len);
    try testing.expectEqual(5, document.end(1));
    try testing.expectEqual(1, document.parent(3).?);
    try testing.expectEqual(null, document.parent(0));

    var it = document.children(1);
    try testing.expectEqual(2, it.next().?);
    try testing.expectEqual(3, it.next().?);
    try testing.expectEqual(4, it.next().?);
    try testing.expectEqual(null, it.next());
}
