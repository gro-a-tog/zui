//! Input as the core sees it. A platform turns what the system reports into
//! an `Event` at its boundary, and nothing past it sees a keysym or a serial.

const std = @import("std");
const geometry = @import("geometry.zig");

/// A key, apart from the modifiers held with it.
///
/// A key that types a character is that character's Unicode code point, in
/// lower case where it has one: the A key is `'a'`. Every other key has a
/// name, numbered past the last code point.
pub const Key = enum(u32) {
    enter = 0x110000,
    escape,
    tab,
    backspace,
    delete,
    insert,
    left,
    right,
    up,
    down,
    home,
    end,
    page_up,
    page_down,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    _,

    pub const space: Key = .char(' ');

    /// The key that types `code_point`.
    pub fn char(code_point: u21) Key {
        return @fromBackingInt(code_point);
    }
};

/// The modifier keys held during an event.
pub const Mods = bitpack struct(u8) {
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    super: bool = false,
    _: u4 = 0,
};

/// A key together with the modifiers held with it.
pub const Keystroke = struct {
    key: Key,
    mods: Mods = .{},
};

/// A window of one platform, as the platform numbers it.
pub const WindowId = enum(u32) { _ };

pub const Event = union(enum) {
    /// The pointer moved to this position in the window.
    pointer_move: geometry.Point,
    pointer_button: struct { position: geometry.Point, button: Button, pressed: bool },
    /// The pointer left the window.
    pointer_leave,
    /// A wheel or a touchpad scrolled by `delta` logical pixels.
    scroll: struct { position: geometry.Point, delta: geometry.Point },
    key: struct { keystroke: Keystroke, pressed: bool, repeat: bool },
    /// Text that a key or an input method committed.
    text: Text,
    /// The window's size in logical pixels or its scale changed.
    resize: struct { size: geometry.Size, scale: f32 },
    /// The compositor is ready to take another frame.
    frame_ready,
    close_requested,

    pub const Button = enum { left, middle, right };

    /// Committed UTF-8, held by value so that an event owns no memory.
    pub const Text = struct {
        bytes: [32]u8,
        len: u8,

        pub fn init(utf8: []const u8) Text {
            var text: Text = .{ .bytes = undefined, .len = @intCast(utf8.len) };
            @memcpy(text.bytes[0..utf8.len], utf8);
            return text;
        }

        pub fn slice(text: *const Text) []const u8 {
            return text.bytes[0..text.len];
        }
    };
};

/// An event and the window it happened in.
pub const Envelope = struct {
    window: WindowId,
    event: Event,
};

test Key {
    try std.testing.expectEqual(Key.char('a'), Key.char(0x61));
    try std.testing.expectEqual(0x20, @backingInt(Key.space));
    try std.testing.expect(@backingInt(Key.enter) > 0x10ffff);
}

test "committed text round-trips through an event" {
    const event: Event = .{ .text = .init("né") };
    try std.testing.expectEqualStrings("né", event.text.slice());
}
