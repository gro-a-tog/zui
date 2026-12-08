//! The keyboard's layout, as far as a keymap needs it: which key types each
//! character with no modifier, what its cap reads, and what the US layout
//! types at its place.
//!
//! A binding names a key by what it types with no modifier, so `ctrl+z`
//! works wherever the Z key is. A binding whose key this layout types
//! nowhere, such as `ctrl+[` on a German layout or `ctrl+c` on a Russian
//! one, is pressed at the place where the US layout types it, as gpui's
//! key equivalents and the browsers do. `standsFor` finds the binding's key
//! from such a press, and a `Shortcut` shows the key to press, so the text
//! beside a menu item follows the layout.
//!
//! A platform reports a layout with `Event.keyboard_layout`, and a window
//! keeps a copy of it. Its `format` methods take a `*std.Io.Writer`, as
//! std/SemanticVersion.zig's does.

const Layout = @This();

const std = @import("std");
const input = @import("../input.zig");

/// What the layout calls itself, such as `English (US)`.
name: []const u8 = "",
/// The keys that type a character with no modifier.
keycaps: []const Keycap = &.{},

pub const Keycap = struct {
    /// What the key types with no modifier, in lower case, as a press of
    /// it reports in `input.Key`.
    key: u21,
    /// What its cap reads: that character in upper case, where it has one.
    label: u21,
    /// What the US layout types at the key's place with no modifier, or 0
    /// where it has no key.
    reference: u21 = 0,
};

/// A layout no platform reported. Every binding is pressed by its own key.
pub const empty: Layout = .{};

pub fn eql(a: *const Layout, b: *const Layout) bool {
    if (!std.mem.eql(u8, a.name, b.name) or a.keycaps.len != b.keycaps.len) return false;
    for (a.keycaps, b.keycaps) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

fn find(layout: *const Layout, key: u21) ?Keycap {
    for (layout.keycaps) |keycap| if (keycap.key == key) return keycap;
    return null;
}

/// Whether a key of this layout types `key` with no modifier. A named key
/// is on every layout, and so is every key of one that reported none.
pub fn types(layout: *const Layout, key: input.Key) bool {
    const code_point = codePointOf(key) orelse return true;
    return layout.keycaps.len == 0 or layout.find(code_point) != null;
}

/// The key of a binding that a press of `pressed` stands for, where this
/// layout types that key nowhere: what the US layout types at the place of
/// the key pressed. Null where the press stands for itself.
pub fn standsFor(layout: *const Layout, pressed: input.Key) ?input.Key {
    const code_point = codePointOf(pressed) orelse return null;
    const keycap = layout.find(code_point) orelse return null;
    if (keycap.reference == 0 or keycap.reference == keycap.key) return null;
    const reference: input.Key = .char(keycap.reference);
    return if (layout.types(reference)) null else reference;
}

/// What the cap of the key to press for a binding of `key` reads: its own
/// where this layout types it, else that of the key at the place where the
/// US layout types it.
pub fn capOf(layout: *const Layout, key: input.Key) Cap {
    const code_point = codePointOf(key) orelse return .{ .named = key };
    if (layout.find(code_point)) |keycap| return .{ .char = keycap.label };
    if (layout.keycaps.len != 0) for (layout.keycaps) |keycap| {
        if (keycap.reference == code_point) return .{ .char = keycap.label };
    };
    return .{ .char = upperAscii(code_point) };
}

/// What a key's cap reads: a character, or the name of a key that types
/// none.
pub const Cap = union(enum) {
    char: u21,
    named: input.Key,

    pub fn format(cap: Cap, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (cap) {
            .char => |code_point| switch (code_point) {
                ' ' => try w.writeAll("Space"),
                else => {
                    var utf8: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(code_point, &utf8) catch return w.writeAll("?");
                    try w.writeAll(utf8[0..len]);
                },
            },
            .named => |key| try w.writeAll(nameOf(key)),
        }
    }
};

/// Writes `keystroke` as a menu shows it on this layout: `Ctrl+Shift+P`.
pub fn writeKeystroke(layout: *const Layout, w: *std.Io.Writer, keystroke: input.Keystroke) std.Io.Writer.Error!void {
    const mods = keystroke.mods;
    if (mods.ctrl) try w.writeAll("Ctrl+");
    if (mods.shift) try w.writeAll("Shift+");
    if (mods.alt) try w.writeAll("Alt+");
    if (mods.super) try w.writeAll("Super+");
    try layout.capOf(keystroke.key).format(w);
}

fn codePointOf(key: input.Key) ?u21 {
    const value = @backingInt(key);
    if (value > 0x10ffff or value == 0) return null;
    return @intCast(value);
}

fn upperAscii(code_point: u21) u21 {
    return if (code_point < 0x80) std.ascii.toUpper(@intCast(code_point)) else code_point;
}

/// The name a menu shows for a key that types no character.
fn nameOf(key: input.Key) []const u8 {
    return switch (key) {
        .enter => "Enter",
        .escape => "Esc",
        .tab => "Tab",
        .backspace => "Backspace",
        .delete => "Delete",
        .insert => "Insert",
        .left => "Left",
        .right => "Right",
        .up => "Up",
        .down => "Down",
        .home => "Home",
        .end => "End",
        .page_up => "Page Up",
        .page_down => "Page Down",
        inline .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => |f| comptime upper: {
            var name = @tagName(f)[0..].*;
            name[0] = 'F';
            const kept = name;
            break :upper &kept;
        },
        else => "?",
    };
}

const testing = std.testing;

/// A few keys of the US layout, as a platform reports them.
pub const us_sample: Layout = .{ .name = "English (US)", .keycaps = &.{
    .{ .key = 'k', .label = 'K', .reference = 'k' },
    .{ .key = 'c', .label = 'C', .reference = 'c' },
    .{ .key = 'z', .label = 'Z', .reference = 'z' },
    .{ .key = 'y', .label = 'Y', .reference = 'y' },
    .{ .key = '[', .label = '[', .reference = '[' },
    .{ .key = '/', .label = '/', .reference = '/' },
    .{ .key = '7', .label = '7', .reference = '7' },
} };

/// The same keys of the German layout, which swaps Y and Z and puts Ü and
/// `-` where the US layout has `[` and `/`.
pub const german_sample: Layout = .{ .name = "German", .keycaps = &.{
    .{ .key = 'k', .label = 'K', .reference = 'k' },
    .{ .key = 'c', .label = 'C', .reference = 'c' },
    .{ .key = 'z', .label = 'Z', .reference = 'y' },
    .{ .key = 'y', .label = 'Y', .reference = 'z' },
    .{ .key = 'ü', .label = 'Ü', .reference = '[' },
    .{ .key = '-', .label = '-', .reference = '/' },
    .{ .key = '7', .label = '7', .reference = '7' },
} };

/// The same keys of the Russian layout, which types Cyrillic letters.
pub const russian_sample: Layout = .{ .name = "Russian", .keycaps = &.{
    .{ .key = 'л', .label = 'Л', .reference = 'k' },
    .{ .key = 'с', .label = 'С', .reference = 'c' },
    .{ .key = 'я', .label = 'Я', .reference = 'z' },
    .{ .key = 'н', .label = 'Н', .reference = 'y' },
    .{ .key = 'х', .label = 'Х', .reference = '[' },
    .{ .key = '.', .label = '.', .reference = '/' },
    .{ .key = '7', .label = '7', .reference = '7' },
} };

fn expectText(expected: []const u8, layout: *const Layout, keystroke: input.Keystroke) !void {
    var buffer: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try layout.writeKeystroke(&w, keystroke);
    try testing.expectEqualStrings(expected, w.buffered());
}

test "a keystroke reads as its modifiers and the cap of its key" {
    try expectText("Ctrl+Shift+P", &empty, .{ .key = .char('p'), .mods = .{ .ctrl = true, .shift = true } });
    try expectText("Ctrl+Shift+Alt+Super+Page Down", &empty, .{ .key = .page_down, .mods = .{ .ctrl = true, .shift = true, .alt = true, .super = true } });
    try expectText("F12", &empty, .{ .key = .f12 });
    try expectText("Esc", &empty, .{ .key = .escape });
    try expectText("Space", &empty, .{ .key = .space });
    // The locks are no part of what a menu shows.
    try expectText("Ctrl+K", &empty, .{ .key = .char('k'), .mods = .{ .ctrl = true, .caps_lock = true } });
}

test "a key this layout lacks is pressed where the US layout has it" {
    const ctrl: input.Mods = .{ .ctrl = true };
    try expectText("Ctrl+[", &us_sample, .{ .key = .char('['), .mods = ctrl });
    try expectText("Ctrl+Ü", &german_sample, .{ .key = .char('['), .mods = ctrl });
    try expectText("Ctrl+-", &german_sample, .{ .key = .char('/'), .mods = ctrl });
    // A key both layouts type is pressed where this one has it.
    try expectText("Ctrl+Z", &german_sample, .{ .key = .char('z'), .mods = ctrl });
    try expectText("Ctrl+С", &russian_sample, .{ .key = .char('c'), .mods = ctrl });

    try testing.expectEqual(input.Key.char('['), german_sample.standsFor(.char('ü')));
    try testing.expectEqual(input.Key.char('c'), russian_sample.standsFor(.char('с')));
    // The German Z stands for itself, though the US layout has Y there.
    try testing.expectEqual(null, german_sample.standsFor(.char('z')));
    try testing.expectEqual(null, us_sample.standsFor(.char('[')));
    try testing.expectEqual(null, empty.standsFor(.char('[')));
}
