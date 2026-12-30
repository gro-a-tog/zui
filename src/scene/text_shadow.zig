//! The shadows the texts inside an element cast (css-text-decor-3 §4): copies
//! of a text's glyph records and decoration lines under them, one a shadow,
//! moved by its offset and in its color, the first on top. A blurred shadow is
//! an effect group with a Gaussian blur of half the radius, as box shadows
//! take it, and a text a plane holds draws no blur.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Color = geometry.Color;
const Rect = geometry.Rect;
const scene = @import("../scene.zig");
const Record = scene.Record;
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");

/// One shadow of a `text-shadow` list.
pub const Shadow = style.TextShadow;

/// The shadows the elements of one tape give the texts inside them, which
/// the cascade writes and paint reads, and where paint put those in
/// `currentcolor`.
pub const Declared = struct {
    /// The elements whose text shadows a sheet sets, in declaration order,
    /// each once.
    entries: std.ArrayList(Entry) = .empty,
    /// The entries of the restyle before, which `begin` keeps and
    /// `isUnchanged` compares.
    last: std.ArrayList(Entry) = .empty,
    /// What the slot of the tape's view hands it: the shadows of the
    /// element it sits in. Its `node` means nothing.
    handed: Entry = .{ .node = 0, .shadows = &.{} },
    /// What the slot handed before `begin`, which `isUnchanged` compares.
    last_handed: Entry = .{ .node = 0, .shadows = &.{} },
    /// The shadows that the last paint drew, in the order it drew them,
    /// which each paint empties.
    drawn: std.ArrayList(Drawn) = .empty,

    /// The shadows one element gives the texts inside it.
    pub const Entry = struct {
        node: u32,
        /// What the sheet gives it, which lives as long as the sheet: no
        /// shadow at all for `none`, and null for an element that inherits
        /// what `moved` moves.
        shadows: ?[]const Shadow,
        /// What a transition or an animation shows in place of `shadows`.
        moved: Moved = .no,

        pub const Moved = union(enum) {
            no,
            one: Shadow,
            /// None or more than one, which the animation keeps until after
            /// the restyle that ends it.
            list: []const Shadow,
        };

        /// The shadows the element shows.
        pub fn list(entry: *const Entry) []const Shadow {
            return switch (entry.moved) {
                .no => entry.shadows orelse &.{},
                .one => |*one| one[0..1],
                .list => |shown| shown,
            };
        }

        pub fn eql(a: Entry, b: Entry) bool {
            if (a.node != b.node or !std.meta.eql(a.moved, b.moved)) return false;
            const some_a = a.shadows orelse return b.shadows == null;
            const some_b = b.shadows orelse return false;
            if (some_a.len != some_b.len) return false;
            for (some_a, some_b) |x, y| if (!std.meta.eql(x, y)) return false;
            return true;
        }
    };

    /// The records of one shadow of a text, which a look or a motion
    /// rewrites in place.
    pub const Drawn = struct {
        /// The text, as an index into the tape's elements.
        text: u32,
        /// The records in the segment of the tape's view, from `first` up
        /// to `end`, with the marks of their group among them.
        first: u32,
        end: u32,
        /// The shadow's color, or null for `currentcolor`, which takes the
        /// color of its text.
        color: ?Color,
        /// How far the shadow stands from its text, and how far its blur
        /// spreads past it, or null for a shadow that none blurs.
        offset: geometry.Point,
        spread: ?f32,

        /// Has the group of a blurred shadow hold the glyphs and the lines in
        /// it, once columns moved them. Returns the rectangle it shows in.
        pub fn regroup(shadow: *const Drawn, segment: *scene.Segment) ?Rect {
            const spread = shadow.spread orelse return null;
            const records = segment.records.items[shadow.first..shadow.end];
            var bounds: ?Rect = null;
            for (records[1 .. records.len - 1]) |record| {
                if (record.rect.w == 0) continue;
                bounds = if (bounds) |inside| hull(inside, record.rect) else record.rect;
            }
            records[0].rect = if (bounds) |rect| grown(rect, spread) else .{};
            return records[0].rect;
        }
    };

    pub fn deinit(declared: *Declared, gpa: Allocator) void {
        declared.entries.deinit(gpa);
        declared.last.deinit(gpa);
        declared.drawn.deinit(gpa);
        declared.* = undefined;
    }

    /// The shadows that `held`, a tape's field, points at, made the first
    /// time.
    pub fn of(gpa: Allocator, held: *?*Declared) Allocator.Error!*Declared {
        if (held.*) |declared| return declared;
        const made = try gpa.create(Declared);
        made.* = .{};
        held.* = made;
        return made;
    }

    /// Starts a restyle of the whole tape, which the cascade fills again in
    /// declaration order, with `handed` what the slot of its view hands it:
    /// the entries become those of the restyle before.
    pub fn begin(declared: *Declared, handed: Entry) void {
        std.mem.swap(std.ArrayList(Entry), &declared.entries, &declared.last);
        declared.entries.clearRetainingCapacity();
        declared.last_handed = declared.handed;
        declared.handed = handed;
    }

    /// Empties the entries, both those of now and of the restyle before,
    /// whose lists point into a sheet that goes.
    pub fn forget(declared: *Declared) void {
        declared.entries.clearRetainingCapacity();
        declared.last.clearRetainingCapacity();
        declared.handed = .{ .node = 0, .shadows = &.{} };
        declared.last_handed = declared.handed;
    }

    /// Whether the entries and what the slot hands are those of the
    /// restyle before `begin`.
    pub fn isUnchanged(declared: *const Declared) bool {
        if (!declared.handed.eql(declared.last_handed)) return false;
        if (declared.entries.items.len != declared.last.items.len) return false;
        for (declared.entries.items, declared.last.items) |a, b| if (!a.eql(b)) return false;
        return true;
    }

    /// Gives element `node` the shadows `shadows`, or takes its entry away
    /// when `shadows` is null, which leaves it the shadows around it.
    /// Returns whether that changed what it gives.
    pub fn put(declared: *Declared, gpa: Allocator, node: u32, shadows: ?[]const Shadow) Allocator.Error!bool {
        const items = declared.entries.items;
        const at = std.sort.lowerBound(Entry, items, node, orderEntry);
        const is_held = at < items.len and items[at].node == node;
        const list = shadows orelse {
            if (!is_held) return false;
            return declared.entries.orderedRemove(at).shadows != null;
        };
        const entry: Entry = .{ .node = node, .shadows = list };
        if (is_held) {
            if (items[at].eql(entry)) return false;
            items[at] = entry;
            return true;
        }
        try declared.entries.insert(gpa, at, entry);
        return true;
    }

    /// The entry of element `node`, or null when it has none.
    pub fn find(declared: *Declared, node: u32) ?*Entry {
        const at = std.sort.binarySearch(Entry, declared.entries.items, node, orderEntry) orelse return null;
        return &declared.entries.items[at];
    }

    /// Gives element `node` an entry for a motion to write in, if it has none.
    pub fn own(declared: *Declared, gpa: Allocator, node: u32) Allocator.Error!void {
        const items = declared.entries.items;
        const at = std.sort.lowerBound(Entry, items, node, orderEntry);
        if (at < items.len and items[at].node == node) return;
        try declared.entries.insert(gpa, at, .{ .node = node, .shadows = null });
    }

    /// Has element `node` show what it declares or inherits again.
    pub fn stop(declared: *Declared, node: u32) void {
        const at = std.sort.binarySearch(Entry, declared.entries.items, node, orderEntry) orelse return;
        declared.entries.items[at].moved = .no;
        if (declared.entries.items[at].shadows == null) _ = declared.entries.orderedRemove(at);
    }

    /// The shadows that element `n` of `tape` computes to: what a sheet gives
    /// it or the innermost element around it, whatever a motion shows.
    pub fn computed(declared: *const Declared, tape: *const Tape, n: u32) []const Shadow {
        const parents = tape.nodes.items(.parent);
        const items = declared.entries.items;
        var at = n;
        if (items.len != 0) while (true) : (at = parents[at]) {
            if (std.sort.binarySearch(Entry, items, at, orderEntry)) |found| if (items[found].shadows) |shadows| return shadows;
            if (parents[at] == at) break;
        };
        return declared.handed.shadows orelse &.{};
    }

    /// What slot `slot` of `tape` hands its view: what it computes to, and
    /// what a motion shows in its place.
    pub fn handedBy(tape: *const Tape, slot: u32) Entry {
        const declared = tape.text_shadows orelse return .{ .node = 0, .shadows = &.{} };
        return .{ .node = 0, .shadows = declared.computed(tape, slot), .moved = declared.around(tape, slot).moved };
    }

    /// The entry whose shadows element `n` of `tape` casts on the texts
    /// inside it: its own, or that of the innermost element around it that
    /// has one, or what the slot hands the tape. The walk goes up
    /// `parent`, as `looks.alphaOf` walks to an opacity.
    pub fn around(declared: *const Declared, tape: *const Tape, n: u32) *const Entry {
        return among(declared.entries.items, &declared.handed, tape, n);
    }

    /// `around` as the restyle before had it, for element `n` of `tape`, which
    /// held the elements then.
    pub fn before(declared: *const Declared, tape: *const Tape, n: u32) *const Entry {
        return among(declared.last.items, &declared.last_handed, tape, n);
    }

    fn among(items: []const Entry, handed: *const Entry, tape: *const Tape, n: u32) *const Entry {
        const parents = tape.nodes.items(.parent);
        var at = n;
        if (items.len != 0) while (true) {
            if (std.sort.binarySearch(Entry, items, at, orderEntry)) |found| if (items[found].shadows != null or items[found].moved != .no) return &items[found];
            const parent = parents[at];
            if (parent == at) break;
            at = parent;
        };
        return handed;
    }

    /// Whether any text of the tape casts a shadow.
    pub fn isCasting(declared: *const Declared) bool {
        for (declared.entries.items) |*entry| {
            if (entry.list().len != 0) return true;
        }
        return declared.handed.list().len != 0;
    }

    fn orderEntry(node: u32, entry: Entry) std.math.Order {
        return std.math.order(node, entry.node);
    }
};

/// Empties what the last paint of `tape` into segment `index` drew of its
/// shadows, before a paint draws them again: where it put those in
/// `currentcolor`, and the effect groups of the segment, which a tape
/// with no decor does not empty, since only its shadows make any.
pub fn beginPaint(target: *scene.Scene, tape: *Tape, index: u32) void {
    const declared = tape.text_shadows orelse return;
    declared.drawn.clearRetainingCapacity();
    if (index < target.effects.items.len) target.effects.items[index].groups.clearRetainingCapacity();
}

/// What `cast` drew: a rectangle that holds the shadows, and how many
/// records it put before the text's lines and glyphs, which moved past
/// them.
pub const Cast = struct {
    rect: Rect,
    room: u32,
};

/// Puts the shadows that text element `n` of `tape` casts under the records
/// that paint just appended for it to `segment` from `lines` on: the lines
/// its decorations drew under it, its glyphs, and the lines they drew
/// through it. Moves those records past the shadows. Returns what it drew,
/// or null when it casts none. Out of line, so that a tape with shadows
/// somewhere pays for their code only at the texts.
pub noinline fn cast(target: *scene.Scene, gpa: Allocator, tape: *Tape, segment: *scene.Segment, n: u32, lines: u32) Allocator.Error!?Cast {
    const declared = tape.text_shadows orelse return null;
    const shadows = declared.around(tape, n).list();
    if (shadows.len == 0) return null;
    const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
    const records = &segment.records;
    const first = lines;
    const end: u32 = @intCast(records.items.len);
    if (run.first_record >= run.end_record or first > run.first_record or run.end_record > end) return null;
    var copied: u32 = 0;
    for (records.items[first..end]) |record| copied += @intFromBool(isShadowed(record));
    if (copied == 0) return null;
    const index = segmentIndex(target, segment);
    var room: u32 = 0;
    for (shadows) |shadow| room += copied + if (isBlurred(shadow) and index != null) @as(u32, 2) else 0;
    if (index) |at| if (target.effects.items.len <= at) try target.effects.appendNTimes(gpa, .{}, at + 1 - target.effects.items.len);
    // The text and its lines move up past the shadows, whose copies fill below.
    const len = records.items.len;
    try records.ensureUnusedCapacity(gpa, room);
    records.items.len += room;
    std.mem.copyBackwards(Record, records.items[first + room .. len + room], records.items[first..len]);
    const moved = records.items[first + room .. end + room];
    const text_rect = tape.nodes.items(.rect)[n];
    var at: u32 = first;
    var drawn: ?Rect = null;
    var i = shadows.len;
    while (i > 0) {
        i -= 1;
        const shadow = shadows[i];
        const start = at;
        const color = shadow.color orelse run.color;
        const group: ?u32 = if (isBlurred(shadow)) if (index) |segment_index| made: {
            const groups = &target.effects.items[segment_index].groups;
            try groups.append(gpa, .{ .box = text_rect, .radii = .{}, .filter = blurOf(shadow.blur / 2), .is_shadow = true });
            const made: u32 = @intCast(groups.items.len - 1);
            records.items[at] = .group(made, text_rect, .open);
            at += 1;
            break :made made;
        } else null else null;
        var bounds: ?Rect = null;
        for (moved) |record| {
            if (!isShadowed(record)) continue;
            var copy = record;
            copy.rect.x += shadow.offset.x;
            copy.rect.y += shadow.offset.y;
            copy.color = color;
            records.items[at] = copy;
            at += 1;
            bounds = if (bounds) |inside| hull(inside, copy.rect) else copy.rect;
        }
        var reach = bounds.?;
        const spread = 3 * (shadow.blur / 2);
        if (group) |made| {
            reach = grown(reach, spread);
            records.items[start].rect = reach;
            records.items[at] = .group(made, text_rect, .close);
            at += 1;
        }
        drawn = if (drawn) |inside| hull(inside, reach) else reach;
        try declared.drawn.append(gpa, .{ .text = n, .first = start, .end = at, .color = shadow.color, .offset = shadow.offset, .spread = if (group == null) null else spread });
    }
    std.safety.assert(at == first + room);
    run.first_record += room;
    run.end_record += room;
    try scene.reserveAll(gpa, tape, segment);
    return .{ .rect = drawn.?, .room = room };
}

fn grown(rect: Rect, by: f32) Rect {
    return .{ .x = rect.x - by, .y = rect.y - by, .w = rect.w + 2 * by, .h = rect.h + 2 * by };
}

/// Whether a shadow copies `record`, one that paint appended for a text or
/// for the lines across it: a glyph, or a quad that marks no group or
/// context, which is a line.
fn isShadowed(record: Record) bool {
    return record.kind == .glyph or (record.kind == .quad and record.groupOf() == null and record.contextIndex() == null);
}

/// Gives the shadows that text element `n` cast among `records` their
/// colors faded by `alpha`, `color` for those in `currentcolor`, as
/// `looks.recolor` colors the text's glyphs, and returns whether a record
/// changed. Out of line, as few tapes cast a shadow.
pub noinline fn recolor(tape: *const Tape, records: []Record, n: u32, color: Color, alpha: f32) bool {
    const declared = tape.text_shadows orelse return false;
    var changed = false;
    for (declared.drawn.items) |drawn| {
        if (drawn.text != n) continue;
        changed = recolorRange(records, drawn.first, drawn.end, drawn.color orelse color, alpha) or changed;
    }
    return changed;
}

/// Gives the copies of glyphs and lines from `first` up to `end` the color
/// `color`, faded by `alpha`, and returns whether one changed. The marks of
/// a group among them keep theirs.
pub fn recolorRange(records: []Record, first: u32, end: u32, color: Color, alpha: f32) bool {
    if (first > end or end > records.len) return false;
    const shown: Color = .{ .r = color.r, .g = color.g, .b = color.b, .a = @round(@as(f32, @floatFromInt(color.a)) * alpha) };
    var changed = false;
    for (records[first..end]) |*record| {
        if (!isShadowed(record.*) or std.meta.eql(record.color, shown)) continue;
        record.color = shown;
        changed = true;
    }
    return changed;
}

/// Whether a shadow blurs, which takes an effect group.
fn isBlurred(shadow: Shadow) bool {
    return shadow.blur >= @as(f32, 1) / blur_steps;
}

/// The steps of a blur's standard deviation in one logical pixel, past
/// which a group's filter does not tell two blurs apart.
const blur_steps = 8;

/// The largest standard deviation a shadow's group blurs by, in logical
/// pixels, which a blur radius of 128 pixels reaches.
const max_deviation = 64;

/// A filter of one Gaussian blur for each step of its standard deviation,
/// which a group's filter points into. A constant, so that it outlives every
/// scene that draws it.
const blurs: [max_deviation * blur_steps + 1]style.Filter = table: {
    var filters: [max_deviation * blur_steps + 1]style.Filter = undefined;
    for (&filters, 0..) |*filter, i| filter.* = .{ .blur = @as(f32, @floatFromInt(i)) / blur_steps };
    break :table filters;
};

/// A list of one filter that blurs by a standard deviation of `deviation`
/// logical pixels, to the nearest step.
fn blurOf(deviation: f32) []const style.Filter {
    const step: usize = @intFromFloat(@round(std.math.clamp(deviation, 0, max_deviation) * blur_steps));
    return blurs[step..][0..1];
}

/// The index of `segment` among the scene's segments, or null for one a
/// plane holds, which has no effect groups.
pub fn segmentIndex(target: *const scene.Scene, segment: *const scene.Segment) ?u32 {
    const all = target.segments.items;
    const start = @intFromPtr(all.ptr);
    const at = @intFromPtr(segment);
    if (at < start or at >= start + all.len * @sizeOf(scene.Segment)) return null;
    return @intCast((at - start) / @sizeOf(scene.Segment));
}

/// The smallest rectangle that holds both.
fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");

/// A link at 10, 10 whose text "abc" is 16 pixels, which the testing font
/// draws as three glyphs 24 wide with its baseline at 22.
const Link = struct {
    pub const Props = struct {
        renders: *u32,
    };

    pub fn render(_: *Link, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const link = ui.open(.{ .id = .named("link"), .classes = &.{.named("link")} });
        defer ui.close(link);
        ui.styleText(.{ .size = 16 });
        ui.write("abc", .{});
    }
};

/// The glyphs and lines that `driver` draws, in order, which the caller
/// frees: not the marks of a group, nor the clear record that a look keeps
/// for the link. Read apart from `isShadowed`, which it checks.
fn paintedOf(driver: *const Harness.Driver) ![]Record {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var kept: std.ArrayList(Record) = .empty;
    defer kept.deinit(testing.allocator);
    for (records) |record| {
        const is_line = record.kind == .quad and record.groupOf() == null and record.color.a != 0;
        if (record.kind == .glyph or is_line) try kept.append(testing.allocator, record);
    }
    return kept.toOwnedSlice(testing.allocator);
}

/// Checks that `copies` hold `text` again in `color`, moved by `by`.
fn expectShadow(copies: []const Record, text: []const Record, color: Color, by: geometry.Point) !void {
    try testing.expectEqual(text.len, copies.len);
    for (copies, text) |copy, record| {
        try testing.expectEqual(record.kind, copy.kind);
        try testing.expectEqual(color, copy.color);
        try testing.expectEqual(record.rect.x + by.x, copy.rect.x);
        try testing.expectEqual(record.rect.y + by.y, copy.rect.y);
        try testing.expectEqual(record.rect.w, copy.rect.w);
        try testing.expectEqual(record.rect.h, copy.rect.h);
    }
}

/// A text of the class `link`, as long as `props.letters`, before a hundred boxes
/// that each draw a quad.
const Rows = struct {
    pub const Props = struct { letters: []const u8 };

    const boxes = 100;

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        {
            const link = ui.open(.{ .classes = &.{.named("link")} });
            defer ui.close(link);
            ui.write(props.letters, .{});
        }
        for (0..boxes) |_| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 2 }, .background = .rgb(0x808080) }));
    }
};

test "the shadows of a text leave the boxes after it room to draw" {
    for (1..64) |count| {
        const letters: [64]u8 = @splat('a');
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Rows, .{ .letters = letters[0..count] }, .{ .size = .{ .w = 1000, .h = 300 }, .sheet = ".link { text-shadow: 1px 1px #00ff00, 2px 2px #ff0000 }" });
        const painted = try paintedOf(driver);
        defer testing.allocator.free(painted);
        try testing.expectEqual((3 * count) + Rows.boxes, painted.len);
    }
}

test "an underline and a line through cast the text's shadow, which lies under the glyphs and both lines" {
    const sheet = ".link { color: #ff0000; text-decoration: underline line-through #0000ff; text-shadow: 2px 3px #00ff00 }";
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    const painted = try paintedOf(driver);
    defer testing.allocator.free(painted);
    // The shadow, then the underline, the glyphs and the line through.
    try testing.expectEqual(10, painted.len);
    const text = painted[5..10];
    try testing.expectEqual(Record.Kind.quad, text[0].kind);
    try testing.expectEqual(Color.rgb(0x0000ff), text[0].color);
    for (text[1..4]) |glyph| {
        try testing.expectEqual(Record.Kind.glyph, glyph.kind);
        try testing.expectEqual(Color.rgb(0xff0000), glyph.color);
    }
    try testing.expectEqual(Record.Kind.quad, text[4].kind);
    try testing.expectEqual(Color.rgb(0x0000ff), text[4].color);
    try testing.expect(text[4].rect.y < text[0].rect.y);
    try expectShadow(painted[0..5], text, .rgb(0x00ff00), .{ .x = 2, .y = 3 });
}

test "a hover look recolors a line in currentcolor where the shadow moved it, leaves the shadow's copy, and runs no body" {
    const sheet =
        \\.link { color: #ff0000; text-decoration: underline; text-shadow: 0 4px #00ff00 }
        \\.link:hover { color: #0000ff }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    {
        const painted = try paintedOf(driver);
        defer testing.allocator.free(painted);
        try testing.expectEqual(8, painted.len);
        for (painted[4..8]) |record| try testing.expectEqual(Color.rgb(0xff0000), record.color);
        try expectShadow(painted[0..4], painted[4..8], .rgb(0x00ff00), .{ .x = 0, .y = 4 });
    }
    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    {
        const painted = try paintedOf(driver);
        defer testing.allocator.free(painted);
        for (painted[4..8]) |record| try testing.expectEqual(Color.rgb(0x0000ff), record.color);
        try expectShadow(painted[0..4], painted[4..8], .rgb(0x00ff00), .{ .x = 0, .y = 4 });
    }
    try testing.expectEqual(1, renders);
}

test "a hover look that colors the text recolors the copy of a line in a shadow in currentcolor, and leaves a line of its own color" {
    const sheet =
        \\.link { color: #ff0000; text-decoration: underline #0000ff; text-shadow: 0 4px }
        \\.link:hover { color: #00ff00 }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    {
        const painted = try paintedOf(driver);
        defer testing.allocator.free(painted);
        try testing.expectEqual(8, painted.len);
        try expectShadow(painted[0..4], painted[4..8], .rgb(0xff0000), .{ .x = 0, .y = 4 });
    }
    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    {
        const painted = try paintedOf(driver);
        defer testing.allocator.free(painted);
        try testing.expectEqual(Color.rgb(0x0000ff), painted[4].color);
        for (painted[5..8]) |glyph| try testing.expectEqual(Color.rgb(0x00ff00), glyph.color);
        try expectShadow(painted[0..4], painted[4..8], .rgb(0x00ff00), .{ .x = 0, .y = 4 });
    }
    try testing.expectEqual(1, renders);
}
