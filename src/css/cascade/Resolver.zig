//! Computes for one element the contextual values of a sheet, which need
//! what only the element knows (css-values-4 §calc-computed-value): what it
//! knows is written in and read by `css.compile`, so that it means what the
//! value written out means. A memo keyed by declaration and what it read
//! keeps each value, so that a steady frame allocates nothing. One that a
//! motion moves is kept for its pass alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const css_color = @import("../color.zig");
const logical = @import("../logical.zig");
const Sheet = @import("../Sheet.zig");
const system_colors = @import("../system_colors.zig");
const tokenizer = @import("../tokenizer.zig");
const css_values = @import("../values.zig");
const query = @import("../query.zig");
const fonts = @import("../fonts.zig");
const geometry = @import("../../geometry.zig");
const deep = @import("../../style/deep.zig");
const Weight = @import("../../text.zig").Font.Weight;
const registered = @import("../registered.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const attributes = @import("attributes.zig");
const Customs = @import("Customs.zig");
const Holes = @import("Holes.zig");
const MovingLists = @import("MovingLists.zig");
const Radii = @import("Radii.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const zooming = @import("zoom.zig");
const line_snap = @import("line_snap.zig");
const examples = @import("examples.zig");
const Color = geometry.Color;
const Token = tokenizer.Token;
const Resolver = @This();

memo: std.hash_map.Auto(Key, Outcome) = .empty,
/// What the custom properties of each map make of the values that read
/// them, so that a restyle whose map a value met before substitutes nothing.
/// Without a value that `attr()` or a live value goes into, whose map does
/// not say what it reads.
substitutions: std.hash_map.Auto(Substitution, ?Substituted) = .empty,
/// What the values that a motion moves compute to in this pass, and in the one
/// before. Their lists lie in `lists`, in `rooms` or, where the cascade copies
/// them, in the `scratch` of the pass.
passing: std.hash_map.Auto(Key, Outcome) = .empty,
passed: std.hash_map.Auto(Key, Outcome) = .empty,
/// The lists of those that a decor or a text points at.
lists: MovingLists = .{},
/// The rooms of the others, which hold as `kept` does, those that `forget`
/// took, and those that `freeForgotten` leaves for the next ones.
rooms: std.ArrayList(std.heap.ArenaAllocator.State) = .empty,
forgotten_rooms: std.ArrayList(std.heap.ArenaAllocator.State) = .empty,
spare_rooms: std.ArrayList(std.heap.ArenaAllocator.State) = .empty,
/// Whether `compute` keeps its value in `passing`, which then stands in the place
/// of `memo`.
is_passing: bool = false,
/// The classes the values that hold the grid's lists were read from.
kept: std.ArrayList(Rules.OneClass) = .empty,
/// The classes `forget` took from `kept`, which tapes point into until the
/// cascade restyled every view.
forgotten: std.ArrayList(Rules.OneClass) = .empty,
/// The lists of the values that `zoom` multiplied.
zoomed: zooming.Kept = .{},
/// The lists that `forget` took from `zoomed`.
forgotten_zoomed: std.ArrayList(zooming.Kept) = .empty,
/// Room for the sheet of one class that a value is read from.
text: std.ArrayList(u8) = .empty,
/// How many values the memo keeps before `trim` forgets them all.
limit: usize = 4096,
/// How many classes `kept` holds before `isFull`.
kept_limit: usize = 256,
/// The holes of each contextual value, by its index in `Rules.contextual`,
/// once a value read a live one.
templates: std.ArrayList(Template) = .empty,
/// Room for the lists of the values built from holes and of those in
/// `passing`, which hold until the next `trim`, and that of the pass before.
scratch: ?std.heap.ArenaAllocator = null,
last_scratch: ?std.heap.ArenaAllocator = null,
/// Room for the class that a value is read from, which holds until the next
/// one, so that a value that changes in every frame allocates nothing.
workspace: ?std.heap.ArenaAllocator = null,
/// What the element whose value `resolve` computes declares, where the value
/// holds an `attr()`.
declared: Tape.Declared = .{},
/// Where that element stands, where the value needs to know.
place: Place = .{},
/// How many values were built from holes.
filled: u64 = 0,
/// How many times custom properties were put into a value.
substituted: u64 = 0,
/// The lists of families and of features that the values computed last name,
/// which no declaration of the sheet writes out.
named: ?fonts.Found = null,
/// Whether `named` may hold a list that the text stack was not told.
has_new_names: bool = false,

/// What a contextual value compiles into.
pub const Template = union(enum) {
    /// Not looked at yet.
    unknown,
    /// No holes: it reads no registered property of a typed syntax, or
    /// needs more of the element.
    none,
    found: Found,
};

/// The holes a contextual value reads, and what it compiles into for each
/// form of their values met so far (`Holes.formsOf`) and each `Holes.Pins`.
pub const Found = struct {
    holes: []const Holes.Hole,
    compiled: std.ArrayList(Compiled) = .empty,

    /// Past this many the value is read as any other, since a compile reads
    /// it a dozen times.
    const max_compiled = 16;

    /// What the value compiled into for `forms` and for the pins of `digest`,
    /// or null when it has not yet.
    pub fn compiledFor(found: *const Found, forms: u16, digest: u64) ?*const Compiled {
        for (found.compiled.items) |*compiled| {
            if (compiled.forms == forms and compiled.pins == digest) return compiled;
        }
        return null;
    }
};

/// What a value compiles into for values of the forms `forms` and the pins
/// whose digest is `pins`: its holes, or null when its leaves follow them in
/// a way `Holes.fill` does not build.
pub const Compiled = struct {
    forms: u16,
    pins: u64,
    holes: ?Holes,
};

/// A contextual value, by its index in `Rules.contextual`, and a hash of
/// what it read of the element.
pub const Key = struct {
    contextual: u32,
    digest: u64,
};

/// A contextual value, by its index in `Rules.contextual`, and the custom
/// properties that go into it.
pub const Substitution = struct {
    contextual: u32,
    customs: Customs.Map,
};

/// The tokens that a substitution makes: what they need of the element, and
/// a hash of them. It is null for a value that is invalid at computed-value
/// time.
pub const Substituted = struct {
    needs: Rules.Needs,
    digest: u64,
    /// Whether they hold a color in a syntax that mixes in Oklab, or null until
    /// a motion asks.
    is_modern: ?bool = null,

    fn of(tokens: []const Token, source: []const u8, property: Style.Property) Substituted {
        return .{ .needs = Rules.needsOf(tokens, source, property), .digest = Customs.hashTokens(source, tokens) };
    }
};

/// What a contextual value computes to for an element.
pub const Outcome = union(enum) {
    value: Style.Value,
    /// Invalid at computed-value time.
    unset,
    /// A value zui cannot compute, such as a percentage of padding, which
    /// leaves the property to the declarations below it.
    skip,
};

/// What only the tree around an element tells, which few values need.
pub const Place = struct {
    /// What container query units measure for the element.
    container: query.Units = .{ .sizes = @splat(0) },
    /// What `sibling-index()` and `sibling-count()` are (css-values-5
    /// §tree-counting).
    siblings: tree.Position = .{ .index = 1, .count = 1 },
};

/// What an element knows that a contextual value may need.
pub const Context = struct {
    /// The metrics of the font that `em` and its kin measure: the
    /// element's, or its parent's for `font-size`.
    font: css_values.Font,
    /// The metrics of the root's font, for `rem` and its kin.
    root: css_values.Font,
    viewport: css_values.Viewport,
    /// The color `currentcolor` takes: the element's, or its parent's for
    /// `color`.
    color: Color,
    customs: Customs.Map,
    /// The element's used color scheme, which picks the system colors and
    /// the color of `light-dark()`.
    scheme: css_color.Scheme = .light,
    /// The accent color the desktop names, which `AccentColor` takes.
    accent: ?Color = null,
};

pub fn deinit(resolver: *Resolver, gpa: Allocator) void {
    resolver.memo.deinit(gpa);
    resolver.substitutions.deinit(gpa);
    resolver.passing.deinit(gpa);
    resolver.passed.deinit(gpa);
    resolver.lists.deinit(gpa);
    for (resolver.kept.items) |*one| one.deinit(gpa);
    resolver.kept.deinit(gpa);
    resolver.zoomed.deinit(gpa);
    resolver.freeForgotten(gpa);
    for ([_][]std.heap.ArenaAllocator.State{ resolver.rooms.items, resolver.spare_rooms.items }) |rooms| {
        for (rooms) |room| room.promote(gpa).deinit();
    }
    resolver.rooms.deinit(gpa);
    resolver.forgotten_rooms.deinit(gpa);
    resolver.spare_rooms.deinit(gpa);
    resolver.forgotten.deinit(gpa);
    resolver.forgotten_zoomed.deinit(gpa);
    resolver.text.deinit(gpa);
    resolver.forgetTemplates(gpa);
    resolver.templates.deinit(gpa);
    if (resolver.scratch) |arena| arena.deinit();
    if (resolver.last_scratch) |arena| arena.deinit();
    if (resolver.workspace) |arena| arena.deinit();
    if (resolver.named) |*named| named.deinit();
    resolver.* = undefined;
}

/// Forgets every value, whose declarations belong to a sheet that went.
pub fn reset(resolver: *Resolver, gpa: Allocator) void {
    resolver.memo.clearRetainingCapacity();
    resolver.substitutions.clearRetainingCapacity();
    resolver.forgetPassing();
    for (resolver.kept.items) |*one| one.deinit(gpa);
    resolver.kept.clearRetainingCapacity();
    for (resolver.rooms.items) |room| room.promote(gpa).deinit();
    resolver.rooms.clearRetainingCapacity();
    resolver.zoomed.deinit(gpa);
    resolver.zoomed = .{};
    resolver.forgetTemplates(gpa);
    if (resolver.named) |*named| named.deinit();
    resolver.named = null;
    resolver.has_new_names = false;
}

fn forgetTemplates(resolver: *Resolver, gpa: Allocator) void {
    for (resolver.templates.items) |*template| switch (template.*) {
        .found => |*found| {
            for (found.compiled.items) |*compiled| if (compiled.holes) |*holes| holes.deinit(gpa);
            found.compiled.deinit(gpa);
            gpa.free(found.holes);
        },
        .unknown, .none => {},
    };
    resolver.templates.clearRetainingCapacity();
}

/// Whether more classes and zoomed lists are kept than `kept_limit`, after
/// which the cascade forgets them.
pub fn isFull(resolver: *const Resolver) bool {
    return resolver.kept.items.len + resolver.rooms.items.len + resolver.zoomed.values.items.len > resolver.kept_limit;
}

/// Forgets every value while the sheet stays, and the classes kept for
/// them, which tapes point into until the cascade has restyled every view
/// and calls `freeForgotten`.
pub fn forget(resolver: *Resolver, gpa: Allocator) Allocator.Error!void {
    try resolver.forgotten_zoomed.append(gpa, resolver.zoomed);
    resolver.zoomed = .{};
    try resolver.forgotten.appendSlice(gpa, resolver.kept.items);
    resolver.kept.clearRetainingCapacity();
    try resolver.forgotten_rooms.appendSlice(gpa, resolver.rooms.items);
    resolver.rooms.clearRetainingCapacity();
    resolver.forgetPassing();
    resolver.memo.clearRetainingCapacity();
    resolver.substitutions.clearRetainingCapacity();
}

/// Forgets every value while the lists of those that hold one stay, since
/// the numbers of `Radii` in them may go to other radii.
pub fn forgetNumbers(resolver: *Resolver) void {
    resolver.memo.clearRetainingCapacity();
}

/// Forgets what the substitutions made, once a test of an `if()` that only
/// the window decides has flipped. The values they computed to stay.
pub fn forgetSubstitutions(resolver: *Resolver) void {
    resolver.substitutions.clearRetainingCapacity();
}

/// Forgets the values, once those computed at another scale snap the width of a
/// line to other pixels, or the text stack forgot the lists some name. The classes kept for them stay, as `trim` leaves them.
pub fn forgetValues(resolver: *Resolver) void {
    resolver.memo.clearRetainingCapacity();
}

/// Forgets what the values that a motion moves computed to, whose lists go.
pub fn forgetPassing(resolver: *Resolver) void {
    resolver.passing.clearRetainingCapacity();
    resolver.passed.clearRetainingCapacity();
}

/// Frees the classes and the rooms that `forget` took, once no tape points into
/// them.
pub fn freeForgotten(resolver: *Resolver, gpa: Allocator) void {
    for (resolver.forgotten_rooms.items) |room| {
        var arena = room.promote(gpa);
        // One pass may take many past the limit.
        if (resolver.spare_rooms.items.len < 2 * resolver.kept_limit) if (resolver.spare_rooms.ensureUnusedCapacity(gpa, 1)) {
            _ = arena.reset(.retain_capacity);
            resolver.spare_rooms.appendAssumeCapacity(arena.state);
            continue;
        } else |_| {};
        arena.deinit();
    }
    resolver.forgotten_rooms.clearRetainingCapacity();
    for (resolver.forgotten.items) |*one| one.deinit(gpa);
    resolver.forgotten.clearRetainingCapacity();
    for (resolver.forgotten_zoomed.items) |*zoomed| zoomed.deinit(gpa);
    resolver.forgotten_zoomed.clearRetainingCapacity();
}

/// Forgets every value once the memo holds more than `limit`, so that
/// values that change in every frame do not grow it for as long as they
/// change, and the lists of the values built from holes, which the last
/// restyle put in its decors. A restyle calls it before it computes any
/// value.
pub fn trim(resolver: *Resolver) void {
    if (resolver.memo.count() > resolver.limit) resolver.memo.clearRetainingCapacity();
    if (resolver.substitutions.count() > resolver.limit) resolver.substitutions.clearRetainingCapacity();
    if (resolver.scratch) |*arena| {
        if (resolver.passing.count() + resolver.passed.count() != 0) return resolver.turn();
        _ = arena.reset(.retain_capacity);
    }
}

/// Makes the pass that ends the one before. Out of line, as most windows have no
/// value that a motion moves.
noinline fn turn(resolver: *Resolver) void {
    std.mem.swap(std.hash_map.Auto(Key, Outcome), &resolver.passing, &resolver.passed);
    resolver.passing.clearRetainingCapacity();
    std.mem.swap(?std.heap.ArenaAllocator, &resolver.scratch, &resolver.last_scratch);
    if (resolver.scratch) |*arena| _ = arena.reset(.retain_capacity);
}

/// Has each value computed until `endPassing` hold for its pass alone, as one
/// that a motion moves does.
pub fn beginPassing(resolver: *Resolver, gpa: Allocator) void {
    if (resolver.scratch == null) resolver.scratch = .init(gpa);
    std.mem.swap(std.hash_map.Auto(Key, Outcome), &resolver.memo, &resolver.passing);
    resolver.is_passing = true;
}

pub fn endPassing(resolver: *Resolver) void {
    std.mem.swap(std.hash_map.Auto(Key, Outcome), &resolver.memo, &resolver.passing);
    resolver.is_passing = false;
}

/// The value the contextual value at `index` of `rules` computes to for an
/// element that knows `context` and inherits the weight `weight`, which
/// `bolder` and `lighter` step from. The weight is not a field of `context`,
/// which `resolve` copies whole: a byte more there cost seventeen
/// instructions a copy in the benchmark's gradients scene.
/// `radii` is the list of `rules` that the number of a corner names.
pub fn resolve(resolver: *Resolver, gpa: Allocator, rules: *const Rules, radii: *Radii, customs: *Customs, index: u32, context: Context, weight: Weight) Allocator.Error!Outcome {
    const contextual = rules.contextual[index];
    // Null where only the sheet or `substitutions` knows them.
    var tokens: ?[]const Token = null;
    var substituted: Substituted = .{ .needs = contextual.needs, .digest = 0 };
    if (contextual.needs.contains(.customs)) {
        if (customs.hasLive()) {
            if (try resolver.fill(gpa, rules, customs, index, context)) |value| return .{ .value = value };
        }
        const substitution: Substitution = .{ .contextual = index, .customs = context.customs };
        if (resolver.substitutions.get(substitution)) |known| {
            substituted = known orelse return .unset;
        } else {
            const made = try resolver.substituteNew(gpa, &rules.sheet, customs, contextual, substitution) orelse return .unset;
            tokens = made.tokens;
            substituted = made.substituted;
        }
    }
    const needs = substituted.needs;
    var key: Key = .{ .contextual = index, .digest = digestOf(substituted.digest, needs, context, weight) };
    if (needs.contains(.container)) key.digest = std.hash.Wyhash.hash(key.digest, std.mem.asBytes(&resolver.place.container.sizes));
    if (needs.contains(.siblings)) key.digest = std.hash.Wyhash.hash(key.digest, std.mem.asBytes(&resolver.place.siblings));
    if (resolver.memo.get(key)) |outcome| return outcome;
    return resolver.compute(gpa, rules, radii, customs, key, tokens, context, weight);
}

/// What `substituteNew` makes.
const Made = struct { tokens: []const Token, substituted: Substituted };

/// The value of `contextual` with its custom properties substituted, which
/// `resolve` keeps at `substitution`, or null when that makes it invalid at
/// computed-value time. Out of line, for the reason of `compute`.
noinline fn substituteNew(resolver: *Resolver, gpa: Allocator, sheet: *const Sheet, customs: *Customs, contextual: Rules.Contextual, substitution: Substitution) Allocator.Error!?Made {
    const tokens = try resolver.substitute(gpa, sheet, customs, substitution.customs, contextual.needs, writtenOf(sheet, contextual));
    const substituted: ?Substituted = if (tokens) |found| .of(found, customs.sourceOf(sheet.source), contextual.property) else null;
    if (isLasting(sheet, customs, contextual, substitution.customs, tokens)) try resolver.substitutions.put(gpa, substitution, substituted);
    return .{ .tokens = tokens orelse return null, .substituted = substituted.? };
}

/// The value of `contextual` as `sheet` writes it.
fn writtenOf(sheet: *const Sheet, contextual: Rules.Contextual) []const Token {
    const value = sheet.declarations[contextual.declaration].value;
    return sheet.tokens[value.start..value.end];
}

/// Computes what `resolve` keeps at `key`. `tokens` is the value with its
/// custom properties substituted, or null where only the sheet or
/// `substitutions` knew them. Out of line, so that `resolve` stays small for a
/// value it has kept.
noinline fn compute(resolver: *Resolver, gpa: Allocator, rules: *const Rules, radii: *Radii, customs: *Customs, key: Key, tokens: ?[]const Token, context: Context, weight: Weight) Allocator.Error!Outcome {
    if (tokens) |made| {
        if (!resolver.is_passing and customs.isMoving(made)) return resolver.computeMoving(gpa, rules, radii, customs, key, made, context, weight);
    }
    try resolver.memo.ensureUnusedCapacity(gpa, 1);
    const contextual = rules.contextual[key.contextual];
    const sheet = &rules.sheet;
    const has_customs = contextual.needs.contains(.customs);
    const written = writtenOf(sheet, contextual);
    const found = tokens orelse if (has_customs) (try resolver.substitute(gpa, sheet, customs, context.customs, contextual.needs, written)).? else written;
    // The tokens of the custom properties may point past the sheet's source,
    // into the text the customs keep, which begins with it.
    const source = customs.sourceOf(sheet.source);
    // A CSS-wide keyword alone acts as if it had been written
    // (css-variables-1 §substitute-a-var).
    const keyword = if (has_customs) Customs.keywordOf(found, source) else null;
    // What `normal` is in a gap is of the element itself, whatever it inherits.
    const is_em = contextual.property == .column_em or contextual.property == .lanes_em;
    var outcome: Outcome = if (is_em) .{ .value = .{ .length = @floatCast(context.font.size) } } else if (keyword) |value| .{ .value = value } else try resolver.read(gpa, sheet, radii, source, contextual, found, has_customs, context, weight);
    if (line_snap.isWidth(contextual.property) and outcome == .value) outcome.value = line_snap.snappedValue(outcome.value, rules.scale orelse 1);
    resolver.memo.putAssumeCapacity(key, outcome);
    return outcome;
}

/// `compute` for a value that a motion moves, which is kept for its pass alone.
noinline fn computeMoving(resolver: *Resolver, gpa: Allocator, rules: *const Rules, radii: *Radii, customs: *Customs, key: Key, tokens: []const Token, context: Context, weight: Weight) Allocator.Error!Outcome {
    if (resolver.passing.get(key)) |outcome| return outcome;
    if (resolver.scratch == null) resolver.scratch = .init(gpa);
    if (try resolver.again(key, rules.contextual[key.contextual].property)) |outcome| {
        try resolver.passing.ensureUnusedCapacity(gpa, 1);
        // Not `putAssumeCapacity`, so that the compiler inlines the one in `compute`.
        resolver.passing.putAssumeCapacityNoClobber(key, outcome);
        return outcome;
    }
    resolver.is_passing = true;
    std.mem.swap(std.hash_map.Auto(Key, Outcome), &resolver.memo, &resolver.passing);
    defer {
        std.mem.swap(std.hash_map.Auto(Key, Outcome), &resolver.memo, &resolver.passing);
        resolver.is_passing = false;
    }
    return resolver.compute(gpa, rules, radii, customs, key, tokens, context, weight);
}

/// Whether what `map` made of `contextual`, the tokens `made`, is the same
/// for as long as the map is kept: no `attr()` of the element goes into it,
/// and no live value, whose text changes while its map stays.
fn isLasting(sheet: *const Sheet, customs: *const Customs, contextual: Rules.Contextual, map: Customs.Map, made: ?[]const Token) bool {
    if (contextual.needs.contains(.attributes)) return false;
    if (made) |tokens| if (customs.hasLiveToken(tokens)) return false;
    // A test of an `if()` may read a live value that the result does not hold.
    return !holdsIf(sheet, contextual) or !customs.isLiveIn(map);
}

/// `tokens` with what `map` holds in the place of each `var()`, and what the
/// element declares in the place of each `attr()`, or null when that makes
/// them invalid at computed-value time. They point into
/// `Customs.sourceOf`, and hold until the next substitution.
pub fn substitute(resolver: *Resolver, gpa: Allocator, sheet: *const Sheet, customs: *Customs, map: Customs.Map, needs: Rules.Needs, tokens: []const Token) Allocator.Error!?[]const Token {
    resolver.substituted += 1;
    var read_tokens = tokens;
    if (needs.contains(.attributes)) {
        if (resolver.scratch == null) resolver.scratch = .init(gpa);
        const run = try attributes.substitute(gpa, resolver.scratch.?.allocator(), customs, sheet, resolver.declared, tokens) orelse return null;
        read_tokens = customs.tokensOf(run);
    }
    return customs.substitute(gpa, sheet.source, map, read_tokens);
}

/// Writes the declaration of `contextual` to `out` with what `resolve` would
/// put in the place of what it needs, or nothing where it computes to no
/// value.
pub fn writeDeclaration(resolver: *Resolver, gpa: Allocator, out: *std.Io.Writer.Allocating, sheet: *const Sheet, customs: *Customs, contextual: Rules.Contextual, context: Context, weight: Weight) Allocator.Error!void {
    const declaration = sheet.declarations[contextual.declaration];
    var tokens = sheet.tokens[declaration.value.start..declaration.value.end];
    if (contextual.needs.contains(.customs)) tokens = try resolver.substitute(gpa, sheet, customs, context.customs, contextual.needs, tokens) orelse return;
    const start = out.written().len;
    out.writer.print("{s}: ", .{sheet.propertyName(declaration)}) catch return error.OutOfMemory;
    const is_written = writeValue(&out.writer, customs.sourceOf(sheet.source), contextual.property, tokens, context, &resolver.place, weight) catch return error.OutOfMemory;
    if (!is_written) return out.shrinkRetainingCapacity(start);
    out.writer.writeAll("; ") catch return error.OutOfMemory;
}

/// The contextual value at `index` built from its holes, when it compiles
/// into holes and one of them reads a live value now, or null to read it
/// as any other. Out of line, for the reason of `compute`.
noinline fn fill(resolver: *Resolver, gpa: Allocator, rules: *const Rules, customs: *const Customs, index: u32, context: Context) Allocator.Error!?Style.Value {
    if (resolver.templates.items.len != rules.contextual.len) {
        resolver.forgetTemplates(gpa);
        try resolver.templates.appendNTimes(gpa, .unknown, rules.contextual.len);
    }
    const template = &resolver.templates.items[index];
    if (template.* == .unknown) {
        var buffer: [Holes.max_holes]Holes.Hole = undefined;
        // The branch of an `if()` follows the live values, so its value
        // is read whole each time.
        const found = if (rules.contextual[index].is_far or holdsIf(&rules.sheet, rules.contextual[index])) null else Holes.find(&buffer, &rules.sheet, customs, rules.contextual[index]);
        template.* = if (found) |holes| .{ .found = .{ .holes = try gpa.dupe(Holes.Hole, holes) } } else .none;
    }
    const found = switch (template.*) {
        .found => |*found| found,
        .unknown, .none => return null,
    };
    const source = customs.sourceOf(rules.sheet.source);
    var values: [Holes.max_holes]registered.Typed = undefined;
    var is_live = false;
    for (found.holes, values[0..found.holes.len]) |hole, *value| {
        if (hole.syntax == .universal) {
            value.* = Holes.Pins.stand_in;
            continue;
        }
        const tokens = customs.valueOf(context.customs, hole.name) orelse return null;
        if (customs.typedOf(tokens)) |typed| {
            value.* = typed;
            is_live = true;
            continue;
        }
        value.* = switch (registered.compute(hole.syntax, tokens, source)) {
            .typed => |typed| typed,
            .kept, .invalid => return null,
        };
    }
    if (!is_live) return null;
    const pins = Holes.Pins.of(found.holes, rules.sheet.source, customs, context.customs, rules.contextual[index].property) orelse return null;
    const forms = Holes.formsOf(values[0..found.holes.len]);
    const compiled = found.compiledFor(forms, pins.digest) orelse made: {
        if (found.compiled.items.len == Found.max_compiled) return null;
        try found.compiled.ensureUnusedCapacity(gpa, 1);
        const holes = try Holes.compile(gpa, &rules.sheet, rules.contextual[index], found.holes, forms, &pins);
        found.compiled.appendAssumeCapacity(.{ .forms = forms, .pins = pins.digest, .holes = holes });
        break :made &found.compiled.items[found.compiled.items.len - 1];
    };
    const holes = &(compiled.holes orelse return null);
    if (resolver.scratch == null) resolver.scratch = .init(gpa);
    const value = try holes.fill(resolver.scratch.?.allocator(), values[0..found.holes.len]) orelse return null;
    resolver.filled += 1;
    return value;
}

/// Whether the value of `contextual` holds an `if()`.
fn holdsIf(sheet: *const Sheet, contextual: Rules.Contextual) bool {
    const value = sheet.declarations[contextual.declaration].value;
    for (sheet.tokens[value.start..value.end]) |token| {
        if (token.tag != .function) continue;
        const raw = token.loc.slice(sheet.source);
        if (tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "if")) return true;
    }
    return false;
}

/// A hash of `seed`, the hash of the tokens of a value, and of what `needs`
/// reads of `context` and `weight`, or `seed` itself where that is nothing.
fn digestOf(seed: u64, needs: Rules.Needs, context: Context, weight: Weight) u64 {
    if (needs.eql(.empty)) return seed;
    var hasher: std.hash.Wyhash = .init(seed);
    if (needs.contains(.font)) {
        hashFont(&hasher, context.font);
        hasher.update(&.{@backingInt(weight)});
    }
    if (needs.contains(.root)) hashFont(&hasher, context.root);
    if (needs.contains(.glyph_metrics)) {
        hashGlyphMetrics(&hasher, context.font);
        hashGlyphMetrics(&hasher, context.root);
    }
    if (needs.contains(.viewport)) {
        for ([_]css_values.Size{ context.viewport.small, context.viewport.large, context.viewport.dynamic }) |size| {
            hasher.update(std.mem.asBytes(&size.width));
            hasher.update(std.mem.asBytes(&size.height));
        }
    }
    if (needs.contains(.color)) hasher.update(&.{ context.color.r, context.color.g, context.color.b, context.color.a });
    if (needs.contains(.scheme)) {
        const accent = context.accent orelse Color.transparent;
        hasher.update(&.{ @backingInt(context.scheme), @intFromBool(context.accent != null), accent.r, accent.g, accent.b, accent.a });
    }
    return hasher.final();
}

fn hashFont(hasher: *std.hash.Wyhash, font: css_values.Font) void {
    hasher.update(std.mem.asBytes(&font.size));
    const line_height = font.line_height orelse -1;
    hasher.update(std.mem.asBytes(&line_height));
}

/// Hashes what `hashFont` leaves out, which two fonts of one size and line
/// height may differ in (`Rules.Need.glyph_metrics`).
fn hashGlyphMetrics(hasher: *std.hash.Wyhash, font: css_values.Font) void {
    for ([_]?f64{ font.x_height, font.cap_height, font.zero_advance, font.water_advance }) |metric| {
        const known = metric orelse -1;
        hasher.update(std.mem.asBytes(&known));
    }
}

/// Reads `tokens`, the value of the declaration of `contextual`, with what
/// `context` knows put in place, from a sheet of one class.
/// `has_substituted` says that a `var()` made the tokens, which makes a
/// value the property does not take invalid at computed-value time.
fn read(resolver: *Resolver, gpa: Allocator, sheet: *const Sheet, radii: *Radii, source: []const u8, contextual: Rules.Contextual, tokens: []const Token, has_substituted: bool, context: Context, weight: Weight) Allocator.Error!Outcome {
    if (Customs.isMatchParent(contextual.property, tokens, source)) return .{ .value = .match_parent };
    resolver.text.clearRetainingCapacity();
    var out: std.Io.Writer.Allocating = .fromArrayList(gpa, &resolver.text);
    defer resolver.text = out.toArrayList();
    const is_written = write(&out.writer, sheet, source, contextual, tokens, context, &resolver.place, weight) catch return error.OutOfMemory;
    if (!is_written) return .skip;
    const invalid: Outcome = if (has_substituted) .unset else .skip;
    const written = out.written();
    const one_class: [:0]const u8 = written[0 .. written.len - 1 :0];
    if (resolver.workspace == null) resolver.workspace = .init(gpa);
    _ = resolver.workspace.?.reset(.retain_capacity);
    const arena = resolver.workspace.?.allocator();
    const parsed = Sheet.parse(arena, one_class, null) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ParseCss => invalid,
    };
    const flow: logical.Flow = if (contextual.is_far) .far else .initial;
    const compiled = try classes.compileUsing(arena, arena, &parsed, flow);
    const names_fonts = switch (contextual.property) {
        .font_family, .font_variant_alternates, .font_palette => has_substituted,
        .font_feature_settings, .font_variation_settings => true,
        else => false,
    };
    if (names_fonts) {
        try fonts.find(&parsed, &.{}, try resolver.roomForNames(gpa));
    }
    const value = valueOf(&compiled, contextual.property) orelse {
        if (compiled.unmapped.len == 0) return if (contextual.is_shorthand) .{ .value = .initial } else .skip;
        const is_unmapped_value = for (compiled.unmapped) |unmapped| {
            if (unmapped.reason == .value) break true;
        } else false;
        return if (is_unmapped_value) invalid else .skip;
    };
    if (!deep.isPointing(value)) return .{ .value = try Rules.internRadius(radii, gpa, contextual.property, &compiled.classes[0], value) };
    if (resolver.is_passing) return .{ .value = try resolver.lend(gpa, contextual.property, value) };
    // The tape will point into the class's lists and functions, which stay
    // while the sheet does.
    try resolver.kept.ensureUnusedCapacity(gpa, 1);
    const copy = try gpa.dupeSentinel(u8, one_class, 0);
    errdefer gpa.free(copy);
    var kept_sheet = Sheet.parse(gpa, copy, null) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ParseCss => invalid,
    };
    errdefer kept_sheet.deinit(gpa);
    const kept_compiled = try classes.compileFlowing(gpa, &kept_sheet, flow);
    resolver.kept.appendAssumeCapacity(.{ .sheet = kept_sheet, .compiled = kept_compiled });
    return .{ .value = valueOf(&kept_compiled, contextual.property).? };
}

/// `value` of `property`, which a motion moves, with its list where it lasts as
/// long as the element that takes it needs.
fn lend(resolver: *Resolver, gpa: Allocator, property: Style.Property, value: Style.Value) Allocator.Error!Style.Value {
    if (isCopied(property, value)) return Holes.copy(.zoom, resolver.scratch.?.allocator(), value);
    if (try resolver.lists.intern(gpa, value)) |held| return held;
    try resolver.rooms.ensureUnusedCapacity(gpa, 1);
    var arena: std.heap.ArenaAllocator = if (resolver.spare_rooms.pop()) |spare| spare.promote(gpa) else .init(gpa);
    errdefer arena.deinit();
    const held = try Holes.copy(.zoom, arena.allocator(), value);
    resolver.rooms.appendAssumeCapacity(arena.state);
    return held;
}

/// Whether the cascade copies the list of `value` of `property` into what the
/// element holds: `MovingLayers`, `Rules.internImages`, or what composes a grid
/// template, the shape of a float, a motion path or the lines in gaps.
fn isCopied(property: Style.Property, value: Style.Value) bool {
    return switch (value) {
        .image => property == .border_image_source or property == .mask_border_source,
        .tracks, .track_sizes, .shape_outside, .offset_path, .rule_widths, .rule_styles, .rule_colors => true,
        .images, .layer_sizes, .positions, .layer_offsets, .repeats, .box_edges, .attachments, .blends, .mask_modes, .composites, .basic_shape, .border_shape => true,
        else => false,
    };
}

/// What the last pass kept at `key` of a value of `property`, for this one too,
/// so that a value that rests while others of its element move is read once. Null
/// when it kept none.
fn again(resolver: *Resolver, key: Key, property: Style.Property) Allocator.Error!?Outcome {
    const outcome = resolver.passed.get(key) orelse return null;
    return switch (outcome) {
        .value => |value| if (isCopied(property, value)) .{ .value = try Holes.copy(.zoom, resolver.scratch.?.allocator(), value) } else outcome,
        .unset, .skip => outcome,
    };
}

/// `named`, to which the caller adds a name for the text stack, without those
/// that the stack was told where they are many.
pub noinline fn roomForNames(resolver: *Resolver, gpa: Allocator) Allocator.Error!*fonts.Found {
    if (resolver.named == null) resolver.named = .init(gpa);
    const named = &resolver.named.?;
    if (!resolver.has_new_names and named.nameCount() >= max_named) named.reset();
    resolver.has_new_names = true;
    return named;
}

/// How many names `named` keeps once the text stack was told them.
const max_named = 64;

/// `writeValue` for no element in particular, which tells whether a property
/// takes `tokens`, where they need no custom property.
pub fn writeSample(writer: *std.Io.Writer, source: []const u8, tokens: []const Token) std.Io.Writer.Error!bool {
    return writeSampleOf(writer, source, .background, tokens);
}

/// `writeSample` for a value of `property`, whose keywords and percentages an
/// element may compute too.
pub fn writeSampleOf(writer: *std.Io.Writer, source: []const u8, property: Style.Property, tokens: []const Token) std.Io.Writer.Error!bool {
    const font: css_values.Font = .fallback(16, 15, 20);
    const context: Context = .{ .font = font, .root = font, .viewport = .init(.{ .width = 1000, .height = 1000 }), .color = .transparent, .customs = .empty };
    // A property that takes no number under two takes a count held there.
    return writeValue(writer, source, property, tokens, context, &.{ .siblings = .{ .index = 2, .count = 2 } }, .regular);
}

/// Writes a sheet of one class that declares `tokens`, which point into
/// `source`, for the property of `contextual`, with what `context` knows in
/// the place of what they need, and a NUL after it. Returns false when the
/// element cannot give a unit what it needs, such as `cap` with no metrics
/// of its font.
fn write(writer: *std.Io.Writer, sheet: *const Sheet, source: []const u8, contextual: Rules.Contextual, tokens: []const Token, context: Context, place: *const Place, weight: Weight) std.Io.Writer.Error!bool {
    const declaration = sheet.declarations[contextual.declaration];
    try writer.writeAll(".d { ");
    if (contextual.property == .vertical_align or contextual.property == .baseline_shift) if (context.font.line_height) |line_height| {
        try writer.print("font-size: {d}px; line-height: {d}px; ", .{ context.font.size, line_height });
    };
    // A `drop-shadow()` of no color takes the element's.
    if (Rules.takesOwnColor(contextual.property) or contextual.property == .filter or contextual.property == .backdrop_filter) {
        try writer.writeAll("color: ");
        try writeColor(writer, context.color);
        try writer.writeAll("; ");
    }
    try writer.print("{s}: ", .{sheet.propertyName(declaration)});
    if (!try writeValue(writer, source, contextual.property, tokens, context, place, weight)) return false;
    try writer.writeAll(" }\n\x00");
    return true;
}

/// The share of the size of `font` that the metric `tokens` name is, the
/// x-height where they name none, as `from-font` computes to it (css-fonts-5
/// §3.4).
fn aspectOf(tokens: []const Token, source: []const u8, font: css_values.Font) f64 {
    if (font.size == 0) return 0;
    const metric: ?f64 = for (tokens) |token| {
        const raw = token.loc.slice(source);
        if (tokenizer.eqlKeyword(raw, "cap-height")) break font.cap_height;
        if (tokenizer.eqlKeyword(raw, "ch-width")) break font.zero_advance;
        if (tokenizer.eqlKeyword(raw, "ic-width")) break font.water_advance;
        if (tokenizer.eqlKeyword(raw, "ic-height")) break font.size;
    } else font.x_height;
    return (metric orelse (font.size / 2)) / font.size;
}

/// Writes `tokens`, which point into `source`, as `write` does the value
/// of `property`. The color of `light-dark()` that the element's scheme
/// picks is written in its place, with what it needs in turn put in place.
/// An empty comment keeps apart two tokens that no source holds side by
/// side (css-syntax-3 §9).
pub fn writeValue(writer: *std.Io.Writer, source: []const u8, property: Style.Property, tokens: []const Token, context: Context, place: *const Place, weight: Weight) std.Io.Writer.Error!bool {
    const units: css_values.Context = .{ .font = context.font, .root = context.root, .viewport = context.viewport };
    const is_font_percent = property == .font_size or property == .line_height;
    var i: usize = 0;
    while (i < tokens.len) : (i += 1) {
        const token = tokens[i];
        const raw = token.loc.slice(source);
        if (i != 0 and tokens[i - 1].loc.end != token.loc.start) try writer.writeAll("/**/");
        switch (token.tag) {
            .dimension => if (css_values.Numeric.fromToken(token, source)) |numeric| {
                if (query.Units.Basis.of(numeric.unit)) |basis| {
                    try writer.print("{d}px", .{numeric.value * place.container.sizes[@backingInt(basis)] / 100});
                    continue;
                }
                if (numeric.unit.stage() == .restyle) {
                    const pixels = numeric.resolve(units) orelse return false;
                    try writer.print("{d}px", .{pixels.value});
                    continue;
                }
            },
            .percentage => if (is_font_percent) {
                try writer.print("{d}px", .{tokenizer.numberValue(raw) / 100 * context.font.size});
                continue;
            },
            .ident => if (tokenizer.eqlKeyword(raw, "currentcolor")) {
                try writeColor(writer, context.color);
                continue;
            } else if (Rules.systemColorOf(property, raw)) |system| {
                try writeColor(writer, system_colors.palette(context.scheme, context.accent).get(system));
                continue;
            } else if (property == .font_weight) {
                // The table of css-fonts-4 §2.2.1 over the inherited weight.
                if (tokenizer.eqlKeyword(raw, "bolder")) {
                    try writer.print("{d}", .{weight.bolder().number()});
                    continue;
                }
                if (tokenizer.eqlKeyword(raw, "lighter")) {
                    try writer.print("{d}", .{weight.lighter().number()});
                    continue;
                }
            } else if (property == .font_size_adjust and tokenizer.eqlKeyword(raw, "from-font")) {
                try writer.print("{d}", .{aspectOf(tokens[0..i], source, context.font)});
                continue;
            } else if (property == .font_size) {
                // A ratio of 1.2 between sizes, as css-fonts-4
                // §relative-size-value suggests and WebKit takes.
                const size = context.font.size;
                if (tokenizer.eqlKeyword(raw, "larger")) {
                    try writer.print("{d}px", .{size * 1.2});
                    continue;
                }
                if (tokenizer.eqlKeyword(raw, "smaller")) {
                    try writer.print("{d}px", .{size / 1.2});
                    continue;
                }
            },
            .function => if (tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "light-dark")) {
                if (lightDarkArguments(tokens, i)) |arguments| {
                    const chosen = if (context.scheme == .light) arguments.light else arguments.dark;
                    if (!try writeValue(writer, source, property, tokens[chosen.start..chosen.end], context, place, weight)) return false;
                    i = arguments.end;
                    continue;
                }
            } else if (Rules.siblingCounter(raw)) |counter| {
                const end = if (i + 1 < tokens.len and tokens[i + 1].tag == .whitespace) i + 2 else i + 1;
                if (end >= tokens.len or tokens[end].tag != .r_paren) return false;
                try writer.print("{d}", .{switch (counter) {
                    .index => place.siblings.index,
                    .count => place.siblings.count,
                }});
                i = end;
                continue;
            },
            .whitespace => {
                try writer.writeByte(' ');
                continue;
            },
            else => {},
        }
        try writer.writeAll(raw);
    }
    return true;
}

fn writeColor(writer: *std.Io.Writer, c: Color) std.Io.Writer.Error!void {
    try writer.print("#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b, c.a });
}

/// Where the two arguments of the `light-dark()` whose name is at `open`
/// lie in `tokens`, and the index of the `)` that closes it, or null when
/// it has no comma at its top or an argument that is a string, which leaves
/// it for the parser of the value to refuse.
fn lightDarkArguments(tokens: []const Token, open: usize) ?struct { light: Sheet.Range, dark: Sheet.Range, end: usize } {
    var depth: usize = 0;
    var comma: ?usize = null;
    var i = open + 1;
    while (i < tokens.len) : (i += 1) switch (tokens[i].tag) {
        .string => if (depth == 0) return null,
        .function, .l_paren, .l_bracket, .l_brace => depth += 1,
        .r_paren, .r_bracket, .r_brace => {
            if (depth == 0) {
                const at = comma orelse return null;
                return .{ .light = .{ .start = @intCast(open + 1), .end = @intCast(at) }, .dark = .{ .start = @intCast(at + 1), .end = @intCast(i) }, .end = i };
            }
            depth -= 1;
        },
        .comma => if (depth == 0 and comma == null) {
            comma = i;
        },
        else => {},
    };
    return null;
}

/// What the class of `compiled` sets `property` to: what it read of its one
/// declaration, or the longhand it read when it could not compose the rest.
/// A declaration that only waits for context gives what it read: the size
/// of `font`, or its weight while its `larger` waits.
pub fn valueOf(compiled: *const classes.Compiled, property: Style.Property) ?Style.Value {
    if (compiled.classes.len != 1) return null;
    const is_read = for (compiled.unmapped) |unmapped| {
        if (unmapped.reason != .context) break false;
    } else true;
    if (!is_read and !Rules.isLonghand(property)) return null;
    return Rules.valueOf(property, &compiled.classes[0]);
}

test "a value in ex, cap or ch is kept apart for fonts of one size and line height whose glyphs differ" {
    const viewport: css_values.Viewport = .init(.{ .width = 800, .height = 600 });
    const serif: Context = .{
        .font = .{ .size = 20, .cap_height = 13, .zero_advance = 10, .line_height = 23 },
        .root = .{ .size = 16 },
        .viewport = viewport,
        .color = .transparent,
        .customs = .empty,
    };
    var mono = serif;
    mono.font.zero_advance = 12;
    const ch: Rules.Needs = .initMany(&.{ .font, .glyph_metrics });
    try std.testing.expect(digestOf(0, ch, serif, .regular) != digestOf(0, ch, mono, .regular));
    var tall = serif;
    tall.font.cap_height = 14;
    try std.testing.expect(digestOf(0, ch, serif, .regular) != digestOf(0, ch, tall, .regular));
    var short = serif;
    short.font.x_height = 9;
    try std.testing.expect(digestOf(0, ch, serif, .regular) != digestOf(0, ch, short, .regular));
    // `em` reads none, and is kept once for all.
    const em: Rules.Needs = .initOne(.font);
    try std.testing.expectEqual(digestOf(0, em, serif, .regular), digestOf(0, em, mono, .regular));
}

test "a value that a contextual unit or a var() computes keeps its lists, and paints as the same value written in pixels" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("computed"), .classes = examples.classes(&.{ "box", "computed" }) } },
        .{ .box = .{ .id = .named("written"), .classes = examples.classes(&.{ "box", "written" }) } },
    } };
    // Each value of `.computed` holds a list or a pointer: of the layers'
    // longhands, of an image's stops, of a clip path and of filters.
    var window = try examples.open(&root,
        \\.box { width: 40px; height: 40px; font-size: 10px; color: green; border: 2px solid }
        \\.computed { --c: orange; background: linear-gradient(red, blue) 2em 1em / 1em 2em no-repeat; clip-path: polygon(0 0, 2em 0, 2em 2em); filter: drop-shadow(1px 0 0 currentcolor); border-image: linear-gradient(var(--c), blue) 1 }
        \\.written { background: linear-gradient(red, blue) 20px 10px / 10px 20px no-repeat; clip-path: polygon(0 0, 20px 0, 20px 20px); filter: drop-shadow(1px 0 0 green); border-image: linear-gradient(orange, blue) 1 }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[0];
    const computed = tape.decors.items[tape.decorOf(examples.find(&window, .named("computed"))).?];
    const written = tape.decors.items[tape.decorOf(examples.find(&window, .named("written"))).?];
    try std.testing.expectEqual(1, written.effect.backgrounds.len);
    try std.testing.expect(Style.eqlDeep(written.effect.backgrounds, computed.effect.backgrounds));
    try std.testing.expect(Style.eqlDeep(written.effect.clip_path.?.*, computed.effect.clip_path.?.*));
    try std.testing.expect(Style.eqlDeep(written.effect.filter, computed.effect.filter));
    try std.testing.expect(Style.eqlDeep(written.effect.images.?.*, computed.effect.images.?.*));
}

test "a computed value that holds no list allocates nothing once another was computed" {
    const root: examples.Element = .{ .children = &.{.{ .box = .{ .classes = examples.classes(&.{"box"}) } }} };
    var window = try examples.open(&root, ".box { font-size: calc(1em + 2vw); width: min(10em, 50vw) }");
    defer window.deinit();
    const styles = window.core.styles.?;
    const rules = &styles.rules;
    try std.testing.expectEqual(2, rules.contextual.len);
    const context: Context = .{
        .font = .{ .size = 20 },
        .root = .{ .size = 16 },
        .viewport = .init(.{ .width = 800, .height = 600 }),
        .color = .transparent,
        .customs = .empty,
    };
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var resolver: Resolver = .{};
    defer resolver.deinit(failing.allocator());
    var allocations: usize = 0;
    // The third time finds the room that the second put in one piece.
    for (0..3) |_| {
        allocations = failing.allocations;
        for (rules.contextual) |contextual| {
            const value = rules.sheet.declarations[contextual.declaration].value;
            const outcome = try resolver.read(failing.allocator(), &rules.sheet, &rules.corner_radii, rules.sheet.source, contextual, rules.sheet.tokens[value.start..value.end], false, context, .regular);
            try std.testing.expect(outcome == .value);
        }
    }
    try std.testing.expectEqual(allocations, failing.allocations);
}
