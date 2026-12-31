//! The seam to a text stack.
//!
//! A text stack finds fonts, measures them, shapes a line of text into
//! positioned glyphs, and rasterizes one glyph. The core does the rest. A
//! stack is a type that `check` accepts, chosen at compile time.

const std = @import("std");
const uucode = @import("uucode");
const geometry = @import("geometry.zig");
const scene = @import("scene.zig");
const css_color = @import("css/color.zig");
const Color = geometry.Color;

/// Which way a run of text reads, which `shape` takes.
pub const Direction = bidi.Direction;

/// A face that a stack loaded. A stack hands these out from `matchFont` and
/// from shaping, when a glyph comes from a fallback face, and counts them
/// from 0. The two highest bits are not the stack's: they say how `rasterize`
/// turns the glyphs of the face for a vertical line.
pub const FontId = enum(u16) {
    _,

    const turn_shift = 14;

    /// How many faces a stack can hand out.
    pub const max_count = 1 << turn_shift;

    /// Face `index` of a stack, or null past `max_count`.
    pub fn fromIndex(index: usize) ?FontId {
        return if (index < max_count) @fromBackingInt(@intCast(index)) else null;
    }

    /// The face itself, with its glyphs as a horizontal line has them.
    pub fn face(font: FontId) FontId {
        return @fromBackingInt(@backingInt(font) & (max_count - 1));
    }

    pub fn turn(font: FontId) Turn {
        return @fromBackingInt(@as(u2, @intCast(@backingInt(font) >> turn_shift)));
    }

    /// The face with its glyphs turned a quarter. Asserts that `way` is
    /// `.clockwise` or `.counterclockwise`.
    pub fn turned(font: FontId, way: Turn) FontId {
        std.safety.assert(way == .clockwise or way == .counterclockwise);
        return @fromBackingInt(@backingInt(font.face()) | (@as(u16, @backingInt(way)) << turn_shift));
    }

    /// The face with its glyphs upright and narrowed, whose `glyph` is a
    /// `NarrowGlyph`.
    pub fn narrowed(font: FontId) FontId {
        return @fromBackingInt(@backingInt(font.face()) | (@as(u16, @backingInt(Turn.upright)) << turn_shift));
    }
};

/// Faces of a stack, each as the index of its `FontId.face`.
pub const FaceSet = std.bit_set.Static(FontId.max_count);

/// Adds the face of each of `glyphs` to `faces`.
pub fn noteFaces(faces: *FaceSet, glyphs: []const ShapedGlyph) void {
    for (glyphs) |glyph| faces.set(@backingInt(glyph.font.face()));
}

/// Whether the face of each of `glyphs` is in `faces`.
pub fn hasFaces(faces: *const FaceSet, glyphs: []const ShapedGlyph) bool {
    for (glyphs) |glyph| if (!faces.isSet(@backingInt(glyph.font.face()))) return false;
    return true;
}

/// A glyph with a share of its width, as those of characters that share the
/// room of one have where they are wider (css-writing-modes-4 §9.1.3).
pub const NarrowGlyph = bitpack struct(u32) {
    glyph: u16,
    /// In 65,536ths.
    share: u16,

    /// `glyph` at `share` of its width, which is over 0 and under 1, or null
    /// for a glyph past those an OpenType font can have.
    pub fn of(glyph: u32, share: f32) ?NarrowGlyph {
        return .{ .glyph = std.math.cast(u16, glyph) orelse return null, .share = std.math.lossyCast(u16, @round(share * 65536)) };
    }

    pub fn width(narrow: NarrowGlyph) f32 {
        return @as(f32, narrow.share) / 65536;
    }
};

const Turn = @import("style/writing_mode.zig").Turn;

/// A font family: one of three generic families, or a list of families by
/// name, as css-fonts-4's `font-family` (§2.1) gives one, which a text
/// tries in order.
///
/// A list is a hash of its names, so that a value made from the same names
/// anywhere is the same value and declaring text never calls the stack. The
/// stack learns the names behind a hash from `System.addFamily`, or from
/// its options. The two lowest bits of a list name the generic family it
/// ends in, or `sans`, the default, for one that names none, so that a
/// stack that was never given the names still serves the list with its
/// generic family.
pub const Family = enum(u32) {
    sans,
    serif,
    mono,
    _,

    /// One entry of a list: a family by its name, or a generic family.
    pub const Entry = union(enum) {
        name: []const u8,
        generic: Family,
    };

    /// A list of the one family `name`, which falls back to `sans`.
    pub fn named(name: []const u8) Family {
        return list(&.{.{ .name = name }});
    }

    /// The list of `entries`. Names compare without regard to ASCII case,
    /// as css-fonts-4 §5.1 compares them. Asserts that each generic entry
    /// is `sans`, `serif` or `mono`.
    pub fn list(entries: []const Entry) Family {
        var builder: Builder = .{};
        for (entries) |entry| switch (entry) {
            .name => |name| builder.addName(name),
            .generic => |kind| builder.addGeneric(kind),
        };
        return builder.final();
    }

    /// Makes the family of a list one entry at a time, as `list` makes it
    /// at once, so that a reader of a list of any length keeps none of its
    /// entries to know its family. A name may come in parts, as the words
    /// of a name of several identifiers come. Modelled on the streaming
    /// `update` and `final` of std/hash/wyhash.zig.
    pub const Builder = struct {
        hasher: std.hash.Wyhash = .init(0),
        /// The first generic family the list names.
        fallback: ?Family = null,
        /// How many entries it has.
        len: usize = 0,
        /// The first entry, when it is a generic family, which a list of
        /// it alone is.
        first: ?Family = null,

        /// Adds one entry, a family by its name.
        pub fn addName(builder: *Builder, name: []const u8) void {
            builder.addNamePart(name);
            builder.endName();
        }

        /// Adds a part of a name. The parts of a name are its bytes in
        /// order, and `endName` ends it.
        pub fn addNamePart(builder: *Builder, part: []const u8) void {
            var lower: [64]u8 = undefined;
            var rest = part;
            while (rest.len != 0) {
                const chunk = rest[0..@min(rest.len, lower.len)];
                const lowered = lower[0..chunk.len];
                std.ascii.lowerString(lowered, chunk);
                builder.hasher.update(lowered);
                rest = rest[chunk.len..];
            }
        }

        /// Ends the name whose parts came last, as one entry.
        pub fn endName(builder: *Builder) void {
            // A separator, so that "a" "bc" and "ab" "c" differ.
            builder.hasher.update(&.{0});
            builder.len += 1;
        }

        /// Adds one entry, a generic family.
        pub fn addGeneric(builder: *Builder, kind: Family) void {
            std.safety.assert(@backingInt(kind) <= @backingInt(Family.mono));
            builder.hasher.update(&.{ 1, @intCast(@backingInt(kind)) });
            if (builder.fallback == null) builder.fallback = kind;
            if (builder.len == 0) builder.first = kind;
            builder.len += 1;
        }

        /// The family of the entries added.
        pub fn final(builder: *Builder) Family {
            if (builder.len == 1) if (builder.first) |kind| return kind;
            const hash: u32 = @truncate(builder.hasher.final());
            const kind: u32 = @backingInt(builder.fallback orelse Family.sans);
            return @fromBackingInt((1 << 31) | (hash & ~@as(u32, 0b11)) | kind);
        }
    };

    /// Whether it is a list of families by name rather than a generic
    /// family.
    pub fn isList(family: Family) bool {
        return @backingInt(family) & (1 << 31) != 0;
    }

    /// The generic family that a list falls back to, and a generic family
    /// itself.
    pub fn generic(family: Family) Family {
        if (!family.isList()) return family;
        return @fromBackingInt(@backingInt(family) & 0b11);
    }
};

/// A request for a font. It is a small value, so declaring text never calls
/// the stack. The rest of what a font can ask for, its width and its
/// OpenType features, is a `Variant`, which few texts set.
pub const Font = struct {
    family: Family = .sans,
    weight: Weight = .regular,
    /// Whether the face slants: css-fonts-4's `font-style` of `italic`, or
    /// of `oblique`, which a `Variant` tells apart.
    italic: bool = false,

    /// How heavy a face is, as css-fonts-4's `font-weight` (§2.2) gives it from
    /// 1 to 1000, held in steps of four so that a weight takes a byte. A variable
    /// font takes the weight on its `wght` axis to that step. Modelled on
    /// `std.http.Status`: an enum of numbers, with names for those CSS names.
    ///
    /// `regular` alone is 0 and not its step, so that the default font is all
    /// zero bytes and a text's record needs no register for it.
    pub const Weight = enum(u8) {
        regular = 0,
        thin = 25,
        extra_light = 50,
        light = 75,
        medium = 125,
        semibold = 150,
        bold = 175,
        extra_bold = 200,
        black = 225,
        _,

        /// The step of `regular`, which no other weight takes.
        const regular_step = 100;

        /// The weight of the number CSS gives, from 1 to 1000. A number
        /// outside that range is clamped to it. A number between two steps
        /// takes the one on the side that css-fonts-4 §5.2 searches first
        /// from it, the lighter below 400 and the heavier from 400 up, so
        /// that no number crosses 400 or 500, which divide the searches,
        /// and each face whose weight is a step is found as the number
        /// finds it.
        pub fn of(value: f32) Weight {
            const clamped = std.math.clamp(value, 1, 1000);
            const quarter = clamped / 4;
            const step: u8 = @intFromFloat(@max(1, if (clamped < 400) @floor(quarter) else @ceil(quarter)));
            return if (step == regular_step) .regular else @fromBackingInt(step);
        }

        /// The number CSS gives the weight, from 4 to 1000.
        pub fn number(weight: Weight) f32 {
            const step: u8 = if (weight == .regular) regular_step else @backingInt(weight);
            return @as(f32, @floatFromInt(step)) * 4;
        }

        /// The weight of `bolder` over an inherited weight, by the table of
        /// css-fonts-4 §2.2.1.
        pub fn bolder(weight: Weight) Weight {
            const n = weight.number();
            if (n < 350) return .regular;
            if (n < 550) return .bold;
            if (n < 900) return .black;
            return weight;
        }

        /// The weight of `lighter` over an inherited weight, by the same
        /// table.
        pub fn lighter(weight: Weight) Weight {
            const n = weight.number();
            if (n < 100) return weight;
            if (n < 550) return .thin;
            if (n < 750) return .regular;
            return .bold;
        }

        /// Whether a face this heavy reads as bold, which is where a face
        /// of a lighter weight gets a bold synthesized, as WebKit's
        /// `isFontWeightBold` draws the line at 600.
        pub fn isBold(weight: Weight) bool {
            return @backingInt(weight) >= @backingInt(Weight.semibold);
        }
    };
};

/// What a font asks of a face and of its shaping beyond its family, its
/// weight and its slant: css-fonts-4's `font-width` (§2.4), an oblique's
/// angle (§2.3), `font-synthesis` (§2.8), `font-kerning` (§6.5), the
/// `font-variant-*` properties (§6, §9.3), `font-feature-settings` (§7.1),
/// `font-language-override`, and the language of the text. Few texts set
/// any, so a text holds them in its `style.TextSpacing`. Every field at its
/// default is CSS's initial value.
///
/// An extern struct of integers, so that the window's table of spacings
/// keys it by its bytes.
pub const Variant = extern struct {
    /// The features of `font-feature-settings`, in order, as many as a
    /// sheet names. A later setting of the same tag wins.
    settings: FeatureList = .none,
    /// The functions of `font-variant-alternates`, one entry for each name
    /// they give, which the face's family's `@font-feature-values` turns
    /// into features.
    alternates: FeatureList = .none,
    /// The axes that `font-variation-settings` sets, in order. A later
    /// setting of the same axis wins.
    variations: FeatureList = .none,
    size_adjust: SizeAdjust = .none,
    palette: Palette = .normal,
    features: Features = .{},
    stretch: Stretch = .normal,
    /// The angle of `oblique` in degrees, or 0 where the font is upright or
    /// italic. A text whose font is not `italic` ignores it.
    oblique: i8 = 0,
    synthesis: Synthesis = .{},
    /// The language of the text, which picks the forms of the characters
    /// a language writes its own way, such as the Han of Japanese or of
    /// Chinese, the face of a generic family (css-fonts-4 §2.1.3), and the
    /// installed fonts a character the list lacks comes from. None for a
    /// text whose language nothing says.
    language: Language = .none,
    /// The OpenType language system that css-fonts-4's
    /// `font-language-override` names in place of the one `language`
    /// gives, or `normal`.
    language_override: LanguageSystem = .normal,
    /// Fills the struct out to its size, so that its bytes, which the
    /// window's table keys it by, hold no padding.
    unused: [2]u8 = @splat(0),

    pub const none: Variant = .{};

    /// Whether it asks for nothing: every property at its initial value.
    pub fn isNone(variant: Variant) bool {
        return std.meta.eql(variant, none);
    }

    /// Whether the face it asks for may differ from the one `Font` alone
    /// finds: a width other than `normal`, an oblique, a synthesis it turns
    /// off, an axis, an aspect or a palette it sets, or a language that asks
    /// for its own forms of Han, whose Han, kana, Hangul and punctuation of
    /// CJK the faces the font finds for those forms draw. Any other language
    /// leaves the face as it is, and changes only how its text is shaped.
    pub fn choosesFace(variant: Variant) bool {
        return variant.stretch != .normal or variant.oblique != 0 or variant.synthesis != Synthesis{} or variant.variations != .none or !variant.size_adjust.isNone() or variant.palette != .normal or variant.language.han() != null;
    }

    /// What of it chooses the metrics of a face, with all else at its initial
    /// value, so that two variants of one measure are equal.
    pub fn faceOnly(variant: *const Variant) Variant {
        return .{
            .stretch = variant.stretch,
            .oblique = variant.oblique,
            .synthesis = variant.synthesis,
            .variations = variant.variations,
            .size_adjust = variant.size_adjust,
        };
    }

    /// Whether it names an OpenType language system with
    /// `font-language-override`.
    pub fn overridesLanguage(variant: *const Variant) bool {
        return !variant.language_override.isNormal();
    }
};

/// The aspect of css-fonts-5's `font-size-adjust` (§3.4): the share of the
/// font size that a metric of every face is to be, for which each face is
/// drawn larger or smaller.
pub const SizeAdjust = extern struct {
    /// The bits of the aspect, an `f32` of 0 or more.
    bits: u32 = 0,
    metric: Metric = .none,
    /// Fills the struct out to its size, as `Variant.unused` does.
    unused: [3]u8 = @splat(0),

    pub const Metric = enum(u8) {
        /// Each face keeps its size.
        none,
        ex_height,
        cap_height,
        ch_width,
        ic_width,
        ic_height,
    };

    pub const none: SizeAdjust = .{};

    pub fn of(metric: Metric, share: f32) SizeAdjust {
        return .{ .bits = @bitCast(@abs(share)), .metric = metric };
    }

    pub fn aspect(adjust: SizeAdjust) f32 {
        return @bitCast(adjust.bits);
    }

    pub fn isNone(adjust: SizeAdjust) bool {
        return adjust.metric == .none;
    }
};

/// An OpenType language system, such as `TRK ` for Turkish, by the tag of
/// four ASCII bytes that a font's `GSUB` and `GPOS` tables list it under,
/// as css-fonts-4's `font-language-override` names one: a string of one to
/// four characters, which it pads with spaces. Its bytes all zero are
/// `normal`, which names none and leaves the system to the text's
/// language. It holds its bytes in place, as `std.Io.net.Interface.Name`
/// in std/Io/net.zig holds its own.
pub const LanguageSystem = extern struct {
    tag: [4]u8 = @splat(0),

    pub const normal: LanguageSystem = .{};

    /// The system that `name`, one to four ASCII characters, names, padded
    /// with spaces to four. Null for a name that is empty, longer, or holds
    /// a byte past ASCII's printable ones, which css-fonts-4 does not read.
    pub fn of(name: []const u8) ?LanguageSystem {
        if (name.len == 0 or name.len > 4) return null;
        var system: LanguageSystem = .{ .tag = @splat(' ') };
        for (name, 0..) |byte, i| {
            if (byte < 0x20 or byte > 0x7e) return null;
            system.tag[i] = byte;
        }
        return system;
    }

    pub fn isNormal(system: LanguageSystem) bool {
        return @as(u32, @bitCast(system.tag)) == 0;
    }
};

/// A language, as a BCP 47 tag (RFC 5646) names it, kept as the three
/// subtags that choosing a face and shaping read: the primary language, the
/// script and the region. Other subtags are dropped. It holds its bytes in
/// place, so a variant keeps one with no allocation and the window's table
/// keys it by its bytes. `of` and `format` follow std/SemanticVersion.zig.
pub const Language = extern struct {
    /// The primary language subtag in lowercase, such as `ja` or `yue`,
    /// with zero bytes past it, and all zero bytes for no language.
    code: [3]u8 = @splat(0),
    /// The script subtag in title case, such as `Hant`, or zero bytes.
    script: [4]u8 = @splat(0),
    /// The region subtag, two capitals such as `HK` or three digits such as
    /// `419`, with a zero byte past two, or zero bytes.
    region: [3]u8 = @splat(0),

    pub const none: Language = .{};

    /// The language of `tag`, a tag of BCP 47 in any case, as an HTML `lang`
    /// attribute gives one, with `-` or `_` between its subtags, or a POSIX
    /// locale such as `ja_JP.UTF-8`, whose code set and modifier it passes
    /// over. A tag whose primary subtag is not two or three letters, as
    /// `C`, `POSIX`, `x-private` or the empty tag, is none.
    pub fn of(tag: []const u8) Language {
        const end = std.mem.findAny(u8, tag, ".@") orelse tag.len;
        var subtags = std.mem.tokenizeAny(u8, tag[0..end], "-_");
        const primary = subtags.next() orelse return .none;
        if (primary.len < 2 or primary.len > 3 or !isAlpha(primary)) return .none;
        var language: Language = .{};
        for (primary, 0..) |byte, at| language.code[at] = std.ascii.toLower(byte);
        var at_extension = true;
        while (subtags.next()) |subtag| : (at_extension = false) {
            if (subtag.len == 3 and isAlpha(subtag) and at_extension) continue;
            if (subtag.len == 4 and isAlpha(subtag) and language.script[0] == 0 and language.region[0] == 0) {
                for (subtag, &language.script, 0..) |byte, *into, at| into.* = if (at == 0) std.ascii.toUpper(byte) else std.ascii.toLower(byte);
            } else if (language.region[0] == 0 and ((subtag.len == 2 and isAlpha(subtag)) or (subtag.len == 3 and isDigits(subtag)))) {
                for (subtag, 0..) |byte, at| language.region[at] = std.ascii.toUpper(byte);
            } else break;
        }
        return language;
    }

    fn isAlpha(bytes: []const u8) bool {
        for (bytes) |byte| if (!std.ascii.isAlphabetic(byte)) return false;
        return true;
    }

    fn isDigits(bytes: []const u8) bool {
        for (bytes) |byte| if (!std.ascii.isDigit(byte)) return false;
        return true;
    }

    pub fn isNone(language: Language) bool {
        return language.code[0] == 0;
    }

    /// The primary language subtag, such as `zh`.
    pub fn codeSlice(language: *const Language) []const u8 {
        return std.mem.sliceTo(&language.code, 0);
    }

    /// The script subtag, or nothing.
    pub fn scriptSlice(language: *const Language) []const u8 {
        return std.mem.sliceTo(&language.script, 0);
    }

    /// The region subtag, or nothing.
    pub fn regionSlice(language: *const Language) []const u8 {
        return std.mem.sliceTo(&language.region, 0);
    }

    /// Writes the tag in its canonical case, such as `zh-Hant-HK`, or
    /// nothing for no language.
    pub fn format(language: Language, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll(language.codeSlice());
        if (language.script[0] != 0) try w.print("-{s}", .{language.scriptSlice()});
        if (language.region[0] != 0) try w.print("-{s}", .{language.regionSlice()});
    }

    /// The forms of a Han character that the language writes it in.
    pub const Han = enum(u3) {
        japanese,
        korean,
        simplified_chinese,
        traditional_chinese,
        hong_kong_chinese,

        /// The language that asks for these forms and no others.
        pub fn language(forms: Han) Language {
            return switch (forms) {
                .japanese => .of("ja"),
                .korean => .of("ko"),
                .simplified_chinese => .of("zh-Hans"),
                .traditional_chinese => .of("zh-Hant"),
                .hong_kong_chinese => .of("zh-HK"),
            };
        }
    };

    /// The forms of Han the language asks for, as HarfBuzz maps its tag to
    /// an OpenType language system: Japanese for `ja`, Korean for `ko`,
    /// and for Chinese the forms of its script or else of its region,
    /// Simplified where neither says otherwise, Traditional for `Hant` and
    /// `TW`, and those of Hong Kong for `HK`, `MO` and Cantonese. Null for
    /// a language that writes no Han, which says nothing of its forms.
    pub fn han(language: Language) ?Han {
        // No language, as most texts have, answers at its first byte.
        if (language.code[0] == 0) return null;
        const code = language.codeSlice();
        if (std.mem.eql(u8, code, "ja")) return .japanese;
        if (std.mem.eql(u8, code, "ko")) return .korean;
        const is_cantonese = std.mem.eql(u8, code, "yue");
        const chinese = [_][]const u8{ "zh", "cmn", "lzh", "wuu", "hak", "nan", "gan", "hsn" };
        const is_chinese = for (chinese) |name| {
            if (std.mem.eql(u8, code, name)) break true;
        } else false;
        if (!is_chinese and !is_cantonese) return null;
        const region = language.regionSlice();
        const is_hong_kong = std.mem.eql(u8, region, "HK") or std.mem.eql(u8, region, "MO");
        if (std.mem.eql(u8, language.scriptSlice(), "Hans")) return .simplified_chinese;
        if (std.mem.eql(u8, language.scriptSlice(), "Hant")) return if (is_hong_kong) .hong_kong_chinese else .traditional_chinese;
        if (is_hong_kong or is_cantonese) return .hong_kong_chinese;
        if (std.mem.eql(u8, region, "TW")) return .traditional_chinese;
        return .simplified_chinese;
    }

    /// A writing system whose lines CSS breaks by rules of its own.
    pub const Writing = enum { chinese, japanese, korean };

    /// The writing system of a text in the language: that of its script
    /// subtag, or else the one the language is mostly written in (css-text-3
    /// appendix E). Null for any but those of `Writing`.
    pub fn writing(language: Language) ?Writing {
        // No language, as most texts have, answers at its first byte.
        if (language.code[0] == 0) return null;
        if (language.script[0] != 0) {
            const scripts = [_]struct { [4]u8, Writing }{
                .{ "Hans".*, .chinese },  .{ "Hant".*, .chinese },  .{ "Hani".*, .chinese },  .{ "Hanb".*, .chinese },  .{ "Bopo".*, .chinese },
                .{ "Jpan".*, .japanese }, .{ "Hrkt".*, .japanese }, .{ "Hira".*, .japanese }, .{ "Kana".*, .japanese }, .{ "Kore".*, .korean },
                .{ "Hang".*, .korean },   .{ "Jamo".*, .korean },
            };
            return for (scripts) |script| {
                if (std.mem.eql(u8, &script[0], &language.script)) break script[1];
            } else null;
        }
        return switch (language.han() orelse return null) {
            .japanese => .japanese,
            .korean => .korean,
            .simplified_chinese, .traditional_chinese, .hong_kong_chinese => .chinese,
        };
    }

    /// Fills `out` with the languages the environment `environ` says its
    /// user reads, in the order gettext reads them, and returns what it
    /// filled: each of `LANGUAGE`, a list split by colons, then the first
    /// of `LC_ALL`, `LC_MESSAGES` and `LANG` that is set, each once and
    /// none that is no language, such as `C`. A desktop session hands a
    /// program its locale this way, so a program gives a window its user's
    /// languages with `Window.setLanguages(Language.listOf(...))`.
    pub fn listOf(environ: *const std.process.Environ.Map, out: []Language) []Language {
        var len: usize = 0;
        if (environ.get("LANGUAGE")) |list| {
            var tags = std.mem.tokenizeScalar(u8, list, ':');
            while (tags.next()) |tag| len = addOnce(out, len, .of(tag));
        }
        for ([_][]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |name| {
            const tag = environ.get(name) orelse continue;
            if (tag.len == 0) continue;
            len = addOnce(out, len, .of(tag));
            break;
        }
        return out[0..len];
    }

    fn addOnce(out: []Language, len: usize, language: Language) usize {
        if (language.isNone() or len == out.len) return len;
        for (out[0..len]) |held| if (std.meta.eql(held, language)) return len;
        out[len] = language;
        return len + 1;
    }
};

/// One feature of `font-feature-settings`: an OpenType tag and its value,
/// where 0 turns it off and 1 on, and a larger value picks an alternate.
pub const Setting = extern struct {
    tag: [4]u8 = @splat(0),
    value: u32 = 0,
};

/// One axis of a variable font, by its OpenType tag, and where
/// `font-variation-settings` sets it.
pub const Variation = extern struct {
    tag: [4]u8 = @splat(0),
    value: f32 = 0,
};

/// A list of OpenType features, as `font-feature-settings` (css-fonts-4
/// §7.1) or the functions of `font-variant-alternates` (§6.8) give one, or
/// of the axes that `font-variation-settings` (§8.2) sets, named by a hash of
/// its entries, as a `Family` names a list of families, so that a text that
/// sets one carries four bytes and declaring text never calls the stack. The stack learns the entries behind a hash
/// from `System.addFeatures`, and shapes with no features for a list it
/// was never told. `none` is the empty list.
pub const FeatureList = enum(u32) {
    none = 0,
    _,

    pub const Entry = union(enum) {
        /// A feature and its value, as `font-feature-settings` gives it.
        setting: Setting,
        /// One name that a function of `font-variant-alternates` gives,
        /// whose values the family's `@font-feature-values` holds.
        alternate: Alternate,
        /// An axis and its value, as `font-variation-settings` gives it.
        variation: Variation,
    };

    /// The list of `entries`, in order.
    pub fn of(entries: []const Entry) FeatureList {
        var builder: Builder = .{};
        for (entries) |entry| builder.add(entry);
        return builder.final();
    }

    /// Makes a list one entry at a time, as `of` makes it at once, so that
    /// a reader of a list of any length keeps none of its entries to know
    /// it. Modelled on the streaming `update` and `final` of
    /// std/hash/wyhash.zig, as `Family.Builder` is.
    pub const Builder = struct {
        hasher: std.hash.Wyhash = .init(0),
        len: usize = 0,

        pub fn add(builder: *Builder, entry: Entry) void {
            switch (entry) {
                .setting => |setting| {
                    builder.hasher.update(&.{0});
                    builder.hasher.update(std.mem.asBytes(&setting));
                },
                .alternate => |alternate| {
                    builder.hasher.update(&.{ 1, @backingInt(alternate.kind) });
                    builder.hasher.update(alternate.name);
                    // A separator, so that two names never read as one.
                    builder.hasher.update(&.{0});
                },
                .variation => |variation| {
                    builder.hasher.update(&.{2});
                    builder.hasher.update(std.mem.asBytes(&variation));
                },
            }
            builder.len += 1;
        }

        /// The list of the entries added, which is `none` for no entry and
        /// never `none` for one or more.
        pub fn final(builder: *Builder) FeatureList {
            if (builder.len == 0) return .none;
            const hash: u32 = @truncate(builder.hasher.final());
            return @fromBackingInt(hash | (1 << 31));
        }
    };
};

/// The palette in which a color font draws, as `font-palette` (css-fonts-4
/// §9.1) gives one: the font's first, the first that it marks for a light or a
/// dark background, or one of a sheet, named by a hash as a `Family` names a
/// list. A stack draws one that neither `System.setPalettes` nor
/// `System.addPaletteMix` told it of as `normal`.
pub const Palette = enum(u32) {
    normal = 0,
    light = 1,
    dark = 2,
    _,

    /// The palette that `@font-palette-values` defines under `name`.
    pub fn named(name: []const u8) Palette {
        return fromHash(std.hash.Wyhash.hash(0, name));
    }

    fn fromHash(hash: u64) Palette {
        return @fromBackingInt(@as(u32, @truncate(hash)) | (1 << 31));
    }
};

/// What a `@font-palette-values` rule (css-fonts-4 §9.2) says of the fonts of
/// one family: a palette of theirs, and the colors it changes in it.
pub const PaletteValues = struct {
    palette: Palette,
    family: []const u8,
    base: Base = .{ .index = 0 },
    /// The last of two for one index wins, and one past the palette's colors
    /// changes nothing.
    overrides: []const Override = &.{},

    pub const Base = union(enum) { light, dark, index: u32 };

    pub const Override = struct { index: u32, color: Color };

    pub fn eql(a: PaletteValues, b: PaletteValues) bool {
        if (a.palette != b.palette or !std.meta.eql(a.base, b.base) or !std.mem.eql(u8, a.family, b.family) or a.overrides.len != b.overrides.len) return false;
        for (a.overrides, b.overrides) |x, y| if (!std.meta.eql(x, y)) return false;
        return true;
    }
};

/// A `palette-mix()` (css-fonts-4 §9.1), whose every color mixes those of the
/// same index in its parts, as `color-mix()` does.
pub const PaletteMix = struct {
    method: css_color.Method = .{},
    parts: []const Part,

    /// A palette and its percentage, from 0 to 100, or null where the others
    /// leave it one.
    pub const Part = struct { palette: Palette, percentage: ?f64 = null };

    /// The palette that stands for the mix in a text.
    pub fn palette(mix: PaletteMix) Palette {
        var hasher: std.hash.Wyhash = .init(1);
        hasher.update(&.{ @backingInt(mix.method.space), @backingInt(mix.method.hue) });
        for (mix.parts) |part| {
            hasher.update(std.mem.asBytes(&@backingInt(part.palette)));
            // No percentage is under 0.
            const percentage: f64 = part.percentage orelse -1;
            hasher.update(std.mem.asBytes(&percentage));
        }
        return .fromHash(hasher.final());
    }
};

/// The lists of features and the palettes that texts name by their hash.
pub const Names = struct {
    features: std.array_hash_map.Auto(FeatureList, void) = .empty,
    palettes: std.array_hash_map.Auto(Palette, void) = .empty,

    pub const empty: Names = .{};

    pub fn deinit(names: *Names, gpa: std.mem.Allocator) void {
        names.features.deinit(gpa);
        names.palettes.deinit(gpa);
        names.* = undefined;
    }

    pub fn count(names: *const Names) usize {
        return names.features.count() + names.palettes.count();
    }

    /// Adds what a text of `variant` names.
    pub fn note(names: *Names, gpa: std.mem.Allocator, variant: *const Variant) std.mem.Allocator.Error!void {
        for ([_]FeatureList{ variant.settings, variant.alternates, variant.variations }) |list| {
            if (list != .none) try names.features.put(gpa, list, {});
        }
        if (variant.palette != .normal) try names.palettes.put(gpa, variant.palette, {});
    }
};

/// A function of `font-variant-alternates` (css-fonts-4 §6.8) and one name
/// it gives, which a block of `@font-feature-values` of the same kind
/// gives values for the families it names (§6.9).
pub const Alternate = struct {
    kind: Kind,
    name: []const u8,

    /// The function, and the block of `@font-feature-values` that gives
    /// its names values.
    pub const Kind = enum(u8) {
        /// `stylistic()`, the feature `salt`.
        stylistic,
        /// `styleset()`, a feature from `ss01` to `ss20` for each value.
        styleset,
        /// `character-variant()`, the feature `cvNN` of its first value
        /// at its second.
        character_variant,
        /// `swash()`, the features `swsh` and `cswh`.
        swash,
        /// `ornaments()`, the feature `ornm`.
        ornaments,
        /// `annotation()`, the feature `nalt`.
        annotation,
    };
};

/// What a sheet's `@font-feature-values` (css-fonts-4 §6.9) says of one
/// name: the family it serves, the kind of block that gives it, and its
/// values.
pub const FeatureValues = struct {
    family: []const u8,
    kind: Alternate.Kind,
    name: []const u8,
    values: []const u32,
};

/// The keyword features of `font-variant-*` and `font-kerning`, each at 0
/// for `normal`, packed as std/coff.zig packs a section's flags.
pub const Features = bitpack struct(u32) {
    common_ligatures: Toggle = .normal,
    discretionary_ligatures: Toggle = .normal,
    historical_ligatures: Toggle = .normal,
    contextual: Toggle = .normal,
    caps: Caps = .normal,
    figures: Figures = .normal,
    figure_spacing: FigureSpacing = .normal,
    fractions: Fractions = .normal,
    ordinal: bool = false,
    slashed_zero: bool = false,
    east_asian: EastAsian = .normal,
    east_asian_width: EastAsianWidth = .normal,
    ruby: bool = false,
    position: Position = .normal,
    kerning: Kerning = .auto,
    /// `historical-forms` of `font-variant-alternates`, the feature `hist`.
    historical_forms: bool = false,
    emoji: Emoji = .normal,

    /// A feature that `font-variant-ligatures` turns on or off, or leaves
    /// to the font.
    pub const Toggle = enum(u2) { normal, on, off };
    /// `font-variant-caps`.
    pub const Caps = enum(u3) { normal, small_caps, all_small_caps, petite_caps, all_petite_caps, unicase, titling_caps };
    /// The figures of `font-variant-numeric`: `lining-nums` or
    /// `oldstyle-nums`.
    pub const Figures = enum(u2) { normal, lining, oldstyle };
    /// `proportional-nums` or `tabular-nums`.
    pub const FigureSpacing = enum(u2) { normal, proportional, tabular };
    /// `diagonal-fractions` or `stacked-fractions`.
    pub const Fractions = enum(u2) { normal, diagonal, stacked };
    /// The variant of `font-variant-east-asian`.
    pub const EastAsian = enum(u3) { normal, jis78, jis83, jis90, jis04, simplified, traditional };
    /// `full-width` or `proportional-width`.
    pub const EastAsianWidth = enum(u2) { normal, full_width, proportional_width };
    /// `font-variant-position`.
    pub const Position = enum(u2) { normal, sub, super };
    /// `font-kerning`.
    pub const Kerning = enum(u2) { auto, normal, none };
    /// `font-variant-emoji` (css-fonts-4 §9.3): whether a character that
    /// Unicode gives both an emoji and a text presentation shows as either
    /// as its variation selector or its font says, as text, as emoji, or
    /// as Unicode presents it by default.
    pub const Emoji = enum(u2) { normal, text, emoji, unicode };
};

/// How a character shows: as text, in the color of its run, or as emoji,
/// in a face's own colors.
pub const Presentation = enum { text, emoji };

/// How `code_point` shows by default, by Unicode's emoji data (UTS #51
/// §1.4.1), or null for a character that has no emoji variation sequence,
/// which css-fonts-4 §9.3 leaves out of `font-variant-emoji`: `.emoji` for
/// one whose Emoji_Presentation is true, and `.text` for any other.
pub fn emojiDefault(code_point: u21) ?Presentation {
    if (!uucode.get(.is_emoji_vs_base, code_point)) return null;
    return if (uucode.get(.is_emoji_presentation, code_point)) .emoji else .text;
}

/// Whether `code_point` shows as emoji where nothing says how it shows:
/// one whose Emoji_Presentation is true (UTS #51 §1.4.1), with or without
/// an emoji variation sequence, as a pictograph, a regional indicator or a
/// skin tone is.
pub fn isEmojiByDefault(code_point: u21) bool {
    return uucode.get(.is_emoji_presentation, code_point);
}

/// How wide a face is, as css-fonts-4's `font-width` gives it, in
/// hundredths of a percent of the normal width from 50% to 200%, with the
/// names CSS gives nine of them.
pub const Stretch = enum(u16) {
    ultra_condensed = 5000,
    extra_condensed = 6250,
    condensed = 7500,
    semi_condensed = 8750,
    normal = 10000,
    semi_expanded = 11250,
    expanded = 12500,
    extra_expanded = 15000,
    ultra_expanded = 20000,
    _,

    /// The width of `value` percent, clamped to the range CSS allows.
    pub fn of(value: f32) Stretch {
        return @fromBackingInt(@intFromFloat(@round(std.math.clamp(value, 50, 200) * 100)));
    }

    pub fn percent(stretch: Stretch) f32 {
        return @as(f32, @floatFromInt(@backingInt(stretch))) / 100;
    }
};

/// What a face that lacks a weight, a slant or small capitals may have
/// made up for it: css-fonts-4's `font-synthesis` (§2.8), each true where
/// the property says `none`.
pub const Synthesis = bitpack struct(u8) {
    no_weight: bool = false,
    no_style: bool = false,
    no_small_caps: bool = false,
    no_position: bool = false,
    /// `oblique-only`: a slant is made up for `oblique` alone, and an oblique
    /// face draws an `italic` text only where its family has no other.
    oblique_only: bool = false,
    unused: u3 = 0,
};

/// What the core asks of a stack that shapes with a variant, beyond the
/// variant itself: whether room opens between the letters of the run, where
/// css-text-3 §8.2 asks that optional ligatures be off.
pub const ShapeOptions = struct {
    variant: *const Variant = &.none,
    is_letter_spaced: bool = false,
    /// Whether the glyphs stand upright one below the other in a vertical
    /// line, by the font's vertical metrics and forms. A glyph's `x` and its
    /// advance then run down the line, and its `y` runs to the left from the
    /// middle of the line.
    is_upright: bool = false,
    /// The width of the glyphs the run takes where the font has them.
    width: Width = .proportional,

    /// Glyphs drawn for a share of an em: the features `hwid`, `twid` and
    /// `qwid`.
    pub const Width = enum { proportional, half, third, quarter };
};

/// A font file that an app hands the stack, by the name a sheet's `src:
/// url()` gives it in `@font-face`.
pub const File = struct {
    name: []const u8 = "",
    bytes: []const u8,
};

/// A face that a sheet's `@font-face` rule (css-fonts-4 §4) offers under a
/// family name: where its font comes from, and the weights, the slant and
/// the widths it serves, which matching reads in place of the font's own.
pub const FaceRule = struct {
    family: []const u8,
    /// Each source in order, of which the first the stack can load serves.
    sources: []const Source,
    /// The range of weights it serves, as `font-weight` with one or two
    /// values gives it, or null for `auto`, the descriptor's initial value:
    /// the face is matched as one of `normal` weight, and a variable font
    /// takes any weight its axis has (css-fonts-4 §4.4).
    weight: ?[2]Font.Weight = null,
    /// The style it serves, as `font-style` gives it.
    style: Style = .auto,
    /// The range of widths it serves, or null for `auto`.
    stretch: ?[2]Stretch = null,
    /// The characters it may draw, as `unicode-range` gives them
    /// (css-fonts-4 §4.5), in any order. Empty for every character, the
    /// descriptor's initial value.
    ranges: []const Range = &.{},
    /// The features that its descriptor `font-feature-settings` gives
    /// every run in the face (css-fonts-4 §4.8), under those of each
    /// property (§7.2), as the list a stack was told the entries of. None
    /// for `normal`, the descriptor's initial value.
    features: FeatureList = .none,
    /// The axes that its descriptor `font-variation-settings` sets, under
    /// those of the property (§7.2), or none.
    variations: FeatureList = .none,
    /// The share of the font size its glyphs and metrics are drawn at, as
    /// `size-adjust` gives it (css-fonts-5 §4.4), which `font-size-adjust`
    /// overrides.
    size_adjust: f32 = 1,
    overrides: Overrides = .{},

    /// The metrics of its line that take the place of the font's, each as a
    /// share of the size the face is drawn at, or null for `normal`:
    /// `ascent-override`, `descent-override` and `line-gap-override`
    /// (css-fonts-4 §4.11).
    pub const Overrides = struct {
        ascent: ?f32 = null,
        descent: ?f32 = null,
        line_gap: ?f32 = null,
    };

    /// A run of code points, both ends included, as one item of
    /// `unicode-range` names it.
    pub const Range = struct {
        first: u21,
        last: u21,

        /// The last code point of Unicode, past which no range reaches.
        pub const max = 0x10FFFF;

        /// Sorts `ranges` and joins those that overlap or touch, in
        /// place, and returns what is left of them, which `holds` reads.
        /// Ranges that hold every code point come back as none, which
        /// says the same, and a range that ends before it starts holds
        /// nothing and goes.
        pub fn normalize(ranges: []Range) []Range {
            std.mem.sort(Range, ranges, {}, startsBefore);
            var len: usize = 0;
            for (ranges) |range| {
                if (range.last < range.first) continue;
                if (len != 0 and range.first <= @as(u32, ranges[len - 1].last) + 1) {
                    ranges[len - 1].last = @max(ranges[len - 1].last, range.last);
                } else {
                    ranges[len] = range;
                    len += 1;
                }
            }
            if (len == 1 and ranges[0].first == 0 and ranges[0].last >= max) return ranges[0..0];
            return ranges[0..len];
        }

        fn startsBefore(_: void, a: Range, b: Range) bool {
            return a.first < b.first;
        }

        /// Whether `ranges`, as `normalize` returned them, hold
        /// `code_point`. No range holds every code point.
        pub fn holds(ranges: []const Range, code_point: u21) bool {
            if (ranges.len == 0) return true;
            return std.sort.binarySearch(Range, ranges, code_point, order) != null;
        }

        /// Where `code_point` lies against `range`, as
        /// `std.sort.binarySearch` asks.
        fn order(code_point: u21, range: Range) std.math.Order {
            if (code_point < range.first) return .lt;
            if (code_point > range.last) return .gt;
            return .eq;
        }
    };

    /// A style as the descriptor `font-style` gives it (css-fonts-4
    /// §4.6), which tells an italic face from an oblique one, as matching
    /// does (§5.2).
    pub const Style = union(enum) {
        /// Matched as `normal`, and a variable font takes any slant its
        /// axis has.
        auto,
        normal,
        italic,
        /// The angles in degrees an oblique face serves, the lesser first.
        oblique: [2]i8,
    };

    pub const Source = union(enum) {
        /// A face installed on the machine, by its full or PostScript name.
        local: []const u8,
        /// A file the app handed over.
        url: Url,
    };

    /// A file of a `url()` source, by its name, with the metadata of its
    /// `integrity()` modifier (css-values-5 §4.1.1), which a file must
    /// match to load.
    pub const Url = struct {
        name: []const u8,
        /// Empty when the source has no `integrity()`, and so matches
        /// every file.
        integrity: []const u8 = "",

        /// The hash functions of Subresource Integrity, weakest first.
        const Hash = enum { sha256, sha384, sha512 };

        /// Whether `bytes` pass the check of Subresource Integrity §3.3.4:
        /// metadata that names no hash function it knows passes them, and
        /// otherwise a value of the strongest function it names must be
        /// the base64 of their digest.
        pub fn matches(url: Url, bytes: []const u8) bool {
            var strongest: ?Hash = null;
            var items = std.mem.tokenizeAny(u8, url.integrity, metadata_spaces);
            while (items.next()) |item| {
                const hash, _ = itemOf(item) orelse continue;
                if (strongest == null or @backingInt(hash) > @backingInt(strongest.?)) strongest = hash;
            }
            const hash = strongest orelse return true;
            var digest_buffer: [std.crypto.hash.sha2.Sha512.digest_length]u8 = undefined;
            const digest: []const u8 = switch (hash) {
                inline else => |tag| digest: {
                    const Function = switch (tag) {
                        .sha256 => std.crypto.hash.sha2.Sha256,
                        .sha384 => std.crypto.hash.sha2.Sha384,
                        .sha512 => std.crypto.hash.sha2.Sha512,
                    };
                    const out = digest_buffer[0..Function.digest_length];
                    Function.hash(bytes, out, .{});
                    break :digest out;
                },
            };
            var encoded_buffer: [std.base64.standard.Encoder.calcSize(digest_buffer.len)]u8 = undefined;
            const encoded = std.base64.standard.Encoder.encode(&encoded_buffer, digest);
            items.reset();
            while (items.next()) |item| {
                const item_hash, const value = itemOf(item) orelse continue;
                if (item_hash == hash and std.mem.eql(u8, value, encoded)) return true;
            }
            return false;
        }

        /// The ASCII whitespace of the Infra standard, on which §3.3.2
        /// splits the metadata.
        const metadata_spaces = " \t\n\x0c\r";

        /// The hash function and the value of one item of the metadata
        /// (§3.3.2): the item before any `?` of options, split on `-`.
        /// Null when it names no function that §2 knows, in any case.
        fn itemOf(item: []const u8) ?struct { Hash, []const u8 } {
            const expression = item[0 .. std.mem.findScalar(u8, item, '?') orelse item.len];
            var parts = std.mem.splitScalar(u8, expression, '-');
            const name = parts.first();
            for (std.enums.values(Hash)) |hash| {
                if (std.ascii.eqlIgnoreCase(name, @tagName(hash))) return .{ hash, parts.next() orelse "" };
            }
            return null;
        }
    };
};

/// Vertical metrics of a face at one size, in device pixels. `ascent` and
/// `descent` are distances from the baseline, both positive.
pub const Metrics = struct {
    ascent: f32,
    descent: f32,
    line_gap: f32,
};

/// A line across a text by which a box and its glyphs stand with others, as
/// css-inline-3's `alignment-baseline` and `dominant-baseline` name them (§4).
pub const Baseline = enum(u4) {
    /// The dominant baseline of the parent, `alignment-baseline: baseline`, or
    /// that of the writing mode, `dominant-baseline: auto`.
    auto,
    alphabetic,
    /// The under edge of the square of an ideograph.
    ideographic,
    /// The middle between that edge and the one over it.
    central,
    mathematical,
    hanging,
    /// Halfway up the lowercase letters.
    middle,
    text_top,
    text_bottom,
};

/// How far the baselines of a face stand above the zero of its glyphs at one
/// size, in device pixels (css-inline-3 §3.2).
pub const Baselines = struct {
    alphabetic: f32 = 0,
    mathematical: f32,
    hanging: f32,
    /// The under and the over edge of the square of an ideograph, or null for a
    /// face that gives neither.
    ideographic: ?[2]f32 = null,
};

/// What a face says, at one size in device pixels, of the lines CSS Text
/// Decoration draws with its text, as OpenType's `post` and `OS/2` tables
/// give them and Skia reads them for WebKit. A thickness of 0 is one the
/// face does not give, and its position is then 0 too.
pub const DecorationMetrics = struct {
    /// How far below the baseline the top of the underline lies.
    underline_position: f32 = 0,
    underline_thickness: f32 = 0,
    /// How far above the baseline the top of the strikeout lies.
    strikeout_position: f32 = 0,
    strikeout_thickness: f32 = 0,
};

/// One glyph of a shaped line, in visual order. Positions are in device
/// pixels from the line's origin on the baseline, with y growing downward.
pub const ShapedGlyph = struct {
    glyph: u32,
    /// The face the glyph comes from, which differs from the requested one
    /// when the stack fell back.
    font: FontId,
    x: f32,
    y: f32,
    advance: f32,
    /// The byte offset in the line of the text this glyph came from.
    cluster: u32,
    /// How far past `x` the origin of a glyph that stands upright in a vertical
    /// line lies, along the line. Its room starts at `x`, as any glyph's does.
    /// Undefined from a shaping whose glyphs do not stand upright.
    drop: f16 = 0,
};

/// One rasterized glyph: a face, a glyph, a size in sixty-fourths of a device
/// pixel, and an offset in quarters of a pixel: to the right, or down for a
/// face whose glyphs are turned.
pub const GlyphKey = struct {
    font: FontId,
    glyph: u32,
    size: u32,
    subpixel_x: u2,

    /// The largest size a key holds. Text of a larger one is shaped at it, as
    /// in WebKit on FreeType. Blink takes no font past 10,000 pixels, and Gecko
    /// draws none past 2,000.
    pub const max_size = 32_767 * 64;

    /// The key's size for a font size in device pixels.
    pub fn sizeFromPixels(px: f32) u32 {
        const size = px * 64;
        return @round(if (size < max_size) size else max_size);
    }
};

/// The bitmap of one glyph. `bearing_x` and `bearing_y` are the offsets from
/// the glyph's origin on the baseline to the bitmap's top-left corner, with y
/// growing downward.
pub const GlyphImage = struct {
    width: u16,
    height: u16,
    bearing_x: i16,
    bearing_y: i16,
    format: scene.AtlasFormat,
};

/// Fails to compile unless `Stack` is a text stack. A stack declares:
///
///     Options, a struct whose fields all have defaults
///     init(gpa: Allocator, io: std.Io, options: Options) !Stack
///     deinit(stack: *Stack) void
///     matchFont(stack: *Stack, font: Font) !FontId
///     metrics(stack: *Stack, font: FontId, px: f32) Metrics
///     shape(stack: *Stack, gpa: Allocator, line: []const u8, font: FontId, px: f32, direction: Direction, out: *std.ArrayList(ShapedGlyph)) !void
///     rasterize(stack: *Stack, gpa: Allocator, key: GlyphKey, out: *std.ArrayList(u8)) !GlyphImage
///
/// `px` is the font size in device pixels. `shape` appends the glyphs of one
/// run of UTF-8 with no line break in it, all at one embedding level, which
/// reads in `direction`: in visual order, so a run that reads right to left
/// comes out with its last character first, and with each character that
/// has a Bidi_Mirroring_Glyph drawn as that glyph in such a run, as rule L4
/// of UAX #9 asks. The core finds the runs and puts them in order.
/// `rasterize` appends the bitmap row by row: one byte a texel for `a8`,
/// four for `rgba8`.
///
/// A stack that chooses fonts as CSS does declares more, each of which the
/// core calls only where the stack has it:
///
///     matchVariant(stack: *Stack, font: Font, variant: *const Variant) !FontId
///     matched(stack: *const Stack, font: Font, variant: *const Variant) ?FontId
///     isCrowded(stack: *const Stack) bool
///     closeFaces(stack: *Stack, used: *FaceSet) !void
///     shapeWith(stack: *Stack, gpa: Allocator, line: []const u8, font: FontId, px: f32, direction: Direction, options: ShapeOptions, out: *std.ArrayList(ShapedGlyph)) !void
///     addFamily(stack: *Stack, family: Family, entries: []const Family.Entry) !bool
///     addFile(stack: *Stack, file: File) !void
///     addFaceRule(stack: *Stack, rule: FaceRule) !bool
///     addFeatures(stack: *Stack, list: FeatureList, entries: []const FeatureList.Entry) !bool
///     addFeatureValues(stack: *Stack, values: FeatureValues) !bool
///     setPalettes(stack: *Stack, palettes: []const PaletteValues) !bool
///     addPaletteMix(stack: *Stack, mix: PaletteMix) !bool
///     nameFeatures(stack: *Stack, list: FeatureList, entries: []const FeatureList.Entry) !void
///     namePaletteMix(stack: *Stack, mix: PaletteMix) !void
///     hasManyNames(stack: *const Stack) bool
///     retainNames(stack: *Stack, gpa: Allocator, used: *Names) !void
///     familyNames(stack: *Stack, gpa: Allocator, out: *std.ArrayList([]const u8)) !void
///
/// `matchVariant` finds the face for a font and the variant of a text that
/// sets one, and `shapeWith` shapes a run with the variant's features.
/// `matched` gives the face that either found before, `isCrowded` says that so
/// many are open that some may be of no use, and `closeFaces` closes those that
/// no face in `used` needs, and adds to `used` those that one does.
/// `addFamily` tells the stack the names of a list, `addFile` gives it a
/// font file the app holds, `addFaceRule` a sheet's `@font-face`,
/// `addFeatures` the entries of a list of features, `addFeatureValues` one
/// name of a sheet's `@font-feature-values`, `setPalettes` the
/// palettes of a sheet's `@font-palette-values`, in place of those before,
/// `addPaletteMix` one `palette-mix()`, and `familyNames` lists the families a
/// font may name. Each that adds returns whether the stack
/// learned something, which one it holds already does not, except
/// `addFile`, and the first three forget the face they found for a font
/// they may now match anew. `nameFeatures` and `namePaletteMix` tell it what a
/// value computed to, before a text has it. A value that moves computes to
/// another in each frame, so `hasManyNames` says that so many were told that
/// some may be of no use, and `retainNames` forgets those that neither `used`
/// nor a sheet names. It may add to `used`.
pub fn check(comptime Stack: type) void {
    inline for (.{ "Options", "init", "deinit", "matchFont", "metrics", "shape", "rasterize" }) |name| {
        if (!@hasDecl(Stack, name)) @compileError(@typeName(Stack) ++ " is not a text stack: it has no `" ++ name ++ "`");
    }
}

/// A line that `System.line` found or shaped: a text in one font, at one
/// size, with one distance between its rows. A reference to a line that was
/// evicted since reads as a miss.
pub const LineRef = struct {
    index: u32,
    generation: u32,

    /// A reference to no line.
    pub const none: LineRef = .{ .index = std.math.maxInt(u32), .generation = 0 };
};

/// Where `System.emit` draws a line, and how.
pub const EmitOptions = struct {
    /// The top-left corner of the first row, in logical pixels, on a device
    /// pixel.
    origin: geometry.Point = .{},
    /// How far the corner of the text's box stood from `origin` before
    /// layout put it on a device pixel, which each glyph rounds from.
    corner: LineCache.Corner = .{},
    /// The color of the text. A color glyph keeps its own colors and takes
    /// the alpha.
    color: geometry.Color,
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// The width the rows wrap to, in device pixels, as `System.measure`
    /// takes it. Null leaves only the hard line breaks.
    width: ?f32 = null,
    /// What becomes of a row that does not fit `width`: whether rows wrap,
    /// how many are kept, and whether a cut row ends in an ellipsis.
    cut: wrap.Cut = .{},
};

/// A text stack and the caches in front of it: the line cache, wrapping, the
/// atlas and glyph records.
pub const System = @import("text/system.zig").System;
pub const Atlas = @import("text/Atlas.zig");
pub const LineCache = @import("text/LineCache.zig");
pub const autospace = @import("text/autospace.zig");
pub const hanging = @import("text/hanging.zig");
pub const bidi = @import("text/bidi.zig");
pub const emphasis = @import("text/emphasis.zig");
pub const line_break = @import("text/line_break.zig");
pub const spacing = @import("text/spacing.zig");
pub const transform = @import("text/transform.zig");
pub const vertical = @import("text/vertical.zig");
pub const white_space_trim = @import("text/white_space_trim.zig");
pub const wrap = @import("text/wrap.zig");

test FontId {
    const font = FontId.fromIndex(7).?;
    try std.testing.expectEqual(Turn.none, font.turn());
    try std.testing.expectEqual(font, font.face());
    for ([_]Turn{ .clockwise, .counterclockwise }) |way| {
        try std.testing.expectEqual(way, font.turned(way).turn());
        try std.testing.expectEqual(font, font.turned(way).face());
    }
    try std.testing.expect(FontId.fromIndex(FontId.max_count - 1) != null);
    try std.testing.expectEqual(null, FontId.fromIndex(FontId.max_count));
}

test Family {
    try std.testing.expect(Family.named("Inter") != Family.named("Iosevka"));
    try std.testing.expect(Family.named("Inter") != .sans);
    try std.testing.expectEqual(Family.named("Inter"), Family.named("Inter"));
    try std.testing.expectEqual(Family.named("Inter"), Family.named("INTER"));

    // A list falls back to the first generic family it names, or to sans.
    const code: Family = .list(&.{ .{ .name = "Iosevka" }, .{ .generic = .mono }, .{ .generic = .serif } });
    try std.testing.expect(code.isList());
    try std.testing.expectEqual(Family.mono, code.generic());
    try std.testing.expectEqual(Family.sans, Family.named("Iosevka").generic());
    try std.testing.expect(code != Family.list(&.{ .{ .name = "Iosevka" }, .{ .generic = .mono } }));
    try std.testing.expect(Family.list(&.{ .{ .name = "a" }, .{ .name = "bc" } }) != Family.list(&.{ .{ .name = "ab" }, .{ .name = "c" } }));
    // A generic family alone is that family, and no list.
    try std.testing.expectEqual(Family.serif, Family.list(&.{.{ .generic = .serif }}));
    try std.testing.expect(!Family.serif.isList());
    // A name in parts is the name whole.
    var builder: Family.Builder = .{};
    builder.addNamePart("Liberation");
    builder.addNamePart(" ");
    builder.addNamePart("Serif");
    builder.endName();
    builder.addGeneric(.serif);
    try std.testing.expectEqual(Family.list(&.{ .{ .name = "Liberation Serif" }, .{ .generic = .serif } }), builder.final());
}

test "FaceRule.Url.matches" {
    const Url = FaceRule.Url;
    const sha256 = "sha256-ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=";
    const sha384 = "sha384-ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn";
    const sha512 = "sha512-3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==";
    // No metadata, or none that names a known function, passes anything.
    try std.testing.expect((Url{ .name = "a" }).matches("abc"));
    try std.testing.expect((Url{ .name = "a", .integrity = "md5-kAFQmDzST7DWlj99KOF/cg== sha1-qZk+NkcGgWq6PiVxeFDCbJzQ2J0=" }).matches("abc"));
    // Each function's digest of "abc", in base64.
    try std.testing.expect((Url{ .name = "a", .integrity = sha256 }).matches("abc"));
    try std.testing.expect((Url{ .name = "a", .integrity = sha384 }).matches("abc"));
    try std.testing.expect((Url{ .name = "a", .integrity = sha512 }).matches("abc"));
    try std.testing.expect(!(Url{ .name = "a", .integrity = sha384 }).matches("abd"));
    try std.testing.expect(!(Url{ .name = "a", .integrity = "sha384-AAAA" }).matches("abc"));
    // The function is named in any case, and options after `?` are passed
    // over, between any ASCII whitespace.
    try std.testing.expect((Url{ .name = "a", .integrity = "\t SHA384-ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn?x \n" }).matches("abc"));
    // Only the strongest function named counts: a matching sha256 beside
    // a wrong sha384 fails, and either of two sha384 values passes.
    try std.testing.expect(!(Url{ .name = "a", .integrity = sha256 ++ " sha384-AAAA" }).matches("abc"));
    try std.testing.expect((Url{ .name = "a", .integrity = "sha384-AAAA " ++ sha384 ++ " " ++ sha256 }).matches("abc"));
    // The value must be the base64 exactly, its padding too.
    try std.testing.expect(!(Url{ .name = "a", .integrity = sha256[0 .. sha256.len - 1] }).matches("abc"));
}

test "FaceRule.Range" {
    const Range = FaceRule.Range;
    // No range holds every character.
    try std.testing.expect(Range.holds(&.{}, 'a'));
    var ranges = [_]Range{
        .{ .first = 0x4E00, .last = 0x9FFF },
        .{ .first = 0x61, .last = 0x7A },
        .{ .first = 0x41, .last = 0x5A },
        .{ .first = 0x5B, .last = 0x60 },
        .{ .first = 0x70, .last = 0x80 },
        .{ .first = 9, .last = 3 },
    };
    // Sorted, with those that touch or overlap joined: A to U+80, and the
    // ideographs.
    const sorted = Range.normalize(&ranges);
    try std.testing.expectEqualSlices(Range, &.{ .{ .first = 0x41, .last = 0x80 }, .{ .first = 0x4E00, .last = 0x9FFF } }, sorted);
    try std.testing.expect(Range.holds(sorted, 'A'));
    try std.testing.expect(Range.holds(sorted, 0x80));
    try std.testing.expect(Range.holds(sorted, 0x4E00));
    try std.testing.expect(!Range.holds(sorted, ' '));
    try std.testing.expect(!Range.holds(sorted, 0x81));
    try std.testing.expect(!Range.holds(sorted, 0x1F600));
    // Ranges that hold every code point are no range.
    var whole = [_]Range{ .{ .first = 0x8000, .last = Range.max }, .{ .first = 0, .last = 0x7FFF } };
    try std.testing.expectEqual(0, Range.normalize(&whole).len);
}

test "Font.Weight" {
    const Weight = Font.Weight;
    try std.testing.expectEqual(Weight.regular, Weight.of(400));
    try std.testing.expectEqual(400, Weight.regular.number());
    // The default font's fields are all zero.
    try std.testing.expectEqual(0, @backingInt((Font{}).weight));
    try std.testing.expectEqual(0, @backingInt((Font{}).family));
    try std.testing.expectEqual(Weight.bold, Weight.of(700));
    try std.testing.expectEqual(1000, Weight.of(5000).number());
    try std.testing.expectEqual(4, Weight.of(1).number());
    try std.testing.expectEqual(452, Weight.of(450).number());
    // A number between two steps keeps to its side of 400 and of 500,
    // where §5.2 of css-fonts-4 turns its search.
    try std.testing.expectEqual(504, Weight.of(501).number());
    try std.testing.expectEqual(396, Weight.of(399).number());
    try std.testing.expectEqual(404, Weight.of(401).number());
    try std.testing.expectEqual(Weight.medium, Weight.of(499));
    try std.testing.expectEqual(Weight.medium, Weight.of(500));
    // The table of css-fonts-4 §2.2.1.
    for ([_][3]f32{ .{ 50, 400, 50 }, .{ 300, 400, 100 }, .{ 400, 700, 100 }, .{ 500, 700, 100 }, .{ 600, 900, 400 }, .{ 800, 900, 700 }, .{ 950, 950, 700 } }) |row| {
        try std.testing.expectEqual(Weight.of(row[1]), Weight.of(row[0]).bolder());
        try std.testing.expectEqual(Weight.of(row[2]), Weight.of(row[0]).lighter());
    }
    try std.testing.expect(Weight.semibold.isBold());
    try std.testing.expect(!Weight.medium.isBold());
}

test Variant {
    try std.testing.expect(Variant.none.isNone());
    var small_caps: Variant = .{};
    small_caps.features.caps = .small_caps;
    try std.testing.expect(!small_caps.isNone());
    try std.testing.expect(!small_caps.choosesFace());
    try std.testing.expect((Variant{ .stretch = .condensed }).choosesFace());
    try std.testing.expect((Variant{ .variations = .of(&.{.{ .variation = .{ .tag = "GRAD".*, .value = 88 } }}) }).choosesFace());
    try std.testing.expectEqual(Stretch.extra_condensed, Stretch.of(62.5));
    try std.testing.expectEqual(87.5, Stretch.semi_condensed.percent());
    try std.testing.expectEqual(Stretch.ultra_expanded, Stretch.of(400));
    try std.testing.expectEqual(4, @sizeOf(Features));
    // No padding, so that a variant's bytes key it.
    try std.testing.expectEqual(48, @sizeOf(Variant));
    try std.testing.expect(!(Variant{ .language_override = LanguageSystem.of("TRK").? }).choosesFace());
    try std.testing.expect((Variant{ .language_override = LanguageSystem.of("TRK").? }).overridesLanguage());
    try std.testing.expect(!Variant.none.overridesLanguage());
    try std.testing.expect((Variant{ .language = .of("ja") }).choosesFace());
    try std.testing.expect(!(Variant{ .language = .of("de") }).choosesFace());
    try std.testing.expect(!(Variant{ .language = .of("ja") }).isNone());
}

test LanguageSystem {
    try std.testing.expectEqualStrings("TRK ", &LanguageSystem.of("TRK").?.tag);
    try std.testing.expectEqualStrings("en  ", &LanguageSystem.of("en").?.tag);
    try std.testing.expectEqualStrings(" en ", &LanguageSystem.of(" en ").?.tag);
    try std.testing.expectEqualStrings("1 %X", &LanguageSystem.of("1 %X").?.tag);
    try std.testing.expect(!LanguageSystem.of("    ").?.isNormal());
    try std.testing.expectEqual(null, LanguageSystem.of(""));
    try std.testing.expectEqual(null, LanguageSystem.of("ENG  "));
    try std.testing.expectEqual(null, LanguageSystem.of("x\xc3\xb8x"));
    try std.testing.expect(LanguageSystem.normal.isNormal());
}

test Language {
    // Each subtag in its canonical case, from any case and either
    // separator, and a POSIX locale's code set and modifier passed over.
    try std.testing.expectEqual(Language{ .code = "zh\x00".*, .script = "Hant".*, .region = "HK\x00".* }, Language.of("ZH_hant-hk"));
    try std.testing.expectEqual(Language{ .code = "ja\x00".*, .region = "JP\x00".* }, Language.of("ja_JP.UTF-8@cjk"));
    try std.testing.expectEqual(Language{ .code = "es\x00".*, .region = "419".* }, Language.of("es-419"));
    try std.testing.expectEqual(Language{ .code = "yue".* }, Language.of("yue"));
    // An extended language subtag goes, and so does all from a variant on.
    try std.testing.expectEqual(Language{ .code = "zh\x00".*, .region = "CN\x00".* }, Language.of("zh-cmn-CN-x-private"));
    try std.testing.expectEqual(Language{ .code = "ca\x00".* }, Language.of("ca-valencia-ES"));
    for ([_][]const u8{ "", "C", "POSIX", "x-klingon", "i-default", "e2-US", "-" }) |tag| {
        try std.testing.expect(Language.of(tag).isNone());
    }
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("zh-Hant-HK", try std.mem.print(&buffer, "{f}", .{Language.of("zh-hant-hk")}));
    try std.testing.expectEqualStrings("sr-Latn", try std.mem.print(&buffer, "{f}", .{Language.of("sr_latn")}));
    try std.testing.expectEqualStrings("", try std.mem.print(&buffer, "{f}", .{Language.none}));
}

test "Language.han follows HarfBuzz's language systems of Han" {
    const Han = Language.Han;
    const cases = [_]struct { []const u8, ?Han }{
        .{ "ja", .japanese },                  .{ "ja-JP", .japanese },
        .{ "ko-KR", .korean },                 .{ "zh", .simplified_chinese },
        .{ "zh-CN", .simplified_chinese },     .{ "zh-Hans-HK", .simplified_chinese },
        .{ "zh-SG", .simplified_chinese },     .{ "zh-TW", .traditional_chinese },
        .{ "zh-Hant", .traditional_chinese },  .{ "cmn-Hant", .traditional_chinese },
        .{ "zh-Hant-HK", .hong_kong_chinese }, .{ "zh-HK", .hong_kong_chinese },
        .{ "zh-MO", .hong_kong_chinese },      .{ "yue", .hong_kong_chinese },
        .{ "en", null },                       .{ "und-Hant", null },
        .{ "", null },
    };
    for (cases) |case| {
        std.testing.expectEqual(case[1], Language.of(case[0]).han()) catch |err| {
            std.log.err("Language.of(\"{s}\").han()", .{case[0]});
            return err;
        };
    }
    for (std.enums.values(Han)) |han| try std.testing.expectEqual(han, han.language().han().?);
}

test "Language.writing follows the script subtag before the language" {
    const cases = [_]struct { []const u8, ?Language.Writing }{
        .{ "ja", .japanese },      .{ "ja-Hang", .korean },    .{ "ja-Latn", null },
        .{ "en-Hrkt", .japanese }, .{ "ain-Kana", .japanese }, .{ "zh-TW", .chinese },
        .{ "und-Bopo", .chinese }, .{ "ko-Kore", .korean },    .{ "en", null },
        .{ "", null },
    };
    for (cases) |case| {
        std.testing.expectEqual(case[1], Language.of(case[0]).writing()) catch |err| {
            std.log.err("Language.of(\"{s}\").writing()", .{case[0]});
            return err;
        };
    }
}

test "Language.listOf reads the user's languages as gettext does" {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var out: [4]Language = undefined;
    try std.testing.expectEqual(0, Language.listOf(&environ, &out).len);
    try environ.put("LANG", "C.UTF-8");
    try std.testing.expectEqual(0, Language.listOf(&environ, &out).len);
    try environ.put("LANG", "en_US.UTF-8");
    try environ.put("LC_MESSAGES", "ja_JP.UTF-8");
    try environ.put("LANGUAGE", "zh_TW:ja:zh_TW:fr");
    try std.testing.expectEqualSlices(Language, &.{ .of("zh-TW"), .of("ja"), .of("fr"), .of("ja-JP") }, Language.listOf(&environ, &out));
    // No more than `out` holds.
    try std.testing.expectEqualSlices(Language, &.{ .of("zh-TW"), .of("ja") }, Language.listOf(&environ, out[0..2]));
}

test FeatureList {
    try std.testing.expectEqual(FeatureList.none, FeatureList.of(&.{}));
    const liga_off: FeatureList.Entry = .{ .setting = .{ .tag = "liga".*, .value = 0 } };
    const ss01: FeatureList.Entry = .{ .setting = .{ .tag = "ss01".*, .value = 1 } };
    try std.testing.expect(FeatureList.of(&.{liga_off}) != .none);
    try std.testing.expect(FeatureList.of(&.{ liga_off, ss01 }) != FeatureList.of(&.{ ss01, liga_off }));
    const fancy: FeatureList.Entry = .{ .alternate = .{ .kind = .styleset, .name = "fancy" } };
    const fancy_swash: FeatureList.Entry = .{ .alternate = .{ .kind = .swash, .name = "fancy" } };
    try std.testing.expect(FeatureList.of(&.{fancy}) != FeatureList.of(&.{fancy_swash}));
    // An axis and a feature of one tag are two entries.
    const heavy: FeatureList.Entry = .{ .variation = .{ .tag = "wght".*, .value = 900 } };
    try std.testing.expect(FeatureList.of(&.{heavy}) != FeatureList.of(&.{.{ .setting = .{ .tag = "wght".*, .value = @bitCast(@as(f32, 900)) } }}));
}

test emojiDefault {
    try std.testing.expectEqual(null, emojiDefault('a'));
    // A digit starts a keycap sequence, and shows as text by default.
    try std.testing.expectEqual(Presentation.text, emojiDefault('1').?);
    try std.testing.expectEqual(Presentation.text, emojiDefault(0x263A).?);
    try std.testing.expectEqual(Presentation.emoji, emojiDefault(0x231B).?);
    // A grinning face has no variation sequence: it is emoji alone.
    try std.testing.expectEqual(null, emojiDefault(0x1F600));
}

test isEmojiByDefault {
    try std.testing.expect(isEmojiByDefault(0x1F600));
    // A regional indicator, a skin tone, and an hourglass.
    try std.testing.expect(isEmojiByDefault(0x1F1E9));
    try std.testing.expect(isEmojiByDefault(0x1F3FD));
    try std.testing.expect(isEmojiByDefault(0x231B));
    // A heavy black heart and a digit show as text until a selector says.
    try std.testing.expect(!isEmojiByDefault(0x2764));
    try std.testing.expect(!isEmojiByDefault('1'));
    try std.testing.expect(!isEmojiByDefault(0x4E2D));
}

test GlyphKey {
    try std.testing.expectEqual(832, GlyphKey.sizeFromPixels(13));
    try std.testing.expectEqual(1296, GlyphKey.sizeFromPixels(20.25));
}

test {
    _ = Atlas;
    _ = LineCache;
    _ = bidi;
    _ = @import("text/cursive.zig");
    _ = @import("text/element.zig");
    _ = @import("text/segment_break.zig");
    _ = @import("text/system.zig");
    _ = @import("text/line_marks.zig");
    _ = @import("text/test.zig");
    _ = @import("text/spacing_test.zig");
    _ = @import("text/clamp_test.zig");
    _ = @import("text/align_test.zig");
    _ = @import("text/cut_lines_test.zig");
    _ = @import("text/hanging_test.zig");
    _ = @import("text/wrap_inside_test.zig");
    _ = @import("text/decoration_break_test.zig");
    _ = @import("layout/block_column_test.zig");
    _ = @import("layout/block_item_test.zig");
    _ = @import("layout/flex_balance_test.zig");
    _ = @import("layout/float_shape_test.zig");
    _ = @import("layout/flows_test.zig");
    _ = @import("layout/part_pixels_test.zig");
    _ = @import("layout/scroll_origin_test.zig");
    _ = @import("layout/grid_again_test.zig");
    _ = @import("layout/track_motion.zig");
    _ = @import("layout/wrap_end_test.zig");
    _ = @import("layout/ruby_test.zig");
    _ = @import("text/white_space_test.zig");
    _ = spacing;
    _ = vertical;
    _ = @import("text/vertical_test.zig");
    _ = transform;
    _ = wrap;
    _ = @import("testing/Text.zig");
}
