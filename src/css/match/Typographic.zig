//! The entries of a sheet whose selectors end with `::first-line` or
//! `::first-letter`, the typographic pseudo-elements of css-pseudo-4 §2,
//! filed by a key of their subject compound as `Generated` files the
//! entries of `::before` and `::after`. Neither names an element, and
//! neither makes one: the cascade asks it for the rules of the first line
//! and the first letter of a block, which match against the block. So
//! with `::placeholder` and `::selection`, and with `::backdrop`, whose
//! rules match against the modal dialog it lies under.
//!
//! An entry inside `@scope`, or whose selector holds a part that matches
//! nothing, is not filed.
//!
//! Modelled on `Generated`, and so on std/zig/Ast.zig: one list built by
//! `init` and freed by `deinit`, sorted by key, whose runs for one key
//! `std.sort.equalRange` finds, as std/sort.zig gives them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Generated = @import("Generated.zig");
const Index = @import("Index.zig");
const check = @import("check.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const Typographic = @This();

/// By key, and in the order of the sheet within one key.
filings: []const Filing = &.{},

pub const empty: Typographic = .{};

/// Which pseudo-element an entry styles: the typographic ones of
/// css-pseudo-4 §2, the placeholder or the selection of a text field
/// (§4.1 and §3.1), which `field` asks the cascade for, or the backdrop of
/// a modal dialog (css-position-4 §4), which `Matched` gives the element
/// that src/modal.zig declares for it.
pub const Which = enum(u8) { first_line, first_letter, placeholder, selection, backdrop };

/// An entry of the index that styles a first line or a first letter, and
/// where it is filed.
pub const Filing = struct {
    key: Generated.Key,
    /// As an index into the index's `entries`.
    entry: u32,
    which: Which,
};

/// Files the entries of `index` that style a first line or a first letter.
pub fn init(gpa: Allocator, index: *const Index) Allocator.Error!Typographic {
    const scoped = try Generated.scopedRules(gpa, index);
    defer gpa.free(scoped);
    var filings: std.ArrayList(Filing) = .empty;
    defer filings.deinit(gpa);
    for (index.entries, 0..) |entry, i| {
        const complex = index.complexes[entry.selector];
        const which = complex.typographic orelse continue;
        if (complex.is_never or scoped[entry.rule]) continue;
        const subject = index.compounds[complex.compounds.end - 1];
        try filings.append(gpa, .{ .key = Generated.keyOf(index, subject.start, subject.end - 1), .entry = @intCast(i), .which = which });
    }
    std.mem.sort(Filing, filings.items, {}, orderFiling);
    return .{ .filings = try filings.toOwnedSlice(gpa) };
}

pub fn deinit(typographic: *Typographic, gpa: Allocator) void {
    gpa.free(typographic.filings);
    typographic.* = undefined;
}

/// Whether the sheet styles no first line and no first letter.
pub fn isEmpty(typographic: *const Typographic) bool {
    for (typographic.filings) |filing| {
        if (filing.which == .first_line or filing.which == .first_letter) return false;
    }
    return true;
}

/// Whether the sheet styles the pseudo-element `which` of some element.
pub fn has(typographic: *const Typographic, which: Which) bool {
    for (typographic.filings) |filing| {
        if (filing.which == which) return true;
    }
    return false;
}

/// Appends to `rules` the entries that style the pseudo-element `which` of
/// `element` and match it, with the user action pseudo-classes of their
/// subjects left to the cascade, as `check.Context.matchesTypographic` has it.
/// Each entry comes once, in one order, so that two calls for the same
/// element find the same entries in the same order.
pub fn match(
    typographic: *const Typographic,
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    which: Which,
    rules: *std.ArrayList(u32),
) Allocator.Error!void {
    if (typographic.filings.len == 0) return;
    const declared = context.declaredOf(element);
    const start = rules.items.len;
    for (declared.classes, 0..) |class, i| {
        // A class declared twice reaches its entries once.
        if (std.mem.findScalar(Tape.Class, declared.classes[0..i], class) != null) continue;
        try typographic.matchRun(gpa, context, element, which, .{ .kind = .class, .atom = @backingInt(class) }, rules);
    }
    for (declared.attributes, 0..) |attribute, i| {
        if (hasName(declared.attributes[0..i], attribute.name)) continue;
        try typographic.matchRun(gpa, context, element, which, .{ .kind = .attribute, .atom = @backingInt(attribute.name) }, rules);
    }
    if (declared.tag != .none) try typographic.matchRun(gpa, context, element, which, .{ .kind = .tag, .atom = @backingInt(declared.tag) }, rules);
    var states = declared.states.iterator();
    while (states.next()) |state| try typographic.matchRun(gpa, context, element, which, .{ .kind = .state, .atom = @backingInt(state) }, rules);
    // An element's id is not among what it declares, so the entries filed
    // under an id are checked as those under no key are.
    for (typographic.filings) |filing| {
        if (filing.key.kind != .id and filing.key.kind != .universal) continue;
        try typographic.offer(gpa, context, element, which, filing, rules);
    }
    // The cascade ranks the entries by the sheet's order, so they go in it.
    std.mem.sort(u32, rules.items[start..], {}, std.sort.asc(u32));
}

fn matchRun(
    typographic: *const Typographic,
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    which: Which,
    key: Generated.Key,
    rules: *std.ArrayList(u32),
) Allocator.Error!void {
    const start, const end = std.sort.equalRange(Filing, typographic.filings, key, orderKey);
    for (typographic.filings[start..end]) |filing| try typographic.offer(gpa, context, element, which, filing, rules);
}

fn offer(
    _: *const Typographic,
    gpa: Allocator,
    context: *check.Context,
    element: tree.Element,
    which: Which,
    filing: Filing,
    rules: *std.ArrayList(u32),
) Allocator.Error!void {
    if (filing.which != which) return;
    if (!context.matchesTypographic(filing.entry, element)) return;
    try rules.append(gpa, filing.entry);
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

fn orderKey(key: Generated.Key, filing: Filing) std.math.Order {
    if (key.kind != filing.key.kind) return std.math.order(@backingInt(key.kind), @backingInt(filing.key.kind));
    return std.math.order(key.atom, filing.key.atom);
}

const testing = std.testing;
const Matched = @import("Matched.zig");
const Outline = @import("Outline.zig");
const Sheet = @import("../Sheet.zig");

/// Fails unless the entries of `source` that style the pseudo-element
/// `which` of each line of `outline` named in `expected` are those listed
/// beside it, by their place in the sheet, and every other line has none.
fn expectPseudo(outline: *const Outline, source: [:0]const u8, which: Which, expected: []const struct { []const u8, []const u32 }) !void {
    const gpa = testing.allocator;
    var sheet = try Sheet.parse(gpa, source, null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var matched: Matched = .{};
    defer matched.deinit(gpa);
    const core = &outline.window.core;
    try matched.refresh(gpa, core, &index);
    var found: std.ArrayList(u32) = .empty;
    defer found.deinit(gpa);
    for (outline.lines, outline.elements) |line, element| {
        if (line.text != null) continue;
        // No entry of a pseudo-element matches the element itself.
        for (matched.rulesOf(element)) |entry| try testing.expect(index.complexes[index.entries[entry].selector].typographic == null);
        found.clearRetainingCapacity();
        try matched.matchPseudo(gpa, core, &index, element, which, &found);
        const wanted: []const u32 = for (expected) |pair| {
            if (std.mem.eql(u8, pair[0], line.name)) break pair[1];
        } else &.{};
        testing.expectEqualSlices(u32, wanted, found.items) catch |err| {
            std.debug.print("{s} of {s}\n", .{ @tagName(which), line.name });
            return err;
        };
    }
}

test "a first line and a first letter take the rules whose selector without them matches the block, and no element takes them" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .name = "page", .tag = "div" },
        .{ .depth = 1, .name = "lead", .tag = "p", .classes = &.{"lead"} },
        .{ .depth = 2, .text = "Words" },
        .{ .depth = 1, .name = "other", .tag = "p", .id = "other" },
    });
    defer outline.deinit(testing.allocator);
    const source =
        \\p::first-line { color: red }
        \\.lead::first-letter { color: red }
        \\#other::first-line { color: red }
        \\div > p:first-child::first-line { color: red }
        \\p::first-line::after { color: red }
        \\p::before { color: red }
        \\p:first-letter { color: red }
        \\p { color: blue }
    ;
    try expectPseudo(&outline, source, .first_line, &.{ .{ "lead", &.{ 0, 3 } }, .{ "other", &.{ 0, 2 } } });
    try expectPseudo(&outline, source, .first_letter, &.{ .{ "lead", &.{ 1, 6 } }, .{ "other", &.{6} } });
    for ([_][:0]const u8{ "p::first-line {}", ".lead::first-letter {}", "::first-line {}", "p:first-line {}" }) |only| try outline.expect(only, &.{});
}

test "a user action before a first line is left to the cascade, which reads it of the block" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .name = "lead", .tag = "p" },
    });
    defer outline.deinit(testing.allocator);
    const gpa = testing.allocator;
    var sheet = try Sheet.parse(gpa, "p:hover::first-line { color: red }", null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    try testing.expect(index.entries[0].requires.contains(.hover));
    try expectPseudo(&outline, "p:hover::first-line { color: red }", .first_line, &.{.{ "lead", &.{0} }});
}
