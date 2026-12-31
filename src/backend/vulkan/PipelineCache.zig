//! The pipeline cache of a context's renderers, kept in a file that every
//! zui program with the same shaders reads, so that a new build skips the
//! shader compile, about a second on an RTX 2060. A header of length and
//! CRC-32 rejects a short or foreign file, and a save renames a whole file
//! over the old one, so that none is torn. A save also deletes the files
//! that no program reads any more.

const PipelineCache = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const vk = @import("ffi/vk.zig");

const log = std.log.scoped(.vulkan);

/// What pipelines are made with.
cache: vk.PipelineCache,
identity: Identity,
/// The file, or null when the cache lives only in memory.
path: ?[]u8,
/// How many bytes of the driver's data the file holds as far as this
/// program knows: what it read, or what it last wrote. A save writes only
/// when the cache holds more. Guarded by `lock`.
saved_len: usize,
/// The largest file that `save` writes, header and data.
limit: usize = max_len,
lock: Io.Mutex = .init,

/// What makes a cache's data valid for a device.
pub const Identity = struct {
    vendor_id: u32,
    device_id: u32,
    driver_version: u32,
    uuid: [uuid_len]u8,

    pub const uuid_len = 16;

    pub fn of(physical: vk.PhysicalDevice) Identity {
        return .{
            .vendor_id = physical.vendor_id,
            .device_id = physical.device_id,
            .driver_version = physical.driver_version,
            .uuid = physical.pipeline_cache_uuid,
        };
    }

    /// What the name of a file that holds a cache of the device starts with, in hex.
    pub fn format(identity: Identity, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{x:0>4}-{x:0>4}-{x:0>8}-{s}", .{ identity.vendor_id, identity.device_id, identity.driver_version, &std.fmt.bytesToHex(identity.uuid, .lower) });
    }
};

/// What zui writes before the driver's data.
const Header = extern struct {
    magic: [8]u8 = file_magic,
    vendor_id: u32,
    device_id: u32,
    driver_version: u32,
    uuid: [Identity.uuid_len]u8,
    /// How many bytes of the driver's data follow, and their CRC-32.
    len: u32,
    crc: u32,

    /// What a file of this form starts with, its version last.
    const file_magic = "zuipipe1".*;
};

/// The header that the driver's data starts with, as Vulkan lays it out in
/// `VkPipelineCacheHeaderVersionOne`.
const DriverHeader = extern struct {
    len: u32,
    version: u32,
    vendor_id: u32,
    device_id: u32,
    uuid: [Identity.uuid_len]u8,

    /// `VK_PIPELINE_CACHE_HEADER_VERSION_ONE`.
    const version_one = 1;
};

comptime {
    std.safety.assert(@sizeOf(Header) == 44);
    std.safety.assert(@sizeOf(DriverHeader) == 32);
}

/// The largest file that is read, header and data. A larger one is left
/// for the next save to replace.
pub const max_len = 16 * 1024 * 1024;

/// How long a file stays after a program last read it.
pub const max_age: Io.Duration = .fromSeconds(30 * std.time.s_per_day);

/// How old the time of a file is when a program that reads it sets it anew.
const refresh_age: Io.Duration = .fromSeconds(std.time.s_per_day);

/// Makes the cache for the device of `identity` and the shaders whose hash is
/// `shaders`, which starts with the data of its file in `dir` when that file is
/// there and whole. The file is written to `dir` by `save`. A null `dir` keeps
/// the cache in memory only.
pub fn init(gpa: Allocator, io: Io, device: vk.Device, identity: Identity, shaders: u64, dir: ?[]const u8) !PipelineCache {
    var name_buffer: [max_name_len]u8 = undefined;
    const name = std.mem.print(&name_buffer, "{f}-{x:0>16}", .{ identity, shaders }) catch unreachable;
    const path: ?[]u8 = if (dir) |given| try Io.Dir.path.join(gpa, &.{ given, name }) else null;
    errdefer if (path) |owned| gpa.free(owned);
    const bytes: ?[]u8 = if (path) |owned| try readFile(gpa, io, owned) else null;
    defer if (bytes) |read| gpa.free(read);
    const data: []const u8 = if (bytes) |read| parse(read, identity) orelse ignored: {
        log.info("{s} is not a pipeline cache of this device, so it is ignored", .{path.?});
        break :ignored &.{};
    } else &.{};
    return .{
        .cache = try .init(device, data),
        .identity = identity,
        .path = path,
        .saved_len = data.len,
    };
}

/// No pipeline may be being made with the cache.
pub fn deinit(cache: *PipelineCache, gpa: Allocator, device: vk.Device) void {
    cache.cache.deinit(device);
    if (cache.path) |path| gpa.free(path);
    cache.* = undefined;
}

/// Whether no file gave the cache anything and none was saved, so that the
/// driver compiles the first pipelines made with it.
///
/// Threadsafe.
pub fn isCold(cache: *PipelineCache, io: Io) bool {
    cache.lock.lockUncancelable(io);
    defer cache.lock.unlock(io);
    return cache.saved_len == 0;
}

/// Writes the cache to its file when it holds more than the file did, which
/// happens when the driver compiled a pipeline that the file lacked, and then
/// deletes the files beside it that no program has read for `max_age`. Deletes
/// its own where the cache is past `limit`, so that the next program starts one
/// with what it draws with. Does nothing for a cache in memory.
///
/// Threadsafe.
pub fn save(cache: *PipelineCache, gpa: Allocator, io: Io, device: vk.Device) !void {
    const path = cache.path orelse return;
    cache.lock.lockUncancelable(io);
    defer cache.lock.unlock(io);
    var bytes: []u8 = &.{};
    defer gpa.free(bytes);
    // Another thread may compile a pipeline between the two calls.
    const data = while (true) {
        const len = try cache.cache.len(device);
        if (len <= cache.saved_len) return;
        if (@sizeOf(Header) + len > cache.limit) {
            log.info("the pipeline cache {s} is full, so the next program starts it anew", .{path});
            // This program writes none again, which would be as large.
            cache.saved_len = std.math.maxInt(usize);
            return Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => |e| return e,
            };
        }
        bytes = try gpa.realloc(bytes, @sizeOf(Header) + len);
        break try cache.cache.read(device, bytes[@sizeOf(Header)..]) orelse continue;
    };
    try writeFile(io, path, cache.identity, bytes[0 .. @sizeOf(Header) + data.len]);
    cache.saved_len = data.len;
    deleteUnused(io, Io.Dir.path.dirname(path).?) catch |err| log.info("the pipeline caches beside {s} stay: {t}", .{ path, err });
}

/// The bytes of the file at `path`, or null when there is none or it cannot
/// be read, or it is larger than `max_len`. Has `deleteUnused` keep the file.
fn readFile(gpa: Allocator, io: Io, path: []const u8) Allocator.Error!?[]u8 {
    return readUsed(gpa, io, path) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.FileNotFound => null,
        else => |e| {
            log.info("the pipeline cache {s} is not read: {t}", .{ path, e });
            return null;
        },
    };
}

fn readUsed(gpa: Allocator, io: Io, path: []const u8) ![]u8 {
    var file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    if (isOlder((try file.stat(io)).mtime, refresh_age, io)) {
        file.setTimestampsNow(io) catch |err| log.info("the pipeline cache {s} keeps its time: {t}", .{ path, err });
    }
    var reader = file.reader(io, &.{});
    return reader.interface.allocRemaining(gpa, .limited(max_len)) catch |err| switch (err) {
        error.ReadFailed => return reader.err.?,
        error.OutOfMemory, error.StreamTooLong => |e| return e,
    };
}

fn isOlder(time: Io.Timestamp, age: Io.Duration, io: Io) bool {
    return time.durationTo(.now(io, .real)).nanoseconds > age.nanoseconds;
}

/// Deletes each pipeline cache in the directory `path`, of any device, driver and
/// shaders, that no program has read for `max_age`.
fn deleteUnused(io: Io, path: []const u8) !void {
    var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var entries = dir.iterateAssumeFirstIteration();
    while (try entries.next(io)) |entry| {
        if (!isName(entry.name)) continue;
        // Another program may delete it first.
        const stat = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch continue;
        if (stat.kind != .file or !isOlder(stat.mtime, max_age, io)) continue;
        dir.deleteFile(io, entry.name) catch |err| log.info("the pipeline cache {s} is not deleted: {t}", .{ entry.name, err });
    }
}

const max_name_len = "ffffffff-ffffffff-ffffffff-".len + 2 * Identity.uuid_len + "-ffffffffffffffff".len;

/// Whether `name` is one that `init` gives a file, or is that without the hash of
/// the shaders, which was the name before.
fn isName(name: []const u8) bool {
    var parts = std.mem.splitScalar(u8, name, '-');
    // The least and the most digits of each part.
    for ([_][2]usize{ .{ 4, 8 }, .{ 4, 8 }, .{ 8, 8 }, @splat(2 * Identity.uuid_len) }) |lens| {
        if (!isHex(parts.next() orelse return false, lens)) return false;
    }
    const shaders = parts.next() orelse return true;
    return isHex(shaders, .{ 16, 16 }) and parts.next() == null;
}

fn isHex(digits: []const u8, lens: [2]usize) bool {
    return digits.len >= lens[0] and digits.len <= lens[1] and std.mem.findNone(u8, digits, "0123456789abcdef") == null;
}

/// Writes `bytes`, which leave room for the header, as the file at `path`
/// for the device of `identity`, filling in the header, and replaces the
/// file that was there in one step.
fn writeFile(io: Io, path: []const u8, identity: Identity, bytes: []u8) !void {
    const data = bytes[@sizeOf(Header)..];
    const header: Header = .{
        .vendor_id = identity.vendor_id,
        .device_id = identity.device_id,
        .driver_version = identity.driver_version,
        .uuid = identity.uuid,
        .len = @intCast(data.len),
        .crc = std.hash.Crc32.hash(data),
    };
    @memcpy(bytes[0..@sizeOf(Header)], std.mem.asBytes(&header));
    var file = try Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, bytes);
    try file.replace(io);
}

/// The driver's data in the file `bytes`, or null when the file is of
/// another device or driver, is cut short, or its header or the driver's
/// does not match.
fn parse(bytes: []const u8, identity: Identity) ?[]const u8 {
    if (bytes.len < @sizeOf(Header)) return null;
    const header = std.mem.bytesToValue(Header, bytes[0..@sizeOf(Header)]);
    const data = bytes[@sizeOf(Header)..];
    if (!std.mem.eql(u8, &header.magic, &Header.file_magic)) return null;
    if (header.vendor_id != identity.vendor_id or header.device_id != identity.device_id) return null;
    if (header.driver_version != identity.driver_version or !std.mem.eql(u8, &header.uuid, &identity.uuid)) return null;
    if (header.len != data.len or header.crc != std.hash.Crc32.hash(data)) return null;
    if (data.len < @sizeOf(DriverHeader)) return null;
    const driver = std.mem.bytesToValue(DriverHeader, data[0..@sizeOf(DriverHeader)]);
    // Vulkan asks that a header of version one be 32 bytes long.
    if (driver.len != @sizeOf(DriverHeader) or driver.version != DriverHeader.version_one) return null;
    if (driver.vendor_id != identity.vendor_id or driver.device_id != identity.device_id) return null;
    if (!std.mem.eql(u8, &driver.uuid, &identity.uuid)) return null;
    return data;
}

/// The directory of the pipeline caches under the user's cache directory:
/// `$XDG_CACHE_HOME/zui/pipelines`, or `$HOME/.cache/zui/pipelines`, or
/// null when the environment names neither. The caller owns it.
pub fn userDir(gpa: Allocator) Allocator.Error!?[]u8 {
    if (std.c.getenv("XDG_CACHE_HOME")) |value| {
        const root = std.mem.span(value);
        // The base directory specification ignores a relative path.
        if (Io.Dir.path.isAbsolute(root)) return try Io.Dir.path.join(gpa, &.{ root, "zui", "pipelines" });
    }
    if (std.c.getenv("HOME")) |value| {
        const home = std.mem.span(value);
        if (home.len > 0) return try Io.Dir.path.join(gpa, &.{ home, ".cache", "zui", "pipelines" });
    }
    return null;
}

const testing = std.testing;

/// A device's identity and driver data as a driver would write them.
const test_identity: Identity = .{ .vendor_id = 0x10de, .device_id = 0x1f08, .driver_version = 0x94a43a00, .uuid = @splat(0x5a) };

fn testData(identity: Identity) [64]u8 {
    var data: [64]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate(index * 7);
    const driver: DriverHeader = .{ .len = @sizeOf(DriverHeader), .version = DriverHeader.version_one, .vendor_id = identity.vendor_id, .device_id = identity.device_id, .uuid = identity.uuid };
    @memcpy(data[0..@sizeOf(DriverHeader)], std.mem.asBytes(&driver));
    return data;
}

/// Writes the driver data of `identity` as a file in `tmp`, through `save`'s
/// own writer, and returns the file's path, which the caller frees.
fn writeTestFile(tmp: testing.TmpDir, identity: Identity) ![]u8 {
    var name_buffer: [64]u8 = undefined;
    const name = try std.mem.print(&name_buffer, "{f}", .{test_identity});
    const path = try Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "pipelines", name });
    errdefer testing.allocator.free(path);
    var bytes: [@sizeOf(Header) + 64]u8 = undefined;
    bytes[@sizeOf(Header)..].* = testData(identity);
    try writeFile(testing.io, path, identity, &bytes);
    return path;
}

test "a file that the device's cache wrote gives the driver its data" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTestFile(tmp, test_identity);
    defer testing.allocator.free(path);
    const bytes = (try readFile(testing.allocator, testing.io, path)).?;
    defer testing.allocator.free(bytes);
    try testing.expectEqualSlices(u8, &testData(test_identity), parse(bytes, test_identity).?);
}

test "a file of another device or driver is ignored" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const others = [_]Identity{
        .{ .vendor_id = 0x1002, .device_id = test_identity.device_id, .driver_version = test_identity.driver_version, .uuid = test_identity.uuid },
        .{ .vendor_id = test_identity.vendor_id, .device_id = 0x2504, .driver_version = test_identity.driver_version, .uuid = test_identity.uuid },
        .{ .vendor_id = test_identity.vendor_id, .device_id = test_identity.device_id, .driver_version = 0x94a43b00, .uuid = test_identity.uuid },
        .{ .vendor_id = test_identity.vendor_id, .device_id = test_identity.device_id, .driver_version = test_identity.driver_version, .uuid = @splat(0x5b) },
    };
    for (others) |other| {
        const path = try writeTestFile(tmp, other);
        defer testing.allocator.free(path);
        const bytes = (try readFile(testing.allocator, testing.io, path)).?;
        defer testing.allocator.free(bytes);
        try testing.expectEqual(null, parse(bytes, test_identity));
    }
}

test "a file cut short is ignored" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTestFile(tmp, test_identity);
    defer testing.allocator.free(path);
    const bytes = (try readFile(testing.allocator, testing.io, path)).?;
    defer testing.allocator.free(bytes);
    for ([_]usize{ 0, 8, @sizeOf(Header) - 1, @sizeOf(Header), @sizeOf(Header) + @sizeOf(DriverHeader), bytes.len - 1 }) |len| {
        try testing.expectEqual(null, parse(bytes[0..len], test_identity));
    }
}

test "a file whose header does not match is ignored" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTestFile(tmp, test_identity);
    defer testing.allocator.free(path);
    const bytes = (try readFile(testing.allocator, testing.io, path)).?;
    defer testing.allocator.free(bytes);
    // The magic, the length, the CRC-32, and the driver's own header: its
    // length, its version, and its device.
    for ([_]usize{ 0, @offsetOf(Header, "len"), @offsetOf(Header, "crc"), @sizeOf(Header), @sizeOf(Header) + @offsetOf(DriverHeader, "version"), @sizeOf(Header) + @offsetOf(DriverHeader, "device_id") }) |offset| {
        const changed = try testing.allocator.dupe(u8, bytes);
        defer testing.allocator.free(changed);
        changed[offset] +%= 1;
        // A change to the driver's header must not pass for a good file
        // only because the CRC-32 no longer matches.
        if (offset >= @sizeOf(Header)) {
            const header = std.mem.bytesAsValue(Header, changed[0..@sizeOf(Header)]);
            header.crc = std.hash.Crc32.hash(changed[@sizeOf(Header)..]);
        }
        try testing.expectEqual(null, parse(changed, test_identity));
    }
}

test "a missing file reads as none" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try Io.Dir.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "none" });
    defer testing.allocator.free(path);
    try testing.expectEqual(null, try readFile(testing.allocator, testing.io, path));
}

test "a program that reads a file a day old sets its time, and one that reads a younger file does not" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTestFile(tmp, test_identity);
    defer testing.allocator.free(path);
    const now: Io.Timestamp = .now(io, .real);
    for ([_]i64{ 23, 25, 24 * 40 }) |hours| {
        const old = now.subDuration(.fromSeconds(hours * std.time.s_per_hour));
        try Io.Dir.cwd().setTimestamps(io, path, .{ .modify_timestamp = .{ .new = old } });
        testing.allocator.free((try readFile(testing.allocator, io, path)).?);
        const stat = try Io.Dir.cwd().statFile(io, path, .{});
        try testing.expectEqual(hours < 24, isOlder(stat.mtime, .fromSeconds(std.time.s_per_hour), io));
    }
}

test "a save replaces the file whole" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTestFile(tmp, test_identity);
    defer testing.allocator.free(path);
    var longer: [@sizeOf(Header) + 128]u8 = undefined;
    @memset(longer[@sizeOf(Header)..], 0xa5);
    longer[@sizeOf(Header)..][0..64].* = testData(test_identity);
    try writeFile(testing.io, path, test_identity, &longer);
    const bytes = (try readFile(testing.allocator, testing.io, path)).?;
    defer testing.allocator.free(bytes);
    try testing.expectEqualSlices(u8, longer[@sizeOf(Header)..], parse(bytes, test_identity).?);
    // Only the file is left in its directory, and no file it was written
    // through.
    var dir = try tmp.dir.openDir(testing.io, "pipelines", .{ .iterate = true });
    defer dir.close(testing.io);
    var entries = dir.iterate();
    var count: usize = 0;
    while (try entries.next(testing.io)) |_| count += 1;
    try testing.expectEqual(1, count);
}
