//! The rules of a sheet that match each element of a window, kept between
//! frames. A view's are found again only when its body ran since they were
//! found, in lists that keep their capacity, so a steady frame allocates
//! nothing here.
//!
//! The rules of an element are entries of the `Index`, each once, in no
//! order: the cascade ranks them. A view whose body did not run keeps its
//! rules even when an ancestor in a view above it changed what it declares,
//! and even when a view it mounts changed what a `:has()` of its finds.
//! Which views such a change reaches is what invalidation sets decide,
//! which call `matchView` for them.
//!
//! The walk over a view goes in declaration order, so the record of each
//! element and the siblings of each parent are counted once. It keeps the
//! ancestor filter of `Filter.zig` only for an index whose entries carry
//! keys of their ancestors. On entering a view below the root it fills the
//! filter with the ancestors above the view, through its slot, as Stylo's
//! `insert_parents_recovering` (`style/bloom.rs`) fills a thread's filter
//! when it starts in the middle of the tree.
//!
//! The lists per view are runs of one list, as std/zig/Ast.zig keeps
//! `extra_data`: the rules of element `n` are `rules[starts[n]..starts[n + 1]]`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Filter = @import("Filter.zig");
const Index = @import("Index.zig");
const Input = @import("Input.zig");
const Typographic = @import("Typographic.zig");
const check = @import("check.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const modal = @import("../../modal.zig");
const Matched = @This();

/// By view, as an index into the window's views.
views: std.ArrayList(View) = .empty,
/// The ancestors open in the view being matched, outermost first.
stack: std.ArrayList(Open) = .empty,
filter: Filter = .{},
/// What matching did since `stats` was last set to zero.
stats: Stats = .{},
/// The views whose rules the last `refresh` found, each before the views
/// it mounts, which is the order the cascade restyles them in.
rematched: std.ArrayList(u32) = .empty,
/// What the pointer and the keyboard are doing, which the user action
/// pseudo-classes read. Its owner refreshes it before matching.
input: Input = .{},
/// The rules that `rematch` finds for one element, before they take the
/// place of those it kept.
found: std.ArrayList(u32) = .empty,
/// Recent elements of the view being matched, whose rules a sibling that
/// declares the same takes for the entries that read only ancestors and
/// what an element declares, as Stylo's style sharing cache
/// (`style/sharing/mod.rs`) keeps an element's recent siblings. Each sits
/// in the slot the hash of what it declares picks, as a cache of one way
/// does, so that siblings of many kinds in turn find theirs.
recent: [recent_capacity]Recent = @splat(.{}),
/// How many views were matched. A slot written in an earlier one holds no
/// sibling.
generation: u64 = 0,

/// Enough for each kind of the cells of the benchmark's sheet scene,
/// seven classes each with and without a second, to keep its slot.
const recent_capacity = 64;

/// An element of the view being matched, and what it declares.
const Recent = struct {
    /// The hash of what it declares and its parent, and the view it was
    /// matched in, or `never`.
    hash: u64 = 0,
    generation: u64 = never,
    node: u32 = 0,
    parent: u32 = 0,
    id: Tape.Id = .none,
    declared: Tape.Declared = .{},

    const never = std.math.maxInt(u64);

    /// The hash of the parent and of the id, the tag, the classes and the
    /// names of the attributes an element declares. Its states and the
    /// values of its attributes are compared and not hashed.
    fn hashOf(parent: u32, declared: Tape.Declared, id: Tape.Id) u64 {
        var hasher: std.hash.Wyhash = .init(parent);
        hasher.update(std.mem.asBytes(&id));
        hasher.update(std.mem.asBytes(&declared.tag));
        hasher.update(std.mem.sliceAsBytes(declared.classes));
        for (declared.attributes) |attribute| hasher.update(std.mem.asBytes(&attribute.name));
        return hasher.final();
    }

    /// Whether an element under `parent` that declares `declared` and `id`
    /// matches what this one matches of the shareable entries.
    fn isAlike(recent: *const Recent, parent: u32, declared: Tape.Declared, id: Tape.Id) bool {
        const was = recent.declared;
        if (recent.parent != parent or recent.id != id or was.tag != declared.tag or !std.meta.eql(was.states, declared.states)) return false;
        if (!std.mem.eql(Tape.Class, was.classes, declared.classes) or was.attributes.len != declared.attributes.len) return false;
        for (was.attributes, declared.attributes) |a, b| {
            if (a.name != b.name) return false;
            if (!std.mem.eql(u8, was.values[a.start..][0..a.len], declared.values[b.start..][0..b.len])) return false;
        }
        return true;
    }
};

/// What a sibling that declares the same as the element being matched
/// matched, in the order the walk over the buckets finds entries, which is
/// the element's order too: the run from `at` to `end` of `rules`, which
/// the element's rules are appended to, so it holds indices that stay.
const Sibling = struct {
    rules: *const std.ArrayList(u32),
    at: usize,
    end: usize,

    /// Whether `entry`, the next entry the walk finds, is among them.
    fn has(sibling: *Sibling, entry: u32) bool {
        if (sibling.at == sibling.end or sibling.rules.items[sibling.at] != entry) return false;
        sibling.at += 1;
        return true;
    }
};

pub const View = struct {
    /// The view's `renders` and key when its rules were found, or null for a
    /// row never matched or whose view was destroyed since.
    stamp: ?Stamp = null,
    /// For each element of the view's tape, where its rules start in
    /// `rules`, and one past the last element's.
    starts: std.ArrayList(u32) = .empty,
    /// Entries of the index.
    rules: std.ArrayList(u32) = .empty,
    /// For each element of the view's tape, its record in the tape's
    /// `selectables`, or `Index.none`, which the matching of the views
    /// below it reads while `stamp` holds.
    records: std.ArrayList(u32) = .empty,

    pub const Stamp = struct { renders: u32, key: Tape.Key };

    fn deinit(results: *View, gpa: Allocator) void {
        results.starts.deinit(gpa);
        results.rules.deinit(gpa);
        results.records.deinit(gpa);
    }
};

/// What finding the rules of elements did.
pub const Stats = struct {
    /// Elements whose rules were found.
    elements: u64 = 0,
    /// Entries found in the buckets the elements reached.
    candidates: u64 = 0,
    /// Entries that the ancestor filter rejected.
    rejected: u64 = 0,
    /// Entries checked against an element, which neither the filter
    /// rejected nor matched whole as full.
    checks: u64 = 0,
    /// Pairs of an element and an entry that matches it.
    pairs: u64 = 0,
    /// Entries among `candidates` that an element took from a sibling that
    /// declares the same, with no check.
    shared: u64 = 0,
};

/// An ancestor open in the view being matched.
const Open = struct {
    node: u32,
    /// Its children, counted when a selector first asks for a place.
    children: check.Siblings = .{},
};

pub fn deinit(matched: *Matched, gpa: Allocator) void {
    for (matched.views.items) |*results| results.deinit(gpa);
    matched.views.deinit(gpa);
    matched.stack.deinit(gpa);
    matched.filter.deinit(gpa);
    matched.rematched.deinit(gpa);
    matched.input.deinit(gpa);
    matched.found.deinit(gpa);
    matched.* = undefined;
}

/// The rules that match `element`, as entries of the index, from the last
/// time its view was matched. Good until its view is matched again.
pub fn rulesOf(matched: *const Matched, element: tree.Element) []const u32 {
    const results = &matched.views.items[element.view];
    return results.rules.items[results.starts.items[element.node]..results.starts.items[element.node + 1]];
}

/// Finds the rules of every view whose body ran since its rules were last
/// found, and forgets those of destroyed views. It is meant to run after
/// each frame's bodies have run: a view destroyed and mounted again in the
/// same row with the same key and as many runs of its body, between two
/// calls, would keep the rules of the one before, unless `forget` heard of
/// the first one's end, as the window has it do.
pub fn refresh(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index) Allocator.Error!void {
    matched.rematched.clearRetainingCapacity();
    for (core.free_views.items) |row| {
        if (row < matched.views.items.len) matched.views.items[row].stamp = null;
    }
    try matched.refreshFrom(gpa, core, index, Core.root);
    // Only a window that shows a modal dialog has a backdrop to match, and
    // only in a view matched again. Here and not for each view, and out of
    // line, since a test in `refreshFrom` and a loop here, which the
    // cascade's restyle inlines, each cost a frame of the benchmark's
    // sheet, whose thousand views its bodies run again, about one
    // instruction a view.
    if (core.overlays.has_backdrop) try @call(.never_inline, matchRematchedBackdrops, .{ matched, gpa, core, index });
}

/// `matchBackdrops` for each view that `refresh` matched again.
fn matchRematchedBackdrops(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index) Allocator.Error!void {
    for (matched.rematched.items) |row| try matched.matchBackdrops(gpa, core, index, row);
}

fn refreshFrom(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    const stamp: View.Stamp = .{ .renders = views.items(.renders)[row], .key = views.items(.key)[row] };
    const kept = if (row < matched.views.items.len) matched.views.items[row].stamp else null;
    if (kept == null or !std.meta.eql(kept.?, stamp)) {
        try matched.matchView(gpa, core, index, row);
        try matched.rematched.append(gpa, row);
    }
    for (views.items(.children)[row].items) |child| try matched.refreshFrom(gpa, core, index, child);
}

/// Forgets the rules of view `row`, whose view was destroyed, so that a
/// view mounted in its row with the same key is matched before the next
/// `refresh` reads it, however many times its body ran.
pub fn forget(matched: *Matched, row: u32) void {
    if (row < matched.views.items.len) matched.views.items[row].stamp = null;
}

/// Forgets the rules of every view, so that the next `refresh` finds them
/// all again, as it must for another index.
pub fn reset(matched: *Matched) void {
    for (matched.views.items) |*results| results.stamp = null;
}

/// Finds the rules of every element of view `row`.
pub fn matchView(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index, row: u32) Allocator.Error!void {
    // A sheet that makes boxes for `::before` and `::after` matches in a
    // copy of its own, as `Styles.restyleView` restyles in one, so that
    // a sheet that makes none pays nothing for them.
    if (!index.generated.isEmpty()) return @call(.never_inline, matchViewIn, .{ matched, gpa, core, index, row, true });
    return @call(.always_inline, matchViewIn, .{ matched, gpa, core, index, row, false });
}

/// Gives each backdrop of a modal dialog that view `row` declares the
/// rules of its `::backdrop`, in place of those it took as an element. A
/// backdrop is no element to selectors (css-position-4 §4): `*` and the
/// combinators never reach it, and its rules are those whose selector
/// without `::backdrop` matches its dialog, which src/modal.zig declares
/// right after it.
fn matchBackdrops(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index, row: u32) Allocator.Error!void {
    const results = &matched.views.items[row];
    const tape = &core.views.items(.tape)[row];
    for (tape.declaredPositions()) |record| {
        if (!isBackdrop(tape, results.records.items, record.node)) continue;
        try matched.matchBackdrop(gpa, core, index, .{ .view = row, .node = record.node }, &matched.found);
        _ = try replaceRules(gpa, results, record.node, matched.found.items);
    }
}

/// Whether the element at `node` of `tape`, whose records in its
/// `selectables` are `records`, is the backdrop of a modal dialog.
fn isBackdrop(tape: *const Tape, records: []const u32, node: u32) bool {
    if (records[node] == Index.none) return false;
    return tape.selectables.items[records[node]].tag == modal.backdrop_tag;
}

/// Sets `found` to the rules of the backdrop `element`, those that style
/// the `::backdrop` of the dialog that follows it, or to none for a sheet
/// that styles no backdrop.
fn matchBackdrop(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index, element: tree.Element, found: *std.ArrayList(u32)) Allocator.Error!void {
    found.clearRetainingCapacity();
    if (!index.typographic.has(.backdrop)) return;
    const tape = &core.views.items(.tape)[element.view];
    const dialog: tree.Element = .{ .view = element.view, .node = tape.nodes.items(.end)[element.node] };
    try matched.matchPseudo(gpa, core, index, dialog, .backdrop, found);
}

/// Puts `rules` in place of the rules of the element at `node` of the view
/// whose rules are `results`, and returns whether they changed.
fn replaceRules(gpa: Allocator, results: *View, node: u32, rules: []const u32) Allocator.Error!bool {
    const start = results.starts.items[node];
    const end = results.starts.items[node + 1];
    if (std.mem.eql(u32, results.rules.items[start..end], rules)) return false;
    try results.rules.replaceRange(gpa, start, end - start, rules);
    const grown = @as(i64, @intCast(rules.len)) - (end - start);
    for (results.starts.items[node + 1 ..]) |*after| after.* = @intCast(after.* + grown);
    return true;
}

fn matchViewIn(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index, row: u32, comptime generates: bool) Allocator.Error!void {
    if (matched.views.items.len <= row) try matched.views.appendNTimes(gpa, .{}, row + 1 - matched.views.items.len);
    const results = &matched.views.items[row];
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);

    results.stamp = null;
    results.starts.clearRetainingCapacity();
    results.rules.clearRetainingCapacity();
    try results.starts.ensureTotalCapacity(gpa, nodes.len + 1);
    try results.records.resize(gpa, nodes.len);
    @memset(results.records.items, Index.none);
    for (tape.selectables.items, 0..) |selectable, i| results.records.items[selectable.node] = @intCast(i);

    var context: check.Context = .init(core, index);
    context.records = results.records.items;
    context.records_view = row;
    context.kept = matched.views.items;
    context.input = &matched.input;
    const filtering = index.has_ancestor_keys;
    matched.stack.clearRetainingCapacity();
    matched.generation += 1;
    // A view that has not rendered yet has no element to start from.
    if (filtering and nodes.len != 0) {
        matched.filter.clear();
        var ancestors: tree.Ancestors = .init(core, .{ .view = row, .node = 0 });
        while (ancestors.next()) |ancestor| try matched.filter.push(gpa, context.declaredOf(ancestor), context.idOf(ancestor));
    }

    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        while (matched.stack.items.len > 0 and ends[matched.stack.items[matched.stack.items.len - 1].node] <= node) {
            matched.stack.items.len -= 1;
            if (filtering) matched.filter.pop();
        }
        results.starts.appendAssumeCapacity(@intCast(results.rules.items.len));
        if (kinds[node] == .text) continue;
        if (generates) if (Tape.generatedOf(nodes, node)) |which| {
            // The siblings counted last may have moved with the stack.
            context.subject = null;
            context.subject_siblings = null;
            try matchGenerated(gpa, &context, .{ .view = row, .node = nodes.items(.parent)[node] }, which, &results.rules);
            continue;
        };
        const element: tree.Element = .{ .view = row, .node = node };
        context.subject = element;
        context.subject_siblings = if (matched.stack.items.len > 0) &matched.stack.items[matched.stack.items.len - 1].children else null;
        const declared = context.declaredOf(element);
        const id = if (index.ids.count() != 0 or filtering) context.idOf(element) else .none;
        // The first element of a view has its parent in another view.
        const parent: ?u32 = if (matched.stack.items.len > 0) matched.stack.items[matched.stack.items.len - 1].node else null;
        var sibling: ?Sibling = null;
        if (parent) |up| {
            // Inlined in each copy of the loop, as LLVM inlines them into
            // one caller and calls them from two.
            const hash = @call(.always_inline, Recent.hashOf, .{ up, declared, id });
            const recent = &matched.recent[hash % recent_capacity];
            if (recent.generation == matched.generation and recent.hash == hash and @call(.always_inline, Recent.isAlike, .{ recent, up, declared, id })) {
                sibling = .{ .rules = &results.rules, .at = results.starts.items[recent.node], .end = results.starts.items[recent.node + 1] };
            } else {
                // A sibling that took another's rules would give the next
                // nothing the other does not, so only one that matched
                // whole takes the slot.
                recent.* = .{ .hash = hash, .generation = matched.generation, .node = node, .parent = up, .id = id, .declared = declared };
            }
        }
        try matched.matchElement(gpa, &context, element, declared, id, &results.rules, if (filtering) &matched.filter else null, if (sibling) |*found| found else null);
        if (ends[node] > node + 1) {
            try matched.stack.append(gpa, .{ .node = node });
            if (filtering) try matched.filter.push(gpa, declared, id);
        }
    }
    results.starts.appendAssumeCapacity(@intCast(results.rules.items.len));
    results.stamp = .{ .renders = core.views.items(.renders)[row], .key = core.views.items(.key)[row] };
}

/// Finds the rules of `element` again, in a view whose rules are kept, and
/// returns whether they changed. It reads no ancestor filter, so it checks
/// every entry of the buckets the element reaches that is not full. An
/// element of a view whose rules are not kept, or whose body ran since,
/// is left to `refresh`, and so is a text, which has no rules.
pub fn rematch(matched: *Matched, gpa: Allocator, core: *const Core, index: *const Index, element: tree.Element) Allocator.Error!bool {
    if (element.view >= matched.views.items.len) return false;
    const results = &matched.views.items[element.view];
    const stamp = results.stamp orelse return false;
    const views = core.views.slice();
    if (stamp.renders != views.items(.renders)[element.view] or stamp.key != views.items(.key)[element.view]) return false;
    const nodes = views.items(.tape)[element.view].nodes.slice();
    if (element.node >= nodes.len or nodes.items(.kind)[element.node] == .text) return false;

    var context: check.Context = .init(core, index);
    context.records = results.records.items;
    context.records_view = element.view;
    context.kept = matched.views.items;
    context.input = &matched.input;
    matched.found.clearRetainingCapacity();
    const generated = if (index.generated.isEmpty()) null else Tape.generatedOf(nodes, element.node);
    if (generated) |which| {
        try matchGenerated(gpa, &context, .{ .view = element.view, .node = nodes.items(.parent)[element.node] }, which, &matched.found);
    } else if (core.overlays.has_backdrop and isBackdrop(&views.items(.tape)[element.view], results.records.items, element.node)) {
        try matched.matchBackdrop(gpa, core, index, element, &matched.found);
    } else {
        context.subject = element;
        const declared = context.declaredOf(element);
        const id = if (index.ids.count() != 0) context.idOf(element) else .none;
        try matched.matchElement(gpa, &context, element, declared, id, &matched.found, null, null);
    }
    // The buckets are walked in one order, so the same rules come back in it.
    return replaceRules(gpa, results, element.node, matched.found.items);
}

/// Appends to `rules` the entries that style the pseudo-element `which` of
/// `element`, its first line or its first letter, and match it, as
/// `Typographic.match` finds them, with the rules this keeps of the views
/// that `:has()` and the sibling combinators read.
pub fn matchPseudo(
    matched: *Matched,
    gpa: Allocator,
    core: *const Core,
    index: *const Index,
    element: tree.Element,
    which: Typographic.Which,
    rules: *std.ArrayList(u32),
) Allocator.Error!void {
    var context: check.Context = .init(core, index);
    if (element.view < matched.views.items.len) {
        context.records = matched.views.items[element.view].records.items;
        context.records_view = element.view;
    }
    context.kept = matched.views.items;
    context.input = &matched.input;
    try index.typographic.match(gpa, &context, element, which, rules);
}

/// Appends to `rules` the entries that match `element`, from the buckets of
/// what it declares and the universal list. With `sibling`, what a sibling
/// that declares the same matched, it takes the shareable entries from the
/// sibling and checks only the rest.
fn matchElement(
    matched: *Matched,
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    declared: Tape.Declared,
    id: Tape.Id,
    rules: *std.ArrayList(u32),
    filter: ?*const Filter,
    sibling: ?*Sibling,
) Allocator.Error!void {
    const index = context.index;
    matched.stats.elements += 1;
    if (id != .none) try matched.matchBucket(gpa, context, element, index.bucket(&index.ids, @backingInt(id)), rules, filter, sibling);
    if (index.classes.count() != 0) {
        for (declared.classes, 0..) |class, i| {
            // A class declared twice reaches its bucket once.
            if (hasClass(declared.classes[0..i], class)) continue;
            try matched.matchBucket(gpa, context, element, index.bucket(&index.classes, @backingInt(class)), rules, filter, sibling);
        }
    }
    if (index.attributes.count() != 0) {
        for (declared.attributes, 0..) |attribute, i| {
            if (hasName(declared.attributes[0..i], attribute.name)) continue;
            try matched.matchBucket(gpa, context, element, index.bucket(&index.attributes, @backingInt(attribute.name)), rules, filter, sibling);
        }
    }
    if (declared.tag != .none and index.tags.count() != 0) try matched.matchBucket(gpa, context, element, index.bucket(&index.tags, @backingInt(declared.tag)), rules, filter, sibling);
    var states = declared.states.iterator();
    while (states.next()) |state| try matched.matchBucket(gpa, context, element, index.stateBucket(state), rules, filter, sibling);
    try matched.matchBucket(gpa, context, element, index.universalBucket(), rules, filter, sibling);
}

/// Appends to `rules` the entries that make the box `which` of `element`
/// and match it. A generated box is no element to selectors: it takes the
/// rules of its pseudo-element, matched against the element it belongs to.
fn matchGenerated(gpa: Allocator, context: *check.Context, element: tree.Element, which: Tape.Generated, rules: *std.ArrayList(u32)) Allocator.Error!void {
    try context.index.generated.match(gpa, context, element, which, rules);
}

fn hasClass(classes: []const Tape.Class, class: Tape.Class) bool {
    for (classes) |declared| {
        if (declared == class) return true;
    }
    return false;
}

fn hasName(attributes: []const Tape.Attribute, name: Tape.Attribute.Name) bool {
    for (attributes) |attribute| {
        if (attribute.name == name) return true;
    }
    return false;
}

fn matchBucket(
    matched: *Matched,
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    bucket: []const u32,
    rules: *std.ArrayList(u32),
    filter: ?*const Filter,
    sibling: ?*Sibling,
) Allocator.Error!void {
    const entries = context.index.entries;
    matched.stats.candidates += bucket.len;
    for (bucket) |entry| {
        const is_shared = if (sibling) |alike| alike.has(entry) else false;
        if (sibling != null and entries[entry].is_shareable and !entries[entry].is_full) {
            if (!is_shared) continue;
            matched.stats.shared += 1;
        } else if (!entries[entry].is_full) {
            if (filter) |ancestors| {
                if (!ancestors.mayMatch(&entries[entry])) {
                    matched.stats.rejected += 1;
                    continue;
                }
            }
            matched.stats.checks += 1;
            if (!context.matchesEntry(entry, element)) continue;
        }
        matched.stats.pairs += 1;
        try rules.append(gpa, entry);
    }
}

const testing = std.testing;
const Sheet = @import("../Sheet.zig");
const random = @import("random.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A window of the plan's views, matched against `source`.
const Fixture = struct {
    window: *TestWindow,
    sheet: Sheet,
    index: Index,
    matched: Matched = .{},

    fn init(gpa: Allocator, plan: *const random.Plan, source: [:0]const u8) !Fixture {
        const window = try gpa.create(TestWindow);
        errdefer gpa.destroy(window);
        window.* = try .init(gpa, testing.io, random.View, .{ .plan = plan, .root = 0 }, .{});
        errdefer window.deinit();
        try window.frame();
        var sheet = try Sheet.parse(gpa, source, null);
        errdefer sheet.deinit(gpa);
        var fixture: Fixture = .{ .window = window, .sheet = sheet, .index = undefined };
        fixture.index = try .init(gpa, &fixture.sheet);
        return fixture;
    }

    fn deinit(fixture: *Fixture, gpa: Allocator) void {
        fixture.matched.deinit(gpa);
        fixture.index.deinit(gpa);
        fixture.sheet.deinit(gpa);
        fixture.window.deinit();
        gpa.destroy(fixture.window);
    }

    /// Matches every view, with the index pointing at the sheet where the
    /// fixture now stands.
    fn refresh(fixture: *Fixture, gpa: Allocator) !void {
        fixture.index.sheet = &fixture.sheet;
        try fixture.matched.refresh(gpa, &fixture.window.core, &fixture.index);
    }

    /// Fails unless each element's rules are the entries that checking each
    /// against it finds, and returns how many pairs there are.
    fn expectSamePairs(fixture: *Fixture, gpa: Allocator) !u64 {
        var context: check.Context = .init(&fixture.window.core, &fixture.index);
        var expected: std.ArrayList(u32) = .empty;
        defer expected.deinit(gpa);
        var found: std.ArrayList(u32) = .empty;
        defer found.deinit(gpa);
        var pairs: u64 = 0;
        var walk: Walk = .{ .core = &fixture.window.core };
        while (walk.next()) |element| {
            expected.clearRetainingCapacity();
            for (0..fixture.index.entries.len) |entry| {
                if (context.matchesEntry(@intCast(entry), element)) try expected.append(gpa, @intCast(entry));
            }
            found.clearRetainingCapacity();
            try found.appendSlice(gpa, fixture.matched.rulesOf(element));
            std.mem.sort(u32, found.items, {}, std.sort.asc(u32));
            testing.expectEqualSlices(u32, expected.items, found.items) catch |err| {
                std.debug.print("element {d} of view {d}\n", .{ element.node, element.view });
                return err;
            };
            pairs += found.items.len;
        }
        return pairs;
    }

    /// How many pairs the kept rules hold.
    fn countPairs(fixture: *Fixture) u64 {
        var pairs: u64 = 0;
        var walk: Walk = .{ .core = &fixture.window.core };
        while (walk.next()) |element| pairs += fixture.matched.rulesOf(element).len;
        return pairs;
    }
};

/// Every element of a window that is no text, view by view.
const Walk = struct {
    core: *const Core,
    view: u32 = 0,
    node: u32 = 0,

    fn next(walk: *Walk) ?tree.Element {
        const views = walk.core.views.slice();
        while (walk.view < views.len) {
            const is_live = std.mem.findScalar(u32, walk.core.free_views.items, walk.view) == null;
            const nodes = views.items(.tape)[walk.view].nodes.slice();
            while (is_live and walk.node < nodes.len) {
                const node = walk.node;
                walk.node += 1;
                if (nodes.items(.kind)[node] != .text) return .{ .view = walk.view, .node = node };
            }
            walk.view += 1;
            walk.node = 0;
        }
        return null;
    }
};

test "matching the probe's tree finds the pairs the probe found" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{});
    defer plan.deinit(gpa);
    try testing.expect(plan.viewCount() > 100);
    // The pairs `.audit/probes/css-engine/match.zig` printed for its seed.
    const mixed = try random.mixedSheet(gpa, &plan, 1000);
    defer gpa.free(mixed);
    var fixture: Fixture = try .init(gpa, &plan, mixed);
    defer fixture.deinit(gpa);
    try fixture.refresh(gpa);
    try testing.expectEqual(55835, fixture.countPairs());
    try testing.expect(fixture.matched.stats.rejected > fixture.matched.stats.checks);

    const classes = try random.classSheet(gpa, 1000);
    defer gpa.free(classes);
    var class_fixture: Fixture = try .init(gpa, &plan, classes);
    defer class_fixture.deinit(gpa);
    try class_fixture.refresh(gpa);
    try testing.expectEqual(44891, class_fixture.countPairs());
    // Every rule is its whole key, and the filter is not kept.
    try testing.expectEqual(0, class_fixture.matched.stats.checks);
    try testing.expectEqual(0, class_fixture.matched.stats.rejected);
}

test "the index finds the pairs that checking every rule against every element finds" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 1500, .seed = 7 });
    defer plan.deinit(gpa);
    const mixed = try random.mixedSheet(gpa, &plan, 300);
    defer gpa.free(mixed);
    const classes = try random.classSheet(gpa, 300);
    defer gpa.free(classes);
    const selectors = try random.selectorSheet(gpa, 11, 300, .full);
    defer gpa.free(selectors);
    for ([_][:0]const u8{ mixed, classes, selectors }) |source| {
        var fixture: Fixture = try .init(gpa, &plan, source);
        defer fixture.deinit(gpa);
        try fixture.refresh(gpa);
        try testing.expect(try fixture.expectSamePairs(gpa) > 1000);
    }
}

test "each combinator alone finds the pairs that checking every rule finds" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 1200, .seed = 3 });
    defer plan.deinit(gpa);
    var combinators = random.Combinators.full.iterator();
    var seed: u64 = 20;
    while (combinators.next()) |combinator| : (seed += 1) {
        const source = try random.selectorSheet(gpa, seed, 200, .initOne(combinator));
        defer gpa.free(source);
        var fixture: Fixture = try .init(gpa, &plan, source);
        defer fixture.deinit(gpa);
        try fixture.refresh(gpa);
        try testing.expect(try fixture.expectSamePairs(gpa) > 100);
    }
}

test "each combinator finds what walking the probe's tree with no index finds" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 2000, .seed = 13 });
    defer plan.deinit(gpa);
    // Each combinator alone, then all four together.
    const sets = [_]random.Combinators{ .initOne(.descendant), .initOne(.child), .initOne(.next_sibling), .initOne(.subsequent_sibling), .full };
    for (sets, 40..) |allowed, seed| {
        const rules = try random.plainRules(gpa, seed, 300, allowed);
        defer gpa.free(rules);
        const source = try random.writeRules(gpa, rules);
        defer gpa.free(source);
        var fixture: Fixture = try .init(gpa, &plan, source);
        defer fixture.deinit(gpa);
        try fixture.refresh(gpa);
        // The window declares the plan's elements in its order, texts aside.
        var elements: std.ArrayList(tree.Element) = .empty;
        defer elements.deinit(gpa);
        try collect(gpa, &fixture.window.core, Core.root, &elements);
        try testing.expectEqual(plan.elements.len, elements.items.len);
        var pairs: u64 = 0;
        for (elements.items, 0..) |element, e| {
            var expected: [300]u32 = undefined;
            var len: usize = 0;
            for (rules, 0..) |*rule, r| {
                if (plan.matches(rule, @intCast(e))) {
                    expected[len] = @intCast(r);
                    len += 1;
                }
            }
            var found: [300]u32 = undefined;
            const kept = fixture.matched.rulesOf(element);
            @memcpy(found[0..kept.len], kept);
            std.mem.sort(u32, found[0..kept.len], {}, std.sort.asc(u32));
            try testing.expectEqualSlices(u32, expected[0..len], found[0..kept.len]);
            pairs += len;
        }
        try testing.expect(pairs > 100);
    }
}

/// The elements of view `index` that are no text, and those of each view it
/// mounts after its slot, which is the order of the plan.
fn collect(gpa: Allocator, core: *const Core, index: u32, out: *std.ArrayList(tree.Element)) !void {
    const nodes = core.views.items(.tape)[index].nodes.slice();
    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        switch (nodes.items(.kind)[node]) {
            .text => continue,
            .slot => {
                try out.append(gpa, .{ .view = index, .node = node });
                try collect(gpa, core, nodes.items(.payload)[node], out);
            },
            .box, .icon => try out.append(gpa, .{ .view = index, .node = node }),
        }
    }
}

test "the ancestor filter rejects rules whose ancestors are missing, across views" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 1500, .seed = 5 });
    defer plan.deinit(gpa);
    const mixed = try random.mixedSheet(gpa, &plan, 300);
    defer gpa.free(mixed);
    var fixture: Fixture = try .init(gpa, &plan, mixed);
    defer fixture.deinit(gpa);
    try testing.expect(fixture.index.has_ancestor_keys);
    try fixture.refresh(gpa);
    const stats = fixture.matched.stats;
    // A third of the rules have one compound and need no ancestor, so the
    // filter sees the rest, and rejects most of them.
    try testing.expect(stats.rejected > stats.checks);
    _ = try fixture.expectSamePairs(gpa);

    // Each view below the root starts with its ancestors in the filter.
    fixture.matched.stats = .{};
    for (1..fixture.window.core.views.len) |row| try fixture.matched.matchView(gpa, &fixture.window.core, &fixture.index, @intCast(row));
    _ = try fixture.expectSamePairs(gpa);
}

/// A view whose body declares the class `state` names, around two views
/// of its own, the second only while `state` shows it.
const Toggle = struct {
    pub const Props = struct { state: *const State };

    const State = struct { class: []const u8, shows_second: bool };

    pub fn render(_: *Toggle, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .classes = &.{Tape.Class.fromName(props.state.class)} });
        defer ui.close(root);
        _ = ui.mount(Leaf, .{ .class = "first" }, .{ .id = .named("first") });
        if (props.state.shows_second) _ = ui.mount(Leaf, .{ .class = "second" }, .{ .id = .named("second") });
    }
};

const Leaf = struct {
    pub const Props = struct { class: []const u8 };

    pub fn render(_: *Leaf, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .classes = &.{Tape.Class.fromName(props.class)} }));
    }
};

const Ui = @import("../../Ui.zig");

test "a view's rules are found again only when its body ran" {
    const gpa = testing.allocator;
    var state: Toggle.State = .{ .class = "on", .shows_second = true };
    var window: TestWindow = try .init(gpa, testing.io, Toggle, .{ .state = &state }, .{});
    defer window.deinit();
    try window.frame();
    var sheet = try Sheet.parse(gpa, ".on { } .off { } .on .first { } .second { }", null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var matched: Matched = .{};
    defer matched.deinit(gpa);
    const core = &window.core;
    try matched.refresh(gpa, core, &index);
    // The root's element and its two slots, and the element of each view.
    try testing.expectEqual(5, matched.stats.elements);
    const first: tree.Element = .{ .view = core.views.items(.tape)[0].nodes.items(.payload)[1], .node = 0 };
    try testing.expectEqualSlices(u32, &.{0}, matched.rulesOf(.{ .view = 0, .node = 0 }));
    try testing.expectEqualSlices(u32, &.{2}, matched.rulesOf(first));

    // Nothing ran, so nothing is matched.
    matched.stats = .{};
    try matched.refresh(gpa, core, &index);
    try testing.expectEqual(0, matched.stats.elements);

    // The root runs and its children do not. The root's rules change, and
    // the first view keeps its own, which invalidation will find again.
    state.class = "off";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, core.stats.views_rendered);
    try matched.refresh(gpa, core, &index);
    try testing.expectEqual(3, matched.stats.elements);
    try testing.expectEqualSlices(u32, &.{1}, matched.rulesOf(.{ .view = 0, .node = 0 }));
    try testing.expectEqualSlices(u32, &.{2}, matched.rulesOf(first));

    // The second view goes, and a view mounted again in its row is matched.
    state.shows_second = false;
    window.invalidate();
    try window.frame();
    try matched.refresh(gpa, core, &index);
    state.shows_second = true;
    window.invalidate();
    try window.frame();
    matched.stats = .{};
    try matched.refresh(gpa, core, &index);
    try testing.expectEqual(4, matched.stats.elements);
    const second: tree.Element = .{ .view = core.views.items(.tape)[0].nodes.items(.payload)[2], .node = 0 };
    try testing.expectEqualSlices(u32, &.{3}, matched.rulesOf(second));
}

test "a warm frame allocates nothing while a sheet matches" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var plan: random.Plan = try .init(testing.allocator, .{ .elements = 600, .seed = 9 });
    defer plan.deinit(testing.allocator);
    const source = try random.selectorSheet(testing.allocator, 4, 120, .full);
    defer testing.allocator.free(source);
    var fixture: Fixture = try .init(gpa, &plan, source);
    defer fixture.deinit(gpa);
    try fixture.refresh(gpa);
    fixture.window.invalidate();
    try fixture.window.frame();
    try fixture.refresh(gpa);

    const allocations = failing.allocations;
    fixture.window.invalidate();
    try fixture.window.frame();
    fixture.matched.stats = .{};
    try fixture.refresh(gpa);
    try testing.expectEqual(allocations, failing.allocations);
    // The root ran, so its elements were matched again.
    try testing.expect(fixture.matched.stats.elements > 0);
    try testing.expect(fixture.matched.stats.pairs > 0);
}

/// A list of alike items, of which the sixth holds a `.y`, the seventh has
/// a second class and the eighth an attribute, under a parent with an
/// item of its own.
const Alike = struct {
    pub const Props = struct {};

    pub fn render(_: *Alike, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .classes = &.{.named("list")} });
        defer ui.close(list);
        for (0..9) |i| {
            const item = ui.open(.{
                .classes = if (i == 6) &.{ .named("item"), .named("x") } else &.{.named("item")},
                .attributes = if (i == 7) &.{.{ .name = .named("data-k"), .value = "v" }} else &.{},
            });
            defer ui.close(item);
            if (i == 5) ui.close(ui.open(.{ .classes = &.{.named("y")} }));
        }
    }
};

test "an item takes the rules a sibling that declares the same matched, but for those that read its place, its siblings or what is inside it" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Alike, .{}, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    var sheet = try Sheet.parse(gpa,
        \\.item { color: red } .list > .item { color: red } .list .item:is(.item, .z) { color: red }
        \\.item:first-child { color: red } .item:last-child { color: red } .item:nth-child(2n+1) { color: red }
        \\.item:nth-last-child(3) { color: red } .item:only-child { color: red } .item:nth-of-type(2) { color: red }
        \\.item + .item { color: red } .x ~ .item { color: red } .y + .item { color: red }
        \\.item:empty { color: red } .item:has(.y) { color: red } .item:not(:first-child) { color: red }
        \\.item:not(.x) { color: red } [data-k="v"] { color: red } .item:where(:nth-child(3)) { color: red }
    , null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var matched: Matched = .{};
    defer matched.deinit(gpa);
    try matched.refresh(gpa, core, &index);
    // The six plain items after the first take `.list > .item`, `:is()`
    // and `:not(.x)` from it, and check the rest. The one that holds a `.y`
    // is one of them, since no shareable entry reads what is inside.
    try testing.expectEqual(6 * 3, matched.stats.shared);

    var context: check.Context = .init(core, &index);
    var expected: std.ArrayList(u32) = .empty;
    defer expected.deinit(gpa);
    var found: std.ArrayList(u32) = .empty;
    defer found.deinit(gpa);
    var walk: Walk = .{ .core = core };
    while (walk.next()) |element| {
        expected.clearRetainingCapacity();
        for (0..index.entries.len) |entry| {
            if (context.matchesEntry(@intCast(entry), element)) try expected.append(gpa, @intCast(entry));
        }
        found.clearRetainingCapacity();
        try found.appendSlice(gpa, matched.rulesOf(element));
        std.mem.sort(u32, found.items, {}, std.sort.asc(u32));
        testing.expectEqualSlices(u32, expected.items, found.items) catch |err| {
            std.debug.print("element {d} of view {d}\n", .{ element.node, element.view });
            return err;
        };
    }
}
