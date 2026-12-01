//! A keyboard, over libxkbcommon. A platform hands it the keymap, the
//! modifiers and each key as the system reports them, and gets back the
//! keystroke and the text that the core's events carry.

const Keyboard = @This();

const std = @import("std");
const input = @import("zui").input;
const xkb = @import("ffi/xkbcommon.zig");

const log = std.log.scoped(.xkb);

context: xkb.Context,
/// Null until `setKeymap` or `setKeymapFromNames` succeeds. Every key is
/// `unidentified` and types nothing until then.
layout: ?Layout,
/// Null when the system has no compose table for the locale. A dead key
/// then types nothing.
compose: ?Compose,

pub const Options = struct {
    /// The locale whose compose table joins a dead key and a letter into one
    /// character, such as `en_US.UTF-8`. Null takes it from `LC_ALL`,
    /// `LC_CTYPE` or `LANG` in the environment, as libc does. `init` reads the
    /// string and keeps no pointer to it.
    locale: ?[:0]const u8 = null,
};

pub const InitError = error{OutOfMemory};

pub const SetKeymapError = error{
    /// xkbcommon could not compile the keymap. It logs the reason to stderr.
    InvalidKeymap,
    OutOfMemory,
};

/// What one press or release of a key means.
pub const Press = struct {
    /// The key without its modifiers, and the modifiers in effect when the
    /// event arrived. The key is a name for a key that `input.Key` names,
    /// else the lower-case code point of the key's symbol with no modifier
    /// held in the current layout, else `unidentified`.
    keystroke: input.Keystroke,
    /// What the press types, after composing. It is null for a release, for
    /// a press that types nothing or only a control character, in the
    /// middle of a compose sequence, and while ctrl, alt or super is held.
    text: ?input.Event.Text,
    /// Whether the keymap says that holding the key down repeats it.
    repeats: bool,
};

/// The key of a press that has neither a name in `input.Key` nor a code
/// point, such as a modifier, a dead key or a media key.
pub const unidentified: input.Key = .unidentified;

const Layout = struct {
    keymap: xkb.Keymap,
    state: xkb.State,
    shift: xkb.Mod,
    ctrl: xkb.Mod,
    alt: xkb.Mod,
    super: xkb.Mod,

    fn init(keymap_taken: xkb.Keymap) error{OutOfMemory}!Layout {
        var keymap = keymap_taken;
        errdefer keymap.deinit();
        return .{
            .keymap = keymap,
            .state = try .init(keymap),
            .shift = keymap.mod(.shift),
            .ctrl = keymap.mod(.ctrl),
            .alt = keymap.mod(.alt),
            .super = keymap.mod(.super),
        };
    }

    fn deinit(layout: *Layout) void {
        layout.state.deinit();
        layout.keymap.deinit();
        layout.* = undefined;
    }

    fn mods(layout: *const Layout) input.Mods {
        return .{
            .ctrl = layout.state.isModActive(layout.ctrl),
            .shift = layout.state.isModActive(layout.shift),
            .alt = layout.state.isModActive(layout.alt),
            .super = layout.state.isModActive(layout.super),
        };
    }

    fn key(layout: *const Layout, keycode: xkb.Keycode) input.Key {
        const base = layout.keymap.baseKeysym(keycode, layout.state.keyLayout(keycode));
        // A keypad key is the one key whose meaning without modifiers is the
        // wrong one: with Num Lock on, the key that types `1` would report
        // `end`. So the keypad follows the modifiers.
        const keysym = if (base.isKeypad()) layout.state.keysym(keycode) else base;
        if (named(keysym)) |name| return name;
        const code_point = keysym.toLower().codePoint() orelse return unidentified;
        return if (isControl(code_point)) unidentified else .char(code_point);
    }
};

const Compose = struct {
    table: xkb.ComposeTable,
    state: xkb.ComposeState,

    fn init(context: xkb.Context, locale: [:0]const u8) error{ NoComposeTable, OutOfMemory }!Compose {
        var table: xkb.ComposeTable = try .initFromLocale(context, locale);
        errdefer table.deinit();
        return .{ .table = table, .state = try .init(table) };
    }

    fn deinit(compose: *Compose) void {
        compose.state.deinit();
        compose.table.deinit();
        compose.* = undefined;
    }
};

/// A keyboard with no keymap. A system without a compose table for the
/// locale gives a keyboard that composes nothing, and no error.
pub fn init(options: Options) InitError!Keyboard {
    var context: xkb.Context = try .init();
    errdefer context.deinit();
    const locale = options.locale orelse xkb.localeFromEnvironment();
    const compose: ?Compose = Compose.init(context, locale) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoComposeTable => no_compose: {
            log.warn("no compose table for locale '{s}', dead keys will type nothing", .{locale});
            break :no_compose null;
        },
    };
    return .{ .context = context, .layout = null, .compose = compose };
}

pub fn deinit(keyboard: *Keyboard) void {
    if (keyboard.compose) |*compose| compose.deinit();
    if (keyboard.layout) |*layout| layout.deinit();
    keyboard.context.deinit();
    keyboard.* = undefined;
}

/// The keymap text a compositor sends with `wl_keyboard.keymap`.
///
/// The new keymap starts with no key down and no modifier in effect. On an
/// error the keyboard keeps the keymap it had.
pub fn setKeymap(keyboard: *Keyboard, keymap: [:0]const u8) SetKeymapError!void {
    return keyboard.setLayout(try .init(try .initFromString(keyboard.context, keymap)));
}

/// Compiles a keymap from names, for tests and for platforms that send none.
///
/// `layout` is a name such as `us` and `variant` one such as `intl`, or empty
/// for the layout's plain form. An empty `layout` takes both from
/// `XKB_DEFAULT_LAYOUT` and `XKB_DEFAULT_VARIANT` in the environment. On an
/// error the keyboard keeps the keymap it had.
pub fn setKeymapFromNames(keyboard: *Keyboard, layout: [:0]const u8, variant: [:0]const u8) SetKeymapError!void {
    return keyboard.setLayout(try .init(try .initFromNames(keyboard.context, layout, variant)));
}

fn setLayout(keyboard: *Keyboard, layout: Layout) void {
    if (keyboard.layout) |*old| old.deinit();
    keyboard.layout = layout;
}

/// Replaces the modifiers and the layout group with what the compositor
/// reports in `wl_keyboard.modifiers`.
pub fn updateModifiers(keyboard: *Keyboard, depressed: u32, latched: u32, locked: u32, group: u32) void {
    const layout = if (keyboard.layout) |*layout| layout else return;
    layout.state.updateMask(depressed, latched, locked, group);
}

/// Reports what a press or a release means, then counts the key as down or
/// up, so that a platform whose system reports no modifiers still gets
/// them. A second press of a key that is down is a repeat and types again.
///
/// `keycode` is the evdev code that `wl_keyboard.key` reports.
pub fn key(keyboard: *Keyboard, keycode: u32, pressed: bool) Press {
    const layout = if (keyboard.layout) |*layout| layout else return .{
        .keystroke = .{ .key = unidentified },
        .text = null,
        .repeats = false,
    };
    const code: xkb.Keycode = .fromEvdev(keycode);
    const mods = layout.mods();
    const press: Press = .{
        .keystroke = .{ .key = layout.key(code), .mods = mods },
        .text = if (pressed and !mods.ctrl and !mods.alt and !mods.super) keyboard.typed(layout, code) else null,
        .repeats = layout.keymap.keyRepeats(code),
    };
    // xkbcommon wants the symbols read before the key changes the state:
    // the press of a shift key is itself not shifted.
    layout.state.updateKey(code, if (pressed) .down else .up);
    return press;
}

fn typed(keyboard: *Keyboard, layout: *const Layout, keycode: xkb.Keycode) ?input.Event.Text {
    // One byte more than an event holds, for the zero that xkbcommon ends
    // its text with.
    var buffer: [text_capacity + 1]u8 = undefined;
    const utf8 = utf8: {
        const keysym = layout.state.keysym(keycode);
        if (keyboard.compose) |compose| if (keysym != .none) {
            compose.state.feed(keysym);
            switch (compose.state.status()) {
                .nothing => {},
                .composing => return null,
                .composed => {
                    const composed = compose.state.utf8(&buffer);
                    compose.state.reset();
                    break :utf8 composed;
                },
                .cancelled => {
                    compose.state.reset();
                    return null;
                },
            }
        };
        break :utf8 layout.state.keyUtf8(keycode, &buffer);
    };
    const whole = wholeCodePoints(utf8);
    if (whole.len == 0 or isControl(whole[0])) return null;
    return .init(whole);
}

const text_capacity = @typeInfo(@FieldType(input.Event.Text, "bytes")).array.len;

/// The longest prefix of `utf8` that ends on a code point boundary. Text
/// that xkbcommon cut to fit the buffer may end inside a code point.
fn wholeCodePoints(utf8: []const u8) []const u8 {
    var len: usize = 0;
    while (len < utf8.len) {
        const sequence_len = std.unicode.utf8ByteSequenceLength(utf8[len]) catch break;
        if (len + sequence_len > utf8.len) break;
        len += sequence_len;
    }
    return utf8[0..len];
}

/// Whether a code point is in the C0 or C1 control range. Enter, escape,
/// tab and backspace produce such characters, and they are keys and not
/// text.
fn isControl(code_point: u21) bool {
    return code_point < 0x20 or (code_point >= 0x7f and code_point < 0xa0);
}

fn named(keysym: xkb.Keysym) ?input.Key {
    return switch (keysym) {
        .@"return", .kp_enter => .enter,
        .escape => .escape,
        .tab, .kp_tab => .tab,
        .backspace => .backspace,
        .delete, .kp_delete => .delete,
        .insert, .kp_insert => .insert,
        .left, .kp_left => .left,
        .right, .kp_right => .right,
        .up, .kp_up => .up,
        .down, .kp_down => .down,
        .home, .kp_home => .home,
        .end, .kp_end => .end,
        .page_up, .kp_page_up => .page_up,
        .page_down, .kp_page_down => .page_down,
        .f1 => .f1,
        .f2 => .f2,
        .f3 => .f3,
        .f4 => .f4,
        .f5 => .f5,
        .f6 => .f6,
        .f7 => .f7,
        .f8 => .f8,
        .f9 => .f9,
        .f10 => .f10,
        .f11 => .f11,
        .f12 => .f12,
        else => null,
    };
}

/// The evdev codes of the keys the tests press, from
/// `linux/input-event-codes.h`.
const evdev = struct {
    const escape = 1;
    const q = 16;
    const e = 18;
    const y = 21;
    const enter = 28;
    const left_ctrl = 29;
    const a = 30;
    const apostrophe = 40;
    const left_shift = 42;
    const c = 46;
    const digit_1 = 2;
    const left_alt = 56;
    const space = 57;
    const caps_lock = 58;
    const f5 = 63;
    const num_lock = 69;
    const kp_1 = 79;
    const right_alt = 100;
    const up = 103;
    const left = 105;
    const right = 106;
    const down = 108;
    const left_super = 125;
};

/// A keyboard with the layout and the compose table of `en_US.UTF-8`, which
/// does not depend on the locale of whoever runs the tests.
fn initTest(layout: [:0]const u8, variant: [:0]const u8) !Keyboard {
    var keyboard: Keyboard = try .init(.{ .locale = "en_US.UTF-8" });
    errdefer keyboard.deinit();
    try keyboard.setKeymapFromNames(layout, variant);
    return keyboard;
}

fn expectPress(expected_key: input.Key, expected_mods: input.Mods, expected_text: ?[]const u8, press: Press) !void {
    try std.testing.expectEqual(expected_key, press.keystroke.key);
    try std.testing.expectEqual(expected_mods, press.keystroke.mods);
    if (expected_text) |expected| {
        const text = press.text orelse return error.TestExpectedText;
        try std.testing.expectEqualStrings(expected, text.slice());
    } else if (press.text) |text| {
        std.debug.print("expected no text, found '{s}'\n", .{text.slice()});
        return error.TestUnexpectedText;
    }
}

/// Presses and releases a key and returns what the press meant.
fn tap(keyboard: *Keyboard, keycode: u32) Press {
    const press = keyboard.key(keycode, true);
    _ = keyboard.key(keycode, false);
    return press;
}

test "a letter is its lower-case code point and types itself" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    try expectPress(.char('a'), .{}, "a", keyboard.key(evdev.a, true));
    try expectPress(.char('a'), .{}, null, keyboard.key(evdev.a, false));
    try expectPress(.space, .{}, " ", tap(&keyboard, evdev.space));
}

test "shift changes the text and not the key" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    try expectPress(unidentified, .{}, null, keyboard.key(evdev.left_shift, true));
    try expectPress(.char('a'), .{ .shift = true }, "A", tap(&keyboard, evdev.a));
    try expectPress(unidentified, .{ .shift = true }, null, keyboard.key(evdev.left_shift, false));
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.a));
}

test "a shifted symbol keeps the key of the unshifted one" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    _ = keyboard.key(evdev.left_shift, true);
    try expectPress(.char('1'), .{ .shift = true }, "!", tap(&keyboard, evdev.digit_1));
}

test "caps lock changes the text and holds no modifier" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    _ = tap(&keyboard, evdev.caps_lock);
    try expectPress(.char('a'), .{}, "A", tap(&keyboard, evdev.a));
}

test "a key with a name has that name and types nothing" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    try expectPress(.enter, .{}, null, tap(&keyboard, evdev.enter));
    try expectPress(.escape, .{}, null, tap(&keyboard, evdev.escape));
    try expectPress(.up, .{}, null, tap(&keyboard, evdev.up));
    try expectPress(.down, .{}, null, tap(&keyboard, evdev.down));
    try expectPress(.left, .{}, null, tap(&keyboard, evdev.left));
    try expectPress(.right, .{}, null, tap(&keyboard, evdev.right));
    try expectPress(.f5, .{}, null, tap(&keyboard, evdev.f5));
}

test "ctrl, alt and super give the keystroke and no text" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    _ = keyboard.key(evdev.left_ctrl, true);
    try expectPress(.char('c'), .{ .ctrl = true }, null, tap(&keyboard, evdev.c));
    _ = keyboard.key(evdev.left_ctrl, false);

    _ = keyboard.key(evdev.left_alt, true);
    try expectPress(.char('c'), .{ .alt = true }, null, tap(&keyboard, evdev.c));
    _ = keyboard.key(evdev.left_alt, false);

    _ = keyboard.key(evdev.left_super, true);
    try expectPress(.char('c'), .{ .super = true }, null, tap(&keyboard, evdev.c));
    _ = keyboard.key(evdev.left_super, false);

    try expectPress(.char('c'), .{}, "c", tap(&keyboard, evdev.c));
}

test "the layout decides which character a key is" {
    var us = try initTest("us", "");
    defer us.deinit();
    try expectPress(.char('y'), .{}, "y", tap(&us, evdev.y));

    var de = try initTest("de", "");
    defer de.deinit();
    try expectPress(.char('z'), .{}, "z", tap(&de, evdev.y));
}

test "AltGr reaches the third level and is not alt" {
    var keyboard = try initTest("de", "");
    defer keyboard.deinit();

    _ = keyboard.key(evdev.right_alt, true);
    try expectPress(.char('q'), .{}, "@", tap(&keyboard, evdev.q));
}

test "a dead key and a letter compose into one character" {
    var keyboard = try initTest("us", "intl");
    defer keyboard.deinit();

    try expectPress(unidentified, .{}, null, tap(&keyboard, evdev.apostrophe));
    try expectPress(.char('e'), .{}, "é", tap(&keyboard, evdev.e));
    try expectPress(.char('e'), .{}, "e", tap(&keyboard, evdev.e));

    // A modifier pressed in the middle does not break the sequence.
    _ = tap(&keyboard, evdev.apostrophe);
    _ = keyboard.key(evdev.left_shift, true);
    try expectPress(.char('e'), .{ .shift = true }, "É", tap(&keyboard, evdev.e));
    _ = keyboard.key(evdev.left_shift, false);

    _ = tap(&keyboard, evdev.apostrophe);
    try expectPress(.space, .{}, "'", tap(&keyboard, evdev.space));
}

test "a modifier key does not repeat and a letter does" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    try std.testing.expect(!keyboard.key(evdev.left_shift, true).repeats);
    _ = keyboard.key(evdev.left_shift, false);
    try std.testing.expect(!keyboard.key(evdev.left_ctrl, true).repeats);
    _ = keyboard.key(evdev.left_ctrl, false);
    try std.testing.expect(keyboard.key(evdev.a, true).repeats);
    // A repeat is a second press with no release between, and it types again.
    try expectPress(.char('a'), .{}, "a", keyboard.key(evdev.a, true));
}

test "the compositor's modifiers replace the ones the keys gave" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    // xkbcommon numbers the eight real modifiers of X in a fixed order:
    // shift is bit 0 and control is bit 2.
    keyboard.updateModifiers(1, 0, 0, 0);
    try expectPress(.char('a'), .{ .shift = true }, "A", tap(&keyboard, evdev.a));
    keyboard.updateModifiers(4, 0, 0, 0);
    try expectPress(.char('a'), .{ .ctrl = true }, null, tap(&keyboard, evdev.a));
    keyboard.updateModifiers(0, 0, 0, 0);
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.a));
}

test "keys and the compositor's modifiers arrive in turn" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    // A compositor follows the key event of a modifier with the modifiers
    // that result, so both update the state. Caps lock is bit 1.
    _ = keyboard.key(evdev.left_shift, true);
    keyboard.updateModifiers(1, 0, 0, 0);
    try expectPress(.char('a'), .{ .shift = true }, "A", tap(&keyboard, evdev.a));
    _ = keyboard.key(evdev.left_shift, false);
    keyboard.updateModifiers(0, 0, 0, 0);
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.a));

    _ = keyboard.key(evdev.caps_lock, true);
    keyboard.updateModifiers(2, 0, 2, 0);
    _ = keyboard.key(evdev.caps_lock, false);
    keyboard.updateModifiers(0, 0, 2, 0);
    try expectPress(.char('a'), .{}, "A", tap(&keyboard, evdev.a));

    _ = keyboard.key(evdev.caps_lock, true);
    keyboard.updateModifiers(2, 0, 2, 0);
    _ = keyboard.key(evdev.caps_lock, false);
    keyboard.updateModifiers(0, 0, 0, 0);
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.a));
}

test "the compositor's group picks the layout" {
    var keyboard = try initTest("us,de", ",");
    defer keyboard.deinit();

    try expectPress(.char('y'), .{}, "y", tap(&keyboard, evdev.y));
    keyboard.updateModifiers(0, 0, 0, 1);
    try expectPress(.char('z'), .{}, "z", tap(&keyboard, evdev.y));
}

test "the keypad follows Num Lock" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    try expectPress(.end, .{}, null, tap(&keyboard, evdev.kp_1));
    _ = tap(&keyboard, evdev.num_lock);
    try expectPress(.char('1'), .{}, "1", tap(&keyboard, evdev.kp_1));
}

test "keymap text as a compositor sends it" {
    var keyboard: Keyboard = try .init(.{ .locale = "en_US.UTF-8" });
    defer keyboard.deinit();

    try expectPress(unidentified, .{}, null, keyboard.key(evdev.a, true));

    try keyboard.setKeymap(
        \\xkb_keymap {
        \\    xkb_keycodes { include "evdev+aliases(azerty)" };
        \\    xkb_types { include "complete" };
        \\    xkb_compat { include "complete" };
        \\    xkb_symbols { include "pc+fr+inet(evdev)" };
        \\};
    );
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.q));

    // A keymap that does not compile leaves the last one in place.
    try std.testing.expectError(error.InvalidKeymap, keyboard.setKeymap("xkb_keymap {"));
    try std.testing.expectError(error.InvalidKeymap, keyboard.setKeymapFromNames("no-such-layout", ""));
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.q));
}

test "the compose table's locale comes from the environment" {
    // `build/xkb.zig` runs the tests with an empty `LC_ALL`, a `LC_CTYPE`
    // that has a compose table and a `LANG` that has none.
    var keyboard: Keyboard = try .init(.{});
    defer keyboard.deinit();
    try keyboard.setKeymapFromNames("us", "intl");

    _ = tap(&keyboard, evdev.apostrophe);
    try expectPress(.char('e'), .{}, "é", tap(&keyboard, evdev.e));
}

test "a locale with no compose table still types" {
    // `init` warns that it found no table, which is what this test asks for.
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;

    var keyboard: Keyboard = try .init(.{ .locale = "xx_XX.no-such-charset" });
    defer keyboard.deinit();
    try keyboard.setKeymapFromNames("us", "intl");

    try expectPress(unidentified, .{}, null, tap(&keyboard, evdev.apostrophe));
    try expectPress(.char('e'), .{}, "e", tap(&keyboard, evdev.e));
}

test wholeCodePoints {
    try std.testing.expectEqualStrings("né", wholeCodePoints("né"));
    try std.testing.expectEqualStrings("n", wholeCodePoints("n\xc3"));
    try std.testing.expectEqualStrings("", wholeCodePoints(""));
}
