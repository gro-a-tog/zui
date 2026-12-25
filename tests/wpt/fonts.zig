//! The Japanese font of the suite. A test that marks Japanese text often has a
//! reference that sets the text letter by letter, which draws the same only in
//! a font that kerns no two of the letters, and the Japanese serif of a machine
//! may. The checkout holds M+ 1p, which does not, so the runner names it for a
//! Japanese text in `serif`, the initial font of CSS here, and every machine
//! draws such a text alike. Fontconfig opens no WOFF, so the runner unwraps
//! the file first.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The configuration of Fontconfig in the directory that `write` fills, which
/// adds the font and its rule to the machine's own configuration.
pub const config_name = "fonts.conf";

const config =
    \\<?xml version="1.0"?>
    \\<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    \\<fontconfig>
    \\  <include prefix="default">fonts.conf</include>
    \\  <dir prefix="relative">.</dir>
    \\  <match target="pattern">
    \\    <test name="lang" compare="contains"><string>ja</string></test>
    \\    <test name="family"><string>serif</string></test>
    \\    <edit name="family" mode="prepend" binding="strong"><string>M+ 1p</string></edit>
    \\  </match>
    \\</fontconfig>
    \\
;

/// Writes the font that `woff` wraps and the configuration that names it into
/// `dir`.
pub fn write(gpa: Allocator, io: Io, woff: []const u8, dir: Io.Dir) !void {
    const font = try unwrap(gpa, woff);
    defer gpa.free(font);
    try dir.writeFile(io, .{ .sub_path = "mplus-1p-regular.ttf", .data = font });
    try dir.writeFile(io, .{ .sub_path = config_name, .data = config });
}

/// The OpenType font inside a WOFF (WOFF 1.0 §4 and §5), which the caller
/// owns.
fn unwrap(gpa: Allocator, woff: []const u8) (error{MalformedWoff} || Allocator.Error)![]u8 {
    if (woff.len < header_len or !std.mem.startsWith(u8, woff, "wOFF")) return error.MalformedWoff;
    const count = std.mem.readInt(u16, woff[12..14], .big);
    if (count == 0 or woff.len < header_len + @as(usize, count) * entry_len) return error.MalformedWoff;
    var font: Io.Writer.Allocating = .init(gpa);
    defer font.deinit();
    writeFont(&font.writer, woff, count) catch |err| return switch (err) {
        error.WriteFailed => error.OutOfMemory,
        error.MalformedWoff => error.MalformedWoff,
    };
    return font.toOwnedSlice();
}

const header_len = 44;
const entry_len = 20;

fn writeFont(font: *Io.Writer, woff: []const u8, count: u16) (error{MalformedWoff} || Io.Writer.Error)!void {
    // The table directory of OpenType, whose search fields follow the count.
    const log2 = std.math.log2_int(u16, count);
    const range = @as(u16, 16) << log2;
    try font.writeAll(woff[4..8]);
    inline for (.{ count, range, log2, count * 16 - range }) |field| try font.writeInt(u16, field, .big);
    const entries = woff[header_len..][0 .. @as(usize, count) * entry_len];
    var offset: u32 = 12 + @as(u32, count) * 16;
    for (0..count) |i| {
        const entry: Entry = .at(entries, i);
        try font.writeAll(&entry.tag);
        inline for (.{ entry.checksum, offset, entry.len }) |field| try font.writeInt(u32, field, .big);
        offset = std.math.add(u32, offset, std.mem.alignForward(u32, entry.len, 4)) catch return error.MalformedWoff;
    }
    for (0..count) |i| {
        const entry: Entry = .at(entries, i);
        const end = std.math.add(u32, entry.offset, entry.wrapped_len) catch return error.MalformedWoff;
        if (end > woff.len or entry.wrapped_len > entry.len) return error.MalformedWoff;
        const wrapped = woff[entry.offset..end];
        if (entry.wrapped_len == entry.len) {
            try font.writeAll(wrapped);
        } else {
            var in: Io.Reader = .fixed(wrapped);
            var buffer: [std.compress.flate.max_window_len]u8 = undefined;
            var decompress: std.compress.flate.Decompress = .init(&in, .zlib, &buffer);
            decompress.reader.streamExact(font, entry.len) catch |err| return switch (err) {
                error.WriteFailed => error.WriteFailed,
                error.ReadFailed, error.EndOfStream => error.MalformedWoff,
            };
        }
        try font.splatByteAll(0, std.mem.alignForward(u32, entry.len, 4) - entry.len);
    }
}

/// One entry of the table directory of a WOFF.
const Entry = struct {
    tag: [4]u8,
    offset: u32,
    wrapped_len: u32,
    len: u32,
    checksum: u32,

    fn at(entries: []const u8, index: usize) Entry {
        const bytes = entries[index * entry_len ..][0..entry_len];
        return .{
            .tag = bytes[0..4].*,
            .offset = std.mem.readInt(u32, bytes[4..8], .big),
            .wrapped_len = std.mem.readInt(u32, bytes[8..12], .big),
            .len = std.mem.readInt(u32, bytes[12..16], .big),
            .checksum = std.mem.readInt(u32, bytes[16..20], .big),
        };
    }
};

test unwrap {
    // Two tables: "abcde" as it is, and forty "x" compressed.
    const squeezed = "\x78\xda\xab\xa8\x20\x0e\x00\x00\x80\x97\x12\xc1";
    const zeros: [30]u8 = @splat(0);
    const xs: [40]u8 = @splat('x');
    const woff = "wOFF" ++ "\x00\x01\x00\x00" ++ zeros[0..4] ++ "\x00\x02" ++ zeros ++
        "aaaa" ++ "\x00\x00\x00\x54" ++ "\x00\x00\x00\x05" ++ "\x00\x00\x00\x05" ++ "\x01\x02\x03\x04" ++
        "bbbb" ++ "\x00\x00\x00\x5c" ++ "\x00\x00\x00\x0c" ++ "\x00\x00\x00\x28" ++ "\x05\x06\x07\x08" ++
        "abcde\x00\x00\x00" ++ squeezed;
    const font = try unwrap(std.testing.allocator, woff);
    defer std.testing.allocator.free(font);
    const expected = "\x00\x01\x00\x00" ++ "\x00\x02" ++ "\x00\x20" ++ "\x00\x01" ++ "\x00\x00" ++
        "aaaa" ++ "\x01\x02\x03\x04" ++ "\x00\x00\x00\x2c" ++ "\x00\x00\x00\x05" ++
        "bbbb" ++ "\x05\x06\x07\x08" ++ "\x00\x00\x00\x34" ++ "\x00\x00\x00\x28" ++
        "abcde\x00\x00\x00" ++ xs;
    try std.testing.expectEqualStrings(expected, font);
    try std.testing.expectError(error.MalformedWoff, unwrap(std.testing.allocator, woff[0 .. woff.len - 1]));
    try std.testing.expectError(error.MalformedWoff, unwrap(std.testing.allocator, "OTTO"));
}
