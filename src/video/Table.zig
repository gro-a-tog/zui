//! The players a window shows, which its scene holds as `videos`.
//!
//! A body shows a player with `Ui.video`, which gives it an entry here the
//! first time. The element's record in the scene names the entry by its
//! index, and a renderer reads the player's picture through it. When the
//! platform takes a frame, the window calls `step`, which shows each
//! playing video's next picture where a record of it shows in the window,
//! and adds that part of the window to the damage. No body runs for it,
//! and a video whose records show nowhere is left as it is: its clock
//! falls behind, its queue stays full, and its decoder sleeps.
//!
//! An entry also has a slot of the window's `image.Store`, which stands
//! for the video in the element's decor where a picture's slot stands for
//! a picture. The slot holds no picture and never becomes ready, so the
//! picture's paint draws nothing for it, and what reads a decor's picture,
//! such as the sheet that sizes a replaced element, finds the video's size
//! there.
//!
//! The table follows `image.Store` beside it, and its lists
//! std/array_list.zig: `.empty`, and the allocator on each call that needs
//! one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const image = @import("../image.zig");
const scene = @import("../scene.zig");
const Wake = @import("../input/Wake.zig");
const Player = @import("Player.zig");
const Table = @This();

entries: std.ArrayList(Entry) = .empty,
/// Whether the last `step` showed a new picture, which is whether the
/// window has a frame to draw with nothing else changed.
has_moved: bool = false,
/// Whether a player of the table played at the end of the last `step`,
/// shown or not, which keeps the screen awake while it holds, as
/// `windowing.followVideos` reads it.
is_playing: bool = false,

pub const empty: Table = .{};

/// What a decoding task posts to wake the window's loop for a picture that
/// the window waited for. It names no view, so no body runs for it.
pub const token: Wake.Token = @fromBackingInt(0x766964656f);

pub const Entry = struct {
    /// Null once its player was destroyed. The entry then waits for
    /// another player.
    player: ?*Player,
    /// The slot of `image.Store` that stands for it in a decor.
    slot: u32,
    /// Changes with each player the entry takes, so that a renderer knows
    /// a texture it made for the player before.
    generation: u32 = 0,
    /// The records that paint made for it.
    places: std.ArrayList(Place) = .empty,
};

/// A record of a segment that draws a video.
pub const Place = struct {
    segment: u32,
    record: u32,
};

/// Forgets every player. The players are the app's, and stay.
pub fn deinit(table: *Table, gpa: Allocator) void {
    for (table.entries.items) |*entry| {
        if (entry.player) |player| player.attachment = null;
        entry.places.deinit(gpa);
    }
    table.entries.deinit(gpa);
    table.* = undefined;
}

/// Gives `player` an entry and returns its index. `store` is the window's,
/// in which the entry takes a slot.
pub fn attach(table: *Table, gpa: Allocator, store: *image.Store, player: *Player) Allocator.Error!u32 {
    const width, const height = player.size();
    const index: u32 = for (table.entries.items, 0..) |*entry, index| {
        if (entry.player == null) break @intCast(index);
    } else index: {
        if (table.entries.items.len == scene.Record.max_videos) return error.OutOfMemory;
        try table.entries.ensureUnusedCapacity(gpa, 1);
        // A picture with no texels, which takes the slot, and which the
        // store never draws once it counts as failed.
        const handle = try store.add(gpa, .{ .width = 0, .height = 0, .pixels = &.{} });
        const slot = store.find(handle).?;
        store.at(slot).state = .failed;
        table.entries.appendAssumeCapacity(.{ .player = null, .slot = slot });
        break :index @intCast(table.entries.items.len - 1);
    };
    const entry = &table.entries.items[index];
    entry.player = player;
    entry.generation +%= 1;
    entry.places.clearRetainingCapacity();
    const slot = store.at(entry.slot);
    slot.width = width;
    slot.height = height;
    player.attachment = .{ .table = table, .index = index };
    return index;
}

/// Takes `player` out of the table. Its records draw nothing from then on.
pub fn detach(table: *Table, player: *Player) void {
    const attachment = player.attachment orelse return;
    std.lang.assert(attachment.table == table);
    table.entries.items[attachment.index].player = null;
    player.attachment = null;
}

/// The entry whose slot in `image.Store` is `slot`, or null when the slot
/// is a picture's.
pub fn find(table: *const Table, slot: u32) ?u32 {
    for (table.entries.items, 0..) |entry, index| {
        if (entry.slot == slot and entry.player != null) return @intCast(index);
    }
    return null;
}

/// The player of entry `index`, or null when it is gone.
pub fn playerAt(table: *const Table, index: u32) ?*Player {
    if (index >= table.entries.items.len) return null;
    return table.entries.items[index].player;
}

/// Says that record `record` of segment `segment` draws entry `index`.
pub fn noteDrawn(table: *Table, gpa: Allocator, index: u32, segment: u32, record: u32) Allocator.Error!void {
    const places = &table.entries.items[index].places;
    for (places.items) |place| {
        if (place.segment == segment and place.record == record) return;
    }
    try places.append(gpa, .{ .segment = segment, .record = record });
}

/// When the first playing video has a picture to show, on the window's
/// clock, or null when none has after `now`.
pub fn nextDue(table: *const Table, now: Io.Timestamp) ?Io.Timestamp {
    var first: ?Io.Timestamp = null;
    for (table.entries.items) |entry| {
        const player = entry.player orelse continue;
        const due = player.nextDue(now) orelse continue;
        if (first == null or due.nanoseconds < first.?.nanoseconds) first = due;
    }
    return first;
}

/// Shows, for each video that plays or waits for its picture, the picture
/// whose time has come at `now` on the window's clock, where a record of
/// the video shows in `target`, and adds to the damage the parts of the
/// window that show it. The window calls this when the platform takes a
/// frame, and only while the table has an entry.
///
/// A window that works out no damage cannot tell where a record shows, so
/// there a video moves on while any record draws it. A file with only
/// sound has no record, and plays while it is in the table.
///
/// Allocates nothing.
pub fn step(table: *Table, target: *scene.Scene, now: Io.Timestamp) void {
    table.has_moved = false;
    table.is_playing = false;
    for (table.entries.items, 0..) |*entry, index| {
        const player = entry.player orelse continue;
        // After its own step, which may end it.
        defer table.is_playing = table.is_playing or player.state == .playing;
        if (!player.isActive()) continue;
        if (player.hasPicture() and !findShown(entry, @intCast(index), target, false)) continue;
        if (!player.step(now)) continue;
        _ = findShown(entry, @intCast(index), target, true);
        table.has_moved = true;
    }
}

/// Whether a record of `entry`, which is entry `index`, shows in the
/// window. Forgets the places that no longer hold a record of it, and with
/// `damages` adds to the damage where each shows.
fn findShown(entry: *Entry, index: u32, target: *scene.Scene, damages: bool) bool {
    var shows = false;
    var listed: usize = 0;
    while (listed < entry.places.items.len) {
        const place = entry.places.items[listed];
        const records: []const scene.Record = if (place.segment < target.segments.items.len) target.segments.items[place.segment].records.items else &.{};
        if (place.record >= records.len or records[place.record].videoIndex() != index) {
            _ = entry.places.swapRemove(listed);
            continue;
        }
        listed += 1;
        if (!target.has_damage or place.segment >= target.drawn.items.len) {
            shows = true;
            continue;
        }
        const rect = scene.shownRecord(target, place.segment, place.record);
        if (!(rect.w > 0 and rect.h > 0)) continue;
        if (damages) target.damageRect(rect);
        shows = true;
    }
    return shows;
}
