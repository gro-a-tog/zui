//! The values of css-lists-3's numbering properties and `quotes`, and the
//! counter styles of css-counter-styles-3: the predefined ones of §6 and §7,
//! `@counter-style` rules and `symbols()`. Each `read` takes one
//! declaration's value tokens and gives null for a value it does not read,
//! leaving CSS-wide keywords to the caller.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const logical = @import("logical.zig");
const Index = @import("match/Index.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const css_values = @import("values.zig");
const grapheme = @import("../edit/grapheme.zig");
const Accepts = css_values.Accepts;
const Token = tokenizer.Token;

/// A counter style: one of those css-counter-styles-3 predefines, by its
/// tag, or one that the sheet defines, past them, as an index into a
/// `Registry`'s definitions. `none` is no style, and writes nothing.
pub const Style = enum(u16) {
    // §6.1 to §6.3: numeric, alphabetic and symbolic styles.
    decimal,
    decimal_leading_zero,
    arabic_indic,
    armenian,
    upper_armenian,
    lower_armenian,
    bengali,
    cambodian,
    khmer,
    cjk_decimal,
    devanagari,
    georgian,
    gujarati,
    gurmukhi,
    hebrew,
    kannada,
    lao,
    malayalam,
    mongolian,
    myanmar,
    oriya,
    persian,
    lower_roman,
    upper_roman,
    tamil,
    telugu,
    thai,
    tibetan,
    lower_alpha,
    lower_latin,
    upper_alpha,
    upper_latin,
    lower_greek,
    hiragana,
    hiragana_iroha,
    katakana,
    katakana_iroha,
    disc,
    circle,
    square,
    disclosure_open,
    disclosure_closed,
    // §6.4: fixed styles.
    cjk_earthly_branch,
    cjk_heavenly_stem,
    // §7: complex styles.
    japanese_informal,
    japanese_formal,
    korean_hangul_formal,
    korean_hanja_informal,
    korean_hanja_formal,
    simp_chinese_informal,
    simp_chinese_formal,
    trad_chinese_informal,
    trad_chinese_formal,
    cjk_ideographic,
    ethiopic_numeric,
    // Styles of the Ready-made Counter Styles note that browsers define.
    hangul,
    hangul_consonant,
    ethiopic_halehame_ti_er,
    ethiopic_halehame_ti_et,
    /// No style: `list-style-type: none` and `counter(name, none)`.
    none = std.math.maxInt(u16),
    _,

    /// How many styles are predefined.
    pub const predefined_len = @backingInt(Style.ethiopic_halehame_ti_et) + 1;

    /// Whether this is one of the bullets that WebKit paints as a shape of
    /// its own rather than as text, and that no sheet may define again
    /// (css-counter-styles-3 §3).
    pub fn isBullet(style: Style) bool {
        return switch (style) {
            .disc, .circle, .square, .disclosure_open, .disclosure_closed => true,
            else => false,
        };
    }
};

/// The algorithm a counter style writes a value by (css-counter-styles-3
/// §3.1), and the two of §7.1 that no descriptor can say.
pub const System = enum(u8) {
    cyclic,
    numeric,
    alphabetic,
    symbolic,
    additive,
    fixed,
    /// The longhand East Asian styles of §7.1: `symbols` holds the ten
    /// digits, the markers of ten, a hundred and a thousand, and those of ten
    /// thousand and a hundred million.
    longhand,
    /// `ethiopic-numeric` of §7.1.4.
    ethiopic,
    /// The disclosure triangles of §6.1, which point to where the lines end
    /// and to where the blocks do: `symbols` holds one for each
    /// `logical.Side`.
    points_along,
    points_across,

    /// Whether a negative value is written as its absolute value inside
    /// the style's `negative` sign (§3.3).
    fn usesNegative(system: System) bool {
        return switch (system) {
            .cyclic, .fixed, .points_along, .points_across => false,
            else => true,
        };
    }

    /// Whether what it writes follows the flow of the element.
    fn pointsBySide(system: System) bool {
        return system == .points_along or system == .points_across;
    }

    /// The range `auto` means (§3.5).
    fn autoLow(system: System) i64 {
        return switch (system) {
            .cyclic, .numeric, .fixed, .longhand, .points_along, .points_across => std.math.minInt(i64),
            .alphabetic, .symbolic, .ethiopic => 1,
            .additive => 0,
        };
    }
};

/// One symbol of `additive-symbols`, and the value it stands for.
pub const Additive = struct {
    weight: u32,
    symbol: []const u8,
};

/// The two ends of one range of `range`, each included. An infinite end is
/// the least or the greatest `i64`.
pub const Interval = struct {
    low: i64,
    high: i64,
};

/// What `speak-as` says a tool that reads the window speaks for a marker
/// (css-counter-styles-3 §3.9).
pub const SpeakAs = union(enum) {
    auto,
    bullets,
    numbers,
    words,
    spell_out,
    /// The representation in another style.
    style: Style,
};

/// What a counter style is: the value of each of its descriptors, with an
/// `extends` system already replaced by what it extends.
pub const Definition = struct {
    system: System,
    /// For `fixed`, the value of the first symbol.
    first: i32 = 1,
    symbols: []const []const u8 = &.{},
    /// By weight, the greatest first.
    additive: []const Additive = &.{},
    negative: [2][]const u8 = .{ "-", "" },
    prefix: []const u8 = "",
    suffix: []const u8 = ". ",
    /// Empty for `auto`.
    range: []const Interval = &.{},
    pad: Pad = .{},
    fallback: Style = .decimal,
    speak_as: SpeakAs = .auto,
    longhand: Longhand = .{},

    pub const Pad = struct {
        length: u32 = 0,
        symbol: []const u8 = "",
    };

    /// What a longhand style leaves out of a number and puts into it.
    pub const Longhand = struct {
        ones: Ones = .kept,
        /// Whether ten thousand is its marker with no digit.
        is_myriad_bare: bool = false,
        /// Whether zeros inside the number read as one zero.
        has_zeros: bool = false,
        /// Stands between two groups of four digits.
        separator: []const u8 = "",

        /// Where the digit one before a marker is left out.
        pub const Ones = enum { kept, dropped_in_teens, dropped };
    };

    fn isInRange(definition: *const Definition, value: i64) bool {
        if (definition.range.len == 0) return value >= definition.system.autoLow();
        for (definition.range) |interval| {
            if (value >= interval.low and value <= interval.high) return true;
        }
        return false;
    }

    /// The most bytes of one symbol.
    fn longestSymbol(definition: *const Definition) usize {
        var longest: usize = 0;
        for (definition.symbols) |symbol| longest = @max(longest, symbol.len);
        for (definition.additive) |additive| longest = @max(longest, additive.symbol.len);
        return longest;
    }
};

/// The most times a symbolic or an additive style writes symbols for one
/// value. A value that needs more takes the fallback style, as §3.1.3
/// lets a user agent.
pub const max_repeats = 60;

/// The most bytes a representation takes, which a longer one is cut to.
pub const max_written = 1024;

/// A predefined style's name and definition, in the order of `Style`.
const Predefined = struct {
    name: []const u8,
    definition: Definition,
};

fn digitsFrom(comptime first: u21) [10][]const u8 {
    @setEvalBranchQuota(10_000);
    var digits: [10][]const u8 = undefined;
    for (&digits, 0..) |*digit, i| digit.* = codePoint(first + i);
    return digits;
}

fn codePoint(comptime point: u21) []const u8 {
    comptime {
        var bytes: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(point, &bytes) catch unreachable;
        const final = bytes[0..len].*;
        return &final;
    }
}

/// The symbols of `text`, separated by spaces.
fn split(comptime text: []const u8) []const []const u8 {
    comptime {
        @setEvalBranchQuota(20 * text.len + 1000);
        var symbols: []const []const u8 = &.{};
        var it = std.mem.tokenizeScalar(u8, text, ' ');
        while (it.next()) |symbol| symbols = symbols ++ .{symbol};
        return symbols;
    }
}

/// The symbols of an alphabet of `len` code points from `first`.
fn alphabetFrom(comptime first: u21, comptime len: u21) []const []const u8 {
    comptime {
        @setEvalBranchQuota(1000 * len);
        var symbols: [len][]const u8 = undefined;
        for (&symbols, 0..) |*symbol, i| symbol.* = codePoint(first + i);
        const final = symbols;
        return &final;
    }
}

/// The additive symbols of an Armenian or a Georgian style, whose letters
/// stand for one to nine, ten to ninety, and so on, as `letters` lists them
/// from one up.
fn lettered(comptime letters: []const []const u8) []const Additive {
    comptime {
        var additive: [letters.len]Additive = undefined;
        for (letters, 0..) |letter, i| {
            const weight = (i % 9 + 1) * std.math.pow(u32, 10, i / 9);
            additive[letters.len - 1 - i] = .{ .weight = weight, .symbol = letter };
        }
        const final = additive;
        return &final;
    }
}

const ideographic_comma = "\u{3001}";
const ethiopic_colon = "\u{1366}";

fn numeric(comptime first: u21) Definition {
    return .{ .system = .numeric, .symbols = &digitsFrom(first) };
}

/// A Chinese or a Japanese longhand style over its extended range (§7.3),
/// which every counter's value is inside.
fn longhand(comptime digits: []const u8, comptime markers: []const u8, comptime negative: []const u8, comptime rules: Definition.Longhand) Definition {
    return .{
        .system = .longhand,
        .symbols = split(digits ++ " " ++ markers),
        .negative = .{ negative, "" },
        .suffix = ideographic_comma,
        .fallback = .cjk_decimal,
        .longhand = rules,
    };
}

/// A Korean longhand style over its extended range.
fn korean(comptime digits: []const u8, comptime markers: []const u8, comptime ones: Definition.Longhand.Ones) Definition {
    return .{
        .system = .longhand,
        .symbols = split(digits ++ " " ++ markers),
        .negative = .{ "마이너스 ", "" },
        .suffix = ", ",
        .longhand = .{ .ones = ones, .is_myriad_bare = ones == .dropped, .separator = " " },
    };
}

const roman_weights = [_]u32{ 1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1 };

fn roman(comptime symbols: []const u8) Definition {
    const letters = split(symbols);
    var additive: [roman_weights.len]Additive = undefined;
    for (&additive, roman_weights, letters) |*one, weight, letter| one.* = .{ .weight = weight, .symbol = letter };
    const final = additive;
    return .{ .system = .additive, .additive = &final, .range = &.{.{ .low = 1, .high = 3999 }} };
}

const ideographic_digits = "〇 一 二 三 四 五 六 七 八 九";
const zeroed_digits = "零 一 二 三 四 五 六 七 八 九";
const japanese_negative = "マイナス";
const trad_informal = longhand(zeroed_digits, "十 百 千 萬 億", "負", .{ .ones = .dropped_in_teens, .has_zeros = true });

/// The styles css-counter-styles-3 predefines, as its sheet of §6 and §7
/// writes them, in the order of `Style`'s tags.
const predefined = [Style.predefined_len]Predefined{
    .{ .name = "decimal", .definition = numeric('0') },
    .{ .name = "decimal-leading-zero", .definition = .{ .system = .numeric, .symbols = &digitsFrom('0'), .pad = .{ .length = 2, .symbol = "0" } } },
    .{ .name = "arabic-indic", .definition = numeric(0x660) },
    .{ .name = "armenian", .definition = .{ .system = .additive, .additive = lettered(alphabetFrom(0x531, 36)), .range = &.{.{ .low = 1, .high = 9999 }} } },
    .{ .name = "upper-armenian", .definition = .{ .system = .additive, .additive = lettered(alphabetFrom(0x531, 36)), .range = &.{.{ .low = 1, .high = 9999 }} } },
    .{ .name = "lower-armenian", .definition = .{ .system = .additive, .additive = lettered(alphabetFrom(0x561, 36)), .range = &.{.{ .low = 1, .high = 9999 }} } },
    .{ .name = "bengali", .definition = numeric(0x9E6) },
    .{ .name = "cambodian", .definition = numeric(0x17E0) },
    .{ .name = "khmer", .definition = numeric(0x17E0) },
    .{ .name = "cjk-decimal", .definition = .{ .system = .numeric, .symbols = split(ideographic_digits), .suffix = ideographic_comma, .range = &.{.{ .low = 0, .high = std.math.maxInt(i64) }} } },
    .{ .name = "devanagari", .definition = numeric(0x966) },
    .{ .name = "georgian", .definition = .{
        .system = .additive,
        .additive = lettered(split("\u{10D0} \u{10D1} \u{10D2} \u{10D3} \u{10D4} \u{10D5} \u{10D6} \u{10F1} \u{10D7} \u{10D8} \u{10D9} \u{10DA} \u{10DB} \u{10DC} \u{10F2} \u{10DD} \u{10DE} \u{10DF} " ++
            "\u{10E0} \u{10E1} \u{10E2} \u{10F3} \u{10E4} \u{10E5} \u{10E6} \u{10E7} \u{10E8} \u{10E9} \u{10EA} \u{10EB} \u{10EC} \u{10ED} \u{10EE} \u{10F4} \u{10EF} \u{10F0} \u{10F5}")),
        .range = &.{.{ .low = 1, .high = 19999 }},
    } },
    .{ .name = "gujarati", .definition = numeric(0xAE6) },
    .{ .name = "gurmukhi", .definition = numeric(0xA66) },
    .{ .name = "hebrew", .definition = .{
        .system = .additive,
        .additive = &.{
            .{ .weight = 10000, .symbol = "\u{5D9}\u{5F3}" }, .{ .weight = 9000, .symbol = "\u{5D8}\u{5F3}" }, .{ .weight = 8000, .symbol = "\u{5D7}\u{5F3}" },
            .{ .weight = 7000, .symbol = "\u{5D6}\u{5F3}" },  .{ .weight = 6000, .symbol = "\u{5D5}\u{5F3}" }, .{ .weight = 5000, .symbol = "\u{5D4}\u{5F3}" },
            .{ .weight = 4000, .symbol = "\u{5D3}\u{5F3}" },  .{ .weight = 3000, .symbol = "\u{5D2}\u{5F3}" }, .{ .weight = 2000, .symbol = "\u{5D1}\u{5F3}" },
            .{ .weight = 1000, .symbol = "\u{5D0}\u{5F3}" },  .{ .weight = 400, .symbol = "\u{5EA}" },         .{ .weight = 300, .symbol = "\u{5E9}" },
            .{ .weight = 200, .symbol = "\u{5E8}" },          .{ .weight = 100, .symbol = "\u{5E7}" },         .{ .weight = 90, .symbol = "\u{5E6}" },
            .{ .weight = 80, .symbol = "\u{5E4}" },           .{ .weight = 70, .symbol = "\u{5E2}" },          .{ .weight = 60, .symbol = "\u{5E1}" },
            .{ .weight = 50, .symbol = "\u{5E0}" },           .{ .weight = 40, .symbol = "\u{5DE}" },          .{ .weight = 30, .symbol = "\u{5DC}" },
            .{ .weight = 20, .symbol = "\u{5DB}" },           .{ .weight = 19, .symbol = "\u{5D9}\u{5D8}" },   .{ .weight = 18, .symbol = "\u{5D9}\u{5D7}" },
            .{ .weight = 17, .symbol = "\u{5D9}\u{5D6}" },    .{ .weight = 16, .symbol = "\u{5D8}\u{5D6}" },   .{ .weight = 15, .symbol = "\u{5D8}\u{5D5}" },
            .{ .weight = 10, .symbol = "\u{5D9}" },           .{ .weight = 9, .symbol = "\u{5D8}" },           .{ .weight = 8, .symbol = "\u{5D7}" },
            .{ .weight = 7, .symbol = "\u{5D6}" },            .{ .weight = 6, .symbol = "\u{5D5}" },           .{ .weight = 5, .symbol = "\u{5D4}" },
            .{ .weight = 4, .symbol = "\u{5D3}" },            .{ .weight = 3, .symbol = "\u{5D2}" },           .{ .weight = 2, .symbol = "\u{5D1}" },
            .{ .weight = 1, .symbol = "\u{5D0}" },
        },
        .range = &.{.{ .low = 1, .high = 10999 }},
    } },
    .{ .name = "kannada", .definition = numeric(0xCE6) },
    .{ .name = "lao", .definition = numeric(0xED0) },
    .{ .name = "malayalam", .definition = numeric(0xD66) },
    .{ .name = "mongolian", .definition = numeric(0x1810) },
    .{ .name = "myanmar", .definition = numeric(0x1040) },
    .{ .name = "oriya", .definition = numeric(0xB66) },
    .{ .name = "persian", .definition = numeric(0x6F0) },
    .{ .name = "lower-roman", .definition = roman("m cm d cd c xc l xl x ix v iv i") },
    .{ .name = "upper-roman", .definition = roman("M CM D CD C XC L XL X IX V IV I") },
    .{ .name = "tamil", .definition = numeric(0xBE6) },
    .{ .name = "telugu", .definition = numeric(0xC66) },
    .{ .name = "thai", .definition = numeric(0xE50) },
    .{ .name = "tibetan", .definition = numeric(0xF20) },
    .{ .name = "lower-alpha", .definition = .{ .system = .alphabetic, .symbols = alphabetFrom('a', 26) } },
    .{ .name = "lower-latin", .definition = .{ .system = .alphabetic, .symbols = alphabetFrom('a', 26) } },
    .{ .name = "upper-alpha", .definition = .{ .system = .alphabetic, .symbols = alphabetFrom('A', 26) } },
    .{ .name = "upper-latin", .definition = .{ .system = .alphabetic, .symbols = alphabetFrom('A', 26) } },
    .{ .name = "lower-greek", .definition = .{ .system = .alphabetic, .symbols = alphabetFrom(0x3B1, 17) ++ alphabetFrom(0x3C3, 7) } },
    .{ .name = "hiragana", .definition = .{
        .system = .alphabetic,
        .symbols = split("あ い う え お か き く け こ さ し す せ そ た ち つ て と な に ぬ ね の は ひ ふ へ ほ ま み む め も や ゆ よ ら り る れ ろ わ ゐ ゑ を ん"),
        .suffix = ideographic_comma,
    } },
    .{ .name = "hiragana-iroha", .definition = .{
        .system = .alphabetic,
        .symbols = split("い ろ は に ほ へ と ち り ぬ る を わ か よ た れ そ つ ね な ら む う ゐ の お く や ま け ふ こ え て あ さ き ゆ め み し ゑ ひ も せ す"),
        .suffix = ideographic_comma,
    } },
    .{ .name = "katakana", .definition = .{
        .system = .alphabetic,
        .symbols = split("ア イ ウ エ オ カ キ ク ケ コ サ シ ス セ ソ タ チ ツ テ ト ナ ニ ヌ ネ ノ ハ ヒ フ ヘ ホ マ ミ ム メ モ ヤ ユ ヨ ラ リ ル レ ロ ワ ヰ ヱ ヲ ン"),
        .suffix = ideographic_comma,
    } },
    .{ .name = "katakana-iroha", .definition = .{
        .system = .alphabetic,
        .symbols = split("イ ロ ハ ニ ホ ヘ ト チ リ ヌ ル ヲ ワ カ ヨ タ レ ソ ツ ネ ナ ラ ム ウ ヰ ノ オ ク ヤ マ ケ フ コ エ テ ア サ キ ユ メ ミ シ ヱ ヒ モ セ ス"),
        .suffix = ideographic_comma,
    } },
    .{ .name = "disc", .definition = .{ .system = .cyclic, .symbols = &.{"\u{2022}"}, .suffix = " " } },
    .{ .name = "circle", .definition = .{ .system = .cyclic, .symbols = &.{"\u{25E6}"}, .suffix = " " } },
    .{ .name = "square", .definition = .{ .system = .cyclic, .symbols = &.{"\u{25AA}"}, .suffix = " " } },
    .{ .name = "disclosure-open", .definition = .{ .system = .points_across, .symbols = &triangles, .suffix = " " } },
    .{ .name = "disclosure-closed", .definition = .{ .system = .points_along, .symbols = &triangles, .suffix = " " } },
    .{ .name = "cjk-earthly-branch", .definition = .{
        .system = .fixed,
        .symbols = split("\u{5B50} \u{4E11} \u{5BC5} \u{536F} \u{8FB0} \u{5DF3} \u{5348} \u{672A} \u{7533} \u{9149} \u{620C} \u{4EA5}"),
        .suffix = ideographic_comma,
        .fallback = .cjk_decimal,
    } },
    .{ .name = "cjk-heavenly-stem", .definition = .{
        .system = .fixed,
        .symbols = split("\u{7532} \u{4E59} \u{4E19} \u{4E01} \u{620A} \u{5DF1} \u{5E9A} \u{8F9B} \u{58EC} \u{7678}"),
        .suffix = ideographic_comma,
        .fallback = .cjk_decimal,
    } },
    .{ .name = "japanese-informal", .definition = longhand(ideographic_digits, "十 百 千 万 億", japanese_negative, .{ .ones = .dropped }) },
    .{ .name = "japanese-formal", .definition = longhand("零 壱 弐 参 四 伍 六 七 八 九", "拾 百 阡 萬 億", japanese_negative, .{}) },
    .{ .name = "korean-hangul-formal", .definition = korean("영 일 이 삼 사 오 육 칠 팔 구", "십 백 천 만 억", .kept) },
    .{ .name = "korean-hanja-informal", .definition = korean(zeroed_digits, "十 百 千 萬 億", .dropped) },
    .{ .name = "korean-hanja-formal", .definition = korean("零 壹 貳 參 四 五 六 七 八 九", "拾 百 仟 萬 億", .kept) },
    .{ .name = "simp-chinese-informal", .definition = longhand(zeroed_digits, "十 百 千 万 亿", "负", .{ .ones = .dropped_in_teens, .has_zeros = true }) },
    .{ .name = "simp-chinese-formal", .definition = longhand("零 壹 贰 叁 肆 伍 陆 柒 捌 玖", "拾 佰 仟 万 亿", "负", .{ .has_zeros = true }) },
    .{ .name = "trad-chinese-informal", .definition = trad_informal },
    .{ .name = "trad-chinese-formal", .definition = longhand("零 壹 貳 參 肆 伍 陸 柒 捌 玖", "拾 佰 仟 萬 億", "負", .{ .has_zeros = true }) },
    .{ .name = "cjk-ideographic", .definition = trad_informal },
    .{ .name = "ethiopic-numeric", .definition = .{ .system = .ethiopic, .suffix = "/ " } },
    .{ .name = "hangul", .definition = .{ .system = .alphabetic, .symbols = split("가 나 다 라 마 바 사 아 자 차 카 타 파 하") } },
    .{ .name = "hangul-consonant", .definition = .{ .system = .alphabetic, .symbols = split("ㄱ ㄴ ㄷ ㄹ ㅁ ㅂ ㅅ ㅇ ㅈ ㅊ ㅋ ㅌ ㅍ ㅎ") } },
    .{ .name = "ethiopic-halehame-ti-er", .definition = .{
        .system = .alphabetic,
        .symbols = split("ሀ ለ ሐ መ ረ ሰ ሸ ቀ ቐ በ ተ ቸ ነ ኘ አ ከ ኸ ወ ዐ ዘ ዠ የ ደ ጀ ገ ጠ ጨ ጰ ጸ ፈ ፐ"),
        .suffix = ethiopic_colon,
    } },
    .{ .name = "ethiopic-halehame-ti-et", .definition = .{
        .system = .alphabetic,
        .symbols = split("ሀ ለ ሐ መ ሠ ረ ሰ ሸ ቀ ቐ በ ተ ቸ ኀ ነ ኘ አ ከ ኸ ወ ዐ ዘ ዠ የ ደ ጀ ገ ጠ ጨ ጰ ጸ ፀ ፈ ፐ"),
        .suffix = ethiopic_colon,
    } },
};

/// The definitions of `predefined`, which a registry that defines nothing
/// of its own reads in place.
const predefined_definitions: [Style.predefined_len]Definition = list: {
    @setEvalBranchQuota(100_000);
    var definitions: [Style.predefined_len]Definition = undefined;
    for (&definitions, predefined, 0..) |*definition, entry, i| {
        // Each entry stands at its tag's place.
        var tag: [entry.name.len]u8 = entry.name[0..entry.name.len].*;
        std.mem.replaceScalar(u8, &tag, '-', '_');
        if (!std.mem.eql(u8, &tag, @tagName(@as(Style, @fromBackingInt(@as(u16, i)))))) @compileError("predefined style out of order: " ++ entry.name);
        definition.* = entry.definition;
    }
    break :list definitions;
};

/// The predefined styles by name, matched with no regard to ASCII case, as
/// §2 lowercases those names wherever a counter style is named.
const predefined_names: std.StaticStringMapWithEql(Style, std.static_string_map.eqlAsciiIgnoreCase) = .initComptime(names: {
    var pairs: [Style.predefined_len]struct { []const u8, Style } = undefined;
    for (&pairs, predefined, 0..) |*pair, entry, i| pair.* = .{ entry.name, @fromBackingInt(@as(u16, i)) };
    break :names pairs;
});

/// The counter styles a sheet may name: the predefined ones, as the sheet's
/// `@counter-style` rules define them again, and after them the sheet's
/// own and those of its `symbols()`.
pub const Registry = struct {
    /// By `Style`.
    definitions: []const Definition = &predefined_definitions,
    /// The names of the styles past the predefined ones, sorted by name.
    names: []const Named = &.{},
    /// The style of each `symbols()` of the sheet, sorted by where its
    /// function token starts in the sheet's source.
    anonymous: []const Anonymous = &.{},
    /// Holds every list above that is not the predefined one, and the
    /// bytes of their symbols.
    arena: std.heap.ArenaAllocator.State = .{},

    /// The registry of a sheet that defines no style.
    pub const empty: Registry = .{};

    pub const Named = struct {
        name: Name,
        style: Style,
    };

    pub const Anonymous = struct {
        at: u32,
        style: Style,
    };

    /// Reads the `@counter-style` rules of `sheet` at its top and inside
    /// its `@layer` blocks, and its `symbols()` functions. Of the rules of
    /// one name, the one whose layer comes last wins, and of those the
    /// last (css-cascade-5 §layering). `layers` gives the place of each
    /// rule's layer, as `Rules.layers` does. A rule inside a condition
    /// defines nothing.
    pub fn init(gpa: Allocator, sheet: *const Sheet, layers: []const u32) Allocator.Error!Registry {
        var found: std.ArrayList(u32) = .empty;
        defer found.deinit(gpa);
        try findRules(gpa, sheet, sheet.topLevel(), &found);
        const has_symbols = for (sheet.tokens) |token| {
            if (token.tag == .function and isFunction(token.loc.slice(sheet.source), "symbols")) break true;
        } else false;
        if (found.items.len == 0 and !has_symbols) return .empty;
        const Order = struct {
            layers: []const u32,
            fn before(order: @This(), x: u32, y: u32) bool {
                const lx = if (x < order.layers.len) order.layers[x] else std.math.maxInt(u32);
                const ly = if (y < order.layers.len) order.layers[y] else std.math.maxInt(u32);
                if (lx != ly) return lx < ly;
                return x < y;
            }
        };
        std.mem.sortUnstable(u32, found.items, Order{ .layers = layers }, Order.before);

        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        var builder: Builder = .{ .arena = arena.allocator(), .sheet = sheet };
        try builder.definitions.appendSlice(builder.arena, &predefined_definitions);
        for (found.items) |r| try builder.readRule(r);
        std.mem.sort(Named, builder.names.items, {}, orderNamed);
        try builder.resolve();
        if (has_symbols) {
            for (sheet.tokens, 0..) |token, i| {
                if (token.tag != .function or !isFunction(token.loc.slice(sheet.source), "symbols")) continue;
                const style = try builder.readSymbols(@intCast(i + 1)) orelse continue;
                try builder.anonymous.append(builder.arena, .{ .at = token.loc.start, .style = style });
            }
        }
        return .{
            .definitions = builder.definitions.items,
            .names = builder.names.items,
            .anonymous = builder.anonymous.items,
            .arena = arena.state,
        };
    }

    pub fn deinit(registry: *Registry, gpa: Allocator) void {
        registry.arena.promote(gpa).deinit();
        registry.* = undefined;
    }

    /// The style the identifier `raw` names: a predefined one, matched with
    /// no regard to ASCII case, one the sheet defines, or `none`. A name no
    /// rule defines counts as `decimal` (§2).
    pub fn named(registry: *const Registry, raw: []const u8) Style {
        if (tokenizer.eqlKeyword(raw, "none")) return .none;
        return registry.find(raw) orelse .decimal;
    }

    /// The style the identifier `raw` names, or null where none has that
    /// name.
    fn find(registry: *const Registry, raw: []const u8) ?Style {
        var buffer: [64]u8 = undefined;
        if (decodeName(raw, &buffer)) |decoded| {
            if (predefined_names.get(decoded)) |style| return style;
        }
        const name: Name = .fromName(raw);
        const at = std.sort.binarySearch(Named, registry.names, name, orderName) orelse return null;
        return registry.names[at].style;
    }

    /// The style of the `symbols()` whose function token starts at byte
    /// `at` of the sheet's source, or null where it defines none.
    pub fn anonymousAt(registry: *const Registry, at: u32) ?Style {
        const found = std.sort.binarySearch(Anonymous, registry.anonymous, at, orderAnonymous) orelse return null;
        return registry.anonymous[found].style;
    }

    /// The style the token `token` names, an identifier or `symbols(`, or
    /// null for another token.
    pub fn styleOf(registry: *const Registry, source: []const u8, token: Token) ?Style {
        return switch (token.tag) {
            .ident => {
                const raw = token.loc.slice(source);
                if (isWideKeyword(raw)) return null;
                return registry.named(raw);
            },
            .function => if (isFunction(token.loc.slice(source), "symbols")) registry.anonymousAt(token.loc.start) else null,
            else => null,
        };
    }

    fn definitionOf(registry: *const Registry, style: Style) ?*const Definition {
        const at = @backingInt(style);
        return if (at < registry.definitions.len) &registry.definitions[at] else null;
    }

    /// Whether what `write` gives for `style` follows the flow of the
    /// element that shows it.
    pub fn followsFlow(registry: *const Registry, style: Style) bool {
        const definition = registry.definitionOf(style) orelse return false;
        return definition.system.pointsBySide();
    }

    /// Writes `value` in `style`, as `counter()` shows it in an element of
    /// `flow`: its representation, padded, inside its negative sign where it
    /// has one, or in its fallback style where it cannot write the value
    /// (§1).
    pub fn write(registry: *const Registry, style: Style, value: i32, flow: logical.Flow, w: *Writer) Writer.Error!void {
        var current = style;
        // A chain of fallbacks that comes round again ends in `decimal`.
        for (0..registry.definitions.len + 1) |_| {
            const definition = registry.definitionOf(current) orelse return;
            if (try writeIn(definition, value, flow, w)) return;
            current = definition.fallback;
        }
        _ = try writeIn(&registry.definitions[@backingInt(Style.decimal)], value, flow, w);
    }

    /// Writes `value` in `style` as a marker shows it: the representation
    /// between the style's prefix and suffix (§3.6 and §3.7).
    pub fn writeMarker(registry: *const Registry, style: Style, value: i32, flow: logical.Flow, w: *Writer) Writer.Error!void {
        const definition = registry.definitionOf(style) orelse return;
        try w.writeAll(definition.prefix);
        try registry.write(style, value, flow, w);
        try w.writeAll(definition.suffix);
    }

    /// The most bytes `writeMarker` gives for `style`, at most
    /// `max_written`.
    pub fn markerRoom(registry: *const Registry, style: Style) usize {
        const definition = registry.definitionOf(style) orelse return 0;
        return @min(max_written, definition.prefix.len + definition.suffix.len + registry.room(style));
    }

    /// The most bytes `write` gives for `style`, at most `max_written`.
    pub fn room(registry: *const Registry, style: Style) usize {
        var most: usize = 0;
        var current = style;
        // Each style of the chain of fallbacks may write the value.
        for (0..registry.definitions.len + 1) |_| {
            const definition = registry.definitionOf(current) orelse break;
            most = @max(most, roomIn(definition));
            if (definition.fallback == current) break;
            current = definition.fallback;
            if (current == .decimal) {
                most = @max(most, roomIn(&registry.definitions[@backingInt(Style.decimal)]));
                break;
            }
        }
        return @min(most, max_written);
    }

    /// Writes what a tool that reads the window speaks for a marker of
    /// `value` in `style`, as `speak-as` says (§3.9): the number in
    /// decimal for `numbers`, a bullet for `bullets`, the representation
    /// for `words` and `spell-out`, and for `auto` what the style's system
    /// reads as.
    pub fn writeSpoken(registry: *const Registry, style: Style, value: i32, w: *Writer) Writer.Error!void {
        const definition = registry.definitionOf(style) orelse return;
        const speak: SpeakAs = switch (definition.speak_as) {
            .auto => switch (definition.system) {
                .cyclic, .points_along, .points_across => .bullets,
                .alphabetic => .spell_out,
                else => .numbers,
            },
            else => definition.speak_as,
        };
        switch (speak) {
            .bullets => try w.writeAll("\u{2022}"),
            .numbers => try w.printIntAny(value, 10, .lower, .{}),
            .words, .spell_out, .auto => try registry.write(style, value, .initial, w),
            .style => |other| try registry.write(other, value, .initial, w),
        }
    }
};

/// The small triangle that points to each `logical.Side`.
const triangles = [_][]const u8{ "\u{25B4}", "\u{25B8}", "\u{25BE}", "\u{25C2}" };

/// Writes the representation of `value` by `definition` in an element of
/// `flow` and returns true,
/// or writes nothing and returns false where the value is out of its range
/// or its system cannot write it.
fn writeIn(definition: *const Definition, value: i32, flow: logical.Flow, w: *Writer) Writer.Error!bool {
    const whole: i64 = value;
    if (!definition.isInRange(whole)) return false;
    const is_negative = whole < 0 and definition.system.usesNegative();
    const magnitude: i64 = if (is_negative) -whole else whole;
    var buffer: [max_written]u8 = undefined;
    var initial: Writer = .fixed(&buffer);
    const written = represent(definition, magnitude, flow, &initial) catch |err| switch (err) {
        // A representation longer than the buffer is cut.
        error.WriteFailed => true,
    };
    if (!written) return false;
    const representation = initial.buffered();
    if (is_negative) try w.writeAll(definition.negative[0]);
    const pad = @min(definition.pad.length, max_written);
    if (pad != 0 and definition.pad.symbol.len != 0) {
        // The pad counts the negative sign (§3.8).
        var length = countClusters(representation);
        if (is_negative) length += countClusters(definition.negative[0]) + countClusters(definition.negative[1]);
        while (length < pad) : (length += 1) try w.writeAll(definition.pad.symbol);
    }
    try w.writeAll(representation);
    if (is_negative) try w.writeAll(definition.negative[1]);
    return true;
}

fn roomIn(definition: *const Definition) usize {
    const symbol = definition.longestSymbol();
    // A value of 32 bits takes at most 32 digits, in base 2.
    const representation = switch (definition.system) {
        .cyclic, .fixed, .points_along, .points_across => symbol,
        .numeric, .alphabetic => 32 * symbol,
        .symbolic, .additive => max_repeats * symbol,
        // Three groups of at most four digits, a zero before each group's
        // digits and between them, and their markers.
        .longhand => 3 * (10 * symbol + definition.longhand.separator.len),
        // Five groups of two digits, each with its separator.
        .ethiopic => 5 * 3 * 3,
    };
    const negative = definition.negative[0].len + definition.negative[1].len;
    const pad = @min(definition.pad.length, max_written) * definition.pad.symbol.len;
    return representation + negative + pad;
}

fn countClusters(bytes: []const u8) usize {
    var clusters = grapheme.iterator(bytes);
    var count: usize = 0;
    while (clusters.next()) |_| count += 1;
    return count;
}

/// Writes the initial representation of `value`, at least 0, by the
/// system of `definition` (§3.1, §7.1.3 and §7.1.4), and returns false
/// where the system cannot write it.
fn represent(definition: *const Definition, value: i64, flow: logical.Flow, w: *Writer) Writer.Error!bool {
    const symbols = definition.symbols;
    switch (definition.system) {
        .cyclic => {
            if (symbols.len == 0) return false;
            const n: i64 = @intCast(symbols.len);
            try w.writeAll(symbols[@intCast(@mod(value - 1, n))]);
        },
        .fixed => {
            const offset = value - definition.first;
            if (offset < 0 or offset >= symbols.len) return false;
            try w.writeAll(symbols[@intCast(offset)]);
        },
        .symbolic => {
            if (value < 1 or symbols.len == 0) return false;
            const n: i64 = @intCast(symbols.len);
            const repeats = @divTrunc(value - 1, n) + 1;
            if (repeats > max_repeats) return false;
            const symbol = symbols[@intCast(@mod(value - 1, n))];
            for (0..@intCast(repeats)) |_| try w.writeAll(symbol);
        },
        .alphabetic => {
            if (value < 1 or symbols.len < 2) return false;
            var at: [64]usize = undefined;
            var len: usize = 0;
            var left = value;
            const n: i64 = @intCast(symbols.len);
            while (left != 0) {
                left -= 1;
                at[len] = @intCast(@mod(left, n));
                len += 1;
                left = @divTrunc(left, n);
            }
            while (len > 0) {
                len -= 1;
                try w.writeAll(symbols[at[len]]);
            }
        },
        .numeric => {
            if (symbols.len < 2) return false;
            var at: [64]usize = undefined;
            var len: usize = 0;
            var left = value;
            const n: i64 = @intCast(symbols.len);
            while (true) {
                at[len] = @intCast(@mod(left, n));
                len += 1;
                left = @divTrunc(left, n);
                if (left == 0) break;
            }
            while (len > 0) {
                len -= 1;
                try w.writeAll(symbols[at[len]]);
            }
        },
        .additive => return representAdditive(definition.additive, value, w),
        .longhand => try representLonghand(definition, value, w),
        .ethiopic => return representEthiopic(value, w),
        .points_along => try w.writeAll(symbols[@backingInt(flow.sideOf(.right))]),
        .points_across => try w.writeAll(symbols[@backingInt(flow.sideOf(.bottom))]),
    }
    return true;
}

/// The additive system of §3.1.5: the symbols of the greatest weights
/// that add up to `value`, or false where they cannot.
fn representAdditive(additive: []const Additive, value: i64, w: *Writer) Writer.Error!bool {
    if (value == 0) {
        for (additive) |one| {
            if (one.weight == 0) {
                try w.writeAll(one.symbol);
                return true;
            }
        }
        return false;
    }
    // The representation is found before it is written, so that a value
    // the symbols cannot write writes nothing.
    var left = value;
    var repeats: i64 = 0;
    for (additive) |one| {
        if (one.weight == 0) continue;
        const times = @divTrunc(left, one.weight);
        repeats += times;
        left -= times * one.weight;
        if (left == 0) break;
    }
    if (left != 0 or repeats > max_repeats) return false;
    left = value;
    for (additive) |one| {
        if (one.weight == 0) continue;
        const times = @divTrunc(left, one.weight);
        for (0..@intCast(times)) |_| try w.writeAll(one.symbol);
        left -= times * one.weight;
        if (left == 0) break;
    }
    return true;
}

/// The longhand styles of §7.1 over the extended range of §7.3: each digit
/// that is not zero with the marker of its place, in groups of four digits
/// with a marker each.
fn representLonghand(definition: *const Definition, value: i64, w: *Writer) Writer.Error!void {
    const symbols = definition.symbols;
    const rules = definition.longhand;
    if (value == 0) return w.writeAll(symbols[0]);
    var has_written = false;
    var has_zero = false;
    // A counter's 32 bits end inside the third group.
    var g: u32 = 3;
    while (g > 0) {
        g -= 1;
        const group = @mod(@divTrunc(value, std.math.pow(i64, 10_000, g)), 10_000);
        if (group == 0) {
            has_zero = has_written;
            continue;
        }
        if (has_written) try w.writeAll(rules.separator);
        var place: u32 = 4;
        while (place > 0) {
            place -= 1;
            const digit: usize = @intCast(@mod(@divTrunc(group, std.math.pow(i64, 10, place)), 10));
            if (digit == 0) {
                has_zero = has_written;
                continue;
            }
            if (has_zero and rules.has_zeros) try w.writeAll(symbols[0]);
            has_zero = false;
            has_written = true;
            const is_dropped = digit == 1 and switch (rules.ones) {
                .kept => false,
                .dropped_in_teens => place == 1 and group < 20,
                .dropped => place != 0 or (rules.is_myriad_bare and g == 1 and group == 1),
            };
            if (!is_dropped) try w.writeAll(symbols[digit]);
            if (place != 0) try w.writeAll(symbols[9 + place]);
        }
        // The zeros that end a group are not read.
        has_zero = false;
        if (g != 0) try w.writeAll(symbols[12 + g]);
    }
}

/// `ethiopic-numeric` of §7.1.4: the value in groups of two digits from
/// the least, each written with the Ethiopic tens and ones, the groups of
/// odd place followed by ፻ and those of even place but the last by ፼.
fn representEthiopic(value: i64, w: *Writer) Writer.Error!bool {
    if (value < 1) return false;
    if (value == 1) {
        try w.writeAll("\u{1369}");
        return true;
    }
    var groups: [8]u8 = undefined;
    var len: usize = 0;
    var left = value;
    while (left != 0) {
        groups[len] = @intCast(@mod(left, 100));
        len += 1;
        left = @divTrunc(left, 100);
    }
    var place = len;
    while (place > 0) {
        place -= 1;
        const group = groups[place];
        const is_odd = place % 2 == 1;
        const drops_digits = group == 0 or (group == 1 and (place == len - 1 or is_odd));
        if (!drops_digits) {
            if (group / 10 != 0) try w.writeAll(codePointOf(0x1372 + @as(u21, group / 10) - 1));
            if (group % 10 != 0) try w.writeAll(codePointOf(0x1369 + @as(u21, group % 10) - 1));
        }
        if (is_odd and group != 0) try w.writeAll("\u{137B}");
        if (!is_odd and place != 0) try w.writeAll("\u{137C}");
    }
    return true;
}

/// The bytes of an Ethiopic numeral from U+1369 to U+137C, each three
/// bytes long.
fn codePointOf(point: u21) []const u8 {
    const all = comptime list: {
        var bytes: [20 * 3]u8 = undefined;
        for (0..20) |i| _ = std.unicode.utf8Encode(0x1369 + i, bytes[i * 3 ..][0..3]) catch unreachable;
        break :list bytes;
    };
    const at = (point - 0x1369) * 3;
    return all[at..][0..3];
}

/// Decodes the identifier `raw` into `buffer`, or gives null when it does
/// not fit or holds a code point past ASCII, which no predefined name has.
fn decodeName(raw: []const u8, buffer: []u8) ?[]const u8 {
    var points: tokenizer.CodePoints = .{ .raw = raw };
    var len: usize = 0;
    while (points.next()) |point| {
        if (point > 0x7f or len == buffer.len) return null;
        buffer[len] = @intCast(point);
        len += 1;
    }
    return buffer[0..len];
}

/// Whether the function token `raw`, its name and `(`, names `name`.
fn isFunction(raw: []const u8, name: []const u8) bool {
    return raw.len > 1 and tokenizer.eqlKeyword(raw[0 .. raw.len - 1], name);
}

fn orderNamed(_: void, x: Registry.Named, y: Registry.Named) bool {
    return @backingInt(x.name) < @backingInt(y.name);
}

fn orderName(name: Name, named: Registry.Named) std.math.Order {
    return std.math.order(@backingInt(name), @backingInt(named.name));
}

fn orderAnonymous(at: u32, anonymous: Registry.Anonymous) std.math.Order {
    return std.math.order(at, anonymous.at);
}

/// The `@counter-style` rules among `rules` and inside the `@layer` blocks
/// among them, by their rule's index.
fn findRules(gpa: Allocator, sheet: *const Sheet, rules: Sheet.Children, found: *std.ArrayList(u32)) Allocator.Error!void {
    var it = rules;
    while (it.next()) |r| {
        const rule = sheet.rules[r];
        if (rule.kind != .at) continue;
        switch (rule.at) {
            .counter_style => try found.append(gpa, r),
            .layer => if (rule.block != null) try findRules(gpa, sheet, sheet.children(r), found),
            else => {},
        }
    }
}

/// What `Registry.init` reads the sheet into, in the registry's arena.
const Builder = struct {
    arena: Allocator,
    sheet: *const Sheet,
    definitions: std.ArrayList(Definition) = .empty,
    names: std.ArrayList(Registry.Named) = .empty,
    anonymous: std.ArrayList(Registry.Anonymous) = .empty,
    /// For each definition past the predefined ones, what its rule said
    /// that `resolve` finishes once every name is known.
    pending: std.ArrayList(Pending) = .empty,

    /// What a rule names that may be a style defined after it.
    const Pending = struct {
        style: Style,
        /// The rule's descriptors, as it wrote them.
        read: Read,
    };

    /// The descriptors of one `@counter-style` rule, each null where it
    /// gives none or its value is not valid (§3).
    const Read = struct {
        system: ?System = null,
        first: i32 = 1,
        /// For `extends`, the name it extends.
        extends: ?[]const u8 = null,
        symbols: ?[]const []const u8 = null,
        additive: ?[]const Additive = null,
        negative: ?[2][]const u8 = null,
        prefix: ?[]const u8 = null,
        suffix: ?[]const u8 = null,
        range: ?[]const Interval = null,
        pad: ?Definition.Pad = null,
        fallback: ?[]const u8 = null,
        speak_as: ?SpeakAsRead = null,
    };

    const SpeakAsRead = union(enum) {
        keyword: SpeakAs,
        name: []const u8,
    };

    /// Reads the `@counter-style` rule at `r`. A rule whose name may name
    /// no style defines nothing, and one of a name a rule before it
    /// defined takes that one's place.
    fn readRule(b: *Builder, r: u32) Allocator.Error!void {
        const sheet = b.sheet;
        const rule = sheet.rules[r];
        const prelude = sheet.tokens[rule.prelude.start..rule.prelude.end];
        if (prelude.len != 1 or prelude[0].tag != .ident) return;
        const raw = prelude[0].loc.slice(sheet.source);
        if (isWideKeyword(raw) or tokenizer.eqlKeyword(raw, "none")) return;
        var read: Read = .{};
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
            try b.readDescriptor(&read, sheet.propertyName(declaration), sheet.tokens[declaration.value.start..declaration.value.end]);
        }
        if (!isValid(read)) return;
        var buffer: [64]u8 = undefined;
        const predefined_style = if (decodeName(raw, &buffer)) |decoded| predefined_names.get(decoded) else null;
        const style: Style = if (predefined_style) |found| found else style: {
            const name: Name = .fromName(raw);
            for (b.names.items) |each| {
                if (each.name == name) break :style each.style;
            }
            const style: Style = @fromBackingInt(@as(u16, @intCast(b.definitions.items.len)));
            try b.definitions.append(b.arena, .{ .system = .numeric });
            try b.names.append(b.arena, .{ .name = name, .style = style });
            break :style style;
        };
        // The bullets and `decimal` stay as css-counter-styles-3 defines
        // them (§3).
        if (style.isBullet() or style == .decimal) return;
        for (b.pending.items) |*pending| {
            if (pending.style == style) {
                pending.read = read;
                return;
            }
        }
        try b.pending.append(b.arena, .{ .style = style, .read = read });
    }

    /// Reads one descriptor into `read`, or leaves it where its value is
    /// not valid.
    fn readDescriptor(b: *Builder, read: *Read, name: []const u8, all: []const Token) Allocator.Error!void {
        const source = b.sheet.source;
        var args: Args = .{ .tokens = all, .source = source };
        if (tokenizer.eqlKeyword(name, "system")) {
            const word = args.ident() orelse return;
            const systems = [_]struct { []const u8, System }{
                .{ "cyclic", .cyclic },     .{ "numeric", .numeric },   .{ "alphabetic", .alphabetic },
                .{ "symbolic", .symbolic }, .{ "additive", .additive },
            };
            for (systems) |each| {
                if (tokenizer.eqlKeyword(word, each[0])) {
                    if (!args.isEnd()) return;
                    read.system = each[1];
                    read.extends = null;
                    return;
                }
            }
            if (tokenizer.eqlKeyword(word, "fixed")) {
                var first: i32 = 1;
                if (args.integer(any_integer)) |value| first = value;
                if (!args.isEnd()) return;
                read.system = .fixed;
                read.first = first;
                read.extends = null;
            } else if (tokenizer.eqlKeyword(word, "extends")) {
                const extended = args.ident() orelse return;
                if (!args.isEnd() or isWideKeyword(extended) or tokenizer.eqlKeyword(extended, "none")) return;
                read.system = null;
                read.extends = extended;
            }
        } else if (tokenizer.eqlKeyword(name, "symbols")) {
            var symbols: std.ArrayList([]const u8) = .empty;
            while (!args.isEnd()) try symbols.append(b.arena, try b.symbol(&args) orelse return);
            if (symbols.items.len == 0) return;
            read.symbols = symbols.items;
        } else if (tokenizer.eqlKeyword(name, "additive-symbols")) {
            var additive: std.ArrayList(Additive) = .empty;
            while (true) {
                // The weights fall strictly, and none is negative (§3.2).
                var weight = args.integer(any_integer.nonNegative());
                const written = try b.symbol(&args) orelse return;
                if (weight == null) weight = args.integer(any_integer.nonNegative());
                const value = weight orelse return;
                if (additive.items.len != 0 and additive.items[additive.items.len - 1].weight <= value) return;
                try additive.append(b.arena, .{ .weight = @intCast(value), .symbol = written });
                if (args.isEnd()) break;
                if (!args.comma()) return;
            }
            read.additive = additive.items;
        } else if (tokenizer.eqlKeyword(name, "negative")) {
            const before = try b.symbol(&args) orelse return;
            const after = if (args.isEnd()) "" else try b.symbol(&args) orelse return;
            if (!args.isEnd()) return;
            read.negative = .{ before, after };
        } else if (tokenizer.eqlKeyword(name, "prefix") or tokenizer.eqlKeyword(name, "suffix")) {
            const written = try b.symbol(&args) orelse return;
            if (!args.isEnd()) return;
            if (tokenizer.eqlKeyword(name, "prefix")) read.prefix = written else read.suffix = written;
        } else if (tokenizer.eqlKeyword(name, "range")) {
            if (args.peek()) |token| {
                if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(source), "auto")) {
                    args.at += 1;
                    if (!args.isEnd()) return;
                    read.range = &.{};
                    return;
                }
            }
            var range: std.ArrayList(Interval) = .empty;
            while (true) {
                const low = args.bound(std.math.minInt(i64)) orelse return;
                const high = args.bound(std.math.maxInt(i64)) orelse return;
                if (low > high) return;
                try range.append(b.arena, .{ .low = low, .high = high });
                if (args.isEnd()) break;
                if (!args.comma()) return;
            }
            read.range = range.items;
        } else if (tokenizer.eqlKeyword(name, "pad")) {
            var length = args.integer(any_integer.nonNegative());
            const written = try b.symbol(&args) orelse return;
            if (length == null) length = args.integer(any_integer.nonNegative());
            const value = length orelse return;
            if (!args.isEnd()) return;
            read.pad = .{ .length = @intCast(value), .symbol = written };
        } else if (tokenizer.eqlKeyword(name, "fallback")) {
            const fallback = args.ident() orelse return;
            if (!args.isEnd() or isWideKeyword(fallback) or tokenizer.eqlKeyword(fallback, "none")) return;
            read.fallback = fallback;
        } else if (tokenizer.eqlKeyword(name, "speak-as")) {
            const word = args.ident() orelse return;
            if (!args.isEnd()) return;
            const keywords = [_]struct { []const u8, SpeakAs }{
                .{ "auto", .auto },   .{ "bullets", .bullets },     .{ "numbers", .numbers },
                .{ "words", .words }, .{ "spell-out", .spell_out },
            };
            for (keywords) |each| {
                if (tokenizer.eqlKeyword(word, each[0])) {
                    read.speak_as = .{ .keyword = each[1] };
                    return;
                }
            }
            if (isWideKeyword(word) or tokenizer.eqlKeyword(word, "none")) return;
            read.speak_as = .{ .name = word };
        }
    }

    /// The next symbol of `args`, a string or an identifier, decoded in the
    /// arena, or null for anything else: a CSS-wide keyword, or an image,
    /// which zui does not draw as a symbol.
    fn symbol(b: *Builder, args: *Args) Allocator.Error!?[]const u8 {
        const token = args.peek() orelse return null;
        if (token.tag != .string and token.tag != .ident) return null;
        if (token.tag == .ident and isWideKeyword(token.loc.slice(args.source))) return null;
        args.at += 1;
        var bytes: std.ArrayList(u8) = .empty;
        try Index.decodeValue(b.arena, &bytes, token.loc.slice(args.source));
        return bytes.items;
    }

    /// Whether a rule's descriptors make a counter style: each system needs
    /// symbols enough of the kind it reads, and `extends` takes none of its
    /// own (§3.1).
    fn isValid(read: Read) bool {
        const symbols = if (read.symbols) |list| list.len else 0;
        if (read.extends != null) return read.symbols == null and read.additive == null;
        return switch (read.system orelse .symbolic) {
            .cyclic, .fixed, .symbolic => symbols >= 1,
            .numeric, .alphabetic => symbols >= 2,
            .additive => read.additive != null,
            .longhand, .ethiopic, .points_along, .points_across => false,
        };
    }

    /// Finishes each rule's style once every name is known: what it
    /// extends, its fallback and the style it speaks as, each `decimal`
    /// where no style has the name. Each style of a loop of `extends` extends
    /// `decimal` (§3.1.7).
    fn resolve(b: *Builder) Allocator.Error!void {
        const is_waiting = try b.arena.alloc(bool, b.definitions.items.len);
        @memset(is_waiting, false);
        for (b.pending.items) |pending| is_waiting[@backingInt(pending.style)] = true;
        for (b.pending.items) |pending| b.finish(pending.style, is_waiting);
    }

    /// What the rule of `style` says, or null for a style no rule defines.
    fn readOf(b: *const Builder, style: Style) ?Read {
        for (b.pending.items) |pending| {
            if (pending.style == style) return pending.read;
        }
        return null;
    }

    /// The style that the rule of `style` extends, or null where it extends
    /// none.
    fn extendedBy(b: *const Builder, style: Style) ?Style {
        const read = b.readOf(style) orelse return null;
        const registry: Registry = .{ .definitions = b.definitions.items, .names = b.names.items };
        return registry.named(read.extends orelse return null);
    }

    /// Whether the styles that `style` extends, one after another, come back
    /// to it.
    fn isInLoop(b: *const Builder, style: Style) bool {
        var current = style;
        for (b.pending.items) |_| {
            current = b.extendedBy(current) orelse return false;
            if (current == style) return true;
        }
        return false;
    }

    fn finish(b: *Builder, style: Style, is_waiting: []bool) void {
        const at = @backingInt(style);
        if (!is_waiting[at]) return;
        is_waiting[at] = false;
        const read = b.readOf(style) orelse return;
        const registry: Registry = .{ .definitions = b.definitions.items, .names = b.names.items };
        var definition: Definition = if (b.extendedBy(style)) |extended| extended: {
            const from = if (b.isInLoop(style)) .decimal else extended;
            b.finish(from, is_waiting);
            break :extended b.definitions.items[@backingInt(from)];
        } else .{ .system = read.system orelse .symbolic, .first = read.first };
        if (read.extends == null) {
            definition.symbols = read.symbols orelse &.{};
            definition.additive = read.additive orelse &.{};
            // What a style that extends none does not say takes its
            // initial value.
            definition.negative = .{ "-", "" };
            definition.prefix = "";
            definition.suffix = ". ";
            definition.range = &.{};
            definition.pad = .{};
            definition.fallback = .decimal;
            definition.speak_as = .auto;
        }
        if (read.negative) |negative| definition.negative = negative;
        if (read.prefix) |prefix| definition.prefix = prefix;
        if (read.suffix) |suffix| definition.suffix = suffix;
        if (read.range) |range| definition.range = range;
        if (read.pad) |pad| definition.pad = pad;
        if (read.fallback) |name| definition.fallback = registry.named(name);
        if (definition.fallback == .none) definition.fallback = .decimal;
        if (read.speak_as) |speak| definition.speak_as = switch (speak) {
            .keyword => |keyword| keyword,
            .name => |name| .{ .style = registry.named(name) },
        };
        b.definitions.items[at] = definition;
    }

    /// Reads `symbols()` whose arguments start at token `from` of the
    /// sheet, and gives the anonymous style it defines (css-counter-styles-3
    /// §5), or null where it defines none.
    fn readSymbols(b: *Builder, from: u32) Allocator.Error!?Style {
        const tokens = b.sheet.tokens;
        var close = from;
        while (close < tokens.len and tokens[close].tag != .r_paren) : (close += 1) {
            if (tokens[close].tag == .function or tokens[close].tag == .l_paren) return null;
        }
        var args: Args = .{ .tokens = tokens[from..close], .source = b.sheet.source };
        var system: System = .symbolic;
        if (args.peek()) |token| systems: {
            if (token.tag != .ident) break :systems;
            const word = token.loc.slice(b.sheet.source);
            const systems = [_]struct { []const u8, System }{
                .{ "cyclic", .cyclic },     .{ "numeric", .numeric }, .{ "alphabetic", .alphabetic },
                .{ "symbolic", .symbolic }, .{ "fixed", .fixed },
            };
            for (systems) |each| {
                if (tokenizer.eqlKeyword(word, each[0])) {
                    system = each[1];
                    args.at += 1;
                    break;
                }
            } else return null;
        }
        var symbols: std.ArrayList([]const u8) = .empty;
        while (args.peek()) |token| {
            // An image is a symbol zui does not draw, which makes the
            // function name no style.
            if (token.tag != .string) return null;
            try symbols.append(b.arena, try b.symbol(&args) orelse return null);
        }
        const needs: usize = if (system == .numeric or system == .alphabetic) 2 else 1;
        if (symbols.items.len < needs) return null;
        const style: Style = @fromBackingInt(@as(u16, @intCast(b.definitions.items.len)));
        try b.definitions.append(b.arena, .{ .system = system, .symbols = symbols.items, .suffix = " " });
        return style;
    }
};

/// The arguments of a function or the tokens of a descriptor's value, read
/// one at a time past white space.
const Args = struct {
    tokens: []const Token,
    source: []const u8,
    at: usize = 0,

    fn peek(args: *Args) ?Token {
        while (args.at < args.tokens.len and args.tokens[args.at].tag == .whitespace) args.at += 1;
        return if (args.at < args.tokens.len) args.tokens[args.at] else null;
    }

    fn take(args: *Args, tag: Token.Tag) ?[]const u8 {
        const token = args.peek() orelse return null;
        if (token.tag != tag) return null;
        args.at += 1;
        return token.loc.slice(args.source);
    }

    fn ident(args: *Args) ?[]const u8 {
        return args.take(.ident);
    }

    fn comma(args: *Args) bool {
        return args.take(.comma) != null;
    }

    fn isEnd(args: *Args) bool {
        return args.peek() == null;
    }

    fn integer(args: *Args, accepts: Accepts) ?i32 {
        return readInteger(args.source, args.tokens, &args.at, accepts);
    }

    /// An end of a range: an integer, or `infinite`, which is `infinite`.
    fn bound(args: *Args, infinite: i64) ?i64 {
        if (args.integer(any_integer)) |value| return value;
        const word = args.ident() orelse return null;
        return if (tokenizer.eqlKeyword(word, "infinite")) infinite else null;
    }
};

const any_integer: Accepts = .{ .numbers = true, .integer = true };

/// Reads the integer at `at` of `tokens`, past white space, a number or a
/// math function, which rounds to one and clamps to the range of `accepts`
/// (css-values-4 §calc-range), and moves `at` past it. Gives null, and
/// leaves `at`, for anything else.
fn readInteger(source: []const u8, tokens: []const Token, at: *usize, accepts: Accepts) ?i32 {
    var reader: css_values.Reader = .{ .tokens = tokens, .source = source, .index = at.* };
    var table: css_values.Table = .{ .nodes = &.{} };
    const value = switch (css_values.parse(&reader, accepts, &table) orelse return null) {
        .numeric => |found| found.value,
        // It waits for what an element knows, such as its siblings.
        .calc => return null,
    };
    at.* = reader.index;
    return std.math.lossyCast(i32, value);
}

/// The name of a counter, as a hash of its name. Names are case-sensitive,
/// as a `<custom-ident>` is.
pub const Name = enum(u64) {
    _,

    /// The counter that every list item increments (css-lists-3 §4.6).
    pub const list_item: Name = .fromName("list-item");

    /// The name of the identifier `raw`, with its escapes decoded.
    pub fn fromName(raw: []const u8) Name {
        var hasher: std.hash.Wyhash = .init(5);
        var points: tokenizer.CodePoints = .{ .raw = raw };
        while (points.next()) |point| {
            var bytes: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(point, &bytes) catch 0;
            hasher.update(bytes[0..len]);
        }
        return @fromBackingInt(hasher.final());
    }
};

/// One counter that `counter-reset`, `counter-increment` or `counter-set`
/// names, and its integer.
pub const Op = struct {
    name: Name,
    value: i32,
    /// Whether `counter-reset` names it as `reversed(name)`, a counter
    /// that counts down (css-lists-3 §4.2).
    is_reversed: bool = false,
    /// Whether a reversed counter came with no integer, whose start the
    /// walk works out from the elements that increment it.
    is_counted: bool = false,
};

/// Which property a list of counters is the value of, which says the
/// integer a counter written alone takes.
pub const Property = enum {
    counter_reset,
    counter_increment,
    counter_set,

    fn default(property: Property) i32 {
        return if (property == .counter_increment) 1 else 0;
    }
};

/// Appends to `ops` the counters that a value of `property` names: `none`,
/// or names each with an optional integer. Gives null, and appends
/// nothing, for a value that is neither.
pub fn readOps(gpa: Allocator, property: Property, source: []const u8, tokens: []const Token, ops: *std.ArrayList(Op)) Allocator.Error!?void {
    const start = ops.items.len;
    if (tokens.len == 1 and tokens[0].tag == .ident and tokenizer.eqlKeyword(tokens[0].loc.slice(source), "none")) return {};
    var i: usize = 0;
    while (i < tokens.len) {
        const token = tokens[i];
        i += 1;
        var op: Op = .{ .name = undefined, .value = property.default() };
        switch (token.tag) {
            .whitespace => continue,
            .ident => {
                const raw = token.loc.slice(source);
                if (isWideKeyword(raw) or tokenizer.eqlKeyword(raw, "none")) return unread(ops, start);
                op.name = .fromName(raw);
            },
            .function => {
                const raw = token.loc.slice(source);
                if (property != .counter_reset or !tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "reversed")) return unread(ops, start);
                const inside = skipSpace(tokens, i);
                if (inside + 1 >= tokens.len or tokens[inside].tag != .ident) return unread(ops, start);
                const close = skipSpace(tokens, inside + 1);
                if (close >= tokens.len or tokens[close].tag != .r_paren) return unread(ops, start);
                const name = tokens[inside].loc.slice(source);
                if (isWideKeyword(name) or tokenizer.eqlKeyword(name, "none")) return unread(ops, start);
                op.name = .fromName(name);
                op.is_reversed = true;
                op.is_counted = true;
                i = close + 1;
            },
            else => return unread(ops, start),
        }
        if (readInteger(source, tokens, &i, any_integer)) |value| {
            op.value = value;
            op.is_counted = false;
        }
        try ops.append(gpa, op);
    }
    if (ops.items.len == start) return null;
    return {};
}

fn unread(ops: *std.ArrayList(Op), start: usize) ?void {
    ops.shrinkRetainingCapacity(start);
    return null;
}

fn skipSpace(tokens: []const Token, from: usize) usize {
    var i = from;
    while (i < tokens.len and tokens[i].tag == .whitespace) i += 1;
    return i;
}

/// Whether `raw` is a CSS-wide keyword, which no counter may be named.
pub fn isWideKeyword(raw: []const u8) bool {
    return tokenizer.isReserved(raw);
}

/// What `list-style-type` gives a list item's marker: a counter style, or
/// a string that the marker shows as it is (css-lists-3 §3.3).
pub const Marker = union(enum) {
    style: Style,
    /// The decoded string, in the bytes the caller keeps.
    string: Sheet.Range,

    pub const initial: Marker = .{ .style = .disc };
};

/// Reads a value of `list-style-type`, a counter style or a string, with a
/// string's text appended to `bytes`.
pub fn readMarker(gpa: Allocator, registry: *const Registry, source: []const u8, tokens: []const Token, bytes: *std.ArrayList(u8)) Allocator.Error!?Marker {
    const first = skipSpace(tokens, 0);
    if (first == tokens.len) return null;
    const token = tokens[first];
    if (token.tag == .function) {
        if (closeOf(tokens, first + 1) != tokens.len - 1) return null;
    } else if (skipSpace(tokens, first + 1) != tokens.len) return null;
    return markerOf(gpa, registry, source, token, bytes);
}

fn markerOf(gpa: Allocator, registry: *const Registry, source: []const u8, token: Token, bytes: *std.ArrayList(u8)) Allocator.Error!?Marker {
    if (token.tag == .string) {
        const start: u32 = @intCast(bytes.items.len);
        try Index.decodeValue(gpa, bytes, token.loc.slice(source));
        return .{ .string = .{ .start = start, .end = @intCast(bytes.items.len) } };
    }
    return .{ .style = registry.styleOf(source, token) orelse return null };
}

/// The index of the `)` that closes the function whose arguments start at
/// `from`, or `tokens.len` when none does.
fn closeOf(tokens: []const Token, from: usize) usize {
    var depth: u32 = 0;
    for (tokens[from..], from..) |token, i| {
        switch (token.tag) {
            .function, .l_paren => depth += 1,
            .r_paren => {
                if (depth == 0) return i;
                depth -= 1;
            },
            else => {},
        }
    }
    return tokens.len;
}

/// Where a list item's marker stands: outside its principal box, beside
/// its first line, or as the first inline box of that line (css-lists-3
/// §3.4).
pub const Position = enum(u1) {
    outside,
    inside,

    /// Reads a value of `list-style-position`.
    pub fn read(source: []const u8, tokens: []const Token) ?Position {
        if (tokens.len != 1 or tokens[0].tag != .ident) return null;
        return keywordOf(tokens[0].loc.slice(source));
    }

    fn keywordOf(raw: []const u8) ?Position {
        if (tokenizer.eqlKeyword(raw, "outside")) return .outside;
        if (tokenizer.eqlKeyword(raw, "inside")) return .inside;
        return null;
    }
};

/// What `list-style-image` gives a marker: no image, or the tokens of one,
/// a `url()` or a gradient, in the sheet's tokens (css-lists-3 §3.2).
pub const Image = union(enum) {
    none,
    tokens: Sheet.Range,

    /// Reads a value of `list-style-image` whose first token is the
    /// sheet's token `first`.
    pub fn read(source: []const u8, tokens: []const Token, first: u32) ?Image {
        if (tokens.len == 1 and tokens[0].tag == .ident) {
            return if (tokenizer.eqlKeyword(tokens[0].loc.slice(source), "none")) .none else null;
        }
        if (tokens.len == 0 or !isImage(source, tokens[0])) return null;
        const end = if (tokens[0].tag == .url) 1 else closeOf(tokens, 1) + 1;
        if (end != tokens.len) return null;
        return .{ .tokens = .{ .start = first, .end = first + @as(u32, @intCast(tokens.len)) } };
    }
};

/// Whether `token` starts an image: a `url()`, or a function of one.
pub fn isImage(source: []const u8, token: Token) bool {
    if (token.tag == .url) return true;
    if (token.tag != .function) return false;
    const raw = token.loc.slice(source);
    for ([_][]const u8{ "url", "linear-gradient", "radial-gradient", "conic-gradient", "repeating-linear-gradient", "repeating-radial-gradient", "repeating-conic-gradient", "image", "image-set", "-webkit-image-set", "filter", "cross-fade" }) |name| {
        if (isFunction(raw, name)) return true;
    }
    return false;
}

/// What the shorthand `list-style` sets: its three longhands, each to its
/// initial value where the value names none (css-lists-3 §3.5).
pub const ListStyle = struct {
    marker: Marker = .initial,
    position: Position = .outside,
    image: Image = .none,

    /// Reads a value of `list-style` whose first token is the sheet's token
    /// `first`: a position, an image and a type, each at most once and in
    /// any order. `none` is the type where no other type is given, and the
    /// image too.
    pub fn read(gpa: Allocator, registry: *const Registry, source: []const u8, tokens: []const Token, first: u32, bytes: *std.ArrayList(u8)) Allocator.Error!?ListStyle {
        var result: ListStyle = .{};
        var has_position = false;
        var has_marker = false;
        var has_image = false;
        var nones: u32 = 0;
        var i: usize = 0;
        while (i < tokens.len) {
            const token = tokens[i];
            const at = i;
            i += 1;
            if (token.tag == .whitespace) continue;
            if (isImage(source, token)) {
                if (has_image) return null;
                has_image = true;
                if (token.tag == .function) i = closeOf(tokens, i) + 1;
                result.image = .{ .tokens = .{ .start = first + @as(u32, @intCast(at)), .end = first + @as(u32, @intCast(@min(i, tokens.len))) } };
                continue;
            }
            switch (token.tag) {
                .ident => {
                    const raw = token.loc.slice(source);
                    if (tokenizer.eqlKeyword(raw, "none")) {
                        nones += 1;
                    } else if (Position.keywordOf(raw)) |position| {
                        if (has_position) return null;
                        has_position = true;
                        result.position = position;
                    } else {
                        if (has_marker) return null;
                        has_marker = true;
                        result.marker = try markerOf(gpa, registry, source, token, bytes) orelse return null;
                    }
                },
                .string, .function => {
                    if (has_marker) return null;
                    has_marker = true;
                    result.marker = try markerOf(gpa, registry, source, token, bytes) orelse return null;
                    if (token.tag == .function) i = closeOf(tokens, i) + 1;
                },
                else => return null,
            }
        }
        // `none` fills the type, the image or both, whichever the rest left.
        const left = @as(u32, @intFromBool(!has_marker)) + @intFromBool(!has_image);
        if (nones > left) return null;
        if (nones != 0 and !has_marker) result.marker = .{ .style = .none };
        return result;
    }
};

/// What `quotes` gives the quotes of `content` (css-content-3 §quotes).
pub const Quotes = union(enum) {
    /// The quotes of the content's language.
    auto,
    /// No quotes: `open-quote` and `close-quote` show nothing.
    none,
    /// Pairs of strings, the outermost first, each open quote and then its
    /// close quote, in the bytes the caller keeps.
    pairs: Sheet.Range,

    pub const initial: Quotes = .auto;

    /// Reads a value of `quotes`, with each pair's strings appended to
    /// `bytes` as a `Sheet.Range` into `pairs` for each string.
    /// `match-parent` reads as `auto`, the language of the box's parent
    /// being the one zui reads.
    pub fn read(gpa: Allocator, source: []const u8, tokens: []const Token, bytes: *std.ArrayList(u8), pairs: *std.ArrayList(Sheet.Range)) Allocator.Error!?Quotes {
        if (tokens.len == 1 and tokens[0].tag == .ident) {
            const raw = tokens[0].loc.slice(source);
            if (tokenizer.eqlKeyword(raw, "auto") or tokenizer.eqlKeyword(raw, "match-parent")) return .auto;
            if (tokenizer.eqlKeyword(raw, "none")) return .none;
            return null;
        }
        const first: u32 = @intCast(pairs.items.len);
        for (tokens) |token| {
            switch (token.tag) {
                .whitespace => {},
                .string => {
                    const start: u32 = @intCast(bytes.items.len);
                    try Index.decodeValue(gpa, bytes, token.loc.slice(source));
                    try pairs.append(gpa, .{ .start = start, .end = @intCast(bytes.items.len) });
                },
                else => {
                    pairs.shrinkRetainingCapacity(first);
                    return null;
                },
            }
        }
        const count = pairs.items.len - first;
        if (count == 0 or count % 2 != 0) {
            pairs.shrinkRetainingCapacity(first);
            return null;
        }
        return .{ .pairs = .{ .start = first, .end = @intCast(pairs.items.len) } };
    }
};

/// The quotes of `quotes: auto` for the language `language`, a BCP 47 tag
/// such as `fr-CA`, as an open and a close quote for each level, the
/// outermost first: those of the longest start of the tag that CLDR knows
/// (css-content-3 §quotes-property), or CLDR's own where it knows none.
pub fn quotesOf(language: []const u8) []const [2][]const u8 {
    var tag = language;
    while (true) {
        if (language_quotes.get(tag)) |quotes| return quotes;
        const end = std.mem.findLastAny(u8, tag, "-_") orelse break;
        tag = tag[0..end];
    }
    return &.{ .{ "\u{201C}", "\u{201D}" }, .{ "\u{2018}", "\u{2019}" } };
}

/// The quotes that each language of `cldr_delimiters` takes.
const language_quotes: std.StaticStringMapWithEql([]const [2][]const u8, std.static_string_map.eqlAsciiIgnoreCase) = map: {
    @setEvalBranchQuota(200_000);
    var kvs: []const struct { []const u8, []const [2][]const u8 } = &.{};
    for (cldr_delimiters) |row| {
        var tags = std.mem.tokenizeScalar(u8, row[1], ' ');
        while (tags.next()) |tag| kvs = kvs ++ .{.{ tag, row[0] }};
    }
    break :map .initComptime(kvs);
};

/// The `delimiters` of CLDR 48, two levels of quotes and the languages that
/// use them, but for the languages that use those of its root and the regions
/// that use those of their language. Three regions stand for `zh-Hant`, as
/// CLDR's likely subtags read them.
const cldr_delimiters = [_]struct { []const [2][]const u8, []const u8 }{
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{201C}", "\u{201D}" } }, "ast blo bm br ca cv dyo el es-us eu ewo ie it kab kk lij mg mua nnh pms pt-ao pt-ch pt-cv pt-gq pt-gw pt-lu pt-mo pt-mz pt-pt pt-st pt-tl sc sg ti" },
    .{ &.{ .{ "\u{201E}", "\u{201C}" }, .{ "\u{201A}", "\u{2018}" } }, "bs-cyrl cs de dsb et hr hsb is ksh lb luy mk nds sk sl" },
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{2039}", "\u{203A}" } }, "am az-cyrl fa fr-ch gsw jgo kkj mzn rm wae" },
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{201E}", "\u{201C}" } }, "bas be bua ky os ru sah tyv uk" },
    .{ &.{ .{ "\u{201D}", "\u{201D}" }, .{ "\u{2019}", "\u{2019}" } }, "fi he lag rn se sn sv yi" },
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{2018}", "\u{2019}" } }, "dua ksf nb nn no rw" },
    .{ &.{ .{ "\u{300C}", "\u{300D}" }, .{ "\u{300E}", "\u{300F}" } }, "ja yue zh-hant zh-hk zh-mo zh-tw" },
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{AB}", "\u{BB}" } }, "fr hy oc yav" },
    .{ &.{ .{ "\u{2018}", "\u{2019}" }, .{ "\u{201C}", "\u{201D}" } }, "fur ia ti-er tn" },
    .{ &.{ .{ "\u{201D}", "\u{201C}" }, .{ "\u{2019}", "\u{2018}" } }, "ar syr ur" },
    .{ &.{ .{ "\u{201E}", "\u{201C}" }, .{ "\u{201E}", "\u{201C}" } }, "bg lt prg" },
    .{ &.{ .{ "\u{201C}", "\u{201D}" }, .{ "\u{2018}", "\u{2019}" } }, "ff-adlm uz-arab uz-cyrl" },
    .{ &.{ .{ "\u{201E}", "\u{201D}" }, .{ "\u{AB}", "\u{BB}" } }, "nmg pl ro" },
    .{ &.{ .{ "\u{201E}", "\u{201D}" }, .{ "\u{201A}", "\u{2019}" } }, "agq ff" },
    .{ &.{ .{ "\u{201E}", "\u{201D}" }, .{ "\u{BB}", "\u{AB}" } }, "hu szl" },
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{201E}", "\u{201D}" } }, "shi zgh" },
    .{ &.{ .{ "\u{BB}", "\u{AB}" }, .{ "\u{203A}", "\u{2039}" } }, "kk-arab ug" },
    .{ &.{ .{ "\u{201E}", "\u{201D}" }, .{ "\u{2018}", "\u{2019}" } }, "bs" },
    .{ &.{ .{ "\u{201C}", "\u{201D}" }, .{ "\u{AB}", "\u{BB}" } }, "eo" },
    .{ &.{ .{ "\u{AB}", "\u{BB}" }, .{ "\u{201D}", "\u{201C}" } }, "fr-ca" },
    .{ &.{ .{ "\u{201E}", "\u{201C}" }, .{ "\u{AB}", "\u{BB}" } }, "ka" },
    .{ &.{ .{ "\u{2018}", "\u{2019}" }, .{ "\u{2018}", "\u{2019}" } }, "nl" },
    .{ &.{ .{ "\u{201E}", "\u{201D}" }, .{ "\u{2019}", "\u{2019}" } }, "sr" },
    .{ &.{ .{ "\u{201C}", "\u{2019}" }, .{ "\u{201C}", "\u{201D}" } }, "st" },
    .{ &.{ .{ "\u{201C}", "\u{201D}" }, .{ "\u{201C}", "\u{201D}" } }, "tk" },
    .{ &.{ .{ "\u{201C}", "\u{201D}" }, .{ "\u{2019}", "\u{2018}" } }, "uz" },
};

const testing = std.testing;

test {
    _ = @import("cascade/Counters.zig");
    _ = @import("cascade/Generated.zig");
    _ = @import("cascade/content_pictures.zig");
}

fn expectWritten(expected: []const u8, style: Style, value: i32) !void {
    try expectWrittenIn(&Registry.empty, expected, style, value);
}

fn expectWrittenIn(registry: *const Registry, expected: []const u8, style: Style, value: i32) !void {
    var buffer: [max_written]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try registry.write(style, value, .initial, &w);
    try testing.expectEqualStrings(expected, w.buffered());
    try testing.expect(w.buffered().len <= registry.room(style));
}

test "each predefined style writes a value as css-counter-styles-3 defines it, and its fallback outside its range" {
    try expectWritten("7", .decimal, 7);
    try expectWritten("-12", .decimal, -12);
    try expectWritten("07", .decimal_leading_zero, 7);
    try expectWritten("12", .decimal_leading_zero, 12);
    try expectWritten("-5", .decimal_leading_zero, -5);
    try expectWritten("a", .lower_alpha, 1);
    try expectWritten("z", .lower_alpha, 26);
    try expectWritten("AA", .upper_alpha, 27);
    try expectWritten("ZZ", .upper_latin, 702);
    try expectWritten("0", .lower_alpha, 0);
    try expectWritten("-1", .lower_alpha, -1);
    try expectWritten("iv", .lower_roman, 4);
    try expectWritten("MCMXCIV", .upper_roman, 1994);
    try expectWritten("MMMDCCCLXXXVIII", .upper_roman, 3888);
    try expectWritten("4000", .lower_roman, 4000);
    try expectWritten("-3", .upper_roman, -3);
    try expectWritten("\u{2022}", .disc, 3);
    try expectWritten("\u{25B8}", .disclosure_closed, -4);
    try expectWritten("", .none, 3);
    try expectWritten("\u{3B3}", .lower_greek, 3);
    try expectWritten("\u{3C9}", .lower_greek, 24);
    try expectWritten("\u{661}\u{662}", .arabic_indic, 12);
    try expectWritten("\u{4E00}\u{3007}", .cjk_decimal, 10);
    try expectWritten("\u{535}", .armenian, 5);
    try expectWritten("\u{54C}\u{543}\u{53A}\u{531}", .upper_armenian, 1111);
    try expectWritten("\u{56C}\u{564}", .lower_armenian, 34);
    try expectWritten("\u{10D8}\u{10D0}", .georgian, 11);
    try expectWritten("\u{5D8}\u{5D5}", .hebrew, 15);
    try expectWritten("\u{5E7}\u{5D9}\u{5D7}", .hebrew, 118);
    try expectWritten("\u{3044}", .hiragana, 2);
    try expectWritten("\u{30ED}", .katakana_iroha, 2);
    try expectWritten("-1", .cjk_decimal, -1);
    try expectWritten("亥", .cjk_earthly_branch, 12);
    try expectWritten("一三", .cjk_earthly_branch, 13);
    try expectWritten("癸", .cjk_heavenly_stem, 10);
    try expectWritten("一一", .cjk_heavenly_stem, 11);
    try expectWritten("-1", .cjk_heavenly_stem, -1);
    try expectWritten("가가", .hangul, 15);
    try expectWritten("ㅎ", .hangul_consonant, 14);
    try expectWritten("ፐ", .ethiopic_halehame_ti_er, 31);
    try expectWritten("ፐ", .ethiopic_halehame_ti_et, 34);
    var longest: [max_written]u8 = undefined;
    var w: Writer = .fixed(&longest);
    try Registry.empty.write(.decimal, std.math.minInt(i32), .initial, &w);
    try testing.expectEqual(11, w.buffered().len);
}

test "the complex styles of §7 write the ideographic, Hangul and Ethiopic numbers" {
    try expectWritten("\u{5341}", .simp_chinese_informal, 10);
    try expectWritten("\u{5341}\u{4E00}", .trad_chinese_informal, 11);
    try expectWritten("\u{4E8C}\u{5341}", .cjk_ideographic, 20);
    try expectWritten("\u{4E00}\u{767E}\u{96F6}\u{4E00}", .simp_chinese_informal, 101);
    try expectWritten("\u{4E00}\u{767E}\u{4E00}\u{5341}", .simp_chinese_informal, 110);
    try expectWritten("\u{4E00}\u{5343}\u{96F6}\u{4E00}\u{5341}", .trad_chinese_informal, 1010);
    try expectWritten("\u{58F9}\u{62FE}", .simp_chinese_formal, 10);
    try expectWritten("\u{8CA0}\u{4E09}", .trad_chinese_informal, -3);
    try expectWritten("\u{96F6}", .trad_chinese_formal, 0);
    try expectWritten("\u{5343}\u{4E8C}\u{767E}\u{4E09}\u{5341}\u{56DB}", .japanese_informal, 1234);
    try expectWritten("\u{58F1}\u{62FE}", .japanese_formal, 10);
    try expectWritten("\u{3007}", .japanese_informal, 0);
    try expectWritten("\u{30DE}\u{30A4}\u{30CA}\u{30B9}\u{4E00}", .japanese_informal, -1);
    try expectWritten("\u{C77C}\u{CC9C}\u{C774}\u{BC31}", .korean_hangul_formal, 1200);
    try expectWritten("\u{5341}", .korean_hanja_informal, 10);
    try expectWritten("\u{58F9}\u{4EDF}", .korean_hanja_formal, 1000);
    try expectWritten("\u{1369}", .ethiopic_numeric, 1);
    try expectWritten("\u{1372}", .ethiopic_numeric, 10);
    try expectWritten("\u{137B}", .ethiopic_numeric, 100);
    try expectWritten("\u{137B}\u{1369}", .ethiopic_numeric, 101);
    try expectWritten("\u{137C}", .ethiopic_numeric, 10000);
    try expectWritten("\u{1371}\u{137B}\u{137A}\u{1371}", .ethiopic_numeric, 999);
    try expectWritten("\u{137C}\u{1369}", .ethiopic_numeric, 10001);
    try expectWritten("0", .ethiopic_numeric, 0);
}

test "a longhand style writes every value of a counter in groups of four digits (§7.3)" {
    try expectWritten("一万零一", .simp_chinese_informal, 10_001);
    try expectWritten("十万零十", .simp_chinese_informal, 100_010);
    try expectWritten("一亿零一", .simp_chinese_informal, 100_000_001);
    try expectWritten("一亿零一万", .simp_chinese_informal, 100_010_000);
    try expectWritten("壹億壹仟萬", .trad_chinese_formal, 110_000_000);
    try expectWritten("負二十一億四千七百四十八萬三千六百四十八", .cjk_ideographic, std.math.minInt(i32));
    try expectWritten("一万千百十一", .japanese_informal, 11_111);
    try expectWritten("壱億弐阡参百四拾伍萬六阡七百八拾九", .japanese_formal, 123_456_789);
    try expectWritten("일만 이천삼백사십오", .korean_hangul_formal, 12_345);
    try expectWritten("마이너스 萬 一", .korean_hanja_informal, -10_001);
    try expectWritten("一億 十萬", .korean_hanja_informal, 100_100_000);
    try expectWritten("壹億", .korean_hanja_formal, 100_000_000);
}

test "a marker writes a style's prefix, its representation and its suffix" {
    var buffer: [64]u8 = undefined;
    const cases = [_]struct { Style, i32, []const u8 }{
        .{ .decimal, 3, "3. " },
        .{ .upper_roman, 4, "IV. " },
        .{ .square, 1, "\u{25AA} " },
        .{ .cjk_decimal, 2, "\u{4E8C}\u{3001}" },
        .{ .ethiopic_numeric, 2, "\u{136A}/ " },
        .{ .korean_hangul_formal, 1, "\u{C77C}, " },
    };
    for (cases) |case| {
        var w: Writer = .fixed(&buffer);
        try Registry.empty.writeMarker(case[0], case[1], .initial, &w);
        try testing.expectEqualStrings(case[2], w.buffered());
        try testing.expect(w.buffered().len <= Registry.empty.markerRoom(case[0]));
    }
    try testing.expectEqual(Style.lower_alpha, Registry.empty.named("lower-alpha"));
    try testing.expectEqual(Style.lower_roman, Registry.empty.named("Lower-Roman"));
    try testing.expectEqual(Style.decimal, Registry.empty.named("no-such-style"));
    try testing.expectEqual(Style.none, Registry.empty.named("none"));
}

test "a disclosure triangle points to where the lines or the blocks of its element end (css-counter-styles-3 §6.1)" {
    const Case = struct { logical.Flow, []const u8, []const u8 };
    const cases = [_]Case{
        .{ .initial, "\u{25B8}", "\u{25BE}" },
        .{ .{ .is_rtl = true }, "\u{25C2}", "\u{25BE}" },
        .{ .{ .mode = .vertical_rl }, "\u{25BE}", "\u{25C2}" },
        .{ .{ .mode = .vertical_rl, .is_rtl = true }, "\u{25B4}", "\u{25C2}" },
        .{ .{ .mode = .vertical_lr }, "\u{25BE}", "\u{25B8}" },
        .{ .{ .mode = .sideways_lr }, "\u{25B4}", "\u{25B8}" },
    };
    var buffer: [max_written]u8 = undefined;
    for (cases) |case| {
        for ([_]Style{ .disclosure_closed, .disclosure_open }, [_][]const u8{ case[1], case[2] }) |style, expected| {
            var w: Writer = .fixed(&buffer);
            try Registry.empty.write(style, 1, case[0], &w);
            try testing.expectEqualStrings(expected, w.buffered());
        }
    }
}

/// The tokens of `value`, with no white space at either end.
fn tokensOf(gpa: Allocator, value: [:0]const u8) !std.ArrayList(Token) {
    var tokens: std.ArrayList(Token) = .empty;
    var it: tokenizer.Tokenizer = .init(value);
    while (true) {
        const token = it.next();
        if (token.tag == .eof) break;
        try tokens.append(gpa, token);
    }
    return tokens;
}

/// The registry of the sheet `source`, which `layers` places no rule of in
/// a layer.
fn registryOf(gpa: Allocator, source: [:0]const u8) !struct { Sheet, Registry } {
    var sheet = try Sheet.parse(gpa, source, null);
    errdefer sheet.deinit(gpa);
    const registry: Registry = try .init(gpa, &sheet, &.{});
    return .{ sheet, registry };
}

test "@counter-style defines a style of each system, with its descriptors (css-counter-styles-3 §3)" {
    const gpa = testing.allocator;
    var sheet, var registry = try registryOf(gpa,
        \\@counter-style thumbs { system: cyclic; symbols: "a" "b" "c"; suffix: " " }
        \\@counter-style stars { system: symbolic; symbols: "*" "\2020"; }
        \\@counter-style binary { system: numeric; symbols: "0" "1"; prefix: "("; suffix: ")"; }
        \\@counter-style letters { system: alphabetic; symbols: x y; }
        \\@counter-style picks { system: fixed 3; symbols: one two; }
        \\@counter-style coins { system: additive; additive-symbols: 5 V, 1 I; range: 1 20; }
        \\@counter-style padded { system: extends decimal; pad: 3 "0"; negative: "(" ")"; }
        \\@counter-style low { system: numeric; symbols: "0" "1" "2"; range: infinite 2, 10 infinite; }
        \\@counter-style lower-roman { system: cyclic; symbols: "r"; }
        \\@counter-style disc { system: cyclic; symbols: "x"; }
        \\@counter-style broken { system: numeric; symbols: "0"; }
        \\@counter-style accented { system: alphabetic; symbols: "a\0304" "a\0301"; pad: 3 o; }
        \\@counter-style wide { system: alphabetic; symbols: a inherit; }
    );
    defer sheet.deinit(gpa);
    defer registry.deinit(gpa);
    try expectWrittenIn(&registry, "a", registry.named("thumbs"), 1);
    try expectWrittenIn(&registry, "c", registry.named("thumbs"), 3);
    try expectWrittenIn(&registry, "a", registry.named("thumbs"), 4);
    try expectWrittenIn(&registry, "c", registry.named("thumbs"), 0);
    try expectWrittenIn(&registry, "\u{2020}\u{2020}", registry.named("stars"), 4);
    try expectWrittenIn(&registry, "101", registry.named("binary"), 5);
    try expectWrittenIn(&registry, "-101", registry.named("binary"), -5);
    try expectWrittenIn(&registry, "yx", registry.named("letters"), 5);
    try expectWrittenIn(&registry, "two", registry.named("picks"), 4);
    try expectWrittenIn(&registry, "2", registry.named("picks"), 2);
    try expectWrittenIn(&registry, "VIII", registry.named("coins"), 8);
    try expectWrittenIn(&registry, "21", registry.named("coins"), 21);
    try expectWrittenIn(&registry, "007", registry.named("padded"), 7);
    // The negative sign's two graphemes count toward the pad.
    try expectWrittenIn(&registry, "(7)", registry.named("padded"), -7);
    try expectWrittenIn(&registry, "2", registry.named("low"), 2);
    try expectWrittenIn(&registry, "5", registry.named("low"), 5);
    try expectWrittenIn(&registry, "101", registry.named("low"), 10);
    // A sheet may define a predefined style again, but neither the bullets
    // nor decimal, and a rule with too few symbols defines nothing.
    try expectWrittenIn(&registry, "r", .lower_roman, 9);
    try expectWrittenIn(&registry, "\u{2022}", .disc, 1);
    try testing.expectEqual(Style.decimal, registry.named("broken"));
    try expectWrittenIn(&registry, "ooa\u{304}", registry.named("accented"), 1);
    try testing.expectEqual(Style.decimal, registry.named("wide"));
    var buffer: [16]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try registry.writeMarker(registry.named("binary"), 2, .initial, &w);
    try testing.expectEqualStrings("(10)", w.buffered());
}

test "a style past its range or that cannot write a value takes its fallback, and a loop of fallbacks ends in decimal" {
    const gpa = testing.allocator;
    var sheet, var registry = try registryOf(gpa,
        \\@counter-style few { system: fixed; symbols: A B C; fallback: lower-roman; }
        \\@counter-style small { system: extends decimal; range: 1 3; fallback: upper-alpha; }
        \\@counter-style odd { system: additive; additive-symbols: 2 "two"; fallback: few; }
        \\@counter-style ping { system: cyclic; symbols: p; range: 1 1; fallback: pong; }
        \\@counter-style pong { system: cyclic; symbols: q; range: 2 2; fallback: ping; }
        \\@counter-style lost { system: fixed; symbols: z; fallback: nowhere; }
    );
    defer sheet.deinit(gpa);
    defer registry.deinit(gpa);
    try expectWrittenIn(&registry, "B", registry.named("few"), 2);
    try expectWrittenIn(&registry, "v", registry.named("few"), 5);
    try expectWrittenIn(&registry, "3", registry.named("small"), 3);
    try expectWrittenIn(&registry, "E", registry.named("small"), 5);
    try expectWrittenIn(&registry, "twotwo", registry.named("odd"), 4);
    try expectWrittenIn(&registry, "C", registry.named("odd"), 3);
    try expectWrittenIn(&registry, "p", registry.named("ping"), 1);
    try expectWrittenIn(&registry, "q", registry.named("ping"), 2);
    try expectWrittenIn(&registry, "3", registry.named("ping"), 3);
    try expectWrittenIn(&registry, "2", registry.named("lost"), 2);
}

test "extends takes the system and descriptors of the style it extends, and a loop of extends extends decimal" {
    const gpa = testing.allocator;
    var sheet, var registry = try registryOf(gpa,
        \\@counter-style paren-roman { system: extends upper-roman; prefix: "("; suffix: ") "; }
        \\@counter-style chinese-dot { system: extends simp-chinese-informal; suffix: "."; }
        \\@counter-style chinese-few { system: extends simp-chinese-informal; range: 1 3; }
        \\@counter-style later { system: extends earlier; suffix: "!" }
        \\@counter-style earlier { system: alphabetic; symbols: a b; suffix: "?" }
        \\@counter-style loop-a { system: extends loop-b; }
        \\@counter-style loop-b { system: extends loop-a; suffix: "b" }
        \\@counter-style to-loop { system: extends loop-b; prefix: "a" }
        \\@counter-style with-symbols { system: extends decimal; symbols: x; }
    );
    defer sheet.deinit(gpa);
    defer registry.deinit(gpa);
    var buffer: [64]u8 = undefined;
    const cases = [_]struct { []const u8, i32, []const u8 }{
        .{ "paren-roman", 9, "(IX) " },
        .{ "chinese-dot", 12, "\u{5341}\u{4E8C}." },
        .{ "chinese-few", 4, "四、" },
        .{ "chinese-few", 10, "一〇、" },
        .{ "later", 3, "aa!" },
        .{ "loop-a", 3, "3. " },
        .{ "loop-b", 3, "3b" },
        .{ "to-loop", 3, "a3b" },
        .{ "with-symbols", 3, "3. " },
    };
    for (cases) |case| {
        var w: Writer = .fixed(&buffer);
        try registry.writeMarker(registry.named(case[0]), case[1], .initial, &w);
        try testing.expectEqualStrings(case[2], w.buffered());
    }
}

test "symbols() defines an anonymous style, symbolic unless it names another system" {
    const gpa = testing.allocator;
    const source =
        \\.a { list-style-type: symbols("*" "+") }
        \\.b { list-style-type: symbols(cyclic "o") }
        \\.c { list-style-type: symbols(numeric "0") }
    ;
    var sheet, var registry = try registryOf(gpa, source);
    defer sheet.deinit(gpa);
    defer registry.deinit(gpa);
    const first = std.mem.find(u8, source, "symbols(").?;
    const second = std.mem.findPos(u8, source, first + 1, "symbols(").?;
    const third = std.mem.findPos(u8, source, second + 1, "symbols(").?;
    const symbolic = registry.anonymousAt(@intCast(first)).?;
    try expectWrittenIn(&registry, "++", symbolic, 4);
    try expectWrittenIn(&registry, "o", registry.anonymousAt(@intCast(second)).?, 7);
    try testing.expectEqual(null, registry.anonymousAt(@intCast(third)));
    var buffer: [16]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try registry.writeMarker(symbolic, 1, .initial, &w);
    try testing.expectEqualStrings("* ", w.buffered());
}

test "speak-as speaks a marker's number, a bullet or its representation" {
    const gpa = testing.allocator;
    var sheet, var registry = try registryOf(gpa,
        \\@counter-style said { system: alphabetic; symbols: a b; speak-as: numbers; }
        \\@counter-style as-roman { system: cyclic; symbols: x; speak-as: lower-roman; }
    );
    defer sheet.deinit(gpa);
    defer registry.deinit(gpa);
    const cases = [_]struct { Style, i32, []const u8 }{
        .{ registry.named("said"), 3, "3" },
        .{ registry.named("as-roman"), 3, "iii" },
        .{ .disc, 3, "\u{2022}" },
        .{ .lower_alpha, 3, "c" },
        .{ .upper_roman, 3, "3" },
    };
    for (cases) |case| {
        var buffer: [16]u8 = undefined;
        var w: Writer = .fixed(&buffer);
        try registry.writeSpoken(case[0], case[1], &w);
        try testing.expectEqualStrings(case[2], w.buffered());
    }
}

fn readAll(gpa: Allocator, property: Property, value: [:0]const u8, ops: *std.ArrayList(Op)) !?void {
    var tokens = try tokensOf(gpa, value);
    defer tokens.deinit(gpa);
    return readOps(gpa, property, value, tokens.items, ops);
}

test "a list of counters takes each name with its integer, or the property's own" {
    const gpa = testing.allocator;
    var ops: std.ArrayList(Op) = .empty;
    defer ops.deinit(gpa);
    try testing.expect(try readAll(gpa, .counter_increment, "section chapter 2", &ops) != null);
    try testing.expectEqualSlices(Op, &.{
        .{ .name = .fromName("section"), .value = 1 },
        .{ .name = .fromName("chapter"), .value = 2 },
    }, ops.items);
    ops.clearRetainingCapacity();
    try testing.expect(try readAll(gpa, .counter_reset, "list-item -3 reversed(list-item) reversed( x ) 4", &ops) != null);
    try testing.expectEqualSlices(Op, &.{
        .{ .name = .list_item, .value = -3 },
        .{ .name = .list_item, .value = 0, .is_reversed = true, .is_counted = true },
        .{ .name = .fromName("x"), .value = 4, .is_reversed = true },
    }, ops.items);
    ops.clearRetainingCapacity();
    try testing.expect(try readAll(gpa, .counter_set, "none", &ops) != null);
    try testing.expectEqual(0, ops.items.len);
    // No reversed counter outside `counter-reset`, no fraction, and no
    // CSS-wide keyword as a name.
    try testing.expectEqual(null, try readAll(gpa, .counter_increment, "reversed(x)", &ops));
    try testing.expectEqual(null, try readAll(gpa, .counter_set, "x 1.5", &ops));
    try testing.expectEqual(null, try readAll(gpa, .counter_reset, "a inherit", &ops));
    try testing.expectEqual(0, ops.items.len);
}

test "list-style sets the type, the position and the image, and none takes the type where no other is given" {
    const gpa = testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    const cases = [_]struct { [:0]const u8, ?ListStyle }{
        .{ "square inside", .{ .marker = .{ .style = .square }, .position = .inside } },
        .{ "inside", .{ .position = .inside } },
        .{ "none", .{ .marker = .{ .style = .none } } },
        .{ "none none", .{ .marker = .{ .style = .none } } },
        .{ "url(a.png) none", .{ .marker = .{ .style = .none }, .image = .{ .tokens = .{ .start = 0, .end = 1 } } } },
        .{ "upper-roman none", .{ .marker = .{ .style = .upper_roman } } },
        .{ "linear-gradient(red, blue) georgian", .{ .marker = .{ .style = .georgian }, .image = .{ .tokens = .{ .start = 0, .end = 6 } } } },
        .{ "inside outside", null },
        .{ "none none none", null },
    };
    for (cases) |case| {
        var tokens = try tokensOf(gpa, case[0]);
        defer tokens.deinit(gpa);
        try testing.expectEqual(case[1], try ListStyle.read(gpa, &Registry.empty, case[0], tokens.items, 0, &bytes));
    }
    const tokens = [_]Token{.{ .tag = .string, .loc = .{ .start = 0, .end = 7 } }};
    const dash = (try readMarker(gpa, &Registry.empty, "\"\\2014\"", &tokens, &bytes)).?;
    try testing.expectEqualStrings("\u{2014}", bytes.items[dash.string.start..dash.string.end]);
}

test "quotes reads pairs of strings, auto and none, and auto gives the quotes of a language" {
    const gpa = testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    var pairs: std.ArrayList(Sheet.Range) = .empty;
    defer pairs.deinit(gpa);
    const source = "\"<\" \">\" '[' ']'";
    var tokens = try tokensOf(gpa, source);
    defer tokens.deinit(gpa);
    const read = (try Quotes.read(gpa, source, tokens.items, &bytes, &pairs)).?;
    try testing.expectEqual(4, read.pairs.len());
    const third = pairs.items[read.pairs.start + 2];
    try testing.expectEqualStrings("[", bytes.items[third.start..third.end]);
    var odd = try tokensOf(gpa, "'a' 'b' 'c'");
    defer odd.deinit(gpa);
    try testing.expectEqual(null, try Quotes.read(gpa, "'a' 'b' 'c'", odd.items, &bytes, &pairs));
    try testing.expectEqual(4, pairs.items.len);
    try testing.expectEqualStrings("\u{201E}", quotesOf("de-AT")[0][0]);
    try testing.expectEqualStrings("\u{201C}", quotesOf("")[0][0]);
    try testing.expectEqualStrings("\u{AB}", quotesOf("fr-FR")[1][0]);
    try testing.expectEqualStrings("\u{2039}", quotesOf("fr-ch")[1][0]);
    try testing.expectEqualStrings("\u{300C}", quotesOf("zh-Hant-HK")[0][0]);
    try testing.expectEqualStrings("\u{201C}", quotesOf("zh-Hans-HK")[0][0]);
    try testing.expectEqualStrings("\u{2018}", quotesOf("en-GB")[1][0]);
    try testing.expectEqualStrings("\u{300E}", quotesOf("JA")[1][0]);
}

test "a weight and a length that take no negative number clamp a math function to 0 (css-values-4 §calc-range)" {
    var sheet, var registry = try registryOf(testing.allocator,
        \\@counter-style clamped { system: additive; additive-symbols: 1 I, calc(-1) X; range: infinite infinite }
        \\@counter-style negative { system: additive; additive-symbols: 1 I, -1 X; range: infinite infinite }
        \\@counter-style padded { system: numeric; symbols: "0" "1"; pad: calc(1 + 2) "0" }
    );
    defer sheet.deinit(testing.allocator);
    defer registry.deinit(testing.allocator);
    try expectWrittenIn(&registry, "I", registry.named("clamped"), 1);
    try expectWrittenIn(&registry, "X", registry.named("clamped"), 0);
    try expectWrittenIn(&registry, "-I", registry.named("clamped"), -1);
    // No style has the name of a rule that defines none.
    try testing.expectEqual(Style.decimal, registry.named("negative"));
    try expectWrittenIn(&registry, "001", registry.named("padded"), 1);
}
