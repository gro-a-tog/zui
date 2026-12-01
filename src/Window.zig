//! Everything zui keeps for one window that does not depend on a backend:
//! the mounted views, the marks that say which of them have work to do, and
//! the scene. `Window(Backend)` adds a renderer and draws a frame.
//!
//! A frame has four stages, and each does work only for the views that
//! changed. Render runs the bodies of the marked views, from the root down.
//! Layout lays out the tapes that were rebuilt, and a view its parent gives
//! a new size. Paint writes the segment of every view that was laid out.
//! Compose says where each segment goes.
//!
//! The rows of `views` follow `nodes` in std/zig/Ast.zig, a
//! `MultiArrayList` that everything else names by index. A view that is
//! destroyed leaves its row on a free list, and the row keeps its tape and
//! its lists for the next view that takes it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Io = std.Io;
const accessibility = @import("accessibility.zig");
const animation = @import("animation.zig");
const backend = @import("backend.zig");
const cascade = @import("css/cascade.zig");
const geometry = @import("geometry.zig");
const image = @import("image.zig");
const inherit = @import("inherit.zig");
const input = @import("input.zig");
const layout = @import("layout.zig");
const Layer = @import("overlay/Layer.zig");
const Pointer = @import("Pointer.zig");
const Scene = @import("scene.zig").Scene;
const paintSegment = @import("scene.zig").paint;
const moveClip = @import("scene.zig").moveClip;
const moveScenePlane = @import("scene.zig").movePlane;
const shownRecord = @import("scene.zig").shownRecord;
const composeScene = @import("scene.zig").compose;
const event_pass = @import("event_pass.zig");
const Delivery = event_pass.Delivery;
const field = @import("field.zig");
const focus = @import("focus.zig");
const Tape = @import("Tape.zig");
const text = @import("text.zig");
const text_element = @import("text/element.zig");
const TextInput = @import("TextInput.zig");
const timer = @import("timer.zig");
const Ui = @import("Ui.zig");
const view = @import("view.zig");
const Mat4 = @import("space.zig").Mat4;
const Self = @This();
const Rows = std.MultiArrayList(view.Record);

gpa: Allocator,
io: Io,
views: Rows = .empty,
/// Rows whose view was destroyed. It always has room for every row, so that
/// destroying a view cannot fail.
free_views: std.ArrayList(u32) = .empty,
by_key: std.AutoHashMapUnmanaged(Tape.Key, u32) = .empty,
/// Keys removed from `by_key` since it was last rehashed. Each leaves a
/// tombstone that later lookups probe past, as `rehash` in
/// std/hash_map.zig says of a map with repeated inserts and removals, which
/// is what a virtual list that keeps scrolling makes of it.
removed_keys: u32 = 0,
scene: Scene = .empty,
/// The open elements of the views whose bodies are running, outermost first.
open: std.ArrayList(Ui.Open) = .empty,
/// The open elements of those that declared what their descendants
/// inherit, outermost first, each with the group it hands down. An element
/// of `open` hands down the group of the last of these at or below it.
scopes: std.ArrayList(Ui.Scope) = .empty,
/// Every group of inherited values the window met, and the memo that finds
/// the group an element hands down.
groups: inherit.Groups = .empty,
/// By view, as an index into `views`: what its slot hands it.
handed: std.ArrayList(inherit.Handed) = .empty,
/// The views to restyle with no body, and the room to do it in.
restyles: inherit.Restyles = .{},
/// The views laid out since the last paint, which is the views to paint.
repaint: std.ArrayList(u32) = .empty,
/// The views whose bodies are running to render, outermost first.
rendering: std.ArrayList(Rendered) = .empty,
/// The views whose bodies ran to render since `render` began, each after
/// every view under it. `reserveView` gives both lists room for every
/// row, this one for each pass of `render`, so that the start and the end
/// of a body cannot fail.
rendered: std.ArrayList(Rendered) = .empty,
/// Runs the body of the root view, whose type only `init` could name.
renderRootFn: *const fn (header: *align(view.max_align) view.Header, ui: *Ui) Allocator.Error!void,
/// The scene is behind the views even where no view is marked: a frame
/// failed after its marks were cleared.
is_stale: bool = false,
/// How many frames had work to do. A text marks its line as used once in a
/// frame, and this tells one frame from the next.
frame: u32 = 0,
/// The generation of the glyph atlas that the scene's glyph records point
/// into. When the atlas has another, it started over, and every segment
/// that holds glyphs is painted again.
atlas_generation: u32 = 0,
/// What the last `update` did.
stats: FrameStats = .{},
/// Where the pointer is and which elements it is on.
pointer: Pointer = .empty,
/// What events did since the last `update`, which the next one reports.
pending: FrameStats = .{},
/// What the event pass under way brings to the bodies it runs. Null
/// outside an event pass.
delivery: ?Delivery = null,
/// The tapes that bodies declare into during an event pass, one for each
/// view on the path, outermost first. They keep their memory between
/// passes.
scratch: std.ArrayList(Tape) = .empty,
/// The element that has the keyboard's focus.
focused: ?Pointer.Ref = null,
/// The anchored elements that draw above every view.
overlays: Layer = .empty,
/// The bindings that key presses go through.
keymap: []const input.Binding,
/// Whether the last event was a key press that a binding took. A platform
/// reports the text a press types right after the press, and that text has
/// done its work when the press triggered an action, so it reaches no
/// element.
key_took_action: bool = false,
/// The key contexts on the way out from the focused element, kept for
/// their memory.
contexts: std.ArrayList(Tape.Id) = .empty,
/// Where a worker posts the wake that `Ui.invalidator` hands it.
wake: ?*input.Wake,
/// What zui keeps for each text field, by its element's key.
text_fields: field.Store = .empty,
/// The timers the views declared.
timers: timer.Queue = .empty,
/// The window's clock, as whoever drives the window last set it. Its
/// natural alignment of 16 would raise the window's, and an app finds its
/// window from the field of the wake queue, which has less.
now: Io.Timestamp align(8) = .zero,
/// The timer whose event pass is under way.
firing: ?timer.Fired = null,
/// The clipboard both ways, and what an input method composes.
text_input: TextInput = .empty,
/// Whether a tool that reads the window, such as a screen reader, listens,
/// as the window's accessibility provider last said. While it does not, the
/// window does no accessibility work: `Ui.describe` returns at once.
is_accessible: bool = false,
/// What the window keeps to tell that tool what changed.
accessible: accessibility.Recorder = .empty,
/// The elements that could show a look at the last `update`.
lit: Lit = .{},
/// The sheet read at run time that styles the window, and what the cascade
/// keeps for it, or null for none.
styles: ?*cascade.Styles = null,

/// The root view is always row 0.
pub const root = 0;

/// The key of the root view, which no slot mounts.
pub const root_key: Tape.Key = @fromBackingInt(1);

/// What one frame did.
pub const FrameStats = struct {
    /// Views whose body ran.
    views_rendered: u32 = 0,
    /// Tapes laid out. A view that is measured and then given another size
    /// counts twice.
    layouts: u32 = 0,
    /// Segments painted.
    segments_painted: u32 = 0,
    /// Segments placed, which is what composing cost.
    placements: u32 = 0,
    /// How many times a look rewrote a record, in this frame and in the
    /// events before it.
    records_patched: u32 = 0,
    /// Event passes run since the frame before.
    event_passes: u32 = 0,
    /// Bodies those passes ran.
    event_views: u32 = 0,
};

pub const Options = struct {
    /// The window's title, which a tool that reads the window, such as a
    /// screen reader, reads as the name of its node. The window keeps a copy.
    title: []const u8 = "",
    /// The window's size in logical pixels.
    size: geometry.Size = .{ .w = 800, .h = 600 },
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// What the window shows where nothing is drawn.
    background: geometry.Color = .transparent,
    /// What a renderer draws on. The core itself draws nothing.
    surface: backend.Surface = .headless,
    /// The bindings that key presses go through. The window keeps the
    /// slice, so it lives as long as the window.
    keymap: []const input.Binding = &input.default_keymap,
    /// The queue that the owner of the window drains and hands to `wake`.
    /// A body asks for an `Invalidator` only when the window has one.
    wake: ?*input.Wake = null,
    /// Whether each frame works out its damage, the device pixels that
    /// changed. A window whose renderer draws only the damage always does,
    /// and one whose renderer draws all of every frame need not.
    has_damage: bool = false,
    /// A sheet in CSS that styles the window's elements at run time, over
    /// what each declares, as `setSheet` sets one. The window keeps a copy.
    sheet: ?[]const u8 = null,
};

/// Creates a window whose root view is a `Root`. The first frame runs its
/// body. The app keeps whatever `props` points at alive until `deinit`.
pub fn init(gpa: Allocator, io: Io, comptime Root: type, props: Root.Props, options: Options) cascade.Styles.Error!Self {
    var core: Self = .{ .gpa = gpa, .io = io, .renderRootFn = view.Root(Root).render, .keymap = options.keymap, .wake = options.wake };
    errdefer core.deinit();
    try accessibility.setWindowName(&core, options.title);
    core.scene.viewport = options.size;
    core.scene.scale = options.scale;
    core.scene.background = options.background;
    core.scene.has_damage = options.has_damage;
    // A new window shows nothing yet.
    if (options.has_damage) core.scene.damageAll();

    const index = try core.reserveView();
    assert(index == root);
    const header = view.Root(Root).create(gpa, props) catch |err| {
        core.free_views.appendAssumeCapacity(index);
        return err;
    };
    core.commitView(index, header, root_key, root, 0);
    if (options.sheet) |source| try core.setSheet(source, null);
    return core;
}

/// Destroys every view, leaves first, and frees everything the window keeps.
pub fn deinit(core: *Self) void {
    const gpa = core.gpa;
    if (core.by_key.count() != 0) core.destroyView(root);
    for (core.views.items(.tape), core.views.items(.children), core.views.items(.retired)) |*tape, *children, retired| {
        tape.deinit(gpa);
        children.deinit(gpa);
        if (retired) |header| header.free(gpa);
    }
    if (core.styles) |styles| styles.destroy(gpa);
    core.views.deinit(gpa);
    core.free_views.deinit(gpa);
    core.by_key.deinit(gpa);
    core.scene.images.deinit(gpa, core.io);
    core.scene.deinit(gpa);
    core.open.deinit(gpa);
    core.scopes.deinit(gpa);
    core.groups.deinit(gpa);
    core.handed.deinit(gpa);
    core.restyles.deinit(gpa);
    core.repaint.deinit(gpa);
    core.rendering.deinit(gpa);
    core.rendered.deinit(gpa);
    core.pointer.deinit(gpa);
    for (core.scratch.items) |*tape| tape.deinit(gpa);
    core.scratch.deinit(gpa);
    core.contexts.deinit(gpa);
    core.overlays.deinit(gpa);
    core.text_fields.deinit(gpa);
    core.timers.deinit(gpa);
    core.text_input.deinit(gpa);
    core.accessible.deinit(gpa);
    core.* = undefined;
}

/// Marks view `index` to run in the next frame. A run starts at the root and
/// reaches a view through the bodies that mount it, so every view above it
/// is marked as well.
pub fn invalidate(core: *Self, index: u32) void {
    const views = core.views.slice();
    const dirty = views.items(.dirty);
    const parents = views.items(.parent);
    var at = index;
    // A marked view has every view above it marked already.
    while (!dirty[at].render) {
        dirty[at].render = true;
        at = parents[at];
    }
}

/// Marks the view whose key is `key` to run if its body asked about a state
/// of `what` the last time it rendered. A view that is gone is left alone.
pub fn wakeWatching(core: *Self, key: Tape.Key, what: view.Watches) void {
    const index = core.by_key.get(key) orelse return;
    if (core.views.items(.watches)[index].hasAny(what)) core.invalidate(index);
}

/// Moves the children of clip `clip` of view `index` so that the point
/// `offset` of their content shows at the clip's corner, as far as the
/// content reaches, and returns whether the offset changed. The next frame
/// composes again, and runs no body and lays out nothing, except for a view
/// whose body asked `Ui.scrollOffset`, which renders.
pub fn scrollTo(core: *Self, index: u32, clip: u32, offset: geometry.Point) bool {
    const views = core.views.slice();
    const entry = &views.items(.tape)[index].clips.items[clip];
    const next = entry.clamp(offset);
    if (std.meta.eql(next, entry.offset)) return false;
    const before = entry.placed(core.scene.scale);
    entry.offset = next;
    const placed = entry.placed(core.scene.scale);
    if (!std.meta.eql(placed, before)) {
        moveClip(&core.scene.segments.items[views.items(.segment)[index]], clip, placed);
        core.is_stale = true;
    }
    core.wakeWatching(views.items(.key)[index], .{ .scroll = true });
    if (entry.list) |list| {
        if (!list.covers(next.y, entry.rect.h)) core.invalidate(index);
    }
    return true;
}

/// Gives plane `plane` of view `index` the transform `transform`, about the
/// origin its element declared, and marks the scene to compose again, as a
/// transition of `transform` does each frame. No body runs, nothing is laid
/// out or painted, and no record changes, so a renderer uploads nothing. A
/// plane is named as its element's `Tape.Transform.plane` names it after a
/// paint. A paint of the view puts back the transform its body declared.
pub fn movePlane(core: *Self, index: u32, plane: u32, transform: Mat4) Allocator.Error!void {
    try moveScenePlane(&core.scene, core.views.items(.segment)[index], plane, transform);
    core.is_stale = true;
}

/// Gives the window a new size in logical pixels and a new scale. The next
/// `update` lays out again every view that takes its size from the window.
/// A new scale lays out every view, because rectangles snap to device
/// pixels and text is shaped at its size in device pixels.
pub fn setViewport(core: *Self, size: geometry.Size, scale: f32) void {
    const scene = &core.scene;
    if (scene.viewport.w == size.w and scene.viewport.h == size.h and scene.scale == scale) return;
    if (scene.scale != scale) {
        for (core.views.items(.dirty)) |*marks| {
            marks.layout = true;
            marks.has_content = false;
            marks.has_measured = false;
        }
        for (core.views.items(.tape)) |*tape| tape.forgetLines();
    }
    scene.viewport = size;
    scene.scale = scale;
    if (scene.has_damage) scene.damageAll();
    core.is_stale = true;
}

/// Brings the scene up to date with the views: runs the bodies of the
/// marked views, lays out and paints what changed, and composes. Returns
/// whether the scene changed, which is whether a renderer has anything new
/// to draw.
///
/// `system` is a pointer to the `text.System` that sizes and paints the
/// window's text. It is a parameter and not a field, because its type
/// depends on the backend and this struct does not.
pub fn update(core: *Self, system: anytype) @TypeOf(system.*).Error!bool {
    core.stats = .{};
    // The events since the last update may have rewritten records with
    // looks.
    const has_damage = core.scene.has_damage;
    const patched = if (has_damage) core.pending.records_patched else 0;
    if (has_damage) core.damageLooks(patched);
    if (!core.hasWork()) {
        // Looks alone changed some records. Every placement stands.
        core.takePending();
        return core.stats.records_patched != 0;
    }
    core.frame +%= 1;
    if (core.views.items(.dirty)[root].render) {
        // A body that fails leaves its view marked to run, so the scene is
        // marked stale only past the bodies.
        try core.render();
        // Every body that ran declared what it declared before, and nothing
        // else changed, so the scene stands as it was. Looks that rewrote
        // records of a window that works out its damage leave the damage
        // to compose.
        if (patched == 0 and !core.hasWork()) {
            core.takePending();
            return core.stats.records_patched != 0;
        }
    }
    core.is_stale = true;
    _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
    if (core.overlays.is_active) {
        @branchHint(.unlikely);
        try Layer.sync(core);
    }
    try core.paint(system);
    // A virtual list that paint found taller, or scrolled while it
    // rendered, declares the rows it shows now. Should it still lack rows,
    // the next frame tries again.
    if (core.views.items(.dirty)[root].render) {
        try core.render();
        _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
        if (core.overlays.is_active) try Layer.sync(core);
        try core.paint(system);
    }
    // An element may have moved out from under the pointer, and paint left
    // every element at rest.
    try Pointer.refresh(core);
    focus.afterPaint(core);
    // And so may the frame, which moved elements under the pointer.
    if (has_damage) {
        core.damageLooks(core.pending.records_patched - patched);
        try composeScene(&core.scene, core.gpa, core.views.items(.segment)[root], true);
    } else {
        try composeScene(&core.scene, core.gpa, core.views.items(.segment)[root], false);
    }
    if (core.overlays.open.items.len != 0) {
        @branchHint(.unlikely);
        try Layer.compose(core);
    }
    core.stats.placements = @intCast(core.scene.placements.items.len);
    core.takePending();
    core.is_stale = false;
    return true;
}

/// Whether a view has work to do or the scene is behind the views, which is
/// whether `update` has more to do than report what looks rewrote.
fn hasWork(core: *const Self) bool {
    const marks = core.views.items(.dirty)[root];
    return marks.render or marks.layout or core.repaint.items.len != 0 or core.is_stale;
}

/// Whether the next `update` may change the scene, which is whether the
/// window needs a frame. A view marked to run may declare what it declared
/// before, and then the frame changes nothing.
pub fn needsFrame(core: *const Self) bool {
    return core.hasWork() or core.pending.records_patched != 0;
}

/// Moves what events did since the last `update` into `stats`.
fn takePending(core: *Self) void {
    core.stats.records_patched = core.pending.records_patched;
    core.stats.event_passes = core.pending.event_passes;
    core.stats.event_views = core.pending.event_views;
    core.pending = .{};
}

/// The elements that can show a look: those the pointer is over, the one a
/// press landed on, and the one with the focus. A buffer and a length, as
/// `prefixes_buffer` in std/Build/Cache.zig, so that keeping it allocates
/// nothing.
const Lit = struct {
    refs_buffer: [capacity]Pointer.Ref = undefined,
    /// Null when there were more than `capacity`.
    refs_len: ?u8 = 0,

    const capacity = 16;

    fn of(core: *const Self) Lit {
        var lit: Lit = .{};
        for (core.pointer.hovered.items) |over| {
            if (over.flags.hasAny(.looks)) lit.add(over.ref);
        }
        if (core.pointer.held) |held| {
            if (held.over.flags.hasAny(.looks)) lit.add(held.over.ref);
        }
        if (core.focused) |ref| lit.add(ref);
        return lit;
    }

    fn add(lit: *Lit, ref: Pointer.Ref) void {
        const len = lit.refs_len orelse return;
        if (len == capacity) {
            lit.refs_len = null;
            return;
        }
        lit.refs_buffer[len] = ref;
        lit.refs_len = len + 1;
    }

    fn refs(lit: *const Lit) ?[]const Pointer.Ref {
        return lit.refs_buffer[0 .. lit.refs_len orelse return null];
    }
};

/// Adds to the damage the records that looks rewrote since the elements
/// that could show a look were last taken, which is `patched` rewrites, and
/// takes them again when there were any.
///
/// A look rewrites only the record of an element that shows one now or
/// showed one when they were last taken: any other element was at rest then
/// and is at rest now. Each rewrite moves one segment's generation on by
/// one, and so does each paint, which `Drawn.paints` counts. So when the
/// segments of those elements moved on `patched` times in all past their
/// paints, those records are all that looks changed, and the segments are
/// left as they were drawn but for them. A painted segment's records are
/// left to `compose`, which compares them all. Otherwise something else
/// rewrote records, and the segments keep their generation for `compose`
/// to damage whole. With no compose to come, this damages them whole
/// itself.
fn damageLooks(core: *Self, patched: u32) void {
    // With no rewrite since they were last taken, every record stands as it
    // was then, so the elements taken then still account for what changed.
    if (patched == 0) return;
    const now: Lit = .of(core);
    defer core.lit = now;
    const segments = core.scene.segments.items;
    const drawn = core.scene.drawn.items;
    const views = core.views.slice();
    const sets: [2]?[]const Pointer.Ref = .{ core.lit.refs(), now.refs() };
    var touched: [2 * Lit.capacity]u32 = undefined;
    var touched_len: usize = 0;
    var changes: u32 = 0;
    for (sets) |set| for (set orelse &.{}) |ref| {
        const at = Pointer.locate(core, ref) orelse continue;
        const index = views.items(.segment)[at.view];
        if (std.mem.findScalar(u32, touched[0..touched_len], index) != null) continue;
        touched[touched_len] = index;
        touched_len += 1;
        changes +%= segments[index].generation -% drawn[index].generation -% drawn[index].paints;
    };
    if (sets[0] == null or sets[1] == null or changes != patched) {
        if (core.hasWork()) return;
        for (segments, drawn) |segment, *was| {
            if (segment.generation == was.generation) continue;
            core.scene.damageRect(was.covered);
            was.generation = segment.generation;
        }
        return;
    }
    for (sets) |set| for (set.?) |ref| {
        const at = Pointer.locate(core, ref) orelse continue;
        const target = views.items(.tape)[at.view].targets.items[at.target];
        const index = views.items(.segment)[at.view];
        // `compose` compares a painted segment with what was drawn.
        if (drawn[index].is_painted or !target.flags.hasAny(.looks)) continue;
        // A look rewrites the element's record, and the shadow under it
        // when it has one, which comes first.
        const records = segments[index].records.items.len;
        for (target.record..@min(target.record + 2, records)) |record| {
            core.scene.damageRect(shownRecord(&core.scene, index, @intCast(record)));
        }
    };
    // A painted segment keeps a generation it has moved past, so that
    // `compose` still compares it.
    for (touched[0..touched_len]) |index| drawn[index].generation = segments[index].generation -% drawn[index].paints;
}

/// Sets aside the records and clips that segment `index` was drawn with,
/// before a paint writes new ones, for `compose` to compare them. A segment
/// painted again before a compose, or after a paint that failed, keeps what
/// it set aside the first time, which is what was drawn.
fn keepDrawn(core: *Self, index: u32) void {
    const segment = &core.scene.segments.items[index];
    const drawn = &core.scene.drawn.items[index];
    if (drawn.is_painted) return;
    std.mem.swap(@TypeOf(segment.records), &segment.records, &drawn.records);
    std.mem.swap(@TypeOf(segment.clips), &segment.clips, &drawn.clips);
    drawn.is_painted = true;
}

/// Counts a paint of segment `index` that ended. The lists that the next
/// paint swaps in get the capacity this one needed, so that a steady frame
/// allocates nothing.
fn notePainted(core: *Self, index: u32) Allocator.Error!void {
    const segment = &core.scene.segments.items[index];
    const drawn = &core.scene.drawn.items[index];
    drawn.paints += 1;
    try drawn.records.ensureTotalCapacityPrecise(core.gpa, segment.records.capacity);
    try drawn.clips.ensureTotalCapacityPrecise(core.gpa, segment.clips.capacity);
    try drawn.origins.ensureTotalCapacity(core.gpa, segment.clips.items.len);
}

/// Runs the bodies of the marked views, from the root down, and restyles
/// them from the window's sheet, if it has one, and the views whose slots
/// hand them another group with no body.
///
/// A restyle marks a view whose body read its group to run, when the group
/// changed in a view whose body did not run, and the bodies on the way to
/// it run once more, at most twice. A frame whose bodies keep changing
/// what such a view reads leaves the last marks for the next frame.
///
/// A window that met more groups than `Groups.limit` forgets them all as
/// the frame starts, and restyles every view after the first bodies, which
/// runs no body.
///
/// After the last pass, it takes in the transitions and animations that the
/// bodies and the sheet declared.
pub fn render(core: *Self) Allocator.Error!void {
    // A frame that failed may have left the entries of the bodies it ran.
    core.rendering.clearRetainingCapacity();
    core.rendered.clearRetainingCapacity();
    var is_forgetting = core.groups.count() > core.groups.limit;
    if (is_forgetting) inherit.forget(core);
    for (0..render_passes) |_| {
        // A `Ui` starts with no scope, whatever `scopes` still holds.
        core.open.clearRetainingCapacity();
        var ui: Ui = .{ .core = core, .current = root, .key = root_key, .tape = core.tapeOf(root), .base = 0 };
        try core.renderRootFn(core.views.items(.header)[root], &ui);
        if (core.styles) |styles| {
            try styles.restyle(core);
            if (is_forgetting) try styles.restyleAll(core);
        } else if (is_forgetting) {
            try inherit.restyleAll(core);
        } else if (core.restyles.queue.items.len != 0) {
            try inherit.restyleQueued(core);
        }
        is_forgetting = false;
        if (!core.views.items(.dirty)[root].render) break;
    }
    const animations = &core.scene.animations;
    if (animations.declared.items.len != 0 or animations.entries.count() != 0) try animation.takeDeclared(core, false);
    try core.keepUnchanged();
}

/// How many times `render` runs the bodies at most.
const render_passes = 3;

/// A view whose body ran to render, and what `keepUnchanged` needs to tell
/// afterwards whether it declared what it declared before.
const Rendered = struct {
    view: u32,
    /// The view's `renders` when its body ran. A view whose body ran again
    /// in the same frame has a later entry, and this one no longer counts.
    renders: u32,
    /// Where the entries of the views under it start in `rendered`.
    first: u32,
    /// Its marks before its body ran.
    marks: view.Dirty,
};

/// Notes that the body of view `index` starts to render into `tape`, and
/// readies the tape, keeping what it holds as the tape of the render
/// before.
fn noteRender(core: *Self, index: u32, tape: *Tape) void {
    const marks = core.views.items(.dirty)[index];
    core.rendering.appendAssumeCapacity(.{ .view = index, .renders = core.views.items(.renders)[index], .first = @intCast(core.rendered.items.len), .marks = marks });
    tape.turn(!marks.layout);
}

/// Notes that the body of view `index` ended, after the bodies of the views
/// it mounts.
fn noteRendered(core: *Self, index: u32) void {
    const entry = core.rendering.pop().?;
    assert(entry.view == index);
    core.rendered.appendAssumeCapacity(entry);
}

/// Gives each view whose body ran and declared what it declared before
/// the tape it had, with its layout and its records, so that the frame
/// lays out, paints and draws nothing for it. A view under which another
/// lays out again lays out again too, since its size may follow. Every
/// other view keeps what its body declared, marked for layout as `endRender`
/// left it, and its tape gets room for the next render. It runs after the
/// sheet and the transitions wrote into the tapes, and `rendered` lists a
/// view after every view under it, so each view knows by its turn whether
/// one under it lays out again.
fn keepUnchanged(core: *Self) Allocator.Error!void {
    defer core.rendered.clearRetainingCapacity();
    const dirty = core.views.items(.dirty);
    const tapes = core.views.items(.tape);
    const renders = core.views.items(.renders);
    // One past the last entry whose view lays out again.
    var changed_end: u32 = 0;
    for (core.rendered.items, 0..) |entry, at| {
        if (renders[entry.view] != entry.renders) continue;
        const tape = &tapes[entry.view];
        if (changed_end <= entry.first and tape.is_before_shown and core.isUnchanged(entry.view)) {
            tape.restore();
            const marks = &dirty[entry.view];
            marks.layout = false;
            marks.has_content = entry.marks.has_content;
            marks.has_measured = entry.marks.has_measured;
            continue;
        }
        changed_end = @intCast(at + 1);
        try tape.reserveBefore(core.gpa);
    }
}

/// Whether view `index`, whose body just ran, shows what it showed before:
/// its tape is laid out and painted as the window shows it, the render
/// declared the same, no view it mounts lays out again, and it has no
/// text field.
fn isUnchanged(core: *const Self, index: u32) bool {
    const tape = &core.views.items(.tape)[index];
    if (!tape.is_before_shown or !tape.eql(tape.before.?)) return false;
    // A view that did not run may lay out again: a sheet, or the elements
    // around its slot, restyled it.
    const dirty = core.views.items(.dirty);
    for (core.views.items(.children)[index].items) |child| {
        if (dirty[child].layout) return false;
    }
    // A field keeps its caret and its selection outside the tape, and only
    // a paint puts them where they are now. A caret that a body reported
    // takes its place in the window after a paint, too.
    for (core.text_fields.states.values()) |state| {
        if (state.view == index) return false;
    }
    if (core.text_input.caret) |caret| {
        if (caret.ref.view == core.views.items(.key)[index]) return false;
    }
    return true;
}

/// The tape of view `index`. A mount that adds a row moves it.
pub fn tapeOf(core: *Self, index: u32) *Tape {
    return &core.views.items(.tape)[index];
}

/// Styles the window from `source`, a sheet in CSS, or from no sheet when
/// it is null, and marks what it restyled for the next frame to lay out and
/// paint. The window keeps a copy. It restyles every view and runs no body,
/// so it must not be called from a body that renders. A sheet that is not
/// valid CSS changes nothing and fails with `error.ParseCss`, and
/// `diagnostics` says why.
pub fn setSheet(core: *Self, source: ?[]const u8, diagnostics: ?*cascade.Diagnostics) cascade.Styles.Error!void {
    try cascade.Styles.setSheet(core, source, diagnostics);
}

/// Finds the view of type `V` that the slot with `key` mounted the last time
/// the body of `parent` ran, or creates it, and returns its row.
pub fn mountView(core: *Self, comptime V: type, key: Tape.Key, parent: u32, slot: u32) Allocator.Error!u32 {
    if (core.by_key.get(key)) |index| {
        const views = core.views.slice();
        if (view.Instance(V).owns(views.items(.header)[index])) {
            assert(views.items(.parent)[index] == parent);
            // Two mounts of one render with the same key need an `id` each.
            assert(views.items(.seen)[index] != views.items(.renders)[parent]);
            views.items(.seen)[index] = views.items(.renders)[parent];
            views.items(.slot)[index] = slot;
            return index;
        }
        // Another view type has this place now, so the view that had it is
        // gone.
        core.unmount(index);
    }
    try core.views.items(.children)[parent].ensureUnusedCapacity(core.gpa, 1);
    const index = try core.reserveView();
    const header = core.reuseRetired(V, index) orelse (view.Instance(V).create(core.gpa) catch |err| {
        core.free_views.appendAssumeCapacity(index);
        return err;
    });
    core.commitView(index, header, key, parent, slot);
    return index;
}

/// Takes the instance that the last view destroyed in free row `index`
/// left there, for a new view of type `V`. Frees it and returns null when
/// it is of another type.
fn reuseRetired(core: *Self, comptime V: type, index: u32) ?*align(view.max_align) view.Header {
    const retired = &core.views.items(.retired)[index];
    const header = retired.* orelse return null;
    retired.* = null;
    if (view.Instance(V).owns(header)) {
        view.Instance(V).reuse(header);
        return header;
    }
    header.free(core.gpa);
    return null;
}

/// Starts a run of the body of view `index` and returns its tape, emptied.
pub fn beginRender(core: *Self, index: u32) *Tape {
    core.views.items(.renders)[index] +%= 1;
    core.stats.views_rendered += 1;
    const tape = core.tapeOf(index);
    core.noteRender(index, tape);
    // The rectangles are those of the elements that are about to go, which
    // is so even when the body fails halfway.
    core.views.items(.dirty)[index].layout = true;
    core.views.items(.watches)[index] = .{};
    return tape;
}

/// Starts a run of a body in an event pass and returns the scratch tape it
/// declares into, emptied. `depth` is how many bodies are running around it.
pub fn beginEvent(core: *Self, depth: u32) Allocator.Error!*Tape {
    if (depth == core.scratch.items.len) {
        try core.scratch.ensureUnusedCapacity(core.gpa, 1);
        core.scratch.appendAssumeCapacity(try .init(core.gpa));
    }
    core.pending.event_views += 1;
    const tape = &core.scratch.items[depth];
    tape.clearRetainingCapacity();
    return tape;
}

/// Ends a run of the body of view `index`: destroys the views it stopped
/// mounting, and marks the view for layout.
pub fn endRender(core: *Self, index: u32) void {
    const views = core.views.slice();
    const renders = views.items(.renders)[index];
    const seen = views.items(.seen);
    const children = &views.items(.children)[index];
    var i: usize = 0;
    while (i < children.items.len) {
        const child = children.items[i];
        if (seen[child] == renders) {
            i += 1;
        } else {
            core.destroyView(child);
            _ = children.swapRemove(i);
        }
    }
    if (core.timers.count() != 0) timer.sweep(core, index);
    if (core.removed_keys > core.by_key.capacity() / 2) {
        core.by_key.rehash(std.hash_map.AutoContext(Tape.Key){});
        core.removed_keys = 0;
    }
    const dirty = &views.items(.dirty)[index];
    dirty.render = false;
    dirty.layout = true;
    dirty.has_content = false;
    dirty.has_measured = false;
    dirty.takes_width = false;
    dirty.takes_height = false;
    const nodes = &views.items(.tape)[index].nodes;
    if (nodes.len > 0) {
        const first = &nodes.items(.layout)[0];
        dirty.takes_width = first.width == .grow or first.width == .percent;
        dirty.takes_height = first.height == .grow or first.height == .percent;
    }
    core.noteRendered(index);
}

/// The context `layout.run` hands back with each leaf it sizes: the rows,
/// which do not move during layout, the tape being laid out, and the text
/// system, a `System`, that sizes the tape's texts.
fn Leaf(comptime System: type) type {
    return struct {
        core: *Self,
        system: *System,
        views: *const Rows.Slice,
        tape: *Tape,
        kinds: []const Tape.Kind,
        payloads: []const u32,

        /// Sizes the view a slot mounts, or a text. With no width it answers
        /// the size of the content, and with one, the height the content
        /// needs at that width.
        fn size(leaf: @This(), node: Tape.Node, width: ?f32) System.Error!geometry.Size {
            const core = leaf.core;
            const payload = leaf.payloads[@backingInt(node)];
            return switch (leaf.kinds[@backingInt(node)]) {
                .box, .icon => unreachable,
                .slot => core.viewSize(leaf.system, leaf.views, payload, width),
                .text => text_element.measure(leaf.system, core.gpa, leaf.tape, payload, core.scene.scale, core.frame, width),
            };
        }
    };
}

/// Sizes view `index` for the slot that mounts it. With no width it answers
/// the size of the view's content, and with one, the height the view needs
/// at that width. A view that is clean answers from what its last layout
/// left.
fn viewSize(core: *Self, system: anytype, noalias views: *const Rows.Slice, index: u32, width: ?f32) @TypeOf(system.*).Error!geometry.Size {
    const marks = &views.items(.dirty)[index];
    const measured = &views.items(.measured)[index];
    const measured_width = &views.items(.measured_width)[index];
    const content = &views.items(.content)[index];
    if (width) |given| {
        if (marks.has_measured and (!marks.takes_width or measured_width.* == given)) return measured.*;
    } else if (marks.has_content) return content.*;
    const unbounded = std.math.inf(f32);
    const size = try core.layoutView(system, views, index, width orelse unbounded, unbounded);
    if (width) |given| {
        measured.* = size;
        measured_width.* = given;
        marks.has_measured = true;
    } else {
        content.* = size;
        marks.has_content = true;
    }
    return size;
}

/// Whether the rectangles of view `index` are those of its tape as it is
/// now, laid out in `width` by `height`. A space differs only along an axis
/// the view takes its size from.
fn isLaidOut(views: *const Rows.Slice, index: u32, width: f32, height: f32) bool {
    const marks = views.items(.dirty)[index];
    const space = views.items(.space)[index];
    return !marks.layout and
        (!marks.takes_width or space.width == width) and
        (!marks.takes_height or space.height == height);
}

/// Lays out the tape of view `index` in `width` by `height`, and then the
/// views it mounts in the content boxes of their slots. Returns the size of
/// the view. Nothing runs for a view that `isLaidOut`.
///
/// The rows come by pointer, as they do to `viewSize`. Handed over as one
/// value, each layout of a view copied all of them twice, once for its
/// leaves and once for the views they mount. `noalias` says that nothing
/// writes them while layout runs, which lets LLVM keep the columns that
/// the walk over a view's slots reads out of the loop, as it did with the
/// copies.
fn layoutView(core: *Self, system: anytype, noalias views: *const Rows.Slice, index: u32, width: f32, height: f32) @TypeOf(system.*).Error!geometry.Size {
    const System = @TypeOf(system.*);
    if (isLaidOut(views, index, width, height)) return views.items(.size)[index];
    const marks = &views.items(.dirty)[index];
    if (!marks.paint) {
        if (core.repaint.items.len == core.repaint.capacity) try core.reserveRepaint();
        core.repaint.appendAssumeCapacity(index);
        marks.paint = true;
    }
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    const leaf: Leaf(System) = .{
        .core = core,
        .system = system,
        .views = views,
        .tape = tape,
        .kinds = nodes.items(.kind),
        .payloads = nodes.items(.payload),
    };
    const size = try layout.run(System.Error, tape, .{ .width = width, .height = height, .scale = core.scene.scale }, leaf, Leaf(System).size);
    marks.layout = false;
    views.items(.space)[index] = .{ .width = width, .height = height };
    views.items(.size)[index] = size;
    core.stats.layouts += 1;

    // A slot's height is final only now, and `viewSize` never hears it.
    const rects = nodes.items(.rect);
    const layouts = nodes.items(.layout);
    const slots = views.items(.slot);
    for (views.items(.children)[index].items) |child| {
        const slot = slots[child];
        const rect = rects[slot];
        const padding = layouts[slot].padding;
        const child_width = @max(rect.w - padding.left - padding.right, 0);
        const child_height = @max(rect.h - padding.top - padding.bottom, 0);
        if (isLaidOut(views, child, child_width, child_height)) continue;
        _ = try core.layoutView(system, views, child, child_width, child_height);
    }
    return size;
}

/// Makes room for one more view to paint. Out of line, so that
/// `layoutView` holds only the check: with `append` in its place, LLVM kept
/// the append out of line, and its body alone cost 27 instructions each
/// time a view was laid out.
fn reserveRepaint(core: *Self) Allocator.Error!void {
    @branchHint(.cold);
    try core.repaint.ensureUnusedCapacity(core.gpa, 1);
}

/// Paints the segment of every view that was laid out since the last paint,
/// once the top layer has placed its elements against the window.
fn paint(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    try field.place(core, system);
    const views = core.views.slice();
    const segments = views.items(.segment);
    for (core.repaint.items) |index| {
        const marks = &views.items(.dirty)[index];
        // A view listed by a frame that failed may have been destroyed since.
        if (!marks.paint) continue;
        if (core.scene.has_damage) core.keepDrawn(segments[index]);
        try paintSegment(&core.scene, core.gpa, system, core.frame, &views.items(.tape)[index], segments[index], segments);
        if (core.scene.has_damage) try core.notePainted(segments[index]);
        if (core.scene.images.is_starved) try core.makeRoomForImages(system, index);
        marks.paint = false;
        core.stats.segments_painted += 1;
        core.checkLists(index);
    }
    core.repaint.clearRetainingCapacity();
    if (system.atlas.generation != core.atlas_generation) try core.repaintText(system);
}

/// Marks view `index` to run when a virtual list of its tape, as paint just
/// measured it, lacks some of the rows it shows: the list grew taller, or
/// its body scrolled it, after the body chose the rows.
fn checkLists(core: *Self, index: u32) void {
    for (core.views.items(.tape)[index].clips.items) |clip| {
        const list = clip.list orelse continue;
        if (!list.covers(clip.offset.y, clip.rect.h)) return core.invalidate(index);
    }
}

/// Gives back the room in the atlas of every picture that no view draws, and
/// paints view `index` again, after its paint found no room for a picture.
/// A picture that still finds none draws nothing, which is logged once.
noinline fn makeRoomForImages(core: *Self, system: anytype, index: u32) @TypeOf(system.*).Error!void {
    @branchHint(.cold);
    const store = &core.scene.images;
    store.is_starved = false;
    core.nameImages();
    store.evictUnnamed(&system.atlas);
    const segments = core.views.items(.segment);
    if (core.scene.has_damage) core.keepDrawn(segments[index]);
    try paintSegment(&core.scene, core.gpa, system, core.frame, core.tapeOf(index), segments[index], segments);
    if (core.scene.has_damage) try core.notePainted(segments[index]);
    core.stats.segments_painted += 1;
    if (!store.is_starved) return;
    store.is_starved = false;
    if (!store.has_warned) std.log.scoped(.image).warn("the atlas has no room for every picture the window shows", .{});
    store.has_warned = true;
}

/// Sweeps the pictures: names in the store each one that some view's tape
/// draws. The caller ends the sweep.
fn nameImages(core: *Self) void {
    const store = &core.scene.images;
    store.beginSweep();
    for (core.views.items(.tape)) |*tape| {
        for (tape.decors.items) |decor| {
            if (decor.image) |drawn| store.name(drawn.picture);
        }
    }
}

/// Takes the pictures that loads handed back, and marks to render each view
/// that named one while it loaded.
fn receiveImages(core: *Self) void {
    const Arrived = struct {
        core: *Self,

        pub fn arrived(context: @This(), key: Tape.Key) void {
            const index = context.core.by_key.get(key) orelse return;
            context.core.invalidate(index);
        }
    };
    core.scene.images.receive(core.gpa, core.io, Arrived{ .core = core });
}

/// Paints again every view that shows text, icons or pictures, after the
/// glyph atlas started over: the records painted before point at pages that
/// were cleared, in views that have no other reason to paint.
///
/// A pass in which the atlas does not start over leaves every record good.
/// The first pass may meet glyphs that nothing shows any more, left by a
/// frame that failed. The second starts from an atlas that holds only what
/// the first painted, so when the atlas starts over in both, the window's
/// text does not fit in it all at once and the frame fails with
/// `error.AtlasFull`. The scene stays behind, and the next frame tries again.
fn repaintText(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    const views = core.views.slice();
    const segments = views.items(.segment);
    for (0..2) |_| {
        const generation = system.atlas.generation;
        // A row with no view has an empty tape.
        for (views.items(.tape), 0..) |*tape, index| {
            if (tape.texts.items.len == 0 and tape.icons.items.len == 0 and !tape.hasImages()) continue;
            if (core.scene.has_damage) core.keepDrawn(segments[index]);
            try paintSegment(&core.scene, core.gpa, system, core.frame, tape, segments[index], segments);
            if (core.scene.has_damage) try core.notePainted(segments[index]);
            core.stats.segments_painted += 1;
        }
        if (system.atlas.generation == generation) {
            core.atlas_generation = generation;
            return;
        }
    }
    return error.AtlasFull;
}

/// Makes room for one more view and returns its row. After this, a mount
/// can only fail to create the instance.
fn reserveView(core: *Self) Allocator.Error!u32 {
    const gpa = core.gpa;
    try core.by_key.ensureUnusedCapacity(gpa, 1);
    if (core.free_views.pop()) |index| return index;

    try core.views.ensureUnusedCapacity(gpa, 1);
    try core.handed.ensureUnusedCapacity(gpa, 1);
    try core.free_views.ensureTotalCapacity(gpa, core.views.len + 1);
    try core.rendering.ensureTotalCapacity(gpa, core.views.len + 1);
    try core.rendered.ensureTotalCapacity(gpa, render_passes * (core.views.len + 1));
    try core.scene.segments.ensureUnusedCapacity(gpa, 1);
    try core.scene.drawn.ensureUnusedCapacity(gpa, 1);
    const tape: Tape = try .init(gpa);
    const index: u32 = @intCast(core.views.addOneAssumeCapacity());
    core.handed.appendAssumeCapacity(.{});
    const views = core.views.slice();
    views.items(.tape)[index] = tape;
    views.items(.children)[index] = .empty;
    views.items(.retired)[index] = null;
    views.items(.segment)[index] = @intCast(core.scene.segments.items.len);
    views.items(.dirty)[index] = .{};
    core.scene.segments.appendAssumeCapacity(.{});
    core.scene.drawn.appendAssumeCapacity(.{});
    return index;
}

fn commitView(core: *Self, index: u32, header: *align(view.max_align) view.Header, key: Tape.Key, parent: u32, slot: u32) void {
    const views = core.views.slice();
    views.items(.header)[index] = header;
    views.items(.key)[index] = key;
    views.items(.props_hash)[index] = 0;
    views.items(.parent)[index] = parent;
    views.items(.slot)[index] = slot;
    views.items(.renders)[index] = 0;
    views.items(.seen)[index] = views.items(.renders)[parent];
    // A new view runs at once: the body that mounts it is running.
    views.items(.dirty)[index] = .{ .render = true };
    views.items(.watches)[index] = .{};
    views.items(.space)[index] = .{};
    views.items(.size)[index] = .{};
    views.items(.content)[index] = .{};
    views.items(.measured)[index] = .{};
    views.items(.measured_width)[index] = 0;
    core.by_key.putAssumeCapacityNoClobber(key, index);
    if (index != parent) views.items(.children)[parent].appendAssumeCapacity(index);
}

/// Destroys view `index` outside a sweep of its parent's children.
fn unmount(core: *Self, index: u32) void {
    const views = core.views.slice();
    const siblings = &views.items(.children)[views.items(.parent)[index]];
    _ = siblings.swapRemove(std.mem.findScalar(u32, siblings.items, index).?);
    core.destroyView(index);
}

/// Destroys view `index` and every view under it, leaves first, so that a
/// view's `deinit` runs while the views above it still exist.
fn destroyView(core: *Self, index: u32) void {
    const views = core.views.slice();
    const children = &views.items(.children)[index];
    for (children.items) |child| core.destroyView(child);
    children.clearRetainingCapacity();

    if (core.timers.count() != 0) timer.drop(core, index);
    if (core.scene.animations.entries.count() != 0) animation.drop(&core.scene.animations, views.items(.segment)[index]);
    if (core.styles) |styles| styles.forget(index);
    // The memory waits in the row for the next view of the same type.
    views.items(.header)[index].retire(core.io);
    views.items(.retired)[index] = views.items(.header)[index];
    views.items(.header)[index] = undefined;
    const was_mounted = core.by_key.remove(views.items(.key)[index]);
    assert(was_mounted);
    core.removed_keys += 1;
    const tape = &views.items(.tape)[index];
    tape.clearRetainingCapacity();
    // The next view in this row starts with no offsets and no lines.
    tape.forgetBefore();
    views.items(.dirty)[index] = .{};
    const segment = &core.scene.segments.items[views.items(.segment)[index]];
    segment.records.clearRetainingCapacity();
    segment.children.clearRetainingCapacity();
    segment.clips.clearRetainingCapacity();
    segment.generation +%= 1;
    // No compose reaches the segment again to say that what it showed went,
    // and the next view in this row compares its first paint with nothing.
    if (core.scene.has_damage) {
        const drawn = &core.scene.drawn.items[views.items(.segment)[index]];
        core.scene.damageRect(drawn.covered);
        drawn.records.clearRetainingCapacity();
        drawn.clips.clearRetainingCapacity();
        drawn.origins.clearRetainingCapacity();
        drawn.* = .{ .generation = segment.generation, .records = drawn.records, .clips = drawn.clips, .origins = drawn.origins };
    }
    core.free_views.appendAssumeCapacity(index);
}

/// Whether a `Renderer` counts the records it copies to memory the GPU
/// reads in `stats.records_uploaded`, as the Vulkan one does. Asked at
/// compile time, as `backend.drawsDamage` asks a renderer for a
/// declaration, so that a frame on a renderer that keeps no count does no
/// work for it.
fn countsUploads(comptime Renderer: type) bool {
    return @hasField(Renderer, "stats") and @hasField(@FieldType(Renderer, "stats"), "records_uploaded");
}

/// The size in device pixels of `size` logical pixels at `scale`.
fn deviceSize(size: geometry.Size, scale: f32) [2]u32 {
    return .{ @round(size.w * scale), @round(size.h * scale) };
}

/// A window whose text a `Backend.Text` shapes, whose scene a
/// `Backend.Renderer` draws, and which speaks to the tools that read it
/// through the backend's accessibility provider.
pub fn Window(comptime Backend: type) type {
    comptime backend.checkRenderer(Backend.Renderer);
    return struct {
        core: Self,
        /// The window's own text system, because one glyph atlas feeds one
        /// renderer.
        text: text.System(Backend.Text),
        renderer: Backend.Renderer,
        accessibility: Provider,
        /// The records the renderer copied to memory the GPU reads when it
        /// drew the last frame, and zero when that frame drew nothing, for
        /// a renderer that counts them in `stats.records_uploaded`, as the
        /// Vulkan one does. A renderer that keeps no count leaves it zero,
        /// and its frames do no work for it.
        records_uploaded: u32 = 0,
        /// Whether the last `frame` drew. A frame whose views all declared
        /// what they declared before, and in which no look changed, draws
        /// nothing, as one with nothing marked draws nothing. A window that
        /// `needsFrame` may still draw nothing.
        is_drawn: bool = false,

        const Provider = backend.AccessibilityProvider(Backend);

        /// Whether a tool may ever listen. A window on a backend with no
        /// provider compiles every accessibility step out.
        const speaks = Provider != backend.NullAccessibility;

        pub const Options = Self.Options;
        pub const FrameStats = Self.FrameStats;
        const draws_damage = backend.drawsDamage(Backend.Renderer);
        /// What the renderers of an app's windows share, or `void`.
        pub const RendererContext = backend.RendererContext(Backend.Renderer);
        /// What the accessibility providers of an app's windows share, such
        /// as the one application that a screen reader finds on Linux, or
        /// `void`. A provider that declares a `Context` takes it after `io`,
        /// as a renderer that declares one does.
        pub const AccessibilityContext: type = backend.AccessibilityContext(Provider);

        /// What the windows of one app share, which `initContexts` takes:
        /// what their renderers share and what their accessibility providers
        /// share, each a pointer to `{}` when the backend shares nothing
        /// there. Both outlive the window and keep their addresses.
        pub const Contexts = struct {
            renderer: *RendererContext,
            accessibility: *AccessibilityContext,
        };

        /// Creates a window whose root view is a `Root`. The app keeps
        /// whatever `props` points at alive until `deinit`. Nothing is drawn
        /// until the first `frame`. A renderer with a `Context` needs
        /// `initShared`.
        pub fn init(gpa: Allocator, io: Io, comptime Root: type, props: Root.Props, options: Self.Options) !@This() {
            if (RendererContext != void) @compileError(@typeName(Backend.Renderer) ++ " takes a context: create the window with `initShared`");
            var none: void = {};
            return initShared(gpa, io, &none, Root, props, options, .{});
        }

        /// Creates a window as `init` does, whose renderer takes `context`
        /// and whose text system takes `text_options`, which hold the
        /// options of its text stack. The context outlives the window and
        /// keeps its address. A renderer with no `Context` takes a pointer to
        /// `{}`, as `init` hands it. An accessibility provider with a
        /// `Context` needs `initContexts`.
        pub fn initShared(
            gpa: Allocator,
            io: Io,
            context: *RendererContext,
            comptime Root: type,
            props: Root.Props,
            options: Self.Options,
            text_options: text.System(Backend.Text).Options,
        ) !@This() {
            if (AccessibilityContext != void) @compileError(@typeName(Provider) ++ " takes a context: create the window with `initContexts`");
            var none: void = {};
            return initContexts(gpa, io, .{ .renderer = context, .accessibility = &none }, Root, props, options, text_options);
        }

        /// Creates a window as `initShared` does, whose renderer and
        /// accessibility provider take what `contexts` points at.
        pub fn initContexts(
            gpa: Allocator,
            io: Io,
            contexts: Contexts,
            comptime Root: type,
            props: Root.Props,
            options: Self.Options,
            text_options: text.System(Backend.Text).Options,
        ) !@This() {
            var core_options = options;
            core_options.has_damage = options.has_damage or draws_damage;
            var core: Self = try .init(gpa, io, Root, props, core_options);
            errdefer core.deinit();
            var system: text.System(Backend.Text) = try .init(gpa, io, text_options);
            errdefer system.deinit(gpa);
            var provider: Provider = if (AccessibilityContext == void)
                try .init(gpa, io, options.wake)
            else
                try .init(gpa, io, contexts.accessibility, options.wake);
            errdefer provider.deinit();
            const size = deviceSize(options.size, options.scale);
            const renderer: Backend.Renderer = if (RendererContext == void)
                try .init(gpa, io, options.surface, size)
            else
                try .init(gpa, io, contexts.renderer, options.surface, size);
            return .{ .core = core, .text = system, .renderer = renderer, .accessibility = provider };
        }

        pub fn deinit(window: *@This()) void {
            window.accessibility.deinit();
            window.renderer.deinit();
            window.text.deinit(window.core.gpa);
            window.core.deinit();
            window.* = undefined;
        }

        /// Says that app state changed. The next frame runs the root's body,
        /// and from there every view whose props hash differently than the
        /// last time it ran.
        pub fn invalidate(window: *@This()) void {
            window.core.invalidate(root);
        }

        /// Styles the window from `source`, a sheet in CSS, from the next
        /// frame on, as `Options.sheet` does, or from no sheet when it is
        /// null. The next frame restyles every view and runs no body. A
        /// sheet that is not valid CSS changes nothing.
        pub fn setSheet(window: *@This(), source: ?[]const u8, diagnostics: ?*cascade.Diagnostics) cascade.Styles.Error!void {
            try window.core.setSheet(source, diagnostics);
        }

        /// Gives the window a new size in logical pixels and a new scale,
        /// and the renderer the same size in device pixels. The next frame
        /// draws at that size.
        pub fn resize(window: *@This(), size: geometry.Size, scale: f32) !void {
            try window.renderer.resize(deviceSize(size, scale));
            window.core.setViewport(size, scale);
        }

        /// Takes one event that a platform reported for this window. An app
        /// hands over every event, and calls `frame` when the platform says
        /// it is ready for one.
        pub fn dispatch(window: *@This(), event: input.Event) !void {
            const core = &window.core;
            const after_action = core.key_took_action;
            core.key_took_action = false;
            switch (event) {
                .resize => |to| try window.resize(to.size, to.scale),
                .pointer_move => |to| try Pointer.move(core, to),
                .pointer_leave => try Pointer.leave(core),
                .pointer_button => |button| if (button.pressed) {
                    if (core.overlays.open.items.len == 0 or !try Layer.pressOutside(core, button.position)) try Pointer.press(core, button.position, button.button);
                } else {
                    try Pointer.release(core, button.position, button.button);
                },
                .scroll => |scroll| try Pointer.scroll(core, scroll.position, scroll.delta),
                .key => |key| if (key.pressed) {
                    core.key_took_action = try focus.keyDown(core, key.keystroke);
                },
                .text => |committed| if (!after_action) try focus.commitText(core, committed),
                .commit => |committed| try TextInput.commit(core, committed),
                .preedit => |preedit| try TextInput.setPreedit(core, preedit),
                .paste => |pasted| try TextInput.paste(core, pasted),
                .focus => |is_focused| accessibility.setWindowFocused(core, is_focused),
                .frame_ready, .close_requested => {},
            }
        }

        /// Runs the views that the wakes `drained` from the window's queue
        /// name, each in an event pass where `Ui.wasWoken` is true, and
        /// marks them to render. A wake for a view that is gone does
        /// nothing.
        pub fn wake(window: *@This(), drained: input.Wake.Drained) !void {
            const core = &window.core;
            switch (drained) {
                .tokens => |tokens| for (tokens) |token| {
                    if (token == image.Store.token) core.receiveImages();
                    const index = core.by_key.get(@fromBackingInt(@backingInt(token))) orelse continue;
                    try event_pass.run(core, index, .{ .wake = index });
                },
                .everything => {
                    core.receiveImages();
                    try event_pass.runAll(core, .{ .wake = null });
                },
            }
        }

        /// Takes `picture`, whose pixels the window's allocator allocated,
        /// and returns the handle that a body shows it by with `Ui.image`.
        /// The window frees the pixels once the picture is removed.
        pub fn addImage(window: *@This(), picture: image.Image) Allocator.Error!image.Handle {
            return window.core.scene.images.add(window.core.gpa, picture);
        }

        /// Starts to read the image file at `sub_path` in `dir` and decode
        /// it off the frame, and returns its handle, as `image.Store.load`
        /// does. A body that shows it meanwhile hears `.loading`, and runs
        /// again when it arrives. The window's allocator must be
        /// threadsafe. A window with no wake queue reads and decodes the
        /// file before this returns.
        pub fn loadImage(window: *@This(), dir: Io.Dir, sub_path: []const u8) Allocator.Error!image.Handle {
            const core = &window.core;
            return core.scene.images.load(core.gpa, core.io, core.wake, dir, sub_path);
        }

        /// Removes the picture `handle` names and frees its pixels. A body
        /// that shows it after this hears `.failed`. Its room in the atlas
        /// comes back now when no view draws it, and otherwise at a later
        /// sweep that finds none does.
        pub fn removeImage(window: *@This(), handle: image.Handle) void {
            const core = &window.core;
            core.scene.images.remove(core.gpa, handle);
            core.nameImages();
            core.scene.images.collect(&window.text.atlas);
        }

        /// Sets the window's clock to `now`, a reading of the awake clock,
        /// runs the views whose timers are due by then, and shows or hides
        /// the focused field's caret as its blink says, which runs no body.
        pub fn runTimers(window: *@This(), now: Io.Timestamp) !void {
            try timer.runDue(&window.core, now);
            window.core.scene.animations.now = now;
            field.blinkCaret(&window.core);
        }

        /// Runs the views that asked to run at the next frame, and moves
        /// the plane of each transition under way to where it is on the
        /// clock `runTimers` reads, which runs no body. An app calls this
        /// when the platform takes a frame, before `frame`.
        pub fn runFrameTimers(window: *@This()) !void {
            try timer.runFrame(&window.core);
            try animation.step(&window.core);
        }

        /// When the first timer that has a time comes due, or the focused
        /// field's caret next shows or hides, on the clock `runTimers`
        /// reads. An app sleeps no longer than this.
        pub fn nextDeadline(window: *const @This()) ?Io.Timestamp {
            const due = timer.nextDeadline(&window.core);
            const blink = field.nextBlink(&window.core) orelse return due;
            const first = due orelse return blink;
            return if (first.nanoseconds <= blink.nanoseconds) first else blink;
        }

        /// Whether a view waits for the next frame, or a transition is
        /// under way and moves at it.
        pub fn hasFrameTimers(window: *@This()) bool {
            return timer.hasFrame(&window.core) or animation.isRunning(&window.core.scene.animations);
        }

        /// Whether the next `frame` may have anything to draw, or anything
        /// to tell a tool that reads the window or to hear from it. An app
        /// asks the platform for a frame only while this holds. A view
        /// marked to run may declare what it declared before, and then the
        /// frame draws nothing, which `is_drawn` tells.
        pub fn needsFrame(window: *const @This()) bool {
            if (speaks and window.providerWaits()) return true;
            return window.core.needsFrame();
        }

        /// Brings the scene up to date and draws it. A frame with nothing
        /// marked does nothing and draws nothing. While a tool reads the
        /// window, the frame first runs the actions it asked for, and ends
        /// by telling it what changed.
        pub fn frame(window: *@This()) !void {
            const core = &window.core;
            if (comptime countsUploads(Backend.Renderer)) window.records_uploaded = 0;
            window.is_drawn = false;
            if (speaks) try window.readProvider();
            if (!try core.update(&window.text)) {
                if (speaks) try window.updateProvider();
                return;
            }
            window.renderer.draw(&core.scene) catch |err| {
                core.is_stale = true;
                return err;
            };
            window.is_drawn = true;
            if (comptime countsUploads(Backend.Renderer)) window.records_uploaded = @intCast(window.renderer.stats.records_uploaded);
            core.scene.uploads.clearRetainingCapacity();
            core.scene.upload_bytes.clearRetainingCapacity();
            // A renderer that draws all of every frame never reads the
            // damage, and a test that asks for it reads and empties it.
            if (comptime draws_damage) core.scene.damage.clear();
            if (speaks) try window.updateProvider();
        }

        /// Whether the provider waits on the window: a tool started or
        /// stopped listening, asked for an action, or has a change to hear
        /// that no frame would bring about otherwise.
        fn providerWaits(window: *const @This()) bool {
            const core = &window.core;
            const listening = window.accessibility.isActive();
            if (listening != core.is_accessible) return true;
            return listening and (window.accessibility.hasRequest() or core.accessible.hasChanges(core));
        }

        /// Learns from the provider whether a tool listens, and runs the
        /// actions it asked for.
        fn readProvider(window: *@This()) !void {
            const core = &window.core;
            accessibility.setListening(core, window.accessibility.isActive());
            while (window.accessibility.takeRequest()) |request| {
                if (core.is_accessible) try accessibility.perform(core, request);
            }
        }

        /// Hands the provider what changed since the last update, while a
        /// tool listens. An update that does not reach it makes the next
        /// one hold every node.
        fn updateProvider(window: *@This()) !void {
            const core = &window.core;
            if (!core.is_accessible) return;
            const changes = try core.accessible.build(core) orelse return;
            window.accessibility.update(&changes) catch |err| {
                core.accessible.is_full = true;
                return err;
            };
        }
    };
}

const testing = std.testing;

/// A view that counts its runs in a place its props point at, and mounts
/// what the props list.
const Probe = struct {
    pub const Props = struct {
        log: *Log,
        name: u8,
        /// Changing this is how a test says the view's input changed.
        revision: u32 = 0,
        children: []const u8 = "",
    };

    const Log = struct {
        runs: [256]u32 = @splat(0),
        dropped: [256]u32 = @splat(0),
        child_revision: u32 = 0,
    };

    log: ?*Log = null,
    name: u8 = 0,

    pub fn render(self: *Probe, ui: *Ui, props: Props) !void {
        self.log = props.log;
        self.name = props.name;
        props.log.runs[props.name] += 1;
        const node = ui.open(.{});
        defer ui.close(node);
        for (props.children) |child| {
            _ = ui.mount(Probe, .{ .log = props.log, .name = child, .revision = props.log.child_revision }, .{ .id = .index(child) });
        }
    }

    pub fn deinit(self: *Probe, _: Io) void {
        if (self.log) |log| log.dropped[self.name] += 1;
    }
};

test "a parent that runs skips a child whose props are equal" {
    var log: Probe.Log = .{};
    var core: Self = try .init(testing.allocator, testing.io, Probe, .{ .log = &log, .name = 'r', .children = "ab" }, .{});
    defer core.deinit();

    try core.render();
    try testing.expectEqual(3, core.stats.views_rendered);
    try testing.expectEqual(1, log.runs['r']);
    try testing.expectEqual(1, log.runs['a']);
    try testing.expectEqual(1, log.runs['b']);

    core.stats = .{};
    core.invalidate(root);
    try core.render();
    try testing.expectEqual(1, core.stats.views_rendered);
    try testing.expectEqual(2, log.runs['r']);
    try testing.expectEqual(1, log.runs['a']);

    core.stats = .{};
    log.child_revision = 1;
    core.invalidate(root);
    try core.render();
    try testing.expectEqual(3, core.stats.views_rendered);
    try testing.expectEqual(2, log.runs['a']);
    try testing.expectEqual(2, log.runs['b']);
}

test "invalidating a view runs it and every view above it, and nothing beside it" {
    const Middle = struct {
        pub const Props = struct { log: *Probe.Log };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            props.log.runs['m'] += 1;
            const node = ui.open(.{});
            defer ui.close(node);
            _ = ui.mount(Probe, .{ .log = props.log, .name = 'x' }, .{ .id = .named("x") });
            _ = ui.mount(Probe, .{ .log = props.log, .name = 'y' }, .{ .id = .named("y") });
        }
    };

    var log: Probe.Log = .{};
    var core: Self = try .init(testing.allocator, testing.io, Middle, .{ .log = &log }, .{});
    defer core.deinit();
    try core.render();

    const x = core.by_key.get(Tape.hashKey(Tape.hashKey(root_key, .none, 0), .named("x"), 0)).?;
    core.stats = .{};
    core.invalidate(x);
    try core.render();
    try testing.expectEqual(2, core.stats.views_rendered);
    try testing.expectEqual(2, log.runs['m']);
    try testing.expectEqual(2, log.runs['x']);
    try testing.expectEqual(1, log.runs['y']);
}

test "a view its parent stopped mounting is destroyed, with the views under it" {
    const Parent = struct {
        pub const Props = struct { log: *Probe.Log, show: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const node = ui.open(.{});
            defer ui.close(node);
            _ = ui.mount(Probe, .{ .log = props.log, .name = 'k' }, .{ .id = .named("kept") });
            if (props.show.*) _ = ui.mount(Probe, .{ .log = props.log, .name = 'p', .children = "cd" }, .{ .id = .named("panel") });
        }
    };

    var log: Probe.Log = .{};
    var show = true;
    var core: Self = try .init(testing.allocator, testing.io, Parent, .{ .log = &log, .show = &show }, .{});
    defer core.deinit();
    try core.render();
    try testing.expectEqual(5, core.by_key.count());

    show = false;
    core.invalidate(root);
    try core.render();
    try testing.expectEqual(2, core.by_key.count());
    try testing.expectEqual(1, log.dropped['p']);
    try testing.expectEqual(1, log.dropped['c']);
    try testing.expectEqual(1, log.dropped['d']);
    try testing.expectEqual(0, log.dropped['k']);

    // The view that comes back is a new one: its state starts over.
    show = true;
    core.invalidate(root);
    try core.render();
    try testing.expectEqual(5, core.by_key.count());
    try testing.expectEqual(2, log.runs['p']);
    try testing.expectEqual(1, log.runs['k']);
}

test "a view of another type in the same place replaces the view that was there" {
    const Other = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            ui.close(ui.open(.{}));
        }
    };
    const Parent = struct {
        pub const Props = struct { log: *Probe.Log, other: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            if (props.other.*) {
                _ = ui.mount(Other, .{}, .{});
            } else {
                _ = ui.mount(Probe, .{ .log = props.log, .name = 'p' }, .{});
            }
        }
    };

    var log: Probe.Log = .{};
    var other = false;
    var core: Self = try .init(testing.allocator, testing.io, Parent, .{ .log = &log, .other = &other }, .{});
    defer core.deinit();
    try core.render();
    try testing.expectEqual(0, log.dropped['p']);

    other = true;
    core.invalidate(root);
    try core.render();
    try testing.expectEqual(1, log.dropped['p']);
    try testing.expectEqual(2, core.by_key.count());
}

test "a view that takes the row of a destroyed view of its type reuses its memory and starts from the defaults" {
    const Shelf = struct {
        pub const Props = struct { names: *const []const u8 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const node = ui.open(.{});
            defer ui.close(node);
            for (props.names.*) |name| _ = ui.mount(Item, .{}, .{ .id = .index(name) });
        }

        const Item = struct {
            renders: u32 = 0,

            pub const Props = struct {};

            pub fn render(self: *Item, ui: *Ui, _: Item.Props) !void {
                self.renders += 1;
                ui.close(ui.open(.{}));
            }
        };
    };

    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var names: []const u8 = "ab";
    var core: Self = try .init(failing.allocator(), testing.io, Shelf, .{ .names = &names }, .{});
    defer core.deinit();
    try core.render();
    // The new views come while the old ones still stand, so these allocate,
    // and the old ones leave their memory in their rows.
    names = "cd";
    core.invalidate(root);
    try core.render();

    const before = failing;
    names = "ef";
    core.invalidate(root);
    try core.render();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    const list = Tape.hashKey(root_key, .none, 0);
    for ("ef") |name| {
        const index = core.by_key.get(Tape.hashKey(list, .index(name), 0)).?;
        const item = view.Instance(Shelf.Item).stateOf(core.views.items(.header)[index]);
        try testing.expectEqual(1, item.renders);
    }
}

test "destroying a window destroys every view" {
    var log: Probe.Log = .{};
    var core: Self = try .init(testing.allocator, testing.io, Probe, .{ .log = &log, .name = 'r', .children = "ab" }, .{});
    try core.render();
    core.deinit();
    try testing.expectEqual(1, log.dropped['r']);
    try testing.expectEqual(1, log.dropped['a']);
    try testing.expectEqual(1, log.dropped['b']);
}

test "a render that runs out of memory fails the frame, and the next one starts over" {
    var log: Probe.Log = .{};
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var core: Self = try .init(failing.allocator(), testing.io, Probe, .{ .log = &log, .name = 'r', .children = "abc" }, .{});
    defer core.deinit();

    // Fail at each allocation of the first render in turn. Every failure
    // must leave a window that renders fully once memory is back.
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        failing.fail_index = failing.alloc_index + fail_at;
        core.stats = .{};
        if (core.render()) |_| break else |err| try testing.expectEqual(error.OutOfMemory, err);
        // A body that failed leaves the root marked to run. A failure after
        // the bodies, while their tapes get room for the next render, leaves
        // what they declared marked for layout.
        const marks = core.views.items(.dirty)[root];
        try testing.expect(marks.render or marks.layout);
    }
    try testing.expect(fail_at > 0);
    failing.fail_index = std.math.maxInt(usize);

    try testing.expectEqual(4, core.by_key.count());
    try testing.expect(!core.views.items(.dirty)[root].render);
    for ("abc") |name| try testing.expect(log.runs[name] >= 1);
}

const TestWindow = @import("testing.zig").Window;
const Color = geometry.Color;
const Rect = geometry.Rect;
const Record = @import("scene.zig").Record;

/// A sidebar beside a body, under a header, in a page that paints nothing.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 5 });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0x111111) }));
        const body = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 5, .background = .rgb(0x222222), .radius = .all(4) });
        defer ui.close(body);
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .fill, .border = .{ .widths = .all(1), .color = .rgb(0xffffff) } }));
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x333333) }));
    }
};

test "a frame lays out the declared tree and paints one record for each element that paints" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Page, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqualSlices(Record, &.{
        .quad(.{ .rect = .{ .x = 10, .y = 10, .w = 180, .h = 20 }, .background = .rgb(0x111111) }),
        .quad(.{ .rect = .{ .x = 10, .y = 35, .w = 180, .h = 55 }, .background = .rgb(0x222222), .corner_radii = .all(4) }),
        .quad(.{ .rect = .{ .x = 10, .y = 35, .w = 50, .h = 55 }, .border_color = .rgb(0xffffff), .border_widths = .all(1) }),
        .quad(.{ .rect = .{ .x = 65, .y = 35, .w = 125, .h = 55 }, .background = .rgb(0x333333) }),
    }, records);
    try testing.expectEqual(1, window.renderer.draws);
    try testing.expectEqual([2]u32{ 200, 100 }, window.renderer.size);
}

test "a frame with nothing marked draws nothing" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{});
    defer window.deinit();
    try window.frame();
    try window.frame();
    try testing.expectEqual(1, window.renderer.draws);
    try testing.expectEqual(FrameStats{}, window.core.stats);

    // A body that runs and declares what it declared before changes
    // nothing either.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.renderer.draws);
    try testing.expectEqual(FrameStats{ .views_rendered = 1 }, window.core.stats);
    try testing.expect(!window.needsFrame());
}

/// Rows of cells. Each row is a view, and a row's props carry the revision
/// of the app data it reads, as the design asks of a view that reads through
/// a pointer.
const Table = struct {
    pub const Props = struct { data: *const Data };

    const Data = struct {
        /// The number of cells in each row.
        cells: []const u32,
        revisions: []const u32,
        row_runs: u32 = 0,
    };

    pub fn render(_: *Table, ui: *Ui, props: Props) !void {
        const table = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(8), .gap = 2 });
        defer ui.close(table);
        for (props.data.revisions, 0..) |revision, row| {
            _ = ui.mount(Row, .{ .data = props.data, .row = @intCast(row), .revision = revision }, .{ .id = .index(row), .width = .fill });
        }
    }

    const Row = struct {
        pub const Props = struct { data: *const Data, row: u32, revision: u32 };

        pub fn render(_: *Row, ui: *Ui, props: Row.Props) !void {
            const row = ui.open(.{ .direction = .row, .width = .fill, .padding = .all(2), .gap = 2, .background = .rgb(0x202020) });
            defer ui.close(row);
            for (0..props.data.cells[props.row]) |cell| {
                ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 + @as(f32, @floatFromInt(props.revision)) }, .background = .rgb(@intCast(cell + 1)) }));
            }
        }
    };
};

test "a frame runs, lays out and paints only the views whose props changed" {
    const gpa = testing.allocator;
    var revisions: [3]u32 = @splat(0);
    const data: Table.Data = .{ .cells = &.{ 2, 2, 2 }, .revisions = &revisions };
    var window: TestWindow = try .init(gpa, testing.io, Table, .{ .data = &data }, .{ .size = .{ .w = 120, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(FrameStats{ .views_rendered = 4, .layouts = 4, .segments_painted = 4, .placements = 3 }, window.core.stats);
    try testing.expectEqual(9, window.renderer.count());

    const segments = window.core.scene.segments.items;
    const before = .{ segments[1].generation, segments[2].generation, segments[3].generation };

    revisions[1] += 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(FrameStats{ .views_rendered = 2, .layouts = 2, .segments_painted = 2, .placements = 3 }, window.core.stats);
    try testing.expectEqual(before[0], segments[1].generation);
    try testing.expect(before[1] != segments[2].generation);
    try testing.expectEqual(before[2], segments[3].generation);

    // The second row grew by a pixel, so the third moved down by one without
    // being painted again.
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(9, records.len);
    try testing.expectEqual(Rect{ .x = 8, .y = 8, .w = 104, .h = 14 }, records[0].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 49, .h = 10 }, records[1].rect);
    try testing.expectEqual(Rect{ .x = 61, .y = 10, .w = 49, .h = 10 }, records[2].rect);
    try testing.expectEqual(Rect{ .x = 8, .y = 24, .w = 104, .h = 15 }, records[3].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 26, .w = 49, .h = 11 }, records[4].rect);
    try testing.expectEqual(Rect{ .x = 8, .y = 41, .w = 104, .h = 14 }, records[6].rect);
}

test "a warm frame allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var revisions: [3]u32 = @splat(0);
    const data: Table.Data = .{ .cells = &.{ 4, 4, 4 }, .revisions = &revisions };
    var window: TestWindow = try .init(failing.allocator(), testing.io, Table, .{ .data = &data }, .{});
    defer window.deinit();
    const cold = failing;
    try window.frame();
    // The first frame has everything to allocate, which shows that the
    // counts below would see an allocation.
    try testing.expect(failing.allocations > cold.allocations);

    // One row changes, then every row, then nothing: each is a frame that
    // declares no more than a frame before it did. The last draws nothing.
    for ([_][3]u32{ .{ 0, 1, 0 }, .{ 1, 2, 1 }, .{ 1, 2, 1 } }) |next| {
        revisions = next;
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
    }
    try testing.expectEqual(3, window.renderer.draws);
}

/// A view whose every kind of field a test changes, one at a time: the
/// width of a bar, which is its layout, its background, which is its
/// paint, a text, the hover look of a button, and the props of the view a
/// slot mounts and the slot's own padding.
const Fields = struct {
    pub const Props = struct { values: *const Values };

    const Values = struct {
        width: f32 = 40,
        background: Color = .rgb(0x111111),
        label: []const u8 = "a",
        hover: Color = .rgb(0x222222),
        swatch: Color = .rgb(0x333333),
        slot_padding: f32 = 0,
    };

    const button_color: Color = .rgb(0x444444);

    pub fn render(_: *Fields, ui: *Ui, props: Props) !void {
        const values = props.values;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .{ .fixed = values.width }, .height = .{ .fixed = 10 }, .background = values.background }));
        ui.write(values.label, .{});
        ui.close(ui.open(.{ .id = .named("button"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = button_color, .hover = .{ .background = values.hover }, .clickable = true }));
        _ = ui.mount(Swatch, .{ .color = values.swatch }, .{ .padding = .all(values.slot_padding) });
    }

    const Swatch = struct {
        pub const Props = struct { color: Color };

        pub fn render(_: *Swatch, ui: *Ui, props: Swatch.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = props.color }));
        }
    };
};

/// Marks `window` to run, draws a frame, and then does it again and expects
/// that frame to draw nothing, since nothing changed. Returns the records.
fn drawTwice(window: *TestWindow) ![]Record {
    window.invalidate();
    try window.frame();
    const draws = window.renderer.draws;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(draws, window.renderer.draws);
    return window.renderer.records(testing.allocator);
}

test "a change of one field of one element lays out, paints and draws, whatever kind of field it is" {
    const gpa = testing.allocator;
    var values: Fields.Values = .{};
    var window: TestWindow = try .init(gpa, testing.io, Fields, .{ .values = &values }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(1, window.renderer.draws);
        // A bar, a glyph, the button and the swatch.
        try testing.expectEqual(4, records.len);
    }

    values.width = 41;
    {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(2, window.renderer.draws);
        try testing.expectEqual(41, records[0].rect.w);
    }

    values.background = .rgb(0x111112);
    {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(3, window.renderer.draws);
        try testing.expectEqual(Color.rgb(0x111112), records[0].color);
    }

    values.label = "ab";
    const button = blk: {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(4, window.renderer.draws);
        try testing.expectEqual(5, records.len);
        try testing.expectEqual(Fields.button_color, records[3].color);
        break :blk records[3].rect;
    };

    // The pointer on the button shows its hover look, and a new look shows
    // in place of it.
    try window.dispatch(.{ .pointer_move = .{ .x = button.x + 5, .y = button.y + 5 } });
    try window.frame();
    values.hover = .rgb(0x222223);
    {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(6, window.renderer.draws);
        try testing.expectEqual(Color.rgb(0x222223), records[3].color);
    }

    values.swatch = .rgb(0x333334);
    {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(7, window.renderer.draws);
        try testing.expectEqual(Color.rgb(0x333334), records[4].color);
        try testing.expectEqual(0, records[4].rect.x);
    }

    values.slot_padding = 2;
    {
        const records = try drawTwice(&window);
        defer gpa.free(records);
        try testing.expectEqual(8, window.renderer.draws);
        try testing.expectEqual(2, records[4].rect.x);
    }
}

/// A card that turns over in a second when `flipped` says.
const Flipper = struct {
    pub const Props = struct { flipped: *const bool };

    const turn: @import("style.zig").Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1) } } };

    pub fn render(_: *Flipper, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .perspective = 500 });
        defer ui.close(page);
        const card = ui.open(.{
            .width = .{ .fixed = 100 },
            .height = .{ .fixed = 60 },
            .transform_style = .preserve_3d,
            .transform = if (props.flipped.*) .rotationY(std.math.pi) else null,
            .transition = &turn,
        });
        defer ui.close(card);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x3060c0), .backface_visibility = .hidden }));
    }
};

test "a warm frame in the middle of a transition allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var flipped = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Flipper, .{ .flipped = &flipped }, .{});
    defer window.deinit();
    try window.frame();
    var now: Io.Timestamp = .zero;
    // Over and back once to warm up, which meets every shape that a turn
    // meets, and then over once more.
    for (0..3) |turn| {
        flipped = !flipped;
        window.invalidate();
        for (0..12) |step| {
            const before = failing;
            try window.runTimers(now);
            try window.runFrameTimers();
            try window.frame();
            if (turn == 2 and step != 0) {
                // The second it takes ends at the tenth step.
                try testing.expectEqual(step < 10, window.hasFrameTimers());
                try testing.expectEqual(before.allocations, failing.allocations);
                try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            }
            now = now.addDuration(.fromMilliseconds(100));
        }
    }
    try testing.expect(!window.hasFrameTimers());
}

test "a frame that runs out of memory fails, and the next one draws the whole scene" {
    const gpa = testing.allocator;
    var revisions: [3]u32 = @splat(0);
    const data: Table.Data = .{ .cells = &.{ 2, 2, 2 }, .revisions = &revisions };

    var whole: TestWindow = try .init(gpa, testing.io, Table, .{ .data = &data }, .{});
    defer whole.deinit();
    try whole.frame();
    const expected = try whole.renderer.records(gpa);
    defer gpa.free(expected);

    // Fail the first frame at each of its allocations in turn.
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: testing.FailingAllocator = .init(gpa, .{ .fail_index = fail_index });
        var window = TestWindow.init(failing.allocator(), testing.io, Table, .{ .data = &data }, .{}) catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            continue;
        };
        defer window.deinit();
        if (window.frame()) |_| break else |err| try testing.expectEqual(error.OutOfMemory, err);
        try testing.expectEqual(0, window.renderer.draws);

        failing.fail_index = std.math.maxInt(usize);
        try window.frame();
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqualSlices(Record, expected, records);
    }
    try testing.expect(fail_index > 12);
}

/// A view in a slot that has padding and a background of its own, between
/// two elements of its parent.
const Framed = struct {
    pub const Props = struct {
        fill_height: bool = false,
        /// The color of the band above the view, which a test changes.
        top: *const Color = &.rgb(0xa),
    };

    pub fn render(_: *Framed, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .background = props.top.* }));
        _ = ui.mount(Inner, .{ .fill_height = props.fill_height }, .{
            .width = .fill,
            .height = if (props.fill_height) .fill else .auto,
            .padding = .all(4),
            .background = .rgb(0xb),
        });
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .background = .rgb(0xc) }));
    }

    const Inner = struct {
        pub const Props = struct { fill_height: bool };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = if (props.fill_height) .fill else .{ .fixed = 20 }, .background = .rgb(0xd) }));
        }
    };
};

test "a mounted view draws in the content box of its slot, between what its parent declares around it" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Framed, .{}, .{ .size = .{ .w = 100, .h = 80 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqualSlices(Record, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 100, .h = 10 }, .background = .rgb(0xa) }),
        .quad(.{ .rect = .{ .x = 0, .y = 10, .w = 100, .h = 28 }, .background = .rgb(0xb) }),
        .quad(.{ .rect = .{ .x = 4, .y = 14, .w = 92, .h = 20 }, .background = .rgb(0xd) }),
        .quad(.{ .rect = .{ .x = 0, .y = 38, .w = 100, .h = 10 }, .background = .rgb(0xc) }),
    }, records);
    try testing.expectEqual(3, window.core.scene.items.items.len);
}

test "a view whose first element fills takes the height its slot ends up with" {
    const gpa = testing.allocator;
    var top: Color = .rgb(0xa);
    var window: TestWindow = try .init(gpa, testing.io, Framed, .{ .fill_height = true, .top = &top }, .{ .size = .{ .w = 100, .h = 80 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(Rect{ .x = 0, .y = 10, .w = 100, .h = 60 }, records[1].rect);
    try testing.expectEqual(Rect{ .x = 4, .y = 14, .w = 92, .h = 52 }, records[2].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 70, .w = 100, .h = 10 }, records[3].rect);

    // A second frame lays out the parent, whose band changed, and finds the
    // view laid out in that height already.
    top = .rgb(0xe);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .segments_painted = 1, .placements = 2 }, window.core.stats);
}

test "a resize lays out what takes its size from the window, and the renderer hears the size in device pixels" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Framed, .{ .fill_height = true }, .{ .size = .{ .w = 100, .h = 80 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual([2]u32{ 100, 80 }, window.renderer.size);

    try window.dispatch(.{ .resize = .{ .size = .{ .w = 200, .h = 100 }, .scale = 1 } });
    try testing.expectEqual([2]u32{ 200, 100 }, window.renderer.size);
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
    // No body ran: the size of the window is not an input of any view.
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(2, window.core.stats.segments_painted);
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 200, .h = 10 }, records[0].rect);
        try testing.expectEqual(Rect{ .x = 0, .y = 10, .w = 200, .h = 80 }, records[1].rect);
        try testing.expectEqual(Rect{ .x = 4, .y = 14, .w = 192, .h = 72 }, records[2].rect);
        try testing.expectEqual(Rect{ .x = 0, .y = 90, .w = 200, .h = 10 }, records[3].rect);
    }

    // The same size again is no work at all.
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 200, .h = 100 }, .scale = 1 } });
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
}

test "a new scale lays out every view again, because rectangles snap to device pixels" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Framed, .{}, .{ .size = .{ .w = 101, .h = 80 } });
    defer window.deinit();
    try window.frame();

    // The slot's content is 93 wide: a whole number at scale 1, and half a
    // device pixel short of one at scale 1.5.
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 101, .h = 80 }, .scale = 1.5 } });
    try testing.expectEqual([2]u32{ 152, 120 }, window.renderer.size);
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(2, window.core.stats.segments_painted);

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    for (records) |record| {
        const right = (record.rect.x + record.rect.w) * 1.5;
        try testing.expectEqual(@round(right), right);
    }
}

test "a view whose slot fits it is sized by its content" {
    const Fitted = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 3 });
            defer ui.close(row);
            _ = ui.mount(Badge, .{ .width = 30 }, .{ .id = .named("small") });
            _ = ui.mount(Badge, .{ .width = 50 }, .{ .id = .named("large") });
        }

        const Badge = struct {
            pub const Props = struct { width: f32 };

            pub fn render(_: *Badge, ui: *Ui, props: Badge.Props) !void {
                ui.close(ui.open(.{ .width = .{ .fixed = props.width }, .height = .{ .fixed = 12 }, .background = .rgb(0xe) }));
            }
        };
    };

    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Fitted, .{}, .{});
    defer window.deinit();
    try window.frame();
    // Each badge is asked for its content and then for its height, and
    // answers the second from the layout the first left.
    try testing.expectEqual(3, window.core.stats.layouts);

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 30, .h = 12 }, records[0].rect);
    try testing.expectEqual(Rect{ .x = 33, .y = 0, .w = 50, .h = 12 }, records[1].rect);
}

test "a view below the window's edge is not placed" {
    var revisions: [12]u32 = @splat(0);
    const data: Table.Data = .{ .cells = &@as([12]u32, @splat(1)), .revisions = &revisions };
    var window: TestWindow = try .init(testing.allocator, testing.io, Table, .{ .data = &data }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    // Rows are 14 tall and 2 apart from y = 8: the fourth starts at 56 and
    // the fifth at 72, past the edge at 60.
    try testing.expectEqual(4, window.core.stats.placements);
    try testing.expectEqual(8, window.renderer.count());
}

const Harness = @import("testing.zig").Harness;
const PixelRect = @import("scene.zig").PixelRect;

/// The view of `examples/counter.zig`: a label over a button, in the middle
/// of a page.
const Counter = struct {
    count: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Counter, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .gap = 12, .background = .rgb(0x14161a) });
        defer ui.close(page);
        ui.print("Clicked {d} times", .{self.count}, .{ .size = 18 });
        const node = ui.open(.{
            .id = .named("increment"),
            .padding = .symmetric(16, 8),
            .background = .rgb(0x3e63dd),
            .border = .{ .widths = .all(3), .color = .rgb(0x3e63dd) },
            .radius = .all(6),
            .hover = .{ .background = .rgb(0x30a46c), .border_color = .rgb(0x30a46c) },
            .active = .{ .background = .rgb(0xe5484d), .border_color = .rgb(0xe5484d) },
            .focus = .{ .border_color = .rgb(0xf5a524) },
            .clickable = true,
            .focusable = true,
        });
        defer ui.close(node);
        ui.write("Increment", .{ .size = 16 });
        if (ui.wasClicked(node)) self.count += 1;
    }
};

/// Fails unless the damage since the last call is `expected`, and empties
/// it. A window on the testing renderer keeps its damage until then.
fn expectDamage(expected: []const PixelRect, driver: *Harness.Driver) !void {
    defer driver.window.core.scene.damage.clear();
    try testing.expectEqualSlices(PixelRect, expected, driver.window.core.scene.damage.rects());
}

test "a new window damages every pixel" {
    for ([_]f32{ 1, 2, 1.5 }) |scale| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const counter = try harness.openWindow(Counter, .{}, .{ .has_damage = true, .size = .{ .w = 300, .h = 201 }, .scale = scale });
        const size = counter.window.core.scene.pixelSize();
        try expectDamage(&.{.{ .w = size[0], .h = size[1] }}, counter);
        try testing.expectEqual(@as(u32, @round(201 * scale)), size[1]);
    }
    // The background shows where no view draws, and it is new too.
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var colors: [4]u8 = @splat(1);
    const strip = try harness.openWindow(Strip, .{ .colors = &colors }, .{ .has_damage = true, .size = .{ .w = 300, .h = 200 } });
    try expectDamage(&.{.{ .w = 300, .h = 200 }}, strip);
}

test "the pointer on the counter's button damages the button and nothing else" {
    for ([_]f32{ 1, 2, 1.5 }) |scale| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const counter = try harness.openWindow(Counter, .{}, .{ .has_damage = true, .size = .{ .w = 300, .h = 200 }, .scale = scale });
        counter.window.core.scene.damage.clear();
        const button = try counter.find(.{ .id = .named("increment") });
        const scene = &counter.window.core.scene;
        const expected: PixelRect = .of(button.rect, scale, scene.pixelSize());
        try testing.expect(expected.w >= @as(u32, @trunc(button.rect.w * scale)));

        try counter.hover(.{ .id = .named("increment") });
        try testing.expectEqual(1, counter.lastFrame().frames);
        try testing.expectEqual(FrameStats{ .records_patched = 1 }, counter.lastFrame().stats);
        try expectDamage(&.{expected}, counter);

        // A move that stays on the button changes nothing and draws nothing.
        const draws = counter.window.renderer.draws;
        try counter.act(&.{.{ .pointer_move = .{ .x = button.rect.x + 2, .y = button.rect.y + 2 } }});
        try testing.expectEqual(draws, counter.window.renderer.draws);

        try counter.press(.{ .id = .named("increment") });
        try expectDamage(&.{expected}, counter);
        try counter.act(&.{.{ .pointer_move = .{ .x = 1, .y = 1 } }});
        try expectDamage(&.{expected}, counter);
    }
}

/// A bar over a list that scrolls, in a window 100 by 120: ten rows 30 high
/// with a hover look, every other one a view of its own. The list's border
/// and padding are 2, so its clip is 96 by 96 from (2, 22).
const Scroller = struct {
    pub const Props = struct {};

    pub fn render(_: *Scroller, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0x101010) }));
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .padding = .all(2), .border = .{ .widths = .all(2), .color = .rgb(0x303030) } });
        defer ui.close(list);
        for (0..10) |i| {
            if (i % 2 == 0) {
                ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x202020), .hover = .{ .background = .rgb(0x404040) }, .clickable = true }));
            } else {
                _ = ui.mount(Row, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 } });
            }
        }
    }

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x505050), .hover = .{ .background = .rgb(0x606060) }, .clickable = true }));
        }
    };
};

test "a scroll damages the container and nothing else" {
    for ([_]f32{ 1, 2 }) |scale| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const scroller = try harness.openWindow(Scroller, .{}, .{ .has_damage = true, .size = .{ .w = 100, .h = 120 }, .scale = scale });
        scroller.window.core.scene.damage.clear();
        const clip: PixelRect = .of(.{ .x = 2, .y = 22, .w = 96, .h = 96 }, scale, scroller.window.core.scene.pixelSize());

        // The pointer stands on the list while it scrolls, so the row under
        // it changes as well, and that row is inside the list.
        try scroller.scroll(.{ .id = .named("list") }, .{ .y = 25 });
        try testing.expectEqual(0, scroller.lastFrame().stats.views_rendered);
        try expectDamage(&.{clip}, scroller);
        try scroller.scroll(.{ .id = .named("list") }, .{ .y = 7 });
        try expectDamage(&.{clip}, scroller);
    }
}

/// Four cells in a row, each a view 20 by 10 whose color its props give.
const Strip = struct {
    pub const Props = struct { colors: *const [4]u8 };

    pub fn render(_: *Strip, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .padding = .all(4), .gap = 2, .background = .rgb(0x101010) });
        defer ui.close(row);
        for (props.colors, 0..) |color, i| _ = ui.mount(Cell, .{ .color = color }, .{ .id = .index(i) });
    }

    const Cell = struct {
        pub const Props = struct { color: u8 };

        pub fn render(_: *Cell, ui: *Ui, props: Cell.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = .rgb(props.color) }));
        }
    };
};

const icon = @import("icon.zig");

/// Two views side by side, each a row of icons so large that four fill the
/// atlas: a raster 1,100 pixels square takes a page of 2,048 to itself.
const Posters = struct {
    pub const Props = struct { second: *const []const icon.Icon, first_runs: *u32 };

    const first: []const icon.Icon = &.{icon.set.check};

    pub fn render(_: *Posters, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        _ = ui.mount(Poster, .{ .icons = first, .runs = props.first_runs }, .{ .id = .named("first") });
        _ = ui.mount(Poster, .{ .icons = props.second.* }, .{ .id = .named("second") });
    }

    const Poster = struct {
        pub const Props = struct { icons: []const icon.Icon, runs: ?*u32 = null };

        pub fn render(_: *Poster, ui: *Ui, props: Poster.Props) !void {
            if (props.runs) |runs| runs.* += 1;
            const row = ui.open(.{ .direction = .row });
            defer ui.close(row);
            for (props.icons) |drawn| ui.icon(drawn, .{ .size = 1100 });
        }
    };
};

test "a view whose props change damages what it covers and nothing else" {
    for ([_]f32{ 1, 2 }) |scale| {
        var colors: [4]u8 = .{ 1, 2, 3, 4 };
        var window: TestWindow = try .init(testing.allocator, testing.io, Strip, .{ .colors = &colors }, .{ .has_damage = true, .size = .{ .w = 100, .h = 30 }, .scale = scale });
        defer window.deinit();
        try window.frame();
        window.core.scene.damage.clear();

        colors[2] = 9;
        window.invalidate();
        try window.frame();
        // The root ran and painted again as well, and drew what it drew
        // before, so it damages nothing.
        try testing.expectEqual(2, window.core.stats.segments_painted);
        // The third cell starts at 4 + 2 * (20 + 2).
        const cell: PixelRect = .of(.{ .x = 48, .y = 4, .w = 20, .h = 10 }, scale, window.core.scene.pixelSize());
        try testing.expectEqualSlices(PixelRect, &.{cell}, window.core.scene.damage.rects());
    }
}

test "a view that goes damages what it showed" {
    const Shelf = struct {
        pub const Props = struct { shows: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
            defer ui.close(page);
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0x1) }));
            if (props.shows.*) _ = ui.mount(Item, .{}, .{ .id = .named("item") });
        }

        const Item = struct {
            pub const Props = struct {};

            pub fn render(_: *Item, ui: *Ui, _: Item.Props) !void {
                ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 5 }, .background = .rgb(0x2) }));
            }
        };
    };

    var shows = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Shelf, .{ .shows = &shows }, .{ .has_damage = true, .size = .{ .w = 100, .h = 50 } });
    defer window.deinit();
    try window.frame();
    window.core.scene.damage.clear();
    shows = false;
    window.invalidate();
    try window.frame();
    // The page repaints and covers the square at the left; the item's
    // segment is gone and damages the strip it drew in.
    const damage = window.core.scene.damage.rects();
    var covered: PixelRect = .{};
    for (damage) |rect| covered = if (covered.isEmpty()) rect else covered.join(rect);
    try testing.expect(covered.contains(.{ .x = 10, .y = 0, .w = 20, .h = 5 }));
    try testing.expect(!covered.contains(.{ .w = 100, .h = 50 }));
}

test "an opacity that changes around a view damages the view" {
    const Faded = struct {
        pub const Props = struct { opacity: *const f32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
            defer ui.close(page);
            const panel = ui.open(.{ .opacity = props.opacity.* });
            defer ui.close(panel);
            _ = ui.mount(Strip.Cell, .{ .color = 9 }, .{ .id = .named("cell") });
        }
    };

    var opacity: f32 = 1;
    var window: TestWindow = try .init(testing.allocator, testing.io, Faded, .{ .opacity = &opacity }, .{ .has_damage = true, .size = .{ .w = 100, .h = 50 } });
    defer window.deinit();
    try window.frame();
    window.core.scene.damage.clear();
    opacity = 0.5;
    window.invalidate();
    try window.frame();
    // The cell's own records stand. What its placement fades them by moved.
    try testing.expectEqualSlices(PixelRect, &.{.{ .x = 10, .y = 10, .w = 20, .h = 10 }}, window.core.scene.damage.rects());
}

test "the pointer on a button with a shadow damages all the shadow covers" {
    const Raised = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
            defer ui.close(page);
            ui.close(ui.open(.{
                .id = .named("raised"),
                .width = .{ .fixed = 30 },
                .height = .{ .fixed = 20 },
                .background = .rgb(0x3e63dd),
                .shadow = .{ .offset = .{ .y = 4 }, .blur = 8, .color = .rgba(0x00000080) },
                .hover = .{ .shadow_color = .rgba(0xff000080) },
                .clickable = true,
            }));
        }
    };

    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const raised = try harness.openWindow(Raised, .{}, .{ .has_damage = true, .size = .{ .w = 100, .h = 80 } });
    raised.window.core.scene.damage.clear();
    try raised.hover(.{ .id = .named("raised") });
    // The shadow is the button moved down by 4, and its blur of 8 reaches
    // 12 past that on every side.
    try expectDamage(&.{.{ .x = 8, .y = 12, .w = 54, .h = 44 }}, raised);
}

test "a view inside a scroll container damages what it covers and nothing else" {
    const Listed = struct {
        pub const Props = struct { colors: *const [4]u8 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .padding = .all(4), .gap = 2 });
            defer ui.close(list);
            for (props.colors, 0..) |color, i| _ = ui.mount(Strip.Cell, .{ .color = color }, .{ .id = .index(i) });
        }
    };

    var colors: [4]u8 = .{ 1, 2, 3, 4 };
    var window: TestWindow = try .init(testing.allocator, testing.io, Listed, .{ .colors = &colors }, .{ .has_damage = true, .size = .{ .w = 60, .h = 40 } });
    defer window.deinit();
    try window.frame();
    window.core.scene.damage.clear();
    colors[1] = 9;
    window.invalidate();
    try window.frame();
    // The second cell is 2 under the first, which is 10 high from 4.
    try testing.expectEqualSlices(PixelRect, &.{.{ .x = 4, .y = 16, .w = 20, .h = 10 }}, window.core.scene.damage.rects());
}

test "an atlas that fills and starts over paints again a view that shows only icons" {
    var second: []const icon.Icon = &.{ icon.set.plus, icon.set.minus, icon.set.close };
    var first_runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Posters, .{ .second = &second, .first_runs = &first_runs }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, window.text.atlas.generation);
    try testing.expectEqual(4, window.text.stack.rasterize_icon_calls);

    // A fifth icon finds no room, so the atlas starts over. The first view
    // did not change, and its record points at a page that was cleared, so
    // its segment is painted again and its icon rasterized again.
    const segments = window.core.scene.segments.items;
    const first_segment = window.core.views.items(.segment)[1];
    const generation = segments[first_segment].generation;
    second = &.{icon.set.search};
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.text.atlas.generation);
    try testing.expectEqual(1, window.core.atlas_generation);
    try testing.expectEqual(1, first_runs);
    try testing.expect(segments[first_segment].generation != generation);
    try testing.expectEqual(6, window.text.stack.rasterize_icon_calls);

    const record = segments[first_segment].records.items[0];
    const held = window.text.atlas.icons.get(.{ .id = icon.set.check.id, .width = 1100, .height = 1100 }).?;
    try testing.expectEqual([4]u16{ held.rect.x, held.rect.y, held.rect.w, held.rect.h }, record.a);
    try testing.expectEqual(held.page, record.page);
}

test "a scroll that a frame paints the scrolled view in damages the container too" {
    const Feed = struct {
        pub const Props = struct { tint: *const u8, last: *const u8 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(props.tint.*) });
            defer ui.close(page);
            const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 60 }, .gap = 2 });
            defer ui.close(list);
            for (0..10) |i| {
                const color: u24 = if (i == 9) props.last.* else @intCast(0x20 + i);
                ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(color) }));
            }
        }
    };

    var tint: u8 = 1;
    var last: u8 = 0x29;
    var window: TestWindow = try .init(testing.allocator, testing.io, Feed, .{ .tint = &tint, .last = &last }, .{ .has_damage = true, .size = .{ .w = 50, .h = 100 } });
    defer window.deinit();
    try window.frame();
    window.core.scene.damage.clear();
    // The body runs in the frame of the scroll and paints the page again,
    // where only the last row, out of sight, changed.
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 25, .y = 30 }, .delta = .{ .y = 15 } } });
    last = 0x30;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.segments_painted);
    try testing.expectEqualSlices(PixelRect, &.{.{ .x = 0, .y = 0, .w = 50, .h = 60 }}, window.core.scene.damage.rects());
}
