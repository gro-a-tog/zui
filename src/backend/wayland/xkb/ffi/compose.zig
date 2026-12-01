//! Bindings to `xkbcommon/xkbcommon-compose.h`, the one header of
//! libxkbcommon that zig-xkbcommon leaves out. They take that library's
//! form, an opaque type whose methods are the C functions, so that they can
//! move into it as they are.

const xkb = @import("xkbcommon");

/// The sequences of a locale that compose into one character, such as a dead
/// acute followed by `e`.
pub const Table = opaque {
    pub const CompileFlags = enum(c_int) {
        no_flags = 0,
    };

    extern fn xkb_compose_table_new_from_locale(context: *xkb.Context, locale: [*:0]const u8, flags: CompileFlags) ?*Table;
    pub const newFromLocale = xkb_compose_table_new_from_locale;

    extern fn xkb_compose_table_unref(table: *Table) void;
    pub const unref = xkb_compose_table_unref;
};

/// How far the symbols fed so far have come along a compose sequence.
pub const State = opaque {
    pub const Flags = enum(c_int) {
        no_flags = 0,
    };

    pub const Status = enum(c_int) {
        /// No sequence is under way.
        nothing,
        /// The symbols so far begin a sequence.
        composing,
        /// The sequence is complete, and `getUtf8` gives its text.
        composed,
        /// The last symbol fits no sequence.
        cancelled,
    };

    pub const FeedResult = enum(c_int) {
        /// The symbol was a modifier's, which changes nothing.
        ignored,
        accepted,
    };

    extern fn xkb_compose_state_new(table: *Table, flags: Flags) ?*State;
    pub const new = xkb_compose_state_new;

    extern fn xkb_compose_state_unref(state: *State) void;
    pub const unref = xkb_compose_state_unref;

    extern fn xkb_compose_state_feed(state: *State, keysym: xkb.Keysym) FeedResult;
    pub const feed = xkb_compose_state_feed;

    extern fn xkb_compose_state_reset(state: *State) void;
    pub const reset = xkb_compose_state_reset;

    extern fn xkb_compose_state_get_status(state: *State) Status;
    pub const getStatus = xkb_compose_state_get_status;

    extern fn xkb_compose_state_get_utf8(state: *State, buffer: [*]u8, size: usize) c_int;
    /// Writes the text of a composed sequence, ended by a zero byte, and
    /// returns the length the whole text has, which may be more than the
    /// buffer holds.
    pub fn getUtf8(state: *State, buffer: []u8) usize {
        return @intCast(@max(0, xkb_compose_state_get_utf8(state, buffer.ptr, buffer.len)));
    }
};
