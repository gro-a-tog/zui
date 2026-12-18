//! Input as the core sees it. A platform turns what the system reports into
//! an `Event` at its boundary, and nothing past it sees a keysym or a serial.

const std = @import("std");
const Allocator = std.mem.Allocator;
const desktop = @import("desktop.zig");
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

/// The modifier keys held during an event, and the locks in effect.
pub const Mods = bitpack struct(u8) {
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    super: bool = false,
    /// Caps lock is on. A binding names no lock, and a lock stops no
    /// binding from matching.
    caps_lock: bool = false,
    num_lock: bool = false,
    _: u2 = 0,

    /// These modifiers without the locks: what a binding compares.
    pub fn withoutLocks(mods: Mods) Mods {
        var held = mods;
        held.caps_lock = false;
        held.num_lock = false;
        return held;
    }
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
    /// A wheel or a touchpad scrolled by `delta` logical pixels, from a
    /// platform that tells no more of it.
    scroll: struct { position: geometry.Point, delta: geometry.Point },
    /// A scroll whose platform tells what scrolled, or the fingers that
    /// scrolled lifted. It is an event of its own, and no field of
    /// `scroll`, so that a window pays nothing to tell the two apart.
    scroll_from: Scroll,
    key: struct { keystroke: Keystroke, pressed: bool, repeat: bool },
    /// The modifier keys held now, after a change. A platform reports them
    /// when the window takes the keyboard's focus and after each press or
    /// release that changes them, and none when the window loses it. A
    /// window also learns them from each key it hears.
    modifiers: Mods,
    /// The keyboard's layout changed, or which of its layouts is in effect,
    /// or the window took the keyboard. The name and the keycaps belong to
    /// the platform until its next `wait`, as the bytes of `commit` do.
    keyboard_layout: Layout,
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

    /// A scroll of the pointer's device, from a platform that tells what
    /// scrolled. A caller names what differs from a scroll that moved and
    /// says no more, as with `std.Io.File.OpenFlags` in std/Io/File.zig.
    pub const Scroll = struct {
        position: geometry.Point,
        /// How far it scrolled, in logical pixels, positive toward the
        /// bottom and the right. Zero in an event that only ends a scroll.
        delta: geometry.Point = .{},
        source: Source,
        /// Whether the scroll ended here: the fingers lifted, or the
        /// device said it stopped. A wheel's scroll never ends. A window
        /// lets a scroll of fingers that ended while they moved coast.
        has_ended: bool = false,
        /// When the device reported it, in milliseconds on a clock of the
        /// platform's own, which wraps. Null from a platform that does not
        /// say, whose window reads its own clock for the scroll's speed.
        time: ?u32 = null,
        /// How many notches a wheel turned, a fraction for a wheel of
        /// high resolution, and zero for every other source and for a
        /// platform that does not say.
        notches: geometry.Point = .{},

        /// What scrolled, as `wl_pointer.axis_source` tells them apart.
        pub const Source = enum {
            /// A wheel that turns in notches, or one that tilts.
            wheel,
            /// Fingers on a touchpad, which lift at the scroll's end.
            finger,
            /// A device that scrolls with no notch and no lift, such as a
            /// button held while the pointer moves.
            continuous,
        };
    };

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
        /// The text, or for another kind of `content`, its bytes: those of
        /// a picture's file, or for files, each path followed by a NUL, as
        /// `desktop.Paths` holds them.
        text: []const u8,
        /// What the bytes are. A platform reports another kind than text
        /// only for a paste that asked for it.
        content: desktop.Content = .text,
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
///
/// An action that carries data is a type: a struct whose fields are the
/// data, which names its action in `action_name`. A binding gives the
/// fields, and a body reads them with `Ui.action`:
///
///     const GoToLine = struct {
///         pub const action_name = "editor.go_to_line";
///         line: u32 = 1,
///     };
pub const Action = enum(u64) {
    /// What a binding names to take its key back from the bindings outside
    /// its context, as gpui's `NoAction` does. `resolve` says that no
    /// binding takes the key, which then reaches the focused element with
    /// the text it types.
    none = 0,
    _,

    /// The action with this name. Names that hash alike are one action, so
    /// an app prefixes its own: `"doc.rename"`.
    pub fn named(comptime name: []const u8) Action {
        return comptime @fromBackingInt(std.hash.Wyhash.hash(2, name));
    }

    /// The action of the action type `T`, which names it in `action_name`.
    pub fn of(comptime T: type) Action {
        return comptime .named(T.action_name);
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
    /// Pastes the text of the clipboard alone where it holds text, and else
    /// what `paste` would, so that a picture copied with no text still
    /// pastes, by `desktop.PasteOrder.text_first`.
    pub const paste_text: Action = .named("zui.paste_text");
    /// Scrolls by a page the container around the focused element, or
    /// else the one under the pointer.
    pub const scroll_page_up: Action = .named("zui.scroll_page_up");
    pub const scroll_page_down: Action = .named("zui.scroll_page_down");

    /// zui's own actions as the list of a window's actions names them. An
    /// app that has actions of its own appends them:
    /// `actions.known ++ Known.list(.{ GoToLine, "doc.save" })`.
    pub const known = Known.list(.{ "zui.dismiss", "zui.activate", "zui.focus_next", "zui.focus_prev", "zui.copy", "zui.cut", "zui.paste", "zui.paste_text", "zui.scroll_page_up", "zui.scroll_page_down" });
};

/// An action as the list of a window's actions names it: what a command
/// palette shows, and what a keymap read at run time finds by name.
pub const Known = struct {
    action: Action,
    name: []const u8,
    /// Reads the action's data from the next value of `scanner` into
    /// `arena`, and returns its bytes. Null for an action that carries no
    /// data.
    parseDataFn: ?*const fn (arena: Allocator, scanner: *std.json.Scanner) DataError![]const u8 = null,
    /// The data of a binding that names the action and gives no data: the
    /// bytes of its type's default value. Null when a field of the type
    /// has no default, so that a binding must give its data.
    default_data: ?[]const u8 = &.{},

    pub const DataError = std.json.ParseError(std.json.Scanner);

    /// The actions `declarations` names, at compile time. Each is a name,
    /// for an action that carries no data, or an action type.
    pub fn list(comptime declarations: anytype) [declarations.len]Known {
        return comptime listed: {
            var known: [declarations.len]Known = undefined;
            for (&known, 0..) |*entry, i| entry.* = of(declarations[i]);
            break :listed known;
        };
    }

    fn of(comptime declaration: anytype) Known {
        const D = @TypeOf(declaration);
        if (D != type) {
            const name: []const u8 = declaration;
            return .{ .action = .named(name), .name = name };
        }
        return .{
            .action = .of(declaration),
            .name = declaration.action_name,
            .parseDataFn = if (@sizeOf(declaration) == 0) null else parseData(declaration),
            .default_data = defaultData(declaration),
        };
    }

    fn defaultData(comptime T: type) ?[]const u8 {
        const info = @typeInfo(T).@"struct";
        inline for (info.field_types, info.field_attrs) |Field, attrs| {
            if (attrs.defaultValue(Field) == null) return null;
        }
        return dataOf(T{});
    }

    fn parseData(comptime T: type) *const fn (arena: Allocator, scanner: *std.json.Scanner) DataError![]const u8 {
        return struct {
            fn parse(arena: Allocator, scanner: *std.json.Scanner) DataError![]const u8 {
                const kept = try arena.create(T);
                kept.* = try std.json.innerParse(T, arena, scanner, .{
                    .allocate = .alloc_always,
                    .max_value_len = std.json.default_max_value_len,
                    .diagnostics = scanner.diagnostics,
                });
                return std.mem.asBytes(kept);
            }
        }.parse;
    }
};

/// The most keystrokes one binding takes.
pub const max_keystrokes = 4;

/// A keystroke, or several in a row, and the action they trigger.
pub const Binding = struct {
    /// The first keystroke.
    keystroke: Keystroke,
    /// The keystrokes after the first, for a binding of several: a chord.
    then: Then = .{},
    action: Action,
    /// The data of the action, as the bytes of a value of its type. Empty
    /// for an action that carries none.
    data: []const u8 = &.{},
    /// The binding applies while an element with this key context is on the
    /// focus path. `.none` means everywhere, unless `when` says more.
    context: Tape.Id = .none,
    /// A predicate on the key contexts of the focus path, for a binding that
    /// needs more than one name. Empty where `context` alone says where the
    /// binding applies.
    when: []const predicate.Op = &.{},

    pub const Then = struct {
        keystrokes: [max_keystrokes - 1]Keystroke = @splat(.{ .key = .unidentified }),
        len: u8 = 0,
    };

    /// How many keystrokes the binding takes.
    pub fn len(binding: *const Binding) usize {
        return 1 + @as(usize, binding.then.len);
    }

    /// Keystroke `index` of the binding.
    pub fn at(binding: *const Binding, index: usize) Keystroke {
        return if (index == 0) binding.keystroke else binding.then.keystrokes[index - 1];
    }

    /// Whether the binding's keystrokes start with `keystrokes`, whatever
    /// locks those hold.
    pub fn startsWith(binding: *const Binding, keystrokes: []const Keystroke) bool {
        if (keystrokes.len > binding.len()) return false;
        for (keystrokes, 0..) |pressed, i| {
            const bound = binding.at(i);
            if (bound.key != pressed.key or bound.mods != pressed.mods.withoutLocks()) return false;
        }
        return true;
    }

    /// The deepest level of `path` where the binding applies, as
    /// `predicate.level` counts levels, or null where it applies at none.
    pub fn levelIn(binding: *const Binding, path: predicate.Path) ?u32 {
        if (binding.when.len != 0) return predicate.level(binding.when, path);
        if (binding.context == .none) return 0;
        return path.deepest(binding.context);
    }
};

/// Parses a keymap at compile time. Each entry of `spec` is the keystrokes,
/// the action, and where the binding applies when it does not apply
/// everywhere:
///
///     const bindings = default_keymap ++ keymap(.{
///         .{ "ctrl+d", duplicate },
///         .{ "escape", actions.dismiss, "menu" },
///         .{ "ctrl+k ctrl+c", comment, "editor && mode == full" },
///         .{ "ctrl+g", GoToLine{ .line = 1 } },
///     });
///
/// A keystroke is modifiers joined by `+` and then a key. The modifiers are
/// `ctrl`, `shift`, `alt` and `super`. A key is the name of a `Key`, or one
/// character, which is the key that types it, so shift is always written
/// out: `shift+a`, never `A`. Up to `max_keystrokes` keystrokes separated
/// by spaces are a chord, which takes them one after another.
///
/// The action is an `Action`, an action type, whose binding gives it the
/// default value of each field, or a value of an action type.
///
/// Where it applies is the name of a key context, as its element gives it
/// to `Tape.Id.named` or `Ui.keyContext`, or a predicate, as
/// input/predicate.zig reads one. An unknown key or modifier, and a bad
/// predicate, are compile errors.
///
/// The action `.none` takes a key back in a context, from the bindings of
/// the contexts outside it:
///
///     .{ "space", .none, "zui.field" },
pub fn keymap(comptime spec: anytype) [spec.len]Binding {
    return comptime bindings: {
        // Looking a key up by name costs branches in proportion to the
        // number of names, and a predicate in proportion to its length.
        @setEvalBranchQuota(1000 + 20000 * spec.len);
        var bindings: [spec.len]Binding = undefined;
        for (&bindings, 0..) |*binding, i| {
            const entry = spec[i];
            if (entry.len != 2 and entry.len != 3) {
                @compileError("a binding is .{ keystrokes, action } or .{ keystrokes, action, context }");
            }
            binding.* = withAction(entry[1], keystrokesOf(entry[0]));
            if (entry.len == 3) {
                const where: []const u8 = entry[2];
                if (Context.isName(where)) {
                    binding.context = .named(where);
                } else {
                    binding.when = predicate.literal(where);
                }
            }
        }
        break :bindings bindings;
    };
}

/// A binding of the keystrokes `text` names, with no action yet.
fn keystrokesOf(comptime text: []const u8) Binding {
    var binding: Binding = .{ .keystroke = undefined, .action = .none };
    var parts: [max_keystrokes][]const u8 = undefined;
    var count: usize = 0;
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| : (count += 1) {
        if (count == max_keystrokes) @compileError("more than four keystrokes in '" ++ text ++ "'");
        parts[count] = word;
    }
    // A text of spaces alone is the space key.
    if (count == 0) {
        parts[0] = text;
        count = 1;
    }
    for (parts[0..count], 0..) |part, i| {
        const parsed = switch (keystroke.parse(part)) {
            .keystroke => |parsed| parsed,
            .failure => |failure| @compileError(switch (failure) {
                .unknown_key => |name| "unknown key '" ++ name ++ "' in '" ++ text ++ "'",
                .unknown_modifier => |name| "unknown modifier '" ++ name ++ "' in '" ++ text ++ "'",
                .upper_case_key => |name| "upper-case key '" ++ name ++ "' in '" ++ text ++
                    "': a key is its lower-case character, so write shift as a modifier",
            }),
        };
        if (i == 0) binding.keystroke = parsed else binding.then.keystrokes[i - 1] = parsed;
    }
    binding.then.len = count - 1;
    return binding;
}

/// `binding` with the action `action`, which is an `Action`, an action
/// type, or a value of one.
fn withAction(comptime action: anytype, comptime binding: Binding) Binding {
    var bound = binding;
    const A = @TypeOf(action);
    if (A == type) {
        bound.action = .of(action);
        bound.data = dataOf(action{});
    } else if (@typeInfo(A) == .@"struct" and @hasDecl(A, "action_name")) {
        bound.action = .of(A);
        bound.data = dataOf(action);
    } else {
        bound.action = action;
    }
    return bound;
}

/// The bytes of `value`, which the binary keeps.
fn dataOf(comptime value: anytype) []const u8 {
    if (@sizeOf(@TypeOf(value)) == 0) return &.{};
    return std.mem.asBytes(&struct {
        const kept = value;
    }.kept);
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
    .{ "page_up", actions.scroll_page_up },
    .{ "page_down", actions.scroll_page_down },
});

/// What keystrokes come to under a keymap, from the focus path.
pub const Resolution = struct {
    /// The binding that takes them: of those whose keystrokes are these and
    /// that apply, the one of the deepest level, and of those the latest.
    /// Null when none is, or when that one sends `Action.none`.
    binding: ?*const Binding = null,
    /// Whether a binding of more keystrokes that starts with these applies,
    /// and comes after the one that takes them, so that they wait for the
    /// next, as gpui's pending input does.
    is_pending: bool = false,
};

/// Resolves `keystrokes`, pressed one after another, against `bindings`
/// from the focus path `path`. The locks that the keystrokes hold do not
/// count.
pub fn resolve(bindings: []const Binding, keystrokes: []const Keystroke, path: predicate.Path) Resolution {
    var winner: ?usize = null;
    var winner_level: u32 = 0;
    var last_pending: ?usize = null;
    for (bindings, 0..) |*binding, i| {
        const count = binding.len();
        if (count < keystrokes.len or !binding.startsWith(keystrokes)) continue;
        if (count > keystrokes.len and binding.action == .none) continue;
        const level = binding.levelIn(path) orelse continue;
        if (count > keystrokes.len) {
            last_pending = i;
        } else if (winner == null or level >= winner_level) {
            winner = i;
            winner_level = level;
        }
    }
    const pending = last_pending orelse 0;
    return .{
        .binding = if (winner) |i| (if (bindings[i].action == .none) null else &bindings[i]) else null,
        .is_pending = last_pending != null and (winner == null or pending > winner.?),
    };
}

/// A keystroke as a body that watches every keystroke sees it: with
/// `Ui.interceptedKeystroke` before the keymap takes it, or with
/// `Ui.observedKeystroke` after.
pub const Watched = struct {
    keystroke: Keystroke,
    stage: Stage,
    /// After the keymap took the keystroke: the action it triggered, or null
    /// when it went on to the focused element as typed.
    action: ?Action = null,

    pub const Stage = enum { before, after };
};

/// The keys of a binding as a menu shows them on a keyboard's layout:
/// `Ctrl+K Ctrl+C`. `Ui.shortcut` gives one.
pub const Shortcut = struct {
    binding: *const Binding,
    layout: *const Layout,

    pub fn format(shortcut: Shortcut, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (0..shortcut.binding.len()) |i| {
            if (i != 0) try w.writeByte(' ');
            try shortcut.layout.writeKeystroke(w, shortcut.binding.at(i));
        }
    }
};

pub const Context = @import("input/Context.zig");
pub const Keymap = @import("input/Keymap.zig");
pub const Layout = @import("input/Layout.zig");
pub const predicate = @import("input/predicate.zig");

pub const Wake = @import("input/Wake.zig");
pub const Invalidator = Wake.Invalidator;

test {
    _ = Wake;
    _ = Context;
    _ = Keymap;
    _ = Layout;
    _ = predicate;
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

/// The action that `resolve` finds for one keystroke, from key contexts
/// listed innermost first.
fn matchOne(bindings: []const Binding, pressed: Keystroke, innermost_first: []const Tape.Id) ?Action {
    var outermost_first: [8]Tape.Id = undefined;
    var len: usize = 0;
    var i = innermost_first.len;
    while (i != 0) {
        i -= 1;
        if (innermost_first[i] == .none) continue;
        outermost_first[len] = innermost_first[i];
        len += 1;
    }
    const resolution = resolve(bindings, &.{pressed}, .{ .ids = outermost_first[0..len] });
    return if (resolution.binding) |binding| binding.action else null;
}

test default_keymap {
    const none: []const Tape.Id = &.{};
    try std.testing.expectEqual(actions.focus_next, matchOne(&default_keymap, .{ .key = .tab }, none));
    try std.testing.expectEqual(actions.focus_prev, matchOne(&default_keymap, .{ .key = .tab, .mods = .{ .shift = true } }, none));
    try std.testing.expectEqual(actions.activate, matchOne(&default_keymap, .{ .key = .enter }, none));
    try std.testing.expectEqual(actions.activate, matchOne(&default_keymap, .{ .key = .space }, none));
    try std.testing.expectEqual(actions.copy, matchOne(&default_keymap, .{ .key = .char('c'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(actions.paste, matchOne(&default_keymap, .{ .key = .char('v'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(8, default_keymap.len);
}

test "match needs the key and exactly its modifiers, whatever the locks" {
    const bindings = keymap(.{.{ "ctrl+c", actions.copy }});
    const none: []const Tape.Id = &.{};
    try std.testing.expectEqual(actions.copy, matchOne(&bindings, .{ .key = .char('c'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(null, matchOne(&bindings, .{ .key = .char('c') }, none));
    try std.testing.expectEqual(null, matchOne(&bindings, .{ .key = .char('c'), .mods = .{ .ctrl = true, .shift = true } }, none));
    try std.testing.expectEqual(null, matchOne(&bindings, .{ .key = .char('v'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(null, matchOne(&.{}, .{ .key = .char('c'), .mods = .{ .ctrl = true } }, none));
    try std.testing.expectEqual(actions.copy, matchOne(&bindings, .{ .key = .char('c'), .mods = .{ .ctrl = true, .caps_lock = true, .num_lock = true } }, none));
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

    try std.testing.expectEqual(back, matchOne(&bindings, escape, &.{}));
    try std.testing.expectEqual(close, matchOne(&bindings, escape, &.{menu}));
    try std.testing.expectEqual(close, matchOne(&bindings, escape, &.{ menu, dialog }));
    try std.testing.expectEqual(cancel, matchOne(&bindings, escape, &.{ dialog, menu }));
    // A context on the path that binds nothing for this key is passed over.
    try std.testing.expectEqual(cancel, matchOne(&bindings, escape, &.{ .named("list"), dialog }));
    try std.testing.expectEqual(back, matchOne(&bindings, escape, &.{.named("list")}));
    // A binding in a context that is not on the path does not apply.
    try std.testing.expectEqual(null, matchOne(&bindings, .{ .key = .enter }, &.{menu}));
    // An element with no key context does not bring `.none` further in.
    try std.testing.expectEqual(close, matchOne(&bindings, escape, &.{ .none, menu }));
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
    try std.testing.expectEqual(second, matchOne(&bindings, pressed, &.{menu}));

    // An app's bindings come after the defaults and override them.
    const app = default_keymap ++ keymap(.{.{ "ctrl+c", first }});
    try std.testing.expectEqual(first, matchOne(&app, pressed, &.{}));
    // Order decides only inside one context: the menu still wins.
    const both = keymap(.{.{ "ctrl+c", second, "menu" }}) ++ app;
    try std.testing.expectEqual(second, matchOne(&both, pressed, &.{menu}));
}

test "a binding to none takes a key back from the contexts outside its own" {
    const field: Tape.Id = .named("field");
    const toggle: Tape.Id = .named("toggle");
    const bindings = default_keymap ++ keymap(.{
        .{ "space", .none, "field" },
        .{ "space", actions.activate, "toggle" },
    });
    const space: Keystroke = .{ .key = .space };
    try std.testing.expectEqual(actions.activate, matchOne(&bindings, space, &.{}));
    try std.testing.expectEqual(null, matchOne(&bindings, space, &.{field}));
    // The other keys of the context outside keep their bindings.
    try std.testing.expectEqual(actions.activate, matchOne(&bindings, .{ .key = .enter }, &.{field}));
    // A context further in binds the key again.
    try std.testing.expectEqual(actions.activate, matchOne(&bindings, space, &.{ toggle, field }));
    try std.testing.expectEqual(null, matchOne(&bindings, space, &.{ field, toggle }));
}

const testing = std.testing;
const comment: Action = .named("test.comment");
const kill: Action = .named("test.kill");

fn keys(comptime text: []const u8) []const Keystroke {
    const binding = comptime keymap(.{.{ text, Action.none }})[0];
    return comptime chord: {
        var all: [binding.len()]Keystroke = undefined;
        for (&all, 0..) |*each, i| each.* = binding.at(i);
        const kept = all;
        break :chord &kept;
    };
}

test "a chord waits after its first keystroke and resolves at its last" {
    const bindings = default_keymap ++ keymap(.{
        .{ "ctrl+k ctrl+c", comment },
        .{ "ctrl+k ctrl+k ctrl+k ctrl+k", kill },
    });
    const pending = resolve(&bindings, keys("ctrl+k"), .{});
    try testing.expect(pending.is_pending);
    try testing.expectEqual(null, pending.binding);

    const done = resolve(&bindings, keys("ctrl+k ctrl+c"), .{});
    try testing.expect(!done.is_pending);
    try testing.expectEqual(comment, done.binding.?.action);

    try testing.expect(resolve(&bindings, keys("ctrl+k ctrl+k ctrl+k"), .{}).is_pending);
    try testing.expectEqual(kill, resolve(&bindings, keys("ctrl+k ctrl+k ctrl+k ctrl+k"), .{}).binding.?.action);
    // A keystroke that no binding goes on with ends the chord.
    const broken = resolve(&bindings, keys("ctrl+k x"), .{});
    try testing.expect(!broken.is_pending);
    try testing.expectEqual(null, broken.binding);
}

test "a chord that a later binding of its first keystroke shadows does not wait" {
    const longer_first = keymap(.{
        .{ "ctrl+k ctrl+c", comment },
        .{ "ctrl+k", kill },
    });
    const shadowed = resolve(&longer_first, keys("ctrl+k"), .{});
    try testing.expect(!shadowed.is_pending);
    try testing.expectEqual(kill, shadowed.binding.?.action);

    // A chord after the short binding waits, and the short one is what its
    // timeout falls back to.
    const shorter_first = keymap(.{
        .{ "ctrl+k", kill },
        .{ "ctrl+k ctrl+c", comment },
    });
    const waits = resolve(&shorter_first, keys("ctrl+k"), .{});
    try testing.expect(waits.is_pending);
    try testing.expectEqual(kill, waits.binding.?.action);
}

test "a chord applies only where its context is on the focus path" {
    const editor: Tape.Id = .named("editor");
    const bindings = keymap(.{.{ "ctrl+k ctrl+c", comment, "editor" }});
    try testing.expect(!resolve(&bindings, keys("ctrl+k"), .{}).is_pending);
    try testing.expect(resolve(&bindings, keys("ctrl+k"), .{ .ids = &.{editor} }).is_pending);
}

test "a binding takes a predicate, and the deepest level it holds at wins" {
    const pane_actions = struct {
        const close: Action = .named("test.close");
        const back: Action = .named("test.back");
    };
    const close = pane_actions.close;
    const back = pane_actions.back;
    const bindings = keymap(.{
        .{ "escape", close, "pane > editor" },
        .{ "escape", back, "workspace && !modal" },
    });
    const escape: Keystroke = .{ .key = .escape };
    const workspace: Tape.Id = .named("workspace");
    const pane: Tape.Id = .named("pane");
    const editor: Tape.Id = .named("editor");
    const modal: Tape.Id = .named("modal");
    try testing.expectEqual(close, resolve(&bindings, &.{escape}, .{ .ids = &.{ workspace, pane, editor } }).binding.?.action);
    try testing.expectEqual(back, resolve(&bindings, &.{escape}, .{ .ids = &.{ workspace, editor } }).binding.?.action);
    try testing.expectEqual(null, resolve(&bindings, &.{escape}, .{ .ids = &.{ workspace, modal } }).binding);
    try testing.expectEqual(Tape.Id.none, bindings[0].context);
    try testing.expectEqual(Tape.Id.named("menu"), keymap(.{.{ "escape", close, "menu" }})[0].context);
}

test "a binding gives an action type its data" {
    const GoToLine = struct {
        pub const action_name = "test.go_to_line";
        line: u32 = 1,
        text: []const u8 = "",
    };
    const bindings = keymap(.{
        .{ "ctrl+g", GoToLine },
        .{ "ctrl+shift+g", GoToLine{ .line = 40, .text = "end" } },
    });
    try testing.expectEqual(Action.of(GoToLine), bindings[0].action);
    try testing.expectEqual(1, std.mem.bytesToValue(GoToLine, bindings[0].data).line);
    const given = std.mem.bytesToValue(GoToLine, bindings[1].data);
    try testing.expectEqual(40, given.line);
    try testing.expectEqualStrings("end", given.text);
    try testing.expectEqual(0, keymap(.{.{ "ctrl+s", Action.named("test.save") }})[0].data.len);
}

test Shortcut {
    const bindings = keymap(.{ .{ "ctrl+k ctrl+[", comment }, .{ "ctrl+shift+p", kill } });
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("Ctrl+K Ctrl+[", try std.mem.print(&buffer, "{f}", .{Shortcut{ .binding = &bindings[0], .layout = &Layout.us_sample }}));
    try testing.expectEqualStrings("Ctrl+K Ctrl+Ü", try std.mem.print(&buffer, "{f}", .{Shortcut{ .binding = &bindings[0], .layout = &Layout.german_sample }}));
    try testing.expectEqualStrings("Ctrl+Л Ctrl+Х", try std.mem.print(&buffer, "{f}", .{Shortcut{ .binding = &bindings[0], .layout = &Layout.russian_sample }}));
    try testing.expectEqualStrings("Ctrl+Shift+P", try std.mem.print(&buffer, "{f}", .{Shortcut{ .binding = &bindings[1], .layout = &Layout.empty }}));
}
