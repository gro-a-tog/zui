//! The casts between libwayland's objects and the typed wrappers of this
//! directory. A wrapper is an opaque type with a `Raw` declaration that
//! names the libwayland type behind it.

const std = @import("std");

/// The libwayland object behind a wrapper.
pub fn raw(wrapper: anytype) *@typeInfo(@TypeOf(wrapper)).pointer.child.Raw {
    return @ptrCast(wrapper);
}

/// Views a libwayland object as its wrapper `T`. libwayland returns null
/// from a constructor when it has no memory.
pub fn wrap(comptime T: type, object: ?*T.Raw) std.mem.Allocator.Error!*T {
    return @ptrCast(object orelse return error.OutOfMemory);
}

/// The context a listener was set with, from the pointer libwayland hands
/// back to each of the listener's functions.
pub fn contextOf(comptime Context: type, data: ?*anyopaque) *Context {
    return @ptrCast(@alignCast(data.?));
}

/// Checks the result of adding a listener. libwayland refuses one only when
/// the object already has a listener, which is a mistake in the caller.
pub fn assertAdded(rc: c_int) void {
    std.debug.assert(rc == 0);
}

/// A `wl_fixed_t`, which counts 256ths, as a float.
pub fn fixedToFloat(fixed: i32) f32 {
    return @as(f32, @floatFromInt(fixed)) / 256;
}

test fixedToFloat {
    try std.testing.expectEqual(1.5, fixedToFloat(384));
    try std.testing.expectEqual(-0.25, fixedToFloat(-64));
}
