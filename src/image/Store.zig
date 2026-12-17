//! The pictures one window holds, which its views name by handle.
//!
//! An app hands the store a decoded picture and gets a `Handle` back, or
//! asks it to load and decode a file, which runs off the frame. A body names
//! a picture with `Ui.image`, which shows it once it is ready.
//!
//! The store keeps each picture's pixels for as long as the app keeps it,
//! since the atlas may need them again: the window uploads a picture's
//! texels to the `rgba8` atlas the first time a frame draws it, and only
//! then. When the atlas has no room for a picture, `upload` says so in
//! `wants.is_starved`, and the window sweeps: it names each picture that some
//! view's tape draws, the store gives back the room of every other, and the
//! window paints the view again. The sweep reads the tapes only when a
//! picture comes or goes, so a frame that draws no new picture costs no
//! more for it.
//!
//! A picture larger than an atlas page is cut into tiles of `tile_size`, each
//! a cell of its own and a record of its own.
//!
//! A picture drawn smaller than half its size samples a mipmap: a level of
//! it half as large on each side as the one before, each texel the mean of
//! the four under it with their alpha multiplied in, which the store makes
//! the first time a draw needs it and keeps with the picture. A draw takes
//! the finest level that is no smaller than what it draws, so that thin
//! lines stay as a share of each pixel, and a level too large for the atlas
//! gives way to the next coarser one, so that a picture larger than the
//! atlas draws, as finely as the atlas holds.
//!
//! A sheet names a picture with `url()`, and `named` loads it by that name
//! the first time: the bytes of a `data:` URL, decoded off the frame, or a
//! file at that path in `dir`, read off the frame. The store keeps a named
//! picture for as long as it lives.
//!
//! A body hands a picture over under a key of its own with `decodeKeyed`,
//! from bytes that are good for the call alone, which the store copies and
//! decodes off the frame. A keyed picture that a tape draws stays. Those
//! that no tape draws stay while the keyed pictures take no more than
//! `budget`: once a decode ends past it, `wants.is_over_budget` asks the
//! window to sweep, and `forgetUnnamed` lets go of the keyed pictures that
//! no tape named, the one drawn longest ago first, until they fit. A body
//! that names the key again hands its bytes again, as a browser decodes an
//! image again once its cache of decoded images let it go.
//!
//! An animated picture plays with no call and no body. Its frames stay
//! decoded in the store, and its texels in the atlas are those of the frame
//! it shows. A paint that draws it tells the store which segment drew it,
//! and from then on `step`, which the window calls when the platform takes
//! a frame, moves it on once the frame it shows has shown for its time: the
//! next frame's texels go over the last one's in the atlas, as an upload,
//! and the parts of the window that show the picture are damaged. No record
//! changes, so nothing is laid out, painted or composed for it. A picture
//! moves on only where a record that draws it shows, so one outside every
//! clip, in an element that is not drawn, or in a window whose platform
//! takes no frame stays on the frame it reached and goes on from it.
//! `nextDue` is when the first of them is due, which the window's loop
//! sleeps no longer than. The times and the play count are WebKitGTK's
//! (`ImageFrameAnimator.cpp` in its `Source/WebCore/platform/graphics/`):
//! a picture that is late by more than its frame's time goes on from now,
//! and one that has played as often as its file says stays on its last
//! frame.
//!
//! Loads run as tasks of an `Io.Group` and hand their pictures back through
//! an `Io.Queue`, as `connectMany` in std/Io/net/HostName.zig hands back its
//! connections. A task then posts `token` to the window's wake queue, and the
//! window calls `receive`, which tells it the views that named each picture
//! while it loaded. The container follows std/hash_map.zig: `empty`, and the
//! allocator on each call that needs one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.lang.assert;
const image = @import("../image.zig");
const Playback = @import("Playback.zig");
const Atlas = @import("../text/Atlas.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const trace = @import("../trace.zig");
const Wake = @import("../input/Wake.zig");
const Store = @This();

pictures: std.ArrayList(Picture) = .empty,
/// Slots whose picture was removed, that no tape names and that hold no
/// room in the atlas, for the next picture to take.
free: std.ArrayList(u32) = .empty,
/// Slots whose picture was removed, which `collect` frees once no tape
/// names them.
retired: std.ArrayList(u32) = .empty,
/// Moves on with each sweep, which marks each picture that a tape names
/// with it in `Picture.named`.
sweep: u32 = 0,
/// What the store asks of the window's next paint.
wants: Wants = .{},
/// Whether the store logged that the pictures a window shows do not fit in
/// its atlas.
has_warned: bool = false,
/// The pictures that bodies named by the bytes of their file, by where the
/// bytes are.
by_bytes: std.hash_map.Auto(Bytes, u32) = .empty,
/// The pictures that sheets named with `url()`, by the name, of which the
/// store keeps a copy.
by_name: std.hash_map.String(u32) = .empty,
/// The pictures that bodies handed over under a key, by the key. Its
/// values lie in one array, which a sweep goes through.
by_key: std.array_hash_map.Auto(image.Key, Kept) = .empty,
/// Moves on each time a body names a keyed picture, and at each sweep, so
/// that `Kept.seen` orders the keyed pictures by when each was last named
/// or drawn.
turn: u32 = 0,
/// How many bytes the keyed pictures take, as `heldBytes` counts them: at
/// the last sweep, and what each decode that ended since added.
keyed_bytes: usize = 0,
/// How many bytes the keyed pictures may take before the window lets go of
/// those that no tape draws.
budget: usize = default_budget,
/// The keyed pictures that a sweep found no tape to draw, in the order it
/// lets them go, which keeps its capacity from one sweep to the next.
unnamed: std.ArrayList(Unnamed) = .empty,
/// Where a name that is not a `data:` URL is a path from. An app whose
/// sheet names files beside it sets this to the sheet's directory.
dir: Io.Dir = .cwd(),
/// The loads under way.
group: Io.Group = .init,
/// The slots of the animated pictures that a segment draws and that have
/// frames left to play, which `step` moves on. Empty in a window that shows
/// no moving picture, which then does no work for one.
playing: std.ArrayList(u32) = .empty,
/// Whether `step` moved a picture on since a draw last took the scene's
/// uploads, which then hold the texels of its frame.
is_moved: bool = false,
/// Where a load hands its picture back. The first load makes it, because it
/// points at `arrivals_buffer`, so the store keeps its address from then on.
arrivals: ?Io.Queue(Arrival) = null,
arrivals_buffer: [arrivals_len]Arrival = undefined,

pub const empty: Store = .{};

/// What the store asks of the window's next paint, each bit for one need,
/// so that a window that needs neither pays one test for both, as
/// `Window.AfterPaint` does.
pub const Wants = bitpack struct(u8) {
    /// `upload` found no room for a picture since the window last swept.
    is_starved: bool = false,
    /// The keyed pictures took more than `budget` when a decode ended.
    is_over_budget: bool = false,
    unused: u6 = 0,
};

/// The bytes the keyed pictures may take unless the app sets another
/// `budget`: about fifty thumbnails of 640 by 480 texels.
pub const default_budget = 64 << 20;

/// A keyed picture the store holds.
const Kept = struct {
    /// Its slot.
    index: u32,
    /// The `turn` at which a body last named it, or a sweep last found a
    /// tape that draws it.
    seen: u32,
};

/// A keyed picture that no tape drew at a sweep.
const Unnamed = struct {
    key: image.Key,
    seen: u32,

    /// Whether `a` was named or drawn longer ago than `b`, counted back
    /// from `turn`, the sweep's.
    fn isOlder(turn: u32, a: Unnamed, b: Unnamed) bool {
        return turn -% a.seen > turn -% b.seen;
    }
};

/// The widest and the tallest tile of a picture, which is the largest cell
/// an atlas page holds.
pub const tile_size = Atlas.max_glyph_size;

/// What a load posts to the window's wake queue when it hands a picture
/// back. The window calls `receive` for it. A view whose key happens to be
/// this token is woken as well, which costs it one event pass and nothing
/// more.
pub const token: Wake.Token = @fromBackingInt(0x696d616765);

/// How many loads can hand their pictures back before `receive` takes them.
/// A load past that waits for room.
const arrivals_len = 16;

/// A picture the store holds. It names the picture as long as the app keeps
/// it, and no longer: a removed picture's slot goes to another picture with
/// another generation.
pub const Handle = enum(u64) {
    _,

    fn init(slot: u32, slot_generation: u32) Handle {
        return @fromBackingInt((@as(u64, slot_generation) << 32) | slot);
    }

    fn index(handle: Handle) u32 {
        return @truncate(@backingInt(handle));
    }

    fn generation(handle: Handle) u32 {
        return @truncate(@backingInt(handle) >> 32);
    }
};

pub const State = enum {
    /// Its file is being read or decoded.
    loading,
    /// Its pixels are here, and a body can show it.
    ready,
    /// Its file could not be read or decoded. `Picture.err` says why.
    failed,
    /// The app removed it, and its slot waits for `collect`.
    removed,
};

/// Why a picture failed.
pub const LoadError = image.DecodeError || Io.Dir.ReadFileAllocError;

/// Where a picture's file bytes are, which tells two of them apart when a
/// body names a picture by its bytes.
const Bytes = struct { ptr: usize, len: usize };

pub const Picture = struct {
    /// Changes whenever the slot takes another picture, which tells a handle
    /// of the picture before from one of this.
    generation: u32 = 0,
    state: State,
    /// Its size in texels, which is its own size in logical pixels.
    width: u32 = 0,
    height: u32 = 0,
    /// Row by row, RGBA8 with straight alpha, while it is ready.
    pixels: []u8 = &.{},
    err: ?LoadError = null,
    /// The last sweep that found a tape that draws it.
    named: u32 = 0,
    /// Where each tile is in the atlas, row by row, while `is_resident` and
    /// the atlas's generation is `atlas_generation`.
    tiles: []Atlas.ImageCell = &.{},
    atlas_generation: u32 = 0,
    is_resident: bool = false,
    /// The views whose bodies named it while it loaded, by key.
    waiters: std.ArrayList(Tape.Key) = .empty,
    /// Its levels past its own texels, the first half its size, which
    /// `level` makes the first time a draw needs one.
    mips: std.ArrayList(Mip) = .empty,
    /// Where the bytes it was decoded from are, when a body named them.
    bytes: ?Bytes = null,
    /// What an animated picture plays, or null for a still one. `pixels`
    /// are then those of the frame it shows, which the playback owns.
    playback: ?*Playback = null,
    /// Whether `pixels` are the first frame of an animated picture, which
    /// this one shows still and which owns them.
    is_borrowed: bool = false,
    /// Whether a body handed it over under a key, which `by_key` holds.
    is_keyed: bool = false,

    /// How many tiles it takes across and down.
    pub fn tileCounts(picture: *const Picture) [2]u32 {
        return tileCountsOf(picture.width, picture.height);
    }

    /// The texels of tile `column`, `row`.
    pub fn tileTexels(picture: *const Picture, column: u32, row: u32) Atlas.Texels {
        const x = column * tile_size;
        const y = row * tile_size;
        const stride = @as(usize, picture.width) * 4;
        return .{
            .width = @intCast(@min(tile_size, picture.width - x)),
            .height = @intCast(@min(tile_size, picture.height - y)),
            .stride = stride,
            .bytes = picture.pixels[y * stride + @as(usize, x) * 4 ..],
        };
    }
};

/// How many tiles a picture `width` by `height` texels takes across and
/// down.
fn tileCountsOf(width: u32, height: u32) [2]u32 {
    return .{ std.math.divCeil(u32, width, tile_size) catch unreachable, std.math.divCeil(u32, height, tile_size) catch unreachable };
}

/// A level of a picture past its own texels.
pub const Mip = struct {
    width: u32,
    height: u32,
    /// Row by row, RGBA8 with straight alpha.
    pixels: []u8,
    /// Where each tile is in the atlas, row by row, while `is_resident`
    /// and the atlas's generation is `atlas_generation`.
    tiles: []Atlas.ImageCell,
    atlas_generation: u32 = 0,
    is_resident: bool = false,
    /// Whether `pixels` are a part of an animated picture's
    /// `Playback.Level`, which owns them.
    is_borrowed: bool = false,

    fn deinit(mip: *Mip, gpa: Allocator) void {
        if (!mip.is_borrowed) gpa.free(mip.pixels);
        gpa.free(mip.tiles);
        mip.* = undefined;
    }
};

/// A level of a picture that a draw samples: its size in texels and where
/// its tiles are in the atlas, row by row.
pub const Level = struct {
    /// 0 for the picture's own texels, and one more for each halving.
    index: u8,
    width: u32,
    height: u32,
    tiles: []const Atlas.ImageCell,

    /// How many tiles it takes across and down.
    pub fn tileCounts(level: Level) [2]u32 {
        return tileCountsOf(level.width, level.height);
    }
};

/// The most levels past a picture's own texels, which takes the largest
/// picture a decoder reads down to one texel.
pub const max_mips = 24;

/// What a load hands back.
const Arrival = struct {
    index: u32,
    generation: u32,
    result: LoadError!image.Image,
};

/// Waits for the loads under way to stop, asking them to, and frees every
/// picture.
pub fn deinit(store: *Store, gpa: Allocator, io: Io) void {
    store.group.cancel(io);
    if (store.arrivals) |*arrivals| {
        var buffer: [arrivals_len]Arrival = undefined;
        const count = arrivals.getUncancelable(io, &buffer, 0) catch unreachable;
        for (buffer[0..count]) |arrival| {
            var picture = arrival.result catch continue;
            picture.deinit(gpa);
        }
    }
    for (store.pictures.items) |*picture| {
        gpa.free(picture.tiles);
        picture.waiters.deinit(gpa);
        freeMips(gpa, picture);
        picture.mips.deinit(gpa);
        freePixels(gpa, picture);
    }
    store.pictures.deinit(gpa);
    store.playing.deinit(gpa);
    store.free.deinit(gpa);
    store.retired.deinit(gpa);
    store.by_bytes.deinit(gpa);
    store.by_key.deinit(gpa);
    store.unnamed.deinit(gpa);
    var names = store.by_name.keyIterator();
    while (names.next()) |url| gpa.free(url.*);
    store.by_name.deinit(gpa);
    store.* = undefined;
}

/// Takes `picture`, whose pixels `gpa` allocated, and returns its handle.
/// The store frees the pixels once the picture is removed.
pub fn add(store: *Store, gpa: Allocator, picture: image.Image) Allocator.Error!Handle {
    var owned = picture;
    const index = store.reserve(gpa) catch |err| {
        owned.deinit(gpa);
        return err;
    };
    const slot = &store.pictures.items[index];
    finish(gpa, slot, picture) catch |err| {
        store.release(slot, index);
        return err;
    };
    return .init(index, slot.generation);
}

/// Starts to read the file at `sub_path` in `dir` and decode it off the
/// frame, and returns the handle of its picture, which is `loading` until
/// `receive` takes it. Once it is, the store posts `token` to `wake`.
///
/// With no wake queue, nothing would tell the window that the load ended,
/// so the file is read and decoded before this returns, and the picture is
/// ready or failed.
///
/// `gpa` must be threadsafe, since the load allocates the pixels with it.
/// The store keeps its address until every load ends.
pub fn load(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, dir: Io.Dir, sub_path: []const u8) Allocator.Error!Handle {
    const index = try store.reserve(gpa);
    const slot = &store.pictures.items[index];
    slot.state = .loading;
    const handle: Handle = .init(index, slot.generation);
    const queue = wake orelse {
        settle(gpa, slot, readAndDecode(gpa, io, dir, sub_path));
        return handle;
    };
    const path = gpa.dupe(u8, sub_path) catch |err| {
        store.release(slot, index);
        return err;
    };
    store.group.async(io, loadFile, .{ gpa, io, dir, path, index, slot.generation, store.arrivalQueue(), queue });
    return handle;
}

/// The picture decoded from `bytes`, an image file that outlives the store,
/// as one `@embedFile` returns does. The first call starts the decode, as
/// `load` starts a load, and later calls return the same picture while the
/// app does not remove it. Returns the picture's slot.
pub fn decodeBytes(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, bytes: []const u8) Allocator.Error!u32 {
    const key: Bytes = .{ .ptr = @intFromPtr(bytes.ptr), .len = bytes.len };
    if (store.by_bytes.get(key)) |index| return index;
    try store.by_bytes.ensureUnusedCapacity(gpa, 1);
    const index = try store.reserve(gpa);
    const slot = &store.pictures.items[index];
    slot.state = .loading;
    slot.bytes = key;
    store.by_bytes.putAssumeCapacityNoClobber(key, index);
    if (wake) |queue| {
        store.group.async(io, decodeFile, .{ gpa, io, bytes, index, slot.generation, store.arrivalQueue(), queue });
    } else {
        settle(gpa, slot, image.decode(gpa, bytes));
    }
    return index;
}

/// The slot of the picture a body hands over under `key`, as
/// `image.Source.keyed` says, or null when the store holds no picture under
/// `key` and `bytes` is null, which leaves the store as it was. While the
/// store holds a picture under `key`, it is that picture's, the name counts
/// as the picture's last, and `bytes` are not read. Otherwise the call
/// starts to decode `bytes`: with a wake queue it copies them and decodes
/// the copy off the frame, as `load` reads a file, and frees the copy once
/// decoded; with none it decodes them before it returns. Either way the
/// caller may free `bytes` once it returns.
///
/// The picture stays while a tape draws it, and after that while the keyed
/// pictures take no more than `budget`, as the store's own comment says.
pub fn decodeKeyed(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, key: image.Key, bytes: ?[]const u8) Allocator.Error!?u32 {
    if (store.by_key.getPtr(key)) |kept| {
        store.turn +%= 1;
        kept.seen = store.turn;
        return kept.index;
    }
    const file = bytes orelse return null;
    store.turn +%= 1;
    try store.by_key.ensureUnusedCapacity(gpa, 1);
    const index = try store.reserve(gpa);
    const slot = &store.pictures.items[index];
    slot.state = .loading;
    slot.is_keyed = true;
    if (wake) |queue| {
        const copy = gpa.dupe(u8, file) catch |err| {
            store.release(slot, index);
            return err;
        };
        store.group.async(io, decodeOwned, .{ gpa, io, copy, index, slot.generation, store.arrivalQueue(), queue });
    } else {
        settle(gpa, slot, image.decode(gpa, file));
        store.keep(index);
    }
    store.by_key.putAssumeCapacityNoClobber(key, .{ .index = index, .seen = store.turn });
    return index;
}

/// The slot of the picture a body handed over under `key`, or null when the
/// store holds none.
pub fn findKeyed(store: *const Store, key: image.Key) ?u32 {
    const kept = store.by_key.get(key) orelse return null;
    return kept.index;
}

/// Counts the keyed picture in slot `index`, whose decode ended, and asks
/// the window to sweep once the keyed pictures take more than `budget`.
fn keep(store: *Store, index: u32) void {
    store.keyed_bytes += heldBytes(&store.pictures.items[index]);
    if (store.keyed_bytes > store.budget) store.wants.is_over_budget = true;
}

/// Sets how many bytes the keyed pictures may take, and asks the window to
/// sweep when they take more.
pub fn setBudget(store: *Store, bytes: usize) void {
    store.budget = bytes;
    if (store.keyed_bytes > bytes) store.wants.is_over_budget = true;
}

/// How many bytes `picture` holds: its texels and its levels, or every
/// frame of an animated one and every level of each.
pub fn heldBytes(picture: *const Picture) usize {
    var bytes: usize = 0;
    if (picture.playback) |playback| {
        for (playback.frames) |frame| bytes += frame.pixels.len;
        for (playback.levels.items) |level| bytes += level.pixels.len;
        return bytes;
    }
    if (!picture.is_borrowed) bytes += picture.pixels.len;
    for (picture.mips.items) |mip| {
        if (!mip.is_borrowed) bytes += mip.pixels.len;
    }
    return bytes;
}

/// The slot of the picture a sheet names with `url()`, as `url`: one whose
/// bytes a `data:` URL holds, in base64 or as they are, decoded off the
/// frame as `decodeBytes` decodes, or the file at the path `url` in `dir`, read off
/// the frame as `load` reads one. The first call starts it, and later calls
/// return the same slot. A `data:` URL whose bytes are not base64 fails as
/// bytes that are no image do.
pub fn named(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, url: []const u8) Allocator.Error!u32 {
    if (store.by_name.get(url)) |index| return index;
    try store.by_name.ensureUnusedCapacity(gpa, 1);
    const key = try gpa.dupe(u8, url);
    errdefer gpa.free(key);
    const index = if (dataOf(url)) |data| try store.decodeData(gpa, io, wake, data) else index: {
        const handle = try store.load(gpa, io, wake, store.dir, url);
        break :index handle.index();
    };
    store.by_name.putAssumeCapacityNoClobber(key, index);
    return index;
}

/// The slot of the picture a sheet named `url`, or null when nothing has
/// asked `named` for it yet.
pub fn findNamed(store: *const Store, url: []const u8) ?u32 {
    return store.by_name.get(url);
}

/// What follows the comma of a `data:` URL, and whether it is base64, or
/// null for a name that is no `data:` URL.
const Data = struct { text: []const u8, is_base64: bool };

fn dataOf(url: []const u8) ?Data {
    if (!std.ascii.startsWithIgnoreCase(url, "data:")) return null;
    const comma = std.mem.findScalar(u8, url, ',') orelse return null;
    const header = url["data:".len..comma];
    return .{ .text = url[comma + 1 ..], .is_base64 = std.ascii.endsWithIgnoreCase(header, ";base64") };
}

/// Starts to decode the image file that `data` holds, as `decodeBytes`
/// does, and returns its slot. The bytes of base64 are made here, on the
/// frame, since the text is a small part of the picture's cost.
fn decodeData(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, data: Data) Allocator.Error!u32 {
    const index = try store.reserve(gpa);
    const slot = &store.pictures.items[index];
    slot.state = .loading;
    const decoder = std.base64.standard.Decoder;
    const length = if (data.is_base64) decoder.calcSizeForSlice(data.text) catch null else data.text.len;
    const bytes = gpa.alloc(u8, length orelse 0) catch |err| {
        store.release(slot, index);
        return err;
    };
    const is_read = if (!data.is_base64) is_read: {
        @memcpy(bytes, data.text);
        break :is_read true;
    } else if (length != null) is_read: {
        decoder.decode(bytes, data.text) catch break :is_read false;
        break :is_read true;
    } else false;
    if (!is_read) {
        gpa.free(bytes);
        settle(gpa, slot, error.InvalidData);
        return index;
    }
    if (wake) |queue| {
        store.group.async(io, decodeOwned, .{ gpa, io, bytes, index, slot.generation, store.arrivalQueue(), queue });
    } else {
        defer gpa.free(bytes);
        settle(gpa, slot, image.decode(gpa, bytes));
    }
    return index;
}

/// The slot of the picture decoded from `bytes`, or null when no body has
/// named them yet.
pub fn findBytes(store: *const Store, bytes: []const u8) ?u32 {
    return store.by_bytes.get(.{ .ptr = @intFromPtr(bytes.ptr), .len = bytes.len });
}

/// The slot of the picture `handle` names, or null when it was removed.
pub fn find(store: *const Store, handle: Handle) ?u32 {
    const index = handle.index();
    if (index >= store.pictures.items.len) return null;
    const picture = &store.pictures.items[index];
    if (picture.generation != handle.generation() or picture.state == .removed) return null;
    return index;
}

/// What became of the picture `handle` names, or null when it was removed.
pub fn state(store: *const Store, handle: Handle) ?State {
    return store.pictures.items[store.find(handle) orelse return null].state;
}

/// The picture in slot `index`.
pub fn at(store: *Store, index: u32) *Picture {
    return &store.pictures.items[index];
}

/// Removes the picture `handle` names and frees its pixels. A handle that
/// names nothing does nothing. Its slot and its room in the atlas wait for
/// `collect`, since a tape may still name it. A load under way hands its
/// picture back to a generation that is gone, and `receive` frees it.
pub fn remove(store: *Store, gpa: Allocator, handle: Handle) void {
    store.removeAt(gpa, store.find(handle) orelse return);
}

/// Removes the picture in slot `index`, as `remove` does.
fn removeAt(store: *Store, gpa: Allocator, index: u32) void {
    const picture = &store.pictures.items[index];
    if (picture.playback) |playback| {
        if (playback.due != null) _ = store.playing.swapRemove(std.mem.findScalar(u32, store.playing.items, index).?);
        // The picture that shows its first frame still goes with it.
        if (playback.still) |still| store.retire(gpa, still);
    }
    if (picture.bytes) |key| _ = store.by_bytes.remove(key);
    picture.bytes = null;
    store.retire(gpa, index);
}

/// Frees the pixels of the picture in slot `index` and leaves its slot and
/// its room in the atlas to `collect`.
fn retire(store: *Store, gpa: Allocator, index: u32) void {
    const picture = &store.pictures.items[index];
    picture.waiters.clearRetainingCapacity();
    // Its cells in the atlas stay until `collect` gives them back.
    for (picture.mips.items) |*mip| {
        if (!mip.is_borrowed) gpa.free(mip.pixels);
        mip.pixels = &.{};
        mip.is_borrowed = false;
    }
    freePixels(gpa, picture);
    picture.state = .removed;
    picture.generation +%= 1;
    // `reserve` made room for every slot.
    store.retired.appendAssumeCapacity(index);
}

/// Frees the pixels of `picture`: its own, every frame of an animated one
/// with what plays them, and nothing of one that borrows them.
fn freePixels(gpa: Allocator, picture: *Picture) void {
    if (picture.playback) |playback| {
        playback.destroy(gpa);
        picture.playback = null;
    } else if (!picture.is_borrowed) gpa.free(picture.pixels);
    picture.pixels = &.{};
    picture.is_borrowed = false;
}

/// The slot of the picture that shows the first frame of the picture in
/// slot `index` still, which is `index` itself for a still picture. The
/// first call for an animated one makes it: a picture of its own in the
/// store and in the atlas, which borrows the first frame's pixels and goes
/// when the animated one is removed.
pub fn stillOf(store: *Store, gpa: Allocator, index: u32) Allocator.Error!u32 {
    if (store.pictures.items[index].playback) |playback| {
        if (playback.still) |still| return still;
    } else return index;
    const still = try store.reserve(gpa);
    const slot = &store.pictures.items[still];
    const source = &store.pictures.items[index];
    const columns, const rows = source.tileCounts();
    slot.tiles = gpa.realloc(slot.tiles, @as(usize, columns) * rows) catch |err| {
        store.release(slot, still);
        return err;
    };
    slot.width = source.width;
    slot.height = source.height;
    slot.pixels = source.playback.?.frames[0].pixels;
    slot.is_borrowed = true;
    slot.state = .ready;
    source.playback.?.still = still;
    return still;
}

/// Starts a sweep. The window then names each picture that a tape draws,
/// and ends it with `collect` or `evictUnnamed`.
pub fn beginSweep(store: *Store) void {
    store.sweep +%= 1;
}

/// Says that a tape draws the picture in slot `index`.
pub fn name(store: *Store, index: u32) void {
    store.pictures.items[index].named = store.sweep;
}

/// Ends a sweep: frees the slots of the removed pictures that no tape
/// named, with their room in `atlas`.
pub fn collect(store: *Store, atlas: *Atlas) void {
    var i: usize = 0;
    while (i < store.retired.items.len) {
        const index = store.retired.items[i];
        if (store.pictures.items[index].named == store.sweep) {
            i += 1;
            continue;
        }
        store.evict(atlas, index);
        _ = store.retired.swapRemove(i);
        store.free.appendAssumeCapacity(index);
    }
}

/// Ends a sweep: gives back the room in `atlas` of every picture that no
/// tape named, and frees the slots of the removed ones.
pub fn evictUnnamed(store: *Store, atlas: *Atlas) void {
    for (store.pictures.items, 0..) |picture, index| {
        if (picture.named != store.sweep) store.evict(atlas, @intCast(index));
    }
    store.collect(atlas);
}

/// Ends a sweep: lets go of the keyed pictures that no tape named, the one
/// drawn or named by a body longest ago first, while the keyed pictures
/// take more than `budget`, and frees their slots with their room in
/// `atlas` and the slots of the other removed pictures, as `collect` does.
/// A keyed picture that is still decoding stays, since the view that named
/// it waits for it. Allocates only when there are more keyed pictures than
/// at any sweep before.
///
/// The window sweeps once the bodies of a frame ran, since a picture that
/// arrived is drawn by no tape until the views that waited for it run.
pub fn forgetUnnamed(store: *Store, gpa: Allocator, atlas: *Atlas) Allocator.Error!void {
    store.wants.is_over_budget = false;
    store.turn +%= 1;
    var held: usize = 0;
    store.unnamed.clearRetainingCapacity();
    try store.unnamed.ensureTotalCapacity(gpa, store.by_key.count());
    for (store.by_key.keys(), store.by_key.values()) |key, *kept| {
        const picture = &store.pictures.items[kept.index];
        held += heldBytes(picture);
        if (store.isNamed(picture)) {
            kept.seen = store.turn;
            continue;
        }
        if (picture.state == .loading) continue;
        store.unnamed.appendAssumeCapacity(.{ .key = key, .seen = kept.seen });
    }
    if (held > store.budget) {
        std.mem.sort(Unnamed, store.unnamed.items, store.turn, Unnamed.isOlder);
        for (store.unnamed.items) |entry| {
            if (held <= store.budget) break;
            const index = store.by_key.fetchSwapRemove(entry.key).?.value.index;
            held -= heldBytes(&store.pictures.items[index]);
            store.removeAt(gpa, index);
        }
    }
    store.keyed_bytes = held;
    store.collect(atlas);
}

/// Whether this sweep found a tape that draws `picture`, or the picture that
/// shows its first frame still.
fn isNamed(store: *const Store, picture: *const Picture) bool {
    if (picture.named == store.sweep) return true;
    const playback = picture.playback orelse return false;
    const still = playback.still orelse return false;
    return store.pictures.items[still].named == store.sweep;
}

/// Asks that the view with `key` be told when the picture in slot `index`,
/// which is loading, arrives.
pub fn wait(store: *Store, gpa: Allocator, index: u32, key: Tape.Key) Allocator.Error!void {
    const waiters = &store.pictures.items[index].waiters;
    if (std.mem.findScalar(Tape.Key, waiters.items, key) != null) return;
    try waiters.append(gpa, key);
}

/// Takes every picture that a load handed back. For each, it calls
/// `context.arrived(key)` with the key of each view that named the picture
/// while it loaded, once.
pub fn receive(store: *Store, gpa: Allocator, io: Io, context: anytype) void {
    const arrivals = &(store.arrivals orelse return);
    var buffer: [arrivals_len]Arrival = undefined;
    while (true) {
        const count = arrivals.getUncancelable(io, &buffer, 0) catch unreachable;
        for (buffer[0..count]) |arrival| {
            const picture = &store.pictures.items[arrival.index];
            if (picture.generation != arrival.generation) {
                var orphan = arrival.result catch continue;
                orphan.deinit(gpa);
                continue;
            }
            settle(gpa, picture, arrival.result);
            if (picture.is_keyed) store.keep(arrival.index);
            for (picture.waiters.items) |key| context.arrived(key);
            picture.waiters.clearRetainingCapacity();
        }
        if (count < buffer.len) return;
    }
}

/// Makes sure that every tile of the picture in slot `index`, which is
/// ready, has its texels in `atlas`, and returns whether it does. A tile
/// that is not there goes to `target` as an upload. When the atlas has no
/// room for one, it gives back what the picture took and sets
/// `wants.is_starved`.
pub fn upload(store: *Store, gpa: Allocator, atlas: *Atlas, index: u32, target: *scene.Scene) Allocator.Error!bool {
    return try store.uploadLevel(gpa, atlas, index, 0, target) != null;
}

/// The level of the picture in slot `index`, which is ready, that a draw
/// `width` by `height` device pixels large samples, with its texels in
/// `atlas`, or null when the atlas has room for none of its levels. It is
/// the finest level no smaller than the draw on either side, and a coarser
/// one where that one has no room: one whose tiles are more than the
/// atlas's pages cannot fit, and one that `upload` finds no room for sets
/// `wants.is_starved`, so that the window makes room and paints again. Makes the
/// levels it needs the first time, and allocates nothing once they are
/// made.
///
/// `records` is the list the draw's records go to. When it is a segment's
/// and the picture is animated, the picture plays from now on, as the
/// store's own comment says, for as long as that segment draws it.
pub fn uploadFor(store: *Store, gpa: Allocator, atlas: *Atlas, index: u32, width: f32, height: f32, target: *scene.Scene, records: *const std.ArrayList(scene.Record)) Allocator.Error!?Level {
    const picture = &store.pictures.items[index];
    assert(picture.state == .ready);
    var wanted = levelFor(picture.width, picture.height, width, height);
    // A level whose tiles outnumber the pages never fits.
    while (wanted < max_mips) {
        const w, const h = levelSize(picture.width, picture.height, wanted);
        const columns, const rows = tileCountsOf(w, h);
        if (columns * rows <= scene.atlas_max_pages) break;
        wanted += 1;
    }
    var level_index = wanted;
    while (level_index <= max_mips) : (level_index += 1) {
        if (try store.uploadLevel(gpa, atlas, index, level_index, target)) |level| {
            if (picture.playback) |playback| try store.noteDrawn(gpa, index, playback, target, records);
            return level;
        }
        const w, const h = levelSize(picture.width, picture.height, level_index);
        if (w == 1 and h == 1) break;
    }
    return null;
}

/// The level a draw `width` by `height` device pixels large samples of a
/// picture `own_width` by `own_height` texels: the most halvings that keep
/// it no smaller than the draw on either side, so that a picture drawn at
/// half its size or larger samples its own texels.
pub fn levelFor(own_width: u32, own_height: u32, width: f32, height: f32) u8 {
    const across = @as(f32, @floatFromInt(own_width)) / @max(width, 1e-3);
    const down = @as(f32, @floatFromInt(own_height)) / @max(height, 1e-3);
    const shrink = @min(across, down);
    if (!(shrink >= 2)) return 0;
    return @intFromFloat(@min(@floor(std.math.log2(shrink)), max_mips));
}

/// The size of level `index` of a picture `width` by `height` texels: each
/// side halved, rounded up, once for each level, and never under one.
pub fn levelSize(width: u32, height: u32, index: u8) [2]u32 {
    var w = width;
    var h = height;
    for (0..index) |_| {
        w = @max((w + 1) / 2, 1);
        h = @max((h + 1) / 2, 1);
    }
    return .{ w, h };
}

/// Makes level `index` of the picture in slot `index` resident, as
/// `upload` makes its own texels, and returns it, or null when the atlas
/// has no room for it.
fn uploadLevel(store: *Store, gpa: Allocator, atlas: *Atlas, index: u32, level_index: u8, target: *scene.Scene) Allocator.Error!?Level {
    const picture = &store.pictures.items[index];
    if (level_index == 0) {
        if (!(picture.is_resident and picture.atlas_generation == atlas.generation)) {
            picture.is_resident = false;
            if (!try store.placeTiles(gpa, atlas, picture.width, picture.height, picture.pixels, picture.tiles, target)) return null;
            picture.is_resident = true;
            picture.atlas_generation = atlas.generation;
        }
        return .{ .index = 0, .width = picture.width, .height = picture.height, .tiles = picture.tiles };
    }
    const mip = try makeMip(gpa, picture, level_index);
    if (!(mip.is_resident and mip.atlas_generation == atlas.generation)) {
        mip.is_resident = false;
        if (!try store.placeTiles(gpa, atlas, mip.width, mip.height, mip.pixels, mip.tiles, target)) return null;
        mip.is_resident = true;
        mip.atlas_generation = atlas.generation;
    }
    return .{ .index = level_index, .width = mip.width, .height = mip.height, .tiles = mip.tiles };
}

/// Puts the tiles of `pixels`, a picture `width` by `height` texels, in
/// `atlas`, into `tiles`, and returns whether every one found room. When
/// one finds none, it gives back what the others took and sets
/// `wants.is_starved`.
fn placeTiles(store: *Store, gpa: Allocator, atlas: *Atlas, width: u32, height: u32, pixels: []const u8, tiles: []Atlas.ImageCell, target: *scene.Scene) Allocator.Error!bool {
    const columns, const rows = tileCountsOf(width, height);
    const stride = @as(usize, width) * 4;
    for (0..rows) |row| for (0..columns) |column| {
        const t = row * columns + column;
        const x = column * tile_size;
        const y = row * tile_size;
        const texels: Atlas.Texels = .{
            .width = @intCast(@min(tile_size, width - x)),
            .height = @intCast(@min(tile_size, height - y)),
            .stride = stride,
            .bytes = pixels[y * stride + x * 4 ..],
        };
        tiles[t] = try atlas.addImage(gpa, texels, target) orelse {
            for (tiles[0..t]) |placed| atlas.removeImage(placed);
            store.wants.is_starved = true;
            return false;
        };
    };
    return true;
}

/// Says that a paint drew the animated picture in slot `index`, which
/// `playback` plays, into `records`. When they are a segment's, `step`
/// looks there for where the picture shows, and the picture starts to play
/// unless it plays already or has ended.
fn noteDrawn(store: *Store, gpa: Allocator, index: u32, playback: *Playback, target: *const scene.Scene, records: *const std.ArrayList(scene.Record)) Allocator.Error!void {
    const segment = segmentOf(target, records) orelse return;
    if (std.mem.findScalar(u32, playback.segments.items, segment) == null) try playback.segments.append(gpa, segment);
    if (playback.due != null or playback.isEnded()) return;
    try store.playing.append(gpa, index);
    playback.due = target.animations.now.addDuration(playback.frames[playback.frame].duration);
}

/// The index of the segment of `target` whose records `records` are, or
/// null when they are some other list. A paint hands the picture's draw the
/// list it appends to and not the segment's index, so the list's address
/// says which segment it is a field of.
fn segmentOf(target: *const scene.Scene, records: *const std.ArrayList(scene.Record)) ?u32 {
    const segments = target.segments.items;
    const first = @intFromPtr(segments.ptr) + @offsetOf(scene.Segment, "records");
    const address = @intFromPtr(records);
    if (address < first or (address - first) % @sizeOf(scene.Segment) != 0) return null;
    const index = (address - first) / @sizeOf(scene.Segment);
    return if (index < segments.len) @intCast(index) else null;
}

/// When the first animated picture that plays moves on to its next frame,
/// on the window's clock, or null when none does after `now`. A picture
/// whose time came by `now` waits for the platform to take a frame, which
/// `step` moves it on at, and for nothing on the clock.
pub fn nextDue(store: *const Store, now: Io.Timestamp) ?Io.Timestamp {
    var first: ?Io.Timestamp = null;
    for (store.playing.items) |index| {
        const due = store.pictures.items[index].playback.?.due.?;
        if (due.nanoseconds <= now.nanoseconds) continue;
        if (first == null or due.nanoseconds < first.?.nanoseconds) first = due;
    }
    return first;
}

/// Whether `step` moved a picture on to a frame whose texels wait in
/// `target` for a draw, which is whether the window has a frame to draw
/// with nothing else changed.
pub fn hasMoved(store: *const Store, target: *const scene.Scene) bool {
    return store.is_moved and target.uploads.items.len != 0;
}

/// Moves each animated picture whose frame has shown for its time by `now`,
/// on the window's clock, on to its next frame, where a record that draws
/// it shows: writes the frame's texels over the last one's in `atlas`, as
/// uploads of `target`, and adds to the damage the parts of the window
/// that show the picture. The window calls this when the platform takes a
/// frame, and only while `playing` lists a picture.
///
/// A picture that no segment draws any more leaves `playing`, and so does
/// one that reached its last frame as often as its file says. One whose
/// records show nowhere stays on its frame and is looked at again at the
/// next frame. A window that works out no damage cannot tell where a
/// record shows, so there a picture moves on while any record draws it.
///
/// Allocates nothing once the scene's upload lists have held a frame of
/// each picture.
pub fn step(store: *Store, gpa: Allocator, atlas: *const Atlas, target: *scene.Scene, now: Io.Timestamp) Allocator.Error!void {
    if (target.uploads.items.len == 0) store.is_moved = false;
    var turn: usize = 0;
    while (turn < store.playing.items.len) {
        const picture = &store.pictures.items[store.playing.items[turn]];
        const playback = picture.playback.?;
        const due = playback.due.?;
        if (due.nanoseconds > now.nanoseconds) {
            turn += 1;
            continue;
        }
        switch (findShown(picture, playback, atlas, target)) {
            .unnamed => {
                playback.due = null;
                _ = store.playing.swapRemove(turn);
                continue;
            },
            .hidden => {
                turn += 1;
                continue;
            },
            .shown => {},
        }
        try reserveUploads(gpa, picture, atlas, target);
        const next = (playback.frame + 1) % @as(u32, @intCast(playback.frames.len));
        showFrame(picture, playback, next);
        replaceResident(picture, atlas, target);
        store.is_moved = true;
        if (next == playback.frames.len - 1) playback.played += 1;
        if (playback.isEnded()) {
            playback.due = null;
            _ = store.playing.swapRemove(turn);
            continue;
        }
        const duration = playback.frames[next].duration;
        const on_time = due.addDuration(duration);
        // A picture later than its frame's time goes on from now.
        playback.due = if (on_time.nanoseconds > now.nanoseconds) on_time else now.addDuration(duration);
        turn += 1;
    }
}

/// What `findShown` found of a picture.
const Showing = enum {
    /// No record of the segments that drew it draws it any more.
    unnamed,
    /// Records draw it, and none shows in the window.
    hidden,
    shown,
};

/// Looks through the segments that drew `picture` for the records that draw
/// it, adds to the damage of `target` where each shows, and forgets a
/// segment that holds none.
fn findShown(picture: *const Picture, playback: *Playback, atlas: *const Atlas, target: *scene.Scene) Showing {
    var showing: Showing = .unnamed;
    var listed: usize = 0;
    while (listed < playback.segments.items.len) {
        const segment = playback.segments.items[listed];
        var is_named = false;
        const records: []const scene.Record = if (segment < target.segments.items.len) target.segments.items[segment].records.items else &.{};
        for (records, 0..) |record, n| {
            if (record.kind != .image or !isOf(picture, atlas, record)) continue;
            is_named = true;
            if (!target.has_damage or segment >= target.drawn.items.len) {
                showing = .shown;
                break;
            }
            const rect = scene.shownRecord(target, segment, @intCast(n));
            if (!(rect.w > 0 and rect.h > 0)) continue;
            target.damageRect(rect);
            showing = .shown;
        }
        if (!is_named) {
            _ = playback.segments.swapRemove(listed);
            continue;
        }
        if (showing == .unnamed) showing = .hidden;
        listed += 1;
    }
    return showing;
}

/// Whether `record`, an image record, draws texels of `picture`: its source
/// lies in a cell that a level of the picture has in `atlas`.
fn isOf(picture: *const Picture, atlas: *const Atlas, record: scene.Record) bool {
    if (picture.is_resident and picture.atlas_generation == atlas.generation and holds(picture.tiles, record)) return true;
    for (picture.mips.items) |mip| {
        if (mip.is_resident and mip.atlas_generation == atlas.generation and holds(mip.tiles, record)) return true;
    }
    return false;
}

fn holds(tiles: []const Atlas.ImageCell, record: scene.Record) bool {
    const x: u32 = record.a[0];
    const y: u32 = record.a[1];
    const w: u32 = record.a[2];
    const h: u32 = record.a[3];
    for (tiles) |cell| {
        if (cell.page != record.page) continue;
        if (x >= cell.rect.x and y >= cell.rect.y and x + w <= @as(u32, cell.rect.x) + cell.rect.w and y + h <= @as(u32, cell.rect.y) + cell.rect.h) return true;
    }
    return false;
}

/// Makes `picture` hold frame `frame`: its own texels, and those of each of
/// its levels, of which it makes the ones this frame has not shown at yet
/// from the level before.
fn showFrame(picture: *Picture, playback: *Playback, frame: u32) void {
    playback.frame = frame;
    picture.pixels = playback.frames[frame].pixels;
    var from = picture.pixels;
    var from_width = picture.width;
    var from_height = picture.height;
    for (picture.mips.items, playback.levels.items) |*mip, level| {
        const pixels = level.of(frame);
        if (!level.is_made[frame]) {
            halve(from, from_width, from_height, pixels, mip.width, mip.height);
            level.is_made[frame] = true;
        }
        mip.pixels = pixels;
        from = pixels;
        from_width = mip.width;
        from_height = mip.height;
    }
}

/// Makes room in `target` for the uploads of every level of `picture` that
/// is in `atlas`.
fn reserveUploads(gpa: Allocator, picture: *const Picture, atlas: *const Atlas, target: *scene.Scene) Allocator.Error!void {
    var cells: usize = 0;
    var bytes: usize = 0;
    if (picture.is_resident and picture.atlas_generation == atlas.generation) {
        cells += picture.tiles.len;
        bytes += @as(usize, picture.width) * picture.height * 4;
    }
    for (picture.mips.items) |mip| {
        if (!(mip.is_resident and mip.atlas_generation == atlas.generation)) continue;
        cells += mip.tiles.len;
        bytes += @as(usize, mip.width) * mip.height * 4;
    }
    try target.uploads.ensureUnusedCapacity(gpa, cells);
    try target.upload_bytes.ensureUnusedCapacity(gpa, bytes);
}

/// Appends to `target` an upload of the texels `picture` holds now over
/// each cell that a level of it has in `atlas`. `reserveUploads` made the
/// room.
fn replaceResident(picture: *const Picture, atlas: *const Atlas, target: *scene.Scene) void {
    if (picture.is_resident and picture.atlas_generation == atlas.generation) replaceTiles(picture.width, picture.height, picture.pixels, picture.tiles, target);
    for (picture.mips.items) |mip| {
        if (mip.is_resident and mip.atlas_generation == atlas.generation) replaceTiles(mip.width, mip.height, mip.pixels, mip.tiles, target);
    }
}

/// Appends to `target` an upload of each tile of `pixels`, a picture
/// `width` by `height` texels, over its cell of `tiles`. The clear border
/// around each cell stays as the first upload left it.
fn replaceTiles(width: u32, height: u32, pixels: []const u8, tiles: []const Atlas.ImageCell, target: *scene.Scene) void {
    const columns, const rows = tileCountsOf(width, height);
    const stride = @as(usize, width) * 4;
    for (0..rows) |row| for (0..columns) |column| {
        const cell = tiles[row * columns + column];
        const from = pixels[row * tile_size * stride + column * tile_size * 4 ..];
        const row_bytes = @as(usize, cell.rect.w) * 4;
        const start = target.upload_bytes.items.len;
        const uploaded = target.upload_bytes.addManyAsSliceAssumeCapacity(row_bytes * cell.rect.h);
        if (row_bytes == stride) {
            @memcpy(uploaded, from[0..uploaded.len]);
        } else for (0..cell.rect.h) |y| {
            @memcpy(uploaded[y * row_bytes ..][0..row_bytes], from[y * stride ..][0..row_bytes]);
        }
        target.uploads.appendAssumeCapacity(.{ .format = .rgba8, .page = cell.page, .rect = cell.rect, .start = @intCast(start) });
    };
}

/// Level `index` of `picture`, past its own texels, made from the level
/// before it, and each before that, the first time it is asked for.
fn makeMip(gpa: Allocator, picture: *Picture, index: u8) Allocator.Error!*Mip {
    assert(index >= 1);
    try picture.mips.ensureTotalCapacity(gpa, index);
    while (picture.mips.items.len < index) {
        const n = picture.mips.items.len;
        const from_width, const from_height, const from = if (n == 0)
            .{ picture.width, picture.height, picture.pixels }
        else
            .{ picture.mips.items[n - 1].width, picture.mips.items[n - 1].height, picture.mips.items[n - 1].pixels };
        const width = @max((from_width + 1) / 2, 1);
        const height = @max((from_height + 1) / 2, 1);
        const columns, const rows = tileCountsOf(width, height);
        const tiles = try gpa.alloc(Atlas.ImageCell, @as(usize, columns) * rows);
        errdefer gpa.free(tiles);
        if (picture.playback) |playback| {
            // The level of every frame, of which this makes the frame that
            // shows, and `showFrame` each other one when it first shows.
            const level = try playback.addLevel(gpa, @as(usize, width) * height);
            const pixels = level.of(playback.frame);
            halve(from, from_width, from_height, pixels, width, height);
            level.is_made[playback.frame] = true;
            picture.mips.appendAssumeCapacity(.{ .width = width, .height = height, .pixels = pixels, .tiles = tiles, .is_borrowed = true });
            continue;
        }
        const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
        halve(from, from_width, from_height, pixels, width, height);
        picture.mips.appendAssumeCapacity(.{ .width = width, .height = height, .pixels = pixels, .tiles = tiles });
    }
    return &picture.mips.items[index - 1];
}

/// Writes into `to`, `width` by `height` texels, the level under `from`,
/// `from_width` by `from_height`: each texel the mean of the up to four
/// under it, with their alpha multiplied in, so that a clear texel lends a
/// neighbor no color, and then taken out again.
fn halve(from: []const u8, from_width: u32, from_height: u32, to: []u8, width: u32, height: u32) void {
    for (0..height) |y| for (0..width) |x| {
        var sum: @Vector(4, u32) = @splat(0);
        var count: u32 = 0;
        for (0..2) |dy| for (0..2) |dx| {
            const sx = x * 2 + dx;
            const sy = y * 2 + dy;
            if (sx >= from_width or sy >= from_height) continue;
            const texel = from[(sy * from_width + sx) * 4 ..][0..4];
            const alpha: u32 = texel[3];
            sum += @Vector(4, u32){ @as(u32, texel[0]) * alpha, @as(u32, texel[1]) * alpha, @as(u32, texel[2]) * alpha, alpha * 255 };
            count += 1;
        };
        const out = to[(y * width + x) * 4 ..][0..4];
        const alpha_sum = sum[3];
        if (alpha_sum == 0) {
            out.* = .{ 0, 0, 0, 0 };
            continue;
        }
        out.* = .{
            @intCast((sum[0] * 255 + alpha_sum / 2) / alpha_sum),
            @intCast((sum[1] * 255 + alpha_sum / 2) / alpha_sum),
            @intCast((sum[2] * 255 + alpha_sum / 2) / alpha_sum),
            @intCast((alpha_sum / 255 + count / 2) / count),
        };
    };
}

/// Frees the levels of `picture` past its own texels.
fn freeMips(gpa: Allocator, picture: *Picture) void {
    for (picture.mips.items) |*mip| mip.deinit(gpa);
    picture.mips.clearRetainingCapacity();
}

/// Gives back the room the picture in slot `index` has in `atlas`, if any.
fn evict(store: *Store, atlas: *Atlas, index: u32) void {
    const picture = &store.pictures.items[index];
    if (picture.is_resident and picture.atlas_generation == atlas.generation) {
        for (picture.tiles) |cell| atlas.removeImage(cell);
    }
    picture.is_resident = false;
    for (picture.mips.items) |*mip| {
        if (mip.is_resident and mip.atlas_generation == atlas.generation) {
            for (mip.tiles) |cell| atlas.removeImage(cell);
        }
        mip.is_resident = false;
    }
}

/// Returns a slot for a new picture, with room in `free` to give it back.
fn reserve(store: *Store, gpa: Allocator) Allocator.Error!u32 {
    try store.free.ensureTotalCapacity(gpa, store.pictures.items.len + 1);
    try store.retired.ensureTotalCapacity(gpa, store.pictures.items.len + 1);
    if (store.free.pop()) |index| {
        const picture = &store.pictures.items[index];
        gpa.free(picture.tiles);
        freeMips(gpa, picture);
        picture.* = .{ .generation = picture.generation, .state = .loading, .waiters = picture.waiters, .mips = picture.mips };
        return index;
    }
    try store.pictures.append(gpa, .{ .state = .loading });
    return @intCast(store.pictures.items.len - 1);
}

/// Gives back a slot that `reserve` returned and that has no picture yet.
fn release(store: *Store, slot: *Picture, index: u32) void {
    slot.state = .removed;
    slot.generation +%= 1;
    store.free.appendAssumeCapacity(index);
}

/// Gives the picture in `slot` what its load or decode ended with. A
/// picture with no memory for its tiles failed as one with no memory for
/// its pixels did.
fn settle(gpa: Allocator, slot: *Picture, result: LoadError!image.Image) void {
    const picture = result catch |err| {
        slot.state = .failed;
        slot.err = err;
        return;
    };
    finish(gpa, slot, picture) catch |err| {
        slot.state = .failed;
        slot.err = err;
    };
}

/// Makes `slot` hold `picture`, which it takes, and room for its tiles.
fn finish(gpa: Allocator, slot: *Picture, picture: image.Image) Allocator.Error!void {
    var owned = picture;
    errdefer owned.deinit(gpa);
    const columns = std.math.divCeil(u32, picture.width, tile_size) catch unreachable;
    const rows = std.math.divCeil(u32, picture.height, tile_size) catch unreachable;
    slot.tiles = try gpa.realloc(slot.tiles, @as(usize, columns) * rows);
    if (picture.animation) |animation| slot.playback = try Playback.create(gpa, animation);
    slot.width = picture.width;
    slot.height = picture.height;
    slot.pixels = picture.pixels;
    slot.state = .ready;
    slot.is_resident = false;
}

fn arrivalQueue(store: *Store) *Io.Queue(Arrival) {
    if (store.arrivals == null) store.arrivals = .init(&store.arrivals_buffer);
    return &store.arrivals.?;
}

fn readAndDecode(gpa: Allocator, io: Io, dir: Io.Dir, sub_path: []const u8) LoadError!image.Image {
    const bytes = try dir.readFileAlloc(io, sub_path, gpa, .limited(max_file_len));
    defer gpa.free(bytes);
    return image.decode(gpa, bytes);
}

/// The largest image file a load reads.
const max_file_len = 1 << 30;

/// A load's task: reads and decodes the file, hands the picture back, and
/// wakes the window.
fn loadFile(gpa: Allocator, io: Io, dir: Io.Dir, path: []u8, index: u32, generation: u32, arrivals: *Io.Queue(Arrival), wake: *Wake) Io.Cancelable!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "image load task" });
    defer zone.end();
    trace.setThreadName("image worker");
    defer gpa.free(path);
    const result = readAndDecode(gpa, io, dir, path);
    if (result) |_| {} else |err| if (err == error.Canceled) return error.Canceled;
    try handBack(gpa, io, .{ .index = index, .generation = generation, .result = result }, arrivals, wake);
}

/// A decode's task: decodes `bytes`, hands the picture back, and wakes the
/// window.
fn decodeFile(gpa: Allocator, io: Io, bytes: []const u8, index: u32, generation: u32, arrivals: *Io.Queue(Arrival), wake: *Wake) Io.Cancelable!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "image decode task" });
    defer zone.end();
    trace.setThreadName("image worker");
    try handBack(gpa, io, .{ .index = index, .generation = generation, .result = image.decode(gpa, bytes) }, arrivals, wake);
}

/// A decode's task for bytes that it frees once it has decoded them.
fn decodeOwned(gpa: Allocator, io: Io, bytes: []u8, index: u32, generation: u32, arrivals: *Io.Queue(Arrival), wake: *Wake) Io.Cancelable!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "image decode task" });
    defer zone.end();
    trace.setThreadName("image worker");
    const result = image.decode(gpa, bytes);
    gpa.free(bytes);
    try handBack(gpa, io, .{ .index = index, .generation = generation, .result = result }, arrivals, wake);
}

fn handBack(gpa: Allocator, io: Io, arrival: Arrival, arrivals: *Io.Queue(Arrival), wake: *Wake) Io.Cancelable!void {
    arrivals.putOne(io, arrival) catch |err| {
        var picture = arrival.result catch return error.Canceled;
        picture.deinit(gpa);
        return switch (err) {
            error.Canceled => error.Canceled,
            error.Closed => unreachable, // No one closes it.
        };
    };
    wake.post(io, token);
}
