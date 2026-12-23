//! The Unicode Bidirectional Algorithm (UAX #9): the embedding level of each
//! character of a paragraph, and the order a line of it reads in. `resolve`
//! runs rules P2 to I2, `lineLevels` L1, `reorder` L2 and `mirror` L4, which a
//! text stack applies as it shapes an odd run. L3 is left out, as the annex
//! allows. The annex's `BidiTest.txt` and `BidiCharacterTest.txt` pass in full.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const uucode = @import("uucode");
const utf8 = @import("../edit/utf8.zig");

/// The version of Unicode whose rules and data these are. uucode does not
/// say which version its tables hold, so the number is written here, and
/// the tests of the annex's files fail when the tables are of another.
pub const unicode_version: std.SemanticVersion = .{ .major = 18, .minor = 0, .patch = 0 };

/// The Bidi_Class of a code point.
pub const Class: type = uucode.types.BidiClass;

/// An embedding level. An even level reads left to right and an odd one
/// right to left.
pub const Level = u8;

/// The deepest level an embedding or an isolate reaches, by BD2.
pub const max_depth: Level = 125;

/// Which way a run of text reads.
pub const Direction = enum(u1) {
    left_to_right,
    right_to_left,

    /// The direction of text at `level`.
    pub fn ofLevel(level: Level) Direction {
        return if (level & 1 == 0) .left_to_right else .right_to_left;
    }
};

/// What CSS's `unicode-bidi` asks of a box (css-writing-modes-4 §2.2).
pub const UnicodeBidi = enum(u3) {
    normal,
    embed,
    isolate,
    bidi_override,
    isolate_override,
    plaintext,
};

/// The two properties of css-writing-modes-4 that steer the algorithm, as
/// a box declares them: `direction`, which CSS inherits, and
/// `unicode-bidi`, which it does not.
pub const Properties = bitpack struct(u8) {
    direction: Direction = .left_to_right,
    unicode_bidi: UnicodeBidi = .normal,
    _: u4 = 0,

    /// How the paragraph of a block container with these properties takes
    /// its level: by rules P2 and P3 for `plaintext`, and from `direction`
    /// otherwise (§2.4.1).
    pub fn base(properties: Properties) Base {
        if (properties.unicode_bidi == .plaintext) return .auto;
        return switch (properties.direction) {
            .left_to_right => .left_to_right,
            .right_to_left => .right_to_left,
        };
    }

    /// Whether a block container with these properties overrides the
    /// direction of every character of its inline content, as
    /// `bidi-override` and `isolate-override` do (§2.2).
    pub fn isOverride(properties: Properties) bool {
        return properties.unicode_bidi == .bidi_override or properties.unicode_bidi == .isolate_override;
    }

    /// The controls an inline box with these properties puts before its
    /// content, as the table of §2.4.2 has them: at most two, outermost
    /// first.
    pub fn inlineStart(properties: Properties) []const Class {
        const rtl = properties.direction == .right_to_left;
        return switch (properties.unicode_bidi) {
            .normal => &.{},
            .embed => if (rtl) &.{.right_to_left_embedding} else &.{.left_to_right_embedding},
            .isolate => if (rtl) &.{.right_to_left_isolate} else &.{.left_to_right_isolate},
            .bidi_override => if (rtl) &.{.right_to_left_override} else &.{.left_to_right_override},
            .plaintext => &.{.first_strong_isolate},
            .isolate_override => if (rtl) &.{ .right_to_left_isolate, .right_to_left_override } else &.{ .left_to_right_isolate, .left_to_right_override },
        };
    }

    /// The controls an inline box with these properties puts after its
    /// content, innermost first.
    pub fn inlineEnd(properties: Properties) []const Class {
        return switch (properties.unicode_bidi) {
            .normal => &.{},
            .embed, .bidi_override => &.{.pop_directional_format},
            .isolate, .plaintext => &.{.pop_directional_isolate},
            .isolate_override => &.{ .pop_directional_format, .pop_directional_isolate },
        };
    }

    /// The controls a block container with these properties puts around
    /// all of its inline content, with `start` and `end` as the offsets of
    /// its first byte and one past its last, in `out`: an override, or
    /// nothing.
    pub fn blockControls(properties: Properties, start: u32, end: u32, out: *[2]Control) []const Control {
        if (!properties.isOverride()) return out[0..0];
        out.* = .{
            .{ .offset = start, .class = if (properties.direction == .right_to_left) .right_to_left_override else .left_to_right_override },
            .{ .offset = end, .class = .pop_directional_format },
        };
        return out;
    }
};

/// How a paragraph's level is chosen.
pub const Base = enum(u2) {
    left_to_right,
    right_to_left,
    /// By rules P2 and P3: from the first strong character, and left to
    /// right when there is none.
    auto,
};

/// A bidi control that a style places in a paragraph with no character in
/// the text, before byte `offset`, as css-writing-modes-4 §2.4.2 maps
/// `unicode-bidi` to the controls of the annex. Controls at one offset come
/// in the order they take effect.
pub const Control = struct {
    offset: u32,
    class: Class,
};

/// The Bidi_Mirroring_Glyph of `code_point`, which rule L4 draws in its
/// place where its level is odd, or null when it has none.
pub fn mirror(code_point: u21) ?u21 {
    return uucode.get(.bidi_mirroring, code_point);
}

/// The Bidi_Class of `code_point`.
pub fn classOf(code_point: u21) Class {
    return uucode.get(.bidi_class, code_point);
}

/// The lists the rules work in, one entry for each code point of the
/// paragraph and each control, which keep their capacity between calls.
pub const Scratch = struct {
    /// The class each unit had before the rules, and its class as they
    /// resolve it.
    original: std.ArrayList(Class) = .empty,
    types: std.ArrayList(Class) = .empty,
    levels: std.ArrayList(Level) = .empty,
    /// The pair that a paired bracket belongs to, by its closing bracket,
    /// with `open` set for an opening one. A unit that is no bracket has 0.
    brackets: std.ArrayList(Bracket) = .empty,
    /// The byte where each unit starts, and whether it is a control with no
    /// bytes.
    offsets: std.ArrayList(u32) = .empty,
    /// For each isolate initiator, its matching PDI, and for each PDI that
    /// matches, its initiator, by BD9. `none` otherwise.
    matches: std.ArrayList(u32) = .empty,
    /// The level run of each unit that X9 keeps.
    run_of: std.ArrayList(u32) = .empty,
    runs: std.ArrayList(Run) = .empty,
    /// The units of the isolating run sequence the rules are on.
    sequence: std.ArrayList(u32) = .empty,
    pairs: std.ArrayList([2]u32) = .empty,
    order: std.ArrayList(u32) = .empty,

    pub const empty: Scratch = .{};

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.original.deinit(gpa);
        scratch.types.deinit(gpa);
        scratch.levels.deinit(gpa);
        scratch.brackets.deinit(gpa);
        scratch.offsets.deinit(gpa);
        scratch.matches.deinit(gpa);
        scratch.run_of.deinit(gpa);
        scratch.runs.deinit(gpa);
        scratch.sequence.deinit(gpa);
        scratch.pairs.deinit(gpa);
        scratch.order.deinit(gpa);
        scratch.* = undefined;
    }

    /// Whether rule X9 removed unit `i`: an embedding, an override, a PDF
    /// or a boundary neutral, which take no part in the later rules and
    /// have no level of their own.
    pub fn isRemoved(scratch: *const Scratch, i: usize) bool {
        return isRemovedClass(scratch.original.items[i]);
    }
};

const none = std.math.maxInt(u32);

/// A paired bracket: the code point of the closing bracket of its pair,
/// canonically, and whether it opens.
const Bracket = bitpack struct(u32) {
    pair: u21 = 0,
    open: bool = false,
    _: u10 = 0,

    const no: Bracket = .{};

    fn of(code_point: u21) Bracket {
        return switch (uucode.get(.bidi_paired_bracket, code_point)) {
            .none => .no,
            .open => |closing| .{ .pair = canonical(closing), .open = true },
            .close => .{ .pair = canonical(code_point) },
        };
    }

    /// BD16 matches brackets by canonical equivalence, which joins the two
    /// angle brackets of U+2329 and U+232A to those of U+3008 and U+3009.
    fn canonical(closing: u21) u21 {
        return if (closing == 0x232A) 0x3009 else closing;
    }
};

const Run = struct {
    /// The first unit and one past the last, with removed units inside.
    first: u32,
    end: u32,
    /// The last unit X9 keeps.
    last: u32,
};

/// Gives each byte of `bytes`, one paragraph of UTF-8 with no paragraph
/// separator before its end, its embedding level in `levels`, and returns the
/// paragraph's level. `controls`, in offset order, are the controls a style
/// places between the bytes. Leaves `levels` empty when every level is 0, so
/// such text costs one pass. A byte of a unit X9 removes takes the level of
/// the unit before it, as §5.2 suggests, or of the unit after it where it
/// opens an embedding, whose text it then stands beside. Bytes that are not
/// UTF-8 read as one replacement character each. Asserts that `bytes.len` fits
/// a `u32`.
pub fn resolve(
    gpa: Allocator,
    scratch: *Scratch,
    bytes: []const u8,
    base: Base,
    controls: []const Control,
    levels: *std.ArrayList(Level),
) Allocator.Error!Level {
    assert(bytes.len < std.math.maxInt(u32));
    levels.clearRetainingCapacity();
    if (base != .right_to_left and controls.len == 0 and !hasRightToLeft(bytes)) return 0;
    try loadUnits(gpa, scratch, bytes, controls);
    const paragraph = try resolveUnits(gpa, scratch, base);

    try levels.resize(gpa, bytes.len);
    const units = scratch.original.items.len;
    var level = paragraph;
    // Where the units that wait for the level of the one after them start.
    var held: ?u32 = null;
    for (0..units) |i| {
        const start = held orelse scratch.offsets.items[i];
        if (!scratch.isRemoved(i)) {
            level = scratch.levels.items[i];
            held = null;
        } else if (held != null or opensEmbedding(scratch.original.items[i])) {
            held = start;
            continue;
        }
        const end = if (i + 1 < units) scratch.offsets.items[i + 1] else @as(u32, @intCast(bytes.len));
        @memset(levels.items[start..end], level);
    }
    if (held) |start| @memset(levels.items[start..], level);
    return paragraph;
}

/// Where a style placed an isolate control before the byte at `offset`, which
/// takes a place of its own in the order of L2 at `level`, though no byte does.
pub const Isolate = struct {
    offset: u32,
    level: Level,
};

/// Appends to `out` the isolate controls among the units of the last
/// `resolve` that no byte holds, each `start` bytes further on.
pub fn appendIsolates(gpa: Allocator, scratch: *const Scratch, start: u32, len: u32, out: *std.ArrayList(Isolate)) Allocator.Error!void {
    const offsets = scratch.offsets.items;
    for (scratch.original.items, scratch.levels.items, offsets, 0..) |class, level, offset, i| {
        if (!isIsolateControl(class)) continue;
        const end = if (i + 1 < offsets.len) offsets[i + 1] else len;
        if (end == offset) try out.append(gpa, .{ .offset = start + offset, .level = level });
    }
}

/// Fills the scratch with a unit for each code point of `bytes` and each
/// of `controls`, in order.
fn loadUnits(gpa: Allocator, scratch: *Scratch, bytes: []const u8, controls: []const Control) Allocator.Error!void {
    scratch.original.clearRetainingCapacity();
    scratch.brackets.clearRetainingCapacity();
    scratch.offsets.clearRetainingCapacity();
    var next_control: usize = 0;
    var at: u32 = 0;
    while (true) {
        while (next_control < controls.len and controls[next_control].offset <= at) : (next_control += 1) {
            try appendUnit(gpa, scratch, controls[next_control].class, .no, at);
        }
        if (at >= bytes.len) break;
        const code_point = utf8.decodeFirst(bytes[at..]);
        const class = classOf(code_point.value);
        const bracket: Bracket = if (class == .other_neutrals) .of(code_point.value) else .no;
        try appendUnit(gpa, scratch, class, bracket, at);
        at += code_point.len;
    }
}

fn appendUnit(gpa: Allocator, scratch: *Scratch, class: Class, bracket: Bracket, offset: u32) Allocator.Error!void {
    try scratch.original.append(gpa, class);
    try scratch.brackets.append(gpa, bracket);
    try scratch.offsets.append(gpa, offset);
}

/// Whether `bytes` holds a character that could make a level other than 0
/// in a paragraph that is left to right: one that reads right to left, an
/// Arabic number, or a control of the annex. No byte under 0x80 is one.
fn hasRightToLeft(bytes: []const u8) bool {
    var at: usize = 0;
    // The ASCII before the first byte at or over 0x80 is passed over a vector at
    // a time.
    if (std.simd.suggestVectorLength(u8)) |size| {
        const Chunk = @Vector(size, u8);
        const high: Chunk = @splat(0x80);
        // Four vectors to a test, since a text is mostly ASCII.
        while (at + 4 * size <= bytes.len) : (at += 4 * size) {
            var any: Chunk = bytes[at..][0..size].*;
            inline for (1..4) |k| any |= bytes[at + k * size ..][0..size].*;
            if (@reduce(.Or, any >= high)) break;
        }
        while (at + size <= bytes.len) : (at += size) {
            const chunk: Chunk = bytes[at..][0..size].*;
            if (@reduce(.Or, chunk >= high)) break;
        }
    }
    while (at < bytes.len) {
        if (bytes[at] < 0x80) {
            at += 1;
            continue;
        }
        const code_point = utf8.decodeFirst(bytes[at..]);
        at += code_point.len;
        switch (classOf(code_point.value)) {
            .right_to_left,
            .right_to_left_arabic,
            .arabic_number,
            .left_to_right_embedding,
            .right_to_left_embedding,
            .left_to_right_override,
            .right_to_left_override,
            .left_to_right_isolate,
            .right_to_left_isolate,
            .first_strong_isolate,
            => return true,
            else => {},
        }
    }
    return false;
}

/// Runs the rules from P2 to I2 over a paragraph of `classes`, with no
/// paired brackets, and returns the paragraph's level. The levels are in
/// `scratch.levels` after, one for each class, and `Scratch.isRemoved`
/// tells which have none. `BidiTest.txt` drives it.
pub fn resolveClasses(gpa: Allocator, scratch: *Scratch, classes: []const Class, base: Base) Allocator.Error!Level {
    scratch.original.clearRetainingCapacity();
    try scratch.original.appendSlice(gpa, classes);
    try scratch.brackets.resize(gpa, classes.len);
    @memset(scratch.brackets.items, .no);
    return resolveUnits(gpa, scratch, base);
}

/// Runs the rules from P2 to I2 over the units in `scratch.original` and
/// `scratch.brackets`.
fn resolveUnits(gpa: Allocator, scratch: *Scratch, base: Base) Allocator.Error!Level {
    const n = scratch.original.items.len;
    try scratch.types.resize(gpa, n);
    try scratch.levels.resize(gpa, n);
    try scratch.matches.resize(gpa, n);
    try scratch.run_of.resize(gpa, n);
    @memcpy(scratch.types.items, scratch.original.items);
    matchIsolates(scratch);
    const paragraph: Level = switch (base) {
        .left_to_right => 0,
        .right_to_left => 1,
        // P2 and P3.
        .auto => if (firstStrong(scratch, 0, n) == .right_to_left) 1 else 0,
    };
    explicitLevels(scratch, paragraph);
    try levelRuns(gpa, scratch);
    try sequences(gpa, scratch, paragraph);
    implicitLevels(scratch);
    return paragraph;
}

/// BD9: pairs each isolate initiator with the PDI that matches it.
fn matchIsolates(scratch: *Scratch) void {
    const original = scratch.original.items;
    const matches = scratch.matches.items;
    @memset(matches, none);
    // The open initiators are chained through `matches` itself, each to the
    // one opened before it, so the stack needs no room of its own.
    var top: u32 = none;
    for (original, 0..) |class, i| {
        if (isIsolateInitiator(class)) {
            matches[i] = top;
            top = @intCast(i);
        } else if (class == .pop_directional_isolate and top != none) {
            const initiator = top;
            top = matches[initiator];
            matches[initiator] = @intCast(i);
            matches[i] = initiator;
        } else if (class == .paragraph_separator) {
            break;
        }
    }
    // Initiators still open have no match.
    while (top != none) {
        const below = matches[top];
        matches[top] = none;
        top = below;
    }
}

/// P2: the direction of the first strong character from unit `start` up to
/// `end`, passing over the units between an isolate initiator and its
/// matching PDI, or null when there is none.
fn firstStrong(scratch: *const Scratch, start: usize, end: usize) ?Direction {
    const original = scratch.original.items;
    var i = start;
    while (i < end) : (i += 1) {
        switch (original[i]) {
            .left_to_right => return .left_to_right,
            .right_to_left, .right_to_left_arabic => return .right_to_left,
            .left_to_right_isolate, .right_to_left_isolate, .first_strong_isolate => {
                const match = scratch.matches.items[i];
                if (match == none) return null;
                i = match;
            },
            .paragraph_separator => return null,
            else => {},
        }
    }
    return null;
}

/// One entry of the directional status stack of X1.
const Status = struct {
    level: Level,
    override: ?Direction,
    is_isolate: bool,
};

/// X1 to X8: the explicit level of each unit, with the classes that an
/// override sets.
fn explicitLevels(scratch: *Scratch, paragraph: Level) void {
    const original = scratch.original.items;
    const types = scratch.types.items;
    const levels = scratch.levels.items;
    var stack: [max_depth + 2]Status = undefined;
    var depth: usize = 1;
    stack[0] = .{ .level = paragraph, .override = null, .is_isolate = false };
    var overflow_isolates: u32 = 0;
    var overflow_embeddings: u32 = 0;
    var valid_isolates: u32 = 0;
    for (original, 0..) |class, i| {
        const top = stack[depth - 1];
        switch (class) {
            // X2 to X5.
            .right_to_left_embedding, .left_to_right_embedding, .right_to_left_override, .left_to_right_override => {
                levels[i] = top.level;
                const is_rtl = class == .right_to_left_embedding or class == .right_to_left_override;
                const level = nextLevel(top.level, is_rtl);
                if (level <= max_depth and overflow_isolates == 0 and overflow_embeddings == 0) {
                    stack[depth] = .{
                        .level = level,
                        .override = switch (class) {
                            .right_to_left_override => .right_to_left,
                            .left_to_right_override => .left_to_right,
                            else => null,
                        },
                        .is_isolate = false,
                    };
                    depth += 1;
                } else if (overflow_isolates == 0) {
                    overflow_embeddings += 1;
                }
            },
            // X5a to X5c.
            .right_to_left_isolate, .left_to_right_isolate, .first_strong_isolate => {
                levels[i] = top.level;
                if (top.override) |way| types[i] = strongOf(way);
                const is_rtl = switch (class) {
                    .right_to_left_isolate => true,
                    .left_to_right_isolate => false,
                    else => is_rtl: {
                        const match = scratch.matches.items[i];
                        const end = if (match == none) original.len else match;
                        break :is_rtl firstStrong(scratch, i + 1, end) == .right_to_left;
                    },
                };
                const level = nextLevel(top.level, is_rtl);
                if (level <= max_depth and overflow_isolates == 0 and overflow_embeddings == 0) {
                    valid_isolates += 1;
                    stack[depth] = .{ .level = level, .override = null, .is_isolate = true };
                    depth += 1;
                } else {
                    overflow_isolates += 1;
                }
            },
            // X6a.
            .pop_directional_isolate => {
                if (overflow_isolates > 0) {
                    overflow_isolates -= 1;
                } else if (valid_isolates > 0) {
                    overflow_embeddings = 0;
                    while (!stack[depth - 1].is_isolate) depth -= 1;
                    depth -= 1;
                    valid_isolates -= 1;
                }
                const now = stack[depth - 1];
                levels[i] = now.level;
                if (now.override) |way| types[i] = strongOf(way);
            },
            // X7.
            .pop_directional_format => {
                levels[i] = top.level;
                if (overflow_isolates > 0) {
                    // Nothing.
                } else if (overflow_embeddings > 0) {
                    overflow_embeddings -= 1;
                } else if (!top.is_isolate and depth >= 2) {
                    depth -= 1;
                }
            },
            // X8.
            .paragraph_separator => levels[i] = paragraph,
            .boundary_neutral => levels[i] = top.level,
            // X6.
            else => {
                levels[i] = top.level;
                if (top.override) |way| types[i] = strongOf(way);
            },
        }
    }
}

/// The least level above `level` that is odd, for right to left, or even.
fn nextLevel(level: Level, is_rtl: bool) Level {
    return if (is_rtl) (level + 1) | 1 else (level + 2) & ~@as(Level, 1);
}

fn strongOf(direction: Direction) Class {
    return switch (direction) {
        .left_to_right => .left_to_right,
        .right_to_left => .right_to_left,
    };
}

/// BD7 after X9: the maximal stretches of units that X9 keeps at one
/// level, with the units it removes passed over.
fn levelRuns(gpa: Allocator, scratch: *Scratch) Allocator.Error!void {
    scratch.runs.clearRetainingCapacity();
    const levels = scratch.levels.items;
    var current: ?Run = null;
    for (0..scratch.original.items.len) |i| {
        if (scratch.isRemoved(i)) continue;
        const unit: u32 = @intCast(i);
        if (current) |*run| {
            if (levels[run.last] == levels[i]) {
                run.last = unit;
                run.end = unit + 1;
                scratch.run_of.items[i] = @intCast(scratch.runs.items.len);
                continue;
            }
            try scratch.runs.append(gpa, run.*);
        }
        current = .{ .first = unit, .end = unit + 1, .last = unit };
        scratch.run_of.items[i] = @intCast(scratch.runs.items.len);
    }
    if (current) |run| try scratch.runs.append(gpa, run);
}

/// X10: chains the level runs into isolating run sequences, BD13, and
/// resolves each.
fn sequences(gpa: Allocator, scratch: *Scratch, paragraph: Level) Allocator.Error!void {
    const original = scratch.original.items;
    const matches = scratch.matches.items;
    for (scratch.runs.items) |first_run| {
        // A run that a matching PDI starts goes on the sequence of its
        // initiator.
        if (original[first_run.first] == .pop_directional_isolate and matches[first_run.first] != none) continue;
        scratch.sequence.clearRetainingCapacity();
        var run = first_run;
        while (true) {
            for (run.first..run.end) |i| {
                if (!scratch.isRemoved(i)) try scratch.sequence.append(gpa, @intCast(i));
            }
            const last = run.last;
            if (!isIsolateInitiator(original[last]) or matches[last] == none) break;
            run = scratch.runs.items[scratch.run_of.items[matches[last]]];
        }
        try resolveSequence(gpa, scratch, paragraph);
    }
}

/// W1 to I2 over the isolating run sequence in `scratch.sequence`.
fn resolveSequence(gpa: Allocator, scratch: *Scratch, paragraph: Level) Allocator.Error!void {
    const seq = scratch.sequence.items;
    const types = scratch.types.items;
    const levels = scratch.levels.items;
    const original = scratch.original.items;
    const n = seq.len;
    const level = levels[seq[0]];

    // X10: the start and the end of the sequence.
    const first = seq[0];
    const before = before: {
        var i = first;
        while (i > 0) {
            i -= 1;
            if (!scratch.isRemoved(i)) break :before levels[i];
        }
        break :before paragraph;
    };
    const last = seq[n - 1];
    const after = after: {
        if (isIsolateInitiator(original[last])) break :after paragraph;
        for (last + 1..original.len) |i| {
            if (!scratch.isRemoved(i)) break :after levels[i];
        }
        break :after paragraph;
    };
    const sos = strongOf(.ofLevel(@max(level, before)));
    const eos = strongOf(.ofLevel(@max(level, after)));

    // W1.
    var previous = sos;
    for (seq) |i| {
        if (types[i] == .nonspacing_mark) types[i] = previous;
        previous = if (isIsolateControl(types[i])) .other_neutrals else types[i];
    }
    // W2 and W3.
    var strong = sos;
    for (seq) |i| {
        switch (types[i]) {
            .left_to_right, .right_to_left => strong = types[i],
            .right_to_left_arabic => {
                strong = .right_to_left_arabic;
                types[i] = .right_to_left;
            },
            .european_number => if (strong == .right_to_left_arabic) {
                types[i] = .arabic_number;
            },
            else => {},
        }
    }
    // W4.
    if (n >= 3) for (1..n - 1) |k| {
        const t = types[seq[k]];
        if (t != .european_number_separator and t != .common_number_separator) continue;
        const left = types[seq[k - 1]];
        const right = types[seq[k + 1]];
        if (left == .european_number and right == .european_number) {
            types[seq[k]] = .european_number;
        } else if (t == .common_number_separator and left == .arabic_number and right == .arabic_number) {
            types[seq[k]] = .arabic_number;
        }
    };
    // W5.
    var k: usize = 0;
    while (k < n) {
        if (types[seq[k]] != .european_number_terminator) {
            k += 1;
            continue;
        }
        var end = k;
        while (end < n and types[seq[end]] == .european_number_terminator) end += 1;
        const touches = (k > 0 and types[seq[k - 1]] == .european_number) or (end < n and types[seq[end]] == .european_number);
        if (touches) for (seq[k..end]) |i| {
            types[i] = .european_number;
        };
        k = end;
    }
    // W6 and W7.
    strong = sos;
    for (seq) |i| {
        switch (types[i]) {
            .european_number_separator, .european_number_terminator, .common_number_separator => types[i] = .other_neutrals,
            .left_to_right, .right_to_left => strong = types[i],
            .european_number => if (strong == .left_to_right) {
                types[i] = .left_to_right;
            },
            else => {},
        }
    }

    const embedding: Direction = .ofLevel(level);
    try pairBrackets(gpa, scratch, embedding, sos);

    // N1 and N2.
    k = 0;
    while (k < n) {
        if (!isNeutral(types[seq[k]])) {
            k += 1;
            continue;
        }
        var end = k;
        while (end < n and isNeutral(types[seq[end]])) end += 1;
        const leading = if (k > 0) strongForNeutrals(types[seq[k - 1]]).? else directionOf(sos);
        const trailing = if (end < n) strongForNeutrals(types[seq[end]]).? else directionOf(eos);
        const resolved = strongOf(if (leading == trailing) leading else embedding);
        for (seq[k..end]) |i| types[i] = resolved;
        k = end;
    }
}

/// I1 and I2, once every sequence is resolved, since the start and the end
/// of a sequence read the explicit levels of its neighbours.
fn implicitLevels(scratch: *Scratch) void {
    for (scratch.types.items, scratch.levels.items, 0..) |class, *level, i| {
        if (scratch.isRemoved(i)) continue;
        level.* += if (level.* & 1 == 0) switch (class) {
            .right_to_left => @as(Level, 1),
            .arabic_number, .european_number => 2,
            else => 0,
        } else switch (class) {
            .left_to_right, .arabic_number, .european_number => @as(Level, 1),
            else => 0,
        };
    }
}

/// BD16 and N0: finds the bracket pairs of the sequence and gives each the
/// direction its content and its context call for.
fn pairBrackets(gpa: Allocator, scratch: *Scratch, embedding: Direction, sos: Class) Allocator.Error!void {
    const seq = scratch.sequence.items;
    const types = scratch.types.items;
    const brackets = scratch.brackets.items;
    const pairs = &scratch.pairs;
    pairs.clearRetainingCapacity();

    // BD16, with the stack of 63 entries it names in `opening`.
    var opening: [63][2]u32 = undefined;
    var depth: usize = 0;
    find: for (seq, 0..) |i, k| {
        const bracket = brackets[i];
        if (bracket.pair == 0 or types[i] != .other_neutrals) continue;
        if (bracket.open) {
            if (depth == opening.len) break :find;
            opening[depth] = .{ bracket.pair, @intCast(k) };
            depth += 1;
            continue;
        }
        var j = depth;
        while (j > 0) {
            j -= 1;
            if (opening[j][0] != bracket.pair) continue;
            try pairs.append(gpa, .{ opening[j][1], @intCast(k) });
            depth = j;
            continue :find;
        }
    }
    if (pairs.items.len == 0) return;
    std.sort.insertion([2]u32, pairs.items, {}, opensBefore);

    // N0, in the order of the opening brackets.
    for (pairs.items) |pair| {
        const open, const close = pair;
        var has_embedding = false;
        var has_opposite = false;
        for (seq[open + 1 .. close]) |i| {
            const direction = strongForNeutrals(types[i]) orelse continue;
            if (direction == embedding) {
                has_embedding = true;
                break;
            }
            has_opposite = true;
        }
        const resolved: Direction = if (has_embedding) embedding else if (has_opposite) context: {
            var context = directionOf(sos);
            var k = open;
            while (k > 0) {
                k -= 1;
                if (strongForNeutrals(types[seq[k]])) |direction| {
                    context = direction;
                    break;
                }
            }
            break :context if (context != embedding) context else embedding;
        } else continue;
        const class = strongOf(resolved);
        for ([_]u32{ open, close }) |at| {
            types[seq[at]] = class;
            // Marks that followed the bracket take its new class.
            for (seq[at + 1 ..]) |i| {
                if (scratch.original.items[i] != .nonspacing_mark) break;
                types[i] = class;
            }
        }
    }
}

fn opensBefore(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0];
}

/// The strong direction a resolved class counts as in N0 and N1, where
/// numbers read right to left, or null for a neutral.
fn strongForNeutrals(class: Class) ?Direction {
    return switch (class) {
        .left_to_right => .left_to_right,
        .right_to_left, .european_number, .arabic_number => .right_to_left,
        else => null,
    };
}

fn directionOf(strong: Class) Direction {
    return if (strong == .left_to_right) .left_to_right else .right_to_left;
}

/// Whether N1 takes a resolved class for a neutral or an isolate control.
fn isNeutral(class: Class) bool {
    return switch (class) {
        .paragraph_separator, .segment_separator, .whitespace, .other_neutrals => true,
        else => isIsolateControl(class),
    };
}

fn isIsolateInitiator(class: Class) bool {
    return class == .left_to_right_isolate or class == .right_to_left_isolate or class == .first_strong_isolate;
}

fn isIsolateControl(class: Class) bool {
    return isIsolateInitiator(class) or class == .pop_directional_isolate;
}

fn opensEmbedding(class: Class) bool {
    return switch (class) {
        .left_to_right_embedding,
        .right_to_left_embedding,
        .left_to_right_override,
        .right_to_left_override,
        => true,
        else => false,
    };
}

fn isRemovedClass(class: Class) bool {
    return opensEmbedding(class) or class == .pop_directional_format or class == .boundary_neutral;
}

/// L1 for one line of a paragraph: gives `levels`, one for each of the
/// line's `classes` as they were before the rules, the paragraph's level
/// where the line ends in white space and before each segment or paragraph
/// separator with the white space before it. Isolate controls count as
/// white space, and a unit X9 removed goes with its neighbours.
pub fn lineLevels(classes: []const Class, paragraph: Level, levels: []Level) void {
    assert(classes.len == levels.len);
    var is_trailing = true;
    var i = classes.len;
    while (i > 0) {
        i -= 1;
        switch (classes[i]) {
            .segment_separator, .paragraph_separator => {
                levels[i] = paragraph;
                is_trailing = true;
            },
            .whitespace, .left_to_right_isolate, .right_to_left_isolate, .first_strong_isolate, .pop_directional_isolate => {
                if (is_trailing) levels[i] = paragraph;
            },
            else => if (isRemovedClass(classes[i])) {
                if (is_trailing) levels[i] = paragraph;
            } else {
                is_trailing = false;
            },
        }
    }
}

/// L2: fills `order` with the indexes of `levels`, the levels of one line
/// after L1, in the order they read from left to right. From the highest
/// level down to the lowest odd one, each stretch at that level or above is
/// reversed.
pub fn reorder(levels: []const Level, order: []u32) void {
    assert(levels.len == order.len);
    for (order, 0..) |*index, i| index.* = @intCast(i);
    var highest: Level = 0;
    var lowest_odd: Level = max_depth + 2;
    for (levels) |level| {
        highest = @max(highest, level);
        if (level & 1 == 1) lowest_odd = @min(lowest_odd, level);
    }
    var level = highest;
    while (level >= lowest_odd and level > 0) : (level -= 1) {
        var i: usize = 0;
        while (i < levels.len) {
            if (levels[order[i]] < level) {
                i += 1;
                continue;
            }
            var end = i;
            while (end < levels.len and levels[order[end]] >= level) end += 1;
            std.mem.reverse(u32, order[i..end]);
            i = end;
        }
    }
}

/// L2 over spans: moves each of `xs`, the starts of spans `advances` wide on
/// one line in logical order, to where the span reads in visual order. Each
/// stretch is mirrored within the room its spans take, from the highest level
/// down to the lowest odd one, so the gaps between spans of a stretch stay
/// with it.
pub fn reorderSpans(levels: []const Level, xs: []f32, advances: []const f32) void {
    assert(levels.len == xs.len);
    assert(xs.len == advances.len);
    var highest: Level = 0;
    var lowest_odd: Level = max_depth + 2;
    for (levels) |level| {
        highest = @max(highest, level);
        if (level & 1 == 1) lowest_odd = @min(lowest_odd, level);
    }
    var level = highest;
    while (level >= lowest_odd and level > 0) : (level -= 1) {
        var i: usize = 0;
        while (i < levels.len) {
            if (levels[i] < level) {
                i += 1;
                continue;
            }
            var end = i;
            var left = std.math.inf(f32);
            var right = -std.math.inf(f32);
            while (end < levels.len and levels[end] >= level) : (end += 1) {
                left = @min(left, xs[end]);
                right = @max(right, xs[end] + advances[end]);
            }
            for (xs[i..end], advances[i..end]) |*x, advance| x.* = left + right - (x.* + advance);
            i = end;
        }
    }
}

const testing = std.testing;

fn classNamed(name: []const u8) !Class {
    const names = [_]struct { []const u8, Class }{
        .{ "L", .left_to_right },            .{ "R", .right_to_left },              .{ "AL", .right_to_left_arabic },
        .{ "EN", .european_number },         .{ "ES", .european_number_separator }, .{ "ET", .european_number_terminator },
        .{ "AN", .arabic_number },           .{ "CS", .common_number_separator },   .{ "NSM", .nonspacing_mark },
        .{ "BN", .boundary_neutral },        .{ "B", .paragraph_separator },        .{ "S", .segment_separator },
        .{ "WS", .whitespace },              .{ "ON", .other_neutrals },            .{ "LRE", .left_to_right_embedding },
        .{ "LRO", .left_to_right_override }, .{ "RLE", .right_to_left_embedding },  .{ "RLO", .right_to_left_override },
        .{ "PDF", .pop_directional_format }, .{ "LRI", .left_to_right_isolate },    .{ "RLI", .right_to_left_isolate },
        .{ "FSI", .first_strong_isolate },   .{ "PDI", .pop_directional_isolate },
    };
    for (names) |entry| {
        if (std.mem.eql(u8, entry[0], name)) return entry[1];
    }
    return error.UnknownClass;
}

/// The text of one of the annex's test files, which the repository keeps
/// compressed with xz.
fn testFile(gpa: Allocator, comptime name: []const u8) ![]u8 {
    var input: std.Io.Reader = .fixed(@embedFile("bidi/" ++ name ++ ".xz"));
    var decompress: std.compress.xz.Decompress = try .init(&input, gpa, &.{});
    defer decompress.deinit();
    return decompress.reader.allocRemaining(gpa, .unlimited);
}

/// Checks the version the first line of a test file names against
/// `unicode_version`, as `# BidiTest-18.0.0.txt` names it.
fn expectVersion(file: []const u8, comptime name: []const u8) !void {
    const first = file[0 .. std.mem.findScalar(u8, file, '\n') orelse file.len];
    var buffer: [64]u8 = undefined;
    const expected = try std.mem.print(&buffer, "# {s}-{d}.{d}.{d}.txt", .{ name, unicode_version.major, unicode_version.minor, unicode_version.patch });
    try testing.expectEqualStrings(expected, first);
}

/// The levels and the visual order a test expects, as the files write them:
/// a level, or `x` for a unit X9 removes, and the indexes left to right.
const Expected = struct {
    levels: std.ArrayList(?Level) = .empty,
    order: std.ArrayList(u32) = .empty,

    fn deinit(expected: *Expected, gpa: Allocator) void {
        expected.levels.deinit(gpa);
        expected.order.deinit(gpa);
    }

    fn parseLevels(expected: *Expected, gpa: Allocator, field: []const u8) !void {
        expected.levels.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, field, " \t");
        while (tokens.next()) |token| {
            try expected.levels.append(gpa, if (std.mem.eql(u8, token, "x")) null else try std.fmt.parseInt(Level, token, 10));
        }
    }

    fn parseOrder(expected: *Expected, gpa: Allocator, field: []const u8) !void {
        expected.order.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, field, " \t");
        while (tokens.next()) |token| try expected.order.append(gpa, try std.fmt.parseInt(u32, token, 10));
    }
};

/// Applies L1 and L2 to the paragraph `scratch` holds as one line, as the
/// test files do, and tells whether the levels and the order are those
/// expected.
fn matchesExpected(gpa: Allocator, scratch: *Scratch, paragraph: Level, expected: *const Expected) !bool {
    const n = scratch.original.items.len;
    if (expected.levels.items.len != n) return false;
    const line = scratch.levels.items;
    lineLevels(scratch.original.items, paragraph, line);
    for (expected.levels.items, 0..) |wanted, i| {
        if (scratch.isRemoved(i)) {
            if (wanted != null) return false;
        } else if (wanted != line[i]) return false;
    }
    // The order leaves out the removed units.
    var kept: std.ArrayList(Level) = .empty;
    defer kept.deinit(gpa);
    var indexes: std.ArrayList(u32) = .empty;
    defer indexes.deinit(gpa);
    for (0..n) |i| {
        if (scratch.isRemoved(i)) continue;
        try kept.append(gpa, line[i]);
        try indexes.append(gpa, @intCast(i));
    }
    try scratch.order.resize(gpa, kept.items.len);
    reorder(kept.items, scratch.order.items);
    if (scratch.order.items.len != expected.order.items.len) return false;
    for (scratch.order.items, expected.order.items) |at, wanted| {
        if (indexes.items[at] != wanted) return false;
    }
    return true;
}

// Each data line of `BidiTest.txt` is a list of classes and the paragraph
// directions it holds for, under the levels and the order of the `@Levels`
// and `@Reorder` lines before it.
test "BidiTest.txt" {
    const gpa = testing.allocator;
    const file = try testFile(gpa, "BidiTest.txt");
    defer gpa.free(file);
    try expectVersion(file, "BidiTest");

    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var expected: Expected = .{};
    defer expected.deinit(gpa);
    var classes: std.ArrayList(Class) = .empty;
    defer classes.deinit(gpa);

    var tests: usize = 0;
    var failures: usize = 0;
    var lines = std.mem.splitScalar(u8, file, '\n');
    var line_number: usize = 0;
    while (lines.next()) |line| {
        line_number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.cutPrefix(u8, line, "@Levels:")) |rest| {
            try expected.parseLevels(gpa, rest);
            continue;
        }
        if (std.mem.cutPrefix(u8, line, "@Reorder:")) |rest| {
            try expected.parseOrder(gpa, rest);
            continue;
        }
        if (line[0] == '@') continue;
        const semicolon = std.mem.findScalar(u8, line, ';') orelse return error.MalformedLine;
        classes.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, line[0..semicolon], " \t");
        while (tokens.next()) |token| try classes.append(gpa, try classNamed(token));
        const bitset = try std.fmt.parseInt(u8, std.mem.trim(u8, line[semicolon + 1 ..], " \t"), 16);
        for ([_]struct { u8, Base }{ .{ 1, .auto }, .{ 2, .left_to_right }, .{ 4, .right_to_left } }) |entry| {
            if (bitset & entry[0] == 0) continue;
            tests += 1;
            const paragraph = try resolveClasses(gpa, &scratch, classes.items, entry[1]);
            if (!try matchesExpected(gpa, &scratch, paragraph, &expected)) {
                failures += 1;
                if (failures <= 20) std.debug.print("BidiTest.txt:{d}: {s} ({t})\n", .{ line_number, line, entry[1] });
            }
        }
    }
    if (failures != 0) {
        std.debug.print("BidiTest.txt: {d} of {d} tests fail\n", .{ failures, tests });
        return error.TestUnexpectedResult;
    }
    // The 18.0.0 file holds this many tests, a line for each paragraph
    // direction it names, so that a truncated copy cannot pass.
    try testing.expectEqual(bidi_test_count, tests);
}

/// How many tests `BidiTest.txt` holds: one for each paragraph direction
/// that each data line names.
const bidi_test_count = 770241;

// Each line of `BidiCharacterTest.txt` is a list of code points, a
// paragraph direction, the paragraph's level, the levels and the order.
test "BidiCharacterTest.txt" {
    const gpa = testing.allocator;
    const file = try testFile(gpa, "BidiCharacterTest.txt");
    defer gpa.free(file);
    try expectVersion(file, "BidiCharacterTest");

    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var expected: Expected = .{};
    defer expected.deinit(gpa);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    var levels: std.ArrayList(Level) = .empty;
    defer levels.deinit(gpa);

    var tests: usize = 0;
    var failures: usize = 0;
    var lines = std.mem.splitScalar(u8, file, '\n');
    var line_number: usize = 0;
    while (lines.next()) |line| {
        line_number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        tests += 1;
        var fields = std.mem.splitScalar(u8, line, ';');
        const code_points = fields.next() orelse return error.MalformedLine;
        const direction = fields.next() orelse return error.MalformedLine;
        const paragraph_field = fields.next() orelse return error.MalformedLine;
        try expected.parseLevels(gpa, fields.next() orelse return error.MalformedLine);
        try expected.parseOrder(gpa, fields.next() orelse return error.MalformedLine);

        bytes.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, code_points, " \t");
        while (tokens.next()) |token| {
            var encoded: [4]u8 = undefined;
            const len = try std.unicode.utf8Encode(try std.fmt.parseInt(u21, token, 16), &encoded);
            try bytes.appendSlice(gpa, encoded[0..len]);
        }
        const base: Base = switch (try std.fmt.parseInt(u8, direction, 10)) {
            0 => .left_to_right,
            1 => .right_to_left,
            else => .auto,
        };
        // `resolve` skips the rules for a paragraph whose levels are all 0,
        // so the levels it leaves must be all 0 where it does. The check
        // reads what the rules leave in the scratch, so they run in full.
        const quick = try resolve(gpa, &scratch, bytes.items, base, &.{}, &levels);
        const is_quick_right = levels.items.len != 0 or for (expected.levels.items) |level| {
            if (level != null and level != 0) break false;
        } else true;
        try loadUnits(gpa, &scratch, bytes.items, &.{});
        const paragraph = try resolveUnits(gpa, &scratch, base);
        const is_pass = is_quick_right and quick == paragraph and
            paragraph == try std.fmt.parseInt(Level, paragraph_field, 10) and
            try matchesExpected(gpa, &scratch, paragraph, &expected);
        if (!is_pass) {
            failures += 1;
            if (failures <= 20) std.debug.print("BidiCharacterTest.txt:{d}: {s}\n", .{ line_number, line });
        }
    }
    if (failures != 0) {
        std.debug.print("BidiCharacterTest.txt: {d} of {d} tests fail\n", .{ failures, tests });
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(bidi_character_test_count, tests);
}

/// How many lines of tests `BidiCharacterTest.txt` holds.
const bidi_character_test_count = 91707;

test "a number after Arabic letters reads as an Arabic number, and after Hebrew ones as a European number" {
    const gpa = testing.allocator;
    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var levels: std.ArrayList(Level) = .empty;
    defer levels.deinit(gpa);

    // W2: "عدد 12" in a paragraph that reads left to right. The digits
    // follow an Arabic letter, so they are Arabic numbers at level 2.
    _ = try resolve(gpa, &scratch, "\u{639}\u{62f}\u{62f} 12", .left_to_right, &.{}, &levels);
    try testing.expectEqualSlices(Level, &.{ 1, 1, 1, 1, 1, 1, 1, 2, 2 }, levels.items);

    // W4 joins two Arabic numbers only across a common separator, so the
    // plus sign between them is a neutral that reads right to left, where
    // between European numbers it would join them at level 2.
    _ = try resolve(gpa, &scratch, "\u{639} 1+2", .left_to_right, &.{}, &levels);
    try testing.expectEqualSlices(Level, &.{ 1, 1, 1, 2, 1, 2 }, levels.items);

    // After Hebrew the digits stay European numbers, which I1 also puts at
    // level 2, and the space between takes the right-to-left side by N1.
    _ = try resolve(gpa, &scratch, "\u{5d0} 1", .left_to_right, &.{}, &levels);
    try testing.expectEqualSlices(Level, &.{ 1, 1, 1, 2 }, levels.items);

    // W7: after a Latin letter a digit is left to right, and the whole text
    // stays at level 0, which `resolve` reports with no levels at all.
    _ = try resolve(gpa, &scratch, "a 1", .left_to_right, &.{}, &levels);
    try testing.expectEqual(0, levels.items.len);
}

test "a paragraph's level comes from its first strong character, past isolates" {
    const gpa = testing.allocator;
    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var levels: std.ArrayList(Level) = .empty;
    defer levels.deinit(gpa);

    try testing.expectEqual(1, try resolve(gpa, &scratch, "\u{5d0}bc", .auto, &.{}, &levels));
    try testing.expectEqual(0, try resolve(gpa, &scratch, "ab\u{5d0}", .auto, &.{}, &levels));
    // The Latin letter inside the isolate does not count.
    try testing.expectEqual(1, try resolve(gpa, &scratch, "\u{2066}a\u{2069}\u{5d0}", .auto, &.{}, &levels));
    try testing.expectEqual(0, try resolve(gpa, &scratch, "123", .auto, &.{}, &levels));
}

test "a control that a style places opens an isolate with no character of its own" {
    const gpa = testing.allocator;
    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var levels: std.ArrayList(Level) = .empty;
    defer levels.deinit(gpa);

    // "ab" then "cd" in a right-to-left isolate: the isolate is level 1, and
    // the Latin inside it is level 2.
    const controls = [_]Control{ .{ .offset = 2, .class = .right_to_left_isolate }, .{ .offset = 4, .class = .pop_directional_isolate } };
    try testing.expectEqual(0, try resolve(gpa, &scratch, "abcd", .left_to_right, &controls, &levels));
    try testing.expectEqualSlices(Level, &.{ 0, 0, 2, 2 }, levels.items);

    // An override makes Latin letters read right to left.
    const override = [_]Control{ .{ .offset = 0, .class = .right_to_left_override }, .{ .offset = 3, .class = .pop_directional_format } };
    _ = try resolve(gpa, &scratch, "abc", .left_to_right, &override, &levels);
    try testing.expectEqualSlices(Level, &.{ 1, 1, 1 }, levels.items);
}

test "a control that opens an embedding takes the level of the text in it, and one that closes it too" {
    const gpa = testing.allocator;
    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var levels: std.ArrayList(Level) = .empty;
    defer levels.deinit(gpa);

    // "a", a right-to-left override, "b", its end, "c", and an override
    // with nothing in it.
    _ = try resolve(gpa, &scratch, "a\u{202e}b\u{202c}c\u{202e}", .left_to_right, &.{}, &levels);
    try testing.expectEqualSlices(Level, &.{ 0, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0 }, levels.items);
}

test reorder {
    var order: [7]u32 = undefined;
    // "ab ABC 12" with ABC right to left and its number inside it: the
    // right-to-left stretch is reversed and the digits in it read on.
    reorder(&.{ 0, 0, 1, 1, 1, 2, 2 }, &order);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 5, 6, 4, 3, 2 }, &order);
    reorder(&.{ 1, 1, 1 }, order[0..3]);
    try testing.expectEqualSlices(u32, &.{ 2, 1, 0 }, order[0..3]);
    reorder(&.{ 0, 0, 0 }, order[0..3]);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, order[0..3]);
}

test reorderSpans {
    // Three glyphs 8 wide and one 4 wide, the last three right to left: they
    // are mirrored within the 20 pixels they take, and the first stays.
    var xs = [_]f32{ 0, 8, 16, 24 };
    reorderSpans(&.{ 0, 1, 1, 1 }, &xs, &.{ 8, 8, 8, 4 });
    try testing.expectEqualSlices(f32, &.{ 0, 20, 12, 8 }, &xs);
    // A left-to-right number inside right-to-left text keeps its order.
    var digits = [_]f32{ 0, 8, 16, 24 };
    reorderSpans(&.{ 1, 2, 2, 1 }, &digits, &.{ 8, 8, 8, 8 });
    try testing.expectEqualSlices(f32, &.{ 24, 8, 16, 0 }, &digits);
}

test lineLevels {
    // L1: the spaces at the end of a line and before a tab take the
    // paragraph's level.
    var levels = [_]Level{ 1, 1, 1, 1, 1, 1 };
    lineLevels(&.{ .left_to_right, .whitespace, .segment_separator, .left_to_right, .whitespace, .whitespace }, 0, &levels);
    try testing.expectEqualSlices(Level, &.{ 1, 0, 0, 1, 0, 0 }, &levels);
}

test mirror {
    try testing.expectEqual(')', mirror('('));
    try testing.expectEqual('[', mirror(']'));
    try testing.expectEqual(0x00BB, mirror(0x00AB));
    try testing.expectEqual(null, mirror('a'));
}
