//! The app loop: a platform, the windows open on it, and the loop that sleeps
//! in the platform until one of them has something to do.
//!
//! An app is a value its caller owns, in front of windows that each keep one
//! address from `openWindow` until they close, as `std.http.Client` stands
//! in front of its connections (std/http/Client.zig). A window's address
//! must hold because its renderer and the caller both point at it.
//!
//! The loop draws a window when two things are true: something in it is
//! marked, and the platform takes a frame. The platform takes one once it
//! has said the window's size, and again each time it says so after a frame.
//! So a window that is marked while nothing is on its way draws at once, a
//! window that changes all the time draws once for each frame the platform
//! shows, and a window the platform does not show draws nothing. After the
//! last frame the platform says once more that it is ready, and from then on
//! the loop sleeps until the next event.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("backend.zig");
const input = @import("input.zig");
const Core = @import("Window.zig");

/// What `App.run` has done since `init`.
pub const Stats = struct {
    /// How many times the platform's `wait` returned.
    wakeups: u64 = 0,
    /// How many events reached a window.
    events: u64 = 0,
    /// How many frames were drawn.
    frames: u64 = 0,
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
        /// The open windows, oldest first.
        windows: std.ArrayList(*Window) = .empty,
        stats: Stats = .{},

        pub const Options = Backend.Platform.Options;

        /// One open window.
        pub const Window = struct {
            /// The platform's window: its size, its scale and its surface.
            platform: *Backend.Platform.Window,
            /// What the window shows: its views, their scene, and the
            /// renderer that draws it.
            content: Core.Window(Backend),
            pace: Pace = .unsized,

            /// Whether the platform takes a frame of this window now.
            const Pace = enum {
                /// The platform has not said the window's size yet. A frame
                /// drawn before that has nowhere to go.
                unsized,
                ready,
                /// A frame was drawn, and the platform has not yet said
                /// that it takes the next.
                waiting,
            };

            /// Says that app state changed. The loop draws the window the
            /// next time the platform takes a frame of it. Call this from
            /// the thread that runs the loop.
            pub fn invalidate(window: *Window) void {
                window.content.invalidate();
            }

            /// Whether `content.frame` has anything to draw.
            fn isMarked(window: *const Window) bool {
                const core = &window.content.core;
                const marks = core.views.items(.dirty)[Core.root];
                return marks.render or marks.layout or core.repaint.items.len != 0 or core.is_stale;
            }
        };

        /// Connects to the platform. No window is open yet.
        pub fn init(gpa: Allocator, io: Io, options: Options) !Self {
            return .{ .gpa = gpa, .io = io, .platform = try .init(gpa, io, options) };
        }

        /// Closes every window that is still open, and the platform.
        pub fn deinit(app: *Self) void {
            while (app.windows.items.len != 0) {
                app.closeWindow(app.windows.items[app.windows.items.len - 1]);
            }
            app.windows.deinit(app.gpa);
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
        pub fn openWindow(app: *Self, comptime Root: type, props: Root.Props, options: backend.WindowOptions) !*Window {
            const gpa = app.gpa;
            try app.windows.ensureUnusedCapacity(gpa, 1);
            const window = try gpa.create(Window);
            errdefer gpa.destroy(window);
            const platform_window = try app.platform.openWindow(options);
            errdefer app.platform.closeWindow(platform_window);
            window.* = .{
                .platform = platform_window,
                .content = try .init(gpa, app.io, Root, props, .{
                    .size = platform_window.size(),
                    .scale = platform_window.scale(),
                    .surface = platform_window.surface(),
                }),
            };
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

        /// Runs the app until its last window closes: sleeps in the
        /// platform, hands each event to its window, and draws the windows
        /// that are marked when the platform takes a frame of them. A
        /// request to close a window closes it.
        ///
        /// An app with nothing marked and no event does not wake. An error
        /// from the platform, from a view or from a renderer ends the run,
        /// and the windows stay open for `deinit`.
        pub fn run(app: *Self) !void {
            var envelopes: [64]input.Envelope = undefined;
            while (app.windows.items.len != 0) {
                const count = try app.platform.wait(.none, &envelopes);
                app.stats.wakeups += 1;
                for (envelopes[0..count]) |envelope| try app.deliver(envelope);
                try app.drawMarked();
            }
        }

        /// Hands `envelope` to the window it names.
        fn deliver(app: *Self, envelope: input.Envelope) !void {
            // An event may name a window that an earlier event of the same
            // wake closed.
            const window = app.find(envelope.window) orelse return;
            app.stats.events += 1;
            try window.content.dispatch(envelope.event);
            switch (envelope.event) {
                .resize => if (window.pace == .unsized) {
                    window.pace = .ready;
                },
                .frame_ready => window.pace = .ready,
                .close_requested => app.closeWindow(window),
                else => {},
            }
        }

        /// Draws every window that is marked and that the platform takes a
        /// frame of, and asks the platform to say when it takes the next.
        fn drawMarked(app: *Self) !void {
            for (app.windows.items) |window| {
                if (window.pace != .ready or !window.isMarked()) continue;
                try window.content.frame();
                app.stats.frames += 1;
                window.platform.requestFrame();
                window.pace = .waiting;
            }
        }

        fn find(app: *const Self, id: input.WindowId) ?*Window {
            for (app.windows.items) |window| {
                if (window.platform.id() == id) return window;
            }
            return null;
        }
    };
}
