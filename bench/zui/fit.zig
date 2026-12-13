//! A platform whose windows lay their scene out at the size it was designed
//! for and draw it shrunk or grown to fit the window, as each web page of
//! the benchmark scales its scene with a CSS transform (`fit` in
//! `bench/web/pages/bench.js`).
//!
//! `bench/scenes.md` lays every scene out in 1920 by 1080 logical pixels,
//! and the window of the isolated compositor is 1280 by 720. This platform
//! tells the app that each window is as large as the design, and that each
//! logical pixel of it covers the window's scale times the ratio that fits
//! the design inside the window, two thirds there. zui then lays the scene
//! out at the design's size and snaps its edges to device pixels, and the
//! renderer draws a buffer of the window's own size. Positions in events go
//! from the window's pixels to the design's, and the caret goes back.
//!
//! A wrapper that forwards to the value it holds and changes what some of
//! its calls return, as `std.testing.FailingAllocator` wraps its
//! `internal_allocator` (std/testing/FailingAllocator.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

/// A platform whose windows are those of `Inner`, each laid out as if it
/// were `design` logical pixels.
pub fn Platform(comptime Inner: type, comptime design: geometry.Size) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        inner: Inner,
        /// The open windows, among which `wait` finds the one an event
        /// names.
        windows: std.ArrayList(*Window) = .empty,

        pub const Options = Inner.Options;

        pub const Window = struct {
            inner: *Inner.Window,

            pub fn id(window: *const Window) input.WindowId {
                return window.inner.id();
            }

            /// The design's size, longer on one axis when the window's
            /// shape is not the design's.
            pub fn size(window: *const Window) geometry.Size {
                return designSize(window.inner.size());
            }

            pub fn scale(window: *const Window) f32 {
                return window.inner.scale() * ratio(window.inner.size());
            }

            pub fn surface(window: *Window) zui.backend.Surface {
                return window.inner.surface();
            }

            pub fn requestFrame(window: *Window) void {
                window.inner.requestFrame();
            }

            pub fn wake(window: *Window) void {
                window.inner.wake();
            }

            pub fn setCursor(window: *Window, shape: zui.backend.Cursor) void {
                window.inner.setCursor(shape);
            }

            pub fn copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void {
                return window.inner.copy(selection, text);
            }

            pub fn requestPaste(window: *Window, selection: input.Selection) void {
                window.inner.requestPaste(selection);
            }

            /// Hands the caret to `Inner` in the window's logical pixels.
            pub fn setTextInput(window: *Window, text_input: ?input.TextInput) void {
                const asked = text_input orelse return window.inner.setTextInput(null);
                const by = ratio(window.inner.size());
                const caret = asked.caret;
                window.inner.setTextInput(.{
                    .element = asked.element,
                    .caret = .{ .x = caret.x * by, .y = caret.y * by, .w = caret.w * by, .h = caret.h * by },
                });
            }

            /// Whether the system stopped showing the window, as `Inner`
            /// says where its window can tell (`zui.backend.isSuspended`).
            pub fn isSuspended(window: *const Window) bool {
                return zui.backend.isSuspended(window.inner);
            }
        };

        pub fn init(gpa: Allocator, io: Io, options: Options) !Self {
            return .{ .gpa = gpa, .inner = try .init(gpa, io, options) };
        }

        /// Closes `Inner`, and with it every window that is still open.
        pub fn deinit(platform: *Self) void {
            for (platform.windows.items) |window| platform.gpa.destroy(window);
            platform.windows.deinit(platform.gpa);
            platform.inner.deinit();
            platform.* = undefined;
        }

        /// Opens a window of `Inner` with `options` as they are. A
        /// compositor that makes every window fill its output, as cage
        /// does, gives it the output's size whatever it asks for.
        pub fn openWindow(platform: *Self, options: zui.backend.WindowOptions) !*Window {
            try platform.windows.ensureUnusedCapacity(platform.gpa, 1);
            const window = try platform.gpa.create(Window);
            errdefer platform.gpa.destroy(window);
            window.* = .{ .inner = try platform.inner.openWindow(options) };
            platform.windows.appendAssumeCapacity(window);
            return window;
        }

        pub fn closeWindow(platform: *Self, window: *Window) void {
            const index = std.mem.findScalar(*Window, platform.windows.items, window).?;
            _ = platform.windows.swapRemove(index);
            platform.inner.closeWindow(window.inner);
            platform.gpa.destroy(window);
        }

        /// Waits as `Inner` does, and gives each event of a window in the
        /// design's pixels.
        pub fn wait(platform: *Self, timeout: Io.Timeout, out: []input.Envelope) !usize {
            const count = try platform.inner.wait(timeout, out);
            for (out[0..count]) |*envelope| {
                for (platform.windows.items) |window| {
                    if (window.inner.id() != envelope.window) continue;
                    envelope.event = designEvent(envelope.event, ratio(window.inner.size()));
                    break;
                }
            }
            return count;
        }

        /// How long one logical pixel of the design is in a window of
        /// `real` logical pixels: the ratio that makes the whole design
        /// fit, as `bench.js` scales a page by the smaller of the two.
        fn ratio(real: geometry.Size) f32 {
            if (real.w <= 0 or real.h <= 0) return 1;
            return @min(real.w / design.w, real.h / design.h);
        }

        fn designSize(real: geometry.Size) geometry.Size {
            const by = ratio(real);
            return .{ .w = real.w / by, .h = real.h / by };
        }

        /// `event`, which a window reported in its own logical pixels, in
        /// the design's, where one of them is `by` of the window's long. A
        /// resize brings the size it is for.
        fn designEvent(event: input.Event, by: f32) input.Event {
            return switch (event) {
                .resize => |to| .{ .resize = .{ .size = designSize(to.size), .scale = to.scale * ratio(to.size) } },
                .pointer_move => |at| .{ .pointer_move = .{ .x = at.x / by, .y = at.y / by } },
                .pointer_button => |button| .{ .pointer_button = .{
                    .position = .{ .x = button.position.x / by, .y = button.position.y / by },
                    .button = button.button,
                    .pressed = button.pressed,
                } },
                .scroll => |scroll| .{ .scroll = .{
                    .position = .{ .x = scroll.position.x / by, .y = scroll.position.y / by },
                    .delta = .{ .x = scroll.delta.x / by, .y = scroll.delta.y / by },
                } },
                .scroll_from => |scroll| .{ .scroll_from = .{
                    .position = .{ .x = scroll.position.x / by, .y = scroll.position.y / by },
                    .delta = .{ .x = scroll.delta.x / by, .y = scroll.delta.y / by },
                    .source = scroll.source,
                    .has_ended = scroll.has_ended,
                    .time = scroll.time,
                    .notches = scroll.notches,
                } },
                else => event,
            };
        }
    };
}

const testing = std.testing;

/// The testing platform, whose `wait` hands out the events a test wrote
/// ahead of time, each for the window opened last, and fails once they run
/// out, so that a loop that should have ended fails its test.
const Scripted = struct {
    platform: zui.testing.Backend.Platform,
    events: []const input.Event,
    last: ?input.WindowId = null,

    pub const Options = struct { events: []const input.Event = &.{} };
    pub const Window = zui.testing.Backend.Platform.Window;

    pub fn init(gpa: Allocator, io: Io, options: Options) Allocator.Error!Scripted {
        return .{ .platform = try .init(gpa, io, .{}), .events = options.events };
    }

    pub fn deinit(scripted: *Scripted) void {
        scripted.platform.deinit();
    }

    pub fn openWindow(scripted: *Scripted, options: zui.backend.WindowOptions) !*Window {
        const window = try scripted.platform.openWindow(options);
        scripted.last = window.id();
        return window;
    }

    pub fn closeWindow(scripted: *Scripted, window: *Window) void {
        scripted.platform.closeWindow(window);
    }

    pub fn wait(scripted: *Scripted, timeout: Io.Timeout, out: []input.Envelope) error{ScriptEnded}!usize {
        _ = timeout;
        if (scripted.events.len == 0) return error.ScriptEnded;
        const count = @min(out.len, scripted.events.len);
        for (out[0..count], scripted.events[0..count]) |*envelope, event| {
            envelope.* = .{ .window = scripted.last.?, .event = event };
        }
        scripted.events = scripted.events[count..];
        return count;
    }
};

const full_hd: geometry.Size = .{ .w = 1920, .h = 1080 };
const Fitted = Platform(Scripted, full_hd);

test "a window of 1280 by 720 is 1920 by 1080 to the app, at a scale that makes 1280 by 720 device pixels" {
    var platform: Fitted = try .init(testing.allocator, testing.io, .{});
    defer platform.deinit();
    const window = try platform.openWindow(.{ .size = .{ .w = 1280, .h = 720 } });
    defer platform.closeWindow(window);

    try testing.expectEqual(full_hd, window.size());
    try testing.expectApproxEqAbs(2.0 / 3.0, window.scale(), 1e-6);
    try testing.expectEqual(1280, @round(window.size().w * window.scale()));
    try testing.expectEqual(720, @round(window.size().h * window.scale()));
}

test "a window of another shape holds the whole design, and the app gets the length left over" {
    var platform: Fitted = try .init(testing.allocator, testing.io, .{});
    defer platform.deinit();
    const window = try platform.openWindow(.{ .size = .{ .w = 960, .h = 960 } });
    defer platform.closeWindow(window);

    // The width fits at a half, so the design's 1080 rows take 540 of the
    // window's 960, and the app has 1920 to lay out in.
    try testing.expectEqual(geometry.Size{ .w = 1920, .h = 1920 }, window.size());
    try testing.expectEqual(0.5, window.scale());
}

test "events reach the app in the design's pixels" {
    const keystroke: input.Keystroke = .{ .key = .char('a') };
    var platform: Fitted = try .init(testing.allocator, testing.io, .{ .events = &.{
        .{ .resize = .{ .size = .{ .w = 1280, .h = 720 }, .scale = 2 } },
        .{ .pointer_move = .{ .x = 640, .y = 360 } },
        .{ .pointer_button = .{ .position = .{ .x = 128, .y = 72 }, .button = .left, .pressed = true } },
        .{ .scroll = .{ .position = .{ .x = 1280, .y = 0 }, .delta = .{ .x = 0, .y = 10 } } },
        .{ .key = .{ .keystroke = keystroke, .pressed = true, .repeat = false } },
    } });
    defer platform.deinit();
    const window = try platform.openWindow(.{ .size = .{ .w = 1280, .h = 720 } });
    defer platform.closeWindow(window);

    var out: [8]input.Envelope = undefined;
    const count = try platform.wait(.none, &out);
    try testing.expectEqual(5, count);
    for (out[0..count]) |envelope| try testing.expectEqual(window.id(), envelope.window);

    const resize = out[0].event.resize;
    try testing.expectEqual(full_hd, resize.size);
    // A window at a scale of 2 draws the design at 4/3.
    try testing.expectApproxEqAbs(4.0 / 3.0, resize.scale, 1e-6);
    try testing.expectEqual(geometry.Point{ .x = 960, .y = 540 }, out[1].event.pointer_move);
    try testing.expectEqual(geometry.Point{ .x = 192, .y = 108 }, out[2].event.pointer_button.position);
    try testing.expectEqual(.left, out[2].event.pointer_button.button);
    try testing.expectEqual(geometry.Point{ .x = 1920, .y = 0 }, out[3].event.scroll.position);
    try testing.expectEqual(geometry.Point{ .x = 0, .y = 15 }, out[3].event.scroll.delta);
    try testing.expectEqual(keystroke, out[4].event.key.keystroke);
}

test "the caret reaches the input method in the window's pixels" {
    var platform: Fitted = try .init(testing.allocator, testing.io, .{});
    defer platform.deinit();
    const window = try platform.openWindow(.{ .size = .{ .w = 1280, .h = 720 } });
    defer platform.closeWindow(window);

    window.setTextInput(.{ .element = @fromBackingInt(7), .caret = .{ .x = 300, .y = 150, .w = 3, .h = 30 } });
    const asked = window.inner.text_input.?;
    try testing.expectEqual(@as(zui.Tape.Key, @fromBackingInt(7)), asked.element);
    try testing.expectEqual(geometry.Rect{ .x = 200, .y = 100, .w = 2, .h = 20 }, asked.caret);
    window.setTextInput(null);
    try testing.expectEqual(null, window.inner.text_input);
}

/// A platform of one window that says whether the system shows it, which is
/// all that the test of `isSuspended` reaches of a platform.
const Covered = struct {
    window: Window = .{},

    pub const Options = struct {};

    pub const Window = struct {
        is_suspended: bool = false,

        pub fn isSuspended(window: *const Window) bool {
            return window.is_suspended;
        }
    };

    pub fn init(gpa: Allocator, io: Io, options: Options) Allocator.Error!Covered {
        _ = gpa;
        _ = io;
        _ = options;
        return .{};
    }

    pub fn deinit(covered: *Covered) void {
        covered.* = undefined;
    }

    pub fn openWindow(covered: *Covered, options: zui.backend.WindowOptions) Allocator.Error!*Window {
        _ = options;
        return &covered.window;
    }

    pub fn closeWindow(covered: *Covered, window: *Window) void {
        _ = covered;
        _ = window;
    }
};

test "a window is suspended when the platform under it says so, and shown when that platform cannot tell" {
    var covered: Platform(Covered, full_hd) = try .init(testing.allocator, testing.io, .{});
    defer covered.deinit();
    const window = try covered.openWindow(.{});
    defer covered.closeWindow(window);
    try testing.expect(!window.isSuspended());
    window.inner.is_suspended = true;
    try testing.expect(window.isSuspended());

    // The testing platform's windows say nothing of it.
    var shown: Fitted = try .init(testing.allocator, testing.io, .{});
    defer shown.deinit();
    const plain = try shown.openWindow(.{});
    defer shown.closeWindow(plain);
    try testing.expect(!plain.isSuspended());
}

/// A view that fills its window with one color.
const Fill = struct {
    pub const Props = struct {};

    pub fn render(_: *Fill, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x3e63dd) }));
    }
};

test "an app on it lays its view out at the design's size, and its renderer draws the window's device pixels" {
    const Backend = struct {
        pub const Platform = Fitted;
        pub const Renderer = zui.testing.Backend.Renderer;
        pub const Text = zui.testing.Backend.Text;
    };
    var app: zui.App(Backend) = try .init(testing.allocator, testing.io, .{ .events = &.{
        .{ .resize = .{ .size = .{ .w = 1280, .h = 720 }, .scale = 1 } },
    } });
    defer app.deinit();
    const window = try app.openWindow(Fill, .{}, .{ .size = .{ .w = 1280, .h = 720 } });
    try app.poll(.none);

    try testing.expectEqual(1, app.stats.frames);
    try testing.expectEqual([2]u32{ 1280, 720 }, window.content.renderer.size);
    try testing.expectEqual(full_hd, window.content.core.scene.viewport);
    const records = try window.content.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(1, records.len);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 1920, .h = 1080 }, records[0].rect);
}
