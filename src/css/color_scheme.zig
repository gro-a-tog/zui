//! `color-scheme` of CSS Color Adjustment Level 1 (§color-scheme-prop):
//! which color schemes an element can be shown in, and the one it is shown
//! in, its used color scheme, which `light-dark()` and the system colors
//! beneath it read.
//!
//! The property's value is `normal | [ light | dark | <custom-ident> ]+ &&
//! only?`. The used scheme is the one the user prefers where the element
//! offers it, or else the first of light and dark that it offers. `normal`,
//! and a list that offers neither, is the user agent's own scheme, which is
//! light, as WebKit shows a page that says nothing of its schemes. `only`
//! asks a user agent not to force another scheme on the element, which zui
//! never does, so it changes nothing.
//!
//! Modelled on how std/zig/tokenizer.zig's `Token.getKeyword` reads a
//! keyword, a word compared against the few a grammar names.

const std = @import("std");
const color = @import("color.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;

/// Whether `tokens` are a value `color-scheme` takes, past the CSS-wide
/// keywords, which the cascade reads first.
pub fn isValid(tokens: []const Token, source: []const u8) bool {
    var idents: usize = 0;
    var has_normal = false;
    var has_only = false;
    for (tokens) |token| switch (token.tag) {
        .whitespace => {},
        .ident => {
            const raw = token.loc.slice(source);
            idents += 1;
            if (tokenizer.eqlKeyword(raw, "normal")) {
                has_normal = true;
            } else if (tokenizer.eqlKeyword(raw, "only")) {
                if (has_only) return false;
                has_only = true;
            }
        },
        else => return false,
    };
    if (has_normal) return idents == 1;
    return idents > @intFromBool(has_only);
}

/// The used color scheme of an element whose `color-scheme` is `tokens`,
/// for a user that prefers `preferred`.
pub fn used(tokens: []const Token, source: []const u8, preferred: color.Scheme) color.Scheme {
    var first: ?color.Scheme = null;
    for (tokens) |token| {
        if (token.tag != .ident) continue;
        const raw = token.loc.slice(source);
        const offered: color.Scheme = if (tokenizer.eqlKeyword(raw, "light")) .light else if (tokenizer.eqlKeyword(raw, "dark")) .dark else continue;
        if (offered == preferred) return offered;
        if (first == null) first = offered;
    }
    return first orelse .light;
}

fn tokensOf(source: [:0]const u8, buffer: []Token) []const Token {
    var t: tokenizer.Tokenizer = .init(source);
    var len: usize = 0;
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
        len += 1;
    }
    return buffer[0..len];
}

test used {
    var buffer: [16]Token = undefined;
    const cases = [_]struct { [:0]const u8, color.Scheme, color.Scheme }{
        .{ "normal", .dark, .light },
        .{ "light", .dark, .light },
        .{ "dark", .light, .dark },
        .{ "light dark", .dark, .dark },
        .{ "light dark", .light, .light },
        .{ "dark light", .light, .light },
        .{ "only dark", .light, .dark },
        .{ "brand dark", .light, .dark },
        .{ "brand", .dark, .light },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case[2], used(tokensOf(case[0], &buffer), case[0], case[1]));
    }
}

test isValid {
    var buffer: [16]Token = undefined;
    for ([_][:0]const u8{ "normal", "light", "light dark", "only light", "dark only", "brand" }) |source| {
        try std.testing.expect(isValid(tokensOf(source, &buffer), source));
    }
    for ([_][:0]const u8{ "normal light", "only", "only only light", "5px", "light, dark", "" }) |source| {
        try std.testing.expect(!isValid(tokensOf(source, &buffer), source));
    }
}
