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
//! After a frame the loop asks the platform to say when it takes the next
//! only while the window moves: a view waits for the next frame, the window
//! still needs one, input or a worker's wake reached it, or a timer comes
//! due again sooner than a display shows frames. Until the platform says
//! so, the window draws nothing. So a window that changes while nothing is
//! on its way draws at once, a window that moves draws once for each frame
//! the platform shows, and a window the platform does not show stops
//! drawing what moves. When the moving ends the platform says once more
//! that it is ready, and from then on the loop sleeps until the next event.
//!
//! A view's timers wake the loop too. Each turn reads the clock and runs the
//! views whose timers are due, the platform's `wait` sleeps no longer than
//! the first deadline, and a view that asked for the next frame runs when
//! the platform takes one. A frame that only a slower timer asked for asks
//! the platform for nothing, so the platform's answer does not wake the
//! loop again: a window whose views wait on such a timer wakes once each
//! time it comes due, and an app with no timer and no input does not wake.
//!
//! A window that the platform says is suspended, because nobody sees it,
//! draws nothing: no frame would show, and a present could wait for a frame
//! that the platform does not take. Its timers, wakes and input still run
//! its views, and a frame timer waits with what they ask to draw. When the
//! platform shows the window again, `wait` returns, and the window draws
//! one frame with what its views hold then. A platform that cannot say so
//! shows every window, so a hidden one goes on drawing its ticks. A driver
//! whose present waits for the compositor to take the frame before then
//! stops the loop until the window shows again, as the test of a covered
//! window in backend/wayland/Window.zig says.
//!
//! Each window has a queue where workers post wakes for its views. A post
//! makes the platform's `wait` return, and the loop drains every window's
//! queue after each `wait`, because the platform does not say which window
//! was woken.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("backend.zig");
const geometry = @import("geometry.zig");
const input = @import("input.zig");
const TextSystem = @import("text.zig").System;
const Core = @import("Window.zig");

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
    /// How many frames asked the platform to say when it takes the next.
    frame_requests: u64 = 0,
};

/// A timer that comes due again sooner than this after a frame moves the
/// window as an animation does, and its frames wait for the platform.
/// Displays show at least 20 frames a second, so a slower timer never draws
/// faster than one, and it asks the platform for nothing.
const motion_period: Io.Duration = .fromMilliseconds(50);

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
        /// The open windows, oldest first.
        windows: std.ArrayList(*Window) = .empty,
        stats: Stats = .{},
        /// The time that the timers of every window count on. Null reads
        /// `Io.Clock.awake` at each turn of the loop. A caller whose loop
        /// keeps its own time, as a test does, sets it and moves it, and
        /// the platform then sleeps for what is left until the first
        /// deadline by that time.
        now: ?Io.Timestamp = null,

        pub const Options = Backend.Platform.Options;
        const RendererContext = Core.Window(Backend).RendererContext;
        const ProviderContext: type = Core.Window(Backend).AccessibilityContext;

        /// What `openWindow` takes: what the platform opens the window
        /// with, the bindings that its key presses go through, and the
        /// options of the text system that shapes and draws its text, whose
        /// type depends on the backend's text stack.
        pub const WindowOptions = struct {
            title: []const u8 = "zui",
            /// The size to ask for, in logical pixels.
            size: geometry.Size = .{ .w = 800, .h = 600 },
            /// The window keeps the slice, so it lives as long as the
            /// window.
            keymap: []const input.Binding = &input.default_keymap,
            text: TextSystem(Backend.Text).Options = .{},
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
            /// Whether an event, a worker's wake or `invalidate` left the
            /// window needing a frame since its last one. Input comes in
            /// streams, so the frame that shows it asks for the next.
            has_input: bool = false,
            /// The shape the platform was last told to give the pointer.
            cursor: backend.Cursor = .default,
            /// What the platform's input method was last told.
            text_input: ?input.TextInput = null,

            /// Whether the platform takes a frame of this window now.
            const Pace = enum {
                /// The platform has not said the window's size yet. A frame
                /// drawn before that has nowhere to go.
                unsized,
                /// The platform said that it takes a frame, or the last
                /// frame asked it for none.
                ready,
                /// A frame asked the platform to say when it takes the
                /// next, and the platform has not said so yet.
                waiting,
            };

            /// Says that app state changed. The loop draws the window the
            /// next time the platform takes a frame of it. Call this from
            /// the thread that runs the loop.
            pub fn invalidate(window: *Window) void {
                window.content.invalidate();
                window.has_input = true;
            }

            /// Whether the frame just drawn leaves the window moving, so
            /// that its next frame waits for the platform.
            fn isMoving(window: *Window) bool {
                const content = &window.content;
                if (window.has_input or content.hasFrameTimers() or content.needsFrame()) return true;
                const deadline = content.nextDeadline() orelse return false;
                return content.core.now.durationTo(deadline).nanoseconds < motion_period.nanoseconds;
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
                if (shape == window.cursor) return;
                window.cursor = shape;
                window.platform.setCursor(shape);
            }

            /// Runs the views that workers woke since the last drain.
            fn drainWakes(window: *Window, io: Io) !void {
                var tokens: [input.Wake.capacity]input.Wake.Token = undefined;
                const drained = window.queue.drain(io, &tokens);
                try window.content.wake(drained);
                const woken = switch (drained) {
                    .tokens => |posted| posted.len != 0,
                    .everything => true,
                };
                if (woken and window.content.needsFrame()) window.has_input = true;
            }

            /// Hands the platform what the window's bodies asked of it since
            /// the last call: text to put on a selection and pastes to fetch.
            /// Tells the input method where the caret is when that changed.
            fn flush(window: *Window) Allocator.Error!void {
                const asked = &window.content.core.text_input;
                for (std.enums.values(input.Selection)) |selection| {
                    if (asked.takeCopy(selection)) |text| try window.platform.copy(selection, text);
                    if (asked.takePasteRequest(selection)) window.platform.requestPaste(selection);
                }
                const wanted = asked.textInput();
                if (std.meta.eql(wanted, window.text_input)) return;
                window.platform.setTextInput(wanted);
                window.text_input = wanted;
            }
        };

        /// Connects to the platform, and makes what the renderers share and
        /// what the accessibility providers share. No window is open yet.
        pub fn init(gpa: Allocator, io: Io, options: Options) !Self {
            var platform: Backend.Platform = try .init(gpa, io, options);
            errdefer platform.deinit();
            // The other way round, the NVIDIA driver reports a lost surface
            // from a present while the compositor goes away, before the
            // platform can say that the connection ended.
            var renderers: RendererContext = if (RendererContext == void) {} else try .init(gpa, io);
            errdefer if (RendererContext != void) renderers.deinit();
            const providers: ProviderContext = if (ProviderContext == void) {} else try .init(gpa, io);
            return .{ .gpa = gpa, .io = io, .platform = platform, .renderers = renderers, .providers = providers };
        }

        /// Closes every window that is still open, then what the providers
        /// and the renderers share, and the platform.
        pub fn deinit(app: *Self) void {
            while (app.windows.items.len != 0) {
                app.closeWindow(app.windows.items[app.windows.items.len - 1]);
            }
            app.windows.deinit(app.gpa);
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
            const platform_window = try app.platform.openWindow(.{ .title = options.title, .size = options.size });
            errdefer app.platform.closeWindow(platform_window);
            window.* = .{ .platform = platform_window, .content = undefined };
            window.content = try .initContexts(gpa, app.io, .{ .renderer = &app.renderers, .accessibility = &app.providers }, Root, props, .{
                .title = options.title,
                .size = platform_window.size(),
                .scale = platform_window.scale(),
                .surface = platform_window.surface(),
                .keymap = options.keymap,
                .wake = &window.queue,
            }, options.text);
            app.windows.appendAssumeCapacity(window);
            return window;
        }

        /// Closes `window` and destroys its views. The pointer is invalid
        /// afterwards.
        pub fn closeWindow(app: *Self, window: *Window) void {
            const index = std.mem.findScalar(*Window, app.windows.items, window).?;
            _ = app.windows.orderedRemove(index);
            // The renderer draws on the platform's surface, so it goes first.
            window.content.deinit();
            app.platform.closeWindow(window.platform);
            app.gpa.destroy(window);
        }

        /// Runs the app until its last window closes. A request to close a
        /// window closes it.
        ///
        /// An app with nothing marked and no event does not wake. An error
        /// from the platform, from a view or from a renderer ends the run,
        /// and the windows stay open for `deinit`.
        pub fn run(app: *Self) !void {
            while (app.windows.items.len != 0) try app.poll(.none);
        }

        /// One turn of the loop, for a caller that has a loop of its own:
        /// sleeps in the platform until an event arrives, a window is woken
        /// or `timeout` passes, hands each event to the window it names,
        /// runs the views that workers woke, and draws the windows that need
        /// a frame when the platform takes one.
        pub fn poll(app: *Self, timeout: Io.Timeout) !void {
            // What the caller marked since the last turn must not wait for
            // an event.
            try app.runTimers();
            try app.drawChanged();
            for (app.windows.items) |window| try window.flush();
            var envelopes: [64]input.Envelope = undefined;
            const count = try app.platform.wait(app.untilTimer(timeout), &envelopes);
            app.stats.wakeups += 1;
            try app.runTimers();
            for (envelopes[0..count]) |envelope| try app.deliver(envelope);
            for (app.windows.items) |window| try window.drainWakes(app.io);
            try app.drawChanged();
            for (app.windows.items) |window| try window.flush();
        }

        /// Hands `envelope` to the window it names.
        fn deliver(app: *Self, envelope: input.Envelope) !void {
            // An event may name a window that an earlier event of the same
            // wake closed.
            const window = app.find(envelope.window) orelse return;
            app.stats.events += 1;
            try window.content.dispatch(envelope.event);
            window.showCursor();
            switch (envelope.event) {
                .frame_ready => {
                    window.pace = .ready;
                    return;
                },
                .close_requested => return app.closeWindow(window),
                .resize => if (window.pace == .unsized) {
                    window.pace = .ready;
                },
                else => {},
            }
            if (window.content.needsFrame()) window.has_input = true;
        }

        /// Draws every window that needs a frame and that the platform
        /// takes a frame of. A window that moves on after its frame asks
        /// the platform to say when it takes the next.
        fn drawChanged(app: *Self) !void {
            for (app.windows.items) |window| {
                if (window.pace != .ready or backend.isSuspended(window.platform)) continue;
                try window.content.runFrameTimers();
                if (!window.content.needsFrame()) continue;
                try window.content.frame();
                window.showCursor();
                const drawn = window.content.core.stats;
                app.stats.frames += 1;
                app.stats.views_rendered += drawn.views_rendered;
                app.stats.event_views += drawn.event_views;
                if (window.isMoving()) {
                    window.platform.requestFrame();
                    window.pace = .waiting;
                    app.stats.frame_requests += 1;
                }
                window.has_input = false;
            }
        }

        /// Reads the clock, and runs in each window the views whose timers
        /// are due by then.
        fn runTimers(app: *Self) !void {
            const now = app.now orelse Io.Clock.awake.now(app.io);
            for (app.windows.items) |window| try window.content.runTimers(now);
        }

        /// `timeout`, or the first deadline of a window's timers when that
        /// comes sooner.
        fn untilTimer(app: *const Self, timeout: Io.Timeout) Io.Timeout {
            var first: ?Io.Timestamp = null;
            for (app.windows.items) |window| {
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
const Tape = @import("Tape.zig");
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

    pub const Options = struct {
        wakes: []const []const input.Envelope = &.{},
    };

    pub const Window = struct {
        number: input.WindowId,
        logical_size: geometry.Size,
        /// How many times the app asked to hear when the next frame is due.
        frame_requests: u32 = 0,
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
    };

    pub fn init(gpa: Allocator, io: Io, options: Options) !Script {
        _ = io;
        return .{ .gpa = gpa, .wakes = options.wakes };
    }

    pub fn deinit(platform: *Script) void {
        platform.* = undefined;
    }

    pub fn openWindow(platform: *Script, options: backend.WindowOptions) !*Window {
        const window = try platform.gpa.create(Window);
        window.* = .{ .number = @fromBackingInt(platform.opened), .logical_size = options.size };
        platform.opened += 1;
        return window;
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
/// counts its runs and the runs a worker's post asked for.
const Sleeper = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        invalidator: ?input.Invalidator = null,
        runs: u32 = 0,
        woken: u32 = 0,
    };

    pub fn render(_: *Sleeper, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        if (ui.wasWoken()) props.log.woken += 1;
        props.log.invalidator = ui.invalidator();
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x336699) }));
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

fn closeRequested(window: u32) input.Envelope {
    return .{ .window = windowId(window), .event = .close_requested };
}

fn pointerMoved(window: u32, x: f32, y: f32) input.Envelope {
    return .{ .window = windowId(window), .event = .{ .pointer_move = .{ .x = x, .y = y } } };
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

/// Wakes `app` once with `events`.
fn wake(app: *TestApp, events: []const input.Envelope) !void {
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
    try testing.expectEqual(Stats{ .wakeups = 3, .events = 2, .frames = 1, .views_rendered = 1, .frame_requests = 1 }, app.stats);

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
    try testing.expectEqual(Stats{ .wakeups = 202, .events = 202, .frames = 1, .views_rendered = 1, .frame_requests = 1 }, app.stats);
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
    try testing.expectEqual(Stats{ .wakeups = 9, .events = 10, .frames = 5, .views_rendered = 2, .event_views = 1, .frame_requests = 5 }, app.stats);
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

test "a worker's post wakes the platform, and the loop runs the view it names and draws it" {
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
    // A platform that was woken returns from `wait` with no event.
    try wake(&app, &.{});
    try testing.expectEqual(1, log.woken);
    try testing.expectEqual(2, window.content.renderer.draws);
    try testing.expectEqual(Stats{ .wakeups = 3, .events = 2, .frames = 2, .views_rendered = 2, .event_views = 1, .frame_requests = 2 }, app.stats);

    try wake(&app, &.{frameReady(0)});
    try wake(&app, &.{});
    try testing.expectEqual(1, log.woken);
    try testing.expectEqual(3, log.runs);
    try testing.expectEqual(2, window.content.renderer.draws);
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
    try testing.expectEqual(Stats{ .wakeups = 5, .events = 7, .frames = 2, .views_rendered = 2, .frame_requests = 2 }, app.stats);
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
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x336699) }));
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
    // Only the timer asked for that frame, so it asked for no next one.
    try testing.expectEqual(1, window.platform.frame_requests);

    // It asked once, and nothing is left to wake for.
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
    // Each frame of the animation asked for the next, and the frame that
    // ended it asked for none.
    try testing.expectEqual(3, window.platform.frame_requests);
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
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x336699) }));
    }
};

/// Moves the clock of `app` on by `by`, and wakes it once with no event, as
/// a platform does whose sleep ended at a deadline.
fn tick(app: *TestApp, by: Io.Duration) !void {
    app.now = app.now.?.addDuration(by);
    try wake(app, &.{});
}

test "an idle clock wakes once for each tick, and its frames ask the platform for nothing" {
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
    }
    try testing.expectEqual(5, app.stats.wakeups - before.wakeups);
    try testing.expectEqual(5, app.stats.frames - before.frames);
    // The frame of the window's size asked for the next. No tick did.
    try testing.expectEqual(1, window.platform.frame_requests);
    try testing.expectEqual(before.frame_requests, app.stats.frame_requests);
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

    // One frame, which shows the fifth tick and asks the platform for
    // nothing, as the frame of a tick does.
    window.platform.is_suspended = false;
    try wake(&app, &.{});
    try testing.expectEqual(2, renderer.draws);
    try testing.expectEqual(60, try Bar.drawnWidth(window));
    try testing.expectEqual(1, window.platform.frame_requests);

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
    const window = try app.openWindow(Sleeper, .{ .log = &log }, .{});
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
