//! The offsets that the `onload` handler of a page's body scrolls its
//! boxes to: assignments to `scrollTop` and `scrollLeft` of an element that
//! `document.getElementById` finds. A handler that holds anything else
//! scrolls nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");

pub const Scroll = struct {
    node: Document.Index,
    axis: enum { top, left },
    offset: f32,
};

/// What the handler of `document` scrolls, in its order.
pub fn of(arena: Allocator, document: *const Document) Allocator.Error![]const Scroll {
    var found: std.ArrayList(Scroll) = .empty;
    for (0..document.len()) |i| {
        const node: Document.Index = @intCast(i);
        if (!document.isHtml(node, "body")) continue;
        const handler = document.attribute(node, "onload") orelse return &.{};
        var statements = std.mem.tokenizeScalar(u8, handler, ';');
        while (statements.next()) |statement| {
            const trimmed = std.mem.trim(u8, statement, &std.ascii.whitespace);
            if (trimmed.len == 0) continue;
            try found.append(arena, read(document, trimmed) orelse return &.{});
        }
        break;
    }
    return found.toOwnedSlice(arena);
}

fn read(document: *const Document, statement: []const u8) ?Scroll {
    const call = std.mem.cutPrefix(u8, statement, "document.getElementById(") orelse return null;
    const argument, const rest = std.mem.cutScalar(u8, call, ')') orelse return null;
    if (argument.len < 2 or std.mem.findScalar(u8, "\"'", argument[0]) == null or argument[argument.len - 1] != argument[0]) return null;
    const target, const value = std.mem.cutScalar(u8, rest, '=') orelse return null;
    const property = std.mem.trimEnd(u8, target, &std.ascii.whitespace);
    return .{
        .node = nodeById(document, argument[1 .. argument.len - 1]) orelse return null,
        .axis = if (std.mem.eql(u8, property, ".scrollTop")) .top else if (std.mem.eql(u8, property, ".scrollLeft")) .left else return null,
        .offset = std.fmt.parseFloat(f32, std.mem.trimStart(u8, value, &std.ascii.whitespace)) catch return null,
    };
}

fn nodeById(document: *const Document, id: []const u8) ?Document.Index {
    for (0..document.len()) |i| {
        const own = document.attribute(@intCast(i), "id") orelse continue;
        if (std.mem.eql(u8, own, id)) return @intCast(i);
    }
    return null;
}

test of {
    const html = @import("html.zig");
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const page =
        \\<body onload="document.getElementById(&quot;a&quot;).scrollTop = 25; document.getElementById('b').scrollLeft=-1.5;">
        \\<div id=a></div><div id=b></div>
    ;
    const document = try html.parse(arena, page);
    const scrolls = try of(arena, &document);
    try testing.expectEqual(2, scrolls.len);
    try testing.expectEqual(25, scrolls[0].offset);
    try testing.expectEqual(.top, scrolls[0].axis);
    try testing.expectEqualStrings("a", document.attribute(scrolls[0].node, "id").?);
    try testing.expectEqual(-1.5, scrolls[1].offset);
    try testing.expectEqual(.left, scrolls[1].axis);

    // A handler that also does something else is left alone whole.
    const other = try html.parse(arena, "<body onload=\"document.getElementById('a').scrollTop = 25; go()\"><div id=a></div>");
    try testing.expectEqual(0, (try of(arena, &other)).len);
}
