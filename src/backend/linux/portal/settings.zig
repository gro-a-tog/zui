//! What `org.freedesktop.portal.Settings` says of the namespace
//! `org.freedesktop.appearance`, read into the preferences a window's
//! environment holds. The portal's documentation, version 2 of the
//! interface, gives the keys:
//!
//! - `color-scheme` (`u`): 0 for no preference, 1 for dark, 2 for light,
//!   and any other value as no preference. CSS has no "no preference" for
//!   a color scheme, so it reads as light, as gpui reads it.
//! - `accent-color` (`(ddd)`): red, green and blue in sRGB from 0 to 1. A
//!   value out of that range means no accent color.
//! - `contrast` (`u`): 0 for no preference, 1 for higher contrast, and any
//!   other value as no preference.
//! - `reduced-motion` (`u`): 0 for no preference, 1 for less motion, which
//!   newer portals give and older ones leave out.
//!
//! `ReadAll` answers with every key of the namespaces it was asked for,
//! and `SettingChanged` names one key and its new value. Each reader takes
//! a decoder at the values and moves past them, as `readStatus` of the
//! screen reader's context reads `org.a11y.Status` from a dict of variants.

const std = @import("std");

const dbus = @import("dbus");
const Decoder = dbus.Decoder;
const zui = @import("zui");
const Preferences = zui.css.query.Preferences;

pub const interface = "org.freedesktop.portal.Settings";
pub const namespace = "org.freedesktop.appearance";

/// The rule that routes `SettingChanged` of the appearance namespace to a
/// connection, in the form of the D-Bus Specification's "Match Rules".
pub const changed_rule = "type='signal',interface='" ++ interface ++ "',member='SettingChanged',arg0='" ++ namespace ++ "'";

/// Reads the reply of `ReadAll`, `a{sa{sv}}`, into `preferences`. A key it
/// does not know, and a value of another type than its key's, it skips.
pub fn readAll(body: *Decoder, preferences: *Preferences) Decoder.Error!void {
    const namespaces = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(namespaces)) {
        try body.beginStruct();
        const name = try body.readString();
        if (!std.mem.eql(u8, name, namespace)) {
            try body.skip("a{sv}");
            continue;
        }
        const keys = try body.beginArray(.dict_entry_begin);
        while (body.hasNext(keys)) {
            try body.beginStruct();
            const key = try body.readString();
            try readValue(body, key, preferences);
        }
        try body.endArray(keys);
    }
    try body.endArray(namespaces);
}

/// Reads the body of `SettingChanged`, `ssv`, into `preferences`, and
/// returns whether it named a key of the appearance namespace.
pub fn readChanged(body: *Decoder, preferences: *Preferences) Decoder.Error!bool {
    const name = try body.readString();
    const key = try body.readString();
    if (!std.mem.eql(u8, name, namespace)) return false;
    try readValue(body, key, preferences);
    return true;
}

/// Reads one variant, the value of `key`.
fn readValue(body: *Decoder, key: []const u8, preferences: *Preferences) Decoder.Error!void {
    const contents = try body.readVariant();
    const Key = enum { @"color-scheme", @"accent-color", contrast, @"reduced-motion" };
    const known = std.meta.stringToEnum(Key, key) orelse return body.skip(contents);
    const wanted = switch (known) {
        .@"accent-color" => "(ddd)",
        .@"color-scheme", .contrast, .@"reduced-motion" => "u",
    };
    if (!std.mem.eql(u8, contents, wanted)) return body.skip(contents);
    switch (known) {
        .@"color-scheme" => preferences.color_scheme = if (try body.readInt(u32) == 1) .dark else .light,
        .contrast => preferences.contrast = if (try body.readInt(u32) == 1) .more else .no_preference,
        .@"reduced-motion" => preferences.is_motion_reduced = try body.readInt(u32) == 1,
        .@"accent-color" => {
            try body.beginStruct();
            var channels: [3]f64 = undefined;
            for (&channels) |*channel| channel.* = try body.readDouble();
            preferences.accent_color = accentColor(channels);
        },
    }
}

/// The color of red, green and blue from 0 to 1, or null when one is out
/// of that range, which the portal says means no accent color.
fn accentColor(channels: [3]f64) ?zui.geometry.Color {
    var bytes: [3]u8 = undefined;
    for (&bytes, channels) |*byte, channel| {
        if (!(channel >= 0 and channel <= 1)) return null;
        byte.* = @round(channel * 255);
    }
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = 255 };
}

const testing = std.testing;
const Encoder = dbus.Encoder;

/// Writes `{ key: <u value> }` as one entry of an `a{sv}`.
fn writeUint(encoder: *Encoder, key: []const u8, value: u32) !void {
    try encoder.beginStruct();
    try encoder.writeString(key);
    try encoder.beginVariant("u");
    try encoder.writeInt(u32, value);
}

fn writeAccent(encoder: *Encoder, channels: [3]f64) !void {
    try encoder.beginStruct();
    try encoder.writeString("accent-color");
    try encoder.beginVariant("(ddd)");
    try encoder.beginStruct();
    for (channels) |channel| try encoder.writeDouble(channel);
}

test "ReadAll's appearance namespace sets every preference it names, and skips what it does not know" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    const namespaces = try encoder.beginArray(.dict_entry_begin);
    // Another namespace first, which is skipped whole.
    try encoder.beginStruct();
    try encoder.writeString("org.gnome.desktop.interface");
    const other = try encoder.beginArray(.dict_entry_begin);
    try writeUint(&encoder, "color-scheme", 1);
    encoder.endArray(other);
    try encoder.beginStruct();
    try encoder.writeString(namespace);
    const keys = try encoder.beginArray(.dict_entry_begin);
    try writeUint(&encoder, "color-scheme", 1);
    try writeAccent(&encoder, .{ 0.2078, 0.5176, 0.8941 });
    try writeUint(&encoder, "contrast", 1);
    try writeUint(&encoder, "reduced-motion", 1);
    // A key of no known name, and a known key whose value has another
    // type.
    try encoder.beginStruct();
    try encoder.writeString("corner-radius");
    try encoder.beginVariant("d");
    try encoder.writeDouble(8);
    try encoder.beginStruct();
    try encoder.writeString("contrast");
    try encoder.beginVariant("s");
    try encoder.writeString("high");
    encoder.endArray(keys);
    encoder.endArray(namespaces);
    try encoder.writeByte(42);

    var preferences: Preferences = .{};
    var body: Decoder = .init(encoder.bytes.items, .little);
    try readAll(&body, &preferences);
    try testing.expectEqual(42, try body.readByte());
    try testing.expectEqual(Preferences{ .color_scheme = .dark, .contrast = .more, .is_motion_reduced = true, .accent_color = .rgb(0x3584e4) }, preferences);
}

test "SettingChanged sets the key it names, and a value no key has means no preference" {
    var preferences: Preferences = .{ .color_scheme = .dark, .contrast = .more };
    for ([_]struct { []const u8, u32 }{ .{ "color-scheme", 2 }, .{ "contrast", 7 } }) |change| {
        var encoder: Encoder = .init(testing.allocator);
        defer encoder.deinit();
        try encoder.writeString(namespace);
        try encoder.writeString(change[0]);
        try encoder.beginVariant("u");
        try encoder.writeInt(u32, change[1]);
        var body: Decoder = .init(encoder.bytes.items, .little);
        try testing.expect(try readChanged(&body, &preferences));
    }
    try testing.expectEqual(Preferences{}, preferences);

    // A change of another namespace changes nothing.
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try encoder.writeString("org.gnome.desktop.interface");
    try encoder.writeString("color-scheme");
    try encoder.beginVariant("u");
    try encoder.writeInt(u32, 1);
    var body: Decoder = .init(encoder.bytes.items, .little);
    try testing.expect(!try readChanged(&body, &preferences));
    try testing.expectEqual(Preferences{}, preferences);
}

test "an accent color out of range is no accent color" {
    try testing.expectEqual(null, accentColor(.{ -1, -1, -1 }));
    try testing.expectEqual(null, accentColor(.{ 0.5, 1.5, 0 }));
    try testing.expectEqual(null, accentColor(.{ std.math.nan(f64), 0, 0 }));
    try testing.expectEqual(zui.geometry.Color.rgb(0xff0080), accentColor(.{ 1, 0, 0.5 }).?);
}
