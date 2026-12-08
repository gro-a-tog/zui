//! Input as the core sees it. A platform turns what the system reports into
//! an `Event` at its boundary, and nothing past it sees a keysym or a serial.

const std = @import("std");
const geometry = @import("geometry.zig");
const Tape = @import("Tape.zig");
const keystroke = @import("input/keystroke.zig");
const windowing = @import("windowing.zig");

/// A key, apart from the modifiers held with it.
///
/// A key that types a character is that character's Unicode code point, in
/// lower case where it has one: the A key is `'a'`. Every other key has a
/// name, numbered past the last code point.
pub const Key = enum(u32) {
    enter = 0x110000,
    escape,
    tab,
    backspace,
    delete,
    insert,
    left,
    right,
    up,
    down,
    home,
    end,
    page_up,
    page_down,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    _,

    pub const space: Key = .char(' ');

    /// A key that has neither a name here nor a character: a modifier, a dead
    /// key, a media key.
    pub const unidentified: Key = .char(0);

    /// The key that types `code_point`.
    pub fn char(code_point: u21) Key {
        return @fromBackingInt(code_point);
    }
};

/// The modifier keys held during an event.
pub const Mods = bitpack struct(u8) {
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    super: bool = false,
    _: u4 = 0,
};

/// A key together with the modifiers held with it.
pub const Keystroke = struct {
    key: Key,
    mods: Mods = .{},
};

/// A window of one platform, as the platform numbers it.
pub const WindowId = enum(u32) { _ };

/// An event owns no memory. The bytes that `commit`, `preedit` and `paste`
/// point to belong to the platform and are invalidated with its next call to
/// `wait`, as `Entry.name` of a `std.Io.Dir.Reader` is with the next `read`.
/// A window handles such an event in `dispatch` and copies what it keeps
/// longer.
pub const Event = union(enum) {
    /// The pointer moved to this position in the window.
    pointer_move: geometry.Point,
    pointer_button: struct { position: geometry.Point, button: Button, pressed: bool },
    /// The pointer left the window.
    pointer_leave,
    /// A wheel or a touchpad scrolled by `delta` logical pixels.
    scroll: struct { position: geometry.Point, delta: geometry.Point },
    key: struct { keystroke: Keystroke, pressed: bool, repeat: bool },
    /// The modifier keys held now, after a change. A platform reports them
    /// when the window takes the keyboard's focus and after each press or
    /// release that changes them, and none when the window loses it. A
    /// window also learns them from each key it hears.
    modifiers: Mods,
    /// Text that a key or an input method committed.
    text: Text,
    /// UTF-8 that an input method committed, of any length. It goes where
    /// `text` goes.
    commit: []const u8,
    /// What an input method composes at the caret changed.
    preedit: Preedit,
    /// The text of a selection, which `requestPaste` asked the platform
    /// for. A selection that holds no text gives an empty `text`.
    paste: Paste,
    /// The window's size in logical pixels or its scale changed.
    resize: struct { size: geometry.Size, scale: f32 },
    /// The window took the keyboard's focus, or lost it. The window that has
    /// it is the one its user works in, and a screen reader reads it as the
    /// active window. A platform reports it once it knows it, and again
    /// after each change. A window whose platform never reports it counts
    /// as focused.
    focus: bool,
    /// The compositor is ready to take another frame.
    frame_ready,
    /// A frame that the window's renderer presented reached the screen, or
    /// never will. A platform that can tell reports it after each frame a
    /// present carries.
    presented: Presented,
    close_requested,
    /// The compositor changed the window's state, as `xdg_toplevel`'s
    /// configure says it: maximized, fullscreen, activated, tiled, who
    /// draws its decorations, and what it may ask for. A platform reports
    /// it once it knows it, and again after each change.
    state: windowing.State,
    /// The displays the window is on changed, or one of them did.
    displays: windowing.DisplaySet,
    /// A drag that the system runs, from another program or from this
    /// one, is over the window at `position` and carries what `offer`
    /// says. A platform reports it when the drag comes over the window and
    /// after each move on it.
    drag_over: DragOver,
    /// That drag left the window, or ended elsewhere.
    drag_leave,
    /// That drag ended over the window, with what it carried.
    drop: Drop,

    pub const Button = enum { left, middle, right };

    /// What a drag that the system runs carries, the best kind first.
    pub const Offer = enum {
        /// Files, as paths.
        files,
        /// UTF-8.
        text,
    };

    pub const DragOver = struct {
        position: geometry.Point,
        offer: Offer,
    };

    pub const Drop = struct {
        position: geometry.Point,
        offer: Offer,
        /// For files, each path followed by a NUL, as `desktop.Paths` holds
        /// them. For text, the text. The platform keeps the bytes until its
        /// next `wait`.
        bytes: []const u8,
    };

    /// Committed UTF-8, held by value so that an event owns no memory.
    pub const Text = struct {
        bytes: [32]u8,
        len: u8,

        pub fn init(utf8: []const u8) Text {
            var text: Text = .{ .bytes = undefined, .len = @intCast(utf8.len) };
            @memcpy(text.bytes[0..utf8.len], utf8);
            return text;
        }

        pub fn slice(text: *const Text) []const u8 {
            return text.bytes[0..text.len];
        }
    };

    pub const Paste = struct {
        selection: Selection,
        text: []const u8,
    };
};

/// When a frame that a renderer presented reached the screen.
pub const Presented = struct {
    /// When the frame turned visible, on the awake clock,
    /// `std.Io.Clock.awake`, or null when a later frame took its place
    /// before it showed.
    at: ?std.Io.Timestamp,
};

/// One of the two places that keep text copied from one window for another.
pub const Selection = enum {
    /// What copy and paste use.
    clipboard,
    /// What selecting text sets and a middle click pastes, on a platform
    /// that has it.
    primary,
};

/// Text that an input method composes before it commits it, which shows at
/// the caret in place of nothing. Empty text means that nothing is being
/// composed.
pub const Preedit = struct {
    /// UTF-8.
    text: []const u8 = "",
    /// The input method's cursor in `text`: a line where both ends are the
    /// same, a highlight between them otherwise. Null hides it.
    cursor: ?Span = null,

    /// Bytes of `text` from `begin` up to `end`.
    pub const Span = struct { begin: u32, end: u32 };
};

/// What a platform's input method needs to know while an element that takes
/// text has the focus.
pub const TextInput = struct {
    /// The element that takes the text. Another element starts afresh with
    /// the input method, even in the same window.
    element: Tape.Key,
    /// The caret, in logical pixels of the window. The input method puts
    /// what it offers beside it.
    caret: geometry.Rect,
};

/// An event and the window it happened in.
pub const Envelope = struct {
    window: WindowId,
    event: Event,
};

/// An intent that a key binding triggers, such as "copy" or "close the menu".
///
/// An action is the 64-bit hash of its name, taken at compile time. An app
/// declares its actions as constants and switches on them as on the values
/// of an enum.
pub const Action = enum(u64) {
    /// What a binding names to take its key back from the bindings outside
    /// its context, as gpui's `NoAction` does. `match` says that no binding
    /// takes the key, which then reaches the focused element with the text
    /// it types.
    none = 0,
    _,

    /// The action with this name. Names that hash alike are one action, so
    /// an app prefixes its own: `"doc.rename"`.
    pub fn named(comptime name: []const u8) Action {
        return comptime @fromBackingInt(std.hash.Wyhash.hash(2, name));
    }
};

/// The actions zui handles itself.
pub const actions = struct {
    pub const dismiss: Action = .named("zui.dismiss");
    pub const activate: Action = .named("zui.activate");
    pub const focus_next: Action = .named("zui.focus_next");
    pub const focus_prev: Action = .named("zui.focus_prev");
    pub const copy: Action = .named("zui.copy");
    /// Copies what is selected and deletes it.
    pub const cut: Action = .named("zui.cut");
    pub const paste: Action = .named("zui.paste");
};

/// A keystroke and the action it triggers.
pub const Binding = struct {
    keystroke: Keystroke,
    action: Action,
    /// The binding applies while an element with this key context is on the
    /// focus path. `.none` means everywhere.
    context: Tape.Id = .none,
};

/// Parses a keymap at compile time. Each entry of `spec` is a keystroke and
/// an action, and may name a context after them:
///
///     const bindings = default_keymap ++ keymap(.{
///         .{ "ctrl+d", duplicate },
///         .{ "escape", actions.dismiss, "menu" },
///     });
///
/// A keystroke is modifiers joined by `+` and then a key. The modifiers are
/// the fields of `Mods`. A key is the name of a `Key`, or one character,
/// which is the key that types it, so shift is always written out:
/// `shift+a`, never `A`. A context is the name its element gives
/// `Tape.Id.named`. An unknown key or modifier is a compile error.
///
/// The action `.none` takes a key back in a context, from the bindings of
/// the contexts outside it:
///
///     .{ "space", .none, "zui.field" },
pub fn keymap(comptime spec: anytype) [spec.len]Binding {
    return comptime bindings: {
        // Looking a key up by name costs branches in proportion to the
        // number of names.
        @setEvalBranchQuota(1000 + 4000 * spec.len);
        var bindings: [spec.len]Binding = undefined;
        for (&bindings, 0..) |*binding, i| {
            const entry = spec[i];
            if (entry.len != 2 and entry.len != 3) {
                @compileError("a binding is .{ keystroke, action } or .{ keystroke, action, context }");
            }
            const text: []const u8 = entry[0];
            binding.* = .{
                .keystroke = switch (keystroke.parse(text)) {
                    .keystroke => |parsed| parsed,
                    .failure => |failure| @compileError(switch (failure) {
                        .unknown_key => |name| "unknown key '" ++ name ++ "' in '" ++ text ++ "'",
                        .unknown_modifier => |name| "unknown modifier '" ++ name ++ "' in '" ++ text ++ "'",
                        .upper_case_key => |name| "upper-case key '" ++ name ++ "' in '" ++ text ++
                            "': a key is its lower-case character, so write shift as a modifier",
                    }),
                },
                .action = entry[1],
                .context = if (entry.len == 3) .named(entry[2]) else .none,
            };
        }
        break :bindings bindings;
    };
}

/// The bindings an app gets when it asks for none. An app that adds its own
/// appends them, so that they win: `default_keymap ++ keymap(...)`.
pub const default_keymap = keymap(.{
    .{ "tab", actions.focus_next },
    .{ "shift+tab", actions.focus_prev },
    .{ "enter", actions.activate },
    .{ "space", actions.activate },
    .{ "ctrl+c", actions.copy },
    .{ "ctrl+v", actions.paste },
});

/// The action bound to `pressed`, or null when no binding takes the key.
///
/// `contexts` are the key contexts on the focus path, from the innermost
/// out. A binding applies when its context is one of them or is `.none`.
/// The binding of the innermost context wins, and `.none` is outside every
/// other. Of two bindings in one context the later wins. A winner bound to
/// `Action.none` takes nothing.
pub fn match(bindings: []const Binding, pressed: Keystroke, contexts: []const Tape.Id) ?Action {
    var action: ?Action = null;
    var depth: usize = std.math.maxInt(usize);
    for (bindings) |binding| {
        if (binding.keystroke.key != pressed.key or binding.keystroke.mods != pressed.mods) continue;
        // An element without a key context may be on the path as `.none`,
        // which must not bring a binding for everywhere further in.
        const binding_depth = if (binding.context == .none)
            contexts.len
        else
            std.mem.findScalar(Tape.Id, contexts, binding.context) orelse continue;
        if (binding_depth <= depth) {
            action = binding.action;
            depth = binding_depth;
        }
    }
    return if (action == .none) null else action;
}

pub const Wake = @import("input/Wake.zig");
pub const Invalidator = Wake.Invalidator;

test {
    _ = Wake;
}

test Key {
    try std.testing.expectEqual(Key.char('a'), Key.char(0x61));
    try std.testing.expectEqual(0x20, @backingInt(Key.space));
    try std.testing.expect(@backingInt(Key.enter) > 0x10ffff);
}

test "committed text round-trips through an event" {
    const event: Event = .{ .text = .init("né") };
    try std.testing.expectEqualStrings("né", event.text.slice());
}

test Action {
    const doc = struct {
        const rename: Action = .named("doc.rename");
        const trash: Action = .named("doc.trash");
    };
    try std.testing.expectEqual(doc.rename, Action.named("doc.rename"));
    try std.testing.expect(doc.rename != doc.trash);

    var chosen = doc.trash;
    _ = &chosen;
    const label = switch (chosen) {
        doc.rename => "rename",
        doc.trash => "trash",
        else => "other",
    };
    try std.testing.expectEqualStrings("trash", label);
}

test keymap {
    const duplicate = comptime Action.named("doc.duplicate");
    const bindings = keymap(.{
        .{ "ctrl+d", duplicate },
        .{ "escape", actions.dismiss, "menu" },
        .{ "ctrl+shift+page_up", actions.focus_prev },
        .{ "alt+super++", actions.activate, "zoom" },
    });
    try std.testing.expectEqualSlices(Binding, &.{
        .{ .keystroke = .{ .key = .char('d'), .mods = .{ .ctrl = true } }, .action = duplicate },
        .{ .keystroke = .{ .key = .escape }, .action = actions.dismiss, .context = .named("menu") },
        .{ .keystroke = .{ .key = .page_up, .mods = .{ .ctrl = true, .shift = true } }, .action = actions.focus_prev },
        .{ .keystroke = .{ .key = .char('+'), .mods = .{ .alt = true, .super = true } }, .action = actions.activate, .context = .named("zoom") },
    }, &bindings);
    try std.testing.expectEqual(0, keymap(.{}).len);
}

test default_keymap {
    const none: []const Tape.Id = &.{};
    try std.testing.expectEqual(actions.focus_next, match(&default_keymap, .{ .key = .tab }, none));
    try std.testing.expectEqual(actions.focus_prev, match(&default_keymap, .{ .key = .tab, .mods = .{ .shift = true } }, none));
    try std.testing.expectEqual(actions.activate, match(&default_keymap, .{ .key = .enter }, none));
    try std.testing.expectEqual(actions.activate, match(&default_keymap, .{ .key = .space }, none));
    try std.testing.expectEqual(actions.copy, match(&default_keymap, .{ .key = .char('c'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(actions.paste, match(&default_keymap, .{ .key = .char('v'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(6, default_keymap.len);
}

test "match needs the key and exactly its modifiers" {
    const bindings = keymap(.{.{ "ctrl+c", actions.copy }});
    const none: []const Tape.Id = &.{};
    try std.testing.expectEqual(actions.copy, match(&bindings, .{ .key = .char('c'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(null, match(&bindings, .{ .key = .char('c') }, none));
    try std.testing.expectEqual(null, match(&bindings, .{ .key = .char('c'), .mods = .{ .ctrl = true, .shift = true } }, none));
    try std.testing.expectEqual(null, match(&bindings, .{ .key = .char('v'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(null, match(&.{}, .{ .key = .char('c'), .mods = .{ .ctrl = true } }, none));
}

test "match picks the innermost context that has a binding" {
    const close = comptime Action.named("test.close");
    const cancel = comptime Action.named("test.cancel");
    const back = comptime Action.named("test.back");
    const bindings = keymap(.{
        .{ "escape", cancel, "dialog" },
        .{ "escape", close, "menu" },
        .{ "escape", back },
        .{ "enter", actions.activate, "dialog" },
    });
    const escape: Keystroke = .{ .key = .escape };
    const menu: Tape.Id = .named("menu");
    const dialog: Tape.Id = .named("dialog");

    try std.testing.expectEqual(back, match(&bindings, escape, &.{}));
    try std.testing.expectEqual(close, match(&bindings, escape, &.{menu}));
    try std.testing.expectEqual(close, match(&bindings, escape, &.{ menu, dialog }));
    try std.testing.expectEqual(cancel, match(&bindings, escape, &.{ dialog, menu }));
    // A context on the path that binds nothing for this key is passed over.
    try std.testing.expectEqual(cancel, match(&bindings, escape, &.{ .named("list"), dialog }));
    try std.testing.expectEqual(back, match(&bindings, escape, &.{.named("list")}));
    // A binding in a context that is not on the path does not apply.
    try std.testing.expectEqual(null, match(&bindings, .{ .key = .enter }, &.{menu}));
    // An element with no key context does not bring `.none` further in.
    try std.testing.expectEqual(close, match(&bindings, escape, &.{ .none, menu }));
}

test "match prefers the later of two bindings in one context" {
    const first = comptime Action.named("test.first");
    const second = comptime Action.named("test.second");
    const menu: Tape.Id = .named("menu");
    const bindings = keymap(.{
        .{ "ctrl+c", first, "menu" },
        .{ "ctrl+c", second, "menu" },
    });
    const pressed: Keystroke = .{ .key = .char('c'), .mods = .{ .ctrl = true } };
    try std.testing.expectEqual(second, match(&bindings, pressed, &.{menu}));

    // An app's bindings come after the defaults and override them.
    const app = default_keymap ++ keymap(.{.{ "ctrl+c", first }});
    try std.testing.expectEqual(first, match(&app, pressed, &.{}));
    // Order decides only inside one context: the menu still wins.
    const both = keymap(.{.{ "ctrl+c", second, "menu" }}) ++ app;
    try std.testing.expectEqual(second, match(&both, pressed, &.{menu}));
}

test "a binding to none takes a key back from the contexts outside its own" {
    const field: Tape.Id = .named("field");
    const toggle: Tape.Id = .named("toggle");
    const bindings = default_keymap ++ keymap(.{
        .{ "space", .none, "field" },
        .{ "space", actions.activate, "toggle" },
    });
    const space: Keystroke = .{ .key = .space };
    try std.testing.expectEqual(actions.activate, match(&bindings, space, &.{}));
    try std.testing.expectEqual(null, match(&bindings, space, &.{field}));
    // The other keys of the context outside keep their bindings.
    try std.testing.expectEqual(actions.activate, match(&bindings, .{ .key = .enter }, &.{field}));
    // A context further in binds the key again.
    try std.testing.expectEqual(actions.activate, match(&bindings, space, &.{ toggle, field }));
    try std.testing.expectEqual(null, match(&bindings, space, &.{ field, toggle }));
}
