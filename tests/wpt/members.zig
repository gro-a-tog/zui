//! The members of a page's nodes that a script may read, write and call, by
//! the names JavaScript gives them (DOM, HTML §3.2, CSSOM View). `Script.zig`
//! runs the statements that use them. A member that is not here leaves the
//! page unread.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");
const Dom = @import("Dom.zig");
const Script = @import("Script.zig");
const Selector = @import("query.zig").Selector;
const html = @import("html.zig");
const inline_style = @import("inline_style.zig");
const Error = Script.Error;
const Index = Dom.Index;
const Value = Script.Value;

/// A member that is no reflected attribute, by its name with words apart.
const Member = enum {
    // What a node gives.
    body,
    child_element_count,
    child_nodes,
    children,
    class_list,
    class_name,
    data,
    document_element,
    first_child,
    first_element_child,
    fonts,
    head,
    inner_html,
    inner_text,
    last_child,
    last_element_child,
    length,
    next_element_sibling,
    next_sibling,
    node_value,
    parent_element,
    parent_node,
    previous_element_sibling,
    previous_sibling,
    ready,
    ready_state,
    style,
    text_content,
    // What a layout gives.
    client_height,
    client_left,
    client_top,
    client_width,
    offset_height,
    offset_left,
    offset_parent,
    offset_top,
    offset_width,
    scroll_height,
    scroll_left,
    scroll_top,
    scroll_width,
    get_bounding_client_rect,
    get_client_rects,
    get_property_value,
    // What finds.
    closest,
    contains,
    get_element_by_id,
    get_elements_by_class_name,
    get_elements_by_tag_name,
    has_child_nodes,
    matches,
    query_selector,
    query_selector_all,
    // What changes.
    add,
    after,
    append,
    append_child,
    append_data,
    before,
    clone_node,
    create_document_fragment,
    create_element,
    create_text_node,
    css_text,
    delete_data,
    get_attribute,
    has_attribute,
    insert_adjacent_element,
    insert_adjacent_html,
    insert_adjacent_text,
    insert_before,
    insert_data,
    prepend,
    remove,
    remove_attribute,
    remove_child,
    remove_property,
    replace,
    replace_child,
    replace_children,
    replace_data,
    replace_with,
    set_attribute,
    set_property,
    toggle,
    toggle_attribute,
    // What a page waits for, and its scrolling.
    add_event_listener,
    all,
    @"catch",
    finally,
    load,
    onload,
    resolve,
    scroll,
    scroll_by,
    scroll_into_view,
    scroll_to,
    scrolling_element,
    then,
    // What moves the focus and fills the top layer.
    blur,
    close,
    focus,
    hide_popover,
    show_modal,
    show_popover,
    toggle_popover,
};

const by_name = mapOf(Member);

/// The tags of `E`, each by its name as JavaScript writes it.
pub fn mapOf(comptime E: type) std.StaticStringMap(E) {
    return .initComptime(names: {
        const tags = std.enums.values(E);
        var pairs: [tags.len]struct { []const u8, E } = undefined;
        @setEvalBranchQuota(20_000);
        for (tags, &pairs) |tag, *pair| pair.* = .{ camelCase(@tagName(tag)), tag };
        break :names pairs;
    });
}

/// `words`, which underscores part, as JavaScript writes them.
fn camelCase(comptime words: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        var it = std.mem.splitScalar(u8, words, '_');
        while (it.next()) |word| {
            const spelled = std.StaticStringMap([]const u8).initComptime(.{ .{ "html", "HTML" }, .{ "nan", "NaN" } }).get(word);
            out = out ++ if (spelled) |own| own else if (out.len == 0) word else .{std.ascii.toUpper(word[0])} ++ word[1..];
        }
        return out;
    }
}

/// An attribute that a member reads and writes (HTML §2.6.1).
const Reflection = struct {
    attribute: []const u8,
    kind: enum { text, number, boolean } = .text,
    /// The elements that have it, or all where there are none.
    elements: []const []const u8 = &.{},
};

const reflections = std.StaticStringMap(Reflection).initComptime(.{
    .{ "align", Reflection{ .attribute = "align", .elements = &.{ "caption", "col", "colgroup", "div", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "img", "p", "table", "tbody", "td", "tfoot", "th", "thead", "tr" } } },
    .{ "colSpan", Reflection{ .attribute = "colspan", .kind = .number, .elements = &.{ "td", "th" } } },
    .{ "dir", Reflection{ .attribute = "dir" } },
    .{ "height", Reflection{ .attribute = "height", .elements = &.{ "canvas", "img", "td", "th", "video" } } },
    .{ "hidden", Reflection{ .attribute = "hidden", .kind = .boolean } },
    .{ "href", Reflection{ .attribute = "href", .elements = &.{ "a", "area", "link" } } },
    .{ "id", Reflection{ .attribute = "id" } },
    .{ "lang", Reflection{ .attribute = "lang" } },
    .{ "media", Reflection{ .attribute = "media", .elements = &.{ "link", "style" } } },
    .{ "open", Reflection{ .attribute = "open", .kind = .boolean, .elements = &.{ "details", "dialog" } } },
    .{ "reversed", Reflection{ .attribute = "reversed", .kind = .boolean, .elements = &.{"ol"} } },
    .{ "rowSpan", Reflection{ .attribute = "rowspan", .kind = .number, .elements = &.{ "td", "th" } } },
    .{ "slot", Reflection{ .attribute = "slot" } },
    .{ "span", Reflection{ .attribute = "span", .kind = .number, .elements = &.{ "col", "colgroup" } } },
    .{ "src", Reflection{ .attribute = "src", .elements = &.{ "embed", "img", "video" } } },
    .{ "start", Reflection{ .attribute = "start", .kind = .number, .elements = &.{"ol"} } },
    .{ "title", Reflection{ .attribute = "title" } },
    .{ "type", Reflection{ .attribute = "type", .elements = &.{ "li", "ol", "ul" } } },
    .{ "value", Reflection{ .attribute = "value", .kind = .number, .elements = &.{"li"} } },
    .{ "width", Reflection{ .attribute = "width", .elements = &.{ "canvas", "col", "colgroup", "hr", "img", "table", "td", "th", "video" } } },
});

/// The members of what `getBoundingClientRect` returns.
const rect_members = std.StaticStringMap(void).initComptime(.{ .{"bottom"}, .{"height"}, .{"left"}, .{"right"}, .{"top"}, .{"width"}, .{"x"}, .{"y"} });

/// Whether some value here has a member `name`.
pub fn isKnown(name: []const u8) bool {
    return by_name.has(name) or reflections.has(name) or rect_members.has(name);
}

/// Nodes that a script looked for. All but the fixed ones are looked for
/// again at each use, since they follow the page (DOM §old-style-collections).
pub const Nodes = union(enum) {
    fixed: []const Index,
    child_nodes: Index,
    children: Index,
    class: Search,
    tag: Search,

    const Search = struct { top: Index, name: []const u8 };

    /// The nodes there are now.
    pub fn list(nodes: *const Nodes, script: *Script) Allocator.Error![]const Index {
        const dom = &script.dom;
        var found: std.ArrayList(Index) = .empty;
        switch (nodes.*) {
            .fixed => |fixed| return fixed,
            .child_nodes, .children => |parent| {
                var child = dom.firstChild(parent);
                while (child) |node| : (child = dom.next(node)) {
                    if (nodes.* == .child_nodes or dom.kindOf(node) == .element) try found.append(script.arena, node);
                }
            },
            .class, .tag => |search| {
                var next: ?Index = search.top;
                while (next) |node| : (next = dom.after(node, search.top)) {
                    if (dom.kindOf(node) != .element or (node == search.top and dom.root != node)) continue;
                    const is_match = if (nodes.* == .class) hasClasses(dom, node, search.name) else std.mem.eql(u8, search.name, "*") or isNamed(dom, node, search.name);
                    if (is_match) try found.append(script.arena, node);
                }
            },
        }
        return found.items;
    }

    pub fn at(nodes: *const Nodes, script: *Script, i: usize) Allocator.Error!?Index {
        const now = try nodes.list(script);
        return if (i < now.len) now[i] else null;
    }
};

fn isNamed(dom: *const Dom, node: Index, name: []const u8) bool {
    const own = dom.nodes.items[node];
    return if (own.namespace == .html and !dom.is_xml) std.ascii.eqlIgnoreCase(own.bytes, name) else std.mem.eql(u8, own.bytes, name);
}

const whitespace = " \t\n\r\x0c";

fn hasClasses(dom: *const Dom, node: Index, names: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, names, whitespace);
    var is_empty = true;
    while (it.next()) |name| : (is_empty = false) if (!hasClass(dom, node, name)) return false;
    return !is_empty;
}

fn hasClass(dom: *const Dom, node: Index, name: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, dom.attribute(node, "class") orelse return false, whitespace);
    while (it.next()) |class| if (std.mem.eql(u8, class, name)) return true;
    return false;
}

/// The first element of the page whose id is `id`, or null.
pub fn elementById(script: *const Script, id: []const u8) ?Index {
    const dom = &script.dom;
    const root = dom.root orelse return null;
    var next: ?Index = root;
    while (next) |node| : (next = dom.after(node, root)) {
        if (dom.kindOf(node) != .element) continue;
        if (dom.attribute(node, "id")) |own| if (std.mem.eql(u8, own, id)) return node;
    }
    return null;
}

/// The first child of the page's root named `name`, or null.
fn partOfPage(dom: *const Dom, name: []const u8) ?Index {
    var child = dom.firstChild(dom.root orelse return null);
    while (child) |node| : (child = dom.next(node)) if (dom.isHtml(node, name)) return node;
    return null;
}

fn valueOf(node: ?Index) Value {
    return if (node) |found| .{ .node = found } else .null;
}

const Way = enum { first, last, next, previous };

/// The nearest node from `node` along `way`, of any kind or an element.
fn step(dom: *const Dom, node: Index, way: Way, is_element: bool) Value {
    var at = switch (way) {
        .first => dom.firstChild(node),
        .last => dom.lastChild(node),
        .next => dom.next(node),
        .previous => dom.previous(node),
    };
    while (at) |found| {
        if (!is_element or dom.kindOf(found) == .element) return .{ .node = found };
        at = switch (way) {
            .first, .next => dom.next(found),
            .last, .previous => dom.previous(found),
        };
    }
    return .null;
}

fn makeNodes(script: *Script, nodes: Nodes) Allocator.Error!Value {
    const made = try script.arena.create(Nodes);
    made.* = nodes;
    return .{ .nodes = made };
}

/// Reads member `name` of `object`.
pub fn get(script: *Script, object: Value, name: []const u8) Error!Value {
    const dom = &script.dom;
    const maybe_member = by_name.get(name);
    switch (object) {
        .document => switch (maybe_member orelse return unknownMember(script, object, name)) {
            .body => return valueOf(partOfPage(dom, "body")),
            .head => return valueOf(partOfPage(dom, "head")),
            .document_element => return valueOf(dom.root),
            // In quirks mode it is the body, unless that scrolls by itself.
            .scrolling_element => if (!dom.is_quirks) return valueOf(dom.root),
            .fonts => return .fonts,
            .ready_state => return .{ .string = switch (script.phase) {
                .parsing => "loading",
                .interactive => "interactive",
                .complete, .frames => "complete",
            } },
            // A page of another age asks whether there is one.
            .create_element, .get_element_by_id, .query_selector => return .{ .native = .method },
            else => {},
        },
        .fonts => if (maybe_member == .ready) return .{ .promise = script.fonts_ready },
        .computed => |node| {
            try script.endStage();
            return makeOwn(script, node, try inline_style.propertyOf(script.arena, name));
        },
        .nodes => |nodes| if (maybe_member == .length) return .{ .number = @floatFromInt((try nodes.list(script)).len) },
        .node => |node| {
            const is_element = dom.kindOf(node) == .element;
            if (is_element) if (reflections.get(name)) |reflection| if (hasReflection(dom, node, reflection)) return reflected(script, node, reflection);
            switch (maybe_member orelse return unknownMember(script, object, name)) {
                .style => if (is_element) return .{ .style = node },
                .class_list => if (is_element) return .{ .classes = node },
                .class_name => if (is_element) return .{ .string = dom.attribute(node, "class") orelse "" },
                .parent_node => return if (dom.root == node) .document else valueOf(dom.parentOf(node)),
                .parent_element => {
                    const parent = dom.parentOf(node) orelse return .null;
                    return if (dom.kindOf(parent) == .element) .{ .node = parent } else .null;
                },
                .first_child => return step(dom, node, .first, false),
                .last_child => return step(dom, node, .last, false),
                .next_sibling => return step(dom, node, .next, false),
                .previous_sibling => return step(dom, node, .previous, false),
                .first_element_child => return step(dom, node, .first, true),
                .last_element_child => return step(dom, node, .last, true),
                .next_element_sibling => return step(dom, node, .next, true),
                .previous_element_sibling => return step(dom, node, .previous, true),
                .child_nodes => return makeNodes(script, .{ .child_nodes = node }),
                .children => return makeNodes(script, .{ .children = node }),
                .child_element_count => {
                    const nodes: Nodes = .{ .children = node };
                    return .{ .number = @floatFromInt((try nodes.list(script)).len) };
                },
                .text_content => return .{ .string = try dom.textContent(script.arena, node) },
                .data, .node_value => if (!is_element) return .{ .string = dom.nodes.items[node].bytes },
                .client_height, .client_left, .client_top, .client_width, .offset_height, .offset_left, .offset_parent, .offset_top, .offset_width, .scroll_height, .scroll_left, .scroll_top, .scroll_width => {
                    try script.endStage();
                    return .unknown;
                },
                else => {},
            }
        },
        else => {},
    }
    return unknownMember(script, object, name);
}

fn unknownMember(script: *Script, object: Value, name: []const u8) Error {
    if (object == .node and script.dom.kindOf(object.node) == .element) return script.fail("{s}.{s}", .{ script.dom.nodes.items[object.node].bytes, name });
    return script.fail("{t}.{s}", .{ object, name });
}

fn hasReflection(dom: *const Dom, node: Index, reflection: Reflection) bool {
    if (dom.nodes.items[node].namespace != .html) return std.mem.eql(u8, reflection.attribute, "id");
    if (reflection.elements.len == 0) return true;
    return for (reflection.elements) |name| {
        if (dom.isHtml(node, name)) break true;
    } else false;
}

fn reflected(script: *Script, node: Index, reflection: Reflection) Error!Value {
    const value = script.dom.attribute(node, reflection.attribute);
    switch (reflection.kind) {
        .text => return .{ .string = value orelse "" },
        .boolean => return .{ .boolean = value != null },
        .number => return .{ .number = std.fmt.parseFloat(f64, value orelse "") catch return script.fail("reads {s}", .{reflection.attribute}) },
    }
}

/// Sets member `name` of `object`.
pub fn set(script: *Script, object: Value, name: []const u8, value: Value) Error!void {
    const dom = &script.dom;
    const maybe_member = by_name.get(name);
    switch (object) {
        .style => |node| {
            if (maybe_member == .css_text) return setAttribute(script, node, "style", try script.textOf(value));
            return setProperty(script, node, try inline_style.propertyOf(script.arena, name), value, false);
        },
        .node => |node| {
            const is_element = dom.kindOf(node) == .element;
            if (is_element) if (reflections.get(name)) |reflection| if (hasReflection(dom, node, reflection)) {
                if (reflection.kind != .boolean) return setAttribute(script, node, reflection.attribute, try script.textOf(value));
                if (value != .boolean) return script.fail("{s} = {t}", .{ name, value });
                if (value.boolean) return setAttribute(script, node, reflection.attribute, "");
                script.change();
                return dom.removeAttribute(node, reflection.attribute);
            };
            switch (maybe_member orelse return unknownMember(script, object, name)) {
                .style => if (is_element) return setAttribute(script, node, "style", try script.textOf(value)),
                .class_name => if (is_element) return setAttribute(script, node, "class", try script.textOf(value)),
                .text_content => {
                    const text = if (value == .null) "" else try script.textOf(value);
                    if (!is_element and dom.kindOf(node) == .text) return setText(script, node, text);
                    script.change();
                    dom.empty(node);
                    if (text.len != 0) try insert(script, try dom.createText(text), node, null);
                    return;
                },
                .inner_text => if (is_element) {
                    script.change();
                    dom.empty(node);
                    var lines = std.mem.splitScalar(u8, try script.textOf(value), '\n');
                    var is_first = true;
                    while (lines.next()) |line| : (is_first = false) {
                        if (!is_first) try insert(script, try dom.createElement("br"), node, null);
                        if (line.len != 0) try insert(script, try dom.createText(line), node, null);
                    }
                    return;
                },
                .inner_html => if (is_element) {
                    const fragment = try parseFragment(script, node, try script.textOf(value));
                    dom.empty(node);
                    return insert(script, fragment, node, null);
                },
                .data, .node_value => if (dom.kindOf(node) == .text) return setText(script, node, try script.textOf(value)),
                .onload => if (dom.isHtml(node, "img")) {
                    try script.expectFunction(value);
                    try script.picture_handlers.put(script.arena, node, value);
                    // One that the page names may have loaded already.
                    if (dom.attribute(node, "src") != null and script.phase == .parsing) try script.startLoading(node);
                    return;
                },
                .scroll_top => return script.scroll(.{ .node = node, .y = @floatCast(try script.numberOf(value)) }),
                .scroll_left => return script.scroll(.{ .node = node, .x = @floatCast(try script.numberOf(value)) }),
                else => {},
            }
        },
        else => {},
    }
    if (object == .node and dom.kindOf(object.node) == .element) return script.fail("{s}.{s} =", .{ dom.nodes.items[object.node].bytes, name });
    return script.fail("{t}.{s} =", .{ object, name });
}

fn setText(script: *Script, node: Index, text: []const u8) void {
    script.change();
    script.dom.nodes.items[node].bytes = text;
}

fn setAttribute(script: *Script, node: Index, name: []const u8, value: []const u8) Error!void {
    if (Script.isHandler(name) and Script.runsAlone(name, true)) return script.fail("sets {s}", .{name});
    script.change();
    try script.dom.setAttribute(node, name, value);
    if (std.mem.eql(u8, name, "src") and script.dom.isHtml(node, "img")) try script.startLoading(node);
}

/// The name of a CSS property that `value` gives, whose case counts only in a
/// custom one.
fn cssName(script: *Script, value: Value) Error![]const u8 {
    const name = try script.textOf(value);
    return if (std.mem.startsWith(u8, name, "--")) name else std.ascii.allocLowerString(script.arena, name);
}

fn makeOwn(script: *Script, node: Index, property: []const u8) Allocator.Error!Value {
    const own = try script.arena.create(Value.Own);
    own.* = .{ .node = node, .property = property };
    return .{ .own = own };
}

/// The text that gives `node` for `property` what it computes there without
/// one of its own, which is `revert-layer` (css-cascade-5 §revert-layer). Only
/// while the page is as it was when a script asked for the value.
fn ownText(script: *Script, own: *const Value.Own, node: Index, property: []const u8) Error![]const u8 {
    var declarations = std.mem.tokenizeScalar(u8, script.dom.attribute(node, "style") orelse "", ';');
    const has_other = while (declarations.next()) |declaration| {
        if (!std.mem.endsWith(u8, std.mem.trim(u8, declaration, whitespace), ": revert-layer")) break true;
    } else false;
    if (own.node != node or has_other or script.is_changed or !std.mem.eql(u8, own.property, property)) return script.fail("a text of a layout", .{});
    return "revert-layer";
}

fn setProperty(script: *Script, node: Index, property: []const u8, value: Value, is_important: bool) Error!void {
    const text = switch (value) {
        .null => "",
        .own => |own| try ownText(script, own, node, property),
        else => try script.textOf(value),
    };
    const before = script.dom.attribute(node, "style") orelse "";
    const after = inline_style.set(script.arena, before, property, text, is_important) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unread => return script.fail("style.{s} = {s}", .{ property, text }),
    };
    try setAttribute(script, node, "style", after);
}

pub fn removeClass(script: *Script, node: Index, name: []const u8) Error!void {
    try writeClasses(script, node, name, null);
}

/// Takes the class `without` out of `node`, puts `with` in its place or at
/// the end, and writes the rest as a token list does (DOM §concept-dtl-update).
fn writeClasses(script: *Script, node: Index, without: ?[]const u8, with: ?[]const u8) Error!void {
    const before = script.dom.attribute(node, "class") orelse "";
    var classes: std.ArrayList([]const u8) = .empty;
    var is_placed = with == null;
    var it = std.mem.tokenizeAny(u8, before, whitespace);
    while (it.next()) |class| {
        var kept = class;
        if (without) |name| if (std.mem.eql(u8, name, class)) {
            kept = with orelse continue;
            is_placed = true;
        };
        for (classes.items) |earlier| {
            if (std.mem.eql(u8, earlier, kept)) break;
        } else try classes.append(script.arena, kept);
    }
    if (!is_placed) {
        for (classes.items) |earlier| {
            if (std.mem.eql(u8, earlier, with.?)) break;
        } else try classes.append(script.arena, with.?);
    }
    if (classes.items.len == 0 and script.dom.attribute(node, "class") == null) return;
    try setAttribute(script, node, "class", try std.mem.join(script.arena, " ", classes.items));
}

/// Puts `node` into `parent` before `sibling`, or last for null.
fn insert(script: *Script, node: Index, parent: Index, sibling: ?Index) Error!void {
    if (holdsScript(&script.dom, node)) return script.fail("adds a script", .{});
    script.change();
    script.dom.insert(node, parent, sibling) catch return script.fail("a node put where it cannot be", .{});
}

/// Whether a script that no parser read is among `top` and what it holds,
/// which would run once it is in the page.
fn holdsScript(dom: *const Dom, top: Index) bool {
    var next: ?Index = top;
    while (next) |node| : (next = dom.after(node, top)) if (dom.isHtml(node, "script") and node >= dom.source_len) return true;
    return false;
}

/// The page's nodes that `source` stands for inside `context`, in a fragment
/// (HTML §13.4).
fn parseFragment(script: *Script, context: Index, source: []const u8) Error!Index {
    const dom = &script.dom;
    if (dom.is_xml) return script.fail("innerHTML in XML", .{});
    if (dom.nodes.items[context].namespace != .html) return script.fail("innerHTML of {s}", .{dom.nodes.items[context].bytes});
    const name = dom.nodes.items[context].bytes;
    for ([_][]const u8{ "script", "template", "select", "textarea", "title", "noscript", "html", "head", "frameset", "iframe" }) |refused| {
        if (std.mem.eql(u8, name, refused)) return script.fail("innerHTML of {s}", .{name});
    }
    const fragment = try dom.createFragment();
    if (std.mem.eql(u8, name, "style")) {
        if (source.len != 0) try dom.insertText(fragment, source);
        return fragment;
    }
    // The parser reads what it is given inside the same elements.
    const around = around: {
        const contexts = std.StaticStringMap([]const u8).initComptime(.{
            .{ "table", "<table>" },         .{ "tbody", "<table><tbody>" },       .{ "thead", "<table><thead>" }, .{ "tfoot", "<table><tfoot>" },
            .{ "tr", "<table><tbody><tr>" }, .{ "colgroup", "<table><colgroup>" },
        });
        break :around contexts.get(name) orelse "<div>";
    };
    const wrapped = try std.mem.concat(script.arena, u8, &.{ if (dom.is_quirks) "" else "<!DOCTYPE html>", "<html><head></head><body>", around, source });
    const document = try script.arena.create(Document);
    document.* = try html.parse(script.arena, wrapped);
    const body = document.find("body") orelse return script.fail("innerHTML", .{});
    var holder: Index = body + 1;
    for (1..std.mem.countScalar(u8, around, '<')) |_| holder += 1;
    // What closed an element around it stands outside the last of them.
    if (document.end(holder) != document.len()) return script.fail("innerHTML that closes what is around it", .{});
    var node = holder;
    while (node < document.len()) : (node += 1) {
        if (document.kind(node) != .element) continue;
        for (document.attributesOf(node)) |attribute| {
            const name_set = attribute.name.of(document.bytes);
            if (Script.isHandler(name_set) and Script.runsAlone(name_set, true)) return script.fail("innerHTML with {s}", .{name_set});
        }
        // One that `innerHTML` makes does not run, and shows nothing.
        if (document.isHtml(node, "script")) return script.fail("innerHTML with a script", .{});
    }
    try dom.adopt(fragment, document, holder);
    return fragment;
}

/// `value`, a node or a text, as a node.
fn nodeOf(script: *Script, value: Value) Error!Index {
    return switch (value) {
        .node => |node| node,
        else => script.dom.createText(try script.textOf(value)),
    };
}

/// What `arguments`, nodes and texts, are together: a fragment of them.
fn gather(script: *Script, arguments: []const Value) Error!Index {
    const fragment = try script.dom.createFragment();
    for (arguments) |argument| try insert(script, try nodeOf(script, argument), fragment, null);
    return fragment;
}

/// The nodes that match `selectors` inside `node`, or in the page for null.
fn select(script: *Script, node: ?Index, selectors: Value) Error![]const Index {
    if (selectors != .string) return script.fail("querySelector({t})", .{selectors});
    const selector = Selector.parse(script.arena, selectors.string) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unread => return script.fail("querySelector({s})", .{selectors.string}),
    };
    if (node) |top| if (!script.dom.isInPage(top)) return script.fail("querySelector outside the page", .{});
    const page = try script.current();
    var found: std.ArrayList(Index) = .empty;
    for (0..page.len()) |i| {
        const at: Index = @intCast(i);
        if (page.kind(at) != .element or !selector.matches(page, at)) continue;
        const own = page.origin(at).?;
        if (node) |top| if (own == top or !script.dom.isInside(own, top)) continue;
        if (isInTemplate(&script.dom, own)) continue;
        try found.append(script.arena, own);
    }
    return found.items;
}

fn isInTemplate(dom: *const Dom, node: Index) bool {
    var at = dom.parentOf(node);
    while (at) |up| : (at = dom.parentOf(up)) if (dom.isHtml(up, "template")) return true;
    return false;
}

fn first(nodes: []const Index) Value {
    return if (nodes.len == 0) .null else .{ .node = nodes[0] };
}

/// Calls member `name` of `object`, which is of the page.
pub fn call(script: *Script, object: Value, name: []const u8, arguments: []const Value) Error!Value {
    const member = by_name.get(name) orelse return unknownMember(script, object, name);
    const argument = Script.argumentAt(arguments, 0);
    switch (object) {
        .document => return callDocument(script, member, arguments),
        .fonts => if (member == .load) return .{ .promise = script.fonts_ready },
        .computed => |node| if (member == .get_property_value) {
            try script.endStage();
            return makeOwn(script, node, try cssName(script, argument));
        },
        .style => |node| switch (member) {
            .set_property => {
                const property = try cssName(script, argument);
                const priority = Script.argumentAt(arguments, 2);
                const is_important = priority == .string and std.ascii.eqlIgnoreCase(priority.string, "important");
                if (!is_important and !(priority == .undefined or (priority == .string and priority.string.len == 0))) return script.fail("setProperty with a priority", .{});
                try setProperty(script, node, property, Script.argumentAt(arguments, 1), is_important);
                return .undefined;
            },
            .remove_property => {
                try setProperty(script, node, try script.textOf(argument), .null, false);
                return .unknown;
            },
            else => {},
        },
        .classes => |node| return callClasses(script, node, member, arguments),
        .node => |node| if (try callNode(script, node, member, arguments)) |value| return value,
        else => {},
    }
    return unknownMember(script, object, name);
}

fn callDocument(script: *Script, member: Member, arguments: []const Value) Error!Value {
    const dom = &script.dom;
    const argument = Script.argumentAt(arguments, 0);
    switch (member) {
        .get_element_by_id => return valueOf(elementById(script, try script.textOf(argument))),
        .query_selector => return first(try select(script, null, argument)),
        .query_selector_all => return makeNodes(script, .{ .fixed = try select(script, null, argument) }),
        .get_elements_by_class_name => return makeNodes(script, .{ .class = .{ .top = dom.root orelse return script.fail("a page with no root", .{}), .name = try script.textOf(argument) } }),
        .get_elements_by_tag_name => return makeNodes(script, .{ .tag = .{ .top = dom.root orelse return script.fail("a page with no root", .{}), .name = try script.textOf(argument) } }),
        .create_element => {
            if (arguments.len != 1) return script.fail("createElement with options", .{});
            const name = try script.textOf(argument);
            return .{ .node = try dom.createElement(if (dom.is_xml) name else try std.ascii.allocLowerString(script.arena, name)) };
        },
        .create_text_node => return .{ .node = try dom.createText(try script.textOf(argument)) },
        .create_document_fragment => return .{ .node = try dom.createFragment() },
        .add_event_listener => return script.listen(arguments),
        else => return script.fail("document.{t}", .{member}),
    }
}

/// The picture that `new Image` makes (HTML §4.8.3).
pub fn makePicture(script: *Script, arguments: []const Value) Error!Value {
    const node = try script.dom.createElement("img");
    for ([_][]const u8{ "width", "height" }, 0..) |name, i| if (i < arguments.len) {
        try setAttribute(script, node, name, try script.textOf(arguments[i]));
    };
    return .{ .node = node };
}

fn callClasses(script: *Script, node: Index, member: Member, arguments: []const Value) Error!Value {
    const dom = &script.dom;
    switch (member) {
        .add, .remove => for (arguments) |argument| {
            const name = try script.textOf(argument);
            if (member == .add) try writeClasses(script, node, null, name) else try writeClasses(script, node, name, null);
        },
        .contains => return .{ .boolean = hasClass(dom, node, try script.textOf(Script.argumentAt(arguments, 0))) },
        .toggle => {
            const name = try script.textOf(Script.argumentAt(arguments, 0));
            const wanted = switch (Script.argumentAt(arguments, 1)) {
                .undefined => !hasClass(dom, node, name),
                .boolean => |boolean| boolean,
                else => |other| return script.fail("toggle with {t}", .{other}),
            };
            if (wanted) try writeClasses(script, node, null, name) else try writeClasses(script, node, name, null);
            return .{ .boolean = wanted };
        },
        .replace => {
            const from = try script.textOf(Script.argumentAt(arguments, 0));
            const is_there = hasClass(dom, node, from);
            if (is_there) try writeClasses(script, node, from, try script.textOf(Script.argumentAt(arguments, 1)));
            return .{ .boolean = is_there };
        },
        else => return script.fail("classList.{t}", .{member}),
    }
    return .undefined;
}

/// Calls `member` of `node`, or returns null where a node has none.
fn callNode(script: *Script, node: Index, member: Member, arguments: []const Value) Error!?Value {
    const dom = &script.dom;
    const argument = Script.argumentAt(arguments, 0);
    const is_element = dom.kindOf(node) == .element;
    switch (member) {
        .append_child => {
            if (argument != .node) return script.fail("appendChild({t})", .{argument});
            try insert(script, argument.node, node, null);
            return argument;
        },
        .insert_before => {
            if (argument != .node) return script.fail("insertBefore({t})", .{argument});
            const sibling: ?Index = switch (Script.argumentAt(arguments, 1)) {
                .node => |sibling| sibling,
                .null, .undefined => null,
                else => |other| return script.fail("insertBefore a {t}", .{other}),
            };
            try insert(script, argument.node, node, sibling);
            return argument;
        },
        .remove_child => {
            if (argument != .node or dom.parentOf(argument.node) != node) return script.fail("removeChild of no child", .{});
            script.change();
            dom.remove(argument.node);
            return argument;
        },
        .replace_child => {
            const old = Script.argumentAt(arguments, 1);
            if (argument != .node or old != .node or dom.parentOf(old.node) != node or argument.node == old.node) return script.fail("replaceChild of no child", .{});
            try insert(script, argument.node, node, old.node);
            dom.remove(old.node);
            return old;
        },
        .append, .prepend, .replace_children => {
            const given = try gather(script, arguments);
            if (member == .replace_children) dom.empty(node);
            try insert(script, given, node, if (member == .prepend) dom.firstChild(node) else null);
            return .undefined;
        },
        .before, .after, .replace_with => {
            const parent = dom.parentOf(node) orelse return .undefined;
            for (arguments) |given| if (given == .node and given.node == node) return script.fail("a node beside itself", .{});
            const given = try gather(script, arguments);
            try insert(script, given, parent, if (member == .after) dom.next(node) else node);
            if (member == .replace_with) dom.remove(node);
            return .undefined;
        },
        .remove => {
            script.change();
            dom.remove(node);
            return .undefined;
        },
        .clone_node => return .{ .node = try dom.clone(node, argument == .boolean and argument.boolean) },
        .contains => return if (argument == .node) .{ .boolean = dom.isInside(argument.node, node) } else script.fail("contains({t})", .{argument}),
        .has_child_nodes => return .{ .boolean = dom.firstChild(node) != null },
        .append_data, .delete_data, .insert_data, .replace_data => if (dom.kindOf(node) == .text) {
            const text = dom.nodes.items[node].bytes;
            const expected: usize = switch (member) {
                .append_data => 1,
                .replace_data => 3,
                else => 2,
            };
            if (arguments.len != expected) return script.fail("{s} with {d} arguments", .{ @tagName(member), arguments.len });
            const start = if (member == .append_data) text.len else try placeIn(script, text, argument);
            const len = if (member == .delete_data or member == .replace_data) try placeIn(script, text[start..], arguments[1]) else 0;
            const given = if (member == .delete_data) "" else try script.textOf(arguments[arguments.len - 1]);
            setText(script, node, try std.mem.concat(script.arena, u8, &.{ text[0..start], given, text[start + len ..] }));
            return .undefined;
        },
        else => {},
    }
    if (!is_element) return null;
    switch (member) {
        .insert_adjacent_element, .insert_adjacent_html, .insert_adjacent_text => {
            const where = try script.textOf(argument);
            const given = Script.argumentAt(arguments, 1);
            const Place = enum { beforebegin, afterbegin, beforeend, afterend };
            const place = for (std.enums.values(Place)) |place| {
                if (std.ascii.eqlIgnoreCase(@tagName(place), where)) break place;
            } else return script.fail("insertAdjacent {s}", .{where});
            const is_inside = place == .afterbegin or place == .beforeend;
            const parent = if (is_inside) node else dom.parentOf(node) orelse return script.fail("insertAdjacent beside the root", .{});
            const made = switch (member) {
                .insert_adjacent_element => if (given == .node and given.node != node) given.node else return script.fail("insertAdjacentElement({t})", .{given}),
                .insert_adjacent_html => try parseFragment(script, parent, try script.textOf(given)),
                else => try dom.createText(try script.textOf(given)),
            };
            try insert(script, made, parent, switch (place) {
                .beforebegin => node,
                .afterbegin => dom.firstChild(node),
                .beforeend => null,
                .afterend => dom.next(node),
            });
            return if (member == .insert_adjacent_element) given else .undefined;
        },
        .set_attribute => {
            const name = try script.textOf(argument);
            try setAttribute(script, node, try attributeName(script, node, name), try script.textOf(Script.argumentAt(arguments, 1)));
            return .undefined;
        },
        .remove_attribute => {
            script.change();
            dom.removeAttribute(node, try attributeName(script, node, try script.textOf(argument)));
            return .undefined;
        },
        .toggle_attribute => {
            const name = try attributeName(script, node, try script.textOf(argument));
            const wanted = switch (Script.argumentAt(arguments, 1)) {
                .undefined => dom.attribute(node, name) == null,
                .boolean => |boolean| boolean,
                else => |other| return script.fail("toggleAttribute with {t}", .{other}),
            };
            if (wanted and dom.attribute(node, name) == null) try setAttribute(script, node, name, "");
            if (!wanted) {
                script.change();
                dom.removeAttribute(node, name);
            }
            return .{ .boolean = wanted };
        },
        .get_attribute => {
            const value = dom.attribute(node, try attributeName(script, node, try script.textOf(argument))) orelse return .null;
            return .{ .string = value };
        },
        .has_attribute => return .{ .boolean = dom.attribute(node, try attributeName(script, node, try script.textOf(argument))) != null },
        .query_selector => return first(try select(script, node, argument)),
        .query_selector_all => return try makeNodes(script, .{ .fixed = try select(script, node, argument) }),
        .get_elements_by_class_name => return try makeNodes(script, .{ .class = .{ .top = node, .name = try script.textOf(argument) } }),
        .get_elements_by_tag_name => return try makeNodes(script, .{ .tag = .{ .top = node, .name = try script.textOf(argument) } }),
        .matches, .closest => {
            const matching = try select(script, null, argument);
            var at: ?Index = node;
            while (at) |up| : (at = if (member == .closest) dom.parentOf(up) else null) {
                if (std.mem.findScalar(Index, matching, up) == null) continue;
                return if (member == .closest) .{ .node = up } else .{ .boolean = true };
            }
            return if (member == .closest) .null else .{ .boolean = false };
        },
        .get_bounding_client_rect, .get_client_rects => {
            try script.endStage();
            return .unknown;
        },
        .scroll, .scroll_to, .scroll_by => {
            try scroll(script, node, arguments, member == .scroll_by);
            return .undefined;
        },
        .scroll_into_view => {
            try scrollIntoView(script, node, argument);
            return .undefined;
        },
        .blur => {
            if (dom.attribute(node, Dom.states.focus) != null) try moveFocus(script, null);
            return .undefined;
        },
        .focus => {
            if (arguments.len != 0) return script.fail("focus with options", .{});
            try focus(script, node);
            return .undefined;
        },
        .show_popover, .hide_popover, .toggle_popover => {
            const is_open = dom.attribute(node, Dom.states.popover) != null;
            if (member == .show_popover and is_open) return script.fail("showPopover of an open one", .{});
            if (member == .hide_popover or is_open) hidePopover(script, node) else try showPopover(script, node);
            return if (member == .toggle_popover) .{ .boolean = !is_open } else .undefined;
        },
        .show_modal => if (dom.isHtml(node, "dialog")) {
            try showModal(script, node);
            return .undefined;
        },
        .close => if (dom.isHtml(node, "dialog")) {
            try closeDialog(script, node);
            return .undefined;
        },
        .add_event_listener => if (dom.root == node and argument == .string and std.mem.eql(u8, argument.string, "TestRendered")) return try script.listen(arguments),
        else => {},
    }
    return null;
}

/// The byte of `text` that `value`, a count of code units, comes to, or its
/// end where it has fewer.
fn placeIn(script: *Script, text: []const u8, value: Value) Error!usize {
    const count = try script.numberOf(value);
    // A code unit of UTF-16 is a byte of an ASCII text alone.
    for (text) |c| if (!std.ascii.isAscii(c)) return script.fail("a place in a text", .{});
    if (!(count >= 0) or @floor(count) != count) return script.fail("a place in a text", .{});
    return @intFromFloat(@min(count, @as(f64, @floatFromInt(text.len))));
}

/// The name of an attribute of `node` that a script calls `name`: in HTML
/// its case does not count (DOM §dom-element-setattribute).
fn attributeName(script: *Script, node: Index, name: []const u8) Allocator.Error![]const u8 {
    if (script.dom.is_xml or script.dom.nodes.items[node].namespace != .html) return name;
    return std.ascii.allocLowerString(script.arena, name);
}

/// Whether the page has a handler that a move of the focus runs.
fn hearsFocus(dom: *const Dom) bool {
    for (dom.nodes.items) |*node| for (node.attributes.items) |attribute| {
        for ([_][]const u8{ "onfocus", "onblur", "onfocusin", "onfocusout" }) |name| if (std.ascii.eqlIgnoreCase(attribute.name, name)) return true;
    };
    return false;
}

/// Gives `node` the focus where it takes it, as `focus()` does (HTML §6.6.4),
/// from the element that has it once the page is laid out as it is now.
fn focus(script: *Script, node: Index) Error!void {
    const dom = &script.dom;
    if (dom.attribute(node, "contenteditable") != null) return script.fail("focus of an editor", .{});
    const is_link = (dom.isHtml(node, "a") or dom.isHtml(node, "area")) and dom.attribute(node, "href") != null;
    const has_place = if (dom.attribute(node, "tabindex")) |index| isInteger(index) else false;
    // The first summary of a details takes it too.
    if (!has_place and dom.isHtml(node, "summary")) return script.fail("focus of a summary", .{});
    if (!(is_link or has_place) or !dom.isInPage(node)) return;
    // What is outside a modal dialog is inert (HTML §6.3.1).
    if (innermostDialog(script)) |dialog| if (!dom.isInside(node, dialog)) return;
    if (dom.attribute(node, Dom.states.focus) != null) return;
    try script.endStage();
    try moveFocus(script, node);
    try script.endStage();
}

/// The modal dialog that opened last of those still open, or null.
fn innermostDialog(script: *const Script) ?Index {
    var i = script.dialogs.items.len;
    while (i != 0) {
        i -= 1;
        const node = script.dialogs.items[i].node;
        if (script.dom.attribute(node, Dom.states.modal) != null) return node;
    }
    return null;
}

/// Whether `text` is an integer as HTML reads one, with anything after it.
fn isInteger(text: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, text, whitespace);
    const digits = if (trimmed.len != 0 and (trimmed[0] == '-' or trimmed[0] == '+')) trimmed[1..] else trimmed;
    return digits.len != 0 and std.ascii.isDigit(digits[0]);
}

/// Takes the focus from the element that has it and gives it to `to`.
fn moveFocus(script: *Script, to: ?Index) Error!void {
    const dom = &script.dom;
    if (hearsFocus(dom)) return script.fail("moves the focus past a handler", .{});
    if (dom.holderOf(Dom.states.focus)) |from| dom.removeAttribute(from, Dom.states.focus);
    if (to) |node| try dom.setAttribute(node, Dom.states.focus, "");
    script.change();
}

/// The number of an element that comes into the top layer now.
fn nextTop(script: *Script) Allocator.Error![]const u8 {
    script.top_count += 1;
    return script.arena.print("{d}", .{script.top_count});
}

/// Shows the popover `node` over the page, and hides each other one that closes
/// for it (HTML §6.12.1).
fn showPopover(script: *Script, node: Index) Error!void {
    const dom = &script.dom;
    const kind = dom.attribute(node, "popover") orelse return script.fail("showPopover of no popover", .{});
    if (!dom.isInPage(node) or dom.attribute(node, Dom.states.modal) != null) return script.fail("showPopover where none can show", .{});
    if (std.ascii.eqlIgnoreCase(kind, "hint")) return script.fail("popover=hint", .{});
    if (holdsAttribute(dom, node, "autofocus")) return script.fail("a popover that takes the focus", .{});
    if (isAuto(dom, node)) hideAround(script, node);
    try dom.setAttribute(node, Dom.states.popover, try nextTop(script));
    script.change();
}

fn isAuto(dom: *const Dom, node: Index) bool {
    const kind = dom.attribute(node, "popover") orelse return false;
    return kind.len == 0 or std.ascii.eqlIgnoreCase(kind, "auto");
}

fn holdsAttribute(dom: *const Dom, top: Index, name: []const u8) bool {
    var at: ?Index = top;
    while (at) |node| : (at = dom.after(node, top)) if (dom.attribute(node, name) != null) return true;
    return false;
}

/// Hides the popovers that are open, but for the manual ones and those that
/// `node` is inside of.
fn hideAround(script: *Script, node: Index) void {
    const dom = &script.dom;
    for (0..dom.nodes.items.len) |i| {
        const other: Index = @intCast(i);
        if (dom.attribute(other, Dom.states.popover) != null and isAuto(dom, other) and !dom.isInside(node, other)) hidePopover(script, other);
    }
}

fn hidePopover(script: *Script, node: Index) void {
    script.dom.removeAttribute(node, Dom.states.popover);
    script.change();
}

/// Opens the dialog `node` as `showModal()` does (HTML §4.11.4). zui gives the
/// focus to what takes it then.
fn showModal(script: *Script, node: Index) Error!void {
    const dom = &script.dom;
    if (dom.attribute(node, "open") != null or dom.attribute(node, Dom.states.popover) != null or !dom.isInPage(node)) return script.fail("showModal where none can open", .{});
    if (holdsAttribute(dom, node, "autofocus")) return script.fail("a dialog that names its focus", .{});
    hideAround(script, node);
    try script.dialogs.append(script.arena, .{ .node = node, .focus_before = dom.holderOf(Dom.states.focus) });
    try moveFocus(script, null);
    try dom.setAttribute(node, "open", "");
    try dom.setAttribute(node, Dom.states.modal, try nextTop(script));
}

/// Closes the dialog `node`, and gives the focus back.
fn closeDialog(script: *Script, node: Index) Error!void {
    const dom = &script.dom;
    if (dom.attribute(node, "open") == null) return;
    dom.removeAttribute(node, "open");
    script.change();
    if (dom.attribute(node, Dom.states.modal) == null) return;
    dom.removeAttribute(node, Dom.states.modal);
    for (script.dialogs.items, 0..) |dialog, i| if (dialog.node == node) {
        _ = script.dialogs.orderedRemove(i);
        if (dialog.focus_before) |before| if (dom.isInPage(before)) try moveFocus(script, before);
        return;
    };
}

/// Scrolls each box around `node` that scrolls until it shows, as `argument`
/// says (CSSOM View §dom-element-scrollintoview).
fn scrollIntoView(script: *Script, node: Index, argument: Value) Error!void {
    var into: Script.IntoView = .{};
    switch (argument) {
        .undefined => {},
        .boolean => |is_top| if (!is_top) {
            into.block = .end;
        },
        .object => |object| for (object.keys(), object.values()) |name, value| {
            if (value != .string) return script.fail("scrollIntoView with {s}", .{name});
            if (std.mem.eql(u8, name, "behavior")) {
                if (!isAtOnce(value.string)) return script.fail("scrollIntoView with {s}", .{value.string});
                continue;
            }
            const place = std.meta.stringToEnum(Script.IntoView.Place, value.string) orelse return script.fail("scrollIntoView to {s}", .{value.string});
            if (std.mem.eql(u8, name, "block")) into.block = place else if (std.mem.eql(u8, name, "inline")) into.@"inline" = place else return script.fail("scrollIntoView with {s}", .{name});
        },
        else => return script.fail("scrollIntoView({t})", .{argument}),
    }
    try script.scroll(.{ .node = node, .into_view = into });
}

/// Whether a scroll of `behavior` moves at once, as `auto` does where no sheet
/// asks for more.
fn isAtOnce(behavior: []const u8) bool {
    return std.mem.eql(u8, behavior, "instant") or std.mem.eql(u8, behavior, "auto");
}

/// Scrolls `node` as `scrollTo` and `scrollBy` do, by two numbers or by an
/// object of them (CSSOM View §dom-element-scroll).
pub fn scroll(script: *Script, node: Index, arguments: []const Value, is_relative: bool) Error!void {
    var wanted: Script.Scroll = .{ .node = node, .is_relative = is_relative };
    if (arguments.len == 2) {
        wanted.x = @floatCast(try script.numberOf(arguments[0]));
        wanted.y = @floatCast(try script.numberOf(arguments[1]));
    } else if (arguments.len == 1 and arguments[0] == .object) {
        for (arguments[0].object.keys(), arguments[0].object.values()) |name, value| {
            if (std.mem.eql(u8, name, "left")) {
                wanted.x = @floatCast(try script.numberOf(value));
            } else if (std.mem.eql(u8, name, "top")) {
                wanted.y = @floatCast(try script.numberOf(value));
            } else if (!std.mem.eql(u8, name, "behavior") or value != .string or !isAtOnce(value.string)) return script.fail("scrollTo with {s}", .{name});
        }
    } else return script.fail("scrollTo with {d} arguments", .{arguments.len});
    try script.scroll(wanted);
}
