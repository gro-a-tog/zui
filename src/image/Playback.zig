//! What the store keeps to play one animated picture: its frames, the frame
//! it shows, when the next is due, and which segments drew it.
//!
//! A picture has one frame at a time for every element that draws it, as an
//! image has in a browser's page. Its texels in the atlas are that frame's,
//! and `Store.step` writes the next frame's over them when its time comes,
//! so the records that draw the picture stay as they were painted.
//!
//! The frames stay decoded for as long as the picture lives. A level of the
//! picture's mipmap is kept for every frame as well, in one block, each
//! frame's part made the first time the frame shows at that level, so that
//! a later turn of the animation halves nothing.
//!
//! The lists follow std/array_list.zig: `.empty`, and the allocator on each
//! call that needs one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;
const image = @import("../image.zig");
const Playback = @This();

/// Every frame in the order it shows, two or more.
frames: []image.Frame,
/// How many times the frames play in all before the last one stays, or null
/// for without end.
plays: ?u32,
/// The frame the picture shows.
frame: u32 = 0,
/// How many times it reached its last frame.
played: u32 = 0,
/// When it moves on to the next frame, on the window's clock, or null while
/// no segment draws it or once it has ended. The store's `playing` lists
/// the picture while this is not null.
due: ?Io.Timestamp = null,
/// The segments whose paint drew the picture, in whose records `Store.step`
/// finds where it shows. One that no longer draws it leaves the list when
/// the step looks.
segments: std.ArrayList(u32) = .empty,
/// The picture's levels past its own texels for every frame, the first half
/// its size, beside the picture's `mips`.
levels: std.ArrayList(Level) = .empty,
/// The slot of the picture that shows this one's first frame still, once a
/// body asked for it.
still: ?u32 = null,

/// One level of the picture's mipmap, for every frame.
pub const Level = struct {
    /// How many bytes one frame takes.
    frame_len: usize,
    /// Each frame's texels, one after another.
    pixels: []u8,
    /// Whether each frame's texels were made.
    is_made: []bool,

    /// The part of `pixels` that holds frame `frame`.
    pub fn of(level: Level, frame: u32) []u8 {
        return level.pixels[frame * level.frame_len ..][0..level.frame_len];
    }
};

/// Takes the frames of `animation`, which `gpa` allocated.
pub fn create(gpa: Allocator, animation: image.Animation) Allocator.Error!*Playback {
    assert(animation.frames.len >= 2);
    const playback = try gpa.create(Playback);
    playback.* = .{ .frames = animation.frames, .plays = animation.plays };
    return playback;
}

/// Frees the frames and everything else it holds.
pub fn destroy(playback: *Playback, gpa: Allocator) void {
    var animation: image.Animation = .{ .frames = playback.frames, .plays = playback.plays };
    animation.deinit(gpa);
    for (playback.levels.items) |level| {
        gpa.free(level.pixels);
        gpa.free(level.is_made);
    }
    playback.levels.deinit(gpa);
    playback.segments.deinit(gpa);
    gpa.destroy(playback);
}

/// Whether the frames played as often as the file says, after which the
/// last frame stays.
pub fn isEnded(playback: *const Playback) bool {
    const plays = playback.plays orelse return false;
    return playback.played >= plays;
}

/// Adds a level of `texels` texels a frame, with no frame made, and returns
/// it.
pub fn addLevel(playback: *Playback, gpa: Allocator, texels: usize) Allocator.Error!*Level {
    try playback.levels.ensureUnusedCapacity(gpa, 1);
    const frame_len = texels * 4;
    const pixels = try gpa.alloc(u8, frame_len * playback.frames.len);
    errdefer gpa.free(pixels);
    const is_made = try gpa.alloc(bool, playback.frames.len);
    @memset(is_made, false);
    playback.levels.appendAssumeCapacity(.{ .frame_len = frame_len, .pixels = pixels, .is_made = is_made });
    return &playback.levels.items[playback.levels.items.len - 1];
}

/// How many bytes the frames and the levels hold.
pub fn byteCount(playback: *const Playback) usize {
    var total: usize = 0;
    for (playback.frames) |frame| total += frame.pixels.len;
    for (playback.levels.items) |level| total += level.pixels.len;
    return total;
}
