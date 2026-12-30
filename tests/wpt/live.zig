//! Changes that the runner makes by itself to a page with no script, to ask
//! whether zui does over all that a change reaches: it takes a class, an id or
//! a style off an element, hides, removes or copies one, gives one other
//! styles, writes a text twice, or changes the size of the window, and then
//! puts it back. After each step the window must show what a new window of the
//! same page shows. It also moves the pointer onto an element whose rule asks
//! for it, presses there where the rule asks for that, and takes it off again,
//! where the new window has what the rule gives from the start.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Document = @import("Document.zig");
const Dom = @import("Dom.zig");
const fuzzy = @import("fuzzy.zig");
const Picture = @import("compare").Picture;

/// One change, which has an undoing.
pub const Change = struct {
    kind: Kind,
    /// The element or the text it changes, which the size of the window leaves
    /// at 0.
    node: Document.Index = 0,
    /// Which of `restyles` a `restyle` gives the element.
    restyle: u8 = 0,

    pub const Kind = enum { class, id, style, hide, remove, copy, restyle, text, resize };

    /// Its name and the element with its id and classes, as a selector names
    /// them.
    pub fn describe(change: Change, document: *const Document, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{t}", .{change.kind});
        if (change.kind == .resize) return;
        const element = if (change.kind == .text) document.parent(change.node).? else change.node;
        try w.writeAll(" of ");
        try nameElement(document, element, w);
        if (change.kind == .restyle) try w.print(" with {s}", .{restyles[change.restyle]});
    }
};

/// Writes the element `node` with its id and classes, as a selector names them.
fn nameElement(document: *const Document, node: Document.Index, w: *Io.Writer) Io.Writer.Error!void {
    try w.writeAll(document.name(node));
    if (document.attribute(node, "id")) |id| try w.print("#{s}", .{id});
    var names = std.mem.tokenizeAny(u8, document.attribute(node, "class") orelse return, " \t\r\n");
    while (names.next()) |name| try w.print(".{s}", .{name});
}

/// What a `restyle` gives an element beside its own styles. The first ones reach
/// what is inside it, and the others change how it is laid out or painted.
const restyles = [_][]const u8{
    "color: teal",
    "font-size: 150%",
    "line-height: 2",
    "direction: rtl",
    "text-align: right",
    "visibility: hidden",
    "white-space: pre",
    "writing-mode: vertical-rl",
    "list-style: square inside",
    "border-collapse: collapse",
    "background-color: aqua",
    "border: 3px solid teal",
    "border-radius: 9px",
    "box-shadow: 2px 2px 3px teal",
    "outline: 2px solid teal",
    "opacity: 0.5",
    "filter: blur(1px)",
    "transform: translate(9px, 5px)",
    "clip-path: inset(3px)",
    "z-index: -1",
    "position: relative",
    "position: absolute",
    "float: right",
    "overflow: hidden",
    "overflow: scroll",
    "margin: -5px",
    "padding: 3px",
    "width: 60px",
    "height: 30px",
    "width: 50%",
    "height: 50%",
    "display: block",
    "display: flex",
    "display: grid",
    "display: table",
    "display: contents",
    "display: inline-block",
    "columns: 2",
    "zoom: 1.5",
    "contain: strict",
    "border-width: 5px; padding: 0",
    "border-image: linear-gradient(teal, red) 5",
    "background-image: linear-gradient(teal, red)",
    "background-clip: content-box",
    "mask-image: linear-gradient(red, transparent)",
    "mix-blend-mode: multiply",
    "isolation: isolate",
    "backdrop-filter: invert(1)",
    "will-change: transform",
    "perspective: 90px",
    "rotate: 10deg",
    "position: fixed",
    "position: sticky; top: 9px",
    "inset: 5px",
    "float: left",
    "clear: both",
    "display: none",
    "display: inline",
    "display: list-item",
    "display: inline-flex",
    "display: table-cell",
    "display: flow-root",
    "box-sizing: border-box",
    "max-width: 40px",
    "min-height: 40px",
    "aspect-ratio: 1",
    "overflow: clip",
    "text-overflow: ellipsis",
    "overflow-wrap: anywhere",
    "font-weight: bold",
    // Twice, since browsers and the runner size text in `monospace` alone anew.
    "font-family: monospace, monospace",
    "letter-spacing: 3px",
    "word-spacing: 9px",
    "text-indent: 20px",
    "text-transform: uppercase",
    "text-decoration: underline teal",
    "text-shadow: 2px 2px teal",
    "vertical-align: top",
    "vertical-align: 5px",
    "unicode-bidi: bidi-override",
    "quotes: none",
    "counter-increment: list-item 3",
    "align-self: end",
    "align-items: center",
    "justify-content: end",
    "justify-self: center",
    "flex-direction: column",
    "flex-wrap: wrap",
    "flex-grow: 1",
    "order: -1",
    "gap: 7px",
    "grid-template-columns: 30px 30px",
    "grid-column: 2",
    "border-spacing: 7px",
    "caption-side: bottom",
    "table-layout: fixed",
    "break-inside: avoid",
    "column-rule: 3px solid teal",
    "column-span: all",
    "shape-outside: circle()",
    "container-type: size",
    "content-visibility: hidden",
    "object-fit: none",
    "scrollbar-width: none",
};

/// A rule that restyles elements while the pointer is over `node`, or presses
/// it.
pub const Hover = struct {
    node: Document.Index,
    relation: Relation,
    /// Which of `restyles` the rule gives.
    restyle: u8,
    state: State = .hover,
    /// Whether a transition takes the elements there and back, for
    /// `transition_ms`.
    is_moving: bool = false,

    /// The pseudo-class that the rule asks for.
    pub const State = enum { hover, active };

    /// Which elements the rule styles, from `node`.
    pub const Relation = enum { itself, inside, child, after, around };

    /// Whether the rule makes a block of an inline box that it styles: it floats
    /// it, or gives it another writing mode than the line has
    /// (css-writing-modes-4 §3.2).
    pub fn blockifies(hover: Hover) bool {
        const css = restyles[hover.restyle];
        return std.mem.startsWith(u8, css, "float") or std.mem.startsWith(u8, css, "writing-mode");
    }

    /// Writes the rules of `hovers` that hold as `is_held` says, each by its
    /// element with its id and classes.
    pub fn describeAll(hovers: []const Hover, is_held: []const bool, document: *const Document, w: *Io.Writer) Io.Writer.Error!void {
        try w.writeAll("pointer over");
        for (hovers, is_held) |hover, is_one| if (is_one) {
            try w.writeByte(' ');
            try nameElement(document, hover.node, w);
            try w.print("{s} ({t}, {s}{s})", .{ if (hover.state == .active) ":active" else "", hover.relation, restyles[hover.restyle], if (hover.is_moving) " over time" else "" });
        };
    }

    /// The selector of the rule for the element marked with `number`, where
    /// `state` stands for the pointer over it.
    fn select(hover: Hover, number: usize, state: []const u8, w: *Io.Writer) Io.Writer.Error!void {
        const before, const after = switch (hover.relation) {
            .itself => .{ "", "" },
            .inside => .{ "", " *" },
            .child => .{ "", " > *" },
            .after => .{ "", " + *" },
            .around => .{ ":has(> ", ")" },
        };
        try w.print("{s}[{s}=\"{d}\"]{s}{s}", .{ before, mark, number, state, after });
    }
};

/// Where an element that a rule of `withHovers` is for stands in a window.
pub const Marked = struct {
    view: u32,
    node: u32,
    key: zui.Tape.Key,
};

/// The elements that the rules of a page are for in the views that show it.
pub const Marks = struct {
    /// By rule, its element. Null for one that no view declares, and for one
    /// that the pointer is not over as a whole: an inline box in parts around a
    /// block, or an element whose id gives another the same key.
    whole: []const ?Marked,
    /// The parts of those that the pointer is not over as a whole.
    parts: []const zui.Tape.Key,
};

/// The elements that the first `count` rules are for in the views of `core`,
/// in `arena`.
pub fn marksIn(arena: Allocator, core: anytype, count: usize) Allocator.Error!Marks {
    const marked = try arena.alloc(?Marked, count);
    @memset(marked, null);
    const parts = try arena.alloc(usize, count);
    @memset(parts, 0);
    var keys: std.ArrayList(zui.Tape.Key) = .empty;
    for (core.views.items(.tape), 0..) |*tape, view| for (tape.selectables.items) |selectable| {
        const number = tape.declaredBy(selectable.node).attribute(.named(mark)) orelse continue;
        const at = std.fmt.parseInt(usize, number, 10) catch continue;
        if (at >= count) continue;
        marked[at] = .{ .view = @intCast(view), .node = selectable.node, .key = tape.nodes.items(.key)[selectable.node] };
        parts[at] += 1;
    };
    for (marked, parts) |*one, count_of_parts| if (one.*) |of| {
        var holders: usize = 0;
        for (core.views.items(.tape)) |*tape| holders += std.mem.countScalar(zui.Tape.Key, tape.nodes.items(.key), of.key);
        if (count_of_parts != 1 or holders != 1) one.* = null;
    };
    for (core.views.items(.tape)) |*tape| for (tape.selectables.items) |selectable| {
        const number = tape.declaredBy(selectable.node).attribute(.named(mark)) orelse continue;
        const at = std.fmt.parseInt(usize, number, 10) catch continue;
        if (at < count and marked[at] == null) try keys.append(arena, tape.nodes.items(.key)[selectable.node]);
    };
    return .{ .whole = marked, .parts = keys.items };
}

/// The attribute that numbers the elements whose rules ask for the pointer,
/// and the one that has a rule hold without it.
const mark = "zui-mark";
const held = "zui-held";

/// How many milliseconds a transition of `Hover.is_moving` takes.
pub const transition_ms = 100;

/// The attribute of an element whose rule asks for a press, which its box then
/// has to take.
pub const pressed = "zui-pressed";

/// At most `limit` rules for elements of `document`, one for each, in `arena`,
/// as `seed` picks them.
pub fn hoversOf(arena: Allocator, document: *const Document, seed: u64, limit: usize) Allocator.Error![]const Hover {
    var hovers: std.ArrayList(Hover) = .empty;
    const body = document.find("body") orelse return &.{};
    var random: std.Random.DefaultPrng = .init(seed);
    const r = random.random();
    for (body + 1..document.end(body)) |i| {
        const node: Document.Index = @intCast(i);
        if (document.kind(node) != .element or isUnseen(document.name(node))) continue;
        const hover: Hover = .{ .node = node, .relation = r.enumValue(Hover.Relation), .restyle = r.uintLessThan(u8, restyles.len), .state = r.enumValue(Hover.State), .is_moving = r.boolean() };
        if (hover.relation == .around and document.parent(node) == body and isOfRoot(restyles[hover.restyle])) continue;
        try hovers.append(arena, hover);
    }
    r.shuffle(Hover, hovers.items);
    return hovers.items[0..@min(limit, hovers.items.len)];
}

/// Whether the root of a page takes `css` from its body: a background
/// (css-backgrounds-3 §body-background), the principal writing mode
/// (css-writing-modes-4 §8) or the overflow of the viewport (css-overflow-3
/// §overflow-propagation). A program has no word for that, so only the
/// declaration of a page moves it.
fn isOfRoot(css: []const u8) bool {
    for ([_][]const u8{ "background", "writing-mode:", "direction:", "overflow:" }) |name| {
        if (std.mem.startsWith(u8, css, name)) return true;
    }
    return false;
}

/// `document` with the rules of `hovers`, which the caller frees with `gpa`,
/// its elements numbered as before. A rule for which `is_held` is true holds
/// without the pointer too.
pub fn withHovers(arena: Allocator, gpa: Allocator, document: *const Document, hovers: []const Hover, is_held: []const bool) Allocator.Error!Document {
    var dom: Dom = try .init(arena, document);
    var rules: Io.Writer.Allocating = .init(arena);
    for (hovers, 0..) |hover, number| {
        try dom.setAttribute(hover.node, mark, try arena.print("{d}", .{number}));
        if (is_held[number]) try dom.setAttribute(hover.node, held, "");
        if (hover.state == .active) try dom.setAttribute(hover.node, pressed, "");
        if (hover.is_moving) {
            hover.select(number, "", &rules.writer) catch return error.OutOfMemory;
            rules.writer.print(" {{ transition: all {d}ms linear }}\n", .{transition_ms}) catch return error.OutOfMemory;
        }
        for ([_][]const u8{ switch (hover.state) {
            .hover => ":hover",
            .active => ":active",
        }, "[" ++ held ++ "]" }) |state| {
            hover.select(number, state, &rules.writer) catch return error.OutOfMemory;
            rules.writer.print(" {{ {s} !important }}\n", .{restyles[hover.restyle]}) catch return error.OutOfMemory;
        }
    }
    const sheet = try dom.createElement("style");
    try dom.insertText(sheet, rules.written());
    // Past the body it renumbers no element, and what holds a body can hold a
    // sheet too.
    dom.insert(sheet, dom.parentOf(document.find("body").?).?, null) catch unreachable;
    return finish(&dom, gpa);
}

/// What a change left on the screen that a new window of the page does not
/// show.
pub const Fault = struct {
    /// The change, as `describe` writes it.
    what: []const u8,
    /// Whether the page was cut into views, as `cuts.zig` cuts it.
    is_cut: bool,
    /// Whether the change was undone.
    is_undone: bool,
    /// Whether a transition was half way, where the window drew what moved and
    /// `renewed` is the same window drawn whole.
    is_underway: bool = false,
    difference: fuzzy.Difference,
    /// The window that took the change and a new one, where they were asked
    /// for.
    shown: ?Picture = null,
    renewed: ?Picture = null,

    pub fn format(fault: Fault, w: *Io.Writer) Io.Writer.Error!void {
        const place = if (fault.is_cut) "in views, " else "";
        try w.print("{s}{s} {s}{s}: {f}", .{ place, fault.what, if (fault.is_undone) "undone" else "made", if (fault.is_underway) " half way" else "", fault.difference });
    }
};

/// At most `limit` of the changes that `document` allows, in `arena`, the size
/// of the window first. `seed` picks the others, by turns from each kind.
pub fn changesOf(arena: Allocator, document: *const Document, seed: u64, limit: usize) Allocator.Error![]const Change {
    var changes: std.ArrayList(Change) = .empty;
    try changes.append(arena, .{ .kind = .resize });
    const body = document.find("body") orelse return changes.items[0..@min(limit, 1)];
    var random: std.Random.DefaultPrng = .init(seed);
    const r = random.random();
    var by_kind: std.EnumArray(Change.Kind, std.ArrayList(Change)) = .initFill(.empty);
    for (body + 1..document.end(body)) |i| {
        const node: Document.Index = @intCast(i);
        if (document.kind(node) == .text) {
            const is_seen = !isUnseen(document.name(document.parent(node).?)) and std.mem.trim(u8, document.text(node), &std.ascii.whitespace).len != 0;
            if (is_seen) try by_kind.getPtr(.text).append(arena, .{ .kind = .text, .node = node });
            continue;
        }
        if (isUnseen(document.name(node))) continue;
        try by_kind.getPtr(.hide).append(arena, .{ .kind = .hide, .node = node });
        try by_kind.getPtr(.restyle).append(arena, .{ .kind = .restyle, .node = node, .restyle = r.uintLessThan(u8, restyles.len) });
        inline for (.{ Change.Kind.class, .id, .style }) |kind| {
            if (document.attribute(node, @tagName(kind)) != null) try by_kind.getPtr(kind).append(arena, .{ .kind = kind, .node = node });
        }
        // The stages of a page share its sheet, so a sheet inside stays.
        if (holdsUnseen(document, node)) continue;
        for ([_]Change.Kind{ .remove, .copy }) |kind| try by_kind.getPtr(kind).append(arena, .{ .kind = kind, .node = node });
    }
    var kinds = std.enums.values(Change.Kind)[0..].*;
    r.shuffle(Change.Kind, &kinds);
    for (kinds) |kind| r.shuffle(Change, by_kind.getPtr(kind).items);
    while (changes.items.len < limit) {
        const before = changes.items.len;
        for (kinds) |kind| if (by_kind.getPtr(kind).pop()) |change| try changes.append(arena, change);
        if (changes.items.len == before) break;
    }
    return changes.items[0..@min(limit, changes.items.len)];
}

/// Whether an element inside `node` makes no box in any page.
fn holdsUnseen(document: *const Document, node: Document.Index) bool {
    for (node + 1..document.end(node)) |i| {
        const inside: Document.Index = @intCast(i);
        if (document.kind(inside) == .element and isUnseen(document.name(inside))) return true;
    }
    return false;
}

/// Whether an element of the tag `name` makes no box in any page.
fn isUnseen(name: []const u8) bool {
    for ([_][]const u8{ "script", "style", "link", "meta", "template", "title" }) |unseen| {
        if (std.mem.eql(u8, name, unseen)) return true;
    }
    return false;
}

/// `document` after `change`, which the caller frees with `gpa`. A change of
/// the window's size leaves it as it was.
pub fn changed(arena: Allocator, gpa: Allocator, document: *const Document, change: Change) Allocator.Error!Document {
    var dom: Dom = try .init(arena, document);
    switch (change.kind) {
        .class, .id, .style => dom.removeAttribute(change.node, @tagName(change.kind)),
        .hide, .restyle => {
            const own = dom.attribute(change.node, "style") orelse "";
            const added = if (change.kind == .hide) "display: none" else restyles[change.restyle];
            try dom.setAttribute(change.node, "style", try arena.print("{s}; {s} !important", .{ own, added }));
        },
        .remove => dom.remove(change.node),
        // An element of the body has a parent, which can hold another of it.
        .copy => dom.insert(try dom.clone(change.node, true), dom.parentOf(change.node).?, change.node) catch unreachable,
        .text => {
            const own = document.text(change.node);
            const twice = try dom.createText(try arena.print("{s} {s}", .{ own, own }));
            dom.insert(twice, dom.parentOf(change.node).?, change.node) catch unreachable;
            dom.remove(change.node);
        },
        .resize => {},
    }
    return finish(&dom, gpa);
}

/// The page of `dom`, which the caller frees with `gpa`.
fn finish(dom: *const Dom, gpa: Allocator) Allocator.Error!Document {
    return dom.document(gpa, dom.root.?) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // The root of a document is an element.
        error.NoElement => unreachable,
    };
}

const testing = std.testing;
const html = @import("html.zig");

test "each change is made to one thing, and the page after it is a page" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const page = try html.parse(arena, "<!DOCTYPE html><style>b{}</style><body><p class='a c' id=x style='color: red'>t</p>");
    const changes = try changesOf(arena, &page, 1, 99);
    try testing.expectEqual(std.enums.values(Change.Kind).len, changes.len);
    try testing.expectEqual(Change.Kind.resize, changes[0].kind);
    try testing.expectEqual(2, (try changesOf(arena, &page, 1, 2)).len);
    var seen: std.EnumSet(Change.Kind) = .empty;
    for (changes) |change| {
        seen.insert(change.kind);
        const after = try changed(arena, arena, &page, change);
        const p = after.find("p") orelse {
            try testing.expectEqual(.remove, change.kind);
            continue;
        };
        try testing.expectEqual(change.kind != .class, after.attribute(p, "class") != null);
        try testing.expectEqual(change.kind != .id, after.attribute(p, "id") != null);
        try testing.expectEqual(change.kind != .style, after.attribute(p, "style") != null);
        try testing.expectEqualStrings(if (change.kind == .text) "t t" else "t", after.text(p + 1));
        const next = after.end(p);
        try testing.expectEqual(change.kind == .copy, next < after.len() and after.kind(next) == .element and after.isHtml(next, "p"));
        const style = after.attribute(p, "style") orelse continue;
        if (change.kind == .hide) try testing.expectEqualStrings("color: red; display: none !important", style);
        if (change.kind == .restyle) try testing.expectEqualStrings(try arena.print("color: red; {s} !important", .{restyles[change.restyle]}), style);
    }
    try testing.expectEqual(seen.count(), changes.len);
    var out: Io.Writer.Allocating = .init(arena);
    try (Change{ .kind = .restyle, .node = page.find("p").?, .restyle = 0 }).describe(&page, &out.writer);
    try testing.expectEqualStrings("restyle of p#x.a.c with color: teal", out.written());
}

test "a rule holds where the pointer would be, and each names its element" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const page = try html.parse(arena, "<!DOCTYPE html><body><p class=a>t</p><b id=x>u</b>");
    try testing.expectEqual(2, (try hoversOf(arena, &page, 1, 9)).len);
    try testing.expectEqual(1, (try hoversOf(arena, &page, 1, 1)).len);
    const hovers = [_]Hover{
        .{ .node = page.find("p").?, .relation = .after, .restyle = 0, .is_moving = true },
        .{ .node = page.find("b").?, .relation = .around, .restyle = 1, .state = .active },
    };
    const after = try withHovers(arena, arena, &page, &hovers, &.{ false, true });
    try testing.expectEqualStrings("0", after.attribute(after.find("p").?, mark).?);
    try testing.expectEqual(null, after.attribute(after.find("p").?, held));
    try testing.expectEqualStrings("", after.attribute(after.find("b").?, held).?);
    try testing.expectEqual(null, after.attribute(after.find("p").?, pressed));
    try testing.expectEqualStrings("", after.attribute(after.find("b").?, pressed).?);
    try testing.expectEqualStrings(
        \\[zui-mark="0"] + * { transition: all 100ms linear }
        \\[zui-mark="0"]:hover + * { color: teal !important }
        \\[zui-mark="0"][zui-held] + * { color: teal !important }
        \\:has(> [zui-mark="1"]:active) { font-size: 150% !important }
        \\:has(> [zui-mark="1"][zui-held]) { font-size: 150% !important }
        \\
    , after.text(after.find("style").? + 1));
    var out: Io.Writer.Allocating = .init(arena);
    try Hover.describeAll(&hovers, &.{ false, true }, &page, &out.writer);
    try testing.expectEqualStrings("pointer over b#x:active (around, font-size: 150%)", out.written());
}

test "no rule for the pointer gives a body what its page's root takes from it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const page = try html.parse(arena, "<!DOCTYPE html><body><p><b>t</b></p></body>");
    var relations: std.EnumSet(Hover.Relation) = .empty;
    var has_inner_around = false;
    for (0..2000) |seed| for (try hoversOf(arena, &page, seed, 2)) |hover| {
        if (!isOfRoot(restyles[hover.restyle])) continue;
        if (hover.node == page.find("p").?) relations.insert(hover.relation);
        if (hover.node == page.find("b").? and hover.relation == .around) has_inner_around = true;
    };
    try testing.expect(relations.eql(.initMany(&.{ .itself, .inside, .child, .after })));
    try testing.expect(has_inner_around);
}
