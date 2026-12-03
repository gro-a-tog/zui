//! The custom properties that the elements of a window compute from a sheet
//! read at run time and from what their bodies declare, each set of them
//! kept once.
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
//! A property the sheet registers with `@property`
//! (css-properties-values-api-1 §2) is not inherited when its registration
//! says so, its computed value is the one `registered.compute` gives its
//! syntax, and a value its syntax does not take makes it invalid at
//! computed-value time, so that it inherits or takes its initial value. A
//! registered property in no map has its initial value, which `step` and
//! `substitute` hand a substitution before the map's properties.
//!
//! The tokens of a value point into one text. While no body declared a
//! value and no registration computed one, that text is the sheet's
//! source. Then `declare` copies the sheet's source into `text` and puts
//! each value after it, tokenized, so that a token of the sheet points to
//! the same bytes in either and a map holds tokens of both: every reader
//! of a map's tokens reads them from `sourceOf`. `reset` forgets the maps
//! and the text when the sheet changes, and `forget`, which the cascade
//! calls once `isFull`, forgets them while the sheet stays, since values
//! that change in every frame would grow them for as long as they change.
//!
//! Modelled on `inherit.Groups`, which follows std/array_hash_map.zig: an
//! entry's index names it, and a hash finds it again, so a frame that finds
//! every map from the frame before allocates nothing. The maps' properties
//! and tokens live in a `std.heap.ArenaAllocator`, as `classes.Compiled`
//! keeps the grid's lists, since a map is never freed alone. The values in
//! `text` are found by their bytes with `std.hash_map.StringIndexContext`,
//! as std's own string tables find theirs.

const std = @import("std");
const Allocator = std.mem.Allocator;
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const values = @import("../values.zig");
const Token = tokenizer.Token;
const Customs = @This();

/// The maps past the empty one, whose index is one more than their
/// entry's.
maps: std.ArrayList(Entry) = .empty,
/// The last map kept of each hash, which chains to the others of it.
by_hash: std.AutoHashMapUnmanaged(u64, Map) = .empty,
/// Where the maps keep their names, properties and tokens.
data: std.heap.ArenaAllocator.State = .init,
/// Room for `step` and `substitute`: the properties a substitution reads,
/// one memo for each, the tokens it writes, the properties a step finds,
/// and the values it computes for registered properties.
scratch: std.ArrayList(values.Custom) = .empty,
memo: std.ArrayList(values.Substitution.Memo) = .empty,
buffer: []Token = &.{},
found: std.ArrayList(values.Custom) = .empty,
computed: std.ArrayList(Computed) = .empty,
/// Empty, or a copy of the sheet's source and a NUL, then each value that
/// `declare` keeps and a NUL after it, where the tokenizer stops.
text: std.ArrayList(u8) = .empty,
/// The tokens of the values in `text`, each value's in one run.
tokens: std.ArrayList(Token) = .empty,
/// Each value in `text`, by where it starts, found again by its bytes.
by_bytes: std.HashMapUnmanaged(u32, Sheet.Range, std.hash_map.StringIndexContext, std.hash_map.default_max_load_percentage) = .empty,
/// How many bytes of `text` the sheet's source and its NUL take.
sheet_len: u32 = 0,
/// The properties the sheet registers, with their initial values.
registrations: []Registration = &.{},
/// Room for what a substitution reads: the initial values of the
/// registered properties a map lacks, and then the map's properties.
with_initials: std.ArrayList(values.Custom) = .empty,
/// How many maps the customs keep before `isFull`, and how many bytes of
/// values past the sheet's source are 16 times as many.
limit: usize = 4096,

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

/// What `registered.Registration` registers, with its initial value
/// computed and kept in `text`.
pub const Registration = struct {
    name: []const u8,
    syntax: registered.Syntax,
    inherits: bool,
    /// The tokens of its initial value in the sheet, or null for none.
    sheet_initial: ?Sheet.Range,
    /// Its computed initial value, a run of `tokens`, or null for the
    /// guaranteed-invalid value.
    initial: ?Sheet.Range = null,
};

const Entry = struct {
    properties: []const values.Custom,
    hash: u64,
    /// The map kept before it with the same hash.
    next: ?Map,
    /// Whether it holds a registered property that does not inherit, which
    /// an element inside one that has it does not take.
    resets: bool,
};

/// A computed value of a registered property that `step` found, by its
/// place in `found`: a run of `tokens`, or null to take it out.
const Computed = struct { at: u32, run: ?Sheet.Range };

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
    customs.computed.deinit(gpa);
    customs.text.deinit(gpa);
    customs.tokens.deinit(gpa);
    customs.by_bytes.deinit(gpa);
    gpa.free(customs.registrations);
    customs.with_initials.deinit(gpa);
    customs.* = undefined;
}

/// Forgets every map, whose tokens point into a sheet that went, every
/// value and every registration, and keeps the room.
pub fn reset(customs: *Customs, gpa: Allocator) void {
    customs.forgetMaps(gpa);
    gpa.free(customs.registrations);
    customs.registrations = &.{};
}

/// Forgets every map and every value, as `reset` does, and keeps the
/// registrations of `sheet`, the sheet they came from, with their initial
/// values computed again.
pub fn forget(customs: *Customs, gpa: Allocator, sheet: *const Sheet) Allocator.Error!void {
    customs.forgetMaps(gpa);
    for (customs.registrations) |*registration| registration.initial = null;
    try customs.computeInitials(gpa, sheet);
}

fn forgetMaps(customs: *Customs, gpa: Allocator) void {
    customs.maps.clearRetainingCapacity();
    customs.by_hash.clearRetainingCapacity();
    var arena = customs.data.promote(gpa);
    _ = arena.reset(.retain_capacity);
    customs.data = arena.state;
    customs.text.clearRetainingCapacity();
    customs.tokens.clearRetainingCapacity();
    customs.by_bytes.clearRetainingCapacity();
    customs.sheet_len = 0;
}

/// Whether the customs hold more maps or values than `limit` allows, after
/// which the cascade calls `forget` and computes every map again.
pub fn isFull(customs: *const Customs) bool {
    return customs.maps.items.len > customs.limit or customs.text.items.len - customs.sheet_len > 16 * customs.limit;
}

/// Takes the registrations of `sheet`'s `@property` rules, over any taken
/// before, and computes their initial values.
pub fn register(customs: *Customs, gpa: Allocator, sheet: *const Sheet) Allocator.Error!void {
    const read = try registered.read(gpa, sheet);
    defer gpa.free(read);
    const list = try gpa.alloc(Registration, read.len);
    for (read, list) |one, *registration| registration.* = .{ .name = one.name, .syntax = one.syntax, .inherits = one.inherits, .sheet_initial = one.initial };
    gpa.free(customs.registrations);
    customs.registrations = list;
    try customs.computeInitials(gpa, sheet);
}

fn computeInitials(customs: *Customs, gpa: Allocator, sheet: *const Sheet) Allocator.Error!void {
    for (customs.registrations) |*registration| {
        const range = registration.sheet_initial orelse continue;
        const tokens = sheet.tokens[range.start..range.end];
        var out: [max_written]u8 = undefined;
        const written = switch (registered.compute(registration.syntax, tokens, sheet.source)) {
            .typed => |typed| writeTyped(typed, &out) orelse continue,
            .kept => sheet.source[tokens[0].loc.start..tokens[tokens.len - 1].loc.end],
            .invalid => continue,
        };
        registration.initial = try customs.declare(gpa, sheet.source, written);
    }
}

/// The longest text a typed value writes.
const max_written = 96;

fn writeTyped(typed: registered.Typed, out: *[max_written]u8) ?[]const u8 {
    var w: std.Io.Writer = .fixed(out);
    typed.format(&w) catch return null;
    return w.buffered();
}

/// The registration of the custom property `name`, or null.
pub fn registrationOf(customs: *const Customs, name: []const u8) ?*const Registration {
    for (customs.registrations) |*registration| {
        if (values.eqlCustomName(registration.name, name)) return registration;
    }
    return null;
}

/// The text the tokens of every map and every value point into, of a
/// window whose sheet's source is `sheet_source`.
pub fn sourceOf(customs: *const Customs, sheet_source: []const u8) []const u8 {
    return if (customs.text.items.len == 0) sheet_source else customs.text.items;
}

/// The tokens of the run `range` of `tokens`, which hold until the next
/// `declare`.
pub fn tokensOf(customs: *const Customs, range: Sheet.Range) []const Token {
    return customs.tokens.items[range.start..range.end];
}

/// Keeps `value`, CSS text that a body declared or a computation wrote, as
/// the tokens of a custom property's value, and returns their run in
/// `tokens`, or null when it is no `<declaration-value>` (css-syntax-3
/// §any-value): one with a bad string or url, a bracket that does not
/// pair, a semicolon or a `!` outside any block, or a NUL. The whitespace
/// around it goes, as it does around a declaration's value. A value kept
/// before is found again, so a frame that declares the values of the frame
/// before allocates nothing.
pub fn declare(customs: *Customs, gpa: Allocator, sheet_source: []const u8, value: []const u8) Allocator.Error!?Sheet.Range {
    const trimmed = std.mem.trim(u8, value, " \t\n\r\x0c");
    if (std.mem.findScalar(u8, trimmed, 0) != null) return null;
    if (customs.by_bytes.getAdapted(trimmed, std.hash_map.StringIndexAdapter{ .bytes = &customs.text })) |run| return run;
    if (customs.text.items.len == 0) {
        try customs.text.ensureTotalCapacity(gpa, sheet_source.len + 1 + trimmed.len + 1);
        customs.text.appendSliceAssumeCapacity(sheet_source);
        customs.text.appendAssumeCapacity(0);
        customs.sheet_len = @intCast(customs.text.items.len);
    }
    try customs.by_bytes.ensureUnusedCapacityContext(gpa, 1, .{ .bytes = &customs.text });
    const start: u32 = @intCast(customs.text.items.len);
    try customs.text.ensureUnusedCapacity(gpa, trimmed.len + 1);
    customs.text.appendSliceAssumeCapacity(trimmed);
    customs.text.appendAssumeCapacity(0);
    const first: u32 = @intCast(customs.tokens.items.len);
    var t: tokenizer.Tokenizer = .initRange(customs.text.items[0 .. customs.text.items.len - 1 :0], .{ .start = start, .end = start + @as(u32, @intCast(trimmed.len)) });
    var depth: u32 = 0;
    var is_valid = true;
    while (true) {
        const token = t.next();
        switch (token.tag) {
            .eof => break,
            .bad_string, .bad_url => is_valid = false,
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => if (depth == 0) {
                is_valid = false;
            } else {
                depth -= 1;
            },
            .semicolon => if (depth == 0) {
                is_valid = false;
            },
            .delim => if (depth == 0 and customs.text.items[token.loc.start] == '!') {
                is_valid = false;
            },
            else => {},
        }
        try customs.tokens.append(gpa, token);
    }
    if (!is_valid or depth != 0 or t.problem != null) {
        customs.tokens.shrinkRetainingCapacity(first);
        customs.text.shrinkRetainingCapacity(start);
        return null;
    }
    const run: Sheet.Range = .{ .start = first, .end = @intCast(customs.tokens.items.len) };
    customs.by_bytes.putAssumeCapacityNoClobberContext(start, run, .{ .bytes = &customs.text });
    return run;
}

/// The properties of `map`, each named once.
pub fn get(customs: *const Customs, map: Map) []const values.Custom {
    if (map == .empty) return &.{};
    return customs.maps.items[@backingInt(map) - 1].properties;
}

/// Whether the properties of `map` hold one an element inside it does not
/// take, so that an element that declares none still finds a map of its
/// own.
fn resets(customs: *const Customs, map: Map) bool {
    if (map == .empty) return false;
    return customs.maps.items[@backingInt(map) - 1].resets;
}

/// The map of an element whose parent has `parent` and whose own
/// declarations of custom properties, one for each name, are `own`.
/// `sheet_source` is the sheet's text, which `sourceOf` reads the tokens
/// from.
pub fn step(customs: *Customs, gpa: Allocator, sheet_source: []const u8, parent: Map, own: []const Own) Allocator.Error!Map {
    if (own.len == 0 and !customs.resets(parent)) return parent;
    try customs.ensureRoom(gpa);
    const inherited = customs.get(parent);
    // The parent's properties that the element does not declare and that
    // inherit, then its own, which `values.Substitution` finds before the
    // parent's.
    customs.scratch.clearRetainingCapacity();
    try customs.scratch.ensureTotalCapacity(gpa, inherited.len + own.len);
    for (inherited) |property| {
        if (isDeclared(own, property.name)) continue;
        if (customs.registrationOf(property.name)) |registration| if (!registration.inherits) continue;
        customs.scratch.appendAssumeCapacity(property);
    }
    const kept = customs.scratch.items.len;
    for (own) |declared| {
        if (declared.value) |tokens| customs.scratch.appendAssumeCapacity(.{ .name = declared.name, .value = tokens });
    }
    const properties = try customs.withInitials(gpa, customs.scratch.items);
    try customs.memo.resize(gpa, properties.len);
    @memset(customs.memo.items, .{});
    var substitution: values.Substitution = .{ .source = customs.sourceOf(sheet_source), .properties = properties, .memo = customs.memo.items, .buffer = customs.buffer };
    customs.found.clearRetainingCapacity();
    try customs.found.ensureTotalCapacity(gpa, customs.scratch.items.len);
    customs.found.appendSliceAssumeCapacity(customs.scratch.items[0..kept]);
    for (customs.scratch.items[kept..]) |declared| {
        switch (substitution.computed(declared.name)) {
            .tokens => |tokens| customs.found.appendAssumeCapacity(.{ .name = declared.name, .value = tokens }),
            // A registered property that is invalid at computed-value time
            // inherits, or takes its initial value (§2.4).
            .invalid, .context => if (customs.registrationOf(declared.name)) |registration| if (registration.inherits) {
                if (valueIn(inherited, declared.name)) |tokens| customs.found.appendAssumeCapacity(.{ .name = declared.name, .value = tokens });
            },
        }
    }
    if (customs.registrations.len != 0) try customs.computeRegistered(gpa, sheet_source, inherited, kept);
    std.mem.sort(values.Custom, customs.found.items, {}, isNamedBefore);
    return customs.intern(gpa, customs.sourceOf(sheet_source), customs.found.items);
}

/// Puts in the place of each registered property among the element's own
/// in `found`, from `first`, its computed value, or the value it inherits
/// or its initial one where its syntax does not take what it declared.
/// The values computed go into `text`, so each is read as a run until the
/// last is kept.
fn computeRegistered(customs: *Customs, gpa: Allocator, sheet_source: []const u8, inherited: []const values.Custom, first: usize) Allocator.Error!void {
    customs.computed.clearRetainingCapacity();
    for (customs.found.items[first..], first..) |property, at| {
        const registration = customs.registrationOf(property.name) orelse continue;
        if (registration.syntax == .universal) continue;
        var out: [max_written]u8 = undefined;
        const run: ?Sheet.Range = switch (registered.compute(registration.syntax, property.value.?, customs.sourceOf(sheet_source))) {
            .typed => |typed| try customs.declare(gpa, sheet_source, writeTyped(typed, &out) orelse continue),
            .kept => continue,
            .invalid => null,
        };
        try customs.computed.append(gpa, .{ .at = @intCast(at), .run = run });
    }
    var i = customs.computed.items.len;
    while (i > 0) {
        i -= 1;
        const one = customs.computed.items[i];
        const property = &customs.found.items[one.at];
        if (one.run) |run| {
            property.value = customs.tokensOf(run);
            continue;
        }
        const registration = customs.registrationOf(property.name).?;
        if (registration.inherits) {
            if (valueIn(inherited, property.name)) |tokens| {
                property.value = tokens;
                continue;
            }
        }
        _ = customs.found.swapRemove(one.at);
    }
}

/// `properties` with the initial value of each registered property they
/// lack before them, which a substitution then finds for a property no
/// element declared.
fn withInitials(customs: *Customs, gpa: Allocator, properties: []const values.Custom) Allocator.Error![]const values.Custom {
    if (customs.registrations.len == 0) return properties;
    customs.with_initials.clearRetainingCapacity();
    try customs.with_initials.ensureTotalCapacity(gpa, customs.registrations.len + properties.len);
    for (customs.registrations) |registration| {
        const run = registration.initial orelse continue;
        if (valueIn(properties, registration.name) != null) continue;
        customs.with_initials.appendAssumeCapacity(.{ .name = registration.name, .value = customs.tokensOf(run) });
    }
    customs.with_initials.appendSliceAssumeCapacity(properties);
    return customs.with_initials.items;
}

/// The value of the property `name` among `properties`, or null.
fn valueIn(properties: []const values.Custom, name: []const u8) ?[]const Token {
    for (properties) |property| {
        if (values.eqlCustomName(property.name, name)) return property.value;
    }
    return null;
}

/// Substitutes each `var()` of `tokens` with the properties of `map`.
/// The tokens it returns hold until the next call, and point into
/// `sourceOf`.
pub fn substitute(customs: *Customs, gpa: Allocator, sheet_source: []const u8, map: Map, tokens: []const Token) Allocator.Error!values.Substitution.Result {
    try customs.ensureRoom(gpa);
    const properties = try customs.withInitials(gpa, customs.get(map));
    try customs.memo.resize(gpa, properties.len);
    @memset(customs.memo.items, .{});
    var substitution: values.Substitution = .{ .source = customs.sourceOf(sheet_source), .properties = properties, .memo = customs.memo.items, .buffer = customs.buffer };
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

fn isNamedBefore(_: void, a: values.Custom, b: values.Custom) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

/// The map that holds `properties`, sorted by name: one kept before that
/// holds the same, or else a copy, whose names are copied too, since a
/// body's names live in its tape.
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
    var has_reset = false;
    for (properties, copy) |property, *slot| {
        slot.* = .{ .name = try data.dupe(u8, property.name), .value = try data.dupe(Token, property.value.?) };
        if (customs.registrationOf(property.name)) |registration| has_reset = has_reset or !registration.inherits;
    }
    const map: Map = @fromBackingInt(@as(u32, @intCast(customs.maps.items.len + 1)));
    customs.maps.appendAssumeCapacity(.{ .properties = copy, .hash = hash, .next = customs.by_hash.get(hash), .resets = has_reset });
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
fn partOf(source: []const u8, tokens: []const Token, part: []const u8) []const Token {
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
    const root = try customs.step(testing.allocator, source, .empty, &.{.{ .name = "--color", .value = partOf(source, tokens, "blue") }});
    const div = try customs.step(testing.allocator, source, root, &.{.{ .name = "--color", .value = partOf(source, tokens, "green") }});
    const p = try customs.step(testing.allocator, source, div, &.{});
    try testing.expectEqual(div, p);
    try expectValue(source, &customs, root, "--color", "blue");
    try expectValue(source, &customs, p, "--color", "green");
    // Declaring the same again finds the same map.
    try testing.expectEqual(div, try customs.step(testing.allocator, source, root, &.{.{ .name = "--color", .value = partOf(source, tokens, "green") }}));
    try testing.expectEqual(2, customs.maps.items.len);
}

test "an element's var() reads its own properties and its parent's, a cycle is guaranteed-invalid, and initial removes one" {
    const source = "10px var(--a) var(--c) var(--b) calc(var(--two) + 20px) calc(var(--one) - 20px) var(--a, 3px)";
    var buffer: [64]Token = undefined;
    const tokens = tokenize(source, &buffer);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const root = try customs.step(testing.allocator, source, .empty, &.{.{ .name = "--a", .value = partOf(source, tokens, "10px") }});
    const child = try customs.step(testing.allocator, source, root, &.{
        .{ .name = "--b", .value = partOf(source, tokens, "var(--a)") },
        .{ .name = "--c", .value = partOf(source, tokens, "var(--c)") },
        .{ .name = "--d", .value = partOf(source, tokens, "var(--b)") },
    });
    // `--b` takes the parent's `--a`, `--c` reads itself, and `--d` reads
    // `--b`.
    try expectValue(source, &customs, child, "--b", "10px");
    try expectValue(source, &customs, child, "--c", null);
    try expectValue(source, &customs, child, "--d", "10px");
    try expectValue(source, &customs, child, "--a", "10px");
    // css-variables-1's example of `--one` and `--two`.
    const cyclic = try customs.step(testing.allocator, source, .empty, &.{
        .{ .name = "--one", .value = partOf(source, tokens, "calc(var(--two) + 20px)") },
        .{ .name = "--two", .value = partOf(source, tokens, "calc(var(--one) - 20px)") },
    });
    try testing.expectEqual(Map.empty, cyclic);
    // `initial` removes the parent's, so a `var()` takes its fallback.
    const removed = try customs.step(testing.allocator, source, root, &.{.{ .name = "--a", .value = null }});
    try testing.expectEqual(Map.empty, removed);
    const fallback = try customs.substitute(testing.allocator, source, removed, partOf(source, tokens, "var(--a, 3px)"));
    try testing.expectEqualStrings("3px", fallback.tokens[0].loc.slice(source));
}

test "a declared value is tokenized after a copy of the sheet's source, read by var() beside the sheet's values, and found again by its bytes" {
    const source = "10px var(--a)";
    var buffer: [8]Token = undefined;
    const tokens = tokenize(source, &buffer);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const root = try customs.step(testing.allocator, source, .empty, &.{.{ .name = "--a", .value = partOf(source, tokens, "10px") }});
    try testing.expectEqualStrings(source, customs.sourceOf(source));
    const run = (try customs.declare(testing.allocator, source, "  calc(var(--a) * 2) ")).?;
    // The sheet's tokens point to the same bytes in the copy.
    try testing.expectEqualStrings(source, customs.sourceOf(source)[0..source.len]);
    const child = try customs.step(testing.allocator, source, root, &.{.{ .name = "--b", .value = customs.tokensOf(run) }});
    try expectValue(customs.sourceOf(source), &customs, child, "--b", "calc(10px * 2)");
    const bytes = customs.text.items.len;
    try testing.expectEqual(run, (try customs.declare(testing.allocator, source, "calc(var(--a) * 2)")).?);
    try testing.expectEqual(bytes, customs.text.items.len);
    // What is no `<declaration-value>` keeps nothing.
    for ([_][]const u8{ "a)", "(a", "a; b", "red !important", "a\x00b" }) |bad| {
        try testing.expectEqual(null, try customs.declare(testing.allocator, source, bad));
    }
    try testing.expectEqual(bytes, customs.text.items.len);
    // An empty value is a value (css-variables-2 §syntax).
    const nothing = (try customs.declare(testing.allocator, source, " ")).?;
    try testing.expectEqual(0, nothing.len());
}

test "a registered property that does not inherit resets inside its element, has its initial value where none is declared, and computes to its syntax's value" {
    const sheet_text =
        \\@property --r { syntax: '<length>'; inherits: false; initial-value: 4px }
        \\@property --c { syntax: '<color>'; inherits: true; initial-value: red }
        \\.x { --r: 1in; --c: blue; --bad: 1 }
    ;
    var sheet = try Sheet.parse(testing.allocator, sheet_text, null);
    defer sheet.deinit(testing.allocator);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    try customs.register(testing.allocator, &sheet);
    try testing.expectEqual(2, customs.registrations.len);
    const value_of = struct {
        fn run(s: *const Sheet, from: []const u8) []const Token {
            const at = std.mem.find(u8, s.source, from).?;
            for (s.tokens, 0..) |token, i| {
                if (token.loc.start == at) return s.tokens[i..][0..1];
            }
            unreachable;
        }
    }.run;
    const parent = try customs.step(testing.allocator, sheet.source, .empty, &.{
        .{ .name = "--r", .value = value_of(&sheet, "1in") },
        .{ .name = "--c", .value = value_of(&sheet, "blue") },
    });
    const source = customs.sourceOf(sheet.source);
    try expectValue(source, &customs, parent, "--r", "96px");
    try expectValue(source, &customs, parent, "--c", "#0000ffff");
    // An element inside it declares nothing, inherits `--c` and resets
    // `--r`, which `var()` reads as its initial value.
    const child = try customs.step(testing.allocator, sheet.source, parent, &.{});
    try testing.expect(child != parent);
    try expectValue(customs.sourceOf(sheet.source), &customs, child, "--r", null);
    try expectValue(customs.sourceOf(sheet.source), &customs, child, "--c", "#0000ffff");
    const read = (try customs.declare(testing.allocator, sheet.source, "var(--r)")).?;
    const initial = try customs.substitute(testing.allocator, sheet.source, child, customs.tokensOf(read));
    try testing.expectEqualStrings("4px", initial.tokens[0].loc.slice(customs.sourceOf(sheet.source)));
    // A value its syntax does not take inherits a property that inherits.
    const wrong = (try customs.declare(testing.allocator, sheet.source, "12px")).?;
    const inner = try customs.step(testing.allocator, sheet.source, parent, &.{.{ .name = "--c", .value = customs.tokensOf(wrong) }});
    try expectValue(customs.sourceOf(sheet.source), &customs, inner, "--c", "#0000ffff");
}

test {
    _ = registered;
    _ = @import("custom_examples.zig");
}
