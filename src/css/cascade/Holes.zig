//! A contextual value whose `var()`s read registered properties of a typed
//! syntax, compiled once into a form with holes, so that a restyle builds its
//! value from the holes' computed values with no sheet written or parsed. A
//! `var()` of any other property goes in as its tokens. `compile` fits each
//! leaf to probe values and leaves to `Resolver` a value the fit does not hold
//! for.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Resolver = @import("Resolver.zig");
const Customs = @import("Customs.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Color = geometry.Color;
const Token = tokenizer.Token;
const Holes = @This();

/// The custom properties the value reads, each once.
holes: []const Hole,
/// The value with each hole at its first probe, its lists in `arena`.
prototype: Style.Value,
/// How the holes move the leaves of `prototype`, by leaf.
moves: []const Move,
/// The forms of the holes' values that it was compiled for, as `formsOf`
/// gives them.
forms: u16,
arena: std.heap.ArenaAllocator.State,

/// The most holes a value may have.
pub const max_holes = 8;

/// A custom property the value reads with `var()`.
pub const Hole = struct {
    /// Its name, in the sheet's source.
    name: []const u8,
    /// `.universal` for one of no typed syntax, whose tokens `Pins` holds,
    /// which `compile` gives the syntax of `Pins.stand_in`.
    syntax: registered.Syntax,
    /// For each number of its value, the least and the most it may be for
    /// `fill`, the probes past which read other than predicted.
    low: [2]f64 = @splat(-std.math.inf(f64)),
    high: [2]f64 = @splat(std.math.inf(f64)),
};

/// The tokens of the properties of no typed syntax that a value reads, by
/// hole, which one compiled form holds for.
pub const Pins = struct {
    /// What the tokens point into.
    source: []const u8 = "",
    tokens: [max_holes][]const Token = @splat(&.{}),
    /// A hash of the tokens.
    digest: u64 = 0,

    /// The value that stands for a pinned hole among the typed ones, which no
    /// leaf follows.
    pub const stand_in: registered.Typed = .{ .number = 0 };

    /// What `map` gives the holes `found` of no typed syntax in a value of
    /// `property`, or null where it lacks one, or one holds a live value or
    /// needs more of the element.
    pub fn of(found: []const Hole, sheet_source: []const u8, customs: *const Customs, map: Customs.Map, property: Style.Property) ?Pins {
        var pins: Pins = .{ .source = customs.sourceOf(sheet_source) };
        for (found, pins.tokens[0..found.len]) |hole, *tokens| {
            if (hole.syntax != .universal) continue;
            tokens.* = customs.valueOf(map, hole.name) orelse return null;
            if (customs.hasLiveToken(tokens.*) or Rules.needsOf(tokens.*, pins.source, property).count() != 0) return null;
            pins.digest = std.hash.Wyhash.hash(pins.digest, std.mem.asBytes(&Customs.hashTokens(pins.source, tokens.*)));
        }
        return pins;
    }
};

/// How one hole's number moves one leaf.
pub const Move = struct {
    /// The leaf, by its place among every leaf of the value, as `Scan`
    /// meets them.
    leaf: u32,
    kind: Kind,
    hole: u8,
    /// Which number of the hole's value: the length or the percentage of a
    /// `<length-percentage>`.
    part: u8 = 0,
    scale: f64 = 1,
    divisor: f64 = 1,
    /// What the leaf reads with this move's hole at zero and every other
    /// hole at its first probe.
    constant: f64 = 0,

    /// What a leaf moved by this move alone reads with its hole at `hole`.
    fn predict(move: Move, hole: f64) f32 {
        return @floatCast(move.constant + (move.scale * hole / move.divisor));
    }
};

pub const Kind = enum(u8) { number, integer, color };

/// A number, an integer or a color of a value, which a hole may move.
const Leaf = union(Kind) {
    number: f32,
    integer: i32,
    color: Color,
};

pub fn deinit(holes: *Holes, gpa: Allocator) void {
    holes.arena.promote(gpa).deinit();
    holes.* = undefined;
}

/// Whether a value of kind `tag` may be built by `fill`: one that holds no
/// pointer, or the images of layers.
pub fn isFillable(comptime tag: std.meta.Tag(Style.Value)) bool {
    // A switch over every kind of value asks this of each within one
    // function, past the default quota of 1,000.
    @setEvalBranchQuota(10_000);
    return tag == .images or !holdsPointer(@FieldType(Style.Value, @tagName(tag)));
}

/// Whether a value of type `T` holds a pointer, through its optionals,
/// arrays, structs and unions, as std/hash/auto_hash.zig walks a type. One
/// to the calculation of a size or a side counts for none, since few have
/// one: `Style.Value.isCalculated` tells.
fn holdsPointer(comptime T: type) bool {
    if (T == *const style.Calculation or T == *const style.CalculatedSides) return false;
    return switch (@typeInfo(T)) {
        .pointer => true,
        .optional => |info| holdsPointer(info.child),
        .array => |info| holdsPointer(info.child),
        inline .@"struct", .@"union" => |info| {
            inline for (info.field_types) |field| {
                if (holdsPointer(field)) return true;
            }
            return false;
        },
        else => false,
    };
}

/// The holes of the declaration of `contextual`, or null when it reads no
/// registered property of a typed syntax, or needs more of the element than
/// its custom properties.
pub fn find(buffer: *[max_holes]Hole, sheet: *const Sheet, customs: *const Customs, contextual: Rules.Contextual) ?[]Hole {
    var needs = contextual.needs;
    needs.remove(.customs);
    if (needs.count() != 0) return null;
    const declaration = sheet.declarations[contextual.declaration];
    const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
    var len: usize = 0;
    var has_typed = false;
    var i: usize = 0;
    while (i < tokens.len) : (i += 1) {
        if (!isVar(tokens[i], sheet.source)) continue;
        const name = nameOf(tokens, i, sheet.source) orelse return null;
        const syntax: registered.Syntax = if (customs.registrationOf(name)) |registration| registration.syntax else .universal;
        if (syntax != .universal) has_typed = true;
        i = closing(tokens, i);
        const is_known = for (buffer[0..len]) |hole| {
            if (Customs.eqlName(hole.name, name)) break true;
        } else false;
        if (is_known) continue;
        if (len == max_holes) return null;
        buffer[len] = .{ .name = name, .syntax = syntax };
        len += 1;
    }
    if (!has_typed) return null;
    return buffer[0..len];
}

fn isVar(token: Token, source: []const u8) bool {
    return token.tag == .function and std.ascii.eqlIgnoreCase(token.loc.slice(source), "var(");
}

/// The custom property the `var()` at `at` names.
fn nameOf(tokens: []const Token, at: usize, source: []const u8) ?[]const u8 {
    var i = at + 1;
    while (i < tokens.len and tokens[i].tag == .whitespace) i += 1;
    if (i == tokens.len or tokens[i].tag != .ident) return null;
    const name = tokens[i].loc.slice(source);
    if (name.len < 3 or name[0] != '-' or name[1] != '-') return null;
    return name;
}

/// The index of the token that closes the function at `at`.
fn closing(tokens: []const Token, at: usize) usize {
    var depth: usize = 0;
    var i = at;
    while (i < tokens.len) : (i += 1) {
        switch (tokens[i].tag) {
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => {
                depth -= 1;
                if (depth == 0) return i;
            },
            else => {},
        }
    }
    return tokens.len - 1;
}

/// The values a probe of each syntax gives a number of a hole: the first
/// three fit the moves, and the others find how far they hold. Each is a
/// short binary fraction, so that a leaf that follows it is exact.
fn probesOf(syntax: registered.Syntax) []const f64 {
    return switch (syntax) {
        .number => &.{ 0.375, 0.625, 0.8125, -65536.5, -2.25, -0.5, 0, 0.125, 1, 1.5, 65536.5 },
        .integer => &.{ 3, 5, 6, -65536, -2, -1, 0, 1, 2, 65536 },
        .universal, .color, .control_color => unreachable,
        else => &.{ 7.5, 11.25, 13.5, -65536.5, -2.25, -0.5, 0, 0.25, 1, 1.5, 65536.5 },
    };
}

/// The colors a probe gives a color hole, the first its value elsewhere.
const color_probes = [_]Color{ .rgba(0x12345678), .rgba(0x9abcdef0), .rgba(0x0f1e2d3c), .rgba(0x00000000), .rgba(0xffffffff) };

/// How many numbers a value of `syntax` holds.
fn partsOf(syntax: registered.Syntax) u8 {
    return switch (syntax) {
        .length_percentage => 2,
        .color => 0,
        .control_color => unreachable,
        else => 1,
    };
}

/// The forms of `values`, two bits each, as `Holes.forms` keeps them.
/// The form of a `<length-percentage>` decides which of its numbers its
/// text writes, and so what a value that reads it takes (`Customs.Form`).
pub fn formsOf(values: []const registered.Typed) u16 {
    var forms: u16 = 0;
    for (values, 0..) |value, h| forms |= @as(u16, @backingInt(Customs.Form.of(value))) << @intCast(2 * h);
    return forms;
}

fn formAt(forms: u16, h: usize) Customs.Form {
    return @fromBackingInt(@intCast((forms >> @intCast(2 * h)) & 3));
}

/// Whether the form `form` writes the number `part` of a value.
fn isWritten(form: Customs.Form, part: usize) bool {
    return switch (form) {
        .whole, .sum => true,
        .length => part == 0,
        .percentage => part == 1,
    };
}

/// The numbers of a probe of a value of form `form` at `at`, each number
/// the form writes at `at` and the others at zero.
fn probeNumbers(form: Customs.Form, at: f64) [2]f64 {
    return .{ if (isWritten(form, 0)) at else 0, if (isWritten(form, 1)) at else 0 };
}

/// A value of `syntax` with each number at `numbers`, or the color `tint`.
fn typedOf(syntax: registered.Syntax, numbers: [2]f64, tint: Color) registered.Typed {
    const first: f32 = @floatCast(numbers[0]);
    return switch (syntax) {
        .universal => Pins.stand_in,
        .length => .{ .length = first },
        .number => .{ .number = first },
        .integer => .{ .integer = first },
        .percentage => .{ .percentage = first },
        .length_percentage => .{ .length_percentage = .{ .px = first, .percent = @floatCast(numbers[1]) } },
        .color => .{ .color = tint },
        .control_color => unreachable,
        .angle => .{ .angle = first },
        .time => .{ .time = first },
    };
}

/// The numbers of `typed`, as `typedOf` takes them.
fn numbersOf(typed: registered.Typed) [2]f64 {
    return switch (typed) {
        .length, .number, .integer, .percentage, .angle, .time => |number| .{ number, 0 },
        .length_percentage => |mixed| .{ mixed.px, mixed.percent },
        .color => .{ 0, 0 },
        .tinted => unreachable,
    };
}

/// What a probe read: the leaves, in the order `Scan` meets them, and a
/// hash of everything else, the value's shape.
const Read = struct {
    leaves: []const Leaf,
    shape: u64,
};

/// Reads values of the declaration of `contextual` with its holes at given
/// values, as `Resolver` reads one, and keeps what each read in `arena`.
const Prober = struct {
    gpa: Allocator,
    arena: Allocator,
    sheet: *const Sheet,
    contextual: Rules.Contextual,
    holes: []Hole,
    pins: *const Pins,
    text: std.ArrayList(u8) = .empty,

    fn deinit(prober: *Prober) void {
        prober.text.deinit(prober.gpa);
    }

    /// What the value reads to with each hole at `values`, or null when it
    /// is no value of the property. With `keep`, the value is copied into
    /// `keep` too.
    fn read(prober: *Prober, values: []const registered.Typed, keep: ?*Style.Value) Allocator.Error!?Read {
        prober.text.clearRetainingCapacity();
        var out: std.Io.Writer.Allocating = .fromArrayList(prober.gpa, &prober.text);
        defer prober.text = out.toArrayList();
        prober.write(&out.writer, values) catch return error.OutOfMemory;
        const written = out.written();
        const one_class: [:0]const u8 = written[0 .. written.len - 1 :0];
        var parsed = Sheet.parse(prober.gpa, one_class, null) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.ParseCss => null,
        };
        defer parsed.deinit(prober.gpa);
        var compiled = try classes.compile(prober.gpa, &parsed);
        defer compiled.deinit(prober.gpa);
        const value = Resolver.valueOf(&compiled, prober.contextual.property) orelse return null;
        // A radius that is more than one length is no number to fit.
        if (compiled.classes[0].longhands.corner_radii != null) return null;
        if (value.isKeyword()) return null;
        var scan: Scan = .{ .gpa = prober.arena };
        switch (value) {
            inline else => |payload, tag| {
                if (comptime !isFillable(tag)) return null;
                try scan.take(payload);
                if (keep) |slot| {
                    slot.* = @unionInit(Style.Value, @tagName(tag), try copy(.cascade, prober.arena, payload));
                }
            },
        }
        return .{ .leaves = scan.leaves.items, .shape = scan.hasher.final() };
    }

    /// Writes a sheet of one class that declares the value with each hole
    /// at `values`, and a NUL after it, as `Resolver.write` does.
    fn write(prober: *const Prober, writer: *std.Io.Writer, values: []const registered.Typed) std.Io.Writer.Error!void {
        const sheet = prober.sheet;
        const declaration = sheet.declarations[prober.contextual.declaration];
        const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
        try writer.print(".d {{ {s}: ", .{sheet.propertyName(declaration)});
        var i: usize = 0;
        while (i < tokens.len) : (i += 1) {
            const token = tokens[i];
            if (i != 0 and tokens[i - 1].loc.end != token.loc.start) try writer.writeAll("/**/");
            if (isVar(token, sheet.source)) {
                const name = nameOf(tokens, i, sheet.source).?;
                const at = for (prober.holes, 0..) |hole, h| {
                    if (Customs.eqlName(hole.name, name)) break h;
                } else unreachable;
                if (prober.holes[at].syntax == .universal) {
                    try prober.writePinned(writer, prober.pins.tokens[at]);
                } else try values[at].format(writer);
                i = closing(tokens, i);
                // What a `var()` made and the token after it stay two.
                if (i + 1 < tokens.len) try writer.writeAll("/**/");
                continue;
            }
            if (token.tag == .whitespace) {
                try writer.writeByte(' ');
                continue;
            }
            try writer.writeAll(token.loc.slice(sheet.source));
        }
        try writer.writeAll(" }\n\x00");
    }

    fn writePinned(prober: *const Prober, writer: *std.Io.Writer, tokens: []const Token) std.Io.Writer.Error!void {
        for (tokens) |token| {
            try writer.writeAll("/**/");
            try writer.writeAll(if (token.tag == .whitespace) " " else token.loc.slice(prober.pins.source));
        }
    }
};

/// Compiles the contextual value `contextual` of `sheet`, whose holes
/// `find` found, into holes for values of the forms `forms` and for `pins`,
/// or returns null when its leaves follow its holes in a way `fill` does not
/// build.
pub fn compile(gpa: Allocator, sheet: *const Sheet, contextual: Rules.Contextual, found: []const Hole, forms: u16, pins: *const Pins) Allocator.Error!?Holes {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const compiled = try compileIn(&arena_state, gpa, sheet, contextual, found, forms, pins) orelse {
        arena_state.deinit();
        return null;
    };
    var holes = compiled;
    holes.arena = arena_state.state;
    return holes;
}

fn compileIn(arena_state: *std.heap.ArenaAllocator, gpa: Allocator, sheet: *const Sheet, contextual: Rules.Contextual, found: []const Hole, forms: u16, pins: *const Pins) Allocator.Error!?Holes {
    const arena = arena_state.allocator();
    const holes = try arena.dupe(Hole, found);
    var prober: Prober = .{ .gpa = gpa, .arena = arena, .sheet = sheet, .contextual = contextual, .holes = holes, .pins = pins };
    defer prober.deinit();

    // Every hole at its first probe reads the value `fill` copies.
    var base: [max_holes]registered.Typed = undefined;
    for (holes, base[0..holes.len], 0..) |hole, *value, h| value.* = typedOf(hole.syntax, probeNumbers(formAt(forms, h), firstOf(hole.syntax)), color_probes[0]);
    var prototype: Style.Value = undefined;
    const first = try prober.read(base[0..holes.len], &prototype) orelse return null;
    var moves: std.ArrayList(Move) = .empty;
    var values: [max_holes]registered.Typed = undefined;
    for (holes, 0..) |*hole, h| {
        if (hole.syntax == .universal) continue;
        @memcpy(values[0..holes.len], base[0..holes.len]);
        if (hole.syntax == .color) {
            if (!try fitColor(&prober, &moves, values[0..holes.len], h, first)) return null;
            continue;
        }
        for (0..partsOf(hole.syntax)) |part| {
            if (!isWritten(formAt(forms, h), part)) {
                // A number its form does not write stays at zero.
                hole.low[part] = 0;
                hole.high[part] = 0;
                continue;
            }
            if (!try fitNumber(&prober, &moves, values[0..holes.len], h, @intCast(part), first)) return null;
        }
    }
    std.mem.sort(Move, moves.items, {}, isMovedBefore);
    // Every hole moved at once reads as the moves of each, added.
    for (holes, values[0..holes.len], 0..) |hole, *value, h| value.* = typedOf(hole.syntax, probeNumbers(formAt(forms, h), secondOf(hole.syntax)), color_probes[1]);
    const compiled: Holes = .{ .holes = holes, .prototype = prototype, .moves = moves.items, .forms = forms, .arena = undefined };
    const joint = try prober.read(values[0..holes.len], null) orelse return null;
    if (joint.shape != first.shape or !compiled.predicts(first.leaves, values[0..holes.len], joint.leaves)) return null;
    // No leaf follows a pinned hole, so `fill` takes it as its stand-in.
    for (holes) |*hole| {
        if (hole.syntax == .universal) hole.syntax = Pins.stand_in.syntaxOf();
    }
    return compiled;
}

fn firstOf(syntax: registered.Syntax) f64 {
    return if (syntax == .color or syntax == .universal) 0 else probesOf(syntax)[0];
}

fn secondOf(syntax: registered.Syntax) f64 {
    return if (syntax == .color or syntax == .universal) 0 else probesOf(syntax)[1];
}

fn isMovedBefore(_: void, a: Move, b: Move) bool {
    return a.leaf < b.leaf;
}

/// Finds how the color hole `h` moves the leaves read first, `first`:
/// each color leaf that changes with it takes its color, and nothing else
/// changes. Returns false when a leaf follows it in another way.
fn fitColor(prober: *Prober, moves: *std.ArrayList(Move), values: []registered.Typed, h: usize, first: Read) Allocator.Error!bool {
    const start = moves.items.len;
    for (color_probes[1..], 1..) |tint, p| {
        values[h] = .{ .color = tint };
        const read = try prober.read(values, null) orelse return false;
        if (read.shape != first.shape or read.leaves.len != first.leaves.len) return false;
        var cursor = start;
        for (read.leaves, first.leaves, 0..) |leaf, was, l| {
            const is_moved = cursor < moves.items.len and moves.items[cursor].leaf == l;
            if (is_moved) cursor += 1;
            if (p == 1 and !std.meta.eql(leaf, was)) {
                // The second probe finds the leaves that take the hole's
                // color, which took the first probe's before.
                if (leaf != .color or !std.meta.eql(was.color, color_probes[0]) or !std.meta.eql(leaf.color, tint)) return false;
                try moves.append(prober.arena, .{ .leaf = @intCast(l), .kind = .color, .hole = @intCast(h) });
                continue;
            }
            const expected: Leaf = if (is_moved) .{ .color = tint } else was;
            if (!std.meta.eql(leaf, expected)) return false;
        }
    }
    values[h] = .{ .color = color_probes[0] };
    return true;
}

/// Finds how the number `part` of hole `h` moves the leaves read first,
/// `first`, and how far its moves hold, which `Hole.low` and `Hole.high`
/// keep. Returns false when a leaf follows it in no way `fill` builds.
fn fitNumber(prober: *Prober, moves: *std.ArrayList(Move), values: []registered.Typed, h: usize, part: u8, first: Read) Allocator.Error!bool {
    const hole = &prober.holes[h];
    const probes = probesOf(hole.syntax);
    const base = numbersOf(values[h]);
    const reads = try prober.arena.alloc(?Read, probes.len);
    reads[0] = first;
    for (probes[1..], reads[1..]) |probe, *slot| {
        var numbers = base;
        numbers[part] = probe;
        values[h] = typedOf(hole.syntax, numbers, color_probes[0]);
        slot.* = try prober.read(values, null);
        if (slot.*) |read| if (read.shape != first.shape or read.leaves.len != first.leaves.len) {
            slot.* = null;
        };
    }
    values[h] = typedOf(hole.syntax, base, color_probes[0]);
    // The first three probes fit the moves.
    const second = reads[1] orelse return false;
    const third = reads[2] orelse return false;
    const start = moves.items.len;
    for (first.leaves, second.leaves, third.leaves, 0..) |was, next, last, l| {
        switch (was) {
            .color => if (!std.meta.eql(was, next) or !std.meta.eql(was, last)) return false,
            .integer => |integer| {
                if (integer == next.integer and integer == last.integer) continue;
                if (hole.syntax != .integer or integer != @as(i32, @intFromFloat(probes[0])) or next.integer != @as(i32, @intFromFloat(probes[1]))) return false;
                try moves.append(prober.arena, .{ .leaf = @intCast(l), .kind = .integer, .hole = @intCast(h), .part = part });
            },
            .number => |number| {
                if (number == next.number and number == last.number) continue;
                const move = fitLeaf(@intCast(l), @intCast(h), part, probes[0], probes[1], number, next.number) orelse return false;
                if (move.predict(probes[2]) != last.number) return false;
                try moves.append(prober.arena, move);
            },
        }
    }
    // How far the moves hold: the probes around the first three that read
    // as predicted, and no farther than the first that did not.
    const fitted = moves.items[start..];
    var low: f64 = @min(probes[0], probes[1], probes[2]);
    var high: f64 = @max(probes[0], probes[1], probes[2]);
    var lowest_failed: f64 = -std.math.inf(f64);
    var highest_failed: f64 = std.math.inf(f64);
    for (probes[3..], reads[3..]) |probe, maybe| {
        const holds = if (maybe) |read| holdsAt(fitted, first.leaves, read.leaves, probe) else false;
        if (holds) continue;
        if (probe < low) lowest_failed = @max(lowest_failed, probe);
        if (probe > high) highest_failed = @min(highest_failed, probe);
    }
    for (probes[3..], reads[3..]) |probe, maybe| {
        const holds = if (maybe) |read| holdsAt(fitted, first.leaves, read.leaves, probe) else false;
        if (!holds) continue;
        if (probe > lowest_failed and probe < low) low = probe;
        if (probe < highest_failed and probe > high) high = probe;
    }
    hole.low[part] = low;
    hole.high[part] = high;
    return true;
}

/// Whether the leaves `read`, of a probe of `probe` for one hole's number,
/// are those the moves `fitted` of that number predict over `first`.
fn holdsAt(fitted: []const Move, first: []const Leaf, read: []const Leaf, probe: f64) bool {
    for (first, read, 0..) |was, leaf, l| {
        const move = for (fitted) |one| {
            if (one.leaf == l) break one;
        } else {
            if (!std.meta.eql(was, leaf)) return false;
            continue;
        };
        switch (move.kind) {
            .number => if (move.predict(probe) != leaf.number) return false,
            .integer => if (@as(f64, @floatFromInt(leaf.integer)) != probe) return false,
            .color => unreachable,
        }
    }
    return true;
}

/// The move of a number leaf that reads `at_first` with its hole at
/// `first` and `at_second` at `second`, as `scale * hole / divisor` over a
/// constant, with a divisor of 1, or of 100 where the hole is a percentage
/// the value reads as a share. Each is snapped to the short binary fraction
/// the probes make it, so that a leaf that copies its hole is exact.
fn fitLeaf(leaf: u32, hole: u8, part: u8, first: f64, second: f64, at_first: f32, at_second: f32) ?Move {
    const slope = (@as(f64, at_second) - at_first) / (second - first);
    for ([_]f64{ 1, 100 }) |divisor| {
        const scale = snap(slope * divisor);
        var move: Move = .{ .leaf = leaf, .kind = .number, .hole = hole, .part = part, .scale = scale, .divisor = divisor };
        move.constant = snap(@as(f64, at_first) - (scale * first / divisor));
        if (move.predict(first) == at_first and move.predict(second) == at_second) return move;
    }
    return null;
}

/// `value` to the nearest 1/4096, when it lies that near, as every scale
/// and constant a value of a sheet writes with short numbers does.
fn snap(value: f64) f64 {
    const scaled = @round(value * 4096) / 4096;
    return if (@abs(scaled - value) < 1e-6 * @max(1, @abs(value))) scaled else value;
}

/// Whether `read` is what `fill` predicts with the holes at `values`, over
/// the leaves read first, `first`.
fn predicts(compiled: *const Holes, first: []const Leaf, values: []const registered.Typed, read: []const Leaf) bool {
    if (first.len != read.len) return false;
    var cursor: usize = 0;
    for (first, read, 0..) |was, leaf, l| {
        const expected = compiled.leafAt(@intCast(l), was, values, &cursor);
        if (!std.meta.eql(expected, leaf)) return false;
    }
    return true;
}

/// The leaf that the move at `cursor` moves, or a number past every leaf.
fn leafFrom(compiled: *const Holes, cursor: usize) u32 {
    return if (cursor < compiled.moves.len) compiled.moves[cursor].leaf else no_leaf;
}

const no_leaf = std.math.maxInt(u32);

/// The leaf at `l`, read first as `was`, with the holes at `values`, and
/// the moves from `cursor.*` on, which it moves past those of the leaf.
fn leafAt(compiled: *const Holes, l: u32, was: Leaf, values: []const registered.Typed, cursor: *usize) Leaf {
    const moves = compiled.moves;
    if (cursor.* == moves.len or moves[cursor.*].leaf != l) return was;
    const first = moves[cursor.*];
    cursor.* += 1;
    switch (first.kind) {
        .color => return .{ .color = values[first.hole].color },
        .integer => return .{ .integer = @intFromFloat(values[first.hole].integer) },
        .number => {
            // Each move was fitted with the other holes at their first
            // probes, so each one after the first adds how far its hole
            // lies from its first probe.
            var sum = first.constant + (first.scale * numbersOf(values[first.hole])[first.part] / first.divisor);
            while (cursor.* < moves.len and moves[cursor.*].leaf == l) : (cursor.* += 1) {
                const move = moves[cursor.*];
                const from = firstOf(compiled.holes[move.hole].syntax);
                sum += move.scale * (numbersOf(values[move.hole])[move.part] - from) / move.divisor;
            }
            return .{ .number = @floatCast(sum) };
        },
    }
}

/// Whether `values`, the holes' computed values, lie where the moves hold.
pub fn isInside(compiled: *const Holes, values: []const registered.Typed) bool {
    if (formsOf(values) != compiled.forms) return false;
    for (compiled.holes, values) |*hole, value| {
        if (value.syntaxOf() != hole.syntax) return false;
        const numbers: @Vector(2, f64) = numbersOf(value);
        const low: @Vector(2, f64) = hole.low;
        const high: @Vector(2, f64) = hole.high;
        // A NaN lies in no range, and the range of a fitted number is finite.
        if (!@reduce(.And, (numbers >= low) & (numbers <= high))) return false;
    }
    return true;
}

/// The value with its holes at `values`, the computed values of the
/// registered properties `holes` names in order and `Pins.stand_in` for any
/// other, its lists copied into `arena`, or null when a hole lies past where
/// the moves hold.
pub fn fill(compiled: *const Holes, arena: Allocator, values: []const registered.Typed) Allocator.Error!?Style.Value {
    if (!compiled.isInside(values)) return null;
    var filler: Fill(.cascade) = .{ .arena = arena, .compiled = compiled, .values = values, .next = compiled.leafFrom(0) };
    return switch (compiled.prototype) {
        .images => |images| .{ .images = try filler.copy(images) },
        else => try filler.copyPlain(&compiled.prototype),
    };
}

/// A copy of `value` with every list it points into copied into
/// `allocator`. Each `caller` has functions of its own, since LLVM takes
/// into its caller one that a single place calls.
pub fn copy(comptime caller: Caller, allocator: Allocator, value: anytype) Allocator.Error!@TypeOf(value) {
    var filler: Fill(caller) = .{ .arena = allocator };
    return filler.copy(value);
}

/// What copies a value.
pub const Caller = enum {
    /// The cascade, which fills the holes of a value.
    cascade,
    /// `MovingLayers`, for each frame of a motion.
    moving,
    /// `zoom`, which few sheets set.
    zoom,
    /// The shape of a float that moves, for each frame of its motion.
    float_shape,
    /// The copy of what a pointer names: an image made of others or the size
    /// that a math function gives, which few layers have.
    pointed,

    /// Whether it fills holes, and so counts the leaves it passes.
    fn isFilling(caller: Caller) bool {
        return switch (caller) {
            .cascade, .pointed => true,
            .moving, .zoom, .float_shape => false,
        };
    }
};

/// Whether a value of type `T` may point to more of itself. One that does not
/// is its own copy.
fn hasPointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => true,
        .optional => |info| hasPointer(info.child),
        .array => |info| hasPointer(info.child),
        inline .@"struct", .@"union" => |info| inline for (info.field_types) |Field| {
            if (hasPointer(Field)) break true;
        } else false,
        else => false,
    };
}

/// Reads the leaves of a value, and hashes the rest of it, its shape.
const Scan = struct {
    gpa: Allocator,
    leaves: std.ArrayList(Leaf) = .empty,
    hasher: std.hash.Wyhash = .init(0),

    fn take(scan: *Scan, value: anytype) Allocator.Error!void {
        const T = @TypeOf(value);
        if (T == Color) return scan.leaves.append(scan.gpa, .{ .color = value });
        if (T == f32) return scan.leaves.append(scan.gpa, .{ .number = value });
        if (T == i32) return scan.leaves.append(scan.gpa, .{ .integer = value });
        switch (@typeInfo(T)) {
            .void => {},
            .bool, .int, .@"enum" => std.hash.autoHash(&scan.hasher, value),
            .float => std.hash.autoHash(&scan.hasher, @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value))),
            .optional => {
                std.hash.autoHash(&scan.hasher, value != null);
                if (value) |inner| try scan.take(inner);
            },
            .array => for (value) |element| try scan.take(element),
            .pointer => |info| switch (info.size) {
                .slice => {
                    std.hash.autoHash(&scan.hasher, value.len);
                    if (info.child == u8) {
                        scan.hasher.update(value);
                    } else for (value) |element| try scan.take(element);
                },
                .one => try scan.take(value.*),
                else => @compileError("no leaves of " ++ @typeName(T)),
            },
            .@"struct" => |info| {
                if (info.backing_integer) |Int| return std.hash.autoHash(&scan.hasher, @as(Int, @bitCast(value)));
                inline for (info.field_names) |name| try scan.take(@field(value, name));
            },
            .@"union" => |info| {
                if (info.tag_type == null) @compileError("no leaves of " ++ @typeName(T));
                std.hash.autoHash(&scan.hasher, std.meta.activeTag(value));
                switch (value) {
                    inline else => |payload| try scan.take(payload),
                }
            },
            else => @compileError("no leaves of " ++ @typeName(T)),
        }
    }
};

/// Writes a copy of a value, its lists in `arena`, with each leaf that a
/// move of `compiled` names set from `values`.
fn Fill(comptime caller: Caller) type {
    return struct {
        /// Keeps the type of one caller from being that of another.
        const owner = caller;

        arena: Allocator,
        compiled: ?*const Holes = null,
        values: []const registered.Typed = &.{},
        leaf: u32 = 0,
        cursor: usize = 0,
        /// The next leaf that a move names, which `leafFrom` gives.
        next: u32 = no_leaf,

        /// `copy` of what few layers point to. Out of line, as `copyPlain` is,
        /// and with functions of its own, since LLVM takes the copy of an
        /// image into its caller only while one place calls it.
        noinline fn copyPointed(filler: *@This(), value: anytype) Allocator.Error!@TypeOf(value) {
            var inner: Fill(.pointed) = .{ .arena = filler.arena, .compiled = filler.compiled, .values = filler.values, .leaf = filler.leaf, .cursor = filler.cursor, .next = filler.next };
            const out = try filler.arena.create(@typeInfo(@TypeOf(value)).pointer.child);
            out.* = try inner.copy(value.*);
            filler.leaf = inner.leaf;
            filler.cursor = inner.cursor;
            filler.next = inner.next;
            return out;
        }

        /// `copy` of a value that is no list of images. Out of line, so that
        /// a gradient, whose every frame fills its images, pays for no other
        /// kind.
        noinline fn copyPlain(filler: *@This(), value: *const Style.Value) Allocator.Error!Style.Value {
            switch (value.*) {
                inline else => |payload, tag| {
                    if (comptime tag == .images or !isFillable(tag)) unreachable;
                    return @unionInit(Style.Value, @tagName(tag), try filler.copy(payload));
                },
            }
        }

        fn copy(filler: *@This(), value: anytype) Allocator.Error!@TypeOf(value) {
            const T = @TypeOf(value);
            if (comptime !caller.isFilling() and !hasPointer(T)) return value;
            if (T == *const style.paint.ComposedImage or T == *const style.Calculation) return filler.copyPointed(value);
            // It holds no leaf.
            if (T == style.paint.LayerSize and value.isAuto()) return value;
            if (T == Color or T == f32 or T == i32) {
                const l = filler.leaf;
                filler.leaf += 1;
                // Most leaves have no move.
                if (filler.next != l) return value;
                const was: Leaf = if (T == Color) .{ .color = value } else if (T == f32) .{ .number = value } else .{ .integer = value };
                const compiled = filler.compiled.?;
                const leaf = compiled.leafAt(l, was, filler.values, &filler.cursor);
                filler.next = compiled.leafFrom(filler.cursor);
                return if (T == Color) leaf.color else if (T == f32) leaf.number else leaf.integer;
            }
            switch (@typeInfo(T)) {
                .void, .bool, .int, .@"enum", .float => return value,
                .optional => return if (value) |inner| try filler.copy(inner) else null,
                .array => {
                    var out: T = undefined;
                    for (value, &out) |element, *slot| slot.* = try filler.copy(element);
                    return out;
                },
                .pointer => |info| switch (info.size) {
                    .slice => {
                        const out = try filler.arena.alloc(info.child, value.len);
                        for (value, out) |element, *slot| slot.* = try filler.copy(element);
                        return out;
                    },
                    .one => {
                        const out = try filler.arena.create(info.child);
                        out.* = try filler.copy(value.*);
                        return out;
                    },
                    else => @compileError("no copy of " ++ @typeName(T)),
                },
                .@"struct" => |info| {
                    if (info.backing_integer != null) return value;
                    var out: T = value;
                    inline for (info.field_names) |name| @field(out, name) = try filler.copy(@field(value, name));
                    return out;
                },
                .@"union" => switch (value) {
                    inline else => |payload, tag| return @unionInit(T, @tagName(tag), try filler.copy(payload)),
                },
                else => @compileError("no copy of " ++ @typeName(T)),
            }
        }
    };
}
