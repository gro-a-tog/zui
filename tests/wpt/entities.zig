//! The named character references of the HTML standard (§13.5) that the
//! CSS tests of web-platform-tests write, by name without the `&`, with the
//! character each stands for. A name the standard allows without its `;`,
//! as a page written before HTML5 may end one, is listed both ways.
//!
//! The standard's table holds 2231 names. This one holds those that a grep
//! of `css/` at the pinned commit found, whose command
//! `.audit/probes/wpt-css/README.md` gives, so that a name the tests start
//! to use shows as text where a browser shows its character, and a test
//! fails rather than read wrong. XHTML pages read the same names, which their doctype's DTD
//! declares and the XML reader does not read.
//!
//! Modelled on `Token.keywords` of std/zig/tokenizer.zig, a
//! `std.StaticStringMap` built in the compiler.

const std = @import("std");

pub const table = std.StaticStringMap(u21).initComptime(.{
    .{ "amp;", '&' },               .{ "amp", '&' },        .{ "AMP;", '&' },        .{ "AMP", '&' },
    .{ "apos;", '\'' },             .{ "copy;", 0xa9 },     .{ "copy", 0xa9 },       .{ "darr;", 0x2193 },
    .{ "deg;", 0xb0 },              .{ "deg", 0xb0 },       .{ "divide;", 0xf7 },    .{ "divide", 0xf7 },
    .{ "Eacute;", 0xc9 },           .{ "Eacute", 0xc9 },    .{ "emsp;", 0x2003 },    .{ "ensp;", 0x2002 },
    .{ "frac12;", 0xbd },           .{ "frac12", 0xbd },    .{ "gt;", '>' },         .{ "gt", '>' },
    .{ "GT;", '>' },                .{ "GT", '>' },         .{ "hellip;", 0x2026 },  .{ "laquo;", 0xab },
    .{ "laquo", 0xab },             .{ "larr;", 0x2190 },   .{ "ldquo;", 0x201c },   .{ "le;", 0x2264 },
    .{ "lrm;", 0x200e },            .{ "lt;", '<' },        .{ "lt", '<' },          .{ "LT;", '<' },
    .{ "LT", '<' },                 .{ "mdash;", 0x2014 },  .{ "nbsp;", 0xa0 },      .{ "nbsp", 0xa0 },
    .{ "ndash;", 0x2013 },          .{ "NewLine;", '\n' },  .{ "NoBreak;", 0x2060 }, .{ "plusmn;", 0xb1 },
    .{ "plusmn", 0xb1 },            .{ "pound;", 0xa3 },    .{ "pound", 0xa3 },      .{ "quot;", '"' },
    .{ "quot", '"' },               .{ "QUOT;", '"' },      .{ "QUOT", '"' },        .{ "raquo;", 0xbb },
    .{ "raquo", 0xbb },             .{ "rarr;", 0x2192 },   .{ "rdquo;", 0x201d },   .{ "rlm;", 0x200f },
    .{ "shy;", 0xad },              .{ "shy", 0xad },       .{ "szlig;", 0xdf },     .{ "szlig", 0xdf },
    .{ "Tab;", '\t' },              .{ "thinsp;", 0x2009 }, .{ "times;", 0xd7 },     .{ "times", 0xd7 },
    .{ "ZeroWidthSpace;", 0x200b }, .{ "zwj;", 0x200d },    .{ "zwnj;", 0x200c },
});

/// The reference that the longest name of the table at the start of
/// `bytes` makes, and how many bytes the name takes, or null when no name of
/// the table starts it.
pub fn longest(bytes: []const u8) ?struct { char: u21, len: usize } {
    const found = table.getLongestPrefix(bytes) orelse return null;
    return .{ .char = found.value, .len = found.key.len };
}

test "the longest name wins, and a name may lack its semicolon" {
    try std.testing.expectEqual(0xa0, longest("nbsp;x").?.char);
    try std.testing.expectEqual(5, longest("nbsp;x").?.len);
    try std.testing.expectEqual(4, longest("nbspx").?.len);
    try std.testing.expectEqual(null, longest("nosuch;"));
}
