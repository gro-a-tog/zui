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
const assert = std.lang.assert;
const Io = std.Io;
const accessibility = @import("accessibility.zig");
const animation = @import("animation.zig");
const backend = @import("backend.zig");
const cascade = @import("css/cascade.zig");
const classes = @import("css/classes.zig");
const desktop = @import("desktop.zig");
const element_rect = @import("element_rect.zig");
const element_state = @import("element_state.zig");
const scroll = @import("scroll.zig");
const scrollbar = @import("scrollbar.zig");
const text_selection = @import("selection.zig");
const autoscroll = @import("autoscroll.zig");
const view_transition = @import("view_transition.zig");
const geometry = @import("geometry.zig");
const hud = @import("hud/root.zig");
const image = @import("image.zig");
const inherit = @import("inherit.zig");
const input = @import("input.zig");
const Keyboard = @import("Keyboard.zig");
const layout = @import("layout.zig");
const measured_list = @import("measured_list.zig");
const Layer = @import("overlay/Layer.zig");
const tooltip = @import("overlay/tooltip.zig");
const Pointer = @import("Pointer.zig");
const query = @import("css/query.zig");
const Runs = @import("inspect/Runs.zig");
const Session = @import("inspect/Session.zig");
const css_values = @import("css/values.zig");
const fonts = @import("css/fonts.zig");
const Scene = @import("scene.zig").Scene;
const stale_views = @import("debug/stale.zig");
const FilterElement = @import("style/paint.zig").FilterElement;
const paintSegment = @import("scene.zig").paint;
const moveClip = @import("scene.zig").moveClip;
const readyHost = @import("scene.zig").readyHost;
const dropLifts = @import("scene.zig").dropLifts;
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
const trace = @import("trace.zig");
const Ui = @import("Ui.zig");
const video = @import("video.zig");
const view = @import("view.zig");
const visibility = @import("visibility.zig");
const windowing = @import("windowing.zig");
const Mat4 = @import("space.zig").Mat4;
const Self = @This();
const Rows = std.MultiArrayList(view.Record);

/// Takes a view's key as its own hash, where `std.hash_map.AutoContext`
/// hashes it again with Wyhash: `Tape.hashKey` made every key with
/// `std.hash.int`, so its bits are mixed already. A body that runs looks up
/// each view it mounts, and the second hash cost a frame of the grid that
/// changes one cell 1,900 instructions.
const KeyContext = struct {
    pub fn hash(_: KeyContext, key: Tape.Key) u64 {
        return @backingInt(key);
    }

    pub fn eql(_: KeyContext, a: Tape.Key, b: Tape.Key) bool {
        return a == b;
    }
};

gpa: Allocator,
io: Io,
views: Rows = .empty,
/// Rows whose view was destroyed. It always has room for every row, so that
/// destroying a view cannot fail.
free_views: std.ArrayList(u32) = .empty,
by_key: std.hash_map.Custom(Tape.Key, u32, KeyContext, std.hash_map.default_max_load_percentage) = .empty,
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
/// Why each view's body last ran, which a debug build keeps here and any
/// other only in an inspector's session.
runs: Runs.InWindow = Runs.in_window,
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
/// The chord a key press is part of, the bodies that watch keystrokes,
/// the keyboard's layout, and the rest of what Keyboard.zig keeps.
keyboard: Keyboard = .{},
/// The modifier keys held, as the platform last reported them or the last
/// key showed them.
modifiers: input.Mods = .{},
/// Where a body asked the focus to go, which it goes once the event pass
/// that ran the body ends.
focus_request: ?focus.Request = null,
/// The window's view transition, from the first `Ui.startViewTransition`
/// on, which `view_transition.zig` moves. Null in a window that starts
/// none, which pays nothing for it.
transition: ?*view_transition.Transition = null,
/// A move of the focus that the bodies which asked to hear of it have not
/// heard of yet.
focus_change: ?focus.Change = null,
/// The states of the whole window that some body asked about since a
/// change of them last found no body that asked, which a change of them
/// looks through every view for.
window_watches: view.Watches = .{},
/// Where a worker posts the wake that `Ui.invalidator` hands it.
wake: ?*input.Wake,
/// What zui keeps for each text field, by its element's key.
text_fields: field.Store = .empty,
/// What zui keeps for each list of rows of different heights.
lists: measured_list.Store = .empty,
/// The values the bodies keep with `Ui.elementState` and `Ui.keyedState`.
element_states: element_state.Store = .empty,
/// The rectangles the bodies read with `Ui.elementRect`.
element_rects: element_rect.Store = .empty,
/// The scrollbars that show, and the colors the containers ask of theirs.
scrollbars: scrollbar.Store = .empty,
/// Where an autoscroll under a drag stands.
autoscrolling: autoscroll.State = .{},
/// The scroll containers that move by themselves, and what a sheet asks of
/// scrolling.
scrolling: scroll.Store = .empty,
/// What `update` does once paint has placed every view, beyond the frame
/// it always makes.
after_paint: AfterPaint = .{},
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
/// The looks of the components, such as a slider, that bodies offered the
/// window (`css.Look.offer`), which its sheet is read with, and whether a
/// body offered one since the window opened. Such a body declares the
/// fields of its plain look under no sheet and none of them under one, so
/// `setSheet` runs every body when the window gains its first sheet or
/// loses its last.
component_looks: cascade.Look.Taken = .{},
/// The sheet read at run time that styles the window, and what the cascade
/// keeps for it, or null for none.
styles: ?*cascade.Styles = null,
/// What the font of the window's text measures for each pixel of its size,
/// which a sheet's `cap` and `lh` take, read from the text system when the
/// window first has a sheet, or null before.
font_proportions: ?css_values.Proportions = null,
/// What the user asked of every program, which a sheet's media queries
/// read: the app's choice over what the desktop said.
preferences: query.Preferences = .{},
/// What the desktop said the user asked, as `setDesktopPreferences` last
/// set it.
desktop_preferences: query.Preferences = .{},
/// What the app chose over the desktop's preferences, as `setPreferences`
/// last set it.
chosen_preferences: query.Preferences.Choice = .{},
/// What the window's bodies asked of the desktop since the app last handed
/// it over, and the answer whose event pass is under way.
exchange: desktop.Exchange = .empty,
/// The outcomes of compile-time classes' `@media` rules that bodies picked
/// with `query.pick`, each of which runs its body again when the window
/// crosses one of its conditions. A record a later run or a destroyed view
/// left stale takes the next pick.
picked: std.ArrayList(Picked) = .empty,
/// The window's place on the desktop: its state, its displays, and what
/// its bodies asked of the platform, as `windowing` keeps them.
shell: windowing.Status = .{},

/// By view, as an index into `views`: the spare tape that keeps what the
/// view's tape held while its body runs again, which only a view that an
/// event pass reached has, and whether the next render may keep it.
spares: std.ArrayList(Spare) = .empty,
/// The views whose bodies an event pass asked to run and which ran since
/// `render` began, in the order they began, each before the views under
/// it. `reserveView` gives it room for each pass of `render` for every
/// row, so that the start of a body cannot fail.
kept: std.ArrayList(Kept) = .empty,
/// How many views of `spares` may keep their tape at their next render,
/// which every render reads, so that a frame no event pass asked for pays
/// one test of it.
keep_marks: u32 = 0,
/// Whether the last `render` gave a view back the tape it kept.
has_kept: bool = false,
/// What the stale-view check keeps, which only a build that has it has.
stale_check: stale_views.State = .{},
/// The text a person selected outside a field, and what the selection
/// keeps to find it again. `selection.zig` makes it on its first use and
/// says why, and `after_paint.is_selection_made` tells that it is made.
selection: text_selection.State = undefined,

/// The root view is always row 0.
pub const root = 0;

/// The key of the root view, which no slot mounts.
pub const root_key: Tape.Key = @fromBackingInt(1);

/// An outcome of a compile-time class's `@media` rules that a body picked:
/// the view, its key and its `renders` when it picked, the class's
/// conditions, and which of them held.
pub const Picked = struct {
    view: u32,
    key: Tape.Key,
    renders: u32,
    conditions: []const classes.Queried.Condition,
    holds: usize,
};

/// What one frame did.
pub const FrameStats = struct {
    /// Views whose body ran.
    views_rendered: u32 = 0,
    /// Tapes laid out. A view that is measured and then given another size
    /// counts twice.
    layouts: u32 = 0,
    /// Elements those layouts placed, each as often as its tape was laid
    /// out.
    elements_laid_out: u32 = 0,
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
    /// The actions the window knows, which `Ui.knownActions` lists and a
    /// command palette shows. The window keeps the slice.
    actions: []const input.Known = &input.actions.known,
    /// How long the first keystrokes of a chord wait for the next before
    /// they go on as typed.
    chord_timeout: Io.Duration = Keyboard.default_timeout,
    /// The queue that the owner of the window drains and hands to `wake`.
    /// A body asks for an `Invalidator` only when the window has one.
    wake: ?*input.Wake = null,
    /// Whether each frame works out its damage, the device pixels that
    /// changed. A window whose renderer draws only the damage always does,
    /// and one whose renderer draws all of every frame need not.
    has_damage: bool = false,
    /// A sheet in CSS that styles the window's elements at run time, over
    /// what each declares, as `setSheet` sets one. The window keeps a copy.
    /// An error in it fails nothing: it is read as `setSheet` reads one,
    /// and `sheetDiagnostics` says what was dropped.
    sheet: ?[]const u8 = null,
    /// What the app chooses over the desktop's preferences, every one of
    /// them, or null to follow the desktop's. `setPreferences` chooses some.
    preferences: ?query.Preferences = null,
    /// The filter elements a `filter` names with `url(#id)`, as a page
    /// declares its `<filter>` elements once. The window keeps the slice,
    /// so it lives as long as the window.
    filters: []const FilterElement = &.{},
};

/// Creates a window whose root view is a `Root`. The first frame runs its
/// body. The app keeps whatever `props` points at alive until `deinit`.
pub fn init(gpa: Allocator, io: Io, comptime Root: type, props: Root.Props, options: Options) cascade.Styles.Error!Self {
    var core: Self = .{
        .gpa = gpa,
        .io = io,
        .renderRootFn = view.Root(Root).render,
        .keymap = options.keymap,
        .keyboard = .{ .known = options.actions, .timeout = options.chord_timeout },
        .wake = options.wake,
    };
    errdefer core.deinit();
    try accessibility.setWindowName(&core, options.title);
    core.scene.viewport = options.size;
    core.scene.scale = options.scale;
    core.scene.background = options.background;
    core.scene.has_damage = options.has_damage;
    core.scene.filters = options.filters;
    if (options.preferences) |chosen| core.chosen_preferences = .all(chosen);
    core.preferences = core.chosen_preferences.over(core.desktop_preferences);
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
    core.component_looks.deinit(gpa);
    if (core.transition) |transition| transition.destroy(gpa);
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
    for (core.spares.items) |spare| {
        const tape = spare.tape orelse continue;
        tape.deinit(gpa);
        gpa.destroy(tape);
    }
    core.spares.deinit(gpa);
    core.kept.deinit(gpa);
    core.pointer.deinit(gpa);
    for (core.scratch.items) |*tape| tape.deinit(gpa);
    core.scratch.deinit(gpa);
    core.keyboard.deinit(gpa);
    core.overlays.deinit(gpa);
    core.text_fields.deinit(gpa);
    core.lists.deinit(gpa);
    core.element_states.deinit(gpa);
    core.element_rects.deinit(gpa);
    text_selection.deinit(core);
    core.scrollbars.deinit(gpa);
    core.scrolling.deinit(gpa);
    core.timers.deinit(gpa);
    core.text_input.deinit(gpa);
    core.accessible.deinit(gpa);
    core.picked.deinit(gpa);
    core.exchange.deinit(gpa);
    core.shell.deinit(gpa);
    if (stale_views.is_compiled) core.stale_check.deinit(gpa);
    if (comptime Runs.is_hooked) core.runs.deinit(gpa);
    core.* = undefined;
}

/// Marks view `index` to run in the next frame. A run starts at the root and
/// reaches a view through the bodies that mount it, so every view above it
/// is marked as well.
pub fn invalidate(core: *Self, index: u32) void {
    if (stale_views.is_compiled) stale_views.noteMark(core, index);
    if (comptime Runs.is_hooked) core.runs.noteMarked(core, index);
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
    if (!core.views.items(.watches)[index].hasAny(what)) return;
    // The record of why the body runs says that a state it watched did.
    if (comptime Runs.is_hooked) core.runs.cause = .watched;
    defer if (comptime Runs.is_hooked) {
        core.runs.cause = .invalidated;
    };
    core.invalidate(index);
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
        moveClip(&core.scene, views.items(.segment)[index], clip, placed);
        core.is_stale = true;
    }
    core.wakeWatching(views.items(.key)[index], .{ .scroll = true });
    // A container that asks for no bar pays this test, and no call.
    if (entry.scrollbar != .none) scrollbar.show(core, index, clip);
    if (core.styles) |styles| styles.noteScroll(core);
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
    // A nested view that placed a `fixed` element against the window lays
    // out again, whatever space its slot gives it, and so do the views on
    // the way to it, whose layout reaches it.
    const views = core.views.slice();
    for (views.items(.tape), 0..) |*tape, index| {
        // A row with no view has an empty tape.
        const positions = tape.positionScratch() orelse continue;
        if (positions.viewport == null or tape.nodes.len == 0) continue;
        var at: u32 = @intCast(index);
        while (!views.items(.dirty)[at].layout) : (at = views.items(.parent)[at]) {
            views.items(.dirty)[at].layout = true;
            if (at == root) break;
        }
    }
    if (scene.has_damage) scene.damageAll();
    core.is_stale = true;
    if (core.styles) |styles| styles.noteEnvironment(core);
    core.followPicked();
}

/// Lays out every view again with no body, as a new scale does, and forgets
/// the lines each tape shaped, for a text system that now shapes text
/// otherwise: one with a new text scale, or whose fonts may find other
/// faces.
fn relayoutText(core: *Self) void {
    for (core.views.items(.dirty)) |*marks| {
        marks.layout = true;
        marks.has_content = false;
        marks.has_measured = false;
    }
    for (core.views.items(.tape)) |*tape| tape.forgetLines();
    if (core.scene.has_damage) core.scene.damageAll();
    core.is_stale = true;
}

/// Chooses preferences over the desktop's, which a sheet's media queries
/// read: each that `choice` holds, while a null one follows the desktop.
/// An empty choice follows the desktop in every one.
pub fn setPreferences(core: *Self, choice: query.Preferences.Choice) void {
    core.chosen_preferences = choice;
    core.followPreferences();
}

/// Gives the window the preferences the desktop says the user asked of
/// every program. Those the app chose stay as it chose them.
pub fn setDesktopPreferences(core: *Self, preferences: query.Preferences) void {
    core.desktop_preferences = preferences;
    core.followPreferences();
}

/// Restyles with no body what a query whose preference changed reaches,
/// and marks to run the views whose bodies read the preferences.
fn followPreferences(core: *Self) void {
    const preferences = core.chosen_preferences.over(core.desktop_preferences);
    if (std.meta.eql(core.preferences, preferences)) return;
    core.preferences = preferences;
    if (core.styles) |styles| {
        styles.noteEnvironment(core);
        // The focused field's caret and selection read a sheet's
        // `caret-color` and `accent-color` when they show.
        if (styles.rules.has_control_colors) field.blinkCaret(core);
    }
    core.followPicked();
    const views = core.views.slice();
    for (views.items(.watches), views.items(.key), 0..) |watches, key, i| {
        const index: u32 = @intCast(i);
        if (!watches.window) continue;
        // A row whose view is gone keeps what its last view watched.
        if (core.by_key.get(key) == index) core.invalidate(index);
    }
}

/// What a media query reads of the window: its size, its scale and the
/// user's preferences.
pub fn environment(core: *const Self) query.Environment {
    return .{ .width = core.scene.viewport.w, .height = core.scene.viewport.h, .scale = core.scene.scale, .preferences = core.preferences };
}

/// Notes that the body of view `index`, which is rendering, picked the
/// outcome `holds` of `conditions`, so that a crossing of one of them runs
/// it again. A pick of the same class in the same run notes nothing more.
pub fn notePicked(core: *Self, index: u32, conditions: []const classes.Queried.Condition, holds: usize) Allocator.Error!void {
    const views = core.views.slice();
    const record: Picked = .{ .view = index, .key = views.items(.key)[index], .renders = views.items(.renders)[index], .conditions = conditions, .holds = holds };
    var stale: ?usize = null;
    for (core.picked.items, 0..) |*picked, i| {
        if (picked.view == index and picked.key == record.key and picked.renders == record.renders and picked.conditions.ptr == conditions.ptr) return;
        if (stale == null and !core.isPickedLive(picked.*)) stale = i;
    }
    if (stale) |i| core.picked.items[i] = record else try core.picked.append(core.gpa, record);
}

/// Whether the view that picked `picked` stands and has not run since.
fn isPickedLive(core: *const Self, picked: Picked) bool {
    const index = core.by_key.get(picked.key) orelse return false;
    return index == picked.view and core.views.items(.renders)[index] == picked.renders;
}

/// Marks to run each view whose pick the window's environment changed.
fn followPicked(core: *Self) void {
    if (core.picked.items.len == 0) return;
    const now = core.environment();
    for (core.picked.items) |*picked| {
        if (!core.isPickedLive(picked.*)) continue;
        const holds = query.outcome.holdsOf(picked.conditions, now);
        if (holds == picked.holds) continue;
        picked.holds = holds;
        core.invalidate(picked.view);
    }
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
    return core.updateMarked(system, {});
}

/// As `update`, and marks the end of the bodies, of layout and of paint on
/// `stages`, a pointer to a `hud.Stages` that the frame overlay began, or
/// on nothing when it is `{}`, which compiles every mark out. What follows
/// paint is compose's, until the caller marks it.
///
/// In a build with the stale-view check, a frame that ran a body ends with
/// the check, as `updateChecked` says.
pub const updateMarked = if (stale_views.is_compiled) updateChecked else updateScene;

/// `updateMarked` as every build has it.
fn updateScene(core: *Self, system: anytype, stages: anytype) @TypeOf(system.*).Error!bool {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "update" });
    defer zone.end();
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
        try core.render();
        markStage(stages, .declare);
        if (core.has_kept) {
            if (core.keepScene(patched)) |is_changed| return is_changed;
        }
    }
    core.is_stale = true;
    if (core.frame == 1) trace.mark("body");
    markStage(stages, .declare);
    try core.layoutRoot(system);
    if (core.frame == 1) trace.mark("layout");
    if (core.overlays.is_active) {
        @branchHint(.unlikely);
        try Layer.sync(core);
    }
    markStage(stages, .layout);
    try core.paint(system);
    if (core.frame == 1) trace.mark("paint");
    markStage(stages, .paint);
    // A virtual list that paint found taller, or scrolled while it
    // rendered, declares the rows it shows now. Should it still lack rows,
    // the next frame tries again.
    if (@as(u8, @bitCast(core.after_paint)) != 0) {
        try core.finishPaint(system, stages);
    } else if (core.views.items(.dirty)[root].render) {
        try core.paintAgain(system, stages);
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

/// `updateMarked`, and then, after a frame that ran a body, the stale-view
/// check of `debug/stale.zig`, which runs every body that the frame skipped.
fn updateChecked(core: *Self, system: anytype, stages: anytype) @TypeOf(system.*).Error!bool {
    const is_changed = try core.updateScene(system, stages);
    if (core.stats.views_rendered != 0) stale_views.afterFrame(core);
    return is_changed;
}

/// Measures with the text stack each font a restyle met that `cap` or `lh`
/// measure (`cascade.Styles.Fonts`), and restyles every view with them,
/// which runs no body. Out of line, as it happens once for each font.
noinline fn measureFonts(core: *Self, system: anytype) Allocator.Error!void {
    const styles = core.styles.?;
    styles.fonts.is_wanting = false;
    for (styles.fonts.list.items) |*entry| {
        if (entry.is_measured) continue;
        entry.proportions = proportionsOf(system, core.gpa, entry.font);
        entry.is_measured = true;
    }
    try styles.restyleAll(core);
}

/// Marks the end of `stage` on `stages`, as `updateMarked` takes them.
inline fn markStage(stages: anytype, stage: hud.Stages.Stage) void {
    if (@TypeOf(stages) != void) stages.mark(stage);
}

/// What `update` does after paint for a window that asks for more than a
/// frame, each bit for one feature, so that a window that asks for none
/// pays one test for all of them.
pub const AfterPaint = bitpack struct(u8) {
    /// A body read where an element stands, which `element_rect.check`
    /// finds again.
    has_rects: bool = false,
    /// A scrollbar shows, which `scrollbar.place` draws.
    has_bars: bool = false,
    /// Text is selected or a gesture that selects waits, which
    /// `selection.finish` takes to the highlight.
    has_selection: bool = false,
    /// `selection` is made. While it is, each frame looks here for what
    /// to do after paint and finds nothing.
    is_selection_made: bool = false,
    /// A view transition is under way, which `view_transition.afterPaint`
    /// marks the named elements for.
    has_transition: bool = false,
    /// A view asked to hear of the motions of an element, which
    /// `animation.keepTelling` asks a frame for while any is under way.
    has_hearing: bool = false,
    /// A sheet makes a scroll container snap, which `scroll.resnap` keeps
    /// on a snap position after a layout and after a scroll that told
    /// nothing of itself.
    has_snaps: bool = false,
    unused: u1 = 0,
};

/// The end of `update`'s paint for a window that asks for more, as
/// `AfterPaint` says: a view whose body read where an element stands that
/// moved reads it again, in the same frame, and the scrollbars that show
/// take their places. Should the element move again, the next frame tries
/// again. Out of line, so that a frame of a window that asks for none
/// stays as it was.
noinline fn finishPaint(core: *Self, system: anytype, stages: anytype) @TypeOf(system.*).Error!void {
    if (core.after_paint.has_rects) _ = element_rect.check(core);
    if (core.views.items(.dirty)[root].render) {
        try core.paintAgain(system, stages);
        if (core.after_paint.has_rects) _ = element_rect.check(core);
    }
    if (core.after_paint.has_hearing) try animation.keepTelling(core);
    if (core.after_paint.has_transition) {
        // The marks of a transition are painted in the frame that puts
        // them, so that no frame shows an element and its picture both.
        if (try view_transition.afterPaint(core)) try core.paint(system);
        try view_transition.attach(core);
    }
    if (core.after_paint.has_snaps) scroll.resnap(core, core.stats.layouts != 0);
    if (core.after_paint.has_bars) try scrollbar.place(core);
    if (core.after_paint.has_selection) try text_selection.finish(core, system);
}

/// Runs the bodies that paint marked, and lays out and paints again,
/// marking each stage on `stages` as `updateMarked` does.
fn paintAgain(core: *Self, system: anytype, stages: anytype) @TypeOf(system.*).Error!void {
    try core.render();
    markStage(stages, .declare);
    _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
    if (core.overlays.is_active) try Layer.sync(core);
    markStage(stages, .layout);
    try core.paint(system);
    markStage(stages, .paint);
}

/// Lays out the root view in the window, then what the sheet's container
/// queries restyle once layout knows the size of each query container, and
/// then what the transitions of a size to a keyword start once layout knows
/// the keyword's size. A frame whose root is laid out, such as a scroll,
/// returns at the test `layoutView` would make first, so it pays nothing for
/// a sheet.
fn layoutRoot(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "layout" });
    defer zone.end();
    const views = core.views.slice();
    const width = core.scene.viewport.w;
    const height = core.scene.viewport.h;
    if (isLaidOut(&views, root, width, height)) return;
    _ = try core.layoutView(system, &views, root, width, height);
    if (core.styles != null) try core.requery(system);
    if (core.scene.animations.measures != 0) try core.remeasure(system);
}

/// Starts the transitions of a size to a keyword that wait for the size
/// layout found, and lays out again, so that the frame shows where each
/// starts. Out of line, so that a frame with none pays only the check
/// before the call.
noinline fn remeasure(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    if (!animation.measure(core)) return;
    _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
}

/// Measures the fonts that a restyle met where `cap` or `lh` measure them,
/// and then restyles what the sheet's container queries reach, laying out
/// again after each, the queries at most three times over. Out of line, so
/// that a window with no sheet pays only the check before the call.
noinline fn requery(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    const styles = core.styles.?;
    // The restyle styled such an element with the window's font, so the
    // frame lays out again with the element's own.
    if (styles.fonts.is_wanting) {
        try core.measureFonts(system);
        _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
    }
    for (0..3) |_| {
        if (!try styles.requery(core)) break;
        _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
    }
    if (styles.rules.sets.contains(.line_clamp)) try core.settleClamps(system);
}

/// Lays out again each view in which a block's `line-clamp` left a text
/// another height than layout gave it, which happens where layout sized
/// the text before it placed the texts before it, whose rows the clamp
/// counts first. The second layout finds them where the first left them.
fn settleClamps(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    var is_settled = true;
    for (core.views.items(.tape), 0..) |*tape, row| {
        if (try text_element.isClampSettled(system, core.gpa, tape, core.scene.scale, core.frame)) continue;
        inherit.markLayout(core, @intCast(row));
        is_settled = false;
    }
    if (!is_settled) _ = try core.layoutView(system, &core.views.slice(), root, core.scene.viewport.w, core.scene.viewport.h);
}

/// Whether a view has work to do or the scene is behind the views, which is
/// whether `update` has more to do than report what looks rewrote.
fn hasWork(core: *const Self) bool {
    const marks = core.views.items(.dirty)[root];
    return marks.render or marks.layout or core.repaint.items.len != 0 or core.is_stale;
}

/// Whether the next `update` may change the scene, which is whether the
/// window needs a frame. A view that an event pass ran may declare what it
/// declared before, and then the frame changes nothing.
pub fn needsFrame(core: *const Self) bool {
    return core.hasWork() or core.pending.records_patched != 0;
}

/// Ends an `update` whose bodies all declared what they declared before
/// and in which nothing else changed, and returns whether looks rewrote
/// records, or returns null when the frame has more to do. Looks that
/// rewrote records of a window that works out its damage, `patched` of
/// them, leave the damage to compose. Out of line, so that a frame that
/// kept no tape pays one test for it.
noinline fn keepScene(core: *Self, patched: u32) ?bool {
    core.has_kept = false;
    // `is_stale` is still as the events and the last frame left it.
    if (patched != 0 or core.hasWork()) return null;
    core.takePending();
    return core.stats.records_patched != 0;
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
        // `no_record`, which an element keeps whose record a plane or what
        // its view hands holds, is past them all, as in `looks.apply`, and
        // `looks.applyHeld` damaged where such a record shows.
        if (target.record >= records) continue;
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
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "render" });
    defer zone.end();
    // A move of the focus that no event brought, as when the last frame
    // forgot a focused element, reaches the bodies that asked to hear of it
    // before they render. Such a move marked them, so a frame that renders
    // nothing has none.
    if (core.focus_change != null) try focus.settle(core);
    // A body that asks the keymap reads the focus path from here, since its
    // own tape is half built while it runs.
    try Keyboard.notePath(core);
    // A frame that failed may have left the entries of the bodies it ran.
    core.kept.clearRetainingCapacity();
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
        // A list that came back and found its row moved runs its view again.
        if (core.lists.states.count() != 0) measured_list.sweep(core);
        if (!core.views.items(.dirty)[root].render) break;
    }
    const animations = &core.scene.animations;
    if (animations.declared.items.len != 0 or animations.entries.count() != 0) try animation.takeDeclared(core, false);
    if (core.kept.items.len != 0 or core.keep_marks != 0) core.keepUnchanged();
    if (core.element_states.entries.count() != 0) element_state.sweep(core);
    // A debug build keeps why each body ran, and any other only while an
    // inspector looks, which scans for itself.
    if (comptime Runs.is_hooked) core.runs.scan(core);
}

/// How many times `render` runs the bodies at most.
const render_passes = 3;

/// What a view keeps to tell whether its body declared what it declared
/// before.
const Spare = struct {
    /// What the view's tape held while its body runs, which `allowKeep`
    /// makes once an event pass reaches the view.
    tape: ?*Tape = null,
    /// Whether the next render of the view keeps what its tape holds.
    is_marked: bool = false,
};

/// A view whose tape `Tape.keepInto` kept as its body began to run.
const Kept = struct {
    view: u32,
    /// The view's `renders` then. A view whose body ran again in the same
    /// frame no longer keeps what it held.
    renders: u32,
    /// Its marks before its body ran.
    marks: view.Dirty,
};

/// Lets the next render of view `index` keep what its tape holds, so that
/// a render that declares the same draws nothing: makes the view's spare
/// tape, and gives it room for what the tape holds. An event pass calls it
/// for the views it runs, whose next render often declares the same. A
/// render for any other reason, which new props mostly start, declares as
/// it did. With no memory for the spare, the view keeps nothing, as
/// `shrinkAndFree` of std/array_list.zig keeps its capacity when it has
/// none to shrink into.
pub fn allowKeep(core: *Self, index: u32) void {
    const spare = &core.spares.items[index];
    if (spare.is_marked) return;
    const tape = core.tapeOf(index);
    if (tape.nodes.len == 0) return;
    const kept = spare.tape orelse made: {
        const made = core.gpa.create(Tape) catch return;
        made.* = .empty;
        spare.tape = made;
        break :made made;
    };
    tape.reserveSpare(kept, core.gpa) catch return;
    spare.is_marked = true;
    core.keep_marks += 1;
}

/// Readies the tape of view `index` for its body, which `allowKeep` may
/// have let keep what the tape holds: so when the tape is laid out as the
/// window shows it. Out of line, so that a render no event pass asked for
/// pays the test of `keep_marks` alone.
noinline fn turnKeeping(core: *Self, index: u32, tape: *Tape) void {
    const spare = &core.spares.items[index];
    if (!spare.is_marked) return tape.clearRetainingCapacity();
    spare.is_marked = false;
    core.keep_marks -= 1;
    const marks = core.views.items(.dirty)[index];
    if (marks.layout or tape.nodes.len == 0) return tape.clearRetainingCapacity();
    if (!tape.keepInto(spare.tape.?)) return;
    core.kept.appendAssumeCapacity(.{ .view = index, .renders = core.views.items(.renders)[index], .marks = marks });
}

/// Gives each view whose tape `turnKeeping` kept, and whose body declared
/// what it declared before, the tape it had, with its layout and its
/// records, so that the frame lays out, paints and draws nothing for it.
/// A view under which another lays out again lays out too, since its size
/// may follow. It runs after the sheet and the transitions wrote into the
/// tapes, and from the last entry, so that each view comes after the views
/// under it.
fn keepUnchanged(core: *Self) void {
    defer core.kept.clearRetainingCapacity();
    const dirty = core.views.items(.dirty);
    const renders = core.views.items(.renders);
    var i = core.kept.items.len;
    while (i > 0) {
        i -= 1;
        const entry = core.kept.items[i];
        if (renders[entry.view] != entry.renders or !core.isUnchanged(entry.view)) continue;
        core.tapeOf(entry.view).restore(core.spares.items[entry.view].tape.?);
        const marks = &dirty[entry.view];
        marks.layout = false;
        marks.has_content = entry.marks.has_content;
        marks.has_measured = entry.marks.has_measured;
        core.has_kept = true;
    }
    // A view that an event pass reached and that no render reached, such
    // as one that went, keeps nothing.
    if (core.keep_marks != 0) {
        for (core.spares.items) |*spare| spare.is_marked = false;
        core.keep_marks = 0;
    }
}

/// Whether view `index`, whose tape `turnKeeping` kept, shows what it
/// showed before: the render declared the same, no view it mounts lays out
/// again, and it has no text field and reports no caret.
fn isUnchanged(core: *const Self, index: u32) bool {
    const tape = &core.views.items(.tape)[index];
    if (!tape.eqlKept(core.spares.items[index].tape.?)) return false;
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
/// so it must not be called from a body that renders. In a window that
/// has declared a component with a look of its own, such as a slider, the
/// first sheet of a window that had none and the end of its last also
/// mark every body to run, and the next frame draws the component as a
/// window started so does (`css.Look`).
///
/// The sheet is read as CSS Syntax Level 3 reads one, since a sheet may be
/// newer than zui or hold a mistake: a declaration whose property zui does
/// not know or whose value it cannot read is dropped alone, a rule whose
/// selector is invalid and an at-rule zui does not know are dropped whole,
/// the end of the sheet closes what it cuts off, and everything else
/// styles the window. So only memory fails. `diagnostics` is given every
/// error with what it dropped, as `sheetDiagnostics` returns them.
pub fn setSheet(core: *Self, source: ?[]const u8, diagnostics: ?*cascade.Diagnostics) cascade.Styles.Error!void {
    try cascade.Styles.setSheet(core, source, diagnostics);
}

/// The errors of the window's sheet, each with what it dropped and where,
/// and the window's copy of the sheet they are in: nothing for a sheet
/// with no error and for no sheet. They stay until the window takes
/// another sheet or is closed. Once a body has declared a component with
/// a look of its own, the text holds the look after the program's own.
pub fn sheetDiagnostics(core: *const Self) cascade.Diagnostics {
    const styles = core.styles orelse return .{};
    return styles.rules.sheet.diagnose();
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
/// Inline, as LLVM inlines it into `Ui.run` while it holds no call: with
/// the call to `turnKeeping`, it stayed out of line, which cost a frame of
/// the benchmark's table past 199 instructions and one of its one-cell grid
/// 38, as `zig build bench-check` counted them.
pub inline fn beginRender(core: *Self, index: u32) *Tape {
    core.views.items(.renders)[index] +%= 1;
    core.stats.views_rendered += 1;
    const tape = core.tapeOf(index);
    if (core.keep_marks != 0) core.turnKeeping(index, tape) else tape.clearRetainingCapacity();
    // The rectangles are those of the elements that are about to go, which
    // is so even when the body fails halfway.
    core.views.items(.dirty)[index].layout = true;
    core.views.items(.watches)[index] = .{};
    return tape;
}

/// Starts a run of a body in an event pass and returns the scratch tape it
/// declares into, emptied. `depth` is how many bodies are running around it.
pub fn beginEvent(core: *Self, depth: u32) Allocator.Error!*Tape {
    if (comptime Runs.is_hooked) if (core.delivery) |delivery| core.runs.noteDelivery(delivery);
    if (depth == core.scratch.items.len) try core.scratch.append(core.gpa, .empty);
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
        core.by_key.rehash();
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
}

/// Marks a view whose first element declares a percent limit or margin as
/// taking its slot's size along the axis that percent is of, so that it
/// lays out again when its slot's size changes there. A percent margin is
/// of the width on every side, as CSS resolves it.
fn markFractions(dirty: *view.Dirty, first: *const Tape.RareLayout) void {
    const margin = first.margin;
    if (first.min_width == .percent or first.max_width == .percent or margin.top == .percent or
        margin.right == .percent or margin.bottom == .percent or margin.left == .percent) dirty.takes_width = true;
    if (first.min_height == .percent or first.max_height == .percent) dirty.takes_height = true;
}

/// The context `layout.run` hands back with each leaf it sizes: the rows,
/// which do not move during layout, the tape being laid out, and the text
/// system, a `System`, that sizes the tape's texts.
///
/// With `standing_in`, a slot of the tape may have a `display` of
/// `contents`, and the view it mounts is sized as `standIn` has it.
fn Leaf(comptime System: type, comptime standing_in: bool) type {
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
                .slot => if (standing_in and isStandIn(leaf.tape, @backingInt(node)))
                    core.viewSizeFilling(leaf.system, leaf.views, payload, width)
                else
                    core.viewSize(leaf.system, leaf.views, payload, width),
                .text => text_element.measure(leaf.system, core.gpa, leaf.tape, payload, core.scene.scale, core.frame, width),
            };
        }

        /// Where each node of the tape keeps how far its corner stood from
        /// the device pixel layout put it on, as `layout.run` asks a
        /// context for them.
        pub fn corners(leaf: @This()) System.Error![]text.LineCache.Corner {
            try leaf.tape.ensureCorners(leaf.core.gpa);
            return leaf.tape.layout_scratch.?.corners.items;
        }

        /// Where `node` keeps its corner, as a context that wraps this one
        /// asks for a text's, once layout has asked for `corners`.
        pub fn corner(leaf: @This(), node: Tape.Node) *text.LineCache.Corner {
            return &leaf.tape.layout_scratch.?.corners.items[@backingInt(node)];
        }

        /// The size of a text with each row cut in the room the floats of
        /// `around` leave beside it, as `layout.run` asks a context for it,
        /// or null where the text cuts its rows at one width.
        pub fn sizeAround(leaf: @This(), node: Tape.Node, width: f32, around: []const layout.FloatArea) System.Error!?geometry.Size {
            const n = @backingInt(node);
            if (leaf.kinds[n] != .text) return null;
            return text_element.measureAround(leaf.system, leaf.core.gpa, leaf.tape, leaf.payloads[n], n, leaf.core.scene.scale, leaf.core.frame, width, around);
        }

        /// Where the baselines of a text, or of the view a slot mounts, lie
        /// at a content box `width` wide, as `layout.run` asks a context
        /// for them.
        pub fn baseline(leaf: @This(), node: Tape.Node, width: f32) ?layout.Baselines {
            const n = @backingInt(node);
            return switch (leaf.kinds[n]) {
                .text => text_element.baselines(leaf.system, leaf.tape, leaf.payloads[n], leaf.core.scene.scale, leaf.core.frame, width),
                .slot => leaf.viewBaselines(leaf.payloads[n], width),
                .box, .icon => null,
            };
        }

        /// The baselines of view `index` in a slot whose content box is
        /// `width` wide, from where its last layout put its elements, as
        /// css-align-3 section 9.1 takes those of a box from its content.
        /// Null when that layout was at another width, so that the view's
        /// bottom edge is its baseline.
        fn viewBaselines(leaf: @This(), index: u32, width: f32) ?layout.Baselines {
            const views = leaf.views;
            const marks = views.items(.dirty)[index];
            if (marks.layout or (marks.takes_width and views.items(.space)[index].width != width)) return null;
            const tape = &views.items(.tape)[index];
            const nodes = tape.nodes.slice();
            const inner: @This() = .{
                .core = leaf.core,
                .system = leaf.system,
                .views = views,
                .tape = tape,
                .kinds = nodes.items(.kind),
                .payloads = nodes.items(.payload),
            };
            return layout.laidOutBaselines(tape, inner);
        }

        /// What a `fixed` element of the view is placed against, as
        /// src/layout/position.zig asks a context for it: the window's
        /// size for a view mounted in another, and null for the root,
        /// whose space is the window's.
        pub fn viewport(leaf: @This()) ?geometry.Size {
            if (leaf.tape == &leaf.views.items(.tape)[root]) return null;
            return leaf.core.scene.viewport;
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
/// the view. Nothing runs for a view that `isLaidOut`. A tape with a
/// rare layout record is readied first by `prepareRareLayoutView`.
///
/// A second body with the code of this one, made generic over the leaf
/// that `layoutStandingIn` uses, cost a frame of the benchmark's table that
/// scrolls past its rows 206 instructions more, as `zig build bench-check`
/// counted them, so `layoutStandingIn` repeats it.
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
    if (tape.rare_layouts.items.len != 0) {
        @branchHint(.unlikely);
        if (prepareRareLayoutView(views, index)) return core.layoutStandingIn(system, views, index, width, height);
    }
    const nodes = tape.nodes.slice();
    const leaf: Leaf(System, false) = .{
        .core = core,
        .system = system,
        .views = views,
        .tape = tape,
        .kinds = nodes.items(.kind),
        .payloads = nodes.items(.payload),
    };
    const size = try layout.run(System.Error, tape, .{ .width = width, .height = height, .scale = core.scene.scale }, leaf, Leaf(System, false).size);
    marks.layout = false;
    views.items(.space)[index] = .{ .width = width, .height = height };
    views.items(.size)[index] = size;
    core.stats.layouts += 1;
    core.stats.elements_laid_out += @intCast(nodes.len);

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

/// Readies view `index`, whose tape declares a rare layout record, for its
/// layout, and returns whether a slot of its tape has a `display` of
/// `contents`, which `standIn` readied. A root whose flexbox grows or
/// shrinks it takes the height of the space it lays out in, as the one item
/// of its slot's column (`layout.run` sizes it so), and so lays out again
/// when that height changes, and one with a percent limit or margin lays
/// out again when the size that percent is of changes, as `markFractions`
/// marks it. The marks last until the view renders again. Out of line, so
/// that a view with no rare layout record pays one test for all of it.
noinline fn prepareRareLayoutView(views: *const Rows.Slice, index: u32) bool {
    const tape = &views.items(.tape)[index];
    const rare_layouts = tape.rare_layouts.items;
    if (rare_layouts[0].node == 0) {
        const dirty = &views.items(.dirty)[index];
        if (rare_layouts[0].flex.grow > 0 or rare_layouts[0].flex.shrink > 0) dirty.takes_height = true;
        markFractions(dirty, &rare_layouts[0]);
    }
    return standIn(views, tape);
}

/// The rest of `layoutView` for a view with a slot whose `display` is
/// `contents`: the view mounted in such a slot is sized and laid out as
/// `Filling` has it. Out of line, and through a leaf of a type of its own,
/// so that the passes that `layoutView` runs keep the one caller that LLVM
/// inlines them into.
noinline fn layoutStandingIn(core: *Self, system: anytype, noalias views: *const Rows.Slice, index: u32, width: f32, height: f32) @TypeOf(system.*).Error!geometry.Size {
    const System = @TypeOf(system.*);
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    const leaf: Leaf(System, true) = .{
        .core = core,
        .system = system,
        .views = views,
        .tape = tape,
        .kinds = nodes.items(.kind),
        .payloads = nodes.items(.payload),
    };
    const size = try layout.run(System.Error, tape, .{ .width = width, .height = height, .scale = core.scene.scale }, leaf, Leaf(System, true).size);
    views.items(.dirty)[index].layout = false;
    views.items(.space)[index] = .{ .width = width, .height = height };
    views.items(.size)[index] = size;
    core.stats.layouts += 1;
    core.stats.elements_laid_out += @intCast(nodes.len);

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
        if (isStandIn(tape, slot)) {
            _ = try core.layoutFilling(system, views, child, child_width, child_height);
        } else {
            _ = try core.layoutView(system, views, child, child_width, child_height);
        }
    }
    return size;
}

/// Gives each slot of `tape` whose `display` is `contents` what the first
/// element of the view it mounts declares of its size and its place among
/// its siblings: its width, its height, its margins and its flexbox, with
/// no padding, no border and nothing painted. css-display-3 section 2.5
/// has such a slot make no box, and puts its contents in its place, so the
/// view's first element stands in the slot's parent's layout as the slot.
/// The view then fills the slot, as `Filling` lays it out, and lays out
/// again whenever the slot's size changes. Returns whether there was such
/// a slot.
///
/// A body declares the slot again each time its parent runs, and a sheet
/// may restyle it, so this runs before each layout of the parent.
///
/// A leaf whose width grows gives its parent none of its content, where the
/// element in the slot's place gives its parent its content as the least it
/// can be. So a slot whose element's width grows takes a width that fits
/// its content and grows as the element would: by its weight from a basis
/// of nothing along a row, as `grow` is along a direction, and stretched
/// across a column, as `grow` is across one.
fn standIn(views: *const Rows.Slice, tape: *Tape) bool {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    var found = false;
    for (tape.rare_layouts.items) |*record| {
        if (record.display != .contents or kinds[record.node] != .slot) continue;
        found = true;
        const slot = record.node;
        const child = nodes.items(.payload)[slot];
        const view_tape = &views.items(.tape)[child];
        if (view_tape.nodes.len == 0) continue;
        const first = view_tape.nodes.items(.layout)[0];
        const layouts = &nodes.items(.layout)[slot];
        layouts.width = first.width;
        layouts.height = first.height;
        layouts.padding = .{};
        layouts.scroll = .none;
        nodes.items(.paint)[slot] = .{ .background = .transparent, .border_color = .transparent, .border_widths = .{}, .radius = .{} };
        const own: ?*const Tape.RareLayout = if (view_tape.rare_layouts.items.len != 0 and view_tape.rare_layouts.items[0].node == 0) &view_tape.rare_layouts.items[0] else null;
        var stand: Tape.RareLayout = if (own) |element| element.* else .{ .node = 0 };
        stand.node = slot;
        stand.display = .contents;
        // The element's lengths name a place in its own tape. The slot's
        // place, when it has one, takes what they hold, and a slot with
        // none, which this cannot give one, takes no sums.
        stand.lengths = record.lengths;
        if (record.lengths != Tape.RareLayout.none) {
            const lengths = if (own) |element| view_tape.lengthsOf(element) else null;
            tape.layout_scratch.?.lengths.items[record.lengths] = if (lengths) |held| held.* else .{};
        } else stand.has_padding_share = false;
        if (first.width == .grow) growStandIn(nodes.items(.layout)[nodes.items(.parent)[slot]].direction, layouts, &stand);
        record.* = stand;
        const marks = &views.items(.dirty)[child];
        marks.takes_width = true;
        marks.takes_height = true;
    }
    return found;
}

/// Gives a slot that stands in for an element whose width grows, in a
/// parent that lays its children out along `direction`, a width that fits
/// its content and the flexbox that makes it grow as `grow` does: along a
/// row, unless the element declares a flexbox of its own that grows it,
/// and across a column, unless it declares where it goes across.
fn growStandIn(direction: @FieldType(Tape.Layout, "direction"), layouts: *Tape.Layout, stand: *Tape.RareLayout) void {
    const weight = layouts.width.grow;
    layouts.width = .auto;
    switch (direction) {
        .row => if (stand.flex.grow == 0 and stand.flex.basis == .auto) {
            stand.flex = .{ .grow = weight, .basis = .{ .fixed = 0 } };
        },
        .column => if (stand.align_self == .auto) {
            stand.align_self = .stretch;
        },
    }
}

/// Whether slot `slot` of `tape` has a `display` of `contents`.
fn isStandIn(tape: *const Tape, slot: u32) bool {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, slot, orderRareLayout) orelse return false;
    return tape.rare_layouts.items[found].display == .contents;
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

/// The first element of a view whose slot's `display` is `contents`, which
/// fills the slot while the view lays out: the slot took what the element
/// declares of its size and its place, as `standIn` gave it, so the element
/// grows both ways, with no margin and no limit of its own. `begin` keeps
/// what the element declared, and `end` puts it back.
const Filling = struct {
    layout: Tape.Layout,
    flexbox: ?Tape.RareLayout,

    fn begin(tape: *Tape) Filling {
        const first = &tape.nodes.items(.layout)[0];
        const rare_layouts = tape.rare_layouts.items;
        const record: ?*Tape.RareLayout = if (rare_layouts.len != 0 and rare_layouts[0].node == 0) &rare_layouts[0] else null;
        const kept: Filling = .{ .layout = first.*, .flexbox = if (record) |found| found.* else null };
        first.width = .fill;
        first.height = .fill;
        if (record) |found| found.* = .{ .node = 0, .display = found.display, .reverse = found.reverse, .wrap = found.wrap, .line_gap = found.line_gap, .align_content = found.align_content, .contain = found.contain };
        return kept;
    }

    fn end(kept: Filling, tape: *Tape) void {
        tape.nodes.items(.layout)[0] = kept.layout;
        if (kept.flexbox) |record| tape.rare_layouts.items[0] = record;
    }
};

/// `viewSize` for view `index`, whose slot's `display` is `contents`, as
/// `Filling` lays it out. It keeps no size of its own past the layout's,
/// so that `viewSize` keeps the one caller that LLVM inlines it into.
fn viewSizeFilling(core: *Self, system: anytype, noalias views: *const Rows.Slice, index: u32, width: ?f32) @TypeOf(system.*).Error!geometry.Size {
    const unbounded = std.math.inf(f32);
    return core.layoutFilling(system, views, index, width orelse unbounded, unbounded);
}

/// `layoutView` for view `index`, whose slot's `display` is `contents`, as
/// `Filling` lays it out.
fn layoutFilling(core: *Self, system: anytype, noalias views: *const Rows.Slice, index: u32, width: f32, height: f32) @TypeOf(system.*).Error!geometry.Size {
    const tape = &views.items(.tape)[index];
    if (tape.nodes.len == 0) return core.layoutView(system, views, index, width, height);
    const kept: Filling = .begin(tape);
    defer kept.end(tape);
    return core.layoutView(system, views, index, width, height);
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
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "paint" });
    defer zone.end();
    try field.place(core, system);
    // A frame that only scrolled lists no view, and pays no test for what
    // a paint leaves to do, such as the views `paintInherited` paints.
    if (core.repaint.items.len == 0) {
        if (system.atlas.generation != core.atlas_generation) try core.repaintText(system);
        return;
    }
    const views = core.views.slice();
    const segments = views.items(.segment);
    for (core.repaint.items) |index| {
        const marks = &views.items(.dirty)[index];
        // A view listed by a frame that failed may have been destroyed since.
        if (!marks.paint) continue;
        if (core.scene.has_damage) core.keepDrawn(segments[index]);
        try paintSegment(&core.scene, core.gpa, system, core.frame, &views.items(.tape)[index], segments[index], segments);
        if (core.scene.has_damage) try core.notePainted(segments[index]);
        if (@as(u8, @bitCast(core.scene.images.wants)) != 0) try core.tendImages(system, index);
        marks.paint = false;
        core.stats.segments_painted += 1;
        if (core.scene.is_lift_changed) try core.handUp(system, index);
        core.checkLists(index);
    }
    core.repaint.clearRetainingCapacity();
    if (core.scene.hiding.changed.items.len != 0) return core.paintInherited(system);
    if (system.atlas.generation != core.atlas_generation) try core.repaintText(system);
}

/// Paints again each view whose slot hands it another visibility than at
/// its last paint, as `visibility` says, which may change what it hands
/// the views it mounts in turn.
noinline fn paintInherited(core: *Self, system: anytype) @TypeOf(system.*).Error!void {
    @branchHint(.unlikely);
    try visibility.markChanged(core);
    return core.paint(system);
}

/// Paints again the view around view `index`, whose paint changed what it
/// hands that view, so that it places the positioned elements and stacking
/// contexts it was handed among its own, and so on up while each paint
/// changes what its view hands. A view painted later in the frame is
/// painted here instead.
noinline fn handUp(core: *Self, system: anytype, index: u32) @TypeOf(system.*).Error!void {
    @branchHint(.cold);
    const views = core.views.slice();
    const segments = views.items(.segment);
    var at = index;
    while (core.scene.is_lift_changed) {
        core.scene.is_lift_changed = false;
        const parent = views.items(.parent)[at];
        // The root's parent is itself, and the root hands nothing on.
        if (parent == at) return;
        const tape = &views.items(.tape)[parent];
        try readyHost(core.gpa, tape);
        if (core.scene.has_damage) core.keepDrawn(segments[parent]);
        try paintSegment(&core.scene, core.gpa, system, core.frame, tape, segments[parent], segments);
        if (core.scene.has_damage) try core.notePainted(segments[parent]);
        views.items(.dirty)[parent].paint = false;
        core.stats.segments_painted += 1;
        at = parent;
    }
}

/// Marks view `index` to run when a virtual list of its tape, as paint just
/// measured it, lacks some of the rows it shows: the list grew taller, or
/// its body scrolled it, after the body chose the rows. A list of rows of
/// different heights first takes in what paint measured of them.
fn checkLists(core: *Self, index: u32) void {
    for (core.views.items(.tape)[index].clips.items) |clip| {
        const list = clip.list orelse continue;
        if (list.row_height == 0) return measured_list.settleAll(core, index);
        if (!list.covers(clip.offset.y, clip.rect.h)) return core.invalidate(index);
    }
}

/// Does what the picture store asks after the paint of view `index`, as
/// `image.Store.Wants` says: lets go of the keyed pictures that no view
/// draws, once they took more than the budget, and makes room in the atlas
/// for a picture that found none. Every body of the frame ran, so each
/// tape holds what its view draws now.
noinline fn tendImages(core: *Self, system: anytype, index: u32) @TypeOf(system.*).Error!void {
    @branchHint(.cold);
    const store = &core.scene.images;
    if (store.wants.is_over_budget) {
        core.nameImages();
        try store.forgetUnnamed(core.gpa, &system.atlas);
    }
    if (store.wants.is_starved) try core.makeRoomForImages(system, index);
}

/// Gives back the room in the atlas of every picture that no view draws, and
/// paints view `index` again, after its paint found no room for a picture.
/// A picture that still finds none draws nothing, which is logged once.
fn makeRoomForImages(core: *Self, system: anytype, index: u32) @TypeOf(system.*).Error!void {
    const store = &core.scene.images;
    store.wants.is_starved = false;
    core.nameImages();
    store.evictUnnamed(&system.atlas);
    const segments = core.views.items(.segment);
    if (core.scene.has_damage) core.keepDrawn(segments[index]);
    try paintSegment(&core.scene, core.gpa, system, core.frame, core.tapeOf(index), segments[index], segments);
    if (core.scene.has_damage) try core.notePainted(segments[index]);
    core.stats.segments_painted += 1;
    if (!store.wants.is_starved) return;
    store.wants.is_starved = false;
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

/// Moves each animated picture whose frame has shown for its time on to
/// its next frame, as `image.Store.step` does, which runs no body and
/// paints nothing: the frame's texels go to `atlas`, and the frame the
/// window then draws shows them. It stays out of line, so that the frame
/// timers of a window with no such picture are the code they were.
noinline fn stepPictures(core: *Self, atlas: *const text.Atlas) Allocator.Error!void {
    try core.scene.images.step(core.gpa, atlas, &core.scene, core.now);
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

    if (comptime Runs.is_hooked) try core.runs.reserve(gpa, core.views.len + 1);
    try core.views.ensureUnusedCapacity(gpa, 1);
    try core.handed.ensureUnusedCapacity(gpa, 1);
    try core.free_views.ensureTotalCapacity(gpa, core.views.len + 1);
    try core.spares.ensureUnusedCapacity(gpa, 1);
    try core.kept.ensureTotalCapacity(gpa, render_passes * (core.views.len + 1));
    try core.scene.segments.ensureUnusedCapacity(gpa, 1);
    try core.scene.drawn.ensureUnusedCapacity(gpa, 1);
    const index: u32 = @intCast(core.views.addOneAssumeCapacity());
    core.handed.appendAssumeCapacity(.{});
    core.spares.appendAssumeCapacity(.{});
    const views = core.views.slice();
    views.items(.tape)[index] = .empty;
    views.items(.children)[index] = .empty;
    views.items(.retired)[index] = null;
    views.items(.segment)[index] = @intCast(core.scene.segments.items.len);
    views.items(.dirty)[index] = .{};
    core.scene.segments.appendAssumeCapacity(.{});
    core.scene.drawn.appendAssumeCapacity(.{});
    return index;
}

fn commitView(core: *Self, index: u32, header: *align(view.max_align) view.Header, key: Tape.Key, parent: u32, slot: u32) void {
    if (stale_views.is_compiled) stale_views.forget(core, index);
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
    if (core.lists.states.count() != 0) measured_list.retire(core, index);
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
    // The next view in this row starts with no offsets.
    tape.last_clips.clearRetainingCapacity();
    views.items(.dirty)[index] = .{};
    const segment = &core.scene.segments.items[views.items(.segment)[index]];
    segment.records.clearRetainingCapacity();
    segment.children.clearRetainingCapacity();
    segment.clips.clearRetainingCapacity();
    segment.generation +%= 1;
    // Its parent's body unmounted it, so the parent paints again and places
    // nothing of what it handed.
    dropLifts(&core.scene, views.items(.segment)[index]);
    if (core.scene.hiding.isInheriting()) visibility.forget(&core.scene.hiding, views.items(.segment)[index]);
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

/// What `font` measures on `system`, a pointer to a `text.System`, for
/// each pixel of its size, read at a size of 100 pixels, or null when the
/// text stack cannot match the font, which leaves a sheet's `cap`, `ch`
/// and `lh` to wait as they did.
fn proportionsOf(system: anytype, gpa: Allocator, font: text.Font) ?css_values.Proportions {
    const metrics = system.fontMetrics(gpa, font, 100) catch return null;
    const cap_height = system.capHeight(gpa, font, 100) catch return null;
    const zero_advance = system.zeroAdvance(gpa, font, 100) catch return null;
    // The metrics come at the text scale, and the proportions are the
    // font's own.
    const size = 100 * system.text_scale;
    return .{
        .cap_height = cap_height / size,
        .zero_advance = zero_advance / size,
        .ascent = metrics.ascent / size,
        .descent = metrics.descent / size,
        .line_gap = metrics.line_gap / size,
    };
}

/// Tells `system` each family list, `@font-face`, list of features and
/// name of `@font-feature-values` that the sheet of `core` names, and
/// returns whether it learned something, after which a window lays out its
/// text again. A text stack learns them in memory only, so a sheet's fonts
/// fail it no other way.
///
/// An `@font-face` inside a group rule is offered only while the rule's
/// condition holds (css-conditional-3 §2): one inside a `@supports` that
/// does not hold is never given, and one inside a `@media` is given while
/// the query holds for the window as it is now and taken back while it
/// does not. `has_gated_faces` of `system` then says that the sheet has
/// such a face, so that the window tells its fonts again when its size,
/// scale or preferences change. The flag goes through the system and the
/// result stays one bool, as it was before the flag: a flag in the window
/// and a result of two cost the benchmark's scroll scenes an instruction
/// in a frame that tells no font (`.audit/probes/unicode-range/variants.txt`).
fn tellFonts(system: anytype, gpa: Allocator, core: *const Self) Allocator.Error!bool {
    const styles = core.styles orelse {
        system.has_gated_faces = false;
        return false;
    };
    const sheet = &styles.rules.sheet;
    const gates = &styles.rules.gates;
    var found: fonts.Found = .init(gpa);
    defer found.deinit();
    try fonts.find(sheet, &found);
    var has_learned = false;
    var has_gated = false;
    for (found.lists.items) |list| {
        if (try system.addFamily(gpa, list.family, list.entries)) has_learned = true;
    }
    // The media gates as the window is now, evaluated here and for the
    // first gated face alone, since the styles evaluate theirs at a frame.
    var media_open: []bool = &.{};
    defer gpa.free(media_open);
    for (found.rules.items, found.places.items) |rule, place| {
        var is_offered = try cascade.Rules.isSupported(gpa, sheet, place);
        var gate = if (gates.of_rule.len == 0) query.Gates.none else gates.of_rule[place];
        if (is_offered and gate != query.Gates.none) {
            has_gated = true;
            if (media_open.len == 0) {
                media_open = try gpa.alloc(bool, gates.gates.len);
                @memset(media_open, false);
                _ = gates.evaluateMedia(core.environment(), media_open);
            }
            // A container gate asks an element, which a face has none of.
            while (gate != query.Gates.none) : (gate = gates.gates[gate].parent) {
                if (gates.gates[gate].kind == .media and !media_open[gate]) is_offered = false;
            }
        }
        const has_changed = if (is_offered) try system.addFaceRule(gpa, rule) else try system.withdrawFaceRule(gpa, rule);
        if (has_changed) has_learned = true;
    }
    for (found.feature_lists.items) |listed| {
        if (try system.addFeatures(gpa, listed.list, listed.entries)) has_learned = true;
    }
    for (found.feature_values.items) |values| {
        if (try system.addFeatureValues(gpa, values)) has_learned = true;
    }
    system.has_gated_faces = has_gated;
    return has_learned;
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
        /// How many calls of `frame` drew nothing, because every view that
        /// ran declared what it declared before and no look changed. A
        /// window that `needsFrame` may still draw nothing, and an app that
        /// counts the frames it drew counts a call that leaves this as it
        /// was. Counted where a frame draws nothing, so that a frame that
        /// draws pays nothing for it.
        undrawn_frames: u64 = 0,
        /// The frame overlay, once it was first shown, on a window whose
        /// renderer presents to a screen. A window whose renderer presents
        /// nothing compiles it out, and so do the benchmark's.
        hud: if (has_hud) ?*hud.Overlay else void = if (has_hud) null else {},

        const Provider = backend.AccessibilityProvider(Backend);

        /// Whether the window can show the frame overlay: its renderer
        /// presents to a screen, as `backend.takePresent` asks.
        const has_hud = std.meta.hasFn(Backend.Renderer, "takePresent");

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
            trace.mark("core");
            var system: text.System(Backend.Text) = try .init(gpa, io, text_options);
            errdefer system.deinit(gpa);
            trace.mark("text-init");
            system.setTextScale(core.preferences.text_scale);
            if (core.styles != null) {
                core.font_proportions = proportionsOf(&system, gpa, .{});
                _ = try tellFonts(&system, gpa, &core);
            }
            var provider: Provider = if (AccessibilityContext == void)
                try .init(gpa, io, options.wake)
            else
                try .init(gpa, io, contexts.accessibility, options.wake);
            errdefer provider.deinit();
            trace.mark("provider");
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
            // The core allocated through the overlay's counter to its end.
            if (has_hud) if (window.hud) |overlay| overlay.destroy();
            window.* = undefined;
        }

        /// Shows the frame overlay over the window's top right corner, or
        /// hides it, from the next frame on, which runs no body. The first
        /// show makes it, and from then on the window allocates through its
        /// counter. On a window that cannot show it, this does nothing.
        pub fn setOverlay(window: *@This(), is_shown: bool) Allocator.Error!void {
            if (!has_hud) return;
            const overlay = window.hud orelse made: {
                if (!is_shown) return;
                const made = try hud.Overlay.create(&window.core);
                window.hud = made;
                break :made made;
            };
            overlay.setShown(&window.core, is_shown);
        }

        /// Whether the frame overlay shows.
        pub fn isOverlayShown(window: *const @This()) bool {
            if (!has_hud) return false;
            const overlay = window.hud orelse return false;
            return overlay.is_shown;
        }

        /// Says that app state changed. The next frame runs the root's body,
        /// and from there every view whose props hash differently than the
        /// last time it ran.
        pub fn invalidate(window: *@This()) void {
            window.core.invalidate(root);
        }

        /// Styles the window from `source`, a sheet in CSS, from the next
        /// frame on, as `Options.sheet` does, or from no sheet when it is
        /// null. The next frame restyles every view and runs no body, but
        /// in a window that has declared a component with a look of its
        /// own, when it had no sheet or now has none, as the core's
        /// `setSheet` says. An
        /// error in the sheet drops what CSS drops for it and fails
        /// nothing, and `diagnostics` is given each one, as the core's
        /// `setSheet` says. Only memory fails.
        pub fn setSheet(window: *@This(), source: ?[]const u8, diagnostics: ?*cascade.Diagnostics) cascade.Styles.Error!void {
            if (source != null and window.core.font_proportions == null) window.core.font_proportions = proportionsOf(&window.text, window.core.gpa, .{});
            try window.core.setSheet(source, diagnostics);
            if (try tellFonts(&window.text, window.core.gpa, &window.core)) window.core.relayoutText();
        }

        /// Offers and takes back the faces of the sheet's `@font-face`
        /// rules inside `@media`, as the window's new size, scale or
        /// preferences make their queries hold, and lays out every text
        /// again with no body when a face came or went. A sheet with no
        /// such face does nothing here. Running out of memory leaves the
        /// faces as they were until the next change.
        fn followFontGates(window: *@This()) void {
            if (!window.text.has_gated_faces) return;
            const has_learned = tellFonts(&window.text, window.core.gpa, &window.core) catch return;
            if (has_learned) window.core.relayoutText();
        }

        /// Gives the window's text a font file the app holds, whose faces a
        /// `font-family` may then name by the family each says, as a
        /// sheet's `@font-face` with a `url` of its name may. The window
        /// keeps no copy, so `file.bytes` outlives it. The next frame lays
        /// out every text again and runs no body. Returns whether the text
        /// stack takes files, and fails when it reads no face in the file.
        pub fn addFontFile(window: *@This(), file: text.File) !bool {
            if (!try window.text.addFile(window.core.gpa, file)) return false;
            window.core.relayoutText();
            return true;
        }

        /// Gives the window the languages its reader reads, the one read
        /// best first, as a program takes them from its settings or from
        /// the desktop's locale with `text.Language.listOf`. A text that
        /// says no language of its own draws its Han in the forms of the
        /// first of them that asks for some, and else of the process's
        /// locale. When that changes, the next frame lays out every text
        /// again and runs no body.
        pub fn setLanguages(window: *@This(), languages: []const text.Language) void {
            if (window.text.setLanguages(window.core.gpa, languages)) window.core.relayoutText();
        }

        /// Appends the name of each family a `font-family` of this window
        /// may name: the bundled Inter, the app's files and the installed
        /// families, or none when the text stack lists none. The names are
        /// the text stack's until the next call.
        pub fn familyNames(window: *@This(), out: *std.ArrayList([]const u8)) !void {
            try window.text.familyNames(window.core.gpa, out);
        }

        /// Gives the window a new size in logical pixels and a new scale,
        /// and the renderer the same size in device pixels. The next frame
        /// draws at that size.
        pub fn resize(window: *@This(), size: geometry.Size, scale: f32) !void {
            try window.renderer.resize(deviceSize(size, scale));
            window.core.setViewport(size, scale);
            window.followFontGates();
        }

        /// Chooses preferences over the desktop's, such as a dark color
        /// scheme, which a sheet's media queries read. A null field of
        /// `choice` follows the desktop's.
        pub fn setPreferences(window: *@This(), choice: query.Preferences.Choice) void {
            window.core.setPreferences(choice);
            window.followTextScale();
            window.followFontGates();
        }

        /// Gives the window the preferences the desktop says the user asked
        /// of every program, as an app's loop hears them. The next frame
        /// restyles what a sheet's query of a changed one reaches, and runs
        /// only the bodies that read them with `Ui.preferences`.
        pub fn setDesktopPreferences(window: *@This(), preferences: query.Preferences) void {
            window.core.setDesktopPreferences(preferences);
            window.followTextScale();
            window.followFontGates();
        }

        /// Gives the text system the text scale of the preferences, and
        /// lays out every text again at it with no body when it changed.
        fn followTextScale(window: *@This()) void {
            const scale = window.core.preferences.text_scale;
            if (window.text.text_scale == scale) return;
            window.text.setTextScale(scale);
            window.core.relayoutText();
        }

        /// Runs the view that asked what `answered` answers in an event
        /// pass, where `Ui.wasWoken` is true and `Ui.fileChosen` returns the
        /// answer, and marks it to render, as a wake does. An answer for a
        /// view that is gone does nothing. The answer is the caller's, and
        /// a body that keeps what it says copies it.
        pub fn answer(window: *@This(), answered: *const desktop.Answered) !void {
            const core = &window.core;
            const index = core.by_key.get(answered.view) orelse return;
            core.exchange.answer = answered;
            defer core.exchange.answer = null;
            try event_pass.run(core, index, .{ .wake = index });
        }

        /// Takes one event that a platform reported for this window. An app
        /// hands over every event, and calls `frame` when the platform says
        /// it is ready for one.
        pub fn dispatch(window: *@This(), event: input.Event) !void {
            if (has_hud and try window.dispatchHud(event)) return;
            const core = &window.core;
            const press = core.keyboard.takePress();
            switch (event) {
                .resize => |to| try window.resize(to.size, to.scale),
                .pointer_move => |to| {
                    core.keyboard.is_pointer_hidden = false;
                    if (core.scene.has_scroller) try scrollbar.move(core, to) else try Pointer.move(core, to);
                    try tooltip.follow(core, event);
                },
                .pointer_leave => {
                    if (core.scene.has_scroller) try scrollbar.leave(core) else try Pointer.leave(core);
                    // Fingers that scrolled when the pointer left lift
                    // where the window does not hear it.
                    if (scroll.isPanning(core)) scroll.endPan(core);
                    try tooltip.follow(core, event);
                },
                .pointer_button => |button| {
                    core.keyboard.is_pointer_hidden = false;
                    if (button.pressed) {
                        // A press stops a flick that coasts.
                        if (scroll.isMoving(core)) scroll.pressed(core);
                        if (core.overlays.open.items.len == 0 or !try Layer.pressOutside(core, button.position)) {
                            if (!core.scene.has_scroller or !scrollbar.press(core, button.position, button.button)) try Pointer.press(core, button.position, button.button);
                        }
                    } else {
                        if (!core.scene.has_scroller or !try scrollbar.release(core, button.position, button.button)) try Pointer.release(core, button.position, button.button);
                    }
                    try tooltip.follow(core, event);
                },
                // A scroll that tells no more than how far goes straight
                // to the pointer, and pays for no test of what a scroll may
                // tell: a test here cost a frame of the benchmark's scroll
                // scenes 45 instructions, as `bench/compare.py` counted
                // them. A motion it interrupts and a container it leaves
                // between two snap positions find out by themselves, at the
                // next frame.
                .scroll => |scrolled| try Pointer.scroll(core, scrolled.position, scrolled.delta),
                .scroll_from => |scrolled| try scroll.hear(core, scrolled),
                .key => |key| if (key.pressed) {
                    try Keyboard.keyDown(core, key.keystroke, key.repeat);
                    try tooltip.follow(core, event);
                } else try focus.keyUp(core, key.keystroke),
                .modifiers => |mods| focus.setModifiers(core, mods),
                .keyboard_layout => |layout_now| try Keyboard.setLayout(core, layout_now),
                .text => |committed| try Keyboard.commitText(core, committed, press),
                .commit => |committed| {
                    try TextInput.commit(core, committed);
                    Keyboard.noteTyping(core);
                },
                .preedit => |preedit| try TextInput.setPreedit(core, preedit),
                .paste => |pasted| try TextInput.paste(core, pasted),
                .focus => |is_focused| focus.setWindowFocused(core, is_focused),
                .state => |state| windowing.setState(core, state),
                .displays => |on| windowing.setWindowDisplays(core, on),
                .drag_over => |over| try Pointer.dragOver(core, over.position, over.offer),
                .drag_leave => try Pointer.dragLeave(core),
                .drop => |dropped| try Pointer.drop(core, dropped),
                .frame_ready, .close_requested, .presented => {},
            }
        }

        /// Hands the frame overlay what it reads of `event`: the time of an
        /// input, and when a frame reached the screen. Returns whether
        /// `event` was a press of `hud.toggle`, which shows or hides the
        /// overlay and which no view hears.
        fn dispatchHud(window: *@This(), event: input.Event) Allocator.Error!bool {
            switch (event) {
                .key => |key| if (std.meta.eql(key.keystroke, hud.toggle)) {
                    if (key.pressed and !key.repeat) try window.setOverlay(!window.isOverlayShown());
                    return true;
                },
                .presented => |presented| if (window.hud) |overlay| overlay.notePresented(presented),
                else => {},
            }
            const overlay = window.hud orelse return false;
            if (overlay.is_shown and hud.Overlay.isInput(event)) overlay.noteInput(.now(window.core.io, .awake));
            return false;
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

        /// Sets how many bytes of decoded pictures the window keeps of
        /// those that bodies hand over with `image.Source.keyed`, which is
        /// `image.Store.default_budget` until this is called. A picture
        /// that a view draws stays whatever its size, and one that no view
        /// draws stays while the keyed pictures fit, the one drawn last
        /// longest, so that a picture scrolled out and back soon shows at
        /// once. A budget of 0 keeps only the pictures that views draw.
        /// Lets go of what no longer fits now, or, while the window waits
        /// for a frame, in that frame, once the views that wait for a
        /// picture that arrived have run.
        pub fn setImageBudget(window: *@This(), bytes: usize) Allocator.Error!void {
            const core = &window.core;
            core.scene.images.setBudget(bytes);
            if (!core.scene.images.wants.is_over_budget or core.needsFrame()) return;
            core.nameImages();
            try core.scene.images.forgetUnnamed(core.gpa, &window.text.atlas);
        }

        /// Sets the window's clock to `now`, a reading of the awake clock,
        /// runs the views whose timers are due by then, and shows or hides
        /// the focused field's caret as its blink says, which runs no body.
        pub fn runTimers(window: *@This(), now: Io.Timestamp) !void {
            try timer.runDue(&window.core, now);
            try Keyboard.runDue(&window.core, now);
            window.core.scene.animations.now = now;
            field.blinkCaret(&window.core);
            if (window.core.after_paint.has_bars) scrollbar.tick(&window.core);
            if (window.core.pointer.held != null or window.core.autoscrolling.last != null) try autoscroll.step(&window.core);
        }

        /// Runs the views that asked to run at the next frame, and moves
        /// the plane of each transition under way to where it is on the
        /// clock `runTimers` reads, and the custom properties a sheet's
        /// transition moves, which runs no body. An app calls this when the
        /// platform takes a frame, before `frame`.
        pub fn runFrameTimers(window: *@This()) !void {
            try timer.runFrame(&window.core);
            try animation.step(&window.core);
            if (scroll.isMoving(&window.core)) {
                @branchHint(.unlikely);
                scroll.step(&window.core);
            }
            if (window.core.styles) |styles| try styles.stepCustomMotions(&window.core);
            if (window.core.scene.images.playing.items.len != 0) {
                @branchHint(.unlikely);
                try window.core.stepPictures(&window.text.atlas);
            }
            if (window.core.scene.videos.entries.items.len != 0) {
                @branchHint(.unlikely);
                window.core.scene.videos.step(&window.core.scene, window.core.now);
                if (window.core.scene.videos.clocks.items.len != 0) video.controls.tickClocks(&window.core);
                windowing.followVideos(&window.core);
            }
        }

        /// When the first timer that has a time comes due, the waiting
        /// keystrokes of a chord go on, a scrollbar starts to fade, the
        /// focused field's caret next shows or hides, or an animated
        /// picture that shows moves on to its next frame, on the clock
        /// `runTimers` reads. An app sleeps no longer than this.
        pub fn nextDeadline(window: *const @This()) ?Io.Timestamp {
            const due = earlier(timer.nextDeadline(&window.core), window.core.keyboard.nextDeadline());
            const marks = earlier(earlier(due, scrollbar.nextFade(&window.core)), field.nextBlink(&window.core));
            const pictures = earlier(marks, window.core.scene.images.nextDue(window.core.now));
            if (window.core.scene.videos.entries.items.len == 0) return pictures;
            return earlier(pictures, window.core.scene.videos.nextDue(window.core.now));
        }

        fn earlier(a: ?Io.Timestamp, b: ?Io.Timestamp) ?Io.Timestamp {
            const first = a orelse return b;
            const second = b orelse return a;
            return if (first.nanoseconds <= second.nanoseconds) first else second;
        }

        /// Takes another keymap, which the window keeps, as it keeps the
        /// one `Options.keymap` gave. A chord that waits is dropped.
        pub fn setKeymap(window: *@This(), keymap: []const input.Binding) void {
            window.core.keymap = keymap;
            window.core.keyboard.dropWaiting();
        }

        /// Whether typing into a text field hid the pointer, which shows
        /// again when it moves. An app tells the platform, as it tells it
        /// the pointer's shape.
        pub fn isPointerHidden(window: *const @This()) bool {
            return window.core.keyboard.is_pointer_hidden;
        }

        /// Whether a view waits for the next frame, or a transition is
        /// under way, a scrollbar fades, a drag may autoscroll or a scroll
        /// container moves by itself, and moves at it.
        pub fn hasFrameTimers(window: *@This()) bool {
            const moves_customs = if (window.core.styles) |styles| styles.isMovingCustoms(window.core.scene.animations.now) else false;
            return timer.hasFrame(&window.core) or animation.isRunning(&window.core.scene.animations) or moves_customs or scrollbar.isFading(&window.core) or autoscroll.isPending(&window.core) or scroll.isMoving(&window.core);
        }

        /// Whether the next `frame` may have anything to draw, or anything
        /// to tell a tool that reads the window or to hear from it. An app
        /// asks the platform for a frame only while this holds. A view that
        /// an event pass ran may declare what it declared before, and then
        /// the frame draws nothing, which `undrawn_frames` counts.
        pub fn needsFrame(window: *const @This()) bool {
            if (speaks and window.providerWaits()) return true;
            if (has_hud) if (window.hud) |overlay| if (overlay.is_dirty) return true;
            return window.core.needsFrame() or window.core.scene.images.hasMoved(&window.core.scene) or window.core.scene.videos.has_moved;
        }

        /// Brings the scene up to date and draws it. A frame with nothing
        /// marked does nothing and draws nothing. While a tool reads the
        /// window, the frame first runs the actions it asked for, and ends
        /// by telling it what changed.
        pub fn frame(window: *@This()) !void {
            if (has_hud) if (window.hud) |overlay| if (overlay.is_shown or overlay.is_dirty) return window.frameWith(overlay);
            return window.frameWith({});
        }

        /// The frame `frame` draws, measured by `overlay` and with its
        /// panel over it, or with neither when `overlay` is `{}`, which
        /// compiles both out. Inline, so that a frame with no overlay is
        /// the frame it was before the overlay.
        inline fn frameWith(window: *@This(), overlay: anytype) !void {
            const zone = trace.Zone.begin(.{ .src = @src(), .name = "frame" });
            defer zone.end();
            const core = &window.core;
            const has_overlay = @TypeOf(overlay) != void;
            if (has_overlay) overlay.begin(hud.Overlay.gpuNanosecondsOf(&window.renderer));
            if (comptime countsUploads(Backend.Renderer)) window.records_uploaded = 0;
            if (speaks) try window.readProvider();
            const is_changed = try core.updateMarked(&window.text, if (has_overlay) &overlay.stages else {});
            // A panel whose numbers changed draws over a scene that did not,
            // and so does an animated picture's next frame, whose texels
            // wait in the scene's uploads.
            if (!is_changed and !(has_overlay and overlay.is_dirty) and !core.scene.images.hasMoved(&core.scene) and !core.scene.videos.has_moved) {
                window.undrawn_frames += 1;
                if (speaks) try window.updateProvider();
                return;
            }
            if (has_overlay) {
                if (is_changed) {
                    overlay.stages.mark(.compose);
                    overlay.measure(core);
                }
                try overlay.compose(core, &window.text);
            }
            window.renderer.draw(&core.scene) catch |err| {
                core.is_stale = true;
                return err;
            };
            if (has_overlay) overlay.noteDrawn(.now(core.io, .awake));
            if (comptime countsUploads(Backend.Renderer)) window.records_uploaded = @intCast(window.renderer.stats.records_uploaded);
            if (comptime countsUploads(Backend.Renderer)) trace.plot("frame.records_uploaded", window.records_uploaded);
            trace.plotFields("frame", core.stats);
            trace.plot("frame.draw_items", core.scene.items.items.len);
            // While the window has pop-ups, their renderers take them after,
            // and a backend that opens none tests nothing for them. A
            // backend with no platform, as the reference harness's has only
            // a renderer and a text stack, opens none.
            if (!(comptime @hasDecl(Backend, "Platform") and backend.hasPopups(Backend.Platform)) or !core.overlays.keeps_uploads) {
                core.scene.uploads.clearRetainingCapacity();
                core.scene.upload_bytes.clearRetainingCapacity();
            }
            // A renderer that draws all of every frame never reads the
            // damage, and a test that asks for it reads and empties it.
            if (comptime draws_damage) core.scene.damage.clear();
            if (speaks) try window.updateProvider();
        }

        /// Brings the scene up to date and draws it as `frame` does, with
        /// what `session` draws over it, and draws when only that changed.
        /// `frame` stays apart, so that a window no inspector looks at pays
        /// nothing for one.
        pub fn frameInspected(window: *@This(), session: *Session) !void {
            const core = &window.core;
            if (comptime countsUploads(Backend.Renderer)) window.records_uploaded = 0;
            if (speaks) try window.readProvider();
            try session.observe(core, .invalidated, null);
            const is_changed = try core.update(&window.text);
            const is_overlaid = try session.update(core, is_changed);
            if (!is_changed and !is_overlaid and !core.scene.images.hasMoved(&core.scene) and !core.scene.videos.has_moved) {
                window.undrawn_frames += 1;
                if (speaks) try window.updateProvider();
                return;
            }
            session.drawOver(&core.scene, &window.renderer, Backend.Renderer.draw) catch |err| {
                core.is_stale = true;
                return err;
            };
            if (comptime countsUploads(Backend.Renderer)) window.records_uploaded = @intCast(window.renderer.stats.records_uploaded);
            if (!(comptime @hasDecl(Backend, "Platform") and backend.hasPopups(Backend.Platform)) or !core.overlays.keeps_uploads) {
                core.scene.uploads.clearRetainingCapacity();
                core.scene.upload_bytes.clearRetainingCapacity();
            }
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
        try testing.expect(core.views.items(.dirty)[root].render);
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

    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, window.renderer.draws);
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 5, .segments_painted = 1, .placements = 1 }, window.core.stats);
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
    try testing.expectEqual(FrameStats{ .views_rendered = 4, .layouts = 4, .elements_laid_out = 13, .segments_painted = 4, .placements = 3 }, window.core.stats);
    try testing.expectEqual(9, window.renderer.count());

    const segments = window.core.scene.segments.items;
    const before = .{ segments[1].generation, segments[2].generation, segments[3].generation };

    revisions[1] += 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(FrameStats{ .views_rendered = 2, .layouts = 2, .elements_laid_out = 7, .segments_painted = 2, .placements = 3 }, window.core.stats);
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
    // declares no more than a frame before it did.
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
    try testing.expectEqual(4, window.renderer.draws);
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
    pub const Props = struct { fill_height: bool = false };

    pub fn render(_: *Framed, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .background = .rgb(0xa) }));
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
    var window: TestWindow = try .init(gpa, testing.io, Framed, .{ .fill_height = true }, .{ .size = .{ .w = 100, .h = 80 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(Rect{ .x = 0, .y = 10, .w = 100, .h = 60 }, records[1].rect);
    try testing.expectEqual(Rect{ .x = 4, .y = 14, .w = 92, .h = 52 }, records[2].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 70, .w = 100, .h = 10 }, records[3].rect);

    // A second frame finds the view laid out in that height already.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 4, .segments_painted = 1, .placements = 2 }, window.core.stats);
}

/// A view in a slot that takes the height its column leaves, whose root
/// holds a list that scrolls and a foot, both sized by flexbox as a sheet's
/// `flex: auto` and `min-height: 0` size them.
const Held = struct {
    pub const Props = struct {};

    pub fn render(_: *Held, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0xa) }));
        _ = ui.mount(List, .{}, .{ .width = .fill, .flex = .auto, .min_height = .zero });
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0xc) }));
    }

    const List = struct {
        pub const Props = struct {};

        pub fn render(_: *List, ui: *Ui, _: List.Props) !void {
            const top = ui.open(.{ .width = .fill, .flex = .auto, .min_height = .zero });
            defer ui.close(top);
            {
                const rows = ui.open(.{ .width = .fill, .flex = .auto, .scroll = .vertical, .background = .rgb(0xb) });
                defer ui.close(rows);
                for (0..20) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 30 } }));
            }
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0xe) }));
        }
    };
};

test "a view whose root shrinks by flexbox is held to the height its slot ends up with" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Held, .{}, .{ .size = .{ .w = 100, .h = 200 } });
    defer window.deinit();
    try window.frame();
    // The slot takes the 160 between the parent's two bars. The view's root
    // asks for its rows, 600, and the foot, and shrinks to the slot, as the
    // one item of a column 160 high, and the list gives up what the foot
    // needs (css-flexbox-1 section 9.7).
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqualSlices(Rect, &.{
        .{ .w = 100, .h = 20 },
        .{ .y = 20, .w = 100, .h = 140 },
        .{ .y = 160, .w = 100, .h = 20 },
        .{ .y = 180, .w = 100, .h = 20 },
    }, &.{ records[0].rect, records[1].rect, records[2].rect, records[3].rect });
}

/// A sidebar and a pane in a row, and in the pane a bar and a slot whose
/// `display` is `contents`, mounting a view whose first element fills the
/// pane by flexbox and has a margin.
const Contents = struct {
    pub const Props = struct {};

    pub fn render(_: *Contents, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .fill, .background = .rgb(0xa) }));
        const pane = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(pane);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0xb) }));
        _ = ui.mount(Note, .{}, .{ .display = .contents, .padding = .all(7), .background = .rgb(0xf) });
    }

    const Note = struct {
        pub const Props = struct {};

        pub fn render(_: *Note, ui: *Ui, _: Note.Props) !void {
            const page = ui.open(.{ .width = .fill, .flex = .{ .grow = 1 }, .margin = .all(5), .background = .rgb(0xc) });
            defer ui.close(page);
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = .rgb(0xd) }));
        }
    };
};

test "a slot whose display is contents makes no box, and the first element of its view stands in its place (css-display-3 2.5)" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Contents, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    // The slot paints nothing of its own, and its padding takes no room.
    // The view's element is an item of the pane: it fills its width less
    // its margins, and grows down the 80 the bar leaves, less its margins.
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqualSlices(Record, &.{
        .quad(.{ .rect = .{ .w = 40, .h = 100 }, .background = .rgb(0xa) }),
        .quad(.{ .rect = .{ .x = 40, .w = 160, .h = 20 }, .background = .rgb(0xb) }),
        .quad(.{ .rect = .{ .x = 45, .y = 25, .w = 150, .h = 70 }, .background = .rgb(0xc) }),
        .quad(.{ .rect = .{ .x = 45, .y = 25, .w = 30, .h = 10 }, .background = .rgb(0xd) }),
    }, records);

    // A wider window lays the view out again in its new place.
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 300, .h = 120 }, .scale = 1 } });
    try window.frame();
    const wider = try window.renderer.records(gpa);
    defer gpa.free(wider);
    try testing.expectEqual(Rect{ .x = 45, .y = 25, .w = 250, .h = 90 }, wider[2].rect);
}

/// `Contents` whose view's element holds a box wider than the pane would be.
const WideContents = struct {
    pub const Props = struct {};

    pub fn render(_: *WideContents, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .fill, .background = .rgb(0xa) }));
        const pane = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(pane);
        _ = ui.mount(Note, .{}, .{ .display = .contents });
    }

    const Note = struct {
        pub const Props = struct {};

        pub fn render(_: *Note, ui: *Ui, _: Note.Props) !void {
            const page = ui.open(.{ .width = .fill, .flex = .{ .grow = 1 }, .margin = .all(5), .background = .rgb(0xc) });
            defer ui.close(page);
            ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 10 }, .background = .rgb(0xd) }));
        }
    };
};

test "a slot whose display is contents and whose view grows gives its parent the view's content, as the element in its place would (css-display-3 2.5)" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, WideContents, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    // The pane is never narrower than its content, which is the view's
    // element: 200 and its margins, past the 160 the row leaves it.
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(Rect{ .x = 45, .y = 5, .w = 200, .h = 90 }, records[1].rect);
    try testing.expectEqual(Rect{ .x = 45, .y = 5, .w = 200, .h = 10 }, records[2].rect);
}

/// A text system that keeps which faces a sheet's rules offer it, one bit
/// for each family by its first letter from A, and answers as a stack
/// does: whether the call changed something.
const OfferedFaces = struct {
    offered: u26 = 0,
    has_gated_faces: bool = false,

    fn bitOf(rule: text.FaceRule) u26 {
        return @as(u26, 1) << @intCast(rule.family[0] - 'A');
    }

    fn of(comptime letters: []const u8) u26 {
        comptime var bits: u26 = 0;
        inline for (letters) |letter| bits |= 1 << (letter - 'A');
        return bits;
    }

    pub fn addFaceRule(system: *OfferedFaces, _: Allocator, rule: text.FaceRule) !bool {
        const before = system.offered;
        system.offered |= bitOf(rule);
        return system.offered != before;
    }

    pub fn withdrawFaceRule(system: *OfferedFaces, _: Allocator, rule: text.FaceRule) !bool {
        const before = system.offered;
        system.offered &= ~bitOf(rule);
        return system.offered != before;
    }

    pub fn addFamily(_: *OfferedFaces, _: Allocator, _: text.Family, _: []const text.Family.Entry) !bool {
        return false;
    }

    pub fn addFeatures(_: *OfferedFaces, _: Allocator, _: text.FeatureList, _: []const text.FeatureList.Entry) !bool {
        return false;
    }

    pub fn addFeatureValues(_: *OfferedFaces, _: Allocator, _: text.FeatureValues) !bool {
        return false;
    }
};

test "a face inside @supports or @media is offered only while every condition around it holds" {
    const gpa = testing.allocator;
    var core: Self = try .init(gpa, testing.io, Framed, .{}, .{ .size = .{ .w = 800, .h = 600 }, .sheet =
        \\@font-face { font-family: Always; src: url("a.ttf") }
        \\@supports (color: blue) { @font-face { font-family: Backed; src: url("a.ttf") } }
        \\@supports not (color: blue) { @font-face { font-family: Cut; src: url("a.ttf") } }
        \\@media not all { @font-face { font-family: Dead; src: url("a.ttf") } }
        \\@media (min-width: 600px) { @font-face { font-family: Enough; src: url("a.ttf") } }
        \\@media (prefers-color-scheme: dark) { @supports (color: blue) { @font-face { font-family: Faint; src: url("a.ttf") } } }
        \\@supports not (color: blue) { @media all { @font-face { font-family: Gone; src: url("a.ttf") } } }
    });
    defer core.deinit();
    var system: OfferedFaces = .{};

    try testing.expect(try tellFonts(&system, gpa, &core));
    try testing.expect(system.has_gated_faces);
    try testing.expectEqual(OfferedFaces.of("ABE"), system.offered);
    // The same window again learns nothing.
    try testing.expect(!try tellFonts(&system, gpa, &core));
    try testing.expect(system.has_gated_faces);

    // A narrower window takes back the face of the width query, and a
    // dark scheme gives the face of its query, whose @supports holds.
    core.setViewport(.{ .w = 500, .h = 600 }, 1);
    try testing.expect(try tellFonts(&system, gpa, &core));
    try testing.expectEqual(OfferedFaces.of("AB"), system.offered);
    core.setPreferences(.{ .color_scheme = .dark });
    try testing.expect(try tellFonts(&system, gpa, &core));
    try testing.expectEqual(OfferedFaces.of("ABF"), system.offered);
    core.setViewport(.{ .w = 800, .h = 600 }, 1);
    try testing.expect(try tellFonts(&system, gpa, &core));
    try testing.expectEqual(OfferedFaces.of("ABEF"), system.offered);
}

test "a window follows the faces inside @media only for a sheet that has one" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Framed, .{}, .{ .size = .{ .w = 100, .h = 80 }, .sheet =
        \\@supports (color: blue) { @font-face { font-family: Backed; src: url("a.ttf") } }
    });
    defer window.deinit();
    try testing.expect(!window.text.has_gated_faces);
    try window.setSheet(
        \\@media (min-width: 600px) { @font-face { font-family: Enough; src: url("a.ttf") } }
    , null);
    try testing.expect(window.text.has_gated_faces);
    // A resize of a window with such a face runs no body.
    try window.frame();
    window.core.stats = .{};
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 700, .h = 80 }, .scale = 1 } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try window.setSheet(null, null);
    try testing.expect(!window.text.has_gated_faces);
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

/// Two focusable boxes 40 by 20 side by side from (0, 0), in a window 100
/// by 40. The first has a transform that moves it nowhere, which gives it
/// a plane, and a hover look and no focus look. The second, outside every
/// plane, has a focus look.
const HeldAndFlat = struct {
    pub const Props = struct {};

    pub fn render(_: *HeldAndFlat, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        ui.close(ui.open(.{
            .id = .named("held"),
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 20 },
            .transform = .translation(.{ .x = 0, .y = 0, .z = 0 }),
            .background = .rgb(0x808080),
            .hover = .{ .background = .rgb(0xa0a0a0) },
            .focusable = true,
        }));
        ui.close(ui.open(.{
            .id = .named("flat"),
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 20 },
            .background = .rgb(0x808080),
            .focus = .{ .background = .rgb(0x3e63dd) },
            .focusable = true,
        }));
    }
};

test "focus that comes to an element whose record a plane holds damages the element it left" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(HeldAndFlat, .{}, .{ .has_damage = true, .size = .{ .w = 100, .h = 40 } });
    try driver.key("tab");
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("flat") }));
    driver.window.core.scene.damage.clear();
    // The second box's look goes back to rest, the one record that looks
    // rewrite, and the first box, which now has the focus, shows no look
    // and keeps no record in the view's segment.
    try driver.key("shift+tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("held") }));
    try testing.expectEqual(FrameStats{ .records_patched = 1 }, driver.lastFrame().stats);
    try expectDamage(&.{.{ .x = 40, .w = 40, .h = 20 }}, driver);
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

/// A row of texts on their first baselines: one at 16, one at 32 that
/// wraps to two rows, and one at 16 inside a box with padding above it.
/// The testing stack puts a baseline three quarters of the size below the
/// top of each row. With `is_table`, the three are cells of a table's row
/// on the row's baseline instead.
const Baselined = struct {
    pub const Props = struct { is_table: bool = false };

    pub fn render(_: *Baselined, ui: *Ui, props: Props) !void {
        const table = ui.open(.{ .display = if (props.is_table) .table else .flex });
        defer ui.close(table);
        const row = if (props.is_table)
            ui.open(.{ .display = .table_row })
        else
            ui.open(.{ .direction = .row, .width = .fill, .align_cross = .baseline });
        defer ui.close(row);
        const cell: @import("style.zig").Box = .{ .display = if (props.is_table) .table_cell else .flex };
        {
            const box = ui.open(cell);
            defer ui.close(box);
            ui.write("ab", .{ .size = 16 });
        }
        {
            const box = ui.open(cell);
            defer ui.close(box);
            ui.write("cd ef", .{ .size = 32, .wrap = .words, .width = .{ .fixed = 64 } });
        }
        var padded = cell;
        padded.padding = .{ .top = 10 };
        const box = ui.open(padded);
        defer ui.close(box);
        ui.write("gh", .{ .size = 16 });
    }
};

test "texts in a row stand on their first baselines, and a box on its first text's (css-align-3 §9.1)" {
    for ([_]bool{ false, true }) |is_table| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Baselined, .{ .is_table = is_table }, .{ .size = .{ .w = 300, .h = 200 } });
        defer window.deinit();
        try window.frame();
        const nodes = window.core.tapeOf(0).nodes.slice();
        const rects = nodes.items(.rect);
        const kinds = nodes.items(.kind);
        var baselines: [3]f32 = undefined;
        var count: usize = 0;
        for (rects, kinds) |rect, kind| {
            if (kind != .text) continue;
            const size: f32 = if (count == 1) 32 else 16;
            baselines[count] = rect.y + size * 0.75;
            count += 1;
        }
        try testing.expectEqual(3, count);
        // The large text's first row is 24 above its baseline, the most of
        // the three, with the padded box's 10 and 12.
        try testing.expectEqual(24, baselines[1]);
        try testing.expectEqual(baselines[1], baselines[0]);
        try testing.expectEqual(baselines[1], baselines[2]);
    }
}

/// A row on its first baselines that holds a text at 16 and a slot whose
/// view holds a text at 16 below a padding of 10, and then one whose view
/// holds an empty box 30 high.
const SlotBaselined = struct {
    pub const Props = struct {};

    pub fn render(_: *SlotBaselined, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .align_cross = .baseline });
        defer ui.close(row);
        ui.write("ab", .{ .size = 16 });
        _ = ui.mount(Padded, .{}, .{});
        _ = ui.mount(Empty, .{}, .{});
    }

    const Padded = struct {
        pub const Props = struct {};

        pub fn render(_: *Padded, ui: *Ui, _: Padded.Props) !void {
            const box = ui.open(.{ .padding = .{ .top = 10 } });
            defer ui.close(box);
            ui.write("cd", .{ .size = 16 });
        }
    };

    const Empty = struct {
        pub const Props = struct {};

        pub fn render(_: *Empty, ui: *Ui, _: Empty.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 30 } }));
        }
    };
};

test "a slot in a row stands on the first baseline of its view's content, and on its bottom edge where that has none (css-align-3 §9.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, SlotBaselined, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    defer window.deinit();
    try window.frame();
    const nodes = window.core.tapeOf(0).nodes.slice();
    const rects = nodes.items(.rect);
    // The view's text has its baseline 10 + 12 below the slot's top, and
    // the empty view its bottom edge 30 below it, which the row's text
    // and the padded slot meet.
    try testing.expectEqual(18, rects[1].y);
    try testing.expectEqual(8, rects[2].y);
    try testing.expectEqual(0, rects[3].y);
}

/// A grid of three columns that share 98 pixels, each holding a text of
/// three words whose first two take 32.5 pixels at the testing stack's
/// advance of 6.5.
const Thirds = struct {
    pub const Props = struct {};

    const template: @import("layout/grid.zig").Template = .{
        .columns = &.{ .{ .track = .fr(1) }, .{ .track = .fr(1) }, .{ .track = .fr(1) } },
        .align_items = .start,
    };

    pub fn render(_: *Thirds, ui: *Ui, _: Props) !void {
        const grid = ui.open(.{ .width = .{ .fixed = 98 }, .grid = &template });
        defer ui.close(grid);
        for (0..3) |index| ui.write("aa bb cc", .{ .id = .index(index), .size = 13, .wrap = .words });
    }
};

test "a text in a grid area cuts its rows at the area's width before its edges move to device pixels" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Thirds, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const nodes = window.core.tapeOf(0).nodes.slice();
    // Each area is 32.67 wide, which holds "aa bb" as CSS cuts it, though
    // the middle one snaps to 32 pixels: every text has two rows.
    const rects = nodes.items(.rect);
    for (rects[1..4]) |rect| try testing.expectEqual(26, rect.h);
}

/// A slot that fills the window's width, mounting a view whose root fits
/// its content but declares a percent of its slot's width, as a minimum,
/// a maximum or a margin.
const Fraction = struct {
    pub const Props = struct { root: Root };

    pub const Root = enum { minimum, maximum, margin };

    pub fn render(_: *Fraction, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Inner, .{ .root = props.root }, .{ .width = .fill });
    }

    const Inner = struct {
        pub const Props = struct { root: Root };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            const half: @import("style.zig").Length = .{ .percent = 0.5 };
            var box: @import("style.zig").Box = .{ .height = .{ .fixed = 10 }, .background = .rgb(0xa) };
            switch (props.root) {
                .minimum => box.min_width = half,
                .maximum => {
                    box.width = .{ .fixed = 1000 };
                    box.max_width = half;
                },
                .margin => {
                    box.width = .{ .fixed = 20 };
                    box.margin = .{ .left = half };
                },
            }
            ui.close(ui.open(box));
        }
    };
};

test "a view whose root takes a percent of its slot's width lays out again when that width changes" {
    for ([_]Fraction.Root{ .minimum, .maximum, .margin }) |kind| {
        const gpa = testing.allocator;
        var window: TestWindow = try .init(gpa, testing.io, Fraction, .{ .root = kind }, .{ .size = .{ .w = 200, .h = 50 } });
        defer window.deinit();
        try window.frame();
        try window.dispatch(.{ .resize = .{ .size = .{ .w = 300, .h = 50 }, .scale = 1 } });
        try window.frame();
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        // Half of the slot's 300 is 150.
        const expected: Rect = switch (kind) {
            .minimum, .maximum => .{ .x = 0, .y = 0, .w = 150, .h = 10 },
            .margin => .{ .x = 150, .y = 0, .w = 20, .h = 10 },
        };
        try testing.expectEqual(expected, records[0].rect);
    }
}

test "a scroll that a frame paints the scrolled view in damages the container too" {
    const Feed = struct {
        pub const Props = struct { tint: *const u8 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(props.tint.*) });
            defer ui.close(page);
            const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 60 }, .gap = 2 });
            defer ui.close(list);
            for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(@intCast(0x20 + i)) }));
        }
    };

    var tint: u8 = 1;
    var window: TestWindow = try .init(testing.allocator, testing.io, Feed, .{ .tint = &tint }, .{ .has_damage = true, .size = .{ .w = 50, .h = 100 } });
    defer window.deinit();
    try window.frame();
    window.core.scene.damage.clear();
    // The body runs in the frame of the scroll and paints the same page.
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 25, .y = 30 }, .delta = .{ .y = 15 } } });
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.segments_painted);
    try testing.expectEqualSlices(PixelRect, &.{.{ .x = 0, .y = 0, .w = 50, .h = 60 }}, window.core.scene.damage.rects());
}
