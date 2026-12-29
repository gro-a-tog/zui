//! Divides the items of a flex container whose `flex-wrap` is `balance` into
//! lines that leave alike as much of its room (css-flexbox-2 §9.3.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const wrap = @import("../text/wrap.zig");

/// What `divide` keeps from one call to the next.
pub const Scratch = struct {
    /// The size of each item with its margins, and none under zero, of the
    /// containers being measured. Each takes away what it added, as a stack,
    /// since measuring an item can measure a container in it.
    sizes: std.ArrayList(f32) = .empty,
    /// The item that follows each line.
    ends: std.ArrayList(u32) = .empty,
    /// How far from the first item each one starts, and where one after the
    /// last would.
    starts: std.ArrayList(f64) = .empty,
    /// `starts` in whole units, so that lines of the same length cost the same.
    marks: std.ArrayList(u64) = .empty,
    /// The item that follows the longest line that starts with each item.
    fits: std.ArrayList(u32) = .empty,
    /// The first item from which the rest take one line, and two, and so on.
    rests: std.ArrayList(u32) = .empty,
    layers: std.ArrayList(Layer) = .empty,
    /// The item that follows the first line of each choice in the layers.
    choices: std.ArrayList(u32) = .empty,
    /// The least cost of the lines from each item on, in the layer that `fill`
    /// writes and in the one before it.
    costs: std.ArrayList(u64) = .empty,
    fewer: std.ArrayList(u64) = .empty,
    /// Whether `divideOrFailLater` found no memory, for which the next
    /// `divide` fails.
    has_failed: bool = false,

    /// The items that may start the last lines of a container, of which the
    /// layer of that number has one more than the layer before it.
    const Layer = struct {
        first: u32,
        last: u32,
        /// Where the choice of `first` stands in `choices`.
        at: u32,
    };

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        inline for (.{ "sizes", "ends", "starts", "marks", "fits", "rests", "layers", "choices", "costs", "fewer" }) |name| @field(scratch, name).deinit(gpa);
        scratch.* = undefined;
    }

    /// Divides the items of `sizes`, with `gap` between two of a line, into as
    /// many lines as they take in `room` one after the other, or into `least`
    /// lines where that is more and there are as many items. Returns the item
    /// that follows each line, which stands until the next call.
    pub fn divide(scratch: *Scratch, gpa: Allocator, sizes: []const f32, gap: f32, room: f32, least: u32) Allocator.Error![]const u32 {
        if (scratch.has_failed) {
            scratch.has_failed = false;
            return error.OutOfMemory;
        }
        const item_count: u32 = @intCast(sizes.len);
        const ends = &scratch.ends;
        ends.clearRetainingCapacity();
        try scratch.measure(gpa, sizes, gap, room);
        var next: u32 = 0;
        while (next < item_count) {
            next = scratch.fits.items[next];
            try ends.append(gpa, next);
        }
        const count: u32 = @max(@as(u32, @intCast(ends.items.len)), @min(least, item_count));
        if (count < 2) return ends.items;
        if (count < item_count) try scratch.fillLayers(gpa, item_count, count);
        try ends.resize(gpa, count);
        next = 0;
        for (ends.items, 0..) |*end, index| {
            next = if (count == item_count) next + 1 else scratch.choiceOf(count - index, next);
            end.* = next;
        }
        assert(next == item_count);
        scratch.pullEmpty(sizes, gap, room);
        return ends.items;
    }

    /// `divide` for a caller that cannot fail. Where memory runs out it returns
    /// one line, and the next `divide` fails in its place.
    pub fn divideOrFailLater(scratch: *Scratch, gpa: Allocator, sizes: []const f32, gap: f32, room: f32, least: u32) []const u32 {
        return scratch.divide(gpa, sizes, gap, room, least) catch {
            scratch.has_failed = true;
            return &.{};
        };
    }

    /// Writes where each item starts and which of them fit on a line with it.
    fn measure(scratch: *Scratch, gpa: Allocator, sizes: []const f32, gap: f32, room: f32) Allocator.Error!void {
        try scratch.starts.resize(gpa, sizes.len + 1);
        try scratch.marks.resize(gpa, sizes.len + 1);
        try scratch.fits.resize(gpa, sizes.len);
        const starts = scratch.starts.items;
        const marks = scratch.marks.items;
        starts[0] = 0;
        for (sizes, starts[0..sizes.len], starts[1..]) |size, start, *next| next.* = start + size + gap;
        // The square of all lines together is to fit a cost.
        const unit = @max(starts[sizes.len] / (1 << 31), 1.0 / 1024.0);
        marks[0] = 0;
        for (sizes, marks[0..sizes.len], marks[1..]) |size, mark, *next| next.* = mark + @as(u64, @round((size + gap) / unit));
        var end: u32 = 0;
        for (scratch.fits.items, 0..) |*fit, index| {
            const first: u32 = @intCast(index);
            end = @max(end, first + 1);
            while (end < sizes.len and !scratch.overflows(first, end + 1, gap, room)) end += 1;
            fit.* = end;
        }
    }

    /// Whether the items from `first` to before `end` are longer than `room`.
    fn overflows(scratch: *const Scratch, first: u32, end: u32, gap: f32, room: f32) bool {
        const starts = scratch.starts.items;
        return starts[end] - starts[first] - gap > @as(f64, room) + wrap.tolerance;
    }

    /// Finds for each number of lines up to `count`, and each item that they
    /// may start with, where the first of them ends at the least cost. `ends`
    /// holds the lines that take as many items as fit.
    fn fillLayers(scratch: *Scratch, gpa: Allocator, item_count: u32, count: u32) Allocator.Error!void {
        const fits = scratch.fits.items;
        const rests = &scratch.rests;
        rests.clearRetainingCapacity();
        var rest = item_count;
        while (rest > 0) {
            rest = @intCast(std.sort.partitionPoint(u32, fits[0..rest], rest, isBefore));
            try rests.append(gpa, rest);
        }
        try scratch.costs.resize(gpa, item_count + 1);
        try scratch.fewer.resize(gpa, item_count + 1);
        scratch.choices.clearRetainingCapacity();
        scratch.layers.clearRetainingCapacity();
        try scratch.layers.append(gpa, .{ .first = item_count, .last = item_count, .at = 0 });
        scratch.costs.items[item_count] = 0;
        for (1..count + 1) |index| {
            const line_count: u32 = @intCast(index);
            const before = count - line_count;
            const reach = if (before == 0) 0 else if (before <= scratch.ends.items.len) scratch.ends.items[before - 1] else item_count;
            const layer: Layer = .{
                .first = @max(before, if (index <= rests.items.len) rests.items[index - 1] else 0),
                .last = @min(item_count - line_count, reach),
                .at = @intCast(scratch.choices.items.len),
            };
            try scratch.choices.resize(gpa, layer.at + layer.last - layer.first + 1);
            const fewer = scratch.layers.items[index - 1];
            try scratch.layers.append(gpa, layer);
            std.mem.swap(std.ArrayList(u64), &scratch.costs, &scratch.fewer);
            scratch.fill(layer, layer.first, layer.last + 1, fewer.first, fewer.last);
        }
    }

    fn isBefore(end: u32, fit: u32) bool {
        return fit < end;
    }

    /// Writes the choices of `layer` for the items from `first` to before
    /// `end`, whose first line ends from `low` to `high`. The best end of a
    /// line never comes before that of an item before it, since the square of
    /// a length grows faster the longer it is.
    fn fill(scratch: *Scratch, layer: Layer, first: u32, end: u32, low: u32, high: u32) void {
        if (first >= end) return;
        const item = first + (end - first) / 2;
        var choice = @min(high, scratch.fits.items[item]);
        var least = scratch.costOf(item, choice);
        var at = choice;
        // The longest of the lines that cost the same comes first (§9.3.1).
        while (at > @max(low, item + 1)) {
            at -= 1;
            const cost = scratch.costOf(item, at);
            if (cost >= least) continue;
            least = cost;
            choice = at;
        }
        scratch.costs.items[item] = least;
        scratch.choices.items[layer.at + item - layer.first] = choice;
        scratch.fill(layer, first, item, low, choice);
        scratch.fill(layer, item + 1, end, choice, high);
    }

    /// What a line from `item` to before `end` costs with those after it: the
    /// square of its length, since all lines together leave the same room
    /// however the items are divided.
    fn costOf(scratch: *const Scratch, item: u32, end: u32) u64 {
        const length = scratch.marks.items[end] - scratch.marks.items[item];
        return length * length + scratch.fewer.items[end];
    }

    /// The item that follows the first of the last `line_count` lines, which
    /// starts with `item`.
    fn choiceOf(scratch: *const Scratch, line_count: usize, item: u32) u32 {
        const layer = scratch.layers.items[line_count];
        return scratch.choices.items[layer.at + item - layer.first];
    }

    /// Moves each item with no size that starts a line to the end of the line
    /// before it, where that one has room for it and does not overflow.
    fn pullEmpty(scratch: *Scratch, sizes: []const f32, gap: f32, room: f32) void {
        const ends = scratch.ends.items;
        var first: u32 = 0;
        for (ends[0 .. ends.len - 1], ends[1..]) |*end, next| {
            while (end.* + 1 < next and sizes[end.*] == 0 and !scratch.overflows(first, end.* + 1, gap, room)) end.* += 1;
            first = end.*;
        }
    }
};

/// How much of `room`, across the lines of a flex container, an item may fill
/// where `count` lines with `gap` between two share it (css-flexbox-2 §5.3).
pub fn sharedRoom(room: f32, count: u32, gap: f32) f32 {
    if (count < 2) return room;
    const lines: f32 = @floatFromInt(count);
    return @max((room - (lines - 1) * gap) / lines, 0);
}

/// The length of the longest of the lines that end before each of `ends`.
pub fn longestOf(ends: []const u32, sizes: []const f32, gap: f32) f32 {
    var longest: f32 = 0;
    var first: u32 = 0;
    for (ends) |end| {
        var length: f32 = 0;
        for (sizes[first..end], first..) |size, item| length += if (item == first) size else gap + size;
        longest = @max(longest, length);
        first = end;
    }
    return longest;
}

/// The least room in which items of `sizes`, with `gap` between two of a line,
/// take no more than `count` lines.
pub fn leastRoom(sizes: []const f32, gap: f32, count: u32) f32 {
    var low: f32 = 0;
    for (sizes) |size| low = @max(low, size);
    if (longestLine(sizes, gap, low, count) != null) return low;
    var high = longestLine(sizes, gap, std.math.inf(f32), count) orelse return low;
    while (true) {
        const middle = low + (high - low) / 2;
        if (middle <= low or middle >= high) return high;
        if (longestLine(sizes, gap, middle, count)) |longest| high = longest else low = middle;
    }
}

/// The longest line of items of `sizes` that go one after the other into lines
/// no longer than `room`, or null where they take more than `count` lines.
fn longestLine(sizes: []const f32, gap: f32, room: f32, count: u32) ?f32 {
    var longest: f32 = 0;
    var used: f32 = 0;
    var line_count: u32 = 1;
    for (sizes, 0..) |size, index| {
        const longer = if (index == 0) size else used + gap + size;
        used = if (longer <= room) longer else size;
        if (longer > room) line_count += 1;
        if (line_count > count) return null;
        longest = @max(longest, used);
    }
    return longest;
}

/// Expects `sizes` to divide into lines of `expected` items each.
fn expectLines(expected: []const u32, sizes: []const f32, gap: f32, room: f32, least: u32) !void {
    const gpa = std.testing.allocator;
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    const ends = try scratch.divide(gpa, sizes, gap, room, least);
    try std.testing.expectEqual(expected.len, ends.len);
    var first: u32 = 0;
    for (expected, ends, 0..) |count, end, index| {
        errdefer std.debug.print("line {d}\n", .{index});
        try std.testing.expectEqual(count, end - first);
        first = end;
    }
}

test "lines leave alike as much room (css-flexbox-2 §9.3.1)" {
    try expectLines(&.{}, &.{}, 10, 100, 3);
    try expectLines(&.{1}, &.{150}, 10, 100, 3);
    // Four fit the first line, and two on each leave less.
    try expectLines(&.{ 3, 3 }, &@as([6]f32, @splat(20)), 0, 90, 1);
    // A gap is part of a line.
    try expectLines(&.{ 2, 4, 1, 3 }, &.{ 100, 20, 40, 70, 20, 10, 250, 20, 50, 65 }, 10, 250, 1);
    // One that overflows has a line of its own.
    try expectLines(&.{ 1, 1, 2 }, &.{ 50, 300, 20, 20 }, 10, 100, 1);
    // Of two that are as good, the one with more items first.
    try expectLines(&.{ 3, 2, 2 }, &@as([7]f32, @splat(25)), 10, 100, 1);
    try expectLines(&.{ 2, 2, 1, 1, 1 }, &@as([7]f32, @splat(25)), 10, 100, 5);
    // No line is empty.
    try expectLines(&.{ 1, 1, 1 }, &.{ 20, 0, 20 }, 20, 20, 10_000);
    try expectLines(&.{ 2, 2 }, &@as([4]f32, @splat(50)), 0, std.math.inf(f32), 2);
}

test "an item with no size ends the line before it, unless that overflows (css-flexbox-2 §9.3.1)" {
    try expectLines(&.{ 1, 2 }, &.{ 150, 0, 50 }, 0, 100, 1);
    try expectLines(&.{ 2, 1 }, &.{ 100, 0, 100 }, 0, 100, 1);
    try expectLines(&.{ 2, 1 }, &.{ 60, 0, 60 }, 10, 100, 1);
    try expectLines(&.{ 1, 2 }, &.{ 100, 0, 60 }, 10, 100, 1);
    // Though the gap before it makes the lines less alike.
    try expectLines(&.{ 2, 1 }, &.{ 70, 0, 20 }, 10, 85, 1);
}

test "no other division leaves less room, or as little with more items before (css-flexbox-2 §9.3.1)" {
    const gpa = std.testing.allocator;
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    for (0..400) |_| {
        const item_count = random.intRangeAtMost(u32, 1, 11);
        scratch.sizes.clearRetainingCapacity();
        for (0..item_count) |_| try scratch.sizes.append(gpa, @floatFromInt(random.intRangeAtMost(u32, 1, 12)));
        const sizes = scratch.sizes.items;
        errdefer std.debug.print("sizes {any}\n", .{sizes});
        const gap: f32 = @floatFromInt(random.uintLessThan(u32, 4));
        const room: f32 = @floatFromInt(random.intRangeAtMost(u32, 4, 40));
        const ends = try scratch.divide(gpa, sizes, gap, room, random.intRangeAtMost(u32, 1, 6));
        // Bit `i` of a division says that item `i` ends a line that more follow.
        var best: ?struct { division: u32, cost: f32 } = null;
        for (0..@as(u32, 1) << @intCast(item_count - 1)) |index| {
            const division: u32 = @intCast(index);
            if (@popCount(division) + 1 != ends.len) continue;
            const cost = costOfDivision(sizes, gap, room, division) orelse continue;
            // Of two divisions, the one with more items on the first line where
            // they differ has a zero at the lowest bit that they do not share.
            const is_better = if (best) |found| cost < found.cost or (cost == found.cost and division & (@as(u32, 1) << @intCast(@ctz(division ^ found.division))) == 0) else true;
            if (is_better) best = .{ .division = division, .cost = cost };
        }
        var division: u32 = 0;
        for (ends[0 .. ends.len - 1]) |end| division |= @as(u32, 1) << @intCast(end - 1);
        try std.testing.expectEqual(best.?.division, division);
    }
}

/// The squares of what each line of `division` leaves of `room`, or null where
/// one of several items overflows it.
fn costOfDivision(sizes: []const f32, gap: f32, room: f32, division: u32) ?f32 {
    var cost: f32 = 0;
    var used: f32 = 0;
    var count: u32 = 0;
    for (sizes, 0..) |size, index| {
        used += if (count == 0) size else gap + size;
        count += 1;
        if (count > 1 and used > room) return null;
        if (index + 1 < sizes.len and (division >> @intCast(index)) & 1 == 0) continue;
        cost += (room - used) * (room - used);
        used = 0;
        count = 0;
    }
    return cost;
}

test "a division that finds no memory fails the next one" {
    const gpa = std.testing.allocator;
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    const sizes: []const f32 = &.{ 40, 40, 40 };
    try std.testing.expectEqualSlices(u32, &.{}, scratch.divideOrFailLater(std.testing.failing_allocator, sizes, 0, 80, 1));
    try std.testing.expectError(error.OutOfMemory, scratch.divide(gpa, sizes, 0, 80, 1));
    try std.testing.expectEqualSlices(u32, &.{ 2, 3 }, try scratch.divide(gpa, sizes, 0, 80, 1));
}

test "a balanced container needs the room of its longest line (css-flexbox-2 §9.9)" {
    try std.testing.expectEqual(0, leastRoom(&.{}, 20, 2));
    try std.testing.expectEqual(160, leastRoom(&.{ 40, 40, 40 }, 20, 1));
    try std.testing.expectEqual(100, leastRoom(&.{ 40, 40, 40 }, 20, 2));
    try std.testing.expectEqual(100, leastRoom(&.{ 100, 30, 30 }, 20, 2));
    try std.testing.expectEqual(100, leastRoom(&.{ 80, 40, 40 }, 20, 2));
    try std.testing.expectEqual(80, leastRoom(&.{ 80, 40, 40 }, 20, 9));
}
