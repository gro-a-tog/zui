//! The text form of a keystroke, as a keymap writes it: `ctrl+shift+p`.
//!
//! Modelled on std/zig/number_literal.zig: `parse` returns a `Result` whose
//! failure says what is wrong, and the caller words the message. It runs at
//! compile time for `input.keymap` and equally at run time.

const std = @import("std");
const input = @import("../input.zig");

pub const Result = union(enum) {
    keystroke: input.Keystroke,
    failure: Error,
};

/// Each payload is the part of the text that is wrong.
pub const Error = union(enum) {
    /// No key has this name.
    unknown_key: []const u8,
    /// No modifier has this name.
    unknown_modifier: []const u8,
    /// The key is an upper-case letter. A key is its lower-case character,
    /// and shift is a modifier, so `ctrl+D` could never match.
    upper_case_key: []const u8,
};

/// Parses modifiers joined by `+` and then a key: `escape`, `ctrl+d`,
/// `ctrl+shift+tab`, `ctrl++`.
///
/// A modifier is the name of a field of `input.Mods` that is no lock. A key
/// is the name of an `input.Key`, or one character, which is the key that
/// types it.
pub fn parse(text: []const u8) Result {
    var mods: input.Mods = .{};
    var rest = text;
    // A `+` that starts or ends what is left is the key, as in `ctrl++`.
    while (std.mem.findScalarPos(u8, rest, 1, '+')) |plus| {
        if (plus + 1 == rest.len) break;
        const name = rest[0..plus];
        if (!setModifier(&mods, name)) return .{ .failure = .{ .unknown_modifier = name } };
        rest = rest[plus + 1 ..];
    }
    if (keyNamed(rest)) |key| return .{ .keystroke = .{ .key = key, .mods = mods } };
    const code_point = onlyCodePoint(rest) orelse return .{ .failure = .{ .unknown_key = rest } };
    if (code_point < 0x80 and std.ascii.isUpper(@intCast(code_point))) {
        return .{ .failure = .{ .upper_case_key = rest } };
    }
    return .{ .keystroke = .{ .key = .char(code_point), .mods = mods } };
}

fn setModifier(mods: *input.Mods, name: []const u8) bool {
    const info = @typeInfo(input.Mods).@"struct";
    inline for (info.field_names, info.field_types) |field_name, Field| {
        // The padding is no modifier, and a binding holds no lock.
        const is_modifier = comptime Field == bool and !std.mem.endsWith(u8, field_name, "_lock");
        if (is_modifier and std.mem.eql(u8, field_name, name)) {
            @field(mods, field_name) = true;
            return true;
        }
    }
    return false;
}

/// The key that `input.Key` names `name`, as a tag or as a constant such
/// as `space`.
fn keyNamed(name: []const u8) ?input.Key {
    if (std.meta.stringToEnum(input.Key, name)) |key| return key;
    inline for (@typeInfo(input.Key).@"enum".decl_names) |decl_name| {
        if (@TypeOf(@field(input.Key, decl_name)) == input.Key and std.mem.eql(u8, decl_name, name)) {
            return @field(input.Key, decl_name);
        }
    }
    return null;
}

/// The code point that `utf8` is the whole encoding of.
fn onlyCodePoint(utf8: []const u8) ?u21 {
    const view = std.unicode.Utf8View.init(utf8) catch return null;
    var code_points = view.iterator();
    const first = code_points.nextCodepoint() orelse return null;
    return if (code_points.nextCodepoint() == null) first else null;
}

fn expectKeystroke(expected: input.Keystroke, text: []const u8) !void {
    switch (parse(text)) {
        .keystroke => |keystroke| try std.testing.expectEqual(expected, keystroke),
        .failure => |failure| {
            std.debug.print("'{s}' failed to parse: {any}\n", .{ text, failure });
            return error.TestUnexpectedResult;
        },
    }
}

test "a key is a name or one character" {
    try expectKeystroke(.{ .key = .escape }, "escape");
    try expectKeystroke(.{ .key = .f12 }, "f12");
    try expectKeystroke(.{ .key = .page_down }, "page_down");
    try expectKeystroke(.{ .key = .space }, "space");
    try expectKeystroke(.{ .key = .space }, " ");
    try expectKeystroke(.{ .key = .char('d') }, "d");
    try expectKeystroke(.{ .key = .char('/') }, "/");
    try expectKeystroke(.{ .key = .char('é') }, "é");
    try expectKeystroke(.{ .key = .char('€') }, "€");
}

test "modifiers come before the key in any order" {
    try expectKeystroke(.{ .key = .char('d'), .mods = .{ .ctrl = true } }, "ctrl+d");
    try expectKeystroke(.{ .key = .tab, .mods = .{ .shift = true } }, "shift+tab");
    const all: input.Mods = .{ .ctrl = true, .shift = true, .alt = true, .super = true };
    try expectKeystroke(.{ .key = .f5, .mods = all }, "ctrl+shift+alt+super+f5");
    try expectKeystroke(.{ .key = .f5, .mods = all }, "super+alt+shift+ctrl+f5");
}

test "the plus key binds like any other" {
    try expectKeystroke(.{ .key = .char('+') }, "+");
    try expectKeystroke(.{ .key = .char('+'), .mods = .{ .ctrl = true } }, "ctrl++");
    try expectKeystroke(.{ .key = .char('+'), .mods = .{ .ctrl = true, .shift = true } }, "ctrl+shift++");
}

test "a failure holds the part that is wrong" {
    try std.testing.expectEqualStrings("retrun", parse("ctrl+retrun").failure.unknown_key);
    try std.testing.expectEqualStrings("ctl", parse("ctl+d").failure.unknown_modifier);
    try std.testing.expectEqualStrings("", parse("").failure.unknown_key);
    try std.testing.expectEqualStrings("ctrl+", parse("ctrl+").failure.unknown_key);
    try std.testing.expectEqualStrings("\xff", parse("\xff").failure.unknown_key);
    try std.testing.expectEqualStrings("D", parse("ctrl+D").failure.upper_case_key);
    // The padding of `input.Mods` and the functions of `input.Key` have
    // names too, and none of them is a modifier or a key.
    try std.testing.expectEqualStrings("_", parse("_+d").failure.unknown_modifier);
    try std.testing.expectEqualStrings("caps_lock", parse("caps_lock+d").failure.unknown_modifier);
    try std.testing.expectEqualStrings("char", parse("char").failure.unknown_key);
}
