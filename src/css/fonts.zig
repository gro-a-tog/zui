//! What a sheet says of fonts, as css-fonts-4 writes it: the family lists
//! of `font-family` (§2.1), the values of `font-weight` (§2.2),
//! `font-style` (§2.3), `font-width` (§2.4), `font-synthesis` (§2.8),
//! `font-kerning` (§6.5), the `font-variant-*` properties (§6) and
//! `font-feature-settings` (§7.1), and the faces of its `@font-face` rules
//! (§4).
//!
//! `Reader` reads the tokens of one value, past the whitespace between
//! them, as std/zig/Parse.zig reads its tokens with `eatToken` and
//! `peekToken`. A property's parser returns null when the value does not
//! read, and the class that declares it then leaves it out. `find` walks a
//! sheet once for the names a text stack must be told: each list of
//! families its declarations name, and each face its rules offer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../text.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Features = text.Features;

/// The tokens of one value, read in order past the whitespace between
/// them.
pub const Reader = struct {
    tokens: []const Token,
    source: []const u8,
    index: u32,
    end: u32,

    pub fn peek(r: *Reader) ?Token {
        while (r.index < r.end and r.tokens[r.index].tag == .whitespace) r.index += 1;
        return if (r.index < r.end) r.tokens[r.index] else null;
    }

    pub fn next(r: *Reader) ?Token {
        const token = r.peek() orelse return null;
        r.index += 1;
        return token;
    }

    pub fn isEnd(r: *Reader) bool {
        return r.peek() == null;
    }

    fn textOf(r: *const Reader, token: Token) []const u8 {
        return token.loc.slice(r.source);
    }

    /// Reads past the keyword `word` and returns true when it comes next.
    fn isKeyword(r: *Reader, word: []const u8) bool {
        const token = r.peek() orelse return false;
        if (token.tag != .ident or !tokenizer.eqlKeyword(r.textOf(token), word)) return false;
        r.index += 1;
        return true;
    }

    /// The value of the keyword that comes next among `table`, read past.
    fn keyword(r: *Reader, comptime T: type, table: []const struct { []const u8, T }) ?T {
        const token = r.peek() orelse return null;
        if (token.tag != .ident) return null;
        for (table) |entry| {
            if (tokenizer.eqlKeyword(r.textOf(token), entry[0])) {
                r.index += 1;
                return entry[1];
            }
        }
        return null;
    }

    fn isAtComma(r: *Reader) bool {
        const token = r.peek() orelse return false;
        return token.tag == .comma;
    }

    /// A plain number that comes next, read past.
    fn number(r: *Reader) ?f64 {
        const token = r.peek() orelse return null;
        if (token.tag != .number) return null;
        r.index += 1;
        return tokenizer.numberValue(r.textOf(token));
    }

    /// A percentage that comes next, as its number, read past.
    fn percentage(r: *Reader) ?f64 {
        const token = r.peek() orelse return null;
        if (token.tag != .percentage) return null;
        r.index += 1;
        return tokenizer.numberValue(r.textOf(token));
    }

    /// An angle that comes next, in degrees, read past: a dimension in
    /// `deg`, `grad`, `rad` or `turn`, or a bare 0.
    fn angle(r: *Reader) ?f64 {
        const token = r.peek() orelse return null;
        const raw = r.textOf(token);
        const degrees: f64 = switch (token.tag) {
            .number => if (tokenizer.numberValue(raw) == 0) 0 else return null,
            .dimension => degrees: {
                const value = tokenizer.numberValue(raw);
                const unit = tokenizer.unit(raw);
                if (tokenizer.eqlKeyword(unit, "deg")) break :degrees value;
                if (tokenizer.eqlKeyword(unit, "grad")) break :degrees value * 0.9;
                if (tokenizer.eqlKeyword(unit, "rad")) break :degrees value * 180 / std.math.pi;
                if (tokenizer.eqlKeyword(unit, "turn")) break :degrees value * 360;
                return null;
            },
            else => return null,
        };
        r.index += 1;
        return degrees;
    }
};

/// The quoted text of a string token, or null for one that holds an
/// escape, which only a copy could decode.
fn unquoted(raw: []const u8) ?[]const u8 {
    if (raw.len < 2 or raw[raw.len - 1] != raw[0] or std.mem.findScalar(u8, raw, '\\') != null) return null;
    return raw[1 .. raw.len - 1];
}

/// A list of families as `font-family` gives one: its family, which the
/// reader makes entry by entry, and its entries, which a reader keeps only
/// when it reads into an arena, so that a list may be as long as a sheet
/// makes it and a reader that wants only its family allocates nothing.
pub const FamilyList = struct {
    builder: text.Family.Builder = .{},
    /// The entries, which `readFamiliesInto` keeps with their names.
    entries: std.ArrayList(text.Family.Entry) = .empty,

    pub fn slice(list: *const FamilyList) []const text.Family.Entry {
        return list.entries.items;
    }

    /// How many entries the list has, kept or not.
    pub fn len(list: *const FamilyList) usize {
        return list.builder.len;
    }

    /// The family of the list, which a text holds.
    pub fn family(list: *const FamilyList) text.Family {
        var builder = list.builder;
        return builder.final();
    }
};

/// The generic families of css-fonts-4 §2.1.1 that a stack serves, by
/// their keywords. `system-ui` and the `ui-` families stand for the
/// generic family they look like.
const generics = [_]struct { []const u8, text.Family }{
    .{ "serif", .serif },    .{ "sans-serif", .sans },    .{ "monospace", .mono },
    .{ "ui-serif", .serif }, .{ "ui-sans-serif", .sans }, .{ "ui-monospace", .mono },
    .{ "system-ui", .sans },
};

/// Reads a list of families (css-fonts-4 §2.1) into `list`: names, quoted
/// or of identifiers, and generic families by their keywords, which only
/// unquoted name one (§2.1.1). The generic families that no stack serves,
/// as `cursive` and `fantasy`, are names a stack may find. Returns false
/// when the list does not read: an entry of no identifier and no string, or
/// no comma between two entries. Keeps no entry, so it allocates nothing.
pub fn readFamilies(r: *Reader, list: *FamilyList) bool {
    return readEntries(null, r, list) catch |err| switch (err) {
        // With no arena nothing is allocated.
        error.OutOfMemory => unreachable,
    };
}

/// Reads a list of families as `readFamilies` does, and keeps each entry
/// in `list`, with the names in `arena`.
pub fn readFamiliesInto(arena: Allocator, r: *Reader, list: *FamilyList) Allocator.Error!bool {
    return readEntries(arena, r, list);
}

fn readEntries(arena: ?Allocator, r: *Reader, list: *FamilyList) Allocator.Error!bool {
    list.* = .{};
    while (true) {
        const first = r.next() orelse return false;
        switch (first.tag) {
            .string => {
                const name = unquoted(r.textOf(first)) orelse return false;
                list.builder.addName(name);
                if (arena) |kept| try list.entries.append(kept, .{ .name = try kept.dupe(u8, name) });
            },
            .ident => {
                const start = first.loc.start;
                var end = first.loc.end;
                var is_one = true;
                while (r.peek()) |token| {
                    if (token.tag != .ident) break;
                    r.index += 1;
                    end = token.loc.end;
                    is_one = false;
                }
                const word = r.textOf(first);
                const generic = if (is_one) for (generics) |entry| {
                    if (tokenizer.eqlKeyword(word, entry[0])) break entry[1];
                } else null else null;
                if (generic) |found| {
                    list.builder.addGeneric(found);
                    if (arena) |kept| try list.entries.append(kept, .{ .generic = found });
                } else {
                    // The identifiers of a name with one space between each.
                    var name: std.ArrayList(u8) = .empty;
                    var words = std.mem.tokenizeAny(u8, r.source[start..end], " \t\n\r\x0c");
                    var is_first = true;
                    while (words.next()) |part| : (is_first = false) {
                        if (!is_first) list.builder.addNamePart(" ");
                        list.builder.addNamePart(part);
                        if (arena) |kept| {
                            if (!is_first) try name.append(kept, ' ');
                            try name.appendSlice(kept, part);
                        }
                    }
                    list.builder.endName();
                    if (arena) |kept| try list.entries.append(kept, .{ .name = name.items });
                }
            },
            else => return false,
        }
        if (r.isEnd()) return true;
        if (!r.isAtComma()) return false;
        r.index += 1;
    }
}

/// A `font-weight` (css-fonts-4 §2.2): `normal`, `bold`, or a number from
/// 1 to 1000. `bolder` and `lighter` are relative to the inherited weight
/// and come as `Relative`.
pub const WeightValue = union(enum) {
    weight: text.Font.Weight,
    bolder,
    lighter,
};

pub fn readWeight(r: *Reader) ?WeightValue {
    if (r.isKeyword("normal")) return .{ .weight = .regular };
    if (r.isKeyword("bold")) return .{ .weight = .bold };
    if (r.isKeyword("bolder")) return .bolder;
    if (r.isKeyword("lighter")) return .lighter;
    const value = r.number() orelse return null;
    if (value < 1 or value > 1000) return null;
    return .{ .weight = .of(@floatCast(value)) };
}

/// A slant as `font-style` (css-fonts-4 §2.3) gives it: upright, italic,
/// or oblique at an angle in degrees, 14 when the value names none.
pub const Slant = extern struct {
    italic: bool = false,
    oblique: i8 = 0,

    pub const normal: Slant = .{};
};

/// The angle `oblique` takes when it names none, as css-fonts-4 §2.3 says.
pub const default_oblique = 14;

pub fn readStyle(r: *Reader) ?Slant {
    if (r.isKeyword("normal")) return .normal;
    if (r.isKeyword("italic")) return .{ .italic = true };
    if (!r.isKeyword("oblique")) return null;
    const degrees = r.angle() orelse return .{ .italic = true, .oblique = default_oblique };
    // §2.3 allows -90deg to 90deg. An angle of 0 is upright, which an
    // oblique of 0 cannot say, so it reads as normal.
    if (degrees < -90 or degrees > 90) return null;
    const rounded: i8 = @intFromFloat(@round(degrees));
    if (rounded == 0) return .normal;
    return .{ .italic = true, .oblique = rounded };
}

/// Reads the descriptor `font-style` of `@font-face` (css-fonts-4
/// §4.6): `normal`, `italic`, or `oblique` with the one or two angles of
/// the range it serves, 14deg when it names none. Null for a value that
/// does not read, or an angle past 90deg either way.
pub fn readFaceStyle(r: *Reader) ?text.FaceRule.Style {
    if (r.isKeyword("normal")) return if (r.isEnd()) .normal else null;
    if (r.isKeyword("italic")) return if (r.isEnd()) .italic else null;
    if (!r.isKeyword("oblique")) return null;
    if (r.isEnd()) return .{ .oblique = .{ default_oblique, default_oblique } };
    const first = r.angle() orelse return null;
    const second = if (r.isEnd()) first else r.angle() orelse return null;
    if (!r.isEnd()) return null;
    for ([_]f64{ first, second }) |degrees| if (degrees < -90 or degrees > 90) return null;
    const low: i8 = @intFromFloat(@round(@min(first, second)));
    const high: i8 = @intFromFloat(@round(@max(first, second)));
    return .{ .oblique = .{ low, high } };
}

/// A `font-width`, or `font-stretch` as css-fonts-4 §2.4 keeps its old
/// name: one of nine keywords or a percentage that is not negative.
pub fn readStretch(r: *Reader) ?text.Stretch {
    if (r.keyword(text.Stretch, &.{
        .{ "normal", .normal },       .{ "ultra-condensed", .ultra_condensed }, .{ "extra-condensed", .extra_condensed },
        .{ "condensed", .condensed }, .{ "semi-condensed", .semi_condensed },   .{ "semi-expanded", .semi_expanded },
        .{ "expanded", .expanded },   .{ "extra-expanded", .extra_expanded },   .{ "ultra-expanded", .ultra_expanded },
    })) |stretch| return stretch;
    const percent = r.percentage() orelse return null;
    if (percent < 0) return null;
    return .of(@floatCast(percent));
}

/// The features of `font-feature-settings` (css-fonts-4 §7.1), each a
/// tag of four characters and a value.
pub const Settings = struct {
    list: [text.Variant.max_settings]text.Setting = @splat(.{}),
    len: u8 = 0,

    pub const normal: Settings = .{};

    pub fn slice(settings: *const Settings) []const text.Setting {
        return settings.list[0..settings.len];
    }
};

/// Reads `normal` or a list of features: a quoted tag of four characters
/// from U+20 to U+7E, then `on`, `off` or a whole number that is not
/// negative, 1 where it gives none. A list longer than a variant keeps
/// keeps its first features.
pub fn readSettings(r: *Reader) ?Settings {
    if (r.isKeyword("normal")) return .normal;
    var settings: Settings = .{};
    while (true) {
        const token = r.next() orelse return null;
        if (token.tag != .string) return null;
        const tag = unquoted(r.textOf(token)) orelse return null;
        if (tag.len != 4) return null;
        for (tag) |byte| if (byte < 0x20 or byte > 0x7e) return null;
        var value: u32 = 1;
        if (r.isKeyword("on")) {
            value = 1;
        } else if (r.isKeyword("off")) {
            value = 0;
        } else if (r.peek()) |next| if (next.tag == .number) {
            const read = r.number().?;
            if (read < 0 or read != @floor(read)) return null;
            value = std.math.lossyCast(u32, read);
        };
        if (settings.len < settings.list.len) {
            settings.list[settings.len] = .{ .tag = tag[0..4].*, .value = value };
            settings.len += 1;
        }
        if (r.isEnd()) return settings;
        if (!r.isAtComma()) return null;
        r.index += 1;
    }
}

/// What `font-variant-ligatures` (css-fonts-4 §6.4) sets: each of its four
/// groups on, off, or left to the font.
pub const Ligatures = struct {
    common: Features.Toggle = .normal,
    discretionary: Features.Toggle = .normal,
    historical: Features.Toggle = .normal,
    contextual: Features.Toggle = .normal,

    pub const normal: Ligatures = .{};
    /// `none`, which turns every group off.
    pub const none: Ligatures = .{ .common = .off, .discretionary = .off, .historical = .off, .contextual = .off };
};

pub fn readLigatures(r: *Reader) ?Ligatures {
    if (r.isKeyword("normal")) return .normal;
    if (r.isKeyword("none")) return .none;
    var ligatures: Ligatures = .{};
    var read = false;
    while (!r.isEnd()) {
        const pairs = [_]struct { []const u8, []const u8, *Features.Toggle }{
            .{ "common-ligatures", "no-common-ligatures", &ligatures.common },
            .{ "discretionary-ligatures", "no-discretionary-ligatures", &ligatures.discretionary },
            .{ "historical-ligatures", "no-historical-ligatures", &ligatures.historical },
            .{ "contextual", "no-contextual", &ligatures.contextual },
        };
        const found = for (pairs) |pair| {
            const toggle: Features.Toggle = if (r.isKeyword(pair[0])) .on else if (r.isKeyword(pair[1])) .off else continue;
            // A group may come once.
            if (pair[2].* != .normal) return null;
            pair[2].* = toggle;
            break true;
        } else false;
        if (!found) return null;
        read = true;
    }
    return if (read) ligatures else null;
}

/// `font-variant-caps` (css-fonts-4 §6.7).
pub fn readCaps(r: *Reader) ?Features.Caps {
    return r.keyword(Features.Caps, &.{
        .{ "normal", .normal },             .{ "small-caps", .small_caps },           .{ "all-small-caps", .all_small_caps },
        .{ "petite-caps", .petite_caps },   .{ "all-petite-caps", .all_petite_caps }, .{ "unicase", .unicase },
        .{ "titling-caps", .titling_caps },
    });
}

/// What `font-variant-numeric` (css-fonts-4 §6.6) sets.
pub const Numeric = struct {
    figures: Features.Figures = .normal,
    spacing: Features.FigureSpacing = .normal,
    fractions: Features.Fractions = .normal,
    ordinal: bool = false,
    slashed_zero: bool = false,

    pub const normal: Numeric = .{};
};

pub fn readNumeric(r: *Reader) ?Numeric {
    if (r.isKeyword("normal")) return .normal;
    var numeric: Numeric = .{};
    var read = false;
    while (!r.isEnd()) : (read = true) {
        if (r.keyword(Features.Figures, &.{ .{ "lining-nums", .lining }, .{ "oldstyle-nums", .oldstyle } })) |figures| {
            if (numeric.figures != .normal) return null;
            numeric.figures = figures;
        } else if (r.keyword(Features.FigureSpacing, &.{ .{ "proportional-nums", .proportional }, .{ "tabular-nums", .tabular } })) |spacing| {
            if (numeric.spacing != .normal) return null;
            numeric.spacing = spacing;
        } else if (r.keyword(Features.Fractions, &.{ .{ "diagonal-fractions", .diagonal }, .{ "stacked-fractions", .stacked } })) |fractions| {
            if (numeric.fractions != .normal) return null;
            numeric.fractions = fractions;
        } else if (r.isKeyword("ordinal")) {
            if (numeric.ordinal) return null;
            numeric.ordinal = true;
        } else if (r.isKeyword("slashed-zero")) {
            if (numeric.slashed_zero) return null;
            numeric.slashed_zero = true;
        } else return null;
    }
    return if (read) numeric else null;
}

/// What `font-variant-east-asian` (css-fonts-4 §6.10) sets.
pub const EastAsian = struct {
    variant: Features.EastAsian = .normal,
    width: Features.EastAsianWidth = .normal,
    ruby: bool = false,

    pub const normal: EastAsian = .{};
};

pub fn readEastAsian(r: *Reader) ?EastAsian {
    if (r.isKeyword("normal")) return .normal;
    var east_asian: EastAsian = .{};
    var read = false;
    while (!r.isEnd()) : (read = true) {
        if (r.keyword(Features.EastAsian, &.{
            .{ "jis78", .jis78 }, .{ "jis83", .jis83 },           .{ "jis90", .jis90 },
            .{ "jis04", .jis04 }, .{ "simplified", .simplified }, .{ "traditional", .traditional },
        })) |variant| {
            if (east_asian.variant != .normal) return null;
            east_asian.variant = variant;
        } else if (r.keyword(Features.EastAsianWidth, &.{ .{ "full-width", .full_width }, .{ "proportional-width", .proportional_width } })) |width| {
            if (east_asian.width != .normal) return null;
            east_asian.width = width;
        } else if (r.isKeyword("ruby")) {
            if (east_asian.ruby) return null;
            east_asian.ruby = true;
        } else return null;
    }
    return if (read) east_asian else null;
}

/// `font-variant-position` (css-fonts-4 §6.5).
pub fn readPosition(r: *Reader) ?Features.Position {
    return r.keyword(Features.Position, &.{ .{ "normal", .normal }, .{ "sub", .sub }, .{ "super", .super } });
}

/// `font-kerning` (css-fonts-4 §6.5).
pub fn readKerning(r: *Reader) ?Features.Kerning {
    return r.keyword(Features.Kerning, &.{ .{ "auto", .auto }, .{ "normal", .normal }, .{ "none", .none } });
}

/// `font-synthesis` (css-fonts-4 §2.8): `none`, or the kinds of face a
/// font may have made up for it, each true in `text.Synthesis` where the
/// value leaves it out.
pub fn readSynthesis(r: *Reader) ?text.Synthesis {
    if (r.isKeyword("none")) return .{ .no_weight = true, .no_style = true, .no_small_caps = true, .no_position = true };
    var named: struct { weight: bool = false, style: bool = false, small_caps: bool = false, position: bool = false } = .{};
    var read = false;
    while (!r.isEnd()) : (read = true) {
        const slot: *bool = if (r.isKeyword("weight")) &named.weight else if (r.isKeyword("style")) &named.style else if (r.isKeyword("small-caps")) &named.small_caps else if (r.isKeyword("position")) &named.position else return null;
        if (slot.*) return null;
        slot.* = true;
    }
    if (!read) return null;
    return .{ .no_weight = !named.weight, .no_style = !named.style, .no_small_caps = !named.small_caps, .no_position = !named.position };
}

/// The longhands of the `font-variant` shorthand (css-fonts-4 §6.11).
pub const Variants = struct {
    ligatures: Ligatures = .normal,
    caps: Features.Caps = .normal,
    numeric: Numeric = .normal,
    east_asian: EastAsian = .normal,
    position: Features.Position = .normal,
};

/// Reads `font-variant`: `normal`, `none`, which sets the ligatures to
/// `none` and the rest to `normal`, or the keywords of its longhands in any
/// order, each longhand it leaves out at `normal`. A keyword of
/// `font-variant-alternates` and `font-variant-emoji` reads as no value,
/// since zui has neither.
pub fn readVariants(r: *Reader) ?Variants {
    if (r.isKeyword("normal")) return .{};
    if (r.isKeyword("none")) return .{ .ligatures = .none };
    var variants: Variants = .{};
    var read = false;
    while (r.peek()) |token| : (read = true) {
        // Each keyword is one longhand's, so a reader of one keyword of
        // each longhand takes it.
        const start = r.index;
        var one: Reader = .{ .tokens = r.tokens, .source = r.source, .index = start, .end = @min(r.end, start + 1) };
        _ = token;
        if (readLigatureKeyword(&one, &variants.ligatures)) {} else if (readCaps(&one)) |caps| {
            if (caps == .normal or variants.caps != .normal) return null;
            variants.caps = caps;
        } else if (readNumericKeyword(&one, &variants.numeric)) {} else if (readEastAsianKeyword(&one, &variants.east_asian)) {} else if (readPosition(&one)) |position| {
            if (position == .normal or variants.position != .normal) return null;
            variants.position = position;
        } else return null;
        r.index = start + 1;
    }
    return if (read) variants else null;
}

/// Reads one keyword of `font-variant-ligatures` other than `normal` and
/// `none` into `ligatures`, and returns whether it read one.
fn readLigatureKeyword(r: *Reader, ligatures: *Ligatures) bool {
    var single = r.*;
    const read = readLigatures(&single) orelse return false;
    if (std.meta.eql(read, Ligatures.normal) or std.meta.eql(read, Ligatures.none)) return false;
    inline for (@typeInfo(Ligatures).@"struct".field_names) |name| {
        if (@field(read, name) != .normal) @field(ligatures, name) = @field(read, name);
    }
    r.* = single;
    return true;
}

fn readNumericKeyword(r: *Reader, numeric: *Numeric) bool {
    var single = r.*;
    const read = readNumeric(&single) orelse return false;
    if (std.meta.eql(read, Numeric.normal)) return false;
    if (read.figures != .normal) numeric.figures = read.figures;
    if (read.spacing != .normal) numeric.spacing = read.spacing;
    if (read.fractions != .normal) numeric.fractions = read.fractions;
    numeric.ordinal = numeric.ordinal or read.ordinal;
    numeric.slashed_zero = numeric.slashed_zero or read.slashed_zero;
    r.* = single;
    return true;
}

fn readEastAsianKeyword(r: *Reader, east_asian: *EastAsian) bool {
    var single = r.*;
    const read = readEastAsian(&single) orelse return false;
    if (std.meta.eql(read, EastAsian.normal)) return false;
    if (read.variant != .normal) east_asian.variant = read.variant;
    if (read.width != .normal) east_asian.width = read.width;
    east_asian.ruby = east_asian.ruby or read.ruby;
    r.* = single;
    return true;
}

/// What a sheet tells a text stack: each family list its declarations
/// name, and each face its `@font-face` rules offer, with names that point
/// into the sheet's source or into `arena`.
pub const Found = struct {
    arena: std.heap.ArenaAllocator,
    lists: std.ArrayList(List) = .empty,
    rules: std.ArrayList(text.FaceRule) = .empty,

    /// One list of families, by the family a text holds for it.
    pub const List = struct {
        family: text.Family,
        entries: []const text.Family.Entry,
    };

    pub fn init(gpa: Allocator) Found {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(found: *Found) void {
        found.arena.deinit();
        found.* = undefined;
    }
};

/// Finds in `sheet` each list that a `font-family` declaration names, once
/// for each family, and each face of an `@font-face` rule whose family and
/// sources read, in order. A list of one generic family needs no telling.
pub fn find(sheet: *const Sheet, found: *Found) Allocator.Error!void {
    const arena = found.arena.allocator();
    for (sheet.rules) |rule| {
        if (rule.kind == .at and rule.at == .font_face) {
            if (try faceOf(arena, sheet, rule)) |face| try found.rules.append(arena, face);
            continue;
        }
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
            if (!tokenizer.eqlKeyword(sheet.propertyName(declaration), "font-family")) continue;
            const value: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = declaration.value.start, .end = declaration.value.end };
            var r = value;
            var list: FamilyList = .{};
            if (!readFamilies(&r, &list)) continue;
            const family = list.family();
            if (!family.isList()) continue;
            const known = for (found.lists.items) |held| {
                if (held.family == family) break true;
            } else false;
            if (known) continue;
            r = value;
            _ = try readFamiliesInto(arena, &r, &list);
            try found.lists.append(arena, .{ .family = family, .entries = list.slice() });
        }
    }
}

/// The face an `@font-face` rule offers (css-fonts-4 §4), or null when its
/// `font-family` or its `src` does not read. A descriptor that does not
/// read keeps its initial value. `font-display` decides only how long a
/// font that loads waits to show, and every source here is present, so it
/// changes nothing (§4.9).
fn faceOf(arena: Allocator, sheet: *const Sheet, rule: Sheet.Rule) Allocator.Error!?text.FaceRule {
    var face: text.FaceRule = .{ .family = "", .sources = &.{} };
    var has_family = false;
    for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
        const name = sheet.propertyName(declaration);
        var r: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = declaration.value.start, .end = declaration.value.end };
        if (tokenizer.eqlKeyword(name, "font-family")) {
            var list: FamilyList = .{};
            if (!try readFamiliesInto(arena, &r, &list) or list.len() != 1 or list.slice()[0] != .name) continue;
            face.family = list.slice()[0].name;
            has_family = true;
        } else if (tokenizer.eqlKeyword(name, "src")) {
            face.sources = try readSources(arena, &r) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "font-weight")) {
            const low = readWeight(&r) orelse continue;
            const high = if (r.isEnd()) low else readWeight(&r) orelse continue;
            if (low != .weight or high != .weight or !r.isEnd()) continue;
            const lighter = @min(low.weight.number(), high.weight.number());
            const heavier = @max(low.weight.number(), high.weight.number());
            face.weight = .{ .of(lighter), .of(heavier) };
        } else if (tokenizer.eqlKeyword(name, "font-style")) {
            face.style = readFaceStyle(&r) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "font-stretch") or tokenizer.eqlKeyword(name, "font-width")) {
            const low = readStretch(&r) orelse continue;
            const high = if (r.isEnd()) low else readStretch(&r) orelse continue;
            face.stretch = .{ low, high };
        }
    }
    if (!has_family or face.sources.len == 0) return null;
    return face;
}

/// Reads the list of `src` (css-fonts-4 §4.3): each `local()` with the
/// full or PostScript name of an installed face, and each `url()`, whose
/// file the app hands over by that name, with what follows it, `format()`
/// and `tech()`, passed over. Null when no source reads.
fn readSources(arena: Allocator, r: *Reader) Allocator.Error!?[]const text.FaceRule.Source {
    var sources: std.ArrayList(text.FaceRule.Source) = .empty;
    while (r.next()) |token| {
        const raw = r.textOf(token);
        switch (token.tag) {
            .url => {
                const open = std.mem.findScalar(u8, raw, '(') orelse continue;
                const inner = std.mem.trim(u8, raw[open + 1 .. raw.len - 1], " \t\n\r\x0c");
                if (std.mem.findScalar(u8, inner, '\\') == null) try sources.append(arena, .{ .url = try arena.dupe(u8, inner) });
            },
            .function => {
                const is_url = tokenizer.eqlKeyword(raw, "url(");
                const is_local = tokenizer.eqlKeyword(raw, "local(");
                const first = r.next() orelse break;
                if (is_url and first.tag == .string) {
                    if (unquoted(r.textOf(first))) |name| try sources.append(arena, .{ .url = try arena.dupe(u8, name) });
                } else if (is_local) {
                    // A name quoted, or of identifiers.
                    if (first.tag == .string) {
                        if (unquoted(r.textOf(first))) |name| try sources.append(arena, .{ .local = try arena.dupe(u8, name) });
                    } else if (first.tag == .ident) {
                        var end = first.loc.end;
                        while (r.peek()) |more| {
                            if (more.tag != .ident) break;
                            r.index += 1;
                            end = more.loc.end;
                        }
                        try sources.append(arena, .{ .local = try arena.dupe(u8, r.source[first.loc.start..end]) });
                    }
                }
                // Past the closing parenthesis of this function, and of
                // any that follows before the next comma.
                var depth: usize = 1;
                while (depth != 0) {
                    const inside = r.next() orelse break;
                    switch (inside.tag) {
                        .function, .l_paren => depth += 1,
                        .r_paren => depth -= 1,
                        else => {},
                    }
                }
            },
            .comma => {},
            else => {
                // `format()` and `tech()` after a source come as
                // functions, which the case above passes over.
            },
        }
    }
    if (sources.items.len == 0) return null;
    return sources.items;
}

const testing = std.testing;

fn readerOf(source: [:0]const u8, tokens: []Token) Reader {
    var tokenizer_state: tokenizer.Tokenizer = .init(source);
    var len: u32 = 0;
    while (true) {
        const token = tokenizer_state.next();
        if (token.tag == .eof) break;
        tokens[len] = token;
        len += 1;
    }
    return .{ .tokens = tokens[0..len], .source = source, .index = 0, .end = len };
}

test readFamilies {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tokens: [64]Token = undefined;
    var r = readerOf("\"No Such\", Liberation   Serif, cursive, monospace", &tokens);
    var list: FamilyList = .{};
    try testing.expect(try readFamiliesInto(arena, &r, &list));
    try testing.expectEqual(4, list.len());
    try testing.expectEqualStrings("No Such", list.slice()[0].name);
    try testing.expectEqualStrings("Liberation Serif", list.slice()[1].name);
    try testing.expectEqualStrings("cursive", list.slice()[2].name);
    try testing.expectEqual(text.Family.mono, list.slice()[3].generic);
    try testing.expectEqual(text.Family.mono, list.family().generic());
    try testing.expectEqual(text.Family.list(list.slice()), list.family());
    // Case does not matter, and neither does how the names are written.
    var again = readerOf("'no such', liberation serif, CURSIVE, monospace", &tokens);
    var other: FamilyList = .{};
    try testing.expect(readFamilies(&again, &other));
    try testing.expectEqual(list.family(), other.family());
    // A quoted generic name is a name.
    var quoted = readerOf("\"serif\"", &tokens);
    try testing.expect(try readFamiliesInto(arena, &quoted, &other));
    try testing.expectEqualStrings("serif", other.slice()[0].name);
    var lone = readerOf("serif", &tokens);
    try testing.expect(readFamilies(&lone, &other));
    try testing.expectEqual(text.Family.serif, other.family());
    var broken = readerOf("Inter Serif 12px", &tokens);
    try testing.expect(!readFamilies(&broken, &other));
}

test "a list of families keeps every family a sheet names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Forty families, past what a list once kept, with more than 256
    // bytes of names, the last of them generic.
    var source: std.ArrayList(u8) = .empty;
    for (0..39) |index| try source.print(arena, "\"A Family Of A Long Name {d}\", ", .{index});
    try source.appendSlice(arena, "serif");
    const sentinel = try arena.dupeSentinel(u8, source.items, 0);
    const tokens = try arena.alloc(Token, 200);
    var r = readerOf(sentinel, tokens);
    var list: FamilyList = .{};
    try testing.expect(try readFamiliesInto(arena, &r, &list));
    try testing.expectEqual(40, list.slice().len);
    try testing.expectEqualStrings("A Family Of A Long Name 38", list.slice()[38].name);
    try testing.expectEqual(text.Family.serif, list.slice()[39].generic);
    // The list falls back to the generic family at its end, and a reader
    // that keeps nothing gets the same family.
    try testing.expectEqual(text.Family.serif, list.family().generic());
    var hashed = readerOf(sentinel, tokens);
    var only: FamilyList = .{};
    try testing.expect(readFamilies(&hashed, &only));
    try testing.expectEqual(list.family(), only.family());
    try testing.expectEqual(0, only.slice().len);
}

test "font-weight, font-style and font-width read as css-fonts-4 writes them" {
    var tokens: [16]Token = undefined;
    var r = readerOf("350", &tokens);
    try testing.expectEqual(text.Font.Weight.of(350), readWeight(&r).?.weight);
    r = readerOf("bolder", &tokens);
    try testing.expectEqual(WeightValue.bolder, readWeight(&r).?);
    r = readerOf("1001", &tokens);
    try testing.expectEqual(null, readWeight(&r));
    r = readerOf("oblique", &tokens);
    try testing.expectEqual(Slant{ .italic = true, .oblique = 14 }, readStyle(&r).?);
    r = readerOf("oblique -10deg", &tokens);
    try testing.expectEqual(Slant{ .italic = true, .oblique = -10 }, readStyle(&r).?);
    r = readerOf("semi-condensed", &tokens);
    try testing.expectEqual(text.Stretch.semi_condensed, readStretch(&r).?);
    r = readerOf("150%", &tokens);
    try testing.expectEqual(text.Stretch.extra_expanded, readStretch(&r).?);
}

test "the variants and the settings of a font read into their features" {
    var tokens: [32]Token = undefined;
    var r = readerOf("no-common-ligatures contextual", &tokens);
    try testing.expectEqual(Ligatures{ .common = .off, .contextual = .on }, readLigatures(&r).?);
    r = readerOf("common-ligatures no-common-ligatures", &tokens);
    try testing.expectEqual(null, readLigatures(&r));
    r = readerOf("tabular-nums oldstyle-nums slashed-zero", &tokens);
    try testing.expectEqual(Numeric{ .figures = .oldstyle, .spacing = .tabular, .slashed_zero = true }, readNumeric(&r).?);
    r = readerOf("\"liga\" off, \"ss01\", \"cv05\" 3", &tokens);
    const settings = readSettings(&r).?;
    try testing.expectEqual(3, settings.len);
    try testing.expectEqual(text.Setting{ .tag = "liga".*, .value = 0 }, settings.list[0]);
    try testing.expectEqual(text.Setting{ .tag = "ss01".*, .value = 1 }, settings.list[1]);
    try testing.expectEqual(text.Setting{ .tag = "cv05".*, .value = 3 }, settings.list[2]);
    r = readerOf("\"lig\" on", &tokens);
    try testing.expectEqual(null, readSettings(&r));
    r = readerOf("small-caps no-common-ligatures tabular-nums super", &tokens);
    try testing.expectEqual(Variants{ .caps = .small_caps, .ligatures = .{ .common = .off }, .numeric = .{ .spacing = .tabular }, .position = .super }, readVariants(&r).?);
    r = readerOf("weight style", &tokens);
    try testing.expectEqual(text.Synthesis{ .no_small_caps = true, .no_position = true }, readSynthesis(&r).?);
}

test find {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-face { font-family: "Face Test"; src: local("Missing Face"), url("Roboto-Subset.ttf") format("truetype"); font-weight: 300 700; font-style: italic; font-display: swap }
        \\@font-face { font-family: Broken; font-weight: bold }
        \\.a { font-family: "Face Test", Inter, sans-serif }
        \\.b { font-family: 'face test', INTER, sans-serif }
        \\.c { font-family: monospace }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &found);
    try testing.expectEqual(1, found.lists.items.len);
    try testing.expectEqual(3, found.lists.items[0].entries.len);
    try testing.expectEqual(1, found.rules.items.len);
    const rule = found.rules.items[0];
    try testing.expectEqualStrings("Face Test", rule.family);
    try testing.expectEqual(2, rule.sources.len);
    try testing.expectEqualStrings("Missing Face", rule.sources[0].local);
    try testing.expectEqualStrings("Roboto-Subset.ttf", rule.sources[1].url);
    try testing.expectEqual([2]text.Font.Weight{ .light, .bold }, rule.weight);
    try testing.expectEqual(text.FaceRule.Style.italic, rule.style);
}

test readFaceStyle {
    var tokens: [16]Token = undefined;
    var r = readerOf("oblique 16deg 10deg", &tokens);
    try testing.expectEqual(text.FaceRule.Style{ .oblique = .{ 10, 16 } }, readFaceStyle(&r).?);
    r = readerOf("oblique", &tokens);
    try testing.expectEqual(text.FaceRule.Style{ .oblique = .{ 14, 14 } }, readFaceStyle(&r).?);
    r = readerOf("italic", &tokens);
    try testing.expectEqual(text.FaceRule.Style.italic, readFaceStyle(&r).?);
    r = readerOf("oblique 100deg", &tokens);
    try testing.expectEqual(null, readFaceStyle(&r));
    r = readerOf("italic 10deg", &tokens);
    try testing.expectEqual(null, readFaceStyle(&r));
}
