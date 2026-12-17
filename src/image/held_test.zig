//! Tests of a keyed picture that a body names with no bytes, as a program
//! does once it let go of the bytes of a picture that the window may still
//! hold: the window shows the picture it holds under the key, and says
//! `.missing`, and keeps nothing of the key, when it holds none.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const image = @import("../image.zig");
const input = @import("../input.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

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

/// A PNG of 4 by 4 texels in a color of `key`'s, from `gpa`, which takes
/// 64 bytes once decoded.
fn squarePng(gpa: Allocator, key: u64) ![]u8 {
    var pixels: [4 * 4 * 4]u8 = undefined;
    for (0..16) |texel| pixels[texel * 4 ..][0..4].* = .{ @truncate(key), 0x40, 0x80, 0xff };
    return image.encodePng(gpa, 4, 4, &pixels);
}

/// What a `Gallery` names and what it was told.
const Shelf = struct {
    /// Allocates the bytes the body hands over, apart from the window's
    /// allocator, so that a test can count the window's alone.
    gpa: Allocator,
    /// The keys it names, one under the other.
    keys: []const u64 = &.{},
    /// Whether it hands each key's bytes over, or names the key alone.
    has_bytes: bool = true,
    /// What `image` returned for each key in the last render, and in the
    /// last event pass.
    rendered: [4]image.Shown = @splat(.failed),
    handled: [4]image.Shown = @splat(.failed),
    runs: u32 = 0,
};

/// A column of the pictures `Shelf.keys` names, in an element a click
/// reaches, each with bytes the body makes for the call and frees after
/// it, or with none.
const Gallery = struct {
    pub const Props = struct { shelf: *Shelf };

    pub fn render(_: *Gallery, ui: *Ui, props: Props) !void {
        const shelf = props.shelf;
        shelf.runs += 1;
        const column = ui.open(.{ .id = .named("gallery"), .width = .fill, .height = .fill, .clickable = true });
        defer ui.close(column);
        const answers = if (ui.mode == .render) &shelf.rendered else &shelf.handled;
        for (shelf.keys, answers[0..shelf.keys.len]) |key, *shown| {
            const bytes = if (shelf.has_bytes) try squarePng(shelf.gpa, key) else null;
            defer if (bytes) |owned| shelf.gpa.free(owned);
            shown.* = ui.image(.{ .keyed = .{ .key = .index(key), .bytes = bytes } }, .{ .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 } }, .{});
        }
    }
};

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

fn isHeld(window: anytype, key: u64) bool {
    return window.core.scene.images.findKeyed(.index(key)) != null;
}

fn isReady(window: anytype, key: u64) bool {
    const store = &window.core.scene.images;
    const index = store.findKeyed(.index(key)) orelse return false;
    return store.at(index).state != .loading;
}

test "a key the window holds a picture for, named with no bytes, shows the picture" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{ 1, 2 } };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.rendered[0..2].*);

    shelf.has_bytes = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .shown }, shelf.rendered[0..2].*);
    try testing.expectEqual(2, window.core.scene.images.pictures.items.len);
    try testing.expectEqual(2, countImageRecords(&window));
}

test "a key the window holds nothing for, named with no bytes, is missing, and the window keeps nothing of it" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{1}, .has_bytes = false };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(image.Shown.missing, shelf.rendered[0]);
    try testing.expect(!isHeld(&window, 1));
    try testing.expectEqual(0, window.core.scene.images.pictures.items.len);
    try testing.expectEqual(0, countImageRecords(&window));

    // Its bytes, handed over next, decode as a first call's do.
    shelf.has_bytes = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shelf.rendered[0]);
    try testing.expectEqual(1, countImageRecords(&window));
}

test "a key whose picture still decodes, named with no bytes, loads, and its view runs again when the picture arrives" {
    const gpa = testing.allocator;
    var inbox: Inbox = .{};
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{1} };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .shelf = &shelf }, .{ .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(image.Shown.loading, shelf.rendered[0]);

    shelf.has_bytes = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.loading, shelf.rendered[0]);
    const runs = shelf.runs;
    while (!isReady(&window, 1)) try inbox.deliver(&window);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(runs + 1, shelf.runs);
    try testing.expectEqual(image.Shown.shown, shelf.rendered[0]);
    try testing.expectEqual(1, countImageRecords(&window));
}

test "a key named with no bytes counts as named, so the budget lets go of one named longer ago" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    // Each picture takes 64 bytes, and three fit.
    try window.setImageBudget(3 * 64);
    for ([_]u64{ 1, 2, 3 }) |key| {
        shelf.keys = &.{key};
        window.invalidate();
        try window.frame();
    }
    shelf.keys = &.{1};
    shelf.has_bytes = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shelf.rendered[0]);

    // A fourth takes the window over, and the second goes, since the first
    // was named since.
    shelf.keys = &.{4};
    shelf.has_bytes = true;
    window.invalidate();
    try window.frame();
    try testing.expect(!isHeld(&window, 2));
    for ([_]u64{ 1, 3, 4 }) |key| try testing.expect(isHeld(&window, key));
}

test "an event pass that names a key with no bytes says what the render says" {
    const gpa = testing.allocator;
    var shelf: Shelf = .{ .gpa = gpa, .keys = &.{1} };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.frame();
    shelf.keys = &.{ 1, 2 };
    shelf.has_bytes = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual([2]image.Shown{ .shown, .missing }, shelf.rendered[0..2].*);

    const at: @import("../geometry.zig").Point = .{ .x = 20, .y = 20 };
    try window.dispatch(.{ .pointer_move = at });
    try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
    try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } });
    try testing.expectEqual([2]image.Shown{ .shown, .missing }, shelf.handled[0..2].*);
    try testing.expect(!isHeld(&window, 2));
}

test "a warm frame that names held keys with no bytes allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var shelf: Shelf = .{ .gpa = testing.allocator, .keys = &.{ 1, 2, 3 } };
    var window: TestWindow = try .init(failing.allocator(), testing.io, Gallery, .{ .shelf = &shelf }, .{});
    defer window.deinit();
    try window.frame();
    shelf.has_bytes = false;
    window.invalidate();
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
