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
//! GNOME's portal also says the keys of its own settings, and of the
//! namespace `org.gnome.desktop.interface` one is read:
//!
//! - `text-scaling-factor` (`d`): how many times its size text is drawn,
//!   from 0.5 to 3 in GNOME's schema. A value out of that range is held to
//!   it, and one that is no number means no scale.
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
/// GNOME's namespace that holds the text scale.
pub const interface_namespace = "org.gnome.desktop.interface";

/// The rule that routes `SettingChanged` of the appearance namespace to a
/// connection, in the form of the D-Bus Specification's "Match Rules".
pub const changed_rule = "type='signal',interface='" ++ interface ++ "',member='SettingChanged',arg0='" ++ namespace ++ "'";
/// The rule that routes `SettingChanged` of GNOME's interface namespace.
pub const interface_changed_rule = "type='signal',interface='" ++ interface ++ "',member='SettingChanged',arg0='" ++ interface_namespace ++ "'";

/// The namespaces whose keys a window reads, which `ReadAll` asks for.
pub const namespaces: []const []const u8 = &.{ namespace, interface_namespace };

/// Reads the reply of `ReadAll`, `a{sa{sv}}`, into `preferences`. A key it
/// does not know, and a value of another type than its key's, it skips.
pub fn readAll(body: *Decoder, preferences: *Preferences) Decoder.Error!void {
    const all = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(all)) {
        try body.beginStruct();
        const name = try body.readString();
        if (!isRead(name)) {
            try body.skip("a{sv}");
            continue;
        }
        const keys = try body.beginArray(.dict_entry_begin);
        while (body.hasNext(keys)) {
            try body.beginStruct();
            const key = try body.readString();
            _ = try readValue(body, name, key, preferences);
        }
        try body.endArray(keys);
    }
    try body.endArray(all);
}

/// Reads the body of `SettingChanged`, `ssv`, into `preferences`, and
/// returns whether it named a key that a window reads.
pub fn readChanged(body: *Decoder, preferences: *Preferences) Decoder.Error!bool {
    const name = try body.readString();
    const key = try body.readString();
    if (!isRead(name)) return false;
    return readValue(body, name, key, preferences);
}

fn isRead(name: []const u8) bool {
    return std.mem.eql(u8, name, namespace) or std.mem.eql(u8, name, interface_namespace);
}

/// Reads one variant, the value of `key` in the namespace `name`, and
/// returns whether a window reads that key.
fn readValue(body: *Decoder, name: []const u8, key: []const u8, preferences: *Preferences) Decoder.Error!bool {
    if (std.mem.eql(u8, name, interface_namespace)) return readInterfaceValue(body, key, preferences);
    try readAppearanceValue(body, key, preferences);
    return true;
}

/// Reads the value of `key` in GNOME's interface namespace, of which only
/// the text scale is read.
fn readInterfaceValue(body: *Decoder, key: []const u8, preferences: *Preferences) Decoder.Error!bool {
    const contents = try body.readVariant();
    if (!std.mem.eql(u8, key, "text-scaling-factor") or !std.mem.eql(u8, contents, "d")) {
        try body.skip(contents);
        return false;
    }
    preferences.text_scale = textScale(try body.readDouble());
    return true;
}

/// The text scale of a `text-scaling-factor`, held to GNOME's range, or 1
/// for a value that is no number.
fn textScale(factor: f64) f32 {
    if (std.math.isNan(factor)) return 1;
    return @floatCast(std.math.clamp(factor, 0.5, 3));
}

/// Reads one variant, the value of `key` in the appearance namespace.
fn readAppearanceValue(body: *Decoder, key: []const u8, preferences: *Preferences) Decoder.Error!void {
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

/// Writes `{ key: <d value> }` as one entry of an `a{sv}`.
fn writeDouble(encoder: *Encoder, key: []const u8, value: f64) !void {
    try encoder.beginStruct();
    try encoder.writeString(key);
    try encoder.beginVariant("d");
    try encoder.writeDouble(value);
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
    const all = try encoder.beginArray(.dict_entry_begin);
    // A namespace no window reads, which is skipped whole.
    try encoder.beginStruct();
    try encoder.writeString("org.gnome.desktop.wm.preferences");
    const other = try encoder.beginArray(.dict_entry_begin);
    try writeUint(&encoder, "color-scheme", 2);
    encoder.endArray(other);
    // GNOME's interface namespace, whose text scale alone is read.
    try encoder.beginStruct();
    try encoder.writeString(interface_namespace);
    const interface_keys = try encoder.beginArray(.dict_entry_begin);
    try writeUint(&encoder, "color-scheme", 2);
    try writeDouble(&encoder, "text-scaling-factor", 1.25);
    encoder.endArray(interface_keys);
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
    encoder.endArray(all);
    try encoder.writeByte(42);

    var preferences: Preferences = .{};
    var body: Decoder = .init(encoder.bytes.items, .little);
    try readAll(&body, &preferences);
    try testing.expectEqual(42, try body.readByte());
    try testing.expectEqual(Preferences{ .color_scheme = .dark, .contrast = .more, .is_motion_reduced = true, .accent_color = .rgb(0x3584e4), .text_scale = 1.25 }, preferences);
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

    // A change of a key no window reads changes nothing, in another
    // namespace or in GNOME's interface namespace.
    for ([_][]const u8{ "org.gnome.desktop.wm.preferences", interface_namespace }) |name| {
        var encoder: Encoder = .init(testing.allocator);
        defer encoder.deinit();
        try encoder.writeString(name);
        try encoder.writeString("color-scheme");
        try encoder.beginVariant("u");
        try encoder.writeInt(u32, 1);
        var body: Decoder = .init(encoder.bytes.items, .little);
        try testing.expect(!try readChanged(&body, &preferences));
        try testing.expectEqual(Preferences{}, preferences);
    }
}

test "a change of the text scale sets it, held to GNOME's range" {
    var preferences: Preferences = .{};
    for ([_]struct { f64, f32 }{ .{ 1.5, 1.5 }, .{ 9, 3 }, .{ 0.1, 0.5 }, .{ std.math.nan(f64), 1 } }) |change| {
        var encoder: Encoder = .init(testing.allocator);
        defer encoder.deinit();
        try encoder.writeString(interface_namespace);
        try encoder.writeString("text-scaling-factor");
        try encoder.beginVariant("d");
        try encoder.writeDouble(change[0]);
        var body: Decoder = .init(encoder.bytes.items, .little);
        try testing.expect(try readChanged(&body, &preferences));
        try testing.expectEqual(change[1], preferences.text_scale);
    }
}

test "an accent color out of range is no accent color" {
    try testing.expectEqual(null, accentColor(.{ -1, -1, -1 }));
    try testing.expectEqual(null, accentColor(.{ 0.5, 1.5, 0 }));
    try testing.expectEqual(null, accentColor(.{ std.math.nan(f64), 0, 0 }));
    try testing.expectEqual(zui.geometry.Color.rgb(0xff0080), accentColor(.{ 1, 0, 0.5 }).?);
}
