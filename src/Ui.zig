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
const assert = std.debug.assert;
const geometry = @import("geometry.zig");
const input = @import("input.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");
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
    const element = ui.append(.box, box) catch |err| return ui.fail(err);
    core.open.appendAssumeCapacity(.{ .node = element.index, .key = element.key, .children = 0 });
    return @fromBackingInt(element.index);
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

/// Closes `node`, which must be the innermost open element.
pub fn close(ui: *Ui, node: Node) void {
    if (ui.err != null) return;
    const core = ui.core;
    assert(core.open.items.len > ui.base);
    const innermost = core.open.pop().?;
    assert(innermost.node == @backingInt(node));
    ui.nodes.items(.end)[innermost.node] = @intCast(ui.nodes.len);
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
    const slot = ui.append(.slot, box) catch |err| return ui.fail(err);
    const core = ui.core;
    if (ui.mode == .event) {
        ui.pass(V, props, slot.key) catch |err| return ui.fail(err);
        return @fromBackingInt(slot.index);
    }
    const mounted = core.mountView(V, slot.key, ui.current, slot.index);
    // The rows may have moved even where the mount then failed, and the
    // body's end writes through this pointer.
    ui.tape = core.tapeOf(ui.current);
    const child = mounted catch |err| return ui.fail(err);
    ui.nodes.items(.payload)[slot.index] = child;

    const hash = view.hashProps(props);
    const views = core.views.slice();
    if (views.items(.dirty)[child].render or views.items(.props_hash)[child] != hash) {
        views.items(.props_hash)[child] = hash;
        const state = view.Instance(V).stateOf(views.items(.header)[child]);
        ui.run(V, state, child, props) catch |err| return ui.fail(err);
    }
    return @fromBackingInt(slot.index);
}

/// Declares a text element that shows `bytes`, which must be UTF-8. The
/// tape keeps a copy until the view's body runs again, so `bytes` need not
/// outlive the call. A hard line break in the text starts a row.
///
/// Named for `std.Io.Writer.writeAll`, as `print` is for the writer's.
pub fn write(ui: *Ui, bytes: []const u8, look: style.Text) void {
    if (ui.err != null) return;
    const start = ui.tape.bytes.items.len;
    ui.tape.bytes.appendSlice(ui.core.gpa, bytes) catch |err| return ui.failText(err);
    ui.appendText(start, look) catch |err| return ui.failText(err);
}

/// Declares a text element that shows `args` formatted by `fmt`, as
/// `std.Io.Writer.print` formats them. The text goes straight into the tape.
pub fn print(ui: *Ui, comptime fmt: []const u8, args: anytype, look: style.Text) void {
    if (ui.err != null) return;
    const start = ui.tape.bytes.items.len;
    ui.tape.bytes.print(ui.core.gpa, fmt, args) catch |err| return ui.failText(err);
    ui.appendText(start, look) catch |err| return ui.failText(err);
}

/// Declares the text element whose text is the tape's bytes from `start` on.
fn appendText(ui: *Ui, start: usize, look: style.Text) Allocator.Error!void {
    const tape = ui.tape;
    try tape.texts.ensureUnusedCapacity(ui.core.gpa, 1);
    const element = try ui.append(.text, .{ .id = look.id, .width = look.width });
    ui.nodes.items(.payload)[element.index] = tape.appendTextAssumeCapacity(.{
        .start = @intCast(start),
        .len = @intCast(tape.bytes.items.len - start),
        .font = look.font,
        .size = look.size,
        .line_height = look.line_height orelse 0,
        .color = look.color,
        .wrap = look.wrap,
        .overflow = look.overflow,
        .max_lines = look.max_lines,
    });
}

fn failText(ui: *Ui, err: Allocator.Error) void {
    if (ui.err == null) ui.err = err;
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
    try ui.run(V, view.Instance(V).stateOf(header), child, props);
}

/// Runs the body of view `index`, whose state is `state`. To render, the
/// body declares into that view's tape, and the views it stopped mounting
/// are then destroyed. For an event, it declares into a scratch tape. zui
/// calls this where it can name a view type: in `mount`, and for a window's
/// root.
pub fn run(ui: *Ui, comptime V: type, state: *V, index: u32, props: V.Props) Allocator.Error!void {
    const core = ui.core;
    const outer_view = ui.current;
    const outer_key = ui.key;
    const outer_base = ui.base;
    const outer_nodes = ui.nodes;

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
    const result: Allocator.Error!void = state.render(ui, props);
    result catch |err| {
        if (ui.err == null) ui.err = err;
    };
    // A mount that failed may have moved the rows and left `ui.tape` behind,
    // and a body that failed further in left its own view in `ui.current`.
    // The view, the depth and the columns are always of one body, so find
    // the tape again.
    ui.tapeOfCurrent().nodes.len = ui.nodes.len;
    // A failed body leaves its view and every view above it marked to run,
    // and sweeps nothing: it may have stopped before a mount it would make.
    if (ui.err) |err| return err;
    assert(core.open.items.len == ui.base);
    if (ui.mode == .render) core.endRender(index);

    ui.current = outer_view;
    ui.key = outer_key;
    ui.base = outer_base;
    ui.depth -= 1;
    // The body that ran may have moved the rows or the scratch tapes.
    if (ui.depth != 0) ui.tape = ui.tapeOfCurrent();
    ui.nodes = outer_nodes;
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
/// `clickable`. A body reacts to the click here, and the next frame shows
/// what it changed. False whenever the body runs to render.
pub fn wasClicked(ui: *const Ui, node: Node) bool {
    if (ui.mode != .event or ui.err != null) return false;
    return switch (ui.core.delivery.?) {
        .click => |key| key == ui.keyOf(node),
        else => false,
    };
}

/// Whether the event this body runs for is a key binding that matched
/// `action`. Every body on the way to the focused element's view sees it,
/// or the root's body alone when nothing is focused.
pub fn wasAction(ui: *const Ui, action: input.Action) bool {
    if (ui.mode != .event or ui.err != null) return false;
    return switch (ui.core.delivery.?) {
        .action => |matched| matched == action,
        else => false,
    };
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
        else => null,
    };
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
/// keeps the offset.
pub fn scrollTo(ui: *Ui, node: Node, offset: geometry.Point) void {
    if (ui.err != null) return;
    const located = ui.locateClip(node) orelse return;
    switch (ui.mode) {
        // Paint keeps it within the content once layout has measured it.
        .render => located.tape.clips.items[located.clip].offset = offset,
        .event => _ = ui.core.scrollTo(ui.current, located.clip, offset),
    }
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

const Appended = struct { index: u32, key: Tape.Key };

inline fn append(ui: *Ui, kind: Tape.Kind, box: style.Box) Allocator.Error!Appended {
    if (ui.err) |err| return err;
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
    ui.nodes.len += 1;
    ui.nodes.set(index, .{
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
            .padding = box.padding,
            .gap = box.gap,
            .scroll = box.scroll,
        },
        .paint = .{
            .background = box.background,
            .border_color = box.border.color,
            .border_widths = box.border.widths,
            .radius = box.radius,
        },
        .payload = 0,
        .rect = undefined,
    });
    if (box.isTarget()) try ui.appendTarget(.init(index, box));
    if (box.isClip()) try ui.appendClip(index, key, box.scroll);
    return .{ .index = index, .key = key };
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

/// Makes room in the tape for one more element.
fn reserveNode(ui: *Ui) Allocator.Error!void {
    @branchHint(.cold);
    const nodes = &ui.tape.nodes;
    nodes.len = ui.nodes.len;
    try nodes.ensureUnusedCapacity(ui.core.gpa, 1);
    ui.nodes = nodes.slice();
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
