//! The input devices of the seat the platform follows: its pointer and its
//! keyboard. It turns what they report into the core's events, and repeats
//! a held key.
//!
//! A seat is a field of its `Connection` and shares that fixed address,
//! because its listeners hold a pointer to it.

const Seat = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;
const log = std.log.scoped(.wayland);

const Keyboard: type = @import("keyboard");
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

const Connection = @import("Connection.zig");
const wl = @import("ffi/wl.zig");
const Window = @import("Window.zig");

connection: *Connection,
proxy: ?*wl.Seat = null,
/// The registry's number for the seat, to know it when the compositor
/// takes the seat away.
name: u32 = 0,

pointer: ?*wl.Pointer = null,
/// The window under the pointer.
pointer_focus: ?*Window = null,
pointer_position: geometry.Point = .{},
/// What the pointer scrolled since its last frame.
scroll: geometry.Point = .{},

keyboard: ?*wl.Keyboard = null,
/// What the keys mean. Null until the seat first has a keyboard.
keys: ?Keyboard = null,
/// The window the keys go to.
keyboard_focus: ?*Window = null,
/// How long a key is held before it repeats. The defaults are those of a
/// compositor too old to say.
repeat_delay: Io.Duration = .fromMilliseconds(600),
/// The time between two repeats, or null when keys do not repeat.
repeat_interval: ?Io.Duration = .fromMilliseconds(40),
/// The held key that repeats.
repeating: ?Repeating = null,

const Repeating = struct {
    /// The Linux input event code of the key.
    keycode: u32,
    /// When it repeats next, on the awake clock.
    next: Io.Timestamp,
};

pub fn init(connection: *Connection) Seat {
    return .{ .connection = connection };
}

pub fn deinit(seat: *Seat) void {
    seat.unbind();
    if (seat.keys) |*keys| keys.deinit();
    seat.* = undefined;
}

/// Follows the seat that `global` offers, unless the platform follows one
/// already: it has one seat, the first the compositor names.
pub fn bind(seat: *Seat, registry: *wl.Registry, global: wl.Registry.Global) Allocator.Error!void {
    if (seat.proxy != null) return;
    const proxy = try registry.bind(global, wl.Seat);
    proxy.setListener(Seat, onSeat, seat);
    seat.proxy = proxy;
    seat.name = global.name;
}

/// Lets go of the seat if it is the global the registry numbers `name`.
pub fn remove(seat: *Seat, name: u32) void {
    if (seat.proxy != null and seat.name == name) seat.unbind();
}

/// Drops what the seat knows about `window`, which is closing.
pub fn forget(seat: *Seat, window: *const Window) void {
    if (seat.pointer_focus == window) seat.pointer_focus = null;
    if (seat.keyboard_focus == window) {
        seat.keyboard_focus = null;
        seat.repeating = null;
    }
}

/// When the held key repeats next, on the awake clock, or null when no key
/// repeats. `Connection.wait` sleeps no longer than that.
pub fn nextRepeat(seat: *const Seat) ?Io.Timestamp {
    return if (seat.repeating) |repeating| repeating.next else null;
}

/// Reports the held key again if its time has come at `now`.
pub fn repeat(seat: *Seat, now: Io.Timestamp) void {
    const repeating = if (seat.repeating) |*repeating| repeating else return;
    if (now.nanoseconds < repeating.next.nanoseconds) return;
    const interval = seat.repeat_interval orelse {
        seat.repeating = null;
        return;
    };
    const keys = if (seat.keys) |*keys| keys else return;
    seat.pushPress(keys.key(repeating.keycode, true), true, true);
    // One repeat a round. A caller that fell behind gets the key at its
    // rate from now, and not the repeats it missed in one burst.
    const next = repeating.next.addDuration(interval);
    repeating.next = if (next.nanoseconds > now.nanoseconds) next else now.addDuration(interval);
}

fn unbind(seat: *Seat) void {
    const proxy = seat.proxy orelse return;
    seat.dropPointer();
    seat.dropKeyboard();
    proxy.destroy();
    seat.proxy = null;
}

fn dropPointer(seat: *Seat) void {
    const pointer = seat.pointer orelse return;
    pointer.destroy();
    seat.pointer = null;
    seat.scroll = .{};
    if (seat.pointer_focus) |window| {
        seat.pointer_focus = null;
        seat.connection.push(window, .pointer_leave);
    }
}

fn dropKeyboard(seat: *Seat) void {
    const keyboard = seat.keyboard orelse return;
    keyboard.destroy();
    seat.keyboard = null;
    seat.keyboard_focus = null;
    seat.repeating = null;
}

fn onSeat(seat: *Seat, event: wl.Seat.Event) void {
    switch (event) {
        .capabilities => |capabilities| {
            if (!capabilities.pointer) {
                seat.dropPointer();
            } else if (seat.pointer == null) {
                const pointer = seat.proxy.?.getPointer() catch |err| return seat.connection.fail(err);
                pointer.setListener(Seat, onPointer, seat);
                seat.pointer = pointer;
            }
            if (!capabilities.keyboard) {
                seat.dropKeyboard();
            } else if (seat.keyboard == null) {
                if (seat.keys == null) seat.keys = Keyboard.init(.{}) catch |err| return seat.connection.fail(err);
                const keyboard = seat.proxy.?.getKeyboard() catch |err| return seat.connection.fail(err);
                keyboard.setListener(Seat, onKeyboard, seat);
                seat.keyboard = keyboard;
            }
        },
    }
}

fn onPointer(seat: *Seat, event: wl.Pointer.Event) void {
    const connection = seat.connection;
    switch (event) {
        .enter => |enter| {
            const window = connection.windowOf(enter.surface) orelse return;
            seat.pointer_focus = window;
            seat.pointer_position = .{ .x = enter.x, .y = enter.y };
            connection.push(window, .{ .pointer_move = seat.pointer_position });
        },
        .leave => {
            const window = seat.pointer_focus orelse return;
            seat.pointer_focus = null;
            seat.scroll = .{};
            connection.push(window, .pointer_leave);
        },
        .motion => |motion| {
            const window = seat.pointer_focus orelse return;
            seat.pointer_position = .{ .x = motion.x, .y = motion.y };
            connection.push(window, .{ .pointer_move = seat.pointer_position });
        },
        .button => |button| {
            const window = seat.pointer_focus orelse return;
            connection.push(window, .{ .pointer_button = .{
                .position = seat.pointer_position,
                .button = buttonOf(button.button) orelse return,
                .pressed = button.pressed,
            } });
        },
        .axis => |axis| {
            switch (axis.axis) {
                .vertical => seat.scroll.y += axis.value,
                .horizontal => seat.scroll.x += axis.value,
            }
            // A compositor that sends no frames sends each axis alone.
            const has_frames = if (seat.pointer) |pointer| pointer.hasFrames() else false;
            if (!has_frames) seat.pushScroll();
        },
        .frame => seat.pushScroll(),
    }
}

/// Reports what the pointer scrolled on both axes as one event.
fn pushScroll(seat: *Seat) void {
    const delta = seat.scroll;
    seat.scroll = .{};
    if (delta.x == 0 and delta.y == 0) return;
    const window = seat.pointer_focus orelse return;
    seat.connection.push(window, .{ .scroll = .{ .position = seat.pointer_position, .delta = delta } });
}

fn onKeyboard(seat: *Seat, event: wl.Keyboard.Event) void {
    switch (event) {
        .keymap => |keymap| seat.setKeymap(keymap.format, keymap.file, keymap.size),
        .enter => |enter| seat.keyboard_focus = seat.connection.windowOf(enter.surface),
        .leave => {
            seat.keyboard_focus = null;
            seat.repeating = null;
        },
        .key => |key| {
            const keys = if (seat.keys) |*keys| keys else return;
            const press = keys.key(key.key, key.pressed);
            seat.pushPress(press, key.pressed, false);
            if (!key.pressed) {
                if (seat.repeating) |repeating| {
                    if (repeating.keycode == key.key) seat.repeating = null;
                }
            } else if (press.repeats and seat.repeat_interval != null and seat.keyboard_focus != null) {
                // The newest held key is the one that repeats.
                seat.repeating = .{
                    .keycode = key.key,
                    .next = Io.Clock.awake.now(seat.connection.io).addDuration(seat.repeat_delay),
                };
            }
        },
        .modifiers => |modifiers| {
            const keys = if (seat.keys) |*keys| keys else return;
            keys.updateModifiers(modifiers.depressed, modifiers.latched, modifiers.locked, modifiers.group);
        },
        .repeat_info => |info| {
            seat.repeat_delay = .fromMilliseconds(@max(0, info.delay));
            seat.repeat_interval = if (info.rate > 0) .fromNanoseconds(@divTrunc(std.time.ns_per_s, info.rate)) else null;
            if (seat.repeat_interval == null) seat.repeating = null;
        },
    }
}

/// Reports a press or a release, and after a press the text it types.
fn pushPress(seat: *Seat, press: Keyboard.Press, pressed: bool, is_repeat: bool) void {
    const window = seat.keyboard_focus orelse return;
    seat.connection.push(window, .{ .key = .{ .keystroke = press.keystroke, .pressed = pressed, .repeat = is_repeat } });
    if (press.text) |text| seat.connection.push(window, .{ .text = text });
}

/// Reads the keymap the compositor shares as `size` bytes of `fd`, which
/// this function closes.
fn setKeymap(seat: *Seat, format: wl.Keyboard.KeymapFormat, fd: posix.fd_t, size: u32) void {
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    defer file.close(seat.connection.io);
    const keys = if (seat.keys) |*keys| keys else return;
    if (format != .xkb_v1 or size == 0) {
        log.warn("the compositor sent no keymap that xkbcommon reads, so keys keep the meaning they had", .{});
        return;
    }
    // The protocol asks for a private mapping.
    const bytes = posix.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0) catch |err| {
        log.warn("the keymap cannot be mapped ({t}), so keys keep the meaning they had", .{err});
        return;
    };
    defer posix.munmap(bytes);
    const end = std.mem.findScalar(u8, bytes, 0) orelse {
        log.warn("the keymap does not end, so keys keep the meaning they had", .{});
        return;
    };
    keys.setKeymap(bytes[0..end :0]) catch |err| switch (err) {
        error.OutOfMemory => seat.connection.fail(error.OutOfMemory),
        error.InvalidKeymap => log.warn("the keymap does not compile, so keys keep the meaning they had", .{}),
    };
}

/// The button of a Linux input event code, as linux/input-event-codes.h
/// numbers them. The platform reports no other button.
fn buttonOf(code: u32) ?input.Event.Button {
    return switch (code) {
        0x110 => .left,
        0x111 => .right,
        0x112 => .middle,
        else => null,
    };
}

test buttonOf {
    try std.testing.expectEqual(.left, buttonOf(0x110));
    try std.testing.expectEqual(.right, buttonOf(0x111));
    try std.testing.expectEqual(.middle, buttonOf(0x112));
    try std.testing.expectEqual(null, buttonOf(0x113));
}

// No tool here turns a wheel or holds a key down, so these tests hand the
// listeners what a compositor would report. The window is real, and so is
// the path from there to `wait`.
const display_test = @import("test.zig");

test "a scroll on both axes in one frame is one event" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "scroll" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);

    const seat = &platform.connection.seat;
    // Only a pointer that groups its events with frames joins the axes.
    const pointer = seat.pointer orelse return error.SkipZigTest;
    if (!pointer.hasFrames()) return error.SkipZigTest;

    onPointer(seat, .{ .enter = .{ .surface = window.wl_surface, .x = 10, .y = 20 } });
    onPointer(seat, .{ .axis = .{ .axis = .vertical, .value = 15 } });
    onPointer(seat, .{ .axis = .{ .axis = .horizontal, .value = -3 } });
    onPointer(seat, .frame);
    onPointer(seat, .frame);
    onPointer(seat, .leave);

    const position: geometry.Point = .{ .x = 10, .y = 20 };
    try std.testing.expectEqual(position, try display_test.expectEvent(&platform, window, .pointer_move));
    const scroll = try display_test.expectEvent(&platform, window, .scroll);
    try std.testing.expectEqual(position, scroll.position);
    try std.testing.expectEqual(geometry.Point{ .x = -3, .y = 15 }, scroll.delta);
    // The second frame had nothing to report, so the leave comes next.
    var envelopes: [1]input.Envelope = undefined;
    try std.testing.expectEqual(1, try platform.wait(display_test.milliseconds(1000), &envelopes));
    try std.testing.expectEqual(.pointer_leave, std.meta.activeTag(envelopes[0].event));
}

/// A seat whose keyboard has the US layout and sends its keys to `window`.
fn seatWithKeys(platform: *@import("Platform.zig"), window: *Window) !*Seat {
    const seat = &platform.connection.seat;
    if (seat.keys == null) seat.keys = try Keyboard.init(.{});
    try seat.keys.?.setKeymapFromNames("us", "");
    onKeyboard(seat, .{ .enter = .{ .surface = window.wl_surface } });
    return seat;
}

const key_a = 30;
const key_left_shift = 42;

test "a held key repeats after the delay, until it is released" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "repeat" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = try seatWithKeys(&platform, window);
    const io = platform.connection.io;

    onKeyboard(seat, .{ .repeat_info = .{ .rate = 50, .delay = 60 } });
    const pressed_at = Io.Clock.awake.now(io);
    onKeyboard(seat, .{ .key = .{ .key = key_a, .pressed = true } });

    const press = try display_test.expectEvent(&platform, window, .key);
    try std.testing.expectEqual(input.Key.char('a'), press.keystroke.key);
    try std.testing.expect(press.pressed);
    try std.testing.expect(!press.repeat);
    try std.testing.expectEqualStrings("a", (try display_test.expectEvent(&platform, window, .text)).slice());

    const first = try display_test.expectEvent(&platform, window, .key);
    try std.testing.expect(first.pressed);
    try std.testing.expect(first.repeat);
    try std.testing.expect(pressed_at.untilNow(io, .awake).toMilliseconds() >= 60);
    try std.testing.expectEqualStrings("a", (try display_test.expectEvent(&platform, window, .text)).slice());

    const second = try display_test.expectEvent(&platform, window, .key);
    try std.testing.expect(second.repeat);
    try std.testing.expect(pressed_at.untilNow(io, .awake).toMilliseconds() >= 80);

    onKeyboard(seat, .{ .key = .{ .key = key_a, .pressed = false } });
    // Repeats that were due before the release may still be queued.
    while (true) {
        const key = try display_test.expectEvent(&platform, window, .key);
        if (!key.pressed) break;
    }
    try display_test.expectNoEvent(&platform, window, .key);
}

test "a modifier does not repeat, and a rate of zero turns repeating off" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "no repeat" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = try seatWithKeys(&platform, window);

    onKeyboard(seat, .{ .repeat_info = .{ .rate = 50, .delay = 20 } });
    onKeyboard(seat, .{ .key = .{ .key = key_left_shift, .pressed = true } });
    try std.testing.expect((try display_test.expectEvent(&platform, window, .key)).pressed);
    try display_test.expectNoEvent(&platform, window, .key);
    onKeyboard(seat, .{ .key = .{ .key = key_left_shift, .pressed = false } });
    try std.testing.expect(!(try display_test.expectEvent(&platform, window, .key)).pressed);

    onKeyboard(seat, .{ .repeat_info = .{ .rate = 0, .delay = 20 } });
    onKeyboard(seat, .{ .key = .{ .key = key_a, .pressed = true } });
    try std.testing.expect(!(try display_test.expectEvent(&platform, window, .key)).repeat);
    try display_test.expectNoEvent(&platform, window, .key);
}

test "a key stops repeating when the keyboard leaves the window" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "leave" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = try seatWithKeys(&platform, window);

    onKeyboard(seat, .{ .repeat_info = .{ .rate = 50, .delay = 20 } });
    onKeyboard(seat, .{ .key = .{ .key = key_a, .pressed = true } });
    _ = try display_test.expectEvent(&platform, window, .key);
    onKeyboard(seat, .leave);
    // A repeat may have been due before the leave. None comes after.
    try display_test.drain(&platform);
    try display_test.expectNoEvent(&platform, window, .key);
}
