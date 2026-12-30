//! Where the pointer is, which elements it is on, and what its buttons do.
//! A press lands on the innermost clickable or draggable element and holds
//! the pointer until that button's release, which is a click with a count. A
//! move past `drag_distance` on a draggable element makes the press a drag.
//! A press of the right button goes to the innermost element whose body asks
//! for a menu, when there is one, and holds nothing.
//! Elements are kept by key, since a key outlives a render.

const std = @import("std");
const Allocator = std.mem.Allocator;
const desktop = @import("desktop.zig");
const event_pass = @import("event_pass.zig");
const field = @import("field.zig");
const focus = @import("focus.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const style = @import("style.zig");
const view = @import("view.zig");
const looks = @import("looks.zig");
const scrolling = @import("scroll.zig");
const selection = @import("selection.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Layer = @import("overlay/Layer.zig");
const tooltip = @import("overlay/tooltip.zig");
const Point = geometry.Point;
const Pointer = @This();

/// Where the pointer is, in the window's logical pixels. Null while it is
/// outside the window.
position: ?Point = null,
/// The elements the pointer is over, innermost first.
hovered: std.ArrayList(Over) = .empty,
/// Where the next `hovered` is built. After a `refresh` it holds the
/// elements the pointer was over before.
spare: std.ArrayList(Over) = .empty,
/// The press that holds the pointer, until the release of its button.
held: ?Held = null,
/// The last press that landed on an element, which the next one counts on
/// from. A drag forgets it.
last: ?Last = null,
/// Whether `last` is a press of the right button that asked for a menu and is
/// still down.
is_asking: bool = false,
/// When presses count as one click after another.
multi_click: MultiClick = .{},
/// The shape that the elements the pointer is over declare, or `.auto` where
/// none declares one, for which `Window.cursor` finds what shows.
shape: style.Cursor = .auto,
/// What the drag under way carries, and where it came from.
payload: Payload = .empty,
/// The element a drop would land on now, as `dropTarget` last found it.
drop_target: ?Ref = null,

pub const empty: Pointer = .{};

pub const Button = input.Event.Button;

/// How far from where a button went down on a draggable element, in logical
/// pixels along either axis, the pointer may move before the press is a
/// drag.
pub const drag_distance: f32 = 4;

/// How long the button that asked for a menu stays down before its release
/// chooses from it.
pub const menu_hold: std.Io.Duration = .fromMilliseconds(200);

/// When a press counts one more than the press before it.
pub const MultiClick = struct {
    /// The longest time from the press before. An `Io.Duration` would
    /// make every struct that holds a window 16-byte aligned.
    milliseconds: u32 = 500,
    /// The farthest from the press before, in logical pixels along either
    /// axis.
    distance: f32 = 4,
};

/// An element by what outlives a render: its key, and the key of the view
/// that declares it.
pub const Ref = struct {
    view: Tape.Key,
    element: Tape.Key,
};

/// An element the pointer is over, and what it declared when it was found.
pub const Over = struct {
    ref: Ref,
    flags: Tape.Target.Flags,
    handle: hit.Handle,
    /// Its place among the targets of its view then, where `locateNear`
    /// looks first.
    target: u32,

    /// Whether a press lands on it.
    fn isPressable(over: Over) bool {
        return over.flags.clickable or over.handle.draggable;
    }
};

/// A button that went down on an element and is still down.
pub const Held = struct {
    over: Over,
    button: Button,
    /// Where the button went down.
    start: Point,
    /// The press's count, which a click on release carries.
    count: u32,
    /// Where the last move of the drag put the pointer. Null until the press
    /// is a drag.
    dragged: ?Point = null,
    /// Whether the press went down on no element that takes one and
    /// selects text (`selection.zig`). `over` is then the innermost scroll
    /// container under it, which a drag near an edge scrolls, or an element
    /// that no key names, and no body hears of the press or the drag.
    selects: bool = false,
    /// The innermost element that the left button went down on, past the last
    /// that is disabled, where a rule of the sheet reads `:active`. It and the
    /// elements around it are active until the release (selectors-4 §9.2), wherever
    /// the pointer goes.
    activated: ?Ref = null,
};

const Last = struct {
    ref: Ref,
    button: Button,
    position: Point,
    /// When it went down, in nanoseconds of the window's clock. An
    /// `Io.Timestamp` would make every struct that holds a window 16-byte
    /// aligned.
    at: i64,
    count: u32,
};

/// A press and a release of a button on a clickable element.
pub const Click = struct {
    button: Button,
    /// 1 for a single click, 2 for a double click, 3 for a triple click, and
    /// on up while the presses keep coming.
    count: u32,
    /// Where the button went up, in the window's logical pixels.
    position: Point,
    /// The modifier keys held when it went up, as a click in a browser
    /// carries them, so that a body tells a click from a ctrl+click.
    mods: input.Mods = .{},
};

/// What a body learns of the pointer from `Ui.pointer`.
pub const Status = struct {
    /// Where the pointer is, in the window's logical pixels. Null while it
    /// is outside the window.
    position: ?Point,
    /// The modifier keys held.
    mods: input.Mods,
};

/// One step of a drag. Every point is in the window's logical pixels, and
/// may lie outside the window.
pub const Drag = struct {
    button: Button,
    phase: Phase,
    /// Where the button went down.
    start: Point,
    /// Where the pointer is now.
    position: Point,
    /// Where it was at the step before, or `start` at the first.
    previous: Point,
    /// The same three points in the dragged element's own coordinates.
    local: Local = .{},

    /// Points of a drag in the coordinates of the dragged element: from the
    /// top-left corner of its border box as layout placed it, through the
    /// views it is mounted in, the scroll containers and sticky elements
    /// that move it and the transforms that draw it, as the frame before
    /// the step drew them. A point that a plane would take from behind the
    /// viewer keeps the step before's.
    pub const Local = struct {
        start: Point = .{},
        position: Point = .{},
        previous: Point = .{},
    };

    pub const Phase = enum {
        /// The pointer moved far enough from `start` to make the press a
        /// drag.
        start,
        move,
        /// The button went up.
        end,
        /// The pointer left the window, or the press was lost. The drag is
        /// over and should come to nothing.
        cancel,
    };

    /// How far the pointer is from where the drag started.
    pub fn delta(drag: Drag) Point {
        return .{ .x = drag.position.x - drag.start.x, .y = drag.position.y - drag.start.y };
    }

    /// How far the pointer moved since the step before.
    pub fn step(drag: Drag) Point {
        return .{ .x = drag.position.x - drag.previous.x, .y = drag.position.y - drag.previous.y };
    }

    /// How far the pointer is from where the drag started, in the dragged
    /// element's coordinates: along its own axes, as it is turned.
    pub fn localDelta(drag: Drag) Point {
        return .{ .x = drag.local.position.x - drag.local.start.x, .y = drag.local.position.y - drag.local.start.y };
    }
};

/// What a body hears from the pointer about one element.
pub const Event = union(enum) {
    click: Click,
    drag: Drag,
    drop: Drop,
    /// A menu was asked for, at this point of the window in logical pixels.
    menu: Point,
};

/// A drop on a droppable element. Its payload is the drag's, which
/// `Ui.dropped` reads.
pub const Drop = struct {
    /// Where the pointer was, in the window's logical pixels.
    position: Point,
    kind: Payload.Kind,
};

/// Paths of files, as a drag that the system runs carries them.
pub const Files = desktop.Paths;

/// What a drag carries: a value that a body handed `Ui.carry`, or what a
/// drag that the system runs brings. It keeps its memory from one drag to
/// the next.
pub const Payload = struct {
    kind: Kind = .none,
    /// The bytes of a value, or of the text or the paths it points at.
    /// Empty for a drag that the system runs until it drops.
    bytes: std.ArrayList(u8) = .empty,
    source: Source = .window,
    /// The anchored element that shows the payload under the pointer, as
    /// `Ui.dragPreview` named it.
    preview: ?Ref = null,
    /// Whether the drag left the window and the window asks the system to
    /// carry it on, which `takeDragOut` hands over once.
    out: Out = .kept,

    pub const empty: Payload = .{};

    /// The type of a payload: `files` and `text`, which other programs
    /// read, or the hash of the name of any other type, with its top bit
    /// set so that it is neither, as `kindOf` gives it.
    pub const Kind = enum(u64) {
        none = 0,
        files = 1,
        text = 2,
        _,
    };

    pub const Source = enum {
        /// A drag of an element of this window.
        window,
        /// A drag that the system runs, which came over the window.
        system,
    };

    pub const Out = enum { kept, asked, handed };

    /// Whether another program could read it.
    pub fn isShared(payload: *const Payload) bool {
        return payload.kind == .files or payload.kind == .text;
    }
};

/// The payload's kind for a value of type `T`. Text is `[]const u8` and
/// files are `Files`, and their bytes are what they point at. Any other
/// type is copied as its bytes, so a value that points at memory must keep
/// that memory alive until the drop.
pub fn kindOf(comptime T: type) Payload.Kind {
    if (T == []const u8) return .text;
    if (T == Files) return .files;
    return @fromBackingInt(std.hash.Wyhash.hash(0, @typeName(T)) | (1 << 63));
}

/// The payload as a value of type `T`, which must be the type it was
/// carried as. Text and files point into the payload, which holds them
/// until the drag ends.
pub fn payloadAs(payload: *const Payload, comptime T: type) T {
    std.safety.assert(payload.kind == kindOf(T));
    const bytes = payload.bytes.items;
    if (T == []const u8) return bytes;
    if (T == Files) return .{ .bytes = bytes };
    return std.mem.bytesToValue(T, bytes[0..@sizeOf(T)]);
}

/// The bytes a payload of the value at `value` keeps.
pub fn bytesOf(comptime T: type, value: *const T) []const u8 {
    if (T == []const u8) return value.*;
    if (T == Files) return value.bytes;
    return std.mem.asBytes(value);
}

/// What a window hands the system when a drag of text or files leaves it.
/// The bytes are the payload's, and hold until the drag ends.
pub const DragOut = struct {
    offer: input.Event.Offer,
    bytes: []const u8,
};

/// An event and the key of the element it is for, as an event pass brings
/// it.
pub const Delivered = struct {
    target: Tape.Key,
    event: Event,
};

pub fn deinit(pointer: *Pointer, gpa: Allocator) void {
    pointer.hovered.deinit(gpa);
    pointer.spare.deinit(gpa);
    pointer.payload.bytes.deinit(gpa);
    pointer.* = undefined;
}

/// Whether a drag that carries a payload of `kind` is over the element with
/// `key`, and a drop now would land on it.
pub fn isDragOver(pointer: *const Pointer, key: Tape.Key, kind: Payload.Kind) bool {
    const target = pointer.drop_target orelse return false;
    return target.element == key and pointer.payload.kind == kind;
}

/// Gives the drag of the element with `key` a payload of `kind` whose bytes
/// are `bytes`, in place of any it had. A drag of another element, or none,
/// takes nothing.
pub fn carry(core: *Core, key: Tape.Key, kind: Payload.Kind, bytes: []const u8) Allocator.Error!void {
    const pointer = &core.pointer;
    const held = pointer.held orelse return;
    if (held.dragged == null or held.over.ref.element != key) return;
    const payload = &pointer.payload;
    payload.bytes.clearRetainingCapacity();
    try payload.bytes.appendSlice(core.gpa, bytes);
    payload.kind = kind;
    payload.source = .window;
    payload.out = .kept;
    findDropTarget(core);
}

/// Names the anchored element with `ref` as what shows the payload of the
/// drag under way, which follows the pointer from now until the drag ends.
pub fn setPreview(core: *Core, ref: Ref) void {
    const payload = &core.pointer.payload;
    if (payload.kind == .none or payload.source != .window) return;
    payload.preview = ref;
}

/// How far the preview of the drag under way has moved from where its body
/// placed it, which is how far the pointer moved since the drag started.
/// Null when no element shows the payload.
pub fn previewShift(pointer: *const Pointer) ?Point {
    _ = pointer.payload.preview orelse return null;
    const held = pointer.held orelse return null;
    const at = held.dragged orelse return null;
    return .{ .x = at.x - held.start.x, .y = at.y - held.start.y };
}

/// What to hand the system when a drag of text or files has left the
/// window since the last call, once a drag. The app's loop takes it after
/// each event and hands it to the platform's `startDrag`.
pub fn takeDragOut(pointer: *Pointer) ?DragOut {
    const payload = &pointer.payload;
    if (payload.out != .asked) return null;
    payload.out = .handed;
    const offer: input.Event.Offer = if (payload.kind == .files) .files else .text;
    return .{ .offer = offer, .bytes = payload.bytes.items };
}

/// A drag that the system runs is over the window at `at` and carries
/// `offer`.
pub fn dragOver(core: *Core, at: Point, offer: input.Event.Offer) Allocator.Error!void {
    const payload = &core.pointer.payload;
    const kind = systemKind(offer);
    if (payload.source != .system or payload.kind != kind) {
        payload.* = .{ .bytes = payload.bytes, .kind = kind, .source = .system };
        payload.bytes.clearRetainingCapacity();
    }
    try place(core, at);
    findDropTarget(core);
}

/// The drag that the system runs left the window, or ended elsewhere.
pub fn dragLeave(core: *Core) Allocator.Error!void {
    if (core.pointer.payload.source != .system) return;
    clearPayload(core);
    try place(core, null);
}

/// A drag that the system runs dropped `dropped` on the window. The
/// innermost droppable element under it hears it in an event pass.
pub fn drop(core: *Core, dropped: input.Event.Drop) Allocator.Error!void {
    const pointer = &core.pointer;
    // A drop comes after the drag's last move, but a platform may send it
    // alone.
    try dragOver(core, dropped.position, dropped.offer);
    try pointer.payload.bytes.appendSlice(core.gpa, dropped.bytes);
    try deliverDrop(core, dropped.position);
    clearPayload(core);
    try place(core, null);
}

/// The kind of payload a drag that the system runs carries.
fn systemKind(offer: input.Event.Offer) Payload.Kind {
    return switch (offer) {
        .files => .files,
        .text => .text,
    };
}

/// The element a drop would land on: the innermost droppable element the
/// pointer is over, while a drag carries a payload. A text field is one for
/// text.
fn dropTarget(core: *const Core) ?Over {
    const pointer = &core.pointer;
    const kind = pointer.payload.kind;
    if (kind == .none) return null;
    for (pointer.hovered.items) |over| {
        if (over.flags.droppable or (kind == .text and core.text_fields.states.contains(over.ref.element))) return over;
    }
    return null;
}

/// Finds the element a drop would land on again, and runs the bodies that
/// asked about it when it changed: the one it leaves and the one it
/// reaches, as a look runs the body of an element the pointer leaves. A
/// text field shows where in it the text would drop.
fn findDropTarget(core: *Core) void {
    const pointer = &core.pointer;
    const next: ?Ref = if (dropTarget(core)) |over| over.ref else null;
    const over_text: ?Tape.Key = if (next != null and pointer.payload.kind == .text) next.?.element else null;
    field.showDrop(core, over_text, pointer.position orelse .{});
    if (std.meta.eql(next, pointer.drop_target)) return;
    if (pointer.drop_target) |left| core.wakeWatching(left.view, .{ .drag = true });
    if (next) |reached| core.wakeWatching(reached.view, .{ .drag = true });
    pointer.drop_target = next;
}

/// Runs the event pass of a drop at `at` on the element a drop lands on,
/// if there is one.
fn deliverDrop(core: *Core, at: Point) Allocator.Error!void {
    const pointer = &core.pointer;
    const over = dropTarget(core) orelse return;
    const target = locate(core, over.ref) orelse return;
    try event_pass.run(core, target.view, .{ .pointer = .{
        .target = over.ref.element,
        .event = .{ .drop = .{ .position = at, .kind = pointer.payload.kind } },
    } });
}

/// Ends what the drag carried, and runs the bodies that asked about the
/// element it was over.
fn clearPayload(core: *Core) void {
    const payload = &core.pointer.payload;
    if (payload.preview != null) core.is_stale = true;
    payload.* = .{ .bytes = payload.bytes };
    payload.bytes.clearRetainingCapacity();
    findDropTarget(core);
}

/// Whether the pointer is on the element with `key` or on an element
/// declared inside it.
pub fn isOver(pointer: *const Pointer, key: Tape.Key) bool {
    for (pointer.hovered.items) |over| {
        if (over.ref.element == key) return true;
    }
    return false;
}

/// Whether the left button went down on the element with `key`, is still
/// down, and the pointer is still on the element.
pub fn isPressing(pointer: *const Pointer, key: Tape.Key) bool {
    const held = pointer.held orelse return false;
    return held.button == .left and held.over.ref.element == key and pointer.isOver(key);
}

/// Whether a drag of the element with `key` is under way.
pub fn isDragging(pointer: *const Pointer, key: Tape.Key) bool {
    const held = pointer.held orelse return false;
    return held.dragged != null and held.over.ref.element == key;
}

/// Where the element `ref` names is now. Null when its view is gone or the
/// view's last render left the element out.
pub fn locate(core: *const Core, ref: Ref) ?hit.Hit {
    const index = core.by_key.get(ref.view) orelse return null;
    const tape = &core.columns.items(.tape)[index];
    const keys = tape.nodes.items(.key);
    for (tape.targets.items, 0..) |target, i| {
        if (keys[target.node] == ref.element) return .{ .view = index, .target = @intCast(i) };
    }
    return null;
}

/// `locate` for an element that was the target `near` of its view, which it
/// still is unless the view rendered other targets before it.
pub inline fn locateNear(core: *const Core, ref: Ref, near: u32) ?hit.Hit {
    const index = core.by_key.get(ref.view) orelse return null;
    const tape = &core.columns.items(.tape)[index];
    const targets = tape.targets.items;
    if (near < targets.len and tape.nodes.items(.key)[targets[near].node] == ref.element) return .{ .view = index, .target = near };
    return locateAgain(core, ref);
}

/// `locate` out of line, for the few times that an element is elsewhere.
noinline fn locateAgain(core: *const Core, ref: Ref) ?hit.Hit {
    @branchHint(.unlikely);
    return locate(core, ref);
}

/// The pointer moved to `to`, or left the window when `to` is null. While a
/// drag lasts, the dragged element's body hears the move. Inline, and tests
/// for a press before it calls `follow`, since the window moves the pointer
/// from two places and a call cost each move 13 to 24 instructions.
pub inline fn move(core: *Core, to: ?Point) Allocator.Error!void {
    try place(core, to);
    if (to) |point| if (core.pointer.held != null) try follow(core, point);
}

/// Button `button` went down at `at`, in a window that is laid out.
pub fn press(core: *Core, at: Point, button: Button) Allocator.Error!void {
    try place(core, at);
    const pointer = &core.pointer;
    if (pointer.held) |held| {
        if (held.button != button) return;
        // The release of the press before never came.
        try letGo(core, .cancel);
    }
    pointer.is_asking = false;
    if (button == .right and try askForMenu(core, at)) return;
    if (pointer.innermostPressable()) |over| {
        const now: i64 = @intCast(core.now.nanoseconds);
        const count = pointer.countPress(over.ref, button, at, now);
        pointer.held = .{ .over = over, .button = button, .start = at, .count = count };
        pointer.last = .{ .ref = over.ref, .button = button, .position = at, .at = now, .count = count };
        if (button == .left) {
            activate(core);
            updateElement(core, over, .{ .press = true });
            // A window has one selection, as a document has, and the field
            // takes it.
            if (core.text_fields.states.contains(over.ref.element)) selection.clear(core);
        }
    } else {
        pointer.last = null;
        if (button == .left) try pressText(core, at);
    }
    if (button == .left) try focus.pointerPressed(core);
}

/// Asks for a menu at `at`, where a press of the right button has dismissed
/// another. The press does nothing else.
pub fn askAgain(core: *Core, at: Point) Allocator.Error!void {
    try place(core, at);
    if (core.pointer.held == null) _ = try askForMenu(core, at);
}

/// Tells the innermost element the pointer is over whose body asks for a
/// menu that one was asked for at `at`, as a browser sends `contextmenu`
/// outward from the innermost element. False when no body asks.
fn askForMenu(core: *Core, at: Point) Allocator.Error!bool {
    const pointer = &core.pointer;
    const over = for (pointer.hovered.items) |over| {
        if (over.flags.menu) break over;
    } else return false;
    const target = locate(core, over.ref) orelse return false;
    pointer.last = .{ .ref = over.ref, .button = .right, .position = at, .at = @intCast(core.now.nanoseconds), .count = 0 };
    pointer.is_asking = true;
    try event_pass.run(core, target.view, .{ .pointer = .{ .target = over.ref.element, .event = .{ .menu = at } } });
    return true;
}

/// The right button that asked for a menu went up at `at`. On an element of
/// the menu, away from the press, that is a click there, so that a menu can be
/// chosen from with one press. A press let go at once chooses nothing.
fn chooseAsked(core: *Core, at: Point) Allocator.Error!void {
    const pointer = &core.pointer;
    pointer.is_asking = false;
    const asked = pointer.last orelse return;
    if (core.now.nanoseconds - asked.at < menu_hold.nanoseconds) return;
    if (@abs(at.x - asked.position.x) <= drag_distance and @abs(at.y - asked.position.y) <= drag_distance) return;
    const over = pointer.innermostPressable() orelse return;
    if (!over.flags.clickable) return;
    const target = locate(core, over.ref) orelse return;
    if (!Layer.isInOneWithout(core, target, locate(core, asked.ref))) return;
    try event_pass.run(core, target.view, .{ .pointer = .{
        .target = over.ref.element,
        .event = .{ .click = .{ .button = .left, .count = 1, .position = at, .mods = core.modifiers } },
    } });
}

/// Has the rules for `:active` follow the press of the left button that is now
/// held. A sheet with no such rule pays a test for it.
inline fn activate(core: *Core) void {
    const styles = core.styles orelse return;
    if (styles.readsPress()) activateInnermost(core);
}

noinline fn activateInnermost(core: *Core) void {
    const hovered = core.pointer.hovered.items;
    // HTML gives `:active` to no disabled control.
    var innermost: usize = 0;
    for (hovered, 1..) |over, around| {
        const at = locateNear(core, over.ref, over.target) orelse continue;
        const tape = &core.columns.items(.tape)[at.view];
        if (tape.declaredBy(tape.targets.items[at.target].node).states.contains(.disabled)) innermost = around;
    }
    if (innermost == hovered.len) return;
    const over = hovered[innermost];
    core.pointer.held.?.activated = over.ref;
    looks.refresh(core, over.ref, over.target);
}

/// Starts or extends a selection of text with a press of the left button
/// at `at` that no element takes. The press is held as any other, so that
/// a move follows it with the test every move makes already.
fn pressText(core: *Core, at: Point) Allocator.Error!void {
    var over: Over = .{ .ref = .{ .view = @fromBackingInt(0), .element = @fromBackingInt(0) }, .flags = .{}, .handle = .{}, .target = 0 };
    if (hit.find(core, at, .{ .scrolls = true })) |found| {
        over.ref = .{ .view = core.views.items(.key)[found.view], .element = hit.keyOf(core, found) };
        over.flags = .{ .scrolls = true };
        over.target = found.target;
    }
    core.pointer.held = .{ .over = over, .button = .left, .start = at, .count = 1, .selects = true };
    activate(core);
    try selection.press(core, at, core.modifiers.shift);
}

/// A wheel or a touchpad scrolled by `delta` with the pointer at `at`.
///
/// Each axis of the scroll goes to the innermost element under the pointer
/// that takes it, from the one on top that asks for scrolling out to the
/// window. A scroll container takes an axis it can still move along in the
/// direction of the scroll, and moves its children by all of it, as far as
/// they reach. A container that cannot move along an axis passes it on,
/// unless its `overscroll-behavior` keeps it (css-overscroll-behavior-1
/// §3). An element that is `scrollable` takes whatever is left, in an
/// event pass, and nothing past it takes anything.
///
/// Returns `error.NotLaidOut`, and scrolls nothing, when the window waits
/// for a layout, which the hit test needs.
pub fn scroll(core: *Core, at: Point, delta: Point) (Allocator.Error || error{NotLaidOut})!void {
    try place(core, at);
    const top = hit.find(core, at, .{ .scrollable = true, .scrolls = true }) orelse
        return if (hit.isBlind(core)) error.NotLaidOut else {};
    var rest = delta;
    var reader: ?hit.Hit = null;
    var ancestors: hit.Ancestors = .init(core, top);
    while (ancestors.next()) |each| {
        const tape = &core.columns.items(.tape)[each.view];
        const flags = tape.targets.items[each.target].flags;
        if (flags.scrolls) {
            const clip = tape.clipOf(tape.targets.items[each.target].node).?;
            const entry = tape.clips.items[clip];
            var offset = entry.offset;
            if (rest.x != 0 and entry.clamp(.{ .x = offset.x + rest.x, .y = offset.y }).x != offset.x) {
                offset.x += rest.x;
                rest.x = 0;
            }
            if (rest.y != 0 and entry.clamp(.{ .x = offset.x, .y = offset.y + rest.y }).y != offset.y) {
                offset.y += rest.y;
                rest.y = 0;
            }
            // The frame that follows finds again what the pointer is over.
            _ = core.scrollTo(each.view, clip, offset);
        }
        if (flags.scrollable) {
            reader = each;
            break;
        }
        if (rest.x == 0 and rest.y == 0) break;
        // What is left is what a container at its end could not take. Asked here,
        // after the scroll that moved its container has left the walk, so that such
        // a scroll pays nothing for it.
        if (flags.scrolls) {
            const kept = scrolling.keptBy(core, each);
            if (kept.x) rest.x = 0;
            if (kept.y) rest.y = 0;
        }
    }
    const target = reader orelse return;
    if (rest.x == 0 and rest.y == 0) return;
    try event_pass.run(core, target.view, .{ .scroll = .{ .target = hit.keyOf(core, target), .delta = rest } });
}

/// The element that a scroll at `at` starts from, or null when none there
/// takes one. The window is laid out.
pub fn scrolledAt(core: *const Core, at: Point) ?Over {
    const found = hit.find(core, at, .{ .scrollable = true, .scrolls = true }) orelse return null;
    return .{
        .ref = .{ .view = core.views.items(.key)[found.view], .element = hit.keyOf(core, found) },
        .flags = .{ .scrolls = true },
        .handle = .{},
        .target = found.target,
    };
}

/// As `scroll`, for a scroll that tells what scrolled and that starts from
/// `over`, which `scrolledAt` found before the pointer moved to `at`: a
/// rule for `:hover` may ask for a layout, until which a test finds
/// nothing. `chain` hears which container took each axis. When `chain` is a
/// probe, the walk scrolls nothing and tells no body: it only finds where a
/// scroll that way would go. The walk is written out twice, since sharing
/// it with `scroll` cost each frame of the scroll scenes ten instructions
/// in `Window.dispatch`.
pub fn scrollChained(core: *Core, over: ?Over, at: Point, delta: Point, chain: *scrolling.Chain) Allocator.Error!void {
    const is_probe = chain.is_probe;
    if (!is_probe) try place(core, at);
    const found = over orelse return;
    // The rule may also have added a target before this one.
    const top = locateNear(core, found.ref, found.target) orelse return;
    var rest = delta;
    var reader: ?hit.Hit = null;
    var ancestors: hit.Ancestors = .init(core, top);
    while (ancestors.next()) |each| {
        const tape = &core.views.items(.tape)[each.view];
        const flags = tape.targets.items[each.target].flags;
        if (flags.scrolls) {
            const clip = tape.clipOf(tape.targets.items[each.target].node).?;
            const entry = tape.clips.items[clip];
            var offset = entry.offset;
            if (rest.x != 0) {
                if (entry.clamp(.{ .x = offset.x + rest.x, .y = offset.y }).x != offset.x) {
                    offset.x += rest.x;
                    rest.x = 0;
                    chain.x = .{ .view = each.view, .clip = clip };
                } else if (scrolling.contains(core, entry.key).x) rest.x = 0;
            }
            if (rest.y != 0) {
                if (entry.clamp(.{ .x = offset.x, .y = offset.y + rest.y }).y != offset.y) {
                    offset.y += rest.y;
                    rest.y = 0;
                    chain.y = .{ .view = each.view, .clip = clip };
                } else if (scrolling.contains(core, entry.key).y) rest.y = 0;
            }
            if (!is_probe) _ = core.scrollTo(each.view, clip, offset);
        }
        if (flags.scrollable) {
            reader = each;
            break;
        }
        if (rest.x == 0 and rest.y == 0) break;
    }
    if (is_probe) return;
    const target = reader orelse return;
    if (rest.x == 0 and rest.y == 0) return;
    try event_pass.run(core, target.view, .{ .scroll = .{ .target = hit.keyOf(core, target), .delta = rest } });
}

/// Button `button` went up at `at`. When it went down on a clickable element
/// that is the innermost one a press lands on under the pointer now, and
/// the press did not become a drag, that is a click, and the bodies on the
/// way to the element's view run for it. The release of a drag ends it, and
/// that of a press that asked for a menu may choose from it. The window is
/// laid out, as for `press`.
pub fn release(core: *Core, at: Point, button: Button) Allocator.Error!void {
    try place(core, at);
    const pointer = &core.pointer;
    if (button == .right and pointer.is_asking) return chooseAsked(core, at);
    const held = pointer.held orelse return;
    if (held.button != button) return;
    if (held.dragged != null) return letGo(core, .end);
    try letGo(core, null);

    if (!held.over.flags.clickable) return;
    const target = locate(core, held.over.ref) orelse return;
    const now = pointer.innermostPressable() orelse return;
    if (!std.meta.eql(now.ref, held.over.ref)) return;
    try event_pass.run(core, target.view, .{ .pointer = .{
        .target = held.over.ref.element,
        .event = .{ .click = .{ .button = button, .count = held.count, .position = at, .mods = core.modifiers } },
    } });
}

/// The pointer left the window. A press that was held is over, and a drag
/// is cancelled: the release that would end it goes to whatever took the
/// pointer away.
pub fn leave(core: *Core) Allocator.Error!void {
    try place(core, null);
    core.pointer.is_asking = false;
    if (core.pointer.held != null) try letGo(core, .cancel);
}

/// Ends the press that is held. A drag ends with a last step of `phase`,
/// at where the pointer is, or where the drag left it when the pointer is
/// outside the window.
fn letGo(core: *Core, phase: ?Drag.Phase) Allocator.Error!void {
    const pointer = &core.pointer;
    const held = pointer.held.?;
    pointer.held = null;
    if (held.activated) |ref| looks.refresh(core, ref, held.over.target);
    if (held.selects) return selection.release(core);
    if (held.button == .left) updateElement(core, held.over, .{ .press = true });
    const previous = held.dragged orelse return;
    wake(core, held.over, .{ .drag = true });
    resolveShape(core);
    var last = held;
    last.dragged = pointer.position orelse previous;
    const carries = pointer.payload.kind != .none and pointer.payload.source == .window;
    if (carries and phase.? == .end) {
        if (pointer.position) |at| try deliverDrop(core, at);
    }
    try deliverDrag(core, last, phase.?, previous);
    if (carries) clearPayload(core);
}

/// Follows the pointer to `point` with the press that is held: makes it a
/// drag once it has moved far enough on a draggable element, and tells the
/// dragged element's body of each move.
fn follow(core: *Core, point: Point) Allocator.Error!void {
    const pointer = &core.pointer;
    const held = if (pointer.held) |*held| held else return;
    if (held.selects) {
        if (held.dragged) |previous| {
            if (std.meta.eql(previous, point)) return;
        }
        held.dragged = point;
        return selection.drag(core, point);
    }
    if (held.dragged) |previous| {
        if (std.meta.eql(previous, point)) return;
        held.dragged = point;
        const payload = &pointer.payload;
        if (payload.preview != null) core.is_stale = true;
        if (payload.out == .kept and payload.source == .window and payload.isShared() and !isInside(core, point)) payload.out = .asked;
        return deliverDrag(core, held.*, .move, previous);
    }
    if (!held.over.handle.draggable) return;
    if (@abs(point.x - held.start.x) <= drag_distance and @abs(point.y - held.start.y) <= drag_distance) return;
    held.dragged = point;
    pointer.last = null;
    const started = held.*;
    wake(core, started.over, .{ .drag = true });
    resolveShape(core);
    try deliverDrag(core, started, .start, started.start);
}

fn deliverDrag(core: *Core, held: Held, phase: Drag.Phase, previous: Point) Allocator.Error!void {
    const target = locate(core, held.over.ref) orelse return;
    var drag: Drag = .{ .button = held.button, .phase = phase, .start = held.start, .position = held.dragged.?, .previous = previous };
    const node = core.views.items(.tape)[target.view].targets.items[target.target].node;
    drag.local.start = hit.pointInElement(core, target.view, node, drag.start) orelse drag.local.start;
    drag.local.previous = hit.pointInElement(core, target.view, node, drag.previous) orelse drag.local.start;
    drag.local.position = hit.pointInElement(core, target.view, node, drag.position) orelse drag.local.previous;
    try event_pass.run(core, target.view, .{ .pointer = .{
        .target = held.over.ref.element,
        .event = .{ .drag = drag },
    } });
}

/// Whether `point` is inside the window.
fn isInside(core: *const Core, point: Point) bool {
    const size = core.scene.viewport;
    return point.x >= 0 and point.y >= 0 and point.x < size.w and point.y < size.h;
}

/// The count of a press of `button` on `ref` at `at` and `now`.
fn countPress(pointer: *const Pointer, ref: Ref, button: Button, at: Point, now: i64) u32 {
    const last = pointer.last orelse return 1;
    if (!std.meta.eql(last.ref, ref) or last.button != button) return 1;
    if (now - last.at > @as(i64, pointer.multi_click.milliseconds) * std.time.ns_per_ms) return 1;
    const distance = pointer.multi_click.distance;
    if (@abs(at.x - last.position.x) > distance or @abs(at.y - last.position.y) > distance) return 1;
    return last.count + 1;
}

/// Whether a press of the left button goes to the text under the pointer: no
/// element there takes it, and no press is held but one that selects.
pub fn isFree(pointer: *const Pointer) bool {
    if (pointer.held) |held| if (!held.selects) return false;
    return pointer.innermostPressable() == null;
}

/// The innermost element the pointer is over that a press lands on.
fn innermostPressable(pointer: *const Pointer) ?Over {
    for (pointer.hovered.items) |over| {
        if (over.isPressable()) return over;
    }
    return null;
}

/// Puts the pointer at `to`, or outside the window when `to` is null.
fn place(core: *Core, to: ?Point) Allocator.Error!void {
    core.pointer.position = to;
    try refresh(core);
}

/// Finds again which elements the pointer is over, rewrites the record of
/// every element whose look that changes, and finds the pointer's shape.
/// When memory runs out, the pointer is over what it was over before, and
/// so it is until the next layout in a window that waits for one.
pub fn refresh(core: *Core) Allocator.Error!void {
    const pointer = &core.pointer;
    if (pointer.position == null and pointer.hovered.items.len == 0) return;

    pointer.spare.clearRetainingCapacity();
    if (pointer.position) |point| {
        var found: ?hit.Hit = undefined;
        if (core.overlays.open.items.len != 0) {
            @branchHint(.unlikely);
            found = try findAmongOpen(core, point);
        } else found = hit.findBelow(core, point, .pointer);
        if (found) |top| {
            const keys = core.columns.items(.key);
            var ancestors: hit.Ancestors = .init(core, top);
            while (ancestors.next()) |at| {
                const tape = &core.columns.items(.tape)[at.view];
                const target = tape.targets.items[at.target];
                try pointer.spare.append(core.gpa, .{
                    .ref = .{ .view = keys[at.view], .element = hit.keyOf(core, at) },
                    .flags = target.flags,
                    .handle = if (target.flags.handle) hit.handleOf(tape, target.node) else .{},
                    .target = at.target,
                });
            }
            if (core.overlays.has_backdrop) cutAtModal(core, &pointer.spare);
        }
    }
    // The list that is about to be the spare gets as much room, so that
    // going back to elements this deep allocates nothing.
    try pointer.hovered.ensureTotalCapacity(core.gpa, pointer.spare.items.len);
    std.mem.swap(std.ArrayList(Over), &pointer.hovered, &pointer.spare);
    // Asked only when the pointer left everything, since a scroll that moves
    // nothing under it comes here twice a frame.
    if (pointer.spare.items.len != 0 and pointer.hovered.items.len == 0 and pointer.position != null and hit.isBlind(core)) {
        std.mem.swap(std.ArrayList(Over), &pointer.hovered, &pointer.spare);
        return;
    }

    // An element the pointer left goes back to rest, and one it is on shows
    // its look, which a paint since the last refresh may have undone.
    for (pointer.spare.items) |over| {
        restyle(core, over);
        if (!pointer.isOver(over.ref.element)) wake(core, over, .{ .hover = true });
    }
    for (pointer.hovered.items) |over| {
        restyle(core, over);
        if (!contains(pointer.spare.items, over.ref.element)) wake(core, over, .{ .hover = true });
    }
    if (pointer.held) |held| {
        restyle(core, held.over);
        // A body that asks whether the element is pressed runs again only
        // when the pointer went onto it or off it, or it would run for the
        // frame it renders in, and for the next, without end.
        const key = held.over.ref.element;
        if (held.button == .left and contains(pointer.spare.items, key) != pointer.isOver(key)) wake(core, held.over, .{ .press = true });
    }
    // The shape follows the elements the pointer is over, and what they
    // declared, unless a drag lasts, whose element may declare another
    // shape at any render.
    const is_dragging = if (pointer.held) |held| held.dragged != null else false;
    if (is_dragging or !isSame(pointer.hovered.items, pointer.spare.items)) {
        resolveShape(core);
        // A drag that the system runs finds its target as each of its
        // events places the pointer.
        if (is_dragging) findDropTarget(core);
        // A tooltip whose element is no longer under the pointer stops,
        // as when a modal dialog covers it.
        try tooltip.refresh(core);
    }
}

/// `hit.find` while an anchored element is open. Where the pointer is on one and
/// nothing in it takes it, the elements around that are added to those the pointer
/// is over, since a selector finds each hovered (selectors-4 §9.1). A press reaches
/// none of them, and none gives the pointer its shape.
noinline fn findAmongOpen(core: *Core, point: Point) Allocator.Error!?hit.Hit {
    if (hit.find(core, point, .pointer)) |found| return found;
    const views = core.columns;
    const spare = &core.pointer.spare;
    var around = hit.aroundOpen(core, point) orelse return null;
    while (around.next()) |at| {
        // With a second caller, `append` would no longer be inlined in `refresh`.
        try spare.ensureUnusedCapacity(core.gpa, 1);
        spare.appendAssumeCapacity(.{
            .ref = .{ .view = views.items(.key)[at.view], .element = hit.keyOf(core, at) },
            .flags = views.items(.tape)[at.view].targets.items[at.target].flags.intersectWith(.shown),
            .handle = .{},
            .target = at.target,
        });
    }
    return null;
}

/// Leaves out of `overs`, the elements under the pointer from the
/// innermost out, those outside the modal dialog that src/modal.zig
/// declares last, which HTML makes inert: a press on the dialog presses
/// no element around it, and no element around it shows the pointer over
/// it. A window that shows no such dialog never calls this.
fn cutAtModal(core: *const Core, overs: *std.ArrayList(Over)) void {
    const modal = Layer.modalOf(core) orelse return;
    for (overs.items, 0..) |over, i| {
        if (over.ref.view == modal.view_key and over.ref.element == modal.key) {
            overs.items.len = i + 1;
            return;
        }
    }
}

/// Whether `a` and `b` hold the same elements in the same order, each with
/// what it declared.
fn isSame(a: []const Over, b: []const Over) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (!std.meta.eql(left.ref, right.ref) or left.flags != right.flags or left.handle != right.handle) return false;
    }
    return true;
}

/// Sets `shape` from the dragged element while a drag lasts, and from the
/// elements the pointer is over otherwise.
fn resolveShape(core: *Core) void {
    const pointer = &core.pointer;
    pointer.shape = shape: {
        if (pointer.held) |held| {
            if (held.dragged != null) {
                if (locate(core, held.over.ref)) |at| break :shape shapeAround(core, at);
            }
        }
        for (pointer.hovered.items) |over| {
            if (over.handle.cursor != .auto) break :shape over.handle.cursor;
        }
        break :shape .auto;
    };
}

/// The shape of the innermost element from `at` out to the window that
/// declares one, or `.auto`.
fn shapeAround(core: *const Core, at: hit.Hit) style.Cursor {
    var ancestors: hit.Ancestors = .init(core, at);
    while (ancestors.next()) |each| {
        const tape = &core.views.items(.tape)[each.view];
        const target = tape.targets.items[each.target];
        if (!target.flags.handle) continue;
        const cursor = hit.handleOf(tape, target.node).cursor;
        if (cursor != .auto) return cursor;
    }
    return .auto;
}

fn contains(list: []const Over, key: Tape.Key) bool {
    for (list) |over| {
        if (over.ref.element == key) return true;
    }
    return false;
}

/// The state `what` of `over`'s element may have changed: rewrites its
/// record, and runs its view's body if the body asked about that state.
fn updateElement(core: *Core, over: Over, what: view.Watches) void {
    restyle(core, over);
    wake(core, over, what);
}

fn wake(core: *Core, over: Over, what: view.Watches) void {
    core.wakeWatching(over.ref.view, what);
}

/// Rewrites the record of `over`'s element to what the element shows now.
fn restyle(core: *Core, over: Over) void {
    if (over.flags.hasAny(.looks)) looks.refresh(core, over.ref, over.target);
}

const testing = std.testing;
const Ui = @import("Ui.zig");
const TestWindow = @import("testing.zig").Window;
const Record = @import("scene.zig").Record;
const Color = geometry.Color;
const FrameStats = Core.FrameStats;

const paint = struct {
    const bar: Color = .rgb(0x101010);
    const rest: Color = .rgb(0x202020);
    const rest_edge: Color = .rgb(0x303030);
    const hover: Color = .rgb(0x404040);
    const active: Color = .rgb(0x505050);
    const active_edge: Color = .rgb(0x606060);
    const plain: Color = .rgb(0x707070);
};

/// A bar with four boxes in a row, each 30 by 20 and 10 apart from x = 10:
/// a button with a hover and an active look, a ghost that paints nothing at
/// rest, a box with both looks that is not clickable, and a plain one.
const Toolbar = struct {
    pub const Props = struct {
        runs: *u32,
        /// Puts a spacer this wide before the boxes.
        shift: *const f32,
    };

    pub fn render(_: *Toolbar, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const bar = ui.open(.{ .direction = .row, .width = .fill, .height = .{ .fixed = 40 }, .padding = .all(10), .gap = 10, .background = paint.bar });
        defer ui.close(bar);
        if (props.shift.* > 0) ui.close(ui.open(.{ .width = .{ .fixed = props.shift.* - 10 }, .height = .{ .fixed = 20 } }));
        ui.close(ui.open(.{
            .id = .named("save"),
            .width = .{ .fixed = 30 },
            .height = .{ .fixed = 20 },
            .background = paint.rest,
            .border = .{ .widths = .all(1), .color = paint.rest_edge },
            .hover = .{ .background = paint.hover },
            .active = .{ .background = paint.active, .border_color = paint.active_edge },
            .clickable = true,
        }));
        ui.close(ui.open(.{ .id = .named("ghost"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .hover = .{ .background = paint.hover } }));
        ui.close(ui.open(.{ .id = .named("inert"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = paint.rest, .hover = .{ .background = paint.hover }, .active = .{ .background = paint.active } }));
        ui.close(ui.open(.{ .id = .named("plain"), .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = paint.plain }));
    }
};

/// A window on a toolbar, with what its tests read.
const Bench = struct {
    window: TestWindow,
    runs: u32 = 0,
    shift: f32 = 0,

    /// The records of the bar, the button, the ghost, the inert box and the
    /// plain one, in that order.
    const Records = [5]Record;

    fn init(bench: *Bench, gpa: Allocator) !void {
        bench.* = .{ .window = undefined };
        bench.window = try .init(gpa, testing.io, Toolbar, .{ .runs = &bench.runs, .shift = &bench.shift }, .{ .size = .{ .w = 200, .h = 40 } });
    }

    fn records(bench: *Bench) !Records {
        const all = try bench.window.renderer.records(testing.allocator);
        defer testing.allocator.free(all);
        try testing.expectEqual(5, all.len);
        return all[0..5].*;
    }

    fn moveTo(bench: *Bench, x: f32, y: f32) !void {
        try bench.window.dispatch(.{ .pointer_move = .{ .x = x, .y = y } });
    }

    fn button(bench: *Bench, x: f32, y: f32, pressed: bool) !void {
        try bench.window.dispatch(.{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .left, .pressed = pressed } });
    }
};

/// The indices at which two lists of records differ.
fn expectChanged(expected: []const usize, before: Bench.Records, after: Bench.Records) !void {
    var changed: [before.len]usize = undefined;
    var count: usize = 0;
    for (before, after, 0..) |was, is, i| {
        if (std.meta.eql(was, is)) continue;
        changed[count] = i;
        count += 1;
    }
    try testing.expectEqualSlices(usize, expected, changed[0..count]);
}

test "the pointer on an element rewrites that element's record, and runs no body and no layout" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();
    try testing.expectEqual(paint.rest, rest[1].color);

    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, window.core.stats);
    try testing.expectEqual(1, bench.runs);
    try testing.expectEqual(2, window.renderer.draws);
    const hovered = try bench.records();
    try expectChanged(&.{1}, rest, hovered);
    try testing.expectEqual(paint.hover, hovered[1].color);
    try testing.expectEqual(rest[1].rect, hovered[1].rect);
    try testing.expectEqual(paint.rest_edge, hovered[1].border_color);
    try testing.expectEqual(rest[1].b, hovered[1].b);

    try bench.moveTo(5, 5);
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, window.core.stats);
    try testing.expectEqual(1, bench.runs);
    try testing.expectEqual(rest, try bench.records());
}

test "a move that changes no look leaves nothing to draw" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    try testing.expect(!window.needsFrame());

    try bench.moveTo(5, 5);
    try bench.moveTo(140, 20);
    try testing.expect(!window.needsFrame());
    try window.frame();
    try testing.expectEqual(FrameStats{}, window.core.stats);
    try testing.expectEqual(1, window.renderer.draws);

    try bench.moveTo(20, 20);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expect(!window.needsFrame());
    try bench.moveTo(25, 15);
    try testing.expect(!window.needsFrame());
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
}

test "an element that paints nothing at rest has a record for its hover look to fill" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();
    try testing.expectEqual(Color.transparent, rest[2].color);
    try testing.expectEqual(geometry.Rect{ .x = 50, .y = 10, .w = 30, .h = 20 }, rest[2].rect);

    try bench.moveTo(60, 20);
    try window.frame();
    const hovered = try bench.records();
    try expectChanged(&.{2}, rest, hovered);
    try testing.expectEqual(paint.hover, hovered[2].color);
}

test "an element with no look paints only what it shows, clickable or not" {
    const Areas = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const column = ui.open(.{ .width = .fill, .height = .fill, .clickable = true });
            defer ui.close(column);
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .clickable = true }));
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = paint.plain, .clickable = true }));
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .hover = .{ .background = paint.hover } }));
        }
    };

    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Areas, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(paint.plain, records[0].color);
    try testing.expectEqual(Color.transparent, records[1].color);

    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 10, .y = 10 }, .button = .left, .pressed = true } });
    try testing.expect(!window.needsFrame());
}

test "a press shows the active look while the pointer stays on the element" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();

    try bench.button(20, 20, true);
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 2 }, window.core.stats);
    const pressed = try bench.records();
    try expectChanged(&.{1}, rest, pressed);
    try testing.expectEqual(paint.active, pressed[1].color);
    try testing.expectEqual(paint.active_edge, pressed[1].border_color);

    try bench.moveTo(60, 20);
    try window.frame();
    const dragged = try bench.records();
    try expectChanged(&.{2}, rest, dragged);
    try testing.expectEqual(paint.hover, dragged[2].color);

    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expectEqual(pressed, try bench.records());

    try bench.button(20, 20, false);
    try window.frame();
    const released = try bench.records();
    try expectChanged(&.{1}, rest, released);
    try testing.expectEqual(paint.hover, released[1].color);
    try testing.expectEqual(3, bench.runs);
}

test "a press on an element that is not clickable presses nothing" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();

    try bench.button(100, 20, true);
    try window.frame();
    const down = try bench.records();
    try expectChanged(&.{3}, rest, down);
    try testing.expectEqual(paint.hover, down[3].color);
    try testing.expect(window.core.pointer.held.?.selects);
    try testing.expectEqual(@as(Tape.Key, @fromBackingInt(0)), window.core.pointer.held.?.over.ref.element);
}

test "the pointer leaving the window puts every look back, and ends a press" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const rest = try bench.records();

    try bench.button(20, 20, true);
    try window.dispatch(.pointer_leave);
    try window.frame();
    try testing.expectEqual(rest, try bench.records());

    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expectEqual(paint.hover, (try bench.records())[1].color);
}

test "a view that renders again keeps the look of the element under the pointer" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    try bench.button(20, 20, true);
    try window.frame();
    const pressed = try bench.records();

    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, bench.runs);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 5, .segments_painted = 1, .placements = 1, .records_patched = 1 }, window.core.stats);
    try testing.expectEqual(pressed, try bench.records());
}

test "an element that moves out from under a still pointer loses its look, and the one that moves in gains its own" {
    var bench: Bench = undefined;
    try bench.init(testing.allocator);
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    try bench.moveTo(60, 20);
    try window.frame();
    try testing.expectEqual(paint.hover, (try bench.records())[2].color);

    bench.shift = 40;
    window.invalidate();
    try window.frame();
    const shifted = try bench.records();
    try testing.expectEqual(geometry.Rect{ .x = 50, .y = 10, .w = 30, .h = 20 }, shifted[1].rect);
    try testing.expectEqual(paint.hover, shifted[1].color);
    try testing.expectEqual(Color.transparent, shifted[2].color);
}

/// Rows that are views. Each slot has a hover look, and each row holds a
/// button with one of its own.
const List = struct {
    pub const Props = struct { rows: *const u32 };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(list);
        for (0..props.rows.*) |row| {
            _ = ui.mount(Row, .{}, .{ .id = .index(row), .width = .fill, .padding = .all(5), .background = paint.bar, .hover = .{ .background = paint.plain } });
        }
    }

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = paint.rest, .hover = .{ .background = paint.hover } }));
        }
    };
};

test "every element around the pointer shows its hover look, through the slot of its view" {
    const gpa = testing.allocator;
    var rows: u32 = 2;
    var window: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(gpa);
    defer gpa.free(rest);
    try testing.expectEqual(4, rest.len);
    const generations = .{ window.core.scene.segments.items[1].generation, window.core.scene.segments.items[2].generation };

    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 30 } });
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 2 }, window.core.stats);
    const hovered = try window.renderer.records(gpa);
    defer gpa.free(hovered);
    try testing.expectEqual(rest[0], hovered[0]);
    try testing.expectEqual(rest[1], hovered[1]);
    try testing.expectEqual(paint.plain, hovered[2].color);
    try testing.expectEqual(paint.hover, hovered[3].color);
    try testing.expectEqual(generations[0], window.core.scene.segments.items[1].generation);
    try testing.expect(generations[1] != window.core.scene.segments.items[2].generation);

    try window.dispatch(.{ .pointer_move = .{ .x = 2, .y = 22 } });
    try window.frame();
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, window.core.stats);
    const beside = try window.renderer.records(gpa);
    defer gpa.free(beside);
    try testing.expectEqual(paint.plain, beside[2].color);
    try testing.expectEqual(paint.rest, beside[3].color);
}

test "a view that goes away under the pointer takes its hover with it" {
    const gpa = testing.allocator;
    var rows: u32 = 2;
    var window: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 30 } });
    try window.frame();
    try testing.expectEqual(2, window.core.pointer.hovered.items.len);

    rows = 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, window.core.pointer.hovered.items.len);
    try testing.expectEqual(2, window.renderer.count());

    rows = 2;
    window.invalidate();
    try window.frame();
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(paint.plain, records[2].color);
    try testing.expectEqual(paint.hover, records[3].color);
}

test "a warm frame after a hover allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var bench: Bench = undefined;
    try bench.init(failing.allocator());
    defer bench.window.deinit();
    const window = &bench.window;
    try window.frame();
    const cold = failing;
    try bench.moveTo(20, 20);
    try window.frame();
    try testing.expect(failing.allocations > cold.allocations);
    try bench.button(20, 20, true);
    try bench.button(20, 20, false);
    try window.frame();

    const before = failing;
    for ([_][2]f32{ .{ 60, 20 }, .{ 20, 20 }, .{ 5, 5 }, .{ 20, 20 } }) |to| {
        try bench.moveTo(to[0], to[1]);
        try window.frame();
        try testing.expect(window.core.stats.records_patched > 0);
    }
    try bench.button(20, 20, true);
    try window.frame();
    try bench.button(20, 20, false);
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
}

const Harness = @import("testing.zig").Harness;
const Mat4 = @import("space.zig").Mat4;
const Rect = geometry.Rect;

/// A bar 20 high over a list that takes the rest of a window 100 by 120:
/// ten clickable rows 30 high in a scroll container whose border is 2. The
/// list's clip is 96 by 96 from (2, 22), and its content is 300 high, so it
/// scrolls by at most 204.
const Feed = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        clicks: [10]u32 = @splat(0),
        runs: u32 = 0,
        /// Whether the body asks where the list is, and what it read.
        reads: bool = false,
        read: Point = .{},
        shows_list: bool = true,
        /// Where the body scrolls the list to while it renders.
        jump: ?f32 = null,
    };

    pub fn render(_: *Feed, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const bar = ui.open(.{ .id = .named("bar"), .width = .fill, .height = .{ .fixed = 20 }, .background = paint.bar, .clickable = true });
        const top = ui.wasClicked(bar);
        ui.close(bar);
        if (!state.shows_list) return;
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .border = .{ .widths = .all(2), .color = paint.rest_edge } });
        defer ui.close(list);
        if (state.reads) state.read = ui.scrollOffset(list);
        if (state.jump) |y| ui.scrollTo(list, .{ .y = y });
        if (top) ui.scrollTo(list, .{});
        for (&state.clicks, 0..) |*clicks, i| {
            const row = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = paint.rest, .hover = .{ .background = paint.hover }, .clickable = true });
            defer ui.close(row);
            if (ui.wasClicked(row)) clicks.* += 1;
        }
    }
};

const list_clip: Rect = .{ .x = 2, .y = 22, .w = 96, .h = 96 };

fn openFeed(harness: *Harness, state: *Feed.State) !*Harness.Driver {
    return harness.openWindow(Feed, .{ .state = state }, .{ .size = .{ .w = 100, .h = 120 } });
}

/// Where the rows of a feed are drawn, from the top of the first.
fn expectRowsAt(driver: *const Harness.Driver, first: f32) !void {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(12, records.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 100, .h = 20 }, records[0].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 20, .w = 100, .h = 100 }, records[1].rect);
    for (records[2..], 0..) |record, i| {
        try testing.expectEqual(Rect{ .x = 2, .y = first + (30 * @as(f32, @floatFromInt(i))), .w = 96, .h = 30 }, record.rect);
    }
}

fn click(driver: *Harness.Driver, x: f32, y: f32) !void {
    const at: Point = .{ .x = x, .y = y };
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
}

test "a scroll moves the content by its delta, and runs no body and lays out nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    try expectRowsAt(feed, 22);

    try feed.scroll(.{ .id = .named("list") }, .{ .y = 25 });
    try testing.expectEqual(Point{ .y = 25 }, try feed.scrollOffset(.{ .id = .named("list") }));
    try expectRowsAt(feed, -3);
    const frame = feed.lastFrame();
    try testing.expectEqual(1, frame.frames);
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.stats.layouts);
    try testing.expectEqual(0, frame.stats.segments_painted);
    try testing.expectEqual(0, frame.stats.event_passes);
    try testing.expectEqual(1, state.runs);
}

test "a scroll container's clip holds its content inside its border" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    try feed.scroll(.{ .id = .named("list") }, .{ .y = 25 });

    const placed = try feed.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    const window: Rect = .{ .w = 100, .h = 120 };
    try testing.expectEqual(window, placed[0].clip);
    try testing.expectEqual(window, placed[1].clip);
    for (placed[2..]) |row| try testing.expectEqual(list_clip, row.clip);
    try testing.expectEqual(Rect{ .x = 2, .y = 22, .w = 96, .h = 5 }, placed[2].shown());
    try testing.expectEqual(Rect{ .x = 2, .y = 87, .w = 96, .h = 30 }, placed[5].shown());
    try testing.expectEqual(Rect{ .x = 2, .y = 117, .w = 96, .h = 1 }, placed[6].shown());
    try testing.expectEqual(0, placed[7].shown().h);
}

test "a scroll stops where the content ends, and one past it does nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    const list: Harness.Target = .{ .id = .named("list") };

    try feed.scroll(list, .{ .y = 1000 });
    try testing.expectEqual(Point{ .y = 204 }, try feed.scrollOffset(list));
    try expectRowsAt(feed, 22 - 204);
    try feed.scroll(list, .{ .y = 10 });
    try testing.expectEqual(0, feed.lastFrame().frames);
    try feed.scroll(list, .{ .x = 10 });
    try testing.expectEqual(0, feed.lastFrame().frames);
    try feed.scroll(list, .{ .y = -1000 });
    try testing.expectEqual(Point{}, try feed.scrollOffset(list));
    try expectRowsAt(feed, 22);
}

test "after a scroll, a click lands on the row now under the pointer, and nothing outside the clip takes one" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    try feed.scroll(.{ .id = .named("list") }, .{ .y = 25 });

    try click(feed, 50, 70);
    try testing.expectEqualSlices(u32, &.{ 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 }, &state.clicks);
    try click(feed, 50, 10);
    try testing.expectEqualSlices(u32, &.{ 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 }, &state.clicks);
    try click(feed, 50, 24);
    try testing.expectEqualSlices(u32, &.{ 1, 0, 1, 0, 0, 0, 0, 0, 0, 0 }, &state.clicks);
}

test "the row under a pointer that stays shows its hover look as the content moves under it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    try feed.act(&.{.{ .pointer_move = .{ .x = 50, .y = 70 } }});
    var records = try feed.records(testing.allocator);
    try testing.expectEqual(paint.hover, records[3].color);
    testing.allocator.free(records);

    try feed.scroll(.{ .id = .named("list") }, .{ .y = 25 });
    records = try feed.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(paint.rest, records[3].color);
    try testing.expectEqual(paint.hover, records[4].color);
    try testing.expectEqual(0, feed.lastFrame().stats.views_rendered);
}

test "a warm frame after a scroll allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    const list: Harness.Target = .{ .id = .named("list") };
    try feed.scroll(list, .{ .y = 25 });
    try testing.expect(feed.lastFrame().allocations > 0);
    for ([_]f32{ 10, -5, 60, -90 }) |delta| {
        try feed.scroll(list, .{ .y = delta });
        try testing.expectEqual(1, feed.lastFrame().frames);
        try testing.expectEqual(0, feed.lastFrame().allocated_bytes);
    }
}

test "a render keeps the offset, and a render that leaves the container out drops it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const feed = try openFeed(&harness, &state);
    const list: Harness.Target = .{ .id = .named("list") };
    try feed.scroll(list, .{ .y = 25 });

    feed.window.invalidate();
    try feed.settle();
    try testing.expectEqual(2, state.runs);
    try testing.expectEqual(Point{ .y = 25 }, try feed.scrollOffset(list));
    try expectRowsAt(feed, -3);

    state.shows_list = false;
    feed.window.invalidate();
    try feed.settle();
    state.shows_list = true;
    feed.window.invalidate();
    try feed.settle();
    try testing.expectEqual(Point{}, try feed.scrollOffset(list));
    try expectRowsAt(feed, 22);
}

test "a body that asks where a container is runs again when it scrolls" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{ .reads = true };
    const feed = try openFeed(&harness, &state);
    try testing.expectEqual(1, state.runs);

    try feed.scroll(.{ .id = .named("list") }, .{ .y = 25 });
    try testing.expectEqual(2, state.runs);
    try testing.expectEqual(Point{ .y = 25 }, state.read);
    try testing.expectEqual(1, feed.lastFrame().stats.views_rendered);
    try expectRowsAt(feed, -3);
}

test "code scrolls a container while it renders and when it reacts to a click" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{ .jump = 60 };
    const feed = try openFeed(&harness, &state);
    const list: Harness.Target = .{ .id = .named("list") };
    try testing.expectEqual(Point{ .y = 60 }, try feed.scrollOffset(list));
    try expectRowsAt(feed, 22 - 60);

    state.jump = 1000;
    feed.window.invalidate();
    try feed.settle();
    try testing.expectEqual(Point{ .y = 204 }, try feed.scrollOffset(list));

    state.jump = null;
    try feed.click(.{ .id = .named("bar") });
    try testing.expectEqual(Point{}, try feed.scrollOffset(list));
    try expectRowsAt(feed, 22);
}

/// A column that scrolls in a window 100 by 100: a bar 40 high, a list 50
/// high of five rows 20 high that scrolls too, and five boxes 40 high. The
/// column scrolls by at most 190 and the list by at most 50.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const outer = ui.scroll(.{ .id = .named("outer"), .width = .fill, .height = .fill });
        defer ui.close(outer);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .background = paint.bar }));
        const inner = ui.scroll(.{ .id = .named("inner"), .width = .fill, .height = .{ .fixed = 50 } });
        for (0..5) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = paint.rest }));
        ui.close(inner);
        for (0..5) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .background = paint.plain }));
    }
};

test "of nested scroll containers, the innermost that can still move takes the scroll" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const nested = try harness.openWindow(Nested, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    const outer: Harness.Target = .{ .id = .named("outer") };
    const inner: Harness.Target = .{ .id = .named("inner") };

    try nested.scroll(inner, .{ .y = 30 });
    try testing.expectEqual(Point{ .y = 30 }, try nested.scrollOffset(inner));
    try testing.expectEqual(Point{}, try nested.scrollOffset(outer));
    try nested.scroll(inner, .{ .y = 100 });
    try testing.expectEqual(Point{ .y = 50 }, try nested.scrollOffset(inner));
    try testing.expectEqual(Point{}, try nested.scrollOffset(outer));
    try nested.scroll(inner, .{ .y = 10 });
    try testing.expectEqual(Point{ .y = 50 }, try nested.scrollOffset(inner));
    try testing.expectEqual(Point{ .y = 10 }, try nested.scrollOffset(outer));
    try nested.scroll(inner, .{ .y = -5 });
    try testing.expectEqual(Point{ .y = 45 }, try nested.scrollOffset(inner));
    try testing.expectEqual(Point{ .y = 10 }, try nested.scrollOffset(outer));

    const placed = try nested.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    try testing.expectEqual(Rect{ .y = 30, .w = 100, .h = 50 }, placed[1].clip);
    try testing.expectEqual(Rect{ .y = 30 - 45, .w = 100, .h = 20 }, placed[1].record.rect);
}

/// A row that scrolls to the side in a window 100 by 100, around a column
/// 60 wide that scrolls up and down and a box 200 wide.
const Crossed = struct {
    pub const Props = struct {};

    pub fn render(_: *Crossed, ui: *Ui, _: Props) !void {
        const wide = ui.scroll(.{ .id = .named("wide"), .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(wide);
        const tall = ui.scroll(.{ .id = .named("tall"), .width = .{ .fixed = 60 }, .height = .fill });
        for (0..5) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .background = paint.rest }));
        ui.close(tall);
        ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 10 }, .background = paint.plain }));
    }
};

test "each axis of a scroll goes to the innermost container that can move along it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const crossed = try harness.openWindow(Crossed, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try crossed.act(&.{.{ .scroll = .{ .position = .{ .x = 30, .y = 50 }, .delta = .{ .x = 10, .y = 15 } } }});
    try testing.expectEqual(Point{ .y = 15 }, try crossed.scrollOffset(.{ .id = .named("tall") }));
    try testing.expectEqual(Point{ .x = 10 }, try crossed.scrollOffset(.{ .id = .named("wide") }));
}

/// A pane that reads the wheel itself, around a list 50 high of five rows
/// 20 high that scrolls up and down.
const Reader = struct {
    pub const Props = struct { heard: *Point };

    pub fn render(_: *Reader, ui: *Ui, props: Props) !void {
        const pane = ui.open(.{ .id = .named("pane"), .width = .fill, .height = .fill, .scrollable = true });
        defer ui.close(pane);
        if (ui.scrollDelta(pane)) |delta| props.heard.* = .{ .x = props.heard.x + delta.x, .y = props.heard.y + delta.y };
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 50 } });
        defer ui.close(list);
        for (0..5) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = paint.rest }));
    }
};

test "an element that reads the wheel hears what the containers inside it did not take" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Point = .{};
    const reader = try harness.openWindow(Reader, .{ .heard = &heard }, .{ .size = .{ .w = 100, .h = 100 } });
    const list: Harness.Target = .{ .id = .named("list") };

    try reader.scroll(list, .{ .x = 4, .y = 10 });
    try testing.expectEqual(Point{ .x = 4 }, heard);
    try testing.expectEqual(Point{ .y = 10 }, try reader.scrollOffset(list));
    try reader.scroll(list, .{ .y = 100 });
    try testing.expectEqual(Point{ .x = 4 }, heard);
    try reader.scroll(list, .{ .y = 7 });
    try testing.expectEqual(Point{ .x = 4, .y = 7 }, heard);
    try testing.expectEqual(Point{ .y = 50 }, try reader.scrollOffset(list));
}

/// A box 50 by 30 that clips a child 80 by 60, and a slot 40 by 20 that
/// clips a view 70 by 50, side by side from (10, 10).
const Clipped = struct {
    pub const Props = struct {};

    pub fn render(_: *Clipped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("box"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 30 }, .clip = true });
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .background = paint.rest }));
        ui.close(box);
        _ = ui.mount(Large, .{}, .{ .id = .named("slot"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clip = true });
    }

    const Large = struct {
        pub const Props = struct {};

        pub fn render(_: *Large, ui: *Ui, _: Large.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 50 }, .background = paint.plain }));
        }
    };
};

test "a box or a slot that clips cuts what is inside it, and does not scroll" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const clipped = try harness.openWindow(Clipped, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    const placed = try clipped.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    try testing.expectEqual(2, placed.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 50, .h = 30 }, placed[0].shown());
    try testing.expectEqual(Rect{ .x = 70, .y = 10, .w = 40, .h = 20 }, placed[1].shown());

    try clipped.scroll(.{ .id = .named("box") }, .{ .y = 10 });
    try testing.expectEqual(0, clipped.lastFrame().frames);
}

/// A bar 20 high over a view whose first element is a scroll container
/// that fills the slot below the bar, in a window 100 by 120. The view
/// holds twenty rows 30 high.
const Shell = struct {
    pub const Props = struct {};

    pub fn render(_: *Shell, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = paint.bar }));
        _ = ui.mount(Pane, .{}, .{ .id = .named("pane"), .width = .fill, .height = .fill });
    }

    const Pane = struct {
        pub const Props = struct {};

        pub fn render(_: *Pane, ui: *Ui, _: Pane.Props) !void {
            const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill });
            defer ui.close(list);
            for (0..20) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 30 }, .background = paint.rest }));
        }
    };
};

test "a view whose first element scrolls is as tall as its slot, and scrolls in it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const shell = try harness.openWindow(Shell, .{}, .{ .size = .{ .w = 100, .h = 120 } });
    const list: Harness.Target = .{ .id = .named("list") };
    try testing.expectEqual(Rect{ .y = 20, .w = 100, .h = 100 }, (try shell.find(list)).rect);

    try shell.scroll(list, .{ .y = 1000 });
    try testing.expectEqual(Point{ .y = 500 }, try shell.scrollOffset(list));
    try testing.expectEqual(0, shell.lastFrame().stats.views_rendered);
    const placed = try shell.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    try testing.expectEqual(Rect{ .y = 20, .w = 100, .h = 100 }, placed[placed.len - 1].clip);
    try testing.expectEqual(Rect{ .y = 90, .w = 100, .h = 30 }, placed[placed.len - 1].record.rect);
}

/// What `Canvas` hears, element by element.
const Heard = struct {
    runs: u32 = 0,
    /// Every click on the link, and how many of them `wasClicked` saw.
    clicks: [8]Click = undefined,
    clicks_len: usize = 0,
    link_was_clicked: u32 = 0,
    /// The clicks on the handle and on the plain box.
    handle_clicks: u32 = 0,
    plain_clicks: u32 = 0,
    /// The count of the last click on the handle.
    handle_last_count: u32 = 0,
    /// Every step of a drag of the handle.
    drags: [16]Drag = undefined,
    drags_len: usize = 0,
    /// What `isDragging` said the last time the body rendered, when it
    /// asks.
    was_dragging: bool = false,

    fn heardClicks(heard: *const Heard) []const Click {
        return heard.clicks[0..heard.clicks_len];
    }

    fn heardDrags(heard: *const Heard) []const Drag {
        return heard.drags[0..heard.drags_len];
    }
};

/// A row in a window 300 by 80 of four boxes 60 by 60, 10 apart from
/// x = 10, at y = 10: a clickable link with a pointing hand and a clickable
/// box 20 by 20 inside it at its corner, a label with an I-beam and nothing
/// else, a handle that can be dragged and clicked, with an open hand at
/// rest and a closed one while dragged, and a plain clickable box. Only the
/// link paints, so its record is the first.
const Canvas = struct {
    dragging: bool = false,

    pub const Props = struct {
        heard: *Heard,
        /// Whether the body asks `isDragging`.
        asks: bool = false,
    };

    const rest: Color = .rgb(0x224466);
    const pressed: Color = .rgb(0x113355);

    pub fn render(canvas: *Canvas, ui: *Ui, props: Props) !void {
        const heard = props.heard;
        heard.runs += 1;
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
        defer ui.close(row);

        const link = ui.open(.{ .id = .named("link"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = rest, .active = .{ .background = pressed }, .clickable = true, .cursor = .pointer });
        ui.close(ui.open(.{ .id = .named("inner"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true }));
        ui.close(link);
        if (ui.clicked(link)) |each| {
            heard.clicks[heard.clicks_len] = each;
            heard.clicks_len += 1;
        }
        if (ui.wasClicked(link)) heard.link_was_clicked += 1;

        ui.close(ui.open(.{ .id = .named("label"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .cursor = .text }));

        const handle = ui.open(.{
            .id = .named("handle"),
            .width = .{ .fixed = 60 },
            .height = .{ .fixed = 60 },
            .clickable = true,
            .draggable = true,
            .cursor = if (canvas.dragging) .grabbing else .grab,
        });
        ui.close(handle);
        if (ui.wasClicked(handle)) heard.handle_clicks += 1;
        if (ui.clicked(handle)) |each| heard.handle_last_count = each.count;
        if (ui.dragged(handle)) |drag| {
            heard.drags[heard.drags_len] = drag;
            heard.drags_len += 1;
            canvas.dragging = drag.phase == .start or drag.phase == .move;
        }
        if (props.asks) heard.was_dragging = ui.isDragging(handle);

        const plain = ui.open(.{ .id = .named("plain"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .clickable = true });
        ui.close(plain);
        if (ui.wasClicked(plain)) heard.plain_clicks += 1;
    }
};

fn openCanvas(harness: *Harness, heard: *Heard, asks: bool) !*Harness.Driver {
    const driver = try harness.openWindow(Canvas, .{ .heard = heard, .asks = asks }, .{ .size = .{ .w = 300, .h = 80 } });
    try driver.settle();
    return driver;
}

test "the pointer takes the shape of the innermost element under it that declares one, and no body runs" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, false);
    try testing.expectEqual(.default, driver.cursor());

    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(.pointer, driver.cursor());
    try driver.hover(.{ .id = .named("inner") });
    try testing.expectEqual(.pointer, driver.cursor());
    try driver.hover(.{ .id = .named("label") });
    try testing.expectEqual(.text, driver.cursor());
    try driver.moveTo(.{ .x = 145, .y = 40 });
    try testing.expectEqual(.default, driver.cursor());
    try driver.hover(.{ .id = .named("handle") });
    try testing.expectEqual(.grab, driver.cursor());
    try driver.hover(.{ .id = .named("plain") });
    try testing.expectEqual(.default, driver.cursor());
    try driver.leave();
    try testing.expectEqual(.default, driver.cursor());
    try testing.expectEqual(1, heard.runs);
}

/// A box that fills its window and declares the shape its props point at,
/// and a clickable box beside it that declares none.
const Sign = struct {
    pub const Props = struct { shape: *const style.Cursor };

    pub fn render(_: *Sign, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        ui.close(ui.open(.{ .id = .named("sign"), .width = .{ .fixed = 20 }, .height = .fill, .cursor = props.shape.* }));
        ui.close(ui.open(.{ .id = .named("plain"), .width = .fill, .height = .fill, .clickable = true }));
    }
};

test "a shape that a render changes shows at that frame while the pointer stands still" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var shape: style.Cursor = .text;
    const driver = try harness.openWindow(Sign, .{ .shape = &shape }, .{ .size = .{ .w = 40, .h = 20 } });
    try driver.hover(.{ .id = .named("sign") });
    try testing.expectEqual(.text, driver.cursor());

    shape = .pointer;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(.pointer, driver.cursor());
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(.pointer, driver.cursor());

    try driver.hover(.{ .id = .named("plain") });
    try testing.expectEqual(.default, driver.cursor());
    shape = .text;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(.default, driver.cursor());
    try driver.hover(.{ .id = .named("sign") });
    try testing.expectEqual(.text, driver.cursor());
}

test "presses on the same element soon after and close by count up to a triple click" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, false);
    const link: Harness.Target = .{ .id = .named("link") };

    try driver.clickWith(link, .left);
    try driver.clickWith(link, .left);
    try driver.clickWith(link, .left);
    try testing.expectEqualSlices(Click, &.{
        .{ .button = .left, .count = 1, .position = .{ .x = 40, .y = 40 } },
        .{ .button = .left, .count = 2, .position = .{ .x = 40, .y = 40 } },
        .{ .button = .left, .count = 3, .position = .{ .x = 40, .y = 40 } },
    }, heard.heardClicks());
    try testing.expectEqual(3, heard.link_was_clicked);

    try driver.clickWith(.{ .id = .named("plain") }, .left);
    try driver.clickWith(link, .left);
    try testing.expectEqual(1, heard.clicks[3].count);
    try driver.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = 45, .y = 40 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 45, .y = 40 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(1, heard.clicks[4].count);
    try driver.act(&.{
        .{ .pointer_button = .{ .position = .{ .x = 28, .y = 20 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 28, .y = 20 }, .button = .left, .pressed = false } },
        .{ .pointer_button = .{ .position = .{ .x = 32, .y = 20 }, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = .{ .x = 32, .y = 20 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(1, heard.clicks[5].count);
    try harness.advance(.fromMilliseconds(driver.window.core.pointer.multi_click.milliseconds + 1));
    try driver.clickWith(link, .left);
    try testing.expectEqual(1, heard.clicks[6].count);
}

test "the middle and the right button click, and neither presses the element or counts as wasClicked" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, false);
    const link: Harness.Target = .{ .id = .named("link") };

    try driver.clickWith(link, .right);
    try driver.clickWith(link, .middle);
    try testing.expectEqualSlices(Click, &.{
        .{ .button = .right, .count = 1, .position = .{ .x = 40, .y = 40 } },
        .{ .button = .middle, .count = 1, .position = .{ .x = 40, .y = 40 } },
    }, heard.heardClicks());
    try testing.expectEqual(0, heard.link_was_clicked);

    try driver.act(&.{.{ .pointer_button = .{ .position = .{ .x = 40, .y = 40 }, .button = .right, .pressed = true } }});
    try expectLinkColor(driver, Canvas.rest);
    try driver.moveTo(.{ .x = 45, .y = 45 });
    try expectLinkColor(driver, Canvas.rest);
    try driver.act(&.{.{ .pointer_button = .{ .position = .{ .x = 40, .y = 40 }, .button = .right, .pressed = false } }});

    try driver.press(link);
    try expectLinkColor(driver, Canvas.pressed);
    try driver.clickWith(.{ .id = .named("plain") }, .right);
    try testing.expectEqual(0, heard.plain_clicks);
    try driver.hover(link);
    try driver.release();
    try testing.expectEqual(4, heard.clicks_len);
    try testing.expectEqual(Button.left, heard.clicks[3].button);
}

/// A message 100 by 60 at (10, 10) whose body asks for a menu, beside a
/// clickable box 40 by 60 whose body does not. From its corner the message
/// holds a view with a picture 40 by 60 that can be clicked and dragged, and
/// a clickable reaction 20 by 20 whose body asks for a menu too, when
/// `reaction_asks` says so.
const Message = struct {
    pub const Props = struct { log: *Log, reaction_asks: bool = false };

    const Log = struct {
        message_menu: ?Point = null,
        reaction_menu: ?Point = null,
        menus: u32 = 0,
        clicks: u32 = 0,
        drags: u32 = 0,
    };

    pub fn render(_: *Message, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
        defer ui.close(page);
        {
            const message = ui.open(.{ .id = .named("message"), .direction = .row, .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 } });
            defer ui.close(message);
            _ = ui.mount(Picture, .{ .log = log }, .{ .id = .named("slot") });
            const reaction = ui.open(.{ .id = .named("reaction"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true });
            ui.close(reaction);
            if (ui.clicked(reaction) != null) log.clicks += 1;
            if (props.reaction_asks) if (ui.askedForMenu(reaction)) |at| {
                log.reaction_menu = at;
                log.menus += 1;
            };
            // After a child that has a target of its own.
            if (ui.askedForMenu(message)) |at| {
                log.message_menu = at;
                log.menus += 1;
            }
        }
        const plain = ui.open(.{ .id = .named("plain"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 60 }, .clickable = true });
        ui.close(plain);
        if (ui.clicked(plain) != null) log.clicks += 1;
    }

    const Picture = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Picture, ui: *Ui, props: Picture.Props) !void {
            const picture = ui.open(.{ .id = .named("picture"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 60 }, .clickable = true, .draggable = true });
            ui.close(picture);
            if (ui.clicked(picture) != null) props.log.clicks += 1;
            if (ui.dragged(picture) != null) props.log.drags += 1;
        }
    };
};

test "a press of the right button asks for a menu on the message around a clickable picture, and is no click and no drag" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Message.Log = .{};
    const driver = try harness.openWindow(Message, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 80 } });
    const picture: Harness.Target = .{ .id = .named("picture") };

    try driver.clickWith(picture, .right);
    try testing.expectEqual(Message.Log{ .message_menu = .{ .x = 30, .y = 40 }, .menus = 1 }, log);
    try driver.clickWith(.{ .id = .named("reaction") }, .right);
    try testing.expectEqual(Message.Log{ .message_menu = .{ .x = 60, .y = 20 }, .menus = 2 }, log);

    // The menu is asked for as the button goes down, and the pointer that
    // moves on with it drags nothing.
    try driver.hover(picture);
    try driver.act(&.{.{ .pointer_button = .{ .position = .{ .x = 30, .y = 40 }, .button = .right, .pressed = true } }});
    try testing.expectEqual(3, log.menus);
    try driver.moveTo(.{ .x = 45, .y = 40 });
    try driver.act(&.{.{ .pointer_button = .{ .position = .{ .x = 45, .y = 40 }, .button = .right, .pressed = false } }});
    try testing.expectEqual(Message.Log{ .message_menu = .{ .x = 30, .y = 40 }, .menus = 3 }, log);

    try driver.clickWith(picture, .left);
    try driver.clickWith(picture, .middle);
    try testing.expectEqual(2, log.clicks);
    try testing.expectEqual(3, log.menus);
}

test "a menu is asked for on the innermost element whose body asks, and an element outside any such one hears the right button's click" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Message.Log = .{};
    const driver = try harness.openWindow(Message, .{ .log = &log, .reaction_asks = true }, .{ .size = .{ .w = 200, .h = 80 } });

    try driver.clickWith(.{ .id = .named("reaction") }, .right);
    try testing.expectEqual(Message.Log{ .reaction_menu = .{ .x = 60, .y = 20 }, .menus = 1 }, log);
    try driver.clickWith(.{ .id = .named("plain") }, .right);
    try testing.expectEqual(Message.Log{ .reaction_menu = .{ .x = 60, .y = 20 }, .menus = 1, .clicks = 1 }, log);
}

fn expectLinkColor(driver: *const Harness.Driver, expected: Color) !void {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(expected, records[0].color);
}

test "a press on a draggable element becomes a drag past a few pixels, and every move until the release goes to it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, true);

    try driver.drag(.{ .id = .named("handle") }, .{ .x = -200, .y = 60 }, 4);
    const start: Point = .{ .x = 180, .y = 40 };
    const drags = heard.heardDrags();
    try testing.expectEqual(5, drags.len);
    const handle = (try driver.find(.{ .id = .named("handle") })).rect;
    const local_start: Point = .{ .x = start.x - handle.x, .y = start.y - handle.y };
    try testing.expectEqual(Drag{
        .button = .left,
        .phase = .start,
        .start = start,
        .position = .{ .x = 130, .y = 55 },
        .previous = start,
        .local = .{ .start = local_start, .position = .{ .x = 130 - handle.x, .y = 55 - handle.y }, .previous = local_start },
    }, drags[0]);
    try testing.expectEqual(Drag.Phase.move, drags[1].phase);
    try testing.expectEqual(Point{ .x = -50, .y = 15 }, drags[1].step());
    try testing.expectEqual(Drag.Phase.move, drags[3].phase);
    try testing.expectEqual(Point{ .x = -20, .y = 100 }, drags[3].position);
    try testing.expectEqual(Drag.Phase.end, drags[4].phase);
    try testing.expectEqual(Point{ .x = -200, .y = 60 }, drags[4].delta());
    try testing.expectEqual(0, heard.handle_clicks);
    try testing.expect(!heard.was_dragging);

    try driver.clickWith(.{ .id = .named("handle") }, .left);
    try driver.drag(.{ .id = .named("handle") }, .{ .x = 0, .y = 20 }, 1);
    try driver.clickWith(.{ .id = .named("handle") }, .left);
    try testing.expectEqual(2, heard.handle_clicks);
    try testing.expectEqual(1, heard.handle_last_count);
}

/// A draggable handle 40 by 20 inside a panel that `turn` turns about its
/// middle, and a list scrolled under a draggable sticky header. A tape with
/// a plane paints no sticky offset, so the tests turn one or use the other.
const Turned = struct {
    pub const Props = struct { drags: *std.ArrayList(Drag), turn: ?Mat4 };

    pub fn render(_: *Turned, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(page);
        {
            const panel = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .align_main = .center, .align_cross = .center, .transform = props.turn });
            defer ui.close(panel);
            const handle = ui.open(.{ .id = .named("handle"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .draggable = true, .background = .rgb(0x808080) });
            ui.close(handle);
            if (ui.dragged(handle)) |drag| props.drags.append(testing.allocator, drag) catch {};
        }
        const list = ui.open(.{ .id = .named("list"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .scroll = .vertical });
        defer ui.close(list);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 30 } }));
        const header = ui.open(.{ .id = .named("header"), .width = .fill, .height = .{ .fixed = 20 }, .position = .sticky, .inset = &.{ .top = .{ .fixed = 0 } }, .draggable = true, .background = .rgb(0x404040) });
        ui.close(header);
        if (ui.dragged(header)) |drag| props.drags.append(testing.allocator, drag) catch {};
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 300 } }));
    }
};

test "a drag on a turned element reports where the pointer is along the element's own axes" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var drags: std.ArrayList(Drag) = .empty;
    defer drags.deinit(testing.allocator);
    const driver = try harness.openWindow(Turned, .{ .drags = &drags, .turn = .rotationZ(std.math.pi / 2.0) }, .{ .size = .{ .w = 200, .h = 100 } });
    try driver.drag(.{ .id = .named("handle") }, .{ .x = 20, .y = 0 }, 2);
    try testing.expect(drags.items.len != 0);
    const last = drags.items[drags.items.len - 1];
    try testing.expectEqual(Point{ .x = 20, .y = 0 }, last.delta());
    try testing.expectApproxEqAbs(@as(f32, 0), last.localDelta().x, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, -20), last.localDelta().y, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 20), last.local.start.x, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 10), last.local.start.y, 1e-3);
}

test "a drag on a sticky element reports its points from where the element shows" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var drags: std.ArrayList(Drag) = .empty;
    defer drags.deinit(testing.allocator);
    const driver = try harness.openWindow(Turned, .{ .drags = &drags, .turn = null }, .{ .size = .{ .w = 200, .h = 100 } });
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 50 });
    try driver.drag(.{ .id = .named("header") }, .{ .x = 0, .y = 10 }, 2);
    try testing.expect(drags.items.len != 0);
    const last = drags.items[drags.items.len - 1];
    try testing.expectEqual(Point{ .x = 50, .y = 10 }, last.local.start);
    try testing.expectEqual(Point{ .x = 0, .y = 10 }, last.localDelta());
}

test "while a drag lasts, the dragged element's body knows, and its shape holds wherever the pointer goes" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, true);
    try driver.press(.{ .id = .named("handle") });
    try testing.expect(!heard.was_dragging);
    try testing.expectEqual(.grab, driver.cursor());

    try driver.moveTo(.{ .x = 40, .y = 40 });
    try testing.expect(heard.was_dragging);
    try testing.expectEqual(.grabbing, driver.cursor());
    try driver.moveTo(.{ .x = 30, .y = 30 });
    try testing.expectEqual(.grabbing, driver.cursor());
    try driver.act(&.{.{ .pointer_button = .{ .position = .{ .x = 35, .y = 25 }, .button = .left, .pressed = false } }});
    try testing.expectEqual(Point{ .x = 35, .y = 25 }, heard.drags[heard.drags_len - 1].position);
    try testing.expect(!heard.was_dragging);
    try testing.expectEqual(.pointer, driver.cursor());
    try testing.expectEqual(0, heard.clicks_len);
    try testing.expectEqual(0, heard.handle_clicks);
}

test "a body that asks whether its element is dragged runs when the drag starts and when it ends, and not for the press" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, true);
    const runs = heard.runs;
    try driver.press(.{ .id = .named("handle") });
    try testing.expectEqual(runs, heard.runs);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try driver.moveTo(.{ .x = 120, .y = 40 });
    try testing.expect(heard.was_dragging);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try driver.moveTo(.{ .x = 110, .y = 40 });
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try driver.release();
    try testing.expect(!heard.was_dragging);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(runs + 6, heard.runs);
    try harness.advance(.fromSeconds(1));
    const before_click = heard.runs;
    try driver.press(.{ .id = .named("handle") });
    try testing.expectEqual(before_click, heard.runs);
    try driver.release();
    try testing.expectEqual(before_click + 2, heard.runs);
}

/// A view whose body asks whether its spot is dragged, when the spot is
/// clickable and not draggable, so that only a press changes what the
/// pointer does to it.
const DragAsker = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *DragAsker, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const spot = ui.open(.{ .id = .named("spot"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .clickable = true });
        ui.close(spot);
        _ = ui.isDragging(spot);
    }
};

test "a body that asks only whether its element is dragged does not run when the pointer presses it or leaves it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(DragAsker, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 100 } });
    try driver.settle();
    const before = runs;
    try driver.press(.{ .id = .named("spot") });
    try driver.moveTo(.{ .x = 90, .y = 90 });
    try driver.moveTo(.{ .x = 30, .y = 30 });
    try testing.expectEqual(before, runs);
    try driver.moveTo(.{ .x = 90, .y = 90 });
    try driver.release();
    try testing.expectEqual(before, runs);
}

/// A tool that counts its clicks, which a sheet may give an active look.
const Tool = struct {
    pub const Props = struct { clicks: *u32 };

    pub fn render(_: *Tool, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const tool = ui.open(.{ .id = .named("tool"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 30 }, .clickable = true, .classes = comptime &.{.named("tool")} });
        ui.close(tool);
        if (ui.wasClicked(tool)) props.clicks.* += 1;
    }
};

test "a click whose press and release come in one frame reaches an element that its active look transforms" {
    var clicks: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Tool, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = ".tool:active { transform: scale(0.96); }" });
    try driver.click(.{ .id = .named("tool") });
    try testing.expectEqual(1, clicks);
}

/// An item 100 by 24 that says "Invite", which a sheet styles, and which
/// counts its clicks.
const Labeled = struct {
    pub const Props = struct { clicks: *u32 };

    pub fn render(_: *Labeled, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const item = ui.open(.{ .id = .named("item"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 24 }, .clickable = true, .focusable = true, .classes = comptime &.{.named("item")} });
        ui.write("Invite", .{});
        ui.close(item);
        if (ui.wasClicked(item)) props.clicks.* += 1;
    }
};

/// Moves the pointer onto the item of `Labeled` under `sheet`, whose hover
/// then restyles the item, and presses and releases the left button there
/// before any frame. Returns how many clicks the item heard.
fn clickRestyled(sheet: []const u8) !u32 {
    var clicks: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Labeled, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = sheet });
    try driver.click(.{ .id = .named("item") });
    return clicks;
}

/// A `:focus-visible` rule, which no look stands for, so that a change of
/// the item's hover restyles it.
const ring = ".item:focus-visible { outline: 2px solid #2563eb; } ";

test "a press with its move onto an element whose hover changes its color lands on it" {
    try testing.expectEqual(1, try clickRestyled(ring ++ ".item:hover { color: #dc2626; }"));
}

test "a press with its move onto an element whose hover changes its background lands on it" {
    try testing.expectEqual(1, try clickRestyled(ring ++ ".item:hover { background-color: #16a34a; }"));
}

test "a press with its move onto an element whose hover changes its size lands on it" {
    try testing.expectEqual(1, try clickRestyled(".item:hover { padding: 2px; }"));
}

test "a press with its move onto an element whose hover changes its color and its background lands on it" {
    try testing.expectEqual(1, try clickRestyled(ring ++ ".item:hover, .item:focus { background-color: #16a34a; color: #dc2626; }"));
}

test "a press away from where its move left the pointer lands on nothing the move found" {
    var clicks: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Labeled, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = ".item:hover { padding: 2px; }" });
    const item = (try driver.find(.{ .id = .named("item") })).rect;
    const on: Point = .{ .x = item.x + 10, .y = item.y + 10 };
    const away: Point = .{ .x = item.x + item.w + 20, .y = on.y };
    try driver.act(&.{
        .{ .pointer_move = on },
        .{ .pointer_button = .{ .position = away, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = away, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(0, clicks);
}

/// Two buttons over a list of rows, each row and button with a class, so
/// that a sheet may give them a hover that lays them out again.
const Restyled = struct {
    pub const Props = struct { clicks: *[2]u32 };

    pub fn render(_: *Restyled, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .direction = .column, .width = .fill, .height = .fill });
        defer ui.close(page);
        for (props.clicks, 0..) |*count, index| {
            const button = ui.open(.{ .id = .index(index), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true, .classes = comptime &.{.named("part")} });
            ui.close(button);
            if (ui.wasClicked(button)) count.* += 1;
        }
        const list = ui.open(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 }, .scroll = .vertical });
        defer ui.close(list);
        for (0..20) |index| ui.close(ui.open(.{ .id = .index(index), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true, .classes = comptime &.{.named("part")} }));
    }

    const sheet = ".part:hover { padding-left: 1px }";
};

test "a wheel scrolls what the pointer is over though the move before it, in the same batch, asked for a layout" {
    var clicks: [2]u32 = @splat(0);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Restyled, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = Restyled.sheet });
    const list: Harness.Target = .{ .id = .named("list") };
    const at: Point = .{ .x = 100, .y = 70 };
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .scroll = .{ .position = at, .delta = .{ .x = 0, .y = 30 } } },
    });
    try testing.expectEqual(30, (try driver.scrollOffset(list)).y);
    // A touchpad tells its scroll in another event.
    const next: Point = .{ .x = 100, .y = 110 };
    try driver.act(&.{
        .{ .pointer_move = next },
        .{ .scroll_from = .{ .position = next, .delta = .{ .x = 0, .y = 30 }, .source = .finger } },
    });
    try testing.expectEqual(60, (try driver.scrollOffset(list)).y);
}

test "a press lands on what is under it though a move elsewhere, in the same batch, asked for a layout" {
    var clicks: [2]u32 = @splat(0);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Restyled, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = Restyled.sheet });
    const second: Point = .{ .x = 10, .y = 30 };
    try driver.act(&.{
        .{ .pointer_move = .{ .x = 10, .y = 10 } },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = false } },
    });
    try testing.expectEqual([2]u32{ 0, 1 }, clicks);
}

/// A box as wide as 60 pixels, in a view of its own.
const Cell = struct {
    pub const Props = struct { grows: bool };

    pub fn render(_: *Cell, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .clickable = true, .classes = if (props.grows) comptime &.{.named("size")} else comptime &.{.named("color")} });
        ui.close(box);
    }
};

/// A cell whose hover changes its color, over one whose hover also lays it
/// out again.
const Cells = struct {
    pub const Props = struct {};

    pub fn render(_: *Cells, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .direction = .column, .width = .fill, .height = .fill });
        defer ui.close(page);
        for ([_]bool{ false, true }, 0..) |grows, index| {
            _ = ui.mount(Cell, .{ .grows = grows }, .{ .id = .index(index), .width = .fill, .height = .{ .fixed = 20 } });
        }
    }
};

test "a press that lays the window out before the frame leaves the frame all of its damage" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Cells, .{}, .{
        .has_damage = true,
        .size = .{ .w = 200, .h = 200 },
        .sheet = ".color:hover { background: #f00 } .size:hover { background: #0f0; padding-left: 1px }",
    });
    try driver.moveTo(.{ .x = 10, .y = 10 });
    const drawn = &driver.window.core.scene;
    drawn.damage.clear();
    const second: Point = .{ .x = 10, .y = 30 };
    try driver.act(&.{
        .{ .pointer_move = second },
        .{ .pointer_button = .{ .position = second, .button = .left, .pressed = true } },
    });
    for ([_]f32{ 0, 20 }) |y| try testing.expect(drawn.damage.holds(.of(.{ .x = 0, .y = y, .w = 60, .h = 20 }, drawn.scale, drawn.pixelSize())));
}

/// Two buttons in a tray, each with a look for the pointer.
const Tray = struct {
    pub const Props = struct {};

    pub fn render(_: *Tray, ui: *Ui, _: Props) !void {
        const tray = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .background = .rgb(0xeeeeee), .hover = .{ .background = .rgb(0xdddddd) } });
        defer ui.close(tray);
        for (0..2) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = .rgb(0xcccccc), .hover = .{ .background = .rgb(0xbbbbbb) } }));
    }
};

test "an element that the pointer stays on is not drawn again as the pointer moves between those inside it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Tray, .{}, .{ .has_damage = true, .size = .{ .w = 200, .h = 200 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 10 } });
    try window.frame();
    const scene = &window.core.scene;
    const size = scene.pixelSize();
    try testing.expect(scene.damage.holds(.of(.{ .x = 0, .y = 0, .w = 100, .h = 100 }, scene.scale, size)));
    scene.damage.clear();
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 30 } });
    try window.frame();
    for ([_]f32{ 0, 20 }) |y| try testing.expect(scene.damage.holds(.of(.{ .x = 0, .y = y, .w = 20, .h = 20 }, scene.scale, size)));
    for (scene.damage.rects()) |rect| try testing.expect(!rect.overlaps(.of(.{ .x = 50, .y = 50, .w = 50, .h = 50 }, scene.scale, size)));
}

/// A button under a rack that holds as many boxes as the view is told, each
/// with a look for the pointer.
const Rack = struct {
    pub const Props = struct { boxes: *const u32 };

    pub fn render(_: *Rack, ui: *Ui, props: Props) !void {
        const all = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(all);
        const rack = ui.open(.{ .direction = .row, .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 } });
        for (0..props.boxes.*) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = paint.rest, .hover = .{ .background = paint.active } }));
        ui.close(rack);
        ui.close(ui.open(.{ .id = .named("button"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = paint.rest, .hover = .{ .background = paint.hover } }));
    }
};

test "an element under the pointer keeps its look, and gives none away, as its view puts others before it and takes them out" {
    var boxes: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Rack, .{ .boxes = &boxes }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 30 } });
    for ([_]u32{ 0, 3, 1, 4, 0 }) |count| {
        boxes = count;
        window.invalidate();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(count + 1, records.len);
        for (records[0..count]) |record| try testing.expectEqual(paint.rest, record.color);
        try testing.expectEqual(paint.hover, records[count].color);
    }
}

test "a hover that asks for a layout holds while the pointer moves on, and lays out once" {
    var clicks: [2]u32 = @splat(0);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Restyled, .{ .clicks = &clicks }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = Restyled.sheet });
    const window = &driver.window;
    // A mouse tells of several moves between two frames.
    for (0..4) |round| {
        for (0..3) |step| try window.dispatch(.{ .pointer_move = .{ .x = @floatFromInt(10 + 3 * round + step), .y = 10 } });
        try testing.expectEqual(1, window.core.pointer.hovered.items.len);
        try window.frame();
        try testing.expectEqual(@intFromBool(round == 0), window.core.stats.layouts);
        try testing.expect(!window.needsFrame());
    }
}

test "a press that moves no more than a few pixels is a click, and its moves run no body" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, false);
    try driver.press(.{ .id = .named("handle") });
    const runs = heard.runs;
    try driver.moveTo(.{ .x = 184, .y = 36 });
    try driver.moveTo(.{ .x = 177, .y = 43 });
    try testing.expectEqual(runs, heard.runs);
    try testing.expectEqual(FrameStats{}, driver.lastFrame().stats);
    try driver.release();
    try testing.expectEqual(1, heard.handle_clicks);
    try testing.expectEqual(0, heard.drags_len);
}

test "moves with a button held on an element that is not draggable run no body" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, false);
    try driver.press(.{ .id = .named("plain") });
    const runs = heard.runs;
    try driver.moveTo(.{ .x = 100, .y = 40 });
    try driver.moveTo(.{ .x = 200, .y = 20 });
    try testing.expectEqual(runs, heard.runs);
    try testing.expectEqual(0, driver.lastFrame().stats.event_views);
    try driver.release();
    try testing.expectEqual(0, heard.plain_clicks);
    try testing.expectEqual(0, heard.handle_clicks);
}

test "the pointer leaving the window cancels a drag" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, true);
    try driver.press(.{ .id = .named("handle") });
    try driver.moveTo(.{ .x = 160, .y = 40 });
    try driver.leave();
    const drags = heard.heardDrags();
    try testing.expectEqual(2, drags.len);
    try testing.expectEqual(Drag.Phase.cancel, drags[1].phase);
    try testing.expectEqual(Point{ .x = 160, .y = 40 }, drags[1].position);
    try testing.expect(!heard.was_dragging);
    try driver.release();
    try testing.expectEqual(0, heard.handle_clicks);
}

test "a warm drag allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var heard: Heard = .{};
    const driver = try openCanvas(&harness, &heard, true);
    try driver.drag(.{ .id = .named("handle") }, .{ .x = -100, .y = 0 }, 4);
    try driver.press(.{ .id = .named("handle") });
    try driver.moveTo(.{ .x = 100, .y = 40 });
    try driver.moveTo(.{ .x = 90, .y = 40 });
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    try testing.expectEqual(1, driver.lastFrame().stats.event_views);
    try driver.release();
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
}

/// What a drag of these tests carries.
const Card = struct { id: u32 };

const ghost_color: Color = .rgb(0x3366cc);

/// A row of 320 by 100: a card that carries a `Card` and shows a ghost
/// while it is dragged, a bin that takes cards and files with a smaller bin
/// inside it, a box that takes text, and a word that carries text.
const Shelf = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        runs: u32 = 0,
        ends: u32 = 0,
        over_bin: bool = false,
        files_over_bin: bool = false,
        over_texts: bool = false,
        dropped: ?u32 = null,
        dropped_inner: ?u32 = null,
        text: [16]u8 = undefined,
        text_len: usize = 0,
        files: usize = 0,
        first_file: [32]u8 = undefined,
        first_file_len: usize = 0,

        fn droppedText(log: *const Log) []const u8 {
            return log.text[0..log.text_len];
        }
    };

    pub fn render(_: *Shelf, ui: *Ui, props: Props) !void {
        const log = props.log;
        if (ui.mode == .render) log.runs += 1;
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 20 });
        defer ui.close(page);
        {
            const card = ui.open(.{ .id = .named("card"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = paint.rest, .draggable = true });
            defer ui.close(card);
            if (ui.dragged(card)) |drag| switch (drag.phase) {
                .start => ui.carry(card, Card{ .id = 7 }),
                .end, .cancel => log.ends += 1,
                .move => {},
            };
            if (ui.isDragging(card)) {
                const ghost = ui.open(.{ .id = .named("ghost"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = ghost_color, .position = .{ .anchored = .{ .to = card } } });
                ui.close(ghost);
                ui.dragPreview(ghost);
            }
        }
        {
            const bin = ui.open(.{ .id = .named("bin"), .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .padding = .all(20) });
            defer ui.close(bin);
            ui.acceptDrops(bin);
            if (ui.mode == .render) {
                log.over_bin = ui.isDragOver(bin, Card);
                log.files_over_bin = ui.isDragOver(bin, Files);
            }
            if (ui.dropped(bin, Card)) |card| log.dropped = card.id;
            if (ui.dropped(bin, Files)) |files| {
                log.files = files.count();
                const first = files.first();
                @memcpy(log.first_file[0..first.len], first);
                log.first_file_len = first.len;
            }
            const inner = ui.open(.{ .id = .named("inner"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true });
            defer ui.close(inner);
            ui.acceptDrops(inner);
            if (ui.dropped(inner, Card)) |card| log.dropped_inner = card.id;
        }
        {
            const texts = ui.open(.{ .id = .named("texts"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 } });
            ui.close(ui.open(.{ .id = .named("texts_label"), .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .clickable = true }));
            defer ui.close(texts);
            // After a child that has a target of its own.
            ui.acceptDrops(texts);
            if (ui.mode == .render) log.over_texts = ui.isDragOver(texts, []const u8);
            if (ui.dropped(texts, []const u8)) |text| {
                @memcpy(log.text[0..text.len], text);
                log.text_len = text.len;
            }
        }
        {
            const word = ui.open(.{ .id = .named("word"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .draggable = true });
            defer ui.close(word);
            if (ui.dragged(word)) |drag| {
                if (drag.phase == .start) ui.carry(word, "hello");
            }
        }
    }
};

fn openShelf(harness: *Harness, log: *Shelf.Log) !*Harness.Driver {
    const driver = try harness.openWindow(Shelf, .{ .log = log }, .{ .size = .{ .w = 320, .h = 100 } });
    try driver.settle();
    return driver;
}

test "a drag that carries a value drops it on the droppable element under the pointer, whose body hears it before the drag ends" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    try driver.press(.{ .id = .named("card") });
    try driver.moveTo(.{ .x = 60, .y = 20 });
    try testing.expect(!log.over_bin);
    try driver.moveTo(.{ .x = 80, .y = 20 });
    try testing.expect(log.over_bin);
    try testing.expect(!log.files_over_bin);
    try driver.release();
    try testing.expectEqual(7, log.dropped);
    try testing.expectEqual(null, log.dropped_inner);
    try testing.expectEqual(1, log.ends);
    try testing.expect(!log.over_bin);
    try testing.expectEqual(Payload.Kind.none, driver.window.core.pointer.payload.kind);
}

test "the pointer runs no body that asks about a drag while none is under way" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    try driver.moveTo(.{ .x = 5, .y = 5 });
    const runs = log.runs;
    try driver.moveTo(.{ .x = 80, .y = 20 });
    try driver.moveTo(.{ .x = 100, .y = 40 });
    try driver.moveTo(.{ .x = 200, .y = 40 });
    try driver.moveTo(.{ .x = 5, .y = 5 });
    try testing.expectEqual(runs, log.runs);
}

test "a drop lands on the innermost droppable element, and one that takes another type hears none" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    try driver.drag(.{ .id = .named("card") }, .{ .x = 70, .y = 20 }, 4);
    try testing.expectEqual(7, log.dropped_inner);
    try testing.expectEqual(null, log.dropped);

    try driver.press(.{ .id = .named("card") });
    try driver.moveTo(.{ .x = 200, .y = 40 });
    try testing.expect(!log.over_texts);
    try driver.release();
    try testing.expectEqual(0, log.text_len);
    try testing.expectEqual(2, log.ends);

    try driver.press(.{ .id = .named("word") });
    try driver.moveTo(.{ .x = 200, .y = 40 });
    try testing.expect(log.over_texts);
    try driver.release();
    try testing.expectEqualStrings("hello", log.droppedText());
}

/// The record that the ghost paints, in window coordinates.
fn ghostRect(driver: *const Harness.Driver) !?geometry.Rect {
    const all = try driver.records(testing.allocator);
    defer testing.allocator.free(all);
    for (all) |record| {
        if (std.meta.eql(record.color, ghost_color)) return record.rect;
    }
    return null;
}

test "the preview follows the pointer as the drag moves, with nothing laid out or painted, and takes no pointer" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    try driver.press(.{ .id = .named("card") });
    try driver.moveTo(.{ .x = 40, .y = 20 });
    const placed = (try ghostRect(driver)).?;
    try testing.expectEqual(geometry.Rect{ .x = 20, .y = 30, .w = 40, .h = 20 }, placed);

    try driver.moveTo(.{ .x = 80, .y = 25 });
    const moved = (try ghostRect(driver)).?;
    try testing.expectEqual(placed.x + 40, moved.x);
    try testing.expectEqual(placed.y + 5, moved.y);
    const frame = driver.lastFrame().stats;
    try testing.expectEqual(0, frame.layouts);
    try testing.expectEqual(0, frame.segments_painted);
    try testing.expect(log.over_bin);
    try driver.release();
    try testing.expectEqual(7, log.dropped);
    try testing.expectEqual(null, try ghostRect(driver));
}

test "a drag of text that leaves the window is handed to the system once, and a drag of a value stays in the window" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    const pointer = &driver.window.core.pointer;
    try driver.press(.{ .id = .named("word") });
    try driver.moveTo(.{ .x = 200, .y = 40 });
    try testing.expectEqual(null, pointer.takeDragOut());
    try driver.moveTo(.{ .x = 330, .y = 40 });
    const out = pointer.takeDragOut().?;
    try testing.expectEqual(.text, out.offer);
    try testing.expectEqualStrings("hello", out.bytes);
    try driver.moveTo(.{ .x = 340, .y = 40 });
    try testing.expectEqual(null, pointer.takeDragOut());
    try driver.leave();
    try testing.expectEqual(Payload.Kind.none, pointer.payload.kind);

    try driver.press(.{ .id = .named("card") });
    try driver.moveTo(.{ .x = -20, .y = 40 });
    try testing.expectEqual(null, pointer.takeDragOut());
    try driver.release();
}

test "files dragged in from another program are over the element that takes them, and drop there as paths" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    try driver.act(&.{.{ .drag_over = .{ .position = .{ .x = 230, .y = 40 }, .offer = .files } }});
    try testing.expect(!log.files_over_bin);
    try driver.act(&.{.{ .drag_over = .{ .position = .{ .x = 80, .y = 20 }, .offer = .files } }});
    try testing.expect(log.files_over_bin);
    try testing.expect(!log.over_bin);
    try driver.act(&.{.{ .drop = .{ .position = .{ .x = 80, .y = 20 }, .offer = .files, .bytes = "/tmp/a note.txt\x00/tmp/b\x00" } }});
    try testing.expectEqual(2, log.files);
    try testing.expectEqualStrings("/tmp/a note.txt", log.first_file[0..log.first_file_len]);
    try testing.expect(!log.files_over_bin);

    try driver.act(&.{.{ .drag_over = .{ .position = .{ .x = 80, .y = 20 }, .offer = .files } }});
    try testing.expect(log.files_over_bin);
    try driver.act(&.{.drag_leave});
    try testing.expect(!log.files_over_bin);
    try testing.expectEqual(Payload.Kind.none, driver.window.core.pointer.payload.kind);
}

test "a warm drag that carries a payload and drops it allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Shelf.Log = .{};
    const driver = try openShelf(&harness, &log);
    try driver.drag(.{ .id = .named("card") }, .{ .x = 50, .y = 0 }, 4);
    try driver.press(.{ .id = .named("card") });
    try driver.moveTo(.{ .x = 60, .y = 20 });
    try driver.moveTo(.{ .x = 80, .y = 20 });
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    try driver.release();
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    try testing.expectEqual(7, log.dropped);
}

test kindOf {
    try testing.expectEqual(Payload.Kind.text, kindOf([]const u8));
    try testing.expectEqual(Payload.Kind.files, kindOf(Files));
    try testing.expect(kindOf(Card) != kindOf(u32));
    try testing.expect(@backingInt(kindOf(Card)) > @backingInt(Payload.Kind.text));
}

/// Two messages of 100 by 60 beside each other, each with a clickable reaction
/// of 20 by 20 in its corner. The menu of the one that `open` names lies under
/// it, with two items of 100 by 20, from 60 down. In a popover, both messages
/// stand in an anchored element of their own.
const Messages = struct {
    open: ?u32 = null,

    pub const Props = struct { log: *Log, is_popover: bool = false };

    const Log = struct {
        asked: [2]u32 = @splat(0),
        dismissed: u32 = 0,
        reacted: u32 = 0,
        chosen: ?usize = null,
    };

    pub fn render(self: *Messages, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .{ .fixed = 0 } });
        defer ui.close(page);
        const line = ui.open(.{
            .id = .named("line"),
            .direction = .row,
            .position = if (props.is_popover) .{ .anchored = .{ .to = page, .side = .bottom, .alignment = .start } } else .static,
        });
        defer ui.close(line);
        for (0..2) |i| {
            const message = ui.open(.{ .id = .index(i), .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 } });
            defer ui.close(message);
            if (ui.askedForMenu(message) != null) {
                props.log.asked[i] += 1;
                self.open = @intCast(i);
            }
            const reaction = ui.open(.{ .id = .index(10 + i), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true });
            ui.close(reaction);
            if (ui.wasClicked(reaction)) props.log.reacted += 1;
            if (self.open == @as(u32, @intCast(i))) self.menu(ui, props.log, message);
        }
    }

    fn menu(self: *Messages, ui: *Ui, log: *Log, message: Ui.Node) void {
        const box = ui.open(.{ .id = .named("menu"), .position = .{ .anchored = .{ .to = message, .side = .bottom, .alignment = .start } }, .dismiss = .outside_press });
        defer ui.close(box);
        if (ui.wasDismissed(box)) {
            log.dismissed += 1;
            self.open = null;
        }
        for (0..2) |i| {
            const item = ui.open(.{ .id = .index(20 + i), .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .clickable = true });
            ui.close(item);
            if (!ui.wasClicked(item)) continue;
            log.chosen = i;
            self.open = null;
        }
    }

    fn button(driver: *Harness.Driver, at: Point, which: Button, is_pressed: bool) !void {
        try driver.act(&.{ .{ .pointer_move = at }, .{ .pointer_button = .{ .position = at, .button = which, .pressed = is_pressed } } });
    }
};

test "letting go of the button that asked for a menu chooses the item it moved to" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Messages.Log = .{};
    const driver = try harness.openWindow(Messages, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 120 } });
    const message: Point = .{ .x = 50, .y = 55 };
    const item: Point = .{ .x = 50, .y = 90 };

    try Messages.button(driver, message, .right, true);
    try harness.advance(menu_hold);
    try Messages.button(driver, item, .right, false);
    try testing.expectEqual(Messages.Log{ .asked = .{ 1, 0 }, .chosen = 1 }, log);

    // Let go at once, or where it went down, it leaves the menu open.
    log = .{};
    try Messages.button(driver, message, .right, true);
    try Messages.button(driver, item, .right, false);
    try testing.expectEqual(Messages.Log{ .asked = .{ 1, 0 } }, log);
    try Messages.button(driver, .{ .x = 50, .y = 59 }, .right, true);
    try harness.advance(menu_hold);
    try Messages.button(driver, .{ .x = 50, .y = 62 }, .right, false);
    try testing.expectEqual(Messages.Log{ .asked = .{ 2, 0 }, .dismissed = 1 }, log);
    try Messages.button(driver, item, .left, true);
    try Messages.button(driver, item, .left, false);
    try testing.expectEqual(1, log.chosen);
}

test "letting go of the button that asked for a menu clicks nothing beside the menu" {
    for ([_]bool{ false, true }) |is_popover| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Messages.Log = .{};
        const driver = try harness.openWindow(Messages, .{ .log = &log, .is_popover = is_popover }, .{ .size = .{ .w = 200, .h = 120 } });
        try Messages.button(driver, .{ .x = 50, .y = 40 }, .right, true);
        try harness.advance(menu_hold);
        try Messages.button(driver, .{ .x = 110, .y = 10 }, .right, false);
        try testing.expectEqual(Messages.Log{ .asked = .{ 1, 0 } }, log);
    }
}

test "a press of the right button outside an open menu dismisses it and asks for the one there" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Messages.Log = .{};
    const driver = try harness.openWindow(Messages, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 120 } });
    const first: Point = .{ .x = 50, .y = 40 };
    const second: Point = .{ .x = 150, .y = 40 };
    for ([_]Point{ first, second, second }) |at| {
        try Messages.button(driver, at, .right, true);
        try Messages.button(driver, at, .right, false);
    }
    try testing.expectEqual(Messages.Log{ .asked = .{ 1, 2 }, .dismissed = 2 }, log);

    // Where no body asks, the press only dismisses.
    try Messages.button(driver, .{ .x = 50, .y = 110 }, .right, true);
    try Messages.button(driver, .{ .x = 50, .y = 110 }, .right, false);
    try testing.expectEqual(Messages.Log{ .asked = .{ 1, 2 }, .dismissed = 3 }, log);
}
