//! A page as a tree that a script changes: a `Document` whose nodes can come,
//! go, move and take other attributes and texts (DOM §4). `Script.zig` changes
//! it, and `document` gives the page as it stands, in which each node names
//! the node of this tree that it is. Modelled on std/DoublyLinkedList.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const Document = @import("Document.zig");
const Dom = @This();

/// Holds the nodes and all that they point at.
arena: Allocator,
nodes: std.ArrayList(Node) = .empty,
/// The page's root element, or null once the script took it out.
root: ?Index = null,
is_xml: bool,
is_quirks: bool,
encoding: @FieldType(Document, "encoding"),
/// How many of `nodes` came from the page's source, and how many of those the
/// parser has read so far. The others are not there yet.
source_len: Index,
parsed_len: Index,

pub const Index = Document.Index;

/// The attributes that hold what a script gave an element beside those of the
/// page: the focus, and its number in the top layer as a popover that is open
/// or as a modal dialog. A node that leaves its place loses them.
pub const states = struct {
    pub const focus = "zui-wpt-focus";
    pub const popover = "zui-wpt-popover";
    pub const modal = "zui-wpt-modal";
};

pub const Node = struct {
    kind: Kind,
    namespace: Document.Namespace = .html,
    /// An element's local name, or a text's bytes.
    bytes: []const u8 = "",
    /// The name of an element's namespace, when it is `.other`.
    uri: []const u8 = "",
    attributes: std.ArrayList(Document.Raw) = .empty,
    parent: ?Index = null,
    first: ?Index = null,
    last: ?Index = null,
    previous: ?Index = null,
    next: ?Index = null,

    pub const Kind = enum { element, text, fragment };
};

/// Makes a tree of `source`, which it points into, with every node read.
pub fn init(arena: Allocator, source: *const Document) Allocator.Error!Dom {
    var dom: Dom = .{
        .arena = arena,
        .is_xml = source.is_xml,
        .is_quirks = source.is_quirks,
        .encoding = source.encoding,
        .source_len = source.len(),
        .parsed_len = source.len(),
    };
    try dom.graft(source, 0, null);
    dom.root = 0;
    return dom;
}

/// Adds copies of `from` of `source` and of all inside it as the last child of
/// `parent`, or as a tree of their own for null.
fn graft(dom: *Dom, source: *const Document, from: Index, parent: ?Index) Allocator.Error!void {
    const offset = dom.nodes.items.len;
    var at = from;
    while (at < source.end(from)) : (at += 1) {
        const node: Index = @intCast(dom.nodes.items.len);
        const made = try dom.nodes.addOne(dom.arena);
        made.* = switch (source.kind(at)) {
            .text => .{ .kind = .text, .bytes = source.text(at) },
            .element => .{ .kind = .element, .bytes = source.name(at), .namespace = source.namespace(at), .uri = source.uri(at) },
        };
        for (source.attributesOf(at)) |item| {
            try made.attributes.append(dom.arena, .{ .name = item.name.of(source.bytes), .value = item.value.of(source.bytes), .uri = item.uri.of(source.bytes) });
        }
        const up = if (at == from) parent else @as(Index, @intCast(offset + source.parent(at).? - from));
        if (up) |around| dom.link(node, around, null);
    }
}

pub fn kindOf(dom: *const Dom, node: Index) Node.Kind {
    return dom.nodes.items[node].kind;
}

/// Whether the parser has read `node`, or a script made it.
fn isThere(dom: *const Dom, node: Index) bool {
    return node < dom.parsed_len or node >= dom.source_len;
}

/// Whether `node` is in the page.
pub fn isInPage(dom: *const Dom, node: Index) bool {
    return dom.root != null and dom.topOf(node) == dom.root.?;
}

fn topOf(dom: *const Dom, node: Index) Index {
    var at = node;
    while (dom.nodes.items[at].parent) |up| at = up;
    return at;
}

/// Whether `node` is `around` or inside it.
pub fn isInside(dom: *const Dom, node: Index, around: Index) bool {
    var at: ?Index = node;
    while (at) |up| : (at = dom.nodes.items[up].parent) if (up == around) return true;
    return false;
}

/// Whether `node` is the shadow tree that a page declares, which is no child
/// of its host (HTML §4.12.3).
fn isShadow(dom: *const Dom, node: Index) bool {
    return dom.isHtml(node, "template") and dom.attribute(node, "shadowrootmode") != null;
}

pub fn isHtml(dom: *const Dom, node: Index, name: []const u8) bool {
    const item = &dom.nodes.items[node];
    return item.kind == .element and item.namespace == .html and std.mem.eql(u8, item.bytes, name);
}

/// The first child of `node`, or null.
pub fn firstChild(dom: *const Dom, node: Index) ?Index {
    return dom.shown(dom.nodes.items[node].first, .next);
}

pub fn lastChild(dom: *const Dom, node: Index) ?Index {
    return dom.shown(dom.nodes.items[node].last, .previous);
}

pub fn next(dom: *const Dom, node: Index) ?Index {
    return dom.shown(dom.nodes.items[node].next, .next);
}

pub fn previous(dom: *const Dom, node: Index) ?Index {
    return dom.shown(dom.nodes.items[node].previous, .previous);
}

const Way = enum { next, previous };

/// The first node from `start` on, along `way`, that a script finds there.
fn shown(dom: *const Dom, start: ?Index, way: Way) ?Index {
    var at = start;
    while (at) |node| {
        if (dom.isThere(node) and !dom.isShadow(node)) return node;
        at = switch (way) {
            .next => dom.nodes.items[node].next,
            .previous => dom.nodes.items[node].previous,
        };
    }
    return null;
}

pub fn parentOf(dom: *const Dom, node: Index) ?Index {
    return dom.nodes.items[node].parent;
}

/// The node after `node` in a walk over `top` and all inside it that enters
/// each element before the next, or null at its end. It passes over what a
/// `template` holds, which is not in the page (HTML §4.12.3).
pub fn after(dom: *const Dom, node: Index, top: Index) ?Index {
    if (!dom.isHtml(node, "template")) if (dom.firstChild(node)) |child| return child;
    var at = node;
    while (at != top) : (at = dom.parentOf(at).?) if (dom.next(at)) |sibling| return sibling;
    return null;
}

/// Puts `node`, which has no parent, inside `parent` before `sibling`, or last
/// for null.
fn link(dom: *Dom, node: Index, parent: Index, sibling: ?Index) void {
    const items = dom.nodes.items;
    assert(items[node].parent == null);
    const before = if (sibling) |following| items[following].previous else items[parent].last;
    items[node].parent = parent;
    items[node].previous = before;
    items[node].next = sibling;
    if (before) |found| items[found].next = node else items[parent].first = node;
    if (sibling) |found| items[found].previous = node else items[parent].last = node;
}

/// Takes `node` out of its parent, if it has one.
pub fn remove(dom: *Dom, node: Index) void {
    const items = dom.nodes.items;
    dom.dropStates(node);
    if (dom.root == node) dom.root = null;
    const parent = items[node].parent orelse return;
    if (items[node].previous) |found| items[found].next = items[node].next else items[parent].first = items[node].next;
    if (items[node].next) |found| items[found].previous = items[node].previous else items[parent].last = items[node].previous;
    items[node].parent = null;
    items[node].previous = null;
    items[node].next = null;
}

/// Takes the `states` from `node` and from all inside it.
fn dropStates(dom: *Dom, node: Index) void {
    var at: ?Index = node;
    while (at) |inside| : (at = dom.after(inside, node)) {
        for ([_][]const u8{ states.focus, states.popover, states.modal }) |state| dom.removeAttribute(inside, state);
    }
}

/// The first element of the page that `state` holds for, or null.
pub fn holderOf(dom: *const Dom, state: []const u8) ?Index {
    const root = dom.root orelse return null;
    var at: ?Index = root;
    while (at) |node| : (at = dom.after(node, root)) if (dom.attribute(node, state) != null) return node;
    return null;
}

/// Whether a sheet in the page or the style of an element holds `name`.
pub fn mentions(dom: *const Dom, name: []const u8) bool {
    for (dom.nodes.items, 0..) |*item, i| {
        const is_sheet = item.kind == .text and item.parent != null and dom.isHtml(item.parent.?, "style");
        const text = if (is_sheet) item.bytes else dom.attribute(@intCast(i), "style") orelse continue;
        if (std.ascii.findIgnoreCase(text, name) != null) return true;
    }
    return false;
}

/// Moves `node`, or what it holds where it is a fragment, into `parent`
/// before `sibling`, or last for null (DOM §concept-node-insert). Fails where
/// `parent` cannot hold it.
pub fn insert(dom: *Dom, node: Index, parent: Index, sibling: ?Index) error{Hierarchy}!void {
    if (dom.kindOf(parent) == .text or dom.isInside(parent, node)) return error.Hierarchy;
    var following = sibling;
    if (following) |found| {
        if (dom.parentOf(found) != parent) return error.Hierarchy;
        if (found == node) following = dom.nodes.items[node].next;
    } else {
        // What the parser has yet to read comes after what is there now.
        var at = dom.nodes.items[parent].last;
        while (at) |last| : (at = dom.nodes.items[last].previous) {
            if (dom.isThere(last)) break;
            following = last;
        }
    }
    if (dom.kindOf(node) == .fragment) {
        while (dom.nodes.items[node].first) |child| {
            dom.remove(child);
            dom.link(child, parent, following);
        }
        return;
    }
    dom.remove(node);
    dom.link(node, parent, following);
}

/// Takes every child out of `node`.
pub fn empty(dom: *Dom, node: Index) void {
    while (dom.firstChild(node)) |child| dom.remove(child);
}

pub fn createElement(dom: *Dom, name: []const u8) Allocator.Error!Index {
    const node: Index = @intCast(dom.nodes.items.len);
    try dom.nodes.append(dom.arena, .{ .kind = .element, .bytes = name });
    return node;
}

pub fn createText(dom: *Dom, bytes: []const u8) Allocator.Error!Index {
    const node: Index = @intCast(dom.nodes.items.len);
    try dom.nodes.append(dom.arena, .{ .kind = .text, .bytes = bytes });
    return node;
}

/// Adds `bytes` as a text after the children of `node`.
pub fn insertText(dom: *Dom, node: Index, bytes: []const u8) Allocator.Error!void {
    dom.link(try dom.createText(bytes), node, null);
}

pub fn createFragment(dom: *Dom) Allocator.Error!Index {
    const node: Index = @intCast(dom.nodes.items.len);
    try dom.nodes.append(dom.arena, .{ .kind = .fragment });
    return node;
}

/// Adds copies of the children of `from` of `source`, which outlives the tree,
/// after those of `node`.
pub fn adopt(dom: *Dom, node: Index, source: *const Document, from: Index) Allocator.Error!void {
    var children = source.children(from);
    while (children.next()) |child| try dom.graft(source, child, node);
}

/// A copy of `node`, with copies of all inside it where it `is_deep`.
pub fn clone(dom: *Dom, node: Index, is_deep: bool) Allocator.Error!Index {
    const made: Index = @intCast(dom.nodes.items.len);
    const from = dom.nodes.items[node];
    try dom.nodes.append(dom.arena, .{
        .kind = from.kind,
        .namespace = from.namespace,
        .bytes = from.bytes,
        .uri = from.uri,
        .attributes = try from.attributes.clone(dom.arena),
    });
    for ([_][]const u8{ states.focus, states.popover, states.modal }) |state| dom.removeAttribute(made, state);
    if (!is_deep) return made;
    var child = from.first;
    while (child) |inside| : (child = dom.nodes.items[inside].next) {
        if (dom.isThere(inside)) dom.link(try dom.clone(inside, true), made, null);
    }
    return made;
}

/// The value of an element's attribute named `name`, or null.
pub fn attribute(dom: *const Dom, node: Index, name: []const u8) ?[]const u8 {
    for (dom.nodes.items[node].attributes.items) |item| if (std.mem.eql(u8, item.name, name)) return item.value;
    return null;
}

pub fn setAttribute(dom: *Dom, node: Index, name: []const u8, value: []const u8) Allocator.Error!void {
    const attributes = &dom.nodes.items[node].attributes;
    for (attributes.items) |*item| if (std.mem.eql(u8, item.name, name)) {
        item.value = value;
        return;
    };
    try attributes.append(dom.arena, .{ .name = name, .value = value });
}

pub fn removeAttribute(dom: *Dom, node: Index, name: []const u8) void {
    const attributes = &dom.nodes.items[node].attributes;
    for (attributes.items, 0..) |item, i| if (std.mem.eql(u8, item.name, name)) {
        _ = attributes.orderedRemove(i);
        return;
    };
}

/// The texts inside `node`, one after another.
pub fn textContent(dom: *const Dom, arena: Allocator, node: Index) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var at: ?Index = node;
    while (at) |inside| : (at = dom.after(inside, node)) {
        if (dom.kindOf(inside) == .text) try out.appendSlice(arena, dom.nodes.items[inside].bytes);
    }
    return out.items;
}

/// The tree of `top` as a document that the caller frees with `gpa`, each node
/// of which has as its `origin` the node of this tree that it is. Fails for a
/// tree whose top is no element.
pub fn document(dom: *const Dom, gpa: Allocator, top: Index) (Allocator.Error || error{NoElement})!Document {
    if (dom.kindOf(top) != .element) return error.NoElement;
    var builder: Document.Builder = .init(gpa);
    defer builder.deinit();
    try dom.build(&builder, top);
    var result = try builder.finish(dom.is_xml);
    result.is_quirks = dom.is_quirks;
    result.encoding = dom.encoding;
    return result;
}

fn build(dom: *const Dom, builder: *Document.Builder, node: Index) Allocator.Error!void {
    if (!dom.isThere(node)) return;
    const item = &dom.nodes.items[node];
    if (item.kind == .text) return builder.appendText(item.bytes);
    const opened = try builder.open(item.bytes, item.namespace, item.attributes.items);
    builder.setOrigin(opened, node);
    if (item.namespace == .other) try builder.setUri(opened, item.uri);
    var child = item.first;
    while (child) |inside| : (child = dom.nodes.items[inside].next) try dom.build(builder, inside);
    builder.closeThrough(opened);
}

const testing = std.testing;
const html = @import("html.zig");

fn expectPage(dom: *const Dom, expected: []const u8) !void {
    var page = try dom.document(testing.allocator, dom.root.?);
    defer page.deinit(testing.allocator);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try write(&page, page.find("body").?, &out.writer);
    try testing.expectEqualStrings(expected, out.written());
}

fn write(page: *const Document, node: Index, w: *std.Io.Writer) !void {
    if (page.kind(node) == .text) return w.writeAll(page.text(node));
    try w.print("<{s}", .{page.name(node)});
    for (page.attributesOf(node)) |item| try w.print(" {s}={s}", .{ item.name.of(page.bytes), item.value.of(page.bytes) });
    try w.writeAll(">");
    var children = page.children(node);
    while (children.next()) |child| try write(page, child, w);
    try w.writeAll("</>");
}

fn findHtml(dom: *const Dom, name: []const u8) Index {
    for (0..dom.nodes.items.len) |i| if (dom.isHtml(@intCast(i), name)) return @intCast(i);
    unreachable;
}

test "nodes come, go, move and keep what they hold" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const source = try html.parse(arena.allocator(), "<!DOCTYPE html><body><p>a</p><b id=x>b</b>c");
    var dom: Dom = try .init(arena.allocator(), &source);
    const body = findHtml(&dom, "body");
    const p = findHtml(&dom, "p");
    const b = findHtml(&dom, "b");
    try testing.expectEqual(b, dom.next(p).?);
    try testing.expectEqual(p, dom.previous(b).?);

    try dom.insert(p, body, null);
    try expectPage(&dom, "<body><b id=x>b</>c<p>a</></>");
    try dom.insert(b, p, dom.firstChild(p));
    try expectPage(&dom, "<body>c<p><b id=x>b</>a</></>");
    try testing.expectError(error.Hierarchy, dom.insert(p, b, null));

    const copy = try dom.clone(p, true);
    dom.removeAttribute(b, "id");
    try dom.setAttribute(b, "class", "y");
    const fragment = try dom.createFragment();
    try dom.insert(try dom.createText("d"), fragment, null);
    try dom.insert(copy, fragment, null);
    try dom.insert(fragment, body, p);
    try expectPage(&dom, "<body>cd<p><b id=x>b</>a</><p><b class=y>b</>a</></>");
    dom.empty(p);
    dom.remove(copy);
    try expectPage(&dom, "<body>cd<p></></>");
    try testing.expect(dom.isInPage(p) and !dom.isInPage(copy) and !dom.isInPage(b));
}

test "a node that the parser has not read is not there, and what comes before it goes before it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const source = try html.parse(arena.allocator(), "<!DOCTYPE html><body><p>a</p><b>b</b>");
    var dom: Dom = try .init(arena.allocator(), &source);
    const body = findHtml(&dom, "body");
    dom.parsed_len = findHtml(&dom, "b");
    try testing.expectEqual(null, dom.next(findHtml(&dom, "p")));
    try dom.insert(try dom.createElement("i"), body, null);
    try expectPage(&dom, "<body><p>a</><i></></>");
    dom.parsed_len = dom.source_len;
    try expectPage(&dom, "<body><p>a</><i></><b>b</></>");
}

test "a document names the node that each of its elements is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const source = try html.parse(arena.allocator(), "<!DOCTYPE html><body><p></p><b></b>");
    var dom: Dom = try .init(arena.allocator(), &source);
    const b = findHtml(&dom, "b");
    dom.remove(findHtml(&dom, "p"));
    var page = try dom.document(testing.allocator, dom.root.?);
    defer page.deinit(testing.allocator);
    try testing.expectEqual(b, page.origin(page.find("b").?).?);
    try testing.expectEqual(null, source.origin(0));
}
