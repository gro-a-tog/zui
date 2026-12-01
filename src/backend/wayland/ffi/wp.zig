//! The fractional-scale and viewporter protocols, which together let a
//! window draw at a scale that is not a whole number. Typed wrappers in the
//! manner of `wl.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const c = @import("wayland_c");

const object = @import("object.zig");
const assertAdded = object.assertAdded;
const contextOf = object.contextOf;
const raw = object.raw;
const wrap = object.wrap;
const wl = @import("wl.zig");

/// Tells a surface the scale to draw at.
pub const FractionalScaleManager = opaque {
    pub const Raw: type = c.struct_wp_fractional_scale_manager_v1;
    pub const name = "wp_fractional_scale_manager_v1";
    pub const interface = &c.wp_fractional_scale_manager_v1_interface;
    pub const version = 1;

    pub fn getFractionalScale(manager: *FractionalScaleManager, surface: *wl.Surface) Allocator.Error!*FractionalScale {
        return wrap(FractionalScale, c.wp_fractional_scale_manager_v1_get_fractional_scale(raw(manager), raw(surface)));
    }

    pub fn destroy(manager: *FractionalScaleManager) void {
        c.wp_fractional_scale_manager_v1_destroy(raw(manager));
    }
};

/// The scale of one surface.
pub const FractionalScale = opaque {
    pub const Raw: type = c.struct_wp_fractional_scale_v1;

    pub const Event = union(enum) {
        /// The scale to draw at, in 120ths: 180 is one and a half.
        preferred_scale: u32,
    };

    pub fn setListener(
        fractional_scale: *FractionalScale,
        comptime Context: type,
        comptime handler: fn (context: *Context, event: Event) void,
        context: *Context,
    ) void {
        const thunks = struct {
            fn preferredScale(data: ?*anyopaque, _: ?*Raw, scale: u32) callconv(.c) void {
                handler(contextOf(Context, data), .{ .preferred_scale = scale });
            }
            const listener: c.struct_wp_fractional_scale_v1_listener = .{ .preferred_scale = preferredScale };
        };
        assertAdded(c.wp_fractional_scale_v1_add_listener(raw(fractional_scale), &thunks.listener, context));
    }

    pub fn destroy(fractional_scale: *FractionalScale) void {
        c.wp_fractional_scale_v1_destroy(raw(fractional_scale));
    }
};

/// Lets a surface show a buffer at a size other than the buffer's own.
pub const Viewporter = opaque {
    pub const Raw: type = c.struct_wp_viewporter;
    pub const name = "wp_viewporter";
    pub const interface = &c.wp_viewporter_interface;
    pub const version = 1;

    pub fn getViewport(viewporter: *Viewporter, surface: *wl.Surface) Allocator.Error!*Viewport {
        return wrap(Viewport, c.wp_viewporter_get_viewport(raw(viewporter), raw(surface)));
    }

    pub fn destroy(viewporter: *Viewporter) void {
        c.wp_viewporter_destroy(raw(viewporter));
    }
};

/// The size one surface shows its buffers at.
pub const Viewport = opaque {
    pub const Raw: type = c.struct_wp_viewport;

    /// Makes the surface `width` by `height` logical pixels, whatever the
    /// size of its buffer. It takes effect on the surface's next commit.
    pub fn setDestination(viewport: *Viewport, width: i32, height: i32) void {
        c.wp_viewport_set_destination(raw(viewport), width, height);
    }

    pub fn destroy(viewport: *Viewport) void {
        c.wp_viewport_destroy(raw(viewport));
    }
};

test {
    std.testing.refAllDecls(@This());
}
