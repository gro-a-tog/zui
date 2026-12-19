//! The app loop: a platform, the windows open on it, and the loop that sleeps
//! in the platform until one of them has something to do.
//!
//! An app is a value its caller owns, in front of windows that each keep one
//! address from `openWindow` until they close, as `std.http.Client` stands
//! in front of its connections (std/http/Client.zig). A window's address
//! must hold because its renderer and the caller both point at it. The app
//! holds what the renderers of its windows share, when the renderer declares
//! a `Context`, so the app keeps its own address while a window is open.
//!
//! The loop draws a window when two things are true: it needs a frame,
//! because a view is marked or a look rewrote a record, and the platform
//! takes a frame. The platform takes one once it has said the window's size.
//! Each frame asks the platform to say when it takes the next, and until
//! the platform says so the window draws nothing. So a window that changes
//! while nothing is on its way draws at once, a window that moves draws
//! once for each frame the platform shows, and a window the platform does
//! not show draws once more and then waits. When the platform answers and
//! nothing moves, the loop sleeps until the next event.
//!
//! A renderer that presents on the platform's surface carries the request.
//! The loop asks the platform before it hands the renderer the frame, the
//! platform leaves the request for the next commit of the surface, and the
//! present makes that commit. So the renderer never gets a frame while the
//! frame before still waits for the platform. That matters because a driver
//! that presents in FIFO order waits in each present for the compositor to
//! take the frame before, and a compositor that hides a window without
//! saying so takes none of its frames: a renderer handed one more frame
//! would wait in the driver until the window shows again, and the loop
//! would wait behind it. Where no present carries the request, because the
//! frame showed nothing new, its present failed, or the platform or the
//! renderer cannot hand it over, the platform sends it with a commit of its
//! own once the renderer is done with the frame.
//!
//! A view's timers wake the loop too. Each turn reads the clock and runs the
//! views whose timers are due, the platform's `wait` sleeps no longer than
//! the first deadline, and a view that asked for the next frame runs when
//! the platform takes one. A frame that a timer asked for waits for the
//! platform's answer like any other, so a window whose views wait on a slow
//! timer wakes twice each time it comes due, once for the timer and once
//! for the answer. On Wayland the answer reaches the loop's socket together
//! with the answer that the driver waits for, which woke the loop's thread
//! before as well. An app with no timer and no input does not wake.
//!
//! A window that the platform says is suspended, because nobody sees it,
//! draws nothing: no frame would show. Its timers, wakes and input still run
//! its views, and a frame timer waits with what they ask to draw. When the
//! platform shows the window again, `wait` returns, and the window draws
//! one frame with what its views hold then. A platform that cannot say so,
//! as when cage covers a window, stops answering instead: the window draws
//! the frame it had asked to, waits for an answer that comes once the
//! window shows again, and meanwhile its timers, wakes and input run its
//! views as for a suspended one.
//!
//! Each window has a queue where workers post wakes for its views. A post
//! makes the platform's `wait` return, and the loop drains every window's
//! queue after each `wait`, because the platform does not say which window
//! was woken.
//!
//! A request to close a window runs its root view's body with
//! `windowing.wasCloseRequested`, which may keep the window open with
//! `windowing.keepOpen`. A window that nothing keeps open closes. What
//! bodies ask of the platform's window, a title or fullscreen among them,
//! reaches the platform after each event and each frame, with the text to
//! copy and the caret. The root view of every window runs inside
//! `windowing.Framed`, which draws zui's title bar while the window's
//! decorations are its own and declares nothing more while the
//! compositor's are.
//!
//! A renderer may draw a window's first frames on a stand-in while its own
//! device starts, as the native one draws on the CPU while the GPU's driver
//! loads, or hold frames that its device has no room for, as the Vulkan
//! one does. Such a renderer declares
//!
//!     setWake(renderer: *Renderer, wake: *input.Wake) void
//!     needsRedraw(renderer: *Renderer) bool
//!     redraw(renderer: *Renderer, scene: *const Scene) !void
//!
//! The app hands it the window's wake once the window's content is in
//! place, and the renderer wakes the loop with it when its device is up, or
//! when it may try the frames it held. A
//! window that needs no frame then is drawn again by `redraw` when the
//! platform takes a frame and `needsRedraw` says so, which runs no view and
//! counts no frame. The app hands `redraw` the window's scene through the
//! one function that lays records over it for one draw, as its frame drew
//! it, since what lay over the frame came off after it.
//!
//! An app ends its run with its last window, unless it says that it stays:
//! then the run goes on with no window open until `quit`. With no window
//! the loop sleeps in the platform as before and does nothing between
//! events. What the desktop tells the app itself, a launch of the program,
//! what a person did with a notification, the answer about a secret, is a
//! `desktop.Event`, which `takeEvent` hands over and `runWith` hands to the
//! program's handler. The desktop wakes the loop for one through a wake
//! queue of the app's own, whose notify calls the platform's `wake`, and
//! which the app gives the desktop with the first request it makes. A
//! timer of the app's own, which `runAfter` starts, and a wake that a
//! worker posts through `invalidator` reach the handler as events too, so
//! that a program with no window can still act later and hear from its
//! threads. An app that asks for none of these takes no event and drains
//! no queue.
//!
//! An inspector that `App.inspect` starts over a window shows its panel in
//! a second window of the platform's while its picking is on, an ordinary
//! window of the app whose root view is the panel. Its keys F12 and
//! Shift+F12 work from either window, closing the panel's window ends
//! picking, and the panel's window goes with the window it inspects.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("backend.zig");
const desktop = @import("desktop.zig");
const geometry = @import("geometry.zig");
const input = @import("input.zig");
const Keyboard = @import("Keyboard.zig");
const overlay = @import("overlay/root.zig");
const TextSystem = @import("text.zig").System;
const trace = @import("trace.zig");
const Theme = @import("theme.zig").Theme;
const windowing = @import("windowing.zig");
const Core = @import("Window.zig");
const Session = @import("inspect/Session.zig");
const Tape = @import("Tape.zig");
const FilterElement = @import("style/paint.zig").FilterElement;
const hang = @import("debug/hang.zig");

/// What `App.run` has done since `init`.
pub const Stats = struct {
    /// How many times the platform's `wait` returned.
    wakeups: u64 = 0,
    /// How many events reached a window.
    events: u64 = 0,
    /// How many frames were drawn.
    frames: u64 = 0,
    /// How many times a view's body ran to render, as the frames drawn
    /// report it.
    views_rendered: u64 = 0,
    /// How many bodies event passes ran, as the frames drawn report it.
    event_views: u64 = 0,
    /// How many tapes were laid out, as the frames drawn report it.
    layouts: u64 = 0,
    /// How many segments were painted, as the frames drawn report it.
    segments_painted: u64 = 0,
    /// How many records the renderers copied to memory the GPU reads, as
    /// the frames drawn report it, for a renderer that counts them.
    records_uploaded: u64 = 0,
    /// How many frames asked the platform to say when it takes the next,
    /// which every frame does.
    frame_requests: u64 = 0,
};

/// An app whose windows open on `Backend.Platform` and draw with
/// `Backend.Renderer`.
pub fn App(comptime Backend: type) type {
    comptime backend.checkPlatform(Backend.Platform);
    return struct {
        const Self = @This();

        gpa: Allocator,
        io: Io,
        platform: Backend.Platform,
        /// What the renderer of every window shares, made once in `init`.
        renderers: RendererContext,
        /// What the accessibility provider of every window shares, made once
        /// in `init`: on Linux, the one application that a screen reader
        /// finds, with a frame for each window.
        providers: ProviderContext,
        /// What the desktop says and does for every window, made once in
        /// `init`: on Linux, the XDG desktop portal on the session bus.
        desktop: Desktop,
        /// The open windows, oldest first.
        windows: std.ArrayList(*Window) = .empty,
        stats: Stats = .{},
        /// The loop's waits, for the profiler and the probes.
        waits: trace.Waits = .{},
        /// The watch on a loop that hangs, in a build that has it.
        hang: hang.Watch = .{},
        /// The number of the platform's list of displays that the windows
        /// were last given.
        displays_generation: u32 = 0,
        /// The time that the timers of every window count on. Null reads
        /// `Io.Clock.awake` at each turn of the loop. A caller whose loop
        /// keeps its own time, as a test does, sets it and moves it, and
        /// the platform then sleeps for what is left until the first
        /// deadline by that time.
        now: ?Io.Timestamp = null,
        /// Whether `run` goes on while no window is open, until `quit`. A
        /// program sets it before `run`, or whenever it likes.
        is_staying: bool = false,
        /// Whether `quit` ended the run.
        is_quitting: bool = false,
        /// Whether a claim of the program's name waits for its answer,
        /// which keeps `run` going before the program has a window.
        is_claiming: bool = false,
        /// Whether the desktop has the wake of `inbox`, which it gets with
        /// the app's first request. The app's address holds from then on.
        is_served: bool = false,
        /// Where the desktop posts a wake when it has an event for the app,
        /// and a worker one for the app itself, so that the loop wakes
        /// with no window open.
        inbox: Inbox = .{},
        /// The app's own timers that are not yet due, in the order they
        /// were started. A program has a handful, so the first deadline is
        /// found by reading them all.
        timers: std.ArrayList(Timer) = .empty,
        /// The ids that workers woke the app for and no caller has taken.
        woken: std.ArrayList(Tape.Id) = .empty,

        /// A timer of the app itself, which no view declares and no window
        /// keeps.
        const Timer = struct {
            id: Tape.Id,
            deadline: Io.Timestamp,
        };

        /// The app's wake queue beside the platform it wakes, so that the
        /// queue's notify finds the platform from the queue.
        const Inbox = struct {
            queue: input.Wake = .init(notify),
            /// The app's platform, from the first request or the first
            /// invalidator on. Null says that nothing posts to the queue,
            /// and the loop then leaves it alone.
            platform: ?*Backend.Platform = null,

            /// Makes the platform's `wait` return, from the desktop's
            /// thread. A platform that declares no `wake` hears of an
            /// event when its `wait` next returns.
            fn notify(queue: *input.Wake, io: Io) void {
                _ = io;
                if (comptime !std.meta.hasFn(Backend.Platform, "wake")) return;
                const inbox: *Inbox = @fieldParentPtr("queue", queue);
                inbox.platform.?.wake();
            }
        };

        pub const Options = Backend.Platform.Options;
        const RendererContext = Core.Window(Backend).RendererContext;
        const ProviderContext: type = Core.Window(Backend).AccessibilityContext;
        /// The backend's desktop, or `desktop.Null` when it declares none.
        pub const Desktop: type = desktop.Of(Backend);

        /// What `openWindow` takes: what the platform opens the window
        /// with, the bindings that its key presses go through, and the
        /// options of the text system that shapes and draws its text, whose
        /// type depends on the backend's text stack.
        pub const WindowOptions = struct {
            title: []const u8 = "zui",
            /// The size to ask for, in logical pixels.
            size: geometry.Size = .{ .w = 800, .h = 600 },
            /// The name that groups the window with the app's desktop
            /// entry, or null for the one the platform was opened with.
            app_id: ?[]const u8 = null,
            /// The smallest and the largest size the user may give the
            /// window, in logical pixels, or null to leave it to the
            /// compositor.
            min_size: ?geometry.Size = null,
            max_size: ?geometry.Size = null,
            /// Whether the user may resize the window. One that may not
            /// keeps `size`, and its title bar offers no maximize.
            is_resizable: bool = true,
            /// Who the app asks to draw the title bar: the compositor, or
            /// zui. zui draws it too when the compositor answers that it
            /// draws none, or has no say.
            decorations: windowing.Decorations = .server,
            /// Who draws the title bar while the decorations are client
            /// side: zui, or the root's body, around which zui then draws
            /// only the edges that resize the window.
            title_bar: windowing.TitleBarOwner = .zui,
            maximized: bool = false,
            fullscreen: bool = false,
            /// What the window shows behind its page, where the page
            /// leaves it clear or translucent. A platform without the means
            /// gives it what it can, as `windowing.Backdrop` says, and a
            /// window whose preferences ask for less transparency gets
            /// `.solid`, under the sheet's solid fallback.
            backdrop: windowing.Backdrop = .solid,
            /// The radius of the page's corners while the window floats, in
            /// logical pixels, which the region the compositor blurs
            /// follows.
            corner_radius: f32 = 0,
            /// What zui's title bar is drawn in.
            theme: Theme = .light,
            /// The window keeps the slice, so it lives as long as the
            /// window.
            keymap: []const input.Binding = &input.default_keymap,
            /// The actions the window knows, as `Core.Options.actions`
            /// takes them.
            actions: []const input.Known = &input.actions.known,
            /// How long a chord waits for its next keystroke.
            chord_timeout: Io.Duration = Keyboard.default_timeout,
            text: TextSystem(Backend.Text).Options = .{},
            /// The filter elements a `filter` names with `url(#id)`, as
            /// `Core.Options.filters` takes them. The window keeps the
            /// slice, so it lives as long as the window.
            filters: []const FilterElement = &.{},
            /// The window this one belongs to, as a tool or a dialog does,
            /// which the compositor keeps it above, or null.
            parent: ?*Window = null,
            /// The icon the desktop shows where it lists the window, as
            /// `windowing.Icon` says, or null for the icon of the
            /// program's desktop file.
            icon: ?windowing.Icon = null,
        };

        /// One open window.
        pub const Window = struct {
            /// The platform's window: its size, its scale and its surface.
            platform: *Backend.Platform.Window,
            /// What the window shows: its views, their scene, and the
            /// renderer that draws it.
            content: Core.Window(Backend),
            /// Where a worker posts a wake for one of the window's views.
            queue: input.Wake = .init(notify),
            pace: Pace = .unsized,
            /// The shape the platform was last told to give the pointer.
            cursor: backend.Cursor = .default,
            /// Whether the platform was last told to hide the pointer.
            is_cursor_hidden: bool = false,
            /// What the platform's input method was last told.
            text_input: ?input.TextInput = null,
            /// What the desktop keeps of the window: the preferences it
            /// said and the answers to the requests of its bodies.
            desktop: Desktop.Window,
            /// The pop-up windows that its anchored elements show in.
            popups: overlay.Popups(Backend) = .empty,
            /// What the app asks for behind the window's page, and the
            /// radius of its corners.
            backdrop: windowing.Backdrop = .solid,
            corner_radius: f32 = 0,
            /// What the platform was last told to show there.
            shown_backdrop: windowing.Backdrop = .solid,
            /// The inspector that `App.inspect` started over the window,
            /// which takes its events first and draws over it.
            inspector: ?*Session = null,
            /// The window that shows the panel of the inspector, while its
            /// picking is on.
            panel: ?*Window = null,
            /// The window whose inspector's panel this window shows.
            inspected: ?*Window = null,

            /// Whether the platform takes a frame of this window now.
            const Pace = enum {
                /// The platform has not said the window's size yet. A frame
                /// drawn before that has nowhere to go.
                unsized,
                /// The platform said that it takes a frame.
                ready,
                /// A frame asked the platform to say when it takes the
                /// next, the renderer's present of that frame carries the
                /// request, and the platform has not said so yet.
                presenting,
                /// A frame asked the platform to say when it takes the
                /// next with a commit of the platform's own, and the
                /// platform has not said so yet.
                waiting,
            };

            /// Says that app state changed. The loop draws the window the
            /// next time the platform takes a frame of it. Call this from
            /// the thread that runs the loop.
            pub fn invalidate(window: *Window) void {
                window.content.invalidate();
            }

            /// The window's state as the compositor last configured it.
            pub fn state(window: *const Window) windowing.State {
                return window.content.core.shell.state;
            }

            /// The displays the window is on.
            pub fn displays(window: *const Window) windowing.DisplaySet {
                return window.content.core.shell.on;
            }

            /// Asks for `backdrop` behind the window's page from the next
            /// turn of the loop, which draws the window again to carry it.
            pub fn setBackdrop(window: *Window, backdrop: windowing.Backdrop) void {
                window.backdrop = backdrop;
                window.invalidate();
            }

            /// Tells the platform what the window shows behind its page,
            /// when that differs from what it was last told: what the app
            /// asks for, or `.solid` while the window's preferences ask for
            /// less transparency. A platform with no `setBackdrop` shows
            /// what it always has.
            fn showBackdrop(window: *Window) Allocator.Error!void {
                if (comptime !std.meta.hasFn(Backend.Platform.Window, "setBackdrop")) return;
                const wanted: windowing.Backdrop = if (window.content.core.preferences.is_transparency_reduced) .solid else window.backdrop;
                if (wanted == window.shown_backdrop) return;
                try window.platform.setBackdrop(wanted, window.corner_radius);
                window.shown_backdrop = wanted;
            }

            /// Gives the window the title `text`, of which it keeps a copy,
            /// as `windowing.setTitle` does from a body.
            pub fn setTitle(window: *Window, text: []const u8) Allocator.Error!void {
                try windowing.setTitleOf(&window.content.core, text);
            }

            pub fn setFullscreen(window: *Window, is_fullscreen: bool) void {
                window.content.core.shell.asked.fullscreen = is_fullscreen;
            }

            pub fn setMaximized(window: *Window, is_maximized: bool) void {
                window.content.core.shell.asked.maximized = is_maximized;
            }

            pub fn minimize(window: *Window) void {
                window.content.core.shell.asked.minimize = true;
            }

            /// Asks the compositor to show the user that the window wants
            /// attention.
            pub fn requestAttention(window: *Window) void {
                window.content.core.shell.asked.attention = true;
            }

            /// Keeps the screen awake until a `releaseAwake` for this hold,
            /// as `windowing.holdAwake` does from a body.
            pub fn holdAwake(window: *Window) void {
                windowing.holdAwakeOf(&window.content.core);
            }

            /// Lets go of one hold of `holdAwake`.
            pub fn releaseAwake(window: *Window) void {
                windowing.releaseAwakeOf(&window.content.core);
            }

            /// Rings the desktop's bell for the window.
            pub fn ringBell(window: *Window) void {
                window.content.core.shell.asked.bell = true;
            }

            /// Gives the window `icon`, of which it keeps a copy, or the
            /// icon of the program's desktop file with null, as
            /// `windowing.setIcon` does from a body.
            pub fn setIcon(window: *Window, icon: ?windowing.Icon) Allocator.Error!void {
                try windowing.setIconOf(&window.content.core, icon);
            }

            /// Asks to close the window as the compositor asks, so that its
            /// root view may keep it open.
            pub fn requestClose(window: *Window) void {
                const shell = &window.content.core.shell;
                if (shell.closing == .open) shell.closing = .asked;
            }

            /// Asks the compositor to raise the window and give it the
            /// keyboard, with the token that a `desktop.Activation` or a
            /// `desktop.Acted` brought. An empty token does nothing, and
            /// neither does a platform whose window declares no `activate`.
            pub fn activate(window: *Window, token: []const u8) Allocator.Error!void {
                if (comptime !std.meta.hasFn(Backend.Platform.Window, "activate")) return;
                if (token.len != 0) try window.platform.activate(token);
            }

            /// Makes the platform's `wait` return, from the worker's thread.
            /// `platform` holds from `openWindow` on, so reading it here
            /// races with nothing.
            fn notify(queue: *input.Wake, io: Io) void {
                _ = io;
                const window: *Window = @fieldParentPtr("queue", queue);
                window.platform.wake();
            }

            /// Tells the platform the pointer's shape when the window's
            /// pointer has another one than the platform was last told. A
            /// move or a frame may change it, and neither runs a body for it.
            fn showCursor(window: *Window) void {
                const shape = window.content.core.pointer.shape;
                if (shape != window.cursor) {
                    window.cursor = shape;
                    window.platform.setCursor(shape);
                }
                // Typing hides the pointer until it moves, on a platform
                // that can hide it.
                if (comptime !std.meta.hasFn(Backend.Platform.Window, "setCursorHidden")) return;
                const is_hidden = window.content.isPointerHidden();
                if (is_hidden == window.is_cursor_hidden) return;
                window.is_cursor_hidden = is_hidden;
                window.platform.setCursorHidden(is_hidden);
            }

            /// Waits for the platform to take the next frame, after a draw
            /// that asked for it with `requestFrameOnPresent` when
            /// `is_on_present` holds.
            fn awaitFrame(window: *Window, is_on_present: bool) void {
                if (is_on_present and backend.takePresent(&window.content.renderer)) {
                    window.pace = .presenting;
                } else {
                    // The renderer presents nothing of this frame, so no
                    // commit of its own can meet the platform's.
                    window.platform.requestFrame();
                    window.pace = .waiting;
                }
            }

            /// Draws the window's scene with `draw`, a function of its
            /// renderer, through what lays records over the scene for one
            /// draw: the inspector's `drawOver`, through which the frames of
            /// an inspected window draw too.
            fn drawOver(window: *Window, comptime draw: anytype) !void {
                const content = &window.content;
                if (window.inspector) |session| return session.drawOver(&content.core.scene, &content.renderer, draw);
                return draw(&content.renderer, &content.core.scene);
            }

            /// Gives the window the preferences the desktop said since the
            /// last call, and runs each view whose request the desktop
            /// answered, in an event pass that brings the answer.
            fn receiveDesktop(window: *Window) !void {
                if (window.desktop.takePreferences()) |preferences| window.content.setDesktopPreferences(preferences);
                while (window.desktop.takeAnswer()) |taken| {
                    var answered = taken;
                    defer answered.deinit(window.content.core.gpa);
                    try window.content.answer(&answered);
                }
            }

            /// Runs the views that workers woke since the last drain.
            fn drainWakes(window: *Window, io: Io) !void {
                var tokens: [input.Wake.capacity]input.Wake.Token = undefined;
                const drained = window.queue.drain(io, &tokens);
                if (window.inspector) |session| try session.wake(&window.content, drained) else try window.content.wake(drained);
            }

            /// Hands the platform what the window's bodies asked of it since
            /// the last call: text to put on a selection and pastes to fetch.
            /// Tells the input method where the caret is when that changed.
            /// What they asked of the desktop goes to the window's side of
            /// it, a dialog or a link, or to `app`.
            fn flush(window: *Window, app: *Self) Allocator.Error!void {
                const asked = &window.content.core.text_input;
                try asked.handOver(window.platform);
                const exchange = &window.content.core.exchange;
                if (exchange.asked.items.len != 0) {
                    const parent = desktop.windowIdentifier(window.platform);
                    for (exchange.asked.items) |*each| switch (each.request) {
                        .file, .link, .awake => try window.desktop.ask(each, parent),
                        .quit => app.quit(),
                        .claim, .notify, .withdraw, .store, .lookup, .delete => try app.request(each),
                    };
                    exchange.clear(window.content.core.gpa);
                }
                if (window.content.core.pointer.takeDragOut()) |out| try backend.startDrag(window.platform, out.offer, out.bytes);
                const wanted = asked.textInput();
                if (!std.meta.eql(wanted, window.text_input)) {
                    window.platform.setTextInput(wanted);
                    window.text_input = wanted;
                }
                if (!window.content.core.shell.asked.isEmpty()) try window.control();
                try window.showBackdrop();
            }

            /// Hands the platform what bodies asked of the window since the
            /// last flush, each kind once.
            fn control(window: *Window) Allocator.Error!void {
                const core = &window.content.core;
                const asked = core.shell.asked;
                core.shell.asked = .{};
                const platform = window.platform;
                if (asked.title) try backend.control(platform, .{ .title = core.accessible.window_name.items });
                if (asked.maximized) |is_maximized| try backend.control(platform, .{ .maximized = is_maximized });
                if (asked.fullscreen) |is_fullscreen| try backend.control(platform, .{ .fullscreen = is_fullscreen });
                if (asked.minimize) try backend.control(platform, .minimize);
                if (asked.attention) try backend.control(platform, .attention);
                if (asked.move) try backend.control(platform, .move);
                if (asked.resize) |edge| try backend.control(platform, .{ .resize = edge });
                if (asked.menu) |at| try backend.control(platform, .{ .menu = at });
                if (asked.awake) |is_awake| {
                    // A platform without the means leaves it to the desktop.
                    if (backend.keepsAwake(platform)) {
                        try backend.control(platform, .{ .awake = is_awake });
                    } else {
                        const awake: desktop.Asked = .{ .view = @fromBackingInt(0), .id = .none, .request = .{ .awake = is_awake } };
                        try window.desktop.ask(&awake, desktop.windowIdentifier(platform));
                    }
                }
                if (asked.bell) try backend.control(platform, .bell);
                if (asked.icon) {
                    try backend.control(platform, .{ .icon = core.shell.icon.icon() });
                    core.shell.icon.clearAndFree(core.gpa);
                    // The icon is state of the surface, which the commit of
                    // the next frame carries.
                    window.invalidate();
                }
            }
        };

        /// Connects to the platform, and makes what the renderers share,
        /// what the accessibility providers share, and the desktop, which
        /// starts to listen without waiting. No window is open yet.
        pub fn init(gpa: Allocator, io: Io, options: Options) !Self {
            var platform: Backend.Platform = try .init(gpa, io, options);
            errdefer platform.deinit();
            trace.mark("platform");
            // The other way round, the NVIDIA driver reports a lost surface
            // from a present while the compositor goes away, before the
            // platform can say that the connection ended.
            var renderers: RendererContext = if (RendererContext == void) {} else try .init(gpa, io);
            errdefer if (RendererContext != void) renderers.deinit();
            trace.mark("context-started");
            var providers: ProviderContext = if (ProviderContext == void) {} else try .init(gpa, io);
            errdefer if (ProviderContext != void) providers.deinit();
            const the_desktop: Desktop = try .init(gpa, io);
            return .{
                .gpa = gpa,
                .io = io,
                .platform = platform,
                .renderers = renderers,
                .providers = providers,
                .desktop = the_desktop,
                .hang = .start(gpa, io, .{}),
            };
        }

        /// Closes every window that is still open, then what the providers
        /// and the renderers share, and the platform.
        pub fn deinit(app: *Self) void {
            app.hang.stop();
            while (app.windows.items.len != 0) {
                app.closeWindow(app.windows.items[app.windows.items.len - 1]);
            }
            app.windows.deinit(app.gpa);
            app.timers.deinit(app.gpa);
            app.woken.deinit(app.gpa);
            app.desktop.deinit();
            if (ProviderContext != void) app.providers.deinit();
            if (RendererContext != void) app.renderers.deinit();
            app.platform.deinit();
            app.* = undefined;
        }

        /// Opens a window whose root view is a `Root`. The app keeps
        /// whatever `props` points at alive until the window closes. The
        /// window is the app's: it stays valid until `closeWindow`, until
        /// the user closes it during `run`, or until `deinit`.
        ///
        /// Nothing is drawn here. `run` draws the first frame when the
        /// platform says the size it gave the window, which may differ from
        /// the size asked for.
        pub fn openWindow(app: *Self, comptime Root: type, props: Root.Props, options: WindowOptions) !*Window {
            const gpa = app.gpa;
            try app.windows.ensureUnusedCapacity(gpa, 1);
            const window = try gpa.create(Window);
            errdefer gpa.destroy(window);
            const platform_window = try app.platform.openWindow(.{
                .title = options.title,
                .size = options.size,
                .app_id = options.app_id,
                .min_size = options.min_size,
                .max_size = options.max_size,
                .is_resizable = options.is_resizable,
                .decorations = options.decorations,
                .maximized = options.maximized,
                .fullscreen = options.fullscreen,
                .parent = if (options.parent) |parent| parent.platform.id() else null,
                .icon = options.icon,
            });
            errdefer app.platform.closeWindow(platform_window);
            window.* = .{ .platform = platform_window, .content = undefined, .desktop = undefined };
            window.desktop = try app.desktop.open(&window.queue);
            errdefer window.desktop.close();
            window.content = try .initContexts(gpa, app.io, .{ .renderer = &app.renderers, .accessibility = &app.providers }, windowing.Framed(Root), props, .{
                .title = options.title,
                .size = platform_window.size(),
                .scale = platform_window.scale(),
                .surface = platform_window.surface(),
                .keymap = options.keymap,
                .actions = options.actions,
                .chord_timeout = options.chord_timeout,
                .wake = &window.queue,
                .filters = options.filters,
            }, options.text);
            errdefer window.content.deinit();
            if (comptime std.meta.hasFn(Backend.Renderer, "setWake")) window.content.renderer.setWake(&window.queue);
            window.content.core.overlays.has_popups = comptime backend.hasPopups(Backend.Platform);
            const shell = &window.content.core.shell;
            shell.theme = options.theme;
            shell.is_resizable = options.is_resizable;
            shell.title_bar = options.title_bar;
            // The title went to the platform with the window.
            shell.asked = .{};
            const known = backend.displays(&app.platform);
            windowing.setDisplays(&window.content.core, known.list);
            app.displays_generation = known.generation;
            // A window opens with what the desktop has said already.
            if (window.desktop.takePreferences()) |preferences| window.content.setDesktopPreferences(preferences);
            window.backdrop = options.backdrop;
            window.corner_radius = options.corner_radius;
            try window.showBackdrop();
            app.windows.appendAssumeCapacity(window);
            return window;
        }

        /// Starts an inspector over `window`, as `inspect.Session` says:
        /// F12 picks an element and shows why it looks as it does and why
        /// its view last ran, shift+F12 outlines every box, and the sheet
        /// file that `options` names, when it names one, restyles the
        /// window whenever it changes. A window has one inspector at most,
        /// which goes with it.
        pub fn inspect(app: *Self, window: *Window, options: Session.Options) !void {
            if (window.inspector != null) return;
            const session = try Session.create(app.gpa, app.io, &window.content.core, options);
            errdefer session.destroy();
            if (options.sheet_path != null) _ = try session.load(&window.content);
            window.inspector = session;
            errdefer window.inspector = null;
            try app.showPanel(window);
        }

        /// Opens the window that shows the panel of the inspector of
        /// `window` when its picking turned on, and closes it when its
        /// picking turned off. The panel's window opens as wide as the
        /// inspector asks and as high as `window`, and the compositor
        /// places it.
        fn showPanel(app: *Self, window: *Window) !void {
            const session = window.inspector orelse return;
            if (session.is_picking == (window.panel != null)) return;
            if (window.panel) |panel| return app.closeWindow(panel);
            const panel = try app.openWindow(Session.Panel, .{ .session = session }, .{
                .title = "zui inspector",
                .size = .{ .w = session.panel_width, .h = window.platform.size().h },
                .theme = .dark,
                .parent = window,
            });
            panel.inspected = window;
            window.panel = panel;
            session.showPanel(&panel.content.core);
        }

        /// Closes `window` and destroys its views. The pointer is invalid
        /// afterwards.
        pub fn closeWindow(app: *Self, window: *Window) void {
            // The panel's window shows what the inspector reads, so it goes
            // first, and its going ends picking.
            if (window.panel) |panel| app.closeWindow(panel);
            if (window.inspected) |inspected| {
                inspected.panel = null;
                inspected.inspector.?.closePanel();
            }
            const index = std.mem.findScalar(*Window, app.windows.items, window).?;
            if (window.inspector) |session| session.destroy();
            window.popups.deinit(app.gpa, &app.platform);
            _ = app.windows.orderedRemove(index);
            // The renderer draws on the platform's surface, so it goes first.
            window.content.deinit();
            window.desktop.close();
            app.platform.closeWindow(window.platform);
            app.gpa.destroy(window);
        }

        /// Runs the app until its last window closes, or, for an app that
        /// stays, until `quit`. A request to close a window closes it,
        /// unless its root view keeps it open. The events the desktop has
        /// for the app are freed unread: a program that reads them runs
        /// with `runWith`.
        ///
        /// An app with nothing marked and no event does not wake. An error
        /// from the platform, from a view or from a renderer ends the run,
        /// and the windows stay open for `deinit`.
        pub fn run(app: *Self) !void {
            const Unread = struct {
                fn handle(_: @This(), _: *Self, _: *const desktop.Event) error{}!void {}
            };
            return app.runWith(Unread{});
        }

        /// Runs the app as `run` does, and hands each event the desktop has
        /// for it to `handler.handle(app, &event)`, on the loop's thread
        /// and between two turns of it, as `dbus.Connection.waitReply`
        /// hands its handler the messages it does not wait for. The event
        /// is freed when the handler returns, so a handler copies what it
        /// keeps. It may open and close windows, ask the desktop, and
        /// `quit`. An error from it ends the run.
        pub fn runWith(app: *Self, handler: anytype) !void {
            while (app.isRunning()) {
                try app.poll(.none);
                while (app.takeEvent()) |taken| {
                    var event = taken;
                    defer event.deinit(app.gpa);
                    try handler.handle(app, &event);
                }
            }
        }

        /// Whether `run` goes on: nothing quit the app, and it has a
        /// window, stays without one, or waits to hear whether it is the
        /// program's first instance.
        pub fn isRunning(app: *const Self) bool {
            if (app.is_quitting) return false;
            return app.windows.items.len != 0 or app.is_staying or app.is_claiming;
        }

        /// Ends `run` after the turn of the loop that is under way, from
        /// the loop's thread. The windows stay open for `deinit`.
        pub fn quit(app: *Self) void {
            app.is_quitting = true;
        }

        /// Asks the desktop for something that concerns the app and no one
        /// window, as `desktop.Request` lists: `.claim`, `.notify`,
        /// `.withdraw`, `.store`, `.lookup` and `.delete`, and `.quit`,
        /// which is `quit`. It copies `request` and returns at once. The
        /// event that answers a request about a secret carries `id`. A
        /// dialog and a link are a body's to ask, with `Ui.chooseFile` and
        /// `Ui.openLink`, and keeping the screen awake a window's, with
        /// `windowing.holdAwake`. From the first call on, the app keeps
        /// its address.
        pub fn ask(app: *Self, id: Tape.Id, asked: desktop.Request) Allocator.Error!void {
            switch (asked) {
                .file, .link, .awake => unreachable,
                .quit => app.quit(),
                .claim, .notify, .withdraw, .store, .lookup, .delete => try app.request(&.{ .view = @fromBackingInt(0), .id = id, .request = asked }),
            }
        }

        /// Hands the desktop a request of the app, and first, once, the
        /// wake that wakes the loop for its events.
        fn request(app: *Self, asked: *const desktop.Asked) Allocator.Error!void {
            if (!app.is_served) {
                app.inbox.platform = &app.platform;
                app.desktop.attach(&app.inbox.queue);
                app.is_served = true;
            }
            try app.desktop.request(asked);
            if (asked.request == .claim) app.is_claiming = true;
        }

        /// Asks for the event `.timer` with `id` once `delay` has passed,
        /// whether or not a window is open then, as `Ui.runAfter` asks for
        /// a view to run. A timer the app already has under `id` takes the
        /// new delay. The timer comes due once.
        pub fn runAfter(app: *Self, id: Tape.Id, delay: Io.Duration) Allocator.Error!void {
            const now = app.now orelse Io.Clock.awake.now(app.io);
            const deadline = now.addDuration(delay);
            for (app.timers.items) |*timer| {
                if (timer.id != id) continue;
                timer.deadline = deadline;
                return;
            }
            try app.timers.append(app.gpa, .{ .id = id, .deadline = deadline });
        }

        /// Drops the timer that `runAfter` started under `id`, if it has
        /// not come due.
        pub fn cancelTimer(app: *Self, id: Tape.Id) void {
            for (app.timers.items, 0..) |timer, index| {
                if (timer.id != id) continue;
                _ = app.timers.orderedRemove(index);
                return;
            }
        }

        /// A handle that a worker posts from any thread to bring the event
        /// `.woken` with `id` to the app's handler, with or without a
        /// window open, as `Ui.invalidator` gives one for a view. Posts
        /// that the loop has not yet taken count once. The app keeps its
        /// address from the first call on, and outlives every post.
        pub fn invalidator(app: *Self, id: Tape.Id) input.Invalidator {
            app.inbox.platform = &app.platform;
            return .{ .wake = &app.inbox.queue, .token = @fromBackingInt(@backingInt(id)) };
        }

        /// The oldest event for the app, or null: a wake a worker posted,
        /// then a timer that is due, then what the desktop told it. The
        /// caller frees it with `deinit`. A caller with a loop of its own
        /// takes them after each `poll`.
        pub fn takeEvent(app: *Self) ?desktop.Event {
            if (app.woken.items.len != 0) return .{ .woken = app.woken.orderedRemove(0) };
            if (app.timers.items.len != 0) {
                const now = app.now orelse Io.Clock.awake.now(app.io);
                for (app.timers.items, 0..) |timer, index| {
                    if (timer.deadline.nanoseconds > now.nanoseconds) continue;
                    _ = app.timers.orderedRemove(index);
                    return .{ .timer = timer.id };
                }
            }
            if (!app.is_served) return null;
            const event = app.desktop.takeEvent() orelse return null;
            switch (event) {
                .activate => app.is_claiming = false,
                .handed_over => {
                    app.is_claiming = false;
                    app.is_quitting = true;
                },
                .timer, .woken, .notification, .notification_failed, .secret => {},
            }
            return event;
        }

        /// Empties the app's wake queue and keeps the id of each wake a
        /// worker posted. The queue is emptied before the events are
        /// taken, so that a post for a later one wakes the loop again.
        fn drainInbox(app: *Self) Allocator.Error!void {
            var tokens: [input.Wake.capacity]input.Wake.Token = undefined;
            switch (app.inbox.queue.drain(app.io, &tokens)) {
                .tokens => |posted| for (posted) |token| {
                    // The desktop's wake names no id: its events wait in
                    // the desktop.
                    if (token == desktop.wake_token) continue;
                    try app.keepWoken(@fromBackingInt(@backingInt(token)));
                },
                .everything => try app.keepWoken(.none),
            }
        }

        fn keepWoken(app: *Self, id: Tape.Id) Allocator.Error!void {
            if (std.mem.findScalar(Tape.Id, app.woken.items, id) != null) return;
            try app.woken.append(app.gpa, id);
        }

        /// One turn of the loop, for a caller that has a loop of its own:
        /// sleeps in the platform until an event arrives, a window is woken
        /// or `timeout` passes, hands each event to the window it names,
        /// runs the views that workers woke, and draws the windows that need
        /// a frame when the platform takes one.
        pub fn poll(app: *Self, timeout: Io.Timeout) !void {
            app.hang.busy();
            // What the caller marked since the last turn must not wait for
            // an event.
            for (app.windows.items) |window| try window.receiveDesktop();
            try app.runTimers();
            try app.drawChanged();
            // A body may have closed the last window, and nothing is left
            // to wait for.
            if (try app.flushAll() and app.windows.items.len == 0) return;
            var envelopes: [64]input.Envelope = undefined;
            app.hang.idle();
            app.waits.begin();
            const count = try app.platform.wait(app.untilTimer(timeout), &envelopes);
            app.waits.end();
            app.hang.busy();
            app.stats.wakeups += 1;
            if (app.inbox.platform != null) try app.drainInbox();
            app.syncDisplays();
            try app.runTimers();
            for (envelopes[0..count]) |envelope| try app.deliver(envelope);
            for (app.windows.items) |window| try window.receiveDesktop();
            for (app.windows.items) |window| try window.drainWakes(app.io);
            try app.drawChanged();
            _ = try app.flushAll();
        }

        /// Hands each window's requests to the platform, then closes the
        /// windows that bodies closed, and runs the close requests that
        /// bodies made. Returns whether a window closed.
        fn flushAll(app: *Self) !bool {
            for (app.windows.items) |window| try window.flush(app);
            var closed = false;
            var i = app.windows.items.len;
            while (i != 0) {
                i -= 1;
                const window = app.windows.items[i];
                const core = &window.content.core;
                const closes = switch (core.shell.closing) {
                    .open, .kept => false,
                    .closing => true,
                    .asked => try windowing.runCloseRequest(core),
                };
                if (!closes) continue;
                app.closeWindow(window);
                closed = true;
            }
            return closed;
        }

        /// Gives every window the platform's list of displays when it
        /// changed since the windows were last given it. The platform
        /// changes it only in `wait`, so no body reads a list it freed.
        fn syncDisplays(app: *Self) void {
            const known = backend.displays(&app.platform);
            if (known.generation == app.displays_generation) return;
            app.displays_generation = known.generation;
            for (app.windows.items) |window| windowing.setDisplays(&window.content.core, known.list);
        }

        /// Hands `envelope` to the window it names.
        fn deliver(app: *Self, envelope: input.Envelope) !void {
            for (app.windows.items) |owner| {
                if (try owner.popups.deliver(&owner.content, envelope)) return;
            }
            // An event may name a window that an earlier event of the same
            // wake closed.
            const window = app.find(envelope.window) orelse return;
            app.stats.events += 1;
            if (window.inspector) |session| {
                try session.dispatch(&window.content, envelope.event);
                try app.showPanel(window);
            } else if (window.inspected) |inspected| {
                // The inspector's keys work from its panel's window too, and
                // may close it.
                if (envelope.event == .key and inspected.inspector.?.take(&inspected.content.core, envelope.event)) return app.showPanel(inspected);
                try window.content.dispatch(envelope.event);
            } else try window.content.dispatch(envelope.event);
            window.showCursor();
            switch (envelope.event) {
                .frame_ready => window.pace = .ready,
                .close_requested => if (try windowing.runCloseRequest(&window.content.core)) app.closeWindow(window),
                .resize => if (window.pace == .unsized) {
                    trace.mark("configure");
                    window.pace = .ready;
                },
                else => {},
            }
        }

        /// Draws every window that needs a frame and that the platform
        /// takes a frame of, and asks the platform to say when it takes the
        /// next. The renderer's present carries the request where the
        /// platform can leave it for one, and the platform sends it itself
        /// for a frame that no present carries.
        fn drawChanged(app: *Self) !void {
            for (app.windows.items) |window| {
                // A present that failed committed nothing, and the renderer
                // is done with its frame, so the platform may commit now.
                if (window.pace == .presenting and backend.takeMissedPresent(&window.content.renderer)) {
                    window.platform.requestFrame();
                    window.pace = .waiting;
                }
                if (window.pace != .ready or backend.isSuspended(window.platform)) continue;
                if (window.inspector) |session| try session.runFrameTimers(&window.content) else try window.content.runFrameTimers();
                const is_inspected = if (window.inspector) |session| session.needsFrame() else false;
                if (!window.content.needsFrame() and !is_inspected) {
                    if (comptime std.meta.hasFn(Backend.Renderer, "needsRedraw")) try redraw(window);
                    continue;
                }
                const is_on_present = backend.requestFrameOnPresent(window.platform);
                const undrawn = window.content.undrawn_frames;
                if (app.stats.frames == 0) trace.mark("frame-start");
                if (window.inspector) |session| try window.content.frameInspected(session) else try window.content.frame();
                app.hang.busy();
                if (app.stats.frames == 0) trace.mark("frame-end");
                window.showCursor();
                const drawn = window.content.core.stats;
                // A frame whose views all declared what they declared
                // before draws nothing.
                if (window.content.undrawn_frames == undrawn) app.stats.frames += 1;
                app.stats.views_rendered += drawn.views_rendered;
                app.stats.event_views += drawn.event_views;
                app.stats.layouts += drawn.layouts;
                app.stats.segments_painted += drawn.segments_painted;
                app.stats.records_uploaded += window.content.records_uploaded;
                app.stats.frame_requests += 1;
                window.awaitFrame(is_on_present);
            }
            for (app.windows.items) |window| try window.popups.update(app.gpa, app.io, &app.platform, window.platform, &window.content, &app.renderers);
        }

        /// Draws the last frame of `window` again, with nothing changed,
        /// when its renderer drew it on a stand-in and can now draw it on
        /// its own device, or held it and may now try it. The platform
        /// takes a frame of the window.
        fn redraw(window: *Window) !void {
            if (!window.content.renderer.needsRedraw()) return;
            const is_on_present = backend.requestFrameOnPresent(window.platform);
            trace.mark("gpu/redraw-start");
            try window.drawOver(Backend.Renderer.redraw);
            trace.mark("gpu/redraw-end");
            window.awaitFrame(is_on_present);
        }

        /// Reads the clock, and runs in each window the views whose timers
        /// are due by then.
        fn runTimers(app: *Self) !void {
            const now = app.now orelse Io.Clock.awake.now(app.io);
            for (app.windows.items) |window| {
                if (window.inspector) |session| try session.runTimers(&window.content, now) else try window.content.runTimers(now);
            }
        }

        /// `timeout`, or the first deadline of a window's timers or of the
        /// app's own when that comes sooner.
        fn untilTimer(app: *const Self, timeout: Io.Timeout) Io.Timeout {
            var first: ?Io.Timestamp = null;
            for (app.timers.items) |own| {
                if (first == null or own.deadline.nanoseconds < first.?.nanoseconds) first = own.deadline;
            }
            for (app.windows.items) |window| {
                if (window.inspector) |session| if (session.nextDeadline()) |deadline| {
                    if (first == null or deadline.nanoseconds < first.?.nanoseconds) first = deadline;
                };
                const deadline = window.content.nextDeadline() orelse continue;
                if (first == null or deadline.nanoseconds < first.?.nanoseconds) first = deadline;
            }
            const deadline = first orelse return timeout;
            const timer: Io.Timeout = if (app.now) |now|
                .{ .duration = .{ .raw = now.durationTo(deadline), .clock = .awake } }
            else
                .{ .deadline = .{ .raw = deadline, .clock = .awake } };
            const asked = timeout.toDurationFromNow(app.io) orelse return timer;
            const left = timer.toDurationFromNow(app.io).?;
            return if (asked.raw.nanoseconds < left.raw.nanoseconds) timeout else timer;
        }

        fn find(app: *const Self, id: input.WindowId) ?*Window {
            for (app.windows.items) |window| {
                if (window.platform.id() == id) return window;
            }
            return null;
        }
    };
}

const testing = std.testing;
const accessibility = @import("accessibility.zig");
const Scene = @import("scene.zig").Scene;
const Ui = @import("Ui.zig");

/// A platform that reports what a test wrote ahead of time. Each `wait`
/// returns the next wake of the script, and fails when none is left, so a
/// loop that should have ended fails its test and does not hang.
///
/// `zui.testing.Backend.Platform` never has an event, so it cannot drive a
/// loop.
const Script = struct {
    gpa: Allocator,
    /// The wakes still to come. Each is the events one `wait` returns.
    wakes: []const []const input.Envelope,
    opened: u32 = 0,
    /// The windows closed so far, oldest first.
    closed: [4]input.WindowId = undefined,
    closed_len: usize = 0,
    /// The timeout of the last `wait`.
    timeout: Io.Timeout = .none,
    known: windowing.Displays = .{},
    /// How many times the app asked `wait` to return for an event of its
    /// own, which names no window.
    wake_requests: u32 = 0,

    pub const Options = struct {
        wakes: []const []const input.Envelope = &.{},
    };

    pub const Window = struct {
        number: input.WindowId,
        logical_size: geometry.Size,
        /// How many times the app asked to hear when the next frame is due
        /// with a request that the platform commits itself.
        frame_requests: u32 = 0,
        /// How many times the app asked to hear when the next frame is due
        /// with a request that the renderer's next present carries.
        present_requests: u32 = 0,
        /// How many times something asked `wait` to return.
        wake_requests: u32 = 0,
        /// The shapes `setCursor` gave the pointer, oldest first.
        cursors: [8]backend.Cursor = undefined,
        cursors_len: usize = 0,
        /// What the app last put on each selection. It points into the
        /// window's own copy, which holds until the next copy.
        copied: std.EnumArray(input.Selection, ?[]const u8) = .initFill(null),
        /// How many times the app asked for a paste of each selection.
        paste_requests: std.EnumArray(input.Selection, u32) = .initFill(0),
        text_input: ?input.TextInput = null,
        /// How many times the app told the input method something.
        text_input_calls: u32 = 0,
        /// Whether the platform has stopped showing the window. A test sets
        /// it, and wakes the app with no event when it clears it, as a
        /// platform's `wait` returns when it shows a window again.
        is_suspended: bool = false,
        /// What the app opened the window with.
        options: backend.WindowOptions = .{},
        /// What `control` was handed, oldest first. A title points into
        /// `title`, which keeps the last one.
        requests: [16]windowing.Request = undefined,
        requests_len: usize = 0,
        title: [64]u8 = undefined,
        /// The name of the last icon by name, as `title` keeps the title.
        /// An icon by picture keeps its size and no pixels.
        icon_name: [64]u8 = undefined,
        /// Whether the window keeps the screen awake itself, which a test
        /// clears to see the request go to the desktop.
        is_keeping_awake: bool = true,
        /// What `setBackdrop` was handed, oldest first.
        backdrops: [8]Backdrop = undefined,
        backdrops_len: usize = 0,

        const Backdrop = struct { backdrop: windowing.Backdrop, corner_radius: f32 };

        pub fn setBackdrop(window: *Window, backdrop: windowing.Backdrop, corner_radius: f32) Allocator.Error!void {
            window.backdrops[window.backdrops_len] = .{ .backdrop = backdrop, .corner_radius = corner_radius };
            window.backdrops_len += 1;
        }

        /// The backdrops `setBackdrop` was handed, one for each, oldest
        /// first.
        fn backdropsGiven(window: *const Window, out: []windowing.Backdrop) []windowing.Backdrop {
            for (out[0..window.backdrops_len], window.backdrops[0..window.backdrops_len]) |*each, given| each.* = given.backdrop;
            return out[0..window.backdrops_len];
        }

        pub fn id(window: *const Window) input.WindowId {
            return window.number;
        }

        pub fn isSuspended(window: *const Window) bool {
            return window.is_suspended;
        }

        pub fn size(window: *const Window) geometry.Size {
            return window.logical_size;
        }

        pub fn scale(window: *const Window) f32 {
            _ = window;
            return 1;
        }

        pub fn surface(window: *Window) backend.Surface {
            _ = window;
            return .headless;
        }

        pub fn requestFrame(window: *Window) void {
            window.frame_requests += 1;
        }

        pub fn requestFrameOnPresent(window: *Window) void {
            window.present_requests += 1;
        }

        pub fn wake(window: *Window) void {
            window.wake_requests += 1;
        }

        pub fn setCursor(window: *Window, shape: backend.Cursor) void {
            window.cursors[window.cursors_len] = shape;
            window.cursors_len += 1;
        }

        pub fn copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void {
            window.copied.set(selection, text);
        }

        pub fn requestPaste(window: *Window, selection: input.Selection) void {
            window.paste_requests.getPtr(selection).* += 1;
        }

        pub fn setTextInput(window: *Window, text_input: ?input.TextInput) void {
            window.text_input = text_input;
            window.text_input_calls += 1;
        }

        pub fn control(window: *Window, request: windowing.Request) Allocator.Error!void {
            var kept = request;
            switch (request) {
                .title => |text| {
                    @memcpy(window.title[0..text.len], text);
                    kept = .{ .title = window.title[0..text.len] };
                },
                // The app frees its copy of the icon once it is handed over.
                .icon => |given| if (given) |icon| switch (icon) {
                    .name => |name| {
                        @memcpy(window.icon_name[0..name.len], name);
                        kept = .{ .icon = .{ .name = window.icon_name[0..name.len] } };
                    },
                    .picture => |picture| kept = .{ .icon = .{ .picture = .{ .width = picture.width, .height = picture.height, .pixels = &.{} } } },
                },
                else => {},
            }
            window.requests[window.requests_len] = kept;
            window.requests_len += 1;
        }

        pub fn keepsAwake(window: *const Window) bool {
            return window.is_keeping_awake;
        }

        /// What `control` was handed since the last call, oldest first.
        fn takeRequests(window: *Window) []const windowing.Request {
            defer window.requests_len = 0;
            return window.requests[0..window.requests_len];
        }

        /// The one request `control` was handed since the last call, and
        /// fails when there was none or more than one.
        fn takeRequest(window: *Window) !windowing.Request {
            const asked = window.takeRequests();
            try testing.expectEqual(1, asked.len);
            return asked[0];
        }

        /// What a desktop puts a dialog above, as `xdg_foreign` would name
        /// the window.
        pub fn windowIdentifier(window: *Window) []const u8 {
            _ = window;
            return "wayland:script";
        }
    };

    /// The displays a test says the platform knows.
    pub fn displays(platform: *const Script) windowing.Displays {
        return platform.known;
    }

    pub fn init(gpa: Allocator, io: Io, options: Options) !Script {
        _ = io;
        return .{ .gpa = gpa, .wakes = options.wakes };
    }

    pub fn deinit(platform: *Script) void {
        platform.* = undefined;
    }

    pub fn openWindow(platform: *Script, options: backend.WindowOptions) !*Window {
        const window = try platform.gpa.create(Window);
        window.* = .{ .number = @fromBackingInt(platform.opened), .logical_size = options.size, .options = options };
        platform.opened += 1;
        return window;
    }

    pub fn wake(platform: *Script) void {
        platform.wake_requests += 1;
    }

    pub fn closeWindow(platform: *Script, window: *Window) void {
        platform.closed[platform.closed_len] = window.number;
        platform.closed_len += 1;
        platform.gpa.destroy(window);
    }

    pub fn wait(platform: *Script, timeout: Io.Timeout, out: []input.Envelope) error{ScriptEnded}!usize {
        platform.timeout = timeout;
        if (platform.wakes.len == 0) return error.ScriptEnded;
        const events = platform.wakes[0];
        platform.wakes = platform.wakes[1..];
        @memcpy(out[0..events.len], events);
        return events.len;
    }
};

const TestBackend = @import("testing.zig").Backend;

/// The frame pipeline of the testing backend behind a platform that has
/// events.
const Scripted = struct {
    pub const Platform = Script;
    pub const Renderer = TestBackend.Renderer;
    // A window asks its backend for a text stack once windows draw text,
    // and the testing backend has one from the same change on. This holds
    // on either side of it.
    pub const Text: type = if (@hasDecl(TestBackend, "Text")) TestBackend.Text else void;
};

const TestApp = App(Scripted);

/// The testing backend's renderer, presenting each frame it draws on the
/// window's surface as the Vulkan renderer does on a window. A test makes
/// the next frame show nothing new, or says that a present failed, as the
/// Vulkan renderer's worker does once it is done with a frame whose
/// swapchain was out of date. A wrapper over `internal_renderer`, as
/// `std.testing.FailingAllocator` wraps its `internal_allocator`
/// (std/testing/FailingAllocator.zig).
const PresentingRenderer = struct {
    internal_renderer: TestBackend.Renderer,
    /// Whether the next draw presents. It goes back to true after each.
    presents_next: bool = true,
    /// Whether a draw since the last `takePresent` handed over a frame to
    /// present.
    has_present: bool = false,
    /// Whether a present failed since the last `takeMissedPresent`.
    has_missed: bool = false,

    pub fn init(gpa: Allocator, io: Io, surface: backend.Surface, size: [2]u32) !PresentingRenderer {
        return .{ .internal_renderer = try .init(gpa, io, surface, size) };
    }

    pub fn deinit(renderer: *PresentingRenderer) void {
        renderer.internal_renderer.deinit();
    }

    pub fn resize(renderer: *PresentingRenderer, size: [2]u32) !void {
        try renderer.internal_renderer.resize(size);
    }

    pub fn draw(renderer: *PresentingRenderer, drawn: *const Scene) !void {
        try renderer.internal_renderer.draw(drawn);
        defer renderer.presents_next = true;
        if (renderer.presents_next) renderer.has_present = true;
    }

    pub fn takePresent(renderer: *PresentingRenderer) bool {
        defer renderer.has_present = false;
        return renderer.has_present;
    }

    pub fn takeMissedPresent(renderer: *PresentingRenderer) bool {
        defer renderer.has_missed = false;
        return renderer.has_missed;
    }

    /// How many scenes it was handed.
    fn draws(renderer: *const PresentingRenderer) u32 {
        return renderer.internal_renderer.draws;
    }
};

/// The scripted platform, with a renderer that presents.
const Presenting = struct {
    pub const Platform = Script;
    pub const Renderer = PresentingRenderer;
    pub const Text = Scripted.Text;
};

const PresentingApp = App(Presenting);

/// The scripted platform, with the provider through which a test reads its
/// windows as a screen reader does.
const Read = struct {
    pub const Platform = Script;
    pub const Renderer = TestBackend.Renderer;
    pub const Text = Scripted.Text;
    pub const Accessibility = @import("testing/Accessibility.zig");
};

const ReadApp = App(Read);

/// A view that counts its runs and its end in a place its props point at.
const Probe = struct {
    log: ?*Log = null,

    pub const Props = struct { log: *Log };

    const Log = struct {
        runs: u32 = 0,
        ended: u32 = 0,
    };

    pub fn render(self: *Probe, ui: *Ui, props: Props) !void {
        self.log = props.log;
        props.log.runs += 1;
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x336699) }));
    }

    pub fn deinit(self: *Probe, _: Io) void {
        if (self.log) |log| log.ended += 1;
    }
};

/// A view that keeps its handle for workers where its props point, and
/// counts its runs and the runs a worker's post asked for. It shows the
/// count of the posts when `shows_woken` says, and otherwise nothing that
/// changes.
const Sleeper = struct {
    pub const Props = struct { log: *Log, shows_woken: bool = false };

    const Log = struct {
        invalidator: ?input.Invalidator = null,
        runs: u32 = 0,
        woken: u32 = 0,
    };

    pub fn render(_: *Sleeper, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        if (ui.wasWoken()) props.log.woken += 1;
        props.log.invalidator = ui.invalidator();
        const color: geometry.Color = if (props.shows_woken) .rgb(@truncate(0x336600 + props.log.woken)) else .rgb(0x336699);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = color }));
    }
};

/// A view with one button, which it counts the clicks of. The button has a
/// hover look, a pressed look and a pointing hand, and is the second record
/// of the scene. Under it is a label of the same size with an I-beam, which
/// paints nothing.
const Clicker = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        runs: u32 = 0,
        clicks: u32 = 0,
    };

    const rest: geometry.Color = .rgb(0x224466);
    const hover: geometry.Color = .rgb(0x3377aa);
    const pressed: geometry.Color = .rgb(0x113355);

    pub fn render(_: *Clicker, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .background = .rgb(0x101010) });
        defer ui.close(page);
        const button = ui.open(.{
            .id = .named("button"),
            .width = .{ .fixed = 100 },
            .height = .{ .fixed = 40 },
            .background = rest,
            .hover = .{ .background = hover },
            .active = .{ .background = pressed },
            .clickable = true,
            .focusable = true,
            .cursor = .pointer,
        });
        ui.close(button);
        if (ui.wasClicked(button)) props.log.clicks += 1;
        ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .cursor = .text }));
    }

    fn buttonColor(window: *const TestApp.Window) !geometry.Color {
        const records = try window.content.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        return records[1].color;
    }
};

fn windowId(number: u32) input.WindowId {
    return @fromBackingInt(number);
}

fn resized(window: u32, w: f32, h: f32) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .resize = .{ .size = .{ .w = w, .h = h }, .scale = 1 } } };
}

fn frameReady(window: u32) input.Envelope {
    return .{ .window = windowId(window), .event = .frame_ready };
}

fn leftButton(window: u32, x: f32, y: f32, pressed: bool) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .left, .pressed = pressed } } };
}

fn rightButton(window: u32, x: f32, y: f32, pressed: bool) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .right, .pressed = pressed } } };
}

fn closeRequested(window: u32) input.Envelope {
    return .{ .window = windowId(window), .event = .close_requested };
}

fn pointerMoved(window: u32, x: f32, y: f32) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .pointer_move = .{ .x = x, .y = y } } };
}

fn focused(window: u32, is_focused: bool) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .focus = is_focused } };
}

fn keyDown(window: u32, comptime spec: []const u8) input.Envelope {
    const keystroke = comptime input.keymap(.{.{ spec, input.actions.activate }})[0].keystroke;
    return .{ .window = windowId(window), .event = .{ .key = .{ .keystroke = keystroke, .pressed = true, .repeat = false } } };
}

/// A view with one field that takes text. It copies a line of its own on
/// the copy action and asks for a paste on the paste action while the field
/// has the focus, and keeps what a paste brings.
const Paster = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        pasted: [64]u8 = undefined,
        len: usize = 0,
    };

    pub fn render(_: *Paster, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(page);
        const node = ui.open(.{ .id = .named("field"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .focusable = true });
        defer ui.close(node);
        ui.reportCaret(node, .{ .x = 4, .y = 4, .w = 1, .h = 32 });
        if (ui.isFocused(node)) {
            if (ui.wasAction(input.actions.copy)) ui.copy(.clipboard, "from the app");
            if (ui.wasAction(input.actions.paste)) ui.requestPaste(.clipboard);
        }
        if (ui.pastedText(node)) |text| {
            @memcpy(props.log.pasted[props.log.len..][0..text.len], text);
            props.log.len += text.len;
        }
    }
};

test "the app hands the platform what bodies copy and ask to paste, and where the caret is" {
    var log: Paster.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Paster, .{ .log = &log }, .{});
    const platform = window.platform;
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(null, platform.text_input);
    try testing.expectEqual(0, platform.text_input_calls);

    // The focus turns the input method on once the frame has placed the
    // caret, which is 4 into the field that the page pads by 20.
    try wake(&app, &.{ leftButton(0, 50, 30, true), leftButton(0, 50, 30, false), frameReady(0) });
    try testing.expectEqual(geometry.Rect{ .x = 24, .y = 24, .w = 1, .h = 32 }, platform.text_input.?.caret);
    try testing.expectEqual(1, platform.text_input_calls);

    try wake(&app, &.{keyDown(0, "ctrl+c")});
    try testing.expectEqualStrings("from the app", platform.copied.get(.clipboard).?);
    try testing.expectEqual(null, platform.copied.get(.primary));
    try testing.expectEqual(0, platform.paste_requests.get(.clipboard));

    try wake(&app, &.{keyDown(0, "ctrl+v")});
    try testing.expectEqual(1, platform.paste_requests.get(.clipboard));
    try wake(&app, &.{.{ .window = windowId(0), .event = .{ .paste = .{ .selection = .clipboard, .text = "from the platform" } } }});
    try testing.expectEqualStrings("from the platform", log.pasted[0..log.len]);
    try testing.expectEqual(1, platform.paste_requests.get(.clipboard));
    // The caret stayed where it was, so the input method heard of it once.
    try testing.expectEqual(1, platform.text_input_calls);

    try wake(&app, &.{ leftButton(0, 300, 250, true), leftButton(0, 300, 250, false), frameReady(0) });
    try testing.expectEqual(null, platform.text_input);
    try testing.expectEqual(2, platform.text_input_calls);
}

/// Wakes `app`, an app on the scripted platform, once with `events`.
fn wake(app: anytype, events: []const input.Envelope) !void {
    app.platform.wakes = &.{events};
    try app.poll(.none);
}

test "nothing is drawn until the platform says the window's size" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{ .size = .{ .w = 800, .h = 600 } });

    try wake(&app, &.{});
    try wake(&app, &.{pointerMoved(0, 10, 10)});
    try testing.expectEqual(0, window.content.renderer.draws);
    try testing.expectEqual(0, log.runs);
    try testing.expectEqual(0, window.platform.frame_requests);

    // The platform gave the window another size than the one asked for.
    try wake(&app, &.{resized(0, 1280, 720)});
    try testing.expectEqual(1, window.content.renderer.draws);
    try testing.expectEqual([2]u32{ 1280, 720 }, window.content.renderer.size);
    try testing.expectEqual(1, log.runs);
    try testing.expectEqual(1, window.platform.frame_requests);
    try testing.expectEqual(Stats{ .wakeups = 3, .events = 2, .frames = 1, .views_rendered = 1, .layouts = 1, .segments_painted = 1, .frame_requests = 1 }, app.stats);

    const records = try window.content.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(1, records.len);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 1280, .h = 720 }, records[0].rect);
}

test "an event reaches the window it names and no other" {
    var logs: [2]Probe.Log = @splat(.{});
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const first = try app.openWindow(Probe, .{ .log = &logs[0] }, .{});
    const second = try app.openWindow(Probe, .{ .log = &logs[1] }, .{});

    try wake(&app, &.{resized(1, 300, 200)});
    try testing.expectEqual(0, first.content.renderer.draws);
    try testing.expectEqual(1, second.content.renderer.draws);
    try testing.expectEqual([2]u32{ 300, 200 }, second.content.renderer.size);
    try testing.expectEqual([2]u32{ 800, 600 }, first.content.renderer.size);

    try wake(&app, &.{ resized(0, 640, 480), frameReady(1) });
    try testing.expectEqual(1, first.content.renderer.draws);
    try testing.expectEqual([2]u32{ 640, 480 }, first.content.renderer.size);
    try testing.expectEqual(1, second.content.renderer.draws);
    try testing.expectEqual(.{ 1, 1 }, .{ logs[0].runs, logs[1].runs });

    // An event for a window that was never opened is dropped.
    try wake(&app, &.{resized(7, 10, 10)});
    try testing.expectEqual(3, app.stats.events);
}

test "a marked window draws at once when no frame is on its way, and then once for each frame the platform takes" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(1, renderer.draws);

    // The first frame is on its way. What is marked now waits for the
    // platform, through any number of other events.
    window.invalidate();
    try wake(&app, &.{});
    try wake(&app, &.{ pointerMoved(0, 1, 1), resized(0, 500, 300) });
    try testing.expectEqual(1, renderer.draws);
    try testing.expectEqual(1, window.platform.frame_requests);

    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual([2]u32{ 500, 300 }, renderer.size);
    try testing.expectEqual(2, window.platform.frame_requests);

    // The platform takes the next frame and nothing is marked: no frame,
    // and no request for another, so the app has nothing left to wake for.
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(2, window.platform.frame_requests);

    // Marked with no frame on its way, the window draws without waiting
    // for an event.
    window.invalidate();
    try wake(&app, &.{});
    try testing.expectEqual(3, renderer.draws);
    try testing.expectEqual(3, window.platform.frame_requests);
    try testing.expectEqual(3, log.runs);
    try testing.expectEqual(3, app.stats.frames);
}

test "what is marked is drawn before the app sleeps" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    // The platform has nothing to report, so a frame that waited for an
    // event would never be drawn.
    window.invalidate();
    app.platform.wakes = &.{};
    try testing.expectError(error.ScriptEnded, app.poll(.none));
    try testing.expectEqual(2, window.content.renderer.draws);
}

test "an idle app draws nothing, however often it wakes" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    for (0..100) |i| {
        const x: f32 = @floatFromInt(i);
        try wake(&app, &.{ pointerMoved(0, x, x), pointerMoved(0, x, x + 1) });
        try wake(&app, &.{});
    }
    try testing.expectEqual(1, window.content.renderer.draws);
    try testing.expectEqual(1, window.platform.frame_requests);
    try testing.expectEqual(1, log.runs);
    try testing.expectEqual(Stats{ .wakeups = 202, .events = 202, .frames = 1, .views_rendered = 1, .layouts = 1, .segments_painted = 1, .frame_requests = 1 }, app.stats);
}

test "a look that changes draws a frame and runs no body" {
    var log: Clicker.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Clicker, .{ .log = &log }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(Clicker.rest, try Clicker.buttonColor(window));

    try wake(&app, &.{pointerMoved(0, 50, 30)});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(Clicker.hover, try Clicker.buttonColor(window));

    // The look that changes back waits for the frame on its way.
    try wake(&app, &.{pointerMoved(0, 300, 200)});
    try testing.expectEqual(2, renderer.draws);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(3, renderer.draws);
    try testing.expectEqual(Clicker.rest, try Clicker.buttonColor(window));

    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{ pointerMoved(0, 50, 30), leftButton(0, 50, 30, true) });
    try testing.expectEqual(4, renderer.draws);
    try testing.expectEqual(Clicker.pressed, try Clicker.buttonColor(window));
    try testing.expectEqual(1, log.runs);
    try testing.expectEqual(0, app.stats.event_views);
    try testing.expectEqual(4, window.platform.frame_requests);

    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{leftButton(0, 50, 30, false)});
    try testing.expectEqual(1, log.clicks);
    try testing.expectEqual(5, renderer.draws);
    // The click changes nothing that shows, so the frame keeps the tape and
    // the records and draws the look that changed back.
    try testing.expectEqual(Stats{ .wakeups = 9, .events = 10, .frames = 5, .views_rendered = 2, .layouts = 1, .segments_painted = 1, .event_views = 1, .frame_requests = 5 }, app.stats);
}

test "a window that loses the keyboard's focus reads as inactive to a screen reader, and no body runs for it" {
    var log: Clicker.Log = .{};
    var app: ReadApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Clicker, .{ .log = &log }, .{ .title = "Clicker" });
    const provider = &window.content.accessibility;
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    // With no tool listening, the focus comes and goes for nothing.
    try wake(&app, &.{focused(0, false)});
    try wake(&app, &.{focused(0, true)});
    try testing.expectEqual(1, renderer.draws);
    try testing.expectEqual(1, app.stats.frames);
    try testing.expectEqual(1, log.runs);

    // A tool that starts listening renders every view once.
    provider.listen(true);
    try wake(&app, &.{});
    try wake(&app, &.{frameReady(0)});
    try testing.expect(provider.tree.get(accessibility.window_id).?.states.contains(.active));
    const runs = log.runs;
    const draws = renderer.draws;
    const updates = provider.updates;
    const nodes = provider.nodes;

    // The window turns inactive in an update that holds its own node alone.
    try wake(&app, &.{focused(0, false)});
    try testing.expect(!provider.tree.get(accessibility.window_id).?.states.contains(.active));
    try testing.expectEqual(updates + 1, provider.updates);
    try testing.expectEqual(nodes + 1, provider.nodes);
    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{focused(0, true)});
    try testing.expect(provider.tree.get(accessibility.window_id).?.states.contains(.active));
    try testing.expectEqual(updates + 2, provider.updates);

    try testing.expectEqual(runs, log.runs);
    try testing.expectEqual(draws, renderer.draws);
    try testing.expectEqual(0, app.stats.event_views);
}

test "the platform hears of each new pointer shape once, and no body runs for it" {
    var log: Clicker.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Clicker, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(0, window.platform.cursors_len);

    try wake(&app, &.{frameReady(0)});
    // Onto the button, about inside it, and off it to the page.
    try wake(&app, &.{ pointerMoved(0, 50, 30), pointerMoved(0, 60, 35) });
    try testing.expectEqualSlices(backend.Cursor, &.{.pointer}, window.platform.cursors[0..window.platform.cursors_len]);
    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{pointerMoved(0, 300, 200)});
    try testing.expectEqualSlices(backend.Cursor, &.{ .pointer, .default }, window.platform.cursors[0..window.platform.cursors_len]);
    // Onto the label, which has no look, so no frame is drawn.
    try wake(&app, &.{frameReady(0)});
    const draws = window.content.renderer.draws;
    try wake(&app, &.{pointerMoved(0, 50, 80)});
    try testing.expectEqualSlices(backend.Cursor, &.{ .pointer, .default, .text }, window.platform.cursors[0..window.platform.cursors_len]);
    try testing.expectEqual(draws, window.content.renderer.draws);
    try testing.expectEqual(1, log.runs);
    try testing.expectEqual(0, app.stats.event_views);
}

test "a worker's post wakes the platform, and the loop runs the view it names, which draws nothing when it shows what it showed" {
    var log: Sleeper.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Sleeper, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(1, log.runs);
    try testing.expectEqual(0, window.platform.wake_requests);

    // Two posts before the loop drains run the view once.
    log.invalidator.?.post(testing.io);
    log.invalidator.?.post(testing.io);
    try testing.expectEqual(1, window.platform.wake_requests);
    // A platform that was woken returns from `wait` with no event. The body
    // runs in an event pass and to render, and declares what it declared,
    // so the frame lays out, paints and draws nothing.
    try wake(&app, &.{});
    try testing.expectEqual(1, log.woken);
    try testing.expectEqual(1, window.content.renderer.draws);
    try testing.expectEqual(Stats{ .wakeups = 3, .events = 2, .frames = 1, .views_rendered = 2, .layouts = 1, .segments_painted = 1, .event_views = 1, .frame_requests = 2 }, app.stats);

    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{});
    try testing.expectEqual(1, log.woken);
    try testing.expectEqual(3, log.runs);
    try testing.expectEqual(1, window.content.renderer.draws);
}

test "a request to close a window closes it, destroys its views, and leaves the others" {
    var logs: [2]Probe.Log = @splat(.{});
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    _ = try app.openWindow(Probe, .{ .log = &logs[0] }, .{});
    const second = try app.openWindow(Probe, .{ .log = &logs[1] }, .{});
    try wake(&app, &.{ resized(0, 400, 300), resized(1, 400, 300) });

    // The events after the request still name the window that is gone.
    try wake(&app, &.{ closeRequested(0), pointerMoved(0, 5, 5), frameReady(0), frameReady(1) });
    try testing.expectEqualSlices(*TestApp.Window, &.{second}, app.windows.items);
    try testing.expectEqualSlices(input.WindowId, &.{windowId(0)}, app.platform.closed[0..app.platform.closed_len]);
    try testing.expectEqual(.{ 1, 0 }, .{ logs[0].ended, logs[1].ended });
    // Two resizes, the request, and the one event for the window that stays.
    try testing.expectEqual(4, app.stats.events);

    second.invalidate();
    try wake(&app, &.{});
    try testing.expectEqual(2, second.content.renderer.draws);
}

test "run returns when the last window closes" {
    var logs: [2]Probe.Log = @splat(.{});
    var app: TestApp = try .init(testing.allocator, testing.io, .{
        .wakes = &.{
            &.{ resized(0, 400, 300), resized(1, 640, 480) },
            &.{ frameReady(0), frameReady(1) },
            &.{closeRequested(1)},
            &.{pointerMoved(0, 3, 4)},
            &.{closeRequested(0)},
            // `run` must not wait again: nothing is left to wait for.
            &.{},
        },
    });
    defer app.deinit();
    _ = try app.openWindow(Probe, .{ .log = &logs[0] }, .{});
    _ = try app.openWindow(Probe, .{ .log = &logs[1] }, .{});

    try app.run();
    try testing.expectEqual(0, app.windows.items.len);
    try testing.expectEqual(1, app.platform.wakes.len);
    try testing.expectEqualSlices(input.WindowId, &.{ windowId(1), windowId(0) }, app.platform.closed[0..app.platform.closed_len]);
    try testing.expectEqual(.{ 1, 1 }, .{ logs[0].ended, logs[1].ended });
    try testing.expectEqual(Stats{ .wakeups = 5, .events = 7, .frames = 2, .views_rendered = 2, .layouts = 2, .segments_painted = 2, .frame_requests = 2 }, app.stats);
}

/// The testing backend's renderer, counting as uploaded every record of
/// each scene it draws, as a renderer that keeps a count in
/// `stats.records_uploaded` does. A wrapper over `internal_renderer`, as
/// `PresentingRenderer` is.
const UploadingRenderer = struct {
    internal_renderer: TestBackend.Renderer,
    stats: struct { records_uploaded: usize = 0 } = .{},

    pub fn init(gpa: Allocator, io: Io, surface: backend.Surface, size: [2]u32) !UploadingRenderer {
        return .{ .internal_renderer = try .init(gpa, io, surface, size) };
    }

    pub fn deinit(renderer: *UploadingRenderer) void {
        renderer.internal_renderer.deinit();
    }

    pub fn resize(renderer: *UploadingRenderer, size: [2]u32) !void {
        try renderer.internal_renderer.resize(size);
    }

    pub fn draw(renderer: *UploadingRenderer, drawn: *const Scene) !void {
        try renderer.internal_renderer.draw(drawn);
        renderer.stats.records_uploaded = 0;
        for (drawn.items.items) |item| renderer.stats.records_uploaded += item.len;
    }
};

test "the records a renderer uploads add up over the frames it draws, and a frame it does not draw adds none" {
    const Uploading = struct {
        pub const Platform = Script;
        pub const Renderer = UploadingRenderer;
        pub const Text = Scripted.Text;
    };
    var log: Probe.Log = .{};
    var app: App(Uploading) = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    // The probe paints one record.
    try testing.expectEqual(1, app.stats.records_uploaded);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(1, app.stats.records_uploaded);
    window.invalidate();
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, app.stats.records_uploaded);
    try testing.expectEqual(2, app.stats.layouts);
    try testing.expectEqual(2, app.stats.segments_painted);
}

/// A box that turns in 400 ms when `flipped` says, and counts its runs.
const Turning = struct {
    pub const Props = struct { flipped: *const bool, runs: *u32 };

    const turn: @import("style.zig").Transition = .{ .timing = .{ .eased = .{ .duration = .fromMilliseconds(400), .easing = .linear } } };

    pub fn render(_: *Turning, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .perspective = 500 });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .background = .rgb(0x3060c0), .transform = if (props.flipped.*) .rotationY(2) else null, .transition = &turn }));
    }
};

test "a transition draws a frame each time the platform takes one until it ends, and runs no body" {
    var flipped = false;
    var runs: u32 = 0;
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    app.now = .zero;
    const window = try app.openWindow(Turning, .{ .flipped = &flipped, .runs = &runs }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    flipped = true;
    window.invalidate();
    try wake(&app, &.{frameReady(0)});
    const frames = app.stats.frames;
    const before = app.stats;
    for (1..5) |step| {
        app.now = .{ .nanoseconds = @as(i96, @intCast(step)) * 100 * std.time.ns_per_ms };
        try wake(&app, &.{frameReady(0)});
        try testing.expectEqual(frames + step, app.stats.frames);
        try testing.expectEqual(before.views_rendered, app.stats.views_rendered);
        try testing.expectEqual(before.layouts, app.stats.layouts);
        try testing.expectEqual(before.segments_painted, app.stats.segments_painted);
    }
    // At 400 ms it came to rest, and the platform's next frame draws
    // nothing.
    try testing.expect(!window.content.hasFrameTimers());
    app.now = .{ .nanoseconds = 500 * std.time.ns_per_ms };
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(frames + 4, app.stats.frames);
    try testing.expectEqual(2, runs);
}

test "run with no window open returns at once" {
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    try app.run();
    try testing.expectEqual(0, app.stats.wakeups);
}

test "an error from the platform ends the run and leaves the windows open" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{ .wakes = &.{&.{resized(0, 400, 300)}} });
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});

    try testing.expectError(error.ScriptEnded, app.run());
    try testing.expectEqualSlices(*TestApp.Window, &.{window}, app.windows.items);
    try testing.expectEqual(1, window.content.renderer.draws);
    try testing.expectEqual(0, log.ended);
}

test "deinit closes the windows that are still open" {
    var logs: [2]Probe.Log = @splat(.{});
    {
        var app: TestApp = try .init(testing.allocator, testing.io, .{});
        defer app.deinit();
        _ = try app.openWindow(Probe, .{ .log = &logs[0] }, .{});
        _ = try app.openWindow(Probe, .{ .log = &logs[1] }, .{});
        try wake(&app, &.{ resized(0, 400, 300), resized(1, 400, 300) });
        try testing.expectEqual(.{ 0, 0 }, .{ logs[0].ended, logs[1].ended });
    }
    try testing.expectEqual(.{ 1, 1 }, .{ logs[0].ended, logs[1].ended });
}

test "a turn of a warm loop allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var log: Probe.Log = .{};
    var app: TestApp = try .init(failing.allocator(), testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    const cold = failing;
    try wake(&app, &.{resized(0, 400, 300)});
    // The first frame has everything to allocate, which shows that the
    // counts below would see an allocation.
    try testing.expect(failing.allocations > cold.allocations);
    try wake(&app, &.{frameReady(0)});

    const before = failing;
    for (0..3) |_| {
        window.invalidate();
        try wake(&app, &.{ pointerMoved(0, 1, 2), frameReady(0) });
    }
    try testing.expectEqual(4, window.content.renderer.draws);
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
}

fn openAndClose(gpa: Allocator) !void {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(gpa, testing.io, .{});
    defer app.deinit();
    _ = try app.openWindow(Probe, .{ .log = &log }, .{});
    const second = try app.openWindow(Probe, .{ .log = &log }, .{});
    app.closeWindow(second);
}

test "a window that fails to open leaves nothing behind" {
    try testing.checkAllAllocationFailures(testing.allocator, openAndClose, .{});
}

/// A view that counts the presses of a key bound to `save` that reach it.
const Saver = struct {
    pub const Props = struct { saves: *u32 };

    const save: input.Action = .named("test.save");

    pub fn render(_: *Saver, ui: *Ui, props: Props) !void {
        if (ui.wasAction(save)) props.saves.* += 1;
        ui.close(ui.open(.{ .width = .fill, .height = .fill }));
    }
};

fn ctrlS(window: u32) input.Envelope {
    const keystroke: input.Keystroke = .{ .key = .char('s'), .mods = .{ .ctrl = true } };
    return .{ .window = windowId(window), .event = .{ .key = .{ .keystroke = keystroke, .pressed = true, .repeat = false } } };
}

test "a window's key presses go through the keymap that openWindow gives it, and the default one otherwise" {
    var saves: [2]u32 = @splat(0);
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const keymap = input.default_keymap ++ input.keymap(.{.{ "ctrl+s", Saver.save }});
    _ = try app.openWindow(Saver, .{ .saves = &saves[0] }, .{ .keymap = &keymap });
    _ = try app.openWindow(Saver, .{ .saves = &saves[1] }, .{});

    try wake(&app, &.{ resized(0, 100, 100), resized(1, 100, 100) });
    try wake(&app, &.{ ctrlS(0), ctrlS(1) });
    try testing.expectEqual(.{ 1, 0 }, .{ saves[0], saves[1] });
}

test "a window's text system takes the options that openWindow gives it, and the defaults otherwise" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const small = try app.openWindow(Probe, .{ .log = &log }, .{ .text = .{ .line_budget = 4096 } });
    const plain = try app.openWindow(Probe, .{ .log = &log }, .{});
    try testing.expectEqual(4096, small.content.text.lines.budget);
    try testing.expectEqual((TestApp.WindowOptions{}).text.line_budget, plain.content.text.lines.budget);
}

/// A view that asks once to run after the delay its props give, and one
/// that runs at each frame for three frames. Each counts what it heard.
const Timed = struct {
    done: bool = false,
    frames: u32 = 0,

    pub const Props = struct { log: *Log, delay: ?Io.Duration = null, animate: bool = false };

    const Log = struct {
        runs: u32 = 0,
        heard: u32 = 0,
    };

    const due: Tape.Id = .named("due");

    pub fn render(self: *Timed, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        if (ui.isDue(due)) {
            props.log.heard += 1;
            self.done = true;
            self.frames += 1;
        }
        if (props.delay) |delay| {
            if (!self.done) ui.runAfter(due, delay);
        }
        if (props.animate and self.frames < 3) ui.runNextFrame(due);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(@truncate(0x336600 + props.log.runs)) }));
    }
};

test "an app whose views have no timer sleeps until an event" {
    var log: Probe.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(.none, std.meta.activeTag(app.platform.timeout));
    // The frame of the window's size asked for the next, which the
    // platform took. Nothing else is on its way to wake the loop.
    try testing.expectEqual(1, window.platform.frame_requests);
}

test "the loop sleeps until the first timer, or until the caller's timeout when that is sooner" {
    var log: Timed.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    _ = try app.openWindow(Timed, .{ .log = &log, .delay = .fromSeconds(3600) }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    const deadline = app.platform.timeout.deadline;
    try testing.expectEqual(.awake, deadline.clock);
    const left = deadline.durationFromNow(testing.io).raw;
    try testing.expect(left.toSeconds() > 3500 and left.toSeconds() <= 3600);

    const soon: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(10), .clock = .awake } };
    app.platform.wakes = &.{&.{}};
    try app.poll(soon);
    try testing.expectEqual(soon, app.platform.timeout);
    try testing.expectEqual(0, log.heard);
}

test "a timer that is due runs its view, which the next frame the platform takes draws" {
    var log: Timed.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Timed, .{ .log = &log, .delay = .zero }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(1, window.content.renderer.draws);

    // The first frame is on its way, so the view runs and waits to draw.
    try wake(&app, &.{});
    try testing.expectEqual(1, log.heard);
    try testing.expectEqual(1, window.content.renderer.draws);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, window.content.renderer.draws);
    try testing.expectEqual(3, log.runs);
    // Only the timer asked for that frame, and it asks for the next as
    // every frame does.
    try testing.expectEqual(2, window.platform.frame_requests);

    // The timer asked once, and nothing is left to wake for.
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(1, log.heard);
    try testing.expectEqual(.none, std.meta.activeTag(app.platform.timeout));
}

test "a view that asks for the next frame runs and draws once for each frame the platform takes" {
    var log: Timed.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Timed, .{ .log = &log, .animate = true }, .{});
    try wake(&app, &.{resized(0, 400, 300)});

    for (1..4) |frame| {
        // A frame timer is no reason to wake: the platform says when it
        // takes the next frame.
        try testing.expectEqual(.none, std.meta.activeTag(app.platform.timeout));
        try wake(&app, &.{});
        try testing.expectEqual(frame - 1, log.heard);
        try wake(&app, &.{frameReady(0)});
        try testing.expectEqual(frame, log.heard);
        try testing.expectEqual(frame + 1, window.content.renderer.draws);
    }
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(3, log.heard);
    try testing.expectEqual(4, window.content.renderer.draws);
    // Each frame asked for the next, the one that ended the animation too,
    // and the answer to that one found nothing to draw.
    try testing.expectEqual(4, window.platform.frame_requests);
}

/// A view that runs every period its props give, a second unless they say
/// otherwise, as a clock does, and counts its runs and its ticks.
const Ticker = struct {
    pub const Props = struct { log: *Log, period: Io.Duration = .fromSeconds(1) };

    const Log = struct {
        runs: u32 = 0,
        ticks: u32 = 0,
    };

    const tick_id: Tape.Id = .named("tick");

    pub fn render(_: *Ticker, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        if (ui.isDue(tick_id)) props.log.ticks += 1;
        ui.runEvery(tick_id, props.period);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(@truncate(0x336600 + props.log.runs)) }));
    }
};

/// Moves the clock of `app`, an app on the scripted platform, on by `by`,
/// and wakes it once with no event, as a platform does whose sleep ended at
/// a deadline.
fn tick(app: anytype, by: Io.Duration) !void {
    app.now = app.now.?.addDuration(by);
    try wake(app, &.{});
}

test "an idle clock wakes for each tick and for the platform's answer to the tick's frame" {
    var log: Ticker.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    app.now = .zero;
    const window = try app.openWindow(Ticker, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    const before = app.stats;
    const second: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(1), .clock = .awake } };
    for (1..6) |ticks| {
        // The platform sleeps until the tick, and nothing wakes it sooner.
        try testing.expectEqual(second, app.platform.timeout);
        try tick(&app, .fromSeconds(1));
        try testing.expectEqual(ticks, log.ticks);
        try testing.expectEqual(ticks + 1, window.content.renderer.draws);
        // The answer to the tick's frame draws nothing.
        try wake(&app, &.{frameReady(0)});
        try testing.expectEqual(ticks + 1, window.content.renderer.draws);
    }
    try testing.expectEqual(10, app.stats.wakeups - before.wakeups);
    try testing.expectEqual(5, app.stats.frames - before.frames);
    try testing.expectEqual(6, window.platform.frame_requests);
    try testing.expectEqual(5, app.stats.frame_requests - before.frame_requests);
}

test "a frame waits for the answer to the frame before, which the present of that frame asked for" {
    var log: Ticker.Log = .{};
    var app: PresentingApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    app.now = .zero;
    const window = try app.openWindow(Ticker, .{ .log = &log }, .{});
    const renderer = &window.content.renderer;
    const platform = window.platform;
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(1, renderer.draws());
    // The platform left the request for the present, and committed none
    // of its own.
    try testing.expectEqual(1, platform.present_requests);
    try testing.expectEqual(0, platform.frame_requests);

    // The tick runs the view, and the frame waits for the platform.
    try tick(&app, .fromSeconds(1));
    try testing.expectEqual(1, log.ticks);
    try testing.expectEqual(1, renderer.draws());
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, renderer.draws());
    try testing.expectEqual(2, platform.present_requests);
    try testing.expectEqual(0, platform.frame_requests);
    try testing.expectEqual(2, app.stats.frame_requests);
}

/// A view that runs every second, as a clock does, and shows its ticks as
/// the width of a bar, over a button whose clicks it counts.
const Watch = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        ticks: u32 = 0,
        clicks: u32 = 0,
    };

    pub fn render(_: *Watch, ui: *Ui, props: Props) !void {
        if (ui.isDue(Ticker.tick_id)) props.log.ticks += 1;
        ui.runEvery(Ticker.tick_id, .fromSeconds(1));
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const width: f32 = @floatFromInt(10 * (props.log.ticks + 1));
        ui.close(ui.open(.{ .width = .{ .fixed = width }, .height = .{ .fixed = 10 }, .background = .rgb(0x336699) }));
        const button = ui.open(.{ .id = .named("button"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .clickable = true });
        ui.close(button);
        if (ui.wasClicked(button)) props.log.clicks += 1;
    }

    /// The width of the bar in the scene that `renderer` was handed last.
    fn drawnWidth(renderer: *const PresentingRenderer) !f32 {
        const records = try renderer.internal_renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        return records[0].rect.w;
    }
};

test "a window whose frame goes unanswered draws nothing more, while its timers and input run its views and the app's other windows draw" {
    var log: Watch.Log = .{};
    var other_log: Ticker.Log = .{};
    var app: PresentingApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    app.now = .zero;
    const covered = try app.openWindow(Watch, .{ .log = &log }, .{});
    const other = try app.openWindow(Ticker, .{ .log = &other_log }, .{});
    try wake(&app, &.{ resized(0, 400, 300), resized(1, 400, 300) });
    try wake(&app, &.{ frameReady(0), frameReady(1) });

    // The tick's frame goes to the first window's surface, and from here on
    // the compositor hides that window and answers nothing of it, as cage
    // does under a newer window.
    try tick(&app, .fromSeconds(1));
    try testing.expectEqual(2, covered.content.renderer.draws());
    try testing.expectEqual(20, try Watch.drawnWidth(&covered.content.renderer));
    for (2..5) |ticks| {
        try wake(&app, &.{frameReady(1)});
        try tick(&app, .fromSeconds(1));
        try testing.expectEqual(ticks, log.ticks);
        try testing.expectEqual(ticks + 1, other.content.renderer.draws());
    }
    try wake(&app, &.{ leftButton(0, 50, 30, true), leftButton(0, 50, 30, false) });
    try testing.expectEqual(1, log.clicks);
    // Nothing more went to the hidden window's renderer or its platform.
    try testing.expectEqual(2, covered.content.renderer.draws());
    try testing.expectEqual(2, covered.platform.present_requests);
    try testing.expectEqual(0, covered.platform.frame_requests);

    // The window shows, and the compositor answers what its last present
    // carried. One frame shows what its views hold now.
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(3, covered.content.renderer.draws());
    try testing.expectEqual(50, try Watch.drawnWidth(&covered.content.renderer));
}

test "a frame that presents nothing, or whose present fails, sends its request with a commit of the platform's own" {
    var log: Probe.Log = .{};
    var app: PresentingApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{});
    const renderer = &window.content.renderer;
    const platform = window.platform;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    // A frame that shows nothing new reaches no present, so the platform
    // commits the request at once.
    renderer.presents_next = false;
    window.invalidate();
    try wake(&app, &.{});
    try testing.expectEqual(2, renderer.draws());
    try testing.expectEqual(2, platform.present_requests);
    try testing.expectEqual(1, platform.frame_requests);
    try wake(&app, &.{frameReady(0)});

    // A present that fails commits nothing either. The renderer says so
    // once it is done with the frame, which may be after the loop went to
    // sleep, and the loop then sends the request, once.
    window.invalidate();
    try wake(&app, &.{});
    try testing.expectEqual(3, renderer.draws());
    try testing.expectEqual(1, platform.frame_requests);
    renderer.has_missed = true;
    try wake(&app, &.{});
    try testing.expectEqual(2, platform.frame_requests);
    try wake(&app, &.{});
    try testing.expectEqual(2, platform.frame_requests);
    try wake(&app, &.{frameReady(0)});
    window.invalidate();
    try wake(&app, &.{});
    try testing.expectEqual(4, renderer.draws());
    try testing.expectEqual(4, platform.present_requests);
}

test "a window that declares requestFrameOnPresent takes the request, and any other gets none" {
    const Committing = struct {
        frame_requests: u32 = 0,

        pub fn requestFrame(window: *@This()) void {
            window.frame_requests += 1;
        }
    };
    var committing: Committing = .{};
    try testing.expect(!backend.requestFrameOnPresent(&committing));
    var scripted: Script.Window = .{ .number = windowId(0), .logical_size = .{ .w = 1, .h = 1 } };
    try testing.expect(backend.requestFrameOnPresent(&scripted));
    try testing.expectEqual(1, scripted.present_requests);
    try testing.expectEqual(0, scripted.frame_requests);
}

test "a timer that comes due faster than a display shows frames draws when the platform takes one" {
    var log: Ticker.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    app.now = .zero;
    const window = try app.openWindow(Ticker, .{ .log = &log, .period = .fromMilliseconds(10) }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    // Nothing is on its way, so the first tick draws at once. The next tick
    // is near, so the frame asks for the next.
    try tick(&app, .fromMilliseconds(10));
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(2, window.platform.frame_requests);
    // Ticks before the platform takes it run the view and draw nothing.
    try tick(&app, .fromMilliseconds(10));
    try tick(&app, .fromMilliseconds(10));
    try testing.expectEqual(3, log.ticks);
    try testing.expectEqual(2, renderer.draws);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(3, renderer.draws);
    try testing.expectEqual(3, window.platform.frame_requests);
}

/// A view with a scroll container 100 high that holds ten rows of 40, and
/// that counts its runs.
const Scroller = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Scroller, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 40 }, .background = .rgb(0x224466) }));
    }
};

fn scrolled(window: u32, dy: f32) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .scroll = .{ .position = .{ .x = 50, .y = 50 }, .delta = .{ .x = 0, .y = dy } } } };
}

test "a scroll draws once for each frame the platform takes, until it stops" {
    var runs: u32 = 0;
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Scroller, .{ .runs = &runs }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    // Nothing is on its way, so the first step draws at once.
    try wake(&app, &.{scrolled(0, 10)});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(2, window.platform.frame_requests);
    // The steps that come before the platform takes a frame wait for it,
    // and that frame shows them together.
    for (0..4) |step| {
        try wake(&app, &.{ scrolled(0, 10), scrolled(0, 10) });
        try testing.expectEqual(2 + step, renderer.draws);
        try wake(&app, &.{frameReady(0)});
        try testing.expectEqual(3 + step, renderer.draws);
        try testing.expectEqual(3 + step, window.platform.frame_requests);
    }
    // The scroll stopped before the platform took the next frame.
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(6, renderer.draws);
    try testing.expectEqual(6, window.platform.frame_requests);
    try testing.expectEqual(1, runs);
}

/// A view that runs every second, as a clock does, and shows how often it
/// ticked as the width of a bar: ten pixels, and ten more for each tick.
const Bar = struct {
    pub const Props = struct { log: *Ticker.Log };

    pub fn render(_: *Bar, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        if (ui.isDue(Ticker.tick_id)) props.log.ticks += 1;
        ui.runEvery(Ticker.tick_id, .fromSeconds(1));
        const width: f32 = @floatFromInt(10 * (props.log.ticks + 1));
        ui.close(ui.open(.{ .width = .{ .fixed = width }, .height = .{ .fixed = 10 }, .background = .rgb(0x336699) }));
    }

    /// The width of the bar in the scene the renderer was handed last. No
    /// look patches it, so it holds what the last frame drew.
    fn drawnWidth(window: *const TestApp.Window) !f32 {
        const records = try window.content.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        return records[0].rect.w;
    }
};

test "a suspended window draws nothing while its timers run its views, and one frame when it is shown again" {
    var log: Ticker.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    app.now = .zero;
    const window = try app.openWindow(Bar, .{ .log = &log }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(10, try Bar.drawnWidth(window));

    window.platform.is_suspended = true;
    const second: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(1), .clock = .awake } };
    for (1..6) |ticks| {
        // The loop still sleeps until each tick, and the tick runs the view.
        try testing.expectEqual(second, app.platform.timeout);
        try tick(&app, .fromSeconds(1));
        try testing.expectEqual(ticks, log.ticks);
    }
    try testing.expectEqual(1, renderer.draws);
    try testing.expectEqual(1, app.stats.frames);

    // One frame, which shows the fifth tick and asks for the next.
    window.platform.is_suspended = false;
    try wake(&app, &.{});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(60, try Bar.drawnWidth(window));
    try testing.expectEqual(2, window.platform.frame_requests);

    try wake(&app, &.{frameReady(0)});
    try tick(&app, .fromSeconds(1));
    try testing.expectEqual(3, renderer.draws);
    try testing.expectEqual(70, try Bar.drawnWidth(window));
}

test "a frame timer waits while its window is suspended, even for a frame the platform takes" {
    var log: Timed.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Timed, .{ .log = &log, .animate = true }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(1, window.platform.frame_requests);

    // A platform may still say that it takes a frame of a window it no
    // longer shows. Nothing waits on a timer, so the loop sleeps until the
    // platform has something.
    window.platform.is_suspended = true;
    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(0, log.heard);
    try testing.expectEqual(1, renderer.draws);
    try testing.expectEqual(1, window.platform.frame_requests);
    try testing.expectEqual(.none, std.meta.activeTag(app.platform.timeout));

    // The animation goes on from where it stopped, at the platform's pace.
    window.platform.is_suspended = false;
    try wake(&app, &.{});
    try testing.expectEqual(1, log.heard);
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(2, window.platform.frame_requests);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, log.heard);
    try testing.expectEqual(3, renderer.draws);
}

test "input reaches a suspended window, which draws what it changed once it is shown again" {
    var log: Clicker.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Clicker, .{ .log = &log }, .{});
    const renderer = &window.content.renderer;
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    window.platform.is_suspended = true;
    try wake(&app, &.{ pointerMoved(0, 50, 30), leftButton(0, 50, 30, true), leftButton(0, 50, 30, false) });
    try testing.expectEqual(1, log.clicks);
    try testing.expectEqual(1, renderer.draws);

    window.platform.is_suspended = false;
    try wake(&app, &.{});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(Clicker.hover, try Clicker.buttonColor(window));
    // Input comes in streams, so the frame that shows it asks for the next.
    try testing.expectEqual(2, window.platform.frame_requests);
}

test "a worker's post runs the view of a suspended window, which draws it once it is shown again" {
    var log: Sleeper.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Sleeper, .{ .log = &log, .shows_woken = true }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try wake(&app, &.{frameReady(0)});

    window.platform.is_suspended = true;
    log.invalidator.?.post(testing.io);
    try wake(&app, &.{});
    try testing.expectEqual(1, log.woken);
    try testing.expectEqual(1, window.content.renderer.draws);

    window.platform.is_suspended = false;
    try wake(&app, &.{});
    try testing.expectEqual(2, window.content.renderer.draws);
    try testing.expectEqual(1, log.woken);
}

/// A root view that guards a close while its document has unsaved changes,
/// and offers a button that closes the window and one that asks to close it
/// as the compositor does.
const Guarded = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        is_dirty: bool = false,
        /// How many close requests the body saw.
        asked: u32 = 0,
    };

    pub fn render(_: *Guarded, ui: *Ui, props: Props) !void {
        const log = props.log;
        if (windowing.wasCloseRequested(ui)) {
            log.asked += 1;
            if (log.is_dirty) {
                // The first request shows the warning, and the next one
                // goes through.
                windowing.keepOpen(ui);
                log.is_dirty = false;
            }
        }
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        const quit = ui.open(.{ .id = .named("quit"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(quit);
        if (ui.wasClicked(quit)) windowing.close(ui);
        const ask = ui.open(.{ .id = .named("ask"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(ask);
        if (ui.wasClicked(ask)) windowing.requestClose(ui);
    }
};

/// Moves the pointer to `x`, `y` of `window` and clicks the left button there.
fn pointAndClick(window: u32, x: f32, y: f32) [3]input.Envelope {
    return .{ pointerMoved(window, x, y), leftButton(window, x, y, true), leftButton(window, x, y, false) };
}

test "a close that the root view keeps open leaves the window, and the next one closes it" {
    var log: Guarded.Log = .{ .is_dirty = true };
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    _ = try app.openWindow(Guarded, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});

    try wake(&app, &.{closeRequested(0)});
    try testing.expectEqual(1, log.asked);
    try testing.expectEqual(1, app.windows.items.len);
    try testing.expectEqual(0, app.platform.closed_len);

    try wake(&app, &.{closeRequested(0)});
    try testing.expectEqual(2, log.asked);
    try testing.expectEqual(0, app.windows.items.len);
    try testing.expectEqualSlices(input.WindowId, &.{windowId(0)}, app.platform.closed[0..app.platform.closed_len]);
}

test "a body closes its window, and asks to close it as the compositor does" {
    var log: Guarded.Log = .{ .is_dirty = true };
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    _ = try app.openWindow(Guarded, .{ .log = &log }, .{});
    _ = try app.openWindow(Guarded, .{ .log = &log }, .{});
    try wake(&app, &.{ resized(0, 400, 300), resized(1, 400, 300) });

    // The button that asks runs the root's body as a close request would,
    // and the body keeps the window open the first time.
    try wake(&app, &pointAndClick(0, 150, 25));
    try testing.expectEqual(1, log.asked);
    try testing.expectEqual(2, app.windows.items.len);
    try wake(&app, &pointAndClick(0, 150, 25));
    try testing.expectEqual(2, log.asked);
    try testing.expectEqual(1, app.windows.items.len);

    // The button that closes asks nobody.
    try wake(&app, &pointAndClick(1, 50, 25));
    try testing.expectEqual(2, log.asked);
    try testing.expectEqual(0, app.windows.items.len);
    try testing.expectEqualSlices(input.WindowId, &.{ windowId(0), windowId(1) }, app.platform.closed[0..app.platform.closed_len]);
}

/// A root view with buttons that ask the platform's window for things, and
/// a child view that shows the window's state and one that shows the
/// displays.
const Controller = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        runs: u32 = 0,
        state_runs: u32 = 0,
        display_runs: u32 = 0,
        quiet_runs: u32 = 0,
        state: windowing.State = .{},
        displays: usize = 0,
        on: windowing.DisplaySet = .empty,
    };

    pub fn render(_: *Controller, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.log.runs += 1;
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        const full = ui.open(.{ .id = .named("full"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(full);
        if (ui.wasClicked(full)) {
            windowing.setFullscreen(ui, true);
            windowing.setTitle(ui, "Full");
            // The later of two requests of a kind wins.
            windowing.setFullscreen(ui, false);
            windowing.setFullscreen(ui, true);
        }
        const rest = ui.open(.{ .id = .named("rest"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(rest);
        if (ui.wasClicked(rest)) {
            windowing.setMaximized(ui, true);
            windowing.minimize(ui);
            windowing.requestAttention(ui);
            windowing.showMenu(ui, .{ .x = 75, .y = 25 });
        }
        _ = ui.mount(StateView, .{ .log = props.log }, .{ .width = .{ .fixed = 50 } });
        _ = ui.mount(DisplayView, .{ .log = props.log }, .{ .width = .{ .fixed = 50 } });
        _ = ui.mount(QuietView, .{ .log = props.log }, .{ .width = .{ .fixed = 50 } });
    }

    /// Reads nothing of the window.
    const QuietView = struct {
        pub const Props = struct { log: *Log };
        pub fn render(_: *QuietView, ui: *Ui, props: QuietView.Props) !void {
            props.log.quiet_runs += 1;
            ui.close(ui.open(.{ .height = .{ .fixed = 10 } }));
        }
    };

    const StateView = struct {
        pub const Props = struct { log: *Log };
        pub fn render(_: *StateView, ui: *Ui, props: StateView.Props) !void {
            props.log.state_runs += 1;
            props.log.state = windowing.state(ui);
            ui.close(ui.open(.{ .height = .{ .fixed = 10 } }));
        }
    };

    const DisplayView = struct {
        pub const Props = struct { log: *Log };
        pub fn render(_: *DisplayView, ui: *Ui, props: DisplayView.Props) !void {
            props.log.display_runs += 1;
            props.log.displays = windowing.displays(ui).len;
            props.log.on = windowing.windowDisplays(ui);
            ui.close(ui.open(.{ .height = .{ .fixed = 10 } }));
        }
    };
};

test "the platform hears what a body asks of its window once, after the event" {
    var log: Controller.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Controller, .{ .log = &log }, .{
        .title = "Start",
        .app_id = "dev.zui.test",
        .min_size = .{ .w = 200, .h = 100 },
        .is_resizable = false,
        .decorations = .client,
    });
    const platform = window.platform;
    try testing.expectEqualStrings("dev.zui.test", platform.options.app_id.?);
    try testing.expectEqual(geometry.Size{ .w = 200, .h = 100 }, platform.options.min_size.?);
    try testing.expect(!platform.options.is_resizable);
    try testing.expectEqual(.client, platform.options.decorations);
    try wake(&app, &.{resized(0, 400, 300)});
    // The title went with the window, and nothing was asked since.
    try testing.expectEqual(0, platform.takeRequests().len);

    try wake(&app, &pointAndClick(0, 25, 25));
    const asked = platform.takeRequests();
    try testing.expectEqual(2, asked.len);
    try testing.expectEqualStrings("Full", asked[0].title);
    try testing.expectEqual(true, asked[1].fullscreen);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(0, platform.takeRequests().len);

    try wake(&app, &pointAndClick(0, 75, 25));
    const more = platform.takeRequests();
    try testing.expectEqual(4, more.len);
    try testing.expectEqual(true, more[0].maximized);
    try testing.expectEqual(.minimize, std.meta.activeTag(more[1]));
    try testing.expectEqual(.attention, std.meta.activeTag(more[2]));
    try testing.expectEqual(geometry.Point{ .x = 75, .y = 25 }, more[3].menu);

    // The app asks outside any body, and the platform hears it at the next
    // turn of the loop.
    try window.setTitle("From the app");
    window.setMaximized(false);
    try wake(&app, &.{});
    const outside = platform.takeRequests();
    try testing.expectEqual(2, outside.len);
    try testing.expectEqualStrings("From the app", outside[0].title);
    try testing.expectEqual(false, outside[1].maximized);
}

/// A root view with three buttons in a row: one holds the screen awake, one
/// lets a hold go, and one rings the bell and gives the window an icon.
const Signaller = struct {
    pub const Props = struct {};

    pub fn render(_: *Signaller, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        const hold = ui.open(.{ .id = .named("hold"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(hold);
        if (ui.wasClicked(hold)) windowing.holdAwake(ui);
        const release = ui.open(.{ .id = .named("release"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(release);
        if (ui.wasClicked(release)) windowing.releaseAwake(ui);
        const ring = ui.open(.{ .id = .named("ring"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clickable = true });
        ui.close(ring);
        if (ui.wasClicked(ring)) {
            windowing.ringBell(ui);
            windowing.setIcon(ui, .{ .name = "media-playback-start" });
        }
    }
};

test "two holds keep the screen awake through the platform once, the last release lets it go, and a bell and an icon reach it" {
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Signaller, .{}, .{ .icon = .{ .name = "zui-start" } });
    const platform = window.platform;
    try testing.expectEqualStrings("zui-start", platform.options.icon.?.name);
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(0, platform.takeRequests().len);

    try wake(&app, &pointAndClick(0, 25, 25));
    try testing.expectEqual(true, (try platform.takeRequest()).awake);
    // A second hold asks nothing more, and one release of two lets
    // nothing go.
    try wake(&app, &pointAndClick(0, 25, 25));
    try testing.expectEqual(0, platform.takeRequests().len);
    try wake(&app, &pointAndClick(0, 75, 25));
    try testing.expectEqual(0, platform.takeRequests().len);
    try testing.expectEqual(1, window.content.core.shell.awake_holds);
    try wake(&app, &pointAndClick(0, 75, 25));
    try testing.expectEqual(false, (try platform.takeRequest()).awake);

    try wake(&app, &pointAndClick(0, 125, 25));
    const rung = platform.takeRequests();
    try testing.expectEqual(2, rung.len);
    try testing.expectEqual(.bell, std.meta.activeTag(rung[0]));
    try testing.expectEqualStrings("media-playback-start", rung[1].icon.?.name);
    // The window keeps no copy once the platform has the icon.
    try testing.expectEqual(.none, window.content.core.shell.icon.kind);

    // The app gives a picture, and then takes the icon away, which leaves
    // the desktop file's.
    const pixels: [4 * 4 * 4]u8 = @splat(0x80);
    try window.setIcon(.{ .picture = .{ .width = 4, .height = 4, .pixels = &pixels } });
    try wake(&app, &.{});
    const picture = (try platform.takeRequest()).icon.?.picture;
    try testing.expectEqual(4, picture.width);
    try testing.expectEqual(4, picture.height);
    try window.setIcon(null);
    try wake(&app, &.{});
    try testing.expectEqual(null, (try platform.takeRequest()).icon);
}

test "a window whose platform keeps nothing awake holds the screen awake through the desktop" {
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Signaller, .{}, .{});
    window.platform.is_keeping_awake = false;
    const scripted = &window.desktop;
    try wake(&app, &.{resized(0, 400, 300)});

    window.holdAwake();
    window.holdAwake();
    try wake(&app, &.{});
    try testing.expectEqual(1, scripted.asked.items.len);
    try testing.expectEqual(true, scripted.asked.items[0].request.awake);
    // The desktop holds it for the window, which it names.
    try testing.expectEqualStrings("wayland:script", scripted.parents.items[0]);
    try testing.expectEqual(0, window.platform.takeRequests().len);

    window.releaseAwake();
    window.releaseAwake();
    try wake(&app, &.{});
    try testing.expectEqual(2, scripted.asked.items.len);
    try testing.expectEqual(false, scripted.asked.items[1].request.awake);
    try testing.expectEqual(0, window.platform.takeRequests().len);
}

fn stateChanged(window: u32, state: windowing.State) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .state = state } };
}

fn displaysChanged(window: u32, ids: []const u32) input.Envelope {
    var on: windowing.DisplaySet = .empty;
    for (ids) |each| _ = on.add(@fromBackingInt(each));
    return .{ .window = windowId(window), .event = .{ .displays = on } };
}

test "the state the compositor sets runs the bodies that read the window, and no other" {
    var log: Controller.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Controller, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(.{ 1, 1, 1, 1 }, .{ log.runs, log.state_runs, log.display_runs, log.quiet_runs });

    // The root's body runs on the way to the views that read the window,
    // and the view beside them, which reads nothing of it, stays as it
    // was.
    try wake(&app, &.{ frameReady(0), stateChanged(0, .{ .fullscreen = true, .activated = true }) });
    try testing.expectEqual(.{ 2, 2, 2, 1 }, .{ log.runs, log.state_runs, log.display_runs, log.quiet_runs });
    try testing.expect(log.state.fullscreen and log.state.activated);
    try testing.expectEqual(log.state, window.state());

    // The same state again is no news.
    try wake(&app, &.{ frameReady(0), stateChanged(0, .{ .fullscreen = true, .activated = true }) });
    try testing.expectEqual(.{ 2, 2, 2, 1 }, .{ log.runs, log.state_runs, log.display_runs, log.quiet_runs });

    try wake(&app, &.{stateChanged(0, .{ .activated = true })});
    try testing.expectEqual(3, log.state_runs);
    try testing.expect(!log.state.fullscreen);
}

test "the displays reach a body, and a change of them runs it again" {
    var log: Controller.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const first: windowing.Display = .{ .id = @fromBackingInt(26), .name = "HEADLESS-1", .pixel_width = 1280, .pixel_height = 720 };
    const second: windowing.Display = .{ .id = @fromBackingInt(31), .name = "HEADLESS-2", .scale = 2 };
    app.platform.known = .{ .list = &.{first}, .generation = 1 };
    const window = try app.openWindow(Controller, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 400, 300)});
    try testing.expectEqual(1, log.displays);
    try testing.expectEqual(0, log.on.len);

    try wake(&app, &.{ frameReady(0), displaysChanged(0, &.{26}) });
    try testing.expectEqual(.{ 2, 2, 1 }, .{ log.runs, log.display_runs, log.quiet_runs });
    try testing.expectEqualSlices(windowing.DisplayId, &.{@fromBackingInt(26)}, log.on.slice());
    try testing.expect(window.displays().contains(@fromBackingInt(26)));

    // A display comes, which changes the platform's list and nothing else.
    app.platform.known = .{ .list = &.{ first, second }, .generation = 2 };
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, log.displays);
    try testing.expectEqual(3, log.display_runs);
    // The same list is no news.
    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(3, log.display_runs);

    try wake(&app, &.{ frameReady(0), displaysChanged(0, &.{ 26, 31 }) });
    try testing.expectEqual(2, log.on.len);
    try testing.expectEqual(.{ 4, 4, 1 }, .{ log.runs, log.display_runs, log.quiet_runs });
}

/// The child of the root that every test window shows under zui's title
/// bar: a box that fills what is left.
const Content = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        runs: u32 = 0,
        clicks: u32 = 0,
        asked: u32 = 0,
    };

    pub fn render(_: *Content, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.log.runs += 1;
        if (windowing.wasCloseRequested(ui)) props.log.asked += 1;
        const body = ui.open(.{ .id = .named("body"), .width = .fill, .height = .fill, .clickable = true });
        defer ui.close(body);
        if (ui.wasClicked(body)) props.log.clicks += 1;
    }
};

test "zui draws the title bar while the decorations are its own, and its bar and buttons drive the window" {
    var log: Content.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Content, .{ .log = &log }, .{ .title = "Notes" });
    const platform = window.platform;
    try wake(&app, &.{resized(0, 400, 300)});
    const plain = try window.content.renderer.records(testing.allocator);
    testing.allocator.free(plain);

    // The compositor answers that it draws no decorations.
    const client: windowing.State = .{ .decorations = .client, .activated = true };
    try wake(&app, &.{ frameReady(0), stateChanged(0, client) });
    try testing.expectEqual(2, log.runs);
    const height = windowing.TitleBar.height;
    // The root's elements are under the bar: a click on the bar does not
    // reach them, and one under it does.
    try wake(&app, &pointAndClick(0, 100, height / 2));
    try testing.expectEqual(0, log.clicks);
    try wake(&app, &pointAndClick(0, 100, height + 20));
    try testing.expectEqual(1, log.clicks);
    _ = platform.takeRequests();

    // A drag of the bar starts a move once it has gone far enough.
    try wake(&app, &.{ frameReady(0), pointerMoved(0, 100, 10), leftButton(0, 100, 10, true), pointerMoved(0, 140, 30) });
    try testing.expectEqual(.move, std.meta.activeTag((try platform.takeRequest())));
    try wake(&app, &.{ leftButton(0, 140, 30, false), frameReady(0) });
    _ = platform.takeRequests();

    // A double click maximizes, and a right click opens the window menu.
    try wake(&app, &(pointAndClick(0, 100, 10) ++ pointAndClick(0, 100, 10)));
    try testing.expectEqual(true, (try platform.takeRequest()).maximized);
    try wake(&app, &.{ pointerMoved(0, 120, 12), rightButton(0, 120, 12, true), rightButton(0, 120, 12, false) });
    try testing.expectEqual(geometry.Point{ .x = 120, .y = 12 }, (try platform.takeRequest()).menu);

    // The close button asks the root's body, which lets the window close.
    try wake(&app, &.{frameReady(0)});
    try wake(&app, &pointAndClick(0, 400 - 4 - 15, height / 2));
    try testing.expectEqual(1, log.asked);
    try testing.expectEqual(0, app.windows.items.len);
}

test "a drag of an edge resizes a window whose decorations are zui's, unless it is maximized" {
    var log: Content.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Content, .{ .log = &log }, .{ .decorations = .client });
    const platform = window.platform;
    try wake(&app, &.{ resized(0, 400, 300), stateChanged(0, .{ .decorations = .client }) });
    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{ pointerMoved(0, 399, 150), leftButton(0, 399, 150, true), pointerMoved(0, 420, 150) });
    try testing.expectEqual(windowing.ResizeEdge.right, (try platform.takeRequest()).resize);
    try testing.expectEqual(.e_resize, window.cursor);
    try wake(&app, &.{ leftButton(0, 420, 150, false), frameReady(0) });
    try wake(&app, &.{ pointerMoved(0, 399, 299), leftButton(0, 399, 299, true), pointerMoved(0, 420, 320) });
    try testing.expectEqual(windowing.ResizeEdge.bottom_right, (try platform.takeRequest()).resize);
    try wake(&app, &.{ leftButton(0, 420, 320, false), frameReady(0) });

    try wake(&app, &.{stateChanged(0, .{ .decorations = .client, .maximized = true })});
    try wake(&app, &.{ frameReady(0), pointerMoved(0, 399, 150), leftButton(0, 399, 150, true), pointerMoved(0, 420, 150) });
    try testing.expectEqual(0, platform.takeRequests().len);
}

test "a window the compositor decorates declares what its root declares" {
    var logs: [2]Content.Log = @splat(.{});
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const server = try app.openWindow(Content, .{ .log = &logs[0] }, .{});
    const client = try app.openWindow(Content, .{ .log = &logs[1] }, .{});
    try wake(&app, &.{ resized(0, 400, 300), resized(1, 400, 300), stateChanged(1, .{ .decorations = .client }) });
    const tape = server.content.core.tapeOf(Core.root);
    try testing.expectEqual(1, tape.nodes.len);
    try testing.expectEqual(1, server.content.core.views.len);
    try testing.expect(client.content.core.tapeOf(Core.root).nodes.len > 1);
    try testing.expectEqual(2, client.content.core.views.len);
}

test "a warm frame of a window with zui's title bar allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var log: Content.Log = .{};
    var app: TestApp = try .init(failing.allocator(), testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Content, .{ .log = &log }, .{ .title = "Warm" });
    try wake(&app, &.{ resized(0, 400, 300), stateChanged(0, .{ .decorations = .client, .activated = true }) });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, window.content.core.views.len);

    const active: windowing.State = .{ .decorations = .client, .activated = true };
    const backdrop: windowing.State = .{ .decorations = .client };
    // The first time the bar shows the look of a window its user does not
    // work in, it declares what no frame declared before.
    try wake(&app, &.{ frameReady(0), stateChanged(0, backdrop) });
    try wake(&app, &.{ frameReady(0), stateChanged(0, active) });

    // The root runs again, and then the title bar with it as the window
    // comes and goes: each frame declares no more than a frame before it
    // did.
    for ([_]windowing.State{ active, backdrop, active }) |state| {
        const before = failing;
        window.invalidate();
        try wake(&app, &.{ frameReady(0), stateChanged(0, state) });
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(6, window.content.renderer.draws);
}

/// A desktop that a test speaks for: it says the preferences the test gives
/// it, keeps a copy of every request with the window it names, and answers
/// a dialog when the test says.
const ScriptedDesktop = struct {
    gpa: Allocator,
    io: Io,
    /// The app's wake, once the app attached.
    wake: ?*input.Wake = null,
    /// Every request the app made, oldest first. The arena holds their
    /// strings.
    arena: std.heap.ArenaAllocator,
    asked: std.ArrayList(desktop.Asked) = .empty,
    /// The events the app has not taken, oldest first.
    events: std.ArrayList(desktop.Event) = .empty,

    pub fn init(gpa: Allocator, io: Io) error{}!ScriptedDesktop {
        return .{ .gpa = gpa, .io = io, .arena = .init(gpa) };
    }

    pub fn deinit(scripted: *ScriptedDesktop) void {
        for (scripted.events.items) |*event| event.deinit(scripted.gpa);
        scripted.events.deinit(scripted.gpa);
        scripted.asked.deinit(scripted.gpa);
        scripted.arena.deinit();
        scripted.* = undefined;
    }

    pub fn attach(scripted: *ScriptedDesktop, wake_queue: *input.Wake) void {
        scripted.wake = wake_queue;
    }

    pub fn request(scripted: *ScriptedDesktop, asked: *const desktop.Asked) Allocator.Error!void {
        var copy = asked.*;
        var secret: []u8 = undefined;
        copy.request = try asked.request.clone(scripted.arena.allocator(), &secret);
        try scripted.asked.append(scripted.gpa, copy);
    }

    pub fn takeEvent(scripted: *ScriptedDesktop) ?desktop.Event {
        if (scripted.events.items.len == 0) return null;
        return scripted.events.orderedRemove(0);
    }

    /// Tells the app `event`, as a desktop's thread does, which wakes the
    /// loop.
    fn tell(scripted: *ScriptedDesktop, event: desktop.Event) !void {
        try scripted.events.append(scripted.gpa, event);
        scripted.wake.?.post(scripted.io, desktop.wake_token);
    }

    pub fn open(scripted: *ScriptedDesktop, wake_queue: *input.Wake) Allocator.Error!Window {
        return .{ .gpa = scripted.gpa, .io = scripted.io, .wake = wake_queue, .arena = .init(scripted.gpa) };
    }

    pub const Window = struct {
        gpa: Allocator,
        io: Io,
        wake: *input.Wake,
        /// What the desktop said and the loop has not taken.
        said: ?desktop.Preferences = null,
        /// Every request the window's bodies asked, oldest first, and the
        /// identifier of the window each named. The arena holds their
        /// strings.
        arena: std.heap.ArenaAllocator,
        asked: std.ArrayList(desktop.Asked) = .empty,
        parents: std.ArrayList([]const u8) = .empty,
        answers: std.ArrayList(desktop.Answered) = .empty,

        pub fn close(window: *Window) void {
            for (window.answers.items) |*answered| answered.deinit(window.gpa);
            window.answers.deinit(window.gpa);
            window.asked.deinit(window.gpa);
            window.parents.deinit(window.gpa);
            window.arena.deinit();
            window.* = undefined;
        }

        pub fn takePreferences(window: *Window) ?desktop.Preferences {
            defer window.said = null;
            return window.said;
        }

        pub fn ask(window: *Window, asked: *const desktop.Asked, parent: []const u8) Allocator.Error!void {
            var copy = asked.*;
            var secret: []u8 = undefined;
            copy.request = try asked.request.clone(window.arena.allocator(), &secret);
            try window.asked.append(window.gpa, copy);
            try window.parents.append(window.gpa, try window.arena.allocator().dupe(u8, parent));
        }

        pub fn takeAnswer(window: *Window) ?desktop.Answered {
            if (window.answers.items.len == 0) return null;
            return window.answers.orderedRemove(0);
        }

        /// Says `preferences`, as a desktop's thread does, which wakes the
        /// loop.
        fn say(window: *Window, preferences: desktop.Preferences) void {
            window.said = preferences;
            window.wake.post(window.io, desktop.wake_token);
        }

        /// Answers the last request with `path` chosen, or cancelled when
        /// it is null.
        fn answerLast(window: *Window, path: ?[]const u8) !void {
            const asked = &window.asked.items[window.asked.items.len - 1];
            var answered: desktop.Answered = .init(asked, .cancelled);
            if (path) |chosen| {
                const bytes = try window.gpa.alloc(u8, chosen.len + 1);
                @memcpy(bytes[0..chosen.len], chosen);
                bytes[chosen.len] = 0;
                answered.answer = .{ .chosen = .{ .bytes = bytes } };
            }
            try window.answers.append(window.gpa, answered);
            window.wake.post(window.io, desktop.wake_token);
        }
    };
};

/// The scripted platform with a desktop that a test speaks for.
const Desktopped = struct {
    pub const Platform = Script;
    pub const Renderer = TestBackend.Renderer;
    pub const Text = Scripted.Text;
    pub const Desktop = ScriptedDesktop;
};

const DesktoppedApp = App(Desktopped);

/// A view with two buttons in a row: one asks for a note to open, the other
/// opens a link. It keeps what the dialog answered where its props point.
const Opener = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        runs: u32 = 0,
        woken: u32 = 0,
        chosen: [64]u8 = undefined,
        chosen_len: usize = 0,
        cancelled: u32 = 0,
        failed: u32 = 0,
    };

    const filters = [_]desktop.Filter{.{ .name = "Notes", .patterns = &.{ .{ .glob = "*.txt" }, .{ .mime = "text/plain" } } }};

    pub fn render(_: *Opener, ui: *Ui, props: Props) !void {
        const log = props.log;
        log.runs += 1;
        if (ui.wasWoken()) log.woken += 1;
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(20), .gap = 20 });
        defer ui.close(page);
        const open = ui.open(.{ .id = .named("open"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .clickable = true });
        ui.close(open);
        if (ui.wasClicked(open)) {
            var title: [32]u8 = undefined;
            // A title the body made on its stack, which is gone by the time
            // the desktop reads it.
            ui.chooseFile(.named("open"), .{ .title = std.mem.print(&title, "Open note {d}", .{log.runs}) catch unreachable, .filters = &filters });
        }
        if (ui.fileChosen(.named("open"))) |answer| switch (answer) {
            .chosen => |paths| {
                const path = paths.first();
                @memcpy(log.chosen[0..path.len], path);
                log.chosen_len = path.len;
            },
            .cancelled => log.cancelled += 1,
            .failed => log.failed += 1,
        };
        const link = ui.open(.{ .id = .named("link"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .clickable = true });
        ui.close(link);
        if (ui.wasClicked(link)) ui.openLink("https://ziglang.org/");
    }
};

fn click(window: u32, x: f32, y: f32) [2]input.Envelope {
    return .{ leftButton(window, x, y, true), leftButton(window, x, y, false) };
}

test "a body's dialog reaches the desktop above its window, and the answer reaches the body in an event pass of its own" {
    var log: Opener.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Opener, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 100 } });
    const scripted = &window.desktop;
    try wake(&app, &.{resized(0, 400, 100)});
    try testing.expectEqual(1, log.runs);

    try wake(&app, &click(0, 50, 30));
    try testing.expectEqual(1, scripted.asked.items.len);
    const asked = scripted.asked.items[0];
    // The body ran once to render and once for the click.
    try testing.expectEqualStrings("Open note 2", asked.request.file.title);
    try testing.expectEqualStrings("*.txt", asked.request.file.filters[0].patterns[0].glob);
    try testing.expectEqual(Tape.Id.named("open"), asked.id);
    try testing.expectEqualStrings("wayland:script", scripted.parents.items[0]);
    // The window handed the request over and keeps none.
    try testing.expectEqual(0, window.content.core.exchange.asked.items.len);
    try testing.expectEqual(0, log.woken);

    const posts = window.platform.wake_requests;
    try scripted.answerLast("/home/me/notes.txt");
    try testing.expectEqual(posts + 1, window.platform.wake_requests);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqualStrings("/home/me/notes.txt", log.chosen[0..log.chosen_len]);
    try testing.expectEqual(1, log.woken);

    try wake(&app, &click(0, 50, 30));
    try testing.expectEqual(2, scripted.asked.items.len);
    try scripted.answerLast(null);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(1, log.cancelled);
    try testing.expectEqual(2, log.woken);
    try testing.expectEqual(0, log.failed);
}

test "a link goes to the desktop and nothing answers it" {
    var log: Opener.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Opener, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 100 } });
    try wake(&app, &.{resized(0, 400, 100)});
    try wake(&app, &click(0, 170, 30));
    const asked = window.desktop.asked.items;
    try testing.expectEqual(1, asked.len);
    try testing.expectEqualStrings("https://ziglang.org/", asked[0].request.link);
    try testing.expectEqual(0, log.woken);
}

/// A view with a row of buttons, each of which asks one thing of the app's
/// desktop, and the last of which quits.
const Asker = struct {
    pub const Props = struct {};

    const attributes = [_]desktop.Secret.Attribute{.{ .name = "account", .value = "@me:example.org" }};
    const names = [_]Tape.Id{ .named("notify"), .named("withdraw"), .named("store"), .named("lookup"), .named("delete"), .named("quit") };

    pub fn render(_: *Asker, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(page);
        for (names, 0..) |name, index| {
            const button = ui.open(.{ .id = name, .width = .{ .fixed = 50 }, .height = .{ .fixed = 40 }, .clickable = true });
            ui.close(button);
            if (!ui.wasClicked(button)) continue;
            switch (index) {
                0 => ui.notify(.{ .id = "message", .title = "A message", .body = "from a body", .buttons = &.{.{ .label = "Open", .action = "open" }} }),
                1 => ui.withdrawNotification("message"),
                2 => ui.storeSecret(.named("token"), .{ .label = "A token", .attributes = &attributes, .bytes = "made-up" }),
                3 => ui.lookupSecret(.named("read"), &attributes),
                4 => ui.deleteSecret(.named("forget"), &attributes),
                else => ui.quit(),
            }
        }
    }

    /// A click on the button numbered `index`.
    fn press(index: f32) [2]input.Envelope {
        return click(0, 25 + 50 * index, 20);
    }
};

/// What a program hands `runWith`: it counts the events, opens a window
/// when the program is activated with none open, and quits on the action
/// `quit` of a notification.
const Handler = struct {
    log: *Probe.Log,
    activations: u32 = 0,
    handed_over: u32 = 0,
    acted: u32 = 0,
    uris: [128]u8 = undefined,
    uris_len: usize = 0,
    /// How many windows were open at each event.
    open_at: [4]usize = undefined,
    events: usize = 0,
    timers: [4]Tape.Id = undefined,
    timers_len: usize = 0,
    woken: [4]Tape.Id = undefined,
    woken_len: usize = 0,

    fn handle(handler: *Handler, app: *DesktoppedApp, event: *const desktop.Event) !void {
        handler.open_at[handler.events] = app.windows.items.len;
        handler.events += 1;
        switch (event.*) {
            .activate => |activation| {
                handler.activations += 1;
                handler.uris_len = activation.uris.bytes.len;
                @memcpy(handler.uris[0..handler.uris_len], activation.uris.bytes);
                if (app.windows.items.len == 0) _ = try app.openWindow(Probe, .{ .log = handler.log }, .{});
            },
            .handed_over => handler.handed_over += 1,
            .notification => |acted| {
                handler.acted += 1;
                if (std.mem.eql(u8, acted.action, "quit")) app.quit();
            },
            .timer => |id| {
                handler.timers[handler.timers_len] = id;
                handler.timers_len += 1;
            },
            .woken => |id| {
                handler.woken[handler.woken_len] = id;
                handler.woken_len += 1;
                if (id == Tape.Id.named("quit")) app.quit();
            },
            .notification_failed, .secret => {},
        }
    }
};

test "run ends with the last window of an app that does not stay, and goes on past it for one that does, until quit" {
    var log: Probe.Log = .{};
    const wakes: []const []const input.Envelope = &.{ &.{closeRequested(0)}, &.{}, &.{}, &.{} };
    {
        var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = wakes });
        defer app.deinit();
        _ = try app.openWindow(Probe, .{ .log = &log }, .{});
        try app.run();
        try testing.expectEqual(3, app.platform.wakes.len);
    }
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = wakes });
    defer app.deinit();
    app.is_staying = true;
    _ = try app.openWindow(Probe, .{ .log = &log }, .{});
    try app.ask(.none, .{ .notify = .{ .id = "message", .title = "A message" } });
    try testing.expectEqualStrings("A message", app.desktop.asked.items[0].request.notify.title);

    // The window closes in the first turn. The second and the third run
    // with no window, and the event that comes in the third quits.
    var handler: Handler = .{ .log = &log };
    try app.poll(.none);
    try testing.expectEqual(0, app.windows.items.len);
    try testing.expect(app.isRunning());
    try app.poll(.none);
    try testing.expectEqual(null, app.takeEvent());
    try testing.expect(app.isRunning());
    try app.desktop.tell(.{ .notification = try .init(testing.allocator, "message", "quit", "token-1") });
    try app.runWith(&handler);
    try testing.expectEqual(1, handler.acted);
    try testing.expectEqualSlices(usize, &.{0}, handler.open_at[0..handler.events]);
    try testing.expect(!app.isRunning());
    try testing.expectEqual(1, app.platform.wakes.len);
    // No turn with no window drew or ran anything.
    try testing.expectEqual(0, app.stats.frames);
    try testing.expectEqual(3, app.stats.wakeups);
}

test "an event of the desktop wakes the platform with no window open, each time one comes" {
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = &.{ &.{}, &.{} } });
    defer app.deinit();
    app.is_staying = true;
    // An app that asked nothing takes no event.
    try testing.expectEqual(null, app.takeEvent());
    try testing.expectEqual(null, app.desktop.wake);
    try app.ask(.named("read"), .{ .lookup = &Asker.attributes });
    try testing.expectEqual(Tape.Id.named("read"), app.desktop.asked.items[0].id);
    try testing.expectEqual(0, app.platform.wake_requests);

    for (1..3) |turn| {
        try app.desktop.tell(.{ .secret = .{ .id = .named("read"), .result = .missing } });
        try testing.expectEqual(turn, app.platform.wake_requests);
        try app.poll(.none);
        var event = app.takeEvent().?;
        defer event.deinit(testing.allocator);
        try testing.expectEqual(.missing, std.meta.activeTag(event.secret.result));
        try testing.expectEqual(null, app.takeEvent());
    }
}

test "a timer of the app comes due with no window open, and the loop sleeps until it and no longer" {
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = &.{ &.{}, &.{}, &.{} } });
    defer app.deinit();
    app.is_staying = true;
    const start: Io.Timestamp = .{ .nanoseconds = 1_000_000_000 };
    app.now = start;
    try app.runAfter(.named("remind"), .fromMilliseconds(500));
    try app.runAfter(.named("later"), .fromSeconds(60));
    try app.runAfter(.named("never"), .fromMilliseconds(100));
    app.cancelTimer(.named("never"));
    // A timer started again under its id takes the new delay.
    try app.runAfter(.named("later"), .fromSeconds(2));

    try app.poll(.none);
    const first: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(500), .clock = .awake } };
    try testing.expectEqual(first, app.platform.timeout);
    try testing.expectEqual(null, app.takeEvent());

    app.now = start.addDuration(.fromMilliseconds(500));
    try testing.expectEqual(desktop.Event{ .timer = .named("remind") }, app.takeEvent().?);
    try testing.expectEqual(null, app.takeEvent());
    try app.poll(.none);
    const second: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(1500), .clock = .awake } };
    try testing.expectEqual(second, app.platform.timeout);

    app.now = start.addDuration(.fromSeconds(2));
    try testing.expectEqual(desktop.Event{ .timer = .named("later") }, app.takeEvent().?);
    // With no timer left the loop sleeps until an event.
    try app.poll(.none);
    try testing.expectEqual(.none, std.meta.activeTag(app.platform.timeout));
    // Nothing asked the desktop for anything.
    try testing.expectEqual(null, app.desktop.wake);
    try testing.expectEqual(0, app.stats.frames);
}

test "a worker's post wakes the platform with no window open and reaches the handler once, with its id" {
    var log: Probe.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = &.{ &.{}, &.{} } });
    defer app.deinit();
    app.is_staying = true;
    const synced = app.invalidator(.named("synced"));
    const done = app.invalidator(.named("quit"));
    try testing.expectEqual(0, app.platform.wake_requests);
    const worker = try std.Thread.spawn(.{}, input.Invalidator.post, .{ synced, testing.io });
    worker.join();
    try testing.expectEqual(1, app.platform.wake_requests);
    // A second post before the loop takes the first asks for the same wake.
    synced.post(testing.io);
    try testing.expectEqual(1, app.platform.wake_requests);

    try app.poll(.none);
    try testing.expectEqual(desktop.Event{ .woken = .named("synced") }, app.takeEvent().?);
    try testing.expectEqual(null, app.takeEvent());

    synced.post(testing.io);
    done.post(testing.io);
    var handler: Handler = .{ .log = &log };
    try app.runWith(&handler);
    try testing.expectEqualSlices(Tape.Id, &.{ .named("synced"), .named("quit") }, handler.woken[0..handler.woken_len]);
    try testing.expect(!app.isRunning());
    try testing.expectEqual(0, app.platform.wakes.len);
    try testing.expectEqual(null, app.desktop.wake);
}

test "an app that claims its name runs with no window until it is activated, and opens its window then" {
    var log: Probe.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = &.{ &.{}, &.{closeRequested(0)}, &.{} } });
    defer app.deinit();
    try testing.expect(!app.isRunning());
    try app.ask(.none, .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{"matrix:r/room:example.org"} } });
    try testing.expectEqualStrings("matrix:r/room:example.org", app.desktop.asked.items[0].request.claim.arguments[0]);
    try testing.expect(app.isRunning());
    try app.desktop.tell(.{ .activate = try .init(testing.allocator, &.{"matrix:r/room:example.org"}, "/", "token-2", null) });

    var handler: Handler = .{ .log = &log };
    try app.runWith(&handler);
    try testing.expectEqual(1, handler.activations);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00", handler.uris[0..handler.uris_len]);
    // The window the activation opened closed in the second turn.
    try testing.expectEqual(1, app.platform.wakes.len);
    try testing.expectEqualSlices(input.WindowId, &.{windowId(0)}, app.platform.closed[0..app.platform.closed_len]);
}

test "a launch that another instance took over ends the run" {
    var log: Probe.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{ .wakes = &.{ &.{}, &.{} } });
    defer app.deinit();
    app.is_staying = true;
    try app.ask(.none, .{ .claim = .{ .id = "dev.zui.Test" } });
    try app.desktop.tell(.handed_over);
    var handler: Handler = .{ .log = &log };
    try app.runWith(&handler);
    try testing.expectEqual(1, handler.handed_over);
    try testing.expectEqual(0, handler.activations);
    try testing.expectEqual(1, app.platform.wakes.len);
}

test "what a body asks of the app's desktop reaches it once, and a body quits the app with its window open" {
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{
        .wakes = &.{ &.{resized(0, 300, 40)}, &(Asker.press(0) ++ Asker.press(1) ++ Asker.press(2)), &(Asker.press(3) ++ Asker.press(4)), &Asker.press(5), &.{} },
    });
    defer app.deinit();
    const window = try app.openWindow(Asker, .{}, .{ .size = .{ .w = 300, .h = 40 } });
    try app.run();
    try testing.expectEqual(1, app.platform.wakes.len);
    try testing.expectEqual(1, app.windows.items.len);

    const asked = app.desktop.asked.items;
    try testing.expectEqual(5, asked.len);
    try testing.expectEqualStrings("from a body", asked[0].request.notify.body);
    try testing.expectEqualStrings("open", asked[0].request.notify.buttons[0].action);
    try testing.expectEqualStrings("default", asked[0].request.notify.default_action);
    try testing.expectEqualStrings("message", asked[1].request.withdraw);
    try testing.expectEqualStrings("made-up", asked[2].request.store.bytes);
    try testing.expectEqual(Tape.Id.named("token"), asked[2].id);
    try testing.expectEqualStrings("account", asked[3].request.lookup[0].name);
    try testing.expectEqual(Tape.Id.named("read"), asked[3].id);
    try testing.expectEqualStrings("@me:example.org", asked[4].request.delete[0].value);
    // The window handed everything over, and kept no copy of the secret.
    try testing.expectEqual(0, window.content.core.exchange.asked.items.len);
    try testing.expectEqual(0, window.content.core.exchange.secrets.items.len);
    // No window's desktop heard of any of it.
    try testing.expectEqual(0, window.desktop.asked.items.len);
}

test "a backend with no desktop activates a program that claims its name, alone, and says that it keeps no secret" {
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    try app.ask(.none, .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{"matrix:r/room:example.org"} } });
    try app.ask(.named("token"), .{ .store = .{ .label = "A token", .attributes = &Asker.attributes, .bytes = "made-up" } });
    // The wake for the first event was still pending when the second came.
    try testing.expectEqual(1, app.platform.wake_requests);
    var activated = app.takeEvent().?;
    defer activated.deinit(testing.allocator);
    try testing.expectEqual(error.NoSessionBus, activated.activate.err.?);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00", activated.activate.uris.bytes);
    try testing.expect(!app.is_claiming);
    var answered = app.takeEvent().?;
    defer answered.deinit(testing.allocator);
    try testing.expectEqual(error.NoSessionBus, answered.secret.result.failed);
    try testing.expectEqual(null, app.takeEvent());
}

test "a backend with no desktop answers a dialog as failed" {
    var log: Opener.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Opener, .{ .log = &log }, .{ .size = .{ .w = 400, .h = 100 } });
    try wake(&app, &.{resized(0, 400, 100)});
    const posts = window.platform.wake_requests;
    try wake(&app, &click(0, 50, 30));
    // The answer woke the loop, which the next turn takes.
    try testing.expectEqual(posts + 1, window.platform.wake_requests);
    try wake(&app, &.{});
    try testing.expectEqual(1, log.failed);
    try testing.expectEqual(1, log.woken);
}

/// A swatch that a sheet colors by the color scheme, and beside it, when
/// its props say, a view whose body reads the preferences.
const Themed = struct {
    pub const Props = struct { log: *Log, has_reader: bool = false };

    const Log = struct {
        runs: u32 = 0,
        reader_runs: u32 = 0,
        read: desktop.Preferences = .{},
    };

    const sheet =
        \\.swatch { width: 40px; height: 40px; background-color: #ffffff }
        \\@media (prefers-color-scheme: dark) { .swatch { background-color: #101010 } }
    ;

    pub fn render(_: *Themed, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .classes = &.{.named("swatch")} }));
        if (props.has_reader) _ = ui.mount(Reader, .{ .log = props.log }, .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 } });
    }

    const Reader = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Reader, ui: *Ui, props: Reader.Props) !void {
            props.log.reader_runs += 1;
            props.log.read = ui.preferences();
            ui.close(ui.open(.{ .width = .fill, .height = .fill }));
        }
    };

    fn swatch(window: *const DesktoppedApp.Window) geometry.Color {
        return window.content.core.views.items(.tape)[0].nodes.items(.paint)[1].background;
    }
};

test "a window's backdrop reaches the platform once, and is solid while its preferences ask for less transparency" {
    var log: Themed.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Themed, .{ .log = &log }, .{ .backdrop = .blur, .corner_radius = 14 });
    var given: [8]windowing.Backdrop = undefined;
    try testing.expectEqualSlices(windowing.Backdrop, &.{.blur}, window.platform.backdropsGiven(&given));
    try testing.expectEqual(14, window.platform.backdrops[0].corner_radius);
    try wake(&app, &.{resized(0, 800, 600)});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqualSlices(windowing.Backdrop, &.{.blur}, window.platform.backdropsGiven(&given));

    window.desktop.say(.{ .is_transparency_reduced = true });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqualSlices(windowing.Backdrop, &.{ .blur, .solid }, window.platform.backdropsGiven(&given));
    // The app's choice holds over the desktop's.
    window.content.setPreferences(.{ .is_transparency_reduced = false });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqualSlices(windowing.Backdrop, &.{ .blur, .solid, .blur }, window.platform.backdropsGiven(&given));

    window.setBackdrop(.see_through);
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqualSlices(windowing.Backdrop, &.{ .blur, .solid, .blur, .see_through }, window.platform.backdropsGiven(&given));
}

test "a solid window tells the platform nothing of its backdrop" {
    var log: Themed.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Themed, .{ .log = &log }, .{});
    try wake(&app, &.{resized(0, 800, 600)});
    window.desktop.say(.{ .is_transparency_reduced = true });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(0, window.platform.backdrops_len);
}

test "the desktop's preferences restyle a sheet with no body run, and an app's choice holds over them" {
    var log: Themed.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Themed, .{ .log = &log }, .{});
    try window.content.setSheet(Themed.sheet, null);
    try wake(&app, &.{resized(0, 800, 600)});
    try testing.expectEqual(geometry.Color.rgb(0xffffff), Themed.swatch(window));
    try testing.expectEqual(1, log.runs);

    window.desktop.say(.{ .color_scheme = .dark });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(geometry.Color.rgb(0x101010), Themed.swatch(window));
    try testing.expectEqual(0, window.content.core.stats.views_rendered);

    // The app chooses light, which holds while the desktop changes what it
    // says.
    window.content.setPreferences(.{ .color_scheme = .light });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(geometry.Color.rgb(0xffffff), Themed.swatch(window));
    window.desktop.say(.{ .color_scheme = .dark, .is_motion_reduced = true });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(geometry.Color.rgb(0xffffff), Themed.swatch(window));
    try testing.expect(window.content.core.preferences.is_motion_reduced);

    // An empty choice follows the desktop again.
    window.content.setPreferences(.{});
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(geometry.Color.rgb(0x101010), Themed.swatch(window));
    try testing.expectEqual(1, log.runs);
}

test "a change of the desktop's preferences runs the bodies that read them, and a repeat of them runs none" {
    var log: Themed.Log = .{};
    var app: DesktoppedApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Themed, .{ .log = &log, .has_reader = true }, .{});
    try wake(&app, &.{resized(0, 800, 600)});
    try testing.expectEqual(1, log.reader_runs);

    window.desktop.say(.{ .color_scheme = .dark, .accent_color = .rgb(0x3584e4) });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, log.reader_runs);
    try testing.expectEqual(.dark, log.read.color_scheme);
    try testing.expectEqual(geometry.Color.rgb(0x3584e4), log.read.accent_color.?);

    const runs = log.runs;
    window.desktop.say(.{ .color_scheme = .dark, .accent_color = .rgb(0x3584e4) });
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(2, log.reader_runs);
    try testing.expectEqual(runs, log.runs);
}

/// The testing backend's renderer, as one that draws a window's frames on
/// a stand-in until its own device is up, as the native renderer draws on
/// the CPU while the GPU's driver loads, and then draws the last of them
/// again in `redraw`. A test says when the device is up. Each draw keeps
/// how many records the scene it was handed lays over the window's views
/// for that draw, which the window takes off after it. A wrapper over
/// `internal_renderer`, as `PresentingRenderer` is.
const StandInRenderer = struct {
    internal_renderer: TestBackend.Renderer,
    /// Whether the device is up, which a test sets.
    is_up: bool = false,
    /// Whether the last frame was drawn on the stand-in, and not again.
    has_stand_in_frame: bool = false,
    /// The records laid over the views in the last draw, and in the last
    /// redraw, or null before the first redraw.
    drawn_over: usize = 0,
    redrawn_over: ?usize = null,

    pub fn init(gpa: Allocator, io: Io, surface: backend.Surface, size: [2]u32) !StandInRenderer {
        return .{ .internal_renderer = try .init(gpa, io, surface, size) };
    }

    pub fn deinit(renderer: *StandInRenderer) void {
        renderer.internal_renderer.deinit();
    }

    pub fn resize(renderer: *StandInRenderer, size: [2]u32) !void {
        try renderer.internal_renderer.resize(size);
    }

    pub fn draw(renderer: *StandInRenderer, drawn: *const Scene) !void {
        try renderer.internal_renderer.draw(drawn);
        renderer.drawn_over = laidOver(drawn);
        renderer.has_stand_in_frame = !renderer.is_up;
    }

    pub fn setWake(renderer: *StandInRenderer, wake_queue: *input.Wake) void {
        _ = renderer;
        _ = wake_queue;
    }

    pub fn needsRedraw(renderer: *StandInRenderer) bool {
        return renderer.has_stand_in_frame and renderer.is_up;
    }

    pub fn redraw(renderer: *StandInRenderer, drawn: *const Scene) !void {
        try renderer.internal_renderer.draw(drawn);
        renderer.redrawn_over = laidOver(drawn);
        renderer.has_stand_in_frame = false;
    }

    /// The records of `drawn` in segments that no view paints: those an
    /// inspector laid over the scene, whose generations start at `1 << 31`.
    fn laidOver(drawn: *const Scene) usize {
        var total: usize = 0;
        for (drawn.items.items) |item| {
            if (drawn.segments.items[item.segment].generation >= 1 << 31) total += item.len;
        }
        return total;
    }
};

/// The scripted platform, with a renderer that draws on a stand-in first.
const StandIn = struct {
    pub const Platform = Script;
    pub const Renderer = StandInRenderer;
    pub const Text = Scripted.Text;
};

const StandInApp = App(StandIn);

/// Whether a text of the views of `window` holds `needle`.
fn shows(window: anytype, needle: []const u8) bool {
    for (window.content.core.views.items(.tape)) |*tape| {
        for (tape.texts.items) |text| {
            if (std.mem.find(u8, tape.textBytes(text), needle) != null) return true;
        }
    }
    return false;
}

test "F12 opens the inspector's panel in a window of its own, the inspected one keeps its whole width, and closing the panel's window ends picking" {
    var log: Probe.Log = .{};
    var app: StandInApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{ .size = .{ .w = 800, .h = 600 } });
    window.content.renderer.is_up = true;
    try app.inspect(window, .{});
    try wake(&app, &.{resized(0, 800, 600)});
    try testing.expectEqual(1, app.platform.opened);

    try wake(&app, &.{keyDown(0, "f12")});
    try testing.expect(window.inspector.?.is_picking);
    try testing.expectEqual(2, app.platform.opened);
    const panel = window.panel.?;
    try testing.expectEqualStrings("zui inspector", panel.platform.options.title);
    try testing.expectEqual(geometry.Size{ .w = 460, .h = 600 }, panel.platform.options.size);
    // It belongs to the inspected window, which the compositor keeps it
    // above.
    try testing.expectEqual(windowId(0), panel.platform.options.parent.?);
    try wake(&app, &.{resized(1, 460, 600)});
    try testing.expect(shows(panel, "zui inspector"));
    try testing.expect(shows(panel, "Point at an element, and press to select it."));
    // The inspected window draws its views at its whole width, with
    // nothing of the panel over them, and runs no body for it.
    try wake(&app, &.{ frameReady(0), frameReady(1), pointerMoved(0, 700, 300) });
    try testing.expectEqual(800, window.content.core.scene.viewport.w);
    try testing.expectEqual(1, window.content.renderer.drawn_over);
    try testing.expectEqual(1, log.runs);
    try testing.expect(shows(panel, "under the pointer:"));

    try wake(&app, &.{closeRequested(1)});
    try testing.expectEqual(windowId(1), app.platform.closed[0]);
    try testing.expectEqual(null, window.panel);
    try testing.expect(!window.inspector.?.is_picking);
    try testing.expectEqual(1, app.windows.items.len);

    // F12 opens it again, and F12 in the panel's window closes it.
    try wake(&app, &.{keyDown(0, "f12")});
    try testing.expectEqual(3, app.platform.opened);
    try wake(&app, &.{keyDown(2, "f12")});
    try testing.expectEqual(windowId(2), app.platform.closed[1]);
    try testing.expect(!window.inspector.?.is_picking);

    // The panel's window goes with the window it inspects.
    try wake(&app, &.{keyDown(0, "f12")});
    try testing.expectEqual(2, app.windows.items.len);
    app.closeWindow(window);
    try testing.expectEqual(0, app.windows.items.len);
}

test "the redraw of a frame drawn on a stand-in lays over the scene what the frame laid, as an inspector's outlines" {
    var log: Probe.Log = .{};
    var app: StandInApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Probe, .{ .log = &log }, .{ .size = .{ .w = 800, .h = 600 } });
    try app.inspect(window, .{ .is_outlined = true });
    try wake(&app, &.{resized(0, 800, 600)});
    const renderer = &window.content.renderer;
    try testing.expect(renderer.drawn_over != 0);
    try testing.expectEqual(null, renderer.redrawn_over);

    renderer.is_up = true;
    try wake(&app, &.{frameReady(0)});
    try testing.expectEqual(renderer.drawn_over, renderer.redrawn_over.?);
    try testing.expectEqual(1, log.runs);
}
