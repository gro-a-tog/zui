//! The style rules of a sheet, filed for matching as Blink's `RuleSet` and
//! Stylo's `SelectorMap` file theirs: each complex selector is an entry under
//! one key of its subject compound, or else in the universal list. An entry
//! whose whole selector is its key matches with no check, and one that needs
//! ancestors carries the filter bits of up to four of their keys.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sheet = @import("../Sheet.zig");
const selector = @import("../selector.zig");
const tokenizer = @import("../tokenizer.zig");
const Generated = @import("Generated.zig");
const Input = @import("Input.zig");
const Typographic = @import("Typographic.zig");
const Recall = @import("Recall.zig");
const scope = @import("scope.zig");
const namespaces = @import("namespaces.zig");
const Tape = @import("../../Tape.zig");
const Index = @This();

sheet: *const Sheet,
/// One for each complex selector of each style rule, in the order of the
/// sheet, filed or not, and after them one for each `@position-try` rule,
/// from `first_position_try` on, which no element matches.
entries: []const Entry,
/// For each part of the sheet's `selectors`: for a `complex` part, its
/// compounds. Other parts have `Complex.empty`.
complexes: []const Complex,
compounds: []const Compound,
/// For each part of the sheet's `selectors`, what matching reads of it,
/// worked out once.
prepared: []const Prepared,
/// The values of the attribute selectors, with their quotes taken off and
/// their escapes decoded.
values: []const u8,
/// What the parts of the kind `namespaced` ask of an element's namespace,
/// by part.
namespace_tests: []const namespaces.Test = &.{},
/// For each rule of the sheet, the style rule it is nested in, which its
/// `&` stands for, or `none`. For a group rule in `nested_groups`, it is
/// what `&` stands for in the selectors of the style rule around it.
parents: []const u32,
/// The group rules nested in a style rule that hold declarations of their
/// own, each of which has entries.
nested_groups: std.bit_set.Dynamic,
/// The `@scope` rules of the sheet.
scopes: []const scope.Scope = &.{},
/// For each rule, the innermost `@scope` around it, as an index into
/// `scopes`, or `none`. Empty when the sheet has no scope, so that an entry
/// stays small and matching tests one length.
rule_scopes: []const u32 = &.{},
/// The entries of every bucket, each bucket's in one run.
order: []const u32,
ids: Buckets,
classes: Buckets,
attributes: Buckets,
tags: Buckets,
/// The run of each declared state.
states: std.EnumArray(Tape.Selectable.State, Sheet.Range),
universal: Sheet.Range,
/// Whether some filed entry carries keys of its ancestors, which is when a
/// filter of the ancestors can reject anything. On a sheet of single classes
/// the filter rejects nothing and costs more than it saves, so matching
/// keeps one only for a sheet with such entries.
has_ancestor_keys: bool,
/// The entries that make the boxes of `::before` and `::after`, filed apart
/// from those of elements.
generated: Generated = .empty,
/// The entries that style `::first-line` and `::first-letter`, filed apart
/// from those of elements.
typographic: Typographic = .empty,
/// Where the entries of the `@position-try` rules start in `entries`.
first_position_try: u32,
/// What the lists matched, for a sheet whose lists nest deep or come to many
/// selectors, or null.
recall: ?*Recall = null,

pub const none = std.math.maxInt(u32);

/// The most keys of its ancestors that an entry carries. Stylo keeps four.
pub const max_ancestor_keys = 4;

/// The runs of `order` by the atom of a name.
pub const Buckets = std.hash_map.Custom(u64, Sheet.Range, AtomContext, std.hash_map.default_max_load_percentage);

/// Hashes a name by its atom, which is a hash already. An atom's lowest bit
/// is always set, so a rotation moves that bit away from the bits that pick
/// a slot.
pub const AtomContext = struct {
    pub fn hash(_: AtomContext, atom: u64) u64 {
        return std.math.rotr(u64, atom, 1);
    }

    pub fn eql(_: AtomContext, a: u64, b: u64) bool {
        return a == b;
    }
};

pub const Entry = struct {
    /// The style rule, as an index into the sheet's `rules`.
    rule: u32,
    /// Its `complex` part in the sheet's `selectors`, or `none` for a
    /// `@position-try` rule.
    selector: u32,
    /// Whether every element that reaches its bucket matches it.
    is_full: bool = false,
    /// Whether two siblings that declare the same match it alike: its subject
    /// tests only what an element declares and relates to the rest through a
    /// descendant or child combinator, so it reads nothing but the ancestors
    /// that siblings share. Stylo's style sharing shares such matches.
    is_shareable: bool = false,
    /// How many of `ancestors` hold a key.
    ancestor_len: u8 = 0,
    /// The filter bits of keys that the ancestors of its subject must have.
    ancestors: [max_ancestor_keys]u16 = undefined,
    /// The user action pseudo-classes its subject compound holds outside any
    /// argument, such as `:hover` in `.button:hover`. The cascade applies the
    /// entry only while the element matches them all, so that a change of them
    /// matches nothing again.
    requires: Input.States = .empty,
};

/// The compounds of a complex selector, left to right, and what stands left
/// of the first one.
pub const Complex = struct {
    compounds: Sheet.Range,
    lead: Lead,
    /// Whether some part outside an argument can never match, such as a
    /// pseudo-element or `:target`, so that the selector matches nothing.
    is_never: bool,
    /// The box its subject compound names when it ends with `::before` or
    /// `::after`, or null. Such a selector matches no element: `Generated`
    /// files it, and matching reads it without its last part against the
    /// element the box belongs to (css-pseudo-4 §generated-content).
    generates: ?Tape.Generated = null,
    /// The box whose marker it names, where it ends with `::before::marker` or
    /// `::after::marker`, or null (css-pseudo-4 §4.2). Matching then leaves out
    /// both parts.
    around: ?Tape.Generated = null,
    /// The pseudo-element its subject compound names when it ends with one that
    /// `Typographic` files, or null. Such a selector matches no element, and the
    /// cascade reads it without its last part against the element the
    /// pseudo-element belongs to (css-pseudo-4 §2).
    typographic: ?Typographic.Which = null,

    pub const empty: Complex = .{ .compounds = .empty, .lead = .none, .is_never = true };

    /// How many parts of its subject compound, the last ones, name what the
    /// element it matches generates.
    pub fn pseudoLen(complex: *const Complex) u32 {
        return if (complex.around != null) 2 else @intFromBool(complex.generates != null or complex.typographic != null);
    }
};

/// What the first compound of a complex selector relates to through its
/// combinator.
pub const Lead = enum(u8) {
    /// Nothing: the first compound stands alone.
    none,
    /// An element that the style rule around a nested rule matches, which a
    /// nested rule's selector without `&` relates to, as CSS Nesting reads
    /// `> .child` as `& > .child` and `.child` as `& .child`.
    parent,
    /// The element whose `:has()` holds the selector.
    anchor,
    /// Of a list alone, never of a complex selector: the rules inside
    /// `@scope`, whose selector that starts with a combinator relates to the
    /// scoping root, which `&` there names, and one that does not stands
    /// alone (css-cascade-6 §scope-syntax).
    scope,
};

pub const Compound = struct {
    /// Its parts in the sheet's `selectors`, the arguments of its
    /// pseudo-classes among them.
    start: u32,
    end: u32,
    /// How it relates to the compound on its left, or for the first, to
    /// what its complex selector's `lead` names.
    combinator: selector.Combinator,
};

/// A part as matching reads it, worked out once, so that a compound is
/// checked from these records alone where it can be.
pub const Prepared = struct {
    /// For a type, the atom of its `Tape.Tag`, or 0 for `*`. For an id, the
    /// `Tape.Id`. For a class, the `Tape.Class`. For an attribute, its
    /// `Tape.Attribute.Name`. For `recalled`, the rule that holds the part.
    atom: u64 = 0,
    /// For an attribute, its value in `values`.
    value: Sheet.Range = .empty,
    /// The index past it and the arguments that follow it.
    next: u32,
    kind: Kind,
    /// For `namespaced` and `recalled`, what else it tests.
    inner: Kind = .any,
    /// For `state` and `not_state`, the state.
    state: Tape.Selectable.State = .disabled,
    /// For `user_state`, the user action pseudo-class.
    user_state: Input.State = .hover,

    /// What it tests of an element.
    pub const Kind = enum(u8) {
        /// Nothing: `*` with no namespace prefix, or a part that is no
        /// simple selector.
        any,
        /// What no element is, such as a pseudo-element or `:target`.
        never,
        tag,
        id,
        class,
        attribute,
        /// A declared state, or the negative of one, such as `:enabled`.
        state,
        not_state,
        /// A user action pseudo-class, such as `:hover`, which reads what
        /// the pointer and the keyboard are doing.
        user_state,
        /// Another pseudo-class, which reads its part of the sheet.
        pseudo,
        nesting,
        /// The element's namespace, which `Index.namespace_tests` holds,
        /// and what `inner` says.
        namespaced,
        /// A selector list of a sheet with a `recall`, which keeps what
        /// `inner` answers: `nesting`, `pseudo` or, for a pseudo-class with
        /// a namespace to test first, `namespaced`.
        recalled,
    };

    /// What it tests of an element past its namespace.
    pub fn tested(prepared: Prepared) Kind {
        if (@backingInt(prepared.kind) < @backingInt(Kind.namespaced)) return prepared.kind;
        return if (prepared.kind == .namespaced or prepared.inner == .nesting) prepared.inner else .pseudo;
    }

    pub fn isNever(prepared: Prepared) bool {
        return prepared.kind == .never;
    }
};

/// Where an entry is filed.
const Key = struct {
    kind: Kind,
    atom: u64,

    const Kind = enum(u8) { id, class, attribute, tag, state, universal };
};

pub fn init(gpa: Allocator, sheet: *const Sheet) Allocator.Error!Index {
    return initScoped(gpa, sheet, &.{});
}

/// Files the rules of `sheet`, those inside `@scope` among them, with
/// `scopes` as `scope.parse` returned them for the sheet. The index owns
/// `scopes`.
pub fn initScoped(gpa: Allocator, sheet: *const Sheet, scopes: []const scope.Scope) Allocator.Error!Index {
    var builder: Builder = .{ .gpa = gpa, .sheet = sheet, .scopes = scopes };
    defer builder.deinitScratch();
    errdefer builder.deinitOutput();
    try builder.prepare();
    try builder.findParents();
    try builder.fileComplexes();
    if (builder.has_namespaces) try builder.resolveNamespaces();
    try builder.addEntries();
    const is_tangled = (builder.nests or scopes.len > Recall.max_depth) and try builder.isTangled();
    if (is_tangled) try builder.recallLists();
    var index = try builder.finish();
    errdefer index.deinit(gpa);
    index.generated = try .init(gpa, &index);
    index.typographic = try .init(gpa, &index);
    try index.addPositionTries(gpa);
    if (is_tangled) index.recall = try .create(gpa);
    return index;
}

/// Adds an entry for each `@position-try` rule, which the cascade applies to an
/// element that names the rule (css-anchor-position-1 §6.4).
fn addPositionTries(index: *Index, gpa: Allocator) Allocator.Error!void {
    var count: usize = 0;
    for (index.sheet.rules) |*rule| count += @intFromBool(isPositionTry(rule));
    if (count == 0) return;
    const first = index.entries.len;
    const grown = try gpa.alloc(Entry, first + count);
    @memcpy(grown[0..first], index.entries);
    var at = first;
    for (index.sheet.rules, 0..) |*rule, r| {
        if (!isPositionTry(rule)) continue;
        grown[at] = .{ .rule = @intCast(r), .selector = none };
        at += 1;
    }
    gpa.free(index.entries);
    index.entries = grown;
}

fn isPositionTry(rule: *const Sheet.Rule) bool {
    return rule.kind == .at and rule.at == .position_try;
}

/// The entries of the `@position-try` rules, in the order of the sheet.
pub fn positionTries(index: *const Index) []const Entry {
    return index.entries[index.first_position_try..];
}

pub fn deinit(index: *Index, gpa: Allocator) void {
    gpa.free(index.entries);
    gpa.free(index.complexes);
    gpa.free(index.compounds);
    gpa.free(index.prepared);
    gpa.free(index.values);
    gpa.free(index.namespace_tests);
    gpa.free(index.parents);
    index.nested_groups.deinit(gpa);
    gpa.free(index.scopes);
    gpa.free(index.rule_scopes);
    gpa.free(index.order);
    index.ids.deinit(gpa);
    index.classes.deinit(gpa);
    index.attributes.deinit(gpa);
    index.tags.deinit(gpa);
    index.generated.deinit(gpa);
    index.typographic.deinit(gpa);
    if (index.recall) |recall| recall.destroy();
    index.* = undefined;
}

/// Whether the complex selector at `part` is relative to the rule around it,
/// with no `&` that says so. Its first compound is that rule in a sheet with a
/// `recall`, and its `lead` in another.
pub fn isRelative(index: *const Index, part: u32) bool {
    const complex = index.complexes[part];
    return complex.lead == .parent or index.compounds[complex.compounds.start].start == part;
}

/// The entries filed under `atom` in `buckets`, as indices into `entries`.
pub fn bucket(index: *const Index, buckets: *const Buckets, atom: u64) []const u32 {
    const range = buckets.get(atom) orelse return &.{};
    return index.order[range.start..range.end];
}

/// The entries filed under a declared state.
pub fn stateBucket(index: *const Index, state: Tape.Selectable.State) []const u32 {
    const range = index.states.get(state);
    return index.order[range.start..range.end];
}

/// The entries that every element checks.
pub fn universalBucket(index: *const Index) []const u32 {
    return index.order[index.universal.start..index.universal.end];
}

/// The innermost `@scope` around rule `rule`, as an index into `scopes`,
/// or `none`.
pub fn scopeOf(index: *const Index, rule: u32) u32 {
    return if (index.rule_scopes.len == 0) none else index.rule_scopes[rule];
}

/// Whether rule `rule` of the sheet applies declarations to the elements its
/// entries match: a style rule, a group rule in `nested_groups`, or a
/// `@position-try` rule.
pub fn hasDeclarations(index: *const Index, rule: u32) bool {
    const found = &index.sheet.rules[rule];
    return found.kind == .style or index.nested_groups.isSet(rule) or isPositionTry(found);
}

/// Whether a group rule nested in a style rule hands the declarations
/// directly inside it to what that style rule matches (CSS Nesting
/// §nested-group-rules). `@scope` hands its own to its scoping roots, which
/// `findParents` files apart.
fn isNestingGroup(at: Sheet.AtRule) bool {
    return switch (at) {
        .media, .supports, .container, .layer => true,
        .starting_style => true,
        else => false,
    };
}

/// What the argument `text` of `:dir()` names, compared as CSS compares
/// keywords.
pub fn dirOf(text: []const u8) Dir {
    if (tokenizer.eqlKeyword(text, "ltr")) return .ltr;
    if (tokenizer.eqlKeyword(text, "rtl")) return .rtl;
    return .other;
}

/// The atom of an id as a `#` selector names it, the value `Tape.Id.named`
/// gives in the compiler. `Tape.Id` has no way to take one from bytes at run
/// time, so this repeats its hash.
pub fn idFromName(name: []const u8) Tape.Id {
    return @fromBackingInt(std.hash.Wyhash.hash(0, name) | 1);
}

/// The filter bit of a name's atom. The lowest bit of an atom is always set,
/// so the bits above it pick.
pub fn filterBit(atom: u64) u16 {
    return @as(u13, @truncate(atom >> 1));
}

/// The number of bits `filterBit` picks from.
pub const filter_bits = 8192;

/// The positive pseudo-class of a declared state, or null for another
/// pseudo-class.
pub fn stateOf(kind: selector.PseudoClass) ?Tape.Selectable.State {
    return switch (kind) {
        .disabled => .disabled,
        .checked => .checked,
        .open => .open,
        .invalid => .invalid,
        .read_only => .read_only,
        .placeholder_shown => .placeholder_shown,
        .required => .required,
        .indeterminate => .indeterminate,
        .default => .default,
        .autofill => .autofill,
        .in_range => .in_range,
        .out_of_range => .out_of_range,
        .blank => .blank,
        .link => .link,
        .visited => .visited,
        .target => .target,
        .modal => .modal,
        .fullscreen => .fullscreen,
        .popover_open => .popover_open,
        else => null,
    };
}

/// The state whose negative a pseudo-class is, such as `disabled` for
/// `:enabled`, or null.
pub fn negativeStateOf(kind: selector.PseudoClass) ?Tape.Selectable.State {
    return switch (kind) {
        .enabled => .disabled,
        .closed => .open,
        .valid => .invalid,
        .read_write => .read_only,
        .optional => .required,
        else => null,
    };
}

/// The declared states that an element must have for `:user-valid` or
/// `:user-invalid` to match it, and the declared state it must not have,
/// or null for another pseudo-class: HTML's user validity is the state
/// `interacted`.
pub fn userValidityOf(kind: selector.PseudoClass) ?struct { has: Tape.Selectable.States, lacks: Tape.Selectable.States } {
    return switch (kind) {
        .user_invalid => .{ .has = .init(.{ .interacted = true, .invalid = true }), .lacks = .empty },
        .user_valid => .{ .has = .initOne(.interacted), .lacks = .initOne(.invalid) },
        else => null,
    };
}

/// Whether the element tree can answer a pseudo-class. The rest match
/// nothing, as `match.zig` lists.
pub fn isAnswered(kind: selector.PseudoClass) bool {
    if (stateOf(kind) != null or negativeStateOf(kind) != null or userValidityOf(kind) != null) return true;
    return switch (kind) {
        .is, .not, .where, .has, .scope, .root, .empty => true,
        .nth_child, .nth_last_child, .first_child, .last_child, .only_child => true,
        .nth_of_type, .nth_last_of_type, .first_of_type, .last_of_type, .only_of_type => true,
        .defined, .lang, .dir, .state, .target_within, .any_link => true,
        .hover, .active, .focus, .focus_visible, .focus_within => true,
        else => false,
    };
}

/// What `:dir()` names: its argument read as `ltr` or `rtl`. Any other
/// value matches nothing, and is no error (selectors-4 §the-dir-pseudo).
pub const Dir = enum(u2) { ltr, rtl, other };

/// The innermost `@scope` rule among the open rules `open`, as an index
/// into `scopes`, or `none` when `scopes` does not have it.
fn innermostScope(scopes: []const scope.Scope, rules: []const Sheet.Rule, open: []const u32) u32 {
    var depth = open.len;
    while (depth > 0) {
        depth -= 1;
        const around = open[depth];
        if (rules[around].kind != .at or rules[around].at != .scope) continue;
        // `scope.parse` lists the scopes in the order of their rules.
        const k = std.sort.binarySearch(scope.Scope, scopes, around, orderScope) orelse return none;
        return @intCast(k);
    }
    return none;
}

fn orderScope(rule: u32, known: scope.Scope) std.math.Order {
    return std.math.order(rule, known.rule);
}

const Builder = struct {
    gpa: Allocator,
    sheet: *const Sheet,
    entries: std.ArrayList(Entry) = .empty,
    complexes: []Complex = &.{},
    compounds: std.ArrayList(Compound) = .empty,
    prepared: []Prepared = &.{},
    values: std.ArrayList(u8) = .empty,
    /// Whether a `@namespace` rule or a selector's prefix may ask for the
    /// namespace of an element.
    has_namespaces: bool = false,
    namespace_tests: []namespaces.Test = &.{},
    parents: []u32 = &.{},
    nested_groups: std.bit_set.Dynamic = .{},
    /// For each group rule in `nested_groups`, the style rule around it,
    /// whose selectors its entries take.
    owners: []u32 = &.{},
    /// Rules inside `@scope`, which are filed only with `scopes`.
    is_scoped: std.bit_set.Dynamic = .{},
    scopes: []const scope.Scope = &.{},
    /// For each rule, the innermost `@scope` around it, as an index into
    /// `scopes`, or `none`.
    scope_of: []u32 = &.{},
    /// Each filed entry with its key, sorted by the key into `order`.
    filings: std.ArrayList(Filing) = .empty,
    /// A name with its escapes decoded.
    name: std.ArrayList(u8) = .empty,
    /// Whether a rule stands inside another, or lists stand in each other
    /// deeper than `Recall.max_depth`, without which `isTangled` is false.
    nests: bool = false,
    /// How many lists the list being filed stands in.
    list_depth: u32 = 0,

    const Filing = struct { key: Key, entry: u32 };

    fn deinitScratch(b: *Builder) void {
        b.gpa.free(b.owners);
        b.is_scoped.deinit(b.gpa);
        if (b.scopes.len == 0) b.gpa.free(b.scope_of);
        b.filings.deinit(b.gpa);
        b.name.deinit(b.gpa);
    }

    fn deinitOutput(b: *Builder) void {
        if (b.scopes.len != 0) b.gpa.free(b.scope_of);
        b.entries.deinit(b.gpa);
        b.gpa.free(b.complexes);
        b.compounds.deinit(b.gpa);
        b.gpa.free(b.prepared);
        b.values.deinit(b.gpa);
        b.gpa.free(b.namespace_tests);
        b.gpa.free(b.parents);
        b.nested_groups.deinit(b.gpa);
    }

    /// Works out the atoms and values of every part.
    fn prepare(b: *Builder) Allocator.Error!void {
        const parts = b.sheet.selectors;
        b.prepared = try b.gpa.alloc(Prepared, parts.len);
        const source = b.sheet.source;
        // Where the argument of the last `:has()` ends. Browsers take each link
        // in one for a link not visited, so that it tells no page a user's
        // history.
        var has_end: usize = 0;
        for (parts, b.prepared, 0..) |part, *prepared, i| {
            const next = partEnd(parts, @intCast(i));
            if (part == .pseudo_class) switch (part.pseudo_class.kind) {
                .has => has_end = @max(has_end, next),
                .link, .visited => |kind| if (i < has_end) {
                    prepared.* = .{ .next = next, .kind = if (kind == .link) .pseudo else .never };
                    continue;
                },
                else => {},
            };
            prepared.* = switch (part) {
                .type => |t| tag: {
                    if (t.namespace == .none or t.namespace == .prefix) b.has_namespaces = true;
                    if (t.name.start == t.name.end) break :tag .{ .next = next, .kind = .any };
                    break :tag .{ .next = next, .kind = .tag, .atom = @backingInt(Tape.Tag.fromName(try b.decode(t.name.slice(source)))) };
                },
                .id => |loc| .{ .next = next, .kind = .id, .atom = @backingInt(idFromName(try b.decode(loc.slice(source)))) },
                .class => |loc| .{ .next = next, .kind = .class, .atom = @backingInt(Tape.Class.fromName(try b.decode(loc.slice(source)))) },
                .attribute => |attribute| try b.prepareAttribute(attribute, next),
                .pseudo_class => |pseudo| if (!isAnswered(pseudo.kind))
                    .{ .next = next, .kind = .never }
                else if (pseudo.kind == .state)
                    // A custom state is kept among the classes.
                    .{ .next = next, .kind = .class, .atom = @backingInt(Tape.custom_state.fromName(try b.decode(std.mem.trim(u8, pseudo.argument.slice(source), whitespace)))) }
                else if (pseudo.kind == .lang)
                    try b.prepareLang(pseudo.argument, next)
                else if (pseudo.kind == .dir)
                    .{ .next = next, .kind = .pseudo, .atom = @backingInt(dirOf(std.mem.trim(u8, pseudo.argument.slice(source), whitespace))) }
                else if (stateOf(pseudo.kind)) |state|
                    .{ .next = next, .kind = .state, .state = state }
                else if (negativeStateOf(pseudo.kind)) |state|
                    .{ .next = next, .kind = .not_state, .state = state }
                else if (Input.stateOf(pseudo.kind)) |state|
                    .{ .next = next, .kind = .user_state, .user_state = state }
                else
                    .{ .next = next, .kind = .pseudo },
                // A pseudo-element is no element. `Generated` and `Typographic` match
                // the ones zui styles.
                .pseudo_element => .{ .next = next, .kind = .never },
                .combinator => |combinator| .{ .next = next, .kind = if (combinator == .column) .never else .any },
                .nesting => .{ .next = next, .kind = .nesting },
                .complex => .{ .next = next, .kind = .any },
            };
        }
        for (b.sheet.rules) |rule| {
            if (rule.kind == .at and rule.at == .namespace) b.has_namespaces = true;
        }
    }

    /// Works out the namespaces that the selectors of the rules and of the
    /// scopes name. Out of line, as few sheets name any.
    noinline fn resolveNamespaces(b: *Builder) Allocator.Error!void {
        var lists: std.ArrayList(Sheet.Range) = .empty;
        defer lists.deinit(b.gpa);
        for (b.scopes) |known| {
            if (!known.is_invalid) try lists.appendSlice(b.gpa, &.{ known.start, known.limit });
        }
        b.namespace_tests = try namespaces.resolve(b.gpa, b.sheet, lists.items, b.prepared, b.complexes, b.compounds.items);
    }

    /// Keeps the language ranges of `:lang()` in `values`, decoded, each
    /// followed by a comma, which no range holds.
    fn prepareLang(b: *Builder, argument: tokenizer.Token.Loc, next: u32) Allocator.Error!Prepared {
        const start: u32 = @intCast(b.values.items.len);
        var t: tokenizer.Tokenizer = .initRange(b.sheet.source, argument);
        while (true) {
            const token = t.next();
            switch (token.tag) {
                .eof => break,
                .ident, .string => {
                    try decodeValue(b.gpa, &b.values, token.loc.slice(b.sheet.source));
                    try b.values.append(b.gpa, ',');
                },
                else => {},
            }
        }
        return .{ .value = .{ .start = start, .end = @intCast(b.values.items.len) }, .next = next, .kind = .pseudo };
    }

    fn prepareAttribute(b: *Builder, attribute: selector.Attribute, next: u32) Allocator.Error!Prepared {
        const source = b.sheet.source;
        const atom = @backingInt(Tape.Attribute.Name.fromName(try b.decode(attribute.name.slice(source))));
        const start: u32 = @intCast(b.values.items.len);
        if (attribute.matcher != .exists) try decodeValue(b.gpa, &b.values, attribute.value.slice(source));
        const value = b.values.items[start..];
        if (attribute.namespace == .any or attribute.namespace == .prefix) b.has_namespaces = true;
        const is_never = switch (attribute.matcher) {
            // Selectors Level 4, section 6.2: a list item holds no
            // whitespace, and an empty substring represents nothing.
            .includes => value.len == 0 or std.mem.findAny(u8, value, whitespace) != null,
            .prefix, .suffix, .substring => value.len == 0,
            .exists, .equal, .dash => false,
        };
        return .{ .atom = atom, .value = .{ .start = start, .end = @intCast(b.values.items.len) }, .next = next, .kind = if (is_never) .never else .attribute };
    }

    /// The name `raw` with its escapes decoded, good until the next call.
    fn decode(b: *Builder, raw: []const u8) Allocator.Error![]const u8 {
        if (std.mem.findAny(u8, raw, "\\\x00") == null) return raw;
        b.name.clearRetainingCapacity();
        var it: tokenizer.CodePoints = .{ .raw = raw };
        while (it.next()) |c| {
            var bytes: [4]u8 = undefined;
            try b.name.appendSlice(b.gpa, bytes[0 .. std.unicode.utf8Encode(c, &bytes) catch unreachable]);
        }
        return b.name.items;
    }

    /// Finds the style rule each rule is nested in, the rules inside
    /// `@scope`, and the group rules nested in a style rule that hold
    /// declarations.
    fn findParents(b: *Builder) Allocator.Error!void {
        const rules = b.sheet.rules;
        b.parents = try b.gpa.alloc(u32, rules.len);
        b.owners = try b.gpa.alloc(u32, rules.len);
        @memset(b.owners, none);
        b.is_scoped = try .initEmpty(b.gpa, rules.len);
        b.nested_groups = try .initEmpty(b.gpa, rules.len);
        b.scope_of = try b.gpa.alloc(u32, rules.len);
        @memset(b.scope_of, none);
        var open: std.ArrayList(u32) = .empty;
        defer open.deinit(b.gpa);
        for (rules, 0..) |rule, i| {
            while (open.items.len > 0 and rules[open.items[open.items.len - 1]].end <= i) open.items.len -= 1;
            b.parents[i] = none;
            var depth = open.items.len;
            // Inside `@scope`, `&` stands for `:where(:scope)`, not for a
            // style rule around the `@scope` (css-cascade-6 §scope-scope).
            var is_past_scope = false;
            while (depth > 0) {
                depth -= 1;
                const around = open.items[depth];
                if (rules[around].kind == .style and b.parents[i] == none and !is_past_scope) b.parents[i] = around;
                if (rules[around].kind == .at and rules[around].at == .scope) {
                    b.is_scoped.set(i);
                    is_past_scope = true;
                }
            }
            if (b.is_scoped.isSet(i)) b.scope_of[i] = innermostScope(b.scopes, rules, open.items);
            if (b.parents[i] != none) b.nests = true;
            if (rule.end > i + 1) try open.append(b.gpa, @intCast(i));
        }
        // A rule comes after the style rule around it, whose own `parents`
        // is final by then.
        for (rules, 0..) |rule, i| {
            if (rule.kind != .at or !isNestingGroup(rule.at) or b.parents[i] == none) continue;
            if (!b.holdsDeclarations(@intCast(i))) continue;
            b.nested_groups.set(i);
            b.owners[i] = b.parents[i];
            b.parents[i] = b.parents[b.parents[i]];
        }
        // The declarations straight inside `@scope` apply as a rule of
        // `:where(:scope)` would (css-cascade-6 §scoped-declarations): to
        // each scoping root, which is what the scope's start matches in the
        // scope around it. Its entries take the start's selectors and the
        // scope itself as their scope.
        for (rules, 0..) |rule, i| {
            if (rule.kind != .at or rule.at != .scope or !b.holdsDeclarations(@intCast(i))) continue;
            const k = std.sort.binarySearch(scope.Scope, b.scopes, @as(u32, @intCast(i)), orderScope) orelse continue;
            if (b.scopes[k].is_invalid or b.scopes[k].start.len() == 0) continue;
            b.nested_groups.set(i);
            b.owners[i] = scope_owner;
            b.scope_of[i] = @intCast(k);
        }
    }

    /// What `owners` holds for a `@scope` rule whose declarations apply to
    /// its scoping roots.
    const scope_owner = none - 1;

    /// The selectors whose entries rule `i` takes: its own, or for a group
    /// rule in `nested_groups`, those of the style rule around it, or of
    /// the start of its scope.
    fn selectorsOf(b: *const Builder, i: usize) ?Sheet.Range {
        const rule = b.sheet.rules[i];
        if (rule.kind == .style) return rule.selectors;
        if (!b.nested_groups.isSet(i)) return null;
        if (b.owners[i] == scope_owner) return b.scopes[b.scope_of[i]].start;
        return b.sheet.rules[b.owners[i]].selectors;
    }

    /// Whether rule `r` holds declarations directly inside it: at the start
    /// of its block, or after a rule there.
    fn holdsDeclarations(b: *const Builder, r: u32) bool {
        if (b.sheet.rules[r].declarations.len() != 0) return true;
        var inside = b.sheet.children(r);
        while (inside.next()) |child| {
            if (b.sheet.rules[child].kind == .nested_declarations) return true;
        }
        return false;
    }

    /// Splits every complex selector of the sheet into its compounds.
    fn fileComplexes(b: *Builder) Allocator.Error!void {
        b.complexes = try b.gpa.alloc(Complex, b.sheet.selectors.len);
        @memset(b.complexes, .empty);
        for (b.sheet.rules, 0..) |rule, i| {
            if (rule.kind != .style) continue;
            const lead: Lead = if (b.parents[i] != none) .parent else if (b.is_scoped.isSet(i)) .scope else .none;
            try b.fileList(rule.selectors, lead);
        }
        for (b.scopes) |known| {
            if (known.is_invalid) continue;
            try b.fileList(known.start, .none);
            try b.fileList(known.limit, .none);
        }
    }

    /// Splits each complex selector of the list in `range`. `lead` is
    /// `parent` for the list of a nested rule, `anchor` for the argument of
    /// `:has()`, and `none` otherwise.
    fn fileList(b: *Builder, range: Sheet.Range, lead: Lead) Allocator.Error!void {
        const parts = b.sheet.selectors;
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) try b.fileComplex(at, lead);
    }

    fn fileComplex(b: *Builder, at: u32, list_lead: Lead) Allocator.Error!void {
        const parts = b.sheet.selectors;
        const end = parts[at].complex.end;
        const first: u32 = @intCast(b.compounds.items.len);
        const generates = generatesOf(parts[end - 1]);
        const typographic = typographicOf(parts[end - 1]);
        const is_pseudo = generates != null or typographic != null;
        const around = if (generates == .marker and end - at > 2) switch (generatesOf(parts[end - 2]) orelse .marker) {
            .before => Tape.Generated.before,
            .after => Tape.Generated.after,
            .marker => null,
        } else null;
        var lead_combinator: ?selector.Combinator = null;
        var is_never = false;
        var start = at + 1;
        var combinator: selector.Combinator = .descendant;
        var i = at + 1;
        while (i < end) {
            // A pseudo-element that names a generated box at the end is
            // left to `Generated`, and a first line or a first letter to
            // `Typographic`.
            if (!is_pseudo or (i != end - 1 and (around == null or i != end - 2))) is_never = is_never or b.prepared[i].isNever();
            switch (parts[i]) {
                .combinator => |found| {
                    if (i == start and b.compounds.items.len == first) {
                        lead_combinator = found;
                    } else {
                        try b.compounds.append(b.gpa, .{ .start = start, .end = i, .combinator = combinator });
                    }
                    combinator = found;
                    start = i + 1;
                    i += 1;
                },
                inline .pseudo_class, .pseudo_element => |pseudo| i = pseudo.end,
                else => i += 1,
            }
        }
        try b.compounds.append(b.gpa, .{ .start = start, .end = end, .combinator = combinator });
        // CSS Nesting reads a nested selector that starts with a combinator,
        // or holds no `&`, as relative to the rule around it.
        const lead: Lead = switch (list_lead) {
            .none => .none,
            .anchor => .anchor,
            .scope => if (lead_combinator != null) .parent else .none,
            .parent => if (lead_combinator != null or !parts[at].complex.has_nesting) .parent else .none,
        };
        if (lead != .none) b.compounds.items[first].combinator = lead_combinator orelse .descendant;
        b.complexes[at] = .{
            .compounds = .{ .start = first, .end = @intCast(b.compounds.items.len) },
            .lead = lead,
            .is_never = is_never,
            .generates = generates,
            .around = around,
            .typographic = typographic,
        };
        // The lists in the arguments of its pseudo-classes, whose compounds
        // follow its own, which must stay in one run.
        i = at + 1;
        while (i < end) : (i = partEnd(parts, i)) {
            switch (parts[i]) {
                .pseudo_class => |pseudo| if (pseudo.end != i + 1) {
                    const depth = b.list_depth;
                    defer b.list_depth = depth;
                    b.list_depth += depthOf(pseudo.kind);
                    if (b.list_depth > Recall.max_depth) b.nests = true;
                    try b.fileList(.{ .start = i + 1, .end = pseudo.end }, if (pseudo.kind == .has) .anchor else .none);
                },
                .pseudo_element => |pseudo| try b.fileList(.{ .start = i + 1, .end = pseudo.end }, .none),
                else => {},
            }
        }
    }

    /// How deep the lists in a selector list nest, and how many selectors it
    /// comes to with each list in it, and each that `&` stands for, written
    /// out.
    const Extent = struct {
        depth: u32 = 0,
        len: u32 = 0,

        fn add(extent: *Extent, inner: Extent, depth: u32) void {
            extent.depth = @max(extent.depth, inner.depth + depth);
            extent.len +|= inner.len;
        }
    };

    /// Whether matching keeps what the lists of the sheet matched.
    noinline fn isTangled(b: *const Builder) Allocator.Error!bool {
        const extents = try b.gpa.alloc(Extent, b.sheet.rules.len);
        defer b.gpa.free(extents);
        for (b.sheet.rules, extents, 0..) |rule, *extent, i| {
            extent.* = if (rule.kind == .style) b.extentOf(rule.selectors, if (b.parents[i] == none) .{} else extents[b.parents[i]]) else .{};
            if (extent.depth > Recall.max_depth or extent.len > Recall.max_len) return true;
        }
        for (b.scopes, 0..) |known, i| {
            if (known.is_invalid) continue;
            for ([_]Sheet.Range{ known.start, known.limit }) |list| {
                const extent = b.extentOf(list, .{});
                if (extent.depth > Recall.max_depth or extent.len > Recall.max_len) return true;
            }
            var depth: u32 = 0;
            var at: u32 = @intCast(i);
            while (at != none and depth <= Recall.max_depth) : (at = b.scopes[at].outer) depth += 1;
            if (depth > Recall.max_depth) return true;
        }
        return false;
    }

    /// Has matching keep what each part that asks a list answers.
    fn recallLists(b: *Builder) Allocator.Error!void {
        for (b.sheet.rules, 0..) |rule, i| if (rule.kind == .style) try b.recallList(rule.selectors, @intCast(i));
        for (b.scopes) |known| {
            if (known.is_invalid) continue;
            try b.recallList(known.start, known.rule);
            try b.recallList(known.limit, known.rule);
        }
    }

    fn recallList(b: *Builder, range: Sheet.Range, rule: u32) Allocator.Error!void {
        const parts = b.sheet.selectors;
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) {
            const complex = &b.complexes[at];
            if (complex.lead != .parent) continue;
            // The rule around it becomes a compound, whose part is the
            // selector's own.
            const first: u32 = @intCast(b.compounds.items.len);
            try b.compounds.ensureUnusedCapacity(b.gpa, complex.compounds.len() + 1);
            b.compounds.appendAssumeCapacity(.{ .start = at, .end = at + 1, .combinator = .descendant });
            b.compounds.appendSliceAssumeCapacity(b.compounds.items[complex.compounds.start..complex.compounds.end]);
            b.prepared[at] = .{ .next = at + 1, .kind = .nesting };
            complex.compounds = .{ .start = first, .end = @intCast(b.compounds.items.len) };
            complex.lead = .none;
        }
        for (b.sheet.selectors[range.start..range.end], b.prepared[range.start..range.end], range.start..) |part, *prepared, i| {
            const asks = switch (prepared.tested()) {
                .nesting => true,
                .pseudo => part.pseudo_class.end != i + 1,
                else => false,
            };
            if (!asks) continue;
            prepared.inner, prepared.kind = .{ prepared.kind, .recalled };
            prepared.atom = rule;
        }
    }

    /// How many lists in each other the argument of a pseudo-class counts as.
    /// `:nth-child(n of S)` asks `S` of every sibling, so it counts as many.
    fn depthOf(kind: selector.PseudoClass) u32 {
        return if (kind == .nth_child or kind == .nth_last_child) Recall.max_depth - 1 else 1;
    }

    /// The extent of the list in `range`, whose `&` stands for a list of the
    /// extent `around`.
    fn extentOf(b: *const Builder, range: Sheet.Range, around: Extent) Extent {
        const parts = b.sheet.selectors;
        var extent: Extent = .{};
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) {
            extent.len +|= 1;
            if (b.complexes[at].lead == .parent) extent.add(around, 1);
            var i = at + 1;
            while (i < parts[at].complex.end) : (i = partEnd(parts, i)) switch (parts[i]) {
                .nesting => extent.add(around, 1),
                .pseudo_class => |pseudo| if (pseudo.end != i + 1) {
                    extent.add(b.extentOf(.{ .start = i + 1, .end = pseudo.end }, around), depthOf(pseudo.kind));
                },
                else => {},
            };
        }
        return extent;
    }

    /// The box that `last`, the last part of a complex selector, names:
    /// `::before`, `::after` or `::marker`, written bare, or null. Nothing
    /// may follow one in a selector that makes a box.
    fn generatesOf(last: selector.Part) ?Tape.Generated {
        if (last != .pseudo_element) return null;
        return switch (last.pseudo_element.kind) {
            .before => .before,
            .after => .after,
            .marker => .marker,
            else => null,
        };
    }

    /// The pseudo-element that `last`, the last part of a complex selector,
    /// names: `::first-line`, `::first-letter`, `::placeholder`,
    /// `::selection` or `::backdrop`, written bare, or null.
    fn typographicOf(last: selector.Part) ?Typographic.Which {
        if (last != .pseudo_element) return null;
        return switch (last.pseudo_element.kind) {
            .first_line => .first_line,
            .first_letter => .first_letter,
            .placeholder => .placeholder,
            .selection => .selection,
            .backdrop => .backdrop,
            else => null,
        };
    }

    /// Adds an entry for each complex selector of each style rule, and of
    /// the style rule around each nested group rule, and files those that
    /// can match.
    fn addEntries(b: *Builder) Allocator.Error!void {
        const parts = b.sheet.selectors;
        for (0..b.sheet.rules.len) |i| {
            const selectors = b.selectorsOf(i) orelse continue;
            var at = selectors.start;
            while (at < selectors.end) : (at = parts[at].complex.end) {
                const index: u32 = @intCast(b.entries.items.len);
                var entry: Entry = .{ .rule = @intCast(i), .selector = at };
                const complex = b.complexes[at];
                const in_scope = b.scope_of[i];
                const is_out_of_scope = b.is_scoped.isSet(i) and (in_scope == none or b.scopes[in_scope].is_invalid);
                const is_pseudo = complex.generates != null or complex.typographic != null;
                if (is_out_of_scope or complex.is_never or is_pseudo) {
                    // `Generated` files the entries of generated boxes, and
                    // `Typographic` those of first lines and first letters,
                    // whose user action states the cascade decides from the
                    // element they belong to.
                    if (is_pseudo and !complex.is_never) entry.requires = b.userStatesOf(b.compounds.items[complex.compounds.end - 1]);
                    try b.entries.append(b.gpa, entry);
                    continue;
                }
                const subject = b.compounds.items[complex.compounds.end - 1];
                const key = b.keyOf(subject);
                // A scoped entry is checked whole, and a sibling that is a
                // scoping root matches it where another does not.
                const is_scoped = in_scope != none;
                entry.is_full = !is_scoped and complex.lead == .none and complex.compounds.len() == 1 and b.isOnlyKey(subject, key);
                entry.is_shareable = !is_scoped and b.isShareable(complex, 0);
                entry.requires = b.userStatesOf(subject);
                b.noteAncestors(&entry, complex);
                try b.entries.append(b.gpa, entry);
                try b.filings.append(b.gpa, .{ .key = key, .entry = index });
            }
        }
    }

    /// The key a compound is filed under: an id, a class, an attribute's
    /// name, a tag, a declared state, or none of them.
    fn keyOf(b: *const Builder, compound: Compound) Key {
        var best: Key = .{ .kind = .universal, .atom = 0 };
        var i = compound.start;
        while (i < compound.end) {
            const atom = b.prepared[i].atom;
            const candidate: ?Key = switch (b.sheet.selectors[i]) {
                .id => .{ .kind = .id, .atom = atom },
                .class => .{ .kind = .class, .atom = atom },
                .attribute => |attribute| if (attribute.namespace != .any) .{ .kind = .attribute, .atom = atom } else null,
                .type => if (atom != 0) .{ .kind = .tag, .atom = atom } else null,
                .pseudo_class => |pseudo| if (stateOf(pseudo.kind)) |state|
                    .{ .kind = .state, .atom = @backingInt(state) }
                else if (userValidityOf(pseudo.kind) != null)
                    .{ .kind = .state, .atom = @backingInt(Tape.Selectable.State.interacted) }
                else if (pseudo.kind == .state and b.prepared[i].kind == .class)
                    .{ .kind = .class, .atom = atom }
                else
                    null,
                else => null,
            };
            if (candidate) |key| {
                if (@backingInt(key.kind) < @backingInt(best.kind)) best = key;
            }
            i = partEnd(b.sheet.selectors, i);
        }
        return best;
    }

    /// Whether two siblings that declare the same match `complex` alike, as
    /// `Entry.is_shareable` has it. `depth` is how many arguments of
    /// `:is()`, `:where()` and `:not()` it sits in, past which it gives up.
    fn isShareable(b: *const Builder, complex: Complex, depth: u8) bool {
        if (complex.is_never) return true;
        if (complex.lead != .none or depth > 4) return false;
        const subject = b.compounds.items[complex.compounds.end - 1];
        if (complex.compounds.len() > 1) switch (subject.combinator) {
            .descendant, .child => {},
            .next_sibling, .subsequent_sibling, .column => return false,
        };
        const parts = b.sheet.selectors;
        var i = subject.start;
        while (i < subject.end) : (i = b.prepared[i].next) {
            switch (b.prepared[i].tested()) {
                .any, .never, .tag, .id, .class, .attribute, .state, .not_state => {},
                .user_state, .nesting, .namespaced, .recalled => return false,
                .pseudo => switch (parts[i].pseudo_class.kind) {
                    .is, .where, .not => {
                        var at = i + 1;
                        while (at < parts[i].pseudo_class.end) : (at = parts[at].complex.end) {
                            if (!b.isShareable(b.complexes[at], depth + 1)) return false;
                        }
                    },
                    else => return false,
                },
            }
        }
        return true;
    }

    /// The user action pseudo-classes a compound holds outside any argument.
    fn userStatesOf(b: *const Builder, compound: Compound) Input.States {
        var states: Input.States = .empty;
        var i = compound.start;
        while (i < compound.end) : (i = b.prepared[i].next) {
            if (b.prepared[i].tested() == .user_state) states.insert(b.prepared[i].user_state);
        }
        return states;
    }

    /// Whether a compound tests its key and nothing else, so that every
    /// element in the key's bucket matches it. A `*` tests nothing.
    fn isOnlyKey(b: *const Builder, compound: Compound, key: Key) bool {
        var tests: u32 = 0;
        var i = compound.start;
        while (i < compound.end) : (i = partEnd(b.sheet.selectors, i)) {
            if (b.prepared[i].kind == .namespaced) return false;
            switch (b.sheet.selectors[i]) {
                .type => |t| if (t.name.start != t.name.end) {
                    tests += 1;
                },
                // A value to compare is more than the name it is filed by,
                // and a user validity more than the state.
                .attribute => |attribute| tests += if (attribute.matcher == .exists) 1 else 2,
                .pseudo_class => |pseudo| tests += if (userValidityOf(pseudo.kind) != null) 2 else 1,
                else => tests += 1,
            }
        }
        return tests == @intFromBool(key.kind != .universal);
    }

    /// Keeps the filter bits of the keys that the ancestors of the subject
    /// must have: those of each compound left of a descendant or a child
    /// combinator, nearest first. Every compound matches the subject, an
    /// ancestor of it, or a sibling of one of those, so a compound that
    /// matches an ancestor of any of them matches an ancestor of the
    /// subject. One left of a sibling combinator matches a sibling, which
    /// is no ancestor.
    fn noteAncestors(b: *const Builder, entry: *Entry, complex: Complex) void {
        const compounds = b.compounds.items[complex.compounds.start..complex.compounds.end];
        var k = compounds.len - 1;
        while (k > 0) {
            k -= 1;
            switch (compounds[k + 1].combinator) {
                .descendant, .child => {},
                .next_sibling, .subsequent_sibling, .column => continue,
            }
            var i = compounds[k].start;
            while (i < compounds[k].end) : (i = partEnd(b.sheet.selectors, i)) {
                const atom = b.prepared[i].atom;
                switch (b.sheet.selectors[i]) {
                    .id, .class => {},
                    .attribute => |attribute| if (attribute.namespace == .any) continue,
                    .type => if (atom == 0) continue,
                    else => continue,
                }
                if (entry.ancestor_len == max_ancestor_keys) return;
                entry.ancestors[entry.ancestor_len] = filterBit(atom);
                entry.ancestor_len += 1;
            }
        }
    }

    fn finish(b: *Builder) Allocator.Error!Index {
        const gpa = b.gpa;
        std.mem.sortUnstable(Filing, b.filings.items, {}, orderFiling);
        const order = try gpa.alloc(u32, b.filings.items.len);
        errdefer gpa.free(order);
        var index: Index = .{
            .sheet = b.sheet,
            .entries = &.{},
            .complexes = b.complexes,
            .compounds = &.{},
            .prepared = b.prepared,
            .values = &.{},
            .namespace_tests = b.namespace_tests,
            .parents = b.parents,
            .nested_groups = b.nested_groups,
            .scopes = b.scopes,
            .rule_scopes = if (b.scopes.len == 0) &.{} else b.scope_of,
            .order = order,
            .ids = .empty,
            .classes = .empty,
            .attributes = .empty,
            .tags = .empty,
            .states = .initFill(.empty),
            .universal = .empty,
            .has_ancestor_keys = false,
            .first_position_try = undefined,
        };
        errdefer {
            index.ids.deinit(gpa);
            index.classes.deinit(gpa);
            index.attributes.deinit(gpa);
            index.tags.deinit(gpa);
        }
        var start: u32 = 0;
        for (b.filings.items, 0..) |filing, i| {
            order[i] = filing.entry;
            const entry = b.entries.items[filing.entry];
            index.has_ancestor_keys = index.has_ancestor_keys or entry.ancestor_len > 0;
            const end: u32 = @intCast(i + 1);
            if (end < b.filings.items.len and std.meta.eql(b.filings.items[end].key, filing.key)) continue;
            const range: Sheet.Range = .{ .start = start, .end = end };
            start = end;
            switch (filing.key.kind) {
                .id => try index.ids.put(gpa, filing.key.atom, range),
                .class => try index.classes.put(gpa, filing.key.atom, range),
                .attribute => try index.attributes.put(gpa, filing.key.atom, range),
                .tag => try index.tags.put(gpa, filing.key.atom, range),
                .state => index.states.set(@fromBackingInt(@intCast(filing.key.atom)), range),
                .universal => index.universal = range,
            }
        }
        index.first_position_try = @intCast(b.entries.items.len);
        index.entries = try b.entries.toOwnedSlice(gpa);
        errdefer gpa.free(index.entries);
        index.compounds = try b.compounds.toOwnedSlice(gpa);
        errdefer gpa.free(index.compounds);
        index.values = try b.values.toOwnedSlice(gpa);
        return index;
    }

    /// By key, and in the order of the sheet within one key.
    fn orderFiling(_: void, x: Filing, y: Filing) bool {
        if (x.key.kind != y.key.kind) return @backingInt(x.key.kind) < @backingInt(y.key.kind);
        if (x.key.atom != y.key.atom) return x.key.atom < y.key.atom;
        return x.entry < y.entry;
    }
};

/// The index past a part and the arguments that follow it.
pub fn partEnd(parts: []const selector.Part, i: u32) u32 {
    return switch (parts[i]) {
        inline .pseudo_class, .pseudo_element => |pseudo| pseudo.end,
        else => i + 1,
    };
}

/// The whitespace of CSS and of Selectors' `~=`.
pub const whitespace = " \t\n\r\x0c";

/// Appends the value of an attribute selector, an ident or a string token,
/// with a string's quotes taken off and the escapes of either decoded, by
/// sections 4.3.4 and 4.3.7 of CSS Syntax Level 3.
pub fn decodeValue(gpa: Allocator, out: *std.ArrayList(u8), raw: []const u8) Allocator.Error!void {
    var text = raw;
    if (text.len > 0 and (text[0] == '"' or text[0] == '\'')) {
        const quote = text[0];
        text = text[1..];
        if (text.len > 0 and text[text.len - 1] == quote) text = text[0 .. text.len - 1];
    }
    var i: usize = 0;
    while (i < text.len) {
        // An escaped newline in a string is a line continuation.
        if (text[i] == '\\' and i + 1 < text.len and (text[i + 1] == '\n' or text[i + 1] == '\x0c')) {
            i += 2;
            continue;
        }
        if (text[i] == '\\' and i + 2 < text.len and text[i + 1] == '\r' and text[i + 2] == '\n') {
            i += 3;
            continue;
        }
        // A run starts at most one escape, and an escaped `\\` ends none.
        const from = if (text[i] == '\\') i + 2 else i + 1;
        const run_end = if (from >= text.len) text.len else std.mem.findScalarPos(u8, text, from, '\\') orelse text.len;
        var it: tokenizer.CodePoints = .{ .raw = text[i..run_end] };
        while (it.next()) |c| {
            var bytes: [4]u8 = undefined;
            try out.appendSlice(gpa, bytes[0 .. std.unicode.utf8Encode(c, &bytes) catch unreachable]);
        }
        i = run_end;
    }
}

const testing = std.testing;

test "a rule is filed under the most selective key of its subject" {
    const source =
        \\#save.button[type] { }
        \\button.primary[type] { }
        \\button[type="submit"] { }
        \\.card .title > button { }
        \\:disabled:hover { }
        \\:root { }
        \\a:hover { }
        \\::before { }
        \\:checked:first-child { }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);

    try testing.expectEqual(9, index.entries.len);
    try testing.expectEqualSlices(u32, &.{0}, index.bucket(&index.ids, @backingInt(Tape.Id.named("save"))));
    try testing.expectEqualSlices(u32, &.{1}, index.bucket(&index.classes, @backingInt(Tape.Class.named("primary"))));
    try testing.expectEqualSlices(u32, &.{2}, index.bucket(&index.attributes, @backingInt(Tape.Attribute.Name.named("type"))));
    try testing.expectEqualSlices(u32, &.{3}, index.bucket(&index.tags, @backingInt(Tape.Tag.named("button"))));
    try testing.expectEqualSlices(u32, &.{}, index.bucket(&index.classes, @backingInt(Tape.Class.named("button"))));
    // `:hover` is no key, so its rules go where the rest of their subject
    // puts them, and a pseudo-element goes nowhere.
    try testing.expectEqualSlices(u32, &.{4}, index.stateBucket(.disabled));
    try testing.expectEqualSlices(u32, &.{8}, index.stateBucket(.checked));
    try testing.expectEqualSlices(u32, &.{5}, index.universalBucket());
    try testing.expectEqualSlices(u32, &.{6}, index.bucket(&index.tags, @backingInt(Tape.Tag.named("a"))));
    try testing.expectEqual(2, index.tags.count());
    try testing.expectEqual(Input.States.initOne(.hover), index.entries[4].requires);
    try testing.expectEqual(Input.States.empty, index.entries[3].requires);
}

test "a rule that is its whole key matches with no check" {
    const source =
        \\.card { }
        \\*.card { }
        \\.card.raised { }
        \\button { }
        \\#save { }
        \\[open] { }
        \\[open=""] { }
        \\* { }
        \\:checked { }
        \\.list .card { }
        \\.x { & { } > .y { } }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    var full: [13]bool = undefined;
    for (index.entries, &full) |entry, *is_full| is_full.* = entry.is_full;
    try testing.expectEqualSlices(bool, &.{ true, true, false, true, true, true, false, true, true, false, true, false, false }, &full);
}

test "an entry keeps the keys its ancestors must have, and none for its siblings" {
    const source =
        \\.a .b > c { }
        \\.a + .b { }
        \\#x ~ .s .b { }
        \\#x .s ~ .b { }
        \\.a .b .c .d .e .f { }
        \\.a { }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    const a = filterBit(@backingInt(Tape.Class.named("a")));
    const b = filterBit(@backingInt(Tape.Class.named("b")));
    const s = filterBit(@backingInt(Tape.Class.named("s")));
    const x = filterBit(@backingInt(Tape.Id.named("x")));
    try testing.expectEqualSlices(u16, &.{ b, a }, index.entries[0].ancestors[0..index.entries[0].ancestor_len]);
    try testing.expectEqual(0, index.entries[1].ancestor_len);
    // `#x` matches a sibling of the ancestor `.s`, and in the next an
    // ancestor of the sibling `.s`.
    try testing.expectEqualSlices(u16, &.{s}, index.entries[2].ancestors[0..index.entries[2].ancestor_len]);
    try testing.expectEqualSlices(u16, &.{x}, index.entries[3].ancestors[0..index.entries[3].ancestor_len]);
    try testing.expectEqual(max_ancestor_keys, index.entries[4].ancestor_len);
    try testing.expect(index.has_ancestor_keys);

    var classes = try Sheet.parse(testing.allocator, ".a { } .b.c { }", null);
    defer classes.deinit(testing.allocator);
    var only_classes: Index = try .init(testing.allocator, &classes);
    defer only_classes.deinit(testing.allocator);
    try testing.expect(!only_classes.has_ancestor_keys);
}

test "nested rules know the rule around them, and rules in @scope are not filed" {
    const source =
        \\.a { color: red; .b { } @media (width > 1px) { > .c { } & .d { } } }
        \\@scope (.card) { .title { } }
        \\@layer base { .e { } }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    // `.a`, `.b`, `> .c`, `& .d`, `.title`, `.e`.
    try testing.expectEqual(6, index.entries.len);
    const rules = [_]u32{ index.entries[1].rule, index.entries[2].rule, index.entries[3].rule };
    for (rules) |rule| try testing.expectEqual(index.entries[0].rule, index.parents[rule]);
    try testing.expectEqual(Lead.parent, index.complexes[index.entries[1].selector].lead);
    try testing.expectEqual(Lead.parent, index.complexes[index.entries[2].selector].lead);
    try testing.expectEqual(selector.Combinator.child, index.compounds[index.complexes[index.entries[2].selector].compounds.start].combinator);
    try testing.expectEqual(Lead.none, index.complexes[index.entries[3].selector].lead);
    try testing.expectEqualSlices(u32, &.{}, index.bucket(&index.classes, @backingInt(Tape.Class.named("title"))));
    try testing.expectEqualSlices(u32, &.{5}, index.bucket(&index.classes, @backingInt(Tape.Class.named("e"))));
}

test "a group rule nested in a style rule is filed with that rule's selectors, CSS Nesting §nested-group-rules" {
    const source =
        \\.a, .b > .c { color: red; @media (width > 1px) { color: blue; .d { } gap: 1px } }
        \\.e { @supports (display: grid) { .f { } } @layer x { padding: 1px } }
        \\@media (width > 2px) { .g { } }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    // `.a`, `.b > .c`, the `@media` rule as `.a` and as `.b > .c`, `.d`,
    // `.e`, `.f`, the `@layer` rule as `.e`, and `.g`. The `@supports`
    // rule holds no declaration of its own, and the `@media` rule at the
    // top is no style rule's.
    try testing.expectEqual(9, index.entries.len);
    const media = index.entries[2].rule;
    try testing.expectEqual(Sheet.AtRule.media, sheet.rules[media].at);
    try testing.expectEqual(media, index.entries[3].rule);
    try testing.expectEqual(index.entries[0].selector, index.entries[2].selector);
    try testing.expectEqual(index.entries[1].selector, index.entries[3].selector);
    try testing.expect(index.nested_groups.isSet(media));
    try testing.expect(index.hasDeclarations(media));
    // What `&` stands for in `.a`, which is at the top.
    try testing.expectEqual(none, index.parents[media]);
    // `.d` is still nested in `.a, .b > .c`.
    try testing.expectEqual(index.entries[0].rule, index.parents[index.entries[4].rule]);
    const layer = index.entries[7].rule;
    try testing.expectEqual(Sheet.AtRule.layer, sheet.rules[layer].at);
    try testing.expect(!index.hasDeclarations(layer - 2));
    // Filed under `.c` and `.a` as the style rule's entries are.
    try testing.expectEqualSlices(u32, &.{ 1, 3 }, index.bucket(&index.classes, @backingInt(Tape.Class.named("c"))));
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, index.bucket(&index.classes, @backingInt(Tape.Class.named("a"))));
}

test "names and values are read with their escapes decoded" {
    const source =
        \\.sm\:p-4 { }
        \\[data-x="a\"b\
        \\c"] { }
        \\[data-y=\31 2] { }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var index: Index = try .init(testing.allocator, &sheet);
    defer index.deinit(testing.allocator);
    try testing.expectEqual(1, index.bucket(&index.classes, @backingInt(Tape.Class.named("sm:p-4"))).len);
    const values = [_][]const u8{ "a\"bc", "12" };
    for (index.entries[1..], values) |entry, expected| {
        const prepared = index.prepared[entry.selector + 1];
        try testing.expectEqualStrings(expected, index.values[prepared.value.start..prepared.value.end]);
    }
}

test idFromName {
    try testing.expectEqual(Tape.Id.named("increment"), idFromName("increment"));
}
