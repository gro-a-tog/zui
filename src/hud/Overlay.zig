//! The frame overlay of one window: a panel over its top right corner that
//! shows what the window's last frames cost. Each frame it shows the time
//! of every stage, the GPU's time, the bodies the frame ran, the elements
//! it laid out, the allocations it made, and the time from an input to the
//! frame that answered it reaching the screen.
//!
//! The panel is zui: a view of a window core of its own, which shares the
//! window's text system and so its glyph atlas. Once the window's frame is
//! composed, the panel's core runs its body, lays it out and paints it,
//! and the overlay copies the panel's records into a segment of the
//! window's scene that it keeps, with the draw items after the window's.
//! So the stages it shows leave out its own work, and the window's views
//! run no body for it.
//!
//! The allocations it counts are those through the window core's
//! allocator, which the overlay wraps in a `std.testing.FailingAllocator`
//! that never fails, as the test of a warm frame wraps it
//! (`src/Window.zig`). The panel allocates through the allocator under it,
//! and so stays out of the count, and its lists keep their capacity, so a
//! steady frame allocates nothing.
//!
//! An overlay lives from the first time it is shown until its window goes,
//! since the window's views may hold the wrapped allocator. Hidden, it
//! still measures and draws nothing.

const Overlay = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const Core = @import("../Window.zig");
const Panel = @import("panel.zig").Panel;
const Stages = @import("Stages.zig");

/// The allocator the window was made with, which `counter` wraps and the
/// panel allocates from.
gpa: Allocator,
counter: std.testing.FailingAllocator,
/// The window core of the panel.
panel: Core,
stages: Stages,
/// The last frames measured, the oldest overwritten first.
frames: [history]Frame = @splat(.{}),
/// How many frames were measured. The last is at `(count - 1) % history`.
count: u64 = 0,
is_shown: bool = false,
/// Whether the panel changed since it was last composed: it was shown or
/// hidden, or a frame it shows learned its latency. The window then draws
/// a frame for the panel alone, which lays out and paints none of its own.
is_dirty: bool = false,
/// The segment of the window's scene that holds the panel's records.
segment: u32,
/// Where the panel stood in the window at the last compose, in logical
/// pixels, or empty when it was not composed.
rect: geometry.Rect = .{},
/// Allocations the window had made when the frame under way began.
allocations_before: usize = 0,
/// When the first input since the last frame drawn came, if one came.
input_at: ?Io.Timestamp = null,
/// The frame drawn for an input, until the platform says that it reached
/// the screen.
awaiting: ?Awaiting = null,

/// How many frames the panel keeps and graphs.
pub const history = 48;

/// How far the panel stands from the window's top and right edges, in
/// logical pixels.
pub const margin = 8;

/// What one frame cost, as the panel shows it.
pub const Frame = struct {
    /// The nanoseconds of each stage, as `Stages` marks them.
    stages: std.EnumArray(Stages.Stage, u32) = .initFill(0),
    /// The nanoseconds the GPU took over the frame, from its first command
    /// to its last, or null until the renderer says, or when it cannot.
    gpu_ns: ?u32 = null,
    /// Views whose body ran to render.
    bodies: u32 = 0,
    /// Bodies the event passes since the frame before ran.
    event_bodies: u32 = 0,
    /// Elements that layout placed.
    laid_out: u32 = 0,
    /// Allocations through the window's allocator during the frame.
    allocations: u32 = 0,
    /// The nanoseconds from the first input since the frame before to this
    /// frame reaching the screen, as the platform reports it, or null for a
    /// frame that answered no input or whose presentation was not reported.
    latency_ns: ?u32 = null,

    /// The nanoseconds of every stage and the GPU's together.
    pub fn total(frame: Frame) u64 {
        var sum: u64 = frame.gpu_ns orelse 0;
        for (frame.stages.values) |ns| sum += ns;
        return sum;
    }
};

const Awaiting = struct {
    input_at: Io.Timestamp,
    /// When the renderer was done with the frame, before which no report
    /// of a presentation can be of it.
    drawn_at: Io.Timestamp,
    /// Its number, as `count` counted it.
    frame: u64,
};

/// Makes an overlay for `core`, hidden until `setShown` shows it. From now
/// on `core` allocates through the overlay's counter, and its scene keeps
/// one more segment, for the panel.
pub fn create(core: *Core) Allocator.Error!*Overlay {
    const gpa = core.gpa;
    const overlay = try gpa.create(Overlay);
    errdefer gpa.destroy(overlay);
    const main = &core.scene;
    try main.segments.ensureUnusedCapacity(gpa, 1);
    try main.drawn.ensureUnusedCapacity(gpa, 1);
    overlay.* = .{
        .gpa = gpa,
        .counter = .init(gpa, .{}),
        .panel = undefined,
        .stages = .{ .io = core.io },
        .segment = @intCast(main.segments.items.len),
    };
    overlay.panel = Core.init(gpa, core.io, Panel, .{ .overlay = overlay }, .{ .size = Panel.size, .scale = main.scale }) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        // Only a sheet fails to parse, and the panel takes none.
        else => unreachable,
    };
    // A view that `reserveView` adds later takes the segment after this.
    main.segments.appendAssumeCapacity(.{});
    if (main.drawn.items.len + 1 == main.segments.items.len) main.drawn.appendAssumeCapacity(.{});
    core.gpa = overlay.counter.allocator();
    return overlay;
}

/// Frees the overlay. Call it once its window's core is gone, since that
/// core allocated through the overlay's counter until its end.
pub fn destroy(overlay: *Overlay) void {
    overlay.panel.deinit();
    overlay.gpa.destroy(overlay);
}

/// The frame measured last, or null before the first.
pub fn last(overlay: *const Overlay) ?*const Frame {
    if (overlay.count == 0) return null;
    return &overlay.frames[@intCast((overlay.count - 1) % history)];
}

/// Starts to measure a frame. `gpu_ns` is what the renderer says the GPU
/// took over the frame before, which it knows only now.
pub fn begin(overlay: *Overlay, gpu_ns: ?u64) void {
    if (overlay.count != 0) {
        const before = &overlay.frames[@intCast((overlay.count - 1) % history)];
        if (gpu_ns) |ns| before.gpu_ns = std.math.lossyCast(u32, ns);
    }
    overlay.allocations_before = overlay.counter.allocations;
    overlay.stages.begin();
}

/// Ends the measure of a frame that `core` drew, whose stages
/// `Window.updateMarked` marked, and keeps it.
pub fn measure(overlay: *Overlay, core: *const Core) void {
    var frame: Frame = .{
        .bodies = core.stats.views_rendered,
        .event_bodies = core.stats.event_views,
        .laid_out = core.stats.elements_laid_out,
        .allocations = std.math.lossyCast(u32, overlay.counter.allocations - overlay.allocations_before),
    };
    for (&frame.stages.values, overlay.stages.ns.values) |*kept, ns| kept.* = std.math.lossyCast(u32, ns);
    overlay.frames[@intCast(overlay.count % history)] = frame;
    overlay.count += 1;
}

/// Says that the renderer is done with the frame measured last, at `now`.
/// The frame answers the first input since the frame before, if one came.
pub fn noteDrawn(overlay: *Overlay, now: Io.Timestamp) void {
    const input_at = overlay.input_at orelse return;
    overlay.input_at = null;
    overlay.awaiting = .{ .input_at = input_at, .drawn_at = now, .frame = overlay.count - 1 };
}

/// Says that an input came at `now`. Only the first since the last frame
/// drawn counts, since the next frame answers them all.
pub fn noteInput(overlay: *Overlay, now: Io.Timestamp) void {
    if (overlay.input_at == null) overlay.input_at = now;
}

/// Says that a frame reached the screen, as `presented` reports it. The
/// first report after the frame that answered an input was drawn is that
/// frame's, since a report of an earlier frame cannot come later than the
/// renderer finished the next.
pub fn notePresented(overlay: *Overlay, presented: input.Presented) void {
    const awaiting = overlay.awaiting orelse return;
    const at = presented.at orelse return;
    if (at.nanoseconds < awaiting.drawn_at.nanoseconds) return;
    overlay.awaiting = null;
    // The frame has scrolled out of the history.
    if (overlay.count - awaiting.frame > history) return;
    const frame = &overlay.frames[@intCast(awaiting.frame % history)];
    frame.latency_ns = std.math.lossyCast(u32, awaiting.input_at.durationTo(at).nanoseconds);
    overlay.is_dirty = true;
}

/// Whether `event` is one a person makes, whose answer the overlay times.
pub fn isInput(event: input.Event) bool {
    return switch (event) {
        .pointer_move, .pointer_button, .pointer_leave, .scroll, .scroll_from, .key, .modifiers, .text, .commit, .preedit, .paste, .drag_over, .drag_leave, .drop => true,
        // A change of layout is the platform's report, as the focus is, and
        // it comes also when the window takes the keyboard.
        .resize, .focus, .frame_ready, .close_requested, .state, .displays, .presented, .keyboard_layout => false,
    };
}

/// Shows or hides the panel. The window draws the change at its next frame,
/// which runs no body and lays out none of the window's views. A frame that
/// shows it composes the window's scene again, so that the panel opens on a
/// frame it measured, one that ran nothing of the app's.
pub fn setShown(overlay: *Overlay, core: *Core, is_shown: bool) void {
    if (overlay.is_shown == is_shown) return;
    overlay.is_shown = is_shown;
    if (core.scene.has_damage and overlay.rect.w != 0) core.scene.damageRect(overlay.rect);
    overlay.is_dirty = true;
    if (is_shown) core.is_stale = true;
}

/// Puts the panel over the window's scene, after what `core` composed:
/// runs the panel's body with the frames measured so far, lays it out and
/// paints it with `system`, the window's text system, and draws its
/// records last. A frame that composed nothing new still holds the draw
/// items this put there before, and this takes them out first.
pub fn compose(overlay: *Overlay, core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    const gpa = overlay.gpa;
    const main = &core.scene;
    dropDrawn(overlay, main);
    overlay.is_dirty = false;
    if (!overlay.is_shown) {
        overlay.rect = .{};
        return;
    }
    const panel = &overlay.panel;
    panel.setViewport(Panel.size, main.scale);
    panel.invalidate(Core.root);
    const generation = system.atlas.generation;
    _ = try panel.update(system);
    // The panel's glyphs started the atlas over: the window's own glyph
    // records point at texels that are gone until its next paint.
    if (system.atlas.generation != generation) core.is_stale = true;
    try moveUploads(gpa, &panel.scene, main);

    const from = &panel.scene.segments.items[panel.views.items(.segment)[Core.root]];
    const to = &main.segments.items[overlay.segment];
    to.records.clearRetainingCapacity();
    try to.records.appendSlice(gpa, from.records.items);
    to.bounds = from.bounds;
    to.generation +%= 1;

    const origin: geometry.Point = .{ .x = @max(main.viewport.w - Panel.size.w - margin, 0), .y = margin };
    const whole: geometry.Rect = .{ .w = main.viewport.w, .h = main.viewport.h };
    const rect: geometry.Rect = .{ .x = origin.x, .y = origin.y, .w = Panel.size.w, .h = Panel.size.h };
    const root_segment = panel.views.items(.segment)[Core.root];
    try main.placements.ensureUnusedCapacity(gpa, panel.scene.items.items.len);
    try main.items.ensureUnusedCapacity(gpa, panel.scene.items.items.len);
    for (panel.scene.items.items) |item| {
        // The panel mounts no view, so its root's segment is all it draws.
        if (item.segment != root_segment) continue;
        const placement = panel.scene.placements.items[item.placement];
        main.placements.appendAssumeCapacity(.{
            .offset = .{ .x = origin.x + placement.offset.x, .y = origin.y + placement.offset.y },
            .clip = intersect(whole, .{ .x = origin.x + placement.clip.x, .y = origin.y + placement.clip.y, .w = placement.clip.w, .h = placement.clip.h }),
            .opacity = placement.opacity,
        });
        main.items.appendAssumeCapacity(.{ .segment = overlay.segment, .first = item.first, .len = item.len, .placement = @intCast(main.placements.items.len - 1) });
    }
    if (main.has_damage) {
        main.damageRect(overlay.rect);
        main.damageRect(rect);
    }
    overlay.rect = rect;
}

/// Takes out of the window's draw list the items and placements that the
/// last `compose` put after the window's, which a frame that composed
/// nothing new still holds. `scene.compose` puts none for the overlay's
/// segment, which no view holds.
fn dropDrawn(overlay: *const Overlay, main: *scene.Scene) void {
    while (main.items.items.len != 0) {
        const item = main.items.items[main.items.items.len - 1];
        if (item.segment != overlay.segment) return;
        main.items.items.len -= 1;
        main.placements.items.len = item.placement;
    }
}

/// Moves the texels the panel's paint added to the atlas into the window's
/// scene, which the renderer reads them from.
fn moveUploads(gpa: Allocator, from: *scene.Scene, to: *scene.Scene) Allocator.Error!void {
    if (from.uploads.items.len == 0) return;
    const start: u32 = @intCast(to.upload_bytes.items.len);
    try to.upload_bytes.appendSlice(gpa, from.upload_bytes.items);
    try to.uploads.ensureUnusedCapacity(gpa, from.uploads.items.len);
    for (from.uploads.items) |upload| {
        var moved = upload;
        moved.start += start;
        to.uploads.appendAssumeCapacity(moved);
    }
    from.uploads.clearRetainingCapacity();
    from.upload_bytes.clearRetainingCapacity();
}

fn intersect(a: geometry.Rect, b: geometry.Rect) geometry.Rect {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(@min(a.x + a.w, b.x + b.w) - x, 0), .h = @max(@min(a.y + a.h, b.y + b.h) - y, 0) };
}

/// What the GPU took over the last frame `renderer` drew, for a renderer
/// that says, as the Vulkan one says with `gpuNanoseconds`, or one that
/// holds such a renderer in a field `vulkan`, as the native one does once
/// the GPU has taken over. Null otherwise.
pub fn gpuNanosecondsOf(renderer: anytype) ?u64 {
    const Renderer = @TypeOf(renderer.*);
    if (comptime std.meta.hasFn(Renderer, "gpuNanoseconds")) return renderer.gpuNanoseconds() catch null;
    if (comptime @hasField(Renderer, "vulkan")) {
        if (renderer.vulkan) |*inner| return gpuNanosecondsOf(inner);
    }
    return null;
}

const testing = std.testing;

test "a frame that answered an input takes its latency from the first presentation after it was drawn" {
    var overlay: Overlay = .{ .gpa = testing.allocator, .counter = .init(testing.allocator, .{}), .panel = undefined, .stages = .{ .io = testing.io }, .segment = 0 };
    overlay.noteInput(.{ .nanoseconds = 1_000 });
    // A second input before the frame keeps the first one's time.
    overlay.noteInput(.{ .nanoseconds = 5_000 });
    overlay.begin(null);
    overlay.measure(&emptyCore());
    overlay.noteDrawn(.{ .nanoseconds = 20_000 });
    // The presentation of a frame drawn before it.
    overlay.notePresented(.{ .at = .{ .nanoseconds = 15_000 } });
    try testing.expectEqual(null, overlay.last().?.latency_ns);
    overlay.notePresented(.{ .at = null });
    try testing.expectEqual(null, overlay.last().?.latency_ns);
    overlay.notePresented(.{ .at = .{ .nanoseconds = 31_000 } });
    try testing.expectEqual(30_000, overlay.last().?.latency_ns);
    // Later presentations answer no input.
    overlay.notePresented(.{ .at = .{ .nanoseconds = 47_000 } });
    try testing.expectEqual(30_000, overlay.last().?.latency_ns);

    // A frame with no input before it waits for none.
    overlay.begin(12_345);
    overlay.measure(&emptyCore());
    overlay.noteDrawn(.{ .nanoseconds = 60_000 });
    overlay.notePresented(.{ .at = .{ .nanoseconds = 70_000 } });
    try testing.expectEqual(null, overlay.last().?.latency_ns);
    // The GPU's time of a frame comes with the frame after it.
    try testing.expectEqual(12_345, overlay.frames[0].gpu_ns);
}

fn emptyCore() Core {
    var core: Core = undefined;
    core.stats = .{ .views_rendered = 2, .elements_laid_out = 9 };
    return core;
}

test "the input the overlay times is what a person does" {
    try testing.expect(isInput(.{ .pointer_move = .{} }));
    try testing.expect(isInput(.{ .key = .{ .keystroke = .{ .key = .enter }, .pressed = true, .repeat = false } }));
    try testing.expect(!isInput(.frame_ready));
    try testing.expect(!isInput(.{ .presented = .{ .at = null } }));
}
