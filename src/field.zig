//! A text field: one line of text that a person types into, and what zui
//! keeps for it.
//!
//! The author keeps the text, a `std.ArrayList(u8)`, and the caret and the
//! selection, a `zui.edit.Field`, in its own state, and hands both to
//! `Ui.textField` each time its body runs. A body that runs for an event
//! edits them in place, and the render that follows shows the change. zui
//! keeps what is zui's, per element and by the element's key: how far the
//! text is scrolled, where the caret was drawn, and where a caret can stand
//! in the text as the last layout shaped it. A click finds the caret's place
//! from that, with no text system at hand.
//!
//! The editing keys reach a field through the keymap, as the actions of
//! `actions`, bound in `keymap` to the keys the desktop's own text fields
//! use. The bindings name the key context `context`, so they apply only
//! while a field has the focus, and there they beat a binding for
//! everywhere on the same key: Enter submits the field where elsewhere it
//! activates. Space is bound to `Action.none`, which takes it back from the
//! binding that activates, so it types its space as any other key types its
//! character. A window takes the bindings in its keymap, through
//! `App.openWindow`: `zui.input.default_keymap ++ zui.field.keymap`.
//!
//! A click puts the caret at the boundary nearest the pointer, a double
//! click selects the word under it and a triple click its line, by the
//! count of `Ui.clicked`. A drag selects from where the button went down to
//! where the pointer is, by `Ui.dragged`, and the text scrolls to keep the
//! end that moves in view. The pointer shows an I-beam over the field.
//!
//! Copy, cut and paste go through the clipboard, with `Ui.copy` and
//! `Ui.requestPaste`, and a paste arrives later, as `Ui.pastedText`. A
//! selection that a click, a drag or a key settles goes on the primary
//! selection too, and a click of the middle button pastes that at the
//! pointer, while the field has the focus. Pasted text, and text an input
//! method commits, go in as typed text does. What an input method composes
//! shows at the caret, underlined, and is not the author's text until the
//! input method commits it. The field tells the input method where its
//! caret is each time it places the caret.
//!
//! A field declares a box that takes the focus, clicks and drags, a box
//! inside its padding that clips the text, and in that the selection, the
//! text, the underline of a composition and a caret. The selection, the
//! underline and the caret take no room in layout. Before a view paints,
//! `place` puts them where the shaped text says, and moves the text
//! sideways to keep the caret in view.
//!
//! A field reads in the direction of the elements around it, as an HTML
//! input inherits CSS's `direction`: `Ui.styleDirection` on an element
//! that holds it, or a sheet's `direction`. One that reads right to left
//! puts its text, its caret and its placeholder at the right. In text that
//! mixes directions, the caret stands where WebKit's text input puts it, as
//! `text/caret.zig` says, the left and right arrow keys move it one place
//! on screen, and Home and End take it to the ends of the line. Shift with
//! an arrow, and ctrl with an arrow, move through the text in order, toward
//! its end with the arrow that points the way the field reads, as WebKit's
//! do. A selection paints each stretch of the line its part of the text
//! covers, which is more than one where the part crosses a change of
//! direction, so the body declares an element for each stretch the
//! selection may need, up to `max_selection_spans`. The caret hides while
//! text is selected, as a browser's does.
//!
//! The body never asks for the focus. The caret and the selection paint at
//! rest, and zui rewrites their records as a look rewrites a background:
//! `showFocus` shows them while the field has the focus, from the focus
//! code of looks.zig, and `blinkCaret` shows and hides the caret on the
//! window's clock, as `Blink` says. Neither runs a body.
//!
//! The kept state is a struct of unmanaged lists with `empty` and
//! `deinit(gpa)`, as std/zig/Ast.zig keeps its lists. `Options` is an
//! options struct with its defaults in place, as `std.json.ParseOptions` is
//! (std/json/static.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Model = @import("edit/Field.zig");
const grapheme = @import("edit/grapheme.zig");
const utf8 = @import("edit/utf8.zig");
const word = @import("edit/word.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Pointer = @import("Pointer.zig");
const scene = @import("scene.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const TextInput = @import("TextInput.zig");
const text = @import("text.zig");
const bidi = @import("text/bidi.zig");
const caret = @import("text/caret.zig");
const Styles = @import("css/cascade/Styles.zig");
const pseudo_cascade = @import("css/cascade/typographic.zig");
const tree = @import("css/tree.zig");
const text_element = @import("text/element.zig");
const Ui = @import("Ui.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");
const Color = geometry.Color;
const Point = geometry.Point;
const Rows = std.MultiArrayList(view.Record);

/// The name of the key context a field declares.
const context_name = "zui.field";

/// The key context of every text field, which the bindings of `keymap`
/// name.
pub const context: Tape.Id = .named(context_name);

/// The actions a text field takes, which a keymap binds in `context`.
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

    pub const select_all: input.Action = .named(context_name ++ ".select_all");
    /// What `Result.submitted` reports.
    pub const submit: input.Action = .named(context_name ++ ".submit");
};

/// The editing keys of the text fields of GTK and Qt, bound in `context`.
/// The clipboard's keys are bound here too, so that a field keeps them in a
/// window whose own bindings give them other work.
pub const keymap = input.keymap(.{
    .{ "left", actions.move(.backward), context_name },
    .{ "right", actions.move(.forward), context_name },
    .{ "ctrl+left", actions.move(.word_backward), context_name },
    .{ "ctrl+right", actions.move(.word_forward), context_name },
    .{ "home", actions.move(.line_start), context_name },
    .{ "end", actions.move(.line_end), context_name },
    .{ "ctrl+home", actions.move(.text_start), context_name },
    .{ "ctrl+end", actions.move(.text_end), context_name },
    .{ "shift+left", actions.select(.backward), context_name },
    .{ "shift+right", actions.select(.forward), context_name },
    .{ "ctrl+shift+left", actions.select(.word_backward), context_name },
    .{ "ctrl+shift+right", actions.select(.word_forward), context_name },
    .{ "shift+home", actions.select(.line_start), context_name },
    .{ "shift+end", actions.select(.line_end), context_name },
    .{ "ctrl+shift+home", actions.select(.text_start), context_name },
    .{ "ctrl+shift+end", actions.select(.text_end), context_name },
    .{ "backspace", actions.delete(.backward), context_name },
    .{ "shift+backspace", actions.delete(.backward), context_name },
    .{ "delete", actions.delete(.forward), context_name },
    .{ "ctrl+backspace", actions.delete(.word_backward), context_name },
    .{ "ctrl+delete", actions.delete(.word_forward), context_name },
    .{ "ctrl+a", actions.select_all, context_name },
    // Of two bindings of one action, a shortcut shows the later, so the
    // usual keys come last.
    .{ "ctrl+insert", input.actions.copy, context_name },
    .{ "ctrl+c", input.actions.copy, context_name },
    .{ "shift+delete", input.actions.cut, context_name },
    .{ "ctrl+x", input.actions.cut, context_name },
    .{ "shift+insert", input.actions.paste, context_name },
    .{ "ctrl+v", input.actions.paste, context_name },
    .{ "enter", actions.submit, context_name },
    .{ "space", .none, context_name },
});

/// How a field looks. The defaults suit a light page.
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

/// How the caret of a focused field blinks: shown for half of each cycle
/// and hidden for the other half, from the moment the field gains the focus
/// or an event reaches it, until `timeout_ms` after that moment, when it
/// stays shown and the window stops waking for it.
///
/// The defaults are the `cursor-blink-time` and `cursor-blink-timeout` of
/// GNOME's `org.gnome.desktop.interface` schema, and the even split of the
/// cycle is what Qt documents for `QApplication::cursorFlashTime`. A cycle
/// shorter than 2 ms never hides the caret. The times are in milliseconds,
/// as `Pointer.MultiClick` keeps them, because an `Io.Duration` would make
/// the window 16-byte aligned.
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
};

/// What happened to a field in the pass that declared it. Every field is
/// false when the body runs to render.
pub const Result = struct {
    /// The text changed.
    changed: bool = false,
    /// Enter was pressed while the field had the focus.
    submitted: bool = false,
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
    /// What the selection paints by the field's `Look`, which a sheet's
    /// `::selection` stands over in `selection_color`.
    look_selection_color: Color = .transparent,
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
    /// Where a caret can stand, as the last layout shaped the text, in
    /// logical pixels from the text's origin, the shaped clusters, and the
    /// stretches of the line the selection covers.
    edges: std.ArrayList(caret.Edge) = .empty,
    clusters: std.ArrayList(caret.Cluster) = .empty,
    spans: std.ArrayList(caret.Span) = .empty,

    /// The offset in the author's text of `offset` in the text the field
    /// shows. An offset inside a composition stands where the composition
    /// does.
    fn authorOffset(state: *const State, offset: usize) usize {
        const composed = state.composed;
        if (offset <= composed.start) return offset;
        if (offset < composed.end) return composed.start;
        return offset - composed.len();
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
        state.* = undefined;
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

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        for (store.states.values()) |*state| state.deinit(gpa);
        store.states.deinit(gpa);
        store.* = undefined;
    }
};

/// Declares a field and reacts to the event the body runs for. `Ui`
/// documents it as `textField`.
pub fn declare(ui: *Ui, id: Tape.Id, model: *Model, options: Options) Result {
    const look = options.look;
    const box = ui.open(.{
        .id = id,
        .classes = options.classes,
        .direction = .row,
        .width = options.width,
        .padding = look.padding,
        .background = look.background,
        .border = .{ .widths = .all(look.border_width), .color = look.border },
        .radius = .all(look.radius),
        .focus = .{ .border_color = look.focus_border },
        .clickable = true,
        .draggable = true,
        .cursor = .text,
        .focusable = true,
        .key_context = context,
    });
    defer ui.close(box);
    if (ui.err != null) return .{};
    const result: Result = if (ui.mode == .event) react(ui, box, model, options) else .{};

    const bytes = options.text.items;
    const composing = ui.preedit(box);
    const shown: Shown = .of(model.*, bytes, composing);
    const is_placeholder = bytes.len == 0 and composing == null;
    const validity = validityOf(ui, box, options, result, is_placeholder);
    const area = ui.open(.{ .direction = .row, .width = .{ .percent = 1 }, .clip = true });
    // The focus look of the selection and the caret is never theirs to
    // show, since neither takes the focus, but it gives each a record that
    // `showFocus` rewrites.
    const selected: Model.Range = if (is_placeholder) .{ .start = 0, .end = 0 } else shown.selected;
    const kept = ui.core.text_fields.states.getPtr(ui.nodes.items(.key)[@backingInt(box)]);
    const slots = selectionSlots(if (kept) |state| state.is_rtl else false, bytes, composing, selected);
    const selection: u32 = @intCast(ui.nodes.len);
    for (0..slots) |_| ui.close(ui.open(.{
        .width = .{ .fixed = 0 },
        .height = .{ .fixed = 0 },
        .focus = .{ .background = look.selection },
    }));
    const text_node: u32 = @intCast(ui.nodes.len);
    // A field shows its text on one row, which scrolls sideways.
    const text_look: style.Text = .{
        .font = look.font,
        .size = look.size,
        .color = if (is_placeholder) look.placeholder else look.color,
        .wrap = .none,
    };
    if (composing) |preedit| {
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
    if (ui.mode == .render and ui.err == null) keep(ui, .{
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
        .look_selection_color = look.selection,
        .had_focus = validity.had_focus,
        .is_interacted = validity.is_interacted,
    });
    return result;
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

/// Keeps what a render declared of a field, beside what zui kept for it
/// before.
fn keep(ui: *Ui, declared: State) void {
    const core = ui.core;
    const key = ui.nodes.items(.key)[declared.box];
    const entry = core.text_fields.states.getOrPut(core.gpa, key) catch |err| {
        ui.err = err;
        return;
    };
    if (!entry.found_existing) {
        entry.value_ptr.* = declared;
        return;
    }
    const kept = entry.value_ptr;
    var next = declared;
    next.scroll = kept.scroll;
    next.aligned = kept.aligned;
    next.caret_x = kept.caret_x;
    next.is_rtl = kept.is_rtl;
    next.edges = kept.edges;
    next.clusters = kept.clusters;
    next.spans = kept.spans;
    kept.* = next;
}

/// The most elements a selection paints, one for each stretch of the line
/// it covers. A selection in a line that changes direction more often
/// paints its last stretch over the rest.
pub const max_selection_spans = 8;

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
fn react(ui: *Ui, box: Ui.Node, model: *Model, options: Options) Result {
    const core = ui.core;
    const key = ui.nodes.items(.key)[@backingInt(box)];
    switch (core.delivery.?) {
        .text => {
            const typed = ui.typedText(box) orelse return .{};
            restartBlink(core, key);
            return .{ .changed = insertPrintable(ui, model, options, typed) };
        },
        .pointer => {
            const state = core.text_fields.states.getPtr(key) orelse return .{};
            const bytes = options.text.items;
            if (ui.clicked(box) != null or ui.dragged(box) != null) restartBlink(core, key);
            if (ui.clicked(box)) |click| {
                if (click.button == .middle) {
                    if (textX(core, key, state, click.position)) |x| model.moveTo(bytes, state.authorOffset(caret.nearest(state.edges.items, x)), .collapse);
                    ui.requestPaste(.primary);
                    return .{};
                }
                clickAt(core, key, state, model, bytes, click);
                copyPrimary(ui, model, bytes);
            }
            if (ui.dragged(box)) |drag| {
                dragAt(core, key, state, model, bytes, drag);
                if (drag.phase == .end or drag.phase == .cancel) copyPrimary(ui, model, bytes);
            }
        },
        .action => |action| {
            // Text too long for a key's event comes as an action that no
            // keymap binds.
            if (ui.pastedText(box) orelse ui.typedText(box)) |arrived| {
                restartBlink(core, key);
                return .{ .changed = insertPrintable(ui, model, options, arrived) };
            }
            const focused = core.focused orelse return .{};
            if (focused.element != key) return .{};
            restartBlink(core, key);
            const before = model.selection(options.text.items);
            if (core.text_fields.states.getPtr(key)) |state| {
                if (moveVisually(state, model, options.text.items, action)) {
                    if (!std.meta.eql(before, model.selection(options.text.items))) copyPrimary(ui, model, options.text.items);
                    return .{};
                }
            }
            const result = run(ui, model, options, action);
            if (!std.meta.eql(before, model.selection(options.text.items))) copyPrimary(ui, model, options.text.items);
            return result;
        },
        else => {},
    }
    return .{};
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

/// Rewrites the records of the caret and the selection of the field whose
/// box has `key` to what they show now: the selection while the field has
/// the focus, and the caret while it has the focus and its blink shows it.
/// A field that gains the focus starts its caret blinking and tells the
/// input method where the caret is. Each record that changes counts as a
/// patch, as a look's does, and no body runs. Nothing happens for an
/// element that is no field, or a field that paint has not reached.
///
/// looks.zig calls this for each element whose look it refreshes, which is
/// each element the focus leaves or reaches, and the focused element after
/// each paint, since paint left both at rest.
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
    const shows_caret = is_focused and !state.hides_caret and !state.hasSelection() and
        state.blink.isShownAfter(nanosOf(core.now) - store.blink_start);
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
    const sheet = styles.controlColorsOf(core, state.view, state.box, state.text_color);
    const selection: Color = if (sheet.accent) |accent| .{
        .r = accent.r,
        .g = accent.g,
        .b = accent.b,
        .a = @intCast(@as(u16, accent.a) * selection_alpha / 255),
    } else state.selection_color;
    return .{ .caret = sheet.caret orelse state.caret_color, .selection = selection };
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
    }
}

/// Tells the input method where the caret of the field with `key` was last
/// placed, from the field's top-left corner. Only the focused field's
/// caret counts.
fn reportCaret(core: *Core, key: Tape.Key, state: *const State) void {
    const rects = core.views.items(.tape)[state.view].nodes.items(.rect);
    const box = rects[state.box];
    const shown = rects[state.caret];
    TextInput.reportCaret(core, state.view, key, .{ .x = shown.x - box.x, .y = shown.y - box.y, .w = shown.w, .h = shown.h });
}

/// Puts the caret that `reportCaret` reported where the window shows it,
/// as the frame after a paint would, for a field that gains the focus with
/// no paint to come. It reaches the frame's `TextInput.afterPaint` no
/// second way, since a second caller kept that from being inlined into the
/// frame and cost every frame about 16 instructions.
fn placeCaret(core: *Core, state: *const State) void {
    const reported = if (core.text_input.caret) |*reported| reported else return;
    const tape = &core.views.items(.tape)[state.view];
    const shown = tape.nodes.items(.rect)[state.caret];
    const origin = viewOrigin(core, state.view);
    const moved = hit.shift(tape, state.caret, core.scene.scale);
    reported.placed = .{ .x = (origin.x + shown.x) - moved.x, .y = (origin.y + shown.y) - moved.y, .w = shown.w, .h = shown.h };
}

/// Puts what is selected on the primary selection, when anything is.
fn copyPrimary(ui: *Ui, model: *const Model, bytes: []const u8) void {
    const selected = model.selected(bytes);
    if (selected.len != 0) ui.copy(.primary, selected);
}

/// Runs the command `action` names, if it is one of `actions` or a command
/// of the clipboard.
fn run(ui: *Ui, model: *Model, options: Options, action: input.Action) Result {
    const list = options.text;
    inline for (@typeInfo(Model.Motion).@"enum".field_names) |name| {
        const motion = @field(Model.Motion, name);
        if (action == actions.move(motion)) {
            model.move(list.items, motion, .collapse);
            return .{};
        }
        if (action == actions.select(motion)) {
            model.move(list.items, motion, .extend);
            return .{};
        }
        if (action == actions.delete(motion)) return .{ .changed = model.delete(list, motion) };
    }
    switch (action) {
        actions.select_all => model.selectAll(list.items),
        actions.submit => return .{ .submitted = true },
        input.actions.copy, input.actions.cut => {
            const selected = model.selected(list.items);
            if (selected.len == 0) return .{};
            ui.copy(.clipboard, selected);
            if (action == input.actions.cut) return .{ .changed = model.delete(list, .forward) };
        },
        input.actions.paste => ui.requestPaste(.clipboard),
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
            if (action == actions.move(motion)) return moveFlipped(model, bytes, motion, .collapse);
        }
        inline for (.{ .backward, .forward, .word_backward, .word_forward }) |motion| {
            if (action == actions.select(motion)) return moveFlipped(model, bytes, motion, .extend);
        }
    }
    const side: caret.Side = if (action == actions.move(.backward))
        .left
    else if (action == actions.move(.forward))
        .right
    else
        return false;
    const edges = state.edges.items;
    if (!state.is_rtl and caret.isLeftToRight(edges)) return false;
    const selected = model.selection(bytes);
    if (selected.len() != 0) {
        const toward_end = (side == .right) != state.is_rtl;
        model.moveTo(bytes, if (toward_end) selected.end else selected.start, .collapse);
        return true;
    }
    const target = caret.visualNeighbor(edges, state.caret_offset, side) orelse return true;
    model.moveTo(bytes, state.authorOffset(target), .collapse);
    return true;
}

/// Moves the model by the motion that goes the other way through the text
/// from `motion`, as an arrow key does in a field that reads right to left.
fn moveFlipped(model: *Model, bytes: []const u8, motion: Model.Motion, mode: Model.Mode) bool {
    const flipped: Model.Motion = switch (motion) {
        .backward => .forward,
        .forward => .backward,
        .word_backward => .word_forward,
        .word_forward => .word_backward,
        else => motion,
    };
    model.move(bytes, flipped, mode);
    return true;
}

/// Replaces the selection with `bytes`, and returns whether the text
/// changed. A failure to grow the text fails the frame.
fn insert(ui: *Ui, model: *Model, options: Options, bytes: []const u8) bool {
    const replaced = model.selection(options.text.items).len();
    model.insert(options.gpa, options.text, bytes) catch |err| {
        if (ui.err == null) ui.err = err;
        return false;
    };
    return bytes.len != 0 or replaced != 0;
}

/// Replaces the selection with the code points of `arrived` that a line of
/// text shows, and returns whether the text changed. A key such as Tab or
/// ctrl with a letter commits a control character, and a line ends at a
/// line terminator, so a field drops both, as HTML's text input strips the
/// line breaks of a paste. The first run of shown code points replaces the
/// selection, even when it is empty, and each later run goes in after it.
fn insertPrintable(ui: *Ui, model: *Model, options: Options, arrived: []const u8) bool {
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
        while (rest.len > 0 and !isShown(utf8.decodeFirst(rest).value)) rest = rest[utf8.decodeFirst(rest).len..];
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
/// the caret at the end.
fn clickAt(core: *const Core, key: Tape.Key, state: *const State, model: *Model, bytes: []const u8, click: Pointer.Click) void {
    if (click.button != .left) return;
    const x = textX(core, key, state, click.position) orelse return;
    const edges = state.edges.items;
    switch (click.count) {
        0, 1 => model.moveTo(bytes, state.authorOffset(caret.nearest(edges, x)), .collapse),
        2 => {
            const range = wordAround(bytes, state.authorOffset(caret.clusterAt(edges, x)));
            model.moveTo(bytes, range.start, .collapse);
            model.moveTo(bytes, range.end, .extend);
        },
        else => {
            model.moveTo(bytes, state.authorOffset(caret.clusterAt(edges, x)), .collapse);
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
    const edges = state.edges.items;
    if (drag.phase == .start) {
        const from = textX(core, key, state, drag.start) orelse return;
        model.moveTo(bytes, state.authorOffset(caret.nearest(edges, from)), .collapse);
    }
    const to = textX(core, key, state, drag.position) orelse return;
    model.moveTo(bytes, state.authorOffset(caret.nearest(edges, to)), .extend);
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
    const origin = viewOrigin(core, state.view);
    const moved = hit.shift(tape, state.area, core.scene.scale);
    const area = tape.nodes.items(.rect)[state.area];
    return ((pointer.x - origin.x) + moved.x - area.x - state.aligned) + state.scroll;
}

/// Where view `index` has its origin in the window, through the slots it
/// and the views above it are mounted in, as the last paint placed them.
fn viewOrigin(core: *const Core, index: u32) Point {
    const views = core.views.slice();
    var origin: Point = .{};
    var at = index;
    while (at != Core.root) {
        const parent = views.items(.parent)[at];
        const slot = views.items(.slot)[at];
        const tape = &views.items(.tape)[parent];
        const rect = tape.nodes.items(.rect)[slot];
        const padding = tape.nodes.items(.layout)[slot].padding;
        const moved = hit.shift(tape, slot, core.scene.scale);
        origin.x += (rect.x + padding.left) - moved.x;
        origin.y += (rect.y + padding.top) - moved.y;
        at = parent;
    }
    return origin;
}

/// Whether the field with `key` is what its view declared when it last
/// rendered, and that view is still mounted.
fn isDeclared(core: *const Core, views: Rows.Slice, key: Tape.Key, state: *const State) bool {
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
/// the texts out.
///
/// Inline, and the work out of line, as `hashLong` is in
/// std/hash/xxhash.zig, so that a window with no field pays one test of
/// a length for it. Inlined whole, the work cost every paint of such a
/// window about 7 instructions in the registers it took.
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
        try placeOne(core, system, states.keys()[i], state);
    }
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
    const area = rects[state.area];
    const caret_x = caret.xOf(edges, state.caret_offset);
    const width = state.caret_width;
    // The text starts at the left of the clip, or ends at its right in a
    // field that reads right to left. It scrolls the least that shows the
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
    const line = &rects[state.text];
    line.x = origin;
    // WebKit's text input centres a line as tall as the font's ascent and
    // descent in its content box, a half pixel down, and its caret and its
    // selection cover that line. A line of the text system keeps the half
    // pixel above its text and rounds its baseline down the line, so the
    // text stays where layout put it.
    const shaped = tape.texts.items[payload];
    const metrics = try system.fontMetrics(gpa, shaped.font, shaped.size * scale);
    const font_height = @round(metrics.ascent) + @round(metrics.descent);
    const half = ((line.h * scale) - font_height) / 2;
    var marks = line.*;
    marks.y = line.y + (@round(half) / scale);
    marks.h = font_height / scale;
    // A caret at the right end of the clip stands inside it, as WebKit
    // draws one there.
    const caret_left = @max(@min(snap(origin + caret_x, scale), (area.x + area.w) - width), area.x);
    rects[state.caret] = .{ .x = caret_left, .y = marks.y, .w = width, .h = marks.h };
    placeSelection(rects, state, origin, marks, scale);
    var underline = rectOver(edges, state.composed, origin, line.*, scale);
    underline.y = (line.y + line.h) - underline_width;
    underline.h = underline_width;
    rects[state.underline] = underline;
    reportCaret(core, key, state);
}

/// Gives the placeholder of the field of `state` the color a sheet's
/// `::placeholder` sets, and its selection the one `::selection` sets
/// behind it, over what its `Look` says, as a page's sheet stands over a
/// browser's own look of a field. The color of selected text stays the
/// text's, since a text paints in one color.
fn followSheet(core: *Core, styles: *Styles, tape: *Tape, payload: u32, state: *State) Allocator.Error!void {
    const element: tree.Element = .{ .view = state.view, .node = state.box };
    if (state.is_placeholder) {
        const placeholder = try pseudo_cascade.fieldLookOf(styles, core, element, .placeholder);
        if (placeholder.color) |color| tape.texts.items[payload].color = color;
    }
    const selection = try pseudo_cascade.fieldLookOf(styles, core, element, .selection);
    state.selection_color = selection.background orelse state.look_selection_color;
}

/// Puts each element of the selection of the field of `state` over one
/// stretch of the line laid out at `line` and moved to `origin`, left to
/// right, and the rest out of sight. The last one covers every stretch
/// that has no element of its own.
fn placeSelection(rects: []geometry.Rect, state: *const State, origin: f32, line: geometry.Rect, scale: f32) void {
    const spans = state.spans.items;
    for (0..state.selection_slots) |k| {
        const node = state.selection + k;
        if (k >= spans.len) {
            rects[node] = .{ .x = origin, .y = line.y, .w = 0, .h = line.h };
            continue;
        }
        const last = if (k + 1 == state.selection_slots) spans[spans.len - 1] else spans[k];
        const left = snap(origin + spans[k].left, scale);
        const right = snap(origin + last.right, scale);
        rects[node] = .{ .x = left, .y = line.y, .w = right - left, .h = line.h };
    }
}

/// How thick a composition's underline is, in logical pixels.
const underline_width = 1;

/// The rectangle over the part `range` of a line laid out at `line` and
/// moved to `origin`, through the edges of its text.
fn rectOver(edges: []const caret.Edge, range: Model.Range, origin: f32, line: geometry.Rect, scale: f32) geometry.Rect {
    const start = snap(origin + caret.xOf(edges, range.start), scale);
    const end = snap(origin + caret.xOf(edges, range.end), scale);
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

    fn deinit(log: *Log) void {
        log.text.deinit(log.gpa);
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

    // The caret stands after the fifth character.
    const drawn = (try quadOf(window, (Look{}).caret)).?;
    try testing.expectEqual(text_x + (5 * 7), drawn.x);
    try testing.expectEqual(1, drawn.w);
    // It is as tall as the line, which is the field less its border and
    // padding.
    try testing.expectEqual((try window.find(name_field)).rect.h - 14, drawn.h);

    // Text typed in the middle goes in at the caret.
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
    // A move changes no text.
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
    // "ab " then three Hebrew letters of two bytes each, then " c". The
    // Hebrew stands reversed, from x 21 to 42 past the text's start. As in
    // WebKit's text input, the boundary before the Hebrew, offset 3, stands
    // after the space, at the Hebrew's left edge, and the boundary after
    // it, offset 9, before the next space, at its right edge, so each
    // press of an arrow moves the caret one place on screen, 7 to the side,
    // and every edge of the Hebrew is a place.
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
    // Shift with an arrow extends the selection through the text in order,
    // as WebKit's does.
    try window.key("shift+right");
    try testing.expectEqual(3, log.model.caret);
    try testing.expectEqual(2, log.model.anchor);
    try window.key("shift+right");
    try testing.expectEqual(5, log.model.caret);
    // With text selected, an arrow goes to that end of the selection.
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
    // Three Hebrew letters, then " ab": the start of the text is before
    // the Hebrew, whose start stands at its right, and the caret shows at
    // the left end of the line, where WebKit's shows it.
    try window.typeText("\u{5d0}\u{5d1}\u{5d2} ab");
    try window.key("home");
    try testing.expectEqual(0, log.model.caret);
    try testing.expectEqual(text_x, (try quadOf(window, look.caret)).?.x);
    try window.key("end");
    try testing.expectEqual(9, log.model.caret);
    try testing.expectEqual(text_x + (6 * 7), (try quadOf(window, look.caret)).?.x);
    // From the start, the right arrow steps into the Hebrew at its left.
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
    // "ab ", alef, bet and gimel, " c": the Hebrew stands reversed, alef at
    // its right end, from 35 to 42 past the text's start.
    try window.typeText("ab \u{5d0}\u{5d1}\u{5d2} c");
    try window.key("home");
    try window.key("right");
    // "b", the space and alef: "b" and the space side by side, and alef
    // apart, as WebKit paints that selection.
    for (0..3) |_| try window.key("shift+right");
    try testing.expectEqualStrings("b \u{5d0}", log.model.selected(log.text.items));
    const two = try quadsOf(window, look.selection);
    defer testing.allocator.free(two);
    try testing.expectEqualSlices(Rect, &.{
        .{ .x = text_x + 7, .y = two[0].y, .w = 14, .h = two[0].h },
        .{ .x = text_x + 35, .y = two[0].y, .w = 7, .h = two[0].h },
    }, two);
    // No caret shows while text is selected, as in a browser.
    try testing.expectEqual(null, try quadOf(window, look.caret));
    // Bet joins alef, and gimel and the space after join the Hebrew's left
    // end to the space: one stretch from "b" to the end of the space.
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

    // A collapsing move goes to that end of the selection.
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

    // A delete with nothing to take changes nothing.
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

    // The text a press of Space types reaches no element when a binding
    // took the press.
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
    // The text shows inside the border and the padding, 9 from each side.
    const right = (box.x + box.w) - 9;

    // The placeholder ends at the right, "Your name" 9 wide in sevens. A
    // glyph is as wide as its bitmap, which the testing stack makes 1 less
    // than its advance.
    const placeholder = try glyphEnds(window, look.placeholder);
    try testing.expectEqual(right - (9 * 7), placeholder[0]);
    try testing.expect(placeholder[1] <= right and placeholder[1] > right - 7);
    // A focused empty field shows its caret at the right, inside the clip.
    try window.key("tab");
    try testing.expectEqual(right - 1, (try quadOf(window, look.caret)).?.x);

    // "abc" reads left to right at the right end, and its end is at the
    // line's left end, where WebKit shows a caret after typing.
    try window.typeText("abc");
    try testing.expectEqual(right - 21, (try glyphEnds(window, look.color))[0]);
    try testing.expectEqual(right - 21, (try quadOf(window, look.caret)).?.x);
    // Home goes to the start of the text, at the right end, and the left
    // arrow then steps to the place left of it on screen, before "c".
    try window.key("home");
    try testing.expectEqual(0, log.model.caret);
    try testing.expectEqual(right - 1, (try quadOf(window, look.caret)).?.x);
    try window.key("left");
    try testing.expectEqual(2, log.model.caret);
    try testing.expectEqual(right - 7, (try quadOf(window, look.caret)).?.x);
    // Shift with the left arrow goes on toward the end of the text, which
    // is the way the field reads.
    try window.key("shift+left");
    try testing.expectEqualStrings("c", log.model.selected(log.text.items));
    try window.key("end");
    try testing.expectEqual(3, log.model.caret);
    try testing.expectEqual(right - 21, (try quadOf(window, look.caret)).?.x);

    // Hebrew reads from the right too, its first letter at the right end.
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
    // 40 letters, 280 wide in a clip 182 wide: the end of the text is at
    // the line's left end, which shows at the clip's left, with the caret.
    try window.typeText("abcdefghijklmnopqrstuvwxyz0123456789ABCD");
    try testing.expectEqual(left, (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(left, try firstGlyphX(window));
    // The start of the text is at the right end, which scrolls back in.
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
    // 16 past the text's start is nearer the edge at 14 than the one at 21.
    for ([_]struct { f32, usize }{ .{ 16, 2 }, .{ 19, 3 }, .{ 1, 0 }, .{ 150, 5 } }) |click| {
        // Clicks this close together and this soon after would count up.
        try harness.advance(.fromSeconds(1));
        try window.clickAt(name_field, alongText(click[0]));
        try testing.expectEqual(click[1], log.model.caret);
        try testing.expectEqual(click[1], log.model.anchor);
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
    // On the right half of the "o" of "two", whose nearest boundary is
    // after it, the double click still selects the word it is on.
    const on_two = alongText((6 * 7) + 5);
    try window.clickAt(name_field, on_two);
    try testing.expectEqual(7, log.model.caret);
    try window.clickAt(name_field, on_two);
    try testing.expectEqualStrings("two", log.model.selected(log.text.items));
    try testing.expectEqual(7, log.model.caret);
    try window.clickAt(name_field, on_two);
    try testing.expectEqualStrings("one two, three", log.model.selected(log.text.items));
    try testing.expectEqual(14, log.model.caret);

    // A run of punctuation and a run of white space are words of their own,
    // and past either end of the text, inside the field, is the word there.
    const pairs = [_]struct { f32, []const u8 }{ .{ (7 * 7) + 2, "," }, .{ (8 * 7) + 2, " " }, .{ 150, "three" }, .{ -5, "one" } };
    for (pairs) |pair| {
        try harness.advance(.fromSeconds(1));
        try window.clickAt(name_field, alongText(pair[0]));
        try window.clickAt(name_field, alongText(pair[0]));
        try testing.expectEqualStrings(pair[1], log.model.selected(log.text.items));
    }
    // The selection shows behind the word, while the field has the focus.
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
    // While the button is held, the selection follows the pointer.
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
    // Past the end of the field, outside the window, the selection reaches
    // the end of the text.
    try window.dragAt(name_field, alongText(0), .{ .x = 900, .y = 400 }, 2);
    try testing.expectEqualStrings("one two three", log.model.selected(log.text.items));
    // A drag selects and changes no text.
    try testing.expectEqual(1, log.changes);
}

test "copy, cut and paste go through the clipboard, on the keys of the desktop's fields" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const window = try openForm(&harness, &log);

    try window.click(name_field);
    try window.typeText("one two three");
    // Nothing selected copies nothing.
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
    // A paste that nobody asked for brings nothing.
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
    // Longer than the event of a key holds, from an input method.
    const long = "a commit longer than thirty-two bytes";
    try window.act(&.{.{ .commit = long }});
    try testing.expectEqualStrings("[first linesecondline" ++ long ++ "]", log.text.items);
    // Nothing a line shows still replaces the selection.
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
    // A drag puts what it selected there once it ends.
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

    // The input method's cursor may stand inside what it composes, with a
    // part highlighted, or not show at all.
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

    // The composition ends with the focus.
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
    // With the caret after "a", "axyzb" shows. The boundaries inside "xyz"
    // and after it stand where the composition does, and the one after "b"
    // is the end of "ab".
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
    // The focus leaves and comes back, and no body runs to report the caret.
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
    // The first key that a binding takes grows what keys need, once.
    try window.key("left");
    try window.key("right");
    try testing.expectEqual(text_x + (7 * 7), (try quadOf(window, look.caret)).?.x);
    const runs = log.form_runs;

    try window.key("tab");
    try testing.expect(try window.isFocused(.{ .id = .named("ok") }));
    try testing.expectEqual(null, try quadOf(window, look.caret));
    // The border and the caret, and nothing else.
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try testing.expectEqual(0, window.lastFrame().allocations);
    try window.key("shift+tab");
    try testing.expectEqual(text_x + (7 * 7), (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try testing.expectEqual(runs, log.form_runs);

    // With text selected, the selection shows and the caret does not.
    try window.key("shift+left");
    try testing.expectEqual(null, try quadOf(window, look.caret));
    try testing.expectEqual(7, (try quadOf(window, look.selection)).?.w);
    const selected_runs = log.form_runs;
    try window.key("tab");
    try testing.expectEqual(null, try quadOf(window, look.selection));
    // The border and the selection.
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try window.key("shift+tab");
    try testing.expectEqual(7, (try quadOf(window, look.selection)).?.w);
    try testing.expectEqual(null, try quadOf(window, look.caret));
    try testing.expectEqual(Core.FrameStats{ .records_patched = 2 }, window.lastFrame().stats);
    try testing.expectEqual(selected_runs, log.form_runs);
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
        try testing.expectEqual(0, window.lastFrame().allocations);
        try harness.advance(.fromMilliseconds(half));
        try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, look.caret)).?.x);
        try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, window.lastFrame().stats);
        try harness.advance(.fromMilliseconds(half - 1));
    }
    try testing.expectEqual(runs, log.form_runs);
    try testing.expectEqual(runs, log.form_runs);

    // Ten seconds after the last key, the caret stays shown and the window
    // has no reason to wake.
    try harness.advance(.fromMilliseconds(look.blink.timeout_ms));
    try testing.expectEqual(text_x + (3 * 7), (try quadOf(window, look.caret)).?.x);
    try testing.expectEqual(null, nextBlink(&window.window.core));
    try harness.advance(.fromMilliseconds(half));
    try testing.expectEqual(0, window.lastFrame().frames);
    // A key starts the blink again, from shown.
    try window.key("left");
    try testing.expect(nextBlink(&window.window.core) != null);
    try harness.advance(.fromMilliseconds(half));
    try testing.expectEqual(null, try quadOf(window, look.caret));
    // A field without the focus blinks nothing.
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
        // Hidden when it times out, it shows then.
        .{ 2500, false, 2600 },
        .{ 2600, true, null },
        .{ 9000, true, null },
    }) |step| {
        try testing.expectEqual(step[1], blink.isShownAfter(step[0] * ms));
        try testing.expectEqual(if (step[2]) |next| next * ms else null, blink.nextChangeAfter(step[0] * ms));
    }
    // Shown when it times out, it stays so.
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
    // The text shows in 182 inside the border and padding: 200 less 9 on
    // each side.
    const shown = 182;

    try window.click(name_field);
    try window.typeText("abcdefghijklmnopqrstuvwxyz0123456789ABCD");
    const scroll = (40 * 7 + 1) - shown;
    try testing.expectEqual(text_x - scroll, try firstGlyphX(window));
    try testing.expectEqual(text_x + shown - 1, (try quadOf(window, look.caret)).?.x);

    // A caret that moves inside the shown part moves the text not at all.
    try window.key("left");
    try window.key("left");
    try testing.expectEqual(text_x - scroll, try firstGlyphX(window));
    try window.key("home");
    try testing.expectEqual(text_x, try firstGlyphX(window));
    try testing.expectEqual(text_x, (try quadOf(window, look.caret)).?.x);

    // A click on the scrolled text finds the character under the pointer.
    try window.key("end");
    const y = (try window.find(name_field)).center().y;
    const at: Point = .{ .x = text_x + 10, .y = y };
    try window.act(&.{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(@divFloor(scroll + 10 + 3, 7), log.model.caret);

    // Deleting the text pulls it back to the start.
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
    // Far wider than the field, with a place to wrap after every word,
    // which a text that sets no wrap takes.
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
    // The first text the field shapes grows what zui keeps for it, which
    // shows that the counts below would see an allocation.
    try window.typeText("warm");
    try testing.expect(window.lastFrame().allocations > 0);
    try window.key("shift+left");
    for (0..3) |_| {
        window.window.invalidate();
        try window.settle();
        try testing.expectEqual(1, window.lastFrame().frames);
        try testing.expectEqual(0, window.lastFrame().allocations);
    }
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
    \\.name:user-invalid { background-color: #ffe4e6 !important }
    \\.name:placeholder-shown:required:invalid { border-color: #a16207 !important }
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
    // The placeholder takes the sheet's color, and the empty required
    // field is invalid from the start, but not yet to the user.
    try testing.expectEqual("Your name".len - 1, try glyphsIn(window, .rgb(0x15803d)));
    try testing.expect(try hasRecordIn(window, .rgb(0xa16207)));
    try testing.expect(!try hasRecordIn(window, invalid_background));

    try window.click(name_field);
    try testing.expect(!try hasRecordIn(window, invalid_background));
    // Leaving it empty makes it invalid to the user.
    try window.click(.{ .id = .named("ok") });
    try testing.expect(try hasRecordIn(window, invalid_background));

    // Text makes it valid, and the selection paints the sheet's color.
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

    // The desktop turns dark, with an accent: the selection takes the
    // accent, and no body runs.
    const runs = log.form_runs;
    window.window.setDesktopPreferences(.{ .color_scheme = .dark, .accent_color = .rgb(0x1c71d8) });
    try window.settle();
    try testing.expectEqual(runs, log.form_runs);
    try testing.expect(try quadOf(window, .{ .r = 0x1c, .g = 0x71, .b = 0xd8, .a = selection_alpha }) != null);
    try window.key("right");
    try testing.expect(try quadOf(window, .rgb(0x00ff00)) != null);
}
