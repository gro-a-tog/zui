//! The custom properties that the elements of a window compute from a sheet
//! read at run time, each set of them kept once.
//!
//! A custom property inherits, and its computed value is its specified
//! value with each `var()` substituted (css-variables-1
//! §defining-variables). So a set of them is named by an index, `Map`, as
//! `inherit.Groups` names a group of inherited values, and an element that
//! declares none takes its parent's index with no work. One that declares
//! some takes the map that `step` finds from its parent's and its own
//! declarations: the parent's properties, less those its own replace, with
//! each of its own substituted by `values.Substitution`, which makes a
//! custom property that takes part in a cycle guaranteed-invalid. A
//! guaranteed-invalid custom property is in no map: it is the initial
//! value, which a `var()` reads as missing and takes its fallback for.
//!
//! The tokens of a value point into the sheet's source, so the maps belong
//! to one sheet, and `reset` forgets them when the sheet changes.
//!
//! Modelled on `inherit.Groups`, which follows std/array_hash_map.zig: an
//! entry's index names it, and a hash finds it again, so a frame that finds
//! every map from the frame before allocates nothing. The maps' properties
//! and tokens live in a `std.heap.ArenaAllocator`, as `classes.Compiled`
//! keeps the grid's lists, since a map is never freed alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tokenizer = @import("../tokenizer.zig");
const values = @import("../values.zig");
const Token = tokenizer.Token;
const Customs = @This();

/// The maps past the empty one, whose index is one more than their
/// entry's.
maps: std.ArrayList(Entry) = .empty,
/// The last map kept of each hash, which chains to the others of it.
by_hash: std.AutoHashMapUnmanaged(u64, Map) = .empty,
/// Where the maps keep their properties and tokens.
data: std.heap.ArenaAllocator.State = .init,
/// Room for `step` and `substitute`: the properties a substitution reads,
/// one memo for each, the tokens it writes, and the properties a step
/// finds.
scratch: std.ArrayList(values.Custom) = .empty,
memo: std.ArrayList(values.Substitution.Memo) = .empty,
buffer: []Token = &.{},
found: std.ArrayList(values.Custom) = .empty,

pub const empty: Customs = .{};

/// A map of `Customs`, by its index.
pub const Map = enum(u32) {
    /// No custom property, which the root's parent has.
    empty = 0,
    _,
};

/// What one declaration of the element says of a custom property, its
/// CSS-wide keywords resolved by the cascade.
pub const Own = struct {
    /// Its name as written.
    name: []const u8,
    /// Its value's tokens, or null for the guaranteed-invalid value, which
    /// `initial` gives.
    value: ?[]const Token,
};

const Entry = struct {
    properties: []const values.Custom,
    hash: u64,
    /// The map kept before it with the same hash.
    next: ?Map,
};

/// The tokens a value may hold once its `var()` are substituted. A longer
/// one is guaranteed-invalid, as css-values-5 §long-substitution allows,
/// and as a class compiled from a sheet takes it.
pub const max_substituted = 4096;

pub fn deinit(customs: *Customs, gpa: Allocator) void {
    customs.maps.deinit(gpa);
    customs.by_hash.deinit(gpa);
    customs.data.promote(gpa).deinit();
    customs.scratch.deinit(gpa);
    customs.memo.deinit(gpa);
    gpa.free(customs.buffer);
    customs.found.deinit(gpa);
    customs.* = undefined;
}

/// Forgets every map, whose tokens point into a sheet that went, and keeps
/// the room.
pub fn reset(customs: *Customs, gpa: Allocator) void {
    customs.maps.clearRetainingCapacity();
    customs.by_hash.clearRetainingCapacity();
    var arena = customs.data.promote(gpa);
    _ = arena.reset(.retain_capacity);
    customs.data = arena.state;
}

/// The properties of `map`, each named once.
pub fn get(customs: *const Customs, map: Map) []const values.Custom {
    if (map == .empty) return &.{};
    return customs.maps.items[@backingInt(map) - 1].properties;
}

/// The map of an element whose parent has `parent` and whose own
/// declarations of custom properties, one for each name, are `own`.
/// `source` is the sheet's text, which the tokens point into.
pub fn step(customs: *Customs, gpa: Allocator, source: []const u8, parent: Map, own: []const Own) Allocator.Error!Map {
    if (own.len == 0) return parent;
    try customs.ensureRoom(gpa);
    const inherited = customs.get(parent);
    // The parent's properties that the element does not declare, then its
    // own, which `values.Substitution` finds before the parent's.
    customs.scratch.clearRetainingCapacity();
    try customs.scratch.ensureTotalCapacity(gpa, inherited.len + own.len);
    for (inherited) |property| {
        if (!isDeclared(own, property.name)) customs.scratch.appendAssumeCapacity(property);
    }
    const kept = customs.scratch.items.len;
    for (own) |declared| {
        if (declared.value) |tokens| customs.scratch.appendAssumeCapacity(.{ .name = declared.name, .value = tokens });
    }
    try customs.memo.resize(gpa, customs.scratch.items.len);
    @memset(customs.memo.items, .{});
    var substitution: values.Substitution = .{ .source = source, .properties = customs.scratch.items, .memo = customs.memo.items, .buffer = customs.buffer };
    customs.found.clearRetainingCapacity();
    try customs.found.ensureTotalCapacity(gpa, customs.scratch.items.len);
    customs.found.appendSliceAssumeCapacity(customs.scratch.items[0..kept]);
    for (customs.scratch.items[kept..]) |declared| {
        switch (substitution.computed(declared.name)) {
            .tokens => |tokens| customs.found.appendAssumeCapacity(.{ .name = declared.name, .value = tokens }),
            .invalid, .context => {},
        }
    }
    std.mem.sort(values.Custom, customs.found.items, source, isNamedBefore);
    return customs.intern(gpa, source, customs.found.items);
}

/// Substitutes each `var()` of `tokens` with the properties of `map`.
/// The tokens it returns hold until the next call.
pub fn substitute(customs: *Customs, gpa: Allocator, source: []const u8, map: Map, tokens: []const Token) Allocator.Error!values.Substitution.Result {
    try customs.ensureRoom(gpa);
    const properties = customs.get(map);
    try customs.memo.resize(gpa, properties.len);
    @memset(customs.memo.items, .{});
    var substitution: values.Substitution = .{ .source = source, .properties = properties, .memo = customs.memo.items, .buffer = customs.buffer };
    return substitution.substitute(tokens);
}

fn ensureRoom(customs: *Customs, gpa: Allocator) Allocator.Error!void {
    if (customs.buffer.len == 0) customs.buffer = try gpa.alloc(Token, max_substituted);
}

fn isDeclared(own: []const Own, name: []const u8) bool {
    for (own) |declared| {
        if (values.eqlCustomName(declared.name, name)) return true;
    }
    return false;
}

fn isNamedBefore(_: []const u8, a: values.Custom, b: values.Custom) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

/// The map that holds `properties`, sorted by name: one kept before that
/// holds the same, or else a copy.
fn intern(customs: *Customs, gpa: Allocator, source: []const u8, properties: []const values.Custom) Allocator.Error!Map {
    if (properties.len == 0) return .empty;
    const hash = hashOf(source, properties);
    var at = customs.by_hash.get(hash);
    while (at) |map| : (at = customs.maps.items[@backingInt(map) - 1].next) {
        if (eqlProperties(source, customs.get(map), properties)) return map;
    }
    try customs.maps.ensureUnusedCapacity(gpa, 1);
    try customs.by_hash.ensureUnusedCapacity(gpa, 1);
    var arena = customs.data.promote(gpa);
    defer customs.data = arena.state;
    const data = arena.allocator();
    const copy = try data.alloc(values.Custom, properties.len);
    for (properties, copy) |property, *slot| slot.* = .{ .name = property.name, .value = try data.dupe(Token, property.value.?) };
    const map: Map = @fromBackingInt(@as(u32, @intCast(customs.maps.items.len + 1)));
    customs.maps.appendAssumeCapacity(.{ .properties = copy, .hash = hash, .next = customs.by_hash.get(hash) });
    customs.by_hash.putAssumeCapacity(hash, map);
    return map;
}

/// A hash of the names and the tokens of `properties`, whitespace as one.
fn hashOf(source: []const u8, properties: []const values.Custom) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    for (properties) |property| {
        hasher.update(property.name);
        hasher.update(&.{0});
        for (property.value.?) |token| {
            hasher.update(&.{@backingInt(token.tag)});
            if (token.tag != .whitespace) hasher.update(token.loc.slice(source));
        }
        hasher.update(&.{0});
    }
    return hasher.final();
}

fn eqlProperties(source: []const u8, a: []const values.Custom, b: []const values.Custom) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name)) return false;
        if (!eqlTokens(source, x.value.?, y.value.?)) return false;
    }
    return true;
}

/// Whether two values hold the same tokens, each run of whitespace as one.
pub fn eqlTokens(source: []const u8, a: []const Token, b: []const Token) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (x.tag != y.tag) return false;
        if (x.tag != .whitespace and !std.mem.eql(u8, x.loc.slice(source), y.loc.slice(source))) return false;
    }
    return true;
}

const testing = std.testing;

/// The tokens of `text`, which must outlive them.
fn tokenize(text: [:0]const u8, buffer: []Token) []const Token {
    var t: tokenizer.Tokenizer = .init(text);
    var len: usize = 0;
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
        len += 1;
    }
    return buffer[0..len];
}

/// The tokens of `tokens` that lie inside the first `part` of `source`.
fn tokensOf(source: []const u8, tokens: []const Token, part: []const u8) []const Token {
    const start = std.mem.find(u8, source, part).?;
    var first: usize = 0;
    while (tokens[first].loc.start < start) first += 1;
    var last = first;
    while (last < tokens.len and tokens[last].loc.end <= start + part.len) last += 1;
    return tokens[first..last];
}

fn expectValue(source: []const u8, customs: *const Customs, map: Map, name: []const u8, expected: ?[]const u8) !void {
    for (customs.get(map)) |property| {
        if (!values.eqlCustomName(property.name, name)) continue;
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (property.value.?) |token| try text.appendSlice(testing.allocator, token.loc.slice(source));
        return testing.expectEqualStrings(expected orelse return error.TestUnexpectedResult, text.items);
    }
    if (expected != null) return error.TestUnexpectedResult;
}

test "a custom property inherits, and an element's own replaces its parent's" {
    // css-variables-1 §defining-variables: `:root { --color: blue }`,
    // `div { --color: green }`, and a `p` inside the `div`.
    const source = "blue green";
    var buffer: [4]Token = undefined;
    const tokens = tokenize(source, &buffer);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const root = try customs.step(testing.allocator, source, .empty, &.{.{ .name = "--color", .value = tokensOf(source, tokens, "blue") }});
    const div = try customs.step(testing.allocator, source, root, &.{.{ .name = "--color", .value = tokensOf(source, tokens, "green") }});
    const p = try customs.step(testing.allocator, source, div, &.{});
    try testing.expectEqual(div, p);
    try expectValue(source, &customs, root, "--color", "blue");
    try expectValue(source, &customs, p, "--color", "green");
    // Declaring the same again finds the same map.
    try testing.expectEqual(div, try customs.step(testing.allocator, source, root, &.{.{ .name = "--color", .value = tokensOf(source, tokens, "green") }}));
    try testing.expectEqual(2, customs.maps.items.len);
}

test "an element's var() reads its own properties and its parent's, a cycle is guaranteed-invalid, and initial removes one" {
    const source = "10px var(--a) var(--c) var(--b) calc(var(--two) + 20px) calc(var(--one) - 20px) var(--a, 3px)";
    var buffer: [64]Token = undefined;
    const tokens = tokenize(source, &buffer);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const root = try customs.step(testing.allocator, source, .empty, &.{.{ .name = "--a", .value = tokensOf(source, tokens, "10px") }});
    const child = try customs.step(testing.allocator, source, root, &.{
        .{ .name = "--b", .value = tokensOf(source, tokens, "var(--a)") },
        .{ .name = "--c", .value = tokensOf(source, tokens, "var(--c)") },
        .{ .name = "--d", .value = tokensOf(source, tokens, "var(--b)") },
    });
    // `--b` takes the parent's `--a`, `--c` reads itself, and `--d` reads
    // `--b`.
    try expectValue(source, &customs, child, "--b", "10px");
    try expectValue(source, &customs, child, "--c", null);
    try expectValue(source, &customs, child, "--d", "10px");
    try expectValue(source, &customs, child, "--a", "10px");
    // css-variables-1's example of `--one` and `--two`.
    const cyclic = try customs.step(testing.allocator, source, .empty, &.{
        .{ .name = "--one", .value = tokensOf(source, tokens, "calc(var(--two) + 20px)") },
        .{ .name = "--two", .value = tokensOf(source, tokens, "calc(var(--one) - 20px)") },
    });
    try testing.expectEqual(Map.empty, cyclic);
    // `initial` removes the parent's, so a `var()` takes its fallback.
    const removed = try customs.step(testing.allocator, source, root, &.{.{ .name = "--a", .value = null }});
    try testing.expectEqual(Map.empty, removed);
    const fallback = try customs.substitute(testing.allocator, source, removed, tokensOf(source, tokens, "var(--a, 3px)"));
    try testing.expectEqualStrings("3px", fallback.tokens[0].loc.slice(source));
}
