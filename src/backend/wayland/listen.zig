//! How the platform hears a Wayland object's events.
//!
//! zig-wayland hands a listener the object, the event and the listener's
//! data, in that order. The platform's handlers take the data first and no
//! object, so that they read as methods of what they change, and so that a
//! test can hand one an event without a live object to go with it.
//!
//! The parameters follow `std.mem.sort`: a context of any type, and a
//! function known at compile time whose first parameter has that type.

/// Sets `handler` as the listener of `object`, a pointer to one of
/// zig-wayland's objects. Each event of the object calls `handler` with
/// `context`, which is a pointer that outlives the object.
///
/// An object takes one listener in its life. A second call for the same
/// object fails an assertion in zig-wayland.
pub fn listen(
    object: anytype,
    context: anytype,
    comptime handler: fn (@TypeOf(context), EventOf(@TypeOf(object))) void,
) void {
    const Object = @typeInfo(@TypeOf(object)).pointer.child;
    const Context = @TypeOf(context);
    const adapter = struct {
        fn call(_: *Object, event: Object.Event, data: Context) void {
            handler(data, event);
        }
    };
    object.setListener(Context, adapter.call, context);
}

/// The events of the object that `Pointer` points to.
fn EventOf(comptime Pointer: type) type {
    return @typeInfo(Pointer).pointer.child.Event;
}
