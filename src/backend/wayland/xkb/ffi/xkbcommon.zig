//! Typed wrappers over libxkbcommon. This file is the only one that sees the
//! translated headers, and what it hands out holds no C pointer type and no
//! C integer.
//!
//! Each wrapper owns one reference to its xkbcommon object, taken by `init`
//! and dropped by `deinit`.

const std = @import("std");
const c = @import("xkb_c");

/// A key as xkbcommon numbers it.
pub const Keycode = enum(u32) {
    _,

    /// xkbcommon numbers a key 8 above the evdev code that the kernel and
    /// `wl_keyboard.key` report.
    pub fn fromEvdev(code: u32) Keycode {
        return @fromBackingInt(code +| 8);
    }
};

/// One of the layouts of a keymap.
pub const Layout = enum(u32) { _ };

/// The symbol a key produces at one level of one layout.
pub const Keysym = enum(u32) {
    none = c.XKB_KEY_NoSymbol,
    backspace = c.XKB_KEY_BackSpace,
    tab = c.XKB_KEY_Tab,
    @"return" = c.XKB_KEY_Return,
    escape = c.XKB_KEY_Escape,
    delete = c.XKB_KEY_Delete,
    home = c.XKB_KEY_Home,
    left = c.XKB_KEY_Left,
    up = c.XKB_KEY_Up,
    right = c.XKB_KEY_Right,
    down = c.XKB_KEY_Down,
    page_up = c.XKB_KEY_Page_Up,
    page_down = c.XKB_KEY_Page_Down,
    end = c.XKB_KEY_End,
    insert = c.XKB_KEY_Insert,
    kp_tab = c.XKB_KEY_KP_Tab,
    kp_enter = c.XKB_KEY_KP_Enter,
    kp_home = c.XKB_KEY_KP_Home,
    kp_left = c.XKB_KEY_KP_Left,
    kp_up = c.XKB_KEY_KP_Up,
    kp_right = c.XKB_KEY_KP_Right,
    kp_down = c.XKB_KEY_KP_Down,
    kp_page_up = c.XKB_KEY_KP_Page_Up,
    kp_page_down = c.XKB_KEY_KP_Page_Down,
    kp_end = c.XKB_KEY_KP_End,
    kp_insert = c.XKB_KEY_KP_Insert,
    kp_delete = c.XKB_KEY_KP_Delete,
    f1 = c.XKB_KEY_F1,
    f2 = c.XKB_KEY_F2,
    f3 = c.XKB_KEY_F3,
    f4 = c.XKB_KEY_F4,
    f5 = c.XKB_KEY_F5,
    f6 = c.XKB_KEY_F6,
    f7 = c.XKB_KEY_F7,
    f8 = c.XKB_KEY_F8,
    f9 = c.XKB_KEY_F9,
    f10 = c.XKB_KEY_F10,
    f11 = c.XKB_KEY_F11,
    f12 = c.XKB_KEY_F12,
    _,

    /// Whether the symbol belongs to the numeric keypad.
    pub fn isKeypad(keysym: Keysym) bool {
        return switch (@backingInt(keysym)) {
            c.XKB_KEY_KP_Space...c.XKB_KEY_KP_Equal => true,
            else => false,
        };
    }

    /// The lower-case form of the symbol, or the symbol itself when it has
    /// none.
    pub fn toLower(keysym: Keysym) Keysym {
        return @fromBackingInt(c.xkb_keysym_to_lower(@backingInt(keysym)));
    }

    /// The code point the symbol stands for, or null when it stands for
    /// none, as a modifier or a dead key does.
    pub fn codePoint(keysym: Keysym) ?u21 {
        const code_point = c.xkb_keysym_to_utf32(@backingInt(keysym));
        if (code_point == 0 or code_point > 0x10ffff) return null;
        return @intCast(code_point);
    }
};

/// One of the modifiers a keymap defines.
pub const Mod = enum(u32) {
    /// A modifier the keymap does not have. It is never active.
    invalid = c.XKB_MOD_INVALID,
    _,

    pub const Name = enum {
        shift,
        ctrl,
        alt,
        super,

        fn string(name: Name) [:0]const u8 {
            return switch (name) {
                .shift => c.XKB_MOD_NAME_SHIFT,
                .ctrl => c.XKB_MOD_NAME_CTRL,
                .alt => c.XKB_MOD_NAME_ALT,
                .super => c.XKB_MOD_NAME_LOGO,
            };
        }
    };
};

/// The library's handle on the system's keyboard data.
pub const Context = struct {
    handle: *c.struct_xkb_context,

    pub fn init() error{OutOfMemory}!Context {
        return .{ .handle = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return error.OutOfMemory };
    }

    pub fn deinit(context: *Context) void {
        c.xkb_context_unref(context.handle);
        context.* = undefined;
    }
};

/// A compiled keymap: which symbols each key has, and which keys repeat.
pub const Keymap = struct {
    handle: *c.struct_xkb_keymap,

    pub const InitError = error{InvalidKeymap};

    /// Compiles keymap text in the format `wl_keyboard.keymap` calls
    /// `xkb_v1`.
    pub fn initFromString(context: Context, text: [:0]const u8) InitError!Keymap {
        return .{ .handle = c.xkb_keymap_new_from_string(
            context.handle,
            text.ptr,
            c.XKB_KEYMAP_FORMAT_TEXT_V1,
            c.XKB_KEYMAP_COMPILE_NO_FLAGS,
        ) orelse return error.InvalidKeymap };
    }

    /// Compiles the keymap of a layout such as `de` and a variant such as
    /// `nodeadkeys`. An empty layout takes both from `XKB_DEFAULT_LAYOUT` and
    /// `XKB_DEFAULT_VARIANT`, and the rules, model and options always come
    /// from their `XKB_DEFAULT_` variables or xkbcommon's defaults.
    pub fn initFromNames(context: Context, layout: [:0]const u8, variant: [:0]const u8) InitError!Keymap {
        const names: c.struct_xkb_rule_names = .{ .layout = layout.ptr, .variant = variant.ptr };
        return .{ .handle = c.xkb_keymap_new_from_names(
            context.handle,
            &names,
            c.XKB_KEYMAP_COMPILE_NO_FLAGS,
        ) orelse return error.InvalidKeymap };
    }

    pub fn deinit(keymap: *Keymap) void {
        c.xkb_keymap_unref(keymap.handle);
        keymap.* = undefined;
    }

    pub fn mod(keymap: Keymap, name: Mod.Name) Mod {
        return @fromBackingInt(c.xkb_keymap_mod_get_index(keymap.handle, name.string().ptr));
    }

    /// Whether holding the key down types it again and again.
    pub fn keyRepeats(keymap: Keymap, keycode: Keycode) bool {
        return c.xkb_keymap_key_repeats(keymap.handle, @backingInt(keycode)) > 0;
    }

    /// The symbol of the key with no modifier held, or `.none` when the key
    /// has no symbol there or more than one.
    pub fn baseKeysym(keymap: Keymap, keycode: Keycode, layout: Layout) Keysym {
        var keysyms: [*c]const c.xkb_keysym_t = null;
        const count = c.xkb_keymap_key_get_syms_by_level(
            keymap.handle,
            @backingInt(keycode),
            @backingInt(layout),
            0,
            &keysyms,
        );
        return if (count == 1) @fromBackingInt(keysyms[0]) else .none;
    }
};

/// Which keys of a keymap are down, and the modifiers and the layout that
/// follow from them.
pub const State = struct {
    handle: *c.struct_xkb_state,

    pub const Direction = enum { up, down };

    pub fn init(keymap: Keymap) error{OutOfMemory}!State {
        return .{ .handle = c.xkb_state_new(keymap.handle) orelse return error.OutOfMemory };
    }

    pub fn deinit(state: *State) void {
        c.xkb_state_unref(state.handle);
        state.* = undefined;
    }

    pub fn updateKey(state: State, keycode: Keycode, direction: Direction) void {
        _ = c.xkb_state_update_key(state.handle, @backingInt(keycode), switch (direction) {
            .up => c.XKB_KEY_UP,
            .down => c.XKB_KEY_DOWN,
        });
    }

    /// Replaces the modifiers and the layout with what a compositor
    /// reports in `wl_keyboard.modifiers`.
    pub fn updateMask(state: State, depressed: u32, latched: u32, locked: u32, group: u32) void {
        _ = c.xkb_state_update_mask(state.handle, depressed, latched, locked, 0, 0, group);
    }

    /// The layout that is in effect for the key.
    pub fn keyLayout(state: State, keycode: Keycode) Layout {
        return @fromBackingInt(c.xkb_state_key_get_layout(state.handle, @backingInt(keycode)));
    }

    /// The symbol of the key under the modifiers held, or `.none` when the
    /// key has no symbol there or more than one.
    pub fn keysym(state: State, keycode: Keycode) Keysym {
        return @fromBackingInt(c.xkb_state_key_get_one_sym(state.handle, @backingInt(keycode)));
    }

    /// Writes the UTF-8 the key types under the modifiers held and returns
    /// the part of `buffer` written, which is empty for a key that types
    /// nothing. Text longer than the buffer is cut short.
    pub fn keyUtf8(state: State, keycode: Keycode, buffer: []u8) []u8 {
        return written(buffer, c.xkb_state_key_get_utf8(state.handle, @backingInt(keycode), buffer.ptr, buffer.len));
    }

    /// Whether the modifier is in effect, whether held, latched or locked.
    pub fn isModActive(state: State, mod: Mod) bool {
        return c.xkb_state_mod_index_is_active(state.handle, @backingInt(mod), c.XKB_STATE_MODS_EFFECTIVE) > 0;
    }
};

/// The sequences of a locale that compose into one character, such as a dead
/// acute followed by `e`.
pub const ComposeTable = struct {
    handle: *c.struct_xkb_compose_table,

    /// Fails when the system has no compose table for the locale.
    pub fn initFromLocale(context: Context, locale: [:0]const u8) error{NoComposeTable}!ComposeTable {
        return .{ .handle = c.xkb_compose_table_new_from_locale(
            context.handle,
            locale.ptr,
            c.XKB_COMPOSE_COMPILE_NO_FLAGS,
        ) orelse return error.NoComposeTable };
    }

    pub fn deinit(table: *ComposeTable) void {
        c.xkb_compose_table_unref(table.handle);
        table.* = undefined;
    }
};

/// How far the symbols fed so far have come along a compose sequence.
pub const ComposeState = struct {
    handle: *c.struct_xkb_compose_state,

    pub const Status = enum {
        /// No sequence is under way.
        nothing,
        /// The symbols so far begin a sequence.
        composing,
        /// The sequence is complete, and `utf8` gives its text.
        composed,
        /// The last symbol fits no sequence.
        cancelled,
    };

    pub fn init(table: ComposeTable) error{OutOfMemory}!ComposeState {
        return .{ .handle = c.xkb_compose_state_new(table.handle, c.XKB_COMPOSE_STATE_NO_FLAGS) orelse return error.OutOfMemory };
    }

    pub fn deinit(state: *ComposeState) void {
        c.xkb_compose_state_unref(state.handle);
        state.* = undefined;
    }

    /// Advances the sequence by one symbol. A modifier's symbol changes
    /// nothing.
    pub fn feed(state: ComposeState, keysym: Keysym) void {
        _ = c.xkb_compose_state_feed(state.handle, @backingInt(keysym));
    }

    pub fn status(state: ComposeState) Status {
        return switch (c.xkb_compose_state_get_status(state.handle)) {
            c.XKB_COMPOSE_COMPOSING => .composing,
            c.XKB_COMPOSE_COMPOSED => .composed,
            c.XKB_COMPOSE_CANCELLED => .cancelled,
            else => .nothing,
        };
    }

    /// Writes the text of a composed sequence and returns the part of
    /// `buffer` written. Text longer than the buffer is cut short.
    pub fn utf8(state: ComposeState, buffer: []u8) []u8 {
        return written(buffer, c.xkb_compose_state_get_utf8(state.handle, buffer.ptr, buffer.len));
    }

    /// Forgets the sequence under way.
    pub fn reset(state: ComposeState) void {
        c.xkb_compose_state_reset(state.handle);
    }
};

/// The locale that libc would use for text, from `LC_ALL`, `LC_CTYPE` or
/// `LANG`, and `C` when none of them is set.
pub fn localeFromEnvironment() [:0]const u8 {
    for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        const value = std.mem.span(std.c.getenv(name) orelse continue);
        if (value.len > 0) return value;
    }
    return "C";
}

/// xkbcommon's text getters work like `snprintf`: they end the text with a
/// zero byte and return the length the whole text has, which may be more
/// than they wrote.
fn written(buffer: []u8, needed: c_int) []u8 {
    if (needed <= 0 or buffer.len == 0) return buffer[0..0];
    return buffer[0..@min(@as(usize, @intCast(needed)), buffer.len - 1)];
}
