//! Cuts the page of a `Plan` into views: which elements a mounted view of
//! their own declares, and the revision of each, which changes where what the
//! view declares does. A view whose revision stays keeps its elements, as a
//! program's view whose props stay does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("zui").style;
const Document = @import("Document.zig");
const Plan = @import("declare.zig").Plan;

/// The revision of the view that each node of `plan` starts, or 0 for a node
/// that starts none. Every other level of blocks starts one, so that views
/// stand inside views, with elements of their own between them.
pub fn revisionsOf(arena: Allocator, plan: *const Plan) Allocator.Error![]const u64 {
    const document = &plan.page.document;
    const revisions = try arena.alloc(u64, document.len());
    @memset(revisions, 0);
    const levels = try arena.alloc(u32, document.len());
    for (levels, 0..) |*level, i| {
        const node: Document.Index = @intCast(i);
        const up = document.parent(node) orelse {
            level.* = 0;
            continue;
        };
        level.* = levels[up];
        if (!mayStart(plan, node, up)) continue;
        level.* += 1;
        if (level.* % 2 == 1) revisions[i] = 1;
    }
    // From the last node to the first, so that a view finds the revisions of
    // those inside it.
    var i = revisions.len;
    while (i > 0) {
        i -= 1;
        if (revisions[i] != 0) revisions[i] = revisionOf(plan, revisions, @intCast(i));
    }
    return revisions;
}

/// The boxes of `plan`, those that start a view of `revisions` marked for
/// `sheet`.
pub fn boxesOf(arena: Allocator, plan: *const Plan, revisions: []const u64) Allocator.Error![]style.Box {
    const boxes = try arena.dupe(style.Box, plan.boxes);
    for (boxes, revisions, plan.displays, 0..) |*box, revision, display, i| {
        // A table and a picture are as wide as what they hold.
        if (revision == 0 or display.inner == .table or plan.pictures.contains(@intCast(i))) continue;
        const mark = [_]style.Attribute{.{ .name = .named(mark_name), .value = "" }};
        box.* = box.with(.{ .attributes = try std.mem.concat(arena, style.Attribute, &.{ box.attributes, &mark }) });
    }
    return boxes;
}

const mark_name = "zui-wpt-view";

/// The rule before all others that gives the first element of a view, which
/// fits its content in its slot, the width that a block has in the flow.
pub const sheet = ":where([" ++ mark_name ++ "]) { width: stretch }\n";

/// Whether `node`, a child of `up`, is a block in its flow inside the body.
fn mayStart(plan: *const Plan, node: Document.Index, up: Document.Index) bool {
    const document = &plan.page.document;
    const display = plan.displays[node];
    const around = plan.displays[up];
    return document.kind(node) == .element and document.parent(up) != null and
        display.outer == .block and !display.is_part and !display.is_out_of_flow and !display.is_floating and
        around.outer == .block and around.inner != .table;
}

/// A hash of what the view that `top` starts reads of `plan`: what its elements
/// declare, the revisions of the views inside it, which run only when it does,
/// and what the elements around it display as.
fn revisionOf(plan: *const Plan, revisions: []const u64, top: Document.Index) u64 {
    const document = &plan.page.document;
    var hasher: std.hash.Wyhash = .init(0);
    var around = document.parent(top);
    while (around) |node| : (around = document.parent(node)) hash(&hasher, plan.displays[node]);
    var node = top;
    while (node < document.end(top)) {
        hash(&hasher, plan.displays[node]);
        if (node != top and revisions[node] != 0) {
            hash(&hasher, revisions[node]);
            node = document.end(node);
            continue;
        }
        inline for (@typeInfo(Plan).@"struct".field_names) |name| {
            const field = @field(plan, name);
            if (comptime !isPerNode(@TypeOf(field), name)) continue;
            hash(&hasher, field[node]);
        }
        if (document.kind(node) == .text) hash(&hasher, document.text(node)) else hash(&hasher, document.name(node));
        if (plan.pictures.get(node)) |bytes| hash(&hasher, bytes);
        node += 1;
    }
    return hasher.final() | 1;
}

/// Whether the field `name` of a `Plan` holds something of each node that the
/// declaring walk reads.
fn isPerNode(comptime T: type, comptime name: []const u8) bool {
    if (std.mem.eql(u8, name, "tape_nodes") or std.mem.eql(u8, name, "revisions")) return false;
    return switch (@typeInfo(T)) {
        .pointer => |pointer| pointer.size == .slice,
        else => false,
    };
}

/// `std.hash.autoHashStrat` with `.DeepRecursive` for values that hold floats,
/// each of which it hashes by its bits.
fn hash(hasher: *std.hash.Wyhash, value: anytype) void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .void => {},
        .float => |float| hash(hasher, @as(@Int(.unsigned, float.bits), @bitCast(value))),
        .int, .bool, .@"enum" => std.hash.autoHash(hasher, value),
        .optional => {
            hash(hasher, value != null);
            if (value) |held| hash(hasher, held);
        },
        .pointer => |pointer| switch (pointer.size) {
            .one => switch (@typeInfo(pointer.child)) {
                .@"fn", .@"opaque" => std.hash.autoHash(hasher, @intFromPtr(value)),
                else => hash(hasher, value.*),
            },
            .slice => {
                hash(hasher, value.len);
                for (value) |item| hash(hasher, item);
            },
            .many, .c => @compileError("cannot hash " ++ @typeName(T)),
        },
        .array => for (value) |item| hash(hasher, item),
        .@"struct" => |info| inline for (info.field_names) |name| hash(hasher, @field(value, name)),
        .@"union" => switch (value) {
            inline else => |held, tag| {
                hash(hasher, tag);
                hash(hasher, held);
            },
        },
        else => @compileError("cannot hash " ++ @typeName(T)),
    }
}

const testing = std.testing;
const html = @import("html.zig");
const Page = @import("Page.zig");

test "a change gives its view and those around it another revision, and no other view" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var revisions: [2][]const u64 = undefined;
    var document: Document = undefined;
    for (&revisions, [_][]const u8{ "a", "b" }) |*found, text| {
        const bytes = try arena.print("<!DOCTYPE html><body><main><div><section><p>{s}</p></section><section>c</section></div></main>", .{text});
        document = try html.parse(arena, bytes);
        const page = try arena.create(Page);
        page.* = try .init(arena, testing.io, tmp.dir, "page.html", document);
        const plan = try arena.create(Plan);
        plan.* = try .init(arena, page);
        document = page.document;
        found.* = try revisionsOf(arena, plan);
    }
    const main = document.find("main").?;
    const section = document.find("section").?;
    for (revisions[0], revisions[1], 0..) |before, after, i| {
        const node: Document.Index = @intCast(i);
        const starts = node == main or node == section or node == document.end(section);
        try testing.expectEqual(starts, before != 0);
        try testing.expectEqual(starts, after != 0);
        try testing.expectEqual(node == main or node == section, before != after);
    }
}
