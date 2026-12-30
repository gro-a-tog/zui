//! Tests of pictures that a body hands over under a key of its own, from
//! bytes it frees once `Ui.image` returns: the window decodes each key
//! once, keeps what views draw, and lets the rest go, the one drawn longest
//! ago first, once the keyed pictures take more than its budget.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const image = @import("../image.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const software = @import("../software/root.zig");
const TestBackend = @import("../testing.zig").Backend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const expectSamePicture = @import("../css/cascade/motion_examples.zig").expectSamePicture;
const WindowOf = @import("../Window.zig").Window;

/// A window that the software renderer draws.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

/// A window's wake queue whose loop is an event that a test waits on.
const Inbox = struct {
    wake: input.Wake = .init(notify),
    woken: Io.Event = .unset,

    fn notify(wake: *input.Wake, io: Io) void {
        const inbox: *Inbox = @fieldParentPtr("wake", wake);
        inbox.woken.set(io);
    }

    /// Waits for a post, and hands what was posted to `window`.
    fn deliver(inbox: *Inbox, window: anytype) !void {
        try inbox.woken.wait(testing.io);
        inbox.woken.reset();
        var buffer: [input.Wake.capacity]input.Wake.Token = undefined;
        try window.wake(inbox.wake.drain(testing.io, &buffer));
    }
};

/// The color of the picture of key `key`, which tells every row of a
/// list of 10,000 from the others.
fn colorOf(key: u64) [4]u8 {
    return .{ @truncate(key), @truncate(key >> 8), 0x80, 0xff };
}

/// A PNG of `side` by `side` texels in `color`, which is opaque, from `gpa`.
/// Its palette is that color, and its rows, one bit a texel and each bit
/// zero, are stored as they are, since compressing would take most of the
/// time of a test that makes a picture for each row of a list.
fn squarePng(gpa: Allocator, side: u32, color: [4]u8) Allocator.Error![]u8 {
    var png: Io.Writer.Allocating = .init(gpa);
    defer png.deinit();
    writeSquarePng(gpa, &png.writer, side, color) catch return error.OutOfMemory;
    return png.toOwnedSlice();
}

fn writeSquarePng(gpa: Allocator, png: *Io.Writer, side: u32, color: [4]u8) !void {
    var rows: Io.Writer.Allocating = .init(gpa);
    defer rows.deinit();
    var buffer: [4096]u8 = undefined;
    var stored: std.compress.flate.Compress.Raw = try .init(&rows.writer, &buffer, .zlib);
    // Each row starts with the byte of its filter, which is none.
    for (0..side) |_| try stored.writer.splatByteAll(0, 1 + (side + 7) / 8);
    try stored.finish();

    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], side, .big);
    std.mem.writeInt(u32, header[4..8], side, .big);
    // One bit a texel, which is its place in the palette.
    header[8..].* = .{ 1, 3, 0, 0, 0 };
    try png.writeAll("\x89PNG\r\n\x1a\n");
    try writeChunk(png, "IHDR", &header);
    try writeChunk(png, "PLTE", color[0..3]);
    try writeChunk(png, "IDAT", rows.written());
    try writeChunk(png, "IEND", "");
}

/// Writes a chunk of a PNG: its length, its name, its bytes and the CRC of
/// the name and the bytes.
fn writeChunk(png: *Io.Writer, name: *const [4]u8, bytes: []const u8) Io.Writer.Error!void {
    var crc: std.hash.Crc32 = .init();
    crc.update(name);
    crc.update(bytes);
    try png.writeInt(u32, @intCast(bytes.len), .big);
    try png.writeAll(name);
    try png.writeAll(bytes);
    try png.writeInt(u32, crc.final(), .big);
}

/// Hands `bytes` to `image` under `key` in a box `side` pixels square, then
/// clears and frees them, as a body does with bytes it read for the call.
fn showFreed(ui: *Ui, gpa: Allocator, key: u64, bytes: []u8, side: f32, look: image.Look) image.Shown {
    defer {
        @memset(bytes, 0);
        gpa.free(bytes);
    }
    return ui.image(.{ .keyed = .{ .key = .index(key), .bytes = bytes } }, .{ .width = .{ .fixed = side }, .height = .{ .fixed = side } }, look);
}

/// What a `Shelf` shows and what it saw.
const Shelf = struct {
    /// Allocates the bytes the body hands over, apart from the window's
    /// allocator, so that a test can count the window's alone.
    gpa: Allocator,
    /// The key of each picture, one under the other.
    keys: []const u64 = &.{},
    /// The texels on a side of each picture.
    side: u32 = 4,
    /// Whether the body hands over bytes that are no picture.
    is_garbage: bool = false,
    /// Whether the body shows each picture's first frame still.
    is_still: bool = false,
    /// What `image` returned for each key, in order.
    shown: [8]image.Shown = @splat(.failed),
    runs: u32 = 0,
};

/// A column of the pictures `Shelf.keys` names, each from bytes the body
/// makes for the call and frees after it.
const Shelved = struct {
    pub const Props = struct { shelf: *Shelf };

    pub fn render(_: *Shelved, ui: *Ui, props: Props) !void {
        const shelf = props.shelf;
        shelf.runs += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for (shelf.keys, 0..) |key, i| {
            const bytes = if (shelf.is_garbage)
                try shelf.gpa.dupe(u8, "not a picture\n")
            else if (shelf.is_still)
                try shelf.gpa.dupe(u8, striped_gif)
            else
                try squarePng(shelf.gpa, shelf.side, colorOf(key));
            shelf.shown[i] = showFreed(ui, shelf.gpa, key, bytes, @floatFromInt(shelf.side), .{ .is_still = shelf.is_still });
        }
    }
};

/// An animated GIF of 3 by 2 texels and two frames.
const striped_gif = "\x47\x49\x46\x38\x39\x61\x03\x00\x02\x00\xf2\x05\x00\x00\x00\x00\xff\x00\x00\x00" ++
    "\xff\x00\xff\xff\x00\x00\x00\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x21\xff\x0b" ++
    "\x4e\x45\x54\x53\x43\x41\x50\x45\x32\x2e\x30\x03\x01\x00\x00\x00\x21\xf9\x04\x00" ++
    "\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x03\x00\x02\x00\x00\x03\x04\x18\x42\x05\x93" ++
    "\x00\x21\xf9\x04\x00\x0a\x00\x00\x00\x2c\x00\x00\x00\x00\x03\x00\x02\x00\x80\x00" ++
    "\x00\x00\xff\xff\xff\x02\x03\x44\x6c\x05\x00\x3b";

/// The image records the window's scene draws.
fn countImageRecords(window: anytype) usize {
    const drawn = &window.core.scene;
    var count: usize = 0;
    for (drawn.items.items) |item| {
        for (drawn.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            if (record.kind == .image) count += 1;
        }
    }
    return count;
}

/// The one image record the window's scene draws.
fn onlyImageRecord(window: anytype) !scene.Record {
    const drawn = &window.core.scene;
    var found: ?scene.Record = null;
    for (drawn.items.items) |item| {
        for (drawn.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            if (record.kind != .image) continue;
            if (found != null) return error.TestUnexpectedResult;
            found = record;
        }
    }
    return found orelse error.TestUnexpectedResult;
}

fn isKept(window: anytype, key: u64) bool {
    return window.core.scene.images.findKeyed(.index(key)) != null;
}

test "a body hands a picture over under its key, from bytes it frees, and the window decodes the key once" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{ 7, 7 } };
    var window: TestWindow = try .init(gpa, testing.io, Shelved, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.shown[0..2].*);
    try testing.expectEqual(1, window.core.scene.images.pictures.items.len);
    try testing.expectEqual(2, countImageRecords(&window));

    shelf.is_garbage = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.shown[0..2].*);
    try testing.expectEqual(1, window.core.scene.images.pictures.items.len);

    shelf.keys = &.{8};
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.failed, shelf.shown[0]);
}

test "with a wake queue, the window decodes a copy of the bytes off the frame, and the body frees its own" {
    const gpa = testing.allocator;
    var inbox: Inbox = .{};
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{ 1, 2 } };
    var window: TestWindow = try .init(gpa, testing.io, Shelved, .{ .shelf = &shelf }, .{ .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .loading, .loading }, shelf.shown[0..2].*);
    while (!isReady(&window, 1) or !isReady(&window, 2)) try inbox.deliver(&window);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.shown[0..2].*);
    try testing.expectEqual(2, shelf.runs);
    try testing.expectEqual(2, countImageRecords(&window));
}

fn isReady(window: anytype, key: u64) bool {
    const store = &window.core.scene.images;
    const index = store.findKeyed(.index(key)) orelse return false;
    return store.at(index).state != .loading;
}

test "the pictures no view draws go once they take more than the budget, the one named longest ago first" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa };
    var window: TestWindow = try .init(gpa, testing.io, Shelved, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    // Each picture of 4 by 4 texels takes 64 bytes.
    try window.setImageBudget(3 * 64);
    for ([_]u64{ 1, 2, 3 }) |key| {
        shelf.keys = &.{key};
        window.invalidate();
        try window.frame();
    }
    for ([_]u64{ 1, 2, 3 }) |key| try testing.expect(isKept(&window, key));

    shelf.keys = &.{4};
    window.invalidate();
    try window.frame();
    try testing.expect(!isKept(&window, 1));
    for ([_]u64{ 2, 3, 4 }) |key| try testing.expect(isKept(&window, key));
    try testing.expectEqual(3 * 64, window.core.scene.images.keyed_bytes);

    shelf.keys = &.{2};
    window.invalidate();
    try window.frame();
    shelf.keys = &.{5};
    window.invalidate();
    try window.frame();
    try testing.expect(!isKept(&window, 3));
    for ([_]u64{ 2, 4, 5 }) |key| try testing.expect(isKept(&window, key));

    try testing.expectEqual(4, window.core.scene.images.pictures.items.len);
}

test "a picture a view draws stays whatever the budget, and setImageBudget lets the others go at once" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{ 1, 2 } };
    var window: TestWindow = try .init(gpa, testing.io, Shelved, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.setImageBudget(0);
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.shown[0..2].*);
    try testing.expect(isKept(&window, 1) and isKept(&window, 2));
    try testing.expectEqual(2, countImageRecords(&window));

    // No decode ended, so the first stays until the budget is set again.
    shelf.keys = &.{2};
    window.invalidate();
    try window.frame();
    try testing.expect(isKept(&window, 1));
    try window.setImageBudget(0);
    try testing.expect(!isKept(&window, 1));
    try testing.expect(isKept(&window, 2));
    try testing.expectEqual(64, window.core.scene.images.keyed_bytes);

    shelf.keys = &.{ 1, 2 };
    window.invalidate();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.shown[0..2].*);
    try testing.expectEqual(2, countImageRecords(&window));
}

test "an animated picture shown still stays while a view draws its first frame" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{1}, .is_still = true };
    var window: TestWindow = try .init(gpa, testing.io, Shelved, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.setImageBudget(0);
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shelf.shown[0]);
    try window.setImageBudget(0);
    try testing.expect(isKept(&window, 1));
    try testing.expectEqual(1, countImageRecords(&window));

    shelf.keys = &.{};
    window.invalidate();
    try window.frame();
    try window.setImageBudget(0);
    try testing.expect(!isKept(&window, 1));
    try testing.expectEqual(0, window.core.scene.images.keyed_bytes);
}

test "the atlas gives back the room of keyed pictures that no view draws, under a budget that keeps them" {
    const gpa = testing.allocator;
    var inbox: Inbox = .{};
    var shelf: Shelf = .{ .gpa = gpa, .side = 1100 };
    var window: TestWindow = try .init(gpa, testing.io, Shelved, .{ .shelf = &shelf }, .{ .size = .{ .w = 1200, .h = 1200 }, .wake = &inbox.wake });
    defer window.deinit();
    // Each takes one of the atlas's four pages, and the budget keeps all six.
    for (0..6) |key| {
        const keys = [_]u64{key};
        shelf.keys = &keys;
        window.invalidate();
        try window.frame();
        while (!isReady(&window, key)) try inbox.deliver(&window);
        try window.frame();
        try testing.expectEqual(image.Shown.shown, shelf.shown[0]);
        try testing.expectEqual([2]u16{ 1100, 1100 }, (try onlyImageRecord(&window)).a[2..4].*);
    }
    for (0..6) |key| try testing.expect(isKept(&window, key));
}

test "a warm frame that names the same keyed pictures allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var shelf: Shelf = .{ .gpa = testing.allocator, .keys = &.{ 1, 2, 3 } };
    var window: TestWindow = try .init(failing.allocator(), testing.io, Shelved, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.setImageBudget(0);
    try window.frame();
    for (0..3) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(3, countImageRecords(&window));
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

/// The rows of `Feed`'s list, each 20 pixels tall with a picture of 16 by
/// 16 texels at its left.
const feed_rows = 10_000;
const row_height = 20;
const picture_side = 16;

/// What a `Feed` shows and what its rows saw.
const FeedState = struct {
    gpa: Allocator,
    /// How many times each of the first rows handed its bytes over.
    handed: [8]u32 = @splat(0),
    failed: u32 = 0,
};

/// A virtual list of `feed_rows` rows, each a view of its own.
const Feed = struct {
    pub const Props = struct { state: *FeedState };

    pub fn render(_: *Feed, ui: *Ui, props: Props) !void {
        const list = ui.scrollList(.named("feed"), .{ .count = feed_rows, .row_height = row_height, .overscan = 2 });
        defer ui.close(list.node);
        for (list.first..list.end) |i| {
            _ = ui.mount(FeedRow, .{ .state = props.state, .row = @intCast(i) }, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = row_height } });
        }
    }
};

/// A row: its own picture, from bytes the body makes for the call and
/// frees after it, as a chat's row does with a thumbnail it read.
const FeedRow = struct {
    pub const Props = struct { state: *FeedState, row: u32 };

    pub fn render(_: *FeedRow, ui: *Ui, props: Props) !void {
        const state = props.state;
        if (props.row < state.handed.len) state.handed[props.row] += 1;
        const bytes = try squarePng(state.gpa, picture_side, colorOf(props.row));
        if (showFreed(ui, state.gpa, props.row, bytes, picture_side, .{}) == .failed) state.failed += 1;
    }
};

fn pixelAt(renderer: *const software.Renderer, x: usize, y: usize) [4]u8 {
    return renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4].*;
}

/// Runs frames, and hands the window each picture that a decode handed
/// back, until no keyed picture decodes and the window draws nothing more.
fn settle(window: *DrawnWindow, inbox: *Inbox) !void {
    try window.frame();
    while (isDecoding(&window.core.scene.images)) {
        try inbox.deliver(window);
        try window.frame();
    }
    while (window.needsFrame()) try window.frame();
}

fn isDecoding(store: *const image.Store) bool {
    for (store.by_key.values()) |kept| {
        if (store.pictures.items[kept.index].state == .loading) return true;
    }
    return false;
}

/// Expects the picture of each row whole in the window, at its own color,
/// with the list scrolled `offset` pixels down.
fn expectRowsDrawn(window: *const DrawnWindow, offset: u32, height: u32) !void {
    const first = std.math.divCeil(u32, offset, row_height) catch unreachable;
    var row = first;
    while (row * row_height + picture_side <= offset + height) : (row += 1) {
        const y = row * row_height - offset + picture_side / 2;
        try testing.expectEqual(colorOf(row), pixelAt(&window.renderer, picture_side / 2, y));
    }
}

/// How many bytes the pictures of `store` hold, as `image.Store.heldBytes`
/// counts each.
fn heldBytes(store: *const image.Store) usize {
    var bytes: usize = 0;
    for (store.pictures.items) |*picture| bytes += image.Store.heldBytes(picture);
    return bytes;
}

test "a list of 10,000 rows, each with a picture the body hands over and frees, holds pictures that do not grow with the rows" {
    const gpa = testing.allocator;
    var inbox: Inbox = .{};
    var state: FeedState = .{ .gpa = gpa };
    const width = 16;
    const height = 100;
    var window: DrawnWindow = try .init(gpa, testing.io, Feed, .{ .state = &state }, .{
        .size = .{ .w = width, .h = height },
        .background = .rgb(0xffffff),
        .wake = &inbox.wake,
    });
    defer window.deinit();
    // Four pictures past those the list declares.
    const budget = 4 * picture_side * picture_side * 4;
    try window.setImageBudget(budget);
    try settle(&window, &inbox);
    try expectRowsDrawn(&window, 0, height);

    const store = &window.core.scene.images;
    const last_offset = feed_rows * row_height - height;
    // The list declares at most 16 rows: five that show, one past each
    // edge and its overscan of two, and the rows a scroll cut in half.
    const declared = 16;
    const picture_bytes = picture_side * picture_side * 4;
    var offset: u32 = 0;
    var step: u32 = 0;
    while (offset < last_offset) : (step += 1) {
        try window.dispatch(.{ .scroll = .{ .position = .{ .x = width / 2, .y = height / 2 }, .delta = .{ .y = height } } });
        offset = @min(offset + height, last_offset);
        try settle(&window, &inbox);
        try expectRowsDrawn(&window, offset, height);
        // The declared rows' pictures and what fits in the budget past them, with no
        // file bytes, since each decode freed its copy.
        try testing.expect(store.by_key.count() <= declared + 4);
        try testing.expect(store.pictures.items.len <= declared + 4);
        try testing.expect(heldBytes(store) <= budget + declared * picture_bytes);
    }
    try testing.expectEqual(0, state.failed);
    try testing.expect(step > 1000);
    try testing.expect(!isKept(&window, 0));

    const handed = state.handed[0];
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = width / 2, .y = height / 2 }, .delta = .{ .y = -1e9 } } });
    try settle(&window, &inbox);
    try expectRowsDrawn(&window, 0, height);
    try testing.expect(state.handed[0] > handed);
    try testing.expect(isKept(&window, 0));
}

/// Two shelves, each in a view of its own, which run again at each `turn`.
const Pair = struct {
    pub const Props = struct { shelves: *[2]Shelf, turn: *const u32 };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for (props.shelves) |*shelf| _ = ui.mount(Turned, .{ .shelf = shelf, .turn = props.turn.* }, .{ .height = .{ .fixed = 20 } });
    }

    const Turned = struct {
        pub const Props = struct { shelf: *Shelf, turn: u32 };

        pub fn render(_: *Turned, ui: *Ui, props: Turned.Props) !void {
            var shelved: Shelved = .{};
            try shelved.render(ui, .{ .shelf = props.shelf });
        }
    };
};

test "a keyed picture that takes the room of one the budget let go shows in a frame that draws its damage alone" {
    const gpa = testing.allocator;
    var shelves: [2]Shelf = .{ .{ .gpa = gpa, .keys = &.{0x40} }, .{ .gpa = gpa, .keys = &.{0x80} } };
    var turn: u32 = 0;
    var window: TestWindow = try .init(gpa, testing.io, Pair, .{ .shelves = &shelves, .turn = &turn }, .{ .size = .{ .w = 40, .h = 40 }, .has_damage = true });
    defer window.deinit();
    try window.setImageBudget(0);
    var partial: software.Renderer = try .init(gpa, testing.io, .headless, window.core.scene.pixelSize());
    defer partial.deinit();
    var whole: software.Renderer = try .init(gpa, testing.io, .headless, window.core.scene.pixelSize());
    defer whole.deinit();
    for ([_][]const u64{ &.{0x80}, &.{0xc0}, &.{0x20} }) |keys| {
        shelves[1].keys = keys;
        turn += 1;
        window.invalidate();
        try expectSamePicture(&window, &partial, &whole);
    }
}
