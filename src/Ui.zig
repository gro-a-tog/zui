//! What a view's `render` receives: the calls that declare its elements and
//! the queries that report their input.
//!
//! A body declares elements in order. `open` starts one and `close` ends it,
//! as `start` and `end` do for a `std.Progress.Node` (std/Progress.zig), and
//! `mount` puts a child view in a slot. Every declaration goes straight into
//! the tape of the view whose body is running.
//!
//! A body runs in one of two modes, and reads the same either way. To
//! render, it rebuilds its view's tape. For an event, it declares into a
//! scratch tape that is thrown away, only the views on the way to the event
//! run, and a query such as `wasClicked` answers true for the element the
//! event names, so that the body reacts where it declares the element. One
//! field says which, as `mode` does for a `std.Io.File.Reader`
//! (std/Io/File/Reader.zig). A body changes state only inside such a query.
//!
//! Declarations return no error. The first allocation failure is kept in
//! `err`, as `std.Io.File.Writer` keeps its `err` (std/Io/File/Writer.zig),
//! every later declaration does nothing, and the frame fails with
//! `error.OutOfMemory`. This is because `defer ui.close(node)` cannot `try`,
//! and because a render that declares no more than the last one reuses its
//! capacity, so only a growing render can fail.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.lang.assert;
const Io = std.Io;
const accessibility = @import("accessibility.zig");
const animation = @import("animation.zig");
const view_transition = @import("view_transition.zig");
const desktop = @import("desktop.zig");
const dialogs = @import("dialog.zig");
const modals = @import("modal.zig");
const edit = @import("edit.zig");
const element_rect = @import("element_rect.zig");
const element_state = @import("element_state.zig");
const scrolling = @import("scroll.zig");
const scrollbar = @import("scrollbar.zig");
const sliders = @import("slider.zig");
const text_selection = @import("selection.zig");
const field = @import("field.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const Icon = @import("icon.zig").Icon;
const paragraph = @import("layout/inline.zig");
const query = @import("css/query.zig");
const images = @import("image.zig");
const videos = @import("video.zig");
const inherit = @import("inherit.zig");
const input = @import("input.zig");
const Keyboard = @import("Keyboard.zig");
const trace = @import("trace.zig");
const Layer = @import("overlay/Layer.zig");
const layers = @import("scene/layers.zig");
const text_decoration = @import("scene/text_decoration.zig");
const looks = @import("looks.zig");
const measured_list = @import("measured_list.zig");
const paths = @import("path.zig");
const Pointer = @import("Pointer.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const text_element = @import("text/element.zig");
const TextInput = @import("TextInput.zig");
const timer = @import("timer.zig");
const tooltips = @import("overlay/tooltip.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");
const Generated = @import("css/cascade/Generated.zig");
const stale_views = @import("debug/stale.zig");
const Ui = @This();

pub const Node = Tape.Node;

/// An element whose `open` has run and whose `close` has not.
pub const Open = struct {
    node: u32,
    key: Tape.Key,
    /// How many children it has so far.
    children: u32,
};

core: *Core,
/// Why the bodies run.
mode: Mode = .render,
/// The view whose body is running.
current: u32,
/// That view's key, which stands in for the key of a parent above its first
/// element.
key: Tape.Key,
/// That view's tape. It points into the window's rows, which move when a
/// mount adds a row.
tape: *Tape,
/// The columns of that tape, and its length while the body runs. Finding
/// the columns again for every element costs more than writing one, so the
/// tape learns its new length only when the body ends.
nodes: std.MultiArrayList(Tape.Element).Slice = .empty,
/// Where that view's open elements start in `core.open`.
base: usize,
/// How many bodies are running, one inside the other.
depth: u32 = 0,
err: ?Allocator.Error = null,
/// The group the innermost open element hands down, as the elements of the
/// running bodies declared it in Zig: what a text that sets nothing of its
/// own shows with. Read it through `currentGroup`, which first ends the
/// groups of the elements that closed since. It is the defaults while no
/// scope holds.
group: inherit.Group = .defaults,
/// The values of `group`, which a text copies. Read it through
/// `textStyle`, as `group` is read.
text_style: style.Inherited.Resolved = .{},
/// The innermost open element of the running body that set a text color,
/// as an index into its tape, or the root when none did. A text or an icon
/// declared here takes its color from it, and so do the looks that reach
/// one: see `Tape.Text.color_source`. Read it after `currentGroup`, as
/// `group` is read.
color_source: u32 = 0,
/// How many times a body declared a direction with `styleDirection` this
/// frame. A view whose body leaves it as it was declared none, and its
/// texts read left to right as they were declared, so that a view with no
/// direction costs a compare.
directions: u32 = 0,
/// How many of the window's `scopes` hold, from the first. One whose
/// element closed stays until `currentGroup` next runs, so that `close`
/// costs nothing for the many elements that set nothing, and the list
/// keeps those past the depth until the next push.
scope_depth: u32 = 0,
/// Whether the window's sheet makes boxes for `::before` and `::after`,
/// which an element that declares something selectors read may then have.
/// The first such element of a frame finds out, so that a body that
/// declares none pays nothing for it.
generates: Generates = .unknown,
/// Whether the element being opened is a paragraph, whose marker and
/// `::before` box go after its anchor, and those boxes until they do.
defers_before: bool = false,
deferred_before: ?Generated.Plan.Box = null,
deferred_marker: ?Generated.Plan.Box = null,
/// Whether the box being appended is replaced, a picture or a path, which
/// takes no `::before` or `::after` box, as an `img` takes none in a
/// browser (CSS 2.1 §12.1 leaves it to them).
is_replaced: bool = false,
/// Whether the bodies of this frame pushed onto `Styles.afters`, which a
/// frame that failed may have left full.
has_afters: bool = false,

pub const Generates = enum { unknown, no, yes };

/// An open element that declared what its descendants inherit, which
/// `styleText` pushes onto the window's `scopes`. It names the element as
/// `std.Progress.Ipc.Index` names a slot, by its place and by what tells it
/// from whatever takes the place after it: its index in `core.open`, and
/// its node and key, which an element opened there after it closed does not
/// share.
pub const Scope = struct {
    owner: u32,
    node: u32,
    key: Tape.Key,
    /// How many bodies were running, one inside the other, when it was
    /// pushed: the `depth` of its body.
    depth: u32,
    /// The group in effect outside it, which takes over once it closes, and
    /// its values.
    outer: inherit.Group,
    outer_style: style.Inherited.Resolved,
    /// The `color_source` outside it, which takes over too.
    outer_source: u32,
    /// What the element declared, which a second `styleText` goes over.
    declared: style.Inherited = .{},
    /// The color of the element's disabled look, which goes over any text
    /// style the element sets, as a look's color goes over the element's
    /// own text color.
    disabled_color: ?geometry.Color = null,
};

pub const Mode = enum {
    /// The bodies rebuild their tapes for a frame.
    render,
    /// The bodies react to the event in `core.delivery`.
    event,
};

/// Opens an element that arranges the elements declared before its `close`.
/// A body declares one element, or one mounted view, at its top, and
/// everything else inside it.
///
/// Inline, so that the fields of `box` go from the call straight into the
/// tape's columns. Handed over as one value in memory, a box costs about as
/// much again to read back as the element costs to write.
pub inline fn open(ui: *Ui, box: style.Box) Node {
    const core = ui.core;
    if (core.open.items.len == core.open.capacity) ui.reserveOpen() catch |err| return ui.fail(err);
    const element = ui.append(.box, box, 0) catch |err| return ui.fail(err);
    core.open.appendAssumeCapacity(.{ .node = element.index, .key = element.key, .children = 0 });
    if (box.states.contains(.disabled)) if (box.disabled.color) |color| ui.colorDisabled(color);
    return @fromBackingInt(element.index);
}

/// Gives the texts and icons inside the innermost open element, which is
/// disabled, the color of its disabled look, from here to its `close`.
fn colorDisabled(ui: *Ui, color: geometry.Color) void {
    ui.styleText(.{ .color = color });
    if (ui.err != null) return;
    ui.core.scopes.items[ui.scope_depth - 1].disabled_color = color;
}

/// Opens a scroll container, which is an element as `open` makes one with
/// `box`, and which `close` closes. Its children lay out with no bound
/// along the axes it scrolls, and nothing of theirs shows outside its
/// border. A wheel or a touchpad that scrolls over it moves them, as far as
/// they reach and no further, and no body runs and nothing is laid out for
/// it. It scrolls along `box.scroll`, or, when that is `none`, along its
/// direction.
///
/// zui keeps how far it scrolled while the body declares it under the same
/// key, so a container whose place among its siblings changes needs an
/// `id`. `scrollOffset` reads the offset and `scrollTo` sets it.
pub inline fn scroll(ui: *Ui, box: style.Box) Node {
    var container = box;
    if (container.scroll == .none) container.scroll = switch (box.direction) {
        .column => .vertical,
        .row => .horizontal,
    };
    return ui.open(container);
}

/// What `scrollList` takes.
pub const ListOptions = struct {
    /// How many rows the list has.
    count: usize,
    /// The height of every row, in logical pixels. Each row declares this
    /// height, and the list places row `i` at `i` times it.
    row_height: f32,
    /// How many rows the body declares past each edge of what shows, beyond
    /// the one row on each side that the keyboard's focus moves to. A scroll
    /// of up to this many rows runs no body.
    overscan: u32 = 8,
    /// The container: how it sizes, its padding, and what it paints. The
    /// list lays its rows out in a column with no gap between them, and
    /// scrolls them up and down, or also to the side when this scrolls
    /// along both axes or to the side.
    box: style.Box = .{ .width = .fill, .height = .fill },
};

/// A virtual list that `scrollList` or `measuredList` opened.
pub const List = struct {
    /// The scroll container, which `close` closes.
    node: Node,
    /// The first row the body declares, and one past the last.
    first: usize,
    end: usize,
    /// The height of every row, or zero for a list of rows of different
    /// heights.
    row_height: f32,
    /// The container's key, for a measured list, by which any body reaches
    /// its rows with `replaceRows`.
    key: Tape.Key = @fromBackingInt(0),
};

/// Opens a virtual list: a scroll container of `options.count` rows of
/// `options.row_height` each, of which the body declares only the rows from
/// `first` up to `end` of the result, in order, inside it, before it closes
/// `node` with `close`. Those are the rows that show, one more on each side,
/// and `options.overscan` more. The rows declared stand where the whole list
/// would put them, and the container's content is as tall as every row, so
/// a scroll moves through the whole list.
///
/// A scroll that leaves fewer than one row declared past either edge of
/// what shows runs the body of the list's view once, to declare the rows
/// around where it stopped. Any other scroll runs no body. A row is best a
/// mounted view, with its index as its `id`, so that a row which stays
/// declared and whose props did not change keeps its tape and its records.
///
/// zui keeps the list's offset under `id` as it keeps a scroll container's.
pub fn scrollList(ui: *Ui, id: Tape.Id, options: ListOptions) List {
    assert(options.row_height > 0);
    var box = options.box;
    box.id = id;
    box.direction = .column;
    box.gap = 0;
    box.scroll = if (box.scroll.isHorizontal()) .both else .vertical;
    const node = ui.open(box);
    const rows = ui.listRows(node, options, box);
    // Stands for the rows before the first one declared.
    ui.close(ui.open(.{ .height = .{ .fixed = @as(f32, @floatFromInt(rows.first)) * options.row_height } }));
    return .{ .node = node, .first = rows.first, .end = rows.end, .row_height = options.row_height };
}

/// What `measuredList` takes.
pub const MeasuredListOptions = measured_list.Options;

/// Opens a virtual list of `options.count` rows whose heights differ, as
/// gpui's `list()` is: a chat, a log, a list of mail. The body declares
/// only the rows from `first` up to `end` of the result, in order, one
/// element to a row, inside it, before it closes `node` with `close`. Each
/// row sizes itself, and its element's box, from the top of one row to the
/// top of the next, is its height.
///
/// The list measures the rows it lays out, takes each row that no frame
/// has laid out to be as tall as the mean of those it did, and keeps the
/// row at its top in place as heights become known. A scroll that stays
/// inside the rows declared runs no body, and one that leaves them runs
/// the body of the list's view once. With `.alignment = .bottom`, rows that
/// do not fill the list stand at its bottom and a new list shows its end.
/// With `.follow = .end`, a list at its end stays there as rows arrive and
/// grow, until a scroll up, and again from a scroll back down to the end.
/// A row is best a mounted view, with a stable `id`, so that a row which
/// stays declared and whose props did not change keeps its tape.
///
/// Rows that arrive or leave at the end need no word: the count says so.
/// Rows replaced anywhere else are told with `replaceRows`, and
/// `scrollToRow` brings a row whole into view.
///
/// zui keeps the rows' heights and where the list is scrolled under the
/// list's key, which `id` makes in its view, and keeps them when the list
/// goes: when its view goes, or when a render of its view leaves it out.
/// The next list declared under that key shows the row that stood at its
/// top where it stood, or its end when it was at its end, from its first
/// frame, as gpui's list does from the `ListState` its view keeps. The
/// window keeps the places of the `measured_list.most_gone` lists that went
/// last, and each costs 16 bytes for each of its rows.
///
/// A list that went with its view finds its row again by the `id` the body
/// gave the row's element, so that rows that came in front of it while it
/// was gone, which no body could tell it of, move it with them: it looks
/// among the rows it declares around the place it left, then where the row
/// stands if every row that came while it was gone came in front of it. A
/// list that finds the row in neither place shows its end, as one does
/// whose rows all went. A list that a render of its view left out keeps
/// the row's index, as one does whose rows have no `id`. A body whose rows
/// moved otherwise tells the list with `replaceRows`, through the `List` it
/// kept, which reaches a list that went as it reaches any; shows the row it
/// wants with `scrollToRow`, or the offset it wants with `scrollTo` in the
/// render that brings the list back, which wins over the place it kept; or
/// declares the list under another `id`, which starts a new list at its top
/// or its end.
pub fn measuredList(ui: *Ui, id: Tape.Id, options: MeasuredListOptions) List {
    return measured_list.declare(ui, id, options);
}

/// Tells measured list `list` that the `len` rows from `start` were
/// replaced with `count` new ones, as `std.ArrayList.replaceRange` replaces
/// items: rows inserted where `len` is zero, rows removed where `count` is.
/// The new rows are measured when they show, and the row at the top stays
/// in place, under its new number. A body tells it where it changes the
/// rows, in an event pass, from any view, since `list` carries the list's
/// key. A render tells nothing, since it would tell again each time it
/// rendered.
pub fn replaceRows(ui: *Ui, list: List, start: usize, len: usize, count: usize) void {
    if (ui.mode != .event or ui.err != null or list.row_height != 0) return;
    measured_list.replaceRows(ui.core, list.key, start, len, count) catch |err| {
        ui.err = err;
    };
}

/// The rows a body declares in list `node`. To render, they are those
/// around what showed in the last frame, and the list's clip keeps them. In
/// an event pass, they are those the last render declared, which the event
/// found the list showing, and of them those that still exist.
fn listRows(ui: *Ui, node: Node, options: ListOptions, box: style.Box) Tape.List.Rows {
    if (ui.err != null) return .{};
    const count: u32 = @intCast(options.count);
    switch (ui.mode) {
        .event => {
            const tape = ui.core.tapeOf(ui.current);
            const clip = tape.clipByKey(ui.keyOf(node)) orelse return .{};
            const list = tape.clips.items[clip].list orelse return .{};
            const end = @min(list.rows.end, count);
            return .{ .first = @min(list.rows.first, end), .end = end };
        },
        .render => {
            const clips = ui.tape.clips.items;
            const clip = &clips[clips.len - 1];
            assert(clip.node == @backingInt(node));
            var list: Tape.List = .{
                .count = count,
                .row_height = options.row_height,
                .overscan = options.overscan,
                .lead = box.padding.top,
            };
            // A list that no frame has painted guesses that it is as tall as
            // the window. Paint measures it, and a list that is taller runs
            // again in the same frame.
            const extent = if (clip.rect.h > 0) clip.rect.h else ui.core.scene.viewport.h;
            list.rows = list.window(clip.offset.y, extent);
            clip.list = list;
            return list.rows;
        },
    }
}

/// Declares a text field with `id` that shows and edits `options.text`, with
/// its caret and selection in `model`. The author keeps both and hands the
/// same two to every run of the body. Returns what happened to the field in
/// the event this body runs for: typed text goes in at the caret, a click
/// puts the caret at the boundary nearest the pointer, and the bindings of
/// `zui.field.keymap` move it, select, delete and submit. The result's
/// `node` is the element that takes the field's focus, which `focus` takes
/// in an event pass: `ui.focus(result.node)`.
///
/// With `options.is_secret`, the field hides what it holds, as a password
/// field does, and gives none of it to the clipboard or to a tool that
/// reads the window.
///
/// Under a sheet the field is an `input`, as an area is a `textarea`, and
/// the sheet styles it over zui's own look, its text's color, size and
/// font among the rest, as `zui.field.Look` says.
///
/// zui keeps how far the text is scrolled and where the caret was drawn, by
/// the field's key, so a field whose place among its siblings changes needs
/// a stable `id`. The body runs again when the field gains or loses the
/// focus, which shows or hides its caret.
pub fn textField(ui: *Ui, id: Tape.Id, model: *edit.Field, options: field.Options) field.Result {
    return field.declare(ui, id, model, options);
}

/// Declares a text area with `id`: a field of several lines over the same
/// text and the same `model` as `textField` takes. Its text wraps to its
/// width, and it is as high as its rows, from the least to the most that
/// `options.rows` names, past which the rows scroll inside it. Returns what
/// happened to the area in the event this body runs for, and the element
/// that takes its focus, as `textField` does.
///
/// The caret moves by the rows as drawn, with the bindings of
/// `zui.field.area_keymap`. Those bind no Enter: a window's keymap says
/// which key submits the area and which breaks its line, with
/// `zui.field.enter_sends`, `zui.field.enter_breaks`, or bindings of its
/// own. Typed and pasted text keeps its line breaks, each as one line feed.
pub fn textArea(ui: *Ui, id: Tape.Id, model: *edit.Field, options: field.AreaOptions) field.Result {
    return field.declareArea(ui, id, model, options);
}

/// Declares a slider with `id` that shows `options.value` between
/// `options.min` and `options.max`: a track, the filled part of it up to
/// the value, and a thumb at the value. The author keeps the value and
/// hands it to every run of the body. Returns what happened to the slider
/// in the event this body runs for: a click on the track and a drag of the
/// thumb put the thumb's middle under the pointer, and the bindings of
/// `zui.slider.keymap` step the value, by `options.step` or a hundredth of
/// the way, by ten steps, and to either end.
///
/// A sheet styles the slider and its parts by the classes `slider`,
/// `slider-track`, `slider-fill` and `slider-thumb`, as `slider.zig`
/// says, and a window with no sheet draws zui's own plain look. The slider
/// reads in the direction of the elements around it, stands upright with
/// `options.orientation`, and tells a tool that reads the window its role
/// and, in its name, its value.
///
/// zui keeps nothing for a slider that never moves by itself. With
/// `options.motion` the fill runs to another value over a time with no
/// body run, and the slider keeps that animation by its key, so it then
/// needs a stable `id`.
pub fn slider(ui: *Ui, id: Tape.Id, options: sliders.Options) sliders.Result {
    return sliders.declare(ui, id, options);
}

/// Puts `picture` on `selection`, where other windows and other apps paste
/// it from, in place of what the selection held. Call it where an input
/// query answered, as `copy` is. A body that runs to render copies nothing.
pub fn copyPicture(ui: *Ui, selection: input.Selection, picture: desktop.Picture) void {
    if (ui.mode != .event or ui.err != null) return;
    assert(picture.format.isPicture());
    ui.core.text_input.copyContent(ui.core.gpa, selection, picture.format, picture.bytes) catch |err| {
        ui.err = err;
    };
}

/// Asks the platform for what is on `selection`, for the focused element,
/// as `requestPaste` does for text: of the kinds in `accepted` that the
/// selection has, the paste brings the one `order` takes, which for
/// `.best` is the first in `desktop.paste_order`, as Ctrl+V pastes, and for
/// `.text_first` is text where the selection has text, as Ctrl+Shift+V
/// pastes. Text arrives as `pastedText`, a picture as `pastedPicture`, and
/// files as `pastedFiles`.
pub fn requestPasteOf(ui: *Ui, selection: input.Selection, accepted: desktop.Contents, order: desktop.PasteOrder) void {
    if (ui.mode != .event or ui.err != null) return;
    TextInput.requestPasteOf(ui.core, selection, accepted, order);
}

/// The picture that a paste brought `node`, which asked for one with
/// `requestPasteOf` and still has the focus: the bytes of an image file.
/// Null otherwise. The bytes are good while the body runs, so a body that
/// shows the picture keeps a copy, which `image` takes as its `bytes`.
pub fn pastedPicture(ui: *const Ui, node: Node) ?desktop.Picture {
    if (ui.mode != .event or ui.err != null) return null;
    const data = TextInput.pastedData(ui.core, ui.keyOf(node)) orelse return null;
    return if (data.content.isPicture()) .{ .format = data.content, .bytes = data.bytes } else null;
}

/// The files that a paste brought `node`, which asked for them with
/// `requestPasteOf` and still has the focus, as their paths. Null
/// otherwise. The paths are good while the body runs.
pub fn pastedFiles(ui: *const Ui, node: Node) ?desktop.Paths {
    if (ui.mode != .event or ui.err != null) return null;
    const data = TextInput.pastedData(ui.core, ui.keyOf(node)) orelse return null;
    return if (data.content == .files) .{ .bytes = data.bytes } else null;
}

/// Closes `node`, which must be the innermost open element.
pub fn close(ui: *Ui, node: Node) void {
    if (ui.err != null) return;
    const core = ui.core;
    assert(core.open.items.len > ui.base);
    const innermost = core.open.pop().?;
    assert(innermost.node == @backingInt(node));
    // The asserts tell the compiler that the capacity is not zero, which
    // `items` would otherwise test.
    const nodes = ui.nodes;
    assert(innermost.node < nodes.len);
    assert(nodes.len <= nodes.capacity);
    nodes.items(.end)[innermost.node] = @intCast(nodes.len);
}

/// Sets what the texts and icons inside the innermost open element take,
/// from here to its `close`, where they set none of their own: the font,
/// the weight, the size, the line height and the color. It goes over what
/// the elements around it hand down, and a second call for the same
/// element goes over the first. A view mounted inside the element inherits
/// it, and a change of it restyles the view with no body, unless the
/// view's body read it with `inherited`.
///
/// The element must belong to the body that is running. Elements that set
/// a text style nest to any depth.
pub fn styleText(ui: *Ui, over: style.Inherited) void {
    if (ui.err != null) return;
    ui.declareText(over) catch |err| ui.failText(err);
}

fn declareText(ui: *Ui, over: style.Inherited) Allocator.Error!void {
    const core = ui.core;
    const opened = core.open.items;
    assert(opened.len > ui.base);
    const owner: u32 = @intCast(opened.len - 1);
    const outer = ui.currentGroup();
    if (ui.scope_depth == 0 or core.scopes.items[ui.scope_depth - 1].owner != owner) {
        // The scopes past the depth ended.
        core.scopes.shrinkRetainingCapacity(ui.scope_depth);
        try core.scopes.append(core.gpa, .{
            .owner = owner,
            .node = opened[owner].node,
            .key = opened[owner].key,
            .depth = ui.depth,
            .outer = outer,
            .outer_style = ui.text_style,
            .outer_source = ui.color_source,
        });
        ui.scope_depth += 1;
    }
    const scope = &core.scopes.items[ui.scope_depth - 1];
    scope.declared = putOver(scope.declared, over);
    if (scope.disabled_color) |color| scope.declared.color = color;
    ui.group = try core.groups.step(core.gpa, scope.outer, scope.declared);
    ui.text_style = core.groups.get(ui.group);
    if (scope.declared.color != null) ui.color_source = scope.node;
    // A restyle with no body reads it from the tape. An event pass keeps
    // nothing of what its bodies declare.
    if (ui.mode == .render) try ui.tape.declareInherited(core.gpa, scope.node, scope.declared);
}

/// `declared` with each field `over` sets put over it. A font that `over`
/// sets takes the place of the weight `declared` set, as a weight goes
/// over the font that is in effect when it is set.
fn putOver(declared: style.Inherited, over: style.Inherited) style.Inherited {
    return .{
        .font = over.font orelse declared.font,
        .weight = over.weight orelse if (over.font != null) null else declared.weight,
        .size = over.size orelse declared.size,
        .line_height = over.line_height orelse declared.line_height,
        .color = over.color orelse declared.color,
        .spacing = over.spacing orelse declared.spacing,
    };
}

/// Sets which way the texts inside the innermost open element read, from
/// here to its `close`, as CSS's `direction` does (css-writing-modes-4
/// §2.1): the base direction of a paragraph or a text inside it, and the
/// direction of an inline box's embedding. An element that sets none takes
/// the direction of the element around it, and the root of a view reads
/// left to right.
pub fn styleDirection(ui: *Ui, direction: text_element.Direction) void {
    if (ui.err != null or ui.mode == .event) return;
    const opened = ui.core.open.items;
    assert(opened.len > ui.base);
    ui.tape.declareDirection(ui.core.gpa, opened[opened.len - 1].node, direction) catch |err| ui.failText(err);
    ui.directions +%= 1;
}

/// Draws the lines of `decoration` across the texts inside the innermost
/// open element, from here to its `close`, as CSS's `text-decoration` does
/// (css-text-decor-3 §2): across its texts and those of the inline and
/// block boxes in its flow, past any element that declares lines of its
/// own, and not into a view mounted inside it, an atomic inline, a float or
/// a box out of flow. A second call for the same element goes over the
/// first: `ui.decorateText(.underline)`.
///
/// A decoration whose color is null draws in the color the element gives
/// its text where this is called, as CSS's `currentcolor` does, so a body
/// that sets the color with `styleText` sets it first. Declare it before
/// the element's children.
pub fn decorateText(ui: *Ui, decoration: style.TextDecoration) void {
    if (ui.err != null or ui.mode != .render) return;
    ui.declareDecoration(decoration) catch |err| ui.failText(err);
}

/// Keeps `decoration` in the decor of the innermost open element, which it
/// makes when the element has none. Out of line, as `appendDecor` is.
noinline fn declareDecoration(ui: *Ui, decoration: style.TextDecoration) Allocator.Error!void {
    const core = ui.core;
    const opened = core.open.items;
    assert(opened.len > ui.base);
    const node = opened[opened.len - 1].node;
    _ = ui.currentGroup();
    const decors = &ui.tape.decors;
    const declared = try text_decoration.Declared.of(core.gpa, &ui.tape.decorations);
    declared.forgetStale(decors.items);
    const index = ui.tape.decorOf(node) orelse made: {
        var at = decors.items.len;
        while (at > 0 and decors.items[at - 1].node > node) at -= 1;
        try decors.insert(core.gpa, at, .init(node, .{}));
        // A path and a decoration name their decor by its index, which
        // moved.
        if (ui.tape.paths) |drawn| {
            if (drawn.last_decor != Tape.Decor.none and drawn.last_decor >= at) drawn.last_decor += 1;
        }
        declared.moved(@intCast(at));
        break :made at;
    };
    try declared.put(core.gpa, decors.items, @intCast(index), .{ .declared = decoration, .color = ui.text_style.color });
}

/// The group in effect where the body is declaring. The group of each
/// element that closed since the last call ends here, innermost first, as
/// its `close` would have ended it. Every scope under one whose element is
/// open is open too, since each was pushed by an element inside the last.
///
/// The group passes from a body to the views it mounts, but the color
/// source is an index into one body's tape, which `run` keeps for each
/// body. So a scope that a body which has since ended pushed gives back its
/// group and not its color source.
fn currentGroup(ui: *Ui) inherit.Group {
    const core = ui.core;
    const opened = core.open.items;
    while (ui.scope_depth != 0) {
        const scope = &core.scopes.items[ui.scope_depth - 1];
        if (scope.owner < opened.len and opened[scope.owner].node == scope.node and opened[scope.owner].key == scope.key) break;
        ui.group = scope.outer;
        ui.text_style = scope.outer_style;
        if (scope.depth == ui.depth) ui.color_source = scope.outer_source;
        ui.scope_depth -= 1;
    }
    // The list keeps its length, which `declareText` cuts before it pushes.
    // Cut here, in the branch that every declaration of a text inlines, it
    // cost each text of the benchmark's text scene, which runs no branch of
    // it, five instructions.
    return ui.group;
}

/// The values of the group in effect where the body is declaring, as
/// `currentGroup` finds it.
fn textStyle(ui: *Ui) style.Inherited.Resolved {
    _ = ui.currentGroup();
    return ui.text_style;
}

/// What a text declared here takes from the elements around it where it
/// sets none of its own: the font, the size, the line height and the
/// color, with what a sheet gives the elements around the view's slot. A
/// body that reads it runs again whenever its view's slot hands it another
/// group, as when its props change, where a view whose body did not read
/// it is restyled with no body.
///
/// Inside the running body's own elements, it holds what the last restyle
/// gave the innermost open element, a sheet's values among them. A sheet
/// applies once the bodies have run, so when the restyle of this frame
/// gives that element other values, the body runs again in the same frame
/// and reads them.
pub fn inherited(ui: *Ui) style.Inherited.Resolved {
    if (ui.err != null) return .{};
    const core = ui.core;
    if (ui.mode == .render) core.handed.items[ui.current].read_at = core.views.items(.renders)[ui.current];
    const group = ui.inheritedGroup() catch |err| {
        ui.failText(err);
        return .{};
    };
    return core.groups.get(group);
}

fn inheritedGroup(ui: *Ui) Allocator.Error!inherit.Group {
    const core = ui.core;
    const declared: inherit.Group = if (ui.scope_depth != 0) ui.currentGroup() else .defaults;
    const styles = core.styles orelse return declared;
    const opened = core.open.items;
    if (opened.len > ui.base) {
        const node = opened[opened.len - 1].node;
        if (styles.groupAt(ui.current, node)) |group| {
            if (ui.mode == .render) try styles.noteRead(core, ui.current, node, group);
            return group;
        }
        // No restyle reached the element yet: the restyle of this frame
        // compares what the body reads below with what it computes.
        const below = try ui.declaredGroup();
        if (ui.mode == .render) try styles.noteRead(core, ui.current, node, below);
        return below;
    }
    return ui.declaredGroup();
}

/// The group the slot of the running body's view hands it, with what the
/// body's own elements declared with `styleText` over it.
fn declaredGroup(ui: *Ui) Allocator.Error!inherit.Group {
    const core = ui.core;
    // The slot's group holds a sheet's values, and this body's elements go
    // over it.
    var group = core.handed.items[ui.current].group;
    for (core.scopes.items[0..ui.scope_depth]) |scope| {
        if (scope.depth == ui.depth) group = try core.groups.step(core.gpa, group, scope.declared);
    }
    return group;
}

/// Mounts a child view of type `V` in a slot that `box` sizes and paints,
/// and returns the slot, which belongs to this view. `box.id` tells the view
/// from its siblings, so views mounted in a loop need one each.
///
/// zui creates the view the first time its parent mounts it and keeps it
/// until a render of the parent leaves it out. The child's body runs now if
/// the view is new, if `props` hash differently than the last time it ran,
/// or if an invalidation named it or one of its descendants. Otherwise its
/// tape, its layout and what it painted all stand.
///
/// In an event pass the child's body runs when the event is for the child
/// or a view under it, and nothing is created or destroyed.
pub fn mount(ui: *Ui, comptime V: type, props: V.Props, box: style.Box) Node {
    // The slot's payload is its view, which the mount finds only from the
    // key that `append` makes.
    const slot = ui.append(.slot, box, 0) catch |err| return ui.fail(err);
    const core = ui.core;
    if (ui.mode == .event) {
        ui.pass(V, props, slot.key) catch |err| return ui.fail(err);
        return @fromBackingInt(slot.index);
    }
    const mounted = core.mountView(V, slot.key, ui.current, slot.index);
    // The rows may have moved even where the mount then failed, and the
    // body's end writes through this pointer. One slice serves it and the
    // test of the props below, as `core.tapeOf` would find the columns
    // again.
    const views = core.views.slice();
    ui.tape = &views.items(.tape)[ui.current];
    const child = mounted catch |err| return ui.fail(err);
    // The asserts tell the compiler what they do in `close`.
    const nodes = ui.nodes;
    assert(slot.index < nodes.len);
    assert(nodes.len <= nodes.capacity);
    nodes.items(.payload)[slot.index] = child;

    const hash = ui.hashMount(props);
    if (views.items(.dirty)[child].render or views.items(.props_hash)[child] != hash) {
        views.items(.props_hash)[child] = hash;
        // With no scope, the hash is that of the props alone.
        const props_hash = if (ui.scope_depth == 0) hash else view.hashProps(props);
        const runs = ui.handDown(child, props_hash, views.items(.dirty)[child].render) catch |err| return ui.fail(err);
        if (runs) {
            const state = view.Instance(V).stateOf(views.items(.header)[child]);
            ui.run(V, state, child, props) catch |err| return ui.failMount(err);
        }
    }
    return @fromBackingInt(slot.index);
}

/// Hands view `child` the group that the elements around its slot declared
/// in Zig, and says whether its body runs: when it is marked, when its
/// props hash to another `props_hash` than the last time it ran, or when
/// its group changed and its body read it. Otherwise a changed group
/// restyles the view after the bodies, with no body: from the queue in a
/// window with no sheet, and from the sheet's restyle of the running view
/// in one with a sheet, whose groups this one leaves out. Inline: as a
/// call, it cost each row that the benchmark's table mounts more than its
/// own work, by `zig build bench-check`.
inline fn handDown(ui: *Ui, child: u32, props_hash: u64, is_marked: bool) Allocator.Error!bool {
    const core = ui.core;
    const record = &core.handed.items[child];
    // `hashMount` ended the groups of the elements that closed.
    const group: inherit.Group = if (ui.scope_depth != 0) ui.group else .defaults;
    const is_changed = record.declared != group;
    const runs = is_marked or record.props_hash != props_hash or (is_changed and record.isReading(core, child));
    record.props_hash = props_hash;
    if (is_changed) {
        record.declared = group;
        if (core.styles == null) {
            record.group = group;
            if (!runs) try inherit.queue(core, child);
        }
    }
    return runs;
}

/// Texts at each depth of nested elements that set a text style, for the
/// tests of `styleText`. The view it mounts sets nothing and inherits from
/// its slot.
const Inheriting = struct {
    pub const Props = struct { color: *const geometry.Color };

    pub fn render(_: *Inheriting, ui: *Ui, props: Props) !void {
        const outer = ui.open(.{ .gap = 4 });
        defer ui.close(outer);
        ui.styleText(.{ .color = props.color.*, .size = 20 });
        ui.write("a", .{});
        {
            const inner = ui.open(.{});
            defer ui.close(inner);
            ui.styleText(.{ .size = 10 });
            ui.write("b", .{});
            ui.write("c", .{ .color = .rgb(0xff0000), .size = 16 });
        }
        ui.write("d", .{});
        _ = ui.mount(Plain, .{}, .{});
    }
};

/// A view that sets no text style of its own.
const Plain = struct {
    pub const Props = struct {};

    pub fn render(_: *Plain, ui: *Ui, _: Props) !void {
        const box = ui.open(.{});
        defer ui.close(box);
        ui.write("e", .{});
    }
};

/// The color and the font size of each glyph that `window` painted, in
/// order. The testing text stack makes a glyph half as wide as its size.
fn paintedText(window: anytype, out: [][2]u32) ![]const [2]u32 {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var len: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        const color = record.color;
        out[len] = .{ (@as(u32, color.r) << 16) | (@as(u32, color.g) << 8) | color.b, @intFromFloat(record.rect.w * 2) };
        len += 1;
    }
    return out[0..len];
}

test "a text takes the style of the innermost element that set one, and its own fields over it" {
    var ink: geometry.Color = .rgb(0x102030);
    var window: TestWindow = try .init(testing.allocator, testing.io, Inheriting, .{ .color = &ink }, .{});
    defer window.deinit();
    try window.frame();

    var buffer: [8][2]u32 = undefined;
    try testing.expectEqualSlices([2]u32, &.{
        .{ 0x102030, 20 }, // a: the outer element's color and size
        .{ 0x102030, 10 }, // b: the inner element's size over the outer color
        .{ 0xff0000, 16 }, // c: its own color and size
        .{ 0x102030, 20 }, // d: the outer style again, past the inner close
        .{ 0x102030, 20 }, // e: the mounted view's, from its slot
    }, try paintedText(&window, &buffer));
}

test "a mounted view whose slot hands down another style is restyled and runs no body" {
    var ink: geometry.Color = .rgb(0x102030);
    var window: TestWindow = try .init(testing.allocator, testing.io, Inheriting, .{ .color = &ink }, .{});
    defer window.deinit();
    try window.frame();

    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);

    ink = .rgb(0x405060);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    var buffer: [8][2]u32 = undefined;
    const painted = try paintedText(&window, &buffer);
    try testing.expectEqual([2]u32{ 0x405060, 20 }, painted[4]);
}

test "a text with no element around it that sets a style keeps the defaults" {
    const Bare = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const box = ui.open(.{});
            defer ui.close(box);
            ui.write("a", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Bare, .{}, .{});
    defer window.deinit();
    try window.frame();
    var buffer: [2][2]u32 = undefined;
    try testing.expectEqualSlices([2]u32, &.{.{ 0x000000, 14 }}, try paintedText(&window, &buffer));
}

/// Declares each look of `all` as a constant and again as a value known only
/// at run time, with `write` and with `print`, at the root of the body and
/// inside an element that sets a text style.
const Looks = struct {
    const all = [_]style.Text{
        .{},
        .{ .size = 18, .line_height = 24 },
        .{ .font = .{ .family = .mono }, .weight = .bold, .color = .rgb(0x102030), .wrap = .words, .overflow = .ellipsis, .max_lines = 2, .width = .fill },
    };
    /// The texts that `declare` writes for each look.
    const per_look = 4;

    pub const Props = struct { all: []const style.Text };

    pub fn render(_: *Looks, ui: *Ui, props: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        declare(ui, props.all);
        const styled = ui.open(.{});
        defer ui.close(styled);
        ui.styleText(.{ .font = .{ .family = .serif }, .size = 20, .color = .rgb(0xff0000) });
        declare(ui, props.all);
    }

    fn declare(ui: *Ui, runtime: []const style.Text) void {
        inline for (all, 0..) |look, index| {
            ui.write("ab", look);
            ui.write("ab", runtime[index]);
            ui.print("{d}", .{index}, look);
            ui.print("{d}", .{index}, runtime[index]);
        }
    }
};

test "a look known at compile time declares the text that the same look known at run time does" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Looks, .{ .all = &Looks.all }, .{});
    defer window.deinit();
    try window.frame();

    const tape = window.core.tapeOf(Core.root);
    const texts = tape.texts.items;
    try testing.expectEqual(2 * Looks.per_look * Looks.all.len, texts.len);
    var text_nodes: [2 * Looks.per_look * Looks.all.len]u32 = undefined;
    var found: usize = 0;
    for (tape.nodes.items(.kind), 0..) |kind, node| {
        if (kind != .text) continue;
        text_nodes[found] = @intCast(node);
        found += 1;
    }
    const rects = tape.nodes.items(.rect);
    var known: usize = 0;
    while (known < texts.len) : (known += 2) {
        const constant = texts[known];
        const runtime = texts[known + 1];
        try testing.expectEqualStrings(tape.textBytes(constant), tape.textBytes(runtime));
        try testing.expectEqual(constant.font, runtime.font);
        try testing.expectEqual(constant.size, runtime.size);
        try testing.expectEqual(constant.line_height, runtime.line_height);
        try testing.expectEqual(constant.color, runtime.color);
        try testing.expectEqual(constant.color_source, runtime.color_source);
        try testing.expectEqual(constant.own, runtime.own);
        try testing.expectEqual(constant.wrap, runtime.wrap);
        try testing.expectEqual(constant.overflow, runtime.overflow);
        try testing.expectEqual(constant.max_lines, runtime.max_lines);
        const constant_rect = rects[text_nodes[known]];
        const runtime_rect = rects[text_nodes[known + 1]];
        try testing.expectEqual([2]f32{ constant_rect.w, constant_rect.h }, [2]f32{ runtime_rect.w, runtime_rect.h });
    }

    // Both resolved what they should, and not the same wrong thing.
    const Font = @FieldType(Tape.Text, "font");
    const styled = Looks.per_look * Looks.all.len;
    try testing.expectEqual(14, texts[0].size);
    try testing.expectEqual(0, texts[0].color_source);
    try testing.expectEqual(Font{ .family = .serif }, texts[styled].font);
    try testing.expectEqual(20, texts[styled].size);
    try testing.expectEqual(geometry.Color.rgb(0xff0000), texts[styled].color);
    try testing.expectEqual(Tape.Own{}, texts[styled].own);
    try testing.expectEqual(18, texts[styled + Looks.per_look].size);
    try testing.expectEqual(24, texts[styled + Looks.per_look].line_height);
    try testing.expectEqual(Tape.Own{ .size = true, .line_height = true }, texts[styled + Looks.per_look].own);
    const own = texts[styled + 2 * Looks.per_look];
    try testing.expectEqual(Font{ .family = .mono, .weight = .bold }, own.font);
    try testing.expectEqual(geometry.Color.rgb(0x102030), own.color);
    try testing.expectEqual(Tape.own_color, own.color_source);
    try testing.expectEqual(style.Wrap.words, own.wrap);
    try testing.expectEqual(2, own.max_lines);

    var buffer: [2 * Looks.all.len * 6][2]u32 = undefined;
    const painted = try paintedText(&window, &buffer);
    try testing.expectEqual(buffer.len, painted.len);
    var look: usize = 0;
    while (look < painted.len) : (look += 6) {
        try testing.expectEqualSlices([2]u32, painted[look..][0..2], painted[look + 2 ..][0..2]);
        try testing.expectEqual(painted[look + 4], painted[look + 5]);
    }
}

test "a second text style on the same element goes over the first, and both end at its close" {
    const Twice = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{});
            defer ui.close(outer);
            ui.styleText(.{ .size = 20 });
            {
                const inner = ui.open(.{});
                defer ui.close(inner);
                ui.styleText(.{ .color = .rgb(0x102030) });
                ui.styleText(.{ .size = 10 });
                ui.write("a", .{});
            }
            ui.write("b", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Twice, .{}, .{});
    defer window.deinit();
    try window.frame();
    var buffer: [4][2]u32 = undefined;
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x102030, 10 }, .{ 0x000000, 20 } }, try paintedText(&window, &buffer));
}

/// Siblings that set a text style, more than a fixed stack of 32 held, one
/// more with their id that sets none, and a mounted view that sets its own,
/// all inside an element that sets one. The siblings share an id, so each
/// takes the place and the key of the one before.
const Closing = struct {
    pub const Props = struct {};

    const twins = 40;

    pub fn render(_: *Closing, ui: *Ui, _: Props) !void {
        const outer = ui.open(.{});
        defer ui.close(outer);
        ui.styleText(.{ .size = 20 });
        for (0..twins) |_| {
            const twin = ui.open(.{ .id = .named("twin") });
            defer ui.close(twin);
            ui.styleText(.{ .size = 10, .color = .rgb(0xff0000) });
            ui.write("a", .{});
        }
        {
            const twin = ui.open(.{ .id = .named("twin") });
            defer ui.close(twin);
            ui.write("b", .{});
        }
        ui.write("c", .{});
        _ = ui.mount(Styling, .{}, .{});
        ui.write("d", .{});
    }

    const Styling = struct {
        pub const Props = struct {};

        pub fn render(_: *Styling, ui: *Ui, _: Styling.Props) !void {
            const box = ui.open(.{});
            defer ui.close(box);
            ui.styleText(.{ .size = 16, .color = .rgb(0x00ff00) });
            ui.write("e", .{});
        }
    };
};

test "a text style ends at its element's close, whatever opens in its place, and a view's ends with its body" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Closing, .{}, .{});
    defer window.deinit();
    try window.frame();

    var buffer: [Closing.twins + 4][2]u32 = undefined;
    const painted = try paintedText(&window, &buffer);
    try testing.expectEqual(Closing.twins + 4, painted.len);
    for (painted[0..Closing.twins]) |glyph| try testing.expectEqual([2]u32{ 0xff0000, 10 }, glyph);
    try testing.expectEqualSlices([2]u32, &.{
        .{ 0x000000, 20 }, // b: the box that took the last sibling's place sets nothing
        .{ 0x000000, 20 }, // c
        .{ 0x00ff00, 16 }, // e: the mounted view's own
        .{ 0x000000, 20 }, // d: the outer style again, past the view
    }, painted[Closing.twins..]);

    // The style the slot hands down is the same in every frame.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
}

test "a text after a mounted view that set its own color takes the color of the element around both" {
    const Around = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{});
            defer ui.close(page);
            const outer = ui.open(.{});
            defer ui.close(outer);
            ui.styleText(.{ .color = .rgb(0x0000ff) });
            _ = ui.mount(Closing.Styling, .{}, .{});
            ui.write("d", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{}, .{});
    defer window.deinit();
    try window.frame();

    var buffer: [2][2]u32 = undefined;
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x00ff00, 16 }, .{ 0x0000ff, 14 } }, try paintedText(&window, &buffer));
    // The page is node 0 and the element that set the color node 1.
    try testing.expectEqual(1, window.core.tapeOf(Core.root).texts.items[0].color_source);
}

test "a warm frame with inherited text styles allocates nothing" {
    var ink: geometry.Color = .rgb(0x102030);
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Inheriting, .{ .color = &ink }, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();

    const allocations = failing.allocations;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(allocations, failing.allocations);
}

/// An icon twice as wide as it is tall. The testing text stack draws any
/// icon as solid coverage, whatever its document says.
const wide_icon: Icon = .{ .tvg = "", .width = 48, .height = 24, .id = 0x1ce };

/// Three icons in a row: one that sets its size, one that takes the size
/// and the color that the row hands down, and one that sets both.
const Icons = struct {
    pub const Props = struct {};

    const colors = [_]geometry.Color{ .rgb(0x000000), .rgb(0x102030), .rgb(0xff0000) };

    pub fn render(_: *Icons, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .gap = 2 });
        defer ui.close(row);
        ui.icon(wide_icon, .{ .size = 10 });
        ui.styleText(.{ .size = 20, .color = colors[1] });
        ui.icon(@import("icon.zig").set.check, .{});
        ui.icon(@import("icon.zig").set.plus, .{ .size = 12, .color = colors[2] });
    }
};

test "an icon is a leaf of its size in its own proportions, and takes the font size and the text color around it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Icons, .{}, .{});
    defer window.deinit();
    try window.frame();

    const tape = window.core.tapeOf(Core.root);
    const nodes = tape.nodes.slice();
    try testing.expectEqualSlices(Tape.Kind, &.{ .box, .icon, .icon, .icon }, nodes.items(.kind));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, nodes.items(.payload)[1..]);
    try testing.expectEqualSlices(Rect, &.{
        .{ .w = 20, .h = 10 },
        .{ .x = 22, .w = 20, .h = 20 },
        .{ .x = 44, .w = 12, .h = 12 },
    }, nodes.items(.rect)[1..]);
    try testing.expectEqual(wide_icon, tape.icons.items[0].drawn);
    for (tape.icons.items, Icons.colors) |drawn, color| try testing.expectEqual(color, drawn.color);
}

test "an icon draws one glyph record over its box, with twice the texels at a scale of 2, and rasterizes once" {
    for ([_]f32{ 1, 2 }) |scale| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Icons, .{}, .{ .scale = scale });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        const rects = window.core.tapeOf(Core.root).nodes.items(.rect)[1..];
        try testing.expectEqual(3, records.len);
        for (records, rects, Icons.colors) |record, rect, color| {
            try testing.expectEqual(.glyph, record.kind);
            try testing.expectEqual(rect, record.rect);
            try testing.expectEqual(color, record.color);
            // The texels are the box in device pixels.
            try testing.expectEqual(rect.w * scale, @as(f32, @floatFromInt(record.a[2])));
            try testing.expectEqual(rect.h * scale, @as(f32, @floatFromInt(record.a[3])));
        }
        try testing.expectEqual(3, window.text.stack.rasterize_icon_calls);

        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.segments_painted);
        try testing.expectEqual(3, window.text.stack.rasterize_icon_calls);
    }
}

test "a warm frame with icons allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Icons, .{}, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();

    const before = failing;
    for (0..16) |_| {
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    // Each render declares the icons anew, and keeps none of the last.
    try testing.expectEqual(3, window.core.tapeOf(Core.root).icons.items.len);
}

/// The hash that decides whether `mount` looks at a view again: that of
/// its props, and of the group its slot hands down when an element around
/// the slot declared one in Zig, so that a change of either reaches
/// `handDown`.
fn hashMount(ui: *Ui, props: anytype) u64 {
    const hash = view.hashProps(props);
    if (ui.scope_depth == 0) return hash;
    const group = ui.currentGroup();
    if (group == .defaults) return hash;
    return view.hashProps(.{ hash, @backingInt(group) });
}

/// Declares a text element that shows `bytes`, which must be UTF-8. The
/// tape keeps a copy until the view's body runs again, so `bytes` need not
/// outlive the call. A hard line break in the text starts a row. Each text
/// property that `look` leaves null takes the one that the innermost
/// element around it that set it gave, with `styleText` or by a sheet.
///
/// Named for `std.Io.Writer.writeAll`, as `print` is for the writer's.
///
/// Each call spends a branch of the compile-time quota of the function it
/// stands in, as an inline call does, so a function that calls `write` and
/// `print` more than a thousand times raises its quota with
/// `@setEvalBranchQuota`.
pub inline fn write(ui: *Ui, bytes: []const u8, look: style.Text) void {
    // Inline only to learn whether the caller knows `look` and hand that to
    // the body, as `std.mem.Allocator.allocAdvancedWithRetAddr` hands its
    // body the size of a type. A tuple holds a value known at compile time
    // in a field of its type. Written here and not in a function, since a
    // call, even at compile time, spends a second branch of the quota.
    if (@typeInfo(@TypeOf(.{look})).@"struct".field_attrs[0].@"comptime") return ui.writeKnown(bytes, look);
    ui.writeAny(bytes, look);
}

/// `write` for a `look` the compiler knows, with a copy for each look in
/// which the look resolves to constants. Out of line, so that a look costs
/// the same however many places write it: the benchmark's grid of labels
/// took 5.7 instructions a label fewer than with this copy inlined into its
/// one caller.
noinline fn writeKnown(ui: *Ui, bytes: []const u8, comptime look: style.Text) void {
    if (ui.err != null) return;
    const start = ui.tape.bytes.items.len;
    ui.tape.bytes.appendSlice(ui.core.gpa, bytes) catch |err| return ui.failText(err);
    ui.appendKnown(start, look) catch |err| return ui.failText(err);
}

/// `write` for a `look` known only at run time.
fn writeAny(ui: *Ui, bytes: []const u8, look: style.Text) void {
    if (ui.err != null) return;
    const start = ui.tape.bytes.items.len;
    ui.tape.bytes.appendSlice(ui.core.gpa, bytes) catch |err| return ui.failText(err);
    ui.appendText(start, look) catch |err| return ui.failText(err);
}

/// Declares a text element that shows `args` formatted by `fmt`, as
/// `std.Io.Writer.print` formats them. The text goes straight into the tape.
/// Each call spends a branch of the compile-time quota, as `write` does.
pub inline fn print(ui: *Ui, comptime fmt: []const u8, args: anytype, look: style.Text) void {
    // Inline for the reason `write` is.
    if (@typeInfo(@TypeOf(.{look})).@"struct".field_attrs[0].@"comptime") return ui.printKnown(fmt, args, look);
    ui.printAny(fmt, args, look);
}

/// `print` for a `look` the compiler knows, with a copy for each format and
/// look, which shares the copy of `appendKnown` for its look.
fn printKnown(ui: *Ui, comptime fmt: []const u8, args: anytype, comptime look: style.Text) void {
    if (ui.err != null) return;
    const start = ui.tape.bytes.items.len;
    ui.tape.bytes.print(ui.core.gpa, fmt, args) catch |err| return ui.failText(err);
    ui.appendKnown(start, look) catch |err| return ui.failText(err);
}

/// `print` for a `look` known only at run time.
fn printAny(ui: *Ui, comptime fmt: []const u8, args: anytype, look: style.Text) void {
    if (ui.err != null) return;
    const start = ui.tape.bytes.items.len;
    ui.tape.bytes.print(ui.core.gpa, fmt, args) catch |err| return ui.failText(err);
    ui.appendPrinted(start, look) catch |err| return ui.failText(err);
}

/// `appendText` for `print`, out of line: `print` has a copy for each
/// format, and each would otherwise carry a copy of `appendText`, about
/// 2 KiB in a release build.
noinline fn appendPrinted(ui: *Ui, start: usize, look: style.Text) Allocator.Error!void {
    return ui.appendText(start, look);
}

/// `appendText` for a `look` the compiler knows, with a copy for each look,
/// as `std.mem.Allocator.allocWithSizeAndAlignment` has one for each size,
/// in which the look resolves to constants. The copy spends the quota of
/// its inline calls once, and not in the function that writes the text,
/// where an inline `write` that inlined `appendText` stopped the reference
/// pages from compiling.
fn appendKnown(ui: *Ui, start: usize, comptime look: style.Text) Allocator.Error!void {
    return @call(.always_inline, appendText, .{ ui, start, look });
}

/// Opens a paragraph: an element that `box` sizes and paints, whose
/// children lay out on lines, as css-inline-3 lays out an inline formatting
/// context. A text declared inside it with `write` or `print` is a run, a
/// box opened inside it is an inline box, and an icon or a mounted view is
/// an atomic inline. Runs shape across their boundaries where the font
/// allows, lines break where Unicode allows at the width layout gives the
/// paragraph, and every line aligns its boxes on its baselines.
///
/// The paragraph's text style, which `styleText` sets once it is open,
/// is the strut of each line: the least a line is tall, whatever runs are
/// on it. `look.text_align` places each line within the paragraph's
/// width. `closeParagraph` closes it.
///
/// A paragraph wraps to the width it is given, so it needs one that its
/// content does not set: `fill`, `fixed`, `percent`, or a `fit` with a
/// `max`, as a text that wraps does.
pub fn openParagraph(ui: *Ui, box: style.Box, look: paragraph.Look) Node {
    ui.defers_before = true;
    const node = ui.open(box);
    ui.defers_before = false;
    if (ui.err != null) return node;
    ui.declareParagraph(node, look) catch |err| return ui.fail(err);
    return node;
}

fn declareParagraph(ui: *Ui, node: Node, look: paragraph.Look) Allocator.Error!void {
    // The anchor: a text of no bytes in the paragraph's own style.
    try ui.appendText(ui.tape.bytes.items.len, .{ .max_lines = Tape.paragraph_lines });
    if (ui.mode == .event) return;
    const index = @backingInt(node);
    try ui.tape.appendParagraph(ui.core.gpa, .{
        .node = index,
        .key = ui.nodes.items(.key)[index],
        .anchor = @intCast(ui.tape.texts.items.len - 1),
        .text_align = look.text_align,
        .unicode_bidi = look.unicode_bidi,
    });
    // Its marker and its `::before` box come after the anchor, which stays
    // the first child and the last text before the record.
    if (ui.deferred_marker) |box| {
        ui.deferred_marker = null;
        try ui.appendGenerated(index, .marker, box);
        ui.awaitAfters(0);
    }
    if (ui.deferred_before) |box| {
        ui.deferred_before = null;
        try ui.appendGenerated(index, .before, box);
        ui.awaitAfters(0);
    }
}

/// Closes a paragraph that `openParagraph` opened. Its strut takes the text
/// style in effect here, so that a `styleText` after `openParagraph` sets
/// it.
pub fn closeParagraph(ui: *Ui, node: Node) void {
    if (ui.err != null) return;
    const index = @backingInt(node);
    const anchor_node = index + 1;
    if (anchor_node < ui.nodes.len and ui.nodes.items(.kind)[anchor_node] == .text) {
        const anchor = &ui.tape.texts.items[ui.nodes.items(.payload)[anchor_node]];
        const resolved: style.Inherited.Resolved = if (ui.scope_depth != 0) ui.textStyle() else .{};
        anchor.font = resolved.font;
        anchor.size = resolved.size;
        anchor.line_height = resolved.line_height;
        anchor.color = resolved.color;
        anchor.spacing = resolved.spacing;
        if (ui.scope_depth != 0) anchor.color_source = ui.color_source;
    }
    ui.close(node);
}

/// Sets where the element declared last sits on its line: an icon, a
/// mounted view or an inline box inside a paragraph, as CSS's
/// `vertical-align` places it. An element that sets none sits on the
/// baseline.
pub fn alignInline(ui: *Ui, value: paragraph.VerticalAlign) void {
    if (ui.err != null or ui.mode == .event or ui.nodes.len == 0) return;
    var record = ui.lastInlineRecord();
    record.vertical_align = value;
    ui.tape.appendInlineAlign(ui.core.gpa, record) catch |err| ui.failText(err);
}

/// Sets the embedding or the isolate that the inline box declared last
/// opens in its paragraph, as CSS's `unicode-bidi` does on an inline box
/// (css-writing-modes-4 §2.2). The box reads in the direction its texts
/// take. A box that sets none is `normal`, and its text takes part in the
/// paragraph's reordering as if the box were not there.
pub fn embedInline(ui: *Ui, value: paragraph.UnicodeBidi) void {
    if (ui.err != null or ui.mode == .event or ui.nodes.len == 0) return;
    var record = ui.lastInlineRecord();
    record.unicode_bidi = value;
    ui.tape.appendInlineAlign(ui.core.gpa, record) catch |err| ui.failText(err);
}

/// What the element declared last declared of its place on its line so
/// far, so that its vertical alignment and its embedding each keep the
/// other.
fn lastInlineRecord(ui: *Ui) Tape.InlineAlign {
    const node: u32 = @intCast(ui.nodes.len - 1);
    if (ui.tape.paragraphScratch()) |paragraphs| {
        const records = paragraphs.alignments.items;
        if (records.len != 0 and records[records.len - 1].node == node) return records[records.len - 1];
    }
    return .{ .node = node };
}

/// Declares the text element whose text is the tape's bytes from `start` on.
///
/// A text with no element around it that set a style resolves against the
/// defaults, which the compiler knows, so that a `look` known at compile
/// time costs nothing to resolve. Each case has a copy of `appendTextOver`
/// of its own. Where the two met before the text was written, the resolved
/// fields of every text became values known only at run time, and with the
/// other case out of line, a call that never ran cost the benchmark's grid
/// of labels 17 instructions a text in spills.
///
/// A `look` the compiler knows reaches it through `appendKnown`, which
/// inlines it, whether or not `write` is inlined into its caller. Called
/// out of line with such a look, it resolved the look at run time, about
/// 110 instructions a label of the benchmark's grid.
fn appendText(ui: *Ui, start: usize, look: style.Text) Allocator.Error!void {
    if (ui.scope_depth != 0) {
        const outer = ui.textStyle();
        return ui.appendTextOver(start, look, outer, ui.color_source);
    }
    // With no element around it that set a style, the color comes from the
    // root.
    return ui.appendTextOver(start, look, .{}, 0);
}

/// Declares the text element whose text is the tape's bytes from `start` on,
/// with `look` over the style `outer` hands down, whose color comes from
/// the element `source`.
inline fn appendTextOver(ui: *Ui, start: usize, look: style.Text, outer: style.Inherited.Resolved, source: u32) Allocator.Error!void {
    const tape = ui.tape;
    try tape.texts.ensureUnusedCapacity(ui.core.gpa, 1);
    _ = try ui.append(.text, .{ .id = look.id, .width = look.width }, @intCast(tape.texts.items.len));
    const resolved = outer.with(look.inherited());
    _ = tape.appendTextAssumeCapacity(.{
        .start = @intCast(start),
        .len = @intCast(tape.bytes.items.len - start),
        .font = resolved.font,
        .size = resolved.size,
        .line_height = resolved.line_height,
        .color = resolved.color,
        .color_source = if (look.color != null) Tape.own_color else source,
        .own = .of(look.inherited()),
        .spacing = resolved.spacing,
        .wrap = look.wrap,
        .overflow = look.overflow,
        .max_lines = look.max_lines,
    });
}

fn failText(ui: *Ui, err: Allocator.Error) void {
    if (ui.err == null) ui.err = err;
}

/// Declares an icon element that draws `drawn`, `look.size` logical pixels
/// tall and as wide as its proportions make it, in `look.color`. A field
/// that `look` leaves null takes what the elements around it hand down, as
/// `styleText` sets it: the height the font size, and the color the text
/// color, which a look's `color` then reaches as it reaches a text. The
/// icon is a leaf of that size, and at a scale of 2 it rasterizes at twice
/// the pixels, as a glyph does.
///
/// The tape keeps `drawn`, so its document must outlive every frame that
/// draws it, as the icons of `zui.icon.set` do.
pub fn icon(ui: *Ui, drawn: Icon, look: style.Icon) void {
    if (ui.err != null) return;
    ui.appendIcon(drawn, look) catch |err| return ui.failText(err);
}

fn appendIcon(ui: *Ui, drawn: Icon, look: style.Icon) Allocator.Error!void {
    const tape = ui.tape;
    try tape.icons.ensureUnusedCapacity(ui.core.gpa, 1);
    const outer: style.Inherited.Resolved = if (ui.scope_depth != 0) ui.textStyle() else .{};
    const height = look.size orelse outer.size;
    const width = height * @as(f32, @floatFromInt(drawn.width)) / @as(f32, @floatFromInt(drawn.height));
    _ = try ui.append(.icon, .{ .id = look.id, .width = .{ .fixed = width }, .height = .{ .fixed = height } }, @intCast(tape.icons.items.len));
    tape.icons.appendAssumeCapacity(.{
        .drawn = drawn,
        .color = look.color orelse outer.color,
        .color_source = if (look.color != null) Tape.own_color else ui.color_source,
        .own = .{ .size = look.size != null, .color = look.color != null },
    });
}

/// Declares an element that draws a picture in a box that `box` sizes and
/// paints, fitted and placed as `look` says, and returns `.shown`. Its
/// content size is the picture's own size, in logical pixels, as CSS sizes
/// a replaced element: a side that `box` leaves to fit its content takes
/// the picture's proportions from the other side, when that side is fixed
/// or, for the height, when the width comes from the parent. Each `fit`
/// side's minimum and maximum hold on their own.
///
/// While the picture loads, or when it failed or the app removed it, it
/// declares nothing and returns `.loading` or `.failed`, and the body
/// declares what shows in its place. A view that was told `.loading` runs
/// again once, when the picture arrives.
///
/// A picture handed over with `.keyed` is read from its bytes only when the
/// window holds no picture under its key, and the body may free them once
/// this returns. The window lets it go once no view draws it and its keyed
/// pictures take more than its budget, so a body names it with its bytes
/// each time it has them, as `images.Source.keyed` says. A body with no
/// bytes names the key with none: the picture the window holds under it
/// shows, and with none held this returns `.missing`, declares nothing and
/// leaves the window as it was.
///
/// The picture's texels go to the atlas the first time a frame draws it,
/// and a frame after that uploads nothing. A picture larger than an atlas
/// page draws as tiles. The element always has a decor, which holds the
/// picture, and the picture draws over the element's background and
/// border, cut to its content box and to the element's rounded corners.
///
/// An animated picture plays from its first paint on, with no call, and
/// its frames run no body: the window moves it on, on its clock, while the
/// picture shows and the platform takes frames, as `image.Store` says. With
/// `look.is_still` it shows its first frame and stays on it.
pub fn image(ui: *Ui, source: images.Source, box: style.Box, look: images.Look) images.Shown {
    if (ui.err != null) return .loading;
    return ui.appendImage(source, box, look) catch |err| {
        if (ui.err == null) ui.err = err;
        return .loading;
    };
}

fn appendImage(ui: *Ui, source: images.Source, box: style.Box, look: images.Look) Allocator.Error!images.Shown {
    const core = ui.core;
    const store = &core.scene.images;
    const index = switch (source) {
        .handle => |handle| store.find(handle) orelse return .failed,
        // An event pass starts nothing, since a render follows it.
        .bytes => |bytes| if (ui.mode == .render)
            try store.decodeBytes(core.gpa, core.io, core.wake, bytes)
        else
            store.findBytes(bytes) orelse return .loading,
        .keyed => |keyed| (if (ui.mode == .render)
            try store.decodeKeyed(core.gpa, core.io, core.wake, keyed.key, keyed.bytes)
        else
            store.findKeyed(keyed.key)) orelse return if (keyed.bytes == null) .missing else .loading,
    };
    const picture = store.at(index);
    switch (picture.state) {
        .loading => {
            if (ui.mode == .render) try store.wait(core.gpa, index, core.views.items(.key)[ui.current]);
            return .loading;
        },
        .failed, .removed => return .failed,
        .ready => {},
    }
    const shown = if (look.is_still and picture.playback != null and ui.mode == .render) try store.stillOf(core.gpa, index) else index;
    const sized = imageBox(box, @floatFromInt(picture.width), @floatFromInt(picture.height));
    ui.is_replaced = true;
    const appended = ui.append(.box, sized, 0);
    ui.is_replaced = false;
    const element = try appended;
    // An event pass paints nothing and keeps no decor.
    if (ui.mode == .render) {
        if (!sized.hasDecor()) try ui.appendDecor(.init(element.index, sized));
        const decors = ui.tape.decors.items;
        decors[decors.len - 1].image = .{
            .picture = shown,
            .fit = look.fit,
            .position = look.position,
            .tint = look.tint,
            .left = .{ .width = box.width == .fit or box.width.isIntrinsic(), .height = box.height == .fit or box.height.isIntrinsic() },
        };
    }
    return .shown;
}

/// Declares an element that shows the picture of `player` in a box that
/// `box` sizes and paints, fitted and placed as `look` says. Its content
/// size is the video's own size, in logical pixels, turned as its file
/// says, and a side that `box` leaves to fit its content takes the
/// video's proportions, as `image` sizes a picture.
///
/// The element shows the picture where the player is: the first of the
/// file before it plays, which is its poster, and the one at the place
/// sought after a seek. The player starts to decode when a frame first
/// draws the element, so a video that no window shows decodes nothing.
///
/// A playing video runs no body: the window shows each picture when its
/// time comes on the window's clock, as `video.Table` says, and draws only
/// the element's box again. The body that declares the element runs once
/// more when the video ends, with `wasWoken` true, when the window has a
/// queue in `Options.wake`. It commands the player through the player
/// itself, `play`, `pause` and `seek` among them, and reads its `state`
/// and `position` there.
///
/// A player shows in one window, and outlives no frame that draws it:
/// destroy it after the view that shows it is gone, or before the window's
/// next frame.
pub fn video(ui: *Ui, player: *videos.Player, box: style.Box, look: videos.Look) void {
    if (ui.err != null) return;
    ui.appendVideo(player, box, look) catch |err| {
        if (ui.err == null) ui.err = err;
    };
}

/// Declares the picture of `player` with its controls: a button that
/// plays and pauses, a seek bar, the time, a button that mutes, a volume,
/// and a button that steps through rates, as `video.controls` describes
/// them. `box` sizes the slot they stand in, and a sheet styles each part
/// by its class, `.video-player` around `.video-picture` and
/// `.video-controls` among them, and puts the controls under the picture
/// or over it.
///
/// The picture and the controls are a view of their own, `box` is its
/// slot, and it holds no state: the player is the model. A click or a key
/// of `video.controls.keymap` runs that view's body and the bodies on the
/// way to it, and no other. A playing video moves its seek bar and turns
/// its time with no body at all, but in a window that a tool reads, whose
/// seek bar's name says the time, and for a video as long as
/// `Options.glide_under`, whose bar steps with the time: there the turn
/// of a second runs that view's body and the bodies on the way to it. The
/// body that calls this commands the player through the player itself, as
/// with `video`.
pub fn videoPlayer(ui: *Ui, player: *videos.Player, box: style.Box, options: videos.controls.Options) void {
    videos.controls.declarePlayer(ui, player, box, options);
}

/// Declares the controls of `player` with no picture, for a program that
/// declares the picture with `video` where it likes: `.video-controls`
/// and its parts, in a slot that `box` sizes, as a view of their own as
/// `videoPlayer` says. They take the keys of `video.controls.keymap`
/// while one of their parts has the focus.
pub fn videoControls(ui: *Ui, player: *videos.Player, box: style.Box, options: videos.controls.Options) void {
    videos.controls.declare(ui, player, box, options);
}

fn appendVideo(ui: *Ui, player: *videos.Player, box: style.Box, look: videos.Look) Allocator.Error!void {
    const core = ui.core;
    const width, const height = player.size();
    const sized = imageBox(box, @floatFromInt(width), @floatFromInt(height));
    ui.is_replaced = true;
    const appended = ui.append(.box, sized, 0);
    ui.is_replaced = false;
    const element = try appended;
    // An event pass paints nothing and keeps no decor.
    if (ui.mode != .render) return;
    const table = &core.scene.videos;
    const index = if (player.attachment) |attachment| attachment.index else try table.attach(core.gpa, &core.scene.images, player);
    if (core.wake) |wake| {
        // The decoding task reads the queue, so it is set once.
        if (player.wake != wake) player.wake = wake;
        player.view = @fromBackingInt(@backingInt(core.views.items(.key)[ui.current]));
    }
    if (!sized.hasDecor()) try ui.appendDecor(.init(element.index, sized));
    const decors = ui.tape.decors.items;
    decors[decors.len - 1].image = .{
        .picture = table.entries.items[index].slot,
        .fit = look.fit,
        .position = look.position,
        .tint = .rgb(0xffffff),
        .left = .{ .width = box.width == .fit or box.width.isIntrinsic(), .height = box.height == .fit or box.height.isIntrinsic() },
    };
}

/// Declares an element that draws `drawn` in a box that `box` sizes and
/// paints, filled and stroked as `look` says, over the element's background
/// and border and cut to its content box. Its content size is
/// `paths.contentSize`, which sizes a side that `box` leaves to its content
/// as a picture's size does for `image`, in proportion to the other side.
///
/// The tape keeps a copy of the path and of its dashes until the view's body
/// runs again, so neither need outlive the call. The path is rasterized at
/// its exact device size the first time a frame draws it at that size, and
/// a frame that draws it the same rasterizes nothing and uploads nothing.
pub fn path(ui: *Ui, drawn: paths.Path, box: style.Box, look: paths.Look) void {
    if (ui.err != null) return;
    ui.appendPath(drawn, box, look) catch |err| {
        if (ui.err == null) ui.err = err;
    };
}

fn appendPath(ui: *Ui, drawn: paths.Path, box: style.Box, look: paths.Look) Allocator.Error!void {
    // Only a side that fits its content reads the content's size, which
    // walks every point of the path.
    const fits = box.width == .fit or box.height == .fit;
    const content = if (fits) paths.contentSize(drawn, look) else geometry.Size{};
    const sized = if (content.w > 0 and content.h > 0) imageBox(box, content.w, content.h) else box;
    ui.is_replaced = true;
    const appended = ui.append(.box, sized, 0);
    ui.is_replaced = false;
    const element = try appended;
    // An event pass paints nothing and keeps no path.
    if (ui.mode != .render) return;
    const core = ui.core;
    const declared = try paths.Declared.of(core.gpa, &ui.tape.paths);
    declared.forgetStale(ui.tape.decors.items);
    const index = try declared.append(core.gpa, drawn, look);
    if (!sized.hasDecor()) try ui.appendDecor(.init(element.index, sized));
    const decors = ui.tape.decors.items;
    decors[decors.len - 1].path = index;
    declared.drawnBy(@intCast(decors.len - 1));
    core.scene.paths.is_used = true;
}

/// `box` with the sides it leaves to its content sized by a picture of
/// `w` by `h` texels, as `image` says.
pub fn imageBox(box: style.Box, w: f32, h: f32) style.Box {
    var sized = box;
    const insets = box.insets();
    const is_content_box = box.box_sizing == .content_box;
    // What a fixed length holds past the content, by the box sizing.
    const extra_w = if (is_content_box) 0 else insets.left + insets.right;
    const extra_h = if (is_content_box) 0 else insets.top + insets.bottom;
    switch (box.width) {
        .fit => |limits| sized.width = .{ .fixed = std.math.clamp(switch (box.height) {
            .fixed => |length| @max(length - extra_h, 0) * w / h,
            .fit, .grow, .percent, .min_content, .max_content, .fit_content => w,
        } + extra_w, limits.min, limits.max) },
        // A picture's min-content and max-content widths are its natural
        // width (css-sizing-3 §5.1).
        .min_content, .max_content, .fit_content => sized.width = .{ .fixed = w + extra_w },
        .fixed => |length| if (box.height == .fit) {
            const limits = box.height.fit;
            sized.height = .{ .fixed = std.math.clamp(@max(length - extra_w, 0) * h / w + extra_h, limits.min, limits.max) };
        },
        .grow, .percent => if (box.height == .fit and box.aspect_ratio == 0) {
            // Layout gives a `fit` height from the width by the ratio, of
            // the content box under `content_box`.
            sized.aspect_ratio = w / h;
            sized.box_sizing = .content_box;
        },
    }
    if ((box.width == .fit or box.width.isIntrinsic()) and box.height == .fit) {
        const limits = box.height.fit;
        sized.height = .{ .fixed = std.math.clamp(h + extra_h, limits.min, limits.max) };
    }
    return sized;
}

/// Says what `node` is to a tool that reads the window, such as a screen
/// reader: its role, its name when the texts inside it do not give it one,
/// and the states only the body knows, such as whether it is checked.
/// Whether it can be clicked or focused, where it is and what is inside it,
/// zui knows from the element itself. A text needs no description: it is a
/// label, or it names the element around it when that element's role takes
/// its name from its content, as a button's does.
///
/// `node` is any element the running body declared, a slot that `mount`
/// returned among them, and a second description replaces the first. It
/// does nothing while no tool listens and nothing in an event pass, so a
/// component describes its element each time it declares it and pays one
/// branch for it when nobody listens.
pub fn describe(ui: *Ui, node: Node, description: accessibility.Description) void {
    if (!ui.core.is_accessible or ui.mode != .render or ui.err != null) return;
    ui.tape.describe(ui.core.gpa, @backingInt(node), description) catch |err| {
        ui.err = err;
    };
}

/// Gives `node` the custom property `name` with the value `value`, CSS
/// text that a sheet read at run time reads with `var()`, as an inline
/// `style` attribute gives an element one on the web
/// (css-variables-1 §defining-variables). The element's custom property
/// wins over the sheet's declarations of it, but for an `!important` one,
/// as an inline style does (css-cascade-5 §style-attr). A value with a
/// `var()` in it reads the element's other custom properties and those it
/// inherits, as one in a sheet does.
///
/// `node` is any element the running body declared, a slot that `mount`
/// returned among them, and a second value of a name replaces the first. A
/// name that does not start with two dashes names no custom property, and
/// the element keeps nothing for it. A render that gives every element the
/// values it gave the last time restyles nothing, and one that changes a
/// value restyles that element and what inherits from it. It does nothing
/// in an event pass, so a body sets its values each time it declares the
/// element.
pub fn setCustom(ui: *Ui, node: Node, name: []const u8, value: []const u8) void {
    if (ui.mode != .render or ui.err != null or !Tape.CustomValues.isCustomName(name)) return;
    ui.tape.putCustom(ui.core.gpa, @backingInt(node), name, value) catch |err| {
        ui.err = err;
    };
}

/// `setCustom` with the value `args` formatted by `fmt`, as
/// `std.Io.Writer.print` formats them, which goes straight into the tape:
/// `ui.printCustom(node, "--x", "{d}px", .{x})`.
pub fn printCustom(ui: *Ui, node: Node, name: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (ui.mode != .render or ui.err != null or !Tape.CustomValues.isCustomName(name)) return;
    ui.tape.printCustom(ui.core.gpa, @backingInt(node), name, fmt, args) catch |err| {
        ui.err = err;
    };
}

/// Runs the body of view `index`, whose state is `state`, into that view's
/// tape, and then destroys the views it stopped mounting. zui calls this
/// where it can name a view type: in `mount`, and for a window's root.
/// In an event pass: runs the body of the view that the slot with `key`
/// mounts, when the event is for that view or for one under it.
fn pass(ui: *Ui, comptime V: type, props: V.Props, key: Tape.Key) Allocator.Error!void {
    const core = ui.core;
    // A body may declare a view now that its last render did not mount.
    const child = core.by_key.get(key) orelse return;
    const views = core.views.slice();
    if (!views.items(.dirty)[child].event) return;
    const header = views.items(.header)[child];
    if (!view.Instance(V).owns(header)) return;
    // `run` keeps the color source for after the body, so the scopes of the
    // elements that closed before the slot end first, as a mount's hash ends
    // them to render.
    if (ui.scope_depth != 0) _ = ui.currentGroup();
    try ui.run(V, view.Instance(V).stateOf(header), child, props);
}

/// Runs the body of view `index`, whose state is `state`. To render, the
/// body declares into that view's tape, and the views it stopped mounting
/// are then destroyed. For an event, it declares into a scratch tape. zui
/// calls this where it can name a view type: in `mount`, and for a window's
/// root through `runRoot`.
pub inline fn run(ui: *Ui, comptime V: type, state: *V, index: u32, props: V.Props) Allocator.Error!void {
    return ui.runBody(V, state, index, props, false);
}

/// Runs the body of a window's root view, of type `V`, as `run` does, and
/// then declares the dialog of the question that shows, if one does, after
/// what the body declared. Only the root's run has the step, so no other
/// body pays for it.
pub fn runRoot(ui: *Ui, comptime V: type, state: *V, props: V.Props) Allocator.Error!void {
    return ui.runBody(V, state, Core.root, props, true);
}

fn runBody(ui: *Ui, comptime V: type, state: *V, index: u32, props: V.Props, comptime is_root: bool) Allocator.Error!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = @typeName(V) });
    defer zone.end();
    const core = ui.core;
    const outer_view = ui.current;
    const outer_key = ui.key;
    const outer_base = ui.base;
    const outer_nodes = ui.nodes;
    const outer_source = ui.color_source;
    const directions_before = ui.directions;

    const tape = switch (ui.mode) {
        .render => core.beginRender(index),
        .event => try core.beginEvent(ui.depth),
    };
    ui.current = index;
    ui.key = core.views.items(.key)[index];
    ui.base = core.open.items.len;
    ui.depth += 1;
    ui.tape = tape;
    ui.nodes = tape.nodes.slice();
    // A view takes its text color from its slot, which is outside its tape
    // and stands where its root does.
    ui.color_source = 0;
    const result: Allocator.Error!void = state.render(ui, props);
    result catch |err| {
        if (ui.err == null) ui.err = err;
    };
    if (is_root and ui.core.overlays.dialogs.isShowing() and ui.err == null) ui.declareDialog();
    // Every element of the body has closed, and those whose `::after` box
    // waits for an append that never came get it here.
    if (ui.generates == .yes and ui.err == null) ui.closeAfters() catch |err| {
        ui.err = err;
    };
    // A mount that failed may have moved the rows and left `ui.tape` behind,
    // and a body that failed further in left its own view in `ui.current`.
    // The view, the depth and the columns are always of one body, so find
    // the tape again. A text of the body may name a spacing of the window's
    // table, which the body may have made.
    const ran = ui.tapeOfCurrent();
    ran.nodes.len = ui.nodes.len;
    ran.spacings = core.groups.spacings;
    // A failed body leaves its view and every view above it marked to run,
    // and sweeps nothing: it may have stopped before a mount it would make.
    if (ui.err) |err| return err;
    assert(core.open.items.len == ui.base);
    if (ui.mode == .render) {
        // Each text takes the direction its elements hand down, which only a
        // view that declares one has to work out, so the texts of the rest
        // store nothing.
        if (ui.directions != directions_before) text_element.assignDirections(ui.tapeOfCurrent());
        core.endRender(index);
    } else if (stale_views.is_compiled) stale_views.endBody(core, index, @typeName(V), ui.depth - 1);

    ui.current = outer_view;
    ui.key = outer_key;
    ui.base = outer_base;
    ui.depth -= 1;
    // The body that ran may have moved the rows or the scratch tapes.
    if (ui.depth != 0) ui.tape = ui.tapeOfCurrent();
    ui.nodes = outer_nodes;
    ui.color_source = outer_source;
}

/// Declares the dialog of the question that shows, after the root's body,
/// as the last children of the element at the top of the root's tape,
/// which it opens again for them, as `closeAfters` appends a box to an
/// element that closed. A tape holds one element at its top, so the
/// dialog goes inside it. A body that declared nothing gets an element to
/// hold the dialog.
noinline fn declareDialog(ui: *Ui) void {
    // The scopes of the elements that closed end, so that the dialog takes
    // none of their text styles.
    if (ui.scope_depth != 0) _ = ui.currentGroup();
    const core = ui.core;
    const top: Node = if (ui.nodes.len == 0) ui.open(.{ .width = .fill, .height = .fill }) else reopened: {
        // The parts are named, so they take the same keys whatever came
        // before them.
        core.open.append(core.gpa, .{ .node = 0, .key = ui.nodes.items(.key)[0], .children = 0 }) catch |err| {
            ui.err = err;
            return;
        };
        break :reopened @fromBackingInt(0);
    };
    if (ui.err != null) return;
    dialogs.declare(ui);
    ui.close(top);
}

/// The tape that the innermost running body declares into, wherever it is
/// now.
fn tapeOfCurrent(ui: *const Ui) *Tape {
    return switch (ui.mode) {
        .render => ui.core.tapeOf(ui.current),
        .event => &ui.core.scratch.items[ui.depth - 1],
    };
}

/// Whether the event this body runs for is a click on `node`: a press and a
/// release of the pointer's left button on the element, which declared
/// `clickable`, or `activate` while it has the focus. Each click of a double
/// click is one. A body reacts to the click here, and the next frame shows
/// what it changed. False whenever the body runs to render.
pub fn wasClicked(ui: *const Ui, node: Node) bool {
    if (ui.mode != .event or ui.err != null) return false;
    return switch (ui.core.delivery.?) {
        .click => |key| key == ui.keyOf(node),
        .pointer => |delivered| delivered.target == ui.keyOf(node) and switch (delivered.event) {
            .click => |click| click.button == .left,
            .drag, .drop => false,
        },
        else => false,
    };
}

/// The click of any pointer button on `node` that the event this body runs
/// for is: which button, how many presses in a row, and where. Null for
/// any other event, for `activate`, and whenever the body runs to render.
pub fn clicked(ui: *const Ui, node: Node) ?Pointer.Click {
    const delivered = ui.pointerEvent(node) orelse return null;
    return switch (delivered) {
        .click => |click| click,
        .drag, .drop => null,
    };
}

/// The step of a drag of `node` that the event this body runs for is: where
/// it started, where the pointer is now and was at the step before, and
/// whether it started, moved, ended or was cancelled. The element declared
/// `draggable`. Null otherwise.
pub fn dragged(ui: *const Ui, node: Node) ?Pointer.Drag {
    const delivered = ui.pointerEvent(node) orelse return null;
    return switch (delivered) {
        .drag => |drag| drag,
        .click, .drop => null,
    };
}

/// Makes `node` droppable: a drag that carries a payload drops it on the
/// innermost droppable element under the pointer, `isDragOver` says so
/// while it is over it, and `dropped` hands its body the payload. A
/// droppable element takes the pointer, as a clickable one does. It is a
/// call and not a field of `style.Box`, since every element pays for each
/// field of the box and few are droppable.
pub fn acceptDrops(ui: *Ui, node: Node) void {
    // An event pass tests nothing against what its bodies declare.
    if (ui.mode != .render or ui.err != null) return;
    const index = @backingInt(node);
    const targets = &ui.tape.targets;
    if (ui.tape.targetOf(index)) |found| {
        targets.items[found].flags.droppable = true;
        return;
    }
    const target: Tape.Target = .{ .node = index, .flags = .{ .droppable = true }, .hover = .{}, .active = .{}, .focus = .{}, .key_context = .none };
    // Called before the element's children, as it most often is, the
    // target goes after every other.
    var at = targets.items.len;
    while (at != 0 and targets.items[at - 1].node > index) at -= 1;
    targets.insert(ui.core.gpa, at, target) catch |err| {
        ui.err = err;
    };
}

/// Gives the drag of `node` a payload: `value`, which a droppable element's
/// body takes with `dropped`. Call it in an event of the drag, such as its
/// start, which `dragged` reports. Text is a `[]const u8` and files are a
/// `Pointer.Files`, and the window keeps a copy of what they point at, so a
/// drag of either that leaves the window goes on to other programs. A value
/// of any other type is copied as its bytes, so what it points at must stay
/// alive until the drop. A later call takes the place of an earlier one.
pub fn carry(ui: *Ui, node: Node, value: anytype) void {
    if (ui.mode != .event or ui.err != null) return;
    // A string literal is text.
    const T: type = comptime if (isText(@TypeOf(value))) []const u8 else @TypeOf(value);
    const kept: T = value;
    Pointer.carry(ui.core, ui.keyOf(node), Pointer.kindOf(T), Pointer.bytesOf(T, &kept)) catch |err| {
        ui.err = err;
    };
}

/// Whether a value of type `T` is UTF-8 that `carry` takes as text: a slice
/// of bytes, or a pointer to an array of them, as a string literal is.
fn isText(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .pointer) return false;
    const child = info.pointer.child;
    return switch (info.pointer.size) {
        .slice => child == u8,
        .one => @typeInfo(child) == .array and @typeInfo(child).array.child == u8,
        else => false,
    };
}

/// Names `node`, an anchored element this body declares while the drag of
/// one of its elements carries a payload, as what shows the payload: it
/// follows the pointer from where it was placed for the rest of the drag,
/// with no body run, and takes no pointer, so that the pointer reaches the
/// element a drop would land on under it.
pub fn dragPreview(ui: *Ui, node: Node) void {
    if (ui.mode != .render or ui.err != null) return;
    Pointer.setPreview(ui.core, .{ .view = ui.core.views.items(.key)[ui.current], .element = ui.keyOf(node) });
}

/// Asks that `node`, an anchored element this body declares, show in a
/// pop-up window of its own, which the system may place past the window's
/// edges, where the platform opens pop-ups. An anchored element that fits
/// on no side inside its window becomes one without asking. Its input
/// reaches this body as the window's does.
pub fn popOut(ui: *Ui, node: Node) void {
    if (ui.mode != .render or ui.err != null) return;
    Layer.askPopup(ui.core, ui.core.views.items(.key)[ui.current], ui.keyOf(node));
}

/// Whether a drag that carries a value of type `T` is over `node`, which
/// `acceptDrops` made droppable, and a release now would drop it there. A
/// body that asks this runs again when the answer may have changed, as
/// `isHovered` does.
pub fn isDragOver(ui: *Ui, node: Node, comptime T: type) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .hover = true });
    return ui.core.pointer.isDragOver(ui.keyOf(node), Pointer.kindOf(T));
}

/// The payload that the event this body runs for dropped on `node`, when
/// it is a value of type `T`, as `carry` gave it or a drag from another
/// program brought it. Text and files point into the window's copy, which
/// holds until the event pass ends. Null for a payload of another type, for
/// any other event, and whenever the body runs to render.
pub fn dropped(ui: *const Ui, node: Node, comptime T: type) ?T {
    const delivered = ui.pointerEvent(node) orelse return null;
    return switch (delivered) {
        .drop => |landed| if (landed.kind == Pointer.kindOf(T)) Pointer.payloadAs(&ui.core.pointer.payload, T) else null,
        .click, .drag => null,
    };
}

fn pointerEvent(ui: *const Ui, node: Node) ?Pointer.Event {
    if (ui.mode != .event or ui.err != null) return null;
    return switch (ui.core.delivery.?) {
        .pointer => |delivered| if (delivered.target == ui.keyOf(node)) delivered.event else null,
        else => null,
    };
}

/// Whether the event this body runs for is a key binding that matched
/// `action`. Every body on the way to the focused element's view sees it,
/// or the root's body alone when nothing is focused. A body that asks this
/// as it renders makes the action available, as `isActionAvailable` says,
/// while the focus is in its view or below it.
pub fn wasAction(ui: *Ui, action: input.Action) bool {
    if (ui.err != null) return false;
    if (ui.mode != .event) {
        Keyboard.noteAsked(ui.core, ui.current, action) catch |err| {
            ui.err = err;
        };
        return false;
    }
    return switch (ui.core.delivery.?) {
        .action => |matched| matched == action,
        else => false,
    };
}

/// The action of the event this body runs for, when a binding of the key
/// context that `node` declares names it and the focus is on `node` or
/// inside it: the action an element takes for itself, as a menu takes
/// `dismiss` and its shortcuts. Null for any other event, and whenever the
/// body runs to render.
pub fn takeAction(ui: *const Ui, node: Node) ?input.Action {
    if (ui.mode != .event or ui.err != null) return null;
    const action = switch (ui.core.delivery.?) {
        .action => |matched| matched,
        else => return null,
    };
    return if (Layer.isBound(ui.core, ui.current, ui.keyOf(node), action)) action else null;
}

/// The data of the action of type `T` that the event this body runs for
/// delivers, when a binding of that action matched: the fields its binding
/// gave, or their defaults. Every body on the way to the focused element's
/// view sees it, as `wasAction` does, and a body that asks makes the action
/// available as `wasAction` does. Null for any other event, and whenever
/// the body runs to render.
pub fn actionData(ui: *Ui, comptime T: type) ?T {
    if (!ui.wasAction(.of(T))) return null;
    const data = ui.core.keyboard.data;
    if (@sizeOf(T) == 0) return T{};
    if (data.len != @sizeOf(T)) return null;
    return std.mem.bytesToValue(T, data);
}

/// The id of the key context `context`, which an element declares as its
/// `key_context`: `.key_context = ui.keyContext(.init("editor mode=full"))`.
/// The window keeps a context of more than one name or value until it
/// closes, so that a predicate of a binding can read what it sets.
pub fn keyContext(ui: *Ui, context: input.Context) Tape.Id {
    if (ui.err != null) return context.id();
    return Keyboard.declareContext(ui.core, context) catch |err| {
        ui.err = err;
        return context.id();
    };
}

/// The keystroke the event this body runs for shows before the keymap
/// takes it. A body that asks this as it renders runs in an event pass of
/// its own before each keystroke the window takes, where it may stop the
/// keystroke with `stopKeystroke`, as gpui's `intercept_keystrokes` runs
/// its callback, until it stops asking. Null for any other event, and
/// whenever the body runs to render.
pub fn interceptedKeystroke(ui: *Ui) ?input.Keystroke {
    const watched = ui.watchKeystrokes(.before) orelse return null;
    return watched.keystroke;
}

/// Stops the keystroke that `interceptedKeystroke` reports: no binding
/// takes it and no element sees it, and the text it typed goes nowhere.
pub fn stopKeystroke(ui: *Ui) void {
    if (ui.mode != .event or ui.err != null) return;
    switch (ui.core.delivery.?) {
        .keystroke => |watched| if (watched.stage == .before) {
            ui.core.keyboard.is_stopped = true;
        },
        else => {},
    }
}

/// The keystroke the event this body runs for shows once the keymap is
/// done with it, with the action it ran or none when it went on to the
/// focused element as typed. A body that asks this as it renders runs in
/// an event pass of its own after each keystroke, as gpui's
/// `observe_keystrokes` runs its callback, until it stops asking. The
/// keystrokes of a chord show once it runs or breaks off, so a chord that
/// waits runs no body. Null for any other event, and whenever the body runs
/// to render.
pub fn observedKeystroke(ui: *Ui) ?input.Watched {
    return ui.watchKeystrokes(.after);
}

fn watchKeystrokes(ui: *Ui, stage: input.Watched.Stage) ?input.Watched {
    if (ui.err != null) return null;
    Keyboard.watch(ui.core, ui.current, stage, ui.mode == .render) catch |err| {
        ui.err = err;
        return null;
    };
    if (ui.mode != .event) return null;
    return switch (ui.core.delivery.?) {
        .keystroke => |watched| if (watched.stage == stage) watched else null,
        else => null,
    };
}

/// The actions the window knows, as `Core.Options.actions` listed them,
/// for a command palette to show.
pub fn knownActions(ui: *const Ui) []const input.Known {
    return ui.core.keyboard.known;
}

/// Whether `action` does something from the focus now: zui handles it, a
/// binding of it applies in a key context on the focus path, or a body on
/// the way from the root to the focused element's view asked about it as it
/// last rendered, as gpui's `is_action_available` asks whether a listener
/// is on the focus path. A body that asks runs again when the focus moves.
pub fn isActionAvailable(ui: *Ui, action: input.Action) bool {
    if (ui.err != null) return false;
    ui.askFocus();
    return Keyboard.isAvailable(ui.core, action, ui.mode != .event) catch |err| {
        ui.err = err;
        return false;
    };
}

/// The keys that send `action` from the focus now, as a menu shows them
/// beside the item on this keyboard's layout: print it with `{f}`, as in
/// `ui.print("{f}", .{shortcut}, .{})`. Null when no binding sends it from
/// here. A body that asks runs again when the focus moves, when the
/// keyboard's layout changes, and when the window's other state does, as
/// `modifiers` says.
pub fn shortcut(ui: *Ui, action: input.Action) ?input.Shortcut {
    if (ui.err != null) return null;
    ui.watchWindow(.{ .window = true });
    ui.askFocus();
    return Keyboard.shortcutOf(ui.core, action, ui.mode != .event) catch |err| {
        ui.err = err;
        return null;
    };
}

/// Notes, as the body renders, that it asked what the focus can do, so
/// that a move of the focus runs it again.
fn askFocus(ui: *Ui) void {
    if (ui.mode == .event) return;
    Keyboard.noteFocusAsked(ui.core, ui.current) catch |err| {
        ui.err = err;
    };
}

/// The keyboard's layout, as the platform last reported it. A body that
/// asks runs again when it changes, as `shortcut` does. The layout is good
/// until the next event.
pub fn keyboardLayout(ui: *Ui) *const input.Layout {
    ui.watchWindow(.{ .window = true });
    return &ui.core.keyboard.layout;
}

/// Whether the event this body runs for dismisses `node`, an anchored
/// element: a press outside it, when it declared `.dismiss =
/// .outside_press`, or the action `dismiss` while the focus is inside it,
/// or while no open anchored element holds the focus and it opened last.
/// The body closes it by no longer declaring it. False whenever the body
/// runs to render.
pub fn wasDismissed(ui: *const Ui, node: Node) bool {
    if (ui.mode != .event or ui.err != null) return false;
    const dismissing = ui.core.overlays.dismissing orelse return false;
    return dismissing == ui.keyOf(node);
}

/// The key that went down while `node` had the focus, when no binding of
/// the keymap took it. Null otherwise.
pub fn pressedKey(ui: *const Ui, node: Node) ?input.Keystroke {
    if (ui.mode != .event or ui.err != null) return null;
    return switch (ui.core.delivery.?) {
        .key => |key| if (key.target == ui.keyOf(node)) key.keystroke else null,
        else => null,
    };
}

/// The UTF-8 text that a key or an input method committed while `node` had
/// the focus. Null otherwise. The bytes are good while the body runs.
pub fn typedText(ui: *const Ui, node: Node) ?[]const u8 {
    if (ui.mode != .event or ui.err != null) return null;
    return switch (ui.core.delivery.?) {
        .text => |*text| if (text.target == ui.keyOf(node)) text.text.slice() else null,
        .action => TextInput.received(ui.core, .commit, ui.keyOf(node)),
        else => null,
    };
}

/// The text that a paste brought `node`, which asked for it with
/// `requestPaste` and still has the focus. Null otherwise. The bytes are
/// good while the body runs.
pub fn pastedText(ui: *const Ui, node: Node) ?[]const u8 {
    if (ui.mode != .event or ui.err != null) return null;
    return TextInput.received(ui.core, .paste, ui.keyOf(node));
}

/// Puts a copy of `text` on `selection`, where other windows and other apps
/// paste it from. Call it where an input query answered, as in
/// `if (ui.wasAction(input.actions.copy)) ui.copy(.clipboard, selected)`.
/// A body that runs to render copies nothing.
pub fn copy(ui: *Ui, selection: input.Selection, text: []const u8) void {
    if (ui.mode != .event or ui.err != null) return;
    ui.core.text_input.copy(ui.core.gpa, selection, text) catch |err| {
        ui.err = err;
    };
}

/// Sets whether a person can select the text of the innermost open element
/// and of the elements inside it, from here to its `close`, as CSS's
/// `user-select` does (css-ui-4 §6.2): `none` keeps its text out of every
/// selection, `all` has a selection take all of it or none, `contain`
/// keeps a selection that starts inside it from leaving it, `text` makes
/// it selectable where an element around it is not, and `auto` leaves it
/// to the elements around it. Every text is selectable but the text of an
/// element that takes a click, such as a button's label, and this goes
/// over what a sheet says.
///
/// The element must belong to the body that is running. It keeps the
/// value while each render of the body sets it.
pub fn styleUserSelect(ui: *Ui, value: text_selection.UserSelect) void {
    if (ui.err != null or ui.mode == .event) return;
    const opened = ui.core.open.items;
    assert(opened.len > ui.base);
    text_selection.declare(ui.core, ui.current, opened[opened.len - 1].key, value) catch |err| {
        ui.err = err;
    };
}

/// The text a person selected in the window outside its fields, as the
/// last press, drag or release left it, or nothing. A body that reads it
/// runs again when it changes. The bytes are good while the body runs.
pub fn selectedText(ui: *Ui) []const u8 {
    if (ui.err != null) return "";
    if (ui.mode != .render) return text_selection.textOf(ui.core);
    return text_selection.read(ui.core, ui.core.views.items(.key)[ui.current]) catch |err| {
        ui.err = err;
        return "";
    };
}

/// Selects nothing in the window, as a click on no text does.
pub fn clearSelection(ui: *Ui) void {
    if (ui.err != null) return;
    text_selection.clear(ui.core);
}

/// The rows of virtual list `list` whose text a copy of the selection
/// lacks, since the list declares only the rows that show, or null when no
/// copy waits for any. A body whose list holds text a person selects
/// answers it where it declares the list, with `copyRow` for each row, in
/// order:
///
///     if (ui.rowsToCopy(list)) |rows| {
///         for (rows.first..rows.end) |row| ui.copyRow(list, row, lines[row]);
///     }
///
/// The rows are those strictly between the two rows the selection starts
/// and ends in, whose parts the window keeps itself.
pub fn rowsToCopy(ui: *Ui, list: List) ?text_selection.Rows {
    if (ui.err != null) return null;
    return text_selection.rowsWanted(ui.core, ui.keyOf(list.node));
}

/// Gives `text` as what a copy takes for row `row` of virtual list
/// `list`, one of the rows `rowsToCopy` named. The bytes are copied.
pub fn copyRow(ui: *Ui, list: List, row: usize, text: []const u8) void {
    if (ui.err != null) return;
    text_selection.provide(ui.core, ui.keyOf(list.node), @intCast(row), text) catch |err| {
        ui.err = err;
    };
}

/// Asks the platform for the text on `selection`, for the focused element.
/// `pastedText` reports it in a later event pass, once it has arrived, if
/// the element still has the focus. Call it where an input query answered,
/// as `copy` is. Nothing happens while no element has the focus.
pub fn requestPaste(ui: *Ui, selection: input.Selection) void {
    if (ui.mode != .event or ui.err != null) return;
    TextInput.requestPaste(ui.core, selection);
}

/// What an input method composes in `node`, which has the focus, or null.
/// A body shows the text at the caret, apart from the element's own text,
/// until the input method commits it or drops it. A change runs the body
/// again. The text is good while the body runs.
pub fn preedit(ui: *const Ui, node: Node) ?input.Preedit {
    if (ui.err != null) return null;
    return TextInput.preeditOf(ui.core, ui.keyOf(node));
}

/// Says that `node`, a focusable element, takes text, and where its caret
/// is, in logical pixels from the element's top-left corner. While `node`
/// has the focus, the platform's input method is on, and it shows what it
/// offers beside the caret. A body reports the caret each time it renders,
/// and runs again when the focus moves. A body that runs for an event
/// reports nothing.
pub fn reportCaret(ui: *Ui, node: Node, caret: geometry.Rect) void {
    if (ui.mode != .render or ui.err != null) return;
    ui.watch(.{ .focus = true });
    TextInput.reportCaret(ui.core, ui.current, ui.keyOf(node), caret);
}

/// How far a wheel or a touchpad scrolled over `node`, in logical pixels,
/// when it is the scrollable element on top under the pointer. Null
/// otherwise.
pub fn scrollDelta(ui: *const Ui, node: Node) ?geometry.Point {
    if (ui.mode != .event or ui.err != null) return null;
    return switch (ui.core.delivery.?) {
        .scroll => |scrolled| if (scrolled.target == ui.keyOf(node)) scrolled.delta else null,
        else => null,
    };
}

/// How far scroll container `node` has moved its children up and to the
/// left, in logical pixels, which is the point of its content that shows at
/// its top-left corner. Zero for an element that does not scroll.
///
/// A scroll runs no body, except that of a view that asked this the last
/// time it rendered: it runs again when a container of its view scrolls.
pub fn scrollOffset(ui: *Ui, node: Node) geometry.Point {
    if (ui.err != null) return .{};
    ui.watch(.{ .scroll = true });
    const located = ui.locateClip(node) orelse return .{};
    return located.tape.clips.items[located.clip].offset;
}

/// Moves the children of scroll container `node` so that the point
/// `offset` of its content shows at its top-left corner, as far as the
/// content reaches. The next frame shows it. In an event pass it moves the
/// container that the view rendered last, and the render that follows
/// keeps the offset. A container whose sheet gives it `scroll-behavior:
/// smooth` glides there, as `scrollToWith` says.
pub fn scrollTo(ui: *Ui, node: Node, offset: geometry.Point) void {
    ui.scrollToWith(node, offset, .{});
}

/// What `scrollToWith` and `scrollToRowWith` take, as `ScrollOptions` is
/// in CSSOM View.
pub const ScrollOptions = struct {
    /// Whether the container glides to the offset or is there at once. By
    /// default its sheet's `scroll-behavior` says. A person who asked for
    /// less motion sees no glide.
    behavior: scrolling.Behavior = .auto,
};

/// As `scrollTo`, with the choice of how the container goes there. A glide
/// runs no body: the frames after this one move the container, and a body
/// that asks for the same offset each time it renders keeps the glide it
/// started. A container that snaps rests on the snap position nearest to
/// the offset.
pub fn scrollToWith(ui: *Ui, node: Node, offset: geometry.Point, options: ScrollOptions) void {
    if (ui.err != null) return;
    const located = ui.locateClip(node) orelse return;
    switch (ui.mode) {
        // Paint keeps it within the content once layout has measured it.
        .render => {
            const clip = &located.tape.clips.items[located.clip];
            // A body that moves the content shows the bars, as a scroll
            // from the window does. Before layout has measured the content,
            // any offset but the one it has moves it.
            const next = if (clip.content.w > 0 or clip.content.h > 0) clip.clamp(offset) else offset;
            if (options.behavior != .auto or !ui.core.scrolling.isPlain()) {
                @branchHint(.unlikely);
                if (scrolling.glidesInRender(ui.core, clip.key, options.behavior)) return scrolling.glideFromRender(ui.core, ui.current, clip.key, clip.offset, next);
                scrolling.forgetKey(ui.core, clip.key);
            }
            if (clip.scrollbar != .none and !std.meta.eql(next, clip.offset)) scrollbar.show(ui.core, ui.current, located.clip);
            clip.offset = offset;
            if (clip.list) |list| if (list.row_height == 0) measured_list.scrollTo(ui.core, clip.key, offset.y);
        },
        .event => _ = scrolling.to(ui.core, ui.current, located.clip, offset, options.behavior),
    }
}

/// Scrolls `list` the least distance that shows row `row` whole. The next
/// frame shows it, and when the row was not declared, the list's view runs
/// to declare the rows around it. Before a frame has measured the list, the
/// row goes to its top. A list whose sheet gives it `scroll-behavior:
/// smooth` glides there, as `scrollToRowWith` says.
pub fn scrollToRow(ui: *Ui, list: List, row: usize) void {
    ui.scrollToRowWith(list, row, .{});
}

/// As `scrollToRow`, with the choice of how the list goes there. A list
/// of rows of different heights glides at most its own height: it starts
/// that far from a row farther off.
pub fn scrollToRowWith(ui: *Ui, list: List, row: usize, options: ScrollOptions) void {
    if (ui.err != null) return;
    if (list.row_height == 0) return measured_list.revealRow(ui.core, list.key, row, options.behavior);
    const located = ui.locateClip(list.node) orelse return;
    const clip = located.tape.clips.items[located.clip];
    const rows = clip.list orelse return;
    var top = clip.rect.y + rows.lead + (@as(f32, @floatFromInt(row)) * rows.row_height);
    var bottom = top + rows.row_height;
    // The padding before the first row and after the last shows with it.
    if (row == 0) top = clip.rect.y;
    if (row + 1 >= rows.count and clip.content.h > 0) bottom = clip.rect.y + clip.content.h;
    ui.scrollToWith(list.node, clip.reveal(.{ .x = clip.rect.x + clip.offset.x, .y = top, .h = bottom - top }), options);
}

const Located = struct { tape: *Tape, clip: u32 };

/// The clip of `node`: in the tape the body declares into when it renders,
/// and in its view's tape as the last render left it in an event pass.
fn locateClip(ui: *const Ui, node: Node) ?Located {
    switch (ui.mode) {
        .render => {
            const clip = ui.tape.clipOf(@backingInt(node)) orelse return null;
            return .{ .tape = ui.tape, .clip = clip };
        },
        .event => {
            const tape = ui.core.tapeOf(ui.current);
            const clip = tape.clipByKey(ui.keyOf(node)) orelse return null;
            return .{ .tape = tape, .clip = clip };
        },
    }
}

// Element state and rectangles: a value that a body keeps by an element
// or by a key it names, and where the last layout put an element.

/// The value of type `T` that the running body keeps by `node`, an element
/// it declared, made from `initial` the first time a body asks for it, as
/// gpui's `with_element_state` keeps one. Each render hands back the same
/// value while its view's renders declare the element, and the value goes
/// with the first render that does not, or with the view. A body that asks
/// for it as another type starts over from `initial`.
///
/// `Handle.set` writes it and runs the body of this view on the next frame,
/// as a wake does, and no other body. A body changes it inside an input
/// query, as it changes any state. The element needs a stable `id` when its
/// place among its siblings changes, as a scroll container does. A type
/// that declares `deinit(self: *T) void` has it run when the value goes.
pub fn elementState(ui: *Ui, comptime T: type, node: Node, initial: T) element_state.Handle(T) {
    return ui.keepState(T, ui.keyOf(node), @backingInt(node), initial);
}

/// The value of type `T` that the running body keeps by `id`, a key it
/// names, as gpui's `use_keyed_state` keeps one: as `elementState`, but the value
/// stays while each render of its view asks for it, whatever elements the
/// render declares.
pub fn keyedState(ui: *Ui, comptime T: type, id: Tape.Id, initial: T) element_state.Handle(T) {
    return ui.keepState(T, element_state.namedKey(ui.key, id), element_state.Entry.by_name, initial);
}

fn keepState(ui: *Ui, comptime T: type, key: Tape.Key, node: u32, initial: T) element_state.Handle(T) {
    var handle: element_state.Handle(T) = .{ .value = null, .initial = initial, .core = ui.core, .view = ui.current, .view_key = ui.key };
    if (ui.err != null) return handle;
    handle.value = element_state.keep(ui.core, T, key, ui.current, ui.key, node, initial) catch |err| {
        ui.err = err;
        return handle;
    };
    return handle;
}

/// Where the last layout put `node`, an element the running body declared,
/// as its border box in window coordinates and logical pixels, moved by the
/// scroll containers around it. Null before a frame has laid the element
/// out, as in the first render that declares it.
///
/// A body that reads it runs again when the element stands elsewhere once a
/// frame has painted, in the same frame where it can, and not otherwise: a
/// popover that reads its anchor follows it as the window resizes or the
/// anchor scrolls. A body that places an element by what it reads should
/// not move what it read, or it runs on every frame.
pub fn elementRect(ui: *Ui, node: Node) ?geometry.Rect {
    if (ui.err != null) return null;
    return element_rect.read(ui.core, ui.keyOf(node), ui.current, @backingInt(node), ui.mode == .render) catch |err| {
        ui.err = err;
        return null;
    };
}

/// Sets whether the innermost open element and the elements inside it show,
/// from here to its `close`, as CSS's `visibility` does (CSS 2.2 §11.2). A
/// hidden element keeps its place in layout, paints nothing of its own,
/// takes no pointer, and leaves the focus order and the accessibility tree,
/// and an element inside it that sets `visible` shows, in its own tape or in
/// a view mounted inside it. `collapse` acts as `hidden`.
///
/// The element must belong to the body that is running. A second call for
/// the same element goes over the first.
pub fn styleVisibility(ui: *Ui, visibility: style.Visibility) void {
    if (ui.err != null or ui.mode == .event) return;
    const opened = ui.core.open.items;
    assert(opened.len > ui.base);
    ui.tape.declareVisibility(ui.core.gpa, opened[opened.len - 1].node, visibility) catch |err| {
        ui.err = err;
    };
}

/// Asks `look` of the scrollbars of the element open innermost, a scroll
/// container: css-scrollbars-1's `scrollbar-width` and `scrollbar-color`.
/// Its bars draw as the look says while they show, and `none` shows none,
/// though the container still scrolls. A render of the view that asks for
/// no look gives the bars zui's. An element that clips nothing has no bars,
/// and the call does nothing for it.
///
/// The element must belong to the body that is running. Its clip keeps the
/// width, and the window keeps the colors by its key until a render of the
/// view asks for none, so an element that asks for colors has an `id` or a
/// key of its own.
pub fn styleScrollbar(ui: *Ui, look: style.Scrollbar) void {
    if (ui.err != null or ui.mode == .event) return;
    const opened = ui.core.open.items;
    assert(opened.len > ui.base);
    const node = opened[opened.len - 1].node;
    const clip = ui.tape.clipOf(node) orelse return;
    ui.tape.clips.items[clip].scrollbar = look.width;
    if (look.thumb == null and look.track == null) return;
    scrollbar.ask(ui.core, ui.nodes.items(.key)[node], ui.current, .{ .thumb = look.thumb, .track = look.track }) catch |err| {
        ui.err = err;
    };
}

/// What a transition or an animation of element `node` did, when this body
/// runs because one started, ended or was cancelled, and null otherwise.
/// A body that asks while it renders hears of that element's motions from
/// then on: the window runs it once for each start, each end and each
/// cancel, in an event pass, and then renders it, as a timer does. A view
/// whose body asks about no element is never run for a motion.
pub fn motionEvent(ui: *Ui, node: Node) ?animation.Event {
    if (ui.err != null) return null;
    switch (ui.mode) {
        .render => {
            animation.listen(ui.core, ui.keyOf(node), ui.current) catch |err| {
                ui.err = err;
            };
            return null;
        },
        .event => return switch (ui.core.delivery.?) {
            .motion => |event| if (event.element == ui.keyOf(node)) event.* else null,
            else => null,
        },
    }
}

/// Whether the event this body runs for is a worker's post of this view's
/// `Invalidator`. When the window's queue overflowed, every view is woken.
/// The views above it run too, and are not woken.
pub fn wasWoken(ui: *const Ui) bool {
    if (ui.mode != .event or ui.err != null) return false;
    return switch (ui.core.delivery.?) {
        .wake => |woken| (woken orelse ui.current) == ui.current,
        else => false,
    };
}

/// A handle that a worker on any thread posts to run this view's body in an
/// event pass, where `wasWoken` is true, and then to render it. The window
/// must have a queue in `Options.wake`.
pub fn invalidator(ui: *const Ui) input.Invalidator {
    const key = ui.core.views.items(.key)[ui.current];
    return .{ .wake = ui.core.wake.?, .token = @fromBackingInt(@backingInt(key)) };
}

/// What the user asked of every program, which the window follows: a color
/// scheme, less motion, more contrast and an accent color. The desktop says
/// it, and the app may choose over it with the window's `setPreferences`.
/// A body that reads it runs again when it changes, and when the window's
/// focus or the modifiers change, which share its bit in `view.Watches`. A
/// sheet's media queries read it with no body run, so a body need not ask
/// for what a sheet says.
pub fn preferences(ui: *Ui) query.Preferences {
    ui.watchWindow(.{ .window = true });
    return ui.core.preferences;
}

/// Asks the desktop to show `dialog`, in an event pass such as that of a
/// click. The answer comes back in an event pass of this view's own, as a
/// wake does, where `fileChosen(id)` returns it. A render asks nothing,
/// since a body renders whenever its props change. With no desktop the
/// answer is `.failed`.
pub fn chooseFile(ui: *Ui, id: Tape.Id, dialog: desktop.FileDialog) void {
    ui.askDesktop(id, .{ .file = dialog });
}

/// How the dialog that `chooseFile(id)` showed ended, in the event pass that
/// brings the answer, and null in every other. The paths are good until the
/// pass ends, so a body that keeps one copies it.
pub fn fileChosen(ui: *const Ui, id: Tape.Id) ?desktop.Answer {
    if (ui.mode != .event or ui.err != null) return null;
    const answered = ui.core.exchange.answer orelse return null;
    if (answered.id != id or answered.view != ui.core.views.items(.key)[ui.current]) return null;
    return answered.answer;
}

/// Opens a modal dialog over the window with the fields of `box`, as HTML's
/// `<dialog>` shows with `showModal()`, and returns its element, which the
/// body closes with `close` once it has declared what the dialog holds,
/// and whether the event this pass runs for asks to close it. The dialog
/// is open while a body declares it, from a render or an event pass, and
/// it closes when the body no longer declares it.
///
/// It shows in the top layer, over a backdrop that covers the window,
/// centered unless `box` or a sheet places it by its insets and margins,
/// and a sheet styles it by the tag `dialog` and `:modal`, and the
/// backdrop by `::backdrop`. While it is open, nothing outside it takes the
/// pointer, the keyboard or a tool's request, the focus moves into it, to
/// the element `autofocus` names or the first that takes the focus, Tab
/// stays inside it, and the focus goes back where it was when it closes.
/// Escape, the action `dismiss` and a press on the backdrop make
/// `was_cancelled` true, and the body decides whether it closes.
/// src/modal.zig says how.
pub fn openModal(ui: *Ui, box: style.Box, options: modals.Options) modals.Result {
    return modals.declare(ui, box, options);
}

/// Names `node`, an element that the running body declared inside a modal
/// dialog it has open, as the one that takes the focus when that dialog
/// opens, as HTML's `autofocus` attribute names one. A body names it each
/// time it renders the dialog. It does nothing in an event pass.
pub fn autofocus(ui: *Ui, node: Node) void {
    if (ui.mode != .render or ui.err != null) return;
    modals.nameFocus(ui, node);
}

/// Asks the user `question` in a modal dialog over the window, in an event
/// pass such as that of a click. The answer comes back in an event pass of
/// this view's own, as a wake does, where `answerChosen(id)` returns it. A
/// question asked while another shows waits behind it, and one asked in
/// the pass that brings an answer shows next. A render asks nothing, as
/// `chooseFile` asks nothing in one. The strings and the choices are
/// copied, so they need not outlive the call. src/dialog.zig says how the
/// dialog looks and what it keeps from the rest of the window.
pub fn chooseAnswer(ui: *Ui, id: Tape.Id, question: dialogs.Question) void {
    if (ui.mode != .event or ui.err != null) return;
    const core = ui.core;
    dialogs.ask(core, core.views.items(.key)[ui.current], id, question) catch |err| {
        ui.err = err;
    };
}

/// How the question that `chooseAnswer(id)` asked ended, in the event pass
/// that brings the answer, and null in every other: the index of the
/// choice the user picked, or `.cancelled` when the user pressed Escape or
/// the window was asked to close.
pub fn answerChosen(ui: *const Ui, id: Tape.Id) ?dialogs.Answer {
    if (ui.mode != .event or ui.err != null) return null;
    const answered = ui.core.overlays.dialogs.delivering orelse return null;
    // The view first: every view that asks may ask under the same id.
    if (answered.view != ui.core.views.items(.key)[ui.current] or answered.id != id) return null;
    return answered.answer;
}

/// Starts an action from code, in an event pass, as a binding of the keymap
/// starts it: once the pass under way ends, it runs on the way to the
/// focused element's view, or to the root's when nothing has the focus,
/// where `wasAction` and `actionData` read it, and zui's own actions do
/// what a binding of them does. `value` is an `input.Action`, or a value
/// of an action's type whose fields are its data, such as
/// `GoToLine{ .line = 7 }`, whose bytes are copied. A render starts
/// nothing. It is gpui's `Window::dispatch_action`.
pub fn dispatchAction(ui: *Ui, value: anytype) void {
    if (ui.mode != .event or ui.err != null) return;
    const T = @TypeOf(value);
    const result = if (T == input.Action)
        Keyboard.dispatch(ui.core, value, &.{})
    else
        Keyboard.dispatch(ui.core, .of(T), std.mem.asBytes(&value));
    result catch |err| {
        ui.err = err;
    };
}

/// Asks the desktop to open `uri`, such as `https://ziglang.org/`, in the
/// program the user picked for it, in an event pass, as `chooseFile` asks.
/// Nothing answers.
pub fn openLink(ui: *Ui, uri: []const u8) void {
    ui.askDesktop(.none, .{ .link = uri });
}

/// Ends the app's `run` after this event, in an event pass, as `App.quit`
/// does outside a body. The windows stay open until the app's `deinit`.
pub fn quit(ui: *Ui) void {
    ui.askDesktop(.none, .quit);
}

/// Asks the desktop to show `notification`, in an event pass, in place of
/// the one that is up under the same id. What a person does with it reaches
/// the app as `desktop.Event.notification`, with or without a window open,
/// and so does a failure to show it. Its strings and its picture are
/// copied, and the desktop makes the picture small and square off the
/// frame, as `desktop.Notification.Image.encode` says.
pub fn notify(ui: *Ui, notification: desktop.Notification) void {
    ui.askDesktop(.none, .{ .notify = notification });
}

/// Asks the desktop to take down the notification shown under `id`.
pub fn withdrawNotification(ui: *Ui, id: []const u8) void {
    ui.askDesktop(.none, .{ .withdraw = id });
}

/// Asks the desktop to keep `secret` between runs, in an event pass. The
/// call returns at once, and the app hears how it went in
/// `desktop.Event.secret` under `id`. The bytes are copied, and the copy is
/// wiped once the desktop has them.
pub fn storeSecret(ui: *Ui, id: Tape.Id, secret: desktop.Secret) void {
    ui.askDesktop(id, .{ .store = secret });
}

/// Asks the desktop for the secret stored with `attributes`, which reaches
/// the app in `desktop.Event.secret` under `id`.
pub fn lookupSecret(ui: *Ui, id: Tape.Id, attributes: []const desktop.Secret.Attribute) void {
    ui.askDesktop(id, .{ .lookup = attributes });
}

/// Asks the desktop to forget the secret stored with `attributes`.
pub fn deleteSecret(ui: *Ui, id: Tape.Id, attributes: []const desktop.Secret.Attribute) void {
    ui.askDesktop(id, .{ .delete = attributes });
}

fn askDesktop(ui: *Ui, id: Tape.Id, request: desktop.Request) void {
    if (ui.mode != .event or ui.err != null) return;
    const core = ui.core;
    core.exchange.ask(core.gpa, .{ .view = core.views.items(.key)[ui.current], .id = id, .request = request }) catch |err| {
        ui.err = err;
    };
}

/// Asks to run this view's body `delay` after now, in an event pass where
/// `isDue(id)` is true, and then to render it. The timer lasts while each
/// render of the view declares it again, and it keeps the deadline it got
/// first, so a body declares it from its state every time it renders and
/// is not put off by a render for another reason. It does nothing in an
/// event pass, whose declarations are thrown away.
pub fn runAfter(ui: *Ui, id: Tape.Id, delay: Io.Duration) void {
    ui.declareTimer(id, .once, delay);
}

/// Asks to run this view's body every `period`, which is above zero, in an
/// event pass where `isDue(id)` is true, and then to render it. It lasts as
/// `runAfter` does. A loop that wakes late runs it once and keeps its beat.
pub fn runEvery(ui: *Ui, id: Tape.Id, period: Io.Duration) void {
    ui.declareTimer(id, .every, period);
}

/// Asks to run this view's body when the platform takes the next frame, in
/// an event pass where `isDue(id)` is true, and then to render it. A body
/// that declares it in every render runs once a frame for as long as it
/// does, which is how an animation runs.
pub fn runNextFrame(ui: *Ui, id: Tape.Id) void {
    ui.declareTimer(id, .frame, .zero);
}

/// Asks that the change of state this event pass makes show as a view
/// transition (css-view-transitions-1), as `document.startViewTransition`
/// asks of a page: zui keeps what the window draws now, runs the bodies the
/// change marked, and moves each element that the sheet gives a
/// `view-transition-name` from where it was to where it is, fading what
/// it drew into what it draws, with everything else fading as one picture.
/// The sheet's rules for `::view-transition-group()` and the
/// pseudo-elements inside it replace the fade and the move. No body runs
/// while the transition plays.
///
/// A body asks where an input query answered, beside the change itself,
/// as `focus` is called. A transition that plays ends at once when another
/// is asked for. A body that runs to render asks nothing.
pub fn startViewTransition(ui: *Ui) void {
    if (ui.mode != .event or ui.err != null) return;
    view_transition.request(ui.core) catch |err| {
        ui.err = err;
    };
}

/// What `tooltip` and `openTooltip` take.
pub const TooltipOptions = tooltips.Options;

/// Declares a tooltip of `text` for element `trigger`, which the body
/// declared before it and which takes the pointer: it is clickable,
/// focusable, has a hover look or a pointer shape. The tooltip shows beside
/// the element once the pointer has rested on it for `options.delay`, as
/// gpui's `tooltip` does, and hides when the pointer leaves, a button goes
/// down or Escape is pressed. zui waits with a timer of its own, so no body
/// runs until the tooltip shows, and one runs when it hides. A body asks
/// for it each time it renders, as it declares an element.
pub fn tooltip(ui: *Ui, trigger: Node, text: []const u8, options: TooltipOptions) void {
    const tip = ui.openTooltip(trigger, options) orelse return;
    defer ui.close(tip);
    ui.write(text, .{});
}

/// Declares a tooltip for element `trigger` as `tooltip` does, with what
/// the body declares inside it: returns the tooltip, an open anchored
/// element whose texts take the tooltip's look, while it shows, which the
/// body closes with `close`, and null while it does not.
pub fn openTooltip(ui: *Ui, trigger: Node, options: TooltipOptions) ?Node {
    return tooltips.open(ui, trigger, options);
}

/// Whether the event this body runs for is its timer `id` coming due. The
/// views above it run too, and their timers are not due.
pub fn isDue(ui: *const Ui, id: Tape.Id) bool {
    if (ui.mode != .event or ui.err != null) return false;
    return switch (ui.core.delivery.?) {
        .timer => |due| due.view == ui.current and due.id == id,
        else => false,
    };
}

/// The window's clock: a reading of the awake clock that the app took when
/// it last woke, or the time of a test's harness. Timers count from it.
pub fn now(ui: *const Ui) Io.Timestamp {
    return ui.core.now;
}

fn declareTimer(ui: *Ui, id: Tape.Id, kind: timer.Kind, delay: Io.Duration) void {
    if (ui.mode != .render or ui.err != null) return;
    timer.declare(ui.core, ui.current, id, kind, delay) catch |err| {
        ui.err = err;
    };
}

/// Whether `node` has the keyboard's focus. A focus look needs no body. A
/// body that asks this runs again when the answer may have changed.
pub fn isFocused(ui: *Ui, node: Node) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .focus = true });
    const focused = ui.core.focused orelse return false;
    return focused.element == ui.keyOf(node);
}

/// Whether the pointer is on `node` or on an element declared inside it.
/// Only an element that takes the pointer is ever hovered: one that is
/// clickable or has a hover look.
///
/// A hover look needs no body. A body that asks this to declare something
/// else runs again when the answer may have changed.
pub fn isHovered(ui: *Ui, node: Node) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .hover = true });
    return ui.core.pointer.isOver(ui.keyOf(node));
}

/// Whether the pointer's left button went down on `node`, is still down, and
/// the pointer is still on the element. Only a clickable element is ever
/// pressed. A body that asks this runs again when the answer may have
/// changed.
pub fn isPressed(ui: *Ui, node: Node) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .press = true });
    return ui.core.pointer.isPressing(ui.keyOf(node));
}

/// Whether a drag of `node` is under way: from the move that made a press
/// on it a drag until the release. A body that asks this runs again when
/// the answer changes, which is when the drag starts and when it ends, and
/// not for the press before it or for each move of the drag.
pub fn isDragging(ui: *Ui, node: Node) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .drag = true });
    return ui.core.pointer.isDragging(ui.keyOf(node));
}

/// Asks for the keyboard's focus to go to `node`, a focusable element, as
/// HTML's `focus()` moves it: the focus ring, `:focus` and a tool that
/// reads the window follow it, and each scroll container around the
/// element scrolls it into view. A body asks where an input query
/// answered, as `copy` is called, and the focus moves once the event pass
/// ends, before the bodies render. The last request of a pass wins, and
/// an element that does not take the focus leaves it where it is. An
/// element the body declares for the first time in the pass takes it, and
/// keeps it if the render declares it too. A body that runs to render asks
/// nothing, since it would ask again each time it rendered.
pub fn focus(ui: *Ui, node: Node) void {
    if (ui.mode != .event or ui.err != null) return;
    ui.core.focus_request = .{ .focus = .{ .view = ui.key, .element = ui.keyOf(node) } };
}

/// Asks for the keyboard's focus to go to no element, as `focus` asks for
/// it to go to one.
pub fn blur(ui: *Ui) void {
    if (ui.mode != .event or ui.err != null) return;
    ui.core.focus_request = .blur;
}

/// Gives `node`, a focusable element, a place in the order that the
/// actions `focus_next` and `focus_prev` move the focus through, as HTML's
/// `tabindex` places one: the elements with an index above zero come
/// first, from the lowest index up and in declaration order where two are
/// equal, and then the others, in declaration order. The keys pass over an
/// element with an index below zero, which still takes the focus from a
/// press and from `focus`. A body gives the index each time it renders the
/// element. It lives in no field of `style.Box`, so that the elements
/// that have none pay nothing for it.
pub fn tabIndex(ui: *Ui, node: Node, index: i16) void {
    if (ui.mode != .render or ui.err != null) return;
    const target = ui.tape.targetOf(@backingInt(node)) orelse return;
    ui.tape.targets.items[target].tab_index = index;
}

/// Makes `node` keep the focus inside it: while the focused element is
/// `node` or is inside it, `focus_next` and `focus_prev` go through the
/// focusable elements inside it alone, in their tab order, and wrap at its
/// ends, as an open anchored element keeps its own. A body says so each
/// time it renders the element.
pub fn tabGroup(ui: *Ui, node: Node) void {
    if (ui.mode != .render or ui.err != null) return;
    const index = @backingInt(node);
    const tape = ui.tape;
    if (tape.targetOf(index)) |target| {
        tape.targets.items[target].flags.tab_group = true;
        return;
    }
    var target: Tape.Target = .init(index, .{});
    target.flags.tab_group = true;
    // A body most often makes a group as soon as it opens it, before any
    // element inside it has a target.
    const at = std.sort.lowerBound(Tape.Target, tape.targets.items, index, orderTarget);
    tape.targets.insert(ui.core.gpa, at, target) catch |err| {
        ui.err = err;
    };
}

fn orderTarget(node: u32, target: Tape.Target) std.math.Order {
    return std.math.order(node, target.node);
}

/// Whether the event this body runs for is the keyboard's focus moving
/// onto `node`, from a press, a key, a body's `focus` or a tool that reads
/// the window. A body that asks this, or `wasBlurred`, runs in an event
/// pass of its own when the focus moves onto or off an element of its
/// view, and a body that asks neither runs no more for a move. False
/// whenever the body runs to render.
pub fn wasFocused(ui: *Ui, node: Node) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .focus_move = true });
    if (ui.mode != .event) return false;
    return switch (ui.core.delivery.?) {
        .focus => |moved| if (moved.to) |to| to == ui.keyOf(node) else false,
        else => false,
    };
}

/// Whether the event this body runs for is the keyboard's focus moving off
/// `node`, to another element or to none. It runs as `wasFocused` does.
pub fn wasBlurred(ui: *Ui, node: Node) bool {
    if (ui.err != null) return false;
    ui.watch(.{ .focus_move = true });
    if (ui.mode != .event) return false;
    return switch (ui.core.delivery.?) {
        .focus => |moved| if (moved.from) |from| from == ui.keyOf(node) else false,
        else => false,
    };
}

/// Whether the window has the keyboard's focus, as the platform last said:
/// whether it is the window its user works in. A window whose platform
/// never says counts as focused. A body that asks this runs again when the
/// window takes the focus or loses it, and when the modifiers held change,
/// which share its bit in `view.Watches`. The element that has the focus
/// inside the window keeps it either way.
pub fn isWindowFocused(ui: *Ui) bool {
    ui.watchWindow(.{ .window = true });
    return ui.core.accessible.is_window_focused;
}

/// Whether the event this body runs for is the release of `key` while
/// `node` has the focus. A body that asks this, or `releasedKey`, runs in
/// an event pass of its own for each release while an element of its view
/// has the focus, and a body that asks neither runs for none. False
/// whenever the body runs to render.
pub fn wasKeyReleased(ui: *Ui, node: Node, key: input.Key) bool {
    const released = ui.releasedKey(node) orelse return false;
    return released.key == key;
}

/// The key that went up while `node` had the focus, with the modifiers
/// held as it went up. Null for any other event, and whenever the body runs
/// to render. It runs as `wasKeyReleased` does.
pub fn releasedKey(ui: *Ui, node: Node) ?input.Keystroke {
    if (ui.err != null) return null;
    ui.watch(.{ .key_release = true });
    if (ui.mode != .event) return null;
    return switch (ui.core.delivery.?) {
        .release => |released| if (released.target == ui.keyOf(node)) released.keystroke else null,
        else => null,
    };
}

/// The modifier keys held now. A body that asks this runs again when they
/// change, and when the window takes the keyboard's focus or loses it,
/// which shares their bit in `view.Watches`. A body that asks neither runs
/// for no change of them.
pub fn modifiers(ui: *Ui) input.Mods {
    ui.watchWindow(.{ .window = true });
    return ui.core.modifiers;
}

/// Where the pointer is, and the modifier keys held. A body that reads it
/// to render does not run again when the pointer moves, which would run it
/// for every move: it reads the pointer where an input query answered, as
/// in a click, or asks `isHovered` or `modifiers` to run again when those
/// change.
pub fn pointer(ui: *const Ui) Pointer.Status {
    return .{ .position = ui.core.pointer.position, .mods = ui.core.modifiers };
}

/// The key of `node`, which the running body declared.
fn keyOf(ui: *const Ui, node: Node) Tape.Key {
    return ui.nodes.items(.key)[@backingInt(node)];
}

/// Notes what the running body asked about, so that a change of it runs
/// the body again. Only a body that renders has anything to show for it.
fn watch(ui: *Ui, what: view.Watches) void {
    if (ui.mode != .render) return;
    const watches = &ui.core.views.items(.watches)[ui.current];
    watches.* = watches.with(what);
}

/// Notes what the running body asked about the whole window, as `watch`
/// does, and that a change of it must look for the bodies that asked.
fn watchWindow(ui: *Ui, what: view.Watches) void {
    if (ui.mode != .render) return;
    ui.watch(what);
    ui.core.window_watches = ui.core.window_watches.with(what);
}

const Appended = struct { index: u32, key: Tape.Key };

/// Appends an element of `kind` that `declared` lays out, with the side
/// records its box asks for. A box's payload is the `hit.Handle` of its box,
/// and every other kind's is `payload`, so that its column is written once.
inline fn append(ui: *Ui, kind: Tape.Kind, declared: style.Box, payload: u32) Allocator.Error!Appended {
    if (ui.err) |err| return err;
    const box = looks.resolveDeclared(declared);
    const core = ui.core;
    if (ui.nodes.len == ui.nodes.capacity) try ui.reserveNode();

    const index: u32 = @intCast(ui.nodes.len);
    var parent = index;
    var parent_key = ui.key;
    var ordinal: u32 = 0;
    if (core.open.items.len > ui.base) {
        const innermost = &core.open.items[core.open.items.len - 1];
        parent = innermost.node;
        parent_key = innermost.key;
        ordinal = innermost.children;
        innermost.children += 1;
    } else {
        assert(index == 0);
    }

    const key = Tape.hashKey(parent_key, box.id, ordinal);
    // Written by `setRow` from a copy of `ui.nodes`. A store into a column
    // could alias `ui.nodes`, so writing through it would read the
    // column's pointer and test the capacity again for each field. Calling
    // `MultiArrayList.Slice.set` on a copy, which takes it by pointer, cost
    // more instructions and cycles in the benchmark than `setRow`.
    assert(ui.nodes.len < ui.nodes.capacity);
    ui.nodes.len += 1;
    setRow(ui.nodes, index, .{
        .kind = kind,
        .parent = parent,
        .end = index + 1,
        .key = key,
        .layout = .{
            .direction = box.direction,
            .align_main = box.align_main,
            .align_cross = box.align_cross,
            .width = box.width,
            .height = box.height,
            .padding = box.insets(),
            .gap = box.gap,
            .scroll = box.scroll,
        },
        .paint = .{
            .background = box.background,
            .border_color = box.border.color,
            .border_widths = box.border.widths,
            .radius = box.radius,
        },
        .payload = if (kind == .box) @backingInt(hit.Handle.init(box)) else payload,
        .rect = undefined,
    });
    if (stale_views.is_compiled and ui.mode == .event) try stale_views.noteBox(core, ui.depth - 1, index, box);
    if (box.isTarget()) {
        var target: Tape.Target = .init(index, box);
        // A slot's payload is its view, not a `hit.Handle`.
        if (kind != .box) target.flags.handle = false;
        try ui.appendTarget(target);
    }
    if (box.isSelectable()) try ui.appendSelectable(index, box.tag, box.classes, box.attributes, box.states);
    // A text and an icon put no fields over a box.
    if (kind == .box or kind == .slot) if (!box.attached.eql(.empty)) try ui.appendAttached(index, box.attached);
    if (box.isClip()) try ui.appendClip(index, key, box.scroll);
    if (box.hasDecor()) try ui.appendDecor(.init(index, box));
    if (box.hasRareLayout()) try ui.appendRareLayout(.init(index, box), box.lengths);
    if (box.isGrid()) try ui.appendGrid(.init(index, box));
    if (box.hasTransform()) try ui.appendTransform(.init(index, box));
    if (box.isPositioned()) try ui.appendPosition(.init(index, box), box.dismiss, box.autofocus);
    return .{ .index = index, .key = key };
}

/// Keeps which fields an element put over its box with `style.Box.with`.
/// Out of line for the reason `appendTarget` is.
noinline fn appendAttached(ui: *Ui, index: u32, fields: style.Box.Attached) Allocator.Error!void {
    // Only a sheet reads it, and an event pass restyles nothing.
    if (ui.mode == .event) return;
    try ui.tape.declareAttached(ui.core.gpa, index, fields);
}

/// Keeps an element's rare layout record, with what its lengths hold
/// past their fields. Out of line for the reason `appendTarget` is.
noinline fn appendRareLayout(ui: *Ui, flexbox: Tape.RareLayout, lengths: ?*const style.Lengths) Allocator.Error!void {
    // An event pass lays nothing out.
    if (ui.mode == .event) return;
    try ui.tape.appendRareLayout(ui.core.gpa, flexbox, lengths);
}

/// Keeps what an element declared of CSS grid. Out of line for the reason
/// `appendTarget` is.
noinline fn appendGrid(ui: *Ui, record: Tape.Grid) Allocator.Error!void {
    // An event pass lays nothing out.
    if (ui.mode == .event) return;
    try ui.tape.appendGrid(ui.core.gpa, record);
}

/// Keeps what an element declares of CSS's shared 3D space. Out of line for
/// the reason `appendTarget` is.
noinline fn appendTransform(ui: *Ui, transform: Tape.Transform) Allocator.Error!void {
    // An event pass paints nothing.
    if (ui.mode == .event) return;
    try ui.tape.appendTransform(ui.core.gpa, transform);
    if (transform.transition != null or transform.animation != null) try animation.declare(ui.core, ui.tape, ui.current, transform);
}

/// Keeps what an element declares of positioning and stacking, and tells
/// the window's top layer of an anchored element, which `dismiss` and
/// `takes_focus`, its box's `autofocus`, are for. Out of line for the
/// reason `appendTarget` is.
noinline fn appendPosition(ui: *Ui, record: Tape.Position, dismiss: style.Dismiss, takes_focus: bool) Allocator.Error!void {
    // An event pass lays nothing out and paints nothing.
    if (ui.mode == .event) return;
    try ui.tape.appendPosition(ui.core.gpa, record);
    if (record.position != .anchored) return;
    try Layer.declare(ui.core, ui.current, record.node, dismiss, takes_focus);
    // A modal dialog and its backdrop are no popover.
    if (!record.position.anchored.is_fixed) try ui.tape.declarePopoverOpen(ui.core.gpa, record.node);
}

/// Keeps the shadow, the gradient and the opacity of an element. Out of
/// line for the reason `appendTarget` is.
noinline fn appendDecor(ui: *Ui, decor: Tape.Decor) Allocator.Error!void {
    // An event pass paints nothing.
    if (ui.mode == .event) return;
    try ui.tape.decors.append(ui.core.gpa, decor);
    if (decor.effect.backgrounds.len != 0 or decor.effect.images != null) {
        try layers.waitForPictures(&ui.core.scene.images, ui.core.gpa, ui.core.io, ui.core.wake, decor.effect, ui.core.views.items(.key)[ui.current]);
    }
}

/// Keeps what an element declared past layout and paint. Out of line, so
/// that `open` stays small where it is inlined: few elements come here.
noinline fn appendTarget(ui: *Ui, target: Tape.Target) Allocator.Error!void {
    // An event pass tests nothing against what its bodies declare.
    if (ui.mode == .event) return;
    try ui.tape.targets.append(ui.core.gpa, target);
}

/// Keeps the clip of the element at `index`. Out of line for the reason
/// `appendTarget` is.
noinline fn appendClip(ui: *Ui, index: u32, key: Tape.Key, scroll_axes: style.Scroll) Allocator.Error!void {
    // A slot's content is a view, whose size its parent's layout does not
    // know, so a slot clips and does not scroll.
    assert(ui.nodes.items(.kind)[index] != .slot or scroll_axes == .none);
    if (ui.mode == .event) return;
    const tape = ui.tape;
    try tape.clips.ensureUnusedCapacity(ui.core.gpa, 1);
    // The innermost clip around the element is that of its nearest
    // ancestor that clips. Every ancestor is open, and declared before it.
    const parents = ui.nodes.items(.parent);
    var parent: u32 = Tape.Clip.none;
    var at = parents[index];
    while (at != index) {
        if (tape.clipOf(at)) |clip| {
            parent = clip;
            break;
        }
        if (parents[at] == at) break;
        at = parents[at];
    }
    tape.appendClipAssumeCapacity(index, key, parent, scroll_axes);
}

/// Keeps what the element at `index` declared for selectors to read. Out of
/// line for the reason `appendTarget` is.
noinline fn appendSelectable(
    ui: *Ui,
    index: u32,
    tag: Tape.Tag,
    classes: []const Tape.Class,
    attributes: []const style.Attribute,
    states: Tape.Selectable.States,
) Allocator.Error!void {
    // An event pass matches no selector against what its bodies declare.
    if (ui.mode == .event) return;
    try ui.tape.appendSelectable(ui.core.gpa, index, tag, classes, attributes, states);
    if (ui.generates != .no) try ui.generate(index);
}

/// Declares the boxes that the sheet's `::before`, `::after` and
/// `::marker` may give the box at `index`, which declared something
/// selectors read, as `Generated.plan` finds them: the marker and the
/// `::before` box now, as its first children, and the `::after` box once
/// the box has closed, as its last (css-pseudo-4 §3 and §4.1). The cascade
/// gives each its style and its text, and `display: none` where no rule
/// gives it a `content` that makes a box, or where the box is no list item.
noinline fn generate(ui: *Ui, index: u32) Allocator.Error!void {
    if (ui.generates == .unknown) {
        const has_boxes = if (ui.core.styles) |styles| styles.makesBoxes() else false;
        ui.generates = if (has_boxes) .yes else .no;
        if (!has_boxes) return;
    }
    // A slot's content is a view.
    if (ui.nodes.items(.kind)[index] != .box or ui.is_replaced) return;
    const styles = ui.core.styles.?;
    const plan = styles.generated.plan(&styles.rules.index, ui.tape.declaredBy(index));
    if (plan.marker) |marker| {
        if (ui.defers_before) {
            ui.deferred_marker = marker;
        } else {
            try ui.appendGenerated(index, .marker, marker);
        }
    }
    if (plan.before) |before| {
        if (ui.defers_before) {
            ui.deferred_before = before;
        } else {
            try ui.appendGenerated(index, .before, before);
        }
    }
    var after = plan.after orelse return;
    if (!ui.has_afters) styles.afters.clearRetainingCapacity();
    ui.has_afters = true;
    try styles.afters.ensureUnusedCapacity(ui.core.gpa, 1);
    // The box's text takes its record and its bytes now. Put in when the
    // box is, they would go in during the append of what follows the
    // element, which may be a text that took its own index and wrote its
    // bytes already.
    if (after.text) |text| after.record = try ui.appendGeneratedText(text);
    styles.afters.appendAssumeCapacity(.{
        .view = ui.current,
        .node = index,
        .depth = @intCast(ui.core.open.items.len),
        .box = after,
    });
    ui.awaitAfters(0);
}

/// Makes the next append of the running body go out of line, through
/// `reserveNode`, while one of its elements waits for its `::after` box:
/// the columns claim room for `extra` more elements than they hold. So
/// `close` and the append of every element that waits for nothing do what
/// they did before the sheet made a box, as `std.Io.Writer.writeByte`
/// fills its buffer and calls `drain` only when it is full.
fn awaitAfters(ui: *Ui, extra: u32) void {
    const afters = ui.core.styles.?.afters.items;
    if (afters.len == 0 or afters[afters.len - 1].view != ui.current) return;
    ui.nodes.capacity = ui.nodes.len + extra;
}

/// Appends the `::after` box of each element of the running body that has
/// closed since `generate` planned it, innermost first, as the element's
/// last child. The element, and each one around it that closed with
/// nothing after it, then ends after the box.
noinline fn closeAfters(ui: *Ui) Allocator.Error!void {
    const core = ui.core;
    const afters = &core.styles.?.afters;
    while (afters.getLastOrNull()) |last| {
        if (last.view != ui.current) return;
        const opened = core.open.items;
        if (opened.len > last.depth and opened[last.depth].node == last.node) return;
        afters.items.len -= 1;
        const at: u32 = @intCast(ui.nodes.len);
        try ui.appendGenerated(last.node, .after, last.box);
        const ends = ui.nodes.items(.end);
        const parents = ui.nodes.items(.parent);
        var node = last.node;
        while (ends[node] == at) : (node = parents[node]) {
            ends[node] = @intCast(ui.nodes.len);
            if (parents[node] == node) break;
        }
    }
}

/// Appends the box `which` of the element at `parent`, with a text child
/// that holds `box.text` where it has one. The two take what an element
/// that sets nothing declares, as `style.Box` and `style.Text` default.
fn appendGenerated(ui: *Ui, parent: u32, which: Tape.Generated, box: Generated.Plan.Box) Allocator.Error!void {
    const gpa = ui.core.gpa;
    const tape = ui.tape;
    tape.nodes.len = ui.nodes.len;
    try tape.nodes.ensureUnusedCapacity(gpa, 2);
    ui.nodes = tape.nodes.slice();
    const key = Tape.generatedKey(ui.nodes.items(.key)[parent], which);
    const index: u32 = @intCast(ui.nodes.len);
    ui.nodes.len += 1;
    ui.nodes.set(index, defaultElement(.box, parent, index, key));
    const text = box.text orelse return;
    const record = if (box.record != Generated.Plan.Box.no_record) box.record else try ui.appendGeneratedText(text);
    const child = index + 1;
    ui.nodes.len += 1;
    ui.nodes.set(child, defaultElement(.text, index, child, Tape.hashKey(key, .none, 0)));
    ui.nodes.items(.payload)[child] = record;
    ui.nodes.items(.end)[index] = child + 1;
}

/// Puts in the record and the bytes of the text child of a generated box,
/// which holds `text` and takes what an element that sets nothing
/// declares, and returns the record's index.
fn appendGeneratedText(ui: *Ui, text: []const u8) Allocator.Error!u32 {
    const gpa = ui.core.gpa;
    const tape = ui.tape;
    try tape.texts.ensureUnusedCapacity(gpa, 1);
    const start: u32 = @intCast(tape.bytes.items.len);
    try tape.bytes.appendSlice(gpa, text);
    const outer: style.Inherited.Resolved = if (ui.scope_depth != 0) ui.textStyle() else .{};
    const look: style.Text = .{};
    return tape.appendTextAssumeCapacity(.{
        .start = start,
        .len = @intCast(text.len),
        .font = outer.font,
        .size = outer.size,
        .line_height = outer.line_height,
        .color = outer.color,
        .color_source = if (ui.scope_depth != 0) ui.color_source else 0,
        .own = .of(look.inherited()),
        .wrap = look.wrap,
        .overflow = look.overflow,
        .max_lines = look.max_lines,
    });
}

/// The columns of an element of `kind` at `index`, inside `parent`, that
/// declares what `style.Box` defaults.
fn defaultElement(kind: Tape.Kind, parent: u32, index: u32, key: Tape.Key) Tape.Element {
    const box: style.Box = .{};
    return .{
        .kind = kind,
        .parent = parent,
        .end = index + 1,
        .key = key,
        .layout = .{
            .direction = box.direction,
            .align_main = box.align_main,
            .align_cross = box.align_cross,
            .width = box.width,
            .height = box.height,
            .padding = box.insets(),
            .gap = box.gap,
            .scroll = box.scroll,
        },
        .paint = .{
            .background = box.background,
            .border_color = box.border.color,
            .border_widths = box.border.widths,
            .radius = box.radius,
        },
        .payload = if (kind == .box) @backingInt(hit.Handle.init(box)) else 0,
        .rect = undefined,
    };
}

/// Makes room in the tape for one more element, and puts in first the
/// `::after` boxes of the elements that closed since `awaitAfters` sent the
/// appends here.
fn reserveNode(ui: *Ui) Allocator.Error!void {
    @branchHint(.cold);
    if (ui.generates == .yes) try ui.closeAfters();
    const nodes = &ui.tape.nodes;
    nodes.len = ui.nodes.len;
    try nodes.ensureUnusedCapacity(ui.core.gpa, 1);
    ui.nodes = nodes.slice();
    if (ui.generates == .yes) ui.awaitAfters(1);
}

/// Writes `element` into row `index` of `nodes` column by column with
/// `items`, as `MultiArrayList.Slice.set` writes it, from a slice taken by
/// value. It is an ordinary function, as `set` is, so that its loop counts
/// against the branch quota once and not in each body that declares an
/// element, which inlines `append`.
fn setRow(nodes: std.MultiArrayList(Tape.Element).Slice, index: u32, element: Tape.Element) void {
    inline for (@typeInfo(Tape.Element).@"struct".field_names, 0..) |name, i| {
        nodes.items(@fromBackingInt(i))[index] = @field(element, name);
    }
}

/// Makes room for one more open element.
fn reserveOpen(ui: *Ui) Allocator.Error!void {
    @branchHint(.cold);
    if (ui.err) |err| return err;
    try ui.core.open.ensureUnusedCapacity(ui.core.gpa, 1);
}

/// Keeps the first failure and returns a node for the caller to hand back.
/// `close` ignores every node once a failure is kept.
fn fail(ui: *Ui, err: Allocator.Error) Node {
    if (ui.err == null) ui.err = err;
    return .root;
}

/// Fails a mount whose body failed with `err` after `mount` kept the hash
/// of its new props. A body that ran for new props was not marked, so it is
/// marked here, or the next frame would skip it. A failed `run` leaves
/// `ui.current` at the view it ran or at a view under it whose body failed,
/// and marking that view marks every view above it.
///
/// Here and not in `run`, so that `run` holds no call, as `beginRender` of
/// Window.zig needs: in `run`, the mark cost a frame of the benchmark's
/// table past 32 instructions inline and 11 out of line. It takes no view,
/// since keeping the view's index for it cost a frame of the sheet's class
/// scene an instruction.
fn failMount(ui: *Ui, err: Allocator.Error) Node {
    @branchHint(.cold);
    ui.core.invalidate(ui.current);
    return ui.fail(err);
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const TestWindow = @import("testing.zig").Window;
const Point = geometry.Point;
const Rect = geometry.Rect;

/// A bar 20 high over a virtual list that takes the rest of a window 200 by
/// 120: rows 20 high, each a view of five focusable cells, so five rows show
/// at a time.
const Sheet = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        count: usize = 100_000,
        overscan: u32 = 4,
        /// Times the sheet's body ran, to render and for events.
        runs: u32 = 0,
        /// Times the first rows' bodies ran.
        row_runs: [32]u32 = @splat(0),
        selected: ?usize = null,
        /// The row the body brings into view while it renders.
        jump: ?usize = null,
        /// The row a click on the bar brings into view.
        bar_row: usize = 0,
        /// The list's padding on every side.
        padding: f32 = 0,
        /// The width of the list's border on every side.
        border: f32 = 0,
    };

    pub fn render(_: *Sheet, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const bar = ui.open(.{ .id = .named("bar"), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true });
        const top = ui.wasClicked(bar);
        ui.close(bar);
        const list = ui.scrollList(.named("rows"), .{
            .count = state.count,
            .row_height = 20,
            .overscan = state.overscan,
            .box = .{ .width = .fill, .height = .fill, .padding = .all(state.padding), .border = .{ .widths = .all(state.border) } },
        });
        defer ui.close(list.node);
        if (state.jump) |row| ui.scrollToRow(list, row);
        if (top) ui.scrollToRow(list, state.bar_row);
        for (list.first..list.end) |i| {
            const slot = ui.mount(Line, .{ .state = state, .row = @intCast(i), .selected = state.selected == i }, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = list.row_height }, .clickable = true });
            if (ui.wasClicked(slot)) state.selected = i;
        }
    }

    const Line = struct {
        pub const Props = struct { state: *State, row: u32, selected: bool };

        pub fn render(_: *Line, ui: *Ui, props: Line.Props) !void {
            if (props.row < props.state.row_runs.len) props.state.row_runs[props.row] += 1;
            const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 2 });
            defer ui.close(row);
            for (0..5) |cell| {
                const color: geometry.Color = .rgb(@intCast(((props.row * 5) + cell) & 0xffffff));
                ui.close(ui.open(.{ .id = cellId(cell), .width = .fill, .height = .fill, .background = color, .focusable = true, .focus = .{ .border_color = .rgb(0xffffff) } }));
            }
        }
    };

    fn cellId(cell: usize) Tape.Id {
        return .index((1 << 32) | cell);
    }
};

const rows_target: Harness.Target = .{ .id = .named("rows") };

fn openSheet(harness: *Harness, state: *Sheet.State) !*Harness.Driver {
    return harness.openWindow(Sheet, .{ .state = state }, .{ .size = .{ .w = 200, .h = 120 } });
}

/// The rows the sheet's list declared, from the root view's tape: the
/// slots after the root, the bar, the list and the element that stands for
/// the rows before the first.
fn declaredRows(driver: *const Harness.Driver) !Tape.List.Rows {
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const list = tape.clips.items[0].list.?;
    try testing.expectEqual(4 + list.rows.end - list.rows.first, tape.nodes.len);
    try testing.expectEqual(1 + list.rows.end - list.rows.first, core.by_key.count());
    return list.rows;
}

/// How many times the segment of the sheet's row `row` was painted.
fn rowGeneration(sheet: *Harness.Driver, row: usize) u32 {
    const core = &sheet.window.core;
    const index = core.by_key.get(Tape.hashKey(core.tapeOf(Core.root).nodes.items(.key)[2], .index(row), 0)).?;
    return core.scene.segments.items[core.views.items(.segment)[index]].generation;
}

test "a list of 100,000 rows declares the rows that show and its margin, and its content holds every row" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    // The first frame guesses that the list is as tall as the window, 120,
    // so six rows show, and five more go below them: one for the focus to
    // move to and the overscan of four.
    try testing.expectEqual(Tape.List.Rows{ .first = 0, .end = 11 }, try declaredRows(sheet));
    try testing.expectEqual(Rect{ .y = 20, .w = 200, .h = 100 }, (try sheet.find(rows_target)).rect);
    try testing.expectEqual(Rect{ .y = 40, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(1) })).rect);
    const clip = sheet.window.core.tapeOf(Core.root).clips.items[0];
    try testing.expectEqual(2_000_000, clip.content.h);

    try sheet.scroll(rows_target, .{ .y = 1e9 });
    try testing.expectEqual(Point{ .y = 2_000_000 - 100 }, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Tape.List.Rows{ .first = 99_990, .end = 100_000 }, try declaredRows(sheet));
    try testing.expectEqual(Rect{ .y = 100, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(99_999) })).rect);
}

test "a scroll inside the margin runs no body, and one past it runs the list's view once" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    try testing.expectEqual(1, state.runs);

    // Two rows down, rows 2 to 6 show and row 7 is past the edge, all
    // declared.
    try sheet.scroll(rows_target, .{ .y = 40 });
    try testing.expectEqual(0, sheet.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, sheet.lastFrame().stats.layouts);
    try testing.expectEqual(1, state.runs);
    try testing.expectEqual(Tape.List.Rows{ .first = 0, .end = 11 }, try declaredRows(sheet));
    try testing.expectEqual(Rect{ .y = 20, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(2) })).rect);

    var generations: [11]u32 = undefined;
    for (&generations, 0..) |*generation, row| generation.* = rowGeneration(sheet, row);

    // At 140, rows 7 to 11 show, and the list declares 2 to 16 around them.
    try sheet.scroll(rows_target, .{ .y = 100 });
    try testing.expectEqual(2, state.runs);
    try testing.expectEqual(Tape.List.Rows{ .first = 2, .end = 17 }, try declaredRows(sheet));
    // The sheet ran, and so did the six rows that came in. The rows that
    // stayed ran no body and kept what they painted.
    try testing.expectEqual(7, sheet.lastFrame().stats.views_rendered);
    for (state.row_runs[2..11]) |runs| try testing.expectEqual(1, runs);
    for (state.row_runs[11..17]) |runs| try testing.expectEqual(1, runs);
    for (2..11) |row| try testing.expectEqual(generations[row], rowGeneration(sheet, row));
    try testing.expectEqual(Rect{ .y = 20, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(7) })).rect);
    try testing.expectError(error.TargetNotFound, sheet.find(.{ .id = .index(1) }));
}

test "a warm frame allocates nothing, whether the scroll stays inside the margin or leaves it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    // Scrolls of two rows stay inside the margin twice, and the third
    // leaves it and moves six rows in and six out. The first six scrolls
    // grow what the window keeps for that.
    for (0..6) |_| try sheet.scroll(rows_target, .{ .y = 40 });
    var inside: u32 = 0;
    var past: u32 = 0;
    for (0..30) |_| {
        const runs = state.runs;
        try sheet.scroll(rows_target, .{ .y = 40 });
        try testing.expectEqual(1, sheet.lastFrame().frames);
        try testing.expectEqual(0, sheet.lastFrame().allocations);
        if (state.runs == runs) inside += 1 else past += 1;
    }
    try testing.expectEqual(20, inside);
    try testing.expectEqual(10, past);
}

test "a click on a row far down the list reaches the body that declared it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    try sheet.scroll(rows_target, .{ .y = 1_000_010 });
    try sheet.click(.{ .id = .index(50_003) });
    try testing.expectEqual(50_003, state.selected);
    // The click ran the sheet, which declared the rows it showed, and only
    // the two rows whose props changed ran.
    try testing.expectEqual(1, sheet.lastFrame().stats.event_views);
    try testing.expectEqual(2, sheet.lastFrame().stats.views_rendered);
}

test "a list that grows taller declares the rows it now shows in the same frame" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    try sheet.act(&.{.{ .resize = .{ .size = .{ .w = 200, .h = 400 }, .scale = 1 } }});
    try testing.expectEqual(1, sheet.lastFrame().frames);
    // Rows 0 to 18 show in 380.
    try testing.expectEqual(Tape.List.Rows{ .first = 0, .end = 24 }, try declaredRows(sheet));
    try testing.expectEqual(2, state.runs);
}

test "a list that loses rows declares only the rows that remain" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    try sheet.scroll(rows_target, .{ .y = 1e9 });
    state.count = 3;
    sheet.window.invalidate();
    try sheet.settle();
    try testing.expectEqual(Tape.List.Rows{ .first = 0, .end = 3 }, try declaredRows(sheet));
    try testing.expectEqual(Point{}, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Rect{ .y = 60, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(2) })).rect);
}

/// The cell of the sheet that has the focus after `presses` presses of Tab
/// from none: rows of five cells, in order.
fn expectFocusAfter(sheet: *Harness.Driver, presses: usize) !void {
    const target: Harness.Target = .{ .id = Sheet.cellId((presses - 1) % 5), .in = .index((presses - 1) / 5) };
    try testing.expect(try sheet.isFocused(target));
    const rect = (try sheet.find(target)).rect;
    try testing.expect(rect.y >= 20 and rect.y + rect.h <= 120);
}

test "tabbing through the cells past the bottom edge scrolls the list to keep the focus in view" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{};
    const sheet = try openSheet(&harness, &state);
    var presses: usize = 0;
    while (presses < 200) {
        try sheet.key("tab");
        presses += 1;
        try expectFocusAfter(sheet, presses);
    }
    // The fortieth row is the last that shows.
    try testing.expectEqual(Point{ .y = (40 * 20) - 100 }, try sheet.scrollOffset(rows_target));
    // Each time the focus reached the last row but one declared, the list
    // declared five rows more: at rows 10, 15 and so on to 35.
    try testing.expectEqual(Tape.List.Rows{ .first = 26, .end = 41 }, try declaredRows(sheet));

    while (presses > 1) {
        try sheet.key("shift+tab");
        presses -= 1;
        try expectFocusAfter(sheet, presses);
    }
    try testing.expectEqual(Point{}, try sheet.scrollOffset(rows_target));
}

test "a body brings a row into view by its index, while it renders and when it reacts to a click" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{ .jump = 70_000 };
    const sheet = try openSheet(&harness, &state);
    // No frame had measured the list, so the row went to the top.
    try testing.expectEqual(Point{ .y = 70_000 * 20 }, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Rect{ .y = 20, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(70_000) })).rect);

    // This row comes up from below, so it shows at the bottom.
    state.jump = 70_010;
    sheet.window.invalidate();
    try sheet.settle();
    try testing.expectEqual(Point{ .y = (70_011 * 20) - 100 }, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Rect{ .y = 100, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(70_010) })).rect);
    try testing.expectEqual(1, sheet.lastFrame().frames);

    state.jump = null;
    state.bar_row = 30;
    try sheet.click(.{ .id = .named("bar") });
    // The row comes down from above, so it shows at the top.
    try testing.expectEqual(Point{ .y = 30 * 20 }, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Rect{ .y = 20, .w = 200, .h = 20 }, (try sheet.find(.{ .id = .index(30) })).rect);
    try testing.expectEqual(Tape.List.Rows{ .first = 25, .end = 40 }, try declaredRows(sheet));
}

test "bringing the first or the last row into view shows the list's padding with it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{ .padding = 6 };
    const sheet = try openSheet(&harness, &state);
    state.bar_row = 100_000 - 1;
    try sheet.click(.{ .id = .named("bar") });
    // Every row and the padding above and below them, less the list.
    try testing.expectEqual(Point{ .y = 2_000_012 - 100 }, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Rect{ .x = 6, .y = 94, .w = 188, .h = 20 }, (try sheet.find(.{ .id = .index(99_999) })).rect);

    state.bar_row = 0;
    try sheet.click(.{ .id = .named("bar") });
    try testing.expectEqual(Point{}, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(Rect{ .x = 6, .y = 26, .w = 188, .h = 20 }, (try sheet.find(.{ .id = .index(0) })).rect);

    // A row in the middle comes up to the bottom edge, past the padding.
    state.bar_row = 10;
    try sheet.click(.{ .id = .named("bar") });
    try testing.expectEqual(Point{ .y = 6 + 220 - 100 }, try sheet.scrollOffset(rows_target));
}

test "a list with a border scrolls to the padding under its last row and no further" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Sheet.State = .{ .padding = 6, .border = 3 };
    const sheet = try openSheet(&harness, &state);
    // The list's clip runs from 23 to 117, inside the border, and the first
    // row starts 6 below its top.
    try testing.expectEqual(Rect{ .x = 9, .y = 29, .w = 182, .h = 20 }, (try sheet.find(.{ .id = .index(0) })).rect);

    // The content holds the padding, every row and the padding again, so
    // the last row ends 6 above the clip's bottom.
    const last: Rect = .{ .x = 9, .y = 117 - 6 - 20, .w = 182, .h = 20 };
    try sheet.scroll(rows_target, .{ .y = 1e9 });
    try testing.expectEqual(Point{ .y = 6 + 2_000_000 + 6 - 94 }, try sheet.scrollOffset(rows_target));
    try testing.expectEqual(last, (try sheet.find(.{ .id = .index(99_999) })).rect);
    try sheet.scroll(rows_target, .{ .y = 40 });
    try testing.expectEqual(last, (try sheet.find(.{ .id = .index(99_999) })).rect);

    // Bringing the last row into view from the top stops at the same place.
    try sheet.scroll(rows_target, .{ .y = -1e9 });
    try testing.expectEqual(Point{}, try sheet.scrollOffset(rows_target));
    state.bar_row = 100_000 - 1;
    try sheet.click(.{ .id = .named("bar") });
    try testing.expectEqual(last, (try sheet.find(.{ .id = .index(99_999) })).rect);
}

/// Ten focusable boxes 30 high in a scroll container 100 high, under a
/// focusable bar.
const Column = struct {
    pub const Props = struct {};

    pub fn render(_: *Column, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .id = .named("bar"), .width = .fill, .height = .{ .fixed = 20 }, .focusable = true }));
        const list = ui.scroll(.{ .id = .named("column"), .width = .fill, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .focusable = true }));
    }
};

test "moving the focus into a scroll container scrolls the focused element into view" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const column = try harness.openWindow(Column, .{}, .{ .size = .{ .w = 100, .h = 200 } });
    const target: Harness.Target = .{ .id = .named("column") };
    // The bar, then boxes 0 to 3, the last of which shows to 120 of 100.
    for (0..5) |_| try column.key("tab");
    try testing.expect(try column.isFocused(.{ .id = .index(3) }));
    try testing.expectEqual(Point{ .y = 20 }, try column.scrollOffset(target));
    try testing.expectEqual(0, column.lastFrame().stats.views_rendered);
    // Back to the bar, which is outside the container, and then the last
    // box, which wraps around.
    for (0..4) |_| try column.key("shift+tab");
    try testing.expectEqual(Point{}, try column.scrollOffset(target));
    try column.key("shift+tab");
    try testing.expect(try column.isFocused(.{ .id = .index(9) }));
    try testing.expectEqual(Point{ .y = 200 }, try column.scrollOffset(target));
}

test "an element whose only paint past its box is a further shadow paints it under its background" {
    const Lone = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
            defer ui.close(page);
            ui.close(ui.open(.{
                .width = .{ .fixed = 40 },
                .height = .{ .fixed = 30 },
                .background = .rgb(0x808080),
                .more_shadows = comptime &.{ .list = &.{.{ .offset = .{ .x = 3 }, .color = .rgb(0x0000ff) }} },
            }));
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Lone, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const Record = @import("scene.zig").Record;
    var shadow: Record = .shadow(.{ .rect = .{ .x = 13, .y = 10, .w = 40, .h = 30 }, .color = .rgb(0x0000ff) });
    shadow.padding = Record.later_flag;
    try testing.expectEqualSlices(Record, &.{ shadow, .quad(.{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 30 }, .background = .rgb(0x808080) }) }, records);
}
