//! What a view's `render` receives: the calls that declare its elements.
//!
//! A body declares elements in order. `open` starts one and `close` ends it,
//! as `start` and `end` do for a `std.Progress.Node` (std/Progress.zig), and
//! `mount` puts a child view in a slot. Every declaration goes straight into
//! the tape of the view whose body is running.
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
/// The view whose body is running.
current: u32,
/// That view's key, which stands in for the key of a parent above its first
/// element.
key: Tape.Key,
/// That view's tape. It points into the window's rows, which move when a
/// mount adds a row.
tape: *Tape,
/// Where that view's open elements start in `core.open`.
base: usize,
err: ?Allocator.Error = null,

/// Opens an element that arranges the elements declared before its `close`.
/// A body declares one element, or one mounted view, at its top, and
/// everything else inside it.
pub fn open(ui: *Ui, box: style.Box) Node {
    const element = ui.append(.box, box) catch |err| return ui.fail(err);
    ui.core.open.appendAssumeCapacity(.{ .node = element.index, .key = element.key, .children = 0 });
    return @fromBackingInt(element.index);
}

/// Closes `node`, which must be the innermost open element.
pub fn close(ui: *Ui, node: Node) void {
    if (ui.err != null) return;
    const core = ui.core;
    assert(core.open.items.len > ui.base);
    const innermost = core.open.pop().?;
    assert(innermost.node == @backingInt(node));
    ui.tape.nodes.items(.end)[innermost.node] = @intCast(ui.tape.nodes.len);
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
pub fn mount(ui: *Ui, comptime V: type, props: V.Props, box: style.Box) Node {
    const slot = ui.append(.slot, box) catch |err| return ui.fail(err);
    const core = ui.core;
    const child = core.mountView(V, slot.key, ui.current, slot.index) catch |err| return ui.fail(err);
    ui.tape = core.tapeOf(ui.current);
    ui.tape.nodes.items(.payload)[slot.index] = child;

    const hash = view.hashProps(props);
    const views = core.views.slice();
    if (views.items(.dirty)[child].render or views.items(.props_hash)[child] != hash) {
        views.items(.props_hash)[child] = hash;
        const state = view.Instance(V).stateOf(views.items(.header)[child]);
        ui.run(V, state, child, props) catch |err| return ui.fail(err);
    }
    return @fromBackingInt(slot.index);
}

/// Runs the body of view `index`, whose state is `state`, into that view's
/// tape, and then destroys the views it stopped mounting. zui calls this
/// where it can name a view type: in `mount`, and for a window's root.
pub fn run(ui: *Ui, comptime V: type, state: *V, index: u32, props: V.Props) Allocator.Error!void {
    const core = ui.core;
    const outer_view = ui.current;
    const outer_key = ui.key;
    const outer_base = ui.base;

    ui.current = index;
    ui.key = core.views.items(.key)[index];
    ui.base = core.open.items.len;
    ui.tape = core.beginRender(index);
    const result: Allocator.Error!void = state.render(ui, props);
    result catch |err| {
        if (ui.err == null) ui.err = err;
    };
    // A failed body leaves its view and every view above it marked to run,
    // and sweeps nothing: it may have stopped before a mount it would make.
    if (ui.err) |err| return err;
    assert(core.open.items.len == ui.base);
    core.endRender(index);

    ui.current = outer_view;
    ui.key = outer_key;
    ui.base = outer_base;
    ui.tape = core.tapeOf(outer_view);
}

const Appended = struct { index: u32, key: Tape.Key };

fn append(ui: *Ui, kind: Tape.Kind, box: style.Box) Allocator.Error!Appended {
    if (ui.err) |err| return err;
    const core = ui.core;
    const nodes = &ui.tape.nodes;
    try nodes.ensureUnusedCapacity(core.gpa, 1);
    try core.open.ensureUnusedCapacity(core.gpa, 1);

    const index: u32 = @intCast(nodes.len);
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
    nodes.appendAssumeCapacity(.{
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
    return .{ .index = index, .key = key };
}

/// Keeps the first failure and returns a node for the caller to hand back.
/// `close` ignores every node once a failure is kept.
fn fail(ui: *Ui, err: Allocator.Error) Node {
    if (ui.err == null) ui.err = err;
    return .root;
}
