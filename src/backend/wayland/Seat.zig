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
const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const wp = protocols.client.wp;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

const Connection = @import("Connection.zig");
const listen = @import("listen.zig").listen;
const Window = @import("Window.zig");

connection: *Connection,
proxy: ?*wl.Seat = null,
/// The registry's number for the seat, to know it when the compositor
/// takes the seat away.
name: u32 = 0,
/// The serial of the last input event, which a request to set a selection
/// carries.
serial: u32 = 0,
/// The serial of the last press of a pointer button, which a drag that
/// the press started carries.
press_serial: u32 = 0,

pointer: ?*wl.Pointer = null,
/// The window under the pointer.
pointer_focus: ?*Window = null,
/// Where the surface under the pointer has its origin in that window: a
/// pop-up's place, or nothing for the window's own surface.
pointer_offset: geometry.Point = .{},
/// The surface under the pointer, which may be a pop-up's.
pointer_surface: ?*wl.Surface = null,
pointer_position: geometry.Point = .{},
/// The serial of the event in which the pointer last entered a window,
/// which a request for its shape names.
pointer_serial: u32 = 0,
/// Gives the pointer its shape by name. Made the first time a window wants
/// one, from the connection's manager, when the compositor offers it.
cursor_shape: ?*wp.CursorShapeDeviceV1 = null,
/// What the pointer scrolled since its last frame.
scroll: Scrolled = .{},
/// The pointer was hidden on a compositor with no cursor shape manager,
/// which leaves it no image until the seat gives it one from the cursor
/// theme, which it loads then, on a surface of its own.
is_cursor_themed: bool = false,
cursor_theme: ?*wl.CursorTheme = null,
cursor_surface: ?*wl.Surface = null,

keyboard: ?*wl.Keyboard = null,
/// What the keys mean. Null until the seat first has a keyboard.
keys: ?Keyboard = null,
/// The window the keys go to.
keyboard_focus: ?*Window = null,
/// The modifiers that window last heard of.
mods: input.Mods = .{},
/// How long a key is held before it repeats. The defaults are those of a
/// compositor too old to say.
repeat_delay: Io.Duration = .fromMilliseconds(600),
/// The time between two repeats, or null when keys do not repeat.
repeat_interval: ?Io.Duration = .fromMilliseconds(40),
/// The held key that repeats.
repeating: ?Repeating = null,

/// What the events of one frame of the pointer say of a scroll, which the
/// frame's end reports as one event.
const Scrolled = struct {
    delta: geometry.Point = .{},
    notches: geometry.Point = .{},
    /// What scrolled, or null from a compositor that did not say.
    source: ?input.Event.Scroll.Source = null,
    has_ended: bool = false,
    time: ?u32 = null,
};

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
    if (seat.cursor_surface) |surface| surface.destroy();
    if (seat.cursor_theme) |theme| theme.destroy();
    seat.* = undefined;
}

/// Follows the seat that the registry numbers `name` and offers at
/// `version`, unless the platform follows one already: it has one seat, the
/// first the compositor names.
pub fn bind(seat: *Seat, registry: *wl.Registry, name: u32, version: u32) Allocator.Error!void {
    if (seat.proxy != null) return;
    const proxy = try registry.bind(name, wl.Seat, version);
    listen(proxy, seat, onSeat);
    seat.proxy = proxy;
    seat.name = name;
}

/// Lets go of the seat if it is the global the registry numbers `name`.
pub fn remove(seat: *Seat, name: u32) void {
    if (seat.proxy != null and seat.name == name) seat.unbind();
}

/// Drops what the seat knows about `surface`, a pop-up's that is closing.
/// The pointer that was on it is on no window until it enters another.
pub fn forgetSurface(seat: *Seat, surface: *wl.Surface) void {
    if (seat.pointer_surface != surface) return;
    seat.pointer_surface = null;
    if (seat.pointer_focus) |window| {
        seat.pointer_focus = null;
        seat.connection.push(window, .pointer_leave);
    }
}

/// Drops what the seat knows about `window`, which is closing.
pub fn forget(seat: *Seat, window: *const Window) void {
    if (seat.pointer_focus == window) seat.pointer_focus = null;
    if (seat.keyboard_focus == window) {
        seat.keyboard_focus = null;
        seat.repeating = null;
        seat.mods = .{};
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

/// The version of `wl_seat` in which each of these joined the protocol.
/// The seat's objects take the version the seat was bound at, and a request
/// newer than that is a protocol error.
const since = struct {
    const seat_release = 5;
    const pointer_release = 3;
    const pointer_frame = 5;
    const keyboard_release = 3;
};

comptime {
    // From version 10 the compositor repeats a held key, and reports each
    // repeat with a key state this seat would read as a release.
    std.debug.assert(wl.Seat.generated_version <= 9);
}

fn unbind(seat: *Seat) void {
    const proxy = seat.proxy orelse return;
    seat.dropPointer();
    seat.dropKeyboard();
    if (proxy.getVersion() >= since.seat_release) proxy.release() else proxy.destroy();
    seat.proxy = null;
}

fn dropPointer(seat: *Seat) void {
    const pointer = seat.pointer orelse return;
    if (seat.cursor_shape) |device| device.destroy();
    seat.cursor_shape = null;
    seat.is_cursor_themed = false;
    if (pointer.getVersion() >= since.pointer_release) pointer.release() else pointer.destroy();
    seat.pointer = null;
    seat.scroll = .{};
    if (seat.pointer_focus) |window| {
        seat.pointer_focus = null;
        seat.connection.push(window, .pointer_leave);
    }
}

fn dropKeyboard(seat: *Seat) void {
    const keyboard = seat.keyboard orelse return;
    if (keyboard.getVersion() >= since.keyboard_release) keyboard.release() else keyboard.destroy();
    seat.keyboard = null;
    seat.repeating = null;
    seat.setKeyboardFocus(null);
}

/// Sends the keys to `window`, or to no window with null, and has the window
/// the keyboard leaves and the one it reaches report their focus.
fn setKeyboardFocus(seat: *Seat, window: ?*Window) void {
    const left = seat.keyboard_focus;
    if (left == window) return;
    // The window the keyboard leaves holds no modifier from now on, and the
    // one it reaches learns them from the `wl_keyboard.modifiers` that the
    // protocol has the compositor send after `enter`.
    if (left) |old| if (seat.mods != input.Mods{}) seat.connection.push(old, .{ .modifiers = .{} });
    seat.mods = .{};
    seat.keyboard_focus = window;
    if (left) |old| old.reportFocus();
    if (window) |new| new.reportFocus();
}

fn onSeat(seat: *Seat, event: wl.Seat.Event) void {
    switch (event) {
        .capabilities => |has| {
            if (!has.capabilities.pointer) {
                seat.dropPointer();
            } else if (seat.pointer == null) {
                const pointer = seat.proxy.?.getPointer() catch |err| return seat.connection.fail(err);
                listen(pointer, seat, onPointer);
                seat.pointer = pointer;
            }
            if (!has.capabilities.keyboard) {
                seat.dropKeyboard();
            } else if (seat.keyboard == null) {
                if (seat.keys == null) seat.keys = Keyboard.init(.{}) catch |err| return seat.connection.fail(err);
                const keyboard = seat.proxy.?.getKeyboard() catch |err| return seat.connection.fail(err);
                listen(keyboard, seat, onKeyboard);
                seat.keyboard = keyboard;
            }
        },
        .name => {},
    }
}

/// Positions are in the logical pixels of the surface under the pointer.
/// A surface is null when it was destroyed while the event was on its way.
fn onPointer(seat: *Seat, event: wl.Pointer.Event) void {
    const connection = seat.connection;
    switch (event) {
        .enter => |enter| {
            seat.serial = enter.serial;
            const target = connection.inputOf(enter.surface) orelse return;
            const window = target.window;
            seat.pointer_focus = window;
            seat.pointer_offset = target.offset;
            seat.pointer_surface = enter.surface;
            seat.pointer_serial = enter.serial;
            seat.pointer_position = .{ .x = target.offset.x + pixels(enter.surface_x), .y = target.offset.y + pixels(enter.surface_y) };
            // The compositor forgets the shape when the pointer leaves.
            seat.showCursor(window);
            connection.push(window, .{ .pointer_move = seat.pointer_position });
        },
        .leave => {
            const window = seat.pointer_focus orelse return;
            seat.pointer_focus = null;
            seat.pointer_surface = null;
            seat.scroll = .{};
            connection.push(window, .pointer_leave);
        },
        .motion => |motion| {
            const window = seat.pointer_focus orelse return;
            seat.pointer_position = .{ .x = seat.pointer_offset.x + pixels(motion.surface_x), .y = seat.pointer_offset.y + pixels(motion.surface_y) };
            connection.push(window, .{ .pointer_move = seat.pointer_position });
        },
        .button => |button| {
            seat.serial = button.serial;
            if (button.state == .pressed) seat.press_serial = button.serial;
            const window = seat.pointer_focus orelse return;
            connection.push(window, .{ .pointer_button = .{
                .position = seat.pointer_position,
                .button = buttonOf(button.button) orelse return,
                .pressed = button.state == .pressed,
            } });
        },
        // A scroll by so many logical pixels, positive toward the bottom
        // or the right.
        .axis => |axis| {
            if (axis.axis == .horizontal_scroll) {
                seat.scroll.delta.x += pixels(axis.value);
            } else {
                seat.scroll.delta.y += pixels(axis.value);
            }
            seat.scroll.time = axis.time;
            // A compositor that sends no frames sends each axis alone.
            const has_frames = if (seat.pointer) |pointer| hasFrames(pointer) else false;
            if (!has_frames) seat.pushScroll();
        },
        .frame => seat.pushScroll(),
        .axis_source => |source| seat.scroll.source = switch (source.axis_source) {
            .wheel, .wheel_tilt => .wheel,
            .finger => .finger,
            .continuous => .continuous,
            _ => null,
        },
        // The fingers lifted, or the device said its scroll ended. The
        // compositor says so for each axis that moved, and the window
        // hears it once.
        .axis_stop => |stop| {
            seat.scroll.has_ended = true;
            seat.scroll.time = stop.time;
        },
        // A wheel's notches, whole from a compositor before version 8 of
        // the seat and in 120ths from one since, which sends the first to
        // no client that hears the second.
        .axis_discrete => |discrete| {
            const notches: f32 = @floatFromInt(discrete.discrete);
            if (discrete.axis == .horizontal_scroll) seat.scroll.notches.x += notches else seat.scroll.notches.y += notches;
        },
        .axis_value120 => |turned| {
            const notches = @as(f32, @floatFromInt(turned.value120)) / 120;
            if (turned.axis == .horizontal_scroll) seat.scroll.notches.x += notches else seat.scroll.notches.y += notches;
        },
        // Which way the fingers moved for a delta, which the delta already
        // follows as the person set it.
        .axis_relative_direction => {},
    }
}

/// Gives the pointer the shape `window` wants, if the pointer is over it,
/// or hides it while the window's user types, with `wl_pointer.set_cursor`
/// and no surface, as the protocol hides a pointer. Where the compositor
/// offers no cursor shape manager a shape does nothing, and the pointer
/// keeps the image the compositor gave it, until a hide takes that image
/// away: from then on the pointer takes its shape's image from the cursor
/// theme, as a client without the shape protocol shows one.
pub fn showCursor(seat: *Seat, window: *const Window) void {
    if (seat.pointer_focus != window) return;
    const pointer = seat.pointer orelse return;
    const device = seat.cursorShape();
    if (window.is_cursor_hidden) {
        if (device == null) seat.is_cursor_themed = true;
        pointer.setCursor(seat.pointer_serial, null, 0, 0);
    } else if (device) |shapes| {
        shapes.setShape(seat.pointer_serial, shapeOf(window.cursor));
    } else if (seat.is_cursor_themed) {
        seat.showThemed(pointer, window.cursor);
    }
}

/// The size of the cursor theme's images, which is XCursor's default.
const cursor_size = 24;

/// Gives the pointer the image of `shape` from the default cursor theme,
/// or the theme's default image where it has none of that name.
fn showThemed(seat: *Seat, pointer: *wl.Pointer, shape: zui.backend.Cursor) void {
    const connection = seat.connection;
    const theme = seat.cursor_theme orelse loaded: {
        const shm = connection.shm orelse return;
        seat.cursor_theme = wl.CursorTheme.load(null, cursor_size, shm) catch {
            log.warn("no cursor theme loads, so the pointer stays hidden until it leaves the window", .{});
            return;
        };
        break :loaded seat.cursor_theme.?;
    };
    // The theme names a shape with dashes where the protocol has
    // underscores: `e-resize` for `e_resize`.
    var name: [32:0]u8 = @splat(0);
    const tag = @tagName(shape);
    for (name[0..@min(tag.len, name.len)], tag[0..@min(tag.len, name.len)]) |*to, from| to.* = if (from == '_') '-' else from;
    const cursor = theme.getCursor(&name) orelse theme.getCursor("default") orelse theme.getCursor("left_ptr") orelse return;
    if (cursor.image_count == 0) return;
    const image = cursor.images[0];
    const buffer = image.getBuffer() catch |err| return connection.fail(err);
    const surface = seat.cursor_surface orelse made: {
        seat.cursor_surface = connection.compositor.?.createSurface() catch |err| return connection.fail(err);
        break :made seat.cursor_surface.?;
    };
    surface.attach(buffer, 0, 0);
    surface.damage(0, 0, @intCast(image.width), @intCast(image.height));
    surface.commit();
    pointer.setCursor(seat.pointer_serial, surface, @intCast(image.hotspot_x), @intCast(image.hotspot_y));
}

/// The pointer's cursor shape device, made on first use. Null when the seat
/// has no pointer or the compositor no manager.
fn cursorShape(seat: *Seat) ?*wp.CursorShapeDeviceV1 {
    if (seat.cursor_shape) |device| return device;
    const pointer = seat.pointer orelse return null;
    const manager = seat.connection.cursor_shape_manager orelse return null;
    seat.cursor_shape = manager.getPointer(pointer) catch |err| {
        seat.connection.fail(err);
        return null;
    };
    return seat.cursor_shape;
}

/// The protocol's name for `cursor`. zui names its shapes as the protocol
/// does, so a shape it lacks fails to compile here.
fn shapeOf(cursor: zui.backend.Cursor) wp.CursorShapeDeviceV1.Shape {
    return switch (cursor) {
        inline else => |each| @field(wp.CursorShapeDeviceV1.Shape, @tagName(each)),
    };
}

/// Whether the compositor groups this pointer's events with `frame`.
fn hasFrames(pointer: *wl.Pointer) bool {
    return pointer.getVersion() >= since.pointer_frame;
}

/// A length the protocol counts in 256ths of a logical pixel, as a float.
fn pixels(fixed: wl.Fixed) f32 {
    return @floatCast(fixed.toDouble());
}

/// Reports what the pointer scrolled on both axes as one event, with what
/// the frame said of its source, and that it ended when the frame said so.
fn pushScroll(seat: *Seat) void {
    const scrolled = seat.scroll;
    seat.scroll = .{};
    if (scrolled.delta.x == 0 and scrolled.delta.y == 0 and !scrolled.has_ended) return;
    const window = seat.pointer_focus orelse return;
    // A compositor that names no source tells no more than how far. One
    // that only says a scroll ended speaks of a device with no notch.
    const source = scrolled.source orelse if (scrolled.has_ended) .continuous else {
        seat.connection.push(window, .{ .scroll = .{ .position = seat.pointer_position, .delta = scrolled.delta } });
        return;
    };
    seat.connection.push(window, .{ .scroll_from = .{
        .position = seat.pointer_position,
        .delta = scrolled.delta,
        .source = source,
        .has_ended = scrolled.has_ended,
        .time = scrolled.time,
        .notches = scrolled.notches,
    } });
}

/// A key is a Linux input event code, such as `KEY_A`. A surface is null
/// when it was destroyed while the event was on its way.
fn onKeyboard(seat: *Seat, event: wl.Keyboard.Event) void {
    switch (event) {
        .keymap => |keymap| seat.setKeymap(keymap.format, keymap.fd, keymap.size),
        .enter => |enter| {
            seat.serial = enter.serial;
            const target = seat.connection.inputOf(enter.surface);
            seat.setKeyboardFocus(if (target) |found| found.window else null);
            // Each window keeps the layout it last heard of.
            seat.pushLayout();
        },
        .leave => {
            seat.repeating = null;
            seat.setKeyboardFocus(null);
        },
        .key => |key| {
            seat.serial = key.serial;
            const keys = if (seat.keys) |*keys| keys else return;
            const pressed = key.state == .pressed;
            const press = keys.key(key.key, pressed);
            seat.pushPress(press, pressed, false);
            if (!pressed) {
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
            const group = keys.group;
            keys.updateModifiers(modifiers.mods_depressed, modifiers.mods_latched, modifiers.mods_locked, modifiers.group);
            seat.pushModifiers(keys.modifiers());
            if (keys.group != group) seat.pushLayout();
        },
        // A held key repeats `rate` times a second, after `delay`
        // milliseconds. A rate of zero turns repeating off.
        .repeat_info => |info| {
            seat.repeat_delay = .fromMilliseconds(@max(0, info.delay));
            seat.repeat_interval = if (info.rate > 0) .fromNanoseconds(@divTrunc(std.time.ns_per_s, info.rate)) else null;
            if (seat.repeat_interval == null) seat.repeating = null;
        },
    }
}

/// Reports the modifiers in effect to the window the keys go to, when they
/// are not what it last heard.
fn pushModifiers(seat: *Seat, mods: input.Mods) void {
    const window = seat.keyboard_focus orelse return;
    if (mods == seat.mods) return;
    seat.mods = mods;
    seat.connection.push(window, .{ .modifiers = mods });
}

/// Reports the keyboard's layout to the window the keys go to, so that
/// the text of its shortcuts follows the layout. The event points into the
/// keyboard, which keeps it until the keymap or the group changes.
fn pushLayout(seat: *Seat) void {
    const window = seat.keyboard_focus orelse return;
    const keys = if (seat.keys) |*keys| keys else return;
    seat.connection.push(window, .{ .keyboard_layout = keys.keyboardLayout() });
}

/// Reports a press or a release, and after a press the text it types.
fn pushPress(seat: *Seat, press: Keyboard.Press, pressed: bool, is_repeat: bool) void {
    const window = seat.keyboard_focus orelse return;
    seat.connection.push(window, .{ .key = .{ .keystroke = press.keystroke, .pressed = pressed, .repeat = is_repeat } });
    if (press.text) |text| seat.connection.push(window, .{ .text = text });
}

/// Reads the keymap the compositor shares as `size` bytes of `fd`, which
/// this function owns and closes.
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
        error.OutOfMemory => return seat.connection.fail(error.OutOfMemory),
        error.InvalidKeymap => return log.warn("the keymap does not compile, so keys keep the meaning they had", .{}),
    };
    seat.pushLayout();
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

test pixels {
    try std.testing.expectEqual(1.5, pixels(@fromBackingInt(384)));
    try std.testing.expectEqual(-0.25, pixels(@fromBackingInt(-64)));
    try std.testing.expectEqual(10, pixels(.fromInt(10)));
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
    if (!hasFrames(pointer)) return error.SkipZigTest;

    onPointer(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .surface_x = .fromInt(10), .surface_y = .fromInt(20) } });
    onPointer(seat, .{ .axis = .{ .time = 0, .axis = .vertical_scroll, .value = .fromInt(15) } });
    onPointer(seat, .{ .axis = .{ .time = 0, .axis = .horizontal_scroll, .value = .fromInt(-3) } });
    onPointer(seat, .frame);
    onPointer(seat, .frame);
    onPointer(seat, .{ .leave = .{ .serial = 0, .surface = window.wl_surface } });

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

test "a scroll says what it came from, its notches, and that the fingers lifted" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "scroll source" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);

    const seat = &platform.connection.seat;
    const pointer = seat.pointer orelse return error.SkipZigTest;
    if (!hasFrames(pointer)) return error.SkipZigTest;

    onPointer(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .surface_x = .fromInt(10), .surface_y = .fromInt(20) } });
    // Fingers scroll, and lift in a frame that scrolls nothing.
    onPointer(seat, .{ .axis_source = .{ .axis_source = .finger } });
    onPointer(seat, .{ .axis = .{ .time = 700, .axis = .vertical_scroll, .value = .fromInt(4) } });
    onPointer(seat, .frame);
    onPointer(seat, .{ .axis_source = .{ .axis_source = .finger } });
    onPointer(seat, .{ .axis_stop = .{ .time = 716, .axis = .vertical_scroll } });
    onPointer(seat, .{ .axis_stop = .{ .time = 716, .axis = .horizontal_scroll } });
    onPointer(seat, .frame);
    // A wheel turns a notch and a half.
    onPointer(seat, .{ .axis_source = .{ .axis_source = .wheel } });
    onPointer(seat, .{ .axis_value120 = .{ .axis = .vertical_scroll, .value120 = 180 } });
    onPointer(seat, .{ .axis = .{ .time = 900, .axis = .vertical_scroll, .value = .fromInt(22) } });
    onPointer(seat, .frame);
    // A compositor that names no source.
    onPointer(seat, .{ .axis = .{ .time = 950, .axis = .vertical_scroll, .value = .fromInt(1) } });
    onPointer(seat, .frame);

    _ = try display_test.expectEvent(&platform, window, .pointer_move);
    const moved = try display_test.expectEvent(&platform, window, .scroll_from);
    try std.testing.expectEqual(input.Event.Scroll{ .position = .{ .x = 10, .y = 20 }, .delta = .{ .y = 4 }, .source = .finger, .time = 700 }, moved);
    const lifted = try display_test.expectEvent(&platform, window, .scroll_from);
    try std.testing.expectEqual(input.Event.Scroll{ .position = .{ .x = 10, .y = 20 }, .source = .finger, .has_ended = true, .time = 716 }, lifted);
    const turned = try display_test.expectEvent(&platform, window, .scroll_from);
    try std.testing.expectEqual(input.Event.Scroll{ .position = .{ .x = 10, .y = 20 }, .delta = .{ .y = 22 }, .source = .wheel, .time = 900, .notches = .{ .y = 1.5 } }, turned);
    // No source, and no more than how far.
    const plain = try display_test.expectEvent(&platform, window, .scroll);
    try std.testing.expectEqual(geometry.Point{ .x = 10, .y = 20 }, plain.position);
    try std.testing.expectEqual(geometry.Point{ .y = 1 }, plain.delta);
}

test "a shape reaches the compositor when the pointer enters, and at once while it is there" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "shape" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);

    const seat = &platform.connection.seat;
    if (seat.pointer == null or platform.connection.cursor_shape_manager == null) return error.SkipZigTest;
    // Away from the window, a shape waits for the pointer.
    onPointer(seat, .{ .leave = .{ .serial = 0, .surface = window.wl_surface } });
    window.setCursor(.text);
    try std.testing.expectEqual(null, seat.cursor_shape);
    onPointer(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .surface_x = .fromInt(10), .surface_y = .fromInt(20) } });
    try std.testing.expect(seat.cursor_shape != null);
    window.setCursor(.grab);
    // The compositor takes both requests without a protocol error.
    try display_test.drain(&platform);
    try std.testing.expectEqual(.grab, window.cursor);
}

/// A seat whose keyboard has the US layout and sends its keys to `window`.
fn seatWithKeys(platform: *@import("Platform.zig"), window: *Window) !*Seat {
    const seat = &platform.connection.seat;
    if (seat.keys == null) seat.keys = try Keyboard.init(.{});
    try seat.keys.?.setKeymapFromNames("us", "");
    var held: wl.Array = .{ .size = 0, .alloc = 0, .data = null };
    onKeyboard(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .keys = &held } });
    return seat;
}

/// What a keyboard reports when the key with the Linux input event code
/// `code` goes down or up.
fn keyEvent(code: u32, state: wl.Keyboard.KeyState) wl.Keyboard.Event {
    return .{ .key = .{ .serial = 0, .time = 0, .key = code, .state = state } };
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
    onKeyboard(seat, keyEvent(key_a, .pressed));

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

    onKeyboard(seat, keyEvent(key_a, .released));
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
    onKeyboard(seat, keyEvent(key_left_shift, .pressed));
    try std.testing.expect((try display_test.expectEvent(&platform, window, .key)).pressed);
    try display_test.expectNoEvent(&platform, window, .key);
    onKeyboard(seat, keyEvent(key_left_shift, .released));
    try std.testing.expect(!(try display_test.expectEvent(&platform, window, .key)).pressed);

    onKeyboard(seat, .{ .repeat_info = .{ .rate = 0, .delay = 20 } });
    onKeyboard(seat, keyEvent(key_a, .pressed));
    try std.testing.expect(!(try display_test.expectEvent(&platform, window, .key)).repeat);
    try display_test.expectNoEvent(&platform, window, .key);
}

test "the keyboard's enter and leave report the focus of a window that no configure activates" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "keyboard focus" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try std.testing.expect(!try display_test.expectEvent(&platform, window, .focus));

    // This hands the window what a compositor that activates no window
    // still sends: the keyboard.
    const seat = &platform.connection.seat;
    var held: wl.Array = .{ .size = 0, .alloc = 0, .data = null };
    onKeyboard(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .keys = &held } });
    try std.testing.expect(try display_test.expectEvent(&platform, window, .focus));
    onKeyboard(seat, .{ .leave = .{ .serial = 0, .surface = window.wl_surface } });
    try std.testing.expect(!try display_test.expectEvent(&platform, window, .focus));

    // A keyboard that goes away takes the focus with it.
    onKeyboard(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .keys = &held } });
    try std.testing.expect(try display_test.expectEvent(&platform, window, .focus));
    if (seat.keyboard == null) return;
    onSeat(seat, .{ .capabilities = .{ .capabilities = .{ .pointer = seat.pointer != null } } });
    try std.testing.expect(!try display_test.expectEvent(&platform, window, .focus));
    try std.testing.expectEqual(null, seat.keyboard);
}

test "a key stops repeating when the keyboard leaves the window" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "leave" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = try seatWithKeys(&platform, window);

    onKeyboard(seat, .{ .repeat_info = .{ .rate = 50, .delay = 20 } });
    onKeyboard(seat, keyEvent(key_a, .pressed));
    _ = try display_test.expectEvent(&platform, window, .key);
    onKeyboard(seat, .{ .leave = .{ .serial = 0, .surface = window.wl_surface } });
    // A repeat may have been due before the leave. None comes after.
    try display_test.drain(&platform);
    try display_test.expectNoEvent(&platform, window, .key);
}

/// What a keyboard reports when the modifiers in `depressed`, a mask of the
/// keymap's modifier indices, are held.
fn modifiersEvent(depressed: u32) wl.Keyboard.Event {
    return .{ .modifiers = .{ .serial = 0, .mods_depressed = depressed, .mods_latched = 0, .mods_locked = 0, .group = 0 } };
}

test "a change of the modifiers reaches the window once, and the window the keyboard leaves holds none" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "modifiers" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = try seatWithKeys(&platform, window);
    const layout = seat.keys.?.layout.?;
    const shift = @as(u32, 1) << @intCast(layout.shift);
    const ctrl = @as(u32, 1) << @intCast(layout.ctrl);

    onKeyboard(seat, modifiersEvent(shift | ctrl));
    try std.testing.expectEqual(input.Mods{ .ctrl = true, .shift = true }, try display_test.expectEvent(&platform, window, .modifiers));
    // The same modifiers again are no change.
    onKeyboard(seat, modifiersEvent(shift | ctrl));
    try display_test.expectNoEvent(&platform, window, .modifiers);
    onKeyboard(seat, modifiersEvent(shift));
    try std.testing.expectEqual(input.Mods{ .shift = true }, try display_test.expectEvent(&platform, window, .modifiers));

    onKeyboard(seat, .{ .leave = .{ .serial = 0, .surface = window.wl_surface } });
    try std.testing.expectEqual(input.Mods{}, try display_test.expectEvent(&platform, window, .modifiers));
}

test "the keyboard's layout reaches the window as the keyboard enters it, and again when the group changes" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "layout" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = &platform.connection.seat;
    if (seat.keys == null) seat.keys = try Keyboard.init(.{});
    try seat.keys.?.setKeymapFromNames("us,de", ",");
    var held: wl.Array = .{ .size = 0, .alloc = 0, .data = null };
    onKeyboard(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .keys = &held } });
    try std.testing.expectEqualStrings("English (US)", (try display_test.expectEvent(&platform, window, .keyboard_layout)).name);

    const group: wl.Keyboard.Event = .{ .modifiers = .{ .serial = 0, .mods_depressed = 0, .mods_latched = 0, .mods_locked = 0, .group = 1 } };
    onKeyboard(seat, group);
    const german = try display_test.expectEvent(&platform, window, .keyboard_layout);
    try std.testing.expectEqualStrings("German", german.name);
    try std.testing.expectEqual(input.Key.char('['), german.standsFor(.char('ü')).?);
    // The same group again is no change.
    onKeyboard(seat, group);
    try display_test.expectNoEvent(&platform, window, .keyboard_layout);
}

test "caps lock reaches the window as a modifier" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "caps lock" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const seat = try seatWithKeys(&platform, window);
    const caps_lock = @as(u32, 1) << @intCast(seat.keys.?.layout.?.caps_lock);

    onKeyboard(seat, .{ .modifiers = .{ .serial = 0, .mods_depressed = 0, .mods_latched = 0, .mods_locked = caps_lock, .group = 0 } });
    try std.testing.expectEqual(input.Mods{ .caps_lock = true }, try display_test.expectEvent(&platform, window, .modifiers));
}

test "a hidden pointer reaches the compositor while the pointer is over the window" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "hidden" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);

    const seat = &platform.connection.seat;
    if (seat.pointer == null) return error.SkipZigTest;
    onPointer(seat, .{ .enter = .{ .serial = 0, .surface = window.wl_surface, .surface_x = .fromInt(10), .surface_y = .fromInt(20) } });
    window.setCursorHidden(true);
    try std.testing.expect(window.is_cursor_hidden);
    window.setCursorHidden(false);
    // A compositor with no cursor shapes gets the pointer back as an image
    // of the cursor theme on a surface of the seat's.
    if (platform.connection.cursor_shape_manager == null) {
        try std.testing.expect(seat.is_cursor_themed);
        try std.testing.expect(seat.cursor_surface != null);
    }
    // The compositor takes both requests without a protocol error.
    try display_test.drain(&platform);
    try std.testing.expect(!window.is_cursor_hidden);
}
