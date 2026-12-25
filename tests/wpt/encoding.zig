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
    shift_jis,
    euc_jp,
    big5,
    /// One of the standard's other encodings of several bytes a character,
    /// which the loader does not decode.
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
        .{ "hebrew", .iso_8859_8 },       .{ "shift_jis", .shift_jis },
        .{ "shift-jis", .shift_jis },     .{ "sjis", .shift_jis },
        .{ "windows-31j", .shift_jis },   .{ "big5", .big5 },
        .{ "euc-jp", .euc_jp },           .{ "euc-kr", .multibyte },
        .{ "gb2312", .multibyte },        .{ "gbk", .multibyte },
        .{ "gb18030", .multibyte },       .{ "iso-2022-jp", .multibyte },
    });

    /// The files of web-platform-tests that hold the indexes of an encoding
    /// of several bytes a character, or null for one it does without.
    pub fn indexPaths(encoding: Encoding) [2]?[]const u8 {
        const japanese = "encoding/legacy-mb-japanese/euc-jp/";
        return switch (encoding) {
            .shift_jis => .{ japanese ++ "jis0208_index.js", null },
            .euc_jp => .{ japanese ++ "jis0208_index.js", japanese ++ "jis0212_index.js" },
            .big5 => .{ "encoding/legacy-mb-tchinese/big5/big5_index.js", null },
            else => .{ null, null },
        };
    }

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

/// The characters of an encoding of several bytes a character by their
/// pointers, with 0 at a pointer to none (Encoding §indexes).
pub const Indexes = struct {
    /// Index jis0208 or Big5.
    first: []const u21 = &.{},
    /// Index jis0212.
    second: []const u21 = &.{},

    /// The index that `source`, a script of web-platform-tests, sets a
    /// variable to: an array of numbers and `null`. The caller owns it.
    pub fn parse(gpa: Allocator, source: []const u8) Allocator.Error![]const u21 {
        var characters: std.ArrayList(u21) = .empty;
        errdefer characters.deinit(gpa);
        const start = std.mem.findScalar(u8, source, '[') orelse source.len;
        var items = std.mem.tokenizeAny(u8, source[start..], "[], \t\r\n;");
        while (items.next()) |item| try characters.append(gpa, std.fmt.parseInt(u21, item, 10) catch 0);
        return characters.toOwnedSlice(gpa);
    }

    fn at(index: []const u21, pointer: usize) ?u21 {
        return if (pointer < index.len and index[pointer] != 0) index[pointer] else null;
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

/// `bytes` in UTF-8 without a byte order mark, by `encoding` and its
/// `indexes`, with each sequence that is no character of it as U+FFFD
/// (Encoding §decode). The caller owns the text.
pub fn decode(gpa: Allocator, bytes: []const u8, encoding: Encoding, indexes: Indexes) Allocator.Error![]u8 {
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
        .shift_jis, .euc_jp, .big5 => {
            var rest = bytes;
            while (rest.len != 0) {
                const read = readSequence(rest, encoding, indexes);
                try out.print(gpa, "{u}", .{read.character orelse 0xfffd});
                if (read.mark) |mark| try out.print(gpa, "{u}", .{mark});
                rest = rest[read.len..];
            }
        },
        else => {
            const table: Encoding.Upper = encoding.upper() orelse .{ .first = 0x80, .text = "" };
            for (bytes) |byte| try out.print(gpa, "{u}", .{characterOf(table, byte)});
        },
    }
    return out.toOwnedSlice(gpa);
}

/// What the bytes at the start of a text stand for.
const Sequence = struct {
    /// How many bytes it takes, at least one.
    len: usize,
    /// Its character, or null when it is none of the encoding.
    character: ?u21,
    /// The mark over the character, which two pairs of Big5 come with.
    mark: ?u21 = null,
};

/// The first sequence of `bytes`, which hold one byte or more (Encoding
/// §shift_jis-decoder, §euc-jp-decoder, §big5-decoder).
fn readSequence(bytes: []const u8, encoding: Encoding, indexes: Indexes) Sequence {
    const lead = bytes[0];
    if (lead < 0x80) return .{ .len = 1, .character = lead };
    if (encoding == .shift_jis) switch (lead) {
        0x80 => return .{ .len = 1, .character = lead },
        0xa1...0xdf => return .{ .len = 1, .character = halfwidth(lead) },
        else => {},
    };
    const is_lead = switch (encoding) {
        .shift_jis => lead != 0xa0 and lead <= 0xfc,
        .euc_jp => lead == 0x8e or lead == 0x8f or (lead >= 0xa1 and lead <= 0xfe),
        .big5 => lead >= 0x81 and lead <= 0xfe,
        else => unreachable,
    };
    if (!is_lead) return .{ .len = 1, .character = null };
    // A lead of 0x8f says that two bytes of index jis0212 follow.
    const is_long = encoding == .euc_jp and lead == 0x8f and bytes.len > 1 and bytes[1] >= 0xa1 and bytes[1] <= 0xfe;
    const last: usize = if (is_long) 2 else 1;
    if (last == bytes.len) return .{ .len = last, .character = null };
    const row: usize = bytes[last - 1];
    const trail: usize = bytes[last];

    var mark: ?u21 = null;
    const character: ?u21 = switch (encoding) {
        .shift_jis => found: {
            if (trail < 0x40 or trail == 0x7f or trail > 0xfc) break :found null;
            const first_row: usize = if (row < 0xa0) 0x81 else 0xc1;
            const first_trail: usize = if (trail < 0x7f) 0x40 else 0x41;
            const pointer = (row - first_row) * 188 + trail - first_trail;
            // The rows that a font's maker fills.
            if (pointer >= 8836 and pointer <= 10715) break :found @intCast(0xe000 + pointer - 8836);
            break :found Indexes.at(indexes.first, pointer);
        },
        .euc_jp => found: {
            if (row == 0x8e and trail >= 0xa1 and trail <= 0xdf) break :found halfwidth(bytes[last]);
            if (row < 0xa1 or trail < 0xa1 or trail > 0xfe) break :found null;
            break :found Indexes.at(if (is_long) indexes.second else indexes.first, (row - 0xa1) * 94 + trail - 0xa1);
        },
        .big5 => found: {
            if (trail < 0x40 or (trail > 0x7e and trail < 0xa1) or trail > 0xfe) break :found null;
            const pointer = (row - 0x81) * 157 + trail - @as(usize, if (trail < 0x7f) 0x40 else 0x62);
            switch (pointer) {
                1133, 1164 => mark = 0x304,
                1135, 1166 => mark = 0x30c,
                else => break :found Indexes.at(indexes.first, pointer),
            }
            break :found if (pointer < 1164) 0xca else 0xea;
        },
        else => unreachable,
    };
    // A byte of ASCII that completes no character stands for itself.
    return .{ .len = if (character == null and trail < 0x80) last else last + 1, .character = character, .mark = mark };
}

/// The halfwidth katakana that `byte` stands for.
fn halfwidth(byte: u8) u21 {
    return @as(u21, 0xff61 - 0xa1) + byte;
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
        const text = try decode(gpa, bytes, encoding, .{});
        defer gpa.free(text);
        try std.testing.expectEqualStrings(expected, text);
    }
}

test "a sheet in Shift_JIS, EUC-JP or Big5 decodes by its index (Encoding §legacy-multi-byte-japanese-encodings, §big5-decoder)" {
    const gpa = std.testing.allocator;
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try source.appendSlice(gpa, "// an index\nvar jis0208 = [");
    for (0..6768) |pointer| try source.print(gpa, "{s}", .{switch (pointer) {
        116 => "65374,",
        3884 => "24179,",
        4357 => "21644,",
        6767 => "26143,",
        else => "null,",
    }});
    try source.appendSlice(gpa, "null]\n");
    const index = try Indexes.parse(gpa, source.items);
    defer gpa.free(index);
    try std.testing.expectEqual(6769, index.len);
    const indexes: Indexes = .{ .first = index, .second = index };
    for ([_]struct { []const u8, Encoding, []const u8 }{
        .{ ".\x95\xbd\x98a{}", .shift_jis, ".\u{5e73}\u{548c}{}" },
        .{ "\xb1\xf0\x40\x80", .shift_jis, "\u{ff71}\u{e000}\u{80}" },
        // A trail of ASCII that completes no character stays, and any other
        // goes with its lead.
        .{ "\x81{\x81\xff\xa0\x95", .shift_jis, "\u{fffd}{\u{fffd}\u{fffd}\u{fffd}" },
        .{ "\xca\xbf\xcf\xc2\x8e\xb1", .euc_jp, "\u{5e73}\u{548c}\u{ff71}" },
        .{ "\x8f\xa2\xb7a\x8f\xa2{\x8fa\x8f\xa2", .euc_jp, "\u{ff5e}a\u{fffd}{\u{fffd}a\u{fffd}" },
        .{ "\xac\x50\x88\x62\x88\xa5\xff\xac}", .big5, "\u{661f}\u{ca}\u{304}\u{ea}\u{30c}\u{fffd}\u{fffd}}" },
    }) |case| {
        const bytes, const encoding, const expected = case;
        const text = try decode(gpa, bytes, encoding, indexes);
        defer gpa.free(text);
        try std.testing.expectEqualStrings(expected, text);
    }
}
