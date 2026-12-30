//! Invalidation sets, as Blink's `RuleInvalidationData` builds them: for each
//! feature a selector reads, such as a class, an id or a state, where a change
//! of it on an element can make a rule match or stop matching, and the
//! subjects it can restyle. Reaches compose as WebKit's `MatchElement`
//! relations do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Index = @import("../match/Index.zig");
const Input = @import("../match/Input.zig");
const check = @import("../match/check.zig");
const Sheet = @import("../Sheet.zig");
const selector = @import("../selector.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Sets = @This();

/// The set of each feature that any selector reads.
features: std.hash_map.Auto(Feature, Set),
/// The keys of every reach, each reach's in one run, sorted.
keys: []const Feature,
/// The compounds with a `:has()` that each set names, in one run a set.
anchored: []const Anchored,
/// For each user action pseudo-class, the elements whose state any rule
/// reads, by a key of the compounds that hold it.
anchors: std.EnumArray(Input.State, Targets),
/// The user action pseudo-classes that have a set: those some selector
/// reads outside the subject compounds that leave them to the cascade.
read_states: Input.States,
/// Whether a selector reads `:empty`, which a text that an element gains or
/// loses changes.
reads_empty: bool,

/// Something an element can change that a selector reads.
pub const Feature = struct {
    kind: Kind,
    /// For an id, a class, an attribute or a tag, the atom `Index.Prepared`
    /// holds. For a state, the state's backing integer. Zero for
    /// `universal` and `inside`.
    atom: u64,

    pub const Kind = enum(u8) { id, class, attribute, tag, state, user_state, universal, inside };

    pub const universal: Feature = .{ .kind = .universal, .atom = 0 };
    /// What an element holds, which changes as a child comes or goes and which
    /// `:has()` reads.
    pub const inside: Feature = .{ .kind = .inside, .atom = 0 };

    pub fn userState(state: Input.State) Feature {
        return .{ .kind = .user_state, .atom = @backingInt(state) };
    }

    pub fn declaredState(state: Tape.Selectable.State) Feature {
        return .{ .kind = .state, .atom = @backingInt(state) };
    }

    fn order(a: Feature, b: Feature) std.math.Order {
        if (a.kind != b.kind) return std.math.order(@backingInt(a.kind), @backingInt(b.kind));
        return std.math.order(a.atom, b.atom);
    }

    fn lessThan(_: void, a: Feature, b: Feature) bool {
        return order(a, b) == .lt;
    }
};

/// The subjects a reach can restyle: every element, or those with one of
/// its keys, a run of `keys`.
pub const Targets = struct {
    is_all: bool = false,
    keys: Sheet.Range = .empty,

    pub fn isEmpty(targets: Targets) bool {
        return !targets.is_all and targets.keys.len() == 0;
    }
};

/// Where a change of one feature on an element reaches.
pub const Set = struct {
    is_self: bool = false,
    descendants: Targets = .{},
    siblings: Targets = .{},
    sibling_descendants: Targets = .{},
    everywhere: Targets = .{},
    /// The compounds whose `:has()` reads the feature, a run of
    /// `Sets.anchored`.
    anchored: Sheet.Range = .empty,
    /// Whether it reaches past what is inside the element and its siblings.
    is_wide: bool = false,
};

/// A compound with a `:has()`. A change inside the argument reaches the
/// elements the compound may match, which are around the change, and from
/// each the subjects.
pub const Anchored = struct {
    anchors: Targets,
    /// Whether the argument is of the siblings after an anchor and of what
    /// they hold, and not of what the anchor holds.
    is_beside: bool,
    /// Where the subjects stand to an anchor.
    reach: Reach,
    subjects: Targets,
};

/// How the element that matches one compound stands to the subject of its
/// selector.
pub const Reach = enum(u8) {
    self,
    descendants,
    siblings,
    sibling_descendants,
    everywhere,
    /// Out to the element that the `:has()` being gathered is of, and from
    /// there to the subject.
    anchored,

    /// Where `inner`, which leads from an element to one that matches a
    /// compound, and then `outer`, from there to the subject, lead.
    pub fn then(inner: Reach, outer: Reach) Reach {
        if (inner == .everywhere or outer == .everywhere) return .everywhere;
        if (inner == .self) return outer;
        // What stands outside the argument may be anywhere to its anchor.
        if (outer == .anchored) return .everywhere;
        return switch (inner) {
            .descendants, .sibling_descendants => inner,
            .siblings => switch (outer) {
                .self, .siblings => .siblings,
                .descendants, .sibling_descendants => .sibling_descendants,
                .everywhere, .anchored => unreachable,
            },
            .self, .everywhere, .anchored => unreachable,
        };
    }

    /// Where a combinator leads from the compound on its left to the one on
    /// its right.
    fn of(combinator: selector.Combinator) Reach {
        return switch (combinator) {
            .descendant, .child, .column => .descendants,
            .next_sibling, .subsequent_sibling => .siblings,
        };
    }
};

pub fn init(gpa: Allocator, index: *const Index) Allocator.Error!Sets {
    var builder: Builder = .{ .gpa = gpa, .index = index };
    defer builder.deinit();
    for (index.entries[0..index.first_position_try]) |entry| try builder.addEntry(entry);
    return builder.finish();
}

pub fn deinit(sets: *Sets, gpa: Allocator) void {
    sets.features.deinit(gpa);
    gpa.free(sets.keys);
    gpa.free(sets.anchored);
    sets.* = undefined;
}

/// The set of `feature`, or null when no selector reads it.
pub fn get(sets: *const Sets, feature: Feature) ?*const Set {
    return sets.features.getPtr(feature);
}

/// Whether some selector reads `state` where a change of it must match
/// again, outside the subject compounds that leave it to the cascade.
pub fn readsState(sets: *const Sets, state: Input.State) bool {
    return sets.read_states.contains(state);
}

/// Appends to `out` the elements that a change of `feature` on `element`
/// can restyle. An element may come more than once.
pub fn collect(
    sets: *const Sets,
    gpa: Allocator,
    core: *const Core,
    feature: Feature,
    element: tree.Element,
    out: *std.ArrayList(tree.Element),
) Allocator.Error!void {
    const set = sets.get(feature) orelse return;
    if (set.is_self) try out.append(gpa, element);
    if (!set.descendants.isEmpty()) try sets.collectInside(gpa, core, set.descendants, element, out);
    if (!set.siblings.isEmpty() or !set.sibling_descendants.isEmpty()) try sets.collectBeside(gpa, core, set.siblings, set.sibling_descendants, element, out);
    if (set.is_wide) try sets.collectWide(gpa, core, set, element, out);
}

/// Appends the siblings of `element` that `siblings` names and the elements
/// inside its siblings that `inside` names.
inline fn collectBeside(sets: *const Sets, gpa: Allocator, core: *const Core, siblings: Targets, inside: Targets, element: tree.Element, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    const tape = &core.views.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const up = tree.parentNode(tape, nodes.items(.parent), element.node);
    // The first element of a view is the only child of its slot.
    if (up == element.node) return;
    const ends = nodes.items(.end);
    var at = up + 1;
    while (at < ends[up]) : (at = tree.nodeAfter(tape, ends, at)) {
        if (at == element.node or nodes.items(.kind)[at] == .text or tree.isAnonymous(tape, at)) continue;
        const sibling: tree.Element = .{ .view = element.view, .node = at };
        if (sets.passes(core, siblings, sibling)) try out.append(gpa, sibling);
        if (!inside.isEmpty()) try sets.collectInside(gpa, core, inside, sibling, out);
    }
}

/// Appends what `set`, of a change on `element`, names around the element.
pub noinline fn collectWide(sets: *const Sets, gpa: Allocator, core: *const Core, set: *const Set, element: tree.Element, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    if (!set.everywhere.isEmpty()) try sets.collectView(gpa, core, set.everywhere, Core.root, out);
    for (sets.anchored[set.anchored.start..set.anchored.end]) |*anchored| {
        var outermost: ?tree.Element = null;
        var next: ?tree.Element = element;
        while (next) |at| {
            next = tree.parent(core, at);
            if (anchored.is_beside) {
                var before = tree.previousSibling(core, at);
                while (before) |sibling| : (before = tree.previousSibling(core, sibling)) {
                    if (sets.passes(core, anchored.anchors, sibling)) try sets.collectFrom(gpa, core, anchored, sibling, out);
                }
            } else if (next) |up| {
                if (!sets.passes(core, anchored.anchors, up)) continue;
                // What is inside one is inside each around it.
                if (anchored.reach == .descendants) outermost = up else try sets.collectFrom(gpa, core, anchored, up, out);
            }
        }
        if (outermost) |anchor| try sets.collectFrom(gpa, core, anchored, anchor, out);
    }
}

/// Appends the subjects of `anchored` that `anchor` leads to.
fn collectFrom(sets: *const Sets, gpa: Allocator, core: *const Core, anchored: *const Anchored, anchor: tree.Element, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    switch (anchored.reach) {
        .self => if (sets.passes(core, anchored.subjects, anchor)) try out.append(gpa, anchor),
        .descendants => try sets.collectInside(gpa, core, anchored.subjects, anchor, out),
        .siblings => try sets.collectBeside(gpa, core, anchored.subjects, .{}, anchor, out),
        .sibling_descendants => try sets.collectBeside(gpa, core, .{}, anchored.subjects, anchor, out),
        .everywhere, .anchored => unreachable,
    }
}

/// Appends the elements inside `element`, across views, that `targets`
/// names.
pub fn collectInside(sets: *const Sets, gpa: Allocator, core: *const Core, targets: Targets, element: tree.Element, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    const nodes = core.views.items(.tape)[element.view].nodes.slice();
    if (nodes.items(.kind)[element.node] == .slot) {
        return sets.collectView(gpa, core, targets, nodes.items(.payload)[element.node], out);
    }
    try sets.collectRange(gpa, core, targets, element.view, element.node + 1, nodes.items(.end)[element.node], out);
}

fn collectRange(sets: *const Sets, gpa: Allocator, core: *const Core, targets: Targets, view: u32, start: u32, end: u32, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    const nodes = core.views.items(.tape)[view].nodes.slice();
    const kinds = nodes.items(.kind);
    for (start..end) |i| {
        const node: u32 = @intCast(i);
        if (kinds[node] == .text) continue;
        const element: tree.Element = .{ .view = view, .node = node };
        if (sets.passes(core, targets, element)) try out.append(gpa, element);
        if (kinds[node] == .slot) try sets.collectView(gpa, core, targets, nodes.items(.payload)[node], out);
    }
}

/// Appends the elements of view `view`, and of the views inside it, that
/// `targets` names.
pub fn collectView(sets: *const Sets, gpa: Allocator, core: *const Core, targets: Targets, view: u32, out: *std.ArrayList(tree.Element)) Allocator.Error!void {
    try sets.collectRange(gpa, core, targets, view, 0, @intCast(core.views.items(.tape)[view].nodes.len), out);
}

/// Whether `targets` names `element`.
pub fn passes(sets: *const Sets, core: *const Core, targets: Targets, element: tree.Element) bool {
    if (targets.is_all) return true;
    const keys = sets.keys[targets.keys.start..targets.keys.end];
    if (keys.len == 0) return false;
    const declared = tree.declaredBy(core, element);
    if (keys[0].kind == .id) {
        if (hasKey(keys, .{ .kind = .id, .atom = @backingInt(idOf(core, element)) })) return true;
    }
    for (declared.classes) |class| {
        if (hasKey(keys, .{ .kind = .class, .atom = @backingInt(class) })) return true;
    }
    for (declared.attributes) |attribute| {
        if (hasKey(keys, .{ .kind = .attribute, .atom = @backingInt(attribute.name) })) return true;
    }
    return declared.tag != .none and hasKey(keys, .{ .kind = .tag, .atom = @backingInt(declared.tag) });
}

fn hasKey(keys: []const Feature, key: Feature) bool {
    return std.sort.binarySearch(Feature, keys, key, Feature.order) != null;
}

/// The `Tape.Id` `element` was declared with, or `none`.
pub fn idOf(core: *const Core, element: tree.Element) Tape.Id {
    const nodes = core.views.items(.tape)[element.view].nodes.slice();
    const keys = nodes.items(.key);
    const up = nodes.items(.parent)[element.node];
    const parent_key = if (up != element.node) keys[up] else core.views.items(.key)[element.view];
    return check.idFromKey(keys[element.node], parent_key);
}

const Builder = struct {
    gpa: Allocator,
    index: *const Index,
    found: std.array_hash_map.Auto(Feature, Gathered) = .empty,
    anchors: [Input.States.len]Gathered.Keys = @splat(.{}),
    reads_empty: bool = false,
    /// The compound whose `:has()` is visited, for `Reach.anchored`.
    anchor: Anchor = undefined,
    /// The keys of each `Key.several`, in one run.
    several: std.ArrayList(Feature) = .empty,
    /// What `keysOfList` found for each list, by its first part.
    list_keys: std.hash_map.Auto(u32, ?Sheet.Range) = .empty,
    /// In a sheet with an `Index.recall`, the lists gathered for the entry,
    /// each once for each way it stands to the entry's subject.
    visited: std.hash_map.Auto(Visited, void) = .empty,

    const Visited = struct { at: u32, reach: Reach, key: Key, anchor: ?Anchor };

    const Anchor = struct { key: Key, is_beside: bool, reach: Reach };

    /// The keys an element that matches a compound has.
    const Key = union(enum) {
        /// None that every such element has.
        any,
        one: Feature,
        /// One of a run of `several`.
        several: Sheet.Range,
    };

    /// What a feature's set has gathered.
    const Gathered = struct {
        is_self: bool = false,
        /// By `Reach`, past `self`.
        reaches: [4]Keys = @splat(.{}),
        /// The subjects from each compound whose `:has()` reads the feature.
        anchored: std.array_hash_map.Auto(Anchor, Keys) = .empty,

        const Keys = struct {
            is_all: bool = false,
            keys: std.ArrayList(Feature) = .empty,

            fn add(keys: *Keys, b: *const Builder, key: Key) Allocator.Error!void {
                if (keys.is_all) return;
                switch (key) {
                    .any => {
                        keys.is_all = true;
                        keys.keys.clearAndFree(b.gpa);
                    },
                    .one => |feature| try keys.keys.append(b.gpa, feature),
                    .several => |run| try keys.keys.appendSlice(b.gpa, b.several.items[run.start..run.end]),
                }
            }
        };
    };

    fn deinit(b: *Builder) void {
        for (b.found.values()) |*gathered| {
            for (&gathered.reaches) |*keys| keys.keys.deinit(b.gpa);
            for (gathered.anchored.values()) |*keys| keys.keys.deinit(b.gpa);
            gathered.anchored.deinit(b.gpa);
        }
        b.found.deinit(b.gpa);
        for (&b.anchors) |*keys| keys.keys.deinit(b.gpa);
        b.several.deinit(b.gpa);
        b.list_keys.deinit(b.gpa);
        b.visited.deinit(b.gpa);
    }

    fn addEntry(b: *Builder, entry: Index.Entry) Allocator.Error!void {
        b.visited.clearRetainingCapacity();
        const complex = b.index.complexes[entry.selector];
        if (complex.is_never) return;
        const target = try b.keyOf(b.index.compounds[complex.compounds.end - 1], entry.rule);
        try b.visitComplex(entry.selector, entry.rule, .self, target, .{ .is_entry = true, .key = .any });
        // A rule inside `@scope` matches under a scoping root and above its
        // limits, each the subject or an ancestor of it (css-cascade-6
        // §scope-limits), and the roots of an inner scope in the outer one.
        var at = b.index.scopeOf(entry.rule);
        while (at != Index.none) : (at = b.index.scopes[at].outer) {
            const scoped = b.index.scopes[at];
            for ([_]Sheet.Range{ scoped.start, scoped.limit }) |list| {
                var part = list.start;
                while (part < list.end) : (part = b.index.sheet.selectors[part].complex.end) {
                    for ([_]Reach{ .self, .descendants }) |outer| try b.visitComplex(part, scoped.rule, outer, target, .{ .is_entry = false, .key = .any });
                }
            }
        }
    }

    /// How a complex selector is visited: whether it is an entry's own,
    /// and the key of the compound around it that its subject compound is
    /// matched against the same element as. `is_argument` holds for one of
    /// the list of a `:has()`, each of whose compounds stands inside or
    /// beside the anchor.
    const Visit = struct { is_entry: bool, key: Key, is_argument: bool = false };

    /// Gathers the features of the complex selector at part `part`, of
    /// style rule `rule`, whose subject stands to the entry's subject as
    /// `outer` says. `target` is the key of the entry's subject.
    fn visitComplex(b: *Builder, part: u32, rule: u32, outer: Reach, target: Key, visit: Visit) Allocator.Error!void {
        const complex = b.index.complexes[part];
        if (complex.is_never) return;
        const compounds = b.index.compounds;
        const is_relative = b.index.isRelative(part);
        const first = complex.compounds.start + @intFromBool(is_relative and complex.lead != .parent);
        const last = complex.compounds.end - 1;
        var k = first;
        while (k <= last) : (k += 1) {
            const reach = if (visit.is_argument) outer else within(compounds[k + 1 .. last + 1]).then(outer);
            const is_subject = k == last;
            try b.visitCompound(compounds[k], rule, reach, target, .{
                .is_entry = visit.is_entry and is_subject,
                .key = if (is_subject) visit.key else .any,
            });
        }
        // The rule around a nested rule matches what stands left of its
        // first compound, through that compound's combinator.
        if (is_relative) {
            const reach = Reach.of(compounds[first].combinator).then(within(compounds[first + 1 .. last + 1])).then(outer);
            try b.visitNesting(rule, reach, target, .any);
        }
    }

    /// Where the compounds `right` lead from the compound left of them to
    /// the last of them, through their combinators.
    fn within(right: []const Index.Compound) Reach {
        var reach: Reach = .self;
        for (right) |compound| reach = reach.then(Reach.of(compound.combinator));
        return reach;
    }

    /// Gathers the features of one compound. `visit.is_entry` holds for an
    /// entry's subject compound, whose user action pseudo-classes the
    /// cascade decides.
    fn visitCompound(b: *Builder, compound: Index.Compound, rule: u32, reach: Reach, target: Key, visit: Visit) Allocator.Error!void {
        const own_key = try b.keyOf(compound, rule);
        const key = if (own_key == .any) visit.key else own_key;
        var i = compound.start;
        while (i < compound.end) {
            const prepared = b.index.prepared[i];
            switch (prepared.tested()) {
                .id => try b.add(.{ .kind = .id, .atom = prepared.atom }, reach, target),
                .class => try b.add(.{ .kind = .class, .atom = prepared.atom }, reach, target),
                .attribute => try b.add(.{ .kind = .attribute, .atom = prepared.atom }, reach, target),
                .tag => try b.add(.{ .kind = .tag, .atom = prepared.atom }, reach, target),
                .state, .not_state => try b.add(.declaredState(prepared.state), reach, target),
                .user_state => {
                    try b.anchors[@backingInt(prepared.user_state)].add(b, key);
                    if (!visit.is_entry) try b.add(.userState(prepared.user_state), reach, target);
                },
                .pseudo => try b.visitPseudo(i, rule, reach, target, key),
                .nesting => try b.visitNesting(rule, reach, target, key),
                .any, .never, .namespaced, .recalled => {},
            }
            i = prepared.next;
        }
        // An element that matches one with a key brings the key's feature.
        if (own_key == .any) try b.add(.universal, reach, target);
    }

    fn visitPseudo(b: *Builder, i: u32, rule: u32, reach: Reach, target: Key, key: Key) Allocator.Error!void {
        const pseudo = b.index.sheet.selectors[i].pseudo_class;
        const arguments: Sheet.Range = .{ .start = i + 1, .end = pseudo.end };
        switch (pseudo.kind) {
            .is, .where, .not => try b.visitList(arguments, rule, reach, target, key),
            // The elements that match `S` count toward the place of every
            // sibling.
            .nth_child, .nth_last_child => if (arguments.len() != 0) {
                try b.visitList(arguments, rule, reach, target, key);
                try b.visitList(arguments, rule, Reach.siblings.then(reach), target, .any);
            },
            .has => try b.visitHas(arguments, rule, reach, target, key),
            // The language and the direction come from the element or the
            // nearest one around it that declares them.
            .lang, .dir => {
                const name: Tape.Attribute.Name = .fromName(if (pseudo.kind == .lang) "lang" else "dir");
                const feature: Feature = .{ .kind = .attribute, .atom = @backingInt(name) };
                try b.add(feature, reach, target);
                try b.add(feature, Reach.descendants.then(reach), target);
            },
            .user_valid, .user_invalid => {
                try b.add(.declaredState(.interacted), reach, target);
                try b.add(.declaredState(.invalid), reach, target);
            },
            .target_within => try b.add(.declaredState(.target), .everywhere, target),
            .empty => b.reads_empty = true,
            else => {},
        }
    }

    /// Gathers the features of `range`, the argument of a `:has()` of a
    /// compound that `reach` leads from to the entry's subject and whose key
    /// is `key`.
    fn visitHas(b: *Builder, range: Sheet.Range, rule: u32, reach: Reach, target: Key, key: Key) Allocator.Error!void {
        // `&` may bring one into the argument of another.
        if (reach == .everywhere or reach == .anchored) {
            try b.add(.inside, .everywhere, target);
            return b.visitList(range, rule, .everywhere, target, .any);
        }
        const parts = b.index.sheet.selectors;
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) {
            const complex = b.index.complexes[at];
            if (complex.is_never) continue;
            const lead = b.index.compounds[complex.compounds.start].combinator;
            b.anchor = .{ .key = key, .is_beside = Reach.of(lead) == .siblings, .reach = reach };
            try b.add(.inside, .anchored, target);
            try b.visitComplex(at, rule, .anchored, target, .{ .is_entry = false, .key = .any, .is_argument = true });
        }
    }

    /// Gathers the features of each complex selector of the list in
    /// `range`.
    fn visitList(b: *Builder, range: Sheet.Range, rule: u32, reach: Reach, target: Key, key: Key) Allocator.Error!void {
        if (b.index.recall != null) {
            const visited: Visited = .{ .at = range.start, .reach = reach, .key = key, .anchor = if (reach == .anchored) b.anchor else null };
            if ((try b.visited.getOrPut(b.gpa, visited)).found_existing) return;
        }
        const parts = b.index.sheet.selectors;
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) try b.visitComplex(at, rule, reach, target, .{ .is_entry = false, .key = key });
    }

    /// Gathers the features of what `&` in rule `rule` stands for: the
    /// selectors of the style rule around it, or at the top, `:scope`,
    /// which only where an element stands decides. `key` is the key of the
    /// compound the `&` is in.
    fn visitNesting(b: *Builder, rule: u32, reach: Reach, target: Key, key: Key) Allocator.Error!void {
        const parent = b.index.parents[rule];
        if (parent == Index.none) return b.add(.universal, reach, target);
        try b.visitList(b.index.sheet.rules[parent].selectors, parent, reach, target, key);
    }

    fn add(b: *Builder, feature: Feature, reach: Reach, target: Key) Allocator.Error!void {
        const result = try b.found.getOrPut(b.gpa, feature);
        if (!result.found_existing) result.value_ptr.* = .{};
        switch (reach) {
            .self => result.value_ptr.is_self = true,
            .anchored => {
                const found = try result.value_ptr.anchored.getOrPutValue(b.gpa, b.anchor, .{});
                try found.value_ptr.add(b, target);
            },
            else => try result.value_ptr.reaches[@backingInt(reach) - 1].add(b, target),
        }
    }

    /// The key an element that matches `compound`, of style rule `rule`, has,
    /// as `Index` files entries: an id before a class before an attribute's
    /// name before a tag. One with none of these takes the keys of the first
    /// `:is()`, `:where()` or `&` each of whose selectors has one.
    fn keyOf(b: *Builder, compound: Index.Compound, rule: u32) Allocator.Error!Key {
        if (b.ownKeyOf(compound)) |own| return .{ .one = own };
        var i = compound.start;
        while (i < compound.end) : (i = b.index.prepared[i].next) switch (b.index.prepared[i].tested()) {
            .pseudo => {
                const pseudo = b.index.sheet.selectors[i].pseudo_class;
                switch (pseudo.kind) {
                    .is, .where => if (try b.keysOfList(.{ .start = i + 1, .end = pseudo.end }, rule)) |run| return .{ .several = run },
                    else => {},
                }
            },
            .nesting => {
                const parent = b.index.parents[rule];
                if (parent == Index.none) continue;
                if (try b.keysOfList(b.index.sheet.rules[parent].selectors, parent)) |run| return .{ .several = run };
            },
            else => {},
        };
        return .any;
    }

    /// The run of `several` with the keys of the complex selectors of the
    /// list in `range`, each once, or null when one that can match has none
    /// or when none can match.
    fn keysOfList(b: *Builder, range: Sheet.Range, rule: u32) Allocator.Error!?Sheet.Range {
        if (b.list_keys.get(range.start)) |known| return known;
        var keys: std.array_hash_map.Auto(Feature, void) = .empty;
        defer keys.deinit(b.gpa);
        const parts = b.index.sheet.selectors;
        var at = range.start;
        const has_keys = while (at < range.end) : (at = parts[at].complex.end) {
            const complex = b.index.complexes[at];
            if (complex.is_never) continue;
            switch (try b.keyOf(b.index.compounds[complex.compounds.end - 1], rule)) {
                .any => break false,
                .one => |own| try keys.put(b.gpa, own, {}),
                .several => |run| {
                    try keys.ensureUnusedCapacity(b.gpa, run.len());
                    for (b.several.items[run.start..run.end]) |key| keys.putAssumeCapacity(key, {});
                },
            }
        } else keys.count() != 0;
        const run: ?Sheet.Range = if (has_keys) .{ .start = @intCast(b.several.items.len), .end = @intCast(b.several.items.len + keys.count()) } else null;
        if (has_keys) try b.several.appendSlice(b.gpa, keys.keys());
        try b.list_keys.put(b.gpa, range.start, run);
        return run;
    }

    /// The best key among the simple selectors of `compound`, or null.
    fn ownKeyOf(b: *const Builder, compound: Index.Compound) ?Feature {
        var best: ?Feature = null;
        var i = compound.start;
        while (i < compound.end) : (i = b.index.prepared[i].next) {
            const prepared = b.index.prepared[i];
            const candidate: Feature = switch (prepared.kind) {
                .id => .{ .kind = .id, .atom = prepared.atom },
                .class => .{ .kind = .class, .atom = prepared.atom },
                .attribute => .{ .kind = .attribute, .atom = prepared.atom },
                .tag => .{ .kind = .tag, .atom = prepared.atom },
                else => continue,
            };
            if (best == null or @backingInt(candidate.kind) < @backingInt(best.?.kind)) best = candidate;
        }
        return best;
    }

    fn finish(b: *Builder) Allocator.Error!Sets {
        const gpa = b.gpa;
        var keys: std.ArrayList(Feature) = .empty;
        errdefer keys.deinit(gpa);
        var anchored: std.ArrayList(Anchored) = .empty;
        errdefer anchored.deinit(gpa);
        var features: std.hash_map.Auto(Feature, Set) = .empty;
        errdefer features.deinit(gpa);
        try features.ensureTotalCapacity(gpa, @intCast(b.found.count()));
        for (b.found.keys(), b.found.values()) |feature, *gathered| {
            var set: Set = .{ .is_self = gathered.is_self };
            set.descendants = try settle(gpa, &keys, &gathered.reaches[0]);
            set.siblings = try settle(gpa, &keys, &gathered.reaches[1]);
            set.sibling_descendants = try settle(gpa, &keys, &gathered.reaches[2]);
            set.everywhere = try settle(gpa, &keys, &gathered.reaches[3]);
            set.anchored.start = @intCast(anchored.items.len);
            for (gathered.anchored.keys(), gathered.anchored.values()) |anchor, *subjects| {
                var own: Gathered.Keys = .{};
                defer own.keys.deinit(gpa);
                try own.add(b, anchor.key);
                try anchored.append(gpa, .{
                    .anchors = try settle(gpa, &keys, &own),
                    .is_beside = anchor.is_beside,
                    .reach = anchor.reach,
                    .subjects = try settle(gpa, &keys, subjects),
                });
            }
            set.anchored.end = @intCast(anchored.items.len);
            set.is_wide = !set.everywhere.isEmpty() or set.anchored.len() != 0;
            features.putAssumeCapacity(feature, set);
        }
        var anchors: std.EnumArray(Input.State, Targets) = .initUndefined();
        var read_states: Input.States = .empty;
        for (std.enums.values(Input.State)) |state| {
            anchors.set(state, try settle(gpa, &keys, &b.anchors[@backingInt(state)]));
            read_states.setPresent(state, features.contains(.userState(state)));
        }
        const anchored_list = try anchored.toOwnedSlice(gpa);
        errdefer gpa.free(anchored_list);
        return .{ .features = features, .keys = try keys.toOwnedSlice(gpa), .anchored = anchored_list, .anchors = anchors, .read_states = read_states, .reads_empty = b.reads_empty };
    }

    /// Moves the keys `gathered` holds into `keys`, sorted and each once.
    fn settle(gpa: Allocator, keys: *std.ArrayList(Feature), gathered: *Gathered.Keys) Allocator.Error!Targets {
        if (gathered.is_all) return .{ .is_all = true };
        const items = gathered.keys.items;
        std.mem.sortUnstable(Feature, items, {}, Feature.lessThan);
        const start: u32 = @intCast(keys.items.len);
        for (items, 0..) |key, i| {
            if (i > 0 and std.meta.eql(items[i - 1], key)) continue;
            try keys.append(gpa, key);
        }
        return .{ .keys = .{ .start = start, .end = @intCast(keys.items.len) } };
    }
};

const testing = std.testing;
const Matched = @import("../match/Matched.zig");
const random = @import("../match/random.zig");
const TestWindow = @import("../../testing.zig").Window;

test "a selector's compounds reach where their combinators put them" {
    const source =
        \\.a .b > .c { }
        \\.d + .e { }
        \\.f ~ .g .h { }
        \\.i:not(.j) { }
        \\:is(.k .l) .m { }
        \\.n:has(.o) .p { }
        \\:nth-child(2 of .q) { }
        \\.r { & > .s { } .t { } }
        \\.u:hover .v, .w:hover { }
        \\* > .x { }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    var sets: Sets = try .init(testing.allocator, &index);
    defer sets.deinit(testing.allocator);
    const keyed = struct {
        fn class(name: []const u8) Feature {
            return .{ .kind = .class, .atom = @backingInt(Tape.Class.fromName(name)) };
        }

        fn names(of: *const Sets, targets: Targets) []const Feature {
            return of.keys[targets.keys.start..targets.keys.end];
        }
    };
    const class = keyed.class;
    const expect_keys = struct {
        fn expect(expected: []const Feature, found: []const Feature) !void {
            var sorted: [8]Feature = undefined;
            @memcpy(sorted[0..expected.len], expected);
            std.mem.sortUnstable(Feature, sorted[0..expected.len], {}, Feature.lessThan);
            try testing.expectEqualSlices(Feature, sorted[0..expected.len], found);
        }
    }.expect;
    const c = class("c");

    try testing.expect(sets.get(class("c")).?.is_self);
    try testing.expectEqualSlices(Feature, &.{c}, keyed.names(&sets, sets.get(class("a")).?.descendants));
    try testing.expectEqualSlices(Feature, &.{c}, keyed.names(&sets, sets.get(class("b")).?.descendants));
    try testing.expect(!sets.get(class("a")).?.is_self);
    try testing.expectEqualSlices(Feature, &.{class("e")}, keyed.names(&sets, sets.get(class("d")).?.siblings));
    try testing.expectEqualSlices(Feature, &.{class("h")}, keyed.names(&sets, sets.get(class("f")).?.sibling_descendants));
    try testing.expectEqualSlices(Feature, &.{class("h")}, keyed.names(&sets, sets.get(class("g")).?.descendants));
    // An argument of `:not()` stands where its compound does.
    try testing.expect(sets.get(class("j")).?.is_self);
    try testing.expectEqualSlices(Feature, &.{class("m")}, keyed.names(&sets, sets.get(class("k")).?.descendants));
    try testing.expectEqualSlices(Feature, &.{class("m")}, keyed.names(&sets, sets.get(class("l")).?.descendants));
    // `:has()` reaches out to its anchors, and from each to the subjects.
    const o = sets.get(class("o")).?;
    try testing.expect(o.everywhere.isEmpty());
    try testing.expectEqual(1, o.anchored.len());
    const n = sets.anchored[o.anchored.start];
    try testing.expectEqualSlices(Feature, &.{class("n")}, keyed.names(&sets, n.anchors));
    try testing.expectEqualSlices(Feature, &.{class("p")}, keyed.names(&sets, n.subjects));
    try testing.expectEqual(Reach.descendants, n.reach);
    try testing.expect(!n.is_beside);
    // An element of `S` moves the place of each sibling, and of itself.
    try testing.expect(sets.get(class("q")).?.is_self);
    try testing.expect(sets.get(class("q")).?.siblings.is_all);
    // A nested rule's `&` reaches as the rule around it.
    const r = sets.get(class("r")).?;
    try expect_keys(&.{ class("s"), class("t") }, keyed.names(&sets, r.descendants));
    // Hover on an ancestor reaches its descendants, and hover on a subject
    // is the cascade's.
    try testing.expectEqualSlices(Feature, &.{class("v")}, keyed.names(&sets, sets.get(.userState(.hover)).?.descendants));
    try testing.expect(!sets.get(.userState(.hover)).?.is_self);
    try expect_keys(&.{ class("u"), class("w") }, keyed.names(&sets, sets.anchors.get(.hover)));
    try testing.expect(sets.readsState(.hover));
    try testing.expect(!sets.readsState(.focus));
    // A compound with no key is reached by where an element stands.
    try expect_keys(&.{class("x")}, keyed.names(&sets, sets.get(.universal).?.descendants));
}

test "a compound of :is(), :where() or & has the keys of its selectors, and none when one of them has none" {
    const source =
        \\:is(.a, .b > .c:not(.d)):hover .m { }
        \\.e, #f { &:active :where(.n, :is(.o, p)) { } }
        \\:is(.g, :empty):focus .q { }
        \\.h:is(.i, .j):focus-within { }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    var sets: Sets = try .init(testing.allocator, &index);
    defer sets.deinit(testing.allocator);
    const expect = struct {
        fn expect(of: *const Sets, comptime classes: []const []const u8, others: []const Feature, targets: Targets) !void {
            var expected: [8]Feature = undefined;
            var len: usize = 0;
            for (classes) |name| {
                expected[len] = .{ .kind = .class, .atom = @backingInt(Tape.Class.fromName(name)) };
                len += 1;
            }
            for (others) |other| {
                expected[len] = other;
                len += 1;
            }
            std.mem.sortUnstable(Feature, expected[0..len], {}, Feature.lessThan);
            try testing.expectEqualSlices(Feature, expected[0..len], of.keys[targets.keys.start..targets.keys.end]);
            try testing.expect(!targets.is_all);
        }
    }.expect;
    const id: Feature = .{ .kind = .id, .atom = @backingInt(Tape.Id.named("f")) };
    const tag: Feature = .{ .kind = .tag, .atom = @backingInt(Tape.Tag.fromName("p")) };

    try expect(&sets, &.{ "a", "c" }, &.{}, sets.anchors.get(.hover));
    try expect(&sets, &.{"e"}, &.{id}, sets.anchors.get(.active));
    try expect(&sets, &.{ "n", "o" }, &.{tag}, sets.get(.userState(.active)).?.descendants);
    try testing.expect(sets.anchors.get(.focus).is_all);
    try expect(&sets, &.{"h"}, &.{}, sets.anchors.get(.focus_within));
}

/// The elements of the window in the order of the plan, texts aside: those
/// of view `index`, and of each view it mounts after its slot.
fn collectPlan(gpa: Allocator, core: *const Core, index: u32, out: *std.ArrayList(tree.Element)) !void {
    const nodes = core.views.items(.tape)[index].nodes.slice();
    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        switch (nodes.items(.kind)[node]) {
            .text => continue,
            .slot => {
                try out.append(gpa, .{ .view = index, .node = node });
                try collectPlan(gpa, core, nodes.items(.payload)[node], out);
            },
            .box, .icon => try out.append(gpa, .{ .view = index, .node = node }),
        }
    }
}

/// What a run of class changes over a random window found.
const Counts = struct {
    changes: u64 = 0,
    /// Elements inside the changed elements, themselves among them.
    subtree: u64 = 0,
    /// Elements the sets named, each once per change.
    named: u64 = 0,
    /// Elements whose rules the change changed.
    changed: u64 = 0,
};

/// Puts in `out` the rules of `element` that `matched` holds, sorted.
fn sortedRules(gpa: Allocator, matched: *const Matched, element: tree.Element, out: *std.ArrayList(u32)) !void {
    out.clearRetainingCapacity();
    try out.appendSlice(gpa, matched.rulesOf(element));
    std.mem.sortUnstable(u32, out.items, {}, std.sort.asc(u32));
}

/// The place of each element in the order of the plan.
const Places = std.hash_map.Auto(tree.Element, u32);

/// Puts in `out` the place of each of `elements`.
fn placesOf(gpa: Allocator, elements: []const tree.Element, out: *Places) !void {
    out.clearRetainingCapacity();
    for (elements, 0..) |element, i| try out.putNoClobber(gpa, element, @intCast(i));
}

/// Matches every view of `core` from nothing into `fresh`, with what the
/// pointer does as `input` says.
fn matchFresh(gpa: Allocator, fresh: *Matched, core: *const Core, index: *const Index, input: *const Input) !void {
    fresh.input = input.*;
    defer fresh.input = .{};
    fresh.reset();
    try fresh.refresh(gpa, core, index);
}

/// Changes a class of random elements with 20 or more elements inside
/// them, `changes` times, and runs the bodies that declare them. Fails
/// unless the sets name every element whose rules the change changed, and
/// unless every element holds the rules that matching the window from
/// nothing finds once the elements they name are matched again.
fn runClassChanges(gpa: Allocator, plan: *random.Plan, source: [:0]const u8, seed: u64, changes: u32) !Counts {
    var window: TestWindow = try .init(gpa, testing.io, random.View, .{ .plan = plan, .root = 0 }, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    var sheet = try Sheet.parse(gpa, source, null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var sets: Sets = try .init(gpa, &index);
    defer sets.deinit(gpa);
    var matched: Matched = .{};
    defer matched.deinit(gpa);
    try matched.refresh(gpa, core, &index);
    var fresh: Matched = .{};
    defer fresh.deinit(gpa);

    const count = plan.elements.len;
    var elements: std.ArrayList(tree.Element) = .empty;
    defer elements.deinit(gpa);
    var named: std.ArrayList(tree.Element) = .empty;
    defer named.deinit(gpa);
    var places: Places = .empty;
    defer places.deinit(gpa);
    var expected: std.ArrayList(u32) = .empty;
    defer expected.deinit(gpa);
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    // Each element's rules before a change, as entries of the index,
    // sorted, the runs of one list by the plan's order.
    var before: std.ArrayList(u32) = .empty;
    defer before.deinit(gpa);
    const starts = try gpa.alloc(u32, count + 1);
    defer gpa.free(starts);
    const is_named = try gpa.alloc(bool, count);
    defer gpa.free(is_named);
    var prng: std.Random.DefaultPrng = .init(seed);
    const pick = prng.random();
    var counts: Counts = .{};
    while (counts.changes < changes) {
        const e = pick.uintLessThan(u32, @intCast(count));
        const element = &plan.elements[e];
        if (element.end - e < 20 or element.is_slot) continue;
        counts.changes += 1;
        counts.subtree += element.end - e;
        elements.clearRetainingCapacity();
        try collectPlan(gpa, core, Core.root, &elements);
        before.clearRetainingCapacity();
        for (elements.items, 0..) |each, i| {
            starts[i] = @intCast(before.items.len);
            const start = before.items.len;
            try before.appendSlice(gpa, matched.rulesOf(each));
            std.mem.sortUnstable(u32, before.items[start..], {}, std.sort.asc(u32));
        }
        starts[count] = @intCast(before.items.len);
        const at = elements.items[e];

        // The element swaps its first class, or takes one, for another. A few
        // classes come up far more often than the rest.
        const u = pick.float(f32);
        const class: u16 = @intFromFloat(@as(f32, random.class_count) * u * u);
        const old: ?u16 = if (element.class_len != 0) element.classes[0] else null;
        if (old == null) element.class_len = 1;
        element.classes[0] = class;
        plan.element_classes[e * 3] = plan.classes[class];
        core.invalidate(at.view);
        try window.frame();
        try matched.refresh(gpa, core, &index);

        named.clearRetainingCapacity();
        if (old) |was| try sets.collect(gpa, core, .{ .kind = .class, .atom = @backingInt(plan.classes[was]) }, at, &named);
        try sets.collect(gpa, core, .{ .kind = .class, .atom = @backingInt(plan.classes[class]) }, at, &named);

        // The views kept their rows and their elements, so the plan's order
        // still finds each element.
        elements.clearRetainingCapacity();
        try collectPlan(gpa, core, Core.root, &elements);
        try placesOf(gpa, elements.items, &places);
        @memset(is_named, false);
        for (named.items) |each| {
            const i = places.get(each).?;
            if (is_named[i]) continue;
            is_named[i] = true;
            counts.named += 1;
            _ = try matched.rematch(gpa, core, &index, each);
        }
        try matchFresh(gpa, &fresh, core, &index, &matched.input);
        for (elements.items, 0..) |each, i| {
            try sortedRules(gpa, &fresh, each, &expected);
            try sortedRules(gpa, &matched, each, &kept);
            testing.expectEqualSlices(u32, expected.items, kept.items) catch |err| {
                std.debug.print("change {d}: plan element {d}, after a class change on plan element {d}\n", .{ counts.changes, i, e });
                return err;
            };
            if (std.mem.eql(u32, before.items[starts[i]..starts[i + 1]], expected.items)) continue;
            counts.changed += 1;
            if (!is_named[i]) {
                std.debug.print("change {d}: plan element {d} changed its rules and the sets did not name it\n", .{ counts.changes, i });
                return error.TestUnexpectedResult;
            }
        }
    }
    return counts;
}

test "a class change reaches every element whose rules it changes, and a fraction of its subtree" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 2000, .seed = 17 });
    defer plan.deinit(gpa);
    const mixed = try random.mixedSheet(gpa, &plan, 400);
    defer gpa.free(mixed);
    const selectors = try random.selectorSheet(gpa, 19, 300, .full);
    defer gpa.free(selectors);
    const rules = try random.plainRules(gpa, 23, 300, .full);
    defer gpa.free(rules);
    const siblings = try random.writeRules(gpa, rules);
    defer gpa.free(siblings);
    for ([_][:0]const u8{ mixed, siblings, selectors }, 0..) |source, round| {
        const counts = try runClassChanges(gpa, &plan, source, 29 + round, 40);
        try testing.expect(counts.changed > 0);
    }
}

test "a change of hover reaches every element whose rules it changes" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 1500, .seed = 47 });
    defer plan.deinit(gpa);
    // A third of the random compounds end in a pseudo-class, `:hover` and
    // `:focus-within` among them, in any place of the selector, and the
    // rules after them read hover around their subjects in every way.
    const random_rules = try random.selectorSheet(gpa, 53, 400, .full);
    defer gpa.free(random_rules);
    const around =
        \\:hover > .c0 {} .c1:hover .c2 {} t3:hover ~ .c0 {} :hover + * {}
        \\:not(:hover) > t1 {} .c0:has(> :hover) {} :is(.c3:hover, t5:hover) .c1 {}
        \\.c2 { &:hover .c4 {} } :nth-child(odd of :hover) {}
    ;
    const source = try std.mem.concatWithSentinel(gpa, u8, &.{ random_rules, around }, 0);
    defer gpa.free(source);
    var window: TestWindow = try .init(gpa, testing.io, random.View, .{ .plan = &plan, .root = 0 }, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    var sheet = try Sheet.parse(gpa, source, null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var sets: Sets = try .init(gpa, &index);
    defer sets.deinit(gpa);
    try testing.expect(sets.readsState(.hover));
    var matched: Matched = .{};
    defer matched.deinit(gpa);
    try matched.refresh(gpa, core, &index);
    var fresh: Matched = .{};
    defer fresh.deinit(gpa);

    var elements: std.ArrayList(tree.Element) = .empty;
    defer elements.deinit(gpa);
    try collectPlan(gpa, core, Core.root, &elements);
    const is_named = try gpa.alloc(bool, elements.items.len);
    defer gpa.free(is_named);
    var before: std.ArrayList(tree.Element) = .empty;
    defer before.deinit(gpa);
    var named: std.ArrayList(tree.Element) = .empty;
    defer named.deinit(gpa);
    var places: Places = .empty;
    defer places.deinit(gpa);
    var expected: std.ArrayList(u32) = .empty;
    defer expected.deinit(gpa);
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    try placesOf(gpa, elements.items, &places);
    var prng: std.Random.DefaultPrng = .init(59);
    const pick = prng.random();
    var changed: u32 = 0;
    for (0..60) |_| {
        // The pointer moves onto a random element: it and every element
        // around it are hovered.
        before.clearRetainingCapacity();
        try before.appendSlice(gpa, matched.input.hovered.items);
        const on = elements.items[pick.uintLessThan(usize, elements.items.len)];
        matched.input.hovered.clearRetainingCapacity();
        try matched.input.hovered.append(gpa, on);
        var ancestors: tree.Ancestors = .init(core, on);
        while (ancestors.next()) |up| try matched.input.hovered.append(gpa, up);

        named.clearRetainingCapacity();
        for ([2][]const tree.Element{ before.items, matched.input.hovered.items }, 0..) |chain, side| {
            const other = if (side == 0) matched.input.hovered.items else before.items;
            for (chain) |element| {
                const is_kept = for (other) |each| {
                    if (std.meta.eql(each, element)) break true;
                } else false;
                if (is_kept or !sets.passes(core, sets.anchors.get(.hover), element)) continue;
                try sets.collect(gpa, core, .userState(.hover), element, &named);
            }
        }
        // The sets name an element once for each hovered element that reaches
        // it, and matching it once must do.
        @memset(is_named, false);
        for (named.items) |each| {
            const i = places.get(each).?;
            if (is_named[i]) continue;
            is_named[i] = true;
            if (try matched.rematch(gpa, core, &index, each) != .same) changed += 1;
        }
        try matchFresh(gpa, &fresh, core, &index, &matched.input);
        for (elements.items) |each| {
            try sortedRules(gpa, &fresh, each, &expected);
            try sortedRules(gpa, &matched, each, &kept);
            try testing.expectEqualSlices(u32, expected.items, kept.items);
        }
    }
    // Some of the moves changed rules that read the hover of an element
    // around the one under the pointer.
    try testing.expect(changed > 0);
}
