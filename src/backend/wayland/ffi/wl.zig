//! The core Wayland protocol, as libwayland-client speaks it, behind typed
//! wrappers. Each wrapper is an opaque type. Its methods are the requests the
//! platform sends, and its `Event` is what a listener receives, with the
//! listener's context as a typed pointer.
//!
//! A wrapper covers what the platform uses and nothing more. A global's
//! wrapper names its interface and the newest version of it that the
//! wrapper's listener handles, and `Registry.bind` never binds a newer one.
//!
//! The shape follows the protocol wrappers under std/os/uefi/protocol: the
//! foreign object is the type, a method wraps one call, and a failure is a
//! Zig error.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const posix = std.posix;

const c = @import("wayland_c");
const zui = @import("zui");

const object = @import("object.zig");
const assertAdded = object.assertAdded;
const contextOf = object.contextOf;
const fixedToFloat = object.fixedToFloat;
const raw = object.raw;
const wrap = object.wrap;

/// The connection to the compositor.
pub const Display = opaque {
    pub const Raw: type = c.struct_wl_display;

    pub const ConnectError = error{
        /// No compositor answers at the name given, or the environment
        /// names none.
        NoDisplay,
    };

    /// The connection is dead after either of these.
    pub const Error = error{
        /// The compositor closed the connection, or the socket failed.
        ConnectionLost,
        /// The compositor rejected a request. `protocolError` says which.
        ProtocolError,
    };

    pub const FlushError = Error || error{
        /// The socket is full, and some requests stay buffered until it
        /// can be written again.
        WouldBlock,
    };

    /// What the compositor objected to.
    pub const ProtocolError = struct {
        /// The interface of the object the bad request was sent to, when
        /// libwayland knows it.
        interface: ?[:0]const u8,
        id: u32,
        /// The error's number in that interface's `error` enum.
        code: u32,
    };

    /// Connects to the display named `name`. When `name` is null,
    /// libwayland reads it from `WAYLAND_DISPLAY` in the environment.
    pub fn connect(name: ?[*:0]const u8) ConnectError!*Display {
        return @ptrCast(c.wl_display_connect(name) orelse return error.NoDisplay);
    }

    pub fn disconnect(display: *Display) void {
        c.wl_display_disconnect(raw(display));
    }

    /// The descriptor that turns readable when the compositor has sent
    /// something.
    pub fn fd(display: *Display) posix.fd_t {
        return c.wl_display_get_fd(raw(display));
    }

    /// Sends the requests made so far.
    pub fn flush(display: *Display) FlushError!void {
        const rc = c.wl_display_flush(raw(display));
        if (rc >= 0) return;
        return switch (posix.errno(rc)) {
            .AGAIN => error.WouldBlock,
            else => display.failure(),
        };
    }

    /// Announces that this thread will read the descriptor. Returns false
    /// when events wait to be dispatched first. After true, the caller
    /// owes one `readEvents` or one `cancelRead`.
    pub fn prepareRead(display: *Display) bool {
        return c.wl_display_prepare_read(raw(display)) == 0;
    }

    pub fn cancelRead(display: *Display) void {
        c.wl_display_cancel_read(raw(display));
    }

    /// Reads what the compositor sent into libwayland's queue, without
    /// blocking and without calling a listener.
    pub fn readEvents(display: *Display) Error!void {
        if (c.wl_display_read_events(raw(display)) < 0) return display.failure();
    }

    /// Calls the listeners of the events already read.
    pub fn dispatchPending(display: *Display) Error!void {
        if (c.wl_display_dispatch_pending(raw(display)) < 0) return display.failure();
    }

    /// Blocks until the compositor has answered every request made so far,
    /// and calls the listeners of what it sent.
    pub fn roundtrip(display: *Display) Error!void {
        if (c.wl_display_roundtrip(raw(display)) < 0) return display.failure();
    }

    pub fn getRegistry(display: *Display) Allocator.Error!*Registry {
        return wrap(Registry, c.wl_display_get_registry(raw(display)));
    }

    /// What the compositor objected to, after `error.ProtocolError`.
    pub fn protocolError(display: *Display) ProtocolError {
        var interface: [*c]const c.struct_wl_interface = null;
        var id: u32 = 0;
        const code = c.wl_display_get_protocol_error(raw(display), &interface, &id);
        return .{
            .interface = if (interface != null) std.mem.span(interface.*.name) else null,
            .id = id,
            .code = code,
        };
    }

    /// The display as a renderer takes it.
    pub fn toBackend(display: *Display) *zui.backend.WaylandDisplay {
        return @ptrCast(display);
    }

    fn failure(display: *Display) Error {
        const code = c.wl_display_get_error(raw(display));
        return if (code == @backingInt(posix.E.PROTO)) error.ProtocolError else error.ConnectionLost;
    }
};

/// The list of what the compositor offers.
pub const Registry = opaque {
    pub const Raw: type = c.struct_wl_registry;

    pub const Event = union(enum) {
        global: Global,
        /// The global with this number is gone.
        global_remove: u32,
    };

    /// One thing the compositor offers.
    pub const Global = struct {
        /// The number the compositor gave this global.
        name: u32,
        interface: [:0]const u8,
        /// The newest version of the interface the compositor speaks.
        version: u32,

        /// Whether this global is one that the wrapper `T` wraps.
        pub fn is(global: Global, comptime T: type) bool {
            return std.mem.eql(u8, global.interface, T.name);
        }
    };

    pub fn setListener(
        registry: *Registry,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn global(data: ?*anyopaque, _: ?*Raw, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .global = .{
                    .name = name,
                    .interface = std.mem.span(interface),
                    .version = version,
                } });
            }
            fn globalRemove(data: ?*anyopaque, _: ?*Raw, name: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .global_remove = name });
            }
            const listener: c.struct_wl_registry_listener = .{ .global = global, .global_remove = globalRemove };
        };
        assertAdded(c.wl_registry_add_listener(raw(registry), &thunks.listener, context));
    }

    /// Binds `global` as a `T`, at the version the compositor offers or the
    /// newest one `T` handles, whichever is older.
    pub fn bind(registry: *Registry, global: Global, comptime T: type) Allocator.Error!*T {
        assert(global.is(T));
        const version = @min(global.version, T.version);
        return @ptrCast(c.wl_registry_bind(raw(registry), global.name, T.interface, version) orelse return error.OutOfMemory);
    }

    pub fn destroy(registry: *Registry) void {
        c.wl_registry_destroy(raw(registry));
    }
};

/// Makes surfaces.
pub const Compositor = opaque {
    pub const Raw: type = c.struct_wl_compositor;
    pub const name = "wl_compositor";
    pub const interface = &c.wl_compositor_interface;
    /// Version 6 has a surface say which integer scale it prefers.
    pub const version = 6;

    pub fn createSurface(compositor: *Compositor) Allocator.Error!*Surface {
        return wrap(Surface, c.wl_compositor_create_surface(raw(compositor)));
    }

    pub fn destroy(compositor: *Compositor) void {
        c.wl_compositor_destroy(raw(compositor));
    }
};

/// A rectangle of pixels on screen. What it shows changes on `commit`,
/// which applies every request made since the last one.
pub const Surface = opaque {
    pub const Raw: type = c.struct_wl_surface;

    pub const Event = union(enum) {
        /// The integer scale the compositor would like the surface's
        /// buffers drawn at. A compositor older than version 6 never says.
        preferred_buffer_scale: i32,
    };

    pub fn setListener(
        surface: *Surface,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn enter(_: ?*anyopaque, _: ?*Raw, _: ?*c.struct_wl_output) callconv(.c) void {}
            fn leave(_: ?*anyopaque, _: ?*Raw, _: ?*c.struct_wl_output) callconv(.c) void {}
            fn preferredBufferScale(data: ?*anyopaque, _: ?*Raw, factor: i32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .preferred_buffer_scale = factor });
            }
            fn preferredBufferTransform(_: ?*anyopaque, _: ?*Raw, _: u32) callconv(.c) void {}
            const listener: c.struct_wl_surface_listener = .{
                .enter = enter,
                .leave = leave,
                .preferred_buffer_scale = preferredBufferScale,
                .preferred_buffer_transform = preferredBufferTransform,
            };
        };
        assertAdded(c.wl_surface_add_listener(raw(surface), &thunks.listener, context));
    }

    pub fn destroy(surface: *Surface) void {
        c.wl_surface_destroy(raw(surface));
    }

    /// Makes `buffer` the surface's contents, or with null removes them.
    pub fn attach(surface: *Surface, buffer: ?*Buffer) void {
        c.wl_surface_attach(raw(surface), if (buffer) |b| raw(b) else null, 0, 0);
    }

    /// Says that all of the attached buffer differs from the last one.
    pub fn damageAll(surface: *Surface) void {
        const max = std.math.maxInt(i32);
        if (c.wl_surface_get_version(raw(surface)) >= c.WL_SURFACE_DAMAGE_BUFFER_SINCE_VERSION) {
            c.wl_surface_damage_buffer(raw(surface), 0, 0, max, max);
        } else {
            c.wl_surface_damage(raw(surface), 0, 0, max, max);
        }
    }

    /// Asks to be told when the compositor is ready for the frame after
    /// the next commit.
    pub fn frame(surface: *Surface) Allocator.Error!*Callback {
        return wrap(Callback, c.wl_surface_frame(raw(surface)));
    }

    /// Says that the surface's buffers hold `scale` pixels for each
    /// logical pixel in both directions.
    pub fn setBufferScale(surface: *Surface, scale: i32) void {
        assert(c.wl_surface_get_version(raw(surface)) >= c.WL_SURFACE_SET_BUFFER_SCALE_SINCE_VERSION);
        c.wl_surface_set_buffer_scale(raw(surface), scale);
    }

    pub fn commit(surface: *Surface) void {
        c.wl_surface_commit(raw(surface));
    }

    /// The surface as a renderer takes it.
    pub fn toBackend(surface: *Surface) *zui.backend.WaylandSurface {
        return @ptrCast(surface);
    }
};

/// A notice that arrives once.
pub const Callback = opaque {
    pub const Raw: type = c.struct_wl_callback;

    pub const Event = union(enum) { done };

    pub fn setListener(
        callback: *Callback,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn done(data: ?*anyopaque, _: ?*Raw, _: u32) callconv(.c) void {
                handler(contextOf(Context, data), .done);
            }
            const listener: c.struct_wl_callback_listener = .{ .done = done };
        };
        assertAdded(c.wl_callback_add_listener(raw(callback), &thunks.listener, context));
    }

    pub fn destroy(callback: *Callback) void {
        c.wl_callback_destroy(raw(callback));
    }
};

/// Shares memory with the compositor, for buffers drawn on the CPU.
pub const Shm = opaque {
    pub const Raw: type = c.struct_wl_shm;
    pub const name = "wl_shm";
    pub const interface = &c.wl_shm_interface;
    pub const version = 1;

    /// How a pixel is laid out. Every compositor takes these two.
    pub const Format = enum(u32) {
        /// Blue, green, red, alpha in memory, with color premultiplied.
        argb8888 = 0,
        /// Blue, green, red in memory, and a byte the compositor ignores.
        xrgb8888 = 1,
    };

    /// Shares the first `size` bytes of the file `file` with the
    /// compositor, which maps them. The caller may close `file` after.
    pub fn createPool(shm: *Shm, file: posix.fd_t, size: i32) Allocator.Error!*ShmPool {
        return wrap(ShmPool, c.wl_shm_create_pool(raw(shm), file, size));
    }

    pub fn destroy(shm: *Shm) void {
        c.wl_shm_destroy(raw(shm));
    }
};

/// Memory shared with the compositor.
pub const ShmPool = opaque {
    pub const Raw: type = c.struct_wl_shm_pool;

    /// Makes a buffer of the pool's bytes from `offset`, as `height` rows
    /// of `stride` bytes that each hold `width` pixels.
    pub fn createBuffer(
        pool: *ShmPool,
        offset: i32,
        width: i32,
        height: i32,
        stride: i32,
        format: Shm.Format,
    ) Allocator.Error!*Buffer {
        return wrap(Buffer, c.wl_shm_pool_create_buffer(raw(pool), offset, width, height, stride, @backingInt(format)));
    }

    /// The memory stays shared while a buffer made from the pool lives.
    pub fn destroy(pool: *ShmPool) void {
        c.wl_shm_pool_destroy(raw(pool));
    }
};

/// Pixels a surface can show.
pub const Buffer = opaque {
    pub const Raw: type = c.struct_wl_buffer;

    pub fn destroy(buffer: *Buffer) void {
        c.wl_buffer_destroy(raw(buffer));
    }
};

/// A set of input devices that one person uses.
pub const Seat = opaque {
    pub const Raw: type = c.struct_wl_seat;
    pub const name = "wl_seat";
    pub const interface = &c.wl_seat_interface;
    /// Version 9 is the last one in which the client repeats a held key
    /// itself, as this platform does.
    pub const version = 9;

    pub const Event = union(enum) {
        capabilities: Capabilities,
    };

    /// The kinds of device a seat has now.
    pub const Capabilities = struct {
        pointer: bool,
        keyboard: bool,
    };

    pub fn setListener(
        seat: *Seat,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn capabilities(data: ?*anyopaque, _: ?*Raw, bits: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .capabilities = .{
                    .pointer = bits & c.WL_SEAT_CAPABILITY_POINTER != 0,
                    .keyboard = bits & c.WL_SEAT_CAPABILITY_KEYBOARD != 0,
                } });
            }
            fn seatName(_: ?*anyopaque, _: ?*Raw, _: [*c]const u8) callconv(.c) void {}
            const listener: c.struct_wl_seat_listener = .{ .capabilities = capabilities, .name = seatName };
        };
        assertAdded(c.wl_seat_add_listener(raw(seat), &thunks.listener, context));
    }

    pub fn getPointer(seat: *Seat) Allocator.Error!*Pointer {
        return wrap(Pointer, c.wl_seat_get_pointer(raw(seat)));
    }

    pub fn getKeyboard(seat: *Seat) Allocator.Error!*Keyboard {
        return wrap(Keyboard, c.wl_seat_get_keyboard(raw(seat)));
    }

    pub fn destroy(seat: *Seat) void {
        if (c.wl_seat_get_version(raw(seat)) >= c.WL_SEAT_RELEASE_SINCE_VERSION) {
            c.wl_seat_release(raw(seat));
        } else {
            c.wl_seat_destroy(raw(seat));
        }
    }
};

/// A mouse, a touchpad, or anything else that moves the pointer.
pub const Pointer = opaque {
    pub const Raw: type = c.struct_wl_pointer;

    /// Positions are in the logical pixels of the surface under the
    /// pointer.
    pub const Event = union(enum) {
        /// The pointer came onto `surface`, which is null when the surface
        /// was destroyed while the event was on its way.
        enter: struct { surface: ?*Surface, x: f32, y: f32 },
        leave,
        motion: struct { x: f32, y: f32 },
        /// `button` is a Linux input event code, such as `BTN_LEFT`.
        button: struct { button: u32, pressed: bool },
        /// A scroll by `value` logical pixels, positive toward the bottom
        /// or the right.
        axis: struct { axis: Axis, value: f32 },
        /// The events since the last frame happened together. A compositor
        /// older than version 5 never sends it.
        frame,
    };

    pub const Axis = enum { vertical, horizontal };

    pub fn setListener(
        pointer: *Pointer,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn enter(data: ?*anyopaque, _: ?*Raw, _: u32, surface: ?*Surface.Raw, x: i32, y: i32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .enter = .{
                    .surface = @ptrCast(surface),
                    .x = fixedToFloat(x),
                    .y = fixedToFloat(y),
                } });
            }
            fn leave(data: ?*anyopaque, _: ?*Raw, _: u32, _: ?*Surface.Raw) callconv(.c) void {
                handler(contextOf(Context, data), .leave);
            }
            fn motion(data: ?*anyopaque, _: ?*Raw, _: u32, x: i32, y: i32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .motion = .{ .x = fixedToFloat(x), .y = fixedToFloat(y) } });
            }
            fn button(data: ?*anyopaque, _: ?*Raw, _: u32, _: u32, code: u32, state: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .button = .{
                    .button = code,
                    .pressed = state == c.WL_POINTER_BUTTON_STATE_PRESSED,
                } });
            }
            fn axis(data: ?*anyopaque, _: ?*Raw, _: u32, which: u32, value: i32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .axis = .{
                    .axis = if (which == c.WL_POINTER_AXIS_HORIZONTAL_SCROLL) .horizontal else .vertical,
                    .value = fixedToFloat(value),
                } });
            }
            fn frame(data: ?*anyopaque, _: ?*Raw) callconv(.c) void {
                handler(contextOf(Context, data), .frame);
            }
            fn axisSource(_: ?*anyopaque, _: ?*Raw, _: u32) callconv(.c) void {}
            fn axisStop(_: ?*anyopaque, _: ?*Raw, _: u32, _: u32) callconv(.c) void {}
            fn axisDiscrete(_: ?*anyopaque, _: ?*Raw, _: u32, _: i32) callconv(.c) void {}
            fn axisValue120(_: ?*anyopaque, _: ?*Raw, _: u32, _: i32) callconv(.c) void {}
            fn axisRelativeDirection(_: ?*anyopaque, _: ?*Raw, _: u32, _: u32) callconv(.c) void {}
            const listener: c.struct_wl_pointer_listener = .{
                .enter = enter,
                .leave = leave,
                .motion = motion,
                .button = button,
                .axis = axis,
                .frame = frame,
                .axis_source = axisSource,
                .axis_stop = axisStop,
                .axis_discrete = axisDiscrete,
                .axis_value120 = axisValue120,
                .axis_relative_direction = axisRelativeDirection,
            };
        };
        assertAdded(c.wl_pointer_add_listener(raw(pointer), &thunks.listener, context));
    }

    /// Whether the compositor groups this pointer's events with `frame`.
    pub fn hasFrames(pointer: *Pointer) bool {
        return c.wl_pointer_get_version(raw(pointer)) >= c.WL_POINTER_FRAME_SINCE_VERSION;
    }

    pub fn destroy(pointer: *Pointer) void {
        if (c.wl_pointer_get_version(raw(pointer)) >= c.WL_POINTER_RELEASE_SINCE_VERSION) {
            c.wl_pointer_release(raw(pointer));
        } else {
            c.wl_pointer_destroy(raw(pointer));
        }
    }
};

/// A keyboard. It reports keys by their place on the board, and the keymap
/// says what each one means.
pub const Keyboard = opaque {
    pub const Raw: type = c.struct_wl_keyboard;

    pub const Event = union(enum) {
        /// The keymap, as `size` bytes of the file `file`, which the
        /// receiver owns and closes. Map it privately and read-only.
        keymap: struct { format: KeymapFormat, file: posix.fd_t, size: u32 },
        /// The keys go to `surface` from now on. It is null when the
        /// surface was destroyed while the event was on its way.
        enter: struct { surface: ?*Surface },
        leave,
        /// `key` is a Linux input event code, such as `KEY_A`.
        key: struct { key: u32, pressed: bool },
        /// The modifiers and the layout group in effect, as xkbcommon's
        /// `xkb_state_update_mask` takes them.
        modifiers: struct { depressed: u32, latched: u32, locked: u32, group: u32 },
        /// How a held key repeats: `rate` times a second, after `delay`
        /// milliseconds. A rate of zero turns repeating off. A compositor
        /// older than version 4 never says.
        repeat_info: struct { rate: i32, delay: i32 },
    };

    pub const KeymapFormat = enum(u32) {
        no_keymap = 0,
        /// The text that libxkbcommon compiles, ending in a zero byte.
        xkb_v1 = 1,
        _,
    };

    pub fn setListener(
        keyboard: *Keyboard,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn keymap(data: ?*anyopaque, _: ?*Raw, format: u32, file: i32, size: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .keymap = .{
                    .format = @fromBackingInt(format),
                    .file = file,
                    .size = size,
                } });
            }
            fn enter(data: ?*anyopaque, _: ?*Raw, _: u32, surface: ?*Surface.Raw, _: [*c]c.struct_wl_array) callconv(.c) void {
                handler(contextOf(Context, data), .{ .enter = .{ .surface = @ptrCast(surface) } });
            }
            fn leave(data: ?*anyopaque, _: ?*Raw, _: u32, _: ?*Surface.Raw) callconv(.c) void {
                handler(contextOf(Context, data), .leave);
            }
            fn key(data: ?*anyopaque, _: ?*Raw, _: u32, _: u32, code: u32, state: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .key = .{
                    .key = code,
                    .pressed = state == c.WL_KEYBOARD_KEY_STATE_PRESSED,
                } });
            }
            fn modifiers(data: ?*anyopaque, _: ?*Raw, _: u32, depressed: u32, latched: u32, locked: u32, group: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .modifiers = .{
                    .depressed = depressed,
                    .latched = latched,
                    .locked = locked,
                    .group = group,
                } });
            }
            fn repeatInfo(data: ?*anyopaque, _: ?*Raw, rate: i32, delay: i32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .repeat_info = .{ .rate = rate, .delay = delay } });
            }
            const listener: c.struct_wl_keyboard_listener = .{
                .keymap = keymap,
                .enter = enter,
                .leave = leave,
                .key = key,
                .modifiers = modifiers,
                .repeat_info = repeatInfo,
            };
        };
        assertAdded(c.wl_keyboard_add_listener(raw(keyboard), &thunks.listener, context));
    }

    pub fn destroy(keyboard: *Keyboard) void {
        if (c.wl_keyboard_get_version(raw(keyboard)) >= c.WL_KEYBOARD_RELEASE_SINCE_VERSION) {
            c.wl_keyboard_release(raw(keyboard));
        } else {
            c.wl_keyboard_destroy(raw(keyboard));
        }
    }
};
