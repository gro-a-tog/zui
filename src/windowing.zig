//! What an app controls of its windows beyond what they show: their state,
//! their title, whether a close goes through, the displays they are on, and
//! the title bar zui draws where the compositor draws none.
//!
//! A platform reports what the compositor says as events: `input.Event.state`
//! for the state that `xdg_toplevel.configure` sets, and
//! `input.Event.displays` for the displays a window's surface entered. The
//! window keeps both in its `Status`, and a body reads them with `state`,
//! `title`, `displays` and `windowDisplays` here. A body that reads any of
//! them runs again when any of them changes, as `Ui.isFocused` runs a body
//! again when the focus moves. They share one mark because they change
//! rarely.
//!
//! A body asks for a change with `setTitle`, `setFullscreen`, `setMaximized`,
//! `minimize`, `requestAttention`, `startMove`, `startResize`, `showMenu`,
//! `ringBell` and `setIcon`, and keeps the screen awake with `holdAwake`
//! until `releaseAwake`.
//! The window keeps each request in `Status.asked` until its owner hands it
//! to the platform after the event, as `TextInput` keeps a copy until the
//! app flushes it. A request of the same kind made later in the same event
//! takes the place of the earlier one.
//!
//! A close request runs the root's body in an event pass where
//! `wasCloseRequested` is true. A body that calls `keepOpen` there keeps the
//! window open, as gpui's `on_window_should_close` can refuse. A body that
//! does neither lets it close, as before. `close` closes the window at the
//! end of the event, and `requestClose` asks as the compositor does, which
//! is what the title bar's close button does.
//!
//! These are functions over `*Ui` and over the window, not methods of `Ui`,
//! as std/fmt.zig keeps what formats in functions over a writer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const accessibility = @import("accessibility.zig");
const dialog = @import("dialog.zig");
const event_pass = @import("event_pass.zig");
const geometry = @import("geometry.zig");
const input = @import("input.zig");
const style = @import("style.zig");
const Theme = @import("theme.zig").Theme;
const Ui = @import("Ui.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");

/// The title bar zui draws when the window's decorations are its own.
pub const TitleBar = @import("windowing/title_bar.zig").TitleBar;

/// Who draws the title bar while the window's decorations are client side.
pub const TitleBarOwner = @import("windowing/title_bar.zig").Owner;

/// Who draws the window's title bar and edges: the compositor, or zui.
/// xdg-decoration names them `server_side` and `client_side`.
pub const Decorations = enum(u1) {
    server,
    client,
};

/// What the compositor lets a window ask for, as `xdg_toplevel`'s
/// `wm_capabilities` lists it. A compositor that lists nothing lets it ask
/// for all of them, as xdg-shell says.
pub const Controls = bitpack struct(u4) {
    /// `xdg_toplevel.show_window_menu` opens a menu.
    window_menu: bool = true,
    maximize: bool = true,
    fullscreen: bool = true,
    minimize: bool = true,

    pub const all: Controls = .{};
};

/// The state of a window, as the compositor last configured it, and the
/// decorations it draws with.
pub const State = bitpack struct(u16) {
    maximized: bool = false,
    fullscreen: bool = false,
    /// The compositor draws the window as the one its user works in.
    activated: bool = false,
    /// A resize from an edge or a corner is under way.
    resizing: bool = false,
    /// Nobody sees the window: it is covered or the screen is locked.
    suspended: bool = false,
    /// The window's side is against another window or the display's edge,
    /// as a tiling layout puts it.
    tiled_left: bool = false,
    tiled_right: bool = false,
    tiled_top: bool = false,
    tiled_bottom: bool = false,
    decorations: Decorations = .server,
    controls: Controls = .all,
    /// The compositor blurs what lies behind the window, as its
    /// `Backdrop.blur` asked. A body that wants glass where it does not
    /// can blur a wallpaper layer of its own with `backdrop_filter`.
    blurred: bool = false,
    _: u1 = 0,

    /// Whether any side is tiled.
    pub fn isTiled(of: State) bool {
        return of.tiled_left or of.tiled_right or of.tiled_top or of.tiled_bottom;
    }

    /// Whether zui draws the window's title bar and edges: the decorations
    /// are client side and the window is not fullscreen.
    pub fn isFramed(of: State) bool {
        return of.decorations == .client and !of.fullscreen;
    }

    /// Whether a drag of an edge may resize the window: it is neither
    /// maximized, fullscreen nor tiled.
    pub fn isFloating(of: State) bool {
        return !of.maximized and !of.fullscreen and !of.isTiled();
    }
};

/// What a window shows behind its page, where the page leaves it clear or
/// translucent. The page's own background says how much shows through,
/// and no choice here changes the layout, so a sheet's solid fallback for
/// `prefers-reduced-transparency` takes the same space.
///
/// A platform that cannot do what a window asks gives it what it can, in
/// this order: `blur`, then `see_through`, which keeps the page's colors
/// and drops the blur.
pub const Backdrop = enum(u2) {
    /// The window asks the compositor for nothing behind it, as a window
    /// always has.
    solid,
    /// The window tells the compositor that no part of it is opaque, so
    /// that the compositor draws what lies behind it.
    see_through,
    /// As `see_through`, and the compositor blurs what lies behind the
    /// window first. The compositor chooses how much, since neither
    /// `ext_background_effect_v1` nor `org_kde_kwin_blur` takes a radius.
    blur,
};

/// An edge or a corner of a window, from which a drag resizes it.
pub const ResizeEdge = enum {
    top,
    bottom,
    left,
    right,
    top_left,
    top_right,
    bottom_left,
    bottom_right,

    /// The shape of the pointer over this edge.
    pub fn cursor(edge: ResizeEdge) style.Cursor {
        return switch (edge) {
            .top => .n_resize,
            .bottom => .s_resize,
            .left => .w_resize,
            .right => .e_resize,
            .top_left => .nw_resize,
            .top_right => .ne_resize,
            .bottom_left => .sw_resize,
            .bottom_right => .se_resize,
        };
    }
};

/// A display, as a platform numbers it. On Wayland it is the name of the
/// display's `wl_output` in the registry, which holds for the session.
pub const DisplayId = enum(u32) { _ };

/// One display and what the compositor says of it.
pub const Display = struct {
    id: DisplayId,
    /// What the compositor calls it, such as `DP-1`. It holds while the
    /// display is connected.
    name: []const u8 = "",
    /// What a person reads, such as the maker and model.
    description: []const u8 = "",
    /// Where it sits in the compositor's space, and its size, in logical
    /// pixels.
    bounds: geometry.Rect = .{},
    /// The size of its current mode in device pixels.
    pixel_width: u32 = 0,
    pixel_height: u32 = 0,
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// How often its current mode refreshes, in thousandths of a hertz, or
    /// 0 when the compositor does not say.
    refresh_millihertz: u32 = 0,
};

/// The displays a platform knows, and a number that changes each time the
/// list or one of its displays does. The list holds until the next `wait`
/// that changes the number.
pub const Displays = struct {
    list: []const Display = &.{},
    generation: u32 = 0,
};

/// The displays a window is on. A buffer and a length held by value, so
/// that an event that carries it owns no memory, as `input.Event.Text`
/// holds its bytes, and `prefixes_buffer` in std/Build/Cache.zig keeps a
/// short list with no allocation. A window on more than `capacity`
/// displays at once keeps the first of them.
pub const DisplaySet = struct {
    ids: [capacity]DisplayId = @splat(@fromBackingInt(0)),
    len: u8 = 0,

    pub const capacity = 8;
    pub const empty: DisplaySet = .{};

    pub fn slice(set: *const DisplaySet) []const DisplayId {
        return set.ids[0..set.len];
    }

    pub fn contains(set: *const DisplaySet, id: DisplayId) bool {
        return std.mem.findScalar(DisplayId, set.slice(), id) != null;
    }

    /// Adds `id`, and returns whether the set changed.
    pub fn add(set: *DisplaySet, id: DisplayId) bool {
        if (set.contains(id) or set.len == capacity) return false;
        set.ids[set.len] = id;
        set.len += 1;
        return true;
    }

    /// Removes `id`, and returns whether the set changed. The order of the
    /// rest stays.
    pub fn remove(set: *DisplaySet, id: DisplayId) bool {
        const index = std.mem.findScalar(DisplayId, set.slice(), id) orelse return false;
        std.mem.copyForwards(DisplayId, set.ids[index .. set.len - 1], set.ids[index + 1 .. set.len]);
        set.len -= 1;
        set.ids[set.len] = @fromBackingInt(0);
        return true;
    }

    pub fn eql(a: DisplaySet, b: DisplaySet) bool {
        return std.mem.eql(DisplayId, a.slice(), b.slice());
    }
};

/// What a window shows as its icon where the desktop lists its windows, as
/// a window switcher or a task bar does. A window with none shows the icon
/// of the program's desktop file, which the desktop finds by the app id.
pub const Icon = union(enum) {
    /// A name of the desktop's icon theme, such as `"media-playback-start"`,
    /// which the compositor looks up by the XDG icon theme specification.
    name: []const u8,
    /// A picture the program holds, which the platform scales to each size
    /// the compositor asks for.
    picture: Picture,

    /// Pixels row by row, RGBA8 with straight alpha, as `image.Image` holds
    /// them, so that a decoded image is a picture as it is.
    pub const Picture = struct {
        width: u32,
        height: u32,
        pixels: []const u8,
    };
};

/// What a body or the app asks of the platform's window. A platform window
/// that declares `control` takes them one at a time, as `zui.backend.control`
/// hands them over.
pub const Request = union(enum) {
    /// The text the compositor shows for the window. Good for the call.
    title: []const u8,
    fullscreen: bool,
    maximized: bool,
    minimize,
    /// Asks the compositor to show the user that the window wants
    /// attention, or to raise it, through xdg-activation.
    attention,
    /// Starts a move that the pointer drives, from the press that the event
    /// under way holds.
    move,
    /// Starts a resize from `edge` that the pointer drives.
    resize: ResizeEdge,
    /// Opens the compositor's menu for the window at this point, in logical
    /// pixels of the window.
    menu: geometry.Point,
    /// Keeps the screen from blanking while the window shows, or lets it
    /// blank again, as the holds of `holdAwake` ask. A platform that
    /// declares `keepsAwake` and answers true takes it, and the desktop
    /// takes it from another, as `zui.backend.keepsAwake` says.
    awake: bool,
    /// Rings the desktop's bell for the window. A desktop with no bell
    /// rings nothing, and says so to no one.
    bell,
    /// Gives the window this icon, or the icon of the program's desktop
    /// file with null. Its bytes hold only for the call, so a platform
    /// that sends the icon again later keeps a copy.
    icon: ?Icon,
};

/// What the requests of bodies have asked since the window's owner last
/// took them, each kind once. A later request of a kind replaces an earlier
/// one.
pub const Asked = struct {
    title: bool = false,
    fullscreen: ?bool = null,
    maximized: ?bool = null,
    minimize: bool = false,
    attention: bool = false,
    move: bool = false,
    resize: ?ResizeEdge = null,
    menu: ?geometry.Point = null,
    /// Whether the screen is to stay awake, when the count of holds went
    /// from none to one or from one to none.
    awake: ?bool = null,
    bell: bool = false,
    /// Whether the window's icon changed. `Status.icon` holds it.
    icon: bool = false,

    pub fn isEmpty(asked: Asked) bool {
        return std.meta.eql(asked, .{});
    }
};

/// Whether a window stays open.
pub const Closing = enum {
    open,
    /// A body asked as the compositor asks, with `requestClose`. The owner
    /// runs the close request.
    asked,
    /// A body called `keepOpen` in the close request under way.
    kept,
    /// A body called `close`. The owner closes the window.
    closing,
};

/// What a window keeps of its place on the desktop.
pub const Status = struct {
    state: State = .{},
    /// What the window's owner said of the compositor's displays. The owner
    /// keeps the list alive until it sets another.
    displays: []const Display = &.{},
    /// The displays the window is on.
    on: DisplaySet = .empty,
    /// What bodies asked of the platform since the owner last took it.
    asked: Asked = .{},
    closing: Closing = .open,
    /// What the title bar is drawn in.
    theme: Theme = .light,
    /// Whether the user may resize the window, which shows the title bar's
    /// maximize button and the edges that resize it.
    is_resizable: bool = true,
    /// Who draws the title bar while the decorations are client side.
    title_bar: TitleBarOwner = .zui,
    /// How many holds keep the screen awake, as `holdAwake` counts them.
    awake_holds: u32 = 0,
    /// Whether the window holds the screen awake for its videos, one hold
    /// among `awake_holds`, as `followVideos` takes and lets it go.
    has_video_hold: bool = false,
    /// The icon asked for, until the owner hands it to the platform.
    icon: IconCopy = .{},

    /// Frees the copy of an icon that the owner did not hand over.
    pub fn deinit(status: *Status, gpa: Allocator) void {
        status.icon.deinit(gpa);
        status.* = undefined;
    }
};

/// A copy of an `Icon` that a window keeps, its name or its pixels in
/// bytes of its own, as `accessibility.setWindowName` keeps the title.
pub const IconCopy = struct {
    kind: enum { none, name, picture } = .none,
    width: u32 = 0,
    height: u32 = 0,
    bytes: std.ArrayList(u8) = .empty,

    /// Takes a copy of `wanted`, or of no icon.
    pub fn set(copy: *IconCopy, gpa: Allocator, wanted: ?Icon) Allocator.Error!void {
        // A copy that fails holds no icon.
        copy.bytes.clearRetainingCapacity();
        copy.kind = .none;
        const given = wanted orelse return;
        const bytes = switch (given) {
            .name => |name| name,
            .picture => |picture| picture.pixels,
        };
        try copy.bytes.appendSlice(gpa, bytes);
        switch (given) {
            .name => {
                copy.kind = .name;
                copy.width = 0;
                copy.height = 0;
            },
            .picture => |picture| {
                std.lang.assert(picture.pixels.len == @as(usize, picture.width) * picture.height * 4);
                copy.kind = .picture;
                copy.width = picture.width;
                copy.height = picture.height;
            },
        }
    }

    /// The icon the copy holds, whose bytes hold until the next `set` or
    /// `deinit`.
    pub fn icon(copy: *const IconCopy) ?Icon {
        return switch (copy.kind) {
            .none => null,
            .name => .{ .name = copy.bytes.items },
            .picture => .{ .picture = .{ .width = copy.width, .height = copy.height, .pixels = copy.bytes.items } },
        };
    }

    /// Frees the bytes, once the platform has its own copy, so that a
    /// window keeps no picture twice.
    pub fn clearAndFree(copy: *IconCopy, gpa: Allocator) void {
        copy.bytes.clearAndFree(gpa);
        copy.kind = .none;
    }

    pub fn deinit(copy: *IconCopy, gpa: Allocator) void {
        copy.bytes.deinit(gpa);
        copy.* = undefined;
    }
};

/// The actions zui delivers to a window's bodies.
pub const actions = struct {
    /// The compositor, the title bar's close button or `requestClose`
    /// asked to close the window. The root's body sees it.
    pub const close: input.Action = .named("zui.close_window");
};

// The part a body calls.

/// The state of this body's window. A body that asks runs again when it
/// changes.
pub fn state(ui: *Ui) State {
    watch(ui);
    return ui.core.shell.state;
}

/// The window's title. A body that asks runs again when it changes.
pub fn title(ui: *Ui) []const u8 {
    watch(ui);
    return ui.core.accessible.window_name.items;
}

/// Every display the platform knows, which holds until the body returns.
/// A body that asks runs again when the list or one of its displays
/// changes.
pub fn displays(ui: *Ui) []const Display {
    watch(ui);
    return ui.core.shell.displays;
}

/// The displays this body's window is on. A body that asks runs again when
/// they change.
pub fn windowDisplays(ui: *Ui) DisplaySet {
    watch(ui);
    return ui.core.shell.on;
}

/// Whether the event this body runs for is a request to close its window.
/// Only the root's body sees it. False whenever the body runs to render.
pub fn wasCloseRequested(ui: *Ui) bool {
    return ui.wasAction(actions.close);
}

/// Keeps the window open in the close request under way, as a body does
/// that has unsaved work to ask about. It does nothing outside one.
pub fn keepOpen(ui: *Ui) void {
    if (!wasCloseRequested(ui)) return;
    const status = &ui.core.shell;
    if (status.closing != .closing) status.closing = .kept;
}

/// Closes the window once the event under way is over, whatever a close
/// request said.
pub fn close(ui: *Ui) void {
    ui.core.shell.closing = .closing;
}

/// Asks to close the window as the compositor asks: once the event under
/// way is over, the root's body runs with `wasCloseRequested` and may keep
/// it open.
pub fn requestClose(ui: *Ui) void {
    const status = &ui.core.shell;
    if (status.closing == .open) status.closing = .asked;
}

/// Gives the window the title `text`, which the window keeps a copy of.
pub fn setTitle(ui: *Ui, text: []const u8) void {
    setTitleOf(ui.core, text) catch |err| {
        if (ui.err == null) ui.err = err;
    };
}

/// Asks the compositor to show the window over the whole screen, or to
/// take it out of fullscreen, once the event under way is over. The
/// compositor answers through the window's state, which may not be what
/// was asked, so a body reads `state` to know, and runs again when it
/// changes. A later request in the same event replaces this one.
pub fn setFullscreen(ui: *Ui, is_fullscreen: bool) void {
    ui.core.shell.asked.fullscreen = is_fullscreen;
}

pub fn setMaximized(ui: *Ui, is_maximized: bool) void {
    ui.core.shell.asked.maximized = is_maximized;
}

/// Asks the compositor to hide the window. Wayland says nothing of whether
/// it did.
pub fn minimize(ui: *Ui) void {
    ui.core.shell.asked.minimize = true;
}

/// Asks the compositor to show the user that the window wants attention.
pub fn requestAttention(ui: *Ui) void {
    ui.core.shell.asked.attention = true;
}

/// Starts a move of the window that the pointer drives, as a drag of a title
/// bar does. Call it in the event of a press that is still held, such as the
/// start of a drag.
pub fn startMove(ui: *Ui) void {
    ui.core.shell.asked.move = true;
}

/// Starts a resize of the window from `edge` that the pointer drives. Call
/// it as `startMove` is called.
pub fn startResize(ui: *Ui, edge: ResizeEdge) void {
    ui.core.shell.asked.resize = edge;
}

/// Opens the compositor's menu for the window at `at`, in logical pixels of
/// the window, as a right click on a title bar does.
pub fn showMenu(ui: *Ui, at: geometry.Point) void {
    ui.core.shell.asked.menu = at;
}

/// Keeps the screen from blanking while the window shows, until a
/// `releaseAwake` for this hold, as a program does while it presents or
/// plays something that a person watches without touching it. The window
/// counts the holds: the first one asks the platform, and the holds after
/// it ask nothing more. Call it inside an input query, as a body changes
/// any state there. A video that plays holds the screen awake by itself.
pub fn holdAwake(ui: *Ui) void {
    holdAwakeOf(ui.core);
}

/// Lets go of one hold of `holdAwake`. The screen may blank once the last
/// hold of the window is let go. The window must have a hold.
pub fn releaseAwake(ui: *Ui) void {
    releaseAwakeOf(ui.core);
}

/// Rings the desktop's bell for the window, as a terminal does at a
/// character it cannot take. A desktop with no bell rings nothing.
pub fn ringBell(ui: *Ui) void {
    ui.core.shell.asked.bell = true;
}

/// Gives the window `icon`, of which it keeps a copy, or the icon of the
/// program's desktop file with null. The compositor shows it where it lists
/// the window, and one that cannot keeps the desktop file's.
pub fn setIcon(ui: *Ui, icon: ?Icon) void {
    setIconOf(ui.core, icon) catch |err| {
        if (ui.err == null) ui.err = err;
    };
}

/// Notes that the body under way read what the window's status holds, so
/// that a change of it runs the body again, as `Ui.isWindowFocused` notes
/// it: on the view, and in the window's summary of what its views watch.
fn watch(ui: *Ui) void {
    if (ui.mode != .render or ui.err != null) return;
    const watches = &ui.core.views.items(.watches)[ui.current];
    watches.* = watches.with(window_watch);
    ui.core.window_watches = ui.core.window_watches.with(window_watch);
}

/// The mark that the states of the whole window share.
const window_watch: view.Watches = .{ .window = true };

// The part a window's owner calls.

/// Takes the state the compositor reported. The bodies that read the
/// state run again, and the root does when the change shows or hides the
/// title bar or the edges.
pub fn setState(core: *Core, next: State) void {
    const status = &core.shell;
    const last = status.state;
    if (last == next) return;
    status.state = next;
    if (@import("windowing/title_bar.zig").reframes(last, next)) core.invalidate(Core.root);
    wakeWatchers(core);
}

/// Takes the list of every display, which the caller keeps alive until it
/// sets another, and runs the bodies that read it.
pub fn setDisplays(core: *Core, list: []const Display) void {
    core.shell.displays = list;
    wakeWatchers(core);
}

/// Takes the displays the window is on, and runs the bodies that read them
/// when they changed.
pub fn setWindowDisplays(core: *Core, on: DisplaySet) void {
    if (core.shell.on.eql(on)) return;
    core.shell.on = on;
    wakeWatchers(core);
}

/// Gives the window the title `text`. The bodies that read the title run
/// again, the title bar among them, and the platform hears of it when the
/// owner next takes what was asked.
pub fn setTitleOf(core: *Core, text: []const u8) Allocator.Error!void {
    if (std.mem.eql(u8, core.accessible.window_name.items, text)) return;
    try accessibility.setWindowName(core, text);
    core.shell.asked.title = true;
    wakeWatchers(core);
}

/// Adds a hold that keeps the screen awake, as `holdAwake` does from a body.
/// The first hold asks the platform when the owner next hands over what
/// was asked. The count of holds goes as `RefCount` in the test of
/// `std.atomic.Value` (std/atomic.zig) goes, with one thread and no atomic.
pub fn holdAwakeOf(core: *Core) void {
    const status = &core.shell;
    status.awake_holds += 1;
    if (status.awake_holds == 1) status.asked.awake = true;
}

/// Lets go of one hold of `holdAwakeOf`. The last one asks the platform to
/// let the screen blank. A hold and its release in one event leave the
/// platform as it was, since it lets go of an inhibitor it does not hold
/// by doing nothing.
pub fn releaseAwakeOf(core: *Core) void {
    const status = &core.shell;
    std.lang.assert(status.awake_holds != 0);
    status.awake_holds -= 1;
    if (status.awake_holds == 0) status.asked.awake = false;
}

/// Holds the screen awake while a video of the window plays, and lets it
/// go when none does, as the window's table of videos said at its last
/// `step`. The window calls this after each `step`, which runs only at a
/// frame of a window that has shown a video.
pub fn followVideos(core: *Core) void {
    const is_playing = core.scene.videos.is_playing;
    if (is_playing == core.shell.has_video_hold) return;
    core.shell.has_video_hold = is_playing;
    if (is_playing) holdAwakeOf(core) else releaseAwakeOf(core);
}

/// Gives the window `icon`, as `setIcon` does from a body. The platform
/// hears of it when the owner next takes what was asked.
pub fn setIconOf(core: *Core, icon: ?Icon) Allocator.Error!void {
    try core.shell.icon.set(core.gpa, icon);
    core.shell.asked.icon = true;
}

/// Runs the root's body in an event pass where `wasCloseRequested` is true,
/// and returns whether the window closes: unless a body kept it open. Each
/// question of src/dialog.zig that waits is cancelled first, in its
/// asker's own pass, as a close request closes a modal dialog in HTML.
pub fn runCloseRequest(core: *Core) Allocator.Error!bool {
    if (core.overlays.dialogs.isShowing()) {
        dialog.cancelAll(core);
        try dialog.deliver(core);
    }
    const status = &core.shell;
    status.closing = .open;
    try event_pass.run(core, Core.root, .{ .action = actions.close });
    const answer = status.closing;
    status.closing = .open;
    return answer != .kept;
}

/// Runs every live view whose body read a state of the whole window, and
/// skips the search where the window's summary says none did, as
/// `wakeEvery` in focus.zig does for the window's focus. A search that
/// finds none clears the summary.
fn wakeWatchers(core: *Core) void {
    if (!core.window_watches.hasAny(window_watch)) return;
    const watches = core.views.items(.watches);
    var found = false;
    var live = core.by_key.valueIterator();
    while (live.next()) |index| {
        if (!watches[index.*].hasAny(window_watch)) continue;
        core.invalidate(index.*);
        found = true;
    }
    if (!found) core.window_watches = @fromBackingInt(@backingInt(core.window_watches) & ~@backingInt(window_watch));
}

/// A root view of type `Root`, with zui's title bar and edges around it while
/// the window's decorations are client side and it is not fullscreen. The
/// root's body runs inside the same view, so its state, its props and how
/// `invalidate` reaches it stay as they are, and a window whose compositor
/// draws its decorations declares exactly what `Root` declares. A wrapper
/// that forwards to the value it holds, as `std.testing.FailingAllocator`
/// forwards to its `internal_allocator` (std/testing/FailingAllocator.zig).
pub fn Framed(comptime Root: type) type {
    return struct {
        inner: Root = .{},

        const Self = @This();
        pub const Props = Root.Props;

        pub fn render(self: *Self, ui: *Ui, props: Props) !void {
            if (!ui.core.shell.state.isFramed()) return self.inner.render(ui, props);
            return self.renderFramed(ui, props);
        }

        pub fn deinit(self: *Self, io: std.Io) void {
            if (@hasDecl(Root, "deinit")) self.inner.deinit(io);
        }

        /// The title bar on top, the root's elements under it, and the
        /// edges over both. Out of line, so that a window the compositor
        /// decorates pays one test for it.
        noinline fn renderFramed(self: *Self, ui: *Ui, props: Props) !void {
            const frame = ui.open(.{ .id = .named("zui.window_frame"), .width = .fill, .height = .fill, .position = .relative, .classes = &.{.named("zui-window-frame")} });
            defer ui.close(frame);
            if (ui.core.shell.title_bar == .zui) _ = ui.mount(TitleBar, .{ .theme = ui.core.shell.theme }, .{ .id = .named("zui.title_bar"), .width = .fill });
            {
                const content = ui.open(.{ .id = .named("zui.window_content"), .width = .fill, .height = .fill });
                defer ui.close(content);
                try self.inner.render(ui, props);
            }
            if (ui.core.shell.is_resizable and ui.core.shell.state.isFloating()) resizeEdges(ui);
        }
    };
}

/// How far into the window an edge that resizes it reaches, in logical
/// pixels, and how far a corner reaches along each side.
pub const edge_thickness = 4;
pub const corner_size = 12;

const edge_insets = blk: {
    var insets: [8]style.Inset = undefined;
    const zero: style.Length = .{ .fixed = 0 };
    for (std.enums.values(ResizeEdge), 0..) |edge, i| {
        insets[i] = switch (edge) {
            .top => .{ .top = zero, .left = zero },
            .bottom => .{ .bottom = zero, .left = zero },
            .left => .{ .top = zero, .left = zero },
            .right => .{ .top = zero, .right = zero },
            .top_left => .{ .top = zero, .left = zero },
            .top_right => .{ .top = zero, .right = zero },
            .bottom_left => .{ .bottom = zero, .left = zero },
            .bottom_right => .{ .bottom = zero, .right = zero },
        };
    }
    break :blk insets;
};

/// Declares an element along each edge and in each corner of the element
/// that holds them, which a drag starts a resize from, with the pointer's
/// shape for it. A window that is maximized, fullscreen or tiled does not
/// resize, so it has none, and a drag that began before it was maximized
/// starts nothing.
fn resizeEdges(ui: *Ui) void {
    for (std.enums.values(ResizeEdge), &edge_insets) |edge, *inset| {
        const is_corner = @backingInt(edge) >= @backingInt(ResizeEdge.top_left);
        const is_row = edge == .top or edge == .bottom;
        const width: style.Sizing = if (is_corner) .{ .fixed = corner_size } else if (is_row) .{ .percent = 1 } else .{ .fixed = edge_thickness };
        const height: style.Sizing = if (is_corner) .{ .fixed = corner_size } else if (is_row) .{ .fixed = edge_thickness } else .{ .percent = 1 };
        const node = ui.open(.{
            .id = .index(@backingInt(edge)),
            .width = width,
            .height = height,
            .position = .absolute,
            .inset = inset,
            .draggable = true,
            .cursor = edge.cursor(),
            .classes = &.{.named("zui-resize-edge")},
        });
        ui.close(node);
        const drag = ui.dragged(node) orelse continue;
        if (drag.phase == .start and ui.core.shell.state.isFloating()) startResize(ui, edge);
    }
}

test DisplaySet {
    var set: DisplaySet = .empty;
    const a: DisplayId = @fromBackingInt(26);
    const b: DisplayId = @fromBackingInt(31);
    try std.testing.expect(set.add(a));
    try std.testing.expect(!set.add(a));
    try std.testing.expect(set.add(b));
    try std.testing.expectEqualSlices(DisplayId, &.{ a, b }, set.slice());
    try std.testing.expect(set.remove(a));
    try std.testing.expect(!set.remove(a));
    try std.testing.expectEqualSlices(DisplayId, &.{b}, set.slice());
    var other: DisplaySet = .empty;
    _ = other.add(b);
    try std.testing.expect(set.eql(other));
    for (0..DisplaySet.capacity + 2) |i| _ = set.add(@fromBackingInt(@intCast(100 + i)));
    try std.testing.expectEqual(DisplaySet.capacity, set.len);
}

test State {
    const floating: State = .{ .activated = true };
    try std.testing.expect(floating.isFloating());
    try std.testing.expect(!(State{ .tiled_left = true }).isFloating());
    try std.testing.expect(!(State{ .maximized = true }).isFloating());
    try std.testing.expectEqual(2, @sizeOf(State));
}

test {
    _ = @import("windowing/title_bar.zig");
}
