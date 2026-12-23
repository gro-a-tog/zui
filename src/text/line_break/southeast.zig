//! Where a line may break in the scripts of Southeast Asia, such as Thai,
//! Lao, Khmer and Burmese, which put no space between words. Only a
//! dictionary tells their words apart, and css-text-4 §6.1.1.3 asks a user
//! agent that has none to assume a soft wrap opportunity between each pair of
//! letters.

const std = @import("std");
const Allocator = std.mem.Allocator;
const grapheme = @import("../../edit/grapheme.zig");
const utf8 = @import("../../edit/utf8.zig");
const line_break = @import("../line_break.zig");
const Break = line_break.Break;

/// Whether `code_point` has the line breaking class SA of UAX #14, which its
/// rule LB1 resolves to AL or CM.
pub fn contains(code_point: u21) bool {
    return switch (code_point) {
        // Thai.
        0xE01...0xE3A, 0xE40...0xE4E => true,
        // Lao.
        0xE81...0xECE, 0xEDC...0xEDF => true,
        // Myanmar.
        0x1000...0x103F, 0x1050...0x108F, 0x109A...0x109F => true,
        0xA9E0...0xA9EF, 0xA9FA...0xA9FE, 0xAA60...0xAA7F => true,
        // Khmer.
        0x1780...0x17D3, 0x17D7, 0x17DC, 0x17DD => true,
        // Tai Le, New Tai Lue, Tai Tham and Tai Viet.
        0x1950...0x1974, 0x1980...0x19C9, 0x19DE, 0x19DF => true,
        0x1A20...0x1A7C, 0x1AA0...0x1AAD, 0xAA80...0xAADF => true,
        // Ahom.
        0x11700...0x1172B, 0x1173A, 0x1173B, 0x1173F...0x11746 => true,
        else => false,
    };
}

/// Whether the place between `before` and `after` is one that `add` may have
/// made.
pub fn isBetween(before: u21, after: u21) bool {
    return contains(before) and contains(after);
}

/// Adds to the places in `out`, from index `first` on, one between each two
/// letters of `text` that stand side by side in these scripts. Unicode's
/// rules allow none there, so `out` keeps its rising order.
pub noinline fn add(gpa: Allocator, text: []const u8, out: *std.ArrayList(Break), first: usize) Allocator.Error!void {
    var made: std.ArrayList(Break) = .empty;
    defer made.deinit(gpa);
    var next = first;
    var at: usize = 0;
    var is_open = false;
    while (at < text.len) {
        const end = grapheme.nextBoundary(text, at);
        const letter = utf8.decodeFirst(text[at..]).value;
        const is_letter = contains(letter);
        if (is_open and is_letter and !joinsBefore(letter)) {
            while (next < out.items.len and out.items[next].offset < at) : (next += 1) try made.append(gpa, out.items[next]);
            try made.append(gpa, .{ .offset = @intCast(at), .mandatory = false });
        }
        is_open = is_letter and !joinsAfter(letter) and !joinsAfter(utf8.decodeLast(text[at..end]).value);
        at = end;
    }
    try out.replaceRange(gpa, first, next - first, made.items);
}

/// Whether `code_point` ends no line inside a word: a vowel written before
/// the consonant it follows in speech, a sign that sets the next consonant
/// below, or a joiner.
fn joinsAfter(code_point: u21) bool {
    return switch (code_point) {
        0xE40...0xE44, 0xEC0...0xEC4, 0x19B5...0x19B7, 0x19BA => true,
        0xAAB5, 0xAAB6, 0xAAB9, 0xAABB, 0xAABC => true,
        0x1039, 0x17D2, 0x1A60, 0x200D => true,
        else => false,
    };
}

/// Whether `code_point` starts no line inside a word: a mark, or a vowel or a
/// sign that belongs to the consonant before it.
fn joinsBefore(code_point: u21) bool {
    return switch (code_point) {
        0xE2F, 0xE30, 0xE32, 0xE33, 0xE45, 0xE46, 0xEAF, 0xEB0, 0xEB2, 0xEB3, 0xEC6 => true,
        0x17D7, 0x1970...0x1974, 0x19B0...0x19B4, 0x19B8, 0x19B9, 0x19BB...0x19C9 => true,
        0xAA70, 0xAAB1, 0xAABA, 0xAABD, 0xAAC0, 0xAAC2, 0xAADD => true,
        else => line_break.lookup(code_point).class == .cm,
    };
}
