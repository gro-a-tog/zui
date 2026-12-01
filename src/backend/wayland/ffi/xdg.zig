//! The xdg-shell protocol, which makes a surface a window, and the
//! xdg-decoration protocol, which asks the compositor to draw the window's
//! frame. Typed wrappers in the manner of `wl.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const c = @import("wayland_c");

const object = @import("object.zig");
const assertAdded = object.assertAdded;
const contextOf = object.contextOf;
const raw = object.raw;
const wrap = object.wrap;
const wl = @import("wl.zig");

/// Makes windows.
pub const WmBase = opaque {
    pub const Raw: type = c.struct_xdg_wm_base;
    pub const name = "xdg_wm_base";
    pub const interface = &c.xdg_wm_base_interface;
    pub const version = 6;

    pub const Event = union(enum) {
        /// The compositor asks whether the client still answers. Reply
        /// with `pong` and the same number.
        ping: u32,
    };

    pub fn setListener(
        wm_base: *WmBase,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn ping(data: ?*anyopaque, _: ?*Raw, serial: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .ping = serial });
            }
            const listener: c.struct_xdg_wm_base_listener = .{ .ping = ping };
        };
        assertAdded(c.xdg_wm_base_add_listener(raw(wm_base), &thunks.listener, context));
    }

    pub fn pong(wm_base: *WmBase, serial: u32) void {
        c.xdg_wm_base_pong(raw(wm_base), serial);
    }

    pub fn getXdgSurface(wm_base: *WmBase, surface: *wl.Surface) Allocator.Error!*Surface {
        return wrap(Surface, c.xdg_wm_base_get_xdg_surface(raw(wm_base), raw(surface)));
    }

    pub fn destroy(wm_base: *WmBase) void {
        c.xdg_wm_base_destroy(raw(wm_base));
    }
};

/// A surface in its part as a window.
pub const Surface = opaque {
    pub const Raw: type = c.struct_xdg_surface;

    pub const Event = union(enum) {
        /// Ends a group of events that describe the window's new state.
        /// Reply with `ackConfigure` and the same number.
        configure: u32,
    };

    pub fn setListener(
        surface: *Surface,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn configure(data: ?*anyopaque, _: ?*Raw, serial: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .configure = serial });
            }
            const listener: c.struct_xdg_surface_listener = .{ .configure = configure };
        };
        assertAdded(c.xdg_surface_add_listener(raw(surface), &thunks.listener, context));
    }

    pub fn getToplevel(surface: *Surface) Allocator.Error!*Toplevel {
        return wrap(Toplevel, c.xdg_surface_get_toplevel(raw(surface)));
    }

    pub fn ackConfigure(surface: *Surface, serial: u32) void {
        c.xdg_surface_ack_configure(raw(surface), serial);
    }

    pub fn destroy(surface: *Surface) void {
        c.xdg_surface_destroy(raw(surface));
    }
};

/// A window of the ordinary kind, with a title and a place among the
/// other windows.
pub const Toplevel = opaque {
    pub const Raw: type = c.struct_xdg_toplevel;

    pub const Event = union(enum) {
        /// The size the compositor wants the window to have, in logical
        /// pixels. A zero leaves that dimension to the client.
        configure: struct { width: i32, height: i32 },
        /// The user asked to close the window.
        close,
    };

    pub fn setListener(
        toplevel: *Toplevel,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn configure(data: ?*anyopaque, _: ?*Raw, width: i32, height: i32, _: [*c]c.struct_wl_array) callconv(.c) void {
                handler(contextOf(Context, data), .{ .configure = .{ .width = width, .height = height } });
            }
            fn close(data: ?*anyopaque, _: ?*Raw) callconv(.c) void {
                handler(contextOf(Context, data), .close);
            }
            fn configureBounds(_: ?*anyopaque, _: ?*Raw, _: i32, _: i32) callconv(.c) void {}
            fn wmCapabilities(_: ?*anyopaque, _: ?*Raw, _: [*c]c.struct_wl_array) callconv(.c) void {}
            const listener: c.struct_xdg_toplevel_listener = .{
                .configure = configure,
                .close = close,
                .configure_bounds = configureBounds,
                .wm_capabilities = wmCapabilities,
            };
        };
        assertAdded(c.xdg_toplevel_add_listener(raw(toplevel), &thunks.listener, context));
    }

    pub fn setTitle(toplevel: *Toplevel, title: [*:0]const u8) void {
        c.xdg_toplevel_set_title(raw(toplevel), title);
    }

    /// Names the application, so that the compositor can group its windows
    /// and find its desktop entry.
    pub fn setAppId(toplevel: *Toplevel, app_id: [*:0]const u8) void {
        c.xdg_toplevel_set_app_id(raw(toplevel), app_id);
    }

    pub fn destroy(toplevel: *Toplevel) void {
        c.xdg_toplevel_destroy(raw(toplevel));
    }
};

/// Lets a client and the compositor agree on who draws a window's frame.
pub const DecorationManager = opaque {
    pub const Raw: type = c.struct_zxdg_decoration_manager_v1;
    pub const name = "zxdg_decoration_manager_v1";
    pub const interface = &c.zxdg_decoration_manager_v1_interface;
    pub const version = 1;

    pub fn getToplevelDecoration(manager: *DecorationManager, toplevel: *Toplevel) Allocator.Error!*ToplevelDecoration {
        return wrap(ToplevelDecoration, c.zxdg_decoration_manager_v1_get_toplevel_decoration(raw(manager), raw(toplevel)));
    }

    pub fn destroy(manager: *DecorationManager) void {
        c.zxdg_decoration_manager_v1_destroy(raw(manager));
    }
};

/// Who draws one window's frame.
pub const ToplevelDecoration = opaque {
    pub const Raw: type = c.struct_zxdg_toplevel_decoration_v1;

    pub const Mode = enum(u32) {
        client_side = 1,
        server_side = 2,
    };

    /// Asks for `mode`. The compositor may still choose the other.
    pub fn setMode(decoration: *ToplevelDecoration, mode: Mode) void {
        c.zxdg_toplevel_decoration_v1_set_mode(raw(decoration), @backingInt(mode));
    }

    pub fn destroy(decoration: *ToplevelDecoration) void {
        c.zxdg_toplevel_decoration_v1_destroy(raw(decoration));
    }
};

test {
    std.testing.refAllDecls(@This());
}
