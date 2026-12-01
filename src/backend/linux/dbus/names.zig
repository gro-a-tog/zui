//! The rules for the names a message carries. The D-Bus Specification 0.43,
//! "Valid Object Paths" under "Type System", and "Valid Names" under
//! "Message Protocol": interface names, bus names, member names and error
//! names.
//!
//! Each check takes a slice and answers, as `std.unicode.utf8ValidateSlice`
//! (std/unicode.zig) does.

const std = @import("std");

/// The longest bus name, interface name, member name or error name.
pub const max_len = 255;

/// Whether `text` is an object path: `/`, or elements of
/// `[A-Za-z0-9_]` after each of several slashes, none empty and no trailing
/// slash.
pub fn isObjectPath(text: []const u8) bool {
    if (text.len == 0 or text[0] != '/') return false;
    if (text.len == 1) return true;
    var element_len: usize = 0;
    for (text[1..]) |byte| {
        if (byte == '/') {
            if (element_len == 0) return false;
            element_len = 0;
        } else if (isElementByte(byte)) {
            element_len += 1;
        } else return false;
    }
    return element_len != 0;
}

/// Whether `text` is an interface name: two or more elements separated by
/// periods, each of `[A-Za-z0-9_]` and none starting with a digit.
pub fn isInterface(text: []const u8) bool {
    return isDotted(text, .{ .hyphen = false, .leading_digit = false });
}

/// Whether `text` is an error name, which follows the rules of an interface
/// name.
pub fn isError(text: []const u8) bool {
    return isInterface(text);
}

/// Whether `text` is a bus name: a unique name such as `:1.42`, or a
/// well-known name such as `org.a11y.Bus`.
pub fn isBus(text: []const u8) bool {
    if (text.len != 0 and text[0] == ':') {
        return isDotted(text[1..], .{ .hyphen = true, .leading_digit = true }) and text.len <= max_len;
    }
    return isDotted(text, .{ .hyphen = true, .leading_digit = false });
}

/// Whether `text` is a method or signal name: `[A-Za-z0-9_]`, not starting
/// with a digit, with no period.
pub fn isMember(text: []const u8) bool {
    if (text.len == 0 or text.len > max_len or std.ascii.isDigit(text[0])) return false;
    for (text) |byte| if (!isElementByte(byte)) return false;
    return true;
}

const Allowed = struct {
    hyphen: bool,
    leading_digit: bool,
};

fn isDotted(text: []const u8, allowed: Allowed) bool {
    if (text.len == 0 or text.len > max_len) return false;
    var elements: usize = 0;
    var it = std.mem.splitScalar(u8, text, '.');
    while (it.next()) |element| : (elements += 1) {
        if (element.len == 0) return false;
        if (!allowed.leading_digit and std.ascii.isDigit(element[0])) return false;
        for (element) |byte| {
            if (!isElementByte(byte) and !(allowed.hyphen and byte == '-')) return false;
        }
    }
    return elements >= 2;
}

fn isElementByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

const testing = std.testing;

test "object paths" {
    for ([_][]const u8{ "/", "/org/a11y/atspi/accessible/root", "/a/b_c/9" }) |path| try testing.expect(isObjectPath(path));
    for ([_][]const u8{ "", "org", "//", "/a//b", "/a/", "/a-b", "/a.b" }) |path| try testing.expect(!isObjectPath(path));
}

test "interface, error and member names" {
    try testing.expect(isInterface("org.a11y.atspi.Accessible"));
    try testing.expect(isInterface("org._7_zip.Plugin"));
    try testing.expect(!isInterface("org"));
    try testing.expect(!isInterface("org.7zip"));
    try testing.expect(!isInterface("org..a11y"));
    try testing.expect(!isInterface("org.a11y-bus"));
    try testing.expect(isError("org.freedesktop.DBus.Error.UnknownMethod"));
    try testing.expect(isMember("GetChildAtIndex"));
    try testing.expect(!isMember("Get.Child"));
    try testing.expect(!isMember("9Lives"));
    try testing.expect(!isMember(""));
}

test "bus names" {
    try testing.expect(isBus(":1.42"));
    try testing.expect(isBus("org.a11y.Bus"));
    try testing.expect(isBus("org.example.with-hyphen"));
    try testing.expect(!isBus("org"));
    try testing.expect(!isBus(".org.a11y"));
    try testing.expect(!isBus("org.7zip"));
    try testing.expect(!isBus(":1"));
}
