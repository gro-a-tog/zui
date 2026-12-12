//! Why each view's body last ran, which a window keeps in a debug build
//! and, in any build, while an inspector looks at it.
//!
//! A body runs to render for one of the reasons `docs/design.md` gives:
//! its parent mounted it for the first time, its parent handed it props
//! that hash differently, the inherited values around its slot changed and
//! it had read them, or an invalidation named it or a view under it. An
//! invalidation comes from an event's pass, a worker's wake, a timer, a
//! state the body watched, or a call of `invalidate`.
//!
//! The marks come in one of two ways. A debug build's window notes each
//! invalidation as it marks the view, from the event pass under way, as
//! gpui keeps its inspector in a build with debug assertions. Any other
//! build pays nothing for them: there an inspector calls `observe` after
//! each event, wake and timer it hands the window, which compares the
//! views marked to run with those it saw marked before. After the bodies
//! of a frame, `scan` finds the views whose count of runs moved since it
//! last looked, and takes their causes from the marks, the props and the
//! group their slots hand them, so that a run of a body pays nothing for
//! the record either.
//!
//! The causes are a `std.EnumSet`, as std/enums.zig makes one, the records
//! a `std.ArrayList` with the allocator on each call, and the marks that
//! `observe` saw a `std.bit_set.Dynamic`.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const event_pass = @import("../event_pass.zig");
const inherit = @import("../inherit.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const Runs = @This();

/// Whether an inspector looks, which `start` and `stop` say.
is_on: bool = false,
/// What an invalidation outside an event pass gives the view it names.
cause: Cause = .invalidated,
/// What the event pass under way delivers, or the last one delivered.
delivery: Delivery = .click,
/// By view, as an index into the window's views.
list: std.ArrayList(Run) = .empty,
/// The views marked to run when `observe` last looked, and its scratch:
/// the views a call marked, and those of them above another it marked.
marked: std.bit_set.Dynamic = .{},
fresh: std.bit_set.Dynamic = .{},
inner: std.bit_set.Dynamic = .{},

/// Whether the window notes each mark itself as it makes it, and each run
/// after the bodies of a frame: in a debug build. Without, those paths
/// hold no code for the record.
pub const is_hooked = builtin.mode == .debug;

/// What a window keeps of the record: the record in a debug build, where
/// the window notes each run, and nothing in any other, where a session
/// keeps its own, so that a window no inspector looks at keeps the size it
/// had. `std.heap.DebugAllocator` keeps a field only in the builds that use
/// it the same way.
pub const InWindow = if (is_hooked) Runs else void;
pub const in_window: InWindow = if (is_hooked) .{} else {};

/// What a session keeps of the record: nothing in a debug build, where the
/// window keeps it, and the record in any other.
pub const InSession = if (is_hooked) void else Runs;
pub const in_session: InSession = if (is_hooked) {} else .{};

/// Why a body ran.
pub const Cause = enum {
    /// Its parent mounted it for the first time.
    new,
    /// Its parent's body ran and handed it props that hash differently
    /// than the last time it ran.
    props,
    /// Its parent's body ran, and the inherited values around its slot,
    /// which its body read, changed.
    inherited,
    /// The pass of an input event was for it: a click, a key, text, a
    /// move of the focus, a scroll or a step of a drag.
    event,
    /// A worker's wake or the desktop's answer was for it.
    wake,
    /// A timer it declared came due, or it asked for the next frame.
    timer,
    /// A state its body asked about changed under the pointer or the
    /// focus, such as `Ui.isHovered`.
    watched,
    /// A call of `invalidate` named it: the app's `window.invalidate()`
    /// for the root, or zui's own, such as a list that needs more rows.
    invalidated,
    /// Only a view under it was marked, and every run starts at the root.
    descendant,
};

pub const Causes = std.EnumSet(Cause);

/// What an event pass delivered, as a person names it: the kinds of
/// `event_pass.Delivery`, with a click of the pointer told from a drag or a
/// drop.
pub const Delivery = enum {
    click,
    action,
    key,
    release,
    focus,
    text,
    scroll,
    /// A drag or a drop of the pointer.
    pointer,
    wake,
    timer,
    /// A keystroke, for a body that watches every keystroke, as
    /// `Keyboard.zig` shows them.
    keystroke,
    /// A transition or an animation of an element started, ended or was
    /// cancelled.
    motion,

    pub fn of(delivery: event_pass.Delivery) Delivery {
        return switch (delivery) {
            .click => .click,
            .action => .action,
            .key => .key,
            .release => .release,
            .focus => .focus,
            .text => .text,
            .scroll => .scroll,
            .pointer => |delivered| switch (delivered.event) {
                .click => .click,
                .drag, .drop => .pointer,
            },
            .wake => .wake,
            .timer => .timer,
            .keystroke => .keystroke,
            .motion => .motion,
        };
    }
};

/// What a window keeps of one view.
pub const Run = struct {
    /// The frame of its last run, as `Window.frame` counts frames, or 0
    /// when it has not run since the window began to record.
    frame: u32 = 0,
    causes: Causes = .empty,
    /// What the event pass that caused the run delivered, when `causes`
    /// holds `event`, `wake` or `timer`.
    delivery: ?Delivery = null,
    /// What the invalidations since its last run asked, which its next run
    /// takes.
    marks: Causes = .empty,
    marked_delivery: ?Delivery = null,
    /// What `scan` last saw of the view: its key, its count of runs, the
    /// hash of its props, and the groups its slot handed it.
    key: Tape.Key = @fromBackingInt(0),
    renders: u32 = 0,
    props_hash: u64 = 0,
    group: inherit.Group = .defaults,
    declared: inherit.Group = .defaults,

    /// Writes the frame and the causes, as `frame 12: event (click)`.
    pub fn format(run: Run, writer: *Writer) Writer.Error!void {
        if (run.frame == 0) return writer.writeAll("not run");
        try writer.print("frame {d}:", .{run.frame});
        var causes = run.causes.iterator();
        var is_first = true;
        while (causes.next()) |cause| : (is_first = false) {
            try writer.print("{s}{t}", .{ if (is_first) " " else ", ", cause });
            if (run.delivery) |delivery| switch (cause) {
                .event, .wake, .timer => try writer.print(" ({t})", .{delivery}),
                else => {},
            };
        }
    }
};

/// Says that an inspector looks. A record that holds nothing yet, as in a
/// build without the window's hooks, takes what each view of `core` holds
/// now as where the next runs start from.
pub fn start(runs: *Runs, gpa: Allocator, core: *const Core) Allocator.Error!void {
    runs.is_on = true;
    if (runs.list.items.len != 0) return;
    try runs.reserve(gpa, core.views.len);
    runs.list.clearRetainingCapacity();
    runs.grow(core.views.len);
    const views = core.views.slice();
    for (runs.list.items, 0..) |*run, index| {
        const handed = core.handed.items[index];
        run.* = .{
            .key = views.items(.key)[index],
            .renders = views.items(.renders)[index],
            .props_hash = handed.props_hash,
            .group = handed.group,
            .declared = handed.declared,
        };
    }
}

/// Says that no inspector looks any more. What the record holds stays.
pub fn stop(runs: *Runs) void {
    runs.is_on = false;
}

/// Makes room for `views` rows, so that noting a run allocates nothing.
pub fn reserve(runs: *Runs, gpa: Allocator, views: usize) Allocator.Error!void {
    try runs.list.ensureTotalCapacity(gpa, views);
}

pub fn deinit(runs: *Runs, gpa: Allocator) void {
    runs.list.deinit(gpa);
    runs.marked.deinit(gpa);
    runs.fresh.deinit(gpa);
    runs.inner.deinit(gpa);
    runs.* = undefined;
}

/// What the window keeps of view `index`, or null when the view has not
/// run since the window began to record.
pub fn of(runs: *const Runs, index: u32) ?Run {
    if (index >= runs.list.items.len) return null;
    const run = runs.list.items[index];
    return if (run.frame == 0) null else run;
}

/// Notes that the event pass under way delivers `delivery`. The window
/// calls it as a body begins to run in an event pass.
pub fn noteDelivery(runs: *Runs, delivery: event_pass.Delivery) void {
    runs.delivery = .of(delivery);
}

/// Notes that an invalidation named view `index`: the event pass that ran
/// through it, when one did, and otherwise `cause`. The window calls it
/// as it marks the view. A debug build's window calls it.
pub fn noteMarked(runs: *Runs, core: *const Core, index: u32) void {
    const run = runs.at(index) orelse return;
    if (core.views.items(.dirty)[index].event) {
        run.marks.insert(causeOf(runs.delivery));
        run.marked_delivery = runs.delivery;
    } else run.marks.insert(runs.cause);
}

/// Notes `cause`, and `delivery` for an event, on each view that the
/// window marked to run since the last call: the deepest of those, since a
/// mark goes on to every view above the one it names, and those run as
/// `descendant`. An inspector in a build without the window's hooks calls
/// it before and after each event, wake and timer it hands the window,
/// with `invalidated` before, for what the app marked between them.
pub fn observe(runs: *Runs, gpa: Allocator, core: *const Core, cause: Cause, delivery: ?Delivery) Allocator.Error!void {
    const views = core.views.slice();
    const len = views.len;
    try runs.reserve(gpa, len);
    runs.grow(len);
    if (runs.marked.bit_length < len) {
        try runs.marked.resize(gpa, len, false);
        try runs.fresh.resize(gpa, len, false);
        try runs.inner.resize(gpa, len, false);
    }
    const dirty = views.items(.dirty);
    const parents = views.items(.parent);
    runs.fresh.unsetAll();
    runs.inner.unsetAll();
    for (dirty, 0..) |marks, index| {
        if (marks.render and !runs.marked.isSet(index)) runs.fresh.set(index);
    }
    var fresh = runs.fresh.iterator(.{});
    while (fresh.next()) |index| {
        if (index != Core.root and runs.fresh.isSet(parents[index])) runs.inner.set(parents[index]);
    }
    fresh = runs.fresh.iterator(.{});
    while (fresh.next()) |index| {
        runs.marked.set(index);
        if (runs.inner.isSet(index)) continue;
        const run = &runs.list.items[index];
        run.marks.insert(cause);
        if (delivery) |kind| run.marked_delivery = kind;
    }
}

/// Finds each view of `core` whose body ran since the last scan, and keeps
/// why with the frame it ran in. The window calls it after the bodies of a
/// frame ran.
pub fn scan(runs: *Runs, core: *const Core) void {
    const views = core.views.slice();
    runs.grow(views.len);
    for (runs.list.items, 0..) |*run, i| {
        const index: u32 = @intCast(i);
        if (index >= views.len) break;
        const key = views.items(.key)[index];
        // A row whose view was destroyed waits on the free list.
        if (core.by_key.get(key) != index) continue;
        const renders = views.items(.renders)[index];
        if (renders == run.renders and key == run.key) continue;
        const handed = core.handed.items[index];
        var causes = run.marks;
        // A row that a new view took counts its runs from none again.
        if (key != run.key or renders < run.renders or run.renders == 0) {
            causes = .initOne(.new);
        } else {
            if (index != Core.root and handed.props_hash != run.props_hash) causes.insert(.props);
            // A view marked by none of those ran for the group its slot
            // handed it, or was marked as the way to one under it.
            if (causes.count() == 0) {
                // The body read the group in the run before, which leaves
                // `read_at` at that run's count unless this run read it too.
                const was_reading = handed.read_at == run.renders or handed.read_at == renders;
                const is_handed = handed.group != run.group or handed.declared != run.declared;
                causes.insert(if (is_handed and was_reading) .inherited else .descendant);
            }
        }
        const has_delivery = causes.contains(.event) or causes.contains(.wake) or causes.contains(.timer);
        run.* = .{
            .frame = core.frame,
            .causes = causes,
            .delivery = if (has_delivery) run.marked_delivery else null,
            .key = key,
            .renders = renders,
            .props_hash = handed.props_hash,
            .group = handed.group,
            .declared = handed.declared,
        };
    }
    // The bodies that ran took their marks.
    if (runs.marked.bit_length != 0) {
        const dirty = views.items(.dirty);
        for (0..@min(dirty.len, runs.marked.bit_length)) |index| runs.marked.setValue(index, dirty[index].render);
    }
}

/// Gives each of the first `len` rows a record, as far as the room that
/// `reserve` made goes.
fn grow(runs: *Runs, len: usize) void {
    const list = &runs.list;
    const wanted = @min(len, list.capacity);
    if (wanted > list.items.len) list.appendNTimesAssumeCapacity(.{}, wanted - list.items.len);
}

/// The record of view `index`, which takes its place in the room that
/// `reserve` made, or null when no room was made for it.
fn at(runs: *Runs, index: u32) ?*Run {
    const list = &runs.list;
    if (index < list.items.len) return &list.items[index];
    if (index >= list.capacity) return null;
    list.appendNTimesAssumeCapacity(.{}, index + 1 - list.items.len);
    return &list.items[index];
}

/// What an event pass that delivers `delivery` causes.
fn causeOf(delivery: Delivery) Cause {
    return switch (delivery) {
        .wake => .wake,
        .timer => .timer,
        else => .event,
    };
}
