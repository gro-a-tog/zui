//! A bare Wayland window for the renderer's swapchain proof: one toplevel
//! with a title, and no input, decoration or scale. Lane `platform` builds
//! the real window, and this one exists only so the renderer has a surface
//! to present to before that lands.
//!
//! libwayland calls back with an untyped pointer to this struct, so a window
//! lives on the heap and never moves, as a `std.Build.Step` does with its
//! `create`.

const Window = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("wayland_c");
const zui = @import("zui");

display: *c.struct_wl_display,
compositor: ?*c.struct_wl_compositor = null,
wm_base: ?*c.struct_xdg_wm_base = null,
surface: ?*c.struct_wl_surface = null,
xdg_surface: ?*c.struct_xdg_surface = null,
toplevel: ?*c.struct_xdg_toplevel = null,
/// The size the compositor last asked for, in pixels.
size: [2]u32,
/// The size of a configure that the compositor has not finished sending.
pending_size: [2]u32 = .{ 0, 0 },
is_configured: bool = false,
/// The compositor asked the window to close.
is_closed: bool = false,

pub const Error = error{
    /// No compositor answers at `WAYLAND_DISPLAY`.
    NoDisplay,
    /// The compositor lacks `wl_compositor` or `xdg_wm_base`.
    MissingGlobal,
    ConnectionLost,
};

/// Connects to the compositor that the environment names, opens a toplevel,
/// and waits for its first configure. `default_size` is the size to use when
/// the compositor leaves the choice to the window.
pub fn create(gpa: Allocator, title: [*:0]const u8, default_size: [2]u32) (Allocator.Error || Error)!*Window {
    const display = c.wl_display_connect(null) orelse return error.NoDisplay;
    errdefer c.wl_display_disconnect(display);
    const window = try gpa.create(Window);
    errdefer gpa.destroy(window);
    window.* = .{ .display = display, .size = default_size };

    const registry = c.wl_display_get_registry(display);
    defer c.wl_registry_destroy(registry);
    _ = c.wl_registry_add_listener(registry, &registry_listener, window);
    try window.pump();
    const compositor = window.compositor orelse return error.MissingGlobal;
    const wm_base = window.wm_base orelse return error.MissingGlobal;
    _ = c.xdg_wm_base_add_listener(wm_base, &wm_base_listener, window);

    window.surface = c.wl_compositor_create_surface(compositor);
    window.xdg_surface = c.xdg_wm_base_get_xdg_surface(wm_base, window.surface);
    _ = c.xdg_surface_add_listener(window.xdg_surface, &xdg_surface_listener, window);
    window.toplevel = c.xdg_surface_get_toplevel(window.xdg_surface);
    _ = c.xdg_toplevel_add_listener(window.toplevel, &toplevel_listener, window);
    c.xdg_toplevel_set_title(window.toplevel, title);
    // A commit with no buffer asks for the first configure.
    c.wl_surface_commit(window.surface);
    while (!window.is_configured) try window.wait();
    return window;
}

pub fn destroy(window: *Window, gpa: Allocator) void {
    if (window.toplevel) |toplevel| c.xdg_toplevel_destroy(toplevel);
    if (window.xdg_surface) |xdg_surface| c.xdg_surface_destroy(xdg_surface);
    if (window.surface) |surface| c.wl_surface_destroy(surface);
    if (window.wm_base) |wm_base| c.xdg_wm_base_destroy(wm_base);
    if (window.compositor) |compositor| c.wl_compositor_destroy(compositor);
    c.wl_display_disconnect(window.display);
    gpa.destroy(window);
}

/// What a renderer makes its own surface from.
pub fn rendererSurface(window: *Window) zui.backend.Surface {
    return .{ .wayland = .{
        .display = @ptrCast(window.display),
        .surface = @ptrCast(window.surface.?),
    } };
}

/// Handles everything the compositor has sent, after waiting for it to
/// answer what the window sent.
pub fn pump(window: *Window) Error!void {
    if (c.wl_display_roundtrip(window.display) < 0) return error.ConnectionLost;
}

/// Blocks until the compositor sends something, and handles it.
pub fn wait(window: *Window) Error!void {
    if (c.wl_display_dispatch(window.display) < 0) return error.ConnectionLost;
}

fn fromData(data: ?*anyopaque) *Window {
    return @ptrCast(@alignCast(data.?));
}

const registry_listener: c.struct_wl_registry_listener = .{ .global = &onGlobal, .global_remove = &onGlobalRemove };
const wm_base_listener: c.struct_xdg_wm_base_listener = .{ .ping = &onPing };
const xdg_surface_listener: c.struct_xdg_surface_listener = .{ .configure = &onSurfaceConfigure };
const toplevel_listener: c.struct_xdg_toplevel_listener = .{ .configure = &onToplevelConfigure, .close = &onClose };

fn onGlobal(data: ?*anyopaque, registry: ?*c.struct_wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const window = fromData(data);
    const offered = std.mem.span(interface);
    if (std.mem.eql(u8, offered, std.mem.span(c.wl_compositor_interface.name))) {
        window.compositor = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_compositor_interface, @min(version, 4)));
    } else if (std.mem.eql(u8, offered, std.mem.span(c.xdg_wm_base_interface.name))) {
        // Version 2 has every request and event this window uses, and it
        // is all that some compositors offer.
        window.wm_base = @ptrCast(c.wl_registry_bind(registry, name, &c.xdg_wm_base_interface, @min(version, 2)));
    }
}

fn onGlobalRemove(data: ?*anyopaque, registry: ?*c.struct_wl_registry, name: u32) callconv(.c) void {
    _ = data;
    _ = registry;
    _ = name;
}

fn onPing(data: ?*anyopaque, wm_base: ?*c.struct_xdg_wm_base, serial: u32) callconv(.c) void {
    _ = data;
    c.xdg_wm_base_pong(wm_base, serial);
}

fn onToplevelConfigure(data: ?*anyopaque, toplevel: ?*c.struct_xdg_toplevel, width: i32, height: i32, states: [*c]c.struct_wl_array) callconv(.c) void {
    _ = toplevel;
    _ = states;
    // Zero leaves the choice to the window.
    fromData(data).pending_size = .{ @intCast(@max(width, 0)), @intCast(@max(height, 0)) };
}

fn onSurfaceConfigure(data: ?*anyopaque, xdg_surface: ?*c.struct_xdg_surface, serial: u32) callconv(.c) void {
    const window = fromData(data);
    c.xdg_surface_ack_configure(xdg_surface, serial);
    if (window.pending_size[0] != 0 and window.pending_size[1] != 0) window.size = window.pending_size;
    window.is_configured = true;
}

fn onClose(data: ?*anyopaque, toplevel: ?*c.struct_xdg_toplevel) callconv(.c) void {
    _ = toplevel;
    fromData(data).is_closed = true;
}
