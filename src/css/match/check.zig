//! Whether a selector of an `Index` matches an element of a window, read
//! right to left over the tree of `tree.zig`, across views. A combinator that
//! fails gives up as far out as Stylo's `matches_complex_selector_internal`,
//! so a selector of four compounds takes time in the tree's depth, not its
//! fourth power.

const std = @import("std");
const Index = @import("Index.zig");
const Input = @import("Input.zig");
const Matched = @import("Matched.zig");
const Recall = @import("Recall.zig");
const namespaces = @import("namespaces.zig");
const Sheet = @import("../Sheet.zig");
const selector = @import("../selector.zig");
const tree = @import("../tree.zig");
const Plan = @import("../cascade/Generated.zig").Plan;
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const view = @import("../../view.zig");
const bidi = @import("../../text/bidi.zig");
const Rows = std.MultiArrayList(view.Record);

/// The siblings of the element being matched, counted when a selector first
/// asks for its place.
pub const Siblings = struct {
    siblings: tree.Siblings = undefined,
    is_counted: bool = false,
};

pub const Context = struct {
    core: *const Core,
    index: *const Index,
    views: Rows.Slice,
    /// For each element of the tape of `records_view`, its record in the
    /// tape's `selectables`, or `Index.none`.
    records: []const u32 = &.{},
    records_view: u32 = Index.none,
    /// The rules and records kept for each view. An element of another view
    /// finds its record there while the view's stamp holds, and by a search
    /// otherwise.
    kept: []const Matched.View = &.{},
    /// The element whose rules a walk is finding, and its siblings.
    subject: ?tree.Element = null,
    subject_siblings: ?*Siblings = null,
    /// The siblings of the last element other than the subject whose place
    /// a selector asked for. The elements of a view ask for the place of
    /// the same ancestors again and again, as `.row:nth-child(2n) .cell`
    /// asks for each cell's row, and are counted once for as long as the
    /// context lives.
    other_siblings: Siblings = .{},
    /// What the pointer and the keyboard are doing, which the user action
    /// pseudo-classes read.
    input: *const Input = &Input.none,
    /// The subject compound whose user action pseudo-classes are left to
    /// the cascade while an entry is checked, and the element it is
    /// checked against.
    deferred: ?Deferred = null,
    /// The scoping root of the rule inside `@scope` being matched, which
    /// `:scope` and the `&` of such a rule name, or null for the root
    /// element. Kept here rather than in each `Scope`, which every step of
    /// a match passes on.
    scope_root: ?tree.Element = null,
    /// Which of the contexts that asked `Index.recall` this one is, counted
    /// from 1, or 0 before it asks.
    recall_turn: u64 = 0,

    const Deferred = struct { element: tree.Element, compound: u32 };

    pub fn init(core: *const Core, index: *const Index) Context {
        return .{ .core = core, .index = index, .views = core.views.slice() };
    }

    /// Whether entry `entry` of the index matches `element`, checked whole,
    /// but for the user action pseudo-classes of its subject compound that
    /// `Index.Entry.requires` names, which the cascade decides: the result
    /// holds whatever the pointer and the keyboard do to `element` itself.
    /// Whether the entry is full is not read.
    pub fn matchesEntry(context: *Context, entry: u32, element: tree.Element) bool {
        if (context.index.scopes.len != 0) return context.matchesEntryWithScopes(entry, element, true);
        const filed = context.index.entries[entry];
        const complex = context.index.complexes[filed.selector];
        if (filed.requires.count() == 0 or complex.is_never) return context.matchesComplex(filed.selector, element, .{ .rule = filed.rule, .anchor = null });
        context.deferred = .{ .element = element, .compound = context.index.compounds[complex.compounds.end - 1].start };
        defer context.deferred = null;
        return context.matchesComplex(filed.selector, element, .{ .rule = filed.rule, .anchor = null });
    }

    /// Whether entry `entry`, whose selector ends with `::before` or `::after`,
    /// matches `element`, the element its box belongs to: its subject compound
    /// without that last part matches `element`. The user action pseudo-classes
    /// of that compound are left to the cascade, as in `matchesEntry`.
    pub fn matchesGenerated(context: *Context, entry: u32, element: tree.Element) bool {
        const complex = context.index.complexes[context.index.entries[entry].selector];
        if (complex.is_never or complex.generates == null) return false;
        return context.matchesWithoutLast(entry, element);
    }

    /// Whether entry `entry`, whose selector ends with `::first-line` or
    /// `::first-letter`, matches `element`, the block whose first line or
    /// first letter it styles, as `matchesGenerated` matches the element a
    /// box belongs to.
    pub fn matchesTypographic(context: *Context, entry: u32, element: tree.Element) bool {
        const complex = context.index.complexes[context.index.entries[entry].selector];
        if (complex.is_never or complex.typographic == null) return false;
        return context.matchesWithoutLast(entry, element);
    }

    /// Whether the selector of entry `entry` with the last parts of its
    /// subject compound left out, its pseudo-elements, matches `element`.
    /// An entry inside `@scope` matches under each scoping root that
    /// `element` is in the scope of, as `scopedMatch` matches it.
    fn matchesWithoutLast(context: *Context, entry: u32, element: tree.Element) bool {
        const filed = context.index.entries[entry];
        const complex = context.index.complexes[filed.selector];
        if (filed.requires.count() != 0) context.deferred = .{ .element = element, .compound = context.index.compounds[complex.compounds.end - 1].start };
        defer context.deferred = null;
        const in_scope = context.index.scopeOf(filed.rule);
        if (in_scope != Index.none) return context.scopedMatch(filed, in_scope, element) != null;
        return context.matchesSubjectWithoutLast(filed, element);
    }

    /// Whether the selector of `filed` with the pseudo-elements of its subject
    /// compound left out matches `element`, with the user action
    /// pseudo-classes that `deferred` names left to the cascade.
    fn matchesSubjectWithoutLast(context: *Context, filed: Index.Entry, element: tree.Element) bool {
        const complex = context.index.complexes[filed.selector];
        const at = complex.compounds.end - 1;
        var subject = context.index.compounds[at];
        subject.end -= complex.pseudoLen();
        const scope: Scope = .{ .rule = filed.rule, .anchor = null };
        if (!context.matchesCompound(subject, element, scope)) return false;
        const left: ?u32 = if (at > complex.compounds.start) at - 1 else null;
        if (left == null and complex.lead == .none) return true;
        return context.matchCombinator(complex, subject.combinator, element, left, scope) == .matched;
    }

    /// Whether entry `entry` matches `element` as the pointer and the
    /// keyboard stand now, every part of it checked.
    pub fn matchesEntryNow(context: *Context, entry: u32, element: tree.Element) bool {
        if (context.index.scopes.len != 0) return context.matchesEntryWithScopes(entry, element, false);
        const filed = context.index.entries[entry];
        return context.matchesComplex(filed.selector, element, .{ .rule = filed.rule, .anchor = null });
    }

    /// `matchesEntry`, with its subject's user action pseudo-classes left
    /// to the cascade where `defers` holds, or `matchesEntryNow`, in a
    /// sheet that holds `@scope`. Out of line, so that matching in a sheet
    /// without `@scope` stays inlined.
    noinline fn matchesEntryWithScopes(context: *Context, entry: u32, element: tree.Element, defers: bool) bool {
        const filed = context.index.entries[entry];
        const complex = context.index.complexes[filed.selector];
        if (defers and filed.requires.count() != 0 and !complex.is_never) {
            context.deferred = .{ .element = element, .compound = context.index.compounds[complex.compounds.end - 1].start };
        }
        defer if (defers) {
            context.deferred = null;
        };
        const in_scope = context.index.scopeOf(filed.rule);
        if (in_scope != Index.none) return context.scopedMatch(filed, in_scope, element) != null;
        return context.matchesComplex(filed.selector, element, .{ .rule = filed.rule, .anchor = null });
    }

    /// How many steps up the tree stands the nearest scoping root under which
    /// scoped entry `entry` matches `element`, or null when it does not match:
    /// the scope proximity of css-cascade-6 §cascade-proximity. The subject's
    /// user action pseudo-classes are left to the cascade.
    pub fn proximityOf(context: *Context, entry: u32, element: tree.Element) ?u32 {
        const filed = context.index.entries[entry];
        const in_scope = context.index.scopeOf(filed.rule);
        if (in_scope == Index.none) return null;
        const complex = context.index.complexes[filed.selector];
        if (filed.requires.count() == 0 or complex.is_never) return context.scopedMatch(filed, in_scope, element);
        context.deferred = .{ .element = element, .compound = context.index.compounds[complex.compounds.end - 1].start };
        defer context.deferred = null;
        return context.scopedMatch(filed, in_scope, element);
    }

    /// Matches entry `filed` of the `@scope` at `in_scope` against
    /// `element` under each scoping root that `element` is in the scope
    /// of, nearest first, and returns how far up the first it matches
    /// under stands. An entry that ends with a pseudo-element matches
    /// `element`, the element its box or its line belongs to, by its
    /// selector without that last part.
    fn scopedMatch(context: *Context, filed: Index.Entry, in_scope: u32, element: tree.Element) ?u32 {
        const around = context.scope_root;
        defer context.scope_root = around;
        const complex = context.index.complexes[filed.selector];
        const is_pseudo = complex.generates != null or complex.typographic != null;
        var steps: u32 = 0;
        var at: ?tree.Element = element;
        while (at) |root| : ({
            at = context.parentOf(root);
            steps += 1;
        }) {
            if (!context.isInScope(in_scope, root, element)) continue;
            context.scope_root = root;
            const is_matched = if (is_pseudo) context.matchesSubjectWithoutLast(filed, element) else context.matchesComplex(filed.selector, element, .{ .rule = filed.rule, .anchor = null });
            if (is_matched) return steps;
        }
        return null;
    }

    /// Whether `element` is in the scope that the `@scope` at `index` of
    /// the index's scopes gives `root`: `root` is one of its scoping roots,
    /// and no element from `element` up to the one inside `root` is one of
    /// its limits (css-cascade-6 §scope-limits). `element` is `root` or
    /// inside it.
    fn isInScope(context: *Context, index: u32, root: tree.Element, element: tree.Element) bool {
        const recall = context.index.recall orelse return context.isInScopeNow(index, root, element);
        // The declarations straight inside `@scope` are an entry of its own
        // list, for which `deferred` changes what the list matches.
        const start = context.index.scopes[index].start;
        if (context.deferred) |deferred| if (deferred.compound >= start.start and deferred.compound < start.end) return context.isInScopeNow(index, root, element);
        const question: Recall.Question = .{ .kind = .scope, .at = index, .element = element, .anchor = root, .scope_root = null };
        if (recall.ask(&context.recall_turn, question)) |answer| return answer;
        const answer = context.isInScopeNow(index, root, element);
        recall.keep(question, answer);
        return answer;
    }

    fn isInScopeNow(context: *Context, index: u32, root: tree.Element, element: tree.Element) bool {
        const scoped = context.index.scopes[index];
        // The roots of a scope inside another are those in the outer scope.
        const outer: ?tree.Element = if (scoped.outer == Index.none) null else context.outerRoot(scoped.outer, root) orelse return false;
        const around = context.scope_root;
        defer context.scope_root = around;
        context.scope_root = outer;
        const is_root = if (scoped.start.len() == 0) context.isRoot(root) else context.matchesList(scoped.start, root, .{ .rule = scoped.rule, .anchor = null });
        if (!is_root) return false;
        if (scoped.limit.len() == 0) return true;
        context.scope_root = root;
        var at = element;
        while (!std.meta.eql(at, root)) : (at = context.parentOf(at).?) {
            if (context.matchesList(scoped.limit, at, .{ .rule = scoped.rule, .anchor = null })) return false;
        }
        return true;
    }

    /// The nearest scoping root of the `@scope` at `index` whose scope holds
    /// `element`, or null.
    fn outerRoot(context: *Context, index: u32, element: tree.Element) ?tree.Element {
        var at: ?tree.Element = element;
        while (at) |root| : (at = context.parentOf(root)) {
            if (context.isInScope(index, root, element)) return root;
        }
        return null;
    }

    /// Whether the user action pseudo-classes of the compound that starts at
    /// `start` are left to the cascade while it is checked against `element`.
    fn isDeferred(context: *const Context, start: u32, element: tree.Element) bool {
        const deferred = context.deferred orelse return false;
        return deferred.compound == start and std.meta.eql(deferred.element, element);
    }

    /// What `element` declares for selectors.
    pub fn declaredOf(context: *const Context, element: tree.Element) Tape.Declared {
        const tape = &context.views.items(.tape)[element.view];
        const record = context.recordOf(element);
        if (record == Index.none) return .{};
        const selectable = tape.selectables.items[record];
        return .{
            .tag = selectable.tag,
            .classes = tape.classes.items[selectable.classes.start..selectable.classes.end],
            .attributes = tape.attributes.items[selectable.attributes.start..selectable.attributes.end],
            .states = selectable.states,
            .values = tape.values.items,
        };
    }

    fn recordOf(context: *const Context, element: tree.Element) u32 {
        if (element.view == context.records_view) return context.records[element.node];
        if (element.view < context.kept.len) {
            const kept = &context.kept[element.view];
            if (kept.stamp) |stamp| {
                const views = context.views;
                if (stamp.renders == views.items(.renders)[element.view] and stamp.key == views.items(.key)[element.view]) {
                    return kept.records.items[element.node];
                }
            }
        }
        return context.views.items(.tape)[element.view].selectableOf(element.node) orelse Index.none;
    }

    /// The `Tape.Id` that `element` was declared with, or `none`.
    pub fn idOf(context: *const Context, element: tree.Element) Tape.Id {
        const nodes = context.views.items(.tape)[element.view].nodes.slice();
        const keys = nodes.items(.key);
        const up = nodes.items(.parent)[element.node];
        const parent_key = if (up != element.node) keys[up] else context.views.items(.key)[element.view];
        return idFromKey(keys[element.node], parent_key);
    }

    fn parentOf(context: *const Context, element: tree.Element) ?tree.Element {
        const tape = &context.views.items(.tape)[element.view];
        const up = tree.parentNode(tape, tape.nodes.items(.parent), element.node);
        if (up != element.node) return .{ .view = element.view, .node = up };
        if (element.view == Core.root) return null;
        return .{ .view = context.views.items(.parent)[element.view], .node = context.views.items(.slot)[element.view] };
    }

    /// Whether `element` is the root of the tree. An anonymous box around the
    /// root is not.
    fn isRoot(context: *const Context, element: tree.Element) bool {
        return context.parentOf(element) == null and !tree.isAnonymous(&context.views.items(.tape)[element.view], element.node);
    }

    /// Where `&` and `:has()` point while a selector is matched: the style
    /// rule whose selector holds it, and the element that the argument of
    /// the innermost `:has()` is anchored at. `scope_root` holds where
    /// `:scope` points.
    const Scope = struct {
        rule: u32,
        anchor: ?tree.Element,
    };

    /// How a match failed, as Stylo's `SelectorMatchingResult` names it:
    /// another sibling may still match, only another ancestor may, or
    /// nothing further out can.
    const Result = enum { matched, restart_sibling, restart_descendant, failed_globally };

    fn matchesComplex(context: *Context, part: u32, element: tree.Element, scope: Scope) bool {
        const complex = context.index.complexes[part];
        if (complex.is_never) return false;
        return context.matchFrom(complex, complex.compounds.end - 1, element, scope) == .matched;
    }

    /// Matches compound `at` of `complex` against `element`, and the
    /// compounds left of it against the elements its combinator reaches.
    fn matchFrom(context: *Context, complex: Index.Complex, at: u32, element: tree.Element, scope: Scope) Result {
        const compound = context.index.compounds[at];
        if (!context.matchesCompound(compound, element, scope)) return .restart_sibling;
        const left: ?u32 = if (at > complex.compounds.start) at - 1 else null;
        if (left == null and complex.lead == .none) return .matched;
        return context.matchCombinator(complex, compound.combinator, element, left, scope);
    }

    /// Matches what stands left of a combinator: compound `left`, or the
    /// selector's lead when `left` is null.
    fn matchLeft(context: *Context, complex: Index.Complex, left: ?u32, element: tree.Element, scope: Scope) Result {
        if (left) |at| return context.matchFrom(complex, at, element, scope);
        const is_match = switch (complex.lead) {
            .none, .scope => unreachable,
            .parent => context.matchesNesting(element, scope),
            .anchor => std.meta.eql(element, scope.anchor.?),
        };
        return if (is_match) .matched else .restart_sibling;
    }

    fn matchCombinator(
        context: *Context,
        complex: Index.Complex,
        combinator: selector.Combinator,
        element: tree.Element,
        left: ?u32,
        scope: Scope,
    ) Result {
        const not_found: Result = switch (combinator) {
            .child, .descendant => .failed_globally,
            .next_sibling, .subsequent_sibling => .restart_descendant,
            .column => return .failed_globally,
        };
        var at = element;
        while (true) {
            at = switch (combinator) {
                .child, .descendant => context.parentOf(at),
                .next_sibling, .subsequent_sibling => tree.previousSibling(context.core, at),
                .column => unreachable,
            } orelse return not_found;
            const result = context.matchLeft(complex, left, at, scope);
            switch (result) {
                .matched, .failed_globally => return result,
                .restart_sibling, .restart_descendant => {},
            }
            switch (combinator) {
                .next_sibling => return result,
                .child => return .restart_descendant,
                .subsequent_sibling => if (result == .restart_descendant) return result,
                .descendant => {},
                .column => unreachable,
            }
        }
    }

    /// Whether `element` matches what `&` stands for: the selector of the
    /// rule around the rule in `scope`, or, at the top of the sheet or of
    /// `@scope`, `:scope`.
    fn matchesNesting(context: *Context, element: tree.Element, scope: Scope) bool {
        const parent = context.index.parents[scope.rule];
        if (parent == Index.none) return context.isScopeRoot(element);
        return context.matchesList(context.index.sheet.rules[parent].selectors, element, .{ .rule = parent, .anchor = scope.anchor });
    }

    /// Whether `element` is what `:scope` names: the scoping root of the
    /// rule inside `@scope` being matched, or else the root element.
    fn isScopeRoot(context: *const Context, element: tree.Element) bool {
        const root = context.scope_root orelse return context.isRoot(element);
        return std.meta.eql(element, root);
    }

    fn matchesList(context: *Context, range: Sheet.Range, element: tree.Element, scope: Scope) bool {
        const parts = context.index.sheet.selectors;
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) {
            if (context.matchesComplex(at, element, scope)) return true;
        }
        return false;
    }

    fn matchesCompound(context: *Context, compound: Index.Compound, element: tree.Element, scope: Scope) bool {
        var declared: ?Tape.Declared = null;
        var i = compound.start;
        while (i < compound.end) {
            const prepared = &context.index.prepared[i];
            tested: {
                // The kinds that end here share the one call of
                // `matchesPseudo`, which LLVM then takes into this loop.
                pseudo: {
                    switch (prepared.kind) {
                        .any => {},
                        .never => return false,
                        .tag => {
                            if (declared == null) declared = context.declaredOf(element);
                            if (@backingInt(declared.?.tag) != prepared.atom) return false;
                        },
                        .id => if (@backingInt(context.idOf(element)) != prepared.atom) return false,
                        .class => {
                            if (declared == null) declared = context.declaredOf(element);
                            if (!hasClass(declared.?.classes, prepared.atom)) return false;
                        },
                        .attribute => {
                            if (declared == null) declared = context.declaredOf(element);
                            if (!context.matchesAttribute(context.index.sheet.selectors[i].attribute, prepared.*, declared.?)) return false;
                        },
                        .state => {
                            if (declared == null) declared = context.declaredOf(element);
                            if (!declared.?.states.contains(prepared.state)) return false;
                        },
                        .not_state => {
                            if (declared == null) declared = context.declaredOf(element);
                            if (declared.?.states.contains(prepared.state)) return false;
                        },
                        .user_state => if (!context.isDeferred(compound.start, element) and !context.input.has(element, prepared.user_state)) return false,
                        .nesting => if (!context.matchesNesting(element, scope)) return false,
                        .pseudo => break :pseudo,
                        .namespaced, .recalled => switch (context.matchesRare(compound.start, i, element)) {
                            .no => return false,
                            .yes => {},
                            .pseudo => break :pseudo,
                        },
                    }
                    break :tested;
                }
                if (!context.matchesPseudo(context.index.sheet.selectors[i].pseudo_class, i, element, scope)) return false;
            }
            i = prepared.next;
        }
        return true;
    }

    /// Whether a part matches, or that it has a pseudo-class left to test.
    const Partial = enum { no, yes, pseudo };

    /// Whether `element` matches part `i` of the compound that starts at
    /// `start`, of a kind that few sheets have. Out of line for them. It takes
    /// no pointer to the compound or to a `Scope`, for which LLVM would pass
    /// them in memory to `matchesCompound` too.
    noinline fn matchesRare(context: *Context, start: u32, i: u32, element: tree.Element) Partial {
        return if (context.index.prepared[i].kind == .recalled) context.matchesRecalled(i, element) else context.matchesNamespaced(start, i, element);
    }

    /// Whether `element` matches part `i`, of the kind `recalled`, which asks
    /// each element once.
    fn matchesRecalled(context: *Context, i: u32, element: tree.Element) Partial {
        const recall = context.index.recall.?;
        if (recall.unknown == i) {
            recall.unknown = Index.none;
            return .pseudo;
        }
        const question: Recall.Question = .{ .kind = .part, .at = i, .element = element, .anchor = recall.anchor, .scope_root = context.scope_root };
        if (recall.ask(&context.recall_turn, question)) |answer| return if (answer) .yes else .no;
        const answer = recall.answerFn(context, i, element);
        recall.keep(question, answer);
        return if (answer) .yes else .no;
    }

    /// Whether `element` matches part `i`, of the kind `recalled`, for which
    /// the index has no answer yet.
    pub fn matchesUnknown(context: *Context, i: u32, element: tree.Element) bool {
        const recall = context.index.recall.?;
        const prepared = context.index.prepared[i];
        const scope: Scope = .{ .rule = @intCast(prepared.atom), .anchor = recall.anchor };
        if (prepared.inner == .nesting) return context.matchesNesting(element, scope);
        if (prepared.inner == .namespaced and context.matchesNamespaced(i, i, element) == .no) return false;
        defer recall.anchor = scope.anchor;
        if (context.index.sheet.selectors[i].pseudo_class.kind == .has) recall.anchor = element;
        // A second call of `matchesPseudo` would keep LLVM from taking it into
        // the loop of `matchesCompound`.
        recall.unknown = i;
        return context.matchesCompound(.{ .start = i, .end = prepared.next, .combinator = .descendant }, element, scope);
    }

    /// Whether `element` is in the namespace that part `i` of the compound
    /// that starts at `start` asks for and meets the rest of the part.
    fn matchesNamespaced(context: *Context, start: u32, i: u32, element: tree.Element) Partial {
        const tests = context.index.namespace_tests;
        const asked = tests[std.sort.binarySearch(namespaces.Test, tests, i, namespaces.Test.order).?];
        const declared = context.declaredOf(element);
        if (asked.class != .none) {
            const is_in = if (hasClass(declared.classes, @backingInt(namespaces.declared))) hasClass(declared.classes, @backingInt(asked.class)) else asked.is_default;
            if (!is_in) return .no;
        }
        var prepared = context.index.prepared[i];
        const is_met = switch (prepared.inner) {
            .any => true,
            .never => false,
            .tag => @backingInt(declared.tag) == prepared.atom,
            .id => @backingInt(context.idOf(element)) == prepared.atom,
            .class => hasClass(declared.classes, prepared.atom),
            .state => declared.states.contains(prepared.state),
            .not_state => !declared.states.contains(prepared.state),
            .user_state => context.isDeferred(start, element) or context.input.has(element, prepared.user_state),
            .pseudo => return .pseudo,
            // `[*|name]` is met by the attribute in a namespace too.
            .attribute => met: {
                const attribute = context.index.sheet.selectors[i].attribute;
                if (context.matchesAttribute(attribute, prepared, declared)) break :met true;
                if (asked.attribute == .none) break :met false;
                prepared.atom = @backingInt(asked.attribute);
                break :met context.matchesAttribute(attribute, prepared, declared);
            },
            // `matchesRecalled` asks the pseudo-class then.
            .namespaced => return .pseudo,
            // `Resolver.visitCompound` asks no nesting selector.
            .nesting, .recalled => unreachable,
        };
        return if (is_met) .yes else .no;
    }

    fn matchesAttribute(context: *const Context, attribute: selector.Attribute, prepared: Index.Prepared, declared: Tape.Declared) bool {
        const value = declared.attribute(@fromBackingInt(prepared.atom)) orelse return false;
        const wanted = context.index.values[prepared.value.start..prepared.value.end];
        const is_folded = attribute.case == .insensitive;
        return switch (attribute.matcher) {
            .exists => true,
            .equal => eql(value, wanted, is_folded),
            .includes => {
                var words = std.mem.tokenizeAny(u8, value, Index.whitespace);
                while (words.next()) |word| {
                    if (eql(word, wanted, is_folded)) return true;
                }
                return false;
            },
            .dash => eql(value, wanted, is_folded) or
                (value.len > wanted.len and value[wanted.len] == '-' and eql(value[0..wanted.len], wanted, is_folded)),
            .prefix => value.len >= wanted.len and eql(value[0..wanted.len], wanted, is_folded),
            .suffix => value.len >= wanted.len and eql(value[value.len - wanted.len ..], wanted, is_folded),
            .substring => if (is_folded) std.ascii.findIgnoreCase(value, wanted) != null else std.mem.find(u8, value, wanted) != null,
        };
    }

    fn matchesPseudo(context: *Context, pseudo: selector.Pseudo(selector.PseudoClass), i: u32, element: tree.Element, scope: Scope) bool {
        const arguments: Sheet.Range = .{ .start = i + 1, .end = pseudo.end };
        return switch (pseudo.kind) {
            .is, .where => context.matchesList(arguments, element, scope),
            .not => !context.matchesList(arguments, element, scope),
            .has => context.matchesHas(arguments, element, scope),
            .root => context.isRoot(element),
            .scope => context.isScopeRoot(element),
            .empty => context.isEmpty(element),
            .defined => true,
            .first_child => tree.previousSibling(context.core, element) == null,
            .last_child => tree.nextSibling(context.core, element) == null,
            .only_child => tree.previousSibling(context.core, element) == null and tree.nextSibling(context.core, element) == null,
            .nth_child, .nth_last_child => {
                const from_end = pseudo.kind == .nth_last_child;
                if (arguments.len() == 0) return isNth(pseudo.nth, context.placeOf(element, from_end));
                if (!context.matchesList(arguments, element, scope)) return false;
                return isNth(pseudo.nth, context.placeAmong(element, from_end, .{ .list = .{ .range = arguments, .scope = scope } }));
            },
            .nth_of_type, .first_of_type => isNth(if (pseudo.kind == .first_of_type) first else pseudo.nth, context.placeAmong(element, false, .type)),
            .nth_last_of_type, .last_of_type => isNth(if (pseudo.kind == .last_of_type) first else pseudo.nth, context.placeAmong(element, true, .type)),
            .only_of_type => context.placeAmong(element, false, .type) == 1 and context.placeAmong(element, true, .type) == 1,
            .lang => context.matchesLang(context.index.prepared[i], element),
            .dir => context.directionOf(element) == @as(Index.Dir, @fromBackingInt(@as(u2, @intCast(context.index.prepared[i].atom)))),
            .user_valid, .user_invalid => {
                const validity = Index.userValidityOf(pseudo.kind).?;
                const states = context.declaredOf(element).states;
                return validity.has.subsetOf(states) and states.intersectWith(validity.lacks).count() == 0;
            },
            .target_within => context.isTargetWithin(element),
            // `:link` stays a pseudo-class to test only inside `:has()`, where a
            // visited link is one too.
            .any_link, .link => context.declaredOf(element).states.intersectWith(.initMany(&.{ .link, .visited })).count() != 0,
            else => false,
        };
    }

    /// Whether the language of `element` matches one of the ranges that
    /// `prepared` keeps for `:lang()`, by the extended filtering of RFC
    /// 4647 §3.3.2 that selectors-4 §the-lang-pseudo names. An element
    /// takes the `lang` attribute of the nearest element from it up that
    /// has one, as HTML gives an element its language. One with none has
    /// no language, which no range matches.
    fn matchesLang(context: *Context, prepared: Index.Prepared, element: tree.Element) bool {
        const language = context.languageOf(element) orelse return false;
        var ranges = std.mem.splitScalar(u8, context.index.values[prepared.value.start..prepared.value.end], ',');
        while (ranges.next()) |range| {
            if (ranges.index == null and range.len == 0) break;
            if (isLanguageMatch(range, language)) return true;
        }
        return false;
    }

    /// The value of the `lang` attribute of `element` or of the nearest
    /// element around it that has one, or null.
    fn languageOf(context: *const Context, element: tree.Element) ?[]const u8 {
        const name: Tape.Attribute.Name = .named("lang");
        var at: ?tree.Element = element;
        while (at) |found| : (at = context.parentOf(found)) {
            if (context.declaredOf(found).attribute(name)) |value| return value;
        }
        return null;
    }

    /// The directionality of `element`, as HTML's `dir` gives it and
    /// `:dir()` reads it (selectors-4 §the-dir-pseudo): its `dir`
    /// attribute, `ltr` or `rtl`, or with `auto` the direction of the first
    /// strong character of its texts; else the direction its body declared
    /// with `Ui.styleDirection`; else its parent's. The root reads left to
    /// right. A sheet's `direction` is no part of it, since a selector
    /// cannot read what the cascade computes.
    fn directionOf(context: *const Context, element: tree.Element) Index.Dir {
        const name: Tape.Attribute.Name = .named("dir");
        var at: ?tree.Element = element;
        while (at) |found| : (at = context.parentOf(found)) {
            if (context.declaredOf(found).attribute(name)) |value| {
                if (std.ascii.eqlIgnoreCase(value, "ltr")) return .ltr;
                if (std.ascii.eqlIgnoreCase(value, "rtl")) return .rtl;
                if (std.ascii.eqlIgnoreCase(value, "auto")) return context.firstStrongOf(found);
            }
            const tape = &context.views.items(.tape)[found.view];
            if (tape.declaredDirection(found.node)) |direction| return switch (direction) {
                .left_to_right => .ltr,
                .right_to_left => .rtl,
            };
        }
        return .ltr;
    }

    /// The direction of the first strong character in the texts inside
    /// `element`, in its own view, past the elements inside it that declare
    /// a `dir` of their own, as HTML's `dir="auto"` finds it. Left to right
    /// when there is none.
    fn firstStrongOf(context: *const Context, element: tree.Element) Index.Dir {
        const tape = &context.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const name: Tape.Attribute.Name = .named("dir");
        var at = element.node + 1;
        while (at < ends[element.node]) {
            if (nodes.items(.kind)[at] != .text) {
                const has_own = context.declaredOf(.{ .view = element.view, .node = at }).attribute(name) != null;
                at = if (has_own) ends[at] else at + 1;
                continue;
            }
            const text = tape.texts.items[nodes.items(.payload)[at]];
            var code_points = std.unicode.Utf8View.initUnchecked(tape.bytes.items[text.start..][0..text.len]).iterator();
            while (code_points.nextCodepoint()) |c| switch (bidi.classOf(c)) {
                .left_to_right => return .ltr,
                .right_to_left, .right_to_left_arabic => return .rtl,
                else => {},
            };
            at += 1;
        }
        return .ltr;
    }

    /// Whether `element` or an element inside it, in its view or a view
    /// mounted inside it, declares the state `target`, as `:target-within`
    /// of Selectors Level 5 asks.
    fn isTargetWithin(context: *const Context, element: tree.Element) bool {
        if (context.declaredOf(element).states.contains(.target)) return true;
        return context.declaresInside(element.view, element.node, .target);
    }

    /// Whether an element inside the one at `node` of view `index`, or in a
    /// view mounted there, declares `state`.
    fn declaresInside(context: *const Context, index: u32, node: u32, state: Tape.Selectable.State) bool {
        const tape = &context.views.items(.tape)[index];
        const nodes = tape.nodes.slice();
        const end = if (node == none_node) @as(u32, @intCast(nodes.len)) else nodes.items(.end)[node];
        for (tape.selectables.items) |record| {
            const inside = if (node == none_node) true else record.node > node and record.node < end;
            if (inside and record.states.contains(state)) return true;
        }
        const kinds = nodes.items(.kind);
        const from = if (node == none_node) 0 else node;
        for (from..end) |i| {
            if (kinds[i] == .slot and context.declaresInside(nodes.items(.payload)[i], none_node, state)) return true;
        }
        return false;
    }

    const none_node = std.math.maxInt(u32);

    const first: selector.Nth = .{ .a = 0, .b = 1 };

    /// The place of `element` among its siblings from the first, or from
    /// the last when `from_end` holds.
    fn placeOf(context: *Context, element: tree.Element, from_end: bool) u32 {
        const is_subject = context.subject_siblings != null and std.meta.eql(element, context.subject.?);
        const cache = if (is_subject) context.subject_siblings.? else &context.other_siblings;
        if (!cache.is_counted or !cache.siblings.has(context.core, element)) {
            cache.siblings = .init(context.core, element);
            cache.is_counted = true;
        }
        const position = cache.siblings.positionOf(context.core, element);
        return if (from_end) position.fromEnd() else position.index;
    }

    /// Which siblings `placeAmong` counts.
    const Among = union(enum) {
        /// Those of the element's tag and namespace, as the `-of-type`
        /// pseudo-classes count. An element with no tag is of one type with
        /// every other.
        type,
        /// Those that match a selector list, as `:nth-child(An+B of S)`
        /// counts.
        list: struct { range: Sheet.Range, scope: Scope },
    };

    /// The place of `element` among those of its siblings that `among`
    /// names, itself among them, from the first or from the last.
    fn placeAmong(context: *Context, element: tree.Element, from_end: bool, among: Among) u32 {
        const tape = &context.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const kinds = nodes.items(.kind);
        const up = tree.parentNode(tape, nodes.items(.parent), element.node);
        // The first element of a view is the only child of its slot.
        if (up == element.node) return 1;
        const declared: Tape.Declared = if (among == .type) context.declaredOf(element) else .{};
        var place: u32 = 1;
        var at = up + 1;
        while (at < ends[up]) : (at = tree.nodeAfter(tape, ends, at)) {
            if (at == element.node) {
                if (!from_end) return place;
                place = 1;
                continue;
            }
            if (kinds[at] == .text or tree.isAnonymous(tape, at)) continue;
            if ((at <= up + Plan.first_reach or ends[at] == ends[up]) and context.isGenerated(nodes, at)) continue;
            if (from_end and at < element.node) continue;
            const sibling: tree.Element = .{ .view = element.view, .node = at };
            const counts = switch (among) {
                .type => isSameType(declared, context.declaredOf(sibling)),
                .list => |list| context.matchesList(list.range, sibling, list.scope),
            };
            if (counts) place += 1;
        }
        return place;
    }

    /// Whether two elements that declare `a` and `b` are of one type: of one
    /// name in one namespace.
    fn isSameType(a: Tape.Declared, b: Tape.Declared) bool {
        return a.tag == b.tag and namespaces.of(a.classes) == namespaces.of(b.classes);
    }

    /// Whether `element` has no children but texts of no bytes, as `:empty`
    /// asks. This departs from Selectors Level 4, where white space counts as
    /// nothing, since no browser does that. A slot has the first element of
    /// its view.
    fn isEmpty(context: *const Context, element: tree.Element) bool {
        const tape = &context.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        if (nodes.items(.kind)[element.node] == .slot) return false;
        const ends = nodes.items(.end);
        var at = element.node + 1;
        while (at < ends[element.node]) : (at = ends[at]) {
            if (nodes.items(.kind)[at] != .text) {
                if (context.isGenerated(nodes, at)) continue;
                return false;
            }
            if (tape.texts.items[nodes.items(.payload)[at]].len != 0) return false;
        }
        return true;
    }

    /// Whether a relative selector of `arguments` matches an element that
    /// stands where its combinators reach from `element`: among the
    /// descendants of `element` for one that starts with a descendant or a
    /// child combinator, among its later siblings and their descendants for
    /// one that starts with a sibling combinator. None matches inside the
    /// argument of another `:has()`, which only `&` can bring there
    /// (selectors-4 §relational).
    fn matchesHas(context: *Context, arguments: Sheet.Range, element: tree.Element, scope: Scope) bool {
        if (scope.anchor != null) return false;
        const parts = context.index.sheet.selectors;
        const inner: Scope = .{ .rule = scope.rule, .anchor = element };
        var at = arguments.start;
        while (at < arguments.end) : (at = parts[at].complex.end) {
            const complex = context.index.complexes[at];
            if (complex.is_never) continue;
            const compounds = context.index.compounds[complex.compounds.start..complex.compounds.end];
            switch (compounds[0].combinator) {
                .child => if (compounds.len == 1) {
                    if (context.anyChildMatches(at, element, inner)) return true;
                } else if (context.anyDescendantMatches(at, element, inner)) return true,
                .descendant => if (context.anyDescendantMatches(at, element, inner)) return true,
                .next_sibling, .subsequent_sibling => {
                    var sibling = tree.nextSibling(context.core, element);
                    while (sibling) |later| : (sibling = tree.nextSibling(context.core, later)) {
                        if (context.matchesComplex(at, later, inner)) return true;
                        if (compounds.len > 1 and context.anyDescendantMatches(at, later, inner)) return true;
                    }
                },
                .column => {},
            }
        }
        return false;
    }

    fn anyChildMatches(context: *Context, part: u32, element: tree.Element, scope: Scope) bool {
        const tape = &context.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        if (nodes.items(.kind)[element.node] == .slot) {
            return context.matchesComplex(part, .{ .view = nodes.items(.payload)[element.node], .node = 0 }, scope);
        }
        const ends = nodes.items(.end);
        var at = element.node + 1;
        while (at < ends[element.node]) : (at = tree.nodeAfter(tape, ends, at)) {
            if (nodes.items(.kind)[at] == .text or tree.isAnonymous(tape, at) or context.isGenerated(nodes, at)) continue;
            if (context.matchesComplex(part, .{ .view = element.view, .node = at }, scope)) return true;
        }
        return false;
    }

    /// Whether the element at `node` of `nodes` is a box that `::before`,
    /// `::after` or `::marker` generates, which is no element to selectors. A sheet that
    /// makes no box has none.
    fn isGenerated(context: *const Context, nodes: std.MultiArrayList(Tape.Element).Slice, node: u32) bool {
        if (context.index.generated.isEmpty()) return false;
        return tree.isGenerated(nodes, node) or (context.index.generated.holds_pictures and tree.isInGenerated(nodes, node));
    }

    fn anyDescendantMatches(context: *Context, part: u32, element: tree.Element, scope: Scope) bool {
        const nodes = context.views.items(.tape)[element.view].nodes.slice();
        if (nodes.items(.kind)[element.node] == .slot) return context.anyInView(part, nodes.items(.payload)[element.node], scope);
        return context.anyInRange(part, element.view, element.node + 1, nodes.items(.end)[element.node], scope);
    }

    /// Whether an element of view `index`, or of a view it mounts, matches.
    fn anyInView(context: *Context, part: u32, index: u32, scope: Scope) bool {
        const len: u32 = @intCast(context.views.items(.tape)[index].nodes.len);
        return context.anyInRange(part, index, 0, len, scope);
    }

    /// Whether an element of view `index` from `start` up to `end`, or of a
    /// view mounted there, matches.
    fn anyInRange(context: *Context, part: u32, index: u32, start: u32, end: u32, scope: Scope) bool {
        const nodes = context.views.items(.tape)[index].nodes.slice();
        const kinds = nodes.items(.kind);
        for (start..end) |i| {
            const node: u32 = @intCast(i);
            switch (kinds[node]) {
                .text => continue,
                .slot => {
                    if (context.matchesComplex(part, .{ .view = index, .node = node }, scope)) return true;
                    if (context.anyInView(part, nodes.items(.payload)[node], scope)) return true;
                },
                .box, .icon => if (!context.isGenerated(nodes, node) and context.matchesComplex(part, .{ .view = index, .node = node }, scope)) return true,
            }
        }
        return false;
    }
};

/// Whether `classes` holds the class whose atom is `atom`. An element
/// declares a few, so a loop does better than a search made for long lists.
fn hasClass(classes: []const Tape.Class, atom: u64) bool {
    for (classes) |class| {
        if (@backingInt(class) == atom) return true;
    }
    return false;
}

/// Whether `index`, counted from 1, is `a * n + b` for some `n` of 0 or
/// more, by section 6 of CSS Syntax Level 3.
fn isNth(nth: selector.Nth, index: u32) bool {
    const step: i64 = nth.a;
    const offset = @as(i64, index) - nth.b;
    if (step == 0) return offset == 0;
    if (@rem(offset, step) != 0) return false;
    return @divExact(offset, step) >= 0;
}

fn eql(value: []const u8, wanted: []const u8, is_folded: bool) bool {
    return if (is_folded) std.ascii.eqlIgnoreCase(value, wanted) else std.mem.eql(u8, value, wanted);
}

/// The `Tape.Id` that an element whose key is `key` was declared with, under
/// a parent whose key is `parent_key`, or `none`. The tape keeps no id, so
/// this undoes `Tape.hashKey`, whose `std.hash.int` is a bijection on `u64`,
/// and keeps the id when the lowest bit says one was mixed in. It checks its
/// answer against `Tape.hashKey`, so a change to either hash finds no id.
pub fn idFromKey(key: Tape.Key, parent_key: Tape.Key) Tape.Id {
    const salt = unhashInt(@backingInt(key)) ^ (@backingInt(parent_key) +% 0x9e3779b97f4a7c15);
    if (salt & 1 == 0) return .none;
    const id: Tape.Id = @fromBackingInt(salt);
    if (Tape.hashKey(parent_key, id, 0) != key) return .none;
    return id;
}

/// The inverse of `std.hash.int` on `u64`, the mx3 mixer of std/hash.zig:
/// each step of it, a shift folded in with xor and a multiplication by an
/// odd constant, undone in the reverse order.
fn unhashInt(hash: u64) u64 {
    const multiplier: u64 = 0xbea225f9eb34556d;
    const inverse = comptime inverse: {
        var x: u64 = multiplier;
        for (0..6) |_| x *%= 2 -% (multiplier *% x);
        break :inverse x;
    };
    var x = unshift(hash, 29);
    x = unshift(x *% inverse, 32);
    x = unshift(x *% inverse, 29);
    x = unshift(x *% inverse, 32);
    return x;
}

/// The `x` of `x ^ (x >> shift)`.
fn unshift(y: u64, comptime shift: u6) u64 {
    var x = y;
    var done: u32 = shift;
    while (done < 64) : (done *= 2) x ^= x >> @intCast(done);
    return x;
}

test unhashInt {
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    for (0..1000) |_| {
        const x = random.int(u64);
        try std.testing.expectEqual(x, unhashInt(std.hash.int(x)));
    }
}

test idFromKey {
    const parent = Tape.hashKey(Core.root_key, .none, 3);
    try std.testing.expectEqual(Tape.Id.named("save"), idFromKey(Tape.hashKey(parent, .named("save"), 7), parent));
    try std.testing.expectEqual(Tape.Id.index(12), idFromKey(Tape.hashKey(parent, .index(12), 0), parent));
    try std.testing.expectEqual(Tape.Id.none, idFromKey(Tape.hashKey(parent, .none, 5), parent));
    try std.testing.expectEqual(Tape.Id.none, idFromKey(Tape.hashKey(parent, .named("save"), 0), Core.root_key));
}

test isNth {
    const even: selector.Nth = .{ .a = 2, .b = 0 };
    const nines: selector.Nth = .{ .a = 10, .b = -1 };
    const first_three: selector.Nth = .{ .a = -1, .b = 3 };
    for (1..21) |i| {
        const index: u32 = @intCast(i);
        try std.testing.expectEqual(i % 2 == 0, isNth(even, index));
        try std.testing.expectEqual(i % 10 == 9, isNth(nines, index));
        try std.testing.expectEqual(i <= 3, isNth(first_three, index));
    }
}

/// Whether the language tag `tag` matches the language range `range` by the
/// extended filtering of RFC 4647 §3.3.2, comparing ASCII letters without
/// case: the first subtags match, or the range's is `*`, and each later
/// subtag of the range matches a later subtag of the tag in order, where a
/// tag's subtag may be passed over unless it is a singleton, and a `*` in
/// the range matches any run. An empty range matches only an empty tag,
/// which says that the language is not known (selectors-4
/// §the-lang-pseudo).
pub fn isLanguageMatch(range: []const u8, tag: []const u8) bool {
    if (range.len == 0 or tag.len == 0) return range.len == 0 and tag.len == 0;
    var wanted = std.mem.splitScalar(u8, range, '-');
    var have = std.mem.splitScalar(u8, tag, '-');
    const first_wanted = wanted.next().?;
    const first_have = have.next().?;
    if (!std.mem.eql(u8, first_wanted, "*") and !std.ascii.eqlIgnoreCase(first_wanted, first_have)) return false;
    var subtag = have.next();
    while (wanted.next()) |part| {
        if (std.mem.eql(u8, part, "*")) continue;
        while (true) {
            const found = subtag orelse return false;
            if (std.ascii.eqlIgnoreCase(part, found)) {
                subtag = have.next();
                break;
            }
            if (found.len == 1) return false;
            subtag = have.next();
        }
    }
    return true;
}

test isLanguageMatch {
    // The examples of RFC 4647 §3.3.2, for the range `de-*-DE` and so for
    // `de-DE`, which extended filtering reads alike.
    for ([_][]const u8{ "de-DE", "de-*-DE" }) |range| {
        for ([_][]const u8{ "de-DE", "de-de", "de-Latn-DE", "de-Latf-DE", "de-DE-x-goethe", "de-Latn-DE-1996", "de-Deva-DE" }) |tag| {
            try std.testing.expect(isLanguageMatch(range, tag));
        }
        for ([_][]const u8{ "de", "de-x-DE", "de-Deva" }) |tag| try std.testing.expect(!isLanguageMatch(range, tag));
    }
    try std.testing.expect(isLanguageMatch("*-CH", "fr-CH"));
    try std.testing.expect(isLanguageMatch("*-CH", "de-Latn-CH"));
    try std.testing.expect(!isLanguageMatch("*-CH", "de"));
    try std.testing.expect(isLanguageMatch("fr", "fr-BE"));
    try std.testing.expect(!isLanguageMatch("fr", "en"));
    try std.testing.expect(isLanguageMatch("", ""));
    try std.testing.expect(!isLanguageMatch("", "en"));
    try std.testing.expect(!isLanguageMatch("en", ""));
}
