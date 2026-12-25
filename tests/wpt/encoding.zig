//! The encoding of a style sheet a page loads, and its text in UTF-8, as CSS
//! Syntax Level 3 §input-byte-stream decodes one: by its byte order mark, the
//! `charset` of its `Content-Type`, its `@charset`, or the encoding of the
//! page. Modelled on std.unicode, whose UTF-16 it reads.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// An encoding of the WHATWG Encoding Standard that the loader decodes.
pub const Encoding = enum {
    utf_8,
    utf_16le,
    utf_16be,
    windows_1252,
    windows_874,
    koi8_r,
    iso_8859_5,
    iso_8859_6,
    iso_8859_7,
    iso_8859_8,
    /// One of the standard's encodings of several bytes a character, which
    /// the loader does not decode.
    multibyte,

    /// The encoding `label` names, or null when it names none (Encoding
    /// §names-and-labels).
    pub fn of(label: []const u8) ?Encoding {
        return labels.get(std.mem.trim(u8, label, " \t\n\x0c\r"));
    }

    const labels = std.StaticStringMapWithEql(Encoding, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
        .{ "utf-8", .utf_8 },             .{ "utf8", .utf_8 },
        .{ "utf-16", .utf_16le },         .{ "utf-16le", .utf_16le },
        .{ "utf-16be", .utf_16be },       .{ "windows-1252", .windows_1252 },
        .{ "iso-8859-1", .windows_1252 }, .{ "latin1", .windows_1252 },
        .{ "us-ascii", .windows_1252 },   .{ "ascii", .windows_1252 },
        .{ "iso-8859-11", .windows_874 }, .{ "windows-874", .windows_874 },
        .{ "tis-620", .windows_874 },     .{ "koi8-r", .koi8_r },
        .{ "koi8", .koi8_r },             .{ "iso-8859-5", .iso_8859_5 },
        .{ "cyrillic", .iso_8859_5 },     .{ "iso-8859-6", .iso_8859_6 },
        .{ "arabic", .iso_8859_6 },       .{ "iso-8859-7", .iso_8859_7 },
        .{ "greek", .iso_8859_7 },        .{ "iso-8859-8", .iso_8859_8 },
        .{ "hebrew", .iso_8859_8 },       .{ "shift_jis", .multibyte },
        .{ "shift-jis", .multibyte },     .{ "sjis", .multibyte },
        .{ "windows-31j", .multibyte },   .{ "big5", .multibyte },
        .{ "euc-jp", .multibyte },        .{ "euc-kr", .multibyte },
        .{ "gb2312", .multibyte },        .{ "gbk", .multibyte },
        .{ "gb18030", .multibyte },       .{ "iso-2022-jp", .multibyte },
    });

    /// The characters of an encoding of one byte a character from the byte
    /// `first` on. A byte below it is the character of that number.
    const Upper = struct { first: u8, text: []const u8 };

    fn upper(encoding: Encoding) ?Upper {
        return switch (encoding) {
            .windows_1252 => .{ .first = 0x80, .text = "€\u{fffd}‚ƒ„…†‡ˆ‰Š‹Œ\u{fffd}Ž\u{fffd}\u{fffd}‘’“”•–—˜™š›œ\u{fffd}žŸ" },
            .koi8_r => .{ .first = 0x80, .text = "─│┌┐└┘├┤┬┴┼▀▄█▌▐░▒▓⌠■∙√≈≤≥\u{a0}⌡°²·÷" ++
                "═║╒ё╓╔╕╖╗╘╙╚╛╜╝╞╟╠╡Ё╢╣╤╥╦╧╨╩╪╫╬©" ++
                "юабцдефгхийклмнопярстужвьызшэщчъ" ++
                "ЮАБЦДЕФГХИЙКЛМНОПЯРСТУЖВЬЫЗШЭЩЧЪ" },
            .windows_874 => .{ .first = 0x80, .text = "€\u{fffd}\u{fffd}\u{fffd}\u{fffd}…\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}‘’“”•–—\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}" ++
                "\u{a0}กขฃคฅฆงจฉชซฌญฎฏฐฑฒณดตถทธนบปผฝพฟ" ++
                "ภมยรฤลฦวศษสหฬอฮฯะัาำิีึืฺุู\u{fffd}\u{fffd}\u{fffd}\u{fffd}฿" ++
                "เแโใไๅๆ็่้๊๋์ํ๎๏๐๑๒๓๔๕๖๗๘๙๚๛\u{fffd}\u{fffd}\u{fffd}\u{fffd}" },
            .iso_8859_5 => .{ .first = 0xa0, .text = "\u{a0}ЁЂЃЄЅІЇЈЉЊЋЌ\u{ad}ЎЏАБВГДЕЖЗИЙКЛМНОП" ++
                "РСТУФХЦЧШЩЪЫЬЭЮЯабвгдежзийклмноп" ++
                "рстуфхцчшщъыьэюя№ёђѓєѕіїјљњћќ§ўџ" },
            .iso_8859_6 => .{ .first = 0xa0, .text = "\u{a0}\u{fffd}\u{fffd}\u{fffd}¤\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}،\u{ad}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}؛\u{fffd}\u{fffd}\u{fffd}؟" ++
                "\u{fffd}ءآأؤإئابةتثجحخدذرزسشصضطظعغ\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}" ++
                "ـفقكلمنهوىيًٌٍَُِّْ\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}" },
            .iso_8859_7 => .{ .first = 0xa0, .text = "\u{a0}‘’£€₯¦§¨©ͺ«¬\u{ad}\u{fffd}―°±²³΄΅Ά·ΈΉΊ»Ό½ΎΏ" ++
                "ΐΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡ\u{fffd}ΣΤΥΦΧΨΩΪΫάέήί" ++
                "ΰαβγδεζηθικλμνξοπρςστυφχψωϊϋόύώ\u{fffd}" },
            .iso_8859_8 => .{ .first = 0xa0, .text = "\u{a0}\u{fffd}¢£¤¥¦§¨©×«¬\u{ad}®¯°±²³´µ¶·¸¹÷»¼½¾\u{fffd}" ++
                "\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}\u{fffd}‗" ++
                "אבגדהוזחטיךכלםמןנסעףפץצקרשת\u{fffd}\u{fffd}\u{200e}\u{200f}\u{fffd}" },
            else => null,
        };
    }
};

/// The encoding of `bytes`, a sheet served with the `charset` that `header`
/// names, if any, and loaded by a page in `environment` (CSS Syntax Level 3
/// §determine-the-fallback-encoding).
pub fn sniff(bytes: []const u8, header: ?[]const u8, environment: Encoding) Encoding {
    if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) return .utf_8;
    if (std.mem.startsWith(u8, bytes, "\xfe\xff")) return .utf_16be;
    if (std.mem.startsWith(u8, bytes, "\xff\xfe")) return .utf_16le;
    if (header) |label| if (Encoding.of(label)) |found| return found;
    const opening = "@charset \"";
    if (std.mem.startsWith(u8, bytes, opening)) {
        const rest = bytes[opening.len..@min(bytes.len, 1024)];
        if (std.mem.findScalar(u8, rest, '"')) |end| if (std.mem.startsWith(u8, rest[end..], "\";")) {
            if (Encoding.of(rest[0..end])) |found| return switch (found) {
                .utf_16le, .utf_16be => .utf_8,
                else => found,
            };
        };
    }
    return environment;
}

/// `bytes` in UTF-8 without a byte order mark, by `encoding`, with each
/// sequence that is no character of it as U+FFFD (Encoding §decode). The
/// caller owns the text.
pub fn decode(gpa: Allocator, bytes: []const u8, encoding: Encoding) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    switch (encoding) {
        .utf_8 => {
            const text = if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes;
            try out.print(gpa, "{f}", .{std.unicode.fmtUtf8(text)});
        },
        .utf_16le, .utf_16be => {
            const units = try gpa.alloc(u16, bytes.len / 2);
            defer gpa.free(units);
            for (units, 0..) |*unit, i| {
                const read = std.mem.readInt(u16, bytes[2 * i ..][0..2], if (encoding == .utf_16le) .little else .big);
                unit.* = std.mem.nativeToLittle(u16, read);
            }
            const text = if (units.len != 0 and std.mem.littleToNative(u16, units[0]) == 0xfeff) units[1..] else units;
            try out.print(gpa, "{f}", .{std.unicode.fmtUtf16Le(text)});
            if (bytes.len % 2 != 0) try out.appendSlice(gpa, "\u{fffd}");
        },
        else => {
            const table: Encoding.Upper = encoding.upper() orelse .{ .first = 0x80, .text = "" };
            for (bytes) |byte| {
                var buffer: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(characterOf(table, byte), &buffer) catch unreachable;
                try out.appendSlice(gpa, buffer[0..len]);
            }
        },
    }
    return out.toOwnedSlice(gpa);
}

fn characterOf(table: Encoding.Upper, byte: u8) u21 {
    if (byte < table.first) return byte;
    var characters = std.unicode.Utf8View.initUnchecked(table.text).iterator();
    for (0..byte - table.first) |_| _ = characters.nextCodepoint() orelse break;
    // The last bytes of windows-1252 are the characters of their numbers.
    return characters.nextCodepoint() orelse if (table.text.len == 0) 0xfffd else byte;
}

test "a sheet's encoding comes from its byte order mark, then its header, then its @charset, then its page (CSS Syntax Level 3 §input-byte-stream)" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(Encoding.utf_16be, sniff("\xfe\xff\x00@", "utf-8", .utf_8));
    try expectEqual(Encoding.koi8_r, sniff("@charset \"iso-8859-5\";", "KOI8-R", .utf_8));
    try expectEqual(Encoding.iso_8859_5, sniff("@charset \"iso-8859-5\";", "bogus", .utf_8));
    try expectEqual(Encoding.utf_8, sniff("@charset \"utf-16be\";", null, .windows_1252));
    try expectEqual(Encoding.windows_1252, sniff("@charset 'iso-8859-5';", null, .windows_1252));
    try expectEqual(Encoding.windows_1252, sniff("@charset \"bogus\";", null, .windows_1252));
}

test "a sheet decodes to UTF-8 by its encoding" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, Encoding, []const u8 }{
        .{ "t\xe9st \x80\xa0", .windows_1252, "t\u{e9}st \u{20ac}\u{a0}" },
        .{ "t\xe9st", .koi8_r, "t\u{418}st" },
        .{ "t\xe9st", .iso_8859_5, "t\u{449}st" },
        .{ "\x85\xff", .iso_8859_7, "\u{85}\u{fffd}" },
        .{ "\xef\xbb\xbfa\xff", .utf_8, "a\u{fffd}" },
        .{ "\xff\xfea\x00\x73\x5e", .utf_16le, "a\u{5e73}" },
        .{ "\x00a\xd8", .utf_16be, "a\u{fffd}" },
        .{ "a\x95", .multibyte, "a\u{fffd}" },
    };
    for (cases) |case| {
        const bytes, const encoding, const expected = case;
        const text = try decode(gpa, bytes, encoding);
        defer gpa.free(text);
        try std.testing.expectEqualStrings(expected, text);
    }
}
