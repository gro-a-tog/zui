//! An inspector over one window, drawn by zui over the window's own scene.
//!
//! F12 turns picking on and off. While it is on, the element under the
//! pointer is marked, a press selects the element under it, and a panel
//! down the window's right side shows the element: its box, the view that
//! declared it and why that view's body last ran, and each value of its
//! computed style with what set it and what that overrode. Shift+F12 turns
//! the outlines of gpui's debug mode on and off, which `outlines.zig`
//! draws. A pick reads the last layout and takes the pointer's events from
//! the window, so it runs no body of the app.
//!
//! The panel is `Panel`, a zui view in a window of its own that has no
//! platform and no renderer. It lays out and paints with the inspected
//! window's text system, so that its glyphs land in the atlas the window's
//! renderer reads, and `push` lays its segments over the window's scene
//! before the renderer draws, and `pop` takes them off after. A segment
//! pushed gets a generation that no segment of the window has, which the
//! renderer's copy of the segments, kept by index, tells apart.
//!
//! The session owns what it allocates, and a window it draws over keeps
//! the capacity its pushes needed, so that a steady inspected frame
//! allocates nothing. Modelled on std/heap/ArenaAllocator.zig for the
//! arena the panel's body explains into and resets, and on the unmanaged
//! lists of std/array_list.zig for the rest.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const css_classes = @import("../css/classes.zig");
const inspect = @import("../inspect.zig");
const Core = @import("../Window.zig");
const origins = @import("origins.zig");
const outlines = @import("outlines.zig");
const Panel = @import("panel.zig").Panel;
const Runs = @import("Runs.zig");
const SheetFile = @import("SheetFile.zig");
const Rect = geometry.Rect;
const Session = @This();

gpa: Allocator,
io: Io,
/// Whether the pointer picks and the panel shows.
is_picking: bool,
/// Whether every element is outlined.
is_outlined: bool,
/// The element under the pointer, while picking.
hovered: ?inspect.Picked = null,
/// The element a press selected, which stays selected while picking is off.
selected: ?inspect.Picked = null,
/// The window the panel's body reads, while `update` runs it.
target: ?*const Core = null,
/// The compiled sheets whose classes `origins` names.
options: origins.Options,
/// What the panel's body explains into, which `update` resets.
arena: std.heap.ArenaAllocator,
/// The window the panel is the root view of.
panel: Core,
panel_width: f32,
/// What draws over the window under the panel: the outlines and the marks
/// of the hovered and the selected element.
marks: std.ArrayList(scene.Record) = .empty,
/// Moves on whenever `marks` changes.
marks_generation: u32 = 0,
/// The sheet file the session watches, or null.
sheet: ?SheetFile = null,
/// Why each view of the window last ran, which the session keeps in a
/// build whose window does not keep it.
runs: Runs.InSession = Runs.in_session,
/// Whether what the session draws changed since the window last drew.
is_changed: bool = true,
/// Whether the panel's body has to run again.
is_stale: bool = true,
/// Whether the last draw had anything of the session's in it.
was_drawn: bool = false,
/// Whether the next draw draws all of the window again, since what the
/// session draws changed, or went.
is_damaged: bool = false,
/// What each pushed segment carried the last time, by its place among the
/// session's segments: the marks first, then the panel's.
pushed: std.ArrayList(Pushed) = .empty,
/// The generation the next pushed segment that changed gets.
stamp: u32 = first_stamp,
/// Where `push` found the window's lists, which `pop` puts back.
bases: Bases = .{},

pub const Options = struct {
    /// The compiled sheets whose classes the app puts over its elements.
    classes: []const *const css_classes.Compiled = &.{},
    /// A file that holds the window's sheet, relative to the working
    /// directory, which the session reads again whenever it changes.
    sheet_path: ?[]const u8 = null,
    is_picking: bool = false,
    is_outlined: bool = false,
    /// How wide the panel is, in logical pixels, at most: never more than
    /// two fifths of the window.
    panel_width: f32 = 460,
};

/// A generation no segment that zui paints reaches, since each paint moves
/// a segment's generation on by one.
const first_stamp: u32 = 1 << 31;

const Pushed = struct {
    index: u32 = std.math.maxInt(u32),
    source: u32 = 0,
    stamp: u32 = 0,
};

const Bases = struct {
    segments: usize = 0,
    placements: usize = 0,
    items: usize = 0,
};

/// Starts an inspector over `core`, with nothing picked. The window's
/// record of why each body ran starts here in a build that is not a debug
/// build.
pub fn create(gpa: Allocator, io: Io, core: *Core, options: Options) !*Session {
    const session = try gpa.create(Session);
    errdefer gpa.destroy(session);
    session.* = .{
        .gpa = gpa,
        .io = io,
        .is_picking = options.is_picking,
        .is_outlined = options.is_outlined,
        .options = .{ .classes = options.classes },
        .arena = .init(gpa),
        .panel = undefined,
        .panel_width = options.panel_width,
    };
    errdefer session.arena.deinit();
    session.panel = try .init(gpa, io, Panel, .{ .session = session }, .{ .size = sizeOf(session.panelRect(core.scene.viewport)), .scale = core.scene.scale });
    errdefer session.panel.deinit();
    if (comptime Runs.is_hooked) try core.runs.start(gpa, core) else try session.runs.start(gpa, core);
    if (options.sheet_path) |path| session.sheet = .init(.cwd(), path);
    return session;
}

pub fn destroy(session: *Session) void {
    const gpa = session.gpa;
    session.panel.deinit();
    session.arena.deinit();
    session.marks.deinit(gpa);
    session.pushed.deinit(gpa);
    if (session.sheet) |*file| file.deinit(gpa);
    if (comptime !Runs.is_hooked) session.runs.deinit(gpa);
    gpa.destroy(session);
}

/// Hands `event` to `window`, the `zui.Window(Backend)` the session
/// inspects, unless the session takes it, and notes which views it marked
/// to run, as the app's loop hands an event to a window.
pub fn dispatch(session: *Session, window: anytype, event: input.Event) !void {
    const core = &window.core;
    if (session.take(core, event)) return;
    try session.observe(core, .invalidated, null);
    const passes = core.pending.event_passes;
    try window.dispatch(event);
    // An event that ran no body marked the views that watch a state it
    // changed, such as the hovered element.
    const cause: Runs.Cause = if (core.pending.event_passes != passes) .event else .watched;
    try session.observe(core, cause, deliveryOf(event));
}

/// Hands `window` the wakes in `drained` as `zui.Window(Backend).wake`
/// does, and notes the views they marked.
pub fn wake(session: *Session, window: anytype, drained: input.Wake.Drained) !void {
    try session.observe(&window.core, .invalidated, null);
    try window.wake(drained);
    try session.observe(&window.core, .wake, .wake);
}

/// Runs the timers of `window` that are due by `now` as
/// `zui.Window(Backend).runTimers` does, notes the views they marked, and
/// asks about the sheet file.
pub fn runTimers(session: *Session, window: anytype, now: Io.Timestamp) !void {
    try session.observe(&window.core, .invalidated, null);
    try window.runTimers(now);
    try session.observe(&window.core, .timer, .timer);
    try session.poll(window, now);
}

/// Runs the views of `window` that asked for the next frame, as
/// `zui.Window(Backend).runFrameTimers` does, and notes them.
pub fn runFrameTimers(session: *Session, window: anytype) !void {
    try session.observe(&window.core, .invalidated, null);
    try window.runFrameTimers();
    try session.observe(&window.core, .timer, .timer);
}

/// Notes `cause` on the views of `core` marked to run since the last
/// call, in a build where the window does not note them itself.
pub fn observe(session: *Session, core: *Core, cause: Runs.Cause, delivery: ?Runs.Delivery) Allocator.Error!void {
    if (comptime Runs.is_hooked) return;
    try session.runs.observe(session.gpa, core, cause, delivery);
}

/// The record of why each view of `core` last ran: the window's own in a
/// debug build, and the session's in any other.
pub fn record(session: *const Session, core: *const Core) *const Runs {
    return if (comptime Runs.is_hooked) &core.runs else &session.runs;
}

/// The kind of event pass `event` runs, as far as the record says it.
fn deliveryOf(event: input.Event) ?Runs.Delivery {
    return switch (event) {
        .pointer_button => .click,
        .pointer_move, .pointer_leave => .pointer,
        .scroll => .scroll,
        .key => .key,
        .text, .commit => .text,
        .focus => .focus,
        else => null,
    };
}

/// Takes `event` from the window when it is the inspector's: F12 and
/// Shift+F12, and the pointer's moves and presses while picking, and
/// returns whether it did. An event it takes reaches no view of the window.
pub fn take(session: *Session, core: *const Core, event: input.Event) bool {
    switch (event) {
        .key => |key| {
            // F12 with Ctrl, Alt or Super held is the window's: Ctrl+Shift+F12
            // shows the frame overlay of `hud`, which the window takes after
            // this.
            const held = key.keystroke.mods.withoutLocks();
            if (key.keystroke.key != .f12 or held.ctrl or held.alt or held.super) return false;
            if (key.pressed and !key.repeat) {
                if (key.keystroke.mods.shift) {
                    session.is_outlined = !session.is_outlined;
                } else {
                    session.is_picking = !session.is_picking;
                    session.hovered = null;
                }
                session.is_changed = true;
                session.is_stale = true;
            }
            return true;
        },
        .pointer_move => |at| {
            if (!session.is_picking) return false;
            session.hover(inspect.pick(core, at));
            return true;
        },
        .pointer_leave => {
            if (!session.is_picking) return false;
            session.hover(null);
            return true;
        },
        .pointer_button => |button| {
            if (!session.is_picking) return false;
            if (button.pressed) {
                session.selected = inspect.pick(core, button.position);
                session.is_changed = true;
                session.is_stale = true;
            }
            return true;
        },
        else => return false,
    }
}

fn hover(session: *Session, picked: ?inspect.Picked) void {
    if (std.meta.eql(picked, session.hovered)) return;
    session.hovered = picked;
    session.is_changed = true;
    session.is_stale = true;
}

/// Whether the window needs a frame for the session alone.
pub fn needsFrame(session: *const Session) bool {
    return session.is_changed;
}

/// Reads the sheet file and hands its text to `window`, the
/// `zui.Window(Backend)` the session inspects.
pub fn load(session: *Session, window: anytype) !SheetFile.Outcome {
    const file = &(session.sheet orelse return .same);
    const outcome = try file.load(session.gpa, session.io, window);
    session.is_stale = true;
    return outcome;
}

/// Asks about the sheet file once its deadline passed, by `now` on the
/// awake clock, and hands `window` its text when it changed, as
/// `SheetFile.poll` does.
pub fn poll(session: *Session, window: anytype, now: Io.Timestamp) !void {
    const file = &(session.sheet orelse return);
    if (try file.poll(session.gpa, session.io, now, window) == .same) return;
    session.is_stale = true;
    session.is_changed = true;
}

/// When `poll` next asks about the sheet file, or null for no file.
pub fn nextDeadline(session: *const Session) ?Io.Timestamp {
    const file = session.sheet orelse return null;
    return file.deadline orelse .{ .nanoseconds = 0 };
}

/// Brings what the session draws up to date with `core`, whose `update`
/// ran just before and returned `is_window_changed`, and returns whether
/// it changed. `system` is the window's text system.
pub fn update(session: *Session, core: *Core, system: anytype, is_window_changed: bool) !bool {
    // A debug build's window keeps the record after every render.
    if (comptime !Runs.is_hooked) session.runs.scan(core);
    const is_drawn = session.is_picking or session.is_outlined;
    if (!is_drawn and !session.was_drawn) {
        session.is_changed = false;
        session.is_damaged = false;
        return false;
    }
    var is_changed = session.is_changed or (is_drawn != session.was_drawn);
    if (is_window_changed or session.is_changed) {
        try session.mark(core);
        is_changed = true;
    }
    if (session.is_picking) {
        if (is_window_changed) session.is_stale = true;
        session.panel.setViewport(sizeOf(session.panelRect(core.scene.viewport)), core.scene.scale);
        if (session.is_stale) session.panel.invalidate(Core.root);
        session.is_stale = false;
        _ = session.arena.reset(.retain_capacity);
        session.target = core;
        defer session.target = null;
        if (try session.panel.update(system)) is_changed = true;
    }
    session.was_drawn = is_drawn;
    session.is_changed = false;
    session.is_damaged = is_changed;
    return is_changed;
}

/// Writes the outlines and the marks of the hovered and the selected
/// element.
fn mark(session: *Session, core: *const Core) Allocator.Error!void {
    const gpa = session.gpa;
    session.marks.clearRetainingCapacity();
    session.marks_generation +%= 1;
    if (session.is_outlined) try outlines.appendAll(gpa, core, &session.marks);
    if (!session.is_picking) return;
    if (session.hovered) |picked| if (picked.find(core)) |element| try outlines.appendMark(gpa, core, element, .rgb(0x8ab4f8), &session.marks);
    if (session.selected) |picked| if (picked.find(core)) |element| try outlines.appendMark(gpa, core, element, .rgb(0xf7cf6a), &session.marks);
}

/// Where the panel stands in a window of size `viewport`.
fn panelRect(session: *const Session, viewport: geometry.Size) Rect {
    const w = @min(session.panel_width, @max(viewport.w * 0.4, 1));
    return .{ .x = viewport.w - w, .y = 0, .w = w, .h = @max(viewport.h, 1) };
}

/// Lays what the session draws over `window`, the inspected window's
/// scene, for one draw: the marks, and the panel's segments moved to its
/// place, with the texels its glyphs added. `pop` takes them off.
pub fn push(session: *Session, window: *scene.Scene) Allocator.Error!void {
    const gpa = session.gpa;
    const panel = &session.panel.scene;
    const shows = session.is_picking;
    const segments = 1 + if (shows) panel.segments.items.len else 0;
    try window.segments.ensureUnusedCapacity(gpa, segments);
    try window.placements.ensureUnusedCapacity(gpa, 1 + panel.placements.items.len);
    try window.items.ensureUnusedCapacity(gpa, 1 + panel.items.items.len);
    try window.uploads.ensureUnusedCapacity(gpa, panel.uploads.items.len);
    try window.upload_bytes.ensureUnusedCapacity(gpa, panel.upload_bytes.items.len);
    if (session.pushed.items.len < segments) try session.pushed.appendNTimes(gpa, .{}, segments - session.pushed.items.len);
    session.bases = .{ .segments = window.segments.items.len, .placements = window.placements.items.len, .items = window.items.items.len };
    if (session.is_damaged) window.damageAll();

    const whole: Rect = .{ .w = window.viewport.w, .h = window.viewport.h };
    if (session.marks.items.len != 0) {
        const at: u32 = @intCast(window.segments.items.len);
        window.segments.appendAssumeCapacity(.{
            .generation = session.stampOf(0, at, session.marks_generation),
            .records = session.marks,
            .bounds = whole,
        });
        window.items.appendAssumeCapacity(.{ .segment = at, .first = 0, .len = @intCast(session.marks.items.len), .placement = @intCast(window.placements.items.len) });
        window.placements.appendAssumeCapacity(.{ .clip = whole });
    }
    if (!shows) return;

    const rect = session.panelRect(window.viewport);
    const first_segment: u32 = @intCast(window.segments.items.len);
    const first_placement: u32 = @intCast(window.placements.items.len);
    for (panel.segments.items, 0..) |segment, i| {
        var moved = segment;
        const at = first_segment + @as(u32, @intCast(i));
        moved.generation = session.stampOf(1 + i, at, segment.generation);
        window.segments.appendAssumeCapacity(moved);
    }
    for (panel.placements.items) |placement| {
        const clip = moveRect(placement.clip, rect.x, rect.y);
        window.placements.appendAssumeCapacity(.{
            .offset = .{ .x = placement.offset.x + rect.x, .y = placement.offset.y + rect.y },
            .clip = intersect(clip, rect),
            .opacity = placement.opacity,
        });
    }
    for (panel.items.items) |item| window.items.appendAssumeCapacity(.{
        .segment = item.segment + first_segment,
        .first = item.first,
        .len = item.len,
        .placement = item.placement + first_placement,
    });
    // The panel's window has no renderer, so its texels go to this one's,
    // once.
    const bytes: u32 = @intCast(window.upload_bytes.items.len);
    for (panel.uploads.items) |upload| {
        var moved = upload;
        moved.start += bytes;
        window.uploads.appendAssumeCapacity(moved);
    }
    window.upload_bytes.appendSliceAssumeCapacity(panel.upload_bytes.items);
    panel.uploads.clearRetainingCapacity();
    panel.upload_bytes.clearRetainingCapacity();
}

/// Takes off what `push` laid over `window`, once its renderer has drawn.
pub fn pop(session: *Session, window: *scene.Scene) void {
    const bases = session.bases;
    window.segments.shrinkRetainingCapacity(bases.segments);
    window.placements.shrinkRetainingCapacity(bases.placements);
    window.items.shrinkRetainingCapacity(bases.items);
}

/// The generation for the session's segment `slot` pushed at index `at`
/// with generation `source` of its own: the same as last time when both
/// are, and a stamp the renderer has never seen otherwise.
fn stampOf(session: *Session, slot: usize, at: u32, source: u32) u32 {
    const pushed = &session.pushed.items[slot];
    if (pushed.index == at and pushed.source == source and pushed.stamp != 0) return pushed.stamp;
    session.stamp = if (session.stamp == std.math.maxInt(u32)) first_stamp else session.stamp + 1;
    pushed.* = .{ .index = at, .source = source, .stamp = session.stamp };
    return session.stamp;
}

fn moveRect(rect: Rect, x: f32, y: f32) Rect {
    return .{ .x = rect.x + x, .y = rect.y + y, .w = rect.w, .h = rect.h };
}

/// What `a` and `b` share, which is empty at `a`'s corner when nothing.
fn intersect(a: Rect, b: Rect) Rect {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(@min(a.x + a.w, b.x + b.w) - x, 0), .h = @max(@min(a.y + a.h, b.y + b.h) - y, 0) };
}

fn sizeOf(rect: Rect) geometry.Size {
    return .{ .w = rect.w, .h = rect.h };
}
