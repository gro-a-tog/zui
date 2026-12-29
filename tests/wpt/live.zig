//! Changes that the runner makes by itself to a page with no script, to ask
//! whether zui does over all that a change reaches: it takes a class, an id or
//! a style off an element, hides an element, or changes the size of the window,
//! and then puts it back. After each step the window must show what a new
//! window of the same page shows.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Document = @import("Document.zig");
const Dom = @import("Dom.zig");
const fuzzy = @import("fuzzy.zig");
const Picture = @import("compare").Picture;

/// One change, which has an undoing.
pub const Change = struct {
    kind: Kind,
    /// The element it changes, which the size of the window leaves at 0.
    node: Document.Index = 0,

    pub const Kind = enum { class, id, style, hide, resize };

    /// Its name and the element with its id and classes, as a selector names
    /// them.
    pub fn describe(change: Change, document: *const Document, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{t}", .{change.kind});
        if (change.kind == .resize) return;
        try w.print(" of {s}", .{document.name(change.node)});
        if (document.attribute(change.node, "id")) |id| try w.print("#{s}", .{id});
        if (document.attribute(change.node, "class")) |classes| {
            var names = std.mem.tokenizeAny(u8, classes, " \t\r\n");
            while (names.next()) |name| try w.print(".{s}", .{name});
        }
    }
};

/// What a change left on the screen that a new window of the page does not
/// show.
pub const Fault = struct {
    /// The change, as `describe` writes it.
    what: []const u8,
    /// Whether the page was cut into views, as `cuts.zig` cuts it.
    is_cut: bool,
    /// Whether the change was undone.
    is_undone: bool,
    difference: fuzzy.Difference,
    /// The window that took the change and a new one, where they were asked
    /// for.
    shown: ?Picture = null,
    renewed: ?Picture = null,

    pub fn format(fault: Fault, w: *Io.Writer) Io.Writer.Error!void {
        const place = if (fault.is_cut) "in views, " else "";
        try w.print("{s}{s} {s}: {f}", .{ place, fault.what, if (fault.is_undone) "undone" else "made", fault.difference });
    }
};

/// At most `limit` of the changes that `document` allows, in `arena`, the size
/// of the window first and the others in an order that `seed` picks.
pub fn changesOf(arena: Allocator, document: *const Document, seed: u64, limit: usize) Allocator.Error![]const Change {
    var changes: std.ArrayList(Change) = .empty;
    try changes.append(arena, .{ .kind = .resize });
    const body = document.find("body") orelse return changes.items[0..@min(limit, 1)];
    for (body + 1..document.end(body)) |i| {
        const node: Document.Index = @intCast(i);
        if (document.kind(node) != .element or isUnseen(document.name(node))) continue;
        try changes.append(arena, .{ .kind = .hide, .node = node });
        inline for (.{ Change.Kind.class, .id, .style }) |kind| {
            if (document.attribute(node, @tagName(kind)) != null) try changes.append(arena, .{ .kind = kind, .node = node });
        }
    }
    var random: std.Random.DefaultPrng = .init(seed);
    random.random().shuffle(Change, changes.items[1..]);
    return changes.items[0..@min(limit, changes.items.len)];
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
        .hide => {
            const own = dom.attribute(change.node, "style") orelse "";
            try dom.setAttribute(change.node, "style", try arena.print("{s}; display: none !important", .{own}));
        },
        .resize => {},
    }
    return dom.document(gpa, dom.root.?) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // The root of a document is an element.
        error.NoElement => unreachable,
    };
}

const testing = std.testing;
const html = @import("html.zig");

test "a change takes one thing away, and the page without it is a page" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const page = try html.parse(arena, "<!DOCTYPE html><style>b{}</style><body><p class='a c' id=x style='color: red'>t</p>");
    const changes = try changesOf(arena, &page, 1, 99);
    try testing.expectEqual(5, changes.len);
    try testing.expectEqual(Change.Kind.resize, changes[0].kind);
    try testing.expectEqual(2, (try changesOf(arena, &page, 1, 2)).len);
    var seen: std.EnumSet(Change.Kind) = .empty;
    for (changes) |change| {
        seen.insert(change.kind);
        const after = try changed(arena, arena, &page, change);
        const p = after.find("p").?;
        try testing.expectEqual(change.kind != .class, after.attribute(p, "class") != null);
        try testing.expectEqual(change.kind != .id, after.attribute(p, "id") != null);
        try testing.expectEqual(change.kind != .style, after.attribute(p, "style") != null);
        if (change.kind == .hide) try testing.expectEqualStrings("color: red; display: none !important", after.attribute(p, "style").?);
    }
    try testing.expectEqual(5, seen.count());
    var out: Io.Writer.Allocating = .init(arena);
    try (Change{ .kind = .hide, .node = page.find("p").? }).describe(&page, &out.writer);
    try testing.expectEqualStrings("hide of p#x.a.c", out.written());
}
