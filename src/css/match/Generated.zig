//! The entries of a sheet whose selectors end with `::before`, `::after` or
//! `::marker` (css-pseudo-4 §generated-content), filed by a key of their
//! subject compound as `Index` files entries, so that `Ui` can ask whether
//! the sheet may give an element a box. `items` files the entries that may
//! make an element a list item, whose marker is a box (css-lists-3 §3.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Index = @import("Index.zig");
const check = @import("check.zig");
const properties = @import("../properties.zig");
const tokenizer = @import("../tokenizer.zig");
const tree = @import("../tree.zig");
const Sheet = @import("../Sheet.zig");
const Tape = @import("../../Tape.zig");
const Generated = @This();

/// By key, and in the order of the sheet within one key.
filings: []const Filing = &.{},
/// Whether some entry is filed under an id or under no key. An element's id
/// is not among what `Tape.Declared` holds, so every element that declares
/// anything is then asked about.
is_unkeyed: bool = false,
/// The entries of elements whose rule may make them list items, by key as
/// `filings` are, each with `generated` set to `marker`.
items: []const Filing = &.{},
is_unkeyed_item: bool = false,
/// Whether a generated box may have boxes for pictures inside it, which no
/// selector matches.
holds_pictures: bool = false,

pub const empty: Generated = .{};

/// An entry of the index that makes a box, and where it is filed.
pub const Filing = struct {
    key: Key,
    /// As an index into the index's `entries`.
    entry: u32,
    generated: Tape.Generated,
    /// The box whose marker it is, or null for the marker of an element.
    around: ?Tape.Generated = null,
    /// Whether its rule may make the box a list item, which has a marker of its
    /// own.
    is_item: bool = false,
};

/// Where an entry is filed: as `Index` files the entries of elements.
pub const Key = struct {
    kind: Kind,
    atom: u64,

    pub const Kind = enum(u8) { id, class, attribute, tag, state, universal };
};

/// Files the entries of `index` that make a box.
pub fn init(gpa: Allocator, index: *const Index) Allocator.Error!Generated {
    const scoped = try scopedRules(gpa, index);
    defer gpa.free(scoped);
    const makes = try gpa.alloc(bool, index.sheet.rules.len);
    defer gpa.free(makes);
    findItems(index.sheet, makes);
    var filings: std.ArrayList(Filing) = .empty;
    defer filings.deinit(gpa);
    for (index.entries, 0..) |entry, i| {
        const complex = index.complexes[entry.selector];
        const generated = complex.generates orelse continue;
        if (complex.is_never or isOutOfScope(index, scoped, entry.rule)) continue;
        const subject = index.compounds[complex.compounds.end - 1];
        try filings.append(gpa, .{ .key = keyOf(index, subject.start, subject.end - complex.pseudoLen()), .entry = @intCast(i), .generated = generated, .around = complex.around, .is_item = makes[entry.rule] });
    }
    std.mem.sortUnstable(Filing, filings.items, {}, orderFiling);
    const owned = try filings.toOwnedSlice(gpa);
    errdefer gpa.free(owned);
    const items = try itemFilings(gpa, index, scoped, makes);
    return .{ .filings = owned, .is_unkeyed = hasUnkeyed(owned), .items = items, .is_unkeyed_item = hasUnkeyed(items) };
}

pub fn deinit(generated: *Generated, gpa: Allocator) void {
    gpa.free(generated.filings);
    gpa.free(generated.items);
    generated.* = undefined;
}

/// Whether an element or a generated box may be a list item.
pub fn makesItems(generated: *const Generated) bool {
    if (generated.items.len != 0) return true;
    return for (generated.filings) |filing| {
        if (filing.is_item) break true;
    } else false;
}

/// Whether the sheet makes no box, and no list item.
pub fn isEmpty(generated: *const Generated) bool {
    return generated.filings.len == 0 and generated.items.len == 0;
}

fn hasUnkeyed(filings: []const Filing) bool {
    for (filings) |filing| {
        if (filing.key.kind == .id or filing.key.kind == .universal) return true;
    }
    return false;
}

/// Writes to `makes` whether each rule of `sheet` declares a `display` that
/// names `list-item`, which may make what it matches a list item.
fn findItems(sheet: *const Sheet, makes: []bool) void {
    const display = comptime properties.lookup("display").?;
    for (sheet.rules, makes, 0..) |rule, *made, r| {
        made.* = false;
        if (rule.kind != .style) continue;
        made.* = declaresItem(sheet, display, rule.declarations);
        var inside = sheet.children(@intCast(r));
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) made.* = made.* or declaresItem(sheet, display, sheet.rules[child].declarations);
        }
    }
}

/// Files the entries of elements whose rule `makes` list items, by key.
fn itemFilings(gpa: Allocator, index: *const Index, scoped: []const bool, makes: []const bool) Allocator.Error![]const Filing {
    var filings: std.ArrayList(Filing) = .empty;
    defer filings.deinit(gpa);
    for (index.entries, 0..) |entry, i| {
        if (!makes[entry.rule] or isOutOfScope(index, scoped, entry.rule)) continue;
        const complex = index.complexes[entry.selector];
        if (complex.is_never or complex.generates != null or complex.typographic != null) continue;
        const subject = index.compounds[complex.compounds.end - 1];
        try filings.append(gpa, .{ .key = keyOf(index, subject.start, subject.end), .entry = @intCast(i), .generated = .marker });
    }
    std.mem.sortUnstable(Filing, filings.items, {}, orderFiling);
    return filings.toOwnedSlice(gpa);
}

/// Whether a declaration among those in `range` sets `display` to a value
/// that names `list-item`.
fn declaresItem(sheet: *const Sheet, display: properties.Name, range: Sheet.Range) bool {
    for (sheet.declarations[range.start..range.end]) |declaration| {
        if (declaration.property != display) continue;
        for (sheet.tokens[declaration.value.start..declaration.value.end]) |token| {
            if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(sheet.source), "list-item")) return true;
        }
    }
    return false;
}

/// Whether an entry filed under a key of an element that declares
/// `declared` may make it a list item, so that `Ui` declares its marker.
pub fn mayBeItem(generated: *const Generated, declared: Tape.Declared) bool {
    var finder: ItemFinder = .{};
    reachIn(generated.items, generated.is_unkeyed_item, declared, &finder) catch return true;
    return false;
}

const ItemFinder = struct {
    pub fn visit(_: *ItemFinder, _: Filing) error{Found}!void {
        return error.Found;
    }
};

/// Calls `visitor.visit(filing)` for each entry filed under a key of an
/// element that declares `declared`: those its classes, attributes, tag and
/// states reach, and those filed under an id or no key. Two calls for the
/// same element find the same entries in the same order.
pub fn reach(generated: *const Generated, declared: Tape.Declared, visitor: anytype) !void {
    return reachIn(generated.filings, generated.is_unkeyed, declared, visitor);
}

fn reachIn(filings: []const Filing, is_unkeyed: bool, declared: Tape.Declared, visitor: anytype) !void {
    if (filings.len == 0) return;
    for (declared.classes, 0..) |class, i| {
        // A class declared twice reaches its entries once.
        if (std.mem.findScalar(Tape.Class, declared.classes[0..i], class) != null) continue;
        try visitRun(filings, .{ .kind = .class, .atom = @backingInt(class) }, visitor);
    }
    for (declared.attributes, 0..) |attribute, i| {
        if (hasName(declared.attributes[0..i], attribute.name)) continue;
        try visitRun(filings, .{ .kind = .attribute, .atom = @backingInt(attribute.name) }, visitor);
    }
    if (declared.tag != .none) try visitRun(filings, .{ .kind = .tag, .atom = @backingInt(declared.tag) }, visitor);
    var states = declared.states.iterator();
    while (states.next()) |state| try visitRun(filings, .{ .kind = .state, .atom = @backingInt(state) }, visitor);
    if (!is_unkeyed) return;
    for (filings) |filing| {
        if (filing.key.kind == .id or filing.key.kind == .universal) try visitor.visit(filing);
    }
}

fn visitRun(filings: []const Filing, key: Key, visitor: anytype) !void {
    const start, const end = std.sort.equalRange(Filing, filings, key, orderKey);
    for (filings[start..end]) |filing| try visitor.visit(filing);
}

/// Appends to `rules` the entries that make the box `which` of `element`, or
/// that of its box `around` where it has one, and match the element, with the
/// user action pseudo-classes of their subjects left to the cascade.
pub fn match(
    generated: *const Generated,
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    which: Tape.Generated,
    around: ?Tape.Generated,
    rules: *std.ArrayList(u32),
) Allocator.Error!void {
    if (generated.filings.len == 0) return;
    var matcher: Matcher = .{ .gpa = gpa, .context = context, .element = element, .which = which, .around = around, .rules = rules };
    try generated.reach(context.declaredOf(element), &matcher);
}

const Matcher = struct {
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    which: Tape.Generated,
    around: ?Tape.Generated,
    rules: *std.ArrayList(u32),

    pub fn visit(matcher: *Matcher, filing: Filing) Allocator.Error!void {
        if (filing.generated != matcher.which or filing.around != matcher.around) return;
        if (!matcher.context.matchesGenerated(filing.entry, matcher.element)) return;
        try matcher.rules.append(matcher.gpa, filing.entry);
    }
};

/// The key of the parts from `start` to `end` of a subject compound, as
/// `Index` picks the key of a compound.
pub fn keyOf(index: *const Index, start: u32, end: u32) Key {
    var best: Key = .{ .kind = .universal, .atom = 0 };
    var i = start;
    while (i < end) : (i = index.prepared[i].next) {
        const prepared = index.prepared[i];
        if (index.sheet.selectors[i] == .attribute and index.sheet.selectors[i].attribute.namespace == .any) continue;
        const candidate: ?Key = switch (prepared.tested()) {
            .id => .{ .kind = .id, .atom = prepared.atom },
            .class => .{ .kind = .class, .atom = prepared.atom },
            .attribute => .{ .kind = .attribute, .atom = prepared.atom },
            .tag => .{ .kind = .tag, .atom = prepared.atom },
            .state => .{ .kind = .state, .atom = @backingInt(prepared.state) },
            else => null,
        };
        if (candidate) |key| {
            if (@backingInt(key.kind) < @backingInt(best.kind)) best = key;
        }
    }
    return best;
}

/// For each rule of the sheet, whether it is inside `@scope`.
pub fn scopedRules(gpa: Allocator, index: *const Index) Allocator.Error![]bool {
    const rules = index.sheet.rules;
    const scoped = try gpa.alloc(bool, rules.len);
    @memset(scoped, false);
    for (rules, 0..) |rule, i| {
        if (rule.kind == .at and rule.at == .scope) @memset(scoped[i + 1 .. rule.end], true);
    }
    return scoped;
}

/// Whether rule `rule`, which `scoped` says is inside `@scope` or not,
/// stands in no scope that can match, as `Index` files no element's entry
/// of such a rule.
fn isOutOfScope(index: *const Index, scoped: []const bool, rule: u32) bool {
    if (!scoped[rule]) return false;
    const in_scope = index.scopeOf(rule);
    return in_scope == Index.none or index.scopes[in_scope].is_invalid;
}

fn hasName(attributes: []const Tape.Attribute, name: Tape.Attribute.Name) bool {
    for (attributes) |attribute| {
        if (attribute.name == name) return true;
    }
    return false;
}

fn orderFiling(_: void, x: Filing, y: Filing) bool {
    if (x.key.kind != y.key.kind) return @backingInt(x.key.kind) < @backingInt(y.key.kind);
    if (x.key.atom != y.key.atom) return x.key.atom < y.key.atom;
    return x.entry < y.entry;
}

fn orderKey(key: Key, filing: Filing) std.math.Order {
    if (key.kind != filing.key.kind) return std.math.order(@backingInt(key.kind), @backingInt(filing.key.kind));
    return std.math.order(key.atom, filing.key.atom);
}
