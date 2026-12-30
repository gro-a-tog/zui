//! A text field and a text area. The author keeps the text, a
//! `std.ArrayList(u8)`, and the caret and selection, a `zui.edit.Field`, and
//! hands both to `Ui.textField` or `Ui.textArea` each render. A window adds
//! the editing keys to its own: `zui.input.default_keymap ++ zui.field.keymap`,
//! and `area_keymap` for an area.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const desktop = @import("desktop.zig");
const Model = @import("edit/Field.zig");
const grapheme = @import("edit/grapheme.zig");
const Rows = @import("edit/Rows.zig");
const utf8 = @import("edit/utf8.zig");
const word = @import("edit/word.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const inherit = @import("inherit.zig");
const Keyboard = @import("Keyboard.zig");
const layout = @import("layout.zig");
const css_flows = @import("layout/flows.zig");
const input = @import("input.zig");
const Pointer = @import("Pointer.zig");
const scene = @import("scene.zig");
const style = @import("style.zig");
const line_height = @import("style/line_height.zig");
const Tape = @import("Tape.zig");
const TextInput = @import("TextInput.zig");
const text = @import("text.zig");
const bidi = @import("text/bidi.zig");
const caret = @import("text/caret.zig");
const LineCache = @import("text/LineCache.zig");
const wrap = @import("text/wrap.zig");
const Styles = @import("css/cascade/Styles.zig");
const SheetLook = @import("css/cascade/Look.zig");
const pseudo_cascade = @import("css/cascade/typographic.zig");
const tree = @import("css/tree.zig");
const text_element = @import("text/element.zig");
const Ui = @import("Ui.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");
const Color = geometry.Color;
const Point = geometry.Point;
const ViewRows = std.MultiArrayList(view.Record);

/// The name of the key context a field declares.
const context_name = "zui.field";

/// The key context of every text field, which the bindings of `keymap`
/// name.
pub const context: Tape.Id = .named(context_name);

/// The name of the key context a text area declares.
const area_context_name = "zui.text_area";

/// The key context of every text area, which the bindings of `area_keymap`
/// name.
pub const area_context: Tape.Id = .named(area_context_name);

/// Whether `id` is the key context of a text field, of one line or of
/// several.
pub fn isContext(id: Tape.Id) bool {
    return id == context or id == area_context or std.mem.findScalar(Tape.Id, &turned_contexts, id) != null;
}

/// How the lines of a field lie that run up or down the screen, which its
/// key context sets as the value of `lines` beside its name.
const Turned = enum {
    /// They run down and follow each other leftward.
    leftward,
    /// They run down and follow each other rightward.
    rightward,
    /// They run up and follow each other rightward.
    upward,

    fn of(mode: style.WritingMode) ?Turned {
        return switch (mode) {
            .horizontal_tb => null,
            .vertical_rl, .sideways_rl => .leftward,
            .vertical_lr => .rightward,
            .sideways_lr => .upward,
        };
    }

    fn contextOf(turned: Turned, is_area: bool) input.Context {
        return switch (turned) {
            inline else => |tag| if (is_area) .init(area_context_name ++ " lines=" ++ @tagName(tag)) else .init(context_name ++ " lines=" ++ @tagName(tag)),
        };
    }
};

/// The key contexts of the fields whose lines run up or down.
const turned_contexts = ids: {
    @setEvalBranchQuota(10_000);
    var ids: [2 * std.enums.values(Turned).len]Tape.Id = undefined;
    for (std.enums.values(Turned), 0..) |turned, i| {
        ids[2 * i] = turned.contextOf(false).id();
        ids[2 * i + 1] = turned.contextOf(true).id();
    }
    break :ids ids;
};

/// The actions a text field takes, which a keymap binds in `context`, and
/// a text area, in `area_context`.
pub const actions = struct {
    /// Moves the caret by `motion` and selects nothing.
    pub fn move(comptime motion: Model.Motion) input.Action {
        return comptime .named(context_name ++ ".move_" ++ @tagName(motion));
    }

    /// Moves the caret by `motion` and keeps the anchor, which selects the
    /// text between them.
    pub fn select(comptime motion: Model.Motion) input.Action {
        return comptime .named(context_name ++ ".select_" ++ @tagName(motion));
    }

    /// Deletes the selection, or with nothing selected, the text between the
    /// caret and where `motion` would move it.
    pub fn delete(comptime motion: Model.Motion) input.Action {
        return comptime .named(context_name ++ ".delete_" ++ @tagName(motion));
    }

    /// Moves the caret of a text area one drawn row up or down, to the
    /// place nearest the column it had when a run of such moves began, and
    /// selects nothing. From the first row it goes up to the start of the
    /// text, and from the last down to its end.
    pub fn moveRow(comptime direction: Rows.Direction) input.Action {
        return comptime .named(context_name ++ ".move_" ++ @tagName(direction));
    }

    /// Moves the caret of a text area as `moveRow` does and keeps the
    /// anchor.
    pub fn selectRow(comptime direction: Rows.Direction) input.Action {
        return comptime .named(context_name ++ ".select_" ++ @tagName(direction));
    }

    pub const select_all: input.Action = .named(context_name ++ ".select_all");
    /// What `Result.submitted` reports.
    pub const submit: input.Action = .named(context_name ++ ".submit");
    /// Breaks the line of a text area at the caret, with a line feed in
    /// place of the selection.
    pub const break_line: input.Action = .named(context_name ++ ".break_line");
};

/// The editing keys of the text fields of GTK and Qt, bound in `context`.
/// The clipboard's keys are bound here too, so that a field keeps them in a
/// window whose own bindings give them other work. In a field whose lines run
/// down the screen, the up and down arrows go along them.
pub const keymap = editingKeys(context_name) ++ turnedKeys(context_name) ++ input.keymap(.{
    .{ "enter", actions.submit, context_name },
    .{ "space", .none, context_name },
});

/// The editing keys of a text area, bound in `area_context`: those of
/// `keymap`, and the up and down arrows by drawn rows. Enter is bound to
/// nothing here, since a chat sends on it and a form breaks the line:
/// `enter_sends` and `enter_breaks` bind it either way. Where the lines run
/// down the screen, up and down go along them and left and right across.
pub const area_keymap = editingKeys(area_context_name) ++ input.keymap(.{
    .{ "up", actions.moveRow(.up), area_context_name },
    .{ "down", actions.moveRow(.down), area_context_name },
    .{ "shift+up", actions.selectRow(.up), area_context_name },
    .{ "shift+down", actions.selectRow(.down), area_context_name },
    .{ "space", .none, area_context_name },
}) ++ turnedKeys(area_context_name);

/// Enter submits a text area and shift with Enter breaks its line, as a
/// chat's composer does.
pub const enter_sends = input.keymap(.{
    .{ "enter", actions.submit, area_context_name },
    .{ "shift+enter", actions.break_line, area_context_name },
});

/// Enter breaks the line of a text area and ctrl with Enter submits it, as
/// a form's does.
pub const enter_breaks = input.keymap(.{
    .{ "enter", actions.break_line, area_context_name },
    .{ "shift+enter", actions.break_line, area_context_name },
    .{ "ctrl+enter", actions.submit, area_context_name },
});

/// The keys that edit a field of one line or of several, bound in the key
/// context named `where`.
fn editingKeys(comptime where: []const u8) [editing_key_count]input.Binding {
    return input.keymap(.{
        .{ "left", actions.move(.backward), where },
        .{ "right", actions.move(.forward), where },
        .{ "ctrl+left", actions.move(.word_backward), where },
        .{ "ctrl+right", actions.move(.word_forward), where },
        .{ "home", actions.move(.line_start), where },
        .{ "end", actions.move(.line_end), where },
        .{ "ctrl+home", actions.move(.text_start), where },
        .{ "ctrl+end", actions.move(.text_end), where },
        .{ "shift+left", actions.select(.backward), where },
        .{ "shift+right", actions.select(.forward), where },
        .{ "ctrl+shift+left", actions.select(.word_backward), where },
        .{ "ctrl+shift+right", actions.select(.word_forward), where },
        .{ "shift+home", actions.select(.line_start), where },
        .{ "shift+end", actions.select(.line_end), where },
        .{ "ctrl+shift+home", actions.select(.text_start), where },
        .{ "ctrl+shift+end", actions.select(.text_end), where },
        .{ "backspace", actions.delete(.backward), where },
        .{ "shift+backspace", actions.delete(.backward), where },
        .{ "delete", actions.delete(.forward), where },
        .{ "ctrl+backspace", actions.delete(.word_backward), where },
        .{ "ctrl+delete", actions.delete(.word_forward), where },
        .{ "ctrl+a", actions.select_all, where },
        // Of two bindings of one action, a shortcut shows the later, so the
        // usual keys come last.
        .{ "ctrl+insert", input.actions.copy, where },
        .{ "ctrl+c", input.actions.copy, where },
        .{ "shift+delete", input.actions.cut, where },
        .{ "ctrl+x", input.actions.cut, where },
        .{ "shift+insert", input.actions.paste, where },
        .{ "ctrl+v", input.actions.paste, where },
        .{ "ctrl+shift+v", input.actions.paste_text, where },
    });
}

const editing_key_count = 29;

/// The arrow keys of a field whose lines run up or down, over those that
/// `editingKeys` binds in the key context named `where`.
fn turnedKeys(comptime where: []const u8) [turned_key_count * std.enums.values(Turned).len]input.Binding {
    return comptime keys: {
        var keys: [turned_key_count * std.enums.values(Turned).len]input.Binding = undefined;
        for (std.enums.values(Turned), 0..) |turned, i| keys[turned_key_count * i ..][0..turned_key_count].* = arrowKeys(where, turned);
        break :keys keys;
    };
}

fn arrowKeys(comptime where: []const u8, comptime turned: Turned) [turned_key_count]input.Binding {
    const when = where ++ " && lines == " ++ @tagName(turned);
    const up, const down, const word_up, const word_down = if (turned == .upward)
        .{ .forward, .backward, .word_forward, .word_backward }
    else
        .{ .backward, .forward, .word_backward, .word_forward };
    const left: Rows.Direction, const right: Rows.Direction = if (turned == .leftward) .{ .down, .up } else .{ .up, .down };
    // A field of one line has no other to go to.
    const is_area = comptime std.mem.eql(u8, where, area_context_name);
    return input.keymap(.{
        .{ "up", actions.move(up), when },
        .{ "down", actions.move(down), when },
        .{ "ctrl+up", actions.move(word_up), when },
        .{ "ctrl+down", actions.move(word_down), when },
        .{ "shift+up", actions.select(up), when },
        .{ "shift+down", actions.select(down), when },
        .{ "ctrl+shift+up", actions.select(word_up), when },
        .{ "ctrl+shift+down", actions.select(word_down), when },
        .{ "left", if (is_area) actions.moveRow(left) else .none, when },
        .{ "right", if (is_area) actions.moveRow(right) else .none, when },
        .{ "shift+left", if (is_area) actions.selectRow(left) else .none, when },
        .{ "shift+right", if (is_area) actions.selectRow(right) else .none, when },
    });
}

const turned_key_count = 12;

/// How a field looks. The defaults suit a light page. In a window with a
/// sheet, `Look{}` comes as the rules of `sheet_look`, under every rule of
/// the program's, and a field of a look that differs from `Look{}` is the
/// field's own, over the sheet's normal rules. The placeholder, the
/// selection and the caret take a sheet's `::placeholder`, `::selection`
/// and `caret-color`.
pub const Look = struct {
    font: text.Font = .{},
    /// The font size in logical pixels.
    size: f32 = 14,
    color: Color = .rgb(0x18181b),
    /// The color of the placeholder, which shows while the text is empty.
    placeholder: Color = .rgb(0x71717a),
    background: Color = .rgb(0xffffff),
    border: Color = .rgb(0xa1a1aa),
    /// The color of the border while the field has the focus.
    focus_border: Color = .rgb(0x2563eb),
    border_width: f32 = 1,
    radius: f32 = 4,
    /// The room between the border and the text.
    padding: geometry.Edges = .symmetric(8, 6),
    /// What the selected text stands on while the field has the focus.
    selection: Color = .rgb(0xbfdbfe),
    caret: Color = .rgb(0x18181b),
    caret_width: f32 = 1,
    blink: Blink = .{},
};

/// How the caret of a focused field blinks: shown for half of each cycle and
/// hidden for the other half, from the moment the field gains the focus or
/// an event reaches it, until `timeout_ms` after that, when it stays shown.
/// The defaults are GNOME's `cursor-blink-time` and `cursor-blink-timeout`,
/// and the even split is Qt's. A cycle under 2 ms never hides the caret. The
/// times are in milliseconds, since an `Io.Duration` would make the window
/// 16-byte aligned.
pub const Blink = struct {
    cycle_ms: u32 = 1200,
    timeout_ms: u32 = 10_000,

    /// A caret that never blinks.
    pub const steady: Blink = .{ .cycle_ms = 0 };

    /// Whether the caret shows `elapsed` nanoseconds after it started to
    /// blink.
    pub fn isShownAfter(blink: Blink, elapsed: i64) bool {
        const half = blink.halfCycle() orelse return true;
        if (elapsed < 0 or elapsed >= blink.timeout()) return true;
        return @mod(@divFloor(elapsed, half), 2) == 0;
    }

    /// How long after it started to blink the caret next shows or hides,
    /// once `elapsed` nanoseconds have passed, in nanoseconds. Null when it
    /// shows from then on.
    pub fn nextChangeAfter(blink: Blink, elapsed: i64) ?i64 {
        const half = blink.halfCycle() orelse return null;
        const end = blink.timeout();
        if (elapsed >= end) return null;
        const next = (@divFloor(elapsed, half) + 1) * half;
        if (next < end) return next;
        // A caret hidden when the blinking stops shows again then.
        return if (blink.isShownAfter(elapsed)) null else end;
    }

    fn halfCycle(blink: Blink) ?i64 {
        if (blink.cycle_ms < 2) return null;
        return @as(i64, blink.cycle_ms / 2) * std.time.ns_per_ms;
    }

    fn timeout(blink: Blink) i64 {
        return @as(i64, blink.timeout_ms) * std.time.ns_per_ms;
    }
};

/// What `Ui.textField` takes beside the field's id and model.
pub const Options = struct {
    /// The text the field shows and edits, which the author owns.
    text: *std.ArrayList(u8),
    /// What the text grows with.
    gpa: Allocator,
    /// What the field shows while its text is empty.
    placeholder: []const u8 = "",
    width: style.Sizing = .fill,
    look: Look = .{},
    /// The classes a sheet styles the field's box by.
    classes: []const Tape.Class = &.{},
    /// Whether the field must not be left empty, which makes an empty
    /// field invalid, as HTML's `required` does.
    required: bool = false,
    /// Whether the author finds the text invalid, as HTML's
    /// `setCustomValidity` makes a field.
    invalid: bool = false,
    /// What a paste from the clipboard may bring. Text goes into the
    /// field. A picture or files, which the paste brings in place of text
    /// when the clipboard has them, go to the author in the `Result`.
    pastes: desktop.Contents = .initOne(.text),
    /// Whether the field hides what it holds, as HTML's `<input type=password>`
    /// does: each grapheme cluster shows as one `secret_mask`. Copy and cut give
    /// the clipboard nothing, a selection goes on no primary selection, and the
    /// word keys and a double click reach the ends of the text, since a word's
    /// end would tell where a space stands. The bytes an edit takes out of
    /// `text` are zeroed; the author zeroes `text` before it frees it.
    is_secret: bool = false,
};

/// What a field that hides its text shows for each grapheme cluster:
/// U+2022 BULLET, which WebKit draws for `-webkit-text-security: disc`.
pub const secret_mask = "\u{2022}";

/// What `Ui.textArea` takes beside the area's id and model: what `Options`
/// has, and how high the area is.
pub const AreaOptions = struct {
    /// The text the area shows and edits, which the author owns. Its lines
    /// end in a line feed.
    text: *std.ArrayList(u8),
    /// What the text grows with.
    gpa: Allocator,
    /// What the area shows while its text is empty.
    placeholder: []const u8 = "",
    width: style.Sizing = .fill,
    look: Look = .{},
    /// The classes a sheet styles the area's box by.
    classes: []const Tape.Class = &.{},
    required: bool = false,
    invalid: bool = false,
    /// What a paste from the clipboard may bring, as `Options.pastes`
    /// says.
    pastes: desktop.Contents = .initOne(.text),
    /// What a tool that reads the window, such as a screen reader, calls
    /// the area. Null takes the placeholder. The area reads as a text
    /// input by that name, with its text as the label inside it.
    name: ?[]const u8 = null,
    /// How many rows of text the area shows.
    rows: Span = .{},
    /// The distance from one baseline to the next, as `style.Text` takes it. An
    /// area sizes itself in rows before a font is at hand, so with
    /// `style.line_height.normal` it is as high as its text and never scrolls.
    line_height: f32 = 20,

    /// The fewest rows an area is high, and the most it grows to before
    /// its text scrolls.
    pub const Span = struct {
        least: u32 = 1,
        most: u32 = 6,
    };

    /// The part of the options a field of one line has too.
    fn shared(options: AreaOptions) Options {
        return .{
            .text = options.text,
            .gpa = options.gpa,
            .placeholder = options.placeholder,
            .width = options.width,
            .look = options.look,
            .classes = options.classes,
            .required = options.required,
            .invalid = options.invalid,
            .pastes = options.pastes,
        };
    }
};

/// What an area has that a field of one line has none of: how high it is,
/// in logical pixels, and its name.
const Shape = struct {
    line_height: f32,
    least: f32,
    most: f32,
    name: ?[]const u8,

    fn of(options: AreaOptions) Shape {
        const name = options.name orelse if (options.placeholder.len != 0) options.placeholder else null;
        const distance = line_height.of(options.line_height, options.look.size);
        if (distance <= 0) return .{ .line_height = options.line_height, .least = 0, .most = std.math.inf(f32), .name = name };
        const least = @max(options.rows.least, 1);
        return .{
            .name = name,
            .line_height = options.line_height,
            .least = distance * @as(f32, @floatFromInt(least)),
            .most = distance * @as(f32, @floatFromInt(@max(options.rows.most, least))),
        };
    }
};

/// What happened to a field in the pass that declared it, and the
/// element that takes its focus. Every field but `node` is false or null
/// when the body runs to render.
pub const Result = struct {
    /// The field's box, which takes the keyboard's focus, in either pass.
    /// `Ui.focus`, `Ui.isFocused`, `Ui.tabIndex` and `Ui.describe` take it as
    /// they take any element.
    node: Tape.Node = .root,
    /// The text changed.
    changed: bool = false,
    /// Enter was pressed while the field had the focus.
    submitted: bool = false,
    /// The picture a paste brought, where `Options.pastes` takes one. The
    /// bytes are good while the body runs.
    picture: ?desktop.Picture = null,
    /// The files a paste brought, where `Options.pastes` takes them. The
    /// paths are good while the body runs.
    files: ?desktop.Paths = null,
};

/// What zui keeps for one field, by the key of its element.
pub const State = struct {
    /// The view that declared the field, its key, and its `renders` then.
    /// A view that rendered since without declaring the field dropped it.
    view: u32,
    view_key: Tape.Key,
    renders: u32,
    /// The field's elements in that view's tape. The selection is
    /// `selection_slots` elements side by side, from `selection`.
    box: u32,
    area: u32,
    selection: u32,
    selection_slots: u32,
    text: u32,
    underline: u32,
    caret: u32,
    /// The caret and the selection as the model had them, in offsets of the
    /// text the field shows.
    caret_offset: usize,
    selected: Model.Range,
    /// What an input method composes, in the text the field shows, where
    /// the author's text has nothing. Empty while it composes nothing.
    composed: Model.Range,
    /// The input method hides the caret while it composes.
    hides_caret: bool,
    caret_width: f32,
    /// What the caret and a selection paint while they show, where a sheet
    /// gives neither a `caret-color` nor an `accent-color`
    /// (`colorsOf`).
    caret_color: Color,
    selection_color: Color,
    /// The text's color, which `currentcolor` in a sheet's `caret-color`
    /// or `accent-color` names.
    text_color: Color,
    blink: Blink,
    /// The text is empty and the placeholder shows.
    is_placeholder: bool,
    /// The field hides its text, so that its offsets count bullets, one
    /// for each grapheme cluster of the author's text (`Options.is_secret`).
    is_secret: bool = false,
    /// What the selection paints by the field's `Look`, which a sheet's
    /// `::selection` stands over in `selection_color`.
    look_selection_color: Color = .transparent,
    /// The color its `Look` gives the placeholder.
    look_placeholder_color: Color = .transparent,
    /// The color a sheet gives the field's text, where it is not the
    /// look's, which the caret and a composition's underline then take, as
    /// CSS's `caret-color: auto` is `currentcolor` (`followSheet`).
    sheet_color: ?Color = null,
    /// Whether the field had the focus when its body last ran, and whether
    /// the user has left it since or submitted it: HTML's user validity,
    /// which `:user-valid` and `:user-invalid` read. Only a field that is
    /// required or invalid keeps them, since keeping them runs its body
    /// when the focus comes and goes.
    had_focus: bool = false,
    is_interacted: bool = false,
    /// How far the text is scrolled to the left of where it aligns, in
    /// logical pixels.
    scroll: f32 = 0,
    /// Where the text's origin aligns from the left of the clip, unscrolled:
    /// 0, or less than the clip's width in a field that reads right to left.
    aligned: f32 = 0,
    /// Where the caret was drawn, from the text's origin.
    caret_x: f32 = 0,
    /// The text read right to left when it was last placed.
    is_rtl: bool = false,
    /// The writing mode of the lines when they were last placed. The lengths
    /// kept here are along them and across them.
    mode: style.WritingMode = .horizontal_tb,
    /// Where a caret can stand, as the last layout shaped the text, in
    /// logical pixels from the text's origin, the shaped clusters, and the
    /// stretches of the line the selection covers.
    edges: std.ArrayList(caret.Edge) = .empty,
    clusters: std.ArrayList(caret.Cluster) = .empty,
    spans: std.ArrayList(caret.Span) = .empty,
    /// What a field of several lines keeps beyond these, or null for a
    /// field of one line, which carries none of it.
    lines: ?*Area = null,

    /// The offset in the author's text, `bytes`, of `offset` in the text
    /// the field shows. An offset inside a composition stands where the
    /// composition does.
    fn authorOffset(state: *const State, bytes: []const u8, offset: usize) usize {
        const composed = state.composed;
        const shown = if (offset <= composed.start) offset else if (offset < composed.end) composed.start else offset - composed.len();
        return if (state.is_secret) secret.authorOffset(bytes, shown) else shown;
    }

    /// Whether a part of the author's text is selected, and not of what an
    /// input method composes.
    fn hasSelection(state: *const State) bool {
        return state.selected.len() != 0 and state.composed.len() == 0;
    }

    fn deinit(state: *State, gpa: Allocator) void {
        state.edges.deinit(gpa);
        state.clusters.deinit(gpa);
        state.spans.deinit(gpa);
        if (state.lines) |area| {
            area.deinit(gpa);
            gpa.destroy(area);
        }
        state.* = undefined;
    }
};

/// What zui keeps for a field of several lines beyond a `State`: the rows
/// its text was last drawn on, and what a caret needs to know between two
/// events that an offset does not say.
const Area = struct {
    rows: Rows = .empty,
    /// Room that `placeArea` works in, which keeps its capacity: the
    /// glyphs of one row where they stand on it, the places they give, and
    /// what puts a row of mixed directions in visual order.
    glyphs: std.ArrayList(text.ShapedGlyph) = .empty,
    edges: std.ArrayList(caret.Edge) = .empty,
    levels: std.ArrayList(bidi.Level) = .empty,
    xs: std.ArrayList(f32) = .empty,
    advances: std.ArrayList(f32) = .empty,
    /// How far from the left of the rows a run of moves up and down keeps
    /// the caret, or null when the last event was no such move.
    goal: ?f32 = null,
    /// Whether the caret stands at the end of the row that wrapping cut at
    /// its offset, and not at the start of the next.
    is_upstream: bool = false,
    /// The caret the rows were last scrolled to show, so that a wheel may
    /// scroll it out of view until it moves.
    revealed: ?Revealed = null,
    /// How far the rows reached past the area when they were last placed, in
    /// logical pixels, from which rows that follow each other leftward count
    /// how far they are scrolled.
    overflow: f32 = 0,

    const Revealed = struct {
        offset: usize,
        len: usize,
        is_upstream: bool,
    };

    fn deinit(area: *Area, gpa: Allocator) void {
        area.rows.deinit(gpa);
        area.glyphs.deinit(gpa);
        area.edges.deinit(gpa);
        area.levels.deinit(gpa);
        area.xs.deinit(gpa);
        area.advances.deinit(gpa);
        area.* = undefined;
    }

    /// Where the caret at `offset` of the text the area shows stands.
    fn placeOf(area: *const Area, offset: usize) Rows.Place {
        return .{ .offset = @intCast(offset), .affinity = if (area.is_upstream) .upstream else .downstream };
    }
};

/// The fields of one window.
pub const Store = struct {
    states: std.array_hash_map.Auto(Tape.Key, State) = .empty,
    /// The field whose caret blinks, which is the focused field as
    /// `showFocus` last saw it.
    blinking: ?Tape.Key = null,
    /// When that caret started to blink, in nanoseconds of the window's
    /// clock. An `Io.Timestamp` would make the window 16-byte aligned.
    blink_start: i64 = 0,
    /// Where the drag of text under way would drop it, which the caret of
    /// that field shows.
    drop: ?Drop = null,

    pub const empty: Store = .{};

    pub const Drop = struct {
        field: Tape.Key,
        /// In the text the field shows.
        place: Rows.Place,
    };

    pub fn deinit(store: *Store, gpa: Allocator) void {
        for (store.states.values()) |*state| state.deinit(gpa);
        store.states.deinit(gpa);
        store.* = undefined;
    }
};

/// Declares a field and reacts to the event the body runs for. `Ui`
/// documents it as `textField`.
pub fn declare(ui: *Ui, id: Tape.Id, model: *Model, options: Options) Result {
    return declareWith(ui, id, model, options, null);
}

/// Declares a field of several lines and reacts to the event the body runs
/// for. `Ui` documents it as `textArea`.
pub fn declareArea(ui: *Ui, id: Tape.Id, model: *Model, options: AreaOptions) Result {
    return declareWith(ui, id, model, options.shared(), .of(options));
}

fn declareWith(ui: *Ui, id: Tape.Id, model: *Model, options: Options, shape: ?Shape) Result {
    const look = options.look;
    const is_plain = !sheet_look.offer(ui);
    var box_style: style.Box = if (is_plain) plainBox(look) else ownBox(look);
    box_style.id = id;
    if (!is_plain) box_style.tag = if (shape != null) tags.textarea else tags.input;
    box_style.classes = options.classes;
    box_style.direction = .row;
    box_style.width = options.width;
    box_style.clickable = true;
    box_style.draggable = true;
    box_style.cursor = .text;
    box_style.focusable = true;
    box_style.key_context = if (shape != null) area_context else context;
    const box = ui.open(box_style);
    defer ui.close(box);
    if (ui.err != null) return .{ .node = box };
    // Under a sheet the text takes what the box hands down: the sheet's
    // look, the program's rules over it, and over both what the field's
    // `Look` sets apart from zui's own.
    if (!is_plain) {
        if (ownText(look)) |own| ui.styleText(own);
    } else if (shape != null and ui.inherited().spacing == .none) ui.styleText(.{ .spacing = &area_spacing });
    // A tool reads the area as a text input and its text as the label
    // inside it. `accessibility.Description` has no caret, no selection and
    // no word for several lines, so the area says none of them.
    if (shape) |area| ui.describe(box, .{ .role = .text_input, .name = area.name });
    if (options.is_secret) secret.describe(ui, box, options);
    var result: Result = if (ui.mode == .event) react(ui, box, model, options, shape != null) else .{};
    result.node = box;

    const bytes = options.text.items;
    const composing = ui.preedit(box);
    const shown: Shown = if (options.is_secret) secret.shownOf(model.*, bytes, composing) else .of(model.*, bytes, composing);
    const is_placeholder = bytes.len == 0 and composing == null;
    const validity = validityOf(ui, box, options, result, is_placeholder);
    // An area's rows scroll in the box that clips them, which a wheel moves
    // with no body run, once they are more than the most it grows to.
    const area = ui.open(if (shape) |rows| .{
        .direction = .row,
        .width = .{ .percent = 1 },
        .height = .{ .fit = .{ .min = rows.least, .max = rows.most } },
        .scroll = .vertical,
    } else .{ .direction = .row, .width = .{ .percent = 1 }, .clip = true });
    // The focus look of the selection and the caret is never theirs to
    // show, since neither takes the focus, but it gives each a record that
    // `showFocus` rewrites.
    const selected: Model.Range = if (is_placeholder) .{ .start = 0, .end = 0 } else shown.selected;
    const kept = ui.core.text_fields.states.getPtr(ui.nodes.items(.key)[@backingInt(box)]);
    const is_rtl = if (kept) |state| state.is_rtl else false;
    // Bullets never change the direction of a line.
    const slots = if (shape != null) areaSelectionSlots(is_rtl, bytes, composing, selected) else if (options.is_secret) selectionSlots(is_rtl, "", null, selected) else selectionSlots(is_rtl, bytes, composing, selected);
    const selection: u32 = @intCast(ui.nodes.len);
    for (0..slots) |_| ui.close(ui.open(.{
        .width = .{ .fixed = 0 },
        .height = .{ .fixed = 0 },
        .focus = .{ .background = look.selection },
    }));
    const text_node: u32 = @intCast(ui.nodes.len);
    // A field shows its text on one row, which scrolls sideways, and an
    // area on as many rows as its width cuts it into. Either is as wide as
    // the clip, so that a parent that fits its content does not grow with
    // what is typed.
    const font: ?text.Font = if (is_plain) look.font else null;
    const size: ?f32 = if (is_plain) look.size else null;
    const color: ?Color = if (is_placeholder) look.placeholder else if (is_plain) look.color else null;
    const text_look: style.Text = if (shape) |rows| .{
        .font = font,
        .size = size,
        .line_height = rows.line_height,
        .color = color,
        .wrap = .words,
        .width = .fill,
    } else .{
        .font = font,
        .size = size,
        .color = color,
        .wrap = .none,
        .width = .fill,
    };
    if (options.is_secret and !is_placeholder) {
        ui.print("{f}", .{secret.Mask.of(bytes, composing)}, text_look);
    } else if (composing) |preedit| {
        const at = shown.composed.start;
        ui.print("{s}{s}{s}", .{ bytes[0..at], preedit.text, bytes[at..] }, text_look);
    } else {
        ui.write(if (is_placeholder) options.placeholder else bytes, text_look);
    }
    const underline = ui.open(.{
        .width = .{ .fixed = 0 },
        .height = .{ .fixed = 0 },
        .background = if (composing != null) look.color else .transparent,
    });
    ui.close(underline);
    const caret_node = ui.open(.{
        .width = .{ .fixed = 0 },
        .height = .{ .fixed = 0 },
        .focus = .{ .background = look.caret },
    });
    ui.close(caret_node);
    ui.close(area);
    if (ui.mode == .render and ui.err == null) keep(ui, shape != null, .{
        .view = ui.current,
        .view_key = ui.core.views.items(.key)[ui.current],
        .renders = ui.core.views.items(.renders)[ui.current],
        .box = @backingInt(box),
        .area = @backingInt(area),
        .selection = selection,
        .selection_slots = slots,
        .text = text_node,
        .underline = @backingInt(underline),
        .caret = @backingInt(caret_node),
        .caret_offset = shown.caret,
        .selected = selected,
        .composed = shown.composed,
        .hides_caret = shown.hides_caret,
        .caret_width = look.caret_width,
        .caret_color = look.caret,
        .selection_color = look.selection,
        .text_color = look.color,
        .blink = look.blink,
        .is_placeholder = is_placeholder,
        .is_secret = options.is_secret,
        .look_selection_color = look.selection,
        .look_placeholder_color = look.placeholder,
        .had_focus = validity.had_focus,
        .is_interacted = validity.is_interacted,
    });
    return result;
}

/// zui's own look of a field and an area, `Look{}` as rules of the user
/// agent origin, under every rule of the program's sheet. A field is an
/// `input` and an area a `textarea`, as in HTML, so a sheet styles them as a
/// page styles its own. A test holds this and the look without a sheet to
/// the same pixels.
pub const sheet_look: SheetLook = .{ .css =
    \\input, textarea { padding: 6px 8px; border: 1px solid #a1a1aa; border-radius: 4px; background-color: #ffffff; color: #18181b; font-family: sans-serif; font-size: 14px; font-weight: normal; font-style: normal }
    \\input:focus, textarea:focus { border-color: #2563eb }
    \\textarea { overflow-wrap: break-word }
};

/// What an area without a sheet hands to its text: a word wider than the
/// area breaks, as `sheet_look` has it.
const area_spacing: style.TextSpacing = .{ .wrapping = .{ .overflow_wrap = .break_word } };

/// The element types of a field and an area, which a field declares only
/// under a sheet, where selectors read them.
const tags = struct {
    const input: Tape.Tag = .named("input");
    const textarea: Tape.Tag = .named("textarea");
};

/// The box of a field in a window with no sheet: every field of `look`.
fn plainBox(look: Look) style.Box {
    return .{
        .padding = look.padding,
        .background = look.background,
        .border = .{ .widths = .all(look.border_width), .color = look.border },
        .radius = .all(look.radius),
        .focus = .{ .border_color = look.focus_border },
    };
}

/// The box of a field under a sheet: the fields of `look` that differ from
/// `Look{}`, which rank over every normal rule of the program's sheet. A
/// `Look` that keeps zui's own value of one leaves it to the sheet, since an
/// element cannot set a field to its default over a sheet's rule.
fn ownBox(look: Look) style.Box {
    const plain: Look = .{};
    var box: style.Box = .{};
    if (!std.meta.eql(look.padding, plain.padding)) box.padding = look.padding;
    if (!std.meta.eql(look.background, plain.background)) box.background = look.background;
    if (look.border_width != plain.border_width) box.border.widths = .all(look.border_width);
    if (!std.meta.eql(look.border, plain.border)) box.border.color = look.border;
    if (look.radius != plain.radius) box.radius = .all(look.radius);
    if (!std.meta.eql(look.focus_border, plain.focus_border)) box.focus = .{ .border_color = look.focus_border };
    return box;
}

/// What the text of a field under a sheet takes from `look` as the box's
/// own, over every normal rule of the sheet, as `ownBox` says: the font,
/// the size and the color that differ from `Look{}`'s. Null when none does,
/// and the box then hands down what the sheet gives it.
fn ownText(look: Look) ?style.Inherited {
    const plain: Look = .{};
    var own: style.Inherited = .{};
    if (!std.meta.eql(look.font, plain.font)) own.font = look.font;
    if (look.size != plain.size) own.size = look.size;
    if (!std.meta.eql(look.color, plain.color)) own.color = look.color;
    return if (std.meta.eql(own, style.Inherited{})) null else own;
}

/// What a field knows of its validity in this pass, and the states it
/// declares on its box for selectors to read: `:placeholder-shown`,
/// `:blank`, `:required`, `:invalid`, and `interacted` for `:user-valid` and
/// `:user-invalid` (HTML §the-input-element, Selectors 4 §input-pseudos).
const Validity = struct {
    had_focus: bool = false,
    is_interacted: bool = false,
};

fn validityOf(ui: *Ui, box: Ui.Node, options: Options, result: Result, is_empty: bool) Validity {
    const key = ui.nodes.items(.key)[@backingInt(box)];
    var validity: Validity = if (ui.core.text_fields.states.getPtr(key)) |kept| .{ .had_focus = kept.had_focus, .is_interacted = kept.is_interacted } else .{};
    const is_invalid = options.invalid or (options.required and is_empty);
    if (options.required or options.invalid) {
        // The user leaves the field, or submits it.
        if (ui.isFocused(box)) {
            validity.had_focus = true;
        } else if (validity.had_focus) {
            validity.is_interacted = true;
        }
        if (result.submitted) validity.is_interacted = true;
    }
    var states: Tape.Selectable.States = .empty;
    if (is_empty) states.insert(.blank);
    if (is_empty and options.placeholder.len != 0) states.insert(.placeholder_shown);
    if (options.required) states.insert(.required);
    if (is_invalid) states.insert(.invalid);
    if (validity.is_interacted) states.insert(.interacted);
    ui.tape.declareStates(ui.core.gpa, @backingInt(box), states) catch |err| {
        ui.err = err;
    };
    return validity;
}

/// The caret, the selection and what an input method composes, in offsets
/// of the text a field shows, which holds the composition at the caret.
const Shown = struct {
    caret: usize,
    selected: Model.Range,
    composed: Model.Range,
    hides_caret: bool = false,

    fn of(model: Model, bytes: []const u8, composing: ?input.Preedit) Shown {
        const selected = model.selection(bytes);
        // A command leaves the caret and the anchor in order and on
        // boundaries, so the caret is the end of the selection it is past.
        const at = if (model.caret >= model.anchor) selected.end else selected.start;
        const preedit = composing orelse return .{ .caret = at, .selected = selected, .composed = .{ .start = at, .end = at } };
        const len = preedit.text.len;
        const span = preedit.cursor orelse return .{
            .caret = at + len,
            .selected = .{ .start = at + len, .end = at + len },
            .composed = .{ .start = at, .end = at + len },
            .hides_caret = true,
        };
        const begin = at + @min(span.begin, len);
        const end = at + @min(span.end, len);
        return .{
            .caret = end,
            .selected = .{ .start = @min(begin, end), .end = @max(begin, end) },
            .composed = .{ .start = at, .end = at + len },
        };
    }
};

/// What a field that hides its text does that another does not, out of
/// line, so that a field that shows its text runs none of it
/// (`Options.is_secret`). Its offsets count the bullets the field shows,
/// `secret_mask.len` bytes for each grapheme cluster of the author's text
/// and of what an input method composes, and each maps to the author's
/// text by counting clusters.
const secret = struct {
    /// Tells a tool that reads the window that `box` is a password input,
    /// named by the placeholder.
    noinline fn describe(ui: *Ui, box: Ui.Node, options: Options) void {
        ui.describe(box, .{ .role = .password_input, .name = if (options.placeholder.len != 0) options.placeholder else null });
    }

    /// `Shown.of` for the bullets that stand for `bytes` and for what an
    /// input method composes in them.
    noinline fn shownOf(model: Model, bytes: []const u8, composing: ?input.Preedit) Shown {
        const selected = model.selection(bytes);
        // Prefixes, since where a cluster ends can hang on what comes
        // before it, as between flags.
        const start = maskedLength(bytes[0..selected.start]);
        const end = maskedLength(bytes[0..selected.end]);
        const at = if (model.caret >= model.anchor) end else start;
        const preedit = composing orelse return .{ .caret = at, .selected = .{ .start = start, .end = end }, .composed = .{ .start = at, .end = at } };
        const len = maskedLength(preedit.text);
        const span = preedit.cursor orelse return .{
            .caret = at + len,
            .selected = .{ .start = at + len, .end = at + len },
            .composed = .{ .start = at, .end = at + len },
            .hides_caret = true,
        };
        const begin = at + maskedLength(preedit.text[0..@min(span.begin, preedit.text.len)]);
        const finish = at + maskedLength(preedit.text[0..@min(span.end, preedit.text.len)]);
        return .{
            .caret = finish,
            .selected = .{ .start = @min(begin, finish), .end = @max(begin, finish) },
            .composed = .{ .start = at, .end = at + len },
        };
    }

    /// Where in `bytes` the cluster that the bullet at `offset` of the
    /// mask stands for starts, or the end of `bytes` past the last bullet.
    noinline fn authorOffset(bytes: []const u8, offset: usize) usize {
        var left = offset / secret_mask.len;
        var at: usize = 0;
        while (left > 0 and at < bytes.len) : (left -= 1) at = grapheme.nextBoundary(bytes, at);
        return at;
    }

    /// How long the bullets for `bytes` are, in bytes.
    fn maskedLength(bytes: []const u8) usize {
        return secret_mask.len * clusterCount(bytes);
    }

    fn clusterCount(bytes: []const u8) usize {
        var count: usize = 0;
        var at: usize = 0;
        while (at < bytes.len) : (count += 1) at = grapheme.nextBoundary(bytes, at);
        return count;
    }

    /// The bullets that stand for a text and for what an input method composes
    /// in it, which `{f}` writes.
    const Mask = struct {
        count: usize,

        fn of(bytes: []const u8, composing: ?input.Preedit) Mask {
            const composed = if (composing) |preedit| clusterCount(preedit.text) else 0;
            return .{ .count = clusterCount(bytes) + composed };
        }

        pub fn format(mask: Mask, writer: *Io.Writer) Io.Writer.Error!void {
            return writer.splatBytesAll(secret_mask, mask.count);
        }
    };

    /// The motion a field makes for `motion`. One that hides its text goes
    /// to the ends of the line for the word motions, as GTK's `GtkText`
    /// does with its `visibility` off, since a word's end would tell where
    /// a space stands.
    fn motionOf(is_secret: bool, motion: Model.Motion) Model.Motion {
        if (!is_secret) return motion;
        return switch (motion) {
            .word_backward => .line_start,
            .word_forward => .line_end,
            else => motion,
        };
    }
};

/// Keeps what a render declared of a field, beside what zui kept for it
/// before. A field of several lines, which `is_area` says it is, gets room
/// for its rows the first time.
fn keep(ui: *Ui, is_area: bool, declared: State) void {
    const core = ui.core;
    const key = ui.nodes.items(.key)[declared.box];
    const entry = core.text_fields.states.getOrPut(core.gpa, key) catch |err| {
        ui.err = err;
        return;
    };
    if (!entry.found_existing) {
        entry.value_ptr.* = declared;
    } else {
        const kept = entry.value_ptr;
        var next = declared;
        next.scroll = kept.scroll;
        next.aligned = kept.aligned;
        next.caret_x = kept.caret_x;
        next.is_rtl = kept.is_rtl;
        next.mode = kept.mode;
        next.edges = kept.edges;
        next.clusters = kept.clusters;
        next.spans = kept.spans;
        next.lines = kept.lines;
        kept.* = next;
    }
    const state = entry.value_ptr;
    if (is_area == (state.lines != null)) return;
    if (state.lines) |area| {
        area.deinit(core.gpa);
        core.gpa.destroy(area);
        state.lines = null;
        return;
    }
    const area = core.gpa.create(Area) catch |err| {
        ui.err = err;
        return;
    };
    area.* = .{};
    state.lines = area;
}

/// The most elements a selection paints, one for each stretch of the line
/// it covers. A selection in a line that changes direction more often
/// paints its last stretch over the rest.
pub const max_selection_spans = 8;

/// How many elements the selection `selected` of an area declares: one
/// while nothing is selected, and else one for the first row it covers,
/// one for its last, and one for every row between them, which it covers
/// whole. In text that may change direction, the first and the last row
/// each get as many as a field's one line.
fn areaSelectionSlots(is_rtl: bool, bytes: []const u8, composing: ?input.Preedit, selected: Model.Range) u32 {
    if (selected.len() == 0) return 1;
    const preedit = if (composing) |preedit| preedit.text else "";
    if (!is_rtl and !mayReorder(bytes) and !mayReorder(preedit)) return 3;
    return 2 * max_selection_spans + 1;
}

/// How many elements the selection `selected` of a field declares: one
/// where the text reads one way, and in text that may change direction, one
/// for each byte selected, up to `max_selection_spans`. `is_rtl` is whether
/// the field read right to left when it was last placed, since a text of
/// Latin letters alone can cover more than one stretch there.
fn selectionSlots(is_rtl: bool, bytes: []const u8, composing: ?input.Preedit, selected: Model.Range) u32 {
    if (selected.len() <= 1) return 1;
    const preedit = if (composing) |preedit| preedit.text else "";
    if (!is_rtl and !mayReorder(bytes) and !mayReorder(preedit)) return 1;
    return @intCast(@min(selected.len(), max_selection_spans));
}

/// Whether `bytes` holds a character that can give a level other than 0 in
/// a line that reads left to right: one that reads right to left, an Arabic
/// number, or a control of UAX #9. No byte under 0x80 is one.
fn mayReorder(bytes: []const u8) bool {
    var at: usize = 0;
    while (at < bytes.len) {
        if (bytes[at] < 0x80) {
            at += 1;
            continue;
        }
        const code_point = utf8.decodeFirst(bytes[at..]);
        at += code_point.len;
        switch (bidi.classOf(code_point.value)) {
            .right_to_left,
            .right_to_left_arabic,
            .arabic_number,
            .left_to_right_embedding,
            .right_to_left_embedding,
            .left_to_right_override,
            .right_to_left_override,
            .left_to_right_isolate,
            .right_to_left_isolate,
            .first_strong_isolate,
            => return true,
            else => {},
        }
    }
    return false;
}

/// Reacts to the event the body runs for, which reaches the field at `box`
/// when it is typed into, clicked, or has the focus as a binding of
/// `keymap` matches.
fn react(ui: *Ui, box: Ui.Node, model: *Model, options: Options, is_area: bool) Result {
    const core = ui.core;
    const key = ui.nodes.items(.key)[@backingInt(box)];
    const lines: Lines = if (is_area) .kept else .joined;
    switch (core.delivery.?) {
        .text => {
            const typed = ui.typedText(box) orelse return .{};
            restartBlink(core, key);
            settle(core, key);
            return .{ .changed = insertPrintable(ui, model, options, typed, lines) };
        },
        .pointer => {
            const state = core.text_fields.states.getPtr(key) orelse return .{};
            const bytes = options.text.items;
            if (ui.clicked(box) != null or ui.dragged(box) != null) {
                restartBlink(core, key);
                settle(core, key);
            }
            if (ui.clicked(box)) |click| {
                if (click.button == .middle) {
                    if (placeUnder(core, key, state, click.position)) |under| moveToPlace(state, model, bytes, under, .collapse);
                    ui.requestPaste(.primary);
                    return .{};
                }
                clickAt(core, key, state, model, bytes, click);
                copyPrimary(ui, model, options);
            }
            if (ui.dragged(box)) |drag| {
                dragAt(core, key, state, model, bytes, drag);
                if (drag.phase == .end or drag.phase == .cancel) copyPrimary(ui, model, options);
            }
            if (ui.dropped(box, []const u8)) |arrived| {
                const at = core.delivery.?.pointer.event.drop.position;
                if (placeUnder(core, key, state, at)) |under| moveToPlace(state, model, bytes, under, .collapse);
                settle(core, key);
                restartBlink(core, key);
                ui.focus(box);
                return .{ .changed = insertPrintable(ui, model, options, arrived, lines) };
            }
        },
        .action => |action| {
            // Text too long for a key's event comes as an action that no
            // keymap binds.
            if (ui.pastedText(box) orelse ui.typedText(box)) |arrived| {
                restartBlink(core, key);
                settle(core, key);
                return .{ .changed = insertPrintable(ui, model, options, arrived, lines) };
            }
            if (ui.pastedPicture(box)) |picture| return .{ .picture = picture };
            if (ui.pastedFiles(box)) |files| return .{ .files = files };
            const focused = core.focused orelse return .{};
            if (focused.element != key) return .{};
            restartBlink(core, key);
            const before = model.selection(options.text.items);
            if (core.text_fields.states.getPtr(key)) |state| {
                const is_moved = if (state.lines) |area|
                    moveByRow(state, area, model, options.text.items, Shown.of(model.*, options.text.items, ui.preedit(box)).caret, action)
                else
                    false;
                if (is_moved or moveVisually(state, model, options.text.items, action)) {
                    if (!std.meta.eql(before, model.selection(options.text.items))) copyPrimary(ui, model, options);
                    return .{};
                }
            }
            const result = run(ui, model, options, action, lines);
            if (!std.meta.eql(before, model.selection(options.text.items))) copyPrimary(ui, model, options);
            return result;
        },
        else => {},
    }
    return .{};
}

/// Forgets what the area with `key` knows of its caret beyond its offset,
/// the column a run of moves up and down keeps and the row of a caret at
/// a wrap, since an event that is no such move ends both. A field of one
/// line has neither.
fn settle(core: *Core, key: Tape.Key) void {
    const state = core.text_fields.states.getPtr(key) orelse return;
    const area = state.lines orelse return;
    area.goal = null;
    area.is_upstream = false;
}

/// Moves the caret of the area of `state` for the actions that go by drawn
/// rows, and returns whether `action` was one: a row up or down, and for
/// Home and End, the ends of the row the caret is drawn on. `caret_offset`
/// is the caret in the text the area shows. Every other action ends a run
/// of moves up and down.
fn moveByRow(state: *const State, area: *Area, model: *Model, bytes: []const u8, caret_offset: usize, action: input.Action) bool {
    const from = area.placeOf(caret_offset);
    const goal = area.goal;
    area.goal = null;
    area.is_upstream = false;
    const rows = &area.rows;
    if (rows.count() == 0) return false;
    inline for (.{ Model.Mode.collapse, Model.Mode.extend }) |mode| {
        inline for (.{ Rows.Direction.up, Rows.Direction.down }) |direction| {
            if (action == (if (mode == .collapse) actions.moveRow(direction) else actions.selectRow(direction))) {
                const kept = goal orelse rows.xOf(from);
                if (rows.vertical(from, kept, direction)) |to| {
                    moveToPlace(state, model, bytes, to, mode);
                } else {
                    model.move(bytes, if (direction == .up) .text_start else .text_end, mode);
                }
                area.goal = kept;
                return true;
            }
        }
        const start, const end = if (mode == .collapse)
            .{ actions.move(.line_start), actions.move(.line_end) }
        else
            .{ actions.select(.line_start), actions.select(.line_end) };
        if (action == start) {
            moveToPlace(state, model, bytes, rows.rowStart(from), mode);
            return true;
        }
        if (action == end) {
            moveToPlace(state, model, bytes, rows.rowEnd(from), mode);
            return true;
        }
    }
    return false;
}

/// Moves the caret to the place `to` of the text the field of `state` shows, and
/// in an area, to the row of that place.
fn moveToPlace(state: *const State, model: *Model, bytes: []const u8, to: Rows.Place, mode: Model.Mode) void {
    model.moveTo(bytes, state.authorOffset(bytes, to.offset), mode);
    if (state.lines) |area| area.is_upstream = to.affinity == .upstream;
}

/// Starts the caret of the field with `key` blinking again from now, shown,
/// when the field has the focus. An event that reaches a field does this,
/// as each act of the user does in GTK's fields.
fn restartBlink(core: *Core, key: Tape.Key) void {
    const focused = core.focused orelse return;
    if (focused.element != key) return;
    core.text_fields.blinking = key;
    core.text_fields.blink_start = nanosOf(core.now);
}

fn nanosOf(timestamp: Io.Timestamp) i64 {
    return @intCast(timestamp.nanoseconds);
}

/// Puts the caret of the field `over`, which a drag of text is over, where a
/// drop at `at` would insert the text, and that of the field the drag left
/// back. `over` is null when no drag of text is over a field. No body runs.
pub fn showDrop(core: *Core, over: ?Tape.Key, at: Point) void {
    const store = &core.text_fields;
    const next: ?Store.Drop = if (over) |key| next: {
        const state = store.states.getPtr(key) orelse break :next null;
        // A field that waits for a layout keeps the place it had.
        break :next .{ .field = key, .place = placeUnder(core, key, state, at) orelse return };
    } else null;
    const last = store.drop;
    if (std.meta.eql(last, next)) return;
    store.drop = next;
    for ([_]?Store.Drop{ last, next }) |drop| {
        const state = store.states.getPtr((drop orelse continue).field) orelse continue;
        if (!isDeclared(core, core.views.slice(), drop.?.field, state)) continue;
        inherit.markPaint(core, state.view) catch core.invalidate(state.view);
    }
}

/// Where the drag of text under way would drop it in the field with `key`,
/// or null when it is not over that field.
fn dropPlace(core: *const Core, key: Tape.Key) ?Rows.Place {
    const drop = core.text_fields.drop orelse return null;
    return if (drop.field == key) drop.place else null;
}

/// Rewrites the records of the caret and the selection of the field whose
/// box has `key` to what they show now: the selection while the field has
/// the focus, and the caret while it has the focus and its blink shows it,
/// or while it shows where a drag would drop its text.
/// A field that gains the focus starts its caret blinking and tells the
/// input method where the caret is. Each record that changes counts as a
/// patch, and no body runs. Nothing happens for an element that is no field,
/// or a field that paint has not reached.
pub fn showFocus(core: *Core, key: Tape.Key) void {
    const store = &core.text_fields;
    const state = store.states.getPtr(key) orelse return;
    if (!isDeclared(core, core.views.slice(), key, state)) return;
    const is_focused = if (core.focused) |focused| focused.element == key else false;
    if (!is_focused) {
        if (std.meta.eql(store.blinking, key)) store.blinking = null;
    } else if (!std.meta.eql(store.blinking, key)) {
        store.blinking = key;
        store.blink_start = nanosOf(core.now);
        reportCaret(core, key, state);
        placeCaret(core, state);
    }
    const shows_caret = dropPlace(core, key) != null or (is_focused and !state.hides_caret and !state.hasSelection() and
        state.blink.isShownAfter(nanosOf(core.now) - store.blink_start));
    const colors = colorsOf(core, state);
    repaintMark(core, state, state.caret, if (shows_caret) colors.caret else .transparent);
    const selection_color: Color = if (is_focused and state.selected.len() != 0) colors.selection else .transparent;
    for (state.selection..state.selection + state.selection_slots) |node| repaintMark(core, state, @intCast(node), selection_color);
}

/// What the caret and a selection of the field `state` describes paint:
/// the `caret-color` a sheet gives the field, and its `accent-color` at
/// the selection's alpha, which a light selection over a light field
/// shows the accent at, or else what its look gives them. A sheet's
/// `light-dark()` or `AccentColor` follows the desktop with no body run,
/// since this reads the cascade each time the field shows its focus.
fn colorsOf(core: *const Core, state: *const State) struct { caret: Color, selection: Color } {
    const styles = core.styles orelse return .{ .caret = state.caret_color, .selection = state.selection_color };
    const sheet = styles.controlColorsOf(core, state.view, state.box, state.sheet_color orelse state.text_color);
    const selection: Color = if (sheet.accent) |accent| .{
        .r = accent.r,
        .g = accent.g,
        .b = accent.b,
        .a = @intCast(@as(u16, accent.a) * selection_alpha / 255),
    } else state.selection_color;
    return .{ .caret = sheet.caret orelse state.sheet_color orelse state.caret_color, .selection = selection };
}

/// The alpha of a selection in a sheet's `accent-color`, 30%, at which the
/// default look's accent, `#2563eb`, over white is about its selection,
/// `#bfdbfe`.
const selection_alpha = 77;

/// Shows or hides the caret of the focused field as its blink says on the
/// window's clock, and runs no body. The window calls this each time it
/// sets its clock, after the views whose timers came due.
pub fn blinkCaret(core: *Core) void {
    const focused = core.focused orelse return;
    if (core.text_fields.states.count() == 0) return;
    showFocus(core, focused.element);
}

/// When the caret of the focused field next shows or hides, on the
/// window's clock, or null when no caret blinks. A loop that sleeps wakes
/// no later than this.
pub fn nextBlink(core: *const Core) ?Io.Timestamp {
    const store = &core.text_fields;
    const key = store.blinking orelse return null;
    const focused = core.focused orelse return null;
    if (focused.element != key) return null;
    const state = store.states.getPtr(key) orelse return null;
    if (state.hides_caret or state.hasSelection()) return null;
    const after = state.blink.nextChangeAfter(nanosOf(core.now) - store.blink_start) orelse return null;
    return .{ .nanoseconds = store.blink_start + after };
}

/// Rewrites the record of element `node` of the field of `state`, the caret
/// or the selection, to paint `color`, and counts the rewrite when the
/// record changed.
fn repaintMark(core: *Core, state: *const State, node: u32, color: Color) void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[state.view];
    const target = tape.targets.items[tape.targetOf(node) orelse return];
    const segment = &core.scene.segments.items[views.items(.segment)[state.view]];
    var paint = tape.nodes.items(.paint)[node];
    paint.background = color;
    if (scene.repaint(segment, target.record, tape.nodes.items(.rect)[node], paint, null, null, target.alpha)) {
        core.pending.records_patched += 1;
        core.relit.add(.{ .view = views.items(.key)[state.view], .element = tape.nodes.items(.key)[node] }, target.record);
    }
}

/// Tells the input method where the caret of the field with `key` was last
/// placed, from the field's top-left corner. Only the focused field's
/// caret counts.
fn reportCaret(core: *Core, key: Tape.Key, state: *const State) void {
    const tape = &core.views.items(.tape)[state.view];
    const rects = tape.nodes.items(.rect);
    const box = rects[state.box];
    var shown = rects[state.caret];
    // An area's rows scroll inside its box, and its caret with them.
    if (state.lines != null) if (tape.clipOf(state.area)) |clip| {
        const moved = tape.clips.items[clip].placed(core.scene.scale);
        shown.x -= moved.x;
        shown.y -= moved.y;
    };
    TextInput.reportCaret(core, state.view, key, .{ .x = shown.x - box.x, .y = shown.y - box.y, .w = shown.w, .h = shown.h });
}

/// Puts the caret that `reportCaret` reported where the window shows it,
/// for a field that gains the focus with no paint to come. It reaches the
/// frame's `TextInput.afterPaint` no second way, since a second caller kept
/// that from being inlined and cost every frame about 16 instructions.
fn placeCaret(core: *Core, state: *const State) void {
    const reported = if (core.text_input.caret) |*reported| reported else return;
    const tape = &core.views.items(.tape)[state.view];
    const shown = tape.nodes.items(.rect)[state.caret];
    const origin = hit.pastFixed(tape, state.caret, hit.viewOrigin(core, state.view));
    const moved = hit.shift(tape, state.caret, core.scene.scale);
    reported.placed = .{ .x = (origin.x + shown.x) - moved.x, .y = (origin.y + shown.y) - moved.y, .w = shown.w, .h = shown.h };
}

/// Puts what is selected on the primary selection, when anything is and
/// the field shows its text.
fn copyPrimary(ui: *Ui, model: *const Model, options: Options) void {
    if (options.is_secret) return;
    const selected = model.selected(options.text.items);
    if (selected.len != 0) ui.copy(.primary, selected);
}

/// Runs the command `action` names, if it is one of `actions` or a command
/// of the clipboard.
fn run(ui: *Ui, model: *Model, options: Options, action: input.Action, lines: Lines) Result {
    const list = options.text;
    inline for (@typeInfo(Model.Motion).@"enum".field_names) |name| {
        const motion = @field(Model.Motion, name);
        if (action == actions.move(motion)) {
            model.move(list.items, secret.motionOf(options.is_secret, motion), .collapse);
            return .{};
        }
        if (action == actions.select(motion)) {
            model.move(list.items, secret.motionOf(options.is_secret, motion), .extend);
            return .{};
        }
        if (action == actions.delete(motion)) {
            if (options.is_secret) return .{ .changed = model.deleteSecret(list, secret.motionOf(true, motion)) };
            return .{ .changed = model.delete(list, motion) };
        }
    }
    switch (action) {
        actions.select_all => model.selectAll(list.items),
        actions.submit => return .{ .submitted = true },
        actions.break_line => if (lines == .kept) return .{ .changed = insert(ui, model, options, "\n") },
        input.actions.copy, input.actions.cut => {
            // A field that hides its text gives none of it away, and a cut
            // keeps what it would have taken.
            if (options.is_secret) return .{};
            const selected = model.selected(list.items);
            if (selected.len == 0) return .{};
            ui.copy(.clipboard, selected);
            if (action == input.actions.cut) return .{ .changed = model.delete(list, .forward) };
        },
        input.actions.paste => ui.requestPasteOf(.clipboard, options.pastes, .best),
        input.actions.paste_text => ui.requestPasteOf(.clipboard, options.pastes, .text_first),
        else => {},
    }
    return .{};
}

/// Moves the caret for the arrow keys as WebKit's text input does, where
/// the field reads right to left or its text mixes directions, and returns
/// whether `action` was such a move. Elsewhere the order on screen is the
/// order of the text, and the model moves as it does for every other
/// command.
///
/// Left and right move the caret to the nearest place on that side on
/// screen, and with text selected, to the end of the selection on that side
/// in a field's direction. Shift or ctrl with an arrow moves through the
/// text in order, toward its end with the arrow that points the way the
/// field reads, as WebKit's `modifyExtendingRight` and `rightWordPosition`
/// do.
fn moveVisually(state: *const State, model: *Model, bytes: []const u8, action: input.Action) bool {
    if (state.is_rtl) {
        inline for (.{ .word_backward, .word_forward }) |motion| {
            if (action == actions.move(motion)) return moveFlipped(state, model, bytes, motion, .collapse);
        }
        inline for (.{ .backward, .forward, .word_backward, .word_forward }) |motion| {
            if (action == actions.select(motion)) return moveFlipped(state, model, bytes, motion, .extend);
        }
    }
    const side: caret.Side = if (action == actions.move(.backward))
        .left
    else if (action == actions.move(.forward))
        .right
    else
        return false;
    // An area moves among the places of the row its caret is drawn on.
    const edges = if (state.lines) |area| row: {
        if (area.rows.count() == 0) return false;
        break :row area.rows.edgesOf(area.rows.rowOf(.{ .offset = @intCast(state.caret_offset) }));
    } else state.edges.items;
    if (!state.is_rtl and caret.isLeftToRight(edges)) return false;
    const selected = model.selection(bytes);
    const toward_end = (side == .right) != state.is_rtl;
    if (selected.len() != 0) {
        model.moveTo(bytes, if (toward_end) selected.end else selected.start, .collapse);
        return true;
    }
    const target = caret.visualNeighbor(edges, state.caret_offset, side) orelse {
        // Past the end of a row of an area lies the row before it or
        // after it, in the order of the text.
        if (state.lines != null) model.move(bytes, if (toward_end) .forward else .backward, .collapse);
        return true;
    };
    model.moveTo(bytes, state.authorOffset(bytes, target), .collapse);
    return true;
}

/// Moves the model by the motion that goes the other way through the text
/// from `motion`, as an arrow key does in a field that reads right to left.
fn moveFlipped(state: *const State, model: *Model, bytes: []const u8, motion: Model.Motion, mode: Model.Mode) bool {
    const flipped: Model.Motion = switch (motion) {
        .backward => .forward,
        .forward => .backward,
        .word_backward => .word_forward,
        .word_forward => .word_backward,
        else => motion,
    };
    model.move(bytes, secret.motionOf(state.is_secret, flipped), mode);
    return true;
}

/// Replaces the selection with `bytes`, and returns whether the text
/// changed. A failure to grow the text fails the frame.
fn insert(ui: *Ui, model: *Model, options: Options, bytes: []const u8) bool {
    const replaced = model.selection(options.text.items).len();
    const inserted = if (options.is_secret) model.insertSecret(options.gpa, options.text, bytes) else model.insert(options.gpa, options.text, bytes);
    inserted catch |err| {
        if (ui.err == null) ui.err = err;
        return false;
    };
    return bytes.len != 0 or replaced != 0;
}

/// What a field does with the line breaks of text that arrives.
const Lines = enum {
    /// A field of one line drops them, so the lines join.
    joined,
    /// An area keeps each as one line feed.
    kept,
};

/// Replaces the selection with the code points of `arrived` that a line of
/// text shows, and returns whether the text changed. A key such as Tab or
/// ctrl with a letter commits a control character, and a line ends at a
/// line terminator, so a field drops both, as HTML's text input strips the
/// line breaks of a paste. An area keeps each line terminator as one line
/// feed, as HTML's `textarea` does those of a paste. The first run of shown
/// code points replaces the selection, even when it is empty, and each
/// later run goes in after it.
fn insertPrintable(ui: *Ui, model: *Model, options: Options, arrived: []const u8, lines: Lines) bool {
    var changed = false;
    var rest = arrived;
    var is_first = true;
    while (is_first or rest.len > 0) : (is_first = false) {
        var len: usize = 0;
        while (len < rest.len) {
            const code_point = utf8.decodeFirst(rest[len..]);
            if (!isShown(code_point.value)) break;
            len += code_point.len;
        }
        if (len != 0 or is_first) changed = insert(ui, model, options, rest[0..len]) or changed;
        if (ui.err != null) return changed;
        rest = rest[len..];
        while (rest.len > 0 and !isShown(utf8.decodeFirst(rest).value)) {
            const terminator = Model.terminatorLength(rest);
            if (lines == .kept and terminator != 0) {
                changed = insert(ui, model, options, "\n") or changed;
                if (ui.err != null) return changed;
                rest = rest[terminator..];
            } else {
                rest = rest[utf8.decodeFirst(rest).len..];
            }
        }
    }
    return changed;
}

/// Whether a line of text shows `code_point`, which a control character and
/// a line or paragraph separator are not.
fn isShown(code_point: u21) bool {
    return switch (code_point) {
        0...0x1f, 0x7f...0x9f, 0x2028, 0x2029 => false,
        else => true,
    };
}

/// What a click of the left button on the field with `key` does: one puts
/// the caret at the boundary nearest the pointer, a double click selects
/// the word under it, and a triple click or more selects its line, with
/// the caret at the end. In an area that line is the text between two line
/// breaks, on however many rows it is drawn.
fn clickAt(core: *const Core, key: Tape.Key, state: *const State, model: *Model, bytes: []const u8, click: Pointer.Click) void {
    if (click.button != .left) return;
    // A field that hides its text has no word to select.
    if (state.is_secret and click.count >= 2) return model.selectAll(bytes);
    switch (click.count) {
        0, 1 => moveToPlace(state, model, bytes, placeUnder(core, key, state, click.position) orelse return, .collapse),
        2 => {
            const range = wordAround(bytes, state.authorOffset(bytes, clusterUnder(core, key, state, click.position) orelse return));
            model.moveTo(bytes, range.start, .collapse);
            model.moveTo(bytes, range.end, .extend);
        },
        else => {
            model.moveTo(bytes, state.authorOffset(bytes, clusterUnder(core, key, state, click.position) orelse return), .collapse);
            model.move(bytes, .line_start, .collapse);
            model.move(bytes, .line_end, .extend);
        },
    }
}

/// What a step of a drag of the left button on the field with `key` does:
/// the selection reaches from the boundary nearest where the button went
/// down to the one nearest the pointer. A drag that is cancelled keeps what
/// it selected.
fn dragAt(core: *const Core, key: Tape.Key, state: *const State, model: *Model, bytes: []const u8, drag: Pointer.Drag) void {
    if (drag.button != .left or drag.phase == .cancel) return;
    if (drag.phase == .start) moveToPlace(state, model, bytes, placeUnder(core, key, state, drag.start) orelse return, .collapse);
    moveToPlace(state, model, bytes, placeUnder(core, key, state, drag.position) orelse return, .extend);
}

/// The place of the text the field with `key` shows that is nearest the
/// window's point `pointer`. Null when the field's view has not laid it
/// out since the field was declared.
fn placeUnder(core: *const Core, key: Tape.Key, state: *const State, pointer: Point) ?Rows.Place {
    if (state.lines) |area| {
        const at = rowsPoint(core, key, state, pointer) orelse return null;
        return area.rows.nearest(at.x, at.y);
    }
    return .{ .offset = caret.nearest(state.edges.items, textX(core, key, state, pointer) orelse return null) };
}

/// The offset in the text the field with `key` shows where the grapheme
/// cluster under the window's point `pointer` starts, or null as
/// `placeUnder` gives it.
fn clusterUnder(core: *const Core, key: Tape.Key, state: *const State, pointer: Point) ?u32 {
    if (state.lines) |area| {
        const at = rowsPoint(core, key, state, pointer) orelse return null;
        return area.rows.clusterAt(at.x, at.y);
    }
    return caret.clusterAt(state.edges.items, textX(core, key, state, pointer) orelse return null);
}

/// Where the window's point `pointer` is among the rows of the area with
/// `key`, along them and from the first across them, as the area was last
/// laid out and scrolled. Null when the area's view has not laid
/// it out since the area was declared.
fn rowsPoint(core: *const Core, key: Tape.Key, state: *const State, pointer: Point) ?Point {
    const views = core.views.slice();
    if (!isDeclared(core, views, key, state) or views.items(.dirty)[state.view].layout) return null;
    const tape = &views.items(.tape)[state.view];
    const origin = hit.pastFixed(tape, state.text, hit.viewOrigin(core, state.view));
    // The scroll containers around the text, of which the area's own box
    // is the innermost, moved it this far.
    const moved = hit.shift(tape, state.text, core.scene.scale);
    const flow: Flow = .of(tape, state);
    const at = flow.flowRect(.{ .x = (pointer.x - origin.x) + moved.x, .y = (pointer.y - origin.y) + moved.y });
    const rows = flow.flowRect(tape.nodes.items(.rect)[state.text]);
    return .{ .x = at.x - rows.x, .y = at.y - rows.y };
}

/// The run of grapheme clusters of one kind, as `edit.word` tells them
/// apart, that holds the cluster starting at `offset`: a word, a run of
/// white space, or a run of punctuation.
fn wordAround(bytes: []const u8, offset: usize) Model.Range {
    if (bytes.len == 0) return .{ .start = 0, .end = 0 };
    const at = @min(grapheme.alignBackward(bytes, offset), grapheme.previousBoundary(bytes, bytes.len));
    var end = grapheme.nextBoundary(bytes, at);
    const kind = word.kindOf(bytes[at..end]);
    var start = at;
    while (start > 0) {
        const before = grapheme.previousBoundary(bytes, start);
        if (word.kindOf(bytes[before..start]) != kind) break;
        start = before;
    }
    while (end < bytes.len) {
        const after = grapheme.nextBoundary(bytes, end);
        if (word.kindOf(bytes[end..after]) != kind) break;
        end = after;
    }
    return .{ .start = start, .end = end };
}

/// How far along the text of the field with `key` the window's point
/// `pointer` is, from the text's origin, as the field was last laid out and
/// scrolled. Null when the field's view has not laid it out since the field
/// was declared.
fn textX(core: *const Core, key: Tape.Key, state: *const State, pointer: Point) ?f32 {
    const views = core.views.slice();
    if (!isDeclared(core, views, key, state) or views.items(.dirty)[state.view].layout) return null;
    const tape = &views.items(.tape)[state.view];
    const origin = hit.pastFixed(tape, state.area, hit.viewOrigin(core, state.view));
    const moved = hit.shift(tape, state.area, core.scene.scale);
    const flow: Flow = .of(tape, state);
    const at = flow.flowRect(.{ .x = (pointer.x - origin.x) + moved.x, .y = (pointer.y - origin.y) + moved.y });
    return (at.x - flow.area().x - state.aligned) + state.scroll;
}

/// Whether the field with `key` is what its view declared when it last
/// rendered, and that view is still mounted.
fn isDeclared(core: *const Core, views: ViewRows.Slice, key: Tape.Key, state: *const State) bool {
    if (state.view >= views.len) return false;
    if (core.by_key.get(state.view_key) != state.view) return false;
    if (views.items(.renders)[state.view] != state.renders) return false;
    const keys = views.items(.tape)[state.view].nodes.items(.key);
    return state.box < keys.len and keys[state.box] == key;
}

/// Puts the selection, the text, the underline and the caret of every field
/// whose view is about to paint where its text was shaped, scrolled to keep
/// the caret in view, tells the input method where the focused field's
/// caret is, and forgets the fields that no view declares any more.
/// `Window` calls this before it paints, with the `text.System` that laid
/// the texts out. Inline with the work out of line, so that a window with no
/// field pays one test; inlined whole, the work cost each of its paints about
/// 7 instructions.
pub inline fn place(core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    if (core.text_fields.states.count() != 0) try placeAll(core, system);
}

noinline fn placeAll(core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    const states = &core.text_fields.states;
    const views = core.views.slice();
    var i = states.count();
    while (i > 0) {
        i -= 1;
        const state = &states.values()[i];
        if (!isDeclared(core, views, states.keys()[i], state)) {
            state.deinit(core.gpa);
            states.swapRemoveAt(i);
            continue;
        }
        if (!views.items(.dirty)[state.view].paint) continue;
        if (state.lines) |area| {
            try placeArea(core, system, states.keys()[i], state, area);
        } else {
            try placeOne(core, system, states.keys()[i], state);
        }
    }
}

/// How the lines of a field lie in the element that clips them, whose
/// rectangle is `clip`. Lines that run up or down are placed in their flow,
/// from the corner of that element where it starts, and all others where they
/// stand in the view.
const Flow = struct {
    mode: style.WritingMode,
    clip: geometry.Rect,

    fn of(tape: *const Tape, state: *const State) Flow {
        return .{ .mode = css_flows.Lines.of(tape, state.text).mode, .clip = tape.nodes.items(.rect)[state.area] };
    }

    /// The element that clips the lines, in their flow.
    fn area(flow: Flow) geometry.Rect {
        return flow.flowRect(flow.clip);
    }

    /// `rect` of the view, in the flow of the lines.
    fn flowRect(flow: Flow, rect: geometry.Rect) geometry.Rect {
        if (!flow.mode.isVertical()) return rect;
        const local: geometry.Rect = .{ .x = rect.x - flow.clip.x, .y = rect.y - flow.clip.y, .w = rect.w, .h = rect.h };
        return flow.mode.flowRect(local, flow.size());
    }

    /// Where `rect` of the flow of the lines stands in the view.
    fn shownRect(flow: Flow, rect: geometry.Rect) geometry.Rect {
        if (!flow.mode.isVertical()) return rect;
        const local = flow.mode.rectOf(rect, flow.size());
        return .{ .x = flow.clip.x + local.x, .y = flow.clip.y + local.y, .w = local.w, .h = local.h };
    }

    fn size(flow: Flow) geometry.Size {
        return flow.mode.sizeOf(.{ .w = flow.clip.w, .h = flow.clip.h });
    }

    /// The device pixel that an edge goes on which stands `y` of them down the
    /// lines, as their text goes on its own.
    fn edgeOf(flow: Flow, y: f32) f32 {
        return @floor(y + layout.halvesOf(flow.mode)[1]);
    }

    /// `edgeOf` for an edge that stands `x` of them along the lines.
    fn edgeAlong(flow: Flow, x: f32) f32 {
        return @floor(x + layout.halvesOf(flow.mode)[0]);
    }
};

/// Turns what the fields of view `index` declare of the sizes of their text,
/// along its lines and across them, onto the screen, or back where `is_back`.
/// `Window` calls this around the layout of a view with vertical lines.
pub noinline fn turnSizes(core: *Core, index: u32, is_back: bool) void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    for (core.text_fields.states.keys(), core.text_fields.states.values()) |key, *state| {
        if (state.view != index or !isDeclared(core, views, key, state)) continue;
        const mode = tape.modeOf(state.area);
        const from: style.WritingMode, const to: style.WritingMode = if (is_back) .{ .horizontal_tb, mode } else .{ mode, .horizontal_tb };
        for ([_]u32{ state.area, state.text }) |n| css_flows.turnElement(&nodes.items(.layout)[n], &nodes.items(.paint)[n], from, to);
    }
}

/// Keeps `mode` as that of the lines of the field of `state`, and gives its
/// box the key context by which the arrow keys go along them and across.
noinline fn turnKeys(core: *Core, state: *State, mode: style.WritingMode) Allocator.Error!void {
    state.mode = mode;
    const tape = &core.views.items(.tape)[state.view];
    const target = tape.targetOf(state.box) orelse return;
    const is_area = state.lines != null;
    tape.targets.items[target].key_context = if (Turned.of(mode)) |turned|
        try Keyboard.declareContext(core, turned.contextOf(is_area))
    else if (is_area) area_context else context;
}

fn placeOne(core: *Core, system: anytype, key: Tape.Key, state: *State) @TypeOf(system.*).Error!void {
    const gpa = core.gpa;
    const tape = &core.views.items(.tape)[state.view];
    const scale = core.scene.scale;
    const nodes = tape.nodes.slice();
    const payload = nodes.items(.payload)[state.text];
    if (core.styles) |styles| try followSheet(core, styles, tape, payload, state);
    const base_level = try text_element.caretEdges(system, gpa, tape, payload, scale, core.frame, &state.clusters, &state.edges);
    state.is_rtl = base_level & 1 == 1;
    // The ends of the line, which the start and the end of the text are.
    var low = state.edges.items[0].x;
    var high = low;
    for (state.edges.items) |edge| {
        low = @min(low, edge.x);
        high = @max(high, edge.x);
    }
    if (state.is_placeholder) {
        // The author's text is empty, and its one place is where the line
        // of the placeholder starts.
        state.edges.items[0] = .{ .offset = 0, .x = if (state.is_rtl) high else low };
        state.edges.shrinkRetainingCapacity(1);
        state.spans.clearRetainingCapacity();
    } else {
        const shown = tape.textBytes(tape.texts.items[payload]);
        try caret.spans(gpa, state.clusters.items, shown, state.selected.start, state.selected.end, &state.spans);
    }
    const edges = state.edges.items;

    const rects = nodes.items(.rect);
    const flow: Flow = .of(tape, state);
    if (flow.mode.isVertical() or state.mode.isVertical()) try turnKeys(core, state, flow.mode);
    const area = flow.area();
    const caret_x = caret.xOf(edges, state.caret_offset);
    const width = state.caret_width;
    // The text starts at the line-left of the clip, or ends at its line-right
    // in a field that reads right to left. It scrolls the least that shows the
    // caret, and never so far that room past an end of the text shows.
    const aligned = if (state.is_rtl) area.w - high else -low;
    const content = high - low;
    const least: f32, const most: f32 = if (state.is_rtl)
        .{ @min(area.w - content, 0), 0 }
    else
        .{ 0, @max((content + width) - area.w, 0) };
    const unscrolled = aligned + caret_x;
    var scroll = state.scroll;
    if (unscrolled < scroll) scroll = unscrolled;
    if (unscrolled + width > scroll + area.w) scroll = (unscrolled + width) - area.w;
    scroll = snap(std.math.clamp(scroll, least, most), scale);
    state.scroll = scroll;
    state.aligned = aligned;
    state.caret_x = caret_x;

    const origin = (area.x + aligned) - scroll;
    var line = flow.flowRect(rects[state.text]);
    line.x = origin;
    // Layout gave the text the width of the clip. What reads the window finds
    // it as wide as its line.
    line.w = (try text_element.measure(system, gpa, tape, payload, scale, core.frame, null)).w;
    rects[state.text] = flow.shownRect(line);
    // WebKit's text input centres a line as tall as the font's ascent and
    // descent in its content box, a half pixel down, and its caret and its
    // selection cover that line. A line of the text system keeps the half
    // pixel above its text and rounds its baseline down the line, so the
    // text stays where layout put it.
    const shaped = tape.texts.items[payload];
    const metrics = system.fontMetrics(try text_element.faceOf(system, gpa, tape, shaped), shaped.size * scale);
    const font_height = @round(metrics.ascent) + @round(metrics.descent);
    const half = ((line.h * scale) - font_height) / 2;
    var marks = line;
    marks.y = line.y + (flow.edgeOf(half) / scale);
    marks.h = font_height / scale;
    // A caret at the right end of the clip stands inside it, as WebKit
    // draws one there.
    const drawn_x = if (dropPlace(core, key)) |drop| caret.xOf(edges, drop.offset) else caret_x;
    const caret_left = @max(@min(flow.edgeAlong((origin + drawn_x) * scale) / scale, (area.x + area.w) - width), area.x);
    rects[state.caret] = flow.shownRect(.{ .x = caret_left, .y = marks.y, .w = width, .h = marks.h });
    placeSelection(rects, state, flow, origin, marks, scale);
    var underline = rectOver(edges, state.composed, flow, origin, line, scale);
    underline.y = (line.y + line.h) - underline_width;
    underline.h = underline_width;
    rects[state.underline] = flow.shownRect(underline);
    reportCaret(core, key, state);
}

/// `placeOne` for a field of several lines: fills the rows of the area of
/// `state` from its shaped line, cut as paint cuts it, puts the caret, the
/// selection and the underline on their rows, and scrolls the rows the
/// least that shows a caret that moved.
fn placeArea(core: *Core, system: anytype, key: Tape.Key, state: *State, area: *Area) @TypeOf(system.*).Error!void {
    const gpa = core.gpa;
    const tape = &core.views.items(.tape)[state.view];
    const scale = core.scene.scale;
    const nodes = tape.nodes.slice();
    const payload = nodes.items(.payload)[state.text];
    if (core.styles) |styles| try followSheet(core, styles, tape, payload, state);
    const rects = nodes.items(.rect);
    const flow: Flow = .of(tape, state);
    if (flow.mode.isVertical() or state.mode.isVertical()) try turnKeys(core, state, flow.mode);
    const box = flow.area();
    var block = flow.flowRect(rects[state.text]);

    // The line, with its rows cut by the rule that paint cuts them by, so that
    // the rows here are the rows drawn.
    _ = try text_element.measure(system, gpa, tape, payload, scale, core.frame, block.w);
    const shaped = tape.texts.items[payload];
    const line = system.lines.at(shaped.line);
    const is_whole = shaped.max_lines == null and shaped.has_content and block.w >= shaped.content.w;
    const rule: wrap.Cut = if (is_whole) .{ .wrap = false } else .{
        .wrap = shaped.wrap.isWrapping(),
        .max_rows = shaped.max_lines orelse wrap.Cut.unlimited,
        .ellipsis = if (line.ellipsis_width != null) text_element.placeOf(shaped.overflow) else .none,
    };
    line.cut(if (rule.isWidthBound()) block.w * scale else null, rule);
    state.is_rtl = line.isRightToLeft();

    // Rows that read right to left end at the right of the area.
    const width = line.wrapped.w / scale;
    if (state.is_rtl) block.x = snap((box.x + box.w) - width, scale);
    // A clip scrolls from its left, so rows that follow each other leftward
    // reach from there to past its right, where the first one starts.
    const overflow = @max(block.h - box.h, 0);
    const is_leftward = Turned.of(flow.mode) == .leftward;
    if (is_leftward) block.y = -overflow;
    rects[state.text] = flow.shownRect(block);
    const origin: Point = .{ .x = block.x, .y = block.y };
    var marks: SelectionMarks = .{ .left = box.x - origin.x, .right = (box.x + box.w) - origin.x };
    try fillRows(gpa, state, area, line, scale, &marks);
    const rows = &area.rows;

    const at = area.placeOf(state.caret_offset);
    const row_index = rows.rowOf(at);
    const row = rows.rows.items[row_index];
    state.caret_x = rows.xOf(at);
    // A caret as tall as the font's ascent and descent, centred in its
    // row, as `placeOne` centres it in the one line.
    const metrics = system.fontMetrics(try text_element.faceOf(system, gpa, tape, shaped), shaped.size * scale);
    const font_height = @round(metrics.ascent) + @round(metrics.descent);
    const drawn = dropPlace(core, key) orelse at;
    const drawn_row = rows.rows.items[rows.rowOf(drawn)];
    const half = ((drawn_row.height * scale) - font_height) / 2;
    const caret_width = state.caret_width;
    const caret_left = @max(@min(flow.edgeAlong((origin.x + rows.xOf(drawn)) * scale) / scale, (box.x + box.w) - caret_width), box.x);
    rects[state.caret] = flow.shownRect(.{ .x = caret_left, .y = origin.y + (flow.edgeOf((drawn_row.top * scale) + half) / scale), .w = caret_width, .h = font_height / scale });

    for (0..state.selection_slots) |k| {
        const node = state.selection + k;
        if (k >= marks.len) {
            rects[node] = flow.shownRect(.{ .x = origin.x, .y = origin.y + row.top, .w = 0, .h = row.height });
            continue;
        }
        const mark = marks.rects[k];
        const left = flow.edgeAlong((origin.x + mark.x) * scale) / scale;
        const right = flow.edgeAlong((origin.x + mark.x + mark.w) * scale) / scale;
        const top = flow.edgeOf(mark.y * scale) / scale;
        const bottom = flow.edgeOf((mark.y + mark.h) * scale) / scale;
        rects[node] = flow.shownRect(.{ .x = left, .y = origin.y + top, .w = right - left, .h = bottom - top });
    }

    // What an input method composes is underlined on the caret's row.
    const edges = rows.edgesOf(row_index);
    const composed: Model.Range = .{
        .start = std.math.clamp(state.composed.start, row.start, row.end),
        .end = std.math.clamp(state.composed.end, row.start, row.end),
    };
    const row_rect: geometry.Rect = .{ .x = origin.x, .y = origin.y + row.top, .w = width, .h = row.height };
    var underline = rectOver(edges, composed, flow, origin.x, row_rect, scale);
    underline.y = (row_rect.y + row_rect.h) - underline_width;
    underline.h = underline_width;
    rects[state.underline] = flow.shownRect(underline);

    if (tape.clipOf(state.area)) |clip_index| {
        const clip = &tape.clips.items[clip_index];
        const is_vertical = flow.mode.isVertical();
        clip.scroll = if (is_vertical) .horizontal else .vertical;
        const offset = if (is_vertical) &clip.offset.x else &clip.offset.y;
        var scrolled = if (is_leftward) area.overflow - offset.* else offset.*;
        const revealed: Area.Revealed = .{ .offset = state.caret_offset, .len = line.text.len, .is_upstream = area.is_upstream };
        if (area.revealed == null or !std.meta.eql(area.revealed.?, revealed)) {
            area.revealed = revealed;
            if (row.top < scrolled) scrolled = row.top;
            if (row.top + row.height > scrolled + box.h) scrolled = (row.top + row.height) - box.h;
        }
        scrolled = snap(std.math.clamp(scrolled, 0, overflow), scale);
        offset.* = if (is_leftward) overflow - scrolled else scrolled;
        area.overflow = overflow;
    }
    reportCaret(core, key, state);
}

/// The rectangles a selection of an area paints, from the left of its rows
/// and the top of the first: the stretches it covers of the first and of
/// the last row it touches, and one block over the rows between them. A
/// row whose end the selection goes past is covered up to the edge of the
/// area on the side its text ends at, so that a selected line break shows,
/// and an empty row too.
const SelectionMarks = struct {
    /// The edges of the area, from the left of the rows.
    left: f32,
    right: f32,
    rects: [2 * max_selection_spans + 1]geometry.Rect = undefined,
    len: usize = 0,
    /// The block over rows covered whole, when it is the last rectangle.
    block: ?usize = null,

    fn add(marks: *SelectionMarks, rect: geometry.Rect) void {
        marks.block = null;
        if (marks.len == marks.rects.len) return;
        marks.rects[marks.len] = rect;
        marks.len += 1;
    }

    /// Covers a row whole, which joins the rows covered whole above it.
    fn addWhole(marks: *SelectionMarks, row: Rows.Row) void {
        if (marks.block) |index| {
            marks.rects[index].h = (row.top + row.height) - marks.rects[index].y;
            return;
        }
        marks.add(.{ .x = marks.left, .y = row.top, .w = marks.right - marks.left, .h = row.height });
        if (marks.len != 0) marks.block = marks.len - 1;
    }
};

/// Fills the rows of `area` from `line`, whose rows are cut, each with the
/// places a caret can stand on it in logical pixels, and notes in `marks`
/// what the selection of `state` covers of each. A placeholder gives one
/// row with one place, where its first row starts.
fn fillRows(gpa: Allocator, state: *State, area: *Area, line: *const LineCache.Line, scale: f32, marks: *SelectionMarks) Allocator.Error!void {
    const rows = &area.rows;
    rows.clearRetainingCapacity();
    const bytes = line.text;
    const cut = line.rowSlice();
    const is_rtl = line.isRightToLeft();
    const width = line.wrapped.w / scale;
    if (state.is_placeholder or cut.len == 0) {
        const height = (if (cut.len > 1) line.rowTop(1) else line.wrapped.h) / scale;
        try rows.append(gpa, .{ .start = 0, .end = 0, .is_wrapped = false, .top = 0, .height = height }, &.{.{ .offset = 0, .x = if (is_rtl) width else 0 }});
        return;
    }
    const selected = state.selected;
    var segment: Segment = .at(bytes, 0);
    var mandatory = nextMandatory(line.breaks, 0);
    var starts_segment = true;
    for (cut, 0..) |row, index| {
        // A row that starts no segment starts where wrapping cut the one
        // before it, at a glyph, in a segment whose glyphs are in the order
        // of the text: text/wrap.zig cuts no other.
        const start: u32 = if (starts_segment or row.first >= line.glyphs.len) segment.start else line.glyphs[row.first].cluster;
        const ends_segment = mandatory >= line.breaks.len or row.end >= line.glyphs.len or row.end == line.breaks[mandatory].glyph;
        const end: u32 = @max(start, if (ends_segment) segment.end else line.glyphs[row.end].cluster);
        const top = line.rowTop(index) / scale;
        const bottom = (if (index + 1 < cut.len) line.rowTop(index + 1) else line.wrapped.h) / scale;

        try placeGlyphs(gpa, area, line, row, start);
        const levels: []const bidi.Level = if (line.levels.len == 0) &.{} else line.levels[row.first..row.end];
        try caret.edges(gpa, area.glyphs.items, levels, line.base_level, bytes[start..end], &state.clusters, &area.edges);
        for (area.edges.items) |*edge| {
            edge.x /= scale;
            edge.offset += start;
        }
        for (state.clusters.items) |*cluster| {
            cluster.left /= scale;
            cluster.right /= scale;
        }
        // A row with no glyph starts where its rows do.
        if (row.first == row.end and is_rtl) area.edges.items[0].x = width;
        const kept: Rows.Row = .{ .start = start, .end = end, .is_wrapped = !ends_segment, .top = top, .height = bottom - top };
        try rows.append(gpa, kept, area.edges.items);
        try markSelection(gpa, state, bytes[start..end], area.edges.items, kept, selected, is_rtl, marks);

        starts_segment = ends_segment;
        if (ends_segment) {
            segment = .at(bytes, segment.next orelse @intCast(bytes.len));
            mandatory = nextMandatory(line.breaks, mandatory + 1);
        }
    }
}

/// Notes in `marks` what the part `selected` of the text covers of `row`,
/// whose bytes are `bytes`, whose places are `edges`, and whose shaped
/// clusters `state.clusters` holds, as `caret.edges` left them.
fn markSelection(gpa: Allocator, state: *State, bytes: []const u8, edges: []const caret.Edge, row: Rows.Row, selected: Model.Range, is_rtl: bool, marks: *SelectionMarks) Allocator.Error!void {
    if (selected.len() == 0) return;
    // The selection goes on past the row's end, over its line break or to
    // the row that wrapping cut it from.
    const goes_on = selected.end > row.end and (if (row.is_wrapped) selected.start < row.end else selected.start <= row.end);
    if (!goes_on and !(selected.start < row.end and selected.end > row.start)) return;
    if (goes_on and selected.start <= row.start) return marks.addWhole(row);

    const from = @max(selected.start, row.start) - row.start;
    const to = @min(selected.end, row.end) - row.start;
    try caret.spans(gpa, state.clusters.items, bytes, from, to, &state.spans);
    const spans = state.spans.items;
    if (goes_on) {
        // Up to the edge of the area, from where the row's text ends.
        const row_end = caret.xOf(edges, row.end);
        if (spans.len == 0) {
            const tail: caret.Span = if (is_rtl) .{ .left = marks.left, .right = row_end } else .{ .left = row_end, .right = marks.right };
            return marks.add(.{ .x = tail.left, .y = row.top, .w = tail.right - tail.left, .h = row.height });
        }
        if (is_rtl) spans[0].left = marks.left else spans[spans.len - 1].right = marks.right;
    }
    for (spans) |span| marks.add(.{ .x = span.left, .y = row.top, .w = span.right - span.left, .h = row.height });
}

/// Fills `area.glyphs` with the glyphs of `row` of `line`, each where it
/// stands from the left of the rows, in device pixels, and with its cluster
/// counted from `start`, the offset where the row's bytes start, as
/// `caret.edges` reads the glyphs of a text of its own.
fn placeGlyphs(gpa: Allocator, area: *Area, line: *const LineCache.Line, row: wrap.Row, start: u32) Allocator.Error!void {
    const glyphs = line.glyphs[row.first..row.end];
    try area.glyphs.resize(gpa, glyphs.len);
    @memcpy(area.glyphs.items, glyphs);
    if (row.keepsEnd()) return placeElided(gpa, area, line, row, start);
    if (line.levels.len == 0) {
        for (area.glyphs.items) |*glyph| {
            glyph.x -= row.x;
            glyph.cluster -|= start;
        }
        return;
    }
    try area.levels.resize(gpa, glyphs.len);
    try area.xs.resize(gpa, glyphs.len);
    try area.advances.resize(gpa, glyphs.len);
    line.placeRow(row, 0, area.levels.items, area.xs.items, area.advances.items);
    for (area.glyphs.items, area.xs.items) |*glyph, x| {
        glyph.x = x;
        glyph.cluster -|= start;
    }
}

/// `placeGlyphs` for a row that shows an ellipsis at its start or in its
/// middle: the glyphs it shows where paint draws them, and those it
/// leaves out where the ellipsis stands, the first as wide as it and the
/// rest after it, so that a caret in the text it hides stands beside the
/// ellipsis. Out of line, as few fields leave out the start of a row.
noinline fn placeElided(gpa: Allocator, area: *Area, line: *const LineCache.Line, row: wrap.Row, start: u32) Allocator.Error!void {
    const len = row.end - row.first;
    try area.levels.resize(gpa, len);
    try area.xs.resize(gpa, len);
    try area.advances.resize(gpa, len);
    const ellipsis_width = line.ellipsis_width orelse 0;
    const ellipsis_x = line.placeElided(row, ellipsis_width, area.levels.items, area.xs.items, area.advances.items);
    const head = row.headEnd() - row.first;
    const tail = row.tailStart() - row.first;
    for (area.glyphs.items, area.xs.items, 0..) |*glyph, x, index| {
        glyph.cluster -|= start;
        if (index < head or index >= tail) {
            glyph.x = x;
            continue;
        }
        glyph.x = if (index == head) ellipsis_x else ellipsis_x + ellipsis_width;
        glyph.advance = if (index == head) ellipsis_width else 0;
    }
}

/// The stretch of a text between two line terminators, as
/// `wrap.SegmentIterator` cuts the text a line is shaped from.
const Segment = struct {
    start: u32,
    /// Where its content ends, before the terminator.
    end: u32,
    /// Where the next one starts, or null after the last.
    next: ?u32,

    fn at(bytes: []const u8, start: u32) Segment {
        var end: usize = start;
        while (end < bytes.len) : (end += 1) {
            const terminator = Model.terminatorLength(bytes[end..]);
            if (terminator != 0) return .{ .start = start, .end = @intCast(end), .next = @intCast(end + terminator) };
        }
        return .{ .start = start, .end = @intCast(bytes.len), .next = null };
    }
};

/// The first break of `breaks` at `from` or after it at which a row must
/// end, or their count when none is left.
fn nextMandatory(breaks: []const wrap.Break, from: usize) usize {
    var index = from;
    while (index < breaks.len and !breaks[index].mandatory) index += 1;
    return index;
}

/// Gives the placeholder of the field of `state` the color a sheet's
/// `::placeholder` sets, and its selection the one `::selection` sets
/// behind it, over what its `Look` says, as a page's sheet stands over a
/// browser's own look of a field. The color of selected text stays the
/// text's, since a text paints in one color. The caret and the underline
/// of a composition take the color the sheet gives the text, where it is
/// not the look's.
fn followSheet(core: *Core, styles: *Styles, tape: *Tape, payload: u32, state: *State) Allocator.Error!void {
    const element: tree.Element = .{ .view = state.view, .node = state.box };
    if (styles.groupAt(state.view, state.box)) |group| {
        const color = core.groups.get(group).color;
        state.sheet_color = if (std.meta.eql(color, state.text_color)) null else color;
        if (state.sheet_color) |ink| if (state.composed.len() != 0) {
            tape.nodes.items(.paint)[state.underline].background = ink;
        };
    }
    if (state.is_placeholder) {
        const color = try pseudo_cascade.placeholderColorOf(styles, core, element);
        tape.texts.items[payload].color = color orelse state.look_placeholder_color;
    }
    const selection = try pseudo_cascade.selectionLookOf(styles, core, element, null);
    state.selection_color = switch (selection.background) {
        .color => |color| color,
        else => state.look_selection_color,
    };
}

/// Puts each element of the selection of the field of `state` over one
/// stretch of the line laid out at `line` of `flow` and moved to `origin`,
/// left to right, and the rest out of sight. The last one covers every
/// stretch that has no element of its own.
fn placeSelection(rects: []geometry.Rect, state: *const State, flow: Flow, origin: f32, line: geometry.Rect, scale: f32) void {
    const spans = state.spans.items;
    for (0..state.selection_slots) |k| {
        const node = state.selection + k;
        if (k >= spans.len) {
            rects[node] = flow.shownRect(.{ .x = origin, .y = line.y, .w = 0, .h = line.h });
            continue;
        }
        const last = if (k + 1 == state.selection_slots) spans[spans.len - 1] else spans[k];
        const left = flow.edgeAlong((origin + spans[k].left) * scale) / scale;
        const right = flow.edgeAlong((origin + last.right) * scale) / scale;
        rects[node] = flow.shownRect(.{ .x = left, .y = line.y, .w = right - left, .h = line.h });
    }
}

/// How thick a composition's underline is, in logical pixels.
const underline_width = 1;

/// The rectangle over the part `range` of a line laid out at `line` and
/// moved to `origin`, through the edges of its text.
fn rectOver(edges: []const caret.Edge, range: Model.Range, flow: Flow, origin: f32, line: geometry.Rect, scale: f32) geometry.Rect {
    const start = flow.edgeAlong((origin + caret.xOf(edges, range.start)) * scale) / scale;
    const end = flow.edgeAlong((origin + caret.xOf(edges, range.end)) * scale) / scale;
    return .{ .x = @min(start, end), .y = line.y, .w = @abs(end - start), .h = line.h };
}

/// `x` on the nearest device pixel.
fn snap(x: f32, scale: f32) f32 {
    return @round(x * scale) / scale;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Rect = geometry.Rect;

/// The keymap of the tests: the default bindings and a field's.
const test_keymap = input.default_keymap ++ keymap;

/// What the views of these tests share with the test: the text and the
/// model of the field, and what the bodies saw.
const Log = struct {
    gpa: Allocator,
    text: std.ArrayList(u8) = .empty,
    model: Model = .{},
    form_runs: u32 = 0,
    sibling_runs: u32 = 0,
    changes: u32 = 0,
    submits: u32 = 0,
    clicks: u32 = 0,
    /// What the area of `Chat` takes from the clipboard, and the picture
    /// and the files its results held.
    pastes: desktop.Contents = .initOne(.text),
    picture_format: ?desktop.Content = null,
    picture: std.ArrayList(u8) = .empty,
    files: std.ArrayList(u8) = .empty,
    /// The text dropped on `Basket` and not on its field.
    outside: std.ArrayList(u8) = .empty,
    /// Whether the field of `Form` hides its text, the classes a sheet
    /// styles it by, and its look.
    is_secret: bool = false,
    classes: []const Tape.Class = &.{},
    look: Look = .{},

    fn deinit(log: *Log) void {
        log.text.deinit(log.gpa);
        log.picture.deinit(log.gpa);
        log.files.deinit(log.gpa);
        log.outside.deinit(log.gpa);
    }
};

/// A page with a field 200 wide at (10, 10), above a button and a child
/// view that never changes. The field's text starts at x 19, past its
/// border and padding, and each character of the testing text stack is 7
/// wide.
const Form = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        const log = props.log;
        log.form_runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 4 });
        defer ui.close(page);
        const result = ui.textField(.named("name"), &log.model, .{
            .text = &log.text,
            .gpa = log.gpa,
            .placeholder = "Your name",
            .width = .{ .fixed = 200 },
            .is_secret = log.is_secret,
            .classes = log.classes,
            .look = log.look,
        });
        if (result.changed) log.changes += 1;
        if (result.submitted) log.submits += 1;
        const button = ui.open(.{ .id = .named("ok"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        ui.close(button);
        if (ui.wasClicked(button)) log.clicks += 1;
        _ = ui.mount(Sibling, .{ .log = log }, .{ .id = .named("sibling") });
    }

    const Sibling = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Sibling, ui: *Ui, props: Sibling.Props) !void {
            props.log.sibling_runs += 1;
            ui.write("beside", .{});
        }
    };
};

const name_field: Harness.Target = .{ .id = .named("name") };
/// Where the field's text starts in the window.
const text_x = 19;

/// The quad drawn in `color`, which a test expects to be the only one.
fn quadOf(driver: *const Harness.Driver, color: Color) !?Rect {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: ?Rect = null;
    for (records) |record| {
        if (record.kind != .quad or !std.meta.eql(record.color, color)) continue;
        try testing.expect(found == null);
        found = record.rect;
    }
    return found;
}

/// The x of the first glyph drawn, which is where the text starts on
/// screen once it is scrolled.
fn firstGlyphX(driver: *const Harness.Driver) !f32 {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var least = std.math.inf(f32);
    for (records) |record| {
        if (record.kind == .glyph and record.rect.y < 40) least = @min(least, record.rect.x);
    }
    return least;
}

/// A field and an area that fill a box, which fits what it holds.
const Fitted = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Fitted, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .id = .named("around") });
        defer ui.close(around);
        _ = ui.textField(.named("name"), &props.log.model, .{ .text = &props.log.text, .gpa = props.log.gpa });
        _ = ui.textArea(.named("message"), &props.log.model, .{ .text = &props.log.text, .gpa = props.log.gpa });
    }
};

fn openForm(harness: *Harness, log: *Log) !*Harness.Driver {
    return harness.openWindow(Form, .{ .log = log }, .{ .size = .{ .w = 400, .h = 300 } });
}

test "typing puts the text in at the caret, and runs only the field's view" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    const runs_before = log.sibling_runs;
    try window.typeText("hello");
    try testing.expectEqualStrings("hello", log.text.items);
    try testing.expectEqual(5, log.model.caret);
    try testing.expectEqual(1, log.changes);
    const frame = window.lastFrame().stats;
    try testing.expectEqual(1, frame.event_views);
    try testing.expectEqual(1, frame.views_rendered);
    try testing.expectEqual(runs_before, log.sibling_runs);

    const drawn = (try quadOf(window, (Look{}).caret)).?;
    try testing.expectEqual(text_x + (5 * 7), drawn.x);
    try testing.expectEqual(1, drawn.w);
    try testing.expectEqual((try window.find(name_field)).rect.h - 14, drawn.h);

    try window.key("left");
    try window.key("left");
    try window.typeText("XY");
    try testing.expectEqualStrings("helXYlo", log.text.items);
    try testing.expectEqual(5, log.model.caret);
}

test "a field takes no control characters and no line breaks from typed text" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("a\tb\nc\u{7f}\u{2028}é");
    try testing.expectEqualStrings("abcé", log.text.items);
}

test "the keys move the caret as a desktop text field does" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two three");
    const moves = [_]struct { []const u8, usize }{
        .{ "home", 0 },
        .{ "right", 1 },
        .{ "ctrl+right", 3 },
        .{ "ctrl+right", 7 },
        .{ "ctrl+left", 4 },
        .{ "left", 3 },
        .{ "end", 13 },
        .{ "right", 13 },
        .{ "ctrl+left", 8 },
        .{ "ctrl+home", 0 },
        .{ "left", 0 },
        .{ "ctrl+end", 13 },
    };
    inline for (moves) |step| {
        try window.key(step[0]);
        try testing.expectEqual(step[1], log.model.caret);
        try testing.expectEqual(step[1], log.model.anchor);
    }
    try testing.expectEqualStrings("one two three", log.text.items);
    try testing.expectEqual(1, log.changes);
}

test "the arrow keys move the caret in visual order across a run of Hebrew" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("ab \u{5d0}\u{5d1}\u{5d2} c");
    try window.key("home");
    const moves = [_]struct { []const u8, usize, f32 }{
        .{ "right", 1, 7 },
        .{ "right", 2, 14 },
        .{ "right", 3, 21 },
        .{ "right", 7, 28 },
        .{ "right", 5, 35 },
        .{ "right", 9, 42 },
        .{ "right", 10, 49 },
        .{ "right", 11, 56 },
        .{ "right", 11, 56 },
        .{ "left", 10, 49 },
        .{ "left", 9, 42 },
        .{ "left", 5, 35 },
        .{ "left", 7, 28 },
        .{ "left", 3, 21 },
        .{ "left", 2, 14 },
    };
    inline for (moves) |step| {
        try window.key(step[0]);
        try testing.expectEqual(step[1], log.model.caret);
        try testing.expectEqual(step[1], log.model.anchor);
        try testing.expectEqual(text_x + step[2], (try quadOf(window, (Look{}).caret)).?.x);
    }
    try window.key("shift+right");
    try testing.expectEqual(3, log.model.caret);
    try testing.expectEqual(2, log.model.anchor);
    try window.key("shift+right");
    try testing.expectEqual(5, log.model.caret);
    try window.key("left");
    try testing.expectEqual(2, log.model.caret);
}

test "Home and End take the caret to the ends of the line, whichever way the text there reads" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};

    try window.click(name_field);
    try window.typeText("\u{5d0}\u{5d1}\u{5d2} ab");
    try window.key("home");
    try testing.expectEqual(0, log.model.caret);
    try testing.expectEqual(text_x, (try quadOf(window, look.caret)).?.x);
    try window.key("end");
    try testing.expectEqual(9, log.model.caret);
    try testing.expectEqual(text_x + (6 * 7), (try quadOf(window, look.caret)).?.x);
    try window.key("home");
    try window.key("right");
    try testing.expectEqual(4, log.model.caret);
    try testing.expectEqual(text_x + 7, (try quadOf(window, look.caret)).?.x);
}

/// Every quad drawn in `color`, left to right, which the caller frees.
fn quadsOf(driver: *const Harness.Driver, color: Color) ![]Rect {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: std.ArrayList(Rect) = .empty;
    errdefer found.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind != .quad or !std.meta.eql(record.color, color)) continue;
        if (record.rect.w == 0) continue;
        try found.append(testing.allocator, record.rect);
    }
    std.sort.insertion(Rect, found.items, {}, struct {
        fn lessThan(_: void, a: Rect, b: Rect) bool {
            return a.x < b.x;
        }
    }.lessThan);
    return found.toOwnedSlice(testing.allocator);
}

test "a selection in mixed text paints each stretch of the line its part of the text covers" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};

    try window.click(name_field);
    try window.typeText("ab \u{5d0}\u{5d1}\u{5d2} c");
    try window.key("home");
    try window.key("right");
    for (0..3) |_| try window.key("shift+right");
    try testing.expectEqualStrings("b \u{5d0}", log.model.selected(log.text.items));
    const two = try quadsOf(window, look.selection);
    defer testing.allocator.free(two);
    try testing.expectEqualSlices(Rect, &.{
        .{ .x = text_x + 7, .y = two[0].y, .w = 14, .h = two[0].h },
        .{ .x = text_x + 35, .y = two[0].y, .w = 7, .h = two[0].h },
    }, two);
    try testing.expectEqual(null, try quadOf(window, look.caret));
    for (0..3) |_| try window.key("shift+right");
    const one = try quadsOf(window, look.selection);
    defer testing.allocator.free(one);
    try testing.expectEqualSlices(Rect, &.{.{ .x = text_x + 7, .y = one[0].y, .w = 42, .h = one[0].h }}, one);
}

test "shift with a move selects, and the selection shows behind the text" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};

    try window.click(name_field);
    try window.typeText("one two three");
    try testing.expectEqual(null, try quadOf(window, look.selection));

    try window.key("shift+left");
    try window.key("shift+left");
    try testing.expectEqualStrings("ee", log.model.selected(log.text.items));
    try window.key("ctrl+shift+left");
    try testing.expectEqualStrings("three", log.model.selected(log.text.items));
    const shown = (try quadOf(window, look.selection)).?;
    try testing.expectEqual(text_x + (8 * 7), shown.x);
    try testing.expectEqual(5 * 7, shown.w);

    try window.key("shift+home");
    try testing.expectEqualStrings("one two three", log.model.selected(log.text.items));
    try window.key("shift+right");
    try testing.expectEqualStrings("ne two three", log.model.selected(log.text.items));
    try window.key("ctrl+shift+end");
    try testing.expectEqualStrings("", log.model.selected(log.text.items));
    try window.key("ctrl+shift+home");
    try window.key("ctrl+shift+right");
    try testing.expectEqualStrings(" two three", log.model.selected(log.text.items));
    try window.key("home");
    try window.key("ctrl+shift+right");
    try testing.expectEqualStrings("one", log.model.selected(log.text.items));
    try window.key("shift+end");
    try window.key("ctrl+shift+left");
    try testing.expectEqualStrings("one two ", log.model.selected(log.text.items));

    try window.key("right");
    try testing.expectEqual(8, log.model.caret);
    try testing.expectEqual(8, log.model.anchor);
    try testing.expectEqual(null, try quadOf(window, look.selection));

    try window.key("ctrl+a");
    try testing.expectEqualStrings("one two three", log.model.selected(log.text.items));
    try testing.expectEqual(13, log.model.caret);
}

test "Backspace, Delete and typing replace the selection, and the word keys delete words" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two three");
    try window.key("ctrl+shift+left");
    try window.key("backspace");
    try testing.expectEqualStrings("one two ", log.text.items);
    try window.key("backspace");
    try testing.expectEqualStrings("one two", log.text.items);
    try window.key("ctrl+backspace");
    try testing.expectEqualStrings("one ", log.text.items);
    try window.key("home");
    try window.key("delete");
    try testing.expectEqualStrings("ne ", log.text.items);
    try window.key("ctrl+delete");
    try testing.expectEqualStrings(" ", log.text.items);

    try window.typeText("abc");
    try window.key("shift+left");
    try window.key("shift+left");
    try window.key("delete");
    try testing.expectEqualStrings("a ", log.text.items);
    try window.key("ctrl+a");
    try window.typeText("x");
    try testing.expectEqualStrings("x", log.text.items);
    try testing.expectEqual(1, log.model.caret);

    const changes = log.changes;
    try window.key("delete");
    try testing.expectEqual(changes, log.changes);
}

test "Enter submits the field, and Space types its space, where on a button both activate" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("a");
    try window.key("space");
    try window.typeText("b");
    try testing.expectEqualStrings("a b", log.text.items);
    try window.key("enter");
    try testing.expectEqual(1, log.submits);
    try testing.expectEqualStrings("a b", log.text.items);
    try testing.expectEqual(3, log.changes);

    try window.key("tab");
    try testing.expect(try window.isFocused(.{ .id = .named("ok") }));
    try window.key("space");
    try window.key("enter");
    try testing.expectEqual(2, log.clicks);
    try testing.expectEqualStrings("a b", log.text.items);
    try testing.expectEqual(1, log.submits);
}

/// A field 200 wide whose page reads right to left, as one in an element
/// with CSS's `direction: rtl` does.
const RtlForm = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *RtlForm, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.styleDirection(.right_to_left);
        const result = ui.textField(.named("name"), &log.model, .{
            .text = &log.text,
            .gpa = log.gpa,
            .placeholder = "Your name",
            .width = .{ .fixed = 200 },
        });
        if (result.changed) log.changes += 1;
    }
};

/// The left and right ends of the glyphs drawn in `color`.
fn glyphEnds(driver: *const Harness.Driver, color: Color) ![2]f32 {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var ends: [2]f32 = .{ std.math.inf(f32), -std.math.inf(f32) };
    for (records) |record| {
        if (record.kind != .glyph or !std.meta.eql(record.color, color)) continue;
        ends[0] = @min(ends[0], record.rect.x);
        ends[1] = @max(ends[1], record.rect.x + record.rect.w);
    }
    return ends;
}

test "a field that reads right to left puts its text, its caret and its placeholder at the right" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(RtlForm, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 } });
    const look: Look = .{};
    const box = (try window.find(name_field)).rect;
    const right = (box.x + box.w) - 9;

    const placeholder = try glyphEnds(window, look.placeholder);
    try testing.expectEqual(right - (9 * 7), placeholder[0]);
    try testing.expect(placeholder[1] <= right and placeholder[1] > right - 7);
    try window.key("tab");
    try testing.expectEqual(right - 1, (try quadOf(window, look.caret)).?.x);

    try window.typeText("abc");
    try testing.expectEqual(right - 21, (try glyphEnds(window, look.color))[0]);
    try testing.expectEqual(right - 21, (try quadOf(window, look.caret)).?.x);
    try window.key("home");
    try testing.expectEqual(0, log.model.caret);
    try testing.expectEqual(right - 1, (try quadOf(window, look.caret)).?.x);
    try window.key("left");
    try testing.expectEqual(2, log.model.caret);
    try testing.expectEqual(right - 7, (try quadOf(window, look.caret)).?.x);
    try window.key("shift+left");
    try testing.expectEqualStrings("c", log.model.selected(log.text.items));
    try window.key("end");
    try testing.expectEqual(3, log.model.caret);
    try testing.expectEqual(right - 21, (try quadOf(window, look.caret)).?.x);

    try window.key("ctrl+a");
    try window.typeText("\u{5d0}\u{5d1}\u{5d2}");
    try testing.expectEqual(right - 21, (try glyphEnds(window, look.color))[0]);
    try testing.expectEqual(right - 21, (try quadOf(window, look.caret)).?.x);
    try window.key("right");
    try testing.expectEqual(4, log.model.caret);
    try testing.expectEqual(right - 14, (try quadOf(window, look.caret)).?.x);
}

test "a field that reads right to left scrolls to keep the caret in view" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(RtlForm, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 } });
    const look: Look = .{};
    const box = (try window.find(name_field)).rect;
    const left = box.x + 9;
    const right = (box.x + box.w) - 9;

    try window.key("tab");
    try window.typeText("abcdefghijklmnopqrstuvwxyz0123456789ABCD");
    try testing.expectEqual(left, (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(left, try firstGlyphX(window));
    try window.key("home");
    try testing.expectEqual(right - 1, (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(right - (40 * 7), try firstGlyphX(window));
}

/// The point `x` past the start of the field's text, halfway down it, from
/// the field's top-left corner.
fn alongText(x: f32) Point {
    return .{ .x = (text_x - 10) + x, .y = 13 };
}

test "a click puts the caret at the boundary nearest the pointer" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("hello");
    for ([_]struct { f32, usize }{ .{ 16, 2 }, .{ 19, 3 }, .{ 1, 0 }, .{ 150, 5 } }) |click| {
        try harness.advance(.fromSeconds(1));
        try window.clickAt(name_field, alongText(click[0]));
        try testing.expectEqual(click[1], log.model.caret);
        try testing.expectEqual(click[1], log.model.anchor);
    }
}

/// A `Form` in a box fixed 30 from the window's left, in a view mounted 100
/// to the right of it.
const FixedForm = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *FixedForm, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .fill }));
        _ = ui.mount(Panel, .{ .log = props.log }, .{ .id = .named("panel") });
    }

    const Panel = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Panel, ui: *Ui, props: Panel.Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            const box = ui.open(.{ .position = .fixed, .inset = &.{ .left = .{ .fixed = 30 }, .top = .{ .fixed = 0 } } });
            defer ui.close(box);
            const log = props.log;
            _ = ui.textField(.named("name"), &log.model, .{ .text = &log.text, .gpa = log.gpa, .width = .{ .fixed = 200 }, .look = log.look });
        }
    };
};

test "a click puts the caret where the pointer is in a field that a mounted view fixes to the window" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(FixedForm, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 } });

    try testing.expectEqual(30, (try window.find(name_field)).rect.x);
    try window.click(name_field);
    try window.typeText("hello");
    for ([_]struct { f32, usize }{ .{ 16, 2 }, .{ 1, 0 }, .{ 150, 5 } }) |click| {
        try harness.advance(.fromSeconds(1));
        try window.clickAt(name_field, alongText(click[0]));
        try testing.expectEqual(click[1], log.model.caret);
    }
}

test "a double click selects the word under the pointer, and a triple click the whole line" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two, three");
    try harness.advance(.fromSeconds(1));
    const on_two = alongText((6 * 7) + 5);
    try window.clickAt(name_field, on_two);
    try testing.expectEqual(7, log.model.caret);
    try window.clickAt(name_field, on_two);
    try testing.expectEqualStrings("two", log.model.selected(log.text.items));
    try testing.expectEqual(7, log.model.caret);
    try window.clickAt(name_field, on_two);
    try testing.expectEqualStrings("one two, three", log.model.selected(log.text.items));
    try testing.expectEqual(14, log.model.caret);

    const pairs = [_]struct { f32, []const u8 }{ .{ (7 * 7) + 2, "," }, .{ (8 * 7) + 2, " " }, .{ 150, "three" }, .{ -5, "one" } };
    for (pairs) |pair| {
        try harness.advance(.fromSeconds(1));
        try window.clickAt(name_field, alongText(pair[0]));
        try window.clickAt(name_field, alongText(pair[0]));
        try testing.expectEqualStrings(pair[1], log.model.selected(log.text.items));
    }
    const shown = (try quadOf(window, (Look{}).selection)).?;
    try testing.expectEqual(text_x, shown.x);
    try testing.expectEqual(3 * 7, shown.w);
}

test "a drag selects from where the button went down to the pointer, either way" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two three");
    const corner = (try window.find(name_field)).rect;
    const from: Point = .{ .x = corner.x + alongText(0).x, .y = corner.y + alongText(0).y };
    try window.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
    });
    try window.moveTo(.{ .x = from.x + (3 * 7), .y = from.y });
    try testing.expectEqualStrings("one", log.model.selected(log.text.items));
    try window.moveTo(.{ .x = from.x + (7 * 7), .y = from.y });
    try testing.expectEqualStrings("one two", log.model.selected(log.text.items));
    try window.release();
    try testing.expectEqualStrings("one two", log.model.selected(log.text.items));

    try window.dragAt(name_field, alongText(4 * 7), .{ .x = 5 * 7, .y = 0 }, 3);
    try testing.expectEqualStrings("two t", log.model.selected(log.text.items));
    try testing.expectEqual(9, log.model.caret);
    try testing.expectEqual(4, log.model.anchor);
    try window.dragAt(name_field, alongText(9 * 7), .{ .x = -7 * 7, .y = 4 }, 4);
    try testing.expectEqualStrings("e two t", log.model.selected(log.text.items));
    try testing.expectEqual(2, log.model.caret);
    try window.dragAt(name_field, alongText(0), .{ .x = 900, .y = 400 }, 2);
    try testing.expectEqualStrings("one two three", log.model.selected(log.text.items));
    try testing.expectEqual(1, log.changes);
}

test "a box that fits a field and an area is no wider for what they hold" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    try log.text.appendSlice(testing.allocator, "as long as this");
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Fitted, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 } });

    // The padding and the border of each, 9 on both sides.
    try testing.expectEqual(18, (try window.find(.{ .id = .named("around") })).rect.w);
}

test "copy, cut and paste go through the clipboard, on the keys of the desktop's fields" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two three");
    try window.key("ctrl+c");
    try testing.expectEqual(null, window.takeCopy(.clipboard));
    try window.key("ctrl+shift+left");
    try window.key("ctrl+c");
    try testing.expectEqualStrings("three", window.takeCopy(.clipboard).?);
    try window.key("ctrl+insert");
    try testing.expectEqualStrings("three", window.takeCopy(.clipboard).?);
    try window.key("ctrl+x");
    try testing.expectEqualStrings("three", window.takeCopy(.clipboard).?);
    try testing.expectEqualStrings("one two ", log.text.items);

    try window.key("home");
    try window.key("ctrl+v");
    try window.paste(.clipboard, "3 ");
    try testing.expectEqualStrings("3 one two ", log.text.items);
    try testing.expectEqual(2, log.model.caret);
    try window.key("shift+end");
    try window.key("shift+delete");
    try testing.expectEqualStrings("one two ", window.takeCopy(.clipboard).?);
    try window.key("shift+insert");
    try window.paste(.clipboard, "pasted");
    try testing.expectEqualStrings("3 pasted", log.text.items);
    try window.expectText("3 pasted");
    try testing.expectError(error.PasteNotRequested, window.paste(.clipboard, "unasked"));
}

test "a paste and a long commit go in as typed text, without what a line cannot show" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("[]");
    try window.key("left");
    try window.key("ctrl+v");
    try window.paste(.clipboard, "first line\nsecond\tline\u{2029}");
    try testing.expectEqualStrings("[first linesecondline]", log.text.items);
    try testing.expectEqual(21, log.model.caret);
    const long = "a commit longer than thirty-two bytes";
    try window.act(&.{.{ .commit = long }});
    try testing.expectEqualStrings("[first linesecondline" ++ long ++ "]", log.text.items);
    try window.key("ctrl+a");
    try window.key("ctrl+v");
    try window.paste(.clipboard, "\n");
    try testing.expectEqualStrings("", log.text.items);
}

test "a settled selection goes on the primary selection, and the middle button pastes it at the pointer" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two three");
    _ = window.takeCopy(.primary);
    try harness.advance(.fromSeconds(1));
    try window.clickAt(name_field, alongText((5 * 7) + 2));
    try testing.expectEqual(null, window.takeCopy(.primary));
    try window.clickAt(name_field, alongText((5 * 7) + 2));
    try testing.expectEqualStrings("two", window.takeCopy(.primary).?);
    try window.key("shift+right");
    try testing.expectEqualStrings("two ", window.takeCopy(.primary).?);
    try window.dragAt(name_field, alongText(0), .{ .x = 3 * 7, .y = 0 }, 3);
    try testing.expectEqualStrings("one", window.takeCopy(.primary).?);
    try testing.expectEqual(null, window.takeCopy(.clipboard));

    try window.clickWith(name_field, .middle);
    try window.paste(.primary, "!");
    try testing.expectEqualStrings("one two three!", log.text.items);
    try harness.advance(.fromSeconds(1));
    const at = (try window.find(name_field)).rect;
    try window.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = at.x + alongText(3 * 7).x, .y = at.y + 10 }, .button = .middle, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = at.x + alongText(3 * 7).x, .y = at.y + 10 }, .button = .middle, .pressed = false } },
    });
    try window.paste(.primary, ",");
    try testing.expectEqualStrings("one, two three!", log.text.items);
}

/// The quads in the color of the field's text: the underline of a
/// composition, which is one pixel tall, and the caret.
const Marks = struct {
    underline: ?Rect = null,
    caret: ?Rect = null,

    fn of(driver: *const Harness.Driver) !Marks {
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        var marks: Marks = .{};
        for (records) |record| {
            if (record.kind != .quad or !std.meta.eql(record.color, (Look{}).color)) continue;
            if (record.rect.h == underline_width) marks.underline = record.rect else marks.caret = record.rect;
        }
        return marks;
    }
};

test "what an input method composes shows at the caret, underlined, and goes in only when it commits" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};

    try window.click(name_field);
    try window.typeText("ab");
    try window.key("left");
    try window.act(&.{.{ .preedit = .{ .text = "xyz", .cursor = .{ .begin = 3, .end = 3 } } }});
    try window.expectText("axyzb");
    try testing.expectEqualStrings("ab", log.text.items);
    var marks: Marks = try .of(window);
    try testing.expectEqual(text_x + 7, marks.underline.?.x);
    try testing.expectEqual(3 * 7, marks.underline.?.w);
    try testing.expectEqual(marks.caret.?.y + marks.caret.?.h - 1, marks.underline.?.y);
    try testing.expectEqual(text_x + (4 * 7), marks.caret.?.x);

    try window.act(&.{.{ .preedit = .{ .text = "xyz", .cursor = .{ .begin = 0, .end = 2 } } }});
    const highlighted = (try quadOf(window, look.selection)).?;
    try testing.expectEqual(text_x + 7, highlighted.x);
    try testing.expectEqual(2 * 7, highlighted.w);
    try testing.expectEqual(text_x + (3 * 7), (try Marks.of(window)).caret.?.x);
    try window.act(&.{.{ .preedit = .{ .text = "xyz", .cursor = null } }});
    marks = try .of(window);
    try testing.expectEqual(null, marks.caret);
    try testing.expectEqual(3 * 7, marks.underline.?.w);

    try window.act(&.{.{ .commit = "XY" }});
    try testing.expectEqualStrings("aXYb", log.text.items);
    try testing.expectEqual(3, log.model.caret);
    try window.expectText("aXYb");
    marks = try .of(window);
    try testing.expectEqual(null, marks.underline);
    try testing.expectEqual(text_x + (3 * 7), marks.caret.?.x);

    try window.act(&.{.{ .preedit = .{ .text = "q" } }});
    try window.expectText("aXYqb");
    try window.click(.{ .id = .named("ok") });
    try window.expectText("aXYb");
}

test "a click inside a composition finds its place in the author's text" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("ab");
    try window.act(&.{.{ .preedit = .{ .text = "xyz" } }});
    for ([_]struct { f32, usize }{ .{ 5 * 7, 2 }, .{ 2 * 7, 1 }, .{ 4 * 7, 1 }, .{ 0, 0 } }) |click| {
        try window.key("home");
        try window.key("right");
        try window.expectText("axyzb");
        try harness.advance(.fromSeconds(1));
        try window.clickAt(name_field, alongText(click[0]));
        try testing.expectEqual(click[1], log.model.caret);
    }
}

test "the input method hears where the focused field draws its caret" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const asked = &window.window.core.text_input;
    try testing.expectEqual(null, asked.textInput());

    try window.click(name_field);
    try window.typeText("ab");
    const drawn = (try Marks.of(window)).caret.?;
    try testing.expectEqual(text_x + (2 * 7), drawn.x);
    try testing.expectEqual(drawn, asked.textInput().?.caret);
    try window.key("home");
    try testing.expectEqual((try Marks.of(window)).caret.?, asked.textInput().?.caret);
    try window.key("tab");
    try testing.expectEqual(null, asked.textInput());
    try window.key("shift+tab");
    try testing.expectEqual(0, window.lastFrame().stats.views_rendered);
    try testing.expectEqual((try Marks.of(window)).caret.?, asked.textInput().?.caret);
    try window.click(.{ .id = .named("ok") });
    try testing.expectEqual(null, asked.textInput());
}

test "the focus shows and hides the caret and the selection, and runs no body" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};

    try window.click(name_field);
    try window.typeText("one two");
    try window.key("left");
    try window.key("right");
    try testing.expectEqual(text_x + (7 * 7), (try quadOf(window, look.caret)).?.x);
    const runs = log.form_runs;

    try window.key("tab");
    try testing.expect(try window.isFocused(.{ .id = .named("ok") }));
    try testing.expectEqual(null, try quadOf(window, look.caret));
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try testing.expectEqual(0, window.lastFrame().allocated_bytes);
    try window.key("shift+tab");
    try testing.expectEqual(text_x + (7 * 7), (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try testing.expectEqual(runs, log.form_runs);

    try window.key("shift+left");
    try testing.expectEqual(null, try quadOf(window, look.caret));
    try testing.expectEqual(7, (try quadOf(window, look.selection)).?.w);
    const selected_runs = log.form_runs;
    try window.key("tab");
    try testing.expectEqual(null, try quadOf(window, look.selection));
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try window.key("shift+tab");
    try testing.expectEqual(7, (try quadOf(window, look.selection)).?.w);
    try testing.expectEqual(null, try quadOf(window, look.caret));
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try testing.expectEqual(selected_runs, log.form_runs);
}

test "a blink draws again where the caret stands and not the rest of the field, also under a sheet" {
    for ([_]?[]const u8{ null, ".other { color: #f00 }" }) |sheet| {
        var log: Log = .{ .gpa = testing.allocator };
        defer log.deinit();
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
        defer harness.deinit();
        const window = try harness.openWindow(Form, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 }, .has_damage = true, .sheet = sheet });
        const half: i64 = (Look{}).blink.cycle_ms / 2;
        try window.click(name_field);
        try window.typeText("abc");
        const shown = (try Marks.of(window)).caret.?;
        const drawn = &window.window.core.scene;
        for (0..2) |_| {
            drawn.damage.clear();
            try harness.advance(.fromMilliseconds(half));
            try testing.expect(drawn.damage.holds(.of(shown, drawn.scale, drawn.pixelSize())));
            const start: Rect = .{ .x = text_x, .y = shown.y, .w = 7, .h = shown.h };
            for (drawn.damage.rects()) |rect| try testing.expect(!rect.overlaps(.of(start, drawn.scale, drawn.pixelSize())));
        }
    }
}

test "the caret blinks on the window's clock, runs no body, and stays shown once it times out" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};
    const half: i64 = look.blink.cycle_ms / 2;

    try window.click(name_field);
    try window.typeText("abc");
    const runs = log.form_runs;
    try testing.expectEqual(Io.Timestamp.fromNanoseconds(half * std.time.ns_per_ms), nextBlink(&window.window.core).?);
    try harness.advance(.fromMilliseconds(half - 1));
    try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(0, window.lastFrame().frames);
    for (0..4) |_| {
        try harness.advance(.fromMilliseconds(1));
        try testing.expectEqual(null, try quadOf(window, look.caret));
        try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, window.lastFrame().stats);
        try testing.expectEqual(1, window.lastFrame().frames);
        try testing.expectEqual(0, window.lastFrame().allocated_bytes);
        try harness.advance(.fromMilliseconds(half));
        try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, look.caret)).?.x);
        try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, window.lastFrame().stats);
        try harness.advance(.fromMilliseconds(half - 1));
    }
    try testing.expectEqual(runs, log.form_runs);
    try testing.expectEqual(runs, log.form_runs);

    try harness.advance(.fromMilliseconds(look.blink.timeout_ms));
    try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(null, nextBlink(&window.window.core));
    try harness.advance(.fromMilliseconds(half));
    try testing.expectEqual(0, window.lastFrame().frames);
    try window.key("left");
    try testing.expect(nextBlink(&window.window.core) != null);
    try harness.advance(.fromMilliseconds(half));
    try testing.expectEqual(null, try quadOf(window, look.caret));
    try window.key("tab");
    try testing.expectEqual(null, nextBlink(&window.window.core));
}

test Blink {
    const ms = std.time.ns_per_ms;
    const blink: Blink = .{ .cycle_ms = 1000, .timeout_ms = 2600 };
    for ([_]struct { i64, bool, ?i64 }{
        .{ 0, true, 500 },
        .{ 499, true, 500 },
        .{ 500, false, 1000 },
        .{ 1999, false, 2000 },
        .{ 2000, true, 2500 },
        .{ 2500, false, 2600 },
        .{ 2600, true, null },
        .{ 9000, true, null },
    }) |step| {
        try testing.expectEqual(step[1], blink.isShownAfter(step[0] * ms));
        try testing.expectEqual(if (step[2]) |next| next * ms else null, blink.nextChangeAfter(step[0] * ms));
    }
    try testing.expectEqual(null, (Blink{ .cycle_ms = 1000, .timeout_ms = 2200 }).nextChangeAfter(2000 * ms));
    try testing.expect(Blink.steady.isShownAfter(700 * ms));
    try testing.expectEqual(null, Blink.steady.nextChangeAfter(0));
}

test "the pointer shows an I-beam over a field" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.hover(name_field);
    try testing.expectEqual(.text, window.cursor());
    try window.hover(.{ .id = .named("ok") });
    try testing.expectEqual(.default, window.cursor());
}

test "the text scrolls sideways to keep the caret in view" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};
    const shown = 182;

    try window.click(name_field);
    try window.typeText("abcdefghijklmnopqrstuvwxyz0123456789ABCD");
    const scroll = (40 * 7 + 1) - shown;
    try testing.expectEqual(text_x - scroll, try firstGlyphX(window));
    try testing.expectEqual(text_x + shown - 1, (try quadOf(window, look.caret)).?.x);

    try window.key("left");
    try window.key("left");
    try testing.expectEqual(text_x - scroll, try firstGlyphX(window));
    try window.key("home");
    try testing.expectEqual(text_x, try firstGlyphX(window));
    try testing.expectEqual(text_x, (try quadOf(window, look.caret)).?.x);

    try window.key("end");
    const y = (try window.find(name_field)).center().y;
    const at: Point = .{ .x = text_x + 10, .y = y };
    try window.act(&.{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(@divFloor(scroll + 10 + 3, 7), log.model.caret);

    try window.key("ctrl+a");
    try window.key("backspace");
    try testing.expectEqual(text_x, (try quadOf(window, look.caret)).?.x);
}

test "a field keeps a text of many words on one row, which scrolls" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const height = (try window.find(name_field)).rect.h;
    try window.click(name_field);
    try window.typeText("one two three four five six seven eight nine ten");
    try testing.expectEqual(height, (try window.find(name_field)).rect.h);
}

test "the caret shows only while the field has the focus, and the placeholder while it is empty" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    const look: Look = .{};

    try testing.expectEqual(null, try quadOf(window, look.caret));
    try testing.expectEqual(text_x, try firstGlyphX(window));
    const records = try window.records(testing.allocator);
    defer testing.allocator.free(records);
    var placeholder_glyphs: usize = 0;
    for (records) |record| {
        if (record.kind == .glyph and std.meta.eql(record.color, look.placeholder)) placeholder_glyphs += 1;
    }
    try testing.expectEqual("Your name".len - 1, placeholder_glyphs);

    try window.key("tab");
    try testing.expect(try window.isFocused(name_field));
    try testing.expectEqual(text_x, (try quadOf(window, look.caret)).?.x);
    try window.click(.{ .id = .named("sibling") });
    try testing.expectEqual(null, try quadOf(window, look.caret));
}

test "a warm frame with a focused field allocates nothing" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("warm");
    try testing.expect(window.lastFrame().allocations > 0);
    try window.key("shift+left");
    for (0..3) |_| {
        window.window.invalidate();
        try window.settle();
        try testing.expectEqual(1, window.lastFrame().frames);
        try testing.expectEqual(0, window.lastFrame().allocated_bytes);
    }
}

/// The bullets that stand for `count` grapheme clusters.
fn bullets(comptime count: usize) []const u8 {
    const shown = comptime made: {
        var shown: [count * secret_mask.len]u8 = undefined;
        for (0..count) |i| @memcpy(shown[i * secret_mask.len ..][0..secret_mask.len], secret_mask);
        break :made shown;
    };
    return &shown;
}

test "a secret field shows a bullet for each character, and its caret and selection stand on them" {
    var log: Log = .{ .gpa = testing.allocator, .is_secret = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    try window.expectText("Your name");

    try window.click(name_field);
    try window.typeText("pe\u{301}ss");
    try testing.expectEqualStrings("pe\u{301}ss", log.text.items);
    try window.expectText(bullets(4));
    try window.expectNoText("pe\u{301}ss");
    try testing.expectEqual(text_x + (4 * 7), (try Marks.of(window)).caret.?.x);

    try window.key("left");
    try testing.expectEqual(5, log.model.caret);
    try testing.expectEqual(text_x + (3 * 7), (try Marks.of(window)).caret.?.x);
    try harness.advance(.fromSeconds(1));
    try window.clickAt(name_field, alongText(2 * 7));
    try testing.expectEqual("pe\u{301}".len, log.model.caret);
    try window.key("shift+end");
    const selected = (try quadOf(window, (Look{}).selection)).?;
    try testing.expectEqual(text_x + (2 * 7), selected.x);
    try testing.expectEqual(2 * 7, selected.w);

    try window.typeText("t");
    try testing.expectEqualStrings("pe\u{301}t", log.text.items);
    try window.act(&.{.{ .preedit = .{ .text = "xyz", .cursor = .{ .begin = 3, .end = 3 } } }});
    try window.expectText(bullets(6));
    try window.expectNoText("pe\u{301}txyz");
    const marks: Marks = try .of(window);
    try testing.expectEqual(text_x + (3 * 7), marks.underline.?.x);
    try testing.expectEqual(3 * 7, marks.underline.?.w);
    try testing.expectEqual(text_x + (6 * 7), marks.caret.?.x);
    try window.act(&.{.{ .commit = "xyz" }});
    try testing.expectEqualStrings("pe\u{301}txyz", log.text.items);
    try window.expectText(bullets(6));
}

test "copy and cut of a secret field leave the clipboard as it was, and a paste goes in" {
    var log: Log = .{ .gpa = testing.allocator, .is_secret = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("correct horse");
    try window.key("ctrl+left");
    try testing.expectEqual(0, log.model.caret);
    try window.key("ctrl+shift+right");
    try testing.expectEqual(13, log.model.caret);
    try testing.expectEqual(null, window.takeCopy(.primary));
    try window.key("ctrl+c");
    try window.key("ctrl+insert");
    try testing.expectEqual(null, window.takeCopy(.clipboard));
    try window.key("ctrl+x");
    try window.key("shift+delete");
    try testing.expectEqual(null, window.takeCopy(.clipboard));
    try testing.expectEqualStrings("correct horse", log.text.items);

    try window.key("home");
    try harness.advance(.fromSeconds(1));
    try window.clickAt(name_field, alongText(3 * 7));
    try window.clickAt(name_field, alongText(3 * 7));
    try testing.expectEqual(Model.Range{ .start = 0, .end = 13 }, log.model.selection(log.text.items));
    try testing.expectEqual(null, window.takeCopy(.primary));

    try window.key("ctrl+v");
    try window.paste(.clipboard, "battery staple");
    try testing.expectEqualStrings("battery staple", log.text.items);
    try window.expectText(bullets(14));
    try window.key("left");
    try window.key("ctrl+backspace");
    try testing.expectEqualStrings("e", log.text.items);
}

test "a tool that reads the window finds a secret field as a password input, and not its text" {
    var log: Log = .{ .gpa = testing.allocator, .is_secret = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    try window.enableAccessibility();
    const field: Harness.Accessible = .{ .role = .password_input, .name = "Your name" };
    _ = try window.findAccessible(field);
    try window.invoke(field, .focus);
    try window.typeText("hunter2");
    _ = try window.findAccessible(field);
    _ = try window.findAccessible(.{ .role = .label, .name = bullets(7) });
    try testing.expectError(error.TargetNotFound, window.findAccessible(.{ .role = .label, .name = "hunter2" }));
    for (window.window.core.views.items(.tape)) |*tape| {
        try testing.expectEqual(null, std.mem.find(u8, tape.bytes.items, "hunter"));
    }
}

test "the bytes a secret field lets go are zeroed" {
    var log: Log = .{ .gpa = testing.allocator, .is_secret = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("hunter2");
    try window.key("backspace");
    try window.key("backspace");
    try testing.expectEqualStrings("hunte", log.text.items);
    try testing.expect(std.mem.allEqual(u8, log.text.allocatedSlice()[5..7], 0));
    try window.key("ctrl+a");
    try window.typeText("x");
    try testing.expectEqualStrings("x", log.text.items);
    try testing.expect(std.mem.allEqual(u8, log.text.allocatedSlice()[1..7], 0));
}

test "a warm frame with a focused secret field allocates nothing" {
    var log: Log = .{ .gpa = testing.allocator, .is_secret = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("warm");
    try window.key("shift+left");
    for (0..3) |_| {
        window.window.invalidate();
        try window.settle();
        try testing.expectEqual(1, window.lastFrame().frames);
        try testing.expectEqual(0, window.lastFrame().allocated_bytes);
    }
}

/// What the views of the test of focusing a field share with the test.
const FocusLog = struct {
    gpa: Allocator,
    filter: std.ArrayList(u8) = .empty,
    filter_model: Model = .{},
    draft: std.ArrayList(u8) = .empty,
    draft_model: Model = .{},
    is_room_open: bool = false,
    /// The field a view is to give the focus, as the client's state says.
    wants: enum { none, filter, composer } = .none,

    fn deinit(log: *FocusLog) void {
        log.filter.deinit(log.gpa);
        log.draft.deinit(log.gpa);
    }
};

const find_room: input.Action = .named("test.find_room");
const focus_keymap = chat_keymap ++ input.keymap(.{.{ "ctrl+k", find_room }});

/// A root that takes Ctrl+K and a click that opens a room, a list view that
/// holds a filter field, and a room view, mounted when the room opens, that
/// holds a composer. The field that wants the focus takes it in the event
/// pass of the frame after, by its node.
const Rooms = struct {
    pub const Props = struct { log: *FocusLog };

    pub fn render(_: *Rooms, ui: *Ui, props: Props) !void {
        const log = props.log;
        if (ui.wasAction(find_room)) log.wants = .filter;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 4 });
        defer ui.close(page);
        const open_room = ui.open(.{ .id = .named("open-room"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        ui.close(open_room);
        if (ui.wasClicked(open_room)) {
            log.is_room_open = true;
            log.wants = .composer;
        }
        _ = ui.mount(List, .{ .log = log, .wants_focus = log.wants == .filter }, .{ .id = .named("list") });
        if (log.is_room_open) _ = ui.mount(Room, .{ .log = log, .wants_focus = log.wants == .composer }, .{ .id = .named("room") });
    }

    const List = struct {
        pub const Props = struct { log: *FocusLog, wants_focus: bool };

        pub fn render(_: *List, ui: *Ui, props: List.Props) !void {
            const log = props.log;
            // The field is not the view's root, which a node that named
            // the wrong element would hit.
            const column = ui.open(.{});
            defer ui.close(column);
            ui.write("Rooms", .{});
            const result = ui.textField(.named("filter"), &log.filter_model, .{ .text = &log.filter, .gpa = log.gpa, .width = .{ .fixed = 200 } });
            if (log.wants == .filter) ui.runNextFrame(.named("focus"));
            if (ui.isDue(.named("focus"))) {
                ui.focus(result.node);
                log.wants = .none;
            }
        }
    };

    const Room = struct {
        pub const Props = struct { log: *FocusLog, wants_focus: bool };

        pub fn render(_: *Room, ui: *Ui, props: Room.Props) !void {
            const log = props.log;
            const column = ui.open(.{});
            defer ui.close(column);
            ui.write("Room", .{});
            const result = ui.textArea(.named("composer"), &log.draft_model, .{ .text = &log.draft, .gpa = log.gpa, .width = .{ .fixed = 200 } });
            if (log.wants == .composer) ui.runNextFrame(.named("focus"));
            if (ui.isDue(.named("focus"))) {
                ui.focus(result.node);
                log.wants = .none;
            }
        }
    };
};

test "a view gives a field the focus by its node, on a key and as the field first appears" {
    var log: FocusLog = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &focus_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Rooms, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 } });
    const filter: Harness.Target = .{ .id = .named("filter") };
    const composer: Harness.Target = .{ .id = .named("composer") };

    try testing.expect(!try window.isFocused(filter));
    try window.key("ctrl+k");
    try harness.advance(.zero);
    try testing.expect(try window.isFocused(filter));
    try window.typeText("zig");
    try testing.expectEqualStrings("zig", log.filter.items);

    try window.click(.{ .id = .named("open-room") });
    try harness.advance(.zero);
    try testing.expect(try window.isFocused(composer));
    try window.typeText("hello");
    try testing.expectEqualStrings("hello", log.draft.items);

    try window.key("ctrl+k");
    try harness.advance(.zero);
    try testing.expect(try window.isFocused(filter));
    try testing.expectEqual(.none, log.wants);
    try testing.expect(!window.window.hasFrameTimers());
}

/// A page with a required field that a sheet styles by its class, and a
/// button to move the focus to.
const RequiredForm = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *RequiredForm, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 4 });
        defer ui.close(page);
        _ = ui.textField(.named("name"), &log.model, .{
            .text = &log.text,
            .gpa = log.gpa,
            .placeholder = "Your name",
            .width = .{ .fixed = 200 },
            .classes = &.{.named("name")},
            .required = true,
        });
        const button = ui.open(.{ .id = .named("ok"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        ui.close(button);
    }
};

const required_sheet =
    \\.name:user-invalid { background-color: #ffe4e6 }
    \\.name:placeholder-shown:required:invalid { border-color: #a16207 }
    \\.name::placeholder { color: #15803d }
    \\.name::selection { background-color: #f0abfc }
;

/// How many glyphs are drawn in `color`.
fn glyphsIn(driver: *const Harness.Driver, color: Color) !usize {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .glyph and std.meta.eql(record.color, color)) count += 1;
    }
    return count;
}

/// Whether a record is drawn in `color`.
fn hasRecordIn(driver: *const Harness.Driver, color: Color) !bool {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (std.meta.eql(record.color, color) or std.meta.eql(record.border_color, color)) return true;
    }
    return false;
}

test "a required field shows :user-invalid once the user leaves it empty, and a sheet colors its placeholder and selection" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(RequiredForm, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = required_sheet });
    const invalid_background: Color = .rgb(0xffe4e6);
    try testing.expectEqual("Your name".len - 1, try glyphsIn(window, .rgb(0x15803d)));
    try testing.expect(try hasRecordIn(window, .rgb(0xa16207)));
    try testing.expect(!try hasRecordIn(window, invalid_background));

    try window.click(name_field);
    try testing.expect(!try hasRecordIn(window, invalid_background));
    try window.click(.{ .id = .named("ok") });
    try testing.expect(try hasRecordIn(window, invalid_background));

    try window.click(name_field);
    try window.typeText("Ada");
    try testing.expect(!try hasRecordIn(window, invalid_background));
    try testing.expect(!try hasRecordIn(window, .rgb(0xa16207)));
    try window.key("shift+left");
    try testing.expect((try quadOf(window, .rgb(0xf0abfc))) != null);
    try testing.expectEqual(null, try quadOf(window, (Look{}).selection));
}

test "a sheet's caret-color and accent-color paint the caret and the selection, and follow the desktop's scheme with no body run" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ":root { color-scheme: light dark; caret-color: light-dark(#ff0000, #00ff00); accent-color: light-dark(#0000ff, AccentColor) }",
    });
    try window.click(name_field);
    try window.typeText("abc");
    try testing.expect(try quadOf(window, .rgb(0xff0000)) != null);
    try testing.expectEqual(null, try quadOf(window, (Look{}).caret));
    try window.key("shift+left");
    try testing.expect(try quadOf(window, .{ .r = 0, .g = 0, .b = 0xff, .a = selection_alpha }) != null);

    const runs = log.form_runs;
    window.window.setDesktopPreferences(.{ .color_scheme = .dark, .accent_color = .rgb(0x1c71d8) });
    try window.settle();
    try testing.expectEqual(runs, log.form_runs);
    try testing.expect(try quadOf(window, .{ .r = 0x1c, .g = 0x71, .b = 0xd8, .a = selection_alpha }) != null);
    try window.key("right");
    try testing.expect(try quadOf(window, .rgb(0x00ff00)) != null);
}

test "a caret and a selection show each color of a transition in the frame that reaches it, with no body run (css-ui-4 §caret-color)" {
    var log: Log = .{ .gpa = testing.allocator, .classes = &.{.named("field")} };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".field { caret-color: #ff0000; accent-color: #ff0000; transition: all 1s linear } .field:hover { caret-color: #0000ff; accent-color: #0000ff }",
    });
    try window.focus(name_field);
    try window.typeText("abc");
    try testing.expect(try quadOf(window, .rgb(0xff0000)) != null);
    const runs = log.form_runs;
    try window.hover(name_field);
    try harness.advance(.fromMilliseconds(200));
    try testing.expect(try quadOf(window, .rgb(0xcc0033)) != null);
    try window.key("shift+left");
    const shown = log.form_runs;
    try testing.expect(try quadOf(window, .{ .r = 0xcc, .g = 0, .b = 0x33, .a = selection_alpha }) != null);
    try harness.advance(.fromMilliseconds(200));
    try testing.expect(try quadOf(window, .{ .r = 0x99, .g = 0, .b = 0x66, .a = selection_alpha }) != null);
    try harness.advance(.fromMilliseconds(700));
    try testing.expect(try quadOf(window, .{ .r = 0, .g = 0, .b = 0xff, .a = selection_alpha }) != null);
    try testing.expectEqual(shown, log.form_runs);
    try testing.expect(shown > runs);
}

test "the rule of a placeholder behind @media applies while its condition holds, and follows the desktop's scheme with no body run" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(RequiredForm, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = "@media (prefers-color-scheme: dark) { .name::placeholder { color: #15803d } }",
    });
    try testing.expectEqual(0, try glyphsIn(window, .rgb(0x15803d)));
    const runs = log.form_runs;
    window.window.setDesktopPreferences(.{ .color_scheme = .dark });
    try window.settle();
    try testing.expectEqual("Your name".len - 1, try glyphsIn(window, .rgb(0x15803d)));
    window.window.setDesktopPreferences(.{ .color_scheme = .light });
    try window.settle();
    try testing.expectEqual(0, try glyphsIn(window, .rgb(0x15803d)));
    try testing.expectEqual(runs, log.form_runs);
}

/// The text record of the field `target` names, as the last restyle left
/// it: its font, size and color.
fn shapedOf(driver: *const Harness.Driver, target: Harness.Target) !Tape.Text {
    const core = &driver.window.core;
    const state = core.text_fields.states.getPtr((try driver.find(target)).key).?;
    const tape = &core.views.items(.tape)[state.view];
    return tape.texts.items[tape.nodes.items(.payload)[state.text]];
}

/// The distance between the first two glyphs drawn in the field, which is
/// half the font size in the testing text stack.
fn advanceOf(driver: *const Harness.Driver) !f32 {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var xs: [2]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph or count == 2) continue;
        xs[count] = record.rect.x;
        count += 1;
    }
    try testing.expectEqual(2, count);
    return xs[1] - xs[0];
}

test "a sheet's color, size, family and weight on a field's box reach its text and its placeholder" {
    var log: Log = .{ .gpa = testing.allocator, .classes = &.{.named("field")} };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".field { color: #b91c1c; font-size: 20px; font-family: serif; font-weight: 700 }",
    });
    const look: Look = .{};
    var shaped = try shapedOf(window, name_field);
    try testing.expectEqual(20, shaped.size);
    try testing.expectEqual(text.Family.serif, shaped.font.family);
    try testing.expectEqual(text.Font.Weight.bold, shaped.font.weight);
    try testing.expectEqual(look.placeholder, shaped.color);
    try testing.expectEqual(10, try advanceOf(window));

    try window.click(name_field);
    try window.typeText("abc");
    shaped = try shapedOf(window, name_field);
    try testing.expectEqual(20, shaped.size);
    try testing.expectEqual(text.Family.serif, shaped.font.family);
    try testing.expectEqual(text.Font.Weight.bold, shaped.font.weight);
    try testing.expectEqual(3, try glyphsIn(window, .rgb(0xb91c1c)));
    try testing.expectEqual(10, try advanceOf(window));
    const caret_quad = (try quadOf(window, .rgb(0xb91c1c))).?;
    try testing.expectEqual(text_x + (3 * 10), caret_quad.x);
}

test "a sheet's color turns a field's text and its caret light in a dark scheme, with no body run" {
    var log: Log = .{ .gpa = testing.allocator, .classes = &.{.named("field")} };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\:root { color-scheme: light dark }
        \\.field { color: light-dark(#18181b, #f4f4f5); background-color: light-dark(#ffffff, #27272a) }
        ,
    });
    const look: Look = .{};
    try window.click(name_field);
    try window.typeText("abc");
    try testing.expectEqual(3, try glyphsIn(window, look.color));
    try testing.expect(try quadOf(window, look.caret) != null);

    const runs = log.form_runs;
    window.window.setDesktopPreferences(.{ .color_scheme = .dark });
    try window.settle();
    try testing.expectEqual(runs, log.form_runs);
    try testing.expectEqual(3, try glyphsIn(window, .rgb(0xf4f4f5)));
    try testing.expectEqual(0, try glyphsIn(window, look.color));
    try window.key("left");
    try testing.expect(try quadOf(window, .rgb(0xf4f4f5)) != null);
    try testing.expect(try hasRecordIn(window, .rgb(0x27272a)));
}

test "a field under a sheet that sets none of its text takes its look's color, size and font" {
    var log: Log = .{ .gpa = testing.allocator, .classes = &.{.named("field")} };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ":root { color: #b91c1c; font-size: 30px; font-family: serif; font-weight: 700 }",
    });
    const look: Look = .{};
    try window.click(name_field);
    try window.typeText("abc");
    const shaped = try shapedOf(window, name_field);
    try testing.expectEqual(look.size, shaped.size);
    try testing.expectEqual(look.font, shaped.font);
    try testing.expectEqual(3, try glyphsIn(window, look.color));
    try testing.expectEqual(7, try advanceOf(window));
    try testing.expect(try quadOf(window, look.caret) != null);
}

/// Fails unless `one` and `other` draw the same records.
fn expectSameRecords(one: *const Harness.Driver, other: *const Harness.Driver) !void {
    const drawn = try one.records(testing.allocator);
    defer testing.allocator.free(drawn);
    const wanted = try other.records(testing.allocator);
    defer testing.allocator.free(wanted);
    try testing.expectEqual(wanted.len, drawn.len);
    for (wanted, drawn) |record, same| try testing.expectEqual(record, same);
}

test "a field in a window with no sheet looks as zui's sheet draws it, at rest and with the focus" {
    var logs: [2]Log = .{ .{ .gpa = testing.allocator }, .{ .gpa = testing.allocator } };
    defer for (&logs) |*log| log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const plain = try harness.openWindow(Form, .{ .log = &logs[0] }, .{ .size = .{ .w = 400, .h = 300 } });
    const sheeted = try harness.openWindow(Form, .{ .log = &logs[1] }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = "" });
    try expectSameRecords(plain, sheeted);
    for ([_]*Harness.Driver{ plain, sheeted }) |window| {
        try window.click(name_field);
        try window.typeText("abc");
        try window.key("shift+left");
    }
    try expectSameRecords(plain, sheeted);
}

test "a field whose window gets a sheet after its first frame takes it, and its look again when the sheet goes" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 300 } });
    try window.click(name_field);
    try window.typeText("abc");
    const look: Look = .{};
    try testing.expectEqual(3, try glyphsIn(window, look.color));
    try window.window.setSheet("input { color: #b91c1c; font-size: 20px }", null);
    try window.window.frame();
    try window.settle();
    try testing.expectEqual(3, try glyphsIn(window, .rgb(0xb91c1c)));
    try testing.expectEqual(10, try advanceOf(window));
    try window.window.setSheet(null, null);
    try window.window.frame();
    try window.settle();
    try testing.expectEqual(3, try glyphsIn(window, look.color));
    try testing.expectEqual(7, try advanceOf(window));
}

test "what a field's own look sets apart from zui's ranks over a sheet's rule, and what it keeps of zui's is the sheet's" {
    var log: Log = .{
        .gpa = testing.allocator,
        .classes = &.{.named("field")},
        .look = .{ .color = .rgb(0x1d4ed8), .background = .rgb(0xfef9c3) },
    };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".field { color: #b91c1c; background-color: #27272a; border-color: #15803d; font-size: 20px }",
    });
    try window.click(name_field);
    try window.typeText("abc");
    try testing.expectEqual(3, try glyphsIn(window, .rgb(0x1d4ed8)));
    try testing.expect(try hasRecordIn(window, .rgb(0xfef9c3)));
    try testing.expect(!try hasRecordIn(window, .rgb(0x27272a)));
    try testing.expectEqual(10, try advanceOf(window));
    try testing.expect(try hasRecordIn(window, .rgb(0x15803d)));
}

test "a field whose sheet follows its focus with :focus-within shows its caret, its selection and the sheet's border" {
    var log: Log = .{ .gpa = testing.allocator, .classes = &.{.named("field")} };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(Form, .{ .log = &log }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".field { color: #e8edf2 } .field:focus-within { border-color: #3584e4 } .field::selection { background-color: #2b4a70 }",
    });
    try window.click(name_field);
    try window.typeText("abc");
    try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, .rgb(0xe8edf2))).?.x);
    try testing.expect(try hasRecordIn(window, .rgb(0x3584e4)));
    try window.key("shift+left");
    try testing.expectEqual(Rect{ .x = text_x + (2 * 7), .y = 17, .w = 7, .h = 15 }, (try quadOf(window, .rgb(0x2b4a70))).?);
}

/// The keymap of the tests of an area: a chat's, which sends on Enter.
const chat_keymap = input.default_keymap ++ keymap ++ area_keymap ++ enter_sends;

/// A page with a view that never changes above a view that holds an area
/// 200 wide, from one row to three, with rows 20 apart. The area's text
/// starts at x 19, each character of the testing text stack is 7 wide, and
/// a row holds 26 of them.
const Chat = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Chat, ui: *Ui, props: Props) !void {
        props.log.form_runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 4 });
        defer ui.close(page);
        _ = ui.mount(Composer, .{ .log = props.log }, .{ .id = .named("composer") });
        _ = ui.mount(Form.Sibling, .{ .log = props.log }, .{ .id = .named("sibling") });
    }

    const Composer = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Composer, ui: *Ui, props: Composer.Props) !void {
            const log = props.log;
            log.clicks += 1;
            const result = ui.textArea(.named("message"), &log.model, .{
                .text = &log.text,
                .gpa = log.gpa,
                .placeholder = "Message",
                .width = .{ .fixed = 200 },
                .rows = .{ .least = 1, .most = 3 },
                .pastes = log.pastes,
            });
            if (result.changed) log.changes += 1;
            if (result.submitted) log.submits += 1;
            if (result.picture) |picture| {
                log.picture_format = picture.format;
                log.picture.appendSlice(log.gpa, picture.bytes) catch unreachable;
            }
            if (result.files) |files| log.files.appendSlice(log.gpa, files.bytes) catch unreachable;
        }
    };
};

const message: Harness.Target = .{ .id = .named("message") };
/// How far apart the rows of the area of `Chat` are, and how many
/// characters one holds.
const row_height = 20;
const row_columns = 26;

fn openChat(harness: *Harness, log: *Log) !*Harness.Driver {
    return harness.openWindow(Chat, .{ .log = log }, .{ .size = .{ .w = 400, .h = 300 } });
}

/// The column and the row the caret of the area of `Chat` is drawn at, on
/// screen, counted from the first row the area shows.
fn caretCell(driver: *const Harness.Driver) ![2]f32 {
    const drawn = (try Marks.of(driver)).caret orelse return error.TestExpectedEqual;
    const box = (try driver.find(message)).rect;
    const top = box.y + 7;
    return .{ (drawn.x - text_x) / 7, @floor((drawn.y - top) / row_height) };
}

/// How far the rows of the area of `Chat` are scrolled, in logical pixels.
fn scrolledBy(driver: *const Harness.Driver) !f32 {
    const core = &driver.window.core;
    const state = core.text_fields.states.getPtr((try driver.find(message)).key).?;
    const tape = &core.views.items(.tape)[state.view];
    return tape.clips.items[tape.clipOf(state.area).?].offset.y;
}

test "an area keeps the line breaks of typed and pasted text, each as one line feed" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.typeText("a\tb\nc\u{7f}");
    try testing.expectEqualStrings("ab\nc", log.text.items);
    try testing.expectEqual(4, log.model.caret);

    try window.key("ctrl+v");
    try window.paste(.clipboard, "d\r\ne\rf\u{2028}g\u{2029}\x07h");
    try testing.expectEqualStrings("ab\ncd\ne\nf\ng\nh", log.text.items);
    try testing.expectEqual(log.text.items.len, log.model.caret);
    try window.expectText("ab\ncd\ne\nf\ng\nh");

    try window.key("ctrl+a");
    try window.key("ctrl+v");
    try window.paste(.clipboard, "one\ntwo");
    try testing.expectEqualStrings("one\ntwo", log.text.items);
    try testing.expectEqual(7, log.model.caret);
    try testing.expectEqual([2]f32{ 3, 1 }, try caretCell(window));
}

test "the window's keymap says whether Enter sends an area or breaks its line" {
    inline for (.{ enter_sends, enter_breaks }, .{ "enter", "ctrl+enter" }, .{ "shift+enter", "enter" }) |bindings, sends, breaks| {
        var log: Log = .{ .gpa = testing.allocator };
        defer log.deinit();
        const bound = input.default_keymap ++ keymap ++ area_keymap ++ bindings;
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &bound });
        defer harness.deinit();
        const window = try openChat(&harness, &log);

        try window.click(message);
        try window.typeText("one");
        try window.key(breaks);
        try testing.expectEqualStrings("one\n", log.text.items);
        try testing.expectEqual(0, log.submits);
        try testing.expectEqual([2]f32{ 0, 1 }, try caretCell(window));
        try window.typeText("two");
        try window.key(sends);
        try testing.expectEqualStrings("one\ntwo", log.text.items);
        try testing.expectEqual(1, log.submits);
    }
}

test "an area with no binding of Enter neither sends nor breaks the line" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    const bound = input.default_keymap ++ keymap ++ area_keymap;
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &bound });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.typeText("one");
    try window.key("enter");
    try testing.expectEqualStrings("one", log.text.items);
    try testing.expectEqual(3, log.model.caret);
    try testing.expectEqual(0, log.submits);
}

test "an area grows with its rows up to the most, then scrolls to keep the caret in view" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    const empty = (try window.find(message)).rect.h;
    try testing.expectEqual(row_height + 14, empty);
    try window.click(message);
    try window.typeText("one");
    try testing.expectEqual(empty, (try window.find(message)).rect.h);
    try window.key("shift+enter");
    try testing.expectEqual(empty + row_height, (try window.find(message)).rect.h);
    try window.typeText("two");
    try window.key("shift+enter");
    try window.typeText("three");
    try testing.expectEqual(empty + (2 * row_height), (try window.find(message)).rect.h);
    try testing.expectEqual(0, try scrolledBy(window));
    try testing.expectEqual([2]f32{ 5, 2 }, try caretCell(window));

    try window.key("shift+enter");
    try window.typeText("four");
    try testing.expectEqual(empty + (2 * row_height), (try window.find(message)).rect.h);
    try testing.expectEqual(row_height, try scrolledBy(window));
    try testing.expectEqual([2]f32{ 4, 2 }, try caretCell(window));
    try window.expectText("one\ntwo\nthree\nfour");

    try window.key("ctrl+home");
    try testing.expectEqual(0, try scrolledBy(window));
    try testing.expectEqual([2]f32{ 0, 0 }, try caretCell(window));

    try window.key("ctrl+a");
    try window.key("backspace");
    try testing.expectEqual(empty, (try window.find(message)).rect.h);
    try testing.expectEqual(0, try scrolledBy(window));
}

test "an area wraps its text to its width, and the caret follows the rows" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.typeText("aaaa bbbb cccc dddd eeee ffff");
    try testing.expectEqual(row_height + 14 + row_height, (try window.find(message)).rect.h);
    try testing.expectEqual([2]f32{ 4, 1 }, try caretCell(window));
    try window.key("home");
    try testing.expectEqual(25, log.model.caret);
    try testing.expectEqual([2]f32{ 0, 1 }, try caretCell(window));
    try window.key("left");
    try testing.expectEqual(24, log.model.caret);
    try testing.expectEqual([2]f32{ 24, 0 }, try caretCell(window));
    try window.key("end");
    try testing.expectEqual(25, log.model.caret);
    try testing.expectEqual([2]f32{ 25, 0 }, try caretCell(window));
    try window.key("home");
    try testing.expectEqual(0, log.model.caret);
    try window.key("down");
    try testing.expectEqual(25, log.model.caret);
    try testing.expectEqual([2]f32{ 0, 1 }, try caretCell(window));
    try window.key("end");
    try testing.expectEqual(29, log.model.caret);
    try window.key("shift+home");
    try testing.expectEqual(25, log.model.caret);
    try testing.expectEqual(29, log.model.anchor);
}

test "a word wider than an area breaks where its row ends, unless the sheet says otherwise" {
    const Case = struct { sheet: ?[:0]const u8, rows: f32 };
    for ([_]Case{
        .{ .sheet = null, .rows = 2 },
        .{ .sheet = "", .rows = 2 },
        .{ .sheet = "textarea { overflow-wrap: normal }", .rows = 1 },
    }) |case| {
        var log: Log = .{ .gpa = testing.allocator };
        defer log.deinit();
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
        defer harness.deinit();
        const window = try openChat(&harness, &log);
        if (case.sheet) |sheet| try window.window.setSheet(sheet, null);

        try window.click(message);
        const least = (try window.find(message)).rect.h;
        try window.typeText("abcdefghijklmnopqrstabcdefghijklmnopqrst");
        try testing.expectEqual(40, log.model.caret);
        try testing.expectEqual(least + ((case.rows - 1) * row_height), (try window.find(message)).rect.h);
        try testing.expectEqual(case.rows - 1, (try caretCell(window))[1]);
    }
}

test "up and down move the caret by drawn rows and keep its column across a short row" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "a long first row\nab\n\na long last row");
    try window.key("ctrl+home");
    for (0..11) |_| try window.key("right");
    try testing.expectEqual(11, log.model.caret);
    const moves = [_]struct { []const u8, usize }{
        .{ "down", 19 },
        .{ "down", 20 },
        .{ "down", 32 },
        .{ "down", 36 },
        .{ "up", 20 },
        .{ "up", 19 },
        .{ "up", 11 },
        .{ "up", 0 },
        .{ "up", 0 },
    };
    inline for (moves) |step| {
        try window.key(step[0]);
        try testing.expectEqual(step[1], log.model.caret);
        try testing.expectEqual(step[1], log.model.anchor);
    }
    try window.key("right");
    try window.key("down");
    try testing.expectEqual(18, log.model.caret);
    try window.key("down");
    try testing.expectEqual(20, log.model.caret);
    try window.key("down");
    try testing.expectEqual(22, log.model.caret);
}

test "a selection across the lines of an area paints each row it covers" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);
    const look: Look = .{};

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "one\ntwo\nthree\nfour");
    try window.key("ctrl+home");
    try window.key("right");
    try window.key("shift+down");
    try window.key("shift+down");
    try window.key("shift+right");
    try testing.expectEqual(1, log.model.anchor);
    try testing.expectEqual(10, log.model.caret);
    try testing.expectEqualStrings("ne\ntwo\nth", window.takeCopy(.primary).?);

    const box = (try window.find(message)).rect;
    const right = (box.x + box.w) - 9;
    const drawn = try quadsOf(window, look.selection);
    defer testing.allocator.free(drawn);
    try testing.expectEqual(3, drawn.len);
    std.sort.insertion(Rect, drawn, {}, struct {
        fn lessThan(_: void, a: Rect, b: Rect) bool {
            return a.y < b.y;
        }
    }.lessThan);
    const top = box.y + 7;
    try testing.expectEqual(Rect{ .x = text_x + 7, .y = top, .w = right - (text_x + 7), .h = row_height }, drawn[0]);
    try testing.expectEqual(Rect{ .x = text_x, .y = top + row_height, .w = right - text_x, .h = row_height }, drawn[1]);
    try testing.expectEqual(Rect{ .x = text_x, .y = top + (2 * row_height), .w = 2 * 7, .h = row_height }, drawn[2]);
    try testing.expectEqual(null, (try Marks.of(window)).caret);

    try window.key("backspace");
    try testing.expectEqualStrings("oree\nfour", log.text.items);
    try testing.expectEqual(1, log.model.caret);

    try window.key("ctrl+a");
    const all = try quadsOf(window, look.selection);
    defer testing.allocator.free(all);
    try testing.expectEqual(2, all.len);
}

test "a click, a drag and a triple click find their place among the rows of an area" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "first\naaaa bbbb cccc dddd eeee ffff\nlast");
    try testing.expectEqual(row_height, try scrolledBy(window));
    const cells = [_]struct { f32, f32, usize, f32 }{
        .{ 2, 0, 8, 2 },
        .{ 26, 0, 31, row_columns - 1 },
        .{ 0, 1, 31, 0 },
        .{ 3, 1, 34, 3 },
        .{ 20, 2, 40, 4 },
    };
    for (cells) |cell| {
        try harness.advance(.fromSeconds(1));
        try window.clickAt(message, .{ .x = 9 + (cell[0] * 7) + 1, .y = 7 + (cell[1] * row_height) + 10 });
        try testing.expectEqual(cell[2], log.model.caret);
        try testing.expectEqual(cell[2], log.model.anchor);
        try testing.expectEqual([2]f32{ cell[3], cell[1] }, try caretCell(window));
    }

    try harness.advance(.fromSeconds(1));
    try window.dragAt(message, .{ .x = 9 + (2 * 7) + 1, .y = 17 }, .{ .x = 7, .y = 2 * row_height }, 4);
    try testing.expectEqual(8, log.model.anchor);
    try testing.expectEqual(39, log.model.caret);

    try harness.advance(.fromSeconds(1));
    const on_ffff: Point = .{ .x = 9 + (2 * 7), .y = 7 + row_height + 10 };
    try window.clickAt(message, on_ffff);
    try window.clickAt(message, on_ffff);
    try testing.expectEqual(31, log.model.anchor);
    try testing.expectEqual(35, log.model.caret);
    try window.clickAt(message, on_ffff);
    try testing.expectEqual(6, log.model.anchor);
    try testing.expectEqual(35, log.model.caret);
}

test "a wheel scrolls the rows of an area and runs no body" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "1\n2\n3\n4\n5\n6");
    try testing.expectEqual(3 * row_height, try scrolledBy(window));
    const runs = log.clicks;
    try window.scroll(message, .{ .x = 0, .y = -2 * row_height });
    try testing.expectEqual(row_height, try scrolledBy(window));
    try testing.expectEqual(runs, log.clicks);
    try testing.expectEqual(0, window.lastFrame().stats.views_rendered);
    const box = (try window.find(message)).rect;
    try testing.expect((try Marks.of(window)).caret.?.y > box.y + box.h);
    try harness.advance(.fromSeconds(1));
    try window.clickAt(message, .{ .x = 9 + 30, .y = 7 + 10 });
    try testing.expectEqual(3, log.model.caret);
    try testing.expectEqual(row_height, try scrolledBy(window));
    try window.key("ctrl+end");
    try testing.expectEqual(3 * row_height, try scrolledBy(window));
}

test "what an input method composes in an area shows on the caret's row, and it hears where the caret is" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.typeText("one");
    try window.key("shift+enter");
    try window.typeText("ab");
    try window.key("left");
    try window.act(&.{.{ .preedit = .{ .text = "xyz" } }});
    try testing.expectEqualStrings("one\nab", log.text.items);
    try window.expectText("one\naxyzb");
    const box = (try window.find(message)).rect;
    const marks: Marks = try .of(window);
    try testing.expectEqual(text_x + 7, marks.underline.?.x);
    try testing.expectEqual(3 * 7, marks.underline.?.w);
    try testing.expectEqual(box.y + 7 + (2 * row_height) - 1, marks.underline.?.y);

    try window.act(&.{.{ .commit = "XY" }});
    try testing.expectEqualStrings("one\naXYb", log.text.items);
    try testing.expectEqual([2]f32{ 3, 1 }, try caretCell(window));
    const heard = window.window.core.text_input.textInput().?.caret;
    const drawn = (try Marks.of(window)).caret.?;
    try testing.expectEqual(drawn, heard);

    try window.key("ctrl+v");
    try window.paste(.clipboard, "\n3\n4\n5");
    try testing.expectEqual(2 * row_height, try scrolledBy(window));
    try testing.expectEqual((try Marks.of(window)).caret.?, window.window.core.text_input.textInput().?.caret);
}

test "typing in an area runs and lays out the views on its path, and no view beside them" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.typeText("a");
    const sibling_runs = log.sibling_runs;
    try window.typeText("b");
    var frame = window.lastFrame().stats;
    try testing.expectEqual(2, frame.views_rendered);
    try testing.expectEqual(2, frame.layouts);
    try testing.expectEqual(9, frame.elements_laid_out);
    try testing.expectEqual(sibling_runs, log.sibling_runs);

    const below = (try window.find(.{ .id = .named("sibling") })).rect.y;
    try window.key("shift+enter");
    frame = window.lastFrame().stats;
    try testing.expectEqual(below + row_height, (try window.find(.{ .id = .named("sibling") })).rect.y);
    try testing.expectEqual(2, frame.views_rendered);
    try testing.expectEqual(2, frame.layouts);
    try testing.expectEqual(9, frame.elements_laid_out);
    try testing.expectEqual(sibling_runs, log.sibling_runs);
}

test "a warm frame of a window with an area allocates nothing" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "one\naaaa bbbb cccc dddd eeee ffff\nthree");
    inline for (.{ "ctrl+home", "down", "shift+down", "up", "end", "ctrl+end", "ctrl+home", "down", "shift+down", "up", "end", "ctrl+end" }, 0..) |spec, index| {
        try window.key(spec);
        try testing.expect(window.lastFrame().stats.views_rendered != 0);
        if (index >= 6) try testing.expectEqual(0, window.lastFrame().allocated_bytes);
    }
}

test "a field of one line keeps none of what an area keeps" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    try window.click(name_field);
    try window.typeText("one");
    const states = &window.window.core.text_fields.states;
    try testing.expectEqual(1, states.count());
    try testing.expectEqual(null, states.values()[0].lines);
}

test "a paste brings an area that takes them a picture or files in its result, and its text stays" {
    var log: Log = .{ .gpa = testing.allocator, .pastes = .full };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);
    const asked = &window.window.core.text_input;
    try window.click(message);
    try window.typeText("look");

    try window.key("ctrl+v");
    try testing.expect(asked.accepted.get(.clipboard).eql(.full));
    const changes = log.changes;
    try window.act(&.{.{ .paste = .{ .selection = .clipboard, .text = "\x89PNG\x00\xff", .content = .png } }});
    try testing.expectEqual(.png, log.picture_format.?);
    try testing.expectEqualSlices(u8, "\x89PNG\x00\xff", log.picture.items);
    try testing.expectEqualStrings("look", log.text.items);
    try testing.expectEqual(changes, log.changes);

    try window.key("ctrl+v");
    try window.act(&.{.{ .paste = .{ .selection = .clipboard, .text = "/tmp/a.png\x00", .content = .files } }});
    try testing.expectEqualStrings("/tmp/a.png\x00", log.files.items);
    try testing.expectEqualStrings("look", log.text.items);

    try window.key("ctrl+v");
    try window.act(&.{.{ .paste = .{ .selection = .clipboard, .text = " here" } }});
    try testing.expectEqualStrings("look here", log.text.items);
    try window.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = 30, .y = 20 }, .button = .middle, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 30, .y = 20 }, .button = .middle, .pressed = false } },
    });
    try testing.expect(asked.accepted.get(.primary).eql(.initOne(.text)));
}

/// Answers the paste that the window last asked for, as a platform whose
/// clipboard holds `offered`, a picture or text or both, answers it: with
/// the kind of what the paste accepts that its order takes, by
/// `desktop.bestContent`, or with empty text where it takes none.
fn pasteFromClipboard(window: *Harness.Driver, offered: desktop.Contents, picture: []const u8, words: []const u8) !void {
    const asked = &window.window.core.text_input;
    const content = desktop.bestContent(asked.accepted.get(.clipboard), offered, asked.orders.get(.clipboard)) orelse
        return window.act(&.{.{ .paste = .{ .selection = .clipboard, .text = "" } }});
    try window.act(&.{.{ .paste = .{ .selection = .clipboard, .text = if (content == .text) words else picture, .content = content } }});
}

test "Ctrl+Shift+V pastes the clipboard's text alone into a field that takes pictures, and Ctrl+V the picture" {
    var log: Log = .{ .gpa = testing.allocator, .pastes = .full };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);
    try window.click(message);
    try window.typeText("look");

    const both: desktop.Contents = .init(.{ .png = true, .text = true });
    try window.key("ctrl+shift+v");
    try testing.expectEqual(.text_first, window.window.core.text_input.orders.get(.clipboard));
    try pasteFromClipboard(window, both, "\x89PNG\x00\xff", " here");
    try testing.expectEqualStrings("look here", log.text.items);
    try testing.expectEqual(null, log.picture_format);

    try window.key("ctrl+v");
    try testing.expectEqual(.best, window.window.core.text_input.orders.get(.clipboard));
    try pasteFromClipboard(window, both, "\x89PNG\x00\xff", " here");
    try testing.expectEqual(.png, log.picture_format.?);
    try testing.expectEqualSlices(u8, "\x89PNG\x00\xff", log.picture.items);
    try testing.expectEqualStrings("look here", log.text.items);
}

test "Ctrl+Shift+V pastes text into a field of one line, as Ctrl+V does" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);
    try window.click(name_field);
    try window.key("ctrl+shift+v");
    try pasteFromClipboard(window, .init(.{ .png = true, .text = true }), "\x89PNG", "Ada");
    try testing.expectEqualStrings("Ada", log.text.items);
}

test "Ctrl+Shift+V pastes the picture of a clipboard that holds no text into a field that takes pictures" {
    var log: Log = .{ .gpa = testing.allocator, .pastes = .full };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);
    try window.click(message);
    try window.typeText("look");

    try window.key("ctrl+shift+v");
    try pasteFromClipboard(window, .initOne(.png), "\x89PNG\x00\xff", "");
    try testing.expectEqual(.png, log.picture_format);
    try testing.expectEqualSlices(u8, "\x89PNG\x00\xff", log.picture.items);
    try testing.expectEqualStrings("look", log.text.items);
}

test "an area that takes text alone asks a paste for text alone" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);
    try window.click(message);
    try window.key("ctrl+v");
    try testing.expect(window.window.core.text_input.accepted.get(.clipboard).eql(.initOne(.text)));
    try window.act(&.{.{ .paste = .{ .selection = .clipboard, .text = "\x89PNG", .content = .png } }});
    try testing.expectEqual(null, log.picture_format);
    try testing.expectEqualStrings("", log.text.items);
}

test "a tool that reads the window finds an area as a text input by its name, with its text inside" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openChat(&harness, &log);
    try window.enableAccessibility();
    const area: Harness.Accessible = .{ .role = .text_input, .name = "Message" };
    _ = try window.findAccessible(area);

    try window.invoke(area, .focus);
    try testing.expect(window.window.core.focused != null);
    try window.typeText("hello");
    _ = try window.findAccessible(area);
    _ = try window.findAccessible(.{ .role = .label, .name = "hello" });
}

/// A field or an area whose lines a sheet turns, with 200 of room along them.
const TurnedForm = struct {
    pub const Props = struct { log: *Log, is_area: bool };

    pub fn render(_: *TurnedForm, ui: *Ui, props: Props) !void {
        const log = props.log;
        log.form_runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const classes: []const Tape.Class = &.{.fromName("turned")};
        if (props.is_area) {
            _ = ui.textArea(.named("message"), &log.model, .{ .text = &log.text, .gpa = log.gpa, .width = .{ .fit = .{} }, .classes = classes, .rows = .{ .least = 1, .most = 3 } });
        } else {
            _ = ui.textField(.named("name"), &log.model, .{ .text = &log.text, .gpa = log.gpa, .width = .{ .fit = .{} }, .classes = classes });
        }
    }

    fn open(harness: *Harness, log: *Log, is_area: bool, comptime mode: []const u8) !*Harness.Driver {
        return harness.openWindow(TurnedForm, .{ .log = log, .is_area = is_area }, .{
            .size = .{ .w = 400, .h = 300 },
            .sheet = ".turned { box-sizing: border-box; height: 214px; writing-mode: " ++ mode ++ " }",
        });
    }

    /// `rect` of the window in the flow of the lines of the field `target`,
    /// from the corner of its content where that starts.
    fn inFlow(driver: *const Harness.Driver, target: Harness.Target, mode: style.WritingMode, rect: Rect) !Rect {
        const box = (try driver.find(target)).rect;
        const room = mode.sizeOf(.{ .w = box.w - 18, .h = box.h - 14 });
        return mode.flowRect(.{ .x = rect.x - box.x - 9, .y = rect.y - box.y - 7, .w = rect.w, .h = rect.h }, room);
    }

    /// The column and the row that the caret of the field `target` is drawn at,
    /// counted from the first row that shows.
    fn caretAt(driver: *const Harness.Driver, target: Harness.Target, mode: style.WritingMode) ![2]f32 {
        const drawn = try inFlow(driver, target, mode, (try quadOf(driver, (Look{}).caret)) orelse return error.TestExpectedEqual);
        try testing.expectEqual(1, drawn.w);
        return .{ drawn.x / 7, @floor(drawn.y / row_height) };
    }

    /// The point `x`, `y` of the flow of the lines of the field `target`, from
    /// the corner of its box.
    fn pointIn(driver: *const Harness.Driver, target: Harness.Target, mode: style.WritingMode, x: f32, y: f32) !Point {
        const box = (try driver.find(target)).rect;
        const at = mode.pointOf(.{ .x = x, .y = y }, mode.sizeOf(.{ .w = box.w - 18, .h = box.h - 14 }));
        return .{ .x = at.x + 9, .y = at.y + 7 };
    }
};

const turned_modes = .{
    .{ "vertical-rl", style.WritingMode.vertical_rl },
    .{ "vertical-lr", style.WritingMode.vertical_lr },
    .{ "sideways-rl", style.WritingMode.sideways_rl },
    .{ "sideways-lr", style.WritingMode.sideways_lr },
};

test "the arrows along the lines of a field move its caret, whichever way they run (css-writing-modes-4 §3.1)" {
    inline for (turned_modes) |turned| {
        const name, const mode = turned;
        var log: Log = .{ .gpa = testing.allocator };
        defer log.deinit();
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
        defer harness.deinit();
        const window = try TurnedForm.open(&harness, &log, false, name);

        try window.click(name_field);
        try window.typeText("one two");
        try testing.expectEqual([2]f32{ 7, 0 }, try TurnedForm.caretAt(window, name_field, mode));
        const back, const on = if (mode == .sideways_lr) .{ "down", "up" } else .{ "up", "down" };
        const moves = [_]struct { []const u8, usize, usize }{
            .{ back, 6, 6 },
            .{ "ctrl+" ++ back, 4, 4 },
            .{ on, 5, 5 },
            .{ "left", 5, 5 },
            .{ "right", 5, 5 },
            .{ "shift+" ++ on, 6, 5 },
            .{ "ctrl+shift+" ++ back, 4, 5 },
            .{ "home", 0, 0 },
            .{ "ctrl+" ++ on, 3, 3 },
            .{ "end", 7, 7 },
        };
        inline for (moves) |step| {
            try window.key(step[0]);
            try testing.expectEqual(step[1], log.model.caret);
            try testing.expectEqual(step[2], log.model.anchor);
            if (step[1] == step[2]) try testing.expectEqual(step[1], (try TurnedForm.caretAt(window, name_field, mode))[0]);
        }

        try window.clickAt(name_field, try TurnedForm.pointIn(window, name_field, mode, 2 * 7 + 1, 5));
        try testing.expectEqual(2, log.model.caret);
        try window.key("shift+" ++ on);
        const selected = try TurnedForm.inFlow(window, name_field, mode, (try quadOf(window, (Look{}).selection)).?);
        try testing.expectEqual(2 * 7, selected.x);
        try testing.expectEqual(7, selected.w);
    }
}

test "the caret of a field with an odd leading stands on the pixels of its text, whichever side the lines follow each other from" {
    inline for (turned_modes) |turned| {
        const name, const mode = turned;
        inline for (.{ false, true }) |is_area| {
            var log: Log = .{ .gpa = testing.allocator };
            defer log.deinit();
            var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
            defer harness.deinit();
            const window = try harness.openWindow(TurnedForm, .{ .log = &log, .is_area = is_area }, .{
                .size = .{ .w = 400, .h = 300 },
                .sheet = ".turned { box-sizing: border-box; height: 214px; line-height: 21px; writing-mode: " ++ name ++ " }",
            });
            const target = if (is_area) message else name_field;
            try window.click(target);
            try window.typeText("one");
            const drawn = (try quadOf(window, (Look{}).caret)).?;
            const records = try window.records(testing.allocator);
            defer testing.allocator.free(records);
            const glyph = for (records) |record| {
                if (record.kind == .glyph) break record.rect;
            } else return error.TestExpectedEqual;
            // The picture of a letter starts at the top of the font, as the caret does.
            const above = if (mode == .sideways_lr) glyph.x - drawn.x else (drawn.x + drawn.w) - (glyph.x + glyph.w);
            errdefer std.debug.print("{s}, several lines {}\n", .{ name, is_area });
            try testing.expectEqual(0, above);
        }
    }
}

test "a caret halfway between two pixels along its lines stands on the lower one, whichever way they run" {
    inline for (turned_modes) |turned| {
        const name, const mode = turned;
        inline for (.{ false, true }) |is_area| {
            var log: Log = .{ .gpa = testing.allocator };
            defer log.deinit();
            var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
            defer harness.deinit();
            const window = try harness.openWindow(TurnedForm, .{ .log = &log, .is_area = is_area }, .{
                .size = .{ .w = 400, .h = 300 },
                .sheet = ".turned { box-sizing: border-box; height: 214px; letter-spacing: 0.5px; writing-mode: " ++ name ++ " }",
            });
            const target = if (is_area) message else name_field;
            try window.click(target);
            try window.typeText("a");
            errdefer std.debug.print("{s}, several lines {}\n", .{ name, is_area });
            const drawn = try TurnedForm.inFlow(window, target, mode, (try quadOf(window, (Look{}).caret)).?);
            try testing.expectEqual(if (mode == .sideways_lr) 7 else 8, drawn.x);
        }
    }
}

test "a field whose lines run down the screen scrolls along them to keep the caret in view" {
    inline for (turned_modes) |turned| {
        const name, const mode = turned;
        var log: Log = .{ .gpa = testing.allocator };
        defer log.deinit();
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
        defer harness.deinit();
        const window = try TurnedForm.open(&harness, &log, false, name);

        const before = (try window.find(name_field)).rect;
        try window.click(name_field);
        try window.typeText("a line of text that is longer than the field");
        try testing.expectEqual(before, (try window.find(name_field)).rect);
        const caret_at = try TurnedForm.inFlow(window, name_field, mode, (try quadOf(window, (Look{}).caret)).?);
        try testing.expectEqual(199, caret_at.x);
        try window.key("home");
        try testing.expectEqual([2]f32{ 0, 0 }, try TurnedForm.caretAt(window, name_field, mode));
    }
}

test "the arrows across the lines of an area move its caret by rows, and the rows scroll to show it" {
    inline for (turned_modes) |turned| {
        const name, const mode = turned;
        var log: Log = .{ .gpa = testing.allocator };
        defer log.deinit();
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
        defer harness.deinit();
        const window = try TurnedForm.open(&harness, &log, true, name);

        const empty = (try window.find(message)).rect;
        try testing.expectEqual(214, empty.h);
        try testing.expectEqual(row_height + 18, empty.w);
        try window.click(message);
        try window.key("ctrl+v");
        try window.paste(.clipboard, "a long first row\nab\n\na long last row");
        try testing.expectEqual((3 * row_height) + 18, (try window.find(message)).rect.w);
        try testing.expectEqual([2]f32{ 15, 2 }, try TurnedForm.caretAt(window, message, mode));
        try window.key("ctrl+home");
        try testing.expectEqual([2]f32{ 0, 0 }, try TurnedForm.caretAt(window, message, mode));

        const back, const on = if (mode == .sideways_lr) .{ "down", "up" } else .{ "up", "down" };
        const before, const after = if (mode == .vertical_rl or mode == .sideways_rl) .{ "right", "left" } else .{ "left", "right" };
        for (0..11) |_| try window.key(on);
        const moves = [_]struct { []const u8, usize, [2]f32 }{
            .{ after, 19, .{ 2, 1 } },
            .{ after, 20, .{ 0, 2 } },
            .{ after, 32, .{ 11, 2 } },
            .{ after, 36, .{ 15, 2 } },
            .{ before, 20, .{ 0, 1 } },
            .{ before, 19, .{ 2, 0 } },
            .{ before, 11, .{ 11, 0 } },
            .{ back, 10, .{ 10, 0 } },
            .{ "home", 0, .{ 0, 0 } },
        };
        inline for (moves) |step| {
            try window.key(step[0]);
            try testing.expectEqual(step[1], log.model.caret);
            try testing.expectEqual(step[2], try TurnedForm.caretAt(window, message, mode));
        }

        // A wheel moves the rows across the screen, and a click then finds the
        // place under it.
        const runs = log.form_runs;
        try window.scroll(message, .{ .x = if (mode == .vertical_rl or mode == .sideways_rl) -row_height else row_height, .y = 0 });
        try testing.expectEqual(runs, log.form_runs);
        try harness.advance(.fromSeconds(1));
        try window.clickAt(message, try TurnedForm.pointIn(window, message, mode, 5 * 7 + 1, 50));
        try testing.expectEqual(26, log.model.caret);
        try testing.expectEqual([2]f32{ 5, 2 }, try TurnedForm.caretAt(window, message, mode));

        try window.key("shift+" ++ before);
        try window.key("shift+" ++ before);
        try testing.expectEqualStrings("\n\na lon", window.takeCopy(.primary).?);
        const drawn = try quadsOf(window, (Look{}).selection);
        defer testing.allocator.free(drawn);
        try testing.expectEqual(3, drawn.len);
        const covered = [_]Rect{ .{ .x = 14, .y = 0, .w = 186, .h = 20 }, .{ .x = 0, .y = 20, .w = 200, .h = 20 }, .{ .x = 0, .y = 40, .w = 35, .h = 20 } };
        for (covered) |expected| {
            var found = false;
            for (drawn) |quad| found = found or std.meta.eql(expected, try TurnedForm.inFlow(window, message, mode, quad));
            try testing.expect(found);
        }
    }
}

test "a field whose lines turn with a sheet's rule takes the arrows of its new lines, with no body run" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try harness.openWindow(TurnedForm, .{ .log = &log, .is_area = true }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".turned { box-sizing: border-box; height: 214px } @media (prefers-color-scheme: dark) { .turned { writing-mode: vertical-rl } }",
    });

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "one\ntwo");
    const level = (try window.find(message)).rect;
    try window.key("up");
    try testing.expectEqual(3, log.model.caret);
    const runs = log.form_runs;
    window.window.setDesktopPreferences(.{ .color_scheme = .dark });
    try window.settle();
    try testing.expectEqual(runs, log.form_runs);
    try testing.expectEqual([2]f32{ 3, 0 }, try TurnedForm.caretAt(window, message, .vertical_rl));
    try window.key("up");
    try testing.expectEqual(2, log.model.caret);
    try window.key("left");
    try testing.expectEqual(6, log.model.caret);
    try testing.expectEqual([2]f32{ 2, 1 }, try TurnedForm.caretAt(window, message, .vertical_rl));
    window.window.setDesktopPreferences(.{ .color_scheme = .light });
    try window.settle();
    try testing.expectEqual(level, (try window.find(message)).rect);
    try window.key("up");
    try testing.expectEqual(2, log.model.caret);
}

test "a warm frame of a window with an area whose lines run down the screen allocates nothing" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try TurnedForm.open(&harness, &log, true, "vertical-rl");

    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "one\naaaa bbbb cccc dddd eeee ffff\nthree");
    inline for (.{ "ctrl+home", "left", "shift+left", "right", "end", "ctrl+end", "ctrl+home", "left", "shift+left", "right", "end", "ctrl+end" }, 0..) |spec, index| {
        try window.key(spec);
        try testing.expect(window.lastFrame().stats.views_rendered != 0);
        if (index >= 6) try testing.expectEqual(0, window.lastFrame().allocated_bytes);
    }
}

/// A box that takes files and text dropped on it, around a word that can be
/// dragged and `Inside`, which is `Form` or `Chat`.
fn Basket(comptime Inside: type) type {
    return struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const log = props.log;
            const box = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(box);
            ui.acceptDrops(box);
            if (ui.dropped(box, Pointer.Files)) |files| try log.files.appendSlice(log.gpa, files.bytes);
            if (ui.dropped(box, []const u8)) |arrived| try log.outside.appendSlice(log.gpa, arrived);
            const carried = ui.open(.{ .id = .named("carried"), .width = .{ .fixed = 40 }, .height = .{ .fixed = basket_top }, .draggable = true });
            ui.close(carried);
            if (ui.dragged(carried)) |drag| {
                if (drag.phase == .start) ui.carry(carried, "word");
            }
            _ = ui.mount(Inside, .{ .log = log }, .{ .id = .named("inside"), .width = .fill, .height = .fill });
        }
    };
}

/// How far below the top of the window `Basket` puts `Form`.
const basket_top = 20;

fn openBasket(comptime Inside: type, harness: *Harness, log: *Log) !*Harness.Driver {
    return harness.openWindow(Basket(Inside), .{ .log = log }, .{ .size = .{ .w = 400, .h = 300 } });
}

/// The point of the window `x` along the text of the field of a `Basket`.
fn inBasket(x: f32) Point {
    return .{ .x = text_x + x, .y = basket_top + 23 };
}

fn dragOver(window: *Harness.Driver, at: Point, offer: input.Event.Offer) !void {
    try window.act(&.{.{ .drag_over = .{ .position = at, .offer = offer } }});
}

test "a drag of text over a field shows its caret where a drop would insert the text, and runs no body" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openBasket(Form, &harness, &log);
    const color = log.look.caret;
    try window.click(name_field);
    try window.typeText("one two");
    try window.key("tab");
    try testing.expectEqual(null, try quadOf(window, color));

    const runs = log.form_runs;
    try dragOver(window, inBasket((3 * 7) + 1), .text);
    try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, color)).?.x);
    try dragOver(window, inBasket((5 * 7) - 1), .text);
    try testing.expectEqual(text_x + (5 * 7), (try quadOf(window, color)).?.x);
    try dragOver(window, inBasket((3 * 7) + 1), .text);
    try testing.expectEqual(0, window.lastFrame().allocated_bytes);
    try dragOver(window, .{ .x = 300, .y = 200 }, .text);
    try testing.expectEqual(null, try quadOf(window, color));
    try dragOver(window, inBasket(7), .text);
    try testing.expectEqual(text_x + 7, (try quadOf(window, color)).?.x);
    try window.act(&.{.drag_leave});
    try testing.expectEqual(null, try quadOf(window, color));
    try testing.expectEqual(runs, log.form_runs);

    // The focused field gets its own caret back.
    try window.click(name_field);
    try window.key("end");
    try dragOver(window, inBasket(7), .text);
    try testing.expectEqual(text_x + 7, (try quadOf(window, color)).?.x);
    try window.act(&.{.drag_leave});
    try testing.expectEqual(text_x + (7 * 7), (try quadOf(window, color)).?.x);
    try testing.expectEqualStrings("one two", log.text.items);
}

test "text dropped on a field goes in at the pointer, and the field takes the focus" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openBasket(Form, &harness, &log);
    try window.click(name_field);
    try window.typeText("one two");
    try window.key("shift+left");
    try window.key("tab");

    const changes = log.changes;
    try window.act(&.{.{ .drop = .{ .position = inBasket((3 * 7) + 1), .offer = .text, .bytes = " and\n a half" } }});
    try testing.expectEqualStrings("one and a half two", log.text.items);
    try testing.expectEqual(changes + 1, log.changes);
    try testing.expectEqual(Model.Range{ .start = 14, .end = 14 }, log.model.selection(log.text.items));
    try testing.expect(try window.isFocused(name_field));
    try testing.expectEqual(text_x + (14 * 7), (try quadOf(window, log.look.caret)).?.x);
    try testing.expectEqualStrings("", log.outside.items);

    try window.press(.{ .id = .named("carried") });
    try window.moveTo(inBasket(8));
    try testing.expectEqual(text_x + 7, (try quadOf(window, log.look.caret)).?.x);
    try window.release();
    try testing.expectEqualStrings("owordne and a half two", log.text.items);
}

test "a drop on a field that is no text goes to the element around it" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openBasket(Form, &harness, &log);
    try window.click(name_field);
    try window.typeText("one");
    try window.key("tab");

    try dragOver(window, inBasket(7), .files);
    try testing.expectEqual(null, try quadOf(window, log.look.caret));
    try window.act(&.{.{ .drop = .{ .position = inBasket(7), .offer = .files, .bytes = "/tmp/a\x00" } }});
    try testing.expectEqualStrings("/tmp/a\x00", log.files.items);
    try window.act(&.{.{ .drop = .{ .position = .{ .x = 300, .y = 200 }, .offer = .text, .bytes = "beside" } }});
    try testing.expectEqualStrings("beside", log.outside.items);
    try testing.expectEqualStrings("one", log.text.items);
}

test "text dropped on an area goes in on the row under the pointer, with its line breaks" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &chat_keymap });
    defer harness.deinit();
    const window = try openBasket(Chat, &harness, &log);
    try window.click(message);
    try window.key("ctrl+v");
    try window.paste(.clipboard, "first\nsecond");

    const box = (try window.find(message)).rect;
    const at: Point = .{ .x = text_x + (3 * 7) + 1, .y = box.y + 7 + 10 };
    try dragOver(window, at, .text);
    try testing.expectEqual([2]f32{ 3, 0 }, try caretCell(window));
    try dragOver(window, .{ .x = at.x, .y = at.y + row_height }, .text);
    try testing.expectEqual([2]f32{ 3, 1 }, try caretCell(window));
    try window.act(&.{.{ .drop = .{ .position = at, .offer = .text, .bytes = "a\nb" } }});
    try testing.expectEqualStrings("fira\nbst\nsecond", log.text.items);
    try testing.expectEqual([2]f32{ 1, 1 }, try caretCell(window));
}
