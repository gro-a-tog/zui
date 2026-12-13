//! Where a scroll container that snaps comes to rest, along one axis:
//! css-scroll-snap-1 as arithmetic over lengths, with no window in it.
//!
//! A snapport is the container's padding box less its `scroll-padding`
//! (§4.2). A snap area is the box of an element that sets
//! `scroll-snap-align`, grown by its `scroll-margin` (§5.2). A snap
//! position is the offset of the container that aligns the two at the
//! start, the center or the end (§5.1), kept within what the container can
//! scroll. `choose` takes where a scroll means to rest and gives where it
//! does.
//!
//! Lengths are logical pixels along the axis. An area is measured from the
//! start of the container's padding box with the container unscrolled, so
//! an offset moves it toward the start by as much.
//!
//! Pure functions of floats with their examples beside them, as the files
//! of std/math/ are.

const std = @import("std");

/// How strictly a container snaps, `scroll-snap-type`'s second word
/// (§3.1).
pub const Strictness = enum(u1) {
    /// It snaps when it would rest near a position.
    proximity,
    /// It always rests on a position, when it has one.
    mandatory,
};

/// Where an area aligns with the snapport, `scroll-snap-align` on one
/// axis (§5.1).
pub const Align = enum(u2) {
    none,
    start,
    end,
    center,
};

/// Whether a scroll may pass an area, `scroll-snap-stop` (§5.3).
pub const Stop = enum(u1) {
    normal,
    /// A scroll rests on the first such area it would pass.
    always,
};

/// The container along the axis.
pub const Port = struct {
    /// The length of its padding box.
    length: f32,
    /// Its `scroll-padding` at the start and at the end.
    padding_start: f32 = 0,
    padding_end: f32 = 0,
    /// The most it can scroll.
    limit: f32,

    /// The length of the snapport.
    pub fn snapLength(port: Port) f32 {
        return @max(port.length - port.padding_start - port.padding_end, 0);
    }
};

/// One snap area along the axis.
pub const Area = struct {
    /// Its edges with its `scroll-margin`, from the start of the
    /// container's padding box with the container unscrolled.
    start: f32,
    end: f32,
    alignment: Align,
    stop: Stop = .normal,

    /// The offset of the container that aligns this area, or null for an
    /// area that aligns nothing on this axis.
    pub fn position(area: Area, port: Port) ?f32 {
        const raw = switch (area.alignment) {
            .none => return null,
            .start => area.start - port.padding_start,
            .end => area.end - (port.length - port.padding_end),
            .center => ((area.start + area.end) / 2) - (port.padding_start + (port.snapLength() / 2)),
        };
        return std.math.clamp(raw, 0, port.limit);
    }

    /// Whether the area covers the snapport of a container scrolled to
    /// `offset`, which only an area at least as long as the snapport can.
    fn covers(area: Area, port: Port, offset: f32) bool {
        const top = offset + port.padding_start;
        return area.start <= top and area.end >= top + port.snapLength();
    }
};

/// A scroll that is about to rest.
pub const Scroll = struct {
    /// Where the container is, and where the scroll means to leave it.
    from: f32,
    to: f32,
    /// Whether the scroll has a direction that it must follow, as a notch
    /// of a wheel or a key has (§4.1, "intended direction"): it rests on a
    /// position past `from` on the way to `to`, when there is one.
    is_directional: bool = false,
};

/// Where a scroll rests.
pub const Rest = struct {
    offset: f32,
    /// The area it rests on, as an index into the areas, or null when it
    /// rests where it meant to.
    area: ?u32 = null,
};

/// How near a position a scroll must mean to rest for a container of
/// `proximity` to snap to it, as a share of the snapport: Chromium's.
pub const proximity_share: f32 = 1.0 / 3.0;

/// Where `scroll` rests in a container `port` that snaps to `areas` with
/// `strictness`.
pub fn choose(areas: []const Area, port: Port, strictness: Strictness, scroll: Scroll) Rest {
    var chooser: Chooser = .init(port, strictness, scroll);
    for (areas, 0..) |area, index| chooser.add(@intCast(index), area);
    return chooser.finish();
}

/// `choose` over areas that come one at a time, for a caller that keeps
/// them in another form: `add` takes each with the index `finish` names it
/// by. It keeps no list, as `std.hash.Wyhash` in std/hash/wyhash.zig takes
/// its input in parts with `update` and answers with `final`.
pub const Chooser = struct {
    port: Port,
    strictness: Strictness,
    from: f32,
    /// Where the scroll means to rest, as far as the container scrolls.
    to: f32,
    is_directional: bool,
    /// The first area on the way that stops the scroll, the position
    /// nearest to `to`, and the nearest of those past `from`.
    stopped: ?Rest = null,
    nearest: ?Rest = null,
    ahead: ?Rest = null,
    /// Whether an area longer than the snapport covers it at `to`.
    is_covered: bool = false,

    pub fn init(port: Port, strictness: Strictness, scroll: Scroll) Chooser {
        return .{
            .port = port,
            .strictness = strictness,
            .from = scroll.from,
            .to = std.math.clamp(scroll.to, 0, port.limit),
            .is_directional = scroll.is_directional,
        };
    }

    pub fn add(chooser: *Chooser, index: u32, area: Area) void {
        const port = chooser.port;
        const to = chooser.to;
        const at = area.position(port) orelse return;
        const found: Rest = .{ .offset = at, .area = index };
        if (area.end - area.start > port.snapLength() and area.covers(port, to)) chooser.is_covered = true;
        const way = to - chooser.from;
        const gone = at - chooser.from;
        const is_ahead = if (way > 0) gone > epsilon else if (way < 0) gone < -epsilon else false;
        // A scroll never passes an area that stops it: it rests on the
        // first one on its way, the end of the way included.
        if (area.stop == .always and is_ahead and @abs(gone) <= @abs(way) + epsilon) {
            if (chooser.stopped == null or @abs(gone) < @abs(chooser.stopped.?.offset - chooser.from)) chooser.stopped = found;
        }
        if (chooser.nearest == null or @abs(at - to) < @abs(chooser.nearest.?.offset - to)) chooser.nearest = found;
        if (is_ahead and (chooser.ahead == null or @abs(at - to) < @abs(chooser.ahead.?.offset - to))) chooser.ahead = found;
    }

    pub fn finish(chooser: *const Chooser) Rest {
        const to = chooser.to;
        const free: Rest = .{ .offset = to };
        if (chooser.stopped) |rest| return rest;
        const found = (if (chooser.is_directional) chooser.ahead else null) orelse chooser.nearest orelse return free;
        // An area longer than the snapport lets the container rest
        // wherever the area covers it (§5.3).
        if (chooser.is_covered and @abs(found.offset - to) > epsilon) return free;
        return switch (chooser.strictness) {
            .mandatory => found,
            .proximity => if (@abs(found.offset - to) <= chooser.port.snapLength() * proximity_share) found else free,
        };
    }
};

/// Two offsets nearer than this are one, in logical pixels.
const epsilon: f32 = 0.01;

const testing = std.testing;

/// Five cards 200 long with a gap of 20 in a container 300 long, which
/// scrolls by 780 at most.
const cards = [_]Area{
    .{ .start = 0, .end = 200, .alignment = .start },
    .{ .start = 220, .end = 420, .alignment = .start },
    .{ .start = 440, .end = 640, .alignment = .start },
    .{ .start = 660, .end = 860, .alignment = .start },
    .{ .start = 880, .end = 1080, .alignment = .start },
};
const row: Port = .{ .length = 300, .limit = 780 };

test "an area aligns its start, its center or its end with the snapport, as far as the container scrolls" {
    const port: Port = .{ .length = 300, .padding_start = 20, .padding_end = 40, .limit = 780 };
    const area: Area = .{ .start = 440, .end = 640, .alignment = .start };
    try testing.expectEqual(420, area.position(port));
    var centered = area;
    centered.alignment = .center;
    // The snapport runs from 20 to 260, so its center is at 140.
    try testing.expectEqual(400, centered.position(port));
    var ended = area;
    ended.alignment = .end;
    try testing.expectEqual(380, ended.position(port));
    var none = area;
    none.alignment = .none;
    try testing.expectEqual(null, none.position(port));
    // The first card cannot center, and the last cannot start, past what
    // the container scrolls.
    try testing.expectEqual(0, (Area{ .start = 0, .end = 200, .alignment = .center }).position(row));
    try testing.expectEqual(780, cards[4].position(row));
}

test "a mandatory container rests on the position nearest to where the scroll meant to rest" {
    try testing.expectEqual(Rest{ .offset = 220, .area = 1 }, choose(&cards, row, .mandatory, .{ .from = 0, .to = 300 }));
    try testing.expectEqual(Rest{ .offset = 440, .area = 2 }, choose(&cards, row, .mandatory, .{ .from = 0, .to = 340 }));
    try testing.expectEqual(Rest{ .offset = 0, .area = 0 }, choose(&cards, row, .mandatory, .{ .from = 0, .to = 100 }));
    // Past the end it rests on the last.
    try testing.expectEqual(Rest{ .offset = 780, .area = 4 }, choose(&cards, row, .mandatory, .{ .from = 440, .to = 5000 }));
    // With no area it rests where it meant to.
    try testing.expectEqual(Rest{ .offset = 300 }, choose(&.{}, row, .mandatory, .{ .from = 0, .to = 300 }));
}

test "a container of proximity snaps only within a third of its snapport" {
    try testing.expectEqual(Rest{ .offset = 220, .area = 1 }, choose(&cards, row, .proximity, .{ .from = 0, .to = 300 }));
    try testing.expectEqual(Rest{ .offset = 220, .area = 1 }, choose(&cards, row, .proximity, .{ .from = 0, .to = 320 }));
    // 105 from the second card and 115 from the third, with 100 the most.
    try testing.expectEqual(Rest{ .offset = 325 }, choose(&cards, row, .proximity, .{ .from = 0, .to = 325 }));
}

test "a scroll with a direction rests on a position ahead of where it started" {
    // A notch of 15 from the first card is nearest to the first, and goes
    // to the second.
    try testing.expectEqual(Rest{ .offset = 220, .area = 1 }, choose(&cards, row, .mandatory, .{ .from = 0, .to = 15, .is_directional = true }));
    try testing.expectEqual(Rest{ .offset = 220, .area = 1 }, choose(&cards, row, .mandatory, .{ .from = 440, .to = 425, .is_directional = true }));
    // With none ahead it rests on the nearest.
    try testing.expectEqual(Rest{ .offset = 780, .area = 4 }, choose(&cards, row, .mandatory, .{ .from = 780, .to = 780, .is_directional = true }));
    try testing.expectEqual(Rest{ .offset = 0, .area = 0 }, choose(&cards, row, .mandatory, .{ .from = 0, .to = 0, .is_directional = true }));
}

test "a scroll rests on the first area on its way that stops it" {
    var stopping = cards;
    stopping[1].stop = .always;
    stopping[2].stop = .always;
    try testing.expectEqual(Rest{ .offset = 220, .area = 1 }, choose(&stopping, row, .mandatory, .{ .from = 0, .to = 700 }));
    try testing.expectEqual(Rest{ .offset = 440, .area = 2 }, choose(&stopping, row, .mandatory, .{ .from = 780, .to = 0 }));
    // One that it does not reach stops nothing.
    try testing.expectEqual(Rest{ .offset = 0, .area = 0 }, choose(&stopping, row, .mandatory, .{ .from = 0, .to = 100 }));
    // From the area itself it goes on.
    try testing.expectEqual(Rest{ .offset = 440, .area = 2 }, choose(&stopping, row, .mandatory, .{ .from = 220, .to = 700 }));
}

test "an area longer than the snapport lets the container rest wherever the area covers it" {
    const pages = [_]Area{
        .{ .start = 0, .end = 200, .alignment = .start },
        .{ .start = 200, .end = 1200, .alignment = .start },
        .{ .start = 1200, .end = 1400, .alignment = .start },
    };
    const port: Port = .{ .length = 300, .limit = 1100 };
    try testing.expectEqual(Rest{ .offset = 600 }, choose(&pages, port, .mandatory, .{ .from = 200, .to = 600 }));
    // Its start is a position as any other.
    try testing.expectEqual(Rest{ .offset = 200, .area = 1 }, choose(&pages, port, .mandatory, .{ .from = 0, .to = 150 }));
    // Past where it covers the snapport, the container snaps.
    try testing.expectEqual(Rest{ .offset = 1100, .area = 2 }, choose(&pages, port, .mandatory, .{ .from = 200, .to = 1000 }));
}
