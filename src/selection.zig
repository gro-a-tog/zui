//! The text a person selects in a window: a drag across texts outside any
//! field, a double click for a word, a triple click for a paragraph, Shift
//! with a click, and the copy key. A selection runs across texts, views and
//! a `Ui.measuredList`'s rows in declaration order and runs no body. A copy
//! across rows a list no longer declares asks for them with `Ui.rowsToCopy`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const grapheme = @import("edit/grapheme.zig");
const word = @import("edit/word.zig");
const css_flows = @import("layout/flows.zig");
const css_fragments = @import("layout/fragments.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const css_position = @import("layout/position.zig");
const ruby = @import("layout/ruby.zig");
const accessibility = @import("accessibility.zig");
const input = @import("input.zig");
const scene = @import("scene.zig");
const Tape = @import("Tape.zig");
const caret = @import("text/caret.zig");
const text_element = @import("text/element.zig");
const typographic = @import("css/cascade/typographic.zig");
const Highlight = @import("selection/Highlight.zig");
const Inside = @import("selection/Inside.zig");
const nearest = @import("selection/nearest.zig");
const paint = @import("selection/paint.zig");
const pointed = @import("selection/pointed.zig");
const Writer = @import("selection/Writer.zig");
const Pointer = @import("Pointer.zig");
const Core = @import("Window.zig");
const style = @import("style.zig");
const visibility = @import("visibility.zig");
const WritingMode = style.WritingMode;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Color = geometry.Color;

pub const user_select = @import("selection/user_select.zig");
pub const UserSelect = user_select.UserSelect;

/// The key that names no element.
const no_key: Tape.Key = @fromBackingInt(0);

/// One end of a selection: a byte of what a text or a paragraph shows, or
/// the edge between two rows of a measured list.
pub const Position = struct {
    /// The key of the text's element, or of the paragraph's, or no key for the
    /// edge before `row`.
    element: Tape.Key,
    offset: u32,
    /// The measured list whose row holds the element, and the row, or no
    /// key for an element in no list.
    list: Tape.Key = no_key,
    row: u32 = 0,
};

/// A run of the rows of a measured list, as `Tape.List.Rows` names one.
pub const Rows = struct {
    first: u32,
    end: u32,
};

/// What a drag extends a selection by.
const Unit = enum { grapheme, word, block };

const Gesture = union(enum) {
    press: Press,
    drag: Point,
    release,
    copy: input.Selection,

    const Press = struct {
        at: Point,
        count: u32,
        is_extending: bool,
        /// What it found, or null where no text shows that a person can
        /// select.
        target: ?Target,
    };

    /// The text a press takes and the point in it, which a scroll or a body may
    /// move before the frame that finds the byte there.
    const Target = struct {
        element: Tape.Key,
        /// From the corner of its box, with no transform around it.
        at: Point,
        column: ?u32,
        /// Whether the press is on the box, and not beside it.
        is_inside: bool,
        /// Whether that selects the element around it that `all` keeps whole.
        is_whole: bool,
        contain: Tape.Key,
        list: Tape.Key,
        row: u32,

        fn of(core: *const Core, found: nearest.Found, point: Point) Target {
            const source = core.selection.sources.items[found.index];
            const is_inside = source.isUnder(core, point);
            return .{
                .element = source.key,
                .at = .{ .x = found.at.x - source.corner.x, .y = found.at.y - source.corner.y },
                .column = found.column,
                .is_inside = is_inside,
                .is_whole = is_inside and source.used == .all,
                .contain = source.contain,
                .list = source.list,
                .row = source.row,
            };
        }
    };
};

/// What `user-select` comes to for a text.
const Used = enum(u8) { text, none, all };

/// A text of the window that a selection can hold, where the last frame
/// drew it.
pub const Source = struct {
    view: u32,
    node: u32,
    key: Tape.Key,
    /// Where the corner of its box is drawn, in window coordinates.
    corner: Point,
    size: geometry.Size,
    /// The writing mode of its lines, in whose flow its rows are.
    mode: WritingMode,
    /// The part of the window that shows what is inside the clips around
    /// it, which is empty when they show none of it.
    visible: Rect,
    /// Whether a plane draws it, so that `corner` and `visible` are where it
    /// would be with no transform around it.
    is_turned: bool,
    used: Used,
    /// Where in the top layer it is, as `Context.layer` says.
    layer: u32,
    /// The element that declared `all` or `contain` around it, or no key.
    all: Tape.Key,
    contain: Tape.Key,
    list: Tape.Key,
    row: u32,
    /// Whether it is a picture that stands in no line, which counts as a text
    /// of one U+FFFC. A drag may end at it, and no press starts there.
    is_picture: bool = false,
    /// Whether some element on its lines may be hidden, as `shows` tells.
    may_hide: bool = false,
    /// Where it stands in the paragraph around it, for what is in a box there and
    /// for an annotation of ruby.
    inside: ?Inside = null,
    /// How many sources after it hold what is inside it, up to the last whose
    /// `inside` names it, or 0 for none.
    held: u32 = 0,

    pub fn box(source: Source) Rect {
        return .{ .x = source.corner.x, .y = source.corner.y, .w = source.size.w, .h = source.size.h };
    }

    /// Whether it is an annotation of ruby.
    pub fn isAnnotation(source: Source) bool {
        return if (source.inside) |inside| inside.kind == .annotation else false;
    }

    /// The part of `rect` that the clips around the text show, or for a text
    /// that a plane draws all of it.
    pub fn shownPart(source: Source, rect: Rect) Rect {
        return if (source.is_turned) rect else scene.intersect(source.visible, rect);
    }

    /// `point` of the window where the text is with no transform around it,
    /// or null where a plane would take it from behind the viewer.
    pub fn pointOf(source: Source, core: *const Core, point: Point) ?Point {
        if (!source.is_turned) return point;
        const local = hit.pointInElement(core, source.view, source.node, point) orelse return null;
        return .{ .x = source.corner.x + local.x, .y = source.corner.y + local.y };
    }

    /// Whether `point` of the window is on what shows of its box.
    fn isUnder(source: Source, core: *const Core, point: Point) bool {
        if (source.is_turned) return nearest.isUnder(core, source, point);
        return holds(source.shownPart(source.box()), point);
    }

    /// `point`, in window coordinates, in the flow of the lines, from the
    /// corner of the box where they start.
    pub fn flowPoint(source: Source, point: Point) Point {
        const local: Rect = .{ .x = point.x - source.corner.x, .y = point.y - source.corner.y, .w = 0, .h = 0 };
        const rect = source.mode.flowRect(local, source.mode.sizeOf(source.size));
        return .{ .x = rect.x, .y = rect.y };
    }

    /// Where `rect` of the flow of the lines shows, in window coordinates.
    pub fn shownRect(source: Source, rect: Rect) Rect {
        const local = source.mode.rectOf(rect, source.mode.sizeOf(source.size));
        return .{ .x = source.corner.x + local.x, .y = source.corner.y + local.y, .w = local.w, .h = local.h };
    }

    /// Whether element `n`, on the lines of the paragraph, shows. What is
    /// hidden is in no selection, as in every browser.
    pub fn shows(source: Source, core: *const Core, n: u32) bool {
        return !source.may_hide or !visibility.isHiddenIn(core, source.view, n);
    }

    /// How far a break moved the row between `top` and `bottom`, in the flow.
    pub fn rowMove(source: Source, core: *const Core, top: f32, bottom: f32) Point {
        return if (pieceOf(core, source, top, bottom)) |piece| piece.by else .{};
    }
};

/// A measured list of the window, and the rows its body declared.
const Listed = struct {
    key: Tape.Key,
    view: u32,
    rows: Tape.List.Rows,
    count: u32,
};

/// What a body declared with `Ui.styleUserSelect`.
const Declared = struct {
    value: UserSelect,
    view: u32,
    view_key: Tape.Key,
    /// The view's `renders` when its body declared it, so that a render
    /// that declares none forgets it, as `element_rect.Read` is forgotten.
    renders: u32,

    /// Whether the body still declares it.
    pub fn isLive(declared: Declared, core: *const Core) bool {
        const views = core.columns;
        return declared.view < views.len and core.by_key.get(declared.view_key) == declared.view and views.items(.renders)[declared.view] == declared.renders;
    }
};

/// The rows a copy waits for a body to give.
const Wanted = struct {
    list: Tape.Key,
    rows: Rows,
    target: ?input.Selection,
    /// Whether a frame has passed in which the list's body could answer.
    is_asked: bool = false,
};

/// What of an end's row the selection holds on either side of the end, as
/// it stood when the row was last declared.
const Kept = struct {
    before: std.ArrayList(u8) = .empty,
    after: std.ArrayList(u8) = .empty,
};

/// Where an end stands among the sources of a frame.
pub const Place = struct {
    index: usize,
    offset: u32,
    /// Whether its row is not declared, and it stands at the edge of the
    /// rows that are.
    is_missing: bool = false,
};

const Range = struct {
    start: Place,
    end: Place,
    /// Which of the two the anchor is.
    is_forward: bool,
};

pub const State = struct {
    /// Where the press set the selection down, or null while nothing is
    /// selected.
    anchor: ?Position = null,
    /// Where the pointer took it.
    focus: Position = .{ .element = no_key, .offset = 0 },
    unit: Unit = .grapheme,
    /// The word or the paragraph the press chose, in the anchor's
    /// element, which a drag by that unit never leaves out.
    chosen: [2]u32 = .{ 0, 0 },
    /// The element around the anchor that no end leaves, or no key. It stands
    /// here for when the anchor's row is no longer declared.
    contain: Tape.Key = no_key,
    /// Whether the row of the anchor, and that of the focus, was replaced since
    /// the last frame.
    is_replaced: [2]bool = .{ false, false },
    /// Whether rows between the ends were replaced since `text` was gathered.
    is_outdated: bool = false,
    gestures: [16]Gesture = undefined,
    gestures_len: u8 = 0,
    /// Where the pointer is while the button that selects is down.
    held: ?Point = null,
    /// The press before, which a press near it in place and time counts
    /// on from.
    last_press: ?struct { at: Point, time: i64, count: u32 } = null,
    /// What `isOnText` found last, and in which frame.
    pointed: ?struct { at: Point, frame: u32, is_on_text: bool } = null,
    /// The elements that `isOnText` found under the pointer.
    under: std.ArrayList(hit.Element) = .empty,
    sources: std.ArrayList(Source) = .empty,
    breaks: std.ArrayList(Writer.Break) = .empty,
    lists: std.ArrayList(Listed) = .empty,
    rows: text_element.SelectionRows = .empty,
    /// What painting the highlight keeps between frames.
    room: paint.Room = .{},
    /// What the sheet gives the selection in each element, for one frame.
    looks: typographic.SelectionLooks = .empty,
    /// The selected text, as the last gesture that ended left it.
    text: std.ArrayList(u8) = .empty,
    scratch: std.ArrayList(u8) = .empty,
    /// The views whose bodies read the text, which run when it changes.
    readers: std.ArrayList(Tape.Key) = .empty,
    declared: std.hash_map.Auto(Tape.Key, Declared) = .empty,
    wanted: ?Wanted = null,
    provided: std.ArrayList(u8) = .empty,
    kept: [2]Kept = .{ .{}, .{} },

    pub const empty: State = .{};

    pub fn deinit(state: *State, gpa: Allocator) void {
        state.under.deinit(gpa);
        state.sources.deinit(gpa);
        state.breaks.deinit(gpa);
        state.lists.deinit(gpa);
        state.rows.deinit(gpa);
        state.room.deinit(gpa);
        state.looks.deinit(gpa);
        state.text.deinit(gpa);
        state.scratch.deinit(gpa);
        state.readers.deinit(gpa);
        state.declared.deinit(gpa);
        state.provided.deinit(gpa);
        for (&state.kept) |*kept| {
            kept.before.deinit(gpa);
            kept.after.deinit(gpa);
        }
        state.* = undefined;
    }

    /// Whether a selection holds any text.
    pub fn isActive(state: *const State) bool {
        const anchor = state.anchor orelse return false;
        return !std.meta.eql(anchor, state.focus);
    }

    fn push(state: *State, gesture: Gesture) void {
        // Of two moves in a row only the last one counts.
        if (gesture == .drag and state.gestures_len != 0 and state.gestures[state.gestures_len - 1] == .drag) {
            state.gestures[state.gestures_len - 1] = gesture;
            return;
        }
        if (state.gestures_len == state.gestures.len) return;
        state.gestures[state.gestures_len] = gesture;
        state.gestures_len += 1;
    }
};

/// The window's selection, made on its first use. The window leaves it
/// undefined until then and keeps one bit that says it is made: a field the
/// window sets when it opens changes the code LLVM makes for the function
/// that opens it, which costs a frame about 200 instructions.
fn made(core: *Core) *State {
    if (!core.after_paint.is_selection_made) {
        core.selection = .empty;
        core.after_paint.is_selection_made = true;
    }
    return &core.selection;
}

/// The window's selection, or null in a window that never used one.
fn stateOf(core: *Core) ?*State {
    return if (core.after_paint.is_selection_made) &core.selection else null;
}

/// Frees what the window's selection keeps.
pub fn deinit(core: *Core) void {
    const state = stateOf(core) orelse return;
    state.deinit(core.gpa);
    core.after_paint.is_selection_made = false;
}

/// Has the next frame take the gestures that wait.
fn ask(core: *Core) void {
    core.after_paint.has_selection = true;
    core.is_stale = true;
}

/// The left button went down at `at` on no element that takes a press.
/// With `is_extending`, which Shift gives, the selection reaches from
/// where it was set down to `at`. Otherwise it starts at `at`: empty for a
/// first press, the word there for a second, and the paragraph for a third.
pub fn press(core: *Core, at: Point, is_extending: bool) Allocator.Error!void {
    const state = made(core);
    const now: i64 = @intCast(core.now.nanoseconds);
    const multi_click = core.pointer.multi_click;
    var count: u32 = 1;
    if (state.last_press) |last| {
        const is_near = @abs(at.x - last.at.x) <= multi_click.distance and @abs(at.y - last.at.y) <= multi_click.distance;
        if (is_near and now - last.time <= @as(i64, multi_click.milliseconds) * std.time.ns_per_ms) count = last.count + 1;
    }
    state.last_press = .{ .at = at, .time = now, .count = count };
    const is_plain = count == 1 and !is_extending;
    // A first press starts over, so what waited before it counts no more.
    if (is_plain) state.gestures_len = 0;
    try walk(core);
    const target: ?Gesture.Target = if (findNearest(core, at, is_extending)) |found| .of(core, found, at) else null;
    state.push(.{ .press = .{ .at = at, .count = count, .is_extending = is_extending, .target = target } });
    if (!is_plain or state.isActive() or (target != null and target.?.is_whole)) return ask(core);
    // It selects nothing yet, so it waits for a frame that something else
    // asks for, and a click costs a window no frame.
    core.after_paint.has_selection = true;
}

/// The pointer moved to `to` with the button that selects down.
pub fn drag(core: *Core, to: Point) void {
    const state = stateOf(core) orelse return;
    // A press after a drag counts from one, as a click after a drag does.
    if (state.last_press) |last| {
        const distance = core.pointer.multi_click.distance;
        if (@abs(to.x - last.at.x) > distance or @abs(to.y - last.at.y) > distance) state.last_press = null;
    }
    state.push(.{ .drag = to });
    ask(core);
}

/// The button that selects went up, or the press was taken away. It waits
/// with the gestures before it, which asked for a frame if they need one.
pub fn release(core: *Core) void {
    const state = stateOf(core) orelse return;
    const is_waiting = state.gestures_len != 0;
    state.push(.release);
    if (!is_waiting) core.is_stale = true;
}

/// Puts the selected text on the clipboard, in the frame that follows, and
/// returns whether a selection is there to copy.
pub fn copy(core: *Core) bool {
    const state = stateOf(core) orelse return false;
    if (!state.isActive()) return false;
    state.push(.{ .copy = .clipboard });
    ask(core);
    return true;
}

/// Selects nothing.
pub fn clear(core: *Core) void {
    const state = stateOf(core) orelse return;
    if (state.anchor == null) return;
    state.anchor = null;
    state.unit = .grapheme;
    state.wanted = null;
    setText(core, "") catch {};
    ask(core);
}

/// Whether the button that selects is down and has selected some text.
pub fn isDragging(core: *Core) bool {
    const held = core.pointer.held orelse return false;
    if (!held.selects) return false;
    const state = stateOf(core) orelse return false;
    return state.isActive();
}

/// Whether `point` is on a line of a text that a press there would select
/// from.
pub fn isOnText(core: *Core, system: anytype, point: Point) @TypeOf(system.*).Error!bool {
    const state = made(core);
    if (state.pointed) |last| {
        // What waits for the next frame may move the texts, and an app asks
        // again after it.
        if (last.frame == core.frame and (std.meta.eql(last.at, point) or core.hasWork())) return last.is_on_text;
    }
    const is_on_text = try pointed.isOnLine(core, system, point);
    state.pointed = .{ .at = point, .frame = core.frame, .is_on_text = is_on_text };
    return is_on_text;
}

/// The text the last gesture that ended selected, or nothing, for a
/// reader that asks for no word of a change.
pub fn textOf(core: *Core) []const u8 {
    const state = stateOf(core) orelse return "";
    return state.text.items;
}

/// The text the last gesture that ended selected, or nothing. The body of
/// view `view` runs again when it changes.
pub fn read(core: *Core, view: Tape.Key) Allocator.Error![]const u8 {
    const state = made(core);
    if (std.mem.findScalar(Tape.Key, state.readers.items, view) == null) try state.readers.append(core.gpa, view);
    return state.text.items;
}

/// Keeps `value` as what the element with `key` declares, for as long as
/// the body of `view` declares it in each of its renders.
pub fn declare(core: *Core, view: u32, key: Tape.Key, value: UserSelect) Allocator.Error!void {
    const views = core.columns;
    try made(core).declared.put(core.gpa, key, .{
        .value = value,
        .view = view,
        .view_key = views.items(.key)[view],
        .renders = views.items(.renders)[view],
    });
}

/// The rows of list `list` whose text a copy waits for, or null.
pub fn rowsWanted(core: *Core, list: Tape.Key) ?Rows {
    const state = stateOf(core) orelse return null;
    const wanted = state.wanted orelse return null;
    if (wanted.list != list) return null;
    return wanted.rows;
}

/// Gives `bytes` as the text of row `row` of list `list`, which the copy
/// that waits takes when `row` is the next row it lacks.
pub fn provide(core: *Core, list: Tape.Key, row: u32, bytes: []const u8) Allocator.Error!void {
    const state = stateOf(core) orelse return;
    const wanted = state.wanted orelse return;
    if (wanted.list != list or row < wanted.rows.first or row >= wanted.rows.end) return;
    try state.provided.ensureUnusedCapacity(core.gpa, bytes.len + 1);
    if (state.provided.items.len != 0) state.provided.appendAssumeCapacity('\n');
    state.provided.appendSliceAssumeCapacity(bytes);
}

/// Moves the ends of the selection with their rows, as the `gone` rows of list
/// `list` from `from` give their place to `added` new ones. The next frame
/// finds out whether an end whose own row was replaced still stands.
pub fn replaceRows(core: *Core, list: Tape.Key, from: u32, gone: u32, added: u32) void {
    const state = stateOf(core) orelse return;
    if (state.anchor == null) return;
    const ends = [2]*Position{ &state.anchor.?, &state.focus };
    // Rows past both ends, or in front of both, change nothing between them.
    var is_past = true;
    var is_in_front = true;
    for (ends, &state.is_replaced) |end, *is_replaced| {
        if (end.list != list) {
            is_past = false;
            is_in_front = false;
            continue;
        }
        if (end.row >= from) is_past = false;
        if (end.row < from + gone) is_in_front = false;
        if (end.row >= from and end.row < from + gone) is_replaced.* = true;
        end.row = rowAfter(end.row, from, gone, added);
    }
    if (!is_past and !is_in_front) {
        state.is_outdated = true;
        // The bodies may declare what they declared before.
        ask(core);
    }
    if (state.wanted) |*wanted| if (wanted.list == list) {
        wanted.rows.first = rowAfter(wanted.rows.first, from, gone, added);
        wanted.rows.end = @max(rowAfter(wanted.rows.end, from, gone, added), wanted.rows.first);
    };
}

/// The number that `row` takes once rows were replaced, or for one of those
/// replaced, that of the first new one.
fn rowAfter(row: u32, from: u32, gone: u32, added: u32) u32 {
    return if (row >= from + gone) row - gone + added else @min(row, from);
}

/// Takes each end whose row was replaced to the edge where the row stood, as
/// a range of the DOM goes to where the node it was in is removed. An end whose
/// element was declared again stays in it. Then gathers the text again where it
/// holds other rows now.
fn settleEnds(core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    const is_replaced = state.is_replaced;
    state.is_replaced = .{ false, false };
    if (state.anchor == null) return;
    const ends = [2]*Position{ &state.anchor.?, &state.focus };
    for (ends, is_replaced, 0..) |end, was_replaced, which| {
        if (!was_replaced) continue;
        const index = for (state.sources.items, 0..) |source, i| {
            if (source.key == end.element) break i;
        } else {
            end.* = .{ .element = no_key, .offset = 0, .list = end.list, .row = end.row };
            state.kept[which].before.clearRetainingCapacity();
            state.kept[which].after.clearRetainingCapacity();
            continue;
        };
        end.row = state.sources.items[index].row;
        try keepRow(core, system, @intCast(which), index, end.offset);
    }
    // A gesture that lasts and a copy that waits gather it when they end.
    if (!state.is_outdated or state.held != null or state.wanted != null) return;
    if (state.isActive()) return collect(core, system, null);
    state.is_outdated = false;
    try setText(core, "");
}

/// The end of a frame's paint in a window where a selection shows or a
/// gesture waits: finds the texts of the window, takes each gesture to its
/// place, and hands the scene the highlight. Out of line, so that
/// `Window.finishPaint`, which a window with a scrollbar runs in each frame,
/// keeps a small stack frame.
pub noinline fn finish(core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    try walk(core);
    try settleEnds(core, system);
    const gestures = state.gestures[0..state.gestures_len];
    state.gestures_len = 0;
    for (gestures) |gesture| switch (gesture) {
        .press => |pressed| try pressAt(core, system, pressed),
        .drag => |to| {
            if (state.held != null) state.held = to;
            try extendTo(core, system, to);
        },
        .release => {
            state.held = null;
            if (state.isActive()) try collect(core, system, .primary) else try setText(core, "");
        },
        .copy => |target| try collect(core, system, target),
    };
    // A scroll moves the text under a pointer that stays where it is.
    if (state.held) |at| try extendTo(core, system, at);
    if (state.wanted) |*wanted| {
        if (wanted.is_asked) {
            try collect(core, system, wanted.target);
        } else {
            wanted.is_asked = true;
        }
    }
    // Paint left every element at rest, and what shows is what the looks of
    // those under the pointer make of it.
    if (state.isActive()) try Pointer.refresh(core);
    try highlight(core, system);
    if (!state.isActive() and state.held == null and state.wanted == null) core.after_paint.has_selection = false;
}

/// What the walk of one view hands the elements inside an element.
const Context = struct {
    /// One past the last element it reaches, in its tape.
    end: u32 = std.math.maxInt(u32),
    /// One more than the index in `core.overlays.open` of the innermost open
    /// element around it, or 0 for the page under the top layer.
    layer: u32 = 0,
    used: Used = .text,
    all: Tape.Key = no_key,
    contain: Tape.Key = no_key,
    /// The sheet's value that reaches here.
    sheet: UserSelect = .auto,
    list: Tape.Key = no_key,
    /// The list's element in this tape, whose children are its rows, and
    /// the row of the next child.
    list_node: u32 = std.math.maxInt(u32),
    next_row: u32 = 0,
    is_before_rows: bool = false,
    row: u32 = 0,
    /// The row of a table in this tape that the walk is in, or what holds its
    /// cells with no row around them, and how many cells of it started.
    cells_node: u32 = std.math.maxInt(u32),
    cells: u32 = 0,
    /// Whether a plane draws the view.
    is_turned: bool = false,
    /// Where the view stands in a paragraph around it.
    inside: ?Inside = null,

    /// Whether it is that of an element that holds cells, and `outer` that of
    /// the element around it.
    fn isTable(context: *const Context, outer: *const Context) bool {
        return context.cells_node != outer.cells_node;
    }

    fn take(context: *Context, value: UserSelect, key: Tape.Key) void {
        switch (value) {
            .auto => {},
            .text => {
                context.used = .text;
                context.all = no_key;
            },
            .none => context.used = .none,
            .all => {
                context.used = .all;
                context.all = key;
            },
            .contain => {
                context.used = .text;
                context.all = no_key;
                context.contain = key;
            },
        }
    }
};

/// Fills `sources` with the texts of the window in the order their bodies
/// declared them, a mounted view's where its slot stands, `breaks` with where
/// its tables part them, and `lists` with its measured lists.
fn walk(core: *Core) Allocator.Error!void {
    const state = &core.selection;
    state.sources.clearRetainingCapacity();
    state.breaks.clearRetainingCapacity();
    state.lists.clearRetainingCapacity();
    forgetStale(core);
    const viewport = core.scene.viewport;
    try walkView(core, Core.root, .{}, .{ .w = viewport.w, .h = viewport.h }, .{});
}

/// Drops what a body declared and no longer declares.
fn forgetStale(core: *Core) void {
    const declared = &core.selection.declared;
    if (declared.count() == 0) return;
    var it = declared.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.isLive(core)) continue;
        declared.removeByPtr(entry.key_ptr);
        // The table moved under the iterator, which starts over.
        it = declared.iterator();
    }
}

/// How the clips around an element place it: how far they move it up and
/// to the left, and the part of the view they show, when they cut any.
pub const Placed = struct {
    shift: Point = .{},
    cut: ?Rect = null,

    pub fn of(tape: *const Tape, node: u32, scale: f32) Placed {
        if (tape.positionScratch()) |positions| {
            if (positions.records.items.len != 0) return .{ .shift = hit.shift(tape, node, scale), .cut = css_position.shownPart(tape, node, scale) };
        }
        const clips = tape.clips.items;
        if (clips.len == 0) return .{};
        const innermost = tape.clipAround(node);
        var placed: Placed = .{};
        var at = innermost;
        while (at != Tape.Clip.none) : (at = clips[at].parent) {
            const offset = clips[at].placed(scale);
            placed.shift = .{ .x = placed.shift.x + offset.x, .y = placed.shift.y + offset.y };
        }
        // A clip's own rectangle moves with the clips around it alone.
        var outside = placed.shift;
        at = innermost;
        while (at != Tape.Clip.none) : (at = clips[at].parent) {
            const offset = clips[at].placed(scale);
            outside = .{ .x = outside.x - offset.x, .y = outside.y - offset.y };
            const rect = clips[at].rect;
            const shown: Rect = .{ .x = rect.x - outside.x, .y = rect.y - outside.y, .w = rect.w, .h = rect.h };
            placed.cut = if (placed.cut) |cut| scene.intersect(cut, shown) else shown;
        }
        return placed;
    }
};

/// Where the source at element `n` of view `index` stands in the paragraph
/// around it, or null where it stands in none, or is in another layer or another
/// list than the paragraph. `outermost` is the element around what it shows.
fn insideAt(core: *const Core, index: u32, n: u32, outermost: u32, context: *const Context) ?Inside {
    const part = Inside.Part.around(&core.columns.items(.tape)[index], n);
    const own = if (part) |found| Inside.of(core, index, n, outermost, found) else null;
    var inside = own orelse context.inside orelse return null;
    const paragraph = core.selection.sources.items[inside.source];
    if (paragraph.layer != context.layer or paragraph.list != context.list) return null;
    if (own == null and outermost != 0) inside.is_block = true;
    return inside;
}

/// The layer that element `node` of view `index` starts, as `Context.layer`
/// says, or null where it is no open element.
pub fn layerOf(core: *const Core, index: u32, node: u32) ?u32 {
    for (core.overlays.open.items, 1..) |entry, layer| {
        if (entry.view == index and entry.node == node and entry.isPlaced(core)) return @intCast(layer);
    }
    return null;
}

/// The first layer that takes input: that of the last modal element to open.
pub fn liveLayer(core: *const Core) u32 {
    const open = core.overlays.open.items;
    var layer = open.len;
    while (layer != 0) : (layer -= 1) {
        if (open[layer - 1].modal != null and open[layer - 1].isPlaced(core)) break;
    }
    return @intCast(layer);
}

/// The layer that the pointer finds at `point`.
pub fn layerAt(core: *const Core, point: Point) u32 {
    const open = core.overlays.open.items;
    var layer = open.len;
    while (layer != 0) : (layer -= 1) {
        const entry = open[layer - 1];
        if (entry.isPlaced(core) and !entry.isPreview(core) and hit.isInOpen(core, entry, point)) break;
    }
    return @intCast(layer);
}

fn walkView(core: *Core, index: u32, origin: Point, visible: Rect, inherited: Context) Allocator.Error!void {
    const state = &core.selection;
    const tape = &core.columns.items(.tape)[index];
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const parents = nodes.items(.parent);
    const keys = nodes.items(.key);
    const rects = nodes.items(.rect);
    const scale = core.scene.scale;
    const styles = core.styles;
    const has_declared = state.declared.count() != 0;
    const paragraphs = tape.declaredParagraphs();
    const has_rubies = if (tape.paragraphScratch()) |scratch| scratch.has_rubies else false;
    const targets = tape.targets.items;
    const clips = tape.clips.items;
    const declared_transforms = tape.declaredTransforms();
    const rare_layouts = tape.rare_layouts.items;
    const described = tape.accessibles.items;
    const decors = tape.decors.items;
    const live = liveLayer(core);
    const seen = visibility.inheritedBy(core, index);
    const hides = !seen.isShown() or visibility.hasHidden(tape);
    var paragraph: usize = 0;
    var target: usize = 0;
    var clip: usize = 0;
    var rare_layout: usize = 0;
    var description: usize = 0;
    var decor: usize = 0;

    var stack: [24]Context = undefined;
    stack[0] = inherited;
    stack[0].end = std.math.maxInt(u32);
    stack[0].list_node = std.math.maxInt(u32);
    stack[0].cells_node = std.math.maxInt(u32);
    var depth: usize = 1;

    var n: u32 = 0;
    while (n < nodes.len) : (n += 1) {
        while (depth > 1 and stack[depth - 1].end <= n) {
            depth -= 1;
            if (stack[depth].isTable(&stack[depth - 1])) try addBreak(core, .row);
        }
        const top = &stack[depth - 1];
        if (n != 0 and parents[n] == top.list_node) {
            // A list's first child stands for the rows before the first
            // one declared, and is no row.
            if (top.is_before_rows) {
                top.is_before_rows = false;
            } else {
                top.row = top.next_row;
                top.next_row += 1;
            }
        }
        var context = top.*;
        var is_changed = false;

        if (layerOf(core, index, n)) |layer| {
            context.layer = layer;
            is_changed = true;
        }

        while (clip < clips.len and clips[clip].node < n) clip += 1;
        if (clip < clips.len and clips[clip].node == n) {
            if (clips[clip].list) |list| {
                context.list = keys[n];
                context.list_node = n;
                context.next_row = list.rows.first;
                context.is_before_rows = true;
                context.row = list.rows.first;
                is_changed = true;
                try state.lists.append(core.gpa, .{ .key = keys[n], .view = index, .rows = list.rows, .count = list.count });
            }
        }

        while (rare_layout < rare_layouts.len and rare_layouts[rare_layout].node < n) rare_layout += 1;
        const display: style.Display = if (rare_layout < rare_layouts.len and rare_layouts[rare_layout].node == n) rare_layouts[rare_layout].display else .flex;
        while (description < described.len and described[description].node < n) description += 1;
        const role: accessibility.Role = if (description < described.len and described[description].node == n) described[description].role else .generic;
        if (n != 0 and parents[n] == top.cells_node and (display == .table_cell or role == .cell)) {
            if (top.cells != 0) try addBreak(core, .cell);
            top.cells += 1;
        }
        if (display.holdsCells() or role == .row) {
            context.cells_node = n;
            context.cells = 0;
            is_changed = true;
            try addBreak(core, .row);
        }

        while (target < targets.len and targets[target].node < n) target += 1;
        const is_clickable = target < targets.len and targets[target].node == n and targets[target].flags.clickable;
        var value: ?UserSelect = null;
        if (styles) |sheet| {
            if (n == 0 or !user_select.isShared(sheet, index, n, parents[n])) {
                const given = user_select.sheetValue(sheet, index, n);
                if (given != context.sheet) {
                    context.sheet = given;
                    is_changed = true;
                    if (given != .auto) value = given;
                }
            }
        }
        // The look zui gives an element that takes a click keeps its
        // label out of a selection, unless a sheet or its body says more.
        if (value == null and is_clickable) value = .none;
        if (has_declared) {
            if (state.declared.get(keys[n])) |found| value = found.value;
        }
        if (value) |given| {
            context.take(given, keys[n]);
            is_changed = true;
        }
        if (is_changed and ends[n] > n + 1 and depth < stack.len) {
            context.end = ends[n];
            stack[depth] = context;
            depth += 1;
        }

        while (paragraph < paragraphs.len and ends[paragraphs[paragraph].node] <= n) paragraph += 1;
        const kind: Tape.Kind = kinds[n];
        while (decor < decors.len and decors[decor].node < n) decor += 1;
        const is_in_paragraph = paragraph < paragraphs.len and paragraphs[paragraph].node < n;
        // One on the lines of a paragraph is selected with the paragraph.
        const is_picture = decor < decors.len and decors[decor].node == n and decors[decor].image != null and (!is_in_paragraph or isApart(tape, n));
        const is_source = is_picture or switch (kind) {
            .slot => true,
            .text => text: {
                // A text on the lines of a paragraph is the paragraph's.
                if (!is_in_paragraph) break :text true;
                break :text tape.paragraphScratch().?.holderOf(tape, @intCast(paragraph), n) == null;
            },
            .box => isParagraph(paragraphs, paragraph, n),
            .icon => false,
        };
        if (!is_source) continue;

        const placed: Placed = .of(tape, n, scale);
        const rect = rects[n];
        const corner: Point = .{ .x = origin.x + rect.x - placed.shift.x, .y = origin.y + rect.y - placed.shift.y };
        const around = if (context.layer == inherited.layer) visible else layerPart(core, context.layer);
        const shown = if (placed.cut) |cut| scene.intersect(around, .{ .x = origin.x + cut.x, .y = origin.y + cut.y, .w = cut.w, .h = cut.h }) else around;
        const is_turned = context.is_turned or (declared_transforms.len != 0 and css_position.planeAround(declared_transforms, ends, n) != Tape.Transform.none);
        const outermost = if (kind == .box and !is_picture) n else parents[n];
        var inside = if (is_in_paragraph or inherited.inside != null) insideAt(core, index, n, outermost, &context) else null;
        if (kind == .slot) {
            const padding = nodes.items(.layout)[n].padding;
            const child = nodes.items(.payload)[n];
            context.is_turned = is_turned;
            context.inside = inside;
            if (child >= core.views.len) continue;
            const start: Point = .{ .x = corner.x + padding.left, .y = corner.y + padding.top };
            try walkView(core, child, start, shown, context);
            continue;
        }
        if (has_rubies) if (ruby.placeOf(tape, if (kind == .text) parents[n] else n)) |place| {
            if (!place.is_shown) continue;
            inside = .ofAnnotation(core, index, n, place);
        };
        var holder = inside;
        while (holder) |found| : (holder = state.sources.items[found.source].inside) {
            state.sources.items[found.source].held = @intCast(state.sources.items.len - found.source);
        }
        const is_hidden = hides and visibility.isHiddenUnder(tape, n, seen) and !(kind == .box and !is_picture and showsPart(tape, n, seen));
        try state.sources.append(core.gpa, .{
            .view = index,
            .node = n,
            .key = keys[n],
            .corner = corner,
            .size = .{ .w = rect.w, .h = rect.h },
            .mode = css_flows.Lines.of(tape, n).mode,
            .visible = shown,
            .is_turned = is_turned,
            // HTML §6.3.1: what a modal dialog makes inert acts as `none`. A
            // person cannot select what does not show, as in every browser.
            .used = if (context.layer < live or is_hidden) .none else context.used,
            .layer = context.layer,
            .all = context.all,
            .contain = context.contain,
            .list = context.list,
            .row = context.row,
            .is_picture = is_picture,
            .may_hide = hides and kind == .box,
            .inside = inside,
        });
    }
}

/// Whether picture `n` of `tape`, which is inside a paragraph, is in a box among
/// the words, and not such a box itself.
fn isApart(tape: *const Tape, n: u32) bool {
    const part = Inside.Part.around(tape, n) orelse return false;
    return part.node != n;
}

/// The part of the window that shows what is in layer `layer`, an open element
/// that no clip around it cuts: all of the window, or where the element shows
/// for one in a pop-up window of its own, which may reach past it.
fn layerPart(core: *const Core, layer: u32) Rect {
    const entry = core.overlays.open.items[layer - 1];
    if (!entry.is_popup) return .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h };
    const rect = core.columns.items(.tape)[entry.view].nodes.items(.rect)[entry.node];
    return .{ .x = entry.origin.x + rect.x, .y = entry.origin.y + rect.y, .w = rect.w, .h = rect.h };
}

/// Whether something on the lines of the hidden paragraph at `node` shows.
/// `seen` is what the slot of its view hands it.
pub fn showsPart(tape: *const Tape, node: u32, seen: visibility.Visibility) bool {
    const scratch = tape.paragraphScratch() orelse return false;
    const p = scratch.paragraphOfNode(node) orelse return false;
    return for (scratch.kept.items[p].shaped.units.items) |unit| {
        if (!visibility.isHiddenUnder(tape, node + unit.element, seen)) break true;
    } else false;
}

/// Adds where a table parts the text before from the next one.
fn addBreak(core: *Core, kind: Writer.Break.Kind) Allocator.Error!void {
    const state = &core.selection;
    try state.breaks.append(core.gpa, .{ .source = @intCast(state.sources.items.len), .kind = kind });
}

fn holds(rect: Rect, point: Point) bool {
    return point.x >= rect.x and point.x < rect.x + rect.w and point.y >= rect.y and point.y < rect.y + rect.h;
}

/// Whether element `n` is a paragraph: one of `paragraphs` at `from` or
/// after it, which are in the order of their elements.
fn isParagraph(paragraphs: []const Tape.Paragraph, from: usize, n: u32) bool {
    var at = from;
    while (at < paragraphs.len and paragraphs[at].node < n) at += 1;
    return at < paragraphs.len and paragraphs[at].node == n;
}

/// The text of source `index` and its rows, in `state.rows`.
fn rowsOf(core: *Core, system: anytype, index: usize) @TypeOf(system.*).Error![]const u8 {
    const source = core.selection.sources.items[index];
    if (source.is_picture) return core.selection.rows.setBox(core.gpa, source.mode.sizeOf(source.size));
    const tape = &core.columns.items(.tape)[source.view];
    return text_element.selectionRows(system, core.gpa, tape, source.node, core.scene.scale, core.frame, &core.selection.rows);
}

/// The text for `point`, in window coordinates, as `nearest.find` finds it,
/// among those of the open element under the point where it has any, or with
/// `takes_pictures` the picture. Null in a window that shows none a person can
/// select.
fn findNearest(core: *const Core, point: Point, takes_pictures: bool) ?nearest.Found {
    return nearest.find(core, point, .{ .layer = layerAt(core, point), .takes_pictures = takes_pictures }) orelse
        nearest.find(core, point, .{ .layer = null, .takes_pictures = takes_pictures });
}

/// The place for `point`, in window coordinates, in the text or the picture
/// that `findNearest` finds.
fn locate(core: *Core, system: anytype, point: Point) @TypeOf(system.*).Error!?Place {
    return try placeIn(core, system, findNearest(core, point, true) orelse return null);
}

/// The byte of the text of `found` that shows nearest to its point.
fn placeIn(core: *Core, system: anytype, found: nearest.Found) @TypeOf(system.*).Error!Place {
    const state = &core.selection;
    const index = found.index;
    const source = state.sources.items[index];
    const bytes = try rowsOf(core, system, index);
    const at = source.flowPoint(found.at);
    if (found.column) |column| {
        @branchHint(.unlikely);
        return .{ .index = index, .offset = offsetInColumn(core, source, bytes, column, at) };
    }
    const row_index = state.rows.rowAt(at.y) orelse return .{ .index = index, .offset = 0 };
    const row = state.rows.list.items[row_index];
    return .{ .index = index, .offset = caret.offsetAt(state.rows.clustersOf(row), bytes[0..row.end], at.x) };
}

/// The byte of the text of `source`, `bytes`, that shows nearest to `point` of
/// the flow of its lines, in column `column`.
fn offsetInColumn(core: *const Core, source: Source, bytes: []const u8, column: u32, point: Point) u32 {
    const state = &core.selection;
    var offset: u32 = 0;
    for (state.rows.list.items) |row| {
        const by = pieceOf(core, source, row.top, row.bottom) orelse continue;
        if (by.column > column) break;
        if (by.column < column) continue;
        offset = caret.offsetAt(state.rows.clustersOf(row), bytes[0..row.end], point.x - by.by.x);
        if (point.y - by.by.y < row.bottom) break;
    }
    return offset;
}

/// How far a break moved the row of `source` between `top` and `bottom`, and
/// the column it is in. Null for a row that stands where layout put it.
fn pieceOf(core: *const Core, source: Source, top: f32, bottom: f32) ?*const css_fragments.Piece {
    return css_fragments.pieceAround(&core.columns.items(.tape)[source.view], source.node, (top + bottom) / 2, core.scene.scale);
}

fn positionOf(state: *const State, place: Place) Position {
    const source = state.sources.items[place.index];
    return .{ .element = source.key, .offset = place.offset, .list = source.list, .row = source.row };
}

/// Where `position` stands among the sources of this frame. An end whose
/// row is not declared stands at the edge of its list's rows that are.
/// Null when its element is gone.
fn placeOf(state: *const State, position: Position) ?Place {
    const sources = state.sources.items;
    var first: ?usize = null;
    var last: usize = 0;
    for (sources, 0..) |source, i| {
        if (source.key == position.element) return .{ .index = i, .offset = position.offset };
        if (position.list != no_key and source.list == position.list) {
            if (first == null) first = i;
            last = i;
        }
    }
    const lo = first orelse {
        // A list that declares no row with text still stands in the window.
        if (position.list == no_key) return null;
        for (state.lists.items) |list| {
            if (list.key == position.list) return .{ .index = sources.len, .offset = 0, .is_missing = true };
        }
        return null;
    };
    if (position.row < sources[lo].row) return .{ .index = lo, .offset = 0, .is_missing = true };
    if (position.row > sources[last].row) return .{ .index = last, .offset = std.math.maxInt(u32), .is_missing = true };
    // Its row is declared and its element is not: the row was declared
    // anew with other elements.
    for (sources[lo .. last + 1], lo..) |source, i| {
        if (source.row >= position.row) return .{ .index = i, .offset = 0 };
    }
    return .{ .index = last, .offset = std.math.maxInt(u32) };
}

fn isBefore(state: *const State, a: Place, b: Place) bool {
    return Inside.order(state.sources.items, a, b) == .lt;
}

/// The two ends in the order of the text, or null when nothing is selected
/// or an end's element is gone.
fn rangeOf(state: *const State) ?Range {
    const anchor = state.anchor orelse return null;
    const from = placeOf(state, anchor) orelse return null;
    const to = placeOf(state, state.focus) orelse return null;
    const is_forward = if (from.is_missing or to.is_missing) isListForward(state, anchor, state.focus, from, to) else !isBefore(state, to, from);
    return if (is_forward) .{ .start = from, .end = to, .is_forward = true } else .{ .start = to, .end = from, .is_forward = false };
}

/// Whether the anchor comes before the focus when a row of one of them is
/// not declared, which their rows tell where one list holds both.
fn isListForward(state: *const State, anchor: Position, focus: Position, from: Place, to: Place) bool {
    if (anchor.list == focus.list and anchor.list != no_key) {
        if (anchor.row != focus.row) return anchor.row < focus.row;
        // The edge before the row comes before what is in it.
        if ((anchor.element == no_key) != (focus.element == no_key)) return anchor.element == no_key;
    }
    return !isBefore(state, to, from);
}

/// The word around `offset` of `bytes`: the run of grapheme clusters of
/// one kind that holds the cluster there, as `edit/word.zig` tells kinds.
fn wordAround(bytes: []const u8, offset: u32) [2]u32 {
    if (bytes.len == 0) return .{ 0, 0 };
    var start: usize = grapheme.alignBackward(bytes, @min(offset, bytes.len));
    if (start == bytes.len) start = grapheme.previousBoundary(bytes, start);
    var end = grapheme.nextBoundary(bytes, start);
    const kind = word.kindOf(bytes[start..end]);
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
    return .{ @intCast(start), @intCast(end) };
}

fn pressAt(core: *Core, system: anytype, pressed: Gesture.Press) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    state.held = pressed.at;
    const is_extending = pressed.is_extending and state.anchor != null;
    const target = pressed.target orelse {
        if (!is_extending) state.anchor = null;
        return;
    };
    const sources = state.sources.items;
    const index = for (sources, 0..) |source, i| {
        if (source.key == target.element) break i;
    } else {
        // Its row is no longer declared, and the edge of the row stands for it.
        if (is_extending) return;
        state.unit = .grapheme;
        state.contain = target.contain;
        state.focus = .{ .element = no_key, .offset = 0, .list = target.list, .row = target.row };
        state.anchor = state.focus;
        state.kept[0].before.clearRetainingCapacity();
        state.kept[0].after.clearRetainingCapacity();
        return;
    };
    const pressed_source = sources[index];
    var place = try placeIn(core, system, .{
        .index = index,
        .column = target.column,
        .at = .{ .x = pressed_source.corner.x + target.at.x, .y = pressed_source.corner.y + target.at.y },
    });
    if (is_extending) {
        state.unit = .grapheme;
        return extendToPlace(core, system, place);
    }
    var at = positionOf(state, place);
    state.contain = pressed_source.contain;
    if (target.is_whole) {
        // A press on an element that is selected whole selects it, from
        // its first text to its last (css-ui-4 section 6.2).
        var first = place.index;
        while (first > 0 and sources[first - 1].all == pressed_source.all) first -= 1;
        var last = place.index;
        while (last + 1 < sources.len and sources[last + 1].all == pressed_source.all) last += 1;
        state.unit = .grapheme;
        state.anchor = positionOf(state, .{ .index = first, .offset = 0 });
        const bytes = try rowsOf(core, system, last);
        state.focus = positionOf(state, .{ .index = last, .offset = @intCast(bytes.len) });
        return keepRow(core, system, 0, first, 0);
    }
    // A second or third press selects the word or the text under it, and
    // none where it lies on no text.
    state.unit = switch (if (target.is_inside) pressed.count else 1) {
        1 => .grapheme,
        2 => .word,
        else => .block,
    };
    switch (state.unit) {
        .grapheme => {
            state.anchor = at;
            state.focus = at;
        },
        .word, .block => {
            place = unitAround(state, place);
            const bytes = try rowsOf(core, system, place.index);
            state.chosen = if (state.unit == .word) wordAround(bytes, place.offset) else .{ 0, @intCast(bytes.len) };
            at = positionOf(state, place);
            at.offset = state.chosen[0];
            state.anchor = at;
            at.offset = state.chosen[1];
            state.focus = at;
        },
    }
    try keepRow(core, system, 0, place.index, state.anchor.?.offset);
}

/// `place`, or for a selection by whole paragraphs the start of the one whose
/// lines hold it, as a triple click in a browser takes that.
fn unitAround(state: *const State, place: Place) Place {
    return if (state.unit == .block) .{ .index = Inside.lineOf(state.sources.items, place.index), .offset = 0 } else place;
}

/// Takes the focus to the place under `point`, as `extendToPlace` does.
fn extendTo(core: *Core, system: anytype, point: Point) @TypeOf(system.*).Error!void {
    if (core.selection.anchor == null) return;
    try extendToPlace(core, system, try locate(core, system, point) orelse return);
}

/// Takes the focus to `to`, by the unit the press chose, and no further than the
/// element around the anchor that contains a selection.
fn extendToPlace(core: *Core, system: anytype, to: Place) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    var anchor = state.anchor orelse return;
    var place = to;
    const from = placeOf(state, anchor) orelse return;
    place = unitAround(state, place);
    if (state.contain != no_key and state.sources.items[place.index].contain != state.contain) {
        place = containedPlace(state, place, isBefore(state, place, from)) orelse return;
    }
    var focus = positionOf(state, place);
    if (state.unit != .grapheme) {
        const is_same = anchor.element == focus.element;
        const is_before = if (is_same) place.offset < state.chosen[0] else if (from.is_missing) isListForward(state, focus, anchor, place, from) else isBefore(state, place, from);
        if (is_same and place.offset >= state.chosen[0] and place.offset <= state.chosen[1]) {
            anchor.offset = state.chosen[0];
            focus.offset = state.chosen[1];
        } else {
            const bytes = try rowsOf(core, system, place.index);
            const around = if (state.unit == .word) wordAround(bytes, @min(place.offset, @as(u32, @intCast(bytes.len)))) else [2]u32{ 0, @intCast(bytes.len) };
            anchor.offset = if (is_before) state.chosen[1] else state.chosen[0];
            focus.offset = if (is_before) around[0] else around[1];
        }
        state.anchor = anchor;
    }
    state.focus = focus;
}

/// The edge of the text inside the element that contains the selection where a
/// drag to `place`, outside it, stops: the first after `place` for one that
/// goes backward, and otherwise the last before it. Null for no such text.
fn containedPlace(state: *const State, place: Place, is_backward: bool) ?Place {
    const sources = state.sources.items;
    if (is_backward) {
        for (sources[place.index..], place.index..) |source, i| {
            if (source.contain == state.contain and source.used != .none) return .{ .index = i, .offset = 0 };
        }
        return null;
    }
    var i = place.index;
    while (i != 0) {
        i -= 1;
        if (sources[i].contain == state.contain and sources[i].used != .none) return .{ .index = i, .offset = std.math.maxInt(u32) };
    }
    return null;
}

/// Keeps what of the row of end `which`, the anchor or the focus, the
/// selection can hold on either side of byte `offset` of source `index`,
/// for a copy once the row is no longer declared.
fn keepRow(core: *Core, system: anytype, which: u1, index: usize, offset: u32) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    const kept = &state.kept[which];
    kept.before.clearRetainingCapacity();
    kept.after.clearRetainingCapacity();
    const sources = state.sources.items;
    const source = sources[index];
    if (source.list == no_key) return;
    var first = index;
    while (first > 0 and sources[first - 1].list == source.list and sources[first - 1].row == source.row) first -= 1;
    var before: Writer = .init(core, &kept.before, first);
    defer before.finish();
    var after: Writer = .init(core, &kept.after, index);
    defer after.finish();
    var i = first;
    while (i < sources.len and sources[i].list == source.list and sources[i].row == source.row) : (i += 1) {
        // Its paragraph writes it.
        if (sources[i].inside != null) continue;
        if (sources[i].used == .none and sources[i].held == 0) continue;
        const bytes = try rowsOf(core, system, i);
        try before.next(i);
        try after.next(i);
        if (sources[i].held != 0) {
            @branchHint(.unlikely);
            const at: Place = .{ .index = index, .offset = offset };
            try writeHeld(core, system, &before, .{ .start = .{ .index = first, .offset = 0 }, .end = at, .is_forward = true }, i, bytes);
            try writeHeld(core, system, &after, .{ .start = at, .end = .{ .index = sources.len, .offset = 0 }, .is_forward = true }, i, bytes);
            continue;
        }
        const size: u32 = @intCast(bytes.len);
        const cut = if (i < index) size else if (i > index) 0 else @min(offset, size);
        try before.writePart(i, bytes, .{ 0, cut });
        try after.writePart(i, bytes, .{ cut, size });
    }
}

/// Writes the part that `range` holds of source `index`, a paragraph that shows
/// `bytes`, with that of each source inside it where it stands in the document,
/// as a browser copies it.
noinline fn writeHeld(core: *Core, system: anytype, writer: *Writer, range: Range, index: usize, bytes: []const u8) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    const sources = state.sources.items;
    const part = partOf(state, range, index, bytes.len) orelse .{ 0, 0 };
    const end = index + 1 + sources[index].held;
    var at = part[0];
    var last: ?u32 = null;
    var i = index + 1;
    while (i < end) : (i += 1 + sources[i].held) {
        const inside = sources[i].inside orelse continue;
        if (inside.source != index) continue;
        const to = std.math.clamp(inside.offset, at, part[1]);
        try writer.writePart(index, bytes, .{ at, to });
        at = to;
        const inner = try rowsOf(core, system, i);
        try writer.enter(i);
        // Two texts of one box stand apart, as two of the window do.
        if (inside.is_block or (inside.part == last and inside.kind != .annotation)) writer.startLine();
        last = inside.part;
        if (sources[i].held != 0) {
            try writeHeld(core, system, writer, range, i, inner);
        } else if (partOf(state, range, i, inner.len)) |held| {
            try writer.writePart(i, inner, held);
        }
        if (inside.is_block) writer.startLine();
    }
    try writer.writePart(index, bytes, .{ at, part[1] });
}

/// The part of source `index` that a selection over `range` holds, as
/// bytes of its text `len` long, or null when it holds none of it.
fn partOf(state: *const State, range: Range, index: usize, len: usize) ?[2]u32 {
    const sources = state.sources.items;
    const source = sources[index];
    if (source.used == .none) return null;
    const size: u32 = @intCast(len);
    if (source.used == .all) return .{ 0, size };
    const first: Place = .{ .index = index, .offset = 0 };
    var from = Inside.offsetIn(sources, range.start, index);
    if (from == null and isBefore(state, range.start, first)) from = 0;
    var to = Inside.offsetIn(sources, range.end, index);
    if (to == null and !isBefore(state, range.end, first)) to = size;
    var inside = source.inside;
    while (inside) |found| : (inside = sources[found.source].inside) {
        // An annotation goes with the text before it, and what stands at the end
        // of a paragraph with that end, but for a word selected there.
        if (found.kind == .annotation and range.start.index == found.source and range.start.offset == found.offset) return null;
        if (found.is_last and state.unit != .word and range.end.index == found.source and range.end.offset == found.offset) to = size;
    }
    const part: [2]u32 = .{ @min(from orelse return null, size), @min(to orelse return null, size) };
    return if (part[0] < part[1]) part else null;
}

/// The sources a selection over `range` reaches: from its first to its
/// last, and each element around one of them that is selected whole.
fn reachOf(state: *const State, range: Range) [2]usize {
    const sources = state.sources.items;
    if (sources.len == 0 or range.start.index >= sources.len) return .{ 0, 0 };
    var first = Inside.outermostOf(sources, range.start.index);
    const last = Inside.outermostOf(sources, range.end.index);
    var end = @min(last + 1, sources.len);
    if (end <= first) return .{ first, first };
    end += sources[end - 1].held;
    const head = sources[first];
    if (head.used == .all) {
        while (first > 0 and sources[first - 1].all == head.all) first -= 1;
    }
    const tail = sources[end - 1];
    if (tail.used == .all) {
        while (end < sources.len and sources[end].all == tail.all) end += 1;
    }
    return .{ first, end };
}

/// The rows of a list that a copy of `range` needs from a body: those
/// strictly between its two ends that the list's body does not declare
/// all of.
fn wantedOf(state: *const State, range: Range) ?Wanted {
    const anchor = state.anchor.?;
    const start = if (range.is_forward) anchor else state.focus;
    const end = if (range.is_forward) state.focus else anchor;
    const key = if (start.list != no_key) start.list else end.list;
    if (key == no_key) return null;
    for (state.lists.items) |list| {
        if (list.key != key) continue;
        // A selection from the edge before a row holds the row.
        const first = if (start.list == key) start.row + @intFromBool(start.element != no_key) else 0;
        const last = if (end.list == key) end.row else list.count;
        if (first >= last) return null;
        if (first >= list.rows.first and last <= list.rows.end) return null;
        return .{ .list = key, .rows = .{ .first = first, .end = last }, .target = null };
    }
    return null;
}

/// Whether both ends are in one row of a list, and neither is at its edge.
fn isInOneRow(state: *const State) bool {
    const anchor = state.anchor.?;
    const focus = state.focus;
    return anchor.list != no_key and anchor.list == focus.list and anchor.row == focus.row and anchor.element != no_key and focus.element != no_key;
}

/// Gathers the selected text, keeps it for the bodies that read it, and
/// puts it on `target`. Where rows between the ends are not declared, the
/// text goes out as far as the window has it, and the list's body is
/// asked for the rest, which the frame after its render puts in place.
fn collect(core: *Core, system: anytype, target: ?input.Selection) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    const range = rangeOf(state) orelse {
        state.wanted = null;
        return;
    };
    state.is_outdated = false;
    if (range.start.is_missing and range.end.is_missing and isInOneRow(state)) {
        // The row went with all that the selection holds, and `text` keeps it.
        state.wanted = null;
        if (target) |selection| if (state.text.items.len != 0) try core.text_input.copy(core.gpa, selection, state.text.items);
        return;
    }
    const sources = state.sources.items;
    // The focus is declared when a gesture ends, and its row is kept for
    // a copy that comes once it is not.
    const focus_place = if (range.is_forward) range.end else range.start;
    if (!focus_place.is_missing and focus_place.index < sources.len and state.wanted == null) {
        try keepRow(core, system, 1, focus_place.index, @min(focus_place.offset, std.math.maxInt(u32)));
    }
    var wanted = wantedOf(state, range);
    const answered = if (state.wanted) |waiting| waiting.is_asked else false;
    const out = &state.scratch;
    out.clearRetainingCapacity();
    const start_kept = &state.kept[@intFromBool(!range.is_forward)];
    const end_kept = &state.kept[@intFromBool(range.is_forward)];
    const reach = reachOf(state, range);
    var writer: Writer = .init(core, out, reach[0]);
    if (range.start.is_missing) try writer.block(start_kept.after.items);
    var is_provided = wanted == null;
    for (reach[0]..reach[1]) |i| {
        const source = sources[i];
        // Its paragraph writes it.
        if (source.inside != null) continue;
        if (wanted) |rows| {
            const is_listed = source.list == rows.list;
            if (is_listed and source.row >= rows.rows.first and source.row < rows.rows.end) {
                writer.skip(i);
                continue;
            }
            const is_past = if (is_listed) source.row >= rows.rows.end else i > range.start.index;
            if (!is_provided and is_past and state.provided.items.len != 0) {
                try writer.block(state.provided.items);
                is_provided = true;
            }
        }
        const bytes = try rowsOf(core, system, i);
        try writer.next(i);
        if (source.held != 0) {
            @branchHint(.unlikely);
            try writeHeld(core, system, &writer, range, i, bytes);
            continue;
        }
        var part = partOf(state, range, i, bytes.len) orelse continue;
        if (range.start.is_missing and i == range.start.index) part[0] = 0;
        if (range.end.is_missing and i == range.end.index) part[1] = @intCast(bytes.len);
        try writer.writePart(i, bytes, part);
    }
    if (!is_provided) try writer.block(state.provided.items);
    if (range.end.is_missing) try writer.block(end_kept.before.items);
    writer.finish();

    try setText(core, out.items);
    if (target) |selection| if (out.items.len != 0) try core.text_input.copy(core.gpa, selection, out.items);
    state.provided.clearRetainingCapacity();
    if (wanted != null and !answered) {
        wanted.?.target = target;
        state.wanted = wanted;
        for (state.lists.items) |list| {
            if (list.key == wanted.?.list) core.invalidate(list.view);
        }
    } else {
        state.wanted = null;
    }
}

/// Keeps `bytes` as the selected text, and runs the bodies that read it
/// when it changed.
fn setText(core: *Core, bytes: []const u8) Allocator.Error!void {
    const state = &core.selection;
    if (std.mem.eql(u8, state.text.items, bytes)) return;
    state.text.clearRetainingCapacity();
    try state.text.appendSlice(core.gpa, bytes);
    for (state.readers.items) |key| {
        if (core.by_key.get(key)) |view| core.invalidate(view);
    }
    state.readers.clearRetainingCapacity();
}

/// The accent of zui's default look, which the highlight takes where the
/// desktop names none.
const default_accent: Color = .rgb(0x2563eb);

/// The alpha of a highlight in the accent color, which the text shows
/// through, as a text field's selection does.
const highlight_alpha = 77;

/// The look of a selection in source `index`: what the sheet's `::selection`
/// rules give its element, or the accent color where they give nothing.
fn lookOf(core: *Core, index: usize) Allocator.Error!paint.Look {
    const source = core.selection.sources.items[index];
    const accent = core.preferences.accent_color orelse default_accent;
    const default: paint.Look = .{ .background = .{ .r = accent.r, .g = accent.g, .b = accent.b, .a = highlight_alpha } };
    const styles = core.styles orelse return default;
    const nodes = core.columns.items(.tape)[source.view].nodes.slice();
    const node = if (nodes.items(.kind)[source.node] == .text) nodes.items(.parent)[source.node] else source.node;
    const given = try typographic.selectionLookOf(styles, core, .{ .view = source.view, .node = node }, &core.selection.looks);
    if (given.isUnset()) return default;
    return .{
        .background = switch (given.background) {
            .color => |color| color,
            else => .transparent,
        },
        .color = switch (given.color) {
            .color => |color| color,
            else => null,
        },
    };
}

/// Puts the highlight of what is selected among the records of the scene.
fn highlight(core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    const state = &core.selection;
    const range: ?Range = if (state.isActive()) rangeOf(state) else null;
    if (range == null) {
        if (state.isActive()) {
            // An end's element is gone, and the selection with it.
            state.anchor = null;
            try setText(core, "");
        }
        if (core.scene.inserted.highlight == null) return;
    }
    const lit: *Highlight = try .of(core.gpa, &core.scene.inserted.highlight);
    lit.begin();
    if (range) |held| {
        state.looks.clearRetainingCapacity();
        const reach = reachOf(state, held);
        for (reach[0]..reach[1]) |i| try highlightSource(core, system, held, i, lit);
    }
    try lit.show(&core.scene, core.gpa);
}

/// Adds to `lit` the part of source `index` that `range` holds.
fn highlightSource(core: *Core, system: anytype, range: Range, index: usize, lit: *Highlight) @TypeOf(system.*).Error!void {
    const source = core.selection.sources.items[index];
    if (source.used == .none or !(source.is_turned or (source.visible.w > 0 and source.visible.h > 0))) return;
    const bytes = try rowsOf(core, system, index);
    var part = partOf(&core.selection, range, index, bytes.len) orelse return;
    if (range.start.is_missing and index == range.start.index) part[0] = 0;
    if (range.end.is_missing and index == range.end.index) part[1] = @intCast(bytes.len);
    const look = try lookOf(core, index);
    if (look.background.a == 0 and look.color == null) return;
    try paint.add(core, system, lit, source, bytes, part, look);
}

test {
    _ = user_select;
    _ = Highlight;
    _ = nearest;
    _ = paint;
    _ = @import("selection/paint_test.zig");
    _ = @import("selection/copy_test.zig");
    _ = @import("selection/drag_test.zig");
    _ = @import("selection/look_test.zig");
    _ = @import("selection/pointed_test.zig");
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// What the tests' views count and are told.
const Probe = struct {
    renders: u32 = 0,
    select: [3]UserSelect = .{ .auto, .auto, .auto },
};

/// Three texts, one over the other, each 20 tall with letters 10 wide, and
/// a button under them.
const Lines = struct {
    pub const Props = struct { probe: *Probe };

    pub fn render(_: *Lines, ui: *Ui, props: Props) !void {
        props.probe.renders += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        for ([_][]const u8{ "hello world", "second line", "third one" }, props.probe.select, [_]Tape.Id{ .named("first"), .named("second"), .named("third") }) |bytes, select, id| {
            const row = ui.open(.{ .id = id });
            defer ui.close(row);
            if (select != .auto) ui.styleUserSelect(select);
            ui.write(bytes, .{ .size = 20, .line_height = 20 });
        }
        const button = ui.open(.{ .id = .named("button"), .clickable = true });
        defer ui.close(button);
        ui.write("press", .{ .size = 20, .line_height = 20 });
    }
};

/// A text that wraps onto two rows, a text that mixes directions, and a
/// paragraph with an inline box among its words, each with letters 10
/// wide.
const Shapes = struct {
    pub const Props = struct {};

    pub fn render(_: *Shapes, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
        defer ui.close(page);
        ui.write("aaaa bbbb cccc dddd", .{ .id = .named("wrapped"), .size = 20, .line_height = 20, .wrap = .words, .width = .{ .fixed = 100 } });
        ui.write("ab \u{5d0}\u{5d1}\u{5d2} cd", .{ .id = .named("mixed"), .size = 20, .line_height = 20 });
        const p = ui.openParagraph(.{ .id = .named("boxed"), .width = .{ .fixed = 200 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("ab ", .{ .size = 20, .line_height = 20 });
        {
            const box = ui.open(.{ .padding = .{ .left = 10, .right = 10 } });
            defer ui.close(box);
            ui.write("xy", .{ .size = 20, .line_height = 20 });
        }
        ui.write(" cd", .{ .size = 20, .line_height = 20 });
    }
};

/// A measured list of a hundred rows, each 20 tall, that gives a copy the
/// text of the rows it does not declare.
const Listed100 = struct {
    pub const Props = struct { probe: *Probe };

    pub fn render(_: *Listed100, ui: *Ui, props: Props) !void {
        props.probe.renders += 1;
        const list = ui.measuredList(.named("list"), .{ .count = 100, .estimate = 20, .overscan = 1, .box = .{ .width = .fill, .height = .fill } });
        var buffer: [16]u8 = undefined;
        for (list.first..list.end) |i| {
            const row = ui.open(.{ .id = .index(i), .width = .fill });
            defer ui.close(row);
            ui.write(std.mem.print(&buffer, "row {d}", .{i}) catch unreachable, .{ .size = 20, .line_height = 20 });
        }
        if (ui.rowsToCopy(list)) |rows| {
            for (rows.first..rows.end) |i| ui.copyRow(list, i, std.mem.print(&buffer, "row {d}", .{i}) catch unreachable);
        }
        ui.close(list.node);
    }
};

/// Three texts in boxes that a sheet styles by class.
const Sheeted = struct {
    pub const Props = struct {};

    pub fn render(_: *Sheeted, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const names = [_][]const Tape.Class{ &.{.fromName("plain")}, &.{.fromName("off")}, &.{.fromName("marked")} };
        for ([_][]const u8{ "hello world", "second line", "third one" }, names, [_]Tape.Id{ .named("first"), .named("second"), .named("third") }) |bytes, classes, id| {
            const row = ui.open(.{ .id = id, .classes = classes });
            defer ui.close(row);
            ui.write(bytes, .{ .size = 20, .line_height = 20 });
        }
    }
};

/// A paragraph of four lines, each 20 tall with letters 10 wide, in two
/// columns 100 wide that hold two lines each.
const Columned = struct {
    pub const Props = struct {};

    const lengths: @import("style.zig").Lengths = .{ .columns = .{ .column_count = 2, .column_fill = .auto } };

    pub fn render(_: *Columned, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 40 }, .lengths = &lengths });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.write("aaaa bbbb cccc dddd eeee ffff gggg hhhh", .{ .size = 20, .line_height = 20, .wrap = .words });
    }
};

/// The two lines "aaaa" and "bbbb", with letters 10 along the line and lines
/// 20 across, in a paragraph or in a text of its own, which a sheet turns.
const Turned = struct {
    pub const Props = struct { is_paragraph: bool };

    pub fn render(_: *Turned, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const look: style.Text = .{ .size = 20, .line_height = 20, .wrap = .words };
        const box: style.Box = .{ .classes = &.{.fromName("turned")}, .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 50 } };
        if (props.is_paragraph) {
            const p = ui.openParagraph(box, .{});
            defer ui.closeParagraph(p);
            ui.write("aaaa bbbb", look);
        } else {
            const around = ui.open(box);
            defer ui.close(around);
            ui.write("aaaa bbbb", look);
        }
    }
};

/// Two texts of a page, at 10 and 70, and between them an element that opens
/// over the second and holds a text 60 under its corner: a modal dialog, or
/// one that hangs from the first text.
const Covered = struct {
    pub const Props = struct { over: *Over };
    const Over = enum { nothing, dialog, popover };

    const look: style.Text = .{ .size = 20, .line_height = 20 };
    const box: style.Box = .{ .id = .named("over"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .padding = .{ .top = 60 }, .background = .rgb(0xffffff) };

    pub fn render(_: *Covered, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 20 });
        defer ui.close(page);
        const first = ui.open(.{});
        ui.write("page one", look);
        ui.close(first);
        {
            // A clip of the page cuts nothing of what opens inside it.
            const around = ui.open(.{ .height = .{ .fixed = 0 }, .clip = true });
            defer ui.close(around);
            var over = box;
            switch (props.over.*) {
                .nothing => {},
                .dialog => {
                    const dialog = ui.openModal(over, .{});
                    defer ui.close(dialog.node);
                    ui.write("over", look);
                },
                .popover => {
                    over.position = .{ .anchored = .{ .to = first } };
                    const popover = ui.open(over);
                    defer ui.close(popover);
                    ui.write("over", look);
                },
            }
        }
        ui.write("page two", look);
    }
};

/// A scroll area 40 tall of ten texts, each 20 tall, under a text of the page,
/// in a view that places an element or none.
const Scrolled = struct {
    pub const Props = struct { has_placed: bool };

    pub fn render(_: *Scrolled, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.write("above", .{ .size = 20, .line_height = 20 });
        const list = ui.open(.{ .id = .named("list"), .height = .{ .fixed = 40 }, .width = .fill, .scroll = .vertical });
        defer ui.close(list);
        for (0..10) |i| {
            const row = ui.open(.{ .id = .index(i) });
            defer ui.close(row);
            ui.write("aaaa", .{ .size = 20, .line_height = 20 });
        }
        if (props.has_placed) ui.close(ui.open(.{ .position = .relative, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
    }
};

/// Drags from `from` to `to`, points of the window, in two moves.
fn dragBetween(w: *Harness.Driver, from: Point, to: Point) !void {
    try w.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        .{ .pointer_move = .{ .x = (from.x + to.x) / 2, .y = (from.y + to.y) / 2 } },
        .{ .pointer_move = to },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
    });
}

/// The point `x` right of the corner of the element `id` names, halfway
/// down its first row of 20.
fn pointIn(w: *Harness.Driver, id: Tape.Id, x: f32) !Point {
    const rect = (try w.find(.{ .id = id })).rect;
    return .{ .x = rect.x + x, .y = rect.y + 10 };
}

/// The text the window put on `target` since the last call. A test that
/// finds none fails, where an unwrapped null would end the test binary.
fn taken(w: *Harness.Driver, target: input.Selection) ![]const u8 {
    return w.takeCopy(target) orelse error.TestExpectedCopy;
}

/// Where each record of the highlight shows.
fn highlighted(w: *Harness.Driver) []const Highlight.Shown {
    const lit = w.window.core.scene.inserted.highlight orelse return &.{};
    return lit.shown.items;
}

/// The records of the highlight, in the coordinates of the texts.
fn highlightRecords(w: *Harness.Driver) []const scene.Record {
    const lit = w.window.core.scene.inserted.highlight orelse return &.{};
    return w.window.core.scene.segments.items[lit.segment].records.items;
}

test "a drag selects along the lines of a vertical text, and the highlight covers them where they stand (css-writing-modes-4 §3.1)" {
    const Case = struct { mode: []const u8, from: Point, to: Point, quads: [2]Rect };
    const cases = [_]Case{
        .{ .mode = "vertical-rl", .from = .{ .x = 40, .y = 31 }, .to = .{ .x = 20, .y = 29 }, .quads = .{ .{ .x = 30, .y = 30, .w = 20, .h = 20 }, .{ .x = 10, .y = 10, .w = 20, .h = 20 } } },
        .{ .mode = "vertical-lr", .from = .{ .x = 20, .y = 31 }, .to = .{ .x = 40, .y = 29 }, .quads = .{ .{ .x = 10, .y = 30, .w = 20, .h = 20 }, .{ .x = 30, .y = 10, .w = 20, .h = 20 } } },
        .{ .mode = "sideways-lr", .from = .{ .x = 20, .y = 39 }, .to = .{ .x = 40, .y = 41 }, .quads = .{ .{ .x = 10, .y = 20, .w = 20, .h = 20 }, .{ .x = 30, .y = 40, .w = 20, .h = 20 } } },
    };
    for (cases) |case| for ([_]bool{ false, true }) |is_paragraph| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var buffer: [64]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".turned {{ writing-mode: {s} }}", .{case.mode});
        const w = try harness.openWindow(Turned, .{ .is_paragraph = is_paragraph }, .{ .size = .{ .w = 100, .h = 100 }, .sheet = sheet });
        try dragBetween(w, case.from, case.to);
        try testing.expectEqualStrings("aa bb", try taken(w, .primary));
        const quads = highlighted(w);
        try testing.expectEqual(2, quads.len);
        for (case.quads, quads) |expected, quad| try testing.expectEqual(expected, quad.rect);
    };
}

test "a drag selects from the letter under the press to the one under the pointer, across texts, and a release puts it on the primary selection" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{};
    const w = try harness.openWindow(Lines, .{ .probe = &probe }, .{ .size = .{ .w = 300, .h = 200 } });

    // From before "world" to after "second".
    try dragBetween(w, try pointIn(w, .named("first"), 61), try pointIn(w, .named("second"), 59));
    try testing.expectEqualStrings("world\nsecond", try taken(w, .primary));
    try testing.expectEqualStrings("world\nsecond", w.window.core.selection.text.items);
    // One quad for each row: "world" from 70 to 120, "second" from 10 to 70.
    const quads = highlighted(w);
    try testing.expectEqual(2, quads.len);
    try testing.expectEqual(Rect{ .x = 70, .y = 10, .w = 50, .h = 20 }, quads[0].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 30, .w = 60, .h = 20 }, quads[1].rect);

    try dragBetween(w, try pointIn(w, .named("second"), 59), try pointIn(w, .named("first"), 61));
    try testing.expectEqualStrings("world\nsecond", try taken(w, .primary));

    try w.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = 200, .y = 150 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 200, .y = 150 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(0, highlighted(w).len);
    try testing.expectEqualStrings("", w.window.core.selection.text.items);
    try testing.expect(!w.window.core.after_paint.has_selection);
    try w.moveTo(.{ .x = 250, .y = 180 });
    try w.window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 250, .y = 180 }, .button = .left, .pressed = true } });
    try w.window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 250, .y = 180 }, .button = .left, .pressed = false } });
    try testing.expect(!w.window.needsFrame());
}

test "a drag across columns selects the lines between its ends, each where its column shows it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Columned, .{}, .{ .size = .{ .w = 300, .h = 200 } });

    try dragBetween(w, .{ .x = 1, .y = 30 }, .{ .x = 139, .y = 10 });
    try testing.expectEqualStrings("cccc dddd eeee", try taken(w, .primary));
    const quads = highlighted(w);
    try testing.expectEqual(2, quads.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 20, .w = 90, .h = 20 }, quads[0].rect);
    try testing.expectEqual(Rect{ .x = 100, .y = 0, .w = 40, .h = 20 }, quads[1].rect);
    // Under the last line of a column, its end is nearest.
    try dragBetween(w, .{ .x = 101, .y = 10 }, .{ .x = 199, .y = 90 });
    try testing.expectEqualStrings("eeee ffff gggg hhhh", try taken(w, .primary));
}

test "a drag that selects runs no body, lays nothing out, and damages the rows it selects and nothing else" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{};
    const w = try harness.openWindow(Lines, .{ .probe = &probe }, .{ .has_damage = true, .size = .{ .w = 300, .h = 200 } });
    try testing.expectEqual(1, probe.renders);
    const damage = &w.window.core.scene.damage;
    const top = (try w.find(.{ .id = .named("first") })).rect.y;

    const from = try pointIn(w, .named("first"), 21);
    try w.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
    });
    var total: Core.FrameStats = w.lastFrame().stats;
    damage.clear();
    // The pointer moves along the second text, from the left of where the
    // press stands to the right of it.
    for ([_]f32{ -10, 40, 80 }) |x| {
        try w.moveTo(.{ .x = from.x + x, .y = from.y + 20 });
        const stats = w.lastFrame().stats;
        try testing.expectEqual(1, w.lastFrame().frames);
        // The first move selects the end of the first text and the start
        // of the second. Each move after it changes the second alone, and
        // damages what was selected of that row and what is now.
        const hurt = damage.bounds();
        damage.clear();
        if (x < 0) {
            try testing.expectEqual(scene.PixelRect{ .x = 10, .y = @intFromFloat(top), .w = 110, .h = 40 }, hurt);
        } else {
            try testing.expectEqual(scene.PixelRect{ .x = 10, .y = @intFromFloat(top + 20), .w = @intFromFloat(x + 20), .h = 20 }, hurt);
        }
        total.views_rendered += stats.views_rendered;
        total.layouts += stats.layouts;
        total.segments_painted += stats.segments_painted;
        total.event_passes += stats.event_passes;
        total.event_views += stats.event_views;
    }
    try w.release();
    try testing.expectEqual(1, probe.renders);
    try testing.expectEqual(0, total.views_rendered);
    try testing.expectEqual(0, total.layouts);
    try testing.expectEqual(0, total.segments_painted);
    try testing.expectEqual(0, total.event_passes);
    try testing.expectEqual(0, total.event_views);
    try testing.expectEqualStrings("llo world\nsecond lin", try taken(w, .primary));
}

test "the text of a modal dialog shows its selection over the dialog, and what is behind it takes no part (HTML §6.3.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var over: Covered.Over = .dialog;
    const w = try harness.openWindow(Covered, .{ .over = &over }, .{ .size = .{ .w = 200, .h = 200 } });
    const corner = (try w.find(.{ .id = .named("over") })).rect;
    // From the padding of the dialog, level with a text of the page, to its
    // own text.
    try dragBetween(w, .{ .x = corner.x + 3, .y = corner.y + 5 }, .{ .x = corner.x + 29, .y = corner.y + 70 });
    try testing.expectEqualStrings("ove", try taken(w, .primary));
    try testing.expectEqual(1, highlighted(w).len);
    const under = highlighted(w)[0].rect;
    try testing.expectEqual(Rect{ .x = corner.x, .y = corner.y + 60, .w = 30, .h = 20 }, under);
    const records = try w.records(testing.allocator);
    defer testing.allocator.free(records);
    // It shows over the dialog and under the dialog's letters.
    const at = for (records, 0..) |record, i| {
        if (record.kind == .quad and std.meta.eql(record.rect, under)) break i;
    } else return error.TestUnexpectedResult;
    try testing.expectEqual(corner, records[at - 1].rect);
    try testing.expectEqual(4, records[at + 1 ..].len);
    for (records[at + 1 ..]) |record| try testing.expectEqual(scene.Record.Kind.glyph, record.kind);
    // Past the dialog, its end is nearest.
    try dragBetween(w, .{ .x = corner.x + 11, .y = corner.y + 70 }, .{ .x = 190, .y = 190 });
    try testing.expectEqualStrings("ver", try taken(w, .primary));
}

test "a selection of the page is none while a modal dialog is open, and shows again once it closes" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var over: Covered.Over = .nothing;
    const w = try harness.openWindow(Covered, .{ .over = &over }, .{ .size = .{ .w = 200, .h = 200 } });
    try dragBetween(w, .{ .x = 10, .y = 20 }, .{ .x = 49, .y = 20 });
    try testing.expectEqualStrings("page", try taken(w, .primary));
    for ([_]Covered.Over{ .dialog, .nothing }) |shown| {
        const is_live = shown == .nothing;
        over = shown;
        w.window.core.invalidate(Core.root);
        try w.settle();
        try testing.expectEqual(@intFromBool(is_live), highlighted(w).len);
        try testing.expect(copy(&w.window.core));
        try w.settle();
        if (is_live) try testing.expectEqualStrings("page", try taken(w, .clipboard)) else try testing.expectEqual(null, w.takeCopy(.clipboard));
    }
}

test "a drag in an open element selects its text and not one of the page under it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var over: Covered.Over = .popover;
    const w = try harness.openWindow(Covered, .{ .over = &over }, .{ .has_damage = true, .size = .{ .w = 200, .h = 200 } });
    // From where it covers a text of the page to its own text.
    try dragBetween(w, .{ .x = 13, .y = 75 }, .{ .x = 39, .y = 100 });
    try testing.expectEqualStrings("ove", try taken(w, .primary));
    // One that goes on to the page takes the texts of both.
    for (0..3) |_| {
        try dragBetween(w, .{ .x = 31, .y = 100 }, .{ .x = 29, .y = 20 });
        try testing.expectEqualStrings("ge one\nov", try taken(w, .primary));
        try testing.expectEqual(2, highlighted(w).len);
    }
    try testing.expectEqual(0, w.lastFrame().allocated_bytes);
}

test "a highlight ends where the scroll area around its text cuts it" {
    for ([_]bool{ false, true }) |has_placed| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const w = try harness.openWindow(Scrolled, .{ .has_placed = has_placed }, .{ .size = .{ .w = 200, .h = 200 } });
        try dragBetween(w, .{ .x = 10, .y = 40 }, .{ .x = 49, .y = 60 });
        try testing.expectEqual(2, highlighted(w).len);
        try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 30 });
        const quads = highlighted(w);
        try testing.expectEqual(1, quads.len);
        try testing.expectEqual(Rect{ .x = 10, .y = 30, .w = 40, .h = 10 }, quads[0].rect);
    }
}

test "a warm drag that selects allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{};
    const w = try harness.openWindow(Lines, .{ .probe = &probe }, .{ .size = .{ .w = 300, .h = 200 } });
    const from = try pointIn(w, .named("first"), 21);
    const to = try pointIn(w, .named("second"), 59);
    try dragBetween(w, from, to);
    try dragBetween(w, from, to);
    try dragBetween(w, from, to);
    try testing.expectEqual(0, w.lastFrame().allocated_bytes);
    // Nor does a frame that the selection only stands in.
    const button = (try w.find(.{ .id = .named("button") })).center();
    for (0..3) |_| {
        try w.act(&.{.{ .pointer_move = button }});
        try w.act(&.{.{ .pointer_move = to }});
    }
    w.window.core.is_stale = true;
    try w.settle();
    try testing.expectEqual(1, w.lastFrame().frames);
    try testing.expectEqual(0, w.lastFrame().allocated_bytes);
    try testing.expectEqual(2, highlighted(w).len);
}

test "a double click selects a word, a triple click the text, and a drag after either extends by that unit" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{};
    const w = try harness.openWindow(Lines, .{ .probe = &probe }, .{ .size = .{ .w = 300, .h = 200 } });

    const at = try pointIn(w, .named("first"), 75);
    const click = [_]input.Event{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    };
    try w.act(&(.{input.Event{ .pointer_move = at }} ++ click));
    try testing.expectEqual(null, w.takeCopy(.primary));
    try w.act(&click);
    try testing.expectEqualStrings("world", try taken(w, .primary));
    try w.act(&click);
    try testing.expectEqualStrings("hello world", try taken(w, .primary));

    // A press far from the last one counts from one again.
    const second = try pointIn(w, .named("second"), 25);
    const press_second = [_]input.Event{
        .{ .pointer_move = second },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = false } },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = true } },
    };
    try w.act(&press_second);
    // The second press holds "second", and the drag takes whole words:
    // back to "hello", on the row above.
    try w.moveTo(try pointIn(w, .named("first"), 25));
    try w.release();
    try testing.expectEqualStrings("hello world\nsecond", try taken(w, .primary));
}

test "Shift with a click extends the selection to the click, and the copy key puts it on the clipboard" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{};
    const w = try harness.openWindow(Lines, .{ .probe = &probe }, .{ .size = .{ .w = 300, .h = 200 } });

    const from = try pointIn(w, .named("first"), 1);
    try w.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = false } },
    });
    try w.setModifiers(.{ .shift = true });
    const to = try pointIn(w, .named("first"), 49);
    try w.act(&.{
        .{ .pointer_move = to },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
    });
    try w.setModifiers(.{});
    try testing.expectEqualStrings("hello", try taken(w, .primary));
    try testing.expectEqual(null, w.takeCopy(.clipboard));
    try w.key("ctrl+c");
    try testing.expectEqualStrings("hello", try taken(w, .clipboard));
    try testing.expectEqual(1, probe.renders);
}

test "user-select keeps a text out, takes it whole, or keeps a selection inside it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{ .select = .{ .auto, .none, .auto } };
    const w = try harness.openWindow(Lines, .{ .probe = &probe }, .{ .size = .{ .w = 300, .h = 200 } });
    const first = try pointIn(w, .named("first"), 21);
    const second = try pointIn(w, .named("second"), 29);
    const third = try pointIn(w, .named("third"), 49);

    // `none`: a selection that runs across it leaves it out, and a press
    // on it starts in the text that can be selected nearest above or
    // below, here the first.
    try dragBetween(w, first, third);
    try testing.expectEqualStrings("llo world\nthird", try taken(w, .primary));
    try testing.expectEqual(2, highlighted(w).len);
    try dragBetween(w, .{ .x = second.x, .y = second.y - 6 }, third);
    try testing.expectEqualStrings("lo world\nthird", try taken(w, .primary));

    // `all`: a selection that reaches it takes all of it.
    probe.select = .{ .auto, .all, .auto };
    w.window.core.invalidate(Core.root);
    try w.settle();
    try dragBetween(w, first, second);
    try testing.expectEqualStrings("llo world\nsecond line", try taken(w, .primary));
    // A click on it selects it, and a click elsewhere selects nothing.
    try w.act(&.{
        .{ .pointer_move = .{ .x = 250, .y = 180 } },
        .{ .pointer_button = .{ .position = .{ .x = 250, .y = 180 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 250, .y = 180 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(0, highlighted(w).len);
    try w.act(&.{
        .{ .pointer_move = second },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = false } },
    });
    try testing.expectEqualStrings("second line", try taken(w, .primary));
    try testing.expectEqual(1, highlighted(w).len);

    // `contain`: a selection that starts in it ends in it.
    probe.select = .{ .contain, .auto, .auto };
    w.window.core.invalidate(Core.root);
    try w.settle();
    try dragBetween(w, first, third);
    try testing.expectEqualStrings("llo world", try taken(w, .primary));

    // A button's label is not selectable by the look zui gives it, so a
    // drag down over it ends in the text above, and a press on the button
    // starts no selection.
    probe.select = .{ .auto, .auto, .auto };
    w.window.core.invalidate(Core.root);
    try w.settle();
    const button = try pointIn(w, .named("button"), 1);
    try dragBetween(w, try pointIn(w, .named("third"), 61), button);
    try testing.expectEqualStrings("third ", try taken(w, .primary));
    try dragBetween(w, button, first);
    try testing.expectEqual(null, w.takeCopy(.primary));
}

test "the place under a point is found on the rows of a wrapped text, in a run that reads right to left, and past a box in a paragraph" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Shapes, .{}, .{ .size = .{ .w = 300, .h = 300 } });

    // The text wraps after "bbbb": from the second word of the first row
    // to the end of the first word of the second.
    const wrapped = (try w.find(.{ .id = .named("wrapped") })).rect;
    try testing.expectEqual(40, wrapped.h);
    try dragBetween(w, .{ .x = wrapped.x + 51, .y = wrapped.y + 10 }, .{ .x = wrapped.x + 41, .y = wrapped.y + 30 });
    try testing.expectEqualStrings("bbbb cccc", try taken(w, .primary));
    var quads = highlighted(w);
    try testing.expectEqual(2, quads.len);
    // The space the first row ends in is selected and not highlighted.
    try testing.expectEqual(Rect{ .x = wrapped.x + 50, .y = wrapped.y, .w = 40, .h = 20 }, quads[0].rect);
    try testing.expectEqual(Rect{ .x = wrapped.x, .y = wrapped.y + 20, .w = 40, .h = 20 }, quads[1].rect);

    // The Hebrew letters stand from 30 to 60, the first at the right. A
    // drag from the right edge of the first to the left part of the second
    // selects the two, which stand side by side.
    const mixed = (try w.find(.{ .id = .named("mixed") })).rect;
    try dragBetween(w, .{ .x = mixed.x + 59, .y = mixed.y + 10 }, .{ .x = mixed.x + 41, .y = mixed.y + 10 });
    try testing.expectEqualStrings("\u{5d0}\u{5d1}", try taken(w, .primary));
    quads = highlighted(w);
    try testing.expectEqual(1, quads.len);
    try testing.expectEqual(Rect{ .x = mixed.x + 40, .y = mixed.y, .w = 20, .h = 20 }, quads[0].rect);
    // A drag from the Latin on the left into the Hebrew selects up to the
    // letter under the pointer in the order of the text, in two pieces.
    try dragBetween(w, .{ .x = mixed.x + 11, .y = mixed.y + 10 }, .{ .x = mixed.x + 49, .y = mixed.y + 10 });
    try testing.expectEqualStrings("b \u{5d0}", try taken(w, .primary));
    try testing.expectEqual(2, highlighted(w).len);

    // The paragraph holds an inline box whose padding takes 10 on each
    // side of "xy", so " cd" starts at 70. The place under a point counts
    // that room, and the selection runs through the box.
    const boxed = (try w.find(.{ .id = .named("boxed") })).rect;
    try dragBetween(w, .{ .x = boxed.x + 11, .y = boxed.y + 10 }, .{ .x = boxed.x + 86, .y = boxed.y + 10 });
    try testing.expectEqualStrings("b xy c", try taken(w, .primary));
    quads = highlighted(w);
    try testing.expect(quads.len >= 1);
    try testing.expectEqual(boxed.x + 10, quads[0].rect.x);
    try testing.expectEqual(boxed.x + 90, quads[quads.len - 1].rect.x + quads[quads.len - 1].rect.w);
}

/// A file name of 37 letters 10 wide in a text as wide as a page of 280,
/// which shows its end or both its ends around an ellipsis 10 wide.
const FileName = struct {
    pub const Props = struct { overflow: @import("style.zig").Text.Overflow };

    pub fn render(_: *FileName, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const row = ui.open(.{ .id = .named("name"), .width = .fill });
        defer ui.close(row);
        ui.write("holiday-video-from-the-beach-2026.mp4", .{ .size = 20, .line_height = 20, .wrap = .none, .width = .fill, .overflow = props.overflow });
    }
};

test "a selection over an ellipsis at the start or in the middle holds the bytes it hides, and a copy gives the whole text" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();

    // "holiday-video", the ellipsis from 130 to 140, and "beach-2026.mp4".
    const w = try harness.openWindow(FileName, .{ .overflow = .ellipsis_middle }, .{ .size = .{ .w = 300, .h = 100 } });
    try dragBetween(w, try pointIn(w, .named("name"), -5), try pointIn(w, .named("name"), 290));
    try testing.expectEqualStrings("holiday-video-from-the-beach-2026.mp4", try taken(w, .primary));
    try w.key("ctrl+c");
    try testing.expectEqualStrings("holiday-video-from-the-beach-2026.mp4", try taken(w, .clipboard));
    // Up to the end of the ellipsis is up to what it hides.
    try dragBetween(w, try pointIn(w, .named("name"), -5), try pointIn(w, .named("name"), 141));
    try testing.expectEqualStrings("holiday-video-from-the-", try taken(w, .primary));
    // Up to its start is up to the start it keeps.
    try dragBetween(w, try pointIn(w, .named("name"), -5), try pointIn(w, .named("name"), 129));
    try testing.expectEqualStrings("holiday-video", try taken(w, .primary));

    // The ellipsis from 0 to 10 and the last 27 letters after it.
    const start = try harness.openWindow(FileName, .{ .overflow = .ellipsis_start }, .{ .size = .{ .w = 300, .h = 100 } });
    try dragBetween(start, try pointIn(start, .named("name"), -5), try pointIn(start, .named("name"), 290));
    try testing.expectEqualStrings("holiday-video-from-the-beach-2026.mp4", try taken(start, .primary));
    try dragBetween(start, try pointIn(start, .named("name"), 11), try pointIn(start, .named("name"), 290));
    try testing.expectEqualStrings("deo-from-the-beach-2026.mp4", try taken(start, .primary));
}

test "a selection holds across rows of a measured list that scroll out, and a copy takes their text from the body" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var probe: Probe = .{};
    const w = try harness.openWindow(Listed100, .{ .probe = &probe }, .{ .size = .{ .w = 200, .h = 100 } });

    // A click at the start of row 1, then a scroll of forty rows.
    try w.act(&.{
        .{ .pointer_move = .{ .x = 1, .y = 30 } },
        .{ .pointer_button = .{ .position = .{ .x = 1, .y = 30 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 1, .y = 30 }, .button = .left, .pressed = false } },
    });
    try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 800 });
    try w.expectNoText("row 1");
    try w.expectText("row 41");
    // Shift with a click after "row " of row 41, which now stands second.
    try w.setModifiers(.{ .shift = true });
    const renders = probe.renders;
    try w.act(&.{
        .{ .pointer_move = .{ .x = 41, .y = 30 } },
        .{ .pointer_button = .{ .position = .{ .x = 41, .y = 30 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 41, .y = 30 }, .button = .left, .pressed = false } },
    });
    try w.setModifiers(.{});
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    for (1..41) |i| try expected.print(testing.allocator, "row {d}\n", .{i});
    try expected.appendSlice(testing.allocator, "row ");
    try testing.expectEqualStrings(expected.items, try taken(w, .primary));
    try testing.expectEqual(renders + 1, probe.renders);
    try testing.expectEqual(2, highlighted(w).len);

    try w.key("ctrl+c");
    try testing.expectEqualStrings(expected.items, try taken(w, .clipboard));
}

test "a sheet's user-select keeps a text out, and its ::selection rule paints the selected part" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Sheeted, .{}, .{ .size = .{ .w = 300, .h = 200 }, .sheet =
        \\.off { user-select: none }
        \\.marked::selection { background-color: #ff0000; color: #00ff00 }
    });
    try dragBetween(w, try pointIn(w, .named("first"), 21), try pointIn(w, .named("third"), 49));
    try testing.expectEqualStrings("llo world\nthird", try taken(w, .primary));
    const records = highlightRecords(w);
    // The first text takes the accent color, which the text shows over.
    try testing.expectEqual(7, records.len);
    try testing.expectEqual(scene.Record.Kind.quad, records[0].kind);
    try testing.expectEqual(Color{ .r = 0x25, .g = 0x63, .b = 0xeb, .a = highlight_alpha }, records[0].color);
    // The third takes its rule's background, and its letters the rule's
    // color, each in place of the letter in the text's own.
    const third = (try w.find(.{ .id = .named("third") })).rect;
    try testing.expectEqual(scene.Record.Kind.quad, records[1].kind);
    try testing.expectEqual(Color.rgb(0xff0000), records[1].color);
    try testing.expectEqual(Rect{ .x = third.x, .y = third.y, .w = 50, .h = 20 }, highlighted(w)[1].rect);
    for (records[2..], highlighted(w)[2..]) |record, shown| {
        try testing.expectEqual(scene.Record.Kind.glyph, record.kind);
        try testing.expectEqual(Color.rgb(0x00ff00), record.color);
        try testing.expect(shown.rect.x >= third.x and shown.rect.x + shown.rect.w <= third.x + 50);
    }
    const drawn = try w.records(testing.allocator);
    defer testing.allocator.free(drawn);
    var letters: usize = 0;
    for (drawn) |record| letters += @intFromBool(record.kind == .glyph and record.rect.y >= third.y);
    try testing.expectEqual("thirdone".len, letters);
}
