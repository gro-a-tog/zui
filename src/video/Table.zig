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
//! An entry's video may also have clocks: texts of the controls that say
//! where the video is, in whole seconds. When the video reaches another
//! second, `video.controls.tickClocks` writes the text anew in its view's
//! tape and lays the view out again, and no body runs for it either. The
//! window also wakes for the next second of a clock, which a file with
//! only sound has no picture to wake it for.
//!
//! The table follows `image.Store` beside it, and its lists
//! std/array_list.zig: `.empty`, and the allocator on each call that needs
//! one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const image = @import("../image.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const Wake = @import("../input/Wake.zig");
const Player = @import("Player.zig");
const Table = @This();

entries: std.ArrayList(Entry) = .empty,
/// The texts that say where a video is, which `video.controls.tickClocks`
/// writes anew with no body.
clocks: std.ArrayList(Clock) = .empty,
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

/// A text of a view's tape that says where the video of an entry is, in
/// whole seconds, as the body that declared it wrote it or as
/// `video.controls.tickClocks` wrote it since.
pub const Clock = struct {
    /// The entry of the video.
    entry: u32,
    /// The view by its row and its key, and its `renders` when its body
    /// declared the text, which name the tape the text is in until the
    /// view renders again.
    view: u32,
    view_key: Tape.Key,
    renders: u32,
    /// The text, by its index among the tape's texts.
    text: u32,
    /// The whole second the text says, and whether it says the hours.
    second: i64,
    has_hours: bool,
    /// Where the video was when the body declared the text, the time on
    /// the window's clock then, and the video's rate: the seek bar's
    /// motion runs from there at that rate, and a clock that a loop, a
    /// stall or the sound set elsewhere leaves it behind.
    from: Io.Duration,
    since: Io.Timestamp,
    rate: f32,
};

/// Forgets every player. The players are the app's, and stay.
pub fn deinit(table: *Table, gpa: Allocator) void {
    for (table.entries.items) |*entry| {
        if (entry.player) |player| player.attachment = null;
        entry.places.deinit(gpa);
    }
    table.entries.deinit(gpa);
    table.clocks.deinit(gpa);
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

/// Keeps `clock` in place of one that names the same text of the same
/// view, and forgets the clocks that an earlier render of the view
/// declared. A body declares each clock in each render, so a render that
/// declares the same clocks keeps the list as long as it was, and
/// allocates nothing.
pub fn noteClock(table: *Table, gpa: Allocator, clock: Clock) Allocator.Error!void {
    var at: usize = 0;
    while (at < table.clocks.items.len) {
        const kept = table.clocks.items[at];
        if (kept.view_key == clock.view_key and (kept.renders != clock.renders or kept.text == clock.text)) {
            _ = table.clocks.swapRemove(at);
            continue;
        }
        at += 1;
    }
    try table.clocks.append(gpa, clock);
}

/// When the first playing video has a picture to show or a clock to turn,
/// on the window's clock, or null when none has after `now`.
pub fn nextDue(table: *const Table, now: Io.Timestamp) ?Io.Timestamp {
    var first: ?Io.Timestamp = null;
    for (table.entries.items) |entry| {
        const player = entry.player orelse continue;
        const due = player.nextDue(now) orelse continue;
        if (first == null or due.nanoseconds < first.?.nanoseconds) first = due;
    }
    for (table.clocks.items) |clock| {
        const player = table.playerAt(clock.entry) orelse continue;
        const due = nextSecond(player, now) orelse continue;
        if (first == null or due.nanoseconds < first.?.nanoseconds) first = due;
    }
    return first;
}

/// When `player` next reaches a whole second of its file, on the window's
/// clock, or null when it does not play, waits for a seek or a rate, or
/// reaches its end first, which wakes the window itself.
fn nextSecond(player: *const Player, now: Io.Timestamp) ?Io.Timestamp {
    if (player.state != .playing or player.wanted_place != null or player.wanted_rate != null) return null;
    const place = player.clock.placeAt(now);
    const next: Io.Duration = .fromNanoseconds((@divFloor(place.nanoseconds, std.time.ns_per_s) + 1) * std.time.ns_per_s);
    if (player.duration()) |whole| if (next.nanoseconds > whole.nanoseconds) return null;
    const due = player.clock.timeOf(next) orelse return null;
    return if (due.nanoseconds > now.nanoseconds) due else null;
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
