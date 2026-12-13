//! An inspector over one window, drawn by zui over the window's own scene
//! and in a window of the panel's own.
//!
//! F12 turns picking on and off. While it is on, the element under the
//! pointer is marked, a press selects the element under it, and a panel
//! shows the element: its box, the view that declared it and why that
//! view's body last ran, and each value of its computed style with what
//! set it and what that overrode. Shift+F12 turns the outlines of gpui's
//! debug mode on and off, which `outlines.zig` draws. A pick reads the last
//! layout and takes the pointer's events from the window, so it runs no
//! body of the app.
//!
//! The panel is `Panel`, a zui view that the app shows in a second window
//! of the platform's while picking is on, beside the inspected one, which
//! keeps its whole width. That window lays out and paints the panel with a
//! text system and a renderer of its own, as it would any root view, and
//! the session marks it to run when what the panel shows may have changed.
//! Closing it ends picking, as F12 does.
//!
//! The marks and the outlines lie over the inspected window's scene for
//! one draw: `drawOver` lays them on, draws, and takes them off, and a
//! frame and the redraw of a frame that a renderer drew on a stand-in both
//! draw through it. Each run of them that one clip cuts gets a placement of
//! its own, so an outline is cut by the scroll containers around its
//! element, as the element is. The segment pushed gets a generation that no
//! segment of the window has, which the renderer's copy of the segments,
//! kept by index, tells apart.
//!
//! The session owns what it allocates, and a window it draws over keeps
//! the capacity its pushes needed, so that a steady inspected frame
//! allocates nothing. Modelled on std/heap/ArenaAllocator.zig for the
//! arena the panel's body explains into and resets, and on the unmanaged
//! lists of std/array_list.zig for the rest.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const css_classes = @import("../css/classes.zig");
const inspect = @import("../inspect.zig");
const Core = @import("../Window.zig");
const origins = @import("origins.zig");
const outlines = @import("outlines.zig");
const Runs = @import("Runs.zig");
const SheetFile = @import("SheetFile.zig");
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
/// The window the session inspects, which the panel's body reads.
target: *const Core,
/// The compiled sheets whose classes `origins` names.
options: origins.Options,
/// What the panel's body explains into, which it resets each time it runs.
arena: std.heap.ArenaAllocator,
/// The core of the window that shows the panel, whose root view is a
/// `Panel`, while one does.
panel: ?*Core = null,
/// How wide the panel's window opens.
panel_width: f32,
/// What draws over the window: the outlines and the marks of the hovered
/// and the selected element.
marks: std.ArrayList(scene.Record) = .empty,
/// The runs of `marks` that each clip cuts, in order.
cuts: std.ArrayList(outlines.Cut) = .empty,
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
/// What the pushed segment carried the last time.
pushed: Pushed = .{},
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
    /// How wide the panel's window opens, in logical pixels.
    panel_width: f32 = 460,
};

/// The view that shows the picked element, which the panel's window has
/// for its root view, with the session in its props.
pub const Panel = @import("panel.zig").Panel;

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
        .target = core,
        .options = .{ .classes = options.classes },
        .arena = .init(gpa),
        .panel_width = options.panel_width,
    };
    errdefer session.arena.deinit();
    if (comptime Runs.is_hooked) try core.runs.start(gpa, core) else try session.runs.start(gpa, core);
    if (options.sheet_path) |path| session.sheet = .init(.cwd(), path);
    return session;
}

pub fn destroy(session: *Session) void {
    const gpa = session.gpa;
    session.arena.deinit();
    session.marks.deinit(gpa);
    session.cuts.deinit(gpa);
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
        .scroll, .scroll_from => .scroll,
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

/// Shows the panel in the window whose core is `panel`, whose root view is
/// a `Panel` with this session in its props, until `closePanel`. The
/// session marks that root to run whenever what the panel shows may have
/// changed.
pub fn showPanel(session: *Session, panel: *Core) void {
    session.panel = panel;
    panel.invalidate(Core.root);
}

/// Says that the panel's window closed, which ends picking, as F12 does.
pub fn closePanel(session: *Session) void {
    session.panel = null;
    if (!session.is_picking) return;
    session.is_picking = false;
    session.hovered = null;
    session.is_changed = true;
}

/// Brings what the session draws over `core` up to date, after `core`'s
/// `update` ran and returned `is_window_changed`, and returns whether it
/// changed. Marks the panel's window to run the panel's body when what it
/// shows may have changed: a pick, a frame of the window that drew, or a
/// reload.
pub fn update(session: *Session, core: *Core, is_window_changed: bool) Allocator.Error!bool {
    // A debug build's window keeps the record after every render.
    if (comptime !Runs.is_hooked) session.runs.scan(core);
    if (session.is_stale or is_window_changed) {
        if (session.panel) |panel| panel.invalidate(Core.root);
        session.is_stale = false;
    }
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
    session.cuts.clearRetainingCapacity();
    session.marks_generation +%= 1;
    if (session.is_outlined) try outlines.appendAll(gpa, core, &session.marks, &session.cuts);
    if (!session.is_picking) return;
    if (session.hovered) |picked| if (picked.find(core)) |element| try outlines.appendMark(gpa, core, element, .rgb(0x8ab4f8), &session.marks, &session.cuts);
    if (session.selected) |picked| if (picked.find(core)) |element| try outlines.appendMark(gpa, core, element, .rgb(0xf7cf6a), &session.marks, &session.cuts);
}

/// Draws `window`, the inspected window's scene, with `draw(renderer,
/// window)`, with what the session lays over it for that one draw: the
/// outlines and the marks of the hovered and the selected element. The
/// frame of an inspected window and the redraw of a frame that its renderer
/// drew on a stand-in both draw through it, so that whatever the one lays
/// over the scene the other lays too. A context and a function of it, as
/// `std.sort.insertion` takes them, with the function's type left open,
/// since each renderer's draw fails in its own ways.
pub fn drawOver(session: *Session, window: *scene.Scene, renderer: anytype, comptime draw: anytype) !void {
    try session.push(window);
    defer session.pop(window);
    return draw(renderer, window);
}

/// Lays what the session draws over `window`, the inspected window's
/// scene, for one draw: the marks, a run of them for each clip that cuts
/// them, each run with a placement of its own. `pop` takes them off.
pub fn push(session: *Session, window: *scene.Scene) Allocator.Error!void {
    const gpa = session.gpa;
    const cuts = session.cuts.items;
    try window.segments.ensureUnusedCapacity(gpa, 1);
    try window.placements.ensureUnusedCapacity(gpa, cuts.len);
    try window.items.ensureUnusedCapacity(gpa, cuts.len);
    session.bases = .{ .segments = window.segments.items.len, .placements = window.placements.items.len, .items = window.items.items.len };
    if (session.is_damaged) window.damageAll();
    if (session.marks.items.len == 0) return;

    const at: u32 = @intCast(window.segments.items.len);
    window.segments.appendAssumeCapacity(.{
        .generation = session.stampOf(at),
        .records = session.marks,
        .bounds = .{ .w = window.viewport.w, .h = window.viewport.h },
    });
    var first: u32 = 0;
    for (cuts) |cut| {
        window.items.appendAssumeCapacity(.{ .segment = at, .first = first, .len = cut.end - first, .placement = @intCast(window.placements.items.len) });
        window.placements.appendAssumeCapacity(.{ .clip = cut.clip });
        first = cut.end;
    }
}

/// Takes off what `push` laid over `window`, once its renderer has drawn.
pub fn pop(session: *Session, window: *scene.Scene) void {
    const bases = session.bases;
    window.segments.shrinkRetainingCapacity(bases.segments);
    window.placements.shrinkRetainingCapacity(bases.placements);
    window.items.shrinkRetainingCapacity(bases.items);
}

/// The generation for the session's segment pushed at index `at`: the same
/// as last time when its index and its marks are, and a stamp the renderer
/// has never seen otherwise.
fn stampOf(session: *Session, at: u32) u32 {
    const pushed = &session.pushed;
    if (pushed.index == at and pushed.source == session.marks_generation and pushed.stamp != 0) return pushed.stamp;
    session.stamp = if (session.stamp == std.math.maxInt(u32)) first_stamp else session.stamp + 1;
    pushed.* = .{ .index = at, .source = session.marks_generation, .stamp = session.stamp };
    return session.stamp;
}

const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");
const geometry = @import("../geometry.zig");

/// Under a header, a list 100 high that scrolls ten rows 30 high, each of
/// a color of its own, the fifth a view of its own whose box is its row.
const Scrolled = struct {
    pub const Props = struct {};

    pub fn render(_: *Scrolled, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 } }));
        const list = ui.open(.{ .id = .named("list"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 }, .scroll = .vertical });
        defer ui.close(list);
        for (0..10) |i| {
            if (i == 4) {
                _ = ui.mount(Row, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 } });
                continue;
            }
            ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = colorOf(i) }));
        }
    }

    fn colorOf(i: usize) geometry.Color {
        return .rgb(0x100000 * @as(u24, @intCast(i + 1)) + 0x40);
    }
};

const Row = struct {
    pub const Props = struct {};

    pub fn render(_: *Row, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = Scrolled.colorOf(4) }));
    }
};

/// A renderer's draw that keeps each record it was handed, as it shows,
/// and whether the session laid it over the scene.
const Kept = struct {
    records: std.ArrayList(Placed) = .empty,

    const Placed = struct {
        record: scene.Record,
        clip: geometry.Rect,
        is_laid_over: bool,
    };

    fn deinit(kept: *Kept) void {
        kept.records.deinit(testing.allocator);
    }

    fn draw(kept: *Kept, drawn: *const scene.Scene) Allocator.Error!void {
        for (drawn.items.items) |item| {
            const segment = &drawn.segments.items[item.segment];
            const placement = drawn.placements.items[item.placement];
            for (segment.records.items[item.first..][0..item.len]) |each| {
                var moved = each;
                moved.rect.x += placement.offset.x;
                moved.rect.y += placement.offset.y;
                try kept.records.append(testing.allocator, .{ .record = moved, .clip = placement.clip, .is_laid_over = segment.generation >= first_stamp });
            }
        }
    }

    /// What shows of the record drawn at `rect`, laid over by the session
    /// or not, with a background of `color` when one is given, or null
    /// when nothing of one shows or there is none.
    fn shown(kept: *const Kept, rect: geometry.Rect, is_laid_over: bool, color: ?geometry.Color) ?geometry.Rect {
        for (kept.records.items) |placed| {
            if (placed.is_laid_over != is_laid_over or !std.meta.eql(placed.record.rect, rect)) continue;
            if (color) |wanted| if (!std.meta.eql(placed.record.color, wanted)) continue;
            const seen = scene.intersect(placed.record.rect, placed.clip);
            return if (seen.w > 0 and seen.h > 0) seen else null;
        }
        return null;
    }
};

test "an outline is cut by the scroll containers around its element, as the element is" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Scrolled, .{}, .{});
    const session: *Session = try .create(testing.allocator, testing.io, &driver.window.core, .{ .is_outlined = true });
    defer session.destroy();
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 45 });
    try testing.expectEqual(45, (try driver.scrollOffset(.{ .id = .named("list") })).y);
    try driver.window.frameInspected(session);

    var kept: Kept = .{};
    defer kept.deinit();
    const core = &driver.window.core;
    try session.drawOver(&core.scene, &kept, Kept.draw);
    const list = try driver.find(.{ .id = .named("list") });
    var cut_rows: u32 = 0;
    for (0..10) |i| {
        const row = (try driver.find(.{ .id = .index(i) })).rect;
        const own = kept.shown(row, false, Scrolled.colorOf(i));
        try testing.expectEqual(own, kept.shown(row, true, null));
        const outline = own orelse continue;
        if (outline.h < row.h) cut_rows += 1;
        try testing.expect(outline.y >= list.rect.y and outline.y + outline.h <= list.rect.y + list.rect.h);
    }
    // The second row shows its lower half at the list's top edge, and the
    // fifth its upper half at the bottom one.
    try testing.expectEqual(2, cut_rows);
}
