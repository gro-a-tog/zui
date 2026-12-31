//! The custom properties the elements of a window compute, each set kept once
//! and named by its index, `Map`, so that an element that declares none takes
//! its parent's with no work. `step` substitutes each `var()`
//! (css-variables-1 §defining-variables), and a property in a cycle or set to
//! `initial` is in no map.

const std = @import("std");
const Allocator = std.mem.Allocator;
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const values = @import("../values.zig");
const Style = @import("Style.zig");
const query = @import("../query.zig");
const Rules = @import("Rules.zig");
const Token = tokenizer.Token;
const Customs = @This();

/// The maps past the empty one, whose index is one more than their
/// entry's.
maps: std.ArrayList(Entry) = .empty,
/// The last map kept of each hash, which chains to the others of it.
by_hash: std.hash_map.Auto(u64, Map) = .empty,
/// Where the maps keep their names, properties and tokens.
data: std.heap.ArenaAllocator.State = .init,
/// The map kept for each list of declarations that an element in each map
/// had, whose words `kept_words` holds.
kept: std.hash_map.Custom(Kept, Map, KeptContext, std.hash_map.default_max_load_percentage) = .empty,
kept_words: std.ArrayList(u32) = .empty,
/// Room for `step` and `substitute`: the properties a substitution reads,
/// one memo for each, the tokens it writes, the properties a step finds,
/// and the values it computes for registered properties.
scratch: std.ArrayList(values.Custom) = .empty,
memo: std.ArrayList(values.Substitution.Memo) = .empty,
buffer: []Token = &.{},
/// Whether each `media()` and `supports()` test of the sheet's `if()`
/// functions holds, which `Rules.tests` keeps for the window.
tests: []const values.Test = &.{},
/// The same for the tests in the values that `declare` kept past the
/// sheet's source, sorted by where each is written in `text`.
/// `declared_queries` holds the media query list of each in `test_nodes`,
/// or `query.Node.none` for a `supports()` test.
declared_tests: std.ArrayList(values.Test) = .empty,
declared_queries: std.ArrayList(u32) = .empty,
test_nodes: std.ArrayList(query.Node) = .empty,
/// The window's size, scale and preferences, which the cascade gives
/// before it declares an app's values and when the window changes, and
/// which the `media()` tests of `declared_tests` were evaluated for.
environment: ?query.Environment = null,
found: std.ArrayList(values.Custom) = .empty,
computed: std.ArrayList(Computed) = .empty,
/// Empty, or a copy of the sheet's source, the length that `zeroLength`
/// gives and each value that `declare` keeps, with a NUL after each, where
/// the tokenizer stops.
text: std.ArrayList(u8) = .empty,
/// The tokens of the values in `text`, each value's in one run.
tokens: std.ArrayList(Token) = .empty,
/// Each value in `text`, by where it starts, found again by its bytes.
by_bytes: std.hash_map.Custom(u32, Sheet.Range, std.hash_map.StringIndexContext, std.hash_map.default_max_load_percentage) = .empty,
/// How many bytes of `text` the sheet's source and its NUL take.
sheet_len: u32 = 0,
/// The properties the sheet registers, with their initial values.
registrations: []Registration = &.{},
/// How many maps the customs keep before `isFull`, and how many bytes of
/// values past the sheet's source are 16 times as many.
limit: usize = 4096,
/// The live values, by their `Slot`, open or left for the next.
live: std.ArrayList(Live) = .empty,
/// Whether `moveLive` moved a live value whose text `flushLive` has not
/// written since.
has_unwritten: bool = false,
/// The regions of the live values, open or left, in the order they start
/// in `text`, which `addRegion` writes each past the last, so that
/// `placeAt` finds the region a token lies in with a binary search.
places: std.ArrayList(Place) = .empty,
/// Where in `text` the values start that this step of the motions declared, or
/// past its end before the first.
fresh_from: u32 = std.math.maxInt(u32),
/// What `registered.compute` made of each value of a registered property
/// that `computedOf` met, by its syntax and where its text lies in
/// `sourceOf`, so that a declaration every restyle meets is computed once.
computes: std.hash_map.Auto(Read, Compute) = .empty,

pub const empty: Customs = .{};

/// A live value, by its index in `live`.
pub const Slot = enum(u32) { _ };

/// A value that a motion moves, written over its region of `text` at each
/// frame.
pub const Live = struct {
    syntax: registered.Syntax,
    form: Form,
    /// What it holds now.
    typed: registered.Typed,
    /// The regions of `text` that hold its value: one, or two taken in turn.
    regions: [2]Region,
    count: u8,
    /// The region that holds the value now.
    current: u8 = 0,
    /// The pass that wrote it last.
    stamp: u32,
    is_open: bool = true,
    /// Whether its region's text still holds a value from before the
    /// last `moveLive`.
    is_unwritten: bool = false,

    /// The region that holds the value now.
    pub fn region(live: *const Live) Region {
        return live.regions[live.current];
    }
};

/// How the text of a live value writes it. A `<length-percentage>` whose
/// percentage is zero is written as a length, one whose length is zero as
/// a percentage, and any other as a `calc()` sum, so that a value of one
/// part reads where `calc()` does not, such as a gradient's position.
pub const Form = enum(u8) {
    whole,
    length,
    percentage,
    sum,

    pub fn of(typed: registered.Typed) Form {
        return switch (typed) {
            .length_percentage => |mixed| if (mixed.percent == 0) .length else if (mixed.px == 0) .percentage else .sum,
            else => .whole,
        };
    }
};

/// Where a live value's text starts in `text`, its run of `tokens`, and
/// the value its text holds.
pub const Region = struct { at: u32, run: Sheet.Range, typed: registered.Typed };

/// Where a region's text starts and ends in `text`, and the live value and
/// the region of it that it is.
const Place = struct { at: u32, end: u32, slot: Slot, region: u8 };

/// A value of a registered property of `syntax` whose tokens lie together
/// from `start` to `end` of `sourceOf`, outside every live value's region.
const Read = struct { start: u32, end: u32, syntax: registered.Syntax };

/// What a `Read` computes to, and the run of `tokens` that holds the text
/// of a typed value once `computeRegistered` kept it.
const Compute = struct { computed: registered.Computed, run: ?Sheet.Range = null };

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
    /// Whether it holds a live value, whose bytes change.
    is_live: bool,
};

/// An element's parent's map and what it declares custom properties in, a
/// run of `kept_words`.
const Kept = struct { outer: Map, words: Sheet.Range };

const KeptContext = struct {
    words: *const std.ArrayList(u32),

    pub fn eql(_: @This(), a: Kept, b: Kept) bool {
        return a.outer == b.outer and a.words.start == b.words.start;
    }

    pub fn hash(ctx: @This(), key: Kept) u64 {
        return hashWords(key.outer, ctx.words.items[key.words.start..key.words.end]);
    }
};

const KeptAdapter = struct {
    words: *const std.ArrayList(u32),

    pub const Key = struct { outer: Map, words: []const u32 };

    pub fn eql(ctx: @This(), a: Key, b: Kept) bool {
        return a.outer == b.outer and std.mem.eql(u32, a.words, ctx.words.items[b.words.start..b.words.end]);
    }

    pub fn hash(_: @This(), key: Key) u64 {
        return hashWords(key.outer, key.words);
    }
};

fn hashWords(outer: Map, words: []const u32) u64 {
    return std.hash.Wyhash.hash(@backingInt(outer), std.mem.sliceAsBytes(words));
}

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
    customs.kept.deinit(gpa);
    customs.kept_words.deinit(gpa);
    customs.scratch.deinit(gpa);
    customs.memo.deinit(gpa);
    gpa.free(customs.buffer);
    customs.found.deinit(gpa);
    customs.computed.deinit(gpa);
    customs.text.deinit(gpa);
    customs.tokens.deinit(gpa);
    customs.by_bytes.deinit(gpa);
    gpa.free(customs.registrations);
    customs.live.deinit(gpa);
    customs.places.deinit(gpa);
    customs.computes.deinit(gpa);
    customs.declared_tests.deinit(gpa);
    customs.declared_queries.deinit(gpa);
    customs.test_nodes.deinit(gpa);
    customs.* = undefined;
}

/// Forgets every map, whose tokens point into a sheet that went, every
/// value, every live value and every registration, and keeps the room.
pub fn reset(customs: *Customs, gpa: Allocator) void {
    customs.forgetMaps(gpa);
    customs.live.clearRetainingCapacity();
    customs.has_unwritten = false;
    gpa.free(customs.registrations);
    customs.registrations = &.{};
}

/// Forgets every map and value, as `reset` does, but keeps the
/// registrations of `sheet`, their initial values computed again, and the
/// live values, in new regions. A closed slot takes new regions too, since
/// its old ones lie where the next values go.
pub fn forget(customs: *Customs, gpa: Allocator, sheet: *const Sheet) Allocator.Error!void {
    customs.forgetMaps(gpa);
    for (customs.registrations) |*registration| registration.initial = null;
    try customs.computeInitials(gpa, sheet);
    for (customs.live.items, 0..) |*live, i| {
        const slot: Slot = @fromBackingInt(@intCast(i));
        for (live.regions[0..live.count], 0..) |*place, r| place.* = try customs.addRegion(gpa, sheet.source, live.typed, slot, @intCast(r));
    }
}

fn forgetMaps(customs: *Customs, gpa: Allocator) void {
    customs.maps.clearRetainingCapacity();
    customs.by_hash.clearRetainingCapacity();
    customs.forgetKept();
    var arena = customs.data.promote(gpa);
    _ = arena.reset(.retain_capacity);
    customs.data = arena.state;
    customs.text.clearRetainingCapacity();
    customs.tokens.clearRetainingCapacity();
    customs.by_bytes.clearRetainingCapacity();
    customs.sheet_len = 0;
    customs.places.clearRetainingCapacity();
    customs.computes.clearRetainingCapacity();
    customs.declared_tests.clearRetainingCapacity();
    customs.declared_queries.clearRetainingCapacity();
    customs.test_nodes.clearRetainingCapacity();
}

/// Whether the customs hold more maps or values than `limit` allows, after
/// which the cascade calls `forget` and computes every map again.
pub fn isFull(customs: *const Customs) bool {
    return customs.maps.items.len > customs.limit or customs.kept_words.items.len > 16 * customs.limit or
        customs.text.items.len - customs.sheet_len > 16 * customs.limit;
}

/// The map that `keep` was given for an element whose parent has `outer` and
/// whose declarations of custom properties `words` name, or null.
pub fn find(customs: *const Customs, outer: Map, words: []const u32) ?Map {
    return customs.kept.getAdapted(KeptAdapter.Key{ .outer = outer, .words = words }, KeptAdapter{ .words = &customs.kept_words });
}

/// Keeps `map` for `find`, which must have found none.
pub fn keep(customs: *Customs, gpa: Allocator, outer: Map, words: []const u32, map: Map) Allocator.Error!void {
    const start: u32 = @intCast(customs.kept_words.items.len);
    try customs.kept_words.appendSlice(gpa, words);
    errdefer customs.kept_words.shrinkRetainingCapacity(start);
    const key: Kept = .{ .outer = outer, .words = .{ .start = start, .end = @intCast(customs.kept_words.items.len) } };
    try customs.kept.putNoClobberContext(gpa, key, map, .{ .words = &customs.kept_words });
}

/// Forgets what `keep` was given, once the ranks of the rules or a
/// `media()` test changed what their declarations make.
pub fn forgetKept(customs: *Customs) void {
    customs.kept.clearRetainingCapacity();
    customs.kept_words.clearRetainingCapacity();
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

/// Registers `names`, properties that take `auto` or a color and go with the
/// custom ones, so that a motion moves them, beside what `register` took.
pub fn registerControls(customs: *Customs, gpa: Allocator, sheet_source: []const u8, names: []const []const u8) Allocator.Error!void {
    const auto = try customs.declare(gpa, sheet_source, "auto");
    const first = customs.registrations.len;
    customs.registrations = try gpa.realloc(customs.registrations, first + names.len);
    for (customs.registrations[first..], names) |*registration, name| registration.* = .{ .name = name, .syntax = .control_color, .inherits = true, .sheet_initial = null, .initial = auto };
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
        if (eqlName(registration.name, name)) return registration;
    }
    return null;
}

pub const eqlName = values.eqlCustomName;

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

/// Points the value of each of `properties` that pointed into `before`, what
/// `tokens` held, at the same tokens where `declare` moved them to.
pub fn rebase(customs: *const Customs, properties: anytype, before: []const Token) void {
    const after = customs.tokens.items;
    if (before.ptr == after.ptr) return;
    const start = @intFromPtr(before.ptr);
    const end = start + before.len * @sizeOf(Token);
    for (properties) |*property| {
        const value = property.value orelse continue;
        const at = @intFromPtr(value.ptr);
        if (value.len == 0 or at < start or at >= end) continue;
        property.value = after[(at - start) / @sizeOf(Token) ..][0..value.len];
    }
}

/// Keeps `value`, CSS text that a body declared or a computation wrote, as
/// the tokens of a custom property's value, and returns their run in
/// `tokens`, or null when it is no `<declaration-value>` (css-syntax-3
/// §any-value). The whitespace around it goes. A value kept before is
/// found again, so that a steady frame allocates nothing.
pub fn declare(customs: *Customs, gpa: Allocator, sheet_source: []const u8, value: []const u8) Allocator.Error!?Sheet.Range {
    const trimmed = std.mem.trim(u8, value, " \t\n\r\x0c");
    if (std.mem.findScalar(u8, trimmed, 0) != null) return null;
    if (customs.by_bytes.getAdapted(trimmed, std.hash_map.StringIndexAdapter{ .bytes = &customs.text })) |run| return run;
    if (customs.text.items.len == 0) try customs.startText(gpa, sheet_source, trimmed.len + 1);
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
    try customs.findTests(gpa, run);
    return run;
}

/// Starts `text`, which is empty, with room for `len` bytes past what every
/// text starts with.
fn startText(customs: *Customs, gpa: Allocator, sheet_source: []const u8, len: usize) Allocator.Error!void {
    try customs.text.ensureTotalCapacity(gpa, sheet_source.len + 1 + zero_length.len + 1 + len);
    customs.text.appendSliceAssumeCapacity(sheet_source);
    customs.text.appendAssumeCapacity(0);
    customs.sheet_len = @intCast(customs.text.items.len);
    customs.text.appendSliceAssumeCapacity(zero_length ++ "\x00");
}

const zero_length = "0px";

/// The length of nothing, which points into `text`, or null while that is
/// empty.
pub fn zeroLength(customs: *const Customs) ?Token {
    if (customs.text.items.len == 0) return null;
    const end: u32 = @intCast(customs.sheet_len + zero_length.len);
    return .{ .tag = .dimension, .flags = .{ .is_integer = true }, .loc = .{ .start = customs.sheet_len, .end = end } };
}

/// Reads each `media()` and `supports()` test of `if()` in the value whose
/// tokens are the run `run`, which `declare` just kept: decides each
/// `supports()` test, and evaluates each `media()` test for `environment`,
/// or as false while the cascade has given none.
fn findTests(customs: *Customs, gpa: Allocator, run: Sheet.Range) Allocator.Error!void {
    const tokens = customs.tokens.items[run.start..run.end];
    for (tokens, 0..) |token, open| {
        if (token.tag != .function) continue;
        _ = values.windowTestOf(token.loc.slice(customs.text.items)) orelse continue;
        var depth: u32 = 0;
        const close = for (tokens[open..], open..) |inner, at| switch (inner.tag) {
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => {
                depth -= 1;
                if (depth == 0) break at;
            },
            else => {},
        } else continue;
        const read = try Rules.readTest(gpa, customs.text.items[token.loc.start..tokens[close].loc.end], &customs.test_nodes) orelse continue;
        const is_true = if (read.query == query.Node.none) read.is_true else if (customs.environment) |environment| query.evaluate.media(customs.test_nodes.items, read.query, environment) else false;
        try customs.declared_tests.ensureUnusedCapacity(gpa, 1);
        try customs.declared_queries.ensureUnusedCapacity(gpa, 1);
        customs.declared_tests.appendAssumeCapacity(.{ .at = token.loc.start, .is_true = is_true });
        customs.declared_queries.appendAssumeCapacity(read.query);
    }
}

/// Whether a value that `declare` kept holds a `media()` test, which a
/// change of the window may flip.
pub fn hasMediaTests(customs: *const Customs) bool {
    for (customs.declared_queries.items) |root| {
        if (root != query.Node.none) return true;
    }
    return false;
}

/// Evaluates each `media()` test of the values that `declare` kept for
/// `environment`, as `Rules.evaluateTests` evaluates the sheet's, and
/// returns whether one of them flipped, which changes what the values
/// that hold it compute to.
pub fn evaluateTests(customs: *Customs, environment: query.Environment) bool {
    customs.environment = environment;
    var is_flipped = false;
    for (customs.declared_tests.items, customs.declared_queries.items) |*one, root| {
        if (root == query.Node.none) continue;
        const now = query.evaluate.media(customs.test_nodes.items, root, environment);
        if (now != one.is_true) is_flipped = true;
        one.is_true = now;
    }
    return is_flipped;
}

/// Opens a live value that holds `typed` now, in one region, or in two
/// taken in turn when `is_turned`, for a property that inherits. A slot
/// that a closed value left of the same syntax and count is taken first,
/// so that motions that start and end allocate nothing once warm.
pub fn openLive(customs: *Customs, gpa: Allocator, sheet_source: []const u8, typed: registered.Typed, is_turned: bool, stamp: u32) Allocator.Error!Slot {
    const syntax = typed.syntaxOf();
    const form: Form = .of(typed);
    const count: u8 = if (is_turned) 2 else 1;
    for (customs.live.items, 0..) |*live, i| {
        if (live.is_open or live.syntax != syntax or live.form != form or live.count != count) continue;
        live.is_open = true;
        live.stamp = stamp;
        const slot: Slot = @fromBackingInt(@intCast(i));
        customs.setLive(slot, typed, stamp);
        return slot;
    }
    try customs.live.ensureUnusedCapacity(gpa, 1);
    const slot: Slot = @fromBackingInt(@intCast(customs.live.items.len));
    var live: Live = .{ .syntax = syntax, .form = form, .typed = typed, .regions = undefined, .count = count, .stamp = stamp };
    for (live.regions[0..count], 0..) |*place, r| place.* = try customs.addRegion(gpa, sheet_source, typed, slot, @intCast(r));
    customs.live.appendAssumeCapacity(live);
    return slot;
}

/// Whether `slot` can hold `typed`: a value of its syntax and form.
pub fn isLiveFor(customs: *const Customs, slot: Slot, typed: registered.Typed) bool {
    const live = &customs.live.items[@backingInt(slot)];
    return live.syntax == typed.syntaxOf() and live.form == Form.of(typed);
}

/// Writes `typed` over the live value of `slot`, which `isLiveFor` it. In
/// the first write of a pass `stamp`, a value of two regions moves to the
/// other one.
pub fn setLive(customs: *Customs, slot: Slot, typed: registered.Typed, stamp: u32) void {
    customs.moveLive(slot, typed, stamp);
    customs.writeText(&customs.live.items[@backingInt(slot)]);
}

/// Gives the live value of `slot` the value `typed`, as `setLive` does, but
/// leaves its text until `flushLive`, so that a frame that reads it only by
/// `typedOf` prints no number. A reader of its text calls `flushLive` first.
pub fn moveLive(customs: *Customs, slot: Slot, typed: registered.Typed, stamp: u32) void {
    const live = &customs.live.items[@backingInt(slot)];
    std.safety.assert(customs.isLiveFor(slot, typed));
    if (live.stamp != stamp) {
        live.stamp = stamp;
        live.current = (live.current + 1) % live.count;
    }
    live.typed = typed;
    live.regions[live.current].typed = typed;
    live.is_unwritten = true;
    customs.has_unwritten = true;
}

/// Writes the text of each live value that `moveLive` moved since, as
/// `std.Io.Writer.flush` writes out its buffer.
pub fn flushLive(customs: *Customs) void {
    if (!customs.has_unwritten) return;
    customs.has_unwritten = false;
    for (customs.live.items) |*live| {
        if (live.is_unwritten) customs.writeText(live);
    }
}

/// Writes the value `live` holds into the text of its current region.
fn writeText(customs: *Customs, live: *Live) void {
    live.is_unwritten = false;
    const at = live.region().at;
    _ = writeLive(live.typed, customs.text.items[at..][0..liveWidth(live.typed)]);
}

/// The run of `tokens` that holds the live value of `slot` now.
pub fn liveRun(customs: *const Customs, slot: Slot) Sheet.Range {
    return customs.live.items[@backingInt(slot)].region().run;
}

/// Leaves `slot` for the next live value to take.
pub fn closeLive(customs: *Customs, slot: Slot) void {
    customs.live.items[@backingInt(slot)].is_open = false;
}

/// The value that the region of a live value whose tokens are `tokens`
/// holds, or null when they are no live value's. A map that an element
/// has not taken again since the last pass reads the region of that pass.
pub fn typedOf(customs: *const Customs, tokens: []const Token) ?registered.Typed {
    if (tokens.len == 0) return null;
    const place = customs.placeAt(tokens[0].loc.start) orelse return null;
    // An `openLive` that ran out of memory may leave a place whose value
    // it never added.
    if (@backingInt(place.slot) >= customs.live.items.len) return null;
    const region = customs.live.items[@backingInt(place.slot)].regions[place.region];
    if (region.at != tokens[0].loc.start or region.run.len() != tokens.len) return null;
    return region.typed;
}

/// Whether any live value is open, which a value must have to read one.
pub fn hasLive(customs: *const Customs) bool {
    for (customs.live.items) |live| {
        if (live.is_open) return true;
    }
    return false;
}

/// Starts a step of the motions, whose computed values are those that a value
/// declared from now on may hold.
pub fn beginStep(customs: *Customs) void {
    customs.fresh_from = @intCast(customs.text.items.len);
}

/// Whether `tokens` hold a live value, or one computed from it in this step,
/// so that the next is likely to make others of them.
pub fn isMoving(customs: *const Customs, tokens: []const Token) bool {
    if (customs.places.items.len == 0) return false;
    for (tokens) |token| {
        if (token.loc.start >= customs.fresh_from or customs.placeAt(token.loc.start) != null) return true;
    }
    return false;
}

/// Whether one of `tokens` lies in the region of a live value, open or left,
/// whose text changes in its place.
pub fn hasLiveToken(customs: *const Customs, tokens: []const Token) bool {
    if (customs.places.items.len == 0) return false;
    for (tokens) |token| {
        if (customs.placeAt(token.loc.start) != null) return true;
    }
    return false;
}

/// Whether a property of `map` holds a live value, as `hasLiveToken` finds it.
pub fn isLiveIn(customs: *const Customs, map: Map) bool {
    if (customs.places.items.len == 0) return false;
    for (customs.get(map)) |property| {
        if (customs.hasLiveToken(property.value.?)) return true;
    }
    return false;
}

/// Where the region that the token starting at `start` lies in begins, or
/// null when it lies in none.
fn regionAt(customs: *const Customs, start: u32) ?u32 {
    const place = customs.placeAt(start) orelse return null;
    return place.at;
}

/// The place of the region that the byte of `text` at `start` lies in, or
/// null when it lies in none: the last that starts at or before it.
fn placeAt(customs: *const Customs, start: u32) ?Place {
    const places = customs.places.items;
    if (places.len == 0 or start < places[0].at) return null;
    const after = std.sort.upperBound(Place, places, start, orderPlace);
    const place = places[after - 1];
    return if (start < place.end) place else null;
}

fn orderPlace(start: u32, place: Place) std.math.Order {
    return std.math.order(start, place.at);
}

/// Puts a region for a live value that holds `typed` after the text, and
/// tokenizes it once, as region `region` of the value of `slot`.
fn addRegion(customs: *Customs, gpa: Allocator, sheet_source: []const u8, typed: registered.Typed, slot: Slot, region: u8) Allocator.Error!Region {
    var out: [max_live]u8 = undefined;
    const written = writeLive(typed, out[0..liveWidth(typed)]);
    if (customs.text.items.len == 0) try customs.startText(gpa, sheet_source, written.len + 1);
    const start: u32 = @intCast(customs.text.items.len);
    const end = start + @as(u32, @intCast(written.len));
    try customs.places.ensureUnusedCapacity(gpa, 1);
    try customs.text.ensureUnusedCapacity(gpa, written.len + 1);
    customs.text.appendSliceAssumeCapacity(written);
    customs.text.appendAssumeCapacity(0);
    const first: u32 = @intCast(customs.tokens.items.len);
    var t: tokenizer.Tokenizer = .initRange(customs.text.items[0 .. customs.text.items.len - 1 :0], .{ .start = start, .end = end });
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        try customs.tokens.append(gpa, token);
    }
    std.safety.assert(customs.places.items.len == 0 or customs.places.getLast().end < start);
    customs.places.appendAssumeCapacity(.{ .at = start, .end = end, .slot = slot, .region = region });
    return .{ .at = start, .run = .{ .start = first, .end = @intCast(customs.tokens.items.len) }, .typed = typed };
}

/// The widest text `writeLive` writes.
pub const max_live = 64;

/// The text of a live value that holds `typed`, as its region holds it.
pub fn liveText(typed: registered.Typed, out: *[max_live]u8) []const u8 {
    return writeLive(typed, out[0..liveWidth(typed)]);
}

/// How wide the text of every live value of the syntax and form of
/// `typed` is.
fn liveWidth(typed: registered.Typed) usize {
    return switch (typed) {
        .length => fixed_width + "px".len,
        .number => fixed_width,
        .integer => integer_width,
        .percentage => fixed_width + "%".len,
        .length_percentage => switch (Form.of(typed)) {
            .length => fixed_width + "px".len,
            .percentage => fixed_width + "%".len,
            .sum, .whole => "calc(".len + fixed_width + "px + ".len + fixed_width + "%)".len,
        },
        .color => "#rrggbbaa".len,
        .tinted => current_word.len,
        .angle => fixed_width + "deg".len,
        .time => fixed_width + "s".len,
    };
}

/// The text of every `registered.Typed.tinted`, which no `var()` reads, since it
/// is of a property that is no custom one, and whose readers take `typedOf`.
const current_word = "currentcolor";

/// A sign, a digit, a point, sixteen digits, an `e`, a sign and two
/// digits: enough for the `f64` that a sheet reads a number as
/// (`tokenizer.numberValue`) to be the `f32` itself, so that a value read
/// from the text is the value `Holes` builds from the `f32`.
const fixed_width = 23;
/// A sign and ten digits, with no fraction, so that it reads as an integer.
const integer_width = 11;

/// Writes `typed` as CSS text as wide as `out`, which `liveWidth` gives,
/// whose tokens are the same for every value of its syntax: a number with
/// a sign, sixteen digits after its point and an exponent of two, and a
/// color as eight hex digits, as `registered.Typed.format` writes one.
fn writeLive(typed: registered.Typed, out: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(out);
    switch (typed) {
        .length => |px| writeFixed(&w, px, "px"),
        .number => |number| writeFixed(&w, number, ""),
        .percentage => |percent| writeFixed(&w, percent, "%"),
        .angle => |degrees| writeFixed(&w, degrees, "deg"),
        .time => |seconds| writeFixed(&w, seconds, "s"),
        .integer => |number| {
            // The integers an `f32` holds exactly reach past 2^24, and ten
            // digits hold 2^31.
            const limit: f32 = 2147483648.0;
            const whole: i64 = @intFromFloat(std.math.clamp(if (std.math.isFinite(number)) @round(number) else 0, -limit, limit));
            const sign: u8 = if (whole < 0) '-' else '+';
            w.print("{c}{d:0>10}", .{ sign, @abs(whole) }) catch unreachable;
        },
        .length_percentage => |mixed| switch (Form.of(typed)) {
            .length => writeFixed(&w, mixed.px, "px"),
            .percentage => writeFixed(&w, mixed.percent, "%"),
            .sum, .whole => {
                w.writeAll("calc(") catch unreachable;
                writeFixed(&w, mixed.px, "px + ");
                writeFixed(&w, mixed.percent, "%)");
            },
        },
        .color => typed.format(&w) catch unreachable,
        .tinted => w.writeAll(current_word) catch unreachable,
    }
    return w.buffered();
}

/// Writes `value` in `fixed_width` bytes, then `unit`.
fn writeFixed(w: *std.Io.Writer, value: f32, unit: []const u8) void {
    var scratch: [40]u8 = undefined;
    const finite = if (std.math.isFinite(value)) value else 0;
    // std writes `d.dddddddddddddddde[-]x`, which takes a sign before it
    // and an exponent of two digits. An `f32`'s exponent is under 46.
    const written = std.mem.print(&scratch, "{e:.16}", .{@abs(@as(f64, finite))}) catch unreachable;
    const e = std.mem.findScalar(u8, written, 'e').?;
    const exponent = std.fmt.parseInt(i8, written[e + 1 ..], 10) catch unreachable;
    const sign: u8 = if (std.math.signbit(finite)) '-' else '+';
    const exponent_sign: u8 = if (exponent < 0) '-' else '+';
    w.print("{c}{s}e{c}{d:0>2}{s}", .{ sign, written[0..e], exponent_sign, @abs(exponent), unit }) catch unreachable;
}

/// The properties of `map`, each named once.
pub fn get(customs: *const Customs, map: Map) []const values.Custom {
    if (map == .empty) return &.{};
    return customs.maps.items[@backingInt(map) - 1].properties;
}

/// The properties of `map` that are not custom ones but go with them, such as
/// `color-scheme` (`Rules.isColorScheme`). They are its last, since a map is
/// sorted by name and a custom property's name starts with two dashes, but for
/// one with an escape there, which may be among them.
pub fn carried(customs: *const Customs, map: Map) []const values.Custom {
    const properties = customs.get(map);
    var first = properties.len;
    while (first > 0 and !std.mem.startsWith(u8, properties[first - 1].name, "--")) first -= 1;
    return properties[first..];
}

/// Whether the properties of `map` hold one an element inside it does not
/// take, so that an element that declares none still finds a map of its
/// own.
fn resets(customs: *const Customs, map: Map) bool {
    if (map == .empty) return false;
    return customs.maps.items[@backingInt(map) - 1].resets;
}

/// Whether `map` holds a live value, whose bytes change while the map
/// stays the same.
pub fn isLive(customs: *const Customs, map: Map) bool {
    if (map == .empty) return false;
    return customs.maps.items[@backingInt(map) - 1].is_live;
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
    const source = customs.sourceOf(sheet_source);
    customs.found.clearRetainingCapacity();
    try customs.found.ensureTotalCapacity(gpa, customs.scratch.items.len);
    customs.found.appendSliceAssumeCapacity(customs.scratch.items[0..kept]);
    // Made for the first value that needs one, which most elements lack.
    var substitution: ?values.Substitution = null;
    for (customs.scratch.items[kept..]) |declared| {
        // A value with no substitution function computes to itself, as a
        // substitution copies it, which a restyle would do for every
        // element at every frame of a motion.
        const value = trimTokens(declared.value.?);
        if (value.len <= max_substituted and !values.hasVar(value, source)) {
            customs.found.appendAssumeCapacity(.{ .name = declared.name, .value = value });
            continue;
        }
        if (substitution == null) substitution = try customs.substitutionOver(gpa, sheet_source, customs.scratch.items);
        result: switch (substitution.?.computed(declared.name)) {
            .tokens => |tokens| {
                const keyword = keywordOf(tokens, source) orelse {
                    customs.found.appendAssumeCapacity(.{ .name = declared.name, .value = tokens });
                    continue;
                };
                // A CSS-wide keyword alone acts as if it had been written
                // (css-variables-1 §substitute-a-var), and no origin or
                // layer below holds a value for `revert` to find.
                const inherits = switch (keyword) {
                    .initial => false,
                    .inherit => true,
                    else => if (customs.registrationOf(declared.name)) |registration| registration.inherits else true,
                };
                if (!inherits) continue;
            },
            .invalid => {
                // A registered property that is invalid at computed-value time
                // inherits, or takes its initial value (§2.4).
                const registration = customs.registrationOf(declared.name) orelse continue;
                if (!registration.inherits) continue;
            },
            .context => {
                // An `env()` waits for the text that holds what it gives.
                if (customs.text.items.len != 0) continue :result .invalid;
                try customs.startText(gpa, sheet_source, 0);
                return customs.step(gpa, sheet_source, parent, own);
            },
        }
        if (valueIn(inherited, declared.name)) |value_above| customs.found.appendAssumeCapacity(.{ .name = declared.name, .value = value_above });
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
        const tokens = property.value.?;
        // A live value is a computed value already.
        if (customs.typedOf(tokens) != null) continue;
        const memo = try customs.memoOf(gpa, sheet_source, registration.syntax, tokens);
        const computed = if (memo) |found| found.computed else registered.compute(registration.syntax, tokens, customs.sourceOf(sheet_source));
        const run: ?Sheet.Range = switch (computed) {
            .typed => |typed| kept: {
                if (memo) |found| if (found.run) |run| break :kept run;
                var out: [max_written]u8 = undefined;
                const before = customs.tokens.items;
                const run = try customs.declare(gpa, sheet_source, writeTyped(typed, &out) orelse continue);
                // A live value further on points into the tokens too.
                customs.rebase(customs.found.items[first..], before);
                // `declare` leaves `computes` as it was, and `memo` in it.
                if (memo) |found| found.run = run;
                break :kept run;
            },
            .kept => continue,
            // What counts siblings waits for the element that reads the value,
            // as a length in `em` does.
            .invalid => if (countsSiblings(tokens, customs.sourceOf(sheet_source))) continue else null,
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

/// Whether `tokens` hold `sibling-index()` or `sibling-count()`.
fn countsSiblings(tokens: []const Token, source: []const u8) bool {
    for (tokens) |token| {
        if (token.tag == .function and Rules.siblingCounter(token.loc.slice(source)) != null) return true;
    }
    return false;
}

/// What `registered.compute` makes of `tokens`, which point into
/// `sourceOf`, as a value of `syntax`: computed once while the customs keep
/// their text, for a value whose tokens lie together outside every live
/// value's region, and at each call for any other.
pub fn computedOf(customs: *Customs, gpa: Allocator, sheet_source: []const u8, syntax: registered.Syntax, tokens: []const Token) Allocator.Error!registered.Computed {
    if (try customs.memoOf(gpa, sheet_source, syntax, tokens)) |memo| return memo.computed;
    return registered.compute(syntax, tokens, customs.sourceOf(sheet_source));
}

/// The entry of `computes` for `tokens` as a value of `syntax`, computed
/// when it is new, which holds until the next entry, or null for tokens
/// that `readOf` cannot name.
fn memoOf(customs: *Customs, gpa: Allocator, sheet_source: []const u8, syntax: registered.Syntax, tokens: []const Token) Allocator.Error!?*Compute {
    const read = customs.readOf(syntax, tokens) orelse return null;
    const entry = try customs.computes.getOrPut(gpa, read);
    if (!entry.found_existing) entry.value_ptr.* = .{ .computed = registered.compute(syntax, tokens, customs.sourceOf(sheet_source)) };
    return entry.value_ptr;
}

/// `tokens` as a `Read`, or null when they do not lie together, as the
/// tokens of a substitution may not, or when one lies in a live value's
/// region, whose bytes change.
fn readOf(customs: *const Customs, syntax: registered.Syntax, tokens: []const Token) ?Read {
    if (tokens.len == 0) return null;
    for (tokens[1..], tokens[0 .. tokens.len - 1]) |token, before| {
        if (token.loc.start != before.loc.end) return null;
    }
    const start = tokens[0].loc.start;
    const end = tokens[tokens.len - 1].loc.end;
    // The last region that starts before the end is the one that reaches
    // furthest, since no two overlap.
    const places = customs.places.items;
    const after = std.sort.lowerBound(Place, places, end, orderPlace);
    if (after != 0 and places[after - 1].end > start) return null;
    return .{ .start = start, .end = end, .syntax = syntax };
}

/// The value a `var()` of `name` reads in `map`: the property's, or the
/// initial value of a registered property that `map` lacks, as
/// `substitute` finds it, or null.
pub fn valueOf(customs: *const Customs, map: Map, name: []const u8) ?[]const Token {
    if (valueIn(customs.get(map), name)) |tokens| return tokens;
    const registration = customs.registrationOf(name) orelse return null;
    return customs.tokensOf(registration.initial orelse return null);
}

/// Whether a feature of a `style()` test that names the property `name` holds
/// where the property computes to `held`, null for its initial value: that
/// is the value `wanted`, or with no `wanted`, any but the initial one
/// (css-conditional-5 §style-container). `source` is the text the tokens
/// point into.
pub fn answersStyle(customs: *const Customs, source: []const u8, name: []const u8, held: ?[]const Token, wanted: ?[]const Token) bool {
    const registration = customs.registrationOf(name);
    const syntax: registered.Syntax = if (registration) |found| found.syntax else .universal;
    const initial = if (registration) |found| if (found.initial) |run| customs.tokensOf(run) else null else null;
    const names_initial = if (wanted) |tokens| if (keywordOf(tokens, source)) |keyword| keyword == .initial else false else true;
    const value = held orelse initial;
    const asked = if (names_initial) initial else wanted;
    const is_same = if (value != null and asked != null) eqlAs(syntax, source, value.?, asked.?) else value == null and asked == null;
    return is_same == (wanted != null);
}

/// Whether `a` and `b` compute to the same value of `syntax`, or are the same
/// tokens where only an element can compute them.
fn eqlAs(syntax: registered.Syntax, source: []const u8, a: []const Token, b: []const Token) bool {
    const first = registered.compute(syntax, a, source);
    const second = registered.compute(syntax, b, source);
    if (first == .typed and second == .typed) return std.meta.eql(first.typed, second.typed);
    return eqlTokens(source, trimTokens(a), trimTokens(b));
}

/// The value of the property `name` among `properties`, or null.
fn valueIn(properties: []const values.Custom, name: []const u8) ?[]const Token {
    for (properties) |property| {
        if (eqlName(property.name, name)) return property.value;
    }
    return null;
}

/// Substitutes each `var()` of `tokens` with the properties of `map`, and
/// each `if()` and `env()`, or returns null where that makes them invalid at
/// computed-value time. The tokens it returns hold until the next call, and
/// point into `sourceOf`, which it may move where it was the sheet's own.
pub fn substitute(customs: *Customs, gpa: Allocator, sheet_source: []const u8, map: Map, tokens: []const Token) Allocator.Error!?[]const Token {
    try customs.ensureRoom(gpa);
    var substitution = try customs.substitutionOver(gpa, sheet_source, customs.get(map));
    return switch (substitution.substitute(tokens)) {
        .tokens => |found| found,
        .invalid => null,
        .context => customs.substituteLate(gpa, sheet_source, map, tokens),
    };
}

/// Starts the text that an `env()` of `tokens` waited for, which holds what it
/// gives, and substitutes them again.
noinline fn substituteLate(customs: *Customs, gpa: Allocator, sheet_source: []const u8, map: Map, tokens: []const Token) Allocator.Error!?[]const Token {
    if (customs.text.items.len != 0) return null;
    try customs.startText(gpa, sheet_source, 0);
    return customs.substitute(gpa, sheet_source, map, tokens);
}

/// A substitution over `properties`, with a memo of its own.
fn substitutionOver(customs: *Customs, gpa: Allocator, sheet_source: []const u8, properties: []const values.Custom) Allocator.Error!values.Substitution {
    try customs.memo.resize(gpa, properties.len);
    @memset(customs.memo.items, .{});
    return .{ .source = customs.sourceOf(sheet_source), .properties = properties, .has_unique_names = true, .memo = customs.memo.items, .buffer = customs.buffer, .tests = customs.tests, .declared_tests = customs.declared_tests.items, .customs = customs };
}

fn ensureRoom(customs: *Customs, gpa: Allocator) Allocator.Error!void {
    if (customs.buffer.len == 0) customs.buffer = try gpa.alloc(Token, max_substituted);
}

/// The CSS-wide keyword that `tokens`, which point into `source`, are
/// alone, or null for any other value.
pub fn keywordOf(tokens: []const Token, source: []const u8) ?Style.Value {
    return Style.Value.keyword(wordOf(tokens, source) orelse return null);
}

/// Whether `tokens`, a value of `property`, are the `match-parent` that aligns a
/// text as the element around it does (css-text-3 §text-align-property).
pub fn isMatchParent(property: Style.Property, tokens: []const Token, source: []const u8) bool {
    if (property != .text_align and property != .text_align_last) return false;
    return tokenizer.eqlKeyword(wordOf(tokens, source) orelse return false, "match-parent");
}

/// The identifier that `tokens` are alone, or null.
fn wordOf(tokens: []const Token, source: []const u8) ?[]const u8 {
    var only: ?Token = null;
    for (tokens) |token| {
        if (token.tag == .whitespace) continue;
        if (token.tag != .ident or only != null) return null;
        only = token;
    }
    return (only orelse return null).loc.slice(source);
}

/// `tokens` without the whitespace at either end, as `values.Substitution`
/// trims a property's value.
fn trimTokens(tokens: []const Token) []const Token {
    var start: usize = 0;
    var end = tokens.len;
    while (start < end and tokens[start].tag == .whitespace) start += 1;
    while (end > start and tokens[end - 1].tag == .whitespace) end -= 1;
    return tokens[start..end];
}

fn isDeclared(own: []const Own, name: []const u8) bool {
    for (own) |declared| {
        if (eqlName(declared.name, name)) return true;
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
    const hash = customs.hashOf(source, properties);
    var at = customs.by_hash.get(hash);
    while (at) |map| : (at = customs.maps.items[@backingInt(map) - 1].next) {
        if (customs.eqlProperties(source, customs.get(map), properties)) return map;
    }
    try customs.maps.ensureUnusedCapacity(gpa, 1);
    try customs.by_hash.ensureUnusedCapacity(gpa, 1);
    var arena = customs.data.promote(gpa);
    defer customs.data = arena.state;
    const data = arena.allocator();
    const copy = try data.alloc(values.Custom, properties.len);
    var has_reset = false;
    var is_live = false;
    for (properties, copy) |property, *slot| {
        for (property.value.?) |token| is_live = is_live or customs.regionAt(token.loc.start) != null;
        slot.* = .{ .name = try data.dupe(u8, property.name), .value = try data.dupe(Token, property.value.?) };
        if (customs.registrationOf(property.name)) |registration| has_reset = has_reset or !registration.inherits;
    }
    const map: Map = @fromBackingInt(@as(u32, @intCast(customs.maps.items.len + 1)));
    customs.maps.appendAssumeCapacity(.{ .properties = copy, .hash = hash, .next = customs.by_hash.get(hash), .resets = has_reset, .is_live = is_live });
    customs.by_hash.putAssumeCapacity(hash, map);
    return map;
}

/// A hash of the names and the tokens of `properties`, whitespace as one,
/// and a token of a live value by the region it lies in, whose bytes
/// change from frame to frame.
fn hashOf(customs: *const Customs, source: []const u8, properties: []const values.Custom) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    for (properties) |property| {
        hasher.update(property.name);
        hasher.update(&.{0});
        for (property.value.?) |token| {
            hasher.update(&.{@backingInt(token.tag)});
            if (customs.regionAt(token.loc.start)) |at| {
                hasher.update(std.mem.asBytes(&at));
                hasher.update(std.mem.asBytes(&token.loc.start));
            } else if (token.tag != .whitespace) hasher.update(token.loc.slice(source));
        }
        hasher.update(&.{0});
    }
    return hasher.final();
}

/// Whether two lists of properties are the same, as `hashOf` reads them.
fn eqlProperties(customs: *const Customs, source: []const u8, a: []const values.Custom, b: []const values.Custom) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name)) return false;
        const tokens = x.value.?;
        const others = y.value.?;
        if (tokens.len != others.len) return false;
        for (tokens, others) |p, q| {
            if (p.tag != q.tag) return false;
            const live_p = customs.regionAt(p.loc.start) != null;
            const live_q = customs.regionAt(q.loc.start) != null;
            if (live_p or live_q) {
                if (p.loc.start != q.loc.start) return false;
            } else if (p.tag != .whitespace and !std.mem.eql(u8, p.loc.slice(source), q.loc.slice(source))) return false;
        }
    }
    return true;
}

/// A hash of the tokens `tokens` of `source`, each run of whitespace as one.
pub fn hashTokens(source: []const u8, tokens: []const Token) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    for (tokens) |token| {
        hasher.update(&.{@backingInt(token.tag)});
        if (token.tag != .whitespace) hasher.update(token.loc.slice(source));
    }
    return hasher.final();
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
        if (!eqlName(property.name, name)) continue;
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
    const fallback = (try customs.substitute(testing.allocator, source, removed, partOf(source, tokens, "var(--a, 3px)"))).?;
    try testing.expectEqualStrings("3px", fallback[0].loc.slice(source));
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
    const initial = (try customs.substitute(testing.allocator, sheet.source, child, customs.tokensOf(read))).?;
    try testing.expectEqualStrings("4px", initial[0].loc.slice(customs.sourceOf(sheet.source)));
    // So does a value of the element's own, each time and before its fallback.
    const twice = (try customs.declare(testing.allocator, sheet.source, "var(--r, 1px) var(--r)")).?;
    const own = try customs.step(testing.allocator, sheet.source, child, &.{.{ .name = "--own", .value = customs.tokensOf(twice) }});
    try expectValue(customs.sourceOf(sheet.source), &customs, own, "--own", "4px 4px");
    // A value its syntax does not take inherits a property that inherits.
    const wrong = (try customs.declare(testing.allocator, sheet.source, "12px")).?;
    const inner = try customs.step(testing.allocator, sheet.source, parent, &.{.{ .name = "--c", .value = customs.tokensOf(wrong) }});
    try expectValue(customs.sourceOf(sheet.source), &customs, inner, "--c", "#0000ffff");
}

test "a live value keeps its element's map from frame to frame, reads back as the value written last, and one that inherits takes two regions in turn" {
    const sheet_text =
        \\@property --r { syntax: '<length>'; inherits: false; initial-value: 0px }
        \\@property --c { syntax: '<color>'; inherits: true; initial-value: red }
    ;
    var sheet = try Sheet.parse(testing.allocator, sheet_text, null);
    defer sheet.deinit(testing.allocator);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    try customs.register(testing.allocator, &sheet);
    const gpa = testing.allocator;
    const r = try customs.openLive(gpa, sheet.source, .{ .length = 12.5 }, false, 1);
    const own = [_]Own{.{ .name = "--r", .value = customs.tokensOf(customs.liveRun(r)) }};
    const first = try customs.step(gpa, sheet.source, .empty, &own);
    const maps = customs.maps.items.len;
    const bytes = customs.text.items.len;
    for ([_]f32{ 13.25, 800, 0.1, -3.75, 0 }, 2..) |px, stamp| {
        customs.setLive(r, .{ .length = px }, @intCast(stamp));
        const again = [_]Own{.{ .name = "--r", .value = customs.tokensOf(customs.liveRun(r)) }};
        try testing.expectEqual(first, try customs.step(gpa, sheet.source, .empty, &again));
        const read = (try customs.declare(gpa, sheet.source, "var(--r)")).?;
        const substituted = (try customs.substitute(gpa, sheet.source, first, customs.tokensOf(read))).?;
        const computed = registered.compute(.length, substituted, customs.sourceOf(sheet.source));
        try testing.expectEqual(px, computed.typed.length);
    }
    // A value is found again by its region, so no frame kept another map.
    try testing.expectEqual(maps, customs.maps.items.len);
    try testing.expect(customs.text.items.len - bytes <= "var(--r)".len + 1);

    // A value that inherits moves to its other region in each pass, and its
    // map with it, and comes back to the first map in the pass after.
    const c = try customs.openLive(gpa, sheet.source, .{ .color = .rgb(0xff0000) }, true, 1);
    const in_first = try customs.step(gpa, sheet.source, .empty, &.{.{ .name = "--c", .value = customs.tokensOf(customs.liveRun(c)) }});
    customs.setLive(c, .{ .color = .rgb(0x00ff00) }, 2);
    customs.setLive(c, .{ .color = .rgb(0x0000ff) }, 2);
    const in_second = try customs.step(gpa, sheet.source, .empty, &.{.{ .name = "--c", .value = customs.tokensOf(customs.liveRun(c)) }});
    try testing.expect(in_first != in_second);
    customs.setLive(c, .{ .color = .rgb(0x00ff00) }, 3);
    try testing.expectEqual(in_first, try customs.step(gpa, sheet.source, .empty, &.{.{ .name = "--c", .value = customs.tokensOf(customs.liveRun(c)) }}));

    // A closed slot is taken again by the next value of its syntax.
    customs.closeLive(r);
    try testing.expectEqual(r, try customs.openLive(gpa, sheet.source, .{ .length = 1 }, false, 4));
}

test "a live value left when the customs forget takes a region of its own again, which no value kept since lies in" {
    const sheet_text =
        \\@property --r { syntax: '<length>'; inherits: false; initial-value: 0px }
    ;
    var sheet = try Sheet.parse(testing.allocator, sheet_text, null);
    defer sheet.deinit(testing.allocator);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const gpa = testing.allocator;
    try customs.register(gpa, &sheet);
    const r = try customs.openLive(gpa, sheet.source, .{ .length = 12.5 }, false, 1);
    customs.closeLive(r);
    try customs.forget(gpa, &sheet);
    const value = "1px 2px 3px 4px 5px 6px 7px";
    const kept = customs.tokensOf((try customs.declare(gpa, sheet.source, value)).?);
    const start = kept[0].loc.start;
    try testing.expectEqual(r, try customs.openLive(gpa, sheet.source, .{ .length = 99 }, false, 2));
    try testing.expectEqualStrings(value, customs.sourceOf(sheet.source)[start..][0..value.len]);
    try testing.expectEqual(null, customs.typedOf(customs.tokensOf((try customs.declare(gpa, sheet.source, value)).?)));
}

test "a registered value is computed once while its text stands, and a live value's at each call" {
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const gpa = testing.allocator;
    const source = "";
    const declared = customs.tokensOf((try customs.declare(gpa, source, "48px")).?);
    for (0..3) |_| try testing.expectEqual(48, (try customs.computedOf(gpa, source, .length, declared)).typed.length);
    try testing.expectEqual(1, customs.computes.count());
    const slot = try customs.openLive(gpa, source, .{ .length = 1 }, false, 0);
    for ([_]f32{ 1, 2.5, -7 }) |px| {
        customs.setLive(slot, .{ .length = px }, 0);
        try testing.expectEqual(px, (try customs.computedOf(gpa, source, .length, customs.tokensOf(customs.liveRun(slot)))).typed.length);
    }
    try testing.expectEqual(1, customs.computes.count());
}

test "a custom property's name compares as values.eqlCustomName compares it" {
    const names = [_][]const u8{ "--r", "--R", "--\\72", "--\\72 ", "--r\x00", "--r\u{fffd}", "--\xff", "--\xfe", "--é", "--e\\301", "--" };
    for (names) |a| {
        for (names) |b| try testing.expectEqual(values.eqlCustomName(a, b), eqlName(a, b));
    }
}

test "a live value of each syntax reads back as the value written, in tokens that never change" {
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    const source = "";
    const cases = [_][2]registered.Typed{
        .{ .{ .length = 0 }, .{ .length = -123.456 } },
        .{ .{ .number = 1.5 }, .{ .number = 3.4e38 } },
        .{ .{ .integer = 7 }, .{ .integer = -2_000_000 } },
        .{ .{ .percentage = 50 }, .{ .percentage = 1e-30 } },
        // A `<length-percentage>` of each form, which a slot keeps.
        .{ .{ .length_percentage = .{ .px = 4, .percent = 0 } }, .{ .length_percentage = .{ .px = -0.25, .percent = 0 } } },
        .{ .{ .length_percentage = .{ .px = 0, .percent = 4 } }, .{ .length_percentage = .{ .px = 0, .percent = 37.5 } } },
        .{ .{ .length_percentage = .{ .px = 1, .percent = 2 } }, .{ .length_percentage = .{ .px = -0.25, .percent = 37.5 } } },
        .{ .{ .color = .rgba(0x3584e4a0) }, .{ .color = .transparent } },
        .{ .{ .angle = 180 }, .{ .angle = -0.001 } },
        .{ .{ .time = 0.25 }, .{ .time = 1200 } },
    };
    for (cases) |case| {
        const slot = try customs.openLive(testing.allocator, source, case[0], false, 0);
        const tokens = customs.tokensOf(customs.liveRun(slot));
        const tags = try testing.allocator.alloc(tokenizer.Token.Tag, tokens.len);
        defer testing.allocator.free(tags);
        for (tokens, tags) |token, *tag| tag.* = token.tag;
        for (case) |typed| {
            customs.setLive(slot, typed, 0);
            const again = customs.tokensOf(customs.liveRun(slot));
            var t: tokenizer.Tokenizer = .initRange(customs.text.items[0 .. customs.text.items.len - 1 :0], .{ .start = again[0].loc.start, .end = again[again.len - 1].loc.end });
            for (tags) |tag| try testing.expectEqual(tag, t.next().tag);
            try testing.expectEqual(tokenizer.Token.Tag.eof, t.next().tag);
            const computed = registered.compute(typed.syntaxOf(), again, customs.text.items);
            try testing.expectEqualDeep(typed, computed.typed);
        }
    }
}

test {
    _ = registered;
    _ = @import("custom_examples.zig");
    _ = @import("kept_customs_examples.zig");
    _ = @import("holes_examples.zig");
    _ = @import("light_examples.zig");
    _ = @import("live_examples.zig");
    _ = @import("scroll_timeline_examples.zig");
}

/// A page whose elements take a custom property that the program declares
/// with an `if()` of a `media()` test and of a `supports()` test.
const Tested = struct {
    pub const Props = struct {};

    pub fn render(_: *Tested, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        ui.setCustom(page, "--w", "if(media(width > 300px): #00ff00; else: #ff0000)");
        ui.setCustom(page, "--s", "if(supports(display: grid): #0000ff; else: #ff0000)");
        ui.setCustom(page, "--n", "if(supports(no-such-property: 1): #ff0000; else: #00ffff)");
        inline for (.{ "w", "s", "n" }) |name| ui.close(ui.open(.{ .id = .named(name), .classes = &.{.named(name)} }));
    }
};

test "if() reads the media() and supports() tests of a custom property the program declares, and follows the window (css-values-5 §if)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Tested, .{}, .{
        .size = .{ .w = 400, .h = 100 },
        .sheet = ".w { background-color: var(--w) } .s { background-color: var(--s) } .n { background-color: var(--n) }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Color.rgb(0x00ff00), examples.computed(&window, .named("w")).background);
    try testing.expectEqual(Color.rgb(0x0000ff), examples.computed(&window, .named("s")).background);
    try testing.expectEqual(Color.rgb(0x00ffff), examples.computed(&window, .named("n")).background);
    // A narrower window flips the media() test, and its value with it.
    try window.resize(.{ .w = 200, .h = 100 }, 1);
    try window.frame();
    try testing.expectEqual(Color.rgb(0xff0000), examples.computed(&window, .named("w")).background);
    try window.resize(.{ .w = 500, .h = 100 }, 1);
    try window.frame();
    try testing.expectEqual(Color.rgb(0x00ff00), examples.computed(&window, .named("w")).background);
}

const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const Color = @import("../../geometry.zig").Color;
