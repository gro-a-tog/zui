//! What the selector lists of a sheet matched. `&` stands for the list of
//! the rule around it by reference (css-nesting-1 §nest-selector), and so
//! `&, p` in a rule in a rule asks the outermost list twice as often at each
//! level. A sheet whose lists nest deep or come to many selectors asks each
//! list of each element once, and any other sheet has no `Recall`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("../tree.zig");
const Context = @import("check.zig").Context;
const Index = @import("Index.zig");
const Recall = @This();

gpa: Allocator,
/// Answers a part that has no answer yet. It is called by its address, since
/// LLVM compiles the functions that call each other as one, and matching any
/// other sheet would pay for it.
answerFn: *const fn (context: *Context, part: u32, element: tree.Element) bool = &Context.matchesUnknown,
answers: std.hash_map.Auto(Question, bool) = .empty,
/// The context the answers hold for, which sees one tree and one input for as
/// long as it lives, by the turn `ask` gave it.
turn: u64 = 0,
/// How many contexts have asked.
turns: u64 = 0,
/// The part that a context found no answer for and asks now.
unknown: u32 = Index.none,
/// The element that holds the innermost `:has()` being asked.
anchor: ?tree.Element = null,
/// How many questions are being answered, each inside the one before it.
depth: u32 = 0,

/// How deep the lists of a rule nest before the sheet keeps answers. A list
/// asks the one inside it of every ancestor at most, and so do four lists of
/// a tree of 20 levels under 5,000 times.
pub const max_depth = 4;
/// How many selectors a list comes to, each list in it written out, before
/// the sheet keeps answers.
pub const max_len = 1024;
/// The answers kept from one entry to the next.
const max_kept = 1 << 16;

/// A part that asks a selector list, or a scope, and what it is asked of.
/// Everything else that a list reads holds for the whole of a context.
pub const Question = struct {
    kind: Kind,
    /// For a part, its place in the sheet's `selectors`. For a scope, its
    /// place in the scopes of the index.
    at: u32,
    element: tree.Element,
    /// For a part, the element whose `:has()` holds it. For a scope, its
    /// scoping root.
    anchor: ?tree.Element,
    /// The scoping root that `:scope` names.
    scope_root: ?tree.Element,

    pub const Kind = enum { part, scope };
};

pub fn create(gpa: Allocator) Allocator.Error!*Recall {
    const recall = try gpa.create(Recall);
    recall.* = .{ .gpa = gpa };
    return recall;
}

pub fn destroy(recall: *Recall) void {
    const gpa = recall.gpa;
    recall.answers.deinit(gpa);
    gpa.destroy(recall);
}

/// The answer kept for `question` of the context whose turn `turn` holds, or
/// null, after which the caller finds it and gives it to `keep`. A context
/// that asks its first question has the turn 0 and is given one.
pub fn ask(recall: *Recall, turn: *u64, question: Question) ?bool {
    if (turn.* == 0) {
        recall.turns += 1;
        turn.* = recall.turns;
    }
    if (recall.turn != turn.*) {
        recall.turn = turn.*;
        recall.answers.clearRetainingCapacity();
    }
    if (recall.answers.get(question)) |answer| return answer;
    if (recall.depth == 0 and recall.answers.count() > max_kept) recall.answers.clearRetainingCapacity();
    recall.depth += 1;
    return null;
}

/// Keeps `answer`. With no memory for it, `question` is answered again when
/// it is asked again.
pub fn keep(recall: *Recall, question: Question, answer: bool) void {
    recall.depth -= 1;
    recall.answers.put(recall.gpa, question, answer) catch {};
}

const testing = std.testing;
const Input = @import("Input.zig");
const Sets = @import("../invalidate/Sets.zig");
const Sheet = @import("../Sheet.zig");
const random = @import("random.zig");
const scope = @import("scope.zig");
const TestWindow = @import("../../testing.zig").Window;

test "a sheet that keeps what its lists matched matches as one that does not" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 120, .seed = 61 });
    defer plan.deinit(gpa);
    var window: TestWindow = try .init(gpa, testing.io, random.View, .{ .plan = &plan, .root = 0 }, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const source = try random.nestedSheet(gpa, 67, 60);
    defer gpa.free(source);
    var sheet = try Sheet.parse(gpa, source, null);
    defer sheet.deinit(gpa);
    var index: Index = try .initScoped(gpa, &sheet, try scope.parse(gpa, &sheet));
    defer index.deinit(gpa);
    const recall = index.recall.?;

    var elements: std.ArrayList(tree.Element) = .empty;
    defer elements.deinit(gpa);
    for (core.views.items(.tape), 0..) |*tape, view| {
        for (tape.nodes.items(.kind), 0..) |kind, node| if (kind != .text) try elements.append(gpa, .{ .view = @intCast(view), .node = @intCast(node) });
    }
    var input: Input = .{};
    defer input.deinit(gpa);
    for (elements.items, 0..) |element, i| if (i % 3 == 0) try input.hovered.append(gpa, element);

    var keeps: Context = .init(core, &index);
    keeps.input = &input;
    const prepared = try gpa.dupe(Index.Prepared, index.prepared);
    defer gpa.free(prepared);
    for (prepared) |*part| if (part.kind == .recalled) {
        part.kind = part.inner;
    };
    const complexes = try gpa.dupe(Index.Complex, index.complexes);
    defer gpa.free(complexes);
    var relative: u32 = 0;
    for (complexes, 0..) |*complex, part| {
        if (complex.compounds.len() == 0 or !index.isRelative(@intCast(part))) continue;
        complex.compounds.start += 1;
        complex.lead = .parent;
        relative += 1;
    }
    try testing.expect(relative > 20);
    var plain = index;
    plain.recall = null;
    plain.prepared = prepared;
    plain.complexes = complexes;
    var asks: Context = .init(core, &plain);
    asks.input = &input;
    var matched: u32 = 0;
    for (elements.items) |element| {
        for (0..index.entries.len) |i| {
            const entry: u32 = @intCast(i);
            const is_match = asks.matchesEntry(entry, element);
            try testing.expectEqual(is_match, keeps.matchesEntry(entry, element));
            try testing.expectEqual(asks.matchesEntryNow(entry, element), keeps.matchesEntryNow(entry, element));
            try testing.expectEqual(asks.proximityOf(entry, element), keeps.proximityOf(entry, element));
            matched += @intFromBool(is_match);
        }
    }
    try testing.expect(matched > 1000);
    try testing.expectEqual(0, recall.depth);

    var sets: Sets = try .init(gpa, &index);
    defer sets.deinit(gpa);
    var plain_sets: Sets = try .init(gpa, &plain);
    defer plain_sets.deinit(gpa);
    try testing.expectEqual(plain_sets.features.count(), sets.features.count());
    var it = plain_sets.features.iterator();
    while (it.next()) |feature| {
        const set = sets.get(feature.key_ptr.*).?;
        try testing.expectEqual(feature.value_ptr.is_self, set.is_self);
        try testing.expectEqual(feature.value_ptr.anchored.len(), set.anchored.len());
        inline for (.{ "descendants", "siblings", "sibling_descendants", "everywhere" }) |name| {
            const expected: Sets.Targets = @field(feature.value_ptr, name);
            const found: Sets.Targets = @field(set, name);
            try testing.expectEqual(expected.is_all, found.is_all);
            try testing.expectEqualSlices(Sets.Feature, plain_sets.keys[expected.keys.start..expected.keys.end], sets.keys[found.keys.start..found.keys.end]);
        }
    }
}

test "lists in each other are asked once of each element" {
    const gpa = testing.allocator;
    const levels = 200;
    var plan: random.Plan = try .init(gpa, .{ .elements = 30, .seed = 71 });
    defer plan.deinit(gpa);
    // The first 16 stand in each other.
    const chain = 16;
    for (plan.elements[0..chain], 0..) |*element, i| {
        element.* = .{ .parent = @intCast(i -| 1), .end = @intCast(plan.elements.len), .kind = 0, .id = random.Element.no_id };
    }
    for (plan.elements[chain..], chain..) |*element, i| {
        element.* = .{ .parent = chain - 1, .end = @intCast(i + 1), .kind = 1, .id = random.Element.no_id };
    }
    var window: TestWindow = try .init(gpa, testing.io, random.View, .{ .plan = &plan, .root = 0 }, .{});
    defer window.deinit();
    try window.frame();
    // Written out, the last of each comes to more selectors than a `u64`
    // counts.
    for ([_][]const u8{ "&, x { ", "&& { ", "& + &, :is(&) { ", "& &, > & { ", ":nth-child(odd of &) { ", ":not(&, &) { ", "* { ", "~ * { ", "> *, & { " }) |nested| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        try source.appendSlice(gpa, "* { ");
        for (0..levels) |_| try source.appendSlice(gpa, nested);
        try source.appendNTimes(gpa, '}', levels + 1);
        try source.append(gpa, 0);
        var sheet = try Sheet.parse(gpa, source.items[0 .. source.items.len - 1 :0], null);
        defer sheet.deinit(gpa);
        var index: Index = try .init(gpa, &sheet);
        defer index.deinit(gpa);
        var context: Context = .init(&window.core, &index);
        const nodes = window.core.views.items(.tape)[0].nodes.slice();
        for (0..nodes.len) |node| {
            if (nodes.items(.kind)[node] == .text) continue;
            for (index.entries.len - 2..index.entries.len) |entry| _ = context.matchesEntry(@intCast(entry), .{ .view = 0, .node = @intCast(node) });
        }
        try testing.expect(index.recall.?.answers.count() <= 4 * (levels + 1) * plan.elements.len);
        try testing.expect(index.recall.?.answers.count() >= chain);
        try testing.expect(index.entries.len <= 2 * (levels + 1));
        var sets: Sets = try .init(gpa, &index);
        defer sets.deinit(gpa);
        try testing.expect(sets.keys.len <= levels);
    }
}
