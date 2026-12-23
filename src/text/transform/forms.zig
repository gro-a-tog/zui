//! The forms that `full-size-kana` and `math-auto` show a character in.

const std = @import("std");

/// The full-size kana of a small one, as appendix G of css-text-3 lists them,
/// or `code_point` itself.
pub fn fullSizeKana(code_point: u21) u21 {
    return switch (code_point) {
        // Each small vowel, small tsu, ya, yu, yo and wa stands right before
        // its full-size kana.
        0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063, 0x3083, 0x3085, 0x3087, 0x308e => code_point + 1,
        0x30a1, 0x30a3, 0x30a5, 0x30a7, 0x30a9, 0x30c3, 0x30e3, 0x30e5, 0x30e7, 0x30ee => code_point + 1,
        'ゕ' => 'か',
        'ゖ' => 'け',
        'ヵ' => 'カ',
        'ヶ' => 'ケ',
        'ㇰ' => 'ク',
        'ㇱ' => 'シ',
        'ㇲ' => 'ス',
        'ㇳ' => 'ト',
        'ㇴ' => 'ヌ',
        'ㇵ' => 'ハ',
        'ㇶ' => 'ヒ',
        'ㇷ' => 'フ',
        'ㇸ' => 'ヘ',
        'ㇹ' => 'ホ',
        'ㇺ' => 'ム',
        'ㇻ' => 'ラ',
        'ㇼ' => 'リ',
        'ㇽ' => 'ル',
        'ㇾ' => 'レ',
        'ㇿ' => 'ロ',
        0x1b132 => 'こ',
        0x1b150 => 'ゐ',
        0x1b151 => 'ゑ',
        0x1b152 => 'を',
        0x1b155 => 'コ',
        0x1b164 => 'ヰ',
        0x1b165 => 'ヱ',
        0x1b166 => 'ヲ',
        0x1b167 => 'ン',
        // The half-width ones.
        0xff67...0xff6b => code_point + (0xff71 - 0xff67),
        0xff6c...0xff6e => code_point + (0xff94 - 0xff6c),
        0xff6f => 0xff82,
        else => code_point,
    };
}

/// The italic form of a letter in mathematics, as the table of italic
/// mappings of MathML Core gives it, or `code_point` itself.
pub fn mathItalic(code_point: u21) u21 {
    return switch (code_point) {
        'A'...'Z' => code_point - 'A' + 0x1d434,
        // The Planck constant stood in Unicode before the other letters.
        'h' => 0x210e,
        'a'...'g', 'i'...'z' => code_point - 'a' + 0x1d44e,
        'ı' => 0x1d6a4,
        'ȷ' => 0x1d6a5,
        'Α'...'Ρ', 'Σ'...'Ω' => code_point - 'Α' + 0x1d6e2,
        'ϴ' => 0x1d6f3,
        '∇' => 0x1d6fb,
        'α'...'ω' => code_point - 'α' + 0x1d6fc,
        '∂' => 0x1d715,
        'ϵ' => 0x1d716,
        'ϑ' => 0x1d717,
        'ϰ' => 0x1d718,
        'ϕ' => 0x1d719,
        'ϱ' => 0x1d71a,
        'ϖ' => 0x1d71b,
        else => code_point,
    };
}

const testing = std.testing;

test fullSizeKana {
    for ([_][2]u21{ .{ 'ぁ', 'あ' }, .{ 'ょ', 'よ' }, .{ 'ッ', 'ツ' }, .{ 'ヮ', 'ワ' }, .{ 'ｧ', 'ｱ' }, .{ 'ｮ', 'ﾖ' }, .{ 'ｯ', 'ﾂ' }, .{ 'つ', 'つ' }, .{ 'a', 'a' } }) |pair| {
        try testing.expectEqual(pair[1], fullSizeKana(pair[0]));
    }
}

test mathItalic {
    for ([_][2]u21{ .{ 'A', 0x1d434 }, .{ 'h', 0x210e }, .{ 'z', 0x1d467 }, .{ 'Σ', 0x1d6f4 }, .{ 'ς', 0x1d70d }, .{ 'ω', 0x1d714 }, .{ '1', '1' } }) |pair| {
        try testing.expectEqual(pair[1], mathItalic(pair[0]));
    }
}
