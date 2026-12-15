//! A slider: a value between two ends that a person sets by a drag of its
//! thumb, a click on its track, and the keys HTML's range input takes.
//!
//! The author keeps the value and hands it to `Ui.slider` each time its
//! body runs, as the author keeps a text field's text (`field.zig`), and
//! the `Result` says what the event this body runs for changed it to.
//!
//! A slider is four elements, each with a class that a sheet styles it by:
//!
//!     .slider            takes the focus, the pointer and the keys
//!       .slider-track    a row, or a column that fills from its foot
//!         .slider-fill   as long as the value's share of the track
//!         .slider-thumb  the row's next child, so it stands at the fill's end
//!
//! The length of the fill is the one thing zui sets, as a field of the
//! element, which a sheet's rules do not move. Everything else is the
//! sheet's: with a `padding-inline-end` on the track of the thumb's width
//! the thumb stays inside the track, as that of HTML's range input does,
//! and with a negative `margin-inline` of half its width its middle is on
//! the value. `look` is zui's own plain look, rules of the user agent
//! origin that a window's sheet holds once a body declared a slider, under
//! every rule of the program's, and a window with no sheet draws the same
//! look from fields.
//!
//! A slider reads in the direction of the elements around it: it reverses
//! its track where they declared `Ui.styleDirection` right to left, and a
//! sheet reverses it with `flex-direction`, since a row of zui's does not
//! follow `direction` by itself. The pointer and the keys ask no direction.
//! They find the value in what the last layout placed: where
//! the track's content box is, at which end of it the fill starts, and how
//! far the thumb's middle is from the fill's end. So the thumb's middle
//! comes under the pointer whatever a sheet made of the parts.
//!
//! The keys are the actions of `actions`, bound in `keymap` in the key
//! context `context`, which a window takes in its keymap as it takes
//! `field.keymap`: `zui.input.default_keymap ++ zui.slider.keymap`.
//!
//! A slider can move by itself, as the seek bar of a playing video does:
//! `Options.motion` runs its fill from the value to another over a time, as
//! an animation through keyframes that `animation.zig` steps with no body.
//! The slider keeps the animation by its key in `element_state`, from the
//! first render that moves it for as long as it is declared, and a slider
//! that never moved keeps nothing.
//!
//! `Options` is an options struct with its defaults in place, as
//! `std.json.ParseOptions` is (std/json/static.zig), and the value snaps
//! with `std.math.clamp` and `@round` as std/math.zig writes its helpers.

const std = @import("std");
const Io = std.Io;
const bidi = @import("text/bidi.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Look = @import("css/cascade/Look.zig");
const plain = @import("slider/look.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Ui = @import("Ui.zig");
const Point = geometry.Point;

/// The name of the key context a slider declares.
const context_name = "zui.slider";

/// The key context of every slider, which the bindings of `keymap` name.
pub const context: Tape.Id = .named(context_name);

/// The actions a slider takes, which a keymap binds in `context`.
pub const actions = struct {
    /// One step toward the left end, which is the least value where the
    /// slider reads left to right and the most where it reads right to
    /// left.
    pub const left: input.Action = .named(context_name ++ ".left");
    pub const right: input.Action = .named(context_name ++ ".right");
    /// One step more, whichever way the slider reads.
    pub const up: input.Action = .named(context_name ++ ".up");
    /// One step less.
    pub const down: input.Action = .named(context_name ++ ".down");
    /// `page_steps` steps more.
    pub const page_up: input.Action = .named(context_name ++ ".page_up");
    pub const page_down: input.Action = .named(context_name ++ ".page_down");
    /// To the least value.
    pub const home: input.Action = .named(context_name ++ ".home");
    /// To the most.
    pub const end: input.Action = .named(context_name ++ ".end");
};

/// The keys of HTML's range input, bound in `context`.
pub const keymap = input.keymap(.{
    .{ "left", actions.left, context_name },
    .{ "right", actions.right, context_name },
    .{ "up", actions.up, context_name },
    .{ "down", actions.down, context_name },
    .{ "page_up", actions.page_up, context_name },
    .{ "page_down", actions.page_down, context_name },
    .{ "home", actions.home, context_name },
    .{ "end", actions.end, context_name },
});

/// How many steps Page Up and Page Down move.
pub const page_steps = 10;

/// How many steps the arrows take from one end to the other of a slider
/// that names no step.
pub const default_steps = 100;

/// zui's own look of a slider: rules of the user agent origin, which every
/// rule of a program's sheet wins over, whatever its selector and its
/// layer, and which `revert` rolls back to (css-cascade-5
/// §cascading-origins). `declare` offers it, so a program names it nowhere,
/// and a sheet styles the parts from it.
pub const look: Look = .{ .css = plain.css };

/// Nothing. A program once put this text, the look in a layer, before its
/// own sheet, and one that still does gets the look once, from `look`.
pub const sheet = "";

/// The classes of the parts, which a sheet's selectors name.
pub const classes = struct {
    pub const slider: Tape.Class = .named("slider");
    pub const track: Tape.Class = .named("slider-track");
    pub const fill: Tape.Class = .named("slider-fill");
    pub const thumb: Tape.Class = .named("slider-thumb");
};

/// The ids of the parts inside a slider, by which a test or a tool finds
/// one: `.{ .id = zui.slider.ids.thumb, .in = .named("volume") }`.
pub const ids = struct {
    pub const track: Tape.Id = .named("track");
    pub const fill: Tape.Id = .named("fill");
    pub const thumb: Tape.Id = .named("thumb");
};

/// The custom states of a slider, which `:state()` names.
pub const states = struct {
    pub const vertical: Tape.Class = Tape.custom_state.named("vertical");
    pub const dragging: Tape.Class = Tape.custom_state.named("dragging");
};

pub const Orientation = enum {
    /// The value grows along the direction the elements around it read in.
    horizontal,
    /// The value grows from the foot of the slider to its head.
    vertical,
};

/// A slider that moves by itself: its fill runs from `Options.value` to
/// `to` over `duration`, at an even pace, from the render that declares
/// it. Each render that declares one starts again from the value it is
/// handed, so a body hands in where the value is now.
pub const Motion = struct {
    to: f32,
    duration: Io.Duration,
};

/// What `Ui.slider` takes beside the slider's id.
pub const Options = struct {
    /// The value the slider shows, which the author owns.
    value: f32,
    /// The value at the start of the track and at its end.
    min: f32 = 0,
    max: f32 = 1,
    /// How far apart the values are that the slider stops at, from `min`,
    /// as the `step` of HTML's range input. Zero stops anywhere, as
    /// `step="any"` does, and the arrows then move a hundredth of the way.
    step: f32 = 0,
    /// How far an arrow key moves the value, where that is another length
    /// than `step`, as the seek bar of a video stops anywhere and steps by
    /// seconds. Zero takes `step`.
    key_step: f32 = 0,
    orientation: Orientation = .horizontal,
    /// Which way a slider that lies flat reads: its value grows that way.
    /// Null takes the direction the elements around it declared with
    /// `Ui.styleDirection` in the same body, and left to right with none.
    /// A sheet whose `direction` reaches the slider says so itself, with
    /// `flex-direction: row-reverse` on `.slider-track`.
    direction: ?bidi.Direction = null,
    /// A disabled slider takes no pointer, no key and not the focus.
    disabled: bool = false,
    /// What a tool that reads the window calls the slider.
    name: []const u8 = "",
    /// What such a tool reads as its value, or null for the value's share
    /// of the way in percent.
    value_text: ?[]const u8 = null,
    /// Classes of the slider beside `slider`, such as one that tells a
    /// volume from a seek bar.
    classes: []const Tape.Class = &.{},
    /// How long the slider is in a window with no sheet, or null for the
    /// length of zui's plain look. A sheet sizes `.slider` itself, and
    /// this is not read under one.
    length: ?style.Sizing = null,
    /// Runs the fill by itself, or null for a slider that rests.
    motion: ?Motion = null,
};

/// What happened to a slider in the event its body runs for.
pub const Result = struct {
    /// The value a click, a drag or a key set, when it is another than
    /// `Options.value`. The author takes it as the value.
    changed: ?f32 = null,
    /// Whether the event is a step of a drag of the thumb.
    is_dragged: bool = false,
    /// Whether a drag is under way, as of the render before.
    is_dragging: bool = false,
    /// Whether the event ends a drag.
    was_released: bool = false,
};

/// The most classes a slider declares: `slider`, both states, and those of
/// the author.
const max_classes = 16;

/// What a slider that moves keeps: two animations through keyframes of its
/// own, of which each start takes the other, so that the box it declares
/// differs from the last and the animation starts over.
const Run = struct {
    frames: [2][2]style.Keyframe = @splat(@splat(.{ .offset = 0 })),
    keyframes: [2]style.Keyframes = @splat(.{ .frames = &.{} }),
    animations: [2]style.Animation = undefined,
    turn: u1 = 0,

    const names = [2][]const u8{ "zui-slider-run-a", "zui-slider-run-b" };

    /// Makes the next animation run the fill from share `from` to share
    /// `to` of the track over `duration`, and returns it. `run` must stay
    /// where it is while a frame may step the animation.
    fn start(run: *Run, orientation: Orientation, from: f32, to: f32, duration: Io.Duration) *const style.Animation {
        run.turn +%= 1;
        const turn = run.turn;
        for (&run.frames[turn], [2]f32{ 0, 1 }, [2]f32{ from, to }) |*frame, offset, share| {
            frame.* = .{ .offset = offset };
            switch (orientation) {
                .horizontal => frame.width = .{ .percent = share },
                .vertical => frame.height = .{ .percent = share },
            }
        }
        run.keyframes[turn] = .{ .name = names[turn], .frames = &run.frames[turn] };
        run.animations[turn] = .{
            .keyframes = &run.keyframes[turn],
            .duration = duration,
            .easing = .linear,
            .fill = .forwards,
        };
        return &run.animations[turn];
    }
};

/// Declares a slider with `id` as `Ui.slider` says.
pub fn declare(ui: *Ui, id: Tape.Id, options: Options) Result {
    const is_plain = !look.offer(ui);
    const is_vertical = options.orientation == .vertical;

    // The key the slider is about to get, which says whether its thumb is
    // dragged before the element that carries the state exists.
    const core = ui.core;
    const parent_key = if (core.open.items.len > ui.base) core.open.items[core.open.items.len - 1].key else ui.key;
    const is_dragging = id != .none and core.pointer.isDragging(Tape.hashKey(parent_key, id, 0));

    var class_buffer: [max_classes]Tape.Class = undefined;
    var class_list: std.ArrayList(Tape.Class) = .initBuffer(&class_buffer);
    class_list.appendAssumeCapacity(classes.slider);
    class_list.appendSliceAssumeCapacity(options.classes[0..@min(options.classes.len, max_classes - 3)]);
    if (is_vertical) class_list.appendAssumeCapacity(states.vertical);
    if (is_dragging) class_list.appendAssumeCapacity(states.dragging);

    var root_box: style.Box = if (is_plain) plain.root(is_vertical, options.length) else .{};
    root_box.id = id;
    root_box.classes = class_list.items;
    root_box.states = .init(.{ .disabled = options.disabled });
    root_box.clickable = true;
    root_box.draggable = true;
    root_box.focusable = true;
    root_box.key_context = context;
    const root = ui.open(root_box);
    defer ui.close(root);
    if (ui.err != null) return .{};

    var result: Result = .{};
    if (ui.mode == .event) {
        if (!options.disabled) result = react(ui, root, options);
    } else {
        // Asking runs the body again when a drag starts or ends, which is
        // when the state above changes.
        result.is_dragging = ui.isDragging(root);
        describe(ui, root, options);
    }

    const range = options.max - options.min;
    const share: f32 = if (range > 0) std.math.clamp((options.value - options.min) / range, 0, 1) else 0;

    var track_box: style.Box = if (is_plain) plain.track(is_vertical) else .{};
    track_box.id = ids.track;
    track_box.classes = &.{classes.track};
    // A track is a row whatever the sheet says, since the thumb stands at
    // the fill's end by it. Upright, it fills from its foot.
    track_box.direction = if (is_vertical) .column else .row;
    track_box.reverse = is_vertical or readsRightToLeft(ui, options);
    const track = ui.open(track_box);
    defer ui.close(track);

    var fill_box: style.Box = if (is_plain) plain.fill(is_vertical, options.disabled) else .{};
    fill_box.id = ids.fill;
    fill_box.classes = &.{classes.fill};
    if (is_vertical) fill_box.height = .{ .percent = share } else fill_box.width = .{ .percent = share };
    if (options.motion) |motion| moving: {
        if (ui.mode != .render or motion.duration.nanoseconds <= 0 or !(range > 0)) break :moving;
        const run = ui.elementState(Run, root, .{}).value orelse break :moving;
        const to = std.math.clamp((motion.to - options.min) / range, 0, 1);
        fill_box.animation = run.start(options.orientation, share, to, motion.duration);
    }
    ui.close(ui.open(fill_box));

    var thumb_box: style.Box = if (is_plain) plain.thumb(is_vertical, options.disabled, is_dragging) else .{};
    thumb_box.id = ids.thumb;
    thumb_box.classes = &.{classes.thumb};
    ui.close(ui.open(thumb_box));
    return result;
}

/// Whether the slider being declared reads right to left: as its options
/// say, or as the innermost element open around it declared with
/// `Ui.styleDirection` in the body that runs. A row does not follow the
/// direction by itself, so the track is reversed for it.
fn readsRightToLeft(ui: *const Ui, options: Options) bool {
    if (options.direction) |direction| return direction == .right_to_left;
    if (ui.directions == 0 or ui.mode != .render) return false;
    const records = ui.tape.inherited.items;
    const opened = ui.core.open.items[ui.base..];
    var at = opened.len;
    // The slider itself is the last, and declares none.
    while (at != 0) {
        at -= 1;
        const found = std.sort.binarySearch(Tape.Inherited, records, opened[at].node, orderRecord) orelse continue;
        if (records[found].direction) |direction| return direction == .right_to_left;
    }
    return false;
}

fn orderRecord(node: u32, record: Tape.Inherited) std.math.Order {
    return std.math.order(node, record.node);
}

/// Tells a tool that reads the window what the slider at `root` is. A
/// description has no value, so the name carries it.
fn describe(ui: *Ui, root: Ui.Node, options: Options) void {
    if (!ui.core.is_accessible) return;
    var buffer: [160]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    const range = options.max - options.min;
    writeName(&writer, options, if (range > 0) (options.value - options.min) / range else 0) catch {};
    ui.describe(root, .{ .role = .slider, .name = writer.buffered(), .disabled = options.disabled });
}

fn writeName(writer: *Io.Writer, options: Options, share: f32) Io.Writer.Error!void {
    if (options.name.len != 0) try writer.print("{s}, ", .{options.name});
    if (options.value_text) |text| return writer.writeAll(text);
    const percent: i32 = @round(std.math.clamp(share, 0, 1) * 100);
    try writer.print("{d} percent", .{percent});
}

/// What the event this body runs for does to the slider at `root`.
fn react(ui: *Ui, root: Ui.Node, options: Options) Result {
    var result: Result = .{};
    var next: ?f32 = null;
    if (ui.dragged(root)) |drag| {
        if (drag.button != .left) return result;
        result.is_dragged = true;
        result.is_dragging = drag.phase == .start or drag.phase == .move;
        result.was_released = drag.phase == .end;
        if (drag.phase != .cancel) {
            if (Placed.find(ui, root)) |placed| next = placed.valueAt(drag.local.position, options);
        }
    } else if (ui.clicked(root)) |click| {
        if (click.button != .left) return result;
        if (Placed.find(ui, root)) |placed| {
            if (hit.pointInElement(ui.core, ui.current, placed.root, click.position)) |local| next = placed.valueAt(local, options);
        }
    } else if (ui.takeAction(root)) |action| {
        next = afterAction(ui, root, action, options);
    }
    if (next) |value| {
        if (value != options.value) result.changed = value;
    }
    return result;
}

/// The value after `action`, or null when it is none of a slider's.
fn afterAction(ui: *Ui, root: Ui.Node, action: input.Action, options: Options) ?f32 {
    const range = options.max - options.min;
    const one: f32 = if (options.key_step > 0)
        options.key_step
    else if (options.step > 0)
        options.step
    else
        range / default_steps;
    // Left is less where the fill starts at the left.
    const leftward: f32 = if (Placed.find(ui, root)) |placed| (if (placed.starts_low) -1 else 1) else -1;
    const by: f32 = if (action == actions.left)
        leftward * one
    else if (action == actions.right)
        -leftward * one
    else if (action == actions.up)
        one
    else if (action == actions.down)
        -one
    else if (action == actions.page_up)
        page_steps * one
    else if (action == actions.page_down)
        -page_steps * one
    else if (action == actions.home)
        return options.min
    else if (action == actions.end)
        return options.max
    else
        return null;
    return snap(options.value + by, options);
}

/// `value` at the nearest stop of the slider, between its ends.
fn snap(value: f32, options: Options) f32 {
    const held = std.math.clamp(value, options.min, options.max);
    if (!(options.step > 0)) return held;
    const stops = @round((held - options.min) / options.step);
    return @min(options.min + stops * options.step, options.max);
}

/// Where the last layout put a slider's parts, in its view's coordinates.
const Placed = struct {
    /// The slider's own element in the tape its view kept.
    root: u32,
    origin: Point,
    /// The content box of the track, along the slider's axis.
    start: f32,
    length: f32,
    /// Whether the fill starts at the left of the track, or at its top.
    starts_low: bool,
    /// How far the thumb's middle is past the fill's end, toward the end
    /// of the track.
    lead: f32,
    is_vertical: bool,

    /// Finds the parts of the slider at `root`, an element of the body
    /// that runs for an event, in the tape its view's last render made.
    /// Null before a frame laid the slider out.
    fn find(ui: *Ui, root: Ui.Node) ?Placed {
        const core = ui.core;
        const views = core.views.slice();
        if (views.items(.dirty)[ui.current].layout) return null;
        const tape = &views.items(.tape)[ui.current];
        const keys = tape.nodes.items(.key);
        const at = @backingInt(root);
        // The parts are named, so their keys follow from the slider's. A
        // tape that declares what its last render declared has them right
        // after the slider, and a sheet may give any of them a box before
        // it.
        const root_key = ui.nodes.items(.key)[at];
        const track_key = Tape.hashKey(root_key, ids.track, 0);
        const root_at = indexOfKey(keys, root_key, at) orelse return null;
        const track_at = indexOfKey(keys, track_key, root_at + 1) orelse return null;
        const fill_at = indexOfKey(keys, Tape.hashKey(track_key, ids.fill, 0), track_at + 1) orelse return null;
        const thumb_at = indexOfKey(keys, Tape.hashKey(track_key, ids.thumb, 0), fill_at + 1) orelse return null;

        const rects = tape.nodes.items(.rect);
        const track_layout = tape.nodes.items(.layout)[track_at];
        const is_vertical = track_layout.direction == .column;
        const insets = track_layout.padding;
        const track = rects[track_at];
        const fill = rects[fill_at];
        const thumb = rects[thumb_at];
        const start = if (is_vertical) track.y + insets.top else track.x + insets.left;
        const length = if (is_vertical) track.h - insets.top - insets.bottom else track.w - insets.left - insets.right;
        if (!(length > 0)) return null;
        const fill_low = if (is_vertical) fill.y else fill.x;
        const fill_length = if (is_vertical) fill.h else fill.w;
        const thumb_middle = if (is_vertical) thumb.y + thumb.h / 2 else thumb.x + thumb.w / 2;
        // A fill with a length has the thumb past its end. An empty one
        // stands at the end of the track it starts from.
        const starts_low = if (fill_length > 0.5)
            thumb_middle >= fill_low + fill_length / 2
        else
            @abs(fill_low - start) <= @abs(fill_low - (start + length));
        return .{
            .root = root_at,
            .origin = .{ .x = rects[root_at].x, .y = rects[root_at].y },
            .start = start,
            .length = length,
            .starts_low = starts_low,
            .lead = if (starts_low) thumb_middle - (fill_low + fill_length) else fill_low - thumb_middle,
            .is_vertical = is_vertical,
        };
    }

    /// The value that puts the thumb's middle at `local`, a point in the
    /// slider's own coordinates.
    fn valueAt(placed: Placed, local: Point, options: Options) f32 {
        const along = if (placed.is_vertical) placed.origin.y + local.y else placed.origin.x + local.x;
        const share = if (placed.starts_low)
            (along - placed.lead - placed.start) / placed.length
        else
            (placed.start + placed.length - (along + placed.lead)) / placed.length;
        return snap(options.min + std.math.clamp(share, 0, 1) * (options.max - options.min), options);
    }
};

/// The index of `key` among `keys`, looked for from `hint` first, where a
/// tape that declares what its last render declared has it.
fn indexOfKey(keys: []const Tape.Key, key: Tape.Key, hint: usize) ?u32 {
    if (hint < keys.len and keys[hint] == key) return @intCast(hint);
    return if (std.mem.findScalar(Tape.Key, keys, key)) |found| @intCast(found) else null;
}

test {
    _ = plain;
    _ = @import("slider/test.zig");
}
