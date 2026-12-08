//! A keyboard, over libxkbcommon through zig-xkbcommon's bindings. A
//! platform hands it the keymap, the modifiers and each key as the system
//! reports them, and gets back the keystroke and the text that the core's
//! events carry.

const Keyboard = @This();

const std = @import("std");
const input = @import("zui").input;
const xkb = @import("xkbcommon");

const log = std.log.scoped(.xkb);

context: *xkb.Context,
/// Null until `setKeymap` or `setKeymapFromNames` succeeds. Every key is
/// `unidentified` and types nothing until then.
layout: ?Layout,
/// Null when the system has no compose table for the locale. A dead key
/// then types nothing.
compose: ?Compose,
/// The group of the keymap that the keys type in now.
group: xkb.LayoutIndex = 0,
/// Whether the keycaps and the name are of another keymap or group than
/// now, which `keyboardLayout` finds again when it is next asked, so that
/// a keymap that arrives before any window has the keyboard costs nothing
/// at start-up.
is_layout_stale: bool = true,
/// The keys of the group that type a character with no modifier, which
/// `keyboardLayout` reports, and its name.
keycaps: [max_keycaps]input.Layout.Keycap = undefined,
keycaps_len: usize = 0,
layout_name: [max_layout_name]u8 = undefined,
layout_name_len: usize = 0,
/// The US layout, compiled the first time a keymap has no group of its
/// own for it, which says what the US layout types at each key's place.
us: ?*xkb.Keymap = null,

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

/// The most keys a layout reports, more than any keyboard has that type a
/// character.
pub const max_keycaps = 128;
/// The longest name of a layout that it reports, in bytes.
pub const max_layout_name = 64;

/// A modifier counts as active whether it is held, latched or locked.
const mods_effective: xkb.State.Component = @fromBackingInt(xkb.State.Component.mods_effective);
/// So does a group.
const layout_effective: xkb.State.Component = @fromBackingInt(xkb.State.Component.layout_effective);

/// Each field holds one reference to its xkbcommon object.
const Layout = struct {
    keymap: *xkb.Keymap,
    state: *xkb.State,
    /// `xkb.mod_invalid` for a modifier the keymap does not have, which is
    /// never active.
    shift: xkb.ModIndex,
    ctrl: xkb.ModIndex,
    alt: xkb.ModIndex,
    super: xkb.ModIndex,
    caps_lock: xkb.ModIndex,
    num_lock: xkb.ModIndex,

    /// Takes the caller's reference to `keymap`, and drops it on an error.
    fn init(keymap: *xkb.Keymap) error{OutOfMemory}!Layout {
        errdefer keymap.unref();
        return .{
            .keymap = keymap,
            .state = xkb.State.new(keymap) orelse return error.OutOfMemory,
            .shift = keymap.modGetIndex(xkb.names.mod.shift),
            .ctrl = keymap.modGetIndex(xkb.names.mod.ctrl),
            .alt = keymap.modGetIndex(xkb.names.mod.alt),
            .super = keymap.modGetIndex(xkb.names.mod.logo),
            .caps_lock = keymap.modGetIndex(xkb.names.mod.caps),
            .num_lock = keymap.modGetIndex(xkb.names.mod.num),
        };
    }

    fn deinit(layout: *Layout) void {
        layout.state.unref();
        layout.keymap.unref();
        layout.* = undefined;
    }

    fn mods(layout: *const Layout) input.Mods {
        return .{
            .ctrl = layout.state.modIndexIsActive(layout.ctrl, mods_effective) > 0,
            .shift = layout.state.modIndexIsActive(layout.shift, mods_effective) > 0,
            .alt = layout.state.modIndexIsActive(layout.alt, mods_effective) > 0,
            .super = layout.state.modIndexIsActive(layout.super, mods_effective) > 0,
            .caps_lock = layout.state.modIndexIsActive(layout.caps_lock, mods_effective) > 0,
            .num_lock = layout.state.modIndexIsActive(layout.num_lock, mods_effective) > 0,
        };
    }

    fn group(layout: *const Layout) xkb.LayoutIndex {
        return layout.state.serializeLayout(layout_effective);
    }

    fn key(layout: *const Layout, keycode: xkb.Keycode) input.Key {
        // The symbol with no modifier held. A key with no symbol there, or
        // with more than one, has none.
        const keysyms = layout.keymap.keyGetSymsByLevel(keycode, layout.state.keyGetLayout(keycode), 0);
        const base: xkb.Keysym = if (keysyms.len == 1) keysyms[0] else .NoSymbol;
        // A keypad key is the one key whose meaning without modifiers is the
        // wrong one: with Num Lock on, the key that types `1` would report
        // `end`. So the keypad follows the modifiers.
        const keysym = if (isKeypad(base)) layout.state.keyGetOneSym(keycode) else base;
        if (named(keysym)) |name| return name;
        const code_point = codePoint(keysym.toLower()) orelse return unidentified;
        return if (isControl(code_point)) unidentified else .char(code_point);
    }
};

/// Each field holds one reference to its xkbcommon object.
const Compose = struct {
    table: *xkb.compose.Table,
    state: *xkb.compose.State,

    fn init(context: *xkb.Context, locale: [:0]const u8) error{ NoComposeTable, OutOfMemory }!Compose {
        const table = xkb.compose.Table.newFromLocale(context, locale, .no_flags) orelse return error.NoComposeTable;
        errdefer table.unref();
        return .{
            .table = table,
            .state = xkb.compose.State.new(table, .no_flags) orelse return error.OutOfMemory,
        };
    }

    fn deinit(compose: *Compose) void {
        compose.state.unref();
        compose.table.unref();
        compose.* = undefined;
    }
};

/// A keyboard with no keymap. A system without a compose table for the
/// locale gives a keyboard that composes nothing, and no error.
pub fn init(options: Options) InitError!Keyboard {
    const context = xkb.Context.new(.no_flags) orelse return error.OutOfMemory;
    errdefer context.unref();
    const locale = options.locale orelse localeFromEnvironment();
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
    if (keyboard.us) |us| us.unref();
    keyboard.context.unref();
    keyboard.* = undefined;
}

/// The keymap text a compositor sends with `wl_keyboard.keymap`, in the
/// format it calls `xkb_v1`.
///
/// The new keymap starts with no key down and no modifier in effect. On an
/// error the keyboard keeps the keymap it had.
pub fn setKeymap(keyboard: *Keyboard, keymap: [:0]const u8) SetKeymapError!void {
    const compiled = xkb.Keymap.newFromString(keyboard.context, keymap, .text_v1, .no_flags) orelse
        return error.InvalidKeymap;
    return keyboard.setLayout(try .init(compiled));
}

/// Compiles a keymap from names, for tests and for platforms that send none.
///
/// `layout` is a name such as `us` and `variant` one such as `intl`, or empty
/// for the layout's plain form. An empty `layout` takes both from
/// `XKB_DEFAULT_LAYOUT` and `XKB_DEFAULT_VARIANT` in the environment, and the
/// rules, the model and the options always come from their `XKB_DEFAULT_`
/// variables or xkbcommon's defaults. On an error the keyboard keeps the
/// keymap it had.
pub fn setKeymapFromNames(keyboard: *Keyboard, layout: [:0]const u8, variant: [:0]const u8) SetKeymapError!void {
    const names: xkb.RuleNames = .{ .rules = null, .model = null, .layout = layout, .variant = variant, .options = null };
    const compiled = xkb.Keymap.newFromNames(keyboard.context, &names, .no_flags) orelse
        return error.InvalidKeymap;
    return keyboard.setLayout(try .init(compiled));
}

fn setLayout(keyboard: *Keyboard, layout: Layout) void {
    if (keyboard.layout) |*old| old.deinit();
    keyboard.layout = layout;
    keyboard.group = layout.group();
    keyboard.is_layout_stale = true;
}

/// Replaces the modifiers and the layout group with what the compositor
/// reports in `wl_keyboard.modifiers`. A change of the group changes what
/// `keyboardLayout` reports, and `group` says which it is.
pub fn updateModifiers(keyboard: *Keyboard, depressed: u32, latched: u32, locked: u32, group: u32) void {
    const layout = if (keyboard.layout) |*layout| layout else return;
    _ = layout.state.updateMask(depressed, latched, locked, 0, 0, group);
    const now = layout.group();
    if (now == keyboard.group) return;
    keyboard.group = now;
    keyboard.is_layout_stale = true;
}

/// The keyboard's layout as the core's `keyboard_layout` event reports it:
/// the name of the group the keys type in now, and the keys of it that
/// type a character with no modifier, each with what the US layout types
/// at its place. It points into the keyboard, and holds until the keymap
/// or the group changes. Empty while the keyboard has no keymap.
pub fn keyboardLayout(keyboard: *Keyboard) input.Layout {
    if (keyboard.is_layout_stale) keyboard.noteKeycaps();
    return .{
        .name = keyboard.layout_name[0..keyboard.layout_name_len],
        .keycaps = keyboard.keycaps[0..keyboard.keycaps_len],
    };
}

/// Fills the keycaps and the name from the group the keys type in now.
fn noteKeycaps(keyboard: *Keyboard) void {
    const layout = if (keyboard.layout) |*layout| layout else return;
    keyboard.is_layout_stale = false;
    const group = keyboard.group;
    const name = if (layout.keymap.layoutGetName(group)) |name| std.mem.span(name) else "";
    keyboard.layout_name_len = @min(name.len, max_layout_name);
    @memcpy(keyboard.layout_name[0..keyboard.layout_name_len], name[0..keyboard.layout_name_len]);
    const us = keyboard.usPlaces(layout);
    keyboard.keycaps_len = 0;
    var code = layout.keymap.minKeycode();
    const last = layout.keymap.maxKeycode();
    while (code <= last and keyboard.keycaps_len < max_keycaps) : (code += 1) {
        const cap = capOf(layout.keymap, code, layout.state.keyGetLayout(code)) orelse continue;
        const reference: u21 = if (us) |places| if (capOf(places.keymap, code, places.group)) |found| found.key else 0 else 0;
        keyboard.keycaps[keyboard.keycaps_len] = .{ .key = cap.key, .label = cap.label, .reference = reference };
        keyboard.keycaps_len += 1;
    }
}

/// A keymap and a group of it that is the US layout.
const Places = struct { keymap: *xkb.Keymap, group: xkb.LayoutIndex };

/// The US layout: a group of the keymap that is it, as in `us,de`, else
/// the one compiled from its name the first time. Null when xkbcommon
/// finds none.
fn usPlaces(keyboard: *Keyboard, layout: *const Layout) ?Places {
    const groups = layout.keymap.numLayouts();
    var group: xkb.LayoutIndex = 0;
    while (group < groups) : (group += 1) {
        const name = layout.keymap.layoutGetName(group) orelse continue;
        if (std.mem.eql(u8, std.mem.span(name), us_name)) return .{ .keymap = layout.keymap, .group = group };
    }
    if (keyboard.us == null) {
        const names: xkb.RuleNames = .{ .rules = null, .model = null, .layout = "us", .variant = "", .options = null };
        keyboard.us = xkb.Keymap.newFromNames(keyboard.context, &names, .no_flags);
    }
    return .{ .keymap = keyboard.us orelse return null, .group = 0 };
}

/// What xkeyboard-config calls the US layout.
const us_name = "English (US)";

/// What a key types with no modifier in `group`, in lower case, and what
/// its cap reads, for a key that types one character that is no control
/// and not of the keypad.
fn capOf(keymap: *xkb.Keymap, code: xkb.Keycode, group: xkb.LayoutIndex) ?struct { key: u21, label: u21 } {
    const keysyms = keymap.keyGetSymsByLevel(code, group, 0);
    if (keysyms.len != 1 or isKeypad(keysyms[0])) return null;
    const lower = codePoint(keysyms[0].toLower()) orelse return null;
    if (isControl(lower)) return null;
    return .{ .key = lower, .label = codePoint(keysyms[0].toUpper()) orelse lower };
}

/// The modifiers in effect, as the last `updateModifiers` or `key` left
/// them. None while the keyboard has no keymap.
pub fn modifiers(keyboard: *const Keyboard) input.Mods {
    const layout = if (keyboard.layout) |*layout| layout else return .{};
    return layout.mods();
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
    // xkbcommon numbers a key 8 above its evdev code.
    const code: xkb.Keycode = keycode +| 8;
    const mods = layout.mods();
    const press: Press = .{
        .keystroke = .{ .key = layout.key(code), .mods = mods },
        .text = if (pressed and !mods.ctrl and !mods.alt and !mods.super) keyboard.typed(layout, code) else null,
        .repeats = layout.keymap.keyRepeats(code) > 0,
    };
    // xkbcommon wants the symbols read before the key changes the state:
    // the press of a shift key is itself not shifted.
    _ = layout.state.updateKey(code, if (pressed) .down else .up);
    return press;
}

fn typed(keyboard: *Keyboard, layout: *const Layout, keycode: xkb.Keycode) ?input.Event.Text {
    // One byte more than an event holds, for the zero that xkbcommon ends
    // its text with.
    var buffer: [text_capacity + 1]u8 = undefined;
    const utf8 = utf8: {
        const keysym = layout.state.keyGetOneSym(keycode);
        if (keyboard.compose) |compose| if (keysym != .NoSymbol) {
            // A modifier's symbol changes nothing, so a modifier pressed in
            // the middle of a sequence does not break it.
            _ = compose.state.feed(keysym);
            switch (compose.state.getStatus()) {
                .nothing => {},
                .composing => return null,
                .composed => {
                    const composed = written(&buffer, compose.state.getUtf8(&buffer));
                    // A modifier pressed next would find the sequence still
                    // composed and type its character again.
                    compose.state.reset();
                    break :utf8 composed;
                },
                .cancelled => {
                    compose.state.reset();
                    return null;
                },
            }
        };
        break :utf8 written(&buffer, layout.state.keyGetUtf8(keycode, &buffer));
    };
    const whole = wholeCodePoints(utf8);
    if (whole.len == 0 or isControl(whole[0])) return null;
    return .init(whole);
}

const text_capacity = @typeInfo(@FieldType(input.Event.Text, "bytes")).array.len;

/// The part of `buffer` that one of xkbcommon's text getters wrote. They
/// work like `snprintf`: they end the text with a zero byte and return the
/// length the whole text has, which may be more than they wrote.
fn written(buffer: []u8, needed: usize) []u8 {
    if (buffer.len == 0) return buffer;
    return buffer[0..@min(needed, buffer.len - 1)];
}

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

/// The locale that libc would use for text, from `LC_ALL`, `LC_CTYPE` or
/// `LANG`, and `C` when none of them is set.
fn localeFromEnvironment() [:0]const u8 {
    for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        const value = std.mem.span(std.c.getenv(name) orelse continue);
        if (value.len > 0) return value;
    }
    return "C";
}

/// Whether the symbol belongs to the numeric keypad.
fn isKeypad(keysym: xkb.Keysym) bool {
    return switch (@backingInt(keysym)) {
        xkb.Keysym.KP_Space...xkb.Keysym.KP_Equal => true,
        else => false,
    };
}

/// The code point the symbol stands for, or null when it stands for none,
/// as a modifier or a dead key does.
fn codePoint(keysym: xkb.Keysym) ?u21 {
    const code_point = keysym.toUTF32();
    if (code_point == 0 or code_point > 0x10ffff) return null;
    return @intCast(code_point);
}

fn named(keysym: xkb.Keysym) ?input.Key {
    return switch (@backingInt(keysym)) {
        xkb.Keysym.Return, xkb.Keysym.KP_Enter => .enter,
        xkb.Keysym.Escape => .escape,
        xkb.Keysym.Tab, xkb.Keysym.KP_Tab => .tab,
        xkb.Keysym.BackSpace => .backspace,
        xkb.Keysym.Delete, xkb.Keysym.KP_Delete => .delete,
        xkb.Keysym.Insert, xkb.Keysym.KP_Insert => .insert,
        xkb.Keysym.Left, xkb.Keysym.KP_Left => .left,
        xkb.Keysym.Right, xkb.Keysym.KP_Right => .right,
        xkb.Keysym.Up, xkb.Keysym.KP_Up => .up,
        xkb.Keysym.Down, xkb.Keysym.KP_Down => .down,
        xkb.Keysym.Home, xkb.Keysym.KP_Home => .home,
        xkb.Keysym.End, xkb.Keysym.KP_End => .end,
        xkb.Keysym.Page_Up, xkb.Keysym.KP_Page_Up => .page_up,
        xkb.Keysym.Page_Down, xkb.Keysym.KP_Page_Down => .page_down,
        xkb.Keysym.F1 => .f1,
        xkb.Keysym.F2 => .f2,
        xkb.Keysym.F3 => .f3,
        xkb.Keysym.F4 => .f4,
        xkb.Keysym.F5 => .f5,
        xkb.Keysym.F6 => .f6,
        xkb.Keysym.F7 => .f7,
        xkb.Keysym.F8 => .f8,
        xkb.Keysym.F9 => .f9,
        xkb.Keysym.F10 => .f10,
        xkb.Keysym.F11 => .f11,
        xkb.Keysym.F12 => .f12,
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

test "caps lock changes the text and not the key, and the keystroke says it is on" {
    var keyboard = try initTest("us", "");
    defer keyboard.deinit();

    _ = tap(&keyboard, evdev.caps_lock);
    try expectPress(.char('a'), .{ .caps_lock = true }, "A", tap(&keyboard, evdev.a));
    _ = tap(&keyboard, evdev.caps_lock);
    try expectPress(.char('a'), .{}, "a", tap(&keyboard, evdev.a));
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

    // A modifier pressed after the sequence does not type its character
    // again.
    _ = tap(&keyboard, evdev.apostrophe);
    try expectPress(.char('e'), .{}, "é", tap(&keyboard, evdev.e));
    try expectPress(unidentified, .{}, null, tap(&keyboard, evdev.left_shift));
}

test "a key that continues no sequence ends it and types nothing" {
    var keyboard = try initTest("us", "intl");
    defer keyboard.deinit();

    // No sequence of `en_US.UTF-8` takes a dead acute and then `q`.
    _ = tap(&keyboard, evdev.apostrophe);
    try expectPress(.char('q'), .{}, null, tap(&keyboard, evdev.q));
    try expectPress(.char('q'), .{}, "q", tap(&keyboard, evdev.q));
    _ = tap(&keyboard, evdev.apostrophe);
    try expectPress(.char('e'), .{}, "é", tap(&keyboard, evdev.e));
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
    try expectPress(.char('a'), .{ .caps_lock = true }, "A", tap(&keyboard, evdev.a));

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
    try expectPress(.char('1'), .{ .num_lock = true }, "1", tap(&keyboard, evdev.kp_1));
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

/// The keycap of the layout that types `key`, which the test expects.
fn keycapOf(layout: input.Layout, code_point: u21) !input.Layout.Keycap {
    for (layout.keycaps) |keycap| if (keycap.key == code_point) return keycap;
    std.debug.print("no key of '{s}' types U+{X:0>4}\n", .{ layout.name, code_point });
    return error.TestExpectedKeycap;
}

test "a layout reports its keys, their caps and what the US layout types at their place" {
    var us = try initTest("us", "");
    defer us.deinit();
    try std.testing.expectEqualStrings(us_name, us.keyboardLayout().name);
    try std.testing.expectEqual(input.Layout.Keycap{ .key = 'a', .label = 'A', .reference = 'a' }, try keycapOf(us.keyboardLayout(), 'a'));
    try std.testing.expectEqual(input.Layout.Keycap{ .key = '[', .label = '[', .reference = '[' }, try keycapOf(us.keyboardLayout(), '['));

    var german = try initTest("de", "");
    defer german.deinit();
    const layout = german.keyboardLayout();
    try std.testing.expectEqualStrings("German", layout.name);
    try std.testing.expectEqual(input.Layout.Keycap{ .key = 'ü', .label = 'Ü', .reference = '[' }, try keycapOf(layout, 'ü'));
    try std.testing.expectEqual(input.Layout.Keycap{ .key = 'z', .label = 'Z', .reference = 'y' }, try keycapOf(layout, 'z'));
    // The German layout types no [, so a binding of ctrl+[ is pressed at
    // the place of Ü.
    try std.testing.expectEqual(input.Key.char('['), layout.standsFor(.char('ü')).?);
    try std.testing.expectEqual(null, layout.standsFor(.char('z')));

    var russian = try initTest("ru", "");
    defer russian.deinit();
    try std.testing.expectEqual(input.Key.char('c'), russian.keyboardLayout().standsFor(.char('с')).?);
}

test "a change of the compositor's group changes the layout reported" {
    var keyboard = try initTest("us,de", ",");
    defer keyboard.deinit();
    try std.testing.expectEqual(0, keyboard.group);
    try std.testing.expectEqualStrings(us_name, keyboard.keyboardLayout().name);

    keyboard.updateModifiers(0, 0, 0, 1);
    try std.testing.expectEqual(1, keyboard.group);
    try std.testing.expectEqualStrings("German", keyboard.keyboardLayout().name);
    // The keymap's own US group says what the US layout types, so the
    // keyboard compiles none.
    try std.testing.expectEqual(null, keyboard.us);
    try std.testing.expectEqual('[', (try keycapOf(keyboard.keyboardLayout(), 'ü')).reference);

    keyboard.updateModifiers(0, 0, 0, 0);
    try std.testing.expectEqualStrings(us_name, keyboard.keyboardLayout().name);
}
