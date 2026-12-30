//! What a sheet says of fonts, by css-fonts-4: the `font-*` properties, the
//! `font` shorthand (§2.7) and `@font-face` (§4). Each property's parser
//! returns null when the value does not read, and `find` walks a sheet once
//! for what a text stack must be told: each family list its declarations
//! name and each face its rules offer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../text.zig");
const Sheet = @import("Sheet.zig");
const css_color = @import("color.zig");
const css_values = @import("values.zig");
const properties = @import("properties.zig");
const query = @import("query.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Custom = css_values.Custom;
const Substitution = css_values.Substitution;
const eqlCustomName = css_values.eqlCustomName;
const Features = text.Features;

/// The tokens of one value, read in order past the whitespace between
/// them.
pub const Reader = struct {
    tokens: []const Token,
    source: []const u8,
    index: u32,
    end: u32,
    /// Set when a math function did not read because it waits for the font of
    /// an element.
    waits: bool = false,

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

    /// Reads past the delimiter `c` and returns true when it comes next.
    fn isDelim(r: *Reader, c: u8) bool {
        const token = r.peek() orelse return false;
        if (token.tag != .delim or r.textOf(token)[0] != c) return false;
        r.index += 1;
        return true;
    }

    /// Reads past one component value (css-syntax-3 §5.4.9) that can be a size
    /// or a line height: an identifier, a number, a percentage, a dimension, or
    /// a function with all it holds. Returns its tokens, or null with nothing
    /// read for any other token.
    fn component(r: *Reader) ?Sheet.Range {
        const first = r.peek() orelse return null;
        const start = r.index;
        switch (first.tag) {
            .ident, .number, .percentage, .dimension => {
                r.index += 1;
                return .{ .start = start, .end = r.index };
            },
            .function => {},
            else => return null,
        }
        var level: u32 = 0;
        r.index += 1;
        while (r.index < r.end) {
            const tag = r.tokens[r.index].tag;
            r.index += 1;
            switch (tag) {
                .function, .l_paren, .l_bracket, .l_brace => level += 1,
                .r_paren, .r_bracket, .r_brace => {
                    if (level == 0) return .{ .start = start, .end = r.index };
                    level -= 1;
                },
                else => {},
            }
        }
        // The end of the value closes what it left open.
        return .{ .start = start, .end = r.index };
    }

    /// The value that comes next where `accepts` takes it, one token or a math
    /// function, in its canonical unit, read past.
    fn numeric(r: *Reader, accepts: css_values.Accepts) ?f64 {
        var reader: css_values.Reader = .{ .tokens = r.tokens[0..r.end], .source = r.source, .index = r.index };
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parse(&reader, accepts, &table) orelse return null;
        const known = value.resolve(nodes[0..@min(table.len, nodes.len)], .{}, accepts) orelse {
            r.waits = true;
            return null;
        };
        r.index = @intCast(reader.index);
        return known.value;
    }

    /// A number that comes next, read past.
    fn number(r: *Reader) ?f64 {
        return r.numeric(.number);
    }

    /// An integer of 0 or more that comes next, a number or a math
    /// function, read past. A length in the function takes the initial font
    /// size, since a descriptor has no element.
    fn index32(r: *Reader) ?u32 {
        const accepts: css_values.Accepts = .{ .numbers = true, .integer = true, .min = 0 };
        const font: css_values.Font = .{ .size = query.Node.initial_font_size };
        var reader: css_values.Reader = .{ .tokens = r.tokens[0..r.end], .source = r.source, .index = r.index };
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parse(&reader, accepts, &table) orelse return null;
        const known = value.resolve(nodes[0..table.len], .{ .font = font, .root = font }, accepts) orelse return null;
        r.index = @intCast(reader.index);
        return std.math.lossyCast(u32, known.value);
    }

    /// A percentage that comes next, as its number, read past.
    fn percentage(r: *Reader) ?f64 {
        return r.numeric(.{ .percentages = .raw });
    }

    /// An angle from -90 to 90 degrees that comes next, in degrees, read past:
    /// a dimension, a math function, or a bare 0. That is the range of
    /// `oblique` (css-fonts-4 §2.3).
    fn slant(r: *Reader) ?f64 {
        const token = r.peek() orelse return null;
        if (token.tag == .number and tokenizer.numberValue(r.textOf(token)) == 0) {
            r.index += 1;
            return 0;
        }
        return r.numeric(.{ .dimension = .angle, .min = -90, .max = 90 });
    }
};

/// The quoted text of a string token, or null for one that holds an
/// escape, which only a copy could decode.
fn unquoted(raw: []const u8) ?[]const u8 {
    if (raw.len < 2 or raw[raw.len - 1] != raw[0] or std.mem.findScalar(u8, raw, '\\') != null) return null;
    return raw[1 .. raw.len - 1];
}

/// A list of families as `font-family` gives one: its family, which the
/// reader makes entry by entry, and its entries, which only a reader into an
/// arena keeps, so a reader that wants only the family allocates nothing.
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

/// The generic families that no stack serves, which are names that one may
/// find.
const unserved_generics = [_][]const u8{ "cursive", "fantasy", "math" };

/// Whether `word` is the keyword of a generic family, which no name of
/// several identifiers starts with.
fn isGeneric(word: []const u8) bool {
    for (generics) |entry| if (tokenizer.eqlKeyword(word, entry[0])) return true;
    for (unserved_generics) |name| if (tokenizer.eqlKeyword(word, name)) return true;
    return false;
}

/// Reads a list of families (css-fonts-4 §2.1) into `list`: names, quoted
/// or of identifiers, and generic families by their keywords, which only
/// unquoted name one (§2.1.1). Returns false when the list does not read: an
/// entry of no identifier and no string, a name that starts with a keyword,
/// or no comma between two entries. Keeps no entry, so it allocates nothing.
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
                const first_at = r.index - 1;
                var is_one = true;
                while (r.peek()) |token| {
                    if (token.tag != .ident) break;
                    r.index += 1;
                    is_one = false;
                }
                const word = r.textOf(first);
                const is_keyword = if (is_one) tokenizer.isReserved(word) else isGeneric(word);
                if (is_keyword) return false;
                // Typed, so that a list read in the compiler stays optional.
                const generic: ?text.Family = if (is_one) for (generics) |entry| {
                    if (tokenizer.eqlKeyword(word, entry[0])) break entry[1];
                } else null else null;
                if (generic) |found| {
                    list.builder.addGeneric(found);
                    if (arena) |kept| try list.entries.append(kept, .{ .generic = found });
                } else {
                    // The identifiers of a name with one space between each,
                    // each with its escapes decoded (css-syntax-3 §4.3.7),
                    // so that `font\62` names the family fontb.
                    var name: std.ArrayList(u8) = .empty;
                    var is_first = true;
                    for (r.tokens[first_at..r.index]) |token| {
                        if (token.tag != .ident) continue;
                        if (!is_first) list.builder.addNamePart(" ");
                        if (arena) |kept| {
                            if (!is_first) try name.append(kept, ' ');
                        }
                        is_first = false;
                        const part = r.textOf(token);
                        if (std.mem.findScalar(u8, part, '\\') == null) {
                            list.builder.addNamePart(part);
                            if (arena) |kept| try name.appendSlice(kept, part);
                            continue;
                        }
                        var code_points: tokenizer.CodePoints = .{ .raw = part };
                        while (code_points.next()) |code_point| {
                            var bytes: [4]u8 = undefined;
                            const len = std.unicode.utf8Encode(code_point, &bytes) catch unreachable;
                            list.builder.addNamePart(bytes[0..len]);
                            if (arena) |kept| try name.appendSlice(kept, bytes[0..len]);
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
    const value = r.numeric(.{ .numbers = true, .min = 1, .max = 1000 }) orelse return null;
    return .{ .weight = .of(@floatCast(value)) };
}

/// A slant as `font-style` (css-fonts-4 §2.3) gives it: upright, italic,
/// or oblique at an angle in degrees, 14 when the value names none.
pub const Slant = extern struct {
    italic: bool = false,
    oblique: i8 = 0,

    pub const normal: Slant = .{};

    /// The slant of `oblique` at `degrees`, to the nearest whole one within the
    /// 90 either way that CSS allows. That of 0 is upright.
    pub fn ofAngle(degrees: f32) Slant {
        const oblique: i8 = @intFromFloat(@round(std.math.clamp(degrees, -90, 90)));
        return .{ .italic = oblique != 0, .oblique = oblique };
    }

    /// Whether it is `italic`, which has no angle.
    pub fn isItalic(slant: Slant) bool {
        return slant.italic and slant.oblique == 0;
    }

    /// The angle of any other in degrees, 0 when upright.
    pub fn angle(slant: Slant) f32 {
        return @floatFromInt(slant.oblique);
    }
};

/// The angle `oblique` takes when it names none, as css-fonts-4 §2.3 says.
pub const default_oblique = 14;

pub fn readStyle(r: *Reader) ?Slant {
    if (r.isKeyword("normal")) return .normal;
    if (r.isKeyword("italic")) return .{ .italic = true };
    if (!r.isKeyword("oblique")) return null;
    const degrees = r.slant() orelse return if (r.waits) null else .{ .italic = true, .oblique = default_oblique };
    return .ofAngle(@floatCast(degrees));
}

/// Reads the descriptor `font-style` of `@font-face` (css-fonts-4
/// §4.6): `auto`, `normal`, `italic`, or `oblique` with the one or two angles of
/// the range it serves, 14deg when it names none. Null for a value that
/// does not read, or an angle past 90deg either way.
pub fn readFaceStyle(r: *Reader) ?text.FaceRule.Style {
    if (r.isKeyword("auto")) return if (r.isEnd()) .auto else null;
    if (r.isKeyword("normal")) return if (r.isEnd()) .normal else null;
    if (r.isKeyword("italic")) return if (r.isEnd()) .italic else null;
    if (!r.isKeyword("oblique")) return null;
    if (r.isEnd()) return .{ .oblique = .{ default_oblique, default_oblique } };
    const first = r.slant() orelse return null;
    const second = if (r.isEnd()) first else r.slant() orelse return null;
    if (!r.isEnd()) return null;
    const low: i8 = @intFromFloat(@round(@min(first, second)));
    const high: i8 = @intFromFloat(@round(@max(first, second)));
    return .{ .oblique = .{ low, high } };
}

/// The keywords of `font-width` (css-fonts-4 §2.4) past `normal`, which
/// with `normal` are all that `font` takes of it, `<font-width-css3>`
/// (§2.7).
const width_keywords = [_]struct { []const u8, text.Stretch }{
    .{ "ultra-condensed", .ultra_condensed }, .{ "extra-condensed", .extra_condensed }, .{ "condensed", .condensed },
    .{ "semi-condensed", .semi_condensed },   .{ "semi-expanded", .semi_expanded },     .{ "expanded", .expanded },
    .{ "extra-expanded", .extra_expanded },   .{ "ultra-expanded", .ultra_expanded },
};

/// A `font-width`, or `font-stretch` as css-fonts-4 §2.4 keeps its old
/// name: one of nine keywords or a percentage that is not negative.
pub fn readStretch(r: *Reader) ?text.Stretch {
    if (r.isKeyword("normal")) return .normal;
    if (r.keyword(text.Stretch, &width_keywords)) |stretch| return stretch;
    return .of(@floatCast(r.numeric(.{ .percentages = .raw, .min = 0 }) orelse return null));
}

/// A system font keyword, `<system-font-family-name>` of css-fonts-4
/// §2.1.3, which names the font of a part of the platform's interface.
/// Only `font` takes one, and only alone (§2.7).
pub const System = enum { caption, icon, menu, message_box, small_caption, status_bar };

const system_names = [_]struct { []const u8, System }{
    .{ "caption", .caption },         .{ "icon", .icon },                   .{ "menu", .menu },
    .{ "message-box", .message_box }, .{ "small-caption", .small_caption }, .{ "status-bar", .status_bar },
};

/// What css-fonts-4's `font` shorthand (§2.7) says, as `readShorthand`
/// reads it: a system font, which sets the font whole, or the parts
/// written before the families.
pub const Shorthand = union(enum) {
    system: System,
    parts: Parts,

    /// The parts before the families. A part left out is at its initial
    /// value, as one written `normal` is. The size and the line height are
    /// the tokens of one component value each, which the readers of
    /// `font-size` and `line-height` read, since a length can need what
    /// only a class or the cascade knows.
    pub const Parts = struct {
        style: Slant = .normal,
        /// `<font-variant-css2>`: `normal` or `small-caps`.
        caps: Features.Caps = .normal,
        weight: WeightValue = .{ .weight = .regular },
        /// `<font-width-css3>`, a keyword.
        stretch: text.Stretch = .normal,
        size: Sheet.Range,
        line_height: ?Sheet.Range = null,
    };
};

/// Reads `font` (css-fonts-4 §2.7) as far as its families:
///
///     [ [ <'font-style'> || <font-variant-css2> || <'font-weight'> ||
///     <font-width-css3> ]? <'font-size'> [ / <'line-height'> ]?
///     <'font-family'># ] | <system-font-family-name>
///
/// A system keyword reads alone, and the reader stands at the end. Any
/// other value leaves the reader at its first family. Null when the value
/// breaks the grammar before its families: a part given twice, more than
/// four parts with each `normal` one of them, no size, or no family after
/// the size. A part left out takes its default.
pub fn readShorthand(r: *Reader) ?Shorthand {
    var alone = r.*;
    if (alone.keyword(System, &system_names)) |system| if (alone.isEnd()) {
        r.* = alone;
        return .{ .system = system };
    };
    var parts: Shorthand.Parts = .{ .size = undefined };
    var said: struct { style: bool = false, caps: bool = false, weight: bool = false, stretch: bool = false } = .{};
    var count: u3 = 0;
    while (count < 4) : (count += 1) {
        // `normal` is the initial value of each part, so it sets nothing
        // and only counts.
        if (r.isKeyword("normal")) continue;
        // A part tries a copy, since a reader can move past what it then
        // refuses, as a weight past a number out of its range.
        var attempt = r.*;
        if (!said.style) if (readStyle(&attempt)) |slant| {
            r.* = attempt;
            parts.style = slant;
            said.style = true;
            continue;
        };
        if (!said.caps and r.isKeyword("small-caps")) {
            parts.caps = .small_caps;
            said.caps = true;
            continue;
        }
        attempt = r.*;
        if (!said.weight) if (readWeight(&attempt)) |weight| {
            r.* = attempt;
            parts.weight = weight;
            said.weight = true;
            continue;
        };
        if (!said.stretch) if (r.keyword(text.Stretch, &width_keywords)) |stretch| {
            parts.stretch = stretch;
            said.stretch = true;
            continue;
        };
        break;
    }
    parts.size = r.component() orelse return null;
    if (r.isDelim('/')) parts.line_height = r.component() orelse return null;
    if (r.isEnd()) return null;
    return .{ .parts = parts };
}

/// The features of `font-feature-settings` (css-fonts-4 §7.1), each a
/// tag of four characters and a value, as many as a sheet names, by the
/// hash of the list, which the window tells its text stack when it takes
/// the sheet. `normal` is the empty list.
pub const Settings = text.FeatureList;

/// Where a reader keeps the entries of a list of features it reads, for
/// the window to tell the stack, when it keeps them.
pub const Kept = struct {
    arena: Allocator,
    entries: *std.ArrayList(text.FeatureList.Entry),

    fn add(kept: ?Kept, entry: text.FeatureList.Entry) Allocator.Error!void {
        const into = kept orelse return;
        const copy: text.FeatureList.Entry = switch (entry) {
            .setting, .variation => entry,
            .alternate => |alternate| .{ .alternate = .{ .kind = alternate.kind, .name = try decodeName(into.arena, alternate.name) } },
        };
        try into.entries.append(into.arena, copy);
    }
};

/// A copy in `arena` of the name `raw`, an identifier as the tokenizer
/// found it, with its escapes decoded (css-syntax-3 §4.3.7), so that
/// `\41 lTw` is the name `AlTw` that an `@font-feature-values` rule
/// defines.
fn decodeName(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    if (std.mem.findScalar(u8, raw, '\\') == null) return arena.dupe(u8, raw);
    var name: std.ArrayList(u8) = .empty;
    var code_points: tokenizer.CodePoints = .{ .raw = raw };
    while (code_points.next()) |code_point| {
        var bytes: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(code_point, &bytes) catch unreachable;
        try name.appendSlice(arena, bytes[0..len]);
    }
    return name.items;
}

/// Reads `normal` or a list of features: a quoted tag of four characters
/// from U+20 to U+7E, then `on`, `off` or a whole number that is not
/// negative, 1 where it gives none. Keeps no entry, so it allocates
/// nothing.
pub fn readSettings(r: *Reader) ?Settings {
    return readSettingsKept(null, r) catch |err| switch (err) {
        // With nowhere to keep them nothing is allocated.
        error.OutOfMemory => unreachable,
    };
}

/// Reads a list of features as `readSettings` does, and keeps each entry
/// where `kept` says.
pub fn readSettingsKept(kept: ?Kept, r: *Reader) Allocator.Error!?Settings {
    return readTagged(kept, r, readSetting);
}

fn readSetting(r: *Reader) ?text.FeatureList.Entry {
    const tag = readTag(r) orelse return null;
    var value: u32 = 1;
    if (r.isKeyword("on")) {
        value = 1;
    } else if (r.isKeyword("off")) {
        value = 0;
    } else if (r.peek()) |next| if (next.tag == .number or next.tag == .function) {
        value = std.math.lossyCast(u32, r.numeric(.{ .numbers = true, .integer = true, .min = 0 }) orelse return null);
    };
    return .{ .setting = .{ .tag = tag, .value = value } };
}

/// The most tags that a list of features or of axes may name.
const max_tags = 512;

/// Reads `normal` or a list whose entries `readEntry` reads, and gives it by
/// tag, each tag once and as the list has it last, which is how it computes
/// (css-fonts-4 §8.2). Keeps each entry where `kept` says.
fn readTagged(kept: ?Kept, r: *Reader, comptime readEntry: fn (*Reader) ?text.FeatureList.Entry) Allocator.Error!?text.FeatureList {
    if (r.isKeyword("normal")) return .none;
    var buffer: [max_tags]text.FeatureList.Entry = undefined;
    var entries: std.ArrayList(text.FeatureList.Entry) = .initBuffer(&buffer);
    while (true) {
        const entry = readEntry(r) orelse return null;
        const at = std.sort.lowerBound(text.FeatureList.Entry, entries.items, entry, orderTags);
        if (at < entries.items.len and orderTags(entry, entries.items[at]) == .eq) {
            entries.items[at] = entry;
        } else entries.insertBounded(at, entry) catch return null;
        if (r.isEnd()) break;
        if (!r.isAtComma()) return null;
        r.index += 1;
    }
    for (entries.items) |entry| try Kept.add(kept, entry);
    return .of(entries.items);
}

fn orderTags(a: text.FeatureList.Entry, b: text.FeatureList.Entry) std.math.Order {
    return std.mem.order(u8, tagOf(&a), tagOf(&b));
}

fn tagOf(entry: *const text.FeatureList.Entry) []const u8 {
    return switch (entry.*) {
        .setting => |*setting| &setting.tag,
        .variation => |*variation| &variation.tag,
        .alternate => unreachable,
    };
}

/// An `<opentype-tag>` (css-fonts-4 §7.1): a string of four characters from
/// U+20 to U+7E.
fn readTag(r: *Reader) ?[4]u8 {
    const token = r.next() orelse return null;
    if (token.tag != .string) return null;
    const tag = unquoted(r.textOf(token)) orelse return null;
    if (tag.len != 4) return null;
    for (tag) |byte| if (byte < 0x20 or byte > 0x7e) return null;
    return tag[0..4].*;
}

/// What `font-variation-settings` (css-fonts-4 §8.2) sets: axes of a
/// variable font and their values, by the hash of the list, as `Settings`
/// names features.
pub const Variations = struct {
    list: text.FeatureList = .none,

    pub const normal: Variations = .{};
};

/// Reads `normal` or a list of axes, each a quoted tag of four characters
/// and a number. Keeps no entry, so it allocates nothing.
pub fn readVariations(r: *Reader) ?Variations {
    return readVariationsKept(null, r) catch |err| switch (err) {
        // With nowhere to keep them nothing is allocated.
        error.OutOfMemory => unreachable,
    };
}

/// Reads a list of axes as `readVariations` does, and keeps each entry
/// where `kept` says.
pub fn readVariationsKept(kept: ?Kept, r: *Reader) Allocator.Error!?Variations {
    return .{ .list = try readTagged(kept, r, readVariation) orelse return null };
}

fn readVariation(r: *Reader) ?text.FeatureList.Entry {
    const tag = readTag(r) orelse return null;
    return .{ .variation = .{ .tag = tag, .value = @floatCast(r.number() orelse return null) } };
}

/// What `font-variant-alternates` (css-fonts-4 §6.8) sets: the names its
/// functions give, as a list whose entries the face's family's
/// `@font-feature-values` turns into features, and `historical-forms`.
pub const Alternates = struct {
    list: text.FeatureList = .none,
    historical_forms: bool = false,

    pub const normal: Alternates = .{};
};

/// What a reader of `font-variant-alternates` has read so far: which of its
/// parts came, each of which may come once.
const AlternatesState = struct {
    historical_forms: bool = false,
    /// The token after each function that came.
    names: std.EnumMap(text.Alternate.Kind, u32) = .{},

    /// What came, with the functions in one order however they were written.
    /// Keeps each name where `kept` says.
    fn finish(state: *const AlternatesState, kept: ?Kept, r: *const Reader) Allocator.Error!Alternates {
        var builder: text.FeatureList.Builder = .{};
        var names = state.names;
        var functions = names.iterator();
        while (functions.next()) |function| {
            var inside = r.*;
            inside.index = function.value.*;
            while (inside.next()) |name| {
                const entry: text.FeatureList.Entry = .{ .alternate = .{ .kind = function.key, .name = r.textOf(name) } };
                builder.add(entry);
                try Kept.add(kept, entry);
                if (inside.next().?.tag != .comma) break;
            }
        }
        return .{ .list = builder.final(), .historical_forms = state.historical_forms };
    }
};

/// The functions of `font-variant-alternates`, and whether each takes a
/// list of names.
const alternate_functions = [_]struct { []const u8, text.Alternate.Kind, bool }{
    .{ "stylistic(", .stylistic, false },
    .{ "styleset(", .styleset, true },
    .{ "character-variant(", .character_variant, true },
    .{ "swash(", .swash, false },
    .{ "ornaments(", .ornaments, false },
    .{ "annotation(", .annotation, false },
};

/// Reads `normal` or the parts of `font-variant-alternates` in any order:
/// `historical-forms` and the functions, each once, a function with one
/// name, or with a list of names for `styleset()` and
/// `character-variant()`. Keeps no entry, so it allocates nothing.
pub fn readAlternates(r: *Reader) ?Alternates {
    return readAlternatesKept(null, r) catch |err| switch (err) {
        // With nowhere to keep them nothing is allocated.
        error.OutOfMemory => unreachable,
    };
}

/// Reads `font-variant-alternates` as `readAlternates` does, and keeps each
/// name of its functions where `kept` says.
pub fn readAlternatesKept(kept: ?Kept, r: *Reader) Allocator.Error!?Alternates {
    if (r.isKeyword("normal")) return if (r.isEnd()) .normal else null;
    var state: AlternatesState = .{};
    var read = false;
    while (!r.isEnd()) : (read = true) {
        if (!readAlternatePart(r, &state)) return null;
    }
    return if (read) try state.finish(kept, r) else null;
}

/// Reads one part of `font-variant-alternates` into `state`, and returns
/// whether one came next: `historical-forms` or one function, each of
/// which may come once. Reads nothing when none comes.
fn readAlternatePart(r: *Reader, state: *AlternatesState) bool {
    const start = r.index;
    if (r.isKeyword("historical-forms")) {
        if (state.historical_forms) {
            r.index = start;
            return false;
        }
        state.historical_forms = true;
        return true;
    }
    const token = r.peek() orelse return false;
    if (token.tag != .function) return false;
    const raw = r.textOf(token);
    const function = for (alternate_functions) |function| {
        if (tokenizer.eqlKeyword(raw, function[0])) break function;
    } else return false;
    if (state.names.contains(function[1])) return false;
    r.index += 1;
    const first = r.index;
    var names: usize = 0;
    while (true) {
        const name = r.next() orelse break;
        if (name.tag != .ident) break;
        names += 1;
        const after = r.next() orelse break;
        if (after.tag == .r_paren and (names == 1 or function[2])) {
            state.names.put(function[1], first);
            return true;
        }
        if (after.tag != .comma or !function[2]) break;
    }
    r.index = start;
    return false;
}

/// `font-variant-emoji` (css-fonts-4 §9.3).
pub fn readEmoji(r: *Reader) ?Features.Emoji {
    return r.keyword(Features.Emoji, &.{ .{ "normal", .normal }, .{ "text", .text }, .{ "emoji", .emoji }, .{ "unicode", .unicode } });
}

/// The palette that a `font-palette` (css-fonts-4 §9.1) names: a keyword, a
/// dashed name, or a `palette-mix()`. Keeps no part of a mix, so it allocates
/// nothing.
pub fn readPalette(r: *Reader) ?text.Palette {
    return readPaletteKept(null, r) catch |err| switch (err) {
        // With nowhere to keep them nothing is allocated.
        error.OutOfMemory => unreachable,
    };
}

/// Where a reader keeps each `palette-mix()` it reads, once each, those
/// inside another before it.
pub const KeptMixes = struct {
    arena: Allocator,
    mixes: *std.ArrayList(text.PaletteMix),

    fn add(kept: KeptMixes, mix: text.PaletteMix) Allocator.Error!void {
        for (kept.mixes.items) |held| if (held.palette() == mix.palette()) return;
        try kept.mixes.append(kept.arena, .{ .method = mix.method, .parts = try kept.arena.dupe(text.PaletteMix.Part, mix.parts) });
    }
};

/// Reads a palette as `readPalette` does, and keeps each mix where `kept`
/// says.
pub fn readPaletteKept(kept: ?KeptMixes, r: *Reader) Allocator.Error!?text.Palette {
    if (r.keyword(text.Palette, &.{ .{ "normal", .normal }, .{ "light", .light }, .{ "dark", .dark } })) |keyword| return keyword;
    const token = r.next() orelse return null;
    const raw = r.textOf(token);
    if (token.tag == .ident) return paletteOf(raw);
    if (token.tag != .function or !tokenizer.eqlKeyword(raw, "palette-mix(")) return null;
    var after: css_values.Reader = .{ .tokens = r.tokens[r.index..r.end], .source = r.source };
    const method = css_color.readMethod(&after) orelse return null;
    r.index += @intCast(after.index);
    var parts: [css_color.max_mix_items]text.PaletteMix.Part = undefined;
    var len: usize = 0;
    var specified: f64 = 0;
    var omitted: usize = 0;
    while (true) {
        if (len == parts.len) return null;
        const before = r.percentage();
        const palette = try readPaletteKept(kept, r) orelse return null;
        const percentage = before orelse r.percentage();
        if (percentage) |share| {
            if (share < 0 or share > 100) return null;
            specified += share;
        } else omitted += 1;
        parts[len] = .{ .palette = palette, .percentage = percentage };
        len += 1;
        if (!r.isAtComma()) break;
        r.index += 1;
    }
    // The end of the value closes what it left open.
    if (r.next()) |close| if (close.tag != .r_paren) return null;
    const rest = css_color.shareOfRest(specified, omitted);
    for (parts[0..len]) |*part| part.percentage = part.percentage orelse rest;
    const mix: text.PaletteMix = .{ .method = method, .parts = parts[0..len] };
    if (kept) |into| try into.add(mix);
    return mix.palette();
}

/// The palette of the dashed name `raw`, with its escapes decoded, or null for
/// a name that starts with no two dashes.
fn paletteOf(raw: []const u8) ?text.Palette {
    if (std.mem.findScalar(u8, raw, '\\') == null) return if (std.mem.startsWith(u8, raw, "--")) .named(raw) else null;
    var buffer: [1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const name = decodeName(fixed.allocator(), raw) catch return null;
    return if (std.mem.startsWith(u8, name, "--")) .named(name) else null;
}

/// `font-language-override` (css-fonts-4): `normal`, or a string of one
/// to four ASCII characters that names an OpenType language system.
pub fn readLanguageOverride(r: *Reader) ?text.LanguageSystem {
    if (r.isKeyword("normal")) return .normal;
    const token = r.next() orelse return null;
    if (token.tag != .string) return null;
    return .of(unquoted(r.textOf(token)) orelse return null);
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

/// The value of a longhand of `font-synthesis` (css-fonts-4 §2.8): whether a
/// font may have a face of its kind made up for it.
pub const Synthesis = enum(u2) {
    auto,
    none,
    /// A value of `font-synthesis-style` alone (§2.8.2).
    oblique_only,

    /// `none` where `is_off`, and else `auto`.
    pub fn of(is_off: bool) Synthesis {
        return if (is_off) .none else .auto;
    }

    /// The value of `font-synthesis-style` that `synthesis` holds.
    pub fn ofStyle(synthesis: text.Synthesis) Synthesis {
        return if (synthesis.oblique_only) .oblique_only else .of(synthesis.no_style);
    }

    /// Reads the value, or returns null where `r` holds another.
    pub fn read(r: *Reader) ?Synthesis {
        return r.keyword(Synthesis, &.{ .{ "auto", .auto }, .{ "none", .none } });
    }

    /// Reads the value of `font-synthesis-style`, or returns null where `r`
    /// holds another.
    pub fn readStyle(r: *Reader) ?Synthesis {
        return r.keyword(Synthesis, &.{ .{ "auto", .auto }, .{ "none", .none }, .{ "oblique-only", .oblique_only } });
    }
};

/// `font-synthesis` (css-fonts-4 §2.8): `none`, or the kinds of face a
/// font may have made up for it, each true in `text.Synthesis` where the
/// value leaves it out.
pub fn readSynthesis(r: *Reader) ?text.Synthesis {
    if (r.isKeyword("none")) return .{ .no_weight = true, .no_style = true, .no_small_caps = true, .no_position = true };
    var named: struct { weight: bool = false, style: bool = false, small_caps: bool = false, position: bool = false } = .{};
    var is_oblique_only = false;
    var read = false;
    while (!r.isEnd()) : (read = true) {
        const slot: *bool = if (r.isKeyword("weight")) &named.weight else if (r.isKeyword("style")) &named.style else if (r.isKeyword("oblique-only")) slot: {
            is_oblique_only = true;
            break :slot &named.style;
        } else if (r.isKeyword("small-caps")) &named.small_caps else if (r.isKeyword("position")) &named.position else return null;
        if (slot.*) return null;
        slot.* = true;
    }
    if (!read) return null;
    return .{ .no_weight = !named.weight, .no_style = !named.style, .no_small_caps = !named.small_caps, .no_position = !named.position, .oblique_only = is_oblique_only };
}

/// The longhands of the `font-variant` shorthand (css-fonts-4 §6.11).
pub const Variants = struct {
    ligatures: Ligatures = .normal,
    caps: Features.Caps = .normal,
    alternates: Alternates = .normal,
    numeric: Numeric = .normal,
    east_asian: EastAsian = .normal,
    position: Features.Position = .normal,
    emoji: Features.Emoji = .normal,
};

/// Reads `font-variant`: `normal`, `none`, which sets the ligatures to
/// `none` and the rest to `normal`, or the parts of its longhands in any
/// order, each longhand it leaves out at `normal`. Keeps no entry of its
/// alternates, so it allocates nothing.
pub fn readVariants(r: *Reader) ?Variants {
    return readVariantsKept(null, r) catch |err| switch (err) {
        // With nowhere to keep them nothing is allocated.
        error.OutOfMemory => unreachable,
    };
}

/// Reads `font-variant` as `readVariants` does, and keeps each name of the
/// functions of its alternates where `kept` says.
pub fn readVariantsKept(kept: ?Kept, r: *Reader) Allocator.Error!?Variants {
    if (r.isKeyword("normal")) return .{};
    if (r.isKeyword("none")) return .{ .ligatures = .none };
    var variants: Variants = .{};
    var alternates: AlternatesState = .{};
    var read = false;
    while (r.peek()) |token| : (read = true) {
        _ = token;
        // A function of the alternates spans several tokens.
        if (readAlternatePart(r, &alternates)) continue;
        // Each other part is one keyword of one longhand, so a reader of
        // one keyword of each longhand takes it.
        const start = r.index;
        var one: Reader = .{ .tokens = r.tokens, .source = r.source, .index = start, .end = @min(r.end, start + 1) };
        if (readLigatureKeyword(&one, &variants.ligatures)) |is_new| {
            if (!is_new) return null;
        } else if (readCaps(&one)) |caps| {
            if (caps == .normal or variants.caps != .normal) return null;
            variants.caps = caps;
        } else if (readNumericKeyword(&one, &variants.numeric)) |is_new| {
            if (!is_new) return null;
        } else if (readEastAsianKeyword(&one, &variants.east_asian)) |is_new| {
            if (!is_new) return null;
        } else if (readPosition(&one)) |position| {
            if (position == .normal or variants.position != .normal) return null;
            variants.position = position;
        } else if (readEmoji(&one)) |emoji| {
            if (emoji == .normal or variants.emoji != .normal) return null;
            variants.emoji = emoji;
        } else return null;
        r.index = start + 1;
    }
    if (!read) return null;
    variants.alternates = try alternates.finish(kept, r);
    return variants;
}

/// Reads one keyword of `font-variant-ligatures` other than `normal` and
/// `none` into `ligatures`, and returns whether its group had none yet, or
/// null for any other keyword.
fn readLigatureKeyword(r: *Reader, ligatures: *Ligatures) ?bool {
    const read = readLigatures(r) orelse return null;
    if (std.meta.eql(read, Ligatures.none)) return null;
    return addGroup(Ligatures, ligatures, read);
}

fn readNumericKeyword(r: *Reader, numeric: *Numeric) ?bool {
    return addGroup(Numeric, numeric, readNumeric(r) orelse return null);
}

fn readEastAsianKeyword(r: *Reader, east_asian: *EastAsian) ?bool {
    return addGroup(EastAsian, east_asian, readEastAsian(r) orelse return null);
}

/// Sets in `groups` the one group that `read` sets, and returns whether it had
/// none yet, or null where `read` sets none.
fn addGroup(comptime Groups: type, groups: *Groups, read: Groups) ?bool {
    const normal: Groups = .normal;
    inline for (@typeInfo(Groups).@"struct".field_names) |name| {
        if (@field(read, name) != @field(normal, name)) {
            const is_new = @field(groups, name) == @field(normal, name);
            @field(groups, name) = @field(read, name);
            return is_new;
        }
    }
    return null;
}

/// What a sheet tells a text stack: each family list its declarations
/// name, each face its `@font-face` rules offer, each list of features its
/// declarations name, and each name its `@font-feature-values` rules give
/// values, with names that point into the sheet's source or into `arena`.
pub const Found = struct {
    arena: std.heap.ArenaAllocator,
    lists: std.ArrayList(List) = .empty,
    rules: std.ArrayList(text.FaceRule) = .empty,
    /// For each of `rules`, the place of its `@font-face` among the
    /// sheet's rules, by which a reader finds the group rules around it:
    /// a face inside `@supports` or `@media` is offered only while the
    /// condition holds (css-conditional-3 §2).
    places: std.ArrayList(u32) = .empty,
    feature_lists: std.ArrayList(Listed) = .empty,
    feature_values: std.ArrayList(text.FeatureValues) = .empty,
    /// The palettes of the `@font-palette-values` rules, in order, one for
    /// each family that a rule names, and the place of each one's rule.
    palettes: std.ArrayList(text.PaletteValues) = .empty,
    palette_places: std.ArrayList(u32) = .empty,
    mixes: std.ArrayList(text.PaletteMix) = .empty,

    /// One list of families, by the family a text holds for it.
    pub const List = struct {
        family: text.Family,
        entries: []const text.Family.Entry,
    };

    /// One list of features, by the list a text's variant holds for it.
    pub const Listed = struct {
        list: text.FeatureList,
        entries: []const text.FeatureList.Entry,
    };

    pub fn init(gpa: Allocator) Found {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(found: *Found) void {
        found.arena.deinit();
        found.* = undefined;
    }

    /// Forgets what was found and keeps the room for more.
    pub fn reset(found: *Found) void {
        _ = found.arena.reset(.retain_capacity);
        found.* = .{ .arena = found.arena };
    }

    /// How many lists and mixes the declarations named.
    pub fn nameCount(found: *const Found) usize {
        return found.lists.items.len + found.feature_lists.items.len + found.mixes.items.len;
    }
};

/// Finds in `sheet` each list that a `font-family` or `font` declaration
/// names, once for each family, each face of an `@font-face` rule whose family and
/// sources read, in order, each list of features or axes that
/// `font-feature-settings`, `font-variation-settings`,
/// `font-variant-alternates` or `font-variant` names, once for each list, each
/// name of an `@font-feature-values` rule for each family it names, and each
/// palette of an `@font-palette-values` rule or a `palette-mix()`. A list of
/// one generic family needs no telling, and neither does an empty list of
/// features. A list of families that a `var()` gives is found as
/// `findSubstituted` says. The rules that name values and palettes are found
/// in the order of `layers`, the place of each rule's layer, or empty for a
/// sheet of none, so that a later layer's goes over an earlier's
/// (css-cascade-5 §6.4.3).
pub fn find(sheet: *const Sheet, layers: []const u32, found: *Found) Allocator.Error!void {
    const arena = found.arena.allocator();
    var named: std.ArrayList(u32) = .empty;
    var has_substituted = false;
    for (sheet.rules, 0..) |rule, index| {
        if (rule.kind == .at) switch (rule.at) {
            .font_face => {
                if (try faceOf(arena, sheet, rule, &found.feature_lists)) |face| {
                    try found.rules.append(arena, face);
                    try found.places.append(arena, @intCast(index));
                }
                continue;
            },
            .font_feature_values, .font_palette_values => {
                try named.append(arena, @intCast(index));
                continue;
            },
            .stylistic, .historical_forms, .styleset, .character_variant, .swash, .ornaments, .annotation => continue,
            else => {},
        };
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
            var value: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = declaration.value.start, .end = declaration.value.end };
            // The parser named each property, so a sheet of no font pays
            // no comparison of names here.
            if (declaration.property != comptime properties.lookup("font-family").?) {
                if (declaration.property != comptime properties.lookup("font").?) {
                    if (declaration.property == comptime properties.lookup("font-palette").?) {
                        _ = try readPaletteKept(.{ .arena = arena, .mixes = &found.mixes }, &value);
                        continue;
                    }
                    try findFeatures(arena, sheet.propertyName(declaration), value, &found.feature_lists);
                    continue;
                }
                // The families of `font` follow its other parts, and a
                // system font names none of a sheet's.
                const shorthand = readShorthand(&value) orelse {
                    has_substituted = has_substituted or holdsVar(sheet, declaration);
                    continue;
                };
                if (shorthand == .system) continue;
            }
            if (!try findFamilies(arena, value, &found.lists)) has_substituted = has_substituted or holdsVar(sheet, declaration);
        }
    }
    if (has_substituted) try findSubstituted(sheet, found);
    if (layers.len != 0) std.mem.sort(u32, named.items, layers, isInEarlierLayer);
    for (named.items) |index| {
        const rule = sheet.rules[index];
        if (rule.at == .font_feature_values) {
            try findFeatureValues(arena, sheet, index, &found.feature_values);
            continue;
        }
        try findPalette(arena, sheet, rule, &found.palettes);
        try found.palette_places.appendNTimes(arena, index, found.palettes.items.len - found.palette_places.items.len);
    }
}

fn isInEarlierLayer(layers: []const u32, a: u32, b: u32) bool {
    return layers[a] < layers[b];
}

/// Adds to `lists` the list of families that `value` reads as, unless they
/// hold it, and returns whether it reads as one.
fn findFamilies(arena: Allocator, value: Reader, lists: *std.ArrayList(Found.List)) Allocator.Error!bool {
    var r = value;
    var list: FamilyList = .{};
    if (!readFamilies(&r, &list)) return false;
    const family = list.family();
    if (!family.isList()) return true;
    for (lists.items) |held| if (held.family == family) return true;
    r = value;
    _ = try readFamiliesInto(arena, &r, &list);
    try lists.append(arena, .{ .family = family, .entries = list.slice() });
    return true;
}

fn holdsVar(sheet: *const Sheet, declaration: Sheet.Declaration) bool {
    return css_values.hasVar(sheet.tokens[declaration.value.start..declaration.value.end], sheet.source);
}

/// Adds to `found` the lists that each `font-family` and `font` of `sheet`
/// with a substitution function comes to over the custom properties the
/// sheet declares, so that a text stack knows them before an element asks. Of
/// a property declared more than once, as themes do, each value is taken in
/// turn with the last of every other. A list that only an element's place
/// gives is left for the cascade to find.
noinline fn findSubstituted(sheet: *const Sheet, found: *Found) Allocator.Error!void {
    const arena = found.arena.allocator();
    var customs: std.ArrayList(Custom) = .empty;
    for (sheet.declarations) |declaration| {
        const name = sheet.propertyName(declaration);
        if (!std.mem.startsWith(u8, name, "--")) continue;
        try customs.append(arena, .{ .name = name, .value = sheet.tokens[declaration.value.start..declaration.value.end] });
    }
    const count = customs.items.len;
    // Room for the value that is taken in turn, which wins as the last.
    try customs.append(arena, .{ .name = "", .value = null });
    const read = try arena.alloc(Substitution.Memo, count);
    const memo = try arena.alloc(Substitution.Memo, count + 1);
    const buffer = try arena.alloc(Token, 1024);
    for (sheet.declarations) |declaration| {
        if (declaration.property != comptime properties.lookup("font-family").?) {
            if (declaration.property != comptime properties.lookup("font").?) continue;
        }
        if (!holdsVar(sheet, declaration)) continue;
        try findSubstitutedIn(sheet, declaration, customs.items[0..count], read, buffer, found);
        for (customs.items[0..count], read, 0..) |custom, state, last| {
            if (state.state == .unvisited) continue;
            for (customs.items[0..last]) |earlier| {
                if (!eqlCustomName(earlier.name, custom.name)) continue;
                customs.items[count] = earlier;
                try findSubstitutedIn(sheet, declaration, customs.items, memo, buffer, found);
            }
        }
    }
}

/// Adds to `found` the list that `declaration` comes to with the custom
/// properties `customs`, if any, and marks in `memo` those it read.
fn findSubstitutedIn(sheet: *const Sheet, declaration: Sheet.Declaration, customs: []const Custom, memo: []Substitution.Memo, buffer: []Token, found: *Found) Allocator.Error!void {
    @memset(memo, .{});
    var substitution: Substitution = .{ .source = sheet.source, .properties = customs, .memo = memo, .buffer = buffer };
    const tokens = switch (substitution.substitute(sheet.tokens[declaration.value.start..declaration.value.end])) {
        .tokens => |tokens| tokens,
        .invalid, .context => return,
    };
    var value: Reader = .{ .tokens = tokens, .source = sheet.source, .index = 0, .end = @intCast(tokens.len) };
    if (declaration.property == comptime properties.lookup("font").?) {
        const shorthand = readShorthand(&value) orelse return;
        if (shorthand == .system) return;
    }
    _ = try findFamilies(found.arena.allocator(), value, &found.lists);
}

/// Adds to `lists` the list of features a declaration of `property` with
/// `value` names, unless it holds it already: the settings of
/// `font-feature-settings` or `font-variation-settings`, or the functions of
/// the alternates of `font-variant-alternates` or `font-variant`.
fn findFeatures(arena: Allocator, property: []const u8, value: Reader, lists: *std.ArrayList(Found.Listed)) Allocator.Error!void {
    const Kind = enum { settings, variations, alternates, variant };
    const kind: Kind = if (tokenizer.eqlKeyword(property, "font-feature-settings"))
        .settings
    else if (tokenizer.eqlKeyword(property, "font-variation-settings"))
        .variations
    else if (tokenizer.eqlKeyword(property, "font-variant-alternates"))
        .alternates
    else if (tokenizer.eqlKeyword(property, "font-variant"))
        .variant
    else
        return;
    var entries: std.ArrayList(text.FeatureList.Entry) = .empty;
    const list: text.FeatureList = for (0..2) |pass| {
        // The first pass names the list, and the second, for a list not
        // held, keeps its entries.
        const kept: ?Kept = if (pass == 0) null else .{ .arena = arena, .entries = &entries };
        var r = value;
        const list: text.FeatureList = switch (kind) {
            .settings => try readSettingsKept(kept, &r) orelse return,
            .variations => (try readVariationsKept(kept, &r) orelse return).list,
            .alternates => (try readAlternatesKept(kept, &r) orelse return).list,
            .variant => (try readVariantsKept(kept, &r) orelse return).alternates.list,
        };
        if (list == .none) return;
        if (pass == 1) break list;
        for (lists.items) |held| if (held.list == list) return;
    } else unreachable;
    try lists.append(arena, .{ .list = list, .entries = entries.items });
}

/// The list of features that `value` names as `font-feature-settings`
/// writes one, added to `lists` unless they hold it, or null for a value
/// that does not read. Kept apart from `findFeatures` so that one stays
/// inline in `find`, its only caller.
fn findSettings(arena: Allocator, value: Reader, lists: *std.ArrayList(Found.Listed)) Allocator.Error!?text.FeatureList {
    var probe = value;
    const list = readSettings(&probe) orelse return null;
    if (list == .none) return list;
    for (lists.items) |held| if (held.list == list) return list;
    var entries: std.ArrayList(text.FeatureList.Entry) = .empty;
    var r = value;
    _ = try readSettingsKept(.{ .arena = arena, .entries = &entries }, &r);
    try lists.append(arena, .{ .list = list, .entries = entries.items });
    return list;
}

/// Adds to `values` each name that the blocks of the `@font-feature-values`
/// rule at `index` of `sheet`'s rules give (css-fonts-4 §6.9.1), once for
/// each family its prelude names. A name that `values` holds for the same
/// family and kind of block takes the later values, as §6.9.1 uses the
/// last one defined in the document. A declaration whose count of values
/// its block does not allow is passed over: one for `@stylistic`,
/// `@swash`, `@ornaments` and `@annotation`, one or two for
/// `@character-variant`, and one or more for `@styleset`.
fn findFeatureValues(arena: Allocator, sheet: *const Sheet, index: usize, values: *std.ArrayList(text.FeatureValues)) Allocator.Error!void {
    const rule = sheet.rules[index];
    var prelude: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = rule.prelude.start, .end = rule.prelude.end };
    var families: FamilyList = .{};
    if (!try readFamiliesInto(arena, &prelude, &families)) return;
    for (sheet.rules[index + 1 .. rule.end]) |block| {
        if (block.kind != .at) continue;
        const kind: text.Alternate.Kind = switch (block.at) {
            .stylistic => .stylistic,
            .styleset => .styleset,
            .character_variant => .character_variant,
            .swash => .swash,
            .ornaments => .ornaments,
            .annotation => .annotation,
            else => continue,
        };
        for (sheet.declarations[block.declarations.start..block.declarations.end]) |declaration| {
            var r: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = declaration.value.start, .end = declaration.value.end };
            var numbers: std.ArrayList(u32) = .empty;
            const is_whole = while (!r.isEnd()) {
                const number = r.number() orelse break false;
                if (number < 0 or number != @floor(number)) break false;
                try numbers.append(arena, std.math.lossyCast(u32, number));
            } else true;
            if (!is_whole) continue;
            const count = numbers.items.len;
            const allowed = switch (kind) {
                .styleset => count >= 1,
                .character_variant => count == 1 or count == 2,
                else => count == 1,
            };
            if (!allowed) continue;
            const raw_name = sheet.propertyName(declaration);
            const name = if (std.mem.findScalar(u8, raw_name, '\\') == null) raw_name else try decodeName(arena, raw_name);
            for (families.slice()) |entry| switch (entry) {
                .name => |family| {
                    for (values.items) |*held| {
                        if (held.kind == kind and std.mem.eql(u8, held.name, name) and std.ascii.eqlIgnoreCase(held.family, family)) {
                            held.values = numbers.items;
                            break;
                        }
                    } else try values.append(arena, .{ .family = family, .kind = kind, .name = name, .values = numbers.items });
                },
                .generic => {},
            };
        }
    }
}

/// Adds to `palettes` the palette that `rule`, an `@font-palette-values`,
/// defines for each family it names (css-fonts-4 §9.2), or nothing for a rule
/// whose name or family does not read. A generic family makes the family
/// unreadable, and so does a color that is not absolute the overrides.
fn findPalette(arena: Allocator, sheet: *const Sheet, rule: Sheet.Rule, palettes: *std.ArrayList(text.PaletteValues)) Allocator.Error!void {
    var prelude: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = rule.prelude.start, .end = rule.prelude.end };
    const name = prelude.next() orelse return;
    if (name.tag != .ident or !prelude.isEnd()) return;
    const palette = paletteOf(prelude.textOf(name)) orelse return;
    var families: FamilyList = .{};
    var made: text.PaletteValues = .{ .palette = palette, .family = "" };
    for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
        var r: Reader = .{ .tokens = sheet.tokens, .source = sheet.source, .index = declaration.value.start, .end = declaration.value.end };
        const descriptor = sheet.propertyName(declaration);
        if (tokenizer.eqlKeyword(descriptor, "font-family")) {
            var read: FamilyList = .{};
            if (!try readFamiliesInto(arena, &r, &read)) continue;
            for (read.slice()) |entry| {
                if (entry == .generic) break;
            } else families = read;
        } else if (tokenizer.eqlKeyword(descriptor, "base-palette")) {
            const base: text.PaletteValues.Base = if (r.isKeyword("light")) .light else if (r.isKeyword("dark")) .dark else .{ .index = r.index32() orelse continue };
            if (r.isEnd()) made.base = base;
        } else if (tokenizer.eqlKeyword(descriptor, "override-colors")) {
            made.overrides = try readOverrides(arena, &r) orelse continue;
        }
    }
    for (families.slice()) |entry| {
        made.family = entry.name;
        try palettes.append(arena, made);
    }
}

/// Reads `override-colors` (css-fonts-4 §9.2.3): an index and an absolute
/// color, and more after commas.
fn readOverrides(arena: Allocator, r: *Reader) Allocator.Error!?[]const text.PaletteValues.Override {
    var overrides: std.ArrayList(text.PaletteValues.Override) = .empty;
    while (true) {
        const index = r.index32() orelse return null;
        var after: css_values.Reader = .{ .tokens = r.tokens[r.index..r.end], .source = r.source };
        const read = css_color.parseColor(&after, .{}) orelse return null;
        r.index += @intCast(after.index);
        try overrides.append(arena, .{ .index = index, .color = read });
        if (r.isEnd()) return overrides.items;
        if (!r.isAtComma()) return null;
        r.index += 1;
    }
}

/// The face an `@font-face` rule offers (css-fonts-4 §4), or null when its
/// `font-family` or its `src` does not read. A descriptor that does not
/// read keeps its initial value, as a `unicode-range` that does not read
/// leaves the face every character. `font-display` decides only how long a
/// font that loads waits to show, and every source here is present, so it
/// changes nothing (§4.9).
fn faceOf(arena: Allocator, sheet: *const Sheet, rule: Sheet.Rule, lists: *std.ArrayList(Found.Listed)) Allocator.Error!?text.FaceRule {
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
            if (r.isKeyword("auto")) {
                if (r.isEnd()) face.weight = null;
                continue;
            }
            const low = readWeight(&r) orelse continue;
            const high = if (r.isEnd()) low else readWeight(&r) orelse continue;
            if (low != .weight or high != .weight or !r.isEnd()) continue;
            const lighter = @min(low.weight.number(), high.weight.number());
            const heavier = @max(low.weight.number(), high.weight.number());
            face.weight = .{ .of(lighter), .of(heavier) };
        } else if (tokenizer.eqlKeyword(name, "font-style")) {
            face.style = readFaceStyle(&r) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "font-stretch") or tokenizer.eqlKeyword(name, "font-width")) {
            if (r.isKeyword("auto")) {
                if (r.isEnd()) face.stretch = null;
                continue;
            }
            const first = readStretch(&r) orelse continue;
            const second = if (r.isEnd()) first else readStretch(&r) orelse continue;
            if (!r.isEnd()) continue;
            const is_ordered = @backingInt(first) <= @backingInt(second);
            face.stretch = if (is_ordered) .{ first, second } else .{ second, first };
        } else if (tokenizer.eqlKeyword(name, "unicode-range")) {
            face.ranges = try readRanges(arena, &r) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "font-feature-settings")) {
            // The descriptor reads as the property does (§4.8), and its
            // list goes to the stack with those the properties name.
            face.features = try findSettings(arena, r, lists) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "font-variation-settings")) {
            var probe = r;
            const variations = readVariations(&probe) orelse continue;
            try findFeatures(arena, name, r, lists);
            face.variations = variations.list;
        } else if (tokenizer.eqlKeyword(name, "size-adjust")) {
            const percent = r.percentage() orelse continue;
            if (percent >= 0 and r.isEnd()) face.size_adjust = @floatCast(percent / 100);
        } else if (tokenizer.eqlKeyword(name, "ascent-override")) {
            face.overrides.ascent = readOverride(&r) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "descent-override")) {
            face.overrides.descent = readOverride(&r) orelse continue;
        } else if (tokenizer.eqlKeyword(name, "line-gap-override")) {
            face.overrides.line_gap = readOverride(&r) orelse continue;
        }
    }
    if (!has_family or face.sources.len == 0) return null;
    return face;
}

/// Reads `ascent-override`, `descent-override` or `line-gap-override`
/// (css-fonts-5 §4.5): a share of the size, or null for `normal`, along each
/// axis, of which horizontal text reads the first. Null for a value that does
/// not read.
fn readOverride(r: *Reader) ??f32 {
    var shares: [2]?f32 = undefined;
    for (&shares, 0..) |*share, i| {
        if (i != 0 and r.isEnd()) break;
        if (r.isKeyword("normal")) {
            share.* = null;
            continue;
        }
        const percent = r.percentage() orelse return null;
        if (percent < 0) return null;
        share.* = @floatCast(percent / 100);
    }
    return if (r.isEnd()) shares[0] else null;
}

/// Reads the descriptor `unicode-range` of `@font-face` (css-fonts-4
/// §4.5): one or more ranges with a comma between each, a single code
/// point as `U+26`, an interval as `U+0-7F`, or a wildcard range as
/// `U+4??`, in the order written, kept in `arena`. Null when the value
/// does not read: no range, a token that is none, no comma between two, or
/// a range that ends past U+10FFFF or before it starts, which css-syntax-3
/// §7.1 makes no range at all. The parser has the tokenizer make a
/// `unicode_range` token only in the value of this descriptor.
pub fn readRanges(arena: Allocator, r: *Reader) Allocator.Error!?[]const text.FaceRule.Range {
    var ranges: std.ArrayList(text.FaceRule.Range) = .empty;
    while (true) {
        const token = r.next() orelse return null;
        if (token.tag != .unicode_range) return null;
        const range = tokenizer.unicodeRange(r.textOf(token));
        if (range.end > text.FaceRule.Range.max or range.start > range.end) return null;
        try ranges.append(arena, .{ .first = @intCast(range.start), .last = @intCast(range.end) });
        if (r.isEnd()) return ranges.items;
        if (!r.isAtComma()) return null;
        r.index += 1;
    }
}

/// Reads the list of `src` (css-fonts-4 §4.3): each `local()` with the
/// full or PostScript name of an installed face, and each `url()`, whose
/// file the app hands over by that name, with the metadata of its
/// `integrity()` and what follows it, `format()` and `tech()`, passed
/// over. Null when no source reads.
fn readSources(arena: Allocator, r: *Reader) Allocator.Error!?[]const text.FaceRule.Source {
    var sources: std.ArrayList(text.FaceRule.Source) = .empty;
    while (r.next()) |token| {
        const raw = r.textOf(token);
        switch (token.tag) {
            .url => {
                const open = std.mem.findScalar(u8, raw, '(') orelse continue;
                const inner = std.mem.trim(u8, raw[open + 1 .. raw.len - 1], " \t\n\r\x0c");
                if (std.mem.findScalar(u8, inner, '\\') == null) try sources.append(arena, .{ .url = .{ .name = try arena.dupe(u8, inner) } });
            },
            .function => {
                const is_url = tokenizer.eqlKeyword(raw, "url(");
                const is_local = tokenizer.eqlKeyword(raw, "local(");
                const first = r.next() orelse break;
                // The name of a `url()` that quotes one, kept until its
                // modifiers are read.
                var url_name: ?[]const u8 = null;
                var integrity: ?[]const u8 = "";
                if (is_url and first.tag == .string) {
                    url_name = unquoted(r.textOf(first));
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
                // any that follows before the next comma. Of the modifiers
                // of a `url()` (css-values-5 §4.1.1), `integrity()` holds
                // the metadata its file must match.
                var depth: usize = 1;
                while (depth != 0) {
                    const inside = r.next() orelse break;
                    switch (inside.tag) {
                        .function => {
                            if (url_name != null and depth == 1 and tokenizer.eqlKeyword(r.textOf(inside), "integrity(")) {
                                const value = r.peek();
                                integrity = if (value != null and value.?.tag == .string) unquoted(r.textOf(value.?)) else null;
                            }
                            depth += 1;
                        },
                        .l_paren => depth += 1,
                        .r_paren => depth -= 1,
                        else => {},
                    }
                }
                // A metadata this reader cannot read could name any
                // digest, so the source it guards never loads.
                if (url_name) |name| if (integrity) |metadata| try sources.append(arena, .{ .url = .{
                    .name = try arena.dupe(u8, name),
                    .integrity = try arena.dupe(u8, metadata),
                } });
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
    // An escape in a name stands for its character (css-syntax-3 §4.3.7).
    var escaped = readerOf("font\\62 , \\49nter Serif", &tokens);
    var decoded: FamilyList = .{};
    try testing.expect(try readFamiliesInto(arena, &escaped, &decoded));
    try testing.expectEqualStrings("fontb", decoded.slice()[0].name);
    try testing.expectEqualStrings("Inter Serif", decoded.slice()[1].name);
    var plain = readerOf("fontB, inter serif", &tokens);
    try testing.expect(readFamilies(&plain, &other));
    try testing.expectEqual(decoded.family(), other.family());
}

test "a list of families keeps every family a sheet names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Forty families, with more than 256 bytes of names, the last of them
    // generic.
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
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var entries: std.ArrayList(text.FeatureList.Entry) = .empty;
    const settings = (try readSettingsKept(.{ .arena = arena_state.allocator(), .entries = &entries }, &r)).?;
    try testing.expectEqual(3, entries.items.len);
    try testing.expectEqual(text.Setting{ .tag = "cv05".*, .value = 3 }, entries.items[0].setting);
    try testing.expectEqual(text.Setting{ .tag = "liga".*, .value = 0 }, entries.items[1].setting);
    try testing.expectEqual(text.Setting{ .tag = "ss01".*, .value = 1 }, entries.items[2].setting);
    try testing.expectEqual(text.FeatureList.of(entries.items), settings);
    r = readerOf("normal", &tokens);
    try testing.expectEqual(text.FeatureList.none, readSettings(&r).?);
    r = readerOf("\"lig\" on", &tokens);
    try testing.expectEqual(null, readSettings(&r));
    r = readerOf("\"wght\" 350.5, \"slnt\" -10", &tokens);
    try testing.expectEqual(text.FeatureList.of(&.{
        .{ .variation = .{ .tag = "slnt".*, .value = -10 } },
        .{ .variation = .{ .tag = "wght".*, .value = 350.5 } },
    }), readVariations(&r).?.list);
    r = readerOf("normal", &tokens);
    try testing.expectEqual(Variations.normal, readVariations(&r).?);
    for ([_][:0]const u8{ "\"wght\"", "\"wght\" on", "wght 400", "\"weight\" 400", "\"wght\" 400," }) |invalid| {
        r = readerOf(invalid, &tokens);
        try testing.expectEqual(null, readVariations(&r));
    }
    r = readerOf("small-caps no-common-ligatures tabular-nums super", &tokens);
    try testing.expectEqual(Variants{ .caps = .small_caps, .ligatures = .{ .common = .off }, .numeric = .{ .spacing = .tabular }, .position = .super }, readVariants(&r).?);
    r = readerOf("weight style", &tokens);
    try testing.expectEqual(text.Synthesis{ .no_small_caps = true, .no_position = true }, readSynthesis(&r).?);
    r = readerOf("oblique-only position", &tokens);
    try testing.expectEqual(text.Synthesis{ .no_weight = true, .no_small_caps = true, .oblique_only = true }, readSynthesis(&r).?);
    r = readerOf("style oblique-only", &tokens);
    try testing.expectEqual(null, readSynthesis(&r));
    r = readerOf("oblique-only", &tokens);
    try testing.expectEqual(null, Synthesis.read(&r));
    try testing.expectEqual(.oblique_only, Synthesis.readStyle(&r).?);
}

test readLanguageOverride {
    var tokens: [8]Token = undefined;
    const valid = [_]struct { [:0]const u8, text.LanguageSystem }{
        .{ "normal", .normal },
        .{ "\"KSW\"", text.LanguageSystem.of("KSW").? },
        .{ "\"ENG \"", text.LanguageSystem.of("ENG").? },
        .{ "'tr'", text.LanguageSystem.of("tr").? },
        .{ "\" en \"", text.LanguageSystem.of(" en").? },
        .{ "\"1 %\"", text.LanguageSystem.of("1 %").? },
    };
    for (valid) |case| {
        var r = readerOf(case[0], &tokens);
        try testing.expectEqual(case[1], readLanguageOverride(&r).?);
        try testing.expect(r.isEnd());
    }
    for ([_][:0]const u8{ "auto", "\"turkish\"", "\"x\xc3\xb8x\"", "\"\"", "\"ENG  \"" }) |source| {
        var r = readerOf(source, &tokens);
        try testing.expectEqual(null, readLanguageOverride(&r));
    }
    // `normal` reads alone, and a string after it is left for the caller
    // to refuse.
    var r = readerOf("normal \"ksw\"", &tokens);
    try testing.expectEqual(text.LanguageSystem.normal, readLanguageOverride(&r).?);
    try testing.expect(!r.isEnd());
}

test "font-variant-alternates and font-variant-emoji read as css-fonts-4 writes them" {
    var tokens: [32]Token = undefined;
    var r = readerOf("styleset(fancy, plain) historical-forms swash(flourish)", &tokens);
    const alternates = readAlternates(&r).?;
    try testing.expect(alternates.historical_forms);
    try testing.expectEqual(text.FeatureList.of(&.{
        .{ .alternate = .{ .kind = .styleset, .name = "fancy" } },
        .{ .alternate = .{ .kind = .styleset, .name = "plain" } },
        .{ .alternate = .{ .kind = .swash, .name = "flourish" } },
    }), alternates.list);
    r = readerOf("historical-forms", &tokens);
    try testing.expectEqual(Alternates{ .historical_forms = true }, readAlternates(&r).?);
    // A function comes once, and one of a single name takes one.
    r = readerOf("swash(a) swash(b)", &tokens);
    try testing.expectEqual(null, readAlternates(&r));
    r = readerOf("stylistic(a, b)", &tokens);
    try testing.expectEqual(null, readAlternates(&r));
    r = readerOf("emoji", &tokens);
    try testing.expectEqual(Features.Emoji.emoji, readEmoji(&r).?);
    r = readerOf("small-caps styleset(fancy) text", &tokens);
    const variants = readVariants(&r).?;
    try testing.expectEqual(Features.Caps.small_caps, variants.caps);
    try testing.expectEqual(Features.Emoji.text, variants.emoji);
    try testing.expectEqual(text.FeatureList.of(&.{.{ .alternate = .{ .kind = .styleset, .name = "fancy" } }}), variants.alternates.list);
}

test "a list of settings names each tag once, by its last value, in one order (css-fonts-4 §8.2)" {
    var buffer: [64]Token = undefined;
    var entries: std.ArrayList(text.FeatureList.Entry) = .empty;
    defer entries.deinit(testing.allocator);
    var r = readerOf("\"wght\" 100, \"wdth\" 200, \"wght\" 300", &buffer);
    const list = (try readVariationsKept(.{ .arena = testing.allocator, .entries = &entries }, &r)).?.list;
    try testing.expectEqualSlices(text.FeatureList.Entry, &.{
        .{ .variation = .{ .tag = "wdth".*, .value = 200 } },
        .{ .variation = .{ .tag = "wght".*, .value = 300 } },
    }, entries.items);
    try testing.expectEqual(text.FeatureList.of(entries.items), list);
    for ([_][2][:0]const u8{
        .{ "\"dlig\", \"smcp\", \"dlig\" 0", "\"smcp\" on, \"dlig\" off" },
        .{ "\"tnum\", \"hist\"", "\"hist\", \"tnum\"" },
    }) |pair| {
        r = readerOf(pair[0], &buffer);
        const one = readSettings(&r).?;
        r = readerOf(pair[1], &buffer);
        try testing.expectEqual(one, readSettings(&r).?);
    }
    r = readerOf("swash(a) small-caps styleset(b, c)", &buffer);
    const variants = readVariants(&r).?;
    r = readerOf("styleset(b, c) swash(a)", &buffer);
    try testing.expectEqual(variants.alternates, readAlternates(&r).?);
    r = readerOf("styleset(c, b) swash(a)", &buffer);
    try testing.expect(variants.alternates.list != readAlternates(&r).?.list);
}

test readPalette {
    for ([_]struct { [:0]const u8, ?text.Palette }{
        .{ "normal", .normal },
        .{ "Light", .light },
        .{ "dark", .dark },
        .{ "--Mine", .named("--Mine") },
        .{ "--\\4dine", .named("--Mine") },
        .{ "palette-mix(in lch longer hue, dark 30%, 20% --Mine)", (text.PaletteMix{ .method = .{ .space = .lch, .hue = .longer }, .parts = &.{ .{ .palette = .dark, .percentage = 30 }, .{ .palette = .named("--Mine"), .percentage = 20 } } }).palette() },
        // A part that names no percentage has its share of the rest.
        .{ "palette-mix(light, palette-mix(in srgb, dark 10%, normal))", (text.PaletteMix{ .parts = &.{ .{ .palette = .light, .percentage = 50 }, .{ .palette = (text.PaletteMix{ .method = .{ .space = .srgb }, .parts = &.{ .{ .palette = .dark, .percentage = 10 }, .{ .palette = .normal, .percentage = 90 } } }).palette(), .percentage = 50 } } }).palette() },
        .{ "Mine", null },
        .{ "\"--Mine\"", null },
        .{ "palette-mix(in lch dark, light)", null },
        .{ "palette-mix(dark -1%, light)", null },
        .{ "palette-mix(dark 101%, light)", null },
        .{ "palette-mix(dark light)", null },
        .{ "palette-mix()", null },
    }) |case| {
        var buffer: [64]Token = undefined;
        var r = readerOf(case[0], &buffer);
        try testing.expectEqual(case[1], readPalette(&r));
        if (case[1] != null) try testing.expect(r.isEnd());
    }
}

test "find tells each palette of @font-palette-values and each palette-mix()" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-palette-values --One { font-family: A, "B c"; base-palette: 2; override-colors: 0 red, calc(2 + sign(1em - 1px)) rgb(0 0 255 / 50%) }
        \\@font-palette-values --Two { font-family: A; base-palette: dark; base-palette: -1; base-palette: 1.5; override-colors: 0 currentcolor }
        \\@font-palette-values --None { base-palette: 1 }
        \\@font-palette-values --Generic { font-family: A, serif }
        \\@media print { @font-palette-values --Three { font-family: C } }
        \\.a { font-palette: palette-mix(in srgb, --One, palette-mix(light, dark)) }
        \\.b { font-palette: palette-mix(light, dark) }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    const overrides: []const text.PaletteValues.Override = &.{ .{ .index = 0, .color = .rgb(0xff0000) }, .{ .index = 3, .color = .{ .r = 0, .g = 0, .b = 255, .a = 128 } } };
    for ([_]text.PaletteValues{
        .{ .palette = .named("--One"), .family = "A", .base = .{ .index = 2 }, .overrides = overrides },
        .{ .palette = .named("--One"), .family = "B c", .base = .{ .index = 2 }, .overrides = overrides },
        .{ .palette = .named("--Two"), .family = "A", .base = .dark },
        .{ .palette = .named("--Three"), .family = "C" },
    }, found.palettes.items) |expected, read| try testing.expect(expected.eql(read));
    try testing.expectEqual(found.palettes.items.len, found.palette_places.items.len);
    try testing.expectEqual(found.palette_places.items[0], found.palette_places.items[1]);
    // The inner mix comes before the one around it, and once.
    try testing.expectEqual(2, found.mixes.items.len);
    try testing.expectEqual(.dark, found.mixes.items[0].parts[1].palette);
    try testing.expectEqual(found.mixes.items[0].palette(), found.mixes.items[1].parts[1].palette);
}

test "the rules that name values and palettes go in the order of their layers" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@layer late {
        \\  @font-feature-values A { @styleset { alt: 1 } }
        \\  @font-palette-values --One { font-family: A; base-palette: 1 }
        \\}
        \\@layer early {
        \\  @font-feature-values A { @styleset { alt: 2; other: 2 } }
        \\  @font-palette-values --One { font-family: A; base-palette: 2 }
        \\}
    , null);
    defer sheet.deinit(testing.allocator);
    const layers = try testing.allocator.alloc(u32, sheet.rules.len);
    defer testing.allocator.free(layers);
    @memset(layers, 1);
    @memset(layers[0..sheet.rules[0].end], 2);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, layers, &found);
    try testing.expectEqual(2, found.feature_values.items.len);
    try testing.expectEqualSlices(u32, &.{1}, found.feature_values.items[0].values);
    try testing.expectEqualSlices(u32, &.{2}, found.feature_values.items[1].values);
    try testing.expectEqual(text.PaletteValues.Base{ .index = 1 }, found.palettes.items[found.palettes.items.len - 1].base);
}

test "find tells each list of features and each name of @font-feature-values" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-feature-values Roboto, "Face Test" { @styleset { alt-g: 1; both: 1 2; bad: x } @swash { flourish: 2; many: 1 2 } }
        \\.a { font-feature-settings: "ss01", "liga" 0 }
        \\.b { font-feature-settings: "ss01", "liga" off }
        \\.c { font-variant-alternates: styleset(alt-g) }
        \\.d { font-variant: small-caps styleset(alt-g) }
        \\.e { font-feature-settings: normal }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    try testing.expectEqual(2, found.feature_lists.items.len);
    try testing.expectEqual(2, found.feature_lists.items[0].entries.len);
    try testing.expectEqualStrings("alt-g", found.feature_lists.items[1].entries[0].alternate.name);
    try testing.expectEqual(6, found.feature_values.items.len);
    const first = found.feature_values.items[0];
    try testing.expectEqualStrings("Roboto", first.family);
    try testing.expectEqual(text.Alternate.Kind.styleset, first.kind);
    try testing.expectEqualStrings("alt-g", first.name);
    try testing.expectEqualSlices(u32, &.{1}, first.values);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, found.feature_values.items[2].values);
    try testing.expectEqualStrings("Face Test", found.feature_values.items[1].family);
    try testing.expectEqual(text.Alternate.Kind.swash, found.feature_values.items[5].kind);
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
    try find(&sheet, &.{}, &found);
    try testing.expectEqual(1, found.lists.items.len);
    try testing.expectEqual(3, found.lists.items[0].entries.len);
    try testing.expectEqual(1, found.rules.items.len);
    const rule = found.rules.items[0];
    try testing.expectEqualStrings("Face Test", rule.family);
    try testing.expectEqual(2, rule.sources.len);
    try testing.expectEqualStrings("Missing Face", rule.sources[0].local);
    try testing.expectEqualStrings("Roboto-Subset.ttf", rule.sources[1].url.name);
    try testing.expectEqualStrings("", rule.sources[1].url.integrity);
    try testing.expectEqual([2]text.Font.Weight{ .light, .bold }, rule.weight);
    try testing.expectEqual(text.FaceRule.Style.italic, rule.style);
}

test "find reads the font-feature-settings of a face, and tells where the face stands among the rules" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-face { font-family: Plain; src: url("Roboto-Subset.ttf") }
        \\@supports (display: grid) {
        \\  @font-face { font-family: Set; src: url("Roboto-Subset.ttf"); font-feature-settings: "liga" off, "ss05" }
        \\  @font-face { font-family: Unread; src: url("Roboto-Subset.ttf"); font-feature-settings: liga }
        \\}
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    try testing.expectEqual(3, found.rules.items.len);
    try testing.expectEqual(text.FeatureList.none, found.rules.items[0].features);
    const set = found.rules.items[1].features;
    try testing.expect(set != .none);
    try testing.expectEqual(1, found.feature_lists.items.len);
    try testing.expectEqual(set, found.feature_lists.items[0].list);
    const entries = found.feature_lists.items[0].entries;
    try testing.expectEqual(2, entries.len);
    try testing.expectEqualStrings("liga", &entries[0].setting.tag);
    try testing.expectEqual(0, entries[0].setting.value);
    try testing.expectEqualStrings("ss05", &entries[1].setting.tag);
    try testing.expectEqual(1, entries[1].setting.value);
    try testing.expectEqual(text.FeatureList.none, found.rules.items[2].features);
    try testing.expectEqual(3, found.places.items.len);
    for (found.places.items) |place| try testing.expectEqual(Sheet.AtRule.font_face, sheet.rules[place].at);
    try testing.expectEqual(0, found.places.items[0]);
    const group = sheet.rules[1];
    try testing.expectEqual(Sheet.AtRule.supports, group.at);
    for (found.places.items[1..]) |place| try testing.expect(place > 1 and place < group.end);
}

test "a face says its size and its metrics as shares of the font size" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-face { font-family: Said; src: url(a.ttf); size-adjust: 150%; ascent-override: 80%; descent-override: 20% normal; line-gap-override: 0% }
        \\@font-face { font-family: Left; src: url(a.ttf); ascent-override: 80%; ascent-override: normal; descent-override: normal 20% }
        \\@font-face { font-family: Unread; src: url(a.ttf); size-adjust: -1%; size-adjust: 1.5; ascent-override: -1%; descent-override: 20; line-gap-override: 1% 2% 3% }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    const rules = found.rules.items;
    try testing.expectEqual(1.5, rules[0].size_adjust);
    try testing.expectEqual(text.FaceRule.Overrides{ .ascent = 0.8, .descent = 0.2, .line_gap = 0 }, rules[0].overrides);
    for (rules[1..]) |rule| {
        try testing.expectEqual(1, rule.size_adjust);
        try testing.expectEqual(text.FaceRule.Overrides{}, rule.overrides);
    }
}

test "a face says which of its weight, style and width it leaves to the font, and which axes it sets" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-face { font-family: Left; src: url(a.ttf) }
        \\@font-face { font-family: Auto; src: url(a.ttf); font-weight: 700; font-weight: auto; font-style: italic; font-style: auto; font-width: condensed; font-width: auto }
        \\@font-face { font-family: Said; src: url(a.ttf); font-weight: 400; font-style: normal; font-width: normal; font-variation-settings: "wght" 300 }
        \\@font-face { font-family: Unread; src: url(a.ttf); font-weight: auto 400; font-style: auto 10deg; font-width: auto 100%; font-variation-settings: wght 300 }
        \\@font-face { font-family: Turned; src: url(a.ttf); font-weight: 900 100; font-style: oblique 20deg -10deg; font-width: 200% 50% }
        \\.a { font-variation-settings: "wght" 300 }
        \\.b { font-variation-settings: "GRAD" 88, "slnt" -5 }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    const rules = found.rules.items;
    try testing.expectEqual(5, rules.len);
    // A range may name its ends in either order.
    try testing.expectEqual([2]text.Font.Weight{ .thin, .black }, rules[4].weight.?);
    try testing.expectEqual(text.FaceRule.Style{ .oblique = .{ -10, 20 } }, rules[4].style);
    try testing.expectEqual([2]text.Stretch{ .ultra_condensed, .ultra_expanded }, rules[4].stretch.?);
    for ([_]usize{ 0, 1, 3 }) |at| {
        try testing.expectEqual(null, rules[at].weight);
        try testing.expectEqual(text.FaceRule.Style.auto, rules[at].style);
        try testing.expectEqual(null, rules[at].stretch);
        try testing.expectEqual(text.FeatureList.none, rules[at].variations);
    }
    try testing.expectEqual([2]text.Font.Weight{ .regular, .regular }, rules[2].weight.?);
    try testing.expectEqual(text.FaceRule.Style.normal, rules[2].style);
    try testing.expectEqual([2]text.Stretch{ .normal, .normal }, rules[2].stretch.?);
    // The rule and the property name one list, which is told once.
    try testing.expectEqual(2, found.feature_lists.items.len);
    try testing.expectEqual(rules[2].variations, found.feature_lists.items[0].list);
    try testing.expectEqual(text.Variation{ .tag = "wght".*, .value = 300 }, found.feature_lists.items[0].entries[0].variation);
    try testing.expectEqual(text.Variation{ .tag = "slnt".*, .value = -5 }, found.feature_lists.items[1].entries[1].variation);
}

test "an escape in the name of an alternate stands for its character, in a declaration and in @font-feature-values" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-feature-values font\62 { @styleset { \41 lTw: 5; altW: 4 } }
        \\.a { font-variant-alternates: styleset(\41 lTw) }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    try testing.expectEqual(1, found.feature_lists.items.len);
    try testing.expectEqualStrings("AlTw", found.feature_lists.items[0].entries[0].alternate.name);
    // The names differ by their case, so each keeps its own values.
    try testing.expectEqual(2, found.feature_values.items.len);
    try testing.expectEqualStrings("fontb", found.feature_values.items[0].family);
    try testing.expectEqualStrings("AlTw", found.feature_values.items[0].name);
    try testing.expectEqualSlices(u32, &.{5}, found.feature_values.items[0].values);
    try testing.expectEqualStrings("altW", found.feature_values.items[1].name);
}

test "find reads each form of unicode-range, and a value that does not read leaves the face every character" {
    const Range = text.FaceRule.Range;
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+26 }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: u+0025-00ff, U+4??, U+1F600-1F64F , U+0-10FFFF }
        \\@font-face { font-family: A; src: url(a.ttf) }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+?????? }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+110000 }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+7F-0 }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+26 U+27 }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+26, }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+1234567 }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+4??-4FF }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: latin }
        \\@font-face { font-family: A; src: url(a.ttf); unicode-range: U+41-5A; unicode-range: nonsense }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    const rules = found.rules.items;
    try testing.expectEqual(12, rules.len);
    try testing.expectEqualSlices(Range, &.{.{ .first = 0x26, .last = 0x26 }}, rules[0].ranges);
    try testing.expectEqualSlices(Range, &.{
        .{ .first = 0x25, .last = 0xFF },
        .{ .first = 0x400, .last = 0x4FF },
        .{ .first = 0x1F600, .last = 0x1F64F },
        .{ .first = 0, .last = 0x10FFFF },
    }, rules[1].ranges);
    // No descriptor, and each that does not read, is every character.
    for (rules[2..11]) |rule| try testing.expectEqual(0, rule.ranges.len);
    // A later value that does not read is dropped alone.
    try testing.expectEqualSlices(Range, &.{.{ .first = 0x41, .last = 0x5A }}, rules[11].ranges);
}

test "find keeps the metadata of a url's integrity(), and drops a source whose metadata it cannot read" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\@font-face { font-family: A; src: url("a.ttf" integrity("sha384-AAAA") crossorigin(anonymous)) format("truetype"), url("b.ttf" integrity("\41")), url("c.ttf" integrity(none)), url(d.ttf) }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    const sources = found.rules.items[0].sources;
    try testing.expectEqual(2, sources.len);
    try testing.expectEqualStrings("a.ttf", sources[0].url.name);
    try testing.expectEqualStrings("sha384-AAAA", sources[0].url.integrity);
    try testing.expectEqualStrings("d.ttf", sources[1].url.name);
    try testing.expectEqualStrings("", sources[1].url.integrity);
}

test "find tells the families of font as it does those of font-family" {
    var sheet: Sheet = try .parse(testing.allocator,
        \\.a { font: italic bold 12px/1.5 "Face Test", Inter, sans-serif }
        \\.b { font-family: 'face test', INTER, sans-serif }
        \\.c { font: 12px Roboto, serif }
        \\.d { font: menu }
        \\.e { font: bold Roboto, serif }
    , null);
    defer sheet.deinit(testing.allocator);
    var found: Found = .init(testing.allocator);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    // `.b` names the list of `.a` again, a system font names no family of
    // the sheet's, and `.e` has no size, so its families name nothing.
    try testing.expectEqual(2, found.lists.items.len);
    try testing.expectEqualStrings("Face Test", found.lists.items[0].entries[0].name);
    try testing.expectEqual(3, found.lists.items[0].entries.len);
    try testing.expectEqualStrings("Roboto", found.lists.items[1].entries[0].name);
}

test readShorthand {
    var tokens: [32]Token = undefined;
    var r = readerOf("20px/1 Ahem", &tokens);
    const plain = readShorthand(&r).?.parts;
    try testing.expectEqual(Shorthand.Parts{ .size = .{ .start = 0, .end = 1 }, .line_height = .{ .start = 2, .end = 3 } }, plain);
    try testing.expectEqualStrings("Ahem", r.textOf(r.peek().?));
    r = readerOf("condensed bold small-caps oblique 10deg calc(1em + 2px) serif", &tokens);
    const every = readShorthand(&r).?.parts;
    try testing.expectEqual(Slant{ .italic = true, .oblique = 10 }, every.style);
    try testing.expectEqual(Features.Caps.small_caps, every.caps);
    try testing.expectEqual(WeightValue{ .weight = .bold }, every.weight);
    try testing.expectEqual(text.Stretch.condensed, every.stretch);
    try testing.expectEqual(null, every.line_height);
    try testing.expectEqualStrings("serif", r.textOf(r.peek().?));
    r = readerOf("normal normal normal normal 12px x", &tokens);
    try testing.expectEqual(Shorthand.Parts{ .size = .{ .start = 8, .end = 9 } }, readShorthand(&r).?.parts);
    r = readerOf("900 0 x", &tokens);
    try testing.expectEqual(WeightValue{ .weight = .black }, readShorthand(&r).?.parts.weight);
    r = readerOf("0 x", &tokens);
    try testing.expectEqual(Sheet.Range{ .start = 0, .end = 1 }, readShorthand(&r).?.parts.size);
    r = readerOf("bolder larger x", &tokens);
    try testing.expectEqual(WeightValue.bolder, readShorthand(&r).?.parts.weight);
    r = readerOf("Message-Box", &tokens);
    try testing.expectEqual(Shorthand{ .system = .message_box }, readShorthand(&r).?);
    try testing.expect(r.isEnd());
    r = readerOf("large menu", &tokens);
    try testing.expectEqualStrings("menu", r.textOf(r.tokens[readShorthand(&r).?.parts.size.end + 1]));
    // What breaks the grammar before the families, from WPT's
    // css/css-fonts/parsing/font-invalid.html. Its `menu icon` and `italic
    // oblique xx-small serif` give a size the reader of `font-size` refuses.
    for ([_][:0]const u8{
        "small-caps small-caps medium/normal sans-serif",
        "bold bolder xx-large/1.2 cursive",
        "normal normal normal normal normal 20%/1.2 serif",
        "normal 100 semi-condensed oblique small-caps 10px/normal Menu",
        "italic small-caps lighter condensed smaller",
        "12px",
        "12px/1.5",
        "12px/ serif",
        "150% 12px",
    }) |source| {
        r = readerOf(source, &tokens);
        const read = readShorthand(&r) orelse continue;
        if (read == .parts) {
            // The families' reader refuses what follows the size.
            var list: FamilyList = .{};
            if (!readFamilies(&r, &list)) continue;
        }
        std.debug.print("{s} reads\n", .{source});
        return error.TestExpectedEqual;
    }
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

test {
    _ = @import("cascade/font_shorthand_examples.zig");
}

test "find tells the families that a var() gives, with each value that the sheet declares for it" {
    const gpa = std.testing.allocator;
    var sheet = try Sheet.parse(gpa,
        \\:root { --ui: Inter, var(--base); --base: Lato; --code: Hack; --size: 12px; --hole: var(--hole) }
        \\.dark { --base: "Noto Sans"; --size: 14px }
        \\.a { font-family: var(--ui) }
        \\.b { font: bold var(--size)/1.5 var(--code), monospace }
        \\.c { font-family: var(--none, Arial, serif) }
        \\.d { font-family: var(--hole), serif; font: var(--none) }
    , null);
    defer sheet.deinit(gpa);
    var found: Found = .init(gpa);
    defer found.deinit();
    try find(&sheet, &.{}, &found);
    const expected = [_][]const u8{ "Inter|Noto Sans", "Inter|Lato", "Hack|mono", "Arial|serif" };
    try std.testing.expectEqual(expected.len, found.lists.items.len);
    for (expected, found.lists.items) |names, list| {
        var parts = std.mem.splitScalar(u8, names, '|');
        for (list.entries) |entry| switch (entry) {
            .name => |name| try std.testing.expectEqualStrings(parts.next().?, name),
            .generic => |generic| try std.testing.expectEqual(std.meta.stringToEnum(text.Family, parts.next().?), generic),
        };
        try std.testing.expectEqual(null, parts.next());
    }
}
