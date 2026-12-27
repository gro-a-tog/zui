//! The parts of an image file that say something of its picture: the segments
//! of a JPEG, and the chunks of a PNG and of a WebP.

const std = @import("std");
const Reader = std.Io.Reader;

pub const Part = struct {
    /// The four letters of a chunk, or the byte of a JPEG's marker.
    name: []const u8,
    data: []const u8,
};

/// Walks the parts of the file that `init` takes, up to the pixels of a JPEG
/// or a PNG.
pub const Iterator = struct {
    reader: Reader,
    format: Format,

    const Format = enum { jpeg, png, webp, other };

    pub fn init(file: []const u8) Iterator {
        var reader: Reader = .fixed(file);
        const format: Format, reader.seek = if (std.mem.startsWith(u8, file, "\xff\xd8"))
            .{ .jpeg, 2 }
        else if (std.mem.startsWith(u8, file, "\x89PNG\r\n\x1a\n"))
            .{ .png, 8 }
        else if (std.mem.startsWith(u8, file, "RIFF") and file.len >= 12 and std.mem.eql(u8, file[8..12], "WEBP"))
            .{ .webp, 12 }
        else
            .{ .other, 0 };
        return .{ .reader = reader, .format = format };
    }

    pub fn next(it: *Iterator) Reader.Error!?Part {
        const reader = &it.reader;
        switch (it.format) {
            .jpeg => {
                if (try reader.takeByte() != 0xff) return null;
                var name = try reader.take(1);
                // A marker may follow any number of fill bytes.
                while (name[0] == 0xff) name = try reader.take(1);
                // The scan's data follow the start of a scan.
                if (name[0] == 0xda) return null;
                const len = try reader.takeInt(u16, .big);
                return .{ .name = name, .data = try reader.take(std.math.sub(u16, len, 2) catch return null) };
            },
            .png => {
                const len = try reader.takeInt(u32, .big);
                const name = try reader.take(4);
                if (std.mem.eql(u8, name, "IDAT")) return null;
                const data = try reader.take(len);
                try reader.discardAll(4);
                return .{ .name = name, .data = data };
            },
            .webp => {
                const name = try reader.take(4);
                const len = try reader.takeInt(u32, .little);
                const data = try reader.take(len);
                // The last chunk may lack the byte that makes its length even.
                reader.discardAll(len % 2) catch {};
                return .{ .name = name, .data = data };
            },
            .other => return null,
        }
    }
};
