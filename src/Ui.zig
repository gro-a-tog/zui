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
/// The columns of that tape, and its length while the body runs. Finding
/// the columns again for every element costs more than writing one, so the
/// tape learns its new length only when the body ends.
nodes: std.MultiArrayList(Tape.Element).Slice = .empty,
/// Where that view's open elements start in `core.open`.
base: usize,
err: ?Allocator.Error = null,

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
pub fn mount(ui: *Ui, comptime V: type, props: V.Props, box: style.Box) Node {
    const slot = ui.append(.slot, box) catch |err| return ui.fail(err);
    const core = ui.core;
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
    ui.nodes.items(.payload)[element.index] = @intCast(tape.texts.items.len);
    tape.texts.appendAssumeCapacity(.{
        .start = @intCast(start),
        .len = @intCast(tape.bytes.items.len - start),
        .font = look.font,
        .size = look.size,
        .line_height = look.line_height orelse 0,
        .color = look.color,
        .wrap = look.wrap,
    });
}

fn failText(ui: *Ui, err: Allocator.Error) void {
    if (ui.err == null) ui.err = err;
}

/// Runs the body of view `index`, whose state is `state`, into that view's
/// tape, and then destroys the views it stopped mounting. zui calls this
/// where it can name a view type: in `mount`, and for a window's root.
pub fn run(ui: *Ui, comptime V: type, state: *V, index: u32, props: V.Props) Allocator.Error!void {
    const core = ui.core;
    const outer_view = ui.current;
    const outer_key = ui.key;
    const outer_base = ui.base;
    const outer_nodes = ui.nodes;

    ui.current = index;
    ui.key = core.views.items(.key)[index];
    ui.base = core.open.items.len;
    ui.tape = core.beginRender(index);
    ui.nodes = ui.tape.nodes.slice();
    const result: Allocator.Error!void = state.render(ui, props);
    result catch |err| {
        if (ui.err == null) ui.err = err;
    };
    ui.tape.nodes.len = ui.nodes.len;
    // A failed body leaves its view and every view above it marked to run,
    // and sweeps nothing: it may have stopped before a mount it would make.
    if (ui.err) |err| return err;
    assert(core.open.items.len == ui.base);
    core.endRender(index);

    ui.current = outer_view;
    ui.key = outer_key;
    ui.base = outer_base;
    ui.tape = core.tapeOf(outer_view);
    ui.nodes = outer_nodes;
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
